@tool
extends Node3D

## Simple Godot 4 @tool script that lowers a sidewalk/path node slightly into
## the road/terrain below, reduces its thickness, and moves all attached props
## (trees, plants, flowers, etc.) down together by the exact same vertical offset.

@export_group("Sidewalk Adjustment")
## Leave empty if this script is attached directly to the sidewalk/path node.
@export var target_sidewalk: Node3D
## How far down (in meters) to sink/lower the sidewalk against the road and terrain.
@export var lower_amount: float = 0.20
## Vertical thickness multiplier (e.g. 0.5 halves thickness without changing width/length).
@export_range(0.1, 1.0, 0.05) var thickness_scale_y: float = 0.55
## Optional parent node containing props. Leave empty to adjust direct Node3D child props.
@export var props_parent: Node3D

@export_group("Run")
@export var apply_now: bool = false:
	set(v):
		apply_now = false
		if is_inside_tree():
			_apply_adjustment()

@export var undo_last: bool = false:
	set(v):
		undo_last = false
		if is_inside_tree():
			_undo_last()

var _history: Array[Dictionary] = []


func _apply_adjustment() -> void:
	var root := target_sidewalk if target_sidewalk != null else self
	if root == null or not root.is_inside_tree():
		push_warning("[SidewalkAdjust] Target sidewalk node is not in the scene tree.")
		return

	var csg := root as CSGPolygon3D if root is CSGPolygon3D else root.get_node_or_null("CSGPolygon3D") as CSGPolygon3D
	var path_node := root as Path3D if root is Path3D else root.get_node_or_null("Path3D") as Path3D
	var props := _get_props(root, csg, path_node)

	# Save snapshot for undo
	var snap := {
		"root": root,
		"root_transform": root.global_transform,
		"csg": csg,
		"props": [],
	}
	if csg != null:
		snap["polygon"] = csg.polygon.duplicate()
	for p in props:
		(snap["props"] as Array).append({"node": p, "transform": p.global_transform})
	_history.append(snap)

	# 1. Reduce thickness without changing width or length
	var thickness_drop := 0.0
	if csg != null and csg.polygon.size() >= 3:
		var min_y := INF
		var max_y := -INF
		for v in csg.polygon:
			min_y = minf(min_y, v.y)
			max_y = maxf(max_y, v.y)
		var old_h := maxf(0.0, max_y - min_y)
		var new_h := old_h * thickness_scale_y
		thickness_drop = (old_h - new_h) * csg.global_transform.basis.y.length()

		var updated := PackedVector2Array()
		for v in csg.polygon:
			updated.append(Vector2(v.x, min_y + (v.y - min_y) * thickness_scale_y))
		csg.polygon = updated
	else:
		var old_sy := root.scale.y
		root.scale.y = maxf(0.05, old_sy * thickness_scale_y)

	# 2. Lower the sidewalk slightly into/against the road and terrain
	# (Save external props' world transforms first if they are children of root)
	var prop_world_ys := {}
	for p in props:
		prop_world_ys[p.get_instance_id()] = p.global_position.y

	root.global_position.y -= lower_amount

	# 3. Move all attached props down by the exact same vertical offset
	var total_drop := lower_amount + thickness_drop
	for p in props:
		var old_y: float = prop_world_ys[p.get_instance_id()]
		p.global_position.y = old_y - total_drop

	print(
		"[SidewalkAdjust] Lowered '%s' by %.3fm (thickness scale %.2f) and moved %d props down by %.3fm."
		% [root.name, lower_amount, thickness_scale_y, props.size(), total_drop]
	)


func _undo_last() -> void:
	if _history.is_empty():
		print("[SidewalkAdjust] Nothing to undo.")
		return
	var snap: Dictionary = _history.pop_back()
	var root := snap.get("root") as Node3D
	if is_instance_valid(root):
		root.global_transform = snap["root_transform"]
	var csg := snap.get("csg") as CSGPolygon3D
	if is_instance_valid(csg) and snap.has("polygon"):
		csg.polygon = snap["polygon"]
	for entry in snap.get("props", []):
		var p := entry["node"] as Node3D
		if is_instance_valid(p):
			p.global_transform = entry["transform"]
	print("[SidewalkAdjust] Reverted last sidewalk adjustment.")


func _get_props(root: Node3D, csg: CSGPolygon3D, path_node: Path3D) -> Array[Node3D]:
	var list: Array[Node3D] = []
	var container := props_parent if props_parent != null else root
	for ch in container.get_children():
		if not (ch is Node3D):
			continue
		if ch == csg or ch == path_node or ch is CollisionObject3D or ch is CollisionShape3D:
			continue
		if ch.name == "JunctionFillets":
			continue
		list.append(ch as Node3D)
	return list
