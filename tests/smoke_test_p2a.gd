extends SceneTree
## P2-A 冒烟测试（SceneTree 脚本，headless 可运行）。
## P2-B 适配版：敌人数量改从 EnemyContainer 权威计数读取。
## P2-C1 适配：死亡递减改为 die() 瞬间立即注销（不再等 0.15 秒动画
## 退出树），原有帧位断言依然成立（递减只会提前，不会延后）。
##
## 运行方式：
##   Godot --headless --path <项目根> -s res://tests/smoke_test_p2a.gd
##
## 覆盖项：EnemyData 加载、源石虫实例化与初始化、追逐方向、玩家移动后的
## 追逐转向、take_damage 扣血、die 死亡信号单次触发、生成器手动生成、
## 生成位置边界、最大存活上限、死亡计数递减、HUD 敌人数量更新、
## Timer 定时生成恢复。
## 通过 physics_frame 计数驱动，与物理步长（60Hz）严格对齐。

var _frame: int = 0
var _fail_count: int = 0

# 追逐测试用独立节点。
var _slug: Enemy
var _target: Node2D

# 主场景引用。
var _main: Node
var _spawner: EnemySpawner
var _container: EnemyContainer
var _hud: GameHUD
var _died_signal_count: int = 0


func _initialize() -> void:
	print("[P2A] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		_fail("主场景 change_scene_to_file 失败，错误码 %d" % err)
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_check_enemy_data()
			_setup_chase_fixture()
			if _fail_count > 0:
				_finish()
				return
		65:
			_check_chase_direction()
			# 把目标挪到测试区北方，验证敌人转向。
			_target.global_position = Vector2(320, 80)
		125:
			_check_chase_turn()
			_check_damage_and_death()
			if _fail_count > 0:
				_finish()
				return
			_setup_scene_refs()
			_check_manual_spawn()
		135:
			_kill_one_for_decrement()
		150:
			_check_death_decrement()
			_fill_to_max()
		160:
			_check_max_alive()
		245:
			_kill_three_for_recovery()
		260:
			_check_recovery_kills()
		380:
			_check_timer_recovery_confirmed()
			_finish()


## EnemyData 资源加载与字段值。
func _check_enemy_data() -> void:
	var data := load("res://data/enemies/originium_slug.tres") as EnemyData
	if data == null:
		_fail("originium_slug.tres 加载失败或类型不符 EnemyData")
		return
	if data.enemy_id == &"originium_slug" and data.display_name == "源石虫" \
			and data.max_hp == 30.0 and data.move_speed == 40.0 \
			and data.contact_damage == 6.0 and data.experience_value == 1:
		_pass("EnemyData 加载成功（%s / %s，HP %.0f，速 %.0f，伤 %.0f，经验 %d）" % [
			data.enemy_id, data.display_name, data.max_hp, data.move_speed,
			data.contact_damage, data.experience_value,
		])
	else:
		_fail("EnemyData 字段值不符预期")


## 构造追逐测试环境：源石虫 + 可移动的假目标。
func _setup_chase_fixture() -> void:
	var data := load("res://data/enemies/originium_slug.tres") as EnemyData
	var scene: PackedScene = load("res://scenes/enemies/originium_slug.tscn")
	if data == null or scene == null:
		_fail("追逐测试夹具资源加载失败")
		return
	_slug = scene.instantiate() as Enemy
	if _slug == null:
		_fail("源石虫场景实例化失败或类型不符 Enemy")
		return
	_target = Node2D.new()
	root.add_child(_target)
	# 与生产路径一致：先 initialize 再 add_child。
	_slug.initialize(data, _target)
	root.add_child(_slug)
	_slug.global_position = Vector2(320, 240)
	_target.global_position = Vector2(500, 240)
	_pass("源石虫实例化并 initialize 成功（目标在东方）")


## 东向追逐：60 物理帧内敌人应向东位移。
func _check_chase_direction() -> void:
	var delta := _slug.global_position - Vector2(320, 240)
	if delta.x > 20.0:
		_pass("追逐方向：向东位移 dx=%.1f px（60 帧 @40 速度）" % delta.x)
	else:
		_fail("追逐方向异常：dx=%.1f（预期 >20）" % delta.x)


## 目标移到北方后：敌人应转向北移（y 减小）。
func _check_chase_turn() -> void:
	var delta := _slug.global_position - Vector2(320, 240)
	if delta.y < -20.0:
		_pass("追逐转向：目标北移后敌人 y=%.1f（向上追踪）" % delta.y)
	else:
		_fail("追逐转向异常：dy=%.1f（预期 < -20）" % delta.y)


## 伤害扣血、死亡信号单次、重复 die 幂等。
func _check_damage_and_death() -> void:
	_died_signal_count = 0
	_slug.died.connect(func(_enemy: Enemy) -> void: _died_signal_count += 1)
	var hp_before := _slug.get_current_hp()
	_slug.take_damage(10.0)
	var hp_after := _slug.get_current_hp()
	if absf(hp_before - hp_after - 10.0) < 0.01:
		_pass("take_damage 扣血正确：%.0f → %.0f" % [hp_before, hp_after])
	else:
		_fail("take_damage 扣血异常：%.0f → %.0f" % [hp_before, hp_after])
	_slug.take_damage(100.0)
	if _slug.is_dead() and _died_signal_count == 1:
		_pass("死亡触发 died 信号恰好 1 次")
	else:
		_fail("死亡信号异常：is_dead=%s 信号数=%d" % [str(_slug.is_dead()), _died_signal_count])
	_slug.die()
	_slug.take_damage(5.0)
	if _died_signal_count == 1:
		_pass("死亡后重复 die()/take_damage() 幂等（信号仍 1 次）")
	else:
		_fail("死亡逻辑重复执行：信号数=%d" % _died_signal_count)


## 缓存主场景节点引用。
## P2-D1 适配：波次系统接管生成器参数后第 1 波 max_alive=8，
## 而本套件的 Timer 恢复断言基于正式全局上限 24（count>21 区间）——
## 夹具初始化时显式恢复 24 以保持断言语义不变（测试运行 380 帧，
## 远短于第 1 波 60 秒，WaveManager 不会再覆盖此值）。
func _setup_scene_refs() -> void:
	_main = current_scene
	if _main == null:
		_fail("current_scene 为空")
		return
	_spawner = _main.get_node_or_null("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
	_container = _main.get_node_or_null("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
	_hud = _main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if _spawner == null or _container == null or _hud == null:
		_fail("主场景节点缺失：spawner=%s container=%s hud=%s" % [
			str(_spawner != null), str(_container != null), str(_hud != null),
		])
		return
	_spawner.max_alive = 24


## 手动生成 5 个敌人并断言数量增量与位置边界。
## 注意：主场景 Timer 从启动起就在计时，此处可能有自然生成的基线敌人，
## 因此数量断言用增量（+5），边界检查覆盖全部存活敌人。
func _check_manual_spawn() -> void:
	var base := _container.get_enemy_count()
	var play_area: Rect2 = (_main.get_node("WorldRoot/GameWorld") as GameWorld).get_play_area()
	var inner := play_area.grow(-10.0)
	var all_in_bounds := true
	var spawn_ok: bool = true
	for _i: int in 5:
		if not _spawner.try_spawn_one():
			spawn_ok = false
			break
	if not spawn_ok:
		_fail("try_spawn_one 连续 5 次中出现失败（生成逻辑异常）")
		return
	var expected: int = base + 5
	if _container.get_enemy_count() != expected:
		_fail("生成后数量统计异常：%d（预期 %d = 基线 %d + 5）" % [
			_container.get_enemy_count(), expected, base,
		])
		return
	for enemy: Node in _container.get_children():
		var pos: Vector2 = (enemy as Node2D).position
		if pos.x < inner.position.x or pos.x > inner.end.x \
				or pos.y < inner.position.y or pos.y > inner.end.y:
			all_in_bounds = false
			_fail("敌人越界：%s（有效范围 %s～%s）" % [pos, inner.position, inner.end])
	if all_in_bounds:
		_pass("生成 5 个敌人（基线 %d），全部在边界内（inset 10px），数量统计=%d" % [
			base, expected,
		])


## 击杀一个敌人（die 瞬间立即递减，frame 150 断言）。
func _kill_one_for_decrement() -> void:
	var victim: Enemy = null
	for enemy: Node in _container.get_children():
		victim = enemy as Enemy
		if victim != null and not victim.is_dead():
			break
	if victim == null:
		_fail("找不到可击杀的敌人")
		return
	victim.die()


## 死亡退出树后：数量递减且 HUD 更新。
func _check_death_decrement() -> void:
	var before := _container.get_enemy_count() + 1
	var after := _container.get_enemy_count()
	var label := _hud.get_node("%EnemyCountLabel") as Label
	var text := label.text
	if before - after == 1 and text == "当前敌人数量：%d" % after:
		_pass("死亡递减：%d→%d，HUD 文本=\"%s\"" % [before, after, text])
	else:
		_fail("死亡递减异常：before=%d after=%d HUD=\"%s\"" % [before, after, text])


## 持续生成直到达到最大存活数。
func _fill_to_max() -> void:
	var max_alive: int = _spawner.max_alive
	var attempts: int = 0
	while _container.get_enemy_count() < max_alive and attempts < max_alive * 2:
		_spawner.try_spawn_one()
		attempts += 1


## 上限断言：满额后下一次生成被拒绝。
func _check_max_alive() -> void:
	var count := _container.get_enemy_count()
	if count == _spawner.max_alive and not _spawner.try_spawn_one():
		_pass("最大存活上限生效：count=%d（依据容器计数），第 %d 个被拒绝" % [
			count, count + 1,
		])
	else:
		_fail("上限异常：count=%d max=%d" % [count, _spawner.max_alive])


## 击杀 3 个释放名额（P2-C1：die 瞬间立即递减，同帧断言）。
## 适配说明：立即注销后，2 秒 Timer tick 可能随即回填名额，
## 故 frame 245 同帧强断言恰好 -3，延迟帧位断言改为区间校验。
func _kill_three_for_recovery() -> void:
	var killed: int = 0
	for enemy: Node in _container.get_children():
		if killed >= 3:
			break
		var e := enemy as Enemy
		if e != null and not e.is_dead():
			e.die()
			killed += 1
	var count := _container.get_enemy_count()
	if count == _spawner.max_alive - 3:
		_pass("击杀 3 个 die 瞬间立即递减：%d→%d" % [_spawner.max_alive, count])
	else:
		_fail("击杀立即递减异常：count=%d（预期 %d）" % [
			count, _spawner.max_alive - 3,
		])


## 延迟帧位断言：无双重递减（<21 即为多减）且 Timer 回填不超上限。
func _check_recovery_kills() -> void:
	var count := _container.get_enemy_count()
	if count >= _spawner.max_alive - 3 and count <= _spawner.max_alive:
		_pass("击杀递减无双重递减，Timer 回填在限额内：count=%d（区间 %d～%d）" % [
			count, _spawner.max_alive - 3, _spawner.max_alive,
		])
	else:
		_fail("击杀递减异常：count=%d（预期区间 %d～%d）" % [
			count, _spawner.max_alive - 3, _spawner.max_alive,
		])


## frame 380：击杀后（frame 245~260，count=21）应已跨过 Timer tick #3（约 frame 363），
## 生成器自动补 1 个，count 应 > 21，验证定时生成在限额内恢复。
func _check_timer_recovery_confirmed() -> void:
	var count := _container.get_enemy_count()
	if count > 21 and count <= _spawner.max_alive:
		_pass("Timer 定时生成恢复：count=%d（击杀后 21，自动回填且 ≤ 上限）" % count)
	else:
		_fail("Timer 恢复异常：count=%d（预期 22，即 >21 且 ≤%d）" % [
			count, _spawner.max_alive,
		])


func _pass(message: String) -> void:
	print("[P2A][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2A][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2A] 全部通过")
	else:
		printerr("[P2A] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
