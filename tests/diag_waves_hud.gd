extends SceneTree
## P2-D1 波次系统实机 GUI 探针：主场景真实装配链下的波次 HUD 验证。
##
## 运行方式：
##   Godot --path <项目根> -s res://tests/diag_waves_hud.gd
##   （可加 --resolution 800x600 验证整数缩放下的显示）
##
## 产物：项目根下 probe_wave_*.png 截图 + stdout 文字实证（PROBE 行）。
##
## 两种波次配置：
## - 正式波次（60s×5）：验证真实参数下第 1 波 HUD（不等完整 5 分钟）；
## - 测试短波（1.5s×3、间隔 0.8s）：在真实主场景装配下驱动
##   波次切换/间隔/升级冻结/完成面板/重新开始的完整流程截图。
## 升级触发：add_experience(10)（一次升级、一层队列）→ 面板选择恢复。

enum Phase {
	OFFICIAL_W1, ## 正式波次：第 1 波 HUD（~2s 处截图）。
	SHORT_BUILD, ## 短波主场景装配。
	SHORT_W1, ## 短波第 1 波截图。
	SHORT_INTERMISSION, ## 间隔期截图（无新刷怪、既有敌人活动）。
	SHORT_W2, ## 第 2 波截图。
	UPGRADE_OPEN, ## 触发升级 → 冻结截图。
	UPGRADE_FREEZE_CHECK, ## 暂停期剩余时间不变（文字实证）。
	UPGRADE_RESUME, ## 选择升级 → 恢复截图。
	COMPLETE, ## 三波完成 → 完成面板截图。
	RESTART, ## 重新开始（新实例）→ 第 1 波截图。
	DONE,
}

var _frame: int = 0
var _phase: Phase = Phase.OFFICIAL_W1
var _phase_frame: int = 0

var _main: Node
var _player: OperatorPlayer
var _wave_manager: WaveManager
var _hud: GameHUD
var _upgrade_panel: UpgradePanel
## 波次信号观察。
var _wave_started_count: int = 0
var _current_wave_number: int = 0
var _pause_snapshot: float = -1.0
var _freeze_ok: bool = true
var _resolution_tag: String = "640"


func _initialize() -> void:
	# 按窗口宽度判定标签：800x600 窗口（1x 缩放）→ "800"；
	# 其余（含 1280x720 默认窗口，640x360 内容 2x 整数缩放）→ "640"。
	var window_width := DisplayServer.window_get_size().x
	_resolution_tag = "800" if window_width == 800 else "640"
	print("[WAVE] probe start (resolution tag = %s, window = %dx%d)" % [
		_resolution_tag, window_width, DisplayServer.window_get_size().y,
	])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_phase_frame += 1
	match _phase:
		Phase.OFFICIAL_W1: _tick_official()
		Phase.SHORT_BUILD: _tick_short_build()
		Phase.SHORT_W1: _tick_short_w1()
		Phase.SHORT_INTERMISSION: _tick_short_intermission()
		Phase.SHORT_W2: _tick_short_w2()
		Phase.UPGRADE_OPEN: _tick_upgrade_open()
		Phase.UPGRADE_FREEZE_CHECK: _tick_freeze_check()
		Phase.UPGRADE_RESUME: _tick_upgrade_resume()
		Phase.COMPLETE: _tick_complete()
		Phase.RESTART: _tick_restart()
		Phase.DONE:
			pass


func _enter_phase(phase: Phase) -> void:
	_phase = phase
	_phase_frame = 0


func _shot(name: String) -> void:
	var image := root.get_viewport().get_texture().get_image()
	image.save_png("res://probe_wave_%s_%s.png" % [name, _resolution_tag])
	print("[WAVE][PROBE] saved probe_wave_%s_%s.png" % [name, _resolution_tag])


func _connect_wave_signals() -> void:
	_wave_manager.wave_started.connect(
		func(number: int, _total: int, _duration: float) -> void:
			_wave_started_count += 1
			_current_wave_number = number
	)


func _load_main_with(waves: Array) -> void:
	_teardown()
	var main_scene := load("res://scenes/main/main.tscn") as PackedScene
	_main = main_scene.instantiate()
	if not waves.is_empty():
		var wm := _main.get_node("WorldRoot/GameWorld/WaveManager") as WaveManager
		var typed: Array[WaveData] = []
		for wave: Variant in waves:
			typed.append(wave as WaveData)
		wm.waves = typed
		wm.intermission_seconds = 0.8
		# 连接与计数清零都必须在 add_child（_ready → start_run）之前，
		# 否则第 1 波信号丢失/被清零。
		_wave_manager = wm
		_connect_wave_signals()
		_wave_started_count = 0
		_current_wave_number = 0
	root.add_child(_main)
	_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	_wave_manager = _main.get_node("WorldRoot/GameWorld/WaveManager") as WaveManager
	_hud = _main.get_node("HUDLayer/HUD") as GameHUD
	_upgrade_panel = _hud.get_upgrade_panel()


func _make_wave(number: int, duration: float, interval: float, max_alive: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	return wave


func _teardown() -> void:
	if _main != null and is_instance_valid(_main):
		_main.free()
	_main = null
	_player = null
	_wave_manager = null
	_hud = null
	_upgrade_panel = null


# ---------- 正式波次：第 1 波 HUD（约 2 秒处） ----------

func _tick_official() -> void:
	match _phase_frame:
		5:
			_load_main_with([]) # 不替换 → 正式 60s×5 波次。
		125:
			_shot("official_w1")
			var remaining := _wave_manager.get_remaining_seconds()
			print("[WAVE][PROBE] 正式波次第 1 波：wave=%d state=%d remaining=%.2f（HUD 应显示 第 1/5 波 剩余 00:58）" % [
				_current_wave_number, _wave_manager.get_state(), remaining,
			])
			_teardown()
			_enter_phase(Phase.SHORT_BUILD)


# ---------- 短波主场景：完整节奏流程 ----------

func _tick_short_build() -> void:
	match _phase_frame:
		5:
			_load_main_with([
				_make_wave(1, 1.5, 0.3, 8),
				_make_wave(2, 1.5, 0.25, 12),
				_make_wave(3, 1.5, 0.2, 16),
			])
			_enter_phase(Phase.SHORT_W1)


func _tick_short_w1() -> void:
	match _phase_frame:
		35:
			_shot("w1")
			print("[WAVE][PROBE] 短波第 1 波：wave=%d state=%d spawning=%s count=%d" % [
				_current_wave_number, _wave_manager.get_state(),
				str((_main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner).is_spawning()),
				(_main.get_node("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer).get_enemy_count(),
			])
			_enter_phase(Phase.SHORT_INTERMISSION)


func _tick_short_intermission() -> void:
	match _phase_frame:
		70:
			# w1 于 f95 附近结束（f5+90）；此处检查间隔特征。
			var state := _wave_manager.get_state()
			var spawner := _main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
			var count := (_main.get_node("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer).get_enemy_count()
			_shot("intermission")
			print("[WAVE][PROBE] 间隔期：state=%d（2=INTERMISSION）spawning=%s count=%d（既有敌人保留）" % [
				state, str(spawner.is_spawning()), count,
			])
			_enter_phase(Phase.SHORT_W2)


func _tick_short_w2() -> void:
	match _phase_frame:
		65:
			# 间隔 48 帧（0.8s）→ w2 约于 f143 开始；f65（相位）≈ 全局 f170。
			_shot("w2")
			print("[WAVE][PROBE] 第 2 波：wave=%d state=%d interval=%.2f max_alive=%d" % [
				_current_wave_number, _wave_manager.get_state(),
				(_main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner).spawn_interval,
				(_main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner).max_alive,
			])
			_enter_phase(Phase.UPGRADE_OPEN)


func _tick_upgrade_open() -> void:
	match _phase_frame:
		5:
			# 触发一次升级（一次 level_changed → 一层三选一队列）。
			_player.get_experience_manager().add_experience(10)
		25:
			if _upgrade_panel != null and _upgrade_panel.visible:
				_pause_snapshot = _wave_manager.get_remaining_seconds()
				_shot("upgrade_freeze")
				print("[WAVE][PROBE] 升级面板打开：action_active=%s 波次剩余=%.3f（快照）state=%d" % [
					str((_main.get_node("WorldRoot/GameWorld") as GameWorld).is_action_active()),
					_pause_snapshot, _wave_manager.get_state(),
				])
				_enter_phase(Phase.UPGRADE_FREEZE_CHECK)
			else:
				print("[WAVE][PROBE] WARN 升级面板未打开（经验触发失败），跳过冻结检查")
				_enter_phase(Phase.COMPLETE)


func _tick_freeze_check() -> void:
	match _phase_frame:
		70:
			# 暂停 60+ 帧后剩余时间应保持快照（波内冻结）。
			var now := _wave_manager.get_remaining_seconds()
			if absf(now - _pause_snapshot) < 0.001:
				print("[WAVE][PROBE] 波次冻结实证：暂停 70 帧后剩余 %.3f == 快照 %.3f（未递减）" % [
					now, _pause_snapshot,
				])
			else:
				_freeze_ok = false
				print("[WAVE][PROBE] FAIL 波次未冻结：%.3f != %.3f" % [now, _pause_snapshot])
			_shot("upgrade_frozen_later")
			# 选择第一项升级 → 面板关闭 → 战斗恢复。
			_upgrade_panel.press_candidate(0)
			_enter_phase(Phase.UPGRADE_RESUME)


func _tick_upgrade_resume() -> void:
	match _phase_frame:
		15:
			if not _upgrade_panel.visible \
					and (_main.get_node("WorldRoot/GameWorld") as GameWorld).is_action_active():
				_shot("upgrade_resumed")
				print("[WAVE][PROBE] 升级选择后恢复：面板关闭、行动恢复、波次剩余=%.3f（从快照继续）" % [
					_wave_manager.get_remaining_seconds(),
				])
			else:
				print("[WAVE][PROBE] FAIL 恢复异常：panel=%s action=%s" % [
					str(_upgrade_panel.visible),
					str((_main.get_node("WorldRoot/GameWorld") as GameWorld).is_action_active()),
				])
			_enter_phase(Phase.COMPLETE)


func _tick_complete() -> void:
	match _phase_frame:
		240:
			# w2 结束（f233 相位）→ 间隔 → w3（f281 相位）→ f371 完成。
			# 本相位 f240 ≈ 全局 f445，COMPLETED 应已达成。
			var state := _wave_manager.get_state()
			if state == WaveManager.State.COMPLETED:
				var panel_visible := _hud.get_complete_panel_visible()
				_shot("complete")
				print("[WAVE][PROBE] 行动完成：state=COMPLETED wave_started=%d 完成面板可见=%s" % [
					_wave_started_count, str(panel_visible),
				])
				_teardown()
				_enter_phase(Phase.RESTART)
			else:
				print("[WAVE][PROBE] WAIT 完成未达成：state=%d（继续等待）" % state)
				if _phase_frame > 500:
					print("[WAVE][PROBE] FAIL 完成超时")
					_teardown()
					_enter_phase(Phase.RESTART)


func _tick_restart() -> void:
	match _phase_frame:
		5:
			# 重新开始：全新主场景实例（等价 reload_current_scene）。
			_load_main_with([
				_make_wave(1, 1.5, 0.3, 8),
				_make_wave(2, 1.5, 0.25, 12),
				_make_wave(3, 1.5, 0.2, 16),
			])
		35:
			_shot("restart_w1")
			print("[WAVE][PROBE] 重新开始：wave=%d state=%d wave_started=%d（应从第 1 波重新开始）" % [
				_current_wave_number, _wave_manager.get_state(), _wave_started_count,
			])
			print("[WAVE][PROBE] freeze_ok=%s" % str(_freeze_ok))
			_teardown()
			_enter_phase(Phase.DONE)
			quit(0)
