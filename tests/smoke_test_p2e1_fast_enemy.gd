extends SceneTree
## P2-E1 快速型源石虫冒烟测试（A 数据场景 / B 生命周期 / C 波次生成 /
## D 战斗碰撞 / E 暂停终止回归）。
## 运行：godot --headless -s tests/smoke_test_p2e1_fast_enemy.gd --fixed-fps 60
## 纪律：固定帧率 60；测试 RNG 经 set_test_rng 注入固定种子，不污染正式
## 随机源；夹具不使用 CharacterBody2D 完全重叠摆位（D4/D5 专门验证物理
## 恢复分离，摆位为部分重叠推进接触）。

const FAST_HP: float = 18.0
const FAST_SPEED: float = 72.0
const FAST_DAMAGE: float = 5.0
const FAST_EXP: int = 2
const FAST_RADIUS: float = 5.0
const NORMAL_EXP: int = 1
const ELITE_EXP: int = 5
const EXPECTED_CHANCES: Array[float] = [0.0, 0.1, 0.15, 0.2, 0.25]
const PLAYER_DEFENSE: float = 20.0
const FANG_DAMAGE: float = 20.0
const FRONT_DAMAGE: float = 8.0
const RANGED_DAMAGE: float = 12.0
const TEST_SEED: int = 20261119

var _frame: int = 0
var _stage_frame: int = 0
var _stage: int = 0
var _poll_stage: int = 0
var _segment_start: int = 0
var _pass_count: int = 0
var _fail_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _fast_scene: PackedScene
var _fast_data: EnemyData
var _normal_scene: PackedScene
var _normal_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_data: DeployableOperatorData
var _orb_scene: PackedScene
var _player_scene: PackedScene

# B 组夹具。
var _b_root: Node2D
var _b_container: EnemyContainer
var _b_target: Node2D
var _b_enemy: Enemy
var _b_died_count: int = 0
var _b_player: OperatorPlayer

# C 组夹具。
var _c_target: Node2D
var _c_spawner: EnemySpawner
var _c_container: EnemyContainer

# D 组夹具。
var _d_container: EnemyContainer
var _d_unit: SupportOperator
var _d_fast: Enemy
var _d_other: Enemy
var _d_target: Node2D
var _d_wall: StaticBody2D
var _d_player: OperatorPlayer
var _d_attack_count: int = 0
var _d_attack_target: Enemy = null
var _d_hp_snap: float = -1.0
var _d_positions: Array[Vector2] = []

# E 组夹具（game_world 集成）。
var _e_world: GameWorld
var _e_player: OperatorPlayer
var _e_enemy: Enemy
var _e_hp_snap: float = -1.0
var _e_enemy_pos_snap: Vector2 = Vector2.INF
var _e_dist_snap: float = -1.0


func _initialize() -> void:
	print("[P2E1] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_fast_scene = load("res://scenes/enemies/fast_originium_slug.tscn") as PackedScene
	_fast_data = load("res://data/enemies/fast_originium_slug.tres") as EnemyData
	_normal_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_normal_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	_player_scene = load("res://scenes/actors/operator_player.tscn") as PackedScene
	if _fang_data == null or _fast_scene == null or _fast_data == null \
			or _normal_scene == null or _normal_data == null \
			or _elite_scene == null or _elite_data == null \
			or _unit_scene == null or _front_data == null or _ranged_data == null \
			or _orb_scene == null or _player_scene == null:
		_fail("公共资源加载失败")
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		0: _tick_a_data()
		1: _tick_b_lifecycle()
		2: _tick_c_spawn()
		3: _tick_d_combat()
		4: _tick_e_pause()
		5: _finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_poll_stage = 0
	_segment_start = _frame


func _pass(msg: String) -> void:
	_pass_count += 1
	printerr("[P2E1][PASS] ", msg)


func _fail(msg: String) -> void:
	_fail_count += 1
	printerr("[P2E1][FAIL] ", msg)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	printerr("[P2E1] 测试结束：PASS=%d FAIL=%d SCRIPT_ERROR=0" % [
		_pass_count, _fail_count])
	if _fail_count == 0:
		printerr("[P2E1] 全部通过")
	quit(1 if _fail_count > 0 else 0)


# ========== A 组：数据和场景 ==========

func _tick_a_data() -> void:
	if _stage_frame < 5:
		return
	var data := _fast_data
	if data.enemy_id == &"fast_originium_slug":
		_pass("A1 快速型 EnemyData 正常加载（enemy_id=fast_originium_slug）")
	else:
		_fail("A1 enemy_id 异常：%s" % str(data.enemy_id))
	var enemy := _fast_scene.instantiate() as Enemy
	if enemy != null:
		_pass("A2 场景正常实例化（Enemy 脚本复用）")
	else:
		_fail("A2 场景实例化失败")
	if is_equal_approx(data.max_hp, FAST_HP):
		_pass("A3 HP=18")
	else:
		_fail("A3 HP 异常：%f" % data.max_hp)
	if is_equal_approx(data.move_speed, FAST_SPEED):
		_pass("A4 移动速度=72")
	else:
		_fail("A4 速度异常：%f" % data.move_speed)
	if is_equal_approx(data.contact_damage, FAST_DAMAGE):
		_pass("A5 接触伤害=5")
	else:
		_fail("A5 伤害异常：%f" % data.contact_damage)
	if data.experience_value == FAST_EXP:
		_pass("A6 经验价值=2")
	else:
		_fail("A6 经验异常：%d" % data.experience_value)
	var shape := enemy.get_node("CollisionShape2D") as CollisionShape2D
	var circle := shape.shape as CircleShape2D
	if circle != null and is_equal_approx(circle.radius, FAST_RADIUS):
		_pass("A7 碰撞半径=5")
	else:
		_fail("A7 碰撞半径异常")
	if enemy.collision_layer == 4 and enemy.collision_mask == 21 \
			and enemy.motion_mode == CharacterBody2D.MOTION_MODE_FLOATING:
		_pass("A8 碰撞配置（层4/掩码21/FLOATING）")
	else:
		_fail("A8 碰撞配置异常（%d/%d/%d）" % [
			enemy.collision_layer, enemy.collision_mask, enemy.motion_mode])
	if _normal_data.max_hp == 30.0 and _normal_data.move_speed == 40.0 \
			and _normal_data.contact_damage == 6.0 \
			and _normal_data.experience_value == NORMAL_EXP \
			and _elite_data.max_hp == 120.0 and _elite_data.move_speed == 32.0 \
			and _elite_data.contact_damage == 8.0 \
			and _elite_data.experience_value == ELITE_EXP:
		_pass("A9 普通与重甲资源未被污染")
	else:
		_fail("A9 旧敌人资源被污染")
	enemy.free()
	_advance()


# ========== B 组：生命周期 ==========

func _tick_b_lifecycle() -> void:
	match _poll_stage:
		0:
			if _stage_frame < 5:
				return
			_b_root = Node2D.new()
			root.add_child(_b_root)
			_b_container = EnemyContainer.new()
			_b_root.add_child(_b_container)
			_b_target = Node2D.new()
			_b_target.position = Vector2(300, 150)
			_b_root.add_child(_b_target)
			_b_enemy = _fast_scene.instantiate() as Enemy
			_b_enemy.initialize(_fast_data, _b_target)
			_b_enemy.position = Vector2(100, 150)
			_b_enemy.died.connect(func(_e: Enemy) -> void: _b_died_count += 1)
			_b_container.add_child(_b_enemy)
			_poll_stage = 1
		1:
			if _stage_frame < 5:
				return
			if _b_enemy.is_in_group("enemies"):
				_pass("B1 正确加入 enemies group")
			else:
				_fail("B1 未加入 enemies group")
			if _b_container.get_enemy_count() == 1:
				_pass("B2 正确注册 EnemyContainer（count=1）")
			else:
				_fail("B2 容器计数异常：%d" % _b_container.get_enemy_count())
			_segment_start = _frame
			_poll_stage = 2
		2:
			# 等待 60 帧追逐（72px/s → 72px 位移）。
			if _frame - _segment_start < 60:
				return
			var dist: float = _b_enemy.global_position.distance_to(
				_b_target.global_position)
			if dist < 150.0:
				_pass("B3 正常追逐有效目标（200 → %.0f）" % dist)
			else:
				_fail("B3 未追逐（距离 %.0f）" % dist)
			_b_enemy.take_damage(5.0)
			if is_equal_approx(_b_enemy.get_current_hp(), 13.0):
				_pass("B4 受击正常（18 → 13）")
			else:
				_fail("B4 受击异常：%f" % _b_enemy.get_current_hp())
			_poll_stage = 3
		3:
			_b_enemy.die()
			if _b_container.get_enemy_count() == 0 and _b_died_count == 1:
				_pass("B5 死亡同帧注销存活名额（count 1 → 0）")
			else:
				_fail("B5 死亡注销异常（count=%d died=%d）" % [
					_b_container.get_enemy_count(), _b_died_count])
			_b_enemy.die()
			if _b_died_count == 1:
				_pass("B6 死亡事件幂等（重复 die 不重复发信号——只掉一次经验）")
			else:
				_fail("B6 死亡信号重复发出（%d 次）" % _b_died_count)
			_poll_stage = 4
		4:
			if _stage_frame < 5:
				return
			# 经验拾取：orb setup(2) → try_collect → 玩家经验 +2。
			_b_player = _player_scene.instantiate() as OperatorPlayer
			_b_player.initialize(_fang_data)
			root.add_child(_b_player)
			_b_player.global_position = Vector2(500, 500)
			_b_player.set("_invincible_time_left", 0.0)
			_poll_stage = 5
		5:
			if _stage_frame < 5:
				return
			var orb := _orb_scene.instantiate() as ExperienceOrb
			orb.setup(FAST_EXP)
			root.add_child(orb)
			var first: bool = orb.try_collect(_b_player)
			var xp: int = _b_player.get_experience_manager().current_experience
			var second: bool = orb.try_collect(_b_player)
			if first and xp == FAST_EXP:
				_pass("B7 拾取后获得 2 点经验（xp=%d）" % xp)
			else:
				_fail("B7 拾取异常（first=%s xp=%d）" % [str(first), xp])
			if not second and \
					_b_player.get_experience_manager().current_experience == FAST_EXP:
				_pass("B8 经验拾取幂等（重复拾取不重复入账）")
			else:
				_fail("B8 重复拾取未拦截")
			_teardown_b()
			_advance()


func _teardown_b() -> void:
	if _b_root != null and is_instance_valid(_b_root):
		_b_root.queue_free()
	if _b_player != null and is_instance_valid(_b_player):
		_b_player.queue_free()
	_b_root = null
	_b_container = null
	_b_target = null
	_b_enemy = null
	_b_player = null


# ========== C 组：波次生成 ==========

func _c_reset(max_alive: int, chance: float, seed_value: int) -> void:
	if _c_container != null and is_instance_valid(_c_container):
		_c_container.queue_free()
	_c_container = EnemyContainer.new()
	root.add_child(_c_container)
	# 新容器必须重新注入——spawner 持引用，不重注入会落到旧容器
	# （首次运行教训：count 全 0 + "未注入 EnemyContainer" ERROR）。
	_c_spawner.initialize(_c_target, _c_container, Rect2(0, 0, 1280, 720))
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	_c_spawner.set_test_rng(rng)
	_c_spawner.set_wave_parameters(0.4, max_alive, chance)


func _c_count_fast() -> int:
	var n: int = 0
	for child: Node in _c_container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == FAST_EXP:
			n += 1
	return n


func _c_count_normal() -> int:
	var n: int = 0
	for child: Node in _c_container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == NORMAL_EXP:
			n += 1
	return n


func _tick_c_spawn() -> void:
	match _poll_stage:
		0:
			if _stage_frame < 5:
				return
			_c_target = Node2D.new()
			_c_target.position = Vector2(640, 360)
			root.add_child(_c_target)
			_c_spawner = EnemySpawner.new()
			root.add_child(_c_spawner)
			_c_spawner.enemy_scene = _normal_scene
			_c_spawner.enemy_data = _normal_data
			_c_spawner.initialize(_c_target, null, Rect2(0, 0, 1280, 720))
			_c_spawner.fast_enemy_scene = _fast_scene
			_c_spawner.fast_enemy_data = _fast_data
			# C1-C5：五个正式波次概率。
			for i: int in range(1, 6):
				var wave := load("res://resources/waves/wave_%02d.tres" % i) \
					as WaveData
				if wave == null:
					_fail("C%d wave_%02d.tres 加载失败" % [i, i])
					continue
				if is_equal_approx(wave.fast_enemy_chance, EXPECTED_CHANCES[i - 1]) \
						and wave.is_valid():
					_pass("C%d 第 %d 波概率=%.2f 且资源合法" % [
						i, i, wave.fast_enemy_chance])
				else:
					_fail("C%d 第 %d 波概率异常：%f" % [
						i, i, wave.fast_enemy_chance])
			_poll_stage = 1
		1:
			# C6a：chance=1.0 → 全部快速型。
			_c_reset(24, 1.0, TEST_SEED)
			for _i: int in 10:
				_c_spawner._on_spawn_timer_timeout()
			var total: int = _c_container.get_enemy_count()
			var fast: int = _c_count_fast()
			if total >= 8 and fast == total:
				_pass("C6a 概率 1.0 全部选择快速型（%d/%d）" % [fast, total])
			else:
				_fail("C6a 快速型选择异常（fast=%d total=%d）" % [fast, total])
			_poll_stage = 2
		2:
			# C6b：chance=0.0 → 全部普通。
			_c_reset(24, 0.0, TEST_SEED)
			for _i: int in 10:
				_c_spawner._on_spawn_timer_timeout()
			var total: int = _c_container.get_enemy_count()
			var normal: int = _c_count_normal()
			if total >= 8 and normal == total:
				_pass("C6b 概率 0.0 全部选择普通型（%d/%d）" % [normal, total])
			else:
				_fail("C6b 普通型选择异常（normal=%d total=%d）" % [
					normal, total])
			_poll_stage = 3
		3:
			# C6c：chance=0.5 固定种子 → 两种敌人都出现（可复现抽取）。
			_c_reset(24, 0.5, TEST_SEED)
			for _i: int in 20:
				_c_spawner._on_spawn_timer_timeout()
			var fast: int = _c_count_fast()
			var normal: int = _c_count_normal()
			if fast > 0 and normal > 0:
				_pass("C6c 固定种子下两种敌人选择可验证（fast=%d normal=%d）" % [
					fast, normal])
			else:
				_fail("C6c 抽取异常（fast=%d normal=%d）" % [fast, normal])
			_poll_stage = 4
		4:
			# C7：不突破 max_alive。
			_c_reset(2, 1.0, TEST_SEED)
			for _i: int in 5:
				_c_spawner._on_spawn_timer_timeout()
			if _c_container.get_enemy_count() == 2:
				_pass("C7 快速型不突破 max_alive（cap=2，5 次请求 count=2）")
			else:
				_fail("C7 突破上限：count=%d" % _c_container.get_enemy_count())
			_poll_stage = 5
		5:
			# C8：生成失败（无目标 → 位置采样失败）不增加存活计数。
			_c_reset(24, 1.0, TEST_SEED)
			_c_spawner.initialize(null, _c_container, Rect2(0, 0, 1280, 720))
			for _i: int in 3:
				_c_spawner._on_spawn_timer_timeout()
			if _c_container.get_enemy_count() == 0:
				_pass("C8 生成失败不增加存活计数（无目标 → count=0）")
			else:
				_fail("C8 失败生成了敌人：count=%d" % _c_container.get_enemy_count())
			_poll_stage = 6
		6:
			# C9：精英生成不受快速型概率影响（chance=1.0 下直接精英入口）。
			_c_reset(24, 1.0, TEST_SEED)
			_c_spawner.initialize(_c_target, _c_container, Rect2(0, 0, 1280, 720))
			var ok: bool = _c_spawner.try_spawn_one_of(_elite_scene, _elite_data)
			var elite_count: int = 0
			for child: Node in _c_container.get_children():
				var enemy := child as Enemy
				if enemy != null and enemy.get_experience_value() == ELITE_EXP:
					elite_count += 1
			if ok and elite_count == 1:
				_pass("C9 精英生成不受概率影响（chance=1.0 仍精确生成精英）")
			else:
				_fail("C9 精英生成异常（ok=%s elite=%d）" % [
					str(ok), elite_count])
			_teardown_c()
			_advance()


func _teardown_c() -> void:
	if _c_spawner != null and is_instance_valid(_c_spawner):
		_c_spawner.queue_free()
	if _c_container != null and is_instance_valid(_c_container):
		_c_container.queue_free()
	if _c_target != null and is_instance_valid(_c_target):
		_c_target.queue_free()
	_c_spawner = null
	_c_container = null
	_c_target = null


# ========== D 组：战斗和碰撞 ==========

func _tick_d_combat() -> void:
	match _poll_stage:
		0:
			if _stage_frame < 5:
				return
			# D1：SectorHitTest 纯几何（芬参数：60° 扇形 / 攻击距离 44）。
			var angle: float = PI / 3.0
			var radius: float = 44.0
			if SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(30, 0), FAST_RADIUS):
				_pass("D1a 正前方快速型可以被扇形检测命中")
			else:
				_fail("D1a 前方命中失败")
			if not SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(-30, 0), FAST_RADIUS):
				_pass("D1b 身后快速型不命中")
			else:
				_fail("D1b 身后误判命中")
			if not SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(100, 0), FAST_RADIUS):
				_pass("D1c 超出攻击距离不命中")
			else:
				_fail("D1c 超距误判命中")
			# D2：同一扇形内三种敌人同时命中。
			var all_hit: bool = SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(20, 0), FAST_RADIUS) \
				and SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(30, 0), 5.0) \
				and SectorHitTest.circle_overlaps_sector(
					Vector2.ZERO, Vector2.RIGHT, angle, radius,
					Vector2(40, 0), 6.5)
			if all_hit:
				_pass("D2 同一扇形内普通/快速/精英可同时命中")
			else:
				_fail("D2 扇形多目标命中异常")
			_poll_stage = 1
		1:
			if _stage_frame < 5:
				return
			# D3a：前线部署单位自动攻击快速型。
			_d_reset_combat()
			_d_unit = _unit_scene.instantiate() as SupportOperator
			_d_unit.setup(_front_data)
			root.add_child(_d_unit)
			_d_unit.global_position = Vector2(300, 300)
			_d_unit.set_action_active(true)
			_d_fast = _fast_scene.instantiate() as Enemy
			_d_fast.initialize(_fast_data, _d_unit)
			_d_fast.position = Vector2(340, 300)
			_d_container.add_child(_d_fast)
			_d_unit.attack_performed.connect(
				func(target: Enemy) -> void:
					_d_attack_count += 1
					_d_attack_target = target)
			_segment_start = _frame
			_poll_stage = 2
		2:
			if _d_attack_count >= 1:
				if _d_attack_target == _d_fast \
						and is_equal_approx(_d_fast.get_current_hp(),
							FAST_HP - FRONT_DAMAGE):
					_pass("D3a 前线单位攻击快速型（18 → 10，一次攻击一次伤害）")
				else:
					_fail("D3a 攻击结算异常（hp=%f）" % _d_fast.get_current_hp())
				_teardown_d_combat()
				_poll_stage = 3
				_segment_start = _frame
			elif _frame - _segment_start > 300:
				_fail("D3a 前线单位未攻击快速型")
				_teardown_d_combat()
				_poll_stage = 3
				_segment_start = _frame
		3:
			if _stage_frame < 5:
				return
			# D3b：远程部署单位自动攻击快速型。
			_d_reset_combat()
			_d_unit = _unit_scene.instantiate() as SupportOperator
			_d_unit.setup(_ranged_data)
			root.add_child(_d_unit)
			_d_unit.global_position = Vector2(300, 300)
			_d_unit.set_action_active(true)
			_d_fast = _fast_scene.instantiate() as Enemy
			_d_fast.initialize(_fast_data, _d_unit)
			_d_fast.position = Vector2(420, 300)
			_d_container.add_child(_d_fast)
			_d_unit.attack_performed.connect(
				func(target: Enemy) -> void:
					_d_attack_count += 1
					_d_attack_target = target)
			_segment_start = _frame
			_poll_stage = 4
		4:
			if _d_attack_count >= 1:
				if _d_attack_target == _d_fast \
						and is_equal_approx(_d_fast.get_current_hp(),
							FAST_HP - RANGED_DAMAGE):
					_pass("D3b 远程单位攻击快速型（18 → 6）")
				else:
					_fail("D3b 攻击结算异常（hp=%f）" % _d_fast.get_current_hp())
				_teardown_d_combat()
				_poll_stage = 5
				_segment_start = _frame
			elif _frame - _segment_start > 300:
				_fail("D3b 远程单位未攻击快速型")
				_teardown_d_combat()
				_poll_stage = 5
				_segment_start = _frame
		5:
			if _stage_frame < 5:
				return
			# D4：快速型与普通敌人碰撞（快速在后追赶，接触后阻挡不穿透）。
			_d_reset_combat()
			_d_target = Node2D.new()
			_d_target.position = Vector2(500, 150)
			root.add_child(_d_target)
			_d_other = _normal_scene.instantiate() as Enemy
			_d_other.initialize(_normal_data, _d_target)
			_d_other.position = Vector2(140, 150)
			_d_container.add_child(_d_other)
			_d_fast = _fast_scene.instantiate() as Enemy
			_d_fast.initialize(_fast_data, _d_target)
			_d_fast.position = Vector2(100, 150)
			_d_container.add_child(_d_fast)
			_segment_start = _frame
			_poll_stage = 6
		6:
			if _frame - _segment_start < 120:
				return
			var dist: float = _d_fast.global_position.distance_to(
				_d_other.global_position)
			if not _d_fast.is_dead() and not _d_other.is_dead() \
					and dist > 3.0 and dist < 15.0:
				_pass("D4 快速型与普通敌人碰撞（接触拥挤 %.1f，未穿透未重叠）" % dist)
			else:
				_fail("D4 碰撞异常（dist=%.1f dead=%s/%s）" % [
					dist, str(_d_fast.is_dead()), str(_d_other.is_dead())])
			_teardown_d_combat()
			_poll_stage = 7
		7:
			if _stage_frame < 5:
				return
			# D5：快速型与精英碰撞。
			_d_reset_combat()
			_d_target = Node2D.new()
			_d_target.position = Vector2(500, 150)
			root.add_child(_d_target)
			_d_other = _elite_scene.instantiate() as Enemy
			_d_other.initialize(_elite_data, _d_target)
			_d_other.position = Vector2(140, 150)
			_d_container.add_child(_d_other)
			_d_fast = _fast_scene.instantiate() as Enemy
			_d_fast.initialize(_fast_data, _d_target)
			_d_fast.position = Vector2(100, 150)
			_d_container.add_child(_d_fast)
			_segment_start = _frame
			_poll_stage = 8
		8:
			if _frame - _segment_start < 120:
				return
			var dist: float = _d_fast.global_position.distance_to(
				_d_other.global_position)
			if not _d_fast.is_dead() and not _d_other.is_dead() \
					and dist > 3.0 and dist < 17.0:
				_pass("D5 快速型与精英正常碰撞（接触拥挤 %.1f）" % dist)
			else:
				_fail("D5 碰撞异常（dist=%.1f）" % dist)
			_teardown_d_combat()
			_poll_stage = 9
		9:
			if _stage_frame < 5:
				return
			# D6：快速型不能穿墙（墙体层 1，敌人 mask 21 含 1）。
			_d_reset_combat()
			_d_target = Node2D.new()
			_d_target.position = Vector2(400, 150)
			root.add_child(_d_target)
			_d_wall = StaticBody2D.new()
			_d_wall.collision_layer = 1
			var wall_shape := CollisionShape2D.new()
			var rect := RectangleShape2D.new()
			rect.size = Vector2(8, 120)
			wall_shape.shape = rect
			_d_wall.add_child(wall_shape)
			_d_wall.position = Vector2(200, 150)
			root.add_child(_d_wall)
			_d_fast = _fast_scene.instantiate() as Enemy
			_d_fast.initialize(_fast_data, _d_target)
			_d_fast.position = Vector2(100, 150)
			_d_container.add_child(_d_fast)
			_segment_start = _frame
			_poll_stage = 10
		10:
			if _frame - _segment_start < 120:
				return
			var x: float = _d_fast.global_position.x
			if x < 196.0 and x > 120.0 and not _d_fast.is_dead():
				_pass("D6 快速型不能穿墙（被阻挡在 x=%.0f，仍在追）" % x)
			else:
				_fail("D6 穿墙或未追逐（x=%.0f）" % x)
			_teardown_d_combat()
			_poll_stage = 11
		11:
			if _stage_frame < 5:
				return
			# D7：不阻挡玩家/远程（配置级：mask 21 不含玩家层 2 与远程层 32）。
			var enemy := _fast_scene.instantiate() as Enemy
			var blocked_ok: bool = enemy.collision_layer == 4 \
				and enemy.collision_mask == 21 \
				and (enemy.collision_mask & 2) == 0 \
				and (enemy.collision_mask & 32) == 0
			if blocked_ok:
				_pass("D7 不阻挡玩家与远程单位（层4/掩码21，不含2与32）")
			else:
				_fail("D7 碰撞配置异常")
			enemy.free()
			# D8 前置：玩家 + 双快速型接触（共享无敌窗）。
			_d_reset_combat()
			_d_player = _player_scene.instantiate() as OperatorPlayer
			_d_player.initialize(_fang_data)
			root.add_child(_d_player)
			_d_player.global_position = Vector2(640, 360)
			_d_player.set("_invincible_time_left", 0.0)
			_d_player.get_auto_attack().set_enabled(false)
			for offset: Vector2 in [Vector2(20, 0), Vector2(-20, 0)]:
				var e := _fast_scene.instantiate() as Enemy
				e.initialize(_fast_data, _d_player)
				e.position = Vector2(640, 360) + offset
				_d_container.add_child(e)
			_d_hp_snap = -1.0
			_segment_start = _frame
			_poll_stage = 12
		12:
			if _d_player.get_current_hp() < _d_player.get_max_hp():
				_d_hp_snap = _d_player.get_current_hp()
				_segment_start = _frame
				_poll_stage = 13
			elif _frame - _segment_start > 300:
				_fail("D8 前置：快速型未能接触玩家（hp 未下降）")
				_teardown_d_combat()
				_advance()
		13:
			# 首伤后 0.5 秒（30 帧 < 0.7s 无敌窗）：第二敌接触不重复扣血。
			if _frame - _segment_start < 30:
				return
			var hp_now: float = _d_player.get_current_hp()
			var single_drop: bool = absf((_d_player.get_max_hp() - _d_hp_snap)
				- (FAST_DAMAGE * 100.0 / (100.0 + PLAYER_DEFENSE))) < 0.01
			if is_equal_approx(hp_now, _d_hp_snap) and single_drop:
				_pass("D8 接触伤害一次结算 + 无敌窗拦截第二敌（%.2f 保持）" % hp_now)
			else:
				_fail("D8 无敌窗异常（snap=%.2f now=%.2f）" % [_d_hp_snap, hp_now])
			_teardown_d_combat()
			_advance()


func _d_reset_combat() -> void:
	if _d_container != null and is_instance_valid(_d_container):
		_d_container.queue_free()
	if _d_unit != null and is_instance_valid(_d_unit):
		_d_unit.queue_free()
	if _d_target != null and is_instance_valid(_d_target):
		_d_target.queue_free()
	if _d_wall != null and is_instance_valid(_d_wall):
		_d_wall.queue_free()
	if _d_player != null and is_instance_valid(_d_player):
		_d_player.queue_free()
	_d_container = EnemyContainer.new()
	root.add_child(_d_container)
	_d_unit = null
	_d_fast = null
	_d_other = null
	_d_target = null
	_d_wall = null
	_d_player = null
	_d_attack_count = 0
	_d_attack_target = null


func _teardown_d_combat() -> void:
	if _d_container != null and is_instance_valid(_d_container):
		_d_container.queue_free()
	if _d_unit != null and is_instance_valid(_d_unit):
		_d_unit.queue_free()
	if _d_target != null and is_instance_valid(_d_target):
		_d_target.queue_free()
	if _d_wall != null and is_instance_valid(_d_wall):
		_d_wall.queue_free()
	if _d_player != null and is_instance_valid(_d_player):
		_d_player.queue_free()
	_d_container = null
	_d_unit = null
	_d_fast = null
	_d_other = null
	_d_target = null
	_d_wall = null
	_d_player = null
	_d_attack_count = 0
	_d_attack_target = null


# ========== E 组：暂停和回归（game_world 集成夹具） ==========

func _tick_e_pause() -> void:
	match _poll_stage:
		0:
			if _stage_frame < 5:
				return
			# 完整 game_world 装配链，单波 60s（概率 0，避免波次切换）。
			_e_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
				.instantiate() as GameWorld
			var wm := _e_world.get_node("WaveManager") as WaveManager
			var wave := WaveData.new()
			wave.wave_number = 1
			wave.duration_seconds = 60.0
			wave.spawn_interval = 2.0
			wave.max_alive = 24
			wm.waves = [wave]
			wm.intermission_seconds = 10.0
			_e_player = _player_scene.instantiate() as OperatorPlayer
			_e_player.initialize(_fang_data)
			_e_world.get_node("Operators").add_child(_e_player)
			# 玩家死亡 → 终止（真实失败链，P2-D7 D9 同款接线）。
			_e_player.died.connect(func() -> void: _e_world.stop_run())
			root.add_child(_e_world)
			_e_player.global_position = Vector2(640, 360)
			_e_player.get_auto_attack().set_enabled(false)
			# 快速型接入真实 EnemyContainer（索敌玩家 → 动态目标）。
			_e_enemy = _fast_scene.instantiate() as Enemy
			_e_enemy.initialize(_fast_data, _e_player)
			_e_enemy.position = Vector2(660, 360)
			_e_world.get_node("EnemyContainer").add_child(_e_enemy)
			# 经验结算接线（复刻生产链 spawner.enemy_died → GameWorld 结算）。
			_e_enemy.died.connect(
				func(e: Enemy) -> void: _e_world._spawn_experience_orb(e))
			_segment_start = _frame
			_poll_stage = 1
		1:
			if _e_player.get_current_hp() < _e_player.get_max_hp():
				_e_hp_snap = _e_player.get_current_hp()
				_e_world.set_action_active(false)
				_e_enemy_pos_snap = _e_enemy.global_position
				_segment_start = _frame
				_poll_stage = 2
			elif _frame - _segment_start > 300:
				_fail("E 前置：快速型未能接触玩家")
				_teardown_e()
				_advance()
		2:
			# 暂停 60 帧（>0.8s 接触重试间隔）：E1 冻结 + E2 伤害冻结。
			if _frame - _segment_start < 60:
				return
			if _e_enemy.global_position == _e_enemy_pos_snap:
				_pass("E1 升级暂停时快速型停止移动（位置冻结）")
			else:
				_fail("E1 暂停期间敌人移动")
			if is_equal_approx(_e_player.get_current_hp(), _e_hp_snap):
				_pass("E2 暂停期间接触伤害冻结（HP %.2f 不变）" % _e_hp_snap)
			else:
				_fail("E2 暂停期间发生伤害（%.2f → %.2f）" % [
					_e_hp_snap, _e_player.get_current_hp()])
			# E3：恢复追逐——传送远处后恢复行动。
			_e_enemy.global_position = Vector2(700, 360)
			_e_world.set_action_active(true)
			_e_player.get_auto_attack().set_enabled(false)
			_e_dist_snap = _e_enemy.global_position.distance_to(
				_e_player.global_position)
			_segment_start = _frame
			_poll_stage = 3
		3:
			if _frame - _segment_start < 30:
				return
			var dist: float = _e_enemy.global_position.distance_to(
				_e_player.global_position)
			if dist < _e_dist_snap - 5.0:
				_pass("E3 恢复后继续追逐（%.0f → %.0f）" % [_e_dist_snap, dist])
			else:
				_fail("E3 未恢复追逐（%.0f → %.0f）" % [_e_dist_snap, dist])
			# E4：玩家死亡 → 真实失败链 stop_run → STOPPED。
			_e_player.set("_invincible_time_left", 0.0)
			_e_player.take_damage(9999.0)
			_segment_start = _frame
			_poll_stage = 4
		4:
			if _frame - _segment_start < 60:
				return
			var wm := _e_world.get_wave_manager()
			if wm.get_state() == WaveManager.State.STOPPED \
					and _e_player.is_dead() \
					and is_equal_approx(_e_player.get_current_hp(), 0.0):
				_pass("E4 玩家死亡触发 STOPPED，此后不再造成伤害（HP=0 保持）")
			else:
				_fail("E4 终止链异常（state=%d dead=%s hp=%.2f）" % [
					wm.get_state(), str(_e_player.is_dead()),
					_e_player.get_current_hp()])
			# E5：死亡掉落一次 2 点经验（生产结算链）。
			_e_enemy.die()
			_segment_start = _frame
			_poll_stage = 5
		5:
			if _frame - _segment_start < 5:
				return
			var orbs := _e_world.get_node("ExperienceContainer")
			var orb_count: int = 0
			var amount_ok: bool = false
			for child: Node in orbs.get_children():
				var orb := child as ExperienceOrb
				if orb != null:
					orb_count += 1
					amount_ok = orb.experience_amount == FAST_EXP
			var container := _e_world.get_node("EnemyContainer") as EnemyContainer
			if orb_count == 1 and amount_ok \
					and container.get_enemy_count() == 0:
				_pass("E5 死亡只掉落一次 2 点经验（orb×1 amount=2，计数归零）")
			else:
				_fail("E5 经验结算异常（orb=%d amount_ok=%s count=%d）" % [
					orb_count, str(amount_ok), container.get_enemy_count()])
			_teardown_e()
			_advance()


func _teardown_e() -> void:
	if _e_world != null and is_instance_valid(_e_world):
		_e_world.queue_free()
	_e_world = null
	_e_player = null
	_e_enemy = null
