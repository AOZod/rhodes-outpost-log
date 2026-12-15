class_name OperatorData
extends Resource
## 干员静态配置数据。
##
## 每名干员对应一个 .tres 资源文件（res://data/operators/）。
## 只承载静态定义，不包含任何运行时状态；
## 战斗/移动系统启动时把这里的数值拷贝进自己的运行时变量。
##
## 命名规范：系统内部识别一律使用 *_id（英文 StringName），
## 仅用于界面显示的文本使用 *_display_name（中文 String）。
##
## P3-A（干员数据架构完善）：技能数据、攻击模式、拾取半径与视觉标识
## 全部归入干员资源独立配置——新增干员只需新增资源文件（新模式/新贴图
## 在 AutoAttackController / OperatorPlayer 的分发点扩展）。

## 攻击模式：前向扇形长枪突刺（P2-C2.1；当前唯一实现）。
## P3-B 新增攻击模式时在此扩展常量，并在 AutoAttackController 分发。
const ATTACK_MODE_SECTOR_THRUST: StringName = &"sector_thrust"
## 视觉标识：芬占位贴图（PixelArtGenerator.make_operator_texture）。
const VISUAL_FANG: StringName = &"fang"

@export_group("Identity")
## 干员唯一英文标识，用于存档与数据索引，例如 "fang"。
@export var operator_id: String = ""
## 干员显示名，例如 "芬"。
@export var display_name: String = ""
## 职业系统内部标识（英文 StringName），例如 &"vanguard"。
@export var profession_id: StringName = &""
## 分支系统内部标识（英文 StringName），例如 &"pioneer"。
@export var branch_id: StringName = &""
## 职业显示名，例如 "先锋"。
@export var profession_display_name: String = ""
## 分支显示名，例如 "尖兵"。
@export var branch_display_name: String = ""
## 视觉标识（P3-A）：决定占位贴图分发（与 EnemyData.visual_variant 同范式，
## 分发在 OperatorPlayer 侧）。空值视为默认芬贴图。
@export var visual_id: StringName = VISUAL_FANG

@export_group("Combat")
## 最大生命值。
@export var max_hp: float = 100.0
## 移动速度（像素/秒，基准分辨率 640x360 下）。
@export var move_speed: float = 100.0
## 防御力。受击时按项目统一公式减免伤害：
## final_damage = max(1.0, raw_damage * 100.0 / (100.0 + defense))
@export var defense: float = 0.0
## 攻击伤害（每次攻击对目标造成的原始伤害）。
@export var attack_damage: float = 10.0
## 攻击间隔（秒）。
@export var attack_interval: float = 1.0
## 攻击范围（像素）。
@export var attack_range: float = 60.0
## 经验拾取半径（px，P3-A 数据化）。有效拾取边界 = 本半径 + 经验球自身
## 碰撞半径 8px。默认 12（P2-E6A 平衡审计后的芬取值）。
@export var pickup_range: float = 12.0

@export_group("Attack Mode")
## 攻击模式标识（ATTACK_MODE_* 常量，P3-A 数据化）：决定
## AutoAttackController 的攻击方式。当前仅实现扇形突刺；
## 未知模式会使自动攻击保持禁用（装配时告警）。
@export var attack_mode: StringName = ATTACK_MODE_SECTOR_THRUST
## 扇形总角度（度，取值 (0, 360]）：sector_thrust 模式的攻击区域角度
## （两侧各半）。默认 60°（芬既有值）。
@export var sector_angle_degrees: float = 60.0

@export_group("Skill")
## 技能静态配置（P3-A：技能数据归属干员）。为空 = 无技能干员（合法）。
## 装配层据此创建技能控制器；运行时技力由控制器持有，禁止写回本资源。
@export var skill_data: SkillData


## 数据合法性检查（P3-A）：标识/显示名非空、生命与攻击间隔为正、
## 攻击模式受支持、扇形角度在 (0, 360]、拾取半径非负；
## 技能引用存在时须自身合法（无技能允许）。
## 供装配前校验与数据自检测试使用。
func is_valid() -> bool:
	if operator_id.is_empty() or display_name.is_empty():
		return false
	if max_hp <= 0.0 or attack_interval <= 0.0:
		return false
	if attack_mode != ATTACK_MODE_SECTOR_THRUST:
		return false
	if sector_angle_degrees <= 0.0 or sector_angle_degrees > 360.0:
		return false
	if pickup_range < 0.0:
		return false
	if skill_data != null and not skill_data.is_valid():
		return false
	return true
