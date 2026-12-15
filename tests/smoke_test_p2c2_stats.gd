extends SceneTree
## P2-C2 运行时属性冒烟测试（S 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_stats.gd
##
## 夹具：玩家 A（属性结算单元验证）+ 玩家 B（移动/攻击/拾取行为验证）
## + HUD 场景直连（属性行方法验证）。fang.tres 全程只读。
##
## 覆盖：
## S1 初始值正确复制（8 项属性）
## S2 防御公式结算与返回值（统一公式，防 20 → 6 伤 5）
## S3 最大生命强化联动当前生命（回复同等数值、不越界、不重置）
## S4 攻击伤害强化 + stat_changed 信号
## S5 攻击间隔强化与下限钳制
## S6 范围/速度/拾取范围强化
## S7 负向最大生命变化钳制当前生命
## S8 玩家移动读取最新运行时速度
## S9 自动攻击读取最新伤害（强化后单次突刺击杀）
## S10 拾取范围强化真实生效（拾取区半径随属性更新）
## S11 fang.tres 全程不变（含本轮授权的攻距 44 基线）
## S12 HUD 属性行与生命条更新方法

var _frame: int = 0
var _fail_count: int = 0

var _data: OperatorData
var _player_a: OperatorPlayer
var _player_b: OperatorPlayer
var _slug_scene: PackedScene
var _enemy_data: EnemyData

var _health_signal_count: int = 0
var _damage_stat_signal_count: int = 0
var _move_start: Vector2
var _watch_enemy: Enemy
var _orb: ExperienceOrb
var _exp_before: int = 0


func _initialize() -> void:
	print("[P2C2S] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_setup_player_a()
			_check_initial_copy()       # S1
			_check_damage_formula()     # S2
		6:
			_check_upgrade_application()  # S3-S7
		8:
			_setup_player_b()
			_player_b.get_runtime_stats().move_speed = 240.0
			_move_start = _player_b.global_position
			Input.action_press("operator_move_right")
		20:
			Input.action_release("operator_move_right")
			_check_move_reads_runtime_speed()  # S8
		22:
			_setup_attack_readout_fixture()
		40:
			_check_attack_reads_runtime_damage()  # S9
		42:
			_setup_pickup_fixture()
		62:
			_check_pickup_radius_before()
		64:
			_player_b.get_runtime_stats().apply_upgrade(
				UpgradeData.EffectType.PICKUP_RANGE, 16.0
			)
		70:
			_check_pickup_radius_after()  # S10
		71:
			_check_lethal_clamp()         # S2b
		72:
			_check_fang_unchanged()       # S11
		74:
			_check_hud_methods()          # S12
			_finish()


func _setup_player_a() -> void:
	_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _data == null or _slug_scene == null or _enemy_data == null:
		_fail("夹具资源加载失败")
		_finish()
		return
	var scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	_player_a = scene.instantiate() as OperatorPlayer
	if _player_a == null:
		_fail("玩家 A 实例化失败")
		_finish()
		return
	_player_a.initialize(_data)
	root.add_child(_player_a)
	_player_a.global_position = Vector2(400, 300)
	var stats := _player_a.get_runtime_stats()
	stats.health_changed.connect(
		func(_cur: float, _max: float) -> void: _health_signal_count += 1
	)
	stats.stat_changed.connect(
		func(name: StringName) -> void:
			if name == &"attack_damage":
				_damage_stat_signal_count += 1
	)
	_pass("夹具就绪：玩家 A（属性单元验证）")


## S1：初始值正确复制（含本轮授权的攻距 44 与新增拾取范围 8）。
func _check_initial_copy() -> void:
	var stats := _player_a.get_runtime_stats()
	var ok: bool = absf(stats.max_hp - 100.0) < 0.01 \
			and absf(stats.current_hp - 100.0) < 0.01 \
			and absf(stats.move_speed - 120.0) < 0.01 \
			and absf(stats.defense - 20.0) < 0.01 \
			and absf(stats.attack_damage - 20.0) < 0.01 \
			and absf(stats.attack_interval - 1.2) < 0.01 \
			and absf(stats.attack_range - 44.0) < 0.01 \
			and absf(stats.pickup_range - 12.0) < 0.01
	if ok:
		_pass("S1 初始值正确复制：HP 100/100 速 120 防 20 攻 20 隔 1.2 程 44 拾取 12")
	else:
		_fail("S1 初始复制异常：HP %.0f/%.0f 速 %.0f 防 %.0f 攻 %.0f 隔 %.1f 程 %.0f 拾 %.0f" % [
			stats.current_hp, stats.max_hp, stats.move_speed, stats.defense,
			stats.attack_damage, stats.attack_interval, stats.attack_range,
			stats.pickup_range,
		])


## S2：统一防御公式（6 原始伤害 × 100/120 = 5），返回值与信号。
## （致命钳制验证放在套件末尾 _check_lethal_clamp，避免打乱后续 S3-S7 的 HP 基线。）
func _check_damage_formula() -> void:
	var stats := _player_a.get_runtime_stats()
	var final_damage := stats.apply_damage(6.0)
	if absf(final_damage - 5.0) < 0.01 and absf(stats.current_hp - 95.0) < 0.01:
		_pass("S2 防御公式结算：6 原始伤害 → %.1f 实伤，HP 95（防 20）" % final_damage)
	else:
		_fail("S2 公式异常：实伤 %.2f HP %.1f" % [final_damage, stats.current_hp])
	if _health_signal_count == 1:
		_pass("S2 health_changed 恰好发出 1 次")
	else:
		_fail("S2 health_changed 次数异常：%d" % _health_signal_count)


## S2b：致命伤害钳制（HP 不低于 0）。放在套件末尾执行，不影响前面基线。
func _check_lethal_clamp() -> void:
	var stats := _player_a.get_runtime_stats()
	var final_damage := stats.apply_damage(9999.0)
	if absf(stats.current_hp - 0.0) < 0.01:
		_pass("S2b 致命伤害钳制：HP 不低于 0（实伤 %.1f）" % final_damage)
	else:
		_fail("S2b HP 钳制异常：%.1f" % stats.current_hp)


## S3-S7：升级强化结算（不写回静态资源）。
## 玩家 A 在 S2 后状态：HP 95/100，攻 20，隔 1.2，程 44，速 120，拾取 12（P2-E6A）。
func _check_upgrade_application() -> void:
	var stats := _player_a.get_runtime_stats()
	# S3：最大生命 +15 → 当前生命回复同等数值且不越界（95 + 15 = 110 ≤ 115）。
	stats.apply_upgrade(UpgradeData.EffectType.MAX_HP, 15.0)
	if absf(stats.max_hp - 115.0) < 0.01 and absf(stats.current_hp - 110.0) < 0.01:
		_pass("S3 最大生命强化：max 115，当前生命 95→110（回复同等数值，不越界不重置）")
	else:
		_fail("S3 最大生命强化异常：max %.1f current %.1f" % [stats.max_hp, stats.current_hp])
	# S4：攻击伤害 +5 与信号（20 + 5 = 25）。
	stats.apply_upgrade(UpgradeData.EffectType.ATTACK_DAMAGE, 5.0)
	if absf(stats.attack_damage - 25.0) < 0.01 and _damage_stat_signal_count == 1:
		_pass("S4 攻击伤害强化：20→25（stat_changed 恰好 1 次）")
	else:
		_fail("S4 攻击伤害强化异常：%.1f 信号 %d" % [stats.attack_damage, _damage_stat_signal_count])
	# S5：攻击间隔 -0.1 生效（1.1）；超额强化被下限钳制（0.3）。
	stats.apply_upgrade(UpgradeData.EffectType.ATTACK_INTERVAL, 0.1)
	var after_first := stats.attack_interval
	stats.apply_upgrade(UpgradeData.EffectType.ATTACK_INTERVAL, 10.0)
	if absf(after_first - 1.1) < 0.01 and absf(stats.attack_interval - 0.3) < 0.01:
		_pass("S5 攻击间隔强化与下限钳制：1.2→1.1，超额后钳制 0.3（MIN_ATTACK_INTERVAL）")
	else:
		_fail("S5 攻击间隔异常：首次 %.2f 最终 %.2f" % [after_first, stats.attack_interval])
	# S6：范围/速度/拾取范围强化（44+4 / 120+8 / 12+8）。
	stats.apply_upgrade(UpgradeData.EffectType.ATTACK_RANGE, 4.0)
	stats.apply_upgrade(UpgradeData.EffectType.MOVE_SPEED, 8.0)
	stats.apply_upgrade(UpgradeData.EffectType.PICKUP_RANGE, 8.0)
	if absf(stats.attack_range - 48.0) < 0.01 and absf(stats.move_speed - 128.0) < 0.01 \
			and absf(stats.pickup_range - 20.0) < 0.01:
		_pass("S6 范围/速度/拾取范围强化生效：48 / 128 / 20")
	else:
		_fail("S6 强化异常：程 %.1f 速 %.1f 拾 %.1f" % [
			stats.attack_range, stats.move_speed, stats.pickup_range,
		])
	# S7：负向最大生命变化 → 当前生命钳制到新上限内（115-50=65，110→65）。
	stats.apply_upgrade(UpgradeData.EffectType.MAX_HP, -50.0)
	if absf(stats.max_hp - 65.0) < 0.01 and absf(stats.current_hp - 65.0) < 0.01 \
			and stats.current_hp <= stats.max_hp:
		_pass("S7 负向最大生命变化：max 65，当前生命钳制 110→65（current ≤ max）")
	else:
		_fail("S7 负向钳制异常：max %.1f current %.1f" % [stats.max_hp, stats.current_hp])


func _setup_player_b() -> void:
	var scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	_player_b = scene.instantiate() as OperatorPlayer
	if _player_b == null:
		_fail("玩家 B 实例化失败")
		_finish()
		return
	_player_b.initialize(_data)
	root.add_child(_player_b)
	_player_b.global_position = Vector2(200, 300)
	_pass("夹具就绪：玩家 B（行为验证）")


## S8：玩家移动读取最新运行时速度（240 × 12 帧 / 60 ≈ 48px，静态值 120 只有 24）。
func _check_move_reads_runtime_speed() -> void:
	var moved := _player_b.global_position.x - _move_start.x
	if moved > 40.0:
		_pass("S8 移动读取运行时速度：12 帧位移 %.1f px（240 速，静态 120 仅 24）" % moved)
	else:
		_fail("S8 移动异常：dx=%.1f（预期 >40）" % moved)


## S9 夹具：强化攻击伤害 50 + 缩短间隔，放一只 30HP 静止敌人在 30px。
func _setup_attack_readout_fixture() -> void:
	var stats := _player_b.get_runtime_stats()
	stats.attack_damage = 50.0
	stats.attack_interval = 0.4
	_watch_enemy = _spawn_static_slug(_player_b.global_position + Vector2(30, 0))


func _spawn_static_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## S9：单次突刺击杀（30 - 50 → 死）——证明攻击读取运行时伤害而非静态 20。
## 敌人被击杀后死亡动画结束会 queue_free，必须先验 valid 再读状态。
func _check_attack_reads_runtime_damage() -> void:
	if not is_instance_valid(_watch_enemy) or _watch_enemy.is_dead():
		_pass("S9 自动攻击读取运行时伤害：50 伤害单次突刺击杀 30HP 敌（静态 20 无法做到）")
	else:
		_fail("S9 敌人未死亡：HP=%.1f（伤害读取可能未走运行时属性）" % _watch_enemy.get_current_hp())


## S10 夹具：经验物品放在 24px（初始拾取半径 12 + 物品 8 = 20 < 24 拾不到；
## P2-E6A 基线 8→12，摆位同步外移保持"初始拾不到 / 强化后拾到"语义）。
func _setup_pickup_fixture() -> void:
	var orb_scene: PackedScene = load("res://scenes/pickups/experience_orb.tscn")
	_orb = orb_scene.instantiate() as ExperienceOrb
	_orb.setup(1)
	root.add_child(_orb)
	_orb.global_position = _player_b.global_position + Vector2(24, 0)
	_exp_before = _player_b.get_experience_manager().current_experience


func _check_pickup_radius_before() -> void:
	if is_instance_valid(_orb) and not _orb.is_picked_up():
		_pass("S10 前置：24px 处物品未被拾取（初始拾取范围 12，覆盖半径 20 < 24）")
	else:
		_fail("S10 前置异常：物品被提前拾取")


## S10：拾取范围强化 +16 → 28 → 覆盖半径 36 > 24 → 自动拾取。
func _check_pickup_radius_after() -> void:
	var picked: bool = is_instance_valid(_orb) and _orb.is_picked_up()
	var exp_now := _player_b.get_experience_manager().current_experience
	if picked and exp_now == _exp_before + 1:
		_pass("S10 拾取范围强化真实生效：12→28，24px 物品被拾取，经验 +1")
	else:
		_fail("S10 拾取异常：picked=%s exp=%d（预期拾取且 %d+1）" % [
			str(picked), exp_now, _exp_before,
		])


## S11：fang.tres 全程不变（数值为本轮授权基线：攻距 44 近战校正）。
func _check_fang_unchanged() -> void:
	var reloaded := load("res://data/operators/fang.tres") as OperatorData
	if reloaded != null and reloaded == _data \
			and absf(reloaded.max_hp - 100.0) < 0.01 \
			and absf(reloaded.attack_damage - 20.0) < 0.01 \
			and absf(reloaded.defense - 20.0) < 0.01 \
			and absf(reloaded.move_speed - 120.0) < 0.01 \
			and absf(reloaded.attack_interval - 1.2) < 0.01 \
			and absf(reloaded.attack_range - 44.0) < 0.01:
		_pass("S11 fang.tres 全程不变（含授权攻距 44 基线，升级未写回静态资源）")
	else:
		_fail("S11 静态资源被污染或基线异常")


## S12：HUD 属性行与生命条更新方法。
func _check_hud_methods() -> void:
	var hud_scene: PackedScene = load("res://scenes/ui/hud.tscn")
	var hud := hud_scene.instantiate() as GameHUD
	root.add_child(hud)
	hud.update_combat_stats(25.0, 48.0, 128.0)
	var stats_label := hud.get_node("%StatsLabel") as Label
	var stats_ok: bool = stats_label.text.contains("25") \
			and stats_label.text.contains("48") and stats_label.text.contains("128")
	if stats_ok:
		_pass("S12 HUD 属性行更新：\"%s\"" % stats_label.text)
	else:
		_fail("S12 属性行异常：\"%s\"" % stats_label.text)
	hud.update_health(110.0, 115.0)
	var health_label := hud.get_node("%HealthLabel") as Label
	if health_label.text.contains("110") and health_label.text.contains("115"):
		_pass("S12 HUD 生命条随最大生命强化更新：\"%s\"" % health_label.text)
	else:
		_fail("S12 生命条异常：\"%s\"" % health_label.text)
	hud.queue_free()


func _pass(message: String) -> void:
	print("[P2C2S][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2S][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2S] 全部通过")
	else:
		printerr("[P2C2S] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
