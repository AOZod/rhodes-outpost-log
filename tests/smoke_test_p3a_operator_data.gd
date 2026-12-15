extends SceneTree
## P3-A 干员数据架构完善冒烟测试（A~G 七组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p3a_operator_data.gd
##
## 覆盖：
## A 数据结构：默认值 / 芬资源逐项兼容 / is_valid 正负例 / 无技能干员合法。
## B 运行时副本：从干员数据拷贝攻击模式、扇形角度与拾取半径 /
##   自定义数据生效 / 角度钳制 / stat_changed 通知新属性 / 拾取区同步。
## C 攻击行为：默认 60° 等价（前方命中、90° 侧向不命中）/
##   自定义 180° 扇形生效 / 未知攻击模式禁用自动攻击。
## D 技能归属：干员数据优先 / 关卡配置回退 / 双空不启动 / 优先级。
## E HUD 技能名：不再硬编码 / 注入后逐字 / 空注入。
## F 视觉分发：芬贴图尺寸 / 未知标识回退 / 空值默认。
## G 完整装配链（main.tscn）：技能名与运行时数据经装配链生效。
##
## 兼容红线（本套件的核心目的）：芬的全部数值、60° 扇形、技能行为与
## HUD 文本逐项不变；全部旧套件零修改全保持。
##
## 夹具纪律：绝不修改 fang.tres 原资源——负例与自定义数据一律 duplicate()。

enum Stage {
	A_DATA, ## A 组：数据结构（1 帧完成）。
	B_STATS, ## B 组：运行时副本（1 帧完成）。
	C_SETUP_60, ## C1 夹具：默认 60°。
	C_CHECK_60, ## C1 断言。
	C_SETUP_180, ## C2 夹具：自定义 180°。
	C_CHECK_180, ## C2 断言。
	C_SETUP_UNKNOWN, ## C3 夹具：未知模式。
	C_CHECK_UNKNOWN, ## C3 断言（30 帧无攻击）。
	D_PLAYER_SKILL, ## D1：干员数据技能。
	D_FALLBACK, ## D2：关卡回退。
	D_BOTH_EMPTY, ## D3：双空不启动。
	D_PRIORITY, ## D4：干员优先于关卡。
	E_HUD, ## E 组：HUD 技能名（1 帧完成）。
	F_VISUAL, ## F 组：视觉分发（1 帧完成）。
	G_MAIN_WAIT, ## G 组：等主场景装配。
	G_MAIN_CHECK, ## G 组：断言并结束。
	DONE,
}

const POLL_TIMEOUT_FRAMES: int = 300
const MAIN_SCENE := "res://scenes/main/main.tscn"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.A_DATA
var _fail_count: int = 0

var _fang: OperatorData
var _fang_skill: SkillData
var _player_scene: PackedScene
var _slug_scene: PackedScene
var _slug_data: EnemyData

## 攻击夹具。
var _player: OperatorPlayer
var _enemies: Array[Enemy] = []

## 世界夹具（D 组）。
var _world: GameWorld

var _main_loaded: bool = false


func _initialize() -> void:
	print("[P3A] Godot version: ", Engine.get_version_info()["string"])
	_fang = load("res://data/operators/fang.tres") as OperatorData
	_fang_skill = load("res://resources/skills/fang_skill_1.tres") as SkillData
	_player_scene = load("res://scenes/actors/operator_player.tscn") as PackedScene
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _fang == null or _fang_skill == null or _player_scene == null \
			or _slug_scene == null or _slug_data == null:
		_fail("夹具资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_DATA:
			_run_group_a()
			_advance(Stage.B_STATS)
		Stage.B_STATS:
			_run_group_b()
			_advance(Stage.C_SETUP_60)
		Stage.C_SETUP_60:
			_build_attack_fixture(_fang, [Vector2(30, 0), Vector2(0, 40)])
			_advance(Stage.C_CHECK_60)
		Stage.C_CHECK_60:
			if _stage_frame >= 14:
				_expect_hp(_enemies[0], 10.0, "C1 默认 60°：正前敌(30px)命中 30→10")
				_expect_hp(_enemies[1], 30.0, "C1 默认 60°：侧向 90° 敌(40px)不受伤")
				_teardown_attack()
				_advance(Stage.C_SETUP_180)
		Stage.C_SETUP_180:
			_build_attack_fixture(_make_custom(180.0, 12.0),
				[Vector2(30, 0), Vector2(0, 40), Vector2(-30, 0)])
			_advance(Stage.C_CHECK_180)
		Stage.C_CHECK_180:
			if _stage_frame >= 14:
				_expect_hp(_enemies[0], 10.0, "C2 自定义 180°：正前敌命中 30→10")
				_expect_hp(_enemies[1], 10.0,
					"C2 自定义 180°：侧向 90° 敌命中 30→10（数据生效）")
				_expect_hp(_enemies[2], 30.0, "C2 自定义 180°：身后 180° 敌不受伤")
				_teardown_attack()
				_advance(Stage.C_SETUP_UNKNOWN)
		Stage.C_SETUP_UNKNOWN:
			_build_attack_fixture(_make_unknown_mode(), [Vector2(30, 0)])
			_advance(Stage.C_CHECK_UNKNOWN)
		Stage.C_CHECK_UNKNOWN:
			if _stage_frame >= 30:
				_check(_player.get_auto_attack().is_mode_supported() == false,
					"C3 未知攻击模式：组件判定不支持")
				_expect_hp(_enemies[0], 30.0,
					"C3 未知攻击模式：30 帧内正前敌不受伤（攻击禁用）")
				_teardown_attack()
				_advance(Stage.D_PLAYER_SKILL)
		Stage.D_PLAYER_SKILL:
			_build_world(_fang, null)
			var controller := _world.get_skill_controller()
			_check(controller != null, "D1 干员数据技能：技能控制器已装配")
			_check(controller != null and controller.get_skill_data() == _fang.skill_data,
				"D1 控制器数据 == fang.tres 的 skill_data（同一资源实例）")
			_check(controller != null and controller.get_max_sp() == 30.0,
				"D1 技力上限 30（技能数值不变）")
			_advance(Stage.D_FALLBACK)
		Stage.D_FALLBACK:
			_build_world(_make_no_skill(), _fang_skill)
			var controller2 := _world.get_skill_controller()
			_check(controller2 != null,
				"D2 关卡回退：无技能干员 + 关卡配置 → 控制器装配")
			_check(controller2 != null and controller2.get_skill_data() == _fang_skill,
				"D2 回退源 == 关卡配置 skill_data")
			_advance(Stage.D_BOTH_EMPTY)
		Stage.D_BOTH_EMPTY:
			_build_world(_make_no_skill(), null)
			_check(_world.get_skill_controller() == null,
				"D3 双空：无技能干员 + 无关卡配置 → 不装配技能控制器")
			_check(_world.get_dp_manager() == null, "D3 双空：不创建 DP 管理器")
			_teardown_world()
			_advance(Stage.D_PRIORITY)
		Stage.D_PRIORITY:
			_build_world(_fang, _make_other_skill())
			var controller3 := _world.get_skill_controller()
			_check(controller3 != null and controller3.get_skill_data() == _fang.skill_data,
				"D4 优先级：干员数据技能优先于关卡配置")
			_teardown_world()
			_advance(Stage.E_HUD)
		Stage.E_HUD:
			_run_group_e()
			_advance(Stage.F_VISUAL)
		Stage.F_VISUAL:
			_run_group_f()
			_advance(Stage.G_MAIN_WAIT)
		Stage.G_MAIN_WAIT:
			if not _main_loaded:
				_main_loaded = true
				change_scene_to_file(MAIN_SCENE)
			if current_scene != null and current_scene.name == "Main" \
					and _stage_frame >= 12:
				_advance(Stage.G_MAIN_CHECK)
			elif _stage_frame > POLL_TIMEOUT_FRAMES:
				_fail("主场景未加载")
				_stage = Stage.DONE
				_finish()
		Stage.G_MAIN_CHECK:
			_run_group_g()
		Stage.DONE:
			pass


func _advance(next: Stage) -> void:
	_stage = next
	_stage_frame = 0


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P3A][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P3A][FAIL] ", message)


func _check(ok: bool, message: String) -> void:
	if ok:
		_pass(message)
	else:
		_fail(message)


func _finish() -> void:
	_teardown_attack()
	_teardown_world()
	if _fail_count == 0:
		print("[P3A] 全部通过")
	else:
		printerr("[P3A] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)


func _expect_hp(enemy: Enemy, expected: float, label: String) -> void:
	if enemy == null or not is_instance_valid(enemy):
		_fail(label + "：敌人引用失效")
		return
	if absf(enemy.get_current_hp() - expected) < 0.01:
		_pass(label)
	else:
		_fail("%s：HP=%.1f（预期 %.1f）" % [label, enemy.get_current_hp(), expected])


# ========== 夹具构造 ==========

## 芬资源的自定义副本（角度/拾取半径可覆盖；绝不修改原资源）。
func _make_custom(sector_degrees: float, pickup: float) -> OperatorData:
	var data := _fang.duplicate() as OperatorData
	data.sector_angle_degrees = sector_degrees
	data.pickup_range = pickup
	return data


func _make_unknown_mode() -> OperatorData:
	var data := _fang.duplicate() as OperatorData
	data.attack_mode = &"p3a_unknown_mode"
	return data


func _make_no_skill() -> OperatorData:
	var data := _fang.duplicate() as OperatorData
	data.skill_data = null
	return data


## 构造一份合法的非芬技能数据（优先级断言的关卡配置）。
func _make_other_skill() -> SkillData:
	var skill := SkillData.new()
	skill.skill_id = &"p3a_other_skill"
	skill.display_name = "测试技能"
	skill.sp_cost = 10.0
	return skill


func _build_attack_fixture(data: OperatorData, enemy_offsets: Array[Vector2]) -> void:
	_teardown_attack()
	_player = _player_scene.instantiate() as OperatorPlayer
	_player.initialize(data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 300)
	_player.get_runtime_stats().attack_interval = 0.5
	for offset: Vector2 in enemy_offsets:
		var enemy := _slug_scene.instantiate() as Enemy
		enemy.initialize(_slug_data, null)
		root.add_child(enemy)
		enemy.global_position = _player.global_position + offset
		_enemies.append(enemy)


func _teardown_attack() -> void:
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			enemy.free()
	_enemies.clear()


func _make_wave() -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = 1
	wave.duration_seconds = 0.5
	wave.spawn_interval = 999.0 # 波内不刷怪，隔离一切游戏内伤害源。
	wave.max_alive = 4
	return wave


func _build_world(player_data: OperatorData, world_skill: SkillData) -> void:
	_teardown_world()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
		.instantiate() as GameWorld
	var wm := _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	typed_waves.append(_make_wave())
	wm.waves = typed_waves
	_world.skill_data = world_skill
	var player := _player_scene.instantiate() as OperatorPlayer
	player.initialize(player_data)
	_world.get_node("Operators").add_child(player)
	root.add_child(_world)


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		_world.free()
	_world = null


# ========== A 组：数据结构 ==========

func _run_group_a() -> void:
	# A1 默认值（新增字段全部与芬既有行为一致）。
	var defaults := OperatorData.new()
	_check(defaults.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST,
		"A1 默认 attack_mode = sector_thrust")
	_check(is_equal_approx(defaults.sector_angle_degrees, 60.0),
		"A1 默认 sector_angle_degrees = 60")
	_check(is_equal_approx(defaults.pickup_range, 12.0), "A1 默认 pickup_range = 12")
	_check(defaults.visual_id == OperatorData.VISUAL_FANG, "A1 默认 visual_id = fang")
	_check(defaults.skill_data == null, "A1 默认 skill_data 为空（无技能合法）")
	_check(defaults.is_valid() == false, "A1 空 id/名 → is_valid false")

	# A2 芬资源逐项兼容（兼容红线）。
	_check(_fang.operator_id == "fang" and _fang.display_name == "芬",
		"A2 芬身份：operator_id=fang / display_name=芬")
	_check(_fang.profession_id == &"vanguard" and _fang.branch_id == &"pioneer",
		"A2 芬职业/分支 id 不变")
	_check(_fang.profession_display_name == "先锋"
		and _fang.branch_display_name == "尖兵",
		"A2 芬职业/分支显示名不变")
	_check(is_equal_approx(_fang.max_hp, 100.0)
		and is_equal_approx(_fang.move_speed, 120.0),
		"A2 芬 HP 100 / 速度 120")
	_check(is_equal_approx(_fang.defense, 20.0)
		and is_equal_approx(_fang.attack_damage, 20.0),
		"A2 芬防御 20 / 攻击 20")
	_check(is_equal_approx(_fang.attack_interval, 1.2)
		and is_equal_approx(_fang.attack_range, 44.0),
		"A2 芬攻击间隔 1.2 / 范围 44")
	_check(is_equal_approx(_fang.pickup_range, 12.0),
		"A2 芬拾取半径 12（数据化后不变）")
	_check(_fang.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST
		and is_equal_approx(_fang.sector_angle_degrees, 60.0),
		"A2 芬攻击模式 sector_thrust / 扇形 60°")
	_check(_fang.visual_id == OperatorData.VISUAL_FANG, "A2 芬视觉标识 = fang")
	_check(_fang.skill_data != null and _fang.skill_data == _fang_skill,
		"A2 芬 skill_data 解析为 fang_skill_1.tres（技能归属干员）")
	_check(_fang.skill_data != null
		and _fang.skill_data.display_name == "冲锋号令·α型"
		and _fang.skill_data.skill_id == &"fang_command_alpha",
		"A2 技能身份不变：冲锋号令·α型 / fang_command_alpha")
	_check(_fang.is_valid() == true, "A2 芬资源 is_valid true")

	# A3 is_valid 负例（全部基于芬副本）。
	var bad_hp := _fang.duplicate() as OperatorData
	bad_hp.max_hp = 0.0
	_check(bad_hp.is_valid() == false, "A3 负例：max_hp=0 拒绝")
	var bad_interval := _fang.duplicate() as OperatorData
	bad_interval.attack_interval = 0.0
	_check(bad_interval.is_valid() == false, "A3 负例：attack_interval=0 拒绝")
	_check(_make_unknown_mode().is_valid() == false, "A3 负例：未知攻击模式拒绝")
	var bad_angle := _fang.duplicate() as OperatorData
	bad_angle.sector_angle_degrees = 0.0
	_check(bad_angle.is_valid() == false, "A3 负例：扇形角度 0 拒绝")
	var big_angle := _fang.duplicate() as OperatorData
	big_angle.sector_angle_degrees = 361.0
	_check(big_angle.is_valid() == false, "A3 负例：扇形角度 361 拒绝")
	var bad_pickup := _fang.duplicate() as OperatorData
	bad_pickup.pickup_range = -1.0
	_check(bad_pickup.is_valid() == false, "A3 负例：负拾取半径拒绝")
	var bad_skill := _fang.duplicate() as OperatorData
	bad_skill.skill_data = SkillData.new() # 空 id/名 → 非法技能
	_check(bad_skill.is_valid() == false, "A3 负例：非法技能引用拒绝")
	var no_id := _fang.duplicate() as OperatorData
	no_id.operator_id = ""
	_check(no_id.is_valid() == false, "A3 负例：空 operator_id 拒绝")

	# A4 无技能干员合法。
	_check(_make_no_skill().is_valid() == true, "A4 无技能干员 is_valid true")

	# A5 静态资源未被污染（夹具纪律自检）。
	_check(_fang.skill_data != null and _fang.sector_angle_degrees == 60.0
		and _fang.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST,
		"A5 芬原资源未被负例污染")


# ========== B 组：运行时副本 ==========

func _run_group_b() -> void:
	# B1 从芬数据拷贝。
	var stats := OperatorRuntimeStats.new()
	var notified: Array[StringName] = []
	stats.stat_changed.connect(func(stat_name: StringName) -> void:
		notified.append(stat_name)
	)
	stats.initialize_from(_fang)
	_check(stats.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST,
		"B1 副本 attack_mode 拷贝自干员数据")
	_check(absf(stats.sector_angle - PI / 3.0) < 0.0001,
		"B1 副本 sector_angle = 60° 弧度（实际 %.4f）" % stats.sector_angle)
	_check(is_equal_approx(stats.pickup_range, 12.0), "B1 副本 pickup_range = 12")
	_check(is_equal_approx(stats.attack_range, 44.0),
		"B1 副本 attack_range = 44（六属性拷贝抽查）")
	_check(notified.has(&"attack_mode") and notified.has(&"sector_angle"),
		"B1 stat_changed 通知含 attack_mode 与 sector_angle")

	# B2 自定义数据生效。
	var stats2 := OperatorRuntimeStats.new()
	stats2.initialize_from(_make_custom(90.0, 20.0))
	_check(absf(stats2.sector_angle - PI / 2.0) < 0.0001,
		"B2 自定义 90° → 副本 sector_angle = π/2")
	_check(is_equal_approx(stats2.pickup_range, 20.0),
		"B2 自定义拾取半径 20 → 副本生效")

	# B3 角度钳制（数据错误防御）。
	var stats3 := OperatorRuntimeStats.new()
	stats3.initialize_from(_make_custom(0.0, 12.0))
	_check(absf(stats3.sector_angle - deg_to_rad(1.0)) < 0.0001,
		"B3 角度 0 钳制到 1°（防永远挥空）")
	var stats4 := OperatorRuntimeStats.new()
	stats4.initialize_from(_make_custom(500.0, 12.0))
	_check(absf(stats4.sector_angle - deg_to_rad(360.0)) < 0.0001,
		"B3 角度 500 钳制到 360°")

	# B4 拾取半径数据化后玩家拾取区同步（芬 12 不变）。
	var player := _player_scene.instantiate() as OperatorPlayer
	player.initialize(_fang)
	root.add_child(player)
	var shape := (player.get_node("PickupArea/CollisionShape2D") as CollisionShape2D).shape
	_check(shape is CircleShape2D
		and absf((shape as CircleShape2D).radius - 12.0) < 0.01,
		"B4 玩家拾取区半径 = 干员数据 12（芬不变）")
	var player2 := _player_scene.instantiate() as OperatorPlayer
	player2.initialize(_make_custom(60.0, 20.0))
	root.add_child(player2)
	var shape2 := (player2.get_node("PickupArea/CollisionShape2D") as CollisionShape2D).shape
	_check(shape2 is CircleShape2D
		and absf((shape2 as CircleShape2D).radius - 20.0) < 0.01,
		"B4 自定义拾取半径 20 → 拾取区同步")
	player.free()
	player2.free()


# ========== E 组：HUD 技能名 ==========

func _run_group_e() -> void:
	var hud := (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
	root.add_child(hud)
	# E1 未注入：文本只含数值部分——证明芬技能名不再硬编码。
	hud.update_skill_sp(10.0, 30.0)
	var text := hud.get_skill_text()
	_check(text.contains("技力 10/30"), "E1 未注入技能：技力数值部分正常")
	_check(not text.contains("冲锋号令"), "E1 未注入技能：不含硬编码芬技能名")
	# E2 注入后逐字（与改造前芬显示完全一致）。
	hud.setup_skill(_fang_skill)
	hud.update_skill_sp(10.0, 30.0)
	_check(hud.get_skill_text() == "冲锋号令·α型　技力 10/30",
		"E2 注入技能后文本逐字：冲锋号令·α型　技力 10/30（实际 %s）" % hud.get_skill_text())
	# E3 其他技能名来自各自数据。
	hud.setup_skill(_make_other_skill())
	hud.update_skill_sp(3.0, 10.0)
	_check(hud.get_skill_text() == "测试技能　技力 3/10",
		"E3 其他干员技能名来自自身数据")
	# E4 空注入回到无技能形态。
	hud.setup_skill(null)
	hud.update_skill_sp(0.0, 30.0)
	_check(hud.get_skill_text() == "　技力 0/30", "E4 空注入：仅数值部分")
	hud.free()


# ========== F 组：视觉分发 ==========

func _run_group_f() -> void:
	var expected: Vector2 = PixelArtGenerator.make_operator_texture().get_size()
	var player := _player_scene.instantiate() as OperatorPlayer
	player.initialize(_fang)
	root.add_child(player)
	var texture := (player.get_node("Sprite") as Sprite2D).texture
	_check(texture != null and texture.get_size() == expected,
		"F1 芬 visual_id → 芬贴图 %s" % str(expected))
	player.free()
	# F2 未知标识回退。
	var unknown := _fang.duplicate() as OperatorData
	unknown.visual_id = &"p3a_unknown_visual"
	var player2 := _player_scene.instantiate() as OperatorPlayer
	player2.initialize(unknown)
	root.add_child(player2)
	var texture2 := (player2.get_node("Sprite") as Sprite2D).texture
	_check(texture2 != null and texture2.get_size() == expected,
		"F2 未知 visual_id 回退默认贴图（无错误）")
	player2.free()
	# F3 空值视为默认。
	var empty := _fang.duplicate() as OperatorData
	empty.visual_id = &""
	var player3 := _player_scene.instantiate() as OperatorPlayer
	player3.initialize(empty)
	root.add_child(player3)
	var texture3 := (player3.get_node("Sprite") as Sprite2D).texture
	_check(texture3 != null and texture3.get_size() == expected,
		"F3 空 visual_id 视为默认")
	player3.free()


# ========== G 组：完整装配链 ==========

func _run_group_g() -> void:
	var hud := current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD
	var world := current_scene.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	if hud == null or world == null:
		_fail("G 前置：主场景 HUD/GameWorld 缺失")
	else:
		var text := hud.get_skill_text()
		_check(text.contains("冲锋号令·α型"),
			"G1 main.tscn 装配：技能名经数据链显示（%s）" % text)
		var controller := world.get_skill_controller()
		_check(controller != null and controller.get_skill_data() == _fang.skill_data,
			"G1 main.tscn 装配：技能数据来自 fang.tres")
		var stats := (current_scene.get_node(
			"WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer).get_runtime_stats()
		_check(stats.attack_mode == OperatorData.ATTACK_MODE_SECTOR_THRUST
			and absf(stats.sector_angle - PI / 3.0) < 0.0001,
			"G1 main.tscn 装配：运行时副本扇形 60°")
	_stage = Stage.DONE
	_finish()
