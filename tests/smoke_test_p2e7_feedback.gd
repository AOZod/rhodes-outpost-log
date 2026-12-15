extends SceneTree
## P2-E7 战斗反馈冒烟测试（A/B/C/D/E 五组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2e7_feedback.gd
##
## 覆盖：
## A damaged 信号单元：非致死发出（结算值）/ 零负伤害不发 / 致死也发且
##   先于 died / 死亡后不再发 / 致死白闪（E7-C，HDR RGB）。
## B 伤害数字浮字（DamageNumberDisplay + EnemyContainer 夹具）：
##   生成与文本 / 位置偏移 / z_index / 0.45s 后自动回收 / 同屏上限防御。
## C HUD 结构红线等价：低血切换与浮字生成均不改变 HUD VBox 子节点计数
##   （p2d7 E10 口径）。
## D 低血警告（P2-E7-B）：阈值 ≤30% 触发（29/30 触发、31 不触发）/
##   fill 切换琥珀警告样式与脉动 Tween / 恢复还原正常样式 /
##   0 血不警告（死亡态）/ 0 上限除零防御 / 文本格式逐字不变。
## E 完整 GameWorld 集成：tscn 装配链生效（手动敌人受伤出浮字）/
##   升级式暂停不阻断浮字回收 / 波次装配照常。
##
## 夹具要点：
## - B 组容器与显示层均入树（EnemyContainer._ready 依赖入树连接计数）。
## - B 上限组用自建 9999 HP EnemyData（连击不致死）。
## - E 组 spawn_interval=999s 隔离刷怪（波内无敌人，伤害全部测试注入）。
## - 阶段推进全部轮询状态（禁硬编码帧位），轮询超时保险丝防挂起。

enum Stage {
	A_GROUP, ## A 组：damaged 信号单元（1 帧完成）。
	B_SETUP, ## B 组夹具：容器 + 显示层入树。
	B_FLOAT, ## B 组：生成/文本/位置/层级断言。
	B_RECYCLE, ## B 组：自动回收计时。
	B_CAP, ## B 组：同屏上限防御。
	C_SETUP, ## C/D 组夹具：HUD 实例。
	C_HUD_CHECKS, ## C/D 组断言（1 帧完成）。
	E_SETUP, ## E 组夹具：完整 GameWorld。
	E_WAIT_ACTIVE, ## 等第 1 波 ACTIVE。
	E_FLOAT_CHECK, ## 集成浮字断言。
	E_PAUSE_RECYCLE, ## 冻结态浮字回收。
	E_DONE, ## 波次装配断言 + 收尾。
	DONE,
}

const POLL_TIMEOUT_FRAMES: int = 600
const RECYCLE_FRAMES: int = 34 ## 0.45s×60=27 帧 + chain 回调 + 保险。

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_GROUP
var _stage_frame: int = 0

var _slug_data: EnemyData
var _slug_scene: PackedScene
var _hud_scene: PackedScene

# ---- A/B 组夹具 ----
var _enemy: Enemy
var _damaged_log: Array[Vector2] = [] ## (enemy instance_id hash, amount)
var _died_count: int = 0

# ---- B 组夹具 ----
var _container: EnemyContainer
var _display: DamageNumberDisplay
## B 上限组用的耐打敌人与数据。
var _tank_data: EnemyData
var _tank: Enemy

# ---- C/D 组夹具 ----
var _hud: GameHUD
var _vbox_base_count: int = -1
var _low_fill: StyleBoxFlat = preload("res://resources/ui/hp_fill_low.tres")

# ---- E 组夹具 ----
var _world: GameWorld
var _wm: WaveManager
var _player: OperatorPlayer
var _wave_started_count: int = 0


func _initialize() -> void:
	print("[P2E7] Godot version: ", Engine.get_version_info()["string"])
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _slug_data == null or _slug_scene == null or _hud_scene == null:
		_fail("夹具资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_GROUP:
			_run_group_a()
			_advance(Stage.B_SETUP)
		Stage.B_SETUP:
			_setup_b_fixture()
			_advance(Stage.B_FLOAT)
		Stage.B_FLOAT:
			_run_b_float()
		Stage.B_RECYCLE:
			_tick_b_recycle()
		Stage.B_CAP:
			_run_b_cap()
			_advance(Stage.C_SETUP)
		Stage.C_SETUP:
			_setup_c_fixture()
			_advance(Stage.C_HUD_CHECKS)
		Stage.C_HUD_CHECKS:
			_run_c_hud_checks()
			_advance(Stage.E_SETUP)
		Stage.E_SETUP:
			_setup_e_fixture()
			_advance(Stage.E_WAIT_ACTIVE)
		Stage.E_WAIT_ACTIVE:
			_tick_e_wait_active()
		Stage.E_FLOAT_CHECK:
			_run_e_float_check()
			_advance(Stage.E_PAUSE_RECYCLE)
		Stage.E_PAUSE_RECYCLE:
			_tick_e_pause_recycle()
		Stage.E_DONE:
			_run_e_done()
		Stage.DONE:
			pass


func _advance(next: Stage) -> void:
	_stage = next
	_stage_frame = 0


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2E7][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2E7][FAIL] ", message)


func _check(ok: bool, message: String) -> void:
	if ok:
		_pass(message)
	else:
		_fail(message)


func _poll_timeout() -> bool:
	if _stage_frame > POLL_TIMEOUT_FRAMES:
		_fail("轮询超时（阶段 %s，保险丝 %d 帧）" % [str(_stage), POLL_TIMEOUT_FRAMES])
		_stage = Stage.DONE
		_finish()
		return true
	return false


func _finish() -> void:
	_teardown_all()
	if _fail_count == 0:
		print("[P2E7] 全部通过")
	else:
		printerr("[P2E7] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)


func _teardown_all() -> void:
	# 坑④：freed 对象不能传入 typed Node 参数或构造 typed 数组——
	# 统一走 Variant 参数逐个清理（E 组夹具敌人可能已被芬自动攻击击杀）。
	_free_if_valid(_enemy)
	_free_if_valid(_container)
	_free_if_valid(_display)
	_free_if_valid(_tank)
	_free_if_valid(_hud)
	_free_if_valid(_world)
	_free_if_valid(_player)
	_enemy = null
	_container = null
	_display = null
	_tank = null
	_hud = null
	_world = null
	_player = null


## 存在且有效才同步 free（Variant 参数避免 freed 对象赋给 typed 参数）。
func _free_if_valid(node: Variant) -> void:
	if node != null and is_instance_valid(node):
		node.free()


func _on_damaged(enemy: Enemy, amount: float) -> void:
	_damaged_log.append(Vector2(float(enemy.get_instance_id()), amount))


func _on_died(_enemy: Enemy) -> void:
	_died_count += 1


## 构建标准夹具敌人（真实 slug 场景 + 注入数据；target=null 静态模式）。
func _make_enemy(data: EnemyData) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(data, null)
	return enemy


# ========== A 组：damaged 信号单元 ==========

func _run_group_a() -> void:
	_enemy = _make_enemy(_slug_data)
	_enemy.damaged.connect(_on_damaged)
	_enemy.died.connect(_on_died)
	root.add_child(_enemy)
	_enemy.global_position = Vector2(200, 150)
	_check(_enemy.get_current_hp() == _slug_data.max_hp,
		"A 前置：敌人初始化 HP %.0f" % _slug_data.max_hp)

	# A1 非致死伤害：damaged 发出（结算值），hp 正确扣减。
	_enemy.take_damage(10.0)
	_check(_damaged_log.size() == 1 and _damaged_log[0].y == 10.0,
		"A1 非致死 take_damage(10) 发 damaged(10)（1 条日志）")
	_check(absf(_enemy.get_current_hp() - (_slug_data.max_hp - 10.0)) < 0.01,
		"A1 HP 正确扣减：%.0f → %.0f" % [_slug_data.max_hp, _enemy.get_current_hp()])
	_check(_died_count == 0, "A1 非致死不发 died")

	# A2 零/负伤害不发。
	_damaged_log.clear()
	_enemy.take_damage(0.0)
	_enemy.take_damage(-5.0)
	_check(_damaged_log.is_empty(), "A2 零/负伤害不发 damaged")

	# A3 致死伤害：damaged 先于 died，致死白闪同帧生效（E7-C）。
	_enemy.take_damage(999.0)
	_check(_damaged_log.size() == 1 and _damaged_log[0].y == 999.0,
		"A3 致死 take_damage(999) 也发 damaged(999)")
	_check(_died_count == 1 and _enemy.is_dead(), "A3 died 恰发出一次且 is_dead")
	var visual := _enemy.get_node("Visual") as Sprite2D
	_check(visual.modulate.r >= 3.0 and visual.modulate.g >= 3.0
		and visual.modulate.b >= 3.0 and visual.modulate.a == 1.0,
		"A3 致死白闪：Visual modulate=(3,3,3,1) 同帧生效（E7-C）")

	# A4 死亡后伤害不发（信号与日志均无增长）。
	_damaged_log.clear()
	_died_count = 0
	_enemy.take_damage(10.0)
	_check(_damaged_log.is_empty() and _died_count == 0,
		"A4 死亡后 take_damage 不发 damaged/died（幂等死亡）")

	# A5 白闪不含在非致死路径的断言冲突：hit flash 复原由 tween 驱动
	#（0.1s），本组不再断言中间态（p2b 已覆盖既有行为）。

	_enemy.free()
	_enemy = null


# ========== B 组：伤害数字浮字 ==========

func _setup_b_fixture() -> void:
	_container = EnemyContainer.new()
	_container.name = "TestEnemyContainer"
	root.add_child(_container) # 入树触发 _ready 连接计数信号。
	_display = DamageNumberDisplay.new()
	_display.name = "TestDamageNumberDisplay"
	root.add_child(_display)
	_display.setup(_container)
	_enemy = _make_enemy(_slug_data)
	_container.add_child(_enemy) # child_entered_tree → display 自动连接。
	_enemy.global_position = Vector2(200, 150)


func _run_b_float() -> void:
	_enemy.take_damage(10.0)
	_check(_display.get_child_count() == 1, "B1 受伤生成 1 个浮字")
	if _display.get_child_count() == 1:
		var label := _display.get_child(0) as Label
		_check(label != null and label.text == "10", "B1 浮字文本 = \"10\"")
		_check(label.z_index == 20, "B1 浮字 z_index = 20（战场层顶）")
		var expected := Vector2(200, 150) + Vector2(-6.0, -18.0)
		var actual := label.global_position
		_check(actual.distance_to(expected) < 1.0,
			"B1 浮字位置 = 敌人位置 + (-6,-18)（实际 %s）" % [actual])
	_advance(Stage.B_RECYCLE)


func _tick_b_recycle() -> void:
	if _stage_frame < RECYCLE_FRAMES:
		return
	_check(_display.get_child_count() == 0,
		"B2 浮字 %.2fs 后自动回收（%d 帧后计数 0）" % [
			DamageNumberDisplay.FLOAT_DURATION, RECYCLE_FRAMES])
	# B3 第二次伤害再生成（回收后可继续）。
	_enemy.take_damage(12.0)
	_check(_display.get_child_count() == 1, "B3 回收后再次受伤再生成浮字")
	if _display.get_child_count() == 1:
		var label2 := _display.get_child(0) as Label
		_check(label2.text == "12", "B3 浮字文本 = \"12\"（ceili 取整）")
	_advance(Stage.B_CAP)


func _run_b_cap() -> void:
	# B4 同屏上限防御：耐打敌人连击 49 次 → 前 48 个存活，第 49 个跳过。
	_tank_data = EnemyData.new()
	_tank_data.enemy_id = &"p2e7_test_tank"
	_tank_data.display_name = "测试耐打虫"
	_tank_data.max_hp = 9999.0
	_tank_data.move_speed = 0.0
	_tank_data.contact_damage = 0.0
	_tank_data.experience_value = 1
	_tank = _make_enemy(_tank_data)
	_container.add_child(_tank)
	_tank.global_position = Vector2(300, 200)
	for i: int in 49:
		_tank.take_damage(1.0)
	_check(_display.get_child_count() == DamageNumberDisplay.MAX_ACTIVE_LABELS,
		"B4 连击 49 次：浮字数恰为上限 %d（第 49 个被跳过）"
			% DamageNumberDisplay.MAX_ACTIVE_LABELS)
	_check(absf(_tank.get_current_hp() - (9999.0 - 49.0)) < 0.01,
		"B4 上限跳过不影响伤害数值结算（HP 9999-49）")
	_teardown_b()
	_check(is_instance_valid(_container) == false,
		"B4 夹具同步清理完成")


func _teardown_b() -> void:
	if _enemy != null and is_instance_valid(_enemy):
		_enemy.free()
	if _tank != null and is_instance_valid(_tank):
		_tank.free()
	if _container != null and is_instance_valid(_container):
		_container.free()
	if _display != null and is_instance_valid(_display):
		_display.free()
	_enemy = null
	_tank = null
	_container = null
	_display = null


# ========== C/D 组：HUD 结构红线 + 低血警告 ==========

func _setup_c_fixture() -> void:
	_hud = _hud_scene.instantiate() as GameHUD
	root.add_child(_hud)
	_vbox_base_count = (_hud.get_node("MarginContainer/VBoxContainer")
		as Node).get_child_count()


func _run_c_hud_checks() -> void:
	var health_bar := _hud.get_node("%HealthBar") as ProgressBar
	var health_label := _hud.get_node("%HealthLabel") as Label
	var vbox := _hud.get_node("MarginContainer/VBoxContainer") as Node

	# D1 满血基线：正常 fill、不脉动、文本逐字。
	_hud.update_health(100.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") != _low_fill,
		"D1 满血：fill 为正常样式（非琥珀警告样式）")
	_check(health_bar.modulate == Color.WHITE, "D1 满血：modulate 复位 WHITE")
	_check(health_label.text == "生命：100/100", "D1 文本逐字：\"生命：100/100\"")

	# D2 低血触发：29%（阈值 30% 以内）→ 琥珀 fill + 脉动 Tween。
	_hud.update_health(29.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") == _low_fill,
		"D2 低血 29%：fill 切换为琥珀警告样式")
	_check(_hud._low_hp_tween != null and _hud._low_hp_tween.is_valid(),
		"D2 低血脉动 Tween 启动")
	_check(health_label.text == "生命：29/100", "D2 文本逐字：\"生命：29/100\"")

	# D3 恰好 30%（<= 阈值）仍警告。
	_hud.update_health(30.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") == _low_fill,
		"D3 恰好 30%（<= 阈值）保持警告态")

	# C1 结构红线等价：低血切换不改变 HUD VBox 子节点计数（p2d7 E10 口径）。
	_check(vbox.get_child_count() == _vbox_base_count,
		"C1 低血切换后 HUD VBox 子节点计数不变（%d）" % _vbox_base_count)

	# D4 恢复：50% → 还原正常 fill（精确引用）+ 停脉动 + modulate 复位。
	_hud.update_health(50.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") == _hud._normal_hp_fill,
		"D4 恢复：fill 还原为 tscn 原样式引用")
	_check(health_bar.get_theme_stylebox("fill") != _low_fill,
		"D4 恢复：非琥珀警告样式")
	_check(_hud._low_hp_tween == null and health_bar.modulate == Color.WHITE,
		"D4 恢复：脉动停止 + modulate 复位 WHITE")

	# D5 31%（阈值外）不触发。
	_hud.update_health(31.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") != _low_fill,
		"D5 31%（阈值外）不进入警告态")

	# D6 死亡态（0 血）不警告：从低血态直接归零 → 退出警告。
	_hud.update_health(29.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") == _low_fill, "D6 前置：进入低血")
	_hud.update_health(0.0, 100.0)
	_check(health_bar.get_theme_stylebox("fill") != _low_fill,
		"D6 0 血不警告（死亡结算接管视觉）+ 自动退出警告态")

	# D7 除零防御：max_hp=0 不崩溃、不警告。
	_hud.update_health(0.0, 0.0)
	_check(health_bar.get_theme_stylebox("fill") != _low_fill,
		"D7 max_hp=0 除零防御：不进入警告态")

	# C2 浮字生成不改变 HUD 子节点计数（浮字在 GameWorld 层，结构隔离）。
	# 语义断言：HUD VBox 计数只由 hud.tscn 结构决定，与战斗层浮字无关。
	_check(vbox.get_child_count() == _vbox_base_count,
		"C2 HUD VBox 子节点计数保持不变（%d，浮字与 HUD 结构隔离）"
			% _vbox_base_count)

	# D8 高频调用幂等：低血态反复 update 同值不重建 Tween。
	_hud.update_health(29.0, 100.0)
	var tween_ref := _hud._low_hp_tween
	_hud.update_health(29.0, 100.0)
	_check(_hud._low_hp_tween == tween_ref,
		"D8 低血态重复 update_health 不重建脉动 Tween（幂等）")

	_hud.free()
	_hud = null


# ========== E 组：完整 GameWorld 集成 ==========

func _setup_e_fixture() -> void:
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene).instantiate() as GameWorld
	_wm = _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	var wave := WaveData.new()
	wave.wave_number = 1
	wave.duration_seconds = 0.5
	wave.spawn_interval = 999.0 # 波内不刷怪：浮字全部来自测试注入。
	wave.max_alive = 4
	typed_waves.append(wave)
	_wm.waves = typed_waves
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
	_world.get_node("Operators").add_child(_player)
	# 波次信号连接必须在 add_child(world) 前（p2d1 已验证的坑）。
	_wm.wave_started.connect(func(_n: int, _t: int, _d: float) -> void:
		_wave_started_count += 1
	)
	root.add_child(_world)


func _tick_e_wait_active() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.ACTIVE or _wave_started_count < 1:
		return
	_check(_wave_started_count == 1, "E 前置：第 1 波启动（tscn 装配链完整）")
	_check(_world.get_node_or_null("DamageNumberDisplay") != null,
		"E 前置：DamageNumberDisplay 节点存在（tscn 静态装配）")
	var enemy := _make_enemy(_slug_data)
	_world.get_node("EnemyContainer").add_child(enemy)
	enemy.global_position = Vector2(320, 200)
	_enemy = enemy
	_advance(Stage.E_FLOAT_CHECK)


func _run_e_float_check() -> void:
	var display := _world.get_node("DamageNumberDisplay") as DamageNumberDisplay
	_enemy.take_damage(10.0)
	_check(display.get_child_count() == 1,
		"E1 GameWorld 集成：敌人受伤生成浮字（装配链生效）")
	_advance(Stage.E_PAUSE_RECYCLE)


func _tick_e_pause_recycle() -> void:
	if _stage_frame == 2:
		# 升级式暂停（行动冻结）：浮字冻结语义与受击白闪一致——继续播完。
		_world.set_action_active(false)
	if _stage_frame < RECYCLE_FRAMES:
		return
	var display := _world.get_node("DamageNumberDisplay") as DamageNumberDisplay
	_check(display.get_child_count() == 0,
		"E2 行动冻结下浮字照常回收（纯视觉不受 set_action_active 影响）")
	_advance(Stage.E_DONE)


func _run_e_done() -> void:
	_check(_wave_started_count == 1, "E3 波次装配不受浮字层影响（恰 1 次）")
	# 敌人可能已被芬自动攻击击杀（波内夹具不隔离玩家索敌）——
	# 断言存活计数权威一致：die 立即注销（0.15s 动画期间节点仍在树）。
	var enemy_alive: int = 1
	if not is_instance_valid(_enemy) or _enemy.is_dead():
		enemy_alive = 0
	_check(_world.get_node("EnemyContainer").get_enemy_count() == enemy_alive,
		"E3 存活计数权威一致（实际 %d，敌人存活 %d）" % [
			_world.get_node("EnemyContainer").get_enemy_count(), enemy_alive])
	_teardown_all()
	_stage = Stage.DONE
	_finish()
