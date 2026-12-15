extends SceneTree
## P2-F4-A GUI 实机验证探针：战斗（部署按钮新样式）→ Hover 态 →
## Pressed 态 → ESC 暂停（Focus 态 + 面板底衬 + Dim）→ 失败结算（底衬 +
## 统计可读性）→ 重新行动 → 短波次通关（底衬）。全程真实 GUI 截图。
##
## Hover/Pressed 经 root.push_input 注入真实鼠标事件（逻辑视口坐标）。
## 按住 DeployButton 截图后释放会尝试进入部署选位——先行注入 20 DP
## 使按钮可用，释放后立即 ESC 取消选位，保证无状态残留。
##
## 运行方式（GUI，bash 直跑）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_p2f4a_theme_check.gd

enum Stage {
	GAME_WAIT, ## 战斗就绪 + 注入 DP 使部署按钮可用 → 截图（Normal 态）。
	HOVER_WAIT, ## 鼠标移到部署按钮 → 截图（Hover 态）。
	PRESS_WAIT, ## 按住部署按钮 → 截图（Pressed 态）→ 释放并 ESC 取消选位。
	AFTER_PRESS_WAIT, ## 等选位取消、提示复位。
	PAUSE_WAIT, ## ESC 暂停 → 截图（Focus 态 + 底衬 + Dim）。
	RESUME_WAIT, ## ESC 恢复 → 注入致命伤害。
	FAIL_WAIT, ## 失败面板截图 → 重新行动。
	RESTART_WAIT, ## 等新局 → 短波次。
	FULL_RUN, ## 保活 + 自动选升级跑到通关。
	COMPLETE_WAIT, ## 通关面板截图 → 结束。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 600
const LONG_WAIT_TIMEOUT: int = 42000
const SHORT_WAVE_SECONDS: float = 2.0
const SHORT_INTERMISSION: float = 2.0
const SHOT_DIR := "res://logs/p2f4a"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT
var _scene_before_switch: Node = null


func _initialize() -> void:
	print("[P2F4AGUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P2F4AGUI] 主场景加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/p2f4a")
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	_drive_helpers()
	match _stage:
		Stage.GAME_WAIT:
			if _hud() != null and _stage_frame >= 240:
				# 注入 20 DP 使部署按钮脱离禁用态（不影响波次/战斗状态）。
				var world := current_scene.get_node_or_null(
					"WorldRoot/GameWorld") as GameWorld
				if world != null:
					world.get_dp_manager().add_dp(20)
				var btn := _hud().get_node("%DeployButton") as Button
				if btn != null and not btn.disabled:
					_shot("01_deploy_normal")
					_move_mouse_to(btn)
					print("[P2F4AGUI] 已注入鼠标移动（Hover 部署按钮）")
					_next(Stage.HOVER_WAIT)
				elif btn != null:
					_fail_exit("部署按钮仍禁用（DP 注入未生效）")
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("战斗画面未就绪")
		Stage.HOVER_WAIT:
			if _stage_frame >= 10:
				_shot("02_deploy_hover")
				var btn := _hud().get_node("%DeployButton") as Button
				if btn != null and not btn.disabled:
					_press_mouse_at(btn)
					print("[P2F4AGUI] 已按住部署按钮（Pressed 态）")
				_next(Stage.PRESS_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("Hover 截图超时")
		Stage.PRESS_WAIT:
			if _stage_frame >= 8:
				_shot("03_deploy_pressed")
				_release_mouse()
				_push_escape()
				print("[P2F4AGUI] 已释放并 ESC（取消可能的选位）")
				_next(Stage.AFTER_PRESS_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("Pressed 截图超时")
		Stage.AFTER_PRESS_WAIT:
			var hud := _hud()
			var hint := hud.is_placement_hint_visible() if hud != null else false
			if _stage_frame >= 20 and not hint:
				_shot("04_game_after_hover_test")
				_push_escape()
				print("[P2F4AGUI] 已注入 ESC（进入暂停）")
				_next(Stage.PAUSE_WAIT)
			elif _stage_frame % 30 == 0 and _stage_frame < SWITCH_TIMEOUT:
				_push_escape()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("选位提示未复位")
		Stage.PAUSE_WAIT:
			var hud2 := _hud()
			if hud2 != null and hud2.is_pause_panel_visible() and _stage_frame >= 20:
				_shot("05_pause_focus_backdrop")
				_push_escape()
				print("[P2F4AGUI] 已注入 ESC（继续行动）")
				_next(Stage.RESUME_WAIT)
			elif _hud() != null and _stage_frame % 30 == 0 \
					and _stage_frame < SWITCH_TIMEOUT:
				_push_escape()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未出现")
		Stage.RESUME_WAIT:
			var hud3 := _hud()
			if hud3 != null and not hud3.is_pause_panel_visible() \
					and _stage_frame >= 20:
				var player := _player()
				if player != null:
					player.take_damage(100000.0)
					print("[P2F4AGUI] 已注入致命伤害（进入失败结算）")
				_next(Stage.FAIL_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未恢复关闭")
		Stage.FAIL_WAIT:
			var hud4 := _hud()
			if hud4 != null and hud4.is_failed_panel_visible() \
					and _stage_frame >= 30:
				_shot("06_failed_backdrop")
				_scene_before_switch = current_scene
				var btn := hud4.get_node("%RestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[P2F4AGUI] 已按失败面板「重新行动」")
					_next(Stage.RESTART_WAIT)
				else:
					_fail_exit("未找到重新行动按钮")
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("失败面板未出现")
		Stage.RESTART_WAIT:
			if _main_reloaded() and _stage_frame >= 30:
				_prepare_short_waves()
				print("[P2F4AGUI] 新局就绪，已注入测试短波次")
				_next(Stage.FULL_RUN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("重新行动未重载主场景")
		Stage.FULL_RUN:
			var hud5 := _hud()
			if hud5 != null and hud5.get_complete_panel_visible():
				print("[P2F4AGUI] 完整五波已通关")
				_next(Stage.COMPLETE_WAIT)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail_exit("完整运行超时（未到达完成面板）")
		Stage.COMPLETE_WAIT:
			if _stage_frame >= 30:
				_shot("07_complete_backdrop")
				print("[P2F4AGUI] P2-F4-A GUI 验证完成")
				_stage = Stage.DONE
				quit(0)
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## 保活（防长跑死亡）+ 升级面板自动选候选 0（跑完整五波）。
func _drive_helpers() -> void:
	var player := _player()
	if player != null and not player.is_dead() and _frame % 10 == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	var hud := _hud()
	if hud != null and _frame % 10 == 0:
		var panel := hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)


func _player() -> OperatorPlayer:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null(
		"WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer


func _hud() -> GameHUD:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD


func _main_reloaded() -> bool:
	if current_scene == null or current_scene.name != "Main":
		return false
	return not is_instance_valid(_scene_before_switch) \
		or current_scene != _scene_before_switch


## 注入测试短波次（新建 WaveData 实例，不写回任何静态 .tres）。
func _prepare_short_waves() -> void:
	var world := current_scene.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	if world == null:
		return
	var wm := world.get_wave_manager()
	wm.intermission_seconds = SHORT_INTERMISSION
	var short_waves: Array[WaveData] = []
	for i: int in 5:
		var wave := WaveData.new()
		wave.wave_number = i + 1
		wave.duration_seconds = SHORT_WAVE_SECONDS
		wave.spawn_interval = 1.0
		wave.max_alive = 6
		short_waves.append(wave)
	wm.waves = short_waves


func _move_mouse_to(btn: Control) -> void:
	var pos := btn.get_global_rect().get_center()
	var ev := InputEventMouseMotion.new()
	ev.position = pos
	ev.global_position = pos
	root.push_input(ev)


func _press_mouse_at(btn: Control) -> void:
	var pos := btn.get_global_rect().get_center()
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.position = pos
	ev.global_position = pos
	root.push_input(ev)


func _release_mouse() -> void:
	var pos := Vector2(320, 320)
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = false
	ev.position = pos
	ev.global_position = pos
	root.push_input(ev)


func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s.png" % [SHOT_DIR, file_name])
	print("[P2F4AGUI] 截图 %s.png f=%d" % [file_name, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2F4AGUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	_stage = Stage.DONE
	quit(1)
