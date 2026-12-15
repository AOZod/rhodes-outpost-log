extends SceneTree
## P2-B 系统冒烟测试：敌人计数（C 组）+ 行动状态（D 组）+ HUD 生命/失败界面。
##
## 运行方式：
##   Godot --headless --path <项目根> -s res://tests/smoke_test_p2b_system.gd
##
## 覆盖：
## C15 Spawner 生成计数 / C16 非 Spawner 敌人计数 / C17 queue_free 递减 /
## C18 无双重递减 / C19 max_alive 生效
## B12 HP 变化通知 HUD
## D20 死亡后停止生成 / D21 敌人停止追逐 / D22 自动攻击停止 /
## D23 重新开始正常加载主场景

var _frame: int = 0
var _fail_count: int = 0

var _container: EnemyContainer
var _spawner: EnemySpawner
var _game_world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _slug_scene: PackedScene
var _enemy_data: EnemyData

var _manual_enemy: Enemy
var _watch_enemy: Enemy
var _watch_position: Vector2
var _attack_watch: Enemy
var _restart_button: Button


func _initialize() -> void:
	print("[P2BS] Godot version: ", Engine.get_version_info()["string"])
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
			if _fail_count == 0:
				_check_initial_count()
		6:
			_check_spawner_count()
			_check_manual_enemy_count()
		10:
			_kill_one_enemy()
		25:
			_check_count_after_death()
			_fill_to_max()
		30:
			_check_max_alive()
			_check_hud_health()
		35:
			_kill_player()
		37:
			_check_action_state()
		100:
			_check_chase_stopped()
			_check_dead_attack_stopped()
		110:
			_check_failed_panel()
			_reload_scene()
		125:
			_check_reload()
			_grab_restart_button()
		128:
			_press_restart_button()
		145:
			_check_second_reload()
			_finish()


func _setup_refs() -> void:
	var main := current_scene
	if main == null:
		_fail("current_scene 为空")
		return
	_container = main.get_node_or_null("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
	_spawner = main.get_node_or_null("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
	_game_world = main.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	_player = main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	_hud = main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if _container == null or _spawner == null or _game_world == null \
			or _player == null or _hud == null:
		_fail("主场景节点引用缺失：container=%s spawner=%s world=%s player=%s hud=%s" % [
			str(_container != null), str(_spawner != null), str(_game_world != null),
			str(_player != null), str(_hud != null),
		])
		return
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _slug_scene == null or _enemy_data == null:
		_fail("敌人资源加载失败")


## C15 前置：初始计数为 0。
func _check_initial_count() -> void:
	if _container.get_enemy_count() == 0:
		_pass("初始敌人计数为 0")
	else:
		_fail("初始计数异常：%d" % _container.get_enemy_count())


## C15：Spawner 生成 3 个 → 计数 3。
func _check_spawner_count() -> void:
	for _i: int in 3:
		_spawner.try_spawn_one()
	if _container.get_enemy_count() == 3:
		_pass("C15 Spawner 生成 3 个敌人，容器计数=3")
	else:
		_fail("C15 计数异常：%d（预期 3）" % _container.get_enemy_count())


## C16：非 Spawner 手动创建并加入容器的敌人也计入。
func _check_manual_enemy_count() -> void:
	_manual_enemy = _slug_scene.instantiate() as Enemy
	_manual_enemy.initialize(_enemy_data, _player)
	_container.add_child(_manual_enemy)
	if _container.get_enemy_count() == 4:
		_pass("C16 非 Spawner 敌人加入容器后计数=4")
	else:
		_fail("C16 计数异常：%d（预期 4）" % _container.get_enemy_count())


## C17/C18 前置：击杀一个敌人（死亡动画后 queue_free 退出树）。
func _kill_one_enemy() -> void:
	var victim: Enemy = _manual_enemy
	if victim == null or victim.is_dead():
		for node: Node in _container.get_children():
			var e := node as Enemy
			if e != null and not e.is_dead():
				victim = e
				break
	_watch_enemy = victim
	victim.die()


## C17/C18：死亡动画结束退出树后计数恰好 -1（died 信号已发但不参与计数）。
func _check_count_after_death() -> void:
	var count := _container.get_enemy_count()
	if count == 3:
		_pass("C17/C18 死亡退出树后计数递减且无双重递减：4→3")
	else:
		_fail("C17/C18 计数异常：%d（预期 3）" % count)


## C19 前置：持续生成直到上限。
func _fill_to_max() -> void:
	var attempts: int = 0
	while _container.get_enemy_count() < _spawner.max_alive and attempts < _spawner.max_alive * 2:
		_spawner.try_spawn_one()
		attempts += 1


## C19：达到上限后 spawner 拒绝继续生成。
func _check_max_alive() -> void:
	var count := _container.get_enemy_count()
	if count == _spawner.max_alive and not _spawner.try_spawn_one():
		_pass("C19 最大存活上限生效：count=%d，第 %d 次生成被拒绝" % [
			count, count + 1,
		])
	else:
		_fail("C19 上限异常：count=%d max=%d" % [count, _spawner.max_alive])


## B12：玩家受伤后 HUD 生命文本同步（6 原始伤害 → 防 20 → 扣 5 → 95）。
func _check_hud_health() -> void:
	_player.take_damage(6.0)
	var label := _hud.get_node("%HealthLabel") as Label
	var text := label.text
	if text.contains("95") and text.contains("100"):
		_pass("B12 HUD 生命同步：take_damage 后显示\"%s\"" % text)
	else:
		_fail("B12 HUD 生命同步异常：\"%s\"" % text)


## D 组前置：直接触发玩家死亡（take_damage→die 链路已在 combat 测试验证，
## 此处绕过无敌帧避免与 B12 的伤害计时互相干扰）。
func _kill_player() -> void:
	_player.die()


## D20 前置检查 + 记录追逐观察对象 + 把一只敌人挪进攻击范围（D22 观察）。
func _check_action_state() -> void:
	if not _spawner.is_spawning() and not _game_world.is_action_active():
		_pass("D20 玩家死亡后生成器已停止")
	else:
		_fail("D20 生成器未停止：spawning=%s action_active=%s" % [
			str(_spawner.is_spawning()), str(_game_world.is_action_active()),
		])
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead():
			_watch_enemy = e
			break
	if _watch_enemy != null:
		_watch_position = _watch_enemy.global_position
	# D22：另取一只敌人挪到玩家 40px（范围内），玩家已死则组件不应攻击。
	for node: Node in _container.get_children():
		var e := node as Enemy
		if e != null and not e.is_dead() and e != _watch_enemy:
			_attack_watch = e
			break
	if _attack_watch != null:
		_attack_watch.global_position = _player.global_position + Vector2(40, 0)


## D21：等待一段时间后敌人位置不变（停止追逐）。
func _check_chase_stopped() -> void:
	if _watch_enemy == null or not is_instance_valid(_watch_enemy):
		_fail("D21 找不到存活观察敌人")
		return
	var moved := (_watch_enemy.global_position - _watch_position).length()
	if moved < 0.5:
		_pass("D21 玩家死亡后敌人停止追逐（位移 %.2f px）" % moved)
	else:
		_fail("D21 敌人仍在移动：位移 %.2f px" % moved)


## D22：玩家死亡后范围内的敌人长时间（60+ 帧 > 1.2s 间隔）不被攻击。
func _check_dead_attack_stopped() -> void:
	if _attack_watch == null or not is_instance_valid(_attack_watch):
		_fail("D22 找不到存活敌人用于验证")
		return
	var hp := _attack_watch.get_current_hp()
	if absf(hp - 30.0) < 0.01:
		_pass("D22 死亡后自动攻击停止：范围内敌人未被命中")
	else:
		_fail("D22 死亡后仍攻击：敌人 HP=%.1f" % hp)


func _check_failed_panel() -> void:
	var panel := _hud.get_node("%FailedPanel") as Control
	if panel.visible:
		_pass("D23/HUD 行动失败界面已显示")
	else:
		_fail("D23/HUD 行动失败界面未显示")


## D23：重载主场景（SceneTree 脚本自身即树，直接调用其方法）。
func _reload_scene() -> void:
	var err := reload_current_scene()
	if err != OK:
		_fail("D23 reload_current_scene 失败，错误码 %d" % err)


## D23：重载后场景重置（新玩家满血、生成器运行、失败面板隐藏）。
func _check_reload() -> void:
	var main := current_scene
	var player := main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	var hud := main.get_node_or_null("HUDLayer/HUD") as GameHUD
	var spawner := main.get_node_or_null("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
	var world := main.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	if player == null or hud == null or spawner == null or world == null:
		_fail("D23 重载后节点缺失")
		return
	var hp_ok: bool = absf(player.get_current_hp() - player.get_max_hp()) < 0.01
	var panel := hud.get_node("%FailedPanel") as Control
	if hp_ok and not panel.visible and spawner.is_spawning() and world.is_action_active():
		_pass("D23 重新开始成功：玩家满血、失败面板隐藏、生成器重新运行")
	else:
		_fail("D23 重载状态异常：hp_ok=%s panel=%s spawning=%s active=%s" % [
			str(hp_ok), str(panel.visible), str(spawner.is_spawning()), str(world.is_action_active()),
		])


## 缓存新场景 HUD 的重新开始按钮，供模拟真实点击。
func _grab_restart_button() -> void:
	var hud := current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD
	if hud == null:
		_fail("D23 重载后找不到 HUD")
		return
	_restart_button = hud.get_node("%RestartButton") as Button


## D23 补充：模拟真实用户点击"重新开始"按钮，验证按钮触发路径。
func _press_restart_button() -> void:
	if _restart_button == null or not is_instance_valid(_restart_button):
		_fail("D23 重新开始按钮引用失效")
		return
	_restart_button.pressed.emit()


## D23 终验：按钮触发的重载同样成功。
func _check_second_reload() -> void:
	var main := current_scene
	var player := main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	var container := main.get_node_or_null("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
	var hud := main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if player == null or container == null or hud == null:
		_fail("D23 二次重载后节点缺失")
		return
	var hp_ok: bool = absf(player.get_current_hp() - player.get_max_hp()) < 0.01
	var panel := hud.get_node("%FailedPanel") as Control
	if hp_ok and container.get_enemy_count() == 0 and not panel.visible:
		_pass("D23 按钮路径重载成功：满血、敌人数 0、面板隐藏")
	else:
		_fail("D23 按钮路径重载异常：hp_ok=%s count=%d panel=%s" % [
			str(hp_ok), container.get_enemy_count(), str(panel.visible),
		])


func _pass(message: String) -> void:
	print("[P2BS][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2BS][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2BS] 全部通过")
	else:
		printerr("[P2BS] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
