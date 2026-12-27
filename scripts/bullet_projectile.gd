extends Area3D

## Physical 3D bullet projectile with swept ray-segment collision detection
## every physics step so high-speed shots never tunnel through walls, vehicles, or enemies.

@export var speed: float = 180.0
@export var damage: float = 28.0
@export var impulse: float = 14.0
@export var max_lifetime: float = 2.0
@export var max_distance: float = 260.0
@export var hit_collision_mask: int = 1 | 2

var _direction: Vector3 = Vector3.FORWARD
var _exclude_rids: Array[RID] = []
var _owner_weapon: Node = null
var _age: float = 0.0
var _distance_traveled: float = 0.0
var _active: bool = false


func _ready() -> void:
	# Swept segment raycast handles collision deterministically without tunneling.
	monitoring = false
	monitorable = false


func init_bullet(
	start_pos: Vector3,
	direction: Vector3,
	owner_excludes: Array[RID] = [],
	owner_weapon: Node = null,
	custom_damage: float = -1.0,
	custom_impulse: float = -1.0,
	custom_mask: int = -1
) -> void:
	global_position = start_pos
	_direction = direction.normalized() if direction.length_squared() > 0.000001 else Vector3.FORWARD
	_exclude_rids = owner_excludes.duplicate()
	_owner_weapon = owner_weapon
	if custom_damage >= 0.0:
		damage = custom_damage
	if custom_impulse >= 0.0:
		impulse = custom_impulse
	if custom_mask >= 0:
		hit_collision_mask = custom_mask

	var up_ref := Vector3.UP if absf(_direction.dot(Vector3.UP)) < 0.98 else Vector3.RIGHT
	look_at(start_pos + _direction * 10.0, up_ref)
	_age = 0.0
	_distance_traveled = 0.0
	_active = true


func _physics_process(delta: float) -> void:
	if not _active:
		return

	_age += delta
	if _age >= max_lifetime or _distance_traveled >= max_distance:
		queue_free()
		return

	var step_vec := _direction * speed * delta
	var step_len := step_vec.length()
	if step_len <= 0.00001:
		return
	var next_pos := global_position + step_vec

	var space_state := get_world_3d().direct_space_state
	if space_state != null:
		var query := PhysicsRayQueryParameters3D.create(global_position, next_pos, hit_collision_mask, _exclude_rids)
		query.collide_with_areas = false
		query.collide_with_bodies = true
		var hit := space_state.intersect_ray(query)
		if not hit.is_empty():
			var hit_pos: Vector3 = hit["position"]
			var hit_normal: Vector3 = hit["normal"]
			var collider = hit.get("collider")
			global_position = hit_pos
			_apply_hit(collider, hit_pos, hit_normal)
			_active = false
			queue_free()
			return

	global_position = next_pos
	_distance_traveled += step_len


func _apply_hit(collider, hit_pos: Vector3, hit_normal: Vector3) -> void:
	if collider != null:
		if collider.has_method("take_damage"):
			collider.call("take_damage", damage, hit_pos, hit_normal)
		if collider is RigidBody3D:
			var rb := collider as RigidBody3D
			rb.apply_impulse(_direction * impulse, hit_pos - rb.global_position)

	if _owner_weapon != null and is_instance_valid(_owner_weapon) and _owner_weapon.has_method("on_bullet_impact"):
		_owner_weapon.call("on_bullet_impact", hit_pos, hit_normal)
	else:
		_spawn_fallback_sparks(hit_pos, hit_normal)


func _spawn_fallback_sparks(hit_pos: Vector3, hit_normal: Vector3) -> void:
	var scene_root := get_tree().current_scene
	if scene_root == null:
		return
	var p := CPUParticles3D.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.82, 0.35, 1.0)
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.03, 0.03, 0.08)
	mesh.material = mat
	p.one_shot = true
	p.explosiveness = 1.0
	p.amount = 8
	p.lifetime = 0.22
	p.mesh = mesh
	p.direction = hit_normal
	p.spread = 50.0
	p.initial_velocity_min = 3.0
	p.initial_velocity_max = 7.0
	p.gravity = Vector3(0.0, -14.0, 0.0)
	scene_root.add_child(p)
	p.global_position = hit_pos + hit_normal * 0.03
	p.emitting = true
	get_tree().create_timer(0.3).timeout.connect(p.queue_free)
