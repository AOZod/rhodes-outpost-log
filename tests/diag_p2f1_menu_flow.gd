extends SceneTree
## P2-F1 GUI 实机流程探针：主菜单 → 战斗 → 失败面板 → 重新行动 →
## 完整五波 → 完成面板 → 返回主菜单，全程真实画面截图归档。
##
## 运行方式（GUI，fixed-fps 快进）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_p2f1_menu_flow.gd
##
## 截图：probe_p2f1_menu.png / _game.png / _failed.png / _restart.png /
## _complete.png / _back_menu.png（项目根目录）。

enum Stage {
	MENU_WAIT, ## 等主菜单就绪 → 截图。
	START_WAIT, ## 按开始 → 等主场景。
	GAME_WAIT, ## 等第 1 波 → 截图。
	FAIL_WAIT, ## 造伤 → 等失败面板 → 截图。
	RESTART_WAIT, ## 按「重新行动」→ 等重载 → 截图。
	RUN_COMPLETE, ## 合成保活+自动升级 → 完整五波。
	COMPLETE_WAIT, ## 等完成面板 → 截图 → 按返回主菜单。
	BACK_MENU_WAIT, ## 等回到菜单 → 截图 → 结束。
	DONE,
}

const MENU_SCENE := "res://scenes/main/main_menu.tscn"
const SWITCH_TIMEOUT: int = 600
const RUN_TIMEOUT: int = 40000

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.MENU_WAIT


func _initialize() -> void:
	print("[P2F1GUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MENU_SCENE)
	if err != OK:
		printerr("[P2F1GUI] 主菜单加载失败 %d" % err)
		quit(1)
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.MENU_WAIT:
			if current_scene != null and current_scene.name == "MainMenu" \
					and _stage_frame >= 20:
				_shot("menu")
				var button := current_scene.get_node_or_null("%StartButton") as Button
				if button != null:
					button.pressed.emit()
					print("[P2F1GUI] 已按开始行动")
				_next(Stage.START_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("主菜单未加载")
		Stage.START_WAIT:
			if current_scene != null and current_scene.name == "Main":
				_next(Stage.GAME_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("开始行动未切换")
		Stage.GAME_WAIT:
			var hud := _hud()
			if hud != null and _stage_frame >= 30:
				_shot("game")
				var player := _player()
				if player != null:
					player.take_damage(100000.0)
					print("[P2F1GUI] 已造伤触发失败")
				_next(Stage.FAIL_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("主场景 HUD 未就绪")
		Stage.FAIL_WAIT:
			var hud2 := _hud()
			if hud2 != null and hud2.is_failed_panel_visible() and _stage_frame >= 30:
				_shot("failed")
				var btn := hud2.get_node("%RestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[P2F1GUI] 已按重新行动")
				_next(Stage.RESTART_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("失败面板未出现")
		Stage.RESTART_WAIT:
			var hud3 := _hud()
			if hud3 != null and not hud3.is_failed_panel_visible() \
					and _stage_frame >= 30:
				_shot("restart")
				print("[P2F1GUI] 重开成功，进入完整五波（合成保活）")
				_next(Stage.RUN_COMPLETE)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("重新行动未重载")
		Stage.RUN_COMPLETE:
			var hud4 := _hud()
			if hud4 == null:
				return
			var panel := hud4.get_upgrade_panel()
			if panel != null and panel.visible:
				if _stage_frame % 10 == 0:
					panel.press_candidate(0)
				return
			var player2 := _player()
			if player2 != null and not player2.is_dead() and _frame % 10 == 0:
				player2.get_runtime_stats().current_hp = player2.get_max_hp()
			if hud4.get_complete_panel_visible():
				_next(Stage.COMPLETE_WAIT)
				return
			if hud4.is_failed_panel_visible():
				_fail_exit("合成保活下意外失败")
				return
			if _stage_frame > RUN_TIMEOUT:
				_fail_exit("完整运行超时")
		Stage.COMPLETE_WAIT:
			var hud5 := _hud()
			if hud5 != null and _stage_frame >= 30:
				_shot("complete")
				var btn5 := hud5.get_node("%CompleteMenuButton") as Button
				if btn5 != null:
					btn5.pressed.emit()
					print("[P2F1GUI] 已按返回主菜单（通关界面）")
				_next(Stage.BACK_MENU_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("完成面板未出现")
		Stage.BACK_MENU_WAIT:
			if current_scene != null and current_scene.name == "MainMenu":
				if _stage_frame >= 20:
					_shot("back_menu")
					print("[P2F1GUI] 已回到主菜单，GUI 流程闭环完成")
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


func _player() -> OperatorPlayer:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null(
		"WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2f1_%s.png" % file_name)
	print("[P2F1GUI] 截图 probe_p2f1_%s.png f=%d" % [file_name, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2F1GUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	_stage = Stage.DONE
	quit(1)
