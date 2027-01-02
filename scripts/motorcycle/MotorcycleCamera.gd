class_name MotorcycleCamera
extends Node3D

## Dedicated smooth motorcycle chase camera with mouse orbit, speed FOV pull-back,
## auto-align behind the bike, and SpringArm3D collision avoidance.

@export var target_height: float = 1.65
@export var base_spring_length: float = 5.4
@export var max_spring_length: float = 6.9
@export var base_fov: float = 72.0
@export var max_fov: float = 86.0
@export var follow_smooth: float = 12.0
@export var mouse_sensitivity: float = 0.0028
@export var pitch_min_deg: float = -35.0
@export var pitch_max_deg: float = 28.0
@export var auto_align_delay: float = 1.4
@export var auto_align_speed: float = 2.8
@export var collision_mask: int = 1
@export var spring_margin: float = 0.35

var _bike: Node3D = null
var _spring_arm: SpringArm3D = null
var _camera: Camera3D = null
var _saved_player_camera: Camera3D = null
var _active: bool = false

var _yaw: float = 0.0
var _pitch: float = -0.18
var _idle_mouse_timer: float = 0.0


func setup(bike_root: Node3D) -> void:
	_bike = bike_root
	top_level = true

	_spring_arm = get_node_or_null("SpringArm3D") as SpringArm3D
	if _spring_arm == null:
		_spring_arm = SpringArm3D.new()
		_spring_arm.name = "SpringArm3D"
		add_child(_spring_arm)
	_spring_arm.collision_mask = collision_mask
	_spring_arm.spring_length = base_spring_length
	_spring_arm.margin = spring_margin
	if _bike is CollisionObject3D:
		_spring_arm.add_excluded_object((_bike as CollisionObject3D).get_rid())

	_camera = _spring_arm.get_node_or_null("BikeCamera") as Camera3D
	if _camera == null:
		_camera = Camera3D.new()
		_camera.name = "BikeCamera"
		_spring_arm.add_child(_camera)
	_camera.fov = base_fov
	_camera.current = false

	_snap_behind_bike()


func exclude_body(body: CollisionObject3D) -> void:
	if _spring_arm != null and body != null:
		_spring_arm.add_excluded_object(body.get_rid())


func activate(player_camera: Camera3D) -> void:
	_saved_player_camera = player_camera
	_active = true
	_idle_mouse_timer = 0.0
	_snap_behind_bike()
	if _camera != null:
		_camera.current = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func deactivate() -> void:
	_active = false
	if _saved_player_camera != null and is_instance_valid(_saved_player_camera):
		_saved_player_camera.current = true
	elif _camera != null:
		_camera.current = false
	_saved_player_camera = null
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func is_active() -> bool:
	return _active


func get_camera() -> Camera3D:
	return _camera


func handle_input(event: InputEvent) -> void:
	if not _active:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_yaw -= event.relative.x * mouse_sensitivity
		_pitch = clampf(
			_pitch - event.relative.y * mouse_sensitivity,
			deg_to_rad(pitch_min_deg),
			deg_to_rad(pitch_max_deg)
		)
		_idle_mouse_timer = 0.0


func update_camera(speed_mps: float, lean_rad: float, delta: float) -> void:
	if _bike == null or _spring_arm == null or _camera == null:
		return

	var target_pos: Vector3 = _bike.global_position + Vector3(0.0, target_height, 0.0)
	global_position = global_position.lerp(target_pos, 1.0 - exp(-follow_smooth * delta))

	if _active:
		_idle_mouse_timer += delta
		if _idle_mouse_timer >= auto_align_delay and absf(speed_mps) > 1.2:
			var behind_yaw: float = _get_bike_behind_yaw()
			_yaw = lerp_angle(_yaw, behind_yaw, 1.0 - exp(-auto_align_speed * delta))

	# Subtle camera bank (~12% of bike lean) for dynamic riding feel without motion sickness.
	var cam_roll: float = lean_rad * 0.12 if _active else 0.0
	global_rotation = Vector3(_pitch, _yaw, cam_roll)

	var spd_ratio: float = clampf(absf(speed_mps) / 36.0, 0.0, 1.0)
	var desired_len: float = lerpf(base_spring_length, max_spring_length, spd_ratio)
	var desired_fov: float = lerpf(base_fov, max_fov, spd_ratio)
	var zoom_a: float = 1.0 - exp(-6.0 * delta)
	_spring_arm.spring_length = lerpf(_spring_arm.spring_length, desired_len, zoom_a)
	_camera.fov = lerpf(_camera.fov, desired_fov, zoom_a)


func _snap_behind_bike() -> void:
	if _bike == null:
		return
	global_position = _bike.global_position + Vector3(0.0, target_height, 0.0)
	_yaw = _get_bike_behind_yaw()
	_pitch = deg_to_rad(-11.0)
	global_rotation = Vector3(_pitch, _yaw, 0.0)


func _get_bike_behind_yaw() -> float:
	# Bike faces +Z; SpringArm3D extends along local +Z behind the camera look (-Z).
	# So aligning camera -Z with bike +Z requires yaw = atan2(-fwd.x, -fwd.z).
	var fwd: Vector3 = _bike.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.0001:
		return _yaw
	fwd = fwd.normalized()
	return atan2(-fwd.x, -fwd.z)
