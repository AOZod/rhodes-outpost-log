class_name DeploymentController
extends Node2D
## 部署控制器（P2-D4 单单位 → P2-D6 多实例）：DP 消费、多种支援单位的
## 部署、撤回与再部署的统一管理。
##
## 挂载在 GameWorld 下的普通 Node2D 节点（非 Autoload），负责：
## - 部署模式状态机（见 State——不用互相矛盾的 bool 组合管理状态）；
## - 部署位置合法性校验（物理空间查询 + 玩家距离 + 区域边界 + 在场单位重叠）；
## - 调用 DPManager.try_spend_dp 扣费（唯一的扣费通道，全部校验通过后才扣）；
## - 管理多种在场部署单位（加入注入的 DeployedUnitContainer）；
## - 撤回（不返还 DP）与按 unit_id 独立的再部署冷却（冻结语义与技能充能一致）；
## - 接收行动状态（set_action_active）与终止（stop_deployment）。
## 多实例架构（P2-D6）：
## - 每种单位一个 UnitRuntime（静态 data + 在场实例引用 + 独立冷却），
##   以 unit_id 为键登记在 _units 字典；注入顺序记录在 _unit_order
##   （无参接口默认作用于第一个类型，保持 P2-D4/P2-D5 单类型语义兼容）；
## - 全局在场上限 MAX_TOTAL_DEPLOYED=2，每种类型各自 max_deployed_count=1：
##   两种单位可同时在场，同种单位不可重复部署；
## - 冷却按 unit_id 独立推进与整秒节流（一个单位冷却不影响另一单位
##   的部署资格；同一单位撤回与死亡路径只启动一次冷却）；
## - 部署单位实例由同一场景实例化（Setup 按数据设置碰撞层与视觉），
##   敌人索敌 / 接触伤害 / 攻击结算全部数据驱动，无按类型的专用分支。
## 状态机（全局聚合视图，资格判断一律按 per-type）：
## - IDLE：可发起部署；
## - PLACEMENT：等待玩家选取位置（左键确认 / 右键或 Esc 取消），
##   取消与无效位置都不扣 DP；选位目标类型由 enter_placement_mode(unit_id)
##   指定（_placement_data）；
## - DEPLOYED：存在在场单位且无冷却（聚合视图）；
## - REDEPLOY_COOLDOWN：存在冷却中的单位（聚合视图；混合状态时
##   冷却优先显示——在场单位仍可撤回，冷却单位仍不可部署）；
## - STOPPED：行动失败 / 完成——部署与撤回永久终止（单向门，
##   set_action_active(true) 不能恢复）。
## 扣费时机（最重要的规则）：位置有效、场景实例化成功、部署条件再次
## 确认后，才调用 try_spend_dp——任何失败路径都不扣 DP、不残留
## 半初始化节点（失败时 free 已实例化的单位）。
## 物理查询时机：DirectSpaceState2D 查询只在物理帧上下文执行——
## 输入与测试统一经 request_place_at 记录请求，由 _physics_process
## 开头统一处理（hover 反馈同样在物理帧计算）。
## 坐标转换：screen_to_world 经 viewport canvas transform 逆变换，
## 正确处理 640x360 逻辑视口 + keep + integer 黑边与玩家 Camera2D
## 位移（canvas transform 已含相机跟随偏移）；绝不把窗口像素
## 当世界坐标。输入世界点取自事件自带坐标（引擎已逆变换为逻辑
## 视口坐标），测试路径取 request_place_at 世界坐标直传。
## DP 不写入静态 Resource；部署状态属于本次远征运行时状态，
## 重新开始（reload_current_scene）天然归零。

## 部署状态变化时发出（变化后的聚合状态）。
signal deployment_state_changed(new_state: State)

## PLACEMENT 模式下悬停位置有效性变化时发出（世界层据此换指示环颜色）。
signal placement_validity_changed(valid: bool)

## 再部署冷却剩余整秒变化时发出（整秒节流，进入冷却与归零各发一次）。
## P2-D6 兼容语义：只代表第一个注入类型（前线单位）的冷却；
## 全部类型的冷却请监听 unit_cooldown_changed。
signal redeploy_cooldown_changed(remaining_seconds: int)

## 某类型再部署冷却剩余整秒变化时发出（P2-D6，per-type 整秒节流）。
signal unit_cooldown_changed(unit_id: StringName, remaining_seconds: int)

## 部署成功时发出（新单位实例；类型经 unit.get_unit_data().unit_id 区分）。
signal unit_deployed(unit: SupportOperator)

## 撤回完成时发出（撤回的单位）。
signal unit_recalled(unit: SupportOperator)

## 部署单位被击败时发出（P2-D5；与撤回区分供 HUD 显示不同文案）。
signal unit_defeated(unit: SupportOperator)

## 部署请求失败时发出（原因；不扣 DP 的失败路径）。
signal deployment_failed(reason: StringName)

## PLACEMENT 模式中切换选位目标类型成功时发出（P2-D7 任务 E；
## 首次进入选位不发——deployment_state_changed(PLACEMENT) 已覆盖）。
signal placement_target_changed(unit_id: StringName)

## 部署状态。
enum State {
	IDLE, ## 普通状态：可发起部署。
	PLACEMENT, ## 等待玩家选取部署位置。
	DEPLOYED, ## 存在在场单位且无冷却（聚合视图）。
	REDEPLOY_COOLDOWN, ## 存在冷却中的单位（聚合视图）。
	STOPPED, ## 行动失败 / 完成，部署系统终止（单向门）。
}

## 部署失败原因。
const REASON_DP_INSUFFICIENT: StringName = &"dp_insufficient"
const REASON_INVALID_STATE: StringName = &"invalid_state"
const REASON_POSITION_INVALID: StringName = &"position_invalid"
## P2-D7 任务 E：精确失败原因（HUD 简短反馈逐类显示；invalid_state
## 保留为兜底语义，可精确区分的路径一律发精确原因）。
const REASON_UNIT_DEPLOYED: StringName = &"unit_deployed"
const REASON_UNIT_COOLDOWN: StringName = &"unit_cooldown"
const REASON_GLOBAL_FULL: StringName = &"global_full"
const REASON_ACTION_INACTIVE: StringName = &"action_inactive"

## 全场同时在场部署单位上限（P2-D6：两种单位可同时存在）。
const MAX_TOTAL_DEPLOYED: int = 2
## 部署位置距玩家的最大距离（px，任务书 E）。
const PLACEMENT_MAX_PLAYER_DISTANCE: float = 160.0
## 支援单位占位检查半径（px）：视觉 12x16 双倍缩放的外接近似。
const PLACEMENT_CHECK_RADIUS: float = 10.0
## 部署位置距墙体/边界的最小余量（px）。
const PLACEMENT_AREA_MARGIN: float = 12.0
## 冷却判定浮点余量（秒）：消除 1/60 帧累计的双精度残差。
const COOLDOWN_EPSILON: float = 0.0001


## 单类型部署单位的运行时登记（P2-D6）：静态数据 + 在场实例 + 独立冷却。
## 冷却倒计时与单位 HP / 单位攻击冷却完全分离（各自的变量各自推进）。
class UnitRuntime extends RefCounted:
	## 该类型静态配置（只读使用；运行时状态不写回）。
	var data: DeployableOperatorData
	## 当前在场实例（null = 未部署 / 已撤回 / 已被击败）。
	var deployed_unit: SupportOperator = null
	## 再部署冷却剩余（秒）；> 0 表示该类型处于冷却。
	var cooldown_left: float = 0.0
	## 本轮冷却总时长（秒）。
	var cooldown_total: float = 0.0
	## 上一次发出的冷却整秒（-1 保证进入冷却时立即发一次）。
	var last_sent_second: int = -1


## 玩家引用（距离检查目标）。
var _player: OperatorPlayer
## DP 扣费唯一通道。
var _dp_manager: DPManager
## 支援单位场景（两种类型共用同一场景，差异由数据驱动）。
var _unit_scene: PackedScene
## 部署单位容器（GameWorld 子节点，部署单位加入此处）。
var _deploy_container: Node2D
## 有效部署区域（GameWorld.get_play_area()，墙体以内）。
var _play_area: Rect2 = Rect2()

## 各类型运行时登记（unit_id → UnitRuntime；P2-D6 多实例权威结构）。
var _units: Dictionary = {}
## 类型注入顺序（无参接口默认作用于第一个类型，兼容 P2-D4/P2-D5）。
var _unit_order: Array[StringName] = []

var _state: State = State.IDLE
## PLACEMENT 选位的目标类型数据（enter_placement_mode 时确定）。
var _placement_data: DeployableOperatorData = null
## 行动开关：false 时冷却冻结、不接受部署请求。
var _action_active: bool = false
## PLACEMENT 悬停位置与有效性（物理帧更新，_draw 用）。
var _hover_position: Vector2 = Vector2.ZERO
var _hover_valid: bool = false
## 待处理的部署请求（输入与测试统一入口；物理帧内执行校验与部署）。
var _pending_place: bool = false
var _pending_position: Vector2 = Vector2.ZERO


## 注入引用（由 GameWorld 装配调用）。
## unit_data 为第一个类型（前线）；ranged_unit_data 可选（P2-D6 远程）。
## 同一 unit_scene 供两种类型共用。数据非法时报错并停用该类型。
func setup(player: OperatorPlayer, dp_manager: DPManager, unit_scene: PackedScene,
		unit_data: DeployableOperatorData, deploy_container: Node2D,
		play_area: Rect2, ranged_unit_data: DeployableOperatorData = null) -> void:
	_player = player
	_dp_manager = dp_manager
	_unit_scene = unit_scene
	_deploy_container = deploy_container
	_play_area = play_area
	_register_unit(unit_data)
	if ranged_unit_data != null:
		_register_unit(ranged_unit_data)


## 登记一个部署单位类型（setup 内部）。非法数据跳过并报错。
func _register_unit(data: DeployableOperatorData) -> void:
	if data == null or not data.is_valid():
		push_error("DeploymentController: 部署单位数据非法，该类型不登记。")
		return
	if _units.has(data.unit_id):
		push_error("DeploymentController: unit_id 重复（%s），跳过。" % data.unit_id)
		return
	var runtime := UnitRuntime.new()
	runtime.data = data
	_units[data.unit_id] = runtime
	_unit_order.append(data.unit_id)


## 解析目标类型运行时（unit_id 为空 = 第一个类型；兼容无参调用）。
func _resolve_runtime(unit_id: StringName) -> UnitRuntime:
	if _unit_order.is_empty():
		return null
	var resolved := unit_id
	if resolved == &"":
		resolved = _unit_order[0]
	return _units.get(resolved)


## 当前状态（测试与 HUD 用）。
func get_state() -> State:
	return _state


## 当前第一个在场部署单位（无则 null；P2-D4/P2-D5 兼容访问器）。
func get_deployed_unit() -> SupportOperator:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			return runtime.deployed_unit
	return null


## 指定类型的在场单位（P2-D6；无则 null）。
func get_deployed_unit_by_id(unit_id: StringName) -> SupportOperator:
	var runtime: UnitRuntime = _units.get(unit_id)
	if runtime == null:
		return null
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		return runtime.deployed_unit
	return null


## 全部在场部署单位（P2-D6；顺序按注入顺序）。
func get_deployed_units() -> Array[SupportOperator]:
	var result: Array[SupportOperator] = []
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			result.append(runtime.deployed_unit)
	return result


## 当前在场部署单位总数（P2-D6 全局上限检查用）。
func get_deployed_count() -> int:
	return get_deployed_units().size()


## 指定类型已登记的 unit_id 列表（HUD / 测试遍历用）。
func get_unit_ids() -> Array[StringName]:
	return _unit_order.duplicate()


## 指定类型静态数据（P2-D6；未登记返回 null）。
func get_unit_data_by_id(unit_id: StringName) -> DeployableOperatorData:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime.data if runtime != null else null


## 第一个类型的静态数据（P2-D4 兼容访问器：装配层读 dp_cost 初始化按钮）。
func get_unit_data() -> DeployableOperatorData:
	return get_unit_data_by_id(_unit_order[0]) if not _unit_order.is_empty() else null


## 指定类型是否处于冷却（P2-D6）。
func is_unit_in_cooldown(unit_id: StringName) -> bool:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime != null and runtime.cooldown_left > 0.0


## 指定类型冷却剩余（秒，P2-D6 测试用）。
func get_unit_cooldown_left(unit_id: StringName) -> float:
	var runtime: UnitRuntime = _units.get(unit_id)
	return runtime.cooldown_left if runtime != null else 0.0


## 第一个冷却中类型的冷却剩余（秒；P2-D4 兼容访问器——单类型场景
## 与旧语义一致；无冷却返回 0）。
func get_cooldown_left() -> float:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.cooldown_left > 0.0:
			return runtime.cooldown_left
	return 0.0


## 是否处于部署位置选择模式。
func is_in_placement() -> bool:
	return _state == State.PLACEMENT


## 屏幕坐标 → 世界坐标（viewport canvas transform 逆变换）。
## 经 keep + integer 缩放与黑边正确换算（生产输入路径与测试共用）。
func screen_to_world(screen_position: Vector2) -> Vector2:
	var canvas_transform := get_viewport().get_canvas_transform()
	return canvas_transform.affine_inverse() * screen_position


## 进入部署位置选择模式（P2-D6 起可指定类型；unit_id 为空 = 第一个类型）。
## P2-D7 任务 E 选位切换：PLACEMENT 期间请求另一类型 → 直接切换选位
## 目标（重新检查该类型资格与 DP；切换绝不扣费）；请求当前正在选择的
## 类型 → 拒绝（取消由按钮路由调 cancel_placement 承担）。
## 资格拒绝发精确原因：per-type 满员=unit_deployed、冷却中=unit_cooldown、
## 全场上限=global_full、DP 不足=dp_insufficient、行动冻结/终止=
## action_inactive、类型缺失/同类型重复请求=invalid_state。
## 进入与切换都不扣 DP——扣费只发生在位置确认成功时。
func enter_placement_mode(unit_id: StringName = &"") -> bool:
	var runtime := _resolve_runtime(unit_id)
	if runtime == null or runtime.data == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	if _state == State.PLACEMENT:
		# 选位切换：同类型重复请求拒绝（路由层负责取消）；
		# 不同类型经完整资格检查后切换，失败保持当前选位不变。
		if _placement_data != null \
				and runtime.data.unit_id == _placement_data.unit_id:
			deployment_failed.emit(REASON_INVALID_STATE)
			return false
		return _try_enter_placement_for(runtime)
	if _state == State.STOPPED or not _action_active:
		deployment_failed.emit(REASON_ACTION_INACTIVE)
		return false
	return _try_enter_placement_for(runtime)


## 选位进入/切换的公共资格链（P2-D7 任务 E）：per-type 满员 / 冷却、
## 全场上限、DP 余额、行动激活。全部通过才置 _placement_data 并进入
## （或切换）PLACEMENT。切换失败保持原选位不变（不丢失已选类型）。
func _try_enter_placement_for(runtime: UnitRuntime) -> bool:
	if not _action_active or _state == State.STOPPED:
		deployment_failed.emit(REASON_ACTION_INACTIVE)
		return false
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		deployment_failed.emit(REASON_UNIT_DEPLOYED)
		return false
	if runtime.cooldown_left > 0.0:
		deployment_failed.emit(REASON_UNIT_COOLDOWN)
		return false
	if get_deployed_count() >= MAX_TOTAL_DEPLOYED:
		deployment_failed.emit(REASON_GLOBAL_FULL)
		return false
	if _dp_manager.get_dp() < runtime.data.dp_cost:
		deployment_failed.emit(REASON_DP_INSUFFICIENT)
		return false
	var switched := _state == State.PLACEMENT
	_placement_data = runtime.data
	_state = State.PLACEMENT
	_hover_valid = false
	if switched:
		placement_target_changed.emit(runtime.data.unit_id)
	else:
		deployment_state_changed.emit(_state)
	queue_redraw()
	return true


## 当前选位目标类型（PLACEMENT 中有效；否则空 StringName）。
## 按钮路由与 HUD 用（P2-D7 任务 E：同类型再点=取消、异类型=切换）。
func get_placement_target_id() -> StringName:
	if _state != State.PLACEMENT or _placement_data == null:
		return &""
	return _placement_data.unit_id


## 取消部署位置选择（右键 / Esc / HUD）。不扣 DP；聚合状态回落
## （另一类型可能仍在冷却 / 在场——不是无条件回 IDLE）。
func cancel_placement() -> void:
	if _state != State.PLACEMENT:
		return
	_placement_data = null
	_state = State.IDLE
	_recalculate_state()
	queue_redraw()


## 请求在指定世界坐标部署（输入与测试的统一入口）。
## 仅记录请求；位置合法性（含物理空间查询）在下一个物理帧内执行，
## 结果经 unit_deployed / deployment_failed 信号通知。
## 返回是否受理（前置校验：处于 PLACEMENT 且行动激活）。
func request_place_at(world_position: Vector2) -> bool:
	if _state != State.PLACEMENT or not _action_active:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	_pending_place = true
	_pending_position = world_position
	return true


## 撤回第一个在场单位（P2-D4 兼容无参语义：单类型场景撤回唯一单位）。
func recall_deployed_unit() -> bool:
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			return recall_unit(unit_id)
	deployment_failed.emit(REASON_INVALID_STATE)
	return false


## 撤回指定类型的在场单位（P2-D6）：移除节点、不返还 DP、
## 只启动该类型的再部署冷却——另一在场单位不受影响。
## 终止态与行动冻结拒绝；该类型无在场单位拒绝。
func recall_unit(unit_id: StringName) -> bool:
	if _state == State.STOPPED or not _action_active:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	var runtime: UnitRuntime = _units.get(unit_id)
	if runtime == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	var unit := runtime.deployed_unit
	if unit == null or not is_instance_valid(unit):
		deployment_failed.emit(REASON_INVALID_STATE)
		return false
	unit_recalled.emit(unit)
	unit.set_deferred("collision_layer", 0)
	unit.queue_free()
	runtime.deployed_unit = null
	_begin_cooldown_for(runtime)
	_recalculate_state()
	return true


## 行动开关（GameWorld.set_action_active 统一下发，组件不自判暂停）。
## false = 冷却冻结、不处理部署请求（升级暂停 / 失败 / 完成期间）；
## true = 恢复（终止态 STOPPED 除外——冷却与部署不再恢复）。
## 在场单位的攻击开关同步下发；波间行动保持激活，照常攻击与冷却。
func set_action_active(active: bool) -> void:
	_action_active = active
	for unit: SupportOperator in get_deployed_units():
		unit.set_action_active(active)


## 永久终止部署系统（玩家死亡 / 全部波次完成）。幂等单向门：
## 退出 PLACEMENT、停止全部在场单位攻击（单位视觉保留在场）、
## 清零全部冷却；此后 set_action_active(true) 不能恢复任何部署行为。
func stop_deployment() -> void:
	if _state == State.STOPPED:
		return
	_pending_place = false
	_placement_data = null
	if _state == State.PLACEMENT:
		_state = State.IDLE
	for unit: SupportOperator in get_deployed_units():
		unit.stop_attacking()
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		runtime.cooldown_left = 0.0
		runtime.cooldown_total = 0.0
	_state = State.STOPPED
	deployment_state_changed.emit(_state)
	queue_redraw()


## 部署位置合法性（公共：hover 反馈、部署执行与测试共用）。
## 规则（任务书 E + P2-D6 任务 I）：
## 1. 在有效部署区域内（含墙体余量）；2. 距玩家不超过 160px；
## 3. 物理空间查询：检查圆与墙体(层1)/玩家(层2)/敌人(层4)/前线单位
##    (层16)/远程单位(层32)的碰撞形状不相交（参考实际碰撞形状，
##    不是只判中心点）；
## 4. 与在场部署单位（两种类型）保持间距（自管容器双重检查，
##    防御物理查询遗漏；两名部署单位不能完全重叠）。
## 物理查询必须在物理帧上下文调用（调用方保证）。
func is_placement_valid(world_position: Vector2) -> bool:
	if _player == null or not is_instance_valid(_player):
		return false
	# 区域边界（含余量）。
	var inner := _play_area.grow(-PLACEMENT_AREA_MARGIN)
	if world_position.x < inner.position.x or world_position.x > inner.end.x \
			or world_position.y < inner.position.y or world_position.y > inner.end.y:
		return false
	# 距玩家上限。
	if world_position.distance_to(_player.global_position) > PLACEMENT_MAX_PLAYER_DISTANCE:
		return false
	# 物理空间查询：与墙体 / 玩家 / 敌人 / 在场部署单位碰撞形状重叠即无效。
	if not _physics_position_clear(world_position):
		return false
	# 与在场部署单位（两种类型）保持间距。
	if _deploy_container != null:
		for child: Node in _deploy_container.get_children():
			var unit := child as SupportOperator
			if unit == null:
				continue
			if world_position.distance_to(unit.global_position) \
					< PLACEMENT_CHECK_RADIUS * 2.0:
				return false
	return true


## 物理空间查询：检查圆（半径 PLACEMENT_CHECK_RADIUS）与
## 墙体(layer 1) / 玩家(layer 2) / 敌人(layer 4) / 前线部署单位
## (layer 16，P2-D5 起实体碰撞) / 远程部署单位 (layer 32，P2-D6 起实体
## 碰撞——位置检查同样拒绝重叠，但敌人本体不检测 32) 的碰撞形状是否相交。
func _physics_position_clear(world_position: Vector2) -> bool:
	var space := get_world_2d().direct_space_state
	if space == null:
		return false
	var shape := CircleShape2D.new()
	shape.radius = PLACEMENT_CHECK_RADIUS
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.transform = Transform2D(0.0, world_position)
	query.collision_mask = 1 | 2 | 4 | 16 | 32
	query.collide_with_areas = false
	query.collide_with_bodies = true
	var hits := space.intersect_shape(query, 1)
	return hits.is_empty()


## 启动指定类型的再部署冷却（撤回 / 被击败共同入口；
## 同一单位两条路径只可能有一条先到——撤回时 deployed_unit 已清 null，
## 死亡链经实例匹配门控拒绝，不会产生两轮冷却）。
func _begin_cooldown_for(runtime: UnitRuntime) -> void:
	runtime.cooldown_total = runtime.data.redeploy_cooldown if runtime.data != null else 0.0
	runtime.cooldown_left = runtime.cooldown_total
	runtime.last_sent_second = -1
	_emit_unit_cooldown_second(runtime)


## 指定类型冷却剩余整秒推送（ceil 语义：显示值不小于实际剩余）。
## per-type 节流 + 第一个类型转发旧信号（P2-D4 兼容）。
func _emit_unit_cooldown_second(runtime: UnitRuntime) -> void:
	var second := ceili(runtime.cooldown_left)
	if second == runtime.last_sent_second:
		return
	runtime.last_sent_second = second
	if runtime.data != null:
		unit_cooldown_changed.emit(runtime.data.unit_id, second)
	if not _unit_order.is_empty() and runtime == _units[_unit_order[0]]:
		redeploy_cooldown_changed.emit(second)


## 聚合状态重算（P2-D6）：冷却优先于在场（混合场景 HUD 优先提示冷却）；
## PLACEMENT / STOPPED 不参与聚合（分别由显式流程管理 / 单向门）。
func _recalculate_state() -> void:
	if _state == State.STOPPED or _state == State.PLACEMENT:
		return
	var any_cooldown := false
	var any_deployed := false
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.cooldown_left > 0.0:
			any_cooldown = true
		if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
			any_deployed = true
	var next := State.IDLE
	if any_cooldown:
		next = State.REDEPLOY_COOLDOWN
	elif any_deployed:
		next = State.DEPLOYED
	if next != _state:
		_state = next
		deployment_state_changed.emit(_state)


func _physics_process(delta: float) -> void:
	# 待处理部署请求：物理帧内执行（DirectSpaceState2D 查询时机保证）。
	if _pending_place:
		_pending_place = false
		_execute_place(_pending_position)
	# PLACEMENT 悬停反馈：每物理帧计算有效性（物理查询安全）并重绘。
	if _state == State.PLACEMENT:
		_hover_position = screen_to_world(get_viewport().get_mouse_position())
		var valid := is_placement_valid(_hover_position)
		if valid != _hover_valid:
			_hover_valid = valid
			placement_validity_changed.emit(valid)
		queue_redraw()
	# 各类型再部署冷却推进（P2-D6 per-type）：行动激活才计时
	#（升级暂停冻结、波间继续）；终止态已清零不再推进。
	if _action_active and _state != State.STOPPED:
		for unit_id: StringName in _unit_order:
			var runtime: UnitRuntime = _units[unit_id]
			if runtime.cooldown_left <= 0.0:
				continue
			runtime.cooldown_left = maxf(runtime.cooldown_left - delta, 0.0)
			_emit_unit_cooldown_second(runtime)
			if runtime.cooldown_left <= COOLDOWN_EPSILON:
				_recalculate_state()


## 部署位置选择的输入处理（仅 PLACEMENT 且行动激活时响应）：
## 左键 = 确认部署（经 request_place_at，物理帧内校验执行）；
## 右键 / Esc = 取消（不扣 DP）。世界点取自事件自带坐标：引擎在
## 事件分发前已把窗口像素经 stretch（含 keep / integer 黑边）逆变换
## 为逻辑视口坐标（Viewport.push_input 的 _make_input_local，实机
## 探针 InputProbeLogger 实证），与 screen_to_world 的输入空间一致。
## 相比视口鼠标缓存（OS 光标最后已知位），事件坐标与本次点击原子
## 对应、不受缓存延迟影响。
func _unhandled_input(event: InputEvent) -> void:
	if _state != State.PLACEMENT or not _action_active:
		return
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if not mouse.pressed:
			return
		if mouse.button_index == MOUSE_BUTTON_LEFT:
			request_place_at(screen_to_world(mouse.position))
		elif mouse.button_index == MOUSE_BUTTON_RIGHT:
			cancel_placement()
	elif event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and key.keycode == KEY_ESCAPE:
			cancel_placement()
			# 标记已处理（P2-F2）：_unhandled_input 逆树序分发——本控制器
			# 先于装配层收到事件，取消选位后若不标记，装配层的暂停路由
			# 会把同一次 ESC 再当作「进入暂停」处理（取消+暂停双重触发）。
			var viewport := get_viewport()
			if viewport != null:
				viewport.set_input_as_handled()


## 执行部署完整链（物理帧内调用）。任何失败路径不扣 DP、
## 不残留半初始化节点（失败 free 已实例化单位）。
## 选位目标类型由 _placement_data 决定（enter_placement_mode 时锁定）。
func _execute_place(world_position: Vector2) -> void:
	# 1. 状态与行动有效性再确认（校验链起点；P2-D7 精确原因）。
	if _state != State.PLACEMENT or not _action_active or _placement_data == null:
		deployment_failed.emit(REASON_ACTION_INACTIVE
				if (_state == State.STOPPED or not _action_active)
				else REASON_INVALID_STATE)
		return
	var runtime: UnitRuntime = _units.get(_placement_data.unit_id)
	if runtime == null or runtime.data == null or _unit_scene == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	# 2. per-type 数量上限 + 冷却再确认（P2-D7 精确原因）。
	if runtime.deployed_unit != null and is_instance_valid(runtime.deployed_unit):
		deployment_failed.emit(REASON_UNIT_DEPLOYED)
		return
	if runtime.cooldown_left > 0.0:
		deployment_failed.emit(REASON_UNIT_COOLDOWN)
		return
	# 3. 全场数量上限（P2-D6：最多 2 名同时在场）。
	if get_deployed_count() >= MAX_TOTAL_DEPLOYED:
		deployment_failed.emit(REASON_GLOBAL_FULL)
		return
	# 4. 位置合法性（含物理空间查询）。
	if not is_placement_valid(world_position):
		deployment_failed.emit(REASON_POSITION_INVALID)
		return
	# 5. 实例化支援单位（同一场景；数据驱动差异由 setup 落实）。
	var unit: SupportOperator = _unit_scene.instantiate()
	if unit == null:
		deployment_failed.emit(REASON_INVALID_STATE)
		return
	unit.setup(_placement_data)
	# 6-7. 确认资源仍然充足 → 扣费（唯一扣费点；失败回收实例）。
	if _dp_manager.get_dp() < _placement_data.dp_cost \
			or not _dp_manager.try_spend_dp(_placement_data.dp_cost):
		deployment_failed.emit(REASON_DP_INSUFFICIENT)
		unit.free()
		return
	# 8. 设置位置并加入场景树。被击败链（P2-D5）：单位 died 只发一次，
	#    CONNECT_ONE_SHOT 保证单次触发（重复死亡信号不会重复生成冷却）。
	#    注意：died 信号自身携带单位引用，直接连接即可——bind 会把参数
	#    追加到信号参数之后导致参数数量不匹配、回调静默失效（实测教训）。
	#    每个新实例独立建立连接（P2-D6：信号不跨实例继承）。
	unit.position = world_position
	unit.died.connect(_on_unit_defeated, CONNECT_ONE_SHOT)
	_deploy_container.add_child(unit)
	unit.set_action_active(_action_active)
	runtime.deployed_unit = unit
	# 9-10. 脱离 PLACEMENT → 聚合状态（另一类型可能冷却中）→ 通知。
	_placement_data = null
	_state = State.IDLE
	_recalculate_state()
	unit_deployed.emit(unit)
	queue_redraw()


## 部署单位被击败（SupportOperator.died，单次）：按实例匹配清该类型
## 在场引用、发出 unit_defeated（HUD 区分"已撤离战场"文案）、只启动
## 该类型的再部署冷却（不返还 DP；另一在场单位不受影响）。
## 幂等：实例匹配门控——撤回已把 deployed_unit 置 null，重复 / 迟到的
## 死亡信号匹配不到登记实例即忽略；died 单发 + 实例匹配双重保证
## 撤回与死亡不可能同时创建两轮冷却。
func _on_unit_defeated(unit: SupportOperator) -> void:
	if not is_instance_valid(unit):
		return
	for unit_id: StringName in _unit_order:
		var runtime: UnitRuntime = _units[unit_id]
		if runtime.deployed_unit != unit:
			continue
		runtime.deployed_unit = null
		unit_defeated.emit(unit)
		_begin_cooldown_for(runtime)
		_recalculate_state()
		return


## 部署系统当前能否发起部署（终止态 / 行动冻结均不可）。
func _can_deploy_now() -> bool:
	return _action_active and _state != State.STOPPED


func _draw() -> void:
	if _state != State.PLACEMENT:
		return
	# 悬停位置指示环：有效绿色 / 无效红色（外圈 + 内点，轻量不遮视野）。
	var color := Color(0.4, 0.9, 0.5, 0.9) if _hover_valid \
		else Color(0.9, 0.35, 0.3, 0.9)
	draw_arc(_hover_position, PLACEMENT_CHECK_RADIUS, 0.0, TAU, 24, color, 2.0)
	draw_circle(_hover_position, 2.0, color)
	draw_arc(_hover_position, PLACEMENT_MAX_PLAYER_DISTANCE, 0.0, TAU, 48,
		Color(color.r, color.g, color.b, 0.25), 1.0)
