extends VehicleBody3D

const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

## Responsive VehicleBody3D controller for the Toyota Supra inside Sketchfab_Scene88
## (res://1234/toyota_supra_dekztrax_34.glb), aligned natively to -Z at uniform 1.5x scale.
## Press F near the car to enter/exit. W/S throttle/reverse, A/D steer, Space drift handbrake,
## Shift boost, mouse orbit camera, Esc release/capture cursor.

@export_group("Engine, Speed & Braking")
@export var engine_power: float = 17500.0
@export var boost_multiplier: float = 1.25
@export var max_speed_kmh: float = 135.0
@export var boost_max_speed_kmh: float = 152.0
@export var max_reverse_kmh: float = 38.0
@export var brake_power: float = 115.0
@export var handbrake_power: float = 42.0
@export var coast_brake: float = 0.0

@export_group("Steering, Grip & Drift")
@export var max_steer: float = 0.36
@export var steer_speed: float = 4.2
@export var steer_return_speed: float = 6.8
@export var high_speed_steer_scale: float = 0.38
@export var front_friction_slip: float = 2.55
@export var rear_friction_slip: float = 2.40
@export var drift_front_slip: float = 2.65
@export var drift_rear_slip: float = 1.28
@export var grip_recovery_rate: float = 5.5
@export var wheel_roll_influence_val: float = 0.0
@export var custom_com_offset: Vector3 = Vector3(0.0, -0.55, 0.0)
@export var body_linear_damp: float = 0.04
@export var body_angular_damp: float = 1.45

@export_group("Suspension")
@export var front_wheel_radius: float = 0.537
@export var rear_wheel_radius: float = 0.553
@export var wheel_rest_length: float = 0.18
@export var suspension_travel: float = 0.20
@export var suspension_max_force: float = 20000.0
@export var front_suspension_stiffness: float = 30.0
@export var front_damping_compression: float = 0.72
@export var front_damping_relaxation: float = 0.88
@export var rear_suspension_stiffness: float = 28.0
@export var rear_damping_compression: float = 0.68
@export var rear_damping_relaxation: float = 0.84

@export_group("Third-Person Mouse Camera")
@export var mouse_sensitivity: float = 0.003
@export var camera_pitch_min: float = -0.25
@export var camera_pitch_max: float = 0.72
@export var camera_distance: float = 10.2
@export var camera_target_height: float = 1.9
@export var camera_follow_speed: float = 14.0
@export var camera_auto_return: bool = true
@export var camera_auto_return_delay: float = 1.8
@export var camera_auto_return_speed: float = 2.2
@export var camera_collision_mask: int = 1
@export var camera_collision_margin: float = 0.45

@export_group("Effects & Safety")
@export var enable_tire_smoke: bool = true
@export var terrain_sink_threshold: float = -0.30
@export var terrain_recover_offset: float = 0.02
@export var terrain_ray_mask: int = 1

@export_group("Interaction")
@export var enter_distance: float = 7.5
@export var exit_left_offset: float = -3.0
@export var drive_on_start: bool = false

@onready var car_model: Node3D = get_node_or_null("CarModel") as Node3D
@onready var wheel_fl: VehicleWheel3D = get_node_or_null("FL") as VehicleWheel3D
@onready var wheel_fr: VehicleWheel3D = get_node_or_null("FR") as VehicleWheel3D
@onready var wheel_rl: VehicleWheel3D = get_node_or_null("RL") as VehicleWheel3D
@onready var wheel_rr: VehicleWheel3D = get_node_or_null("RR") as VehicleWheel3D
@onready var camera_pivot: Node3D = get_node_or_null("CameraPivot") as Node3D
@onready var chase_camera: Camera3D = get_node_or_null("CameraPivot/ChaseCamera") as Camera3D

var _is_occupied: bool = false
var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _terrain: Node = null

var _cam_yaw: float = 0.0
var _cam_pitch: float = 0.22
var _idle_mouse_timer: float = 0.0

var _current_front_slip: float = 2.4
var _current_rear_slip: float = 2.25
var _wheel_spin_angle: float = 0.0

var _pivot_fl: Node3D = null
var _pivot_fr: Node3D = null
var _pivot_rl: Node3D = null
var _pivot_rr: Node3D = null
var _pivot_base_y: Dictionary = {}
var _wheel_base_y: Dictionary = {}

var _smoke_rl: CPUParticles3D = null
var _smoke_rr: CPUParticles3D = null
var _gearbox: Node = null


func _ready() -> void:
	can_sleep = false
	sleeping = false
	collision_layer = 2
	collision_mask = terrain_ray_mask
	linear_damp = body_linear_damp
	angular_damp = body_angular_damp
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = custom_com_offset

	_current_front_slip = front_friction_slip
	_current_rear_slip = rear_friction_slip
	_apply_wheel_settings()
	_setup_visual_wheel_pivots()
	if enable_tire_smoke:
		_setup_tire_smoke()
	var gear_ratios_typed: Array[float] = [0.68, 0.95, 1.04, 0.96, 0.86]
	var upshift_speeds_typed: Array[float] = [30.0, 60.0, 92.0, 118.0, 135.0]
	var hold_times_typed: Array[float] = [0.55, 0.65, 0.75, 0.90, 99.0]
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.TURBO_INLINE6,
		max_speed_kmh,
		boost_max_speed_kmh,
		max_reverse_kmh,
		gear_ratios_typed,
		0.55,
		-8.5,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		3.50,
		"res://Ca SOUND/gear_shift_khachak.wav",
		upshift_speeds_typed,
		0.55,
		hold_times_typed,
		12.0
	)
	if _gearbox != null:
		_gearbox.call("configure_tuning", 800.0, 7200.0, 1.04, 1.04, 0.80, 0.28, &"Vehicles", 72.0)

	_player = get_parent().get_node_or_null("Player") as CharacterBody3D if get_parent() != null else null
	_terrain = get_parent().get_node_or_null("Terrain3D") if get_parent() != null else null

	if camera_pivot != null:
		camera_pivot.top_level = true
		camera_pivot.global_position = global_position + Vector3(0.0, camera_target_height, 0.0)
	_cam_yaw = _get_car_yaw()

	if drive_on_start:
		_enter_car()


func _apply_wheel_settings() -> void:
	for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
		if w == null:
			continue
		var is_front: bool = (w == wheel_fl or w == wheel_fr)
		w.use_as_steering = is_front
		w.use_as_traction = not is_front
		w.wheel_radius = front_wheel_radius if is_front else rear_wheel_radius
		w.wheel_rest_length = wheel_rest_length
		w.suspension_travel = suspension_travel
		w.suspension_max_force = suspension_max_force
		w.suspension_stiffness = front_suspension_stiffness if is_front else rear_suspension_stiffness
		w.damping_compression = front_damping_compression if is_front else rear_damping_compression
		w.damping_relaxation = front_damping_relaxation if is_front else rear_damping_relaxation
		w.wheel_roll_influence = wheel_roll_influence_val
		w.wheel_friction_slip = _current_front_slip if is_front else _current_rear_slip


func _setup_visual_wheel_pivots() -> void:
	if car_model == null:
		return
	# Exact wheel group node names inspected from res://1234/toyota_supra_dekztrax_34.glb,
	# paired with sanitized '_' fallbacks, inner tire mesh fallbacks (Object_*), and axle centers at 1.5x scale.
	var mapping: Array = [
		[["Circle.001_58", "Circle_001_58"], "Object_171", Vector3(-1.346, 0.514, -1.946), "FL", wheel_fl],
		[["Circle.005_44", "Circle_005_44"], "Object_118", Vector3(1.345, 0.502, -1.942), "FR", wheel_fr],
		[["Circle.003_43", "Circle_003_43"], "Object_109", Vector3(-1.387, 0.545, 1.887), "RL", wheel_rl],
		[["Circle.009_45", "Circle_009_45"], "Object_127", Vector3(1.385, 0.542, 1.888), "RR", wheel_rr],
	]
	for entry in mapping:
		var candidate_names: Array = entry[0] as Array
		var tire_fallback: String = String(entry[1])
		var axle_local: Vector3 = entry[2] as Vector3
		var tag: String = String(entry[3])
		var wheel_node_ref: VehicleWheel3D = entry[4] as VehicleWheel3D

		var wheel_node: Node3D = null
		for cname_var in candidate_names:
			var cname: String = String(cname_var)
			wheel_node = car_model.find_child(cname, true, false) as Node3D
			if wheel_node != null:
				break
		if wheel_node == null:
			var tire_mesh: Node = car_model.find_child(tire_fallback, true, false)
			if tire_mesh != null and tire_mesh.get_parent() is Node3D and tire_mesh.get_parent() != car_model:
				wheel_node = tire_mesh.get_parent() as Node3D
		if wheel_node == null:
			push_warning("[Supra88] Wheel group for %s not found in CarModel." % tag)
			continue

		var pivot := Node3D.new()
		pivot.name = "VisualWheelPivot_" + tag
		add_child(pivot)
		# Compute exact geometric tire center in VehicleBody3D local space (eliminates off-center wheel wobble)
		var exact_center: Vector3 = axle_local
		var tire_node: MeshInstance3D = car_model.find_child(tire_fallback, true, false) as MeshInstance3D
		if tire_node != null and tire_node.mesh != null:
			var aabb: AABB = tire_node.mesh.get_aabb()
			var c_local: Vector3 = aabb.position + aabb.size * 0.5
			exact_center = global_transform.affine_inverse() * (tire_node.global_transform * c_local)
		pivot.position = exact_center
		wheel_node.reparent(pivot, true)
		_pivot_base_y[tag] = exact_center.y
		if wheel_node_ref != null:
			_wheel_base_y[tag] = wheel_node_ref.position.y
		print("[Supra88] Bound %s visual wheel '%s' -> %s at %s" % [tag, String(wheel_node.name), String(pivot.name), str(exact_center)])
		match tag:
			"FL": _pivot_fl = pivot
			"FR": _pivot_fr = pivot
			"RL": _pivot_rl = pivot
			"RR": _pivot_rr = pivot


func _setup_tire_smoke() -> void:
	_smoke_rl = _create_smoke_emitter(wheel_rl, "SmokeRL")
	_smoke_rr = _create_smoke_emitter(wheel_rr, "SmokeRR")


func _create_smoke_emitter(parent_wheel: VehicleWheel3D, node_name: String) -> CPUParticles3D:
	if parent_wheel == null:
		return null
	var p := CPUParticles3D.new()
	p.name = node_name
	p.position = Vector3(0.0, -rear_wheel_radius * 0.8, 0.0)
	p.emitting = false
	p.amount = 16
	p.lifetime = 0.55
	p.explosiveness = 0.0
	p.local_coords = false
	p.direction = Vector3(0.0, 1.0, 0.0)
	p.spread = 35.0
	p.initial_velocity_min = 0.6
	p.initial_velocity_max = 1.6
	p.gravity = Vector3(0.0, 1.2, 0.0)
	p.scale_amount_min = 0.45
	p.scale_amount_max = 1.15
	p.color = Color(0.85, 0.85, 0.88, 0.35)
	var mesh := SphereMesh.new()
	mesh.radius = 0.28
	mesh.height = 0.56
	mesh.radial_segments = 6
	mesh.rings = 4
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.85, 0.85, 0.88, 0.3)
	mesh.material = mat
	p.mesh = mesh
	parent_wheel.add_child(p)
	return p


func _get_car_yaw() -> float:
	var fwd: Vector3 = -global_transform.basis.z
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
		elif event.keycode == KEY_ESCAPE and _is_occupied:
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			else:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return

	if _is_occupied and event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
			_cam_yaw -= mm.relative.x * mouse_sensitivity
			_cam_pitch = clampf(_cam_pitch + mm.relative.y * mouse_sensitivity, camera_pitch_min, camera_pitch_max)
			_idle_mouse_timer = 0.0


func _try_enter_car() -> void:
	if _player == null and get_parent() != null:
		_player = get_parent().get_node_or_null("Player") as CharacterBody3D
	if _player == null:
		return
	if not _player.visible:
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
		var p_col: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if p_col != null:
			p_col.disabled = true
	if chase_camera != null:
		chase_camera.current = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _exit_car() -> void:
	_is_occupied = false
	if _gearbox != null:
		_gearbox.call("set_occupied", false)
	engine_force = 0.0
	brake = 0.0
	for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
		if w != null:
			w.brake = 0.0
	if _smoke_rl != null:
		_smoke_rl.emitting = false
	if _smoke_rr != null:
		_smoke_rr.emitting = false
	if _player != null:
		_player.global_position = global_position + global_transform.basis.x * exit_left_offset + Vector3(0.0, 0.75, 0.0)
		_player.visible = true
		_player.set_physics_process(true)
		var p_col: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if p_col != null:
			p_col.disabled = false
	if _player_camera != null:
		_player_camera.current = true
	elif chase_camera != null:
		chase_camera.current = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	var forward_speed: float = linear_velocity.dot(-global_transform.basis.z)
	var speed_mps: float = linear_velocity.length()
	var speed_kmh: float = speed_mps * 3.6
	var is_drifting: bool = false

	if _is_occupied:
		var throttle: float = Input.get_axis("brake_reverse", "accelerate")
		var steer_input: float = Input.get_axis("steer_right", "steer_left")
		var is_handbrake: bool = Input.is_action_pressed("handbrake")
		var is_boost: bool = Input.is_action_pressed("boost") if InputMap.has_action("boost") else Input.is_key_pressed(KEY_SHIFT)

		if absf(throttle) > 0.01 or absf(steer_input) > 0.01 or is_handbrake or is_boost:
			sleeping = false

		# Smooth speed-sensitive steering
		var speed_ratio: float = clampf(speed_kmh / maxf(1.0, max_speed_kmh), 0.0, 1.0)
		var steer_scale: float = lerpf(1.0, high_speed_steer_scale, speed_ratio)
		var target_steer: float = clampf(steer_input * max_steer * steer_scale, -max_steer, max_steer)
		var steer_rate: float = steer_speed if absf(steer_input) > 0.05 else steer_return_speed
		steering = clampf(move_toward(steering, target_steer, steer_rate * delta), -max_steer, max_steer)

		# Crisp handbrake drift mode (Space): front bites, rear slips out smoothly
		is_drifting = is_handbrake and speed_kmh > 14.0 and absf(steer_input) > 0.1
		var target_f_slip: float = drift_front_slip if is_handbrake else front_friction_slip
		var target_r_slip: float = drift_rear_slip if is_handbrake else rear_friction_slip
		_current_front_slip = move_toward(_current_front_slip, target_f_slip, grip_recovery_rate * delta)
		_current_rear_slip = move_toward(_current_rear_slip, target_r_slip, grip_recovery_rate * delta)
		for w: VehicleWheel3D in [wheel_fl, wheel_fr]:
			if w != null:
				w.wheel_friction_slip = _current_front_slip
		for w: VehicleWheel3D in [wheel_rl, wheel_rr]:
			if w != null:
				w.wheel_friction_slip = _current_rear_slip

		# Rear-only handbrake keeps front steering responsive (no conflicting external yaw torque)
		for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
			if w != null:
				w.brake = handbrake_power if (is_handbrake and (w == wheel_rl or w == wheel_rr)) else 0.0

		# Godot 4 VehicleBody3D drives forward along -Z with negative engine_force
		var top_spd: float = boost_max_speed_kmh if is_boost else max_speed_kmh
		var active_power: float = engine_power * (boost_multiplier if is_boost else 1.0)
		var gear_mult: float = 1.0
		if _gearbox != null:
			gear_mult = float(_gearbox.call("update_transmission", forward_speed, throttle, is_boost, delta))

		if is_handbrake:
			engine_force = 0.0
			brake = 0.0
		elif throttle > 0.0:
			if forward_speed < -1.5:
				engine_force = 0.0
				brake = brake_power
			elif speed_kmh < top_spd:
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
			brake = coast_brake
	else:
		if _gearbox != null:
			_gearbox.call("update_transmission", forward_speed, 0.0, false, delta)
		engine_force = 0.0
		brake = 0.0
		for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
			if w != null:
				w.brake = 0.0

	if _smoke_rl != null:
		_smoke_rl.emitting = is_drifting
	if _smoke_rr != null:
		_smoke_rr.emitting = is_drifting

	_clamp_above_terrain()
	_update_visual_wheels(forward_speed, delta)
	_update_orbit_camera(delta)


func _clamp_above_terrain() -> void:
	var terrain_y: float = NAN
	if _terrain == null and get_parent() != null:
		_terrain = get_parent().get_node_or_null("Terrain3D")
	if _terrain != null:
		var data = _terrain.get("data")
		if data != null and data.has_method("get_height"):
			var th: float = data.get_height(global_position)
			if not is_nan(th) and absf(th) < 10000.0:
				terrain_y = th

	if not is_nan(terrain_y) and global_position.y < terrain_y + terrain_sink_threshold:
		global_position.y = terrain_y + terrain_recover_offset
		if linear_velocity.y < 0.0:
			linear_velocity.y = 0.0


func _update_visual_wheels(forward_speed: float, delta: float) -> void:
	# Clean yaw-only steering (+Y) and forward-travel rolling spin (-X along car forward -Z)
	# with fixed exact axle pivot centers (zero double-writes or suspension jitter).
	var avg_r: float = (front_wheel_radius + rear_wheel_radius) * 0.5
	_wheel_spin_angle = fmod(_wheel_spin_angle - (forward_speed / maxf(0.1, avg_r)) * delta, TAU)
	var entries: Array = [
		[_pivot_fl, true],
		[_pivot_fr, true],
		[_pivot_rl, false],
		[_pivot_rr, false],
	]
	for item in entries:
		var pivot: Node3D = item[0] as Node3D
		var is_front: bool = bool(item[1])
		if pivot == null:
			continue
		var steer_y: float = steering if is_front else 0.0
		pivot.basis = Basis(Vector3.UP, steer_y) * Basis(Vector3.RIGHT, _wheel_spin_angle)


func _update_orbit_camera(delta: float) -> void:
	if camera_pivot == null or chase_camera == null:
		return

	var target_pivot: Vector3 = global_position + Vector3(0.0, camera_target_height, 0.0)
	camera_pivot.global_position = camera_pivot.global_position.lerp(
		target_pivot,
		minf(1.0, camera_follow_speed * delta)
	)

	if _is_occupied and camera_auto_return:
		_idle_mouse_timer += delta
		if _idle_mouse_timer >= camera_auto_return_delay and linear_velocity.length() > 2.0:
			_cam_yaw = lerp_angle(_cam_yaw, _get_car_yaw(), minf(1.0, camera_auto_return_speed * delta))

	camera_pivot.global_rotation = Vector3(-_cam_pitch, _cam_yaw, 0.0)

	# Prevent camera clipping through ground, walls, or chassis
	var desired_world: Vector3 = camera_pivot.to_global(Vector3(0.0, 0.0, camera_distance))
	var actual_dist: float = camera_distance
	var space_state := get_world_3d().direct_space_state
	if space_state != null:
		var q := PhysicsRayQueryParameters3D.create(camera_pivot.global_position, desired_world, camera_collision_mask, [get_rid()])
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit: Dictionary = space_state.intersect_ray(q)
		if not hit.is_empty():
			actual_dist = clampf(camera_pivot.global_position.distance_to(hit["position"]) - camera_collision_margin, 3.0, camera_distance)

	chase_camera.position = Vector3(0.0, 0.0, actual_dist)
	chase_camera.look_at(camera_pivot.global_position, Vector3.UP)
