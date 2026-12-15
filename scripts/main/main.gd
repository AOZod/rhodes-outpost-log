extends Node
## 唯一启动入口，只负责模块装配：
## 1. 静态 Demo 场景在自身 _ready 中把 OperatorPlayer 的干员数据
##    直接交给 GameHUD（子节点先就绪，父节点 _ready 最后执行）。
## 2. 把 GameWorld 的敌人数量变化信号接到 GameHUD。
## 3. 把玩家的生命变化与死亡信号接到 HUD / GameWorld（行动状态）。
## 4. 把玩家的经验/等级成长信号接到 HUD，并推送一次初始等级与经验。
## 5. 把运行时属性变化接到 HUD 战斗属性行，并推送一次初始属性。
## 6. 装配三选一升级控制器（注入玩家、GameWorld、升级面板）。
## 7. 波次系统（P2-D1）：GameWorld 内 WaveManager 驱动波次节奏；
##    玩家死亡时终止波次（STOPPED），全部波次完成时显示行动完成界面。
## 8. 技能系统（P2-D3）：GameWorld 内 DPManager + 玩家侧技能控制器
##    驱动「冲锋号令·α型」充能；技力/DP/发动提示信号接入 HUD。
## 9. 部署系统（P2-D4）：GameWorld 内 DeploymentController 管理
##    支援单位部署/撤回/再部署；状态/冷却/失败信号接入 HUD，
##    部署按钮按下按控制器状态分流。
## 未来动态生成干员时，改为显式 initialize(data) 接口。
## 不承载任何具体玩法逻辑；后续系统作为 WorldRoot / GameSession 的子模块加入。

@onready var _player: OperatorPlayer = $WorldRoot/GameWorld/Operators/OperatorPlayer
@onready var _game_world: GameWorld = $WorldRoot/GameWorld
@onready var _hud: GameHUD = $HUDLayer/HUD
@onready var _upgrade_controller: UpgradeController = $UpgradeController

## 本局战绩统计追踪器（P2-F3）：集中连接真实游戏信号采集五项统计；
## 随本场景创建与释放，场景切换后旧局统计自然失效。
var _run_summary := RunSummaryTracker.new()


func _ready() -> void:
	_hud.setup_operator(_player.operator_data)
	_game_world.enemy_count_changed.connect(_hud.update_enemy_count)
	_player.health_changed.connect(_hud.update_health)
	_player.died.connect(_on_player_died)
	var exp_manager := _player.get_experience_manager()
	exp_manager.level_changed.connect(_hud.update_level)
	exp_manager.experience_changed.connect(_hud.update_experience)
	_player.get_runtime_stats().stat_changed.connect(_on_stats_changed)
	_hud.update_level(exp_manager.current_level)
	_hud.update_experience(
		exp_manager.current_experience, exp_manager.experience_to_next_level
	)
	_push_stats_to_hud()
	_upgrade_controller.setup(_player, _game_world, _hud.get_upgrade_panel())
	# 本局战绩统计（P2-F3）：连接真实游戏信号源（波次/真死亡链/等级/
	# 升级应用/部署成功）；升级控制器 setup 后连接保证 upgrade_applied
	# 不缺帧。第 1 波由 GameWorld._ready 先行启动，追踪器内部补推当前波次。
	_run_summary.setup(_game_world, _upgrade_controller, _player)
	# 波次信号 → HUD 波次行（P2-D1）：波次/间隔切换立即更新，
	# 剩余时间整秒节流刷新（HUD 不逐帧重建）。
	# 注意装配顺序：GameWorld._ready 先于本节点运行，第 1 波的
	# wave_started 已在此连接前发出——连接后主动推送当前波次状态，
	# 保证 HUD 波次行不缺首帧。
	var wave_manager := _game_world.get_wave_manager()
	wave_manager.wave_started.connect(_hud.show_wave_started)
	wave_manager.wave_time_changed.connect(_hud.update_wave_time)
	wave_manager.intermission_started.connect(_hud.show_intermission)
	wave_manager.intermission_time_changed.connect(_hud.update_intermission_time)
	# 精英出场提示（P2-D2）：仅实际生成成功时由 WaveManager 发出，
	# HUD 顶部中央短提示（生成失败静默跳过，不误报）。
	wave_manager.elite_spawned.connect(_hud.show_elite_alert)
	# 行动状态 → HUD（P2-D2）：升级暂停/失败/完成统一经 GameWorld
	# 转发，HUD 据此冻结/恢复精英提示计时。
	_game_world.action_active_changed.connect(_hud.set_action_active)
	# 技能充能与 DP（P2-D3）：控制器/DP 管理器信号 → HUD，
	# 连接后主动推送当前值（技能控制器 setup 时已推送一次首帧，
	# 此处连接晚于 GameWorld._ready，需补推防缺失）。
	var skill_controller := _game_world.get_skill_controller()
	var dp_manager := _game_world.get_dp_manager()
	if skill_controller != null and dp_manager != null:
		# 技能名数据化（P3-A）：HUD 从技能静态数据读取显示名。
		_hud.setup_skill(skill_controller.get_skill_data())
		skill_controller.sp_changed.connect(_hud.update_skill_sp)
		skill_controller.skill_activated.connect(_hud.show_skill_activated)
		dp_manager.dp_changed.connect(_hud.update_dp)
		_hud.update_skill_sp(skill_controller.get_sp(), skill_controller.get_max_sp())
		_hud.update_dp(dp_manager.get_dp())
	# 部署系统（P2-D4 / P2-D6 双单位）：控制器状态/冷却/失败信号 → HUD；
	# 两个部署按钮按下按控制器当前状态分流（IDLE→进入对应类型选位、
	# PLACEMENT→取消、在场→撤回对应类型）；连接后主动推送当前状态。
	var deployment := _game_world.get_deployment_controller()
	if deployment != null:
		if deployment.get_unit_data() != null:
			_hud.setup_deploy_button(deployment.get_unit_data().dp_cost)
		# 远程类型费用注入（P2-D6；未配置远程类型时按钮保持禁用）。
		var ranged_data := deployment.get_unit_data_by_id(&"support_operator_ranged")
		if ranged_data != null:
			_hud.setup_ranged_button(ranged_data.dp_cost)
		deployment.deployment_state_changed.connect(_hud.update_deployment_state)
		# per-type 冷却（P2-D6 统一入口；旧前线信号兼容保留连接）。
		deployment.unit_cooldown_changed.connect(_hud.update_unit_cooldown)
		deployment.redeploy_cooldown_changed.connect(_hud.update_redeploy_cooldown)
		deployment.deployment_failed.connect(_hud.show_deployment_failed)
		# 选位目标提示（P2-D7 任务 E）：切换选位类型时更新提示文案。
		deployment.placement_target_changed.connect(_hud.update_placement_target)
		# 撤回/被击败文案区分（P2-D5→P2-D6 per-type）：HUD 记录撤离
		# 原因与类型供冷却态渲染；同时精确更新该类型在场标志。
		deployment.unit_recalled.connect(
			func(unit: SupportOperator) -> void:
				_hud.notify_unit_removed(unit.get_unit_data().unit_id, false)
				_hud.show_unit_recalled(unit.get_unit_data().unit_id)
		)
		deployment.unit_defeated.connect(
			func(unit: SupportOperator) -> void:
				_hud.notify_unit_removed(unit.get_unit_data().unit_id, true)
				_hud.show_unit_defeated(unit.get_unit_data().unit_id)
		)
		# 单位生命显示（P2-D5→P2-D6 双实例）：新实例部署时按类型连接其
		# health_changed 并主动推送当前值（单位死亡释放后连接随节点自动断开）。
		deployment.unit_deployed.connect(_on_unit_deployed)
		_hud.deploy_button_pressed.connect(_on_deploy_button_pressed)
		_hud.ranged_button_pressed.connect(_on_ranged_button_pressed)
		_hud.update_deployment_state(deployment.get_state())
	if wave_manager.get_state() == WaveManager.State.ACTIVE:
		_hud.show_wave_started(
			wave_manager.get_current_wave_number(),
			wave_manager.get_total_waves(),
			wave_manager.get_remaining_seconds(),
		)
	_game_world.run_finished.connect(_on_run_finished)
	# 暂停面板（P2-F2）：「继续行动」按钮经信号交装配层恢复；
	# ESC 进入/恢复在 _unhandled_input 统一路由。
	_hud.pause_resume_requested.connect(_on_pause_resume_requested)


## ---------- 局内暂停（P2-F2） ----------
## ESC 单键双语义：暂停面板打开 → 恢复行动；未打开 → 资格检查通过
## 则进入暂停。资格链：行动激活（覆盖 ACTIVE/INTERMISSION 允许、
## 失败/完成/STOPPED/升级会话禁止——全部经 set_action_active(false)
## 冻结）＋ 非菜单暂停持有 ＋ 非部署选位（Esc 在选位中由
## DeploymentController 取消选位并标记已处理，本路由不会收到）。
## 升级面板可见时 ESC 完全旁路（不干扰升级流程——升级会话期间
## action 必为 false，本检查是升级面板在暂停中弹出的兜底防线）。
## 每次有效路由后 set_input_as_handled，防止同一次 ESC 被其它逻辑
## 重复处理。
func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		_handle_escape_key()


func _handle_escape_key() -> void:
	var upgrade_panel := _hud.get_upgrade_panel()
	if upgrade_panel != null and upgrade_panel.visible:
		return
	if _hud.is_pause_panel_visible():
		_exit_menu_pause()
		get_viewport().set_input_as_handled()
		return
	if _can_enter_pause():
		_hud.show_pause_panel()
		_game_world.set_menu_paused(true)
		get_viewport().set_input_as_handled()


## 暂停入口资格检查（详见 _unhandled_input 注释）。
func _can_enter_pause() -> bool:
	if _game_world.is_menu_paused() or not _game_world.is_action_active():
		return false
	var deployment := _game_world.get_deployment_controller()
	if deployment != null and deployment.is_in_placement():
		return false
	return true


## 退出暂停并恢复行动（ESC / 「继续行动」共用；set_menu_paused(false)
## 内部经 set_action_active(true) 恢复全部子系统）。
func _exit_menu_pause() -> void:
	_hud.hide_pause_panel()
	_game_world.set_menu_paused(false)


## 暂停面板「继续行动」按下（防御：仅在持有态响应）。
func _on_pause_resume_requested() -> void:
	if _game_world.is_menu_paused():
		_exit_menu_pause()


## 运行时属性变化（升级强化等）：同步 HUD 战斗属性行。
func _on_stats_changed(_stat_name: StringName) -> void:
	_push_stats_to_hud()


## 部署成功（P2-D5→P2-D6 双实例）：按类型连接新实例的生命信号
##（受伤即时刷新对应 HUD 血条）并立即推送部署时满血值；
## 单位释放后连接随节点自动断开。同时精确通知 HUD 该类型在场。
func _on_unit_deployed(unit: SupportOperator) -> void:
	if unit.get_unit_data() != null \
			and unit.get_unit_data().unit_id == &"support_operator_ranged":
		unit.health_changed.connect(_hud.update_ranged_health)
		_hud.update_ranged_health(unit.get_current_hp(), unit.get_max_hp())
		_hud.notify_unit_deployed(&"support_operator_ranged")
	else:
		unit.health_changed.connect(_hud.update_unit_health)
		_hud.update_unit_health(unit.get_current_hp(), unit.get_max_hp())
		_hud.notify_unit_deployed(&"support_operator_prototype")


## 前线部署按钮按下（P2-D4→P2-D6）：按部署控制器当前状态分流——
## IDLE 进入前线位置选择模式（DP 不足由控制器拒绝并反馈 HUD）；
## PLACEMENT 取消（不扣 DP）；前线在场时撤回（不返还 DP、进入冷却）。
## 其余状态（冷却中 / 终止态）按钮已禁用，理论不可达，忽略。
func _on_deploy_button_pressed() -> void:
	_handle_deploy_button_for(&"support_operator_prototype")


## 远程部署按钮按下（P2-D6）：分流逻辑同前线，目标类型为远程。
func _on_ranged_button_pressed() -> void:
	_handle_deploy_button_for(&"support_operator_ranged")


## 部署按钮意图分流（per-type 共用，P2-D7 任务 E 选位切换）：
## - 非选位中：该类型在场→撤回该类型；否则进入该类型选位
##   （冷却/满员/DP/行动资格由 enter_placement_mode 精确拒绝）。
## - 选位中：点击的按钮=当前选位类型→取消本次选位（不扣 DP）；
##   点击另一类型按钮→直接切换选位目标（重新检查该类型资格与
##   DP，切换不扣费，失败保持当前选位）。
## P2-D6 修复保留：聚合状态（DEPLOYED=任一单位在场）不能作按钮
## 路由依据——per-type 意图判断（GUI 探针实测旧路由误送 recall）。
func _handle_deploy_button_for(unit_id: StringName) -> void:
	var deployment := _game_world.get_deployment_controller()
	if deployment == null:
		return
	if deployment.get_state() == DeploymentController.State.PLACEMENT:
		if deployment.get_placement_target_id() == unit_id:
			deployment.cancel_placement()
		else:
			deployment.enter_placement_mode(unit_id)
		return
	if deployment.get_deployed_unit_by_id(unit_id) != null:
		deployment.recall_unit(unit_id)
		return
	deployment.enter_placement_mode(unit_id)


func _push_stats_to_hud() -> void:
	var stats := _player.get_runtime_stats()
	_hud.update_combat_stats(stats.attack_damage, stats.attack_range, stats.move_speed)


## 玩家失去战斗能力：永久终止本次行动并显示失败界面。
## set_action_active(false) 冻结战斗（停止生成/敌人追逐/自动攻击/
## 接触伤害/玩家操控），stop_run 让波次系统进入 STOPPED——
## 波次与间隔计时停止、不再切换下一波、失败后无法恢复行动。
## 升级控制器同步取消一切待处理强化（失败状态不得继续获得强化）。
## 经验拾取随玩家死亡一并停止。失败优先：即使波次恰在同帧完成，
## 失败界面也覆盖完成流程（GameWorld 完成转发侧同样做了死亡检查）。
func _on_player_died() -> void:
	_game_world.set_action_active(false)
	_game_world.stop_run()
	# 本局统计定格并推给结算面板（P2-F3）：失败优先——与完成的同帧
	# 竞争中先到者冻结统计，settle 幂等不会二次覆盖。
	_run_summary.settle()
	_hud.set_run_summary(_run_summary.get_stats())
	_hud.show_action_failed()


## 全部波次完成：停止战斗行动（由 GameWorld 完成转发侧执行）并显示
## 行动完成界面。与失败界面互斥（HUD 层保证同时只显示一个）。
func _on_run_finished() -> void:
	_run_summary.settle()
	_hud.set_run_summary(_run_summary.get_stats())
	_hud.show_action_complete()


## 本局统计追踪器访问器（测试与调试用，P2-F3）。
func get_run_summary() -> RunSummaryTracker:
	return _run_summary
