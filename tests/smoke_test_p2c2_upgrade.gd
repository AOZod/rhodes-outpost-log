extends SceneTree
## P2-C2 升级系统集成冒烟测试（U 组）：主场景全链路。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2c2_upgrade.gd
##
## 夹具：完整 main.tscn（真实装配链：ExperienceManager.level_changed →
## UpgradeController → 三选一面板 → OperatorRuntimeStats → HUD）。
## 刷怪间隔调大 + 手动投放一只贴身敌人，排除随机干扰。
##
## 覆盖：
## U1 升级事件触发界面并暂停战斗 / U2 三个候选有效且互不重复
## U3 暂停覆盖：玩家冻结/敌人冻结/刷怪停止/接触伤害冻结/界面可操作
## U4 选择恰好应用一次 + 属性真实变化 + HUD 同步 / U5 会话结束恢复战斗
## U6 连续升级逐次显示（一次 +40 经验两级）且队列清空后恢复
## U7 已达上限不出现 + 候选池不足时降级显示
## U8 候选池全满：不弹窗、不暂停
## U9 玩家死亡取消后续强化（失败后不获得强化、不恢复行动）
## U10 重复选择信号不重复应用

var _frame: int = 0
var _fail_count: int = 0

var _player: OperatorPlayer
var _world: GameWorld
var _spawner: EnemySpawner
var _hud: GameHUD
var _panel: UpgradePanel
var _controller: UpgradeController
var _exp_manager: ExperienceManager
var _contact_enemy: Enemy

var _applied_count: int = 0
var _started_count: int = 0
var _finished_count: int = 0
var _cancelled_count: int = 0

var _move_start: Vector2
var _enemy_pos_at_freeze: Vector2
var _chosen: UpgradeData
var _stats_snapshot: Dictionary = {}


func _initialize() -> void:
	print("[P2C2U] Godot version: ", Engine.get_version_info()["string"])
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
			_check_pool_ready()
		7:
			_setup_contact_enemy()
		12:
			_check_contact_first_hit()
		15:
			_trigger_level_up(10)
		16:
			_check_panel_opened_and_paused()   # U1 + U2
		17:
			_check_card_structure_and_focus()  # C1/C1b/C1c/C2（P2-F4-B 卡片化）
		18:
			_move_start = _player.global_position
			_enemy_pos_at_freeze = _contact_enemy.global_position
			Input.action_press("operator_move_right")
		19:
			_check_card_focus_nav_down()       # C3 方向键焦点导航
		38:
			Input.action_release("operator_move_right")
			_check_frozen_during_pause()       # U3a/U3b
		58:
			_check_contact_frozen()            # U3c
		60:
			_choose_first_candidate()
		62:
			_check_choice_applied_once()       # U4 + U5 + U10
		64:
			_player.get_runtime_stats().apply_upgrade(
				UpgradeData.EffectType.MAX_HP, 15.0
			)
		66:
			_check_hud_health_sync()
		70:
			_exp_manager.add_experience(40)    # 两级 → 2 待处理
		71:
			_check_pending_two()
		72:
			if _applied_count < 3 and _panel.visible:
				_check_focus_owner_is_first()  # C4 前置：当前第一张持有焦点
				_press_focused_via_enter()     # 键盘 ui_accept 选择（替代本次按压）
		73:
			if _applied_count == 2:
				_pass("C4 ui_accept 恰好应用一次强化（applied 1→2）")
			else:
				_fail("C4 ui_accept 应用次数异常：%d（预期 2）" % _applied_count)
			_check_focus_owner_is_first()      # C5 多级重开后焦点恢复至新首卡
			if _applied_count < 3 and _panel.visible:
				_panel.press_candidate(0)
		73:
			if _applied_count < 3 and _panel.visible:
				_panel.press_candidate(0)
		75:
			if _applied_count < 3 and _panel.visible:
				_panel.press_candidate(0)
		82:
			_check_consecutive_upgrades()      # U6
		84:
			_max_out_pool()
		86:
			_exp_manager.add_experience(25)    # 升级但池满 → 不弹窗
		88:
			_check_empty_pool_no_panel()       # U8
		90:
			_setup_degraded_pool()
		92:
			_exp_manager.add_experience(30)    # 升级 → 仅 1 个有效候选
		94:
			_check_degraded_candidates()       # U7
			_panel.press_candidate(0)
		96:
			_check_degraded_applied()
		104:
			_reset_pool_levels()
			_exp_manager.add_experience(35)
		105:
			_stats_snapshot = {"attack": _player.get_runtime_stats().attack_damage}
		106:
			if _panel.visible:
				_player.die()
			else:
				_fail("U9 前置异常：死亡前面板未打开")
				_finish()
		108:
			_check_death_cancels_upgrades()    # U9
		110:
			_panel.upgrade_selected.emit(_controller.get_pool()[0])
		112:
			_check_stale_selection_ignored()
		115:
			_finish()


func _setup_refs() -> void:
	var main := current_scene
	if main == null:
		_fail("current_scene 为空")
		return
	_player = main.get_node_or_null("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
	_world = main.get_node_or_null("WorldRoot/GameWorld") as GameWorld
	_spawner = main.get_node_or_null("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
	_hud = main.get_node_or_null("HUDLayer/HUD") as GameHUD
	if _player == null or _world == null or _spawner == null or _hud == null:
		_fail("主场景节点缺失：player=%s world=%s spawner=%s hud=%s" % [
			str(_player != null), str(_world != null),
			str(_spawner != null), str(_hud != null),
		])
		return
	_panel = _hud.get_upgrade_panel()
	_controller = main.get_node_or_null("UpgradeController") as UpgradeController
	if _panel == null or _controller == null:
		_fail("升级面板或控制器缺失：panel=%s controller=%s" % [
			str(_panel != null), str(_controller != null),
		])
		return
	_exp_manager = _player.get_experience_manager()
	_controller.upgrade_applied.connect(
		func(_u: UpgradeData, _lvl: int) -> void: _applied_count += 1
	)
	_controller.upgrade_session_started.connect(
		func() -> void: _started_count += 1
	)
	_controller.upgrade_session_finished.connect(
		func() -> void: _finished_count += 1
	)
	_controller.upgrade_session_cancelled.connect(
		func() -> void: _cancelled_count += 1
	)
	# 刷怪间隔调大排除随机生成干扰（暂停停止刷怪的证明需要刷怪器处于运行态）。
	_spawner.stop_spawning()
	_spawner.set_spawn_interval(999.0)
	_contact_enemy = null


func _check_pool_ready() -> void:
	var pool := _controller.get_pool()
	if pool.size() == 5:
		_pass("升级池就绪：5 项升级资源全部加载（4 类别：通用/战术/芬专属/支援）")
	else:
		_fail("升级池异常：%d 项（预期 5）" % pool.size())


func _setup_contact_enemy() -> void:
	if not _spawner.try_spawn_one():
		_fail("贴身敌人投放失败")
		return
	for node: Node in _world.get_node("EnemyContainer").get_children():
		var e := node as Enemy
		if e != null and not e.is_dead():
			_contact_enemy = e
	if _contact_enemy == null:
		_fail("找不到投放的贴身敌人")
		return
	_contact_enemy.global_position = _player.global_position + Vector2(8, 0)
	_spawner.start_spawning()


func _check_contact_first_hit() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("夹具就绪：贴身敌人首触伤害生效（HP 100→95），刷怪器运行中")
	else:
		_fail("接触首伤异常：HP=%.1f（预期 95）" % hp)


func _trigger_level_up(amount: int) -> void:
	_exp_manager.add_experience(amount)


## U1/U2：面板打开、战斗暂停、候选 3 个互不重复且全部有效。
func _check_panel_opened_and_paused() -> void:
	if _panel.visible:
		_pass("U1 升级事件触发三选一界面")
	else:
		_fail("U1 面板未打开")
	if not _world.is_action_active():
		_pass("U1 升级期间战斗暂停（set_action_active=false）")
	else:
		_fail("U1 战斗未暂停")
	if not _spawner.is_spawning():
		_pass("U1 暂停停止刷怪（刷怪器此前处于运行态）")
	else:
		_fail("U1 刷怪器未停止")
	var count := _panel.get_candidate_count()
	if count != 3:
		_fail("U2 候选数量异常：%d（预期 3）" % count)
		return
	var ids: Array = []
	var all_valid := true
	for index: int in count:
		var upgrade := _panel.get_candidate(index) as UpgradeData
		if upgrade == null or upgrade.upgrade_id == &"":
			all_valid = false
			continue
		ids.append(upgrade.upgrade_id)
		var in_pool := false
		for pooled: UpgradeData in _controller.get_pool():
			if pooled.upgrade_id == upgrade.upgrade_id:
				in_pool = true
				break
		if not in_pool:
			all_valid = false
		if _controller.get_upgrade_level(upgrade.upgrade_id) >= upgrade.max_level:
			all_valid = false
	var distinct: bool = ids.size() == 3 \
			and ids[0] != ids[1] and ids[1] != ids[2] and ids[0] != ids[2]
	if distinct:
		_pass("U2 三个候选互不重复：%s" % str(ids))
	else:
		_fail("U2 候选重复：%s" % str(ids))
	if all_valid:
		_pass("U2 候选全部有效：均在池内且未达上限")
	else:
		_fail("U2 存在无效候选（不在池内或已达上限）")


## U3a/U3b：暂停期间玩家输入冻结、敌人追逐冻结。
func _check_frozen_during_pause() -> void:
	var moved := _player.global_position.x - _move_start.x
	if absf(moved) < 0.5:
		_pass("U3a 暂停期间玩家移动冻结：20 帧右移输入位移 %.2f px" % moved)
	else:
		_fail("U3a 暂停期间玩家仍移动：%.2f px" % moved)
	var enemy_moved := (_contact_enemy.global_position - _enemy_pos_at_freeze).length()
	if enemy_moved < 0.5:
		_pass("U3b 暂停期间敌人追逐冻结：位移 %.2f px" % enemy_moved)
	else:
		_fail("U3b 暂停期间敌人仍移动：%.2f px" % enemy_moved)


## U3c：接触伤害周期在暂停期间冻结（自然周期点已过而生命值不变）。
func _check_contact_frozen() -> void:
	var hp := _player.get_current_hp()
	if absf(hp - 95.0) < 0.01:
		_pass("U3c 暂停期间接触伤害冻结：0.8s 周期点已过，HP 仍 95")
	else:
		_fail("U3c 暂停期间接触伤害未冻结：HP=%.1f（预期 95）" % hp)


## ---------- P2-F4-B 升级卡片化断言（C 组） ----------


## C1/C1b/C1c：卡片结构——ChoicesBox 直接子节点全部为 Button、text 非空、
## 内部含四行信息 Label（分类·稀有度/名称/描述/等级进度）。
func _check_card_structure_and_focus() -> void:
	var children := _panel.get_node("%ChoicesBox").get_children()
	if children.size() != _panel.get_candidate_count():
		_fail("C1 卡片数量与候选不符：%d vs %d" % [children.size(), _panel.get_candidate_count()])
		return
	var all_buttons := true
	for child: Node in children:
		if not (child is Button):
			all_buttons = false
	if all_buttons:
		_pass("C1 ChoicesBox 直接子节点全部为 Button（%d 张卡片）" % children.size())
	else:
		_fail("C1 存在非 Button 子节点（结构破坏 press_candidate 依赖）")
		return
	var ok_text := true
	var ok_info := true
	for child: Node in children:
		var card := child as Button
		if card.text.strip_edges() == "":
			ok_text = false
		var box: VBoxContainer = null
		if card.get_child_count() > 0:
			box = card.get_child(0) as VBoxContainer
		if box == null or box.get_child_count() < 4:
			ok_info = false
		else:
			for lbl: Node in box.get_children():
				var line := lbl as Label
				if line == null or line.text.strip_edges() == "":
					ok_info = false
	if ok_text:
		_pass("C1b 每张卡片 Button.text 非空（强化名称）")
	else:
		_fail("C1b 存在 Button.text 为空的卡片")
	if ok_info:
		_pass("C1c 每张卡片含四行内部信息 Label（分类/名称/描述/等级）且内容非空")
	else:
		_fail("C1c 卡片内部信息缺失或为空")
	_check_focus_owner_is_first()  # C2


## C2/C5：当前键盘焦点持有者必须是 ChoicesBox 第一张卡片。
func _check_focus_owner_is_first() -> void:
	var children := _panel.get_node("%ChoicesBox").get_children()
	if children.is_empty():
		_fail("C2 卡片列表为空，无法检查焦点")
		return
	var first := children[0] as Button
	var owner: Control = root.gui_get_focus_owner()
	if owner == first:
		_pass("C2 第一张候选卡片自动获得键盘焦点")
	else:
		_fail("C2 首卡焦点异常：owner=%s first=%s" % [str(owner), str(first)])


## C3：方向键向下移动焦点至第二张卡片（真实输入管线注入 KEY_DOWN）。
func _check_card_focus_nav_down() -> void:
	var children := _panel.get_node("%ChoicesBox").get_children()
	if children.size() < 2:
		_fail("C3 卡片不足 2 张，无法测焦点导航")
		return
	var ev := InputEventKey.new()
	ev.keycode = KEY_DOWN
	ev.physical_keycode = KEY_DOWN
	ev.pressed = true
	root.push_input(ev)
	var moved: Control = root.gui_get_focus_owner()
	var second := children[1] as Button
	if moved == second:
		_pass("C3 方向键向下移动焦点至第二张卡片（ui_down 焦点导航生效）")
	else:
		_fail("C3 焦点导航失败：owner=%s second=%s" % [str(moved), str(second)])


## C4 前置：经真实 ui_accept 按键选择当前焦点卡片（替代本次 press_candidate）。
## Godot BaseButton 键盘激活语义：按下置按下态、释放时发出 pressed——
## 因此必须注入 press + release 两次事件。
func _press_focused_via_enter() -> void:
	var press := InputEventKey.new()
	press.keycode = KEY_ENTER
	press.physical_keycode = KEY_ENTER
	press.pressed = true
	root.push_input(press)
	var release := InputEventKey.new()
	release.keycode = KEY_ENTER
	release.physical_keycode = KEY_ENTER
	release.pressed = false
	root.push_input(release)


## U4/U10：选择候选 → 恰好应用一次；随后补发重复选择信号验证幂等。
func _choose_first_candidate() -> void:
	_chosen = _panel.get_candidate(0) as UpgradeData
	if _chosen == null:
		_fail("U4 候选引用缺失")
		return
	var stats := _player.get_runtime_stats()
	_stats_snapshot = {
		"max_hp": stats.max_hp,
		"current_hp": stats.current_hp,
		"attack": stats.attack_damage,
		"interval": stats.attack_interval,
		"range": stats.attack_range,
		"speed": stats.move_speed,
		"pickup": stats.pickup_range,
	}
	_panel.press_candidate(0)
	# U10：紧跟一次重复选择信号（真实场景中按钮已随面板关闭而失效）。
	_panel.upgrade_selected.emit(_chosen)


## U4 断言：应用恰好一次、属性真实变化、等级记录、战斗恢复。
func _check_choice_applied_once() -> void:
	if _chosen == null:
		return
	var stats := _player.get_runtime_stats()
	if _applied_count == 1:
		_pass("U4 升级恰好应用 1 次（重复信号被忽略，U10）")
	else:
		_fail("U4 应用次数异常：%d（预期 1）" % _applied_count)
	if _controller.get_upgrade_level(_chosen.upgrade_id) == 1:
		_pass("U4 升级等级正确递增：0→1（%s）" % _chosen.display_name)
	else:
		_fail("U4 等级记录异常：%d" % _controller.get_upgrade_level(_chosen.upgrade_id))
	var delta_ok := false
	var delta_text := ""
	match _chosen.effect_type:
		UpgradeData.EffectType.MAX_HP:
			delta_ok = absf(stats.max_hp - (_stats_snapshot["max_hp"] as float) - 15.0) < 0.01
			delta_text = "max_hp +15"
		UpgradeData.EffectType.ATTACK_DAMAGE:
			delta_ok = absf(stats.attack_damage - (_stats_snapshot["attack"] as float) - 5.0) < 0.01
			delta_text = "attack +5"
		UpgradeData.EffectType.ATTACK_INTERVAL:
			delta_ok = absf(stats.attack_interval - (_stats_snapshot["interval"] as float) + 0.0) < 99.0 \
					and stats.attack_interval < (_stats_snapshot["interval"] as float)
			delta_text = "interval 减少"
		UpgradeData.EffectType.ATTACK_RANGE:
			delta_ok = absf(stats.attack_range - (_stats_snapshot["range"] as float) - 4.0) < 0.01
			delta_text = "range +4"
		UpgradeData.EffectType.MOVE_SPEED:
			delta_ok = absf(stats.move_speed - (_stats_snapshot["speed"] as float) - 8.0) < 0.01
			delta_text = "speed +8"
		UpgradeData.EffectType.PICKUP_RANGE:
			delta_ok = absf(stats.pickup_range - (_stats_snapshot["pickup"] as float) - 8.0) < 0.01
			delta_text = "pickup +8"
	if delta_ok:
		_pass("U4 选择产生实际效果（%s），非仅 UI 文本" % delta_text)
	else:
		_fail("U4 运行时属性未按效果变化（%s）" % delta_text)
	if not _panel.visible:
		_pass("U4 选择后面板关闭")
	else:
		_fail("U4 面板未关闭")
	if _world.is_action_active() and _spawner.is_spawning():
		_pass("U5 队列清空后战斗恢复（行动开启、刷怪器重启）")
	else:
		_fail("U5 战斗未恢复：active=%s spawning=%s" % [
			str(_world.is_action_active()), str(_spawner.is_spawning()),
		])
	var stats_label := _hud.get_node("%StatsLabel") as Label
	var expected := "攻击：%d　范围：%d　速度：%d" % [
		ceili(stats.attack_damage), ceili(stats.attack_range), ceili(stats.move_speed),
	]
	if stats_label.text == expected:
		_pass("U4 HUD 属性行同步：\"%s\"" % stats_label.text)
	else:
		_fail("U4 HUD 属性行未同步：\"%s\"（预期 \"%s\"）" % [stats_label.text, expected])


## HUD 生命条随最大生命变化同步（直接强化路径验证接线）。
func _check_hud_health_sync() -> void:
	var stats := _player.get_runtime_stats()
	var health_label := _hud.get_node("%HealthLabel") as Label
	var expected := "生命：%d/%d" % [ceili(stats.current_hp), ceili(stats.max_hp)]
	if health_label.text == expected:
		_pass("HUD 生命显示随最大生命强化同步：\"%s\"" % health_label.text)
	else:
		_fail("HUD 生命显示未同步：\"%s\"（预期 \"%s\"）" % [health_label.text, expected])


func _check_pending_two() -> void:
	if _panel.visible and _controller.get_pending_count() == 2:
		_pass("U6 前置：一次 +40 经验产生 2 个待处理升级")
	else:
		_fail("U6 前置异常：visible=%s pending=%d" % [
			str(_panel.visible), _controller.get_pending_count(),
		])


## U6：连续升级逐次显示；队列清空后恢复战斗。
func _check_consecutive_upgrades() -> void:
	if _applied_count == 3:
		_pass("U6 连续升级逐次应用：共 %d 次选择（1+2），无丢失" % _applied_count)
	else:
		_fail("U6 连续升级异常：应用 %d 次（预期 3）" % _applied_count)
	if not _panel.visible and _controller.get_pending_count() == 0:
		_pass("U6 队列清空：面板关闭、待处理归零")
	else:
		_fail("U6 队列异常：visible=%s pending=%d" % [
			str(_panel.visible), _controller.get_pending_count(),
		])
	if _exp_manager.current_level == 4:
		_pass("U6 等级正确：1→2→4（溢出结转）")
	else:
		_fail("U6 等级异常：%d（预期 4）" % _exp_manager.current_level)
	var level_label := _hud.get_node("%LevelLabel") as Label
	if level_label.text == "等级：4":
		_pass("U6 HUD 等级同步：\"%s\"" % level_label.text)
	else:
		_fail("U6 HUD 等级未同步：\"%s\"" % level_label.text)
	if _world.is_action_active() and _finished_count == 2:
		_pass("U6 全部处理完毕后恢复战斗（会话正常结束 2 次）")
	else:
		_fail("U6 恢复异常：active=%s finished=%d" % [
			str(_world.is_action_active()), _finished_count,
		])


func _max_out_pool() -> void:
	for upgrade: UpgradeData in _controller.get_pool():
		_controller.debug_set_level(upgrade.upgrade_id, upgrade.max_level)


## U8：候选池全满 → 升级不弹窗、不暂停。
func _check_empty_pool_no_panel() -> void:
	if not _panel.visible and not _controller.is_session_active():
		_pass("U8 候选池全满：不显示空白界面（面板未打开）")
	else:
		_fail("U8 池满仍弹窗")
	if _world.is_action_active() and _started_count == 2:
		_pass("U8 池满不暂停战斗（会话未启动，仍 %d 次）" % _started_count)
	else:
		_fail("U8 战斗状态异常：active=%s started=%d" % [
			str(_world.is_action_active()), _started_count,
		])
	if _controller.get_pending_count() == 0:
		_pass("U8 无效升级请求被消化（pending=0）")
	else:
		_fail("U8 待处理残留：%d" % _controller.get_pending_count())


## U7 夹具：仅保留"强健体魄"1 个有效等级（其余全部达到上限）。
func _setup_degraded_pool() -> void:
	var pool := _controller.get_pool()
	for upgrade: UpgradeData in pool:
		if upgrade.upgrade_id == &"upgrade_vitality":
			_controller.debug_set_level(upgrade.upgrade_id, upgrade.max_level - 1)
		else:
			_controller.debug_set_level(upgrade.upgrade_id, upgrade.max_level)


## U7：候选池不足 3 → 降级显示（1 个有效按钮，无空白/无效项）。
func _check_degraded_candidates() -> void:
	if not _panel.visible:
		_fail("U7 降级候选未显示")
		return
	var count := _panel.get_candidate_count()
	if count == 1:
		_pass("U7 候选池不足时降级显示：1 个候选（不强凑 3 个）")
	else:
		_fail("U7 降级候选数量异常：%d（预期 1）" % count)
	var only := _panel.get_candidate(0) as UpgradeData
	if only != null and only.upgrade_id == &"upgrade_vitality":
		_pass("U7 已达上限的强化不再出现（唯一候选为未满级的强健体魄）")
	else:
		_fail("U7 候选异常：%s" % [str(only.upgrade_id) if only != null else "null"])
	var buttons := _panel.get_node("%ChoicesBox").get_children()
	if buttons.size() == 1 and (buttons[0] as Button).text.length() > 0:
		_pass("U7 无空白/无效按钮（按钮 1 个且文本非空）")
	else:
		_fail("U7 按钮异常：%d 个" % buttons.size())


func _check_degraded_applied() -> void:
	if _applied_count == 4 and not _panel.visible and _world.is_action_active():
		_pass("U7 降级选择正常应用并恢复战斗（累计 4 次选择）")
	else:
		_fail("U7 降级应用异常：applied=%d visible=%s active=%s" % [
			_applied_count, str(_panel.visible), str(_world.is_action_active()),
		])


func _reset_pool_levels() -> void:
	for upgrade: UpgradeData in _controller.get_pool():
		_controller.debug_set_level(upgrade.upgrade_id, 0)


## U9：升级处理期间玩家死亡 → 取消后续强化、不恢复行动。
func _check_death_cancels_upgrades() -> void:
	if not _panel.visible:
		_pass("U9 死亡后面板关闭")
	else:
		_fail("U9 死亡后面板仍显示")
	if _cancelled_count == 1 and _finished_count == 3:
		_pass("U9 会话被取消（cancelled=1，finished 不增加）")
	else:
		_fail("U9 会话状态异常：cancelled=%d finished=%d" % [
			_cancelled_count, _finished_count,
		])
	if not _world.is_action_active() and not _spawner.is_spawning():
		_pass("U9 行动保持结束状态（死亡流程接管，不恢复战斗）")
	else:
		_fail("U9 行动状态异常：死亡后不应恢复")
	if _controller.get_pending_count() == 0:
		_pass("U9 待处理强化全部取消（pending=0）")
	else:
		_fail("U9 待处理残留：%d" % _controller.get_pending_count())
	var failed_panel := _hud.get_node("%FailedPanel") as Control
	if failed_panel.visible:
		_pass("U9 行动失败界面正常显示")
	else:
		_fail("U9 行动失败界面未显示")
	var stats := _player.get_runtime_stats()
	_stats_snapshot = {"attack": stats.attack_damage}


## U9 续：会话取消后补发选择信号无效（不应用、不改属性）。
func _check_stale_selection_ignored() -> void:
	var stats := _player.get_runtime_stats()
	if _applied_count == 4 and absf(stats.attack_damage - (_stats_snapshot["attack"] as float)) < 0.01:
		_pass("U9 失败状态后选择信号被忽略：属性不变（%d 次应用）" % _applied_count)
	else:
		_fail("U9 失败后仍应用强化：applied=%d attack=%.1f" % [
			_applied_count, stats.attack_damage,
		])


func _pass(message: String) -> void:
	print("[P2C2U][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2C2U][FAIL] ", message)


func _finish() -> void:
	if _fail_count == 0:
		print("[P2C2U] 全部通过")
	else:
		printerr("[P2C2U] 失败 %d 项" % _fail_count)
	quit(0 if _fail_count == 0 else 1)
