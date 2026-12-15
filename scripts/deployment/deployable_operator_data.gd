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
