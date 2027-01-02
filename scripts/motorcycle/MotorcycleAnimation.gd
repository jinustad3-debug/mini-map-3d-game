class_name MotorcycleAnimation
extends Node

## Manages realistic mounting, riding (with live handlebar grip IK & turn lean),
## and dismounting animations on the existing Henry player skeleton using an
## AnimationPlayer (mount/dismount clips) + real-time procedural pose & arm IK.

@export var mount_approach_duration: float = 0.28
@export var mount_duration: float = 0.92
@export var dismount_duration: float = 0.85

# Live animated values driven by AnimationPlayer clips during mount/dismount.
@export var anim_seat_blend: float = 0.0
@export var anim_leg_swing: float = 0.0
@export var anim_hand_reach: float = 0.0
@export var anim_torso_tuck: float = 0.0

var _anim_player: AnimationPlayer = null
var _player: CharacterBody3D = null
var _skeleton: Skeleton3D = null
var _bones: Dictionary = {}
var _hips_rest_pos: Vector3 = Vector3.ZERO
var _has_hips_rest: bool = false

# Cached player bone lengths (world meters, scaled 0.72)
var _upper_arm_len: float = 0.334
var _forearm_len: float = 0.281

var _mount_active: bool = false
var _dismount_active: bool = false
var _mount_start_world: Vector3 = Vector3.ZERO
var _mount_start_yaw: float = 0.0
var _dismount_target_world: Vector3 = Vector3.ZERO
var _dismount_is_left: bool = true


func setup(bike_root: Node3D) -> void:
	_anim_player = bike_root.get_node_or_null("BikeAnimationPlayer") as AnimationPlayer
	if _anim_player == null:
		_anim_player = AnimationPlayer.new()
		_anim_player.name = "BikeAnimationPlayer"
		bike_root.add_child(_anim_player)
	_build_animation_library()


func _build_animation_library() -> void:
	var lib := AnimationLibrary.new()

	# mount_bike: 0.0 -> 1.0 over mount_duration
	var mount_anim := Animation.new()
	mount_anim.length = mount_duration
	mount_anim.loop_mode = Animation.LOOP_NONE
	_add_float_track(mount_anim, ":anim_seat_blend", [
		[0.0, 0.0], [0.22, 0.12], [0.58, 0.85], [0.85, 1.0], [mount_duration, 1.0]
	])
	_add_float_track(mount_anim, ":anim_leg_swing", [
		[0.0, 0.0], [0.20, 0.85], [0.46, 1.0], [0.74, 0.22], [mount_duration, 0.0]
	])
	_add_float_track(mount_anim, ":anim_torso_tuck", [
		[0.0, 0.0], [0.35, 0.35], [0.75, 0.90], [mount_duration, 1.0]
	])
	_add_float_track(mount_anim, ":anim_hand_reach", [
		[0.0, 0.0], [0.42, 0.20], [0.78, 0.88], [mount_duration, 1.0]
	])
	lib.add_animation("mount_bike", mount_anim)

	# dismount_bike: 0.0 -> 1.0 over dismount_duration
	var dismount_anim := Animation.new()
	dismount_anim.length = dismount_duration
	dismount_anim.loop_mode = Animation.LOOP_NONE
	_add_float_track(dismount_anim, ":anim_hand_reach", [
		[0.0, 1.0], [0.22, 0.15], [0.42, 0.0], [dismount_duration, 0.0]
	])
	_add_float_track(dismount_anim, ":anim_torso_tuck", [
		[0.0, 1.0], [0.28, 0.35], [0.65, 0.0], [dismount_duration, 0.0]
	])
	_add_float_track(dismount_anim, ":anim_leg_swing", [
		[0.0, 0.0], [0.22, 0.55], [0.52, 1.0], [0.80, 0.20], [dismount_duration, 0.0]
	])
	_add_float_track(dismount_anim, ":anim_seat_blend", [
		[0.0, 1.0], [0.26, 0.82], [0.62, 0.15], [dismount_duration, 0.0]
	])
	lib.add_animation("dismount_bike", dismount_anim)

	# ride_idle: gentle breathing loop
	var idle_anim := Animation.new()
	idle_anim.length = 2.4
	idle_anim.loop_mode = Animation.LOOP_LINEAR
	_add_float_track(idle_anim, ":anim_seat_blend", [[0.0, 1.0], [2.4, 1.0]])
	_add_float_track(idle_anim, ":anim_hand_reach", [[0.0, 1.0], [2.4, 1.0]])
	_add_float_track(idle_anim, ":anim_torso_tuck", [[0.0, 0.96], [1.2, 1.03], [2.4, 0.96]])
	_add_float_track(idle_anim, ":anim_leg_swing", [[0.0, 0.0], [2.4, 0.0]])
	lib.add_animation("ride_idle", idle_anim)

	if _anim_player.has_animation_library(""):
		_anim_player.remove_animation_library("")
	_anim_player.add_animation_library("", lib)
	# Drive this MotorcycleAnimation script's exported floats directly.
	_anim_player.root_node = _anim_player.get_path_to(self)


func _add_float_track(anim: Animation, prop_path: String, keys: Array) -> void:
	var tid: int = anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(tid, NodePath(prop_path))
	anim.track_set_interpolation_type(tid, Animation.INTERPOLATION_CUBIC)
	for pair in keys:
		anim.track_insert_key(tid, float(pair[0]), float(pair[1]))


func bind_player(player: CharacterBody3D) -> void:
	_player = player
	_skeleton = null
	_bones.clear()
	_has_hips_rest = false
	if _player == null:
		return

	if _player.has_method("get_skeleton_node"):
		_skeleton = _player.call("get_skeleton_node") as Skeleton3D
	if _skeleton == null:
		_skeleton = _find_skeleton(_player)
	if _skeleton == null:
		return

	var bone_keys := {
		"hips": "Hips_16",
		"spine": "Spine_9",
		"chest": "Chest_8",
		"neck": "Neck_7",
		"head": "Head_6",
		"arm_l": "ArmL_2",
		"forearm_l": "ForeL_1",
		"hand_l": "HandL_0",
		"arm_r": "ArmR_5",
		"forearm_r": "ForeR_4",
		"hand_r": "HandR_3",
		"thigh_l": "ThighL_12",
		"shin_l": "ShinL_11",
		"foot_l": "FootL_10",
		"thigh_r": "ThighR_15",
		"shin_r": "ShinR_14",
		"foot_r": "FootR_13",
	}
	for key in bone_keys.keys():
		var idx: int = _skeleton.find_bone(String(bone_keys[key]))
		if idx >= 0:
			var rest_t: Transform3D = _skeleton.get_bone_rest(idx)
			var g_rest: Transform3D = _skeleton.get_bone_global_rest(idx)
			var inv_b: Basis = g_rest.basis.inverse()
			_bones[key] = {
				"idx": idx,
				"rest": rest_t.basis.get_rotation_quaternion(),
				"axis_x": (inv_b * Vector3.RIGHT).normalized(),
				"axis_y": (inv_b * Vector3.UP).normalized(),
				"axis_z": (inv_b * Vector3.BACK).normalized(),
			}
			if key == "hips":
				_hips_rest_pos = rest_t.origin
				_has_hips_rest = true

	# Measure exact world-space arm segment lengths for analytic 2-bone IK.
	if _bones.has("arm_l") and _bones.has("forearm_l") and _bones.has("hand_l"):
		var s_xf := _skeleton.global_transform
		var p_sh: Vector3 = (s_xf * _skeleton.get_bone_global_rest(int(_bones["arm_l"]["idx"]))).origin
		var p_el: Vector3 = (s_xf * _skeleton.get_bone_global_rest(int(_bones["forearm_l"]["idx"]))).origin
		var p_ha: Vector3 = (s_xf * _skeleton.get_bone_global_rest(int(_bones["hand_l"]["idx"]))).origin
		_upper_arm_len = maxf(0.15, p_sh.distance_to(p_el))
		_forearm_len = maxf(0.15, p_el.distance_to(p_ha))


func start_mount_clip() -> void:
	_mount_active = true
	_dismount_active = false
	anim_seat_blend = 0.0
	anim_leg_swing = 0.0
	anim_hand_reach = 0.0
	anim_torso_tuck = 0.0
	if _anim_player != null:
		_anim_player.stop()
		_anim_player.play("mount_bike")


func start_dismount_clip() -> void:
	_dismount_active = true
	_mount_active = false
	if _anim_player != null:
		_anim_player.stop()
		_anim_player.play("dismount_bike")


func start_ride_idle() -> void:
	_mount_active = false
	_dismount_active = false
	anim_seat_blend = 1.0
	anim_leg_swing = 0.0
	anim_hand_reach = 1.0
	anim_torso_tuck = 1.0
	if _anim_player != null:
		_anim_player.play("ride_idle")


func is_clip_playing() -> bool:
	return _anim_player != null and _anim_player.is_playing()


func get_clip_progress() -> float:
	if _anim_player == null or not _anim_player.is_playing():
		return 1.0
	var len_s: float = maxf(0.001, _anim_player.current_animation_length)
	return clampf(_anim_player.current_animation_position / len_s, 0.0, 1.0)


func apply_mount_or_dismount_pose(
	seat_marker: Marker3D,
	left_grip: Marker3D,
	right_grip: Marker3D,
	stand_world_pos: Vector3,
	is_left_side: bool,
	steer_ratio: float
) -> void:
	if _player == null or _skeleton == null or seat_marker == null:
		return

	var seat_t: float = clampf(anim_seat_blend, 0.0, 1.0)
	var leg_swing: float = clampf(anim_leg_swing, 0.0, 1.0)
	var tuck: float = clampf(anim_torso_tuck, 0.0, 1.0)
	var hand_w: float = clampf(anim_hand_reach, 0.0, 1.0)

	# Compute exact player root position so Henry's Hips_16 lands flush on the leather seat.
	var seat_origin_player: Vector3 = _compute_seated_player_root(seat_marker)
	var arc_lift: float = sin(seat_t * PI) * 0.28 # subtle upward clearance while swinging leg over seat
	_player.global_position = stand_world_pos.lerp(seat_origin_player, seat_t) + Vector3(0.0, arc_lift, 0.0)

	# Smoothly rotate player from facing the bike side to facing forward along seat_marker (-Z local = bike +Z).
	var stand_basis: Basis = Basis.looking_at(
		Vector3(seat_marker.global_position.x - stand_world_pos.x, 0.0, seat_marker.global_position.z - stand_world_pos.z).normalized(),
		Vector3.UP
	)
	var seat_basis: Basis = seat_marker.global_transform.basis.orthonormalized()
	var target_q: Quaternion = stand_basis.get_rotation_quaternion().slerp(seat_basis.get_rotation_quaternion(), seat_t)
	_player.global_transform.basis = Basis(target_q).scaled(_player.scale)

	_apply_rider_skeleton_pose(
		left_grip.global_position if left_grip != null else Vector3.ZERO,
		right_grip.global_position if right_grip != null else Vector3.ZERO,
		hand_w,
		tuck,
		leg_swing,
		is_left_side,
		0.0,
		steer_ratio,
		0.0,
		false
	)


func apply_riding_pose(
	seat_marker: Marker3D,
	left_grip: Marker3D,
	right_grip: Marker3D,
	lean_ratio: float,
	steer_ratio: float,
	speed_mps: float,
	is_braking: bool
) -> void:
	if _player == null or _skeleton == null or seat_marker == null:
		return

	# Keep player root tightly anchored to the leaning/pitching chassis seat marker.
	var seat_origin_player: Vector3 = _compute_seated_player_root(seat_marker)
	_player.global_position = seat_origin_player
	var seat_basis: Basis = seat_marker.global_transform.basis.orthonormalized()
	_player.global_transform.basis = seat_basis.scaled(_player.scale)

	# Extra sporty tuck at higher speeds or during hard braking.
	var speed_tuck: float = clampf(speed_mps / 28.0, 0.0, 1.0)
	var tuck: float = lerpf(0.76, 1.12, speed_tuck) + (0.10 if is_braking else 0.0)
	var foot_down: bool = speed_mps < 0.75

	_apply_rider_skeleton_pose(
		left_grip.global_position if left_grip != null else Vector3.ZERO,
		right_grip.global_position if right_grip != null else Vector3.ZERO,
		1.0,
		tuck,
		0.0,
		true,
		lean_ratio,
		steer_ratio,
		speed_tuck,
		foot_down
	)


func _compute_seated_player_root(seat_marker: Marker3D) -> Vector3:
	var hips_offset: float = 1.168
	if _player != null and _player.has_method("get_hips_height_offset"):
		var d: float = float(_player.call("get_hips_height_offset"))
		if d > 0.35 and d < 2.2:
			hips_offset = d
	# Position player so Hips_16 rests slightly above the seat surface (zero sinking).
	return seat_marker.global_position - seat_marker.global_transform.basis.y.normalized() * (hips_offset - 0.04)


func _apply_rider_skeleton_pose(
	left_grip_world: Vector3,
	right_grip_world: Vector3,
	hand_ik_weight: float,
	tuck: float,
	leg_swing: float,
	swing_right_leg: bool,
	lean_ratio: float,
	steer_ratio: float,
	speed_tuck: float,
	left_foot_down: bool
) -> void:
	if _skeleton == null or _bones.is_empty():
		return

	# Keep pelvis centered at rest inside hips so there's zero float drift.
	if _has_hips_rest and _bones.has("hips"):
		_skeleton.set_bone_pose_position(int(_bones["hips"]["idx"]), _hips_rest_pos)

	# Upper body sportbike tuck (in Henry's skeleton, -X rotation leans torso FORWARD toward bike +Z!).
	var spine_pitch: float = -lerpf(0.08, 0.62, clampf(tuck, 0.0, 1.25))
	var chest_pitch: float = -lerpf(0.04, 0.38, clampf(tuck, 0.0, 1.25))
	var neck_counter: float = -(spine_pitch + chest_pitch) * 0.68
	var torso_roll: float = -lean_ratio * 0.14 # slight rider body shift into turn
	var head_yaw: float = steer_ratio * 0.24 # look into the turn

	_set_bone_rot_world("hips", 0.0, 0.0, torso_roll * 0.35)
	_set_bone_rot_world("spine", spine_pitch, 0.0, torso_roll * 0.55)
	_set_bone_rot_world("chest", chest_pitch, steer_ratio * 0.08, torso_roll * 0.35)
	_set_bone_rot_world("neck", neck_counter * 0.55, head_yaw * 0.45, -torso_roll * 0.4)
	_set_bone_rot_world("head", neck_counter * 0.45, head_yaw * 0.55, -torso_roll * 0.5)

	# Legs straddling the bike tank & tucked onto rearset footpegs.
	# In Henry's skeleton (facing bike +Z), negative Z on thigh_l opens LEFT leg OUTWARD (+X),
	# positive Z on thigh_r opens RIGHT leg OUTWARD (-X).
	var ride_t: float = clampf(tuck, 0.0, 1.0)
	var base_thigh_x: float = lerpf(0.0, 1.15, ride_t)
	var base_shin_x: float = lerpf(0.0, -1.62, ride_t)
	var base_splay_out: float = lerpf(0.0, 0.36, ride_t)

	# Left foot drops slightly down for balance when stopped.
	var left_thigh_x: float = base_thigh_x + (-0.32 if left_foot_down else 0.0)
	var left_shin_x: float = base_shin_x + (1.02 if left_foot_down else 0.0)
	var left_splay_z: float = -(base_splay_out + (0.14 if left_foot_down else 0.0))

	var right_thigh_x: float = base_thigh_x
	var right_shin_x: float = base_shin_x
	var right_splay_z: float = base_splay_out

	# Dynamic leg-over-seat arc during mounting/dismounting!
	if leg_swing > 0.001:
		if swing_right_leg:
			right_splay_z = lerpf(right_splay_z, 1.25, leg_swing)
			right_thigh_x = lerpf(right_thigh_x, 0.52, leg_swing)
			right_shin_x = lerpf(right_shin_x, -0.55, leg_swing)
		else:
			left_splay_z = lerpf(left_splay_z, -1.25, leg_swing)
			left_thigh_x = lerpf(left_thigh_x, 0.52, leg_swing)
			left_shin_x = lerpf(left_shin_x, -0.55, leg_swing)

	# Slight knee flare on hard turns.
	left_splay_z -= maxf(0.0, steer_ratio) * 0.14 * speed_tuck
	right_splay_z -= minf(0.0, steer_ratio) * 0.14 * speed_tuck

	_set_bone_rot_world("thigh_l", left_thigh_x, 0.0, left_splay_z)
	_set_bone_rot_world("shin_l", left_shin_x, 0.0, 0.0)
	_set_bone_rot_world("thigh_r", right_thigh_x, 0.0, right_splay_z)
	_set_bone_rot_world("shin_r", right_shin_x, 0.0, 0.0)

	# Arms: blend smoothly from natural hanging pose -> exact world-space 2-bone IK onto live handlebar grips!
	_skeleton.force_update_all_bone_transforms()
	if hand_ik_weight > 0.01:
		_solve_arm_reach(true, left_grip_world, hand_ik_weight)
		_solve_arm_reach(false, right_grip_world, hand_ik_weight)
	else:
		_set_arm_drop_then_swing("arm_l", 1.32, 0.18)
		_set_arm_drop_then_swing("arm_r", -1.32, 0.18)
		_set_bone_rot_world("forearm_l", 0.28, 0.0, 0.0)
		_set_bone_rot_world("forearm_r", 0.28, 0.0, 0.0)


func _solve_arm_reach(is_left: bool, target_world: Vector3, weight: float) -> void:
	var arm_key: String = "arm_l" if is_left else "arm_r"
	var fore_key: String = "forearm_l" if is_left else "forearm_r"
	var hand_key: String = "hand_l" if is_left else "hand_r"
	if not _bones.has(arm_key) or not _bones.has(fore_key) or not _bones.has(hand_key):
		return

	var arm_idx: int = int(_bones[arm_key]["idx"])
	var fore_idx: int = int(_bones[fore_key]["idx"])
	var hand_idx: int = int(_bones[hand_key]["idx"])
	var w: float = clampf(weight, 0.0, 1.0)

	var skel_xf: Transform3D = _skeleton.global_transform
	var skel_basis: Basis = skel_xf.basis.orthonormalized()

	var sh_world: Vector3 = (skel_xf * _skeleton.get_bone_global_pose(arm_idx)).origin
	var el_world: Vector3 = (skel_xf * _skeleton.get_bone_global_pose(fore_idx)).origin
	var ha_world: Vector3 = (skel_xf * _skeleton.get_bone_global_pose(hand_idx)).origin

	var l1: float = maxf(0.10, sh_world.distance_to(el_world))
	var l2: float = maxf(0.10, el_world.distance_to(ha_world))

	var to_t: Vector3 = target_world - sh_world
	var dist: float = to_t.length()
	if dist < 0.01:
		return

	var dir_t: Vector3 = to_t / dist
	var d: float = clampf(dist, absf(l1 - l2) + 0.02, (l1 + l2) * 0.996)

	# Pole vector: elbows drop slightly down & outward relative to torso for natural sportbike posture.
	var side_sign: float = -1.0 if is_left else 1.0 # Henry local -X is left, +X is right
	var pole_world: Vector3 = (skel_basis * Vector3(side_sign * 0.72, -0.68, 0.12)).normalized()
	var bend_normal: Vector3 = (pole_world - dir_t * pole_world.dot(dir_t))
	if bend_normal.length_squared() < 0.0001:
		bend_normal = Vector3.DOWN
	bend_normal = bend_normal.normalized()

	# Analytic 2-bone triangle solution for exact elbow world position.
	var along: float = (l1 * l1 - l2 * l2 + d * d) / (2.0 * d)
	var height: float = sqrt(maxf(0.0, l1 * l1 - along * along))
	var desired_elbow: Vector3 = sh_world + dir_t * along + bend_normal * height
	var desired_upper_dir: Vector3 = (desired_elbow - sh_world).normalized()
	var desired_fore_dir: Vector3 = (target_world - desired_elbow).normalized()

	# Step 1: Aim upper arm bone from shoulder -> desired_elbow (in exact world-space quaternion math).
	_aim_bone_toward(arm_idx, fore_idx, desired_upper_dir, w)
	_skeleton.force_update_all_bone_transforms()

	# Step 2: Aim forearm bone from updated elbow -> exact handlebar grip!
	_aim_bone_toward(fore_idx, hand_idx, desired_fore_dir, w)
	_skeleton.force_update_all_bone_transforms()


func _aim_bone_toward(bone_idx: int, child_idx: int, desired_dir_world: Vector3, weight: float) -> void:
	var skel_xf: Transform3D = _skeleton.global_transform
	var b_pose_g: Transform3D = _skeleton.get_bone_global_pose(bone_idx)
	var c_pose_g: Transform3D = _skeleton.get_bone_global_pose(child_idx)
	var b_pos_w: Vector3 = (skel_xf * b_pose_g).origin
	var c_pos_w: Vector3 = (skel_xf * c_pose_g).origin
	var cur_dir_w: Vector3 = (c_pos_w - b_pos_w)
	if cur_dir_w.length_squared() < 0.00001 or desired_dir_world.length_squared() < 0.00001:
		return
	cur_dir_w = cur_dir_w.normalized()
	var tgt_dir_w: Vector3 = desired_dir_world.normalized()

	var delta_w := Quaternion(cur_dir_w, tgt_dir_w)
	var bone_basis_w: Basis = (skel_xf.basis * b_pose_g.basis).orthonormalized()
	var bone_q_w: Quaternion = bone_basis_w.get_rotation_quaternion()
	var new_bone_q_w: Quaternion = (delta_w * bone_q_w).normalized()

	# Convert desired world bone rotation back into parent bone local pose rotation.
	var parent_idx: int = _skeleton.get_bone_parent(bone_idx)
	var parent_basis_w: Basis = skel_xf.basis.orthonormalized()
	if parent_idx >= 0:
		parent_basis_w = (skel_xf.basis * _skeleton.get_bone_global_pose(parent_idx).basis).orthonormalized()
	var target_local_q: Quaternion = (parent_basis_w.get_rotation_quaternion().inverse() * new_bone_q_w).normalized()

	var cur_local_q: Quaternion = _skeleton.get_bone_pose_rotation(bone_idx)
	if weight >= 0.999:
		_skeleton.set_bone_pose_rotation(bone_idx, target_local_q)
	else:
		_skeleton.set_bone_pose_rotation(bone_idx, cur_local_q.slerp(target_local_q, weight))


func _set_arm_drop_then_swing(key: String, drop_z_rad: float, swing_x_rad: float) -> void:
	if not _bones.has(key) or _skeleton == null:
		return
	var b: Dictionary = _bones[key]
	var q_drop := Quaternion(b["axis_z"] as Vector3, drop_z_rad)
	var q_swing := Quaternion(b["axis_x"] as Vector3, swing_x_rad)
	_skeleton.set_bone_pose_rotation(int(b["idx"]), (b["rest"] as Quaternion) * q_swing * q_drop)


func _set_bone_rot_world(key: String, x_rad: float, y_rad: float, z_rad: float) -> void:
	if not _bones.has(key) or _skeleton == null:
		return
	var b: Dictionary = _bones[key]
	var q_x := Quaternion(b["axis_x"] as Vector3, x_rad)
	var q_y := Quaternion(b["axis_y"] as Vector3, y_rad)
	var q_z := Quaternion(b["axis_z"] as Vector3, z_rad)
	_skeleton.set_bone_pose_rotation(int(b["idx"]), (b["rest"] as Quaternion) * q_x * q_y * q_z)


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for child in node.get_children():
		var found := _find_skeleton(child)
		if found != null:
			return found
	return null
