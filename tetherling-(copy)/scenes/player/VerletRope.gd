class_name VerletRope extends Node2D

@export var gravity: float = 1500.0
@export var friction: float = 0.99
# [优化] 降到 20 或 25。40 太吃性能了，且容易产生高频抖动。
@export var fixed_particle_count: int = 25
@export var rope_thickness: float = 1.0

class RopeParticle:
	var pos: Vector2
	var old_pos: Vector2
	var is_pinned: bool = false

var particles: Array[RopeParticle] = []
var line_2d: Line2D
var is_active: bool = false
var target_rope_length: float = 0.0
var current_segment_len: float = 10.0 
var parent_rid: RID 

func _ready():
	line_2d = Line2D.new()
	line_2d.width = 3.0
	line_2d.default_color = Color.WHITE
	add_child(line_2d)

func spawn_rope(start_pos: Vector2, end_pos: Vector2):
	particles.clear()
	is_active = true
	var dist = start_pos.distance_to(end_pos)
	target_rope_length = max(dist * 1.05, 20.0)
	
	var count = fixed_particle_count
	current_segment_len = target_rope_length / float(count)
	
	for i in range(count):
		var p = RopeParticle.new()
		var t = float(i) / float(max(1, count - 1))
		p.pos = start_pos.lerp(end_pos, t)
		p.old_pos = p.pos
		if i == count - 1:
			p.is_pinned = true
			p.pos = end_pos
		particles.append(p)

func change_target_length(amount: float):
	target_rope_length += amount
	target_rope_length = clamp(target_rope_length, 20.0, 400.0)
	if particles.size() > 1:
		current_segment_len = target_rope_length / float(particles.size())

func cut_rope():
	is_active = false
	particles.clear()
	line_2d.clear_points()

# --- 核心物理循环 (三明治法) ---
func update_simulation(delta: float, player_pos: Vector2):
	if not is_active or particles.is_empty(): 
		line_2d.clear_points()
		return

	particles[0].pos = player_pos
	
	# 1. Verlet 积分
	for p in particles:
		if p.is_pinned: continue
		var vel = p.pos - p.old_pos
		p.old_pos = p.pos
		p.pos += vel * friction + Vector2(0, gravity) * delta * delta
	
	# 2. 距离约束 (30次，算硬度)
	var iteration = 25
	for k in range(iteration):
		for i in range(particles.size() - 1):
			var p1 = particles[i]
			var p2 = particles[i+1]
			var delta_pos = p2.pos - p1.pos
			var dist = delta_pos.length()
			
			if dist <= current_segment_len: continue
			
			var diff = (dist - current_segment_len) / dist
			var move = delta_pos * 0.5 * diff
			if not p1.is_pinned and not p2.is_pinned:
				p1.pos += move
				p2.pos -= move
			elif p1.is_pinned: p2.pos -= move * 2
			elif p2.is_pinned: p1.pos += move * 2
	
	# 3. [核心修改] 碰撞检测放到最后做！
	# 保证这一帧结束时，粒子绝对是在墙外面的。
	_solve_collision()

	# 4. 视觉更新
	var pts = []
	pts.append(to_local(player_pos))
	for i in range(1, particles.size()):
		pts.append(to_local(particles[i].pos))
	line_2d.points = pts

# 拆分出来的距离约束逻辑
func _solve_distance_constraint(iterations: int):
	for k in range(iterations):
		for i in range(particles.size() - 1):
			var p1 = particles[i]
			var p2 = particles[i+1]
			var delta_pos = p2.pos - p1.pos
			var dist = delta_pos.length()
			
			if dist <= current_segment_len: continue
			
			var diff = (dist - current_segment_len) / dist
			var move = delta_pos * 0.5 * diff
			if not p1.is_pinned and not p2.is_pinned:
				p1.pos += move
				p2.pos -= move
			elif p1.is_pinned: p2.pos -= move * 2
			elif p2.is_pinned: p1.pos += move * 2

func _solve_collision():
	var space_state = get_world_2d().direct_space_state
	
	# 遍历所有粒子 (除了头尾)
	for i in range(1, particles.size() - 1): 
		var p = particles[i]
		
		# 射线检测：从上一帧位置 -> 当前位置
		var query = PhysicsRayQueryParameters2D.create(p.old_pos, p.pos)
		if parent_rid.is_valid(): query.exclude = [parent_rid]
		var result = space_state.intersect_ray(query)
		
		if result:
			# 1. 位置修正：把粒子推到墙表面 + 厚度
			# 保持你觉得不穿模的厚度 (比如 3.0 或 5.0)
			p.pos = result.position + result.normal * rope_thickness
			
			# 2. [核心修改] 速度归零 (变成粘性绳子)
			# 删掉了之前所有的 tangent 计算
			# 直接把 old_pos 设为当前 pos，意味着粒子失去了所有动能，瞬间静止。
			p.old_pos = p.pos

# --- 接口 ---
func get_physical_length() -> float:
	var total = 0.0
	for i in range(particles.size() - 1):
		total += particles[i].pos.distance_to(particles[i+1].pos)
	return total

func get_pull_direction(player_pos: Vector2) -> Vector2:
	if particles.size() > 1:
		return (particles[1].pos - player_pos).normalized()
	return Vector2.ZERO

# 强制刷新 (防止 Player 调用报错)
func force_update_segment_length():
	if particles.size() > 1:
		current_segment_len = target_rope_length / float(particles.size())
