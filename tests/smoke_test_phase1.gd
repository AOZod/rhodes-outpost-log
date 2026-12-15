extends SceneTree
## 阶段 1 冒烟测试（SceneTree 脚本，headless 可运行）。
##
## 运行方式：
##   Godot --headless --path <项目根> -s res://tests/smoke_test_phase1.gd
##
## 覆盖项：资源加载（fang.tres / demo_expedition.tres）、ExpeditionRecord 往返
## 转换、输入映射、OperatorPlayer 装配、水平移动、斜向归一化、相机跟随、HUD 刷新。
## 通过 physics_frame 计数驱动，与物理步长（60Hz）严格对齐。

var _frame: int = 0
var _fail_count: int = 0
var _player: OperatorPlayer
var _straight_start: Vector2 = Vector2.ZERO
var _straight_delta: Vector2 = Vector2.ZERO
var _diag_start: Vector2 = Vector2.ZERO


func _initialize() -> void:
	print("[SMOKE] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		_fail("主场景 change_scene_to_file 失败，错误码 %d" % err)
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_check_resources()
			_check_input_map()
			_check_scene_nodes()
			if _fail_count > 0 or _player == null:
				_finish()
				return
			_straight_start = _player.global_position
			Input.action_press("operator_move_right")
		65:
			Input.action_release("operator_move_right")
			_straight_delta = _player.global_position - _straight_start
			if _straight_delta.x < 90.0:
				_fail("水平移动距离不足：dx=%.1f（预期约 120）" % _straight_delta.x)
			else:
				_pass("水平移动 dx=%.1f px（1 秒 @120 速度）" % _straight_delta.x)
			_diag_start = _player.global_position
			Input.action_press("operator_move_right")
			Input.action_press("operator_move_up")
		125:
			Input.action_release("operator_move_right")
			Input.action_release("operator_move_up")
			_check_diagonal(_player.global_position - _diag_start)
			_check_camera()
			_check_hud()
			_finish()


## 静态资源加载 + ExpeditionRecord 往返序列化一致性。
func _check_resources() -> void:
	var fang := load("res://data/operators/fang.tres") as OperatorData
	if fang == null:
		_fail("fang.tres 加载失败或类型不符 OperatorData")
	else:
		_pass("fang.tres 加载成功（%s / %s / %s · %s，速度 %.0f）" % [
			fang.operator_id, fang.display_name, fang.profession_display_name,
			fang.branch_display_name, fang.move_speed,
		])
	var expedition := load("res://data/expeditions/demo_expedition.tres") as ExpeditionData
	if expedition == null:
		_fail("demo_expedition.tres 加载失败或类型不符 ExpeditionData")
	else:
		_pass("demo_expedition.tres 加载成功（%s，时限 %d 秒）" % [
			expedition.display_name, expedition.duration_limit_seconds,
		])
	var record := ExpeditionRecord.new()
	record.record_id = "smoke_001"
	record.operator_id = "fang"
	record.expedition_id = "demo_wilderness_patrol"
	record.timestamp_unix = 1700000000
	record.duration_seconds = 60.5
	record.final_level = 3
	record.defeated_enemy_count = 12
	record.result = ExpeditionRecord.RESULT_SUCCESS
	var restored := ExpeditionRecord.from_dict(record.to_dict())
	var roundtrip_ok: bool = (
		restored.record_id == record.record_id
		and restored.operator_id == record.operator_id
		and restored.expedition_id == record.expedition_id
		and restored.timestamp_unix == record.timestamp_unix
		and restored.duration_seconds == record.duration_seconds
		and restored.final_level == record.final_level
		and restored.defeated_enemy_count == record.defeated_enemy_count
		and restored.result == record.result
	)
	if roundtrip_ok:
		_pass("ExpeditionRecord to_dict/from_dict 往返一致")
	else:
		_fail("ExpeditionRecord 往返转换字段不一致")


## 输入映射完整性。
func _check_input_map() -> void:
	for action_name: String in [
		"operator_move_up", "operator_move_down",
		"operator_move_left", "operator_move_right",
	]:
		if InputMap.has_action(action_name):
			_pass("输入映射存在：%s" % action_name)
		else:
			_fail("输入映射缺失：%s" % action_name)


## 主场景节点装配检查。
func _check_scene_nodes() -> void:
	var main := current_scene
	if main == null:
		_fail("current_scene 为空")
		return
	_player = main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	if _player == null:
		_fail("OperatorPlayer 节点未找到或类型不符")
		return
	if _player.operator_data == null:
		_fail("OperatorPlayer.operator_data 未绑定")
		return
	_pass("OperatorPlayer 就位，operator_data=%s（速度 %.0f）" % [
		_player.operator_data.display_name, _player.operator_data.move_speed,
	])
	var hud := main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if hud == null:
		_fail("HUD 节点未找到或类型不符")
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		_fail("Camera2D 节点未找到")


## 斜向归一化：斜向 1 秒位移长度应与直线 1 秒位移长度近似相等。
func _check_diagonal(diag_delta: Vector2) -> void:
	var straight_len := _straight_delta.length()
	var diag_len := diag_delta.length()
	if straight_len <= 0.0:
		_fail("直线段位移为零，无法比较斜向归一化")
		return
	var ratio := diag_len / straight_len
	if absf(ratio - 1.0) < 0.2:
		_pass("斜向归一化：斜向/直线长度比 %.2f（预期≈1）" % ratio)
	else:
		_fail("斜向速度异常：斜向/直线长度比 %.2f（预期≈1）" % ratio)


## 相机跟随：Camera2D 为角色子节点且无偏移，全局位置应与角色一致。
func _check_camera() -> void:
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	var diff := (camera.global_position - _player.global_position).length()
	if camera.enabled and diff < 1.0:
		_pass("相机跟随：与角色距离 %.2f px，enabled=true" % diff)
	else:
		_fail("相机跟随异常：enabled=%s，距离 %.2f px" % [str(camera.enabled), diff])


## HUD 干员信息是否被信号驱动刷新。
func _check_hud() -> void:
	var hud := current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD
	if hud == null:
		return
	var label := hud.get_node("%OperatorLabel") as Label
	var text := label.text
	if text.contains("芬") and text.contains("先锋"):
		_pass("HUD 干员信息已刷新：%s" % text)
	else:
		_fail("HUD 干员信息异常：%s" % text)


func _pass(message: String) -> void:
	print("[SMOKE][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[SMOKE][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[SMOKE] 全部通过")
	else:
		printerr("[SMOKE] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
