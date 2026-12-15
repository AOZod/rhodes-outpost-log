extends SceneTree
## P2-C2.1 方向性多目标扇形攻击冒烟测试（X 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_sector.gd
##
## 夹具：每阶段独立重建玩家（400,300）+ 静止敌人（target=null 不追逐
## 不接触），攻击间隔调为 0.5s 获得确定性时序（30 帧周期）。
## 帧位：f5 建夹具 → f6 发起 → f11 突刺到位命中 → f14 检查 → f18 拆夹具。
##
## 覆盖（对应任务书验收项）：
## T1 正前方一个敌人受一次伤害
## T2 正前方两个敌人同时受伤
## T3 正前方三个敌人同时受伤
## T4 同一次突刺每个敌人只受一次伤害（HP 恰好 -20，无二次结算）
## T5 所有被命中敌人使用完整攻击伤害
## T6 升级攻击力后所有敌人使用新伤害
## D1 身后敌人不受伤 / D2 扇形外敌人不受伤 / D3 超出攻击距离不受伤
## D4a/D4b 扇形边界命中（圆心在扇区内 / 碰撞体搭径向边）
## D4c 边界外碰撞体够不到 → 不命中（无固定大容差）
## D5a/D5b 攻击距离升级后更远敌人可被命中
## D6 锁定方向突刺中途不改变（更近的侧向敌人出现不转向）
## S1 锁定目标命中前死亡，区域内其他敌人仍受伤
## S2 锁定目标离开区域，其他有效目标仍受伤
## S3 区域内没有敌人时正常挥空
## S4 目标死亡后不重复结算（died 恰好 1 次）
## S5 暂停时攻击取消与冻结 / S7 恢复战斗后攻击正确
## S8 自动攻击冷却间隔恰为 attack_interval（30 帧 @0.5s）
## S6 玩家死亡后不能继续伤害敌人（行动失败复用同一行动开关，S5 已覆盖）

enum Stage {
	SINGLE, ## T1：单敌命中。
	DOUBLE, ## T2：双敌同伤。
	TRIPLE, ## T3/T4/T5：三敌同伤 + 单次结算 + 完整伤害。
	UPGRADE_DAMAGE, ## T6：升级伤害后全体新伤害。
	DIRECTION_EXCLUDE, ## D1/D2/D3：身后/扇形外/超距不受伤。
	BOUNDARY_HIT, ## D4a/D4b：边界命中侧。
	BOUNDARY_MISS, ## D4c：边界不命中侧。
	RANGE_UPGRADE, ## D5：攻击距离升级扩展命中。
	DIRECTION_LOCK, ## D6：方向锁定。
	TARGET_DIED, ## S1/S4：锁定目标死亡、其他仍受伤、无重复结算。
	TARGET_LEFT, ## S2：锁定目标离开、其他仍受伤。
	SECTOR_EMPTY, ## S3：区域内无敌人挥空。
	PAUSE_RESUME, ## S5/S7/S8：暂停取消、恢复攻击、冷却间隔。
	PLAYER_DEAD, ## S6：玩家死亡不伤害敌人。
	DONE, ## 结束。
}

## attack_started 观察回调模式（一次性处置后回 NONE）。
enum Mode { NONE, KILL_TARGET, LEAVE_TARGET, SPAWN_NEAR_SIDE, PAUSE_ON_ATTACK }

var _frame: int = 0
var _fail_count: int = 0
var _stage: Stage = Stage.SINGLE
var _stage_frame: int = 0

var _player: OperatorPlayer
var _data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _enemies: Array[Enemy] = []

var _mode: Mode = Mode.NONE
var _attack_count: int = 0
var _attack_frames: Array[int] = []
## 突刺发起时记录的瞄准角（方向锁定断言用）。
var _locked_angle: float = 0.0
## 锁定目标死亡信号计数（S4 不重复结算断言用）。
var _died_count: int = 0


func _initialize() -> void:
	print("[P2C2X] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.SINGLE: _tick_single()
		Stage.DOUBLE: _tick_double()
		Stage.TRIPLE: _tick_triple()
		Stage.UPGRADE_DAMAGE: _tick_upgrade_damage()
		Stage.DIRECTION_EXCLUDE: _tick_direction_exclude()
		Stage.BOUNDARY_HIT: _tick_boundary_hit()
		Stage.BOUNDARY_MISS: _tick_boundary_miss()
		Stage.RANGE_UPGRADE: _tick_range_upgrade()
		Stage.DIRECTION_LOCK: _tick_direction_lock()
		Stage.TARGET_DIED: _tick_target_died()
		Stage.TARGET_LEFT: _tick_target_left()
		Stage.SECTOR_EMPTY: _tick_sector_empty()
		Stage.PAUSE_RESUME: _tick_pause_resume()
		Stage.PLAYER_DEAD: _tick_player_dead()
		Stage.DONE:
			pass


# ---------- 阶段 T1：正前方一个敌人受一次伤害 ----------

func _tick_single() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0)])
		14:
			_expect_hp(_enemies[0], 10.0, "T1 正前方单敌命中一次：30→10（完整伤害 20）")
		18:
			_advance()


# ---------- 阶段 T2：正前方两个敌人同时受伤 ----------

func _tick_double() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0), Vector2(40, 0)])
		14:
			_expect_hp(_enemies[0], 10.0, "T2 双敌同伤：近敌 30→10")
			_expect_hp(_enemies[1], 10.0, "T2 双敌同伤：远敌(40px) 30→10")
		18:
			_advance()


# ---------- 阶段 T3/T4/T5：三敌同伤 + 单次结算 + 完整伤害 ----------

func _tick_triple() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(25, 0), Vector2(35, 0), Vector2(43, 0)])
		14:
			_expect_hp(_enemies[0], 10.0, "T3 三敌同伤：敌1(25px) 30→10")
			_expect_hp(_enemies[1], 10.0, "T3 三敌同伤：敌2(35px) 30→10")
			_expect_hp(_enemies[2], 10.0, "T3 三敌同伤：敌3(43px) 30→10")
			var all_alive := true
			for enemy: Enemy in _enemies:
				if enemy.is_dead() or absf(enemy.get_current_hp() - 10.0) > 0.01:
					all_alive = false
			if all_alive:
				_pass("T4/T5 单次结算与完整伤害：三敌各恰好 -20（30→10 存活，无二次结算）")
			else:
				_fail("T4/T5 结算异常：存在二次伤害或伤害缺失")
		18:
			_advance()


# ---------- 阶段 T6：升级攻击力后所有敌人使用新伤害 ----------

func _tick_upgrade_damage() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0), Vector2(40, 0)])
			_player.get_runtime_stats().apply_upgrade(
				UpgradeData.EffectType.ATTACK_DAMAGE, 5.0)
		14:
			_expect_hp(_enemies[0], 5.0, "T6 升级后新伤害：敌1 30→5（20+5=25）")
			_expect_hp(_enemies[1], 5.0, "T6 升级后新伤害：敌2 30→5")
		18:
			_advance()


# ---------- 阶段 D1/D2/D3：身后/扇形外/超距不受伤 ----------

func _tick_direction_exclude() -> void:
	match _stage_frame:
		5:
			_build_fixture([
				Vector2(30, 0), Vector2(-30, 0), Vector2(0, 40), Vector2(70, 0),
			])
		14:
			_expect_hp(_enemies[0], 10.0, "方向基线：正前敌(30px)命中 30→10")
			_expect_hp(_enemies[1], 30.0, "D1 身后敌人不受伤：-30px 满血")
			_expect_hp(_enemies[2], 30.0, "D2 扇形外敌人不受伤：侧向(0,40) 90° 满血")
			_expect_hp(_enemies[3], 30.0, "D3 超出攻击距离不受伤：70px 满血（碰撞体够不到弧）")
		18:
			_advance()


# ---------- 阶段 D4a/D4b：扇形边界命中侧 ----------
# P2-C2.2 适配：敌人间碰撞启用后重叠 spawn 会被物理分离推出判定区，
# 边界敌改放另一侧 -34°（与 25° 敌相距 39px，无重叠），断言本体不变：
# 碰撞体与径向边相交 → 命中。

func _tick_boundary_hit() -> void:
	match _stage_frame:
		5:
			_build_fixture([
				Vector2(30, 0),
				Vector2.from_angle(deg_to_rad(25.0)) * 40.0,
				Vector2.from_angle(deg_to_rad(-34.0)) * 42.0,
			])
		14:
			_expect_hp(_enemies[0], 10.0, "D4 基线：正前敌(30px)命中")
			_expect_hp(_enemies[1], 10.0, "D4a 边界命中：25°/40px 圆心在扇区角内（25°<30°）")
			_expect_hp(_enemies[2], 10.0, "D4b 边界命中：-34°/42px 碰撞体与径向边相交（距边约2.9px < 半径5）")
		18:
			_advance()


# ---------- 阶段 D4c：扇形边界不命中侧 ----------

func _tick_boundary_miss() -> void:
	match _stage_frame:
		5:
			_build_fixture([
				Vector2(30, 0),
				Vector2.from_angle(deg_to_rad(40.0)) * 40.0,
				Vector2.from_angle(deg_to_rad(60.0)) * 35.0,
			])
		14:
			_expect_hp(_enemies[0], 10.0, "D4 基线：正前敌(30px)命中")
			_expect_hp(_enemies[1], 30.0, "D4c 边界外不命中：40°/40px 碰撞体够不到径向边与弧（无固定容差）")
			_expect_hp(_enemies[2], 30.0, "D4c 边界外不命中：60°/35px 圆整体在半径圆内碰不到弧")
		18:
			_advance()


# ---------- 阶段 D5：攻击距离升级后更远敌人被命中 ----------
# 索敌按敌人中心点距离 ≤ attack_range 判定：敌人放 46px——
# 升级前 46 > 44 索敌不到（零攻击），升级后 46 ≤ 48 索敌成功并命中。

func _tick_range_upgrade() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(46, 0)])
		46:
			if absf(_enemies[0].get_current_hp() - 30.0) < 0.01 and _attack_count == 0:
				_pass("D5a 升级前：46px 敌超出攻击距离 44，无索敌无攻击（41 帧满血）")
			else:
				_fail("D5a 升级前异常：HP=%.1f 攻击数=%d" % [
					_enemies[0].get_current_hp(), _attack_count,
				])
		47:
			_player.get_runtime_stats().apply_upgrade(
				UpgradeData.EffectType.ATTACK_RANGE, 4.0)
		56:
			_expect_hp(_enemies[0], 10.0, "D5b 升级后：攻击距离 48，46px 敌进入索敌与扇形 → 命中 30→10")
		60:
			_advance()


# ---------- 阶段 D6：锁定方向突刺中途不改变 ----------

func _tick_direction_lock() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0)])
			_mode = Mode.SPAWN_NEAR_SIDE
		14:
			_expect_hp(_enemies[0], 10.0, "D6 锁定方向基线：正前敌(30px)命中")
			# 敌人引用追加在 _enemies 末尾（attack_started 时生成）。
			var near_side := _enemies[_enemies.size() - 1]
			_expect_hp(near_side, 30.0, "D6 方向锁定：突刺中途出现更近侧向敌(12px/90°)不被命中")
			var aim_rotation: float = _player.get_auto_attack().get_node("Aim").rotation
			if absf(aim_rotation) < 0.001 and absf(_locked_angle) < 0.001 \
					and is_equal_approx(aim_rotation, _locked_angle):
				_pass("D6 方向锁定：瞄准角保持发起时锁定值 0（+X），未转向更近敌人")
			else:
				_fail("D6 方向偏移：Aim=%.3f 锁定=%.3f" % [aim_rotation, _locked_angle])
		18:
			_advance()


# ---------- 阶段 S1/S4：锁定目标命中前死亡 ----------

func _tick_target_died() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0), Vector2(38, 0)])
			_mode = Mode.KILL_TARGET
			_enemies[0].died.connect(func(_enemy: Enemy) -> void: _died_count += 1)
		14:
			_expect_hp(_enemies[1], 10.0, "S1 锁定目标死亡后其他敌人仍受伤：38px 敌 30→10")
			if _enemies[0].is_dead():
				_pass("S1 锁定目标已死亡（attack_started 处置 die()）")
			else:
				_fail("S1 锁定目标未死亡：HP=%.1f" % _enemies[0].get_current_hp())
			if _died_count == 1:
				_pass("S4 死亡后不重复结算：died 恰好 1 次（死亡目标被命中判定过滤）")
			else:
				_fail("S4 死亡信号异常：%d（预期 1）" % _died_count)
		18:
			_advance()


# ---------- 阶段 S2：锁定目标离开区域 ----------

func _tick_target_left() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0), Vector2(38, 0)])
			_mode = Mode.LEAVE_TARGET
		14:
			_expect_hp(_enemies[1], 10.0, "S2 锁定目标离开后其他敌人仍受伤：38px 敌 30→10")
			if absf(_enemies[0].get_current_hp() - 30.0) < 0.01:
				_pass("S2 离开区域的锁定目标不受伤：满血 30（已挪至 300px）")
			else:
				_fail("S2 离开目标受伤：HP=%.1f" % _enemies[0].get_current_hp())
		18:
			_advance()


# ---------- 阶段 S3：区域内没有敌人时正常挥空 ----------

func _tick_sector_empty() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0)])
			_mode = Mode.LEAVE_TARGET
		14:
			if absf(_enemies[0].get_current_hp() - 30.0) < 0.01:
				_pass("S3 区域内无敌人正常挥空：敌人满血 30（已挪出区域）")
			else:
				_fail("S3 挥空异常：HP=%.1f" % _enemies[0].get_current_hp())
			if _attack_count == 1:
				_pass("S3 突刺正常发起（攻击发生但结算为空）")
			else:
				_fail("S3 攻击计数异常：%d（预期 1）" % _attack_count)
		18:
			_advance()


# ---------- 阶段 S5/S7/S8：暂停取消、恢复攻击、冷却间隔 ----------

func _tick_pause_resume() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0)])
		35:
			_mode = Mode.PAUSE_ON_ATTACK
		40:
			var attack := _player.get_auto_attack()
			if not attack.is_enabled():
				_pass("S5a 暂停后攻击组件冻结（is_enabled=false）")
			else:
				_fail("S5a 攻击组件未冻结")
			if not attack.is_thrust_active():
				_pass("S5a 暂停取消进行中的突刺（状态机即时复位）")
			else:
				_fail("S5a 暂停后突刺仍在进行")
			var spear := attack.get_node("Aim/SpearFx") as Sprite2D
			if not spear.visible:
				_pass("S5a 长枪特效随取消隐藏")
			else:
				_fail("S5a 长枪特效未隐藏")
			_expect_hp(_enemies[0], 10.0, "S5a 被取消的突刺未结算：HP 保持 10（命中1 结果）")
		70:
			if _attack_count == 2:
				_pass("S5b 暂停期零攻击：35 帧无新突刺（冷却与索敌冻结）")
			else:
				_fail("S5b 暂停期仍攻击：%d（预期 2）" % _attack_count)
			_expect_hp(_enemies[0], 10.0, "S5b 暂停期敌人无新伤害")
			if _attack_frames.size() == 2 \
					and _attack_frames[1] - _attack_frames[0] == 30:
				_pass("S8 冷却间隔：两次攻击起始帧差 %d = 0.5s × 60 帧（attack_interval）" % [
					_attack_frames[1] - _attack_frames[0],
				])
			else:
				_fail("S8 冷却间隔异常：%s（预期帧差 30）" % str(_attack_frames))
		75:
			_player.set_actions_enabled(true)
		114:
			if _enemies[0].is_dead():
				_pass("S7 恢复行动后攻击正确：冻结的冷却继续递减，攻击3 命中击杀（10-20→0）")
			else:
				_fail("S7 恢复后攻击异常：HP=%.1f（预期死亡）" % _enemies[0].get_current_hp())
			if _attack_count == 3:
				_pass("S7 恢复后攻击计数 = 3（攻击3 正常发起）")
			else:
				_fail("S7 恢复后攻击计数异常：%d（预期 3）" % _attack_count)
		118:
			_advance()


# ---------- 阶段 S6：玩家死亡后不能伤害敌人 ----------
# 夹具建成当帧（f5）节点物理帧即会发起攻击：die() 必须在 f5 同 tick
# 内、夹具建成后立即调用，死亡状态才能拦住首发。

func _tick_player_dead() -> void:
	match _stage_frame:
		5:
			_build_fixture([Vector2(30, 0)])
			_player.die()
		14:
			_expect_hp(_enemies[0], 30.0, "S6 玩家死亡后不伤害敌人：30px 敌满血（零攻击发起）")
			if _attack_count == 0:
				_pass("S6 死亡后零攻击：攻击组件在发起前被 is_dead 拦截")
			else:
				_fail("S6 死亡后仍攻击：%d 次" % _attack_count)
		18:
			_stage = Stage.DONE
			_finish()


# ---------- 夹具与断言辅助 ----------

func _build_fixture(enemy_offsets: Array[Vector2]) -> void:
	_teardown()
	if _data == null:
		_data = load("res://data/operators/fang.tres") as OperatorData
		_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
		_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
		if _data == null or _slug_scene == null or _enemy_data == null:
			_fail("夹具资源加载失败")
			_stage = Stage.DONE
			_finish()
			return
	var scene := load("res://scenes/actors/operator_player.tscn") as PackedScene
	_player = scene.instantiate() as OperatorPlayer
	if _player == null:
		_fail("玩家实例化失败")
		_stage = Stage.DONE
		_finish()
		return
	_player.initialize(_data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 300)
	_player.get_runtime_stats().attack_interval = 0.5
	for offset: Vector2 in enemy_offsets:
		_enemies.append(_spawn_static_slug(_player.global_position + offset))
	_attack_count = 0
	_attack_frames.clear()
	_locked_angle = 0.0
	_died_count = 0
	_mode = Mode.NONE
	_player.get_auto_attack().attack_started.connect(_on_attack_started)


func _teardown() -> void:
	if _player != null and is_instance_valid(_player):
		_player.free()
	_player = null
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			enemy.free()
	_enemies.clear()


func _spawn_static_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## attack_started 观察回调：记录攻击帧与锁定方向，按当前模式一次性处置。
func _on_attack_started(target: Enemy) -> void:
	_attack_count += 1
	_attack_frames.append(_frame)
	_locked_angle = _player.get_auto_attack().get_node("Aim").rotation
	match _mode:
		Mode.KILL_TARGET:
			target.die()
			_mode = Mode.NONE
		Mode.LEAVE_TARGET:
			target.global_position = _player.global_position + Vector2(300, 0)
			_mode = Mode.NONE
		Mode.SPAWN_NEAR_SIDE:
			_enemies.append(_spawn_static_slug(_player.global_position + Vector2(0, 12)))
			_mode = Mode.NONE
		Mode.PAUSE_ON_ATTACK:
			_player.set_actions_enabled(false)
			_mode = Mode.NONE
		_:
			pass


func _expect_hp(enemy: Enemy, expected: float, label: String) -> void:
	if enemy == null or not is_instance_valid(enemy):
		_fail(label + "：敌人引用失效")
		return
	if absf(enemy.get_current_hp() - expected) < 0.01:
		_pass(label)
	else:
		_fail(label + "：HP=%.1f（预期 %.1f）" % [enemy.get_current_hp(), expected])


func _advance() -> void:
	_stage += 1
	_stage_frame = 0


func _pass(message: String) -> void:
	print("[P2C2X][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2X][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2X] 全部通过")
	else:
		printerr("[P2C2X] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
