extends SceneTree
## P2-C2.2 敌人间物理碰撞与群体分离冒烟测试（P 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_physics.gd
##
## 夹具：独立玩家（640,360）+ 追逐/静止敌人；碰撞改动核心是
## 敌人 collision_mask 1→5（墙 1 + 敌人 4），CharacterBody2D 之间经
## move_and_slide 互相阻挡形成敌群，无任何附加分离力。
##
## 覆盖（对应任务书第八节）：
## A 组 两敌碰撞：相向追逐不完全重叠、间距 ≥ 碰撞半径和-容差、均正常移动
## B 组 多敌群体：5/10 只不同方向追逐 → 聚集不重叠、无弹飞、不永久卡死
## C 组 玩家敌人关系：mask 配置静态断言、玩家穿过敌人身体不被阻挡、
##      接触伤害正常、敌人相撞互不伤害、多敌接触共享 0.7s 无敌窗
## D 组 墙体和生成：敌人不能穿墙、生成间距检查、重试耗尽安全跳过、
##      max_alive 上限、死亡同帧注销、尸体碰撞层关闭
## E 组 暂停与战斗回归：暂停冻结（碰撞也不推动）、恢复追逐、
##      扇形多目标回归、死亡结算与经验拾取

enum Stage {
	MASK_CONFIG, ## C1：碰撞层/掩码静态配置断言。
	TWO_ENEMIES, ## A：两敌相向追逐碰撞。
	GROUP_FIVE, ## B1：5 敌群体。
	GROUP_TEN, ## B2：10 敌群体。
	PLAYER_PASS, ## C2：玩家穿过敌人身体。
	CONTACT_RULES, ## C3/C4：接触伤害 + 敌相撞不互伤 + 共享无敌窗。
	WALL_BLOCK, ## D1：敌人不能穿墙。
	SPAWN_CHECKS, ## D2-D4：生成间距检查、重试耗尽、上限。
	DEATH_CHAIN, ## D5/D6：死亡同帧注销 + 尸体碰撞层关闭。
	PAUSE_RESUME, ## E1/E2：暂停冻结与恢复追逐。
	SECTOR_REGRESSION, ## E3：扇形多目标回归。
	LOOT_CHAIN, ## E4：死亡结算与经验拾取。
	DONE, ## 结束。
}

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.MASK_CONFIG
var _stage_frame: int = 0

var _player: OperatorPlayer
var _data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _orb_scene: PackedScene
var _enemies: Array[Enemy] = []
var _container: EnemyContainer
var _spawner: EnemySpawner
var _wall: StaticBody2D

# 观测缓存。
var _a_start: Vector2
var _b_start: Vector2
var _a_mid: Vector2
var _pause_pos_a: Vector2
var _pause_pos_b: Vector2
var _died_count: int = 0


func _initialize() -> void:
	print("[P2C2P] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.MASK_CONFIG: _tick_mask_config()
		Stage.TWO_ENEMIES: _tick_two_enemies()
		Stage.GROUP_FIVE: _tick_group_five()
		Stage.GROUP_TEN: _tick_group_ten()
		Stage.PLAYER_PASS: _tick_player_pass()
		Stage.CONTACT_RULES: _tick_contact_rules()
		Stage.WALL_BLOCK: _tick_wall_block()
		Stage.SPAWN_CHECKS: _tick_spawn_checks()
		Stage.DEATH_CHAIN: _tick_death_chain()
		Stage.PAUSE_RESUME: _tick_pause_resume()
		Stage.SECTOR_REGRESSION: _tick_sector_regression()
		Stage.LOOT_CHAIN: _tick_loot_chain()
		Stage.DONE:
			pass


# ---------- C1：碰撞层/掩码静态配置 ----------

func _tick_mask_config() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			if _player.collision_layer == 2 and _player.collision_mask == 1:
				_pass("C1 玩家 layer=2 mask=1：只检测墙体，不被敌人身体阻挡")
			else:
				_fail("C1 玩家碰撞配置异常：layer=%d mask=%d" % [
					_player.collision_layer, _player.collision_mask,
				])
			var slug := _spawn_static_slug(Vector2(400, 300))
			# P2-D5 适配：敌人 mask 5 → 21（墙 1 + 敌人 4 + 部署单位 16），
			# 断言目的不变（敌人碰撞配置正确性），仅随部署单位阻挡层扩展。
			if slug.collision_layer == 4 and slug.collision_mask == 21:
				_pass("C1 敌人 layer=4 mask=21：墙体 1 + 敌人 4 + 部署单位 16（P2-D5 扩展）")
			else:
				_fail("C1 敌人碰撞配置异常：layer=%d mask=%d" % [
					slug.collision_layer, slug.collision_mask,
				])
			if slug.motion_mode == CharacterBody2D.MOTION_MODE_FLOATING:
				_pass("C1 敌人 MotionMode=FLOATING（俯视角碰撞语义正确）")
			else:
				_fail("C1 敌人 MotionMode 异常：%d" % slug.motion_mode)
			var contact := slug.get_node("ContactArea") as Area2D
			# P2-D6 适配：ContactArea mask 18 → 50（玩家 2 + 前线单位 16 +
			# 远程单位 32），断言目的不变（接触检测范围正确、敌人相撞
			# 不产生伤害）。
			if contact.collision_mask == 50 and contact.collision_layer == 0:
				_pass("C1 ContactArea 检测玩家 2 + 前线单位 16 + 远程单位 32：敌人相撞不产生接触伤害")
			else:
				_fail("C1 ContactArea 配置异常：layer=%d mask=%d" % [
					contact.collision_layer, contact.collision_mask,
				])
			var orb := _orb_scene.instantiate() as ExperienceOrb
			if orb.collision_layer == 8 and orb.collision_mask == 0:
				_pass("C1 经验物品 layer=8 mask=0：拾取检测关系未被本轮改动影响")
			else:
				_fail("C1 经验物品配置异常：layer=%d mask=%d" % [
					orb.collision_layer, orb.collision_mask,
				])
			orb.free()
			_teardown()
			_advance()


# ---------- A：两敌相向追逐碰撞 ----------

func _tick_two_enemies() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_a_start = _player.global_position + Vector2(-80, 0)
			_b_start = _player.global_position + Vector2(80, 0)
			_enemies.append(_spawn_chase_slug(_a_start))
			_enemies.append(_spawn_chase_slug(_b_start))
		40:
			_a_mid = _enemies[0].global_position
		150:
			var separation := _enemies[0].global_position.distance_to(
				_enemies[1].global_position)
			# 碰撞半径和 10px，容差 1px（slide 分离的物理安全边距）。
			if separation >= 9.0:
				_pass("A 两敌不完全重叠：中心距离 %.1f px ≥ 9.0（半径和 10-容差 1）" % separation)
			else:
				_fail("A 两敌重叠：距离 %.2f px < 9.0" % separation)
			var dist_a := _enemies[0].global_position.distance_to(_player.global_position)
			var dist_b := _enemies[1].global_position.distance_to(_player.global_position)
			if dist_a < 40.0 and dist_b < 40.0:
				_pass("A 两敌均到达玩家附近（%.1f / %.1f px），未被碰撞卡死" % [dist_a, dist_b])
			else:
				_fail("A 敌人未有效接近：A=%.1f B=%.1f（预期 <40）" % [dist_a, dist_b])
			if _a_start.distance_to(_a_mid) > 10.0 \
					and _a_start.distance_to(_enemies[0].global_position) > 30.0:
				_pass("A 敌人正常参与物理移动（中途与最终均有位移）")
			else:
				_fail("A 敌人移动异常：中途位移 %.1f" % _a_start.distance_to(_a_mid))
		155:
			_teardown()
			_advance()


# ---------- B1：5 敌群体碰撞 ----------

func _tick_group_five() -> void:
	match _stage_frame:
		5:
			_build_ring_group(5, 100.0)
		270:
			_check_group_crowd(5, 60.0, 180.0, 40.0,
				"B1 五敌群体：")
		275:
			_teardown()
			_advance()


# ---------- B2：10 敌群体碰撞 ----------

func _tick_group_ten() -> void:
	match _stage_frame:
		5:
			_build_ring_group(10, 120.0)
		330:
			_check_group_crowd(10, 80.0, 220.0, 60.0,
				"B2 十敌群体：")
		335:
			_teardown()
			_advance()


## 群体断言：任意两敌不重叠、全员聚集到玩家附近、无异常弹飞。
func _check_group_crowd(count: int, near_limit: float,
		fly_limit: float, centroid_limit: float, label: String) -> void:
	var min_pair := INF
	var max_player_dist := 0.0
	var centroid := Vector2.ZERO
	for i: int in range(count):
		var pos_i := _enemies[i].global_position
		centroid += pos_i
		max_player_dist = maxf(max_player_dist, pos_i.distance_to(_player.global_position))
		for j: int in range(i + 1, count):
			min_pair = minf(min_pair, pos_i.distance_to(_enemies[j].global_position))
	centroid /= float(count)
	var centroid_dist := centroid.distance_to(_player.global_position)
	if min_pair >= 8.0:
		_pass(label + "任意两敌中心距离 ≥ 8.0 px（最小 %.2f，半径和 10-容差 2）" % min_pair)
	else:
		_fail(label + "存在重叠敌对：最小距离 %.2f < 8.0" % min_pair)
	if max_player_dist <= near_limit:
		_pass(label + "全员聚集：最远敌距玩家 %.1f ≤ %.0f px（追逐有效无卡死）" % [
			max_player_dist, near_limit,
		])
	else:
		_fail(label + "有敌人未聚集：最远 %.1f > %.0f" % [max_player_dist, near_limit])
	if max_player_dist <= fly_limit:
		_pass(label + "无异常弹飞：最远位移 %.1f ≤ %.0f px（无磁铁式互斥）" % [
			max_player_dist, fly_limit,
		])
	else:
		_fail(label + "疑似弹飞：最远 %.1f > %.0f" % [max_player_dist, fly_limit])
	if centroid_dist <= centroid_limit:
		_pass(label + "群体质心距玩家 %.1f ≤ %.0f px（自然拥挤成群）" % [
			centroid_dist, centroid_limit,
		])
	else:
		_fail(label + "质心异常：%.1f > %.0f" % [centroid_dist, centroid_limit])


# ---------- C2：玩家穿过敌人身体 ----------

func _tick_player_pass() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			# 敌人静止站在玩家移动路径正中（target=null 不追逐）。
			_a_start = _player.global_position + Vector2(40, 0)
			_enemies.append(_spawn_static_slug(_a_start))
		6:
			Input.action_press("operator_move_right")
		36:
			Input.action_release("operator_move_right")
		40:
			# 基础移速 120：30 帧理论位移 60px。
			var moved := _player.global_position.x - 640.0
			var blocker_x := _enemies[0].global_position.x
			if moved > 50.0 and _player.global_position.x > blocker_x + 10.0:
				_pass("C2 玩家穿过敌人身体：位移 %.1f px，越过静止敌（mask=1 不检测敌层）" % moved)
			else:
				_fail("C2 玩家被敌人阻挡：位移 %.1f，玩家 x=%.1f 敌 x=%.1f" % [
					moved, _player.global_position.x, blocker_x,
				])
			if _enemies[0].global_position.distance_to(_a_start) < 0.01:
				_pass("C2 静止敌人未被玩家推动（位置保持原位）")
			else:
				_fail("C2 敌人被推动：偏移 %.2f px" % _enemies[0].global_position.distance_to(_a_start))
		45:
			_teardown()
			_advance()


# ---------- C3/C4：接触伤害 + 敌相撞不互伤 + 共享无敌窗 ----------
# C2 阶段玩家在 f16 左右接触静止敌掉血一次（HP 95，无敌窗 0.7s 至 f58）；
# 本阶段两只敌人 ±8px 同时贴身：仅首发伤害生效（第二敌被无敌窗拦截），
# 敌人之间碰撞不产生任何伤害。

func _tick_contact_rules() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(8, 0)))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(-8, 0)))
		130:
			var hp := _player.get_current_hp()
			# 两敌同时贴身 125 帧：首触 f7 + 周期 f55/f103 = 3 次伤害各 5 点
			# （0.8s 周期 × 0.7s 无敌窗限流）。若无敌窗失效（两敌独立叠加）
			# 则每次周期都会双倍扣血 → HP 80。85 证明共享无敌窗正常。
			if absf(hp - 85.0) < 0.01:
				_pass("C4 多敌接触共享无敌窗：两敌同时贴身 125 帧恰 3 次伤害（100→85，无双倍叠加）")
			else:
				_fail("C4 无敌窗限流异常：HP=%.1f（预期 85=3×5；80 则说明叠加失效）" % hp)
			var both_full := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 30.0) > 0.01:
					both_full = false
			if both_full:
				_pass("C3 敌人相撞/贴身互不伤害：两敌均满血 30（ContactArea 只检测玩家）")
			else:
				_fail("C3 敌人间出现伤害：存在非满血敌人")
		135:
			_teardown()
			_advance()


# ---------- D1：敌人不能穿墙 ----------

func _tick_wall_block() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_build_wall(Vector2(600, 360))
			# 敌人在墙左侧，追逐墙右侧的玩家 → 被墙阻挡。
			_enemies.append(_spawn_chase_slug(Vector2(560, 360)))
		130:
			var blocker_x := _enemies[0].global_position.x
			if blocker_x < 595.0 and blocker_x > 550.0:
				_pass("D1 敌人不能穿墙：追逐被墙阻挡（x=%.1f，墙内沿 592）" % blocker_x)
			else:
				_fail("D1 穿墙或卡死异常：敌 x=%.1f" % blocker_x)
		135:
			_teardown()
			_advance()


# ---------- D2-D4：生成间距检查 / 重试耗尽 / 上限 ----------

func _tick_spawn_checks() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_container = EnemyContainer.new()
			root.add_child(_container)
			_spawner = EnemySpawner.new()
			# 代码构建的生成器需手动注入生成内容（主场景由 tscn 注入）。
			_spawner.enemy_scene = _slug_scene
			_spawner.enemy_data = _enemy_data
			root.add_child(_spawner)
			_spawner.initialize(_player, _container, Rect2(Vector2.ZERO, Vector2(1280, 720)))
		10:
			# D2：间距检查函数——敌人在玩家右侧 100px 处（挂入容器）。
			_make_slug(_player.global_position + Vector2(100, 0), null, _container)
			var near_point := _player.global_position + Vector2(111.9, 0)
			var far_point := _player.global_position + Vector2(130.0, 0)
			var overlap_point := _player.global_position + Vector2(94.0, 0)
			if not _spawner._position_clear_of_enemies(near_point):
				_pass("D2 间距检查拒绝：候选点距敌 11.9 < 12（MIN_SPAWN_SEPARATION）")
			else:
				_fail("D2 间距检查未拒绝近点")
			if not _spawner._position_clear_of_enemies(overlap_point):
				_pass("D2 间距检查拒绝：候选点距敌 6 px（严重重叠）")
			else:
				_fail("D2 间距检查未拒绝重叠点")
			if _spawner._position_clear_of_enemies(far_point):
				_pass("D2 间距检查放行：候选点距敌 30 px ≥ 12")
			else:
				_fail("D2 间距检查误拒远点")
			# 清理单测敌人，保持主容器计数纯净。
			for child: Node in _container.get_children():
				child.free()
		15:
			# D3：safe_radius 覆盖整个生成环 → 8 次采样全部被拒 → 安全跳过。
			_spawner.spawn_min_distance = 60.0
			_spawner.spawn_max_distance = 80.0
			_spawner.safe_radius = 180.0
			var spawned := _spawner.try_spawn_one()
			if not spawned and _container.get_enemy_count() == 0:
				_pass("D3 重试耗尽安全跳过：全环被拒 → 不生成、存活计数不变（0）")
			else:
				_fail("D3 生成回退异常：spawned=%s count=%d" % [
					str(spawned), _container.get_enemy_count(),
				])
		20:
			# D4：正常参数生成 8 只（max_alive=8），第 9 只被上限拒绝；
			# 生成点两两间距 ≥ 12（生成器内部逐只检查既有敌）。
			_spawner.spawn_min_distance = 260.0
			_spawner.spawn_max_distance = 340.0
			_spawner.safe_radius = 180.0
			_spawner.max_alive = 8
			var success := 0
			for _i: int in range(9):
				if _spawner.try_spawn_one():
					success += 1
			if success == 8 and _container.get_enemy_count() == 8:
				_pass("D4 max_alive 上限：第 9 次生成被拒（8/8 成功，计数权威在容器）")
			else:
				_fail("D4 上限异常：成功 %d count=%d" % [
					success, _container.get_enemy_count(),
				])
			var positions: Array[Vector2] = []
			for child: Node in _container.get_children():
				positions.append((child as Enemy).global_position)
			var min_pair := INF
			for i: int in range(positions.size()):
				for j: int in range(i + 1, positions.size()):
					min_pair = minf(min_pair, positions[i].distance_to(positions[j]))
			if positions.size() == 8 and min_pair >= 11.99:
				_pass("D4 生成间距：8 只生成点两两距离 ≥ 12（最小 %.2f）" % min_pair)
			else:
				_fail("D4 生成点异常：数量 %d 最小间距 %.2f" % [positions.size(), min_pair])
		25:
			_advance()


# ---------- D5/D6：死亡同帧注销 + 尸体碰撞层关闭 ----------

func _tick_death_chain() -> void:
	match _stage_frame:
		5:
			var children := _container.get_children()
			var victim := children[children.size() - 1] as Enemy
			_died_count = 0
			victim.died.connect(func(_enemy: Enemy) -> void: _died_count += 1)
			victim.die()
			if _container.get_enemy_count() == 7 and _died_count == 1:
				_pass("D5 死亡同帧注销：8→7（died 恰好 1 次，尸体不占存活名额）")
			else:
				_fail("D5 注销异常：count=%d died=%d" % [
					_container.get_enemy_count(), _died_count,
				])
		8:
			var victim := _find_dead_enemy()
			if victim != null and victim.collision_layer == 0:
				_pass("D6 尸体碰撞层已关闭：死亡动画中不再阻挡活敌人（deferred layer=0）")
			else:
				_fail("D6 尸体碰撞层异常")
		12:
			_teardown()
			_advance()


func _find_dead_enemy() -> Enemy:
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.is_dead():
			return enemy
	return null


# ---------- E1/E2：暂停冻结与恢复追逐 ----------

func _tick_pause_resume() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_chase_slug(_player.global_position + Vector2(-60, 0)))
			_enemies.append(_spawn_chase_slug(_player.global_position + Vector2(60, 0)))
		30:
			for enemy: Enemy in _enemies:
				enemy.set_ai_enabled(false)
			_pause_pos_a = _enemies[0].global_position
			_pause_pos_b = _enemies[1].global_position
		60:
			var drift_a := _enemies[0].global_position.distance_to(_pause_pos_a)
			var drift_b := _enemies[1].global_position.distance_to(_pause_pos_b)
			if drift_a < 0.01 and drift_b < 0.01:
				_pass("E1 暂停冻结：30 帧内两敌位置零漂移（AI 停止则碰撞也不再推动）")
			else:
				_fail("E1 暂停期位置漂移：A=%.3f B=%.3f" % [drift_a, drift_b])
		65:
			for enemy: Enemy in _enemies:
				enemy.set_ai_enabled(true)
			var near_before := minf(
				_pause_pos_a.distance_to(_player.global_position),
				_pause_pos_b.distance_to(_player.global_position))
			_pause_pos_a = _enemies[0].global_position
			_pause_pos_b = _enemies[1].global_position
		125:
			var near_after := minf(
				_enemies[0].global_position.distance_to(_player.global_position),
				_enemies[1].global_position.distance_to(_player.global_position))
			if near_after < 40.0:
				_pass("E2 恢复追逐：敌群继续逼近玩家（最近 %.1f px）" % near_after)
			else:
				_fail("E2 恢复后未追逐：最近 %.1f px" % near_after)
		130:
			_teardown()
			_advance()


# ---------- E3：扇形多目标回归 ----------

func _tick_sector_regression() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			# 本阶段为攻击回归验证：恢复基础攻击力（其他阶段已禁用）。
			_player.get_runtime_stats().attack_damage = 20.0
			_player.get_runtime_stats().attack_interval = 0.5
			# 三敌正前静止（target=null）→ 扇形一次全命中。
			for offset: Vector2 in [Vector2(25, 0), Vector2(33, 0), Vector2(41, 0)]:
				_enemies.append(_spawn_static_slug(_player.global_position + offset))
		14:
			var all_hit := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 10.0) > 0.01:
					all_hit = false
			if all_hit:
				_pass("E3 扇形多目标回归：一次突刺命中正前三敌（30→10，碰撞改动不影响判定）")
			else:
				_fail("E3 扇形命中异常")
		18:
			_teardown()
			_advance()


# ---------- E4：死亡结算与经验拾取 ----------

func _tick_loot_chain() -> void:
	match _stage_frame:
		5:
			_load_resources()
			_build_player(Vector2(640, 360))
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(30, 0)))
			_died_count = 0
			_enemies[0].died.connect(func(_enemy: Enemy) -> void: _died_count += 1)
		7:
			_enemies[0].die()
		10:
			if _died_count == 1 and _enemies[0].is_dead():
				_pass("E4 死亡结算正常：died 恰好 1 次")
			else:
				_fail("E4 死亡结算异常：died=%d" % _died_count)
			var orb := _orb_scene.instantiate() as ExperienceOrb
			orb.setup(1)
			root.add_child(orb)
			orb.global_position = _player.global_position + Vector2(20, 0)
			if orb.try_collect(_player) \
					and _player.get_experience_manager().current_experience == 1:
				_pass("E4 经验拾取正常：orb.try_collect → 经验 +1（拾取链不受碰撞改动影响）")
			else:
				_fail("E4 经验拾取异常：exp=%d" % [
					_player.get_experience_manager().current_experience,
				])
			orb.queue_free()
		15:
			_stage = Stage.DONE
			_finish()


# ---------- 夹具与断言辅助 ----------

func _load_resources() -> void:
	_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	if _data == null or _slug_scene == null or _enemy_data == null or _orb_scene == null:
		_fail("夹具资源加载失败")
		_stage = Stage.DONE
		_finish()


## 构建玩家夹具。碰撞测试默认禁用自动攻击（attack_damage=0）：
## 追逐敌人聚到玩家身边后不被突刺打死，避免死亡 queue_free 污染断言；
## 需要攻击回归的阶段（E3）显式恢复 attack_damage。
func _build_player(position: Vector2, disable_attack: bool = true) -> void:
	var scene := load("res://scenes/actors/operator_player.tscn") as PackedScene
	_player = scene.instantiate() as OperatorPlayer
	_player.initialize(_data)
	root.add_child(_player)
	_player.global_position = position
	if disable_attack:
		_player.get_runtime_stats().attack_damage = 0.0


## 生成 n 只均匀分布在玩家周围环上的追逐敌人（群体夹具）。
func _build_ring_group(count: int, radius: float) -> void:
	_load_resources()
	_build_player(Vector2(640, 360))
	for i: int in range(count):
		var angle := TAU * float(i) / float(count)
		var pos := _player.global_position + Vector2.from_angle(angle) * radius
		_enemies.append(_spawn_chase_slug(pos))


func _build_wall(position: Vector2) -> void:
	_wall = StaticBody2D.new()
	_wall.collision_layer = 1
	_wall.collision_mask = 0
	var shape_node := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = Vector2(8, 160)
	shape_node.shape = shape
	_wall.add_child(shape_node)
	root.add_child(_wall)
	_wall.global_position = position


func _spawn_chase_slug(position: Vector2) -> Enemy:
	return _make_slug(position, _player)


func _spawn_static_slug(position: Vector2) -> Enemy:
	return _make_slug(position, null)


## 生成敌人。parent 可指定挂载节点（默认 root）：
## 挂 EnemyContainer 时不要再经 _spawn_*（避免双重 add_child 报错）。
func _make_slug(position: Vector2, target: Node2D, parent: Node = root) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, target)
	parent.add_child(enemy)
	enemy.global_position = position
	return enemy


func _teardown() -> void:
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			enemy.free()
	_enemies.clear()
	if _wall != null and is_instance_valid(_wall):
		_wall.free()
	_wall = null
	if _container != null and is_instance_valid(_container):
		_container.free()
	_container = null
	if _spawner != null and is_instance_valid(_spawner):
		_spawner.free()
	_spawner = null


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


func _pass(message: String) -> void:
	print("[P2C2P][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2P][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2P] 全部通过")
	else:
		printerr("[P2C2P] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
