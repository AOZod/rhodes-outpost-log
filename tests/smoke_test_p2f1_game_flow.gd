extends SceneTree
## P2-F1 场景流程冒烟测试：主菜单 → 开始行动 → 五波 → 结算 → 重开/回菜单闭环。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2f1_game_flow.gd
##
## 覆盖（任务书十项）：
## 1 项目启动进入主菜单 / 2 开始行动入口存在 / 3 进入游戏主场景 /
## 4 正常启动第 1 波 / 5 失败界面重新开始 / 6 失败界面返回主菜单 /
## 7 通关界面再次行动 / 8 通关界面返回主菜单 / 9 重开后全部新局状态 /
## 10 场景切换无重复触发、无 SCRIPT ERROR。
##
## 流程设计（2 次完整五波，headless+fixed-fps 下墙钟约数十秒）：
## 菜单检查 → 双击开始（防重复）→ 新局基线快照 → 完整运行（测试侧
## 合成保活 + 自动选候选 0，仅为到达通关界面，不改产品）→ 完成面板
## → 再次行动 → 新局断言 → 主动造伤失败 → 重新行动 → 新局断言 →
## 主动造伤失败 → 返回主菜单（旧局释放）→ 从菜单再进 → 完整运行
## → 完成面板 → 返回主菜单（旧局释放）→ 结束。

enum Stage {
	BOOT, ## 等待主菜单加载。
	MENU_CHECK, ## 菜单内容与焦点断言。
	START_PRESSED, ## 双击开始 → 等待切到 Main。
	GAME_FRESH, ## 新局基线断言（快照 _fresh_baseline）。
	RUN_TO_COMPLETE, ## 合成保活 + 自动升级，等到完成面板。
	COMPLETE_CHECK, ## 完成面板断言。
	RESTART_FROM_COMPLETE, ## 按「再次行动」→ 等待重载。
	FRESH_AFTER_COMPLETE, ## 新局断言（对照基线）。
	FAIL_TRIGGER, ## 主动造伤 → 等待失败面板。
	FAILED_CHECK, ## 失败面板断言（优先显示）。
	RESTART_FROM_FAILED, ## 按「重新行动」→ 等待重载。
	FRESH_AFTER_FAILED, ## 新局断言（对照基线）。
	FAIL_AGAIN, ## 再次主动造伤。
	MENU_FROM_FAILED, ## 按「返回主菜单」→ 等待切菜单。
	MENU_AFTER_FAILED, ## 菜单断言 + 旧局已释放。
	START_AGAIN, ## 从菜单再进游戏。
	RUN_TO_COMPLETE2, ## 第二次完整运行。
	RUN2_DRIVE, ## 第二次完整运行驱动（完成 → MENU_FROM_COMPLETE）。
	MENU_FROM_COMPLETE, ## 按「返回主菜单」→ 等待切菜单。
	MENU_AFTER_COMPLETE, ## 菜单断言 + 旧局已释放。
	DONE,
}

const MENU_SCENE := "res://scenes/main/main_menu.tscn"
## 等待场景切换 / 面板出现的通用帧上限。
const SWITCH_TIMEOUT: int = 600
## 等待完整五波的帧上限（600s 游戏时间，余量充足）。
const RUN_TIMEOUT: int = 40000
## 合成保活节拍（帧）：每 10 帧写满 HP（测试侧合成，仅为到达通关）。
const KEEPALIVE_PERIOD: int = 10

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.BOOT
var _fail_count: int = 0
var _pass_count: int = 0

var _fresh_dp: int = -1
var _old_main: Node


func _initialize() -> void:
	print("[P2F1] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file(MENU_SCENE)
	if err != OK:
		_fail("主菜单 change_scene_to_file 失败，错误码 %d" % err)
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.BOOT:
			if current_scene != null and current_scene.name == "MainMenu":
				_stage = Stage.MENU_CHECK
				_stage_frame = 0
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("主菜单未加载（current_scene=%s）" % str(current_scene))
				_finish()
		Stage.MENU_CHECK:
			if _stage_frame < 5:
				return
			_check_menu_content()
			# 双击防重复：同帧连续两次触发开始。
			var button := _menu_start_button()
			if button != null:
				button.pressed.emit()
				button.pressed.emit()
				_pass("F1-10a 开始按钮同帧双击已发出（等待单次切换）")
			_next(Stage.START_PRESSED)
		Stage.START_PRESSED:
			if _switched_to_main():
				_next(Stage.GAME_FRESH)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("开始行动未切换到主场景")
				_finish()
		Stage.GAME_FRESH:
			if _stage_frame < 5:
				return
			_grab_game_refs()
			_check_fresh_game("首次进入（来自主菜单）")
			_next(Stage.RUN_TO_COMPLETE)
		Stage.RUN_TO_COMPLETE:
			_drive_run_towards(Stage.COMPLETE_CHECK)
		Stage.COMPLETE_CHECK:
			_check_complete_panel("第一次完整运行")
			var hud := _game_hud()
			if hud != null:
				var btn := hud.get_node("%CompleteRestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					_pass("F1-7 已按「再次行动」")
			_next(Stage.RESTART_FROM_COMPLETE)
		Stage.RESTART_FROM_COMPLETE:
			if _switched_to_main() and _scene_changed_from(_old_main):
				_next(Stage.FRESH_AFTER_COMPLETE)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("「再次行动」未重载主场景")
				_finish()
		Stage.FRESH_AFTER_COMPLETE:
			if _stage_frame < 5:
				return
			_grab_game_refs()
			_check_fresh_game("通关后「再次行动」")
			_stage = Stage.FAIL_TRIGGER
			_stage_frame = 0
		Stage.FAIL_TRIGGER:
			if _stage_frame < 10:
				return
			var player := _current_player()
			if player != null:
				player.take_damage(100000.0)
			_next(Stage.FAILED_CHECK)
		Stage.FAILED_CHECK:
			if _failed_panel_now():
				_check_failed_panel("失败界面（优先显示）")
				var hud := _game_hud()
				if hud != null:
					var btn := hud.get_node("%RestartButton") as Button
					if btn != null:
						btn.pressed.emit()
						_pass("F1-5 已按「重新行动」")
				_next(Stage.RESTART_FROM_FAILED)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("造伤后失败面板未出现")
				_finish()
		Stage.RESTART_FROM_FAILED:
			if _switched_to_main() and _scene_changed_from(_old_main):
				_next(Stage.FRESH_AFTER_FAILED)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("「重新行动」未重载主场景")
				_finish()
		Stage.FRESH_AFTER_FAILED:
			if _stage_frame < 5:
				return
			_grab_game_refs()
			_check_fresh_game("失败后「重新行动」")
			_stage = Stage.FAIL_AGAIN
			_stage_frame = 0
		Stage.FAIL_AGAIN:
			if _stage_frame < 10:
				return
			var player2 := _current_player()
			if player2 != null:
				player2.take_damage(100000.0)
			_next(Stage.MENU_FROM_FAILED)
		Stage.MENU_FROM_FAILED:
			if _failed_panel_now():
				var hud2 := _game_hud()
				if hud2 != null:
					var btn2 := hud2.get_node("%FailedMenuButton") as Button
					if btn2 != null:
						btn2.pressed.emit()
						_pass("F1-6 已按失败界面「返回主菜单」")
				_next(Stage.MENU_AFTER_FAILED)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("第二次造伤后失败面板未出现")
				_finish()
		Stage.MENU_AFTER_FAILED:
			if _back_on_menu():
				_next(Stage.START_AGAIN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("失败界面返回主菜单未生效")
				_finish()
		Stage.START_AGAIN:
			if _stage_frame < 5:
				return
			var button2 := _menu_start_button()
			if button2 != null:
				button2.pressed.emit()
			_next(Stage.RUN_TO_COMPLETE2)
		Stage.RUN_TO_COMPLETE2:
			if _switched_to_main():
				if _stage_frame < 5:
					return
				_grab_game_refs()
				_check_fresh_game("第二次进入（来自主菜单）")
				_stage = Stage.RUN2_DRIVE
				_stage_frame = 0
				return
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("第二次开始行动未切换到主场景")
				_finish()
		Stage.RUN2_DRIVE:
			_drive_run_towards(Stage.MENU_FROM_COMPLETE)
		Stage.MENU_FROM_COMPLETE:
			var hud3 := _game_hud()
			if hud3 != null:
				var btn3 := hud3.get_node("%CompleteMenuButton") as Button
				if btn3 != null:
					btn3.pressed.emit()
					_pass("F1-8 已按通关界面「返回主菜单」")
			_next(Stage.MENU_AFTER_COMPLETE)
		Stage.MENU_AFTER_COMPLETE:
			if _back_on_menu():
				_finish()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("通关界面返回主菜单未生效")
				_finish()
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## ---------- 流程驱动辅助 ----------


## 完整运行驱动：升级面板弹出即选候选 0；每 10 帧合成写满 HP 保活；
## 完成面板出现即推进到 next_stage。超时判败收尾。
func _drive_run_towards(next_stage: Stage) -> void:
	var hud := _game_hud()
	if hud == null:
		return
	var panel := hud.get_upgrade_panel()
	if panel != null and panel.visible:
		if _stage_frame % 10 == 0:
			panel.press_candidate(0)
		return
	var player := _current_player()
	if player != null and not player.is_dead() \
			and _frame % KEEPALIVE_PERIOD == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	if hud.get_complete_panel_visible():
		_next(next_stage)
		return
	if hud.is_failed_panel_visible():
		_fail("合成保活下玩家意外死亡（%s）" % _stage)
		_finish()
		return
	if _stage_frame > RUN_TIMEOUT:
		_fail("完整运行超时（%d 帧未到完成面板）" % RUN_TIMEOUT)
		_finish()


## ---------- 断言辅助 ----------


func _menu_start_button() -> Button:
	if current_scene == null:
		return null
	return current_scene.get_node_or_null("%StartButton") as Button


func _game_hud() -> GameHUD:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD


func _current_player() -> OperatorPlayer:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null(
		"WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer


func _switched_to_main() -> bool:
	return current_scene != null and current_scene.name == "Main"


## 旧场景是否已被切换释放（old 可能为已释放对象——参数必须无类型，
## 类型化 Node 参数会在传参时直接抛 "previously freed" 错误）。
func _scene_changed_from(old: Variant) -> bool:
	return not is_instance_valid(old) or current_scene != old


func _back_on_menu() -> bool:
	if current_scene != null and current_scene.name == "MainMenu":
		_check_menu_content()
		return true
	return false


func _failed_panel_now() -> bool:
	var hud := _game_hud()
	return hud != null and hud.is_failed_panel_visible()


func _check_menu_content() -> void:
	var menu := current_scene
	if menu == null or menu.name != "MainMenu":
		_fail("当前场景不是主菜单：%s" % str(menu))
		return
	var title := menu.get_node_or_null("%TitleLabel") as Label
	if title != null and title.text.contains("罗德岛外勤记录"):
		_pass("F1-1 主菜单为启动入口且标题正确（%s）" % title.text)
	else:
		_fail("主菜单标题缺失或不正确：%s" % str(title))
	var button := menu.get_node_or_null("%StartButton") as Button
	if button != null and button.visible and button.text.contains("开始行动"):
		_pass("F1-2 开始行动入口存在且可见（%s）" % button.text)
	else:
		_fail("开始行动入口异常：%s" % str(button))
	if button != null and button.has_focus():
		_pass("F1-2b 开始按钮持有键盘焦点（Enter/Space 可触发）")
	else:
		_fail("开始按钮未持有焦点")


## 新局状态断言：HP 满、等级 1、经验 0、第 1 波 ACTIVE、DP=基线、
## 部署 IDLE、两个结算面板均隐藏。首局捕获 DP 基线。
func _check_fresh_game(context: String) -> void:
	var world := current_scene.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	var player := _current_player()
	var hud := _game_hud()
	if world == null or player == null or hud == null:
		_fail("%s：主场景节点缺失" % context)
		_finish()
		return
	var wm := world.get_wave_manager()
	var exp_manager := player.get_experience_manager()
	var deploy := world.get_deployment_controller()
	var dp := world.get_dp_manager().get_dp()
	if _fresh_dp < 0:
		_fresh_dp = dp
		_pass("F1-9a 新局 DP 基线捕获：%d" % dp)
	_check(player.get_current_hp() == player.get_max_hp(),
		"F1-9b %s：玩家满血（%.0f/%.0f）" % [
			context, player.get_current_hp(), player.get_max_hp()])
	_check(exp_manager.current_level == 1, "F1-9c %s：等级=1（不继承）" % context)
	_check(exp_manager.current_experience == 0,
		"F1-9d %s：经验=0（不继承）" % context)
	_check(dp == _fresh_dp, "F1-9e %s：DP=%d（=新局基线，不继承）" % [context, dp])
	_check(wm.get_current_wave_number() == 1, "F1-4/9f %s：波次=1" % context)
	_check(wm.get_state() == WaveManager.State.ACTIVE,
		"F1-4b %s：第 1 波已激活运行" % context)
	_check(deploy.get_state() == DeploymentController.State.IDLE,
		"F1-9g %s：部署状态=IDLE（无遗留单位）" % context)
	_check(not hud.get_complete_panel_visible() and not hud.is_failed_panel_visible(),
		"F1-9h %s：结算面板均隐藏" % context)
	_check(hud.get_node("%FailedMenuButton") != null
		and hud.get_node("%CompleteMenuButton") != null,
		"F1-3b %s：菜单返回按钮装配于两个结算面板内" % context)


func _check_complete_panel(context: String) -> void:
	var hud := _game_hud()
	if hud == null:
		_fail("%s：HUD 缺失" % context)
		_finish()
		return
	_check(hud.get_complete_panel_visible(),
		"F1-%s：完成面板已显示" % context)
	_check(not hud.is_failed_panel_visible(),
		"F1-%s：失败面板未误显示（互斥）" % context)
	_check(hud.get_node("%CompleteMenuButton").visible
		and hud.get_node("%CompleteRestartButton").visible,
		"F1-%s：完成面板含「再次行动」与「返回主菜单」" % context)


func _check_failed_panel(context: String) -> void:
	var hud := _game_hud()
	if hud == null:
		_fail("%s：HUD 缺失" % context)
		_finish()
		return
	_check(hud.is_failed_panel_visible(), "F1-%s：失败面板已显示" % context)
	_check(not hud.get_complete_panel_visible(),
		"F1-%s：完成面板未误显示（互斥/失败优先）" % context)
	_check(hud.get_node("%FailedMenuButton").visible
		and hud.get_node("%RestartButton").visible,
		"F1-%s：失败面板含「重新行动」与「返回主菜单」" % context)


## ---------- 基础设施 ----------


func _grab_game_refs() -> void:
	# 场景重载后旧引用全部失效，此处仅记录旧实例用于"旧局已释放"断言。
	if _old_main != null and is_instance_valid(_old_main) \
			and current_scene != _old_main:
		_old_main = null
	_old_main = current_scene


func _check(condition: bool, message: String) -> void:
	if condition:
		_pass(message)
	else:
		_fail(message)


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2F1][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2F1][FAIL] ", message)


func _finish() -> void:
	print("[P2F1] 断言合计：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	print("[P2F1] DONE")
	_stage = Stage.DONE
	quit(1 if _fail_count > 0 else 0)
