extends SceneTree
## P2-D3 芬第一技能「冲锋号令·α型」与 DP 资源冒烟测试
## （5 组 / 49 断言）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d3_fang_skill.gd
##
## 夹具三类：
## - 静态组（A/B）：直接构造 SkillData 校验变体 / DPManager 实例。
## - 最小技能夹具（C/D 前半）：玩家实例 + FangSkillController（玩家子组件，
##   与生产装配一致）+ DPManager。C 组关闭控制器物理帧
##   （set_physics_process(false)），用 advance_time 可控 delta 验证
##   充能数学（含长 delta 多周期边界）；D 前半开启物理帧验证真实帧
##   驱动与升级暂停冻结。
## - 集成夹具（D 后半）：game_world.tscn 真实装配链
##   （GameWorld._ready → DPManager + 技能控制器创建 + 行动状态下发），
##   验证波间充能 / 死亡终止 / 完成终止 / 重开归零。
##
## 技力断言容差 ±0.02（1/60 浮点残差 + ±1 帧采样）；暂停冻结断言用
## 逐位相等快照对比（无累计即无浮点漂移）。

enum Stage {
	A_DATA, ## A 组：SkillData 资源与校验（静态）。
	B_DP, ## B 组：DPManager 累积/信号/重置（静态）。
	C_CHARGE, ## C 组：充能数学（可控 delta，含浮点 ε 与长帧边界）。
	D_MINIMAL, ## D 前半：物理帧驱动 + 升级暂停冻结/恢复累计。
	D_WORLD_INTERMISSION, ## D6：波间 INTERMISSION 继续充能（集成）。
	D_WORLD_FAIL, ## D7/D9：死亡链永久终止 + 恢复行动不能复活充能。
	D_WORLD_COMPLETE, ## D8/D10：完成链终止 + DP 保持 + 重开归零。
	E_HUD, ## E 组：HUD 技力/DP/发动提示/布局。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_DATA
var _stage_frame: int = 0
var _poll_stage: int = 0

# ---- 公共资源 ----
var _skill_res: SkillData
var _fang_data: OperatorData

# ---- 技能夹具（最小 / 集成共用引用） ----
var _player: OperatorPlayer
var _dp: DPManager
var _controller: FangSkillController
var _world: GameWorld
var _hud: GameHUD

# ---- 信号观察 ----
var _activated_count: int = 0
var _sp_signals: Array = []
var _dp_signals: Array = []

# ---- 断言暂存 ----
## 暂停/终止时刻的技力快照（冻结断言：逐位相等对比）。
var _pause_sp: float = 0.0
## 轮询起点帧（波间/完成轮询用）。
var _snap_frame: int = 0
## 发动提示计时快照（HUD 冻结断言用）。
var _alert_snap: float = 0.0


func _initialize() -> void:
	print("[P2D3] Godot version: ", Engine.get_version_info()["string"])
	_skill_res = load("res://resources/skills/fang_skill_1.tres") as SkillData
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	if _skill_res == null or _fang_data == null:
		_fail("公共资源加载失败（skill tres / fang.tres）")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_DATA:
			if _stage_frame == 1:
				_run_group_a()
				_advance()
		Stage.B_DP:
			if _stage_frame == 1:
				_run_group_b()
				_advance()
		Stage.C_CHARGE:
			_tick_c_charge()
		Stage.D_MINIMAL:
			_tick_d_minimal()
		Stage.D_WORLD_INTERMISSION:
			_tick_d_intermission()
		Stage.D_WORLD_FAIL:
			_tick_d_fail()
		Stage.D_WORLD_COMPLETE:
			_tick_d_complete()
		Stage.E_HUD:
			_tick_e_hud()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


# ========== A 组：SkillData 资源与校验（8 断言，静态） ==========

func _run_group_a() -> void:
	if _skill_res != null:
		_pass("A1 技能资源正常加载（SkillData）")
	else:
		_fail("A1 技能资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	if _skill_res.skill_id == &"fang_command_alpha":
		_pass("A2 skill_id = fang_command_alpha")
	else:
		_fail("A2 skill_id 异常：%s" % _skill_res.skill_id)
	if _skill_res.display_name == "冲锋号令·α型":
		_pass("A3 display_name = 冲锋号令·α型")
	else:
		_fail("A3 display_name 异常：%s" % _skill_res.display_name)
	if _skill_res.initial_sp == 0.0:
		_pass("A4 initial_sp = 0")
	else:
		_fail("A4 initial_sp 异常：%.2f" % _skill_res.initial_sp)
	if is_equal_approx(_skill_res.sp_cost, 30.0):
		_pass("A5 sp_cost = 30")
	else:
		_fail("A5 sp_cost 异常：%.2f" % _skill_res.sp_cost)
	if is_equal_approx(_skill_res.sp_recovery_per_second, 1.0):
		_pass("A6 sp_recovery_per_second = 1.0")
	else:
		_fail("A6 回复速率异常：%.3f" % _skill_res.sp_recovery_per_second)
	if _skill_res.dp_reward == 6:
		_pass("A7 dp_reward = 6")
	else:
		_fail("A7 dp_reward 异常：%d" % _skill_res.dp_reward)
	# A8：非法数据校验（代码构造，不落盘）。
	var bad_id := SkillData.new()
	bad_id.display_name = "无 ID 技能"
	var bad_cost := SkillData.new()
	bad_cost.skill_id = &"bad_cost"
	bad_cost.display_name = "零消耗"
	bad_cost.sp_cost = 0.0
	var bad_rate := SkillData.new()
	bad_rate.skill_id = &"bad_rate"
	bad_rate.display_name = "负回复"
	bad_rate.sp_recovery_per_second = -1.0
	var bad_dp := SkillData.new()
	bad_dp.skill_id = &"bad_dp"
	bad_dp.display_name = "负奖励"
	bad_dp.dp_reward = -1
	var bad_initial := SkillData.new()
	bad_initial.skill_id = &"bad_initial"
	bad_initial.display_name = "越界初始技力"
	bad_initial.initial_sp = 31.0
	if _skill_res.is_valid() and not bad_id.is_valid() and not bad_cost.is_valid() \
			and not bad_rate.is_valid() and not bad_dp.is_valid() \
			and not bad_initial.is_valid():
		_pass("A8 数据校验：合法资源通过；空 ID/零消耗/负回复/负奖励/越界初始技力全部拒绝")
	else:
		_fail("A8 数据校验异常：valid=%s %s %s %s %s %s" % [
			str(_skill_res.is_valid()), str(bad_id.is_valid()), str(bad_cost.is_valid()),
			str(bad_rate.is_valid()), str(bad_dp.is_valid()), str(bad_initial.is_valid()),
		])


# ========== B 组：DPManager（7 断言，静态） ==========

func _run_group_b() -> void:
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.dp_changed.connect(func(v: int) -> void: _dp_signals.append(v))
	if _dp.get_dp() == 0:
		_pass("B1 初始 DP = 0")
	else:
		_fail("B1 初始 DP 异常：%d" % _dp.get_dp())
	_dp.add_dp(6)
	if _dp.get_dp() == 6 and _dp_signals == [6]:
		_pass("B2 add_dp(6) → DP=6、dp_changed 恰发 1 次")
	else:
		_fail("B2 异常：dp=%d signals=%s" % [_dp.get_dp(), str(_dp_signals)])
	_dp.add_dp(6)
	if _dp.get_dp() == 12 and _dp_signals == [6, 12]:
		_pass("B3 连续奖励正确累加（DP=12；dp_changed 携带累加后总值 12）")
	else:
		_fail("B3 异常：dp=%d signals=%s" % [_dp.get_dp(), str(_dp_signals)])
	_dp.add_dp(0)
	_dp.add_dp(-3)
	if _dp.get_dp() == 12 and _dp_signals == [6, 12]:
		_pass("B4 非正奖励不减少 DP、不发信号（+0/-3 被忽略）")
	else:
		_fail("B4 异常：dp=%d signals=%s" % [_dp.get_dp(), str(_dp_signals)])
	_dp.reset()
	if _dp.get_dp() == 0 and _dp_signals == [6, 12, 0]:
		_pass("B5 reset → DP=0（数值变化时发出 dp_changed(0)）")
	else:
		_fail("B5 异常：dp=%d signals=%s" % [_dp.get_dp(), str(_dp_signals)])
	_dp.reset()
	if _dp.get_dp() == 0 and _dp_signals == [6, 12, 0]:
		_pass("B6 已为 0 时 reset 幂等（无冗余信号）")
	else:
		_fail("B6 异常：dp=%d signals=%s" % [_dp.get_dp(), str(_dp_signals)])
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	_controller = null
	if _dp != null and is_instance_valid(_dp):
		_dp.free()
	_dp = null
	_dp_signals.clear()
	var fresh := DPManager.new()
	if fresh.get_dp() == 0:
		_pass("B7 重新开始（全新实例）DP=0")
	else:
		_fail("B7 异常：%d" % fresh.get_dp())
	fresh.free()


# ========== C 组：充能数学（12 断言，可控 delta） ==========

func _tick_c_charge() -> void:
	match _poll_stage:
		0:
			# C1-C3：基础充能速率（本夹具只累计 10s，随后换新夹具）。
			_build_skill_fixture(false)
			if _controller.get_sp() == 0.0 and _activated_count == 0:
				_pass("C1 初始技力 = 0（setup 推送）")
			else:
				_fail("C1 初始技力异常：sp=%.4f activated=%d" % [
					_controller.get_sp(), _activated_count,
				])
			_controller.advance_time(1.0)
			if absf(_controller.get_sp() - 1.0) < 0.0001:
				_pass("C2 充能速率 = 1.0/秒：推进 1.0s → sp≈1")
			else:
				_fail("C2 充能速率异常：sp=%.6f" % _controller.get_sp())
			_controller.advance_time(9.0)
			if absf(_controller.get_sp() - 10.0) < 0.0001:
				_pass("C3 10 秒累计 → sp≈10")
			else:
				_fail("C3 累计异常：sp=%.6f" % _controller.get_sp())
			_teardown_skill()
			_poll_stage = 1
		1:
			# C4-C7：全新夹具从 sp=0 精确步进 1800 帧（恰好一个周期）。
			_build_skill_fixture(false)
			for _i: int in 1799:
				_controller.advance_time(1.0 / 60.0)
			if _activated_count == 0 and _dp.get_dp() == 0:
				_pass("C4 29 秒（1799 帧）未触发：activated=0、DP=0（浮点残差未误触）")
			else:
				_fail("C4 提前触发：activated=%d dp=%d" % [
					_activated_count, _dp.get_dp(),
				])
			_controller.advance_time(1.0 / 60.0)
			if _activated_count == 1 and _dp.get_dp() == 6:
				_pass("C5 恰好 30 秒（1800 帧）自动触发：DP +6（ε 余量消除浮点漏触发）")
			else:
				_fail("C5 触发异常：activated=%d dp=%d" % [
					_activated_count, _dp.get_dp(),
				])
			if absf(_controller.get_sp()) < 0.0001:
				_pass("C6 触发后技力归零（结转 max(sp-cost,0)，残差被钳制）")
			else:
				_fail("C6 归零异常：sp=%.6f" % _controller.get_sp())
			if _activated_count == 1 and not _sp_signals.is_empty():
				var last: Array = _sp_signals[_sp_signals.size() - 1]
				if absf(last[0]) < 0.0001 and is_equal_approx(last[1], 30.0):
					_pass("C7 skill_activated 恰 1 次；sp_changed 尾值 (≈0, 30)")
				else:
					_fail("C7 sp_changed 尾值异常：%s" % str(last))
			else:
				_fail("C7 信号计数异常：activated=%d sp_signals=%d" % [
					_activated_count, _sp_signals.size(),
				])
			_teardown_skill()
			_poll_stage = 2
		2:
			# C8：长 delta=45s 单帧（跨 1 个周期，溢出结转）。
			_build_skill_fixture(false)
			_controller.advance_time(45.0)
			if _activated_count == 1 and _dp.get_dp() == 6:
				_pass("C8a 长 delta=45s：跨 1 周期结算恰 1 次、DP=6（不重复）")
			else:
				_fail("C8a 触发异常：activated=%d dp=%d" % [
					_activated_count, _dp.get_dp(),
				])
			if absf(_controller.get_sp() - 15.0) < 0.01:
				_pass("C8b 溢出结转保留：sp≈15（不丢失已累计技力）")
			else:
				_fail("C8b 结转异常：sp=%.6f" % _controller.get_sp())
			_teardown_skill()
			_poll_stage = 3
		3:
			# C9：长 delta=60s 单帧（跨 2 个周期，不重复不遗漏）。
			_build_skill_fixture(false)
			_controller.advance_time(60.0)
			if _activated_count == 2 and _dp.get_dp() == 12:
				_pass("C9a 长 delta=60s：跨 2 周期结算恰 2 次、DP=12")
			else:
				_fail("C9a 多周期异常：activated=%d dp=%d" % [
					_activated_count, _dp.get_dp(),
				])
			if absf(_controller.get_sp()) < 0.0001:
				_pass("C9b 双周期结算后 sp=0")
			else:
				_fail("C9b 结算异常：sp=%.6f" % _controller.get_sp())
			_teardown_skill()
			_poll_stage = 4
		4:
			# C10：第二周期正常累计。
			_build_skill_fixture(false)
			_controller.advance_time(30.0)
			_controller.advance_time(30.0)
			if _activated_count == 2 and _dp.get_dp() == 12 \
					and absf(_controller.get_sp()) < 0.0001:
				_pass("C10 第二周期正常累计：activated=2、DP=12、sp=0")
			else:
				_fail("C10 第二周期异常：activated=%d dp=%d sp=%.6f" % [
					_activated_count, _dp.get_dp(), _controller.get_sp(),
				])
			_teardown_skill()
			_poll_stage = 0
			_advance()


# ========== D 前半：物理帧驱动 + 升级暂停（5 断言，最小夹具） ==========

func _tick_d_minimal() -> void:
	match _stage_frame:
		5:
			_build_skill_fixture(true)
		65:
			# f5→f65 活跃 60 帧 = 1.0s。
			if absf(_controller.get_sp() - 1.0) < 0.02:
				_pass("D1 ACTIVE 正常充能：60 帧活跃 → sp≈1")
			else:
				_fail("D1 充能异常：sp=%.4f" % _controller.get_sp())
			_controller.set_action_active(false)
			_pause_sp = _controller.get_sp()
		665:
			# 暂停 600 帧：技力逐位不变、无 DP 收益。
			if _controller.get_sp() == _pause_sp:
				_pass("D2 升级暂停技力冻结：600 帧后逐位等于暂停时刻快照 %.4f" % _pause_sp)
			else:
				_fail("D2 暂停泄漏：%.6f → %.6f" % [
					_pause_sp, _controller.get_sp(),
				])
			if _dp.get_dp() == 0 and _dp_signals.is_empty():
				_pass("D3 暂停期间不获得 DP（无触发、无 dp_changed）")
			else:
				_fail("D3 暂停期 DP 异常：dp=%d signals=%s" % [
					_dp.get_dp(), str(_dp_signals),
				])
			_controller.set_action_active(true)
		725:
			# 恢复 60 帧 = +1.0。
			if absf(_controller.get_sp() - (_pause_sp + 1.0)) < 0.02:
				_pass("D4 恢复后从原 SP 继续：≈快照+1.0")
			else:
				_fail("D4 恢复异常：sp=%.4f（预期 ≈%.4f）" % [
					_controller.get_sp(), _pause_sp + 1.0,
				])
			_controller.set_action_active(false)
			_pause_sp = _controller.get_sp()
		1025:
			_controller.set_action_active(true)
		1325:
			# 第二轮暂停 300 帧 + 恢复 300 帧（=5.0s 活跃）。
			if absf(_controller.get_sp() - (_pause_sp + 5.0)) < 0.02:
				_pass("D5 连续两轮暂停恢复累计正确：只计活跃时间（sp≈%.3f）" % (_pause_sp + 5.0))
			else:
				_fail("D5 累计异常：sp=%.4f（预期 ≈%.4f）" % [
					_controller.get_sp(), _pause_sp + 5.0,
				])
			_teardown_skill()
			_advance()


# ========== D6：波间 INTERMISSION 继续充能（1 断言，集成夹具） ==========

func _tick_d_intermission() -> void:
	match _poll_stage:
		0:
			if _stage_frame == 5:
				_build_world_skill_fixture([
					_make_wave(1, 0.6, 0.3, 8),
					_make_wave(2, 30.0, 0.5, 8),
				], 2.0)
			if _world != null and _world.get_wave_manager().get_state() \
					== WaveManager.State.INTERMISSION:
				_pause_sp = _controller.get_sp()
				_snap_frame = _frame
				_poll_stage = 1
			elif _stage_frame > 400:
				_fail("D6 预备失败：未进入波间（state=%d）" % [
					_world.get_wave_manager().get_state(),
				])
				_teardown_world()
				_advance()
		1:
			if _frame - _snap_frame >= 60:
				var wm := _world.get_wave_manager()
				if wm.get_state() == WaveManager.State.INTERMISSION \
						and absf(_controller.get_sp() - _pause_sp - 1.0) < 0.05:
					_pass("D6 波间 INTERMISSION 继续充能：60 帧 sp +≈1.0（行动保持激活）")
				else:
					_fail("D6 波间充能异常：state=%d sp %.4f → %.4f" % [
						wm.get_state(), _pause_sp, _controller.get_sp(),
					])
				_teardown_world()
				_poll_stage = 0
				_advance()


# ========== D7/D9：死亡链终止与终止态单向门（3 断言，集成夹具） ==========

func _tick_d_fail() -> void:
	match _stage_frame:
		5:
			_build_world_skill_fixture([_make_wave(1, 5.0, 0.5, 8)], 1.0)
		15:
			# 模拟 main.gd 死亡链：冻结行动 + 永久终止。
			_player.die()
			_world.set_action_active(false)
			_world.stop_run()
			_pause_sp = _controller.get_sp()
		25:
			if _controller.is_terminated() and _controller.get_sp() == _pause_sp \
					and _dp.get_dp() == 0:
				_pass("D7 玩家死亡链：充能永久终止、SP 冻结、DP 无新增")
			else:
				_fail("D7 死亡链异常：terminated=%s sp=%.6f→%.6f dp=%d" % [
					str(_controller.is_terminated()), _pause_sp,
					_controller.get_sp(), _dp.get_dp(),
				])
		145:
			if _controller.get_sp() == _pause_sp:
				_pass("D7 失败界面长时间停留不积累技力（120 帧后仍冻结）")
			else:
				_fail("D7 长停留泄漏：%.6f" % _controller.get_sp())
		150:
			_world.set_action_active(true)
		270:
			# 失败后恢复行动：终止态单向门——充能不得复活。
			if _controller.get_sp() == _pause_sp and _dp.get_dp() == 0:
				_pass("D9 失败后 set_action_active(true) 不能恢复充能（SP/DP 不变）")
			else:
				_fail("D9 终止态被复活：sp=%.6f dp=%d" % [
					_controller.get_sp(), _dp.get_dp(),
				])
			_teardown_world()
			_advance()


# ========== D8/D10：完成链终止 + DP 保持 + 重开归零（4 断言，集成夹具） ==========

func _tick_d_complete() -> void:
	match _poll_stage:
		0:
			if _stage_frame == 5:
				_build_world_skill_fixture([
					_make_wave(1, 0.5, 0.1, 4),
					_make_wave(2, 0.5, 0.1, 4),
					_make_wave(3, 0.5, 0.1, 4),
				], 0.3)
				# 立即攒满一轮技力：触发 → DP=6（完成前的最终收益）。
				_controller.advance_time(30.0)
			if _world != null and _world.get_wave_manager().get_state() \
					== WaveManager.State.COMPLETED:
				if _dp.get_dp() == 6 and _controller.is_terminated():
					_pass("D8 五波完成链：充能终止、DP 保持最终值 6（不重置）")
				else:
					_fail("D8 完成链异常：dp=%d terminated=%s" % [
						_dp.get_dp(), str(_controller.is_terminated()),
					])
				_pause_sp = _controller.get_sp()
				_snap_frame = _frame
				_poll_stage = 1
			elif _stage_frame > 400:
				_fail("D8 预备失败：未进入 COMPLETED")
				_teardown_world()
				_advance()
		1:
			if _frame - _snap_frame >= 120:
				if _controller.get_sp() == _pause_sp and _dp.get_dp() == 6:
					_pass("D8 完成后 120 帧技力冻结、DP 保持 6")
				else:
					_fail("D8 完成后异常：sp %.6f→%.6f dp=%d" % [
						_pause_sp, _controller.get_sp(), _dp.get_dp(),
					])
				_teardown_world()
				_poll_stage = 2
		2:
			# D10：重新开始 = 全新装配实例 → SP=0、DP=0。
			_build_world_skill_fixture([_make_wave(1, 0.5, 0.1, 4)], 0.3)
			if _controller.get_sp() == 0.0 and _dp.get_dp() == 0:
				_pass("D10 重新开始（全新装配）：SP=0、DP=0")
			else:
				_fail("D10 重开异常：sp=%.4f dp=%d" % [
					_controller.get_sp(), _dp.get_dp(),
				])
			_teardown_world()
			_poll_stage = 0
			_advance()


# ========== E 组：HUD 技力/DP/发动提示/布局（10 断言） ==========

func _tick_e_hud() -> void:
	match _stage_frame:
		5:
			_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
			root.add_child(_hud)
		10:
			_hud.update_skill_sp(10.0, 30.0)
			if _hud.get_skill_text().contains("技力 10/30"):
				_pass("E1 技力文本更新：冲锋号令·α型　技力 10/30")
			else:
				_fail("E1 技力文本异常：%s" % _hud.get_skill_text())
			if absf(_hud.get_skill_bar_ratio() - 10.0 / 30.0) < 0.001:
				_pass("E2 充能条比例正确：≈0.333")
			else:
				_fail("E2 比例异常：%.4f" % _hud.get_skill_bar_ratio())
			_hud.update_dp(6)
			if _hud.get_dp_text() == "DP 6":
				_pass("E3 DP 文本更新：DP 6")
			else:
				_fail("E3 DP 文本异常：%s" % _hud.get_dp_text())
			_hud.show_skill_activated(null)
			if _hud.is_skill_alert_visible():
				_pass("E4 技能发动提示显示")
			else:
				_fail("E4 提示未显示")
		20:
			_hud.set_action_active(false)
			_alert_snap = _hud.get_skill_alert_time_left()
		80:
			if _hud.get_skill_alert_time_left() == _alert_snap \
					and _hud.is_skill_alert_visible():
				_pass("E6 升级暂停期间提示计时冻结（60 帧逐位不变）")
			else:
				_fail("E6 冻结异常：%.4f → %.4f visible=%s" % [
					_alert_snap, _hud.get_skill_alert_time_left(),
					str(_hud.is_skill_alert_visible()),
				])
			_hud.set_action_active(true)
		190:
			if not _hud.is_skill_alert_visible():
				_pass("E5 恢复后提示正常结束（计时走完自动隐藏）")
			else:
				_fail("E5 提示未结束：%.4f" % _hud.get_skill_alert_time_left())
		195:
			_hud.show_skill_activated(null)
			_hud.show_action_failed()
			if not _hud.is_skill_alert_visible():
				_pass("E7 失败界面出现时技能发动提示隐藏")
			else:
				_fail("E7 失败界面提示未隐藏")
		200:
			_hud.show_skill_activated(null)
			_hud.show_action_complete()
			if not _hud.is_skill_alert_visible():
				_pass("E7 完成界面出现时技能发动提示隐藏")
			else:
				_fail("E7 完成界面提示未隐藏")
		205:
			_hud.show_skill_activated(null)
		210:
			# 布局：技能/DP 行与既有行矩形不重叠；发动提示位于顶部提示带。
			var skill_label := _hud.get_node("%SkillLabel") as Label
			var dp_label := _hud.get_node("%DPLabel") as Label
			var health_label := _hud.get_node("%HealthLabel") as Label
			var level_label := _hud.get_node("%LevelLabel") as Label
			var stats_label := _hud.get_node("%StatsLabel") as Label
			var alert_label := _hud.get_node("%SkillAlertLabel") as Label
			var rows_ok := not skill_label.get_global_rect().intersects(
					health_label.get_global_rect()) \
				and not dp_label.get_global_rect().intersects(
					level_label.get_global_rect()) \
				and not dp_label.get_global_rect().intersects(
					skill_label.get_global_rect())
			if rows_ok:
				_pass("E8 HUD 行布局：技能/DP 行与生命/等级行矩形互不重叠")
			else:
				_fail("E8 行布局重叠")
			var alert_rect := alert_label.get_global_rect()
			var alert_ok := not alert_rect.intersects(stats_label.get_global_rect()) \
				and alert_rect.position.y >= 0.0 and alert_rect.end.y < 60.0
			if alert_ok:
				_pass("E8 发动提示位于顶部提示带（y<60）、不遮挡属性行")
			else:
				_fail("E8 提示位置异常：%s" % str(alert_rect))
			_teardown_world()
			_stage = Stage.DONE
			_finish()


# ========== 夹具 ==========

## 构造最小技能夹具：玩家 + 控制器（玩家子组件，与生产装配一致）+ DP 管理器。
## physics_on=false 时关闭控制器物理帧，用 advance_time 可控推进。
func _build_skill_fixture(physics_on: bool) -> void:
	_teardown_skill()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 300)
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.dp_changed.connect(func(v: int) -> void: _dp_signals.append(v))
	_controller = FangSkillController.new()
	_player.add_child(_controller)
	_controller.setup(_skill_res, _dp)
	_controller.set_action_active(true)
	if not physics_on:
		_controller.set_physics_process(false)
	_controller.skill_activated.connect(
		func(_s: SkillData) -> void: _activated_count += 1
	)
	_controller.sp_changed.connect(
		func(c: float, m: float) -> void: _sp_signals.append([c, m])
	)
	_reset_counters()


## 构造集成夹具：完整 game_world.tscn（真实装配链，含技能系统），
## 替换波次为测试短波。信号连接在 add_child 之后（技能信号首推
## 发生在 _ready 内，计数从本夹具运行期开始统计即可）。
func _build_world_skill_fixture(waves: Array, intermission: float) -> void:
	_teardown_world()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
		.instantiate() as GameWorld
	var wm := _world.get_node("WaveManager") as WaveManager
	var typed: Array[WaveData] = []
	for wave: Variant in waves:
		typed.append(wave as WaveData)
	wm.waves = typed
	wm.intermission_seconds = intermission
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	_world.get_node("Operators").add_child(_player)
	root.add_child(_world)
	_player.global_position = Vector2(640, 360)
	_controller = _world.get_skill_controller()
	_dp = _world.get_dp_manager()
	if _controller == null or _dp == null:
		_fail("集成夹具装配失败：技能控制器或 DP 管理器缺失")
		return
	_controller.skill_activated.connect(
		func(_s: SkillData) -> void: _activated_count += 1
	)
	_controller.sp_changed.connect(
		func(c: float, m: float) -> void: _sp_signals.append([c, m])
	)
	_dp.dp_changed.connect(func(v: int) -> void: _dp_signals.append(v))
	_reset_counters()


func _reset_counters() -> void:
	_activated_count = 0
	_sp_signals.clear()
	_dp_signals.clear()


func _teardown_skill() -> void:
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	_controller = null
	if _dp != null and is_instance_valid(_dp):
		_dp.free()
	_dp = null


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		_world.free()
	_world = null
	_controller = null
	_dp = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	if _hud != null and is_instance_valid(_hud):
		_hud.free()
	_hud = null


func _make_wave(number: int, duration: float, interval: float, max_alive: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	return wave


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2D3][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D3][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2D3] 全部通过")
	else:
		printerr("[P2D3] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
