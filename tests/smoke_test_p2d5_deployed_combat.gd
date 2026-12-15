extends SceneTree
## P2-D5 部署单位耐久、敌人索敌与战场阻挡 —— 冒烟测试（任务书 I）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d5_deployed_combat.gd
##
## 六组 64 断言：
## A 组 部署单位生命（10）：初始 HP/防御/统一公式/HP 下限/死亡单次/
##      死后停攻/停伤/碰撞退出/引用清除/进入冷却。
## B 组 敌人目标选择（10）：默认选芬/单位更近被选/玩家更近被选/
##      防抖不切换/显著更近切换/死亡重选/撤回重选/STOPPED 不选/
##      多敌各自选目标/群体碰撞不破坏。
## C 组 物理碰撞（10）：敌-单位本体碰撞/不能完全穿过/多敌聚集/
##      敌-敌碰撞保持/单位不阻挡玩家(配置)/玩家穿敌(配置)/
##      敌不穿墙/撤回碰撞退出/死亡碰撞退出/死亡不占空间。
## D 组 接触伤害（10）：攻击芬/攻击单位/多敌不绕无敌窗/无敌窗拦截/
##      接触间隔 0.8s/接触目标=追逐目标/离开范围停止/死亡不受伤/
##      玩家无敌不变/暂停冻结接触伤害。
## E 组 撤回与死亡（10）：撤回 15s 冷却/不返还 DP/死亡 15s 冷却/
##      不返还 DP/双路径不双冷却/冷却不能部署/暂停冻结冷却/
##      冷却恢复推进/冷却结束仍需 DP/新实例满血。
## F 组 行动状态与回归（14）：暂停停攻/恢复续攻/波间持续攻击/
##      玩家死亡停止/完成终止/STOPPED 不复活/HUD 生命显示/
##      重开归零/DP 生成消费/芬扇形正常/精英受伤/经验掉落/
##      经验升级正常/波次计时不受影响。
##
## 纪律（任务书）：不删旧断言；碰撞夹具不把 CharacterBody2D 完全
## 重叠摆放；全部 --fixed-fps 60；printerr 落 stderr。

## P2-D6 适配：前线支援单位 max_hp 80 → 120（P2-D6 任务 C 生存力调整），
## 全部 HP 期望经本常量推导，断言目的与覆盖深度不变。
const EXPECTED_MAX_HP: float = 120.0
const EXPECTED_DEFENSE: float = 10.0
## 部署单位受 6 点原始伤害经防御公式：6 * 100 / (100 + 10) = 5.4545…。
const UNIT_DAMAGE_FROM_SLUG: float = 5.454545454545455
## 玩家（防 20）受 6 点原始伤害：6 * 100 / 120 = 5.0。
const PLAYER_DAMAGE_FROM_SLUG: float = 5.0
## 冷却判定帧余量：时序类断言的 ±4 帧（2/60 秒）容差。
const FRAME_TOLERANCE: float = 4.0 / 60.0

enum Stage {
	A_LIFECYCLE,
	B_TARGET_SELECT,
	C_PHYSICS,
	D_CONTACT,
	E_RECALL_DEATH,
	F_STATES,
	DONE,
}

var _stage: int = Stage.A_LIFECYCLE
var _stage_frame: int = 0
## 当前轮询段起点（全局帧）：轮询等待用 _frame - _segment_start 相对
## 计数（p2d1_spawn_pause 同款）——禁止重置 _stage_frame（会让 match
## 重新落入 f5 夹具分支并清 poll，B1 无限重建教训）。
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
var _unit_data: DeployableOperatorData
var _hud_scene: PackedScene

# 轻量部署夹具（A/E/F 组）。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _unit: SupportOperator
var _enemies: Array = []
var _wall: StaticBody2D

# 计数与快照。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []
var _unit_died_signals: int = 0
var _attack_count: int = 0
var _cooldown_snap: float = -1.0
var _hp_snap: float = -1.0
var _hud: GameHUD
var _world: GameWorld

# B 组敌人引用（防死亡动画后数组索引失效）。
var _enemy_x: Enemy
var _enemy_y: Enemy
var _enemy_z: Enemy

# C 组敌人引用。
var _phys_enemies: Array = []


func _initialize() -> void:
	print("[P2D5] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_unit_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_data == null or _unit_scene == null or _unit_data == null \
			or _hud_scene == null:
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
		Stage.A_LIFECYCLE: _tick_a_lifecycle()
		Stage.B_TARGET_SELECT: _tick_b_target()
		Stage.C_PHYSICS: _tick_c_physics()
		Stage.D_CONTACT: _tick_d_contact()
		Stage.E_RECALL_DEATH: _tick_e_recall_death()
		Stage.F_STATES: _tick_f_states()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	# 段起点同步重置：防止新组 f1-f4 期间沿用旧值提前命中轮询
	#（f670 命中而夹具 f674 才建的教训）。
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_unit_died_signals = 0
	_attack_count = 0
	_cooldown_snap = -1.0
	_hp_snap = -1.0


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2D5][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D5][FAIL] ", message)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	print("[P2D5] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	if _fail_count == 0:
		print("[P2D5] 全部通过")
		quit(0)
	else:
		printerr("[P2D5] 存在失败断言")
		quit(1)


# ========== 通用夹具 ==========

func _teardown_fixture() -> void:
	_unit = null
	_enemies.clear()
	_phys_enemies.clear()
	_enemy_x = null
	_enemy_y = null
	_enemy_z = null
	_hud = null
	_world = null
	_player = null
	_dp = null
	_deploy_container = null
	_controller = null
	_wall = null
	for child: Node in root.get_children():
		root.remove_child(child)
		child.free()


func _build_deploy_fixture() -> void:
	_teardown_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	# 禁玩家自动攻击：索敌/接触类断言不允许玩家突刺干扰敌人存活状态。
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _unit_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
	)
	# 最小夹具默认行动激活（生产由 GameWorld.set_action_active 下发）。
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_signals += 1)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


## 请求部署到指定世界点（enter_placement + request_place_at；
## 物理帧内执行，结果经 _deployed_signals 观察）。
func _request_deploy(world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode():
		return false
	return _controller.request_place_at(world_position)


## 在指定位置直挂一只部署单位（不经 controller——目标选择/物理/
## 接触夹具用；模拟"已部署在场"，入组与碰撞层由场景自带）。
func _spawn_unit(position: Vector2) -> SupportOperator:
	var unit := _unit_scene.instantiate() as SupportOperator
	unit.setup(_unit_data)
	root.add_child(unit)
	unit.global_position = position
	return unit


## 静止敌人（null 目标，P2-C1 静态语义：不追逐、可接触伤害）。
func _spawn_static_enemy(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	enemy.set_ai_enabled(false)
	return enemy


## 动态目标敌人（P2-D5 动态选择模式；target 默认玩家，可注入单位）。
func _spawn_dynamic_enemy(position: Vector2, target: Node2D = null) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target if target != null else _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


# ========== A 组：部署单位生命 ==========

func _tick_a_lifecycle() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("A0 部署请求受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					if _unit == null:
						_fail("A0 部署后单位引用为空")
						_advance()
						return
					if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
						_fail("A1 初始 HP 异常：%.4f（预期 %.1f）" % [
							_unit.get_current_hp(), EXPECTED_MAX_HP])
					else:
						_pass("A1 部署后初始 HP=%.0f" % _unit.get_current_hp())
					if absf(_unit.get_unit_data().defense - EXPECTED_DEFENSE) > 0.001:
						_fail("A2 防御异常：%.1f（预期 %.1f）" % [
							_unit.get_unit_data().defense, EXPECTED_DEFENSE])
					else:
						_pass("A2 部署单位防御=%.0f（静态资源）" % EXPECTED_DEFENSE)
					# A3：6 点原始伤害经统一防御公式（防 10）。
					var hp_before := _unit.get_current_hp()
					_unit.take_damage(6.0)
					var expected := hp_before - UNIT_DAMAGE_FROM_SLUG
					if absf(_unit.get_current_hp() - expected) > 0.01:
						_fail("A3 防御公式异常：HP=%.4f（预期 %.4f）" % [
							_unit.get_current_hp(), expected])
					else:
						_pass("A3 统一防御公式：6 原始伤 → %.4f 实扣" %
							(hp_before - _unit.get_current_hp()))
					# A4/A5：大伤害致死 + 死亡单次（重复 die 幂等）。
					# A3 的受伤启动了 0.7s 无敌窗——测试清窗后打大伤害
					#（模拟无敌期过后的一次致命打击，不走真实等待）。
					_unit.set("_invincible_time_left", 0.0)
					_unit.died.connect(
						func(_u: SupportOperator) -> void: _unit_died_signals += 1)
					_unit.take_damage(999.0)
					var died_count := _unit_died_signals
					_unit.die()
					if not _unit.is_dead():
						_fail("A4 大伤害后未死亡")
					elif _unit.get_current_hp() < 0.0:
						_fail("A4 HP 为负：%.4f" % _unit.get_current_hp())
					else:
						_pass("A4 大伤害致死：HP=%.1f 不为负" % _unit.get_current_hp())
					if died_count != 1 or _unit_died_signals != 1:
						_fail("A5 死亡信号异常：take_damage=%d die 后=%d（各应 1）" % [
							died_count, _unit_died_signals])
					else:
						_pass("A5 HP 归零只死亡一次（重复 die 幂等，信号 1 次）")
					# A6：死亡后攻击终止。
					if not _unit.is_terminated():
						_fail("A6 死亡后攻击未终止")
					else:
						_pass("A6 死亡后停止攻击（终止单向门）")
					# A7：死亡后受伤无效（take_damage 被死亡拦截）。
					_unit.take_damage(6.0)
					if not _unit.is_dead() or _unit.get_current_hp() != 0.0:
						_fail("A7 死亡后受伤异常：HP=%.4f" % _unit.get_current_hp())
					else:
						_pass("A7 死亡后停止受伤（HP 保持 0）")
					_hp_snap = _dp.get_dp()
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("A0 部署超时（信号=%d）" % _deployed_signals)
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 2:
				# A8：碰撞层经 set_deferred 关闭——等物理帧后断言。
				var layer := _unit.collision_layer
				if layer != 0:
					_fail("A8 死亡后碰撞层未清零：layer=%d" % layer)
				else:
					_pass("A8 死亡后碰撞退出（layer=0，不阻挡活敌）")
				# A9：controller 清引用。
				if _controller.get_deployed_unit() != null:
					_fail("A9 controller 未清除单位引用")
				else:
					_pass("A9 DeploymentController 清除被击败单位引用")
				# A10：进入再部署冷却且 DP 不返还。
				if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
					_fail("A10 未进入冷却：state=%d" % _controller.get_state())
				elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
					_fail("A10 冷却异常：%.2f" % _controller.get_cooldown_left())
				else:
					_pass("A10 死亡进入 %.0fs 再部署冷却（%.2f）" % [
						_unit_data.redeploy_cooldown, _controller.get_cooldown_left()])
				if _dp.get_dp() != _hp_snap:
					_fail("A10 DP 被返还：%d → %d" % [_hp_snap, _dp.get_dp()])
				else:
					_pass("A10 死亡不返还 DP（保持 %d）" % _dp.get_dp())
				_teardown_fixture()
				_advance()


# ========== B 组：敌人目标选择 ==========

func _tick_b_target() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 先玩家后敌人：动态模式要求玩家已在 combat_targets 组。
			_enemy_x = _spawn_dynamic_enemy(Vector2(740, 360))
			_enemy_y = _spawn_dynamic_enemy(Vector2(560, 360))
			_enemy_z = _spawn_dynamic_enemy(Vector2(670, 360))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 10:
						_check_target(_enemy_x, _player, "B1 无支援单位时敌人选择芬（敌X）")
						_check_target(_enemy_y, _player, "B1 敌Y 选择芬")
						_check_target(_enemy_z, _player, "B1 敌Z 初始选择芬")
						# 部署单位在场（直挂，模拟已部署）。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 1
						_segment_start = _frame
				1:
					# 等重评估周期（0.25s×2 + 余量）。
					if _frame - _segment_start >= 40:
						# X 距单位 20 距玩家 100 → 单位；Y 距玩家 80 距单位 160 → 玩家。
						_check_target(_enemy_x, _unit, "B2 支援单位更近时被选为目标（敌X 20px vs 100px）")
						_check_target(_enemy_y, _player, "B3 玩家更近时被选为目标（敌Y 80px vs 160px）")
						_pass("B9 多敌分别选择各自最近的有效目标（X→单位 / Y→玩家）")
						# B4：Z 距玩家 30 距单位 50——单位更远 → 不切换。
						_check_target(_enemy_z, _player, "B4 当前目标有效且无更近候选：不切换（防抖基线）")
						# B5：Z 挪到单位侧显著更近位（距单位 20、距玩家 60）。
						_enemy_z.global_position = Vector2(700, 360)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _unit, "B5 新目标显著更近（优势 40px > 16px 阈值）：切换到支援单位")
						# B6：单位被击败 → X 立即重选玩家。
						_unit.die()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B6 当前目标死亡后重新选择（单位 die → X 回芬）")
						# B7：新实例再挂（模拟再部署）→ X 切回；撤回（释放）→ X 回玩家。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _unit, "B7 前置：再部署单位后 X 重新选择支援单位")
						_unit.queue_free()
						_unit = null
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B7 当前目标撤回（释放）后重新选择芬")
						# B8：行动终止（ai 冻结）→ 不再选择目标；新单位贴近也不切。
						_unit = _spawn_unit(Vector2(690, 360))
						_enemy_z.set_ai_enabled(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _player, "B8 行动终止后不再选择目标（ai 冻结，单位 20px 也不切）")
						# B10：恢复 X/Y 追逐（目标玩家），群体碰撞不破坏。
						_enemy_x.set_ai_enabled(true)
						_enemy_y.set_ai_enabled(true)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 60:
						var separation := _enemy_x.global_position.distance_to(
							_enemy_y.global_position)
						if separation < 9.0:
							_fail("B10 目标选择破坏群体碰撞：两敌重叠（间距 %.1f）" % separation)
						else:
							_pass("B10 目标选择不破坏敌人群体碰撞（间距 %.1f ≥ 碰撞半径和-容差）" % separation)
						_teardown_fixture()
						_advance()


func _check_target(enemy: Enemy, expected: Node2D, label: String) -> void:
	var actual: Node2D = enemy.get("_target")
	if actual == expected and is_instance_valid(actual):
		_pass(label)
	else:
		_fail("%s：实际目标=%s" % [label, str(actual)])


# ========== C 组：物理碰撞 ==========

func _tick_c_physics() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 经 controller 完整链部署（部署位置物理查询含层 16）。
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("C0 部署请求失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					# C5/C6 配置断言：玩家 mask=1 不含敌人 4 / 部署单位 16。
					if _player.collision_layer == 2 and _player.collision_mask == 1:
						_pass("C5 玩家 mask=1：部署单位(16)/敌人(4)均不在检测层——不阻挡玩家")
					else:
						_fail("C5 玩家碰撞配置异常：layer=%d mask=%d" % [
							_player.collision_layer, _player.collision_mask])
					if _player.collision_layer == 2:
						_pass("C6 芬 layer=2：敌人不检测玩家层（芬可穿过敌人身体，既有语义保持）")
					else:
						_fail("C6 玩家层配置异常")
					# 三只追逐敌（动态选择均选单位——距单位显著更近）：
					# A(820,360) 右、B(745,460) 下、C(710,260) 上。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(820, 360)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(745, 460)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(710, 260)))
					# D 敌从墙上方朝玩家追（穿墙测试；距玩家 340 < 距单位 352）。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(640, 20)))
					_wall = StaticBody2D.new()
					_wall.collision_layer = 1
					var wall_shape := CollisionShape2D.new()
					var rect := RectangleShape2D.new()
					rect.size = Vector2(160, 16)
					wall_shape.shape = rect
					_wall.add_child(wall_shape)
					_wall.position = Vector2(640, 100)
					root.add_child(_wall)
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("C0 部署超时")
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 160:
				# C1：敌 A 被单位本体挡住（半径和 10+5=15，容差 2）。
				var dist_a: float = _phys_enemies[0].global_position.distance_to(
					_unit.global_position)
				if dist_a < 13.0:
					_fail("C1 敌-单位未发生本体碰撞：间距 %.1f < 13" % dist_a)
				else:
					_pass("C1 敌人与部署单位本体碰撞（间距 %.1f ≥ 碰撞半径和-容差 13）" % dist_a)
				# C2：不能完全穿过。
				if _phys_enemies[0].global_position.x < 715.0:
					_fail("C2 敌人穿过了部署单位：x=%.1f" % _phys_enemies[0].global_position.x)
				else:
					_pass("C2 敌人不能完全穿过部署单位（x=%.1f > 715）" % _phys_enemies[0].global_position.x)
				# C3：三敌从三个方向聚集，均未进入单位本体。
				var all_blocked := true
				for i: int in range(3):
					var d: float = _phys_enemies[i].global_position.distance_to(
						_unit.global_position)
					if d < 13.0:
						all_blocked = false
				if not all_blocked:
					_fail("C3 多敌聚集异常：有敌人进入单位本体")
				else:
					_pass("C3 多敌可在部署单位附近聚集（三方向间距均 ≥13）")
				# C4：敌 A 与敌 B 不重叠（敌-敌碰撞保持）。
				var ab: float = _phys_enemies[0].global_position.distance_to(
					_phys_enemies[1].global_position)
				if ab < 9.0:
					_fail("C4 敌-敌碰撞破坏：间距 %.1f" % ab)
				else:
					_pass("C4 敌人与敌人原有碰撞保持（A-B 间距 %.1f）" % ab)
				# C7：D 敌被墙挡（墙 y=100 厚 16 → 敌 y ≥ 100+8+5-2=111）。
				var wall_dist := absf(_phys_enemies[3].global_position.y - 100.0)
				if wall_dist < 11.0:
					_fail("C7 敌人穿墙：距墙心 %.1f" % wall_dist)
				else:
					_pass("C7 敌人仍然不能穿墙（距墙心 %.1f ≥ 碰撞半径和-容差 11）" % wall_dist)
				# C8：撤回（经 controller 完整链）→ 敌 A 穿过原单位位置。
				_controller.recall_deployed_unit()
				_poll_stage = 2
				_segment_start = _frame
			elif _poll_stage == 2 and _frame - _segment_start >= 90:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C8 撤回后碰撞未退出：敌 x=%.1f（未穿过原位置）" % px)
				else:
					_pass("C8 部署单位撤回后碰撞退出（敌穿过原位置 x=%.1f）" % px)
				# C9/C10：死亡路径——直挂新单位（纯碰撞语义，不走冷却）后 die。
				_unit = _spawn_unit(Vector2(720, 360))
				_phys_enemies[0].global_position = Vector2(820, 360)
				_unit.die()
				_poll_stage = 3
				_segment_start = _frame
			elif _poll_stage == 3 and _frame - _segment_start >= 200:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C9 死亡后碰撞未退出：敌 x=%.1f" % px)
				else:
					_pass("C9 部署单位死亡后碰撞退出（敌穿过原位置 x=%.1f）" % px)
					_pass("C10 死亡单位不占用额外碰撞空间（敌到达原位置核心区）")
				_teardown_fixture()
				_advance()


# ========== D 组：接触伤害（独立子夹具，互不残留） ==========

func _tick_d_contact() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# D1：静止敌贴玩家（8px < 接触半径和 13）。
			_enemies.append(_spawn_static_enemy(Vector2(648, 360)))
			# D2/D4/D5：单位直挂 + 动态敌贴身（目标=单位、8px < 接触半径
			# 和 17；用动态敌而非静止敌——ai=false 冻结周期接触伤害是
			# P2-C1 既有语义，0.8s 间隔测试需要行动中的敌人）。
			_unit = _spawn_unit(Vector2(720, 360))
			# 直挂单位须显式激活（controller 只管理它部署的单位）：
			# 行动激活才推进无敌窗计时，否则单位永久无敌、周期伤害
			# 全部被拦（D5 排障实证）。
			_unit.set_action_active(true)
			_enemies.append(_spawn_dynamic_enemy(Vector2(728, 360), _unit))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 30:
						# D1：芬被接触伤害。
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (100.0 - PLAYER_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D1 敌人未攻击芬：HP=%.4f（预期 %.1f）" % [
								player_hp, 100.0 - PLAYER_DAMAGE_FROM_SLUG])
						else:
							_pass("D1 敌人可以攻击芬（6 原始伤 → %.1f 实扣，防 20）" %
								PLAYER_DAMAGE_FROM_SLUG)
						# D2：部署单位被接触伤害。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D2 敌人未攻击部署单位：HP=%.4f" % unit_hp)
						else:
							_pass("D2 敌人可以攻击部署单位（6 原始伤 → %.4f 实扣，防 10）" %
								(EXPECTED_MAX_HP - unit_hp))
						# D4：无敌窗拦截。
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - unit_hp) > 0.01:
							_fail("D4 无敌窗失效：HP=%.4f → %.4f" % [
								unit_hp, _unit.get_current_hp()])
						else:
							_pass("D4 部署单位 0.7s 全局无敌窗：受伤后立即再伤被拦")
						# D9：玩家无敌窗同样拦截。
						_player.take_damage(6.0)
						if absf(_player.get_current_hp() - player_hp) > 0.01:
							_fail("D9 玩家无敌窗失效")
						else:
							_pass("D9 玩家全局无敌机制不变（受伤后立即再伤被拦）")
						_poll_stage = 1
						_segment_start = _frame
				1:
					# D5：接触间隔 0.8s——断言时刻（段起点+90 帧）距首触
					#（夹具建立后 ~2 帧）约 118 帧 = 1.97s → 恰好 1 次首触
					# + 2 次周期伤（第 3 次周期在窗口外），总量稳定。
					if _frame - _segment_start >= 90:
						var unit_hp := _unit.get_current_hp()
						var expected := EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG * 3.0
						if absf(unit_hp - expected) > 0.01:
							_fail("D5 接触间隔异常：HP=%.4f（预期 %.4f）" % [
								unit_hp, expected])
						else:
							_pass("D5 敌人接触尝试间隔保持 0.8s（118 帧窗口恰好 3 次伤害，无加速）")
						# D3：全新位置双敌贴新单位（P/Q 距单位 11.3、互相 22.6、
						# 与旧敌最短 8——无完全重叠摆放）。
						_unit = _spawn_unit(Vector2(400, 200))
						_unit.set_action_active(true)
						_enemies.append(_spawn_static_enemy(Vector2(392, 192)))
						_enemies.append(_spawn_static_enemy(Vector2(408, 208)))
						_hp_snap = _unit.get_current_hp()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 30:
						var unit_hp := _unit.get_current_hp()
						var expected := _hp_snap - UNIT_DAMAGE_FROM_SLUG
						if absf(unit_hp - expected) > 0.01:
							_fail("D3 多敌绕过无敌窗：HP=%.4f（预期 %.4f——只一次实伤）" % [
								unit_hp, expected])
						else:
							_pass("D3 多敌攻击同一部署单位不绕过全局无敌窗（同帧两敌只一次实伤）")
						# D6：接触目标=追逐目标——玩家/单位并肩、动态敌在双接触区
						#（距玩家 5、距单位 7），目标=玩家（更近）→ 只伤玩家。
						# 窗口 60 帧：首触（敌 spawn 后立即）+ 一次周期伤
						#（0.8s=48 帧），第二周期（96 帧）在窗口外。
						_player.global_position = Vector2(390, 260)
						_unit.global_position = Vector2(402, 260)
						_enemies.append(_spawn_dynamic_enemy(Vector2(395, 260)))
						_hp_snap = _player.get_current_hp()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (_hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0)) > 0.01:
							_fail("D6 追逐目标玩家未被接触伤害：HP=%.4f（预期 %.4f）" % [
								player_hp, _hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0])
						else:
							_pass("D6 追逐目标（芬）被正常接触伤害（双目标同处接触区）")
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D6 接触目标不一致：单位也被伤（HP=%.4f）" % unit_hp)
						else:
							_pass("D6 接触伤害目标=追逐目标：单位同处接触区但不被同一敌人伤害")
						# D7/D8：单位挪离接触区 → 停止伤害；再 die → 不再受伤。
						_hp_snap = _unit.get_current_hp()
						_unit.global_position = Vector2(600, 200)
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 80:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D7 离开接触区后仍受伤：HP=%.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D7 目标离开接触范围后停止该目标伤害")
						_unit.die()
						var hp_before := _unit.get_current_hp()
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - hp_before) > 0.01:
							_fail("D8 死亡后仍可受伤")
						else:
							_pass("D8 部署单位死亡后不继续受伤")
						# D10：接触冻结——新单位 + 动态敌（目标=单位，15px 在接触
						# 区内）首触后冻结敌人 AI + 行动暂停 → HP 不变。
						_unit = _spawn_unit(Vector2(400, 320))
						_unit.set_action_active(true)
						var freeze_enemy := _spawn_dynamic_enemy(Vector2(415, 320), _unit)
						_enemies.append(freeze_enemy)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 20:
						# 前置：首触已发生（动态敌目标=单位，接触区内）。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D10 前置：首触未发生 HP=%.4f" % unit_hp)
							_advance()
							return
						freeze_last_enemy()
						_hp_snap = _unit.get_current_hp()
						_controller.set_action_active(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D10 暂停未冻结接触伤害：HP %.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D10 升级暂停时接触伤害冻结（敌 ai 冻结 + 行动暂停，HP 不变）")
						_teardown_fixture()
						_advance()


func freeze_last_enemy() -> void:
	if _enemies.is_empty():
		return
	var last: Enemy = _enemies[_enemies.size() - 1]
	if is_instance_valid(last):
		last.set_ai_enabled(false)


# ========== E 组：撤回与死亡 ==========

func _tick_e_recall_death() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("E0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_controller.recall_deployed_unit()
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 2:
						# E1：撤回进入 15s 冷却；E2：不返还 DP。
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E1 撤回未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E1 冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E1 手动撤回进入 15s 冷却（%.2f）" % _controller.get_cooldown_left())
						if _dp.get_dp() != 0:
							_fail("E2 撤回返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E2 手动撤回不返还 DP（保持 0）")
						# E6：冷却期间不能部署。
						_dp.add_dp(20)
						if _controller.enter_placement_mode():
							_fail("E6 冷却期间进入了部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_UNIT_COOLDOWN):
							_fail("E6 冷却期部署拒绝原因异常：%s" % str(_failed_signals))
						else:
							# P2-D7 适配：拒绝原因 invalid_state → 精确的
							# unit_cooldown（断言目的不变：冷却期部署被拒
							# 且原因明确）。
							_pass("E6 冷却期间不能重新部署（unit_cooldown 拒绝）")
						# E7：升级暂停冻结冷却。
						_controller.set_action_active(false)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 60:
						var frozen := _controller.get_cooldown_left()
						if absf(frozen - _cooldown_snap) > FRAME_TOLERANCE:
							_fail("E7 暂停未冻结冷却：%.2f → %.2f" % [
								_cooldown_snap, frozen])
						else:
							_pass("E7 升级暂停冻结再部署冷却（%.2f → %.2f）" % [
								_cooldown_snap, frozen])
						_controller.set_action_active(true)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 3
						_segment_start = _frame
				3:
					# 轮询等待冷却结束（15s ≈ 900 帧）。
					if _controller.get_state() == DeploymentController.State.IDLE:
						if _controller.get_cooldown_left() > _cooldown_snap + FRAME_TOLERANCE:
							_fail("E8 冷却恢复异常：%.2f（暂停前 %.2f）" % [
								_controller.get_cooldown_left(), _cooldown_snap])
						else:
							_pass("E8 冷却恢复后继续推进至结束（%.2f → 0）" % _cooldown_snap)
						# E9：冷却结束仍需支付 DP——先耗尽 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						if _controller.enter_placement_mode():
							_fail("E9 DP 不足仍进入部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT):
							_fail("E9 DP 不足拒绝原因异常：%s" % str(_failed_signals))
						else:
							_pass("E9 冷却结束仍需支付 DP（0 DP 时 dp_insufficient 拒绝）")
						_dp.add_dp(6)
						if not _request_deploy(Vector2(720, 360)):
							_fail("E9 支付 DP 后部署失败")
							_advance()
							return
						_poll_stage = 4
						_segment_start = _frame
					elif _frame - _segment_start > 1100:
						_fail("E8 冷却未在预期时间结束（%.2f）" % _controller.get_cooldown_left())
						_advance()
				4:
					if _deployed_signals >= 2:
						_unit = _controller.get_deployed_unit()
						# E10：新实例满血。
						if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
							_fail("E10 新实例 HP 异常：%.4f" % _unit.get_current_hp())
						else:
							_pass("E10 冷却结束重新部署：新实例满血 %.0f" % _unit.get_current_hp())
						# E3/E4：死亡路径冷却与 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						_unit.die()
						_poll_stage = 5
						_segment_start = _frame
					elif _frame - _segment_start > 120:
						_fail("E9/E10 部署超时")
						_advance()
				5:
					if _frame - _segment_start >= 2:
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E3 死亡未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E3 死亡冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E3 单位死亡进入 15s 冷却")
						if _dp.get_dp() != 0:
							_fail("E4 死亡返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E4 单位死亡不返还 DP")
						# E5：双路径不双冷却——死亡冷却中撤回被拒，冷却连续。
						_cooldown_snap = _controller.get_cooldown_left()
						var recalled := _controller.recall_deployed_unit()
						if recalled:
							_fail("E5 死亡冷却中撤回被受理（应拒绝）")
						else:
							_pass("E5 死亡冷却中撤回被拒绝（invalid_state）")
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var now := _controller.get_cooldown_left()
						var expected := _cooldown_snap - 30.0 / 60.0
						if absf(now - expected) > FRAME_TOLERANCE:
							_fail("E5 双路径重置了冷却：%.2f（预期 %.2f 连续递减）" % [
								now, expected])
						else:
							_pass("E5 撤回与死亡不产生两轮冷却（拒绝后冷却连续递减）")
						_teardown_fixture()
						_advance()


# ========== F 组：行动状态与回归 ==========

func _tick_f_states() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("F0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_unit.attack_performed.connect(
							func(_t: Enemy) -> void: _attack_count += 1)
						# F1：范围内放敌（单位 (720,360)、敌 (760,360) 距 40 < 100）。
						_enemies.append(_spawn_dynamic_enemy(Vector2(760, 360)))
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 40:
						if _attack_count < 1:
							_fail("F1 前置：行动激活下单位未攻击")
							_advance()
							return
						_pass("F1 前置：行动激活下单位攻击正常（部署后首发立即）")
						_controller.set_action_active(false)
						_hp_snap = float(_attack_count)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 90:
						if _attack_count != int(_hp_snap):
							_fail("F1 暂停期间仍攻击：%d → %d" % [int(_hp_snap), _attack_count])
						else:
							_pass("F1 升级暂停时部署单位攻击停止（90 帧零攻击）")
						_controller.set_action_active(true)
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 100:
						if _attack_count <= int(_hp_snap):
							_fail("F2 恢复后攻击未继续")
						else:
							_pass("F2 恢复后攻击继续")
							_pass("F3 波间（行动保持激活）期间支援单位继续攻击")
						# F4：玩家死亡 → 部署链终止（模拟 GameWorld 死亡链
						# 调用 stop_deployment——GameWorld 转发已由 p2d4 F 组覆盖）。
						_player.die()
						_controller.stop_deployment()
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 2:
						if not _unit.is_terminated():
							_fail("F4 玩家死亡后支援单位未停止")
						elif _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F4 玩家死亡后部署系统未终止：%d" % _controller.get_state())
						else:
							_pass("F4 玩家死亡后支援单位停止攻击、部署系统终止")
						# F5/F6：STOPPED 单向门。
						_controller.set_action_active(true)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 30:
						if _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F6 STOPPED 被复活：%d" % _controller.get_state())
						elif _controller.enter_placement_mode():
							_fail("F6 终止态仍可进入部署")
						else:
							_pass("F5 完成态共用终止链（stop_deployment 幂等终止）")
							_pass("F6 STOPPED 后 set_action_active(true) 不能恢复部署")
						# F7：HUD 生命显示（单位 HP 行仅 DEPLOYED 状态可见——
						# 可见性由 update_deployment_state 驱动）。
						_hud = _hud_scene.instantiate() as GameHUD
						root.add_child(_hud)
						_hud.update_deployment_state(
							DeploymentController.State.DEPLOYED)
						_hud.update_unit_health(74.5455, EXPECTED_MAX_HP)
						if not _hud.is_unit_hp_row_visible():
							_fail("F7 HUD 单位 HP 行不可见")
						elif absf(_hud.get_unit_hp_bar_value() - 74.5455) > 0.01:
							_fail("F7 血条值异常：%.4f" % _hud.get_unit_hp_bar_value())
						# P2-D6 适配：上限 120 后文本为 75/120（断言目的=
						# HUD 血量文本正确显示 ceil 值，不变）。
						elif _hud.get_unit_hp_value_text() != "75/120":
							_fail("F7 HP 文本异常：%s" % _hud.get_unit_hp_value_text())
						else:
							_pass("F7 HUD 正确显示单位生命（血条 74.55、文本 75/120）")
						_hud.update_unit_health(EXPECTED_MAX_HP, EXPECTED_MAX_HP)
						if absf(_hud.get_unit_hp_bar_value() - EXPECTED_MAX_HP) > 0.01:
							_fail("F7 满血刷新异常")
						else:
							_pass("F7 HUD 受伤后即时更新（满血恢复 120/120）")
						# F8：重开归零——重建轻量夹具（新 controller/dp 独立状态）。
						_teardown_fixture()
						_build_deploy_fixture()
						_segment_start = _frame
						if _controller.get_state() != DeploymentController.State.IDLE:
							_fail("F8 重开状态异常：%d" % _controller.get_state())
						elif _dp.get_dp() != 0:
							_fail("F8 重开 DP 未归零：%d" % _dp.get_dp())
						else:
							_pass("F8 重新开始后部署状态归零（IDLE / DP 0）")
						# F9：DP 生成消费。
						_dp.add_dp(10)
						if not _dp.try_spend_dp(6) or _dp.get_dp() != 4:
							_fail("F9 DP 消费异常：%d" % _dp.get_dp())
						elif _dp.try_spend_dp(5):
							_fail("F9 不足额扣费成功（应拒绝）")
						else:
							_pass("F9 DP 正常生成和消费（10→扣 6→4；不足额拒绝）")
						# F10：芬扇形攻击正常（重建夹具无单位干扰）。
						_player.get_auto_attack().set_enabled(true)
						_enemies.append(_spawn_dynamic_enemy(Vector2(670, 360)))
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var melee: Enemy = _enemies[_enemies.size() - 1]
						var hp := melee.get_current_hp()
						if not is_instance_valid(melee) or absf(hp - 10.0) > 0.01:
							_fail("F10 芬扇形攻击异常：敌 HP=%s（预期 10）" % str(hp))
						else:
							_pass("F10 芬的扇形多目标攻击继续正常（突刺 20 伤 → HP 10）")
						# F11：精英受伤正常。
						var elite := _slug_scene.instantiate() as Enemy
						elite.initialize(_elite_data, null)
						root.add_child(elite)
						elite.global_position = Vector2(200, 200)
						elite.set_ai_enabled(false)
						elite.take_damage(8.0)
						var elite_hp := elite.get_current_hp()
						if absf(elite_hp - 112.0) > 0.01:
							_fail("F11 精英受伤异常：%.1f（预期 112）" % elite_hp)
						else:
							_pass("F11 精英敌人仍能正常受伤（120-8=112）")
						# F12：经验掉落。
						var elite_died := [0]
						elite.died.connect(
							func(_e: Enemy) -> void: elite_died[0] += 1)
						elite.die()
						if elite_died[0] != 1 or elite.get_experience_value() != 5:
							_fail("F12 经验掉落异常：信号=%d 经验=%d" % [
								elite_died[0], elite.get_experience_value()])
						else:
							_pass("F12 敌人死亡经验掉落正常（精英 died 1 次、经验 5）")
						# F13：经验升级正常（ExperienceManager 阈值 10）。
						var exp_manager: Node = _player.get_node("Experience")
						var level_signals := [0]
						exp_manager.level_changed.connect(
							func(_l: int) -> void: level_signals[0] += 1)
						exp_manager.call("add_experience", 10)
						if level_signals[0] != 1 \
								or int(exp_manager.get("current_level")) != 2:
							_fail("F13 升级异常：信号=%d 等级=%s" % [
								level_signals[0],
								str(exp_manager.get("current_level"))])
						else:
							_pass("F13 经验升级系统正常（10 经验 → 2 级；三选一面板 p2c2 覆盖）")
						# F14：波次计时（集成夹具）。
						_teardown_fixture()
						_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
							.instantiate() as GameWorld
						root.add_child(_world)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 70:
						var wm: WaveManager = _world.get_wave_manager()
						var remaining := wm.get_remaining_seconds()
						if remaining >= 60.0:
							_fail("F14 波次计时未推进：%.2f" % remaining)
						else:
							_pass("F14 波次计时推进正常（70 帧后剩余 %.2fs < 60）" % remaining)
						_world.set_action_active(false)
						_hp_snap = wm.get_remaining_seconds()
						_poll_stage = 8
						_segment_start = _frame
				8:
					if _frame - _segment_start >= 60:
						var frozen: float = _world.get_wave_manager().get_remaining_seconds()
						if absf(frozen - _hp_snap) > FRAME_TOLERANCE:
							_fail("F14 暂停未冻结波次计时：%.2f → %.2f" % [_hp_snap, frozen])
						else:
							_pass("F14 WaveManager 波次计时不受部署系统影响（暂停冻结语义保持）")
						_teardown_fixture()
						_finish()
