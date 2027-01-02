@tool
extends Node3D

## @tool MultiMesh crash-barrier placer using the EXACT reference node "676767"
## (res://1234/highway_fence.glb::Cube_0/Object_4, scale 1.02, length axis Z, rail face +X).
## Bakes visible barriers under GeneratedBarriers_RP002_006 so they display directly
## in the Godot Editor viewport AND save into node_3d.tscn (with owner = edited_scene_root).
## Places barriers along BOTH sides (just outside the white edge line on the 2.0m shoulder)
## of RoadManager/Road_001 RP_002..RP_006 without altering RoadNetwork, textures, or UVs.

@export var auto_spawn_enabled: bool = false
@export var reference_node_name: String = "676767"
@export var road_container_path: NodePath = NodePath("../Road_001")
@export var target_rp_names: Array[String] = ["RP_002", "RP_003", "RP_004", "RP_005", "RP_006"]
@export var shoulder_extra_offset: float = 1.05
@export var post_embed_depth: float = 0.08
@export var min_same_side_spacing: float = 3.2
@export var add_collision: bool = true
@export var saved_multimesh_path: String = "res://generated/road001_barriers_mm.tres"
@export var rebuild_now: bool = false:
	set(v):
		rebuild_now = false
		if auto_spawn_enabled and is_inside_tree():
			build_barriers(true)

var source_path: String = ""
var segment_length: float = 0.0
var barrier_scale: Vector3 = Vector3.ONE
var total_instances: int = 0
var segment_stats: Array[Dictionary] = []
var skipped_overlaps: int = 0
var missing_curves: Array[String] = []
var max_gap_left: float = 0.0
var max_gap_right: float = 0.0
var multimesh_node: MultiMeshInstance3D = null
var collision_body: StaticBody3D = null


func _ready() -> void:
	var existing_group := get_node_or_null("GeneratedBarriers_RP002_006")
	var existing_mmi := (
		existing_group.get_node_or_null("Road001Barriers_MMI") as MultiMeshInstance3D
		if existing_group != null
		else null
	)
	if existing_mmi != null and existing_mmi.multimesh != null and existing_mmi.multimesh.instance_count > 0:
		multimesh_node = existing_mmi
		total_instances = existing_mmi.multimesh.instance_count
		# Ensure runtime collision exists without modifying saved editor visuals
		if not Engine.is_editor_hint() and add_collision:
			_ensure_collision_from_multimesh(existing_mmi)
		return
	if not auto_spawn_enabled:
		return
	build_barriers(Engine.is_editor_hint())


func build_barriers(save_resource: bool = false) -> void:
	segment_stats.clear()
	missing_curves.clear()
	total_instances = 0
	skipped_overlaps = 0
	max_gap_left = 0.0
	max_gap_right = 0.0

	var scene_root: Node = _find_scene_root()
	if scene_root == null:
		return

	var ref_node: Node3D = _find_node_by_name(scene_root, reference_node_name) as Node3D
	if ref_node == null:
		push_warning("[RoadBarrierPlacer] Reference node '%s' not found." % reference_node_name)
		return
	source_path = _rel_path(ref_node, scene_root)

	var ref_mesh_node: MeshInstance3D = _find_first_mesh_instance(ref_node)
	if ref_mesh_node == null or ref_mesh_node.mesh == null:
		push_warning("[RoadBarrierPlacer] No MeshInstance3D found under '%s'." % reference_node_name)
		return

	var ref_mesh: Mesh = ref_mesh_node.mesh
	var ref_mat: Material = ref_mesh_node.get_active_material(0)
	if ref_mat == null and ref_mesh.get_surface_count() > 0:
		ref_mat = ref_mesh.surface_get_material(0)

	barrier_scale = ref_node.scale
	var local_aabb: AABB = ref_mesh.get_aabb()
	segment_length = local_aabb.size.z * barrier_scale.z
	var min_y_scaled: float = local_aabb.position.y * barrier_scale.y
	var y_lift: float = -min_y_scaled - post_embed_depth
	var col_size := Vector3(
		local_aabb.size.x * barrier_scale.x,
		local_aabb.size.y * barrier_scale.y,
		local_aabb.size.z * barrier_scale.z
	)
	var col_center_local: Vector3 = local_aabb.get_center() * barrier_scale

	var road_container: Node3D = get_node_or_null(road_container_path) as Node3D
	if road_container == null:
		road_container = scene_root.get_node_or_null("RoadManager/Road_001") as Node3D
	if road_container == null:
		missing_curves.append("RoadManager/Road_001")
		return

	var terrain: Node = scene_root.get_node_or_null("Terrain3D")
	var terrain_data: Object = terrain.get("data") if (terrain != null and terrain.is_inside_tree()) else null

	var pairs: Array[Dictionary] = _collect_target_segments(road_container)
	if pairs.is_empty():
		missing_curves.append("No connected RP pairs found for " + str(target_rp_names))
		return

	var all_xforms: Array[Transform3D] = []
	var placed_left: Array[Vector3] = []
	var placed_right: Array[Vector3] = []
	var placer_inv: Transform3D = global_transform.affine_inverse() if is_inside_tree() else Transform3D.IDENTITY

	for pair in pairs:
		var seg_label: String = str(pair["label"])
		var rp_start: Node3D = pair["start"] as Node3D
		var rp_end: Node3D = pair["end"] as Node3D
		var curve: Curve3D = _build_segment_curve(rp_start, rp_end)
		if curve == null or curve.get_baked_length() < 0.5:
			missing_curves.append(seg_label)
			continue

		var baked_len: float = curve.get_baked_length()
		var lanes_arr = rp_start.get("lanes")
		var num_lanes: int = (lanes_arr as Array).size() if lanes_arr != null else 4
		var lw: float = float(rp_start.get("lane_width")) if rp_start.get("lane_width") != null else 4.0
		var half_carriageway: float = float(num_lanes) * lw * 0.5
		var lateral_offset: float = half_carriageway + shoulder_extra_offset

		var step: float = maxf(segment_length, 1.0)
		var count: int = maxi(1, int(ceil(baked_len / step)))
		var seg_left: int = 0
		var seg_right: int = 0
		var prev_l := Vector3.ZERO
		var has_prev_l := false
		var prev_r := Vector3.ZERO
		var has_prev_r := false

		for i in range(count):
			var dist: float = (float(i) + 0.5) * (baked_len / float(count))
			var p: Vector3 = curve.sample_baked(dist, true)
			var p_prev: Vector3 = curve.sample_baked(maxf(0.0, dist - 0.6), true)
			var p_next: Vector3 = curve.sample_baked(minf(baked_len, dist + 0.6), true)
			var tangent: Vector3 = p_next - p_prev
			tangent.y = 0.0
			if tangent.length_squared() < 0.0001:
				continue
			tangent = tangent.normalized()
			var right_dir: Vector3 = tangent.cross(Vector3.UP).normalized()

			# LEFT shoulder (-right_dir): W-beam rail (+X) faces INWARD (+right_dir)
			var pos_l: Vector3 = p - right_dir * lateral_offset
			pos_l.y = _sample_ground_y(pos_l, p.y, terrain_data) + y_lift
			if _can_place(pos_l, placed_left):
				if has_prev_l:
					max_gap_left = maxf(max_gap_left, maxf(0.0, pos_l.distance_to(prev_l) - segment_length))
				prev_l = pos_l
				has_prev_l = true
				placed_left.append(pos_l)
				var basis_l := Basis(right_dir, Vector3.UP, tangent).scaled(barrier_scale)
				all_xforms.append(placer_inv * Transform3D(basis_l, pos_l))
				seg_left += 1
			else:
				skipped_overlaps += 1

			# RIGHT shoulder (+right_dir): flip 180 deg so W-beam rail (+X) faces INWARD (-right_dir)
			var pos_r: Vector3 = p + right_dir * lateral_offset
			pos_r.y = _sample_ground_y(pos_r, p.y, terrain_data) + y_lift
			if _can_place(pos_r, placed_right):
				if has_prev_r:
					max_gap_right = maxf(max_gap_right, maxf(0.0, pos_r.distance_to(prev_r) - segment_length))
				prev_r = pos_r
				has_prev_r = true
				placed_right.append(pos_r)
				var basis_r := Basis(-right_dir, Vector3.UP, -tangent).scaled(barrier_scale)
				all_xforms.append(placer_inv * Transform3D(basis_r, pos_r))
				seg_right += 1
			else:
				skipped_overlaps += 1

		segment_stats.append({
			"segment": seg_label,
			"length_m": snappedf(baked_len, 0.1),
			"lateral_offset_m": snappedf(lateral_offset, 0.01),
			"left": seg_left,
			"right": seg_right,
		})

	total_instances = all_xforms.size()

	var old_group := get_node_or_null("GeneratedBarriers_RP002_006")
	if old_group != null:
		remove_child(old_group)
		old_group.queue_free()
	var old_col := get_node_or_null("Road001Barriers_Collision")
	if old_col != null:
		remove_child(old_col)
		old_col.queue_free()

	if all_xforms.is_empty():
		return

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = ref_mesh
	mm.instance_count = total_instances
	var buf := PackedFloat32Array()
	buf.resize(total_instances * 12)
	for i in range(total_instances):
		var xf: Transform3D = all_xforms[i]
		var b: Basis = xf.basis
		var o: Vector3 = xf.origin
		var idx: int = i * 12
		buf[idx + 0] = b.x.x
		buf[idx + 1] = b.y.x
		buf[idx + 2] = b.z.x
		buf[idx + 3] = o.x
		buf[idx + 4] = b.x.y
		buf[idx + 5] = b.y.y
		buf[idx + 6] = b.z.y
		buf[idx + 7] = o.y
		buf[idx + 8] = b.x.z
		buf[idx + 9] = b.y.z
		buf[idx + 10] = b.z.z
		buf[idx + 11] = o.z
	mm.buffer = buf

	if save_resource:
		DirAccess.make_dir_recursive_absolute(saved_multimesh_path.get_base_dir())
		var err: Error = ResourceSaver.save(mm, saved_multimesh_path)
		if err == OK:
			mm.take_over_path(saved_multimesh_path)

	var group := Node3D.new()
	group.name = "GeneratedBarriers_RP002_006"
	group.visible = true
	add_child(group)

	multimesh_node = MultiMeshInstance3D.new()
	multimesh_node.name = "Road001Barriers_MMI"
	multimesh_node.visible = true
	multimesh_node.multimesh = mm
	if ref_mat != null:
		multimesh_node.material_override = ref_mat
	multimesh_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	group.add_child(multimesh_node)

	if Engine.is_editor_hint() and get_tree().edited_scene_root != null:
		group.owner = get_tree().edited_scene_root
		multimesh_node.owner = get_tree().edited_scene_root

	if not Engine.is_editor_hint() and add_collision:
		_build_collision_from_xforms(all_xforms, col_size, col_center_local)


func _ensure_collision_from_multimesh(mmi: MultiMeshInstance3D) -> void:
	var old_col := get_node_or_null("Road001Barriers_Collision")
	if old_col != null:
		return
	var scene_root: Node = _find_scene_root()
	var ref_node: Node3D = _find_node_by_name(scene_root, reference_node_name) as Node3D if scene_root != null else null
	var ref_scale: Vector3 = ref_node.scale if ref_node != null else Vector3(1.02, 1.02, 1.02)
	var mesh: Mesh = mmi.multimesh.mesh
	if mesh == null:
		return
	var local_aabb: AABB = mesh.get_aabb()
	var col_size := Vector3(
		local_aabb.size.x * ref_scale.x,
		local_aabb.size.y * ref_scale.y,
		local_aabb.size.z * ref_scale.z
	)
	var col_center_local: Vector3 = local_aabb.get_center() * ref_scale
	var xforms: Array[Transform3D] = []
	var cnt: int = mmi.multimesh.instance_count
	var col_cnt: int = int(mmi.get_meta("base_instance_count", cnt))
	col_cnt = clampi(col_cnt, 0, cnt)
	var buf: PackedFloat32Array = mmi.multimesh.buffer
	if buf.size() == cnt * 12 and col_cnt > 0:
		var has_nonzero := false
		for k in range(mini(buf.size(), 24)):
			if absf(buf[k]) > 0.0001:
				has_nonzero = true
				break
		if has_nonzero:
			for i in range(col_cnt):
				var idx: int = i * 12
				var b := Basis(
					Vector3(buf[idx + 0], buf[idx + 4], buf[idx + 8]),
					Vector3(buf[idx + 1], buf[idx + 5], buf[idx + 9]),
					Vector3(buf[idx + 2], buf[idx + 6], buf[idx + 10])
				)
				var o := Vector3(buf[idx + 3], buf[idx + 7], buf[idx + 11])
				xforms.append(Transform3D(b, o))
			_build_collision_from_xforms(xforms, col_size, col_center_local)
			return
	# Fallback for live GPU renderer or empty headless buffer
	var first_t: Transform3D = mmi.multimesh.get_instance_transform(0) if col_cnt > 0 else Transform3D.IDENTITY
	if col_cnt > 1 and first_t.origin.is_zero_approx() and mmi.multimesh.get_instance_transform(1).origin.is_zero_approx():
		build_barriers(false)
		return
	for i in range(col_cnt):
		xforms.append(mmi.multimesh.get_instance_transform(i))
	_build_collision_from_xforms(xforms, col_size, col_center_local)


func _build_collision_from_xforms(all_xforms: Array[Transform3D], col_size: Vector3, col_center_local: Vector3) -> void:
	collision_body = StaticBody3D.new()
	collision_body.name = "Road001Barriers_Collision"
	collision_body.collision_layer = 1
	collision_body.collision_mask = 1
	var shared_box := BoxShape3D.new()
	shared_box.size = col_size
	for xf in all_xforms:
		var cs := CollisionShape3D.new()
		cs.shape = shared_box
		var ortho_basis := Basis(
			xf.basis.x.normalized(),
			xf.basis.y.normalized(),
			xf.basis.z.normalized()
		)
		cs.transform = Transform3D(ortho_basis, xf.origin + ortho_basis * col_center_local)
		collision_body.add_child(cs)
	add_child(collision_body)


func _collect_target_segments(road_container: Node3D) -> Array[Dictionary]:
	var pairs: Array[Dictionary] = []
	var seen_keys: Dictionary = {}
	for raw_name in target_rp_names:
		var norm: String = raw_name.replace("/", "_")
		var rp: Node3D = road_container.get_node_or_null(norm) as Node3D
		if rp == null:
			rp = road_container.get_node_or_null(raw_name) as Node3D
		if rp == null:
			missing_curves.append(raw_name)
			continue
		var nxt_path: NodePath = rp.get("next_pt_init") if rp.get("next_pt_init") != null else NodePath("")
		if not nxt_path.is_empty():
			var nxt: Node3D = rp.get_node_or_null(nxt_path) as Node3D
			if nxt != null:
				var key: String = str(rp.name) + "->" + str(nxt.name)
				if not seen_keys.has(key):
					seen_keys[key] = true
					pairs.append({
						"label": str(rp.name) + " -> " + str(nxt.name),
						"start": rp,
						"end": nxt,
					})
	return pairs


func _build_segment_curve(rp_start: Node3D, rp_end: Node3D) -> Curve3D:
	var curve := Curve3D.new()
	curve.bake_interval = 0.5
	var p0: Vector3 = rp_start.global_position
	var p1: Vector3 = rp_end.global_position
	var start_mag: float = float(rp_start.get("next_mag")) if rp_start.get("next_mag") != null else 20.0
	var end_mag: float = float(rp_end.get("prior_mag")) if rp_end.get("prior_mag") != null else 20.0
	var out0: Vector3 = rp_start.global_transform.basis.z.normalized() * start_mag
	var in1: Vector3 = rp_end.global_transform.basis.z.normalized() * -end_mag
	curve.add_point(p0, Vector3.ZERO, out0)
	curve.add_point(p1, in1, Vector3.ZERO)
	return curve


func _sample_ground_y(pos_world: Vector3, road_y: float, terrain_data: Object) -> float:
	if terrain_data != null and terrain_data.has_method("get_height"):
		var th: float = float(terrain_data.call("get_height", pos_world))
		if not is_nan(th) and not is_inf(th) and th > road_y and (th - road_y) < 1.5:
			return th
	return road_y


func _can_place(pos: Vector3, existing: Array[Vector3]) -> bool:
	var min_sq: float = min_same_side_spacing * min_same_side_spacing
	for e in existing:
		var dx: float = pos.x - e.x
		var dz: float = pos.z - e.z
		if (dx * dx + dz * dz) < min_sq:
			return false
	return true


func _find_scene_root() -> Node:
	var p: Node = self
	while p.get_parent() != null and p.get_parent() != get_tree().root:
		p = p.get_parent()
	return p


func _find_node_by_name(node: Node, target: String) -> Node:
	if str(node.name) == target:
		return node
	for ch in node.get_children():
		var res := _find_node_by_name(ch, target)
		if res != null:
			return res
	return null


func _find_first_mesh_instance(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node as MeshInstance3D
	for ch in node.get_children():
		var res := _find_first_mesh_instance(ch)
		if res != null:
			return res
	return null


func _rel_path(node: Node, root: Node) -> String:
	var parts: Array[String] = []
	var p: Node = node
	while p != null and p != root:
		parts.push_front(str(p.name))
		p = p.get_parent()
	return str(root.name) + "/" + "/".join(parts)
