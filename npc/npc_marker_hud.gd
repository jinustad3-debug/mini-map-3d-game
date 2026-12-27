class_name NPCMarkerHUD
extends CanvasLayer

## Lightweight screen-edge + on-screen floating arrow HUD marker for an NPC.
## Zero external textures required (vector triangle + crisp outline via _draw()).
## Strict typed GDScript (no untyped := inference).

@export var show_marker: bool = true
@export var arrow_color: Color = Color(1.0, 0.78, 0.14, 1.0)
@export var show_distance_meters: bool = true
@export var max_marker_distance: float = -1.0 # -1.0 = unlimited
@export var marker_height_offset: float = 3.15
@export var edge_margin: float = 42.0
@export var arrow_size: float = 15.0

var _target: Node3D = null
var _canvas: MarkerCanvas = null


class MarkerCanvas:
	extends Control

	var is_active: bool = false
	var draw_pos: Vector2 = Vector2.ZERO
	var arrow_angle: float = PI * 0.5 # PI/2 = pointing down when on-screen
	var arrow_col: Color = Color(1.0, 0.78, 0.14, 1.0)
	var arrow_sz: float = 15.0
	var distance_text: String = ""
	var is_on_screen: bool = true

	func _draw() -> void:
		if not is_active:
			return
		var dir: Vector2 = Vector2(cos(arrow_angle), sin(arrow_angle))
		var perp: Vector2 = Vector2(-dir.y, dir.x)
		var tip: Vector2 = draw_pos + dir * arrow_sz
		var base_c: Vector2 = draw_pos - dir * (arrow_sz * 0.65)
		var left: Vector2 = base_c + perp * (arrow_sz * 0.72)
		var right: Vector2 = base_c - perp * (arrow_sz * 0.72)
		var pts: PackedVector2Array = PackedVector2Array([tip, left, right])

		# Crisp dark outline behind triangle for readability on bright skies/roads
		var out_tip: Vector2 = draw_pos + dir * (arrow_sz + 3.0)
		var out_base: Vector2 = draw_pos - dir * (arrow_sz * 0.65 + 2.5)
		var out_left: Vector2 = out_base + perp * (arrow_sz * 0.72 + 3.0)
		var out_right: Vector2 = out_base - perp * (arrow_sz * 0.72 + 3.0)
		var out_pts: PackedVector2Array = PackedVector2Array([out_tip, out_left, out_right])
		draw_colored_polygon(out_pts, Color(0.0, 0.0, 0.0, 0.85))
		draw_colored_polygon(pts, arrow_col)

		if distance_text != "":
			var font: Font = ThemeDB.fallback_font
			if font != null:
				var fsize: int = 14
				var text_sz: Vector2 = font.get_string_size(distance_text, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize)
				var text_offset: Vector2 = Vector2(0.0, -arrow_sz - 8.0) if is_on_screen else (-dir * (arrow_sz + 14.0))
				var text_pos: Vector2 = draw_pos + text_offset + Vector2(-text_sz.x * 0.5, text_sz.y * 0.35)
				draw_string_outline(font, text_pos, distance_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, 4, Color(0.0, 0.0, 0.0, 0.9))
				draw_string(font, text_pos, distance_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, Color(1.0, 1.0, 1.0, 0.98))


func setup(target: Node3D) -> void:
	_target = target
	layer = 15
	if _canvas == null:
		_canvas = MarkerCanvas.new()
		_canvas.name = "MarkerCanvas"
		_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
		_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_canvas)


func set_marker_color(col: Color) -> void:
	arrow_color = col


func _process(_delta: float) -> void:
	if _canvas == null:
		return
	if not show_marker or _target == null or not is_instance_valid(_target) or not _target.visible:
		_canvas.is_active = false
		_canvas.queue_redraw()
		return

	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		_canvas.is_active = false
		_canvas.queue_redraw()
		return

	var world_pt: Vector3 = _target.global_position + Vector3(0.0, marker_height_offset, 0.0)
	var dist_m: float = cam.global_position.distance_to(_target.global_position)
	if max_marker_distance >= 0.0 and dist_m > max_marker_distance:
		_canvas.is_active = false
		_canvas.queue_redraw()
		return

	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	var vp_center: Vector2 = vp_size * 0.5
	var behind: bool = cam.is_position_behind(world_pt)
	var screen_pt: Vector2 = cam.unproject_position(world_pt)

	var inside_x: bool = (screen_pt.x >= edge_margin and screen_pt.x <= vp_size.x - edge_margin)
	var inside_y: bool = (screen_pt.y >= edge_margin and screen_pt.y <= vp_size.y - edge_margin)
	var on_screen: bool = (not behind) and inside_x and inside_y

	_canvas.is_active = true
	_canvas.is_on_screen = on_screen
	_canvas.arrow_col = arrow_color
	_canvas.arrow_sz = arrow_size
	_canvas.distance_text = ("%dm" % int(round(dist_m))) if show_distance_meters else ""

	if on_screen:
		_canvas.draw_pos = screen_pt
		_canvas.arrow_angle = PI * 0.5 # Point straight down onto NPC
	else:
		var dir: Vector2 = screen_pt - vp_center
		if behind:
			dir = -dir
		if dir.length_squared() < 0.001:
			dir = Vector2(0.0, 1.0)
		dir = dir.normalized()

		var half_w: float = maxf(10.0, vp_center.x - edge_margin)
		var half_h: float = maxf(10.0, vp_center.y - edge_margin)
		var tx: float = half_w / maxf(0.0001, absf(dir.x))
		var ty: float = half_h / maxf(0.0001, absf(dir.y))
		var scale_t: float = minf(tx, ty)
		_canvas.draw_pos = vp_center + dir * scale_t
		_canvas.arrow_angle = dir.angle()

	_canvas.queue_redraw()
