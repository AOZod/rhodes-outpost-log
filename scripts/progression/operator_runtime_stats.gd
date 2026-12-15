class_name OperatorRuntimeStats
extends RefCounted
## 干员运行时属性副本（P2-C2）。
##
## 职责边界：
## - 初始化时从静态 OperatorData 一次性拷贝基础属性（静态 Resource 全程只读）；
## - 战斗/移动/拾取系统的一切数值读取都走本副本，不直接读静态资源；
## - 升级强化（Roguelike 三选一）只修改本副本，绝不写回 .tres；
## - 生命值结算（统一防御公式）在本副本内完成，hp 永不越界：
##   current_hp ∈ [0, max_hp]；最大生命提升时同步回复同等当前生命，
##   最大生命降低时钳制当前生命，升级不会"意外重置"当前生命。
## 属性变化通过 health_changed / stat_changed 信号通知表现层（HUD 等）。

## 生命值（当前/最大）变化时发出。
signal health_changed(current_hp: float, max_hp: float)

## 任意属性变化时发出（属性名，供表现层按需刷新）。
signal stat_changed(stat_name: StringName)

## 经验拾取半径初始值（与 OperatorData.pickup_range 默认一致；P3-A 起
## 实际取值来自干员数据，由 initialize_from 拷贝）。
## 历史：P2-C2 为运行时常量 8，P2-E6A 平衡审计后 8→12。
## 注意：有效拾取边界 = 本半径 + 经验球自身碰撞半径 8px（圆-圆 overlap）。
const INITIAL_PICKUP_RANGE: float = 12.0

## 扇形角度初始值（弧度；与 OperatorData.sector_angle_degrees 默认 60° 一致）。
const INITIAL_SECTOR_ANGLE: float = PI / 3.0

## 攻击间隔强化下限（防止间隔强化把攻击推到不合理的超频）。
const MIN_ATTACK_INTERVAL: float = 0.3

## 最大生命值下限。
const MIN_MAX_HP: float = 1.0

## 扇形角度钳制范围（度）：防数据错误导致 0°（永远挥空）或越界。
const MIN_SECTOR_ANGLE_DEGREES: float = 1.0
const MAX_SECTOR_ANGLE_DEGREES: float = 360.0

# 运行时属性（全部为可被强化修改的副本）。
var max_hp: float = MIN_MAX_HP
var current_hp: float = MIN_MAX_HP
var move_speed: float = 0.0
var defense: float = 0.0
var attack_damage: float = 0.0
var attack_interval: float = 1.0
var attack_range: float = 0.0
var pickup_range: float = INITIAL_PICKUP_RANGE
## 攻击模式（P3-A：来自 OperatorData.attack_mode；不进入升级池）。
var attack_mode: StringName = OperatorData.ATTACK_MODE_SECTOR_THRUST
## 扇形攻击角度（弧度，P3-A：来自 OperatorData.sector_angle_degrees；
## AutoAttackController 命中判定与扇形闪光均读取本值；不进入升级池）。
var sector_angle: float = INITIAL_SECTOR_ANGLE


## 从静态干员数据拷贝基础属性（只读 Resource，不写入任何运行时状态回资源）。
## P3-A：攻击模式、扇形角度与拾取半径改为从干员数据拷贝
## （此前拾取半径为运行时常量、扇形角度为控制器常量）。
func initialize_from(data: OperatorData) -> void:
	max_hp = maxf(data.max_hp, MIN_MAX_HP)
	current_hp = max_hp
	move_speed = data.move_speed
	defense = data.defense
	attack_damage = data.attack_damage
	attack_interval = data.attack_interval
	attack_range = data.attack_range
	pickup_range = maxf(data.pickup_range, 0.0)
	attack_mode = data.attack_mode
	sector_angle = deg_to_rad(clampf(
		data.sector_angle_degrees, MIN_SECTOR_ANGLE_DEGREES, MAX_SECTOR_ANGLE_DEGREES))
	health_changed.emit(current_hp, max_hp)
	for stat_name: StringName in [
		&"max_hp", &"current_hp", &"move_speed", &"defense",
		&"attack_damage", &"attack_interval", &"attack_range", &"pickup_range",
		&"attack_mode", &"sector_angle",
	]:
		stat_changed.emit(stat_name)


## 受到原始伤害，按项目统一防御公式结算并钳制生命值：
## final_damage = max(1.0, raw_damage * 100.0 / (100.0 + defense))
## 返回实际结算后的最终伤害（供测试与受击反馈使用）。
func apply_damage(raw_amount: float) -> float:
	var final_damage := maxf(1.0, raw_amount * 100.0 / (100.0 + defense))
	current_hp = maxf(current_hp - final_damage, 0.0)
	health_changed.emit(current_hp, max_hp)
	return final_damage


## 回复生命值（P2-E6C 波间回复入口）：
## - 数量非正拒绝；
## - 钳制 current_hp ≤ max_hp（满血回复不越界）；
## - 当前生命已归零时拒绝——apply_damage 归零即触发玩家 die()（唯一路径），
##   本防线保证任何对属性层的直接调用都无法"复活"玩家；
## - 生效（含满血无实际变化的合法调用）时发射 health_changed，
##   HUD 等表现层经既有信号链获得通知。
func heal(amount: float) -> void:
	if amount <= 0.0 or current_hp <= 0.0:
		return
	current_hp = minf(current_hp + amount, max_hp)
	health_changed.emit(current_hp, max_hp)


## 应用一次升级强化。effect_value 方向由效果类型决定：
## 间隔类为减少量（有下限钳制），其余为增加量（有非负钳制）。
## 效果类型集合有限且清晰，match 分支与 UpgradeData.EffectType 一一对应；
## 新增效果类型时在此补一个分支即可，不扩散条件判断。
func apply_upgrade(effect_type: UpgradeData.EffectType, value: float) -> void:
	match effect_type:
		UpgradeData.EffectType.MAX_HP:
			_modify_max_hp(value)
		UpgradeData.EffectType.ATTACK_DAMAGE:
			attack_damage = maxf(0.0, attack_damage + value)
			stat_changed.emit(&"attack_damage")
		UpgradeData.EffectType.ATTACK_INTERVAL:
			attack_interval = maxf(MIN_ATTACK_INTERVAL, attack_interval - value)
			stat_changed.emit(&"attack_interval")
		UpgradeData.EffectType.ATTACK_RANGE:
			attack_range = maxf(0.0, attack_range + value)
			stat_changed.emit(&"attack_range")
		UpgradeData.EffectType.MOVE_SPEED:
			move_speed = maxf(0.0, move_speed + value)
			stat_changed.emit(&"move_speed")
		UpgradeData.EffectType.PICKUP_RANGE:
			pickup_range = maxf(0.0, pickup_range + value)
			stat_changed.emit(&"pickup_range")


## 修改最大生命值并同步处理当前生命值：
## - 提升：当前生命回复同等数值（Survivor-like 惯例），但不越过新上限；
## - 降低：当前生命钳制到新上限内。
## 任何情况下 current_hp ≤ max_hp；正常升级路径不会重置当前生命。
func _modify_max_hp(delta: float) -> void:
	var new_max := maxf(MIN_MAX_HP, max_hp + delta)
	var applied := new_max - max_hp
	max_hp = new_max
	if applied > 0.0:
		current_hp = minf(current_hp + applied, max_hp)
	else:
		current_hp = clampf(current_hp, 0.0, max_hp)
	health_changed.emit(current_hp, max_hp)
	stat_changed.emit(&"max_hp")
