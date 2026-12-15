extends SceneTree
## P2-D1.1 刷怪冷却的暂停与精确恢复冒烟测试（5 组 / 13 阶段 / 40 断言）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d1_spawn_pause.gd
##
## 修复目标（P2-D1.1）：行动暂停（升级等）期间 EnemySpawner 刷怪冷却
## 冻结，恢复后从剩余时间继续本周期——不立即生成、不重置完整间隔、
## 不新建 Timer；波次切换开新周期；STOPPED/COMPLETED 绝不恢复。
##
## 夹具分两类：
## - 轻量夹具（A/B/C/D/E-LIMITS 组）：代码装配玩家 + EnemyContainer +
##   EnemySpawner + WaveManager，注入长/短时长测试 WaveData；
## - 集成夹具（E-WAVE_FREEZE/E-UPGRADE_CYCLE 组）：实例化完整
##   game_world.tscn（真实装配链），经 GameWorld.set_action_active
##   生产链路驱动暂停恢复。
##
## 计时断言策略（吸取 P2-D1 C3a 帧位教训）：
## - 暂停冻结：暂停时刻快照逐位对比（与硬编码帧位无关）；
## - 恢复值断言：与恢复调用同帧执行（start(remaining) 刚置 time_left，
##   同帧 idle 尚未递减）或用帧数容差（±0.05 ≈ 3 帧）；
## - 生成时机：由剩余冷却推算到期帧，检查点放 ±安全窗口；
## - 波切检测：轮询 wave_started 计数，触发帧即断言（不受暂停推迟影响）。
## 帧序事实（探针 diag_timer_probe 已验证）：Timer 在 idle 相位递减，
## physics_frame 信号先于同帧 idle——测试在物理相位发起的暂停必然
## 赶在同帧到期之前生效（D4a 依赖此事实）。
##
## 覆盖（对应任务书五）：
## A Active 波次暂停（10）：运行/已消耗/冻结/零生成/恢复续剩余/
##   不完整重置/按剩余到期/下一周期回归正式间隔
## B 不同暂停位置（8）：周期初/周期末+到期恰一次/连续三轮/重复暂停/
##   重复恢复幂等单 Timer
## C 波次切换（6）：新波新间隔/不继承旧冷却/波间不恢复/波间暂停恢复/
##   新完整周期刷怪
## D 失败和完成（5）：失败停止/STOPPED 不重生/COMPLETED 不重启/
##   同帧暂停拦截到期/到期后同帧暂停无额外生成
## E 系统回归（6+预备）：波次倒计时冻结恢复（生产链）/升级两轮累计/
##   恢复刷怪/max_alive/死亡恢复生成/生成失败不改计数

## 测试阶段。
enum Stage {
	A_ACTIVE_PAUSE, ## A 组：Active 波次暂停与恢复（含周期回归）。
	B_START_PAUSE, ## B1：刷怪周期刚开始时暂停。
	B_END_PAUSE, ## B2/B6：接近结束时暂停 + 到期恰生成一次。
	B_REPEAT_PAUSE, ## B3：连续暂停恢复三轮累计正确。
	B_DOUBLE_PAUSE, ## B4：重复暂停不覆盖快照。
	B_DOUBLE_RESUME, ## B5：重复恢复幂等、不创建多个 Timer。
	C_WAVE_SWITCH, ## C 组：波次切换与波间语义。
	D_FAIL_STOP, ## D1/D2：失败停止与 STOPPED 不可恢复。
	D_COMPLETE_STOP, ## D3：COMPLETED 不可重启。
	D_SAME_FRAME, ## D4：同帧暂停与 Timer 到期（两场景）。
	E_WAVE_FREEZE, ## E1：波次倒计时冻结恢复（GameWorld 生产链）。
	E_UPGRADE_CYCLE, ## E2/E3：升级式两轮暂停后行动正确恢复。
	E_LIMITS, ## E4/E5/E6：max_alive/死亡恢复/失败不计数。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_ACTIVE_PAUSE
var _stage_frame: int = 0

# ---- 轻量夹具 ----
var _player: OperatorPlayer
var _container: EnemyContainer
var _spawner: EnemySpawner
var _wave_manager: WaveManager

# ---- 集成夹具（E 组前两阶段） ----
var _world: GameWorld

# ---- 公共资源缓存 ----
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData

# ---- 信号观察 ----
var _wave_started_count: int = 0

# ---- 阶段内状态（快照与轮询） ----
var _snapshot: float = 0.0
var _snapshots: Array[float] = []
var _resumes: Array[float] = []
var _resume_frame: int = 0
var _pause_frame: int = 0
var _expected_expiry: int = 0
var _count_marker: int = 0
var _active_frames: int = 0
var _wave_snapshot: float = 0.0
var _scenario: int = 0
var _poll_stage: int = 0
var _done_reported: bool = false


func _initialize() -> void:
	print("[P2D1S] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _fang_data == null or _slug_scene == null or _enemy_data == null:
		_fail("公共资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_ACTIVE_PAUSE: _tick_a_active_pause()
		Stage.B_START_PAUSE: _tick_b_start_pause()
		Stage.B_END_PAUSE: _tick_b_end_pause()
		Stage.B_REPEAT_PAUSE: _tick_b_repeat_pause()
		Stage.B_DOUBLE_PAUSE: _tick_b_double_pause()
		Stage.B_DOUBLE_RESUME: _tick_b_double_resume()
		Stage.C_WAVE_SWITCH: _tick_c_wave_switch()
		Stage.D_FAIL_STOP: _tick_d_fail_stop()
		Stage.D_COMPLETE_STOP: _tick_d_complete_stop()
		Stage.D_SAME_FRAME: _tick_d_same_frame()
		Stage.E_WAVE_FREEZE: _tick_e_wave_freeze()
		Stage.E_UPGRADE_CYCLE: _tick_e_upgrade_cycle()
		Stage.E_LIMITS: _tick_e_limits()
		Stage.DONE:
			# 末阶段 E_LIMITS 推进到 DONE 后收尾（quit 幂等，单次输出）。
			if not _done_reported:
				_done_reported = true
				_finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_snapshot = 0.0
	_snapshots.clear()
	_resumes.clear()
	_resume_frame = 0
	_pause_frame = 0
	_expected_expiry = 0
	_count_marker = 0
	_active_frames = 0
	_wave_snapshot = 0.0
	_scenario = 0
	_poll_stage = 0


# ========== A 组：Active 波次暂停（10 断言） ==========

func _tick_a_active_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
		65:
			# f5 起活跃 60 帧 = 1.0s → 剩余 ≈1.0。
			if _spawner.is_spawning() and _spawner.get_cooldown_time_left() < 2.0:
				_pass("A1 刷怪 Timer 正常运行（spawning=true、剩余 <完整间隔）")
			else:
				_fail("A1 刷怪 Timer 异常：spawning=%s left=%.4f" % [
					str(_spawner.is_spawning()), _spawner.get_cooldown_time_left(),
				])
			var left := _spawner.get_cooldown_time_left()
			if absf(left - 1.0) < 0.05:
				_pass("A2 已消耗部分 spawn_interval：剩余 ≈%.3f（预期 ≈1.0）" % left)
			else:
				_fail("A2 消耗异常：剩余 %.4f（预期 ≈1.0）" % left)
			_snapshot = left
			_wave_manager.set_action_active(false)
		135:
			# 暂停 70 帧（f65→f135）后快照对比。
			if not _spawner.is_spawning() and _spawner.has_saved_cooldown():
				_pass("A3 暂停生效：计时器停止、冷却快照已保存")
			else:
				_fail("A3 暂停异常：spawning=%s saved=%s" % [
					str(_spawner.is_spawning()), str(_spawner.has_saved_cooldown()),
				])
			if _spawner.get_cooldown_time_left() == _snapshot:
				_pass("A4 暂停 70 帧剩余完全不减少：%.6f 秒逐位保持" % _snapshot)
			else:
				_fail("A4 暂停期冷却泄漏：%.6f → %.6f" % [
					_snapshot, _spawner.get_cooldown_time_left(),
				])
			if _container.get_enemy_count() == 0:
				_pass("A5 暂停期间没有新增敌人（count=0）")
			else:
				_fail("A5 暂停期生成：%d 只" % _container.get_enemy_count())
			# 恢复与恢复断言同帧：start(remaining) 刚置 time_left，idle 未递减。
			_wave_manager.set_action_active(true)
			if _spawner.get_cooldown_time_left() == _snapshot \
					and not _spawner.has_saved_cooldown():
				_pass("A6 恢复后仍使用原剩余时间：%.6f（快照已消费）" % _snapshot)
			else:
				_fail("A6 恢复异常：left=%.6f snapshot=%.6f saved=%s" % [
					_spawner.get_cooldown_time_left(), _snapshot,
					str(_spawner.has_saved_cooldown()),
				])
			if _container.get_enemy_count() == 0:
				_pass("A7 恢复后没有立即生成额外敌人")
			else:
				_fail("A7 恢复即生成：%d 只" % _container.get_enemy_count())
			if _spawner.get_cooldown_time_left() < 1.95:
				_pass("A8 不重新等待完整 spawn_interval：剩余 %.6f < 1.95" % _snapshot)
			else:
				_fail("A8 冷却被重置为完整间隔：%.6f" % _spawner.get_cooldown_time_left())
		235:
			# 到期点 ≈f195（剩余 1.0s）；若被重置为完整间隔则到期点 ≈f255。
			# f235 落在两者之间：已按剩余时间生成、且"完整重置"尚未到期。
			if _container.get_enemy_count() == 1:
				_pass("A9 按原剩余时间到期生成恰 1 只（完整重置场景此时刻应为 0）")
			else:
				_fail("A9 生成异常：count=%d（预期 1，剩余到期 ≈f195）" % _container.get_enemy_count())
		270:
			# 恢复后第 2 周期：到期点 ≈f195+120=f315。若周期错误沿用恢复剩余
			# （1.0s），第 2 只会在 ≈f255 出现 → f270 时应为 2+。
			if _container.get_enemy_count() == 1:
				_pass("A10 到期后下一周期使用正式 2.0s 间隔（+75 帧无新生成）")
			else:
				_fail("A10 周期长度异常：count=%d" % _container.get_enemy_count())
		330:
			if _container.get_enemy_count() == 2:
				_pass("A10 下一周期按 2.0s 完整间隔生成第 2 只（≈f315 到期）")
			else:
				_fail("A10 下一周期异常：count=%d（预期 2）" % _container.get_enemy_count())
			_teardown_light()
			_advance()


# ========== B 组：不同暂停位置 ==========

func _tick_b_start_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
		7:
			# 周期刚开始（仅消耗 2 帧）即暂停。
			_snapshot = _spawner.get_cooldown_time_left()
			_wave_manager.set_action_active(false)
		17:
			if _snapshot > 1.9 and _spawner.get_cooldown_time_left() == _snapshot:
				_pass("B1 周期刚开始暂停：快照 %.6f ≈完整间隔，冻结 10 帧不减少" % _snapshot)
			else:
				_fail("B1 周期初暂停异常：snapshot=%.6f left=%.6f" % [
					_snapshot, _spawner.get_cooldown_time_left(),
				])
			# 恢复断言同帧：剩余逐位等于快照。
			_wave_manager.set_action_active(true)
			if _spawner.is_spawning() and _spawner.get_cooldown_time_left() == _snapshot:
				_pass("B1 恢复后从 ≈完整间隔继续本周期（无重置差异）")
			else:
				_fail("B1 恢复异常：left=%.6f spawning=%s" % [
					_spawner.get_cooldown_time_left(), str(_spawner.is_spawning()),
				])
		22:
			_teardown_light()
			_advance()


func _tick_b_end_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
			_poll_stage = 1
		_:
			if _poll_stage == 1:
				# 轮询：剩余 ≤3 帧时暂停（周期接近结束）。
				if _spawner.is_spawning() \
						and _spawner.get_cooldown_time_left() <= 3.0 / 60.0:
					_snapshot = _spawner.get_cooldown_time_left()
					_pause_frame = _frame
					_wave_manager.set_action_active(false)
					_poll_stage = 2
			elif _poll_stage == 2:
				if _frame - _pause_frame >= 8:
					_wave_manager.set_action_active(true)
					_resume_frame = _frame
					_poll_stage = 3
			elif _poll_stage == 3:
				# 快照 ≤3 帧 → 恢复后 1~4 帧内到期生成。
				if _frame >= _resume_frame + 10:
					if _container.get_enemy_count() == 1:
						_pass("B2 周期末暂停（快照 %.4f）恢复后按剩余时间快速生成" % _snapshot)
					else:
						_fail("B2 生成异常：count=%d" % _container.get_enemy_count())
					_poll_stage = 4
			elif _poll_stage == 4:
				if _frame >= _resume_frame + 34:
					# 恢复后 34 帧窗口：只应有本周期这 1 次生成。
					if _container.get_enemy_count() == 1:
						_pass("B6 Timer 到期只生成一次敌人（窗口内 count 稳定）")
					else:
						_fail("B6 重复生成：count=%d" % _container.get_enemy_count())
					_teardown_light()
					_advance()


func _tick_b_repeat_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
		20:
			_snapshots.append(_spawner.get_cooldown_time_left())
			_wave_manager.set_action_active(false)
		40:
			_wave_manager.set_action_active(true)
			_resumes.append(_spawner.get_cooldown_time_left())
		60:
			_snapshots.append(_spawner.get_cooldown_time_left())
			_wave_manager.set_action_active(false)
		80:
			_wave_manager.set_action_active(true)
			_resumes.append(_spawner.get_cooldown_time_left())
		100:
			_snapshots.append(_spawner.get_cooldown_time_left())
			_wave_manager.set_action_active(false)
		120:
			_wave_manager.set_action_active(true)
			_resumes.append(_spawner.get_cooldown_time_left())
		121:
			var eq_all := true
			for i: int in 3:
				if _resumes[i] != _snapshots[i]:
					eq_all = false
			if eq_all:
				_pass("B3a 三轮暂停恢复：每轮恢复值逐位等于暂停快照（无泄漏无重置）")
			else:
				_fail("B3a 轮次值异常：snap=%s resume=%s" % [
					str(_snapshots), str(_resumes),
				])
			if _snapshots[0] > _snapshots[1] and _snapshots[1] > _snapshots[2]:
				_pass("B3b 快照严格递减：暂停只冻结、冷却只在活跃期消耗（%.3f > %.3f > %.3f）" % [
					_snapshots[0], _snapshots[1], _snapshots[2],
				])
			else:
				_fail("B3b 快照非递减：%s" % str(_snapshots))
		200:
			if _container.get_enemy_count() == 1:
				_pass("B3c 三轮后最终恢复照常到期生成（恢复剩余 %.3f，到期 ≈f185）" % _resumes[2])
			else:
				_fail("B3c 生成异常：count=%d" % _container.get_enemy_count())
			_teardown_light()
			_advance()


func _tick_b_double_pause() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
		20:
			_snapshot = _spawner.get_cooldown_time_left()
			_wave_manager.set_action_active(false)
		30:
			_wave_manager.set_action_active(false) # 重复暂停
		32:
			if _spawner.has_saved_cooldown() \
					and _spawner.get_cooldown_time_left() == _snapshot:
				_pass("B4 重复暂停不覆盖快照：仍为首次暂停值 %.6f" % _snapshot)
			else:
				_fail("B4 快照被覆盖：left=%.6f snapshot=%.6f" % [
					_spawner.get_cooldown_time_left(), _snapshot,
				])
			# 恢复断言同帧：剩余逐位等于首次暂停快照（未被二次暂停推进）。
			_wave_manager.set_action_active(true)
			if _spawner.is_spawning() and _spawner.get_cooldown_time_left() == _snapshot:
				_pass("B4 恢复后剩余 == 首次暂停快照（重复暂停未消耗冷却）")
			else:
				_fail("B4 恢复异常：left=%.6f spawning=%s" % [
					_spawner.get_cooldown_time_left(), str(_spawner.is_spawning()),
				])
		37:
			_teardown_light()
			_advance()


func _tick_b_double_resume() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
		20:
			_snapshot = _spawner.get_cooldown_time_left()
			_wave_manager.set_action_active(false)
		30:
			_wave_manager.set_action_active(true)
			if _spawner.is_spawning() and _spawner.get_cooldown_time_left() == _snapshot:
				_pass("B5 首次恢复：spawning=true、剩余 == 快照 %.6f" % _snapshot)
			else:
				_fail("B5 首次恢复异常：left=%.6f spawning=%s" % [
					_spawner.get_cooldown_time_left(), str(_spawner.is_spawning()),
				])
		31:
			_wave_manager.set_action_active(true) # 重复恢复（无快照 → 无效果）
		34:
			var timer_count := 0
			for child: Node in _spawner.get_children():
				if child is Timer:
					timer_count += 1
			# 2 帧 idle 递减容差：剩余 ≈ 快照（未重置、未清零）。
			var left := _spawner.get_cooldown_time_left()
			if _spawner.is_spawning() and absf(left - _snapshot) <= 4.0 / 60.0:
				_pass("B5 重复恢复幂等：剩余 %.6f ≈ 快照（继续本周期，未重置）" % left)
			else:
				_fail("B5 重复恢复异常：spawning=%s left=%.6f snapshot=%.6f" % [
					str(_spawner.is_spawning()), left, _snapshot,
				])
			if timer_count == 1:
				_pass("B5 重复恢复不创建多个 Timer：生成器下 Timer 数 = 1")
			else:
				_fail("B5 Timer 数异常：%d" % timer_count)
			_teardown_light()
			_advance()


# ========== C 组：波次切换（6 断言） ==========

func _tick_c_wave_switch() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([
				_make_wave(1, 1.5, 2.0, 8),
				_make_wave(2, 60.0, 1.0, 12),
			], 0.5)
			_wave_manager.start_run()
		40:
			_wave_manager.set_action_active(false)
		50:
			_wave_manager.set_action_active(true)
		_:
			if _wave_manager == null:
				# 过渡帧守卫：B 组 teardown 置 Nil 后、本组 f5 建夹具前，
				# 轮询分支不得访问（修复 4 条 teardown 阶段 Nil 调用
				# SCRIPT ERROR，根因=轮询在夹具未建的 f1-f4 执行）。
				return
			if _poll_stage == 0:
				# 轮询：w1（1.5s，暂停推迟 10 帧 → ≈f105）归零进入波间。
				# 波间进入点不依赖硬编码帧位（暂停会推迟它）。
				if _wave_manager.get_state() == WaveManager.State.INTERMISSION:
					if not _spawner.is_spawning() and not _spawner.has_saved_cooldown():
						_pass("C4 波间 INTERMISSION 不恢复刷怪 Timer：spawning=false、无冷却快照")
					else:
						_fail("C4 波间异常：spawning=%s saved=%s" % [
							str(_spawner.is_spawning()), str(_spawner.has_saved_cooldown()),
						])
					_wave_manager.set_action_active(false)
					_pause_frame = _frame
					_poll_stage = 1
			elif _poll_stage == 1:
				if _frame - _pause_frame >= 10:
					if _wave_manager.get_state() == WaveManager.State.INTERMISSION \
							and not _spawner.is_spawning() \
							and _container.get_enemy_count() == 0 \
							and _wave_started_count == 1:
						_pass("C5 间隔阶段暂停与恢复不生成敌人、不提前开始下一波")
					else:
						_fail("C5 波间暂停异常：state=%d count=%d started=%d" % [
							_wave_manager.get_state(), _container.get_enemy_count(),
							_wave_started_count,
						])
					_wave_manager.set_action_active(true)
					_poll_stage = 2
			elif _poll_stage == 2:
				if _frame - _pause_frame >= 15:
					if not _spawner.is_spawning() \
							and _wave_manager.get_state() == WaveManager.State.INTERMISSION:
						_pass("C5 波间恢复后仍不刷怪（等待下一波开启新周期）")
					else:
						_fail("C5 波间恢复异常：spawning=%s state=%d" % [
							str(_spawner.is_spawning()), _wave_manager.get_state(),
						])
					_poll_stage = 3
			elif _poll_stage == 3:
				# 轮询：第 2 波开始（波切点随波间暂停推迟，动态捕获）。
				if _wave_started_count == 2 \
						and _wave_manager.get_state() == WaveManager.State.ACTIVE:
					if _wave_manager.get_current_wave_number() == 2:
						_pass("C1 第 1 波切换至第 2 波（wave_started 恰 2 次）")
					else:
						_fail("C1 波次序号异常：%d" % _wave_manager.get_current_wave_number())
					if is_equal_approx(_spawner.spawn_interval, 1.0):
						_pass("C2 新波开始时正确使用第 2 波 spawn_interval=1.0")
					else:
						_fail("C2 间隔未更新：%.3f" % _spawner.spawn_interval)
					var left := _spawner.get_cooldown_time_left()
					# 波切发生帧的 idle 已递减 1 帧：0.983 而非 1.0。
					if absf(left - 1.0) < 0.05 and not _spawner.has_saved_cooldown():
						_pass("C3 不继承第 1 波冷却剩余：新波冷却 = 完整 1.0（%.4f）、无快照" % left)
					else:
						_fail("C3 冷却异常：left=%.4f（预期 ≈1.0）saved=%s" % [
							left, str(_spawner.has_saved_cooldown()),
						])
					_resume_frame = _frame
					_poll_stage = 4
			elif _poll_stage == 4:
				# w2 首个到期点 ≈波切帧+59。
				if _frame >= _resume_frame + 65:
					if _container.get_enemy_count() == 1:
						_pass("C6 新波按新间隔完整周期刷怪：首只 ≈1.0s 到期（count=1）")
					else:
						_fail("C6 首只异常：count=%d" % _container.get_enemy_count())
					_poll_stage = 5
			elif _poll_stage == 5:
				# 第 2 个到期点 ≈波切帧+119。
				if _frame >= _resume_frame + 125:
					if _container.get_enemy_count() == 2:
						_pass("C6 第 2 周期仍按 1.0s（count=2，未沿用恢复剩余或旧间隔）")
					else:
						_fail("C6 周期异常：count=%d（预期 2）" % _container.get_enemy_count())
					_teardown_light()
					_advance()


# ========== D 组：失败和完成 ==========

func _tick_d_fail_stop() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 0.3, 8)])
			_wave_manager.start_run()
		30:
			if _container.get_enemy_count() >= 1:
				_pass("D 预备：0.3s 间隔已生成 %d 只" % _container.get_enemy_count())
			else:
				_fail("D 预备失败：未生成敌人")
			_count_marker = _container.get_enemy_count()
			_wave_manager.stop_run()
		31:
			if _wave_manager.get_state() == WaveManager.State.STOPPED \
					and not _spawner.is_spawning():
				_pass("D1 失败时停止刷怪：STOPPED、计时器停止")
			else:
				_fail("D1 失败异常：state=%d spawning=%s" % [
					_wave_manager.get_state(), str(_spawner.is_spawning()),
				])
		40:
			_wave_manager.set_action_active(true)
		100:
			if _wave_manager.get_state() == WaveManager.State.STOPPED \
					and not _spawner.is_spawning() \
					and _container.get_enemy_count() == _count_marker:
				_pass("D2 STOPPED 状态恢复行动不能重新生成敌人（60 帧后 count=%d 不变）" % _count_marker)
			else:
				_fail("D2 终止态被复活：state=%d spawning=%s count=%d→%d" % [
					_wave_manager.get_state(), str(_spawner.is_spawning()),
					_count_marker, _container.get_enemy_count(),
				])
			_teardown_light()
			_advance()


func _tick_d_complete_stop() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 0.4, 0.1, 4)])
			_wave_manager.start_run()
		30:
			# 0.4s=24 帧：f29 物理相位完成；f29 idle 到期被停止拦截。
			if _wave_manager.get_state() == WaveManager.State.COMPLETED \
					and not _spawner.is_spawning():
				_pass("D 预备：0.4s 单波完成 → COMPLETED、刷怪停止")
			else:
				_fail("D 预备异常：state=%d spawning=%s" % [
					_wave_manager.get_state(), str(_spawner.is_spawning()),
				])
			_count_marker = _container.get_enemy_count()
			_wave_manager.set_action_active(true)
		95:
			if _wave_manager.get_state() == WaveManager.State.COMPLETED \
					and not _spawner.is_spawning() \
					and _container.get_enemy_count() == _count_marker:
				_pass("D3 COMPLETED 状态不能重新启动刷怪（65 帧后 count=%d 不变）" % _count_marker)
			else:
				_fail("D3 完成态被复活：state=%d spawning=%s count=%d→%d" % [
					_wave_manager.get_state(), str(_spawner.is_spawning()),
					_count_marker, _container.get_enemy_count(),
				])
			_teardown_light()
			_advance()


func _tick_d_same_frame() -> void:
	# 场景 1（D4a）：暂停赶在到期前（物理相位暂停 → 同帧 idle 到期被拦截）。
	# 场景 2（D4b）：到期先生成，下一物理帧立即暂停（不得二次生成）。
	# 负数 _stage_frame 用作子场景观察窗计时（每帧 +1 回升）。
	if _scenario == 0:
		if _stage_frame == 5:
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
			_scenario = 1
		return
	if _scenario == 1:
		if _spawner.is_spawning() and _spawner.get_cooldown_time_left() <= 1.0 / 60.0:
			# 到期帧当帧暂停：Timer 停止 → 本帧 idle 不再触发 timeout。
			_snapshot = _spawner.get_cooldown_time_left()
			_wave_manager.set_action_active(false)
			_stage_frame = -40
			_scenario = 2
		return
	if _scenario == 2:
		if _stage_frame == -30:
			# 暂停后 10 帧：本应到期的帧没有生成敌人。
			if _container.get_enemy_count() == 0 and not _spawner.is_spawning():
				_pass("D4a 同帧暂停拦截到期：无敌人生成、快照 %.6f 保留" % _snapshot)
			else:
				_fail("D4a 暂停后仍生成：count=%d spawning=%s" % [
					_container.get_enemy_count(), str(_spawner.is_spawning()),
				])
			_wave_manager.set_action_active(true)
			_scenario = 3
		return
	if _scenario == 3:
		if _stage_frame == -24:
			if _container.get_enemy_count() == 1:
				_pass("D4a 恢复后按剩余冷却生成恰 1 只（不丢失不重复）")
			else:
				_fail("D4a 恢复生成异常：count=%d" % _container.get_enemy_count())
			_teardown_light()
			# 场景 2：新夹具，到期后下一帧立即暂停。
			_build_light_fixture([_make_wave(1, 60.0, 2.0, 8)])
			_wave_manager.start_run()
			_scenario = 4
		return
	if _scenario == 4:
		if _spawner.is_spawning() and _spawner.get_cooldown_time_left() <= 1.0 / 60.0:
			_scenario = 5 # 本帧不暂停：让同帧 idle 到期生成
		return
	if _scenario == 5:
		# 上一帧 idle 已到期生成 → 本帧物理相位立即暂停。
		if _container.get_enemy_count() == 1:
			_snapshot = _spawner.get_cooldown_time_left()
			_wave_manager.set_action_active(false)
			_stage_frame = -40
			_scenario = 6
		else:
			_scenario = 4 # 防御：到期帧未如期生成，重试
		return
	if _scenario == 6:
		if _stage_frame == -30:
			if _container.get_enemy_count() == 1 and not _spawner.is_spawning():
				_pass("D4b 到期生成一次后同帧暂停：count 保持 1、无额外生成")
			else:
				_fail("D4b 同帧额外生成：count=%d spawning=%s" % [
					_container.get_enemy_count(), str(_spawner.is_spawning()),
				])
			_wave_manager.set_action_active(true)
			_scenario = 7
		return
	if _scenario == 7:
		if _stage_frame == 10:
			# 恢复后进入完整新周期（到期时 time_left 已重置为 wait_time）。
			if _container.get_enemy_count() == 1 and _snapshot > 1.9:
				_pass("D4b 新周期冷却 = 完整 2.0（%.4f）、恢复后 40 帧无即时生成" % _snapshot)
			else:
				_fail("D4b 新周期异常：count=%d snapshot=%.4f" % [
					_container.get_enemy_count(), _snapshot,
				])
			_teardown_light()
			_advance()


# ========== E 组：系统回归 ==========

func _tick_e_wave_freeze() -> void:
	match _stage_frame:
		5:
			_build_world_fixture([_make_wave(1, 5.0, 2.0, 8)], 1.0)
		15:
			if _wave_manager_in_world().get_state() == WaveManager.State.ACTIVE:
				_pass("E 预备：GameWorld 生产链自动启动第 1 波")
			else:
				_fail("E 预备异常：state=%d" % _wave_manager_in_world().get_state())
		20:
			_wave_snapshot = _wave_manager_in_world().get_remaining_seconds()
			_snapshot = _spawner_in_world().get_cooldown_time_left()
			_world.set_action_active(false) # 生产链：GameWorld → WaveManager → Spawner
		80:
			var wm := _wave_manager_in_world()
			var sp := _spawner_in_world()
			if wm.get_remaining_seconds() == _wave_snapshot \
					and sp.get_cooldown_time_left() == _snapshot \
					and not sp.is_spawning():
				_pass("E1 生产链暂停：波次倒计时（%.3f）与刷怪冷却（%.6f）同时冻结" % [
					_wave_snapshot, _snapshot,
				])
			else:
				_fail("E1 冻结异常：wave=%.6f（快照 %.3f）cd=%.6f（快照 %.6f）" % [
					wm.get_remaining_seconds(), _wave_snapshot,
					sp.get_cooldown_time_left(), _snapshot,
				])
			_world.set_action_active(true)
		145:
			# 活跃帧 f81-f144 = 64 帧；冷却自恢复帧起 idle 递减 65 次（容差吸收 ±1）。
			var wm := _wave_manager_in_world()
			var sp := _spawner_in_world()
			var elapsed := 64.0 / 60.0
			var wave_ok := absf(wm.get_remaining_seconds() - (_wave_snapshot - elapsed)) < 0.05
			var cd_ok := absf(sp.get_cooldown_time_left() - (_snapshot - elapsed)) < 0.05
			if wave_ok and cd_ok:
				_pass("E1 恢复后各自从剩余时间继续：波次 %.3f→%.3f、冷却 %.3f→%.3f（活跃 64 帧）" % [
					_wave_snapshot, wm.get_remaining_seconds(),
					_snapshot, sp.get_cooldown_time_left(),
				])
			else:
				_fail("E1 恢复异常：wave=%.3f（预期 ≈%.3f）cd=%.3f（预期 ≈%.3f）" % [
					wm.get_remaining_seconds(), _wave_snapshot - elapsed,
					sp.get_cooldown_time_left(), _snapshot - elapsed,
				])
			_teardown_world()
			_advance()


func _tick_e_upgrade_cycle() -> void:
	match _stage_frame:
		5:
			_build_world_fixture([_make_wave(1, 10.0, 2.0, 8)], 1.0)
		20:
			_world.set_action_active(false) # 升级会话开启
		50:
			_world.set_action_active(true) # 选完第 1 个强化
		60:
			_world.set_action_active(false) # 升级会话开启（连续升级第 2 轮）
		90:
			_world.set_action_active(true) # 会话结束恢复行动
		91:
			# 活跃帧：f5-f19（15）+ f50-f59（10）= 25 帧 ≈ 0.4167s。
			var wm := _wave_manager_in_world()
			var sp := _spawner_in_world()
			var elapsed := 25.0 / 60.0
			var wave_ok := absf(wm.get_remaining_seconds() - (10.0 - elapsed)) < 0.05
			var cd_ok := absf(sp.get_cooldown_time_left() - (2.0 - elapsed)) < 0.05
			if wave_ok and cd_ok and sp.is_spawning():
				_pass("E2 升级界面两轮暂停后累计正确：波次 ≈%.3f、冷却 ≈%.3f（活跃 25 帧）" % [
					wm.get_remaining_seconds(), sp.get_cooldown_time_left(),
				])
			else:
				_fail("E2 两轮累计异常：wave=%.3f cd=%.3f spawning=%s" % [
					wm.get_remaining_seconds(), sp.get_cooldown_time_left(),
					str(sp.is_spawning()),
				])
			_snapshot = sp.get_cooldown_time_left()
			_resume_frame = _frame
		200:
			# 恢复剩余 ≈1.58 → 到期 ≈f91+96=f187。
			if _container_in_world().get_enemy_count() == 1:
				_pass("E3 连续升级完成后行动正确恢复：冷却到期生成（恢复剩余 %.3f）" % _snapshot)
			else:
				_fail("E3 恢复刷怪异常：count=%d" % _container_in_world().get_enemy_count())
			_teardown_world()
			_advance()


func _tick_e_limits() -> void:
	match _stage_frame:
		5:
			_build_light_fixture([_make_wave(1, 60.0, 0.1, 3)])
			_wave_manager.start_run()
		30:
			if _container.get_enemy_count() == 3 and _spawner.is_spawning():
				_pass("E4 max_alive=3 顶格有效：count=3、计时器仍运行")
			else:
				_fail("E4 顶格异常：count=%d spawning=%s" % [
					_container.get_enemy_count(), str(_spawner.is_spawning()),
				])
			if not _spawner.try_spawn_one() and _container.get_enemy_count() == 3:
				_pass("E4 顶格后手动生成被拒绝（计数不变）")
			else:
				_fail("E4 上限失效：count=%d" % _container.get_enemy_count())
			# E5：杀 1 只 → 名额空出 → 恢复生成。
			for enemy: Enemy in _container.get_children():
				var e := enemy as Enemy
				if e != null and not e.is_dead():
					e.die()
					break
		32:
			if _container.get_enemy_count() == 2:
				_pass("E5 死亡同帧注销：3→2 名额空出")
			else:
				_fail("E5 注销异常：count=%d" % _container.get_enemy_count())
		45:
			# 到期序列 ≈f11+6n：f29/f35 …顶格拒绝后名额空出即恢复。
			if _container.get_enemy_count() == 3:
				_pass("E5 敌人死亡注销后恢复生成（2→3）")
			else:
				_fail("E5 恢复生成异常：count=%d" % _container.get_enemy_count())
		50:
			_spawner.safe_radius = 9999.0
			var count_before := _container.get_enemy_count()
			if not _spawner.try_spawn_one() and _container.get_enemy_count() == count_before:
				_pass("E6 生成失败（安全半径拒绝）不修改存活计数")
			else:
				_fail("E6 失败计数异常：count=%d→%d" % [
					count_before, _container.get_enemy_count(),
				])
			_spawner.safe_radius = 180.0
			_teardown_light()
			_advance()


# ========== 夹具 ==========

## 构造轻量夹具：玩家 + 敌人容器 + 生成器 + 波次管理器（测试波次注入）。
func _build_light_fixture(waves: Array, intermission: float = 1.0) -> void:
	_teardown_light()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene).instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	_container = EnemyContainer.new()
	root.add_child(_container)
	_spawner = EnemySpawner.new()
	_spawner.enemy_scene = _slug_scene
	_spawner.enemy_data = _enemy_data
	root.add_child(_spawner)
	_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
	var typed_waves: Array[WaveData] = []
	for wave: Variant in waves:
		typed_waves.append(wave as WaveData)
	_wave_manager = WaveManager.new()
	_wave_manager.waves = typed_waves
	_wave_manager.intermission_seconds = intermission
	root.add_child(_wave_manager)
	_wave_manager.setup(_spawner)
	_wave_manager.wave_started.connect(_on_wave_started)
	_wave_started_count = 0


## 构造集成夹具：完整 game_world.tscn（真实装配链），替换波次为测试波次。
## 信号连接必须在 add_child（触发 _ready → start_run → 第 1 波信号）之前。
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
	wm.wave_started.connect(_on_wave_started)
	_wave_started_count = 0
	root.add_child(_world)
	_player.global_position = Vector2(640, 360)


func _wave_manager_in_world() -> WaveManager:
	return _world.get_node("WaveManager") as WaveManager


func _spawner_in_world() -> EnemySpawner:
	return _world.get_node("EnemySpawner") as EnemySpawner


func _container_in_world() -> EnemyContainer:
	return _world.get_node("EnemyContainer") as EnemyContainer


func _on_wave_started(_wave_number: int, _total_waves: int, _duration_seconds: float) -> void:
	_wave_started_count += 1


func _teardown_light() -> void:
	if _wave_manager != null and is_instance_valid(_wave_manager):
		_wave_manager.free()
	_wave_manager = null
	if _spawner != null and is_instance_valid(_spawner):
		_spawner.free()
	_spawner = null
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


func _make_wave(number: int, duration: float, interval: float, max_alive: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	return wave


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2D1S][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D1S][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2D1S] 全部通过")
	else:
		printerr("[P2D1S] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
