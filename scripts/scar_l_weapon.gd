extends Node3D

## Third-person GTA-style SCAR-L weapon system attached to Player via WeaponGrip
## (NOT glued to Camera3D). Starts unequipped until picked up from
## WeaponPickup_SCAR.tscn (Press E).
##
## Verified gun.glb raw geometry:
##   - Barrel & muzzle tip: -Y (avg X=1.89, Y=-43.77, Z=1.98)
##   - Buttstock rear:      +Y (avg X=1.96, Y=+43.77, Z=-1.36)
##   - Top optic / rail:    +Z (up to +18.74)
##   - Magazine / grip:     -Z (down to -18.74)
##   - Sketchfab_model carries a diagonal matrix; neutralized on _ready().
## Applying Basis(UP, PI) * Basis(RIGHT, -PI/2) maps raw -Y -> -Z (forward),
## +Z -> +Y (up), and -X -> +X (right), with barrel centerline shifted to X=0.
##
## Spawns a BoneAttachment3D ('RightHandAttachment' on 'hand_R.000_076') and
## drives two-handed analytical IK in Player.gd so both hands physically grip
## PistolGripPoint and ForeGripPoint in Carry and Aim/Fire poses with zero jitter.

@export_group("Weapon State")
@export var start_equipped: bool = false
@export var bullet_scene: PackedScene = preload("res://Bullet.tscn")
@export var right_hand_bone_name: String = "HandR_3"

@export_group("Hand Bone Grip Calibration")
@export var grip_offset: Vector3 = Vector3(-0.04, 0.08, 0.05)
@export var grip_rotation_deg: Vector3 = Vector3(0.0, 0.0, -90.0)
@export var equipped_scale_multiplier: float = 1.45
@export var aim_blend_speed: float = 14.0
@export var aim_hold_after_fire: float = 0.45
@export var aim_track_crosshair: bool = true

@export_group("Firing, Damage & Physics")
@export var fire_rate: float = 0.09 # ~667 RPM ("dhur-dhur")
@export var bullet_speed: float = 180.0
@export var damage: float = 28.0
@export var hit_impulse: float = 14.0
@export var shoot_range: float = 220.0
@export var hit_collision_mask: int = 1 | 2

@export_group("Ammo & Reload")
@export var unlimited_ammo: bool = true
@export var magazine_size: int = 30
@export var current_ammo: int = 30
@export var reserve_ammo: int = 120
@export var reload_time: float = 1.8

@export_group("Pickup / Drop (E Toggle)")
@export var pickup_scene: PackedScene = preload("res://WeaponPickup_SCAR.tscn")
@export var drop_forward_distance: float = 1.65
@export var toggle_cooldown: float = 0.5

@export_group("Model Orientation & Sockets")
@export var model_scale: float = 0.0078
@export var model_yaw_fix_deg: float = 0.0
@export var model_roll_fix_deg: float = 0.0
@export var model_center_raw_x: float = 1.9
@export var muzzle_local_offset: Vector3 = Vector3(0.0, 0.0154, -0.3564)
@export var pistol_grip_local_offset: Vector3 = Vector3(0.0, -0.061, 0.137)
@export var foregrip_local_offset: Vector3 = Vector3(0.0, -0.018, -0.088)

@export_group("Recoil & Camera Shake")
@export var recoil_kick_back: float = 0.055
@export var recoil_kick_up_rad: float = 0.085
@export var recoil_recover_speed: float = 22.0
@export var camera_kick_pitch: float = 0.011
@export var camera_kick_yaw_jitter: float = 0.004

@export_group("Audio (Optional External Overrides)")
@export var gunshot_stream: AudioStream
@export var empty_click_stream: AudioStream
@export var reload_stream: AudioStream
@export var pickup_stream: AudioStream

@export_group("Effects & Debug")
@export var max_bullet_holes: int = 24
@export var debug_aim: bool = false

@onready var recoil_pivot: Node3D = get_node_or_null("WeaponRecoilPivot") as Node3D
@onready var gun_model: Node3D = get_node_or_null("WeaponRecoilPivot/GunModel") as Node3D
@onready var pistol_grip_point: Marker3D = get_node_or_null("WeaponRecoilPivot/PistolGripPoint") as Marker3D
@onready var foregrip_point: Marker3D = get_node_or_null("WeaponRecoilPivot/ForeGripPoint") as Marker3D
@onready var muzzle_point: Marker3D = get_node_or_null("WeaponRecoilPivot/MuzzlePoint") as Marker3D
@onready var muzzle_light: OmniLight3D = get_node_or_null("WeaponRecoilPivot/MuzzlePoint/MuzzleLight") as OmniLight3D
@onready var muzzle_flash_particles: CPUParticles3D = get_node_or_null("WeaponRecoilPivot/MuzzlePoint/MuzzleFlashParticles") as CPUParticles3D
@onready var gunshot_audio: AudioStreamPlayer3D = get_node_or_null("WeaponRecoilPivot/MuzzlePoint/GunshotAudio") as AudioStreamPlayer3D
@onready var utility_audio: AudioStreamPlayer3D = get_node_or_null("WeaponRecoilPivot/UtilityAudio") as AudioStreamPlayer3D

var is_equipped: bool = false
var _player: CharacterBody3D = null
var _camera: Camera3D = null
var _camera_pivot: Node3D = null
var _hand_bone_attach: BoneAttachment3D = null

var _fire_cooldown: float = 0.0
var _empty_click_cooldown: float = 0.0
var _flash_timer: float = 0.0
var _is_reloading: bool = false
var _reload_timer: float = 0.0
var _equip_drop_cooldown: float = 0.0

var _aim_blend: float = 0.0
var _aim_hold_timer: float = 0.0

var _recoil_pos: Vector3 = Vector3.ZERO
var _recoil_rot: Vector3 = Vector3.ZERO
var _cam_kick_offset: Vector2 = Vector2.ZERO

# Shared lightweight VFX resources (RX 580 friendly)
var _spark_mesh: BoxMesh = null
var _hole_mesh: QuadMesh = null
var _bullet_holes: Array[MeshInstance3D] = []

# Optional debug aim line (only allocated/visible when debug_aim = true)
var _debug_line_instance: MeshInstance3D = null
var _debug_immediate: ImmediateMesh = null
var _warned_missing_bullet: bool = false
var _warned_missing_muzzle: bool = false

# Minimal HUD
var _hud_layer: CanvasLayer = null
var _ammo_label: Label = null
var _crosshair_lines: Array[ColorRect] = []
var _crosshair_spread: float = 0.0


func _ready() -> void:
	_player = get_parent() as CharacterBody3D
	if _player != null:
		_camera = _player.get_node_or_null("%Camera3D") as Camera3D
		_camera_pivot = _player.get_node_or_null("CameraPivot") as Node3D
		_setup_right_hand_bone_attachment()

	if bullet_scene == null:
		push_warning("[SCAR-L] bullet_scene is missing! Assign res://Bullet.tscn in the Inspector.")
		_warned_missing_bullet = true

	if muzzle_point != null:
		muzzle_point.position = muzzle_local_offset * equipped_scale_multiplier
	else:
		push_warning("[SCAR-L] MuzzlePoint Marker3D is missing under WeaponGrip/WeaponRecoilPivot!")
		_warned_missing_muzzle = true

	if pistol_grip_point != null:
		pistol_grip_point.position = pistol_grip_local_offset * equipped_scale_multiplier
	if foregrip_point != null:
		foregrip_point.position = foregrip_local_offset * equipped_scale_multiplier

	_align_gun_model()
	_align_muzzle_to_barrel_aabb()
	_setup_shared_vfx()
	_setup_muzzle_effects()
	_setup_audio_fallbacks()
	_build_hud()

	is_equipped = start_equipped
	visible = is_equipped
	scale = Vector3.ONE
	if _hud_layer != null:
		_hud_layer.visible = is_equipped
	_update_hud_text()


func _setup_right_hand_bone_attachment() -> void:
	if _player == null:
		return
	var skel: Skeleton3D = null
	if _player.has_method("get_skeleton_node"):
		skel = _player.call("get_skeleton_node") as Skeleton3D
	if skel == null:
		skel = _find_skeleton(_player)
	if skel == null:
		push_warning("[SCAR-L] Could not find Skeleton3D on Player.")
		return

	var existing := skel.get_node_or_null("RightHandAttachment") as BoneAttachment3D
	if existing != null:
		_hand_bone_attach = existing
		return

	var bone_idx := skel.find_bone(right_hand_bone_name)
	if bone_idx < 0:
		for i in range(skel.get_bone_count()):
			var bname: String = String(skel.get_bone_name(i))
			if bname.begins_with("HandR") or bname.begins_with("hand_R"):
				bone_idx = i
				break
	if bone_idx < 0:
		push_warning("[SCAR-L] Right-hand bone '%s' not found in Skeleton3D." % right_hand_bone_name)
		return

	_hand_bone_attach = BoneAttachment3D.new()
	_hand_bone_attach.name = "RightHandAttachment"
	_hand_bone_attach.bone_name = skel.get_bone_name(bone_idx)
	skel.add_child(_hand_bone_attach)
	print("[SCAR-L] Attached RightHandAttachment to Skeleton3D bone: %s" % _hand_bone_attach.bone_name)

	# Reparent WeaponGrip cleanly onto RightHandAttachment so the rifle follows Henry's hand directly
	call_deferred("_reparent_to_hand_attachment")


func _reparent_to_hand_attachment() -> void:
	if _hand_bone_attach == null or get_parent() == _hand_bone_attach:
		return
	reparent(_hand_bone_attach, false)
	position = grip_offset
	rotation_degrees = grip_rotation_deg
	scale = Vector3.ONE


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for ch in node.get_children():
		var found := _find_skeleton(ch)
		if found != null:
			return found
	return null


func _align_gun_model() -> void:
	if gun_model == null:
		return
	# Neutralize Sketchfab_model's diagonal matrix if it exists as a child node
	var sk_model := gun_model.find_child("Sketchfab_model", false, false) as Node3D
	if sk_model != null:
		sk_model.transform = Transform3D.IDENTITY

	# Verified raw gun.glb coordinates:
	#   -Y = barrel/muzzle tip (-43.77)   +Y = buttstock rear (+43.77)
	#   +Z = optic/top rail (+18.74)      -Z = magazine/grip (-18.74)
	#   Centerline X = +1.9
	# Basis(UP, PI) * Basis(RIGHT, -PI/2) maps:
	#   raw (1,0,0) -> (-1,0,0)
	#   raw (0,1,0) -> (0,0,+1)  so barrel (-Y) points straight along -Z!
	#   raw (0,0,1) -> (0,+1,0)  so optic (+Z) faces UP (+Y) and magazine faces DOWN (-Y)!
	var b := Basis(Vector3.UP, PI) * Basis(Vector3.RIGHT, -PI * 0.5)
	if absf(model_yaw_fix_deg) > 0.01:
		b = Basis(Vector3.UP, deg_to_rad(model_yaw_fix_deg)) * b
	if absf(model_roll_fix_deg) > 0.01:
		b = b * Basis(Vector3.FORWARD, deg_to_rad(model_roll_fix_deg))
	var eff_scale: float = model_scale * equipped_scale_multiplier
	var center_shift := Vector3(model_center_raw_x * eff_scale, 0.0, 0.0)
	gun_model.transform = Transform3D(b.scaled(Vector3.ONE * eff_scale), center_shift)


func _align_muzzle_to_barrel_aabb() -> void:
	if muzzle_point == null or gun_model == null or recoil_pivot == null:
		return
	# Compute combined AABB of all meshes inside gun_model in WeaponRecoilPivot local space
	# so MuzzlePoint sits strictly at the frontmost barrel tip (-Z), never at trigger/stock.
	var min_z: float = INF
	var min_x: float = INF
	var max_x: float = -INF
	var found_any: bool = false
	var stack: Array[Node] = [gun_model]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch: Node in cur.get_children():
			stack.push_back(ch)
		if not (cur is MeshInstance3D):
			continue
		var mi := cur as MeshInstance3D
		if mi.mesh == null:
			continue
		var aabb: AABB = mi.mesh.get_aabb()
		var xf_to_pivot: Transform3D = _relative_transform(mi, recoil_pivot)
		for xi in range(2):
			for yi in range(2):
				for zi in range(2):
					var corner := Vector3(
						aabb.position.x + aabb.size.x * float(xi),
						aabb.position.y + aabb.size.y * float(yi),
						aabb.position.z + aabb.size.z * float(zi)
					)
					var p: Vector3 = xf_to_pivot * corner
					found_any = true
					if p.z < min_z:
						min_z = p.z
					if p.x < min_x:
						min_x = p.x
					if p.x > max_x:
						max_x = p.x

	if found_any:
		var barrel_y: float = muzzle_local_offset.y * equipped_scale_multiplier
		var barrel_x: float = (min_x + max_x) * 0.5
		if absf(barrel_x) > 0.05:
			barrel_x = 0.0
		muzzle_point.position = Vector3(barrel_x, barrel_y, min_z - 0.022)
		print("[SCAR-L] MuzzlePoint aligned to barrel tip AABB: %s" % str(muzzle_point.position))


func _relative_transform(node: Node3D, ancestor: Node3D) -> Transform3D:
	var acc := Transform3D.IDENTITY
	var cur: Node = node
	while cur != null and cur != ancestor:
		if cur is Node3D:
			acc = (cur as Node3D).transform * acc
		cur = cur.get_parent()
	return acc


func _setup_shared_vfx() -> void:
	var spark_mat := StandardMaterial3D.new()
	spark_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	spark_mat.albedo_color = Color(1.0, 0.82, 0.35, 1.0)
	_spark_mesh = BoxMesh.new()
	_spark_mesh.size = Vector3(0.032, 0.032, 0.085)
	_spark_mesh.material = spark_mat

	var hole_mat := StandardMaterial3D.new()
	hole_mat.albedo_color = Color(0.06, 0.06, 0.06, 0.9)
	hole_mat.roughness = 0.95
	hole_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_hole_mesh = QuadMesh.new()
	_hole_mesh.size = Vector2(0.09, 0.09)
	_hole_mesh.material = hole_mat


func _setup_muzzle_effects() -> void:
	if muzzle_light != null:
		muzzle_light.light_color = Color(1.0, 0.66, 0.24)
		muzzle_light.light_energy = 6.0
		muzzle_light.omni_range = 6.0
		muzzle_light.shadow_enabled = false
		muzzle_light.visible = false

	if muzzle_flash_particles != null:
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.albedo_color = Color(1.0, 0.72, 0.25, 0.75)
		var sphere := SphereMesh.new()
		sphere.radius = 0.065
		sphere.height = 0.13
		sphere.radial_segments = 6
		sphere.rings = 4
		sphere.material = mat
		muzzle_flash_particles.mesh = sphere
		muzzle_flash_particles.one_shot = true
		muzzle_flash_particles.explosiveness = 1.0
		muzzle_flash_particles.amount = 6
		muzzle_flash_particles.lifetime = 0.055
		muzzle_flash_particles.direction = Vector3(0.0, 0.0, -1.0)
		muzzle_flash_particles.spread = 22.0
		muzzle_flash_particles.initial_velocity_min = 3.0
		muzzle_flash_particles.initial_velocity_max = 6.5
		muzzle_flash_particles.gravity = Vector3.ZERO
		muzzle_flash_particles.scale_amount_min = 0.6
		muzzle_flash_particles.scale_amount_max = 1.35
		muzzle_flash_particles.emitting = false


func _setup_audio_fallbacks() -> void:
	if gunshot_stream == null:
		gunshot_stream = _generate_gunshot_wav()
	if empty_click_stream == null:
		empty_click_stream = _generate_click_wav(1800.0, 0.045, 0.35)
	if reload_stream == null:
		reload_stream = _generate_reload_wav()
	if pickup_stream == null:
		pickup_stream = _generate_pickup_wav()

	if gunshot_audio != null:
		gunshot_audio.stream = gunshot_stream
		gunshot_audio.max_distance = 130.0
	if utility_audio != null:
		utility_audio.max_distance = 40.0


func _generate_gunshot_wav() -> AudioStreamWAV:
	var mix_rate := 22050
	var dur := 0.16
	var samples := int(mix_rate * dur)
	var data := PackedByteArray()
	data.resize(samples * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 91188
	var lp := 0.0
	for i in range(samples):
		var t := float(i) / float(mix_rate)
		var env := exp(-t * 28.0)
		var crack := exp(-t * 95.0)
		var noise := rng.randf_range(-1.0, 1.0)
		lp = lerpf(lp, noise, 0.42)
		var thump := sin(TAU * lerpf(150.0, 52.0, clampf(t / 0.09, 0.0, 1.0)) * t) * exp(-t * 32.0)
		var s := clampf((noise * 0.55 * crack + lp * 0.7 * env + thump * 0.65) * 0.85, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.data = data
	return wav


func _generate_click_wav(freq: float, dur: float, gain: float) -> AudioStreamWAV:
	var mix_rate := 22050
	var samples := int(mix_rate * dur)
	var data := PackedByteArray()
	data.resize(samples * 2)
	for i in range(samples):
		var t := float(i) / float(mix_rate)
		var env := exp(-t * 80.0)
		var s := clampf(sin(TAU * freq * t) * env * gain, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.data = data
	return wav


func _generate_reload_wav() -> AudioStreamWAV:
	var mix_rate := 22050
	var dur := 0.35
	var samples := int(mix_rate * dur)
	var data := PackedByteArray()
	data.resize(samples * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 420
	for i in range(samples):
		var t := float(i) / float(mix_rate)
		var env1 := exp(-absf(t - 0.06) * 90.0)
		var env2 := exp(-absf(t - 0.24) * 75.0)
		var clack := rng.randf_range(-1.0, 1.0) * (env1 * 0.4 + env2 * 0.55)
		var tone := sin(TAU * 420.0 * t) * env1 * 0.25 + sin(TAU * 680.0 * t) * env2 * 0.25
		var s := clampf(clack + tone, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.data = data
	return wav


func _generate_pickup_wav() -> AudioStreamWAV:
	var mix_rate := 22050
	var dur := 0.22
	var samples := int(mix_rate * dur)
	var data := PackedByteArray()
	data.resize(samples * 2)
	for i in range(samples):
		var t := float(i) / float(mix_rate)
		var freq := 520.0 if t < 0.09 else 780.0
		var env := exp(-fmod(t, 0.09) * 20.0) * 0.45
		var s := clampf(sin(TAU * freq * t) * env, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.data = data
	return wav


func _build_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "ScarLHUD"
	_hud_layer.layer = 10
	add_child(_hud_layer)

	var screen_root := Control.new()
	screen_root.name = "CrosshairRoot"
	screen_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	screen_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud_layer.add_child(screen_root)

	# 4 reticle ticks + crisp center dot, anchored strictly to screen viewport center
	for sz: Vector2 in [Vector2(2, 10), Vector2(2, 10), Vector2(10, 2), Vector2(10, 2), Vector2(3, 3)]:
		var rect := ColorRect.new()
		rect.color = Color(1.0, 1.0, 1.0, 0.92)
		rect.size = sz
		rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		screen_root.add_child(rect)
		_crosshair_lines.append(rect)

	_ammo_label = Label.new()
	_ammo_label.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_ammo_label.offset_left = -220.0
	_ammo_label.offset_top = -62.0
	_ammo_label.offset_right = -24.0
	_ammo_label.offset_bottom = -20.0
	_ammo_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_ammo_label.add_theme_font_size_override("font_size", 28)
	_ammo_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.85, 0.95))
	_ammo_label.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.75))
	_ammo_label.add_theme_constant_override("shadow_offset_x", 2)
	_ammo_label.add_theme_constant_override("shadow_offset_y", 2)
	_hud_layer.add_child(_ammo_label)


func set_equipped_state(equipped: bool) -> void:
	is_equipped = equipped
	visible = is_equipped
	if _hud_layer != null:
		_hud_layer.visible = is_equipped
	_update_hud_text()


func equip_scar() -> void:
	if _equip_drop_cooldown > 0.0:
		return
	_equip_drop_cooldown = toggle_cooldown
	set_equipped_state(true)
	if unlimited_ammo:
		current_ammo = magazine_size
		_is_reloading = false
		_reload_timer = 0.0
	if _player != null and _player.has_method("set_armed"):
		_player.call("set_armed", true, true)
	if utility_audio != null and pickup_stream != null:
		utility_audio.stream = pickup_stream
		utility_audio.pitch_scale = 1.0
		utility_audio.play()
	_update_hud_text()


func drop_scar() -> void:
	if not is_equipped or _equip_drop_cooldown > 0.0:
		return
	_equip_drop_cooldown = toggle_cooldown
	_is_reloading = false
	_reload_timer = 0.0
	set_equipped_state(false)
	if _player != null and _player.has_method("set_armed"):
		_player.call("set_armed", false, true)

	if pickup_scene != null and _player != null:
		var scene_root: Node = get_tree().current_scene
		if scene_root != null:
			var dropped: Node = pickup_scene.instantiate()
			if dropped is Node3D:
				var d3: Node3D = dropped as Node3D
				var fwd: Vector3 = -_player.global_transform.basis.z
				fwd.y = 0.0
				fwd = fwd.normalized() if fwd.length_squared() > 0.001 else Vector3.FORWARD
				if "pickup_cooldown" in d3:
					d3.set("pickup_cooldown", toggle_cooldown)
				scene_root.add_child(d3)
				d3.global_position = _player.global_position + fwd * drop_forward_distance + Vector3(0.0, 0.08, 0.0)


func can_pickup_now() -> bool:
	return (not is_equipped) and _equip_drop_cooldown <= 0.0


func _unhandled_input(event: InputEvent) -> void:
	if not _is_player_active():
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_R and is_equipped and not unlimited_ammo:
			_start_reload()
		elif is_equipped and _equip_drop_cooldown <= 0.0:
			var pressed_interact: bool = false
			if InputMap.has_action("interact") and event.is_action_pressed("interact"):
				pressed_interact = true
			elif event.keycode == KEY_E:
				pressed_interact = true
			if pressed_interact:
				drop_scar()
				get_viewport().set_input_as_handled()


func _is_player_active() -> bool:
	if _player != null and not _player.visible:
		return false
	if _camera != null and not _camera.current:
		return false
	return true


func _process(delta: float) -> void:
	if _equip_drop_cooldown > 0.0:
		_equip_drop_cooldown = maxf(0.0, _equip_drop_cooldown - delta)

	var show_weapon := is_equipped and _is_player_active()
	visible = show_weapon
	if _hud_layer != null:
		_hud_layer.visible = show_weapon
	if _debug_line_instance != null:
		_debug_line_instance.visible = show_weapon and debug_aim
	if not show_weapon:
		if _player != null and _player.has_method("set_weapon_pose"):
			_player.call("set_weapon_pose", false, 0.0, 0.0)
		return

	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	var wants_aim_btn := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) and captured
	var wants_fire := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and captured

	# Bind aim blend strictly to holding Right-Click (zero stuck ADS hold after release!)
	if wants_aim_btn:
		_aim_hold_timer = 0.0
		_aim_blend = lerpf(_aim_blend, 1.0, 1.0 - exp(-aim_blend_speed * delta))
	else:
		_aim_hold_timer = 0.0
		_aim_blend = 0.0
	if _is_reloading and not wants_aim_btn:
		_aim_blend = 0.0

	# Update WeaponGrip transform on RightHandAttachment (HandR_3) with calibrated grip offset
	var target_aim := _get_crosshair_world_target()
	_update_weapon_grip_transform(target_aim)

	# Sync armed/aim state to Player (keeps Henry playing rifle_idle_aiming vs rifle_idle)
	if _player != null and _player.has_method("set_weapon_pose"):
		var pitch_node: Node3D = _camera_pivot if _camera_pivot != null else _camera
		var aim_pitch: float = pitch_node.rotation.x if pitch_node != null else 0.0
		_player.call("set_weapon_pose", true, _aim_blend, aim_pitch)

	# Optional debug aim line from MuzzlePoint to crosshair target
	_update_debug_aim_line(target_aim)

	# Muzzle light flicker timeout
	if _flash_timer > 0.0:
		_flash_timer -= delta
		if _flash_timer <= 0.0 and muzzle_light != null:
			muzzle_light.visible = false

	# Reload timer
	if _is_reloading:
		_reload_timer -= delta
		if _reload_timer <= 0.0:
			_finish_reload()

	# Full-auto firing
	if _fire_cooldown > 0.0:
		_fire_cooldown -= delta
	if _empty_click_cooldown > 0.0:
		_empty_click_cooldown -= delta

	if wants_fire and not _is_reloading:
		if (unlimited_ammo or current_ammo > 0) and _fire_cooldown <= 0.0:
			_fire_shot(target_aim)
			_fire_cooldown = fire_rate
		elif not unlimited_ammo and current_ammo <= 0:
			if reserve_ammo > 0:
				_start_reload()
			elif _empty_click_cooldown <= 0.0:
				_empty_click_cooldown = 0.25
				if utility_audio != null and empty_click_stream != null:
					utility_audio.stream = empty_click_stream
					utility_audio.pitch_scale = randf_range(0.95, 1.05)
					utility_audio.play()

	# Recoil & reload recovery on WeaponRecoilPivot
	var target_pos := Vector3(0.0, -0.09, 0.03) if _is_reloading else Vector3.ZERO
	var target_rot := Vector3(-0.55, 0.25, -0.18) if _is_reloading else Vector3.ZERO
	var rec_alpha := minf(1.0, recoil_recover_speed * delta)
	_recoil_pos = _recoil_pos.lerp(target_pos, rec_alpha)
	_recoil_rot = _recoil_rot.lerp(target_rot, rec_alpha)
	if recoil_pivot != null:
		recoil_pivot.position = _recoil_pos
		recoil_pivot.rotation = _recoil_rot

	# Settle subtle camera punch smoothly within ~0.12s
	var pitch_target: Node3D = _camera_pivot if _camera_pivot != null else _camera
	if pitch_target != null and _cam_kick_offset.length_squared() > 0.0000005:
		var recover_factor: float = 1.0 - exp(-26.0 * delta)
		var recover := _cam_kick_offset * recover_factor
		_cam_kick_offset -= recover
		pitch_target.rotation.x = clampf(pitch_target.rotation.x - recover.x, deg_to_rad(-65.0), deg_to_rad(55.0))

	_crosshair_spread = lerpf(_crosshair_spread, 0.0, minf(1.0, 12.0 * delta))
	_update_crosshair()


func _update_weapon_grip_transform(aim_target: Vector3) -> void:
	position = grip_offset
	scale = Vector3.ONE

	var local_grip_q: Quaternion = Basis.from_euler(Vector3(
		deg_to_rad(grip_rotation_deg.x),
		deg_to_rad(grip_rotation_deg.y),
		deg_to_rad(grip_rotation_deg.z)
	)).orthonormalized().get_rotation_quaternion()

	if _hand_bone_attach != null and get_parent() == _hand_bone_attach:
		# Default: follow HandR_3 bone animation directly; blend toward crosshair aim when aiming/firing
		var hand_q: Quaternion = (_hand_bone_attach.global_transform.basis.orthonormalized().get_rotation_quaternion() * local_grip_q)
		var final_q: Quaternion = hand_q
		if aim_track_crosshair and _aim_blend > 0.01 and global_position.distance_squared_to(aim_target) > 0.25:
			var to_aim: Vector3 = (aim_target - global_position).normalized()
			if absf(to_aim.dot(Vector3.UP)) < 0.99:
				var aim_q: Quaternion = Basis.looking_at(to_aim, Vector3.UP).orthonormalized().get_rotation_quaternion()
				final_q = hand_q.slerp(aim_q, _aim_blend)
		global_transform = Transform3D(Basis(final_q), global_position)
	else:
		rotation_degrees = grip_rotation_deg


func _get_crosshair_world_target() -> Vector3:
	if _camera == null:
		return global_position + (-global_transform.basis.z) * shoot_range
	var origin := _camera.global_position
	var fwd := -_camera.global_transform.basis.z
	var far_pt := origin + fwd * shoot_range
	var excludes: Array[RID] = []
	if _player != null:
		excludes.append(_player.get_rid())
	var space_state := get_world_3d().direct_space_state
	if space_state != null:
		var q := PhysicsRayQueryParameters3D.create(origin, far_pt, hit_collision_mask, excludes)
		q.collide_with_areas = false
		q.collide_with_bodies = true
		var hit := space_state.intersect_ray(q)
		if not hit.is_empty():
			return hit["position"]
	return far_pt


func _fire_shot(aim_target: Vector3) -> void:
	if bullet_scene == null:
		if not _warned_missing_bullet:
			push_warning("[SCAR-L] Cannot fire: bullet_scene (res://Bullet.tscn) is not assigned!")
			_warned_missing_bullet = true
		return

	if muzzle_point == null and not _warned_missing_muzzle:
		push_warning("[SCAR-L] MuzzlePoint missing; falling back to WeaponGrip origin.")
		_warned_missing_muzzle = true

	var scene_root := get_tree().current_scene
	if scene_root == null:
		return

	if unlimited_ammo:
		current_ammo = magazine_size
	else:
		current_ammo = maxi(0, current_ammo - 1)
	_update_hud_text()

	# Spawn real physical 3D bullet projectile from MuzzlePoint toward exact crosshair hit point
	var start_muzzle: Vector3 = muzzle_point.global_position if muzzle_point != null else global_position
	var cam_fwd: Vector3 = -_camera.global_transform.basis.z if _camera != null else -global_transform.basis.z
	var shot_dir: Vector3 = aim_target - start_muzzle
	if shot_dir.length_squared() < 0.01 or shot_dir.normalized().dot(cam_fwd) < 0.15:
		# Guard against firing backward if a wall sits closer than the muzzle tip
		shot_dir = cam_fwd
	shot_dir = shot_dir.normalized()

	var excludes: Array[RID] = []
	if _player != null:
		excludes.append(_player.get_rid())

	var bullet: Node = bullet_scene.instantiate()
	if bullet != null:
		if "speed" in bullet:
			bullet.set("speed", bullet_speed)
		scene_root.add_child(bullet)
		if bullet.has_method("init_bullet"):
			bullet.call("init_bullet", start_muzzle, shot_dir, excludes, self, damage, hit_impulse, hit_collision_mask)
		elif bullet is Node3D:
			(bullet as Node3D).global_position = start_muzzle
	else:
		push_warning("[SCAR-L] Failed to instantiate bullet_scene!")

	# Audio synced to exact frame the bullet spawns
	if gunshot_audio != null and gunshot_audio.stream != null:
		gunshot_audio.pitch_scale = randf_range(0.92, 1.08)
		gunshot_audio.play()

	# Warm flickering OmniLight3D + muzzle flash particles synced to bullet spawn
	_flash_timer = randf_range(0.04, 0.06)
	if muzzle_light != null:
		muzzle_light.light_energy = randf_range(4.2, 7.6)
		muzzle_light.visible = true
	if muzzle_flash_particles != null:
		muzzle_flash_particles.restart()
		muzzle_flash_particles.emitting = true

	# Recoil kick on WeaponRecoilPivot + character spine/shoulder vibration + camera punch
	_recoil_pos += Vector3(randf_range(-0.004, 0.004), randf_range(0.003, 0.008), recoil_kick_back)
	_recoil_rot += Vector3(recoil_kick_up_rad, randf_range(-0.012, 0.012), randf_range(-0.015, 0.015))
	_crosshair_spread = minf(18.0, _crosshair_spread + 6.5)

	if _player != null and _player.has_method("trigger_fire_recoil"):
		_player.call("trigger_fire_recoil", 1.0)

	var kick_node: Node3D = _camera_pivot if _camera_pivot != null else _camera
	if kick_node != null:
		kick_node.rotation.x = clampf(kick_node.rotation.x + camera_kick_pitch, deg_to_rad(-65.0), deg_to_rad(55.0))
		_cam_kick_offset.x += camera_kick_pitch
		if _player != null:
			_player.rotate_y(randf_range(-camera_kick_yaw_jitter, camera_kick_yaw_jitter))


func on_bullet_impact(pos: Vector3, normal: Vector3) -> void:
	_spawn_impact_sparks(pos, normal)
	_spawn_bullet_hole(pos, normal)


func _spawn_impact_sparks(pos: Vector3, normal: Vector3) -> void:
	var scene_root := get_tree().current_scene
	if scene_root == null:
		return
	var p := CPUParticles3D.new()
	p.one_shot = true
	p.explosiveness = 1.0
	p.amount = 10
	p.lifetime = 0.26
	p.mesh = _spark_mesh
	p.direction = normal
	p.spread = 55.0
	p.initial_velocity_min = 3.5
	p.initial_velocity_max = 8.0
	p.gravity = Vector3(0.0, -14.0, 0.0)
	p.scale_amount_min = 0.5
	p.scale_amount_max = 1.1
	scene_root.add_child(p)
	p.global_position = pos + normal * 0.03
	p.emitting = true
	get_tree().create_timer(0.35).timeout.connect(p.queue_free)


func _spawn_bullet_hole(pos: Vector3, normal: Vector3) -> void:
	var scene_root := get_tree().current_scene
	if scene_root == null:
		return
	var hole: MeshInstance3D
	if _bullet_holes.size() >= max_bullet_holes:
		hole = _bullet_holes.pop_front()
	else:
		hole = MeshInstance3D.new()
		hole.mesh = _hole_mesh
		hole.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		scene_root.add_child(hole)
	_bullet_holes.append(hole)

	hole.global_position = pos + normal * 0.015
	var up_ref := Vector3.UP if absf(normal.dot(Vector3.UP)) < 0.98 else Vector3.RIGHT
	hole.look_at(pos + normal * 2.0, up_ref)
	hole.rotate_object_local(Vector3.FORWARD, randf_range(0.0, TAU))


func _update_debug_aim_line(aim_target: Vector3) -> void:
	if not debug_aim:
		if _debug_line_instance != null:
			_debug_line_instance.visible = false
		return

	if _debug_line_instance == null:
		var scene_root := get_tree().current_scene
		if scene_root == null:
			return
		_debug_immediate = ImmediateMesh.new()
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(0.2, 1.0, 0.35, 0.95)
		_debug_line_instance = MeshInstance3D.new()
		_debug_line_instance.name = "ScarLDebugAimLine"
		_debug_line_instance.top_level = true
		_debug_line_instance.mesh = _debug_immediate
		_debug_line_instance.material_override = mat
		_debug_line_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		scene_root.add_child(_debug_line_instance)

	_debug_line_instance.visible = true
	var start_muzzle := muzzle_point.global_position if muzzle_point != null else global_position
	_debug_immediate.clear_surfaces()
	_debug_immediate.surface_begin(Mesh.PRIMITIVE_LINES)
	_debug_immediate.surface_add_vertex(start_muzzle)
	_debug_immediate.surface_add_vertex(aim_target)
	_debug_immediate.surface_end()


func _exit_tree() -> void:
	if _debug_line_instance != null and is_instance_valid(_debug_line_instance):
		_debug_line_instance.queue_free()


func _start_reload() -> void:
	if unlimited_ammo:
		current_ammo = magazine_size
		_is_reloading = false
		_reload_timer = 0.0
		_update_hud_text()
		return
	if _is_reloading or current_ammo >= magazine_size or reserve_ammo <= 0:
		return
	_is_reloading = true
	_reload_timer = reload_time
	_update_hud_text()
	if utility_audio != null and reload_stream != null:
		utility_audio.stream = reload_stream
		utility_audio.pitch_scale = 1.0
		utility_audio.play()


func _finish_reload() -> void:
	_is_reloading = false
	if unlimited_ammo:
		current_ammo = magazine_size
	else:
		var needed := magazine_size - current_ammo
		var taken := mini(needed, reserve_ammo)
		current_ammo += taken
		reserve_ammo -= taken
	_update_hud_text()


func _update_hud_text() -> void:
	if _ammo_label == null:
		return
	if unlimited_ammo:
		_ammo_label.text = "%d / ∞" % magazine_size
	elif _is_reloading:
		_ammo_label.text = "RELOADING..."
	else:
		_ammo_label.text = "%d / %d" % [current_ammo, reserve_ammo]


func _update_crosshair() -> void:
	if _crosshair_lines.size() < 4:
		return
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	var c: Vector2 = vp_size * 0.5
	var gap: float = 6.0 + _crosshair_spread
	_crosshair_lines[0].position = Vector2(c.x - 1.0, c.y - (gap + 10.0))
	_crosshair_lines[1].position = Vector2(c.x - 1.0, c.y + gap)
	_crosshair_lines[2].position = Vector2(c.x - (gap + 10.0), c.y - 1.0)
	_crosshair_lines[3].position = Vector2(c.x + gap, c.y - 1.0)
	if _crosshair_lines.size() >= 5:
		_crosshair_lines[4].position = Vector2(c.x - 1.5, c.y - 1.5)
	var ch_alpha: float = lerpf(0.55, 0.96, _aim_blend)
	for rect: ColorRect in _crosshair_lines:
		rect.color = Color(1.0, 0.96, 0.85, ch_alpha)
