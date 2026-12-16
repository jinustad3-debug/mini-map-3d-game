@tool
extends Path3D

## Automatically snaps newly added Path3D points onto Terrain3D + surface_offset,
## clamps moved points so they never sink below Terrain3D, and computes smooth
## rounded Bezier in/out handles along bends.
@export_group("Terrain Grounding")
@export var keep_above_terrain: bool = true
@export var snap_new_points_to_terrain: bool = true
@export var surface_offset: float = 0.12
@export var snap_all_now: bool = false:
	set(v):
		snap_all_now = false
		if is_inside_tree():
			_process_curve_points(true)

@export_group("Smooth Curve Handles")
@export var auto_smooth_handles: bool = true:
	set(v):
		auto_smooth_handles = v
		if is_inside_tree() and auto_smooth_handles:
			_process_curve_points(false)

@export_range(0.1, 0.45, 0.02) var curve_smoothness: float = 0.38:
	set(v):
		curve_smoothness = v
		if is_inside_tree() and auto_smooth_handles:
			_process_curve_points(false)

@export_range(0.2, 2.0, 0.1) var curve_bake_interval: float = 0.5:
	set(v):
		curve_bake_interval = v
		if is_inside_tree() and curve != null:
			curve.bake_interval = curve_bake_interval

var _is_updating: bool = false
var _last_points: PackedVector3Array = PackedVector3Array()
const DEFAULT_SIDEPATH_MATERIAL := preload("res://materials/M_sidepath.tres")


func _ready() -> void:
	if curve != null:
		_snapshot_points()
		curve.bake_interval = curve_bake_interval
	if not curve_changed.is_connected(_on_curve_changed):
		curve_changed.connect(_on_curve_changed)
	if Engine.is_editor_hint():
		call_deferred("_process_curve_points", false)


func _snapshot_points() -> void:
	_last_points.clear()
	if curve == null:
		return
	for i in range(curve.point_count):
		_last_points.append(curve.get_point_position(i))


func _on_curve_changed() -> void:
	if _is_updating or not is_inside_tree():
		return
	call_deferred("_process_curve_points", false)


func _find_terrain() -> Node:
	if not is_inside_tree():
		return null
	var footpath_node := get_parent()
	if footpath_node != null and footpath_node.get_parent() != null:
		var t := footpath_node.get_parent().get_node_or_null("Terrain3D")
		if t != null:
			return t
	var root := get_tree().edited_scene_root if Engine.is_editor_hint() else get_tree().current_scene
	if root != null:
		return root.get_node_or_null("Terrain3D")
	return null


func _process_curve_points(force_snap_all: bool) -> void:
	if _is_updating or not is_inside_tree() or curve == null:
		return

	_is_updating = true
	var changed := false
	var cur_count := curve.point_count

	if absf(curve.bake_interval - curve_bake_interval) > 0.01:
		curve.bake_interval = curve_bake_interval
		changed = true

	# Keep sibling CSGPolygon3D aligned 1:1 with Path3D and ensure default PBR material/UVs
	var footpath_node := get_parent()
	if footpath_node != null:
		var csg := footpath_node.get_node_or_null("CSGPolygon3D") as CSGPolygon3D
		if csg != null:
			if csg.position.length_squared() > 0.0001:
				csg.position = Vector3.ZERO
			if csg.material == null:
				csg.material = DEFAULT_SIDEPATH_MATERIAL
			if csg.mode != CSGPolygon3D.MODE_PATH:
				csg.mode = CSGPolygon3D.MODE_PATH
			if not csg.path_continuous_u:
				csg.path_continuous_u = true
			if not csg.path_rotation_accurate:
				csg.path_rotation_accurate = true
			if not csg.path_local:
				csg.path_local = true
			if not csg.use_collision:
				csg.use_collision = true

	# 1. Terrain grounding for new/underground points (supports end-append and mid-segment insert)
	if keep_above_terrain:
		var terrain := _find_terrain()
		var data = terrain.get("data") if terrain != null else null
		if data != null and data.has_method("get_height"):
			var points_added := cur_count > _last_points.size()
			for i in range(cur_count):
				var local_pos: Vector3 = curve.get_point_position(i)
				var world_pos: Vector3 = to_global(local_pos)
				var h: float = data.get_height(world_pos)
				if is_nan(h) or absf(h) >= 10000.0:
					continue

				var min_world_y: float = h + surface_offset
				var is_new_point := points_added and snap_new_points_to_terrain and _is_newly_inserted_point(local_pos)

				if force_snap_all or is_new_point:
					if absf(world_pos.y - min_world_y) > 0.01:
						world_pos.y = min_world_y
						curve.set_point_position(i, to_local(world_pos))
						changed = true
				elif world_pos.y < min_world_y:
					world_pos.y = min_world_y
					curve.set_point_position(i, to_local(world_pos))
					changed = true

	# 2. Smooth rounded Bezier handles without vertical terrain-dipping overshoot
	if auto_smooth_handles and cur_count >= 2:
		for i in range(cur_count):
			var cur_pos: Vector3 = curve.get_point_position(i)
			var target_in := Vector3.ZERO
			var target_out := Vector3.ZERO

			if cur_count >= 3 and i > 0 and i < cur_count - 1:
				var prev_pos: Vector3 = curve.get_point_position(i - 1)
				var next_pos: Vector3 = curve.get_point_position(i + 1)
				var h_span := Vector3(next_pos.x - prev_pos.x, 0.0, next_pos.z - prev_pos.z)
				if h_span.length_squared() > 0.0001:
					var h_tan := h_span.normalized()
					var d_in_xz := Vector2(cur_pos.x - prev_pos.x, cur_pos.z - prev_pos.z).length()
					var d_out_xz := Vector2(next_pos.x - cur_pos.x, next_pos.z - cur_pos.z).length()
					var safe_len := minf(d_in_xz, d_out_xz) * curve_smoothness
					target_in = -h_tan * safe_len
					target_out = h_tan * safe_len
					# Keep vertical handle slope gentle and proportional to each segment so curves don't dip into terrain
					target_in.y = (prev_pos.y - cur_pos.y) * clampf(curve_smoothness * 0.6, 0.1, 0.3)
					target_out.y = (next_pos.y - cur_pos.y) * clampf(curve_smoothness * 0.6, 0.1, 0.3)
			elif cur_count >= 3 and i == 0:
				var next_pos: Vector3 = curve.get_point_position(1)
				var dir := next_pos - cur_pos
				if dir.length_squared() > 0.0001:
					target_out = dir * (curve_smoothness * 0.35)
			elif cur_count >= 3 and i == cur_count - 1:
				var prev_pos: Vector3 = curve.get_point_position(cur_count - 2)
				var dir := prev_pos - cur_pos
				if dir.length_squared() > 0.0001:
					target_in = dir * (curve_smoothness * 0.35)

			if curve.get_point_in(i).distance_squared_to(target_in) > 0.0004:
				curve.set_point_in(i, target_in)
			if curve.get_point_out(i).distance_squared_to(target_out) > 0.0004:
				curve.set_point_out(i, target_out)

	_snapshot_points()
	_is_updating = false


func _is_newly_inserted_point(pos: Vector3) -> bool:
	for old_pos in _last_points:
		if Vector2(old_pos.x - pos.x, old_pos.z - pos.z).length_squared() < 0.01:
			return false
	return true
