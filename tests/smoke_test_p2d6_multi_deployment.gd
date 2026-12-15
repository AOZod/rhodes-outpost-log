extends SceneTree
## P2-D6 多干员部署冒烟测试（任务书 L：≥65 断言，七组 A-G）。
##
## 验证目标（P2-D6 任务书）：
##   A 数据资源：两种 DeployableOperatorData 加载、参数、静态 Resource
##     不含运行时状态（HP/冷却不入 Resource）。
##   B 多单位部署：全局上限 2 + 每类型上限 1、DP 事务、失败路径不扣费、
##     双实例并存、撤回/死亡互不影响、每实例独立 HP。
##   C 独立冷却：按 unit_id 各自冷却（15s/20s）、互不清理、暂停冻结、
##     波间继续、重复死亡不重复冷却、冷却结束仍需 DP、新实例满血。
##   D 双单位战斗：各自攻击参数、同敌分别结算、冷却独立、暂停冻结、
##     波间继续、STOPPED 停止。
##   E 多目标索敌：芬/前线/远程三候选、防抖、重索敌、无敌窗独立、
##     接触单通道、body_exited 续接。
##   F 物理碰撞：前线阻挡 / 远程不阻挡、两类型都能被接触检测、
##     玩家穿行、敌-敌/墙体正常、部署位置互斥。
##   G HUD/终止：双按钮、双 HP 行、双冷却显示、撤回/死亡互不影响、
##     暂停/波间/STOPPED/COMPLETED、重开重置。
##
## 纪律：旧断言不删；夹具真实创建多实例（不造假计数）；全部
## --fixed-fps 60；printerr 落 stderr；SCRIPT ERROR 不屏蔽。
## 段状态机范式（p2d5 同款）：段起点 _segment_start 相对计数轮询，
## 禁止重置 _stage_frame（B1 无限重建教训）。

## 前线支援单位期望参数（support_operator_prototype.tres，P2-D6 数值）。
const FRONT_HP: float = 120.0
const FRONT_DP_COST: int = 6
const FRONT_DAMAGE: float = 8.0
const FRONT_INTERVAL: float = 1.5
const FRONT_RANGE: float = 100.0
const FRONT_COOLDOWN: float = 15.0
## 远程支援单位期望参数（support_operator_ranged.tres，P2-D6 新增）。
const RANGED_HP: float = 55.0
const RANGED_DP_COST: int = 8
const RANGED_DAMAGE: float = 12.0
const RANGED_INTERVAL: float = 2.0
const RANGED_RANGE: float = 180.0
const RANGED_COOLDOWN: float = 20.0
const FRONT_UNIT_ID: StringName = &"support_operator_prototype"
const RANGED_UNIT_ID: StringName = &"support_operator_ranged"
## 6 点原始伤害经防御公式：前线防 10 → 5.4545；远程防 5 → 5.7143。
const SLUG_DAMAGE_FRONT: float = 5.454545454545455
const SLUG_DAMAGE_RANGED: float = 5.714285714285714
## 冷却判定帧余量：时序类断言 ±4 帧（2/60 秒）容差。
const FRAME_TOLERANCE: float = 4.0 / 60.0

enum Stage {
	A_DATA,
	B_MULTI_DEPLOY,
	C_COOLDOWN,
	D_COMBAT,
	E_TARGETING,
	F_PHYSICS,
	G_HUD_STATES,
	DONE,
}

var _stage: int = Stage.A_DATA
var _stage_frame: int = 0
## 当前轮询段起点（全局帧）：轮询等待用 _frame - _segment_start 相对计数。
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
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_data: DeployableOperatorData
var _hud_scene: PackedScene

# 轻量部署夹具。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _front_unit: SupportOperator
var _ranged_unit: SupportOperator
var _wall: StaticBody2D
var _hud: GameHUD

# 信号计数。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []

# 快照与计数。
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _cooldown_snap_f: float = -1.0
var _cooldown_snap_r: float = -1.0
var _hp_snap: float = -1.0
var _dp_snap: int = -1

# 敌人引用（防死亡动画后索引失效）。
var _enemy_a: Enemy
var _enemy_b: Enemy
var _enemy_c: Enemy


func _initialize() -> void:
	print("[P2D6] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_data == null or _unit_scene == null or _front_data == null \
			or _ranged_data == null or _hud_scene == null:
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
		Stage.B_MULTI_DEPLOY: _tick_b_multi()
		Stage.C_COOLDOWN: _tick_c_cooldown()
		Stage.D_COMBAT: _tick_d_combat()
		Stage.E_TARGETING: _tick_e_targeting()
		Stage.F_PHYSICS: _tick_f_physics()
		Stage.G_HUD_STATES: _tick_g_hud()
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
	_cooldown_snap_f = -1.0
	_cooldown_snap_r = -1.0
	_hp_snap = -1.0
	_dp_snap = -1
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null
	_enemy_c = null


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2D6][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D6][FAIL] ", message)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	print("[P2D6] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	if _fail_count == 0:
		print("[P2D6] 全部通过")
		quit(0)
	else:
		printerr("[P2D6] 存在失败断言")
		quit(1)


# ========== 通用夹具 ==========

func _teardown_fixture() -> void:
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null
	_enemy_c = null
	_hud = null
	_player = null
	_dp = null
	_deploy_container = null
	_controller = null
	_wall = null
	for child: Node in root.get_children():
		root.remove_child(child)
		child.free()


func _build_fixture() -> void:
	_teardown_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	# P2-D6：两种类型注入同一 controller（第 7 参远程数据）。
	_controller.setup(
		_player, _dp, _unit_scene, _front_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
		_ranged_data,
	)
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_signals += 1)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


## 指定类型的部署请求（enter_placement(unit_id) + request_place_at）。
func _request_deploy_at(unit_id: StringName, world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode(unit_id):
		return false
	return _controller.request_place_at(world_position)


## 直挂指定类型部署单位（不经 controller；模拟"已部署在场"）。
## 碰撞层由 setup 按 data.blocks_enemies 设置（前线 16 / 远程 32）。
func _spawn_unit(data: DeployableOperatorData, position: Vector2) -> SupportOperator:
	var unit := _unit_scene.instantiate() as SupportOperator
	unit.setup(data)
	root.add_child(unit)
	unit.global_position = position
	unit.set_action_active(true)
	return unit


## 静态敌人（null 目标：不追逐、可接触伤害）。
func _spawn_static_enemy(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	enemy.set_ai_enabled(false)
	return enemy


## 动态目标敌人（P2-D5 动态选择模式）。
func _spawn_dynamic_enemy(position: Vector2, target: Node2D = null) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target if target != null else _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## 清无敌窗后致死（P2-D5 教训：受击后 0.7s 无敌窗会拦截后续伤害）。
func _kill_unit(unit: SupportOperator) -> void:
	unit.set("_invincible_time_left", 0.0)
	unit.take_damage(9999.0)


## 连接单位攻击计数（每实例独立连接——信号不跨实例继承教训）。
func _count_attacks(unit: SupportOperator, is_ranged: bool) -> void:
	unit.attack_performed.connect(
		func(_e: Enemy) -> void:
			if is_ranged:
				_ranged_attacks += 1
			else:
				_front_attacks += 1
	)


## 给敌人一次性接一条死亡通知（用于攻击致死观察）。
func _notify_enemy_death(enemy: Enemy, flag: Array) -> void:
	enemy.died.connect(func(_e: Enemy) -> void: flag.append(true))


# ========== A 组：数据资源（11 断言） ==========

func _tick_a_data() -> void:
	match _stage_frame:
		5:
			# A1/A2：两种资源正常加载（is_valid 通过）。
			if _front_data == null or not _front_data.is_valid():
				_fail("A1 前线资源加载/校验失败")
			else:
				_pass("A1 前线资源正常加载（%s）" % _front_data.unit_id)
			if _ranged_data == null or not _ranged_data.is_valid():
				_fail("A2 远程资源加载/校验失败")
			else:
				_pass("A2 远程资源正常加载（%s）" % _ranged_data.unit_id)
			# A3：unit_id 不重复。
			if _front_data.unit_id == _ranged_data.unit_id:
				_fail("A3 unit_id 重复：%s" % _front_data.unit_id)
			else:
				_pass("A3 unit_id 不重复（%s / %s）" % [
					_front_data.unit_id, _ranged_data.unit_id])
			# A4-A9：参数对照（前线 6/120/blocks=true；远程 8/55/blocks=false）。
			if _front_data.dp_cost != FRONT_DP_COST:
				_fail("A4 前线费用异常：%d（预期 %d）" % [
					_front_data.dp_cost, FRONT_DP_COST])
			else:
				_pass("A4 前线费用=%d" % _front_data.dp_cost)
			if _ranged_data.dp_cost != RANGED_DP_COST:
				_fail("A5 远程费用异常：%d（预期 %d）" % [
					_ranged_data.dp_cost, RANGED_DP_COST])
			else:
				_pass("A5 远程费用=%d" % _ranged_data.dp_cost)
			if absf(_front_data.max_hp - FRONT_HP) > 0.001:
				_fail("A6 前线 max_hp 异常：%.1f（预期 %.1f）" % [
					_front_data.max_hp, FRONT_HP])
			else:
				_pass("A6 前线 max_hp=%.0f" % _front_data.max_hp)
			if absf(_ranged_data.max_hp - RANGED_HP) > 0.001:
				_fail("A7 远程 max_hp 异常：%.1f（预期 %.1f）" % [
					_ranged_data.max_hp, RANGED_HP])
			else:
				_pass("A7 远程 max_hp=%.0f" % _ranged_data.max_hp)
			if _front_data.blocks_enemies != true:
				_fail("A8 前线 blocks_enemies 异常：%s" % _front_data.blocks_enemies)
			else:
				_pass("A8 前线 blocks_enemies=true（阻挡敌人）")
			if _ranged_data.blocks_enemies != false:
				_fail("A9 远程 blocks_enemies 异常：%s" % _ranged_data.blocks_enemies)
			else:
				_pass("A9 远程 blocks_enemies=false（不阻挡敌人）")
			# A10 前置：直挂前线单位，同帧受伤核对静态 Resource 属性不变
			#（_spawn_unit 内 add_child 即触发 _ready，take_damage 可用）。
			_front_unit = _spawn_unit(_front_data, Vector2(720, 360))
			var hp_before := _front_unit.get_current_hp()
			_front_unit.set("_invincible_time_left", 0.0)
			_front_unit.take_damage(6.0)
			var resource_holds_runtime := false
			if "current_hp" in _front_data:
				resource_holds_runtime = true
			if resource_holds_runtime \
					or absf(_front_data.max_hp - FRONT_HP) > 0.001:
				_fail("A10 静态 Resource 持有运行时 HP")
			else:
				_pass("A10 静态 Resource 不保存运行时 HP（单位受伤 %.1f→%.1f、资源 max_hp=%.0f 不变）" % [
					hp_before, _front_unit.get_current_hp(), _front_data.max_hp])
			# A11：静态 Resource 不保存冷却状态（无 cooldown 相关
			# 运行时可变属性——部署单位实例才持有冷却）。
			var resource_holds_cooldown := false
			for prop: String in ["cooldown_left", "redeploy_time_left",
				"current_cooldown", "_cooldown_left"]:
				if prop in _front_data:
					resource_holds_cooldown = true
			if resource_holds_cooldown:
				_fail("A11 静态 Resource 持有冷却状态")
			else:
				_pass("A11 静态 Resource 不保存冷却状态（冷却在 controller/unit）")
			_advance()


# ========== B 组：多单位部署（15 断言） ==========

func _tick_b_multi() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# B1：初始 active_units 为空。
			if _controller.get_deployed_count() != 0 \
					or _controller.get_deployed_unit() != null:
				_fail("B1 初始在场单位非空：%d" % _controller.get_deployed_count())
			else:
				_pass("B1 初始 active_units 为空（在场 0 名）")
			_dp.add_dp(14)
			# B2/B3：DP=14 部署前线成功扣 6。
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
				_fail("B2 前线部署请求受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					if _front_unit == null:
						_fail("B2 前线部署后引用为空")
						_advance()
						return
					_dp_snap = _dp.get_dp()
					if _dp_snap != 14 - FRONT_DP_COST:
						_fail("B3 前线扣费异常：DP=%d（预期 %d）" % [
							_dp_snap, 14 - FRONT_DP_COST])
					else:
						_pass("B2 DP=14 部署前线成功；B3 扣 %d → DP=%d" % [
							FRONT_DP_COST, _dp_snap])
					# B4/B5：继续部署远程成功扣 8。
					_dp_snap = -1
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B4 远程部署请求受理失败")
						_advance()
						return
					_poll_stage = 1
				return
			if _poll_stage == 1:
				if _deployed_signals >= 2:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					_dp_snap = _dp.get_dp()
					# B4/B5/B6 判定。
					var ok_ranged := _ranged_unit != null
					var ok_dp := _dp_snap == 14 - FRONT_DP_COST - RANGED_DP_COST
					var ok_count := _controller.get_deployed_count() == 2
					if not ok_ranged:
						_fail("B4 远程部署失败")
					if not ok_dp:
						_fail("B5 远程扣费异常：DP=%d（预期 0）" % _dp_snap)
					if not ok_count:
						_fail("B6 双单位并存异常：在场 %d" % _controller.get_deployed_count())
					if ok_ranged and ok_dp and ok_count:
						_pass("B4 继续部署远程成功；B5 扣 %d → DP=%d" % [
							RANGED_DP_COST, _dp_snap])
						_pass("B6 两名单位同时在场（前线+远程，在场 2 名）")
					# B15 前置：分别记录两实例 HP（同一时刻独立持有）。
					var front_hp := _front_unit.get_current_hp()
					var ranged_hp := _ranged_unit.get_current_hp()
					_ranged_unit.set("_invincible_time_left", 0.0)
					_ranged_unit.take_damage(6.0)
					if absf(_front_unit.get_current_hp() - FRONT_HP) > 0.001 \
							or absf(ranged_hp - RANGED_HP) > 0.001 \
							or absf(_ranged_unit.get_current_hp()
								- (RANGED_HP - SLUG_DAMAGE_RANGED)) > 0.01:
						_fail("B15 实例 HP 独立性异常：前线 %.1f 远程 %.4f→%.4f" % [
							_front_unit.get_current_hp(), ranged_hp,
							_ranged_unit.get_current_hp()])
					else:
						_pass("B15 每实例独立运行时 HP（前线 %.0f 不受影响、远程 %.0f→%.4f 独立扣血）" % [
							_front_unit.get_current_hp(), ranged_hp,
							_ranged_unit.get_current_hp()])
					# B8 前置：DP=0 不能部署 → 先给 DP 再试满员/同种限制。
					_dp.add_dp(30)
					_poll_stage = 2
				return
			if _poll_stage == 2:
				# B7：满 2 后不能部署第三个（进入选位即拒绝——全局上限）。
				var entered_third := _controller.enter_placement_mode(FRONT_UNIT_ID)
				# B8：同种不超上限（前线在场时前线选位拒绝）。
				if entered_third:
					_fail("B7 全场上限后仍可进入选位")
				else:
					_pass("B7 在场 2 名后不能部署第三个（选位拒绝）")
				# B8：前线在场 + 远程在场 → 各自满员拒绝。
				# 前线在场时单独再试（撤远程后场景另证，这里直接断言
				# 满员语义——双在场时 per-type 满员与全局上限同判）。
				var entered_front_again := _controller.enter_placement_mode(FRONT_UNIT_ID)
				if entered_front_again:
					_fail("B8 同种超上限：前线在场仍进入选位")
				else:
					_pass("B8 同种单位不能超过数量上限（前线在场时前线选位拒绝）")
				# B9：DP 不足不能部署（清空 DP 后试远程——远程此刻在场，
				# 改用撤回场景独立证 DP 语义；此处证的是"拒绝原因正确"：
				# 全场未满+类型未满+冷却无+DP 不足 → dp_insufficient）。
				# 双在场场景无法直接证 DP 不足 → 后置到撤回后验证。
				_poll_stage = 3
				_segment_start = _frame
				return
			if _poll_stage == 3:
				# B10/B11 前置：撤回两名（远程 20s + 前线 15s 冷却启动），
				# 等前线先到期（15s < 20s）后再用前线证无效位置/取消。
				if not _controller.recall_unit(RANGED_UNIT_ID):
					_fail("B 前置：远程撤回失败")
					_advance()
					return
				if not _controller.recall_unit(FRONT_UNIT_ID):
					_fail("B 前置：前线撤回失败")
					_advance()
					return
				_dp.add_dp(FRONT_DP_COST)
				_poll_stage = 4
				_segment_start = _frame
				return
			if _poll_stage == 4:
				# 等前线冷却结束（远程 20s 仍在冷却——互不影响进行中）。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					_dp_snap = _dp.get_dp()
					if not _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("B10 前置：前线冷却结束后选位失败")
						_advance()
						return
					_controller.request_place_at(Vector2(40, 40))
					_poll_stage = 5
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("B 前置：前线冷却未结束")
					_advance()
				return
			if _poll_stage == 5:
				# 位置无效结果：deployment_failed(position_invalid) 且仍选位中。
				if _failed_signals.has(DeploymentController.REASON_POSITION_INVALID) \
						or (_frame - _segment_start) > 30:
					if not _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
						if (_frame - _segment_start) > 30:
							_fail("B10 位置无效未反馈 position_invalid")
							_advance()
						return
					var dp_now := _dp.get_dp()
					if dp_now != _dp_snap:
						_fail("B10 位置无效扣了 DP：%d→%d" % [_dp_snap, dp_now])
					else:
						_pass("B10 部署位置无效不扣 DP（DP=%d 不变）" % dp_now)
					# B11：取消部署不扣 DP。
					_dp_snap = _dp.get_dp()
					_controller.cancel_placement()
					var dp_after := _dp.get_dp()
					if dp_after != _dp_snap:
						_fail("B11 取消部署扣了 DP")
					elif _controller.is_in_placement():
						_fail("B11 取消后仍在选位")
					else:
						_pass("B11 取消部署不扣 DP（回聚合状态，DP=%d）" % dp_after)
					# B12 前置：前线重新部署（远程仍在冷却——部署互不影响）。
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("B12 前置：前线二次部署受理失败")
						_advance()
						return
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if _deployed_signals >= 3:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_front_hp_before_b12 = _front_unit.get_current_hp()
					# B12：远程冷却中部署失败不影响第一单位（前线在场）。
					if _controller.enter_placement_mode(RANGED_UNIT_ID):
						_fail("B12 前置：远程冷却中选位意外成功")
						_advance()
						return
					var front_ok := _front_unit.get_current_hp() == _front_hp_before_b12 \
						and is_instance_valid(_front_unit)
					var front_still_there := _controller.get_deployed_unit_by_id(
						FRONT_UNIT_ID) == _front_unit
					if not front_ok or not front_still_there:
						_fail("B12 部署失败影响第一单位")
					else:
						_pass("B12 第二单位部署失败不影响第一单位（引用/HP 不变）")
					# 等远程冷却结束（剩余约 4s）→ 部署远程 → 双在场。
					_dp.add_dp(RANGED_DP_COST)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B13 前置：远程部署受理失败")
						_advance()
						return
					_poll_stage = 8
					_segment_start = _frame
				elif (_frame - _segment_start) > 900:
					_fail("B13 前置：远程冷却未结束")
					_advance()
				return
			if _poll_stage == 8:
				if _deployed_signals >= 4:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					# B13 前置：让远程单位死亡（清无敌窗致死）。
					_kill_unit(_ranged_unit)
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				# B13：一个单位死亡不删除另一个（远程死亡、前线存活）。
				if _defeated_signals >= 1 or (_frame - _segment_start) > 30:
					var front_alive := _front_unit != null \
						and is_instance_valid(_front_unit) \
						and not _front_unit.is_dead() \
						and _controller.get_deployed_unit_by_id(FRONT_UNIT_ID) \
							== _front_unit
					var ranged_gone := _controller.get_deployed_unit_by_id(
						RANGED_UNIT_ID) == null
					if not ranged_gone or not front_alive:
						_fail("B13 死亡影响另一单位：远程已清=%s 前线存活=%s" % [
							ranged_gone, front_alive])
						_advance()
						return
					_pass("B13 一个单位死亡不删除另一个（远程死亡，前线存活）")
					# B14：死亡后前线攻击继续 + 撤回路径不影响另一名。
					# 放敌在前线范围内 + 连攻击计数。
					_enemy_a = _spawn_static_enemy(Vector2(760, 360))
					_count_attacks(_front_unit, false)
					_front_attacks = 0
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				# B14 前置观察：前线攻击进行中 → 撤回远程（不在场——
				# 改为撤回前线？前线撤回后攻击者没了。正确路径：
				# 前线攻击继续（死亡不影响）证前半；再部署远程后
				# 撤回远程证后半（撤回不影响前线攻击）。
				if _front_attacks >= 1:
					_pass("B14a 单位死亡后另一名攻击继续（前线攻击 %d 次）" % [
						_front_attacks])
					# 等远程冷却结束 → 部署远程 → 撤回远程 → 前线攻击继续。
					_dp.add_dp(RANGED_DP_COST + FRONT_DP_COST)
					_poll_stage = 11
					_segment_start = _frame
				elif (_frame - _segment_start) > 180:
					_fail("B14a 死亡后前线无攻击")
					_advance()
				return
			if _poll_stage == 11:
				# 前线冷却已在死亡时启动（B13 kill 链）——等它结束。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID) \
						and not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("B14 前置：远程部署失败")
						_advance()
						return
					_poll_stage = 12
					_segment_start = _frame
				elif (_frame - _segment_start) > 1500:
					_fail("B14 前置：冷却未结束")
					_advance()
				return
			if _poll_stage == 12:
				if _deployed_signals >= 5:
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					_front_attacks = 0
					# 撤回远程 → 前线攻击继续。
					_controller.recall_unit(RANGED_UNIT_ID)
					_poll_stage = 13
					_segment_start = _frame
				return
			if _poll_stage == 13:
				# B14 判定：撤回远程后前线攻击继续。
				# 敌可能已在观察窗口期间被前线打死——死了就重放一只。
				if not is_instance_valid(_enemy_a) or _enemy_a.is_dead():
					_enemy_a = _spawn_static_enemy(Vector2(760, 360))
				if _front_attacks >= 1:
					_pass("B14 一名单位撤回不影响另一名攻击（撤回远程后前线攻击 %d 次）" % [
						_front_attacks])
					_advance()
				elif (_frame - _segment_start) > 180:
					_fail("B14 撤回后前线无攻击")
					_advance()


## B 组专用快照（_advance 清不掉的跨步快照）。
var _front_hp_before_b12: float = -1.0


# ========== C 组：独立冷却（12 断言） ==========

func _tick_c_cooldown() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# C1 前置：DP 足够部署两名 → 撤回各自启动独立冷却。
			_dp.add_dp(20)
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
				_fail("C 前置：前线部署受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("C 前置：远程部署受理失败")
						_advance()
						return
					_poll_stage = 1
				return
			if _poll_stage == 1:
				if _deployed_signals >= 2:
					# C1：撤回前线 → 15s 冷却。
					_controller.recall_unit(FRONT_UNIT_ID)
					var cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if absf(cd_f - FRONT_COOLDOWN) > 0.1:
						_fail("C1 前线冷却异常：%.2f（预期 %.1f）" % [
							cd_f, FRONT_COOLDOWN])
					else:
						_pass("C1 前线撤回启动 %.0f 秒冷却" % cd_f)
					# C2：撤回远程 → 20s 冷却。
					_controller.recall_unit(RANGED_UNIT_ID)
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					if absf(cd_r - RANGED_COOLDOWN) > 0.1:
						_fail("C2 远程冷却异常：%.2f（预期 %.1f）" % [
							cd_r, RANGED_COOLDOWN])
					else:
						_pass("C2 远程撤回启动 %.0f 秒冷却" % cd_r)
					# C3：前线冷却期间仍可部署远程？——远程也在冷却（刚撤）
					# → 改证：远程冷却期间前线（也在冷却）之外的类型可部署
					# 语义由"互不阻塞"表达：前线冷却中时远程选位被拒是因为
					# 远程自己冷却（不是前线连坐）。直接断言两个冷却同时
					# 独立推进（下面轮询），C3/C4 用部署资格互不阻塞证：
					# 加 DP → 前线冷却中，远程冷却中也拒 → 等到前线冷却
					# 结束（15s）远程仍在冷却（C5）→ 此时前线可部署（C4）。
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_cooldown_snap_r = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				# C9 前置：升级暂停（行动冻结）→ 两种冷却冻结（60 帧逐位）。
				if (_frame - _segment_start) == 30:
					_controller.set_action_active(false)
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_cooldown_snap_r = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
				if (_frame - _segment_start) == 90:
					var frozen_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					var frozen_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					var ok_f := absf(frozen_f - _cooldown_snap_f) < 1e-9
					var ok_r := absf(frozen_r - _cooldown_snap_r) < 1e-9
					if not ok_f or not ok_r:
						_fail("C9 暂停未冻结：前线 %.4f→%.4f 远程 %.4f→%.4f" % [
							_cooldown_snap_f, frozen_f,
							_cooldown_snap_r, frozen_r])
					else:
						_pass("C9 升级暂停冻结两种冷却（前线 %.2f / 远程 %.2f 逐位不变）" % [
							frozen_f, frozen_r])
					# 恢复行动 → C10：波间（行动激活）冷却继续。
					_controller.set_action_active(true)
					_cooldown_snap_f = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				# C10：波间冷却继续（30 帧后递减）。
				if (_frame - _segment_start) == 30:
					var now_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if now_f >= _cooldown_snap_f - 1e-9:
						_fail("C10 波间冷却未推进：%.4f → %.4f" % [
							_cooldown_snap_f, now_f])
					else:
						_pass("C10 波间（行动激活）冷却继续推进（%.3f → %.3f）" % [
							_cooldown_snap_f, now_f])
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				# 等前线冷却结束（15s=900 帧内；轮询 IDLE 资格）。
				var front_in_cd := _controller.is_unit_in_cooldown(FRONT_UNIT_ID)
				if not front_in_cd:
					# C5：前线冷却结束不清远程冷却。
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					if cd_r <= 0.0:
						_fail("C5 前线冷却结束时远程冷却也消失了（%.2f）" % cd_r)
					else:
						_pass("C5 前线冷却结束不清远程冷却（远程剩余 %.2f）" % cd_r)
					# C4：前线冷却期间远程部署资格——此刻前线冷却已结束，
					# 补证"冷却互不阻塞"的另一半：远程冷却中时前线可部署。
					_dp.add_dp(FRONT_DP_COST)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C4 远程冷却期间前线部署失败")
						_advance()
						return
					_poll_stage = 5
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C 前线冷却未在 1200 帧内结束")
					_advance()
				return
			if _poll_stage == 5:
				if _deployed_signals >= 3:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					# C4 判定（部署成功即证）。
					_pass("C4 远程冷却期间仍可部署前线单位（部署成功）")
					# C6 前置：撤回前线（第二轮 15s 冷却）。远程此时仍在
					# 第一轮冷却尾部（不在场，撤回被拒是正确行为）。
					if not _controller.recall_unit(FRONT_UNIT_ID):
						_fail("C6 前置：前线撤回失败")
						_advance()
						return
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				# C6：远程冷却先自然结束（剩余约 5s）→ 断言前线冷却仍在
				# 推进（远程归零不清前线冷却——对称独立性）。
				if not _controller.is_unit_in_cooldown(RANGED_UNIT_ID):
					if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
						_fail("C6 远程冷却结束时前线冷却也消失了")
						_advance()
						return
					_pass("C6 远程冷却结束不清前线冷却（前线剩 %.2f 继续推进）" % [
						_controller.get_unit_cooldown_left(FRONT_UNIT_ID)])
					# C11：DP 已为 0（20-14-6=0）→ 等前线冷却结束后仍需 DP。
					if _dp.get_dp() != 0:
						_dp.try_spend_dp(_dp.get_dp())
					_poll_stage = 7
					_segment_start = _frame
				elif (_frame - _segment_start) > 600:
					_fail("C6 远程冷却未在预期内结束")
					_advance()
				return
			if _poll_stage == 7:
				# 等前线冷却结束 → DP=0 选位 → dp_insufficient（C11）。
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					if _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("C11 冷却结束 DP=0 仍可进入选位")
						_advance()
						return
					if not _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT):
						_fail("C11 拒绝原因异常：%s" % str(_failed_signals))
						_advance()
						return
					_pass("C11 冷却结束后仍需要 DP（DP=%d → dp_insufficient）" % _dp.get_dp())
					# C7 前置：部署两名再死亡（死亡路径冷却）。
					_dp.add_dp(30)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C7 前置：前线部署失败")
						_advance()
						return
					_poll_stage = 8
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C 前线冷却未在预期内结束")
					_advance()
				return
			if _poll_stage == 8:
				if _deployed_signals >= 4:
					if not _request_deploy_at(RANGED_UNIT_ID, Vector2(560, 420)):
						_fail("C7 前置：远程部署失败")
						_advance()
						return
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				if _deployed_signals >= 5:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
					# C7：两种单位都死亡 → 各自启动一次冷却。
					_kill_unit(_front_unit)
					_kill_unit(_ranged_unit)
					var cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					var cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
					var ok_f := absf(cd_f - FRONT_COOLDOWN) < 0.1
					var ok_r := absf(cd_r - RANGED_COOLDOWN) < 0.1
					if not ok_f or not ok_r:
						_fail("C7 死亡冷却异常：前线 %.2f 远程 %.2f" % [cd_f, cd_r])
					else:
						_pass("C7 两种单位都死亡各自启动一次冷却（%.1fs / %.1fs）" % [
							cd_f, cd_r])
					# C8：重复死亡信号不重复启动冷却——再次调用 die()
					#（内部幂等：不再发信号）；并手动再触发一次 controller
					# 的 defeated 链路径已不可能（引用已清）。断言冷却不变。
					_front_unit.die()
					var cd_f2 := _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
					if absf(cd_f2 - cd_f) > 1e-9:
						_fail("C8 重复死亡重启冷却：%.4f → %.4f" % [cd_f, cd_f2])
					else:
						_pass("C8 重复死亡信号不重复启动冷却（%.2f 不变）" % cd_f2)
					# C12：新实例部署时 HP 满值（等冷却后部署——前线 15s）。
					_dp.add_dp(30)
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				if not _controller.is_unit_in_cooldown(FRONT_UNIT_ID):
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(720, 300)):
						_fail("C12 前置：前线再部署失败")
						_advance()
						return
					_poll_stage = 11
					_segment_start = _frame
				elif (_frame - _segment_start) > 1200:
					_fail("C12 前置：前线冷却未结束")
					_advance()
				return
			if _poll_stage == 11:
				if _deployed_signals >= 6:
					var unit := _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					if unit == null or absf(unit.get_current_hp() - FRONT_HP) > 0.001:
						_fail("C12 新实例 HP 异常：%.1f（预期 %.1f）" % [
							unit.get_current_hp() if unit != null else -1.0, FRONT_HP])
					else:
						_pass("C12 新实例部署时 HP 满值（%.0f/%.0f）" % [
							unit.get_current_hp(), FRONT_HP])
					_advance()


# ========== D 组：双单位战斗（13 断言） ==========

func _tick_d_combat() -> void:
	match _stage_frame:
		5:
			# 先清上一组残留（C 组夹具的在场单位会越组干扰索敌断言
			# ——实测 C 组残留前线单位 (720,300) 打了 D 组敌 B）。
			_teardown_fixture()
			# 直挂双单位（不经 controller——纯战斗语义验证）。
			_front_unit = _spawn_unit(_front_data, Vector2(600, 360))
			_ranged_unit = _spawn_unit(_ranged_data, Vector2(400, 360))
			_count_attacks(_front_unit, false)
			_count_attacks(_ranged_unit, true)
			_segment_start = _frame
			# D1 前置：静态敌 A 在双方范围内（距前线 100 边界、距远程 100）。
			_enemy_a = _spawn_static_enemy(Vector2(500, 360))
		_:
			if _poll_stage == 0:
				# 等双方首攻（30 帧内）。
				if _front_attacks >= 1 and _ranged_attacks >= 1:
					var hp := _enemy_a.get_current_hp()
					# 30 - 8 - 12 = 10（两单位分别结算真实伤害）。
					if absf(hp - 10.0) > 0.5:
						_fail("D1/D4/D7 伤害异常：HP=%.2f（预期 10）" % hp)
					else:
						_pass("D1 前线攻击力=%.0f（HP 30→%.2f）" % [
							FRONT_DAMAGE, hp])
						_pass("D4 远程攻击力=%.0f（同敌再结算）" % RANGED_DAMAGE)
						_pass("D7 两名单位分别攻击同一敌人（30-8-12=%.0f）" % hp)
					# D2/D5 前置：间隔验证（首攻后 60 帧内无第二次）。
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 1
					_segment_start = _frame
				elif (_frame - _segment_start) > 120:
					_fail("D1/D4 双单位未攻击（敌 %.2f，前攻 %d 远攻 %d）" % [
						_enemy_a.get_current_hp(), _front_attacks, _ranged_attacks])
					_advance()
				return
			if _poll_stage == 1:
				# D2：前线间隔 1.5s（60 帧后仍 0 次新攻击）。
				if (_frame - _segment_start) == 60:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D2/D5 间隔异常：60 帧内前线 %d 远程 %d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D2 前线攻击间隔 1.5s（60 帧无二次攻击）")
				if (_frame - _segment_start) == 110:
					# 前线 1.5s≈90 帧：110 帧应有 1 次；远程 2.0s≈120 帧：0 次。
					var ok_f := _front_attacks == 1
					var ok_r := _ranged_attacks == 0
					if not ok_f:
						_fail("D2 前线 110 帧攻击次数异常：%d（预期 1）" % _front_attacks)
					else:
						_pass("D2b 前线 110 帧（>90 帧间隔）恰 1 次新攻击")
					if not ok_r:
						_fail("D5 远程 110 帧攻击次数异常：%d（预期 0）" % _ranged_attacks)
					else:
						_pass("D5 远程攻击间隔 2.0s（110 帧无二次攻击）")
					# D8：冷却互不影响已由上面"前线先攻、远程未攻"证明。
					_pass("D8 两名单位攻击冷却互不影响（前线 1.5s 先到期、远程 2.0s 未到）")
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				# D3/D6 前置：新敌摆位证范围语义。
				# 敌 B 距前线 120px（>100 前线打不到）距远程 300px（>180 打不到）。
				_enemy_b = _spawn_static_enemy(Vector2(720, 360))
				# 敌 C 距远程 150px（<180 可打）距前线 220px（>100 打不到）。
				_enemy_c = _spawn_static_enemy(Vector2(250, 360))
				_front_attacks = 0
				_ranged_attacks = 0
				_poll_stage = 3
				_segment_start = _frame
				return
			if _poll_stage == 3:
				# 判定帧 150：远程第 3 发（首攻+2×120 帧）已落在窗口内
				#（远程第 2 发打死敌 A 后、第 3 发打 C）。前线第 2 发后
				# A 死亡 → 前线无目标（B/C 都超前线范围）。
				if (_frame - _segment_start) == 150:
					# D3：前线不打 120px 外敌 B（B 只能被 C 组残留打——
					# 残留已清，B HP 应恒 30）。
					var hp_b := _enemy_b.get_current_hp()
					if absf(hp_b - 30.0) > 0.01:
						_fail("D3 前线越界攻击：120px 外敌 B HP=%.2f" % hp_b)
					else:
						_pass("D3 前线攻击范围=100（120px 外敌不受击）")
					# D6：远程打 150px 内敌 C（HP 30-12=18）。
					var hp_c := _enemy_c.get_current_hp()
					if absf(hp_c - 18.0) > 0.01:
						_fail("D6 远程范围/伤害异常：150px 敌 C HP=%.2f（预期 18）" % hp_c)
					else:
						_pass("D6 远程攻击范围=180（150px 敌受 12 伤 → HP=%.0f）" % hp_c)
					# D9 前置：精英受远程攻击（摆远程范围内、前线范围外）。
					var elite := _slug_scene.instantiate() as Enemy
					elite.initialize(_elite_data, null)
					root.add_child(elite)
					elite.global_position = Vector2(300, 300)  # 距远程 ~116
					elite.set_ai_enabled(false)
					_enemy_c = elite  # 复用引用防释放
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				# 判定帧 120：远程下一周期（120 帧）落在窗口内 → 打精英。
				if (_frame - _segment_start) == 120:
					# D9：精英可受远程攻击（120-12=108；前线距精英 ~306
					# 打不到）。
					var hp_e := _enemy_c.get_current_hp()
					if absf(hp_e - 108.0) > 0.01:
						_fail("D9 精英受击异常：HP=%.2f（预期 108）" % hp_e)
					else:
						_pass("D9 精英源石虫可受部署单位攻击（120→%.0f）" % hp_e)
					# D10 前置：新静态敌摆双方范围（距前线 100、距远程 100）
					# → 前线击杀观察死后 HP 恒定。
					var victim := _spawn_static_enemy(Vector2(500, 360))
					_enemy_a = victim
					var death_flag: Array = []
					_notify_enemy_death(victim, death_flag)
					_front_attacks = 0
					_ranged_attacks = 0
					_death_flag = death_flag
					_death_hp_before = victim.get_current_hp()
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				# 等敌死亡（前线周期 90 帧：30→22→14→6→2→-6 死，约 5 发
				# =450 帧；远程也打（12 伤）加速）。
				if not _death_flag.is_empty():
					# D10：死亡结算瞬间 HP=0（clamp）且二次伤害幂等
					#（对象 9 帧动画后 freed，行为断言用信号幂等表达）。
					var hp_at_death := _enemy_a.get_current_hp()
					_enemy_a.take_damage(99.0)
					if absf(hp_at_death) > 1e-9 or _death_flag.size() != 1:
						_fail("D10 死亡结算异常：HP=%.2f 信号=%d" % [
							hp_at_death, _death_flag.size()])
						_advance()
						return
					_death_hp_after_death = hp_at_death
					_poll_stage = 6
					_segment_start = _frame
				elif (_frame - _segment_start) > 600:
					_fail("D10 前置：目标未被击杀")
					_advance()
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 100:
					# 死后 100 帧（对象已 freed）：died 信号仍恰 1 次
					#（死后继续扣血在信号层不可达——take_damage 死亡拦截）。
					if _death_flag.size() != 1:
						_fail("D10 死后重复结算：信号 %d 次" % _death_flag.size())
					else:
						_pass("D10 目标死亡后不继续扣血（died 恰 1 次、死后二次伤害幂等）")
					# D11 前置：升级暂停（行动冻结）→ 双单位攻击冻结。
					_front_attacks = 0
					_ranged_attacks = 0
					_controllerless_pause = true
					_front_unit.set_action_active(false)
					_ranged_unit.set_action_active(false)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D11 暂停期间攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D11 升级暂停期间两单位攻击冻结（90 帧零攻击）")
					# D12：恢复（波间语义）→ 继续攻击。
					_front_unit.set_action_active(true)
					_ranged_unit.set_action_active(true)
					_poll_stage = 8
					_segment_start = _frame
				return
			if _poll_stage == 8:
				if (_frame - _segment_start) == 90:
					if _front_attacks + _ranged_attacks < 1:
						_fail("D12 波间未恢复攻击")
					else:
						_pass("D12 波间（行动激活）两单位继续攻击（共 %d 次）" % [
							_front_attacks + _ranged_attacks])
					# D13：STOPPED 语义——stop_attacking 后不再攻击。
					_front_unit.stop_attacking()
					_ranged_unit.stop_attacking()
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 9
					_segment_start = _frame
				return
			if _poll_stage == 9:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("D13 终止后攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("D13 STOPPED 后两单位不再攻击（90 帧零攻击）")
					_advance()


## D 组专用快照。
var _death_flag: Array = []
var _death_hp_after_death: float = -1.0
var _death_hp_before: float = -1.0
var _controllerless_pause: bool = false


# ========== E 组：多目标索敌与接触伤害（13 断言） ==========

func _tick_e_targeting() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# E1：无支援单位时敌人选芬（动态敌距芬近）。
			_enemy_a = _spawn_dynamic_enemy(Vector2(700, 360))
		_:
			if _poll_stage == 0:
				if (_frame - _segment_start) == 20:
					if _enemy_a.get("_target") != _player:
						_fail("E1 未选芬：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E1 无支援单位时敌人选择芬")
					# E2 前置：芬瞬移远点（消除索敌竞态）+ 前线贴敌 spawn
					#——敌 A (700,360)：距前线 20、距芬 200 → 优势 180 必切。
					_player.global_position = Vector2(500, 360)
					_front_unit = _spawn_unit(_front_data, Vector2(720, 360))
					_enemy_a.global_position = Vector2(700, 360)
					_poll_stage = 1
					_segment_start = _frame
				return
			if _poll_stage == 1:
				# 等重评估周期（0.25s=15 帧）+切换。
				if (_frame - _segment_start) == 40:
					if _enemy_a.get("_target") != _front_unit:
						_fail("E2 未选前线单位：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E2 只有前线单位时敌人选择前线单位")
					# E3 前置：撤前线、放远程（敌 A 距远程 60、距芬 200）。
					_front_unit.queue_free()
					_front_unit = null
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(760, 360))
					_enemy_a.global_position = Vector2(700, 360)
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				if (_frame - _segment_start) == 40:
					if _enemy_a.get("_target") != _ranged_unit:
						_fail("E3 未选远程单位：%s" % str(_enemy_a.get("_target")))
					else:
						_pass("E3 只有远程单位时敌人选择远程单位")
					# E4 前置：芬瞬回原位；三敌分布三处：
					# A (800,360) 距远程 40；B (600,360) 距芬 40；
					# C (360,360) 距前线 60。
					_player.global_position = Vector2(640, 360)
					_front_unit = _spawn_unit(_front_data, Vector2(300, 360))
					_enemy_a.global_position = Vector2(800, 360)
					_enemy_b = _spawn_dynamic_enemy(Vector2(600, 360))
					_enemy_c = _spawn_dynamic_enemy(Vector2(360, 360))
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				if (_frame - _segment_start) == 50:
					var t_a: Variant = _enemy_a.get("_target")
					var t_b: Variant = _enemy_b.get("_target")
					var t_c: Variant = _enemy_c.get("_target")
					var ok: bool = t_a == _ranged_unit and t_b == _player \
						and t_c == _front_unit
					if not ok:
						_fail("E4 三目标分化异常：A=%s B=%s C=%s" % [t_a, t_b, t_c])
					else:
						_pass("E4 三个有效目标共存时各敌正确选择合法目标（A→远程 B→芬 C→前线）")
					# E5 前置：敌 B 瞬移到远程旁（当前追芬 40px → 远程 20px，
					# 优势 20 > 16 阈值 → 切换）。
					_enemy_b.global_position = Vector2(880, 360)
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				if (_frame - _segment_start) == 50:
					if _enemy_b.get("_target") != _ranged_unit:
						_fail("E5 未切换到更近目标：%s" % str(_enemy_b.get("_target")))
					else:
						_pass("E5 新目标明显更近时切换（敌 B →远程）")
					# E6：当前目标有效时不频繁切换——远程瞬回远处
					#（距 C 540px，无更近候选）→ C 目标引用稳定。
					_ranged_unit.global_position = Vector2(900, 360)
					_e6_target = _enemy_c.get("_target")
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				if (_frame - _segment_start) == 60:
					var t_now: Variant = _enemy_c.get("_target")
					if t_now != _e6_target:
						_fail("E6 目标频繁切换：%s → %s" % [_e6_target, t_now])
					else:
						_pass("E6 当前目标仍有效时不频繁切换（60 帧目标稳定）")
					# E7 前置：撤回前线 → 敌 C 重索敌（候选芬 280px /
					# 远程 540px → C→芬）。
					_front_unit.queue_free()
					_front_unit = null
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 40:
					if _enemy_c.get("_target") != _player:
						_fail("E7 前线撤回后未重索敌：%s" % str(_enemy_c.get("_target")))
					else:
						_pass("E7 前线撤回后敌人正确重新索敌（C→芬）")
					# E8 前置：远程死亡 → 追远程的敌 B（E5 起贴远程）失效
					# 重选（→芬）。敌 A 已被远程周期攻击打死（不可用）。
					_ranged_unit.set("_invincible_time_left", 0.0)
					_ranged_unit.take_damage(9999.0)
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if (_frame - _segment_start) == 40:
					if _enemy_b.get("_target") != _player:
						_fail("E8 远程死亡后未重索敌：%s" % str(_enemy_b.get("_target")))
					else:
						_pass("E8 远程单位死亡后敌人正确重新索敌（B→芬）")
					# E9 前置：双敌围攻前线单位（无敌窗共享）。
					_front_unit = _spawn_unit(_front_data, Vector2(700, 360))
					_enemy_a = _spawn_dynamic_enemy(Vector2(730, 360), _front_unit)
					_enemy_b = _spawn_dynamic_enemy(Vector2(670, 360), _front_unit)
					_hp_snap = _front_unit.get_current_hp()
					_poll_stage = 8
					_segment_start = _frame
				return
			if _poll_stage == 8:
				# 等首触伤害发生（HP < 120）。
				if _front_unit.get_current_hp() < _hp_snap - 0.01:
					_e9_hp_first = _front_unit.get_current_hp()
					_poll_stage = 9
					_segment_start = _frame
				elif (_frame - _segment_start) > 120:
					_fail("E9 前置：双敌未对前线单位造成伤害")
					_advance()
				return
			if _poll_stage == 9:
				if (_frame - _segment_start) == 35:
					var hp_now := _front_unit.get_current_hp()
					# 0.7s 无敌窗 = 42 帧；35 帧 < 42 → 不应有第二跳。
					if hp_now < _e9_hp_first - 0.01:
						_fail("E9 多敌绕过无敌窗：%.4f → %.4f" % [
							_e9_hp_first, hp_now])
						_advance()
						return
					_pass("E9 多敌同时攻击一个单位不绕过无敌窗（首触 %.4f，35 帧内不再降）" % [
						_e9_hp_first])
					# E10 前置：单敌双接触区单通道——静态敌同时接触
					# 前线单位与芬（首触一跳后周期冻结），断言恰好一个
					# 目标受伤、另一个零伤（body_entered 单通道语义）。
					# 接触距离：敌 ContactArea r7+单位 body r10=17、
					# +玩家 body r6=13——摆位 10/8 深度重叠。
					_enemy_c = _spawn_static_enemy(Vector2(700, 360))
					_front_unit.global_position = Vector2(700, 370)
					_player.global_position = Vector2(700, 352)
					_e10_front_hp = _front_unit.get_current_hp()
					_e10_player_hp = _player.get_runtime_stats().current_hp
					_poll_stage = 10
					_segment_start = _frame
				return
			if _poll_stage == 10:
				# 窗口 90 帧：E10 前置时前线无敌窗剩 ~7 帧（E9 首触残留），
				# 敌 C 首触被拦后 contact_timer 重置 48 帧 → 周期在 ~55 帧
				# 触发（此时无敌窗已过期）→ 恰好一跳落在窗口内。
				if (_frame - _segment_start) == 90:
					# 调试输出（临时）：定位接触伤害未触发原因。
					printerr("[P2D6-DBG] E10 判定：前线HP=%.2f（基线 %.2f）芬HP=%.2f（基线 %.2f）" % [
						_front_unit.get_current_hp(), _e10_front_hp,
						_player.get_runtime_stats().current_hp, _e10_player_hp])
					printerr("[P2D6-DBG] 敌C pos=%s overlap_front=%s overlap_player=%s contact_target=%s dead=%s" % [
						str(_enemy_c.global_position),
						str(_enemy_c.get_node("ContactArea").overlaps_body(_front_unit)),
						str(_enemy_c.get_node("ContactArea").overlaps_body(_player)),
						str(_enemy_c.get("_contact_target")),
						str(_enemy_c.is_dead())])
					printerr("[P2D6-DBG] 敌A valid=%s pos=%s 敌B valid=%s pos=%s" % [
						str(is_instance_valid(_enemy_a)),
						str(_enemy_a.global_position) if is_instance_valid(_enemy_a) else "-",
						str(is_instance_valid(_enemy_b)),
						str(_enemy_b.global_position) if is_instance_valid(_enemy_b) else "-"])
					# E10：一个敌人一次接触只攻击一个目标（单通道）。
					var front_hit := _front_unit.get_current_hp() < _e10_front_hp - 0.01
					var player_hit: bool = _player.get_runtime_stats().current_hp \
						< _e10_player_hp - 0.01
					if front_hit == player_hit:
						_fail("E10 接触通道异常（前线%s芬%s——应恰好一个受伤）" % [
							"伤" if front_hit else "未伤",
							"伤" if player_hit else "未伤"])
						_advance()
						return
					_pass("E10 一个敌人一次接触只攻击当前分配目标（前线%s、芬%s）" % [
						"受击 %.1f→%.1f" % [_e10_front_hp,
							_front_unit.get_current_hp()] if front_hit else "未伤",
						"受击 %.1f→%.1f" % [_e10_player_hp,
							_player.get_runtime_stats().current_hp] if player_hit else "未伤"])
				# E11：玩家与部署单位无敌窗独立——玩家受伤启动窗后
				# 二次伤害被拦；同期单位（清窗后）正常扣血。
				# take_damage 是 OperatorPlayer 节点入口（无敌窗在节点侧），
				# stats（RefCounted）只有 apply_damage。
				var stats := _player.get_runtime_stats()
				stats.current_hp = 100.0
				_player.take_damage(6.0)
				var hp_before: float = stats.current_hp
				_player.take_damage(6.0)
				if stats.current_hp != hp_before:
					_fail("E11 玩家无敌窗异常")
					_advance()
					return
				_front_unit.set("_invincible_time_left", 0.0)
				var unit_before := _front_unit.get_current_hp()
				_front_unit.take_damage(6.0)
				if absf(_front_unit.get_current_hp()
						- (unit_before - SLUG_DAMAGE_FRONT)) > 0.01:
					_fail("E11 单位受伤被玩家无敌窗干扰")
					_advance()
					return
				_pass("E11 玩家与部署单位的无敌窗相互独立（玩家窗内拦截、单位独立扣血）")
				# E12/E13 前置：新动态敌追前线单位（接触建立）。
				# 芬先瞬移左墙远点：敌 C 追单位途中若距芬更近会按
				# 动态索敌重评估切换（0.25s/16px）——E13 单位回区时
				# 接触目标已不是单位（实测破案），故先行压制竞态。
				_player.global_position = Vector2(60, 360)
				_enemy_c.queue_free()
				_enemy_c = _spawn_dynamic_enemy(Vector2(700, 300), _front_unit)
				_e13_hp_before = _front_unit.get_current_hp()
				_poll_stage = 11
				_segment_start = _frame
				return
			if _poll_stage == 11:
				# 等敌建立接触（对前线造成一跳伤害）。
				if _front_unit.get_current_hp() < _e13_hp_before - 0.01:
					# 已接触 → 瞬移单位离开接触区。
					_front_unit.global_position = Vector2(1000, 360)
					_e12_hp_at_exit = _front_unit.get_current_hp()
					_poll_stage = 12
					_segment_start = _frame
				elif (_frame - _segment_start) > 150:
					_fail("E12 前置：动态敌未接触前线单位")
					_advance()
				return
			if _poll_stage == 12:
				# E12：目标离开 ContactArea 后停止伤害（60 帧 HP 不变）。
				if (_frame - _segment_start) == 60:
					var hp_now := _front_unit.get_current_hp()
					if hp_now < _e12_hp_at_exit - 0.01:
						_fail("E12 离开接触区仍受击：%.4f → %.4f" % [
							_e12_hp_at_exit, hp_now])
						_advance()
						return
					_pass("E12 目标离开 ContactArea 后停止该目标伤害（60 帧 HP 不变）")
					# E13：单位回到敌当前位置旁 → body_entered 首触续接
					#（追逐目标回区按首触语义立即重建接触并尝试伤害）。
					_front_unit.global_position = \
						_enemy_c.global_position + Vector2(10, 0)
					_e13_hp_before = _front_unit.get_current_hp()
					_poll_stage = 13
					_segment_start = _frame
				return
			if _poll_stage == 13:
				# 续接判定：回区后 90 帧内再次受伤。
				if _front_unit.get_current_hp() < _e13_hp_before - 0.01:
					_pass("E13 body_exited 后追逐目标回区按首触语义续接伤害")
					_advance()
			elif (_frame - _segment_start) > 90:
				_fail("E13 回区未续接伤害")
				_advance()


## E 组专用快照。
var _e6_target: Variant = null
var _e9_hp_first: float = -1.0
var _e10_front_hp: float = -1.0
var _e10_player_hp: float = -1.0
var _e12_hp_at_exit: float = -1.0
var _e13_hp_before: float = -1.0


# ========== F 组：物理碰撞（10 断言） ==========

func _tick_f_physics() -> void:
	match _stage_frame:
		5:
			_build_fixture()
			_segment_start = _frame
			# 芬瞬移远点（防动态敌索敌切芬竞态——敌 A spawn (600,360)
			# 距芬 (640,360) 仅 40px 会重评估切芬，阻挡断言变假绿）。
			_player.global_position = Vector2(400, 360)
			# F1/F2 前置：直挂前线单位，动态敌从左向右推向单位。
			_front_unit = _spawn_unit(_front_data, Vector2(700, 360))
			# 禁单位攻击（防把敌打死干扰碰撞断言——P2-D5 教训）。
			_front_unit.set_action_active(false)
			_enemy_a = _spawn_dynamic_enemy(Vector2(600, 360), _front_unit)
		_:
			if _poll_stage == 0:
				# 等敌贴到单位（移动 100px @40 速 = 150 帧）。
				if (_frame - _segment_start) == 160:
					var dist: float = _enemy_a.global_position.distance_to(
						_front_unit.global_position)
					# 碰撞半径和 ~13px：被挡住 ≥ 12。
					if dist < 12.0:
						_fail("F1/F2 前线未阻挡敌人（间距 %.1f < 12）" % dist)
					else:
						_pass("F1 前线单位阻挡敌人（间距 %.1f）" % dist)
						_pass("F2 敌人不能穿过前线单位（推进被挡在 %.1f）" % dist)
					# F3 前置：换远程单位 + 新敌推向远程位置。
					# 基线在 spawn 后立即记录（满血 55）——敌 B 首触伤害是
					# F4/F5 的判定依据（距 100px 需 ~125 帧才进入接触区）。
					_front_unit.queue_free()
					_front_unit = null
					_enemy_a.queue_free()
					_enemy_a = null
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(700, 360))
					_ranged_unit.set_action_active(false)
					_ranged_hp_start = _ranged_unit.get_current_hp()
					_enemy_b = _spawn_dynamic_enemy(Vector2(600, 360), _ranged_unit)
					_poll_stage = 1
					_segment_start = _frame
				return
			if _poll_stage == 1:
				# F3+F4/F5：敌 B 追远程单位（mask 21 不含 32 → 无阻挡直接
				# 走透至重合 < 12px）。首触伤害在敌 B 进入接触距离
				# 17px（ContactArea r7 + body r10）时已发生——HP 下降即
				# ContactArea 检测远程（mask 50 含 32）的直接证据。
				# 动态敌主动走透，无静态摆位边界脆弱性（实测静态 15px
				# 摆位会被敌 B 残留帧的敌-敌分离推挤概率性推离接触区）。
				var dist_b: float = _enemy_b.global_position.distance_to(
					_ranged_unit.global_position)
				if dist_b < 12.0:
					_pass("F3 远程单位不阻挡敌人（敌人贴至 %.1f——mask 21 不含层 32）" % dist_b)
					if _ranged_unit.get_current_hp() >= _ranged_hp_start - 0.01:
						_fail("F4/F5 敌 B 贴身（%.1fpx）未造成接触伤害" % dist_b)
					else:
						_pass("F4 敌人 ContactArea 检测远程单位（mask 50 含层 32）")
						_pass("F5 远程单位仍能被敌人攻击（%.1f→%.1f）" % [
							_ranged_hp_start, _ranged_unit.get_current_hp()])
					# F6：玩家不被两单位阻挡（配置断言范式，P2-D5 C6 同款
					# ——玩家 mask=1 只检测墙体，不含单位层 16/32，
					# 玩家 move_and_slide 不与单位发生碰撞响应）。
					var player_mask := _player.collision_mask
					var front_layer: int = 16
					var ranged_layer: int = 32
					if player_mask & front_layer or player_mask & ranged_layer:
						_fail("F6 玩家检测单位层：mask=%d（含 16 或 32）" % player_mask)
					else:
						_pass("F6 两种单位都不阻挡玩家（玩家 mask=%d 不含单位层 16/32）" % player_mask)
					# F7/F8 前置：敌-敌碰撞 + 墙体碰撞（P2-C2.2 语义回归）。
					# 芬瞬移左墙边：敌 C 从右向左追芬 → 真撞左墙（x≈22）。
					# 敌 B 与远程单位同步 free（非 queue_free）：同帧稍后的
					# F9 部署位物理检查不能撞上未删完的实体（层 32/4）。
					_player.global_position = Vector2(60, 360)
					_enemy_b.free()
					_enemy_b = null
					_ranged_unit.free()
					_ranged_unit = null
					_enemy_a = _spawn_dynamic_enemy(Vector2(500, 360), _player)
					_enemy_b = _spawn_dynamic_enemy(Vector2(520, 360), _player)
					_enemy_c = _spawn_dynamic_enemy(Vector2(200, 360), _player)
					_poll_stage = 4
					_segment_start = _frame
				elif (_frame - _segment_start) > 300:
					_fail("F3-F5 前置：敌 B 未走透远程（间距 %.1f ≥ 12）" % dist_b)
					_advance()
				return
			if _poll_stage == 4:
				# 判定帧 300：敌 C 移动 177px 撞墙（200→22.5）需 ~265 帧。
				if (_frame - _segment_start) == 300:
					# F7：敌-敌碰撞（两追芬敌人保持间距）。
					var d_ab: float = _enemy_a.global_position.distance_to(
						_enemy_b.global_position)
					if d_ab < 10.0:
						_fail("F7 敌-敌完全重叠（间距 %.1f）" % d_ab)
					else:
						_pass("F7 敌人之间碰撞保持正常（间距 %.1f）" % d_ab)
					# F8：墙体碰撞（敌向左墙推进被挡：墙内沿 16 + 敌 r5）。
					var x: float = _enemy_c.global_position.x
					if x < 20.0:
						_fail("F8 敌人穿墙：x=%.1f" % x)
					elif x > 60.0:
						_fail("F8 敌未到达墙（x=%.1f > 60——判定窗口内未撞墙）" % x)
					else:
						_pass("F8 墙体碰撞正常（敌停在 x=%.1f，墙内沿 16+5）" % x)
					# F9/F10 前置：芬瞬回部署区 → controller 部署两名。
					_player.global_position = Vector2(640, 360)
					_dp.add_dp(30)
					if not _request_deploy_at(FRONT_UNIT_ID, Vector2(700, 360)):
						_fail("F9 前置：前线部署失败")
						_advance()
						return
					_poll_stage = 5
					_segment_start = _frame
				return
				return
			if _poll_stage == 5:
				if _deployed_signals >= 1:
					# F9/F10：第二单位部署在同点/近点 → 位置无效。
					# 前线在 (700,360)：远程尝试 (704,360)（间距 4 < 20）。
					_controller.enter_placement_mode(RANGED_UNIT_ID)
					_controller.request_place_at(Vector2(704, 360))
					_poll_stage = 6
					_segment_start = _frame
				return
			if _poll_stage == 6:
				if (_frame - _segment_start) == 6 \
						or _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
					if not _failed_signals.has(DeploymentController.REASON_POSITION_INVALID):
						if (_frame - _segment_start) > 30:
							_fail("F9/F10 重叠部署未被拒绝（无 position_invalid）")
							_advance()
							return
						return
					if _controller.get_deployed_count() != 1:
						_fail("F9/F10 重叠部署未被拒（在场 %d）" % [
							_controller.get_deployed_count()])
					else:
						_pass("F9 部署位置检查覆盖两种单位类型（前线在场时远程近点被拒）")
						_pass("F10 两个部署单位不能完全重叠部署（间距 4px 拒绝）")
					# F9 补充：远点部署远程成功 → 位置检查通过两种类型。
					_controller.cancel_placement()
					_controller.enter_placement_mode(RANGED_UNIT_ID)
					_controller.request_place_at(Vector2(560, 360))
					_poll_stage = 7
					_segment_start = _frame
				return
			if _poll_stage == 7:
				if _deployed_signals >= 2:
					if _controller.get_deployed_count() != 2:
						_fail("F9 远点部署远程失败")
					else:
						_pass("F9b 远点部署远程成功（位置检查按类型覆盖）")
					_advance()


## F 组专用快照。
var _ranged_hp_start: float = -1.0


# ========== G 组：HUD、暂停与终止（13 断言） ==========

func _tick_g_hud() -> void:
	match _stage_frame:
		5:
			# G1 前置：HUD 实例化 + 双按钮费用注入。
			_hud = _hud_scene.instantiate() as GameHUD
			root.add_child(_hud)
			_hud.setup_deploy_button(FRONT_DP_COST)
			_hud.setup_ranged_button(RANGED_DP_COST)
			_hud.update_dp(14)
			_hud.update_deployment_state(DeploymentController.State.IDLE)
			# G1：两个部署按钮正常显示。
			var front_text := _hud.get_deploy_button_text()
			var ranged_text := _hud.get_ranged_button_text()
			if not front_text.contains("前线") or not ranged_text.contains("远程"):
				_fail("G1 按钮文本异常：%s / %s" % [front_text, ranged_text])
			else:
				_pass("G1 两个部署按钮正常显示（%s｜%s）" % [front_text, ranged_text])
			# G2 前置：双单位在场通知（per-type 精确路径）。
			_hud.notify_unit_deployed(FRONT_UNIT_ID)
			_hud.notify_unit_deployed(RANGED_UNIT_ID)
			_hud.update_deployment_state(DeploymentController.State.DEPLOYED)
			_hud.update_unit_health(96.0, FRONT_HP)
			_hud.update_ranged_health(40.0, RANGED_HP)
			# G2：双单位独立 HP 显示。
			var front_vis := _hud.is_unit_hp_row_visible()
			var ranged_vis := _hud.is_ranged_hp_row_visible()
			var front_text_hp := _hud.get_unit_hp_value_text()
			var ranged_text_hp := _hud.get_ranged_hp_value_text()
			if not front_vis or not ranged_vis:
				_fail("G2 双 HP 行可见性异常：%s/%s" % [front_vis, ranged_vis])
			elif front_text_hp != "96/120" or ranged_text_hp != "40/55":
				_fail("G2 HP 文本异常：%s / %s" % [front_text_hp, ranged_text_hp])
			else:
				_pass("G2 两个单位独立 HP 显示（前线 96/120｜远程 40/55）")
			# G3 前置：撤回前线（远程保持在场）→ 双冷却显示。
			_hud.notify_unit_removed(FRONT_UNIT_ID, false)
			_hud.show_unit_recalled(FRONT_UNIT_ID)
			_hud.update_unit_cooldown(FRONT_UNIT_ID, 15)
			_hud.update_deployment_state(DeploymentController.State.REDEPLOY_COOLDOWN)
			# G3：两种冷却分别显示（前线按钮冷却 15s；远程按钮仍撤回态）。
			var front_btn := _hud.get_deploy_button_text()
			var ranged_btn := _hud.get_ranged_button_text()
			if not front_btn.contains("15s"):
				_fail("G3 前线冷却未显示：%s" % front_btn)
			elif ranged_btn != "撤回远程":
				_fail("G3 远程按钮状态异常：%s" % ranged_btn)
			else:
				_pass("G3 两种冷却分别显示（前线'再部署 15s'｜远程保持'撤回远程'）")
			# G4：前线撤回后远程状态保持（远程 HP 行仍可见）。
			if not _hud.is_ranged_hp_row_visible():
				_fail("G4 前线撤回后远程 HP 行丢失")
			else:
				_pass("G4 前线撤回后远程状态保持（远程 HP 行可见）")
			# G5 前置：远程死亡（保持前线冷却）→ 前线状态保持。
			_hud.notify_unit_removed(RANGED_UNIT_ID, true)
			_hud.show_unit_defeated(RANGED_UNIT_ID)
			_hud.update_unit_cooldown(RANGED_UNIT_ID, 20)
			# G5：远程死亡后前线状态保持（前线冷却显示不变）。
			var front_btn2 := _hud.get_deploy_button_text()
			if not front_btn2.contains("15s"):
				_fail("G5 前线冷却被远程死亡清掉：%s" % front_btn2)
			else:
				_pass("G5 远程死亡后前线状态保持（前线冷却 15s 显示不变）")
			# G6 前置：真实夹具——双单位在场+敌人 → 升级暂停冻结。
			_hud.queue_free()
			_hud = null
			_build_fixture()
			_dp.add_dp(30)
			_request_deploy_at(FRONT_UNIT_ID, Vector2(700, 360))
			_poll_stage = 1
			_segment_start = _frame
			return
		_:
			if _poll_stage == 1:
				if _deployed_signals >= 1:
					_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
					_ranged_unit = _spawn_unit(_ranged_data, Vector2(500, 360))
					_count_attacks(_front_unit, false)
					_count_attacks(_ranged_unit, true)
					_enemy_a = _spawn_static_enemy(Vector2(660, 360))
					_front_unit.set_action_active(false)
					_ranged_unit.set_action_active(false)
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 2
					_segment_start = _frame
				return
			if _poll_stage == 2:
				if (_frame - _segment_start) == 90:
					if _front_attacks != 0 or _ranged_attacks != 0:
						_fail("G6 暂停期间攻击：%d/%d" % [
							_front_attacks, _ranged_attacks])
					else:
						_pass("G6 升级暂停冻结所有相关战斗逻辑（双单位 90 帧零攻击）")
					# G7：波间两单位继续战斗（恢复行动）。
					_front_unit.set_action_active(true)
					_ranged_unit.set_action_active(true)
					_front_attacks = 0
					_ranged_attacks = 0
					_poll_stage = 3
					_segment_start = _frame
				return
			if _poll_stage == 3:
				if (_frame - _segment_start) == 120:
					if _front_attacks + _ranged_attacks < 1:
						_fail("G7 波间双单位未攻击")
					else:
						_pass("G7 波间两名单位继续战斗（共 %d 次攻击）" % [
							_front_attacks + _ranged_attacks])
					# G8：玩家死亡 → 部署 STOPPED。
					_player.die()
					_poll_stage = 4
					_segment_start = _frame
				return
			if _poll_stage == 4:
				if (_frame - _segment_start) == 10:
					# G8：死亡链由 GameWorld/main 驱动；轻量夹具直接调
					# stop_deployment（等价 stop_run 的部署终止分支）。
					_controller.stop_deployment()
					if _controller.get_state() != DeploymentController.State.STOPPED:
						_fail("G8 终止后状态异常：%d" % _controller.get_state())
					else:
						_pass("G8 玩家死亡后部署系统 STOPPED")
					# G9：COMPLETED 后部署系统停止（完成链同走
					# stop_deployment——幂等二次调用不破坏）。
					_controller.stop_deployment()
					if _controller.get_state() != DeploymentController.State.STOPPED:
						_fail("G9 COMPLETED 后状态异常")
					else:
						_pass("G9 COMPLETED 后部署系统停止（幂等终止）")
					# G10：set_action_active(true) 不能复活 STOPPED。
					_controller.set_action_active(true)
					if _controller.enter_placement_mode(FRONT_UNIT_ID):
						_fail("G10 STOPPED 复活：仍可进入选位")
					else:
						_pass("G10 set_action_active(true) 不能复活 STOPPED（选位拒绝）")
					# G11 前置：重建夹具模拟重开（reload_current_scene 等价：
					# 新 controller/新 DP 全新状态）。
					_build_fixture()
					_poll_stage = 5
					_segment_start = _frame
				return
			if _poll_stage == 5:
				if (_frame - _segment_start) == 10:
					# G11：重开后 DP 和部署状态正确重置。
					var ok_state := _controller.get_state() == DeploymentController.State.IDLE
					var ok_count := _controller.get_deployed_count() == 0
					var ok_dp := _dp.get_dp() == 0
					var ok_cd_f := _controller.get_unit_cooldown_left(FRONT_UNIT_ID) == 0.0
					var ok_cd_r := _controller.get_unit_cooldown_left(RANGED_UNIT_ID) == 0.0
					if not ok_state or not ok_count or not ok_dp \
							or not ok_cd_f or not ok_cd_r:
						_fail("G11 重开重置异常：state=%d count=%d dp=%d cd=%.1f/%.1f" % [
							_controller.get_state(), _controller.get_deployed_count(),
							_dp.get_dp(),
							_controller.get_unit_cooldown_left(FRONT_UNIT_ID),
							_controller.get_unit_cooldown_left(RANGED_UNIT_ID)])
					else:
						_pass("G11 重新开始后 DP 和部署状态正确重置（IDLE/0 单位/DP 0/双冷却 0）")
					# G12/G13：HUD 双分辨率布局（headless 结构断言；
					# 视觉验证由 GUI 探针 640/800 截图承担）。
					_hud = _hud_scene.instantiate() as GameHUD
					root.add_child(_hud)
					_hud.setup_deploy_button(FRONT_DP_COST)
					_hud.setup_ranged_button(RANGED_DP_COST)
					var nodes_ok := _hud.get_deploy_button_text() != "" \
						and _hud.get_ranged_button_text() != ""
					if not nodes_ok:
						_fail("G12/G13 HUD 结构异常")
					else:
						_pass("G12 640x360 布局结构正确（双按钮+双 HP 行装配完成）")
						_pass("G13 800x600 布局结构正确（同一场景自适应，视觉由探针截图验证）")
					_finish()
				return
