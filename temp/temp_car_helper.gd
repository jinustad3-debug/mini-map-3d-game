@tool
extends Node3D

@export_group("Placement")
@export var snap_to_terrain: bool = false:
	set(v):
		snap_to_terrain = v
		if is_inside_tree() and snap_to_terrain:
			snap_to_ground()

@export var height_offset: float = 0.0:
	set(v):
		height_offset = v
		if is_inside_tree() and snap_to_terrain:
			snap_to_ground()

@export_group("Swap Real Vehicle Model")
@export var replacement_model: PackedScene:
	set(v):
		replacement_model = v
		if is_inside_tree():
			_update_model_swap()

@export var use_replacement_model: bool = false:
	set(v):
		use_replacement_model = v
		if is_inside_tree():
			_update_model_swap()


func _ready() -> void:
	if use_replacement_model and replacement_model != null:
		_update_model_swap()


func place_at(target_position: Vector3, yaw_degrees: float = 0.0) -> void:
	global_position = target_position + Vector3(0.0, height_offset, 0.0)
	rotation_degrees.y = yaw_degrees


func snap_to_ground() -> void:
	if not is_inside_tree():
		return
	var parent_node := get_parent()
	if parent_node == null:
		return
	var terrain := parent_node.get_node_or_null("Terrain3D")
	if terrain == null:
		return
	var data = terrain.get("data")
	if data != null and data.has_method("get_height"):
		var h: float = data.get_height(global_position)
		if not is_nan(h) and absf(h) < 10000.0:
			global_position.y = h + height_offset


func swap_vehicle_model(new_model: PackedScene) -> void:
	replacement_model = new_model
	use_replacement_model = (new_model != null)
	_update_model_swap()


func _update_model_swap() -> void:
	var placeholder := get_node_or_null("PlaceholderVisuals") as Node3D
	var existing_custom := get_node_or_null("CustomVehicleModel")
	if existing_custom != null:
		existing_custom.queue_free()

	if use_replacement_model and replacement_model != null:
		var inst := replacement_model.instantiate()
		inst.name = "CustomVehicleModel"
		add_child(inst)
		if placeholder != null:
			placeholder.visible = false
	else:
		if placeholder != null:
			placeholder.visible = true
