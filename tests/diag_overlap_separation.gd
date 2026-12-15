extends SceneTree
## 诊断：重叠 spawn 的两只敌人在 mask=5 下是否被物理分离。
var f: int = 0
var _player: OperatorPlayer
var _slug_scene: PackedScene
var _enemy_data: EnemyData
var _e1: Enemy
var _e2: Enemy


func _initialize() -> void:
	physics_frame.connect(_tick)


func _tick() -> void:
	f += 1
	match f:
		5:
			_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
			_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
			var ps := load("res://scenes/actors/operator_player.tscn") as PackedScene
			_player = ps.instantiate() as OperatorPlayer
			_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
			root.add_child(_player)
			_player.global_position = Vector2(400, 300)
			_e1 = _spawn(Vector2.from_angle(deg_to_rad(25.0)) * 40.0 + Vector2(400, 300))
			_e2 = _spawn(Vector2.from_angle(deg_to_rad(34.0)) * 42.0 + Vector2(400, 300))
			print("[DIAG] spawn e1=", _e1.global_position, " e2=", _e2.global_position,
					" dist=", _e1.global_position.distance_to(_e2.global_position))
		8, 15, 30:
			print("[DIAG] f%d e1=%s e2=%s dist=%.2f" % [f, _e1.global_position,
					_e2.global_position, _e1.global_position.distance_to(_e2.global_position)])
		35:
			quit(0)


func _spawn(pos: Vector2) -> Enemy:
	var e := _slug_scene.instantiate() as Enemy
	e.initialize(_enemy_data, null)
	root.add_child(e)
	e.global_position = pos
	return e
