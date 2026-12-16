@tool
extends Node3D

## Editor tool script to thin a footpath/path node, raycast-snap its bottom
## onto the terrain/ground below (excluding itself and attached props), and
## re-ground all attached props onto the updated top surface.

@export_group("Target & Thickness")
## Leave empty to adjust this node (and its child CSGPolygon3D / Path3D if present).
@export var target_path_node: Node3D
## Multiplier applied to vertical thickness (e.g. 0.45 reduces thickness to 45%).
@export_range(0.05, 1.0, 0.05) var thickness_scale_y: float = 0.45
## Optional explicit target thickness in meters for CSGPolygon3D (> 0 overrides multiplier).
@export var target_csg_thickness: float = 0.0

@export_group("Ground Raycast Snapping")
@export var snap_bottom_to_ground: bool = true
@export var ground_clearance: float = 0.02
@export var raycast_start_height: float = 50.0
@export var raycast_max_distance: float = 200.0
@export_flags_3d_physics var ground_collision_mask: int = 1

@export_group("Attached Props")
## Optional dedicated parent node holding props. If empty, direct non-path Node3D children are adjusted.
@export var props_container: Node3D
@export var prop_surface_offset: float = 0.0

@export_group("Editor Actions")
@export var apply_path_adjust: bool = false:
	set(v):
		apply_path_adjust = false
		if is_inside_tree():
			run_path_adjust()

@export var undo_last_adjust: bool = false:
	set(v):
		undo_last_adjust = false
		if is_inside_tree():
			revert_last_adjust()

var _undo_history: Array[Dictionary] = []


func run_path_adjust() -> void:
	var root_node: Node3D = target_path_node if target_path_node != null else self
	if root_node == null or not root_node.is_inside_tree():
		push_warning("[FootpathAdjuster] Target path node is not inside the scene tree.")
		return

	var space_state := root_node.get_world_3d().direct_space_state
	if space_state == null:
		push_warning("[FootpathAdjuster] World3D direct_space_state is unavailable.")
		return

	var csg := _find_csg_polygon(root_node)
	var path_node := _find_path3d(root_node)
	var props := _collect_props(root_node, csg, path_node)

	# Save snapshot for safe undo
	_save_undo_snapshot(root_node, csg, path_node, props)

	# 1. Measure current top/bottom before adjustment
	var old_bounds := _get_path_vertical_bounds(root_node, csg)
	var old_thickness: float = maxf(0.001, old_bounds.y - old_bounds.x)

	# 2. Reduce vertical thickness smoothly without affecting width (X) or length (Z)
	var new_thickness: float = old_thickness
	if csg != null and csg.polygon.size() >= 3:
		new_thickness = _adjust_csg_thickness(csg)
	else:
		var old_sy := root_node.scale.y
		root_node.scale.y = maxf(0.02, old_sy * thickness_scale_y)
		new_thickness = old_thickness * (root_node.scale.y / maxf(0.0001, old_sy))

	# 3. Raycast downward to snap path bottom onto ground/terrain (excluding path & props)
	var exclude_rids := _collect_excluded_rids(root_node, props)
	var ground_hits := 0
	var path_delta_y := 0.0

	if snap_bottom_to_ground:
		if path_node != null and path_node.curve != null and path_node.curve.point_count > 0:
			ground_hits = _snap_curve_points_to_ground(path_node, space_state, exclude_rids)
		else:
			var updated_bounds := _get_path_vertical_bounds(root_node, csg)
			var probe_pos := root_node.global_position
			var hit := _raycast_down(space_state, probe_pos, exclude_rids)
			if not hit.is_empty():
				var hit_y: float = hit["position"].y
				path_delta_y = (hit_y + ground_clearance) - updated_bounds.x
				root_node.global_position.y += path_delta_y
				ground_hits = 1
			else:
				push_warning("[FootpathAdjuster] Ground raycast missed under '%s'; skipped bottom snap." % root_node.name)

	# 4. Re-ground all attached props onto the updated top surface of the path
	var prop_adjust_count := 0
	var path_only_rids := _collect_path_collision_rids(root_node, props)
	var new_bounds := _get_path_vertical_bounds(root_node, csg)

	var prop_rids := _collect_prop_rids(props)
	for prop in props:
		var old_py := prop.global_position.y
		var prop_bottom_offset := _get_node_bottom_offset(prop)
		var target_top_y := new_bounds.y

		# Prefer raycasting directly onto the path's updated top surface at the prop's XZ
		if not path_only_rids.is_empty():
			var prop_hit := _raycast_onto_path(space_state, prop.global_position, new_bounds.y + 5.0, path_only_rids, prop_rids)
			if not prop_hit.is_empty():
				target_top_y = prop_hit["position"].y
		elif path_node != null and path_node.curve != null and path_node.curve.get_baked_length() > 0.1:
			var local_p := path_node.to_local(prop.global_position)
			var closest_local := path_node.curve.get_closest_point(local_p)
			var closest_world := path_node.to_global(closest_local)
			target_top_y = closest_world.y + new_thickness

		prop.global_position.y = target_top_y - prop_bottom_offset + prop_surface_offset
		prop_adjust_count += 1
		print("[FootpathAdjuster]   Prop '%s': Y %.3f -> %.3f (surface %.3f)" % [prop.name, old_py, prop.global_position.y, target_top_y])

	print(
		"[FootpathAdjuster] Adjusted '%s' | Thickness: %.3fm -> %.3fm | Ground ray hits: %d | Props re-grounded: %d"
		% [root_node.name, old_thickness, new_thickness, ground_hits, prop_adjust_count]
	)


func revert_last_adjust() -> void:
	if _undo_history.is_empty():
		print("[FootpathAdjuster] Nothing to undo.")
		return

	var snap: Dictionary = _undo_history.pop_back()
	var root_node := snap.get("root_node") as Node3D
	if is_instance_valid(root_node):
		root_node.global_transform = snap["root_transform"]

	var csg := snap.get("csg") as CSGPolygon3D
	if is_instance_valid(csg) and snap.has("csg_polygon"):
		csg.polygon = snap["csg_polygon"]

	var path_node := snap.get("path_node") as Path3D
	if is_instance_valid(path_node) and path_node.curve != null and snap.has("curve_points"):
		var pts: PackedVector3Array = snap["curve_points"]
		for i in range(mini(pts.size(), path_node.curve.point_count)):
			path_node.curve.set_point_position(i, pts[i])

	var prop_data: Array = snap.get("props", [])
	for entry in prop_data:
		var p := entry["node"] as Node3D
		if is_instance_valid(p):
			p.global_transform = entry["transform"]

	print("[FootpathAdjuster] Reverted last adjustment (%d props restored)." % prop_data.size())


func _save_undo_snapshot(root_node: Node3D, csg: CSGPolygon3D, path_node: Path3D, props: Array[Node3D]) -> void:
	var snap := {
		"root_node": root_node,
		"root_transform": root_node.global_transform,
		"csg": csg,
		"path_node": path_node,
		"props": [],
	}
	if csg != null:
		snap["csg_polygon"] = csg.polygon.duplicate()
	if path_node != null and path_node.curve != null:
		var pts := PackedVector3Array()
		for i in range(path_node.curve.point_count):
			pts.append(path_node.curve.get_point_position(i))
		snap["curve_points"] = pts
	for p in props:
		(snap["props"] as Array).append({"node": p, "transform": p.global_transform})
	_undo_history.append(snap)


func _find_csg_polygon(root_node: Node3D) -> CSGPolygon3D:
	if root_node is CSGPolygon3D:
		return root_node as CSGPolygon3D
	return root_node.get_node_or_null("CSGPolygon3D") as CSGPolygon3D


func _find_path3d(root_node: Node3D) -> Path3D:
	if root_node is Path3D:
		return root_node as Path3D
	return root_node.get_node_or_null("Path3D") as Path3D


func _adjust_csg_thickness(csg: CSGPolygon3D) -> float:
	var poly := csg.polygon
	var min_y := INF
	var max_y := -INF
	for v in poly:
		min_y = minf(min_y, v.y)
		max_y = maxf(max_y, v.y)

	var cur_h := maxf(0.001, max_y - min_y)
	var factor := (target_csg_thickness / cur_h) if target_csg_thickness > 0.0 else thickness_scale_y
	factor = clampf(factor, 0.05, 1.0)

	var updated := PackedVector2Array()
	for v in poly:
		updated.append(Vector2(v.x, min_y + (v.y - min_y) * factor))
	csg.polygon = updated
	return cur_h * factor


func _snap_curve_points_to_ground(path_node: Path3D, space_state: PhysicsDirectSpaceState3D, exclude_rids: Array[RID]) -> int:
	var hits := 0
	var c := path_node.curve
	for i in range(c.point_count):
		var wp := path_node.to_global(c.get_point_position(i))
		var hit := _raycast_down(space_state, wp, exclude_rids)
		if not hit.is_empty():
			wp.y = hit["position"].y + ground_clearance
			c.set_point_position(i, path_node.to_local(wp))
			hits += 1
	return hits


func _collect_props(root_node: Node3D, csg: CSGPolygon3D, path_node: Path3D) -> Array[Node3D]:
	var result: Array[Node3D] = []
	var search_root := props_container if props_container != null else root_node
	for ch in search_root.get_children():
		if not (ch is Node3D):
			continue
		if ch == csg or ch == path_node:
			continue
		if ch is CollisionObject3D or ch is CollisionShape3D:
			continue
		if ch.name == "JunctionFillets":
			continue
		result.append(ch as Node3D)
	return result


func _collect_excluded_rids(root_node: Node3D, props: Array[Node3D]) -> Array[RID]:
	var rids: Array[RID] = []
	var stack: Array[Node] = [root_node]
	for p in props:
		if not (p in stack):
			stack.append(p)
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is CollisionObject3D:
			rids.append((cur as CollisionObject3D).get_rid())
		for ch in cur.get_children():
			stack.push_back(ch)
	return rids


func _collect_path_collision_rids(root_node: Node3D, props: Array[Node3D]) -> Array[RID]:
	var rids: Array[RID] = []
	var prop_set := {}
	for p in props:
		prop_set[p.get_instance_id()] = true

	var stack: Array[Node] = [root_node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if prop_set.has(cur.get_instance_id()):
			continue
		if cur is CollisionObject3D:
			rids.append((cur as CollisionObject3D).get_rid())
		for ch in cur.get_children():
			stack.push_back(ch)
	return rids


func _raycast_down(space_state: PhysicsDirectSpaceState3D, world_pos: Vector3, exclude_rids: Array[RID]) -> Dictionary:
	var from := Vector3(world_pos.x, world_pos.y + raycast_start_height, world_pos.z)
	var to := Vector3(world_pos.x, world_pos.y - raycast_max_distance, world_pos.z)
	var q := PhysicsRayQueryParameters3D.create(from, to, ground_collision_mask, exclude_rids)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	return space_state.intersect_ray(q)


func _collect_prop_rids(props: Array[Node3D]) -> Array[RID]:
	var rids: Array[RID] = []
	var stack: Array[Node] = []
	for p in props:
		stack.append(p)
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is CollisionObject3D:
			rids.append((cur as CollisionObject3D).get_rid())
		for ch in cur.get_children():
			stack.push_back(ch)
	return rids


func _raycast_onto_path(space_state: PhysicsDirectSpaceState3D, world_pos: Vector3, start_y: float, path_rids: Array[RID], prop_rids: Array[RID]) -> Dictionary:
	var from := Vector3(world_pos.x, start_y, world_pos.z)
	var to := Vector3(world_pos.x, world_pos.y - 25.0, world_pos.z)
	var q := PhysicsRayQueryParameters3D.create(from, to, 0xFFFFFFFF, prop_rids)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	var hit := space_state.intersect_ray(q)
	if not hit.is_empty():
		var collider = hit.get("collider")
		if collider is CollisionObject3D and (collider as CollisionObject3D).get_rid() in path_rids:
			return hit
	return {}


func _get_path_vertical_bounds(root_node: Node3D, csg: CSGPolygon3D) -> Vector2:
	if csg != null:
		var min_y := INF
		var max_y := -INF
		for v in csg.polygon:
			min_y = minf(min_y, v.y)
			max_y = maxf(max_y, v.y)
		if min_y != INF:
			var base_y := csg.global_position.y
			return Vector2(base_y + min_y * csg.global_transform.basis.y.length(), base_y + max_y * csg.global_transform.basis.y.length())

	var mi := root_node as MeshInstance3D
	if mi != null and mi.mesh != null:
		var aabb := mi.mesh.get_aabb()
		var sy := root_node.global_transform.basis.y.length()
		return Vector2(root_node.global_position.y + aabb.position.y * sy, root_node.global_position.y + aabb.end.y * sy)

	return Vector2(root_node.global_position.y, root_node.global_position.y + 0.5 * root_node.scale.y)


func _get_node_bottom_offset(node: Node3D) -> float:
	var min_local_y := INF
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is VisualInstance3D:
			var vi := cur as VisualInstance3D
			var aabb := vi.get_aabb()
			var rel_y := vi.global_position.y - node.global_position.y
			var sy := vi.global_transform.basis.y.length()
			min_local_y = minf(min_local_y, rel_y + aabb.position.y * sy)
		for ch in cur.get_children():
			stack.push_back(ch)
	return 0.0 if min_local_y == INF else min_local_y
