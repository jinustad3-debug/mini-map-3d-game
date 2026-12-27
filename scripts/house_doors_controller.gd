extends Node3D

## Automatic proximity door controller for Sketchfab_Scene87
## (res://1111111111111/low_poly_suburban_house_with_interior.glb):
##   - Main front door ('Door') with hinge swing + Player arm-push animation
##   - All interior doors ('Door.001'..'Door.008') with hinge pivots + proximity triggers
##   - Garage door ('Cube.242') with GTA-style upward lift + overhead tilt rotation
## Also ensures interior/exterior walls and floors remain solid and walkable.

@export_group("Main Front Door")
@export var main_door_node_name: String = "Door"
@export var main_door_open_angle_deg: float = 92.0
@export var main_door_anim_duration: float = 0.65
@export var main_door_trigger_size: Vector3 = Vector3(3.6, 3.2, 4.4)
@export var push_anim_duration: float = 0.75

@export_group("Interior Doors")
@export var enable_interior_doors: bool = true
@export var interior_door_open_angle_deg: float = 90.0
@export var interior_door_anim_duration: float = 0.55
@export var interior_door_trigger_size: Vector3 = Vector3(2.8, 2.8, 3.2)

@export_group("Garage Door (GTA Tilt-Up)")
@export var garage_door_node_name: String = "Cube.242"
@export var garage_lift_height: float = 2.40
@export var garage_tilt_angle_deg: float = -82.0
@export var garage_retract_distance: float = 0.85
@export var garage_anim_duration: float = 1.05
@export var garage_trigger_size: Vector3 = Vector3(11.5, 4.6, 12.0)

@export_group("Collision")
@export var ensure_solid_house_collision: bool = true

# Per-door state dictionaries: door_id -> { pivot, closed_y, tween, bodies }
var _hinge_doors: Dictionary = {}

var _garage_pivot: Node3D = null
var _garage_closed_pos: Vector3 = Vector3.ZERO
var _garage_closed_rot_x: float = 0.0
var _garage_tween: Tween = null
var _garage_bodies: Array[Node3D] = []


func _ready() -> void:
	if ensure_solid_house_collision:
		_ensure_house_collisions()
	_setup_main_door()
	if enable_interior_doors:
		_setup_interior_doors()
	_setup_garage_door()


func _ensure_house_collisions() -> void:
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch in cur.get_children():
			stack.push_back(ch)
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh == null or _has_valid_collider(mi):
				continue
			var shape := mi.mesh.create_trimesh_shape()
			if shape == null:
				continue
			var body := StaticBody3D.new()
			body.name = "SolidStaticBody3D"
			body.collision_layer = 1
			body.collision_mask = 1
			mi.add_child(body)
			var col := CollisionShape3D.new()
			col.name = "CollisionShape3D"
			col.shape = shape
			body.add_child(col)


func _has_valid_collider(mi: MeshInstance3D) -> bool:
	for ch in mi.get_children():
		if ch is StaticBody3D:
			for sub in ch.get_children():
				if sub is CollisionShape3D and (sub as CollisionShape3D).shape != null:
					return true
	return false


func _setup_main_door() -> void:
	var door_node := find_child(main_door_node_name, true, false) as Node3D
	if door_node == null:
		push_warning("[HouseDoors] Main door node '%s' not found in %s." % [main_door_node_name, name])
		return
	_wire_hinged_door(
		door_node,
		"MainDoor",
		main_door_open_angle_deg,
		main_door_anim_duration,
		main_door_trigger_size,
		push_anim_duration
	)


func _setup_interior_doors() -> void:
	var found: Array[Node3D] = []
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch in cur.get_children():
			stack.push_back(ch)
		if cur is Node3D and cur.name.begins_with("Door.") and not cur.name.contains("_"):
			found.append(cur as Node3D)

	var wired_names: PackedStringArray = []
	for door_node in found:
		if _wire_hinged_door(
			door_node,
			door_node.name.replace(".", "_"),
			interior_door_open_angle_deg,
			interior_door_anim_duration,
			interior_door_trigger_size,
			0.55
		):
			wired_names.append(door_node.name)

	print("[HouseDoors] Wired %d interior doors: %s" % [wired_names.size(), ", ".join(wired_names)])


func _wire_hinged_door(
	door_node: Node3D,
	id_prefix: String,
	open_angle_deg: float,
	anim_duration: float,
	trigger_size: Vector3,
	push_dur: float
) -> bool:
	if door_node == null or _hinge_doors.has(id_prefix):
		return false

	var pivot := Node3D.new()
	pivot.name = id_prefix + "_HingePivot"
	add_child(pivot)
	pivot.global_position = door_node.global_position
	pivot.global_rotation = Vector3.ZERO
	var closed_y := pivot.rotation.y
	# Calculate horizontal leaf center offset before reparenting (GLB door leaf extends along local -X)
	var leaf_dir := door_node.global_transform.basis.x.normalized() * -0.72
	leaf_dir.y = 0.0
	door_node.reparent(pivot, true)

	var trigger := Area3D.new()
	trigger.name = id_prefix + "_Trigger"
	trigger.collision_layer = 0
	trigger.collision_mask = 1 # Detects Player (layer 1)
	trigger.monitoring = true
	trigger.monitorable = false
	add_child(trigger)
	trigger.global_position = pivot.global_position + leaf_dir + Vector3(0.0, 0.25, 0.0)

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = trigger_size
	col.shape = box
	trigger.add_child(col)

	_hinge_doors[id_prefix] = {
		"pivot": pivot,
		"closed_y": closed_y,
		"open_angle_rad": deg_to_rad(open_angle_deg),
		"anim_duration": anim_duration,
		"push_dur": push_dur,
		"tween": null,
		"bodies": [] as Array[Node3D],
	}

	trigger.body_entered.connect(_on_hinge_door_entered.bind(id_prefix))
	trigger.body_exited.connect(_on_hinge_door_exited.bind(id_prefix))
	return true


func _on_hinge_door_entered(body: Node3D, door_id: String) -> void:
	if not _is_player(body) or not _hinge_doors.has(door_id):
		return
	var st: Dictionary = _hinge_doors[door_id]
	var bodies: Array[Node3D] = st["bodies"]
	var was_empty := bodies.is_empty()
	if not (body in bodies):
		bodies.append(body)
	if was_empty:
		if body.has_method("trigger_door_push"):
			body.call("trigger_door_push", st["push_dur"] as float)
		_animate_hinge_door(door_id, (st["closed_y"] as float) + (st["open_angle_rad"] as float))


func _on_hinge_door_exited(body: Node3D, door_id: String) -> void:
	if not _hinge_doors.has(door_id):
		return
	var st: Dictionary = _hinge_doors[door_id]
	var bodies: Array[Node3D] = st["bodies"]
	if body in bodies:
		bodies.erase(body)
	if bodies.is_empty():
		_animate_hinge_door(door_id, st["closed_y"] as float)


func _animate_hinge_door(door_id: String, target_y_rad: float) -> void:
	var st: Dictionary = _hinge_doors[door_id]
	var pivot := st["pivot"] as Node3D
	if pivot == null:
		return
	var old_tw = st["tween"]
	if old_tw is Tween and (old_tw as Tween).is_valid():
		(old_tw as Tween).kill()
	var tw := create_tween()
	tw.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.tween_property(pivot, "rotation:y", target_y_rad, st["anim_duration"] as float)
	st["tween"] = tw


func _setup_garage_door() -> void:
	var garage_node := find_child(garage_door_node_name, true, false) as Node3D
	if garage_node == null:
		push_warning("[HouseDoors] Garage door node '%s' not found in %s." % [garage_door_node_name, name])
		return

	# Pivot sits at the top edge of the garage door panel so tilting around local X
	# swings it upward overhead like a classic GTA tilt-up garage door.
	var half_h := 1.21 * global_transform.basis.y.length()
	_garage_pivot = Node3D.new()
	_garage_pivot.name = "GarageDoorTiltPivot"
	add_child(_garage_pivot)
	_garage_pivot.global_position = garage_node.global_position + Vector3(0.0, half_h, 0.0)
	_garage_pivot.global_rotation = Vector3(0.0, global_rotation.y, 0.0)
	_garage_closed_pos = _garage_pivot.global_position
	_garage_closed_rot_x = _garage_pivot.rotation.x
	garage_node.reparent(_garage_pivot, true)

	var trigger := Area3D.new()
	trigger.name = "GarageDoorTrigger"
	trigger.collision_layer = 0
	trigger.collision_mask = 3 # Detects Player (layer 1) and vehicles (layer 2)
	trigger.monitoring = true
	trigger.monitorable = false
	add_child(trigger)
	trigger.global_position = garage_node.global_position + global_transform.basis * Vector3(0.0, -0.8, 2.2)

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = garage_trigger_size
	col.shape = box
	trigger.add_child(col)

	trigger.body_entered.connect(_on_garage_body_entered)
	trigger.body_exited.connect(_on_garage_body_exited)


func _on_garage_body_entered(body: Node3D) -> void:
	if not _is_player_or_vehicle(body):
		return
	var was_empty := _garage_bodies.is_empty()
	if not (body in _garage_bodies):
		_garage_bodies.append(body)
	if was_empty:
		var open_pos := _garage_closed_pos + Vector3(0.0, garage_lift_height, 0.0) + global_transform.basis.z * (-garage_retract_distance)
		_animate_garage_door(open_pos, _garage_closed_rot_x + deg_to_rad(garage_tilt_angle_deg))


func _on_garage_body_exited(body: Node3D) -> void:
	if body in _garage_bodies:
		_garage_bodies.erase(body)
	if _garage_bodies.is_empty():
		_animate_garage_door(_garage_closed_pos, _garage_closed_rot_x)


func _animate_garage_door(target_world_pos: Vector3, target_rot_x: float) -> void:
	if _garage_pivot == null:
		return
	if _garage_tween != null and _garage_tween.is_valid():
		_garage_tween.kill()
	_garage_tween = create_tween()
	_garage_tween.set_parallel(true)
	_garage_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_garage_tween.tween_property(_garage_pivot, "global_position", target_world_pos, garage_anim_duration)
	_garage_tween.tween_property(_garage_pivot, "rotation:x", target_rot_x, garage_anim_duration)


func _is_player(body: Node3D) -> bool:
	return body != null and (body.name == "Player" or body is CharacterBody3D)


func _is_player_or_vehicle(body: Node3D) -> bool:
	return body != null and (body is CharacterBody3D or body is VehicleBody3D)
