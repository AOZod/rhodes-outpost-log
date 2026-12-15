extends SceneTree
## P2-F2 GUI 实机暂停探针：战斗 → ESC 暂停 → 继续 → ESC 暂停 → 重新行动 →
## ESC 暂停 → 返回主菜单，全程真实画面截图归档。
##
## 运行方式（GUI，fixed-fps 快进；bash 直跑 GUI exe，勿用 PowerShell）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_p2f2_pause.gd
##
## 截图：probe_p2f2_game.png / _pause.png / _resume.png / _restart.png /
## _back_menu.png（项目根目录）。ESC 经 root.push_input 真实输入管线。

enum Stage {
	GAME_WAIT, ## 等战斗画面就绪 → 截图 → ESC。
	PAUSE_WAIT, ## 等暂停面板 → 截图 → ESC 恢复。
	RESUME_WAIT, ## 等面板消失 → 截图 → ESC 再次暂停。
	PAUSE2_WAIT, ## 等暂停面板 → 按「重新行动」。
	RESTART_WAIT, ## 等新局 → 截图 → ESC 暂停 → 按「返回主菜单」。
	MENU_WAIT, ## 等主菜单 → 截图 → 结束。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 600

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT


func _initialize() -> void:
	print("[P2F2GUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P2F2GUI] 主场景加载失败 %d" % err)
		quit(1)
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	# 防御驱动：升级面板若意外弹出则选候选 0（不干扰暂停验证主线）。
	var hud0 := _hud()
	if hud0 != null:
		var panel0 := hud0.get_upgrade_panel()
		if panel0 != null and panel0.visible and _stage_frame % 10 == 0:
			panel0.press_candidate(0)
	match _stage:
		Stage.GAME_WAIT:
			if _hud() != null and _stage_frame >= 120:
				_shot("game")
				_push_escape()
				print("[P2F2GUI] 已注入 ESC（进入暂停）")
				_next(Stage.PAUSE_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("战斗画面未就绪")
		Stage.PAUSE_WAIT:
			var hud := _hud()
			if hud != null and hud.is_pause_panel_visible() and _stage_frame >= 30:
				_shot("pause")
				_push_escape()
				print("[P2F2GUI] 已注入 ESC（继续行动）")
				_next(Stage.RESUME_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未出现（ESC 暂停失败）")
		Stage.RESUME_WAIT:
			var hud2 := _hud()
			if hud2 != null and not hud2.is_pause_panel_visible() \
					and _stage_frame >= 30:
				_shot("resume")
				_push_escape()
				print("[P2F2GUI] 已注入 ESC（再次暂停）")
				_next(Stage.PAUSE2_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未按 ESC 恢复关闭")
		Stage.PAUSE2_WAIT:
			var hud3 := _hud()
			if hud3 != null and hud3.is_pause_panel_visible() and _stage_frame >= 30:
				var btn := hud3.get_node("%PauseRestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[P2F2GUI] 已按暂停面板「重新行动」")
				_next(Stage.RESTART_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("第二次 ESC 暂停未出现")
		Stage.RESTART_WAIT:
			var hud4 := _hud()
			if hud4 != null and _stage_frame >= 60:
				_shot("restart")
				_push_escape()
				var btn4 := hud4.get_node("%PauseMenuButton") as Button
				if btn4 != null and hud4.is_pause_panel_visible():
					btn4.pressed.emit()
					print("[P2F2GUI] 已按暂停面板「返回主菜单」")
				_next(Stage.MENU_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停中重新行动未重载")
		Stage.MENU_WAIT:
			if current_scene != null and current_scene.name == "MainMenu" \
					and _stage_frame >= 30:
				_shot("back_menu")
				print("[P2F2GUI] 已回到主菜单，GUI 暂停闭环完成")
				_stage = Stage.DONE
				quit(0)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("未回到主菜单")
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


func _hud() -> GameHUD:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD


func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2f2_%s.png" % file_name)
	print("[P2F2GUI] 截图 probe_p2f2_%s.png f=%d" % [file_name, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2F2GUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	_stage = Stage.DONE
	quit(1)
