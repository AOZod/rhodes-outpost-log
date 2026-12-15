extends SceneTree
## P2-C2 近战校正冒烟测试（M 组）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_melee.gd
##
## 夹具：独立玩家 + 静止敌人（target=null 不追逐不接触）。
## 通过 runtime_stats 将攻击间隔调为 0.5s 获得确定性时序（同时验证
## 攻击读取运行时属性）；突刺三段（伸出 0.08s ≈ 5 帧 / 保持 / 收回）。
##
## 覆盖：
## M1 近战校正落位：fang.tres 与运行时属性攻击范围 = 44
## M2 范围内自动攻击生效（伤害来自运行时属性）
## M3 范围外（60px > 44）不受伤
## M4 突刺动作出现与结束（SpearFx 可见性 + thrust 状态机）
## M5 命中判定与突刺时机对应（起始帧无伤、突刺到位帧扣血）
## M6 突刺期间目标死亡：不产生额外伤害（died 恰好 1 次）
## M7 突刺期间目标离开有效距离：挥空无伤害
## M8 暂停停止攻击（行动开关冻结 + 突刺中途取消 + 恢复前零攻击）
## M9 恢复行动后攻击正常

var _frame: int = 0
var _fail_count: int = 0

var _player: OperatorPlayer
var _data: OperatorData
var _slug_scene: PackedScene
var _enemy_data: EnemyData

# 攻击事件观察模式（attack_started 信号回调按模式处置）。
enum Mode { WATCH, KILL, LEAVE, CANCEL }
var _mode: Mode = Mode.WATCH

var _attack_count: int = 0
var _attack_count_at_cancel: int = 0
var _died_count: int = 0
var _attack_frames: Array[int] = []

var _enemy_near: Enemy
var _enemy_far: Enemy
var _enemy_out: Enemy
var _enemy_pause: Enemy


func _initialize() -> void:
	print("[P2C2M] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_setup()
		7:
			_check_thrust_started_no_damage()
		13:
			_check_strike_landed()
		25:
			_check_thrust_finished()
		33:
			_mode = Mode.KILL
			_arm_death_watch()
		45:
			_check_no_damage_after_target_death()
		50:
			_mode = Mode.LEAVE
			_spawn_enemy_out()
		76:
			_check_whiff_after_target_left()
		80:
			_check_far_enemy_untouched()
		85:
			_mode = Mode.CANCEL
			_spawn_enemy_pause()
		101:
			_check_pause_cancels_thrust()
		137:
			_check_pause_stops_attacks()
		140:
			_player.set_actions_enabled(true)
		180:
			_check_attack_resumes()
		185:
			_finish()


func _setup() -> void:
	_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _data == null or _slug_scene == null or _enemy_data == null:
		_fail("夹具资源加载失败")
		_finish()
		return
	var scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	_player = scene.instantiate() as OperatorPlayer
	if _player == null:
		_fail("玩家实例化失败")
		_finish()
		return
	_player.initialize(_data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 300)
	# M1：近战校正落位——静态数据与运行时属性一致为 44。
	if absf(_data.attack_range - 44.0) < 0.01:
		_pass("M1 fang.tres 攻击范围已校正为 44（近战长枪）")
	else:
		_fail("M1 fang.tres 攻击范围异常：%.1f（预期 44）" % _data.attack_range)
	var stats := _player.get_runtime_stats()
	if absf(stats.attack_range - 44.0) < 0.01:
		_pass("M1 运行时属性攻击范围 = 44（初始拷贝正确）")
	else:
		_fail("M1 运行时攻击范围异常：%.1f" % stats.attack_range)
	# 缩短攻击间隔获得确定性时序（同时验证攻击读取运行时属性）。
	stats.attack_interval = 0.5
	_enemy_near = _spawn_static_slug(_player.global_position + Vector2(30, 0))
	_enemy_far = _spawn_static_slug(_player.global_position + Vector2(60, 0))
	_player.get_auto_attack().attack_started.connect(_on_attack_started)
	_pass("夹具就绪：近敌 30px / 远敌 60px，攻击间隔 0.5s")


func _spawn_static_slug(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_enemy_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


## attack_started 观察回调：记录计数并按当前模式一次性处置目标
##（处置后立刻回到 WATCH，避免恢复行动后的新攻击被旧模式重复处置）。
func _on_attack_started(target: Enemy) -> void:
	_attack_count += 1
	_attack_frames.append(_frame)
	match _mode:
		Mode.KILL:
			target.die()
			_mode = Mode.WATCH
		Mode.LEAVE:
			target.global_position = _player.global_position + Vector2(240, 0)
			_mode = Mode.WATCH
		Mode.CANCEL:
			_attack_count_at_cancel = _attack_count
			_player.set_actions_enabled(false)
			_mode = Mode.WATCH
		_:
			pass


## M4a/M5a：突刺已开始（动作可见）但命中尚未结算（起始帧无伤）。
func _check_thrust_started_no_damage() -> void:
	var attack := _player.get_auto_attack()
	if attack.is_thrust_active():
		_pass("M4a 突刺动作进行中（thrust 状态机 EXTEND）")
	else:
		_fail("M4a 突刺未进入进行状态")
	var spear := attack.get_node("Aim/SpearFx") as Sprite2D
	if spear.visible:
		_pass("M4a 长枪突刺特效可见（SpearFx）")
	else:
		_fail("M4a 长枪特效不可见")
	if absf(_enemy_near.get_current_hp() - 30.0) < 0.01:
		_pass("M5a 命中判定与突刺时机对应：突刺起始帧目标无伤（HP 30）")
	else:
		_fail("M5a 起始帧已扣血：HP=%.1f（预期 30，伤害应发生在突刺到位瞬间）" % _enemy_near.get_current_hp())


## M2/M5b：突刺到位瞬间结算命中（伤害来自运行时属性 20）。
func _check_strike_landed() -> void:
	if absf(_enemy_near.get_current_hp() - 10.0) < 0.01:
		_pass("M2/M5b 突刺到位命中：30→10（运行时伤害 20，时机 = 伸出阶段末）")
	else:
		_fail("M2/M5b 命中异常：HP=%.1f（预期 10）" % _enemy_near.get_current_hp())


## M4b：突刺三段走完，长枪收回隐藏。
func _check_thrust_finished() -> void:
	var attack := _player.get_auto_attack()
	if not attack.is_thrust_active():
		_pass("M4b 突刺动作结束（状态机复位）")
	else:
		_fail("M4b 突刺未结束")
	var spear := attack.get_node("Aim/SpearFx") as Sprite2D
	if not spear.visible:
		_pass("M4b 长枪特效已收回隐藏")
	else:
		_fail("M4b 长枪特效仍可见")


## M6 前置：挂接死亡信号计数。
func _arm_death_watch() -> void:
	_died_count = 0
	_enemy_near.died.connect(func(_enemy: Enemy) -> void: _died_count += 1)


## M7 夹具：在 40px（44 范围内）放目标，供"突刺期间离开距离"验证。
func _spawn_enemy_out() -> void:
	_enemy_out = _spawn_static_slug(_player.global_position + Vector2(40, 0))


## M8 夹具：在 30px 放目标，供"暂停取消突刺/冻结攻击"验证。
func _spawn_enemy_pause() -> void:
	_enemy_pause = _spawn_static_slug(_player.global_position + Vector2(30, 0))


## M6：突刺期间目标被击杀后，命中判定跳过——无额外伤害（died 恰好 1 次）。
func _check_no_damage_after_target_death() -> void:
	# 敌人死亡动画（0.15s）已结束并 queue_free，必须先验 valid 再读状态。
	if not is_instance_valid(_enemy_near) or _enemy_near.is_dead():
		_pass("M6 突刺期间目标死亡（attack_started 处置 die()）")
	else:
		_fail("M6 目标未死亡：HP=%.1f" % _enemy_near.get_current_hp())
	if _died_count == 1:
		_pass("M6 目标死亡后无额外伤害：died 信号恰好 1 次（到位判定跳过死亡目标）")
	else:
		_fail("M6 死亡信号异常：%d（预期 1）" % _died_count)


## M7：突刺期间目标被挪出有效距离 → 挥空，不产生伤害。
func _check_whiff_after_target_left() -> void:
	if _enemy_out == null or not is_instance_valid(_enemy_out):
		_fail("M7 敌人引用失效")
		return
	if not _enemy_out.is_dead() and absf(_enemy_out.get_current_hp() - 30.0) < 0.01:
		_pass("M7 目标离开有效距离后挥空：敌人满血存活（HP 30）")
	else:
		_fail("M7 挥空判定异常：HP=%.1f" % _enemy_out.get_current_hp())


## M3：60px 超出 44 攻击范围，全程未被索敌。
func _check_far_enemy_untouched() -> void:
	if not _enemy_far.is_dead() and absf(_enemy_far.get_current_hp() - 30.0) < 0.01:
		_pass("M3 范围外目标不受伤：60px 敌人全程满血（范围 44）")
	else:
		_fail("M3 范围外受击：HP=%.1f" % _enemy_far.get_current_hp())


## M8a：行动开关在突刺进行中关闭 → 突刺立即取消。
func _check_pause_cancels_thrust() -> void:
	var attack := _player.get_auto_attack()
	if not attack.is_thrust_active():
		_pass("M8a 暂停取消进行中的突刺（状态机即时复位）")
	else:
		_fail("M8a 暂停后突刺仍在进行")
	var spear := attack.get_node("Aim/SpearFx") as Sprite2D
	if not spear.visible:
		_pass("M8a 长枪特效随取消隐藏")
	else:
		_fail("M8a 长枪特效未隐藏")
	if not attack.is_enabled():
		_pass("M8a 攻击组件已冻结（is_enabled=false）")
	else:
		_fail("M8a 攻击组件未冻结")


## M8b：暂停期间长时间无任何新攻击（冷却冻结 + 索敌停止）。
func _check_pause_stops_attacks() -> void:
	if _enemy_pause == null or not is_instance_valid(_enemy_pause):
		_fail("M8b 敌人引用失效")
		return
	if _attack_count == _attack_count_at_cancel:
		_pass("M8b 暂停期间零攻击：%d→%d（39 帧无新突刺）" % [
			_attack_count_at_cancel, _attack_count,
		])
	else:
		_fail("M8b 暂停期间仍攻击：%d→%d" % [_attack_count_at_cancel, _attack_count])
	if not _enemy_pause.is_dead() and absf(_enemy_pause.get_current_hp() - 30.0) < 0.01:
		_pass("M8b 范围内敌人在暂停期间满血（HP 30）")
	else:
		_fail("M8b 暂停期间敌人受击：HP=%.1f" % _enemy_pause.get_current_hp())


## M9：恢复行动后攻击正常（冷却解冻、命中结算）。
func _check_attack_resumes() -> void:
	if _enemy_pause != null and is_instance_valid(_enemy_pause) \
			and absf(_enemy_pause.get_current_hp() - 10.0) < 0.01:
		_pass("M9 恢复行动后攻击正常：30→10（突刺命中恢复结算）")
	else:
		_fail("M9 恢复后攻击异常：HP=%.1f" % _enemy_pause.get_current_hp())


func _pass(message: String) -> void:
	print("[P2C2M][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2M][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2M] 全部通过")
	else:
		printerr("[P2C2M] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
