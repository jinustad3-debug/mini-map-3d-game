extends VehicleBody3D

const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

## Rock-solid VehicleBody3D controller for the ambulance node "lala car"
## (res://1234/2024_gazel_next_ambulance.glb, scale 0.26, rotated +90 deg Y -> forward -Z).
##
## Verified GLB wheel groups:
##   - Front-Left (FL):  Gazelle_179 (tire) + Gazelle_178 (rim)
##   - Front-Right (FR): Gazelle_180 (tire) + Gazelle_181 (rim)
##   - Rear dual axle:   Gazelle_110 (outer tires), Gazelle_111 (inner tires),
##                       Gazelle_108 (outer rims), Gazelle_109 (inner rims),
##                       Gazelle_112 (hubs) — wrapped under one exact AABB-centered axle pivot
##
## Controls:
##   - F: enter / exit ambulance
##   - W/S or Up/Down: throttle / reverse / brake
##   - A/D or Left/Right: steering
##   - Space: handbrake / drift (rear wheel lock + temporary low rear grip)
##   - Shift: boost
##   - H: toggle two-tone ambulance siren + flashing Blue & Green roof strobe lights

@export_group("Engine, Speed & Braking")
@export var engine_power: float = 28000.0
@export var boost_multiplier: float = 1.20
@export var max_speed_kmh: float = 100.0
@export var boost_max_speed_kmh: float = 115.0
@export var max_reverse_kmh: float = 30.0
@export var brake_power: float = 130.0
@export var handbrake_power: float = 68.0
@export var coast_brake: float = 0.0

@export_group("Steering, Grip & Drift")
@export var max_steer: float = 0.38
@export var steer_speed: float = 4.2
@export var steer_return_speed: float = 6.8
@export var high_speed_steer_scale: float = 0.40
@export var front_friction_slip: float = 2.65
@export var rear_friction_slip: float = 2.45
@export var drift_front_slip: float = 2.65
@export var drift_rear_slip: float = 1.15
@export var grip_recovery_rate: float = 5.5

@export_group("Stability & Suspension")
@export var body_mass: float = 2600.0
@export var custom_com_offset: Vector3 = Vector3(0.0, -0.55, 0.0)
@export var roll_influence_val: float = 0.05
@export var body_linear_damp: float = 0.04
@export var body_angular_damp: float = 1.65
@export var front_wheel_radius: float = 0.679
@export var rear_wheel_radius: float = 0.631
@export var wheel_rest_length: float = 0.20
@export var suspension_travel: float = 0.20
@export var suspension_max_force: float = 40000.0
@export var front_suspension_stiffness: float = 38.0
@export var front_damping_compression: float = 0.78
@export var front_damping_relaxation: float = 0.96
@export var rear_suspension_stiffness: float = 36.0
@export var rear_damping_compression: float = 0.74
@export var rear_damping_relaxation: float = 0.92

@export_group("Siren & Flashing Roof Lights")
@export var siren_active: bool = false
@export var flash_interval: float = 0.22
@export var light_energy_on: float = 14.0
@export var light_range: float = 14.0
@export var blue_light_color: Color = Color(0.0, 0.4, 1.0, 1.0)
@export var green_light_color: Color = Color(0.0, 1.0, 0.3, 1.0)
@export var custom_siren_stream: AudioStream

@export_group("Third-Person Mouse Camera")
@export var mouse_sensitivity: float = 0.003
@export var camera_pitch_min: float = -0.22
@export var camera_pitch_max: float = 0.70
@export var camera_distance: float = 14.5
@export var camera_target_height: float = 3.2
@export var camera_follow_speed: float = 14.0
@export var camera_auto_return: bool = true
@export var camera_auto_return_delay: float = 1.8
@export var camera_auto_return_speed: float = 2.2
@export var camera_collision_mask: int = 1
@export var camera_collision_margin: float = 0.5

@export_group("Interaction & Grounding")
@export var enter_distance: float = 9.0
@export var exit_left_offset: float = -3.8
@export var drive_on_start: bool = false
@export var terrain_sink_threshold: float = -0.35
@export var terrain_recover_offset: float = 0.05
@export var terrain_ray_mask: int = 1

@onready var car_model: Node3D = get_node_or_null("CarModel") as Node3D
@onready var wheel_fl: VehicleWheel3D = get_node_or_null("FL") as VehicleWheel3D
@onready var wheel_fr: VehicleWheel3D = get_node_or_null("FR") as VehicleWheel3D
@onready var wheel_rl: VehicleWheel3D = get_node_or_null("RL") as VehicleWheel3D
@onready var wheel_rr: VehicleWheel3D = get_node_or_null("RR") as VehicleWheel3D
@onready var camera_pivot: Node3D = get_node_or_null("CameraPivot") as Node3D
@onready var chase_camera: Camera3D = get_node_or_null("CameraPivot/ChaseCamera") as Camera3D
@onready var siren_audio: AudioStreamPlayer3D = get_node_or_null("SirenAudio") as AudioStreamPlayer3D
@onready var roof_light_blue: OmniLight3D = get_node_or_null("RoofLightBlue") as OmniLight3D
@onready var roof_light_green: OmniLight3D = get_node_or_null("RoofLightGreen") as OmniLight3D

var _is_occupied: bool = false
var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _terrain: Node = null

var _cam_yaw: float = 0.0
var _cam_pitch: float = 0.22
var _idle_mouse_timer: float = 0.0

var _current_front_slip: float = 2.65
var _current_rear_slip: float = 2.45
var _wheel_spin_angle: float = 0.0

var _pivot_fl: Node3D = null
var _pivot_fr: Node3D = null
var _pivot_rear: Node3D = null

var _flash_timer: float = 0.0
var _blue_phase: bool = true
var _beacon_blue_mat: StandardMaterial3D = null
var _beacon_green_mat: StandardMaterial3D = null
var _beacon_blue_mesh: MeshInstance3D = null
var _beacon_green_mesh: MeshInstance3D = null
var _gearbox: Node = null


func _ready() -> void:
	can_sleep = false
	sleeping = false
	mass = body_mass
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
	_setup_siren_audio()
	_setup_roof_beacons()
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.UTILITY_DIESEL,
		max_speed_kmh,
		boost_max_speed_kmh,
		max_reverse_kmh,
		[0.62, 0.90, 1.00, 0.88, 0.78],
		0.40,
		-11.5,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		3.55,
		"res://Ca SOUND/gear_shift_khachak.wav",
		[22.0, 44.0, 68.0, 86.0, 100.0],
		0.65,
		[0.65, 0.75, 0.85, 1.0, 99.0],
		10.0
	)
	if _gearbox != null:
		_gearbox.call("configure_tuning", 680.0, 4200.0, 0.86, 0.88, 0.76, 0.34, &"Vehicles", 70.0)

	_player = get_parent().get_node_or_null("Player") as CharacterBody3D if get_parent() != null else null
	_terrain = get_parent().get_node_or_null("Terrain3D") if get_parent() != null else null

	if camera_pivot != null:
		camera_pivot.top_level = true
		camera_pivot.global_position = global_position + Vector3(0.0, camera_target_height, 0.0)
	_cam_yaw = _get_car_yaw()

	_set_siren_state(siren_active)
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
		w.wheel_roll_influence = roll_influence_val
		w.wheel_friction_slip = _current_front_slip if is_front else _current_rear_slip


func _setup_visual_wheel_pivots() -> void:
	if car_model == null:
		return

	# Disable any stray static colliders under wheel meshes so they never fight VehicleBody3D/ground
	var wheel_groups: Array = [
		[["Gazelle_179", "Gazelle_178"], "Gazelle_179", "FL"],
		[["Gazelle_180", "Gazelle_181"], "Gazelle_180", "FR"],
		[["Gazelle_110", "Gazelle_111", "Gazelle_108", "Gazelle_109", "Gazelle_112"], "Gazelle_110", "REAR"],
	]

	for entry in wheel_groups:
		var node_names: Array = entry[0] as Array
		var ref_tire_name: String = String(entry[1])
		var tag: String = String(entry[2])

		var found_nodes: Array[Node3D] = []
		var ref_tire_node: Node3D = null
		for nm_var in node_names:
			var nm: String = String(nm_var)
			var n: Node3D = car_model.find_child(nm, true, false) as Node3D
			if n != null:
				found_nodes.append(n)
				_disable_colliders_recursive(n)
				if nm == ref_tire_name:
					ref_tire_node = n

		if found_nodes.is_empty():
			push_warning("[LalaCar] Wheel group %s not found inside CarModel." % tag)
			continue

		# Compute exact geometric AABB center of the reference tire mesh in VehicleBody3D local space
		var exact_center: Vector3 = _compute_local_aabb_center(ref_tire_node if ref_tire_node != null else found_nodes[0])
		var pivot := Node3D.new()
		pivot.name = "VisualWheelPivot_" + tag
		add_child(pivot)
		pivot.position = exact_center

		for wn: Node3D in found_nodes:
			wn.reparent(pivot, true)

		match tag:
			"FL":
				_pivot_fl = pivot
				if wheel_fl != null:
					wheel_fl.position = Vector3(exact_center.x, exact_center.y + 0.12, exact_center.z)
			"FR":
				_pivot_fr = pivot
				if wheel_fr != null:
					wheel_fr.position = Vector3(exact_center.x, exact_center.y + 0.12, exact_center.z)
			"REAR":
				_pivot_rear = pivot
				if wheel_rl != null:
					wheel_rl.position = Vector3(-1.60, exact_center.y + 0.12, exact_center.z)
				if wheel_rr != null:
					wheel_rr.position = Vector3(1.60, exact_center.y + 0.12, exact_center.z)

		print("[LalaCar] Aligned %s wheel pivot (%d parts) to exact AABB center %s" % [tag, found_nodes.size(), str(exact_center)])


func _compute_local_aabb_center(node: Node3D) -> Vector3:
	var min_v := Vector3(INF, INF, INF)
	var max_v := Vector3(-INF, -INF, -INF)
	var found_any: bool = false
	var inv_self: Transform3D = global_transform.affine_inverse()
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch: Node in cur.get_children():
			stack.push_back(ch)
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh == null:
				continue
			var aabb: AABB = mi.mesh.get_aabb()
			var xf: Transform3D = inv_self * mi.global_transform
			for xi in range(2):
				for yi in range(2):
					for zi in range(2):
						var corner := Vector3(
							aabb.position.x + aabb.size.x * float(xi),
							aabb.position.y + aabb.size.y * float(yi),
							aabb.position.z + aabb.size.z * float(zi)
						)
						var p: Vector3 = xf * corner
						found_any = true
						min_v.x = minf(min_v.x, p.x)
						min_v.y = minf(min_v.y, p.y)
						min_v.z = minf(min_v.z, p.z)
						max_v.x = maxf(max_v.x, p.x)
						max_v.y = maxf(max_v.y, p.y)
						max_v.z = maxf(max_v.z, p.z)
	if not found_any:
		return global_transform.affine_inverse() * node.global_position
	return (min_v + max_v) * 0.5


func _disable_colliders_recursive(node: Node) -> void:
	for ch: Node in node.get_children():
		if ch is CollisionShape3D:
			(ch as CollisionShape3D).disabled = true
		elif ch is StaticBody3D:
			(ch as StaticBody3D).collision_layer = 0
			(ch as StaticBody3D).collision_mask = 0
		_disable_colliders_recursive(ch)


func _setup_siren_audio() -> void:
	if siren_audio == null:
		siren_audio = AudioStreamPlayer3D.new()
		siren_audio.name = "SirenAudio"
		siren_audio.position = Vector3(0.0, 5.2, -0.97)
		siren_audio.max_distance = 160.0
		add_child(siren_audio)

	if custom_siren_stream != null:
		siren_audio.stream = custom_siren_stream
	else:
		siren_audio.stream = _generate_two_tone_siren_wav()
	siren_audio.max_distance = 160.0
	siren_audio.volume_db = -2.0


func _generate_two_tone_siren_wav() -> AudioStreamWAV:
	# Clean looping Hi-Lo European/ambulance two-tone siren (660 Hz <-> 880 Hz, 0.90s loop)
	var mix_rate: int = 22050
	var half_dur: float = 0.45
	var total_dur: float = half_dur * 2.0
	var samples: int = int(float(mix_rate) * total_dur)
	var data := PackedByteArray()
	data.resize(samples * 2)
	var phase: float = 0.0
	for i in range(samples):
		var t: float = float(i) / float(mix_rate)
		var freq: float = 660.0 if t < half_dur else 880.0
		phase += TAU * freq / float(mix_rate)
		# Add subtle harmonic warmth so it reads clearly on speakers
		var raw: float = sin(phase) * 0.78 + sin(phase * 2.0) * 0.14
		# Tiny crossfade at tone switches to eliminate clicking
		var local_t: float = fmod(t, half_dur)
		var env: float = minf(1.0, minf(local_t / 0.015, (half_dur - local_t) / 0.015))
		var s: float = clampf(raw * (0.4 + 0.6 * env) * 0.55, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = samples
	wav.data = data
	return wav


func _setup_roof_beacons() -> void:
	if roof_light_blue == null:
		roof_light_blue = OmniLight3D.new()
		roof_light_blue.name = "RoofLightBlue"
		roof_light_blue.position = Vector3(-0.92, 5.55, -0.97)
		add_child(roof_light_blue)
	roof_light_blue.light_color = blue_light_color
	roof_light_blue.omni_range = light_range
	roof_light_blue.shadow_enabled = false
	roof_light_blue.visible = false

	if roof_light_green == null:
		roof_light_green = OmniLight3D.new()
		roof_light_green.name = "RoofLightGreen"
		roof_light_green.position = Vector3(0.92, 5.55, -0.97)
		add_child(roof_light_green)
	roof_light_green.light_color = green_light_color
	roof_light_green.omni_range = light_range
	roof_light_green.shadow_enabled = false
	roof_light_green.visible = false

	# Emissive beacon cap meshes seated directly on the front roof lightbar so they pop in daylight
	_beacon_blue_mat = StandardMaterial3D.new()
	_beacon_blue_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_beacon_blue_mat.albedo_color = blue_light_color
	_beacon_blue_mat.emission_enabled = true
	_beacon_blue_mat.emission = blue_light_color
	_beacon_blue_mat.emission_energy_multiplier = 0.0

	_beacon_green_mat = StandardMaterial3D.new()
	_beacon_green_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_beacon_green_mat.albedo_color = green_light_color
	_beacon_green_mat.emission_enabled = true
	_beacon_green_mat.emission = green_light_color
	_beacon_green_mat.emission_energy_multiplier = 0.0

	var cap_box := BoxMesh.new()
	cap_box.size = Vector3(0.76, 0.28, 0.50)

	_beacon_blue_mesh = MeshInstance3D.new()
	_beacon_blue_mesh.name = "BeaconCapBlue"
	_beacon_blue_mesh.mesh = cap_box
	_beacon_blue_mesh.material_override = _beacon_blue_mat
	_beacon_blue_mesh.position = Vector3(-0.92, 5.36, -0.97)
	_beacon_blue_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_beacon_blue_mesh)

	_beacon_green_mesh = MeshInstance3D.new()
	_beacon_green_mesh.name = "BeaconCapGreen"
	_beacon_green_mesh.mesh = cap_box
	_beacon_green_mesh.material_override = _beacon_green_mat
	_beacon_green_mesh.position = Vector3(0.92, 5.36, -0.97)
	_beacon_green_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_beacon_green_mesh)


func _set_siren_state(enabled: bool) -> void:
	siren_active = enabled
	_flash_timer = 0.0
	_blue_phase = true
	if siren_audio != null:
		if siren_active:
			if not siren_audio.playing:
				siren_audio.play()
		else:
			if siren_audio.playing:
				siren_audio.stop()
	_apply_beacon_phase()


func _apply_beacon_phase() -> void:
	var b_on: bool = siren_active and _blue_phase
	var g_on: bool = siren_active and not _blue_phase
	if roof_light_blue != null:
		roof_light_blue.visible = b_on
		roof_light_blue.light_energy = light_energy_on if b_on else 0.0
	if roof_light_green != null:
		roof_light_green.visible = g_on
		roof_light_green.light_energy = light_energy_on if g_on else 0.0
	if _beacon_blue_mat != null:
		_beacon_blue_mat.albedo_color = blue_light_color if b_on else Color(0.06, 0.14, 0.28, 1.0)
		_beacon_blue_mat.emission_energy_multiplier = 6.0 if b_on else 0.0
	if _beacon_green_mat != null:
		_beacon_green_mat.albedo_color = green_light_color if g_on else Color(0.06, 0.22, 0.10, 1.0)
		_beacon_green_mat.emission_energy_multiplier = 6.0 if g_on else 0.0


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
		elif event.keycode == KEY_H and _is_occupied:
			_set_siren_state(not siren_active)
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
	if _player == null or not _player.visible:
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
	if _player != null:
		_player.global_position = global_position + global_transform.basis.x * exit_left_offset + Vector3(0.0, 0.85, 0.0)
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


func _process(delta: float) -> void:
	if not siren_active:
		return
	_flash_timer += delta
	if _flash_timer >= maxf(0.08, flash_interval):
		_flash_timer = fmod(_flash_timer, maxf(0.08, flash_interval))
		_blue_phase = not _blue_phase
		_apply_beacon_phase()


func _physics_process(delta: float) -> void:
	var forward_speed: float = linear_velocity.dot(-global_transform.basis.z)
	var speed_mps: float = linear_velocity.length()
	var speed_kmh: float = speed_mps * 3.6

	if _is_occupied:
		var throttle: float = Input.get_axis("brake_reverse", "accelerate")
		var steer_input: float = Input.get_axis("steer_right", "steer_left")
		var is_handbrake: bool = Input.is_action_pressed("handbrake") or Input.is_key_pressed(KEY_SPACE)
		var is_boost: bool = Input.is_action_pressed("boost") if InputMap.has_action("boost") else Input.is_key_pressed(KEY_SHIFT)

		if absf(throttle) > 0.01 or absf(steer_input) > 0.01 or is_handbrake or is_boost:
			sleeping = false

		# Smooth speed-sensitive steering
		var speed_ratio: float = clampf(speed_kmh / maxf(1.0, max_speed_kmh), 0.0, 1.0)
		var steer_scale: float = lerpf(1.0, high_speed_steer_scale, speed_ratio)
		var target_steer: float = clampf(steer_input * max_steer * steer_scale, -max_steer, max_steer)
		var steer_rate: float = steer_speed if absf(steer_input) > 0.05 else steer_return_speed
		steering = clampf(move_toward(steering, target_steer, steer_rate * delta), -max_steer, max_steer)

		# Smooth grip transition for handbrake drift on Space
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

		# Rear-only handbrake locks rear wheels while front wheels keep crisp steering bite
		for w: VehicleWheel3D in [wheel_fl, wheel_fr, wheel_rl, wheel_rr]:
			if w != null:
				w.brake = handbrake_power if (is_handbrake and (w == wheel_rl or w == wheel_rr)) else 0.0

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
	# Strictly spin around local X axis (forward -Z => negative X angle), steer front only around Y
	var avg_r: float = (front_wheel_radius + rear_wheel_radius) * 0.5
	_wheel_spin_angle = fmod(_wheel_spin_angle - (forward_speed / maxf(0.1, avg_r)) * delta, TAU)
	if _pivot_fl != null:
		_pivot_fl.basis = Basis(Vector3.UP, steering) * Basis(Vector3.RIGHT, _wheel_spin_angle)
	if _pivot_fr != null:
		_pivot_fr.basis = Basis(Vector3.UP, steering) * Basis(Vector3.RIGHT, _wheel_spin_angle)
	if _pivot_rear != null:
		_pivot_rear.basis = Basis(Vector3.RIGHT, _wheel_spin_angle)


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

	var desired_world: Vector3 = camera_pivot.to_global(Vector3(0.0, 0.0, camera_distance))
	var actual_dist: float = camera_distance
	var space_state := get_world_3d().direct_space_state
	if space_state != null:
		var q := PhysicsRayQueryParameters3D.create(camera_pivot.global_position, desired_world, camera_collision_mask, [get_rid()])
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit: Dictionary = space_state.intersect_ray(q)
		if not hit.is_empty():
			actual_dist = clampf(camera_pivot.global_position.distance_to(hit["position"]) - camera_collision_margin, 3.5, camera_distance)

	chase_camera.position = Vector3(0.0, 0.0, actual_dist)
	chase_camera.look_at(camera_pivot.global_position, Vector3.UP)
