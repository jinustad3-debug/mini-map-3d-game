class_name NPCCivilian
extends CharacterBody3D

## Complete open-world civilian NPC state machine (strict typed GDScript).
##
## States:
##   PATROL -> casually roams around spawn point (NavigationAgent3D with direct fallback)
##   GREET  -> rotates toward nearby player, waves once, plays Hindi voice + Label3D subtitle
##   FLEE   -> interrupts greeting on damage, flashes red, screams, sprints away for flee_duration
##   DEAD   -> collapses & disables collision when health reaches 0
##
## How to damage this NPC from the player's gun / raycast / projectile script:
##   # Raycast example:
##   if hit_collider != null and hit_collider.has_method("take_damage"):
##       hit_collider.take_damage(damage, hit_pos, self)
##
##   # Compatible with res://scripts/bullet_projectile.gd as well:
##   #   collider.call("take_damage", damage, hit_pos, hit_normal)
##   # (attacker accepts either a Node like self OR a Vector3 hit_normal safely.)

const NPCMarkerHUDScript: GDScript = preload("res://npc/npc_marker_hud.gd")

enum NPCState { PATROL, GREET, FLEE, DEAD }

@export_group("Stats & Health")
@export var max_health: float = 100.0
@export var gravity: float = 24.0
@export var terrain_ray_mask: int = 1

@export_group("Patrol")
@export var patrol_radius: float = 12.0
@export var patrol_speed: float = 2.0
@export var idle_pause_min: float = 1.5
@export var idle_pause_max: float = 4.0
@export var waypoint_reach_distance: float = 0.85
@export var turn_speed: float = 7.5
@export var model_faces_positive_z: bool = true

@export_group("Greeting")
@export var greet_cooldown: float = 8.0
@export var greet_duration: float = 2.4
@export var greeting_text: String = "हेलो भाई, क्या हाल है?"
@export var show_subtitle: bool = true
@export var greeting_audio: AudioStream = null

@export_group("Flee & Panic")
@export var flee_speed: float = 6.5
@export var flee_duration: float = 10.0
@export var scream_audio: AudioStream = null
@export var hit_flash_duration: float = 0.16

@export_group("Location Marker")
@export var show_marker: bool = true
@export var arrow_color: Color = Color(1.0, 0.78, 0.14, 1.0)
@export var show_distance_meters: bool = true
@export var max_marker_distance: float = -1.0 # -1.0 = unlimited
@export var marker_height: float = 2.85

@onready var model: Node3D = get_node_or_null("Model") as Node3D
@onready var detection_area: Area3D = get_node_or_null("DetectionArea") as Area3D
@onready var voice_player: AudioStreamPlayer3D = get_node_or_null("VoicePlayer") as AudioStreamPlayer3D
@onready var scream_player: AudioStreamPlayer3D = get_node_or_null("ScreamPlayer") as AudioStreamPlayer3D
@onready var nav_agent: NavigationAgent3D = get_node_or_null("NavigationAgent3D") as NavigationAgent3D
@onready var subtitle_label: Label3D = get_node_or_null("SubtitleLabel") as Label3D
@onready var body_collision: CollisionShape3D = get_node_or_null("CollisionShape3D") as CollisionShape3D

var _state: NPCState = NPCState.PATROL
var _health: float = 100.0
var _spawn_origin: Vector3 = Vector3.ZERO
var _patrol_target: Vector3 = Vector3.ZERO
var _has_patrol_target: bool = false
var _idle_timer: float = 0.0
var _greet_timer: float = 0.0
var _greet_cooldown_timer: float = 0.0
var _flee_timer: float = 0.0
var _hit_flash_timer: float = 0.0
var _threat_origin: Vector3 = Vector3.ZERO
var _target_player: Node3D = null
var _player_in_area: bool = false
var _nav_ready: bool = false

var _anim_player: AnimationPlayer = null
var _anim_names: Dictionary = {} # logical key ("idle","walk","wave","run") -> actual clip name
var _current_anim: String = ""
var _mesh_instances: Array[MeshInstance3D] = []
var _flash_material: StandardMaterial3D = null
var _terrain: Node = null
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _marker_3d: Node3D = null
var _marker_mat: StandardMaterial3D = null
var _marker_hud: CanvasLayer = null
var _marker_bob_time: float = 0.0


func _ready() -> void:
	_rng.randomize()
	_health = max_health
	_spawn_origin = global_position
	floor_stop_on_slope = true
	floor_max_angle = deg_to_rad(50.0)
	floor_snap_length = 0.45

	if get_parent() != null:
		_terrain = get_parent().get_node_or_null("Terrain3D")

	_setup_animations()
	_setup_hit_flash()
	_setup_audio_players()
	_setup_detection_area()
	_setup_subtitle()
	_setup_navigation()
	_setup_location_markers()
	_pick_new_patrol_point()


func _setup_animations() -> void:
	if model != null:
		_anim_player = _find_animation_player(model)
	if _anim_player == null:
		_anim_player = _find_animation_player(self)
	if _anim_player == null:
		push_warning("[NPCCivilian] '%s' has no AnimationPlayer; falling back to static mesh movement." % name)
		return

	var list: PackedStringArray = _anim_player.get_animation_list()
	for logical_key: String in ["idle", "walk", "wave", "run"]:
		var matched: String = ""
		for raw_name: String in list:
			var short_name: String = raw_name.get_slice("/", raw_name.get_slice_count("/") - 1)
			if short_name.to_lower() == logical_key:
				matched = raw_name
				break
		if matched == "":
			for raw_name: String in list:
				if raw_name.to_lower().contains(logical_key):
					matched = raw_name
					break
		if matched != "":
			_anim_names[logical_key] = matched
			var anim_res: Animation = _anim_player.get_animation(matched)
			if anim_res != null:
				if logical_key == "wave":
					anim_res.loop_mode = Animation.LOOP_NONE
				else:
					anim_res.loop_mode = Animation.LOOP_LINEAR

	_play_anim("idle", 0.0)


func _find_animation_player(root_node: Node) -> AnimationPlayer:
	if root_node is AnimationPlayer:
		return root_node as AnimationPlayer
	for child: Node in root_node.get_children():
		var found: AnimationPlayer = _find_animation_player(child)
		if found != null:
			return found
	return null


func _setup_hit_flash() -> void:
	_mesh_instances.clear()
	_collect_meshes(self)
	_flash_material = StandardMaterial3D.new()
	_flash_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_flash_material.albedo_color = Color(1.0, 0.22, 0.18, 0.95)


func _collect_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		_mesh_instances.append(node as MeshInstance3D)
	for child: Node in node.get_children():
		_collect_meshes(child)


func _setup_audio_players() -> void:
	if voice_player != null:
		if greeting_audio != null:
			voice_player.stream = greeting_audio
		if voice_player.bus == &"" or AudioServer.get_bus_index(voice_player.bus) < 0:
			voice_player.bus = &"Master"
	if scream_player != null:
		if scream_audio != null:
			scream_player.stream = scream_audio
		if scream_player.bus == &"" or AudioServer.get_bus_index(scream_player.bus) < 0:
			scream_player.bus = &"Master"


func _setup_detection_area() -> void:
	if detection_area == null:
		return
	detection_area.monitoring = true
	detection_area.monitorable = false
	var cb_enter: Callable = Callable(self, "_on_detection_body_entered")
	var cb_exit: Callable = Callable(self, "_on_detection_body_exited")
	if not detection_area.body_entered.is_connected(cb_enter):
		detection_area.body_entered.connect(cb_enter)
	if not detection_area.body_exited.is_connected(cb_exit):
		detection_area.body_exited.connect(cb_exit)


func _setup_subtitle() -> void:
	if subtitle_label != null:
		subtitle_label.text = greeting_text
		subtitle_label.visible = false
		subtitle_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED


func _setup_navigation() -> void:
	if nav_agent == null:
		_nav_ready = false
		return
	nav_agent.path_desired_distance = waypoint_reach_distance
	nav_agent.target_desired_distance = waypoint_reach_distance
	call_deferred("_check_navigation_map")


func _setup_location_markers() -> void:
	# 1. Always-visible 3D floating downward arrow (no depth test, no distance culling)
	var existing_anchor: Node = get_node_or_null("MarkerAnchor")
	if existing_anchor is Node3D:
		_marker_3d = existing_anchor as Node3D
		_marker_3d.position = Vector3(0.0, marker_height, 0.0)
	else:
		_marker_3d = Node3D.new()
		_marker_3d.name = "MarkerAnchor"
		_marker_3d.position = Vector3(0.0, marker_height, 0.0)
		add_child(_marker_3d)

	_marker_mat = StandardMaterial3D.new()
	_marker_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_marker_mat.albedo_color = arrow_color
	_marker_mat.no_depth_test = true
	_marker_mat.render_priority = 10
	_marker_mat.disable_receive_shadows = true

	var head_mesh: CylinderMesh = CylinderMesh.new()
	head_mesh.top_radius = 0.24
	head_mesh.bottom_radius = 0.0
	head_mesh.height = 0.42
	head_mesh.radial_segments = 4
	head_mesh.material = _marker_mat
	var head_mi: MeshInstance3D = MeshInstance3D.new()
	head_mi.name = "ArrowHead"
	head_mi.mesh = head_mesh
	head_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	head_mi.visibility_range_end = 0.0
	head_mi.position = Vector3(0.0, 0.21, 0.0)
	_marker_3d.add_child(head_mi)

	var shaft_mesh: BoxMesh = BoxMesh.new()
	shaft_mesh.size = Vector3(0.14, 0.34, 0.14)
	shaft_mesh.material = _marker_mat
	var shaft_mi: MeshInstance3D = MeshInstance3D.new()
	shaft_mi.name = "ArrowShaft"
	shaft_mi.mesh = shaft_mesh
	shaft_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shaft_mi.visibility_range_end = 0.0
	shaft_mi.position = Vector3(0.0, 0.56, 0.0)
	_marker_3d.add_child(shaft_mi)
	_marker_3d.visible = show_marker

	# 2. Screen-edge HUD arrow + distance in meters (projects through active Camera3D)
	_marker_hud = NPCMarkerHUDScript.new() as CanvasLayer
	_marker_hud.name = "NPCMarkerHUD"
	_marker_hud.set("show_marker", show_marker)
	_marker_hud.set("arrow_color", arrow_color)
	_marker_hud.set("show_distance_meters", show_distance_meters)
	_marker_hud.set("max_marker_distance", max_marker_distance)
	_marker_hud.set("marker_height_offset", marker_height + 0.35)
	_marker_hud.call("setup", self)
	add_child(_marker_hud)


func _update_location_markers(delta: float) -> void:
	if _marker_3d == null:
		return
	var active: bool = show_marker and (_state != NPCState.DEAD)
	var active_col: Color = arrow_color
	if _state == NPCState.FLEE:
		active_col = Color(1.0, 0.20, 0.18, 1.0)
	elif _state == NPCState.GREET:
		active_col = Color(0.22, 0.96, 0.45, 1.0)

	if _marker_mat != null:
		_marker_mat.albedo_color = active_col
	if _marker_hud != null:
		_marker_hud.set("show_marker", active)
		_marker_hud.set("show_distance_meters", show_distance_meters)
		_marker_hud.set("max_marker_distance", max_marker_distance)
		_marker_hud.call("set_marker_color", active_col)

	var cam: Camera3D = get_viewport().get_camera_3d()
	if not active or cam == null:
		_marker_3d.visible = false
		return

	var dist_m: float = cam.global_position.distance_to(global_position)
	if max_marker_distance >= 0.0 and dist_m > max_marker_distance:
		_marker_3d.visible = false
		return

	_marker_3d.visible = true
	_marker_bob_time += delta
	var bob_y: float = sin(_marker_bob_time * 3.2) * 0.14
	var dist_scale: float = clampf(dist_m / 16.0, 1.0, 18.0)
	_marker_3d.position = Vector3(0.0, marker_height + bob_y * minf(dist_scale, 3.0), 0.0)
	_marker_3d.scale = Vector3.ONE * dist_scale
	_marker_3d.rotation.y = fmod(_marker_3d.rotation.y + delta * 1.4, TAU)


func _check_navigation_map() -> void:
	if nav_agent == null or not is_inside_tree():
		_nav_ready = false
		return
	var map_rid: RID = nav_agent.get_navigation_map()
	_nav_ready = map_rid.is_valid() and NavigationServer3D.map_get_regions(map_rid).size() > 0


func _is_player_node(body: Node) -> bool:
	if body == null:
		return false
	if body.is_in_group(&"player"):
		return true
	return body.name == &"Player" and body is CharacterBody3D


func _on_detection_body_entered(body: Node3D) -> void:
	if not _is_player_node(body):
		return
	_target_player = body
	_player_in_area = true
	_try_enter_greet()


func _on_detection_body_exited(body: Node3D) -> void:
	if body == _target_player:
		_player_in_area = false


func _try_enter_greet() -> void:
	if _state != NPCState.PATROL:
		return
	if _greet_cooldown_timer > 0.0:
		return
	if _target_player == null or not is_instance_valid(_target_player):
		return
	_enter_state(NPCState.GREET)


func _enter_state(new_state: NPCState) -> void:
	if _state == NPCState.DEAD:
		return
	_state = new_state
	match new_state:
		NPCState.PATROL:
			if subtitle_label != null:
				subtitle_label.visible = false
			if not _has_patrol_target:
				_pick_new_patrol_point()
		NPCState.GREET:
			_greet_timer = greet_duration
			_greet_cooldown_timer = greet_cooldown
			velocity.x = 0.0
			velocity.z = 0.0
			_play_anim("wave", 0.14, true)
			if voice_player != null and voice_player.stream != null:
				voice_player.play()
			else:
				print("[NPCCivilian] '%s' greeting (no voice clip assigned): %s" % [name, greeting_text])
			if show_subtitle and subtitle_label != null:
				subtitle_label.text = greeting_text
				subtitle_label.visible = true
		NPCState.FLEE:
			_flee_timer = flee_duration
			if subtitle_label != null:
				subtitle_label.visible = false
			if voice_player != null and voice_player.playing:
				voice_player.stop()
			_play_anim("run", 0.10, true)
		NPCState.DEAD:
			velocity = Vector3.ZERO
			if subtitle_label != null:
				subtitle_label.visible = false
			if voice_player != null and voice_player.playing:
				voice_player.stop()
			if body_collision != null:
				body_collision.set_deferred("disabled", true)
			if detection_area != null:
				detection_area.set_deferred("monitoring", false)
			if _anim_player != null:
				_anim_player.stop()
			if model != null:
				var fall_tw: Tween = create_tween()
				fall_tw.set_trans(Tween.TRANS_QUAD)
				fall_tw.set_ease(Tween.EASE_IN)
				fall_tw.tween_property(model, "rotation:x", deg_to_rad(-88.0), 0.45)
				fall_tw.parallel().tween_property(model, "position:y", 0.15, 0.45)


## Public damage method called by raycasts, projectiles, or melee hits.
## Example call from player's gun script:
##   if collider.has_method("take_damage"):
##       collider.take_damage(damage, hit_pos, self)
func take_damage(amount: float, hit_position: Vector3 = Vector3.ZERO, attacker: Variant = null) -> void:
	if _state == NPCState.DEAD:
		return
	var dmg: float = maxf(0.0, amount)
	if dmg <= 0.0:
		return
	_health = maxf(0.0, _health - dmg)
	_trigger_hit_flash()

	# Resolve threat origin from Node attacker, Vector3 hit_normal, or nearest Player
	if attacker is Node3D:
		_threat_origin = (attacker as Node3D).global_position
	elif _target_player != null and is_instance_valid(_target_player):
		_threat_origin = _target_player.global_position
	elif attacker is Vector3:
		var normal_v: Vector3 = attacker as Vector3
		_threat_origin = global_position + normal_v * 6.0
	elif hit_position != Vector3.ZERO:
		_threat_origin = hit_position
	else:
		_threat_origin = global_position + global_transform.basis.z * 5.0

	if scream_player != null and scream_player.stream != null:
		scream_player.pitch_scale = _rng.randf_range(0.94, 1.08)
		scream_player.play()
	else:
		print("[NPCCivilian] '%s' hit for %.1f (hp=%.1f/%.1f) -> FLEE!" % [name, dmg, _health, max_health])

	# Subtle flinch push away from shot
	var away: Vector3 = global_position - _threat_origin
	away.y = 0.0
	if away.length_squared() > 0.0001:
		away = away.normalized()
		velocity.x += away.x * 2.2
		velocity.z += away.z * 2.2

	if _health <= 0.0:
		_enter_state(NPCState.DEAD)
	else:
		_enter_state(NPCState.FLEE)


func _trigger_hit_flash() -> void:
	_hit_flash_timer = hit_flash_duration
	for mi: MeshInstance3D in _mesh_instances:
		mi.material_override = _flash_material


func _clear_hit_flash() -> void:
	for mi: MeshInstance3D in _mesh_instances:
		mi.material_override = null


func _physics_process(delta: float) -> void:
	if _hit_flash_timer > 0.0:
		_hit_flash_timer = maxf(0.0, _hit_flash_timer - delta)
		if _hit_flash_timer <= 0.0:
			_clear_hit_flash()

	_update_location_markers(delta)

	if _state == NPCState.DEAD:
		return

	if _greet_cooldown_timer > 0.0:
		_greet_cooldown_timer = maxf(0.0, _greet_cooldown_timer - delta)

	match _state:
		NPCState.PATROL:
			_tick_patrol(delta)
		NPCState.GREET:
			_tick_greet(delta)
		NPCState.FLEE:
			_tick_flee(delta)

	if not is_on_floor():
		velocity.y = maxf(velocity.y - gravity * delta, -30.0)
	else:
		velocity.y = 0.0

	move_and_slide()
	_clamp_above_ground_if_needed()


func _tick_patrol(delta: float) -> void:
	if _player_in_area and _greet_cooldown_timer <= 0.0:
		_try_enter_greet()
		return

	if _idle_timer > 0.0:
		_idle_timer = maxf(0.0, _idle_timer - delta)
		velocity.x = move_toward(velocity.x, 0.0, 12.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 12.0 * delta)
		_play_anim("idle", 0.2)
		if _idle_timer <= 0.0:
			_pick_new_patrol_point()
		return

	if not _has_patrol_target:
		_pick_new_patrol_point()
		return

	var next_pos: Vector3 = _patrol_target
	if _nav_ready and nav_agent != null and not nav_agent.is_navigation_finished():
		next_pos = nav_agent.get_next_path_position()

	var to_target: Vector3 = next_pos - global_position
	to_target.y = 0.0
	var dist_to_final: float = Vector2(_patrol_target.x - global_position.x, _patrol_target.z - global_position.z).length()
	if dist_to_final <= waypoint_reach_distance:
		_has_patrol_target = false
		_idle_timer = _rng.randf_range(idle_pause_min, idle_pause_max)
		velocity.x = move_toward(velocity.x, 0.0, 12.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 12.0 * delta)
		_play_anim("idle", 0.2)
		return

	if to_target.length_squared() > 0.001:
		var move_dir: Vector3 = to_target.normalized()
		velocity.x = move_toward(velocity.x, move_dir.x * patrol_speed, 10.0 * delta)
		velocity.z = move_toward(velocity.z, move_dir.z * patrol_speed, 10.0 * delta)
		_rotate_toward_direction(move_dir, delta)
		_play_anim("walk", 0.18)


func _tick_greet(delta: float) -> void:
	_greet_timer = maxf(0.0, _greet_timer - delta)
	velocity.x = move_toward(velocity.x, 0.0, 14.0 * delta)
	velocity.z = move_toward(velocity.z, 0.0, 14.0 * delta)
	if _target_player != null and is_instance_valid(_target_player):
		var to_p: Vector3 = _target_player.global_position - global_position
		to_p.y = 0.0
		if to_p.length_squared() > 0.001:
			_rotate_toward_direction(to_p.normalized(), delta)
	if _greet_timer <= 0.0:
		_enter_state(NPCState.PATROL)


func _tick_flee(delta: float) -> void:
	_flee_timer = maxf(0.0, _flee_timer - delta)
	if _flee_timer <= 0.0:
		_greet_cooldown_timer = 0.0
		_spawn_origin = global_position
		_pick_new_patrol_point()
		_enter_state(NPCState.PATROL)
		return

	if _target_player != null and is_instance_valid(_target_player):
		_threat_origin = _target_player.global_position
	var away_dir: Vector3 = global_position - _threat_origin
	away_dir.y = 0.0
	if away_dir.length_squared() < 0.001:
		away_dir = Vector3(_rng.randf_range(-1.0, 1.0), 0.0, _rng.randf_range(-1.0, 1.0))
	away_dir = away_dir.normalized()

	velocity.x = move_toward(velocity.x, away_dir.x * flee_speed, 18.0 * delta)
	velocity.z = move_toward(velocity.z, away_dir.z * flee_speed, 18.0 * delta)
	_rotate_toward_direction(away_dir, delta)
	_play_anim("run", 0.12)


func _pick_new_patrol_point() -> void:
	var angle: float = _rng.randf_range(0.0, TAU)
	var dist: float = _rng.randf_range(patrol_radius * 0.3, patrol_radius)
	var candidate: Vector3 = _spawn_origin + Vector3(cos(angle) * dist, 0.0, sin(angle) * dist)
	var ground_y: float = _sample_ground_y(candidate)
	if not is_nan(ground_y):
		candidate.y = ground_y
	_patrol_target = candidate
	_has_patrol_target = true
	if _nav_ready and nav_agent != null:
		nav_agent.target_position = candidate


func _sample_ground_y(world_pos: Vector3) -> float:
	if _terrain != null:
		var data: Variant = _terrain.get("data")
		if data != null and data.has_method("get_height"):
			var th: float = float(data.call("get_height", world_pos))
			if not is_nan(th) and absf(th) < 10000.0:
				return th
	if get_world_3d() == null:
		return NAN
	var space_state: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space_state == null:
		return NAN
	var query: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(
		world_pos + Vector3.UP * 8.0,
		world_pos + Vector3.DOWN * 16.0,
		terrain_ray_mask,
		[get_rid()]
	)
	query.collide_with_areas = false
	query.collide_with_bodies = true
	var hit: Dictionary = space_state.intersect_ray(query)
	if not hit.is_empty():
		var hp: Vector3 = hit["position"] as Vector3
		return hp.y
	return NAN


func _clamp_above_ground_if_needed() -> void:
	var gy: float = _sample_ground_y(global_position)
	if not is_nan(gy) and global_position.y < gy - 0.15:
		global_position.y = gy
		if velocity.y < 0.0:
			velocity.y = 0.0


func _rotate_toward_direction(dir: Vector3, delta: float) -> void:
	var target_yaw: float = atan2(dir.x, dir.z) if model_faces_positive_z else atan2(-dir.x, -dir.z)
	rotation.y = lerp_angle(rotation.y, target_yaw, minf(1.0, turn_speed * delta))


func _play_anim(logical_key: String, blend: float, force_restart: bool = false) -> void:
	if _anim_player == null:
		return
	var clip_name: String = String(_anim_names.get(logical_key, ""))
	if clip_name == "":
		if logical_key == "wave" and _anim_names.has("idle"):
			clip_name = String(_anim_names["idle"])
		elif logical_key == "run" and _anim_names.has("walk"):
			clip_name = String(_anim_names["walk"])
		else:
			return
	if _current_anim == clip_name and not force_restart and _anim_player.is_playing():
		return
	_current_anim = clip_name
	_anim_player.speed_scale = 1.35 if (logical_key == "run" and not _anim_names.has("run")) else 1.0
	_anim_player.play(clip_name, blend)


func get_state() -> NPCState:
	return _state


func get_health() -> float:
	return _health
