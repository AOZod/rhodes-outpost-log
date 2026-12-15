# 《罗德岛外勤记录》存档架构方案

> 阶段 1 设计稿。本阶段只建立数据结构与方案，不实现完整 SaveManager。

## 一、总体原则

1. **静态配置与玩家数据严格分离**：静态数据只读，永不写入；玩家数据只存运行时产生的内容。
2. **不保存 Node、SceneTree 或完整场景实例**：存档只包含纯数据（数值、字符串、字典、数组）。
3. 所有存档文件必须携带 `schema_version` 字段，为未来版本迁移预留依据。

## 二、数据分层

| 层 | 存放位置 | 格式 | 内容 | 写入时机 |
| --- | --- | --- | --- | --- |
| 静态干员配置 | `res://data/operators/*.tres` | Godot Resource (.tres) | OperatorData：属性、职业、技能 id | 只读，随版本发布 |
| 静态外勤配置 | `res://data/expeditions/*.tres` | Godot Resource (.tres) | ExpeditionData：任务信息、时限、地图 id | 只读，随版本发布 |
| 玩家进度与行动记录 | `user://saves/` | JSON | 存档槽、干员养成状态、ExpeditionRecord 列表 | 行动结算、玩家操作时 |

`res://` 在导出后为只读包内路径，天然保证静态配置不可篡改；玩家一切可变数据走 `user://saves/`。

## 三、user:// 目录规划

```text
user://
└── saves/
    ├── save_slot_1.json      # 存档槽 1（玩家总进度）
    ├── save_slot_2.json      # 存档槽 2
    └── backup/               # 未来：损坏备份与滚动备份
```

## 四、存档 JSON 结构（规划）

```json
{
  "schema_version": 1,
  "created_at_unix": 1700000000,
  "updated_at_unix": 1700000100,
  "player": {
    "unlocked_operator_ids": ["fang"],
    "currencies": {}
  },
  "expedition_records": [
    {
      "schema_version": 1,
      "record_id": "rec_000001",
      "operator_id": "fang",
      "expedition_id": "demo_wilderness_patrol",
      "timestamp_unix": 1700000050,
      "duration_seconds": 120.5,
      "final_level": 3,
      "defeated_enemy_count": 12,
      "result": "success"
    }
  ]
}
```

- `expedition_records` 内每一项由 `ExpeditionRecord.to_dict()` 生成，读取时用
  `ExpeditionRecord.from_dict()` 还原，该方法已做防御式解析（字段缺失回退默认值）。
- `result` 取值约定：`in_progress` / `success` / `failed` / `withdrawn`
  （见 `scripts/data/expedition_record.gd` 的 RESULT_* 常量）。

## 五、schema_version 策略

1. `ExpeditionRecord.SCHEMA_VERSION` 与存档文件级 `schema_version` 各自独立演进。
2. 读取时若文件版本低于当前版本，由未来的迁移层逐版本升级（v1→v2→v3 链式迁移）。
3. 读取时若文件版本高于当前版本（玩家降级/回滚），拒绝加载该槽位并提示，
   绝不静默丢弃字段。

## 六、未来扩展（本阶段不实现）

- **校验**：写档前对 Dictionary 做字段白名单校验；读档后用 `from_dict` 的防御式解析兜底。
- **损坏备份**：写档采用"写临时文件 → 校验 → 原子替换"流程，替换前把旧档移入 `backup/`。
- **版本迁移**：链式迁移函数表，配合 `schema_version` 执行。
- **SaveManager**：阶段 2+ 作为独立模块实现，届时只消费本方案定义的结构。

## 七、本阶段已落地的对应实现

- `ExpeditionRecord.to_dict()` / `ExpeditionRecord.from_dict()`：JSON 友好转换 + 防御式反序列化。
- `ExpeditionRecord.SCHEMA_VERSION`：记录级版本常量。
- 静态数据已按 `res://data/` 布局落位（`data/operators/fang.tres`、`data/expeditions/demo_expedition.tres`）。
