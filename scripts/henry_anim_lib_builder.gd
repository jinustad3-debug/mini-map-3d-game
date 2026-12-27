@tool
extends Node

## Extracts all 18 animations from res://1234/henry_-_mercenary_soldier_tomb_survivors.glb,
## enables LOOP_LINEAR on idle and run clips, saves the AnimationLibrary to
## res://animations/henry_lib.tres, and attaches it to the target AnimationPlayer.

const HENRY_GLB_PATH: String = "res://1234/henry_-_mercenary_soldier_tomb_survivors.glb"
const HENRY_LIB_PATH: String = "res://animations/henry_lib.tres"

const LOOPING_CLIPS: Array[String] = [
	"rifle_idle",
	"rifle_idle_aiming",
	"rifle_idle_crouching",
	"rifle_run_forward",
	"rifle_run_backward",
	"rifle_run_left",
	"rifle_run_right",
	"rifle_run_forward_left",
	"rifle_run_forward_right",
	"rifle_run_backward_left",
	"rifle_run_backward_right",
]

const ONE_SHOT_CLIPS: Array[String] = [
	"pistol_jump",
	"pistol_jump_2",
	"pistol_kneel_to_stand",
	"pistol_stand_to_kneel",
	"rifle_death_from_front_headshot",
	"rifle_turn_90_left",
	"rifle_turn_90_right",
]


static func ensure_henry_library_on(anim_player: AnimationPlayer) -> AnimationLibrary:
	if anim_player == null:
		return null

	var lib: AnimationLibrary = null
	if ResourceLoader.exists(HENRY_LIB_PATH):
		var loaded: Resource = ResourceLoader.load(HENRY_LIB_PATH)
		if loaded is AnimationLibrary:
			lib = loaded as AnimationLibrary

	if lib == null:
		lib = _extract_and_save_library(anim_player)

	if lib != null:
		_strip_horizontal_root_drift(lib)
		anim_player.root_motion_track = NodePath("")
		if anim_player.has_animation_library(""):
			anim_player.remove_animation_library("")
		anim_player.add_animation_library("", lib)
	return lib


static func _strip_horizontal_root_drift(lib: AnimationLibrary) -> void:
	for anim_name: String in lib.get_animation_list():
		var anim: Animation = lib.get_animation(anim_name)
		if anim == null:
			continue
		for t_idx in range(anim.get_track_count()):
			if anim.track_get_type(t_idx) != Animation.TYPE_POSITION_3D:
				continue
			var track_path: String = String(anim.track_get_path(t_idx))
			if not (track_path.contains("Hips") or track_path.contains("root")):
				continue
			var key_count: int = anim.track_get_key_count(t_idx)
			if key_count <= 0:
				continue
			var base_pos: Vector3 = anim.track_get_key_value(t_idx, 0) as Vector3
			for k in range(key_count):
				var cur_pos: Vector3 = anim.track_get_key_value(t_idx, k) as Vector3
				anim.track_set_key_value(t_idx, k, Vector3(base_pos.x, cur_pos.y, base_pos.z))


static func _extract_and_save_library(fallback_player: AnimationPlayer) -> AnimationLibrary:
	var src_player: AnimationPlayer = fallback_player
	var temp_instance: Node = null

	if src_player == null or src_player.get_animation_list().is_empty():
		var packed: Resource = ResourceLoader.load(HENRY_GLB_PATH)
		if packed is PackedScene:
			temp_instance = (packed as PackedScene).instantiate()
			src_player = _find_animation_player(temp_instance)

	if src_player == null:
		push_warning("[HenryAnimLib] Could not locate AnimationPlayer in %s" % HENRY_GLB_PATH)
		if temp_instance != null:
			temp_instance.queue_free()
		return null

	var lib := AnimationLibrary.new()
	var anim_names: PackedStringArray = src_player.get_animation_list()
	for anim_name_raw: String in anim_names:
		var anim: Animation = src_player.get_animation(anim_name_raw)
		if anim == null:
			continue
		var clean_name: String = anim_name_raw
		if clean_name.contains("/"):
			clean_name = clean_name.get_slice("/", 1)
		if clean_name == "RESET":
			continue

		var copy: Animation = anim.duplicate(true) as Animation
		if copy == null:
			continue
		if clean_name in LOOPING_CLIPS:
			copy.loop_mode = Animation.LOOP_LINEAR
		else:
			copy.loop_mode = Animation.LOOP_NONE
		if not lib.has_animation(clean_name):
			lib.add_animation(clean_name, copy)

	if temp_instance != null:
		temp_instance.queue_free()

	if lib.get_animation_list().is_empty():
		push_warning("[HenryAnimLib] No animations extracted from %s" % HENRY_GLB_PATH)
		return null

	var dir_err: int = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://animations"))
	if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
		push_warning("[HenryAnimLib] Could not create res://animations folder (err=%d)" % dir_err)

	var save_err: int = ResourceSaver.save(lib, HENRY_LIB_PATH)
	if save_err != OK:
		push_warning("[HenryAnimLib] Failed to save %s (err=%d)" % [HENRY_LIB_PATH, save_err])
	else:
		print("[HenryAnimLib] Saved %d animations to %s" % [lib.get_animation_list().size(), HENRY_LIB_PATH])

	return lib


static func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for ch: Node in node.get_children():
		var found: AnimationPlayer = _find_animation_player(ch)
		if found != null:
			return found
	return null
