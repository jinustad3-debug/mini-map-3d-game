extends Node

## Builds complete, lightweight solid collision for EVERY mesh/part in "RIHAN JIN"
## WITHOUT modifying any existing textures, UVs, or materials:
##   1. Static parts -> 1 single StaticBody3D ("RihanStructureBody", layer 1).
##   2. Moving LiftCabinGroup (Object_9, Object_10, Object_11) -> AnimatableBody3D
##      with sync_to_physics = true and exact trimesh shapes matching each cabin mesh.
##   3. Moving per-floor center-splitting doors (Elevator_Door_L/R) -> each leaf gets
##      a child AnimatableBody3D ("DoorAnimBody") with sync_to_physics = true and an
##      exact BoxShape3D matching its mesh AABB. RihanLiftController ALSO syncs each
##      body's PhysicsServer3D transform and disables the shape while doors are open
##      so no invisible collider can ever trap the player inside the lift!

const COLLISION_LAYER: int = 1
const COLLISION_MASK: int = 1

var static_meshes_merged: int = 0
var static_tris_merged: int = 0
var static_bodies_created: int = 0
var anim_door_bodies_created: int = 0
var anim_cabin_shapes_created: int = 0
var structure_body: StaticBody3D = null
var cabin_body: AnimatableBody3D = null


func _ready() -> void:
	build_full_collision()


func build_full_collision() -> void:
	var building: Node = get_parent()
	if building == null:
		return
	var gltf_root: Node3D = building.get_node_or_null("Sketchfab_model/root/GLTF_SceneRootNode") as Node3D
	if gltf_root == null:
		return

	var old_body := gltf_root.get_node_or_null("RihanStructureBody")
	if old_body != null:
		old_body.queue_free()

	static_meshes_merged = 0
	static_tris_merged = 0
	static_bodies_created = 0
	anim_door_bodies_created = 0
	anim_cabin_shapes_created = 0

	var root_inv: Transform3D = (
		gltf_root.global_transform.affine_inverse()
		if gltf_root.is_inside_tree()
		else Transform3D.IDENTITY
	)
	var all_faces := PackedVector3Array()
	var stack: Array[Node] = [gltf_root]

	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		var cname: String = str(cur.name).to_lower()

		if cname == "liftcabingroup" or cname.contains("elevator_car"):
			continue

		if cname.contains("elevator_door"):
			_attach_door_anim_body(cur as Node3D)
			continue

		# Skip purely visual overlay children added on lift button panels
		if (
			cname.begins_with("upbutton")
			or cname.begins_with("uparrow")
			or cname.begins_with("downarrow")
			or cname.begins_with("floornumbers")
			or cname.begins_with("floorpanel")
			or cname.begins_with("floorbtn_")
			or cname == "floorclickboxes"
			or cname == "floorhoverhighlight"
		):
			continue

		for ch in cur.get_children():
			stack.push_back(ch)

		if not (cur is MeshInstance3D):
			continue
		var mi := cur as MeshInstance3D
		if mi.mesh == null:
			continue

		var rel_xf: Transform3D = (
			root_inv * mi.global_transform
			if gltf_root.is_inside_tree()
			else _chain_transform(mi, gltf_root)
		)
		var faces: PackedVector3Array = mi.mesh.get_faces()
		if faces.is_empty():
			continue

		var start_idx: int = all_faces.size()
		all_faces.resize(start_idx + faces.size())
		for i in range(faces.size()):
			all_faces[start_idx + i] = rel_xf * faces[i]

		static_meshes_merged += 1
		static_tris_merged += faces.size() / 3

	if not all_faces.is_empty():
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(all_faces)

		structure_body = StaticBody3D.new()
		structure_body.name = "RihanStructureBody"
		structure_body.collision_layer = COLLISION_LAYER
		structure_body.collision_mask = COLLISION_MASK

		var col := CollisionShape3D.new()
		col.name = "StructureShape"
		col.shape = shape
		structure_body.add_child(col)
		gltf_root.add_child(structure_body)
		static_bodies_created = 1

	_setup_cabin_anim_collision(gltf_root)


func _attach_door_anim_body(door_node: Node3D) -> void:
	if door_node == null:
		return
	var existing := door_node.get_node_or_null("DoorAnimBody") as AnimatableBody3D
	if existing != null:
		existing.sync_to_physics = true
		existing.collision_layer = COLLISION_LAYER
		existing.collision_mask = COLLISION_MASK
		anim_door_bodies_created += 1
		return

	var mesh_mi: MeshInstance3D = null
	for ch in door_node.get_children():
		if ch is MeshInstance3D and (ch as MeshInstance3D).mesh != null:
			mesh_mi = ch as MeshInstance3D
			break
	if mesh_mi == null:
		return

	var aabb: AABB = mesh_mi.mesh.get_aabb()
	var body := AnimatableBody3D.new()
	body.name = "DoorAnimBody"
	body.sync_to_physics = true
	body.collision_layer = COLLISION_LAYER
	body.collision_mask = COLLISION_MASK

	var col := CollisionShape3D.new()
	col.name = "DoorCollisionShape"
	var box := BoxShape3D.new()
	box.size = aabb.size
	col.shape = box
	col.position = mesh_mi.position + aabb.get_center()
	body.add_child(col)
	door_node.add_child(body)
	anim_door_bodies_created += 1


func _setup_cabin_anim_collision(gltf_root: Node3D) -> void:
	var cabin := gltf_root.get_node_or_null("Floor_01_60/Floor_01_Elevator_Car_1/LiftCabinGroup") as AnimatableBody3D
	if cabin == null:
		return
	cabin_body = cabin
	cabin.sync_to_physics = true
	cabin.collision_layer = COLLISION_LAYER
	cabin.collision_mask = COLLISION_MASK

	for ch in cabin.get_children():
		if str(ch.name).begins_with("CabinPartCol_"):
			ch.queue_free()

	var old_floor := cabin.get_node_or_null("LiftFloorCollider")
	if old_floor != null:
		old_floor.queue_free()

	var cabin_inv: Transform3D = cabin.global_transform.affine_inverse() if cabin.is_inside_tree() else Transform3D.IDENTITY
	for part_name in ["Object_9", "Object_10", "Object_11"]:
		var part := cabin.get_node_or_null(part_name) as MeshInstance3D
		if part == null:
			part = gltf_root.get_node_or_null("Floor_01_60/Floor_01_Elevator_Car_1/" + part_name) as MeshInstance3D
		if part == null or part.mesh == null:
			continue
		var rel_xf: Transform3D = (
			cabin_inv * part.global_transform
			if cabin.is_inside_tree() and part.is_inside_tree()
			else part.transform
		)
		var col := CollisionShape3D.new()
		col.name = "CabinPartCol_" + part_name
		if part_name == "Object_9":
			# Solid 0.16m box flush with top of Object_9 (y=0.03) prevents tunneling during downward rides
			var aabb: AABB = part.mesh.get_aabb()
			var box := BoxShape3D.new()
			box.size = Vector3(aabb.size.x, 0.16, aabb.size.z)
			col.shape = box
			col.position = rel_xf.origin + Vector3(aabb.get_center().x, aabb.end.y - 0.08, aabb.get_center().z)
		else:
			var shape := part.mesh.create_trimesh_shape()
			if shape == null:
				continue
			col.shape = shape
			col.transform = rel_xf
		cabin.add_child(col)
		anim_cabin_shapes_created += 1


func _chain_transform(node: Node3D, stop_at: Node) -> Transform3D:
	var xf: Transform3D = node.transform
	var p: Node = node.get_parent()
	while p != null and p != stop_at:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf
