class_name EnemySpawner
extends Node2D
## 敌人生成器：按间隔在玩家周围生成敌人，直到达到最大存活数量。
##
## 通过 initialize() 接收目标玩家与敌人容器引用，不依赖 Main 场景的硬编码节点路径。
## 生成位置在玩家周围 spawn_min_distance～spawn_max_distance 距离环上随机取点：
## 候选点若落在有效区域外、玩家安全半径内、或与现有敌人间距不足（P2-C2.2
## 防初始重叠），直接拒绝该候选点并重新采样（不做边界 clamp，避免敌人
## 集中贴边），重试耗尽后跳过本次生成。
## 敌人数量的权威统计在 EnemyContainer：本生成器通过它判断 max_alive，
## 自身不维护计数。
## 死亡结算链（P2-C1）：生成的敌人死亡时，本组件把 died 事件转发为
## enemy_died 信号，供 GameWorld 等结算层生成经验物品。

## 本生成器生成的敌人死亡时发出（转发 Enemy.died）。
signal enemy_died(enemy: Enemy)

@export_group("Content")
## 要生成的敌人场景。
@export var enemy_scene: PackedScene
## 敌人静态数据。
@export var enemy_data: EnemyData
## 快速型源石虫场景（P2-E1）：普通周期刷怪按 fast_enemy_chance 概率
## 抽中时使用。与 elite 生成路径无关——精英生成不参与概率抽取。
## 未配置（null）时概率视为 0，回退为普通敌人（防御式回退）。
@export var fast_enemy_scene: PackedScene
## 快速型源石虫静态数据（P2-E1）。
@export var fast_enemy_data: EnemyData
## 结晶喷射源石虫场景（P2-E2）：三路分段抽取抽中远程型时使用。
## 未配置（null）时远程概率视为 0，回退为普通敌人（防御式回退）。
@export var ranged_enemy_scene: PackedScene
## 结晶喷射源石虫静态数据（P2-E2）。
@export var ranged_enemy_data: EnemyData

@export_group("Spawn Rules")
## 生成间隔（秒）。运行时修改请使用 set_spawn_interval()。
@export var spawn_interval: float = 2.0
## 最大同时存活敌人数（依据 EnemyContainer 的权威计数）。
@export var max_alive: int = 24
## 玩家安全半径：不在此范围内生成。
@export var safe_radius: float = 180.0
## 生成距离下限（距玩家）。
@export var spawn_min_distance: float = 260.0
## 生成距离上限（距玩家）。
@export var spawn_max_distance: float = 340.0

## 敌人碰撞半径加余量，用于收窄生成候选区。
const _EDGE_INSET: float = 10.0
## 单次生成尝试随机取点的最大次数。
const _MAX_POSITION_ATTEMPTS: int = 8
## 敌人间最小生成间距（px）：普通源石虫双方本体碰撞半径（5×2）+ 2px 余量。
## 只避免初始位置严重重叠，不追求生成时互不接触。
## P2-D2 起为动态间距的下限：实际间距 = max(本值, 双方碰撞半径之和 + 余量)。
const MIN_SPAWN_SEPARATION: float = 12.0
## 动态生成间距在双方本体碰撞半径之和之外附加的余量（P2-D2）。
const SPAWN_SEPARATION_MARGIN: float = 2.0

var _target: Node2D
var _enemy_container: EnemyContainer
var _play_area: Rect2 = Rect2()
var _rng := RandomNumberGenerator.new()
var _timer: Timer
## 行动暂停时保存的刷怪冷却剩余时间（秒）。
## 负值表示当前没有有效的暂停快照。生命周期（P2-D2 显式化）：
## pause_spawning() 写入 → resume_spawning() 消费 / start_spawning()
## （开始新周期）清除 / discard_paused_spawn_snapshot()（终止与完成
## 路径）显式丢弃。不变式：快照只在行动暂停期间存在——波次切换
## 只会发生在行动激活期间，此时不存在快照，因此不会出现旧波剩余
## 冷却被恢复到新波次的情况（P2-D1.1）；终止态的快照由 discard
## 显式清除（P2-D2），双保险保证旧快照不可能复活。
var _paused_cooldown: float = -1.0
## 普通周期刷怪抽中快速型的概率（P2-E1）：由 WaveManager 每波开始时
## 经 set_wave_parameters 注入当前 WaveData.fast_enemy_chance。
## 只影响普通周期刷怪；精英生成直接调 try_spawn_one_of，不经本概率。
var _fast_enemy_chance: float = 0.0
## 普通周期刷怪抽中远程型的概率（P2-E2）：注入方式与快速型相同。
var _ranged_enemy_chance: float = 0.0


func _ready() -> void:
	_rng.randomize()
	_timer = Timer.new()
	_timer.one_shot = false
	_timer.wait_time = spawn_interval
	_timer.timeout.connect(_on_spawn_timer_timeout)
	add_child(_timer)


## 注入目标玩家、敌人容器与有效生成范围（由 GameWorld 调用）。
func initialize(target: Node2D, enemy_container: EnemyContainer, play_area: Rect2) -> void:
	_target = target
	_enemy_container = enemy_container
	_play_area = play_area


## 注入外部随机数生成器（P2-D3 任务 A，测试专用缝隙）：
## 正式游戏路径不调用本方法——_ready 中 randomize() 的默认随机行为
## 完全不变；仅测试夹具注入固定种子 RNG，使生成几何跨进程可复现，
## 从而区分测试随机源与正式游戏随机源。注入后替换内部随机源。
func set_test_rng(rng: RandomNumberGenerator) -> void:
	_rng = rng


## 开始一个全新的刷怪周期（P2-D1.1 语义）：
## 丢弃任何暂停快照并按当前 spawn_interval 从头计时。
## 由 WaveManager 在每波开始时调用——新波不继承上一波的剩余冷却。
func start_spawning() -> void:
	_paused_cooldown = -1.0
	_timer.start()


## 行动暂停（P2-D1.1）：保存当前剩余冷却并停止计时器。
## 幂等：计时器已停止时不重复保存（重复暂停不覆盖先前的快照）；
## 本来就没在刷怪（波间/终止态）时不产生快照。
func pause_spawning() -> void:
	if _timer == null or _timer.is_stopped():
		return
	_paused_cooldown = _timer.time_left
	_timer.stop()


## 行动恢复（P2-D1.1）：从暂停保存的剩余冷却继续本周期。
## 不立即生成敌人、不重置为完整 spawn_interval；剩余时间到点后
## 照常生成一次，随后周期自动回到正式 spawn_interval
## （start(remaining) 会把 wait_time 临时改为剩余值，随后立即
## 恢复为正式间隔——本周期 time_left 不受影响，下一周期用它）。
## 无有效快照时不做任何事（避免把通用恢复误当成刷怪启动）。
func resume_spawning() -> void:
	if _timer == null or _paused_cooldown < 0.0:
		return
	var remaining := _paused_cooldown
	_paused_cooldown = -1.0
	_timer.start(remaining)
	_timer.wait_time = spawn_interval


## 暂停期间是否存有未消费的冷却快照（测试与 WaveManager 判断用）。
func has_saved_cooldown() -> bool:
	return _paused_cooldown >= 0.0


## 当前有效刷怪冷却剩余时间（秒）：
## 暂停中返回快照值；运行中返回计时器实时剩余；未运行返回 0。
func get_cooldown_time_left() -> float:
	if _paused_cooldown >= 0.0:
		return _paused_cooldown
	if _timer != null and not _timer.is_stopped():
		return _timer.time_left
	return 0.0


## 停止生成（已生成的敌人不受影响）。
## 注意：不清除暂停快照——本方法也被 pause_spawning 内部使用，
## 快照的清除职责在 start_spawning（新周期）、resume_spawning（消费）
## 与 discard_paused_spawn_snapshot（终止/完成路径显式丢弃）。
func stop_spawning() -> void:
	_timer.stop()


## 显式丢弃当前暂停快照（P2-D2 加固）：行动终止（STOPPED）或全部完成
## （COMPLETED）时调用，保证陈旧快照不会在任何后续分支复活冷却。
## 幂等：无快照时无效果。
func discard_paused_spawn_snapshot() -> void:
	_paused_cooldown = -1.0


## 生成器是否处于生成状态。
func is_spawning() -> bool:
	return _timer != null and not _timer.is_stopped()


## 运行时修改生成间隔并即时生效。
## 语义（P2-D1）：仅在 start_spawning() 时重置计时——波次切换
## （先 set_wave_parameters 再 start_spawning）后第一个敌人在
## 完整新间隔后生成，不会因切换波次额外多刷一次。
func set_spawn_interval(seconds: float) -> void:
	spawn_interval = maxf(seconds, 0.05)
	if _timer != null:
		_timer.wait_time = spawn_interval


## 波次参数入口（P2-D1，由 WaveManager 在每波开始时调用）：
## 一次性设置刷怪间隔、最大存活数与两种特殊敌人概率。
## fast_enemy_chance / ranged_enemy_chance 均为可选参数（P2-E1/E2 向后
## 兼容）：旧调用点与测试夹具不传时默认 0——行为与之前完全一致。
## max_alive 钳制在 1～GLOBAL_MAX_ALIVE（全局硬上限，单一权威定义在
## WaveData）；概率钳制在 0～1（WaveData.is_valid 已校验，此处双保险）。
func set_wave_parameters(spawn_interval: float, max_alive: int,
		fast_enemy_chance: float = 0.0,
		ranged_enemy_chance: float = 0.0) -> void:
	set_spawn_interval(spawn_interval)
	self.max_alive = clampi(max_alive, 1, WaveData.GLOBAL_MAX_ALIVE)
	_fast_enemy_chance = clampf(fast_enemy_chance, 0.0, 1.0)
	_ranged_enemy_chance = clampf(ranged_enemy_chance, 0.0, 1.0)


## 当前快速型生成概率（测试与 HUD 观测用）。
func get_fast_enemy_chance() -> float:
	return _fast_enemy_chance


## 当前远程型生成概率（测试与观测用，P2-E2）。
func get_ranged_enemy_chance() -> float:
	return _ranged_enemy_chance


## 生成开关（P2-D1 波次语义化包装，与 start/stop_spawning 等价）。
func set_spawning_enabled(enabled: bool) -> void:
	if enabled:
		start_spawning()
	else:
		stop_spawning()


## 手动尝试生成一个普通周期敌人（使用 export 配置的默认场景与数据）。
## 返回是否成功生成。失败（数量达上限/找不到合法点/配置缺失）不报错，仅返回 false。
func try_spawn_one() -> bool:
	return try_spawn_one_of(enemy_scene, enemy_data)


## 生成一个指定场景与数据的敌人（P2-D2 通用入口，波次精英生成使用）。
## 完整沿用既有生成规则：max_alive 名额、玩家安全半径、生成距离环、
## 八次位置采样、按双方实际碰撞尺寸的动态生成间距、EnemyContainer 计数、
## 死亡事件转发。失败安全返回 false，不产生半成品节点。
func try_spawn_one_of(scene: PackedScene, data: EnemyData) -> bool:
	if scene == null or data == null:
		push_error("EnemySpawner: 生成请求缺少敌人场景或数据配置。")
		return false
	if _enemy_container == null:
		push_error("EnemySpawner: 未通过 initialize() 注入 EnemyContainer。")
		return false
	if _enemy_container.get_enemy_count() >= max_alive:
		return false
	var enemy: Enemy = scene.instantiate()
	if enemy == null:
		push_error("EnemySpawner: 敌人场景实例化失败。")
		return false
	var candidate_radius := _get_enemy_body_radius(enemy)
	var position := _pick_spawn_position(candidate_radius)
	if position == Vector2.INF:
		enemy.free()
		return false
	enemy.initialize(data, _target)
	enemy.position = position
	enemy.died.connect(_on_enemy_died)
	_enemy_container.add_child(enemy)
	return true


## 转发生成敌人的死亡事件（存活计数注销由 Enemy.die() 内部完成，
## 本回调只负责向上转发，供结算层生成经验物品等）。
func _on_enemy_died(enemy: Enemy) -> void:
	enemy_died.emit(enemy)


## 计算一个合法生成点。
## 在玩家周围距离环上随机取点：候选点不在有效区域内（含边界收窄）、
## 在玩家安全半径内、或与现有敌人间距不足（动态间距，见
## _position_clear_of_enemies）时，拒绝该候选点并重新采样（不做边界 clamp）；
## 重试耗尽后返回 Vector2.INF 表示本次放弃（安全跳过，不影响计数）。
## candidate_radius：待生成敌人的本体碰撞半径（-1 = 未知，回退固定间距）。
func _pick_spawn_position(candidate_radius: float = -1.0) -> Vector2:
	if _target == null or not is_instance_valid(_target):
		return Vector2.INF
	var inner := _play_area.grow(-_EDGE_INSET)
	if inner.size.x <= 0.0 or inner.size.y <= 0.0:
		return Vector2.INF
	for _attempt: int in _MAX_POSITION_ATTEMPTS:
		var angle := _rng.randf_range(0.0, TAU)
		var distance := _rng.randf_range(spawn_min_distance, spawn_max_distance)
		var point := _target.global_position + Vector2.from_angle(angle) * distance
		if point.x < inner.position.x or point.x > inner.end.x \
				or point.y < inner.position.y or point.y > inner.end.y:
			continue
		if point.distance_to(_target.global_position) < safe_radius:
			continue
		if not _position_clear_of_enemies(point, candidate_radius):
			continue
		return point
	return Vector2.INF


## 候选生成点是否与所有现有敌人保持最小生成间距（防初始严重重叠）。
## P2-D2 动态间距：required = max(MIN_SPAWN_SEPARATION,
## 候选碰撞半径 + 现有敌人碰撞半径 + SPAWN_SEPARATION_MARGIN)——
## 双方半径可读时按实际碰撞尺寸计算（精英 6.5 与普通 5 → 13.5px），
## 任一方半径未知（-1）时回退原 12px 固定规则。
## 遍历敌人容器全部子节点：包含死亡动画中的敌人（其物理体仍在场，
## 同样不应与新敌人生成点重叠）；容器为空或未注入时恒通过。
func _position_clear_of_enemies(point: Vector2, candidate_radius: float = -1.0) -> bool:
	if _enemy_container == null:
		return true
	for child: Node in _enemy_container.get_children():
		var enemy := child as Enemy
		if enemy == null:
			continue
		var separation := MIN_SPAWN_SEPARATION
		if candidate_radius >= 0.0:
			var existing_radius := _get_enemy_body_radius(enemy)
			if existing_radius >= 0.0:
				separation = maxf(
					MIN_SPAWN_SEPARATION,
					candidate_radius + existing_radius + SPAWN_SEPARATION_MARGIN,
				)
		if point.distance_to(enemy.global_position) < separation:
			return false
	return true


## 读取敌人本体的碰撞半径（P2-D2 动态生成间距用）：
## CircleShape2D 取半径；矩形/胶囊按外接圆估算；缺形状节点或未知形状
## 返回 -1（调用方回退固定间距规则）。
func _get_enemy_body_radius(enemy: Enemy) -> float:
	var shape_node := enemy.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node == null or shape_node.shape == null:
		return -1.0
	var shape := shape_node.shape
	if shape is CircleShape2D:
		return (shape as CircleShape2D).radius
	if shape is RectangleShape2D:
		return (shape as RectangleShape2D).size.length() * 0.5
	if shape is CapsuleShape2D:
		var capsule := shape as CapsuleShape2D
		return maxf(capsule.radius, capsule.height * 0.5)
	return -1.0


## 生成计时回调。
func _on_spawn_timer_timeout() -> void:
	var scene := enemy_scene
	var data := enemy_data
	# 三路分段概率抽取（P2-E2）：每次普通周期刷怪最多消耗一次随机数。
	# 两种特殊概率均为 0 时完全不消耗 RNG——P2-E1 之前波次的随机流
	# 不变；仅远程概率为 0、快速概率大于 0 时（P2-E1 波次）消耗一次，
	# 分段判定 r < ranged(0) 恒假、r < ranged+fast 与原单段判定等价，
	# 抽取结果与 E1 语义完全一致。
	# 抽中后仍走 try_spawn_one_of 全套规则（名额/安全距离/采样/动态
	# 间距）：位置检查失败照常安全跳过，不绕过、不重抽、不重复生成。
	var ranged_ready := _ranged_enemy_chance > 0.0 \
		and ranged_enemy_scene != null and ranged_enemy_data != null
	var fast_ready := _fast_enemy_chance > 0.0 \
		and fast_enemy_scene != null and fast_enemy_data != null
	if ranged_ready or fast_ready:
		var roll := _rng.randf()
		if ranged_ready and roll < _ranged_enemy_chance:
			scene = ranged_enemy_scene
			data = ranged_enemy_data
		elif fast_ready and roll < _ranged_enemy_chance + _fast_enemy_chance:
			scene = fast_enemy_scene
			data = fast_enemy_data
	try_spawn_one_of(scene, data)
