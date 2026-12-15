extends SceneTree
## 敌群碰撞 GUI 渲染探针（诊断工具，非冒烟测试）。
##
## 运行方式（需真实渲染器）：
##   Godot --path <项目根> -s res://tests/diag_physics_crowd.gd
##   Godot --path <项目根> --resolution 800x600 -s res://tests/diag_physics_crowd.gd
##
## 阶段：两敌接近 → 5 敌群 → 10 敌群 → 玩家穿越敌群 → 多目标命中敌群
##       → 升级式暂停（敌人冻结）。每阶段截一张图并向 stdout 打印
##       敌间距 / 敌 HP / 暂停位移的文字实证。

var _frame: int = 0
var _phase: int = 0

var _player: OperatorPlayer
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _enemies: Array[Enemy] = []
var _pause_positions: Array[Vector2] = []


func _initialize() -> void:
	print("[CROWD] Godot version: ", Engine.get_version_info()["string"])
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _phase:
		0:
			if _frame >= 5:
				_build_two(640, 360)
				_phase = 1
				_frame = 0
		1: # 两敌从两侧接近并挤住
			if _frame == 30:
				_shot("res://probe_crowd_two.png")
			elif _frame == 150:
				_shot("res://probe_crowd_two_late.png")
				_report_separation("两敌贴身")
				_build_ring(5, 100.0)
				_phase = 2
				_frame = 0
		2: # 5 敌群体
			if _frame == 260:
				_shot("res://probe_crowd_five.png")
				_report_separation("五敌群")
				_build_ring(10, 120.0)
				_phase = 3
				_frame = 0
		3: # 10 敌群体
			if _frame == 380:
				_shot("res://probe_crowd_ten.png")
				_report_separation("十敌群")
				_phase = 4
				_frame = 0
		4: # 玩家从敌群中移动离开
			if _frame == 5:
				Input.action_press("operator_move_right")
			elif _frame == 55:
				Input.action_release("operator_move_right")
			elif _frame == 60:
				_shot("res://probe_crowd_pass.png")
				var moved := _player.global_position.x - 640.0
				print("[CROWD] 玩家穿越敌群位移 %.1f px（移速 120 × 50 帧）" % moved)
				_build_strike_gang()
				_phase = 5
				_frame = 0
		5: # 一次突刺命中敌群多敌
			if _frame == 2:
				_player.get_runtime_stats().attack_damage = 20.0
				_player.get_runtime_stats().attack_interval = 0.5
			elif _frame == 8:
				_shot("res://probe_crowd_strike.png")
				_report_hp("多目标命中后")
				_build_pause_gang()
				_phase = 6
				_frame = 0
		6: # 升级式暂停：敌人冻结
			if _frame == 80:
				for enemy: Enemy in _enemies:
					enemy.set_ai_enabled(false)
				_pause_positions.clear()
				for enemy: Enemy in _enemies:
					_pause_positions.append(enemy.global_position)
			elif _frame == 110:
				var max_drift := 0.0
				for i: int in range(_enemies.size()):
					max_drift = maxf(max_drift, _enemies[i].global_position.distance_to(
						_pause_positions[i]))
				_shot("res://probe_crowd_pause.png")
				print("[CROWD] 暂停 30 帧最大漂移 %.3f px（预期 0）" % max_drift)
				print("[CROWD] 完成")
				quit(0)


func _build_two(cx: float, cy: float) -> void:
	_teardown()
	_build_player(Vector2(cx, cy))
	_enemies.append(_spawn_chase(Vector2(cx - 80, cy)))
	_enemies.append(_spawn_chase(Vector2(cx + 80, cy)))


func _build_ring(count: int, radius: float) -> void:
	var player_pos := _player.global_position
	_teardown()
	_build_player(player_pos)
	for i: int in range(count):
		var angle := TAU * float(i) / float(count)
		_enemies.append(_spawn_chase(
			player_pos + Vector2.from_angle(angle) * radius))


## 多目标命中夹具：5 只静止敌人全部位于扇形内、两两间距 > 10px。
func _build_strike_gang() -> void:
	_teardown()
	_build_player(Vector2(640, 360))
	for offset: Vector2 in [
		Vector2(22, 0), Vector2(36, 0), Vector2(48, 0),
		Vector2(26, 12), Vector2(30, -14),
	]:
		_enemies.append(_spawn_static(_player.global_position + offset))


func _build_pause_gang() -> void:
	var player_pos := _player.global_position
	_teardown()
	_build_player(player_pos)
	for i: int in range(5):
		var angle := TAU * float(i) / float(5.0) + 0.3
		_enemies.append(_spawn_chase(
			player_pos + Vector2.from_angle(angle) * 90.0))


func _build_player(position: Vector2) -> void:
	var scene := load("res://scenes/actors/operator_player.tscn") as PackedScene
	_player = scene.instantiate() as OperatorPlayer
	_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
	root.add_child(_player)
	_player.global_position = position
	# 默认禁用自动攻击（避免敌群被突刺打死），多目标阶段显式恢复。
	_player.get_runtime_stats().attack_damage = 0.0


func _spawn_chase(position: Vector2) -> Enemy:
	return _spawn(position, _player)


func _spawn_static(position: Vector2) -> Enemy:
	return _spawn(position, null)


func _spawn(position: Vector2, target: Node2D) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, target)
	root.add_child(enemy)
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


func _report_separation(label: String) -> void:
	var min_pair := INF
	for i: int in range(_enemies.size()):
		for j: int in range(i + 1, _enemies.size()):
			min_pair = minf(min_pair, _enemies[i].global_position.distance_to(
				_enemies[j].global_position))
	print("[CROWD] %s：最小敌间距 %.2f px（碰撞半径和 10）" % [label, min_pair])


func _report_hp(label: String) -> void:
	var index := 1
	for enemy: Enemy in _enemies:
		if enemy != null and is_instance_valid(enemy):
			print("[CROWD] %s 敌%d HP=%.1f" % [label, index, enemy.get_current_hp()])
		index += 1


func _shot(path: String) -> void:
	var img := root.get_texture().get_image()
	var out_path := ProjectSettings.globalize_path(path)
	img.save_png(out_path)
	print("[CROWD] 截图 %s %s" % [img.get_size(), out_path])
