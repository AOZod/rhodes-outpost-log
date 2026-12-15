extends SceneTree
## P2-D1 波次管理冒烟测试（7 组 / 14 阶段 / 60 断言）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d1_waves.gd
##
## 夹具分两类：
## - 轻量夹具（A/B/C/D/F 组）：代码装配玩家 + EnemyContainer + EnemySpawner +
##   WaveManager，注入短时长测试 WaveData（不修改正式波次资源）；
## - 集成夹具（E 组）：实例化完整 game_world.tscn（真实装配链：
##   GameWorld._ready → WaveManager.setup/start_run），替换其 waves 为
##   短时长测试波次，模拟 main.gd 死亡链（set_action_active(false) +
##   stop_run）与完成链（run_finished → HUD 完成面板）。
##
## 帧位基准（--fixed-fps 60，delta 恒 1/60）：波次计时按活跃物理帧精确
## 递减；检查点均放在阶段边界 ±4 帧以上的安全窗口内。
## 剩余时间断言使用 ±0.02 容差（1/60 浮点循环小数残差）。
##
## 确定性（P2-D3 任务 A）：全套件唯一随机源是生成取点。轻量夹具向
## EnemySpawner 注入固定种子测试 RNG（FIXTURE_RNG_SEED，正式游戏路径
## 不调用 set_test_rng，随机行为不变）；D5 改为对"生成瞬间位置"
## 断言生成间距——首见位置即生成位置（生成发生在 idle 相，物理帧
## 信号先于节点移动），追越 100+ 帧后的活体间距会因追逐收敛合法
## 压缩到物理接触面（≈10px），与生成规则无关（复现：run18 最小 10.66）。
## E 组集成夹具保持真实装配链（随机源不注入），其断言均为信号计数类，
## 与生成位置无关。
##
## 覆盖（对应任务书十一）：
## A 波次资源：5 tres 加载/顺序/参数 + 非法数据校验 + 非法波次拒启动
## B 波次生命周期：单次启动/信号/倒计时/间隔/参数更新/完成/无第 6 波
## C 暂停恢复：波内冻结/间隔冻结/跨波次结束点不切波/连续暂停累计/节奏
## D 生成上限：max_alive 顶格/死亡恢复/失败不计数/波切不清/间距
## E 失败与完成：死亡链 STOPPED/不切波/不可恢复/完成链/面板互斥/重开
## F 系统回归抽查：扇形多目标/敌碰撞/接触伤害/经验拾取/HUD 更新

## 测试阶段。
enum Stage {
	A_RESOURCES, ## A 组：资源与校验（静态，1 帧完成）。
	B_LIFECYCLE, ## B 组：三波完整生命周期（含间隔）。
	C_PAUSE_ACTIVE, ## C1/C2/C7：波内暂停冻结与恢复。
	C_PAUSE_INTERMISSION, ## C3：间隔暂停冻结与恢复（跨间隔结束点）。
	C_CROSS_WAVE, ## C4：升级式暂停跨波次结束点不切波。
	C_REPEAT_PAUSE, ## C5：连续暂停恢复累计正确。
	D_LIMITS, ## D 组：上限顶格/恢复/失败不计数/波切不清/间距。
	E_FAIL, ## E1/E2/E3：玩家死亡链（GameWorld 集成）。
	E_COMPLETE, ## E4：三波完成链 + HUD 完成面板（GameWorld 集成）。
	E_PANELS, ## E5：失败/完成面板互斥（纯 HUD）。
	E_RESTART, ## E7：重新开始从第 1 波（GameWorld 集成）。
	F_COMBAT, ## F1/F4：扇形多目标 + 经验拾取。
	F_CONTACT, ## F3：接触伤害（禁攻击夹具）。
	F_CROWD, ## F2：敌碰撞间距。
	F_HUD, ## F5：HUD 等级/经验文本。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_RESOURCES
var _stage_frame: int = 0
var _a_done: bool = false

# ---- 轻量夹具（B/C/D/F 组） ----
var _player: OperatorPlayer
var _container: EnemyContainer
var _spawner: EnemySpawner
var _wave_manager: WaveManager
var _enemies: Array[Enemy] = []

# ---- 集成夹具（E 组） ----
var _world: GameWorld
var _hud: GameHUD

# ---- 公共资源缓存 ----
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _orb_scene: PackedScene

# ---- 信号观察 ----
var _wave_started_count: int = 0
var _wave_started_args: Array = []
var _wave_time_signals: Array[int] = []
var _intermission_count: int = 0
var _intermission_args: Array = []
var _intermission_time_signals: Array[int] = []
var _run_completed_count: int = 0
var _world_run_finished_count: int = 0
## 暂停时刻的剩余时间快照（暂停冻结断言：恢复前后对比）。
var _pause_snapshot: float = 0.0

## 轻量夹具固定种子（P2-D3 任务 A）：确定性生成几何，与正式游戏随机源分离。
const FIXTURE_RNG_SEED: int = 20261118
## D 组生成瞬间位置记录（实例 id → 生成位置）。生成发生在 idle 相
## （Timer 默认回调），physics_frame 信号先于节点 _physics_process——
## 新敌人在下一帧信号时刻尚未移动，首见位置即生成位置（即使生成
## 违规重叠，也能在物理 recovery 分离之前捕获真实违规位置）。
var _spawn_record: Dictionary = {}


func _initialize() -> void:
	print("[P2D1] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _enemy_data == null or _orb_scene == null:
		_fail("公共资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_RESOURCES:
			if not _a_done:
				_a_done = true
				_run_group_a()
			_advance()
		Stage.B_LIFECYCLE: _tick_lifecycle()
		Stage.C_PAUSE_ACTIVE: _tick_c_pause_active()
		Stage.C_PAUSE_INTERMISSION: _tick_c_pause_intermission()
		Stage.C_CROSS_WAVE: _tick_c_cross_wave()
		Stage.C_REPEAT_PAUSE: _tick_c_repeat_pause()
		Stage.D_LIMITS: _tick_limits()
		Stage.E_FAIL: _tick_e_fail()
		Stage.E_COMPLETE: _tick_e_complete()
		Stage.E_PANELS: _tick_e_panels()
		Stage.E_RESTART: _tick_e_restart()
		Stage.F_COMBAT: _tick_f_combat()
		Stage.F_CONTACT: _tick_f_contact()
		Stage.F_CROWD: _tick_f_crowd()
		Stage.F_HUD: _tick_f_hud()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


# ========== A 组：波次资源（静态校验，1 帧完成） ==========

func _run_group_a() -> void:
	var loaded: Array[WaveData] = []
	var all_loaded := true
	for i: int in range(1, 6):
		var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
		if wave == null:
			all_loaded = false
		else:
			loaded.append(wave)
	if all_loaded and loaded.size() == 5:
		_pass("A1 五个波次资源全部加载成功（wave_01～05）")
	else:
		_fail("A1 资源加载异常：%d/5" % loaded.size())
		return
	var order_ok := true
	for i: int in loaded.size():
		if loaded[i].wave_number != i + 1:
			order_ok = false
	if order_ok:
		_pass("A2 波次顺序正确：wave_number = 1,2,3,4,5")
	else:
		_fail("A2 波次序号错乱")
	var duration_ok := true
	for wave: WaveData in loaded:
		if not is_equal_approx(wave.duration_seconds, 60.0):
			duration_ok = false
	if duration_ok:
		_pass("A3 全部波次持续时间 = 60 秒")
	else:
		_fail("A3 持续时间异常")
	var intervals := [2.0, 1.8, 1.6, 1.4, 1.2]
	var interval_ok := true
	for i: int in loaded.size():
		if not is_equal_approx(loaded[i].spawn_interval, intervals[i]):
			interval_ok = false
	if interval_ok:
		_pass("A4 刷怪间隔正确：2.0/1.8/1.6/1.4/1.2 秒")
	else:
		_fail("A4 刷怪间隔异常")
	var maxes := [8, 12, 16, 20, 24]
	var max_ok := true
	for i: int in loaded.size():
		if loaded[i].max_alive != maxes[i]:
			max_ok = false
	if max_ok:
		_pass("A5 最大存活正确：8/12/16/20/24")
	else:
		_fail("A5 最大存活异常")
	# A6：非法数据校验（不落盘，代码构造）。
	var bad_duration := WaveData.new()
	bad_duration.duration_seconds = 0.0
	var bad_interval := WaveData.new()
	bad_interval.spawn_interval = 0.0
	var bad_max_zero := WaveData.new()
	bad_max_zero.max_alive = 0
	var bad_max_over := WaveData.new()
	bad_max_over.max_alive = 25
	if not bad_duration.is_valid() and not bad_interval.is_valid() \
			and not bad_max_zero.is_valid() and not bad_max_over.is_valid():
		_pass("A6 非法数据拒绝：duration=0 / interval=0 / max_alive=0 / max_alive=25 全部 is_valid=false")
	else:
		_fail("A6 非法数据未被拒绝")
	# A7：非法波次资源让 WaveManager 拒绝启动（不静默运行）。
	_build_light_fixture([bad_duration], 1.0)
	_wave_manager.start_run()
	if _wave_manager.get_state() == WaveManager.State.STOPPED \
			and _wave_started_count == 0 and not _spawner.is_spawning():
		_pass("A7 非法波次拒启动：start_run → STOPPED、无 wave_started、刷怪器未启")
	else:
		_fail("A7 非法波次未正确拒绝：state=%d" % _wave_manager.get_state())
	_teardown_light()


# ========== B 组：三波完整生命周期 ==========

func _tick_lifecycle() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([
				_make_wave(1, 1.0, 0.25, 8),
				_make_wave(2, 1.0, 0.2, 12),
				_make_wave(3, 1.0, 0.15, 16),
			], 1.5)
			_wave_manager.start_run()
		6:
			_wave_manager.start_run() # 幂等验证：重复调用无效果。
		30:
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _wave_manager.get_current_wave_number() == 1:
				_pass("B1 第 1 波唯一启动：ACTIVE、当前波 1（重复 start_run 幂等）")
			else:
				_fail("B1 状态异常：state=%d wave=%d" % [
					_wave_manager.get_state(), _wave_manager.get_current_wave_number(),
				])
			if _wave_started_count == 1:
				var args: Array = _wave_started_args[0]
				if args[0] == 1 and args[1] == 3 and is_equal_approx(args[2], 1.0):
					_pass("B2 wave_started 信号参数正确：(1, 3, 1.0)")
				else:
					_fail("B2 信号参数异常：%s" % str(args))
			else:
				_fail("B2 wave_started 计数异常：%d（预期 1）" % _wave_started_count)
			# f6 起活跃 24 帧 = 0.4s → 剩余 ≈ 0.6。
			if absf(_wave_manager.get_remaining_seconds() - 0.6) < 0.02:
				_pass("B3 波次倒计时递减：剩余 ≈0.60（活跃 24 帧后）")
			else:
				_fail("B3 倒计时异常：%.3f" % _wave_manager.get_remaining_seconds())
		70:
			if _wave_manager.get_state() == WaveManager.State.INTERMISSION:
				_pass("B4 波次计时归零进入 INTERMISSION")
			else:
				_fail("B4 未进入间隔：state=%d" % _wave_manager.get_state())
			if not _spawner.is_spawning():
				_pass("B5 间隔期间停止新增刷怪")
			else:
				_fail("B5 间隔期间仍在刷怪")
			if _container.get_enemy_count() > 0:
				_pass("B6 间隔期间既有敌人不被清除（count=%d）" % _container.get_enemy_count())
			else:
				_fail("B6 间隔开始时场上无敌人（波内未刷怪？）")
		150:
			if _container.get_enemy_count() > 0:
				_pass("B6 间隔期间敌人持续存在（80 帧后 count=%d）" % _container.get_enemy_count())
			else:
				_fail("B6 间隔期间敌人被清除")
		160:
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _wave_manager.get_current_wave_number() == 2:
				_pass("B7 间隔结束进入第 2 波")
			else:
				_fail("B7 未进入第 2 波：state=%d wave=%d" % [
					_wave_manager.get_state(), _wave_manager.get_current_wave_number(),
				])
			if is_equal_approx(_spawner.spawn_interval, 0.2):
				_pass("B8 新波刷怪间隔已应用：0.2 秒")
			else:
				_fail("B8 间隔未更新：%.3f" % _spawner.spawn_interval)
			if _spawner.max_alive == 12:
				_pass("B9 新波最大存活已应用：12")
			else:
				_fail("B9 最大存活未更新：%d" % _spawner.max_alive)
		375:
			if _wave_manager.get_state() == WaveManager.State.COMPLETED:
				_pass("B10 第 3 波结束进入 COMPLETED")
			else:
				_fail("B10 未完成：state=%d" % _wave_manager.get_state())
			if _run_completed_count == 1:
				_pass("B11 run_completed 恰好发出 1 次")
			else:
				_fail("B11 run_completed 计数异常：%d" % _run_completed_count)
		385:
			if _wave_started_count == 3 and _wave_manager.get_state() == WaveManager.State.COMPLETED:
				_pass("B12 完成后无第 6 波：wave_started 保持 3 次、状态保持 COMPLETED")
			else:
				_fail("B12 完成后异常推进：%d 次 / state=%d" % [
					_wave_started_count, _wave_manager.get_state(),
				])
			_teardown_light()
			_advance()


# ========== C 组阶段 1：波内暂停冻结与恢复 ==========

func _tick_c_pause_active() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 3.0, 0.3, 8)], 1.0)
			_wave_manager.start_run()
		20:
			_wave_manager.set_action_active(false)
		80:
			# f6-f20 活跃 15 帧 = 0.25s → 剩余 ≈2.75；暂停 60 帧后不变。
			if absf(_wave_manager.get_remaining_seconds() - 2.75) < 0.02:
				_pass("C1 波内暂停冻结计时：剩余保持 ≈2.75（60 帧暂停无递减）")
			else:
				_fail("C1 暂停期计时泄漏：%.3f（预期 ≈2.75）" % _wave_manager.get_remaining_seconds())
			if _container.get_enemy_count() == 0 and not _spawner.is_spawning():
				_pass("C7 暂停期零生成：刷怪器停止、无新敌人")
			else:
				_fail("C7 暂停期仍生成：count=%d spawning=%s" % [
					_container.get_enemy_count(), str(_spawner.is_spawning()),
				])
			_wave_manager.set_action_active(true)
		140:
			# f80 恢复后活跃 60 帧 = 1.0s → 剩余 ≈1.75。
			if absf(_wave_manager.get_remaining_seconds() - 1.75) < 0.02:
				_pass("C2 恢复后继续原剩余时间递减：≈1.75（原时刻继续，未重置）")
			else:
				_fail("C2 恢复后递减异常：%.3f（预期 ≈1.75）" % _wave_manager.get_remaining_seconds())
		145:
			_teardown_light()
			_advance()


# ========== C 组阶段 2：间隔暂停冻结与恢复 ==========

func _tick_c_pause_intermission() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([
				_make_wave(1, 1.0, 0.3, 4),
				_make_wave(2, 1.0, 0.3, 4),
			], 1.0)
			_wave_manager.start_run()
		70:
			if _wave_manager.get_state() == WaveManager.State.INTERMISSION:
				_pause_snapshot = _wave_manager.get_remaining_seconds()
				_wave_manager.set_action_active(false)
			else:
				_fail("C3 预备：未按期进入间隔（state=%d）" % _wave_manager.get_state())
		135:
			# 暂停时刻快照对比：冻结 65 帧后剩余时间不变、仍处间隔阶段。
			if _wave_manager.get_state() == WaveManager.State.INTERMISSION \
					and absf(_wave_manager.get_remaining_seconds() - _pause_snapshot) < 0.001:
				_pass("C3a 间隔暂停冻结：剩余保持暂停时刻快照 %.3f（未提前进入下一波）" % _pause_snapshot)
			else:
				_fail("C3a 间隔暂停异常：state=%d remaining=%.3f snapshot=%.3f" % [
					_wave_manager.get_state(), _wave_manager.get_remaining_seconds(),
					_pause_snapshot,
				])
			_wave_manager.set_action_active(true)
		190:
			# 暂停推迟了间隔归零点；恢复后剩余 0.833s ≈ 50 帧 → f185 左右进入第 2 波。
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _wave_manager.get_current_wave_number() == 2 \
					and _wave_started_count == 2:
				_pass("C3b 间隔恢复后继续原倒计时并进入第 2 波（不跳波、不重复）")
			else:
				_fail("C3b 恢复后异常：state=%d wave=%d started=%d" % [
					_wave_manager.get_state(), _wave_manager.get_current_wave_number(),
					_wave_started_count,
				])
		195:
			_teardown_light()
			_advance()


# ========== C 组阶段 3：升级式暂停跨波次结束点不切波 ==========

func _tick_c_cross_wave() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 1.0, 0.3, 4)], 1.0)
			_wave_manager.start_run()
		20:
			_wave_manager.set_action_active(false)
		140:
			# 波次原归零点为 f66；暂停 120 帧跨过它 → 不得切波。
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _intermission_count == 0 \
					and absf(_wave_manager.get_remaining_seconds() - 0.75) < 0.02:
				_pass("C4 升级式暂停跨过波次归零点：仍 ACTIVE、无 intermission、剩余保持 ≈0.75")
			else:
				_fail("C4 暂停期切波：state=%d intermission=%d remaining=%.3f" % [
					_wave_manager.get_state(), _intermission_count,
					_wave_manager.get_remaining_seconds(),
				])
			_wave_manager.set_action_active(true)
		170:
			# 恢复后活跃 30 帧 = 0.5s → 剩余 ≈0.25，仍未切波。
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and absf(_wave_manager.get_remaining_seconds() - 0.25) < 0.02:
				_pass("C4 恢复后从原时刻继续（≈0.25），波次时长未被重置")
			else:
				_fail("C4 恢复后异常：state=%d remaining=%.3f" % [
					_wave_manager.get_state(), _wave_manager.get_remaining_seconds(),
				])
		175:
			_teardown_light()
			_advance()


# ========== C 组阶段 4：连续暂停恢复累计正确 ==========

func _tick_c_repeat_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 3.0, 0.3, 8)], 1.0)
			_wave_manager.start_run()
		20:
			_wave_manager.set_action_active(false)
		50:
			_wave_manager.set_action_active(true)
		80:
			_wave_manager.set_action_active(false)
		110:
			_wave_manager.set_action_active(true)
		140:
			_wave_manager.set_action_active(false)
		170:
			# 记录恢复时刻快照（此时剩余 ≈1.75），此后持续活跃。
			_pause_snapshot = _wave_manager.get_remaining_seconds()
			_wave_manager.set_action_active(true)
		200:
			# 恢复后活跃 30 帧 = 0.5s → 剩余 = 快照 - 0.5，无暂停期泄漏。
			var expected := _pause_snapshot - 0.5
			if absf(_wave_manager.get_remaining_seconds() - expected) < 0.02 \
					and _wave_manager.get_state() == WaveManager.State.ACTIVE:
				_pass("C5 连续暂停恢复累计正确：3 轮暂停只计活跃时间（快照 %.3f - 0.5 = %.3f）" % [
					_pause_snapshot, expected,
				])
			else:
				_fail("C5 累计异常：state=%d remaining=%.3f（预期 ≈%.3f）" % [
					_wave_manager.get_state(), _wave_manager.get_remaining_seconds(), expected,
				])
		210:
			_teardown_light()
			_advance()


# ========== D 组：生成上限与恢复 ==========

func _tick_limits() -> void:
	_record_spawn_positions()
	match _stage_frame:
		5:
			_build_light_fixture([
				_make_wave(1, 2.0, 0.05, 8),
				_make_wave(2, 2.0, 0.05, 12),
			], 0.5)
			_wave_manager.start_run()
		125:
			# w1 期间 40 个刷怪 tick → 顶格 8；计时器仍在跑（ACTIVE），
			# 只是生成被 max_alive 检查拒绝。
			if _container.get_enemy_count() == 8 and _spawner.is_spawning():
				_pass("D1 第 1 波 max_alive=8 顶格：count=8、生成被上限拒绝（计时器保持运行）")
			else:
				_fail("D1 未顶格：count=%d spawning=%s" % [
					_container.get_enemy_count(), str(_spawner.is_spawning()),
				])
		130:
			if _wave_manager.get_state() == WaveManager.State.INTERMISSION \
					and _container.get_enemy_count() == 8:
				_pass("D4 波次切换不清除既有敌人（间隔期 count 保持 8）")
			else:
				_fail("D4 波切异常：state=%d count=%d" % [
					_wave_manager.get_state(), _container.get_enemy_count(),
				])
		160:
			# w2（max 12）自 f156 起运行。
			# （P2-D3 任务 A：原在此处对活体追逐位置断言 D5 间距，
			# 已移至阶段末对生成瞬间位置断言——追逐收敛可把活体间距
			# 合法压缩到物理接触面 ≈10px，与生成规则无关。）
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _spawner.max_alive == 12:
				_pass("D4 第 2 波 max_alive=12 已应用，敌人仍为波 1 的 %d 只" % _container.get_enemy_count())
			else:
				_fail("D4 第 2 波参数异常：max_alive=%d" % _spawner.max_alive)
		220:
			if _container.get_enemy_count() == 12:
				_pass("D6 第 2 波 max_alive=12 顶格：count=12")
			else:
				_fail("D6 未顶格：count=%d" % _container.get_enemy_count())
		225:
			# 生成失败不修改存活计数。
			_spawner.safe_radius = 9999.0
			var count_before := _container.get_enemy_count()
			var spawned := _spawner.try_spawn_one()
			if not spawned and _container.get_enemy_count() == count_before:
				_pass("D3 生成失败（安全半径拒绝）不修改存活计数")
			else:
				_fail("D3 失败计数异常：spawned=%s count=%d→%d" % [
					str(spawned), count_before, _container.get_enemy_count(),
				])
			_spawner.safe_radius = 180.0
		230:
			# 杀 2 只 → 名额空出 → 恢复生成。
			var killed := 0
			for enemy: Enemy in _container.get_children():
				var e := enemy as Enemy
				if e != null and not e.is_dead() and killed < 2:
					e.die()
					killed += 1
			if _container.get_enemy_count() == 10:
				_pass("D2 死亡同帧注销：12→10，名额空出")
			else:
				_fail("D2 注销异常：count=%d" % _container.get_enemy_count())
		255:
			if _container.get_enemy_count() == 12:
				_pass("D2 名额空出后恢复生成至 max_alive（10→12）")
			else:
				_fail("D2 恢复生成异常：count=%d" % _container.get_enemy_count())
		260:
			# D5（P2-D3 任务 A 确定性化）：生成间距规则在生成瞬间成立。
			# 对全部生成瞬间位置断言与原实现相同的阈值 11.99；记录数
			# 14 = w1 顶格 8 + w2 补 4 + 死亡恢复 2（每只敌人恰记录一次）。
			var min_spawn_pair := _min_recorded_pair_distance()
			if min_spawn_pair >= 11.99 and _spawn_record.size() == 14:
				_pass("D5 生成间距规则生效：全部 %d 次生成的瞬间位置两两间距 %.2f ≥12" % [
					_spawn_record.size(), min_spawn_pair,
				])
			else:
				_fail("D5 生成间距违规：记录 %d 次、最小 %.2f" % [
					_spawn_record.size(), min_spawn_pair,
				])
			_teardown_light()
			_advance()


# ========== E 组：失败与完成（GameWorld 集成） ==========

func _tick_e_fail() -> void:
	match _stage_frame:
		5:
			_build_world_fixture([_make_wave(1, 2.0, 0.1, 8)], 1.0)
		15:
			if _wave_manager_in_world().get_state() == WaveManager.State.ACTIVE \
					and _wave_started_count == 1:
				_pass("E 预备：GameWorld 装配链自动启动第 1 波")
			else:
				_fail("E 预备异常：state=%d started=%d" % [
					_wave_manager_in_world().get_state(), _wave_started_count,
				])
		20:
			# 模拟 main.gd 死亡链：冻结行动 + 永久终止波次。
			_player.die()
			_world.set_action_active(false)
			_world.stop_run()
		30:
			var wm := _wave_manager_in_world()
			if wm.get_state() == WaveManager.State.STOPPED and not _world.is_action_active():
				_pass("E1 玩家死亡后波次进入 STOPPED、行动冻结")
			else:
				_fail("E1 死亡链异常：state=%d action=%s" % [
					wm.get_state(), str(_world.is_action_active()),
				])
			if not _spawner_in_world().is_spawning():
				_pass("E1 死亡后停止新增刷怪")
			else:
				_fail("E1 死亡后仍在刷怪")
		150:
			if _wave_started_count == 1 \
					and _intermission_count == 0 and _run_completed_count == 0:
				_pass("E2 失败后不开始下一波：跨过波次归零点仍无新波/间隔/完成")
			else:
				_fail("E2 失败后异常推进：started=%d inter=%d completed=%d" % [
					_wave_started_count, _intermission_count, _run_completed_count,
				])
		155:
			_world.set_action_active(true)
		165:
			var wm := _wave_manager_in_world()
			if wm.get_state() == WaveManager.State.STOPPED \
					and not _spawner_in_world().is_spawning():
				_pass("E3 行动恢复不能复活已失败行动：STOPPED 保持、刷怪器未启")
			else:
				_fail("E3 失败状态被恢复：state=%d spawning=%s" % [
					wm.get_state(), str(_spawner_in_world().is_spawning()),
				])
		170:
			_teardown_world()
			_advance()


func _tick_e_complete() -> void:
	match _stage_frame:
		5:
			_build_world_fixture([
				_make_wave(1, 0.5, 0.1, 4),
				_make_wave(2, 0.5, 0.1, 4),
				_make_wave(3, 0.5, 0.1, 4),
			], 0.5)
		6:
			# HUD 与完成链（模拟 main.gd 装配）：run_finished → 完成面板。
			_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
			root.add_child(_hud)
			_world.run_finished.connect(func() -> void: _hud.show_action_complete())
			_world.run_finished.connect(_on_world_run_finished)
		165:
			var wm := _wave_manager_in_world()
			if _run_completed_count == 1 and wm.get_state() == WaveManager.State.COMPLETED:
				_pass("E4 三波完成后 COMPLETED、run_completed 恰 1 次")
			else:
				_fail("E4 完成异常：completed=%d state=%d" % [
					_run_completed_count, wm.get_state(),
				])
			if _world_run_finished_count == 1:
				_pass("E4 GameWorld.run_finished 转发恰 1 次（失败优先门通过）")
			else:
				_fail("E4 run_finished 计数异常：%d" % _world_run_finished_count)
			if _hud != null and _hud.get_complete_panel_visible():
				_pass("E4 行动完成面板已显示（HUD 完成链）")
			else:
				_fail("E4 完成面板未显示")
			if not _spawner_in_world().is_spawning():
				_pass("E4 完成后停止生成（无第 4 波刷怪）")
			else:
				_fail("E4 完成后仍在刷怪")
		170:
			_world.set_action_active(true)
		180:
			var wm := _wave_manager_in_world()
			if wm.get_state() == WaveManager.State.COMPLETED \
					and not _spawner_in_world().is_spawning():
				_pass("E4 行动恢复不能复活已完成行动：COMPLETED 保持、刷怪器未启")
			else:
				_fail("E4 完成状态被恢复")
		185:
			_teardown_world()
			_advance()


func _tick_e_panels() -> void:
	match _stage_frame:
		5:
			_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
			root.add_child(_hud)
		10:
			_hud.show_action_failed()
		15:
			if _hud.is_failed_panel_visible() and not _hud.get_complete_panel_visible():
				_pass("E5 失败面板显示时完成面板隐藏")
			else:
				_fail("E5 失败/完成面板同时可见")
		20:
			_hud.show_action_complete()
		25:
			if _hud.get_complete_panel_visible() and not _hud.is_failed_panel_visible():
				_pass("E5 完成面板显示时失败面板隐藏（互斥成立）")
			else:
				_fail("E5 切换后互斥破坏")
		30:
			_teardown_world()
			_advance()


func _tick_e_restart() -> void:
	match _stage_frame:
		5:
			_build_world_fixture([_make_wave(1, 2.0, 0.1, 8)], 1.0)
		15:
			var wm := _wave_manager_in_world()
			if wm.get_state() == WaveManager.State.ACTIVE \
					and wm.get_current_wave_number() == 1 and _wave_started_count == 1:
				_pass("E7 重新开始（全新实例）从第 1 波开始")
			else:
				_fail("E7 重开异常：state=%d wave=%d" % [
					wm.get_state(), wm.get_current_wave_number(),
				])
		20:
			_teardown_world()
			_advance()


# ========== F 组：系统回归抽查 ==========

func _tick_f_combat() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 5.0, 0.5, 24)], 1.0)
			_wave_manager.start_run()
			for offset: Vector2 in [Vector2(25, 0), Vector2(33, 0), Vector2(41, 0)]:
				_enemies.append(_spawn_static_slug(_player.global_position + offset))
		14:
			var all_hit := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 10.0) > 0.01:
					all_hit = false
			if all_hit:
				_pass("F1 波次运行中扇形多目标攻击正常：正前三敌 30→10")
			else:
				_fail("F1 扇形多目标异常")
		20:
			# F4：击杀一只 → 经验物品生成 → 拾取入账。
			var victim := _enemies[0]
			victim.take_damage(999.0)
		26:
			var orb := _orb_scene.instantiate() as ExperienceOrb
			orb.setup(1)
			root.add_child(orb)
			orb.global_position = _player.global_position + Vector2(4, 0)
			var exp_manager := _player.get_experience_manager()
			var before := exp_manager.current_experience
			var collected := orb.try_collect(_player)
			if collected and exp_manager.current_experience == before + 1:
				_pass("F4 经验掉落与拾取正常：击杀掉 orb、拾取经验 +1")
			else:
				_fail("F4 经验拾取异常：collected=%s %d→%d" % [
					str(collected), before, exp_manager.current_experience,
				])
		30:
			_teardown_light()
			_advance()


func _tick_f_contact() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 5.0, 0.5, 24)], 1.0)
			_wave_manager.start_run()
			# 禁玩家攻击（防击杀干扰接触伤害断言）。
			_player.get_runtime_stats().attack_damage = 0.0
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(8, 0)))
		14:
			if absf(_player.get_current_hp() - 95.0) < 0.01:
				_pass("F3 波次运行中接触伤害正常：贴身敌首触 100→95（0.8s 周期与 0.7s 无敌窗不变）")
			else:
				_fail("F3 接触伤害异常：HP=%.1f" % _player.get_current_hp())
		18:
			_teardown_light()
			_advance()


func _tick_f_crowd() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 5.0, 0.5, 24)], 1.0)
			_wave_manager.start_run()
			# 两敌 ±80px 相向追逐（碰撞语义抽查）。
			_enemies.append(_spawn_chase_slug(_player.global_position + Vector2(80, 0)))
			_enemies.append(_spawn_chase_slug(_player.global_position - Vector2(80, 0)))
		120:
			var a := _enemies[0]
			var b := _enemies[1]
			if a == null or b == null or not is_instance_valid(a) or not is_instance_valid(b):
				_fail("F2 敌人引用失效")
			else:
				var separation := a.global_position.distance_to(b.global_position)
				var both_close := a.global_position.distance_to(_player.global_position) < 60.0 \
					and b.global_position.distance_to(_player.global_position) < 60.0
				if separation >= 9.0 and both_close:
					_pass("F2 敌人碰撞继续有效：两敌相向追逐后间距 %.2f ≥9、均贴近玩家" % separation)
				else:
					_fail("F2 碰撞异常：间距 %.2f both_close=%s" % [separation, str(both_close)])
		125:
			_teardown_light()
			_advance()


func _tick_f_hud() -> void:
	match _stage_frame:
		5:
			_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
			root.add_child(_hud)
		10:
			_hud.update_level(3)
			_hud.update_experience(5, 20)
		15:
			if _hud != null and _hud.get_level_text().contains("3"):
				_pass("F5 HUD 等级显示正常：等级：3")
			else:
				_fail("F5 等级文本异常")
			if _hud != null and _hud.get_experience_text().contains("5/20"):
				_pass("F5 HUD 经验显示正常：经验：5/20")
			else:
				_fail("F5 经验文本异常")
		20:
			_teardown_world()
			_stage = Stage.DONE
			_finish()


# ========== 夹具 ==========

## 构造轻量夹具：玩家 + 敌人容器 + 生成器 + 波次管理器（测试波次注入）。
func _build_light_fixture(waves: Array, intermission: float) -> void:
	_teardown_light()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 300)
	_container = EnemyContainer.new()
	root.add_child(_container)
	_spawner = EnemySpawner.new()
	_spawner.enemy_scene = _slug_scene
	_spawner.enemy_data = _enemy_data
	root.add_child(_spawner)
	_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
	# P2-D3 任务 A：注入固定种子测试 RNG（正式游戏路径不调用
	# set_test_rng，随机行为不变）——生成几何跨进程可复现。
	var fixture_rng := RandomNumberGenerator.new()
	fixture_rng.seed = FIXTURE_RNG_SEED
	_spawner.set_test_rng(fixture_rng)
	_spawn_record.clear()
	var typed_waves: Array[WaveData] = []
	for wave: Variant in waves:
		typed_waves.append(wave as WaveData)
	_wave_manager = WaveManager.new()
	_wave_manager.waves = typed_waves
	_wave_manager.intermission_seconds = intermission
	root.add_child(_wave_manager)
	_wave_manager.setup(_spawner)
	_connect_wave_signals(_wave_manager)
	_wave_started_count = 0
	_wave_started_args.clear()
	_wave_time_signals.clear()
	_intermission_count = 0
	_intermission_args.clear()
	_intermission_time_signals.clear()
	_run_completed_count = 0
	_world_run_finished_count = 0


## 构造集成夹具：完整 game_world.tscn（真实装配链），替换波次为测试波次。
## 信号连接必须在 add_child（触发 _ready → start_run → 第 1 波信号）之前，
## 否则第 1 波的 wave_started 会丢失。
func _build_world_fixture(waves: Array, intermission: float) -> void:
	_teardown_world()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene).instantiate() as GameWorld
	var wm := _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	for wave: Variant in waves:
		typed_waves.append(wave as WaveData)
	wm.waves = typed_waves
	wm.intermission_seconds = intermission
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	_world.get_node("Operators").add_child(_player)
	_connect_wave_signals(wm)
	_wave_started_count = 0
	_wave_started_args.clear()
	_wave_time_signals.clear()
	_intermission_count = 0
	_intermission_args.clear()
	_intermission_time_signals.clear()
	_run_completed_count = 0
	_world_run_finished_count = 0
	root.add_child(_world)
	_player.global_position = Vector2(640, 360)


func _connect_wave_signals(wm: WaveManager) -> void:
	wm.wave_started.connect(_on_wave_started)
	wm.wave_time_changed.connect(func(seconds: int) -> void: _wave_time_signals.append(seconds))
	wm.intermission_started.connect(_on_intermission_started)
	wm.intermission_time_changed.connect(
		func(seconds: int) -> void: _intermission_time_signals.append(seconds)
	)
	wm.run_completed.connect(func() -> void: _run_completed_count += 1)


func _wave_manager_in_world() -> WaveManager:
	return _world.get_node("WaveManager") as WaveManager


func _spawner_in_world() -> EnemySpawner:
	return _world.get_node("EnemySpawner") as EnemySpawner


func _on_world_run_finished() -> void:
	_world_run_finished_count += 1


func _on_wave_started(wave_number: int, total_waves: int, duration_seconds: float) -> void:
	_wave_started_count += 1
	_wave_started_args.append([wave_number, total_waves, duration_seconds])


func _on_intermission_started(next_wave_number: int, duration_seconds: float) -> void:
	_intermission_count += 1
	_intermission_args.append([next_wave_number, duration_seconds])


func _teardown_light() -> void:
	if _wave_manager != null and is_instance_valid(_wave_manager):
		_wave_manager.free()
	_wave_manager = null
	if _spawner != null and is_instance_valid(_spawner):
		_spawner.free()
	_spawner = null
	_spawn_record.clear()
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			enemy.free()
	_enemies.clear()
	if _container != null and is_instance_valid(_container):
		_container.free()
	_container = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		_world.free()
	_world = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	if _hud != null and is_instance_valid(_hud):
		_hud.free()
	_hud = null
	_enemies.clear()


func _make_wave(number: int, duration: float, interval: float, max_alive: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	return wave


func _spawn_static_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


func _spawn_chase_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## 记录容器内所有敌人的首见位置（= 生成瞬间位置，理由见 _spawn_record 声明）。
func _record_spawn_positions() -> void:
	if _container == null or not is_instance_valid(_container):
		return
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and not _spawn_record.has(enemy.get_instance_id()):
			_spawn_record[enemy.get_instance_id()] = enemy.global_position


## 生成瞬间位置记录的两两最小间距（D5 确定性评估用）。
func _min_recorded_pair_distance() -> float:
	var positions: Array = _spawn_record.values()
	var min_pair := INF
	for i: int in positions.size():
		for j: int in range(i + 1, positions.size()):
			min_pair = minf(
				min_pair,
				(positions[i] as Vector2).distance_to(positions[j] as Vector2),
			)
	return min_pair


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2D1][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D1][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2D1] 全部通过")
	else:
		printerr("[P2D1] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
