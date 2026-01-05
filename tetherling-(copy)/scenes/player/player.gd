extends RigidBody2D

# --- 调整区 ---
@export_group("Rope Controls")
@export var shoot_speed: float = 2000.0
@export var swing_force: float = 1500.0

# [你的需求] 这里拆分了收放速度，方便手感微调
@export var climb_speed: float = 150.0   # 收绳速度
@export var descend_speed: float = 100.0 # 放绳速度

# 引用
@onready var rope_left: VerletRope = $RopeLeft
@onready var rope_right: VerletRope = $RopeRight

func _ready():
	rope_left.top_level = true
	rope_right.top_level = true
	
	# [核心修复] 认主归宗
	# 把主角自己的 RID 传给绳子，让绳子碰撞检测时忽略主角
	rope_left.parent_rid = self.get_rid()
	rope_right.parent_rid = self.get_rid()

func _physics_process(delta):
	var mouse_pos = get_global_mouse_position()
	
	# 1. 射绳 & 切绳
	if Input.is_action_just_pressed("hook_left"): try_shoot(rope_left, mouse_pos)
	if Input.is_action_just_released("hook_left"): rope_left.cut_rope()
	if Input.is_action_just_pressed("hook_right"): try_shoot(rope_right, mouse_pos)
	if Input.is_action_just_released("hook_right"): rope_right.cut_rope()
	
	# 2. 绳长控制 (只改绳子的"目标长度"数值)
	var change = 0.0
	# 注意：这里我们用两套速度
	if Input.is_action_pressed("rope_shorten"): 
		change -= climb_speed * delta
	if Input.is_action_pressed("rope_lengthen"): 
		change += descend_speed * delta
	
	if rope_left.is_active: rope_left.change_target_length(change)
	if rope_right.is_active: rope_right.change_target_length(change)
	
	# 3. 更新绳子物理 (Verlet 模拟)
	rope_left.update_simulation(delta, global_position)
	rope_right.update_simulation(delta, global_position)
	
	# Player.gd -> _physics_process 的最后面

	## --- Debug 打印 (每 60 帧打印一次，防止刷屏) ---
	#if Engine.get_physics_frames() % 60 == 0:
		#if rope_left.is_active:
			#print("--- 左绳 Debug ---")
			#print("1. 目标长度 (Limit): ", rope_left.target_rope_length)
			#print("2. 物理实长 (Poly): ", rope_left.get_physical_length())
			#print("3. 直线距离 (Dist): ", global_position.distance_to(rope_left.particles.back().pos))
			#
			#var dir = rope_left.get_pull_direction(global_position)
			#var v_radial = linear_velocity.dot(dir)
			#print("4. 径向速度 (V_Rad): ", v_radial) # 负数=远离，正数=靠近
			#print("5. 粒子数量: ", rope_left.particles.size())
	# --- Debug 监控 (每 5 帧一次) ---
	if Engine.get_physics_frames() % 5 == 0:
		if rope_left.is_active:
			var poly_len = rope_left.get_physical_length()
			var target_len = rope_left.target_rope_length
			var error = poly_len - target_len
			
			# 获取一下当前的径向速度
			var dir = rope_left.get_pull_direction(global_position)
			var v_rad = linear_velocity.dot(dir)
			
			#print("目标: %4.1f | 实际: %4.1f | 误差: %4.1f | 速度: %4.1f" % [target_len, poly_len, error, v_rad])

func _integrate_forces(state: PhysicsDirectBodyState2D):
	# 左右摆荡
	var input_x = Input.get_axis("move_left", "move_right")
	if input_x != 0:
		state.apply_force(Vector2(input_x * swing_force, 0))
	
	# 应用物理约束
	solve_path_constraint(state, rope_left)
	solve_path_constraint(state, rope_right)

func solve_path_constraint(state: PhysicsDirectBodyState2D, rope: VerletRope):
	if not rope.is_active: return
	
	var current_poly_len = rope.get_physical_length()
	var limit_len = rope.target_rope_length
	var dir = rope.get_pull_direction(state.transform.origin)
	var v_radial = state.linear_velocity.dot(dir)
	var error = current_poly_len - limit_len
	
	# -----------------------------------------------------------------
	# 1. 主动收绳 (Climbing) - [核心去弹：移除智能加速]
	# -----------------------------------------------------------------
	if Input.is_action_pressed("rope_shorten"):
		# 只要绳子不是松得像面条 (-20.0)，就可以收
		if error > -20.0:
			
			# [修改] 只有这一行！恒定速度！
			# 不管误差是 1 还是 100，速度永远是 climb_speed。
			# 这就是"电梯"，绝对不会弹。
			var target_speed = climb_speed
			
			# 只要当前向心速度没达到目标速度，就加速
			if v_radial < target_speed:
				# 这里的 blend 是"油门响应速度"
				# 0.1 = 慢慢加速 (极柔)
				# 0.5 = 正常
				# 1.0 = 瞬间达到 (极硬)
				# 建议 0.2 ~ 0.3，给一点惯性启动时间，消除启动时的顿挫
				var blend = 0.3
				var new_speed = lerp(v_radial, target_speed, blend)
				
				state.linear_velocity -= dir * v_radial
				state.linear_velocity += dir * new_speed
				return

	# -----------------------------------------------------------------
	# 2. 主动放绳 (Lengthening)
	# -----------------------------------------------------------------
	if Input.is_action_pressed("rope_lengthen"):
		var allowed_fall_speed = -descend_speed
		if v_radial < allowed_fall_speed:
			state.linear_velocity -= dir * v_radial
			state.linear_velocity += dir * allowed_fall_speed
		return

	# -----------------------------------------------------------------
	# 3. 被动约束 (Swinging)
	# -----------------------------------------------------------------
	
	# 刹车区保持 2.0，保证最后阶段的软着陆
	var brake_zone = 2.0
	
	if error > -brake_zone:
		# 只有远离时才限制
		if v_radial < 0:
			var weight = clamp((error + brake_zone) / brake_zone, 0.0, 1.0)
			
			# 还是那个 95% 的软锁
			var stiffness_factor = 0.95 
			
			state.linear_velocity -= dir * v_radial * weight * stiffness_factor
	
	# [已删除] 位置修正 (Position Correction)
	# 以前这里有一段 if error > 2.0 的代码。
	# 我把它删了！！！！！！！


func try_shoot(rope: VerletRope, target: Vector2):
	var space_state = get_world_2d().direct_space_state
	var query = PhysicsRayQueryParameters2D.create(global_position, target)
	query.exclude = [self.get_rid()]
	var result = space_state.intersect_ray(query)
	
	if result:
		# 1. 先生成绳子
		rope.spawn_rope(global_position, result.position)
		
		# [核心修复] 强制覆盖绳子的目标长度
		# 算出实际距离
		var real_dist = global_position.distance_to(result.position)
		
		# 设定一个安全底线 (比如 40.0)
		# 如果实际距离只有 15，我们也强行把绳子逻辑长度设为 40。
		# 这样绳子就是松垮垮地垂在地上，而不是紧绷着跟墙打架。
		var safe_min_length = 30.0
		
		# 更新绳子的逻辑长度
		rope.target_rope_length = max(real_dist, safe_min_length)
		
		# 同步更新这一帧的节长，防止视觉上瞬间抽搐
		# 我们需要调用一下绳子内部的方法来重新分配节长
		rope.force_update_segment_length()
