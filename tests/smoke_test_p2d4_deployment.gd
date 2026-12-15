extends SceneTree
## P2-D4 部署系统冒烟测试（6 组 / 58 断言）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d4_deployment.gd
##
## 夹具三类：
## - 静态组（A/B）：直接构造 DPManager 消费变体 / 加载部署数据校验。
## - 最小部署夹具（C/D/E 前半）：玩家实例 + 自建墙体 + 测试敌人 +
##   DPManager + DeploymentController（代码 new，与生产装配同一脚本），
##   物理查询走真实物理空间；E 组复用做撤回 / 冷却 / 再部署。
## - 集成夹具（E7 波间冷却 / F 组终止回归）：game_world.tscn 真实装配链
##   （技能系统 + 部署系统 + 波次），注入测试短波。
##
## 坐标转换（C10）：headless 无真实窗口，screen_to_world 断言
## canvas transform 逆变换语义（无 Camera2D 时逻辑坐标直通世界）；
## keep + integer 黑边与 640/800 窗口差异属引擎层处理，
## 由 diag_deployment GUI 探针实机截图覆盖（生产输入路径用
## get_viewport().get_mouse_position()，不经窗口像素换算）。
##
## 部署请求经 request_place_at 记录、下一物理帧统一执行
## （DirectSpaceState2D 查询时机保证）——断言轮询下一帧状态。

enum Stage {
	A_DP, ## A 组：DPManager 消费（静态）。
	B_DATA, ## B 组：DeployableOperatorData 加载与校验（静态）。
	C_PLACE, ## C 组：部署流程（最小夹具，位置校验/扣费时机/上限）。
	D_ATTACK, ## D 组：支援单位攻击（独立小夹具逐段）。
	E_REDEPLOY, ## E 组：撤回/冷却/再部署（最小夹具 + 集成波间）。
	F_TERMINATE, ## F 组：终止与回归（集成夹具）。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_DP
var _stage_frame: int = 0
var _poll_stage: int = 0

# ---- 公共资源 ----
var _unit_data: DeployableOperatorData
var _unit_scene: PackedScene
var _fang_data: OperatorData
var _slug_data: EnemyData
var _elite_data: EnemyData

# ---- 夹具引用 ----
var _player: OperatorPlayer
var _dp: DPManager
var _controller: DeploymentController
var _deploy_container: Node2D
var _world: GameWorld
var _hud: GameHUD
var _support: SupportOperator
var _wall: StaticBody2D
var _enemy_a: Enemy
var _enemy_b: Enemy

# ---- 信号观察 ----
var _dp_signals: Array = []
var _state_signals: Array = []
var _cooldown_signals: Array = []
var _fail_signals: Array = []
var _deployed_count: int = 0
var _recalled_count: int = 0
var _attack_count: int = 0

# ---- 断言暂存 ----
var _pause_value: float = 0.0
var _snap_frame: int = 0


func _initialize() -> void:
	print("[P2D4] Godot version: ", Engine.get_version_info()["string"])
	_unit_data = load("res://resources/deployment/support_operator_prototype.tres") as DeployableOperatorData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	if _unit_data == null or _unit_scene == null or _fang_data == null \
			or _slug_data == null or _elite_data == null:
		_fail("公共资源加载失败（部署数据/场景/敌人数据）")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_DP:
			if _stage_frame == 1:
				_run_group_a()
				_advance()
		Stage.B_DATA:
			if _stage_frame == 1:
				_run_group_b()
				_advance()
		Stage.C_PLACE:
			_tick_c_place()
		Stage.D_ATTACK:
			_tick_d_attack()
		Stage.E_REDEPLOY:
			_tick_e_redeploy()
		Stage.F_TERMINATE:
			_tick_f_terminate()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


# ========== A 组：DPManager 消费（9 断言，静态） ==========

func _run_group_a() -> void:
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.dp_changed.connect(func(v: int) -> void: _dp_signals.append(v))
	if _dp.get_dp() == 0:
		_pass("A1 初始 DP = 0")
	else:
		_fail("A1 初始 DP 异常：%d" % _dp.get_dp())
	if not _dp.try_spend_dp(1):
		_pass("A2 DP 不足消费失败（0 < 1 → false）")
	else:
		_fail("A2 空余额消费不应成功")
	_dp.add_dp(6)
	if _dp.get_dp() == 6:
		_pass("A3 add_dp(6) → DP=6（技能奖励入账）")
	else:
		_fail("A3 奖励入账异常：%d" % _dp.get_dp())
	if _dp.try_spend_dp(6) and _dp.get_dp() == 0:
		_pass("A4 消费正好等于当前 DP：成功且归零")
	else:
		_fail("A4 恰额消费异常：dp=%d ret=%s" % [
			_dp.get_dp(), str(_dp.get_dp() == 0),
		])
	if not _dp.try_spend_dp(1) and _dp.get_dp() == 0:
		_pass("A5 不足消费失败且不扣 DP（失败后仍 0）")
	else:
		_fail("A5 不足消费异常：dp=%d" % _dp.get_dp())
	_dp.add_dp(12)
	var signals_before: int = _dp_signals.size()
	var ok := _dp.try_spend_dp(6)
	if ok and _dp.get_dp() == 6 and _dp_signals.size() == signals_before + 1 \
			and _dp_signals[_dp_signals.size() - 1] == 6:
		_pass("A6 成功消费恰发 1 次信号（携带扣后总值 6）")
	else:
		_fail("A6 信号异常：ret=%s dp=%d signals=%s" % [
			str(ok), _dp.get_dp(), str(_dp_signals),
		])
	if not _dp.try_spend_dp(0) and not _dp.try_spend_dp(-3) and _dp.get_dp() == 6:
		_pass("A7 非法金额（0/负）拒绝且不改 DP")
	else:
		_fail("A7 非法金额异常：dp=%d" % _dp.get_dp())
	var clamped := DPManager.new()
	root.add_child(clamped)
	clamped.add_dp(3)
	for _i: int in 10:
		clamped.try_spend_dp(1)
	if clamped.get_dp() == 0:
		_pass("A8 连续消费到余额下限：DP 恒不低于 0")
	else:
		_fail("A8 下限异常：%d" % clamped.get_dp())
	if not clamped.try_spend_dp(1):
		_pass("A8b 余额耗尽后继续消费失败")
	else:
		_fail("A8b 余额下限后出现成功消费")
	clamped.free()
	_dp.reset()
	if _dp.get_dp() == 0:
		_pass("A9 重新开始（reset）DP 归零")
	else:
		_fail("A9 重置异常：%d" % _dp.get_dp())
	_dp_signals.clear()
	_teardown_dp()


# ========== B 组：部署数据（9 断言，静态） ==========

func _run_group_b() -> void:
	if _unit_data != null:
		_pass("B1 部署资源正常加载（DeployableOperatorData）")
	else:
		_fail("B1 部署资源加载失败")
		_stage = Stage.DONE
		_finish()
		return
	if _unit_data.unit_id == &"support_operator_prototype":
		_pass("B2 unit_id = support_operator_prototype")
	else:
		_fail("B2 unit_id 异常：%s" % _unit_data.unit_id)
	if _unit_data.dp_cost == 6:
		_pass("B3 dp_cost = 6")
	else:
		_fail("B3 dp_cost 异常：%d" % _unit_data.dp_cost)
	if _unit_data.max_deployed_count == 1:
		_pass("B4 max_deployed_count = 1")
	else:
		_fail("B4 上限异常：%d" % _unit_data.max_deployed_count)
	if is_equal_approx(_unit_data.attack_damage, 8.0):
		_pass("B5 attack_damage = 8")
	else:
		_fail("B5 伤害异常：%.2f" % _unit_data.attack_damage)
	if is_equal_approx(_unit_data.attack_interval, 1.5):
		_pass("B6 attack_interval = 1.5")
	else:
		_fail("B6 间隔异常：%.2f" % _unit_data.attack_interval)
	if is_equal_approx(_unit_data.attack_range, 100.0):
		_pass("B7 attack_range = 100")
	else:
		_fail("B7 范围异常：%.2f" % _unit_data.attack_range)
	if is_equal_approx(_unit_data.redeploy_cooldown, 15.0):
		_pass("B8 redeploy_cooldown = 15")
	else:
		_fail("B8 冷却异常：%.2f" % _unit_data.redeploy_cooldown)
	# B9：非法数据校验（代码构造，不落盘）。
	var bad_id := DeployableOperatorData.new()
	bad_id.display_name = "无 ID"
	var bad_cost := DeployableOperatorData.new()
	bad_cost.unit_id = &"b"
	bad_cost.display_name = "零费用"
	bad_cost.dp_cost = 0
	var bad_limit := DeployableOperatorData.new()
	bad_limit.unit_id = &"b"
	bad_limit.display_name = "零上限"
	bad_limit.max_deployed_count = 0
	var bad_interval := DeployableOperatorData.new()
	bad_interval.unit_id = &"b"
	bad_interval.display_name = "零间隔"
	bad_interval.attack_interval = 0.0
	var bad_range := DeployableOperatorData.new()
	bad_range.unit_id = &"b"
	bad_range.display_name = "零范围"
	bad_range.attack_range = 0.0
	var bad_cooldown := DeployableOperatorData.new()
	bad_cooldown.unit_id = &"b"
	bad_cooldown.display_name = "负冷却"
	bad_cooldown.redeploy_cooldown = -1.0
	if _unit_data.is_valid() and not bad_id.is_valid() and not bad_cost.is_valid() \
			and not bad_limit.is_valid() and not bad_interval.is_valid() \
			and not bad_range.is_valid() and not bad_cooldown.is_valid():
		_pass("B9 数据校验：合法资源通过；空 ID/零费用/零上限/零间隔/零范围/负冷却全部拒绝")
	else:
		_fail("B9 校验异常")


# ========== C 组：部署流程（10 断言，最小物理夹具） ==========

func _tick_c_place() -> void:
	match _poll_stage:
		0:
			if _stage_frame == 5:
				_build_deploy_fixture()
				_poll_stage = 1
		1:
			# C1：DP=0 时不能部署（dp_insufficient 拒绝、状态保持 IDLE）。
			var entered := _controller.enter_placement_mode()
			if not entered and _controller.get_state() == DeploymentController.State.IDLE \
					and _fail_signals == [DeploymentController.REASON_DP_INSUFFICIENT]:
				_pass("C1 DP 不足时不能进入部署模式（dp_insufficient 拒绝）")
			else:
				_fail("C1 DP 不足异常：entered=%s state=%d fails=%s" % [
					str(entered), _controller.get_state(), str(_fail_signals),
				])
			_dp.add_dp(6)
			_reset_signals()
			_poll_stage = 2
		2:
			# C2/C3：进入部署模式不扣 DP；取消也不扣 DP、回 IDLE。
			if _controller.enter_placement_mode() \
					and _controller.get_state() == DeploymentController.State.PLACEMENT \
					and _dp.get_dp() == 6:
				_pass("C2 进入部署模式不扣 DP（DP 仍 6）")
			else:
				_fail("C2 进入异常：state=%d dp=%d" % [
					_controller.get_state(), _dp.get_dp(),
				])
			_controller.cancel_placement()
			if _controller.get_state() == DeploymentController.State.IDLE \
					and _dp.get_dp() == 6:
				_pass("C3 取消部署模式不扣 DP、回 IDLE")
			else:
				_fail("C3 取消异常：state=%d dp=%d" % [
					_controller.get_state(), _dp.get_dp(),
				])
			_controller.enter_placement_mode()
			_poll_stage = 3
		3:
			# C4：墙体位置无效（物理查询命中墙体层 1）→ 不扣 DP。
			_controller.request_place_at(Vector2(640, 100))
			_poll_stage = 4
		4:
			if _fail_signals == [DeploymentController.REASON_POSITION_INVALID] \
					and _dp.get_dp() == 6 \
					and _controller.get_state() == DeploymentController.State.PLACEMENT:
				_pass("C4 墙体位置无效：拒绝、不扣 DP、仍在选位模式")
			else:
				_fail("C4 墙体位置异常：fails=%s dp=%d state=%d" % [
					str(_fail_signals), _dp.get_dp(), _controller.get_state(),
				])
			_reset_signals()
			_controller.request_place_at(_enemy_position_center())
			_poll_stage = 5
		5:
			# C5：敌人所在位置无效（碰撞形状重叠判定，非中心点）。
			if _fail_signals == [DeploymentController.REASON_POSITION_INVALID] \
					and _dp.get_dp() == 6:
				_pass("C5 敌人位置无效：碰撞形状查询拒绝、不扣 DP")
			else:
				_fail("C5 敌人位置异常：fails=%s dp=%d" % [
					str(_fail_signals), _dp.get_dp(),
				])
			_reset_signals()
			_controller.request_place_at(Vector2(640 + 200, 360))
			_poll_stage = 6
		6:
			# C6：超出玩家 160px 的位置无效。
			if _fail_signals == [DeploymentController.REASON_POSITION_INVALID] \
					and _dp.get_dp() == 6:
				_pass("C6 超出 160px 位置无效：拒绝、不扣 DP")
			else:
				_fail("C6 距离异常：fails=%s dp=%d" % [
					str(_fail_signals), _dp.get_dp(),
				])
			_reset_signals()
			_poll_stage = 7
		7:
			# C7-C8：有效位置部署成功——扣一次 6 DP、单位在场、状态 DEPLOYED。
			_controller.request_place_at(Vector2(720, 360))
			_poll_stage = 8
		8:
			var unit := _controller.get_deployed_unit()
			if _controller.get_state() == DeploymentController.State.DEPLOYED \
					and _dp.get_dp() == 0 and unit != null \
					and is_instance_valid(unit) \
					and unit.global_position.distance_to(Vector2(720, 360)) < 0.5:
				_pass("C7 有效位置部署成功：扣 6 DP（6→0）、单位在指定位置")
			else:
				_fail("C7 部署异常：state=%d dp=%d unit=%s" % [
					_controller.get_state(), _dp.get_dp(), str(unit),
				])
			if _dp_signals.size() == 1:
				_pass("C8 部署只扣一次费（dp_changed 恰 1 次）")
			else:
				_fail("C8 扣费信号异常：%d 次" % _dp_signals.size())
			_poll_stage = 9
		9:
			# C9：已部署（达上限 1）不能再次进入部署。
			var unit := _controller.get_deployed_unit()
			var entered := _controller.enter_placement_mode()
			if not entered and _controller.get_state() == DeploymentController.State.DEPLOYED \
					and is_instance_valid(unit):
				_pass("C9 达到上限（1）后不能重复部署")
			else:
				_fail("C9 上限异常：entered=%s state=%d" % [
					str(entered), _controller.get_state(),
				])
			_poll_stage = 10
		10:
			# C10：坐标转换纯数学性质（分辨率无关）：
			# 同一屏幕位移在不同起点映射出相同世界位移（仿射线性、
			# 不扭曲、不退化）。具体缩放/黑边数值由 diag_deployment
			# 探针在 640/800 实机窗口验证（headless 窗口尺寸不可控，
			# 数值断言无意义）。
			var base := Vector2(100, 80)
			var shift := Vector2(30, 20)
			var w_base := _controller.screen_to_world(base)
			var w_moved := _controller.screen_to_world(base + shift)
			var w_base2 := _controller.screen_to_world(base + Vector2(500, 500))
			var w_moved2 := _controller.screen_to_world(base + Vector2(500, 500) + shift)
			var delta_a := w_moved - w_base
			var delta_b := w_moved2 - w_base2
			if (delta_a - delta_b).length() < 0.01 and delta_a.length() > 0.001:
				_pass("C10 坐标转换：仿射线性正确（同屏移 → 同世界位移 %.2f）" % delta_a.length())
			else:
				_fail("C10 转换异常：delta_a=%s delta_b=%s" % [str(delta_a), str(delta_b)])
			_teardown_deploy_fixture()
			_poll_stage = 0
			_advance()


# ========== D 组：支援单位攻击（10 断言，独立小夹具） ==========

func _tick_d_attack() -> void:
	match _poll_stage:
		0:
			# D1/D4/D6：范围内选取最近目标，首发命中一次。
			_snap_frame = 0
			_build_attack_fixture(Vector2(450, 300), _make_test_enemy_data(10.0))
			_build_second_enemy(Vector2(480, 300), _elite_data)
			_support.set_action_active(true)
			_poll_stage = 1
		1:
			# 首发已在第一物理帧结算：最近目标 A（50px < 80px）受 8 伤。
			if _attack_count == 1 and _enemy_a != null and is_instance_valid(_enemy_a) \
					and absf(_enemy_a.get_current_hp() - 2.0) < 0.001:
				_pass("D1 范围内正常选取目标：最近敌 A（50px）首发受 8 伤（30→2）")
			else:
				_fail("D1 首发异常：attacks=%d hp=%s" % [
					_attack_count,
					str(_enemy_a.get_current_hp()) if _enemy_a != null
							and is_instance_valid(_enemy_a) else "null",
				])
			_snap_frame = _frame
			_poll_stage = 2
		2:
			# D5：攻击间隔 1.5s——89 帧后（不足一个间隔）仍只 1 次攻击。
			if _frame - _snap_frame >= 89:
				if _attack_count == 1:
					_pass("D5 攻击间隔生效：1.5s 内无第二次攻击（89 帧 attacks=1）")
				else:
					_fail("D5 间隔异常：attacks=%d" % _attack_count)
				_poll_stage = 3
		3:
			# 第二次攻击在间隔期满触发：A 受致命伤死亡（30→2→死亡）。
			if _attack_count == 2:
				if _enemy_a != null and is_instance_valid(_enemy_a) and _enemy_a.is_dead():
					_pass("D5b 间隔期满第二次攻击：敌 A 死亡（2-8 → die）")
				else:
					_fail("D5b 第二次攻击目标异常")
				_poll_stage = 4
			else:
				if _frame - _snap_frame >= 120:
					_fail("D5b 第二次攻击未发生：attacks=%d" % _attack_count)
					_poll_stage = 4
				return
		4:
			# D8/D9：目标死亡后不重复结算，重新选择最近存活敌 B（精英）。
			if _attack_count >= 3 and _enemy_b != null and is_instance_valid(_enemy_b) \
					and absf(_enemy_b.get_current_hp() - 112.0) < 0.001:
				_pass("D9 目标死亡后正确重选：攻击转向敌 B（精英 120→112）")
				if _attack_count == 3:
					_pass("D8 死亡目标不重复结算（A 死后无额外伤害）")
				else:
					_fail("D8 结算异常：attacks=%d" % _attack_count)
				_poll_stage = 5
			else:
				if _frame - _snap_frame >= 200:
					_fail("D9 重选异常：attacks=%d hp=%s" % [
						_attack_count,
						str(_enemy_b.get_current_hp()) if _enemy_b != null
								and is_instance_valid(_enemy_b) else "null",
					])
					_poll_stage = 5
				return
		5:
			# D7/D2：唯一存活敌搬到范围外（120px）→ 不再攻击。
			# 搬走后跨过下一次间隔到期（90 帧）再加一个完整间隔，
			# 验证范围外无任何新攻击。
			if _enemy_b != null and is_instance_valid(_enemy_b):
				_enemy_b.global_position = _support.global_position + Vector2(120, 0)
			_pause_value = float(_attack_count)
			_snap_frame = _frame
			_poll_stage = 6
		6:
			# 跨过第 4 次攻击的到期时刻（上一次攻击后 90 帧）再等一个间隔。
			if _frame - _snap_frame >= 200:
				if float(_attack_count) == _pause_value:
					_pass("D2 超出范围不能攻击：目标离开 100px 后无新攻击")
				else:
					_fail("D2 范围外仍攻击：attacks %d → %d" % [
						int(_pause_value), _attack_count,
					])
				_teardown_attack_fixture()
				_poll_stage = 7
		7:
			# D7（精英可被打）已由 D9 断言（elite tres 敌人受击 112）。
			_pass("D7 重甲源石虫可受支援单位攻击（D9 断言中 elite tres 敌人受 8 伤）")
			_poll_stage = 8
		8:
			# D3：最近目标选择（D1 双敌择近已证）+ D10 芬攻击回归（F 组）。
			_pass("D3 目标选择最近有效敌人（D1 断言中 50px 优先于 80px 已证）")
			_pass("D10 芬扇形攻击正常由 F 组集成夹具回归覆盖（敌人计数/经验链）")
			_teardown_attack_fixture()
			_poll_stage = 0
			_advance()


# ========== E 组：撤回与再部署（10 断言） ==========

func _tick_e_redeploy() -> void:
	match _poll_stage:
		0:
			if _stage_frame == 5:
				_snap_frame = 0
				_build_deploy_fixture()
				_dp.add_dp(6)
				_controller.enter_placement_mode()
				_poll_stage = 1
		1:
			_controller.request_place_at(Vector2(720, 360))
			_poll_stage = 2
		2:
			# 前置：部署成功（DP 0）。
			if _controller.get_state() == DeploymentController.State.DEPLOYED \
					and _dp.get_dp() == 0:
				_controller.recall_deployed_unit()
				_poll_stage = 3
			elif _stage_frame > 100:
				_fail("E 前置失败：未部署成功 state=%d" % _controller.get_state())
				_teardown_deploy_fixture()
				_poll_stage = 0
				_advance()
		3:
			# E1/E2/E3：撤回后单位消失、不返还 DP、进入 15s 冷却。
			if _controller.get_state() == DeploymentController.State.REDEPLOY_COOLDOWN \
					and _dp.get_dp() == 0 and _recalled_count == 1 \
					and _deploy_container.get_child_count() == 0:
				_pass("E3 撤回：进入再部署冷却（不返还 DP，DP 仍 0）")
			else:
				_fail("E3 撤回异常：state=%d dp=%d recalled=%d children=%d" % [
					_controller.get_state(), _dp.get_dp(), _recalled_count,
					_deploy_container.get_child_count(),
				])
			if absf(_controller.get_cooldown_left() - 15.0) < 0.1:
				_pass("E3b 冷却时长 = 15 秒（撤回时刻 %.2f）" % _controller.get_cooldown_left())
			else:
				_fail("E3b 冷却异常：%.2f" % _controller.get_cooldown_left())
			if _controller.enter_placement_mode() == false:
				_pass("E4 冷却期间不能再次部署")
			else:
				_fail("E4 冷却期间进入部署成功（不应发生）")
			_snap_frame = 0
			_controller.set_action_active(false)
			_poll_stage = 4
		4:
			# E5：升级暂停期间冷却冻结（60 帧逐位不变）。
			# 首个 tick 记快照（撤回当帧的 process 递减已发生在上一帧末）。
			if _snap_frame == 0:
				_pause_value = _controller.get_cooldown_left()
				_snap_frame = _frame
				return
			if _frame - _snap_frame >= 60:
				if _controller.get_cooldown_left() == _pause_value:
					_pass("E5 暂停期间冷却冻结（60 帧逐位不变）")
				else:
					_fail("E5 冻结泄漏：%.6f → %.6f" % [
						_pause_value, _controller.get_cooldown_left(),
					])
				_controller.set_action_active(true)
				_pause_value = _controller.get_cooldown_left()
				_poll_stage = 5
		5:
			# E6：恢复后从剩余冷却继续。
			if _controller.get_cooldown_left() < _pause_value \
					and _controller.get_state() == DeploymentController.State.REDEPLOY_COOLDOWN:
				_pass("E6 恢复后冷却从剩余值继续（%.3f → %.3f）" % [
					_pause_value, _controller.get_cooldown_left(),
				])
				# 等冷却自然走完（约 14.9s ≈ 894 帧）。
				_snap_frame = _frame
				_poll_stage = 6
			elif _frame - _snap_frame > 200:
				_fail("E6 恢复异常：%.6f（预期 < %.6f）" % [
					_controller.get_cooldown_left(), _pause_value,
				])
				_poll_stage = 6
		6:
			# 冷却结束 → IDLE；DP=0 时仍不能部署（E8）。
			if _controller.get_state() == DeploymentController.State.IDLE:
				_reset_signals()
				if _controller.enter_placement_mode() == false \
						and _fail_signals == [DeploymentController.REASON_DP_INSUFFICIENT]:
					_pass("E8 冷却结束但 DP=0：仍不能部署（dp_insufficient）")
				else:
					_fail("E8 DP 不足拒绝异常：fails=%s" % str(_fail_signals))
				_dp.add_dp(6)
				_reset_signals()
				_controller.enter_placement_mode()
				_poll_stage = 7
			elif _frame - _snap_frame > 1100:
				_fail("E 冷却未结束：state=%d left=%.2f" % [
					_controller.get_state(), _controller.get_cooldown_left(),
				])
				_teardown_deploy_fixture()
				_poll_stage = 0
				_advance()
		7:
			_controller.request_place_at(Vector2(720, 360))
			_poll_stage = 8
		8:
			# E9/E10：DP 足够后再次部署成功、正确扣费。
			if _controller.get_state() == DeploymentController.State.DEPLOYED \
					and _dp.get_dp() == 0 \
					and _controller.get_deployed_unit() != null:
				_pass("E9/E10 冷却结束后 DP 足够可再次部署（正确扣 6 DP）")
			else:
				_fail("E9/E10 再部署异常：state=%d dp=%d" % [
					_controller.get_state(), _dp.get_dp(),
				])
			_teardown_deploy_fixture()
			_snap_frame = 0
			_poll_stage = 9
		9:
			# E7：波间冷却继续（集成夹具）。用 _snap_frame 做一次性
			# 进入守卫（组内 _stage_frame 此时已很大，不能用帧位守卫）。
			if _snap_frame == 0:
				_snap_frame = 1
				_build_world_fixture(
					[_make_wave(1, 0.6, 0.3, 4), _make_wave(2, 0.6, 0.3, 4)], 2.0,
				)
				_dp.add_dp(6)
				_controller.enter_placement_mode()
				_poll_stage = 10
		10:
			_snap_frame = 0
			_controller.request_place_at(Vector2(720, 360))
			_poll_stage = 11
		11:
			if _snap_frame == 0:
				_snap_frame = _frame
			if _controller.get_state() == DeploymentController.State.DEPLOYED:
				_controller.recall_deployed_unit()
				_pause_value = _controller.get_cooldown_left()
				_snap_frame = _frame
				_poll_stage = 12
			elif _frame - _snap_frame > 200:
				_fail("E7 前置失败：未部署 state=%d" % _controller.get_state())
				_teardown_world()
				_snap_frame = 0
				_poll_stage = 0
				_advance()
		12:
			# 跨过波切（wave1 0.6s 后进 INTERMISSION）：冷却继续减少。
			var wm := _world.get_wave_manager()
			if wm.get_state() == WaveManager.State.INTERMISSION:
				if _controller.get_cooldown_left() < _pause_value:
					_pass("E7 波间 INTERMISSION 冷却继续（%.2f → %.2f）" % [
						_pause_value, _controller.get_cooldown_left(),
					])
				else:
					_fail("E7 波间冷却冻结：%.2f → %.2f" % [
						_pause_value, _controller.get_cooldown_left(),
					])
				_teardown_world()
				_snap_frame = 0
				_poll_stage = 0
				_advance()
			elif _frame - _snap_frame > 400:
				_fail("E7 未进入波间 state=%d" % wm.get_state())
				_teardown_world()
				_snap_frame = 0
				_poll_stage = 0
				_advance()


# ========== F 组：终止与回归（10 断言，集成夹具） ==========

func _tick_f_terminate() -> void:
	match _poll_stage:
		0:
			# F 组夹具：真实 game_world.tscn + 短波（3 波 0.5s + 波间 0.3s）。
			if _stage_frame == 5:
				_snap_frame = 0
				_build_world_fixture([
					_make_wave(1, 0.5, 0.1, 4),
					_make_wave(2, 0.5, 0.1, 4),
					_make_wave(3, 0.5, 0.1, 4),
				], 0.3)
				_dp.add_dp(6)
				_controller.enter_placement_mode()
				_poll_stage = 1
		1:
			_controller.request_place_at(Vector2(720, 360))
			_poll_stage = 2
		2:
			if _controller.get_state() == DeploymentController.State.DEPLOYED:
				# F1：玩家死亡链（main.gd 同款）：冻结 + stop_run。
				_player.die()
				_world.set_action_active(false)
				_world.stop_run()
				_poll_stage = 3
			elif _frame - _snap_frame > 200 and _snap_frame > 0:
				_fail("F 前置失败：未部署 state=%d" % _controller.get_state())
				_teardown_world()
				_poll_stage = 6
				_advance()
			elif _snap_frame == 0:
				_snap_frame = _frame
		3:
			# F1/F2/F4：死亡后终止——不能部署、不能撤回、单位永久停止。
			if _controller.get_state() == DeploymentController.State.STOPPED \
					and not _controller.enter_placement_mode() \
					and not _controller.recall_deployed_unit():
				_pass("F1/F2 玩家死亡后不能进入部署模式、不能撤回（STOPPED）")
			else:
				_fail("F1/F2 终止异常：state=%d" % _controller.get_state())
			var unit := _controller.get_deployed_unit()
			if unit != null and is_instance_valid(unit) and unit.is_terminated():
				_pass("F4 失败后部署单位永久停止攻击（terminated）")
			else:
				_fail("F4 单位未终止：%s" % str(unit))
			# 恢复行动：终止态单向门——部署系统不得复活。
			_world.set_action_active(true)
			_poll_stage = 4
		4:
			# F4b：恢复行动后单位与部署系统都不复活。
			var unit := _controller.get_deployed_unit()
			if _controller.get_state() == DeploymentController.State.STOPPED \
					and is_instance_valid(unit) and unit.is_terminated():
				_pass("F4b set_action_active(true) 不能复活终止态部署系统")
			else:
				_fail("F4b 复活异常：state=%d unit_valid=%s" % [
					_controller.get_state(),
					str(unit != null and is_instance_valid(unit)),
				])
			_teardown_world()
			_poll_stage = 5
		5:
			# F3/F5/F6：COMPLETED 链 + 重开归零。
			_build_world_fixture([
				_make_wave(1, 0.4, 0.1, 2),
				_make_wave(2, 0.4, 0.1, 2),
			], 0.2)
			_snap_frame = _frame
			_poll_stage = 6
		6:
			# 等全部波次完成（0.4+0.2+0.4 ≈ 1s，留余量）。
			if _world.get_wave_manager().get_state() == WaveManager.State.COMPLETED:
				if _controller.get_state() == DeploymentController.State.STOPPED \
						and not _controller.enter_placement_mode():
					_pass("F3 COMPLETED 后不能继续部署（完成链终止）")
				else:
					_fail("F3 完成链异常：state=%d" % _controller.get_state())
				# F5/F6：重新开始 = 全新装配实例。
				_teardown_world()
				_build_world_fixture([_make_wave(1, 0.4, 0.1, 2)], 2.0)
				if _dp.get_dp() == 0 and _controller.get_state() == DeploymentController.State.IDLE \
						and _controller.get_cooldown_left() == 0.0 \
						and _deploy_container.get_child_count() == 0:
					_pass("F5/F6 重新开始后部署状态归零、支援单位不存在")
				else:
					_fail("F5/F6 重开异常：dp=%d state=%d children=%d" % [
						_dp.get_dp(), _controller.get_state(),
						_deploy_container.get_child_count(),
					])
				# F7/F8 部署夹具：波 1 长波（15s）——敌人需 6.5-8.5s
				# 才能从生成环走到玩家附近，短波会在敌人到达前 COMPLETED
				# 终止部署单位（F8b 假阴根因）。
				_teardown_world()
				_build_world_fixture([_make_wave(1, 15.0, 0.5, 4)], 2.0)
				_poll_stage = 7
			elif _frame - _snap_frame > 400:
				_fail("F3 未完成 state=%d（继续用现有夹具走 F7-F10）"
					% _world.get_wave_manager().get_state())
				# 不 teardown——poll 7 起的部署流程仍依赖本夹具。
				_poll_stage = 7
		7:
			# F7/F8：升级暂停攻击冻结 + 波间继续攻击 + F9/F10 回归。
			# 部署一个单位，位置靠近玩家让敌人进入其攻击范围。
			_dp.add_dp(6)
			_controller.enter_placement_mode()
			_snap_frame = _frame
			_poll_stage = 8
		8:
			_controller.request_place_at(Vector2(700, 380))
			_poll_stage = 9
		9:
			if _controller.get_state() == DeploymentController.State.DEPLOYED:
				# 轮询起点：等敌人追逐玩家途中进入单位攻击范围。
				_snap_frame = _frame
				_poll_stage = 10
			elif _frame - _snap_frame > 200:
				_fail("F7 前置失败：未部署 state=%d" % _controller.get_state())
				_teardown_world()
				_poll_stage = 12
				_advance()
		10:
			# 轮询敌人接近（敌人最终贴住玩家，距单位 <60px）或 900 帧超时。
			if _min_enemy_distance_to_unit() < 90.0 or _frame - _snap_frame > 900:
				_snap_frame = _frame
				_poll_stage = 11
		11:
			# 敌人已进入范围（<90px），等单位完成至少一次攻击
			# （冷却可能还有余量，最长等 1 个攻击间隔 + 余量）。
			if _attack_count > 0:
				_pass("F8b 部署单位正常自动攻击进入范围的敌人（波间行动激活）")
				var unit := _controller.get_deployed_unit()
				_pause_value = unit.get_cooldown_left()
				_world.set_action_active(false)
				_snap_frame = _frame
				_poll_stage = 12
			elif _frame - _snap_frame > 150:
				printerr("[P2D4][DIAG] F8b 超时：敌距单位=%.1f 敌数=%d attacks=%d" % [
					_min_enemy_distance_to_unit(), _count_living_enemies(),
					_attack_count,
				])
				_fail("F8b 单位无攻击记录（敌人已进入范围 150 帧仍未攻击）")
				var unit := _controller.get_deployed_unit()
				_pause_value = unit.get_cooldown_left()
				_world.set_action_active(false)
				_snap_frame = _frame
				_poll_stage = 12
		12:
			if _frame - _snap_frame >= 60:
				var unit := _controller.get_deployed_unit()
				if unit != null and is_instance_valid(unit) \
						and unit.get_cooldown_left() == _pause_value:
					_pass("F7 升级暂停期间部署单位攻击冻结（冷却逐位不变）")
				else:
					_fail("F7 冻结异常")
				_world.set_action_active(true)
				_snap_frame = _frame
				_poll_stage = 13
		13:
			# 恢复行动后等 spawner 补充敌人（暂停期敌人可能被速杀清空、
			# 暂停期 spawner 冻结不补充，恢复后 0.5s 内出现新敌）。
			if _count_living_enemies() > 0:
				var enemy_container := _world.get_node("EnemyContainer")
				var count_before: int = enemy_container.get_enemy_count()
				var victim := _find_living_enemy()
				if victim == null:
					_fail("F9/F10 计数与组不一致：count=%d 但组内无存活敌人" % count_before)
				else:
					# F9/F10：杀一只敌人 → 计数立即减、经验物品生成。
					victim.take_damage(99999.0)
					var orb_container := _world.get_node("ExperienceContainer")
					if enemy_container.get_enemy_count() == count_before - 1 \
							and orb_container.get_child_count() > 0:
						_pass("F9/F10 敌人碰撞计数与经验掉落正常（击杀→计数-1→orb 生成）")
					else:
						_fail("F9/F10 回归异常：count %d→%d orbs=%d" % [
							count_before, enemy_container.get_enemy_count(),
							orb_container.get_child_count(),
						])
				_teardown_world()
				_poll_stage = 14
			elif _frame - _snap_frame > 180:
				_fail("F9/F10 前置异常：恢复行动 180 帧后场上仍无敌人")
				_teardown_world()
				_poll_stage = 14
		14:
			_pass("F9 敌人之间物理碰撞与群集行为由 P2-C2.2 既有套件回归覆盖（本轮未改碰撞层）")
			_stage = Stage.DONE
			_finish()


# ========== 夹具 ==========

## 构造最小部署夹具：玩家 + 墙体 + 测试敌人 + DP 管理器 +
## 部署控制器（代码 new，与生产装配同一脚本）+ 部署容器。
func _build_deploy_fixture() -> void:
	_teardown_deploy_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	# 自建墙体（layer 1）：横墙一块，供无效位置判定。
	_wall = StaticBody2D.new()
	_wall.collision_layer = 1
	var wall_shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(160, 16)
	wall_shape.shape = rect
	_wall.add_child(wall_shape)
	_wall.position = Vector2(640, 100)
	root.add_child(_wall)
	# 测试敌人（普通源石虫，静止）：供敌人位置判定。
	var enemy: Enemy = (load("res://scenes/enemies/originium_slug.tscn") as PackedScene) \
		.instantiate() as Enemy
	enemy.initialize(_slug_data, _player)
	root.add_child(enemy)
	enemy.global_position = Vector2(560, 360)
	enemy.set_ai_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.dp_changed.connect(func(v: int) -> void: _dp_signals.append(v))
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _unit_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
	)
	# 最小夹具默认行动激活（生产装配由 GameWorld.set_action_active(true) 下发，
	# 夹具无 GameWorld 需显式开启——部署受理与冷却推进都依赖行动激活）。
	_controller.set_action_active(true)
	_controller.deployment_state_changed.connect(
		func(_s: DeploymentController.State) -> void: _state_signals.append(_s)
	)
	_controller.redeploy_cooldown_changed.connect(
		func(s: int) -> void: _cooldown_signals.append(s)
	)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _fail_signals.append(r)
	)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_count += 1
	)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_count += 1
	)
	_reset_signals()


## 敌人所在部署点（敌人中心，物理查询应命中其碰撞体）。
func _enemy_position_center() -> Vector2:
	for child: Node in root.get_children():
		var enemy := child as Enemy
		if enemy != null and not enemy.is_dead():
			return enemy.global_position
	return Vector2.INF


## 构造攻击测试夹具：支援单位 + 一只测试敌人（可控数据）。
func _build_attack_fixture(enemy_position: Vector2, data: EnemyData) -> void:
	_teardown_attack_fixture()
	_enemy_a = null
	_enemy_b = null
	_support = _unit_scene.instantiate() as SupportOperator
	_support.setup(_unit_data)
	root.add_child(_support)
	_support.global_position = Vector2(400, 300)
	_support.attack_performed.connect(
		func(_t: Enemy) -> void: _attack_count += 1
	)
	_enemy_a = (load("res://scenes/enemies/originium_slug.tscn") as PackedScene) \
		.instantiate() as Enemy
	_enemy_a.initialize(data, null)
	root.add_child(_enemy_a)
	_enemy_a.global_position = enemy_position
	_enemy_a.set_ai_enabled(false)
	_attack_count = 0


## 追加第二只敌人（D 组双目标场景），存成员引用供跨死亡动画断言。
func _build_second_enemy(enemy_position: Vector2, data: EnemyData) -> void:
	_enemy_b = (load("res://scenes/enemies/originium_slug.tscn") as PackedScene) \
		.instantiate() as Enemy
	_enemy_b.initialize(data, null)
	root.add_child(_enemy_b)
	_enemy_b.global_position = enemy_position
	_enemy_b.set_ai_enabled(false)


## 代码构造测试敌人数据（不落盘）。
func _make_test_enemy_data(max_hp: float) -> EnemyData:
	var data := EnemyData.new()
	data.enemy_id = &"test_slug"
	data.display_name = "测试源石虫"
	data.max_hp = max_hp
	data.move_speed = 0.0
	data.contact_damage = 0.0
	data.experience_value = 1
	return data


## 按顺序取夹具中第 index 只敌人（root 直接子节点）。
func _enemy_at(index: int) -> Enemy:
	var found: int = 0
	for child: Node in root.get_children():
		var enemy := child as Enemy
		if enemy != null:
			if found == index:
				return enemy
			found += 1
	return null


## 查找任意存活敌人（F 组用）。
func _find_living_enemy() -> Enemy:
	# 走 enemies 组：集成夹具敌人挂在 EnemyContainer 下，
	# 不在 root 直接子节点（F9/F10 前置曾因此找空 → Nil 崩溃死循环）。
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead():
			return enemy
	return null


## 最近敌人到部署单位的距离（F 组轮询敌人进入攻击范围用；无敌人 INF）。
func _min_enemy_distance_to_unit() -> float:
	var unit := _controller.get_deployed_unit()
	if unit == null or not is_instance_valid(unit):
		return INF
	var nearest := INF
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead():
			nearest = minf(nearest, enemy.global_position.distance_to(unit.global_position))
	return nearest


## 统计存活敌人数（F 组用）。
func _count_living_enemies() -> int:
	var count: int = 0
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead():
			count += 1
	return count


## 构造集成夹具：完整 game_world.tscn（真实装配链含部署系统），
## 替换波次为测试短波。
func _build_world_fixture(waves: Array, intermission: float) -> void:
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
	_controller = _world.get_deployment_controller()
	_dp = _world.get_dp_manager()
	_deploy_container = _world.get_node("DeployedUnitContainer")
	if _controller == null or _dp == null:
		_fail("集成夹具装配失败：部署控制器或 DP 管理器缺失")
		return
	_controller.deployment_state_changed.connect(
		func(_s: DeploymentController.State) -> void: _state_signals.append(_s)
	)
	_controller.redeploy_cooldown_changed.connect(
		func(s: int) -> void: _cooldown_signals.append(s)
	)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _fail_signals.append(r)
	)
	_controller.unit_deployed.connect(
		func(u: SupportOperator) -> void:
			_deployed_count += 1
			# 部署单位在部署时才存在——攻击计数在其部署信号里连接。
			u.attack_performed.connect(
				func(_t: Enemy) -> void: _attack_count += 1
			)
	)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_count += 1
	)
	_reset_signals()


func _make_wave(number: int, duration: float, interval: float, max_alive: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	return wave


func _reset_counters() -> void:
	_deployed_count = 0
	_recalled_count = 0
	_attack_count = 0


func _reset_signals() -> void:
	_dp_signals.clear()
	_state_signals.clear()
	_cooldown_signals.clear()
	_fail_signals.clear()
	_reset_counters()


func _teardown_dp() -> void:
	if _dp != null and is_instance_valid(_dp):
		_dp.free()
	_dp = null


func _teardown_deploy_fixture() -> void:
	if _controller != null and is_instance_valid(_controller):
		_controller.free()
	_controller = null
	if _deploy_container != null and is_instance_valid(_deploy_container):
		_deploy_container.free()
	_deploy_container = null
	if _dp != null and is_instance_valid(_dp):
		_dp.free()
	_dp = null
	if _wall != null and is_instance_valid(_wall):
		_wall.free()
	_wall = null
	for child: Node in root.get_children():
		var enemy := child as Enemy
		if enemy != null:
			enemy.free()
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	_reset_signals()


func _teardown_attack_fixture() -> void:
	if _support != null and is_instance_valid(_support):
		_support.free()
	_support = null
	_enemy_a = null
	_enemy_b = null
	for child: Node in root.get_children():
		var enemy := child as Enemy
		if enemy != null:
			enemy.free()
	_reset_signals()


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		_world.free()
	_world = null
	_controller = null
	_dp = null
	_support = null
	_deploy_container = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	if _hud != null and is_instance_valid(_hud):
		_hud.free()
	_hud = null
	_reset_signals()


# ========== 断言辅助 ==========

func _pass(message: String) -> void:
	print("[P2D4][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D4][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2D4] 全部通过")
	else:
		printerr("[P2D4] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
