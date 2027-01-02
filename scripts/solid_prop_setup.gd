@tool
extends Node3D

## Applies solid opaque material (shared, no per-node duplicates), trimesh
## StaticBody3D + CollisionShape3D collision (without double colliders), and
## balanced shadow/cull settings while preserving exact node transforms.

@export var apply_on_ready: bool = true
@export var cast_shadows: bool = true
@export var force_opaque_material: bool = true
@export_flags_3d_physics var collision_layer: int = 1
@export_flags_3d_physics var collision_mask: int = 1
@export var rebuild_now: bool = false:
	set(v):
		rebuild_now = false
		if is_inside_tree():
			apply_solid_setup(true)

static var _shared_opaque_cache := {}
static var _fallback_opaque_mat: StandardMaterial3D = null


func _ready() -> void:
	if apply_on_ready:
		call_deferred("apply_solid_setup", false)


func apply_solid_setup(force_rebuild: bool = false) -> void:
	if not is_inside_tree():
		return

	_check_transform_scale()

	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch in cur.get_children():
			stack.push_back(ch)

		if not (cur is MeshInstance3D):
			continue
		var mi := cur as MeshInstance3D
		if mi.mesh == null:
			continue

		# 1. Balanced shadow casting (off for flat sidewalks, on for walls)
		mi.cast_shadow = (
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if cast_shadows
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)

		# 2. Shared Solid Opaque StandardMaterial3D (avoids glass/ghost transparency & duplicate mats)
		if force_opaque_material:
			_ensure_solid_opaque_materials(mi)

		# 3. Physical Collision (StaticBody3D + CollisionShape3D, no duplicates)
		_ensure_trimesh_collision(mi, force_rebuild)


func _check_transform_scale() -> void:
	var s := scale
	if s.x < 0.0 or s.y < 0.0 or s.z < 0.0:
		push_warning("[SolidPropSetup] '%s' has negative scale: %s" % [name, s])
	elif absf(s.x - s.y) > 0.02 or absf(s.y - s.z) > 0.02:
		if Engine.is_editor_hint():
			print("[SolidPropSetup] Note: '%s' has non-uniform scale %s (preserved)." % [name, s])


func _ensure_solid_opaque_materials(mi: MeshInstance3D) -> void:
	var surf_count := mi.mesh.get_surface_count()
	for s in range(surf_count):
		var mat := mi.get_active_material(s)
		if mat == null:
			mi.set_surface_override_material(s, _get_fallback_opaque_mat())
			continue

		if mat is BaseMaterial3D:
			var bm := mat as BaseMaterial3D
			if bm.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and bm.albedo_color.a >= 0.99 and bm.cull_mode == BaseMaterial3D.CULL_BACK:
				continue
			var key := bm.get_instance_id()
			if not _shared_opaque_cache.has(key):
				var solid := StandardMaterial3D.new()
				solid.albedo_texture = bm.albedo_texture
				solid.albedo_color = Color(bm.albedo_color.r, bm.albedo_color.g, bm.albedo_color.b, 1.0)
				solid.roughness = 1.0
				solid.metallic = 0.0
				solid.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
				solid.normal_enabled = false
				solid.normal_texture = null
				solid.ao_enabled = false
				solid.ao_texture = null
				solid.heightmap_enabled = false
				solid.heightmap_texture = null
				solid.detail_enabled = false
				solid.uv1_scale = bm.uv1_scale
				solid.uv1_offset = bm.uv1_offset
				solid.uv1_triplanar = false
				solid.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
				solid.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
				solid.cull_mode = BaseMaterial3D.CULL_BACK
				_shared_opaque_cache[key] = solid
			mi.set_surface_override_material(s, _shared_opaque_cache[key])


func _get_fallback_opaque_mat() -> StandardMaterial3D:
	if _fallback_opaque_mat == null:
		_fallback_opaque_mat = StandardMaterial3D.new()
		_fallback_opaque_mat.albedo_color = Color(0.55, 0.55, 0.55, 1.0)
		_fallback_opaque_mat.roughness = 0.88
		_fallback_opaque_mat.metallic = 0.0
		_fallback_opaque_mat.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		_fallback_opaque_mat.cull_mode = BaseMaterial3D.CULL_BACK
	return _fallback_opaque_mat


func _ensure_trimesh_collision(mi: MeshInstance3D, force_rebuild: bool) -> void:
	var body := mi.get_node_or_null("SolidStaticBody3D") as StaticBody3D
	var col: CollisionShape3D = null
	if body != null:
		col = body.get_node_or_null("CollisionShape3D") as CollisionShape3D

	if not force_rebuild and _has_valid_existing_collider(mi):
		if body != null:
			body.collision_layer = collision_layer
			body.collision_mask = collision_mask
		return

	var shape := mi.mesh.create_trimesh_shape()
	if shape == null:
		return

	if body == null:
		body = StaticBody3D.new()
		body.name = "SolidStaticBody3D"
		mi.add_child(body)
	body.collision_layer = collision_layer
	body.collision_mask = collision_mask

	if col == null:
		col = CollisionShape3D.new()
		col.name = "CollisionShape3D"
		body.add_child(col)
	col.shape = shape


func _has_valid_existing_collider(mi: MeshInstance3D) -> bool:
	for ch in mi.get_children():
		if ch is StaticBody3D:
			for sub in ch.get_children():
				if sub is CollisionShape3D and (sub as CollisionShape3D).shape != null:
					return true
	return false
