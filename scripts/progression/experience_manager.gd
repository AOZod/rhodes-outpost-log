class_name ExperienceManager
extends Node
## 玩家经验与等级成长组件（OperatorPlayer 的子节点，非 Autoload）。
##
## 只管理运行时成长状态（等级/经验），不修改任何静态 Resource：
## 攻击力、防御、HP 等属性强化由后续 Roguelike 三选一系统负责，
## 本组件在升级时只发出信号，不自行改数值。
## 经验阈值公式（项目原创测试曲线，后续可调）：
##   next_required_exp = 10 + (level - 1) * 5
## 溢出经验处理：升级扣除阈值后余量自动结转，可单次跨多级连续升级；
## current_experience 永不为负。
## 死亡联动：宿主死亡后停止接收一切新经验（拾取层与添加层双重防御）。

## 经验变化时发出（当前经验，当前升级所需经验）。
signal experience_changed(current: int, required: int)

## 等级变化时发出（升级后的新等级）。单次添加大量经验可连续发出多次。
signal level_changed(new_level: int)

## 1 级升级所需经验（曲线基点）。
const BASE_REQUIRED_EXP: int = 10

## 每升一级增加的经验需求（曲线步长）。
const REQUIRED_EXP_STEP: int = 5

## 当前等级（从 1 开始）。
var current_level: int = 1

## 当前已累积、尚未消耗的经验。
var current_experience: int = 0

## 升到下一级所需的总经验。
var experience_to_next_level: int = BASE_REQUIRED_EXP

## 是否还接收经验（宿主死亡后置 false）。
var _accepts_experience: bool = true


## 注入宿主玩家：监听死亡信号以停止接收经验。
## 可随宿主数据应用被安全地重复调用（防重复连接）。
func setup(player: OperatorPlayer) -> void:
	if not player.died.is_connected(_on_player_died):
		player.died.connect(_on_player_died)


## 增加经验。非正数忽略；宿主死亡后忽略。
## 达到阈值自动升级并结转溢出，支持单次跨多级。
## 结算完成后统一发出一次 experience_changed（携带最终状态）。
func add_experience(amount: int) -> void:
	if not _accepts_experience or amount <= 0:
		return
	current_experience += amount
	while current_experience >= experience_to_next_level:
		current_experience -= experience_to_next_level
		current_level += 1
		experience_to_next_level = _required_for_level(current_level)
		level_changed.emit(current_level)
	experience_changed.emit(current_experience, experience_to_next_level)


## 当前等级升到下一级所需经验：10 + (level - 1) * 5。
func _required_for_level(level: int) -> int:
	return BASE_REQUIRED_EXP + (level - 1) * REQUIRED_EXP_STEP


## 经验进度比例（0.0～1.0），供进度条等表现层使用。
func get_progress_ratio() -> float:
	if experience_to_next_level <= 0:
		return 0.0
	return clampf(float(current_experience) / float(experience_to_next_level), 0.0, 1.0)


## 宿主死亡：此后一切经验添加请求都被忽略。
func _on_player_died() -> void:
	_accepts_experience = false
