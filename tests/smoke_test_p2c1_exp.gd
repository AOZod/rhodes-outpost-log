extends SceneTree
## P2-C1 经验系统冒烟测试：经验物品（A 组）+ 经验/等级逻辑（B 组）
## + 敌人死亡立即注销存活计数（D23 单元部分）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c1_exp.gd
##
## 夹具：一个存活玩家（真实 operator_player.tscn，含 Experience 组件）；
## 经验物品为真实 experience_orb.tscn；计数夹具为真实 EnemyContainer + Enemy。
##
## 覆盖：
## A2 经验数量注入 / A3 接触拾取 / A4 拾取后删除 / A5 禁止重复拾取 /
## A6 玩家死亡不拾取
## B7 经验增加 / B8 达阈升级 / B9 升级扣经验 / B10 溢出结转（任务书原例）/
## B11 大额连续升级 / B12 新等级阈值公式 / B13 静态 OperatorData 不被修改 /
## 玩家死亡后经验添加被拒绝
## D23 死亡瞬间立即注销 + 幂等 + 退出树无双重递减
## 经验升级公式验证：next = 10 + (level - 1) * 5
## A7 拾取半径边界组（P2-E6A，默认 8→12）：
## - 默认拾取半径 = 12（运行时常量）；
## - 内点拾取：orb 距玩家 10px（< 12 拾取圈内）→ 拾取 + 经验入账 + 物品删除；
## - 外点不拾取：orb 距玩家 26px（> 12+8=20px 组合边界）→ 不拾取 + 经验不变
##   + 物品仍存在未被拾取。
## 边界定义说明（遵循实际实现）：拾取判定是玩家侧 PickupArea（半径 =
## pickup_range 的圆）与 orb 自身碰撞体（半径 8px 的圆）之间的物理 overlap，
## 无手动距离判断与浮点容差——有效中心距边界 = pickup_range + 8。
## 因此不在恰 12px / 恰 20px 摆位（离散物理下边缘点无稳定判定），
## 以明显内点 / 明显外点夹逼验证。

var _frame: int = 0
var _fail_count: int = 0

var _player: OperatorPlayer
var _fang_data: OperatorData
var _orb_scene: PackedScene

# 拾取夹具状态。
var _exp_signal_count: int = 0
var _level_signal_count: int = 0
var _exp_before: int = 0
var _orb_first: ExperienceOrb

# A7 边界组夹具：独立存活玩家（既有玩家在 A6 阶段已死亡）。
var _player_boundary: OperatorPlayer
var _orb_inner: ExperienceOrb
var _orb_outer: ExperienceOrb
var _exp_before_boundary: int = 0

# 计数注销夹具。
var _container: EnemyContainer
var _victim: Enemy
var _slug_scene: PackedScene
var _enemy_data: EnemyData

# 玩家死亡后的经验快照（A6）。
var _exp_snapshot_dead: int = 0
var _orb_dead: ExperienceOrb


func _initialize() -> void:
	print("[P2CE] Godot version: ", Engine.get_version_info()["string"])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_setup_fixtures()
			if _fail_count > 0:
				_finish()
				return
			_check_orb_setup()
			_spawn_orb_at_player()
			_setup_container_fixture()
		20:
			_check_first_pickup()
			_check_container_unregister_immediate()
			_check_container_unregister_idempotent()
		25:
			_setup_double_pickup_orb()
		44:
			_setup_manager_signals()
		45:
			_check_double_pickup()
			_check_container_no_double_decrement()
		46:
			_check_experience_add()
		47:
			_check_level_up()
		50:
			_setup_dead_player_pickup()
		90:
			_check_dead_player_no_pickup()
		110:
			_check_overflow_taskbook_example()
		120:
			_check_multi_level_and_thresholds()
		130:
			_check_operator_data_unchanged()
			_check_dead_rejects_experience()
		140:
			_setup_boundary_pickup()
		160:
			_check_boundary_pickup()
			_finish()


## 加载资源并构建玩家（真实场景，含 ExperienceManager 子组件）。
func _setup_fixtures() -> void:
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_orb_scene = load("res://scenes/pickups/experience_orb.tscn") as PackedScene
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_enemy_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	if _fang_data == null or _orb_scene == null or _slug_scene == null or _enemy_data == null:
		_fail("夹具资源加载失败")
		_finish()
		return
	var player_scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	_player = player_scene.instantiate() as OperatorPlayer
	if _player == null:
		_fail("玩家实例化失败")
		_finish()
		return
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(400, 200)
	_pass("夹具就绪：存活玩家（含 Experience 组件）")


## A2：经验数量注入（默认 1 / setup 覆写 / 负值钳制为 0）。
func _check_orb_setup() -> void:
	var orb_default := _orb_scene.instantiate() as ExperienceOrb
	var orb_custom := _orb_scene.instantiate() as ExperienceOrb
	if orb_default == null or orb_custom == null:
		_fail("A2 经验物品实例化失败")
		return
	var default_amount := orb_default.experience_amount
	orb_custom.setup(5)
	var custom_amount := orb_custom.experience_amount
	orb_custom.setup(-3)
	var clamped_amount := orb_custom.experience_amount
	orb_default.free()
	orb_custom.free()
	if default_amount == 1:
		_pass("A2 默认经验数量 = 1")
	else:
		_fail("A2 默认经验数量异常：%d（预期 1）" % default_amount)
	if custom_amount == 5:
		_pass("A2 setup(5) 注入经验数量 = 5")
	else:
		_fail("A2 setup 注入异常：%d（预期 5）" % custom_amount)
	if clamped_amount == 0:
		_pass("A2 负值被钳制为 0")
	else:
		_fail("A2 负值钳制异常：%d（预期 0）" % clamped_amount)


## 在玩家脚下放置一个经验物品（物理自动拾取路径）。
func _spawn_orb_at_player() -> void:
	_orb_first = _orb_scene.instantiate() as ExperienceOrb
	root.add_child(_orb_first)
	_orb_first.global_position = _player.global_position
	_exp_before = _player.get_experience_manager().current_experience


## A3/A4：接触拾取成功、经验入账、物品播放消失动画后删除。
func _check_first_pickup() -> void:
	var manager := _player.get_experience_manager()
	var delta := manager.current_experience - _exp_before
	if delta == 1:
		_pass("A3 玩家接触经验物品自动拾取，经验 +1（当前 %d）" % manager.current_experience)
	else:
		_fail("A3 拾取异常：经验增量 %d（预期 1）" % delta)
	if not is_instance_valid(_orb_first):
		_pass("A4 拾取后经验物品已删除（消失动画结束 queue_free）")
	else:
		_fail("A4 拾取后物品未删除：picked=%s" % str(_orb_first.is_picked_up()))


## D23a：die() 同帧立即注销（不等死亡动画结束）。
func _check_container_unregister_immediate() -> void:
	if _container == null or _victim == null:
		return
	_victim.die()
	if _container.get_enemy_count() == 0:
		_pass("D23a 敌人 die() 同帧立即退出存活计数（1→0，未等死亡动画）")
	else:
		_fail("D23a 死亡立即注销异常：count=%d（预期 0）" % _container.get_enemy_count())


## D23b：重复 die() 幂等，不重复注销。
func _check_container_unregister_idempotent() -> void:
	if _container == null or _victim == null:
		return
	_victim.die()
	if _container.get_enemy_count() == 0:
		_pass("D23b 重复 die() 幂等：计数仍为 0")
	else:
		_fail("D23b 重复注销异常：count=%d（预期 0）" % _container.get_enemy_count())


## A5 夹具：手动双触发拾取（同帧两次 _on_body_entered）。
func _setup_double_pickup_orb() -> void:
	var orb := _orb_scene.instantiate() as ExperienceOrb
	orb.setup(5)
	root.add_child(orb)
	orb.global_position = _player.global_position
	_exp_before = _player.get_experience_manager().current_experience
	_exp_signal_count = 0
	_player.get_experience_manager().experience_changed.connect(
		func(_cur: int, _req: int) -> void: _exp_signal_count += 1
	)
	# 同帧手动触发两次拾取入口（模拟信号重复/物理重复检测）。
	# P2-C2 适配：拾取判定改为玩家侧 PickupArea → orb.try_collect()，
	# 入口更名，幂等语义不变；断言本体（只入账一次+信号 1 次）无删减。
	orb.try_collect(_player)
	orb.try_collect(_player)


## A5：只入账一次；信号只发一次。
func _check_double_pickup() -> void:
	var manager := _player.get_experience_manager()
	var delta := manager.current_experience - _exp_before
	if delta == 5:
		_pass("A5 双触发拾取只入账一次（+5，预期 %d）" % manager.current_experience)
	else:
		_fail("A5 重复拾取异常：经验增量 %d（预期恰好 5）" % delta)
	if _exp_signal_count == 1:
		_pass("A5 experience_changed 信号恰好发出 1 次（无重复信号重复添加）")
	else:
		_fail("A5 信号次数异常：%d（预期 1）" % _exp_signal_count)


## D23c：死亡敌人 queue_free 退出树后计数仍为 0（无双重递减）。
func _check_container_no_double_decrement() -> void:
	if _container == null:
		return
	if _container.get_enemy_count() == 0 and not is_instance_valid(_victim):
		_pass("D23c 死亡动画结束退出树后计数仍为 0（退出树无双重递减）")
	else:
		_fail("D23c 退出树计数异常：count=%d victim_valid=%s" % [
			_container.get_enemy_count(), str(is_instance_valid(_victim)),
		])


## A6 夹具：玩家死亡后在脚下放经验物品。
func _setup_dead_player_pickup() -> void:
	_player.die()
	_exp_snapshot_dead = _player.get_experience_manager().current_experience
	_orb_dead = _orb_scene.instantiate() as ExperienceOrb
	_orb_dead.setup(3)
	root.add_child(_orb_dead)
	_orb_dead.global_position = _player.global_position


## A6：死亡玩家不拾取（经验不变、物品未被拾取且仍存在）。
func _check_dead_player_no_pickup() -> void:
	var manager := _player.get_experience_manager()
	if manager.current_experience == _exp_snapshot_dead:
		_pass("A6 玩家死亡后经验不增加（保持 %d）" % manager.current_experience)
	else:
		_fail("A6 死亡后仍获得经验：%d → %d" % [
			_exp_snapshot_dead, manager.current_experience,
		])
	if is_instance_valid(_orb_dead) and not _orb_dead.is_picked_up():
		_pass("A6 死亡玩家脚下的经验物品未被拾取、仍存在")
	else:
		_fail("A6 物品状态异常：valid=%s picked=%s" % [
			str(is_instance_valid(_orb_dead)),
			str(_orb_dead.is_picked_up()) if is_instance_valid(_orb_dead) else "?",
		])
	if not _player.collect_experience(3):
		_pass("A6 collect_experience 对死亡玩家返回 false")
	else:
		_fail("A6 死亡玩家 collect_experience 应返回 false")


## 计数注销夹具：真实容器 + 真实敌人。
func _setup_container_fixture() -> void:
	_container = EnemyContainer.new()
	root.add_child(_container)
	_victim = _slug_scene.instantiate() as Enemy
	_victim.initialize(_enemy_data, null)
	_container.add_child(_victim)
	if _container.get_enemy_count() == 1:
		_pass("计数夹具：容器内敌人计数 = 1")
	else:
		_fail("计数夹具异常：count=%d（预期 1）" % _container.get_enemy_count())


## B 组前置：挂接信号计数（此前经验变化已发生，不影响后续断言）。
func _setup_manager_signals() -> void:
	_level_signal_count = 0
	_player.get_experience_manager().level_changed.connect(
		func(_lvl: int) -> void: _level_signal_count += 1
	)


## B7：经验正常增加（当前 6/10 → +3 → 9/10，仍未升级）。
func _check_experience_add() -> void:
	var manager := _player.get_experience_manager()
	manager.add_experience(3)
	if manager.current_experience == 9 and manager.current_level == 1 \
			and manager.experience_to_next_level == 10:
		_pass("B7 经验增加：%d/10（等级 %d，未达阈值不升级）" % [
			manager.current_experience, manager.current_level,
		])
	else:
		_fail("B7 经验增加异常：exp=%d lvl=%d req=%d" % [
			manager.current_experience, manager.current_level,
			manager.experience_to_next_level,
		])


## B8/B9：达到阈值升级并扣除（9+1=10 ≥ 10 → 2 级 0/15）。
func _check_level_up() -> void:
	var manager := _player.get_experience_manager()
	manager.add_experience(1)
	if manager.current_level == 2 and manager.current_experience == 0 \
			and manager.experience_to_next_level == 15 and _level_signal_count == 1:
		_pass("B8/B9 达阈升级并扣除：0/15（2 级，level_changed 恰好 1 次）")
	else:
		_fail("B8/B9 升级异常：lvl=%d exp=%d req=%d 信号=%d" % [
			manager.current_level, manager.current_experience,
			manager.experience_to_next_level, _level_signal_count,
		])


## B10：溢出结转（任务书原例：8/10 + 5 → 2 级 3/15），经验永不为负。
func _check_overflow_taskbook_example() -> void:
	var mgr := ExperienceManager.new()
	mgr.add_experience(8)
	mgr.add_experience(5)
	if mgr.current_level == 2 and mgr.current_experience == 3 \
			and mgr.experience_to_next_level == 15:
		_pass("B10 溢出结转（任务书原例）：8/10 +5 → 2 级 3/15")
	else:
		_fail("B10 溢出结转异常：lvl=%d exp=%d req=%d" % [
			mgr.current_level, mgr.current_experience, mgr.experience_to_next_level,
		])
	if mgr.current_experience >= 0:
		_pass("B10 经验不为负：current=%d" % mgr.current_experience)
	else:
		_fail("B10 经验出现负数：%d" % mgr.current_experience)
	mgr.free()


## B11/B12：大额经验连续升级 + 新等级阈值公式 10 + (level-1)*5。
func _check_multi_level_and_thresholds() -> void:
	var mgr := ExperienceManager.new()
	mgr.add_experience(40)
	# 0/10 +40：40≥10 → 2 级余 30；30≥15 → 3 级余 15；15<20 停。
	if mgr.current_level == 3 and mgr.current_experience == 15 \
			and mgr.experience_to_next_level == 20:
		_pass("B11 单次 40 经验连续升级：1→3 级，余 15/20")
	else:
		_fail("B11 连续升级异常：lvl=%d exp=%d req=%d" % [
			mgr.current_level, mgr.current_experience, mgr.experience_to_next_level,
		])
	mgr.add_experience(5)
	# 15+5=20 ≥ 20 → 4 级 0/25（阈值 10 + 3*5）。
	if mgr.current_level == 4 and mgr.current_experience == 0 \
			and mgr.experience_to_next_level == 25:
		_pass("B12 新等级阈值公式：3 级阈值 20、4 级阈值 25（10+(level-1)*5）")
	else:
		_fail("B12 阈值公式异常：lvl=%d exp=%d req=%d" % [
			mgr.current_level, mgr.current_experience, mgr.experience_to_next_level,
		])
	mgr.free()


## B13：运行时成长不写回静态 OperatorData（资源字段保持原值）。
func _check_operator_data_unchanged() -> void:
	if _fang_data.max_hp == 100.0 and _fang_data.attack_damage == 20.0 \
			and _fang_data.defense == 20.0 and _fang_data.move_speed == 120.0:
		_pass("B13 静态 OperatorData 未被运行时成长修改（HP/攻/防/速原值）")
	else:
		_fail("B13 静态数据被污染：HP=%.0f 攻=%.0f 防=%.0f 速=%.0f" % [
			_fang_data.max_hp, _fang_data.attack_damage,
			_fang_data.defense, _fang_data.move_speed,
		])
	var reloaded := load("res://data/operators/fang.tres") as OperatorData
	if reloaded != null and reloaded == _fang_data and reloaded.max_hp == 100.0:
		_pass("B13 fang.tres 磁盘值未被改写（内存引用一致且 HP=100）")
	else:
		_fail("B13 fang.tres 资源异常")


## 玩家死亡后（A6 阶段已 die），manager 层拒绝一切新经验。
func _check_dead_rejects_experience() -> void:
	var manager := _player.get_experience_manager()
	var before := manager.current_experience
	manager.add_experience(100)
	if manager.current_experience == before:
		_pass("玩家死亡后 add_experience 被拒绝（%d → %d）" % [before, before])
	else:
		_fail("死亡后仍添加经验：%d → %d" % [before, manager.current_experience])


## A7 夹具：独立存活玩家 + 内点（10px）/外点（26px）各一枚经验球。
## 摆位依据：内点 10 < 拾取半径 12（拾取圈内必 overlap）；
## 外点 26 > 12+8=20（组合边界外必无 overlap）。
func _setup_boundary_pickup() -> void:
	var player_scene: PackedScene = load("res://scenes/actors/operator_player.tscn")
	_player_boundary = player_scene.instantiate() as OperatorPlayer
	if _player_boundary == null:
		_fail("A7 边界玩家实例化失败")
		return
	_player_boundary.initialize(_fang_data)
	root.add_child(_player_boundary)
	_player_boundary.global_position = Vector2(400, 320)
	_orb_inner = _orb_scene.instantiate() as ExperienceOrb
	_orb_outer = _orb_scene.instantiate() as ExperienceOrb
	if _orb_inner == null or _orb_outer == null:
		_fail("A7 经验物品实例化失败")
		return
	root.add_child(_orb_inner)
	root.add_child(_orb_outer)
	_orb_inner.global_position = _player_boundary.global_position + Vector2(10, 0)
	_orb_outer.global_position = _player_boundary.global_position + Vector2(26, 0)
	_exp_before_boundary = _player_boundary.get_experience_manager().current_experience
	var radius: float = _player_boundary.get_runtime_stats().pickup_range
	if absf(radius - 12.0) < 0.01:
		_pass("A7a 边界玩家默认拾取半径 = 12（P2-E6A）")
	else:
		_fail("A7a 默认拾取半径异常：%.1f（预期 12）" % radius)


## A7b-f：内点拾取（经验 +1、物品删除）、外点不拾取（经验不变、物品仍在）。
func _check_boundary_pickup() -> void:
	var manager := _player_boundary.get_experience_manager()
	var delta := manager.current_experience - _exp_before_boundary
	if delta == 1:
		_pass("A7b 内点（10px < 12）经验球被拾取，经验恰好 +1（当前 %d）" % manager.current_experience)
	else:
		_fail("A7b 内点拾取异常：经验增量 %d（预期 1）" % delta)
	if not is_instance_valid(_orb_inner):
		_pass("A7c 内点经验球拾取后已删除（生命周期不受半径调整影响）")
	else:
		_fail("A7c 内点物品未删除：picked=%s" % str(_orb_inner.is_picked_up()))
	if manager.current_experience == _exp_before_boundary + 1:
		_pass("A7d 外点（26px > 20 组合边界）经验球未入账（经验无变化）")
	else:
		_fail("A7d 外点被误拾取：经验 %d（预期 %d）" % [
			manager.current_experience, _exp_before_boundary + 1,
		])
	if is_instance_valid(_orb_outer) and not _orb_outer.is_picked_up():
		_pass("A7e 外点经验球未被拾取、仍存在")
	else:
		_fail("A7e 外点物品状态异常：valid=%s" % str(is_instance_valid(_orb_outer)))


func _pass(message: String) -> void:
	print("[P2CE][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2CE][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2CE] 全部通过")
	else:
		printerr("[P2CE] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
