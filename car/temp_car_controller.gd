extends CharacterBody3D

const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

@export_group("Engine & Braking")
@export var max_speed: float = 26.4 # ~95 km/h capped
@export var reverse_max_speed: float = 8.9 # ~32 km/h capped
@export var acceleration: float = 30.0
@export var low_speed_pickup: float = 1.65
@export var brake_deceleration: float = 38.0
@export var coast_deceleration: float = 7.0
@export var gravity: float = 24.0
@export var spawn_clearance: float = 0.05

@export_group("Steering & Grip")
@export var steer_speed: float = 2.9
@export var steer_response: float = 7.5
@export var steer_return_speed: float = 10.0
@export var high_speed_steer_scale: float = 0.62
@export var lateral_grip: float = 13.0

@export_group("Drifting & Handbrake")
@export var drift_entry_speed: float = 5.0
@export var drift_hold_min_speed: float = 1.5
@export var drift_rear_grip: float = 1.35
@export var grip_recovery_rate: float = 8.0
@export var drift_yaw_boost: float = 2.15
@export var donut_spin_yaw: float = 3.4
@export var drift_yaw_damping: float = 7.5
@export var drift_speed_retain: float = 0.985

@export_group("Suspension (Spring-Damper)")
@export var spring_stiffness: float = 55.0
@export var spring_damping: float = 11.0
@export var max_suspension_travel: float = 0.12
@export var pitch_sensitivity: float = 0.0032
@export var roll_sensitivity: float = 0.0045
@export var max_pitch_rad: float = 0.075
@export var max_roll_rad: float = 0.105
@export var wheel_radius: float = 0.34

@export_group("Interaction")
@export var enter_distance: float = 5.5
@export var allow_arrow_keys_anytime: bool = true

@onready var body_pivot: Node3D = get_node_or_null("BodyPivot") as Node3D
@onready var wheel_fl: Node3D = get_node_or_null("WheelFL") as Node3D
@onready var wheel_fr: Node3D = get_node_or_null("WheelFR") as Node3D
@onready var wheel_rl: Node3D = get_node_or_null("WheelRL") as Node3D
@onready var wheel_rr: Node3D = get_node_or_null("WheelRR") as Node3D
@onready var car_camera: Camera3D = get_node_or_null("CarCamera") as Camera3D

var _steer_smoothed: float = 0.0
var _yaw_rate: float = 0.0
var _current_lateral_grip: float = 13.0
var _is_drifting: bool = false
var _is_occupied: bool = false
var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _terrain: Node = null

# Spring-damper suspension state
var _body_base_y: float = 0.0
var _heave: float = 0.0
var _heave_vel: float = 0.0
var _pitch: float = 0.0
var _pitch_vel: float = 0.0
var _roll: float = 0.0
var _roll_vel: float = 0.0
var _prev_vel_xz: Vector2 = Vector2.ZERO
var _prev_vel_y: float = 0.0
var _gearbox: Node = null


func _ready() -> void:
	floor_stop_on_slope = true
	floor_max_angle = deg_to_rad(50.0)
	floor_snap_length = 0.6
	safe_margin = 0.08

	if body_pivot != null:
		_body_base_y = body_pivot.position.y

	_player = _find_player()
	_terrain = _find_terrain()
	var gear_ratios_typed: Array[float] = [0.64, 0.92, 1.00, 0.88, 0.78]
	var upshift_speeds_typed: Array[float] = [22.0, 42.0, 62.0, 80.0, 95.0]
	var hold_times_typed: Array[float] = [0.55, 0.65, 0.75, 0.90, 99.0]
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.COMPACT_HATCH,
		float(max_speed * 3.6),
		float(max_speed * 3.6 * 1.15),
		float(reverse_max_speed * 3.6),
		gear_ratios_typed,
		0.42,
		-10.5,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		3.55,
		"res://Ca SOUND/gear_shift_khachak.wav",
		upshift_speeds_typed,
		0.60,
		hold_times_typed,
		8.0
	)
	if _gearbox != null:
		_gearbox.call("configure_tuning", 820.0, 6200.0, 1.0, 0.96, 0.78, 0.28, &"Vehicles", 62.0)
	call_deferred("_deferred_spawn_snap")


func _deferred_spawn_snap() -> void:
	await get_tree().process_frame
	_terrain = _find_terrain()
	_snap_to_terrain_start()


func _find_terrain() -> Node:
	var parent_node := get_parent()
	if parent_node == null:
		return null
	return parent_node.get_node_or_null("Terrain3D")


func _get_terrain_height(world_pos: Vector3) -> float:
	if _terrain == null:
		_terrain = _find_terrain()
	if _terrain == null:
		return NAN
	var data = _terrain.get("data")
	if data != null and data.has_method("get_height"):
		var h: float = data.get_height(world_pos)
		if not is_nan(h) and absf(h) < 10000.0:
			return h
	return NAN


func _snap_to_terrain_start() -> void:
	var h := _get_terrain_height(global_position)
	if not is_nan(h):
		global_position.y = h + spawn_clearance
		velocity.y = 0.0


func _clamp_above_terrain() -> void:
	var h := _get_terrain_height(global_position)
	if not is_nan(h) and global_position.y < h + 0.02:
		global_position.y = h + 0.02
		if velocity.y < 0.0:
			velocity.y = 0.0


func _find_player() -> CharacterBody3D:
	var parent_node := get_parent()
	if parent_node == null:
		return null
	return parent_node.get_node_or_null("Player") as CharacterBody3D


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F:
			_toggle_enter_exit()
		elif _is_occupied and _gearbox != null and bool(_gearbox.call("handle_manual_shift_input", event)):
			get_viewport().set_input_as_handled()


func _toggle_enter_exit() -> void:
	if _player == null:
		_player = _find_player()
	if _player == null:
		return

	if not _is_occupied:
		if global_position.distance_to(_player.global_position) <= enter_distance:
			_is_occupied = true
			if _gearbox != null:
				_gearbox.call("set_occupied", true)
			_player_camera = _player.get_node_or_null("%Camera3D") as Camera3D
			_player.visible = false
			_player.set_physics_process(false)
			var p_col := _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
			if p_col:
				p_col.disabled = true
			if car_camera:
				car_camera.current = true
	else:
		_is_occupied = false
		if _gearbox != null:
			_gearbox.call("set_occupied", false)
		_player.global_position = global_position + global_transform.basis.x * -2.2 + Vector3(0.0, 0.5, 0.0)
		_player.visible = true
		_player.set_physics_process(true)
		var p_col := _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if p_col:
			p_col.disabled = false
		if _player_camera:
			_player_camera.current = true
		elif car_camera:
			car_camera.current = false


func _physics_process(delta: float) -> void:
	var throttle := 0.0
	var steer_raw := 0.0
	var handbrake := false

	if _is_occupied:
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			throttle += 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			throttle -= 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			steer_raw += 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			steer_raw -= 1.0
		handbrake = Input.is_key_pressed(KEY_SPACE)
	elif allow_arrow_keys_anytime:
		if Input.is_key_pressed(KEY_UP):
			throttle += 1.0
		if Input.is_key_pressed(KEY_DOWN):
			throttle -= 1.0
		if Input.is_key_pressed(KEY_LEFT):
			steer_raw += 1.0
		if Input.is_key_pressed(KEY_RIGHT):
			steer_raw -= 1.0
		handbrake = Input.is_key_pressed(KEY_B)

	# 1. Smooth steering input (no snappy/jerky turns)
	var steer_rate := steer_response if absf(steer_raw) > 0.05 else steer_return_speed
	_steer_smoothed = lerpf(_steer_smoothed, steer_raw, minf(1.0, steer_rate * delta))

	var forward_dir := -global_transform.basis.z
	forward_dir.y = 0.0
	forward_dir = forward_dir.normalized()

	var right_dir := global_transform.basis.x
	right_dir.y = 0.0
	right_dir = right_dir.normalized()

	var vel_xz := Vector3(velocity.x, 0.0, velocity.z)
	var fwd_speed := vel_xz.dot(forward_dir)
	var lat_speed := vel_xz.dot(right_dir)
	var gear_mult: float = 1.0
	if _gearbox != null:
		gear_mult = float(_gearbox.call("update_transmission", fwd_speed, throttle if _is_occupied else 0.0, false, delta))

	# 2. Controlled drift / handbrake-turn detection with hysteresis for smooth donuts
	var braking_while_turning := (throttle < -0.1 and fwd_speed > drift_entry_speed) or handbrake
	var min_req_speed := drift_hold_min_speed if _is_drifting else drift_entry_speed
	var grounded := is_on_floor() or not is_nan(_get_terrain_height(global_position)) and global_position.y <= _get_terrain_height(global_position) + 0.35
	_is_drifting = grounded and absf(fwd_speed) > min_req_speed and absf(_steer_smoothed) > 0.2 and braking_while_turning

	# 3. Longitudinal acceleration / braking / coasting
	if handbrake and not _is_drifting:
		fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * delta)
	elif _is_drifting:
		# Retain momentum cleanly during a drift/power-slide while allowing throttle modulation
		var drift_target := fwd_speed * pow(drift_speed_retain, delta * 60.0)
		if throttle > 0.0:
			drift_target = move_toward(fwd_speed, max_speed * 0.85, acceleration * 0.72 * delta)
		elif throttle < 0.0:
			drift_target = move_toward(fwd_speed, 0.0, brake_deceleration * 0.4 * delta)
		fwd_speed = drift_target
	elif throttle > 0.0:
		if fwd_speed < -0.5:
			fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * delta)
		else:
			var speed_ratio := clampf(fwd_speed / max_speed, 0.0, 1.0)
			var pickup := lerpf(low_speed_pickup, 0.85, speed_ratio)
			fwd_speed = move_toward(fwd_speed, max_speed, acceleration * pickup * gear_mult * delta)
	elif throttle < 0.0:
		if fwd_speed > 0.5:
			fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * delta)
		else:
			fwd_speed = move_toward(fwd_speed, -reverse_max_speed, acceleration * 0.8 * delta)
	else:
		fwd_speed = move_toward(fwd_speed, 0.0, coast_deceleration * delta)

	# 4. Steering & yaw with controlled drift spin / donut support
	var speed_norm := clampf(absf(fwd_speed) / max_speed, 0.0, 1.0)
	var low_speed_factor := clampf(absf(fwd_speed) / 3.0, 0.0, 1.0)
	var high_speed_factor := lerpf(1.0, high_speed_steer_scale, speed_norm)
	var turn_dir := 1.0 if fwd_speed >= -0.1 else -1.0

	var target_yaw_rate := _steer_smoothed * steer_speed * low_speed_factor * high_speed_factor * turn_dir
	if _is_drifting:
		# Allow tight corner rotation and donuts when holding handbrake + steer
		var spin_target := _steer_smoothed * donut_spin_yaw * turn_dir
		var drift_target_yaw := lerpf(target_yaw_rate * drift_yaw_boost, spin_target, 0.55 if handbrake else 0.25)
		var slip_angle := atan2(lat_speed, maxf(1.5, absf(fwd_speed)))
		var counter_stabilizer := clampf(-slip_angle * 0.35, -0.45, 0.45)
		_yaw_rate = lerpf(_yaw_rate, drift_target_yaw + counter_stabilizer, minf(1.0, drift_yaw_damping * delta))
	else:
		_yaw_rate = lerpf(_yaw_rate, target_yaw_rate, minf(1.0, 11.0 * delta))

	rotate_y(_yaw_rate * delta)

	# Recompute basis after yaw rotation and smoothly transition lateral tire grip
	forward_dir = -global_transform.basis.z
	forward_dir.y = 0.0
	forward_dir = forward_dir.normalized()
	right_dir = global_transform.basis.x
	right_dir.y = 0.0
	right_dir = right_dir.normalized()

	var target_grip := drift_rear_grip if _is_drifting else lateral_grip
	_current_lateral_grip = lerpf(_current_lateral_grip, target_grip, minf(1.0, grip_recovery_rate * delta))
	lat_speed = move_toward(lat_speed, 0.0, _current_lateral_grip * maxf(1.0, absf(fwd_speed) * 0.22) * delta)

	var new_vel_xz := forward_dir * fwd_speed + right_dir * lat_speed
	velocity.x = new_vel_xz.x
	velocity.z = new_vel_xz.z

	if not is_on_floor():
		velocity.y = maxf(velocity.y - gravity * delta, -30.0)
	else:
		velocity.y = 0.0

	move_and_slide()
	_clamp_above_terrain()

	_update_suspension_and_wheels(forward_dir, right_dir, fwd_speed, delta)


func _update_suspension_and_wheels(forward_dir: Vector3, right_dir: Vector3, fwd_speed: float, delta: float) -> void:
	var cur_vel_xz := Vector2(velocity.x, velocity.z)
	var accel_xz := (cur_vel_xz - _prev_vel_xz) / maxf(0.001, delta)
	_prev_vel_xz = cur_vel_xz

	var accel_3d := Vector3(accel_xz.x, 0.0, accel_xz.y)
	var fwd_accel := accel_3d.dot(forward_dir)
	var lat_accel := accel_3d.dot(right_dir)

	var vertical_impulse := (velocity.y - _prev_vel_y) / maxf(0.001, delta)
	_prev_vel_y = velocity.y

	# Spring-damper integration for pitch, roll, and vertical heave
	var target_pitch := clampf(-fwd_accel * pitch_sensitivity, -max_pitch_rad, max_pitch_rad)
	var target_roll := clampf(lat_accel * roll_sensitivity, -max_roll_rad, max_roll_rad)
	var target_heave := clampf(-vertical_impulse * 0.0015, -max_suspension_travel, max_suspension_travel)

	_pitch_vel += ((-spring_stiffness * (_pitch - target_pitch)) - (spring_damping * _pitch_vel)) * delta
	_pitch = clampf(_pitch + _pitch_vel * delta, -max_pitch_rad * 1.2, max_pitch_rad * 1.2)

	_roll_vel += ((-spring_stiffness * (_roll - target_roll)) - (spring_damping * _roll_vel)) * delta
	_roll = clampf(_roll + _roll_vel * delta, -max_roll_rad * 1.2, max_roll_rad * 1.2)

	_heave_vel += ((-spring_stiffness * (_heave - target_heave)) - (spring_damping * _heave_vel)) * delta
	_heave = clampf(_heave + _heave_vel * delta, -max_suspension_travel, max_suspension_travel)

	if body_pivot != null:
		body_pivot.rotation.x = _pitch
		body_pivot.rotation.z = _roll
		body_pivot.position.y = _body_base_y + _heave

	# Front wheel visual steer angle & spin
	var visual_steer := _steer_smoothed * 0.45
	if wheel_fl:
		wheel_fl.rotation.y = visual_steer
	if wheel_fr:
		wheel_fr.rotation.y = visual_steer

	var spin_step := -(fwd_speed / maxf(0.1, wheel_radius)) * delta
	for w: Node3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
		if w != null:
			var wm := w.get_node_or_null("WheelMesh") as Node3D
			if wm != null:
				wm.rotate_x(spin_step)
