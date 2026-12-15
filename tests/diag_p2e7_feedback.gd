extends SceneTree
## P2-E7 GUI 实机验证探针：战斗反馈（伤害数字 / 低血警告 / 击杀白闪）。
## 不进入 smoke 基线统计，单独报告 PASS/FAIL。
##
## 验证内容：
##   A1 芬自动攻击敌人后战场浮字生成（GameWorld 装配链生效）。
##   A2 浮字文本为伤害数值（数字文本）。
##   A3 玩家低血（≤30%）→ HealthBar fill 切换琥珀警告样式 + 脉动激活。
##   A4 治疗/回复后还原正常样式（脉动停止、modulate 复位）。
##   A5 致死一击白闪（HDR RGB 同帧生效）+ 大伤害浮字生成。
##   截图至 logs/p2e7/（01 浮字 / 02 低血 / 03 击杀 / 04 回复）。
##
## 运行方式（GUI，bash 直跑；PowerShell 会撞 HTTP_PROXY）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_p2e7_feedback.gd
##
## 注意：本探针不启用 HP keepalive（低血警告态必须保持）；
## 升级面板弹出时自动按候选 0 关闭（防行动冻结阻断浮字生成）。

enum Stage {
	GAME_WAIT, ## 主场景 + HUD + 玩家就绪 → 等首波。
	ENEMY_WAIT, ## 等 enemies 组出现敌人。
	FLOAT_WAIT, ## 等 DamageNumberDisplay 出现浮字（芬自动攻击）→ 断言 A1/A2 + 截图 01。
	HP_WAIT, ## 注入 3 次伤害 → HP ≤30% → 低血警告。
	HP_SHOT, ## 断言 A3 + 截图 02。
	KILL_WAIT, ## 致死一击 → 断言 A5。
	KILL_SHOT, ## 截图 03。
	HEAL_WAIT, ## 注入回复。
	HEAL_SHOT, ## 断言 A4 + 截图 04 → 结束。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const SWITCH_TIMEOUT: int = 900
const SHOT_DIR := "res://logs/p2e7"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.GAME_WAIT
var _passes: int = 0
var _fails: int = 0
var _res_tag: String = ""
var _damage_injections: int = 0


func _initialize() -> void:
	print("[P2E7GUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var win := DisplayServer.window_get_size()
	_res_tag = "%dx%d" % [win.x, win.y]
	print("[P2E7GUI] 窗口客户区：", win)
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		printerr("[P2E7GUI][FAIL] 主场景加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/p2e7")
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	_drive_helpers()
	match _stage:
		Stage.GAME_WAIT:
			if _hud() != null and _world() != null and _stage_frame >= 240:
				_next(Stage.ENEMY_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT * 2:
				_fail_exit("主场景未加载")
		Stage.ENEMY_WAIT:
			var wave_label := _hud().get_node("%WaveLabel") as Control
			if wave_label != null and wave_label.visible \
					and _enemies().size() >= 1:
				print("[P2E7GUI] 敌人已出现：%d 只" % _enemies().size())
				_next(Stage.FLOAT_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("首波敌人未出现")
		Stage.FLOAT_WAIT:
			var display := _display()
			if display != null and display.get_child_count() >= 1:
				_check_float_labels(display)
				_shot("01_damage_numbers")
				_next(Stage.HP_WAIT)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail_exit("浮字未生成（自动攻击未命中？）")
		Stage.HP_WAIT:
			if _player() == null:
				_fail_exit("玩家丢失（伤害段）")
				return
			# 每 3 帧注入一次伤害（先关无敌窗），3 次 raw35 → final 29.17×3。
			if _damage_injections < 3 and _stage_frame % 3 == 0:
				var player := _player()
				player.set("_invincible_time_left", 0.0)
				player.take_damage(35.0)
				_damage_injections += 1
			elif _damage_injections >= 3:
				var hp := _player().get_current_hp()
				print("[P2E7GUI] 3 次注入后 HP=%.1f（%.1f%%）" % [hp,
					hp / _player().get_max_hp() * 100.0])
				_next(Stage.HP_SHOT)
		Stage.HP_SHOT:
			if _stage_frame >= 10:
				_check_low_hp_state(true)
				_shot("02_low_hp")
				_next(Stage.KILL_WAIT)
		Stage.KILL_WAIT:
			if _enemies().is_empty():
				if _stage_frame > SWITCH_TIMEOUT:
					_fail_exit("无敌人可击杀")
				return
			var enemy := _enemies()[0] as Enemy
			var display := _display()
			if display != null:
				var before: int = display.get_child_count()
				enemy.take_damage(999.0)
				var visual := enemy.get_node("Visual") as Sprite2D
				_check(visual.modulate.r >= 3.0 and visual.modulate.a == 1.0,
					"A5 致死白闪：modulate=(3,3,3,1) 同帧生效")
				var found_big := false
				for child: Node in display.get_children():
					var label := child as Label
					if label != null and label.text == "999":
						found_big = true
				_check(found_big, "A5 大伤害浮字 \"999\" 同帧生成（前计数 %d）"
					% before)
				_next(Stage.KILL_SHOT)
		Stage.KILL_SHOT:
			if _stage_frame >= 3:
				_shot("03_kill_flash")
				_next(Stage.HEAL_WAIT)
		Stage.HEAL_WAIT:
			if _player() == null:
				_fail_exit("玩家丢失（回复段）")
				return
			if _stage_frame >= 5:
				_player().heal(50.0)
				_next(Stage.HEAL_SHOT)
		Stage.HEAL_SHOT:
			if _stage_frame >= 10:
				_check_low_hp_state(false)
				_shot("04_healed")
				_finish()
		Stage.DONE:
			pass


## 升级面板自动关闭（拾取升级会冻结行动、阻断浮字生成）。
## 不启用 HP keepalive——低血警告态必须保持。
func _drive_helpers() -> void:
	var hud := _hud()
	if hud != null and _frame % 10 == 0:
		var panel := hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)


func _check_float_labels(display: DamageNumberDisplay) -> void:
	_check(display.get_child_count() >= 1,
		"A1 自动攻击后战场浮字生成（%d 个）" % display.get_child_count())
	var all_numeric := true
	for child: Node in display.get_children():
		var label := child as Label
		if label == null or label.text.is_empty() \
				or not label.text.is_valid_int():
			all_numeric = false
	if display.get_child_count() > 0:
		_check(all_numeric, "A2 浮字文本全部为伤害数字（%d 个）"
			% display.get_child_count())


## 低血警告状态断言（expect_low=true 断言进入警告态，false 断言还原）。
func _check_low_hp_state(expect_low: bool) -> void:
	var hud := _hud()
	var health := hud.get_node("%HealthBar") as ProgressBar
	var low_fill := preload("res://resources/ui/hp_fill_low.tres") as StyleBoxFlat
	var current := health.get_theme_stylebox("fill") as StyleBoxFlat
	if expect_low:
		_check(current == low_fill,
			"A3 低血态：HealthBar fill 切换为琥珀警告样式")
		_check(hud._low_hp_tween != null and hud._low_hp_tween.is_valid(),
			"A3 低血脉动 Tween 激活")
	else:
		_check(current != low_fill,
			"A4 回复后：fill 还原正常样式（非琥珀警告）")
		_check(hud._low_hp_tween == null and health.modulate == Color.WHITE,
			"A4 回复后：脉动停止 + modulate 复位")


func _pass(msg: String) -> void:
	_passes += 1
	print("[P2E7GUI][PASS] ", msg)


func _fail(msg: String) -> void:
	_fails += 1
	printerr("[P2E7GUI][FAIL] ", msg)


func _check(ok: bool, msg: String) -> void:
	if ok:
		_pass(msg)
	else:
		_fail(msg)


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


func _finish() -> void:
	print("[P2E7GUI] RESULT pass=%d fail=%d" % [_passes, _fails])
	if _fails > 0:
		_stage = Stage.DONE
		quit(1)
		return
	print("[P2E7GUI] P2-E7 GUI 验证完成")
	_stage = Stage.DONE
	quit(0)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s_%s.png" % [SHOT_DIR, file_name, _res_tag])
	print("[P2E7GUI] 截图 %s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _fail_exit(msg: String) -> void:
	printerr("[P2E7GUI][FAIL] %s（stage=%s f=%d）" % [msg, str(_stage), _frame])
	printerr("[P2E7GUI] RESULT pass=%d fail=%d" % [_passes, _fails])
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
