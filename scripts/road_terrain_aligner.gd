@tool
extends Node

@export var y_clearance: float = 0.05
## Disabled by default so manual road height/position edits saved with Ctrl+S
## are preserved when reopening the scene or pressing F5. Use Align Now to snap manually.
@export var align_on_ready: bool = false
@export var conform_segments_to_terrain: bool = true
@export var align_now: bool = false:
	set(v):
		align_now = false
		if is_inside_tree():
			align_roads_to_terrain(true)

var _is_aligning: bool = false
var _aligned_once: bool = false


func _ready() -> void:
	if align_on_ready and not _aligned_once:
		call_deferred("_deferred_align")


func _deferred_align() -> void:
	if _aligned_once:
		return
	await get_tree().process_frame
	align_roads_to_terrain(false)


func align_roads_to_terrain(force: bool = false) -> void:
	if _is_aligning or not is_inside_tree():
		return
	if _aligned_once and not force:
		return

	var root := get_parent()
	if root == null:
		return
	var terrain := root.get_node_or_null("Terrain3D")
	var road_manager := root.get_node_or_null("RoadManager")
	if terrain == null or road_manager == null:
		return

	var data = terrain.get("data")
	if data == null or not data.has_method("get_height"):
		return

	_is_aligning = true
	_aligned_once = true

	for child in road_manager.get_children():
		if not is_instance_valid(child) or not child.has_method("is_road_container"):
			continue
		var any_moved: bool = false
		for node in child.get_children():
			if not is_instance_valid(node):
				continue
			if node.has_method("is_road_point") or node.has_method("is_road_intersection"):
				var pos: Vector3 = node.global_position
				var h: float = data.get_height(pos)
				if not is_nan(h) and absf(h) < 10000.0:
					var target_y: float = h + y_clearance
					if absf(pos.y - target_y) > 0.01:
						node.set_notify_transform(false)
						pos.y = target_y
						node.global_position = pos
						node.set_notify_transform(true)
						any_moved = true

		if (any_moved or force) and child.has_method("rebuild_segments"):
			child.rebuild_segments(true)

		for node in child.get_children():
			if not is_instance_valid(node):
				continue
			if node.has_method("is_road_intersection") and node.has_method("refresh_intersection_mesh"):
				if any_moved or force:
					node.refresh_intersection_mesh()
			elif conform_segments_to_terrain and node is Path3D and node.has_node("road_mesh"):
				_conform_segment_to_terrain(node as Path3D, data)

	_is_aligning = false


func _conform_segment_to_terrain(seg: Path3D, terrain_data) -> void:
	var road_mesh := seg.get_node_or_null("road_mesh") as MeshInstance3D
	if road_mesh == null or not (road_mesh.mesh is ArrayMesh):
		return
	var src_mesh := road_mesh.mesh as ArrayMesh
	if src_mesh.get_surface_count() == 0:
		return

	var curve: Curve3D = seg.curve
	var has_curve: bool = curve != null and curve.get_baked_length() > 0.01

	var dst_mesh := ArrayMesh.new()
	for s in range(src_mesh.get_surface_count()):
		var arrays := src_mesh.surface_get_arrays(s)
		if arrays.is_empty():
			continue
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for i in range(verts.size()):
			var wp: Vector3 = road_mesh.to_global(verts[i])
			var th: float = terrain_data.get_height(wp)
			if is_nan(th) or absf(th) >= 10000.0:
				continue
			var profile_dy: float = 0.0
			if has_curve:
				var seg_local: Vector3 = seg.to_local(wp)
				var offset: float = curve.get_closest_offset(seg_local)
				var chord_wp: Vector3 = seg.to_global(curve.sample_baked(offset))
				profile_dy = wp.y - chord_wp.y
			wp.y = th + y_clearance + profile_dy
			verts[i] = road_mesh.to_local(wp)
		arrays[Mesh.ARRAY_VERTEX] = verts
		dst_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mat := src_mesh.surface_get_material(s)
		if mat != null:
			dst_mesh.surface_set_material(dst_mesh.get_surface_count() - 1, mat)

	road_mesh.mesh = dst_mesh
	_update_segment_collision(road_mesh, dst_mesh)


func _update_segment_collision(node: Node, mesh: ArrayMesh) -> void:
	for ch in node.get_children():
		if ch is CollisionShape3D:
			var col := ch as CollisionShape3D
			if col.shape is ConcavePolygonShape3D:
				col.shape = mesh.create_trimesh_shape()
		_update_segment_collision(ch, mesh)
