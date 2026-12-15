class_name SupportOperator
extends CharacterBody2D
## 临时支援干员（P2-D5 起为正式战斗目标）。
##
## 战斗行为（数值全部来自 DeployableOperatorData，本脚本不硬编码配置）：
## - 固定在部署位置，不跟随芬移动，不主动移动（CharacterBody2D 不调用
##   move_and_slide——敌人 mask 含本层 16，经敌人自身的 move_and_slide
##   解算实现阻挡；本体 mask=0 不检测任何对象，不阻挡玩家）；
## - 自动攻击攻击范围内最近的有效敌人（中心点距离语义，与项目
##   索敌语义一致）；每次攻击只命中一个目标；敌人死亡 / 离开范围后
##   在下次攻击时刻自然重新选择（攻击瞬间即时结算，无飞行物）；
## - 伤害经 Enemy.take_damage 结算（复用现有敌人伤害接口），
##   普通源石虫与重甲源石虫均可受击、可被击杀；
## - 攻击表现：部署位置到目标方向的一段短光线（方向性攻击闪光），
##   与真实命中时刻一致，随命中立即结算、0.12 秒淡出。
## 生命与受伤（P2-D5）：
## - current_hp 运行时持有（静态资源只存 max_hp，项目纪律）；
## - 受伤经统一防御公式 final = max(1.0, raw * 100 / (100 + defense))；
## - HP 不低于 0；归零只触发一次死亡（幂等）；
## - 0.7 秒全局受击无敌窗（与玩家独立、与每个敌人的 0.8 秒接触
##   尝试间隔正交——多敌共享本无敌窗，无法绕过）；
## - 死亡立即停止攻击、关闭碰撞层（尸体不阻挡活敌）、退出
##   combat_targets 组（不再被索敌）、发出一次 died 信号；
##   死亡表现为短暂变暗淡出后移除节点。
## 时间与暂停（与 FangSkillController 同一语义族）：
## - 冷却按物理帧推进；先递减后检查 + COOLDOWN_EPSILON（项目浮点
##   残差教训：1/60 累计停在 1.4999… 会漏触发）；
## - set_action_active(false)：升级暂停——停止索敌与攻击、冷却与
##   无敌窗计时冻结，恢复后从剩余值继续，不补发暂停期间积累的行为；
## - 波间 INTERMISSION 行动保持激活：攻击与冷却照常推进；
## - stop_attacking()：玩家死亡 / 行动完成的永久终止态（单向门），
##   此后 set_action_active(true) 也不能恢复攻击。
## 部署后首攻立即结算（若范围内已有目标），此后按 attack_interval 周期。

## 单位被击败时发出（每次实例只发出一次；DeploymentController 据此
## 清除引用并进入再部署冷却）。
signal died(unit: SupportOperator)

## 生命值变化时发出（变化后的当前值与上限；受伤/初始化各发一次）。
signal health_changed(current_hp: float, max_hp: float)

## 每次攻击命中一个敌人时发出（供测试与未来结算层使用）。
signal attack_performed(target: Enemy)

## 冷却判定浮点余量（秒）：消除 1/60 帧累计的双精度残差。
const COOLDOWN_EPSILON: float = 0.0001
## 攻击闪光淡出时长（秒）。
const FX_FADE_DURATION: float = 0.12
## 受击无敌窗时长（秒）：与玩家全局无敌同值；多敌共享本窗。
const INVINCIBLE_DURATION: float = 0.7
## 死亡淡出时长（秒）。
const DEATH_FADE_DURATION: float = 0.2

## 单位静态配置（setup 注入）。
var _data: DeployableOperatorData
## 运行时生命（上限来自 _data.max_hp；静态资源不写入）。
var _current_hp: float = 0.0
## 受击无敌剩余（秒）；>0 期间 take_damage 被拦截。
var _invincible_time_left: float = 0.0
## 冷却剩余（秒）；部署时刻为 0——范围内已有目标则立即首发。
var _cooldown_left: float = 0.0
## 行动开关：false 时冻结索敌、攻击与冷却计时。
var _action_active: bool = false
## 永久终止标志：死亡 / 行动完成后置位，单向门。
var _terminated: bool = false

@onready var _visual: Sprite2D = $Visual
@onready var _attack_fx: Line2D = $AttackFx


func _enter_tree() -> void:
	# 统一战斗目标组（P2-D5）：敌人目标选择遍历该组。
	# 必须在 _enter_tree（与敌人 enemies 组同款时序约束）。
	add_to_group("combat_targets")


func _ready() -> void:
	if _visual != null:
		# 视觉变体（P2-D6）：&"ranged" = 远程支援干员（紫红术师色系），
		# 其余 = 前线支援干员原型（青蓝制服）。
		match _data.visual_variant if _data != null else &"":
			&"ranged":
				_visual.texture = PixelArtGenerator.make_ranged_operator_texture()
			_:
				_visual.texture = PixelArtGenerator.make_support_operator_texture()
	if _attack_fx != null:
		_attack_fx.visible = false
		_attack_fx.default_color = Color(0.45, 0.85, 0.95, 0.85)


## 注入单位静态配置并初始化运行时生命（由 DeploymentController 部署时调用）。
## 碰撞层按数据驱动（P2-D6）：blocks_enemies=true → 层 16（敌人本体
## mask 21 包含 16，产生物理阻挡）；false → 层 32（敌人 mask 不含 32，
## 不阻挡敌人本体；ContactArea mask 50 含 32，仍可被接触伤害）。
## setup 在 add_child 之前调用，层设置无物理时序风险。
func setup(data: DeployableOperatorData) -> void:
	_data = data
	if _data != null:
		_current_hp = _data.max_hp
		collision_layer = 16 if _data.blocks_enemies else 32
		health_changed.emit(_current_hp, _data.max_hp)


## 行动开关（由 DeploymentController 经 GameWorld 统一下发，组件不自判）。
func set_action_active(active: bool) -> void:
	_action_active = active


## 永久终止攻击（玩家死亡 / 行动完成 / 被击败）。幂等单向门。
func stop_attacking() -> void:
	_terminated = true


## 是否已永久终止（测试用）。
func is_terminated() -> bool:
	return _terminated


## 当前冷却剩余（秒，测试用）。
func get_cooldown_left() -> float:
	return _cooldown_left


## 静态配置访问器（测试用）。
func get_unit_data() -> DeployableOperatorData:
	return _data


func _physics_process(delta: float) -> void:
	# 无敌窗推进：行动激活才计时（升级暂停冻结，恢复后继续剩余值）；
	# 死亡后无敌窗无意义（take_damage 已被死亡拦截）。
	if not _terminated and _action_active and _invincible_time_left > 0.0:
		_invincible_time_left = maxf(_invincible_time_left - delta, 0.0)
	if _terminated or not _action_active or _data == null or delta <= 0.0:
		return
	_cooldown_left -= delta
	if _cooldown_left <= COOLDOWN_EPSILON:
		_try_attack()
		_cooldown_left = _data.attack_interval


## 尝试一次攻击：在攻击范围内选择最近的有效敌人，命中即结算。
## 无有效目标时不攻击（冷却已重置，下一周期再尝试）。
func _try_attack() -> void:
	var target := _find_nearest_target()
	if target == null:
		return
	target.take_damage(_data.attack_damage)
	_play_attack_fx(target.global_position)
	attack_performed.emit(target)


## 攻击范围内最近的有效敌人（存活、未退出树）。
## 索敌按敌中心点距离 <= attack_range 判定（项目双层范围语义）；
## 目标来自 enemies 组（存活权威由 Enemy.die 即时注销保证——
## 死亡动画中的敌人已出组，不会被选中、不会重复结算）。
func _find_nearest_target() -> Enemy:
	var nearest: Enemy = null
	var nearest_distance := INF
	for node: Node in get_tree().get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy == null or enemy.is_dead():
			continue
		var distance := enemy.global_position.distance_to(global_position)
		if distance <= _data.attack_range and distance < nearest_distance:
			nearest = enemy
			nearest_distance = distance
	return nearest


## 受到伤害（敌人接触伤害统一入口；签名与玩家 take_damage 相容）。
## 死亡 / 无敌 / 非正值拦截；经统一防御公式结算；HP 不低于 0；
## 归零触发一次 die()（幂等）；受击后启动 0.7 秒全局无敌窗。
func take_damage(raw_amount: float) -> void:
	if _terminated or _data == null or raw_amount <= 0.0:
		return
	if _invincible_time_left > 0.0:
		return
	var defense: float = _data.defense
	var final_damage := maxf(1.0, raw_amount * 100.0 / (100.0 + defense))
	_current_hp = maxf(_current_hp - final_damage, 0.0)
	health_changed.emit(_current_hp, _data.max_hp)
	_invincible_time_left = INVINCIBLE_DURATION
	_play_hit_flash()
	if _current_hp <= 0.0:
		die()


## 被击败。幂等：重复调用不会重复执行死亡逻辑或重复发出信号。
## 死亡瞬间：
## 1. 永久终止攻击（stop_attacking 单向门）；
## 2. 关闭本体碰撞层（尸体立即退出物理阻挡，不挡活敌）；
## 3. 退出 combat_targets 组（不再被敌人索敌）；
## 4. 发出一次 died 信号（DeploymentController 清引用并进入冷却）；
## 5. 播放短暂变暗淡出后移除节点（无血腥表现）。
func die() -> void:
	if _terminated:
		return
	_terminated = true
	set_deferred("collision_layer", 0)
	remove_from_group("combat_targets")
	died.emit(self)
	_play_death_fade()


## 当前生命值（测试与 HUD 用）。
func get_current_hp() -> float:
	return _current_hp


## 生命上限（来自静态配置；测试与 HUD 用）。
func get_max_hp() -> float:
	return _data.max_hp if _data != null else 0.0


## 是否已被击败（与玩家 / 敌人 is_dead 同名相容接口；
## 敌人目标选择经统一存活检查调用）。
func is_dead() -> bool:
	return _terminated


## 攻击表现：从单位指向目标方向的一段短光线（长度=到目标的实际距离，
## 不超过攻击范围），与命中同时刻出现并快速淡出。
func _play_attack_fx(target_position: Vector2) -> void:
	if _attack_fx == null:
		return
	var offset := target_position - global_position
	var length := minf(offset.length(), _data.attack_range)
	var direction := offset.normalized() if offset.length_squared() > 0.01 \
		else Vector2.RIGHT
	_attack_fx.points = PackedVector2Array([
		direction * 10.0,
		direction * maxf(length - 2.0, 10.0),
	])
	_attack_fx.modulate.a = 1.0
	_attack_fx.visible = true
	var tween := create_tween()
	tween.tween_property(_attack_fx, "modulate:a", 0.0, FX_FADE_DURATION)
	tween.tween_callback(func() -> void: _attack_fx.visible = false)


## 受击反馈：短暂过曝闪白后复原（与敌人 / 玩家同族反馈）。
func _play_hit_flash() -> void:
	if _visual == null:
		return
	_visual.modulate = Color(3.0, 3.0, 3.0)
	var tween := create_tween()
	tween.tween_property(_visual, "modulate", Color.WHITE, 0.1)


## 死亡表现：短暂变暗并淡出，动画结束后移除节点（碰撞已在 die()
## 瞬间经 set_deferred 关闭，淡出期间不阻挡任何对象）。
func _play_death_fade() -> void:
	if _visual == null:
		queue_free()
		return
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(_visual, "modulate", Color(0.3, 0.3, 0.3, 0.0),
		DEATH_FADE_DURATION)
	tween.chain().tween_callback(queue_free)
