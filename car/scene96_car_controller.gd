extends VehicleBody3D

const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

## Complete typed GDScript 4-seater controller for Sketchfab_Scene96
## (res://1234/car__4__3d_model.glb), aligned to face -Z with uniform positive scale.
## Features:
##   - Exact AABB-centered wheel pivots + vertical suspension tracking (zero wobble/lag)
##   - 4 real door hinge pivots (door body + window glass rotate together, 70 deg swing)
##   - 4 smaller-scale calibrated seat markers (FL driver, FR, RL, RR) & 4 entry Area3D zones
##   - Typed EnterState F enter/exit sequence with sequential leg step
##   - Dual camera system: CHASE (Roof/Chase) <-> FPP (Bonnet/Eye view, -6.5 deg, FOV 88) via C
## Controls:
##   F = Enter/Exit nearest door (kept separate from E weapon pickup/drop toggle)
##   C / V = Switch Camera (Roof Chase <-> FPP Bonnet View)
##   W/S = Throttle/Brake/Reverse, A/D = Steer, Space = Handbrake Drift, Shift = Boost, Esc = Mouse

enum CameraMode { CHASE, FPP }
enum EnterState { IDLE, APPROACH, OPEN_DOOR, DUCK_SIT, SETTLE, CLOSE_DOOR, DRIVING, EXITING }

const SEAT_TAGS: Array[StringName] = [&"FL", &"FR", &"RL", &"RR"]
const SEAT_LABELS: Dictionary = {
	&"FL": "Front-Left (Driver)",
	&"FR": "Front-Right (Passenger)",
	&"RL": "Rear-Left (Passenger)",
	&"RR": "Rear-Right (Passenger)",
}
const DOOR_GLB_NODES: Dictionary = {
	&"FL": "prim21_67", # body + mirror + glass Object_116
	&"FR": "prim0_2",   # body + mirror + glass Object_13
	&"RL": "prim5_27",  # body + glass Object_52
	&"RR": "prim1_10",  # body + glass Object_22
}
const DOOR_OPEN_DEG: Dictionary = {
	&"FL": -70.0, # Left doors swing outward toward -X
	&"FR": 70.0,  # Right doors swing outward toward +X
	&"RL": -70.0,
	&"RR": 70.0,
}
const DEFAULT_HINGE_POS: Dictionary = {
	&"FL": Vector3(-1.32, 1.15, -1.35),
	&"FR": Vector3(1.33, 1.15, -1.36),
	&"RL": Vector3(-1.32, 1.15, -0.05),
	&"RR": Vector3(1.33, 1.15, -0.05),
}
# Calibrated for smaller player scale & floorboard Y=0.48..0.60, roof liner Y=2.18:
# Hips at Y=0.94 -> eyes ~1.66 (windshield/window view), feet >= 0.56 (above floorboard)
const DEFAULT_SEAT_POS: Dictionary = {
	&"FL": Vector3(-0.60, 0.94, -0.22),
	&"FR": Vector3(0.60, 0.94, -0.22),
	&"RL": Vector3(-0.60, 0.94, 1.08),
	&"RR": Vector3(0.60, 0.94, 1.08),
}
const DEFAULT_HANDLE_POS: Dictionary = {
	&"FL": Vector3(-1.46, 1.24, -0.05),
	&"FR": Vector3(1.46, 1.24, -0.05),
	&"RL": Vector3(-1.46, 1.26, 1.22),
	&"RR": Vector3(1.46, 1.26, 1.22),
}
const DEFAULT_ENTRY_POS: Dictionary = {
	&"FL": Vector3(-2.35, 1.0, -0.60),
	&"FR": Vector3(2.35, 1.0, -0.60),
	&"RL": Vector3(-2.35, 1.0, 0.72),
	&"RR": Vector3(2.35, 1.0, 0.72),
}
const DEFAULT_STEER_HAND_L: Vector3 = Vector3(-0.84, 1.45, -0.84)
const DEFAULT_STEER_HAND_R: Vector3 = Vector3(-0.39, 1.45, -0.84)
const STEER_WHEEL_CENTER: Vector3 = Vector3(-0.615, 1.441, -0.84)
const WHEEL_GLB_SPECS: Array[Array] = [
	["prim49_138", "Object_234", &"FL"],
	["prim48_135", "Object_229", &"FR"],
	["prim50_141", "Object_239", &"RL"],
	["prim47_132", "Object_224", &"RR"],
]

@export_group("Engine, Speed & Braking")
@export var engine_power: float = 22500.0
@export var boost_multiplier: float = 1.25
@export var max_speed_kmh: float = 200.0
@export var boost_max_speed_kmh: float = 220.0
@export var max_reverse_kmh: float = 38.0
@export var brake_power: float = 95.0
@export var handbrake_power: float = 42.0
@export var coast_brake: float = 0.0

@export_group("Steering, Grip & Drift")
@export var max_steer: float = 0.36
@export var steer_speed: float = 3.8
@export var steer_return_speed: float = 6.2
@export var high_speed_steer_scale: float = 0.36
@export var front_friction_slip: float = 2.4
@export var rear_friction_slip: float = 2.25
@export var drift_front_slip: float = 2.5
@export var drift_rear_slip: float = 1.32
@export var grip_recovery_rate: float = 5.2
@export var wheel_roll_influence_val: float = 0.0
@export var custom_com_offset: Vector3 = Vector3(0.0, -0.50, -0.15)
@export var body_linear_damp: float = 0.05
@export var body_angular_damp: float = 1.45

@export_group("Suspension")
@export var wheel_radius: float = 0.501
@export var wheel_rest_length: float = 0.16
@export var suspension_travel: float = 0.20
@export var suspension_max_force: float = 20000.0
@export var front_suspension_stiffness: float = 30.0
@export var front_damping_compression: float = 0.72
@export var front_damping_relaxation: float = 0.88
@export var rear_suspension_stiffness: float = 28.0
@export var rear_damping_compression: float = 0.68
@export var rear_damping_relaxation: float = 0.84

@export_group("Enter/Exit Sequence Timings")
@export var approach_duration: float = 0.35
@export var reach_lead_duration: float = 0.22
@export var open_door_duration: float = 0.55
@export var duck_sit_duration: float = 0.75
@export var settle_duration: float = 0.35
@export var close_door_duration: float = 0.40
@export var exit_lateral_offset: float = 2.25
@export var interact_distance: float = 4.2

@export_group("Dual Camera System")
@export var eye_offset_from_seat: Vector3 = Vector3(0.0, 0.72, -0.14)
@export var fpp_default_pitch_deg: float = -6.5
@export var fpp_yaw_limit_deg: float = 85.0
@export var fpp_pitch_min_deg: float = -28.0
@export var fpp_pitch_max_deg: float = 32.0
@export var fpp_fov: float = 88.0
@export var fpp_max_speed_fov: float = 104.0
@export var fpp_shake_strength: float = 0.022
@export var fpp_near: float = 0.08
@export var chase_fov: float = 72.0
@export var mouse_sensitivity: float = 0.003
@export var camera_pitch_min: float = -0.25
@export var camera_pitch_max: float = 0.72
@export var camera_distance: float = 10.2
@export var camera_target_height: float = 2.55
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
@export var drive_on_start: bool = false

@onready var car_model: Node3D = get_node_or_null("CarModel") as Node3D
@onready var wheel_fl: VehicleWheel3D = get_node_or_null("FL") as VehicleWheel3D
@onready var wheel_fr: VehicleWheel3D = get_node_or_null("FR") as VehicleWheel3D
@onready var wheel_rl: VehicleWheel3D = get_node_or_null("RL") as VehicleWheel3D
@onready var wheel_rr: VehicleWheel3D = get_node_or_null("RR") as VehicleWheel3D
@onready var camera_pivot: Node3D = get_node_or_null("CameraPivot") as Node3D
@onready var chase_camera: Camera3D = get_node_or_null("CameraPivot/ChaseCamera") as Camera3D
@onready var fpp_camera: Camera3D = get_node_or_null("FPPCamera") as Camera3D
@onready var steer_hand_l: Marker3D = get_node_or_null("SteeringHand_L") as Marker3D
@onready var steer_hand_r: Marker3D = get_node_or_null("SteeringHand_R") as Marker3D

var _enter_state: EnterState = EnterState.IDLE
var _active_seat_id: StringName = &""
var _camera_mode: CameraMode = CameraMode.CHASE
var _seq_token: int = 0

var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _player_original_parent: Node = null
var _player_saved_scale: Vector3 = Vector3.ONE
var _player_weapon_grip: Node3D = null
var _player_weapon_was_visible: bool = false
var _player_weapon_was_processing: bool = true
var _terrain: Node = null

var _cam_yaw: float = 0.0
var _cam_pitch: float = 0.22
var _fpp_yaw: float = 0.0
var _fpp_pitch: float = deg_to_rad(-6.5)
var _idle_mouse_timer: float = 0.0

var _current_front_slip: float = 2.4
var _current_rear_slip: float = 2.25
var _wheel_spin_angle: float = 0.0

var _door_hinges: Dictionary = {}
var _door_tweens: Dictionary = {}
var _seat_markers: Dictionary = {}
var _entry_areas: Dictionary = {}
var _players_in_entry: Dictionary = {}

var _wheel_pivots: Dictionary = {}
var _wheel_pivot_base_y: Dictionary = {}
var _wheel_nodes: Dictionary = {}

var _smoke_rl: CPUParticles3D = null
var _smoke_rr: CPUParticles3D = null

var _hud_layer: CanvasLayer = null
var _hud_label: Label = null
var _gearbox: Node = null
var _shift_shake_env: float = 0.0
var _shake_time: float = 0.0


func _ready() -> void:
	can_sleep = false
	sleeping = false
	collision_layer = 2
	collision_mask = terrain_ray_mask
	linear_damp = body_linear_damp
	angular_damp = body_angular_damp
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = custom_com_offset

	_fpp_pitch = deg_to_rad(fpp_default_pitch_deg)
	_wheel_nodes = {
		&"FL": wheel_fl,
		&"FR": wheel_fr,
		&"RL": wheel_rl,
		&"RR": wheel_rr,
	}

	_current_front_slip = front_friction_slip
	_current_rear_slip = rear_friction_slip
	_disable_stray_model_colliders()
	_apply_wheel_settings()
	_setup_visual_wheel_pivots()
	_setup_doors_seats_and_entries()
	_setup_dual_cameras()
	_setup_hud()
	if enable_tire_smoke:
		_setup_tire_smoke()
	var gear_ratios_typed: Array[float] = [0.78, 0.96, 1.08, 1.18, 1.25]
	var upshift_speeds_typed: Array[float] = [32.0, 62.0, 98.0, 145.0, 200.0]
	var hold_times_typed: Array[float] = [1.0, 1.0, 1.0, 2.0, 99.0]
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.VINTAGE_SEDAN,
		max_speed_kmh,
		boost_max_speed_kmh,
		max_reverse_kmh,
		gear_ratios_typed,
		0.48,
		-9.5,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		3.60,
		"res://Ca SOUND/gear_shift_khachak.wav",
		upshift_speeds_typed,
		0.45,
		hold_times_typed,
		14.0
	)
	if _gearbox != null:
		_gearbox.set("upshift_rpm", 0.72)
		_gearbox.set("shift_jolt_duration", 0.20)
		_gearbox.set("shift_pitch_jolt_strength", 420.0)

	if get_parent() != null:
		_player = get_parent().get_node_or_null("Player") as CharacterBody3D
		_terrain = get_parent().get_node_or_null("Terrain3D")

	if camera_pivot != null:
		camera_pivot.top_level = true
		camera_pivot.global_position = global_position + Vector3(0.0, camera_target_height, 0.0)
	_cam_yaw = _get_car_yaw()

	if drive_on_start:
		_enter_seat_immediate(&"FL")


func _disable_stray_model_colliders() -> void:
	if car_model == null:
		return
	var stack: Array[Node] = [car_model]
	while not stack.is_empty():
		var cur: Node = stack.pop_back() as Node
		for ch: Node in cur.get_children():
			stack.push_back(ch)
		if cur is CollisionObject3D:
			var co: CollisionObject3D = cur as CollisionObject3D
			co.collision_layer = 0
			co.collision_mask = 0
		elif cur is CollisionShape3D:
			(cur as CollisionShape3D).disabled = true


func _apply_wheel_settings() -> void:
	for seat_id: StringName in SEAT_TAGS:
		var w: VehicleWheel3D = _wheel_nodes.get(seat_id) as VehicleWheel3D
		if w == null:
			continue
		var is_front: bool = (seat_id == &"FL" or seat_id == &"FR")
		w.use_as_steering = is_front
		w.use_as_traction = not is_front
		w.wheel_radius = wheel_radius
		w.wheel_rest_length = wheel_rest_length
		w.suspension_travel = suspension_travel
		w.suspension_max_force = suspension_max_force
		w.suspension_stiffness = front_suspension_stiffness if is_front else rear_suspension_stiffness
		w.damping_compression = front_damping_compression if is_front else rear_damping_compression
		w.damping_relaxation = front_damping_relaxation if is_front else rear_damping_relaxation
		w.wheel_roll_influence = wheel_roll_influence_val
		w.wheel_friction_slip = _current_front_slip if is_front else _current_rear_slip


func _compute_mesh_aabb_center_in_car_space(mesh_node: MeshInstance3D) -> Dictionary:
	var result: Dictionary = {"valid": false, "center": Vector3.ZERO, "radius": wheel_radius}
	if mesh_node == null or mesh_node.mesh == null:
		return result
	var aabb: AABB = mesh_node.mesh.get_aabb()
	var to_car: Transform3D = global_transform.affine_inverse() * mesh_node.global_transform
	var min_v: Vector3 = Vector3(INF, INF, INF)
	var max_v: Vector3 = Vector3(-INF, -INF, -INF)
	for ix: int in range(2):
		for iy: int in range(2):
			for iz: int in range(2):
				var corner: Vector3 = aabb.position + Vector3(
					aabb.size.x * float(ix),
					aabb.size.y * float(iy),
					aabb.size.z * float(iz)
				)
				var p: Vector3 = to_car * corner
				min_v.x = minf(min_v.x, p.x)
				min_v.y = minf(min_v.y, p.y)
				min_v.z = minf(min_v.z, p.z)
				max_v.x = maxf(max_v.x, p.x)
				max_v.y = maxf(max_v.y, p.y)
				max_v.z = maxf(max_v.z, p.z)
	var sz: Vector3 = max_v - min_v
	result["valid"] = true
	result["center"] = (min_v + max_v) * 0.5
	result["radius"] = maxf(sz.y, sz.z) * 0.5
	return result


func _setup_visual_wheel_pivots() -> void:
	if car_model == null:
		return
	for spec: Array in WHEEL_GLB_SPECS:
		var group_name: String = String(spec[0])
		var tire_mesh_name: String = String(spec[1])
		var seat_id: StringName = spec[2] as StringName
		var wheel_group: Node3D = car_model.find_child(group_name, true, false) as Node3D
		if wheel_group == null:
			push_warning("[Scene96] Wheel group '%s' (%s) not found." % [group_name, String(seat_id)])
			continue
		var tire_mesh: MeshInstance3D = wheel_group.find_child(tire_mesh_name, true, false) as MeshInstance3D
		var center_info: Dictionary = _compute_mesh_aabb_center_in_car_space(tire_mesh)
		var axle_local: Vector3 = Vector3.ZERO
		if bool(center_info["valid"]):
			axle_local = center_info["center"] as Vector3
		else:
			var wn: VehicleWheel3D = _wheel_nodes.get(seat_id) as VehicleWheel3D
			axle_local = wn.position if wn != null else Vector3.ZERO

		var w_node: VehicleWheel3D = _wheel_nodes.get(seat_id) as VehicleWheel3D
		if w_node != null:
			w_node.position = Vector3(axle_local.x, axle_local.y + wheel_rest_length * 0.72, axle_local.z)
			if bool(center_info["valid"]):
				var measured_r: float = float(center_info["radius"])
				if measured_r > 0.25 and measured_r < 1.2:
					w_node.wheel_radius = measured_r

		var pivot: Node3D = Node3D.new()
		pivot.name = "VisualWheelPivot_" + String(seat_id)
		add_child(pivot)
		pivot.position = axle_local
		wheel_group.reparent(pivot, true)
		_wheel_pivots[seat_id] = pivot
		_wheel_pivot_base_y[seat_id] = axle_local.y


func _setup_doors_seats_and_entries() -> void:
	for seat_id: StringName in SEAT_TAGS:
		var tag_str: String = String(seat_id)
		var hinge_name: String = "DoorHinge_" + tag_str
		var hinge: Node3D = get_node_or_null(hinge_name) as Node3D
		if hinge == null:
			hinge = Node3D.new()
			hinge.name = hinge_name
			hinge.position = DEFAULT_HINGE_POS[seat_id] as Vector3
			add_child(hinge)
		_door_hinges[seat_id] = hinge

		if car_model != null:
			var door_group_name: String = String(DOOR_GLB_NODES[seat_id])
			var door_node: Node3D = car_model.find_child(door_group_name, true, false) as Node3D
			if door_node != null:
				door_node.reparent(hinge, true)
			else:
				push_warning("[Scene96] Door mesh group '%s' (%s) not found." % [door_group_name, tag_str])

		var seat_name: String = "Seat_" + tag_str
		var seat: Node3D = get_node_or_null(seat_name) as Node3D
		if seat == null:
			seat = Marker3D.new()
			seat.name = seat_name
			seat.position = DEFAULT_SEAT_POS[seat_id] as Vector3
			add_child(seat)
		_seat_markers[seat_id] = seat

		var entry_name: String = "Entry_" + tag_str
		var entry: Area3D = get_node_or_null(entry_name) as Area3D
		if entry == null:
			entry = Area3D.new()
			entry.name = entry_name
			entry.position = DEFAULT_ENTRY_POS[seat_id] as Vector3
			entry.collision_layer = 0
			entry.collision_mask = 1
			var cs: CollisionShape3D = CollisionShape3D.new()
			var box: BoxShape3D = BoxShape3D.new()
			box.size = Vector3(1.8, 2.2, 1.8)
			cs.shape = box
			entry.add_child(cs)
			add_child(entry)
		entry.monitoring = true
		entry.monitorable = false
		_entry_areas[seat_id] = entry
		_players_in_entry[seat_id] = false
		var enter_cb: Callable = Callable(self, "_on_entry_body_entered").bind(seat_id)
		var exit_cb: Callable = Callable(self, "_on_entry_body_exited").bind(seat_id)
		if not entry.body_entered.is_connected(enter_cb):
			entry.body_entered.connect(enter_cb)
		if not entry.body_exited.is_connected(exit_cb):
			entry.body_exited.connect(exit_cb)


func _setup_dual_cameras() -> void:
	if chase_camera != null:
		chase_camera.fov = chase_fov
	if steer_hand_l == null:
		steer_hand_l = Marker3D.new()
		steer_hand_l.name = "SteeringHand_L"
		steer_hand_l.position = DEFAULT_STEER_HAND_L
		add_child(steer_hand_l)
	if steer_hand_r == null:
		steer_hand_r = Marker3D.new()
		steer_hand_r.name = "SteeringHand_R"
		steer_hand_r.position = DEFAULT_STEER_HAND_R
		add_child(steer_hand_r)
	if fpp_camera == null:
		fpp_camera = Camera3D.new()
		fpp_camera.name = "FPPCamera"
		add_child(fpp_camera)
	fpp_camera.fov = fpp_fov
	fpp_camera.near = fpp_near
	fpp_camera.current = false
	_position_fpp_camera()


func _setup_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "Scene96HUD"
	_hud_layer.layer = 10
	add_child(_hud_layer)

	_hud_label = Label.new()
	_hud_label.name = "PromptLabel"
	_hud_label.anchor_left = 0.5
	_hud_label.anchor_right = 0.5
	_hud_label.anchor_top = 1.0
	_hud_label.anchor_bottom = 1.0
	_hud_label.offset_left = -290.0
	_hud_label.offset_right = 290.0
	_hud_label.offset_top = -76.0
	_hud_label.offset_bottom = -36.0
	_hud_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hud_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hud_label.add_theme_font_size_override("font_size", 18)
	_hud_label.add_theme_color_override("font_color", Color(1.0, 0.96, 0.85, 1.0))
	_hud_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.85))
	_hud_label.add_theme_constant_override("outline_size", 4)
	_hud_label.visible = false
	_hud_layer.add_child(_hud_label)


func _setup_tire_smoke() -> void:
	_smoke_rl = _create_smoke_emitter(wheel_rl, "SmokeRL")
	_smoke_rr = _create_smoke_emitter(wheel_rr, "SmokeRR")


func _create_smoke_emitter(parent_wheel: VehicleWheel3D, node_name: String) -> CPUParticles3D:
	if parent_wheel == null:
		return null
	var p: CPUParticles3D = CPUParticles3D.new()
	p.name = node_name
	p.position = Vector3(0.0, -wheel_radius * 0.8, 0.0)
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
	var mesh: SphereMesh = SphereMesh.new()
	mesh.radius = 0.28
	mesh.height = 0.56
	mesh.radial_segments = 6
	mesh.rings = 4
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.85, 0.85, 0.88, 0.3)
	mesh.material = mat
	p.mesh = mesh
	parent_wheel.add_child(p)
	return p


func _on_entry_body_entered(body: Node3D, seat_id: StringName) -> void:
	if _is_player_body(body):
		_players_in_entry[seat_id] = true


func _on_entry_body_exited(body: Node3D, seat_id: StringName) -> void:
	if _is_player_body(body):
		_players_in_entry[seat_id] = false


func _is_player_body(body: Node3D) -> bool:
	if body == null:
		return false
	if _player != null and body == _player:
		return true
	return body.name == "Player" and body is CharacterBody3D


func _find_nearest_door_id() -> StringName:
	if _player == null and get_parent() != null:
		_player = get_parent().get_node_or_null("Player") as CharacterBody3D
	if _player == null:
		return &""
	var p_pos: Vector3 = _player.global_position
	var best_id: StringName = &""
	var best_dist: float = INF
	var any_in_zone: bool = false
	for seat_id: StringName in SEAT_TAGS:
		if bool(_players_in_entry.get(seat_id, false)):
			any_in_zone = true
			var area: Area3D = _entry_areas.get(seat_id) as Area3D
			var d: float = p_pos.distance_to(area.global_position) if area != null else INF
			if d < best_dist:
				best_dist = d
				best_id = seat_id
	if any_in_zone:
		return best_id
	for seat_id: StringName in SEAT_TAGS:
		var area2: Area3D = _entry_areas.get(seat_id) as Area3D
		if area2 == null:
			continue
		var d2: float = p_pos.distance_to(area2.global_position)
		if d2 <= interact_distance and d2 < best_dist:
			best_dist = d2
			best_id = seat_id
	return best_id


func _tween_door(seat_id: StringName, open_door: bool, duration: float) -> Tween:
	var hinge: Node3D = _door_hinges.get(seat_id) as Node3D
	if hinge == null:
		return null
	var prev: Tween = _door_tweens.get(seat_id) as Tween
	if prev != null and prev.is_valid():
		prev.kill()
	var target_deg: float = float(DOOR_OPEN_DEG[seat_id]) if open_door else 0.0
	var tw: Tween = create_tween()
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_OUT if open_door else Tween.EASE_IN_OUT)
	tw.tween_property(hinge, "rotation:y", deg_to_rad(target_deg), duration)
	_door_tweens[seat_id] = tw
	return tw


func _get_car_yaw() -> float:
	var fwd: Vector3 = -global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.0001:
		return global_rotation.y
	return atan2(-fwd.x, -fwd.z)


func _apply_camera_mode(mode: CameraMode) -> void:
	_camera_mode = mode
	if mode == CameraMode.FPP:
		_fpp_yaw = 0.0
		_fpp_pitch = deg_to_rad(fpp_default_pitch_deg)
		_position_fpp_camera()
		if chase_camera != null:
			chase_camera.current = false
		if fpp_camera != null:
			fpp_camera.fov = fpp_fov
			fpp_camera.near = fpp_near
			fpp_camera.current = true
		if _player != null and _player.has_method("set_head_hidden_for_fpp"):
			_player.call("set_head_hidden_for_fpp", true)
	else:
		_cam_yaw = _get_car_yaw()
		_idle_mouse_timer = 0.0
		if fpp_camera != null:
			fpp_camera.current = false
		if chase_camera != null:
			chase_camera.fov = chase_fov
			chase_camera.current = true
		if _player != null and _player.has_method("set_head_hidden_for_fpp"):
			_player.call("set_head_hidden_for_fpp", false)


func _position_fpp_camera() -> void:
	if fpp_camera == null:
		return
	var seat_id: StringName = _active_seat_id if _active_seat_id != &"" else &"FL"
	var seat: Node3D = _seat_markers.get(seat_id) as Node3D
	var seat_local: Vector3 = seat.position if seat != null else (DEFAULT_SEAT_POS[seat_id] as Vector3)
	fpp_camera.position = seat_local + eye_offset_from_seat
	fpp_camera.rotation = Vector3(_fpp_pitch, _fpp_yaw, 0.0)


func _get_steer_wheel_hand_targets() -> Array[Vector3]:
	var base_l: Vector3 = steer_hand_l.position if steer_hand_l != null else DEFAULT_STEER_HAND_L
	var base_r: Vector3 = steer_hand_r.position if steer_hand_r != null else DEFAULT_STEER_HAND_R
	var wheel_roll: float = steering * 2.2
	var rot: Basis = Basis(Vector3.BACK, wheel_roll)
	var world_l: Vector3 = to_global(STEER_WHEEL_CENTER + rot * (base_l - STEER_WHEEL_CENTER))
	var world_r: Vector3 = to_global(STEER_WHEEL_CENTER + rot * (base_r - STEER_WHEEL_CENTER))
	return [world_l, world_r]


func _get_player_skeleton() -> Skeleton3D:
	if _player == null:
		return null
	return _player.find_child("Skeleton3D", true, false) as Skeleton3D


func _get_seated_player_local_offset() -> Vector3:
	var hips_off: float = 1.306
	if _player != null and _player.has_method("get_hips_height_offset"):
		hips_off = float(_player.call("get_hips_height_offset"))
	return Vector3(0.0, -hips_off, 0.0)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var key_ev: InputEventKey = event as InputEventKey
		if key_ev.keycode == KEY_F:
			if _enter_state == EnterState.DRIVING:
				_exit_car_sequence()
				get_viewport().set_input_as_handled()
			elif _enter_state == EnterState.IDLE:
				var near_id: StringName = _find_nearest_door_id()
				if near_id != &"":
					_enter_seat_sequence(near_id)
					get_viewport().set_input_as_handled()
			return
		elif _enter_state == EnterState.DRIVING and (key_ev.keycode == KEY_C or key_ev.keycode == KEY_V):
			var next_mode: CameraMode = CameraMode.FPP if _camera_mode == CameraMode.CHASE else CameraMode.CHASE
			_apply_camera_mode(next_mode)
			get_viewport().set_input_as_handled()
			return
		elif _enter_state == EnterState.DRIVING and _gearbox != null and bool(_gearbox.call("handle_manual_shift_input", key_ev)):
			get_viewport().set_input_as_handled()
			return
		elif key_ev.keycode == KEY_ESCAPE and _enter_state == EnterState.DRIVING:
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			else:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			get_viewport().set_input_as_handled()
			return

	if _enter_state == EnterState.DRIVING and event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
			if _camera_mode == CameraMode.FPP:
				var yaw_lim: float = deg_to_rad(fpp_yaw_limit_deg)
				_fpp_yaw = clampf(_fpp_yaw - mm.relative.x * mouse_sensitivity, -yaw_lim, yaw_lim)
				_fpp_pitch = clampf(_fpp_pitch - mm.relative.y * mouse_sensitivity, deg_to_rad(fpp_pitch_min_deg), deg_to_rad(fpp_pitch_max_deg))
			else:
				_cam_yaw -= mm.relative.x * mouse_sensitivity
				_cam_pitch = clampf(_cam_pitch + mm.relative.y * mouse_sensitivity, camera_pitch_min, camera_pitch_max)
				_idle_mouse_timer = 0.0


func _prepare_player_for_seat() -> void:
	if _player == null:
		return
	if _player_original_parent == null:
		_player_original_parent = _player.get_parent()
	_player_camera = _player.get_node_or_null("%Camera3D") as Camera3D
	_player_saved_scale = _player.scale
	_player.set_physics_process(false)
	_player.set_process_unhandled_input(false)
	_player.velocity = Vector3.ZERO
	var p_col: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if p_col != null:
		p_col.disabled = true
	if _player.has_method("set_vehicle_lock"):
		_player.call("set_vehicle_lock", true)
	# Never hide whole player — keep soldier rig visible inside the cabin
	_player.visible = true
	# Pause weapon input/visibility inside car without dropping gun or touching unlimited ammo
	_player_weapon_grip = _player.get_node_or_null("WeaponGrip") as Node3D
	if _player_weapon_grip != null:
		_player_weapon_was_visible = _player_weapon_grip.visible
		_player_weapon_was_processing = _player_weapon_grip.is_processing_unhandled_input()
		_player_weapon_grip.visible = false
		_player_weapon_grip.set_process_unhandled_input(false)
		_player_weapon_grip.set_physics_process(false)


func _restore_player_from_seat() -> void:
	if _player == null:
		return
	var target_parent: Node = _player_original_parent if _player_original_parent != null else get_parent()
	if target_parent != null and _player.get_parent() != target_parent:
		_player.reparent(target_parent, true)
	_player.scale = _player_saved_scale
	_player.rotation = Vector3(0.0, global_rotation.y, 0.0)
	_player.visible = true
	if _player.has_method("set_vehicle_lock"):
		_player.call("set_vehicle_lock", false)
	elif _player.has_method("set_vehicle_seat_pose"):
		_player.call("set_vehicle_seat_pose", false, false, 0.0)
	var p_col: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if p_col != null:
		p_col.disabled = false
	_player.set_physics_process(true)
	_player.set_process_unhandled_input(true)
	if _player_weapon_grip != null:
		_player_weapon_grip.visible = _player_weapon_was_visible
		_player_weapon_grip.set_process_unhandled_input(_player_weapon_was_processing)
		_player_weapon_grip.set_physics_process(true)
		_player_weapon_grip = null


func _enter_seat_immediate(seat_id: StringName) -> void:
	_active_seat_id = seat_id
	_enter_state = EnterState.DRIVING
	var seat_node: Node3D = _seat_markers.get(seat_id) as Node3D
	if _player != null and seat_node != null:
		_prepare_player_for_seat()
		_player.reparent(seat_node, true)
		_player.position = _get_seated_player_local_offset()
		_player.rotation = Vector3.ZERO
		var skel: Skeleton3D = _get_player_skeleton()
		if _player.has_method("apply_seated_pose"):
			_player.call("apply_seated_pose", skel, seat_id, 1.0)
	_apply_camera_mode(CameraMode.CHASE)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _enter_seat_sequence(seat_id: StringName) -> void:
	if _enter_state != EnterState.IDLE:
		return
	_seq_token += 1
	var my_token: int = _seq_token
	_active_seat_id = seat_id
	if _player == null and get_parent() != null:
		_player = get_parent().get_node_or_null("Player") as CharacterBody3D

	var seat_node: Node3D = _seat_markers.get(seat_id) as Node3D
	var seat_pos: Vector3 = seat_node.position if seat_node != null else (DEFAULT_SEAT_POS[seat_id] as Vector3)
	var is_left_door: bool = (seat_id == &"FL" or seat_id == &"RL")
	var side_sign: float = -1.0 if is_left_door else 1.0
	var seated_offset: Vector3 = _get_seated_player_local_offset()
	var handle_world: Vector3 = to_global(DEFAULT_HANDLE_POS[seat_id] as Vector3)
	var use_right_hand: bool = is_left_door

	if _player == null or seat_node == null:
		_enter_state = EnterState.OPEN_DOOR
		_tween_door(seat_id, true, open_door_duration)
		await get_tree().create_timer(open_door_duration).timeout
		if not is_inside_tree() or _seq_token != my_token:
			return
		_enter_state = EnterState.DRIVING
		_apply_camera_mode(CameraMode.CHASE)
		_tween_door(seat_id, false, close_door_duration)
		return

	_prepare_player_for_seat()
	_player.reparent(self, true)

	# 1. APPROACH (~0.35s): move/align player to closest Entry_* marker facing door handle
	_enter_state = EnterState.APPROACH
	var stand_local: Vector3 = Vector3(side_sign * 1.98, seat_pos.y + seated_offset.y + 0.14, seat_pos.z + 0.08)
	var face_yaw: float = -PI * 0.5 if is_left_door else PI * 0.5
	var approach_tw: Tween = create_tween()
	approach_tw.set_trans(Tween.TRANS_SINE)
	approach_tw.set_ease(Tween.EASE_OUT)
	approach_tw.tween_property(_player, "position", stand_local, approach_duration)
	approach_tw.parallel().tween_property(_player, "rotation", Vector3(0.0, face_yaw, 0.0), approach_duration)
	await approach_tw.finished
	if not is_inside_tree() or _seq_token != my_token:
		return

	# 2. OPEN_DOOR: extend arm to door handle FIRST (no premature door open), then swing door + glass open
	_enter_state = EnterState.OPEN_DOOR
	if _player.has_method("set_door_reach_pose"):
		_player.call("set_door_reach_pose", true, handle_world, use_right_hand)
	await get_tree().create_timer(reach_lead_duration).timeout
	if not is_inside_tree() or _seq_token != my_token:
		return
	var open_tw: Tween = _tween_door(seat_id, true, open_door_duration)
	if open_tw != null:
		await open_tw.finished
	else:
		await get_tree().create_timer(open_door_duration).timeout
	if not is_inside_tree() or _seq_token != my_token:
		return

	# 3. DUCK_SIT (~0.75s): turn into opening, duck head ~25 deg, bend inner leg then outer leg
	_enter_state = EnterState.DUCK_SIT
	var duck_entry: Vector3 = Vector3(seat_pos.x * 0.92, seat_pos.y + seated_offset.y - 0.14, seat_pos.z)
	var duck_tw: Tween = create_tween()
	duck_tw.set_trans(Tween.TRANS_SINE)
	duck_tw.set_ease(Tween.EASE_IN_OUT)
	duck_tw.tween_property(_player, "position", duck_entry, duck_sit_duration)
	duck_tw.parallel().tween_property(_player, "rotation", Vector3.ZERO, duck_sit_duration * 0.65)
	duck_tw.parallel().tween_method(
		func(p: float) -> void:
			if _player != null and _player.has_method("set_duck_step_pose"):
				var inner_t: float = clampf(p * 1.8, 0.0, 1.0)
				var outer_t: float = clampf((p - 0.38) * 1.65, 0.0, 1.0)
				var duck_b: float = clampf(sin(minf(1.0, p) * PI * 0.85), 0.25, 1.0)
				_player.call("set_duck_step_pose", inner_t, outer_t, is_left_door, duck_b),
		0.0,
		1.0,
		duck_sit_duration
	)
	await duck_tw.finished
	if not is_inside_tree() or _seq_token != my_token:
		return

	# 4. SETTLE (~0.35s): straighten head below roofline, reparent to Seat_* marker, blend pose
	_enter_state = EnterState.SETTLE
	_player.reparent(seat_node, true)
	var skel: Skeleton3D = _get_player_skeleton()
	var settle_tw: Tween = create_tween()
	settle_tw.set_trans(Tween.TRANS_CUBIC)
	settle_tw.set_ease(Tween.EASE_OUT)
	settle_tw.tween_property(_player, "position", seated_offset, settle_duration)
	settle_tw.parallel().tween_property(_player, "rotation", Vector3.ZERO, settle_duration)
	settle_tw.parallel().tween_method(
		func(b: float) -> void:
			if _player != null and _player.has_method("apply_seated_pose"):
				_player.call("apply_seated_pose", skel, seat_id, b),
		0.0,
		1.0,
		settle_duration
	)
	await settle_tw.finished
	if not is_inside_tree() or _seq_token != my_token:
		return

	# 5. CLOSE_DOOR (~0.40s): swing door + glass shut, then enable driving (if FL)
	_enter_state = EnterState.CLOSE_DOOR
	var close_tw: Tween = _tween_door(seat_id, false, close_door_duration)
	if close_tw != null:
		await close_tw.finished
	else:
		await get_tree().create_timer(close_door_duration).timeout
	if not is_inside_tree() or _seq_token != my_token:
		return

	_enter_state = EnterState.DRIVING
	if _gearbox != null:
		_gearbox.call("set_occupied", true)
	_apply_camera_mode(CameraMode.CHASE)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _find_safe_exit_world_pos(seat_id: StringName) -> Vector3:
	var is_left_door: bool = (seat_id == &"FL" or seat_id == &"RL")
	var side_sign: float = -1.0 if is_left_door else 1.0
	var seat: Node3D = _seat_markers.get(seat_id) as Node3D
	var z_off: float = seat.position.z if seat != null else 0.0
	var world_probe: Vector3 = to_global(Vector3(side_sign * exit_lateral_offset, 1.5, z_off))
	var space_state: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space_state != null:
		var excludes: Array[RID] = [get_rid()]
		if _player != null:
			excludes.append(_player.get_rid())
		var q: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(
			world_probe + Vector3(0.0, 2.5, 0.0),
			world_probe + Vector3(0.0, -8.0, 0.0),
			terrain_ray_mask,
			excludes
		)
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit: Dictionary = space_state.intersect_ray(q)
		if not hit.is_empty():
			var hp: Vector3 = hit["position"] as Vector3
			return hp + Vector3(0.0, 0.12, 0.0)
	return to_global(Vector3(side_sign * exit_lateral_offset, 0.35, z_off))


func _exit_car_sequence() -> void:
	if _enter_state != EnterState.DRIVING:
		return
	_seq_token += 1
	var my_token: int = _seq_token
	_enter_state = EnterState.EXITING
	if _gearbox != null:
		_gearbox.call("set_occupied", false)
	var seat_id: StringName = _active_seat_id if _active_seat_id != &"" else &"FL"
	var is_left_door: bool = (seat_id == &"FL" or seat_id == &"RL")
	var side_sign: float = -1.0 if is_left_door else 1.0
	var seat_node: Node3D = _seat_markers.get(seat_id) as Node3D
	var seat_pos: Vector3 = seat_node.position if seat_node != null else (DEFAULT_SEAT_POS[seat_id] as Vector3)

	engine_force = 0.0
	brake = 4.0
	for w_id: StringName in SEAT_TAGS:
		var w: VehicleWheel3D = _wheel_nodes.get(w_id) as VehicleWheel3D
		if w != null:
			w.brake = 0.0
	if _smoke_rl != null:
		_smoke_rl.emitting = false
	if _smoke_rr != null:
		_smoke_rr.emitting = false

	# Restore head visibility before stepping out
	if _player != null and _player.has_method("set_head_hidden_for_fpp"):
		_player.call("set_head_hidden_for_fpp", false)

	# 1. Open occupied door
	var open_tw: Tween = _tween_door(seat_id, true, close_door_duration)
	if open_tw != null:
		await open_tw.finished
	else:
		await get_tree().create_timer(close_door_duration).timeout
	if not is_inside_tree() or _seq_token != my_token:
		return

	# 2. Reverse duck-step outward past door frame (outer leg then inner leg)
	if _player != null:
		_player.reparent(self, true)
		var out_local: Vector3 = Vector3(side_sign * 2.02, seat_pos.y + _get_seated_player_local_offset().y, seat_pos.z)
		var exit_tw: Tween = create_tween()
		exit_tw.set_trans(Tween.TRANS_SINE)
		exit_tw.set_ease(Tween.EASE_OUT)
		exit_tw.tween_property(_player, "position", out_local, duck_sit_duration * 0.72)
		exit_tw.parallel().tween_method(
			func(p: float) -> void:
				if _player != null and _player.has_method("set_duck_step_pose"):
					var outer_t: float = clampf(1.0 - p * 1.6, 0.0, 1.0)
					var inner_t: float = clampf(1.0 - maxf(0.0, p - 0.35) * 1.6, 0.0, 1.0)
					var duck_b: float = clampf(1.0 - p * 0.9, 0.1, 1.0)
					_player.call("set_duck_step_pose", inner_t, outer_t, is_left_door, duck_b),
			0.0,
			1.0,
			duck_sit_duration * 0.72
		)
		await exit_tw.finished
		if not is_inside_tree() or _seq_token != my_token:
			return

	# 3. Snap safely onto road/Terrain3D, restore scale/physics/input/camera
	var exit_pos: Vector3 = _find_safe_exit_world_pos(seat_id)
	_restore_player_from_seat()
	if _player != null:
		_player.global_position = exit_pos
		_player.velocity = Vector3.ZERO
	if _player_camera != null:
		_player_camera.current = true
	if fpp_camera != null:
		fpp_camera.current = false
	if chase_camera != null:
		chase_camera.current = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	# 4. Close door cleanly
	var close_tw: Tween = _tween_door(seat_id, false, close_door_duration)
	if close_tw != null:
		await close_tw.finished
	if not is_inside_tree() or _seq_token != my_token:
		return

	_active_seat_id = &""
	_enter_state = EnterState.IDLE


func _physics_process(delta: float) -> void:
	var forward_speed: float = linear_velocity.dot(-global_transform.basis.z)
	var speed_mps: float = linear_velocity.length()
	var speed_kmh: float = speed_mps * 3.6
	var is_drifting: bool = false
	var is_occupied: bool = (_enter_state == EnterState.DRIVING)
	var is_driver: bool = is_occupied and (_active_seat_id == &"FL")

	if is_driver:
		var throttle: float = Input.get_axis("brake_reverse", "accelerate")
		var steer_input: float = Input.get_axis("steer_right", "steer_left")
		var is_handbrake: bool = Input.is_action_pressed("handbrake")
		var is_boost: bool = Input.is_action_pressed("boost") if InputMap.has_action("boost") else Input.is_key_pressed(KEY_SHIFT)

		if absf(throttle) > 0.01 or absf(steer_input) > 0.01 or is_handbrake or is_boost:
			sleeping = false

		var speed_ratio: float = clampf(speed_kmh / maxf(1.0, max_speed_kmh), 0.0, 1.0)
		var steer_scale: float = lerpf(1.0, high_speed_steer_scale, speed_ratio)
		var target_steer: float = clampf(steer_input * max_steer * steer_scale, -max_steer, max_steer)
		var steer_rate: float = steer_speed if absf(steer_input) > 0.05 else steer_return_speed
		steering = clampf(move_toward(steering, target_steer, steer_rate * delta), -max_steer, max_steer)

		is_drifting = is_handbrake and speed_kmh > 12.0 and absf(steer_input) > 0.1
		var target_f_slip: float = drift_front_slip if is_handbrake else front_friction_slip
		var target_r_slip: float = drift_rear_slip if is_handbrake else rear_friction_slip
		_current_front_slip = move_toward(_current_front_slip, target_f_slip, grip_recovery_rate * delta)
		_current_rear_slip = move_toward(_current_rear_slip, target_r_slip, grip_recovery_rate * delta)
		for f_id: StringName in [&"FL", &"FR"]:
			var fw: VehicleWheel3D = _wheel_nodes.get(f_id) as VehicleWheel3D
			if fw != null:
				fw.wheel_friction_slip = _current_front_slip
		for r_id: StringName in [&"RL", &"RR"]:
			var rw: VehicleWheel3D = _wheel_nodes.get(r_id) as VehicleWheel3D
			if rw != null:
				rw.wheel_friction_slip = _current_rear_slip

		for w_id: StringName in SEAT_TAGS:
			var w: VehicleWheel3D = _wheel_nodes.get(w_id) as VehicleWheel3D
			if w != null:
				var is_rear: bool = (w_id == &"RL" or w_id == &"RR")
				w.brake = handbrake_power if (is_handbrake and is_rear) else 0.0

		var top_spd: float = boost_max_speed_kmh if is_boost else max_speed_kmh
		var active_power: float = engine_power * (boost_multiplier if is_boost else 1.0)
		var gear_mult: float = 1.0
		var shift_brake: float = 0.0
		if _gearbox != null:
			gear_mult = float(_gearbox.call("update_transmission", forward_speed, throttle, is_boost, delta))
			if _gearbox.has_method("get_shift_brake_force"):
				shift_brake = float(_gearbox.call("get_shift_brake_force"))
			if _gearbox.has_method("consume_shift_pitch_impulse"):
				var pitch_imp: float = float(_gearbox.call("consume_shift_pitch_impulse"))
				if absf(pitch_imp) > 0.1:
					apply_torque_impulse(global_transform.basis.x * clampf(pitch_imp, -550.0, 550.0))
			if _gearbox.has_method("consume_shift_shake"):
				var sh: float = float(_gearbox.call("consume_shift_shake"))
				if sh > 0.01:
					_shift_shake_env = maxf(_shift_shake_env, sh)

		if is_handbrake:
			engine_force = 0.0
			brake = 0.0
		elif throttle > 0.0:
			if forward_speed < -1.5:
				engine_force = 0.0
				brake = brake_power
			elif speed_kmh < top_spd:
				brake = shift_brake
				engine_force = -throttle * active_power * gear_mult
			else:
				engine_force = 0.0
				brake = shift_brake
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
		brake = 0.0 if is_occupied else 4.0
		for w_id: StringName in SEAT_TAGS:
			var w: VehicleWheel3D = _wheel_nodes.get(w_id) as VehicleWheel3D
			if w != null:
				w.brake = 0.0

	if is_occupied and _player != null:
		var active_seat: Node3D = _seat_markers.get(_active_seat_id) as Node3D
		if active_seat != null and _player.get_parent() == active_seat:
			# Lock player strictly to Seat_* cushion so no ground/terrain override can pull it down
			_player.position = _get_seated_player_local_offset()
			_player.rotation = Vector3.ZERO
		if _player.has_method("apply_seated_pose"):
			var skel: Skeleton3D = _get_player_skeleton()
			if is_driver:
				var targets: Array[Vector3] = _get_steer_wheel_hand_targets()
				_player.call("apply_seated_pose", skel, _active_seat_id, 1.0, targets[0], targets[1], true, steering)
			else:
				_player.call("apply_seated_pose", skel, _active_seat_id, 1.0, Vector3.ZERO, Vector3.ZERO, false, 0.0)

	if _smoke_rl != null:
		_smoke_rl.emitting = is_drifting
	if _smoke_rr != null:
		_smoke_rr.emitting = is_drifting

	_clamp_above_terrain()
	_update_visual_wheels(forward_speed, delta)
	_update_cameras(delta)
	_update_hud()


func _clamp_above_terrain() -> void:
	var terrain_y: float = NAN
	if _terrain == null and get_parent() != null:
		_terrain = get_parent().get_node_or_null("Terrain3D")
	if _terrain != null:
		var data: Variant = _terrain.get("data")
		if data != null and data.has_method("get_height"):
			var th: float = float(data.call("get_height", global_position))
			if not is_nan(th) and absf(th) < 10000.0:
				terrain_y = th

	if not is_nan(terrain_y) and global_position.y < terrain_y + terrain_sink_threshold:
		global_position.y = terrain_y + terrain_recover_offset
		if linear_velocity.y < 0.0:
			linear_velocity.y = 0.0


func _update_visual_wheels(forward_speed: float, delta: float) -> void:
	_wheel_spin_angle = fmod(_wheel_spin_angle - (forward_speed / maxf(0.1, wheel_radius)) * delta, TAU)
	for seat_id: StringName in SEAT_TAGS:
		var pivot: Node3D = _wheel_pivots.get(seat_id) as Node3D
		if pivot == null:
			continue
		var is_front: bool = (seat_id == &"FL" or seat_id == &"FR")
		var steer_y: float = steering if is_front else 0.0
		pivot.basis = Basis(Vector3.UP, steer_y) * Basis(Vector3.RIGHT, _wheel_spin_angle)

		var w: VehicleWheel3D = _wheel_nodes.get(seat_id) as VehicleWheel3D
		var base_y: float = float(_wheel_pivot_base_y.get(seat_id, pivot.position.y))
		var target_y: float = base_y
		if w != null and w.is_in_contact():
			var contact_local: Vector3 = to_local(w.get_contact_point())
			var hub_y: float = contact_local.y + w.wheel_radius
			target_y = clampf(hub_y, base_y - suspension_travel * 0.65, base_y + suspension_travel * 0.65)
		pivot.position.y = lerpf(pivot.position.y, target_y, minf(1.0, 22.0 * delta))


func _update_cameras(delta: float) -> void:
	_shake_time += delta
	_shift_shake_env = maxf(0.0, _shift_shake_env - delta * 4.5)
	var speed_kmh: float = linear_velocity.length() * 3.6
	var speed_norm: float = clampf(speed_kmh / maxf(1.0, max_speed_kmh), 0.0, 1.0)
	if _enter_state == EnterState.DRIVING and _camera_mode == CameraMode.FPP:
		_position_fpp_camera()
		if fpp_camera != null:
			var target_fov: float = lerpf(fpp_fov, fpp_max_speed_fov, speed_norm * speed_norm)
			fpp_camera.fov = lerpf(fpp_camera.fov, target_fov, minf(1.0, 8.0 * delta))
			var amp: float = fpp_shake_strength * (0.15 + speed_norm * 0.85) + 0.032 * _shift_shake_env
			var sx: float = sin(_shake_time * 53.0) * amp
			var sy: float = cos(_shake_time * 67.0) * amp * 0.75
			fpp_camera.position += Vector3(sx, sy, 0.0)
			fpp_camera.rotation.z = sin(_shake_time * 41.0) * amp * 0.35
		return
	if camera_pivot == null or chase_camera == null:
		return

	var target_pivot: Vector3 = global_position + Vector3(0.0, camera_target_height, 0.0)
	camera_pivot.global_position = camera_pivot.global_position.lerp(
		target_pivot,
		minf(1.0, camera_follow_speed * delta)
	)

	if _enter_state == EnterState.DRIVING and camera_auto_return:
		_idle_mouse_timer += delta
		if _idle_mouse_timer >= camera_auto_return_delay and linear_velocity.length() > 2.0:
			_cam_yaw = lerp_angle(_cam_yaw, _get_car_yaw(), minf(1.0, camera_auto_return_speed * delta))

	camera_pivot.global_rotation = Vector3(-_cam_pitch, _cam_yaw, 0.0)

	var desired_world: Vector3 = camera_pivot.to_global(Vector3(0.0, 0.0, camera_distance))
	var actual_dist: float = camera_distance
	var space_state: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space_state != null:
		var q: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(camera_pivot.global_position, desired_world, camera_collision_mask, [get_rid()])
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit: Dictionary = space_state.intersect_ray(q)
		if not hit.is_empty():
			actual_dist = clampf(camera_pivot.global_position.distance_to(hit["position"] as Vector3) - camera_collision_margin, 3.0, camera_distance)

	chase_camera.position = Vector3(0.0, 0.0, actual_dist)
	chase_camera.look_at(camera_pivot.global_position, Vector3.UP)


func _update_hud() -> void:
	if _hud_label == null:
		return
	if _enter_state == EnterState.DRIVING:
		var cam_name: String = "FPP Bonnet" if _camera_mode == CameraMode.FPP else "Roof Chase"
		var seat_text: String = String(SEAT_LABELS.get(_active_seat_id, String(_active_seat_id)))
		_hud_label.text = "[F] Exit   |   [C] Camera: %s   |   %s" % [cam_name, seat_text]
		_hud_label.visible = true
	elif _enter_state == EnterState.IDLE:
		var near_id: StringName = _find_nearest_door_id()
		if near_id != &"":
			_hud_label.text = "[F] Enter %s" % String(SEAT_LABELS.get(near_id, String(near_id)))
			_hud_label.visible = true
		else:
			_hud_label.visible = false
	else:
		_hud_label.visible = false
