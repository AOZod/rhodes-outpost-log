class_name UpgradeData
extends Resource
## Roguelike 升级强化的静态配置数据（P2-C2）。
##
## 每项升级对应一个 .tres 资源文件（res://data/upgrades/）。
## 只承载静态定义与效果参数；选择后的实际数值变化由
## OperatorRuntimeStats.apply_upgrade() 按 effect_type 统一结算，
## 不在本资源内写任何运行时状态。
## 扩展方式：新增升级 = 新增 .tres（填 effect_type/effect_value）；
## 若需要全新效果维度，在 EffectType 中加枚举值并在
## OperatorRuntimeStats.apply_upgrade() 的 match 中补一个分支。

## 升级效果作用的目标属性（有限且清晰的效果类型集合）。
enum EffectType {
	MAX_HP, ## 增加最大生命值（同时回复同等当前生命）。
	ATTACK_DAMAGE, ## 增加攻击伤害。
	ATTACK_INTERVAL, ## 缩短攻击间隔（effect_value 为减少量）。
	ATTACK_RANGE, ## 增加攻击范围。
	MOVE_SPEED, ## 增加移动速度。
	PICKUP_RANGE, ## 增加经验拾取范围。
}

## 升级池分类（对应任务书的四类升级池划分）。
enum Category {
	GENERAL, ## 通用强化。
	TACTIC, ## 先锋战术。
	EXCLUSIVE, ## 芬专属强化。
	SUPPORT, ## 战术支援。
}

## 稀有度（当前仅影响界面显示，未来可参与抽取权重）。
enum Rarity {
	COMMON, ## 普通。
	ADVANCED, ## 高级。
	RARE, ## 稀有。
}

@export_group("Identity")
## 升级唯一英文标识（等级记录与候选去重的依据），例如 &"upgrade_vitality"。
@export var upgrade_id: StringName = &""
## 升级显示名，例如 "强健体魄"。
@export var display_name: String = ""

@export_group("Presentation")
## 界面描述文本（一行以内，640x360 界面按钮宽度有限）。
@export_multiline var description: String = ""
## 升级池分类。
@export var category: Category = Category.GENERAL
## 稀有度。
@export var rarity: Rarity = Rarity.COMMON

@export_group("Rules")
## 可重复选取的最大等级（达到后不再进入候选池）。
@export var max_level: int = 1

@export_group("Effect")
## 效果类型（决定 apply_upgrade 的结算分支）。
@export var effect_type: EffectType = EffectType.MAX_HP
## 单次选取的效果数值（方向由效果类型决定：间隔类为减少量，其余为增加量）。
@export var effect_value: float = 1.0
