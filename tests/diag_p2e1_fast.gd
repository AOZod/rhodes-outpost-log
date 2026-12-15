extends SceneTree
## P2-E1 实机视觉探针：快速型源石虫出镜 / 追逐 / 被芬长枪命中 /
## 被部署单位攻击 / 640 与 800 双分辨率画面。
## 运行（GUI 直跑）：godot --path . -s tests/diag_p2e1_fast.gd --fixed-fps 60
## 截图输出：项目根 probe_p2e1_*.png。
## 说明：波次夹具用 wave_number=2 + 提升概率 0.6 保证稳定出镜——
## 正式 0.1~0.25 概率与资源参数由 p2e1 套件 C1-C5 断言覆盖。

var _frame: int = 0
var _poll_stage: int = 0
var _segment_start: int = 0
var _world: GameWorld
var _player: OperatorPlayer
var _unit: SupportOperator
var _attack_count: int = 0
var _fast_seen: bool = false
var _normal_seen: bool = false
var _shots: Dictionary = {}


func _initialize() -> void:
	physics_frame.connect(_tick)


func _shot(name: String) -> void:
	if _shots.has(name):
		return
	_shots[name] = true
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2e1_%s.png" % name)
	print("[P2E1P] 截图：probe_p2e1_%s.png" % name)


func _fast_count() -> int:
	var n: int = 0
	var container := _world.get_node("EnemyContainer") as EnemyContainer
	for child: Node in container.get_children():
		var e := child as Enemy
		if e != null and not e.is_dead() and e.get_experience_value() == 2:
			n += 1
	return n


func _normal_count() -> int:
	var n: int = 0
	var container := _world.get_node("EnemyContainer") as EnemyContainer
	for child: Node in container.get_children():
		var e := child as Enemy
		if e != null and not e.is_dead() and e.get_experience_value() == 1:
			n += 1
	return n


func _on_screen(exp_value: int) -> bool:
	# 画面内是否存在指定类型的存活敌人（以玩家为中心的视口盒）。
	var container := _world.get_node("EnemyContainer") as EnemyContainer
	for child: Node in container.get_children():
		var e := child as Enemy
		if e == null or e.is_dead() or e.get_experience_value() != exp_value:
			continue
		var d: Vector2 = e.global_position - _player.global_position
		if absf(d.x) < 280.0 and absf(d.y) < 160.0:
			return true
	return false


func _tick() -> void:
	_frame += 1
	match _poll_stage:
		0:
			if _frame < 10:
				return
			# 完整 game_world + 第 2 波（概率提升夹具，保证快速型出镜）。
			_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
				.instantiate() as GameWorld
			var wm := _world.get_node("WaveManager") as WaveManager
			# 两波夹具（WaveManager 校验序号连续）：第 1 波无快速型，
			# 第 2 波概率提升 0.6 保证出镜（正式 0.1 由套件断言覆盖）。
			var wave1 := WaveData.new()
			wave1.wave_number = 1
			wave1.duration_seconds = 3.0
			wave1.spawn_interval = 1.0
			wave1.max_alive = 8
			var wave2 := WaveData.new()
			wave2.wave_number = 2
			wave2.duration_seconds = 60.0
			wave2.spawn_interval = 0.8
			wave2.max_alive = 12
			wave2.fast_enemy_chance = 0.6
			wm.waves = [wave1, wave2]
			wm.intermission_seconds = 2.0
			_player = (load("res://scenes/actors/operator_player.tscn") \
				as PackedScene).instantiate() as OperatorPlayer
			_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
			_world.get_node("Operators").add_child(_player)
			root.add_child(_world)
			_player.global_position = Vector2(640, 360)
			# 先禁用芬自动攻击：快速型 18HP 会被 20 伤一发秒杀，
			# 敌群无法聚集出镜（同屏照拍完后再恢复攻击拍突刺）。
			_player.get_auto_attack().set_enabled(false)
			# 夹具缩小生成环（默认 260-340 超出垂直半视高 180，
			# 快速型长期在画面外）：探针出镜专用，不改正式配置。
			var sp := _world.get_node("EnemySpawner") as EnemySpawner
			sp.spawn_min_distance = 200.0
			sp.spawn_max_distance = 240.0
			# 部署前线单位（真实控制器 + 扣费链）。
			var dp := _world.get_dp_manager()
			dp.add_dp(20)
			var ctrl := _world.get_deployment_controller()
			ctrl.enter_placement_mode(&"support_operator_prototype")
			ctrl.request_place_at(Vector2(710, 360))
			_world.get_deployment_controller().unit_deployed.connect(
				func(u: SupportOperator) -> void: _unit = u)
			_segment_start = _frame
			_poll_stage = 1
		1:
			# 部署完成后等待敌群接近：快速型与普通型同屏。
			if _frame - _segment_start == 90:
				_shot("init_640")
			var deployed: bool = _unit != null
			if _fast_count() > 0:
				_fast_seen = true
			if _normal_count() > 0:
				_normal_seen = true
			if deployed and _fast_seen and _normal_seen \
					and _on_screen(2) and _on_screen(1) \
					and _frame - _segment_start > 240:
				_shot("both_types_chase_640")
				_poll_stage = 2
				_segment_start = _frame
			elif _frame - _segment_start > 900 and not deployed:
				printerr("[P2E1P][NG] 部署未完成")
				_poll_stage = 4
		2:
			# 恢复芬自动攻击，等长枪突刺瞬间（扇形攻击命中快速型）。
			_player.get_auto_attack().set_enabled(true)
			var auto := _player.get_auto_attack()
			if auto.is_thrust_active() and _fast_count() > 0:
				_shot("fang_thrust_hit_640")
				_poll_stage = 3
				_segment_start = _frame
			elif _frame - _segment_start > 900:
				printerr("[P2E1P][NG] 未捕获突刺瞬间")
				_shot("fang_thrust_hit_640")
				_poll_stage = 3
				_segment_start = _frame
		3:
			# 等部署单位攻击闪光（AttackFx 可见）。
			if _unit != null and is_instance_valid(_unit):
				var fx := _unit.get_node("AttackFx") as Line2D
				if fx != null and fx.visible:
					_shot("unit_attack_640")
					_poll_stage = 4
					return
			if _frame - _segment_start > 900:
				printerr("[P2E1P][NG] 未捕获单位攻击闪光")
				_shot("unit_attack_640")
				_poll_stage = 4
		4:
			if _frame - _segment_start < 30:
				return
			# 800x600 窗口画面（keep+integer 黑边几何）。
			DisplayServer.window_set_size(Vector2i(800, 600))
			_poll_stage = 5
			_segment_start = _frame
		5:
			if _frame - _segment_start < 60:
				return
			_shot("window_800")
			printerr("[P2E1P] DONE fast_seen=%s normal_seen=%s" % [
				str(_fast_seen), str(_normal_seen)])
			quit(0)
