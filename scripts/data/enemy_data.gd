class_name EnemyData
extends Resource
## 敌人静态配置数据。
##
## 每种敌人对应一个 .tres 资源文件（res://data/enemies/）。
## 只承载静态定义，不包含任何运行时状态；
## 敌人实例启动时把这里的数值拷贝进自己的运行时变量。

@export_group("Identity")
## 敌人唯一英文标识（StringName），用于数据索引与未来存档，例如 &"originium_slug"。
@export var enemy_id: StringName = &""
## 敌人显示名，例如 "源石虫"。
@export var display_name: String = ""
## 视觉变体标识（P2-D2）：空值 = 默认普通源石虫外观；
## &"elite" = 重甲源石虫精英外观（更大体型装甲纹理，由视觉生成器分支选择）。
## 只影响占位贴图选择，不影响任何数值与行为。
@export var visual_variant: StringName = &""

@export_group("Combat")
## 最大生命值。
@export var max_hp: float = 10.0
## 移动速度（像素/秒，基准分辨率 640x360 下）。
@export var move_speed: float = 30.0
## 接触伤害（当前阶段仅作为数据占位，伤害判定由后续阶段实现）。
@export var contact_damage: float = 1.0

@export_group("Reward")
## 击败经验值（当前阶段仅作为数据占位，经验系统由后续阶段实现）。
@export var experience_value: int = 1

@export_group("Ranged Attack")
## 远程攻击伤害（P2-E2）。0 = 普通近战敌人（追逐 + 接触伤害）；
## 大于 0 = 远程敌人：进入 ranged_attack_range 后停止主动接近，
## 由挂载在场景上的 RangedAttackController 按间隔发射弹丸。
## 不影响接触伤害数值本身——远程敌人将 contact_damage 设为 0 关闭接触。
@export var ranged_attack_damage: float = 0.0
## 远程攻击间隔（秒），大于 0 时有效。
@export var ranged_attack_interval: float = 2.5
## 远程攻击距离（px）：进入该距离后停止主动接近并开始攻击。
@export var ranged_attack_range: float = 180.0
## 结晶弹丸飞行速度（px/s）。
@export var ranged_projectile_speed: float = 150.0
