extends SceneTree
## P2-D3 芬第一技能「冲锋号令·α型」GUI 实机探针：主场景真实装配链下的
## 技力充能/自动触发/DP 入账/发动提示/升级暂停冻结/恢复验证 + 截图。
##
## 运行方式：
##   Godot --path <项目根> -s res://tests/diag_skill.gd
##   （可加 --resolution 800x600 验证整数缩放下的显示）
##
## 产物：项目根下 probe_skill_*.png 截图 + stdout 文字实证（PROBE 行）。
##
## 流程：主场景装配（波 1 正常开始）→ 自然充能 600 帧（≈10s，波内
## 敌人照常刷出/追逐）→ 技力 ≈10 截图 → advance_time(20) 凑满 30s
## 自动触发：DP +6 +「技能发动！」提示截图 → 升级暂停：技力与提示
## 计时双双冻结截图 → 选择升级恢复行动。

enum Phase {
	BUILD, ## 主场景加载（波 1 正常开始，技能系统随装配创建）。
	CHARGE10, ## 自然充能 600 帧（≈10s，战斗照常运行）。
	TRIGGER, ## advance_time(20) 凑满 → 自动触发：DP+6 + 发动提示。
	PAUSE_FREEZE, ## 升级暂停：技力与提示计时冻结。
	RESUME, ## 选择升级恢复行动。
	DONE,
}

var _frame: int = 0
var _phase: Phase = Phase.BUILD
var _phase_frame: int = 0

var _main: Node
var _player: OperatorPlayer
var _world: GameWorld
var _controller: FangSkillController
var _dp: DPManager
var _hud: GameHUD
var _upgrade_panel: UpgradePanel
var _resolution_tag: String = "640"

## 冻结断言快照。
var _pause_sp: float = 0.0
var _pause_alert: float = 0.0


func _initialize() -> void:
	var window_width := DisplayServer.window_get_size().x
	_resolution_tag = "800" if window_width == 800 else "640"
	print("[SKILL] probe start (resolution tag = %s, window = %dx%d)" % [
		_resolution_tag, window_width, DisplayServer.window_get_size().y,
	])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_phase_frame += 1
	match _phase:
		Phase.BUILD: _tick_build()
		Phase.CHARGE10: _tick_charge()
		Phase.TRIGGER: _tick_trigger()
		Phase.PAUSE_FREEZE: _tick_pause()
		Phase.RESUME: _tick_resume()
		Phase.DONE:
			if _phase_frame == 2:
				quit(0)


func _enter(phase: Phase) -> void:
	_phase = phase
	_phase_frame = 0


func _shot(name: String) -> void:
	var image := root.get_viewport().get_texture().get_image()
	image.save_png("res://probe_skill_%s_%s.png" % [name, _resolution_tag])
	print("[SKILL][PROBE] saved probe_skill_%s_%s.png" % [name, _resolution_tag])


func _tick_build() -> void:
	if _phase_frame == 1:
		_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
		root.add_child(_main)
	if _phase_frame >= 40:
		_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
		_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
		_hud = _main.get_node("HUDLayer/HUD") as GameHUD
		_upgrade_panel = _hud.get_upgrade_panel()
		_controller = _world.get_skill_controller()
		_dp = _world.get_dp_manager()
		if _controller == null or _dp == null:
			printerr("[SKILL][PROBE] build FAIL: 技能系统未装配")
			_enter(Phase.DONE)
			return
		var text := _hud.get_skill_text()
		var dp_text := _hud.get_dp_text()
		print("[SKILL][PROBE] build: skill_text='%s' dp='%s' sp=%.3f max=%.0f action_active=%s" % [
			text, dp_text, _controller.get_sp(), _controller.get_max_sp(),
			str(_world.is_action_active()),
		])
		if text.contains("技力 0/30") and dp_text == "DP 0":
			print("[SKILL][PROBE] build: OK（初始 SP=0、DP=0）")
		else:
			printerr("[SKILL][PROBE] build FAIL: 初始显示异常")
		_enter(Phase.CHARGE10)


func _tick_charge() -> void:
	if _phase_frame >= 600:
		var text := _hud.get_skill_text()
		var ratio := _hud.get_skill_bar_ratio()
		var sp := _controller.get_sp()
		print("[SKILL][PROBE] charge 600 帧（+build 40 帧 ≈10.7s）: skill_text='%s' ratio=%.3f sp=%.3f dp=%d" % [
			text, ratio, sp, _dp.get_dp(),
		])
		if text.contains("技力 10/30") and ratio > 0.30 and ratio < 0.40 \
				and _dp.get_dp() == 0:
			print("[SKILL][PROBE] natural charge: OK（每秒 +1 技力、DP 未触发）")
		else:
			printerr("[SKILL][PROBE] natural charge FAIL")
		_shot("charge")
		_enter(Phase.TRIGGER)


func _tick_trigger() -> void:
	if _phase_frame == 1:
		# 从 ≈10.7 再推进 20s → 累计 30.7s → 自动触发一次（溢出结转）。
		_controller.advance_time(20.0)
	if _phase_frame >= 2:
		var text := _hud.get_skill_text()
		var dp_text := _hud.get_dp_text()
		var alert := _hud.is_skill_alert_visible()
		print("[SKILL][PROBE] trigger: skill_text='%s' dp='%s' sp=%.3f alert_visible=%s" % [
			text, dp_text, _controller.get_sp(), str(alert),
		])
		if _dp.get_dp() == 6 and alert and text.contains("技力 0/30"):
			print("[SKILL][PROBE] auto trigger: OK（DP=6、发动提示显示、SP 归零续充）")
		else:
			printerr("[SKILL][PROBE] auto trigger FAIL")
		_shot("alert")
		_enter(Phase.PAUSE_FREEZE)


func _tick_pause() -> void:
	if _phase_frame == 1:
		# 触发升级 → 行动暂停（UpgradeController → GameWorld 统一下发）。
		var need := _player.get_experience_manager().experience_to_next_level
		_player.get_experience_manager().add_experience(need)
		_pause_sp = _controller.get_sp()
		_pause_alert = _hud.get_skill_alert_time_left()
	if _phase_frame >= 60:
		var active: bool = _world.is_action_active()
		var sp_frozen: bool = _controller.get_sp() == _pause_sp
		var alert_frozen: bool = _hud.get_skill_alert_time_left() == _pause_alert
		print("[SKILL][PROBE] pause: action_active=%s sp %.3f→%.3f（frozen=%s）alert %.3f→%.3f（frozen=%s）panel=%s" % [
			str(active), _pause_sp, _controller.get_sp(), str(sp_frozen),
			_pause_alert, _hud.get_skill_alert_time_left(), str(alert_frozen),
			str(_upgrade_panel.visible),
		])
		if not active and sp_frozen and alert_frozen and _upgrade_panel.visible:
			print("[SKILL][PROBE] pause freeze: OK（升级暂停技力与提示计时双冻结）")
		else:
			printerr("[SKILL][PROBE] pause freeze FAIL")
		_shot("pause")
		_enter(Phase.RESUME)


func _tick_resume() -> void:
	if _phase_frame == 1:
		_upgrade_panel.press_candidate(0)
	if _phase_frame >= 12:
		var active: bool = _world.is_action_active()
		var sp := _controller.get_sp()
		print("[SKILL][PROBE] resume: action_active=%s sp=%.3f（从冻结值继续充能）" % [
			str(active), sp,
		])
		if active and sp >= _pause_sp:
			print("[SKILL][PROBE] resume charge: OK")
		else:
			printerr("[SKILL][PROBE] resume charge FAIL")
		print("[SKILL][PROBE] done")
		_enter(Phase.DONE)
