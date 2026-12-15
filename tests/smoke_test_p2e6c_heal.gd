extends SceneTree
## P2-E6C 波间生命回复冒烟测试（A/B/C/D 4 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2e6c_heal.gd
##
## 覆盖（对应任务书五）：
## A OperatorRuntimeStats.heal 单元：精确回复 / 上限钳制 / 非正拒绝 /
##   归零拒收（不可复活）/ 满血合法调用 / MAX_HP 升级同步回复不受影响。
## B 玩家层 heal：死亡拒收（is_dead 权威）/ 不复活 / health_changed 通知
##   （HUD 接线用同一信号链）。
## C 五波集成（完整 game_world.tscn 真实装配链）：开局不回复 / 五波四次
##   波间恰好各回复一次（含钳制）/ 波内与波间升级式暂停·恢复均不重复回复 /
##   COMPLETED 后无额外回复 / hp_log 全序列精确匹配。
## D 死亡终止链：玩家死亡 + stop_run → STOPPED 后不再进入波间、不回复、
##   不复活、不完成。
##
## 夹具要点：
## - spawn_interval=999s：波内不生成任何敌人，隔离接触/弹丸伤害源，
##   HP 变化只可能来自本机制（heal）与测试主动 take_damage。
## - 短波次（0.5s 波 + 0.5s 间隔）注入 WaveManager（add_child 前替换，
##   真实装配链 _ready → start_run 照常启动第 1 波）。
## - hp_log 记录 stats.health_changed 全部发射序列 (current, max)，
##   断言精确匹配——同时覆盖"恰好一次"与钳制语义。
## - 阶段推进全部轮询状态（禁硬编码帧位），轮询超时保险丝防挂起。

enum Stage {
	A_STATS, ## A 组：属性层单元（纯 RefCounted，1 帧完成）。
	B_PLAYER, ## B 组：玩家层转发与死亡拒收。
	C_SETUP, ## C 组：五波集成夹具构建。
	C_WAVE1_DAMAGE, ## 等 ACTIVE + 造伤 + 开局不回复断言 + 波内暂停。
	C_PAUSE_ACTIVE, ## 波内暂停冻结验证 → 恢复。
	C_RUN_TO_INT1, ## 恢复后等第 1 个波间 → 断言回复一次。
	C_PAUSE_INTERMISSION, ## 波间暂停冻结验证 → 恢复（不重复回复）。
	C_RUN_TO_INT2, ## 等第 2 个波间（钳制断言）。
	C_RUN_TO_INT3, ## 等第 3 个波间。
	C_RUN_TO_INT4, ## 等第 4 个波间 → COMPLETED。
	C_COMPLETE, ## 完成后无额外回复验证。
	D_SETUP, ## D 组：死亡终止链夹具（3 波）。
	D_WAVE1, ## 等 ACTIVE → 致死 + stop_run。
	D_VERIFY, ## STOPPED 后验证不回复/不复活/不完成。
	DONE,
}

const FIXTURE_WAVE_DURATION: float = 0.5
const FIXTURE_INTERMISSION: float = 0.5
## 波内不生成敌人（计时器永不触发），隔离一切游戏内伤害源。
const FIXTURE_SPAWN_INTERVAL: float = 999.0
## 轮询保险丝：任何等待阶段超过 600 帧视为失败退出（防挂起）。
const POLL_TIMEOUT_FRAMES: int = 600

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_STATS
var _stage_frame: int = 0

var _fang_data: OperatorData

# ---- A/B 组夹具 ----
var _stats: OperatorRuntimeStats
var _player: OperatorPlayer
## stats.health_changed 全部发射序列（current, max）。
var _hp_log: Array[Vector2] = []

# ---- C/D 组集成夹具 ----
var _world: GameWorld
var _wm: WaveManager
var _intermission_count: int = 0
var _intermission_next: Array[int] = []
var _wave_started_count: int = 0
var _run_completed_count: int = 0
## D 组一次性断言标志（60 帧验证只执行一次，90 帧终验前不重复）。
var _d_checked: bool = false


func _initialize() -> void:
	print("[P2E6C] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	if _fang_data == null:
		_fail("fang.tres 加载失败")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_STATS:
			_run_group_a()
			_advance(Stage.B_PLAYER)
		Stage.B_PLAYER:
			_run_group_b()
			_advance(Stage.C_SETUP)
		Stage.C_SETUP:
			_build_world_fixture(5)
			_advance(Stage.C_WAVE1_DAMAGE)
		Stage.C_WAVE1_DAMAGE:
			_tick_c_wave1_damage()
		Stage.C_PAUSE_ACTIVE:
			_tick_c_pause_active()
		Stage.C_RUN_TO_INT1:
			_tick_c_run_to_int1()
		Stage.C_PAUSE_INTERMISSION:
			_tick_c_pause_intermission()
		Stage.C_RUN_TO_INT2:
			_tick_c_wait_intermission(2, Vector2(100.0, 100.0), Stage.C_RUN_TO_INT3)
		Stage.C_RUN_TO_INT3:
			_tick_c_wait_intermission(3, Vector2(100.0, 100.0), Stage.C_RUN_TO_INT4)
		Stage.C_RUN_TO_INT4:
			_tick_c_run_to_int4()
		Stage.C_COMPLETE:
			_tick_c_complete()
		Stage.D_SETUP:
			_build_world_fixture(3)
			_advance(Stage.D_WAVE1)
		Stage.D_WAVE1:
			_tick_d_wave1()
		Stage.D_VERIFY:
			_tick_d_verify()
		Stage.DONE:
			pass


func _advance(next: Stage) -> void:
	_stage = next
	_stage_frame = 0


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2E6C][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2E6C][FAIL] ", message)


func _check(ok: bool, message: String) -> void:
	if ok:
		_pass(message)
	else:
		_fail(message)


func _check_hp(expected: float, message: String) -> void:
	var actual := _hp_current()
	_check(absf(actual - expected) < 0.01, "%s（实际 %.2f）" % [message, actual])


func _hp_current() -> float:
	if _stats != null:
		return _stats.current_hp
	if _player != null and is_instance_valid(_player):
		return _player.get_current_hp()
	return -1.0


func _on_hp_changed(current: float, max_hp: float) -> void:
	_hp_log.append(Vector2(current, max_hp))


func _poll_timeout() -> bool:
	if _stage_frame > POLL_TIMEOUT_FRAMES:
		_fail("轮询超时（阶段 %s，保险丝 %d 帧）" % [str(_stage), POLL_TIMEOUT_FRAMES])
		_stage = Stage.DONE
		_finish()
		return true
	return false


func _finish() -> void:
	if _fail_count == 0:
		print("[P2E6C] 全部通过")
	else:
		printerr("[P2E6C] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)


# ========== A 组：OperatorRuntimeStats.heal 单元 ==========

func _run_group_a() -> void:
	# A1 精确回复：芬防 20 → apply_damage(30) = 30*100/120 = 25 → 75。
	_stats = OperatorRuntimeStats.new()
	_stats.health_changed.connect(_on_hp_changed)
	_stats.initialize_from(_fang_data)
	_check(absf(_stats.max_hp - 100.0) < 0.01 and absf(_stats.current_hp - 100.0) < 0.01,
		"A1 前置：初始化 100/100")
	var final_damage := _stats.apply_damage(30.0)
	_check(absf(final_damage - 25.0) < 0.01 and absf(_stats.current_hp - 75.0) < 0.01,
		"A1 受伤结算：final=25，HP 75（防御公式不变）")
	_stats.heal(20.0)
	_check_hp(95.0, "A1 heal(20) 精确恢复 20 → 95")
	_check(_hp_log.size() == 3 and _hp_log[2] == Vector2(95.0, 100.0),
		"A1 health_changed 发射且值正确（log 第 3 条 = (95, 100)）")

	# A2 上限钳制。
	_stats.heal(100.0)
	_check_hp(100.0, "A2 heal(100) 钳制不越 max_hp → 100")

	# A3 非正数量拒绝（无变化、无信号）。
	var log_before := _hp_log.size()
	_stats.heal(0.0)
	_stats.heal(-5.0)
	_check_hp(100.0, "A3 heal(0)/heal(-5) 数值不变")
	_check(_hp_log.size() == log_before, "A3 拒绝调用不发射 health_changed")

	# A4 归零拒收（属性层防线：不可复活）。
	_stats.apply_damage(999.0)
	_check(absf(_stats.current_hp) < 0.01, "A4 前置：伤害归零（apply_damage 路径）")
	_stats.heal(20.0)
	_check_hp(0.0, "A4 current_hp=0 时 heal 拒收——不可复活")
	_check(_hp_log.size() == log_before + 1,
		"A4 拒收不发射 health_changed（仅归零那次受伤发射）")

	# A5 满血时合法调用：值不越界、信号照常（值不变）。
	_stats = OperatorRuntimeStats.new()
	_hp_log.clear()
	_stats.health_changed.connect(_on_hp_changed)
	_stats.initialize_from(_fang_data)
	_stats.heal(20.0)
	_check_hp(100.0, "A5 满血 heal 数值不越界")
	_check(_hp_log.size() == 2 and _hp_log[1] == Vector2(100.0, 100.0),
		"A5 满血 heal 合法发射 (100, 100)（初始 + heal 各一条）")

	# A6 MAX_HP 升级同步回复行为不受 heal 影响（既有语义回归）。
	_stats.apply_damage(30.0) # 100 → 75
	_stats.apply_upgrade(UpgradeData.EffectType.MAX_HP, 15.0)
	_check(absf(_stats.max_hp - 115.0) < 0.01 and absf(_stats.current_hp - 90.0) < 0.01,
		"A6 MAX_HP 升级同步回复不受影响：max 115，current 75+15=90")


# ========== B 组：玩家层转发与死亡拒收 ==========

func _run_group_b() -> void:
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player) # 入树触发 _ready → _apply_operator_data → _stats 创建
	_stats = _player.get_runtime_stats()
	_hp_log.clear()
	_stats.health_changed.connect(_on_hp_changed)
	_player.global_position = Vector2(400, 300)

	# B1 玩家受伤后 heal 恢复 20（log 从连接起记录，不含入树初始发射）。
	_player.take_damage(30.0)
	_check_hp(75.0, "B1 前置：take_damage(30) → 75（统一防御公式）")
	_player.heal(20.0)
	_check_hp(95.0, "B1 player.heal(20) → 95")
	_check(_hp_log.size() == 2, "B1 health_changed 恰发射一次（受伤+heal 各 1 条）")

	# B2 死亡拒收：die() 后 heal 无效，不复活，无信号。
	_player.die()
	var log_before := _hp_log.size()
	_player.heal(20.0)
	_check_hp(95.0, "B2 死亡后 heal 拒收：HP 不变（不复活）")
	_check(_player.is_dead(), "B2 is_dead 保持 true")
	_check(_hp_log.size() == log_before, "B2 拒收不发射 health_changed")

	_player.free()
	_player = null
	_stats = null


# ========== C 组：五波集成（完整装配链） ==========

func _build_world_fixture(wave_count: int) -> void:
	_teardown_world()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene).instantiate() as GameWorld
	_wm = _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	for i: int in wave_count:
		typed_waves.append(_make_wave(i + 1))
	_wm.waves = typed_waves
	_wm.intermission_seconds = FIXTURE_INTERMISSION
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	_world.get_node("Operators").add_child(_player)
	# 波次信号连接必须在 add_child（触发 _ready → start_run → 第 1 波信号）之前，
	# 否则第 1 波的 wave_started 会丢失（p2d1 已验证的坑）。
	_wm.wave_started.connect(func(_n: int, _t: int, _d: float) -> void:
		_wave_started_count += 1
	)
	_wm.intermission_started.connect(func(next_wave: int, _d: float) -> void:
		_intermission_count += 1
		_intermission_next.append(next_wave)
	)
	_wm.run_completed.connect(func() -> void: _run_completed_count += 1)
	_intermission_count = 0
	_intermission_next.clear()
	_wave_started_count = 0
	_run_completed_count = 0
	root.add_child(_world)
	# stats 信号连接必须在 add_child(world) 之后——玩家 _ready（stats 创建
	# 与初始 (100,100) 发射）发生在 world 入树瞬间。初始发射不捕获，
	# hp_log 记录"连接后"的发射序列（造伤/heal/钳制），断言据此对齐。
	_hp_log.clear()
	_player.get_runtime_stats().health_changed.connect(_on_hp_changed)


func _make_wave(number: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = FIXTURE_WAVE_DURATION
	wave.spawn_interval = FIXTURE_SPAWN_INTERVAL
	wave.max_alive = 4
	return wave


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		_world.free()
	_world = null
	_wm = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	_stats = null


func _check_log_size(expected: int, message: String) -> void:
	_check(_hp_log.size() == expected, "%s（log %d/%d 条）" % [message, _hp_log.size(), expected])


func _tick_c_wave1_damage() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.ACTIVE or _wave_started_count < 1:
		return
	_check(_wave_started_count == 1, "C 前置：第 1 波启动（开局）")
	_check_hp(100.0, "C1 开局不回复：第 1 波 ACTIVE 期 HP 保持 100")
	_player.take_damage(30.0)
	_check_hp(75.0, "C1 主动造伤：75（波间回复的唯一前置变化）")
	_check_log_size(1, "C1 开局无 heal 发射（连接后仅受伤 1 条）")
	_world.set_action_active(false)
	_advance(Stage.C_PAUSE_ACTIVE)


func _tick_c_pause_active() -> void:
	if _stage_frame < 20:
		return
	_check_log_size(1, "C8a 波内升级式暂停 20 帧冻结：无额外回复发射")
	_check(_wm.get_state() == WaveManager.State.ACTIVE,
		"C8a 暂停期间波次保持 ACTIVE（计时冻结不切阶段）")
	_world.set_action_active(true)
	_advance(Stage.C_RUN_TO_INT1)


func _tick_c_run_to_int1() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.INTERMISSION or _intermission_count < 1:
		return
	_check(_intermission_next[0] == 2, "C2 波间 1 信号：下一波序号 2")
	_check_hp(95.0, "C2 波间 1 恰好回复一次：75 + 20 = 95")
	_check_log_size(2, "C2 heal 恰发射一次（log 2 条）")
	_world.set_action_active(false)
	_advance(Stage.C_PAUSE_INTERMISSION)


func _tick_c_pause_intermission() -> void:
	if _stage_frame < 15:
		return
	_check_log_size(2, "C8b 波间暂停 15 帧冻结：无重复回复发射")
	_check(_intermission_count == 1, "C8b 波间暂停不重发 intermission_started")
	_world.set_action_active(true)
	_advance(Stage.C_RUN_TO_INT2)


func _tick_c_wait_intermission(expected_count: int, expected_hp: Vector2, next_stage: Stage) -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.INTERMISSION or _intermission_count < expected_count:
		return
	_check(_intermission_next[expected_count - 1] == expected_count + 1,
		"C%d 波间 %d 信号：下一波序号 %d" % [expected_count, expected_count, expected_count + 1])
	_check_hp(expected_hp.x, "C%d 波间 %d 回复后 HP %.0f（钳制语义）" % [
		expected_count, expected_count, expected_hp.x,
	])
	# log 期望 = 造伤 1 条 + 前 N 次波间 heal 各 1 条（初始发射未捕获）。
	_check_log_size(expected_count + 1, "C%d 前历次 heal 恰发射（log %d 条）" % [
		expected_count, expected_count + 1,
	])
	_advance(next_stage)


func _tick_c_run_to_int4() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.INTERMISSION or _intermission_count < 4:
		return
	_check(_intermission_next[3] == 5, "C6 波间 4 信号：下一波序号 5")
	_check_hp(100.0, "C6 波间 4 回复后仍 100")
	_check_log_size(5, "C6 heal 恰发射一次（log 5 条）")
	_advance(Stage.C_COMPLETE)


func _tick_c_complete() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.COMPLETED or _run_completed_count < 1:
		return
	_check(_run_completed_count == 1, "C7 前置：run_completed 恰一次")
	_check(_intermission_count == 4, "C6 五波流程恰好 4 次波间回复")
	# COMPLETED 后再等 60 帧：无第 5 次回复、log 不再增长。
	if _stage_frame < 60:
		return
	_check(_intermission_count == 4, "C7 COMPLETED 后无额外波间（60 帧观察）")
	_check_log_size(5, "C7 COMPLETED 后无额外 heal 发射（60 帧观察）")
	var expected_log: Array[Vector2] = [
		Vector2(75.0, 100.0), Vector2(95.0, 100.0),
		Vector2(100.0, 100.0), Vector2(100.0, 100.0), Vector2(100.0, 100.0),
	]
	var exact := _hp_log.size() == expected_log.size()
	if exact:
		for i: int in expected_log.size():
			if _hp_log[i] != expected_log[i]:
				exact = false
				break
	_check(exact, "C 全程 health_changed 序列精确匹配（钳制+恰好一次全链验证）")
	_teardown_world()
	_advance(Stage.D_SETUP)


# ========== D 组：死亡终止链（STOPPED 不回复、不复活） ==========

func _tick_d_wave1() -> void:
	if _poll_timeout():
		return
	if _wm.get_state() != WaveManager.State.ACTIVE or _wave_started_count < 1:
		return
	_player.take_damage(999.0) # final=832.5 → HP 0 → die() 自动触发
	_check(absf(_player.get_current_hp()) < 0.01 and _player.is_dead(),
		"D 前置：致死伤害 → HP 0 + is_dead")
	_world.stop_run()
	_advance(Stage.D_VERIFY)


func _tick_d_verify() -> void:
	# 60 帧一次性验证块。
	if not _d_checked and _stage_frame >= 60:
		_d_checked = true
		_check(_wm.get_state() == WaveManager.State.STOPPED,
			"D1 stop_run 后波次 STOPPED（波 1 计时归零不切波间）")
		_check(_intermission_count == 0, "D2 STOPPED 后不进入波间——无回复触发")
		_check(_run_completed_count == 0, "D3 死亡链不进入完成流程")
		_check(absf(_player.get_current_hp()) < 0.01 and _player.is_dead(),
			"D4 60 帧后玩家保持死亡（无复活）")
		_check(_hp_log.size() == 1 and _hp_log[0] == Vector2(0.0, 100.0),
			"D4 hp_log 仅致死 1 条（无 heal 发射）")
	# 再等 30 帧终验后收尾。
	if _stage_frame < 90:
		return
	_check(_hp_log.size() == 1 and _intermission_count == 0,
		"D5 再观察 30 帧：状态稳定不变")
	_teardown_world()
	_stage = Stage.DONE
	_finish()
