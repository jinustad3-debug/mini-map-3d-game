extends Node3D

## Ground pickup for the SCAR-L rifle (res://WeaponPickup_SCAR.tscn).
## Shows "Press E to pick up SCAR-L" when Player enters PickupArea and equips
## the rifle onto Player/HandSocket when E is pressed.

@export var prompt_text: String = "Press E to pick up SCAR-L"
@export var pickup_model_scale: float = 0.012
@export var ground_hover_height: float = 0.45
@export var rotate_speed: float = 1.2
@export var snap_to_terrain_on_ready: bool = true
@export var pickup_cooldown: float = 0.0

@onready var gun_model: Node3D = get_node_or_null("GunPickupModel") as Node3D
@onready var pickup_area: Area3D = get_node_or_null("PickupArea") as Area3D

var _player_in_range: CharacterBody3D = null
var _base_model_y: float = 0.0
var _bob_time: float = 0.0
var _prompt_layer: CanvasLayer = null
var _prompt_label: Label = null


func _ready() -> void:
	if snap_to_terrain_on_ready:
		_snap_to_terrain()

	if gun_model != null:
		# Neutralize Sketchfab_model diagonal matrix if present as a child node
		var sk_model := gun_model.find_child("Sketchfab_model", false, false) as Node3D
		if sk_model != null:
			sk_model.transform = Transform3D.IDENTITY
		# Level gun.glb upright (verified raw -Y = barrel, +Z = top rail -> -Z forward, +Y up)
		var b := (Basis(Vector3.UP, PI) * Basis(Vector3.RIGHT, -PI * 0.5)).scaled(Vector3.ONE * pickup_model_scale)
		gun_model.transform = Transform3D(b, Vector3(1.9 * pickup_model_scale, ground_hover_height, 0.0))
		_base_model_y = gun_model.position.y

	if pickup_area != null:
		pickup_area.collision_layer = 0
		pickup_area.collision_mask = 1
		pickup_area.body_entered.connect(_on_body_entered)
		pickup_area.body_exited.connect(_on_body_exited)

	_build_prompt_ui()


func _snap_to_terrain() -> void:
	var root := get_parent()
	if root == null:
		return
	var terrain := root.get_node_or_null("Terrain3D")
	if terrain == null:
		return
	var data = terrain.get("data")
	if data != null and data.has_method("get_height"):
		var h: float = data.get_height(global_position)
		if not is_nan(h) and absf(h) < 10000.0:
			global_position.y = h + 0.05


func _build_prompt_ui() -> void:
	_prompt_layer = CanvasLayer.new()
	_prompt_layer.name = "PickupPromptLayer"
	_prompt_layer.visible = false
	add_child(_prompt_layer)

	_prompt_label = Label.new()
	_prompt_label.text = prompt_text
	_prompt_label.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_prompt_label.offset_left = -220.0
	_prompt_label.offset_top = -140.0
	_prompt_label.offset_right = 220.0
	_prompt_label.offset_bottom = -96.0
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.add_theme_font_size_override("font_size", 24)
	_prompt_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.72, 1.0))
	_prompt_label.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.85))
	_prompt_label.add_theme_constant_override("shadow_offset_x", 2)
	_prompt_label.add_theme_constant_override("shadow_offset_y", 2)
	_prompt_layer.add_child(_prompt_label)


func _process(delta: float) -> void:
	if pickup_cooldown > 0.0:
		pickup_cooldown = maxf(0.0, pickup_cooldown - delta)
	if gun_model != null:
		_bob_time += delta * 2.4
		gun_model.position.y = _base_model_y + sin(_bob_time) * 0.06
		gun_model.rotate_y(rotate_speed * delta)


func _unhandled_input(event: InputEvent) -> void:
	if _player_in_range == null or not _player_in_range.visible or pickup_cooldown > 0.0:
		return
	var weapon_grip: Node = _player_in_range.find_child("WeaponGrip", true, false)
	if weapon_grip != null and weapon_grip.has_method("can_pickup_now") and not bool(weapon_grip.call("can_pickup_now")):
		return
	var pressed_interact := false
	if InputMap.has_action("interact") and event.is_action_pressed("interact"):
		pressed_interact = true
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_E:
		pressed_interact = true

	if pressed_interact:
		_pickup_weapon()
		get_viewport().set_input_as_handled()


func _pickup_weapon() -> void:
	if _player_in_range == null:
		return
	var weapon_grip: Node = _player_in_range.find_child("WeaponGrip", true, false)
	if weapon_grip == null:
		weapon_grip = _player_in_range.find_child("HandSocket", true, false)
	if weapon_grip != null and weapon_grip.has_method("equip_scar"):
		weapon_grip.call("equip_scar")
	if _prompt_layer != null:
		_prompt_layer.visible = false
	queue_free()


func _on_body_entered(body: Node3D) -> void:
	if body is CharacterBody3D and (body.name == "Player" or body.find_child("WeaponGrip", true, false) != null or body.find_child("HandSocket", true, false) != null):
		_player_in_range = body as CharacterBody3D
		if _prompt_layer != null:
			_prompt_layer.visible = true


func _on_body_exited(body: Node3D) -> void:
	if body == _player_in_range:
		_player_in_range = null
		if _prompt_layer != null:
			_prompt_layer.visible = false
