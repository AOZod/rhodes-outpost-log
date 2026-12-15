class_name GameWorld
extends Node2D
## 测试地图：程序绘制的暗色工业风荒野哨站 + 行动状态管理。
##
## 背景为代码生成的可平铺地砖（见 PixelArtGenerator）；
## 边界墙体由 4 个 StaticBody2D 提供 2D 物理阻挡，视觉由 _draw 绘制。
## 职责：
## - 装配敌人生成器（注入玩家、EnemyContainer、有效边界）。
## - 敌人死亡结算（P2-C1）：监听 Spawner 转发的死亡事件，
##   在 ExperienceContainer 生成经验物品（存活计数注销由 Enemy.die() 内部完成）。
## - 行动状态统一管理：set_action_active 控制生成、敌人 AI 与玩家操控
##   （移动/自动攻击）的启停，避免暂停逻辑散落在多个脚本中。
## - 技能系统装配（P2-D3）：DPManager 挂本节点、技能控制器挂玩家
##   （干员子组件），行动激活状态统一下发给技能控制器。
## - 向外转发敌人数量变化信号（权威计数在 EnemyContainer）。

## 存活敌人数量变化时发出（由 EnemyContainer 转发）。
signal enemy_count_changed(count: int)

## 全部波次完成时发出（转发 WaveManager.run_completed，
## 供装配层显示行动完成界面；失败优先，玩家已死亡时不发出）。
signal run_finished()

## 行动状态变化时发出（P2-D2：true=行动进行 / false=行动冻结）。
## 升级暂停、失败终止、波次完成统一经 set_action_active——
## 装配层据此同步 HUD（如精英出场提示的计时冻结）。
signal action_active_changed(active: bool)

const WORLD_SIZE: Vector2i = Vector2i(1280, 720)
const WALL_THICKNESS: float = 16.0

## 波间休整固定回复量（P2-E6C 首版）。可调参数：本值为未经实机验证的
## 起始设定，未来根据关闭诊断探针保活后的实战数据调整。
const HEAL_PER_INTERMISSION: float = 20.0

const WALL_COLOR: Color = Color("3a4150")
const WALL_EDGE_COLOR: Color = Color("59627a")

## 敌人死亡时掉落的经验物品场景。
@export var experience_orb_scene: PackedScene

## 技能静态配置回退源（P2-D3 关卡层配置；P3-A 起技能数据归属干员——
## 玩家 OperatorData.skill_data 优先，本字段仅在干员未配置技能时回退使用，
## 用于单独运行调试地图等场景）。
@export var skill_data: SkillData

## 部署单位场景与静态数据（P2-D4）：注入 DeploymentController。
## P2-D6 起场景供两种类型共用，数据按类型注入（deployable_unit_data =
## 前线支援干员；deployable_unit_data_ranged = 远程支援干员，可空）。
@export var deployable_unit_scene: PackedScene
@export var deployable_unit_data: DeployableOperatorData
@export var deployable_unit_data_ranged: DeployableOperatorData

@onready var _background: Sprite2D = $Background
@onready var _enemy_container: EnemyContainer = $EnemyContainer
@onready var _experience_container: Node2D = $ExperienceContainer
@onready var _spawner: EnemySpawner = $EnemySpawner
@onready var _wave_manager: WaveManager = $WaveManager
@onready var _deploy_container: Node2D = $DeployedUnitContainer
@onready var _deployment_controller: DeploymentController = $DeploymentController
# P2-E7-A：伤害数字显示层（tscn 静态节点；手动构造本节点的夹具无此
# 子节点，get_node_or_null 保证 @onready 不报错，装配处另有空值防御）。
@onready var _damage_number_display: DamageNumberDisplay = get_node_or_null(
	"DamageNumberDisplay") as DamageNumberDisplay

var _action_active: bool = false
## 暂停面板持有标志（P2-F2）：true = 玩家通过暂停面板冻结行动。
## 所有权语义：升级会话结束时（UpgradeController._end_session）会调用
## set_action_active(true) 恢复行动——若暂停面板恰好打开（升级面板在
## 暂停期间因拾取弹出又被完成），该恢复调用必须被忽略，否则暂停中的
## 对局会被升级链静默唤醒。恢复只能经 set_menu_paused(false) 显式进行。
var _menu_paused: bool = false

## 部署费用管理器（P2-D3，本节点子节点）与技能控制器（玩家子组件）。
var _dp_manager: DPManager
var _skill_controller: FangSkillController


func _ready() -> void:
	_background.texture = PixelArtGenerator.make_ground_texture()
	_setup_skill_system()
	_setup_deployment_system()
	_setup_spawner()
	_setup_damage_display()


## 装配部署系统（P2-D4 / P2-D6 多实例）：DeploymentController 是本节点
## 的场景子节点，此处只注入引用——玩家、DP 管理器（_setup_skill_system
## 已创建）、共用支援单位场景、两种类型数据、部署单位容器与有效部署区域。
## 远程数据缺失时只部署前线单位（向后兼容单类型配置）。
## 玩家或部署数据缺失（如单独运行本场景调试地图）时跳过。
func _setup_deployment_system() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，部署系统不启动。")
		return
	if deployable_unit_scene == null or deployable_unit_data == null \
			or not deployable_unit_data.is_valid():
		push_warning("GameWorld: deployable_unit_scene/data 未配置或非法，部署系统不启动。")
		return
	_deployment_controller.setup(
		player, _dp_manager, deployable_unit_scene, deployable_unit_data,
		_deploy_container, get_play_area(),
		deployable_unit_data_ranged,
	)


## 装配技能系统（P2-D3）：DPManager 挂本节点，技能控制器挂玩家
## （干员子组件范式）。行动状态经 set_action_active 统一下发——
## 控制器不自判暂停。先于 _setup_spawner 装配，使行动激活
## （set_action_active(true)）能同步到达控制器。
## 技能数据来源（P3-A）：干员数据 OperatorData.skill_data 优先；
## 干员未配置时回退关卡配置 skill_data。两处均无或非法时跳过技能系统
## （此时不创建 DP 管理器——部署系统随之不启动）。
func _setup_skill_system() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，技能系统不启动。")
		return
	var source: SkillData = null
	if player.operator_data != null:
		source = player.operator_data.skill_data
	if source == null:
		source = skill_data
	if source == null or not source.is_valid():
		push_warning("GameWorld: 干员与关卡均未配置合法技能数据，技能系统不启动。")
		return
	_dp_manager = DPManager.new()
	_dp_manager.name = "DPManager"
	add_child(_dp_manager)
	_skill_controller = FangSkillController.new()
	_skill_controller.name = "FangSkillController"
	player.add_child(_skill_controller)
	_skill_controller.setup(source, _dp_manager)


## 装配敌人生成器与波次系统：注入玩家引用、敌人容器与有效边界，
## 波次管理器持有生成器的唯一控制权并立即启动第 1 波。
## 玩家节点缺失（如单独运行本场景调试地图）时不启动生成器与波次。
func _setup_spawner() -> void:
	var player := get_node_or_null("Operators/OperatorPlayer")
	if player == null:
		push_warning("GameWorld: 未找到 OperatorPlayer，敌人生成器不启动。")
		return
	_spawner.initialize(player, _enemy_container, get_play_area())
	_spawner.enemy_died.connect(_on_enemy_died)
	_enemy_container.enemy_count_changed.connect(
		func(count: int) -> void: enemy_count_changed.emit(count)
	)
	# 波次系统装配：注入生成器引用 → 完成转发 → 启动第 1 波 → 激活行动。
	# 启动顺序保证生成器不会在波次管理器就绪前自行刷怪
	# （EnemySpawner._ready 只建计时器，start 由 WaveManager 驱动）。
	_wave_manager.setup(_spawner)
	_wave_manager.run_completed.connect(_on_run_completed)
	# 波间休整回复（P2-E6C）：intermission_started 只在 _begin_intermission
	# （ACTIVE 归零且存在下一波）发射一次——开局、COMPLETED、STOPPED、
	# 升级暂停/恢复均不发射。_ready 只装配一次，无重复连接。
	_wave_manager.intermission_started.connect(_on_intermission_started)
	_wave_manager.start_run()
	set_action_active(true)


## 装配伤害数字显示层（P2-E7-A）：绑定敌人容器，敌人受伤时在头顶
## 生成浮动数字。节点缺失（手动构造本节点）时静默跳过。
func _setup_damage_display() -> void:
	if _damage_number_display != null:
		_damage_number_display.setup(_enemy_container)


## 波间休整回复：每次正常进入 INTERMISSION 恰好触发一次。
## 玩家缺失（单独运行调试地图）时跳过；同帧死亡边缘情况由玩家层
## heal 的 is_dead 拒收兜底（死亡链 stop_run 后波次进入 STOPPED，
## 不再进入波间，本回调天然不再被触发）。
func _on_intermission_started(_next_wave_number: int, _duration_seconds: float) -> void:
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player == null:
		return
	player.heal(HEAL_PER_INTERMISSION)


## 敌人死亡结算：在死亡位置生成经验物品。
## 经验物品加入独立的 ExperienceContainer（不作为敌人子节点，
## 避免敌人死亡动画结束 queue_free 时把物品一起带走）。
## 存活计数注销已在 Enemy.die() 内部完成，本回调不重复处理。
func _on_enemy_died(enemy: Enemy) -> void:
	_spawn_experience_orb(enemy)


## 生成一个经验物品：数量来自 EnemyData.experience_value，位置为死亡位置。
## 场景未配置或经验值非正时跳过（不报错中断）。
func _spawn_experience_orb(enemy: Enemy) -> void:
	if experience_orb_scene == null:
		push_warning("GameWorld: experience_orb_scene 未配置，跳过经验物品生成。")
		return
	var amount := enemy.get_experience_value()
	if amount <= 0:
		return
	var orb: ExperienceOrb = experience_orb_scene.instantiate()
	orb.setup(amount)
	orb.position = enemy.global_position
	_experience_container.add_child(orb)


## 行动状态统一开关：
## true = 正常行动（波次运行、敌人 AI 启用、玩家可移动与自动攻击）；
## false = 行动冻结（波次计时与刷怪冻结、敌人停止追逐与接触伤害、
## 玩家移动输入与自动攻击冻结——升级界面期间与行动失败时使用）。
## 注意：不暂停 SceneTree，HUD/升级界面保持可操作；
## 经验拾取不冻结（物品一次性幂等拾取，多拾不重复入账）。
## 生成器启停的唯一控制者是 WaveManager（波次 ACTIVE 才允许刷怪），
## 本方法只把行动状态转发给它；无波次管理器的最小测试环境回退为
## 直接控制生成器——暂停保存剩余冷却、恢复时优先从剩余冷却继续
## （与 WaveManager 语义一致，P2-D1.1）。
func set_action_active(active: bool) -> void:
	# 菜单暂停守卫（P2-F2）：暂停面板持有行动状态期间，任何来自其它
	# 系统（升级会话结束等）的恢复调用都被忽略——恢复只能由暂停面板
	# 的「继续行动」/ESC 经 set_menu_paused(false) 发起。
	# 冻结方向（false）不受拦截：防御性允许（暂停中玩家不会死亡，
	# 此路径理论不可达，但不设禁区以免遮蔽真实问题）。
	if active and _menu_paused:
		return
	_action_active = active
	action_active_changed.emit(active)
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player != null:
		player.set_actions_enabled(active)
	if active:
		get_tree().call_group("enemies", "set_ai_enabled", true)
		get_tree().call_group("enemy_projectiles", "set_projectile_active", true)
	else:
		get_tree().call_group("enemies", "set_ai_enabled", false)
		get_tree().call_group("enemy_projectiles", "set_projectile_active", false)
	if _wave_manager != null:
		_wave_manager.set_action_active(active)
	elif active:
		if not _spawner.is_spawning():
			if _spawner.has_saved_cooldown():
				_spawner.resume_spawning()
			else:
				_spawner.start_spawning()
	else:
		_spawner.pause_spawning()
	# 技能充能随行动状态启停（P2-D3 任务 E）：升级暂停冻结技力，
	# 波间 INTERMISSION 行动保持激活、技力照常回复；
	# 终止态（死亡/完成）的永久停止由 stop_run / _on_run_completed 处理。
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.set_action_active(active)
	# 部署系统随行动状态启停（P2-D4）：升级暂停冻结再部署冷却
	# 与部署请求处理；波间行动保持激活，部署单位照常攻击、冷却照常
	# 推进；终止态的永久停止由 stop_run / _on_run_completed 处理。
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.set_action_active(active)


## 当前行动是否进行中。
func is_action_active() -> bool:
	return _action_active


## 暂停面板开关（P2-F2）：true = 冻结行动并进入菜单暂停持有态；
## false = 释放持有并恢复行动。这是暂停面板专属的恢复通道——
## 升级会话等系统的 set_action_active(true) 在持有期间被忽略。
## 场景重载（重新行动）时本标志随 GameWorld 实例一并释放，无残留。
func set_menu_paused(paused: bool) -> void:
	_menu_paused = paused
	set_action_active(not paused)


## 当前是否处于暂停面板持有态（测试与输入路由用）。
func is_menu_paused() -> bool:
	return _menu_paused


## 波次管理器访问器（装配层用它把波次信号接到 HUD）。
func get_wave_manager() -> WaveManager:
	return _wave_manager


## 敌人生成器访问器（装配层用它把真死亡信号接到本局统计，P2-F3）。
func get_spawner() -> EnemySpawner:
	return _spawner


## 部署费用管理器访问器（装配层把 dp_changed 接到 HUD）。
func get_dp_manager() -> DPManager:
	return _dp_manager


## 技能控制器访问器（装配层把 sp_changed / skill_activated 接到 HUD）。
func get_skill_controller() -> FangSkillController:
	return _skill_controller


## 部署控制器访问器（装配层把部署状态 / 冷却信号接到 HUD、
## 部署按钮点击转发到控制器）。
func get_deployment_controller() -> DeploymentController:
	return _deployment_controller


## 终止本次行动（玩家死亡/失败链路调用）：
## 波次管理器进入 STOPPED——计时与刷怪全部停止并丢弃暂停快照
## （P2-D2 快照生命周期加固），此后恢复行动（set_action_active(true)）
## 不能重新开始波次或重启生成器。技能充能同步永久终止（P2-D3）：
## 最终 SP 冻结、DP 保持最终数值，失败界面期间不再积累。
func stop_run() -> void:
	if _wave_manager != null:
		_wave_manager.stop_run()
	else:
		_spawner.stop_spawning()
		_spawner.discard_paused_spawn_snapshot()
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.stop_charging()
	# 部署系统永久终止（P2-D4）：退出部署模式、停止在场单位攻击、
	# 冷却停止；最终 DP 与在场单位视觉保留，部署行为不再恢复。
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.stop_deployment()


## 全部波次完成（第五波计时归零）：终止技能充能与部署系统（P2-D4：
## DP 保持最终数值不自动重置，在场单位停止攻击）、停止战斗行动并
## 向上转发完成事件。失败优先：同一物理帧玩家已死亡时不进入完成
## 流程——失败界面由死亡链路显示，完成与失败界面不得同时出现。
func _on_run_completed() -> void:
	# 技能充能与部署终止（完成与同帧死亡两条路径都终止；幂等）。
	if _skill_controller != null and is_instance_valid(_skill_controller):
		_skill_controller.stop_charging()
	if _deployment_controller != null and is_instance_valid(_deployment_controller):
		_deployment_controller.stop_deployment()
	var player := get_node_or_null("Operators/OperatorPlayer") as OperatorPlayer
	if player != null and player.is_dead():
		return
	set_action_active(false)
	run_finished.emit()


## 墙体以内的有效活动范围。
func get_play_area() -> Rect2:
	var t := Vector2(WALL_THICKNESS, WALL_THICKNESS)
	return Rect2(t, Vector2(WORLD_SIZE) - t * 2.0)


## 绘制四面墙体色块与场区内沿描边。
func _draw() -> void:
	var world := Vector2(WORLD_SIZE)
	var t := WALL_THICKNESS
	draw_rect(Rect2(Vector2.ZERO, Vector2(world.x, t)), WALL_COLOR)
	draw_rect(Rect2(Vector2(0.0, world.y - t), Vector2(world.x, t)), WALL_COLOR)
	draw_rect(Rect2(Vector2.ZERO, Vector2(t, world.y)), WALL_COLOR)
	draw_rect(Rect2(Vector2(world.x - t, 0.0), Vector2(t, world.y)), WALL_COLOR)
	draw_rect(Rect2(Vector2(t, t), world - Vector2(t, t) * 2.0), WALL_EDGE_COLOR, false, 1.0)
