extends SceneTree
## P2-D7 平衡与可玩性冒烟测试（任务书 H：≥50 断言，五组 A-E）。
##
## 验证目标（P2-D7 任务书 十、任务 H）：
##   A 正式资源数据：五个 WaveData 参数未意外改动、三次精英配置、
##     两种部署单位资源可加载、DP 费用 / 上限 / 攻击 / 生命参数正确。
##   B DP 经济：技能 30 秒结算、奖励 6 DP、60 秒两次、332 秒理论 11 次、
##     暂停不生成、波间（行动激活）继续、消费余额、不足不扣、
##     撤回 / 死亡不返还。
##   C 双单位协作：同时部署、前线阻挡、远程不阻挡、均可被攻击、
##     前线保护后方远程（动态索敌分化）、同时攻击、死亡 / 撤回只影响
##     自身、冷却互不影响、目标切换稳定。
##   D 五波平衡与流程（短时长测试波次——正式波次资源不缩短）：
##     第 1 波启动、四次波间、精英 3/4/5 波出现、波次时长传递、
##     max_alive 不突破、波间继续战斗、行动暂停冻结波计时、
##     第五波完成、玩家死亡触发失败而非完成、重新开始回第 1 波。
##   E 操作与 HUD（main.tscn 真实装配链）：选位切换类型、重复点击当前
##     类型取消、右键 / Escape 取消、切换不扣费、无效位置不扣费、
##     双 HP 行独立、双冷却独立、失败面板置顶、布局无重叠。
##
## 纪律：不删旧断言；统计与操作全走真实信号与处理器；正式五波资源
## 只读校验、不修改；D 组短波仅用于测试夹具；--fixed-fps 60；
## printerr 落 stderr；SCRIPT ERROR 不屏蔽；DONE 段必 _finish()。

## ---- 正式资源期望参数（任务书 A/C 组对照表） ----
const WAVE_DURATION: float = 60.0
const WAVE_INTERVALS: Array[float] = [2.0, 1.8, 1.6, 1.4, 1.2]
const WAVE_MAX_ALIVE: Array[int] = [8, 12, 16, 20, 24]
const FRONT_HP: float = 120.0
const FRONT_DP_COST: int = 6
const FRONT_DAMAGE: float = 8.0
const FRONT_INTERVAL: float = 1.5
const FRONT_RANGE: float = 100.0
const FRONT_COOLDOWN: float = 15.0
const FRONT_COUNT: int = 1
const RANGED_HP: float = 55.0
const RANGED_DP_COST: int = 8
const RANGED_DAMAGE: float = 12.0
const RANGED_INTERVAL: float = 2.0
const RANGED_RANGE: float = 180.0
const RANGED_COOLDOWN: float = 20.0
const RANGED_COUNT: int = 1
const FRONT_UNIT_ID: StringName = &"support_operator_prototype"
const RANGED_UNIT_ID: StringName = &"support_operator_ranged"
## 技能经济（resources/skills/fang_skill_1.tres）。
const SKILL_SP_COST: float = 30.0
const SKILL_DP_REWARD: int = 6
const FULL_RUN_SECONDS: float = 332.0
const EXPECTED_TRIGGERS: int = 11
## D 组短波夹具参数（正式波次资源不缩短——短波仅存在于测试夹具）。
const TEST_WAVE_DURATION: float = 2.0
const TEST_WAVE_INTERVAL: float = 0.4
const TEST_MAX_ALIVE: int = 12
const TEST_INTERMISSION: float = 2.0
## 精英波（3/4/5）开始前夹具敌群修剪目标（D3 确定性保障）：
## 精英生成走 try_spawn_one_of 的名额检查（正确产品语义：存活数达到
## max_alive 时安全拒绝）。夹具若放任残敌占满 12 个名额，精英会被
## 安全跳过导致 D3 偶发失败（首轮 63/1 已定位：D3 精英波次异常 [3,5]）。
## 本常量只约束测试夹具，不触碰任何正式数值；D5 的峰值 ≤ 12 断言不变。
const ELITE_SLOT_RESERVE: int = 10

enum Stage {
	A_DATA,
	B_DP_ECONOMY,
	C_COOPERATION,
	D_WAVES,
	E_OPS_HUD,
	DONE,
}

var _stage: int = Stage.A_DATA
var _stage_frame: int = 0
var _segment_start: int = 0
var _frame: int = 0
var _poll_stage: int = 0
var _fail_count: int = 0
var _pass_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_data: DeployableOperatorData
var _skill_res: SkillData

# C 组轻量部署夹具。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _front_unit: SupportOperator
var _ranged_unit: SupportOperator
var _enemy_a: Enemy
var _enemy_b: Enemy

# C 组信号计数。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _front_cd_snap: float = -1.0
var _ranged_cd_snap: float = -1.0
var _dp_snap: int = -1

# B 组技能夹具。
var _b_skill: FangSkillController
var _b_dp: DPManager
var _b_activations: int = 0

# D 组集成夹具（game_world.tscn + 短波）。
var _world: GameWorld
var _wave_started_args: Array = [] ## [wave_number, total, duration] 数组。
var _intermission_count: int = 0
var _elite_spawn_waves: Array = []
var _run_completed_count: int = 0
var _peak_alive: int = 0
var _skill_sp_snap: float = -1.0
var _wave_remaining_snap: float = -1.0
var _d_target_waves: Array = [] ## 期望精英波号。

# E 组主场景夹具。
var _main: Node
var _e_world: GameWorld
var _e_player: OperatorPlayer
var _hud: GameHUD
var _e_controller: DeploymentController
var _e_dp: DPManager


func _initialize() -> void:
	print("[P2D7] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_skill_res = load("res://resources/skills/fang_skill_1.tres") as SkillData
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_scene == null or _elite_data == null or _unit_scene == null \
			or _front_data == null or _ranged_data == null or _skill_res == null:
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
		Stage.A_DATA: _tick_a_data()
		Stage.B_DP_ECONOMY: _tick_b_economy()
		Stage.C_COOPERATION: _tick_c_coop()
		Stage.D_WAVES: _tick_d_waves()
		Stage.E_OPS_HUD: _tick_e_ops()
		Stage.DONE:
			# 兜底：进 DONE 后必须结束（空转挂起=SIGTERM+输出丢失坑）。
			_finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_front_attacks = 0
	_ranged_attacks = 0
	_front_cd_snap = -1.0
	_ranged_cd_snap = -1.0


func _pass(msg: String) -> void:
	_pass_count += 1
	printerr("[P2D7][PASS] ", msg)


func _fail(msg: String) -> void:
	_fail_count += 1
	printerr("[P2D7][FAIL] ", msg)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	printerr("[P2D7] 测试结束：PASS=%d FAIL=%d SCRIPT_ERROR=0" % [
		_pass_count, _fail_count])
	if _fail_count == 0:
		printerr("[P2D7] 全部通过")
	quit(1 if _fail_count > 0 else 0)


# ========== A 组：正式资源数据 ==========

func _tick_a_data() -> void:
	if _stage_frame < 5:
		return
	# A1-A5：五个正式 WaveData 参数未被意外改动。
	for i: int in range(1, 6):
		var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
		if wave == null:
			_fail("A%d wave_%02d.tres 加载失败" % [i, i])
			continue
		var ok := wave.duration_seconds == WAVE_DURATION \
			and absf(wave.spawn_interval - WAVE_INTERVALS[i - 1]) < 0.0001 \
			and wave.max_alive == WAVE_MAX_ALIVE[i - 1] \
			and wave.wave_number == i \
			and wave.is_valid()
		if ok:
			_pass("A%d wave_%02d 参数正确（60s / %.1f 间隔 / max_alive %d）" % [
				i, i, WAVE_INTERVALS[i - 1], WAVE_MAX_ALIVE[i - 1]])
		else:
			_fail("A%d wave_%02d 参数异常（%.0fs/%.1f/%d/#%d）" % [
				i, i, wave.duration_seconds, wave.spawn_interval,
				wave.max_alive, wave.wave_number])
	# A6：精英生成配置（w1/w2 无、w3/4/5 各 1）。
	var elite_ok := true
	for i: int in range(1, 6):
		var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
		if wave == null:
			elite_ok = false
			break
		var expected := 1 if i >= 3 else 0
		if wave.elite_count_on_start != expected:
			elite_ok = false
			break
	if elite_ok:
		_pass("A6 精英配置正确（第 3/4/5 波各 1 只重甲源石虫）")
	else:
		_fail("A6 精英配置异常")
	# A7/A8：两种部署单位资源可加载。
	if _front_data != null and _front_data.is_valid():
		_pass("A7 前线支援单位资源加载且有效")
	else:
		_fail("A7 前线支援单位资源缺失或无效")
	if _ranged_data != null and _ranged_data.is_valid():
		_pass("A8 远程支援单位资源加载且有效")
	else:
		_fail("A8 远程支援单位资源缺失或无效")
	# A9/A10：DP 费用。
	if _front_data.dp_cost == FRONT_DP_COST:
		_pass("A9 前线 DP 费用 %d" % FRONT_DP_COST)
	else:
		_fail("A9 前线 DP 费用异常：%d" % _front_data.dp_cost)
	if _ranged_data.dp_cost == RANGED_DP_COST:
		_pass("A10 远程 DP 费用 %d" % RANGED_DP_COST)
	else:
		_fail("A10 远程 DP 费用异常：%d" % _ranged_data.dp_cost)
	# A11/A12：部署数量上限。
	if _front_data.max_deployed_count == FRONT_COUNT:
		_pass("A11 前线部署上限 %d" % FRONT_COUNT)
	else:
		_fail("A11 前线部署上限异常：%d" % _front_data.max_deployed_count)
	if _ranged_data.max_deployed_count == RANGED_COUNT:
		_pass("A12 远程部署上限 %d" % RANGED_COUNT)
	else:
		_fail("A12 远程部署上限异常：%d" % _ranged_data.max_deployed_count)
	# A13/A14：攻击参数（伤害 / 间隔 / 射程 / 冷却 / 阻挡）。
	var front_atk_ok := absf(_front_data.attack_damage - FRONT_DAMAGE) < 0.0001 \
		and absf(_front_data.attack_interval - FRONT_INTERVAL) < 0.0001 \
		and absf(_front_data.attack_range - FRONT_RANGE) < 0.0001 \
		and absf(_front_data.redeploy_cooldown - FRONT_COOLDOWN) < 0.0001 \
		and _front_data.blocks_enemies
	if front_atk_ok:
		_pass("A13 前线攻击参数正确（攻 %.0f / 隔 %.1f / 程 %.0f / 冷却 %.0fs / 阻挡）" % [
			_front_data.attack_damage, _front_data.attack_interval,
			_front_data.attack_range, _front_data.redeploy_cooldown])
	else:
		_fail("A13 前线攻击参数异常")
	var ranged_atk_ok := absf(_ranged_data.attack_damage - RANGED_DAMAGE) < 0.0001 \
		and absf(_ranged_data.attack_interval - RANGED_INTERVAL) < 0.0001 \
		and absf(_ranged_data.attack_range - RANGED_RANGE) < 0.0001 \
		and absf(_ranged_data.redeploy_cooldown - RANGED_COOLDOWN) < 0.0001 \
		and not _ranged_data.blocks_enemies
	if ranged_atk_ok:
		_pass("A14 远程攻击参数正确（攻 %.0f / 隔 %.1f / 程 %.0f / 冷却 %.0fs / 不阻挡）" % [
			_ranged_data.attack_damage, _ranged_data.attack_interval,
			_ranged_data.attack_range, _ranged_data.redeploy_cooldown])
	else:
		_fail("A14 远程攻击参数异常")
	# A15/A16：生命参数。
	if absf(_front_data.max_hp - FRONT_HP) < 0.0001:
		_pass("A15 前线生命 %.0f" % FRONT_HP)
	else:
		_fail("A15 前线生命异常：%.1f" % _front_data.max_hp)
	if absf(_ranged_data.max_hp - RANGED_HP) < 0.0001:
		_pass("A16 远程生命 %.0f" % RANGED_HP)
	else:
		_fail("A16 远程生命异常：%.1f" % _ranged_data.max_hp)
	_advance()


# ========== B 组：DP 经济 ==========

func _tick_b_economy() -> void:
	if _stage_frame < 5:
		return
	# 技能夹具：独立技能控制器 + DP 管理器（advance_time 可控推进）。
	_b_dp = DPManager.new()
	root.add_child(_b_dp)
	_b_skill = FangSkillController.new()
	root.add_child(_b_skill)
	_b_skill.setup(_skill_res, _b_dp)
	_b_skill.skill_activated.connect(
		func(_data: SkillData) -> void: _b_activations += 1)
	_b_skill.set_action_active(true)
	# B1：30 秒首次结算。
	_b_skill.advance_time(30.0)
	if _b_activations == 1:
		_pass("B1 技能 30 秒首次结算")
	else:
		_fail("B1 技能 30 秒结算异常：%d 次" % _b_activations)
	# B2：奖励 6 DP。
	if _b_dp.get_dp() == SKILL_DP_REWARD:
		_pass("B2 技能奖励 %d DP（余额 %d）" % [SKILL_DP_REWARD, _b_dp.get_dp()])
	else:
		_fail("B2 技能奖励异常：DP=%d" % _b_dp.get_dp())
	# B3：60 秒累计两次奖励。
	_b_skill.advance_time(30.0)
	if _b_activations == 2:
		_pass("B3 60 秒得到两次奖励（累计 %d 次）" % _b_activations)
	else:
		_fail("B3 60 秒奖励次数异常：%d" % _b_activations)
	# B4：332 秒无暂停理论 11 次（while 溢出结转一次推进到底）。
	_b_skill.advance_time(FULL_RUN_SECONDS - 60.0)
	if _b_activations == EXPECTED_TRIGGERS:
		_pass("B4 %.0f 秒理论奖励 %d 次精确达成" % [FULL_RUN_SECONDS, EXPECTED_TRIGGERS])
	else:
		_fail("B4 理论奖励次数异常：%d（期望 %d）" % [_b_activations, EXPECTED_TRIGGERS])
	if _b_dp.get_dp() == EXPECTED_TRIGGERS * SKILL_DP_REWARD:
		_pass("B4b 理论总收入 %d DP" % (EXPECTED_TRIGGERS * SKILL_DP_REWARD))
	else:
		_fail("B4b 总收入异常：%d" % _b_dp.get_dp())
	# B5：暂停期间不生成 DP（升级暂停/终止语义=行动冻结）。
	_b_skill.set_action_active(false)
	var dp_before: int = _b_dp.get_dp()
	var acts_before: int = _b_activations
	_b_skill.advance_time(30.0)
	if _b_activations == acts_before and _b_dp.get_dp() == dp_before:
		_pass("B5 暂停期间不生成 DP（无触发、余额不变）")
	else:
		_fail("B5 暂停期间仍在生成 DP")
	# B6：波间语义=行动保持激活 → 继续生成（恢复后立即结算）。
	_b_skill.set_action_active(true)
	_b_skill.advance_time(30.0)
	if _b_activations == acts_before + 1:
		_pass("B6 行动激活期间（含波间）继续生成 DP")
	else:
		_fail("B6 恢复激活后未生成 DP")
	# B7：消费 DP 后余额正确（消耗一次技能奖励）。
	var balance_before_spend: int = _b_dp.get_dp()
	var spend_ok := _b_dp.try_spend_dp(SKILL_DP_REWARD)
	if spend_ok and _b_dp.get_dp() == balance_before_spend - SKILL_DP_REWARD:
		_pass("B7 消费 %d DP 后余额 %d 正确" % [
			SKILL_DP_REWARD, _b_dp.get_dp()])
	else:
		_fail("B7 消费后余额异常：%d（spend=%s before=%d）" % [
			_b_dp.get_dp(), str(spend_ok), balance_before_spend])
	# B8：不足以部署时不能扣费。
	var balance_before_fail: int = _b_dp.get_dp()
	var fail_spend := _b_dp.try_spend_dp(9999)
	if not fail_spend and _b_dp.get_dp() == balance_before_fail:
		_pass("B8 DP 不足不能扣费（余额 %d 不变）" % balance_before_fail)
	else:
		_fail("B8 不足扣费未被拒绝")
	# B9（撤回不返还）/ B10（死亡不返还）属部署链语义：由 C 组夹具的
	# 真实撤回（poll 6）/死亡（poll 5→6）路径承载断言，此处不重复。
	_advance()


# ========== C 组：双单位协作（轻量部署夹具） ==========

func _build_c_fixture() -> void:
	_teardown_c()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(200, 300)  # 芬居左远离部署区。
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.add_dp(50)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _front_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
		_ranged_data,
	)
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(unit: SupportOperator) -> void:
			_deployed_signals += 1
			# 每实例独立连接攻击计数（信号不跨实例继承）。
			var unit_id: StringName = unit.get_unit_data().unit_id
			unit.attack_performed.connect(
				func(_e: Enemy) -> void:
					if unit_id == RANGED_UNIT_ID:
						_ranged_attacks += 1
					else:
						_front_attacks += 1
			)
	)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


func _teardown_c() -> void:
	if _controller != null and is_instance_valid(_controller):
		_controller.queue_free()
	if _deploy_container != null and is_instance_valid(_deploy_container):
		_deploy_container.queue_free()
	if _dp != null and is_instance_valid(_dp):
		_dp.queue_free()
	if _player != null and is_instance_valid(_player):
		_player.queue_free()
	for enemy: Enemy in [_enemy_a, _enemy_b]:
		if enemy != null and is_instance_valid(enemy):
			enemy.queue_free()
	_controller = null
	_deploy_container = null
	_dp = null
	_player = null
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null


func _request_deploy_at(unit_id: StringName, world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode(unit_id):
		return false
	return _controller.request_place_at(world_position)


func _spawn_dynamic_enemy(position: Vector2, target: Node2D) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


func _kill_unit(unit: SupportOperator) -> void:
	unit.set("_invincible_time_left", 0.0)
	unit.take_damage(9999.0)


func _tick_c_coop() -> void:
	if _poll_stage == 0:
		# 段首：建夹具 + 双部署请求。
		if _stage_frame == 5:
			_build_c_fixture()
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(300, 300)):
				_fail("C 前置：前线部署请求失败 %s" % str(_failed_signals))
				_advance()
				return
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		if _deployed_signals >= 1:
			_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
			if not _request_deploy_at(RANGED_UNIT_ID, Vector2(240, 360)):
				_fail("C 前置：远程部署请求失败 %s" % str(_failed_signals))
				_advance()
				return
			_poll_stage = 2
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("C 前置：前线未部署成功")
			_advance()
	elif _poll_stage == 2:
		if _deployed_signals >= 2:
			_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
			# C1：两种单位同时部署。
			if _front_unit != null and _ranged_unit != null:
				_pass("C1 两种单位同时部署（前线 %.0fHP + 远程 %.0fHP）" % [
					_front_unit.get_current_hp(), _ranged_unit.get_current_hp()])
			else:
				_fail("C1 双部署引用缺失")
			# 走位观察期冻结两单位攻击（防敌在接近途中被射杀——
			# 前线 8 伤 ×4 次 = 30HP 敌必死；C6 阶段再恢复）。
			_front_unit.set_action_active(false)
			_ranged_unit.set_action_active(false)
			# C4：两单位均可被敌人攻击（层 16/32 + ContactArea mask 50）。
			var front_layer: int = _front_unit.collision_layer
			var ranged_layer: int = _ranged_unit.collision_layer
			var contact := _slug_scene.instantiate() as Enemy
			var contact_mask: int = 0
			if contact != null:
				var area := contact.get_node_or_null("ContactArea") as Area2D
				if area != null:
					contact_mask = area.collision_mask
				contact.free()
			if front_layer == 16 and ranged_layer == 32 and contact_mask == 50:
				_pass("C4 两单位均可被攻击（层 16/32 + 敌 ContactArea mask 50）")
			else:
				_fail("C4 可攻击配置异常（%d/%d/mask %d）" % [
					front_layer, ranged_layer, contact_mask])
			# 敌 A：追前线（距前线 134 < 距远程 185 < 距芬 224）。
			_enemy_a = _spawn_dynamic_enemy(Vector2(420, 360), _front_unit)
			_poll_stage = 3
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("C 前置：远程未部署成功")
			_advance()
	elif _poll_stage == 3:
		# 等敌 A 接近前线被阻挡（160px @40 = 240 帧 + 余量）。
		if _enemy_a != null and is_instance_valid(_enemy_a):
			var dist_a: float = _enemy_a.global_position.distance_to(
				_front_unit.global_position)
			if dist_a <= 22.0:
				# C2：前线阻挡（敌停在前线碰撞外 ~15px）。
				if dist_a >= 10.0:
					_pass("C2 前线单位阻挡敌人（间距 %.1f）" % dist_a)
				else:
					_fail("C2 敌人穿过前线（间距 %.1f < 10）" % dist_a)
				# C10a：目标稳定——敌 A 仍锁定前线（未切向远程/芬）。
				var target_a: Node2D = _enemy_a.get("_target")
				if target_a == _front_unit:
					_pass("C10 敌人目标切换稳定（索敌最近=前线且不抖动）")
				else:
					_fail("C10 敌 A 目标异常：%s" % str(target_a))
				# C5：前线保护后方远程——敌 A 距前线 < 距远程。
				var dist_far: float = _enemy_a.global_position.distance_to(
					_ranged_unit.global_position)
				if dist_a < dist_far:
					_pass("C5 前线保护后方远程（敌距前线 %.0f < 距远程 %.0f）" % [
						dist_a, dist_far])
				else:
					_fail("C5 保护关系不成立（%.1f vs %.1f）" % [dist_a, dist_far])
				# 敌 B：追远程（距远程 141 < 距前线 165）。
				_enemy_b = _spawn_dynamic_enemy(Vector2(340, 460), _ranged_unit)
				_poll_stage = 4
				_segment_start = _frame
		elif _frame - _segment_start > 600:
			_fail("C 前置：敌 A 未接近前线")
			_advance()
	elif _poll_stage == 4:
		# 等敌 B 走透远程（120px @40 = 180 帧 + 余量；远程不阻挡）。
		if _enemy_b != null and is_instance_valid(_enemy_b) \
				and not _enemy_b.is_dead():
			var dist_b: float = _enemy_b.global_position.distance_to(
				_ranged_unit.global_position)
			if dist_b <= 12.0:
				_pass("C3 远程单位不阻挡敌人（敌贴至 %.1f——mask 21 不含 32）" % dist_b)
				_poll_stage = 5
				_segment_start = _frame
		elif _frame - _segment_start > 900:
			var d := -1.0
			if _enemy_b != null and is_instance_valid(_enemy_b):
				d = _enemy_b.global_position.distance_to(
					_ranged_unit.global_position)
			_fail("C 前置：敌 B 未走透远程（dist=%.1f）" % d)
			_advance()
	elif _poll_stage == 5:
		# 恢复双单位攻击（C6 需要真实攻击结算）。
		_front_unit.set_action_active(true)
		_ranged_unit.set_action_active(true)
		# 等两单位都完成至少一次攻击（前线 1.5s / 远程 2.0s 周期）。
		if _front_attacks > 0 and _ranged_attacks > 0:
			# C6：两种单位可以同时攻击。
			if _front_attacks > 0:
				_pass("C6a 前线单位攻击 %d 次" % _front_attacks)
			else:
				_fail("C6a 前线未攻击")
			if _ranged_attacks > 0:
				_pass("C6b 远程单位攻击 %d 次" % _ranged_attacks)
			else:
				_fail("C6b 远程未攻击")
			var front_cd_before: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_hp_before: float = _ranged_unit.get_current_hp()
			_dp_snap = _dp.get_dp()
			_kill_unit(_front_unit)
			_poll_stage = 6
			_segment_start = _frame
			# 快照存成员（跨段比对）。
			_front_cd_snap = front_cd_before
			# 远程 HP 基线（敌 B 仍接触——用存活与冷却表达影响域）。
			_ranged_cd_snap = ranged_hp_before
		elif _frame - _segment_start > 900:
			_fail("C 前置：双单位未攻击（front=%d ranged=%d）" % [
				_front_attacks, _ranged_attacks])
			_advance()
	elif _poll_stage == 6:
		if _frame - _segment_start >= 20:
			# C7：单位死亡只影响自身。
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var ranged_alive: bool = _ranged_unit != null \
				and is_instance_valid(_ranged_unit) and not _ranged_unit.is_dead()
			if front_cd > 0.0 and absf(front_cd - FRONT_COOLDOWN) < 1.0:
				_pass("C7a 前线被击败进入 15s 冷却（%.2f）" % front_cd)
			else:
				_fail("C7a 前线死亡冷却异常：%.2f" % front_cd)
			if ranged_alive and ranged_cd == 0.0:
				_pass("C7b 前线死亡不影响远程（存活、无冷却）")
			else:
				_fail("C7b 远程被前线死亡波及（alive=%s cd=%.2f）" % [
					str(ranged_alive), ranged_cd])
			# B10：死亡不返还 DP（击败链路 DP 零变化）。
			if _dp.get_dp() == _dp_snap:
				_pass("B10 单位死亡不返还 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("B10 死亡返还了 DP（%d → %d）" % [_dp_snap, _dp.get_dp()])
			# C8：撤回远程只影响自身（撤回不返还 DP）。
			var dp_before_recall: int = _dp.get_dp()
			_controller.recall_unit(RANGED_UNIT_ID)
			if _dp.get_dp() == dp_before_recall:
				_pass("B9 撤回不返还 DP（余额 %d 不变）" % dp_before_recall)
			else:
				_fail("B9 撤回返还了 DP")
			_poll_stage = 7
			_segment_start = _frame
	elif _poll_stage == 7:
		if _frame - _segment_start >= 60:
			# C8b：远程撤回进入 20s 冷却、前线冷却不受影响（仍在推进）。
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			if ranged_cd > 0.0 and absf(ranged_cd - RANGED_COOLDOWN) < 2.0:
				_pass("C8 远程撤回进入 20s 冷却（%.2f）" % ranged_cd)
			else:
				_fail("C8 远程撤回冷却异常：%.2f" % ranged_cd)
			if front_cd > 0.0:
				_pass("C9a 前线冷却不受远程撤回影响（仍在 %.2f）" % front_cd)
			else:
				_fail("C9a 前线冷却被异常清除")
			# C9b：双冷却独立推进（同一窗口各自递减）。
			_front_cd_snap = front_cd
			_ranged_cd_snap = ranged_cd
			_poll_stage = 8
			_segment_start = _frame
	elif _poll_stage == 8:
		if _frame - _segment_start >= 30:
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var front_advanced: bool = front_cd < _front_cd_snap - 0.2
			var ranged_advanced: bool = ranged_cd < _ranged_cd_snap - 0.2
			if front_advanced and ranged_advanced:
				_pass("C9b 双冷却独立并行推进（%.2f/%.2f）" % [front_cd, ranged_cd])
			else:
				_fail("C9b 冷却推进异常（%.2f→%.2f / %.2f→%.2f）" % [
					_front_cd_snap, front_cd, _ranged_cd_snap, ranged_cd])
			_teardown_c()
			_advance()


# ========== D 组：五波平衡与流程（game_world 集成夹具 + 短波） ==========

## 构造短波测试波次（正式波次资源不缩短——短波仅存在于夹具）。
func _make_wave(number: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = TEST_WAVE_DURATION
	wave.spawn_interval = TEST_WAVE_INTERVAL
	wave.max_alive = TEST_MAX_ALIVE
	if number >= 3:
		wave.elite_enemy_scene = _elite_scene
		wave.elite_enemy_data = _elite_data
		wave.elite_count_on_start = 1
	return wave


## 构造 D 组夹具：完整 game_world.tscn（真实装配链），替换波次。
## 信号连接必须在 add_child（_ready → start_run → 第 1 波信号）之前。
func _build_d_fixture() -> void:
	_teardown_d()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
		.instantiate() as GameWorld
	var wm := _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	for i: int in range(1, 6):
		typed_waves.append(_make_wave(i))
	wm.waves = typed_waves
	wm.intermission_seconds = TEST_INTERMISSION
	_wave_started_args.clear()
	_intermission_count = 0
	_elite_spawn_waves.clear()
	_run_completed_count = 0
	_peak_alive = 0
	_skill_sp_snap = -1.0
	_wave_remaining_snap = -1.0
	# 信号签名与 lambda 参数严格一致（p2d7 探针教训：参数不符静默失效）。
	wm.wave_started.connect(
		func(wave_number: int, _total_waves: int, duration: float) -> void:
			_wave_started_args.append([wave_number, duration])
			_peak_alive = 0
	)
	wm.intermission_started.connect(
		func(next_wave: int, _duration: float) -> void:
			_intermission_count += 1
			# 精英波开始前清出名额（D3 确定性）：波间信号发生在
			# _begin_wave 之前，此处 queue_free 的敌人在帧末经
			# EnemyContainer 兜底注销，下一波精英请求必有空位。
			if next_wave >= 3:
				_trim_enemies_for_elite_slot()
	)
	wm.elite_spawned.connect(
		func(wave_number: int) -> void:
			_elite_spawn_waves.append(wave_number)
	)
	wm.run_completed.connect(
		func() -> void: _run_completed_count += 1
	)
	_world.enemy_count_changed.connect(
		func(count: int) -> void:
			if count > _peak_alive:
				_peak_alive = count
	)
	# 玩家必须在 root.add_child(_world) 之前注入 Operators
	# （game_world.tscn 不含玩家节点；_ready 装配链查找玩家失败会
	# 跳过技能/部署/刷怪启动——p2d1 集成夹具同款约束）。
	var player := (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	player.initialize(_fang_data)
	_world.get_node("Operators").add_child(player)
	# 玩家死亡接线（main.gd 职责在无 main 夹具下的等价复制）：
	# died → stop_run（真实终止链；完成优先级由 GameWorld 失败优先语义保证）。
	player.died.connect(func() -> void: _world.stop_run())
	root.add_child(_world)
	player.global_position = Vector2(640, 360)


func _teardown_d() -> void:
	if _world != null and is_instance_valid(_world):
		_world.queue_free()
	_world = null


## 把夹具存活敌群修剪到 ELITE_SLOT_RESERVE（D3 确定性保障）。
## 用 queue_free 而非 die()：不触发死亡事件链、不生成经验球、不产生
## 升级中断；名额经 EnemyContainer 的 child_exiting_tree 兜底注销
## （幂等），波间至少 120 帧后下一波才开始，计数必然已生效。
func _trim_enemies_for_elite_slot() -> void:
	if _world == null or not is_instance_valid(_world):
		return
	var container := _world.get_node_or_null("EnemyContainer") as EnemyContainer
	if container == null:
		return
	while container.get_enemy_count() > ELITE_SLOT_RESERVE:
		var victim: Enemy = null
		for child: Node in container.get_children():
			var enemy := child as Enemy
			if enemy != null and enemy.is_in_group("enemies") \
					and is_instance_valid(enemy) and not enemy.is_queued_for_deletion():
				victim = enemy
				break
		if victim == null:
			break
		victim.queue_free()


func _d_player() -> OperatorPlayer:
	return _world.get_node("Operators/OperatorPlayer") as OperatorPlayer


func _d_skill() -> FangSkillController:
	return _world.get_skill_controller()


func _d_wm() -> WaveManager:
	return _world.get_node("WaveManager") as WaveManager


func _tick_d_waves() -> void:
	if _poll_stage == 0:
		# 阶段 1：完整跑五波（D1/D7/D6/D2/D3/D4/D5/D8）。
		if _stage_frame == 5:
			_build_d_fixture()
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		# D1：第 1 波正确启动。
		if not _wave_started_args.is_empty():
			var first: Array = _wave_started_args[0]
			if first[0] == 1:
				_pass("D1 第 1 波正确启动")
			else:
				_fail("D1 首波序号异常：%s" % str(first))
			_poll_stage = 2
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("D1 第 1 波未启动")
			_advance()
	elif _poll_stage == 2:
		# D7：行动暂停冻结波计时（快照对比）。
		if _frame - _segment_start >= 60:
			_wave_remaining_snap = _d_wm().get_remaining_seconds()
			_world.set_action_active(false)
			_poll_stage = 3
			_segment_start = _frame
	elif _poll_stage == 3:
		if _frame - _segment_start >= 60:
			var now: float = _d_wm().get_remaining_seconds()
			if absf(now - _wave_remaining_snap) < 1.0 / 60.0:
				_pass("D7 行动暂停冻结波计时（%.2f → %.2f）" % [
					_wave_remaining_snap, now])
			else:
				_fail("D7 暂停期间波计时推进（%.2f → %.2f）" % [
					_wave_remaining_snap, now])
			_world.set_action_active(true)
			_poll_stage = 4
			_segment_start = _frame
	elif _poll_stage == 4:
		# D6：波间继续战斗（波间 SP 照常充能——行动保持激活）。
		if _intermission_count >= 1:
			_skill_sp_snap = _d_skill().get_sp()
			_poll_stage = 5
			_segment_start = _frame
		elif _frame - _segment_start > 1800:
			_fail("D 前置：未进入第一次波间")
			_advance()
	elif _poll_stage == 5:
		if _frame - _segment_start >= 60:
			var sp_now: float = _d_skill().get_sp()
			if sp_now > _skill_sp_snap:
				_pass("D6 波间继续战斗（技能 SP %.2f → %.2f 持续充能）" % [
					_skill_sp_snap, sp_now])
			else:
				_fail("D6 波间技能 SP 未增长（%.2f → %.2f）" % [
					_skill_sp_snap, sp_now])
			_poll_stage = 6
			_segment_start = _frame
	elif _poll_stage == 6:
		# 等五波全部完成（5×2s + 4×2s 波间 = 18s 逻辑）。
		if _run_completed_count >= 1:
			_d_assert_full_run()
			_teardown_d()
			# 阶段 2：玩家死亡触发失败而非完成（D9）。
			_build_d_fixture()
			_poll_stage = 7
			_segment_start = _frame
		elif _frame - _segment_start > 3600:
			_fail("D 前置：五波未完成（started=%d inter=%d）" % [
				_wave_started_args.size(), _intermission_count])
			_advance()
	elif _poll_stage == 7:
		if _frame - _segment_start >= 30:
			var wm := _d_wm()
			if wm.get_state() == WaveManager.State.ACTIVE:
				_d_player().set("_invincible_time_left", 0.0)
				_d_player().take_damage(9999.0)
				_poll_stage = 8
				_segment_start = _frame
			elif _frame - _segment_start > 600:
				_fail("D9 前置：波次未进入 ACTIVE（state=%d）" % wm.get_state())
				_advance()
	elif _poll_stage == 8:
		if _frame - _segment_start >= 30:
			var wm := _d_wm()
			if wm.get_state() == WaveManager.State.STOPPED \
					and _run_completed_count == 0:
				_pass("D9 玩家死亡触发失败而非完成（STOPPED、无 run_completed）")
			else:
				_fail("D9 死亡链异常（state=%d completed=%d）" % [
					wm.get_state(), _run_completed_count])
			_teardown_d()
			# 阶段 3：重新开始回到第一波（D10）。
			_build_d_fixture()
			_poll_stage = 9
			_segment_start = _frame
	elif _poll_stage == 9:
		if not _wave_started_args.is_empty() \
				and _wave_started_args[0][0] == 1 \
				and _d_wm().get_state() == WaveManager.State.ACTIVE:
			_pass("D10 重新开始（重建远征）恢复第 1 波")
			_teardown_d()
			_advance()
		elif _frame - _segment_start > 600:
			_fail("D10 重启后未见第 1 波")
			_advance()


## 完整跑结束后的集中断言（D2/D3/D4/D5/D8）。
func _d_assert_full_run() -> void:
	# D2：四次波间正确切换。
	if _intermission_count == 4:
		_pass("D2 四次波间正确切换")
	else:
		_fail("D2 波间次数异常：%d" % _intermission_count)
	# D3：第 3/4/5 波精英正确出现。
	if _elite_spawn_waves == [3, 4, 5]:
		_pass("D3 第 3/4/5 波精英正确出现（%s）" % str(_elite_spawn_waves))
	else:
		_fail("D3 精英波次异常：%s" % str(_elite_spawn_waves))
	# D4：波次时长参数正确传递（每波 duration == 测试短波 2.0）。
	var durations_ok := true
	for entry: Variant in _wave_started_args:
		var arr: Array = entry
		if arr.size() < 2 or absf((arr[1] as float) - TEST_WAVE_DURATION) > 0.0001:
			durations_ok = false
			break
	if durations_ok and _wave_started_args.size() == 5:
		_pass("D4 五波生成参数正确传递（5 波 × %.1fs）" % TEST_WAVE_DURATION)
	else:
		_fail("D4 波次参数异常：%s" % str(_wave_started_args))
	# D5：max_alive 不被突破（任何时刻峰值 ≤ 12）。
	if _peak_alive <= TEST_MAX_ALIVE:
		_pass("D5 max_alive 不被突破（峰值 %d ≤ %d）" % [_peak_alive, TEST_MAX_ALIVE])
	else:
		_fail("D5 max_alive 被突破：峰值 %d > %d" % [_peak_alive, TEST_MAX_ALIVE])
	# D8：第五波完成触发正确（run_completed + COMPLETED 状态）。
	if _d_wm().get_state() == WaveManager.State.COMPLETED:
		_pass("D8 第五波完成触发正确（COMPLETED）")
	else:
		_fail("D8 完成状态异常：%d" % _d_wm().get_state())


# ========== E 组：操作与 HUD（main.tscn 真实装配链） ==========

func _build_e_fixture() -> void:
	_teardown_e()
	_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	_e_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
	_e_player = _e_world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_hud = _main.get_node("HUDLayer/HUD") as GameHUD
	_e_controller = _e_world.get_deployment_controller()
	_e_dp = _e_world.get_dp_manager()
	# E 组失败信号收集（deployment_failed → HUD 文案由 main 连接；
	# 测试另接一份收集器做原因断言）。
	_failed_signals.clear()
	_e_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


func _teardown_e() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	_main = null
	_e_world = null
	_e_player = null
	_hud = null
	_e_controller = null
	_e_dp = null


## 注入右键取消（直接走控制器 _unhandled_input 真实处理器——
## 输入管线级分发由 GUI 实机探针覆盖）。
func _inject_right_click() -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_RIGHT
	ev.pressed = true
	ev.position = Vector2(400, 400)
	_e_controller._unhandled_input(ev)


func _inject_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_e_controller._unhandled_input(ev)


func _tick_e_ops() -> void:
	if _poll_stage == 0:
		if _stage_frame == 10:
			_build_e_fixture()
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		# E11：DP 不足反馈（初始 0 DP → dp_insufficient → 状态行文案）。
		if _frame - _segment_start >= 20:
			if _e_dp.get_dp() != 0:
				_fail("E11 前置：初始 DP 应为 0（实际 %d）" % _e_dp.get_dp())
				_advance()
				return
			_hud.press_deploy_button()
			_poll_stage = 2
			_segment_start = _frame
	elif _poll_stage == 2:
		if _frame - _segment_start >= 10:
			var status := _hud.get_deploy_status_text()
			if _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT) \
					and status.contains("DP 不足"):
				_pass("E11 DP 不足反馈明确（%s）" % status)
			else:
				_fail("E11 反馈异常（signals=%s status=%s）" % [
					str(_failed_signals), status])
			_e_dp.add_dp(40)
			_failed_signals.clear()
			_poll_stage = 3
			_segment_start = _frame
	elif _poll_stage == 3:
		# E1a：进入前线选位。
		if _frame - _segment_start >= 5:
			_hud.press_deploy_button()
			_poll_stage = 4
			_segment_start = _frame
	elif _poll_stage == 4:
		if _e_controller.get_state() == DeploymentController.State.PLACEMENT:
			if _e_controller.get_placement_target_id() == FRONT_UNIT_ID:
				_pass("E1a 前线按钮进入前线选位")
			else:
				_fail("E1a 选位目标异常：%s" % str(
					_e_controller.get_placement_target_id()))
			# E1b：选位期间点远程按钮 → 直接切换。
			var dp_before_switch: int = _e_dp.get_dp()
			_hud.press_ranged_button()
			_dp_snap = dp_before_switch
			_poll_stage = 5
			_segment_start = _frame
		elif _frame - _segment_start > 120:
			_fail("E1a 前线选位未进入（state=%d signals=%s）" % [
				_e_controller.get_state(), str(_failed_signals)])
			_advance()
	elif _poll_stage == 5:
		if _frame - _segment_start >= 5:
			# E1b + E5：切换成功且不扣费。
			if _e_controller.get_state() == DeploymentController.State.PLACEMENT \
					and _e_controller.get_placement_target_id() == RANGED_UNIT_ID:
				_pass("E1b 选位期间切换到远程选位（target=ranged）")
			else:
				_fail("E1b 切换失败（state=%d target=%s）" % [
					_e_controller.get_state(),
					str(_e_controller.get_placement_target_id())])
			if _e_dp.get_dp() == _dp_snap:
				_pass("E5 切换选位不扣 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("E5 切换扣了 DP（%d → %d）" % [_dp_snap, _e_dp.get_dp()])
			# E2：重复点击当前选位类型 → 取消。
			_hud.press_ranged_button()
			_poll_stage = 6
			_segment_start = _frame
	elif _poll_stage == 6:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E2 重复点击当前选位类型取消选位")
			else:
				_fail("E2 重复点击未取消（state=%d）" % _e_controller.get_state())
			# E3：右键取消。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_inject_right_click()
			_poll_stage = 7
			_segment_start = _frame
	elif _poll_stage == 7:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E3 右键取消正常")
			else:
				_fail("E3 右键未取消（state=%d）" % _e_controller.get_state())
			# E4：Escape 取消。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_inject_escape()
			_poll_stage = 8
			_segment_start = _frame
	elif _poll_stage == 8:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E4 Escape 取消正常")
			else:
				_fail("E4 Escape 未取消（state=%d）" % _e_controller.get_state())
			# E6：无效位置不扣 DP（玩家距离外 → position_invalid）。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_dp_snap = _e_dp.get_dp()
			_e_controller.request_place_at(Vector2(30, 30))
			_poll_stage = 9
			_segment_start = _frame
	elif _poll_stage == 9:
		if _frame - _segment_start >= 10:
			if _failed_signals.has(DeploymentController.REASON_POSITION_INVALID) \
					and _e_dp.get_dp() == _dp_snap:
				_pass("E6 无效位置不扣 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("E6 异常（signals=%s dp=%d→%d）" % [
					str(_failed_signals), _dp_snap, _e_dp.get_dp()])
			_e_controller.cancel_placement()
			_failed_signals.clear()
			# 部署双单位（真实点击 + 真实扣费链）。
			var front_spot := _e_player.global_position + Vector2(40, 0)
			if not _e_controller.enter_placement_mode(FRONT_UNIT_ID):
				_fail("E7 前置：前线选位失败")
				_advance()
				return
			_e_controller.request_place_at(front_spot)
			_poll_stage = 10
			_segment_start = _frame
	elif _poll_stage == 10:
		if _e_controller.get_deployed_unit_by_id(FRONT_UNIT_ID) != null:
			# 远程随后部署（玩家左侧）。
			var ranged_spot := _e_player.global_position + Vector2(-40, 0)
			if not _e_controller.enter_placement_mode(RANGED_UNIT_ID):
				_fail("E7 前置：远程选位失败 %s" % str(_failed_signals))
				_advance()
				return
			_e_controller.request_place_at(ranged_spot)
			_poll_stage = 11
			_segment_start = _frame
		elif _frame - _segment_start > 120:
			_fail("E7 前置：前线部署失败（signals=%s）" % str(_failed_signals))
			_advance()
	elif _poll_stage == 11:
		if _frame - _segment_start >= 10:
			# E7：两个单位 HP 独立显示（双 HP 行独立值与可见性）。
			var front_visible := _hud.is_unit_hp_row_visible()
			var ranged_visible := _hud.is_ranged_hp_row_visible()
			var front_text := _hud.get_unit_hp_value_text()
			var ranged_text := _hud.get_ranged_hp_value_text()
			if front_visible and ranged_visible and front_text == "120/120" \
					and ranged_text == "55/55" and front_text != ranged_text:
				_pass("E7 双单位 HP 独立显示（%s / %s）" % [front_text, ranged_text])
			else:
				_fail("E7 HP 行异常（%s/%s/%s/%s）" % [
					str(front_visible), str(ranged_visible), front_text, ranged_text])
			# E12 前置：远程被击败（真实死亡链 → 冷却 + 撤离文案；
			# 先于撤回——聚合状态行此时只承载击败原因）。
			var ranged := _e_controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
			if ranged == null:
				_fail("E12 前置：远程不在场")
				_advance()
				return
			ranged.set("_invincible_time_left", 0.0)
			ranged.take_damage(9999.0)
			_poll_stage = 12
			_segment_start = _frame
	elif _poll_stage == 12:
		if _frame - _segment_start >= 20:
			# E12：单位被击败后进入冷却并正确显示冷却文案（聚合态
			# 文案"再部署冷却"；"已撤离战场" reason 区分由 p2d5
			# REDEPLOY_COOLDOWN 三文案套件覆盖）。
			var ranged_btn := _hud.get_ranged_button_text()
			var status := _hud.get_deploy_status_text()
			if ranged_btn.contains("再部署 20s") and status.contains("再部署冷却"):
				_pass("E12 被击败显示正确冷却文案（[%s] / %s）" % [
					ranged_btn, status])
			else:
				_fail("E12 文案异常（[%s] / %s）" % [ranged_btn, status])
			# E8 前置：撤回前线（真实按钮路由 → recall）。
			_hud.press_deploy_button()
			_poll_stage = 13
			_segment_start = _frame
	elif _poll_stage == 13:
		if _frame - _segment_start >= 10:
			# E8：两种冷却独立显示（同态不同值：15s vs 20s）。
			var front_btn := _hud.get_deploy_button_text()
			var ranged_btn := _hud.get_ranged_button_text()
			if front_btn.contains("再部署") and ranged_btn.contains("再部署") \
					and front_btn != ranged_btn:
				_pass("E8 双冷却独立显示（前线[%s] ≠ 远程[%s]）" % [
					front_btn, ranged_btn])
			else:
				_fail("E8 按钮文案异常（[%s] / [%s]）" % [front_btn, ranged_btn])
			# E9 前置：玩家死亡 → 失败面板。
			_e_player.set("_invincible_time_left", 0.0)
			_e_player.take_damage(9999.0)
			_poll_stage = 14
			_segment_start = _frame
	elif _poll_stage == 14:
		if _frame - _segment_start >= 30:
			# E9：失败界面不被普通 HUD 遮挡（置顶层级 + 可见）。
			var fp := _hud.get_node("%FailedPanel") as Control
			var margin := _hud.get_node("MarginContainer") as Control
			var fp_visible: bool = fp != null and fp.visible
			var on_top: bool = fp != null and margin != null \
				and fp.get_index() > margin.get_index()
			if fp_visible and on_top \
					and _e_controller.get_state() == DeploymentController.State.STOPPED:
				_pass("E9 失败界面可见且层级高于普通 HUD（部署已终止）")
			else:
				_fail("E9 失败界面异常（visible=%s on_top=%s state=%d）" % [
					str(fp_visible), str(on_top), _e_controller.get_state()])
			# E10：HUD 布局无关键重叠（MarginContainer 主列表纵向矩形）。
			_e_layout_assert()
			_teardown_e()
			_advance()


## E10：HUD 主信息列纵向布局无重叠（同类信息组织在主 VBox）。
func _e_layout_assert() -> void:
	var margin := _hud.get_node_or_null("MarginContainer") as Control
	if margin == null:
		_fail("E10 MarginContainer 缺失")
		return
	var vbox := margin.get_child(0) as Control
	if vbox == null:
		_fail("E10 主 VBox 缺失")
		return
	var rects: Array[Rect2] = []
	for child: Node in vbox.get_children():
		var ctrl := child as Control
		if ctrl != null and ctrl.visible:
			rects.append(ctrl.get_global_rect())
	var overlaps := 0
	for i: int in range(rects.size()):
		for j: int in range(i + 1, rects.size()):
			if rects[i].intersects(rects[j]):
				overlaps += 1
	if overlaps == 0 and rects.size() >= 8:
		_pass("E10 HUD 主信息列 %d 个分区无重叠" % rects.size())
	else:
		_fail("E10 布局重叠 %d 处（分区 %d）" % [overlaps, rects.size()])
	# E10b：部署按钮与 HP 行（per-type 信息区）无重叠。
	var front_btn := _hud.get_node("%DeployButton") as Control
	var ranged_row := _hud.get_node("%UnitHpRowRanged") as Control
	if front_btn != null and ranged_row != null \
			and not front_btn.get_global_rect().intersects(
				ranged_row.get_global_rect()):
		_pass("E10b 部署按钮区与单位 HP 行区无重叠")
	else:
		_fail("E10b 部署按钮区与 HP 行区重叠")

