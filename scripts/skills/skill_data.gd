class_name SkillData
extends Resource
## 技能静态配置（P2-D3）。
##
## 只保存静态配置，不持有任何运行时状态——当前技力（SP）由
## FangSkillController 运行时持有，禁止写回本资源（项目纪律：
## 运行时状态不入静态 Resource）。
## 触发/充能方式用 StringName 常量表达（数据驱动，控制器据此分支）；
## 本阶段仅实现 自动触发 + 自动回复 的最小闭环，
## 不建技能树 / 稀有度 / 技能升级系统。

## 自动触发：技力充满后自动发动（无需手动按键）。
const ACTIVATION_AUTO_TRIGGER: StringName = &"auto_trigger"
## 手动触发（预留常量，本阶段不实现）。
const ACTIVATION_MANUAL: StringName = &"manual"
## 自动回复：按时间自动积累技力。
const CHARGE_AUTO_RECOVER: StringName = &"auto_recover"
## 手动充能（预留常量，本阶段不实现）。
const CHARGE_MANUAL: StringName = &"manual"

@export_group("Identity")
## 技能唯一英文标识（StringName），例如 &"fang_command_alpha"。
@export var skill_id: StringName = &""
## 技能显示名，例如 "冲锋号令·α型"。
@export var display_name: String = ""
## 技能说明文本。
@export_multiline var description: String = ""

@export_group("Behavior")
## 触发方式（ACTIVATION_* 常量）。
@export var activation_type: StringName = ACTIVATION_AUTO_TRIGGER
## 充能方式（CHARGE_* 常量）。
@export var charge_type: StringName = CHARGE_AUTO_RECOVER

@export_group("Charge & Reward")
## 初始技力（0～sp_cost）。
@export var initial_sp: float = 0.0
## 技力消耗（充满阈值）。
@export var sp_cost: float = 30.0
## 每秒技力回复速率。
@export var sp_recovery_per_second: float = 1.0
## 触发一次获得的 DP 奖励。
@export var dp_reward: int = 0


## 数据合法性检查（空 ID、空名称、零/负消耗、负参数、越界初始技力均拒绝）。
func is_valid() -> bool:
	if skill_id == &"":
		return false
	if display_name.is_empty():
		return false
	if sp_cost <= 0.0:
		return false
	if sp_recovery_per_second < 0.0:
		return false
	if initial_sp < 0.0 or initial_sp > sp_cost:
		return false
	if dp_reward < 0:
		return false
	return true
