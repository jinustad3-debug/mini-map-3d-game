extends Node3D

## Automatic proximity-based double entrance door controller for Sketchfab_Scene5
## (res://High-rise building/stone_atelier__two-storey_shop_with_terrace.glb).
##
## Verified GLB entrance geometry (unscaled local space):
##   - Entrance canopy:    Entrance_Canopy_4 (corner facing +X/+Z diagonal)
##   - Left door glass:    GroundFloor_Entry_01_Glass_0_0_166 / Object_352
##                         s = [0.047, 0.745], y = [0.076, 2.774], n = [0.016, 0.040]
##   - Right door glass:   GroundFloor_Entry_01_Glass_1_0_167 / Object_354
##                         s = [0.796, 1.495], y = [0.076, 2.774], n = [0.016, 0.040]
##   - Frame + center bar: GroundFloor_Entry_01_Frame_138 / Object_296
##                         (splits center vertical mullion + curved handle onto DoorHingeRight
##                          so no floating bar remains across the open doorway!)
##
## Each glass leaf is reparented under its own DoorHinge Node3D at its outer hinge edge
## with an AnimatableBody3D collider that moves cleanly with the door.

@export_group("Door Motion")
@export var open_angle_deg: float = 90.0
@export var open_speed: float = 4.0
@export var auto_close: bool = true
@export var close_delay: float = 2.0
@export var swing_inward: bool = true

@export_group("Proximity Trigger")
@export var trigger_size: Vector3 = Vector3(5.2, 4.6, 5.8)
@export var trigger_forward_offset: float = 0.6

@export_group("Audio (Optional)")
@export var door_open_sound: AudioStream
@export var door_close_sound: AudioStream

@export_group("Scene Nodes & Collision")
@export var frame_node_name: String = "GroundFloor_Entry_01_Frame_138"
@export var left_glass_node_name: String = "GroundFloor_Entry_01_Glass_0_0_166"
@export var right_glass_node_name: String = "GroundFloor_Entry_01_Glass_1_0_167"
@export var ensure_solid_building_collision: bool = true

# Door plane reference vectors in GLB unscaled space (45-degree corner entrance)
const DOOR_S0 := Vector3(3.65, 0.0, 3.74)
const DOOR_T := Vector3(0.70710678, 0.0, -0.70710678) # Left jamb -> Right jamb
const DOOR_N := Vector3(0.70710678, 0.0, 0.70710678)  # Outward toward plaza/canopy
const CENTER_BAR_S_MIN := 0.735
const CENTER_BAR_S_MAX := 0.805

var _left_hinge: Node3D = null
var _right_hinge: Node3D = null
var _left_closed_rot_y: float = 0.0
var _right_closed_rot_y: float = 0.0
var _trigger_area: Area3D = null
var _audio_player: AudioStreamPlayer3D = null

var _bodies_inside: Array[Node3D] = []
var _open_blend: float = 0.0
var _target_open: float = 0.0
var _close_timer: float = -1.0
var _is_logically_open: bool = false
var _setup_ok: bool = false


func _ready() -> void:
	_setup_entrance_doors()
	if ensure_solid_building_collision:
		_ensure_static_building_collisions()


func _setup_entrance_doors() -> void:
	var frame_parent := find_child(frame_node_name, true, false) as Node3D
	var left_parent := find_child(left_glass_node_name, true, false) as Node3D
	var right_parent := find_child(right_glass_node_name, true, false) as Node3D

	if left_parent == null or right_parent == null:
		push_warning("[Scene5Door] Missing entrance glass node(s) in %s (left=%s, right=%s)." % [
			name, str(left_parent != null), str(right_parent != null)
		])
		return

	var left_mesh_node := _find_first_mesh_instance(left_parent)
	var right_mesh_node := _find_first_mesh_instance(right_parent)
	if left_mesh_node == null or right_mesh_node == null:
		push_warning("[Scene5Door] Missing MeshInstance3D inside Scene 5 entrance door nodes.")
		return

	var scene_scale := global_transform.basis.x.length()
	var basis_unit := global_transform.basis.orthonormalized()

	# Door plane outward normal and tangent in world space
	var t_world := (basis_unit * DOOR_T).normalized()
	var n_world := (basis_unit * DOOR_N).normalized()
	var door_unit_basis := Basis(t_world, Vector3.UP, n_world).orthonormalized()

	# Exact outer hinge edges in GLB unscaled space (glass center n = 0.028, y base = 0.076)
	var left_hinge_local := DOOR_S0 + DOOR_T * 0.047 + DOOR_N * 0.028 + Vector3(0.0, 0.076, 0.0)
	var right_hinge_local := DOOR_S0 + DOOR_T * 1.495 + DOOR_N * 0.028 + Vector3(0.0, 0.076, 0.0)

	# Create unit-scaled DoorHinge pivots at the exact outer edges
	_left_hinge = Node3D.new()
	_left_hinge.name = "DoorHingeLeft"
	add_child(_left_hinge)
	_left_hinge.global_transform = Transform3D(door_unit_basis, global_transform * left_hinge_local)
	_left_closed_rot_y = _left_hinge.rotation.y

	_right_hinge = Node3D.new()
	_right_hinge.name = "DoorHingeRight"
	add_child(_right_hinge)
	_right_hinge.global_transform = Transform3D(door_unit_basis, global_transform * right_hinge_local)
	_right_closed_rot_y = _right_hinge.rotation.y

	# Reparent both glass leaves under their hinges preserving world transform
	left_parent.reparent(_left_hinge, true)
	right_parent.reparent(_right_hinge, true)

	# Add moving AnimatableBody3D colliders so doors block when closed and swing out of the way when open
	var leaf_w := 0.698 * scene_scale
	var leaf_h := 2.698 * scene_scale
	var leaf_d := 0.065 * scene_scale
	_add_moving_door_collider(_left_hinge, "LeftDoorBody", Vector3(leaf_w * 0.5, leaf_h * 0.5, 0.0), Vector3(leaf_w, leaf_h, leaf_d))
	_add_moving_door_collider(_right_hinge, "RightDoorBody", Vector3(-leaf_w * 0.5, leaf_h * 0.5, 0.0), Vector3(leaf_w, leaf_h, leaf_d))

	# Split center mullion + pull handle out of the static frame mesh and attach it to DoorHingeRight
	if frame_parent != null:
		var frame_mi := _find_first_mesh_instance(frame_parent)
		if frame_mi != null:
			_split_frame_center_bar(frame_mi, _right_hinge)

	# Doorway center in world space
	var center_local := DOOR_S0 + DOOR_T * 0.771 + DOOR_N * 0.028 + Vector3(0.0, 1.425, 0.0)
	var center_world := global_transform * center_local

	# Proximity Area3D trigger centered right at the entrance (detects Player on layer 1)
	_trigger_area = Area3D.new()
	_trigger_area.name = "EntranceDoorTrigger"
	_trigger_area.collision_layer = 0
	_trigger_area.collision_mask = 1
	_trigger_area.monitoring = true
	_trigger_area.monitorable = false
	add_child(_trigger_area)
	_trigger_area.global_transform = Transform3D(door_unit_basis, center_world + n_world * trigger_forward_offset)

	var trig_col := CollisionShape3D.new()
	trig_col.name = "CollisionShape3D"
	var trig_box := BoxShape3D.new()
	trig_box.size = trigger_size
	trig_col.shape = trig_box
	_trigger_area.add_child(trig_col)

	_trigger_area.body_entered.connect(_on_body_entered)
	_trigger_area.body_exited.connect(_on_body_exited)

	# Optional 3D audio player (safe null checks when no stream is assigned)
	_audio_player = AudioStreamPlayer3D.new()
	_audio_player.name = "EntranceDoorAudio"
	_audio_player.max_distance = 28.0
	add_child(_audio_player)
	_audio_player.global_position = center_world

	_setup_ok = true


func _add_moving_door_collider(hinge: Node3D, body_name: String, local_center: Vector3, box_size: Vector3) -> void:
	var body := AnimatableBody3D.new()
	body.name = body_name
	body.collision_layer = 1
	body.collision_mask = 1
	body.sync_to_physics = true
	hinge.add_child(body)
	body.position = local_center

	var col := CollisionShape3D.new()
	col.name = "CollisionShape3D"
	var box := BoxShape3D.new()
	box.size = box_size
	col.shape = box
	body.add_child(col)


func _split_frame_center_bar(frame_mi: MeshInstance3D, attach_hinge: Node3D) -> void:
	if frame_mi.mesh == null or frame_mi.mesh.get_surface_count() == 0:
		return

	var arrays: Array = frame_mi.mesh.surface_get_arrays(0)
	if arrays.is_empty():
		return
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	if verts.is_empty():
		return

	var has_normals: bool = arrays[Mesh.ARRAY_NORMAL] != null and (arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array).size() == verts.size()
	var has_uvs: bool = arrays[Mesh.ARRAY_TEX_UV] != null and (arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array).size() == verts.size()
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if has_normals else PackedVector3Array()
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV] if has_uvs else PackedVector2Array()
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	var mat: Material = frame_mi.mesh.surface_get_material(0)

	var st_outer := SurfaceTool.new()
	var st_center := SurfaceTool.new()
	st_outer.begin(Mesh.PRIMITIVE_TRIANGLES)
	st_center.begin(Mesh.PRIMITIVE_TRIANGLES)

	var outer_tris := 0
	var center_tris := 0
	var total_indices := indices.size() if not indices.is_empty() else verts.size()

	var i := 0
	while i + 2 < total_indices:
		var i0: int = indices[i] if not indices.is_empty() else i
		var i1: int = indices[i + 1] if not indices.is_empty() else i + 1
		var i2: int = indices[i + 2] if not indices.is_empty() else i + 2
		i += 3

		var is_center: bool = _is_in_center_bar(verts[i0]) and _is_in_center_bar(verts[i1]) and _is_in_center_bar(verts[i2])
		var st: SurfaceTool = st_center if is_center else st_outer
		for vi: int in [i0, i1, i2]:
			if has_normals:
				st.set_normal(normals[vi])
			if has_uvs:
				st.set_uv(uvs[vi])
			st.add_vertex(verts[vi])
		if is_center:
			center_tris += 1
		else:
			outer_tris += 1

	if center_tris == 0 or outer_tris == 0:
		return

	var outer_mesh := st_outer.commit()
	var center_mesh := st_center.commit()
	if mat != null:
		outer_mesh.surface_set_material(0, mat)
		center_mesh.surface_set_material(0, mat)

	# Keep original outer jambs/lintel/sill in place on frame_mi
	frame_mi.mesh = outer_mesh

	# Attach center mullion + pull handle as a child of the right door hinge so it swings clear
	var center_mi := MeshInstance3D.new()
	center_mi.name = "DoorCenterBarAndHandle"
	center_mi.mesh = center_mesh
	center_mi.material_override = frame_mi.material_override
	var orig_xf := frame_mi.global_transform
	attach_hinge.add_child(center_mi)
	center_mi.global_transform = orig_xf


func _is_in_center_bar(v: Vector3) -> bool:
	var s := (v - DOOR_S0).dot(DOOR_T)
	return s >= CENTER_BAR_S_MIN and s <= CENTER_BAR_S_MAX


func _ensure_static_building_collisions() -> void:
	# Add trimesh static collision on core solid building pieces while skipping moving door leaves & foliage.
	var solid_prefixes: Array[String] = [
		"Building_Foundation",
		"Stone_Walls",
		"Shop_finished_floor",
		"Upper_Floor_Slab",
		"Interior_Staircase",
		"VOID_GUARD",
		"GroundFloor_",
	]
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur == _left_hinge or cur == _right_hinge or cur == _trigger_area:
			continue
		for ch in cur.get_children():
			stack.push_back(ch)
		if not (cur is MeshInstance3D):
			continue
		var mi := cur as MeshInstance3D
		if mi.mesh == null or _has_valid_collider(mi):
			continue
		var owner_name: String = ""
		var parent: Node = mi.get_parent()
		if parent != null:
			owner_name = String(parent.name)
		var should_collide: bool = false
		for pref: String in solid_prefixes:
			if owner_name.begins_with(pref) or String(mi.name).begins_with(pref):
				should_collide = true
				break
		if not should_collide:
			continue
		var shape: Shape3D = mi.mesh.create_trimesh_shape()
		if shape == null:
			continue
		var sb := StaticBody3D.new()
		sb.name = "SolidStaticBody3D"
		sb.collision_layer = 1
		sb.collision_mask = 1
		mi.add_child(sb)
		var col := CollisionShape3D.new()
		col.name = "CollisionShape3D"
		col.shape = shape
		sb.add_child(col)


func _has_valid_collider(mi: MeshInstance3D) -> bool:
	for ch in mi.get_children():
		if ch is StaticBody3D or ch is AnimatableBody3D:
			for sub in ch.get_children():
				if sub is CollisionShape3D and (sub as CollisionShape3D).shape != null:
					return true
	return false


func _find_first_mesh_instance(root: Node) -> MeshInstance3D:
	if root is MeshInstance3D:
		return root as MeshInstance3D
	for ch in root.get_children():
		var found := _find_first_mesh_instance(ch)
		if found != null:
			return found
	return null


func _process(delta: float) -> void:
	if not _setup_ok:
		return

	if _close_timer >= 0.0:
		_close_timer -= delta
		if _close_timer < 0.0 and _bodies_inside.is_empty() and auto_close:
			_set_open_state(false)

	_open_blend = lerpf(_open_blend, _target_open, minf(1.0, maxf(0.1, open_speed) * delta))
	if absf(_open_blend - _target_open) < 0.001:
		_open_blend = _target_open

	var dir_sign := 1.0 if swing_inward else -1.0
	var angle_rad := deg_to_rad(open_angle_deg) * _open_blend * dir_sign
	if _left_hinge != null:
		_left_hinge.rotation.y = _left_closed_rot_y + angle_rad
	if _right_hinge != null:
		_right_hinge.rotation.y = _right_closed_rot_y - angle_rad


func _on_body_entered(body: Node3D) -> void:
	if not _is_player(body):
		return
	if not (body in _bodies_inside):
		_bodies_inside.append(body)
	_close_timer = -1.0
	_set_open_state(true)


func _on_body_exited(body: Node3D) -> void:
	if body in _bodies_inside:
		_bodies_inside.erase(body)
	if _bodies_inside.is_empty() and auto_close:
		_close_timer = maxf(0.0, close_delay)


func _set_open_state(should_open: bool) -> void:
	var target := 1.0 if should_open else 0.0
	_target_open = target
	if should_open != _is_logically_open:
		_is_logically_open = should_open
		_play_door_sfx(door_open_sound if should_open else door_close_sound)


func _play_door_sfx(stream: AudioStream) -> void:
	if _audio_player == null or stream == null:
		return
	_audio_player.stream = stream
	_audio_player.play()


func _is_player(body: Node3D) -> bool:
	return body != null and (body.is_in_group("player") or body.name == "Player" or body is CharacterBody3D)
