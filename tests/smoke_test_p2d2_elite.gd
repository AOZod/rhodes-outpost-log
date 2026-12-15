extends SceneTree
## P2-D2 重甲源石虫精英敌人与波次整合冒烟测试（6 组 / 55 断言）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d2_elite.gd
##
## 覆盖（对应任务书十）：
## A 精英资源（8）：数据加载/四项数值/普通数据未污染/碰撞形状独立
## B 精英生命周期（14）：组注册/容器计数/名额/追逐/敌间碰撞/穿墙/
##   接触伤害/共享无敌窗/暂停静止/玩家死亡停伤/死亡注销/死亡动画/
##   幂等死亡/经验拾取 5 点
## C 多目标攻击（8）：普通/精英命中/同时受伤/单次结算/碰撞体边界/
##   身后不伤/超距不伤/升级攻击力生效
## D 波次整合（12）：波 1 无精英/波 2 生成/名额占用/波间不生成/
##   遗留精英跨波/跨波精英累计/生成安全距离/生成失败不计数/
##   动态间距半径与判定的单元断言
## E HUD 与暂停（6）：成功显示/失败不显示/暂停冻结/恢复结束/
##   失败与完成界面隐藏/与生命条布局不重叠
##   （640x360 视觉与 800x600 缩放由 GUI 实机探针验证，headless 不含）
## F 快照生命周期（8）：暂停保存/恢复消费/重复暂停不覆盖/新周期清/
##   STOPPED 清/COMPLETED 清/终止后 resume 不刷怪/精确恢复
##
## 夹具：轻量装配（玩家 + EnemyContainer + EnemySpawner + WaveManager），
## 与 p2d1_spawn_pause 相同范式；C 组每个子场景独立重建玩家与敌人
## （p2c2_sector 范式）；D 组注入测试短波 WaveData（不改正式资源）。
## 已知测试坑的规避：
## - 碰撞/生命周期类测试禁用玩家自动攻击（防精英被突刺打死干扰断言）；
## - 夹具禁止重叠摆位（CharacterBody2D recovery 分离会扰动位置断言）；
## - 暂停冻结断言用快照对比，不用硬编码帧位；
## - 死亡动画 0.15s（9 帧）后 queue_free：先验 is_instance_valid。

## 测试阶段。
enum Stage {
	A_RESOURCES, ## A 组：精英资源与数据（纯加载断言）。
	B_LIFECYCLE, ## B 组：精英生命周期（7 个子场景轮转）。
	C_SECTOR, ## C 组：扇形多目标攻击（5 个子场景轮转）。
	D_WAVES, ## D 组：波次整合（主场景 + 失败场景 + 单元断言）。
	E_HUD, ## E 组：HUD 出场提示与暂停。
	F_SNAPSHOT, ## F 组：刷怪快照生命周期。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.A_RESOURCES
var _stage_frame: int = 0

# ---- 公共资源缓存 ----
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData
var _orb_scene: PackedScene

# ---- 轻量夹具 ----
var _player: OperatorPlayer
var _container: EnemyContainer
var _spawner: EnemySpawner
var _wave_manager: WaveManager
var _wall: StaticBody2D
var _hud: GameHUD

# ---- 阶段内状态 ----
var _scenario: int = 0
var _poll_stage: int = 0
var _snapshot: float = 0.0
var _snapshot2: float = 0.0
var _pos_a: Vector2 = Vector2.ZERO
var _min_dist: float = 99999.0
var _dist_a: float = 0.0
var _count_a: int = 0
var _elite: Enemy
var _slug: Enemy
var _elite_signal_count: int = 0
var _elite_signal_frames: Array[int] = []
## 波间区间记录：[intermission_started 帧, 下一波 wave_started 帧)。
var _inter_ranges: Array[Vector2i] = []
var _inter_start_frame: int = -1
var _done_reported: bool = false


func _initialize() -> void:
	print("[P2D2E] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_scene == null or _elite_data == null or _orb_scene == null:
		_fail("公共资源加载失败（含精英资源）")
		_stage = Stage.DONE
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_RESOURCES: _tick_a_resources()
		Stage.B_LIFECYCLE: _tick_b_lifecycle()
		Stage.C_SECTOR: _tick_c_sector()
		Stage.D_WAVES: _tick_d_waves()
		Stage.E_HUD: _tick_e_hud()
		Stage.F_SNAPSHOT: _tick_f_snapshot()
		Stage.DONE:
			# 末阶段推进到 DONE 后收尾（quit 幂等，单次输出）。
			_finish_once()

func _finish_once() -> void:
	if _done_reported:
		return
	_done_reported = true
	_finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_scenario = 0
	_poll_stage = 0
	_snapshot = 0.0
	_snapshot2 = 0.0
	_pos_a = Vector2.ZERO
	_min_dist = 99999.0
	_dist_a = 0.0
	_count_a = 0
	_elite = null
	_slug = null
	_elite_signal_count = 0
	_elite_signal_frames.clear()
	_inter_ranges.clear()
	_inter_start_frame = -1


# ========== A 组：精英资源（8 断言，f1-f3 纯加载） ==========

func _tick_a_resources() -> void:
	if _stage_frame == 3:
		# A1-A5：精英数据字段（任务书数值表）。
		if _elite_data.enemy_id == &"elite_originium_slug" \
				and _elite_data.display_name == "重甲源石虫":
			_pass("A1 精英 EnemyData 加载成功（id/display_name 正确）")
		else:
			_fail("A1 精英数据标识异常：%s / %s" % [
				_elite_data.enemy_id, _elite_data.display_name,
			])
		if is_equal_approx(_elite_data.max_hp, 120.0):
			_pass("A2 精英初始生命值 120")
		else:
			_fail("A2 生命值异常：%.1f（预期 120）" % _elite_data.max_hp)
		if is_equal_approx(_elite_data.move_speed, 32.0):
			_pass("A3 精英移动速度 32")
		else:
			_fail("A3 移动速度异常：%.1f（预期 32）" % _elite_data.move_speed)
		if is_equal_approx(_elite_data.contact_damage, 8.0):
			_pass("A4 精英接触伤害 8")
		else:
			_fail("A4 接触伤害异常：%.1f（预期 8）" % _elite_data.contact_damage)
		if _elite_data.experience_value == 5:
			_pass("A5 精英经验价值 5")
		else:
			_fail("A5 经验价值异常：%d（预期 5）" % _elite_data.experience_value)
		# A6：普通源石虫数据未被污染（原值逐项校验 + 无视觉变体）。
		if _slug_data.max_hp == 30.0 and _slug_data.move_speed == 40.0 \
				and _slug_data.contact_damage == 6.0 \
				and _slug_data.experience_value == 1 \
				and _slug_data.visual_variant == &"":
			_pass("A6 普通源石虫数据未污染（30/40/6/1，无变体）")
		else:
			_fail("A6 普通数据异常：%.0f/%.0f/%.0f/%d/%s" % [
				_slug_data.max_hp, _slug_data.move_speed,
				_slug_data.contact_damage, _slug_data.experience_value,
				_slug_data.visual_variant,
			])
		# A7/A8：精英场景独立碰撞形状（1.3 倍半径，与普通互不共享）。
		var elite_inst: Enemy = _elite_scene.instantiate()
		var slug_inst: Enemy = _slug_scene.instantiate()
		var elite_body := _inst_body_radius(elite_inst)
		var slug_body := _inst_body_radius(slug_inst)
		var elite_contact := _inst_contact_radius(elite_inst)
		var slug_contact := _inst_contact_radius(slug_inst)
		if is_equal_approx(elite_body, 6.5) and not is_equal_approx(elite_body, slug_body):
			_pass("A7 精英本体碰撞半径 6.5（普通 5.0 的 1.3 倍，形状独立）")
		else:
			_fail("A7 本体半径异常：精英 %.2f 普通 %.2f" % [elite_body, slug_body])
		if is_equal_approx(elite_contact, 8.5) \
				and not is_equal_approx(elite_contact, slug_contact) \
				and elite_inst != null and is_instance_valid(elite_inst):
			_pass("A8 精英场景实例化成功、接触半径 8.5 独立（普通 7.0）")
		else:
			_fail("A8 接触半径异常：精英 %.2f 普通 %.2f" % [
				elite_contact, slug_contact,
			])
		elite_inst.free()
		slug_inst.free()
		_advance()


func _inst_body_radius(enemy: Enemy) -> float:
	var node := enemy.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if node == null or not (node.shape is CircleShape2D):
		return -1.0
	return (node.shape as CircleShape2D).radius


func _inst_contact_radius(enemy: Enemy) -> float:
	var area := enemy.get_node_or_null("ContactArea") as Area2D
	if area == null:
		return -1.0
	var node := area.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if node == null or not (node.shape is CircleShape2D):
		return -1.0
	return (node.shape as CircleShape2D).radius


# ========== B 组：精英生命周期（14 断言，7 子场景） ==========
# 子场景：1 组/注册/名额；2 追逐+敌间碰撞；3 穿墙；4 接触+共享无敌；
# 5 暂停静止；6 玩家死亡停伤；7 死亡链+经验拾取。

func _tick_b_lifecycle() -> void:
	match _scenario:
		0:
			# s1：组注册 / 容器注册 / max_alive 名额占用。
			_build_b_fixture(false, 1)
			var spawned := _spawner.try_spawn_one_of(_elite_scene, _elite_data)
			if spawned:
				_elite = _find_elite_in_container()
			if _elite != null and _elite.is_in_group("enemies"):
				_pass("B1 精英加入 enemies 组")
			else:
				_fail("B1 精英未加入 enemies 组")
			if _container.get_enemy_count() == 1:
				_pass("B2 精英注册到 EnemyContainer（权威计数 = 1）")
			else:
				_fail("B2 容器计数异常：%d（预期 1）" % _container.get_enemy_count())
			_scenario = 1
		1:
			if _stage_frame >= 8:
				var normal_spawned := _spawner.try_spawn_one()
				if not normal_spawned and _container.get_enemy_count() == 1:
					_pass("B3 精英占用 max_alive=1 名额（普通生成被拒绝）")
				else:
					_fail("B3 名额异常：spawn=%s count=%d" % [
						str(normal_spawned), _container.get_enemy_count(),
					])
				_teardown()
				_scenario = 2
				_stage_frame = 0
		2:
			# s2：追逐 + 敌间真实碰撞（受控摆位，无墙，禁攻击）。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(920, 360))
				_slug = _place_enemy(_slug_scene, _slug_data, Vector2(780, 360))
				_dist_a = _elite.global_position.distance_to(_player.global_position)
				_poll_stage = 1
			else:
				if _elite != null and is_instance_valid(_elite) \
						and _slug != null and is_instance_valid(_slug):
					_min_dist = minf(_min_dist,
						_elite.global_position.distance_to(_slug.global_position))
				if _stage_frame >= 90:
					var end_dist := _elite.global_position.distance_to(
						_player.global_position)
					if end_dist < _dist_a - 15.0:
						_pass("B4 精英追逐玩家（%.0fpx → %.0fpx，速度 32）" % [
							_dist_a, end_dist,
						])
					else:
						_fail("B4 追逐异常：%.0f → %.0f" % [_dist_a, end_dist])
					if _min_dist >= 10.0:
						_pass("B5 精英与普通敌真实物理碰撞（全程最小间距 %.1f ≥ 10，无重叠穿透）" % _min_dist)
					else:
						_fail("B5 敌间重叠：最小间距 %.2f < 10" % _min_dist)
					_teardown()
					_scenario = 3
					_stage_frame = 0
					_poll_stage = 0
					_min_dist = 99999.0
		3:
			# s3：不能穿墙（墙体 layer 1，精英 mask 5）。
			if _poll_stage == 0:
				_build_b_fixture(true, 8)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(900, 360))
				_poll_stage = 1
			else:
				if _stage_frame >= 85:
					if _elite.global_position.x > 790.0:
						_pass("B6 精英不能穿墙（85 帧后 x=%.0f，墙体 x=800）" % [
							_elite.global_position.x,
						])
					else:
						_fail("B6 穿墙异常：x=%.1f" % _elite.global_position.x)
					_teardown()
					_scenario = 4
					_stage_frame = 0
					_poll_stage = 0
		4:
			# s4：接触伤害（单精英）+ 多敌共享无敌窗（双敌同帧接触只结算一次）。
			# 接触伤害经玩家防御公式折算：芬防 20 → final = raw×100/120
			# （精英 8→6.667，普通 6→5.0）——断言按折算后数值。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_player.global_position = Vector2(640, 360)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(651, 360))
				_poll_stage = 1
			else:
				if _stage_frame >= 8:
					var hp := _player.get_current_hp()
					if absf(hp - (100.0 - 8.0 * 100.0 / 120.0)) < 0.01:
						_pass("B7 精英接触玩家造成 8 点伤害（经防御 20 折算 6.67，100→%.2f）" % hp)
					else:
						_fail("B7 接触伤害异常：HP=%.2f（预期 %.2f）" % [
							hp, 100.0 - 8.0 * 100.0 / 120.0,
						])
					_teardown()
					_scenario = 5
					_stage_frame = 0
					_poll_stage = 0
		5:
			# s4b：共享无敌窗——精英+普通同帧接触只结算一次
			#（首触者全额折算：精英 6.67 或普通 5.0；两次结算应为 88.33）。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_player.global_position = Vector2(640, 360)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(651, 360))
				_slug = _place_enemy(_slug_scene, _slug_data, Vector2(629, 360))
				_poll_stage = 1
			else:
				if _stage_frame >= 8:
					var hp := _player.get_current_hp()
					var once_elite := absf(hp - (100.0 - 8.0 * 100.0 / 120.0)) < 0.01
					var once_slug := absf(hp - 95.0) < 0.01
					if once_elite or once_slug:
						_pass("B8 多敌共享全局无敌窗（首触一次结算 %.2f，未叠两次的 88.33）" % hp)
					else:
						_fail("B8 无敌窗异常：HP=%.2f（预期单次结算 93.33/95.0）" % hp)
					_teardown()
					_scenario = 6
					_stage_frame = 0
					_poll_stage = 0
		6:
			# s5：暂停行动后精英静止（位置快照对比）。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_player.global_position = Vector2(640, 360)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(760, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 8:
				root.get_tree().call_group("enemies", "set_ai_enabled", false)
				_pos_a = _elite.global_position
				_poll_stage = 2
			elif _poll_stage == 2 and _stage_frame >= 68:
				if _elite.global_position == _pos_a:
					_pass("B9 暂停行动后精英停止移动（60 帧位置逐位不变）")
				else:
					_fail("B9 暂停位移异常：%s → %s" % [
						_pos_a, _elite.global_position,
					])
				root.get_tree().call_group("enemies", "set_ai_enabled", true)
				_scenario = 7
				_stage_frame = 0
				_poll_stage = 0
		7:
			# s6：玩家死亡后精英不再造成接触伤害。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_player.global_position = Vector2(640, 360)
				_elite = _place_enemy(_elite_scene, _elite_data, Vector2(651, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 8:
				_player.die()
				_count_a = int(_player.get_current_hp())
				_poll_stage = 2
			elif _poll_stage == 2 and _stage_frame >= 70:
				# 0.8s 接触周期（48 帧）已过：若死亡未停伤必然再次掉血。
				if int(_player.get_current_hp()) == _count_a:
					_pass("B10 玩家死亡后精英停止接触伤害（60 帧 HP 无变化）")
				else:
					_fail("B10 死亡后仍受伤：%d → %d" % [
						_count_a, int(_player.get_current_hp()),
					])
				_teardown()
				_scenario = 8
				_stage_frame = 0
				_poll_stage = 0
		8:
			# s7：死亡同帧注销 / 死亡动画不占名额 / 幂等死亡 / 经验拾取 5 点。
			if _poll_stage == 0:
				_build_b_fixture(false, 8)
				_spawner.try_spawn_one_of(_elite_scene, _elite_data)
				_elite = _find_elite_in_container()
				if _elite != null:
					_elite.died.connect(_on_elite_died)
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 8:
				_elite.die()
				if _container.get_enemy_count() == 0:
					_pass("B11 精英死亡同帧注销存活名额（count 1→0）")
				else:
					_fail("B11 死亡注销异常：count=%d" % _container.get_enemy_count())
				if is_instance_valid(_elite) and _elite.is_dead():
					_pass("B12 死亡动画节点仍在树（不占存活名额）")
				else:
					_fail("B12 死亡节点状态异常（valid=%s）" % [
						str(is_instance_valid(_elite)),
					])
				_elite.die() # 幂等验证
				if _elite_signal_count == 1:
					_pass("B13 重复 die() 幂等：died 信号恰一次（经验只掉一次）")
				else:
					_fail("B13 died 信号次数异常：%d（预期 1）" % _elite_signal_count)
				var orb: ExperienceOrb = _orb_scene.instantiate()
				orb.setup(_elite_data.experience_value)
				root.add_child(orb)
				orb.global_position = _player.global_position
				var before := _player.get_experience_manager().current_experience
				orb.try_collect(_player)
				var gained := _player.get_experience_manager().current_experience - before
				if gained == 5:
					_pass("B14 精英经验拾取实际获得 5 点（0→%d，未触发升级）" % [
						_player.get_experience_manager().current_experience,
					])
				else:
					_fail("B14 经验拾取异常：获得 %d（预期 5）" % gained)
				_teardown()
				_advance()


## 构造 B 组夹具：玩家 + 容器 + 生成器（可选墙体）。
## 碰撞/生命周期测试禁用玩家自动攻击（防精英被突刺打死干扰断言）。
func _build_b_fixture(with_wall: bool, max_alive: int) -> void:
	_teardown()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
			.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	_player.get_auto_attack().set_enabled(false)
	_container = EnemyContainer.new()
	root.add_child(_container)
	_spawner = EnemySpawner.new()
	_spawner.enemy_scene = _slug_scene
	_spawner.enemy_data = _slug_data
	_spawner.max_alive = max_alive
	root.add_child(_spawner)
	_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
	if with_wall:
		_wall = StaticBody2D.new()
		_wall.collision_layer = 1
		_wall.collision_mask = 0
		var shape := RectangleShape2D.new()
		shape.size = Vector2(16, 752)
		var col := CollisionShape2D.new()
		col.shape = shape
		_wall.add_child(col)
		root.add_child(_wall)
		_wall.global_position = Vector2(800, 360)


## 直接实例化敌人并摆位（不经生成器：受控坐标）。
func _place_enemy(scene: PackedScene, data: EnemyData, pos: Vector2) -> Enemy:
	var enemy: Enemy = scene.instantiate()
	enemy.initialize(data, _player)
	enemy.position = pos
	_container.add_child(enemy)
	enemy.died.connect(_on_elite_died)
	return enemy


func _find_elite_in_container() -> Enemy:
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == 5:
			return enemy
	return null


func _on_elite_died(_enemy: Enemy) -> void:
	_elite_signal_count += 1


# ========== C 组：扇形多目标攻击（8 断言，5 子场景） ==========
# 范式（p2c2_sector）：独立重建玩家与敌人 → 冷却 0 自动索敌 →
# EXTEND ≈5 帧后 strike → f14 检查血量 → 拆。
# 玩家在 (640,360)；攻击力 20、攻击半径 44、扇形总角 60°。

func _tick_c_sector() -> void:
	match _scenario:
		0:
			# s1：C1-C4 同扇形同时命中普通+精英、精英单次结算。
			if _poll_stage == 0:
				_build_c_fixture(Vector2(684, 360), Vector2(668, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 14:
				var slug_hp := _slug.get_current_hp()
				var elite_hp := _elite.get_current_hp()
				if slug_hp < 30.0:
					_pass("C1 突刺命中普通源石虫（30→%.0f）" % slug_hp)
				else:
					_fail("C1 普通未受伤：%.0f" % slug_hp)
				if is_equal_approx(elite_hp, 100.0):
					_pass("C2 突刺命中精英（120→100）")
				else:
					_fail("C2 精英血量异常：%.0f（预期 100）" % elite_hp)
				if slug_hp < 30.0 and is_equal_approx(elite_hp, 100.0):
					_pass("C3 同一扇形内普通与精英同时受伤")
				else:
					_fail("C3 同时受伤异常：普通 %.0f 精英 %.0f" % [
						slug_hp, elite_hp,
					])
				if is_equal_approx(elite_hp, 100.0):
					_pass("C4 精英单次突刺只结算一次（100 而非 80）")
				else:
					_fail("C4 结算次数异常：精英 HP=%.0f" % elite_hp)
				_teardown()
				_scenario = 1
				_stage_frame = 0
				_poll_stage = 0
		1:
			# s2：C5 精英碰撞体边界判定（圆心 46px > 44，碰撞体 6.5 相交弧段）。
			if _poll_stage == 0:
				_build_c_fixture(Vector2(652, 360), Vector2(686, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 14:
				if is_equal_approx(_elite.get_current_hp(), 100.0):
					_pass("C5 精英较大碰撞体参与扇形边界判定（46-6.5=39.5<44 命中）")
				else:
					_fail("C5 边界判定异常：精英 HP=%.0f（预期 100）" % [
						_elite.get_current_hp(),
					])
				_teardown()
				_scenario = 2
				_stage_frame = 0
				_poll_stage = 0
		2:
			# s3：C6 身后精英不受伤。
			if _poll_stage == 0:
				_build_c_fixture(Vector2(652, 360), Vector2(600, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 14:
				if is_equal_approx(_elite.get_current_hp(), 120.0) \
						and _slug.get_current_hp() < 30.0:
					_pass("C6 身后精英不受伤害（攻击朝前向普通虫）")
				else:
					_fail("C6 异常：精英 %.0f 普通 %.0f" % [
						_elite.get_current_hp(), _slug.get_current_hp(),
					])
				_teardown()
				_scenario = 3
				_stage_frame = 0
				_poll_stage = 0
		3:
			# s4：C7 超出攻击距离的精英不受伤（60px，碰撞体外推 53.5 > 44）。
			if _poll_stage == 0:
				_build_c_fixture(Vector2(652, 360), Vector2(700, 360))
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 14:
				if is_equal_approx(_elite.get_current_hp(), 120.0) \
						and _slug.get_current_hp() < 30.0:
					_pass("C7 超距精英不受伤（60px > 44 + 6.5）")
				else:
					_fail("C7 异常：精英 %.0f 普通 %.0f" % [
						_elite.get_current_hp(), _slug.get_current_hp(),
					])
				_teardown()
				_scenario = 4
				_stage_frame = 0
				_poll_stage = 0
		4:
			# s5：C8 升级攻击力后精英受到新伤害数值（20+5=25 → 95）。
			if _poll_stage == 0:
				_build_c_fixture(Vector2(652, 360), Vector2(668, 360))
				_player.get_runtime_stats().apply_upgrade(
					UpgradeData.EffectType.ATTACK_DAMAGE, 5.0)
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 14:
				if is_equal_approx(_elite.get_current_hp(), 95.0):
					_pass("C8 升级攻击力生效：精英受 25 点伤害（120→95）")
				else:
					_fail("C8 升级伤害异常：精英 HP=%.0f（预期 95）" % [
						_elite.get_current_hp(),
					])
				_teardown()
				_advance()


## 构造 C 组夹具：玩家（攻击启用）+ 普通虫（索敌目标）+ 精英。
func _build_c_fixture(slug_pos: Vector2, elite_pos: Vector2) -> void:
	_teardown()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
			.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	_container = EnemyContainer.new()
	root.add_child(_container)
	_spawner = EnemySpawner.new()
	root.add_child(_spawner)
	_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
	_slug = _place_enemy(_slug_scene, _slug_data, slug_pos)
	_elite = _place_enemy(_elite_scene, _elite_data, elite_pos)


# ========== D 组：波次整合（12 断言，主场景 + 失败场景 + 单元断言） ==========
# 测试短波（不改正式资源）：
#   主场景 wA(0.6s, 1.0, 1, 精英 0) → wB(0.6s, 0.3, 1, 精英 1) →
#          wC(0.6s, 0.3, 3, 精英 1)，间隔 0.3s。
#   wA 刷怪间隔 1.0s 大于波长 → wA 零生成，wB 开始时名额全空，
#   精英可生成；wB max_alive=1 让精英独占名额（普通被拒）。
#   失败场景 wA(0.5s, 0.25, 1, 精英 0) → wB(0.5s, 0.25, 1, 精英 1)：
#   wA 已刷满 1 只普通 → wB 精英生成必然失败。

func _tick_d_waves() -> void:
	match _scenario:
		0:
			# 主场景：三波精英整合。
			if _poll_stage == 0:
				_teardown()
				_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
						.instantiate() as OperatorPlayer
				_player.initialize(_fang_data)
				root.add_child(_player)
				_player.global_position = Vector2(640, 360)
				_player.get_auto_attack().set_enabled(false)
				_container = EnemyContainer.new()
				root.add_child(_container)
				_spawner = EnemySpawner.new()
				_spawner.enemy_scene = _slug_scene
				_spawner.enemy_data = _slug_data
				root.add_child(_spawner)
				_spawner.initialize(_player, _container,
					Rect2(Vector2.ZERO, Vector2(1280, 720)))
				var waves: Array[WaveData] = [
					_make_elite_wave(1, 0.6, 1.0, 1, 0),
					_make_elite_wave(2, 0.6, 0.3, 1, 1),
					_make_elite_wave(3, 0.6, 0.3, 3, 1),
				]
				_wave_manager = WaveManager.new()
				_wave_manager.waves = waves
				_wave_manager.intermission_seconds = 0.3
				root.add_child(_wave_manager)
				_wave_manager.setup(_spawner)
				_wave_manager.wave_started.connect(_on_wave_started)
				_wave_manager.intermission_started.connect(_on_intermission_started)
				_wave_manager.elite_spawned.connect(_on_elite_spawned)
				_wave_manager.start_run()
				_poll_stage = 1
				_scenario = 1
				_stage_frame = 0
		1:
			# wA 阶段（≈f3-f39）：第 1 波无精英。
			if _stage_frame == 10:
				if _elite_signal_count == 0 and _container.get_enemy_count() == 0:
					_pass("D1 第 1 波不生成精英（信号 0 次、场上 0 敌）")
				else:
					_fail("D1 第 1 波异常：信号 %d count %d" % [
						_elite_signal_count, _container.get_enemy_count(),
					])
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _wave_manager.get_current_wave_number() == 2:
				# wB 开始帧：精英生成请求恰一次。
				if _elite_signal_count == 1:
					_pass("D2 第 2 波开始时生成 1 只精英（elite_spawned 恰 1 次）")
				else:
					_fail("D2 精英信号异常：%d（预期 1）" % _elite_signal_count)
				var elite := _find_elite_in_container()
				if elite != null:
					var dist := elite.global_position.distance_to(
						_player.global_position)
					if dist >= 175.0:
						_pass("D7 精英生成位置遵守玩家安全距离（%.0fpx ≥ 180 环带）" % dist)
					else:
						_fail("D7 生成距离异常：%.0fpx < 175" % dist)
				else:
					_fail("D7 未找到精英实例")
				_scenario = 2
				_stage_frame = 0
		2:
			# wB 阶段：精英独占 max_alive=1 名额（普通周期刷不出）。
			if _wave_manager.get_state() == WaveManager.State.ACTIVE \
					and _wave_manager.get_current_wave_number() == 3:
				_scenario = 3
				_stage_frame = 0
			elif _stage_frame == 30:
				if _container.get_enemy_count() == 1 \
						and _wave_manager.get_current_wave_number() == 2:
					_pass("D3 精英占用 max_alive=1 全部名额（普通周期刷怪被拒）")
		3:
			# wC 阶段：遗留精英跨波存活 + 第二只精英生成。
			if _stage_frame == 12:
				var elites := _count_elites_in_container()
				var old_alive := false
				for child: Node in _container.get_children():
					var enemy := child as Enemy
					if enemy != null and enemy.get_experience_value() == 5 \
							and not enemy.is_dead():
						old_alive = true
						break
				if old_alive and elites == 2 and _elite_signal_count == 2:
					_pass("D5 遗留精英跨波存活且第 3 波再生成 1 只（场上精英 2 只、信号 2 次）")
				else:
					_fail("D5 异常：精英 %d 只、信号 %d 次" % [
						elites, _elite_signal_count,
					])
				# D4：精英信号帧不得落在任何波间区间 [intermission_start, next_wave_start)。
				var in_inter := false
				for signal_frame: int in _elite_signal_frames:
					for range_pair: Vector2i in _inter_ranges:
						if signal_frame >= range_pair.x and signal_frame < range_pair.y:
							in_inter = true
				if not in_inter:
					_pass("D4 波间阶段不生成精英（信号帧全部位于波内）")
				else:
					_fail("D4 波间出现精英信号帧：%s / 区间 %s" % [
						_elite_signal_frames, _inter_ranges,
					])
				_teardown()
				_scenario = 4
				_stage_frame = 0
				_poll_stage = 0
		4:
			# 失败场景：wA 刷满 1 普通 → wB 精英生成失败不计数不误报。
			if _poll_stage == 0:
				_teardown()
				# 子场景切换（非 _advance）：精英信号计数是组级状态，必须清零。
				_elite_signal_count = 0
				_elite_signal_frames.clear()
				_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
						.instantiate() as OperatorPlayer
				_player.initialize(_fang_data)
				root.add_child(_player)
				_player.global_position = Vector2(640, 360)
				_player.get_auto_attack().set_enabled(false)
				_container = EnemyContainer.new()
				root.add_child(_container)
				_spawner = EnemySpawner.new()
				_spawner.enemy_scene = _slug_scene
				_spawner.enemy_data = _slug_data
				root.add_child(_spawner)
				_spawner.initialize(_player, _container,
					Rect2(Vector2.ZERO, Vector2(1280, 720)))
				var waves: Array[WaveData] = [
					_make_elite_wave(1, 0.5, 0.25, 1, 0),
					_make_elite_wave(2, 0.5, 0.25, 1, 1),
				]
				_wave_manager = WaveManager.new()
				_wave_manager.waves = waves
				_wave_manager.intermission_seconds = 0.3
				root.add_child(_wave_manager)
				_wave_manager.setup(_spawner)
				_wave_manager.wave_started.connect(_on_wave_started)
				_wave_manager.elite_spawned.connect(_on_elite_spawned)
				_wave_manager.start_run()
				_poll_stage = 1
				_scenario = 5
				_stage_frame = 0
		5:
			# wA 刷 1 只普通（count 1 = max_alive）。
			if _poll_stage == 1:
				if _stage_frame >= 25 and _container.get_enemy_count() == 1:
					_poll_stage = 2
					_count_a = _container.get_enemy_count()
				elif _stage_frame > 45:
					_fail("D6 前置失败：wA 未刷出普通虫（count=%d）" % [
						_container.get_enemy_count(),
					])
					_scenario = 6
					_stage_frame = 0
			else:
				# poll_stage 2：等待 wB 开始（精英生成请求发生在波切瞬间）。
				if _wave_manager.get_current_wave_number() == 2:
					_scenario = 6
					_stage_frame = 0
		6:
			# wB 开始：精英生成失败（名额已满）→ 无信号、计数不变。
			if _stage_frame >= 10:
				if _elite_signal_count == 0 and _container.get_enemy_count() == 1:
					var all_normal := true
					for child: Node in _container.get_children():
						var enemy := child as Enemy
						if enemy != null and enemy.get_experience_value() != 1:
							all_normal = false
					if all_normal:
						_pass("D6 精英生成失败安全跳过：无信号、计数不变、场上全为普通虫")
					else:
						_fail("D6 场上存在异常敌人")
				else:
					_fail("D6 失败处理异常：信号 %d count %d" % [
						_elite_signal_count, _container.get_enemy_count(),
					])
				# D8 单元断言：动态生成间距（半径读取 + 判定）。
				_run_d8_unit_asserts()
				_teardown()
				_advance()


## D8 单元断言：碰撞半径读取与动态间距判定（直接调用生成器内部方法）。
func _run_d8_unit_asserts() -> void:
	var slug_probe: Enemy = _slug_scene.instantiate()
	var elite_probe: Enemy = _elite_scene.instantiate()
	var slug_r := _spawner._get_enemy_body_radius(slug_probe)
	var elite_r := _spawner._get_enemy_body_radius(elite_probe)
	if is_equal_approx(slug_r, 5.0) and is_equal_approx(elite_r, 6.5):
		_pass("D8a 半径读取：普通 5.0 / 精英 6.5（按场景实际碰撞体）")
	else:
		_fail("D8a 半径读取异常：普通 %.2f 精英 %.2f" % [slug_r, elite_r])
	# 间距判定：候选精英（6.5）对普通虫（5）要求 6.5+5+2=13.5。
	var slug_at := _place_enemy(_slug_scene, _slug_data, Vector2(500, 500))
	var too_close := _spawner._position_clear_of_enemies(Vector2(500, 513.0), 6.5)
	var ok_gap := _spawner._position_clear_of_enemies(Vector2(500, 514.0), 6.5)
	var normal_rule := _spawner._position_clear_of_enemies(Vector2(500, 514.0), -1.0)
	if not too_close and ok_gap:
		_pass("D8b 动态间距生效：精英对普通 13.0px 拒绝 / 14.0px 通过（5+6.5+2）")
	else:
		_fail("D8b 间距判定异常：close=%s gap=%s" % [str(too_close), str(ok_gap)])
	if normal_rule:
		_pass("D8c 半径未知回退原 12px 规则（14.0px 通过）")
	else:
		_fail("D8c 回退规则异常")
	slug_probe.free()
	elite_probe.free()


## 构造带精英配置的测试波次。
func _make_elite_wave(number: int, duration: float, interval: float,
		max_alive: int, elite_count: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = duration
	wave.spawn_interval = interval
	wave.max_alive = max_alive
	wave.elite_count_on_start = elite_count
	if elite_count > 0:
		wave.elite_enemy_scene = _elite_scene
		wave.elite_enemy_data = _elite_data
	return wave


func _count_elites_in_container() -> int:
	var count := 0
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == 5:
			count += 1
	return count


func _on_wave_started(_wave_number: int, _total: int, _duration: float) -> void:
	# 波间区间收口：[intermission_started 帧, 本波 wave_started 帧)。
	if _inter_start_frame >= 0:
		_inter_ranges.append(Vector2i(_inter_start_frame, _frame))
		_inter_start_frame = -1


func _on_intermission_started(_next: int, _duration: float) -> void:
	_inter_start_frame = _frame


func _on_elite_spawned(_wave_number: int) -> void:
	_elite_signal_count += 1
	_elite_signal_frames.append(_frame)


# ========== E 组：HUD 出场提示与暂停（6 断言） ==========

func _tick_e_hud() -> void:
	if _poll_stage == 0:
		_teardown()
		_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate() as GameHUD
		root.add_child(_hud)
		_poll_stage = 1
	elif _poll_stage == 1 and _stage_frame >= 5:
		# E1：显示。
		_hud.show_elite_alert(3)
		_poll_stage = 2
	elif _poll_stage == 2 and _stage_frame >= 10:
		if _hud.is_elite_alert_visible():
			_pass("E1 精英生成成功后 HUD 提示出现")
		else:
			_fail("E1 提示未出现")
		# E5：布局不遮挡生命条（顶部提示与左侧生命条矩形不相交）。
		var alert_rect := (_hud.get_node("%EliteAlertLabel") as Label).get_global_rect()
		var health_rect := (_hud.get_node("%HealthBar") as ProgressBar).get_global_rect()
		if not alert_rect.intersects(health_rect):
			_pass("E5 精英提示与生命条布局不重叠（640x360 内容坐标）")
		else:
			_fail("E5 布局重叠：alert=%s health=%s" % [alert_rect, health_rect])
		_snapshot = _hud.get_elite_alert_time_left()
		_hud.set_action_active(false)
		_poll_stage = 3
	elif _poll_stage == 3 and _stage_frame >= 72:
		# E2：升级暂停期间提示计时冻结。
		if is_equal_approx(_hud.get_elite_alert_time_left(), _snapshot) \
				and _hud.is_elite_alert_visible():
			_pass("E2 升级暂停期间提示计时冻结（%.3f 秒保持不变）" % _snapshot)
		else:
			_fail("E2 冻结异常：%.3f → %.3f" % [
				_snapshot, _hud.get_elite_alert_time_left(),
			])
		_hud.set_action_active(true)
		_poll_stage = 4
	elif _poll_stage == 4 and _stage_frame >= 215:
		# E3：恢复后提示正常结束（剩余 ≈1.6s + 淡出 0.4s + 余量）。
		if not _hud.is_elite_alert_visible():
			_pass("E3 恢复行动后提示正常结束并隐藏")
		else:
			_fail("E3 提示未结束：time=%.3f" % _hud.get_elite_alert_time_left())
		# E4：失败/完成界面出现时提示隐藏。
		_hud.show_elite_alert(4)
		_hud.show_action_failed()
		if not _hud.is_elite_alert_visible():
			_pass("E4a 失败界面出现时精英提示隐藏")
		else:
			_fail("E4a 失败界面下提示仍显示")
		_hud.show_elite_alert(4)
		_hud.show_action_complete()
		if not _hud.is_elite_alert_visible():
			_pass("E4b 完成界面出现时精英提示隐藏")
		else:
			_fail("E4b 完成界面下提示仍显示")
		_teardown()
		_advance()


# ========== F 组：刷怪快照生命周期（8 断言） ==========

func _tick_f_snapshot() -> void:
	match _scenario:
		0:
			# F1-F4：纯 spawner 语义。
			if _poll_stage == 0:
				_teardown()
				_build_b_fixture(false, 8)
				_spawner.set_spawn_interval(1.0)
				_spawner.start_spawning()
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 40:
				# 剩余 ≈ 1.0 - 40/60 ≈ 0.333。
				_spawner.pause_spawning()
				_snapshot = _spawner.get_cooldown_time_left()
				if _spawner.has_saved_cooldown() and _snapshot > 0.2 and _snapshot < 0.5:
					_pass("F1 暂停时快照正确保存（%.3f 秒）" % _snapshot)
				else:
					_fail("F1 快照异常：saved=%s left=%.3f" % [
						str(_spawner.has_saved_cooldown()), _snapshot,
					])
				_spawner.resume_spawning()
				if not _spawner.has_saved_cooldown() and _spawner.is_spawning():
					_pass("F2 恢复后快照被消费（Timer 运行、无快照）")
				else:
					_fail("F2 消费异常：saved=%s spawning=%s" % [
						str(_spawner.has_saved_cooldown()),
						str(_spawner.is_spawning()),
					])
				_spawner.pause_spawning()
				_snapshot2 = _spawner.get_cooldown_time_left()
				_spawner.pause_spawning() # 重复暂停
				if is_equal_approx(_spawner.get_cooldown_time_left(), _snapshot2):
					_pass("F3 重复暂停不覆盖第一次有效快照（%.3f 保持）" % _snapshot2)
				else:
					_fail("F3 覆盖异常：%.3f → %.3f" % [
						_snapshot2, _spawner.get_cooldown_time_left(),
					])
				_spawner.start_spawning()
				if not _spawner.has_saved_cooldown():
					_pass("F4 新周期启动清除旧快照")
				else:
					_fail("F4 新周期仍存快照")
				# F8：正常暂停恢复仍精确保留剩余时间（同帧断言）。
				_spawner.pause_spawning()
				_snapshot = _spawner.get_cooldown_time_left()
				_spawner.resume_spawning()
				if absf(_spawner.get_cooldown_time_left() - _snapshot) < 0.0001:
					_pass("F8 正常暂停恢复精确保留剩余时间（%.4f）" % _snapshot)
				else:
					_fail("F8 恢复精度异常：%.4f → %.4f" % [
						_snapshot, _spawner.get_cooldown_time_left(),
					])
				# 转 F5：WaveManager 终止路径清快照。
				_teardown()
				_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
						.instantiate() as OperatorPlayer
				_player.initialize(_fang_data)
				root.add_child(_player)
				_player.global_position = Vector2(640, 360)
				_player.get_auto_attack().set_enabled(false)
				_container = EnemyContainer.new()
				root.add_child(_container)
				_spawner = EnemySpawner.new()
				_spawner.enemy_scene = _slug_scene
				_spawner.enemy_data = _slug_data
				root.add_child(_spawner)
				_spawner.initialize(_player, _container,
					Rect2(Vector2.ZERO, Vector2(1280, 720)))
				_spawner.set_spawn_interval(1.0)
				var waves: Array[WaveData] = [_make_elite_wave(1, 30.0, 1.0, 4, 0)]
				_wave_manager = WaveManager.new()
				_wave_manager.waves = waves
				root.add_child(_wave_manager)
				_wave_manager.setup(_spawner)
				_wave_manager.start_run()
				_scenario = 1
				_stage_frame = 0
				_poll_stage = 0
		1:
			# F5/F7：ACTIVE → 暂停产生快照 → stop_run 清快照 → resume 不刷怪。
			if _poll_stage == 0 and _stage_frame >= 40:
				_wave_manager.set_action_active(false) # 产生快照
				if not _spawner.has_saved_cooldown():
					_fail("F5 前置失败：暂停未产生快照")
				_wave_manager.stop_run()
				if not _spawner.has_saved_cooldown() \
						and _wave_manager.get_state() == WaveManager.State.STOPPED:
					_pass("F5 STOPPED 永久终止时快照被清除")
				else:
					_fail("F5 异常：saved=%s state=%d" % [
						str(_spawner.has_saved_cooldown()),
						_wave_manager.get_state() as int,
					])
				_spawner.resume_spawning() # 终止后尝试恢复
				_wave_manager.set_action_active(true) # state 门拦截
				_poll_stage = 1
			elif _poll_stage == 1 and _stage_frame >= 75:
				if not _spawner.is_spawning() and _container.get_enemy_count() == 0:
					_pass("F7 终止后调用 resume / 恢复行动都不会刷怪（35 帧零生成）")
				else:
					_fail("F7 异常：spawning=%s count=%d" % [
						str(_spawner.is_spawning()), _container.get_enemy_count(),
					])
				# F6：COMPLETED 路径清快照（新夹具）。
				_teardown()
				_build_b_fixture(false, 8)
				_spawner.set_spawn_interval(1.0)
				_spawner.start_spawning()
				_scenario = 2
				_stage_frame = 0
				_poll_stage = 0
		2:
			# F6：快照存在时进入 COMPLETED → 快照清除。
			if _stage_frame == 20:
				_spawner.pause_spawning()
				if not _spawner.has_saved_cooldown():
					_fail("F6 前置失败：无快照")
				_wave_manager = WaveManager.new()
				var waves: Array[WaveData] = [_make_elite_wave(1, 10.0, 1.0, 4, 0)]
				_wave_manager.waves = waves
				root.add_child(_wave_manager)
				_wave_manager.setup(_spawner)
				_wave_manager._complete_run() # 直接驱动完成路径
				if not _spawner.has_saved_cooldown() \
						and _wave_manager.get_state() == WaveManager.State.COMPLETED:
					_pass("F6 COMPLETED 时快照被清除（完成路径显式丢弃）")
				else:
					_fail("F6 异常：saved=%s state=%d" % [
						str(_spawner.has_saved_cooldown()),
						_wave_manager.get_state() as int,
					])
				_teardown()
				_advance()


# ========== 公共辅助 ==========

func _teardown() -> void:
	if _wave_manager != null and is_instance_valid(_wave_manager):
		_wave_manager.free()
	_wave_manager = null
	if _spawner != null and is_instance_valid(_spawner):
		_spawner.free()
	_spawner = null
	if _container != null and is_instance_valid(_container):
		_container.free()
	_container = null
	if _wall != null and is_instance_valid(_wall):
		_wall.free()
	_wall = null
	if _hud != null and is_instance_valid(_hud):
		_hud.free()
	_hud = null
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	_elite = null
	_slug = null


func _pass(message: String) -> void:
	print("[P2D2E][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D2E][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2D2E] 全部通过")
	else:
		printerr("[P2D2E] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
