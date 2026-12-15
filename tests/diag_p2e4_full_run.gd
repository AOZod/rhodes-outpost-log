extends SceneTree
## P2-E4 —— 四种敌人完整五波实战验证探针（正式资源 + 独立日志 + 截图）。
##
## 运行方式（GUI，fixed-fps 快进）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_p2e4_full_run.gd
## 日志：stdout 重定向到 logs/p2e4_full_run_<日期>.log（独立运行日志）。
##
## 与 diag_p2d7_full_run.gd 同款自动策略（全部真实链路）：
## - 正式 wave_01~05.tres（正式概率/间隔/上限），不注入、不覆盖任何参数；
## - 走位：最近敌 < 55px 向远离瞬移（探针辅助走位）；
## - 保活：HP < 50% 回满（透明辅助，记录次数与总量）；
## - 部署：真实 DP 经济驱动（前线 6 / 远程 8）；
## - 升级：面板弹出即选候选 0（真实暂停-恢复链，计数）。
## E4 新增观测（全部信号驱动，不改生产行为）：
## - 四类敌人分型统计：每波生成数/击杀数（经验值 1/2/3/5 ↔ 普通/快速/远程/精英）；
## - 每秒构图心跳：存活四型分布；
## - 远程弹丸发射计数（ProjectileContainer 入树监听）；
## - 暂停恢复次数 = 升级面板弹出次数（现有系统唯一暂停源）；
## - 生成失败：现有系统无统计接口（try_spawn_one_of 仅返回 bool 无信号），
##   本轮不记录，不做推断。
## P2-E6F-B 新增经验与成长统计（全部信号驱动，纯记录不改状态）：
## - 经验球生成/成功拾取/实收经验（ExperienceContainer.child_entered_tree +
##   每 orb picked_up(amount)——picked_up 仅在 try_collect 真实入账后发射）；
## - 实际升级次数（ExperienceManager.level_changed 发射次数，连升多次分别计）；
## - 升级面板打开次数 / 成功应用升级次数（UpgradeController.
##   upgrade_session_started / upgrade_applied——后者在 apply_upgrade 之后
##   发射，为权威口径；按压计数仅作辅助调试数据并明确标注）；
## - 短验证辅助参数 --stats-check-seconds=N（N 秒后打印统计报告并退出，
##   仅诊断自检用，不改任何玩法/策略；不传参时行为完全不变）。
## 截图（真实游戏画面，GUI 模式）：四型同场/弹丸飞行/精英混编/接近上限/
## 第五波/完成结算。

enum Stage {
	BOOT, ## 实例化主场景（正式五波资源）+ 全信号统计接线。
	RUN, ## 自动游玩主循环。
	COMPLETE_SHOT, ## 完成面板出现 → 截图 → 报告退出。
	FAILED_REPORT, ## 玩家死亡：输出失败现场数据。
	DONE,
}

const TYPE_NAMES: Dictionary = {
	1: "普通", 2: "快速", 3: "远程", 5: "精英",
}

var _frame: int = 0
var _stage: Stage = Stage.BOOT
var _stage_frame: int = 0
var _headless: bool = true

var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager
var _skill: FangSkillController
var _wm: WaveManager
var _projectiles: Node2D

## ---- 统计（全部信号驱动） ----
var _wave_log: Array[String] = []
var _spawned_by_wave: Dictionary = {} ## wave → {type → int}
var _killed_by_type: Dictionary = {} ## type → int
var _peak_alive_by_wave: Dictionary = {} ## wave → int
var _cap_flagged: Dictionary = {} ## wave → bool（超限捕获一次性）
var _wave_caps: Dictionary = {} ## wave → int（正式波次资源上限缓存）
var _shots_total: int = 0
var _shots_by_wave: Dictionary = {} ## wave → int
var _upgrade_picks: int = 0
var _assist_heals: int = 0
var _assist_hp_restored: float = 0.0
var _deploy_count: int = 0
var _defeat_count: int = 0
var _dp_income: int = 0
var _dp_expense: int = 0
var _dp_last: int = -1
var _skill_activations: int = 0
var _player_damage_taken: float = 0.0
var _player_hp_last: float = -1.0
var _unit_hp_last: Dictionary = {}
var _unit_damage_taken: Dictionary = {}
var _unit_attacks: Dictionary = {}
var _current_wave: int = 0
var _alive_count: int = 0
var _intermission_count: int = 0
var _result: String = ""
var _result_frame: int = -1

## ---- 截图触发（各一次） ----
var _shot_pending: Dictionary = {
	"four_types": false, "projectile": false, "elite_mix": false,
	"near_cap": false, "wave5": false,
}

## ---- 自动策略状态 ----
var _pending_place_id: StringName = &""
var _place_offset_idx: int = 0
const _PLACE_OFFSETS: Array[Vector2] = [
	Vector2(40, 0), Vector2(0, 40), Vector2(-40, 0), Vector2(0, -40),
	Vector2(60, 0), Vector2(-60, 0), Vector2(0, 60), Vector2(0, -60),
]

## ---- P2-E6D 保活开关与产品回复观测 ----
## 诊断自动保活开关：默认 true（旧版行为兼容，HP<50% 直接写 current_hp 回满，
## 绕过信号与产品结算通道）；传入用户参数 --disable-keepalive 时彻底关闭。
## 关闭状态下本探针不写 current_hp、不调用 heal()，产品内波间 heal(20)
## 照常生效并由观测器如实记录。
var _keepalive_enabled: bool = true
## 产品波间回复观测（health_changed 信号驱动，纯记录不改状态）：
## 仅统计 WaveManager 处于 INTERMISSION 期间的 HP 增加事件——该窗口内
## 产品唯一 HP 正向路径是 GameWorld 波间 heal(20)。诊断保活直接写
## current_hp 绕过信号，不会进入本计数——两类回复天然区分。
var _product_heal_count: int = 0
var _product_heal_gained: float = 0.0
## 玩家死亡时所在波次（died 回调记录）。
var _death_wave: int = -1

## ---- P2-E6F-B 经验与成长统计（信号驱动，纯记录） ----
var _exp_container: Node2D
var _orb_spawned: int = 0
var _orb_picked: int = 0
var _orb_exp_gained: int = 0
## 逐球明细：instance_id → {amount: int, picked: bool}（防重复统计的核对源）。
var _orb_detail: Dictionary = {}
var _level_changed_count: int = 0
var _level_log: Array[String] = []
var _upgrade_session_count: int = 0
var _upgrade_applied_count: int = 0
var _vitality_count: int = 0
var _upgrade_applied_log: Array[String] = []
## 短验证辅助：--stats-check-seconds=N 时 N 秒后打印报告退出（<0 = 不启用）。
var _stats_check_seconds: float = -1.0


func _initialize() -> void:
	_headless = DisplayServer.get_name() == "headless"
	# P2-E6D：用户参数在 "--" 之后（项目既有约定，diag_p2d7_full_run 同款）。
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--disable-keepalive":
			_keepalive_enabled = false
		elif arg.begins_with("--stats-check-seconds="):
			_stats_check_seconds = maxf(float(arg.get_slice("=", 1)), 0.0)
	print("[E4] === P2-E4 四敌完整五波实机验证 ===")
	print("[E4] 运行日期: %s" % Time.get_datetime_string_from_system())
	print("[E4] 版本: P2-E6F-B 观测增强基线（23 套件 / 891 断言），正式 wave_01~05.tres")
	print("[E4] keepalive_enabled=%s" % str(_keepalive_enabled))
	print("[E4] 诊断模式: %s" % (
		"常规验证（自动保活开启，HP<50% 回满）" if _keepalive_enabled
		else "生存验证（自动保活关闭，不写 current_hp 不调 heal，产品内波间回复正常生效）"))
	print("[E4] headless=%s window=%s" % [
		str(_headless), str(DisplayServer.window_get_size())])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	if _headless:
		return
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p2e4_%s.png" % file_name)
	print("[E4] 截图 probe_p2e4_%s.png f=%d" % [file_name, _frame])


func _t() -> String:
	return "%.1fs" % (_frame / 60.0)


func _say(msg: String) -> void:
	print("[E4] [%s] %s" % [_t(), msg])


func _wave_cap(wave_number: int) -> int:
	if _wave_caps.is_empty():
		for i: int in range(1, 6):
			var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
			if wave != null:
				_wave_caps[i] = wave.max_alive
	return _wave_caps.get(wave_number, 0)


## 按经验值分型：1=普通 2=快速 3=远程 5=精英（其余未知=-1）。
func _type_of(enemy: Enemy) -> int:
	var exp_value := enemy.get_experience_value()
	return exp_value if TYPE_NAMES.has(exp_value) else -1


## 当前存活四型分布 {type → count}（遍历 enemies 组，探针观测用）。
func _alive_composition() -> Dictionary:
	var comp := {}
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy == null or not is_instance_valid(enemy) or enemy.is_dead():
			continue
		var kind := _type_of(enemy)
		comp[kind] = (comp.get(kind, 0) as int) + 1
	return comp


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.BOOT:
			if not _boot_main():
				return
			_stage = Stage.RUN
			_stage_frame = 0
			_say("主场景就绪，开始自动游玩（正式五波资源）")
		Stage.RUN:
			_run_tick()
		Stage.COMPLETE_SHOT:
			_complete_tick()
		Stage.FAILED_REPORT:
			if _stage_frame >= 30:
				_report()
				printerr("[E4][RESULT] FAILED frame=%d" % _result_frame)
				_stage = Stage.DONE
				quit(2)
		Stage.DONE:
			pass


func _boot_main() -> bool:
	if _frame < 10:
		return false
	_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	current_scene = _main
	_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
	_player = _world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_hud = _main.get_node("HUDLayer/HUD") as GameHUD
	_controller = _world.get_deployment_controller()
	_dp = _world.get_dp_manager()
	_skill = _world.get_skill_controller()
	_wm = _world.get_wave_manager()
	_projectiles = _world.get_node("ProjectileContainer")
	# ---- 波次时间线 ----
	_wm.wave_started.connect(
		func(wave_number: int, _total: int, _duration: float) -> void:
			_current_wave = wave_number
			_wave_log.append("wave_%d_started@%s" % [wave_number, _t()])
			_say("第 %d 波开始（HP %.0f/%.0f）" % [
				wave_number, _player.get_current_hp(), _player.get_max_hp()])
	)
	_wm.intermission_started.connect(
		func(_next: int, _duration: float) -> void:
			_intermission_count += 1
			_wave_log.append("wave_%d_ended_intermission_%d@%s" % [
				_current_wave, _intermission_count, _t()])
			# 本回调在 GameWorld 波间 heal 级联之后执行（产品连接先建立），
			# 此处 HP 为产品回复后值；回复前值由 health_changed 观测的
			# prev 记录（见产品波间回复观测行）。
			_say("第 %d 波结束，进入第 %d 次波间（HP %.0f/%.0f，产品回复后）" % [
				_current_wave, _intermission_count,
				_player.get_current_hp(), _player.get_max_hp()])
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
				_wave_log.append("run_completed@%s" % _t())
				_say("run_completed：五波行动完成")
	)
	# ---- 敌人生成分型统计 + 击杀分型统计 ----
	_world.get_node("EnemyContainer").child_entered_tree.connect(
		func(node: Node) -> void:
			var enemy := node as Enemy
			if enemy == null:
				return
			# 波号用 WaveManager 权威值（精英入容器早于 wave_started 信号，
			# P2-D7 第三轮实证的口径修正）。
			var key: int = maxf(1, _wm.get_current_wave_number())
			var bucket: Dictionary = _spawned_by_wave.get(key, {})
			var kind := _type_of(enemy)
			bucket[kind] = (bucket.get(kind, 0) as int) + 1
			_spawned_by_wave[key] = bucket
			enemy.died.connect(
				func(_dead: Enemy) -> void:
					_killed_by_type[kind] = (_killed_by_type.get(kind, 0) as int) + 1
			)
	)
	# ---- 远程弹丸发射计数 ----
	_projectiles.child_entered_tree.connect(
		func(_node: Node) -> void:
			_shots_total += 1
			var key: int = maxf(1, _wm.get_current_wave_number())
			_shots_by_wave[key] = (_shots_by_wave.get(key, 0) as int) + 1
	)
	# ---- P2-E6F-B 经验球生成/拾取统计 ----
	# 生成：容器 child_entered_tree 每节点只触发一次 → 无重复计数；
	# 连接时机=boot（首敌死亡前很久），无漏计窗口。
	# 拾取：picked_up(amount) 仅在 try_collect 真实入账后发射
	# （experience_orb.gd:42-53），是"成功入账"权威口径；每球恰连接一次。
	_exp_container = _world.get_node("ExperienceContainer") as Node2D
	_exp_container.child_entered_tree.connect(
		func(node: Node) -> void:
			var orb := node as ExperienceOrb
			if orb == null:
				return
			_orb_spawned += 1
			var orb_key := orb.get_instance_id()
			_orb_detail[orb_key] = {"amount": orb.experience_amount, "picked": false}
			orb.picked_up.connect(
				func(amount: int) -> void:
					_orb_picked += 1
					_orb_exp_gained += amount
					var detail: Dictionary = _orb_detail.get(orb_key, {})
					detail["picked"] = true
					_orb_detail[orb_key] = detail
					_say("经验球拾取：+%d exp（第 %d 球，累计 %d exp）" % [
						amount, _orb_picked, _orb_exp_gained])
			)
			if _orb_spawned == 1:
				_say("首只经验球生成已统计（amount=%d）" % orb.experience_amount)
	)
	# ---- P2-E6F-B 等级/升级统计 ----
	# level_changed 每跨一级发一次（连升多次分别发射）→ 发射次数=真实升级次数；
	# 仅在 add_experience 实际跨级时发射，初始化不计。
	var exp_manager := _player.get_experience_manager()
	exp_manager.level_changed.connect(
		func(new_level: int) -> void:
			_level_changed_count += 1
			_level_log.append("第 %d 次升级 → 等级 %d @ %s" % [
				_level_changed_count, new_level, _t()])
	)
	# UpgradeController 在 main.tscn 根（main.tscn:33）。
	var upgrade_ctrl := _main.get_node("UpgradeController") as UpgradeController
	upgrade_ctrl.upgrade_session_started.connect(
		func() -> void:
			_upgrade_session_count += 1
	)
	# upgrade_applied 在 stats.apply_upgrade 之后发射 = 权威"成功应用"口径。
	upgrade_ctrl.upgrade_applied.connect(
		func(upgrade: UpgradeData, new_level: int) -> void:
			_upgrade_applied_count += 1
			if upgrade.effect_type == UpgradeData.EffectType.MAX_HP:
				_vitality_count += 1
			_upgrade_applied_log.append("%s（effect=%s +%.1f → 该项等级 %d）@ %s" % [
				upgrade.upgrade_id,
				UpgradeData.EffectType.find_key(upgrade.effect_type),
				upgrade.effect_value, new_level, _t()])
	)
	# ---- 存活峰值 + 超限捕获 ----
	_world.enemy_count_changed.connect(
		func(count: int) -> void:
			_alive_count = count
			var key: int = maxf(1, _wm.get_current_wave_number())
			var peak: int = _peak_alive_by_wave.get(key, 0)
			if count > peak:
				_peak_alive_by_wave[key] = count
			var cap := _wave_cap(key)
			if cap > 0 and count > cap and not _cap_flagged.has(key):
				_cap_flagged[key] = true
				_say("超限捕获：wave %d count=%d > cap=%d" % [key, count, cap])
	)
	# ---- 芬受伤 / 死亡 / 产品回复观测 ----
	_player_hp_last = _player.get_current_hp()
	_player.health_changed.connect(
		func(cur: float, _max: float) -> void:
			if cur < _player_hp_last:
				_player_damage_taken += _player_hp_last - cur
			elif cur > _player_hp_last and _wm.get_state() == WaveManager.State.INTERMISSION:
				# P2-E6D 产品波间回复观测：INTERMISSION 期间 HP 增加的
				# 唯一产品路径是 GameWorld 波间 heal(20)。诊断保活直接写
				# current_hp 绕过信号不进本计数——两类回复天然区分。
				_product_heal_count += 1
				_product_heal_gained += cur - _player_hp_last
				_say("产品波间回复观测（第 %d 次）：%.0f → %.0f（+%.0f）" % [
					_product_heal_count, _player_hp_last, cur, cur - _player_hp_last])
			_player_hp_last = cur
	)
	_player.died.connect(
		func() -> void:
			if _result.is_empty():
				_result = "FAILED"
				_result_frame = _frame
				_death_wave = _wm.get_current_wave_number()
				_say("玩家失去战斗能力（死亡波次 %d，运行时间 %s）" % [
					_death_wave, _t()])
	)
	# ---- 技能 / DP / 部署 ----
	_skill.skill_activated.connect(
		func(_data: SkillData) -> void:
			_skill_activations += 1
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
	_controller.unit_deployed.connect(
		func(unit: SupportOperator) -> void:
			_deploy_count += 1
			var unit_id: StringName = unit.get_unit_data().unit_id
			if not _unit_attacks.has(unit_id):
				_unit_attacks[unit_id] = 0
				_unit_damage_taken[unit_id] = 0.0
				_unit_hp_last[unit_id] = unit.get_current_hp()
			unit.attack_performed.connect(
				func(_e: Enemy) -> void:
					_unit_attacks[unit_id] = (_unit_attacks[unit_id] as int) + 1
			)
			unit.health_changed.connect(
				func(cur: float, _max: float) -> void:
					var prev: float = _unit_hp_last.get(unit_id, -1.0)
					if cur < prev:
						_unit_damage_taken[unit_id] = \
							(_unit_damage_taken[unit_id] as float) + (prev - cur)
					_unit_hp_last[unit_id] = cur
			)
			_say("部署成功：%s（第 %d 次）" % [unit_id, _deploy_count])
	)
	_controller.unit_defeated.connect(
		func(unit: SupportOperator) -> void:
			_defeat_count += 1
			_say("单位被击败：%s（第 %d 次）" % [
				unit.get_unit_data().unit_id, _defeat_count])
	)
	_dp_last = _dp.get_dp()
	# 第 1 波在 main._ready 即启动：wave_started 信号早于本接线（D7 已知），
	# 按 WaveManager 权威状态补记时间线首行。
	_current_wave = _wm.get_current_wave_number()
	_wave_log.append("wave_%d_started@%s（接线前已发，按状态补记）"
		% [_current_wave, _t()])
	_say("统计接线完成，初始 DP=%d，当前第 %d 波" % [_dp_last, _current_wave])
	# P2-E6D：运行开始时的玩家生命快照。
	_say("运行开始 HP %.0f/%.0f（keepalive_enabled=%s）" % [
		_player.get_current_hp(), _player.get_max_hp(), str(_keepalive_enabled)])
	return true


func _run_tick() -> void:
	# P2-E6F-B 短验证自检：N 秒后打印当前统计报告并退出（仅诊断用）。
	if _stats_check_seconds >= 0.0 and _frame >= int(_stats_check_seconds * 60.0):
		_report()
		printerr("[E4][RESULT] STATS_CHECK frame=%d" % _frame)
		_stage = Stage.DONE
		quit(0)
		return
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
	var panel := _hud.get_upgrade_panel()
	if panel != null and panel.visible:
		if _stage_frame % 10 == 0:
			panel.press_candidate(0)
			_upgrade_picks += 1
			_say("升级面板：自动选择候选 0（第 %d 次暂停-恢复）" % _upgrade_picks)
		return
	if not _world.is_action_active():
		return
	# 每秒构图心跳（四型分布 / 名额 / DP / HP）。
	if _frame % 60 == 0:
		var comp := _alive_composition()
		print("[E4-HB] [%s] wave=%d 存活 普通=%d 快速=%d 远程=%d 精英=%d 合计=%d 上限=%d dp=%d hp=%.0f/%.0f" % [
			_t(), _wm.get_current_wave_number(),
			comp.get(1, 0), comp.get(2, 0), comp.get(3, 0), comp.get(5, 0),
			_alive_count, _wave_cap(_wm.get_current_wave_number()),
			_dp.get_dp(), _player.get_current_hp(), _player.get_max_hp(),
		])
	if _stage_frame % 20 != 0:
		return
	# ---- 保活（透明辅助，P2-E6D 开关：--disable-keepalive 时整段跳过） ----
	# 关闭状态下不写 current_hp、不调用 heal()、不改受伤/无敌/死亡流程，
	# 玩家生存完全由产品机制（含波间 heal(20)）与走位决定。
	if _keepalive_enabled and not _player.is_dead():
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
	_deployment_tick()
	# ---- 截图触发（每 30 帧评估，各一次） ----
	if _frame % 30 == 0:
		_screenshot_triggers()
	# ---- 结果兜底 ----
	if _result.is_empty() and _wm.get_state() == WaveManager.State.COMPLETED:
		_result = "COMPLETE"
		_result_frame = _frame


func _screenshot_triggers() -> void:
	if _headless:
		return
	var comp := _alive_composition()
	var wave := _wm.get_current_wave_number()
	# 四型同场。
	if not _shot_pending["four_types"] and comp.get(1, 0) > 0 \
			and comp.get(2, 0) > 0 and comp.get(3, 0) > 0 and comp.get(5, 0) > 0:
		_shot_pending["four_types"] = true
		_shot("four_types")
	# 弹丸飞行（有存活弹丸 + 有存活远程虫）。
	if not _shot_pending["projectile"] and comp.get(3, 0) > 0 \
			and _projectiles.get_child_count() > 0:
		_shot_pending["projectile"] = true
		_shot("projectile")
	# 精英混编（精英 + 普通 + 快速）。
	if not _shot_pending["elite_mix"] and comp.get(5, 0) > 0 \
			and comp.get(1, 0) > 0 and comp.get(2, 0) > 0:
		_shot_pending["elite_mix"] = true
		_shot("elite_mix")
	# 接近上限（≥ cap-1）。
	var cap := _wave_cap(wave)
	if not _shot_pending["near_cap"] and cap > 0 \
			and _alive_count >= cap - 1:
		_shot_pending["near_cap"] = true
		_shot("near_cap")
	# 第五波战斗（本函数调用节拍已是每 60 帧一次，无需额外相位条件）。
	if not _shot_pending["wave5"] and wave == 5:
		_shot_pending["wave5"] = true
		_shot("wave5")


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


func _deployment_tick() -> void:
	var front_id := &"support_operator_prototype"
	var ranged_id := &"support_operator_ranged"
	if _pending_place_id != &"":
		if _controller.get_state() == DeploymentController.State.PLACEMENT:
			var spot := _player.global_position \
				+ _PLACE_OFFSETS[_place_offset_idx % _PLACE_OFFSETS.size()]
			_controller.request_place_at(spot)
			return
		_pending_place_id = &""
		return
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


func _complete_tick() -> void:
	if _hud.get_complete_panel_visible():
		if _stage_frame == 1:
			_say("行动完成界面出现，等 30 帧渲染后截图")
			return
		if _stage_frame < 30:
			return
		_shot("complete")
		_say("最终结算截图完成")
		_report()
		printerr("[E4][RESULT] COMPLETE frame=%d" % _result_frame)
		_stage = Stage.DONE
		quit(0)
	elif _stage_frame > 600:
		_say("完成面板未出现（超时）——按 COMPLETED 状态直接报告")
		_report()
		printerr("[E4][RESULT] COMPLETE_NO_PANEL frame=%d" % _result_frame)
		_stage = Stage.DONE
		quit(0)


## 终局统计报告（全部来自信号累计）。
func _report() -> void:
	print("========== P2-E4 四敌五波实战统计 ==========")
	print("结果: %s（frame=%d, %.1fs 游戏内时间）" % [
		_result if not _result.is_empty() else "UNKNOWN",
		_result_frame, _result_frame / 60.0])
	print("波次时间线:")
	for line: String in _wave_log:
		print("  ", line)
	print("每波生成（分型）:")
	for wave: int in _spawned_by_wave:
		var bucket: Dictionary = _spawned_by_wave[wave]
		print("  wave %d: 普通=%d 快速=%d 远程=%d 精英=%d" % [
			wave, bucket.get(1, 0), bucket.get(2, 0),
			bucket.get(3, 0), bucket.get(5, 0)])
	var total_by_type := {1: 0, 2: 0, 3: 0, 5: 0}
	for wave: int in _spawned_by_wave:
		var bucket: Dictionary = _spawned_by_wave[wave]
		for kind: int in total_by_type:
			total_by_type[kind] = (total_by_type[kind] as int) \
				+ (bucket.get(kind, 0) as int)
	print("生成合计: 普通=%d 快速=%d 远程=%d 精英=%d" % [
		total_by_type[1], total_by_type[2], total_by_type[3], total_by_type[5]])
	var killed := {1: 0, 2: 0, 3: 0, 5: 0}
	for kind: int in killed:
		killed[kind] = (_killed_by_type.get(kind, 0) as int)
	print("击杀合计: 普通=%d 快速=%d 远程=%d 精英=%d" % [
		killed[1], killed[2], killed[3], killed[5]])
	print("峰值存活/波: %s（上限 8/12/16/20/24）" % str(_peak_alive_by_wave))
	print("超限捕获: %s" % ("无" if _cap_flagged.is_empty() else str(_cap_flagged)))
	print("远程弹丸发射: 总=%d 每波=%s" % [_shots_total, str(_shots_by_wave)])
	print("波间次数: %d | 升级暂停-恢复: %d 次" % [_intermission_count, _upgrade_picks])
	print("回复分类: 产品波间 heal %d 次 / 累计 %.0f HP | 诊断保活 %d 次 / 累计 %.0f HP（开关 %s）" % [
		_product_heal_count, _product_heal_gained,
		_assist_heals, _assist_hp_restored, "开" if _keepalive_enabled else "关"])
	print("芬受伤: %.1f（含产品回复抵消前的实际承伤累计）" % _player_damage_taken)
	for unit_id: StringName in _unit_attacks:
		print("单位 %s: 攻击 %d 次 承伤 %.1f" % [
			unit_id, _unit_attacks[unit_id],
			_unit_damage_taken.get(unit_id, 0.0)])
	print("技能触发: %d 次" % _skill_activations)
	print("DP: 收入 %d 支出 %d 最终 %d | 部署 %d 次 / 被击败 %d 次" % [
		_dp_income, _dp_expense, _dp.get_dp(), _deploy_count, _defeat_count])
	print("玩家最终状态: %s（HP %.0f/%.0f）%s" % [
		"存活" if not _player.is_dead() else "失去战斗能力",
		_player.get_current_hp(), _player.get_max_hp(),
		"" if _death_wave < 0 else "（死亡于第 %d 波，%s）" % [_death_wave, _t()]])
	print("生成失败统计: 现有系统无统计接口（try_spawn_one_of 仅返回 bool），未记录")
	# ---- P2-E6F-B 经验与成长统计 ----
	print("--- 经验与成长统计 ---")
	var orb_alive := 0
	if is_instance_valid(_exp_container):
		for node: Node in _exp_container.get_children():
			var orb := node as ExperienceOrb
			if orb != null and not orb.is_picked_up():
				orb_alive += 1
	var unpicked := _orb_spawned - _orb_picked
	print("经验球生成数: %d" % _orb_spawned)
	print("成功拾取数: %d | 实际拾取经验总量: %d" % [_orb_picked, _orb_exp_gained])
	print("未拾取数: %d（生成−拾取）| 终局容器内未拾取 orb: %d" % [unpicked, orb_alive])
	if unpicked != orb_alive:
		print("统计警告: 生成−拾取(%d) ≠ 终局容器未拾取(%d)——差异如实报告，未修正" % [
			unpicked, orb_alive])
	print("经验拾取率: %s" % (
		"%.1f%%" % (100.0 * float(_orb_picked) / float(_orb_spawned))
		if _orb_spawned > 0 else "N/A（生成数为 0）"))
	var exp_manager := _player.get_experience_manager()
	print("最终等级: %d | 当前经验: %d | 下一级阈值: %d | 实际升级次数: %d" % [
		exp_manager.current_level, exp_manager.current_experience,
		exp_manager.experience_to_next_level, _level_changed_count])
	print("升级面板打开次数: %d | 成功应用升级次数: %d | vitality(MAX_HP) 次数: %d" % [
		_upgrade_session_count, _upgrade_applied_count, _vitality_count])
	print("候选按钮按压次数（辅助调试口径，非成功应用口径）: %d" % _upgrade_picks)
	for line: String in _level_log:
		print("  升级明细: ", line)
	for line: String in _upgrade_applied_log:
		print("  应用明细: ", line)
	print("=============================================")
