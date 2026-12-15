extends SceneTree
## 扇形多目标攻击 GUI 渲染探针（诊断工具，非冒烟测试）。
##
## 运行方式（需真实渲染器，不可 headless）：
##   Godot --path <项目根> -s res://tests/diag_sector_attack.gd
##   Godot --path <项目根> --resolution 800x600 -s res://tests/diag_sector_attack.gd
##
## 阶段 1：单体突刺（正前 30px 单敌）→ probe_sector_single.png
## 阶段 2：扇形多目标（正前 25/33/41px 三敌 + 侧向 (0,40) 扇形外一敌）
##         → probe_sector_multi.png（命中瞬间：突刺 + 扇形闪光 + 受击闪白）
##         → probe_sector_multi_late.png（闪光衰减、侧向敌完好）
## 阶段 3：主场景真实战斗（含 HUD 与自然刷怪）→ probe_sector_main.png
## 命中帧收尾时向 stdout 打印各敌 HP（多目标命中与扇形外完好的文字实证）。

var _frame: int = 0
var _phase: int = 0

var _player: OperatorPlayer
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _enemies: Array[Enemy] = []


func _initialize() -> void:
	print("[PROBE] Godot version: ", Engine.get_version_info()["string"])
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _slug_scene == null or _enemy_data == null:
		printerr("[PROBE] 资源加载失败")
		quit(1)
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _phase:
		0:
			if _frame >= 5:
				_start_phase(1, [Vector2(30, 0)])
		1:
			if _frame == 10:
				_shot("res://probe_sector_single.png")
			elif _frame == 16:
				_start_phase(2, [
					Vector2(25, 0), Vector2(33, 0), Vector2(41, 0), Vector2(0, 40),
				])
		2:
			if _frame == 10:
				_shot("res://probe_sector_multi.png")
			elif _frame == 13:
				_shot("res://probe_sector_multi_late.png")
			elif _frame == 16:
				_report_hits()
				_start_main_scene()
		3:
			if _frame == 260:
				_shot("res://probe_sector_main.png")
			elif _frame >= 270:
				print("[PROBE] 完成")
				quit(0)


## 拆除当前夹具并搭建新阶段场景（玩家居中 640x360 视口）。
func _start_phase(phase: int, enemy_offsets: Array[Vector2]) -> void:
	_phase = phase
	_frame = 0
	_teardown()
	var scene := load("res://scenes/actors/operator_player.tscn") as PackedScene
	_player = scene.instantiate() as OperatorPlayer
	_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
	root.add_child(_player)
	_player.global_position = Vector2(320, 180)
	_player.get_runtime_stats().attack_interval = 0.5
	for offset: Vector2 in enemy_offsets:
		_enemies.append(_spawn_slug(_player.global_position + offset))


## 切换到主场景（HUD + 自然刷怪的真实战斗）。
func _start_main_scene() -> void:
	_teardown()
	_phase = 3
	_frame = 0
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		printerr("[PROBE] 主场景加载失败：%d" % err)
		quit(1)


func _spawn_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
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


func _report_hits() -> void:
	var index := 1
	for enemy: Enemy in _enemies:
		if enemy == null or not is_instance_valid(enemy):
			continue
		var status := "死亡" if enemy.is_dead() else "存活"
		print("[PROBE] 多目标结算 敌%d(%s)：HP=%.1f" % [
			index, status, enemy.get_current_hp(),
		])
		index += 1


func _shot(path: String) -> void:
	var img := root.get_texture().get_image()
	var out_path := ProjectSettings.globalize_path(path)
	img.save_png(out_path)
	print("[PROBE] 截图 %s %s" % [img.get_size(), out_path])
