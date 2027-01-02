extends CharacterBody3D

const HenryAnimLibBuilder := preload("res://scripts/henry_anim_lib_builder.gd")
const MannequinAnimTransfer := preload("res://scripts/mannequin_anim_transfer.gd")

@export_group("Movement")
@export var WALK_SPEED: float = 4.8
@export var RUN_SPEED: float = 8.0
@export var ARMED_SPRINT_SPEED: float = 8.6
@export var AIM_MOVE_SPEED: float = 4.2
@export var CROUCH_SPEED: float = 2.6
@export var ACCELERATION: float = 18.0
@export var DECELERATION: float = 22.0
@export var TURN_SPEED: float = 12.0
@export var JUMP_VELOCITY: float = 8.5
@export var GRAVITY: float = 24.0
@export var MOUSE_SENSITIVITY: float = 0.0025

@export_group("Weapon State")
@export var has_gun: bool = false
@export var is_aiming: bool = false

enum OnFootCameraMode { THIRD_PERSON, FPP }

@export_group("Camera")
@export var camera_standing_height: float = 1.55
@export var camera_crouch_height: float = 1.12
@export var on_foot_fpp_height: float = 2.52
@export var on_foot_fpp_offset: Vector3 = Vector3(0.0, 0.04, -0.26)
@export var on_foot_fpp_fov: float = 84.0
@export var on_foot_fpp_near: float = 0.08
@export var camera_pitch_min_deg: float = -65.0
@export var camera_pitch_max_deg: float = 55.0
@export var roam_spring_offset: Vector3 = Vector3(0.0, 0.14, 0.0)
@export var roam_spring_length: float = 3.9
@export var roam_fov: float = 74.0
@export var aim_spring_offset: Vector3 = Vector3(0.72, 0.16, 0.0)
@export var aim_spring_length: float = 2.0
@export var aim_fov: float = 55.0
@export var camera_aim_lerp_speed: float = 12.0
@export var camera_release_lerp_speed: float = 20.0
@export var camera_follow_smooth: float = 10.0

@export_group("Animation")
@export var anim_blend_time: float = 0.15

@export_group("Toggles")
@export var gravity_enabled: bool = true:
	set(p_value):
		gravity_enabled = p_value
		if not gravity_enabled:
			velocity.y = 0.0

@export var collision_enabled: bool = true:
	set(p_value):
		collision_enabled = p_value
		var col := get_node_or_null("CollisionShape3D") as CollisionShape3D
		if col:
			col.disabled = not collision_enabled

@onready var camera_pivot: Node3D = get_node_or_null("CameraPivot") as Node3D
@onready var spring_arm: SpringArm3D = get_node_or_null("CameraPivot/SpringArm3D") as SpringArm3D
@onready var camera: Camera3D = _resolve_camera()
@onready var model: Node3D = get_node_or_null("Sketchfab_Scene") as Node3D

var _skeleton: Skeleton3D = null
var _anim_player: AnimationPlayer = null
var _current_anim: String = ""
var _uses_henry_anims: bool = false
var _uses_mannequin_unarmed: bool = false
var _bones: Dictionary = {} # key -> { "idx": int, "rest": Quaternion, "axis_x": Vector3, "axis_y": Vector3, "axis_z": Vector3 }

# State tracking
var _has_picked_up_gun: bool = false
var _is_crouching: bool = false
var _is_dead: bool = false
var _one_shot_timer: float = 0.0
var _anim_time: float = 0.0
var _idle_time: float = 0.0
var _blend_move: float = 0.0
var _blend_run: float = 0.0
var _push_timer: float = 0.0
var _push_blend: float = 0.0
var _weapon_aim_blend: float = 0.0
var _weapon_aim_pitch: float = 0.0
var _was_aiming: bool = false
var _hips_rest_pos: Vector3 = Vector3.ZERO
var _has_hips_rest: bool = false
var _recoil_kick: float = 0.0
var _recoil_vib_time: float = 0.0
var _recoil_vib_side: float = 1.0
var _model_base_pos: Vector3 = Vector3.ZERO
var _in_vehicle_lock: bool = false
var _ui_panel_lock: bool = false
var _on_foot_cam_mode: OnFootCameraMode = OnFootCameraMode.THIRD_PERSON
var _saved_on_foot_cam_mode: OnFootCameraMode = OnFootCameraMode.THIRD_PERSON


func trigger_door_push(duration: float = 0.85) -> void:
	_push_timer = maxf(_push_timer, maxf(0.25, duration))


func trigger_fire_recoil(strength: float = 1.0) -> void:
	_recoil_kick = clampf(_recoil_kick + strength, 0.0, 1.35)
	_recoil_vib_side = -_recoil_vib_side
	_recoil_vib_time = 0.12


func trigger_death() -> void:
	if _is_dead:
		return
	_is_dead = true
	velocity = Vector3.ZERO
	if _uses_henry_anims:
		_play_anim("rifle_death_from_front_headshot", 0.1, true)


func set_armed(armed: bool, picked_up: bool = false) -> void:
	if picked_up:
		_has_picked_up_gun = true
	has_gun = armed
	_one_shot_timer = 0.0
	if not has_gun:
		# Strictly stop rifle_*/pistol_* clips when unarmed
		is_aiming = false
		_was_aiming = false
		_weapon_aim_blend = 0.0
		_current_anim = ""
		if _anim_player != null and _anim_player.is_playing():
			_anim_player.stop()
		_reset_skeleton_to_rest()
	else:
		is_aiming = false
		_was_aiming = false
		_weapon_aim_blend = 0.0
		if _uses_henry_anims:
			_play_anim("rifle_idle", 0.1, true)
	var weapon_node: Node = _find_weapon_grip()
	if weapon_node != null and weapon_node.has_method("set_equipped_state"):
		weapon_node.call("set_equipped_state", has_gun)


func is_armed() -> bool:
	return has_gun


func set_weapon_pose(equipped: bool, aim_blend: float, aim_pitch: float) -> void:
	if equipped != has_gun:
		has_gun = equipped
	if not has_gun or not is_aiming:
		_weapon_aim_blend = 0.0
	else:
		_weapon_aim_blend = clampf(aim_blend, 0.0, 1.0)
	_weapon_aim_pitch = clampf(aim_pitch, deg_to_rad(-55.0), deg_to_rad(55.0))


func apply_weapon_pose_and_ik(
	_pistol_wrist_world: Vector3,
	_foregrip_wrist_world: Vector3,
	_right_weight: float,
	_left_weight: float
) -> void:
	# Henry's rig uses full keyframed rifle animations when armed and procedural fallback when unarmed.
	return


func get_skeleton_node() -> Skeleton3D:
	return _skeleton


func _find_weapon_grip() -> Node:
	return find_child("WeaponGrip", true, false)


func _ready() -> void:
	if model != null:
		_model_base_pos = model.position
	if spring_arm != null:
		spring_arm.add_excluded_object(get_rid())
	if camera:
		camera.current = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_setup_skeleton_and_animations()
	if has_gun:
		_has_picked_up_gun = true
		set_armed(true, true)
	else:
		set_armed(false, false)


func _resolve_camera() -> Camera3D:
	var cam := get_node_or_null("%Camera3D") as Camera3D
	if cam == null:
		cam = get_node_or_null("Camera3D") as Camera3D
	if cam == null:
		cam = get_viewport().get_camera_3d()
	return cam


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for child: Node in node.get_children():
		var found: Skeleton3D = _find_skeleton(child)
		if found != null:
			return found
	return null


func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for child: Node in node.get_children():
		var found: AnimationPlayer = _find_animation_player(child)
		if found != null:
			return found
	return null


func _setup_skeleton_and_animations() -> void:
	if model == null:
		return
	_skeleton = _find_skeleton(model)
	_anim_player = _find_animation_player(model)

	if _anim_player != null:
		_anim_player.root_motion_track = NodePath("")
		var lib: AnimationLibrary = HenryAnimLibBuilder.ensure_henry_library_on(_anim_player)
		if lib != null and lib.has_animation("rifle_idle"):
			_uses_henry_anims = true
		if _skeleton != null:
			var transferred: Array[String] = MannequinAnimTransfer.ensure_mannequin_anims_on(_anim_player, _skeleton)
			if transferred.has("idle") and transferred.has("walk") and transferred.has("run"):
				_uses_mannequin_unarmed = true

	if _skeleton != null:
		var bone_keys: Dictionary = {
			"hips": "Hips_16",
			"thigh_l": "ThighL_12",
			"shin_l": "ShinL_11",
			"thigh_r": "ThighR_15",
			"shin_r": "ShinR_14",
			"arm_l": "ArmL_2",
			"forearm_l": "ForeL_1",
			"arm_r": "ArmR_5",
			"forearm_r": "ForeR_4",
			"spine": "Spine_9",
			"chest": "Chest_8",
		}
		for key_var in bone_keys.keys():
			var key: String = String(key_var)
			var bname: String = String(bone_keys[key])
			var idx: int = _skeleton.find_bone(bname)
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


func _reset_skeleton_to_rest() -> void:
	if _skeleton == null:
		return
	_skeleton.reset_bone_poses()


func _physics_process(delta: float) -> void:
	if _in_vehicle_lock or _ui_panel_lock:
		if _ui_panel_lock:
			velocity.x = 0.0
			velocity.z = 0.0
		return
	if _is_dead:
		velocity.x = move_toward(velocity.x, 0.0, DECELERATION * delta)
		velocity.z = move_toward(velocity.z, 0.0, DECELERATION * delta)
		if gravity_enabled and not is_on_floor():
			velocity.y -= GRAVITY * delta
		move_and_slide()
		return

	# Bind is_aiming strictly to holding Right Mouse Button while armed and cursor captured
	var captured: bool = (Input.mouse_mode == Input.MOUSE_MODE_CAPTURED)
	is_aiming = has_gun and captured and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if _was_aiming and not is_aiming:
		# Force-exit any aiming blend immediately on Right-Click release (zero stuck ADS pose)
		_weapon_aim_blend = 0.0
		if _uses_henry_anims and has_gun and _current_anim == "rifle_idle_aiming":
			_current_anim = ""
	_was_aiming = is_aiming
	if is_aiming:
		_weapon_aim_blend = lerpf(_weapon_aim_blend, 1.0, 1.0 - exp(-camera_aim_lerp_speed * delta))
	else:
		_weapon_aim_blend = 0.0

	var raw_input: Vector2 = _get_raw_move_input()
	var direction: Vector3 = get_camera_relative_input()
	var is_sprinting: bool = Input.is_key_pressed(KEY_SHIFT) and not _is_crouching and not is_aiming
	var target_speed: float = WALK_SPEED
	if _is_crouching:
		target_speed = CROUCH_SPEED
	elif is_aiming:
		target_speed = AIM_MOVE_SPEED
	elif has_gun:
		target_speed = ARMED_SPRINT_SPEED if is_sprinting else RUN_SPEED * 0.85
	elif is_sprinting:
		target_speed = RUN_SPEED

	var target_vel := Vector2(direction.x, direction.z)
	if target_vel.length() > 0.001:
		target_vel = target_vel.normalized() * target_speed
		velocity.x = move_toward(velocity.x, target_vel.x, ACCELERATION * delta)
		velocity.z = move_toward(velocity.z, target_vel.y, ACCELERATION * delta)
	else:
		velocity.x = move_toward(velocity.x, 0.0, DECELERATION * delta)
		velocity.z = move_toward(velocity.z, 0.0, DECELERATION * delta)

	var jumped_this_frame: bool = false
	if gravity_enabled:
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		elif Input.is_key_pressed(KEY_SPACE):
			velocity.y = JUMP_VELOCITY
			jumped_this_frame = true
			_is_crouching = false
	else:
		var fly_speed: float = target_speed
		if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE):
			velocity.y = fly_speed
		elif Input.is_key_pressed(KEY_Q):
			velocity.y = -fly_speed
		else:
			velocity.y = 0.0

	move_and_slide()

	_update_character_rotation(direction, delta)
	_update_camera_pivot(delta)
	_update_recoil_vibration(delta)
	if has_gun and _uses_henry_anims:
		_update_armed_henry_animation(raw_input, jumped_this_frame, is_sprinting, delta)
	elif _uses_mannequin_unarmed and _anim_player != null:
		_update_unarmed_mannequin_animation(is_sprinting, delta)
	else:
		_update_unarmed_procedural_animation(is_sprinting, delta)


func _update_unarmed_mannequin_animation(is_sprinting: bool, delta: float) -> void:
	if _anim_player == null:
		return
	if _one_shot_timer > 0.0:
		_one_shot_timer = maxf(0.0, _one_shot_timer - delta)

	var horiz_speed: float = Vector2(velocity.x, velocity.z).length()
	if _one_shot_timer > 0.0 and _current_anim == "wave":
		if horiz_speed > 0.45:
			_one_shot_timer = 0.0 # Cancel wave smoothly when player starts moving
		else:
			return

	_anim_player.speed_scale = 1.0
	if horiz_speed > 0.35:
		if is_sprinting:
			_play_anim("run", anim_blend_time, false)
		else:
			_play_anim("walk", anim_blend_time, false)
	else:
		_play_anim("idle", anim_blend_time, false)


func _update_recoil_vibration(delta: float) -> void:
	if _recoil_kick > 0.0005 or _recoil_vib_time > 0.0:
		# Smooth exponential decay back to rest within ~0.12s
		_recoil_kick *= exp(-28.0 * delta)
		_recoil_vib_time = maxf(0.0, _recoil_vib_time - delta)
		if _recoil_kick < 0.001 and _recoil_vib_time <= 0.0:
			_recoil_kick = 0.0

	if model == null:
		return
	var vib_env: float = clampf(_recoil_vib_time / 0.12, 0.0, 1.0)
	var micro_x: float = sin(_recoil_vib_time * 360.0) * 0.006 * vib_env * _recoil_vib_side
	var kick_back_z: float = 0.028 * _recoil_kick
	model.position = _model_base_pos + Vector3(micro_x, 0.0, kick_back_z)
	model.rotation.x = 0.032 * _recoil_kick

	# Subtle additive shoulder/chest punch when armed
	if has_gun and _skeleton != null and _recoil_kick > 0.001:
		for k: String in ["chest", "spine", "arm_r"]:
			if _bones.has(k):
				var b: Dictionary = _bones[k]
				var idx: int = b["idx"] as int
				var cur_q: Quaternion = _skeleton.get_bone_pose_rotation(idx)
				var kick_q := Quaternion(b["axis_x"] as Vector3, -0.045 * _recoil_kick)
				_skeleton.set_bone_pose_rotation(idx, cur_q * kick_q)


func _update_camera_pivot(delta: float) -> void:
	if camera_pivot == null:
		return
	var follow_a: float = 1.0 - exp(-camera_follow_smooth * delta)
	if _on_foot_cam_mode == OnFootCameraMode.FPP:
		var eye_h: float = on_foot_fpp_height - (0.45 if _is_crouching else 0.0)
		camera_pivot.position.y = lerpf(camera_pivot.position.y, eye_h, follow_a)
		if spring_arm != null:
			spring_arm.position = spring_arm.position.lerp(on_foot_fpp_offset, follow_a)
			spring_arm.spring_length = lerpf(spring_arm.spring_length, 0.0, follow_a)
		if camera != null:
			camera.fov = lerpf(camera.fov, on_foot_fpp_fov, follow_a)
			camera.near = on_foot_fpp_near
		return

	var target_h: float = camera_crouch_height if _is_crouching else camera_standing_height
	camera_pivot.position.y = lerpf(camera_pivot.position.y, target_h, follow_a)

	# Third-person roam (centered) vs over-the-shoulder ADS camera
	var aim_active: bool = has_gun and is_aiming
	var aim_t: float = 1.0 if aim_active else 0.0
	var blend_speed: float = camera_aim_lerp_speed if aim_active else camera_release_lerp_speed
	var aim_a: float = 1.0 - exp(-blend_speed * delta)
	if spring_arm != null:
		var target_arm_pos: Vector3 = roam_spring_offset.lerp(aim_spring_offset, aim_t)
		var target_arm_len: float = lerpf(roam_spring_length, aim_spring_length, aim_t)
		spring_arm.position = spring_arm.position.lerp(target_arm_pos, aim_a)
		spring_arm.spring_length = lerpf(spring_arm.spring_length, target_arm_len, aim_a)
	if camera != null:
		var target_fov: float = lerpf(roam_fov, aim_fov, aim_t)
		camera.fov = lerpf(camera.fov, target_fov, aim_a)


func _update_character_rotation(world_dir: Vector3, delta: float) -> void:
	if model == null:
		return
	# Henry faces -Z natively (feet avgZ=-0.123, ArmL=-X, ArmR=+X).
	# Local yaw 0 aligns the rig directly with Player/camera forward (-Z).
	if has_gun or _is_crouching:
		model.rotation.y = lerp_angle(model.rotation.y, 0.0, minf(1.0, TURN_SPEED * delta))
		return
	var horiz := Vector3(world_dir.x, 0.0, world_dir.z)
	if horiz.length_squared() < 0.001:
		return
	var local_dir: Vector3 = global_transform.basis.inverse() * horiz.normalized()
	var target_yaw: float = atan2(-local_dir.x, -local_dir.z)
	model.rotation.y = lerp_angle(model.rotation.y, target_yaw, minf(1.0, TURN_SPEED * delta))


func _update_armed_henry_animation(raw_input: Vector2, jumped: bool, is_sprinting: bool, delta: float) -> void:
	if _anim_player == null:
		return

	if _one_shot_timer > 0.0:
		_one_shot_timer = maxf(0.0, _one_shot_timer - delta)

	# Jump animations
	if jumped:
		var j_anim: String = "pistol_jump" if is_sprinting else "pistol_jump_2"
		_play_one_shot(j_anim, 0.08)
		return
	if not is_on_floor() and gravity_enabled:
		if _current_anim != "pistol_jump" and _current_anim != "pistol_jump_2":
			_play_one_shot("pistol_jump_2", 0.1)
		return

	# Wait briefly for crouch/stand transition when standing still
	var horiz_speed: float = Vector2(velocity.x, velocity.z).length()
	if _one_shot_timer > 0.0 and (_current_anim == "pistol_stand_to_kneel" or _current_anim == "pistol_kneel_to_stand"):
		if horiz_speed < 0.4:
			return

	# 8-directional run playback (fast armed sprint when NOT aiming, controlled ADS pace when aiming)
	if raw_input.length_squared() > 0.05 and horiz_speed > 0.25:
		var run_anim: String = _pick_8way_run_anim(raw_input)
		var speed_scale: float = 1.0
		if _is_crouching:
			speed_scale = 0.62
		elif is_aiming:
			speed_scale = 0.72
		elif is_sprinting:
			speed_scale = 1.12
		else:
			speed_scale = 0.92
		_anim_player.speed_scale = speed_scale
		_play_anim(run_anim, 0.08 if not is_aiming else anim_blend_time, false)
		return

	_anim_player.speed_scale = 1.0

	# NOTE: rifle_turn_90_left / rifle_turn_90_right are intentionally disabled so they
	# never fight mouse-look yaw or snap the character sideways on slight mouse turns.

	# Strictly separate ADS aiming clip (only while holding Right-Click) vs normal carry idle
	if _is_crouching:
		_play_anim("rifle_idle_crouching", anim_blend_time, false)
	elif is_aiming:
		_play_anim("rifle_idle_aiming", 0.08, false)
	else:
		_play_anim("rifle_idle", 0.08, false)


func _update_unarmed_procedural_animation(is_sprinting: bool, delta: float) -> void:
	# Strictly stop any rifle_*/pistol_* AnimationPlayer clips when unarmed.
	if _anim_player != null and _anim_player.is_playing():
		_anim_player.stop()
	_current_anim = ""
	if _skeleton == null or _bones.is_empty():
		return

	var horiz_speed: float = Vector2(velocity.x, velocity.z).length()
	var target_move: float = clampf(horiz_speed / WALK_SPEED, 0.0, 1.0)
	var target_run: float = clampf((horiz_speed - WALK_SPEED) / maxf(0.1, RUN_SPEED - WALK_SPEED), 0.0, 1.0) if is_sprinting else 0.0
	var air_blend: float = 0.0 if is_on_floor() or not gravity_enabled else 1.0

	# Smooth exponential damping for fluid idle -> walk -> run transitions
	_blend_move = lerpf(_blend_move, target_move * (1.0 - air_blend * 0.65), 1.0 - exp(-10.0 * delta))
	_blend_run = lerpf(_blend_run, target_run, 1.0 - exp(-8.0 * delta))

	var freq: float = lerpf(6.2, 11.4, _blend_run)
	if _blend_move > 0.015:
		_anim_time += delta * freq
	else:
		# Gracefully settle stride phase toward neutral when stopping
		_idle_time += delta * 2.0

	var stride: float = sin(_anim_time)
	var stride_opp: float = -stride
	var arm_phase: float = sin(_anim_time - 0.16)
	var arm_phase_opp: float = -arm_phase

	var leg_amp: float = lerpf(0.38, 0.72, _blend_run) * _blend_move
	var knee_base: float = 0.06 * _blend_move + 0.35 * air_blend
	var knee_dyn: float = lerpf(0.42, 0.92, _blend_run) * _blend_move
	var arm_amp: float = lerpf(0.30, 0.68, _blend_run) * _blend_move
	var elbow_dyn: float = lerpf(0.22, 0.88, _blend_run) * _blend_move

	# Smooth double-frequency vertical hip-bob + gentle pelvic yaw & roll (X/Z strictly locked)
	if _has_hips_rest and _bones.has("hips"):
		var hip_bob_amp: float = lerpf(0.022, 0.056, _blend_run) * _blend_move
		var hip_bob_y: float = (cos(_anim_time * 2.0) * 0.5 - 0.5) * hip_bob_amp
		var h_idx: int = _bones["hips"]["idx"] as int
		_skeleton.set_bone_pose_position(h_idx, _hips_rest_pos + Vector3(0.0, hip_bob_y, 0.0))
	var hip_yaw: float = stride * lerpf(0.055, 0.095, _blend_run) * _blend_move
	var hip_roll: float = stride * lerpf(0.022, 0.035, _blend_run) * _blend_move
	_set_bone_rot_world("hips", 0.0, hip_yaw, hip_roll)

	# Legs: +angle around world +X swings hanging bone FORWARD (-Z); knees bend backward (-angle)
	var knee_l: float = -(knee_base + maxf(0.0, sin(_anim_time + 0.65)) * knee_dyn)
	var knee_r: float = -(knee_base + maxf(0.0, sin(_anim_time + PI + 0.65)) * knee_dyn)
	_set_bone_rot_world("thigh_l", stride * leg_amp + 0.22 * air_blend, 0.0, 0.0)
	_set_bone_rot_world("thigh_r", stride_opp * leg_amp - 0.14 * air_blend, 0.0, 0.0)
	_set_bone_rot_world("shin_l", knee_l, 0.0, 0.0)
	_set_bone_rot_world("shin_r", knee_r, 0.0, 0.0)

	# Door-push blend when near doors
	if _push_timer > 0.0:
		_push_timer = maxf(0.0, _push_timer - delta)
	var target_push: float = 1.0 if _push_timer > 0.0 else 0.0
	_push_blend = lerpf(_push_blend, target_push, 1.0 - exp(-12.0 * delta))

	# Drop arms cleanly out of horizontal T-pose FIRST (q_z), THEN swing around world +X (q_x)
	var breath_sway: float = sin(_idle_time) * 0.025 * (1.0 - _blend_move)
	var drop_l: float = lerpf(1.34 + breath_sway, 0.15, _push_blend)
	var drop_r: float = lerpf(-1.34 - breath_sway, -0.15, _push_blend)
	var swing_l: float = lerpf(arm_phase_opp * arm_amp, 1.35, _push_blend)
	var swing_r: float = lerpf(arm_phase * arm_amp, 1.35, _push_blend)
	_set_arm_drop_then_swing("arm_l", drop_l, swing_l)
	_set_arm_drop_then_swing("arm_r", drop_r, swing_r)

	# Natural elbow bend (increases gently on forward arm swing)
	var elbow_l: float = (0.14 + maxf(0.0, arm_phase_opp) * elbow_dyn + 0.10 * _blend_run * _blend_move) * (1.0 - _push_blend)
	var elbow_r: float = (0.14 + maxf(0.0, arm_phase) * elbow_dyn + 0.10 * _blend_run * _blend_move) * (1.0 - _push_blend)
	_set_bone_rot_world("forearm_l", elbow_l, 0.0, 0.0)
	_set_bone_rot_world("forearm_r", elbow_r, 0.0, 0.0)

	# Subtle idle breathing, forward run lean, and upper-torso counter-twist opposing the hips
	var breath: float = sin(_idle_time) * 0.022 * (1.0 - _blend_move)
	var fwd_lean: float = -lerpf(0.03, 0.13, _blend_run) * _blend_move
	var torso_twist: float = -stride * lerpf(0.065, 0.125, _blend_run) * _blend_move
	_set_bone_rot_world("spine", breath + fwd_lean * 0.55, torso_twist * 0.55, -hip_roll * 0.5)
	_set_bone_rot_world("chest", breath * 0.5 + fwd_lean * 0.45, torso_twist * 0.65, 0.0)


func _set_arm_drop_then_swing(key: String, drop_z_rad: float, swing_x_rad: float) -> void:
	if not _bones.has(key) or _skeleton == null:
		return
	var b: Dictionary = _bones[key]
	var q_drop := Quaternion(b["axis_z"] as Vector3, drop_z_rad)
	var q_swing := Quaternion(b["axis_x"] as Vector3, swing_x_rad)
	var rest_q: Quaternion = b["rest"]
	# Apply q_drop first (horizontal -> vertical hanging), then q_swing in world space
	_skeleton.set_bone_pose_rotation(b["idx"] as int, rest_q * q_swing * q_drop)


func _set_bone_rot_world(key: String, x_rad: float, y_rad: float, z_rad: float) -> void:
	if not _bones.has(key) or _skeleton == null:
		return
	var b: Dictionary = _bones[key]
	var q_x := Quaternion(b["axis_x"] as Vector3, x_rad)
	var q_y := Quaternion(b["axis_y"] as Vector3, y_rad)
	var q_z := Quaternion(b["axis_z"] as Vector3, z_rad)
	var rest_q: Quaternion = b["rest"]
	_skeleton.set_bone_pose_rotation(b["idx"] as int, rest_q * q_x * q_y * q_z)


func _pick_8way_run_anim(inp: Vector2) -> String:
	var fwd: bool = inp.y > 0.3
	var back: bool = inp.y < -0.3
	var left: bool = inp.x < -0.3
	var right: bool = inp.x > 0.3

	if fwd and left:
		return "rifle_run_forward_left"
	if fwd and right:
		return "rifle_run_forward_right"
	if back and left:
		return "rifle_run_backward_left"
	if back and right:
		return "rifle_run_backward_right"
	if fwd:
		return "rifle_run_forward"
	if back:
		return "rifle_run_backward"
	if left:
		return "rifle_run_left"
	if right:
		return "rifle_run_right"
	return "rifle_run_forward"


func _play_one_shot(anim_name: String, blend: float) -> void:
	if _anim_player == null or not _anim_player.has_animation(anim_name):
		return
	_anim_player.speed_scale = 1.0
	var anim: Animation = _anim_player.get_animation(anim_name)
	_one_shot_timer = anim.length if anim != null else 0.6
	_play_anim(anim_name, blend, true)


func _play_anim(anim_name: String, blend: float, force_restart: bool) -> void:
	if _in_vehicle_lock:
		return
	if _anim_player == null or not _anim_player.has_animation(anim_name):
		return
	if _current_anim == anim_name and not force_restart and _anim_player.is_playing():
		return
	_current_anim = anim_name
	_anim_player.play(anim_name, blend)


func _get_raw_move_input() -> Vector2:
	var x: float = 0.0
	var y: float = 0.0
	if Input.is_key_pressed(KEY_A):
		x -= 1.0
	if Input.is_key_pressed(KEY_D):
		x += 1.0
	if Input.is_key_pressed(KEY_W):
		y += 1.0
	if Input.is_key_pressed(KEY_S):
		y -= 1.0
	return Vector2(x, y)


func get_camera_relative_input() -> Vector3:
	if camera == null:
		camera = _resolve_camera()
	var basis_ref: Basis = camera.global_transform.basis if camera else global_transform.basis

	var forward: Vector3 = -basis_ref.z
	forward.y = 0.0
	forward = forward.normalized()

	var right: Vector3 = basis_ref.x
	right.y = 0.0
	right = right.normalized()

	var input_dir: Vector3 = Vector3.ZERO
	if Input.is_key_pressed(KEY_A):
		input_dir -= right
	if Input.is_key_pressed(KEY_D):
		input_dir += right
	if Input.is_key_pressed(KEY_W):
		input_dir += forward
	if Input.is_key_pressed(KEY_S):
		input_dir -= forward
	return input_dir


func _unhandled_input(event: InputEvent) -> void:
	if _ui_panel_lock:
		return
	if _is_dead:
		if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * MOUSE_SENSITIVITY)
		if camera_pivot != null:
			camera_pivot.rotate_x(-event.relative.y * MOUSE_SENSITIVITY)
			camera_pivot.rotation.x = clampf(camera_pivot.rotation.x, deg_to_rad(camera_pitch_min_deg), deg_to_rad(camera_pitch_max_deg))
		elif camera != null:
			camera.rotate_x(-event.relative.y * MOUSE_SENSITIVITY)
			camera.rotation.x = clampf(camera.rotation.x, deg_to_rad(camera_pitch_min_deg), deg_to_rad(camera_pitch_max_deg))

	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
		elif event.keycode == KEY_G:
			gravity_enabled = not gravity_enabled
		elif event.keycode == KEY_C:
			toggle_on_foot_camera_mode()
			get_viewport().set_input_as_handled()
		elif event.keycode == KEY_H and _has_picked_up_gun:
			set_armed(not has_gun)
		elif event.keycode == KEY_V and not has_gun and _uses_mannequin_unarmed:
			_play_one_shot("wave", 0.12)
		elif event.keycode == KEY_CTRL:
			_is_crouching = not _is_crouching
			if has_gun and _uses_henry_anims:
				_play_one_shot("pistol_stand_to_kneel" if _is_crouching else "pistol_kneel_to_stand", 0.1)


func toggle_on_foot_camera_mode() -> void:
	if _on_foot_cam_mode == OnFootCameraMode.THIRD_PERSON:
		_on_foot_cam_mode = OnFootCameraMode.FPP
		set_head_hidden_for_fpp(true)
		if camera != null:
			camera.near = on_foot_fpp_near
	else:
		_on_foot_cam_mode = OnFootCameraMode.THIRD_PERSON
		set_head_hidden_for_fpp(false)


func set_ui_panel_lock(locked: bool) -> void:
	_ui_panel_lock = locked
	if locked:
		velocity = Vector3.ZERO


func is_ui_panel_locked() -> bool:
	return _ui_panel_lock


func set_vehicle_lock(locked: bool) -> void:
	_in_vehicle_lock = locked
	if locked:
		_saved_on_foot_cam_mode = _on_foot_cam_mode
		set_head_hidden_for_fpp(false)
		velocity = Vector3.ZERO
		_one_shot_timer = 0.0
		_current_anim = ""
		if _anim_player != null:
			_anim_player.stop()
			_anim_player.active = false
		if model != null:
			model.position = _model_base_pos
			model.rotation = Vector3.ZERO
	else:
		set_head_hidden_for_fpp(_saved_on_foot_cam_mode == OnFootCameraMode.FPP)
		_on_foot_cam_mode = _saved_on_foot_cam_mode
		_reset_skeleton_to_rest()
		if _anim_player != null:
			_anim_player.active = true
		_current_anim = ""
		if _anim_player != null:
			if has_gun and _uses_henry_anims:
				_play_anim("rifle_idle", 0.12, true)
			elif _uses_mannequin_unarmed:
				_play_anim("idle", 0.12, true)


func get_hips_height_offset() -> float:
	if _skeleton != null and _bones.has("hips"):
		var idx: int = int(_bones["hips"]["idx"])
		# Return true world-space meters (accounts for both Sketchfab_model 1.6139 and Player 0.805 scales)
		var hips_world: Vector3 = (_skeleton.global_transform * _skeleton.get_bone_global_rest(idx)).origin
		var world_dy: float = hips_world.y - global_position.y
		if world_dy > 0.35 and world_dy < 2.5:
			return world_dy
	return 1.306


func set_head_hidden_for_fpp(hidden: bool) -> void:
	if _skeleton == null:
		return
	var head_idx: int = _skeleton.find_bone("Head_6")
	if head_idx < 0:
		return
	# Henry is a single combined mesh (Object_0), so collapsing only Head_6 hides
	# head/hair/face interior polygons in FPP while keeping torso, arms & hands visible.
	_skeleton.set_bone_pose_scale(head_idx, Vector3(0.001, 0.001, 0.001) if hidden else Vector3.ONE)


func set_door_reach_pose(active: bool, handle_world: Vector3 = Vector3.ZERO, use_right_hand: bool = true) -> void:
	if not active:
		return
	if _anim_player != null:
		_anim_player.stop()
	_reset_skeleton_to_rest()
	_set_bone_rot_world("spine", 0.14, 0.0, 0.0)
	_set_bone_rot_world("chest", 0.10, 0.0, 0.0)
	if use_right_hand:
		_aim_arm_at_world_target(false, handle_world)
		_set_arm_drop_then_swing("arm_l", 1.25, 0.12)
		_set_bone_rot_world("forearm_l", 0.28, 0.0, 0.0)
	else:
		_aim_arm_at_world_target(true, handle_world)
		_set_arm_drop_then_swing("arm_r", -1.25, 0.12)
		_set_bone_rot_world("forearm_r", 0.28, 0.0, 0.0)


func set_duck_pose(active: bool) -> void:
	if not active:
		return
	if _anim_player != null:
		_anim_player.stop()
	_reset_skeleton_to_rest()
	# Deep duck/crouch to clear door frame & roof liner cleanly while sliding in/out
	_set_bone_rot_world("spine", 0.34, 0.0, 0.0)
	_set_bone_rot_world("chest", 0.24, 0.0, 0.0)
	_set_bone_rot_world("thigh_l", 1.05, 0.0, 0.08)
	_set_bone_rot_world("thigh_r", 1.05, 0.0, -0.08)
	_set_bone_rot_world("shin_l", -1.20, 0.0, 0.0)
	_set_bone_rot_world("shin_r", -1.20, 0.0, 0.0)
	_set_arm_drop_then_swing("arm_l", 1.22, 0.45)
	_set_arm_drop_then_swing("arm_r", -1.22, 0.45)
	_set_bone_rot_world("forearm_l", 0.72, 0.0, 0.0)
	_set_bone_rot_world("forearm_r", 0.72, 0.0, 0.0)


func _aim_arm_at_world_target(is_left: bool, target_world: Vector3) -> void:
	var arm_key: String = "arm_l" if is_left else "arm_r"
	var fore_key: String = "forearm_l" if is_left else "forearm_r"
	if _skeleton == null or not _bones.has(arm_key) or not _bones.has(fore_key):
		return
	var arm_idx: int = int(_bones[arm_key]["idx"])
	var arm_origin: Vector3 = (_skeleton.global_transform * _skeleton.get_bone_global_pose(arm_idx)).origin
	var to_t: Vector3 = target_world - arm_origin
	if to_t.length_squared() < 0.0001:
		return
	var local_dir: Vector3 = global_transform.basis.inverse() * to_t.normalized()
	var pitch_x: float = clampf(atan2(-local_dir.z, maxf(0.05, -local_dir.y)) * 0.85, -0.6, 1.55)
	var drop_z: float = 1.28 if is_left else -1.28
	if local_dir.y > -0.15:
		pitch_x = clampf(1.25 + local_dir.y * 0.8, 0.85, 1.9)
	_set_arm_drop_then_swing(arm_key, drop_z, pitch_x)
	var dist_m: float = clampf(to_t.length(), 0.25, 0.85)
	var bend: float = clampf(lerpf(0.95, 0.16, (dist_m - 0.25) / 0.60), 0.12, 1.05)
	_set_bone_rot_world(fore_key, bend, 0.0, 0.0)


func _blend_bone_rot_world(skel: Skeleton3D, key: String, x_rad: float, y_rad: float, z_rad: float, blend: float) -> void:
	if skel == null or not _bones.has(key):
		return
	var b: Dictionary = _bones[key]
	var idx: int = int(b["idx"])
	var q_x := Quaternion(b["axis_x"] as Vector3, x_rad)
	var q_y := Quaternion(b["axis_y"] as Vector3, y_rad)
	var q_z := Quaternion(b["axis_z"] as Vector3, z_rad)
	var rest_q: Quaternion = b["rest"] as Quaternion
	var target_q: Quaternion = rest_q * q_x * q_y * q_z
	var b_clamped: float = clampf(blend, 0.0, 1.0)
	if b_clamped >= 0.999:
		skel.set_bone_pose_rotation(idx, target_q)
	else:
		var cur_q: Quaternion = skel.get_bone_pose_rotation(idx)
		skel.set_bone_pose_rotation(idx, cur_q.slerp(target_q, b_clamped))


func _blend_arm_drop_then_swing(skel: Skeleton3D, key: String, drop_z_rad: float, swing_x_rad: float, blend: float) -> void:
	if skel == null or not _bones.has(key):
		return
	var b: Dictionary = _bones[key]
	var idx: int = int(b["idx"])
	var q_drop := Quaternion(b["axis_z"] as Vector3, drop_z_rad)
	var q_swing := Quaternion(b["axis_x"] as Vector3, swing_x_rad)
	var rest_q: Quaternion = b["rest"] as Quaternion
	var target_q: Quaternion = rest_q * q_swing * q_drop
	var b_clamped: float = clampf(blend, 0.0, 1.0)
	if b_clamped >= 0.999:
		skel.set_bone_pose_rotation(idx, target_q)
	else:
		var cur_q: Quaternion = skel.get_bone_pose_rotation(idx)
		skel.set_bone_pose_rotation(idx, cur_q.slerp(target_q, b_clamped))


func set_duck_step_pose(inner_leg_t: float, outer_leg_t: float, is_left_door: bool, duck_t: float) -> void:
	if _skeleton == null or _bones.is_empty():
		return
	if _anim_player != null:
		_anim_player.stop()
	var d: float = clampf(duck_t, 0.0, 1.0)
	# Duck spine/head forward ~25 deg (0.44 rad) to clear the door frame & roof liner
	_blend_bone_rot_world(_skeleton, "spine", 0.28 * d, 0.0, 0.0, 0.85)
	_blend_bone_rot_world(_skeleton, "chest", 0.16 * d, 0.0, 0.0, 0.85)
	# Sequential leg lift/bend: inner leg enters first, then outer leg follows
	var left_t: float = inner_leg_t if not is_left_door else outer_leg_t
	var right_t: float = inner_leg_t if is_left_door else outer_leg_t
	if is_left_door:
		# Standing on left (-X) entering cabin (+X): right leg is inner, left leg is outer
		right_t = inner_leg_t
		left_t = outer_leg_t
	else:
		left_t = inner_leg_t
		right_t = outer_leg_t
	_blend_bone_rot_world(_skeleton, "thigh_l", lerpf(0.15, 1.62, clampf(left_t, 0.0, 1.0)), 0.0, 0.06, 0.9)
	_blend_bone_rot_world(_skeleton, "shin_l", lerpf(-0.18, -1.05, clampf(left_t, 0.0, 1.0)), 0.0, 0.0, 0.9)
	_blend_bone_rot_world(_skeleton, "thigh_r", lerpf(0.15, 1.62, clampf(right_t, 0.0, 1.0)), 0.0, -0.06, 0.9)
	_blend_bone_rot_world(_skeleton, "shin_r", lerpf(-0.18, -1.05, clampf(right_t, 0.0, 1.0)), 0.0, 0.0, 0.9)
	_blend_arm_drop_then_swing(_skeleton, "arm_l", 1.24, lerpf(0.25, 0.55, d), 0.85)
	_blend_arm_drop_then_swing(_skeleton, "arm_r", -1.24, lerpf(0.25, 0.55, d), 0.85)
	_blend_bone_rot_world(_skeleton, "forearm_l", 0.72, 0.0, 0.0, 0.85)
	_blend_bone_rot_world(_skeleton, "forearm_r", 0.72, 0.0, 0.0, 0.85)


func apply_seated_pose(
	skeleton: Skeleton3D,
	seat_id: StringName,
	blend: float = 1.0,
	wheel_l_world: Vector3 = Vector3.ZERO,
	wheel_r_world: Vector3 = Vector3.ZERO,
	has_wheel_targets: bool = false,
	steer: float = 0.0
) -> void:
	var target_skel: Skeleton3D = skeleton if skeleton != null else _skeleton
	if target_skel == null or _bones.is_empty():
		return
	var b: float = clampf(blend, 0.0, 1.0)
	var is_driver: bool = (seat_id == &"FL")
	var is_rear: bool = (seat_id == &"RL" or seat_id == &"RR")

	# Lock hips origin so pelvis stays flush on the seat cushion
	if _bones.has("hips") and _has_hips_rest:
		var hip_idx: int = int(_bones["hips"]["idx"])
		var cur_pos: Vector3 = target_skel.get_bone_pose_position(hip_idx)
		target_skel.set_bone_pose_position(hip_idx, cur_pos.lerp(_hips_rest_pos, b))

	# Legs calibrated for smaller player scale & floorboard Y=0.48..0.60 (feet stay ABOVE floorboard!)
	# Front seats: thigh +94 deg (1.64 rad, knee slightly raised), shin -52 deg (-0.91 rad toward pedals)
	# Rear seats: thigh +86 deg (1.50 rad), shin -76 deg (-1.33 rad tucked cleanly behind front seats)
	var thigh_x: float = 1.50 if is_rear else 1.64
	var shin_x: float = -1.33 if is_rear else -0.91
	_blend_bone_rot_world(target_skel, "thigh_l", thigh_x, 0.0, 0.07, b)
	_blend_bone_rot_world(target_skel, "thigh_r", thigh_x, 0.0, -0.07, b)
	_blend_bone_rot_world(target_skel, "shin_l", shin_x, 0.0, 0.0, b)
	_blend_bone_rot_world(target_skel, "shin_r", shin_x, 0.0, 0.0, b)

	# Straighten head & subtle backrest recline below roof liner
	_blend_bone_rot_world(target_skel, "spine", -0.10, 0.0, 0.0, b)
	_blend_bone_rot_world(target_skel, "chest", -0.08, 0.0, 0.0, b)

	if is_driver:
		if has_wheel_targets and b >= 0.9:
			_aim_arm_at_world_target(true, wheel_l_world)
			_aim_arm_at_world_target(false, wheel_r_world)
		else:
			var s: float = clampf(steer, -0.5, 0.5)
			_blend_arm_drop_then_swing(target_skel, "arm_l", 1.28, 1.14 + s * 0.28, b)
			_blend_arm_drop_then_swing(target_skel, "arm_r", -1.28, 1.14 - s * 0.28, b)
			_blend_bone_rot_world(target_skel, "forearm_l", 0.44, 0.0, 0.0, b)
			_blend_bone_rot_world(target_skel, "forearm_r", 0.44, 0.0, 0.0, b)
	else:
		# Relaxed passenger lap/armrest pose
		_blend_arm_drop_then_swing(target_skel, "arm_l", 1.28, 0.48, b)
		_blend_arm_drop_then_swing(target_skel, "arm_r", -1.28, 0.48, b)
		_blend_bone_rot_world(target_skel, "forearm_l", 0.90, 0.0, 0.0, b)
		_blend_bone_rot_world(target_skel, "forearm_r", 0.90, 0.0, 0.0, b)


func set_vehicle_seat_pose(active: bool, is_driver: bool = false, steer: float = 0.0) -> void:
	if active:
		velocity = Vector3.ZERO
		_is_crouching = false
		_one_shot_timer = 0.0
		_current_anim = ""
		if _anim_player != null:
			_anim_player.stop()
		if model != null:
			model.position = _model_base_pos
			model.rotation = Vector3.ZERO
		apply_seated_pose(_skeleton, &"FL" if is_driver else &"FR", 1.0, Vector3.ZERO, Vector3.ZERO, false, steer)
	else:
		set_head_hidden_for_fpp(false)
		_reset_skeleton_to_rest()
		if model != null:
			model.position = _model_base_pos
			model.rotation = Vector3.ZERO
		_current_anim = ""
		if _anim_player != null:
			if has_gun and _uses_henry_anims:
				_play_anim("rifle_idle", 0.12, true)
			elif _uses_mannequin_unarmed:
				_play_anim("idle", 0.12, true)


func update_vehicle_seat_pose(
	is_driver: bool,
	steer: float,
	wheel_l_world: Vector3 = Vector3.ZERO,
	wheel_r_world: Vector3 = Vector3.ZERO,
	has_wheel_targets: bool = false,
	seat_id: StringName = &"FL"
) -> void:
	var resolved_seat: StringName = seat_id if seat_id != &"" else (&"FL" if is_driver else &"FR")
	apply_seated_pose(_skeleton, resolved_seat, 1.0, wheel_l_world, wheel_r_world, has_wheel_targets, steer)
