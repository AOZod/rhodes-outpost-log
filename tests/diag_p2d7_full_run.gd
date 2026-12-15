extends SceneTree
## P2-D7 任务 A+G —— 正式五波完整远征探针（全信号战斗统计）。
##
## 运行方式：
##   GUI:  Godot --path <根> --fixed-fps 60 -s res://tests/diag_p2d7_full_run.gd -- --res=640
##   无头: Godot --headless --path <根> --fixed-fps 60 -s res://tests/diag_p2d7_full_run.gd
##
## 使用正式 wave_01~05.tres 完整跑 332s 名义行动时间（不缩短波次）。
## 探针自动策略（全部真实链路，不注入 DP、不改敌人）：
## - 走位：最近敌 < 55px 时向远离方向瞬移（探针辅助走位）；
## - 保活：玩家 HP < 50% 时回满（记录辅助次数与回复总量——通关验证
##   的透明辅助，平衡数据以实际受击/单位伤亡为准）；
## - 部署：DP 真实经济驱动——够 6 部署前线、够 8 部署远程；单位死亡/
##   冷却结束且 DP 够时再部署（撤回不主动使用）；位置无效轮换偏移重试；
## - 升级：面板弹出即选候选 0（真实暂停-恢复链）；
## - 统计（全部来自信号，无推测）：波次时间线/波间/精英出场/刷怪数/
##   击杀数（精英单列）/芬受伤/单位承伤/单位攻击次数/技能触发/DP 收支/
##   部署·撤回·击败次数/升级次数/峰值存活/结果。
## 结束：run_completed → 完成面板截图 → 按 CompleteRestartButton 真实
## 重开 → 验证回到第 1 波；玩家死亡 → 记录失败现场数据后退出。

enum Stage {
	BOOT, ## 实例化主场景（正式五波资源）+ 全信号统计接线。
	RUN, ## 自动游玩主循环（走位/部署/升级/保活）。
	COMPLETE_SHOT, ## 完成面板出现 → 截图 → 真实按钮重开。
	RESTART_VERIFY, ## 重开后回到第 1 波验证。
	FAILED_REPORT, ## 玩家死亡：输出失败现场数据。
	DONE,
}

var _frame: int = 0
var _stage: Stage = Stage.BOOT
var _stage_frame: int = 0
var _res_tag: String = "headless"
var _headless: bool = true

var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager
var _skill: FangSkillController
var _wm: WaveManager

## ---- 统计（全部信号驱动） ----
var _wave_log: Array[String] = [] ## 波次/波间/精英时间线。
var _spawned_total: int = 0
var _spawned_elite: int = 0
var _killed_total: int = 0
var _killed_elite: int = 0
var _player_damage_taken: float = 0.0
var _player_hp_last: float = -1.0
var _unit_damage_taken: Dictionary = {} ## unit_id → float。
var _unit_attacks: Dictionary = {} ## unit_id → int。
var _front_hp_snapshot: float = -1.0
var _ranged_hp_snapshot: float = -1.0
var _skill_activations: int = 0
var _dp_income: int = 0
var _dp_expense: int = 0
var _dp_last: int = -1
var _deploy_count: int = 0
var _recall_count: int = 0
var _defeat_count: int = 0
var _defeats_by_id: Dictionary = {}
var _upgrade_picks: int = 0
var _assist_heals: int = 0
var _assist_hp_restored: float = 0.0
var _peak_alive_by_wave: Dictionary = {} ## wave → int。
var _spawned_by_wave: Dictionary = {} ## wave → int（每波新刷怪数）。
var _wave_alive: int = 0
var _current_wave: int = 0
var _intermission_count: int = 0
var _result: String = ""
var _result_frame: int = -1

## ---- 自动策略状态 ----
var _keep_alive_active: bool = true
var _pending_place_id: StringName = &""
var _place_offset_idx: int = 0
const _PLACE_OFFSETS: Array[Vector2] = [
	Vector2(40, 0), Vector2(0, 40), Vector2(-40, 0), Vector2(0, -40),
	Vector2(60, 0), Vector2(-60, 0), Vector2(0, 60), Vector2(0, -60),
]
var _last_wave_label: String = ""
var _restart_seen_wave1: bool = false
var _complete_pressed: bool = false
var _cap_flagged: Dictionary = {} ## wave → bool（超限捕获一次性）。
var _wave_caps: Dictionary = {} ## wave → int（正式波次资源上限缓存）。


## 正式波次资源上限（探针只读，不改资源）。
func _wave_cap(wave_number: int) -> int:
	if _wave_caps.is_empty():
		for i: int in range(1, 6):
			var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
			if wave != null:
				_wave_caps[i] = wave.max_alive
	return _wave_caps.get(wave_number, 0)


func _initialize() -> void:
	_headless = DisplayServer.get_name() == "headless"
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--res="):
			_res_tag = arg.trim_prefix("--res=")
	print("[P7-RUN] 分辨率 tag=%s headless=%s window=%s" % [
		_res_tag, str(_headless), str(DisplayServer.window_get_size()),
	])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	if _headless:
		return
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p7_%s_%s.png" % [file_name, _res_tag])
	print("[P7-RUN] 截图 probe_p7_%s_%s.png f=%d" % [file_name, _res_tag, _frame])


## 统一事件时间（秒；fixed-fps 60 → 帧数即真实逻辑时间）。
func _t() -> String:
	return "%.1fs" % (_frame / 60.0)


func _say(msg: String) -> void:
	print("[P7-RUN] [%s] %s" % [_t(), msg])


## 单位承伤/攻击计数接线（每实例独立连接——信号不跨实例继承）。
func _wire_unit(unit: SupportOperator) -> void:
	var unit_id: StringName = unit.get_unit_data().unit_id
	if not _unit_damage_taken.has(unit_id):
		_unit_damage_taken[unit_id] = 0.0
		_unit_attacks[unit_id] = 0
	unit.health_changed.connect(
		func(cur: float, _max: float) -> void:
			# 受伤=HP 下降差值（满血推送与治疗上升不计）。
			var prev: float = _unit_hp_last_of(unit_id)
			if cur < prev:
				_unit_damage_taken[unit_id] = \
					(_unit_damage_taken[unit_id] as float) + (prev - cur)
			_store_unit_hp(unit_id, cur)
	)
	unit.attack_performed.connect(
		func(_e: Enemy) -> void:
			_unit_attacks[unit_id] = (_unit_attacks[unit_id] as int) + 1
	)


var _unit_hp_last: Dictionary = {} ## unit_id → float。


func _unit_hp_last_of(unit_id: StringName) -> float:
	return _unit_hp_last.get(unit_id, -1.0)


func _store_unit_hp(unit_id: StringName, hp: float) -> void:
	_unit_hp_last[unit_id] = hp


## 敌人生成接线：总数/精英数/每波分布 + 死亡接线（击杀数）。
func _wire_enemy(enemy: Enemy) -> void:
	_spawned_total += 1
	var wave_key := maxf(1, _current_wave)
	_spawned_by_wave[wave_key] = (_spawned_by_wave.get(wave_key, 0) as int) + 1
	if enemy.get_experience_value() == 5:
		_spawned_elite += 1
	enemy.died.connect(
		func(dead: Enemy) -> void:
			_killed_total += 1
			if dead.get_experience_value() == 5:
				_killed_elite += 1
	)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.BOOT:
			if not _boot_main():
				return
			_stage = Stage.RUN
			_stage_frame = 0
			_say("主场景就绪，第 1 波应已启动，开始自动游玩")
		Stage.RUN:
			_run_tick()
		Stage.COMPLETE_SHOT:
			_complete_tick()
		Stage.RESTART_VERIFY:
			_restart_tick()
		Stage.FAILED_REPORT:
			if _stage_frame >= 30:
				_report()
				printerr("[P7-RUN][RESULT] FAILED frame=%d" % _result_frame)
				_stage = Stage.DONE
				quit(2)
		Stage.DONE:
			pass


func _boot_main() -> bool:
	if _frame < 10:
		return false
	_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	# 注册为当前场景：HUD 重开按钮走 get_tree().reload_current_scene()
	# 需要场景树有 current_scene（P2-D7 首轮实证：不注册则重开无操作）。
	current_scene = _main
	_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
	_player = _world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_hud = _main.get_node("HUDLayer/HUD") as GameHUD
	_controller = _world.get_deployment_controller()
	_dp = _world.get_dp_manager()
	_skill = _world.get_skill_controller()
	_wm = _world.get_wave_manager()
	# ---- 波次时间线 ----
	_wm.wave_started.connect(
		func(wave_number: int, _total_waves: int, _duration: float) -> void:
			_current_wave = wave_number
			_wave_alive = 0
			_wave_log.append("wave_%d_started@%s" % [wave_number, _t()])
			_say("第 %d 波开始" % wave_number)
	)
	_wm.intermission_started.connect(
		func(_next_wave: int, _duration: float) -> void:
			_intermission_count += 1
			_wave_log.append("intermission_%d@%s" % [_intermission_count, _t()])
			_say("第 %d 次波间开始" % _intermission_count)
	)
	_wm.elite_spawned.connect(
		func(wave_number: int) -> void:
			_wave_log.append("elite_spawned_wave%d@%s" % [wave_number, _t()])
			_say("第 %d 波精英生成" % wave_number)
	)
	_wm.run_completed.connect(
		func() -> void:
			if _result.is_empty():
				_result = "COMPLETE"
				_result_frame = _frame
				_say("run_completed：五波行动完成")
	)
	# ---- 敌人生成/击杀 ----
	var enemy_container := _world.get_node("EnemyContainer")
	enemy_container.child_entered_tree.connect(
		func(node: Node) -> void:
			var enemy := node as Enemy
			if enemy != null:
				_wire_enemy(enemy)
	)
	_world.enemy_count_changed.connect(
		func(count: int) -> void:
			_wave_alive = count
			# 波号用 WaveManager 内部权威值（信号驱动值滞后：精英在
			# wave_started 信号发出前进容器 → 跨波瞬间会把新波精英
			# 记到上一波 → 假超限；第三轮捕获实证）。
			var authoritative_wave: int = _wm.get_current_wave_number()
			var key := maxf(1, authoritative_wave)
			var peak: int = _peak_alive_by_wave.get(key, 0)
			if count > peak:
				_peak_alive_by_wave[key] = count
			# 超限捕获（一次性）：识别 off-by-one 来源（精英旁路？
			# 双刷？尸体计数？）。
			var cap := _wave_cap(authoritative_wave)
			if cap > 0 and count > cap and not _cap_flagged.has(key):
				_cap_flagged[key] = true
				var detail: Array[String] = []
				for node: Node in get_nodes_in_group("enemies"):
					var enemy := node as Enemy
					if enemy == null or not is_instance_valid(enemy):
						continue
					detail.append("exp%d/hp%.0f/dead%s" % [
						enemy.get_experience_value(),
						enemy.get_current_hp() if enemy.has_method("get_current_hp")
							else -1.0,
						str(enemy.is_dead())])
				_say("超限捕获：wave %d count=%d > cap=%d 敌=[%s]" % [
					authoritative_wave, count, cap, ", ".join(detail)])
	)
	# ---- 芬受伤 ----
	_player_hp_last = _player.get_current_hp()
	_player.health_changed.connect(
		func(cur: float, _max: float) -> void:
			if cur < _player_hp_last:
				_player_damage_taken += _player_hp_last - cur
			_player_hp_last = cur
	)
	_player.died.connect(
		func() -> void:
			if _result.is_empty():
				_result = "FAILED"
				_result_frame = _frame
				_say("玩家失去战斗能力")
	)
	# ---- 技能 / DP ----
	_skill.skill_activated.connect(
		func(_skill_data: SkillData) -> void:
			_skill_activations += 1
			_say("技能触发（第 %d 次）" % _skill_activations)
	)
	_dp.dp_changed.connect(
		func(total: int) -> void:
			if _dp_last >= 0:
				if total > _dp_last:
					_dp_income += total - _dp_last
				elif total < _dp_last:
					_dp_expense += _dp_last - total
			_dp_last = total
	)
	# ---- 部署链 ----
	_controller.unit_deployed.connect(
		func(unit: SupportOperator) -> void:
			_deploy_count += 1
			_wire_unit(unit)
			_say("部署成功：%s（第 %d 次）" % [
				unit.get_unit_data().unit_id, _deploy_count])
	)
	_controller.unit_recalled.connect(
		func(_unit: SupportOperator) -> void:
			_recall_count += 1
	)
	_controller.unit_defeated.connect(
		func(unit: SupportOperator) -> void:
			_defeat_count += 1
			var unit_id: StringName = unit.get_unit_data().unit_id
			_defeats_by_id[unit_id] = (_defeats_by_id.get(unit_id, 0) as int) + 1
			_say("单位被击败：%s（第 %d 次）" % [unit_id, _defeat_count])
	)
	_dp_last = _dp.get_dp()
	_say("统计接线完成，初始 DP=%d" % _dp_last)
	return true


## RUN 段：自动策略主循环（每 20 帧决策一次，统计在信号里零帧开销）。
func _run_tick() -> void:
	# 玩家死亡 / 行动完成 → 转出。
	if not _result.is_empty():
		if _result == "COMPLETE":
			_stage = Stage.COMPLETE_SHOT
			_stage_frame = 0
		else:
			_stage = Stage.FAILED_REPORT
			_stage_frame = 0
		return
	if _world == null or not is_instance_valid(_world):
		return
	var action_active: bool = _world.is_action_active()
	# 升级面板（真实暂停链）：选候选 0 并计数。
	var panel := _hud.get_upgrade_panel()
	if panel != null and panel.visible:
		if _stage_frame % 10 == 0:
			panel.press_candidate(0)
			_upgrade_picks += 1
		return
	if not action_active:
		return
	# 每秒心跳（波次/存活/DP/HP——节流防字符串洪泛）。
	if _frame % 60 == 0:
		var front := _controller.get_deployed_unit_by_id(&"support_operator_prototype")
		var ranged := _controller.get_deployed_unit_by_id(&"support_operator_ranged")
		print("[P7-HB] [%s] wave=%d alive=%d dp=%d hp=%.0f/%.0f front=%s ranged=%s" % [
			_t(), _current_wave, _wave_alive, _dp.get_dp(),
			_player.get_current_hp(), _player.get_max_hp(),
			("%.0f" % front.get_current_hp()) if front != null else "-",
			("%.0f" % ranged.get_current_hp()) if ranged != null else "-",
		])
	if _stage_frame % 20 != 0:
		return
	# ---- 保活（透明辅助：HP < 50% 回满，记录） ----
	if _keep_alive_active and not _player.is_dead():
		var hp: float = _player.get_current_hp()
		if hp < _player.get_max_hp() * 0.5:
			_assist_hp_restored += _player.get_max_hp() - hp
			_assist_heals += 1
			_player.get_runtime_stats().current_hp = _player.get_max_hp()
			_say("辅助回复（第 %d 次，累计 %.0f HP）" % [_assist_heals, _assist_hp_restored])
	# ---- 走位：最近敌 < 55px → 远离瞬移 ----
	var threat := _nearest_enemy(_player.global_position)
	if threat != null:
		var dist: float = threat.global_position.distance_to(_player.global_position)
		if dist < 55.0:
			var away := (_player.global_position - threat.global_position).normalized()
			_teleport_player(_player.global_position + away * 120.0)
	# ---- 部署决策（真实 DP 经济） ----
	_deployment_tick()
	# ---- 结果兜底：波次全部完成但信号延迟（超 90s 无进展放弃等待） ----
	if _result.is_empty() and _wm.get_state() == WaveManager.State.COMPLETED:
		_result = "COMPLETE"
		_result_frame = _frame


func _nearest_enemy(from: Vector2) -> Enemy:
	var best: Enemy = null
	var best_d := INF
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy == null or enemy.is_dead() or not is_instance_valid(enemy):
			continue
		var d: float = enemy.global_position.distance_to(from)
		if d < best_d:
			best_d = d
			best = enemy
	return best


func _teleport_player(target: Vector2) -> void:
	var area := _world.get_play_area()
	var clamped := Vector2(
		clampf(target.x, area.position.x + 30.0, area.end.x - 30.0),
		clampf(target.y, area.position.y + 30.0, area.end.y - 30.0))
	_player.global_position = clamped


## 部署决策：选位状态机（进入选位 → 下个决策帧下点；无效位置轮换偏移）。
## P2-D7 第二轮修正：不能用聚合 State==IDLE 作前置——前线在场（聚合
## DEPLOYED）会挡住远程部署（与 P2-D6 main.gd 真 bug 同款）；资格判断
## 一律交给 enter_placement_mode 的 per-type 内部检查。
func _deployment_tick() -> void:
	var front_id := &"support_operator_prototype"
	var ranged_id := &"support_operator_ranged"
	# 位置无效 → 轮换偏移重试。
	if _pending_place_id != &"":
		if _controller.get_state() == DeploymentController.State.PLACEMENT:
			var spot := _player.global_position \
				+ _PLACE_OFFSETS[_place_offset_idx % _PLACE_OFFSETS.size()]
			_controller.request_place_at(spot)
			return
		# 已离开选位（成功或失败）→ 清挂起。
		_pending_place_id = &""
		return
	# 优先部署前线（生存）→ 再远程（输出）→ 冷却结束的再部署。
	# 直接尝试进入选位：另一类型在场/本类型满员/冷却/DP 不足由
	# 控制器 per-type 资格拒绝（失败信号不阻断后续决策）。
	var want_id := &""
	if _controller.get_deployed_unit_by_id(front_id) == null \
			and not _controller.is_unit_in_cooldown(front_id):
		want_id = front_id
	elif _controller.get_deployed_unit_by_id(ranged_id) == null \
			and not _controller.is_unit_in_cooldown(ranged_id):
		want_id = ranged_id
	if want_id == &"":
		return
	var data := _controller.get_unit_data_by_id(want_id)
	if data == null or _dp.get_dp() < data.dp_cost:
		return
	if _controller.enter_placement_mode(want_id):
		_pending_place_id = want_id
		_place_offset_idx += 1
		_say("进入选位：%s" % want_id)


## COMPLETE 段：完成面板出现 → 截图 → 真实按钮重开。
func _complete_tick() -> void:
	if not _complete_pressed:
		if _hud.get_complete_panel_visible():
			_shot("complete")
			_say("行动完成界面出现，按重新开始按钮")
			var btn := _hud.get_node("%CompleteRestartButton") as Button
			btn.pressed.emit()
			_complete_pressed = true
			_stage = Stage.RESTART_VERIFY
			_stage_frame = 0
		elif _stage_frame > 600:
			_say("完成面板未出现（超时），直接重开验证")
			_stage = Stage.RESTART_VERIFY
			_stage_frame = 0
			_complete_pressed = true


## RESTART 段：重开场景重建引用，轮询回到第 1 波（第 1 波在 _ready
## 已 start_run——wave_started 在连接前已发，只能轮询状态）。
func _restart_tick() -> void:
	if _world == null or not is_instance_valid(_world) \
			or not _world.is_inside_tree():
		# 场景已重载：重建引用（信号接线在 _boot_main 同款）。
		if _stage_frame < 20:
			return
		_main = current_scene
		if _main == null:
			return
		_world = _main.get_node_or_null("WorldRoot/GameWorld") as GameWorld
		if _world == null:
			return
		_wm = _world.get_wave_manager()
		_player = _world.get_node("Operators/OperatorPlayer") as OperatorPlayer
		_hud = _main.get_node("HUDLayer/HUD") as GameHUD
		_controller = _world.get_deployment_controller()
		_dp = _world.get_dp_manager()
		_skill = _world.get_skill_controller()
		_say("重开场景引用重建完成")
		return
	if _wm.get_state() == WaveManager.State.ACTIVE \
			and _wm.get_current_wave_number() == 1:
		_shot("restart_wave1")
		_assert(true, "重新开始后恢复第 1 波")
		_report()
		printerr("[P7-RUN][RESULT] COMPLETE verified frame=%d" % _result_frame)
		_stage = Stage.DONE
		quit(0)
	elif _stage_frame > 900:
		_assert(false, "重开后未见第 1 波开始")
		_report()
		quit(1)


func _assert(cond: bool, message: String) -> void:
	if cond:
		print("[P7-RUN][OK] ", message)
	else:
		printerr("[P7-RUN][NG] ", message)


## 终局统计报告（全部来自信号累计）。
func _report() -> void:
	print("========== P2-D7 五波远征统计 ==========")
	print("结果: %s（frame=%d, %.1fs）" % [
		_result if not _result.is_empty() else "UNKNOWN",
		_result_frame, _result_frame / 60.0])
	print("波次时间线:")
	for line: String in _wave_log:
		print("  ", line)
	print("刷怪: 总=%d 精英=%d 每波=%s | 击杀: 总=%d 精英=%d" % [
		_spawned_total, _spawned_elite, str(_spawned_by_wave),
		_killed_total, _killed_elite])
	print("峰值存活/波: %s" % str(_peak_alive_by_wave))
	print("波间次数: %d" % _intermission_count)
	print("芬受伤: %.1f | 辅助回复: %d 次 / %.0f HP" % [
		_player_damage_taken, _assist_heals, _assist_hp_restored])
	for unit_id: StringName in _unit_attacks:
		var data := _controller.get_unit_data_by_id(unit_id)
		var nominal: int = (_unit_attacks[unit_id] as int) \
			* (data.attack_damage as int if data != null else 0)
		print("单位 %s: 攻击 %d 次（名义伤害 %d）承伤 %.1f" % [
			unit_id, _unit_attacks[unit_id], nominal,
			_unit_damage_taken.get(unit_id, 0.0)])
	print("技能触发: %d 次" % _skill_activations)
	print("DP: 收入 %d 支出 %d 最终 %d" % [_dp_income, _dp_expense, _dp.get_dp()])
	print("部署 %d 次 / 撤回 %d 次 / 被击败 %d 次 %s" % [
		_deploy_count, _recall_count, _defeat_count, str(_defeats_by_id)])
	print("升级选择: %d 次" % _upgrade_picks)
	print("========================================")
