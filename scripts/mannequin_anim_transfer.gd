@tool
extends Node

## Transfers ONLY Idle, Run, Walk, and Wave from res://1234/vd-mannequin-man.glb
## onto Henry's Skeleton3D (Henry_Rig_18) AnimationPlayer without modifying the
## soldier's mesh, textures, materials, weapons, collision, or hierarchy.
## Saves retargeted Animation resources into res://rihan_anims/:
##   - res://rihan_anims/idle.res   (LOOP_LINEAR)
##   - res://rihan_anims/run.res    (LOOP_LINEAR)
##   - res://rihan_anims/walk.res   (LOOP_LINEAR)
##   - res://rihan_anims/wave.res   (LOOP_NONE)

const MANNEQUIN_GLB_PATH: String = "res://1234/vd-mannequin-man.glb"
const OUT_DIR: String = "res://rihan_anims"
const TARGET_SKEL_PATH: String = "Sketchfab_model/root/GLTF_SceneRootNode/Henry_Rig_18/GLTF_created_0/Skeleton3D"

const CLIP_MAP: Dictionary = {
	"Idle": {"out_name": "idle", "loop": Animation.LOOP_LINEAR},
	"Run": {"out_name": "run", "loop": Animation.LOOP_LINEAR},
	"Walk": {"out_name": "walk", "loop": Animation.LOOP_LINEAR},
	"Wave": {"out_name": "wave", "loop": Animation.LOOP_NONE},
}

# Verified exact bone mapping: Mannequin (Mixamo 65-bone, +Z forward, identity rest)
# -> Henry_Rig_18 (18-bone, -Z forward, rotated rest axes)
const BONE_MAP: Dictionary = {
	"Hips": "Hips_16",
	"Spine": "Spine_9",
	"Spine2": "Chest_8",
	"Neck": "Neck_7",
	"Head": "Head_6",
	"LeftArm": "ArmL_2",
	"LeftForeArm": "ForeL_1",
	"LeftHand": "HandL_0",
	"RightArm": "ArmR_5",
	"RightForeArm": "ForeR_4",
	"RightHand": "HandR_3",
	"LeftUpLeg": "ThighL_12",
	"LeftLeg": "ShinL_11",
	"LeftFoot": "FootL_10",
	"RightUpLeg": "ThighR_15",
	"RightLeg": "ShinR_14",
	"RightFoot": "FootR_13",
}


static func ensure_mannequin_anims_on(anim_player: AnimationPlayer, target_skel: Skeleton3D) -> Array[String]:
	var loaded_names: Array[String] = []
	if anim_player == null or target_skel == null:
		return loaded_names

	var lib: AnimationLibrary = null
	if anim_player.has_animation_library(""):
		lib = anim_player.get_animation_library("")
	else:
		lib = AnimationLibrary.new()
		anim_player.add_animation_library("", lib)

	# First check if all 4 .res files already exist in res://rihan_anims/
	var all_exist: bool = true
	for src_name_var in CLIP_MAP.keys():
		var cfg: Dictionary = CLIP_MAP[src_name_var] as Dictionary
		var out_name: String = String(cfg["out_name"])
		var res_path: String = "%s/%s.res" % [OUT_DIR, out_name]
		if not ResourceLoader.exists(res_path):
			all_exist = false
			break

	if all_exist:
		for src_name_var in CLIP_MAP.keys():
			var cfg: Dictionary = CLIP_MAP[src_name_var] as Dictionary
			var out_name: String = String(cfg["out_name"])
			var res_path: String = "%s/%s.res" % [OUT_DIR, out_name]
			var anim_res: Resource = ResourceLoader.load(res_path)
			if anim_res is Animation:
				var anim: Animation = anim_res as Animation
				anim.loop_mode = int(cfg["loop"]) as Animation.LoopMode
				if lib.has_animation(out_name):
					lib.remove_animation(out_name)
				lib.add_animation(out_name, anim)
				loaded_names.append(out_name)
		return loaded_names

	# Extract, retarget onto Henry_Rig_18, save .res files (mannequin is never added to scene tree!)
	return _extract_retarget_and_save(lib, target_skel)


static func _extract_retarget_and_save(target_lib: AnimationLibrary, target_skel: Skeleton3D) -> Array[String]:
	var loaded_names: Array[String] = []
	var packed: Resource = ResourceLoader.load(MANNEQUIN_GLB_PATH)
	if not (packed is PackedScene):
		push_warning("[MannequinTransfer] Failed to load %s" % MANNEQUIN_GLB_PATH)
		return loaded_names

	var temp_inst: Node = (packed as PackedScene).instantiate()
	var src_ap: AnimationPlayer = _find_animation_player(temp_inst)
	var src_skel: Skeleton3D = _find_skeleton(temp_inst)
	if src_ap == null or src_skel == null:
		push_warning("[MannequinTransfer] Missing AnimationPlayer or Skeleton3D in %s" % MANNEQUIN_GLB_PATH)
		temp_inst.queue_free()
		return loaded_names

	var src_hips_idx: int = src_skel.find_bone("Hips")
	var src_hips_rest_y: float = src_skel.get_bone_rest(src_hips_idx).origin.y if src_hips_idx >= 0 else 0.961
	var dst_hips_idx: int = target_skel.find_bone("Hips_16")
	var dst_hips_rest: Vector3 = target_skel.get_bone_rest(dst_hips_idx).origin if dst_hips_idx >= 0 else Vector3(0.0, 0.938, 0.0)
	var y_scale: float = (dst_hips_rest.y / maxf(0.01, src_hips_rest_y))

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))

	var unmapped_logged: Dictionary = {}
	var q_face := Quaternion(Vector3.UP, PI) # Mannequin +Z forward -> Henry -Z forward
	var q_face_inv: Quaternion = q_face.inverse()

	for src_name_var in CLIP_MAP.keys():
		var src_name: String = String(src_name_var)
		if not src_ap.has_animation(src_name):
			push_warning("[MannequinTransfer] Clip '%s' not found in %s" % [src_name, MANNEQUIN_GLB_PATH])
			continue

		var cfg: Dictionary = CLIP_MAP[src_name] as Dictionary
		var out_name: String = String(cfg["out_name"])
		var src_anim: Animation = src_ap.get_animation(src_name)
		var out_anim := Animation.new()
		out_anim.resource_name = out_name
		out_anim.length = src_anim.length
		out_anim.loop_mode = int(cfg["loop"]) as Animation.LoopMode

		# Check if Spine1 track exists so we can fold Spine1 * Spine2 smoothly into Chest_8
		var spine1_track_idx: int = -1
		for ti in range(src_anim.get_track_count()):
			if src_anim.track_get_type(ti) == Animation.TYPE_ROTATION_3D:
				var p: String = String(src_anim.track_get_path(ti))
				if p.ends_with(":Spine1"):
					spine1_track_idx = ti
					break

		for ti in range(src_anim.get_track_count()):
			var t_type: Animation.TrackType = src_anim.track_get_type(ti)
			var full_path: String = String(src_anim.track_get_path(ti))
			if not full_path.contains(":"):
				continue
			var src_bone: String = full_path.get_slice(":", 1)

			if src_bone == "Spine1":
				continue # Folded into Chest_8 below

			if not BONE_MAP.has(src_bone):
				unmapped_logged[src_bone] = true
				continue

			var dst_bone: String = String(BONE_MAP[src_bone])
			var dst_idx: int = target_skel.find_bone(dst_bone)
			if dst_idx < 0:
				unmapped_logged[dst_bone] = true
				continue

			var dst_path := NodePath("%s:%s" % [TARGET_SKEL_PATH, dst_bone])
			var key_count: int = src_anim.track_get_key_count(ti)

			if t_type == Animation.TYPE_ROTATION_3D:
				var dst_rest_q: Quaternion = target_skel.get_bone_rest(dst_idx).basis.get_rotation_quaternion()
				var dst_global_rest_q: Quaternion = target_skel.get_bone_global_rest(dst_idx).basis.get_rotation_quaternion()
				var dst_g_inv: Quaternion = dst_global_rest_q.inverse()

				var new_ti: int = out_anim.add_track(Animation.TYPE_ROTATION_3D)
				out_anim.track_set_path(new_ti, dst_path)
				out_anim.track_set_interpolation_type(new_ti, src_anim.track_get_interpolation_type(ti))
				for k in range(key_count):
					var t: float = src_anim.track_get_key_time(ti, k)
					var q_m: Quaternion = src_anim.track_get_key_value(ti, k) as Quaternion
					if src_bone == "Spine2" and spine1_track_idx >= 0:
						var q_s1: Quaternion = src_anim.rotation_track_interpolate(spine1_track_idx, t)
						q_m = (q_s1 * q_m).normalized()
					# Convert Mannequin +Z world delta -> Henry -Z world delta -> Henry local bone rest basis
					var q_delta_h: Quaternion = (q_face * q_m * q_face_inv).normalized()
					var q_local: Quaternion = (dst_rest_q * (dst_g_inv * q_delta_h * dst_global_rest_q)).normalized()
					out_anim.rotation_track_insert_key(new_ti, t, q_local)

			elif t_type == Animation.TYPE_POSITION_3D and src_bone == "Hips":
				# Lock horizontal X/Z strictly to Henry's Hips_16 rest (no root-motion snap-back); keep vertical Y bob
				var new_ti: int = out_anim.add_track(Animation.TYPE_POSITION_3D)
				out_anim.track_set_path(new_ti, dst_path)
				out_anim.track_set_interpolation_type(new_ti, src_anim.track_get_interpolation_type(ti))
				for k in range(key_count):
					var t: float = src_anim.track_get_key_time(ti, k)
					var p_m: Vector3 = src_anim.track_get_key_value(ti, k) as Vector3
					var new_y: float = dst_hips_rest.y + (p_m.y - src_hips_rest_y) * y_scale
					out_anim.position_track_insert_key(new_ti, t, Vector3(dst_hips_rest.x, new_y, dst_hips_rest.z))

		var res_path: String = "%s/%s.res" % [OUT_DIR, out_name]
		var err: int = ResourceSaver.save(out_anim, res_path)
		if err == OK:
			print("[MannequinTransfer] Saved %s (len=%.2fs, loop=%d, tracks=%d)" % [
				res_path, out_anim.length, int(out_anim.loop_mode), out_anim.get_track_count()
			])
		else:
			push_warning("[MannequinTransfer] Failed saving %s (err=%d)" % [res_path, err])

		if target_lib.has_animation(out_name):
			target_lib.remove_animation(out_name)
		target_lib.add_animation(out_name, out_anim)
		loaded_names.append(out_name)

	if not unmapped_logged.is_empty():
		var list_arr: PackedStringArray = PackedStringArray()
		for bname_var in unmapped_logged.keys():
			list_arr.append(String(bname_var))
		list_arr.sort()
		print("[MannequinTransfer] Unmapped mannequin bones skipped (not present on Henry_Rig_18): %s" % ", ".join(list_arr))

	temp_inst.queue_free()
	return loaded_names


static func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for ch: Node in node.get_children():
		var found: AnimationPlayer = _find_animation_player(ch)
		if found != null:
			return found
	return null


static func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for ch: Node in node.get_children():
		var found: Skeleton3D = _find_skeleton(ch)
		if found != null:
			return found
	return null
