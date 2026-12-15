class_name ExpeditionData
extends Resource
## 外勤行动静态任务配置。
##
## 每个外勤任务对应一个 .tres 资源文件（res://data/expeditions/），
## 描述任务标识、背景设定与限制条件，不包含任何运行时结果。
## 单次行动的结果记录由 ExpeditionRecord 承载。

@export_group("Identity")
## 任务唯一英文标识，例如 "demo_wilderness_patrol"。
@export var expedition_id: String = ""
## 任务显示名，例如 "荒野废墟侦察行动"。
@export var display_name: String = ""
## 任务所属地区显示名。
@export var region: String = ""

@export_group("Briefing")
## 任务背景描述文本。
@export_multiline var description: String = ""

@export_group("Rules")
## 行动时限（秒），超时判定由后续阶段实现。
@export var duration_limit_seconds: int = 300
## 关联地图标识，用于未来按 id 加载对应地图配置。
@export var map_id: String = ""
