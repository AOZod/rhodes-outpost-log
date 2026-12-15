extends SceneTree
## P3-A GUI 实机验证探针：干员数据架构完善后芬的实机兼容性。
## 不进入 smoke 基线统计，单独报告 PASS/FAIL。
##
## 验证内容：
##   A1 芬占位贴图尺寸 12×16（visual_id 分发生效、外观不变）。
##   A2 运行时副本扇形角度 60°（来自 fang.tres sector_angle_degrees）。
##   A3 HUD 技能行技能名来自 SkillData（「冲锋号令·α型」）。
##   A4 实机攻击命中的扇形闪光张角 = ±30°（角度数据化后视觉一致）。
##   截图至 logs/p3a/（01 战斗命中瞬间）。
##
## 运行方式（GUI，bash 直跑）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_p3a_operator_data.gd

enum Stage {
	GAME_WAIT, ## 主场景就绪。
	ENEMY_WAIT, ## 等首波敌人出现 → 静态断言 A1~A3。
	HIT_WAIT, ## 等自动攻击命中（伤害浮字出现）→ 断言 A4 + 截图 01。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 900
const SHOT_DIR := "res://logs/p3a"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT
var _passes: int = 0
var _fails: int = 0
var _res_tag: String = ""


func _initialize() -> void:
	print("[P3AGUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var win := DisplayServer.window_get_size()
	_res_tag = "%dx%d" % [win.x, win.y]
	print("[P3AGUI] 窗口客户区：", win)
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P3AGUI][FAIL] 主场景加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/p3a")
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
				_check_static()
				_next(Stage.ENEMY_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT * 2:
				_fail_exit("主场景未加载")
		Stage.ENEMY_WAIT:
			if _enemies().size() >= 1:
				print("[P3AGUI] 敌人已出现：%d 只" % _enemies().size())
				_next(Stage.HIT_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("首波敌人未出现")
		Stage.HIT_WAIT:
			var display := _display()
			if display != null and display.get_child_count() >= 1:
				_check_flash_angle()
				_shot("01_battle_hit")
				_finish()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("自动攻击未命中（浮字未出现）")


## A1~A3：数据架构改造后的静态实机状态。
func _check_static() -> void:
	var player := _player()
	var sprite := player.get_node("Sprite") as Sprite2D
	var size := sprite.texture.get_size()
	_check(size == Vector2(12, 16),
		"A1 芬贴图尺寸 12×16（实际 %s）" % [size])
	var stats := player.get_runtime_stats()
	_check(absf(stats.sector_angle - PI / 3.0) < 0.0001,
		"A2 运行时扇形角度 = 60°（实际 %.1f°）" % rad_to_deg(stats.sector_angle))
	_check(stats.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST,
		"A2 运行时攻击模式 = sector_thrust")
	_check(player.get_auto_attack().is_mode_supported(),
		"A2 攻击组件判定模式受支持")
	var text := (_hud().get_skill_text())
	_check(text.contains("冲锋号令·α型"), "A3 HUD 技能行含技能名（%s）" % text)


## A4：命中瞬间的扇形闪光张角（AutoAttack/Aim 下的 Polygon2D）。
func _check_flash_angle() -> void:
	var aim := _player().get_node("AutoAttack/Aim") as Node2D
	var flash: Polygon2D = null
	for child: Node in aim.get_children():
		if child is Polygon2D:
			flash = child as Polygon2D
			break
	if flash == null:
		# 闪光存活 0.12s（7 帧），浮字出现的下一帧仍应存在；重试一帧。
		for child: Node in aim.get_children():
			if child is Polygon2D:
				flash = child as Polygon2D
		if flash == null:
			_check(false, "A4 扇形闪光未找到（命中瞬间）")
			return
	var points := flash.polygon
	if points.size() < 8:
		_check(false, "A4 扇形闪光顶点数异常：%d" % points.size())
		return
	var start_angle := rad_to_deg(points[1].angle())
	var end_angle := rad_to_deg(points[points.size() - 1].angle())
	_check(absf(start_angle + 30.0) < 0.5 and absf(end_angle - 30.0) < 0.5,
		"A4 扇形闪光张角 = -30° ~ +30°（实际 %.1f° ~ %.1f°）"
			% [start_angle, end_angle])
	var radius := points[1].length()
	_check(absf(radius - 44.0) < 0.5, "A4 闪光半径 = 攻击范围 44（实际 %.1f）" % radius)


## 升级面板自动关闭（拾取升级会冻结行动）+ 保活（探针只观察命中瞬间）。
func _drive_helpers() -> void:
	var player := _player()
	if player != null and not player.is_dead() and _frame % 10 == 0:
		player.get_runtime_stats().current_hp = player.get_max_hp()
	var hud := _hud()
	if hud != null and _frame % 10 == 0:
		var panel := hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)


func _pass(msg: String) -> void:
	_passes += 1
	print("[P3AGUI][PASS] ", msg)


func _fail(msg: String) -> void:
	_fails += 1
	printerr("[P3AGUI][FAIL] ", msg)


func _check(ok: bool, msg: String) -> void:
	if ok:
		_pass(msg)
	else:
		_fail(msg)


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


func _finish() -> void:
	print("[P3AGUI] RESULT pass=%d fail=%d" % [_passes, _fails])
	_stage = Stage.DONE
	quit(0 if _fails == 0 else 1)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s_%s.png" % [SHOT_DIR, file_name, _res_tag])
	print("[P3AGUI] 截图 %s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P3AGUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	printerr("[P3AGUI] RESULT pass=%d fail=%d" % [_passes, _fails])
	_stage = Stage.DONE
	quit(1)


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


func _display() -> DamageNumberDisplay:
	var world := _world()
	if world == null:
		return null
	return world.get_node_or_null("DamageNumberDisplay") as DamageNumberDisplay


func _enemies() -> Array[Node]:
	var world := _world()
	if world == null:
		return []
	return world.get_tree().get_nodes_in_group("enemies")
