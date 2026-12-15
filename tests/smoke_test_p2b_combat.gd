extends SceneTree
## P2-B 战斗冒烟测试：自动攻击（A 组）+ 玩家生命（B 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2b_combat.gd
##
## 夹具：独立构建玩家与静止敌人（target=null 不追逐、不接触），
## 攻击序列纯净不受追逐/接触伤害干扰；玩家生命测试在攻击测试之后复用同一夹具。
##
## P2-C2 适配：攻击距离 80→44（近战长枪校正），敌人站位相应内移；
## 命中判定移至突刺到位瞬间（首发 f6 发起、约 f11 命中），
## 两处检查帧相应后移（10→14、155→158），断言本体无任何删减。
## P2-C2.1 适配：攻击改为方向性扇形多目标后，原 B(40,0) 与 A 同在
## 正前方向、会被同一次扇形命中——移到侧向 (0,40)（40px、90° 方向，
## 仍在索敌范围但在首发扇形之外），"最近优先"断言语义保持不变，
## 断言本体依旧零删减；多目标同伤行为由 p2c2_sector 套件专项覆盖。
##
## 覆盖：
## A1 范围内自动攻击 / A2 范围外不受击 / A3 最近优先 / A4 攻击间隔 /
## A5 一次攻击一次伤害 / A6 无目标不攻击 / A7 死亡敌人不再被选为目标
## B8 接触区检测玩家 / B9-B10 接触伤害与防御公式 / B11 无敌时间 /
## B13 死亡信号单次 / B14 死亡后不能移动和攻击
## （B12 HUD 通知在 smoke_test_p2b_system.gd 主场景中验证）

var _frame: int = 0
var _fail_count: int = 0

var _player: OperatorPlayer
var _data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData

# 攻击测试敌人：A 近 30px（正前）、B 侧向 40px（<44 范围、扇形外）、
# C 超范围 60px（正前）。
var _enemy_a: Enemy
var _enemy_b: Enemy
var _enemy_c: Enemy

# 生命测试用。
var _died_signal_count: int = 0
var _player_death_position: Vector2


func _initialize() -> void:
	print("[P2BC] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_setup_fixture()
		14:
			_check_first_attack()
		45:
			_check_attack_cooldown()
		85:
			_check_enemy_a_dead()
		158:
			_check_target_switch()
		230:
			_check_enemy_b_dead()
		265:
			_check_no_target_no_attack()
			_setup_contact_fixture()
		282:
			_check_contact_damage()
		283:
			_check_invincibility()
		330:
			_check_damage_after_invincible()
		375:
			_check_death_signal_once()
			Input.action_press("operator_move_right")
			_setup_dead_attack_fixture()
		385:
			_check_dead_no_move()
		460:
			_check_dead_no_attack()
			Input.action_release("operator_move_right")
			_finish()


## 构建战斗夹具：玩家 + 三只静止敌人（target=null 不追逐）。
func _setup_fixture() -> void:
	_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _data == null or _slug_scene == null or _enemy_data == null:
		_fail("夹具资源加载失败")
		_finish()
		return
	_player = _load_player()
	if _player == null:
		_fail("玩家实例化失败")
		_finish()
		return
	_enemy_a = _spawn_static_slug(Vector2(30, 0))
	_enemy_b = _spawn_static_slug(Vector2(0, 40))
	_enemy_c = _spawn_static_slug(Vector2(60, 0))
	_pass("夹具就绪：玩家 + 静止敌人 A(正前30px)/B(侧向40px)/C(正前60px)")


func _load_player() -> OperatorPlayer:
	var scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	if scene == null:
		return null
	var player := scene.instantiate() as OperatorPlayer
	if player == null:
		return null
	player.initialize(_data)
	root.add_child(player)
	return player


## 生成一只静止敌人（不追逐任何目标）。
func _spawn_static_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## A1/A2/A3：首发命中范围内最近敌人 A；B 未被优先选中；C 超范围不受击。
func _check_first_attack() -> void:
	var hp_a := _enemy_a.get_current_hp()
	var hp_b := _enemy_b.get_current_hp()
	var hp_c := _enemy_c.get_current_hp()
	if absf(hp_a - 10.0) < 0.01:
		_pass("A1/A5 首发：最近敌人 A 30→10（一次攻击恰好一次伤害）")
	else:
		_fail("A1/A5 首发异常：A HP=%.1f（预期 10）" % hp_a)
	if absf(hp_b - 30.0) < 0.01:
		_pass("A3 最近优先：较远的 B 未先受击")
	else:
		_fail("A3 最近优先异常：B HP=%.1f" % hp_b)
	if absf(hp_c - 30.0) < 0.01:
		_pass("A2 范围外：100px 的 C 未受击")
	else:
		_fail("A2 范围外异常：C HP=%.1f" % hp_c)


## A4/A5：冷却期内（首发后 35 帧 < 72 帧间隔）不再产生第二次伤害。
func _check_attack_cooldown() -> void:
	var hp_a := _enemy_a.get_current_hp()
	if absf(hp_a - 10.0) < 0.01:
		_pass("A4/A5 攻击间隔：冷却期内无第二次伤害")
	else:
		_fail("A4/A5 攻击间隔异常：A HP=%.1f（预期仍 10）" % hp_a)


## A7：A 死亡后，下一个目标才是 B（此时 B 未受击）。
func _check_enemy_a_dead() -> void:
	if _enemy_a.is_dead():
		_pass("A7 敌人 A 被两次攻击击杀（20×2=30）")
	else:
		_fail("A7 敌人 A 未死亡：HP=%.1f" % _enemy_a.get_current_hp())
	if absf(_enemy_b.get_current_hp() - 30.0) < 0.01:
		_pass("A7 目标仍锁定顺序正确：A 死前 B 未受击")
	else:
		_fail("A7 顺序异常：B HP=%.1f" % _enemy_b.get_current_hp())


## A7 续：A 死亡后目标切换到 B。
func _check_target_switch() -> void:
	var hp_b := _enemy_b.get_current_hp()
	if absf(hp_b - 10.0) < 0.01:
		_pass("A7 死亡敌人被跳过：目标自动切换到 B（30→10）")
	else:
		_fail("A7 目标切换异常：B HP=%.1f（预期 10）" % hp_b)


func _check_enemy_b_dead() -> void:
	if _enemy_b.is_dead():
		_pass("A7 敌人 B 被击杀")
	else:
		_fail("A7 敌人 B 未死亡：HP=%.1f" % _enemy_b.get_current_hp())


## A6：A/B 均死后仅剩超范围的 C → 不产生任何新伤害。
func _check_no_target_no_attack() -> void:
	var hp_c := _enemy_c.get_current_hp()
	if absf(hp_c - 30.0) < 0.01:
		_pass("A6 无合适目标：C 保持 30 HP，未产生无效攻击")
	else:
		_fail("A6 无目标攻击异常：C HP=%.1f" % hp_c)


## B8/B9/B10：在玩家身边 8px 放静止敌人，ContactArea 应触发接触伤害。
## 6 点原始伤害经防御公式（defense=20）：6*100/120=5 → HP 100-5=95。
func _setup_contact_fixture() -> void:
	_spawn_static_slug(_player.global_position + Vector2(8, 0))


func _check_contact_damage() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("B8/B9/B10 接触伤害：6 点原始伤害经防御公式（防 20）实际扣 5 点 → 95")
	else:
		_fail("B8/B9/B10 接触伤害异常：HP=%.1f（预期 95）" % hp)


## B11：无敌期内再次伤害应被忽略。
func _check_invincibility() -> void:
	_player.take_damage(6.0)
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("B11 无敌时间：受击后立即再受伤被忽略")
	else:
		_fail("B11 无敌时间异常：HP=%.1f（预期仍 95）" % hp)


## B11 续：无敌结束后伤害恢复生效。100-5=90。
func _check_damage_after_invincible() -> void:
	_player.take_damage(6.0)
	var hp := _player.get_current_hp()
	if absf(hp - 90.0) < 0.01:
		_pass("B11 无敌结束：0.7 秒后伤害恢复生效 → 90")
	else:
		_fail("B11 无敌结束异常：HP=%.1f（预期 90）" % hp)


## B13：致命伤害只触发一次 died；重复伤害幂等。
## P2-C1 适配：接触伤害改为 0.8 秒周期模型后，贴身敌人的周期伤害
## 会在本帧附近开启新的无敌窗，take_damage(9999) 会被拦截；
## 改为 die() 直接触发（与 p2b_system 的做法一致），B13 断言本体不变。
func _check_death_signal_once() -> void:
	_died_signal_count = 0
	_player.died.connect(func() -> void: _died_signal_count += 1)
	_player.die()
	_player.take_damage(9999.0)
	if _player.is_dead() and _died_signal_count == 1:
		_pass("B13 死亡信号：恰好发出 1 次，重复伤害幂等")
	else:
		_fail("B13 死亡信号异常：is_dead=%s 次数=%d" % [
			str(_player.is_dead()), _died_signal_count,
		])
	_player_death_position = _player.global_position


## 在死亡玩家范围内（30px < 44）放一只静止敌人（若攻击未停将被命中）。
func _setup_dead_attack_fixture() -> void:
	_spawn_static_slug(_player.global_position + Vector2(30, 0))


## B14：死亡后输入不产生位移。
func _check_dead_no_move() -> void:
	var moved := (_player.global_position - _player_death_position).length()
	if moved < 0.5:
		_pass("B14 死亡后移动被禁止（位移 %.2f px）" % moved)
	else:
		_fail("B14 死亡后仍可移动：位移 %.2f px" % moved)


## B14 续：死亡后自动攻击停止——范围内敌人长时间不被攻击。
func _check_dead_no_attack() -> void:
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead():
			var hp := enemy.get_current_hp()
			if absf(hp - 30.0) < 0.01:
				_pass("B14 死亡后自动攻击停止：范围内敌人未被命中")
			else:
				_fail("B14 死亡后仍攻击：敌人 HP=%.1f" % hp)
			return


func _pass(message: String) -> void:
	print("[P2BC][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2BC][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2BC] 全部通过")
	else:
		printerr("[P2BC] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
