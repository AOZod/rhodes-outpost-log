extends SceneTree
## P2-E3 敌人组合与波次节奏优化 — 波次配置与概率抽取专项验证。
##
## 任务书第六节的 10 项验证（全同步，无异步阶段）：
##   1/2. 五波配置字段与特殊敌人概率逐项核对（A1-A5）。
##   3.   概率总和合法：[0,1] 区间 + 和 ≤ 1（A6-A9）。
##   4.   第 1 波不生成快速/远程（结构：概率 0 分支不可达 + 行为：固定种子零特殊）（B1）。
##   5.   第 2 波不生成远程（行为：固定种子零远程）（B2）。
##   6.   第 3-5 波按配置生成三种普通敌人（行为：固定种子三类型齐现）（B3-B5）。
##   7.   概率 0 不消耗随机数（RNG 状态快照，无目标 spawner 隔离位置采样）（B1a）。
##   8.   一次生成只产生一种普通敌人类型（每次尝试计数增量 ≤1 且新敌类型唯一）（B6）。
##   9.   普通与精英共享存活上限（cap=2：2 精英占满后普通被拒）（B7）。
##   10.  暂停/恢复/波次切换回归——由本轮直接关联回归套件
##        （p2d1_waves / p2d1_spawn_pause / p2e2 C 组）承担，不在本套件重复。
##
## 运行：--headless --fixed-fps 60 -s tests/smoke_test_p2e3_wave_composition.gd
## 固定种子下所有行为断言均为确定性结果（无时序抖动面）。

const TEST_SEED: int = 20261120
const ATTEMPTS_CAP_PROBE: int = 60

## 任务书第三节：五波基础参数（时长 / 生成间隔 / 存活上限 / 精英数）。
const EXPECTED_DURATION: float = 60.0
const EXPECTED_INTERVALS: Array[float] = [2.0, 1.8, 1.6, 1.4, 1.2]
const EXPECTED_MAX_ALIVE: Array[int] = [8, 12, 16, 20, 24]
const EXPECTED_ELITE_COUNT: Array[int] = [0, 0, 1, 1, 1]
## 任务书第三节：特殊敌人概率（快速 / 远程）。
const EXPECTED_FAST: Array[float] = [0.0, 0.1, 0.15, 0.2, 0.25]
const EXPECTED_RANGED: Array[float] = [0.0, 0.0, 0.05, 0.1, 0.15]

var _pass_count: int = 0
var _fail_count: int = 0

var _normal_scene: PackedScene
var _normal_data: EnemyData
var _fast_scene: PackedScene
var _fast_data: EnemyData
var _ranged_scene: PackedScene
var _ranged_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData


class DummyTarget extends Node2D:
	pass


## _initialize 阶段 root 尚未入树（节点 add_child 不触发 _enter_tree，
## Enemy 组注册与容器计数全部失效——实测确认），因此全部断言延迟到
## 首个物理帧信号执行（项目既有套件约定 physics_frame.connect）：此时
## 树已就绪，与 p2e2 分段夹具同语义。全同步逻辑，一帧内完成并退出。
var _executed: bool = false


func _initialize() -> void:
	physics_frame.connect(_run_once)


func _run_once() -> void:
	if _executed:
		return
	_executed = true
	physics_frame.disconnect(_run_once)
	_load_resources()
	_config_asserts()
	_spawner_asserts()
	var total := _pass_count + _fail_count
	print("[P2E3] 测试结束：PASS=%d FAIL=%d 总断言=%d"
		% [_pass_count, _fail_count, total])
	print("[P2E3] 全部通过" if _fail_count == 0 else "[P2E3] 存在失败项")
	quit(0 if _fail_count == 0 else 1)


func _pass(msg: String) -> void:
	_pass_count += 1
	print("[P2E3][PASS] %s" % msg)


func _fail(msg: String) -> void:
	_fail_count += 1
	printerr("[P2E3][FAIL] %s" % msg)


func _load_resources() -> void:
	_normal_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_normal_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_fast_scene = load("res://scenes/enemies/fast_originium_slug.tscn") as PackedScene
	_fast_data = load("res://data/enemies/fast_originium_slug.tres") as EnemyData
	_ranged_scene = load("res://scenes/enemies/ranged_originium_slug.tscn") as PackedScene
	_ranged_data = load("res://data/enemies/ranged_originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData


# ---------------------------------------------------------------- A 组：配置

## 五波资源逐字段核对 + 概率合法性 + 校验边界（任务书六-1/2/3）。
func _config_asserts() -> void:
	var waves: Array[WaveData] = []
	var fields_ok := true
	for i: int in 5:
		var wave := load("res://resources/waves/wave_%02d.tres" % (i + 1)) as WaveData
		waves.append(wave)
		if wave == null:
			fields_ok = false
			continue
		if wave.wave_number != i + 1 \
				or wave.duration_seconds != EXPECTED_DURATION \
				or wave.spawn_interval != EXPECTED_INTERVALS[i] \
				or wave.max_alive != EXPECTED_MAX_ALIVE[i] \
				or wave.elite_count_on_start != EXPECTED_ELITE_COUNT[i] \
				or wave.fast_enemy_chance != EXPECTED_FAST[i] \
				or wave.ranged_enemy_chance != EXPECTED_RANGED[i]:
			fields_ok = false
			printerr("[P2E3]  wave_%02d 字段偏差: interval=%s max_alive=%d elite=%d fast=%s ranged=%s"
				% [i + 1, str(wave.spawn_interval), wave.max_alive,
				wave.elite_count_on_start, str(wave.fast_enemy_chance),
				str(wave.ranged_enemy_chance)])
	if fields_ok:
		_pass("A1-A5 五波基础参数与概率表逐字段一致（60s / 2.0-1.2s / 8-24 / 精英 3-5 波各 1 / fast 0-.25 / ranged 0-.15）")
	else:
		_fail("A1-A5 五波配置与任务书不一致")

	var elite_cfg_ok := true
	for i: int in 5:
		if EXPECTED_ELITE_COUNT[i] == 0:
			if waves[i].elite_enemy_scene != null or waves[i].elite_enemy_data != null:
				elite_cfg_ok = false
		else:
			if waves[i].elite_enemy_scene == null \
					or not waves[i].elite_enemy_scene.can_instantiate() \
					or waves[i].elite_enemy_data == null:
				elite_cfg_ok = false
	if elite_cfg_ok and _elite_data.max_hp == 120.0:
		_pass("A10 精英配置：3-5 波场景/数据齐备，重甲数据未污染（HP=120）")
	else:
		_fail("A10 精英配置异常")

	var validity := true
	for i: int in 5:
		if not waves[i].is_valid():
			validity = false
	# 六-3：显式和与区间检查（is_valid 之外单独断言，任务书要求逐项可见）。
	var sums_ok := true
	for i: int in 5:
		if waves[i].fast_enemy_chance < 0.0 or waves[i].ranged_enemy_chance < 0.0:
			sums_ok = false
		if waves[i].fast_enemy_chance + waves[i].ranged_enemy_chance > 1.0:
			sums_ok = false
	if validity and sums_ok:
		_pass("A6/A7 五波全部 is_valid 且概率非负、三路概率之和 ≤ 1")
	else:
		_fail("A6/A7 概率合法性异常")

	# 校验边界：负概率非法 / 和超过 1 非法 / 和恰为 1 合法。
	var negative_fast := WaveData.new()
	negative_fast.duration_seconds = 10.0
	negative_fast.spawn_interval = 1.0
	negative_fast.max_alive = 4
	negative_fast.fast_enemy_chance = -0.1
	var negative_ranged := WaveData.new()
	negative_ranged.duration_seconds = 10.0
	negative_ranged.spawn_interval = 1.0
	negative_ranged.max_alive = 4
	negative_ranged.ranged_enemy_chance = -0.05
	var over_sum := WaveData.new()
	over_sum.duration_seconds = 10.0
	over_sum.spawn_interval = 1.0
	over_sum.max_alive = 4
	over_sum.fast_enemy_chance = 0.6
	over_sum.ranged_enemy_chance = 0.5
	var boundary := WaveData.new()
	boundary.duration_seconds = 10.0
	boundary.spawn_interval = 1.0
	boundary.max_alive = 4
	boundary.fast_enemy_chance = 0.5
	boundary.ranged_enemy_chance = 0.5
	if not negative_fast.is_valid() and not negative_ranged.is_valid() \
			and not over_sum.is_valid() and boundary.is_valid():
		_pass("A8/A9 校验边界：负概率与和>1 非法，和=1 边界合法")
	else:
		_fail("A8/A9 校验边界异常")


# ---------------------------------------------------------------- B 组：抽取行为

func _spawner_asserts() -> void:
	var target := DummyTarget.new()
	target.position = Vector2(400, 300)
	root.add_child(target)

	# B1a（六-7）：无目标 spawner（隔离位置采样消耗），wave1 参数（0,0）——
	# 一次刷怪尝试前后 RNG 状态完全不变 → 概率 0 不消耗随机数。
	var c0 := EnemyContainer.new()
	root.add_child(c0)
	var s0 := EnemySpawner.new()
	root.add_child(s0)
	s0.enemy_scene = _normal_scene
	s0.enemy_data = _normal_data
	s0.fast_enemy_scene = _fast_scene
	s0.fast_enemy_data = _fast_data
	s0.ranged_enemy_scene = _ranged_scene
	s0.ranged_enemy_data = _ranged_data
	s0.initialize(null, c0, Rect2(0, 0, 1280, 720))
	var rng0 := RandomNumberGenerator.new()
	rng0.seed = TEST_SEED
	s0.set_test_rng(rng0)
	s0.set_wave_parameters(1.0, 24, 0.0, 0.0)
	var state_before := rng0.state
	s0._on_spawn_timer_timeout()
	if rng0.state == state_before:
		_pass("B1a 概率 0 时一次刷怪尝试不消耗随机数（RNG 状态快照不变）")
	else:
		_fail("B1a 概率 0 仍消耗随机数")
	c0.queue_free()
	s0.queue_free()

	# B1（六-4）：wave1 正式参数（fast=0, ranged=0, cap=8）——24 次尝试
	# 全部生成普通型，零快速零远程（结构性：双 0 概率下抽取分支不可达）。
	var r1 := _run_wave_batch(target, 1.0, 8, 0.0, 0.0, 24)
	# cap=8（第 1 波正式存活上限）：24 次尝试中前 8 次成功且全为普通型。
	if r1.count == 8 and r1.normal == 8 and r1.fast == 0 and r1.ranged == 0 \
			and r1.delta_ok:
		_pass("B1 第 1 波：生成全为普通型（fast=0 ranged=0，cap=8），单次尝试增量均 ≤1 且类型唯一")
	else:
		_fail("B1 第 1 波异常（count=%d normal=%d fast=%d ranged=%d delta_ok=%s）"
			% [r1.count, r1.normal, r1.fast, r1.ranged, str(r1.delta_ok)])

	# B2（六-5）：wave2 正式参数（fast=0.1, ranged=0, cap=12）——零远程，
	# 类型集合 ⊆ {普通, 快速}。
	var r2 := _run_wave_batch(target, 1.8, 12, 0.1, 0.0, 24)
	if r2.ranged == 0 and r2.normal >= 0 and r2.fast >= 0 \
			and r2.normal + r2.fast == r2.count and r2.delta_ok:
		_pass("B2 第 2 波：零远程（normal=%d fast=%d，无第三类型）"
			% [r2.normal, r2.fast])
	else:
		_fail("B2 第 2 波异常（ranged=%d normal=%d fast=%d count=%d）"
			% [r2.ranged, r2.normal, r2.fast, r2.count])

	# B3-B5（六-6）：wave3/4/5 正式参数——固定种子下三种普通敌人齐现。
	var batch_results: Array = [null, null, null]
	for w: int in 3:
		var wave_index := w + 3
		batch_results[w] = _run_wave_batch(target,
			EXPECTED_INTERVALS[wave_index - 1], EXPECTED_MAX_ALIVE[wave_index - 1],
			EXPECTED_FAST[wave_index - 1], EXPECTED_RANGED[wave_index - 1],
			ATTEMPTS_CAP_PROBE)
	for w: int in 3:
		var r: Dictionary = batch_results[w]
		var wave_index := w + 3
		if r.normal >= 1 and r.fast >= 1 and r.ranged >= 1 and r.delta_ok:
			_pass("B%d 第 %d 波：三类型齐现（normal=%d fast=%d ranged=%d，cap=%d）"
				% [2 + w, wave_index, r.normal, r.fast, r.ranged,
				EXPECTED_MAX_ALIVE[wave_index - 1]])
		else:
			_fail("B%d 第 %d 波类型缺失（normal=%d fast=%d ranged=%d delta_ok=%s）"
				% [2 + w, wave_index, r.normal, r.fast, r.ranged, str(r.delta_ok)])

	# B7（六-9）：普通与精英共享存活上限——cap=2，两次精英直生后
	# 普通周期尝试被同一名额检查拒绝。
	var c9 := EnemyContainer.new()
	root.add_child(c9)
	var s9 := EnemySpawner.new()
	root.add_child(s9)
	s9.enemy_scene = _normal_scene
	s9.enemy_data = _normal_data
	s9.initialize(target, c9, Rect2(0, 0, 1280, 720))
	var rng9 := RandomNumberGenerator.new()
	rng9.seed = TEST_SEED
	s9.set_test_rng(rng9)
	s9.set_wave_parameters(1.0, 2, 0.0, 0.0)
	var elite_ok_a: bool = s9.try_spawn_one_of(_elite_scene, _elite_data)
	var elite_ok_b: bool = s9.try_spawn_one_of(_elite_scene, _elite_data)
	var count_at_cap: int = c9.get_enemy_count()
	s9._on_spawn_timer_timeout()
	var count_after_normal: int = c9.get_enemy_count()
	if elite_ok_a and elite_ok_b and count_at_cap == 2 and count_after_normal == 2:
		_pass("B7 普通/精英共享存活上限：2 精英占满 cap=2 后普通尝试被拒（count 恒 2）")
	else:
		_fail("B7 共享上限异常（a=%s b=%s at_cap=%d after=%d）"
			% [str(elite_ok_a), str(elite_ok_b), count_at_cap, count_after_normal])
	c9.queue_free()
	s9.queue_free()
	target.queue_free()


## 以指定波次参数连续执行 attempts 次普通周期刷怪回调，统计各类型数量。
## 每次尝试检查容器计数增量 ∈ {0, 1}（生成失败安全跳过也计 0），
## 新增敌人数值必须唯一对应一种类型（经验 1/2/3 ↔ 普通/快速/远程）。
## 返回 {count, normal, fast, ranged, delta_ok}。
func _run_wave_batch(target: Node2D, interval: float, cap: int,
		fast_chance: float, ranged_chance: float, attempts: int) -> Dictionary:
	var container := EnemyContainer.new()
	root.add_child(container)
	var spawner := EnemySpawner.new()
	root.add_child(spawner)
	spawner.enemy_scene = _normal_scene
	spawner.enemy_data = _normal_data
	spawner.fast_enemy_scene = _fast_scene
	spawner.fast_enemy_data = _fast_data
	spawner.ranged_enemy_scene = _ranged_scene
	spawner.ranged_enemy_data = _ranged_data
	spawner.initialize(target, container, Rect2(0, 0, 1280, 720))
	var rng := RandomNumberGenerator.new()
	rng.seed = TEST_SEED + int(fast_chance * 1000.0) * 7 + int(ranged_chance * 1000.0) * 13
	spawner.set_test_rng(rng)
	spawner.set_wave_parameters(interval, cap, fast_chance, ranged_chance)

	var normal := 0
	var fast := 0
	var ranged := 0
	var delta_ok := true
	for _i: int in attempts:
		var before: int = container.get_enemy_count()
		spawner._on_spawn_timer_timeout()
		var after: int = container.get_enemy_count()
		if after - before > 1:
			delta_ok = false
		if after > before:
			var enemy := container.get_child(after - 1) as Enemy
			if enemy == null:
				delta_ok = false
			else:
				match enemy.get_experience_value():
					1: normal += 1
					2: fast += 1
					3: ranged += 1
					_:
						delta_ok = false
	var result := {
		"count": container.get_enemy_count(),
		"normal": normal,
		"fast": fast,
		"ranged": ranged,
		"delta_ok": delta_ok,
	}
	container.queue_free()
	spawner.queue_free()
	return result
