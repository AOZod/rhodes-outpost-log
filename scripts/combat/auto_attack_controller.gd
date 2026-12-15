class_name AutoAttackController
extends Node2D
## 近战长枪突刺自动攻击组件（P2-C2.1 方向性多目标版）。
##
## 芬的定位是近战长枪先锋：只攻击近距离敌人（范围来自运行时属性，
## 初始 44px），攻击表现为一次短暂的长枪突刺。突刺到位瞬间按
## 方向性前方扇形区域结算命中：
## - 攻击区域：以宿主为顶点、沿突刺方向前方展开的扇形，总角度来自
##   运行时属性 sector_angle（P3-A 数据化，干员数据默认 60°，两侧各半），
##   半径 = 运行时攻击距离；
## - 区域内全部有效敌人各受一次完整攻击伤害（数量无上限、
##   无递减），判定考虑敌人碰撞体大小（SectorHitTest 圆-扇形相交）；
## - 最近有效敌人只在突刺发起时决定突刺方向，不锁定单一目标；
##   锁定目标中途死亡或离开区域，方向上仍在区域内的其他敌人照常命中；
## - 区域内无有效敌人则本次挥空、不产生任何伤害。
## 命中瞬间以浅色扇形闪光反馈攻击方向与范围（命中才显示）。
## 无远程投射物。数值全部读取宿主的 OperatorRuntimeStats（升级强化
## 即时生效），本组件不缓存任何数值副本。
## 索敌：通过 enemies 组查找攻击范围内最近的存活敌人；仅在冷却结束
## 或当前目标失效时扫描。冷却从突刺起始持续递减（含突刺期间），
## 两次攻击起始间隔恰为 attack_interval。
## 行动开关：set_enabled(false) 冻结冷却与索敌并取消进行中的突刺
## （升级界面/行动结束/宿主死亡时由宿主行动开关联动）。
## 攻击模式（P3-A）：本组件只实现扇形突刺（OperatorData.ATTACK_MODE_SECTOR_THRUST）；
## 干员数据指定其他模式时 setup 判定为不支持——自动攻击保持禁用并告警，
## P3-B 新攻击模式在此扩展分发或由新控制器承担。

## 突刺开始时发出（锁定方向所用的最近敌人；仅决定攻击方向，
## 命中结算按扇形区域收集全部有效敌人，可能命中多个）。
signal attack_started(target: Enemy)

## 突刺三阶段：伸出（到位瞬间结算命中）→ 保持 → 收回。
enum ThrustPhase {
	NONE, ## 空闲。
	EXTEND, ## 伸出中。
	HOLD, ## 保持（突刺到位的停顿帧）。
	RETRACT, ## 收回中。
}

## 伸出阶段时长（秒）：约 5 物理帧 @60fps，命中发生在阶段末尾。
const THRUST_EXTEND_TIME: float = 0.08
## 保持阶段时长（秒）。
const THRUST_HOLD_TIME: float = 0.05
## 收回阶段时长（秒）。
const THRUST_RETRACT_TIME: float = 0.08
## 突刺阶段时长与枪尖偏移为攻击手感常量（P2-C2.1），不进入干员资源；
## 扇形角度自 P3-A 起由干员数据配置（运行时属性 sector_angle）。
## 敌人碰撞形状缺失时的保守判定半径（px）。
const DEFAULT_ENEMY_HIT_RADIUS: float = 6.0
## 命中扇形闪光淡出时长（秒）。仅命中时显示，轻量反馈攻击方向与范围。
const SECTOR_FLASH_DURATION: float = 0.12
## 命中扇形闪光的弧段近似段数（段数越多越接近圆弧，6 段足够像素风）。
const SECTOR_FLASH_STEPS: int = 6
## 突刺起手时枪尖相对宿主的距离（px）。
const SPEAR_REST_OFFSET: float = 4.0
## 突刺到位时枪尖相对宿主的距离（px）。
const SPEAR_EXTENDED_OFFSET: float = 14.0

## 宿主角色（死亡状态检查、运行时属性与坐标基准）。
var _player: OperatorPlayer
## 行动开关：false 时冻结攻击并取消进行中的突刺。
var _enabled: bool = true
## 攻击模式支持标志（P3-A）：干员数据的 attack_mode 为本组件实现的
## 扇形突刺时为 true；否则自动攻击保持禁用（setup 时判定并告警）。
var _mode_supported: bool = false
var _cooldown_left: float = 0.0
## 索敌缓存目标（冷却结束或失效时重新扫描）。
var _current_target: Enemy

# 突刺状态机（物理帧驱动，确定性好、暂停即冻结）。
var _thrust_phase: ThrustPhase = ThrustPhase.NONE
var _thrust_time_left: float = 0.0
## 突刺发起时锁定的最近敌人（仅用于 attack_started 信号观测；
## 命中结算不依赖它——按扇形区域收集全部有效敌人）。
var _thrust_target: Enemy
## 突刺方向（发起时锁定，突刺中途不转向；扇形命中判定以它为轴）。
var _thrust_dir: Vector2 = Vector2.RIGHT

@onready var _aim: Node2D = $Aim
@onready var _spear: Sprite2D = $Aim/SpearFx


func _ready() -> void:
	_spear.texture = PixelArtGenerator.make_spear_texture()
	_spear.visible = false


## 注入宿主引用。可随宿主数据应用被安全地重复调用。
## 攻击数值不再在此缓存：每次使用时读取宿主运行时属性（升级即时生效）。
## 攻击模式分发（P3-A）：宿主运行时属性的 attack_mode 不是本组件实现的
## 扇形突刺时判定为不支持并告警——自动攻击保持禁用。
func setup(player: OperatorPlayer) -> void:
	_player = player
	_cooldown_left = 0.0
	_current_target = null
	_reset_thrust()
	_mode_supported = false
	var stats := _player.get_runtime_stats()
	if stats != null:
		_mode_supported = stats.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST
	if not _mode_supported:
		push_warning("AutoAttackController: 干员攻击模式不受本组件支持，自动攻击保持禁用。")


## 攻击模式是否受本组件支持（测试与调试用；false 时组件不发起任何攻击）。
func is_mode_supported() -> bool:
	return _mode_supported


## 行动开关：false 时取消突刺并冻结冷却与索敌。
func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	if not enabled:
		_reset_thrust()


## 行动开关状态（测试与调试用）。
func is_enabled() -> bool:
	return _enabled


## 突刺是否进行中（测试与调试用）。
func is_thrust_active() -> bool:
	return _thrust_phase != ThrustPhase.NONE


func _physics_process(delta: float) -> void:
	if _player == null or not _enabled or not _mode_supported:
		return
	if _player.is_dead():
		_reset_thrust()
		return
	var stats := _player.get_runtime_stats()
	if stats == null or stats.attack_damage <= 0.0:
		return
	_update_thrust(delta)
	# 冷却从突刺起始持续递减（含突刺进行期间）：两次攻击起始间隔
	# 恰好等于 attack_interval，突刺动画不额外拉长攻击周期。
	# 先递减后检查 + 微小阈值：消除浮点残差（如 0.5 - 30×(1/60) ≈ +5.5e-17）
	# 造成的周期拖长，且冷却初值 0 时首帧即可发起攻击。
	_cooldown_left -= delta
	if _cooldown_left > 0.00001:
		return
	if _thrust_phase != ThrustPhase.NONE:
		return
	# 目标失效（死亡/移出范围/被释放）时重新索敌。
	if not _target_valid():
		_current_target = _acquire_target()
		if _current_target == null:
			return
	_start_thrust()


## 当前索敌目标是否仍可攻击（存活且在攻击范围内）。
func _target_valid() -> bool:
	if _current_target == null or not is_instance_valid(_current_target):
		return false
	if _current_target.is_dead():
		return false
	var stats := _player.get_runtime_stats()
	return global_position.distance_to(_current_target.global_position) \
			<= stats.attack_range


## 在 enemies 组中查找攻击范围内最近的存活敌人。无合适目标返回 null。
func _acquire_target() -> Enemy:
	var best: Enemy = null
	var best_distance: float = INF
	var stats := _player.get_runtime_stats()
	for node: Node in get_tree().get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy == null or enemy.is_dead():
			continue
		var distance := global_position.distance_to(enemy.global_position)
		if distance <= stats.attack_range and distance < best_distance:
			best_distance = distance
			best = enemy
	return best


## 发起一次突刺：锁定目标方向、伸出长枪、重置冷却（从起始计时）。
func _start_thrust() -> void:
	_thrust_target = _current_target
	_thrust_dir = (_thrust_target.global_position - global_position).normalized()
	_aim.rotation = _thrust_dir.angle()
	_thrust_phase = ThrustPhase.EXTEND
	_thrust_time_left = THRUST_EXTEND_TIME
	_spear.visible = true
	_spear.modulate = Color.WHITE
	_spear.position = Vector2(SPEAR_REST_OFFSET, 0.0)
	_cooldown_left = _player.get_runtime_stats().attack_interval
	attack_started.emit(_thrust_target)


## 突刺状态机推进（物理帧驱动；被暂停/死亡打断时由 _reset_thrust 归零）。
func _update_thrust(delta: float) -> void:
	match _thrust_phase:
		ThrustPhase.EXTEND:
			_thrust_time_left -= delta
			var progress := 1.0 - maxf(_thrust_time_left, 0.0) / THRUST_EXTEND_TIME
			_spear.position = Vector2(
				lerpf(SPEAR_REST_OFFSET, SPEAR_EXTENDED_OFFSET, progress), 0.0
			)
			if _thrust_time_left <= 0.0:
				_strike()
				_thrust_phase = ThrustPhase.HOLD
				_thrust_time_left = THRUST_HOLD_TIME
		ThrustPhase.HOLD:
			_thrust_time_left -= delta
			if _thrust_time_left <= 0.0:
				_thrust_phase = ThrustPhase.RETRACT
				_thrust_time_left = THRUST_RETRACT_TIME
		ThrustPhase.RETRACT:
			_thrust_time_left -= delta
			var progress := 1.0 - maxf(_thrust_time_left, 0.0) / THRUST_RETRACT_TIME
			_spear.position = Vector2(
				lerpf(SPEAR_EXTENDED_OFFSET, SPEAR_REST_OFFSET, progress), 0.0
			)
			if _thrust_time_left <= 0.0:
				_reset_thrust()
		_:
			pass


## 命中判定：与突刺动作时机对应——仅在突刺到位瞬间结算，并重新校验
## 行动开关与宿主存活。结算按突刺锁定方向的前方扇形区域（角度 = 运行时
## 属性 sector_angle，半径 = 运行时攻击距离）收集全部有效敌人，各受一次完整攻击伤害：
## - 判定考虑敌人碰撞体大小（SectorHitTest 圆-扇形相交，无固定容差）；
## - 锁定目标只决定方向：其死亡/离开不影响区域内其他敌人被命中；
## - 每个敌人在同一次突刺内恰好受伤一次（收集阶段天然去重）；
## - 区域内无有效敌人则挥空，不产生任何伤害。
func _strike() -> void:
	if not _enabled or not _mode_supported or _player == null or _player.is_dead():
		return
	var stats := _player.get_runtime_stats()
	if stats == null:
		return
	var hits := _collect_sector_hits(stats)
	if hits.is_empty():
		return
	var damage := stats.attack_damage
	for enemy: Enemy in hits:
		enemy.take_damage(damage)
	_spawn_sector_flash(stats.attack_range, stats.sector_angle)


## 收集突刺锁定方向扇形区域内的全部有效敌人（存活、碰撞体与区域相交）。
## 遍历 enemies 组，顺序即组内注册顺序；收集阶段每个敌人至多出现一次，
## 保证同一次突刺内每个目标只结算一次伤害。
func _collect_sector_hits(stats: OperatorRuntimeStats) -> Array[Enemy]:
	var hits: Array[Enemy] = []
	if _thrust_dir == Vector2.ZERO or _thrust_dir.length_squared() < 0.0001:
		return hits
	for node: Node in get_tree().get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy == null or enemy.is_dead():
			continue
		var hit_radius := _get_enemy_collision_radius(enemy)
		if SectorHitTest.circle_overlaps_sector(
				global_position, _thrust_dir, stats.sector_angle,
				stats.attack_range, enemy.global_position, hit_radius):
			hits.append(enemy)
	return hits


## 读取敌人本体碰撞形状的等效半径（命中判定考虑碰撞体大小）。
## 圆形直接取半径；矩形/胶囊取外接圆半径；缺失时用保守默认值。
func _get_enemy_collision_radius(enemy: Enemy) -> float:
	var shape_node := enemy.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node == null or shape_node.shape == null:
		return DEFAULT_ENEMY_HIT_RADIUS
	var shape := shape_node.shape
	if shape is CircleShape2D:
		return (shape as CircleShape2D).radius
	if shape is RectangleShape2D:
		return (shape as RectangleShape2D).size.length() * 0.5
	if shape is CapsuleShape2D:
		var capsule := shape as CapsuleShape2D
		return maxf(capsule.radius, capsule.height * 0.5)
	return DEFAULT_ENEMY_HIT_RADIUS


## 命中反馈：在瞄准方向绘制一次扇形闪光（浅色、快速淡出），
## 让玩家直观看到本次攻击的方向与范围；挥空不显示。
## 多边形顶点为扇形近似（直线段代替弧，保持像素风格），挂在 Aim 下
## 随突刺方向旋转，半径 = 本次判定的实际攻击距离，角度 = 运行时属性 sector_angle。
func _spawn_sector_flash(radius: float, total_angle: float) -> void:
	if radius <= 0.0:
		return
	var points := PackedVector2Array([Vector2.ZERO])
	var half_angle := total_angle * 0.5
	for i: int in range(SECTOR_FLASH_STEPS + 1):
		var t := float(i) / float(SECTOR_FLASH_STEPS)
		var angle := lerpf(-half_angle, half_angle, t)
		points.append(Vector2.from_angle(angle) * radius)
	var flash := Polygon2D.new()
	flash.polygon = points
	flash.color = Color(0.8, 0.92, 1.0, 0.28)
	flash.z_index = -1
	_aim.add_child(flash)
	var tween := flash.create_tween()
	tween.tween_property(flash, "color:a", 0.0, SECTOR_FLASH_DURATION)
	tween.tween_callback(flash.queue_free)


## 复位突刺状态并收起长枪（阶段结束/暂停/死亡/重装数据时调用）。
func _reset_thrust() -> void:
	_thrust_phase = ThrustPhase.NONE
	_thrust_time_left = 0.0
	_thrust_target = null
	_spear.visible = false
