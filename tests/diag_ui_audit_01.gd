extends SceneTree
## UI-AUDIT-01 只读截图探针：主菜单 → 战斗 HUD → 升级三选一（真实进入
## 升级选择状态）→ 暂停 → 失败结算 → 通关结算，全部真实 GUI 运行截图。
##
## 本探针为纯截图辅助（只读盘点），不修改任何产品数据：短波次为运行时
## 新建 WaveData 实例，不写回静态 .tres；经验为运行时喂入，不写回资源。
##
## 运行方式（GUI 1280x720，fixed-fps 快进；bash 直跑 GUI exe）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_ui_audit_01.gd
##
## 截图输出：res://logs/ui_audit_01/01_main_menu.png ...
##           02_game_hud.png / 04_upgrade.png / 03_pause.png /
##           05_failed.png / 06_complete.png

enum Stage {
	MENU_WAIT, ## 主菜单就绪 → 截图 → 按「开始行动」。
	GAME_WAIT, ## 战斗推进（敌人接触）→ 截图 → 触发真实升级。
	UPGRADE_WAIT, ## 等升级面板弹出（真实升级会话）→ 截图 → 选候选 0。
	POST_UPGRADE_WAIT, ## 等面板关闭、行动恢复 → ESC。
	PAUSE_WAIT, ## 等暂停面板 → 截图 → ESC 恢复。
	RESUME_WAIT, ## 等恢复 → 注入致命伤害。
	FAIL_WAIT, ## 等失败面板 → 截图 → 按「重新行动」。
	RESTART_WAIT, ## 等新局 → 注入短波次。
	FULL_RUN, ## 保活 + 自动选升级跑到通关。
	COMPLETE_WAIT, ## 等完成面板 → 截图 → 结束。
	DONE,
}

const MAIN_MENU_SCENE := "res://scenes/main/main_menu.tscn"
const SWITCH_TIMEOUT: int = 600
const LONG_WAIT_TIMEOUT: int = 42000
const SHORT_WAVE_SECONDS: float = 2.0
const SHORT_INTERMISSION: float = 2.0
const SHOT_DIR := "res://logs/ui_audit_01"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.MENU_WAIT
var _scene_before_switch: Node = null
var _exp_fed: bool = false


func _initialize() -> void:
	print("[UIAUDIT] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MAIN_MENU_SCENE)
	if err != OK:
		printerr("[UIAUDIT] 主菜单场景加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/ui_audit_01")
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	if _stage != Stage.UPGRADE_WAIT:
		_consume_stray_upgrade_panel()
	match _stage:
		Stage.MENU_WAIT:
			if current_scene != null and current_scene.name == "MainMenu" \
					and _stage_frame >= 60:
				_shot("01_main_menu")
				var btn := current_scene.get_node("%StartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[UIAUDIT] 已按「开始行动」")
					_next(Stage.GAME_WAIT)
				else:
					_fail_exit("未找到主菜单开始按钮")
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("主菜单未就绪")
		Stage.GAME_WAIT:
			if _hud() != null and _stage_frame >= 240:
				_shot("02_game_hud")
				var panel := _upgrade_panel()
				if panel != null and panel.visible:
					# 战斗中已自然拾取到经验进入升级会话：直接截图。
					print("[UIAUDIT] 战斗中自然进入升级会话")
					_next(Stage.UPGRADE_WAIT)
					return
				_feed_levelup()
				print("[UIAUDIT] 已喂入经验（触发真实升级会话）")
				_next(Stage.UPGRADE_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("战斗画面未就绪")
		Stage.UPGRADE_WAIT:
			var panel := _upgrade_panel()
			if panel != null and panel.visible and _stage_frame >= 20:
				_shot("04_upgrade")
				panel.press_candidate(0)
				print("[UIAUDIT] 已选择升级候选 0")
				_next(Stage.POST_UPGRADE_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("升级面板未弹出（升级会话未触发）")
		Stage.POST_UPGRADE_WAIT:
			var panel2 := _upgrade_panel()
			if (panel2 == null or not panel2.visible) and _stage_frame >= 30:
				_push_escape()
				print("[UIAUDIT] 已注入 ESC（进入暂停）")
				_next(Stage.PAUSE_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("升级面板未在选择后关闭")
		Stage.PAUSE_WAIT:
			var hud := _hud()
			if hud != null and hud.is_pause_panel_visible() and _stage_frame >= 20:
				_shot("03_pause")
				_push_escape()
				print("[UIAUDIT] 已注入 ESC（继续行动）")
				_next(Stage.RESUME_WAIT)
			elif _hud() != null and _stage_frame % 30 == 0 \
					and _stage_frame < SWITCH_TIMEOUT:
				# 升级面板再次弹出会旁路 ESC：吃掉后由下轮重试补发。
				_push_escape()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未出现")
		Stage.RESUME_WAIT:
			var hud2 := _hud()
			if hud2 != null and not hud2.is_pause_panel_visible() \
					and _stage_frame >= 20:
				var player := _player()
				if player != null:
					player.take_damage(100000.0)
					print("[UIAUDIT] 已注入致命伤害（进入失败结算）")
				_next(Stage.FAIL_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未按 ESC 恢复关闭")
		Stage.FAIL_WAIT:
			var hud3 := _hud()
			if hud3 != null and hud3.is_failed_panel_visible() \
					and _stage_frame >= 30:
				_shot("05_failed")
				_scene_before_switch = current_scene
				var btn := hud3.get_node("%RestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[UIAUDIT] 已按失败面板「重新行动」")
					_next(Stage.RESTART_WAIT)
				else:
					_fail_exit("未找到重新行动按钮")
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("失败面板未出现")
		Stage.RESTART_WAIT:
			if _main_reloaded() and _stage_frame >= 30:
				_prepare_short_waves()
				print("[UIAUDIT] 新局就绪，已注入测试短波次")
				_next(Stage.FULL_RUN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("重新行动未重载主场景")
		Stage.FULL_RUN:
			var hud4 := _hud()
			if hud4 != null and hud4.get_complete_panel_visible():
				print("[UIAUDIT] 完整五波已通关")
				_next(Stage.COMPLETE_WAIT)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail_exit("完整运行超时（未到达完成面板）")
		Stage.COMPLETE_WAIT:
			if _stage_frame >= 30:
				_shot("06_complete")
				print("[UIAUDIT] 全部 6 界面截图完成")
				_stage = Stage.DONE
				quit(0)
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## 非升级阶段吃掉意外弹出的升级面板（自然拾取升级噪声），
## 并做战斗保活（防长跑死亡）。FULL_RUN 依赖同一驱动（保活 +
## 自动选候选 0）跑完整五波；仅 UPGRADE_WAIT 排除（正在等待面板）。
func _consume_stray_upgrade_panel() -> void:
	if _stage == Stage.MENU_WAIT:
		return
	var player := _player()
	if player != null and not player.is_dead() and _frame % 10 == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	if _stage == Stage.UPGRADE_WAIT:
		return
	var hud := _hud()
	if hud == null:
		return
	var panel := hud.get_upgrade_panel()
	if panel != null and panel.visible:
		panel.press_candidate(0)


## 喂入恰升 1 级的经验（等级 1 阈值 = 10，喂 11）。
func _feed_levelup() -> void:
	var player := _player()
	if player == null:
		return
	player.collect_experience(player.get_experience_manager() \
		.experience_to_next_level + 1)


func _upgrade_panel() -> UpgradePanel:
	var hud := _hud()
	if hud == null:
		return null
	return hud.get_upgrade_panel()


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


func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s.png" % [SHOT_DIR, file_name])
	print("[UIAUDIT] 截图 %s.png f=%d" % [file_name, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[UIAUDIT][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	_stage = Stage.DONE
	quit(1)
