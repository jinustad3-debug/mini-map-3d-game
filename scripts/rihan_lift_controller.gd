extends Node

## Real-lift 2-stage dispatch controller for ALL 12 panels in "RIHAN JIN".
##   - NO crosshair dot, NO right-click arrow-aim trigger, NO teleportation!
##   - Per-floor proximity Area3D ("PanelPromptZone") displays lightweight HUD "Press E"
##   - Press E -> opens/zooms that floor's glowing G..10 panel with cursor selection
##   - Esc or E again -> exits panel selection cleanly
##   - Click destination floor (G..10) -> records caller_floor + target_floor ->
##     Stage 1 (Pickup): closes any open doors, smoothly sends LiftCabinGroup to
##       caller_floor, opens ONLY caller_floor's doors, waits for player to physically
##       walk inside CabinInsideZone (Area3D)
##     Stage 2 (Ride): closes caller_floor's doors, smoothly moves LiftCabinGroup
##       to target_floor [G=0.0..10=35.0] carrying grounded player via real physics
##       floor contact (NO position lock), then opens ONLY target_floor's doors!
##   - Clean FIFO dispatch queue prevents overlapping tweens or stuck door states.

signal lift_state_changed(new_state: int)
signal lift_arrived_top()
signal lift_arrived_floor(floor_index: int)
signal pickup_ready(caller_floor: int)
signal floor_selected(caller_floor: int, target_floor: int, target_label: String)
signal panel_zoom_changed(zoomed: bool, panel_floor: int)
signal doors_changed(floor_index: int, is_open: bool)
signal prompt_visibility_changed(visible: bool, caller_floor: int)

enum LiftState {
	IDLE,
	CLOSING_FOR_PICKUP,
	MOVING_TO_PICKUP,
	WAITING_BOARDING,
	CLOSING_FOR_RIDE,
	MOVING_TO_TARGET,
}

const CABIN_PART_NAMES: Array[String] = ["Object_9", "Object_10", "Object_11"]
const FLOOR_BTN_LAYER: int = 32  # Bit 6 (1 << 5): clickable floor digits (zoomed only)

# Exact measured glyph center offsets (local to FloorNumbersText) & hitbox sizes (W, H)
# Matches 5-row layout: "10  11  12\n7   8   9\n4   5   6\n1   2   3\nG" (f=38, ps=0.00062, ls=4)
const FLOOR_BUTTON_LAYOUT: Array = [
	[0,  "G",  Vector2( 0.0000, -0.0707), Vector2(0.029, 0.035)],
	[1,  "1",  Vector2(-0.0322, -0.0353), Vector2(0.028, 0.035)],
	[2,  "2",  Vector2( 0.0000, -0.0353), Vector2(0.028, 0.035)],
	[3,  "3",  Vector2( 0.0322, -0.0353), Vector2(0.028, 0.035)],
	[4,  "4",  Vector2(-0.0322,  0.0000), Vector2(0.028, 0.035)],
	[5,  "5",  Vector2( 0.0000,  0.0000), Vector2(0.028, 0.035)],
	[6,  "6",  Vector2( 0.0322,  0.0000), Vector2(0.028, 0.035)],
	[7,  "7",  Vector2(-0.0322,  0.0353), Vector2(0.028, 0.035)],
	[8,  "8",  Vector2( 0.0000,  0.0353), Vector2(0.028, 0.035)],
	[9,  "9",  Vector2( 0.0322,  0.0353), Vector2(0.028, 0.035)],
	[10, "10", Vector2(-0.0391,  0.0707), Vector2(0.039, 0.035)],
	[11, "11", Vector2( 0.0000,  0.0707), Vector2(0.039, 0.035)],
	[12, "12", Vector2( 0.0391,  0.0707), Vector2(0.039, 0.035)],
]

# All 12 panels under RIHAN JIN (G=0 .. 11 at Floor_12_1667, y=38.5; Floor 12 roof limit=39.20)
const PANEL_SPECS: Array = [
	[0,  "G",  "Floor_01_60/Floor_01_Door_Frames_0/Object_6",         "ref",       0],
	[1,  "1",  "Floor_02_209/Floor_02_Door_Frames_186/Object_553",    "up_down",   1],
	[2,  "2",  "Floor_03_358/Floor_03_Door_Frames_335/Object_984",    "up_down",   2],
	[3,  "3",  "Floor_04_507/Floor_04_Door_Frames_484/Object_1415",   "up_down",   3],
	[4,  "4",  "Floor_05_656/Floor_05_Door_Frames_633/Object_1846",   "up_down",   4],
	[5,  "5",  "Floor_06_805/Floor_06_Door_Frames_782/Object_2277",   "up_down",   5],
	[6,  "6",  "Floor_07_954/Floor_07_Door_Frames_931/Object_2708",   "up_down",   6],
	[7,  "7",  "Floor_08_1103/Floor_08_Door_Frames_1080/Object_3139", "up_down",   7],
	[8,  "8",  "Floor_09_1252/Floor_09_Door_Frames_1229/Object_3570", "up_down",   8],
	[9,  "9",  "Floor_10_1401/Floor_10_Door_Frames_1378/Object_4001", "up_down",   9],
	[10, "10", "Floor_11_1550/Floor_11_Door_Frames_1527/Object_4432", "up_down",   10],
	[11, "11", "Floor_12_1667/Floor_12_Door_Frames_1551/Object_4489", "down_only", 11],
]

const CABIN_HEIGHT: float = 2.55
const ROOF_CLEARANCE: float = 0.05
const FALLBACK_ROOF_BOTTOM_Y: float = 41.80

const DOOR_SLIDE_DISTANCE: float = 0.50
const DOOR_CENTER_X: float = -1.0
const REF_PANEL_BASE_Y: float = 1.0
const PANEL_FOCUS_OFFSET := Vector3(-0.25, 1.275, -1.55)
const PANEL_CAM_OFFSET := Vector3(-0.25, 1.265, -0.96)
const PROMPT_ZONE_LOCAL_OFFSET := Vector3(-0.85, 1.20, -0.55)
const PROMPT_ZONE_SIZE := Vector3(2.6, 2.5, 2.6)
const CABIN_ZONE_LOCAL_OFFSET := Vector3(-1.0, 1.25, -3.1)
const CABIN_ZONE_SIZE := Vector3(1.70, 2.30, 2.20)

@export_group("Lift Motion")
@export var lift_speed: float = 2.8
@export var floor_spacing: float = 3.5
@export var floors_to_climb: int = 12
@export var max_lift_y: float = 39.20
@export var use_building_floor_node: bool = true

@export_group("Boarding & Doors")
@export var inside_settle_delay: float = 0.8
@export var boarding_timeout: float = 12.0
@export var door_slide_duration: float = 0.55
@export var door_auto_close_delay: float = 5.0
@export var queue_exit_cooldown: float = 1.5
@export var start_ground_door_open: bool = true

@export_group("Interaction & Zoom")
@export var zoom_lerp_speed: float = 9.0
@export var selected_feedback_duration: float = 0.25

var state: LiftState = LiftState.IDLE
var is_panel_zoomed: bool = false
var nearby_panel_floor: int = -1
var active_zoom_panel_floor: int = -1
var hovered_floor: int = -1
var current_floor: int = 0
var active_caller_floor: int = -1
var active_target_floor: int = -1
var start_lift_y: float = 0.0
var effective_max_y: float = 35.0
var target_lift_y: float = 0.0
var player_inside_cabin: bool = false

var _current_lift_y: float = 0.0
var _select_flash_timer: float = -1.0
var _pending_caller: int = -1
var _pending_target: int = -1
var _door_close_wait: float = 0.0
var _auto_close_timer: float = -1.0
var _boarding_timer: float = -1.0
var _inside_settle_timer: float = -1.0
var _queue_cooldown_timer: float = -1.0
var _open_door_floor: int = -1
var _dispatch_queue: Array[Dictionary] = []

var _zoom_blend: float = 0.0
var _zoom_start_xform: Transform3D = Transform3D.IDENTITY
var _zoom_target_xform: Transform3D = Transform3D.IDENTITY
var _saved_player_cam: Camera3D = null
var _saved_mouse_mode: Input.MouseMode = Input.MOUSE_MODE_CAPTURED

var _gltf_root: Node = null
var _cabin_group: Node3D = null
var _cabin_zone: Area3D = null
var _object_6: Node3D = null
var _panel_cam: Camera3D = null
var _prompt_layer: CanvasLayer = null
var _prompt_panel: PanelContainer = null
var _shared_highlight_mat: StandardMaterial3D = null
var _shared_highlight_quad_mesh: QuadMesh = null
var _shared_arrow_mesh: PrismMesh = null
var _shared_arrow_mat: StandardMaterial3D = null

var _panels: Dictionary = {}          # int panel_idx (0..11) -> Dictionary
var _floor_btn_map: Dictionary = {}   # Area3D -> {panel_floor, target_floor}
var _door_pairs: Dictionary = {}      # int floor_idx (0..10) -> Dictionary
var _door_tweens: Dictionary = {}     # int floor_idx -> Tween
var _nearby_panels: Array[int] = []

var _ray_query: PhysicsRayQueryParameters3D = null
var _player_ref: Node3D = null


func _ready() -> void:
	_setup_references()
	_group_cabin_parts()
	_setup_cabin_inside_zone()
	_discover_floor_doors()
	_compute_max_lift_y()
	call_deferred("_apply_initial_door_states")
	_setup_shared_resources()
	_setup_all_floor_panels()
	_setup_prompt_hud()
	_ray_query = PhysicsRayQueryParameters3D.new()
	_ray_query.collide_with_areas = true
	_ray_query.collide_with_bodies = false
	_ray_query.collision_mask = FLOOR_BTN_LAYER


func _setup_references() -> void:
	var building: Node = get_parent()
	if building == null:
		return
	_panel_cam = building.get_node_or_null("LiftPanelCamera") as Camera3D
	_gltf_root = building.get_node_or_null("Sketchfab_model/root/GLTF_SceneRootNode")
	if _gltf_root == null:
		return
	_cabin_group = _gltf_root.get_node_or_null("Floor_01_60/Floor_01_Elevator_Car_1/LiftCabinGroup") as Node3D
	_object_6 = _gltf_root.get_node_or_null("Floor_01_60/Floor_01_Door_Frames_0/Object_6") as Node3D

	var scene_root: Node = building.get_parent()
	if scene_root != null:
		_player_ref = scene_root.get_node_or_null("Player") as Node3D


func _group_cabin_parts() -> void:
	if _cabin_group == null:
		return
	var car_parent: Node = _cabin_group.get_parent()
	if car_parent == null:
		return
	for part_name in CABIN_PART_NAMES:
		var part: Node3D = car_parent.get_node_or_null(part_name) as Node3D
		if part != null and part.get_parent() != _cabin_group:
			part.reparent(_cabin_group, true)
	start_lift_y = _cabin_group.position.y
	_current_lift_y = start_lift_y
	target_lift_y = start_lift_y


func _setup_cabin_inside_zone() -> void:
	if _cabin_group == null:
		return
	var old_z := _cabin_group.get_node_or_null("CabinInsideZone")
	if old_z != null:
		old_z.queue_free()
	_cabin_zone = Area3D.new()
	_cabin_zone.name = "CabinInsideZone"
	_cabin_zone.position = CABIN_ZONE_LOCAL_OFFSET
	_cabin_zone.collision_layer = 0
	_cabin_zone.collision_mask = 1
	_cabin_zone.monitorable = false
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = CABIN_ZONE_SIZE
	cs.shape = box
	_cabin_zone.add_child(cs)
	_cabin_group.add_child(_cabin_zone)
	_cabin_zone.body_entered.connect(_on_cabin_body_entered)
	_cabin_zone.body_exited.connect(_on_cabin_body_exited)


func _on_cabin_body_entered(body: Node3D) -> void:
	if _is_player_body(body):
		player_inside_cabin = true


func _on_cabin_body_exited(body: Node3D) -> void:
	if _is_player_body(body):
		player_inside_cabin = false


func _is_player_body(body: Node3D) -> bool:
	return body != null and (_player_ref == body or str(body.name) == "Player")


func _setup_prompt_hud() -> void:
	var old := get_node_or_null("LiftPromptLayer")
	if old != null:
		old.queue_free()
	_prompt_layer = CanvasLayer.new()
	_prompt_layer.name = "LiftPromptLayer"
	_prompt_layer.layer = 12
	add_child(_prompt_layer)

	var root_ctrl := Control.new()
	root_ctrl.name = "PromptRoot"
	root_ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
	root_ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prompt_layer.add_child(root_ctrl)

	_prompt_panel = PanelContainer.new()
	_prompt_panel.name = "PressEPrompt"
	_prompt_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prompt_panel.anchor_left = 0.5
	_prompt_panel.anchor_right = 0.5
	_prompt_panel.anchor_top = 0.78
	_prompt_panel.anchor_bottom = 0.78
	_prompt_panel.offset_left = -58.0
	_prompt_panel.offset_right = 58.0
	_prompt_panel.offset_top = -18.0
	_prompt_panel.offset_bottom = 18.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.10, 0.78)
	style.set_corner_radius_all(6)
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	_prompt_panel.add_theme_stylebox_override("panel", style)

	var lbl := Label.new()
	lbl.text = "Press E"
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_color_override("font_color", Color(1.0, 0.96, 0.85, 1.0))
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prompt_panel.add_child(lbl)
	_prompt_panel.visible = false
	root_ctrl.add_child(_prompt_panel)


func _discover_floor_doors() -> void:
	_door_pairs.clear()
	if _gltf_root == null:
		return
	for ch in _gltf_root.get_children():
		var fn: String = str(ch.name)
		if not fn.begins_with("Floor_"):
			continue
		var model_floor_num: int = int(fn.substr(6, 2))
		var floor_idx: int = model_floor_num - 1
		if floor_idx < 0 or floor_idx > floors_to_climb:
			continue

		var door_l: Node3D = null
		var door_r: Node3D = null
		for sub in ch.get_children():
			var sn: String = str(sub.name)
			if sn.contains("Elevator_Door_L"):
				door_l = sub as Node3D
			elif sn.contains("Elevator_Door_R"):
				door_r = sub as Node3D
		if door_l == null or door_r == null:
			continue

		var l_aabb := _get_first_mesh_aabb(door_l)
		var r_aabb := _get_first_mesh_aabb(door_r)
		var l_baked_open: bool = l_aabb.end.x <= (DOOR_CENTER_X - 0.35)
		var r_baked_open: bool = r_aabb.position.x >= (DOOR_CENTER_X + 0.35)

		var l_closed_x: float = door_l.position.x + (DOOR_SLIDE_DISTANCE if l_baked_open else 0.0)
		var l_open_x: float = l_closed_x - DOOR_SLIDE_DISTANCE
		var r_closed_x: float = door_r.position.x - (DOOR_SLIDE_DISTANCE if r_baked_open else 0.0)
		var r_open_x: float = r_closed_x + DOOR_SLIDE_DISTANCE

		_door_pairs[floor_idx] = {
			"floor_index": floor_idx,
			"label": "G" if floor_idx == 0 else str(floor_idx),
			"floor_node": fn,
			"door_l": door_l,
			"door_r": door_r,
			"l_closed_x": l_closed_x,
			"l_open_x": l_open_x,
			"r_closed_x": r_closed_x,
			"r_open_x": r_open_x,
			"door_y": l_aabb.position.y,
			"is_open": false,
		}


func _get_first_mesh_aabb(node: Node) -> AABB:
	for ch in node.get_children():
		if ch is MeshInstance3D:
			var mi: MeshInstance3D = ch as MeshInstance3D
			if mi.mesh != null:
				return mi.mesh.get_aabb()
	return AABB()


func _setup_shared_resources() -> void:
	_shared_highlight_quad_mesh = QuadMesh.new()
	_shared_highlight_quad_mesh.size = Vector2(0.032, 0.041)
	_shared_highlight_mat = StandardMaterial3D.new()
	_shared_highlight_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_shared_highlight_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_shared_highlight_mat.albedo_color = Color(0.18, 0.92, 0.36, 0.45)
	_shared_highlight_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_shared_highlight_quad_mesh.material = _shared_highlight_mat

	_shared_arrow_mat = StandardMaterial3D.new()
	_shared_arrow_mat.albedo_color = Color(0.86, 0.88, 0.90, 1.0)
	_shared_arrow_mat.roughness = 1.0
	_shared_arrow_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	_shared_arrow_mesh = PrismMesh.new()
	_shared_arrow_mesh.size = Vector3(0.032, 0.026, 0.006)
	_shared_arrow_mesh.material = _shared_arrow_mat


func _setup_all_floor_panels() -> void:
	_panels.clear()
	_floor_btn_map.clear()
	_nearby_panels.clear()
	if _gltf_root == null or _object_6 == null:
		return

	# Disable old crosshair/arrow-aim hit areas on Object_6 (keep visual meshes intact!)
	for old_name in ["UpButtonHitArea", "FloorPanelHitArea"]:
		var old_area := _object_6.get_node_or_null(old_name) as Area3D
		if old_area != null:
			old_area.collision_layer = 0
			old_area.collision_mask = 0
			old_area.input_ray_pickable = false
			old_area.monitoring = false
			old_area.monitorable = false

	var proto_backing: Mesh = (_object_6.get_node_or_null("FloorNumbersBacking") as MeshInstance3D).mesh
	var proto_lbl: Label3D = _object_6.get_node_or_null("FloorNumbersText") as Label3D

	var shape_std := BoxShape3D.new()
	shape_std.size = Vector3(0.028, 0.035, 0.025)
	var shape_wide := BoxShape3D.new()
	shape_wide.size = Vector3(0.039, 0.035, 0.025)
	var zone_shape := BoxShape3D.new()
	zone_shape.size = PROMPT_ZONE_SIZE

	for spec in PANEL_SPECS:
		var panel_idx: int = int(spec[0])
		var p_label: String = str(spec[1])
		var rel_path: String = str(spec[2])
		var arrow_mode: String = str(spec[3])
		var caller_fl: int = int(spec[4])

		var panel_mesh: MeshInstance3D = _gltf_root.get_node_or_null(rel_path) as MeshInstance3D
		if panel_mesh == null or panel_mesh.mesh == null:
			continue

		var base_y: float = panel_mesh.mesh.get_aabb().position.y
		var y_delta: float = base_y - REF_PANEL_BASE_Y
		var lbl_node: Label3D = null

		if panel_idx == 0:
			lbl_node = proto_lbl
		else:
			var backing := panel_mesh.get_node_or_null("FloorNumbersBacking") as MeshInstance3D
			if backing == null:
				backing = MeshInstance3D.new()
				backing.name = "FloorNumbersBacking"
				backing.mesh = proto_backing
				backing.position = Vector3(-0.25, 1.375 + y_delta, -1.575)
				backing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				panel_mesh.add_child(backing)

			_clear_panel_arrows(panel_mesh)
			if arrow_mode == "up_down":
				var up_a := MeshInstance3D.new()
				up_a.name = "UpArrow"
				up_a.mesh = _shared_arrow_mesh
				up_a.position = Vector3(-0.272, 1.185 + y_delta, -1.545)
				up_a.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				panel_mesh.add_child(up_a)

				var dn_a := MeshInstance3D.new()
				dn_a.name = "DownArrow"
				dn_a.mesh = _shared_arrow_mesh
				dn_a.position = Vector3(-0.228, 1.185 + y_delta, -1.545)
				dn_a.rotation_degrees = Vector3(0.0, 0.0, 180.0)
				dn_a.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				panel_mesh.add_child(dn_a)
			elif arrow_mode == "down_only":
				var dn_only := MeshInstance3D.new()
				dn_only.name = "DownArrow"
				dn_only.mesh = _shared_arrow_mesh
				dn_only.position = Vector3(-0.25, 1.185 + y_delta, -1.545)
				dn_only.rotation_degrees = Vector3(0.0, 0.0, 180.0)
				dn_only.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				panel_mesh.add_child(dn_only)

			lbl_node = panel_mesh.get_node_or_null("FloorNumbersText") as Label3D
			if lbl_node == null:
				lbl_node = Label3D.new()
				lbl_node.name = "FloorNumbersText"
				lbl_node.position = Vector3(-0.25, 1.375 + y_delta, -1.548)
				lbl_node.pixel_size = proto_lbl.pixel_size
				lbl_node.double_sided = false
				lbl_node.shaded = false
				lbl_node.modulate = proto_lbl.modulate
				lbl_node.outline_modulate = proto_lbl.outline_modulate
				lbl_node.text = proto_lbl.text
				lbl_node.font_size = proto_lbl.font_size
				lbl_node.outline_size = proto_lbl.outline_size
				lbl_node.line_spacing = proto_lbl.line_spacing
				panel_mesh.add_child(lbl_node)

			# Ensure any old FloorPanelHitArea on replicated panels is disabled
			var old_ph := panel_mesh.get_node_or_null("FloorPanelHitArea") as Area3D
			if old_ph != null:
				old_ph.collision_layer = 0
				old_ph.monitoring = false
				old_ph.monitorable = false

		# Lightweight proximity trigger Area3D for "Press E" prompt (ZERO per-frame raycasts)
		var old_zone := panel_mesh.get_node_or_null("PanelPromptZone")
		if old_zone != null:
			old_zone.queue_free()
		var zone := Area3D.new()
		zone.name = "PanelPromptZone"
		zone.position = PROMPT_ZONE_LOCAL_OFFSET + Vector3(0.0, y_delta, 0.0)
		zone.collision_layer = 0
		zone.collision_mask = 1
		zone.monitorable = false
		var zcs := CollisionShape3D.new()
		zcs.shape = zone_shape
		zone.add_child(zcs)
		panel_mesh.add_child(zone)
		zone.body_entered.connect(_on_prompt_zone_entered.bind(panel_idx))
		zone.body_exited.connect(_on_prompt_zone_exited.bind(panel_idx))

		# Clickable G..10 floor digits (used ONLY while zoomed into this panel)
		var old_holder := lbl_node.get_node_or_null("FloorClickBoxes")
		if old_holder != null:
			old_holder.queue_free()
		var holder := Node3D.new()
		holder.name = "FloorClickBoxes"
		lbl_node.add_child(holder)

		var hover_quad := MeshInstance3D.new()
		hover_quad.name = "FloorHoverHighlight"
		hover_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		hover_quad.mesh = _shared_highlight_quad_mesh
		hover_quad.visible = false
		holder.add_child(hover_quad)

		var btn_nodes: Dictionary = {}
		for entry in FLOOR_BUTTON_LAYOUT:
			var t_fl: int = int(entry[0])
			var t_lbl: String = str(entry[1])
			var off: Vector2 = entry[2]
			var area := Area3D.new()
			area.name = "FloorBtn_" + t_lbl
			area.position = Vector3(off.x, off.y, 0.002)
			area.collision_layer = FLOOR_BTN_LAYER
			area.collision_mask = 0
			area.input_ray_pickable = true
			area.set_meta("panel_floor", panel_idx)
			area.set_meta("floor_index", t_fl)
			area.set_meta("floor_label", t_lbl)
			var col := CollisionShape3D.new()
			col.shape = shape_wide if t_fl >= 10 else shape_std
			area.add_child(col)
			holder.add_child(area)
			_floor_btn_map[area] = {"panel_floor": panel_idx, "target_floor": t_fl}
			btn_nodes[t_fl] = area

		_panels[panel_idx] = {
			"panel_index": panel_idx,
			"caller_floor": caller_fl,
			"label": p_label,
			"node_name": str(panel_mesh.name),
			"arrow_mode": arrow_mode,
			"panel_mesh": panel_mesh,
			"prompt_zone": zone,
			"lbl_node": lbl_node,
			"hover_quad": hover_quad,
			"btn_nodes": btn_nodes,
			"y_delta": y_delta,
		}


func _clear_panel_arrows(panel_mesh: Node) -> void:
	for n in ["UpButtonBezel", "UpButtonPlate", "UpArrow", "UpArrowHeader", "DownArrow"]:
		var old := panel_mesh.get_node_or_null(n)
		if old != null:
			old.queue_free()


func _on_prompt_zone_entered(body: Node3D, panel_idx: int) -> void:
	if not _is_player_body(body):
		return
	if not _nearby_panels.has(panel_idx):
		_nearby_panels.append(panel_idx)
	_refresh_prompt()


func _on_prompt_zone_exited(body: Node3D, panel_idx: int) -> void:
	if not _is_player_body(body):
		return
	_nearby_panels.erase(panel_idx)
	_refresh_prompt()


func _refresh_prompt() -> void:
	nearby_panel_floor = _nearby_panels[_nearby_panels.size() - 1] if not _nearby_panels.is_empty() else -1
	var show_prompt: bool = (nearby_panel_floor >= 0) and (not is_panel_zoomed)
	if _prompt_panel != null:
		_prompt_panel.visible = show_prompt
	prompt_visibility_changed.emit(show_prompt, nearby_panel_floor)


func _apply_initial_door_states() -> void:
	_open_door_floor = -1
	for floor_idx in _door_pairs.keys():
		var want_open: bool = start_ground_door_open and (int(floor_idx) == 0)
		_set_doors_immediate(int(floor_idx), want_open)
		if want_open:
			_open_door_floor = int(floor_idx)


func _sync_door_collision(door_node: Node3D, col_disabled: bool) -> void:
	var body := door_node.get_node_or_null("DoorAnimBody") as AnimatableBody3D
	if body == null:
		return
	var col := body.get_node_or_null("DoorCollisionShape") as CollisionShape3D
	if col != null:
		col.disabled = col_disabled
	if body.is_inside_tree():
		PhysicsServer3D.body_set_state(body.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, body.global_transform)


func _set_doors_immediate(floor_idx: int, open: bool) -> void:
	if not _door_pairs.has(floor_idx):
		return
	_kill_door_tween(floor_idx)
	var d: Dictionary = _door_pairs[floor_idx]
	var door_l: Node3D = d["door_l"] as Node3D
	var door_r: Node3D = d["door_r"] as Node3D
	door_l.position.x = float(d["l_open_x"] if open else d["l_closed_x"])
	door_r.position.x = float(d["r_open_x"] if open else d["r_closed_x"])
	_sync_door_collision(door_l, open)
	_sync_door_collision(door_r, open)
	d["is_open"] = open
	if open:
		_open_door_floor = floor_idx
	elif _open_door_floor == floor_idx:
		_open_door_floor = -1


func _animate_doors(floor_idx: int, open: bool) -> void:
	if not _door_pairs.has(floor_idx):
		return
	_kill_door_tween(floor_idx)
	var d: Dictionary = _door_pairs[floor_idx]
	var door_l: Node3D = d["door_l"] as Node3D
	var door_r: Node3D = d["door_r"] as Node3D
	var target_l: float = float(d["l_open_x"] if open else d["l_closed_x"])
	var target_r: float = float(d["r_open_x"] if open else d["r_closed_x"])

	d["is_open"] = open
	if open:
		_open_door_floor = floor_idx
		_auto_close_timer = door_auto_close_delay if door_auto_close_delay > 0.0 else -1.0
		_sync_door_collision(door_l, true)
		_sync_door_collision(door_r, true)
	else:
		if _open_door_floor == floor_idx:
			_open_door_floor = -1
			_auto_close_timer = -1.0

	if is_inside_tree() and door_slide_duration > 0.01:
		var tw := create_tween()
		tw.set_parallel(true)
		tw.set_trans(Tween.TRANS_QUAD)
		tw.set_ease(Tween.EASE_IN_OUT)
		tw.tween_property(door_l, "position:x", target_l, door_slide_duration)
		tw.tween_property(door_r, "position:x", target_r, door_slide_duration)
		tw.finished.connect(func() -> void:
			_sync_door_collision(door_l, open)
			_sync_door_collision(door_r, open)
		)
		_door_tweens[floor_idx] = tw
	else:
		door_l.position.x = target_l
		door_r.position.x = target_r
		_sync_door_collision(door_l, open)
		_sync_door_collision(door_r, open)

	doors_changed.emit(floor_idx, open)


func _close_all_open_doors() -> float:
	var any_open: bool = false
	for fl in _door_pairs.keys():
		var fi: int = int(fl)
		if bool(_door_pairs[fi]["is_open"]):
			any_open = true
			_animate_doors(fi, false)
	return door_slide_duration if any_open else 0.0


func _close_all_other_doors(keep_open_floor: int) -> void:
	for fl in _door_pairs.keys():
		var fi: int = int(fl)
		if fi != keep_open_floor and bool(_door_pairs[fi]["is_open"]):
			_animate_doors(fi, false)


func _kill_door_tween(floor_idx: int) -> void:
	if _door_tweens.has(floor_idx):
		var tw: Tween = _door_tweens[floor_idx] as Tween
		if tw != null and tw.is_valid():
			tw.kill()
		_door_tweens.erase(floor_idx)


func _compute_max_lift_y() -> void:
	# Strictly clamp Floor 12 right below Roof_Slab-col_1695 bottom (41.80) minus cabin height (2.55)
	var roof_bottom_y: float = FALLBACK_ROOF_BOTTOM_Y
	if use_building_floor_node and _gltf_root != null:
		var roof_slab := _gltf_root.get_node_or_null("Roof_1700/Roof_Slab-col_1695/Object_4907") as MeshInstance3D
		if roof_slab != null and roof_slab.mesh != null:
			roof_bottom_y = roof_slab.mesh.get_aabb().position.y
	var safe_top_delta: float = maxf(0.0, roof_bottom_y - CABIN_HEIGHT - ROOF_CLEARANCE)
	effective_max_y = start_lift_y + minf(safe_top_delta, max_lift_y)


func _input(event: InputEvent) -> void:
	if is_panel_zoomed:
		if event is InputEventKey and event.pressed and not event.is_echo():
			if event.keycode == KEY_ESCAPE or event.keycode == KEY_E:
				_cancel_select_flash()
				exit_panel_zoom()
				var vp := get_viewport()
				if vp != null:
					vp.set_input_as_handled()
				return
		if event is InputEventMouseButton and event.pressed and not event.is_echo():
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT and hovered_floor >= 0 and _select_flash_timer < 0.0:
				on_floor_number_clicked(hovered_floor)
				var vp2 := get_viewport()
				if vp2 != null:
					vp2.set_input_as_handled()
				return
		return

	# Press E while inside a floor's PanelPromptZone -> open that floor's panel zoom
	if nearby_panel_floor >= 0 and event is InputEventKey and event.pressed and not event.is_echo():
		if event.keycode == KEY_E or event.is_action_pressed("interact"):
			enter_panel_zoom(nearby_panel_floor)
			var vp3 := get_viewport()
			if vp3 != null:
				vp3.set_input_as_handled()


func enter_panel_zoom(panel_idx: int = 0) -> void:
	if is_panel_zoomed or _panel_cam == null or not _panels.has(panel_idx):
		return
	var pinfo: Dictionary = _panels[panel_idx]
	var pmesh: Node3D = pinfo["panel_mesh"] as Node3D
	var y_delta: float = float(pinfo["y_delta"])

	var vp := get_viewport()
	if vp != null:
		_saved_player_cam = vp.get_camera_3d()
	_saved_mouse_mode = Input.mouse_mode

	var cam_world: Vector3 = pmesh.to_global(PANEL_CAM_OFFSET + Vector3(0.0, y_delta, 0.0))
	var focus_world: Vector3 = pmesh.to_global(PANEL_FOCUS_OFFSET + Vector3(0.0, y_delta, 0.0))
	var up_world: Vector3 = pmesh.global_transform.basis.y.normalized()
	_zoom_target_xform = Transform3D(Basis.looking_at((focus_world - cam_world).normalized(), up_world), cam_world)
	_zoom_start_xform = _saved_player_cam.global_transform if _saved_player_cam != null else _zoom_target_xform

	_panel_cam.global_transform = _zoom_start_xform
	_panel_cam.current = true
	_zoom_blend = 0.0
	is_panel_zoomed = true
	active_zoom_panel_floor = panel_idx
	hovered_floor = -1

	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if _player_ref != null and _player_ref.has_method("set_ui_panel_lock"):
		_player_ref.call("set_ui_panel_lock", true)
	_refresh_prompt()
	panel_zoom_changed.emit(true, panel_idx)


func exit_panel_zoom() -> void:
	if not is_panel_zoomed:
		return
	var old_floor: int = active_zoom_panel_floor
	is_panel_zoomed = false
	active_zoom_panel_floor = -1
	hovered_floor = -1
	_hide_all_highlights()
	if _panel_cam != null:
		_panel_cam.current = false
	if _saved_player_cam != null:
		_saved_player_cam.current = true
	Input.mouse_mode = _saved_mouse_mode
	if _player_ref != null and _player_ref.has_method("set_ui_panel_lock"):
		_player_ref.call("set_ui_panel_lock", false)
	_refresh_prompt()
	panel_zoom_changed.emit(false, old_floor)


func on_floor_number_clicked(target_fl: int) -> void:
	if _select_flash_timer >= 0.0:
		return
	var clamped_target: int = clampi(target_fl, 0, floors_to_climb)
	var pf: int = active_zoom_panel_floor if active_zoom_panel_floor >= 0 else (nearby_panel_floor if nearby_panel_floor >= 0 else 0)
	var caller_fl: int = int(_panels[pf]["caller_floor"]) if _panels.has(pf) else current_floor
	var t_label: String = "G" if clamped_target == 0 else str(clamped_target)
	floor_selected.emit(caller_fl, clamped_target, t_label)

	_show_floor_highlight(pf, clamped_target, Color(0.16, 0.96, 0.38, 0.72))
	if is_panel_zoomed and selected_feedback_duration > 0.01:
		_pending_caller = caller_fl
		_pending_target = clamped_target
		_select_flash_timer = selected_feedback_duration
	else:
		dispatch_trip(caller_fl, clamped_target)


func dispatch_trip(caller_fl: int, target_fl: int) -> void:
	var c_fl: int = clampi(caller_fl, 0, floors_to_climb)
	var t_fl: int = clampi(target_fl, 0, floors_to_climb)
	if is_panel_zoomed:
		exit_panel_zoom()

	# If lift is busy, queue trip cleanly (FIFO) without overlapping tweens
	if state != LiftState.IDLE:
		var trip := {"caller": c_fl, "target": t_fl}
		if _dispatch_queue.is_empty() or _dispatch_queue[_dispatch_queue.size() - 1] != trip:
			_dispatch_queue.append(trip)
		return

	active_caller_floor = c_fl
	active_target_floor = t_fl
	_auto_close_timer = -1.0
	_queue_cooldown_timer = -1.0

	# Stage 1: Pickup at caller_floor
	if current_floor != active_caller_floor:
		var wait_s: float = _close_all_open_doors()
		if wait_s > 0.0:
			_door_close_wait = wait_s
			_set_state(LiftState.CLOSING_FOR_PICKUP)
		else:
			_start_moving_to_pickup()
	else:
		# Lift is already at caller_floor -> open doors & wait for player to board
		_close_all_other_doors(active_caller_floor)
		_animate_doors(active_caller_floor, true)
		_enter_waiting_boarding()


func _start_moving_to_pickup() -> void:
	target_lift_y = floor_to_local_y(active_caller_floor)
	_set_state(LiftState.MOVING_TO_PICKUP)


func _enter_waiting_boarding() -> void:
	if active_caller_floor == active_target_floor:
		# Same floor requested -> leave doors open with normal auto-close
		pickup_ready.emit(active_caller_floor)
		_finish_trip_to_idle()
		return
	_boarding_timer = boarding_timeout
	_inside_settle_timer = -1.0
	_set_state(LiftState.WAITING_BOARDING)
	pickup_ready.emit(active_caller_floor)


func _start_closing_for_ride() -> void:
	var wait_s: float = _close_all_open_doors()
	if wait_s > 0.0:
		_door_close_wait = wait_s
		_set_state(LiftState.CLOSING_FOR_RIDE)
	else:
		_start_moving_to_target()


func _start_moving_to_target() -> void:
	target_lift_y = floor_to_local_y(active_target_floor)
	_set_state(LiftState.MOVING_TO_TARGET)


func _finish_trip_to_idle() -> void:
	active_caller_floor = -1
	active_target_floor = -1
	_boarding_timer = -1.0
	_inside_settle_timer = -1.0
	_queue_cooldown_timer = queue_exit_cooldown if not _dispatch_queue.is_empty() else -1.0
	_set_state(LiftState.IDLE)


func _show_floor_highlight(panel_idx: int, target_fl: int, col: Color) -> void:
	_hide_all_highlights()
	if not _panels.has(panel_idx):
		return
	var pinfo: Dictionary = _panels[panel_idx]
	var bmap: Dictionary = pinfo["btn_nodes"]
	if not bmap.has(target_fl):
		return
	var hq: MeshInstance3D = pinfo["hover_quad"] as MeshInstance3D
	var area: Area3D = bmap[target_fl] as Area3D
	if _shared_highlight_mat != null:
		_shared_highlight_mat.albedo_color = col
	hq.position = Vector3(area.position.x, area.position.y, -0.0005)
	hq.scale = Vector3(1.22 if target_fl >= 10 else 0.88, 0.85, 1.0)
	hq.visible = true


func _hide_all_highlights() -> void:
	for k in _panels.keys():
		var hq: MeshInstance3D = _panels[k]["hover_quad"] as MeshInstance3D
		if hq != null:
			hq.visible = false


func _cancel_select_flash() -> void:
	_select_flash_timer = -1.0
	_pending_caller = -1
	_pending_target = -1


func _physics_process(delta: float) -> void:
	if is_panel_zoomed:
		_update_panel_zoom_camera(delta)
		if _select_flash_timer >= 0.0:
			_step_select_flash(delta)
		else:
			_update_zoomed_cursor_hover()
	_step_auto_close_and_queue(delta)
	_step_lift_motion(delta)


func _step_select_flash(delta: float) -> void:
	if _select_flash_timer < 0.0:
		return
	_select_flash_timer -= delta
	if _select_flash_timer <= 0.0:
		var c: int = _pending_caller
		var t: int = _pending_target
		_select_flash_timer = -1.0
		_pending_caller = -1
		_pending_target = -1
		if c >= 0 and t >= 0:
			dispatch_trip(c, t)


func _step_auto_close_and_queue(delta: float) -> void:
	if state != LiftState.IDLE:
		return
	if _queue_cooldown_timer >= 0.0:
		_queue_cooldown_timer -= delta
		if _queue_cooldown_timer <= 0.0:
			_queue_cooldown_timer = -1.0
			if not _dispatch_queue.is_empty():
				var nxt: Dictionary = _dispatch_queue.pop_front()
				dispatch_trip(int(nxt["caller"]), int(nxt["target"]))
				return
	if _open_door_floor >= 0 and _auto_close_timer >= 0.0:
		_auto_close_timer -= delta
		if _auto_close_timer <= 0.0:
			_auto_close_timer = -1.0
			_animate_doors(_open_door_floor, false)


func _update_panel_zoom_camera(delta: float) -> void:
	if _panel_cam == null:
		return
	var a: float = 1.0 - exp(-zoom_lerp_speed * delta)
	_zoom_blend = lerpf(_zoom_blend, 1.0, a)
	_panel_cam.global_transform = _zoom_start_xform.interpolate_with(_zoom_target_xform, _zoom_blend)


func _update_zoomed_cursor_hover() -> void:
	hovered_floor = -1
	_hide_all_highlights()
	if _panel_cam == null or _ray_query == null:
		return
	var vp := get_viewport()
	if vp == null:
		return
	var world := _panel_cam.get_world_3d()
	if world == null:
		return
	var mpos: Vector2 = vp.get_mouse_position()
	var origin: Vector3 = _panel_cam.project_ray_origin(mpos)
	var dir: Vector3 = _panel_cam.project_ray_normal(mpos)
	_ray_query.from = origin
	_ray_query.to = origin + dir * 4.0
	_ray_query.collision_mask = FLOOR_BTN_LAYER

	var hit: Dictionary = world.direct_space_state.intersect_ray(_ray_query)
	if not hit.is_empty():
		var col: Object = hit.get("collider")
		if _floor_btn_map.has(col):
			var info: Dictionary = _floor_btn_map[col]
			if int(info["panel_floor"]) == active_zoom_panel_floor:
				hovered_floor = int(info["target_floor"])
				_show_floor_highlight(active_zoom_panel_floor, hovered_floor, Color(0.18, 0.92, 0.36, 0.45))


func _step_lift_motion(delta: float) -> void:
	if _cabin_group == null:
		return
	match state:
		LiftState.CLOSING_FOR_PICKUP:
			_door_close_wait -= delta
			if _door_close_wait <= 0.0:
				_start_moving_to_pickup()

		LiftState.MOVING_TO_PICKUP:
			if _advance_cabin_toward_target(delta):
				current_floor = active_caller_floor
				_close_all_other_doors(current_floor)
				_animate_doors(current_floor, true)
				_enter_waiting_boarding()

		LiftState.WAITING_BOARDING:
			if player_inside_cabin:
				if _inside_settle_timer < 0.0:
					_inside_settle_timer = inside_settle_delay
				else:
					_inside_settle_timer -= delta
					if _inside_settle_timer <= 0.0:
						_start_closing_for_ride()
						return
			else:
				_inside_settle_timer = -1.0
				_boarding_timer -= delta
				if _boarding_timer <= 0.0:
					# Nobody boarded in time -> auto-close cleanly, cancel this leg, check queue
					_animate_doors(current_floor, false)
					_finish_trip_to_idle()

		LiftState.CLOSING_FOR_RIDE:
			_door_close_wait -= delta
			if _door_close_wait <= 0.0:
				_start_moving_to_target()

		LiftState.MOVING_TO_TARGET:
			if _advance_cabin_toward_target(delta):
				current_floor = active_target_floor
				_close_all_other_doors(current_floor)
				_animate_doors(current_floor, true)
				lift_arrived_floor.emit(current_floor)
				if current_floor >= floors_to_climb:
					lift_arrived_top.emit()
				_finish_trip_to_idle()


func _advance_cabin_toward_target(delta: float) -> bool:
	var diff: float = target_lift_y - _current_lift_y
	var dir_sign: float = 1.0 if diff >= 0.0 else -1.0
	var remaining: float = absf(diff)
	var ramp: float = clampf(remaining / 1.6 + 0.25, 0.25, 1.0)
	var step_dist: float = minf(lift_speed * ramp * delta, remaining)
	var next_y: float = clampf(_current_lift_y + dir_sign * step_dist, start_lift_y, effective_max_y)
	_current_lift_y = next_y
	_cabin_group.position.y = next_y

	if absf(target_lift_y - next_y) <= 0.0005:
		_current_lift_y = clampf(target_lift_y, start_lift_y, effective_max_y)
		_cabin_group.position.y = _current_lift_y
		return true
	return false


func _set_state(next: LiftState) -> void:
	if state == next:
		return
	state = next
	lift_state_changed.emit(int(next))


func floor_to_local_y(floor_idx: int) -> float:
	var ci: int = clampi(floor_idx, 0, floors_to_climb)
	var raw_y: float = start_lift_y + (float(_door_pairs[ci]["door_y"]) if _door_pairs.has(ci) else float(ci) * floor_spacing)
	return clampf(raw_y, start_lift_y, effective_max_y)


func get_panels_summary() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for spec in PANEL_SPECS:
		var idx: int = int(spec[0])
		if _panels.has(idx):
			var p: Dictionary = _panels[idx]
			out.append({
				"panel_index": idx,
				"label": p["label"],
				"caller_floor": p["caller_floor"],
				"node_name": p["node_name"],
				"arrow_mode": p["arrow_mode"],
				"has_prompt_zone": p["prompt_zone"] != null,
				"buttons": (p["btn_nodes"] as Dictionary).size(),
			})
	return out


func get_door_pairs_summary() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for i in range(floors_to_climb + 1):
		if _door_pairs.has(i):
			var d: Dictionary = _door_pairs[i]
			out.append({
				"floor": i,
				"label": d["label"],
				"node": d["floor_node"],
				"door_l": d["door_l"].name,
				"door_r": d["door_r"].name,
				"y": d["door_y"],
				"is_open": d["is_open"],
			})
	return out


func is_floor_door_open(floor_idx: int) -> bool:
	if not _door_pairs.has(floor_idx):
		return false
	return bool(_door_pairs[floor_idx]["is_open"])


func get_queue_size() -> int:
	return _dispatch_queue.size()
