extends SceneTree
## P2-F3 GUI 实机结算统计探针：战斗 → 玩家死亡 → 失败面板（统计截图）→
## 重新行动 → 注入短波次跑完整五波 → 通关面板（统计截图）。
##
## 运行方式（GUI，fixed-fps 快进；bash 直跑 GUI exe，勿用 PowerShell）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_p2f3_summary.gd
##
## 截图：probe_p2f3_battle.png / _failed.png / _complete.png（项目根目录）。

enum Stage {
	GAME_WAIT, ## 战斗推进（等击杀积累）→ 造伤进入失败。
	FAIL_WAIT, ## 等失败面板 → 截图 → 按「重新行动」。
	RESTART_WAIT, ## 等新局 → 注入短波次。
	FULL_RUN, ## 保活+自动选升级跑到通关。
	COMPLETE_WAIT, ## 等完成面板 → 截图 → 结束。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 600
const LONG_WAIT_TIMEOUT: int = 42000
const SHORT_WAVE_SECONDS: float = 2.0
const SHORT_INTERMISSION: float = 2.0

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT
var _scene_before_switch: Node = null


func _initialize() -> void:
	print("[P2F3GUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P2F3GUI] 主场景加载失败 %d" % err)
		quit(1)
		return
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
				_shot("battle")
				_ensure_no_upgrade_panel()
				var player := _player()
				if player != null:
					player.take_damage(100000.0)
					print("[P2F3GUI] 已注入致命伤害（进入失败结算）")
				_next(Stage.FAIL_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("战斗画面未就绪")
		Stage.FAIL_WAIT:
			var hud := _hud()
			if hud != null and hud.is_failed_panel_visible() and _stage_frame >= 30:
				_shot("failed")
				_scene_before_switch = current_scene
				var btn := hud.get_node("%RestartButton") as Button
				if btn != null:
					btn.pressed.emit()
					print("[P2F3GUI] 已按失败面板「重新行动」")
				_next(Stage.RESTART_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("失败面板未出现")
		Stage.RESTART_WAIT:
			if _main_reloaded() and _stage_frame >= 30:
				_prepare_short_waves()
				print("[P2F3GUI] 新局就绪，已注入测试短波次")
				_next(Stage.FULL_RUN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("重新行动未重载主场景")
		Stage.FULL_RUN:
			var hud2 := _hud()
			if hud2 != null and hud2.get_complete_panel_visible():
				print("[P2F3GUI] 完整五波已通关")
				_next(Stage.COMPLETE_WAIT)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail_exit("完整运行超时（未到达完成面板）")
		Stage.COMPLETE_WAIT:
			if _stage_frame >= 30:
				_shot("complete")
				var summary := _hud().get_complete_summary_lines()
				for line: String in summary:
					print("[P2F3GUI] 结算统计：%s" % line)
				print("[P2F3GUI] GUI 结算统计闭环完成")
				_stage = Stage.DONE
				quit(0)
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


func _drive_helpers() -> void:
	# 合成保活：每 10 帧写满 HP（防长跑死亡）。
	var player := _player()
	if player != null and not player.is_dead() and _frame % 10 == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	# 升级面板自动选候选 0。
	var hud := _hud()
	if hud != null and _frame % 10 == 0:
		var panel := hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)


func _ensure_no_upgrade_panel() -> void:
	var hud := _hud()
	if hud == null:
		return
	var panel := hud.get_upgrade_panel()
	if panel == null:
		return
	var guard := 0
	while panel.visible and guard < 30:
		guard += 1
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


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2f3_%s.png" % file_name)
	print("[P2F3GUI] 截图 probe_p2f3_%s.png f=%d" % [file_name, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2F3GUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	_stage = Stage.DONE
	quit(1)
