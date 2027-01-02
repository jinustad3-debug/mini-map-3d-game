extends Node

## Runtime 40 FPS / RX 580 very-low graphics optimizer:
##   - Enforces Engine.max_fps = 40 and V-Sync disabled at runtime
##   - Strips normal, roughness, metallic, ORM, AO, heightmap, detail, triplanar,
##     and background emission maps on static buildings/props
##   - Switches static opaque building/prop BaseMaterial3Ds to PER_VERTEX shading
##     (keeps glowing lift floor numbers, Player, and vehicles clean)
##   - Disables shadow casting on any minor indoor/imported OmniLight3D/SpotLight3D
## Strictly skips Lala Car, Sketchfab_Scene96, RoadNetwork, and ShaderMaterials.

const SKIP_NODES := {
	"lala car": true,
	"Sketchfab_Scene96": true,
	"RoadNetwork": true,
	"Player": true,
	"Sports Bike": true,
}

const SKIP_EMISSION_PREFIXES: Array[String] = [
	"floornumbers",
	"floorhover",
	"uparrow",
	"downarrow",
]

var stripped_materials: int = 0
var vertex_shaded_materials: int = 0
var emission_stripped_materials: int = 0
var minor_light_shadows_disabled: int = 0
var _seen: Dictionary = {}


func _ready() -> void:
	Engine.max_fps = 40
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var root := get_parent()
	if root == null:
		return
	apply_very_low_materials(root)


func apply_very_low_materials(root: Node) -> void:
	stripped_materials = 0
	vertex_shaded_materials = 0
	emission_stripped_materials = 0
	minor_light_shadows_disabled = 0
	_seen.clear()
	_walk(root)


func _walk(node: Node) -> void:
	if SKIP_NODES.has(str(node.name)):
		return

	# Disable shadows on any minor imported OmniLight3D / SpotLight3D
	if node is OmniLight3D or node is SpotLight3D:
		var l3 := node as Light3D
		if l3.shadow_enabled:
			l3.shadow_enabled = false
			minor_light_shadows_disabled += 1

	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var nlow: String = str(mi.name).to_lower()
		var keep_emission: bool = false
		for pref in SKIP_EMISSION_PREFIXES:
			if nlow.begins_with(pref):
				keep_emission = true
				break
		if mi.mesh != null:
			var sc := mi.mesh.get_surface_count()
			for s in range(sc):
				var mat: Material = mi.get_active_material(s)
				if mat == null:
					mat = mi.mesh.surface_get_material(s)
				if mat is BaseMaterial3D:
					_strip_material(mat as BaseMaterial3D, keep_emission)

	for ch in node.get_children():
		_walk(ch)


func _strip_material(bm: BaseMaterial3D, keep_emission: bool) -> void:
	var id := bm.get_instance_id()
	if _seen.has(id):
		return
	_seen[id] = true

	var changed: bool = false
	if bm.normal_enabled or bm.normal_texture != null:
		bm.normal_enabled = false
		bm.normal_texture = null
		changed = true
	if bm.roughness_texture != null:
		bm.roughness_texture = null
		changed = true
	if bm.metallic_texture != null:
		bm.metallic_texture = null
		changed = true
	if bm.orm_texture != null:
		bm.orm_texture = null
		changed = true
	if bm.ao_enabled or bm.ao_texture != null:
		bm.ao_enabled = false
		bm.ao_texture = null
		changed = true
	if bm.heightmap_enabled or bm.heightmap_texture != null:
		bm.heightmap_enabled = false
		bm.heightmap_texture = null
		changed = true
	if bm.detail_enabled or bm.detail_albedo != null or bm.detail_normal != null:
		bm.detail_enabled = false
		bm.detail_albedo = null
		bm.detail_normal = null
		changed = true
	if not keep_emission and (bm.emission_enabled or bm.emission_texture != null):
		bm.emission_enabled = false
		bm.emission_texture = null
		emission_stripped_materials += 1
		changed = true
	if bm.uv1_triplanar or bm.uv2_triplanar:
		bm.uv1_triplanar = false
		bm.uv2_triplanar = false
		changed = true
	if bm.texture_filter != BaseMaterial3D.TEXTURE_FILTER_LINEAR:
		bm.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
		changed = true
	if bm.specular_mode != BaseMaterial3D.SPECULAR_DISABLED:
		bm.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		changed = true
	if not keep_emission and bm.shading_mode == BaseMaterial3D.SHADING_MODE_PER_PIXEL:
		bm.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
		vertex_shaded_materials += 1
		changed = true
	bm.roughness = 1.0
	if changed:
		stripped_materials += 1
