@tool
extends Node3D

@export_group("Junction Snapping & Fillets")
@export var auto_snap_endpoints: bool = true
@export var junction_snap_radius: float = 10.0
@export var road_half_width: float = 5.0
@export var road_thickness: float = 0.5
@export var fillet_radius: float = 4.5
@export_range(4, 16, 1) var fillet_segments: int = 8

@export_group("Side-Path Material & UV Defaults")
@export var auto_apply_defaults_to_new_csg: bool = true
@export var default_sidepath_material: Material = preload("res://materials/M_sidepath.tres")
@export var default_path_u_distance: float = 1.0
@export var default_path_interval: float = 0.5
@export var rebuild_now: bool = false:
	set(v):
		rebuild_now = false
		if is_inside_tree():
			rebuild_junctions()

var _is_rebuilding: bool = false
var _rebuild_queued: bool = false
var _connected_paths: Array[Path3D] = []


func _ready() -> void:
	if not child_entered_tree.is_connected(_on_child_entered):
		child_entered_tree.connect(_on_child_entered)
	_hook_all_paths()
	_apply_csg_defaults_to_children()
	call_deferred("rebuild_junctions")


func _on_child_entered(node: Node) -> void:
	if node is Path3D:
		_hook_path(node as Path3D)
		_queue_rebuild()
	elif node is CSGPolygon3D:
		_apply_defaults_to_csg(node as CSGPolygon3D)
		_queue_rebuild()


func _apply_csg_defaults_to_children() -> void:
	if not auto_apply_defaults_to_new_csg:
		return
	for ch in get_children():
		if ch is CSGPolygon3D:
			_apply_defaults_to_csg(ch as CSGPolygon3D)


func _apply_defaults_to_csg(csg: CSGPolygon3D) -> void:
	if csg == null or not auto_apply_defaults_to_new_csg:
		return
	if csg.material == null and default_sidepath_material != null:
		csg.material = default_sidepath_material
	if csg.mode != CSGPolygon3D.MODE_PATH:
		csg.mode = CSGPolygon3D.MODE_PATH
	if not csg.path_continuous_u:
		csg.path_continuous_u = true
	if absf(csg.path_u_distance - default_path_u_distance) > 0.001:
		csg.path_u_distance = default_path_u_distance
	if absf(csg.path_interval - default_path_interval) > 0.001:
		csg.path_interval = default_path_interval
	if csg.path_rotation != CSGPolygon3D.PATH_ROTATION_PATH_FOLLOW:
		csg.path_rotation = CSGPolygon3D.PATH_ROTATION_PATH_FOLLOW
	if not csg.path_rotation_accurate:
		csg.path_rotation_accurate = true
	if not csg.path_local:
		csg.path_local = true
	if not csg.use_collision:
		csg.use_collision = true


func _hook_all_paths() -> void:
	for ch in get_children():
		if ch is Path3D:
			_hook_path(ch as Path3D)


func _hook_path(p: Path3D) -> void:
	if p == null or p in _connected_paths:
		return
	_connected_paths.append(p)
	if not p.curve_changed.is_connected(_queue_rebuild):
		p.curve_changed.connect(_queue_rebuild)


func _queue_rebuild() -> void:
	if _is_rebuilding or _rebuild_queued or not is_inside_tree():
		return
	_rebuild_queued = true
	call_deferred("rebuild_junctions")


func rebuild_junctions() -> void:
	_rebuild_queued = false
	if _is_rebuilding or not is_inside_tree():
		return

	_is_rebuilding = true
	_hook_all_paths()

	var paths: Array[Path3D] = []
	var road_mat: Material = null
	for ch in get_children():
		if ch is Path3D and (ch as Path3D).curve != null and (ch as Path3D).curve.point_count >= 2:
			paths.append(ch as Path3D)
		elif ch is CSGPolygon3D and road_mat == null:
			road_mat = (ch as CSGPolygon3D).material

	# 1. Snap nearby endpoints onto target curves to eliminate gaps/disconnected ends
	if auto_snap_endpoints and paths.size() >= 2:
		_snap_path_endpoints(paths)

	# 2. Detect 2-way, 3-way, and 4-way junctions and build rounded corner fillets
	var junctions := _collect_junctions(paths)
	_build_fillet_mesh(junctions, road_mat)

	_is_rebuilding = false


func _snap_path_endpoints(paths: Array[Path3D]) -> void:
	for p: Path3D in paths:
		var c := p.curve
		var count := c.point_count
		if count < 2:
			continue
		for end_idx: int in [0, count - 1]:
			var wp: Vector3 = p.to_global(c.get_point_position(end_idx))
			var best_dist: float = junction_snap_radius
			var best_wp: Vector3 = wp
			var found := false

			for other: Path3D in paths:
				if other == p or other.curve.get_baked_length() < 0.5:
					continue
				var local_in_other := other.to_local(wp)
				var offset := other.curve.get_closest_offset(local_in_other)
				var snapped_other := other.to_global(other.curve.sample_baked(offset))
				var d := Vector2(wp.x - snapped_other.x, wp.z - snapped_other.z).length()
				if d < best_dist:
					best_dist = d
					best_wp = snapped_other
					found = true

			if found and wp.distance_to(best_wp) > 0.05:
				c.set_point_position(end_idx, p.to_local(best_wp))


func _collect_junctions(paths: Array[Path3D]) -> Array[Dictionary]:
	# Gather all meeting points (endpoint-to-endpoint or endpoint-to-midcurve)
	var hubs: Array[Dictionary] = []

	for p: Path3D in paths:
		var c := p.curve
		var count := c.point_count
		var total_len := c.get_baked_length()
		if count < 2 or total_len < 0.5:
			continue

		for end_idx: int in [0, count - 1]:
			var wp: Vector3 = p.to_global(c.get_point_position(end_idx))
			var out_dir: Vector3
			if end_idx == 0:
				out_dir = (p.to_global(c.sample_baked(minf(2.0, total_len))) - wp)
			else:
				out_dir = (p.to_global(c.sample_baked(maxf(0.0, total_len - 2.0))) - wp)
			out_dir.y = 0.0
			if out_dir.length_squared() < 0.0001:
				continue
			out_dir = out_dir.normalized()

			# Check if this endpoint meets another path
			for other: Path3D in paths:
				if other == p or other.curve.get_baked_length() < 0.5:
					continue
				var other_len := other.curve.get_baked_length()
				var off := other.curve.get_closest_offset(other.to_local(wp))
				var hit_wp := other.to_global(other.curve.sample_baked(off))
				if Vector2(wp.x - hit_wp.x, wp.z - hit_wp.z).length() <= 1.5:
					var hub := _get_or_create_hub(hubs, hit_wp)
					_add_ray_to_hub(hub, out_dir)

					# Add outgoing ray(s) from the target curve at off
					if off > 1.5:
						var dir_back := (other.to_global(other.curve.sample_baked(maxf(0.0, off - 2.0))) - hit_wp)
						dir_back.y = 0.0
						if dir_back.length_squared() > 0.0001:
							_add_ray_to_hub(hub, dir_back.normalized())
					if off < other_len - 1.5:
						var dir_fwd := (other.to_global(other.curve.sample_baked(minf(other_len, off + 2.0))) - hit_wp)
						dir_fwd.y = 0.0
						if dir_fwd.length_squared() > 0.0001:
							_add_ray_to_hub(hub, dir_fwd.normalized())

	return hubs


func _get_or_create_hub(hubs: Array[Dictionary], pos: Vector3) -> Dictionary:
	for h: Dictionary in hubs:
		var hp: Vector3 = h["pos"]
		if Vector2(hp.x - pos.x, hp.z - pos.z).length() < 2.0:
			return h
	var new_hub := {"pos": pos, "rays": [] as Array[Vector3]}
	hubs.append(new_hub)
	return new_hub


func _add_ray_to_hub(hub: Dictionary, dir: Vector3) -> void:
	var rays: Array[Vector3] = hub["rays"]
	for r: Vector3 in rays:
		if r.dot(dir) > 0.96:
			return
	rays.append(dir)


func _build_fillet_mesh(junctions: Array[Dictionary], road_mat: Material) -> void:
	var mi := get_node_or_null("JunctionFillets") as MeshInstance3D
	if mi == null:
		mi = MeshInstance3D.new()
		mi.name = "JunctionFillets"
		add_child(mi)

	var body := mi.get_node_or_null("StaticBody3D") as StaticBody3D
	if body == null:
		body = StaticBody3D.new()
		body.name = "StaticBody3D"
		mi.add_child(body)
	var col := body.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if col == null:
		col = CollisionShape3D.new()
		col.name = "CollisionShape3D"
		body.add_child(col)

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var has_geo := false

	for hub: Dictionary in junctions:
		var rays: Array[Vector3] = hub["rays"]
		if rays.size() < 2:
			continue
		rays.sort_custom(func(a: Vector3, b: Vector3) -> bool:
			return atan2(a.z, a.x) < atan2(b.z, b.x)
		)
		var center_local := to_local(hub["pos"] as Vector3)

		for i in range(rays.size()):
			var d1: Vector3 = rays[i]
			var d2: Vector3 = rays[(i + 1) % rays.size()]
			var angle := d1.angle_to(d2)
			# Only build corner fillets for turns/branches between 25 deg and 155 deg
			if angle < deg_to_rad(25.0) or angle > deg_to_rad(155.0):
				continue
			if _emit_corner_fillet(st, center_local, d1, d2):
				has_geo = true

	if has_geo:
		st.generate_normals()
		st.generate_tangents()
		var mesh := st.commit()
		mi.mesh = mesh
		mi.material_override = road_mat if road_mat != null else default_sidepath_material
		col.shape = mesh.create_trimesh_shape()
	else:
		mi.mesh = null
		col.shape = null


func _emit_corner_fillet(st: SurfaceTool, center: Vector3, d1: Vector3, d2: Vector3) -> bool:
	# Right-hand perpendiculars pointing into the inner corner wedge between d1 and d2
	var cross_y := d1.x * d2.z - d1.z * d2.x
	var sign_w := 1.0 if cross_y >= 0.0 else -1.0
	var n1 := Vector3(-d1.z, 0.0, d1.x) * sign_w
	var n2 := Vector3(d2.z, 0.0, -d2.x) * sign_w

	# Intersection of the two inner road edges (offset by road_half_width)
	var p1_edge := center + n1 * road_half_width
	var p2_edge := center + n2 * road_half_width

	var denom := d1.x * d2.z - d1.z * d2.x
	if absf(denom) < 0.001:
		return false
	var diff := p2_edge - p1_edge
	var t1 := (diff.x * d2.z - diff.z * d2.x) / denom
	var corner_pt := p1_edge + d1 * t1

	var start_pt := corner_pt + d1 * fillet_radius
	var end_pt := corner_pt + d2 * fillet_radius

	var up := Vector3(0.0, road_thickness, 0.0)
	var prev_arc := start_pt

	for s in range(1, fillet_segments + 1):
		var t := float(s) / float(fillet_segments)
		var omt := 1.0 - t
		var arc_pt := omt * omt * start_pt + 2.0 * omt * t * corner_pt + t * t * end_pt

		# Top deck triangle (corner_pt -> prev_arc -> arc_pt)
		_add_tri(st, corner_pt + up, prev_arc + up, arc_pt + up)
		# Outer rounded curb vertical wall
		_add_quad(st, prev_arc, prev_arc + up, arc_pt + up, arc_pt)

		prev_arc = arc_pt

	return true


func _add_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	var n := (b - a).cross(c - a)
	if n.y >= 0.0:
		_emit_uv_vertex(st, a); _emit_uv_vertex(st, b); _emit_uv_vertex(st, c)
	else:
		_emit_uv_vertex(st, a); _emit_uv_vertex(st, c); _emit_uv_vertex(st, b)


func _add_quad(st: SurfaceTool, p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3) -> void:
	_emit_uv_vertex(st, p0); _emit_uv_vertex(st, p1); _emit_uv_vertex(st, p2)
	_emit_uv_vertex(st, p0); _emit_uv_vertex(st, p2); _emit_uv_vertex(st, p3)


func _emit_uv_vertex(st: SurfaceTool, p: Vector3) -> void:
	st.set_uv(Vector2(p.x * 0.4, p.z * 0.4))
	st.add_vertex(p)
