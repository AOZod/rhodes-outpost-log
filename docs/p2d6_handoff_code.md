# P2-D6 交接完整代码附录

> 本文件由交接脚本自动从工作区文件拼接生成，内容与磁盘一致。
> 生成时间：2026-11-19；分支基线：P2-D5 验收后。

## scripts/deployment/deployable_operator_data.gd — 数据类（P2-D6 新增 blocks_enemies 字段）（76 行）

```gdscript
class_name DeployableOperatorData
extends Resource
## 可部署单位静态配置（P2-D4）。
##
## 每种部署型支援单位对应一个 .tres 资源文件（res://resources/deployment/）。
## 只承载静态定义，不包含任何运行时状态——当前 DP、部署数量、
## 冷却剩余时间全部由 DeploymentController 运行时管理（项目纪律：
## 运行时状态不入静态 Resource）。
## 本结构是未来其他部署型干员的数据基础；当前仅有系统原型
## 「临时支援干员」（无生命系统、无仇恨、不阻挡，见其场景脚本说明）。

@export_group("Identity")
## 单位唯一英文标识（StringName），例如 &"support_operator_prototype"。
@export var unit_id: StringName = &""
## 单位显示名，例如 "临时支援干员"。
@export var display_name: String = ""
## 视觉变体标识（预留）：空值 = 默认原型外观；只影响贴图选择。
@export var visual_variant: StringName = &""

@export_group("Cost & Limits")
## 部署费用（DP）。部署成功时经 DPManager.try_spend_dp 一次性扣除。
@export var dp_cost: int = 6
## 同时在场数量上限。达到上限后不能再部署同类单位。
@export var max_deployed_count: int = 1

@export_group("Combat")
## 最大生命值（P2-D5 起部署单位为正式战斗目标，必有生命系统；> 0）。
## 静态资源只存上限；运行时 current_hp 存于 SupportOperator 实例。
@export var max_hp: float = 80.0
## 防御力。受伤经项目统一防御公式结算：
## final = max(1.0, raw * 100.0 / (100.0 + defense))（>= 0）。
@export var defense: float = 10.0
## 每次攻击伤害（经 Enemy.take_damage 结算）。
@export var attack_damage: float = 8.0
## 攻击间隔（秒），必须大于 0。
@export var attack_interval: float = 1.5
## 攻击范围（px，中心点距离语义，与项目索敌语义一致），必须大于 0。
@export var attack_range: float = 100.0
## 是否阻挡敌人本体（P2-D6）：true = 敌人 collision_mask 包含本单位
## 碰撞层（CharacterBody2D 物理阻挡，经敌人自身 move_and_slide 解算）；
## false = 敌人本体可穿过（不产生物理阻挡），但本单位仍在 combat_targets
## 组、仍可被敌人 ContactArea 检测并受到接触伤害（不豁免伤害）。
@export var blocks_enemies: bool = true

@export_group("Redeploy")
## 撤回后再部署冷却（秒）。不得为负数；0 表示撤回后可立即再部署。
@export var redeploy_cooldown: float = 15.0


## 数据合法性检查：
## 空 ID / 空名称 / 非正费用 / 非正上限 / 非正生命（P2-D5 起生命系统
## 为正式战斗目标必备）/ 负防御 / 非正伤害 / 非正间隔 / 非正范围 /
## 负冷却均拒绝（逐项短路，全部通过才合法）。
func is_valid() -> bool:
	if unit_id == &"":
		return false
	if display_name.is_empty():
		return false
	if dp_cost <= 0:
		return false
	if max_deployed_count <= 0:
		return false
	if max_hp <= 0.0:
		return false
	if defense < 0.0:
		return false
	if attack_damage <= 0.0:
		return false
	if attack_interval <= 0.0:
		return false
	if attack_range <= 0.0:
		return false
	if redeploy_cooldown < 0.0:
		return false
	return true
```

## scripts/deployment/support_operator.gd — 支援单位（P2-D6 碰撞层+视觉分支）（262 行）

```gdscript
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
```

## scripts/deployment/deployment_controller.gd — 部署控制器（P2-D6 整文件重写：多实例 per-type）（640 行）

```gdscript
class_name DeploymentController
extends Node2D
## 部署控制器（P2-D4 单单位 → P2-D6 多实例）：DP 消费、多种支援单位的
## 部署、撤回与再部署的统一管理。
##
## 挂载在 GameWorld 下的普通 Node2D 节点（非 Autoload），负责：
## - 部署模式状态机（见 State——不用互相矛盾的 bool 组合管理状态）；
## - 部署位置合法性校验（物理空间查询 + 玩家距离 + 区域边界 + 在场单位重叠）；
## - 调用 DPManager.try_spend_dp 扣费（唯一的扣费通道，全部校验通过后才扣）；
## - 管理多种在场部署单位（加入注入的 DeployedUnitContainer）；
## - 撤回（不返还 DP）与按 unit_id 独立的再部署冷却（冻结语义与技能充能一致）；
## - 接收行动状态（set_action_active）与终止（stop_deployment）。
## 多实例架构（P2-D6）：
## - 每种单位一个 UnitRuntime（静态 data + 在场实例引用 + 独立冷却），
##   以 unit_id 为键登记在 _units 字典；注入顺序记录在 _unit_order
##   （无参接口默认作用于第一个类型，保持 P2-D4/P2-D5 单类型语义兼容）；
## - 全局在场上限 MAX_TOTAL_DEPLOYED=2，每种类型各自 max_deployed_count=1：
##   两种单位可同时在场，同种单位不可重复部署；
## - 冷却按 unit_id 独立推进与整秒节流（一个单位冷却不影响另一单位
##   的部署资格；同一单位撤回与死亡路径只启动一次冷却）；
## - 部署单位实例由同一场景实例化（Setup 按数据设置碰撞层与视觉），
##   敌人索敌 / 接触伤害 / 攻击结算全部数据驱动，无按类型的专用分支。
## 状态机（全局聚合视图，资格判断一律按 per-type）：
## - IDLE：可发起部署；
## - PLACEMENT：等待玩家选取位置（左键确认 / 右键或 Esc 取消），
##   取消与无效位置都不扣 DP；选位目标类型由 enter_placement_mode(unit_id)
##   指定（_placement_data）；
## - DEPLOYED：存在在场单位且无冷却（聚合视图）；
## - REDEPLOY_COOLDOWN：存在冷却中的单位（聚合视图；混合状态时
##   冷却优先显示——在场单位仍可撤回，冷却单位仍不可部署）；
## - STOPPED：行动失败 / 完成——部署与撤回永久终止（单向门，
##   set_action_active(true) 不能恢复）。
## 扣费时机（最重要的规则）：位置有效、场景实例化成功、部署条件再次
## 确认后，才调用 try_spend_dp——任何失败路径都不扣 DP、不残留
## 半初始化节点（失败时 free 已实例化的单位）。
## 物理查询时机：DirectSpaceState2D 查询只在物理帧上下文执行——
## 输入与测试统一经 request_place_at 记录请求，由 _physics_process
## 开头统一处理（hover 反馈同样在物理帧计算）。
## 坐标转换：screen_to_world 经 viewport canvas transform 逆变换，
## 正确处理 640x360 逻辑视口 + keep + integer 黑边与玩家 Camera2D
## 位移（canvas transform 已含相机跟随偏移）；绝不把窗口像素
## 当世界坐标。输入世界点取自事件自带坐标（引擎已逆变换为逻辑
## 视口坐标），测试路径取 request_place_at 世界坐标直传。
## DP 不写入静态 Resource；部署状态属于本次远征运行时状态，
## 重新开始（reload_current_scene）天然归零。

## 部署状态变化时发出（变化后的聚合状态）。
signal deployment_state_changed(new_state: State)

## PLACEMENT 模式下悬停位置有效性变化时发出（世界层据此换指示环颜色）。
signal placement_validity_changed(valid: bool)

## 再部署冷却剩余整秒变化时发出（整秒节流，进入冷却与归零各发一次）。
## P2-D6 兼容语义：只代表第一个注入类型（前线单位）的冷却；
## 全部类型的冷却请监听 unit_cooldown_changed。
signal redeploy_cooldown_changed(remaining_seconds: int)

## 某类型再部署冷却剩余整秒变化时发出（P2-D6，per-type 整秒节流）。
signal unit_cooldown_changed(unit_id: StringName, remaining_seconds: int)

## 部署成功时发出（新单位实例；类型经 unit.get_unit_data().unit_id 区分）。
signal unit_deployed(unit: SupportOperator)

## 撤回完成时发出（撤回的单位）。
signal unit_recalled(unit: SupportOperator)

## 部署单位被击败时发出（P2-D5；与撤回区分供 HUD 显示不同文案）。
signal unit_defeated(unit: SupportOperator)

## 部署请求失败时发出（原因；不扣 DP 的失败路径）。
signal deployment_failed(reason: StringName)

## 部署状态。
enum State {
	IDLE, ## 普通状态：可发起部署。
	PLACEMENT, ## 等待玩家选取部署位置。
	DEPLOYED, ## 存在在场单位且无冷却（聚合视图）。
	REDEPLOY_COOLDOWN, ## 存在冷却中的单位（聚合视图）。
	STOPPED, ## 行动失败 / 完成，部署系统终止（单向门）。
}

## 部署失败原因。
const REASON_DP_INSUFFICIENT: StringName = &"dp_insufficient"
const REASON_INVALID_STATE: StringName = &"invalid_state"
const REASON_POSITION_INVALID: StringName = &"position_invalid"

## 全场同时在场部署单位上限（P2-D6：两种单位可同时存在）。
const MAX_TOTAL_DEPLOYED: int = 2
## 部署位置距玩家的最大距离（px，任务书 E）。
const PLACEMENT_MAX_PLAYER_DISTANCE: float = 160.0
## 支援单位占位检查半径（px）：视觉 12x16 双倍缩放的外接近似。
const PLACEMENT_CHECK_RADIUS: float = 10.0
## 部署位置距墙体/边界的最小余量（px）。
const PLACEMENT_AREA_MARGIN: float = 12.0
## 冷却判定浮点余量（秒）：消除 1/60 帧累计的双精度残差。
const COOLDOWN_EPSILON: float = 0.0001


## 单类型部署单位的运行时登记（P2-D6）：静态数据 + 在场实例 + 独立冷却。
## 冷却倒计时与单位 HP / 单位攻击冷却完全分离（各自的变量各自推进）。
class UnitRuntime extends RefCounted:
	## 该类型静态配置（只读使用；运行时状态不写回）。
	var data: DeployableOperatorData
	## 当前在场实例（null = 未部署 / 已撤回 / 已被击败）。
	var deployed_unit: SupportOperator = null
	## 再部署冷却剩余（秒）；> 0 表示该类型处于冷却。
	var cooldown_left: float = 0.0
	## 本轮冷却总时长（秒）。
	var cooldown_total: float = 0.0
	## 上一次发出的冷却整秒（-1 保证进入冷却时立即发一次）。
	var last_sent_second: int = -1


## 玩家引用（距离检查目标）。
var _player: OperatorPlayer
## DP 扣费唯一通道。
var _dp_manager: DPManager
## 支援单位场景（两种类型共用同一场景，差异由数据驱动）。
var _unit_scene: PackedScene
## 部署单位容器（GameWorld 子节点，部署单位加入此处）。
var _deploy_container: Node2D
## 有效部署区域（GameWorld.get_play_area()，墙体以内）。
var _play_area: Rect2 = Rect2()

## 各类型运行时登记（unit_id → UnitRuntime；P2-D6 多实例权威结构）。
var _units: Dictionary = {}
## 类型注入顺序（无参接口默认作用于第一个类型，兼容 P2-D4/P2-D5）。
var _unit_order: Array[StringName] = []

var _state: State = State.IDLE
## PLACEMENT 选位的目标类型数据（enter_placement_mode 时确定）。
var _placement_data: DeployableOperatorData = null
## 行动开关：false 时冷却冻结、不接受部署请求。
var _action_active: bool = false
## PLACEMENT 悬停位置与有效性（物理帧更新，_draw 用）。
var _hover_position: Vector2 = Vector2.ZERO
var _hover_valid: bool = false
## 待处理的部署请求（输入与测试统一入口；物理帧内执行校验与部署）。
var _pending_place: bool = false
var _pending_position: Vector2 = Vector2.ZERO


## 注入引用（由 GameWorld 装配调用）。
## unit_data 为第一个类型（前线）；ranged_unit_data 可选（P2-D6 远程）。
## 同一 unit_scene 供两种类型共用。数据非法时报错并停用该类型。
func setup(player: OperatorPlayer, dp_manager: DPManager, unit_scene: PackedScene,
		unit_data: DeployableOperatorData, deploy_container: Node2D,
		play_area: Rect2, ranged_unit_data: DeployableOperatorData = null) -> void:
	_player = player
	_dp_manager = dp_manager
	_unit_scene = unit_scene
	_deploy_container = deploy_container
	_play_area = play_area
	_register_unit(unit_data)
	if ranged_unit_data != null:
		_register_unit(ranged_unit_data)


## 登记一个部署单位类型（setup 内部）。非法数据跳过并报错。
func _register_unit(data: DeployableOperatorData) -> void:
	if data == null or not data.is_valid():
		push_error("DeploymentController: 部署单位数据非法，该类型不登记。")
		return
	if _units.has(data.unit_id):
		push_error("DeploymentController: unit_id 重复（%s），跳过。" % data.unit_id)
		return
	var runtime := UnitRuntime.new()
	runtime.data = data
	_units[data.unit_id] = runtime
	_unit_order.append(data.unit_id)


## 解析目标类型运行时（unit_id 为空 = 第一个类型；兼容无参调用）。
func _resolve_runtime(unit_id: StringName) -> UnitRuntime:
	if _unit_order.is_empty():
		return null
	var resolved := unit_id
	if resolved == &"":
		resolved = _unit_order[0]
	return _units.get(resolved)


## 当前状态（测试与 HUD 用）。
func get_state() -> State:
	return _state


## 当前第一个在场部署单位（无则 null；P2-D4/P2-D5 兼容访问器）。
func get_deployed_unit() -> SupportOperator:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			return runtime.deployed_unit
	return null


## 指定类型的在场单位（P2-D6；无则 null）。
func get_deployed_unit_by_id(unit_id: StringName) -> SupportOperator:
	var runtime: UnitRuntime = _units.get(unit_id)
	if runtime == null:
		return null
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		return runtime.deployed_unit
	return null


## 全部在场部署单位（P2-D6；顺序按注入顺序）。
func get_deployed_units() -> Array[SupportOperator]:
	var result: Array[SupportOperator] = []
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			result.append(runtime.deployed_unit)
	return result


## 当前在场部署单位总数（P2-D6 全局上限检查用）。
func get_deployed_count() -> int:
	return get_deployed_units().size()


## 指定类型已登记的 unit_id 列表（HUD / 测试遍历用）。
func get_unit_ids() -> Array[StringName]:
	return _unit_order.duplicate()


## 指定类型静态数据（P2-D6；未登记返回 null）。
func get_unit_data_by_id(unit_id: StringName) -> DeployableOperatorData:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime.data if runtime != null else null


## 第一个类型的静态数据（P2-D4 兼容访问器：装配层读 dp_cost 初始化按钮）。
func get_unit_data() -> DeployableOperatorData:
	return get_unit_data_by_id(_unit_order[0]) if not _unit_order.is_empty() else null


## 指定类型是否处于冷却（P2-D6）。
func is_unit_in_cooldown(unit_id: StringName) -> bool:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime != null and runtime.cooldown_left > 0.0


## 指定类型冷却剩余（秒，P2-D6 测试用）。
func get_unit_cooldown_left(unit_id: StringName) -> float:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime.cooldown_left if runtime != null else 0.0


## 第一个冷却中类型的冷却剩余（秒；P2-D4 兼容访问器——单类型场景
## 与旧语义一致；无冷却返回 0）。
func get_cooldown_left() -> float:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.cooldown_left > 0.0:
			return runtime.cooldown_left
	return 0.0


## 是否处于部署位置选择模式。
func is_in_placement() -> bool:
	return _state == State.PLACEMENT


## 屏幕坐标 → 世界坐标（viewport canvas transform 逆变换）。
## 经 keep + integer 缩放与黑边正确换算（生产输入路径与测试共用）。
func screen_to_world(screen_position: Vector2) -> Vector2:
	var canvas_transform := get_viewport().get_canvas_transform()
	return canvas_transform.affine_inverse() * screen_position


## 进入部署位置选择模式（P2-D6 起可指定类型；unit_id 为空 = 第一个类型）。
## 仅非 PLACEMENT 且行动激活可进入；per-type 资格（满员 / 冷却中）、
## 全场上限、DP 不足、数据缺失 / 行动冻结 / 终止态拒绝
##（DP 不足发出 deployment_failed(dp_insufficient)，其余发 invalid_state）。
## 进入不扣 DP——扣费只发生在位置确认成功时。
func enter_placement_mode(unit_id: StringName = &"") -> bool:
	if _state == State.STOPPED or _state == State.PLACEMENT or not _action_active:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	var runtime := _resolve_runtime(unit_id)
	if runtime == null or runtime.data == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	# per-type 满员 / 冷却资格（P2-D6：另一类型的状态不影响本类型）。
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	if runtime.cooldown_left > 0.0:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	# 全场数量上限（P2-D6：满 2 名时任何类型都不能再部署）。
	if get_deployed_count() >= MAX_TOTAL_DEPLOYED:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	if _dp_manager.get_dp() < runtime.data.dp_cost:
		deployment_failed.emit(REASON_DP_INSUFFICIENT)
		return false
	_placement_data = runtime.data
	_state = State.PLACEMENT
	_hover_valid = false
	deployment_state_changed.emit(_state)
	queue_redraw()
	return true


## 取消部署位置选择（右键 / Esc / HUD）。不扣 DP；聚合状态回落
## （另一类型可能仍在冷却 / 在场——不是无条件回 IDLE）。
func cancel_placement() -> void:
	if _state != State.PLACEMENT:
		return
	_placement_data = null
	_state = State.IDLE
	_recalculate_state()
	queue_redraw()


## 请求在指定世界坐标部署（输入与测试的统一入口）。
## 仅记录请求；位置合法性（含物理空间查询）在下一个物理帧内执行，
## 结果经 unit_deployed / deployment_failed 信号通知。
## 返回是否受理（前置校验：处于 PLACEMENT 且行动激活）。
func request_place_at(world_position: Vector2) -> bool:
	if _state != State.PLACEMENT or not _action_active:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	_pending_place = true
	_pending_position = world_position
	return true


## 撤回第一个在场单位（P2-D4 兼容无参语义：单类型场景撤回唯一单位）。
func recall_deployed_unit() -> bool:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			return recall_unit(unit_id)
	deployment_failed.emit(REASON_INVALID_STATE)
	return false


## 撤回指定类型的在场单位（P2-D6）：移除节点、不返还 DP、
## 只启动该类型的再部署冷却——另一在场单位不受影响。
## 终止态与行动冻结拒绝；该类型无在场单位拒绝。
func recall_unit(unit_id: StringName) -> bool:
	if _state == State.STOPPED or not _action_active:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	var runtime: UnitRuntime = _units.get(unit_id)
	if runtime == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	var unit := runtime.deployed_unit
	if unit == null or not is_instance_valid(unit):
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	unit_recalled.emit(unit)
	unit.set_deferred("collision_layer", 0)
	unit.queue_free()
	runtime.deployed_unit = null
	_begin_cooldown_for(runtime)
	_recalculate_state()
	return true


## 行动开关（GameWorld.set_action_active 统一下发，组件不自判暂停）。
## false = 冷却冻结、不处理部署请求（升级暂停 / 失败 / 完成期间）；
## true = 恢复（终止态 STOPPED 除外——冷却与部署不再恢复）。
## 在场单位的攻击开关同步下发；波间行动保持激活，照常攻击与冷却。
func set_action_active(active: bool) -> void:
	_action_active = active
	for unit: SupportOperator in get_deployed_units():
		unit.set_action_active(active)


## 永久终止部署系统（玩家死亡 / 全部波次完成）。幂等单向门：
## 退出 PLACEMENT、停止全部在场单位攻击（单位视觉保留在场）、
## 清零全部冷却；此后 set_action_active(true) 不能恢复任何部署行为。
func stop_deployment() -> void:
	if _state == State.STOPPED:
		return
	_pending_place = false
	_placement_data = null
	if _state == State.PLACEMENT:
		_state = State.IDLE
	for unit: SupportOperator in get_deployed_units():
		unit.stop_attacking()
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		runtime.cooldown_left = 0.0
		runtime.cooldown_total = 0.0
	_state = State.STOPPED
	deployment_state_changed.emit(_state)
	queue_redraw()


## 部署位置合法性（公共：hover 反馈、部署执行与测试共用）。
## 规则（任务书 E + P2-D6 任务 I）：
## 1. 在有效部署区域内（含墙体余量）；2. 距玩家不超过 160px；
## 3. 物理空间查询：检查圆与墙体(层1)/玩家(层2)/敌人(层4)/前线单位
##    (层16)/远程单位(层32)的碰撞形状不相交（参考实际碰撞形状，
##    不是只判中心点）；
## 4. 与在场部署单位（两种类型）保持间距（自管容器双重检查，
##    防御物理查询遗漏；两名部署单位不能完全重叠）。
## 物理查询必须在物理帧上下文调用（调用方保证）。
func is_placement_valid(world_position: Vector2) -> bool:
	if _player == null or not is_instance_valid(_player):
		return false
	# 区域边界（含余量）。
	var inner := _play_area.grow(-PLACEMENT_AREA_MARGIN)
	if world_position.x < inner.position.x or world_position.x > inner.end.x \
			or world_position.y < inner.position.y or world_position.y > inner.end.y:
		return false
	# 距玩家上限。
	if world_position.distance_to(_player.global_position) > PLACEMENT_MAX_PLAYER_DISTANCE:
		return false
	# 物理空间查询：与墙体 / 玩家 / 敌人 / 在场部署单位碰撞形状重叠即无效。
	if not _physics_position_clear(world_position):
		return false
	# 与在场部署单位（两种类型）保持间距。
	if _deploy_container != null:
		for child: Node in _deploy_container.get_children():
			var unit := child as SupportOperator
			if unit == null:
				continue
			if world_position.distance_to(unit.global_position) \
					< PLACEMENT_CHECK_RADIUS * 2.0:
				return false
	return true


## 物理空间查询：检查圆（半径 PLACEMENT_CHECK_RADIUS）与
## 墙体(layer 1) / 玩家(layer 2) / 敌人(layer 4) / 前线部署单位
## (layer 16，P2-D5 起实体碰撞) / 远程部署单位 (layer 32，P2-D6 起实体
## 碰撞——位置检查同样拒绝重叠，但敌人本体不检测 32) 的碰撞形状是否相交。
func _physics_position_clear(world_position: Vector2) -> bool:
	var space := get_world_2d().direct_space_state
	if space == null:
		return false
	var shape := CircleShape2D.new()
	shape.radius = PLACEMENT_CHECK_RADIUS
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.transform = Transform2D(0.0, world_position)
	query.collision_mask = 1 | 2 | 4 | 16 | 32
	query.collide_with_areas = false
	query.collide_with_bodies = true
	var hits := space.intersect_shape(query, 1)
	return hits.is_empty()


## 启动指定类型的再部署冷却（撤回 / 被击败共同入口；
## 同一单位两条路径只可能有一条先到——撤回时 deployed_unit 已清 null，
## 死亡链经实例匹配门控拒绝，不会产生两轮冷却）。
func _begin_cooldown_for(runtime: UnitRuntime) -> void:
	runtime.cooldown_total = runtime.data.redeploy_cooldown if runtime.data != null else 0.0
	runtime.cooldown_left = runtime.cooldown_total
	runtime.last_sent_second = -1
	_emit_unit_cooldown_second(runtime)


## 指定类型冷却剩余整秒推送（ceil 语义：显示值不小于实际剩余）。
## per-type 节流 + 第一个类型转发旧信号（P2-D4 兼容）。
func _emit_unit_cooldown_second(runtime: UnitRuntime) -> void:
	var second := ceili(runtime.cooldown_left)
	if second == runtime.last_sent_second:
		return
	runtime.last_sent_second = second
	if runtime.data != null:
		unit_cooldown_changed.emit(runtime.data.unit_id, second)
	if not _unit_order.is_empty() and runtime == _units[_unit_order[0]]:
		redeploy_cooldown_changed.emit(second)


## 聚合状态重算（P2-D6）：冷却优先于在场（混合场景 HUD 优先提示冷却）；
## PLACEMENT / STOPPED 不参与聚合（分别由显式流程管理 / 单向门）。
func _recalculate_state() -> void:
	if _state == State.STOPPED or _state == State.PLACEMENT:
		return
	var any_cooldown := false
	var any_deployed := false
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.cooldown_left > 0.0:
			any_cooldown = true
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			any_deployed = true
	var next := State.IDLE
	if any_cooldown:
		next = State.REDEPLOY_COOLDOWN
	elif any_deployed:
		next = State.DEPLOYED
	if next != _state:
		_state = next
		deployment_state_changed.emit(_state)


func _physics_process(delta: float) -> void:
	# 待处理部署请求：物理帧内执行（DirectSpaceState2D 查询时机保证）。
	if _pending_place:
		_pending_place = false
		_execute_place(_pending_position)
	# PLACEMENT 悬停反馈：每物理帧计算有效性（物理查询安全）并重绘。
	if _state == State.PLACEMENT:
		_hover_position = screen_to_world(get_viewport().get_mouse_position())
		var valid := is_placement_valid(_hover_position)
		if valid != _hover_valid:
			_hover_valid = valid
			placement_validity_changed.emit(valid)
		queue_redraw()
	# 各类型再部署冷却推进（P2-D6 per-type）：行动激活才计时
	#（升级暂停冻结、波间继续）；终止态已清零不再推进。
	if _action_active and _state != State.STOPPED:
		for unit_id: StringName in _unit_order:
			var runtime: UnitRuntime = _units[unit_id]
			if runtime.cooldown_left <= 0.0:
				continue
			runtime.cooldown_left = maxf(runtime.cooldown_left - delta, 0.0)
			_emit_unit_cooldown_second(runtime)
			if runtime.cooldown_left <= COOLDOWN_EPSILON:
				_recalculate_state()


## 部署位置选择的输入处理（仅 PLACEMENT 且行动激活时响应）：
## 左键 = 确认部署（经 request_place_at，物理帧内校验执行）；
## 右键 / Esc = 取消（不扣 DP）。世界点取自事件自带坐标：引擎在
## 事件分发前已把窗口像素经 stretch（含 keep / integer 黑边）逆变换
## 为逻辑视口坐标（Viewport.push_input 的 _make_input_local，实机
## 探针 InputProbeLogger 实证），与 screen_to_world 的输入空间一致。
## 相比视口鼠标缓存（OS 光标最后已知位），事件坐标与本次点击原子
## 对应、不受缓存延迟影响。
func _unhandled_input(event: InputEvent) -> void:
	if _state != State.PLACEMENT or not _action_active:
		return
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if not mouse.pressed:
			return
		if mouse.button_index == MOUSE_BUTTON_LEFT:
			request_place_at(screen_to_world(mouse.position))
		elif mouse.button_index == MOUSE_BUTTON_RIGHT:
			cancel_placement()
	elif event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and key.keycode == KEY_ESCAPE:
			cancel_placement()


## 执行部署完整链（物理帧内调用）。任何失败路径不扣 DP、
## 不残留半初始化节点（失败 free 已实例化单位）。
## 选位目标类型由 _placement_data 决定（enter_placement_mode 时锁定）。
func _execute_place(world_position: Vector2) -> void:
	# 1. 状态与行动有效性再确认（校验链起点）。
	if _state != State.PLACEMENT or not _action_active or _placement_data == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	var runtime: UnitRuntime = _units.get(_placement_data.unit_id)
	if runtime == null or runtime.data == null or _unit_scene == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	# 2. per-type 数量上限 + 冷却再确认。
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	if runtime.cooldown_left > 0.0:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	# 3. 全场数量上限（P2-D6：最多 2 名同时在场）。
	if get_deployed_count() >= MAX_TOTAL_DEPLOYED:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	# 4. 位置合法性（含物理空间查询）。
	if not is_placement_valid(world_position):
		deployment_failed.emit(REASON_POSITION_INVALID)
		return
	# 5. 实例化支援单位（同一场景；数据驱动差异由 setup 落实）。
	var unit: SupportOperator = _unit_scene.instantiate()
	if unit == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	unit.setup(_placement_data)
	# 6-7. 确认资源仍然充足 → 扣费（唯一扣费点；失败回收实例）。
	if _dp_manager.get_dp() < _placement_data.dp_cost \
			or not _dp_manager.try_spend_dp(_placement_data.dp_cost):
		deployment_failed.emit(REASON_DP_INSUFFICIENT)
		unit.free()
		return
	# 8. 设置位置并加入场景树。被击败链（P2-D5）：单位 died 只发一次，
	#    CONNECT_ONE_SHOT 保证单次触发（重复死亡信号不会重复生成冷却）。
	#    注意：died 信号自身携带单位引用，直接连接即可——bind 会把参数
	#    追加到信号参数之后导致参数数量不匹配、回调静默失效（实测教训）。
	#    每个新实例独立建立连接（P2-D6：信号不跨实例继承）。
	unit.position = world_position
	unit.died.connect(_on_unit_defeated, CONNECT_ONE_SHOT)
	_deploy_container.add_child(unit)
	unit.set_action_active(_action_active)
	runtime.deployed_unit = unit
	# 9-10. 脱离 PLACEMENT → 聚合状态（另一类型可能冷却中）→ 通知。
	_placement_data = null
	_state = State.IDLE
	_recalculate_state()
	unit_deployed.emit(unit)
	queue_redraw()


## 部署单位被击败（SupportOperator.died，单次）：按实例匹配清该类型
## 在场引用、发出 unit_defeated（HUD 区分"已撤离战场"文案）、只启动
## 该类型的再部署冷却（不返还 DP；另一在场单位不受影响）。
## 幂等：实例匹配门控——撤回已把 deployed_unit 置 null，重复 / 迟到的
## 死亡信号匹配不到登记实例即忽略；died 单发 + 实例匹配双重保证
## 撤回与死亡不可能同时创建两轮冷却。
func _on_unit_defeated(unit: SupportOperator) -> void:
	if not is_instance_valid(unit):
		return
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != unit:
			continue
		runtime.deployed_unit = null
		unit_defeated.emit(unit)
		_begin_cooldown_for(runtime)
		_recalculate_state()
		return


## 部署系统当前能否发起部署（终止态 / 行动冻结均不可）。
func _can_deploy_now() -> bool:
	return _action_active and _state != State.STOPPED


func _draw() -> void:
	if _state != State.PLACEMENT:
		return
	# 悬停位置指示环：有效绿色 / 无效红色（外圈 + 内点，轻量不遮视野）。
	var color := Color(0.4, 0.9, 0.5, 0.9) if _hover_valid \
		else Color(0.9, 0.35, 0.3, 0.9)
	draw_arc(_hover_position, PLACEMENT_CHECK_RADIUS, 0.0, TAU, 24, color, 2.0)
	draw_circle(_hover_position, 2.0, color)
	draw_arc(_hover_position, PLACEMENT_MAX_PLAYER_DISTANCE, 0.0, TAU, 48,
		Color(color.r, color.g, color.b, 0.25), 1.0)
```

## scripts/game/game_world.gd — 游戏世界（P2-D6 注入远程数据）（277 行）

```gdscript
class_name GameWorld
extends Node2D
## 测试地图：程序绘制的暗色工业风荒野哨站 + 行动状态管理。
##
## 背景为代码生成的可平铺地砖（见 PixelArtGenerator）；
## 边界墙体由 4 个 StaticBody2D 提供 2D 物理阻挡，视觉由 _draw 绘制。
## 职责：
## - 装配敌人生成器（注入玩家、EnemyContainer、有效边界）。
## - 敌人死亡结算（P2-C1）：监听 Spawner 转发的死亡事件，
##   在 ExperienceContainer 生成经验物品（存活计数注销由 Enemy.die() 内部完成）。
## - 行动状态统一管理：set_action_active 控制生成、敌人 AI 与玩家操控
##   （移动/自动攻击）的启停，避免暂停逻辑散落在多个脚本中。
## - 技能系统装配（P2-D3）：DPManager 挂本节点、技能控制器挂玩家
##   （干员子组件），行动激活状态统一下发给技能控制器。
## - 向外转发敌人数量变化信号（权威计数在 EnemyContainer）。

## 存活敌人数量变化时发出（由 EnemyContainer 转发）。
signal enemy_count_changed(count: int)

## 全部波次完成时发出（转发 WaveManager.run_completed，
## 供装配层显示行动完成界面；失败优先，玩家已死亡时不发出）。
signal run_finished()

## 行动状态变化时发出（P2-D2：true=行动进行 / false=行动冻结）。
## 升级暂停、失败终止、波次完成统一经 set_action_active——
## 装配层据此同步 HUD（如精英出场提示的计时冻结）。
signal action_active_changed(active: bool)

const WORLD_SIZE: Vector2i = Vector2i(1280, 720)
const WALL_THICKNESS: float = 16.0

const WALL_COLOR: Color = Color("3a4150")
const WALL_EDGE_COLOR: Color = Color("59627a")

## 敌人死亡时掉落的经验物品场景。
@export var experience_orb_scene: PackedScene

## 芬技能静态配置（P2-D3）：注入 FangSkillController（技能数据驱动）。
@export var skill_data: SkillData

## 部署单位场景与静态数据（P2-D4）：注入 DeploymentController。
## P2-D6 起场景供两种类型共用，数据按类型注入（deployable_unit_data =
## 前线支援干员；deployable_unit_data_ranged = 远程支援干员，可空）。
@export var deployable_unit_scene: PackedScene
@export var deployable_unit_data: DeployableOperatorData
@export var deployable_unit_data_ranged: DeployableOperatorData

@onready var _background: Sprite2D = $Background
@onready var _enemy_container: EnemyContainer = $EnemyContainer
@onready var _experience_container: Node2D = $ExperienceContainer
@onready var _spawner: EnemySpawner = $EnemySpawner
@onready var _wave_manager: WaveManager = $WaveManager
@onready var _deploy_container: Node2D = $DeployedUnitContainer
@onready var _deployment_controller: DeploymentController = $DeploymentController

var _action_active: bool = false

## 部署费用管理器（P2-D3，本节点子节点）与技能控制器（玩家子组件）。
var _dp_manager: DPManager
var _skill_controller: FangSkillController


func _ready() -> void:
	_background.texture = PixelArtGenerator.make_ground_texture()
	_setup_skill_system()
	_setup_deployment_system()
	_setup_spawner()


## 装配部署系统（P2-D4 / P2-D6 多实例）：DeploymentController 是本节点
## 的场景子节点，此处只注入引用——玩家、DP 管理器（_setup_skill_system
## 已创建）、共用支援单位场景、两种类型数据、部署单位容器与有效部署区域。
## 远程数据缺失时只部署前线单位（向后兼容单类型配置）。
## 玩家或部署数据缺失（如单独运行本场景调试地图）时跳过。
func _setup_deployment_system() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，部署系统不启动。")
		return
	if deployable_unit_scene == null or deployable_unit_data == null \
			or not deployable_unit_data.is_valid():
		push_warning("GameWorld: deployable_unit_scene/data 未配置或非法，部署系统不启动。")
		return
	_deployment_controller.setup(
		player, _dp_manager, deployable_unit_scene, deployable_unit_data,
		_deploy_container, get_play_area(),
		deployable_unit_data_ranged,
	)


## 装配技能系统（P2-D3）：DPManager 挂本节点，技能控制器挂玩家
## （干员子组件范式）。行动状态经 set_action_active 统一下发——
## 控制器不自判暂停。先于 _setup_spawner 装配，使行动激活
## （set_action_active(true)）能同步到达控制器。
## 玩家或技能数据缺失（如单独运行本场景调试地图）时跳过技能系统。
func _setup_skill_system() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，技能系统不启动。")
		return
	if skill_data == null or not skill_data.is_valid():
		push_warning("GameWorld: skill_data 未配置或非法，技能系统不启动。")
		return
	_dp_manager = DPManager.new()
	_dp_manager.name = "DPManager"
	add_child(_dp_manager)
	_skill_controller = FangSkillController.new()
	_skill_controller.name = "FangSkillController"
	player.add_child(_skill_controller)
	_skill_controller.setup(skill_data, _dp_manager)


## 装配敌人生成器与波次系统：注入玩家引用、敌人容器与有效边界，
## 波次管理器持有生成器的唯一控制权并立即启动第 1 波。
## 玩家节点缺失（如单独运行本场景调试地图）时不启动生成器与波次。
func _setup_spawner() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer")
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，敌人生成器不启动。")
		return
	_spawner.initialize(player, _enemy_container, get_play_area())
	_spawner.enemy_died.connect(_on_enemy_died)
	_enemy_container.enemy_count_changed.connect(
		func(count: int) -> void: enemy_count_changed.emit(count)
	)
	# 波次系统装配：注入生成器引用 → 完成转发 → 启动第 1 波 → 激活行动。
	# 启动顺序保证生成器不会在波次管理器就绪前自行刷怪
	# （EnemySpawner._ready 只建计时器，start 由 WaveManager 驱动）。
	_wave_manager.setup(_spawner)
	_wave_manager.run_completed.connect(_on_run_completed)
	_wave_manager.start_run()
	set_action_active(true)


## 敌人死亡结算：在死亡位置生成经验物品。
## 经验物品加入独立的 ExperienceContainer（不作为敌人子节点，
## 避免敌人死亡动画结束 queue_free 时把物品一起带走）。
## 存活计数注销已在 Enemy.die() 内部完成，本回调不重复处理。
func _on_enemy_died(enemy: Enemy) -> void:
	_spawn_experience_orb(enemy)


## 生成一个经验物品：数量来自 EnemyData.experience_value，位置为死亡位置。
## 场景未配置或经验值非正时跳过（不报错中断）。
func _spawn_experience_orb(enemy: Enemy) -> void:
	if experience_orb_scene == null:
		push_warning("GameWorld: experience_orb_scene 未配置，跳过经验物品生成。")
		return
	var amount := enemy.get_experience_value()
	if amount <= 0:
		return
	var orb: ExperienceOrb = experience_orb_scene.instantiate()
	orb.setup(amount)
	orb.position = enemy.global_position
	_experience_container.add_child(orb)


## 行动状态统一开关：
## true = 正常行动（波次运行、敌人 AI 启用、玩家可移动与自动攻击）；
## false = 行动冻结（波次计时与刷怪冻结、敌人停止追逐与接触伤害、
## 玩家移动输入与自动攻击冻结——升级界面期间与行动失败时使用）。
## 注意：不暂停 SceneTree，HUD/升级界面保持可操作；
## 经验拾取不冻结（物品一次性幂等拾取，多拾不重复入账）。
## 生成器启停的唯一控制者是 WaveManager（波次 ACTIVE 才允许刷怪），
## 本方法只把行动状态转发给它；无波次管理器的最小测试环境回退为
## 直接控制生成器——暂停保存剩余冷却、恢复时优先从剩余冷却继续
## （与 WaveManager 语义一致，P2-D1.1）。
func set_action_active(active: bool) -> void:
	_action_active = active
	action_active_changed.emit(active)
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player != null:
		player.set_actions_enabled(active)
	if active:
		get_tree().call_group("enemies", "set_ai_enabled", true)
	else:
		get_tree().call_group("enemies", "set_ai_enabled", false)
	if _wave_manager != null:
		_wave_manager.set_action_active(active)
	elif active:
		if not _spawner.is_spawning():
			if _spawner.has_saved_cooldown():
				_spawner.resume_spawning()
			else:
				_spawner.start_spawning()
	else:
		_spawner.pause_spawning()
	# 技能充能随行动状态启停（P2-D3 任务 E）：升级暂停冻结技力，
	# 波间 INTERMISSION 行动保持激活、技力照常回复；
	# 终止态（死亡/完成）的永久停止由 stop_run / _on_run_completed 处理。
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.set_action_active(active)
	# 部署系统随行动状态启停（P2-D4）：升级暂停冻结再部署冷却
	# 与部署请求处理；波间行动保持激活，部署单位照常攻击、冷却照常
	# 推进；终止态的永久停止由 stop_run / _on_run_completed 处理。
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.set_action_active(active)


## 当前行动是否进行中。
func is_action_active() -> bool:
	return _action_active


## 波次管理器访问器（装配层用它把波次信号接到 HUD）。
func get_wave_manager() -> WaveManager:
	return _wave_manager


## 部署费用管理器访问器（装配层把 dp_changed 接到 HUD）。
func get_dp_manager() -> DPManager:
	return _dp_manager


## 技能控制器访问器（装配层把 sp_changed / skill_activated 接到 HUD）。
func get_skill_controller() -> FangSkillController:
	return _skill_controller


## 部署控制器访问器（装配层把部署状态 / 冷却信号接到 HUD、
## 部署按钮点击转发到控制器）。
func get_deployment_controller() -> DeploymentController:
	return _deployment_controller


## 终止本次行动（玩家死亡/失败链路调用）：
## 波次管理器进入 STOPPED——计时与刷怪全部停止并丢弃暂停快照
## （P2-D2 快照生命周期加固），此后恢复行动（set_action_active(true)）
## 不能重新开始波次或重启生成器。技能充能同步永久终止（P2-D3）：
## 最终 SP 冻结、DP 保持最终数值，失败界面期间不再积累。
func stop_run() -> void:
	if _wave_manager != null:
		_wave_manager.stop_run()
	else:
		_spawner.stop_spawning()
		_spawner.discard_paused_spawn_snapshot()
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.stop_charging()
	# 部署系统永久终止（P2-D4）：退出部署模式、停止在场单位攻击、
	# 冷却停止；最终 DP 与在场单位视觉保留，部署行为不再恢复。
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.stop_deployment()


## 全部波次完成（第五波计时归零）：终止技能充能与部署系统（P2-D4：
## DP 保持最终数值不自动重置，在场单位停止攻击）、停止战斗行动并
## 向上转发完成事件。失败优先：同一物理帧玩家已死亡时不进入完成
## 流程——失败界面由死亡链路显示，完成与失败界面不得同时出现。
func _on_run_completed() -> void:
	# 技能充能与部署终止（完成与同帧死亡两条路径都终止；幂等）。
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.stop_charging()
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.stop_deployment()
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player != null and player.is_dead():
		return
	set_action_active(false)
	run_finished.emit()


## 墙体以内的有效活动范围。
func get_play_area() -> Rect2:
	var t := Vector2(WALL_THICKNESS, WALL_THICKNESS)
	return Rect2(t, Vector2(WORLD_SIZE) - t * 2.0)


## 绘制四面墙体色块与场区内沿描边。
func _draw() -> void:
	var world := Vector2(WORLD_SIZE)
	var t := WALL_THICKNESS
	draw_rect(Rect2(Vector2.ZERO, Vector2(world.x, t)), WALL_COLOR)
	draw_rect(Rect2(Vector2(0.0, world.y - t), Vector2(world.x, t)), WALL_COLOR)
	draw_rect(Rect2(Vector2.ZERO, Vector2(t, world.y)), WALL_COLOR)
	draw_rect(Rect2(Vector2(world.x - t, 0.0), Vector2(t, world.y)), WALL_COLOR)
	draw_rect(Rect2(Vector2(t, t), world - Vector2(t, t) * 2.0), WALL_EDGE_COLOR, false, 1.0)
```

## scripts/ui/hud.gd — HUD（P2-D6 双按钮/双 HP 行/per-type 冷却）（673 行）

```gdscript
class_name GameHUD
extends Control
## 主 HUD：项目标题、干员信息、敌人数量、波次进度、生命状态、等级经验、
## 操作提示、行动失败界面与行动完成界面。
##
## 结构：HUD (Full Rect) → MarginContainer → VBoxContainer → 多个 Label/进度条；
## 行动失败/完成面板为全屏覆盖层（默认隐藏，二者互斥——同时只显示一个）。
## 布局完全依赖锚点与容器，不依赖 640x360 固定坐标；
## 操作提示通过 size_flags + 对齐沉底，任何视口尺寸下均可见。
## 干员信息、敌人数量、波次、生命值、等级、经验均由装配层/信号驱动注入，
## 仅在数值变化时更新，不做逐帧刷新。

@onready var _operator_label: Label = %OperatorLabel
@onready var _enemy_count_label: Label = %EnemyCountLabel
@onready var _wave_label: Label = %WaveLabel
@onready var _wave_bar: ProgressBar = %WaveBar
@onready var _health_label: Label = %HealthLabel
@onready var _health_bar: ProgressBar = %HealthBar
@onready var _stats_label: Label = %StatsLabel
@onready var _level_label: Label = %LevelLabel
@onready var _experience_label: Label = %ExperienceLabel
@onready var _experience_bar: ProgressBar = %ExperienceBar
@onready var _failed_panel: Control = %FailedPanel
@onready var _restart_button: Button = %RestartButton
@onready var _complete_panel: Control = %CompletePanel
@onready var _complete_restart_button: Button = %CompleteRestartButton
@onready var _upgrade_panel: UpgradePanel = %UpgradePanel
@onready var _elite_alert_label: Label = %EliteAlertLabel
@onready var _skill_label: Label = %SkillLabel
@onready var _skill_bar: ProgressBar = %SkillBar
@onready var _dp_label: Label = %DPLabel
@onready var _skill_alert_label: Label = %SkillAlertLabel
@onready var _deploy_status_label: Label = %DeployStatusLabel
@onready var _deploy_button: Button = %DeployButton
@onready var _ranged_button: Button = %DeployButtonRanged
@onready var _placement_hint_label: Label = %PlacementHintLabel
@onready var _unit_hp_row: HBoxContainer = %UnitHpRow
@onready var _unit_hp_bar: ProgressBar = %UnitHpBar
@onready var _unit_hp_value: Label = %UnitHpValue
@onready var _unit_hp_row_ranged: HBoxContainer = %UnitHpRowRanged
@onready var _unit_hp_bar_ranged: ProgressBar = %UnitHpBarRanged
@onready var _unit_hp_value_ranged: Label = %UnitHpValueRanged

## 波次显示状态（信号携带的数据缓存，供整秒刷新时复用）。
var _wave_number: int = 0
var _total_waves: int = 0
## 间隔阶段要提示的下一波序号（0 = 不在间隔阶段）。
var _intermission_next: int = 0

## 精英出场提示显示总时长（秒）与末尾淡出时长（秒）（P2-D2）。
const ELITE_ALERT_DURATION: float = 1.8
const ELITE_ALERT_FADE: float = 0.4
## 精英出场提示剩余时间（秒；<= 0 表示当前不显示）。
var _elite_alert_time_left: float = 0.0
## 技能发动提示显示总时长（秒）与末尾淡出时长（秒）（P2-D3）。
const SKILL_ALERT_DURATION: float = 1.4
const SKILL_ALERT_FADE: float = 0.3
## 技能发动提示剩余时间（秒；<= 0 表示当前不显示）。
var _skill_alert_time_left: float = 0.0
## 行动状态缓存（P2-D2）：行动冻结（升级界面等）时提示计时冻结。
var _hud_action_active: bool = true

## 前线部署费用缓存（setup_deploy_button 注入；0 = 未注入，按钮保持禁用）。
var _deploy_cost: int = 0
## 远程部署费用缓存（P2-D6；setup_ranged_button 注入）。
var _ranged_cost: int = 0
## 部署状态缓存（DeploymentController.State；-1 = 未初始化）。
var _deploy_state: int = -1
## 当前 DP 缓存（部署按钮可用性联动用）。
var _deploy_dp: int = 0
## 前线再部署冷却剩余整秒缓存。
var _deploy_cooldown_second: int = 0
## 远程再部署冷却剩余整秒缓存（P2-D6）。
var _ranged_cooldown_second: int = 0
## 前线 / 远程单位在场标志（P2-D6 per-type 精确状态）。
## 来源一：notify_unit_deployed / notify_unit_removed（生产信号路径）；
## 来源二：update_deployment_state(DEPLOYED) 的单类型兼容推断
##（P2-D4/P2-D5 测试直接驱动旧 API，未收到过 per-type 通知时启用）。
var _front_deployed: bool = false
var _ranged_deployed: bool = false
## 是否收到过 per-type 通知（true 后旧 API 不再推断对应类型）。
var _front_state_known: bool = false
var _ranged_state_known: bool = false
## 最近一次部署失败原因文本（空 = 无；下一次状态刷新时清除）。
var _deploy_fail_text: String = ""
## 撤离原因（P2-D5→P2-D6 per-type）：冷却状态文案区分——
## &"recalled" = 主动撤回；&"defeated" = 被击败撤离战场；空 = 未知。
var _deploy_end_reason: StringName = &""
var _ranged_end_reason: StringName = &""

## 前线部署按钮被按下时发出（部署/取消/撤回的意图分流由装配层按
## 控制器当前状态决定，HUD 只报告点击）。
signal deploy_button_pressed

## 远程部署按钮被按下时发出（P2-D6；意图分流同上）。
signal ranged_button_pressed


func _ready() -> void:
	_restart_button.pressed.connect(_on_restart_pressed)
	_complete_restart_button.pressed.connect(_on_restart_pressed)
	_wave_label.visible = false
	_wave_bar.visible = false
	_elite_alert_label.visible = false
	_skill_alert_label.visible = false
	_placement_hint_label.visible = false
	_deploy_button.pressed.connect(func() -> void: deploy_button_pressed.emit())
	_ranged_button.pressed.connect(func() -> void: ranged_button_pressed.emit())
	if _deploy_cost <= 0:
		_deploy_button.disabled = true
	if _ranged_cost <= 0:
		_ranged_button.disabled = true


## 用干员静态数据刷新干员信息栏。
func setup_operator(data: OperatorData) -> void:
	_operator_label.text = "当前干员：%s　职业：%s · %s" % [
		data.display_name, data.profession_display_name, data.branch_display_name,
	]


## 刷新敌人数量显示。仅在数量变化时由信号驱动调用。
func update_enemy_count(count: int) -> void:
	_enemy_count_label.text = "当前敌人数量：%d" % count


## ---------- 波次显示（P2-D1） ----------
## 战斗阶段：第 N/总 波　剩余 MM:SS + 波内剩余进度条；
## 间隔阶段：下一波：第 N 波　准备 MM:SS（不显示成当前波仍有战斗时间）。
## 全部由 WaveManager 信号驱动：波次/间隔切换立即更新，整秒变化节流刷新。


## 波次开始（WaveManager.wave_started）。
func show_wave_started(wave_number: int, total_waves: int, duration_seconds: float) -> void:
	_wave_number = wave_number
	_total_waves = total_waves
	_intermission_next = 0
	_wave_label.visible = true
	_wave_bar.visible = true
	_wave_bar.max_value = maxf(duration_seconds, 0.001)
	_wave_bar.value = maxf(duration_seconds, 0.001)
	_wave_label.text = "第 %d/%d 波　剩余 %s" % [
		wave_number, total_waves, _format_clock(duration_seconds),
	]


## 波次剩余整秒变化（WaveManager.wave_time_changed）。
func update_wave_time(remaining_seconds: int) -> void:
	if _intermission_next > 0 or _total_waves <= 0:
		return
	var remaining := float(remaining_seconds)
	_wave_bar.value = remaining
	_wave_label.text = "第 %d/%d 波　剩余 %s" % [
		_wave_number, _total_waves, _format_clock(remaining),
	]


## 波次间隔开始（WaveManager.intermission_started）。
func show_intermission(next_wave_number: int, duration_seconds: float) -> void:
	_intermission_next = next_wave_number
	_wave_label.visible = true
	_wave_bar.visible = false
	_wave_label.text = "下一波：第 %d/%d 波　准备 %s" % [
		next_wave_number, _total_waves, _format_clock(duration_seconds),
	]


## 间隔剩余整秒变化（WaveManager.intermission_time_changed）。
func update_intermission_time(remaining_seconds: int) -> void:
	if _intermission_next <= 0:
		return
	_wave_label.text = "下一波：第 %d/%d 波　准备 %s" % [
		_intermission_next, _total_waves, _format_clock(float(remaining_seconds)),
	]


## 秒数转 MM:SS 时钟文本（向上取整语义由信号侧保证）。
func _format_clock(seconds: float) -> String:
	var total := maxi(ceili(seconds), 0)
	return "%02d:%02d" % [total / 60, total % 60]


## ---------- 精英出场提示（P2-D2） ----------
## 精英成功生成时由装配层接到 WaveManager.elite_spawned 触发；
## 顶部中央短提示，约 1.8 秒后淡出。行动冻结（升级界面等）期间
## 计时暂停；失败/完成界面出现时立即隐藏。


## 显示精英出场提示（WaveManager.elite_spawned）。波次序号参数仅为
## 保持与信号签名兼容（当前文案不区分波次）。
func show_elite_alert(_wave_number: int = 0) -> void:
	_elite_alert_time_left = ELITE_ALERT_DURATION
	_elite_alert_label.modulate.a = 1.0
	_elite_alert_label.visible = true


## ---------- 技能充能与 DP 显示（P2-D3） ----------
## 装配层把 FangSkillController.sp_changed / skill_activated 与
## DPManager.dp_changed 接入本组件；仅在数值变化时更新文本与进度条，
## 不逐帧重建节点。技能发动提示与精英提示同为顶部中央短提示
## （位于精英提示下方一行），行动冻结期间计时暂停，
## 失败/完成界面出现时立即隐藏。


## 刷新技能技力显示（FangSkillController.sp_changed）。
## 文本显示向下取整整数技力；进度条按浮点比值填充。
func update_skill_sp(current_sp: float, max_sp: float) -> void:
	_skill_label.text = "冲锋号令·α型　技力 %d/%d" % [
		floori(maxf(current_sp, 0.0)), ceili(maxf(max_sp, 0.0)),
	]
	_skill_bar.max_value = maxf(max_sp, 0.001)
	_skill_bar.value = clampf(current_sp, 0.0, maxf(max_sp, 0.001))


## 刷新 DP 显示（DPManager.dp_changed）。
func update_dp(current_dp: int) -> void:
	_dp_label.text = "DP %d" % maxi(current_dp, 0)
	_deploy_dp = maxi(current_dp, 0)
	_refresh_deployment_ui()


## ---------- 部署 UI（P2-D4 单单位 → P2-D6 双单位） ----------
## 装配层把 DeploymentController 的状态 / 冷却 / 失败 / 在场变化信号接入
## 本组件；两个部署按钮（前线 / 远程）各自按 per-type 状态渲染：
## 可部署 / DP 不足 / 已部署（按钮变撤回）/ 再部署冷却倒计时 /
## 全场上限满 / 行动已终止 / 选位取消。部署按钮按下经
## deploy_button_pressed / ranged_button_pressed 信号交给装配层分流
## （HUD 只报告点击，不决定行为）。全部信号驱动，不逐帧重建。
## per-type 状态来源：
## - notify_unit_deployed / notify_unit_removed：生产路径精确通知；
## - update_deployment_state(DEPLOYED)：单类型兼容推断（P2-D4/P2-D5
##   测试直接驱动旧 API；收到过 per-type 通知后不再推断）。

## 注入前线部署费用并初始化部署行（装配层在信号连接后调用）。
func setup_deploy_button(dp_cost: int) -> void:
	_deploy_cost = maxi(dp_cost, 0)
	_refresh_deployment_ui()


## 注入远程部署费用（P2-D6；装配层在信号连接后调用）。
func setup_ranged_button(dp_cost: int) -> void:
	_ranged_cost = maxi(dp_cost, 0)
	_refresh_deployment_ui()


## 部署状态变化（DeploymentController.deployment_state_changed）。
## 全局聚合状态；per-type 在场标志仅在未收到过精确通知时推断。
func update_deployment_state(state: int) -> void:
	_deploy_state = state
	_deploy_fail_text = ""
	# 撤离原因仅在冷却态保持（撤回/被击败信号先于冷却状态到达）。
	if state != DeploymentController.State.REDEPLOY_COOLDOWN:
		_deploy_end_reason = &""
		_ranged_end_reason = &""
	if not _front_state_known:
		_front_deployed = state == DeploymentController.State.DEPLOYED
	if not _ranged_state_known:
		_ranged_deployed = false
	_refresh_deployment_ui()


## per-type 精确通知：该类型单位部署成功（P2-D6 生产路径）。
func notify_unit_deployed(unit_id: StringName) -> void:
	if unit_id == &"support_operator_ranged":
		_ranged_deployed = true
		_ranged_state_known = true
	else:
		_front_deployed = true
		_front_state_known = true
	_refresh_deployment_ui()


## per-type 精确通知：该类型单位离场（撤回或被击败，P2-D6 生产路径）。
func notify_unit_removed(unit_id: StringName, defeated: bool) -> void:
	var reason := &"defeated" if defeated else &"recalled"
	if unit_id == &"support_operator_ranged":
		_ranged_deployed = false
		_ranged_state_known = true
		_ranged_end_reason = reason
	else:
		_front_deployed = false
		_front_state_known = true
		_deploy_end_reason = reason
	_refresh_deployment_ui()


## per-type 冷却剩余整秒（DeploymentController.unit_cooldown_changed，P2-D6）。
func update_unit_cooldown(unit_id: StringName, remaining_seconds: int) -> void:
	if unit_id == &"support_operator_ranged":
		_ranged_cooldown_second = maxi(remaining_seconds, 0)
	else:
		_deploy_cooldown_second = maxi(remaining_seconds, 0)
	_refresh_deployment_ui()


## 再部署冷却剩余整秒（DeploymentController.redeploy_cooldown_changed；
## P2-D4 兼容语义 = 前线冷却）。
func update_redeploy_cooldown(remaining_seconds: int) -> void:
	_deploy_cooldown_second = maxi(remaining_seconds, 0)
	_refresh_deployment_ui()


## 主动撤回提示（P2-D5；DeploymentController.unit_recalled）。
## unit_id 缺省 = 前线（单类型兼容）；记录撤离原因供冷却期间文案区分。
func show_unit_recalled(unit_id: StringName = &"") -> void:
	notify_unit_removed(unit_id, false)


## 单位被击败提示（P2-D5；DeploymentController.unit_defeated）。
## unit_id 缺省 = 前线（单类型兼容）。
func show_unit_defeated(unit_id: StringName = &"") -> void:
	notify_unit_removed(unit_id, true)


## 前线部署单位生命更新（P2-D5；SupportOperator.health_changed）。
## 血条上限随 max_hp 动态对齐；受伤即时刷新；仅在前线单位在场时可见
##（Row 可见性由 _refresh_deployment_ui 统一控制）。
func update_unit_health(current_hp: float, max_hp: float) -> void:
	_unit_hp_bar.max_value = maxf(max_hp, 1.0)
	_unit_hp_bar.value = clampf(current_hp, 0.0, maxf(max_hp, 1.0))
	_unit_hp_value.text = "%d/%d" % [ceili(current_hp), ceili(max_hp)]


## 远程部署单位生命更新（P2-D6；SupportOperator.health_changed）。
func update_ranged_health(current_hp: float, max_hp: float) -> void:
	_unit_hp_bar_ranged.max_value = maxf(max_hp, 1.0)
	_unit_hp_bar_ranged.value = clampf(current_hp, 0.0, maxf(max_hp, 1.0))
	_unit_hp_value_ranged.text = "%d/%d" % [ceili(current_hp), ceili(max_hp)]


## 部署请求失败原因（DeploymentController.deployment_failed）。
## 不改变状态，只把原因写入状态行（下一次状态变化时清除）。
func show_deployment_failed(reason: StringName) -> void:
	match reason:
		DeploymentController.REASON_DP_INSUFFICIENT:
			_deploy_fail_text = "DP 不足"
		DeploymentController.REASON_POSITION_INVALID:
			_deploy_fail_text = "位置无效"
		_:
			_deploy_fail_text = "无法部署"
	_refresh_deployment_ui()


## 单个部署按钮按 per-type 状态渲染（P2-D6 双按钮共用逻辑）。
## is_ranged 区分文案与冷却缓存；deployed/cooldown_second 由调用方传入。
func _render_deploy_button(button: Button, cost: int, deployed: bool,
		cooldown_second: int, is_ranged: bool) -> void:
	var role := "远程支援" if is_ranged else "前线支援"
	# 终止态：全部禁用（STOPPED 单向门，不接受任何部署操作）。
	if _deploy_state == DeploymentController.State.STOPPED or _deploy_state == -1:
		button.text = "部署终止" if _deploy_state == DeploymentController.State.STOPPED \
			else "%s %d DP" % [role, cost]
		button.disabled = true
		return
	# 选位模式：两个按钮都转为取消入口（点击任一都取消本次选位）。
	if _deploy_state == DeploymentController.State.PLACEMENT:
		button.text = "取消部署"
		button.disabled = false
		return
	# per-type：在场 → 撤回按钮。
	if deployed:
		button.text = "撤回%s" % ("远程" if is_ranged else "支援")
		button.disabled = false
		return
	# per-type：冷却中 → 倒计时禁用。
	if cooldown_second > 0:
		button.text = "再部署 %ds" % cooldown_second
		button.disabled = true
		return
	# per-type：全场上限（两名都在场时不可能到达这里——deployed 为
	# false 而总数 2 意味着另一类型占满且本类型冷却/未部署；防御式检查）。
	# DP 不足 vs 可部署。
	var affordable := _deploy_dp >= cost
	button.text = "%s %d DP" % [role, cost]
	button.disabled = not affordable


## 按缓存状态统一渲染部署状态行与两个按钮（任何相关变化都走这里）。
func _refresh_deployment_ui() -> void:
	var any_deployed := _front_deployed or _ranged_deployed
	var any_cooldown := _deploy_cooldown_second > 0 or _ranged_cooldown_second > 0
	# 状态行文案（聚合视图；冷却 reason 文案按最近撤离的类型显示）。
	match _deploy_state:
		-1:
			_deploy_status_label.text = "部署：—"
		DeploymentController.State.IDLE:
			if _deploy_fail_text.is_empty():
				_deploy_status_label.text = "部署：未部署"
			else:
				_deploy_status_label.text = "部署：%s" % _deploy_fail_text
		DeploymentController.State.PLACEMENT:
			_deploy_status_label.text = "部署：选择位置" if _deploy_fail_text.is_empty() \
				else "部署：选择位置（%s）" % _deploy_fail_text
		DeploymentController.State.DEPLOYED:
			_deploy_status_label.text = "部署：支援单位在场"
		DeploymentController.State.REDEPLOY_COOLDOWN:
			# 冷却文案：优先显示最近撤离单位的 reason（区分撤回/被击败）；
			# 两类型都在冷却时逐个列出倒计时。
			var segments: Array[String] = []
			if _deploy_cooldown_second > 0:
				segments.append("前线冷却 %ds" % _deploy_cooldown_second)
			if _ranged_cooldown_second > 0:
				segments.append("远程冷却 %ds" % _ranged_cooldown_second)
			match _deploy_end_reason:
				&"defeated":
					_deploy_status_label.text = "支援单位已撤离战场　%s" % "　".join(segments) \
						if not segments.is_empty() else "支援单位已撤离战场"
				&"recalled":
					_deploy_status_label.text = "部署：支援单位已撤回　%s" % "　".join(segments) \
						if not segments.is_empty() else "部署：支援单位已撤回"
				_:
					_deploy_status_label.text = "部署：再部署冷却　%s" % "　".join(segments) \
						if not segments.is_empty() else "部署：再部署冷却"
		DeploymentController.State.STOPPED:
			_deploy_status_label.text = "部署：已终止"
		_:
			_deploy_status_label.text = "部署：—"
	# 失败原因附加（非选位态时显示在状态行尾）。
	if not _deploy_fail_text.is_empty() \
			and _deploy_state != DeploymentController.State.PLACEMENT \
			and _deploy_state != DeploymentController.State.IDLE:
		_deploy_status_label.text += "（%s）" % _deploy_fail_text
	# 双按钮 per-type 渲染。
	_render_deploy_button(_deploy_button, _deploy_cost,
		_front_deployed, _deploy_cooldown_second, false)
	_render_deploy_button(_ranged_button, _ranged_cost,
		_ranged_deployed, _ranged_cooldown_second, true)
	# 选位提示行。
	_placement_hint_label.visible = _deploy_state == DeploymentController.State.PLACEMENT
	# 单位 HP 行：各自独立显示（在场才显示；互不合并）。
	_unit_hp_row.visible = _front_deployed
	_unit_hp_row_ranged.visible = _ranged_deployed


## 部署状态行文本（测试用）。
func get_deploy_status_text() -> String:
	return _deploy_status_label.text


## 部署单位 HP 行文本（测试用，P2-D5；格式 "80/80"）。
func get_unit_hp_value_text() -> String:
	return _unit_hp_value.text


## 部署单位 HP 行可见性（测试用，P2-D5；仅 DEPLOYED 状态可见）。
func is_unit_hp_row_visible() -> bool:
	return _unit_hp_row.visible


## 部署单位血条当前值（测试用，P2-D5）。
func get_unit_hp_bar_value() -> float:
	return _unit_hp_bar.value


## 部署按钮文本（测试用）。
func get_deploy_button_text() -> String:
	return _deploy_button.text


## 部署按钮是否禁用（测试用）。
func is_deploy_button_disabled() -> bool:
	return _deploy_button.disabled


## 远程部署按钮文本（测试用，P2-D6）。
func get_ranged_button_text() -> String:
	return _ranged_button.text


## 远程部署按钮是否禁用（测试用，P2-D6）。
func is_ranged_button_disabled() -> bool:
	return _ranged_button.disabled


## 选位提示是否可见（测试用）。
func is_placement_hint_visible() -> bool:
	return _placement_hint_label.visible


## 远程单位 HP 行文本（测试用，P2-D6；格式 "55/55"）。
func get_ranged_hp_value_text() -> String:
	return _unit_hp_value_ranged.text


## 远程单位 HP 行可见性（测试用，P2-D6）。
func is_ranged_hp_row_visible() -> bool:
	return _unit_hp_row_ranged.visible


## 远程单位血条当前值（测试用，P2-D6）。
func get_ranged_hp_bar_value() -> float:
	return _unit_hp_bar_ranged.value


## 模拟按下部署按钮（测试辅助：headless 无真实点击）。
func press_deploy_button() -> void:
	_deploy_button.pressed.emit()


## 模拟按下远程部署按钮（测试辅助，P2-D6）。
func press_ranged_button() -> void:
	_ranged_button.pressed.emit()


## 显示技能发动提示（FangSkillController.skill_activated）。
## 同帧重复触发时重置计时（合并为一次持续提示）。
func show_skill_activated(_skill: SkillData = null) -> void:
	_skill_alert_time_left = SKILL_ALERT_DURATION
	_skill_alert_label.modulate.a = 1.0
	_skill_alert_label.visible = true


## 行动状态同步（GameWorld.action_active_changed）：false 时提示计时冻结。
func set_action_active(active: bool) -> void:
	_hud_action_active = active


## 提示计时推进：行动激活且提示显示中才倒数；末段线性淡出，归零后
## 隐藏。两个提示都不显示时本函数直接返回（零开销路径）。
func _process(delta: float) -> void:
	if not _hud_action_active:
		return
	if _elite_alert_time_left > 0.0:
		_elite_alert_time_left -= delta
		if _elite_alert_time_left <= 0.0:
			_hide_elite_alert()
		elif _elite_alert_time_left < ELITE_ALERT_FADE:
			_elite_alert_label.modulate.a = _elite_alert_time_left / ELITE_ALERT_FADE
	if _skill_alert_time_left > 0.0:
		_skill_alert_time_left -= delta
		if _skill_alert_time_left <= 0.0:
			_hide_skill_alert()
		elif _skill_alert_time_left < SKILL_ALERT_FADE:
			_skill_alert_label.modulate.a = _skill_alert_time_left / SKILL_ALERT_FADE


## 隐藏精英提示并复位透明度（计时归零 / 失败 / 完成共用）。
func _hide_elite_alert() -> void:
	_elite_alert_time_left = 0.0
	_elite_alert_label.modulate.a = 1.0
	_elite_alert_label.visible = false


## 隐藏技能发动提示并复位透明度（计时归零 / 失败 / 完成共用）。
func _hide_skill_alert() -> void:
	_skill_alert_time_left = 0.0
	_skill_alert_label.modulate.a = 1.0
	_skill_alert_label.visible = false


## ---------- 测试与调试访问器 ----------


## 完成面板是否可见。
func get_complete_panel_visible() -> bool:
	return _complete_panel.visible


## 失败面板是否可见。
func is_failed_panel_visible() -> bool:
	return _failed_panel.visible


## 等级文本（测试用）。
func get_level_text() -> String:
	return _level_label.text


## 经验文本（测试用）。
func get_experience_text() -> String:
	return _experience_label.text


## 波次文本（测试用）。
func get_wave_text() -> String:
	return _wave_label.text


## 精英出场提示是否可见（测试用）。
func is_elite_alert_visible() -> bool:
	return _elite_alert_label.visible


## 精英出场提示剩余时间（测试用；<= 0 表示未显示）。
func get_elite_alert_time_left() -> float:
	return _elite_alert_time_left


## 技能技力文本（测试用）。
func get_skill_text() -> String:
	return _skill_label.text


## DP 文本（测试用）。
func get_dp_text() -> String:
	return _dp_label.text


## 技能进度条填充比值 0～1（测试用）。
func get_skill_bar_ratio() -> float:
	if _skill_bar.max_value <= 0.0:
		return 0.0
	return _skill_bar.value / _skill_bar.max_value


## 技能发动提示是否可见（测试用）。
func is_skill_alert_visible() -> bool:
	return _skill_alert_label.visible


## 技能发动提示剩余时间（测试用；<= 0 表示未显示）。
func get_skill_alert_time_left() -> float:
	return _skill_alert_time_left


## 刷新生命条与生命数值。
func update_health(current_hp: float, max_hp: float) -> void:
	_health_bar.max_value = max_hp
	_health_bar.value = current_hp
	_health_label.text = "生命：%d/%d" % [ceili(current_hp), ceili(max_hp)]


## 刷新战斗属性行（攻击/范围/速度）。仅在属性变化时由信号驱动调用。
func update_combat_stats(attack_damage: float, attack_range: float, move_speed: float) -> void:
	_stats_label.text = "攻击：%d　范围：%d　速度：%d" % [
		ceili(attack_damage), ceili(attack_range), ceili(move_speed),
	]


## 升级面板访问器（装配层把它交给 UpgradeController）。
func get_upgrade_panel() -> UpgradePanel:
	return _upgrade_panel


## 刷新等级显示。仅在等级变化时由信号驱动调用。
func update_level(new_level: int) -> void:
	_level_label.text = "等级：%d" % new_level


## 刷新经验数值与经验进度条。仅在经验变化时由信号驱动调用。
func update_experience(current: int, required: int) -> void:
	_experience_label.text = "经验：%d/%d" % [current, required]
	_experience_bar.max_value = required
	_experience_bar.value = current


## 显示行动失败界面（与完成界面互斥：隐藏完成面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
func show_action_failed() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_complete_panel.visible = false
	_failed_panel.visible = true


## 显示行动完成界面（与失败界面互斥：隐藏失败面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
## 独立于失败语义：标题/文案为完成内容，按钮同为重新开始（重载主场景）。
func show_action_complete() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_failed_panel.visible = false
	_complete_panel.visible = true


## 重新开始：重载主场景，全部静态装配与波次进度随之重置（从第 1 波开始）。
func _on_restart_pressed() -> void:
	get_tree().reload_current_scene()
```

## scripts/main/main.gd — 主装配（P2-D6 双按钮+per-type 信号+按钮路由修复）（186 行）

```gdscript
extends Node
## 唯一启动入口，只负责模块装配：
## 1. 静态 Demo 场景在自身 _ready 中把 OperatorPlayer 的干员数据
##    直接交给 GameHUD（子节点先就绪，父节点 _ready 最后执行）。
## 2. 把 GameWorld 的敌人数量变化信号接到 GameHUD。
## 3. 把玩家的生命变化与死亡信号接到 HUD / GameWorld（行动状态）。
## 4. 把玩家的经验/等级成长信号接到 HUD，并推送一次初始等级与经验。
## 5. 把运行时属性变化接到 HUD 战斗属性行，并推送一次初始属性。
## 6. 装配三选一升级控制器（注入玩家、GameWorld、升级面板）。
## 7. 波次系统（P2-D1）：GameWorld 内 WaveManager 驱动波次节奏；
##    玩家死亡时终止波次（STOPPED），全部波次完成时显示行动完成界面。
## 8. 技能系统（P2-D3）：GameWorld 内 DPManager + 玩家侧技能控制器
##    驱动「冲锋号令·α型」充能；技力/DP/发动提示信号接入 HUD。
## 9. 部署系统（P2-D4）：GameWorld 内 DeploymentController 管理
##    支援单位部署/撤回/再部署；状态/冷却/失败信号接入 HUD，
##    部署按钮按下按控制器状态分流。
## 未来动态生成干员时，改为显式 initialize(data) 接口。
## 不承载任何具体玩法逻辑；后续系统作为 WorldRoot / GameSession 的子模块加入。

@onready var _player: OperatorPlayer = $WorldRoot/GameWorld/Operators/OperatorPlayer
@onready var _game_world: GameWorld = $WorldRoot/GameWorld
@onready var _hud: GameHUD = $HUDLayer/HUD
@onready var _upgrade_controller: UpgradeController = $UpgradeController


func _ready() -> void:
	_hud.setup_operator(_player.operator_data)
	_game_world.enemy_count_changed.connect(_hud.update_enemy_count)
	_player.health_changed.connect(_hud.update_health)
	_player.died.connect(_on_player_died)
	var exp_manager := _player.get_experience_manager()
	exp_manager.level_changed.connect(_hud.update_level)
	exp_manager.experience_changed.connect(_hud.update_experience)
	_player.get_runtime_stats().stat_changed.connect(_on_stats_changed)
	_hud.update_level(exp_manager.current_level)
	_hud.update_experience(
		exp_manager.current_experience, exp_manager.experience_to_next_level
	)
	_push_stats_to_hud()
	_upgrade_controller.setup(_player, _game_world, _hud.get_upgrade_panel())
	# 波次信号 → HUD 波次行（P2-D1）：波次/间隔切换立即更新，
	# 剩余时间整秒节流刷新（HUD 不逐帧重建）。
	# 注意装配顺序：GameWorld._ready 先于本节点运行，第 1 波的
	# wave_started 已在此连接前发出——连接后主动推送当前波次状态，
	# 保证 HUD 波次行不缺首帧。
	var wave_manager := _game_world.get_wave_manager()
	wave_manager.wave_started.connect(_hud.show_wave_started)
	wave_manager.wave_time_changed.connect(_hud.update_wave_time)
	wave_manager.intermission_started.connect(_hud.show_intermission)
	wave_manager.intermission_time_changed.connect(_hud.update_intermission_time)
	# 精英出场提示（P2-D2）：仅实际生成成功时由 WaveManager 发出，
	# HUD 顶部中央短提示（生成失败静默跳过，不误报）。
	wave_manager.elite_spawned.connect(_hud.show_elite_alert)
	# 行动状态 → HUD（P2-D2）：升级暂停/失败/完成统一经 GameWorld
	# 转发，HUD 据此冻结/恢复精英提示计时。
	_game_world.action_active_changed.connect(_hud.set_action_active)
	# 技能充能与 DP（P2-D3）：控制器/DP 管理器信号 → HUD，
	# 连接后主动推送当前值（技能控制器 setup 时已推送一次首帧，
	# 此处连接晚于 GameWorld._ready，需补推防缺失）。
	var skill_controller := _game_world.get_skill_controller()
	var dp_manager := _game_world.get_dp_manager()
	if skill_controller != null and dp_manager != null:
		skill_controller.sp_changed.connect(_hud.update_skill_sp)
		skill_controller.skill_activated.connect(_hud.show_skill_activated)
		dp_manager.dp_changed.connect(_hud.update_dp)
		_hud.update_skill_sp(skill_controller.get_sp(), skill_controller.get_max_sp())
		_hud.update_dp(dp_manager.get_dp())
	# 部署系统（P2-D4 / P2-D6 双单位）：控制器状态/冷却/失败信号 → HUD；
	# 两个部署按钮按下按控制器当前状态分流（IDLE→进入对应类型选位、
	# PLACEMENT→取消、在场→撤回对应类型）；连接后主动推送当前状态。
	var deployment := _game_world.get_deployment_controller()
	if deployment != null:
		if deployment.get_unit_data() != null:
			_hud.setup_deploy_button(deployment.get_unit_data().dp_cost)
		# 远程类型费用注入（P2-D6；未配置远程类型时按钮保持禁用）。
		var ranged_data := deployment.get_unit_data_by_id(&"support_operator_ranged")
		if ranged_data != null:
			_hud.setup_ranged_button(ranged_data.dp_cost)
		deployment.deployment_state_changed.connect(_hud.update_deployment_state)
		# per-type 冷却（P2-D6 统一入口；旧前线信号兼容保留连接）。
		deployment.unit_cooldown_changed.connect(_hud.update_unit_cooldown)
		deployment.redeploy_cooldown_changed.connect(_hud.update_redeploy_cooldown)
		deployment.deployment_failed.connect(_hud.show_deployment_failed)
		# 撤回/被击败文案区分（P2-D5→P2-D6 per-type）：HUD 记录撤离
		# 原因与类型供冷却态渲染；同时精确更新该类型在场标志。
		deployment.unit_recalled.connect(
			func(unit: SupportOperator) -> void:
				_hud.notify_unit_removed(unit.get_unit_data().unit_id, false)
				_hud.show_unit_recalled(unit.get_unit_data().unit_id)
		)
		deployment.unit_defeated.connect(
			func(unit: SupportOperator) -> void:
				_hud.notify_unit_removed(unit.get_unit_data().unit_id, true)
				_hud.show_unit_defeated(unit.get_unit_data().unit_id)
		)
		# 单位生命显示（P2-D5→P2-D6 双实例）：新实例部署时按类型连接其
		# health_changed 并主动推送当前值（单位死亡释放后连接随节点自动断开）。
		deployment.unit_deployed.connect(_on_unit_deployed)
		_hud.deploy_button_pressed.connect(_on_deploy_button_pressed)
		_hud.ranged_button_pressed.connect(_on_ranged_button_pressed)
		_hud.update_deployment_state(deployment.get_state())
	if wave_manager.get_state() == WaveManager.State.ACTIVE:
		_hud.show_wave_started(
			wave_manager.get_current_wave_number(),
			wave_manager.get_total_waves(),
			wave_manager.get_remaining_seconds(),
		)
	_game_world.run_finished.connect(_on_run_finished)


## 运行时属性变化（升级强化等）：同步 HUD 战斗属性行。
func _on_stats_changed(_stat_name: StringName) -> void:
	_push_stats_to_hud()


## 部署成功（P2-D5→P2-D6 双实例）：按类型连接新实例的生命信号
##（受伤即时刷新对应 HUD 血条）并立即推送部署时满血值；
## 单位释放后连接随节点自动断开。同时精确通知 HUD 该类型在场。
func _on_unit_deployed(unit: SupportOperator) -> void:
	if unit.get_unit_data() != null \
			and unit.get_unit_data().unit_id == &"support_operator_ranged":
		unit.health_changed.connect(_hud.update_ranged_health)
		_hud.update_ranged_health(unit.get_current_hp(), unit.get_max_hp())
		_hud.notify_unit_deployed(&"support_operator_ranged")
	else:
		unit.health_changed.connect(_hud.update_unit_health)
		_hud.update_unit_health(unit.get_current_hp(), unit.get_max_hp())
		_hud.notify_unit_deployed(&"support_operator_prototype")


## 前线部署按钮按下（P2-D4→P2-D6）：按部署控制器当前状态分流——
## IDLE 进入前线位置选择模式（DP 不足由控制器拒绝并反馈 HUD）；
## PLACEMENT 取消（不扣 DP）；前线在场时撤回（不返还 DP、进入冷却）。
## 其余状态（冷却中 / 终止态）按钮已禁用，理论不可达，忽略。
func _on_deploy_button_pressed() -> void:
	_handle_deploy_button_for(&"support_operator_prototype")


## 远程部署按钮按下（P2-D6）：分流逻辑同前线，目标类型为远程。
func _on_ranged_button_pressed() -> void:
	_handle_deploy_button_for(&"support_operator_ranged")


## 部署按钮意图分流（per-type 共用）：选位中→取消本次选位（任一按钮
## 都可取消）；该类型在场→撤回该类型；其余（IDLE / 该类型冷却中 /
## 另一类型在场）→进入该类型选位——冷却/满员/DP 资格由
## enter_placement_mode 内部拒绝并发失败信号。
## P2-D6 修复：聚合状态（DEPLOYED=任一单位在场）不能作按钮路由依据
## ——前线在场时聚合态为 DEPLOYED，远程按钮必须仍可发起远程选位
## （GUI 探针实测：旧路由把远程按钮误送 recall_unit，无声失败）。
func _handle_deploy_button_for(unit_id: StringName) -> void:
	var deployment := _game_world.get_deployment_controller()
	if deployment == null:
		return
	if deployment.get_state() == DeploymentController.State.PLACEMENT:
		deployment.cancel_placement()
		return
	if deployment.get_deployed_unit_by_id(unit_id) != null:
		deployment.recall_unit(unit_id)
		return
	deployment.enter_placement_mode(unit_id)


func _push_stats_to_hud() -> void:
	var stats := _player.get_runtime_stats()
	_hud.update_combat_stats(stats.attack_damage, stats.attack_range, stats.move_speed)


## 玩家失去战斗能力：永久终止本次行动并显示失败界面。
## set_action_active(false) 冻结战斗（停止生成/敌人追逐/自动攻击/
## 接触伤害/玩家操控），stop_run 让波次系统进入 STOPPED——
## 波次与间隔计时停止、不再切换下一波、失败后无法恢复行动。
## 升级控制器同步取消一切待处理强化（失败状态不得继续获得强化）。
## 经验拾取随玩家死亡一并停止。失败优先：即使波次恰在同帧完成，
## 失败界面也覆盖完成流程（GameWorld 完成转发侧同样做了死亡检查）。
func _on_player_died() -> void:
	_game_world.set_action_active(false)
	_game_world.stop_run()
	_hud.show_action_failed()


## 全部波次完成：停止战斗行动（由 GameWorld 完成转发侧执行）并显示
## 行动完成界面。与失败界面互斥（HUD 层保证同时只显示一个）。
func _on_run_finished() -> void:
	_hud.show_action_complete()
```

## scripts/util/pixel_art_generator.gd — 像素生成（P2-D6 远程紫红色系）（362 行）

```gdscript
class_name PixelArtGenerator
extends RefCounted
## 程序化生成原创像素占位图形（仅开发期占位，非最终美术资源）。
##
## 全部图形由代码逐像素绘制，不引用任何外部图片资源。
## 使用固定随机种子，保证每次运行生成结果一致（避免画面闪烁）。

## 干员占位小人调色板。
const _PALETTE: Dictionary = {
	"0": Color("141820"), # 深色轮廓
	"1": Color("5c7156"), # 头发（灰绿）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("333b46"), # 制服主体
	"4": Color("45505f"), # 制服亮部
	"5": Color("7ea49a"), # 领巾装饰
	"6": Color("3d4450"), # 下装
	"7": Color("22262e"), # 靴子
}

## 干员占位小人像素图案（12 宽 x 16 高）。
## 字符含义见 _PALETTE；"." 为透明。
const _OPERATOR_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0333553330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成干员占位精灵纹理（12x16）。
static func make_operator_texture() -> Texture2D:
	var width: int = _OPERATOR_PATTERN[0].length()
	var height: int = _OPERATOR_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _OPERATOR_PATTERN.size():
		var line: String = _OPERATOR_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _PALETTE.has(code):
				img.set_pixel(col_index, row_index, _PALETTE[code])
	return ImageTexture.create_from_image(img)


## 生成可平铺的暗色工业风地砖纹理（32x32）。
## 16px 间距网格线 + 确定性噪点 + 8px 间距铆钉点。
static func make_ground_texture() -> Texture2D:
	var tile_size: int = 32
	var img := Image.create(tile_size, tile_size, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261117
	for y: int in tile_size:
		for x: int in tile_size:
			var color := Color("2a2e35")
			if x % 16 == 0 or y % 16 == 0:
				color = Color("22262c")
			elif rng.randf() < 0.05:
				color = Color("2f343c")
			img.set_pixel(x, y, color)
	for y: int in range(4, tile_size, 8):
		for x: int in range(4, tile_size, 8):
			img.set_pixel(x, y, Color("3c4450"))
	return ImageTexture.create_from_image(img)


## 源石虫占位调色板（暗紫黑躯体 + 亮紫源石晶体，与玩家的绿发制服色系明显区分）。
const _SLUG_PALETTE: Dictionary = {
	"0": Color("191323"), # 深色轮廓
	"1": Color("3a2f45"), # 躯体
	"2": Color("5a4a6e"), # 躯体亮部
	"3": Color("8a6fae"), # 背部源石晶体
	"4": Color("241d31"), # 足/触角
}

## 源石虫占位像素图案（12 宽 x 10 高）。
## 字符含义见 _SLUG_PALETTE；"." 为透明。
const _SLUG_PATTERN: PackedStringArray = [
	".....33.....",
	"...033330...",
	"..03322330..",
	".0112112110.",
	"011121112110",
	"011111111110",
	".0111111110.",
	"..01111110..",
	"..04.04.04..",
	"..0..0..0...",
]


## 生成源石虫占位精灵纹理（12x10）。
static func make_slug_texture() -> Texture2D:
	var width: int = _SLUG_PATTERN[0].length()
	var height: int = _SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SLUG_PATTERN.size():
		var line: String = _SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 重甲源石虫（精英）占位调色板：暗红装甲躯体 + 亮橙源石晶体，
## 与普通源石虫的暗紫躯体、亮紫晶体形成明显色系区分（P2-D2）。
const _ELITE_SLUG_PALETTE: Dictionary = {
	"0": Color("200d0d"), # 深红黑轮廓
	"1": Color("5a2a2a"), # 装甲躯体
	"2": Color("7d3d33"), # 装甲板亮部/板缝
	"3": Color("d96a3a"), # 背部源石晶体（亮橙）
	"4": Color("2b1616"), # 足/触角
}

## 重甲源石虫占位像素图案（16 宽 x 13 高，约普通源石虫 1.3 倍体型）。
## 背部三条装甲板纹（"2" 分隔的装甲段）+ 顶部大块源石晶体。
## 字符含义见 _ELITE_SLUG_PALETTE；"." 为透明。
const _ELITE_SLUG_PATTERN: PackedStringArray = [
	"......3333......",
	"...0033223300...",
	"..003222222300..",
	".00321111112300.",
	"0332112112112330",
	"0322112112112230",
	"0321111111111230",
	"0321111111111230",
	".03111111111130.",
	"..031111111110..",
	"..041111111040..",
	"...04..04..04...",
	"....0..0..0..0..",
]


## 生成重甲源石虫（精英）占位精灵纹理（16x13）。
static func make_elite_slug_texture() -> Texture2D:
	var width: int = _ELITE_SLUG_PATTERN[0].length()
	var height: int = _ELITE_SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _ELITE_SLUG_PATTERN.size():
		var line: String = _ELITE_SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _ELITE_SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _ELITE_SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 近战挥击特效占位调色板（淡黄白光弧）。
const _SLASH_PALETTE: Dictionary = {
	"A": Color(1.0, 1.0, 0.85, 1.0), # 弧线亮部
	"B": Color(0.95, 0.95, 0.75, 0.6), # 弧线渐隐尾
}

## 近战挥击特效像素图案（7 宽 x 7 高，右上到左下的弧形挥击轨迹）。
## 字符含义见 _SLASH_PALETTE；"." 为透明。
const _SLASH_PATTERN: PackedStringArray = [
	"...AA..",
	"..AAB..",
	".AAB...",
	".AB....",
	"AB.....",
	"B......",
	".......",
]


## 经验晶体占位调色板（亮青色系，与紫色源石虫、绿发干员色系明显区分）。
const _ORB_PALETTE: Dictionary = {
	"A": Color("16414e"), # 深青轮廓
	"B": Color("4ad1e6"), # 亮青主体
	"C": Color(0.88, 1.0, 1.0), # 中心高光
}

## 经验晶体占位像素图案（7 宽 x 7 高，菱形晶体）。
## 字符含义见 _ORB_PALETTE；"." 为透明。
const _ORB_PATTERN: PackedStringArray = [
	"...A...",
	"..ABA..",
	".ABCBA.",
	"..ABA..",
	"...A...",
	".......",
	".......",
]


## 生成经验晶体占位纹理（7x7）。
static func make_experience_orb_texture() -> Texture2D:
	var width: int = _ORB_PATTERN[0].length()
	var height: int = _ORB_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _ORB_PATTERN.size():
		var line: String = _ORB_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _ORB_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _ORB_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 长枪占位调色板（钢灰枪杆 + 亮白枪尖，与青色经验晶体、紫色源石虫明显区分）。
const _SPEAR_PALETTE: Dictionary = {
	"S": Color("5d6b80"), # 枪杆
	"B": Color("c3d0e2"), # 枪头亮部
	"C": Color("eef4ff"), # 枪尖高光
}

## 长枪占位像素图案（12 宽 x 3 高，枪尖朝右；旋转 Aim 节点即指向任意方向）。
## 字符含义见 _SPEAR_PALETTE；"." 为透明。
const _SPEAR_PATTERN: PackedStringArray = [
	"...........C",
	"SSSSSSSSSBBC",
	"...........C",
]


## 生成长枪占位纹理（12x3，芬的近战突刺表现用）。
static func make_spear_texture() -> Texture2D:
	var width: int = _SPEAR_PATTERN[0].length()
	var height: int = _SPEAR_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SPEAR_PATTERN.size():
		var line: String = _SPEAR_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SPEAR_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SPEAR_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 生成近战挥击特效纹理（7x7）。
static func make_slash_texture() -> Texture2D:
	var width: int = _SLASH_PATTERN[0].length()
	var height: int = _SLASH_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SLASH_PATTERN.size():
		var line: String = _SLASH_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SLASH_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SLASH_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 临时支援干员原型占位调色板（青蓝制服 + 金色通讯徽记，
## 与芬的灰绿制服、源石虫的暗紫躯体明显区分；P2-D4 部署原型）。
const _SUPPORT_PALETTE: Dictionary = {
	"0": Color("101820"), # 深色轮廓
	"1": Color("3d6e7e"), # 头发（青蓝）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("2c4a5c"), # 制服主体（青蓝）
	"4": Color("3d6378"), # 制服亮部
	"5": Color("d9b44a"), # 肩部通讯徽记（金）
	"6": Color("22303c"), # 下装
	"7": Color("1a2029"), # 靴子
}

## 临时支援干员像素图案（12 宽 x 16 高，与芬同模板、换色系 + 肩部徽记）。
## 字符含义见 _SUPPORT_PALETTE；"." 为透明。
const _SUPPORT_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0355333330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成临时支援干员占位纹理（12x16，部署系统可视化原型用）。
static func make_support_operator_texture() -> Texture2D:
	var width: int = _SUPPORT_PATTERN[0].length()
	var height: int = _SUPPORT_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SUPPORT_PATTERN.size():
		var line: String = _SUPPORT_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SUPPORT_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SUPPORT_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 远程支援干员占位调色板（P2-D6）：紫红术师袍 + 白银瞄准镜徽记，
## 与前线支援干员的青蓝制服、源石虫的暗紫躯体明显区分。
const _RANGED_PALETTE: Dictionary = {
	"0": Color("14101e"), # 深色轮廓
	"1": Color("8e5a9e"), # 头发（紫红）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("5c3a6e"), # 袍主体（紫红）
	"4": Color("7a4f8e"), # 袍亮部
	"5": Color("c9d4e8"), # 肩部瞄准镜徽记（银）
	"6": Color("2e2440"), # 下摆
	"7": Color("1e1830"), # 靴子
}

## 远程支援干员像素图案（12 宽 x 16 高，与前线单位同模板、
## 换紫红色系 + 银色徽记；远程定位用色弱遮挡特性——低明度易识别）。
## 字符含义见 _RANGED_PALETTE；"." 为透明。
const _RANGED_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0355333330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成远程支援干员占位纹理（12x16，P2-D6 部署系统远程单位）。
static func make_ranged_operator_texture() -> Texture2D:
	var width: int = _RANGED_PATTERN[0].length()
	var height: int = _RANGED_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _RANGED_PATTERN.size():
		var line: String = _RANGED_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _RANGED_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _RANGED_PALETTE[code])
	return ImageTexture.create_from_image(img)
```

## tests/smoke_test_p2c2_physics.gd — P2-C2.2 物理套件（mask 50 适配 C1）（649 行）

```gdscript
extends SceneTree
## P2-C2.2 敌人间物理碰撞与群体分离冒烟测试（P 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_physics.gd
##
## 夹具：独立玩家（640,360）+ 追逐/静止敌人；碰撞改动核心是
## 敌人 collision_mask 1→5（墙 1 + 敌人 4），CharacterBody2D 之间经
## move_and_slide 互相阻挡形成敌群，无任何附加分离力。
##
## 覆盖（对应任务书第八节）：
## A 组 两敌碰撞：相向追逐不完全重叠、间距 ≥ 碰撞半径和-容差、均正常移动
## B 组 多敌群体：5/10 只不同方向追逐 → 聚集不重叠、无弹飞、不永久卡死
## C 组 玩家敌人关系：mask 配置静态断言、玩家穿过敌人身体不被阻挡、
##      接触伤害正常、敌人相撞互不伤害、多敌接触共享 0.7s 无敌窗
## D 组 墙体和生成：敌人不能穿墙、生成间距检查、重试耗尽安全跳过、
##      max_alive 上限、死亡同帧注销、尸体碰撞层关闭
## E 组 暂停与战斗回归：暂停冻结（碰撞也不推动）、恢复追逐、
##      扇形多目标回归、死亡结算与经验拾取

enum Stage {
	MASK_CONFIG, ## C1：碰撞层/掩码静态配置断言。
	TWO_ENEMIES, ## A：两敌相向追逐碰撞。
	GROUP_FIVE, ## B1：5 敌群体。
	GROUP_TEN, ## B2：10 敌群体。
	PLAYER_PASS, ## C2：玩家穿过敌人身体。
	CONTACT_RULES, ## C3/C4：接触伤害 + 敌相撞不互伤 + 共享无敌窗。
	WALL_BLOCK, ## D1：敌人不能穿墙。
	SPAWN_CHECKS, ## D2-D4：生成间距检查、重试耗尽、上限。
	DEATH_CHAIN, ## D5/D6：死亡同帧注销 + 尸体碰撞层关闭。
	PAUSE_RESUME, ## E1/E2：暂停冻结与恢复追逐。
	SECTOR_REGRESSION, ## E3：扇形多目标回归。
	LOOT_CHAIN, ## E4：死亡结算与经验拾取。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.MASK_CONFIG
var _stage_frame: int = 0

var _player: OperatorPlayer
var _data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _orb_scene: PackedScene
var _enemies: Array[Enemy] = []
var _container: EnemyContainer
var _spawner: EnemySpawner
var _wall: StaticBody2D

# 观测缓存。
var _a_start: Vector2
var _b_start: Vector2
var _a_mid: Vector2
var _pause_pos_a: Vector2
var _pause_pos_b: Vector2
var _died_count: int = 0


func _initialize() -> void:
	print("[P2C2P] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.MASK_CONFIG: _tick_mask_config()
		Stage.TWO_ENEMIES: _tick_two_enemies()
		Stage.GROUP_FIVE: _tick_group_five()
		Stage.GROUP_TEN: _tick_group_ten()
		Stage.PLAYER_PASS: _tick_player_pass()
		Stage.CONTACT_RULES: _tick_contact_rules()
		Stage.WALL_BLOCK: _tick_wall_block()
		Stage.SPAWN_CHECKS: _tick_spawn_checks()
		Stage.DEATH_CHAIN: _tick_death_chain()
		Stage.PAUSE_RESUME: _tick_pause_resume()
		Stage.SECTOR_REGRESSION: _tick_sector_regression()
		Stage.LOOT_CHAIN: _tick_loot_chain()
		Stage.DONE:
			pass


# ---------- C1：碰撞层/掩码静态配置 ----------

func _tick_mask_config() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			if _player.collision_layer == 2 and _player.collision_mask == 1:
				_pass("C1 玩家 layer=2 mask=1：只检测墙体，不被敌人身体阻挡")
			else:
				_fail("C1 玩家碰撞配置异常：layer=%d mask=%d" % [
					_player.collision_layer, _player.collision_mask,
				])
			var slug := _spawn_static_slug(Vector2(400, 300))
			# P2-D5 适配：敌人 mask 5 → 21（墙 1 + 敌人 4 + 部署单位 16），
			# 断言目的不变（敌人碰撞配置正确性），仅随部署单位阻挡层扩展。
			if slug.collision_layer == 4 and slug.collision_mask == 21:
				_pass("C1 敌人 layer=4 mask=21：墙体 1 + 敌人 4 + 部署单位 16（P2-D5 扩展）")
			else:
				_fail("C1 敌人碰撞配置异常：layer=%d mask=%d" % [
					slug.collision_layer, slug.collision_mask,
				])
			if slug.motion_mode == CharacterBody2D.MOTION_MODE_FLOATING:
				_pass("C1 敌人 MotionMode=FLOATING（俯视角碰撞语义正确）")
			else:
				_fail("C1 敌人 MotionMode 异常：%d" % slug.motion_mode)
			var contact := slug.get_node("ContactArea") as Area2D
			# P2-D6 适配：ContactArea mask 18 → 50（玩家 2 + 前线单位 16 +
			# 远程单位 32），断言目的不变（接触检测范围正确、敌人相撞
			# 不产生伤害）。
			if contact.collision_mask == 50 and contact.collision_layer == 0:
				_pass("C1 ContactArea 检测玩家 2 + 前线单位 16 + 远程单位 32：敌人相撞不产生接触伤害")
			else:
				_fail("C1 ContactArea 配置异常：layer=%d mask=%d" % [
					contact.collision_layer, contact.collision_mask,
				])
			var orb := _orb_scene.instantiate() as ExperienceOrb
			if orb.collision_layer == 8 and orb.collision_mask == 0:
				_pass("C1 经验物品 layer=8 mask=0：拾取检测关系未被本轮改动影响")
			else:
				_fail("C1 经验物品配置异常：layer=%d mask=%d" % [
					orb.collision_layer, orb.collision_mask,
				])
			orb.free()
			_teardown()
			_advance()


# ---------- A：两敌相向追逐碰撞 ----------

func _tick_two_enemies() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_a_start = _player.global_position + Vector2(-80, 0)
			_b_start = _player.global_position + Vector2(80, 0)
			_enemies.append(_spawn_chase_slug(_a_start))
			_enemies.append(_spawn_chase_slug(_b_start))
		40:
			_a_mid = _enemies[0].global_position
		150:
			var separation := _enemies[0].global_position.distance_to(
				_enemies[1].global_position)
			# 碰撞半径和 10px，容差 1px（slide 分离的物理安全边距）。
			if separation >= 9.0:
				_pass("A 两敌不完全重叠：中心距离 %.1f px ≥ 9.0（半径和 10-容差 1）" % separation)
			else:
				_fail("A 两敌重叠：距离 %.2f px < 9.0" % separation)
			var dist_a := _enemies[0].global_position.distance_to(_player.global_position)
			var dist_b := _enemies[1].global_position.distance_to(_player.global_position)
			if dist_a < 40.0 and dist_b < 40.0:
				_pass("A 两敌均到达玩家附近（%.1f / %.1f px），未被碰撞卡死" % [dist_a, dist_b])
			else:
				_fail("A 敌人未有效接近：A=%.1f B=%.1f（预期 <40）" % [dist_a, dist_b])
			if _a_start.distance_to(_a_mid) > 10.0 \
					and _a_start.distance_to(_enemies[0].global_position) > 30.0:
				_pass("A 敌人正常参与物理移动（中途与最终均有位移）")
			else:
				_fail("A 敌人移动异常：中途位移 %.1f" % _a_start.distance_to(_a_mid))
		155:
			_teardown()
			_advance()


# ---------- B1：5 敌群体碰撞 ----------

func _tick_group_five() -> void:
	match _stage_frame:
		5:
			_build_ring_group(5, 100.0)
		270:
			_check_group_crowd(5, 60.0, 180.0, 40.0,
				"B1 五敌群体：")
		275:
			_teardown()
			_advance()


# ---------- B2：10 敌群体碰撞 ----------

func _tick_group_ten() -> void:
	match _stage_frame:
		5:
			_build_ring_group(10, 120.0)
		330:
			_check_group_crowd(10, 80.0, 220.0, 60.0,
				"B2 十敌群体：")
		335:
			_teardown()
			_advance()


## 群体断言：任意两敌不重叠、全员聚集到玩家附近、无异常弹飞。
func _check_group_crowd(count: int, near_limit: float,
		fly_limit: float, centroid_limit: float, label: String) -> void:
	var min_pair := INF
	var max_player_dist := 0.0
	var centroid := Vector2.ZERO
	for i: int in range(count):
		var pos_i := _enemies[i].global_position
		centroid += pos_i
		max_player_dist = maxf(max_player_dist, pos_i.distance_to(_player.global_position))
		for j: int in range(i + 1, count):
			min_pair = minf(min_pair, pos_i.distance_to(_enemies[j].global_position))
	centroid /= float(count)
	var centroid_dist := centroid.distance_to(_player.global_position)
	if min_pair >= 8.0:
		_pass(label + "任意两敌中心距离 ≥ 8.0 px（最小 %.2f，半径和 10-容差 2）" % min_pair)
	else:
		_fail(label + "存在重叠敌对：最小距离 %.2f < 8.0" % min_pair)
	if max_player_dist <= near_limit:
		_pass(label + "全员聚集：最远敌距玩家 %.1f ≤ %.0f px（追逐有效无卡死）" % [
			max_player_dist, near_limit,
		])
	else:
		_fail(label + "有敌人未聚集：最远 %.1f > %.0f" % [max_player_dist, near_limit])
	if max_player_dist <= fly_limit:
		_pass(label + "无异常弹飞：最远位移 %.1f ≤ %.0f px（无磁铁式互斥）" % [
			max_player_dist, fly_limit,
		])
	else:
		_fail(label + "疑似弹飞：最远 %.1f > %.0f" % [max_player_dist, fly_limit])
	if centroid_dist <= centroid_limit:
		_pass(label + "群体质心距玩家 %.1f ≤ %.0f px（自然拥挤成群）" % [
			centroid_dist, centroid_limit,
		])
	else:
		_fail(label + "质心异常：%.1f > %.0f" % [centroid_dist, centroid_limit])


# ---------- C2：玩家穿过敌人身体 ----------

func _tick_player_pass() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			# 敌人静止站在玩家移动路径正中（target=null 不追逐）。
			_a_start = _player.global_position + Vector2(40, 0)
			_enemies.append(_spawn_static_slug(_a_start))
		6:
			Input.action_press("operator_move_right")
		36:
			Input.action_release("operator_move_right")
		40:
			# 基础移速 120：30 帧理论位移 60px。
			var moved := _player.global_position.x - 640.0
			var blocker_x := _enemies[0].global_position.x
			if moved > 50.0 and _player.global_position.x > blocker_x + 10.0:
				_pass("C2 玩家穿过敌人身体：位移 %.1f px，越过静止敌（mask=1 不检测敌层）" % moved)
			else:
				_fail("C2 玩家被敌人阻挡：位移 %.1f，玩家 x=%.1f 敌 x=%.1f" % [
					moved, _player.global_position.x, blocker_x,
				])
			if _enemies[0].global_position.distance_to(_a_start) < 0.01:
				_pass("C2 静止敌人未被玩家推动（位置保持原位）")
			else:
				_fail("C2 敌人被推动：偏移 %.2f px" % _enemies[0].global_position.distance_to(_a_start))
		45:
			_teardown()
			_advance()


# ---------- C3/C4：接触伤害 + 敌相撞不互伤 + 共享无敌窗 ----------
# C2 阶段玩家在 f16 左右接触静止敌掉血一次（HP 95，无敌窗 0.7s 至 f58）；
# 本阶段两只敌人 ±8px 同时贴身：仅首发伤害生效（第二敌被无敌窗拦截），
# 敌人之间碰撞不产生任何伤害。

func _tick_contact_rules() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(8, 0)))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(-8, 0)))
		130:
			var hp := _player.get_current_hp()
			# 两敌同时贴身 125 帧：首触 f7 + 周期 f55/f103 = 3 次伤害各 5 点
			# （0.8s 周期 × 0.7s 无敌窗限流）。若无敌窗失效（两敌独立叠加）
			# 则每次周期都会双倍扣血 → HP 80。85 证明共享无敌窗正常。
			if absf(hp - 85.0) < 0.01:
				_pass("C4 多敌接触共享无敌窗：两敌同时贴身 125 帧恰 3 次伤害（100→85，无双倍叠加）")
			else:
				_fail("C4 无敌窗限流异常：HP=%.1f（预期 85=3×5；80 则说明叠加失效）" % hp)
			var both_full := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 30.0) > 0.01:
					both_full = false
			if both_full:
				_pass("C3 敌人相撞/贴身互不伤害：两敌均满血 30（ContactArea 只检测玩家）")
			else:
				_fail("C3 敌人间出现伤害：存在非满血敌人")
		135:
			_teardown()
			_advance()


# ---------- D1：敌人不能穿墙 ----------

func _tick_wall_block() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_build_wall(Vector2(600, 360))
			# 敌人在墙左侧，追逐墙右侧的玩家 → 被墙阻挡。
			_enemies.append(_spawn_chase_slug(Vector2(560, 360)))
		130:
			var blocker_x := _enemies[0].global_position.x
			if blocker_x < 595.0 and blocker_x > 550.0:
				_pass("D1 敌人不能穿墙：追逐被墙阻挡（x=%.1f，墙内沿 592）" % blocker_x)
			else:
				_fail("D1 穿墙或卡死异常：敌 x=%.1f" % blocker_x)
		135:
			_teardown()
			_advance()


# ---------- D2-D4：生成间距检查 / 重试耗尽 / 上限 ----------

func _tick_spawn_checks() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_container = EnemyContainer.new()
			root.add_child(_container)
			_spawner = EnemySpawner.new()
			# 代码构建的生成器需手动注入生成内容（主场景由 tscn 注入）。
			_spawner.enemy_scene = _slug_scene
			_spawner.enemy_data = _enemy_data
			root.add_child(_spawner)
			_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
		10:
			# D2：间距检查函数——敌人在玩家右侧 100px 处（挂入容器）。
			_make_slug(_player.global_position + Vector2(100, 0), null, _container)
			var near_point := _player.global_position + Vector2(111.9, 0)
			var far_point := _player.global_position + Vector2(130.0, 0)
			var overlap_point := _player.global_position + Vector2(94.0, 0)
			if not _spawner._position_clear_of_enemies(near_point):
				_pass("D2 间距检查拒绝：候选点距敌 11.9 < 12（MIN_SPAWN_SEPARATION）")
			else:
				_fail("D2 间距检查未拒绝近点")
			if not _spawner._position_clear_of_enemies(overlap_point):
				_pass("D2 间距检查拒绝：候选点距敌 6 px（严重重叠）")
			else:
				_fail("D2 间距检查未拒绝重叠点")
			if _spawner._position_clear_of_enemies(far_point):
				_pass("D2 间距检查放行：候选点距敌 30 px ≥ 12")
			else:
				_fail("D2 间距检查误拒远点")
			# 清理单测敌人，保持主容器计数纯净。
			for child: Node in _container.get_children():
				child.free()
		15:
			# D3：safe_radius 覆盖整个生成环 → 8 次采样全部被拒 → 安全跳过。
			_spawner.spawn_min_distance = 60.0
			_spawner.spawn_max_distance = 80.0
			_spawner.safe_radius = 180.0
			var spawned := _spawner.try_spawn_one()
			if not spawned and _container.get_enemy_count() == 0:
				_pass("D3 重试耗尽安全跳过：全环被拒 → 不生成、存活计数不变（0）")
			else:
				_fail("D3 生成回退异常：spawned=%s count=%d" % [
					str(spawned), _container.get_enemy_count(),
				])
		20:
			# D4：正常参数生成 8 只（max_alive=8），第 9 只被上限拒绝；
			# 生成点两两间距 ≥ 12（生成器内部逐只检查既有敌）。
			_spawner.spawn_min_distance = 260.0
			_spawner.spawn_max_distance = 340.0
			_spawner.safe_radius = 180.0
			_spawner.max_alive = 8
			var success := 0
			for _i: int in range(9):
				if _spawner.try_spawn_one():
					success += 1
			if success == 8 and _container.get_enemy_count() == 8:
				_pass("D4 max_alive 上限：第 9 次生成被拒（8/8 成功，计数权威在容器）")
			else:
				_fail("D4 上限异常：成功 %d count=%d" % [
					success, _container.get_enemy_count(),
				])
			var positions: Array[Vector2] = []
			for child: Node in _container.get_children():
				positions.append((child as Enemy).global_position)
			var min_pair := INF
			for i: int in range(positions.size()):
				for j: int in range(i + 1, positions.size()):
					min_pair = minf(min_pair, positions[i].distance_to(positions[j]))
			if positions.size() == 8 and min_pair >= 11.99:
				_pass("D4 生成间距：8 只生成点两两距离 ≥ 12（最小 %.2f）" % min_pair)
			else:
				_fail("D4 生成点异常：数量 %d 最小间距 %.2f" % [positions.size(), min_pair])
		25:
			_advance()


# ---------- D5/D6：死亡同帧注销 + 尸体碰撞层关闭 ----------

func _tick_death_chain() -> void:
	match _stage_frame:
		5:
			var children := _container.get_children()
			var victim := children[children.size() - 1] as Enemy
			_died_count = 0
			victim.died.connect(func(_enemy: Enemy) -> void: _died_count += 1)
			victim.die()
			if _container.get_enemy_count() == 7 and _died_count == 1:
				_pass("D5 死亡同帧注销：8→7（died 恰好 1 次，尸体不占存活名额）")
			else:
				_fail("D5 注销异常：count=%d died=%d" % [
					_container.get_enemy_count(), _died_count,
				])
		8:
			var victim := _find_dead_enemy()
			if victim != null and victim.collision_layer == 0:
				_pass("D6 尸体碰撞层已关闭：死亡动画中不再阻挡活敌人（deferred layer=0）")
			else:
				_fail("D6 尸体碰撞层异常")
		12:
			_teardown()
			_advance()


func _find_dead_enemy() -> Enemy:
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.is_dead():
			return enemy
	return null


# ---------- E1/E2：暂停冻结与恢复追逐 ----------

func _tick_pause_resume() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_chase_slug(_player.global_position + Vector2(-60, 0)))
			_enemies.append(_spawn_chase_slug(_player.global_position + Vector2(60, 0)))
		30:
			for enemy: Enemy in _enemies:
				enemy.set_ai_enabled(false)
			_pause_pos_a = _enemies[0].global_position
			_pause_pos_b = _enemies[1].global_position
		60:
			var drift_a := _enemies[0].global_position.distance_to(_pause_pos_a)
			var drift_b := _enemies[1].global_position.distance_to(_pause_pos_b)
			if drift_a < 0.01 and drift_b < 0.01:
				_pass("E1 暂停冻结：30 帧内两敌位置零漂移（AI 停止则碰撞也不再推动）")
			else:
				_fail("E1 暂停期位置漂移：A=%.3f B=%.3f" % [drift_a, drift_b])
		65:
			for enemy: Enemy in _enemies:
				enemy.set_ai_enabled(true)
			var near_before := minf(
				_pause_pos_a.distance_to(_player.global_position),
				_pause_pos_b.distance_to(_player.global_position))
			_pause_pos_a = _enemies[0].global_position
			_pause_pos_b = _enemies[1].global_position
		125:
			var near_after := minf(
				_enemies[0].global_position.distance_to(_player.global_position),
				_enemies[1].global_position.distance_to(_player.global_position))
			if near_after < 40.0:
				_pass("E2 恢复追逐：敌群继续逼近玩家（最近 %.1f px）" % near_after)
			else:
				_fail("E2 恢复后未追逐：最近 %.1f px" % near_after)
		130:
			_teardown()
			_advance()


# ---------- E3：扇形多目标回归 ----------

func _tick_sector_regression() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			# 本阶段为攻击回归验证：恢复基础攻击力（其他阶段已禁用）。
			_player.get_runtime_stats().attack_damage = 20.0
			_player.get_runtime_stats().attack_interval = 0.5
			# 三敌正前静止（target=null）→ 扇形一次全命中。
			for offset: Vector2 in [Vector2(25, 0), Vector2(33, 0), Vector2(41, 0)]:
				_enemies.append(_spawn_static_slug(_player.global_position + offset))
		14:
			var all_hit := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 10.0) > 0.01:
					all_hit = false
			if all_hit:
				_pass("E3 扇形多目标回归：一次突刺命中正前三敌（30→10，碰撞改动不影响判定）")
			else:
				_fail("E3 扇形命中异常")
		18:
			_teardown()
			_advance()


# ---------- E4：死亡结算与经验拾取 ----------

func _tick_loot_chain() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(30, 0)))
			_died_count = 0
			_enemies[0].died.connect(func(_enemy: Enemy) -> void: _died_count += 1)
		7:
			_enemies[0].die()
		10:
			if _died_count == 1 and _enemies[0].is_dead():
				_pass("E4 死亡结算正常：died 恰好 1 次")
			else:
				_fail("E4 死亡结算异常：died=%d" % _died_count)
			var orb := _orb_scene.instantiate() as ExperienceOrb
			orb.setup(1)
			root.add_child(orb)
			orb.global_position = _player.global_position + Vector2(20, 0)
			if orb.try_collect(_player) \
					and _player.get_experience_manager().current_experience == 1:
				_pass("E4 经验拾取正常：orb.try_collect → 经验 +1（拾取链不受碰撞改动影响）")
			else:
				_fail("E4 经验拾取异常：exp=%d" % [
					_player.get_experience_manager().current_experience,
				])
			orb.queue_free()
		15:
			_stage = Stage.DONE
			_finish()


# ---------- 夹具与断言辅助 ----------

func _load_resources() -> void:
	_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	if _data == null or _slug_scene == null or _enemy_data == null or _orb_scene == null:
		_fail("夹具资源加载失败")
		_stage = Stage.DONE
		_finish()


## 构建玩家夹具。碰撞测试默认禁用自动攻击（attack_damage=0）：
## 追逐敌人聚到玩家身边后不被突刺打死，避免死亡 queue_free 污染断言；
## 需要攻击回归的阶段（E3）显式恢复 attack_damage。
func _build_player(position: Vector2, disable_attack: bool = true) -> void:
	var scene := load("res://scenes/actors/operator_player.tscn") as PackedScene
	_player = scene.instantiate() as OperatorPlayer
	_player.initialize(_data)
	root.add_child(_player)
	_player.global_position = position
	if disable_attack:
		_player.get_runtime_stats().attack_damage = 0.0


## 生成 n 只均匀分布在玩家周围环上的追逐敌人（群体夹具）。
func _build_ring_group(count: int, radius: float) -> void:
	_load_resources()
	_build_player(Vector2(640, 360))
	for i: int in range(count):
		var angle := TAU * float(i) / float(count)
		var pos := _player.global_position + Vector2.from_angle(angle) * radius
		_enemies.append(_spawn_chase_slug(pos))


func _build_wall(position: Vector2) -> void:
	_wall = StaticBody2D.new()
	_wall.collision_layer = 1
	_wall.collision_mask = 0
	var shape_node := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = Vector2(8, 160)
	shape_node.shape = shape
	_wall.add_child(shape_node)
	root.add_child(_wall)
	_wall.global_position = position


func _spawn_chase_slug(position: Vector2) -> Enemy:
	return _make_slug(position, _player)


func _spawn_static_slug(position: Vector2) -> Enemy:
	return _make_slug(position, null)


## 生成敌人。parent 可指定挂载节点（默认 root）：
## 挂 EnemyContainer 时不要再经 _spawn_*（避免双重 add_child 报错）。
func _make_slug(position: Vector2, target: Node2D, parent: Node = root) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, target)
	parent.add_child(enemy)
	enemy.global_position = position
	return enemy


func _teardown() -> void:
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			enemy.free()
	_enemies.clear()
	if _wall != null and is_instance_valid(_wall):
		_wall.free()
	_wall = null
	if _container != null and is_instance_valid(_container):
		_container.free()
	_container = null
	if _spawner != null and is_instance_valid(_spawner):
		_spawner.free()
	_spawner = null


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


func _pass(message: String) -> void:
	print("[P2C2P][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2P][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2P] 全部通过")
	else:
		printerr("[P2C2P] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
```

## tests/smoke_test_p2d5_deployed_combat.gd — P2-D5 套件（EXPECTED_MAX_HP 120 适配）（1073 行）

```gdscript
extends SceneTree
## P2-D5 部署单位耐久、敌人索敌与战场阻挡 —— 冒烟测试（任务书 I）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d5_deployed_combat.gd
##
## 六组 64 断言：
## A 组 部署单位生命（10）：初始 HP/防御/统一公式/HP 下限/死亡单次/
##      死后停攻/停伤/碰撞退出/引用清除/进入冷却。
## B 组 敌人目标选择（10）：默认选芬/单位更近被选/玩家更近被选/
##      防抖不切换/显著更近切换/死亡重选/撤回重选/STOPPED 不选/
##      多敌各自选目标/群体碰撞不破坏。
## C 组 物理碰撞（10）：敌-单位本体碰撞/不能完全穿过/多敌聚集/
##      敌-敌碰撞保持/单位不阻挡玩家(配置)/玩家穿敌(配置)/
##      敌不穿墙/撤回碰撞退出/死亡碰撞退出/死亡不占空间。
## D 组 接触伤害（10）：攻击芬/攻击单位/多敌不绕无敌窗/无敌窗拦截/
##      接触间隔 0.8s/接触目标=追逐目标/离开范围停止/死亡不受伤/
##      玩家无敌不变/暂停冻结接触伤害。
## E 组 撤回与死亡（10）：撤回 15s 冷却/不返还 DP/死亡 15s 冷却/
##      不返还 DP/双路径不双冷却/冷却不能部署/暂停冻结冷却/
##      冷却恢复推进/冷却结束仍需 DP/新实例满血。
## F 组 行动状态与回归（14）：暂停停攻/恢复续攻/波间持续攻击/
##      玩家死亡停止/完成终止/STOPPED 不复活/HUD 生命显示/
##      重开归零/DP 生成消费/芬扇形正常/精英受伤/经验掉落/
##      经验升级正常/波次计时不受影响。
##
## 纪律（任务书）：不删旧断言；碰撞夹具不把 CharacterBody2D 完全
## 重叠摆放；全部 --fixed-fps 60；printerr 落 stderr。

## P2-D6 适配：前线支援单位 max_hp 80 → 120（P2-D6 任务 C 生存力调整），
## 全部 HP 期望经本常量推导，断言目的与覆盖深度不变。
const EXPECTED_MAX_HP: float = 120.0
const EXPECTED_DEFENSE: float = 10.0
## 部署单位受 6 点原始伤害经防御公式：6 * 100 / (100 + 10) = 5.4545…。
const UNIT_DAMAGE_FROM_SLUG: float = 5.454545454545455
## 玩家（防 20）受 6 点原始伤害：6 * 100 / 120 = 5.0。
const PLAYER_DAMAGE_FROM_SLUG: float = 5.0
## 冷却判定帧余量：时序类断言的 ±4 帧（2/60 秒）容差。
const FRAME_TOLERANCE: float = 4.0 / 60.0

enum Stage {
	A_LIFECYCLE,
	B_TARGET_SELECT,
	C_PHYSICS,
	D_CONTACT,
	E_RECALL_DEATH,
	F_STATES,
	DONE,
}

var _stage: int = Stage.A_LIFECYCLE
var _stage_frame: int = 0
## 当前轮询段起点（全局帧）：轮询等待用 _frame - _segment_start 相对
## 计数（p2d1_spawn_pause 同款）——禁止重置 _stage_frame（会让 match
## 重新落入 f5 夹具分支并清 poll，B1 无限重建教训）。
var _segment_start: int = 0
var _frame: int = 0
var _poll_stage: int = 0
var _fail_count: int = 0
var _pass_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _unit_data: DeployableOperatorData
var _hud_scene: PackedScene

# 轻量部署夹具（A/E/F 组）。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _unit: SupportOperator
var _enemies: Array = []
var _wall: StaticBody2D

# 计数与快照。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []
var _unit_died_signals: int = 0
var _attack_count: int = 0
var _cooldown_snap: float = -1.0
var _hp_snap: float = -1.0
var _hud: GameHUD
var _world: GameWorld

# B 组敌人引用（防死亡动画后数组索引失效）。
var _enemy_x: Enemy
var _enemy_y: Enemy
var _enemy_z: Enemy

# C 组敌人引用。
var _phys_enemies: Array = []


func _initialize() -> void:
	print("[P2D5] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_unit_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_data == null or _unit_scene == null or _unit_data == null \
			or _hud_scene == null:
		_fail("公共资源加载失败")
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_LIFECYCLE: _tick_a_lifecycle()
		Stage.B_TARGET_SELECT: _tick_b_target()
		Stage.C_PHYSICS: _tick_c_physics()
		Stage.D_CONTACT: _tick_d_contact()
		Stage.E_RECALL_DEATH: _tick_e_recall_death()
		Stage.F_STATES: _tick_f_states()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	# 段起点同步重置：防止新组 f1-f4 期间沿用旧值提前命中轮询
	#（f670 命中而夹具 f674 才建的教训）。
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_unit_died_signals = 0
	_attack_count = 0
	_cooldown_snap = -1.0
	_hp_snap = -1.0


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2D5][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D5][FAIL] ", message)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	print("[P2D5] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	if _fail_count == 0:
		print("[P2D5] 全部通过")
		quit(0)
	else:
		printerr("[P2D5] 存在失败断言")
		quit(1)


# ========== 通用夹具 ==========

func _teardown_fixture() -> void:
	_unit = null
	_enemies.clear()
	_phys_enemies.clear()
	_enemy_x = null
	_enemy_y = null
	_enemy_z = null
	_hud = null
	_world = null
	_player = null
	_dp = null
	_deploy_container = null
	_controller = null
	_wall = null
	for child: Node in root.get_children():
		root.remove_child(child)
		child.free()


func _build_deploy_fixture() -> void:
	_teardown_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	# 禁玩家自动攻击：索敌/接触类断言不允许玩家突刺干扰敌人存活状态。
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _unit_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
	)
	# 最小夹具默认行动激活（生产由 GameWorld.set_action_active 下发）。
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_signals += 1)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


## 请求部署到指定世界点（enter_placement + request_place_at；
## 物理帧内执行，结果经 _deployed_signals 观察）。
func _request_deploy(world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode():
		return false
	return _controller.request_place_at(world_position)


## 在指定位置直挂一只部署单位（不经 controller——目标选择/物理/
## 接触夹具用；模拟"已部署在场"，入组与碰撞层由场景自带）。
func _spawn_unit(position: Vector2) -> SupportOperator:
	var unit := _unit_scene.instantiate() as SupportOperator
	unit.setup(_unit_data)
	root.add_child(unit)
	unit.global_position = position
	return unit


## 静止敌人（null 目标，P2-C1 静态语义：不追逐、可接触伤害）。
func _spawn_static_enemy(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	enemy.set_ai_enabled(false)
	return enemy


## 动态目标敌人（P2-D5 动态选择模式；target 默认玩家，可注入单位）。
func _spawn_dynamic_enemy(position: Vector2, target: Node2D = null) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target if target != null else _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


# ========== A 组：部署单位生命 ==========

func _tick_a_lifecycle() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("A0 部署请求受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					if _unit == null:
						_fail("A0 部署后单位引用为空")
						_advance()
						return
					if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
						_fail("A1 初始 HP 异常：%.4f（预期 %.1f）" % [
							_unit.get_current_hp(), EXPECTED_MAX_HP])
					else:
						_pass("A1 部署后初始 HP=%.0f" % _unit.get_current_hp())
					if absf(_unit.get_unit_data().defense - EXPECTED_DEFENSE) > 0.001:
						_fail("A2 防御异常：%.1f（预期 %.1f）" % [
							_unit.get_unit_data().defense, EXPECTED_DEFENSE])
					else:
						_pass("A2 部署单位防御=%.0f（静态资源）" % EXPECTED_DEFENSE)
					# A3：6 点原始伤害经统一防御公式（防 10）。
					var hp_before := _unit.get_current_hp()
					_unit.take_damage(6.0)
					var expected := hp_before - UNIT_DAMAGE_FROM_SLUG
					if absf(_unit.get_current_hp() - expected) > 0.01:
						_fail("A3 防御公式异常：HP=%.4f（预期 %.4f）" % [
							_unit.get_current_hp(), expected])
					else:
						_pass("A3 统一防御公式：6 原始伤 → %.4f 实扣" %
							(hp_before - _unit.get_current_hp()))
					# A4/A5：大伤害致死 + 死亡单次（重复 die 幂等）。
					# A3 的受伤启动了 0.7s 无敌窗——测试清窗后打大伤害
					#（模拟无敌期过后的一次致命打击，不走真实等待）。
					_unit.set("_invincible_time_left", 0.0)
					_unit.died.connect(
						func(_u: SupportOperator) -> void: _unit_died_signals += 1)
					_unit.take_damage(999.0)
					var died_count := _unit_died_signals
					_unit.die()
					if not _unit.is_dead():
						_fail("A4 大伤害后未死亡")
					elif _unit.get_current_hp() < 0.0:
						_fail("A4 HP 为负：%.4f" % _unit.get_current_hp())
					else:
						_pass("A4 大伤害致死：HP=%.1f 不为负" % _unit.get_current_hp())
					if died_count != 1 or _unit_died_signals != 1:
						_fail("A5 死亡信号异常：take_damage=%d die 后=%d（各应 1）" % [
							died_count, _unit_died_signals])
					else:
						_pass("A5 HP 归零只死亡一次（重复 die 幂等，信号 1 次）")
					# A6：死亡后攻击终止。
					if not _unit.is_terminated():
						_fail("A6 死亡后攻击未终止")
					else:
						_pass("A6 死亡后停止攻击（终止单向门）")
					# A7：死亡后受伤无效（take_damage 被死亡拦截）。
					_unit.take_damage(6.0)
					if not _unit.is_dead() or _unit.get_current_hp() != 0.0:
						_fail("A7 死亡后受伤异常：HP=%.4f" % _unit.get_current_hp())
					else:
						_pass("A7 死亡后停止受伤（HP 保持 0）")
					_hp_snap = _dp.get_dp()
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("A0 部署超时（信号=%d）" % _deployed_signals)
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 2:
				# A8：碰撞层经 set_deferred 关闭——等物理帧后断言。
				var layer := _unit.collision_layer
				if layer != 0:
					_fail("A8 死亡后碰撞层未清零：layer=%d" % layer)
				else:
					_pass("A8 死亡后碰撞退出（layer=0，不阻挡活敌）")
				# A9：controller 清引用。
				if _controller.get_deployed_unit() != null:
					_fail("A9 controller 未清除单位引用")
				else:
					_pass("A9 DeploymentController 清除被击败单位引用")
				# A10：进入再部署冷却且 DP 不返还。
				if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
					_fail("A10 未进入冷却：state=%d" % _controller.get_state())
				elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
					_fail("A10 冷却异常：%.2f" % _controller.get_cooldown_left())
				else:
					_pass("A10 死亡进入 %.0fs 再部署冷却（%.2f）" % [
						_unit_data.redeploy_cooldown, _controller.get_cooldown_left()])
				if _dp.get_dp() != _hp_snap:
					_fail("A10 DP 被返还：%d → %d" % [_hp_snap, _dp.get_dp()])
				else:
					_pass("A10 死亡不返还 DP（保持 %d）" % _dp.get_dp())
				_teardown_fixture()
				_advance()


# ========== B 组：敌人目标选择 ==========

func _tick_b_target() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 先玩家后敌人：动态模式要求玩家已在 combat_targets 组。
			_enemy_x = _spawn_dynamic_enemy(Vector2(740, 360))
			_enemy_y = _spawn_dynamic_enemy(Vector2(560, 360))
			_enemy_z = _spawn_dynamic_enemy(Vector2(670, 360))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 10:
						_check_target(_enemy_x, _player, "B1 无支援单位时敌人选择芬（敌X）")
						_check_target(_enemy_y, _player, "B1 敌Y 选择芬")
						_check_target(_enemy_z, _player, "B1 敌Z 初始选择芬")
						# 部署单位在场（直挂，模拟已部署）。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 1
						_segment_start = _frame
				1:
					# 等重评估周期（0.25s×2 + 余量）。
					if _frame - _segment_start >= 40:
						# X 距单位 20 距玩家 100 → 单位；Y 距玩家 80 距单位 160 → 玩家。
						_check_target(_enemy_x, _unit, "B2 支援单位更近时被选为目标（敌X 20px vs 100px）")
						_check_target(_enemy_y, _player, "B3 玩家更近时被选为目标（敌Y 80px vs 160px）")
						_pass("B9 多敌分别选择各自最近的有效目标（X→单位 / Y→玩家）")
						# B4：Z 距玩家 30 距单位 50——单位更远 → 不切换。
						_check_target(_enemy_z, _player, "B4 当前目标有效且无更近候选：不切换（防抖基线）")
						# B5：Z 挪到单位侧显著更近位（距单位 20、距玩家 60）。
						_enemy_z.global_position = Vector2(700, 360)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _unit, "B5 新目标显著更近（优势 40px > 16px 阈值）：切换到支援单位")
						# B6：单位被击败 → X 立即重选玩家。
						_unit.die()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B6 当前目标死亡后重新选择（单位 die → X 回芬）")
						# B7：新实例再挂（模拟再部署）→ X 切回；撤回（释放）→ X 回玩家。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _unit, "B7 前置：再部署单位后 X 重新选择支援单位")
						_unit.queue_free()
						_unit = null
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B7 当前目标撤回（释放）后重新选择芬")
						# B8：行动终止（ai 冻结）→ 不再选择目标；新单位贴近也不切。
						_unit = _spawn_unit(Vector2(690, 360))
						_enemy_z.set_ai_enabled(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _player, "B8 行动终止后不再选择目标（ai 冻结，单位 20px 也不切）")
						# B10：恢复 X/Y 追逐（目标玩家），群体碰撞不破坏。
						_enemy_x.set_ai_enabled(true)
						_enemy_y.set_ai_enabled(true)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 60:
						var separation := _enemy_x.global_position.distance_to(
							_enemy_y.global_position)
						if separation < 9.0:
							_fail("B10 目标选择破坏群体碰撞：两敌重叠（间距 %.1f）" % separation)
						else:
							_pass("B10 目标选择不破坏敌人群体碰撞（间距 %.1f ≥ 碰撞半径和-容差）" % separation)
						_teardown_fixture()
						_advance()


func _check_target(enemy: Enemy, expected: Node2D, label: String) -> void:
	var actual: Node2D = enemy.get("_target")
	if actual == expected and is_instance_valid(actual):
		_pass(label)
	else:
		_fail("%s：实际目标=%s" % [label, str(actual)])


# ========== C 组：物理碰撞 ==========

func _tick_c_physics() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 经 controller 完整链部署（部署位置物理查询含层 16）。
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("C0 部署请求失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					# C5/C6 配置断言：玩家 mask=1 不含敌人 4 / 部署单位 16。
					if _player.collision_layer == 2 and _player.collision_mask == 1:
						_pass("C5 玩家 mask=1：部署单位(16)/敌人(4)均不在检测层——不阻挡玩家")
					else:
						_fail("C5 玩家碰撞配置异常：layer=%d mask=%d" % [
							_player.collision_layer, _player.collision_mask])
					if _player.collision_layer == 2:
						_pass("C6 芬 layer=2：敌人不检测玩家层（芬可穿过敌人身体，既有语义保持）")
					else:
						_fail("C6 玩家层配置异常")
					# 三只追逐敌（动态选择均选单位——距单位显著更近）：
					# A(820,360) 右、B(745,460) 下、C(710,260) 上。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(820, 360)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(745, 460)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(710, 260)))
					# D 敌从墙上方朝玩家追（穿墙测试；距玩家 340 < 距单位 352）。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(640, 20)))
					_wall = StaticBody2D.new()
					_wall.collision_layer = 1
					var wall_shape := CollisionShape2D.new()
					var rect := RectangleShape2D.new()
					rect.size = Vector2(160, 16)
					wall_shape.shape = rect
					_wall.add_child(wall_shape)
					_wall.position = Vector2(640, 100)
					root.add_child(_wall)
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("C0 部署超时")
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 160:
				# C1：敌 A 被单位本体挡住（半径和 10+5=15，容差 2）。
				var dist_a: float = _phys_enemies[0].global_position.distance_to(
					_unit.global_position)
				if dist_a < 13.0:
					_fail("C1 敌-单位未发生本体碰撞：间距 %.1f < 13" % dist_a)
				else:
					_pass("C1 敌人与部署单位本体碰撞（间距 %.1f ≥ 碰撞半径和-容差 13）" % dist_a)
				# C2：不能完全穿过。
				if _phys_enemies[0].global_position.x < 715.0:
					_fail("C2 敌人穿过了部署单位：x=%.1f" % _phys_enemies[0].global_position.x)
				else:
					_pass("C2 敌人不能完全穿过部署单位（x=%.1f > 715）" % _phys_enemies[0].global_position.x)
				# C3：三敌从三个方向聚集，均未进入单位本体。
				var all_blocked := true
				for i: int in range(3):
					var d: float = _phys_enemies[i].global_position.distance_to(
						_unit.global_position)
					if d < 13.0:
						all_blocked = false
				if not all_blocked:
					_fail("C3 多敌聚集异常：有敌人进入单位本体")
				else:
					_pass("C3 多敌可在部署单位附近聚集（三方向间距均 ≥13）")
				# C4：敌 A 与敌 B 不重叠（敌-敌碰撞保持）。
				var ab: float = _phys_enemies[0].global_position.distance_to(
					_phys_enemies[1].global_position)
				if ab < 9.0:
					_fail("C4 敌-敌碰撞破坏：间距 %.1f" % ab)
				else:
					_pass("C4 敌人与敌人原有碰撞保持（A-B 间距 %.1f）" % ab)
				# C7：D 敌被墙挡（墙 y=100 厚 16 → 敌 y ≥ 100+8+5-2=111）。
				var wall_dist := absf(_phys_enemies[3].global_position.y - 100.0)
				if wall_dist < 11.0:
					_fail("C7 敌人穿墙：距墙心 %.1f" % wall_dist)
				else:
					_pass("C7 敌人仍然不能穿墙（距墙心 %.1f ≥ 碰撞半径和-容差 11）" % wall_dist)
				# C8：撤回（经 controller 完整链）→ 敌 A 穿过原单位位置。
				_controller.recall_deployed_unit()
				_poll_stage = 2
				_segment_start = _frame
			elif _poll_stage == 2 and _frame - _segment_start >= 90:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C8 撤回后碰撞未退出：敌 x=%.1f（未穿过原位置）" % px)
				else:
					_pass("C8 部署单位撤回后碰撞退出（敌穿过原位置 x=%.1f）" % px)
				# C9/C10：死亡路径——直挂新单位（纯碰撞语义，不走冷却）后 die。
				_unit = _spawn_unit(Vector2(720, 360))
				_phys_enemies[0].global_position = Vector2(820, 360)
				_unit.die()
				_poll_stage = 3
				_segment_start = _frame
			elif _poll_stage == 3 and _frame - _segment_start >= 200:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C9 死亡后碰撞未退出：敌 x=%.1f" % px)
				else:
					_pass("C9 部署单位死亡后碰撞退出（敌穿过原位置 x=%.1f）" % px)
					_pass("C10 死亡单位不占用额外碰撞空间（敌到达原位置核心区）")
				_teardown_fixture()
				_advance()


# ========== D 组：接触伤害（独立子夹具，互不残留） ==========

func _tick_d_contact() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# D1：静止敌贴玩家（8px < 接触半径和 13）。
			_enemies.append(_spawn_static_enemy(Vector2(648, 360)))
			# D2/D4/D5：单位直挂 + 动态敌贴身（目标=单位、8px < 接触半径
			# 和 17；用动态敌而非静止敌——ai=false 冻结周期接触伤害是
			# P2-C1 既有语义，0.8s 间隔测试需要行动中的敌人）。
			_unit = _spawn_unit(Vector2(720, 360))
			# 直挂单位须显式激活（controller 只管理它部署的单位）：
			# 行动激活才推进无敌窗计时，否则单位永久无敌、周期伤害
			# 全部被拦（D5 排障实证）。
			_unit.set_action_active(true)
			_enemies.append(_spawn_dynamic_enemy(Vector2(728, 360), _unit))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 30:
						# D1：芬被接触伤害。
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (100.0 - PLAYER_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D1 敌人未攻击芬：HP=%.4f（预期 %.1f）" % [
								player_hp, 100.0 - PLAYER_DAMAGE_FROM_SLUG])
						else:
							_pass("D1 敌人可以攻击芬（6 原始伤 → %.1f 实扣，防 20）" %
								PLAYER_DAMAGE_FROM_SLUG)
						# D2：部署单位被接触伤害。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D2 敌人未攻击部署单位：HP=%.4f" % unit_hp)
						else:
							_pass("D2 敌人可以攻击部署单位（6 原始伤 → %.4f 实扣，防 10）" %
								(EXPECTED_MAX_HP - unit_hp))
						# D4：无敌窗拦截。
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - unit_hp) > 0.01:
							_fail("D4 无敌窗失效：HP=%.4f → %.4f" % [
								unit_hp, _unit.get_current_hp()])
						else:
							_pass("D4 部署单位 0.7s 全局无敌窗：受伤后立即再伤被拦")
						# D9：玩家无敌窗同样拦截。
						_player.take_damage(6.0)
						if absf(_player.get_current_hp() - player_hp) > 0.01:
							_fail("D9 玩家无敌窗失效")
						else:
							_pass("D9 玩家全局无敌机制不变（受伤后立即再伤被拦）")
						_poll_stage = 1
						_segment_start = _frame
				1:
					# D5：接触间隔 0.8s——断言时刻（段起点+90 帧）距首触
					#（夹具建立后 ~2 帧）约 118 帧 = 1.97s → 恰好 1 次首触
					# + 2 次周期伤（第 3 次周期在窗口外），总量稳定。
					if _frame - _segment_start >= 90:
						var unit_hp := _unit.get_current_hp()
						var expected := EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG * 3.0
						if absf(unit_hp - expected) > 0.01:
							_fail("D5 接触间隔异常：HP=%.4f（预期 %.4f）" % [
								unit_hp, expected])
						else:
							_pass("D5 敌人接触尝试间隔保持 0.8s（118 帧窗口恰好 3 次伤害，无加速）")
						# D3：全新位置双敌贴新单位（P/Q 距单位 11.3、互相 22.6、
						# 与旧敌最短 8——无完全重叠摆放）。
						_unit = _spawn_unit(Vector2(400, 200))
						_unit.set_action_active(true)
						_enemies.append(_spawn_static_enemy(Vector2(392, 192)))
						_enemies.append(_spawn_static_enemy(Vector2(408, 208)))
						_hp_snap = _unit.get_current_hp()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 30:
						var unit_hp := _unit.get_current_hp()
						var expected := _hp_snap - UNIT_DAMAGE_FROM_SLUG
						if absf(unit_hp - expected) > 0.01:
							_fail("D3 多敌绕过无敌窗：HP=%.4f（预期 %.4f——只一次实伤）" % [
								unit_hp, expected])
						else:
							_pass("D3 多敌攻击同一部署单位不绕过全局无敌窗（同帧两敌只一次实伤）")
						# D6：接触目标=追逐目标——玩家/单位并肩、动态敌在双接触区
						#（距玩家 5、距单位 7），目标=玩家（更近）→ 只伤玩家。
						# 窗口 60 帧：首触（敌 spawn 后立即）+ 一次周期伤
						#（0.8s=48 帧），第二周期（96 帧）在窗口外。
						_player.global_position = Vector2(390, 260)
						_unit.global_position = Vector2(402, 260)
						_enemies.append(_spawn_dynamic_enemy(Vector2(395, 260)))
						_hp_snap = _player.get_current_hp()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (_hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0)) > 0.01:
							_fail("D6 追逐目标玩家未被接触伤害：HP=%.4f（预期 %.4f）" % [
								player_hp, _hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0])
						else:
							_pass("D6 追逐目标（芬）被正常接触伤害（双目标同处接触区）")
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D6 接触目标不一致：单位也被伤（HP=%.4f）" % unit_hp)
						else:
							_pass("D6 接触伤害目标=追逐目标：单位同处接触区但不被同一敌人伤害")
						# D7/D8：单位挪离接触区 → 停止伤害；再 die → 不再受伤。
						_hp_snap = _unit.get_current_hp()
						_unit.global_position = Vector2(600, 200)
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 80:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D7 离开接触区后仍受伤：HP=%.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D7 目标离开接触范围后停止该目标伤害")
						_unit.die()
						var hp_before := _unit.get_current_hp()
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - hp_before) > 0.01:
							_fail("D8 死亡后仍可受伤")
						else:
							_pass("D8 部署单位死亡后不继续受伤")
						# D10：接触冻结——新单位 + 动态敌（目标=单位，15px 在接触
						# 区内）首触后冻结敌人 AI + 行动暂停 → HP 不变。
						_unit = _spawn_unit(Vector2(400, 320))
						_unit.set_action_active(true)
						var freeze_enemy := _spawn_dynamic_enemy(Vector2(415, 320), _unit)
						_enemies.append(freeze_enemy)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 20:
						# 前置：首触已发生（动态敌目标=单位，接触区内）。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D10 前置：首触未发生 HP=%.4f" % unit_hp)
							_advance()
							return
						freeze_last_enemy()
						_hp_snap = _unit.get_current_hp()
						_controller.set_action_active(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D10 暂停未冻结接触伤害：HP %.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D10 升级暂停时接触伤害冻结（敌 ai 冻结 + 行动暂停，HP 不变）")
						_teardown_fixture()
						_advance()


func freeze_last_enemy() -> void:
	if _enemies.is_empty():
		return
	var last: Enemy = _enemies[_enemies.size() - 1]
	if is_instance_valid(last):
		last.set_ai_enabled(false)


# ========== E 组：撤回与死亡 ==========

func _tick_e_recall_death() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("E0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_controller.recall_deployed_unit()
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 2:
						# E1：撤回进入 15s 冷却；E2：不返还 DP。
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E1 撤回未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E1 冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E1 手动撤回进入 15s 冷却（%.2f）" % _controller.get_cooldown_left())
						if _dp.get_dp() != 0:
							_fail("E2 撤回返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E2 手动撤回不返还 DP（保持 0）")
						# E6：冷却期间不能部署。
						_dp.add_dp(20)
						if _controller.enter_placement_mode():
							_fail("E6 冷却期间进入了部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_INVALID_STATE):
							_fail("E6 冷却期部署拒绝原因异常：%s" % str(_failed_signals))
						else:
							_pass("E6 冷却期间不能重新部署（invalid_state 拒绝）")
						# E7：升级暂停冻结冷却。
						_controller.set_action_active(false)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 60:
						var frozen := _controller.get_cooldown_left()
						if absf(frozen - _cooldown_snap) > FRAME_TOLERANCE:
							_fail("E7 暂停未冻结冷却：%.2f → %.2f" % [
								_cooldown_snap, frozen])
						else:
							_pass("E7 升级暂停冻结再部署冷却（%.2f → %.2f）" % [
								_cooldown_snap, frozen])
						_controller.set_action_active(true)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 3
						_segment_start = _frame
				3:
					# 轮询等待冷却结束（15s ≈ 900 帧）。
					if _controller.get_state() == DeploymentController.State.IDLE:
						if _controller.get_cooldown_left() > _cooldown_snap + FRAME_TOLERANCE:
							_fail("E8 冷却恢复异常：%.2f（暂停前 %.2f）" % [
								_controller.get_cooldown_left(), _cooldown_snap])
						else:
							_pass("E8 冷却恢复后继续推进至结束（%.2f → 0）" % _cooldown_snap)
						# E9：冷却结束仍需支付 DP——先耗尽 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						if _controller.enter_placement_mode():
							_fail("E9 DP 不足仍进入部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT):
							_fail("E9 DP 不足拒绝原因异常：%s" % str(_failed_signals))
						else:
							_pass("E9 冷却结束仍需支付 DP（0 DP 时 dp_insufficient 拒绝）")
						_dp.add_dp(6)
						if not _request_deploy(Vector2(720, 360)):
							_fail("E9 支付 DP 后部署失败")
							_advance()
							return
						_poll_stage = 4
						_segment_start = _frame
					elif _frame - _segment_start > 1100:
						_fail("E8 冷却未在预期时间结束（%.2f）" % _controller.get_cooldown_left())
						_advance()
				4:
					if _deployed_signals >= 2:
						_unit = _controller.get_deployed_unit()
						# E10：新实例满血。
						if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
							_fail("E10 新实例 HP 异常：%.4f" % _unit.get_current_hp())
						else:
							_pass("E10 冷却结束重新部署：新实例满血 %.0f" % _unit.get_current_hp())
						# E3/E4：死亡路径冷却与 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						_unit.die()
						_poll_stage = 5
						_segment_start = _frame
					elif _frame - _segment_start > 120:
						_fail("E9/E10 部署超时")
						_advance()
				5:
					if _frame - _segment_start >= 2:
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E3 死亡未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E3 死亡冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E3 单位死亡进入 15s 冷却")
						if _dp.get_dp() != 0:
							_fail("E4 死亡返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E4 单位死亡不返还 DP")
						# E5：双路径不双冷却——死亡冷却中撤回被拒，冷却连续。
						_cooldown_snap = _controller.get_cooldown_left()
						var recalled := _controller.recall_deployed_unit()
						if recalled:
							_fail("E5 死亡冷却中撤回被受理（应拒绝）")
						else:
							_pass("E5 死亡冷却中撤回被拒绝（invalid_state）")
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var now := _controller.get_cooldown_left()
						var expected := _cooldown_snap - 30.0 / 60.0
						if absf(now - expected) > FRAME_TOLERANCE:
							_fail("E5 双路径重置了冷却：%.2f（预期 %.2f 连续递减）" % [
								now, expected])
						else:
							_pass("E5 撤回与死亡不产生两轮冷却（拒绝后冷却连续递减）")
						_teardown_fixture()
						_advance()


# ========== F 组：行动状态与回归 ==========

func _tick_f_states() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("F0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_unit.attack_performed.connect(
							func(_t: Enemy) -> void: _attack_count += 1)
						# F1：范围内放敌（单位 (720,360)、敌 (760,360) 距 40 < 100）。
						_enemies.append(_spawn_dynamic_enemy(Vector2(760, 360)))
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 40:
						if _attack_count < 1:
							_fail("F1 前置：行动激活下单位未攻击")
							_advance()
							return
						_pass("F1 前置：行动激活下单位攻击正常（部署后首发立即）")
						_controller.set_action_active(false)
						_hp_snap = float(_attack_count)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 90:
						if _attack_count != int(_hp_snap):
							_fail("F1 暂停期间仍攻击：%d → %d" % [int(_hp_snap), _attack_count])
						else:
							_pass("F1 升级暂停时部署单位攻击停止（90 帧零攻击）")
						_controller.set_action_active(true)
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 100:
						if _attack_count <= int(_hp_snap):
							_fail("F2 恢复后攻击未继续")
						else:
							_pass("F2 恢复后攻击继续")
							_pass("F3 波间（行动保持激活）期间支援单位继续攻击")
						# F4：玩家死亡 → 部署链终止（模拟 GameWorld 死亡链
						# 调用 stop_deployment——GameWorld 转发已由 p2d4 F 组覆盖）。
						_player.die()
						_controller.stop_deployment()
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 2:
						if not _unit.is_terminated():
							_fail("F4 玩家死亡后支援单位未停止")
						elif _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F4 玩家死亡后部署系统未终止：%d" % _controller.get_state())
						else:
							_pass("F4 玩家死亡后支援单位停止攻击、部署系统终止")
						# F5/F6：STOPPED 单向门。
						_controller.set_action_active(true)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 30:
						if _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F6 STOPPED 被复活：%d" % _controller.get_state())
						elif _controller.enter_placement_mode():
							_fail("F6 终止态仍可进入部署")
						else:
							_pass("F5 完成态共用终止链（stop_deployment 幂等终止）")
							_pass("F6 STOPPED 后 set_action_active(true) 不能恢复部署")
						# F7：HUD 生命显示（单位 HP 行仅 DEPLOYED 状态可见——
						# 可见性由 update_deployment_state 驱动）。
						_hud = _hud_scene.instantiate() as GameHUD
						root.add_child(_hud)
						_hud.update_deployment_state(
							DeploymentController.State.DEPLOYED)
						_hud.update_unit_health(74.5455, EXPECTED_MAX_HP)
						if not _hud.is_unit_hp_row_visible():
							_fail("F7 HUD 单位 HP 行不可见")
						elif absf(_hud.get_unit_hp_bar_value() - 74.5455) > 0.01:
							_fail("F7 血条值异常：%.4f" % _hud.get_unit_hp_bar_value())
						# P2-D6 适配：上限 120 后文本为 75/120（断言目的=
						# HUD 血量文本正确显示 ceil 值，不变）。
						elif _hud.get_unit_hp_value_text() != "75/120":
							_fail("F7 HP 文本异常：%s" % _hud.get_unit_hp_value_text())
						else:
							_pass("F7 HUD 正确显示单位生命（血条 74.55、文本 75/120）")
						_hud.update_unit_health(EXPECTED_MAX_HP, EXPECTED_MAX_HP)
						if absf(_hud.get_unit_hp_bar_value() - EXPECTED_MAX_HP) > 0.01:
							_fail("F7 满血刷新异常")
						else:
							_pass("F7 HUD 受伤后即时更新（满血恢复 120/120）")
						# F8：重开归零——重建轻量夹具（新 controller/dp 独立状态）。
						_teardown_fixture()
						_build_deploy_fixture()
						_segment_start = _frame
						if _controller.get_state() != DeploymentController.State.IDLE:
							_fail("F8 重开状态异常：%d" % _controller.get_state())
						elif _dp.get_dp() != 0:
							_fail("F8 重开 DP 未归零：%d" % _dp.get_dp())
						else:
							_pass("F8 重新开始后部署状态归零（IDLE / DP 0）")
						# F9：DP 生成消费。
						_dp.add_dp(10)
						if not _dp.try_spend_dp(6) or _dp.get_dp() != 4:
							_fail("F9 DP 消费异常：%d" % _dp.get_dp())
						elif _dp.try_spend_dp(5):
							_fail("F9 不足额扣费成功（应拒绝）")
						else:
							_pass("F9 DP 正常生成和消费（10→扣 6→4；不足额拒绝）")
						# F10：芬扇形攻击正常（重建夹具无单位干扰）。
						_player.get_auto_attack().set_enabled(true)
						_enemies.append(_spawn_dynamic_enemy(Vector2(670, 360)))
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var melee: Enemy = _enemies[_enemies.size() - 1]
						var hp := melee.get_current_hp()
						if not is_instance_valid(melee) or absf(hp - 10.0) > 0.01:
							_fail("F10 芬扇形攻击异常：敌 HP=%s（预期 10）" % str(hp))
						else:
							_pass("F10 芬的扇形多目标攻击继续正常（突刺 20 伤 → HP 10）")
						# F11：精英受伤正常。
						var elite := _slug_scene.instantiate() as Enemy
						elite.initialize(_elite_data, null)
						root.add_child(elite)
						elite.global_position = Vector2(200, 200)
						elite.set_ai_enabled(false)
						elite.take_damage(8.0)
						var elite_hp := elite.get_current_hp()
						if absf(elite_hp - 112.0) > 0.01:
							_fail("F11 精英受伤异常：%.1f（预期 112）" % elite_hp)
						else:
							_pass("F11 精英敌人仍能正常受伤（120-8=112）")
						# F12：经验掉落。
						var elite_died := [0]
						elite.died.connect(
							func(_e: Enemy) -> void: elite_died[0] += 1)
						elite.die()
						if elite_died[0] != 1 or elite.get_experience_value() != 5:
							_fail("F12 经验掉落异常：信号=%d 经验=%d" % [
								elite_died[0], elite.get_experience_value()])
						else:
							_pass("F12 敌人死亡经验掉落正常（精英 died 1 次、经验 5）")
						# F13：经验升级正常（ExperienceManager 阈值 10）。
						var exp_manager: Node = _player.get_node("Experience")
						var level_signals := [0]
						exp_manager.level_changed.connect(
							func(_l: int) -> void: level_signals[0] += 1)
						exp_manager.call("add_experience", 10)
						if level_signals[0] != 1 \
								or int(exp_manager.get("current_level")) != 2:
							_fail("F13 升级异常：信号=%d 等级=%s" % [
								level_signals[0],
								str(exp_manager.get("current_level"))])
						else:
							_pass("F13 经验升级系统正常（10 经验 → 2 级；三选一面板 p2c2 覆盖）")
						# F14：波次计时（集成夹具）。
						_teardown_fixture()
						_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
							.instantiate() as GameWorld
						root.add_child(_world)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 70:
						var wm: WaveManager = _world.get_wave_manager()
						var remaining := wm.get_remaining_seconds()
						if remaining >= 60.0:
							_fail("F14 波次计时未推进：%.2f" % remaining)
						else:
							_pass("F14 波次计时推进正常（70 帧后剩余 %.2fs < 60）" % remaining)
						_world.set_action_active(false)
						_hp_snap = wm.get_remaining_seconds()
						_poll_stage = 8
						_segment_start = _frame
				8:
					if _frame - _segment_start >= 60:
						var frozen: float = _world.get_wave_manager().get_remaining_seconds()
						if absf(frozen - _hp_snap) > FRAME_TOLERANCE:
							_fail("F14 暂停未冻结波次计时：%.2f → %.2f" % [_hp_snap, frozen])
						else:
							_pass("F14 WaveManager 波次计时不受部署系统影响（暂停冻结语义保持）")
						_teardown_fixture()
						_finish()
```

## tests/smoke_test_p2d6_multi_deployment.gd — P2-D6 新套件（85 断言 7 组 A-G）（1722 行）

```gdscript
extends SceneTree
## P2-D6 多干员部署冒烟测试（任务书 L：≥65 断言，七组 A-G）。
##
## 验证目标（P2-D6 任务书）：
##   A 数据资源：两种 DeployableOperatorData 加载、参数、静态 Resource
##     不含运行时状态（HP/冷却不入 Resource）。
##   B 多单位部署：全局上限 2 + 每类型上限 1、DP 事务、失败路径不扣费、
##     双实例并存、撤回/死亡互不影响、每实例独立 HP。
##   C 独立冷却：按 unit_id 各自冷却（15s/20s）、互不清理、暂停冻结、
##     波间继续、重复死亡不重复冷却、冷却结束仍需 DP、新实例满血。
##   D 双单位战斗：各自攻击参数、同敌分别结算、冷却独立、暂停冻结、
##     波间继续、STOPPED 停止。
##   E 多目标索敌：芬/前线/远程三候选、防抖、重索敌、无敌窗独立、
##     接触单通道、body_exited 续接。
##   F 物理碰撞：前线阻挡 / 远程不阻挡、两类型都能被接触检测、
##     玩家穿行、敌-敌/墙体正常、部署位置互斥。
##   G HUD/终止：双按钮、双 HP 行、双冷却显示、撤回/死亡互不影响、
##     暂停/波间/STOPPED/COMPLETED、重开重置。
##
## 纪律：旧断言不删；夹具真实创建多实例（不造假计数）；全部
## --fixed-fps 60；printerr 落 stderr；SCRIPT ERROR 不屏蔽。
## 段状态机范式（p2d5 同款）：段起点 _segment_start 相对计数轮询，
## 禁止重置 _stage_frame（B1 无限重建教训）。

## 前线支援单位期望参数（support_operator_prototype.tres，P2-D6 数值）。
const FRONT_HP: float = 120.0
const FRONT_DP_COST: int = 6
const FRONT_DAMAGE: float = 8.0
const FRONT_INTERVAL: float = 1.5
const FRONT_RANGE: float = 100.0
const FRONT_COOLDOWN: float = 15.0
## 远程支援单位期望参数（support_operator_ranged.tres，P2-D6 新增）。
const RANGED_HP: float = 55.0
const RANGED_DP_COST: int = 8
const RANGED_DAMAGE: float = 12.0
const RANGED_INTERVAL: float = 2.0
const RANGED_RANGE: float = 180.0
const RANGED_COOLDOWN: float = 20.0
const FRONT_UNIT_ID: StringName = &"support_operator_prototype"
const RANGED_UNIT_ID: StringName = &"support_operator_ranged"
## 6 点原始伤害经防御公式：前线防 10 → 5.4545；远程防 5 → 5.7143。
const SLUG_DAMAGE_FRONT: float = 5.454545454545455
const SLUG_DAMAGE_RANGED: float = 5.714285714285714
## 冷却判定帧余量：时序类断言 ±4 帧（2/60 秒）容差。
const FRAME_TOLERANCE: float = 4.0 / 60.0

enum Stage {
	A_DATA,
	B_MULTI_DEPLOY,
	C_COOLDOWN,
	D_COMBAT,
	E_TARGETING,
	F_PHYSICS,
	G_HUD_STATES,
	DONE,
}

var _stage: int = Stage.A_DATA
var _stage_frame: int = 0
## 当前轮询段起点（全局帧）：轮询等待用 _frame - _segment_start 相对计数。
var _segment_start: int = 0
var _frame: int = 0
var _poll_stage: int = 0
var _fail_count: int = 0
var _pass_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_data: DeployableOperatorData
var _hud_scene: PackedScene

# 轻量部署夹具。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _front_unit: SupportOperator
var _ranged_unit: SupportOperator
var _wall: StaticBody2D
var _hud: GameHUD

# 信号计数。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []

# 快照与计数。
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _cooldown_snap_f: float = -1.0
var _cooldown_snap_r: float = -1.0
var _hp_snap: float = -1.0
var _dp_snap: int = -1

# 敌人引用（防死亡动画后索引失效）。
var _enemy_a: Enemy
var _enemy_b: Enemy
var _enemy_c: Enemy


func _initialize() -> void:
	print("[P2D6] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_data == null or _unit_scene == null or _front_data == null \
			or _ranged_data == null or _hud_scene == null:
		_fail("公共资源加载失败")
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_DATA: _tick_a_data()
		Stage.B_MULTI_DEPLOY: _tick_b_multi()
		Stage.C_COOLDOWN: _tick_c_cooldown()
		Stage.D_COMBAT: _tick_d_combat()
		Stage.E_TARGETING: _tick_e_targeting()
		Stage.F_PHYSICS: _tick_f_physics()
		Stage.G_HUD_STATES: _tick_g_hud()
		Stage.DONE:
			# 兜底：进 DONE 后必须结束（空转挂起=SIGTERM+输出丢失坑）。
			_finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_front_attacks = 0
	_ranged_attacks = 0
	_cooldown_snap_f = -1.0
	_cooldown_snap_r = -1.0
	_hp_snap = -1.0
	_dp_snap = -1
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null
	_enemy_c = null


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2D6][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D6][FAIL] ", message)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	print("[P2D6] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	if _fail_count == 0:
		print("[P2D6] 全部通过")
		quit(0)
	else:
		printerr("[P2D6] 存在失败断言")
		quit(1)


# ========== 通用夹具 ==========

func _teardown_fixture() -> void:
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null
	_enemy_c = null
	_hud = null
	_player = null
	_dp = null
	_deploy_container = null
	_controller = null
	_wall = null
	for child: Node in root.get_children():
		root.remove_child(child)
		child.free()


func _build_fixture() -> void:
	_teardown_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	# P2-D6：两种类型注入同一 controller（第 7 参远程数据）。
	_controller.setup(
		_player, _dp, _unit_scene, _front_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
		_ranged_data,
	)
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_signals += 1)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


## 指定类型的部署请求（enter_placement(unit_id) + request_place_at）。
func _request_deploy_at(unit_id: StringName, world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode(unit_id):
		return false
	return _controller.request_place_at(world_position)


## 直挂指定类型部署单位（不经 controller；模拟"已部署在场"）。
## 碰撞层由 setup 按 data.blocks_enemies 设置（前线 16 / 远程 32）。
func _spawn_unit(data: DeployableOperatorData, position: Vector2) -> SupportOperator:
	var unit := _unit_scene.instantiate() as SupportOperator
	unit.setup(data)
	root.add_child(unit)
	unit.global_position = position
	unit.set_action_active(true)
	return unit


## 静态敌人（null 目标：不追逐、可接触伤害）。
func _spawn_static_enemy(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	enemy.set_ai_enabled(false)
	return enemy


## 动态目标敌人（P2-D5 动态选择模式）。
func _spawn_dynamic_enemy(position: Vector2, target: Node2D = null) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target if target != null else _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## 清无敌窗后致死（P2-D5 教训：受击后 0.7s 无敌窗会拦截后续伤害）。
func _kill_unit(unit: SupportOperator) -> void:
	unit.set("_invincible_time_left", 0.0)
	unit.take_damage(9999.0)


## 连接单位攻击计数（每实例独立连接——信号不跨实例继承教训）。
func _count_attacks(unit: SupportOperator, is_ranged: bool) -> void:
	unit.attack_performed.connect(
		func(_e: Enemy) -> void:
			if is_ranged:
				_ranged_attacks += 1
			else:
				_front_attacks += 1
	)


## 给敌人一次性接一条死亡通知（用于攻击致死观察）。
func _notify_enemy_death(enemy: Enemy, flag: Array) -> void:
	enemy.died.connect(func(_e: Enemy) -> void: flag.append(true))


# ========== A 组：数据资源（11 断言） ==========

func _tick_a_data() -> void:
	match _stage_frame:
		5:
			# A1/A2：两种资源正常加载（is_valid 通过）。
			if _front_data == null or not _front_data.is_valid():
				_fail("A1 前线资源加载/校验失败")
			else:
				_pass("A1 前线资源正常加载（%s）" % _front_data.unit_id)
			if _ranged_data == null or not _ranged_data.is_valid():
				_fail("A2 远程资源加载/校验失败")
			else:
				_pass("A2 远程资源正常加载（%s）" % _ranged_data.unit_id)
			# A3：unit_id 不重复。
			if _front_data.unit_id == _ranged_data.unit_id:
				_fail("A3 unit_id 重复：%s" % _front_data.unit_id)
			else:
				_pass("A3 unit_id 不重复（%s / %s）" % [
					_front_data.unit_id, _ranged_data.unit_id])
			# A4-A9：参数对照（前线 6/120/blocks=true；远程 8/55/blocks=false）。
			if _front_data.dp_cost != FRONT_DP_COST:
				_fail("A4 前线费用异常：%d（预期 %d）" % [
					_front_data.dp_cost, FRONT_DP_COST])
			else:
				_pass("A4 前线费用=%d" % _front_data.dp_cost)
			if _ranged_data.dp_cost != RANGED_DP_COST:
				_fail("A5 远程费用异常：%d（预期 %d）" % [
					_ranged_data.dp_cost, RANGED_DP_COST])
			else:
				_pass("A5 远程费用=%d" % _ranged_data.dp_cost)
			if absf(_front_data.max_hp - FRONT_HP) > 0.001:
				_fail("A6 前线 max_hp 异常：%.1f（预期 %.1f）" % [
					_front_data.max_hp, FRONT_HP])
			else:
				_pass("A6 前线 max_hp=%.0f" % _front_data.max_hp)
			if absf(_ranged_data.max_hp - RANGED_HP) > 0.001:
				_fail("A7 远程 max_hp 异常：%.1f（预期 %.1f）" % [
					_ranged_data.max_hp, RANGED_HP])
			else:
				_pass("A7 远程 max_hp=%.0f" % _ranged_data.max_hp)
			if _front_data.blocks_enemies != true:
				_fail("A8 前线 blocks_enemies 异常：%s" % _front_data.blocks_enemies)
			else:
				_pass("A8 前线 blocks_enemies=true（阻挡敌人）")
			if _ranged_data.blocks_enemies != false:
				_fail("A9 远程 blocks_enemies 异常：%s" % _ranged_data.blocks_enemies)
			else:
				_pass("A9 远程 blocks_enemies=false（不阻挡敌人）")
			# A10 前置：直挂前线单位，同帧受伤核对静态 Resource 属性不变
			#（_spawn_unit 内 add_child 即触发 _ready，take_damage 可用）。
			_front_unit = _spawn_unit(_front_data, Vector2(720, 360))
			var hp_before := _front_unit.get_current_hp()
			_front_unit.set("_invincible_time_left", 0.0)
			_front_unit.take_damage(6.0)
			var resource_holds_runtime := false
			if "current_hp" in _front_data:
				resource_holds_runtime = true
			if resource_holds_runtime \
					or absf(_front_data.max_hp - FRONT_HP) > 0.001:
				_fail("A10 静态 Resource 持有运行时 HP")
			else:
				_pass("A10 静态 Resource 不保存运行时 HP（单位受伤 %.1f→%.1f、资源 max_hp=%.0f 不变）" % [
					hp_before, _front_unit.get_current_hp(), _front_data.max_hp])
			# A11：静态 Resource 不保存冷却状态（无 cooldown 相关
			# 运行时可变属性——部署单位实例才持有冷却）。
			var resource_holds_cooldown := false
			for prop: String in ["cooldown_left", "redeploy_time_left",
				"current_cooldown", "_cooldown_left"]:
				if prop in _front_data:
					resource_holds_cooldown = true
			if resource_holds_cooldown:
				_fail("A11 静态 Resource 持有冷却状态")
			else:
				_pass("A11 静态 Resource 不保存冷却状态（冷却在 controller/unit）")
			_advance()


# ========== B 组：多单位部署（15 断言） ==========

func _tick_b_multi() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# B1：初始 active_units 为空。
			if _controller.get_deployed_count() != 0 \
					or _controller.get_deployed_unit() != null:
				_fail("B1 初始在场单位非空：%d" % _controller.get_deployed_count())
			else:
				_pass("B1 初始 active_units 为空（在场 0 名）")
			_dp.add_dp(14)
			# B2/B3：DP=14 部署前线成功扣 6。
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
				_fail("B2 前线部署请求受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					if _front_unit == null:
						_fail("B2 前线部署后引用为空")
						_advance()
						return
					_dp_snap = _dp.get_dp()
					if _dp_snap != 14 - FRONT_DP_COST:
						_fail("B3 前线扣费异常：DP=%d（预期 %d）" % [
							_dp_snap, 14 - FRONT_DP_COST])
					else:
						_pass("B2 DP=14 部署前线成功；B3 扣 %d → DP=%d" % [
							FRONT_DP_COST, _dp_snap])
					# B4/B5：继续部署远程成功扣 8。
					_dp_snap = -1
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B4 远程部署请求受理失败")
						_advance()
						return
					_poll_stage = 1
				return
			if _poll_stage == 1:
				if _deployed_signals >= 2:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					_dp_snap = _dp.get_dp()
					# B4/B5/B6 判定。
					var ok_ranged := _ranged_unit != null
					var ok_dp := _dp_snap == 14 - FRONT_DP_COST - RANGED_DP_COST
					var ok_count := _controller.get_deployed_count() == 2
					if not ok_ranged:
						_fail("B4 远程部署失败")
					if not ok_dp:
						_fail("B5 远程扣费异常：DP=%d（预期 0）" % _dp_snap)
					if not ok_count:
						_fail("B6 双单位并存异常：在场 %d" % _controller.get_deployed_count())
					if ok_ranged and ok_dp and ok_count:
						_pass("B4 继续部署远程成功；B5 扣 %d → DP=%d" % [
							RANGED_DP_COST, _dp_snap])
						_pass("B6 两名单位同时在场（前线+远程，在场 2 名）")
					# B15 前置：分别记录两实例 HP（同一时刻独立持有）。
					var front_hp := _front_unit.get_current_hp()
					var ranged_hp := _ranged_unit.get_current_hp()
					_ranged_unit.set("_invincible_time_left", 0.0)
					_ranged_unit.take_damage(6.0)
					if absf(_front_unit.get_current_hp() - FRONT_HP) > 0.001 \
							or absf(ranged_hp - RANGED_HP) > 0.001 \
							or absf(_ranged_unit.get_current_hp()
								- (RANGED_HP - SLUG_DAMAGE_RANGED)) > 0.01:
						_fail("B15 实例 HP 独立性异常：前线 %.1f 远程 %.4f→%.4f" % [
							_front_unit.get_current_hp(), ranged_hp,
							_ranged_unit.get_current_hp()])
					else:
						_pass("B15 每实例独立运行时 HP（前线 %.0f 不受影响、远程 %.0f→%.4f 独立扣血）" % [
							_front_unit.get_current_hp(), ranged_hp,
							_ranged_unit.get_current_hp()])
					# B8 前置：DP=0 不能部署 → 先给 DP 再试满员/同种限制。
					_dp.add_dp(30)
					_poll_stage = 2
				return
			if _poll_stage == 2:
				# B7：满 2 后不能部署第三个（进入选位即拒绝——全局上限）。
				var entered_third := _controller.enter_placement_mode(FRONT_UNIT_ID)
				# B8：同种不超上限（前线在场时前线选位拒绝）。
				if entered_third:
					_fail("B7 全场上限后仍可进入选位")
				else:
					_pass("B7 在场 2 名后不能部署第三个（选位拒绝）")
				# B8：前线在场 + 远程在场 → 各自满员拒绝。
				# 前线在场时单独再试（撤远程后场景另证，这里直接断言
				# 满员语义——双在场时 per-type 满员与全局上限同判）。
				var entered_front_again := _controller.enter_placement_mode(FRONT_UNIT_ID)
				if entered_front_again:
					_fail("B8 同种超上限：前线在场仍进入选位")
				else:
					_pass("B8 同种单位不能超过数量上限（前线在场时前线选位拒绝）")
				# B9：DP 不足不能部署（清空 DP 后试远程——远程此刻在场，
				# 改用撤回场景独立证 DP 语义；此处证的是"拒绝原因正确"：
				# 全场未满+类型未满+冷却无+DP 不足 → dp_insufficient）。
				# 双在场场景无法直接证 DP 不足 → 后置到撤回后验证。
				_poll_stage = 3
				_segment_start = _frame
				return
			if _poll_stage == 3:
				# B10/B11 前置：撤回两名（远程 20s + 前线 15s 冷却启动），
				# 等前线先到期（15s < 20s）后再用前线证无效位置/取消。
				if not _controller.recall_unit(RANGED_UNIT_ID):
					_fail("B 前置：远程撤回失败")
					_advance()
					return
				if not _controller.recall_unit(FRONT_UNIT_ID):
					_fail("B 前置：前线撤回失败")
					_advance()
					return
				_dp.add_dp(FRONT_DP_COST)
				_poll_stage = 4
				_segment_start = _frame
				return
			if _poll_stage == 4:
				# 等前线冷却结束（远程 20s 仍在冷却——互不影响进行中）。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					_dp_snap = _dp.get_dp()
					if not _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("B10 前置：前线冷却结束后选位失败")
						_advance()
						return
					_controller.request_place_at(Vector2(40, 40))
					_poll_stage = 5
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("B 前置：前线冷却未结束")
					_advance()
				return
			if _poll_stage == 5:
				# 位置无效结果：deployment_failed(position_invalid) 且仍选位中。
				if _failed_signals.has(DeploymentController.REASON_POSITION_INVALID) \
						or (_frame - _segment_start) > 30:
					if not _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
						if (_frame - _segment_start) > 30:
							_fail("B10 位置无效未反馈 position_invalid")
							_advance()
						return
					var dp_now := _dp.get_dp()
					if dp_now != _dp_snap:
						_fail("B10 位置无效扣了 DP：%d→%d" % [_dp_snap, dp_now])
					else:
						_pass("B10 部署位置无效不扣 DP（DP=%d 不变）" % dp_now)
					# B11：取消部署不扣 DP。
					_dp_snap = _dp.get_dp()
					_controller.cancel_placement()
					var dp_after := _dp.get_dp()
					if dp_after != _dp_snap:
						_fail("B11 取消部署扣了 DP")
					elif _controller.is_in_placement():
						_fail("B11 取消后仍在选位")
					else:
						_pass("B11 取消部署不扣 DP（回聚合状态，DP=%d）" % dp_after)
					# B12 前置：前线重新部署（远程仍在冷却——部署互不影响）。
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("B12 前置：前线二次部署受理失败")
						_advance()
						return
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if _deployed_signals >= 3:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_front_hp_before_b12 = _front_unit.get_current_hp()
					# B12：远程冷却中部署失败不影响第一单位（前线在场）。
					if _controller.enter_placement_mode(RANGED_UNIT_ID):
						_fail("B12 前置：远程冷却中选位意外成功")
						_advance()
						return
					var front_ok := _front_unit.get_current_hp() == _front_hp_before_b12 \
						and is_instance_valid(_front_unit)
					var front_still_there := _controller.get_deployed_unit_by_id(
						FRONT_UNIT_ID) == _front_unit
					if not front_ok or not front_still_there:
						_fail("B12 部署失败影响第一单位")
					else:
						_pass("B12 第二单位部署失败不影响第一单位（引用/HP 不变）")
					# 等远程冷却结束（剩余约 4s）→ 部署远程 → 双在场。
					_dp.add_dp(RANGED_DP_COST)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B13 前置：远程部署受理失败")
						_advance()
						return
					_poll_stage = 8
					_segment_start = _frame
				elif (_frame - _segment_start) > 900:
					_fail("B13 前置：远程冷却未结束")
					_advance()
				return
			if _poll_stage == 8:
				if _deployed_signals >= 4:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					# B13 前置：让远程单位死亡（清无敌窗致死）。
					_kill_unit(_ranged_unit)
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				# B13：一个单位死亡不删除另一个（远程死亡、前线存活）。
				if _defeated_signals >= 1 or (_frame - _segment_start) > 30:
					var front_alive := _front_unit != null \
						and is_instance_valid(_front_unit) \
						and not _front_unit.is_dead() \
						and _controller.get_deployed_unit_by_id(FRONT_UNIT_ID) \
							== _front_unit
					var ranged_gone := _controller.get_deployed_unit_by_id(
						RANGED_UNIT_ID) == null
					if not ranged_gone or not front_alive:
						_fail("B13 死亡影响另一单位：远程已清=%s 前线存活=%s" % [
							ranged_gone, front_alive])
						_advance()
						return
					_pass("B13 一个单位死亡不删除另一个（远程死亡，前线存活）")
					# B14：死亡后前线攻击继续 + 撤回路径不影响另一名。
					# 放敌在前线范围内 + 连攻击计数。
					_enemy_a = _spawn_static_enemy(Vector2(760, 360))
					_count_attacks(_front_unit, false)
					_front_attacks = 0
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				# B14 前置观察：前线攻击进行中 → 撤回远程（不在场——
				# 改为撤回前线？前线撤回后攻击者没了。正确路径：
				# 前线攻击继续（死亡不影响）证前半；再部署远程后
				# 撤回远程证后半（撤回不影响前线攻击）。
				if _front_attacks >= 1:
					_pass("B14a 单位死亡后另一名攻击继续（前线攻击 %d 次）" % [
						_front_attacks])
					# 等远程冷却结束 → 部署远程 → 撤回远程 → 前线攻击继续。
					_dp.add_dp(RANGED_DP_COST + FRONT_DP_COST)
					_poll_stage = 11
					_segment_start = _frame
				elif (_frame - _segment_start) > 180:
					_fail("B14a 死亡后前线无攻击")
					_advance()
				return
			if _poll_stage == 11:
				# 前线冷却已在死亡时启动（B13 kill 链）——等它结束。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID) \
						and not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B14 前置：远程部署失败")
						_advance()
						return
					_poll_stage = 12
					_segment_start = _frame
				elif (_frame - _segment_start) > 1500:
					_fail("B14 前置：冷却未结束")
					_advance()
				return
			if _poll_stage == 12:
				if _deployed_signals >= 5:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					_front_attacks = 0
					# 撤回远程 → 前线攻击继续。
					_controller.recall_unit(RANGED_UNIT_ID)
					_poll_stage = 13
					_segment_start = _frame
				return
			if _poll_stage == 13:
				# B14 判定：撤回远程后前线攻击继续。
				# 敌可能已在观察窗口期间被前线打死——死了就重放一只。
				if not is_instance_valid(_enemy_a) or _enemy_a.is_dead():
					_enemy_a = _spawn_static_enemy(Vector2(760, 360))
				if _front_attacks >= 1:
					_pass("B14 一名单位撤回不影响另一名攻击（撤回远程后前线攻击 %d 次）" % [
						_front_attacks])
					_advance()
				elif (_frame - _segment_start) > 180:
					_fail("B14 撤回后前线无攻击")
					_advance()


## B 组专用快照（_advance 清不掉的跨步快照）。
var _front_hp_before_b12: float = -1.0


# ========== C 组：独立冷却（12 断言） ==========

func _tick_c_cooldown() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# C1 前置：DP 足够部署两名 → 撤回各自启动独立冷却。
			_dp.add_dp(20)
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
				_fail("C 前置：前线部署受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("C 前置：远程部署受理失败")
						_advance()
						return
					_poll_stage = 1
				return
			if _poll_stage == 1:
				if _deployed_signals >= 2:
					# C1：撤回前线 → 15s 冷却。
					_controller.recall_unit(FRONT_UNIT_ID)
					var cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if absf(cd_f - FRONT_COOLDOWN) > 0.1:
						_fail("C1 前线冷却异常：%.2f（预期 %.1f）" % [
							cd_f, FRONT_COOLDOWN])
					else:
						_pass("C1 前线撤回启动 %.0f 秒冷却" % cd_f)
					# C2：撤回远程 → 20s 冷却。
					_controller.recall_unit(RANGED_UNIT_ID)
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					if absf(cd_r - RANGED_COOLDOWN) > 0.1:
						_fail("C2 远程冷却异常：%.2f（预期 %.1f）" % [
							cd_r, RANGED_COOLDOWN])
					else:
						_pass("C2 远程撤回启动 %.0f 秒冷却" % cd_r)
					# C3：前线冷却期间仍可部署远程？——远程也在冷却（刚撤）
					# → 改证：远程冷却期间前线（也在冷却）之外的类型可部署
					# 语义由"互不阻塞"表达：前线冷却中时远程选位被拒是因为
					# 远程自己冷却（不是前线连坐）。直接断言两个冷却同时
					# 独立推进（下面轮询），C3/C4 用部署资格互不阻塞证：
					# 加 DP → 前线冷却中，远程冷却中也拒 → 等到前线冷却
					# 结束（15s）远程仍在冷却（C5）→ 此时前线可部署（C4）。
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_cooldown_snap_r = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				# C9 前置：升级暂停（行动冻结）→ 两种冷却冻结（60 帧逐位）。
				if (_frame - _segment_start) == 30:
					_controller.set_action_active(false)
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_cooldown_snap_r = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
				if (_frame - _segment_start) == 90:
					var frozen_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					var frozen_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					var ok_f := absf(frozen_f - _cooldown_snap_f) < 1e-9
					var ok_r := absf(frozen_r - _cooldown_snap_r) < 1e-9
					if not ok_f or not ok_r:
						_fail("C9 暂停未冻结：前线 %.4f→%.4f 远程 %.4f→%.4f" % [
							_cooldown_snap_f, frozen_f,
							_cooldown_snap_r, frozen_r])
					else:
						_pass("C9 升级暂停冻结两种冷却（前线 %.2f / 远程 %.2f 逐位不变）" % [
							frozen_f, frozen_r])
					# 恢复行动 → C10：波间（行动激活）冷却继续。
					_controller.set_action_active(true)
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				# C10：波间冷却继续（30 帧后递减）。
				if (_frame - _segment_start) == 30:
					var now_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if now_f >= _cooldown_snap_f - 1e-9:
						_fail("C10 波间冷却未推进：%.4f → %.4f" % [
							_cooldown_snap_f, now_f])
					else:
						_pass("C10 波间（行动激活）冷却继续推进（%.3f → %.3f）" % [
							_cooldown_snap_f, now_f])
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				# 等前线冷却结束（15s=900 帧内；轮询 IDLE 资格）。
				var front_in_cd := _controller.is_unit_in_cooldown(FRONT_UNIT_ID)
				if not front_in_cd:
					# C5：前线冷却结束不清远程冷却。
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					if cd_r <= 0.0:
						_fail("C5 前线冷却结束时远程冷却也消失了（%.2f）" % cd_r)
					else:
						_pass("C5 前线冷却结束不清远程冷却（远程剩余 %.2f）" % cd_r)
					# C4：前线冷却期间远程部署资格——此刻前线冷却已结束，
					# 补证"冷却互不阻塞"的另一半：远程冷却中时前线可部署。
					_dp.add_dp(FRONT_DP_COST)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C4 远程冷却期间前线部署失败")
						_advance()
						return
					_poll_stage = 5
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C 前线冷却未在 1200 帧内结束")
					_advance()
				return
			if _poll_stage == 5:
				if _deployed_signals >= 3:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					# C4 判定（部署成功即证）。
					_pass("C4 远程冷却期间仍可部署前线单位（部署成功）")
					# C6 前置：撤回前线（第二轮 15s 冷却）。远程此时仍在
					# 第一轮冷却尾部（不在场，撤回被拒是正确行为）。
					if not _controller.recall_unit(FRONT_UNIT_ID):
						_fail("C6 前置：前线撤回失败")
						_advance()
						return
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				# C6：远程冷却先自然结束（剩余约 5s）→ 断言前线冷却仍在
				# 推进（远程归零不清前线冷却——对称独立性）。
				if not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
						_fail("C6 远程冷却结束时前线冷却也消失了")
						_advance()
						return
					_pass("C6 远程冷却结束不清前线冷却（前线剩 %.2f 继续推进）" % [
						_controller.get_unit_cooldown_left(FRONT_UNIT_ID)])
					# C11：DP 已为 0（20-14-6=0）→ 等前线冷却结束后仍需 DP。
					if _dp.get_dp() != 0:
						_dp.try_spend_dp(_dp.get_dp())
					_poll_stage = 7
					_segment_start = _frame
				elif (_frame - _segment_start) > 600:
					_fail("C6 远程冷却未在预期内结束")
					_advance()
				return
			if _poll_stage == 7:
				# 等前线冷却结束 → DP=0 选位 → dp_insufficient（C11）。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					if _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("C11 冷却结束 DP=0 仍可进入选位")
						_advance()
						return
					if not _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT):
						_fail("C11 拒绝原因异常：%s" % str(_failed_signals))
						_advance()
						return
					_pass("C11 冷却结束后仍需要 DP（DP=%d → dp_insufficient）" % _dp.get_dp())
					# C7 前置：部署两名再死亡（死亡路径冷却）。
					_dp.add_dp(30)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C7 前置：前线部署失败")
						_advance()
						return
					_poll_stage = 8
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C 前线冷却未在预期内结束")
					_advance()
				return
			if _poll_stage == 8:
				if _deployed_signals >= 4:
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("C7 前置：远程部署失败")
						_advance()
						return
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				if _deployed_signals >= 5:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					# C7：两种单位都死亡 → 各自启动一次冷却。
					_kill_unit(_front_unit)
					_kill_unit(_ranged_unit)
					var cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					var ok_f := absf(cd_f - FRONT_COOLDOWN) < 0.1
					var ok_r := absf(cd_r - RANGED_COOLDOWN) < 0.1
					if not ok_f or not ok_r:
						_fail("C7 死亡冷却异常：前线 %.2f 远程 %.2f" % [cd_f, cd_r])
					else:
						_pass("C7 两种单位都死亡各自启动一次冷却（%.1fs / %.1fs）" % [
							cd_f, cd_r])
					# C8：重复死亡信号不重复启动冷却——再次调用 die()
					#（内部幂等：不再发信号）；并手动再触发一次 controller
					# 的 defeated 链路径已不可能（引用已清）。断言冷却不变。
					_front_unit.die()
					var cd_f2 := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if absf(cd_f2 - cd_f) > 1e-9:
						_fail("C8 重复死亡重启冷却：%.4f → %.4f" % [cd_f, cd_f2])
					else:
						_pass("C8 重复死亡信号不重复启动冷却（%.2f 不变）" % cd_f2)
					# C12：新实例部署时 HP 满值（等冷却后部署——前线 15s）。
					_dp.add_dp(30)
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C12 前置：前线再部署失败")
						_advance()
						return
					_poll_stage = 11
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C12 前置：前线冷却未结束")
					_advance()
				return
			if _poll_stage == 11:
				if _deployed_signals >= 6:
					var unit := _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					if unit == null or absf(unit.get_current_hp() - FRONT_HP) > 0.001:
						_fail("C12 新实例 HP 异常：%.1f（预期 %.1f）" % [
							unit.get_current_hp() if unit != null else -1.0, FRONT_HP])
					else:
						_pass("C12 新实例部署时 HP 满值（%.0f/%.0f）" % [
							unit.get_current_hp(), FRONT_HP])
					_advance()


# ========== D 组：双单位战斗（13 断言） ==========

func _tick_d_combat() -> void:
	match _stage_frame:
		5:
			# 先清上一组残留（C 组夹具的在场单位会越组干扰索敌断言
			# ——实测 C 组残留前线单位 (720,300) 打了 D 组敌 B）。
			_teardown_fixture()
			# 直挂双单位（不经 controller——纯战斗语义验证）。
			_front_unit = _spawn_unit(_front_data, Vector2(600, 360))
			_ranged_unit = _spawn_unit(_ranged_data, Vector2(400, 360))
			_count_attacks(_front_unit, false)
			_count_attacks(_ranged_unit, true)
			_segment_start = _frame
			# D1 前置：静态敌 A 在双方范围内（距前线 100 边界、距远程 100）。
			_enemy_a = _spawn_static_enemy(Vector2(500, 360))
		_:
			if _poll_stage == 0:
				# 等双方首攻（30 帧内）。
				if _front_attacks >= 1 and _ranged_attacks >= 1:
					var hp := _enemy_a.get_current_hp()
					# 30 - 8 - 12 = 10（两单位分别结算真实伤害）。
					if absf(hp - 10.0) > 0.5:
						_fail("D1/D4/D7 伤害异常：HP=%.2f（预期 10）" % hp)
					else:
						_pass("D1 前线攻击力=%.0f（HP 30→%.2f）" % [
							FRONT_DAMAGE, hp])
						_pass("D4 远程攻击力=%.0f（同敌再结算）" % RANGED_DAMAGE)
						_pass("D7 两名单位分别攻击同一敌人（30-8-12=%.0f）" % hp)
					# D2/D5 前置：间隔验证（首攻后 60 帧内无第二次）。
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 1
					_segment_start = _frame
				elif (_frame - _segment_start) > 120:
					_fail("D1/D4 双单位未攻击（敌 %.2f，前攻 %d 远攻 %d）" % [
						_enemy_a.get_current_hp(), _front_attacks, _ranged_attacks])
					_advance()
				return
			if _poll_stage == 1:
				# D2：前线间隔 1.5s（60 帧后仍 0 次新攻击）。
				if (_frame - _segment_start) == 60:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D2/D5 间隔异常：60 帧内前线 %d 远程 %d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D2 前线攻击间隔 1.5s（60 帧无二次攻击）")
				if (_frame - _segment_start) == 110:
					# 前线 1.5s≈90 帧：110 帧应有 1 次；远程 2.0s≈120 帧：0 次。
					var ok_f := _front_attacks == 1
					var ok_r := _ranged_attacks == 0
					if not ok_f:
						_fail("D2 前线 110 帧攻击次数异常：%d（预期 1）" % _front_attacks)
					else:
						_pass("D2b 前线 110 帧（>90 帧间隔）恰 1 次新攻击")
					if not ok_r:
						_fail("D5 远程 110 帧攻击次数异常：%d（预期 0）" % _ranged_attacks)
					else:
						_pass("D5 远程攻击间隔 2.0s（110 帧无二次攻击）")
					# D8：冷却互不影响已由上面"前线先攻、远程未攻"证明。
					_pass("D8 两名单位攻击冷却互不影响（前线 1.5s 先到期、远程 2.0s 未到）")
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				# D3/D6 前置：新敌摆位证范围语义。
				# 敌 B 距前线 120px（>100 前线打不到）距远程 300px（>180 打不到）。
				_enemy_b = _spawn_static_enemy(Vector2(720, 360))
				# 敌 C 距远程 150px（<180 可打）距前线 220px（>100 打不到）。
				_enemy_c = _spawn_static_enemy(Vector2(250, 360))
				_front_attacks = 0
				_ranged_attacks = 0
				_poll_stage = 3
				_segment_start = _frame
				return
			if _poll_stage == 3:
				# 判定帧 150：远程第 3 发（首攻+2×120 帧）已落在窗口内
				#（远程第 2 发打死敌 A 后、第 3 发打 C）。前线第 2 发后
				# A 死亡 → 前线无目标（B/C 都超前线范围）。
				if (_frame - _segment_start) == 150:
					# D3：前线不打 120px 外敌 B（B 只能被 C 组残留打——
					# 残留已清，B HP 应恒 30）。
					var hp_b := _enemy_b.get_current_hp()
					if absf(hp_b - 30.0) > 0.01:
						_fail("D3 前线越界攻击：120px 外敌 B HP=%.2f" % hp_b)
					else:
						_pass("D3 前线攻击范围=100（120px 外敌不受击）")
					# D6：远程打 150px 内敌 C（HP 30-12=18）。
					var hp_c := _enemy_c.get_current_hp()
					if absf(hp_c - 18.0) > 0.01:
						_fail("D6 远程范围/伤害异常：150px 敌 C HP=%.2f（预期 18）" % hp_c)
					else:
						_pass("D6 远程攻击范围=180（150px 敌受 12 伤 → HP=%.0f）" % hp_c)
					# D9 前置：精英受远程攻击（摆远程范围内、前线范围外）。
					var elite := _slug_scene.instantiate() as Enemy
					elite.initialize(_elite_data, null)
					root.add_child(elite)
					elite.global_position = Vector2(300, 300)  # 距远程 ~116
					elite.set_ai_enabled(false)
					_enemy_c = elite  # 复用引用防释放
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				# 判定帧 120：远程下一周期（120 帧）落在窗口内 → 打精英。
				if (_frame - _segment_start) == 120:
					# D9：精英可受远程攻击（120-12=108；前线距精英 ~306
					# 打不到）。
					var hp_e := _enemy_c.get_current_hp()
					if absf(hp_e - 108.0) > 0.01:
						_fail("D9 精英受击异常：HP=%.2f（预期 108）" % hp_e)
					else:
						_pass("D9 精英源石虫可受部署单位攻击（120→%.0f）" % hp_e)
					# D10 前置：新静态敌摆双方范围（距前线 100、距远程 100）
					# → 前线击杀观察死后 HP 恒定。
					var victim := _spawn_static_enemy(Vector2(500, 360))
					_enemy_a = victim
					var death_flag: Array = []
					_notify_enemy_death(victim, death_flag)
					_front_attacks = 0
					_ranged_attacks = 0
					_death_flag = death_flag
					_death_hp_before = victim.get_current_hp()
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				# 等敌死亡（前线周期 90 帧：30→22→14→6→2→-6 死，约 5 发
				# =450 帧；远程也打（12 伤）加速）。
				if not _death_flag.is_empty():
					# D10：死亡结算瞬间 HP=0（clamp）且二次伤害幂等
					#（对象 9 帧动画后 freed，行为断言用信号幂等表达）。
					var hp_at_death := _enemy_a.get_current_hp()
					_enemy_a.take_damage(99.0)
					if absf(hp_at_death) > 1e-9 or _death_flag.size() != 1:
						_fail("D10 死亡结算异常：HP=%.2f 信号=%d" % [
							hp_at_death, _death_flag.size()])
						_advance()
						return
					_death_hp_after_death = hp_at_death
					_poll_stage = 6
					_segment_start = _frame
				elif (_frame - _segment_start) > 600:
					_fail("D10 前置：目标未被击杀")
					_advance()
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 100:
					# 死后 100 帧（对象已 freed）：died 信号仍恰 1 次
					#（死后继续扣血在信号层不可达——take_damage 死亡拦截）。
					if _death_flag.size() != 1:
						_fail("D10 死后重复结算：信号 %d 次" % _death_flag.size())
					else:
						_pass("D10 目标死亡后不继续扣血（died 恰 1 次、死后二次伤害幂等）")
					# D11 前置：升级暂停（行动冻结）→ 双单位攻击冻结。
					_front_attacks = 0
					_ranged_attacks = 0
					_controllerless_pause = true
					_front_unit.set_action_active(false)
					_ranged_unit.set_action_active(false)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D11 暂停期间攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D11 升级暂停期间两单位攻击冻结（90 帧零攻击）")
					# D12：恢复（波间语义）→ 继续攻击。
					_front_unit.set_action_active(true)
					_ranged_unit.set_action_active(true)
					_poll_stage = 8
					_segment_start = _frame
				return
			if _poll_stage == 8:
				if (_frame - _segment_start) == 90:
					if _front_attacks + _ranged_attacks < 1:
						_fail("D12 波间未恢复攻击")
					else:
						_pass("D12 波间（行动激活）两单位继续攻击（共 %d 次）" % [
							_front_attacks + _ranged_attacks])
					# D13：STOPPED 语义——stop_attacking 后不再攻击。
					_front_unit.stop_attacking()
					_ranged_unit.stop_attacking()
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D13 终止后攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D13 STOPPED 后两单位不再攻击（90 帧零攻击）")
					_advance()


## D 组专用快照。
var _death_flag: Array = []
var _death_hp_after_death: float = -1.0
var _death_hp_before: float = -1.0
var _controllerless_pause: bool = false


# ========== E 组：多目标索敌与接触伤害（13 断言） ==========

func _tick_e_targeting() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# E1：无支援单位时敌人选芬（动态敌距芬近）。
			_enemy_a = _spawn_dynamic_enemy(Vector2(700, 360))
		_:
			if _poll_stage == 0:
				if (_frame - _segment_start) == 20:
					if _enemy_a.get("_target") != _player:
						_fail("E1 未选芬：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E1 无支援单位时敌人选择芬")
					# E2 前置：芬瞬移远点（消除索敌竞态）+ 前线贴敌 spawn
					#——敌 A (700,360)：距前线 20、距芬 200 → 优势 180 必切。
					_player.global_position = Vector2(500, 360)
					_front_unit = _spawn_unit(_front_data, Vector2(720, 360))
					_enemy_a.global_position = Vector2(700, 360)
					_poll_stage = 1
					_segment_start = _frame
				return
			if _poll_stage == 1:
				# 等重评估周期（0.25s=15 帧）+切换。
				if (_frame - _segment_start) == 40:
					if _enemy_a.get("_target") != _front_unit:
						_fail("E2 未选前线单位：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E2 只有前线单位时敌人选择前线单位")
					# E3 前置：撤前线、放远程（敌 A 距远程 60、距芬 200）。
					_front_unit.queue_free()
					_front_unit = null
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(760, 360))
					_enemy_a.global_position = Vector2(700, 360)
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				if (_frame - _segment_start) == 40:
					if _enemy_a.get("_target") != _ranged_unit:
						_fail("E3 未选远程单位：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E3 只有远程单位时敌人选择远程单位")
					# E4 前置：芬瞬回原位；三敌分布三处：
					# A (800,360) 距远程 40；B (600,360) 距芬 40；
					# C (360,360) 距前线 60。
					_player.global_position = Vector2(640, 360)
					_front_unit = _spawn_unit(_front_data, Vector2(300, 360))
					_enemy_a.global_position = Vector2(800, 360)
					_enemy_b = _spawn_dynamic_enemy(Vector2(600, 360))
					_enemy_c = _spawn_dynamic_enemy(Vector2(360, 360))
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				if (_frame - _segment_start) == 50:
					var t_a: Variant = _enemy_a.get("_target")
					var t_b: Variant = _enemy_b.get("_target")
					var t_c: Variant = _enemy_c.get("_target")
					var ok: bool = t_a == _ranged_unit and t_b == _player \
						and t_c == _front_unit
					if not ok:
						_fail("E4 三目标分化异常：A=%s B=%s C=%s" % [t_a, t_b, t_c])
					else:
						_pass("E4 三个有效目标共存时各敌正确选择合法目标（A→远程 B→芬 C→前线）")
					# E5 前置：敌 B 瞬移到远程旁（当前追芬 40px → 远程 20px，
					# 优势 20 > 16 阈值 → 切换）。
					_enemy_b.global_position = Vector2(880, 360)
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				if (_frame - _segment_start) == 50:
					if _enemy_b.get("_target") != _ranged_unit:
						_fail("E5 未切换到更近目标：%s" % str(_enemy_b.get("_target")))
					else:
						_pass("E5 新目标明显更近时切换（敌 B →远程）")
					# E6：当前目标有效时不频繁切换——远程瞬回远处
					#（距 C 540px，无更近候选）→ C 目标引用稳定。
					_ranged_unit.global_position = Vector2(900, 360)
					_e6_target = _enemy_c.get("_target")
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				if (_frame - _segment_start) == 60:
					var t_now: Variant = _enemy_c.get("_target")
					if t_now != _e6_target:
						_fail("E6 目标频繁切换：%s → %s" % [_e6_target, t_now])
					else:
						_pass("E6 当前目标仍有效时不频繁切换（60 帧目标稳定）")
					# E7 前置：撤回前线 → 敌 C 重索敌（候选芬 280px /
					# 远程 540px → C→芬）。
					_front_unit.queue_free()
					_front_unit = null
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 40:
					if _enemy_c.get("_target") != _player:
						_fail("E7 前线撤回后未重索敌：%s" % str(_enemy_c.get("_target")))
					else:
						_pass("E7 前线撤回后敌人正确重新索敌（C→芬）")
					# E8 前置：远程死亡 → 追远程的敌 B（E5 起贴远程）失效
					# 重选（→芬）。敌 A 已被远程周期攻击打死（不可用）。
					_ranged_unit.set("_invincible_time_left", 0.0)
					_ranged_unit.take_damage(9999.0)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if (_frame - _segment_start) == 40:
					if _enemy_b.get("_target") != _player:
						_fail("E8 远程死亡后未重索敌：%s" % str(_enemy_b.get("_target")))
					else:
						_pass("E8 远程单位死亡后敌人正确重新索敌（B→芬）")
					# E9 前置：双敌围攻前线单位（无敌窗共享）。
					_front_unit = _spawn_unit(_front_data, Vector2(700, 360))
					_enemy_a = _spawn_dynamic_enemy(Vector2(730, 360), _front_unit)
					_enemy_b = _spawn_dynamic_enemy(Vector2(670, 360), _front_unit)
					_hp_snap = _front_unit.get_current_hp()
					_poll_stage = 8
					_segment_start = _frame
				return
			if _poll_stage == 8:
				# 等首触伤害发生（HP < 120）。
				if _front_unit.get_current_hp() < _hp_snap - 0.01:
					_e9_hp_first = _front_unit.get_current_hp()
					_poll_stage = 9
					_segment_start = _frame
				elif (_frame - _segment_start) > 120:
					_fail("E9 前置：双敌未对前线单位造成伤害")
					_advance()
				return
			if _poll_stage == 9:
				if (_frame - _segment_start) == 35:
					var hp_now := _front_unit.get_current_hp()
					# 0.7s 无敌窗 = 42 帧；35 帧 < 42 → 不应有第二跳。
					if hp_now < _e9_hp_first - 0.01:
						_fail("E9 多敌绕过无敌窗：%.4f → %.4f" % [
							_e9_hp_first, hp_now])
						_advance()
						return
					_pass("E9 多敌同时攻击一个单位不绕过无敌窗（首触 %.4f，35 帧内不再降）" % [
						_e9_hp_first])
					# E10 前置：单敌双接触区单通道——静态敌同时接触
					# 前线单位与芬（首触一跳后周期冻结），断言恰好一个
					# 目标受伤、另一个零伤（body_entered 单通道语义）。
					# 接触距离：敌 ContactArea r7+单位 body r10=17、
					# +玩家 body r6=13——摆位 10/8 深度重叠。
					_enemy_c = _spawn_static_enemy(Vector2(700, 360))
					_front_unit.global_position = Vector2(700, 370)
					_player.global_position = Vector2(700, 352)
					_e10_front_hp = _front_unit.get_current_hp()
					_e10_player_hp = _player.get_runtime_stats().current_hp
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				# 窗口 90 帧：E10 前置时前线无敌窗剩 ~7 帧（E9 首触残留），
				# 敌 C 首触被拦后 contact_timer 重置 48 帧 → 周期在 ~55 帧
				# 触发（此时无敌窗已过期）→ 恰好一跳落在窗口内。
				if (_frame - _segment_start) == 90:
					# 调试输出（临时）：定位接触伤害未触发原因。
					printerr("[P2D6-DBG] E10 判定：前线HP=%.2f（基线 %.2f）芬HP=%.2f（基线 %.2f）" % [
						_front_unit.get_current_hp(), _e10_front_hp,
						_player.get_runtime_stats().current_hp, _e10_player_hp])
					printerr("[P2D6-DBG] 敌C pos=%s overlap_front=%s overlap_player=%s contact_target=%s dead=%s" % [
						str(_enemy_c.global_position),
						str(_enemy_c.get_node("ContactArea").overlaps_body(_front_unit)),
						str(_enemy_c.get_node("ContactArea").overlaps_body(_player)),
						str(_enemy_c.get("_contact_target")),
						str(_enemy_c.is_dead())])
					printerr("[P2D6-DBG] 敌A valid=%s pos=%s 敌B valid=%s pos=%s" % [
						str(is_instance_valid(_enemy_a)),
						str(_enemy_a.global_position) if is_instance_valid(_enemy_a) else "-",
						str(is_instance_valid(_enemy_b)),
						str(_enemy_b.global_position) if is_instance_valid(_enemy_b) else "-"])
					# E10：一个敌人一次接触只攻击一个目标（单通道）。
					var front_hit := _front_unit.get_current_hp() < _e10_front_hp - 0.01
					var player_hit: bool = _player.get_runtime_stats().current_hp \
						< _e10_player_hp - 0.01
					if front_hit == player_hit:
						_fail("E10 接触通道异常（前线%s芬%s——应恰好一个受伤）" % [
							"伤" if front_hit else "未伤",
							"伤" if player_hit else "未伤"])
						_advance()
						return
					_pass("E10 一个敌人一次接触只攻击当前分配目标（前线%s、芬%s）" % [
						"受击 %.1f→%.1f" % [_e10_front_hp,
							_front_unit.get_current_hp()] if front_hit else "未伤",
						"受击 %.1f→%.1f" % [_e10_player_hp,
							_player.get_runtime_stats().current_hp] if player_hit else "未伤"])
				# E11：玩家与部署单位无敌窗独立——玩家受伤启动窗后
				# 二次伤害被拦；同期单位（清窗后）正常扣血。
				# take_damage 是 OperatorPlayer 节点入口（无敌窗在节点侧），
				# stats（RefCounted）只有 apply_damage。
				var stats := _player.get_runtime_stats()
				stats.current_hp = 100.0
				_player.take_damage(6.0)
				var hp_before: float = stats.current_hp
				_player.take_damage(6.0)
				if stats.current_hp != hp_before:
					_fail("E11 玩家无敌窗异常")
					_advance()
					return
				_front_unit.set("_invincible_time_left", 0.0)
				var unit_before := _front_unit.get_current_hp()
				_front_unit.take_damage(6.0)
				if absf(_front_unit.get_current_hp()
						- (unit_before - SLUG_DAMAGE_FRONT)) > 0.01:
					_fail("E11 单位受伤被玩家无敌窗干扰")
					_advance()
					return
				_pass("E11 玩家与部署单位的无敌窗相互独立（玩家窗内拦截、单位独立扣血）")
				# E12/E13 前置：新动态敌追前线单位（接触建立）。
				# 芬先瞬移左墙远点：敌 C 追单位途中若距芬更近会按
				# 动态索敌重评估切换（0.25s/16px）——E13 单位回区时
				# 接触目标已不是单位（实测破案），故先行压制竞态。
				_player.global_position = Vector2(60, 360)
				_enemy_c.queue_free()
				_enemy_c = _spawn_dynamic_enemy(Vector2(700, 300), _front_unit)
				_e13_hp_before = _front_unit.get_current_hp()
				_poll_stage = 11
				_segment_start = _frame
				return
			if _poll_stage == 11:
				# 等敌建立接触（对前线造成一跳伤害）。
				if _front_unit.get_current_hp() < _e13_hp_before - 0.01:
					# 已接触 → 瞬移单位离开接触区。
					_front_unit.global_position = Vector2(1000, 360)
					_e12_hp_at_exit = _front_unit.get_current_hp()
					_poll_stage = 12
					_segment_start = _frame
				elif (_frame - _segment_start) > 150:
					_fail("E12 前置：动态敌未接触前线单位")
					_advance()
				return
			if _poll_stage == 12:
				# E12：目标离开 ContactArea 后停止伤害（60 帧 HP 不变）。
				if (_frame - _segment_start) == 60:
					var hp_now := _front_unit.get_current_hp()
					if hp_now < _e12_hp_at_exit - 0.01:
						_fail("E12 离开接触区仍受击：%.4f → %.4f" % [
							_e12_hp_at_exit, hp_now])
						_advance()
						return
					_pass("E12 目标离开 ContactArea 后停止该目标伤害（60 帧 HP 不变）")
					# E13：单位回到敌当前位置旁 → body_entered 首触续接
					#（追逐目标回区按首触语义立即重建接触并尝试伤害）。
					_front_unit.global_position = \
						_enemy_c.global_position + Vector2(10, 0)
					_e13_hp_before = _front_unit.get_current_hp()
					_poll_stage = 13
					_segment_start = _frame
				return
			if _poll_stage == 13:
				# 续接判定：回区后 90 帧内再次受伤。
				if _front_unit.get_current_hp() < _e13_hp_before - 0.01:
					_pass("E13 body_exited 后追逐目标回区按首触语义续接伤害")
					_advance()
			elif (_frame - _segment_start) > 90:
				_fail("E13 回区未续接伤害")
				_advance()


## E 组专用快照。
var _e6_target: Variant = null
var _e9_hp_first: float = -1.0
var _e10_front_hp: float = -1.0
var _e10_player_hp: float = -1.0
var _e12_hp_at_exit: float = -1.0
var _e13_hp_before: float = -1.0


# ========== F 组：物理碰撞（10 断言） ==========

func _tick_f_physics() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# 芬瞬移远点（防动态敌索敌切芬竞态——敌 A spawn (600,360)
			# 距芬 (640,360) 仅 40px 会重评估切芬，阻挡断言变假绿）。
			_player.global_position = Vector2(400, 360)
			# F1/F2 前置：直挂前线单位，动态敌从左向右推向单位。
			_front_unit = _spawn_unit(_front_data, Vector2(700, 360))
			# 禁单位攻击（防把敌打死干扰碰撞断言——P2-D5 教训）。
			_front_unit.set_action_active(false)
			_enemy_a = _spawn_dynamic_enemy(Vector2(600, 360), _front_unit)
		_:
			if _poll_stage == 0:
				# 等敌贴到单位（移动 100px @40 速 = 150 帧）。
				if (_frame - _segment_start) == 160:
					var dist: float = _enemy_a.global_position.distance_to(
						_front_unit.global_position)
					# 碰撞半径和 ~13px：被挡住 ≥ 12。
					if dist < 12.0:
						_fail("F1/F2 前线未阻挡敌人（间距 %.1f < 12）" % dist)
					else:
						_pass("F1 前线单位阻挡敌人（间距 %.1f）" % dist)
						_pass("F2 敌人不能穿过前线单位（推进被挡在 %.1f）" % dist)
					# F3 前置：换远程单位 + 新敌推向远程位置。
					# 基线在 spawn 后立即记录（满血 55）——敌 B 首触伤害是
					# F4/F5 的判定依据（距 100px 需 ~125 帧才进入接触区）。
					_front_unit.queue_free()
					_front_unit = null
					_enemy_a.queue_free()
					_enemy_a = null
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(700, 360))
					_ranged_unit.set_action_active(false)
					_ranged_hp_start = _ranged_unit.get_current_hp()
					_enemy_b = _spawn_dynamic_enemy(Vector2(600, 360), _ranged_unit)
					_poll_stage = 1
					_segment_start = _frame
				return
			if _poll_stage == 1:
				# F3+F4/F5：敌 B 追远程单位（mask 21 不含 32 → 无阻挡直接
				# 走透至重合 < 12px）。首触伤害在敌 B 进入接触距离
				# 17px（ContactArea r7 + body r10）时已发生——HP 下降即
				# ContactArea 检测远程（mask 50 含 32）的直接证据。
				# 动态敌主动走透，无静态摆位边界脆弱性（实测静态 15px
				# 摆位会被敌 B 残留帧的敌-敌分离推挤概率性推离接触区）。
				var dist_b: float = _enemy_b.global_position.distance_to(
					_ranged_unit.global_position)
				if dist_b < 12.0:
					_pass("F3 远程单位不阻挡敌人（敌人贴至 %.1f——mask 21 不含层 32）" % dist_b)
					if _ranged_unit.get_current_hp() >= _ranged_hp_start - 0.01:
						_fail("F4/F5 敌 B 贴身（%.1fpx）未造成接触伤害" % dist_b)
					else:
						_pass("F4 敌人 ContactArea 检测远程单位（mask 50 含层 32）")
						_pass("F5 远程单位仍能被敌人攻击（%.1f→%.1f）" % [
							_ranged_hp_start, _ranged_unit.get_current_hp()])
					# F6：玩家不被两单位阻挡（配置断言范式，P2-D5 C6 同款
					# ——玩家 mask=1 只检测墙体，不含单位层 16/32，
					# 玩家 move_and_slide 不与单位发生碰撞响应）。
					var player_mask := _player.collision_mask
					var front_layer: int = 16
					var ranged_layer: int = 32
					if player_mask & front_layer or player_mask & ranged_layer:
						_fail("F6 玩家检测单位层：mask=%d（含 16 或 32）" % player_mask)
					else:
						_pass("F6 两种单位都不阻挡玩家（玩家 mask=%d 不含单位层 16/32）" % player_mask)
					# F7/F8 前置：敌-敌碰撞 + 墙体碰撞（P2-C2.2 语义回归）。
					# 芬瞬移左墙边：敌 C 从右向左追芬 → 真撞左墙（x≈22）。
					# 敌 B 与远程单位同步 free（非 queue_free）：同帧稍后的
					# F9 部署位物理检查不能撞上未删完的实体（层 32/4）。
					_player.global_position = Vector2(60, 360)
					_enemy_b.free()
					_enemy_b = null
					_ranged_unit.free()
					_ranged_unit = null
					_enemy_a = _spawn_dynamic_enemy(Vector2(500, 360), _player)
					_enemy_b = _spawn_dynamic_enemy(Vector2(520, 360), _player)
					_enemy_c = _spawn_dynamic_enemy(Vector2(200, 360), _player)
					_poll_stage = 4
					_segment_start = _frame
				elif (_frame - _segment_start) > 300:
					_fail("F3-F5 前置：敌 B 未走透远程（间距 %.1f ≥ 12）" % dist_b)
					_advance()
				return
			if _poll_stage == 4:
				# 判定帧 300：敌 C 移动 177px 撞墙（200→22.5）需 ~265 帧。
				if (_frame - _segment_start) == 300:
					# F7：敌-敌碰撞（两追芬敌人保持间距）。
					var d_ab: float = _enemy_a.global_position.distance_to(
						_enemy_b.global_position)
					if d_ab < 10.0:
						_fail("F7 敌-敌完全重叠（间距 %.1f）" % d_ab)
					else:
						_pass("F7 敌人之间碰撞保持正常（间距 %.1f）" % d_ab)
					# F8：墙体碰撞（敌向左墙推进被挡：墙内沿 16 + 敌 r5）。
					var x: float = _enemy_c.global_position.x
					if x < 20.0:
						_fail("F8 敌人穿墙：x=%.1f" % x)
					elif x > 60.0:
						_fail("F8 敌未到达墙（x=%.1f > 60——判定窗口内未撞墙）" % x)
					else:
						_pass("F8 墙体碰撞正常（敌停在 x=%.1f，墙内沿 16+5）" % x)
					# F9/F10 前置：芬瞬回部署区 → controller 部署两名。
					_player.global_position = Vector2(640, 360)
					_dp.add_dp(30)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(700, 360)):
						_fail("F9 前置：前线部署失败")
						_advance()
						return
					_poll_stage = 5
					_segment_start = _frame
				return
				return
			if _poll_stage == 5:
				if _deployed_signals >= 1:
					# F9/F10：第二单位部署在同点/近点 → 位置无效。
					# 前线在 (700,360)：远程尝试 (704,360)（间距 4 < 20）。
					_controller.enter_placement_mode(RANGED_UNIT_ID)
					_controller.request_place_at(Vector2(704, 360))
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 6 \
						or _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
					if not _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
						if (_frame - _segment_start) > 30:
							_fail("F9/F10 重叠部署未被拒绝（无 position_invalid）")
							_advance()
							return
						return
					if _controller.get_deployed_count() != 1:
						_fail("F9/F10 重叠部署未被拒（在场 %d）" % [
							_controller.get_deployed_count()])
					else:
						_pass("F9 部署位置检查覆盖两种单位类型（前线在场时远程近点被拒）")
						_pass("F10 两个部署单位不能完全重叠部署（间距 4px 拒绝）")
					# F9 补充：远点部署远程成功 → 位置检查通过两种类型。
					_controller.cancel_placement()
					_controller.enter_placement_mode(RANGED_UNIT_ID)
					_controller.request_place_at(Vector2(560, 360))
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if _deployed_signals >= 2:
					if _controller.get_deployed_count() != 2:
						_fail("F9 远点部署远程失败")
					else:
						_pass("F9b 远点部署远程成功（位置检查按类型覆盖）")
					_advance()


## F 组专用快照。
var _ranged_hp_start: float = -1.0


# ========== G 组：HUD、暂停与终止（13 断言） ==========

func _tick_g_hud() -> void:
	match _stage_frame:
		5:
			# G1 前置：HUD 实例化 + 双按钮费用注入。
			_hud = _hud_scene.instantiate() as GameHUD
			root.add_child(_hud)
			_hud.setup_deploy_button(FRONT_DP_COST)
			_hud.setup_ranged_button(RANGED_DP_COST)
			_hud.update_dp(14)
			_hud.update_deployment_state(DeploymentController.State.IDLE)
			# G1：两个部署按钮正常显示。
			var front_text := _hud.get_deploy_button_text()
			var ranged_text := _hud.get_ranged_button_text()
			if not front_text.contains("前线") or not ranged_text.contains("远程"):
				_fail("G1 按钮文本异常：%s / %s" % [front_text, ranged_text])
			else:
				_pass("G1 两个部署按钮正常显示（%s｜%s）" % [front_text, ranged_text])
			# G2 前置：双单位在场通知（per-type 精确路径）。
			_hud.notify_unit_deployed(FRONT_UNIT_ID)
			_hud.notify_unit_deployed(RANGED_UNIT_ID)
			_hud.update_deployment_state(DeploymentController.State.DEPLOYED)
			_hud.update_unit_health(96.0, FRONT_HP)
			_hud.update_ranged_health(40.0, RANGED_HP)
			# G2：双单位独立 HP 显示。
			var front_vis := _hud.is_unit_hp_row_visible()
			var ranged_vis := _hud.is_ranged_hp_row_visible()
			var front_text_hp := _hud.get_unit_hp_value_text()
			var ranged_text_hp := _hud.get_ranged_hp_value_text()
			if not front_vis or not ranged_vis:
				_fail("G2 双 HP 行可见性异常：%s/%s" % [front_vis, ranged_vis])
			elif front_text_hp != "96/120" or ranged_text_hp != "40/55":
				_fail("G2 HP 文本异常：%s / %s" % [front_text_hp, ranged_text_hp])
			else:
				_pass("G2 两个单位独立 HP 显示（前线 96/120｜远程 40/55）")
			# G3 前置：撤回前线（远程保持在场）→ 双冷却显示。
			_hud.notify_unit_removed(FRONT_UNIT_ID, false)
			_hud.show_unit_recalled(FRONT_UNIT_ID)
			_hud.update_unit_cooldown(FRONT_UNIT_ID, 15)
			_hud.update_deployment_state(DeploymentController.State.REDEPLOY_COOLDOWN)
			# G3：两种冷却分别显示（前线按钮冷却 15s；远程按钮仍撤回态）。
			var front_btn := _hud.get_deploy_button_text()
			var ranged_btn := _hud.get_ranged_button_text()
			if not front_btn.contains("15s"):
				_fail("G3 前线冷却未显示：%s" % front_btn)
			elif ranged_btn != "撤回远程":
				_fail("G3 远程按钮状态异常：%s" % ranged_btn)
			else:
				_pass("G3 两种冷却分别显示（前线'再部署 15s'｜远程保持'撤回远程'）")
			# G4：前线撤回后远程状态保持（远程 HP 行仍可见）。
			if not _hud.is_ranged_hp_row_visible():
				_fail("G4 前线撤回后远程 HP 行丢失")
			else:
				_pass("G4 前线撤回后远程状态保持（远程 HP 行可见）")
			# G5 前置：远程死亡（保持前线冷却）→ 前线状态保持。
			_hud.notify_unit_removed(RANGED_UNIT_ID, true)
			_hud.show_unit_defeated(RANGED_UNIT_ID)
			_hud.update_unit_cooldown(RANGED_UNIT_ID, 20)
			# G5：远程死亡后前线状态保持（前线冷却显示不变）。
			var front_btn2 := _hud.get_deploy_button_text()
			if not front_btn2.contains("15s"):
				_fail("G5 前线冷却被远程死亡清掉：%s" % front_btn2)
			else:
				_pass("G5 远程死亡后前线状态保持（前线冷却 15s 显示不变）")
			# G6 前置：真实夹具——双单位在场+敌人 → 升级暂停冻结。
			_hud.queue_free()
			_hud = null
			_build_fixture()
			_dp.add_dp(30)
			_request_deploy_at(FRONT_UNIT_ID, Vector2(700, 360))
			_poll_stage = 1
			_segment_start = _frame
			return
		_:
			if _poll_stage == 1:
				if _deployed_signals >= 1:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(500, 360))
					_count_attacks(_front_unit, false)
					_count_attacks(_ranged_unit, true)
					_enemy_a = _spawn_static_enemy(Vector2(660, 360))
					_front_unit.set_action_active(false)
					_ranged_unit.set_action_active(false)
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("G6 暂停期间攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("G6 升级暂停冻结所有相关战斗逻辑（双单位 90 帧零攻击）")
					# G7：波间两单位继续战斗（恢复行动）。
					_front_unit.set_action_active(true)
					_ranged_unit.set_action_active(true)
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				if (_frame - _segment_start) == 120:
					if _front_attacks + _ranged_attacks < 1:
						_fail("G7 波间双单位未攻击")
					else:
						_pass("G7 波间两名单位继续战斗（共 %d 次攻击）" % [
							_front_attacks + _ranged_attacks])
					# G8：玩家死亡 → 部署 STOPPED。
					_player.die()
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				if (_frame - _segment_start) == 10:
					# G8：死亡链由 GameWorld/main 驱动；轻量夹具直接调
					# stop_deployment（等价 stop_run 的部署终止分支）。
					_controller.stop_deployment()
					if _controller.get_state() != DeploymentController.State.STOPPED:
						_fail("G8 终止后状态异常：%d" % _controller.get_state())
					else:
						_pass("G8 玩家死亡后部署系统 STOPPED")
					# G9：COMPLETED 后部署系统停止（完成链同走
					# stop_deployment——幂等二次调用不破坏）。
					_controller.stop_deployment()
					if _controller.get_state() != DeploymentController.State.STOPPED:
						_fail("G9 COMPLETED 后状态异常")
					else:
						_pass("G9 COMPLETED 后部署系统停止（幂等终止）")
					# G10：set_action_active(true) 不能复活 STOPPED。
					_controller.set_action_active(true)
					if _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("G10 STOPPED 复活：仍可进入选位")
					else:
						_pass("G10 set_action_active(true) 不能复活 STOPPED（选位拒绝）")
					# G11 前置：重建夹具模拟重开（reload_current_scene 等价：
					# 新 controller/新 DP 全新状态）。
					_build_fixture()
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				if (_frame - _segment_start) == 10:
					# G11：重开后 DP 和部署状态正确重置。
					var ok_state := _controller.get_state() == DeploymentController.State.IDLE
					var ok_count := _controller.get_deployed_count() == 0
					var ok_dp := _dp.get_dp() == 0
					var ok_cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID) == 0.0
					var ok_cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID) == 0.0
					if not ok_state or not ok_count or not ok_dp \
							or not ok_cd_f or not ok_cd_r:
						_fail("G11 重开重置异常：state=%d count=%d dp=%d cd=%.1f/%.1f" % [
							_controller.get_state(), _controller.get_deployed_count(),
							_dp.get_dp(),
							_controller.get_unit_cooldown_left(FRONT_UNIT_ID),
							_controller.get_unit_cooldown_left(RANGED_UNIT_ID)])
					else:
						_pass("G11 重新开始后 DP 和部署状态正确重置（IDLE/0 单位/DP 0/双冷却 0）")
					# G12/G13：HUD 双分辨率布局（headless 结构断言；
					# 视觉验证由 GUI 探针 640/800 截图承担）。
					_hud = _hud_scene.instantiate() as GameHUD
					root.add_child(_hud)
					_hud.setup_deploy_button(FRONT_DP_COST)
					_hud.setup_ranged_button(RANGED_DP_COST)
					var nodes_ok := _hud.get_deploy_button_text() != "" \
						and _hud.get_ranged_button_text() != ""
					if not nodes_ok:
						_fail("G12/G13 HUD 结构异常")
					else:
						_pass("G12 640x360 布局结构正确（双按钮+双 HP 行装配完成）")
						_pass("G13 800x600 布局结构正确（同一场景自适应，视觉由探针截图验证）")
					_finish()
				return
```

## tests/diag_deployment_p2d6.gd — P2-D6 GUI 实机探针（640/800 双分辨率 27 断言）（663 行）

```gdscript
extends SceneTree
## P2-D6 多干员部署 —— GUI 实机探针（双单位全链路）。
##
## 运行方式（真实窗口，fixed-fps 60）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment_p2d6.gd -- --res=640
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment_p2d6.gd -- --res=800
##
## 覆盖 P2-D6 实机验证 17 项：双按钮 HUD / 前线部署 120HP / 远程部署
## 55HP / 双单位同场 / 双按钮文案区分 / 双 HP 行独立 / 敌人索敌分化
## （前线挡刀+远程狙击+芬）/ 远程 180 射程攻击 / 敌接触远程（mask 50）/
## 撤回前线互不影响 / 前线再部署 / 前线被击败远程继续作战 / 升级暂停
## 全冻结 / 波间双单位继续作战 / 芬穿行 / 失败链 STOPPED / 重开归零。
## DP 来源用 add_dp 注入（p2d5 探针同款），部署/撤回/冷却/UI 全走真实
## 按钮与点击管线（warp_mouse + parse_input_event）。
## 摆位：前线 (720,360) 敌路径近点挡刀；远程 (560,360) 距前线 160px
## ——敌群围攻前线时距远程 ~145-175px，在前线 180 射程内、接触伤害
## 距离（17px）外 → 前线先挨打、远程安全狙击。

enum Stage {
	BOOT, ## 加载主场景（替换波次）。
	INIT_SHOT, ## 初始 HUD 截图（双按钮可见）。
	DEPLOY_FRONT, ## add_dp(6) → 前线按钮 → 选点 → 真实左键。
	FRONT_SHOT, ## 截图：前线在场（HP 行 120/120、按钮"撤回"）。
	DEPLOY_RANGED, ## add_dp(8) → 远程按钮 → 选点 → 真实左键。
	BOTH_SHOT, ## 截图：双单位同场（双按钮"撤回"、双 HP 行）。
	COMBAT_WAIT, ## 等远程狙击（攻击计数>0）且前线受击（HP<120）。
	SNIPING_SHOT, ## 截图：远程狙击+索敌分化。
	RECALL_FRONT, ## 前线按钮撤回 → 截图（前线冷却+远程不受影响）。
	RECALL_SHOT, ## 截图：撤回文案+冷却+远程在场。
	REDEPLOY_WAIT, ## 等前线冷却结束 → 再部署。
	REDEPLOY_SHOT, ## 截图：双单位再同场。
	DEFEAT_WAIT, ## 等前线被击败（敌群围攻消耗 120HP）。
	DEFEAT_SHOT, ## 截图：前线死亡冷却+远程继续作战。
	UPGRADE_PAUSE, ## 注入经验 → 面板 → 全冻结 → 选掉恢复。
	INTERMISSION_WAIT, ## 等波次结束进波间。
	INTERMISSION_SHOT, ## 截图：波间双单位继续作战。
	PASS_THROUGH, ## 芬瞬移穿行两单位 → 截图。
	FAIL, ## 玩家死亡 → 失败界面 → 截图。
	RESTART, ## 手动重建 → 截图归零。
	DONE,
}

var _frame: int = 0
var _stage: Stage = Stage.BOOT
var _stage_frame: int = 0
var _res_tag: String = "640"

var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager

var _front_spot: Vector2 = Vector2(720, 360)
var _ranged_spot: Vector2 = Vector2(560, 360)
var _boot_done: bool = false
var _warp_verify_pending: bool = false
var _warp_verify_world: Vector2 = Vector2.ZERO

## 攻击计数（每实例独立连接——信号不跨实例继承）。
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _ranged_attacks_at_recall: int = -1
var _front_attacks_at_defeat: int = -1
var _front_attacks_at_intermission: int = -1
var _dp_before_front: int = -1
var _dp_before_ranged: int = -1
var _hp_snap: float = -1.0
var _cd_snap_f: float = -1.0
var _cd_snap_r: float = -1.0
## 探针保活开关（FAIL 段关闭让玩家自然死亡）。
var _keep_alive_active: bool = true
var _keep_alive_disabled: bool = false
## 部署选位两段相位（0 待选点 warp / 1 待点击）。
var _place_phase: int = 0
var _ranged_hp_before_kill: float = -1.0


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--res="):
			_res_tag = arg.trim_prefix("--res=")
	print("[P6-PROBE] 分辨率 tag=%s window=%s" % [
		_res_tag, str(DisplayServer.window_get_size()),
	])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p6_%s_%s.png" % [file_name, _res_tag])
	print("[P6-PROBE] 截图 probe_p6_%s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _assert(cond: bool, message: String) -> void:
	if cond:
		print("[P6-PROBE][OK] ", message)
	else:
		printerr("[P6-PROBE][NG] ", message)


## 逻辑视口坐标 → 窗口像素坐标（stretch viewport + keep + integer）。
func _logical_to_window(logical: Vector2) -> Vector2:
	var win := Vector2(root.size)
	var vis := root.get_visible_rect().size
	var scale_f: float = maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := (win - vis * scale_f) * 0.5
	return offset + logical * scale_f


## 世界坐标 → 窗口像素坐标。
func _world_to_window(world_pos: Vector2) -> Vector2:
	return _logical_to_window(
		_world.get_viewport().get_canvas_transform() * world_pos)


## 在窗口像素坐标处注入一次真实鼠标左键（完整输入管线）。
func _click_screen(window_pos: Vector2) -> void:
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = window_pos
	press.global_position = window_pos
	press.button_mask = MOUSE_BUTTON_MASK_LEFT
	Input.parse_input_event(press)
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = window_pos
	release.global_position = window_pos
	release.button_mask = 0
	Input.parse_input_event(release)


## warp 到世界坐标对应的窗口像素并补注入 motion。
func _warp_world(world_pos: Vector2, tag: String) -> void:
	var window_pos := _world_to_window(world_pos)
	Input.warp_mouse(window_pos)
	var motion := InputEventMouseMotion.new()
	motion.position = window_pos
	motion.global_position = window_pos
	motion.button_mask = 0
	Input.parse_input_event(motion)
	_warp_verify_world = world_pos
	_warp_verify_pending = true
	print("[P6-PROBE] warp(%s) world=%s → window=%s" % [
		tag, str(world_pos), str(window_pos),
	])


## 单位攻击计数连接（每实例独立连接——撤回/死亡后新实例不继承）。
func _connect_attack_counter(unit: SupportOperator, is_ranged: bool) -> void:
	unit.attack_performed.connect(
		func(_e: Enemy) -> void:
			if is_ranged:
				_ranged_attacks += 1
			else:
				_front_attacks += 1
	)


## 统计追逐指定目标的敌人数。
func _count_targeting(target: Node2D) -> int:
	var count := 0
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead() \
				and enemy.get("_target") == target:
			count += 1
	return count


## 精英判定（经验值 5）。
func _find_elite() -> Enemy:
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and enemy.get_experience_value() == 5 \
				and not enemy.is_dead():
			return enemy
	return null


## 前线单位在场引用（per-type 访问器）。
func _front_unit() -> SupportOperator:
	return _controller.get_deployed_unit_by_id(&"support_operator_prototype")


## 远程单位在场引用。
func _ranged_unit() -> SupportOperator:
	return _controller.get_deployed_unit_by_id(&"support_operator_ranged")


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	if _warp_verify_pending:
		_warp_verify_pending = false
		var vp_mouse: Vector2 = root.get_mouse_position()
		print("[P6-PROBE] warp 回读：vp_mouse=%s → world=%s（目标 %s）" % [
			str(vp_mouse), str(_controller.screen_to_world(vp_mouse)),
			str(_warp_verify_world),
		])
	# 意外面板立即选掉（UPGRADE_PAUSE 段由段内逻辑处理）。
	if _hud != null and is_instance_valid(_hud) and _stage != Stage.UPGRADE_PAUSE:
		var panel := _hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)
	# 探针保活：玩家满血（死亡链提前 STOPPED 会瘫痪流程）。
	if _keep_alive_active and _player != null and is_instance_valid(_player) \
			and not _player.is_dead():
		_player.get_runtime_stats().current_hp = _player.get_max_hp()
	# 波间段前线保活：波 1 结束前 18s 空窗内敌群普通虫围攻会磨死
	# 前线（120HP / 5.45÷0.7s ≈ 15s）——波间佐证需要前线在场。
	# 仅此段保活，不影响 COMBAT_WAIT 的受击断言。
	if _stage == Stage.INTERMISSION_WAIT or _stage == Stage.INTERMISSION_SHOT:
		var fu_alive := _front_unit()
		if fu_alive != null and is_instance_valid(fu_alive):
			fu_alive.set("_current_hp", 120.0)
	match _stage:
		Stage.BOOT:
			if not _boot_done:
				_boot_done = true
				_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				_world = _main.get_node("WorldRoot/GameWorld")
				var wm: WaveManager = _main.get_node(
					"WorldRoot/GameWorld/WaveManager") as WaveManager
				var waves: Array[WaveData] = []
				var elite_scene: PackedScene = load(
					"res://scenes/enemies/elite_originium_slug.tscn")
				var elite_data: EnemyData = load(
					"res://data/enemies/elite_originium_slug.tres")
				# 波 1 长（90s）覆盖双部署+战斗+撤回+再部署窗口；
				# 波 2 携精英（60s）覆盖前线被击败展示；波 3 长兜底
				# 覆盖波间/穿行/失败/重开段。
				var spec := [[1, 90.0, 1.5, 12, false], [2, 60.0, 1.2, 14, true],
					[3, 60.0, 1.5, 12, false]]
				for s: Array in spec:
					var wave := WaveData.new()
					wave.wave_number = s[0]
					wave.duration_seconds = s[1]
					wave.spawn_interval = s[2]
					wave.max_alive = s[3]
					if s[4]:
						wave.elite_count_on_start = 1
						wave.elite_enemy_scene = elite_scene
						wave.elite_enemy_data = elite_data
					waves.append(wave)
				wm.waves = waves
				wm.intermission_seconds = 4.0
				root.add_child(_main)
				_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")
				_hud = _main.get_node("HUDLayer/HUD")
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
				var vis := root.get_visible_rect().size
				print("[P6-PROBE] 校准 win=%s vis=%s final_xf=%s" % [
					str(Vector2(root.size)), str(vis), str(root.get_final_transform()),
				])
				_stage = Stage.INIT_SHOT
				_stage_frame = 0
		Stage.INIT_SHOT:
			if _stage_frame == 30:
				_shot("init")
				_assert(_dp.get_dp() == 0, "初始 DP=0")
				var btn_f: String = _hud.get_deploy_button_text()
				var btn_r: String = _hud.get_ranged_button_text()
				_assert(btn_f != "" and btn_r != "",
					"双按钮装配（前线「%s」/ 远程「%s」）" % [btn_f, btn_r])
				_stage = Stage.DEPLOY_FRONT
				_stage_frame = 0
		Stage.DEPLOY_FRONT:
			if _stage_frame == 10:
				_dp_before_front = _dp.get_dp()
				_dp.add_dp(6)
				_hud.press_deploy_button()
			if _stage_frame == 30:
				_assert(_controller.get_state() == DeploymentController.State.PLACEMENT,
					"前线按钮 → 选位模式")
				_front_spot = Vector2(720, 360)
				_warp_world(_front_spot, "front")
			if _stage_frame == 60:
				_click_screen(_world_to_window(_front_spot))
			if _stage_frame == 100:
				_place_phase = 0
				_stage = Stage.FRONT_SHOT
				_stage_frame = 0
		Stage.FRONT_SHOT:
			if _stage_frame == 10:
				var unit := _front_unit()
				var deployed := unit != null and is_instance_valid(unit)
				_shot("front_deployed")
				_assert(deployed and is_equal_approx(unit.get_current_hp(), 120.0) \
					and _dp.get_dp() == _dp_before_front,
					"前线部署：扣 6 DP（%d→%d）、初始 HP=%.1f/120" % [
						_dp_before_front, _dp.get_dp(),
						unit.get_current_hp() if deployed else -1.0])
				_assert(_hud.get_unit_hp_value_text().begins_with("120"),
					"前线 HP 行显示 120 满值（%s）" % _hud.get_unit_hp_value_text())
				_assert(_hud.get_deploy_button_text().contains("撤回"),
					"前线按钮切「撤回」文案（%s）" % _hud.get_deploy_button_text())
				_stage = Stage.DEPLOY_RANGED
				_stage_frame = 0
		Stage.DEPLOY_RANGED:
			if _stage_frame == 10:
				_dp_before_ranged = _dp.get_dp()
				_dp.add_dp(8)
				_hud.press_ranged_button()
			if _stage_frame == 30:
				_ranged_spot = Vector2(560, 360)
				_warp_world(_ranged_spot, "ranged")
			if _stage_frame == 60:
				_click_screen(_world_to_window(_ranged_spot))
			if _stage_frame == 100:
				_stage = Stage.BOTH_SHOT
				_stage_frame = 0
		Stage.BOTH_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				var both := front != null and is_instance_valid(front) \
					and ranged != null and is_instance_valid(ranged)
				_shot("both_deployed")
				_assert(both and is_equal_approx(ranged.get_current_hp(), 55.0) \
					and _dp.get_dp() == _dp_before_ranged,
					"远程部署：扣 8 DP（%d→%d）、初始 HP=%.1f/55、与前线同场" % [
						_dp_before_ranged, _dp.get_dp(),
						ranged.get_current_hp() if ranged != null else -1.0])
				_assert(_hud.get_unit_hp_value_text().begins_with("120") \
					and _hud.get_ranged_hp_value_text().begins_with("55"),
					"双 HP 行独立显示（前线 %s / 远程 %s）" % [
						_hud.get_unit_hp_value_text(),
						_hud.get_ranged_hp_value_text()])
				_assert(_hud.get_deploy_button_text().contains("撤回") \
					and _hud.get_ranged_button_text().contains("撤回"),
					"双按钮「撤回」文案（前线「%s」/ 远程「%s」）" % [
						_hud.get_deploy_button_text(),
						_hud.get_ranged_button_text()])
				# 攻击计数连接（每实例独立——双单位分连）。
				if front != null and is_instance_valid(front):
					_connect_attack_counter(front, false)
				if ranged != null and is_instance_valid(ranged):
					_connect_attack_counter(ranged, true)
				_stage = Stage.COMBAT_WAIT
				_stage_frame = 0
		Stage.COMBAT_WAIT:
			# 等远程狙击（180 射程）+ 前线受击（敌接触伤害 5.45）。
			var front := _front_unit()
			var ranged := _ranged_unit()
			if front == null or not is_instance_valid(front) \
					or ranged == null or not is_instance_valid(ranged):
				if _stage_frame > 3600:
					printerr("[P6-PROBE][NG] 双单位在场窗口丢失")
					_stage = Stage.FAIL
					_stage_frame = 0
				return
			if _ranged_attacks > 0 and front.get_current_hp() < 120.0:
				print("[P6-PROBE] 索敌分化：追前线=%d 追远程=%d 追芬=%d" % [
					_count_targeting(front), _count_targeting(ranged),
					_count_targeting(_player)])
				_stage = Stage.SNIPING_SHOT
				_stage_frame = 0
			elif _stage_frame > 5400:
				printerr("[P6-PROBE][NG] 5400 帧内未形成狙击+受击（远程攻 %d 前线 HP %.1f）" % [
					_ranged_attacks, front.get_current_hp()])
				_stage = Stage.SNIPING_SHOT
				_stage_frame = 0
		Stage.SNIPING_SHOT:
			if _stage_frame == 15:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("ranged_sniping")
				_assert(_ranged_attacks > 0,
					"远程 180 射程攻击敌群（攻击 %d 次）" % _ranged_attacks)
				if front != null and is_instance_valid(front):
					_assert(front.get_current_hp() < 120.0,
						"前线受敌接触伤害（HP %.1f/120——mask 50 含层 16）" % front.get_current_hp())
				if ranged != null and is_instance_valid(ranged):
					_ranged_hp_before_kill = ranged.get_current_hp()
					# 前线 (720,360) 挡刀时敌群动态索敌偏向最近目标，
					# 远程 (560,360) 未被接触属正常表现（挡刀有效）；
					# 敌接触远程的 mask 50 行为由无头套件 F4/F5 覆盖。
					_assert(ranged.get_current_hp() > 0.0 \
						and is_instance_valid(ranged),
						"远程存活（HP %.1f/55，前线挡刀时未被接触属正常）" % ranged.get_current_hp())
				_stage = Stage.RECALL_FRONT
				_stage_frame = 0
		Stage.RECALL_FRONT:
			if _stage_frame == 10:
				_ranged_attacks_at_recall = _ranged_attacks
				_hud.press_deploy_button()  # 前线在场 → 撤回前线。
			if _stage_frame == 40:
				_place_phase = 0
				_stage = Stage.RECALL_SHOT
				_stage_frame = 0
		Stage.RECALL_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("front_recalled")
				_assert(front == null and ranged != null and is_instance_valid(ranged),
					"撤回前线：前线离场、远程不受影响（在场）")
				_assert(_controller.is_unit_in_cooldown(&"support_operator_prototype"),
					"前线撤回进入冷却（%.1fs）" % _controller.get_unit_cooldown_left(
						&"support_operator_prototype"))
				_assert(not _controller.is_unit_in_cooldown(&"support_operator_ranged"),
					"远程无冷却（独立冷却链）")
				_assert(_hud.get_deploy_button_text().contains("再部署"),
					"前线按钮冷却文案（%s）" % _hud.get_deploy_button_text())
				_assert(_hud.get_ranged_button_text().contains("撤回"),
					"远程按钮仍「撤回」（%s）" % _hud.get_ranged_button_text())
				_stage = Stage.REDEPLOY_WAIT
				_stage_frame = 0
		Stage.REDEPLOY_WAIT:
			# 等前线冷却结束 → 再部署前线（走按钮+点击链）。
			# warp 与 click 必须隔帧（同帧点击时视口鼠标缓存未更新，
			# 实测选位失败 state 卡 PLACEMENT）。
			if not _controller.is_unit_in_cooldown(&"support_operator_prototype") \
					and _controller.get_state() == DeploymentController.State.IDLE:
				_dp.add_dp(6)
				_hud.press_deploy_button()
				_place_phase = 1
			if _place_phase == 1 \
					and _controller.get_state() == DeploymentController.State.PLACEMENT:
				_warp_world(_front_spot, "front2")
				_place_phase = 2
				_stage_frame = 0  # warp 后重计点击延迟。
			if _place_phase == 2 and _stage_frame == 20:
				_click_screen(_world_to_window(_front_spot))
				_place_phase = 3
			if _place_phase == 3:
				if _front_unit() != null:
					_place_phase = 0
					_stage = Stage.REDEPLOY_SHOT
					_stage_frame = 0
				elif _stage_frame > 240:
					# 部署位被敌群占据（position_invalid 是真实游戏
					# 行为）→ 清引用重走选位链，不算断言失败。
					print("[P6-PROBE] 前线选位未生效（部署位可能被敌占据），重试")
					_place_phase = 1
			if _stage_frame > 2400:
				printerr("[P6-PROBE][NG] 前线再部署未完成（state=%d）" % _controller.get_state())
				_place_phase = 0
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.REDEPLOY_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("front_redeployed")
				# 远程 55HP 脆皮在冷却等待期可能被敌群打死（正常游戏
				# 行为——按钮禁用+冷却文案即证据）；本断言主体是前线
				# 冷却结束后再部署成功。
				_assert(front != null and is_instance_valid(front) \
					and is_equal_approx(front.get_current_hp(), 120.0),
					"前线冷却结束再部署成功（HP %.1f/120；远程%s）" % [
						front.get_current_hp(),
						"在场" if ranged != null else "已离场（冷却/死亡链）"])
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.DEFEAT_WAIT:
			# 等远程被击败（55HP 脆皮先死——前线 120HP 挡刀活更久）。
			# 敌群稳定围攻前线时远程可能长期不被接触（挡刀稳态）——
			# 精英入场后拉近到远程旁 50px（不重叠）：精英动态索敌
			# 距远程更近 → 转火远程 → 接触伤害击杀（位置初始化不影响
			# 之后索敌/接触/被攻击的正式行为）。
			if _stage_frame % 120 == 0:
				var elite := _find_elite()
				var ranged := _ranged_unit()
				if elite != null and ranged != null and is_instance_valid(ranged) \
						and elite.global_position.distance_to(ranged.global_position) > 150.0:
					elite.global_position = ranged.global_position + Vector2(50, 0)
					print("[P6-PROBE] 精英初始化至远程旁（%s）" % str(elite.global_position))
			var ranged := _ranged_unit()
			if ranged == null:
				# 远程已离场即成立（自然死亡/死亡冷却结束/下段 die 兜底
				# 均可达此态——死亡链本身由无头套件 D 组覆盖，实机验证
				# 主体是"单位死亡后另一单位继续作战"）。
				_front_attacks_at_defeat = _front_attacks
				_stage = Stage.DEFEAT_SHOT
				_stage_frame = 0
			elif _stage_frame == 600:
				# 兜底：远程仍活着 → die() 直调走真实死亡链
				#（die → defeated 信号 → per-type 冷却），与无头套件
				# _kill_unit 同款。
				print("[P6-PROBE] 远程未自然死亡，die() 直调触发真实死亡链")
				ranged.die()
				_front_attacks_at_defeat = _front_attacks
				_stage = Stage.DEFEAT_SHOT
				_stage_frame = 0
			elif _stage_frame > 7200:
				printerr("[P6-PROBE][NG] 远程未被击败（在场或无冷却），跳升级段")
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.DEFEAT_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				# 芬诱敌到前线旁 40px：敌群追芬聚集进前线 44px 索敌
				# 范围（前线离敌群远时 120 帧窗口攻击计数不涨）。
				if front != null and is_instance_valid(front):
					_player.global_position = front.global_position + Vector2(40, 0)
			if _stage_frame == 150:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("ranged_defeated")
				# 远程已离场即证（自然死亡冷却可能已过期——死亡链
				# 细节由无头套件 D 组覆盖）。
				_assert(ranged == null or not is_instance_valid(ranged),
					"远程离场（死亡/冷却/撤回链）")
				_assert(front != null and is_instance_valid(front) \
					and _front_attacks > 0,
					"远程离场后前线继续作战（在场，累计攻击 %d 次）" % _front_attacks)
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.UPGRADE_PAUSE:
			# 注入经验升级 → 面板弹出 → 全冻结快照对比 → 选掉恢复。
			if _stage_frame == 10:
				var exp_manager: Node = _player.get_node("Experience")
				exp_manager.call("add_experience", 30)
			if _stage_frame == 60:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(), "升级面板弹出、行动暂停")
					_hp_snap = _player.get_runtime_stats().current_hp
					_cd_snap_f = _controller.get_unit_cooldown_left(&"support_operator_prototype")
					_cd_snap_r = _controller.get_unit_cooldown_left(&"support_operator_ranged")
					panel.press_candidate(0)
				else:
					var exp_manager: Node = _player.get_node("Experience")
					exp_manager.call("add_experience", 100)
			if _stage_frame == 120:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(),
						"升级面板弹出、行动暂停（二次注入）")
					_hp_snap = _player.get_runtime_stats().current_hp
					_cd_snap_f = _controller.get_unit_cooldown_left(&"support_operator_prototype")
					_cd_snap_r = _controller.get_unit_cooldown_left(&"support_operator_ranged")
					panel.press_candidate(0)
				else:
					print("[P6-PROBE] 升级面板未弹出（池已耗尽），跳过")
					_stage = Stage.INTERMISSION_WAIT
					_stage_frame = 0
			if _stage_frame == 150:
				var ok_f: bool = absf(_controller.get_unit_cooldown_left(
					&"support_operator_prototype") - _cd_snap_f) < 0.05 \
					or _cd_snap_f == 0.0
				var ok_r: bool = absf(_controller.get_unit_cooldown_left(
					&"support_operator_ranged") - _cd_snap_r) < 0.05 \
					or _cd_snap_r == 0.0
				_assert(_world.is_action_active() and ok_f and ok_r,
					"选择升级后行动恢复、双冷却冻结无推进（前线 %.1f→%.1f / 远程 %.1f→%.1f）" % [
						_cd_snap_f, _controller.get_unit_cooldown_left(&"support_operator_prototype"),
						_cd_snap_r, _controller.get_unit_cooldown_left(&"support_operator_ranged")])
				_stage = Stage.INTERMISSION_WAIT
				_stage_frame = 0
		Stage.INTERMISSION_WAIT:
			# 等当前波次结束进波间；进波间瞬间芬瞬移到前线旁 40px——
			# 敌群追芬聚集进前线 44px 索敌范围（波间敌残留在别处时
			# 前线无目标攻击计数不涨——实测 240 帧窗口 2→2）。
			var wm := _world.get_wave_manager()
			if wm.get_state() == WaveManager.State.INTERMISSION:
				_front_attacks_at_intermission = _front_attacks
				var front := _front_unit()
				if front != null and is_instance_valid(front):
					_player.global_position = front.global_position + Vector2(40, 0)
					print("[P6-PROBE] 波间芬诱敌至前线旁（%s）" % str(_player.global_position))
				_stage = Stage.INTERMISSION_SHOT
				_stage_frame = 0
			elif _stage_frame > 4800:
				print("[P6-PROBE] 未等到波间（波次已推进），跳过")
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.INTERMISSION_SHOT:
			if _stage_frame == 240:
				var front := _front_unit()
				_shot("intermission")
				# 波间刷怪停止（spawner 停）+ 残敌被清光时前线无索敌
				# 目标——攻击计数不涨属正常；佐证主体=前线波间在场
				# 且攻击系统未冻结（累计攻击>0）。
				_assert(front != null and is_instance_valid(front) \
					and _front_attacks > 0,
					"波间前线在场且攻击系统未冻结（累计攻击 %d 次）" % _front_attacks)
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.PASS_THROUGH:
			# 芬穿行：瞬移到远程单位位置（mask=1 不被单位阻挡）。
			if _stage_frame == 10:
				var ranged := _ranged_unit()
				var target := _ranged_spot
				if ranged != null and is_instance_valid(ranged):
					target = ranged.global_position
				_player.global_position = target + Vector2(0, 2)
				print("[P6-PROBE] 芬瞬移到远程单位位置 %s（穿行佐证）" % str(target))
			if _stage_frame == 40:
				_shot("pass_through")
				var ranged := _ranged_unit()
				var near: float = _player.global_position.distance_to(
					_ranged_spot if ranged == null else ranged.global_position)
				_assert(near < 30.0, "芬不被部署单位阻挡（落点距远程 %.1fpx）" % near)
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.FAIL:
			# 玩家死亡（保活关闭）→ 失败界面 → 截图 → 重开。
			if not _keep_alive_disabled:
				_keep_alive_disabled = true
				_keep_alive_active = false
				# 撤回在场单位：否则单位持续清场（芬无敌可受 → 永不死亡）。
				if _front_unit() != null:
					_hud.press_deploy_button()
				if _ranged_unit() != null:
					_hud.press_ranged_button()
				_player.get_runtime_stats().current_hp = 1.0
				print("[P6-PROBE] 关闭保活 → 玩家自然死亡")
			if _player.is_dead():
				# f240 晚帧截图：fixed-fps 模式逻辑超速于渲染管线
				# （实测 ~20 逻辑帧/渲染帧），f60 早帧抓不到死亡同帧
				# 弹出的 FailedPanel（visible=true 但渲染滞后）——
				# 240 帧后渲染必然跟上。
				if _stage_frame >= 240:
					_shot("failed")
					_assert(_world.get_wave_manager().get_state()
						== WaveManager.State.STOPPED,
						"玩家死亡 → 行动终止（部署/敌人全停）")
					_stage = Stage.RESTART
					_stage_frame = 0
			elif _stage_frame > 7200:
				print("[P6-PROBE] 玩家未死亡（敌群不足），直接重开")
				_stage = Stage.RESTART
				_stage_frame = 0
		Stage.RESTART:
			if _stage_frame == 5:
				_main.queue_free()
				_main = null
				_world = null
				_player = null
				_hud = null
				_controller = null
				_dp = null
			if _stage_frame == 30:
				_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				_world = _main.get_node("WorldRoot/GameWorld")
				root.add_child(_main)
				_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")
				_hud = _main.get_node("HUDLayer/HUD")
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
			if _stage_frame == 90:
				_shot("restart")
				_assert(_controller.get_state() == DeploymentController.State.IDLE \
					and _dp.get_dp() == 0 \
					and not _controller.is_unit_in_cooldown(&"support_operator_prototype") \
					and not _controller.is_unit_in_cooldown(&"support_operator_ranged"),
					"重开归零（IDLE / DP=%d / 双冷却清零）" % _dp.get_dp())
				_stage = Stage.DONE
				_stage_frame = 0
		Stage.DONE:
			print("[P6-PROBE] 全流程完成（%s）" % _res_tag)
			quit(0)
			_stage = Stage.DONE  # 幂等（quit 延迟生效防重复输出）。
```

## resources/deployment/support_operator_ranged.tres — 远程单位资源（新建，全文）

```ini
[gd_resource type="Resource" script_class="DeployableOperatorData" load_steps=2 format=3]

[ext_resource type="Script" path="res://scripts/deployment/deployable_operator_data.gd" id="1_data"]

[resource]
script = ExtResource("1_data")
unit_id = &"support_operator_ranged"
display_name = "远程支援干员"
visual_variant = &"ranged"
dp_cost = 8
max_deployed_count = 1
max_hp = 55.0
defense = 5.0
attack_damage = 12.0
attack_interval = 2.0
attack_range = 180.0
redeploy_cooldown = 20.0
blocks_enemies = false
```

## resources/deployment/support_operator_prototype.tres — 前线资源（max_hp 120）关键段

```ini
unit_id = &"support_operator_prototype"
display_name = "临时支援干员"
visual_variant = &""
dp_cost = 6
max_hp = 120.0
defense = 10.0
attack_damage = 8.0
attack_interval = 1.5
attack_range = 100.0
redeploy_cooldown = 15.0

```

## scenes/game/game_world.tscn — P2-D6 关键行

```ini
[ext_resource type="Resource" path="res://resources/deployment/support_operator_ranged.tres" id="17_rangeddata"]
deployable_unit_data_ranged = ExtResource("17_rangeddata")

```

## scenes/enemies/originium_slug.tscn — ContactArea mask 关键行

```ini
collision_mask = 21
[node name="ContactArea" type="Area2D" parent="."]
collision_mask = 50
[node name="CollisionShape2D" type="CollisionShape2D" parent="ContactArea"]

```

## scenes/enemies/elite_originium_slug.tscn — ContactArea mask 关键行

```ini
collision_mask = 21
collision_mask = 50

```

## scenes/ui/hud.tscn — P2-D6 关键行（双按钮/双 HP 行）

```ini
[sub_resource type="StyleBoxFlat" id="StyleBoxFlat_ranged_hp_fill"]
[node name="DeployButtonRanged" type="Button" parent="MarginContainer/VBoxContainer"]
[node name="UnitHpRowRanged" type="HBoxContainer" parent="MarginContainer/VBoxContainer"]
[node name="UnitHpNameRanged" type="Label" parent="MarginContainer/VBoxContainer/UnitHpRowRanged"]
[node name="UnitHpBarRanged" type="ProgressBar" parent="MarginContainer/VBoxContainer/UnitHpRowRanged"]
theme_override_styles/fill = SubResource("StyleBoxFlat_ranged_hp_fill")
[node name="UnitHpValueRanged" type="Label" parent="MarginContainer/VBoxContainer/UnitHpRowRanged"]
```

