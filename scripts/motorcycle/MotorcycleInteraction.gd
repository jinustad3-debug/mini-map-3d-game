class_name MotorcycleInteraction
extends Node

## Manages Area3D proximity detection around "Sports Bike", displays the
## "Press F to Ride Bike" prompt, and emits mount / dismount signals.

signal player_entered_range(player: CharacterBody3D)
signal player_exited_range()
signal mount_requested()
signal dismount_requested()

@export var interaction_radius: float = 3.4
@export var prompt_text: String = "Press F to Ride Bike"

var _area: Area3D = null
var _player_in_range: CharacterBody3D = null
var _prompt_layer: CanvasLayer = null
var _prompt_panel: PanelContainer = null
var _prompt_label: Label = null
var _hud_panel: PanelContainer = null
var _hud_speed_label: Label = null
var _is_riding: bool = false
var _is_busy: bool = false
var _use_external_hud: bool = false


func setup(bike_root: Node3D) -> void:
	_area = bike_root.get_node_or_null("InteractionArea") as Area3D
	if _area == null:
		_area = Area3D.new()
		_area.name = "InteractionArea"
		bike_root.add_child(_area)

	_area.collision_layer = 0
	_area.collision_mask = 1 # detects Player (layer 1)
	_area.monitoring = true
	_area.monitorable = false

	var col := _area.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if col == null:
		col = CollisionShape3D.new()
		col.name = "CollisionShape3D"
		_area.add_child(col)
	if col.shape == null:
		var sphere := SphereShape3D.new()
		sphere.radius = interaction_radius
		col.shape = sphere
	elif col.shape is SphereShape3D:
		(col.shape as SphereShape3D).radius = interaction_radius
	col.position = Vector3(0.0, 1.0, 0.0)

	if not _area.body_entered.is_connected(_on_body_entered):
		_area.body_entered.connect(_on_body_entered)
	if not _area.body_exited.is_connected(_on_body_exited):
		_area.body_exited.connect(_on_body_exited)

	_build_ui()


func _build_ui() -> void:
	_prompt_layer = CanvasLayer.new()
	_prompt_layer.name = "BikeInteractionHUD"
	_prompt_layer.layer = 12
	add_child(_prompt_layer)

	# Centered lower prompt: "Press F to Ride Bike"
	_prompt_panel = PanelContainer.new()
	_prompt_panel.visible = false
	_prompt_panel.anchor_left = 0.5
	_prompt_panel.anchor_right = 0.5
	_prompt_panel.anchor_top = 0.80
	_prompt_panel.anchor_bottom = 0.80
	_prompt_panel.offset_left = -130.0
	_prompt_panel.offset_right = 130.0
	_prompt_panel.offset_top = -22.0
	_prompt_panel.offset_bottom = 22.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.12, 0.82)
	style.border_color = Color(0.95, 0.28, 0.24, 0.9)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.content_margin_left = 18.0
	style.content_margin_right = 18.0
	style.content_margin_top = 8.0
	style.content_margin_bottom = 8.0
	_prompt_panel.add_theme_stylebox_override("panel", style)
	_prompt_layer.add_child(_prompt_panel)

	_prompt_label = Label.new()
	_prompt_label.text = prompt_text
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_prompt_label.add_theme_color_override("font_color", Color(0.98, 0.98, 0.98, 1.0))
	_prompt_label.add_theme_font_size_override("font_size", 18)
	_prompt_panel.add_child(_prompt_label)

	# Compact riding HUD (bottom-right speedometer + controls hint)
	_hud_panel = PanelContainer.new()
	_hud_panel.visible = false
	_hud_panel.anchor_left = 1.0
	_hud_panel.anchor_right = 1.0
	_hud_panel.anchor_top = 1.0
	_hud_panel.anchor_bottom = 1.0
	_hud_panel.offset_left = -225.0
	_hud_panel.offset_right = -20.0
	_hud_panel.offset_top = -84.0
	_hud_panel.offset_bottom = -20.0
	var hud_style := StyleBoxFlat.new()
	hud_style.bg_color = Color(0.05, 0.07, 0.10, 0.78)
	hud_style.border_color = Color(0.95, 0.30, 0.25, 0.75)
	hud_style.set_border_width_all(1)
	hud_style.set_corner_radius_all(8)
	hud_style.content_margin_left = 14.0
	hud_style.content_margin_right = 14.0
	hud_style.content_margin_top = 8.0
	hud_style.content_margin_bottom = 8.0
	_hud_panel.add_theme_stylebox_override("panel", hud_style)
	_prompt_layer.add_child(_hud_panel)

	var vbox := VBoxContainer.new()
	_hud_panel.add_child(vbox)

	_hud_speed_label = Label.new()
	_hud_speed_label.text = "0 km/h"
	_hud_speed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hud_speed_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.88, 1.0))
	_hud_speed_label.add_theme_font_size_override("font_size", 24)
	vbox.add_child(_hud_speed_label)

	var hint_label := Label.new()
	hint_label.text = "WASD Ride  |  Space Brake  |  F Exit"
	hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hint_label.add_theme_color_override("font_color", Color(0.80, 0.84, 0.90, 0.9))
	hint_label.add_theme_font_size_override("font_size", 11)
	vbox.add_child(hint_label)


func _on_body_entered(body: Node3D) -> void:
	if body is CharacterBody3D and body.name == "Player":
		_player_in_range = body as CharacterBody3D
		_refresh_prompt()
		player_entered_range.emit(_player_in_range)


func _on_body_exited(body: Node3D) -> void:
	if body == _player_in_range:
		_player_in_range = null
		_refresh_prompt()
		player_exited_range.emit()


func set_use_external_hud(use_external: bool) -> void:
	_use_external_hud = use_external
	if _hud_panel != null and _use_external_hud:
		_hud_panel.visible = false


func set_riding_state(riding: bool, busy: bool) -> void:
	_is_riding = riding
	_is_busy = busy
	_refresh_prompt()
	if _hud_panel != null:
		_hud_panel.visible = riding and (not _use_external_hud)


func update_speed(speed_kmh: float) -> void:
	if _hud_speed_label != null:
		_hud_speed_label.text = "%d km/h" % int(round(absf(speed_kmh)))


func get_player_in_range() -> CharacterBody3D:
	return _player_in_range


func is_prompt_visible() -> bool:
	return _prompt_panel != null and _prompt_panel.visible


func _refresh_prompt() -> void:
	if _prompt_panel == null:
		return
	var show: bool = (_player_in_range != null) and (not _is_riding) and (not _is_busy)
	_prompt_panel.visible = show


func handle_input(event: InputEvent) -> bool:
	var pressed_f: bool = false
	if InputMap.has_action("motorcycle_interact") and event.is_action_pressed("motorcycle_interact"):
		pressed_f = true
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		pressed_f = true

	if not pressed_f or _is_busy:
		return false

	if _is_riding:
		dismount_requested.emit()
		return true
	if _player_in_range != null:
		mount_requested.emit()
		return true
	return false
