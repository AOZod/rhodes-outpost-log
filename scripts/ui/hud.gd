class_name GameHUD
extends Control
## 主 HUD：项目标题、干员信息、敌人数量、波次进度、生命状态、等级经验、
## 操作提示、行动失败界面与行动完成界面。
##
## 结构：HUD (Full Rect) → MarginContainer → VBoxContainer → 多个 Label/进度条；
## 行动失败/完成面板为全屏覆盖层（默认隐藏，二者互斥——同时只显示一个）。
## 布局完全依赖锚点与容器，不依赖 640x360 固定坐标；
## 操作提示通过 size_flags + 对齐沉底，任何视口尺寸下均可见。
## 干员信息、敌人数量、波次、生命值、等级、经验均由装配层/信号驱动注入，
## 仅在数值变化时更新，不做逐帧刷新。

@onready var _operator_label: Label = %OperatorLabel
@onready var _enemy_count_label: Label = %EnemyCountLabel
@onready var _wave_label: Label = %WaveLabel
@onready var _wave_bar: ProgressBar = %WaveBar
@onready var _health_label: Label = %HealthLabel
@onready var _health_bar: ProgressBar = %HealthBar
@onready var _stats_label: Label = %StatsLabel
@onready var _level_label: Label = %LevelLabel
@onready var _experience_label: Label = %ExperienceLabel
@onready var _experience_bar: ProgressBar = %ExperienceBar
@onready var _failed_panel: Control = %FailedPanel
@onready var _restart_button: Button = %RestartButton
@onready var _failed_menu_button: Button = %FailedMenuButton
@onready var _complete_panel: Control = %CompletePanel
@onready var _complete_restart_button: Button = %CompleteRestartButton
@onready var _complete_menu_button: Button = %CompleteMenuButton
@onready var _failed_stat_labels: Array[Label] = [
	%FailedWaveStat, %FailedKillStat, %FailedLevelStat,
	%FailedUpgradeStat, %FailedDeployStat,
]
@onready var _complete_stat_labels: Array[Label] = [
	%CompleteWaveStat, %CompleteKillStat, %CompleteLevelStat,
	%CompleteUpgradeStat, %CompleteDeployStat,
]
@onready var _pause_panel: Control = %PausePanel
@onready var _pause_resume_button: Button = %PauseResumeButton
@onready var _pause_restart_button: Button = %PauseRestartButton
@onready var _pause_menu_button: Button = %PauseMenuButton
@onready var _upgrade_panel: UpgradePanel = %UpgradePanel
@onready var _elite_alert_label: Label = %EliteAlertLabel
@onready var _skill_label: Label = %SkillLabel
@onready var _skill_bar: ProgressBar = %SkillBar
@onready var _dp_label: Label = %DPLabel
@onready var _skill_alert_label: Label = %SkillAlertLabel
@onready var _deploy_status_label: Label = %DeployStatusLabel
@onready var _deploy_button: Button = %DeployButton
@onready var _ranged_button: Button = %DeployButtonRanged
@onready var _placement_hint_label: Label = %PlacementHintLabel
@onready var _unit_hp_row: HBoxContainer = %UnitHpRow
@onready var _unit_hp_bar: ProgressBar = %UnitHpBar
@onready var _unit_hp_value: Label = %UnitHpValue
@onready var _unit_hp_row_ranged: HBoxContainer = %UnitHpRowRanged
@onready var _unit_hp_bar_ranged: ProgressBar = %UnitHpBarRanged
@onready var _unit_hp_value_ranged: Label = %UnitHpValueRanged

## 波次显示状态（信号携带的数据缓存，供整秒刷新时复用）。
var _wave_number: int = 0
var _total_waves: int = 0
## 间隔阶段要提示的下一波序号（0 = 不在间隔阶段）。
var _intermission_next: int = 0

## 精英出场提示显示总时长（秒）与末尾淡出时长（秒）（P2-D2）。
const ELITE_ALERT_DURATION: float = 1.8
const ELITE_ALERT_FADE: float = 0.4
## 精英出场提示剩余时间（秒；<= 0 表示当前不显示）。
var _elite_alert_time_left: float = 0.0
## 技能发动提示显示总时长（秒）与末尾淡出时长（秒）（P2-D3）。
const SKILL_ALERT_DURATION: float = 1.4
const SKILL_ALERT_FADE: float = 0.3
## 技能发动提示剩余时间（秒；<= 0 表示当前不显示）。
var _skill_alert_time_left: float = 0.0
## 技能显示名（P3-A：来自 SkillData.display_name，经 setup_skill 注入；
## 替换此前硬编码的芬技能名。未注入时为空串）。
var _skill_display_name: String = ""
## 行动状态缓存（P2-D2）：行动冻结（升级界面等）时提示计时冻结。
var _hud_action_active: bool = true

## 低血警告阈值比例（P2-E7-B）：生命比例 ≤ 此值进入警告态
## （fill 切换琥珀警告样式 + 透明度脉动）。0 血不警告（死亡结算接管）。
const LOW_HEALTH_RATIO: float = 0.3
## 低血警告 fill 样式（琥珀色，与波次条/重要提示色系同族；
## 独立资源不共享，切换不影响其他进度条）。
const LOW_HP_FILL: StyleBoxFlat = preload("res://resources/ui/hp_fill_low.tres")
## 低血脉动半周期（秒）：透明度 1.0 ↔ 0.55 往返。
const LOW_HP_PULSE_HALF: float = 0.3
## 低血警告态标志（状态翻转才动作——update_health 高频调用幂等）。
var _low_hp_active: bool = false
## 正常 fill 样式引用（_ready 时从 HealthBar 覆写中取出，恢复用）。
var _normal_hp_fill: StyleBoxFlat = null
## 低血脉动循环 Tween（null = 未运行）。
var _low_hp_tween: Tween = null

## 前线部署费用缓存（setup_deploy_button 注入；0 = 未注入，按钮保持禁用）。
var _deploy_cost: int = 0
## 场景切换防重复标志（P2-F1）：一次点击只允许触发一次切换——
## reload/change_scene 均在帧末延迟执行，同帧内第二次点击会被本标志拦下。
var _switching_scene: bool = false
## 主菜单场景路径（P2-F1；失败/完成界面「返回主菜单」共用）。
const MAIN_MENU_SCENE_PATH := "res://scenes/main/main_menu.tscn"
## 远程部署费用缓存（P2-D6；setup_ranged_button 注入）。
var _ranged_cost: int = 0
## 部署状态缓存（DeploymentController.State；-1 = 未初始化）。
var _deploy_state: int = -1
## 当前 DP 缓存（部署按钮可用性联动用）。
var _deploy_dp: int = 0
## 前线再部署冷却剩余整秒缓存。
var _deploy_cooldown_second: int = 0
## 远程再部署冷却剩余整秒缓存（P2-D6）。
var _ranged_cooldown_second: int = 0
## 前线 / 远程单位在场标志（P2-D6 per-type 精确状态）。
## 来源一：notify_unit_deployed / notify_unit_removed（生产信号路径）；
## 来源二：update_deployment_state(DEPLOYED) 的单类型兼容推断
##（P2-D4/P2-D5 测试直接驱动旧 API，未收到过 per-type 通知时启用）。
var _front_deployed: bool = false
var _ranged_deployed: bool = false
## 是否收到过 per-type 通知（true 后旧 API 不再推断对应类型）。
var _front_state_known: bool = false
var _ranged_state_known: bool = false
## 最近一次部署失败原因文本（空 = 无；下一次状态刷新时清除）。
var _deploy_fail_text: String = ""
## 撤离原因（P2-D5→P2-D6 per-type）：冷却状态文案区分——
## &"recalled" = 主动撤回；&"defeated" = 被击败撤离战场；空 = 未知。
var _deploy_end_reason: StringName = &""
var _ranged_end_reason: StringName = &""

## 前线部署按钮被按下时发出（部署/取消/撤回的意图分流由装配层按
## 控制器当前状态决定，HUD 只报告点击）。
signal deploy_button_pressed

## 远程部署按钮被按下时发出（P2-D6；意图分流同上）。
signal ranged_button_pressed

## 暂停面板「继续行动」被按下时发出（P2-F2；恢复决策由装配层执行——
## HUD 只报告点击，与部署按钮同一范式）。
signal pause_resume_requested


func _ready() -> void:
	# 低血警告（P2-E7-B）：取出 tscn 覆写的正常 fill 样式引用，
	# 供退出警告态时精确还原（不修改共享资源，只切本条的覆写）。
	_normal_hp_fill = _health_bar.get_theme_stylebox("fill") as StyleBoxFlat
	_restart_button.pressed.connect(_on_restart_pressed)
	_complete_restart_button.pressed.connect(_on_restart_pressed)
	_failed_menu_button.pressed.connect(_on_menu_pressed)
	_complete_menu_button.pressed.connect(_on_menu_pressed)
	# 暂停面板（P2-F2）：继续行动经信号交装配层恢复；重新行动/返回
	# 主菜单复用失败/完成面板同款场景切换处理（reload/change_scene，
	# 暂停持有标志随旧场景释放，新局无残留）。
	_pause_resume_button.pressed.connect(func() -> void: pause_resume_requested.emit())
	_pause_restart_button.pressed.connect(_on_restart_pressed)
	_pause_menu_button.pressed.connect(_on_menu_pressed)
	_wave_label.visible = false
	_wave_bar.visible = false
	_elite_alert_label.visible = false
	_skill_alert_label.visible = false
	_placement_hint_label.visible = false
	_deploy_button.pressed.connect(func() -> void: deploy_button_pressed.emit())
	_ranged_button.pressed.connect(func() -> void: ranged_button_pressed.emit())
	if _deploy_cost <= 0:
		_deploy_button.disabled = true
	if _ranged_cost <= 0:
		_ranged_button.disabled = true


## 用干员静态数据刷新干员信息栏。
func setup_operator(data: OperatorData) -> void:
	_operator_label.text = "当前干员：%s　职业：%s · %s" % [
		data.display_name, data.profession_display_name, data.branch_display_name,
	]


## 刷新敌人数量显示。仅在数量变化时由信号驱动调用。
func update_enemy_count(count: int) -> void:
	_enemy_count_label.text = "当前敌人数量：%d" % count


## ---------- 波次显示（P2-D1） ----------
## 战斗阶段：第 N/总 波　剩余 MM:SS + 波内剩余进度条；
## 间隔阶段：下一波：第 N 波　准备 MM:SS（不显示成当前波仍有战斗时间）。
## 全部由 WaveManager 信号驱动：波次/间隔切换立即更新，整秒变化节流刷新。


## 波次开始（WaveManager.wave_started）。
func show_wave_started(wave_number: int, total_waves: int, duration_seconds: float) -> void:
	_wave_number = wave_number
	_total_waves = total_waves
	_intermission_next = 0
	_wave_label.visible = true
	_wave_bar.visible = true
	_wave_bar.max_value = maxf(duration_seconds, 0.001)
	_wave_bar.value = maxf(duration_seconds, 0.001)
	_wave_label.text = "第 %d/%d 波　剩余 %s" % [
		wave_number, total_waves, _format_clock(duration_seconds),
	]


## 波次剩余整秒变化（WaveManager.wave_time_changed）。
func update_wave_time(remaining_seconds: int) -> void:
	if _intermission_next > 0 or _total_waves <= 0:
		return
	var remaining := float(remaining_seconds)
	_wave_bar.value = remaining
	_wave_label.text = "第 %d/%d 波　剩余 %s" % [
		_wave_number, _total_waves, _format_clock(remaining),
	]


## 波次间隔开始（WaveManager.intermission_started）。
func show_intermission(next_wave_number: int, duration_seconds: float) -> void:
	_intermission_next = next_wave_number
	_wave_label.visible = true
	_wave_bar.visible = false
	_wave_label.text = "下一波：第 %d/%d 波　准备 %s" % [
		next_wave_number, _total_waves, _format_clock(duration_seconds),
	]


## 间隔剩余整秒变化（WaveManager.intermission_time_changed）。
func update_intermission_time(remaining_seconds: int) -> void:
	if _intermission_next <= 0:
		return
	_wave_label.text = "下一波：第 %d/%d 波　准备 %s" % [
		_intermission_next, _total_waves, _format_clock(float(remaining_seconds)),
	]


## 秒数转 MM:SS 时钟文本（向上取整语义由信号侧保证）。
func _format_clock(seconds: float) -> String:
	var total := maxi(ceili(seconds), 0)
	return "%02d:%02d" % [total / 60, total % 60]


## ---------- 精英出场提示（P2-D2） ----------
## 精英成功生成时由装配层接到 WaveManager.elite_spawned 触发；
## 顶部中央短提示，约 1.8 秒后淡出。行动冻结（升级界面等）期间
## 计时暂停；失败/完成界面出现时立即隐藏。


## 显示精英出场提示（WaveManager.elite_spawned）。波次序号参数仅为
## 保持与信号签名兼容（当前文案不区分波次）。
func show_elite_alert(_wave_number: int = 0) -> void:
	_elite_alert_time_left = ELITE_ALERT_DURATION
	_elite_alert_label.modulate.a = 1.0
	_elite_alert_label.visible = true


## ---------- 技能充能与 DP 显示（P2-D3） ----------
## 装配层把 FangSkillController.sp_changed / skill_activated 与
## DPManager.dp_changed 接入本组件；仅在数值变化时更新文本与进度条，
## 不逐帧重建节点。技能发动提示与精英提示同为顶部中央短提示
## （位于精英提示下方一行），行动冻结期间计时暂停，
## 失败/完成界面出现时立即隐藏。


## 注入技能静态数据（P3-A：技能名数据化）。装配层在推送技力前调用。
## 技能名为空（无技能干员或未注入）时技力行只显示数值部分。
func setup_skill(skill: SkillData) -> void:
	_skill_display_name = skill.display_name if skill != null else ""


## 刷新技能技力显示（FangSkillController.sp_changed）。
## 文本 = 技能显示名 + 向下取整整数技力；进度条按浮点比值填充。
func update_skill_sp(current_sp: float, max_sp: float) -> void:
	_skill_label.text = "%s　技力 %d/%d" % [
		_skill_display_name,
		floori(maxf(current_sp, 0.0)), ceili(maxf(max_sp, 0.0)),
	]
	_skill_bar.max_value = maxf(max_sp, 0.001)
	_skill_bar.value = clampf(current_sp, 0.0, maxf(max_sp, 0.001))


## 刷新 DP 显示（DPManager.dp_changed）。
func update_dp(current_dp: int) -> void:
	_dp_label.text = "DP %d" % maxi(current_dp, 0)
	_deploy_dp = maxi(current_dp, 0)
	_refresh_deployment_ui()


## ---------- 部署 UI（P2-D4 单单位 → P2-D6 双单位） ----------
## 装配层把 DeploymentController 的状态 / 冷却 / 失败 / 在场变化信号接入
## 本组件；两个部署按钮（前线 / 远程）各自按 per-type 状态渲染：
## 可部署 / DP 不足 / 已部署（按钮变撤回）/ 再部署冷却倒计时 /
## 全场上限满 / 行动已终止 / 选位取消。部署按钮按下经
## deploy_button_pressed / ranged_button_pressed 信号交给装配层分流
## （HUD 只报告点击，不决定行为）。全部信号驱动，不逐帧重建。
## per-type 状态来源：
## - notify_unit_deployed / notify_unit_removed：生产路径精确通知；
## - update_deployment_state(DEPLOYED)：单类型兼容推断（P2-D4/P2-D5
##   测试直接驱动旧 API；收到过 per-type 通知后不再推断）。

## 注入前线部署费用并初始化部署行（装配层在信号连接后调用）。
func setup_deploy_button(dp_cost: int) -> void:
	_deploy_cost = maxi(dp_cost, 0)
	_refresh_deployment_ui()


## 注入远程部署费用（P2-D6；装配层在信号连接后调用）。
func setup_ranged_button(dp_cost: int) -> void:
	_ranged_cost = maxi(dp_cost, 0)
	_refresh_deployment_ui()


## 部署状态变化（DeploymentController.deployment_state_changed）。
## 全局聚合状态；per-type 在场标志仅在未收到过精确通知时推断。
func update_deployment_state(state: int) -> void:
	_deploy_state = state
	_deploy_fail_text = ""
	# 离开选位模式时还原选位提示文案（P2-D7 任务 E：切换提示不残留）。
	if state != DeploymentController.State.PLACEMENT:
		_placement_hint_label.text = "选择部署位置　左键确认 / 右键或 Esc 取消"
	# 撤离原因仅在冷却态保持（撤回/被击败信号先于冷却状态到达）。
	if state != DeploymentController.State.REDEPLOY_COOLDOWN:
		_deploy_end_reason = &""
		_ranged_end_reason = &""
	if not _front_state_known:
		_front_deployed = state == DeploymentController.State.DEPLOYED
	if not _ranged_state_known:
		_ranged_deployed = false
	_refresh_deployment_ui()


## per-type 精确通知：该类型单位部署成功（P2-D6 生产路径）。
func notify_unit_deployed(unit_id: StringName) -> void:
	if unit_id == &"support_operator_ranged":
		_ranged_deployed = true
		_ranged_state_known = true
	else:
		_front_deployed = true
		_front_state_known = true
	_refresh_deployment_ui()


## per-type 精确通知：该类型单位离场（撤回或被击败，P2-D6 生产路径）。
func notify_unit_removed(unit_id: StringName, defeated: bool) -> void:
	var reason := &"defeated" if defeated else &"recalled"
	if unit_id == &"support_operator_ranged":
		_ranged_deployed = false
		_ranged_state_known = true
		_ranged_end_reason = reason
	else:
		_front_deployed = false
		_front_state_known = true
		_deploy_end_reason = reason
	_refresh_deployment_ui()


## per-type 冷却剩余整秒（DeploymentController.unit_cooldown_changed，P2-D6）。
func update_unit_cooldown(unit_id: StringName, remaining_seconds: int) -> void:
	if unit_id == &"support_operator_ranged":
		_ranged_cooldown_second = maxi(remaining_seconds, 0)
	else:
		_deploy_cooldown_second = maxi(remaining_seconds, 0)
	_refresh_deployment_ui()


## 再部署冷却剩余整秒（DeploymentController.redeploy_cooldown_changed；
## P2-D4 兼容语义 = 前线冷却）。
func update_redeploy_cooldown(remaining_seconds: int) -> void:
	_deploy_cooldown_second = maxi(remaining_seconds, 0)
	_refresh_deployment_ui()


## 主动撤回提示（P2-D5；DeploymentController.unit_recalled）。
## unit_id 缺省 = 前线（单类型兼容）；记录撤离原因供冷却期间文案区分。
func show_unit_recalled(unit_id: StringName = &"") -> void:
	notify_unit_removed(unit_id, false)


## 单位被击败提示（P2-D5；DeploymentController.unit_defeated）。
## unit_id 缺省 = 前线（单类型兼容）。
func show_unit_defeated(unit_id: StringName = &"") -> void:
	notify_unit_removed(unit_id, true)


## 前线部署单位生命更新（P2-D5；SupportOperator.health_changed）。
## 血条上限随 max_hp 动态对齐；受伤即时刷新；仅在前线单位在场时可见
##（Row 可见性由 _refresh_deployment_ui 统一控制）。
func update_unit_health(current_hp: float, max_hp: float) -> void:
	_unit_hp_bar.max_value = maxf(max_hp, 1.0)
	_unit_hp_bar.value = clampf(current_hp, 0.0, maxf(max_hp, 1.0))
	_unit_hp_value.text = "%d/%d" % [ceili(current_hp), ceili(max_hp)]


## 远程部署单位生命更新（P2-D6；SupportOperator.health_changed）。
func update_ranged_health(current_hp: float, max_hp: float) -> void:
	_unit_hp_bar_ranged.max_value = maxf(max_hp, 1.0)
	_unit_hp_bar_ranged.value = clampf(current_hp, 0.0, maxf(max_hp, 1.0))
	_unit_hp_value_ranged.text = "%d/%d" % [ceili(current_hp), ceili(max_hp)]


## 部署请求失败原因（DeploymentController.deployment_failed）。
## 不改变状态，只把原因写入状态行（下一次状态变化时清除）。
func show_deployment_failed(reason: StringName) -> void:
	match reason:
		DeploymentController.REASON_DP_INSUFFICIENT:
			_deploy_fail_text = "DP 不足"
		DeploymentController.REASON_POSITION_INVALID:
			_deploy_fail_text = "位置无效"
		DeploymentController.REASON_UNIT_DEPLOYED:
			_deploy_fail_text = "单位已部署"
		DeploymentController.REASON_UNIT_COOLDOWN:
			_deploy_fail_text = "再部署冷却中"
		DeploymentController.REASON_GLOBAL_FULL:
			_deploy_fail_text = "部署位已满"
		DeploymentController.REASON_ACTION_INACTIVE:
			_deploy_fail_text = "行动已结束"
		_:
			_deploy_fail_text = "无法部署"
	_refresh_deployment_ui()


## 选位目标类型提示（P2-D7 任务 E）：进入/切换选位时更新提示文案，
## 标明当前正在放置哪种单位。unit_id 未登记时显示通用文案。
func update_placement_target(unit_id: StringName) -> void:
	match unit_id:
		&"support_operator_ranged":
			_placement_hint_label.text = "放置：远程支援干员　左键确认 / 右键或 Esc 取消"
		&"support_operator_prototype":
			_placement_hint_label.text = "放置：前线支援干员　左键确认 / 右键或 Esc 取消"
		_:
			_placement_hint_label.text = "选择部署位置　左键确认 / 右键或 Esc 取消"


## 选位提示文本（测试用，P2-D7）。
func get_placement_hint_text() -> String:
	return _placement_hint_label.text


## 单个部署按钮按 per-type 状态渲染（P2-D6 双按钮共用逻辑）。
## is_ranged 区分文案与冷却缓存；deployed/cooldown_second 由调用方传入。
func _render_deploy_button(button: Button, cost: int, deployed: bool,
		cooldown_second: int, is_ranged: bool) -> void:
	var role := "远程支援" if is_ranged else "前线支援"
	# 终止态：全部禁用（STOPPED 单向门，不接受任何部署操作）。
	if _deploy_state == DeploymentController.State.STOPPED or _deploy_state == -1:
		button.text = "部署终止" if _deploy_state == DeploymentController.State.STOPPED \
			else "%s %d DP" % [role, cost]
		button.disabled = true
		return
	# 选位模式：两个按钮都转为取消入口（点击任一都取消本次选位）。
	if _deploy_state == DeploymentController.State.PLACEMENT:
		button.text = "取消部署"
		button.disabled = false
		return
	# per-type：在场 → 撤回按钮。
	if deployed:
		button.text = "撤回%s" % ("远程" if is_ranged else "支援")
		button.disabled = false
		return
	# per-type：冷却中 → 倒计时禁用。
	if cooldown_second > 0:
		button.text = "再部署 %ds" % cooldown_second
		button.disabled = true
		return
	# per-type：全场上限（两名都在场时不可能到达这里——deployed 为
	# false 而总数 2 意味着另一类型占满且本类型冷却/未部署；防御式检查）。
	# DP 不足 vs 可部署。
	var affordable := _deploy_dp >= cost
	button.text = "%s %d DP" % [role, cost]
	button.disabled = not affordable


## 按缓存状态统一渲染部署状态行与两个按钮（任何相关变化都走这里）。
func _refresh_deployment_ui() -> void:
	var any_deployed := _front_deployed or _ranged_deployed
	var any_cooldown := _deploy_cooldown_second > 0 or _ranged_cooldown_second > 0
	# 状态行文案（聚合视图；冷却 reason 文案按最近撤离的类型显示）。
	match _deploy_state:
		-1:
			_deploy_status_label.text = "部署：—"
		DeploymentController.State.IDLE:
			if _deploy_fail_text.is_empty():
				_deploy_status_label.text = "部署：未部署"
			else:
				_deploy_status_label.text = "部署：%s" % _deploy_fail_text
		DeploymentController.State.PLACEMENT:
			_deploy_status_label.text = "部署：选择位置" if _deploy_fail_text.is_empty() \
				else "部署：选择位置（%s）" % _deploy_fail_text
		DeploymentController.State.DEPLOYED:
			_deploy_status_label.text = "部署：支援单位在场"
		DeploymentController.State.REDEPLOY_COOLDOWN:
			# 冷却文案：优先显示最近撤离单位的 reason（区分撤回/被击败）；
			# 两类型都在冷却时逐个列出倒计时。
			var segments: Array[String] = []
			if _deploy_cooldown_second > 0:
				segments.append("前线冷却 %ds" % _deploy_cooldown_second)
			if _ranged_cooldown_second > 0:
				segments.append("远程冷却 %ds" % _ranged_cooldown_second)
			match _deploy_end_reason:
				&"defeated":
					_deploy_status_label.text = "支援单位已撤离战场　%s" % "　".join(segments) \
						if not segments.is_empty() else "支援单位已撤离战场"
				&"recalled":
					_deploy_status_label.text = "部署：支援单位已撤回　%s" % "　".join(segments) \
						if not segments.is_empty() else "部署：支援单位已撤回"
				_:
					_deploy_status_label.text = "部署：再部署冷却　%s" % "　".join(segments) \
						if not segments.is_empty() else "部署：再部署冷却"
		DeploymentController.State.STOPPED:
			_deploy_status_label.text = "部署：已终止"
		_:
			_deploy_status_label.text = "部署：—"
	# 失败原因附加（非选位态时显示在状态行尾）。
	if not _deploy_fail_text.is_empty() \
			and _deploy_state != DeploymentController.State.PLACEMENT \
			and _deploy_state != DeploymentController.State.IDLE:
		_deploy_status_label.text += "（%s）" % _deploy_fail_text
	# 双按钮 per-type 渲染。
	_render_deploy_button(_deploy_button, _deploy_cost,
		_front_deployed, _deploy_cooldown_second, false)
	_render_deploy_button(_ranged_button, _ranged_cost,
		_ranged_deployed, _ranged_cooldown_second, true)
	# 选位提示行。
	_placement_hint_label.visible = _deploy_state == DeploymentController.State.PLACEMENT
	# 单位 HP 行：各自独立显示（在场才显示；互不合并）。
	_unit_hp_row.visible = _front_deployed
	_unit_hp_row_ranged.visible = _ranged_deployed


## 部署状态行文本（测试用）。
func get_deploy_status_text() -> String:
	return _deploy_status_label.text


## 部署单位 HP 行文本（测试用，P2-D5；格式 "80/80"）。
func get_unit_hp_value_text() -> String:
	return _unit_hp_value.text


## 部署单位 HP 行可见性（测试用，P2-D5；仅 DEPLOYED 状态可见）。
func is_unit_hp_row_visible() -> bool:
	return _unit_hp_row.visible


## 部署单位血条当前值（测试用，P2-D5）。
func get_unit_hp_bar_value() -> float:
	return _unit_hp_bar.value


## 部署按钮文本（测试用）。
func get_deploy_button_text() -> String:
	return _deploy_button.text


## 部署按钮是否禁用（测试用）。
func is_deploy_button_disabled() -> bool:
	return _deploy_button.disabled


## 远程部署按钮文本（测试用，P2-D6）。
func get_ranged_button_text() -> String:
	return _ranged_button.text


## 远程部署按钮是否禁用（测试用，P2-D6）。
func is_ranged_button_disabled() -> bool:
	return _ranged_button.disabled


## 选位提示是否可见（测试用）。
func is_placement_hint_visible() -> bool:
	return _placement_hint_label.visible


## 远程单位 HP 行文本（测试用，P2-D6；格式 "55/55"）。
func get_ranged_hp_value_text() -> String:
	return _unit_hp_value_ranged.text


## 远程单位 HP 行可见性（测试用，P2-D6）。
func is_ranged_hp_row_visible() -> bool:
	return _unit_hp_row_ranged.visible


## 远程单位血条当前值（测试用，P2-D6）。
func get_ranged_hp_bar_value() -> float:
	return _unit_hp_bar_ranged.value


## 模拟按下部署按钮（测试辅助：headless 无真实点击）。
func press_deploy_button() -> void:
	_deploy_button.pressed.emit()


## 模拟按下远程部署按钮（测试辅助，P2-D6）。
func press_ranged_button() -> void:
	_ranged_button.pressed.emit()


## 显示技能发动提示（FangSkillController.skill_activated）。
## 同帧重复触发时重置计时（合并为一次持续提示）。
func show_skill_activated(_skill: SkillData = null) -> void:
	_skill_alert_time_left = SKILL_ALERT_DURATION
	_skill_alert_label.modulate.a = 1.0
	_skill_alert_label.visible = true


## 行动状态同步（GameWorld.action_active_changed）：false 时提示计时冻结。
func set_action_active(active: bool) -> void:
	_hud_action_active = active


## 提示计时推进：行动激活且提示显示中才倒数；末段线性淡出，归零后
## 隐藏。两个提示都不显示时本函数直接返回（零开销路径）。
func _process(delta: float) -> void:
	if not _hud_action_active:
		return
	if _elite_alert_time_left > 0.0:
		_elite_alert_time_left -= delta
		if _elite_alert_time_left <= 0.0:
			_hide_elite_alert()
		elif _elite_alert_time_left < ELITE_ALERT_FADE:
			_elite_alert_label.modulate.a = _elite_alert_time_left / ELITE_ALERT_FADE
	if _skill_alert_time_left > 0.0:
		_skill_alert_time_left -= delta
		if _skill_alert_time_left <= 0.0:
			_hide_skill_alert()
		elif _skill_alert_time_left < SKILL_ALERT_FADE:
			_skill_alert_label.modulate.a = _skill_alert_time_left / SKILL_ALERT_FADE


## 隐藏精英提示并复位透明度（计时归零 / 失败 / 完成共用）。
func _hide_elite_alert() -> void:
	_elite_alert_time_left = 0.0
	_elite_alert_label.modulate.a = 1.0
	_elite_alert_label.visible = false


## 隐藏技能发动提示并复位透明度（计时归零 / 失败 / 完成共用）。
func _hide_skill_alert() -> void:
	_skill_alert_time_left = 0.0
	_skill_alert_label.modulate.a = 1.0
	_skill_alert_label.visible = false


## ---------- 测试与调试访问器 ----------


## ---------- 暂停面板（P2-F2） ----------
## 显示/隐藏由装配层（main.gd 的 ESC 路由）驱动；HUD 不自判暂停资格。


## 显示暂停面板并把焦点交给「继续行动」（Enter/Space 可直接恢复）。
func show_pause_panel() -> void:
	_pause_panel.visible = true
	_pause_resume_button.grab_focus()


## 隐藏暂停面板。
func hide_pause_panel() -> void:
	_pause_panel.visible = false


## 暂停面板是否可见（测试与 ESC 路由用）。
func is_pause_panel_visible() -> bool:
	return _pause_panel.visible


## 模拟按下暂停面板「继续行动」（测试辅助：headless 无真实点击）。
func press_pause_resume() -> void:
	_pause_resume_button.pressed.emit()


## 模拟按下暂停面板「重新行动」（测试辅助）。
func press_pause_restart() -> void:
	_pause_restart_button.pressed.emit()


## 模拟按下暂停面板「返回主菜单」（测试辅助）。
func press_pause_menu() -> void:
	_pause_menu_button.pressed.emit()


## 完成面板是否可见。
func get_complete_panel_visible() -> bool:
	return _complete_panel.visible


## 失败面板是否可见。
func is_failed_panel_visible() -> bool:
	return _failed_panel.visible


## 等级文本（测试用）。
func get_level_text() -> String:
	return _level_label.text


## 经验文本（测试用）。
func get_experience_text() -> String:
	return _experience_label.text


## 波次文本（测试用）。
func get_wave_text() -> String:
	return _wave_label.text


## 精英出场提示是否可见（测试用）。
func is_elite_alert_visible() -> bool:
	return _elite_alert_label.visible


## 精英出场提示剩余时间（测试用；<= 0 表示未显示）。
func get_elite_alert_time_left() -> float:
	return _elite_alert_time_left


## 技能技力文本（测试用）。
func get_skill_text() -> String:
	return _skill_label.text


## DP 文本（测试用）。
func get_dp_text() -> String:
	return _dp_label.text


## 技能进度条填充比值 0～1（测试用）。
func get_skill_bar_ratio() -> float:
	if _skill_bar.max_value <= 0.0:
		return 0.0
	return _skill_bar.value / _skill_bar.max_value


## 技能发动提示是否可见（测试用）。
func is_skill_alert_visible() -> bool:
	return _skill_alert_label.visible


## 技能发动提示剩余时间（测试用；<= 0 表示未显示）。
func get_skill_alert_time_left() -> float:
	return _skill_alert_time_left


## 刷新生命条与生命数值（文本格式为既有逐字断言，禁改）。
## P2-E7-B：比例 ≤ LOW_HEALTH_RATIO 进入低血警告态——fill 切换
## 琥珀警告样式并透明度脉动；恢复（治疗/波间回复）自动还原。
func update_health(current_hp: float, max_hp: float) -> void:
	_health_bar.max_value = max_hp
	_health_bar.value = current_hp
	_health_label.text = "生命：%d/%d" % [ceili(current_hp), ceili(max_hp)]
	_update_low_health_state(current_hp, max_hp)


## 低血警告状态机（P2-E7-B）：状态翻转时才动作。死亡（0 血）与
## 0 上限不进入警告态——失败结算面板将接管视觉。
func _update_low_health_state(current_hp: float, max_hp: float) -> void:
	var is_low := max_hp > 0.0 and current_hp > 0.0 \
			and current_hp / max_hp <= LOW_HEALTH_RATIO
	if is_low == _low_hp_active:
		return
	_low_hp_active = is_low
	if is_low:
		_health_bar.add_theme_stylebox_override("fill", LOW_HP_FILL)
		_start_low_hp_pulse()
	else:
		_health_bar.add_theme_stylebox_override("fill", _normal_hp_fill)
		_stop_low_hp_pulse()


## 低血脉动：整条进度条（背景+填充）透明度呼吸循环。
func _start_low_hp_pulse() -> void:
	_stop_low_hp_pulse()
	_low_hp_tween = create_tween().set_loops()
	_low_hp_tween.tween_property(_health_bar, "modulate:a", 0.55, LOW_HP_PULSE_HALF)
	_low_hp_tween.tween_property(_health_bar, "modulate:a", 1.0, LOW_HP_PULSE_HALF)


## 停止脉动并还原外观（kill 循环 Tween + modulate 复位）。
func _stop_low_hp_pulse() -> void:
	if _low_hp_tween != null and _low_hp_tween.is_valid():
		_low_hp_tween.kill()
	_low_hp_tween = null
	_health_bar.modulate = Color.WHITE


## 刷新战斗属性行（攻击/范围/速度）。仅在属性变化时由信号驱动调用。
func update_combat_stats(attack_damage: float, attack_range: float, move_speed: float) -> void:
	_stats_label.text = "攻击：%d　范围：%d　速度：%d" % [
		ceili(attack_damage), ceili(attack_range), ceili(move_speed),
	]


## 升级面板访问器（装配层把它交给 UpgradeController）。
func get_upgrade_panel() -> UpgradePanel:
	return _upgrade_panel


## 刷新等级显示。仅在等级变化时由信号驱动调用。
func update_level(new_level: int) -> void:
	_level_label.text = "等级：%d" % new_level


## 刷新经验数值与经验进度条。仅在经验变化时由信号驱动调用。
func update_experience(current: int, required: int) -> void:
	_experience_label.text = "经验：%d/%d" % [current, required]
	_experience_bar.max_value = required
	_experience_bar.value = current


## ---------- 结算统计展示（P2-F3） ----------
## 失败/通关面板共用同一统计布局；数据由装配层在结算时从
## RunSummaryTracker 冻结快照注入（HUD 不采集、不持有统计逻辑）。
## 展示在冻结之后进行，面板上的数字即本局最终战绩。


## 用冻结后的本局统计刷新失败与完成面板的统计区（五个标签 × 2 面板）。
## 由装配层在 show_action_failed / show_action_complete 之前调用。
func set_run_summary(stats: RunSummaryStats) -> void:
	var lines := _format_summary_lines(stats)
	for i: int in _failed_stat_labels.size():
		_failed_stat_labels[i].text = lines[i]
	for i: int in _complete_stat_labels.size():
		_complete_stat_labels[i].text = lines[i]


## 五项统计的统一文案格式（失败/完成面板一致布局）。
func _format_summary_lines(stats: RunSummaryStats) -> Array[String]:
	return [
		"到达波次：第 %d 波" % stats.wave_reached,
		"击败敌人：%d" % stats.kills,
		"最终等级：%d" % stats.final_level,
		"升级次数：%d" % stats.upgrades_applied,
		"部署次数：%d" % stats.deployments,
	]


## 失败面板统计文案（测试用，五项顺序同上）。
func get_failed_summary_lines() -> Array[String]:
	var lines: Array[String] = []
	for label: Label in _failed_stat_labels:
		lines.append(label.text)
	return lines


## 完成面板统计文案（测试用，五项顺序同上）。
func get_complete_summary_lines() -> Array[String]:
	var lines: Array[String] = []
	for label: Label in _complete_stat_labels:
		lines.append(label.text)
	return lines


## 显示行动失败界面（与完成界面互斥：隐藏完成面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
## 暂停面板同步隐藏（P2-F2 防御：暂停期间玩家不会死亡，此路径
## 理论不可达；不设互斥会在异常链下出现双面板叠显）。
func show_action_failed() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_pause_panel.visible = false
	_complete_panel.visible = false
	_failed_panel.visible = true


## 显示行动完成界面（与失败界面互斥：隐藏失败面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
## 独立于失败语义：标题/文案为完成内容，按钮同为重新开始（重载主场景）。
## 暂停面板同步隐藏（P2-F2，同失败侧防御语义）。
func show_action_complete() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_pause_panel.visible = false
	_failed_panel.visible = false
	_complete_panel.visible = true


## 重新开始（重新行动/再次行动）：重载主场景，全部静态装配与波次进度
## 随之重置（从第 1 波开始）。防重复：同帧多次点击只切换一次（P2-F1）。
func _on_restart_pressed() -> void:
	if _switching_scene:
		return
	_switching_scene = true
	get_tree().reload_current_scene()

## 返回主菜单（P2-F1）：切换到主菜单场景。引擎帧末延迟执行切换——
## 旧局整棵子树（GameWorld/WaveManager/计时器）随 current_scene 一并
## 释放，战斗与计时不会在菜单中继续。防重复同上。
func _on_menu_pressed() -> void:
	if _switching_scene:
		return
	_switching_scene = true
	get_tree().change_scene_to_file(MAIN_MENU_SCENE_PATH)
