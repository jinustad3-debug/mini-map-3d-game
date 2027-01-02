extends VehicleBody3D

const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

@export var max_steer := 0.42
@export var steer_speed := 6.5
@export var steer_return_speed := 9.0
@export var engine_power := 12500.0
@export var max_speed_kmh: float = 130.0
@export var boost_max_speed_kmh: float = 148.0
@export var max_reverse_kmh: float = 38.0
@export var boost_multiplier: float = 1.25
@export var brake_power := 85.0
@export var handbrake_power := 45.0
@export var wheel_radius := 0.428

@export_group("Grip & Drift")
@export var front_friction_slip := 3.2
@export var rear_friction_slip := 3.0
@export var drift_front_slip := 3.2
@export var drift_rear_slip := 1.7
@export var wheel_roll := 0.0
@export var custom_com_y := -0.80
@export var body_linear_damp := 0.08
@export var body_angular_damp := 1.6

@export_group("Chase Camera & Mouse Orbit")
@export var mouse_sensitivity := 0.003
@export var camera_pitch_min := -0.35
@export var camera_pitch_max := 0.75
@export var camera_distance := 6.8
@export var camera_target_height := 1.25
@export var camera_follow_speed := 14.0
@export var camera_auto_return := true
@export var camera_auto_return_delay := 1.5
@export var camera_auto_return_speed := 2.5

@export_group("Terrain Floor Snap")
@export var terrain_sink_threshold := -0.25
@export var terrain_recover_offset := 0.02
@export var terrain_ray_mask := 1

@export_group("Interaction")
@export var enter_distance := 6.0
@export var drive_on_start := false

@onready var car_model: Node3D = get_node_or_null("CarModel") as Node3D
@onready var wheel_fl: VehicleWheel3D = get_node_or_null("FL") as VehicleWheel3D
@onready var wheel_fr: VehicleWheel3D = get_node_or_null("FR") as VehicleWheel3D
@onready var wheel_rl: VehicleWheel3D = get_node_or_null("RL") as VehicleWheel3D
@onready var wheel_rr: VehicleWheel3D = get_node_or_null("RR") as VehicleWheel3D
@onready var camera_pivot: Node3D = get_node_or_null("CameraPivot") as Node3D
@onready var chase_camera: Camera3D = get_node_or_null("CameraPivot/ChaseCamera") as Camera3D

var _is_occupied := false
var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _terrain: Node = null
var _cam_yaw := 0.0
var _cam_pitch := 0.22
var _idle_mouse_timer := 0.0
var _wheel_spin_angle := 0.0
var _vis_fl: Node3D = null
var _vis_fr: Node3D = null
var _vis_rl: Node3D = null
var _vis_rr: Node3D = null
var _vis_base_basis := {}
var _gearbox: Node = null


func _ready() -> void:
	can_sleep = false
	sleeping = false
	collision_layer = 2
	collision_mask = terrain_ray_mask
	linear_damp = body_linear_damp
	angular_damp = body_angular_damp
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, custom_com_y, 0.0)
	_apply_grip(false)
	_player = _find_player()
	_terrain = get_parent().get_node_or_null("Terrain3D") if get_parent() != null else null
	_cache_visual_wheels()
	var gear_ratios_typed: Array[float] = [0.68, 0.96, 1.05, 0.96, 0.86]
	var upshift_speeds_typed: Array[float] = [32.0, 62.0, 92.0, 115.0, 130.0]
	var hold_times_typed: Array[float] = [0.50, 0.60, 0.70, 0.85, 99.0]
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.GT3_FLAT6,
		max_speed_kmh,
		boost_max_speed_kmh,
		max_reverse_kmh,
		gear_ratios_typed,
		0.52,
		-8.2,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		3.45,
		"res://Ca SOUND/gear_shift_khachak.wav",
		upshift_speeds_typed,
		0.50,
		hold_times_typed,
		12.0
	)
	if _gearbox != null:
		_gearbox.call("configure_tuning", 900.0, 8800.0, 1.12, 1.10, 0.82, 0.25, &"Vehicles", 75.0)

	if camera_pivot != null:
		camera_pivot.top_level = true
		camera_pivot.global_position = global_position + Vector3(0.0, camera_target_height, 0.0)
	_cam_yaw = _get_car_yaw()

	if drive_on_start:
		_enter_car()


func _apply_grip(drifting: bool) -> void:
	var f_slip := drift_front_slip if drifting else front_friction_slip
	var r_slip := drift_rear_slip if drifting else rear_friction_slip
	for w: VehicleWheel3D in [wheel_fl, wheel_fr]:
		if w != null:
			w.wheel_friction_slip = f_slip
			w.wheel_roll_influence = wheel_roll
	for w: VehicleWheel3D in [wheel_rl, wheel_rr]:
		if w != null:
			w.wheel_friction_slip = r_slip
			w.wheel_roll_influence = wheel_roll


func _cache_visual_wheels() -> void:
	if car_model == null:
		return
	_vis_fl = car_model.find_child("3DWheel Front L", true, false) as Node3D
	_vis_fr = car_model.find_child("3DWheel Front R", true, false) as Node3D
	_vis_rl = car_model.find_child("3DWheel Rear L", true, false) as Node3D
	_vis_rr = car_model.find_child("3DWheel Rear R", true, false) as Node3D
	for w: Node3D in [_vis_fl, _vis_fr, _vis_rl, _vis_rr]:
		if w != null:
			_vis_base_basis[w.get_instance_id()] = w.basis


func _find_player() -> CharacterBody3D:
	var p := get_parent()
	if p == null:
		return null
	return p.get_node_or_null("Player") as CharacterBody3D


func _get_car_yaw() -> float:
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.0001:
		return global_rotation.y
	return atan2(-fwd.x, -fwd.z)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F:
			if _is_occupied:
				_exit_car()
			else:
				_try_enter_car()
			return
		elif _is_occupied and _gearbox != null and bool(_gearbox.call("handle_manual_shift_input", event)):
			get_viewport().set_input_as_handled()
			return

	if _is_occupied and event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_cam_yaw -= mm.relative.x * mouse_sensitivity
			_cam_pitch = clampf(_cam_pitch + mm.relative.y * mouse_sensitivity, camera_pitch_min, camera_pitch_max)
			_idle_mouse_timer = 0.0


func _try_enter_car() -> void:
	if _player == null:
		_player = _find_player()
	if _player == null:
		_enter_car()
		return
	if global_position.distance_to(_player.global_position) <= enter_distance:
		_enter_car()


func _enter_car() -> void:
	_is_occupied = true
	if _gearbox != null:
		_gearbox.call("set_occupied", true)
	_cam_yaw = _get_car_yaw()
	_idle_mouse_timer = 0.0
	if _player != null:
		_player_camera = _player.get_node_or_null("%Camera3D") as Camera3D
		_player.visible = false
		_player.set_physics_process(false)
		var p_col := _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if p_col:
			p_col.disabled = true
	if chase_camera != null:
		chase_camera.current = true


func _exit_car() -> void:
	_is_occupied = false
	if _gearbox != null:
		_gearbox.call("set_occupied", false)
	engine_force = 0.0
	brake = brake_power * 0.5
	if _player != null:
		_player.global_position = global_position + global_transform.basis.x * -2.4 + Vector3(0.0, 0.6, 0.0)
		_player.visible = true
		_player.set_physics_process(true)
		var p_col := _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if p_col:
			p_col.disabled = false
	if _player_camera != null:
		_player_camera.current = true
	elif chase_camera != null:
		chase_camera.current = false


func _physics_process(delta: float) -> void:
	var forward_speed := linear_velocity.dot(-global_transform.basis.z)

	if _is_occupied:
		var throttle := Input.get_axis("brake_reverse", "accelerate")
		var steer_input := Input.get_axis("steer_right", "steer_left")
		var is_handbrake := Input.is_action_pressed("handbrake")

		if absf(throttle) > 0.01 or absf(steer_input) > 0.01 or is_handbrake:
			sleeping = false

		var speed_mps := linear_velocity.length()
		var speed_factor := clampf(1.0 - (speed_mps / 85.0) * 0.22, 0.75, 1.0)
		var target_steer := clampf(steer_input * max_steer * speed_factor, -max_steer, max_steer)
		var cur_steer_rate := steer_speed if absf(steer_input) > 0.05 else steer_return_speed
		steering = clampf(move_toward(steering, target_steer, cur_steer_rate * delta), -max_steer, max_steer)

		# Handbrake drift: rear wheels brake + reduced rear slip while front keeps bite
		_apply_grip(is_handbrake)
		for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
			if w != null:
				w.brake = handbrake_power if (is_handbrake and (w == wheel_rl or w == wheel_rr)) else 0.0

		var is_boost: bool = Input.is_action_pressed("boost") if InputMap.has_action("boost") else Input.is_key_pressed(KEY_SHIFT)
		var speed_kmh: float = linear_velocity.length() * 3.6
		var top_spd: float = boost_max_speed_kmh if is_boost else max_speed_kmh
		var active_power: float = engine_power * (boost_multiplier if is_boost else 1.0)
		var gear_mult: float = 1.0
		if _gearbox != null:
			gear_mult = float(_gearbox.call("update_transmission", forward_speed, throttle, is_boost, delta))

		# Godot VehicleBody3D applies positive engine_force along +Z, so driving forward along -Z
		# requires negative engine_force (-1.0).
		if is_handbrake:
			engine_force = 0.0
			brake = 0.0
		elif throttle > 0.0:
			if speed_kmh < top_spd:
				brake = 0.0
				engine_force = -throttle * active_power * gear_mult
			else:
				engine_force = 0.0
				brake = 0.0
		elif throttle < 0.0:
			if forward_speed > 2.0:
				engine_force = 0.0
				brake = brake_power
			elif speed_kmh < max_reverse_kmh:
				brake = 0.0
				engine_force = -throttle * (engine_power * gear_mult)
			else:
				engine_force = 0.0
				brake = 0.0
		else:
			engine_force = 0.0
			brake = 0.0
	else:
		if _gearbox != null:
			_gearbox.call("update_transmission", forward_speed, 0.0, false, delta)
		_apply_grip(false)
		engine_force = 0.0
		brake = 0.0
		for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
			if w != null:
				w.brake = 0.0

	_clamp_above_terrain()
	_update_visual_wheels(forward_speed, delta)
	_update_orbit_camera(delta)


func _clamp_above_terrain() -> void:
	var terrain_y := NAN

	if _terrain == null and get_parent() != null:
		_terrain = get_parent().get_node_or_null("Terrain3D")
	if _terrain != null:
		var data = _terrain.get("data")
		if data != null and data.has_method("get_height"):
			var th: float = data.get_height(global_position)
			if not is_nan(th) and absf(th) < 10000.0:
				terrain_y = th

	if is_nan(terrain_y):
		var space_state := get_world_3d().direct_space_state
		if space_state != null:
			var from := global_position + Vector3.UP * 2.0
			var to := global_position + Vector3.DOWN * 20.0
			var q := PhysicsRayQueryParameters3D.create(from, to, terrain_ray_mask, [get_rid()])
			q.collide_with_areas = false
			q.collide_with_bodies = true
			var hit := space_state.intersect_ray(q)
			if not hit.is_empty():
				terrain_y = hit["position"].y

	# Only intervene if the car actually sinks below Terrain3D; never teleport during normal driving.
	if not is_nan(terrain_y) and global_position.y < terrain_y + terrain_sink_threshold:
		global_position.y = terrain_y + terrain_recover_offset
		if linear_velocity.y < 0.0:
			linear_velocity.y = 0.0


func _update_visual_wheels(forward_speed: float, delta: float) -> void:
	_wheel_spin_angle = fmod(_wheel_spin_angle + (forward_speed / maxf(0.1, wheel_radius)) * delta, TAU)
	for w: Node3D in [_vis_fl, _vis_fr, _vis_rl, _vis_rr]:
		if w == null or not _vis_base_basis.has(w.get_instance_id()):
			continue
		var base_b: Basis = _vis_base_basis[w.get_instance_id()]
		var is_front := (w == _vis_fl or w == _vis_fr)
		var is_right := (w == _vis_fr or w == _vis_rr)
		var spin_sign := -1.0 if is_right else 1.0
		var b := base_b
		if is_front:
			b = Basis(Vector3.UP, steering) * b
		w.basis = b * Basis(Vector3.RIGHT, _wheel_spin_angle * spin_sign)


func _update_orbit_camera(delta: float) -> void:
	if camera_pivot == null or chase_camera == null:
		return

	var target_pivot := global_position + Vector3(0.0, camera_target_height, 0.0)
	camera_pivot.global_position = camera_pivot.global_position.lerp(
		target_pivot,
		minf(1.0, camera_follow_speed * delta)
	)

	if _is_occupied and camera_auto_return:
		_idle_mouse_timer += delta
		if _idle_mouse_timer >= camera_auto_return_delay and linear_velocity.length() > 1.5:
			var target_yaw := _get_car_yaw()
			_cam_yaw = lerp_angle(_cam_yaw, target_yaw, minf(1.0, camera_auto_return_speed * delta))

	camera_pivot.global_rotation = Vector3(-_cam_pitch, _cam_yaw, 0.0)
	chase_camera.position = Vector3(0.0, 0.0, camera_distance)
	chase_camera.look_at(camera_pivot.global_position, Vector3.UP)
