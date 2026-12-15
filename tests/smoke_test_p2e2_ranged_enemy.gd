extends SceneTree
## P2-E2 结晶喷射源石虫冒烟测试（A 数据场景 / B 远程攻击 / C 暂停与
## 生命周期 / D 波次与回归）。
## 运行：godot --headless -s tests/smoke_test_p2e2_ranged_enemy.gd --fixed-fps 60
## 纪律：固定帧率 60；测试 RNG 经 set_test_rng 注入固定种子，不污染正式
## 随机源；夹具不使用 CharacterBody2D 完全重叠摆位（D9b 专门验证物理
## 分离，摆位为部分重叠推进接触）；测试用 EnemyData 为 duplicate 副本，
## 不修改正式资源数值。

# ---- 期望常量（正式数值，与任务书一致）----
const RANGED_HP: float = 26.0
const RANGED_SPEED: float = 28.0
const RANGED_CONTACT: float = 0.0
const RANGED_EXP: int = 3
const RANGED_ATTACK_DAMAGE: float = 8.0
const RANGED_INTERVAL: float = 2.5
const RANGED_RANGE: float = 180.0
const PROJECTILE_SPEED: float = 150.0
const NORMAL_HP: float = 30.0
const FAST_HP: float = 18.0
const PLAYER_DEFENSE: float = 20.0
const FRONT_UNIT_DEFENSE: float = 10.0
const TEST_SEED: int = 20261119

var _frame: int = 0
var _stage_frame: int = 0
var _stage: int = 0
var _phase: int = 0
## 相位起点绝对帧（跨相位等待用；_stage_frame 只做相位内计数）。
var _phase_start: int = 0
var _pass_count: int = 0
var _fail_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _ranged_scene: PackedScene
var _ranged_data: EnemyData
var _normal_scene: PackedScene
var _normal_data: EnemyData
var _fast_scene: PackedScene
var _fast_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData
var _projectile_scene: PackedScene
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_unit_data: DeployableOperatorData
var _orb_scene: PackedScene
var _player_scene: PackedScene
var _fang_data: OperatorData

# B 组通用夹具。
var _container: EnemyContainer
var _proj_container: Node2D
var _player: OperatorPlayer
var _b_enemy: Enemy
var _b_target: Node2D
var _b_fighter: CharacterBody2D
var _b_other: Enemy
var _b_wall: StaticBody2D
var _b_unit: SupportOperator
var _b_dist_snap: float = -1.0
var _b_proj_snap: Vector2 = Vector2.INF
var _b_hp_snap: float = -1.0
var _b_last_proj_count: int = -1

# C 组（GameWorld 集成）夹具。
var _c_world: GameWorld
var _c_player: OperatorPlayer
var _c_enemy: Enemy
var _c_wm: WaveManager
var _c_last_count: int = -1
var _c_fire_frame: int = -1
var _c_count_at_pause: int = -1
var _c_hp_snap: float = -1.0
var _c_proj_snap: Vector2 = Vector2.INF
var _c_dist_start: float = -1.0
var _c_fire_in_inter: bool = false

# D 组（spawner RNG 夹具，同步段使用）。
var _d_spawners: Array[EnemySpawner] = []
var _d_containers: Array[EnemyContainer] = []

# D9b 碰撞夹具。
var _e_ranged: Enemy
var _e_normal: Enemy
var _e_container: EnemyContainer


## 无碰撞体的纯目标（静态追逐 / 弹丸穿过；is_dead 供索敌有效性检查）。
class DummyTarget extends Node2D:
	func is_dead() -> bool:
		return false


## 可受伤的虚拟战斗体（layer 2，无防御，伤害直扣）。
class DummyFighter extends CharacterBody2D:
	var hp: float = 100.0
	func _init() -> void:
		collision_layer = 2
		collision_mask = 0
		var shape := CollisionShape2D.new()
		var circle := CircleShape2D.new()
		circle.radius = 6.0
		shape.shape = circle
		add_child(shape)
	func take_damage(amount: float) -> void:
		hp -= amount
	func is_dead() -> bool:
		return hp <= 0.0


func _initialize() -> void:
	print("[P2E2] Godot version: ", Engine.get_version_info()["string"])
	_ranged_scene = load("res://scenes/enemies/ranged_originium_slug.tscn") as PackedScene
	_ranged_data = load("res://data/enemies/ranged_originium_slug.tres") as EnemyData
	_normal_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_normal_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_fast_scene = load("res://scenes/enemies/fast_originium_slug.tscn") as PackedScene
	_fast_data = load("res://data/enemies/fast_originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_projectile_scene = load("res://scenes/projectiles/originium_projectile.tscn") as PackedScene
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_unit_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	_player_scene = load("res://scenes/actors/operator_player.tscn") as PackedScene
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	if _ranged_scene == null or _ranged_data == null or _normal_scene == null \
			or _normal_data == null or _fast_scene == null or _fast_data == null \
			or _elite_scene == null or _elite_data == null or _projectile_scene == null \
			or _unit_scene == null or _front_data == null or _ranged_unit_data == null \
			or _orb_scene == null or _player_scene == null or _fang_data == null:
		_fail("公共资源加载失败")
		_finish_started = true
		quit(1)
		return
	physics_frame.connect(_tick)
	_run_sync_asserts()


# ---------------------------------------------------------------- 同步断言

func _run_sync_asserts() -> void:
	# ---- A 组：数据与场景 ----
	if _ranged_data.max_hp == RANGED_HP:
		_pass("A3 HP=26")
	else:
		_fail("A3 HP 异常：%f" % _ranged_data.max_hp)
	if _ranged_data.move_speed == RANGED_SPEED:
		_pass("A4 移动速度=28")
	else:
		_fail("A4 速度异常：%f" % _ranged_data.move_speed)
	if _ranged_data.contact_damage == RANGED_CONTACT:
		_pass("A5 数据层接触伤害=0")
	else:
		_fail("A5 接触伤害异常：%f" % _ranged_data.contact_damage)
	if _ranged_data.experience_value == RANGED_EXP:
		_pass("A6 经验价值=3")
	else:
		_fail("A6 经验异常：%d" % _ranged_data.experience_value)
	if _ranged_data.ranged_attack_damage == RANGED_ATTACK_DAMAGE:
		_pass("A7 远程攻击力=8")
	else:
		_fail("A7 攻击力异常：%f" % _ranged_data.ranged_attack_damage)
	if _ranged_data.ranged_attack_interval == RANGED_INTERVAL:
		_pass("A8 攻击间隔=2.5")
	else:
		_fail("A8 间隔异常：%f" % _ranged_data.ranged_attack_interval)
	if _ranged_data.ranged_attack_range == RANGED_RANGE:
		_pass("A9 攻击距离=180")
	else:
		_fail("A9 距离异常：%f" % _ranged_data.ranged_attack_range)
	if _ranged_data.ranged_projectile_speed == PROJECTILE_SPEED:
		_pass("A10 弹丸速度=150")
	else:
		_fail("A10 弹速异常：%f" % _ranged_data.ranged_projectile_speed)
	var probe := _ranged_scene.instantiate() as Enemy
	var controller := probe.get_node_or_null("RangedAttackController") as RangedAttackController
	if probe != null and controller != null and controller.projectile_scene == _projectile_scene:
		_pass("A1/A2/A12 数据加载+场景实例化+攻击子组件挂载+弹丸注入")
	else:
		_fail("A1/A2/A12 场景或子组件异常")
	# A11 其他敌人数据未被污染（远程字段默认 0）。
	var clean: bool = _normal_data.max_hp == NORMAL_HP \
		and _normal_data.move_speed == 40.0 and _normal_data.contact_damage == 6.0 \
		and _normal_data.experience_value == 1 \
		and _normal_data.ranged_attack_damage == 0.0 \
		and _fast_data.max_hp == FAST_HP and _fast_data.move_speed == 72.0 \
		and _fast_data.contact_damage == 5.0 and _fast_data.experience_value == 2 \
		and _fast_data.ranged_attack_damage == 0.0 \
		and _elite_data.max_hp == 120.0 and _elite_data.contact_damage == 8.0 \
		and _elite_data.experience_value == 5 \
		and _elite_data.ranged_attack_damage == 0.0
	if clean:
		_pass("A11 普通/快速/重甲数据未被污染")
	else:
		_fail("A11 既有敌人数据被污染")
	# D9a 配置级：敌人碰撞体系不变 + 弹丸独立层（不检测敌人层 4）。
	var config_ok: bool = probe.collision_layer == 4 and probe.collision_mask == 21 \
		and probe.motion_mode == CharacterBody2D.MOTION_MODE_FLOATING \
		and (probe.collision_mask & 2) == 0 and (probe.collision_mask & 32) == 0
	var contact := probe.get_node("ContactArea") as Area2D
	config_ok = config_ok and contact.collision_mask == 50
	var proj := _projectile_scene.instantiate() as EnemyProjectile
	config_ok = config_ok and proj.collision_layer == 64 and proj.collision_mask == 51 \
		and (proj.collision_mask & 4) == 0
	if config_ok:
		_pass("D9a 碰撞配置：敌 layer4/mask21/FLOATING/ContactArea50，弹丸 layer64/mask51 不含层4")
	else:
		_fail("D9a 碰撞配置异常")
	probe.free()
	proj.free()

	# ---- D1/D2/D7（同步部分）----
	var expected_fast: Array[float] = [0.0, 0.1, 0.15, 0.2, 0.25]
	var expected_ranged: Array[float] = [0.0, 0.0, 0.05, 0.1, 0.15]
	var waves_ok := true
	for i: int in 5:
		var wave := load("res://resources/waves/wave_%02d.tres" % (i + 1)) as WaveData
		if wave == null or wave.fast_enemy_chance != expected_fast[i] \
				or wave.ranged_enemy_chance != expected_ranged[i] or not wave.is_valid():
			waves_ok = false
	if waves_ok:
		_pass("D1 五波概率资源正确（fast 0/.1/.15/.2/.25，ranged 0/0/.05/.1/.15）")
	else:
		_fail("D1 五波概率资源异常")
	var bad := WaveData.new()
	bad.duration_seconds = 10.0
	bad.spawn_interval = 1.0
	bad.max_alive = 4
	bad.fast_enemy_chance = 0.8
	bad.ranged_enemy_chance = 0.5
	var bad2 := WaveData.new()
	bad2.duration_seconds = 10.0
	bad2.spawn_interval = 1.0
	bad2.max_alive = 4
	bad2.ranged_enemy_chance = 1.2
	var boundary := WaveData.new()
	boundary.duration_seconds = 10.0
	boundary.spawn_interval = 1.0
	boundary.max_alive = 4
	boundary.fast_enemy_chance = 0.5
	boundary.ranged_enemy_chance = 0.5
	if not bad.is_valid() and not bad2.is_valid() and boundary.is_valid():
		_pass("D2 校验：概率和>1/越界非法；和=1 边界合法")
	else:
		_fail("D2 概率校验异常")
	var in_front := SectorHitTest.circle_overlaps_sector(
		Vector2.ZERO, Vector2.RIGHT, deg_to_rad(60.0), 44.0, Vector2(40, 0), 5.0)
	var behind := SectorHitTest.circle_overlaps_sector(
		Vector2.ZERO, Vector2.RIGHT, deg_to_rad(60.0), 44.0, Vector2(-40, 0), 5.0)
	var too_far := SectorHitTest.circle_overlaps_sector(
		Vector2.ZERO, Vector2.RIGHT, deg_to_rad(60.0), 44.0, Vector2(200, 0), 5.0)
	if in_front and not behind and not too_far:
		_pass("D7 扇形几何：正前命中/身后不命中/超距不命中")
	else:
		_fail("D7 扇形几何异常")


# ---------------------------------------------------------------- 主循环

func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	if _frame % 300 == 0:
		print("[DBG] f=%d stage=%d phase=%d sf=%d" % [_frame, _stage, _phase, _stage_frame])
	match _stage:
		0:
			_setup_stage1()
		1:
			_stage1_approach()
		2:
			if _stage_frame >= 5:
				_setup_stage3()
		3:
			_stage3_target_and_fire()
		4:
			_stage4_direction()
		5:
			if _stage_frame >= 5:
				_setup_stage6()
		6:
			_stage6_hit_player()
		7:
			if _stage_frame >= 5:
				_setup_stage8()
		8:
			_stage8_hit_unit()
		9:
			if _stage_frame >= 5:
				_setup_stage10()
		10:
			_stage10_no_enemy_damage()
		11:
			if _stage_frame >= 5:
				_setup_stage12()
		12:
			_stage12_wall_block()
		13:
			if _stage_frame >= 5:
				_setup_stage14()
		14:
			_stage14_timeout()
		15:
			if _stage_frame >= 5:
				_setup_stage16()
		16:
			_stage16_shooter_death()
		17:
			if _stage_frame >= 5:
				_setup_stage18()
		18:
			_stage18_contact_close()
		19:
			if _stage_frame >= 5:
				_setup_stage20()
		20:
			_stage20_front_unit_attack()
		21:
			if _stage_frame >= 5:
				_setup_stage22()
		22:
			_stage22_ranged_unit_attack()
		23:
			if _stage_frame >= 5:
				_setup_stage24()
		24:
			_stage24_collision()
		25:
			if _stage_frame >= 5:
				_run_spawner_asserts()
				_setup_stage26()
		26:
			_stage26_pause_cooldown()
		27:
			if _stage_frame >= 5:
				_setup_stage28()
		28:
			_stage28_projectile_freeze()
		29:
			if _stage_frame >= 5:
				_setup_stage30()
		30:
			_stage30_intermission()
		31:
			if _stage_frame == 1:
				_phase = 0
			_stage31_stopped()
		32:
			if _stage_frame == 1:
				_phase = 0
			if _stage_frame >= 5:
				_stage32_death_exp()
		33:
			_report_and_finish()


# ---------------------------------------------------------------- 夹具工具

func _reset_fixture() -> void:
	if _container != null and is_instance_valid(_container):
		_container.queue_free()
	if _proj_container != null and is_instance_valid(_proj_container):
		# 先即时移出组再延迟释放：控制器经 projectile_container 组查找
		# 容器，queue_free 是帧末生效——不先移出会让新弹丸进旧容器。
		_proj_container.remove_from_group("projectile_container")
		_proj_container.queue_free()
	if _player != null and is_instance_valid(_player):
		_player.queue_free()
	if _b_target != null and is_instance_valid(_b_target):
		_b_target.queue_free()
	if _b_fighter != null and is_instance_valid(_b_fighter):
		_b_fighter.queue_free()
	if _b_wall != null and is_instance_valid(_b_wall):
		_b_wall.queue_free()
	if _b_unit != null and is_instance_valid(_b_unit):
		_b_unit.queue_free()
	_b_enemy = null
	_b_other = null
	_b_target = null
	_b_fighter = null
	_b_wall = null
	_b_unit = null
	_b_fire_snap_reset()
	_container = EnemyContainer.new()
	root.add_child(_container)
	_proj_container = Node2D.new()
	_proj_container.add_to_group("projectile_container")
	root.add_child(_proj_container)


func _b_fire_snap_reset() -> void:
	_b_dist_snap = -1.0
	_b_proj_snap = Vector2.INF
	_b_hp_snap = -1.0
	_b_last_proj_count = -1
	_phase = 0


func _spawn_ranged(pos: Vector2, data: EnemyData, target: Node2D) -> Enemy:
	var enemy := _ranged_scene.instantiate() as Enemy
	enemy.initialize(data, target)
	enemy.position = pos
	_container.add_child(enemy)
	return enemy


func _dup_data(interval: float) -> EnemyData:
	var dup := _ranged_data.duplicate() as EnemyData
	dup.ranged_attack_interval = interval
	return dup


func _spawn_player(pos: Vector2, disable_attack: bool) -> OperatorPlayer:
	_player = _player_scene.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = pos
	if disable_attack:
		_player.get_auto_attack().set_enabled(false)
	return _player


func _proj_count() -> int:
	if _proj_container == null or not is_instance_valid(_proj_container):
		return 0
	return _proj_container.get_child_count()


# ---------------------------------------------------------------- B 组

## 阶段 1：B1 超射程接近 + B2 射程内停止（正式数据 28 速 / 180 射程）。
func _setup_stage1() -> void:
	_reset_fixture()
	_b_target = DummyTarget.new()
	_b_target.position = Vector2(400, 300)
	root.add_child(_b_target)
	_b_enemy = _spawn_ranged(Vector2(640, 300), _ranged_data, _b_target)
	_stage = 1


func _stage1_approach() -> void:
	var dist := _b_enemy.global_position.distance_to(_b_target.global_position)
	if _b_dist_snap < 0.0:
		if dist <= RANGED_RANGE + 1.0:
			if dist < 240.0:
				_pass("B1 超射程时正常接近（240 → %.0f）" % dist)
			else:
				_fail("B1 接近异常（dist=%.0f）" % dist)
			_b_dist_snap = dist
			_stage_frame = 0
		elif _stage_frame > 700:
			_fail("B1 未在限时内进入射程（dist=%.0f）" % dist)
			_advance_to(2)
		return
	if _frame - _phase_start < 60:
		return
	if absf(dist - _b_dist_snap) < 4.0 and dist <= RANGED_RANGE + 1.0:
		_pass("B2 进入射程后停止主动接近（60 帧 dist=%.0f 保持）" % dist)
	else:
		_fail("B2 射程内仍移动（snap=%.1f now=%.1f）" % [_b_dist_snap, dist])
	_advance_to(2)


## 阶段 3：B3 动态索敌选择 combat_targets 最近目标，并等待射程内发射。
func _setup_stage3() -> void:
	_reset_fixture()
	_player = _spawn_player(Vector2(400, 300), true)
	_b_fighter = DummyFighter.new()
	_b_fighter.position = Vector2(500, 300)
	root.add_child(_b_fighter)
	_b_fighter.add_to_group("combat_targets")
	# 初始目标=玩家（200px），fighter 在 100px → 重评估后应切换。
	_b_enemy = _spawn_ranged(Vector2(600, 300), _dup_data(5.0), _player)
	_stage = 3


func _stage3_target_and_fire() -> void:
	if _b_enemy.get_target() != _b_fighter:
		if _stage_frame > 120:
			_fail("B3 未选择最近有效目标")
			_advance_to(4)
		return
	if _phase == 0:
		_pass("B3 动态索敌选择 combat_targets 最近目标（100px fighter）")
		_phase = 1
		_b_last_proj_count = _proj_count()
		if _b_last_proj_count > 0:
			# 竞态防护：控制器与宿主同帧处理（父先子后），目标切换当帧
			# 就可能完成发射——弹丸已存在时直接进入方向观测。
			_b_proj_snap = (_proj_container.get_child(0) as Node2D).global_position
			_advance_to(4)
		return
	# 等待发射（enemy 与 fighter 距离 100px ≤ 180，冷却 0 → 首帧即射）。
	var count := _proj_count()
	if _phase == 1 and count > _b_last_proj_count:
		_pass("B4 前置：射程内自动发射弹丸")
		_b_proj_snap = (_proj_container.get_child(0) as Node2D).global_position
		_advance_to(4)
	elif _phase == 1 and _stage_frame > 180:
		_fail("B4 前置：射程内未发射弹丸")
		_advance_to(4)


## 阶段 4：B4 直线飞行 + B5 不追踪。
## 发射后 20 帧采样（沿 -x 直线，y 不变）；随后目标瞬移侧向，
## 再飞 10 帧采样（弹丸 40 帧命中战斗体，窗口必须在其之前）。
func _stage4_direction() -> void:
	if _proj_container.get_child_count() == 0:
		_fail("B4 弹丸在观测前销毁（异常）")
		_advance_to(5)
		return
	var projectile := _proj_container.get_child(0) as Node2D
	if _phase == 0:
		if _stage_frame < 20:
			return
		var pos := projectile.global_position
		if absf(pos.y - _b_proj_snap.y) < 1.0 and pos.x < _b_proj_snap.x:
			_pass("B4 弹丸按发射瞬间方向直线飞行（y 保持 %.1f）" % pos.y)
		else:
			_fail("B4 弹丸方向异常（snap=%s now=%s）"
				% [str(_b_proj_snap), str(pos)])
		# 目标（战斗体）瞬移侧向，进入 B5 观测段。
		_b_fighter.position = Vector2(_b_fighter.position.x, _b_fighter.position.y + 120.0)
		_b_proj_snap = pos
		_phase = 1
		_stage_frame = 0
		return
	# phase 1：再飞 10 帧（25px）——弹丸不追踪，仍沿原方向。
	if _stage_frame < 10:
		return
	var pos2 := projectile.global_position
	var moved_x := _b_proj_snap.x - pos2.x
	if absf(pos2.y - _b_proj_snap.y) < 1.0 and moved_x > 15.0 and moved_x < 35.0:
		_pass("B5 弹丸不自动追踪（目标移位后仍直线前进 %.0fpx）" % moved_x)
	else:
		_fail("B5 弹丸疑似追踪或速度异常（snap=%s now=%s）"
			% [str(_b_proj_snap), str(pos2)])
	_advance_to(5)


## 阶段 6：B6 弹丸命中玩家一次（真实玩家，防御 20 → 8×100/120≈6.67）。
func _setup_stage6() -> void:
	_reset_fixture()
	_player = _spawn_player(Vector2(640, 360), true)
	_b_enemy = _spawn_ranged(Vector2(760, 360), _dup_data(5.0), _player)
	_stage = 6


func _stage6_hit_player() -> void:
	if _phase == 0:
		if _player.get_current_hp() < _player.get_max_hp():
			_b_hp_snap = _player.get_current_hp()
			var drop := _player.get_max_hp() - _b_hp_snap
			var expected := RANGED_ATTACK_DAMAGE * 100.0 / (100.0 + PLAYER_DEFENSE)
			if absf(drop - expected) < 0.01:
				_pass("B6 弹丸命中玩家一次（掉血 %.2f，统一防御公式）" % drop)
			else:
				_fail("B6 伤害异常（drop=%.2f expected=%.2f）" % [drop, expected])
			_phase = 1
			_stage_frame = 0
		elif _stage_frame > 180:
			_fail("B6 弹丸未命中玩家")
			_advance_to(7)
		return
	# 确认只结算一次：60 帧内不再掉血，弹丸已销毁。
	if _stage_frame < 60:
		return
	if is_equal_approx(_player.get_current_hp(), _b_hp_snap) and _proj_count() == 0:
		_pass("B6b 单次结算确认（弹丸消失，无重复伤害）")
	else:
		_fail("B6b 重复伤害或弹丸残留（hp=%.2f proj=%d）"
			% [_player.get_current_hp(), _proj_count()])
	_advance_to(7)


## 阶段 8：B7 弹丸命中部署单位一次（前线防御 10 → 8×100/110≈7.27；
## 单位攻击距离 100 < 敌我距离 120 → 单位不反击，伤害源唯一）。
func _setup_stage8() -> void:
	_reset_fixture()
	_b_unit = _unit_scene.instantiate() as SupportOperator
	_b_unit.setup(_front_data)
	root.add_child(_b_unit)
	_b_unit.global_position = Vector2(640, 360)
	_b_enemy = _spawn_ranged(Vector2(760, 360), _dup_data(5.0), _b_unit)
	_b_hp_snap = _b_unit.get_current_hp()
	_stage = 8


func _stage8_hit_unit() -> void:
	if _phase == 0:
		if _b_unit.get_current_hp() < _b_hp_snap:
			var drop := _b_hp_snap - _b_unit.get_current_hp()
			var expected := RANGED_ATTACK_DAMAGE * 100.0 / (100.0 + FRONT_UNIT_DEFENSE)
			if absf(drop - expected) < 0.01:
				_pass("B7 弹丸命中部署单位一次（掉血 %.2f）" % drop)
			else:
				_fail("B7 单位伤害异常（drop=%.2f expected=%.2f）" % [drop, expected])
			_phase = 1
			_stage_frame = 0
		elif _stage_frame > 180:
			_fail("B7 弹丸未命中部署单位")
			_advance_to(9)
		return
	if _stage_frame < 30:
		return
	# 只结算一次：弹丸已消失。
	if _proj_count() == 0:
		_pass("B7b 命中后弹丸销毁")
	else:
		_fail("B7b 弹丸残留（proj=%d）" % _proj_count())
	_advance_to(9)


## 阶段 10：B8 弹丸不伤害敌人（普通虫挡在弹道上，血量不变；
## 虚拟战斗体被命中 8 点）。
func _setup_stage10() -> void:
	_reset_fixture()
	_b_fighter = DummyFighter.new()
	_b_fighter.position = Vector2(760, 360)
	root.add_child(_b_fighter)
	_b_other = _normal_scene.instantiate() as Enemy
	_b_other.initialize(_normal_data, null)
	_b_other.position = Vector2(690, 360)
	_container.add_child(_b_other)
	_b_enemy = _spawn_ranged(Vector2(620, 360), _dup_data(5.0), _b_fighter)
	_b_hp_snap = _b_other.get_current_hp()
	_stage = 10


func _stage10_no_enemy_damage() -> void:
	if _phase == 0:
		if _b_fighter.hp < 100.0:
			var normal_hp := _b_other.get_current_hp()
			if absf(_b_fighter.hp - 92.0) < 0.01 and is_equal_approx(normal_hp, _b_hp_snap):
				_pass("B8 弹丸命中战斗体 8 点且不伤害敌人（普通虫 %.0f 保持）" % normal_hp)
			else:
				_fail("B8 异常（fighter=%.1f normal=%.1f）" % [_b_fighter.hp, normal_hp])
			_advance_to(11)
		elif _stage_frame > 180:
			_fail("B8 弹丸未命中战斗体（路径异常）")
			_advance_to(11)


## 阶段 12：B9 弹丸不能穿墙（墙挡在弹道中央，墙后战斗体不受伤，
## 弹丸撞墙销毁）。
func _setup_stage12() -> void:
	_reset_fixture()
	_b_fighter = DummyFighter.new()
	_b_fighter.position = Vector2(760, 360)
	root.add_child(_b_fighter)
	_b_wall = StaticBody2D.new()
	_b_wall.collision_layer = 1
	var wall_shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(8, 120)
	wall_shape.shape = rect
	_b_wall.add_child(wall_shape)
	_b_wall.position = Vector2(700, 360)
	root.add_child(_b_wall)
	_b_enemy = _spawn_ranged(Vector2(620, 360), _dup_data(5.0), _b_fighter)
	_stage = 12


func _stage12_wall_block() -> void:
	if _stage_frame < 90:
		return
	if _b_fighter.hp == 100.0 and _proj_count() == 0:
		_pass("B9 弹丸被墙阻挡销毁（墙后战斗体 HP=100 保持）")
	else:
		_fail("B9 穿墙或弹丸残留（fighter=%.1f proj=%d）"
			% [_b_fighter.hp, _proj_count()])
	_advance_to(13)


## 阶段 14：B10 弹丸超时销毁（无障碍直线飞行，寿命 2 秒）。
func _setup_stage14() -> void:
	_reset_fixture()
	_b_target = DummyTarget.new()
	_b_target.position = Vector2(760, 360)
	root.add_child(_b_target)
	_b_enemy = _spawn_ranged(Vector2(600, 360), _dup_data(5.0), _b_target)
	_b_last_proj_count = 0
	_b_dist_snap = -1.0
	_stage = 14


func _stage14_timeout() -> void:
	var elapsed := _stage_frame
	if _phase == 0:
		if _proj_count() > 0:
			_phase = 1
			_b_hp_snap = float(elapsed)  # 记录发射帧。
		elif elapsed > 180:
			_fail("B10 前置：未发射弹丸")
			_advance_to(15)
		return
	var since_fire := elapsed - int(_b_hp_snap)
	if _phase == 1 and since_fire >= 90:
		# 1.5s < 2s：弹丸应仍存活。
		if _proj_count() > 0:
			_pass("B10 前置：1.5 秒时弹丸仍在飞行")
			_phase = 2
		else:
			_fail("B10 弹丸过早消失（since_fire=%d）" % since_fire)
			_advance_to(15)
		return
	if _phase == 2 and since_fire >= 150:
		# 2.5s > 2s：弹丸应已超时销毁。
		if _proj_count() == 0:
			_pass("B10 弹丸超时自动销毁（2.5 秒时已清理）")
		else:
			_fail("B10 弹丸未超时销毁（proj=%d）" % _proj_count())
		_advance_to(15)


## 阶段 16：B11 发射者死亡后弹丸不受影响（发射 5 帧后击杀发射者，
## 弹丸继续飞行并命中战斗体——无无效引用、无提前销毁）。
func _setup_stage16() -> void:
	_reset_fixture()
	_b_fighter = DummyFighter.new()
	_b_fighter.position = Vector2(760, 360)
	root.add_child(_b_fighter)
	_b_enemy = _spawn_ranged(Vector2(620, 360), _dup_data(5.0), _b_fighter)
	_b_last_proj_count = 0
	_stage = 16


func _stage16_shooter_death() -> void:
	if _phase == 0:
		if _proj_count() > 0:
			_b_enemy.die()
			_phase = 1
			_stage_frame = 0
		elif _stage_frame > 180:
			_fail("B11 前置：未发射弹丸")
			_advance_to(17)
		return
	if _stage_frame < 80:
		return
	if _b_fighter.hp == 92.0:
		_pass("B11 发射者死亡后弹丸继续飞行并命中（无无效引用）")
	else:
		_fail("B11 弹丸随发射者异常（fighter=%.1f）" % _b_fighter.hp)
	_advance_to(17)


## 阶段 18：A5b 功能级接触伤害关闭（敌人贴着玩家 60 帧，玩家不掉血）。
## 用 ranged_attack_damage=0 的副本关闭远程模式（贴身弹丸点射会污染
## 本断言——弹丸是合法伤害源，不属于接触伤害）；副本不污染正式资源。
func _setup_stage18() -> void:
	_reset_fixture()
	_player = _spawn_player(Vector2(640, 360), true)
	var contact_only := _dup_data(2.5)
	contact_only.ranged_attack_damage = 0.0
	_b_enemy = _spawn_ranged(Vector2(646, 360), contact_only, _player)
	_b_hp_snap = _player.get_current_hp()
	_stage = 18


func _stage18_contact_close() -> void:
	if _stage_frame < 60:
		return
	if is_equal_approx(_player.get_current_hp(), _b_hp_snap) \
			and _player.get_current_hp() == _player.get_max_hp():
		_pass("A5b 贴身接触 60 帧玩家不掉血（接触伤害链完全关闭）")
	else:
		_fail("A5b 接触伤害未关闭（hp=%.2f）" % _player.get_current_hp())
	_advance_to(19)


# ---------------------------------------------------------------- D 组（功能）

## 阶段 20：D8a 前线支援单位可攻击远程敌人（敌 80px < 前线射程 100）。
func _setup_stage20() -> void:
	_reset_fixture()
	_b_unit = _unit_scene.instantiate() as SupportOperator
	_b_unit.setup(_front_data)
	# 生产链中 DeploymentController 在部署成功后激活单位；夹具直调同款接口。
	_b_unit.set_action_active(true)
	root.add_child(_b_unit)
	_b_unit.global_position = Vector2(640, 360)
	_b_enemy = _spawn_ranged(Vector2(720, 360), _ranged_data, _b_unit)
	_b_hp_snap = _b_enemy.get_current_hp()
	_stage = 20


func _stage20_front_unit_attack() -> void:
	if _stage_frame < 120:
		return
	if _b_enemy.get_current_hp() < _b_hp_snap:
		_pass("D8a 前线支援单位攻击远程敌人（%.0f → %.0f）"
			% [_b_hp_snap, _b_enemy.get_current_hp()])
	else:
		_fail("D8a 前线单位未能攻击远程敌人")
	_advance_to(21)


## 阶段 22：D8b 远程支援单位可攻击远程敌人（敌 150px < 远程射程 180）。
func _setup_stage22() -> void:
	_reset_fixture()
	_b_unit = _unit_scene.instantiate() as SupportOperator
	_b_unit.setup(_ranged_unit_data)
	_b_unit.set_action_active(true)
	root.add_child(_b_unit)
	_b_unit.global_position = Vector2(640, 360)
	_b_enemy = _spawn_ranged(Vector2(790, 360), _ranged_data, _b_unit)
	_b_hp_snap = _b_enemy.get_current_hp()
	_stage = 22


func _stage22_ranged_unit_attack() -> void:
	# 远程单位攻击间隔 2.0s：初始冷却若为满值，首击在第 120 帧——
	# 采样窗口放宽到 150 帧覆盖首击边界。
	if _stage_frame < 150:
		return
	if _b_enemy.get_current_hp() < _b_hp_snap:
		_pass("D8b 远程支援单位攻击远程敌人（%.0f → %.0f）"
			% [_b_hp_snap, _b_enemy.get_current_hp()])
	else:
		_fail("D8b 远程单位未能攻击远程敌人")
	_advance_to(23)


## 阶段 24：D9b 敌群物理碰撞（远程虫与普通虫部分重叠摆位 →
## 物理 recovery 分离，保持最小间距）。
## 注意：本阶段不走 _reset_fixture（避免重叠摆位被夹具容器干扰），
## 但必须显式清理 B 组遗留单位——残留单位会驻留在 combat_targets
## 组并挡住世界夹具的弹丸（曾导致 C4b 假失败）。
func _setup_stage24() -> void:
	if _container != null and is_instance_valid(_container):
		_container.queue_free()
	if _proj_container != null and is_instance_valid(_proj_container):
		_proj_container.remove_from_group("projectile_container")
		_proj_container.queue_free()
	if _b_unit != null and is_instance_valid(_b_unit):
		_b_unit.queue_free()
	_b_unit = null
	_b_fire_snap_reset()
	_e_container = EnemyContainer.new()
	root.add_child(_e_container)
	_e_ranged = _ranged_scene.instantiate() as Enemy
	_e_ranged.initialize(_ranged_data, null)
	_e_ranged.position = Vector2(640, 360)
	_e_container.add_child(_e_ranged)
	_e_normal = _normal_scene.instantiate() as Enemy
	_e_normal.initialize(_normal_data, null)
	_e_normal.position = Vector2(644, 360)
	_e_container.add_child(_e_normal)
	_stage = 24


func _stage24_collision() -> void:
	if _stage_frame < 60:
		return
	var dist := _e_ranged.global_position.distance_to(_e_normal.global_position)
	if dist >= 9.5:
		_pass("D9b 敌群物理碰撞正常（重叠摆位后分离至 %.1fpx）" % dist)
	else:
		_fail("D9b 敌人完全重叠或分离失败（dist=%.1f）" % dist)
	if _e_container != null and is_instance_valid(_e_container):
		_e_container.queue_free()
	_e_container = null
	_advance_to(25)


# ---------------------------------------------------------------- D 组（spawner RNG，同步）

## 阶段 25 前置：D3 三路抽取 / D4 RNG 消耗 / D5 精英不受影响 / D6 max_alive。
func _run_spawner_asserts() -> void:
	var target := DummyTarget.new()
	target.position = Vector2(400, 300)
	root.add_child(target)

	# D3：固定种子 RNG，ranged=0.3 / fast=0.3，40 次刷怪三类型全出现。
	var container3 := EnemyContainer.new()
	root.add_child(container3)
	var spawner3 := EnemySpawner.new()
	root.add_child(spawner3)
	spawner3.enemy_scene = _normal_scene
	spawner3.enemy_data = _normal_data
	spawner3.fast_enemy_scene = _fast_scene
	spawner3.fast_enemy_data = _fast_data
	spawner3.ranged_enemy_scene = _ranged_scene
	spawner3.ranged_enemy_data = _ranged_data
	spawner3.initialize(target, container3, Rect2(0, 0, 1280, 720))
	var rng3 := RandomNumberGenerator.new()
	rng3.seed = TEST_SEED
	spawner3.set_test_rng(rng3)
	spawner3.set_wave_parameters(0.4, 48, 0.3, 0.3)
	for _i: int in 40:
		spawner3._on_spawn_timer_timeout()
	var normal_count := 0
	var fast_count := 0
	var ranged_count := 0
	for child: Node in container3.get_children():
		var enemy := child as Enemy
		if enemy == null:
			continue
		match enemy.get_experience_value():
			1: normal_count += 1
			2: fast_count += 1
			3: ranged_count += 1
	if normal_count >= 2 and fast_count >= 2 and ranged_count >= 2 \
			and container3.get_enemy_count() == 24:
		_pass("D3 固定 RNG 三路抽取（normal=%d fast=%d ranged=%d，cap=24）"
			% [normal_count, fast_count, ranged_count])
	else:
		_fail("D3 抽取异常（normal=%d fast=%d ranged=%d count=%d）"
			% [normal_count, fast_count, ranged_count, container3.get_enemy_count()])
	container3.queue_free()
	spawner3.queue_free()

	# D4：两种概率均为 0 → 选择不消耗 RNG；仅 fast>0（E1 语义）→ 消耗一次。
	# 用无目标 spawner 隔离：_pick_spawn_position 在目标缺失时提前返回，
	# 不消耗位置采样随机数 → 回调的 RNG 消耗只来自概率抽取本身。
	var container4 := EnemyContainer.new()
	root.add_child(container4)
	var spawner4 := EnemySpawner.new()
	root.add_child(spawner4)
	spawner4.enemy_scene = _normal_scene
	spawner4.enemy_data = _normal_data
	spawner4.fast_enemy_scene = _fast_scene
	spawner4.fast_enemy_data = _fast_data
	spawner4.ranged_enemy_scene = _ranged_scene
	spawner4.ranged_enemy_data = _ranged_data
	spawner4.initialize(null, container4, Rect2(0, 0, 1280, 720))
	var rng4 := RandomNumberGenerator.new()
	rng4.seed = TEST_SEED
	spawner4.set_test_rng(rng4)
	spawner4.set_wave_parameters(0.4, 48, 0.0, 0.0)
	var state_before := rng4.state
	spawner4._on_spawn_timer_timeout()
	var no_consume := rng4.state == state_before
	rng4.seed = TEST_SEED
	spawner4.set_wave_parameters(0.4, 48, 0.3, 0.3)
	state_before = rng4.state
	spawner4._on_spawn_timer_timeout()
	var after_both := rng4.state
	# 参照系：同种子下恰好一次 randf() 的状态——证明抽取恰好消耗 1 次。
	var reference := RandomNumberGenerator.new()
	reference.seed = TEST_SEED
	reference.randf()
	var exactly_one := after_both == reference.state
	if no_consume and exactly_one:
		_pass("D4 概率 0 不消耗 RNG；概率>0 恰好消耗 1 次（E1 随机流兼容）")
	else:
		_fail("D4 RNG 消耗异常（zero=%s exactly_one=%s）"
			% [str(no_consume), str(exactly_one)])
	container4.queue_free()
	spawner4.queue_free()

	# D5：精英生成不受概率影响（概率拉满仍精确生成精英）。
	var container5 := EnemyContainer.new()
	root.add_child(container5)
	var spawner5 := EnemySpawner.new()
	root.add_child(spawner5)
	spawner5.initialize(target, container5, Rect2(0, 0, 1280, 720))
	var rng5 := RandomNumberGenerator.new()
	rng5.seed = TEST_SEED
	spawner5.set_test_rng(rng5)
	spawner5.set_wave_parameters(0.4, 48, 0.9, 0.1)
	var elite_ok := spawner5.try_spawn_one_of(_elite_scene, _elite_data)
	var is_elite := false
	if elite_ok and container5.get_child_count() == 1:
		var elite := container5.get_child(0) as Enemy
		is_elite = elite != null and elite.get_experience_value() == 5
	if elite_ok and is_elite:
		_pass("D5 精英生成不受普通概率影响（入口直调精确生成）")
	else:
		_fail("D5 精英生成异常（ok=%s elite=%s）" % [str(elite_ok), str(is_elite)])
	container5.queue_free()
	spawner5.queue_free()

	# D6：max_alive 名额两类型共用且不突破。
	var container6 := EnemyContainer.new()
	root.add_child(container6)
	var spawner6 := EnemySpawner.new()
	root.add_child(spawner6)
	spawner6.enemy_scene = _normal_scene
	spawner6.enemy_data = _normal_data
	spawner6.fast_enemy_scene = _fast_scene
	spawner6.fast_enemy_data = _fast_data
	spawner6.ranged_enemy_scene = _ranged_scene
	spawner6.ranged_enemy_data = _ranged_data
	spawner6.initialize(target, container6, Rect2(0, 0, 1280, 720))
	var rng6 := RandomNumberGenerator.new()
	rng6.seed = TEST_SEED
	spawner6.set_test_rng(rng6)
	spawner6.set_wave_parameters(0.4, 2, 0.3, 0.3)
	for _i: int in 5:
		spawner6._on_spawn_timer_timeout()
	if container6.get_enemy_count() == 2:
		_pass("D6 max_alive 名额不突破（cap=2，5 次请求 count=2）")
	else:
		_fail("D6 名额异常（count=%d）" % container6.get_enemy_count())
	container6.queue_free()
	spawner6.queue_free()
	target.queue_free()


# ---------------------------------------------------------------- C 组（GameWorld 集成）

func _make_wave(number: int, duration: float) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = 30.0
	wave.max_alive = 1
	return wave


## 构造 GameWorld 集成夹具（E1 同款）：waves 在 add_child 前注入；
## 玩家死亡 → stop_run（真实失败链）；敌人死亡 → 生产经验结算链。
func _build_world(waves: Array[WaveData]) -> GameWorld:
	var world := (load("res://scenes/game/game_world.tscn") as PackedScene) \
		.instantiate() as GameWorld
	var wm := world.get_node("WaveManager") as WaveManager
	wm.waves = waves
	wm.intermission_seconds = 2.0
	var p := _player_scene.instantiate() as OperatorPlayer
	p.initialize(_fang_data)
	world.get_node("Operators").add_child(p)
	p.died.connect(func() -> void: world.stop_run())
	root.add_child(world)
	p.global_position = Vector2(640, 360)
	p.get_auto_attack().set_enabled(false)
	return world


func _c_proj_count() -> int:
	var container := _c_world.get_node("ProjectileContainer") as Node2D
	return container.get_child_count()


func _c_track_fire() -> bool:
	var count := _c_proj_count()
	var fired := _c_last_count >= 0 and count > _c_last_count
	_c_last_count = count
	return fired


## 阶段 26：C1 暂停冻结攻击冷却 + C4 恢复后继续剩余冷却。
## 敌人冷却 1.0s（副本）；发射后 24 帧（0.4s）暂停 90 帧（1.5s），
## 冻结期不发射；恢复后 ≤45 帧内发射（剩余 0.6s 冷却继续）。
func _setup_stage26() -> void:
	# 让出 projectile_container 组：world 自带 ProjectileContainer，
	# 必须保证它是组内唯一成员（发射容器确定性）。
	if _proj_container != null and is_instance_valid(_proj_container):
		_proj_container.remove_from_group("projectile_container")
		_proj_container.queue_free()
		_proj_container = null
	var waves: Array[WaveData] = [_make_wave(1, 60.0)]
	_c_world = _build_world(waves)
	_c_wm = _c_world.get_wave_manager()
	_c_player = _c_world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_c_enemy = _ranged_scene.instantiate() as Enemy
	_c_enemy.initialize(_dup_data(1.0), _c_player)
	_c_enemy.position = Vector2(760, 360)
	_c_world.get_node("EnemyContainer").add_child(_c_enemy)
	_c_enemy.died.connect(
		func(e: Enemy) -> void: _c_world._spawn_experience_orb(e))
	_c_last_count = _c_proj_count()
	_c_fire_frame = -1
	_phase = 0
	_stage = 26


func _stage26_pause_cooldown() -> void:
	match _phase:
		0:
			if _c_track_fire():
				_c_fire_frame = _stage_frame
				_phase = 1
			elif _stage_frame > 180:
				_fail("C1 前置：行动激活期未发射")
				_advance_to(27)
		1:
			if _stage_frame - _c_fire_frame >= 24:
				_c_world.set_action_active(false)
				_c_count_at_pause = _c_proj_count()
				_c_hp_snap = _c_player.get_current_hp()
				_phase = 2
				_phase_start = _frame
		2:
			# 暂停 90 帧（1.5s > 冷却 1.0s）：无新发射、无伤害。
			if _frame - _phase_start < 90:
				return
			if _c_proj_count() == _c_count_at_pause \
					and is_equal_approx(_c_player.get_current_hp(), _c_hp_snap):
				_pass("C1 暂停冻结攻击冷却与弹丸（90 帧 0 发射 0 伤害）")
			else:
				_fail("C1 暂停期异常（count=%d/%d hp=%.2f/%.2f）"
					% [_c_proj_count(), _c_count_at_pause,
					_c_player.get_current_hp(), _c_hp_snap])
			_c_world.set_action_active(true)
			_c_last_count = _c_proj_count()
			_phase = 3
			_phase_start = _frame
		3:
			# 恢复后 ≤60 帧：剩余冷却（0.6s=36 帧）继续 → 新发射。
			if _frame - _phase_start > 60:
				_fail("C4 恢复后未在剩余冷却内发射")
				_advance_to(27)
				return
			if _c_track_fire():
				_pass("C4 恢复后继续剩余冷却并发射（%d 帧后）" % (_frame - _phase_start))
				_advance_to(27)


## 阶段 28：C2 暂停冻结弹丸 + C3 暂停期间不伤害 + 恢复后继续飞行命中。
func _setup_stage28() -> void:
	_c_last_count = _c_proj_count()
	_c_fire_frame = -1
	_phase = 0
	_stage = 28


func _stage28_projectile_freeze() -> void:
	match _phase:
		0:
			if _c_track_fire():
				_c_fire_frame = _stage_frame
				_phase = 1
			elif _stage_frame > 180:
				_fail("C2 前置：未等到发射")
				_advance_to(29)
		1:
			if _stage_frame - _c_fire_frame >= 20:
				_c_world.set_action_active(false)
				var container := _c_world.get_node("ProjectileContainer") as Node2D
				if container.get_child_count() == 0:
					_fail("C2 前置：发射瞬刻弹丸已消失")
					_advance_to(29)
					return
				_c_proj_snap = (container.get_child(0) as Node2D).global_position
				_c_hp_snap = _c_player.get_current_hp()
				_phase = 2
				_phase_start = _frame
		2:
			if _frame - _phase_start < 90:
				return
			var container := _c_world.get_node("ProjectileContainer") as Node2D
			var frozen := container.get_child_count() > 0 \
				and (container.get_child(0) as Node2D).global_position == _c_proj_snap
			var no_damage := is_equal_approx(_c_player.get_current_hp(), _c_hp_snap)
			if frozen and no_damage:
				_pass("C2/C3 暂停冻结弹丸（位置/寿命静止）且不造成伤害")
			else:
				_fail("C2/C3 暂停期弹丸异常（frozen=%s no_damage=%s）"
					% [str(frozen), str(no_damage)])
			_c_world.set_action_active(true)
			_phase = 3
			_phase_start = _frame
		3:
			# 恢复后弹丸继续飞行并命中（弹道剩余 ~100px ≈ 40 帧）。
			if _frame - _phase_start > 70:
				_fail("C4b 恢复后弹丸未继续命中")
				_advance_to(29)
				return
			if _c_player.get_current_hp() < _c_hp_snap:
				_pass("C4b 恢复后现有弹丸继续飞行并命中（掉血 %.2f）"
					% (_c_hp_snap - _c_player.get_current_hp()))
				_advance_to(29)


## 阶段 30：C5 INTERMISSION 正常移动 + 正常攻击（两波短夹具，
## 第 1 波 1s → 波间 2s → 第 2 波）。
func _setup_stage30() -> void:
	# 复用 world 已完成 C1/C2 断言；新建独立 world 验证波间语义。
	_c_world.queue_free()
	var waves2: Array[WaveData] = [_make_wave(1, 1.0), _make_wave(2, 60.0)]
	_c_world = _build_world(waves2)
	_c_wm = _c_world.get_wave_manager()
	_c_player = _c_world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_c_enemy = _ranged_scene.instantiate() as Enemy
	_c_enemy.initialize(_ranged_data, _c_player)
	_c_enemy.position = Vector2(890, 360)
	_c_world.get_node("EnemyContainer").add_child(_c_enemy)
	_c_enemy.died.connect(
		func(e: Enemy) -> void: _c_world._spawn_experience_orb(e))
	_c_last_count = _c_proj_count()
	_c_dist_start = -1.0
	_c_fire_in_inter = false
	_phase = 0
	_stage = 30


func _stage30_intermission() -> void:
	var state := _c_wm.get_state()
	if state == WaveManager.State.INTERMISSION:
		if _phase == 0:
			_phase = 1
			_c_dist_start = _c_enemy.global_position.distance_to(
				_c_player.global_position)
			# 进入波间时重置发射观测基线（排除世界切换帧的杂散弹丸）。
			_c_last_count = _c_proj_count()
		if _c_track_fire():
			_c_fire_in_inter = true
		return
	if _phase == 1 and state == WaveManager.State.ACTIVE:
		var dist_end := _c_enemy.global_position.distance_to(
			_c_player.global_position)
		if dist_end < _c_dist_start and _c_fire_in_inter:
			_pass("C5 波间正常移动（%.0f→%.0f）且正常发射弹丸"
				% [_c_dist_start, dist_end])
		else:
			_fail("C5 波间异常（moved=%s fired=%s）"
				% [str(dist_end < _c_dist_start), str(_c_fire_in_inter)])
		_advance_to(31)
	elif _stage_frame > 900:
		_fail("C5 未在限时内进入波间（state=%s）" % str(state))
		_advance_to(31)


## 阶段 31：C6 STOPPED 不再攻击、现有弹丸冻结不伤害（真实终止链：
## set_action_active(false) → stop_run，与 main.gd 死亡链同序）。
func _stage31_stopped() -> void:
	if _phase == 0:
		_c_world.set_action_active(false)
		_c_wm.stop_run()
		if _c_wm.get_state() == WaveManager.State.STOPPED:
			_pass("C6a 终止链进入 STOPPED")
		else:
			_fail("C6a 终止状态异常（%s）" % str(_c_wm.get_state()))
		_c_count_at_pause = _c_proj_count()
		_c_hp_snap = _c_player.get_current_hp()
		_phase = 1
		_phase_start = _frame
		return
	if _frame - _phase_start < 90:
		return
	if _c_proj_count() == _c_count_at_pause \
			and is_equal_approx(_c_player.get_current_hp(), _c_hp_snap):
		_pass("C6b STOPPED 后 90 帧 0 发射 0 伤害（现有弹丸冻结）")
	else:
		_fail("C6b 终止后仍行动（count=%d/%d hp=%.2f/%.2f）"
			% [_c_proj_count(), _c_count_at_pause,
			_c_player.get_current_hp(), _c_hp_snap])
	_advance_to(32)


## 阶段 32：C7 死亡同帧注销 + C8 死亡只掉落一次 3 点经验 + 拾取入账。
func _stage32_death_exp() -> void:
	match _phase:
		0:
			var container := _c_world.get_node("EnemyContainer") as EnemyContainer
			var before := container.get_enemy_count()
			_c_enemy.take_damage(99.0)
			var after := container.get_enemy_count()
			if before == 1 and after == 0:
				_pass("C7 死亡同帧从存活计数注销（1 → 0）")
			else:
				_fail("C7 计数注销异常（before=%d after=%d）" % [before, after])
			_phase = 1
			_phase_start = _frame
		1:
			var expc := _c_world.get_node("ExperienceContainer") as Node2D
			if expc.get_child_count() == 1:
				var orb := expc.get_child(0) as ExperienceOrb
				if orb != null and orb.experience_amount == RANGED_EXP:
					_pass("C8a 死亡只掉落一次经验（orb×1，amount=3）")
				else:
					_fail("C8a 经验数量异常（amount=%s）"
						% [str(orb.experience_amount) if orb != null else "null"])
				var xp_before: int = _c_player.get_experience_manager().current_experience
				var collected: bool = orb.try_collect(_c_player)
				var xp_after: int = _c_player.get_experience_manager().current_experience
				if collected and xp_before == 0 and xp_after == RANGED_EXP:
					_pass("C8b 拾取后获得 3 点经验（xp 0 → 3）")
				else:
					_fail("C8b 拾取异常（collected=%s xp=%d→%d）"
						% [str(collected), xp_before, xp_after])
				_advance_to(33)
			elif _frame - _phase_start > 30:
				_fail("C8 经验掉落异常（orb=%d）" % expc.get_child_count())
				_advance_to(33)


func _advance_to(next: int) -> void:
	_stage = next
	_stage_frame = 0


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2E2][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2E2][FAIL] ", message)


func _report_and_finish() -> void:
	print("[P2E2] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	print("[P2E2] 全部通过" if _fail_count == 0 else "[P2E2] 存在失败项")
	_finish_started = true
	quit(0 if _fail_count == 0 else 1)
