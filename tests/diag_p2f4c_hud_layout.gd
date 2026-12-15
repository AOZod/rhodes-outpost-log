extends SceneTree
## P2-F4-C GUI 实机验证探针：HUD 信息分组与布局优化的独立验证工具。
## 不进入 smoke 基线统计，单独报告 PASS/FAIL。
##
## 验证内容（对应 P2-F4-C 任务书第九节）：
##   A. 四条状态条 get_global_rect().size.x 均 ≤220px（不横穿）。
##   B. 几何：主 VBox 可见直接子节点 ≥8 且两两不重叠（E10 等价）、
##      EliteAlertLabel 与 HealthBar 不相交（E5 等价）、
##      DeployButton 与 UnitHpRowRanged 不相交（E10b 等价）。
##   C. 视觉状态：普通战斗 / 波次进行中 / 生命降低 / 技力增长 /
##      双单位在场 / 暂停恢复 / 重新行动后 HUD 正常。
##   D. 多分辨率（1280x720 / 800x600 / 1366x768 各跑一次）：关键控件
##      不越界、ControlsLabel 保持底部、状态条不重新扩展。
##   E. 截图至 logs/p2f4c/（文件名带窗口高度标注）。
##
## 运行方式（GUI，bash 直跑；PowerShell 会撞 HTTP_PROXY）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_p2f4c_hud_layout.gd

enum Stage {
	GAME_WAIT, ## 战斗就绪 → 几何断言 A/B + E5 注入 → 截图 01。
	WAVE_WAIT, ## 等首波开始（WaveLabel 可见）→ 截图 02（波次行可见）。
	HP_WAIT, ## 注入玩家伤害。
	HP_SHOT, ## 截图 03。
	SP_WAIT, ## 技力 advance_time 注入。
	SP_SHOT, ## 截图 04。
	DEPLOY_WAIT, ## 部署前线单位（进选位 → 轮换点）→ 等在场。
	DEPLOY2_WAIT, ## 部署远程单位 → 等在场。
	BOTH_SHOT, ## 双单位在场 → 截图 05。
	PAUSE_WAIT, ## 注入 ESC。
	PAUSE_CHECK, ## 等暂停面板 → 截图 06 → 再注入 ESC 恢复。
	RESUME_WAIT, ## 等恢复 → 触发重新行动。
	RESTART_WAIT, ## 等主场景重载 → 新局几何断言 + 截图 07 → 结束。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 600
const SHOT_DIR := "res://logs/p2f4c"
## 部署选位轮换偏移（相对玩家，命中部署区内的有效点）。
const PLACE_OFFSETS: Array[Vector2] = [
	Vector2(30, 0), Vector2(0, 30), Vector2(-30, 0), Vector2(0, -30),
	Vector2(45, 45), Vector2(-45, 45), Vector2(45, -45), Vector2(-45, -45),
]

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT
var _passes: int = 0
var _fails: int = 0
var _scene_before_restart: Node = null
var _place_offset_idx: int = 0
var _keepalive: bool = false
var _res_tag: String = ""

var _bar_names: Array[String] = [
	"%WaveBar", "%HealthBar", "%SkillBar", "%ExperienceBar",
]


func _initialize() -> void:
	print("[P2F4CGUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var win := DisplayServer.window_get_size()
	_res_tag = "%dx%d" % [win.x, win.y]
	print("[P2F4CGUI] 窗口客户区：", win)
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P2F4CGUI][FAIL] 主场景加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/p2f4c")
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	_drive_helpers()
	match _stage:
		Stage.GAME_WAIT:
			if _hud() != null and _player() != null and _stage_frame >= 240:
				_report_node_counts()
				_check_geometry("初始")
				_check_bounds()
				_check_e5_rects()
				_shot("01_normal_battle")
				_next(Stage.WAVE_WAIT)
			elif _hud() != null and _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("战斗画面未就绪")
			elif _stage_frame > SWITCH_TIMEOUT * 2:
				_fail_exit("主场景未加载")
		Stage.WAVE_WAIT:
			var wave_label := _hud().get_node("%WaveLabel") as Control \
				if _hud() != null else null
			if wave_label != null and wave_label.visible \
					and _stage_frame >= 10:
				_check_bar_widths("波次中")
				_shot("02_wave_active")
				_next(Stage.HP_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("首波未开始")
		Stage.HP_WAIT:
			if _stage_frame >= 5:
				var player := _player()
				if player != null:
					player.set("_invincible_time_left", 0.0)
					player.take_damage(35.0)
					_keepalive = true
				_next(Stage.HP_SHOT)
		Stage.HP_SHOT:
			if _stage_frame >= 10:
				_shot("03_hp_lowered")
				_next(Stage.SP_WAIT)
		Stage.SP_WAIT:
			if _world() == null:
				_fail_exit("GameWorld 丢失")
			elif _stage_frame >= 5:
				var skill := _world().get_skill_controller()
				if skill != null:
					skill.advance_time(18.0)
				_next(Stage.SP_SHOT)
		Stage.SP_SHOT:
			if _stage_frame >= 10:
				_shot("04_sp_growth")
				_world().get_dp_manager().add_dp(20)
				_next(Stage.DEPLOY_WAIT)
		Stage.DEPLOY_WAIT:
			if _world() == null or _player() == null:
				_fail_exit("GameWorld/玩家丢失（部署段）")
			else:
				_deployment_tick(&"support_operator_prototype")
				var ctl := _world().get_deployment_controller()
				if ctl.get_deployed_unit_by_id(
						&"support_operator_prototype") != null:
					print("[P2F4CGUI] 前线单位已部署")
					_world().get_dp_manager().add_dp(20)
					_next(Stage.DEPLOY2_WAIT)
				elif _stage_frame > SWITCH_TIMEOUT:
					_fail_exit("前线部署失败")
		Stage.DEPLOY2_WAIT:
			if _world() == null or _player() == null:
				_fail_exit("GameWorld/玩家丢失（远程部署段）")
			else:
				_deployment_tick(&"support_operator_ranged")
				var ctl2 := _world().get_deployment_controller()
				if ctl2.get_deployed_unit_by_id(
						&"support_operator_ranged") != null:
					print("[P2F4CGUI] 远程单位已部署")
					_next(Stage.BOTH_SHOT)
				elif _stage_frame > SWITCH_TIMEOUT:
					_fail_exit("远程部署失败")
		Stage.BOTH_SHOT:
			if _stage_frame >= 15:
				_check_e10b_rects()
				_check_bounds()
				_shot("05_both_deployed")
				_next(Stage.PAUSE_WAIT)
		Stage.PAUSE_WAIT:
			if _stage_frame >= 5:
				_push_escape()
				_next(Stage.PAUSE_CHECK)
		Stage.PAUSE_CHECK:
			if _hud() != null and _hud().is_pause_panel_visible() \
					and _stage_frame >= 20:
				_shot("06_pause")
				_push_escape()
				_next(Stage.RESUME_WAIT)
			elif _stage_frame % 30 == 0 and _stage_frame < SWITCH_TIMEOUT:
				_push_escape()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未出现")
		Stage.RESUME_WAIT:
			if _hud() != null and not _hud().is_pause_panel_visible() \
					and _stage_frame >= 20:
				_scene_before_restart = current_scene
				_hud().press_pause_restart()
				_next(Stage.RESTART_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("暂停面板未恢复关闭")
		Stage.RESTART_WAIT:
			if _main_reloaded() and _stage_frame >= 120:
				_report_node_counts()
				_check_geometry("重开后")
				_check_bounds()
				_shot("07_after_restart")
				_finish()
			elif _stage_frame > SWITCH_TIMEOUT * 2:
				_fail_exit("重新行动未重载主场景")
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## 部署选位状态机（p2d7 范式：进入选位 → 每几帧换偏移下点）。
## 注意：前线在场时聚合状态为 DEPLOYED（非 IDLE），远程进入选位
## 必须周期性重试 enter_placement_mode（per-type 资格由控制器内部
## 检查，失败信号不阻断后续重试）。
func _deployment_tick(unit_id: StringName) -> void:
	var ctl := _world().get_deployment_controller()
	if ctl.get_state() == DeploymentController.State.PLACEMENT:
		if _stage_frame % 5 == 0:
			var spot := _player().global_position \
				+ PLACE_OFFSETS[_place_offset_idx % PLACE_OFFSETS.size()]
			_place_offset_idx += 1
			ctl.request_place_at(spot)
		return
	if _player() != null and _stage_frame % 15 == 0:
		ctl.enter_placement_mode(unit_id)


## 保活（防长跑死亡）+ 升级面板自动选择。
func _drive_helpers() -> void:
	var player := _player()
	if player != null and _keepalive and not player.is_dead() \
			and _frame % 10 == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	var hud := _hud()
	if hud != null and _frame % 10 == 0:
		var panel := hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)


func _world() -> GameWorld:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("WorldRoot/GameWorld") as GameWorld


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
	return not is_instance_valid(_scene_before_restart) \
		or current_scene != _scene_before_restart


## 任务书第七节：节点数量实际核对（禁估算）。
func _report_node_counts() -> void:
	var hud := _hud()
	var margin := hud.get_node("MarginContainer") as Control
	var vbox := margin.get_child(0) as Control
	var total: int = vbox.get_child_count()
	var visible_count: int = 0
	for child: Node in vbox.get_children():
		var ctrl := child as Control
		if ctrl != null and ctrl.visible:
			visible_count += 1
	print("[P2F4CGUI] VBox 直接子节点：总数=%d 可见=%d（红线 ≥8）"
		% [total, visible_count])


## A + B 几何断言：bar 宽度、可见子节点两两不重叠（E10 等价）。
func _check_geometry(tag: String) -> void:
	_check_bar_widths(tag)
	var vbox := (_hud().get_node("MarginContainer") as Control).get_child(0) \
		as Control
	var rects: Array[Rect2] = []
	for child: Node in vbox.get_children():
		var ctrl := child as Control
		if ctrl != null and ctrl.visible:
			rects.append(ctrl.get_global_rect())
	var overlaps := 0
	for i: int in range(rects.size()):
		for j: int in range(i + 1, rects.size()):
			if rects[i].intersects(rects[j]):
				overlaps += 1
	if overlaps == 0 and rects.size() >= 8:
		_pass("%s[%s] 主信息列 %d 个可见分区两两不重叠（≥8）"
			% [tag, _res_tag, rects.size()])
	else:
		_fail("%s[%s] 布局重叠 %d 处（可见分区 %d）"
			% [tag, _res_tag, overlaps, rects.size()])


## A：四条状态条宽度 199~220（收窄生效且未丢失）。
func _check_bar_widths(tag: String) -> void:
	var hud := _hud()
	for bar_name: String in _bar_names:
		var bar := hud.get_node(bar_name) as ProgressBar
		if not bar.visible:
			print("[P2F4CGUI][SKIP] %s[%s] %s 当前隐藏（宽度断言仅在可见时执行）"
				% [tag, _res_tag, bar_name])
			continue
		var w := bar.get_global_rect().size.x
		if w <= 220.01 and w >= 190.0:
			_pass("%s[%s] %s 宽度 %.0f ≤220（不横穿）"
				% [tag, _res_tag, bar_name, w])
		else:
			_fail("%s[%s] %s 宽度 %.0f 超限（期望 190~220）"
				% [tag, _res_tag, bar_name, w])


## E5 等价：精英提示与生命条矩形不相交（真实显示 EliteAlert 后测量）。
func _check_e5_rects() -> void:
	var hud := _hud()
	hud.show_elite_alert(3)
	var alert := hud.get_node("%EliteAlertLabel") as Control
	var health := hud.get_node("%HealthBar") as Control
	if not alert.get_global_rect().intersects(health.get_global_rect()):
		_pass("E5[%s] 精英提示与生命条矩形不相交" % _res_tag)
	else:
		_fail("E5[%s] 精英提示与生命条相交：%s vs %s" % [_res_tag,
			alert.get_global_rect(), health.get_global_rect()])


## E10b 等价：DeployButton 与 UnitHpRowRanged 矩形不相交（双单位在场）。
func _check_e10b_rects() -> void:
	var hud := _hud()
	var btn := hud.get_node("%DeployButton") as Control
	var row := hud.get_node("%UnitHpRowRanged") as Control
	if btn != null and row != null and row.visible \
			and not btn.get_global_rect().intersects(row.get_global_rect()):
		_pass("E10b[%s] 部署按钮与远程 HP 行矩形不相交" % _res_tag)
	elif row != null and not row.visible:
		print("[P2F4CGUI][SKIP] E10b[%s] 远程 HP 行未显示" % _res_tag)
	else:
		_fail("E10b[%s] 部署按钮与远程 HP 行相交" % _res_tag)


## D：关键可见控件不越界（逻辑视口 640x360）、ControlsLabel 保持底部。
func _check_bounds() -> void:
	var hud := _hud()
	var limit := Vector2(640, 360)
	var out_of_bounds := 0
	var vbox := (hud.get_node("MarginContainer") as Control).get_child(0) \
		as Control
	for child: Node in vbox.get_children():
		var ctrl := child as Control
		if ctrl == null or not ctrl.visible:
			continue
		var r := ctrl.get_global_rect()
		if r.size.x > 0 and r.size.y > 0 \
				and (r.position.x < 0 or r.position.y < 0
					or r.end.x > limit.x + 0.5 or r.end.y > limit.y + 0.5):
			out_of_bounds += 1
	if out_of_bounds == 0:
		_pass("Bounds[%s] 可见控件均在逻辑视口内（无裁切）" % _res_tag)
	else:
		_fail("Bounds[%s] %d 个控件越界" % [_res_tag, out_of_bounds])
	var controls := hud.get_node(
		"MarginContainer/VBoxContainer/ControlsLabel") as Control
	var cr := controls.get_global_rect()
	if cr.end.y <= limit.y + 0.5 and cr.position.y >= 300.0:
		_pass("Bottom[%s] 操作提示保持底部（end.y=%.0f）" % [_res_tag, cr.end.y])
	else:
		_fail("Bottom[%s] 操作提示未沉底：rect=%s" % [_res_tag, cr])


func _pass(msg: String) -> void:
	_passes += 1
	print("[P2F4CGUI][PASS] ", msg)


func _fail(msg: String) -> void:
	_fails += 1
	printerr("[P2F4CGUI][FAIL] ", msg)


func _finish() -> void:
	print("[P2F4CGUI] RESULT pass=%d fail=%d" % [_passes, _fails])
	if _fails > 0:
		_stage = Stage.DONE
		quit(1)
		return
	print("[P2F4CGUI] P2-F4-C GUI 验证完成")
	_stage = Stage.DONE
	quit(0)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s_%s.png" % [SHOT_DIR, file_name, _res_tag])
	print("[P2F4CGUI] 截图 %s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2F4CGUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	printerr("[P2F4CGUI] RESULT pass=%d fail=%d" % [_passes, _fails])
	_stage = Stage.DONE
	quit(1)


func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)
