@tool
extends Node3D

## Ensures every MeshInstance3D inside this building has a matching StaticBody3D
## + CollisionShape3D (trimesh / ConcavePolygonShape3D) in its local space so
## players and vehicles cannot walk or pass through walls, floors, or geometry.

@export var generate_on_ready: bool = true
@export_flags_3d_physics var collision_layer: int = 1
@export_flags_3d_physics var collision_mask: int = 1
@export var rebuild_collision_now: bool = false:
	set(v):
		rebuild_collision_now = false
		if is_inside_tree():
			ensure_solid_collision(true)


func _ready() -> void:
	if generate_on_ready:
		call_deferred("ensure_solid_collision", false)


func ensure_solid_collision(force_rebuild: bool = false) -> void:
	if not is_inside_tree():
		return

	var meshes_checked := 0
	var colliders_active := 0
	var stack: Array[Node] = [self]

	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		for ch in cur.get_children():
			stack.push_back(ch)

		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh == null:
				continue
			meshes_checked += 1

			var body := mi.get_node_or_null("SolidStaticBody3D") as StaticBody3D
			var col: CollisionShape3D = null
			if body != null:
				col = body.get_node_or_null("CollisionShape3D") as CollisionShape3D

			if not force_rebuild and _has_valid_existing_collider(mi):
				if body != null:
					body.collision_layer = collision_layer
					body.collision_mask = collision_mask
				colliders_active += 1
				continue

			var shape := mi.mesh.create_trimesh_shape()
			if shape == null:
				continue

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
			colliders_active += 1

	print("[SolidBuildingCollision] %s: %d meshes checked, %d solid colliders active." % [name, meshes_checked, colliders_active])


func _has_valid_existing_collider(mi: MeshInstance3D) -> bool:
	for ch in mi.get_children():
		if ch is StaticBody3D:
			for sub in ch.get_children():
				if sub is CollisionShape3D and (sub as CollisionShape3D).shape != null:
					return true
	return false
