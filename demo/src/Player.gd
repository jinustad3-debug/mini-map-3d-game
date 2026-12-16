extends CharacterBody3D

@export_group("Movement")
@export var WALK_SPEED: float = 4.8
@export var RUN_SPEED: float = 8.0
@export var ACCELERATION: float = 18.0
@export var DECELERATION: float = 22.0
@export var TURN_SPEED: float = 12.0
@export var JUMP_VELOCITY: float = 8.5
@export var GRAVITY: float = 24.0
@export var MOUSE_SENSITIVITY: float = 0.0025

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

@onready var camera: Camera3D = _resolve_camera()
@onready var model: Node3D = get_node_or_null("Sketchfab_Scene") as Node3D

var _skeleton: Skeleton3D = null
var _bones: Dictionary = {} # key -> { "idx": int, "rest": Quaternion, "axis_x": Vector3, "axis_y": Vector3 }
var _anim_time: float = 0.0
var _idle_time: float = 0.0
var _blend_move: float = 0.0
var _blend_run: float = 0.0


func _ready() -> void:
	if camera:
		camera.current = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_setup_skeleton()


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
	for child in node.get_children():
		var found := _find_skeleton(child)
		if found != null:
			return found
	return null


func _setup_skeleton() -> void:
	if model == null:
		return
	_skeleton = _find_skeleton(model)
	if _skeleton == null:
		return

	var bone_keys := {
		"thigh_l": "leg_L.000",
		"shin_l": "leg_L.001",
		"thigh_r": "leg_R.000",
		"shin_r": "leg_R.001",
		"arm_l": "arm_L.000",
		"forearm_l": "arm_L.001",
		"arm_r": "arm_R.000",
		"forearm_r": "arm_R.001",
		"spine": "spine.000",
		"chest": "spine.001",
	}

	for key: String in bone_keys.keys():
		var prefix: String = bone_keys[key]
		var idx := _find_bone_by_prefix(prefix)
		if idx >= 0:
			var rest_t := _skeleton.get_bone_rest(idx)
			var g_rest := _skeleton.get_bone_global_rest(idx)
			var inv_basis := g_rest.basis.inverse()
			_bones[key] = {
				"idx": idx,
				"rest": rest_t.basis.get_rotation_quaternion(),
				"axis_x": (inv_basis * Vector3.RIGHT).normalized(),
				"axis_y": (inv_basis * Vector3.UP).normalized(),
			}


func _find_bone_by_prefix(prefix: String) -> int:
	if _skeleton == null:
		return -1
	for i in range(_skeleton.get_bone_count()):
		if _skeleton.get_bone_name(i).begins_with(prefix):
			return i
	return -1


func _physics_process(delta: float) -> void:
	var direction: Vector3 = get_camera_relative_input()
	var is_sprinting: bool = Input.is_key_pressed(KEY_SHIFT)
	var target_speed: float = RUN_SPEED if is_sprinting else WALK_SPEED

	var target_vel := Vector2(direction.x, direction.z)
	if target_vel.length() > 0.001:
		target_vel = target_vel.normalized() * target_speed
		velocity.x = move_toward(velocity.x, target_vel.x, ACCELERATION * delta)
		velocity.z = move_toward(velocity.z, target_vel.y, ACCELERATION * delta)
	else:
		velocity.x = move_toward(velocity.x, 0.0, DECELERATION * delta)
		velocity.z = move_toward(velocity.z, 0.0, DECELERATION * delta)

	if gravity_enabled:
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		elif Input.is_key_pressed(KEY_SPACE):
			velocity.y = JUMP_VELOCITY
	else:
		var fly_speed := target_speed
		if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE):
			velocity.y = fly_speed
		elif Input.is_key_pressed(KEY_Q):
			velocity.y = -fly_speed
		else:
			velocity.y = 0.0

	move_and_slide()

	_update_character_rotation(direction, delta)
	_update_procedural_animation(delta)


func _update_character_rotation(world_dir: Vector3, delta: float) -> void:
	if model == null:
		return
	var horiz := Vector3(world_dir.x, 0.0, world_dir.z)
	if horiz.length_squared() < 0.001:
		return
	var local_dir := global_transform.basis.inverse() * horiz.normalized()
	var target_yaw := atan2(local_dir.x, local_dir.z)
	model.rotation.y = lerp_angle(model.rotation.y, target_yaw, minf(1.0, TURN_SPEED * delta))


func _update_procedural_animation(delta: float) -> void:
	if _skeleton == null or _bones.is_empty():
		return

	var horiz_speed := Vector2(velocity.x, velocity.z).length()
	var target_move := clampf(horiz_speed / WALK_SPEED, 0.0, 1.0)
	var target_run := clampf((horiz_speed - WALK_SPEED) / maxf(0.1, RUN_SPEED - WALK_SPEED), 0.0, 1.0)
	if not is_on_floor():
		target_move *= 0.35

	_blend_move = lerpf(_blend_move, target_move, minf(1.0, 10.0 * delta))
	_blend_run = lerpf(_blend_run, target_run, minf(1.0, 8.0 * delta))

	var freq := lerpf(7.5, 12.5, _blend_run)
	if _blend_move > 0.02:
		_anim_time += delta * freq
	else:
		_idle_time += delta * 2.2

	var swing := sin(_anim_time)
	var swing_opp := -swing

	var leg_amp := lerpf(0.45, 0.80, _blend_run) * _blend_move
	var knee_amp := lerpf(0.55, 0.95, _blend_run) * _blend_move
	var arm_amp := lerpf(0.38, 0.72, _blend_run) * _blend_move
	var elbow_bend := lerpf(0.22, 0.75, _blend_run) * _blend_move

	# Legs
	_set_bone_swing("thigh_l", swing * leg_amp, 0.0)
	_set_bone_swing("thigh_r", swing_opp * leg_amp, 0.0)
	_set_bone_swing("shin_l", maxf(0.0, -swing) * knee_amp, 0.0)
	_set_bone_swing("shin_r", maxf(0.0, -swing_opp) * knee_amp, 0.0)

	# Arms (opposite to legs)
	_set_bone_swing("arm_l", swing_opp * arm_amp, 0.0)
	_set_bone_swing("arm_r", swing * arm_amp, 0.0)
	_set_bone_swing("forearm_l", -elbow_bend, 0.0)
	_set_bone_swing("forearm_r", -elbow_bend, 0.0)

	# Spine: idle breathing + subtle run lean & twist
	var idle_breath := sin(_idle_time) * 0.025 * (1.0 - _blend_move)
	var run_lean := 0.14 * _blend_run * _blend_move
	var torso_twist := swing * lerpf(0.05, 0.10, _blend_run) * _blend_move
	_set_bone_swing("spine", idle_breath + run_lean, torso_twist)
	_set_bone_swing("chest", idle_breath * 0.5, torso_twist * 0.5)


func _set_bone_swing(key: String, pitch_angle: float, yaw_angle: float) -> void:
	if not _bones.has(key):
		return
	var b: Dictionary = _bones[key]
	var q_pitch := Quaternion(b["axis_x"] as Vector3, pitch_angle)
	var q_yaw := Quaternion(b["axis_y"] as Vector3, yaw_angle)
	var rest_q: Quaternion = b["rest"]
	_skeleton.set_bone_pose_rotation(b["idx"] as int, rest_q * q_pitch * q_yaw)


# Returns the input vector relative to the camera on the XZ plane.
func get_camera_relative_input() -> Vector3:
	if camera == null:
		camera = _resolve_camera()
	var basis_ref: Basis = camera.global_transform.basis if camera else global_transform.basis

	var forward := -basis_ref.z
	forward.y = 0.0
	forward = forward.normalized()

	var right := basis_ref.x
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
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * MOUSE_SENSITIVITY)
		if camera:
			camera.rotate_x(-event.relative.y * MOUSE_SENSITIVITY)
			camera.rotation.x = clamp(camera.rotation.x, deg_to_rad(-80.0), deg_to_rad(80.0))

	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
		elif event.keycode == KEY_G:
			gravity_enabled = not gravity_enabled
		elif event.keycode == KEY_C:
			collision_enabled = not collision_enabled
