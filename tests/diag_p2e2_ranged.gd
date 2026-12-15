extends SceneTree
## P2-E2 实机视觉探针：四敌同屏 / 结晶弹丸飞行与命中 / 玩家躲避 /
## 弹丸被墙阻挡 / 升级暂停弹丸冻结 / 640 与 800 双分辨率画面。
## 运行（GUI 直跑）：godot --path . -s tests/diag_p2e2_ranged.gd --fixed-fps 60
## 截图输出：项目根 probe_p2e2_*.png。
## 说明：波次夹具第 3 波起概率提升 0.3/0.3 保证远程型稳定出镜——
## 正式 0/0/0.05/0.1/0.15 概率由 p2e2 套件 D1-D6 断言覆盖。

var _frame: int = 0
var _poll_stage: int = 0
var _segment_start: int = 0
var _world: GameWorld
var _player: OperatorPlayer
var _unit: SupportOperator
var _wall: StaticBody2D
var _wall_enemy: Enemy
var _shots: Dictionary = {}
var _freeze_pos: Vector2 = Vector2.INF
var _hp_at_pause: float = -1.0
var _proj_seen: bool = false
var _ranged_seen: bool = false


func _initialize() -> void:
	physics_frame.connect(_tick)


func _shot(shot_name: String) -> void:
	if _shots.has(shot_name):
		return
	_shots[shot_name] = true
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2e2_%s.png" % shot_name)
	print("[P2E2P] 截图：probe_p2e2_%s.png" % shot_name)


func _container() -> EnemyContainer:
	return _world.get_node("EnemyContainer") as EnemyContainer


func _proj_container() -> Node2D:
	return _world.get_node("ProjectileContainer") as Node2D


## 画面内是否存在指定经验档位的存活敌人（以玩家为中心的视口盒）。
func _on_screen(exp_value: int) -> bool:
	for child: Node in _container().get_children():
		var e := child as Enemy
		if e == null or e.is_dead() or e.get_experience_value() != exp_value:
			continue
		var d: Vector2 = e.global_position - _player.global_position
		if absf(d.x) < 280.0 and absf(d.y) < 160.0:
			return true
	return false


func _on_screen_projectile() -> Node2D:
	for child: Node in _proj_container().get_children():
		var p := child as Node2D
		if p == null:
			continue
		var d: Vector2 = p.global_position - _player.global_position
		if absf(d.x) < 280.0 and absf(d.y) < 160.0:
			return p
	return null


func _tick() -> void:
	_frame += 1
	match _poll_stage:
		0:
			if _frame < 10:
				return
			# 完整 game_world + 三波夹具（序号连续校验）：第 3 波起
			# 远程/快速概率提升 0.3 保证出镜（正式概率由套件断言覆盖）。
			_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
				.instantiate() as GameWorld
			var wm := _world.get_node("WaveManager") as WaveManager
			var wave1 := WaveData.new()
			wave1.wave_number = 1
			wave1.duration_seconds = 2.0
			wave1.spawn_interval = 0.8
			wave1.max_alive = 8
			var wave2 := WaveData.new()
			wave2.wave_number = 2
			wave2.duration_seconds = 2.0
			wave2.spawn_interval = 0.8
			wave2.max_alive = 10
			wave2.fast_enemy_chance = 0.3
			var wave3 := WaveData.new()
			wave3.wave_number = 3
			wave3.duration_seconds = 120.0
			wave3.spawn_interval = 0.8
			wave3.max_alive = 12
			wave3.fast_enemy_chance = 0.2
			wave3.ranged_enemy_chance = 0.5
			wm.waves = [wave1, wave2, wave3]
			wm.intermission_seconds = 1.5
			_player = (load("res://scenes/actors/operator_player.tscn") \
				as PackedScene).instantiate() as OperatorPlayer
			_player.initialize(load("res://data/operators/fang.tres") as OperatorData)
			_world.get_node("Operators").add_child(_player)
			root.add_child(_world)
			_player.global_position = Vector2(640, 360)
			# 禁用芬自动攻击：防止敌群被清空无法成照（探针专用）。
			_player.get_auto_attack().set_enabled(false)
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
			# 等第 3 波远程型出镜 + 手动注入精英 → 四种敌人同屏。
			if _frame - _segment_start == 60:
				_shot("init_640")
			var deployed := _unit != null
			if _on_screen(3):
				_ranged_seen = true
			if _ranged_seen and not _shots.has("elite_injected") and deployed:
				# 精英生成走既有通用入口（不参与普通概率，D5 断言覆盖）。
				var sp := _world.get_node("EnemySpawner") as EnemySpawner
				sp.try_spawn_one_of(
					load("res://scenes/enemies/elite_originium_slug.tscn"),
					load("res://data/enemies/elite_originium_slug.tres"))
				_shots["elite_injected"] = true
			if deployed and _ranged_seen and _on_screen(1) and _on_screen(2) \
					and _on_screen(3) and _on_screen(5) \
					and _frame - _segment_start > 120:
				_shot("four_types_640")
				_poll_stage = 2
				_segment_start = _frame
			elif _frame - _segment_start > 1200:
				printerr("[P2E2P][NG] 四敌同屏未达成（ranged=%s）" % str(_ranged_seen))
				_shot("four_types_640")
				_poll_stage = 2
				_segment_start = _frame
		2:
			# 弹丸飞行照 → 命中前瞬间照 → 躲避演示。
			if not _shots.has("stage2_heal"):
				_shots["stage2_heal"] = true
				_player.get("_stats").current_hp = _player.get_max_hp()
			var projectile := _on_screen_projectile()
			if projectile != null:
				_proj_seen = true
				var d := projectile.global_position.distance_to(
					_player.global_position)
				if not _shots.has("projectile_flight_640"):
					_shot("projectile_flight_640")
				elif d < 30.0 and not _shots.has("projectile_near_player_640"):
					_shot("projectile_near_player_640")
					# 躲避演示：玩家瞬移侧向，弹丸直线飞过原位置。
					_player.global_position += Vector2(0, 90)
					_segment_start = _frame
					_poll_stage = 3
			elif _proj_seen and _frame - _segment_start > 60 \
					and not _shots.has("projectile_near_player_640"):
				# 弹丸已消失仍未进入 30px（命中间隔窗口错过）→ 直接躲避段。
				_player.global_position += Vector2(0, 90)
				_segment_start = _frame
				_poll_stage = 3
			elif _frame - _segment_start > 900 and not _proj_seen:
				printerr("[P2E2P][NG] 未观测到弹丸")
				_poll_stage = 3
				_segment_start = _frame
		3:
			# 躲避验证：弹丸飞过原位置后玩家无伤。
			if _frame - _segment_start == 40:
				_shot("dodge_640")
			if _frame - _segment_start > 120:
				var hit := _player.get_current_hp() < _player.get_max_hp()
				print("[P2E2P] 躲避结果：hp=%.2f（有被弹丸命中过=%s）"
					% [_player.get_current_hp(), str(hit)])
				_poll_stage = 4
				_segment_start = _frame
		4:
			# 弹丸被墙阻挡：内墙 + 专用远程虫隔墙射击。
			# 玩家归位到墙后弹道上并回血（前序阶段被弹丸消耗，探针专用）。
			_player.global_position = Vector2(640, 360)
			_player.get("_stats").current_hp = _player.get_max_hp()
			if not _shots.has("wall_set"):
				_wall = StaticBody2D.new()
				_wall.collision_layer = 1
				var shape := CollisionShape2D.new()
				var rect := RectangleShape2D.new()
				rect.size = Vector2(8, 140)
				shape.shape = rect
				_wall.add_child(shape)
				_wall.position = Vector2(780, 360)
				# 可视化墙体（探针专用：StaticBody2D 本身无渲染）。
				var wall_visual := Polygon2D.new()
				wall_visual.polygon = PackedVector2Array([
					Vector2(-4, -70), Vector2(4, -70),
					Vector2(4, 70), Vector2(-4, 70)])
				wall_visual.color = Color("59627a")
				_wall.add_child(wall_visual)
				_world.add_child(_wall)
				_wall_enemy = (load("res://scenes/enemies/ranged_originium_slug.tscn") \
					as PackedScene).instantiate() as Enemy
				_wall_enemy.initialize(
					load("res://data/enemies/ranged_originium_slug.tres"), _player)
				_wall_enemy.position = Vector2(820, 360)
				_container().add_child(_wall_enemy)
				_shots["wall_set"] = true
				_segment_start = _frame
			# 专用虫距玩家 260px（超射程会先接近）→ 等它进入射程开火，
			# 弹丸在墙前（x≈770）消失。
			if _frame - _segment_start > 240:
				var blocked := false
				var beyond := false
				for child: Node in _proj_container().get_children():
					var p := child as Node2D
					if p.global_position.x < 768.0 \
							and absf(p.global_position.y - 360.0) < 20.0:
						beyond = true
					if absf(p.global_position.x - 782.0) < 10.0 \
							and absf(p.global_position.y - 360.0) < 20.0:
						blocked = true
				if blocked and not beyond:
					_shot("wall_block_640")
					print("[P2E2P] 弹丸被墙阻挡（x≈772 消失，墙后无弹丸）")
					_poll_stage = 5
					_segment_start = _frame
				elif _frame - _segment_start > 600:
					printerr("[P2E2P][NG] 未捕获挡墙瞬间（beyond=%s）" % str(beyond))
					_shot("wall_block_640")
					_poll_stage = 5
					_segment_start = _frame
		5:
			# 升级暂停：弹丸冻结（位置 30 帧不变）→ 截图 → 恢复。
			_player.get("_stats").current_hp = _player.get_max_hp()
			var projectile := _on_screen_projectile()
			if projectile != null and _freeze_pos == Vector2.INF:
				_world.set_action_active(false)
				_hp_at_pause = _player.get_current_hp()
				_freeze_pos = projectile.global_position
				_shot("paused_freeze_640")
				_segment_start = _frame
			elif _freeze_pos != Vector2.INF and _frame - _segment_start > 30:
				var current := _proj_container()
				var still := false
				for child: Node in current.get_children():
					if (child as Node2D).global_position == _freeze_pos:
						still = true
				if still:
					print("[P2E2P] 暂停冻结确认（30 帧位置不变 %s，hp 保持 %.2f）"
						% [str(_freeze_pos), _player.get_current_hp()])
				else:
					printerr("[P2E2P][NG] 暂停期弹丸位置变化")
				_world.set_action_active(true)
				_freeze_pos = Vector2.INF
				_poll_stage = 6
				_segment_start = _frame
			elif _frame - _segment_start > 900 and _freeze_pos == Vector2.INF:
				printerr("[P2E2P][NG] 暂停段未观测到弹丸")
				_shot("paused_freeze_640")
				_poll_stage = 6
				_segment_start = _frame
		6:
			if _frame - _segment_start < 30:
				return
			# 800x600 窗口画面（keep+integer 黑边几何）。
			DisplayServer.window_set_size(Vector2i(800, 600))
			_poll_stage = 7
			_segment_start = _frame
		7:
			if _frame - _segment_start < 60:
				return
			_shot("window_800")
			printerr("[P2E2P] DONE ranged_seen=%s proj_seen=%s" % [
				str(_ranged_seen), str(_proj_seen)])
			quit(0)
