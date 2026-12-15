extends SceneTree
## P2-C1 集成冒烟测试：主场景全链路（HUD 组 C + 战斗回归组 D + 移动抽查）。
##
## 运行方式：
##   Godot --headless --path <项目根> -s res://tests/smoke_test_p2c1_integration.gd
##
## 夹具：完整 main.tscn（真实装配链：Spawner→died 转发→GameWorld 生成
## 经验物品→ExperienceContainer→玩家拾取→ExperienceManager→HUD）。
## 停用自动生成器（stop_spawning），用 try_spawn_one 手动投放敌人，
## 排除 2 秒定时器带来的随机干扰。
##
## 覆盖：
## C14 等级显示 / C15 经验数值 / C16 经验进度条 / C17 原有生命条 /
## C18 原有敌人数（含死亡即时递减）/ A1 敌人死亡生成经验物品（全链路）
## D20 接触伤害周期 0.8s（首触立即+周期第二跳+间隔内无伤害）/
## D21 无敌时间限制 / D22 多敌共享无敌 / D26 玩家死亡停止经验拾取 /
## D27 行动失败流程
## E28 芬移动抽查（完整回归由 phase1/p2a/p2b 套件承担）

var _frame: int = 0
var _fail_count: int = 0

var _player: OperatorPlayer
var _world: GameWorld
var _container: EnemyContainer
var _exp_container: Node2D
var _spawner: EnemySpawner
var _hud: GameHUD
var _exp_manager: ExperienceManager
var _slug_scene: PackedScene
var _enemy_data: EnemyData

var _move_start_position: Vector2
var _kill_orb: ExperienceOrb
var _contact_enemy_a: Enemy
var _contact_enemy_b: Enemy
var _hp_after_first_contact: float
var _exp_snapshot_dead: int = 0
var _orb_dead: ExperienceOrb


func _initialize() -> void:
	print("[P2CI] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		_fail("主场景 change_scene_to_file 失败，错误码 %d" % err)
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_setup_refs()
			if _fail_count > 0:
				_finish()
				return
			_check_initial_hud()
			_move_start_position = _player.global_position
			Input.action_press("operator_move_right")
		17:
			Input.action_release("operator_move_right")
			_check_movement()
		20:
			_spawn_far_enemy()
		25:
			_kill_far_enemy()
		30:
			_check_kill_chain()
			_teleport_orb_to_player()
		45:
			_check_hud_experience()
		50:
			_setup_contact_enemy_a()
		55:
			_check_first_contact_damage()
			_check_invincible_blocks_manual_damage()
		65:
			_check_no_damage_mid_interval()
		67:
			_setup_contact_enemy_b()
		75:
			_check_shared_invincibility()
		105:
			_check_periodic_second_hit()
		110:
			_exp_snapshot_dead = _exp_manager.current_experience
			_player.die()
		115:
			_check_action_failed_flow()
		118:
			_setup_dead_player_orb()
		150:
			_check_dead_no_pickup()
			_finish()


func _setup_refs() -> void:
	var main := current_scene
	if main == null:
		_fail("current_scene 为空")
		return
	_player = main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	_world = main.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	_container = main.get_node_or_null("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
	_exp_container = main.get_node_or_null("WorldRoot/GameWorld/ExperienceContainer") as Node2D
	_spawner = main.get_node_or_null("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
	_hud = main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if _player == null or _world == null or _container == null \
			or _exp_container == null or _spawner == null or _hud == null:
		_fail("主场景节点引用缺失：player=%s world=%s container=%s exp_container=%s spawner=%s hud=%s" % [
			str(_player != null), str(_world != null), str(_container != null),
			str(_exp_container != null), str(_spawner != null), str(_hud != null),
		])
		return
	_exp_manager = _player.get_experience_manager()
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _slug_scene == null or _enemy_data == null:
		_fail("敌人资源加载失败")
		return
	# 排除自然生成干扰：测试全程手动投放敌人。
	_spawner.stop_spawning()


## C14/C15/C16 初始状态：等级 1、经验 0/10、进度条 0；C17/C18 原有显示正常。
func _check_initial_hud() -> void:
	var level_label := _hud.get_node("%LevelLabel") as Label
	var exp_label := _hud.get_node("%ExperienceLabel") as Label
	var exp_bar := _hud.get_node("%ExperienceBar") as ProgressBar
	var health_label := _hud.get_node("%HealthLabel") as Label
	var enemy_label := _hud.get_node("%EnemyCountLabel") as Label
	if level_label.text == "等级：1":
		_pass("C14 初始等级显示：\"%s\"" % level_label.text)
	else:
		_fail("C14 初始等级异常：\"%s\"" % level_label.text)
	if exp_label.text == "经验：0/10":
		_pass("C15 初始经验显示：\"%s\"" % exp_label.text)
	else:
		_fail("C15 初始经验异常：\"%s\"" % exp_label.text)
	if absf(exp_bar.value - 0.0) < 0.01 and absf(exp_bar.max_value - 10.0) < 0.01:
		_pass("C16 初始经验进度条：value=%.0f max=%.0f" % [exp_bar.value, exp_bar.max_value])
	else:
		_fail("C16 进度条异常：value=%.1f max=%.1f" % [exp_bar.value, exp_bar.max_value])
	if health_label.text == "生命：100/100":
		_pass("C17 原有生命条初始显示正常：\"%s\"" % health_label.text)
	else:
		_fail("C17 生命条初始异常：\"%s\"" % health_label.text)
	if enemy_label.text == "当前敌人数量：0":
		_pass("C18 原有敌人数初始显示正常：\"%s\"" % enemy_label.text)
	else:
		_fail("C18 敌人数初始异常：\"%s\"" % enemy_label.text)


## E28：芬移动抽查（12 物理帧右移，速度 120 → 位移 > 20px）。
func _check_movement() -> void:
	var moved := _player.global_position.x - _move_start_position.x
	if moved > 20.0:
		_pass("E28 芬移动正常：右移 %.1f px（12 帧 @120 速）" % moved)
	else:
		_fail("E28 移动异常：dx=%.1f（预期 >20）" % moved)


## 投放一只经真实生成链的敌人（Spawner→容器计数），随后挪到远处。
func _spawn_far_enemy() -> void:
	if not _spawner.try_spawn_one():
		_fail("远距敌人投放失败（try_spawn_one 返回 false）")
		return
	if _container.get_enemy_count() != 1:
		_fail("敌人投放后计数异常：%d（预期 1）" % _container.get_enemy_count())
		return
	var enemy: Enemy = null
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead():
			enemy = e
	if enemy == null:
		_fail("投放后找不到存活敌人")
		return
	enemy.global_position = _player.global_position + Vector2(300, 0)
	_pass("远距敌人投放成功（真实 Spawner 链，计数=1）")


## 击杀远距敌人：验证死亡立即注销 + GameWorld 生成经验物品（A1 全链路）。
func _kill_far_enemy() -> void:
	var enemy: Enemy = null
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead():
			enemy = e
	if enemy == null:
		_fail("找不到待击杀敌人")
		return
	enemy.take_damage(99.0)
	if enemy.is_dead():
		_pass("远距敌人被击杀（take_damage 99 ≥ HP 30）")
	else:
		_fail("敌人未死亡：HP=%.1f" % enemy.get_current_hp())


## D25/A1 链路断言：计数立即递减 + ExperienceContainer 出现经验物品。
func _check_kill_chain() -> void:
	if _container.get_enemy_count() == 0:
		_pass("D25/A1 击杀后存活计数立即递减（1→0，未等死亡动画）")
	else:
		_fail("D25/A1 计数异常：%d（预期 0）" % _container.get_enemy_count())
	if _exp_container.get_child_count() == 1:
		_kill_orb = _exp_container.get_child(0) as ExperienceOrb
		if _kill_orb != null and _kill_orb.experience_amount == 1:
			_pass("A1 敌人死亡生成经验物品：数量=%d（EnemyData.experience_value=1）" % [
				_kill_orb.experience_amount,
			])
		else:
			_fail("A1 经验物品数量异常：%s" % [
				str(_kill_orb.experience_amount) if _kill_orb != null else "节点类型不符",
			])
	else:
		_fail("A1 ExperienceContainer 子节点数异常：%d（预期 1）" % _exp_container.get_child_count())
	var enemy_label := _hud.get_node("%EnemyCountLabel") as Label
	if enemy_label.text == "当前敌人数量：0":
		_pass("C18 敌人死亡后 HUD 敌人数即时同步：\"%s\"" % enemy_label.text)
	else:
		_fail("C18 HUD 敌人数未同步：\"%s\"" % enemy_label.text)


## 把经验物品挪到玩家脚下（拾取判定本身走真实物理路径）。
func _teleport_orb_to_player() -> void:
	if _kill_orb == null or not is_instance_valid(_kill_orb):
		_fail("经验物品引用失效，无法继续拾取测试")
		return
	_kill_orb.global_position = _player.global_position


## C15/C16：拾取后 HUD 经验同步（1/10，进度条 1/10）。
func _check_hud_experience() -> void:
	var exp_label := _hud.get_node("%ExperienceLabel") as Label
	var exp_bar := _hud.get_node("%ExperienceBar") as ProgressBar
	var level_label := _hud.get_node("%LevelLabel") as Label
	if exp_label.text == "经验：1/10":
		_pass("C15 拾取后经验显示：\"%s\"" % exp_label.text)
	else:
		_fail("C15 经验显示异常：\"%s\"（预期 经验：1/10）" % exp_label.text)
	if absf(exp_bar.value - 1.0) < 0.01 and absf(exp_bar.max_value - 10.0) < 0.01:
		_pass("C16 经验进度条同步：value=%.0f/%.0f" % [exp_bar.value, exp_bar.max_value])
	else:
		_fail("C16 进度条未同步：value=%.2f max=%.2f" % [exp_bar.value, exp_bar.max_value])
	if level_label.text == "等级：1":
		_pass("C14 拾取后等级仍为 1（1 经验 < 10 阈值不升级）")
	else:
		_fail("C14 等级异常：\"%s\"" % level_label.text)
	if not is_instance_valid(_kill_orb):
		_pass("A4 拾取后经验物品已删除（全链路）")
	else:
		_fail("A4 全链路物品未删除：picked=%s" % str(_kill_orb.is_picked_up()))


## D20 夹具 A：投放敌人并贴到玩家 8px（接触半径内，攻击范围 44 内）。
func _setup_contact_enemy_a() -> void:
	if not _spawner.try_spawn_one():
		_fail("接触敌人 A 投放失败")
		return
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead():
			_contact_enemy_a = e
	_contact_enemy_a.global_position = _player.global_position + Vector2(8, 0)


## D20 首触：接触立即造成一次伤害（100→95，防御公式 6→5）。
func _check_first_contact_damage() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("D20 首次接触立即伤害：HP 100→95（6 原始伤害经防 20 公式扣 5）")
	else:
		_fail("D20 首触伤害异常：HP=%.1f（预期 95）" % hp)
	_hp_after_first_contact = hp


## D21：首触开启的无敌窗内，手动伤害被拦截。
func _check_invincible_blocks_manual_damage() -> void:
	_player.take_damage(6.0)
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("D21 无敌时间正确限制伤害：受击后手动受伤被忽略")
	else:
		_fail("D21 无敌拦截异常：HP=%.1f（预期仍 95）" % hp)


## D20 间隔中段：0.8 秒未到不产生第二次伤害。
func _check_no_damage_mid_interval() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("D20 间隔中段无伤害（接触后约 0.2s，HP 仍 %.0f）" % hp)
	else:
		_fail("D20 间隔中段异常伤害：HP=%.1f（预期仍 95）" % hp)


## D22 夹具：第二只敌人也贴到玩家 8px（另一侧）。
func _setup_contact_enemy_b() -> void:
	if not _spawner.try_spawn_one():
		_fail("接触敌人 B 投放失败")
		return
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead() and e != _contact_enemy_a:
			_contact_enemy_b = e
	if _contact_enemy_b == null:
		_fail("找不到接触敌人 B")
		return
	_contact_enemy_b.global_position = _player.global_position + Vector2(-8, 0)


## D22：第二只敌人的接触伤害被玩家共享无敌窗拦截（HP 仍 95）。
func _check_shared_invincibility() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("D22 多敌共享无敌时间：第二只敌人接触未绕过无敌窗（HP %.0f）" % hp)
	else:
		_fail("D22 共享无敌异常：HP=%.1f（预期仍 95）" % hp)


## D20 周期第二跳：首触后约 0.8 秒产生第二次伤害（95→90）。
func _check_periodic_second_hit() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 90.0) < 0.01:
		_pass("D20 周期接触伤害：约 0.8s 后第二次伤害生效 95→90")
	else:
		_fail("D20 周期伤害异常：HP=%.1f（预期 90）" % hp)


## D27：玩家死亡 → 行动失败流程（面板显示 + 生成器停止）。
func _check_action_failed_flow() -> void:
	var panel := _hud.get_node("%FailedPanel") as Control
	if panel.visible:
		_pass("D27 行动失败界面已显示")
	else:
		_fail("D27 行动失败界面未显示")
	if not _spawner.is_spawning() and not _world.is_action_active():
		_pass("D27 行动结束后生成器与行动状态已停止")
	else:
		_fail("D27 行动状态异常：spawning=%s active=%s" % [
			str(_spawner.is_spawning()), str(_world.is_action_active()),
		])


## D26 夹具：玩家死亡后在其脚下放一个经验物品（经验值 3）。
func _setup_dead_player_orb() -> void:
	var orb_scene := load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	_orb_dead = orb_scene.instantiate() as ExperienceOrb
	_orb_dead.setup(3)
	_exp_container.add_child(_orb_dead)
	_orb_dead.global_position = _player.global_position


## D26：死亡玩家不拾取（经验不变、物品未拾取且仍存在）。
func _check_dead_no_pickup() -> void:
	if _exp_manager.current_experience == _exp_snapshot_dead:
		_pass("D26 玩家死亡后经验不变（保持 %d）" % _exp_manager.current_experience)
	else:
		_fail("D26 死亡后仍获得经验：%d → %d" % [
			_exp_snapshot_dead, _exp_manager.current_experience,
		])
	if is_instance_valid(_orb_dead) and not _orb_dead.is_picked_up():
		_pass("D26 死亡玩家脚下的经验物品未被拾取、仍存在")
	else:
		_fail("D26 物品状态异常：valid=%s picked=%s" % [
			str(is_instance_valid(_orb_dead)),
			str(_orb_dead.is_picked_up()) if is_instance_valid(_orb_dead) else "?",
		])


func _pass(message: String) -> void:
	print("[P2CI][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2CI][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2CI] 全部通过")
	else:
		printerr("[P2CI] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
