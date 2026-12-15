class_name ExpeditionRecord
extends Resource
## 单次外勤行动的结果记录。
##
## 与 OperatorData / ExpeditionData 的区别：本类承载"运行时产生的数据"，
## 保存时通过 to_dict() 转成 JSON 友好的字典写入 user://saves/，
## 读取时用 from_dict() 还原。不保存任何 Node / SceneTree 引用。

## 当前记录结构版本，与 docs/save_schema.md 中的 schema_version 对应。
const SCHEMA_VERSION: int = 1

## result 字段的约定取值。
const RESULT_IN_PROGRESS: String = "in_progress"
const RESULT_SUCCESS: String = "success"
const RESULT_FAILED: String = "failed"
const RESULT_WITHDRAWN: String = "withdrawn"

@export_group("Identity")
## 记录唯一标识，由生成方保证唯一性（例如时间戳 + 序号）。
@export var record_id: String = ""
## 出战干员标识，对应 OperatorData.operator_id。
@export var operator_id: String = ""
## 外勤任务标识，对应 ExpeditionData.expedition_id。
@export var expedition_id: String = ""

@export_group("Outcome")
## 记录创建时间（Unix 秒级时间戳）。
@export var timestamp_unix: int = 0
## 本次行动实际持续秒数。
@export var duration_seconds: float = 0.0
## 行动结束时干员等级（当前阶段恒为 1）。
@export var final_level: int = 1
## 击败敌人数（当前阶段恒为 0）。
@export var defeated_enemy_count: int = 0
## 行动结果，取值见 RESULT_* 常量。
@export var result: String = RESULT_IN_PROGRESS


## 转成 JSON 友好的字典，用于写入存档文件。
func to_dict() -> Dictionary:
	return {
		"schema_version": SCHEMA_VERSION,
		"record_id": record_id,
		"operator_id": operator_id,
		"expedition_id": expedition_id,
		"timestamp_unix": timestamp_unix,
		"duration_seconds": duration_seconds,
		"final_level": final_level,
		"defeated_enemy_count": defeated_enemy_count,
		"result": result,
	}


## 从存档字典还原记录。
## 防御式解析：字段缺失或类型不符时回退到默认值，不抛错不崩溃。
static func from_dict(data: Dictionary) -> ExpeditionRecord:
	var record := ExpeditionRecord.new()
	record.record_id = String(data.get("record_id", ""))
	record.operator_id = String(data.get("operator_id", ""))
	record.expedition_id = String(data.get("expedition_id", ""))
	record.timestamp_unix = int(data.get("timestamp_unix", 0))
	record.duration_seconds = float(data.get("duration_seconds", 0.0))
	record.final_level = int(data.get("final_level", 1))
	record.defeated_enemy_count = int(data.get("defeated_enemy_count", 0))
	record.result = String(data.get("result", RESULT_IN_PROGRESS))
	return record
