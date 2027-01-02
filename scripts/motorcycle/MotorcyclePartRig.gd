class_name MotorcyclePartRig
extends RefCounted

## Separates the existing Sports Bike GLB (res://1234/sports_bike.glb) geometry
## into real articulating pivot nodes inside the existing "Sports Bike" node
## WITHOUT replacing or importing another motorcycle model.
##
## Sports Bike local space (uniform scale 1.515 applied inside BikeModel):
##   Forward = +Z, Up = +Y, Left = +X, Right = -X
##   Front Wheel center = (0.0, 0.449,  1.103), radius = 0.449m
##   Rear  Wheel center = (0.0, 0.479, -1.129), radius = 0.4795m
##   Steering stem top  = (0.0, 1.385,  0.685), rake   = atan2(0.418, 0.936) (~24.06 deg)

const FRONT_WHEEL_POS := Vector3(0.0, 0.449, 1.103)
const REAR_WHEEL_POS := Vector3(0.0, 0.479, -1.129)
const FRONT_WHEEL_RADIUS := 0.449
const REAR_WHEEL_RADIUS := 0.4795
const STEERING_STEM_POS := Vector3(0.0, 1.385, 0.685)
const SEAT_POS := Vector3(0.0, 1.265, -0.08)
const LEFT_GRIP_POS := Vector3(0.415, 1.430, 0.555)
const RIGHT_GRIP_POS := Vector3(-0.415, 1.430, 0.555)
const LEFT_FOOTPEG_POS := Vector3(0.360, 0.530, -0.395)
const RIGHT_FOOTPEG_POS := Vector3(-0.360, 0.530, -0.395)
const WHEELBASE := 2.232 # 1.103 - (-1.129)

enum PartGroup {
	CHASSIS,
	FRONT_STEERING,
	FRONT_WHEEL,
	REAR_WHEEL,
}

class RigResult:
	var chassis_pivot: Node3D = null
	var steering_pivot: Node3D = null
	var front_wheel_pivot: Node3D = null
	var rear_wheel_pivot: Node3D = null
	var seat_marker: Marker3D = null
	var left_grip_marker: Marker3D = null
	var right_grip_marker: Marker3D = null
	var left_footpeg_marker: Marker3D = null
	var right_footpeg_marker: Marker3D = null
	var mount_stand_left: Marker3D = null
	var mount_stand_right: Marker3D = null
	var rake_angle_rad: float = 0.0
	var front_wheel_tris: int = 0
	var rear_wheel_tris: int = 0
	var steering_tris: int = 0
	var chassis_tris: int = 0


static func build_rig(bike_root: Node3D, bike_model: Node3D) -> RigResult:
	var res := RigResult.new()
	if bike_root == null or bike_model == null:
		return res

	# Compute exact fork rake angle from top triple clamp to front wheel axle.
	var stem_to_axle := FRONT_WHEEL_POS - STEERING_STEM_POS
	res.rake_angle_rad = atan2(stem_to_axle.z, -stem_to_axle.y) # ~+0.420 rad (~24.06 deg)

	# Create clean articulating pivot hierarchy inside "Sports Bike".
	var chassis_pivot := Node3D.new()
	chassis_pivot.name = "BikeChassisPivot"
	bike_root.add_child(chassis_pivot)
	res.chassis_pivot = chassis_pivot

	# FrontSteeringPivot sits at the real steering stem top with local +Y aligned to the fork rake.
	# Rotating around local +Y steers fork, triple clamp, handlebars, grips, calipers, fender & front wheel.
	var steering_pivot := Node3D.new()
	steering_pivot.name = "FrontSteeringPivot"
	steering_pivot.position = STEERING_STEM_POS
	steering_pivot.basis = Basis(Vector3.RIGHT, -res.rake_angle_rad)
	chassis_pivot.add_child(steering_pivot)
	res.steering_pivot = steering_pivot

	# FrontWheelPivot sits at the exact front axle inside FrontSteeringPivot,
	# with basis un-rotated back to bike-aligned axes so local +X is the true axle roll axis.
	var front_wheel_pivot := Node3D.new()
	front_wheel_pivot.name = "FrontWheelPivot"
	steering_pivot.add_child(front_wheel_pivot)
	front_wheel_pivot.position = steering_pivot.transform.affine_inverse() * FRONT_WHEEL_POS
	front_wheel_pivot.basis = Basis(Vector3.RIGHT, res.rake_angle_rad)
	res.front_wheel_pivot = front_wheel_pivot

	# RearWheelPivot sits at the exact rear axle inside BikeChassisPivot.
	var rear_wheel_pivot := Node3D.new()
	rear_wheel_pivot.name = "RearWheelPivot"
	rear_wheel_pivot.position = REAR_WHEEL_POS
	chassis_pivot.add_child(rear_wheel_pivot)
	res.rear_wheel_pivot = rear_wheel_pivot

	# Markers for rider seat, grips, footpegs, and mounting stand points.
	res.seat_marker = _make_marker("RiderSeat", SEAT_POS, chassis_pivot)
	res.seat_marker.rotation.y = PI # Henry faces -Z locally; PI aligns him with bike forward (+Z)
	res.left_footpeg_marker = _make_marker("LeftFootPeg", LEFT_FOOTPEG_POS, chassis_pivot)
	res.right_footpeg_marker = _make_marker("RightFootPeg", RIGHT_FOOTPEG_POS, chassis_pivot)
	res.mount_stand_left = _make_marker("MountStandLeft", Vector3(0.95, 0.0, -0.25), chassis_pivot)
	res.mount_stand_right = _make_marker("MountStandRight", Vector3(-0.95, 0.0, -0.25), chassis_pivot)

	# Grip markers live inside FrontSteeringPivot so hands follow handlebar turns dynamically!
	var inv_steer := steering_pivot.transform.affine_inverse()
	res.left_grip_marker = _make_marker("LeftGripPoint", inv_steer * LEFT_GRIP_POS, steering_pivot)
	res.right_grip_marker = _make_marker("RightGripPoint", inv_steer * RIGHT_GRIP_POS, steering_pivot)

	# Gather all MeshInstance3D nodes from the original BikeModel.
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(bike_model, meshes)

	var root_inv := bike_root.global_transform.affine_inverse()
	var steering_inv_local := steering_pivot.transform.affine_inverse()
	var fw_inv_local := (steering_pivot.transform * front_wheel_pivot.transform).affine_inverse()
	var rw_inv_local := rear_wheel_pivot.transform.affine_inverse()

	# Prepare per-part SurfaceTools / mesh builders per source mesh surface.
	for mi in meshes:
		if mi.mesh == null:
			continue
		var rel_to_root: Transform3D = root_inv * mi.global_transform
		var mi_name: String = String(mi.name)
		var mesh: Mesh = mi.mesh
		var surf_count: int = mesh.get_surface_count()

		var kept_any := false
		var moved_any := false

		var per_group_arrays: Dictionary = {
			PartGroup.CHASSIS: [],
			PartGroup.FRONT_STEERING: [],
			PartGroup.FRONT_WHEEL: [],
			PartGroup.REAR_WHEEL: [],
		}

		for si in range(surf_count):
			var arr := mesh.surface_get_arrays(si)
			if arr.is_empty():
				continue
			var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var idxs: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			if vs.is_empty() or idxs.is_empty():
				continue
			var mat: Material = mi.get_active_material(si)
			var mat_name: String = mat.resource_name if mat != null else ""

			var island_ids := _compute_islands(vs, idxs, rel_to_root)
			var island_bounds := _compute_island_bounds(vs, island_ids, rel_to_root)

			var group_of_island := {}
			var has_non_chassis := false
			for isl_id in island_bounds.keys():
				var info: Array = island_bounds[isl_id]
				var bmin: Vector3 = info[0]
				var bmax: Vector3 = info[1]
				var vcount: int = int(info[2])
				var cen: Vector3 = (bmin + bmax) * 0.5
				var sz: Vector3 = bmax - bmin
				var g: int = _classify_island(mi_name, mat_name, vcount, cen, sz)
				group_of_island[isl_id] = g
				if g != PartGroup.CHASSIS:
					has_non_chassis = true

			if not has_non_chassis:
				per_group_arrays[PartGroup.CHASSIS].append({"arr": arr, "mat": mat, "full": true})
				kept_any = true
				continue

			moved_any = true
			var tri_count: int = idxs.size() / 3
			var buckets := {
				PartGroup.CHASSIS: PackedInt32Array(),
				PartGroup.FRONT_STEERING: PackedInt32Array(),
				PartGroup.FRONT_WHEEL: PackedInt32Array(),
				PartGroup.REAR_WHEEL: PackedInt32Array(),
			}
			for t in range(tri_count):
				var i0: int = idxs[t * 3]
				var i1: int = idxs[t * 3 + 1]
				var i2: int = idxs[t * 3 + 2]
				var isl: int = island_ids[i0]
				var g: int = int(group_of_island.get(isl, PartGroup.CHASSIS))
				var dst: PackedInt32Array = buckets[g]
				dst.append(i0)
				dst.append(i1)
				dst.append(i2)
				buckets[g] = dst

			for g in [PartGroup.CHASSIS, PartGroup.FRONT_STEERING, PartGroup.FRONT_WHEEL, PartGroup.REAR_WHEEL]:
				var g_idxs: PackedInt32Array = buckets[g]
				if g_idxs.is_empty():
					continue
				if g == PartGroup.CHASSIS:
					kept_any = true
					res.chassis_tris += g_idxs.size() / 3
				elif g == PartGroup.FRONT_STEERING:
					res.steering_tris += g_idxs.size() / 3
				elif g == PartGroup.FRONT_WHEEL:
					res.front_wheel_tris += g_idxs.size() / 3
				elif g == PartGroup.REAR_WHEEL:
					res.rear_wheel_tris += g_idxs.size() / 3
				var sub_arr := _build_compacted_surface(arr, g_idxs)
				per_group_arrays[g].append({"arr": sub_arr, "mat": mat, "full": false})

		if not moved_any:
			# Zero triangles moved: keep original mesh intact and reparent under chassis pivot.
			var orig_global: Transform3D = mi.global_transform
			mi.get_parent().remove_child(mi)
			chassis_pivot.add_child(mi)
			mi.global_transform = orig_global
			continue

		# Replace split source MeshInstance3D with its clean pivot-parented parts.
		mi.visible = false
		var orig_shadow := mi.cast_shadow
		for g in [PartGroup.CHASSIS, PartGroup.FRONT_STEERING, PartGroup.FRONT_WHEEL, PartGroup.REAR_WHEEL]:
			var surf_list: Array = per_group_arrays[g]
			if surf_list.is_empty():
				continue
			var out_mesh := ArrayMesh.new()
			for s_entry in surf_list:
				var s_arr: Array = s_entry["arr"]
				var s_mat: Material = s_entry["mat"]
				out_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, s_arr)
				if s_mat != null:
					out_mesh.surface_set_material(out_mesh.get_surface_count() - 1, s_mat)

			var part_mi := MeshInstance3D.new()
			part_mi.mesh = out_mesh
			part_mi.cast_shadow = orig_shadow
			match g:
				PartGroup.CHASSIS:
					part_mi.name = mi_name + "_Chassis"
					chassis_pivot.add_child(part_mi)
					part_mi.transform = rel_to_root
				PartGroup.FRONT_STEERING:
					part_mi.name = mi_name + "_Steering"
					steering_pivot.add_child(part_mi)
					part_mi.transform = steering_inv_local * rel_to_root
				PartGroup.FRONT_WHEEL:
					part_mi.name = mi_name + "_FrontWheel"
					front_wheel_pivot.add_child(part_mi)
					part_mi.transform = fw_inv_local * rel_to_root
				PartGroup.REAR_WHEEL:
					part_mi.name = mi_name + "_RearWheel"
					rear_wheel_pivot.add_child(part_mi)
					part_mi.transform = rw_inv_local * rel_to_root

		# Remove the hidden original split source node (all its triangles live in the pivots now).
		mi.queue_free()

	# Remove now-empty BikeModel wrapper nodes so scene stays tidy (keeping BikeModel node itself as placeholder? No, keep nothing stale).
	bike_model.visible = false

	print("[Sports Bike Rig] Separated existing GLB -> FW=%d tris, RW=%d tris, Steering=%d tris, Chassis=%d tris, Rake=%.2f deg" % [
		res.front_wheel_tris, res.rear_wheel_tris, res.steering_tris, res.chassis_tris, rad_to_deg(res.rake_angle_rad)
	])
	return res


static func _make_marker(node_name: String, pos: Vector3, parent_node: Node3D) -> Marker3D:
	var m := Marker3D.new()
	m.name = node_name
	m.position = pos
	parent_node.add_child(m)
	return m


static func _collect_meshes(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node as MeshInstance3D)
	for child in node.get_children():
		_collect_meshes(child, out)


static func _classify_island(mi_name: String, mat_name: String, vcount: int, cen: Vector3, sz: Vector3) -> int:
	var max_dim: float = maxf(sz.x, maxf(sz.y, sz.z))
	var d_fw: float = Vector2(cen.y - FRONT_WHEEL_POS.y, cen.z - FRONT_WHEEL_POS.z).length()
	var d_rw: float = Vector2(cen.y - REAR_WHEEL_POS.y, cen.z - REAR_WHEEL_POS.z).length()

	# --- 1. FRONT WHEEL (rotates around X axle inside FrontSteeringPivot) ---
	if mat_name == "tire_sw" and cen.z > 0.5:
		return PartGroup.FRONT_WHEEL
	if mat_name == "paintRed" and d_fw < 0.08 and max_dim > 0.55 and max_dim < 0.85:
		return PartGroup.FRONT_WHEEL
	if mat_name == "brakes" and d_fw < 0.08:
		return PartGroup.FRONT_WHEEL
	if mat_name == "metal_black" and d_fw < 0.14 and absf(cen.x) < 0.11 and max_dim < 0.42:
		return PartGroup.FRONT_WHEEL
	# Front rotor floating bobbins (small chrome rings around radius ~0.17m)
	if mat_name == "chrome" and absf(cen.x) > 0.070 and absf(cen.x) < 0.105 and d_fw > 0.13 and d_fw < 0.21 and max_dim < 0.06:
		return PartGroup.FRONT_WHEEL

	# --- 2. REAR WHEEL (rotates around X axle inside BikeChassisPivot) ---
	if mat_name == "tire_sw" and cen.z < -0.5:
		return PartGroup.REAR_WHEEL
	if mat_name == "paintRed" and d_rw < 0.08 and max_dim > 0.55 and max_dim < 0.85:
		return PartGroup.REAR_WHEEL
	if mat_name == "brakes" and d_rw < 0.08:
		return PartGroup.REAR_WHEEL
	if mat_name == "metal_black" and d_rw < 0.16 and absf(cen.x) < 0.06 and max_dim < 0.35:
		return PartGroup.REAR_WHEEL
	if mat_name == "metal_rough_plus" and d_rw < 0.10 and absf(cen.x) < 0.28 and max_dim < 0.42:
		return PartGroup.REAR_WHEEL
	# Rear sprocket, hub, and sprocket nuts (exclude chain & swingarm via max_dim < 0.42)
	if mat_name == "chrome" and d_rw < 0.20 and cen.z < -0.95 and max_dim < 0.42:
		if absf(cen.x) > 0.02 or d_rw < 0.10:
			return PartGroup.REAR_WHEEL

	# --- 3. FRONT STEERING ASSEMBLY (turns around fork stem axis inside FrontSteeringPivot) ---
	# Front fender (red mudguard above front wheel)
	if mat_name == "carpaint_red" and d_fw < 0.35 and cen.y > 0.55 and cen.y < 0.90 and cen.z > 0.85 and max_dim < 0.70:
		return PartGroup.FRONT_STEERING
	# Front fork tubes (gold inverted forks) & fork lower caps
	if mat_name == "paintGoldSemi" and cen.z > 0.65 and cen.y > 0.80 and absf(cen.x) > 0.10:
		return PartGroup.FRONT_STEERING
	if mat_name == "goldChrome" and cen.z > 0.85:
		return PartGroup.FRONT_STEERING
	# Front brake calipers (grey metallic blocks flanking front discs)
	if mat_name == "metal_frey" and d_fw < 0.25 and absf(cen.x) > 0.08:
		return PartGroup.FRONT_STEERING
	# Front axle (stays with fork, does not spin eccentrically)
	if mat_name == "chrome" and d_fw < 0.06 and sz.x > 0.25:
		return PartGroup.FRONT_STEERING
	# Fork lower reflectors & bolts
	if mat_name == "chrome" and cen.z > 0.90 and cen.y > 0.55 and cen.y < 0.90 and absf(cen.x) > 0.14 and max_dim < 0.30:
		return PartGroup.FRONT_STEERING
	if mat_name == "chrome" and cen.z > 0.78 and cen.z < 1.15 and cen.y > 0.35 and cen.y < 0.70 and absf(cen.x) > 0.09 and max_dim < 0.12:
		return PartGroup.FRONT_STEERING
	if mat_name == "metal_black" and cen.z > 0.80 and cen.z < 1.02 and cen.y > 0.40 and cen.y < 1.15 and absf(cen.x) > 0.06 and max_dim < 0.16:
		return PartGroup.FRONT_STEERING
	if mat_name == "plastic_rough_grey" and cen.z > 1.00 and cen.y > 0.55 and cen.y < 0.82 and absf(cen.x) > 0.16 and max_dim < 0.06:
		return PartGroup.FRONT_STEERING
	if mat_name == "glass_orange" and cen.z > 0.85 and cen.y > 0.72 and cen.y < 0.92 and absf(cen.x) > 0.16:
		return PartGroup.FRONT_STEERING
	# Top triple clamp / steering yoke & clip-on handlebar clamps
	if mat_name == "metal_frey" and cen.y > 1.32 and cen.z > 0.58 and cen.z < 0.78:
		return PartGroup.FRONT_STEERING
	if mat_name == "metal_rough_plus" and cen.y > 1.35 and cen.z > 0.45 and cen.z < 0.76:
		return PartGroup.FRONT_STEERING
	# Clip-on handlebar tubes, grips, switchgear, levers, reservoirs, bar ends
	if cen.y > 1.34 and cen.y < 1.56 and cen.z > 0.46 and cen.z < 0.81 and max_dim < 0.36:
		if mat_name in ["metal_black", "plastic_rough_grey", "plasticRed", "metal_blue", "chrome", "decals"]:
			# Avoid grabbing the front windshield / fairing center hardware
			if not (absf(cen.x) < 0.07 and cen.z > 0.74):
				return PartGroup.FRONT_STEERING

	# Everything else (main fairing, tank, frame, engine, swingarm, chain, exhaust, seat, headlight, mirrors, tail light)
	return PartGroup.CHASSIS


static func _compute_islands(vs: PackedVector3Array, idxs: PackedInt32Array, rel_to_root: Transform3D) -> PackedInt32Array:
	var n: int = vs.size()
	var parent_arr := PackedInt32Array()
	parent_arr.resize(n)
	for i in range(n):
		parent_arr[i] = i

	var pos_map := {}
	for i in range(n):
		var p: Vector3 = rel_to_root * vs[i]
		var key := Vector3i(int(round(p.x * 200.0)), int(round(p.y * 200.0)), int(round(p.z * 200.0)))
		if pos_map.has(key):
			var ra: int = _uf_find(parent_arr, i)
			var rb: int = _uf_find(parent_arr, int(pos_map[key]))
			if ra != rb:
				parent_arr[ra] = rb
		else:
			pos_map[key] = i

	var tc: int = idxs.size() / 3
	for t in range(tc):
		var a: int = _uf_find(parent_arr, idxs[t * 3])
		var b: int = _uf_find(parent_arr, idxs[t * 3 + 1])
		var c: int = _uf_find(parent_arr, idxs[t * 3 + 2])
		if a != b:
			parent_arr[b] = a
		if a != c:
			parent_arr[c] = a

	for i in range(n):
		parent_arr[i] = _uf_find(parent_arr, i)
	return parent_arr


static func _compute_island_bounds(vs: PackedVector3Array, island_ids: PackedInt32Array, rel_to_root: Transform3D) -> Dictionary:
	var bounds := {}
	for i in range(vs.size()):
		var r: int = island_ids[i]
		var p: Vector3 = rel_to_root * vs[i]
		if not bounds.has(r):
			bounds[r] = [p, p, 1]
		else:
			var info: Array = bounds[r]
			info[0] = (info[0] as Vector3).min(p)
			info[1] = (info[1] as Vector3).max(p)
			info[2] = int(info[2]) + 1
	return bounds


static func _uf_find(arr: PackedInt32Array, x: int) -> int:
	var r: int = x
	while arr[r] != r:
		r = arr[r]
	var cur: int = x
	while cur != r:
		var nxt: int = arr[cur]
		arr[cur] = r
		cur = nxt
	return r


static func _build_compacted_surface(src_arr: Array, tri_idxs: PackedInt32Array) -> Array:
	var src_vs: PackedVector3Array = src_arr[Mesh.ARRAY_VERTEX]
	var has_nrm: bool = src_arr.size() > Mesh.ARRAY_NORMAL and src_arr[Mesh.ARRAY_NORMAL] != null
	var has_tan: bool = src_arr.size() > Mesh.ARRAY_TANGENT and src_arr[Mesh.ARRAY_TANGENT] != null
	var has_col: bool = src_arr.size() > Mesh.ARRAY_COLOR and src_arr[Mesh.ARRAY_COLOR] != null
	var has_uv1: bool = src_arr.size() > Mesh.ARRAY_TEX_UV and src_arr[Mesh.ARRAY_TEX_UV] != null
	var has_uv2: bool = src_arr.size() > Mesh.ARRAY_TEX_UV2 and src_arr[Mesh.ARRAY_TEX_UV2] != null

	var src_nrm: PackedVector3Array = src_arr[Mesh.ARRAY_NORMAL] if has_nrm else PackedVector3Array()
	var src_tan: PackedFloat32Array = src_arr[Mesh.ARRAY_TANGENT] if has_tan else PackedFloat32Array()
	var src_col: PackedColorArray = src_arr[Mesh.ARRAY_COLOR] if has_col else PackedColorArray()
	var src_uv1: PackedVector2Array = src_arr[Mesh.ARRAY_TEX_UV] if has_uv1 else PackedVector2Array()
	var src_uv2: PackedVector2Array = src_arr[Mesh.ARRAY_TEX_UV2] if has_uv2 else PackedVector2Array()

	var remap := {}
	var dst_vs := PackedVector3Array()
	var dst_nrm := PackedVector3Array()
	var dst_tan := PackedFloat32Array()
	var dst_col := PackedColorArray()
	var dst_uv1 := PackedVector2Array()
	var dst_uv2 := PackedVector2Array()
	var dst_idxs := PackedInt32Array()
	dst_idxs.resize(tri_idxs.size())

	for k in range(tri_idxs.size()):
		var old_i: int = tri_idxs[k]
		if remap.has(old_i):
			dst_idxs[k] = int(remap[old_i])
		else:
			var new_i: int = dst_vs.size()
			remap[old_i] = new_i
			dst_idxs[k] = new_i
			dst_vs.append(src_vs[old_i])
			if has_nrm and old_i < src_nrm.size():
				dst_nrm.append(src_nrm[old_i])
			if has_tan and old_i * 4 + 3 < src_tan.size():
				dst_tan.append(src_tan[old_i * 4])
				dst_tan.append(src_tan[old_i * 4 + 1])
				dst_tan.append(src_tan[old_i * 4 + 2])
				dst_tan.append(src_tan[old_i * 4 + 3])
			if has_col and old_i < src_col.size():
				dst_col.append(src_col[old_i])
			if has_uv1 and old_i < src_uv1.size():
				dst_uv1.append(src_uv1[old_i])
			if has_uv2 and old_i < src_uv2.size():
				dst_uv2.append(src_uv2[old_i])

	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = dst_vs
	if not dst_nrm.is_empty():
		out[Mesh.ARRAY_NORMAL] = dst_nrm
	if not dst_tan.is_empty():
		out[Mesh.ARRAY_TANGENT] = dst_tan
	if not dst_col.is_empty():
		out[Mesh.ARRAY_COLOR] = dst_col
	if not dst_uv1.is_empty():
		out[Mesh.ARRAY_TEX_UV] = dst_uv1
	if not dst_uv2.is_empty():
		out[Mesh.ARRAY_TEX_UV2] = dst_uv2
	out[Mesh.ARRAY_INDEX] = dst_idxs
	return out
