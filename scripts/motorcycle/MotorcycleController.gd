class_name MotorcycleController
extends CharacterBody3D

## Complete realistic motorcycle riding controller integrated directly into the
## existing "Sports Bike" node (res://1234/sports_bike.glb).
##
## States: ON_FOOT, APPROACHING_BIKE, MOUNTING, RIDING, DISMOUNTING
## Controls:
##   W = Accelerate / Forward     S = Brake / Reverse
##   A = Turn Left                D = Turn Right
##   SPACE = Strong Brake         F = Mount / Dismount

signal state_changed(new_state: int)

enum State {
	ON_FOOT,
	APPROACHING_BIKE,
	MOUNTING,
	RIDING,
	DISMOUNTING,
}

const PartRigScript := preload("res://scripts/motorcycle/MotorcyclePartRig.gd")
const InteractionScript := preload("res://scripts/motorcycle/MotorcycleInteraction.gd")
const AnimationScript := preload("res://scripts/motorcycle/MotorcycleAnimation.gd")
const CameraScript := preload("res://scripts/motorcycle/MotorcycleCamera.gd")
const VehicleAudioGearboxScript: GDScript = preload("res://car/vehicle_audio_gearbox.gd")

@export_group("Performance & Handling")
@export var max_speed_kmh: float = 140.0
@export var reverse_max_kmh: float = 18.0
@export var acceleration: float = 17.5
@export var brake_deceleration: float = 28.0
@export var strong_brake_deceleration: float = 44.0
@export var coast_deceleration: float = 4.2
@export var max_steer_deg: float = 28.0
@export var high_speed_steer_scale: float = 0.22
@export var steer_response: float = 7.5
@export var steer_return_speed: float = 9.0
@export var max_lean_deg: float = 34.0
@export var lean_response: float = 7.2
@export var yaw_grip_multiplier: float = 1.15

@export_group("Terrain & Suspension")
@export var gravity: float = 26.0
@export var suspension_ray_length: float = 2.6
@export var suspension_rest_height: float = 0.0
@export var suspension_stiffness: float = 65.0
@export var suspension_damping: float = 12.5
@export var max_suspension_travel: float = 0.14
@export var pitch_align_speed: float = 8.5
@export var max_pitch_deg: float = 38.0
@export var max_brake_dive_deg: float = 5.5
@export var terrain_mask: int = 1

@export_group("Interaction")
@export var interaction_radius: float = 3.4
@export var dismount_side_offset: float = 1.15

var current_state: State = State.ON_FOOT

var _rig: PartRigScript.RigResult = null
var _interaction: InteractionScript = null
var _animation: AnimationScript = null
var _camera: CameraScript = null
var _gearbox: Node = null
var _front_ray: RayCast3D = null
var _rear_ray: RayCast3D = null
var _terrain: Node = null

var _player: CharacterBody3D = null
var _player_camera: Camera3D = null
var _player_collision: CollisionShape3D = null

var _forward_speed: float = 0.0
var _steer_ratio: float = 0.0 # -1 = right (-X), +1 = left (+X)
var _steer_angle_rad: float = 0.0
var _lean_angle_rad: float = 0.0
var _front_wheel_angle: float = 0.0
var _rear_wheel_angle: float = 0.0
var _ground_pitch_rad: float = 0.0
var _brake_dive_rad: float = 0.0
var _heave: float = 0.0
var _heave_vel: float = 0.0
var _prev_vel_y: float = 0.0

var _approach_timer: float = 0.0
var _approach_start_pos: Vector3 = Vector3.ZERO
var _approach_start_yaw: float = 0.0
var _mount_stand_world: Vector3 = Vector3.ZERO
var _mount_is_left: bool = true
var _dismount_target_world: Vector3 = Vector3.ZERO
var _dismount_is_left: bool = true
var _pending_dismount: bool = false


func _ready() -> void:
	floor_stop_on_slope = true
	floor_max_angle = deg_to_rad(50.0)
	floor_snap_length = 0.65
	safe_margin = 0.06
	collision_layer = 2
	collision_mask = terrain_mask

	_terrain = get_parent().get_node_or_null("Terrain3D") if get_parent() != null else null

	# Locate the existing BikeModel (res://1234/sports_bike.glb) inside "Sports Bike".
	var bike_model := get_node_or_null("BikeModel") as Node3D
	if bike_model == null:
		for ch in get_children():
			if ch is Node3D and ch.name.begins_with("Sketchfab"):
				bike_model = ch as Node3D
				break

	if bike_model != null:
		_rig = PartRigScript.build_rig(self, bike_model)
	else:
		push_error("[Sports Bike] BikeModel child not found! Expected res://1234/sports_bike.glb inside 'Sports Bike'.")

	_setup_collision_shape()
	_setup_raycasts()
	_setup_subsystems()
	_set_state(State.ON_FOOT)


func _setup_collision_shape() -> void:
	var col := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if col == null:
		col = CollisionShape3D.new()
		col.name = "CollisionShape3D"
		add_child(col)
	if col.shape == null:
		var box := BoxShape3D.new()
		box.size = Vector3(0.82, 1.42, 2.72)
		col.shape = box
	# Bottom sits right at y=0.05 so tires handle visual ground contact cleanly via raycasts.
	col.position = Vector3(0.0, 0.76, -0.02)


func _setup_raycasts() -> void:
	_front_ray = get_node_or_null("FrontRayCast") as RayCast3D
	if _front_ray == null:
		_front_ray = RayCast3D.new()
		_front_ray.name = "FrontRayCast"
		add_child(_front_ray)
	_front_ray.position = Vector3(0.0, 1.1, PartRigScript.FRONT_WHEEL_POS.z)
	_front_ray.target_position = Vector3(0.0, -suspension_ray_length, 0.0)
	_front_ray.collision_mask = terrain_mask
	_front_ray.collide_with_areas = false
	_front_ray.collide_with_bodies = true
	_front_ray.add_exception(self)

	_rear_ray = get_node_or_null("RearRayCast") as RayCast3D
	if _rear_ray == null:
		_rear_ray = RayCast3D.new()
		_rear_ray.name = "RearRayCast"
		add_child(_rear_ray)
	_rear_ray.position = Vector3(0.0, 1.1, PartRigScript.REAR_WHEEL_POS.z)
	_rear_ray.target_position = Vector3(0.0, -suspension_ray_length, 0.0)
	_rear_ray.collision_mask = terrain_mask
	_rear_ray.collide_with_areas = false
	_rear_ray.collide_with_bodies = true
	_rear_ray.add_exception(self)


func _setup_subsystems() -> void:
	_interaction = get_node_or_null("MotorcycleInteraction") as InteractionScript
	if _interaction == null:
		_interaction = InteractionScript.new()
		_interaction.name = "MotorcycleInteraction"
		add_child(_interaction)
	_interaction.interaction_radius = interaction_radius
	_interaction.setup(self)
	if not _interaction.player_entered_range.is_connected(_on_player_entered):
		_interaction.player_entered_range.connect(_on_player_entered)
	if not _interaction.player_exited_range.is_connected(_on_player_exited):
		_interaction.player_exited_range.connect(_on_player_exited)
	if not _interaction.mount_requested.is_connected(request_mount):
		_interaction.mount_requested.connect(request_mount)
	if not _interaction.dismount_requested.is_connected(request_dismount):
		_interaction.dismount_requested.connect(request_dismount)

	_animation = get_node_or_null("MotorcycleAnimation") as AnimationScript
	if _animation == null:
		_animation = AnimationScript.new()
		_animation.name = "MotorcycleAnimation"
		add_child(_animation)
	_animation.setup(self)

	_camera = get_node_or_null("MotorcycleCamera") as CameraScript
	if _camera == null:
		_camera = CameraScript.new()
		_camera.name = "MotorcycleCamera"
		add_child(_camera)
	_camera.setup(self)

	# Dedicated 6-speed high-revving motorcycle engine audio & gearbox.
	var bike_ratios: Array[float] = [0.76, 0.92, 1.02, 1.06, 1.02, 0.96]
	var bike_upshifts: Array[float] = [28.0, 52.0, 78.0, 102.0, 124.0, max_speed_kmh]
	var bike_holds: Array[float] = [0.35, 0.42, 0.48, 0.55, 0.65, 99.0]
	_gearbox = VehicleAudioGearboxScript.attach_to(
		self,
		VehicleAudioGearboxScript.AudioProfile.SUPER_BIKE,
		max_speed_kmh,
		max_speed_kmh * 1.08,
		reverse_max_kmh,
		bike_ratios,
		0.32,
		-8.0,
		"res://Ca SOUND/mixkit-car-ignition-1535.wav",
		2.95,
		"res://Ca SOUND/gear_shift_khachak.wav",
		bike_upshifts,
		0.45,
		bike_holds,
		0.0
	)
	if _gearbox != null:
		_gearbox.call("configure_tuning", 1350.0, 14000.0, 1.38, 1.32, 0.80, 0.30, &"Vehicles", 68.0)
	if _interaction != null:
		_interaction.set_use_external_hud(true)


func _on_player_entered(player: CharacterBody3D) -> void:
	if current_state == State.ON_FOOT:
		_player = player
		_set_state(State.APPROACHING_BIKE)


func _on_player_exited() -> void:
	if current_state == State.APPROACHING_BIKE:
		_set_state(State.ON_FOOT)


func _set_state(next: State) -> void:
	current_state = next
	if _interaction != null:
		var riding := (next == State.RIDING)
		var busy := (next == State.MOUNTING or next == State.DISMOUNTING)
		_interaction.set_riding_state(riding, busy)
	state_changed.emit(next)


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		if current_state == State.RIDING:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
			get_viewport().set_input_as_handled()
			return

	if _interaction != null and _interaction.handle_input(event):
		get_viewport().set_input_as_handled()
		return

	if current_state == State.RIDING and _camera != null:
		_camera.handle_input(event)


func request_mount() -> void:
	if current_state != State.ON_FOOT and current_state != State.APPROACHING_BIKE:
		return
	if _player == null and _interaction != null:
		_player = _interaction.get_player_in_range()
	if _player == null or _rig == null:
		return

	_pending_dismount = false
	_player_camera = _resolve_player_camera(_player)
	_player_collision = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if _player_collision != null:
		_player_collision.disabled = true
	if _player.has_method("set_vehicle_lock"):
		_player.call("set_vehicle_lock", true)
	_player.set_physics_process(false)
	_player.set_process_unhandled_input(false)
	_camera.exclude_body(_player)
	_front_ray.add_exception(_player)
	_rear_ray.add_exception(_player)

	# Choose mount side nearest to the player (default left = +X).
	var left_pos: Vector3 = _rig.mount_stand_left.global_position
	var right_pos: Vector3 = _rig.mount_stand_right.global_position
	_mount_is_left = _player.global_position.distance_squared_to(left_pos) <= _player.global_position.distance_squared_to(right_pos)
	_mount_stand_world = _snap_to_ground(left_pos if _mount_is_left else right_pos)

	_approach_start_pos = _player.global_position
	_approach_start_yaw = _player.global_rotation.y
	_approach_timer = 0.0

	_animation.bind_player(_player)
	_camera.activate(_player_camera)
	if _gearbox != null:
		_gearbox.call("set_occupied", true)
	_set_state(State.MOUNTING)
	_animation.start_mount_clip()


func request_dismount() -> void:
	if current_state != State.RIDING:
		return
	if absf(_forward_speed) > 4.5:
		# Gracefully brake before hopping off at high speed.
		_pending_dismount = true
		return
	_begin_dismount()


func _begin_dismount() -> void:
	_pending_dismount = false
	_forward_speed = 0.0
	_steer_ratio = 0.0
	_steer_angle_rad = 0.0
	_lean_angle_rad = 0.0
	_apply_visual_pivots(0.0)

	var exit_info := _find_safe_dismount_position()
	_dismount_target_world = exit_info["pos"]
	_dismount_is_left = bool(exit_info["is_left"])

	_set_state(State.DISMOUNTING)
	if _animation != null:
		_animation.start_dismount_clip()


func _finish_dismount() -> void:
	if _player != null:
		_player.global_position = _dismount_target_world
		var face_dir: Vector3 = global_transform.basis.z
		face_dir.y = 0.0
		if face_dir.length_squared() > 0.001:
			_player.global_transform.basis = Basis.looking_at(face_dir.normalized(), Vector3.UP).scaled(_player.scale)
		if _player_collision != null:
			_player_collision.disabled = false
		if _player.has_method("set_vehicle_lock"):
			_player.call("set_vehicle_lock", false)
		_player.set_physics_process(true)
		_player.set_process_unhandled_input(true)
		_player.visible = true

	if _camera != null:
		_camera.deactivate()
	if _gearbox != null:
		_gearbox.call("set_occupied", false)

	_set_state(State.ON_FOOT)
	# Re-evaluate if player is still inside the Area3D interaction radius.
	if _interaction != null and _interaction.get_player_in_range() != null:
		_set_state(State.APPROACHING_BIKE)


func _physics_process(delta: float) -> void:
	match current_state:
		State.ON_FOOT, State.APPROACHING_BIKE:
			_forward_speed = move_toward(_forward_speed, 0.0, coast_deceleration * 2.0 * delta)
			_steer_ratio = move_toward(_steer_ratio, 0.0, steer_return_speed * delta)
			_lean_angle_rad = move_toward(_lean_angle_rad, 0.0, lean_response * delta)
			_update_physics_and_terrain(delta, false)
			_apply_visual_pivots(delta)
		State.MOUNTING:
			_update_physics_and_terrain(delta, false)
			_apply_visual_pivots(delta)
			if _gearbox != null:
				_gearbox.call("update_transmission", 0.0, 0.0, false, delta)
			if _animation != null and _rig != null:
				_animation.apply_mount_or_dismount_pose(
					_rig.seat_marker,
					_rig.left_grip_marker,
					_rig.right_grip_marker,
					_mount_stand_world,
					_mount_is_left,
					_steer_ratio
				)
				if not _animation.is_clip_playing():
					_animation.start_ride_idle()
					_set_state(State.RIDING)
			if _camera != null:
				_camera.update_camera(0.0, _lean_angle_rad, delta)
		State.RIDING:
			var is_braking := _update_riding_controls(delta)
			_update_physics_and_terrain(delta, is_braking)
			_apply_visual_pivots(delta)
			if _animation != null and _rig != null:
				_animation.apply_riding_pose(
					_rig.seat_marker,
					_rig.left_grip_marker,
					_rig.right_grip_marker,
					_lean_angle_rad / maxf(0.01, deg_to_rad(max_lean_deg)),
					_steer_ratio,
					_forward_speed,
					is_braking
				)
			if _interaction != null:
				_interaction.update_speed(_forward_speed * 3.6)
			if _camera != null:
				_camera.update_camera(_forward_speed, _lean_angle_rad, delta)
			if _pending_dismount and absf(_forward_speed) <= 4.5:
				_begin_dismount()
		State.DISMOUNTING:
			_update_physics_and_terrain(delta, true)
			_apply_visual_pivots(delta)
			if _gearbox != null:
				_gearbox.call("update_transmission", 0.0, 0.0, false, delta)
			if _animation != null and _rig != null:
				_animation.apply_mount_or_dismount_pose(
					_rig.seat_marker,
					_rig.left_grip_marker,
					_rig.right_grip_marker,
					_dismount_target_world,
					_dismount_is_left,
					0.0
				)
				if not _animation.is_clip_playing():
					_finish_dismount()
			if _camera != null:
				_camera.update_camera(0.0, 0.0, delta)


func _update_riding_controls(delta: float) -> bool:
	var throttle: float = _read_throttle_input()
	var steer_input: float = _read_steer_input() # +1 = left (A), -1 = right (D)
	var strong_brake: bool = _read_strong_brake_input()

	if _pending_dismount:
		throttle = 0.0
		steer_input = 0.0
		strong_brake = true

	var max_fwd_mps: float = max_speed_kmh / 3.6
	var max_rev_mps: float = reverse_max_kmh / 3.6
	var is_braking := false

	var gear_mult: float = 1.0
	if _gearbox != null:
		var audio_throttle: float = 0.0 if strong_brake else throttle
		gear_mult = float(_gearbox.call("update_transmission", _forward_speed, audio_throttle, false, delta))

	if strong_brake:
		is_braking = absf(_forward_speed) > 0.4
		_forward_speed = move_toward(_forward_speed, 0.0, strong_brake_deceleration * delta)
	elif throttle > 0.01:
		if _forward_speed < -0.2:
			is_braking = true
			_forward_speed = move_toward(_forward_speed, 0.0, brake_deceleration * delta)
		else:
			var speed_ratio: float = clampf(_forward_speed / maxf(0.1, max_fwd_mps), 0.0, 1.0)
			var torque_curve: float = lerpf(1.25, 0.52, speed_ratio)
			_forward_speed = move_toward(_forward_speed, max_fwd_mps, acceleration * torque_curve * gear_mult * throttle * delta)
	elif throttle < -0.01:
		if _forward_speed > 0.35:
			is_braking = true
			_forward_speed = move_toward(_forward_speed, 0.0, brake_deceleration * delta)
		else:
			_forward_speed = move_toward(_forward_speed, -max_rev_mps, acceleration * 0.45 * absf(throttle) * delta)
	else:
		_forward_speed = move_toward(_forward_speed, 0.0, coast_deceleration * delta)

	# Smooth steering interpolation (speed-sensitive so high speed stays rock steady).
	var speed_norm: float = clampf(absf(_forward_speed) / maxf(0.1, max_fwd_mps), 0.0, 1.0)
	var rate: float = steer_response if absf(steer_input) > 0.05 else steer_return_speed
	_steer_ratio = move_toward(_steer_ratio, steer_input, rate * delta)

	var effective_max_steer: float = deg_to_rad(max_steer_deg) * lerpf(1.0, high_speed_steer_scale, speed_norm)
	_steer_angle_rad = _steer_ratio * effective_max_steer

	# Bicycle kinematic yaw rate scaled for crisp arcade-realistic handling.
	if absf(_forward_speed) > 0.15:
		var yaw_rate: float = (_forward_speed * tan(_steer_angle_rad) / PartRigScript.WHEELBASE) * yaw_grip_multiplier
		yaw_rate = clampf(yaw_rate, -2.2, 2.2)
		rotate_y(yaw_rate * delta)

	# Realistic motorcycle lean into the turn:
	# Moving forward (+Z): turning LEFT (+steer_ratio) tilts top of bike toward +X => negative Z rotation!
	var turn_factor: float = clampf(absf(_forward_speed) / 5.5, 0.0, 1.0)
	var forward_sign: float = 1.0 if _forward_speed >= 0.0 else -1.0
	var target_lean: float = -_steer_ratio * turn_factor * forward_sign * deg_to_rad(max_lean_deg) * lerpf(0.65, 1.0, speed_norm)
	_lean_angle_rad = lerpf(_lean_angle_rad, target_lean, 1.0 - exp(-lean_response * delta))

	# Subtle braking nose dive.
	var target_dive: float = deg_to_rad(max_brake_dive_deg) if is_braking else 0.0
	_brake_dive_rad = lerpf(_brake_dive_rad, target_dive, 1.0 - exp(-9.0 * delta))

	return is_braking


func _update_physics_and_terrain(delta: float, is_braking: bool) -> void:
	# Forward direction of "Sports Bike" is local +Z.
	var fwd: Vector3 = global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.0001:
		fwd = Vector3.BACK
	fwd = fwd.normalized()

	velocity.x = fwd.x * _forward_speed
	velocity.z = fwd.z * _forward_speed

	if not is_on_floor():
		velocity.y = maxf(velocity.y - gravity * delta, -32.0)
	else:
		velocity.y = 0.0

	move_and_slide()

	# Raycast ground detection for front and rear wheels.
	var f_hit: bool = _front_ray != null and _front_ray.is_colliding()
	var r_hit: bool = _rear_ray != null and _rear_ray.is_colliding()
	var f_y: float = _front_ray.get_collision_point().y if f_hit else global_position.y
	var r_y: float = _rear_ray.get_collision_point().y if r_hit else global_position.y

	# Smoothly align chassis pitch to slope between front and rear tire contact points.
	# Right-hand rule around +X: negative X rotation lifts +Z (front wheel uphill).
	var target_pitch: float = 0.0
	if f_hit and r_hit:
		target_pitch = -atan2(f_y - r_y, PartRigScript.WHEELBASE)
		target_pitch = clampf(target_pitch, deg_to_rad(-max_pitch_deg), deg_to_rad(max_pitch_deg))
	_ground_pitch_rad = lerpf(_ground_pitch_rad, target_pitch, 1.0 - exp(-pitch_align_speed * delta))

	# Vertical spring-damper suspension response (bumps, landings, brake dive).
	var vert_accel: float = (velocity.y - _prev_vel_y) / maxf(0.001, delta)
	_prev_vel_y = velocity.y
	var target_heave: float = clampf(-vert_accel * 0.0012 + (-0.035 if is_braking else 0.0), -max_suspension_travel, max_suspension_travel)
	_heave_vel += ((-suspension_stiffness * (_heave - target_heave)) - (suspension_damping * _heave_vel)) * delta
	_heave = clampf(_heave + _heave_vel * delta, -max_suspension_travel, max_suspension_travel)

	# Keep tires planted tightly on road/terrain (no floating or sinking).
	if f_hit and r_hit:
		var avg_ground_y: float = (f_y + r_y) * 0.5 + suspension_rest_height
		if absf(global_position.y - avg_ground_y) < 0.85:
			global_position.y = lerpf(global_position.y, avg_ground_y, 1.0 - exp(-18.0 * delta))

	# Safety clamp if ever falling below Terrain3D heightfield.
	if _terrain != null:
		var t_data = _terrain.get("data")
		if t_data != null and t_data.has_method("get_height"):
			var th: float = float(t_data.get_height(global_position))
			if not is_nan(th) and absf(th) < 10000.0 and global_position.y < th - 0.15:
				global_position.y = th + 0.02
				if velocity.y < 0.0:
					velocity.y = 0.0

	# Independent wheel rolling driven by actual forward speed (+X rotates top forward toward +Z).
	var step_f: float = (_forward_speed / PartRigScript.FRONT_WHEEL_RADIUS) * delta
	var step_r: float = (_forward_speed / PartRigScript.REAR_WHEEL_RADIUS) * delta
	_front_wheel_angle = fmod(_front_wheel_angle + step_f, TAU)
	_rear_wheel_angle = fmod(_rear_wheel_angle + step_r, TAU)


func _apply_visual_pivots(_delta: float) -> void:
	if _rig == null:
		return
	if _rig.chassis_pivot != null:
		_rig.chassis_pivot.position.y = _heave
		_rig.chassis_pivot.rotation = Vector3(_ground_pitch_rad + _brake_dive_rad, 0.0, _lean_angle_rad)

	# Rotate ONLY the front fork/handlebar assembly around its real tilted steering stem axis (+Y local).
	if _rig.steering_pivot != null:
		_rig.steering_pivot.basis = Basis(Vector3.RIGHT, -_rig.rake_angle_rad) * Basis(Vector3.UP, _steer_angle_rad)

	# Front wheel rolls independently inside FrontSteeringPivot (compensating rake basis).
	if _rig.front_wheel_pivot != null:
		_rig.front_wheel_pivot.basis = Basis(Vector3.RIGHT, _rig.rake_angle_rad + _front_wheel_angle)

	# Rear wheel rolls independently around local +X inside BikeChassisPivot.
	if _rig.rear_wheel_pivot != null:
		_rig.rear_wheel_pivot.basis = Basis(Vector3.RIGHT, _rear_wheel_angle)


func _find_safe_dismount_position() -> Dictionary:
	var candidates := [
		{"offset": Vector3(dismount_side_offset, 0.0, -0.25), "is_left": true},
		{"offset": Vector3(-dismount_side_offset, 0.0, -0.25), "is_left": false},
		{"offset": Vector3(0.0, 0.0, -2.05), "is_left": true},
	]
	var space := get_world_3d().direct_space_state
	var origin: Vector3 = global_position + Vector3(0.0, 1.0, 0.0)
	var exclude: Array[RID] = [get_rid()]
	if _player != null:
		exclude.append(_player.get_rid())

	for c in candidates:
		var world_cand: Vector3 = to_global(c["offset"] as Vector3)
		var q := PhysicsRayQueryParameters3D.create(origin, world_cand + Vector3(0.0, 1.0, 0.0), terrain_mask, exclude)
		q.collide_with_areas = false
		q.collide_with_bodies = true
		if space == null or space.intersect_ray(q).is_empty():
			return {"pos": _snap_to_ground(world_cand), "is_left": bool(c["is_left"])}

	return {"pos": _snap_to_ground(to_global(Vector3(dismount_side_offset, 0.0, -0.25))), "is_left": true}


func _snap_to_ground(pos: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	if space != null:
		var exclude: Array[RID] = [get_rid()]
		if _player != null:
			exclude.append(_player.get_rid())
		var q := PhysicsRayQueryParameters3D.create(pos + Vector3(0.0, 2.5, 0.0), pos + Vector3(0.0, -4.0, 0.0), terrain_mask, exclude)
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			var hp: Vector3 = hit["position"]
			return Vector3(pos.x, hp.y + 0.04, pos.z)
	if _terrain != null:
		var t_data = _terrain.get("data")
		if t_data != null and t_data.has_method("get_height"):
			var th: float = float(t_data.get_height(pos))
			if not is_nan(th) and absf(th) < 10000.0:
				return Vector3(pos.x, th + 0.04, pos.z)
	return pos


func _resolve_player_camera(player: CharacterBody3D) -> Camera3D:
	var cam := player.get_node_or_null("%Camera3D") as Camera3D
	if cam == null:
		cam = player.get_node_or_null("CameraPivot/SpringArm3D/Camera3D") as Camera3D
	if cam == null:
		cam = get_viewport().get_camera_3d()
	return cam


func _read_throttle_input() -> float:
	if InputMap.has_action("accelerate") and InputMap.has_action("brake_reverse"):
		var axis: float = Input.get_axis("brake_reverse", "accelerate")
		if absf(axis) > 0.01:
			return axis
	var t: float = 0.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		t += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		t -= 1.0
	return t


func _read_steer_input() -> float:
	if InputMap.has_action("steer_left") and InputMap.has_action("steer_right"):
		var axis: float = Input.get_axis("steer_right", "steer_left")
		if absf(axis) > 0.01:
			return axis
	var s: float = 0.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		s += 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		s -= 1.0
	return s


func _read_strong_brake_input() -> bool:
	if InputMap.has_action("handbrake") and Input.is_action_pressed("handbrake"):
		return true
	return Input.is_key_pressed(KEY_SPACE)


func get_rig() -> PartRigScript.RigResult:
	return _rig


func get_interaction() -> InteractionScript:
	return _interaction


func get_bike_camera() -> CameraScript:
	return _camera


func get_gearbox() -> Node:
	return _gearbox


func get_forward_speed_mps() -> float:
	return _forward_speed


func get_steer_angle_rad() -> float:
	return _steer_angle_rad


func get_lean_angle_rad() -> float:
	return _lean_angle_rad


func get_front_wheel_angle() -> float:
	return _front_wheel_angle


func get_rear_wheel_angle() -> float:
	return _rear_wheel_angle
