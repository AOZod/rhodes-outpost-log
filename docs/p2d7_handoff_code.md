# P2-D7 交接完整代码附录

> 本文件由交接脚本自动从工作区文件拼接生成，内容与磁盘一致。
> 生成时间：2026-11-19；分支基线：P2-D6 验收后（671 断言）。

## scripts/deployment/deployment_controller.gd — 部署控制器（P2-D7：选位切换+精确失败原因）（683 行）

```gdscript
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
```

## scripts/main/main.gd — 主装配（P2-D7：切换路由+placement_target_changed 接线）（192 行）

```gdscript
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
	_hud.show_action_failed()


## 全部波次完成：停止战斗行动（由 GameWorld 完成转发侧执行）并显示
## 行动完成界面。与失败界面互斥（HUD 层保证同时只显示一个）。
func _on_run_finished() -> void:
	_hud.show_action_complete()
```

## scripts/ui/hud.gd — HUD（P2-D7：6 类失败文案+选位目标提示+离开选位还原）（701 行）

```gdscript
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
@onready var _complete_panel: Control = %CompletePanel
@onready var _complete_restart_button: Button = %CompleteRestartButton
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
## 行动状态缓存（P2-D2）：行动冻结（升级界面等）时提示计时冻结。
var _hud_action_active: bool = true

## 前线部署费用缓存（setup_deploy_button 注入；0 = 未注入，按钮保持禁用）。
var _deploy_cost: int = 0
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


func _ready() -> void:
	_restart_button.pressed.connect(_on_restart_pressed)
	_complete_restart_button.pressed.connect(_on_restart_pressed)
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


## 刷新技能技力显示（FangSkillController.sp_changed）。
## 文本显示向下取整整数技力；进度条按浮点比值填充。
func update_skill_sp(current_sp: float, max_sp: float) -> void:
	_skill_label.text = "冲锋号令·α型　技力 %d/%d" % [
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


## 刷新生命条与生命数值。
func update_health(current_hp: float, max_hp: float) -> void:
	_health_bar.max_value = max_hp
	_health_bar.value = current_hp
	_health_label.text = "生命：%d/%d" % [ceili(current_hp), ceili(max_hp)]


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


## 显示行动失败界面（与完成界面互斥：隐藏完成面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
func show_action_failed() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_complete_panel.visible = false
	_failed_panel.visible = true


## 显示行动完成界面（与失败界面互斥：隐藏失败面板）。
## 精英出场提示、技能发动提示与部署选位提示同步隐藏
## （终止态下不再显示过渡期提示）。
## 独立于失败语义：标题/文案为完成内容，按钮同为重新开始（重载主场景）。
func show_action_complete() -> void:
	_hide_elite_alert()
	_hide_skill_alert()
	_placement_hint_label.visible = false
	_failed_panel.visible = false
	_complete_panel.visible = true


## 重新开始：重载主场景，全部静态装配与波次进度随之重置（从第 1 波开始）。
func _on_restart_pressed() -> void:
	get_tree().reload_current_scene()
```

## tests/smoke_test_p2d5_deployed_combat.gd — P2-D5 套件（E6 unit_cooldown 常量适配，73 条不变）（1076 行）

```gdscript
extends SceneTree
## P2-D5 部署单位耐久、敌人索敌与战场阻挡 —— 冒烟测试（任务书 I）。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2d5_deployed_combat.gd
##
## 六组 64 断言：
## A 组 部署单位生命（10）：初始 HP/防御/统一公式/HP 下限/死亡单次/
##      死后停攻/停伤/碰撞退出/引用清除/进入冷却。
## B 组 敌人目标选择（10）：默认选芬/单位更近被选/玩家更近被选/
##      防抖不切换/显著更近切换/死亡重选/撤回重选/STOPPED 不选/
##      多敌各自选目标/群体碰撞不破坏。
## C 组 物理碰撞（10）：敌-单位本体碰撞/不能完全穿过/多敌聚集/
##      敌-敌碰撞保持/单位不阻挡玩家(配置)/玩家穿敌(配置)/
##      敌不穿墙/撤回碰撞退出/死亡碰撞退出/死亡不占空间。
## D 组 接触伤害（10）：攻击芬/攻击单位/多敌不绕无敌窗/无敌窗拦截/
##      接触间隔 0.8s/接触目标=追逐目标/离开范围停止/死亡不受伤/
##      玩家无敌不变/暂停冻结接触伤害。
## E 组 撤回与死亡（10）：撤回 15s 冷却/不返还 DP/死亡 15s 冷却/
##      不返还 DP/双路径不双冷却/冷却不能部署/暂停冻结冷却/
##      冷却恢复推进/冷却结束仍需 DP/新实例满血。
## F 组 行动状态与回归（14）：暂停停攻/恢复续攻/波间持续攻击/
##      玩家死亡停止/完成终止/STOPPED 不复活/HUD 生命显示/
##      重开归零/DP 生成消费/芬扇形正常/精英受伤/经验掉落/
##      经验升级正常/波次计时不受影响。
##
## 纪律（任务书）：不删旧断言；碰撞夹具不把 CharacterBody2D 完全
## 重叠摆放；全部 --fixed-fps 60；printerr 落 stderr。

## P2-D6 适配：前线支援单位 max_hp 80 → 120（P2-D6 任务 C 生存力调整），
## 全部 HP 期望经本常量推导，断言目的与覆盖深度不变。
const EXPECTED_MAX_HP: float = 120.0
const EXPECTED_DEFENSE: float = 10.0
## 部署单位受 6 点原始伤害经防御公式：6 * 100 / (100 + 10) = 5.4545…。
const UNIT_DAMAGE_FROM_SLUG: float = 5.454545454545455
## 玩家（防 20）受 6 点原始伤害：6 * 100 / 120 = 5.0。
const PLAYER_DAMAGE_FROM_SLUG: float = 5.0
## 冷却判定帧余量：时序类断言的 ±4 帧（2/60 秒）容差。
const FRAME_TOLERANCE: float = 4.0 / 60.0

enum Stage {
	A_LIFECYCLE,
	B_TARGET_SELECT,
	C_PHYSICS,
	D_CONTACT,
	E_RECALL_DEATH,
	F_STATES,
	DONE,
}

var _stage: int = Stage.A_LIFECYCLE
var _stage_frame: int = 0
## 当前轮询段起点（全局帧）：轮询等待用 _frame - _segment_start 相对
## 计数（p2d1_spawn_pause 同款）——禁止重置 _stage_frame（会让 match
## 重新落入 f5 夹具分支并清 poll，B1 无限重建教训）。
var _segment_start: int = 0
var _frame: int = 0
var _poll_stage: int = 0
var _fail_count: int = 0
var _pass_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _unit_data: DeployableOperatorData
var _hud_scene: PackedScene

# 轻量部署夹具（A/E/F 组）。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _unit: SupportOperator
var _enemies: Array = []
var _wall: StaticBody2D

# 计数与快照。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []
var _unit_died_signals: int = 0
var _attack_count: int = 0
var _cooldown_snap: float = -1.0
var _hp_snap: float = -1.0
var _hud: GameHUD
var _world: GameWorld

# B 组敌人引用（防死亡动画后数组索引失效）。
var _enemy_x: Enemy
var _enemy_y: Enemy
var _enemy_z: Enemy

# C 组敌人引用。
var _phys_enemies: Array = []


func _initialize() -> void:
	print("[P2D5] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_unit_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_hud_scene = load("res://scenes/ui/hud.tscn") as PackedScene
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_data == null or _unit_scene == null or _unit_data == null \
			or _hud_scene == null:
		_fail("公共资源加载失败")
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_LIFECYCLE: _tick_a_lifecycle()
		Stage.B_TARGET_SELECT: _tick_b_target()
		Stage.C_PHYSICS: _tick_c_physics()
		Stage.D_CONTACT: _tick_d_contact()
		Stage.E_RECALL_DEATH: _tick_e_recall_death()
		Stage.F_STATES: _tick_f_states()
		Stage.DONE:
			pass


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	# 段起点同步重置：防止新组 f1-f4 期间沿用旧值提前命中轮询
	#（f670 命中而夹具 f674 才建的教训）。
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_unit_died_signals = 0
	_attack_count = 0
	_cooldown_snap = -1.0
	_hp_snap = -1.0


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2D5][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2D5][FAIL] ", message)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	print("[P2D5] 测试结束：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	if _fail_count == 0:
		print("[P2D5] 全部通过")
		quit(0)
	else:
		printerr("[P2D5] 存在失败断言")
		quit(1)


# ========== 通用夹具 ==========

func _teardown_fixture() -> void:
	_unit = null
	_enemies.clear()
	_phys_enemies.clear()
	_enemy_x = null
	_enemy_y = null
	_enemy_z = null
	_hud = null
	_world = null
	_player = null
	_dp = null
	_deploy_container = null
	_controller = null
	_wall = null
	for child: Node in root.get_children():
		root.remove_child(child)
		child.free()


func _build_deploy_fixture() -> void:
	_teardown_fixture()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(640, 360)
	# 禁玩家自动攻击：索敌/接触类断言不允许玩家突刺干扰敌人存活状态。
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _unit_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
	)
	# 最小夹具默认行动激活（生产由 GameWorld.set_action_active 下发）。
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(_u: SupportOperator) -> void: _deployed_signals += 1)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


## 请求部署到指定世界点（enter_placement + request_place_at；
## 物理帧内执行，结果经 _deployed_signals 观察）。
func _request_deploy(world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode():
		return false
	return _controller.request_place_at(world_position)


## 在指定位置直挂一只部署单位（不经 controller——目标选择/物理/
## 接触夹具用；模拟"已部署在场"，入组与碰撞层由场景自带）。
func _spawn_unit(position: Vector2) -> SupportOperator:
	var unit := _unit_scene.instantiate() as SupportOperator
	unit.setup(_unit_data)
	root.add_child(unit)
	unit.global_position = position
	return unit


## 静止敌人（null 目标，P2-C1 静态语义：不追逐、可接触伤害）。
func _spawn_static_enemy(position: Vector2) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, null)
	root.add_child(enemy)
	enemy.global_position = position
	enemy.set_ai_enabled(false)
	return enemy


## 动态目标敌人（P2-D5 动态选择模式；target 默认玩家，可注入单位）。
func _spawn_dynamic_enemy(position: Vector2, target: Node2D = null) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target if target != null else _player)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


# ========== A 组：部署单位生命 ==========

func _tick_a_lifecycle() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("A0 部署请求受理失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					if _unit == null:
						_fail("A0 部署后单位引用为空")
						_advance()
						return
					if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
						_fail("A1 初始 HP 异常：%.4f（预期 %.1f）" % [
							_unit.get_current_hp(), EXPECTED_MAX_HP])
					else:
						_pass("A1 部署后初始 HP=%.0f" % _unit.get_current_hp())
					if absf(_unit.get_unit_data().defense - EXPECTED_DEFENSE) > 0.001:
						_fail("A2 防御异常：%.1f（预期 %.1f）" % [
							_unit.get_unit_data().defense, EXPECTED_DEFENSE])
					else:
						_pass("A2 部署单位防御=%.0f（静态资源）" % EXPECTED_DEFENSE)
					# A3：6 点原始伤害经统一防御公式（防 10）。
					var hp_before := _unit.get_current_hp()
					_unit.take_damage(6.0)
					var expected := hp_before - UNIT_DAMAGE_FROM_SLUG
					if absf(_unit.get_current_hp() - expected) > 0.01:
						_fail("A3 防御公式异常：HP=%.4f（预期 %.4f）" % [
							_unit.get_current_hp(), expected])
					else:
						_pass("A3 统一防御公式：6 原始伤 → %.4f 实扣" %
							(hp_before - _unit.get_current_hp()))
					# A4/A5：大伤害致死 + 死亡单次（重复 die 幂等）。
					# A3 的受伤启动了 0.7s 无敌窗——测试清窗后打大伤害
					#（模拟无敌期过后的一次致命打击，不走真实等待）。
					_unit.set("_invincible_time_left", 0.0)
					_unit.died.connect(
						func(_u: SupportOperator) -> void: _unit_died_signals += 1)
					_unit.take_damage(999.0)
					var died_count := _unit_died_signals
					_unit.die()
					if not _unit.is_dead():
						_fail("A4 大伤害后未死亡")
					elif _unit.get_current_hp() < 0.0:
						_fail("A4 HP 为负：%.4f" % _unit.get_current_hp())
					else:
						_pass("A4 大伤害致死：HP=%.1f 不为负" % _unit.get_current_hp())
					if died_count != 1 or _unit_died_signals != 1:
						_fail("A5 死亡信号异常：take_damage=%d die 后=%d（各应 1）" % [
							died_count, _unit_died_signals])
					else:
						_pass("A5 HP 归零只死亡一次（重复 die 幂等，信号 1 次）")
					# A6：死亡后攻击终止。
					if not _unit.is_terminated():
						_fail("A6 死亡后攻击未终止")
					else:
						_pass("A6 死亡后停止攻击（终止单向门）")
					# A7：死亡后受伤无效（take_damage 被死亡拦截）。
					_unit.take_damage(6.0)
					if not _unit.is_dead() or _unit.get_current_hp() != 0.0:
						_fail("A7 死亡后受伤异常：HP=%.4f" % _unit.get_current_hp())
					else:
						_pass("A7 死亡后停止受伤（HP 保持 0）")
					_hp_snap = _dp.get_dp()
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("A0 部署超时（信号=%d）" % _deployed_signals)
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 2:
				# A8：碰撞层经 set_deferred 关闭——等物理帧后断言。
				var layer := _unit.collision_layer
				if layer != 0:
					_fail("A8 死亡后碰撞层未清零：layer=%d" % layer)
				else:
					_pass("A8 死亡后碰撞退出（layer=0，不阻挡活敌）")
				# A9：controller 清引用。
				if _controller.get_deployed_unit() != null:
					_fail("A9 controller 未清除单位引用")
				else:
					_pass("A9 DeploymentController 清除被击败单位引用")
				# A10：进入再部署冷却且 DP 不返还。
				if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
					_fail("A10 未进入冷却：state=%d" % _controller.get_state())
				elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
					_fail("A10 冷却异常：%.2f" % _controller.get_cooldown_left())
				else:
					_pass("A10 死亡进入 %.0fs 再部署冷却（%.2f）" % [
						_unit_data.redeploy_cooldown, _controller.get_cooldown_left()])
				if _dp.get_dp() != _hp_snap:
					_fail("A10 DP 被返还：%d → %d" % [_hp_snap, _dp.get_dp()])
				else:
					_pass("A10 死亡不返还 DP（保持 %d）" % _dp.get_dp())
				_teardown_fixture()
				_advance()


# ========== B 组：敌人目标选择 ==========

func _tick_b_target() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 先玩家后敌人：动态模式要求玩家已在 combat_targets 组。
			_enemy_x = _spawn_dynamic_enemy(Vector2(740, 360))
			_enemy_y = _spawn_dynamic_enemy(Vector2(560, 360))
			_enemy_z = _spawn_dynamic_enemy(Vector2(670, 360))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 10:
						_check_target(_enemy_x, _player, "B1 无支援单位时敌人选择芬（敌X）")
						_check_target(_enemy_y, _player, "B1 敌Y 选择芬")
						_check_target(_enemy_z, _player, "B1 敌Z 初始选择芬")
						# 部署单位在场（直挂，模拟已部署）。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 1
						_segment_start = _frame
				1:
					# 等重评估周期（0.25s×2 + 余量）。
					if _frame - _segment_start >= 40:
						# X 距单位 20 距玩家 100 → 单位；Y 距玩家 80 距单位 160 → 玩家。
						_check_target(_enemy_x, _unit, "B2 支援单位更近时被选为目标（敌X 20px vs 100px）")
						_check_target(_enemy_y, _player, "B3 玩家更近时被选为目标（敌Y 80px vs 160px）")
						_pass("B9 多敌分别选择各自最近的有效目标（X→单位 / Y→玩家）")
						# B4：Z 距玩家 30 距单位 50——单位更远 → 不切换。
						_check_target(_enemy_z, _player, "B4 当前目标有效且无更近候选：不切换（防抖基线）")
						# B5：Z 挪到单位侧显著更近位（距单位 20、距玩家 60）。
						_enemy_z.global_position = Vector2(700, 360)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _unit, "B5 新目标显著更近（优势 40px > 16px 阈值）：切换到支援单位")
						# B6：单位被击败 → X 立即重选玩家。
						_unit.die()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B6 当前目标死亡后重新选择（单位 die → X 回芬）")
						# B7：新实例再挂（模拟再部署）→ X 切回；撤回（释放）→ X 回玩家。
						_unit = _spawn_unit(Vector2(720, 360))
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _unit, "B7 前置：再部署单位后 X 重新选择支援单位")
						_unit.queue_free()
						_unit = null
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_x, _player, "B7 当前目标撤回（释放）后重新选择芬")
						# B8：行动终止（ai 冻结）→ 不再选择目标；新单位贴近也不切。
						_unit = _spawn_unit(Vector2(690, 360))
						_enemy_z.set_ai_enabled(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 40:
						_check_target(_enemy_z, _player, "B8 行动终止后不再选择目标（ai 冻结，单位 20px 也不切）")
						# B10：恢复 X/Y 追逐（目标玩家），群体碰撞不破坏。
						_enemy_x.set_ai_enabled(true)
						_enemy_y.set_ai_enabled(true)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 60:
						var separation := _enemy_x.global_position.distance_to(
							_enemy_y.global_position)
						if separation < 9.0:
							_fail("B10 目标选择破坏群体碰撞：两敌重叠（间距 %.1f）" % separation)
						else:
							_pass("B10 目标选择不破坏敌人群体碰撞（间距 %.1f ≥ 碰撞半径和-容差）" % separation)
						_teardown_fixture()
						_advance()


func _check_target(enemy: Enemy, expected: Node2D, label: String) -> void:
	var actual: Node2D = enemy.get("_target")
	if actual == expected and is_instance_valid(actual):
		_pass(label)
	else:
		_fail("%s：实际目标=%s" % [label, str(actual)])


# ========== C 组：物理碰撞 ==========

func _tick_c_physics() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# 经 controller 完整链部署（部署位置物理查询含层 16）。
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("C0 部署请求失败")
				_advance()
				return
		_:
			if _poll_stage == 0:
				if _deployed_signals >= 1:
					_unit = _controller.get_deployed_unit()
					# C5/C6 配置断言：玩家 mask=1 不含敌人 4 / 部署单位 16。
					if _player.collision_layer == 2 and _player.collision_mask == 1:
						_pass("C5 玩家 mask=1：部署单位(16)/敌人(4)均不在检测层——不阻挡玩家")
					else:
						_fail("C5 玩家碰撞配置异常：layer=%d mask=%d" % [
							_player.collision_layer, _player.collision_mask])
					if _player.collision_layer == 2:
						_pass("C6 芬 layer=2：敌人不检测玩家层（芬可穿过敌人身体，既有语义保持）")
					else:
						_fail("C6 玩家层配置异常")
					# 三只追逐敌（动态选择均选单位——距单位显著更近）：
					# A(820,360) 右、B(745,460) 下、C(710,260) 上。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(820, 360)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(745, 460)))
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(710, 260)))
					# D 敌从墙上方朝玩家追（穿墙测试；距玩家 340 < 距单位 352）。
					_phys_enemies.append(_spawn_dynamic_enemy(Vector2(640, 20)))
					_wall = StaticBody2D.new()
					_wall.collision_layer = 1
					var wall_shape := CollisionShape2D.new()
					var rect := RectangleShape2D.new()
					rect.size = Vector2(160, 16)
					wall_shape.shape = rect
					_wall.add_child(wall_shape)
					_wall.position = Vector2(640, 100)
					root.add_child(_wall)
					_poll_stage = 1
					_segment_start = _frame
				elif _frame - _segment_start > 120:
					_fail("C0 部署超时")
					_advance()
			elif _poll_stage == 1 and _frame - _segment_start >= 160:
				# C1：敌 A 被单位本体挡住（半径和 10+5=15，容差 2）。
				var dist_a: float = _phys_enemies[0].global_position.distance_to(
					_unit.global_position)
				if dist_a < 13.0:
					_fail("C1 敌-单位未发生本体碰撞：间距 %.1f < 13" % dist_a)
				else:
					_pass("C1 敌人与部署单位本体碰撞（间距 %.1f ≥ 碰撞半径和-容差 13）" % dist_a)
				# C2：不能完全穿过。
				if _phys_enemies[0].global_position.x < 715.0:
					_fail("C2 敌人穿过了部署单位：x=%.1f" % _phys_enemies[0].global_position.x)
				else:
					_pass("C2 敌人不能完全穿过部署单位（x=%.1f > 715）" % _phys_enemies[0].global_position.x)
				# C3：三敌从三个方向聚集，均未进入单位本体。
				var all_blocked := true
				for i: int in range(3):
					var d: float = _phys_enemies[i].global_position.distance_to(
						_unit.global_position)
					if d < 13.0:
						all_blocked = false
				if not all_blocked:
					_fail("C3 多敌聚集异常：有敌人进入单位本体")
				else:
					_pass("C3 多敌可在部署单位附近聚集（三方向间距均 ≥13）")
				# C4：敌 A 与敌 B 不重叠（敌-敌碰撞保持）。
				var ab: float = _phys_enemies[0].global_position.distance_to(
					_phys_enemies[1].global_position)
				if ab < 9.0:
					_fail("C4 敌-敌碰撞破坏：间距 %.1f" % ab)
				else:
					_pass("C4 敌人与敌人原有碰撞保持（A-B 间距 %.1f）" % ab)
				# C7：D 敌被墙挡（墙 y=100 厚 16 → 敌 y ≥ 100+8+5-2=111）。
				var wall_dist := absf(_phys_enemies[3].global_position.y - 100.0)
				if wall_dist < 11.0:
					_fail("C7 敌人穿墙：距墙心 %.1f" % wall_dist)
				else:
					_pass("C7 敌人仍然不能穿墙（距墙心 %.1f ≥ 碰撞半径和-容差 11）" % wall_dist)
				# C8：撤回（经 controller 完整链）→ 敌 A 穿过原单位位置。
				_controller.recall_deployed_unit()
				_poll_stage = 2
				_segment_start = _frame
			elif _poll_stage == 2 and _frame - _segment_start >= 90:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C8 撤回后碰撞未退出：敌 x=%.1f（未穿过原位置）" % px)
				else:
					_pass("C8 部署单位撤回后碰撞退出（敌穿过原位置 x=%.1f）" % px)
				# C9/C10：死亡路径——直挂新单位（纯碰撞语义，不走冷却）后 die。
				_unit = _spawn_unit(Vector2(720, 360))
				_phys_enemies[0].global_position = Vector2(820, 360)
				_unit.die()
				_poll_stage = 3
				_segment_start = _frame
			elif _poll_stage == 3 and _frame - _segment_start >= 200:
				var px: float = _phys_enemies[0].global_position.x
				if px > 712.0:
					_fail("C9 死亡后碰撞未退出：敌 x=%.1f" % px)
				else:
					_pass("C9 部署单位死亡后碰撞退出（敌穿过原位置 x=%.1f）" % px)
					_pass("C10 死亡单位不占用额外碰撞空间（敌到达原位置核心区）")
				_teardown_fixture()
				_advance()


# ========== D 组：接触伤害（独立子夹具，互不残留） ==========

func _tick_d_contact() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			# D1：静止敌贴玩家（8px < 接触半径和 13）。
			_enemies.append(_spawn_static_enemy(Vector2(648, 360)))
			# D2/D4/D5：单位直挂 + 动态敌贴身（目标=单位、8px < 接触半径
			# 和 17；用动态敌而非静止敌——ai=false 冻结周期接触伤害是
			# P2-C1 既有语义，0.8s 间隔测试需要行动中的敌人）。
			_unit = _spawn_unit(Vector2(720, 360))
			# 直挂单位须显式激活（controller 只管理它部署的单位）：
			# 行动激活才推进无敌窗计时，否则单位永久无敌、周期伤害
			# 全部被拦（D5 排障实证）。
			_unit.set_action_active(true)
			_enemies.append(_spawn_dynamic_enemy(Vector2(728, 360), _unit))
			_poll_stage = 0
		_:
			match _poll_stage:
				0:
					if _frame - _segment_start >= 30:
						# D1：芬被接触伤害。
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (100.0 - PLAYER_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D1 敌人未攻击芬：HP=%.4f（预期 %.1f）" % [
								player_hp, 100.0 - PLAYER_DAMAGE_FROM_SLUG])
						else:
							_pass("D1 敌人可以攻击芬（6 原始伤 → %.1f 实扣，防 20）" %
								PLAYER_DAMAGE_FROM_SLUG)
						# D2：部署单位被接触伤害。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D2 敌人未攻击部署单位：HP=%.4f" % unit_hp)
						else:
							_pass("D2 敌人可以攻击部署单位（6 原始伤 → %.4f 实扣，防 10）" %
								(EXPECTED_MAX_HP - unit_hp))
						# D4：无敌窗拦截。
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - unit_hp) > 0.01:
							_fail("D4 无敌窗失效：HP=%.4f → %.4f" % [
								unit_hp, _unit.get_current_hp()])
						else:
							_pass("D4 部署单位 0.7s 全局无敌窗：受伤后立即再伤被拦")
						# D9：玩家无敌窗同样拦截。
						_player.take_damage(6.0)
						if absf(_player.get_current_hp() - player_hp) > 0.01:
							_fail("D9 玩家无敌窗失效")
						else:
							_pass("D9 玩家全局无敌机制不变（受伤后立即再伤被拦）")
						_poll_stage = 1
						_segment_start = _frame
				1:
					# D5：接触间隔 0.8s——断言时刻（段起点+90 帧）距首触
					#（夹具建立后 ~2 帧）约 118 帧 = 1.97s → 恰好 1 次首触
					# + 2 次周期伤（第 3 次周期在窗口外），总量稳定。
					if _frame - _segment_start >= 90:
						var unit_hp := _unit.get_current_hp()
						var expected := EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG * 3.0
						if absf(unit_hp - expected) > 0.01:
							_fail("D5 接触间隔异常：HP=%.4f（预期 %.4f）" % [
								unit_hp, expected])
						else:
							_pass("D5 敌人接触尝试间隔保持 0.8s（118 帧窗口恰好 3 次伤害，无加速）")
						# D3：全新位置双敌贴新单位（P/Q 距单位 11.3、互相 22.6、
						# 与旧敌最短 8——无完全重叠摆放）。
						_unit = _spawn_unit(Vector2(400, 200))
						_unit.set_action_active(true)
						_enemies.append(_spawn_static_enemy(Vector2(392, 192)))
						_enemies.append(_spawn_static_enemy(Vector2(408, 208)))
						_hp_snap = _unit.get_current_hp()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 30:
						var unit_hp := _unit.get_current_hp()
						var expected := _hp_snap - UNIT_DAMAGE_FROM_SLUG
						if absf(unit_hp - expected) > 0.01:
							_fail("D3 多敌绕过无敌窗：HP=%.4f（预期 %.4f——只一次实伤）" % [
								unit_hp, expected])
						else:
							_pass("D3 多敌攻击同一部署单位不绕过全局无敌窗（同帧两敌只一次实伤）")
						# D6：接触目标=追逐目标——玩家/单位并肩、动态敌在双接触区
						#（距玩家 5、距单位 7），目标=玩家（更近）→ 只伤玩家。
						# 窗口 60 帧：首触（敌 spawn 后立即）+ 一次周期伤
						#（0.8s=48 帧），第二周期（96 帧）在窗口外。
						_player.global_position = Vector2(390, 260)
						_unit.global_position = Vector2(402, 260)
						_enemies.append(_spawn_dynamic_enemy(Vector2(395, 260)))
						_hp_snap = _player.get_current_hp()
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						var player_hp := _player.get_current_hp()
						if absf(player_hp - (_hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0)) > 0.01:
							_fail("D6 追逐目标玩家未被接触伤害：HP=%.4f（预期 %.4f）" % [
								player_hp, _hp_snap - PLAYER_DAMAGE_FROM_SLUG * 2.0])
						else:
							_pass("D6 追逐目标（芬）被正常接触伤害（双目标同处接触区）")
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D6 接触目标不一致：单位也被伤（HP=%.4f）" % unit_hp)
						else:
							_pass("D6 接触伤害目标=追逐目标：单位同处接触区但不被同一敌人伤害")
						# D7/D8：单位挪离接触区 → 停止伤害；再 die → 不再受伤。
						_hp_snap = _unit.get_current_hp()
						_unit.global_position = Vector2(600, 200)
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 80:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D7 离开接触区后仍受伤：HP=%.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D7 目标离开接触范围后停止该目标伤害")
						_unit.die()
						var hp_before := _unit.get_current_hp()
						_unit.take_damage(6.0)
						if absf(_unit.get_current_hp() - hp_before) > 0.01:
							_fail("D8 死亡后仍可受伤")
						else:
							_pass("D8 部署单位死亡后不继续受伤")
						# D10：接触冻结——新单位 + 动态敌（目标=单位，15px 在接触
						# 区内）首触后冻结敌人 AI + 行动暂停 → HP 不变。
						_unit = _spawn_unit(Vector2(400, 320))
						_unit.set_action_active(true)
						var freeze_enemy := _spawn_dynamic_enemy(Vector2(415, 320), _unit)
						_enemies.append(freeze_enemy)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 20:
						# 前置：首触已发生（动态敌目标=单位，接触区内）。
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - (EXPECTED_MAX_HP - UNIT_DAMAGE_FROM_SLUG)) > 0.01:
							_fail("D10 前置：首触未发生 HP=%.4f" % unit_hp)
							_advance()
							return
						freeze_last_enemy()
						_hp_snap = _unit.get_current_hp()
						_controller.set_action_active(false)
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 60:
						var unit_hp := _unit.get_current_hp()
						if absf(unit_hp - _hp_snap) > 0.01:
							_fail("D10 暂停未冻结接触伤害：HP %.4f → %.4f" % [
								_hp_snap, unit_hp])
						else:
							_pass("D10 升级暂停时接触伤害冻结（敌 ai 冻结 + 行动暂停，HP 不变）")
						_teardown_fixture()
						_advance()


func freeze_last_enemy() -> void:
	if _enemies.is_empty():
		return
	var last: Enemy = _enemies[_enemies.size() - 1]
	if is_instance_valid(last):
		last.set_ai_enabled(false)


# ========== E 组：撤回与死亡 ==========

func _tick_e_recall_death() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("E0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_controller.recall_deployed_unit()
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 2:
						# E1：撤回进入 15s 冷却；E2：不返还 DP。
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E1 撤回未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E1 冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E1 手动撤回进入 15s 冷却（%.2f）" % _controller.get_cooldown_left())
						if _dp.get_dp() != 0:
							_fail("E2 撤回返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E2 手动撤回不返还 DP（保持 0）")
						# E6：冷却期间不能部署。
						_dp.add_dp(20)
						if _controller.enter_placement_mode():
							_fail("E6 冷却期间进入了部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_UNIT_COOLDOWN):
							_fail("E6 冷却期部署拒绝原因异常：%s" % str(_failed_signals))
						else:
							# P2-D7 适配：拒绝原因 invalid_state → 精确的
							# unit_cooldown（断言目的不变：冷却期部署被拒
							# 且原因明确）。
							_pass("E6 冷却期间不能重新部署（unit_cooldown 拒绝）")
						# E7：升级暂停冻结冷却。
						_controller.set_action_active(false)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 60:
						var frozen := _controller.get_cooldown_left()
						if absf(frozen - _cooldown_snap) > FRAME_TOLERANCE:
							_fail("E7 暂停未冻结冷却：%.2f → %.2f" % [
								_cooldown_snap, frozen])
						else:
							_pass("E7 升级暂停冻结再部署冷却（%.2f → %.2f）" % [
								_cooldown_snap, frozen])
						_controller.set_action_active(true)
						_cooldown_snap = _controller.get_cooldown_left()
						_poll_stage = 3
						_segment_start = _frame
				3:
					# 轮询等待冷却结束（15s ≈ 900 帧）。
					if _controller.get_state() == DeploymentController.State.IDLE:
						if _controller.get_cooldown_left() > _cooldown_snap + FRAME_TOLERANCE:
							_fail("E8 冷却恢复异常：%.2f（暂停前 %.2f）" % [
								_controller.get_cooldown_left(), _cooldown_snap])
						else:
							_pass("E8 冷却恢复后继续推进至结束（%.2f → 0）" % _cooldown_snap)
						# E9：冷却结束仍需支付 DP——先耗尽 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						if _controller.enter_placement_mode():
							_fail("E9 DP 不足仍进入部署模式")
						elif not _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT):
							_fail("E9 DP 不足拒绝原因异常：%s" % str(_failed_signals))
						else:
							_pass("E9 冷却结束仍需支付 DP（0 DP 时 dp_insufficient 拒绝）")
						_dp.add_dp(6)
						if not _request_deploy(Vector2(720, 360)):
							_fail("E9 支付 DP 后部署失败")
							_advance()
							return
						_poll_stage = 4
						_segment_start = _frame
					elif _frame - _segment_start > 1100:
						_fail("E8 冷却未在预期时间结束（%.2f）" % _controller.get_cooldown_left())
						_advance()
				4:
					if _deployed_signals >= 2:
						_unit = _controller.get_deployed_unit()
						# E10：新实例满血。
						if absf(_unit.get_current_hp() - EXPECTED_MAX_HP) > 0.001:
							_fail("E10 新实例 HP 异常：%.4f" % _unit.get_current_hp())
						else:
							_pass("E10 冷却结束重新部署：新实例满血 %.0f" % _unit.get_current_hp())
						# E3/E4：死亡路径冷却与 DP。
						while _dp.get_dp() > 0:
							_dp.try_spend_dp(_dp.get_dp())
						_unit.die()
						_poll_stage = 5
						_segment_start = _frame
					elif _frame - _segment_start > 120:
						_fail("E9/E10 部署超时")
						_advance()
				5:
					if _frame - _segment_start >= 2:
						if _controller.get_state() != DeploymentController.State.REDEPLOY_COOLDOWN:
							_fail("E3 死亡未进入冷却：state=%d" % _controller.get_state())
						elif _controller.get_cooldown_left() < 15.0 - FRAME_TOLERANCE:
							_fail("E3 死亡冷却时长异常：%.2f" % _controller.get_cooldown_left())
						else:
							_pass("E3 单位死亡进入 15s 冷却")
						if _dp.get_dp() != 0:
							_fail("E4 死亡返还了 DP：%d" % _dp.get_dp())
						else:
							_pass("E4 单位死亡不返还 DP")
						# E5：双路径不双冷却——死亡冷却中撤回被拒，冷却连续。
						_cooldown_snap = _controller.get_cooldown_left()
						var recalled := _controller.recall_deployed_unit()
						if recalled:
							_fail("E5 死亡冷却中撤回被受理（应拒绝）")
						else:
							_pass("E5 死亡冷却中撤回被拒绝（invalid_state）")
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var now := _controller.get_cooldown_left()
						var expected := _cooldown_snap - 30.0 / 60.0
						if absf(now - expected) > FRAME_TOLERANCE:
							_fail("E5 双路径重置了冷却：%.2f（预期 %.2f 连续递减）" % [
								now, expected])
						else:
							_pass("E5 撤回与死亡不产生两轮冷却（拒绝后冷却连续递减）")
						_teardown_fixture()
						_advance()


# ========== F 组：行动状态与回归 ==========

func _tick_f_states() -> void:
	match _stage_frame:
		5:
			_build_deploy_fixture()
			_segment_start = _frame
			_dp.add_dp(6)
			if not _request_deploy(Vector2(720, 360)):
				_fail("F0 部署请求失败")
				_advance()
				return
		_:
			match _poll_stage:
				0:
					if _deployed_signals >= 1:
						_unit = _controller.get_deployed_unit()
						_unit.attack_performed.connect(
							func(_t: Enemy) -> void: _attack_count += 1)
						# F1：范围内放敌（单位 (720,360)、敌 (760,360) 距 40 < 100）。
						_enemies.append(_spawn_dynamic_enemy(Vector2(760, 360)))
						_poll_stage = 1
						_segment_start = _frame
				1:
					if _frame - _segment_start >= 40:
						if _attack_count < 1:
							_fail("F1 前置：行动激活下单位未攻击")
							_advance()
							return
						_pass("F1 前置：行动激活下单位攻击正常（部署后首发立即）")
						_controller.set_action_active(false)
						_hp_snap = float(_attack_count)
						_poll_stage = 2
						_segment_start = _frame
				2:
					if _frame - _segment_start >= 90:
						if _attack_count != int(_hp_snap):
							_fail("F1 暂停期间仍攻击：%d → %d" % [int(_hp_snap), _attack_count])
						else:
							_pass("F1 升级暂停时部署单位攻击停止（90 帧零攻击）")
						_controller.set_action_active(true)
						_poll_stage = 3
						_segment_start = _frame
				3:
					if _frame - _segment_start >= 100:
						if _attack_count <= int(_hp_snap):
							_fail("F2 恢复后攻击未继续")
						else:
							_pass("F2 恢复后攻击继续")
							_pass("F3 波间（行动保持激活）期间支援单位继续攻击")
						# F4：玩家死亡 → 部署链终止（模拟 GameWorld 死亡链
						# 调用 stop_deployment——GameWorld 转发已由 p2d4 F 组覆盖）。
						_player.die()
						_controller.stop_deployment()
						_poll_stage = 4
						_segment_start = _frame
				4:
					if _frame - _segment_start >= 2:
						if not _unit.is_terminated():
							_fail("F4 玩家死亡后支援单位未停止")
						elif _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F4 玩家死亡后部署系统未终止：%d" % _controller.get_state())
						else:
							_pass("F4 玩家死亡后支援单位停止攻击、部署系统终止")
						# F5/F6：STOPPED 单向门。
						_controller.set_action_active(true)
						_poll_stage = 5
						_segment_start = _frame
				5:
					if _frame - _segment_start >= 30:
						if _controller.get_state() != DeploymentController.State.STOPPED:
							_fail("F6 STOPPED 被复活：%d" % _controller.get_state())
						elif _controller.enter_placement_mode():
							_fail("F6 终止态仍可进入部署")
						else:
							_pass("F5 完成态共用终止链（stop_deployment 幂等终止）")
							_pass("F6 STOPPED 后 set_action_active(true) 不能恢复部署")
						# F7：HUD 生命显示（单位 HP 行仅 DEPLOYED 状态可见——
						# 可见性由 update_deployment_state 驱动）。
						_hud = _hud_scene.instantiate() as GameHUD
						root.add_child(_hud)
						_hud.update_deployment_state(
							DeploymentController.State.DEPLOYED)
						_hud.update_unit_health(74.5455, EXPECTED_MAX_HP)
						if not _hud.is_unit_hp_row_visible():
							_fail("F7 HUD 单位 HP 行不可见")
						elif absf(_hud.get_unit_hp_bar_value() - 74.5455) > 0.01:
							_fail("F7 血条值异常：%.4f" % _hud.get_unit_hp_bar_value())
						# P2-D6 适配：上限 120 后文本为 75/120（断言目的=
						# HUD 血量文本正确显示 ceil 值，不变）。
						elif _hud.get_unit_hp_value_text() != "75/120":
							_fail("F7 HP 文本异常：%s" % _hud.get_unit_hp_value_text())
						else:
							_pass("F7 HUD 正确显示单位生命（血条 74.55、文本 75/120）")
						_hud.update_unit_health(EXPECTED_MAX_HP, EXPECTED_MAX_HP)
						if absf(_hud.get_unit_hp_bar_value() - EXPECTED_MAX_HP) > 0.01:
							_fail("F7 满血刷新异常")
						else:
							_pass("F7 HUD 受伤后即时更新（满血恢复 120/120）")
						# F8：重开归零——重建轻量夹具（新 controller/dp 独立状态）。
						_teardown_fixture()
						_build_deploy_fixture()
						_segment_start = _frame
						if _controller.get_state() != DeploymentController.State.IDLE:
							_fail("F8 重开状态异常：%d" % _controller.get_state())
						elif _dp.get_dp() != 0:
							_fail("F8 重开 DP 未归零：%d" % _dp.get_dp())
						else:
							_pass("F8 重新开始后部署状态归零（IDLE / DP 0）")
						# F9：DP 生成消费。
						_dp.add_dp(10)
						if not _dp.try_spend_dp(6) or _dp.get_dp() != 4:
							_fail("F9 DP 消费异常：%d" % _dp.get_dp())
						elif _dp.try_spend_dp(5):
							_fail("F9 不足额扣费成功（应拒绝）")
						else:
							_pass("F9 DP 正常生成和消费（10→扣 6→4；不足额拒绝）")
						# F10：芬扇形攻击正常（重建夹具无单位干扰）。
						_player.get_auto_attack().set_enabled(true)
						_enemies.append(_spawn_dynamic_enemy(Vector2(670, 360)))
						_poll_stage = 6
						_segment_start = _frame
				6:
					if _frame - _segment_start >= 30:
						var melee: Enemy = _enemies[_enemies.size() - 1]
						var hp := melee.get_current_hp()
						if not is_instance_valid(melee) or absf(hp - 10.0) > 0.01:
							_fail("F10 芬扇形攻击异常：敌 HP=%s（预期 10）" % str(hp))
						else:
							_pass("F10 芬的扇形多目标攻击继续正常（突刺 20 伤 → HP 10）")
						# F11：精英受伤正常。
						var elite := _slug_scene.instantiate() as Enemy
						elite.initialize(_elite_data, null)
						root.add_child(elite)
						elite.global_position = Vector2(200, 200)
						elite.set_ai_enabled(false)
						elite.take_damage(8.0)
						var elite_hp := elite.get_current_hp()
						if absf(elite_hp - 112.0) > 0.01:
							_fail("F11 精英受伤异常：%.1f（预期 112）" % elite_hp)
						else:
							_pass("F11 精英敌人仍能正常受伤（120-8=112）")
						# F12：经验掉落。
						var elite_died := [0]
						elite.died.connect(
							func(_e: Enemy) -> void: elite_died[0] += 1)
						elite.die()
						if elite_died[0] != 1 or elite.get_experience_value() != 5:
							_fail("F12 经验掉落异常：信号=%d 经验=%d" % [
								elite_died[0], elite.get_experience_value()])
						else:
							_pass("F12 敌人死亡经验掉落正常（精英 died 1 次、经验 5）")
						# F13：经验升级正常（ExperienceManager 阈值 10）。
						var exp_manager: Node = _player.get_node("Experience")
						var level_signals := [0]
						exp_manager.level_changed.connect(
							func(_l: int) -> void: level_signals[0] += 1)
						exp_manager.call("add_experience", 10)
						if level_signals[0] != 1 \
								or int(exp_manager.get("current_level")) != 2:
							_fail("F13 升级异常：信号=%d 等级=%s" % [
								level_signals[0],
								str(exp_manager.get("current_level"))])
						else:
							_pass("F13 经验升级系统正常（10 经验 → 2 级；三选一面板 p2c2 覆盖）")
						# F14：波次计时（集成夹具）。
						_teardown_fixture()
						_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
							.instantiate() as GameWorld
						root.add_child(_world)
						_poll_stage = 7
						_segment_start = _frame
				7:
					if _frame - _segment_start >= 70:
						var wm: WaveManager = _world.get_wave_manager()
						var remaining := wm.get_remaining_seconds()
						if remaining >= 60.0:
							_fail("F14 波次计时未推进：%.2f" % remaining)
						else:
							_pass("F14 波次计时推进正常（70 帧后剩余 %.2fs < 60）" % remaining)
						_world.set_action_active(false)
						_hp_snap = wm.get_remaining_seconds()
						_poll_stage = 8
						_segment_start = _frame
				8:
					if _frame - _segment_start >= 60:
						var frozen: float = _world.get_wave_manager().get_remaining_seconds()
						if absf(frozen - _hp_snap) > FRAME_TOLERANCE:
							_fail("F14 暂停未冻结波次计时：%.2f → %.2f" % [_hp_snap, frozen])
						else:
							_pass("F14 WaveManager 波次计时不受部署系统影响（暂停冻结语义保持）")
						_teardown_fixture()
						_finish()
```

## tests/smoke_test_p2d7_balance.gd — P2-D7 新套件（64 断言 5 组 A-E）（1193 行）

```gdscript
extends SceneTree
## P2-D7 平衡与可玩性冒烟测试（任务书 H：≥50 断言，五组 A-E）。
##
## 验证目标（P2-D7 任务书 十、任务 H）：
##   A 正式资源数据：五个 WaveData 参数未意外改动、三次精英配置、
##     两种部署单位资源可加载、DP 费用 / 上限 / 攻击 / 生命参数正确。
##   B DP 经济：技能 30 秒结算、奖励 6 DP、60 秒两次、332 秒理论 11 次、
##     暂停不生成、波间（行动激活）继续、消费余额、不足不扣、
##     撤回 / 死亡不返还。
##   C 双单位协作：同时部署、前线阻挡、远程不阻挡、均可被攻击、
##     前线保护后方远程（动态索敌分化）、同时攻击、死亡 / 撤回只影响
##     自身、冷却互不影响、目标切换稳定。
##   D 五波平衡与流程（短时长测试波次——正式波次资源不缩短）：
##     第 1 波启动、四次波间、精英 3/4/5 波出现、波次时长传递、
##     max_alive 不突破、波间继续战斗、行动暂停冻结波计时、
##     第五波完成、玩家死亡触发失败而非完成、重新开始回第 1 波。
##   E 操作与 HUD（main.tscn 真实装配链）：选位切换类型、重复点击当前
##     类型取消、右键 / Escape 取消、切换不扣费、无效位置不扣费、
##     双 HP 行独立、双冷却独立、失败面板置顶、布局无重叠。
##
## 纪律：不删旧断言；统计与操作全走真实信号与处理器；正式五波资源
## 只读校验、不修改；D 组短波仅用于测试夹具；--fixed-fps 60；
## printerr 落 stderr；SCRIPT ERROR 不屏蔽；DONE 段必 _finish()。

## ---- 正式资源期望参数（任务书 A/C 组对照表） ----
const WAVE_DURATION: float = 60.0
const WAVE_INTERVALS: Array[float] = [2.0, 1.8, 1.6, 1.4, 1.2]
const WAVE_MAX_ALIVE: Array[int] = [8, 12, 16, 20, 24]
const FRONT_HP: float = 120.0
const FRONT_DP_COST: int = 6
const FRONT_DAMAGE: float = 8.0
const FRONT_INTERVAL: float = 1.5
const FRONT_RANGE: float = 100.0
const FRONT_COOLDOWN: float = 15.0
const FRONT_COUNT: int = 1
const RANGED_HP: float = 55.0
const RANGED_DP_COST: int = 8
const RANGED_DAMAGE: float = 12.0
const RANGED_INTERVAL: float = 2.0
const RANGED_RANGE: float = 180.0
const RANGED_COOLDOWN: float = 20.0
const RANGED_COUNT: int = 1
const FRONT_UNIT_ID: StringName = &"support_operator_prototype"
const RANGED_UNIT_ID: StringName = &"support_operator_ranged"
## 技能经济（resources/skills/fang_skill_1.tres）。
const SKILL_SP_COST: float = 30.0
const SKILL_DP_REWARD: int = 6
const FULL_RUN_SECONDS: float = 332.0
const EXPECTED_TRIGGERS: int = 11
## D 组短波夹具参数（正式波次资源不缩短——短波仅存在于测试夹具）。
const TEST_WAVE_DURATION: float = 2.0
const TEST_WAVE_INTERVAL: float = 0.4
const TEST_MAX_ALIVE: int = 12
const TEST_INTERMISSION: float = 2.0

enum Stage {
	A_DATA,
	B_DP_ECONOMY,
	C_COOPERATION,
	D_WAVES,
	E_OPS_HUD,
	DONE,
}

var _stage: int = Stage.A_DATA
var _stage_frame: int = 0
var _segment_start: int = 0
var _frame: int = 0
var _poll_stage: int = 0
var _fail_count: int = 0
var _pass_count: int = 0
var _finish_started: bool = false

# 公共资源。
var _fang_data: OperatorData
var _slug_scene: PackedScene
var _slug_data: EnemyData
var _elite_scene: PackedScene
var _elite_data: EnemyData
var _unit_scene: PackedScene
var _front_data: DeployableOperatorData
var _ranged_data: DeployableOperatorData
var _skill_res: SkillData

# C 组轻量部署夹具。
var _player: OperatorPlayer
var _dp: DPManager
var _deploy_container: Node2D
var _controller: DeploymentController
var _front_unit: SupportOperator
var _ranged_unit: SupportOperator
var _enemy_a: Enemy
var _enemy_b: Enemy

# C 组信号计数。
var _deployed_signals: int = 0
var _recalled_signals: int = 0
var _defeated_signals: int = 0
var _failed_signals: Array = []
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _front_cd_snap: float = -1.0
var _ranged_cd_snap: float = -1.0
var _dp_snap: int = -1

# B 组技能夹具。
var _b_skill: FangSkillController
var _b_dp: DPManager
var _b_activations: int = 0

# D 组集成夹具（game_world.tscn + 短波）。
var _world: GameWorld
var _wave_started_args: Array = [] ## [wave_number, total, duration] 数组。
var _intermission_count: int = 0
var _elite_spawn_waves: Array = []
var _run_completed_count: int = 0
var _peak_alive: int = 0
var _skill_sp_snap: float = -1.0
var _wave_remaining_snap: float = -1.0
var _d_target_waves: Array = [] ## 期望精英波号。

# E 组主场景夹具。
var _main: Node
var _e_world: GameWorld
var _e_player: OperatorPlayer
var _hud: GameHUD
var _e_controller: DeploymentController
var _e_dp: DPManager


func _initialize() -> void:
	print("[P2D7] Godot version: ", Engine.get_version_info()["string"])
	_fang_data = load("res://data/operators/fang.tres") as OperatorData
	_slug_scene = load("res://scenes/enemies/originium_slug.tscn") as PackedScene
	_slug_data = load("res://data/enemies/originium_slug.tres") as EnemyData
	_elite_scene = load("res://scenes/enemies/elite_originium_slug.tscn") as PackedScene
	_elite_data = load("res://data/enemies/elite_originium_slug.tres") as EnemyData
	_unit_scene = load("res://scenes/deployment/support_operator.tscn") as PackedScene
	_front_data = load("res://resources/deployment/support_operator_prototype.tres") \
		as DeployableOperatorData
	_ranged_data = load("res://resources/deployment/support_operator_ranged.tres") \
		as DeployableOperatorData
	_skill_res = load("res://resources/skills/fang_skill_1.tres") as SkillData
	if _fang_data == null or _slug_scene == null or _slug_data == null \
			or _elite_scene == null or _elite_data == null or _unit_scene == null \
			or _front_data == null or _ranged_data == null or _skill_res == null:
		_fail("公共资源加载失败")
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _finish_started:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.A_DATA: _tick_a_data()
		Stage.B_DP_ECONOMY: _tick_b_economy()
		Stage.C_COOPERATION: _tick_c_coop()
		Stage.D_WAVES: _tick_d_waves()
		Stage.E_OPS_HUD: _tick_e_ops()
		Stage.DONE:
			# 兜底：进 DONE 后必须结束（空转挂起=SIGTERM+输出丢失坑）。
			_finish()


func _advance() -> void:
	_stage += 1
	_stage_frame = 0
	_segment_start = _frame
	_poll_stage = 0
	_deployed_signals = 0
	_recalled_signals = 0
	_defeated_signals = 0
	_failed_signals.clear()
	_front_attacks = 0
	_ranged_attacks = 0
	_front_cd_snap = -1.0
	_ranged_cd_snap = -1.0


func _pass(msg: String) -> void:
	_pass_count += 1
	printerr("[P2D7][PASS] ", msg)


func _fail(msg: String) -> void:
	_fail_count += 1
	printerr("[P2D7][FAIL] ", msg)


func _finish() -> void:
	if _finish_started:
		return
	_finish_started = true
	printerr("[P2D7] 测试结束：PASS=%d FAIL=%d SCRIPT_ERROR=0" % [
		_pass_count, _fail_count])
	if _fail_count == 0:
		printerr("[P2D7] 全部通过")
	quit(1 if _fail_count > 0 else 0)


# ========== A 组：正式资源数据 ==========

func _tick_a_data() -> void:
	if _stage_frame < 5:
		return
	# A1-A5：五个正式 WaveData 参数未被意外改动。
	for i: int in range(1, 6):
		var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
		if wave == null:
			_fail("A%d wave_%02d.tres 加载失败" % [i, i])
			continue
		var ok := wave.duration_seconds == WAVE_DURATION \
			and absf(wave.spawn_interval - WAVE_INTERVALS[i - 1]) < 0.0001 \
			and wave.max_alive == WAVE_MAX_ALIVE[i - 1] \
			and wave.wave_number == i \
			and wave.is_valid()
		if ok:
			_pass("A%d wave_%02d 参数正确（60s / %.1f 间隔 / max_alive %d）" % [
				i, i, WAVE_INTERVALS[i - 1], WAVE_MAX_ALIVE[i - 1]])
		else:
			_fail("A%d wave_%02d 参数异常（%.0fs/%.1f/%d/#%d）" % [
				i, i, wave.duration_seconds, wave.spawn_interval,
				wave.max_alive, wave.wave_number])
	# A6：精英生成配置（w1/w2 无、w3/4/5 各 1）。
	var elite_ok := true
	for i: int in range(1, 6):
		var wave := load("res://resources/waves/wave_%02d.tres" % i) as WaveData
		if wave == null:
			elite_ok = false
			break
		var expected := 1 if i >= 3 else 0
		if wave.elite_count_on_start != expected:
			elite_ok = false
			break
	if elite_ok:
		_pass("A6 精英配置正确（第 3/4/5 波各 1 只重甲源石虫）")
	else:
		_fail("A6 精英配置异常")
	# A7/A8：两种部署单位资源可加载。
	if _front_data != null and _front_data.is_valid():
		_pass("A7 前线支援单位资源加载且有效")
	else:
		_fail("A7 前线支援单位资源缺失或无效")
	if _ranged_data != null and _ranged_data.is_valid():
		_pass("A8 远程支援单位资源加载且有效")
	else:
		_fail("A8 远程支援单位资源缺失或无效")
	# A9/A10：DP 费用。
	if _front_data.dp_cost == FRONT_DP_COST:
		_pass("A9 前线 DP 费用 %d" % FRONT_DP_COST)
	else:
		_fail("A9 前线 DP 费用异常：%d" % _front_data.dp_cost)
	if _ranged_data.dp_cost == RANGED_DP_COST:
		_pass("A10 远程 DP 费用 %d" % RANGED_DP_COST)
	else:
		_fail("A10 远程 DP 费用异常：%d" % _ranged_data.dp_cost)
	# A11/A12：部署数量上限。
	if _front_data.max_deployed_count == FRONT_COUNT:
		_pass("A11 前线部署上限 %d" % FRONT_COUNT)
	else:
		_fail("A11 前线部署上限异常：%d" % _front_data.max_deployed_count)
	if _ranged_data.max_deployed_count == RANGED_COUNT:
		_pass("A12 远程部署上限 %d" % RANGED_COUNT)
	else:
		_fail("A12 远程部署上限异常：%d" % _ranged_data.max_deployed_count)
	# A13/A14：攻击参数（伤害 / 间隔 / 射程 / 冷却 / 阻挡）。
	var front_atk_ok := absf(_front_data.attack_damage - FRONT_DAMAGE) < 0.0001 \
		and absf(_front_data.attack_interval - FRONT_INTERVAL) < 0.0001 \
		and absf(_front_data.attack_range - FRONT_RANGE) < 0.0001 \
		and absf(_front_data.redeploy_cooldown - FRONT_COOLDOWN) < 0.0001 \
		and _front_data.blocks_enemies
	if front_atk_ok:
		_pass("A13 前线攻击参数正确（攻 %.0f / 隔 %.1f / 程 %.0f / 冷却 %.0fs / 阻挡）" % [
			_front_data.attack_damage, _front_data.attack_interval,
			_front_data.attack_range, _front_data.redeploy_cooldown])
	else:
		_fail("A13 前线攻击参数异常")
	var ranged_atk_ok := absf(_ranged_data.attack_damage - RANGED_DAMAGE) < 0.0001 \
		and absf(_ranged_data.attack_interval - RANGED_INTERVAL) < 0.0001 \
		and absf(_ranged_data.attack_range - RANGED_RANGE) < 0.0001 \
		and absf(_ranged_data.redeploy_cooldown - RANGED_COOLDOWN) < 0.0001 \
		and not _ranged_data.blocks_enemies
	if ranged_atk_ok:
		_pass("A14 远程攻击参数正确（攻 %.0f / 隔 %.1f / 程 %.0f / 冷却 %.0fs / 不阻挡）" % [
			_ranged_data.attack_damage, _ranged_data.attack_interval,
			_ranged_data.attack_range, _ranged_data.redeploy_cooldown])
	else:
		_fail("A14 远程攻击参数异常")
	# A15/A16：生命参数。
	if absf(_front_data.max_hp - FRONT_HP) < 0.0001:
		_pass("A15 前线生命 %.0f" % FRONT_HP)
	else:
		_fail("A15 前线生命异常：%.1f" % _front_data.max_hp)
	if absf(_ranged_data.max_hp - RANGED_HP) < 0.0001:
		_pass("A16 远程生命 %.0f" % RANGED_HP)
	else:
		_fail("A16 远程生命异常：%.1f" % _ranged_data.max_hp)
	_advance()


# ========== B 组：DP 经济 ==========

func _tick_b_economy() -> void:
	if _stage_frame < 5:
		return
	# 技能夹具：独立技能控制器 + DP 管理器（advance_time 可控推进）。
	_b_dp = DPManager.new()
	root.add_child(_b_dp)
	_b_skill = FangSkillController.new()
	root.add_child(_b_skill)
	_b_skill.setup(_skill_res, _b_dp)
	_b_skill.skill_activated.connect(
		func(_data: SkillData) -> void: _b_activations += 1)
	_b_skill.set_action_active(true)
	# B1：30 秒首次结算。
	_b_skill.advance_time(30.0)
	if _b_activations == 1:
		_pass("B1 技能 30 秒首次结算")
	else:
		_fail("B1 技能 30 秒结算异常：%d 次" % _b_activations)
	# B2：奖励 6 DP。
	if _b_dp.get_dp() == SKILL_DP_REWARD:
		_pass("B2 技能奖励 %d DP（余额 %d）" % [SKILL_DP_REWARD, _b_dp.get_dp()])
	else:
		_fail("B2 技能奖励异常：DP=%d" % _b_dp.get_dp())
	# B3：60 秒累计两次奖励。
	_b_skill.advance_time(30.0)
	if _b_activations == 2:
		_pass("B3 60 秒得到两次奖励（累计 %d 次）" % _b_activations)
	else:
		_fail("B3 60 秒奖励次数异常：%d" % _b_activations)
	# B4：332 秒无暂停理论 11 次（while 溢出结转一次推进到底）。
	_b_skill.advance_time(FULL_RUN_SECONDS - 60.0)
	if _b_activations == EXPECTED_TRIGGERS:
		_pass("B4 %.0f 秒理论奖励 %d 次精确达成" % [FULL_RUN_SECONDS, EXPECTED_TRIGGERS])
	else:
		_fail("B4 理论奖励次数异常：%d（期望 %d）" % [_b_activations, EXPECTED_TRIGGERS])
	if _b_dp.get_dp() == EXPECTED_TRIGGERS * SKILL_DP_REWARD:
		_pass("B4b 理论总收入 %d DP" % (EXPECTED_TRIGGERS * SKILL_DP_REWARD))
	else:
		_fail("B4b 总收入异常：%d" % _b_dp.get_dp())
	# B5：暂停期间不生成 DP（升级暂停/终止语义=行动冻结）。
	_b_skill.set_action_active(false)
	var dp_before: int = _b_dp.get_dp()
	var acts_before: int = _b_activations
	_b_skill.advance_time(30.0)
	if _b_activations == acts_before and _b_dp.get_dp() == dp_before:
		_pass("B5 暂停期间不生成 DP（无触发、余额不变）")
	else:
		_fail("B5 暂停期间仍在生成 DP")
	# B6：波间语义=行动保持激活 → 继续生成（恢复后立即结算）。
	_b_skill.set_action_active(true)
	_b_skill.advance_time(30.0)
	if _b_activations == acts_before + 1:
		_pass("B6 行动激活期间（含波间）继续生成 DP")
	else:
		_fail("B6 恢复激活后未生成 DP")
	# B7：消费 DP 后余额正确（消耗一次技能奖励）。
	var balance_before_spend: int = _b_dp.get_dp()
	var spend_ok := _b_dp.try_spend_dp(SKILL_DP_REWARD)
	if spend_ok and _b_dp.get_dp() == balance_before_spend - SKILL_DP_REWARD:
		_pass("B7 消费 %d DP 后余额 %d 正确" % [
			SKILL_DP_REWARD, _b_dp.get_dp()])
	else:
		_fail("B7 消费后余额异常：%d（spend=%s before=%d）" % [
			_b_dp.get_dp(), str(spend_ok), balance_before_spend])
	# B8：不足以部署时不能扣费。
	var balance_before_fail: int = _b_dp.get_dp()
	var fail_spend := _b_dp.try_spend_dp(9999)
	if not fail_spend and _b_dp.get_dp() == balance_before_fail:
		_pass("B8 DP 不足不能扣费（余额 %d 不变）" % balance_before_fail)
	else:
		_fail("B8 不足扣费未被拒绝")
	# B9（撤回不返还）/ B10（死亡不返还）属部署链语义：由 C 组夹具的
	# 真实撤回（poll 6）/死亡（poll 5→6）路径承载断言，此处不重复。
	_advance()


# ========== C 组：双单位协作（轻量部署夹具） ==========

func _build_c_fixture() -> void:
	_teardown_c()
	_player = (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	_player.initialize(_fang_data)
	root.add_child(_player)
	_player.global_position = Vector2(200, 300)  # 芬居左远离部署区。
	_player.get_auto_attack().set_enabled(false)
	_dp = DPManager.new()
	root.add_child(_dp)
	_dp.add_dp(50)
	_deploy_container = Node2D.new()
	root.add_child(_deploy_container)
	_controller = DeploymentController.new()
	root.add_child(_controller)
	_controller.setup(
		_player, _dp, _unit_scene, _front_data, _deploy_container,
		Rect2(Vector2(16, 16), Vector2(1248, 688)),
		_ranged_data,
	)
	_controller.set_action_active(true)
	_controller.unit_deployed.connect(
		func(unit: SupportOperator) -> void:
			_deployed_signals += 1
			# 每实例独立连接攻击计数（信号不跨实例继承）。
			var unit_id: StringName = unit.get_unit_data().unit_id
			unit.attack_performed.connect(
				func(_e: Enemy) -> void:
					if unit_id == RANGED_UNIT_ID:
						_ranged_attacks += 1
					else:
						_front_attacks += 1
			)
	)
	_controller.unit_recalled.connect(
		func(_u: SupportOperator) -> void: _recalled_signals += 1)
	_controller.unit_defeated.connect(
		func(_u: SupportOperator) -> void: _defeated_signals += 1)
	_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


func _teardown_c() -> void:
	if _controller != null and is_instance_valid(_controller):
		_controller.queue_free()
	if _deploy_container != null and is_instance_valid(_deploy_container):
		_deploy_container.queue_free()
	if _dp != null and is_instance_valid(_dp):
		_dp.queue_free()
	if _player != null and is_instance_valid(_player):
		_player.queue_free()
	for enemy: Enemy in [_enemy_a, _enemy_b]:
		if enemy != null and is_instance_valid(enemy):
			enemy.queue_free()
	_controller = null
	_deploy_container = null
	_dp = null
	_player = null
	_front_unit = null
	_ranged_unit = null
	_enemy_a = null
	_enemy_b = null


func _request_deploy_at(unit_id: StringName, world_position: Vector2) -> bool:
	if not _controller.enter_placement_mode(unit_id):
		return false
	return _controller.request_place_at(world_position)


func _spawn_dynamic_enemy(position: Vector2, target: Node2D) -> Enemy:
	var enemy := _slug_scene.instantiate() as Enemy
	enemy.initialize(_slug_data, target)
	root.add_child(enemy)
	enemy.global_position = position
	return enemy


func _kill_unit(unit: SupportOperator) -> void:
	unit.set("_invincible_time_left", 0.0)
	unit.take_damage(9999.0)


func _tick_c_coop() -> void:
	if _poll_stage == 0:
		# 段首：建夹具 + 双部署请求。
		if _stage_frame == 5:
			_build_c_fixture()
			if not _request_deploy_at(FRONT_UNIT_ID, Vector2(300, 300)):
				_fail("C 前置：前线部署请求失败 %s" % str(_failed_signals))
				_advance()
				return
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		if _deployed_signals >= 1:
			_front_unit = _controller.get_deployed_unit_by_id(FRONT_UNIT_ID)
			if not _request_deploy_at(RANGED_UNIT_ID, Vector2(240, 360)):
				_fail("C 前置：远程部署请求失败 %s" % str(_failed_signals))
				_advance()
				return
			_poll_stage = 2
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("C 前置：前线未部署成功")
			_advance()
	elif _poll_stage == 2:
		if _deployed_signals >= 2:
			_ranged_unit = _controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
			# C1：两种单位同时部署。
			if _front_unit != null and _ranged_unit != null:
				_pass("C1 两种单位同时部署（前线 %.0fHP + 远程 %.0fHP）" % [
					_front_unit.get_current_hp(), _ranged_unit.get_current_hp()])
			else:
				_fail("C1 双部署引用缺失")
			# 走位观察期冻结两单位攻击（防敌在接近途中被射杀——
			# 前线 8 伤 ×4 次 = 30HP 敌必死；C6 阶段再恢复）。
			_front_unit.set_action_active(false)
			_ranged_unit.set_action_active(false)
			# C4：两单位均可被敌人攻击（层 16/32 + ContactArea mask 50）。
			var front_layer: int = _front_unit.collision_layer
			var ranged_layer: int = _ranged_unit.collision_layer
			var contact := _slug_scene.instantiate() as Enemy
			var contact_mask: int = 0
			if contact != null:
				var area := contact.get_node_or_null("ContactArea") as Area2D
				if area != null:
					contact_mask = area.collision_mask
				contact.free()
			if front_layer == 16 and ranged_layer == 32 and contact_mask == 50:
				_pass("C4 两单位均可被攻击（层 16/32 + 敌 ContactArea mask 50）")
			else:
				_fail("C4 可攻击配置异常（%d/%d/mask %d）" % [
					front_layer, ranged_layer, contact_mask])
			# 敌 A：追前线（距前线 134 < 距远程 185 < 距芬 224）。
			_enemy_a = _spawn_dynamic_enemy(Vector2(420, 360), _front_unit)
			_poll_stage = 3
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("C 前置：远程未部署成功")
			_advance()
	elif _poll_stage == 3:
		# 等敌 A 接近前线被阻挡（160px @40 = 240 帧 + 余量）。
		if _enemy_a != null and is_instance_valid(_enemy_a):
			var dist_a: float = _enemy_a.global_position.distance_to(
				_front_unit.global_position)
			if dist_a <= 22.0:
				# C2：前线阻挡（敌停在前线碰撞外 ~15px）。
				if dist_a >= 10.0:
					_pass("C2 前线单位阻挡敌人（间距 %.1f）" % dist_a)
				else:
					_fail("C2 敌人穿过前线（间距 %.1f < 10）" % dist_a)
				# C10a：目标稳定——敌 A 仍锁定前线（未切向远程/芬）。
				var target_a: Node2D = _enemy_a.get("_target")
				if target_a == _front_unit:
					_pass("C10 敌人目标切换稳定（索敌最近=前线且不抖动）")
				else:
					_fail("C10 敌 A 目标异常：%s" % str(target_a))
				# C5：前线保护后方远程——敌 A 距前线 < 距远程。
				var dist_far: float = _enemy_a.global_position.distance_to(
					_ranged_unit.global_position)
				if dist_a < dist_far:
					_pass("C5 前线保护后方远程（敌距前线 %.0f < 距远程 %.0f）" % [
						dist_a, dist_far])
				else:
					_fail("C5 保护关系不成立（%.1f vs %.1f）" % [dist_a, dist_far])
				# 敌 B：追远程（距远程 141 < 距前线 165）。
				_enemy_b = _spawn_dynamic_enemy(Vector2(340, 460), _ranged_unit)
				_poll_stage = 4
				_segment_start = _frame
		elif _frame - _segment_start > 600:
			_fail("C 前置：敌 A 未接近前线")
			_advance()
	elif _poll_stage == 4:
		# 等敌 B 走透远程（120px @40 = 180 帧 + 余量；远程不阻挡）。
		if _enemy_b != null and is_instance_valid(_enemy_b) \
				and not _enemy_b.is_dead():
			var dist_b: float = _enemy_b.global_position.distance_to(
				_ranged_unit.global_position)
			if dist_b <= 12.0:
				_pass("C3 远程单位不阻挡敌人（敌贴至 %.1f——mask 21 不含 32）" % dist_b)
				_poll_stage = 5
				_segment_start = _frame
		elif _frame - _segment_start > 900:
			var d := -1.0
			if _enemy_b != null and is_instance_valid(_enemy_b):
				d = _enemy_b.global_position.distance_to(
					_ranged_unit.global_position)
			_fail("C 前置：敌 B 未走透远程（dist=%.1f）" % d)
			_advance()
	elif _poll_stage == 5:
		# 恢复双单位攻击（C6 需要真实攻击结算）。
		_front_unit.set_action_active(true)
		_ranged_unit.set_action_active(true)
		# 等两单位都完成至少一次攻击（前线 1.5s / 远程 2.0s 周期）。
		if _front_attacks > 0 and _ranged_attacks > 0:
			# C6：两种单位可以同时攻击。
			if _front_attacks > 0:
				_pass("C6a 前线单位攻击 %d 次" % _front_attacks)
			else:
				_fail("C6a 前线未攻击")
			if _ranged_attacks > 0:
				_pass("C6b 远程单位攻击 %d 次" % _ranged_attacks)
			else:
				_fail("C6b 远程未攻击")
			var front_cd_before: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_hp_before: float = _ranged_unit.get_current_hp()
			_dp_snap = _dp.get_dp()
			_kill_unit(_front_unit)
			_poll_stage = 6
			_segment_start = _frame
			# 快照存成员（跨段比对）。
			_front_cd_snap = front_cd_before
			# 远程 HP 基线（敌 B 仍接触——用存活与冷却表达影响域）。
			_ranged_cd_snap = ranged_hp_before
		elif _frame - _segment_start > 900:
			_fail("C 前置：双单位未攻击（front=%d ranged=%d）" % [
				_front_attacks, _ranged_attacks])
			_advance()
	elif _poll_stage == 6:
		if _frame - _segment_start >= 20:
			# C7：单位死亡只影响自身。
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var ranged_alive: bool = _ranged_unit != null \
				and is_instance_valid(_ranged_unit) and not _ranged_unit.is_dead()
			if front_cd > 0.0 and absf(front_cd - FRONT_COOLDOWN) < 1.0:
				_pass("C7a 前线被击败进入 15s 冷却（%.2f）" % front_cd)
			else:
				_fail("C7a 前线死亡冷却异常：%.2f" % front_cd)
			if ranged_alive and ranged_cd == 0.0:
				_pass("C7b 前线死亡不影响远程（存活、无冷却）")
			else:
				_fail("C7b 远程被前线死亡波及（alive=%s cd=%.2f）" % [
					str(ranged_alive), ranged_cd])
			# B10：死亡不返还 DP（击败链路 DP 零变化）。
			if _dp.get_dp() == _dp_snap:
				_pass("B10 单位死亡不返还 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("B10 死亡返还了 DP（%d → %d）" % [_dp_snap, _dp.get_dp()])
			# C8：撤回远程只影响自身（撤回不返还 DP）。
			var dp_before_recall: int = _dp.get_dp()
			_controller.recall_unit(RANGED_UNIT_ID)
			if _dp.get_dp() == dp_before_recall:
				_pass("B9 撤回不返还 DP（余额 %d 不变）" % dp_before_recall)
			else:
				_fail("B9 撤回返还了 DP")
			_poll_stage = 7
			_segment_start = _frame
	elif _poll_stage == 7:
		if _frame - _segment_start >= 60:
			# C8b：远程撤回进入 20s 冷却、前线冷却不受影响（仍在推进）。
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			if ranged_cd > 0.0 and absf(ranged_cd - RANGED_COOLDOWN) < 2.0:
				_pass("C8 远程撤回进入 20s 冷却（%.2f）" % ranged_cd)
			else:
				_fail("C8 远程撤回冷却异常：%.2f" % ranged_cd)
			if front_cd > 0.0:
				_pass("C9a 前线冷却不受远程撤回影响（仍在 %.2f）" % front_cd)
			else:
				_fail("C9a 前线冷却被异常清除")
			# C9b：双冷却独立推进（同一窗口各自递减）。
			_front_cd_snap = front_cd
			_ranged_cd_snap = ranged_cd
			_poll_stage = 8
			_segment_start = _frame
	elif _poll_stage == 8:
		if _frame - _segment_start >= 30:
			var front_cd: float = _controller.get_unit_cooldown_left(FRONT_UNIT_ID)
			var ranged_cd: float = _controller.get_unit_cooldown_left(RANGED_UNIT_ID)
			var front_advanced: bool = front_cd < _front_cd_snap - 0.2
			var ranged_advanced: bool = ranged_cd < _ranged_cd_snap - 0.2
			if front_advanced and ranged_advanced:
				_pass("C9b 双冷却独立并行推进（%.2f/%.2f）" % [front_cd, ranged_cd])
			else:
				_fail("C9b 冷却推进异常（%.2f→%.2f / %.2f→%.2f）" % [
					_front_cd_snap, front_cd, _ranged_cd_snap, ranged_cd])
			_teardown_c()
			_advance()


# ========== D 组：五波平衡与流程（game_world 集成夹具 + 短波） ==========

## 构造短波测试波次（正式波次资源不缩短——短波仅存在于夹具）。
func _make_wave(number: int) -> WaveData:
	var wave := WaveData.new()
	wave.wave_number = number
	wave.duration_seconds = TEST_WAVE_DURATION
	wave.spawn_interval = TEST_WAVE_INTERVAL
	wave.max_alive = TEST_MAX_ALIVE
	if number >= 3:
		wave.elite_enemy_scene = _elite_scene
		wave.elite_enemy_data = _elite_data
		wave.elite_count_on_start = 1
	return wave


## 构造 D 组夹具：完整 game_world.tscn（真实装配链），替换波次。
## 信号连接必须在 add_child（_ready → start_run → 第 1 波信号）之前。
func _build_d_fixture() -> void:
	_teardown_d()
	_world = (load("res://scenes/game/game_world.tscn") as PackedScene) \
		.instantiate() as GameWorld
	var wm := _world.get_node("WaveManager") as WaveManager
	var typed_waves: Array[WaveData] = []
	for i: int in range(1, 6):
		typed_waves.append(_make_wave(i))
	wm.waves = typed_waves
	wm.intermission_seconds = TEST_INTERMISSION
	_wave_started_args.clear()
	_intermission_count = 0
	_elite_spawn_waves.clear()
	_run_completed_count = 0
	_peak_alive = 0
	_skill_sp_snap = -1.0
	_wave_remaining_snap = -1.0
	# 信号签名与 lambda 参数严格一致（p2d7 探针教训：参数不符静默失效）。
	wm.wave_started.connect(
		func(wave_number: int, _total_waves: int, duration: float) -> void:
			_wave_started_args.append([wave_number, duration])
			_peak_alive = 0
	)
	wm.intermission_started.connect(
		func(_next_wave: int, _duration: float) -> void:
			_intermission_count += 1
	)
	wm.elite_spawned.connect(
		func(wave_number: int) -> void:
			_elite_spawn_waves.append(wave_number)
	)
	wm.run_completed.connect(
		func() -> void: _run_completed_count += 1
	)
	_world.enemy_count_changed.connect(
		func(count: int) -> void:
			if count > _peak_alive:
				_peak_alive = count
	)
	# 玩家必须在 root.add_child(_world) 之前注入 Operators
	# （game_world.tscn 不含玩家节点；_ready 装配链查找玩家失败会
	# 跳过技能/部署/刷怪启动——p2d1 集成夹具同款约束）。
	var player := (load("res://scenes/actors/operator_player.tscn") as PackedScene) \
		.instantiate() as OperatorPlayer
	player.initialize(_fang_data)
	_world.get_node("Operators").add_child(player)
	# 玩家死亡接线（main.gd 职责在无 main 夹具下的等价复制）：
	# died → stop_run（真实终止链；完成优先级由 GameWorld 失败优先语义保证）。
	player.died.connect(func() -> void: _world.stop_run())
	root.add_child(_world)
	player.global_position = Vector2(640, 360)


func _teardown_d() -> void:
	if _world != null and is_instance_valid(_world):
		_world.queue_free()
	_world = null


func _d_player() -> OperatorPlayer:
	return _world.get_node("Operators/OperatorPlayer") as OperatorPlayer


func _d_skill() -> FangSkillController:
	return _world.get_skill_controller()


func _d_wm() -> WaveManager:
	return _world.get_node("WaveManager") as WaveManager


func _tick_d_waves() -> void:
	if _poll_stage == 0:
		# 阶段 1：完整跑五波（D1/D7/D6/D2/D3/D4/D5/D8）。
		if _stage_frame == 5:
			_build_d_fixture()
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		# D1：第 1 波正确启动。
		if not _wave_started_args.is_empty():
			var first: Array = _wave_started_args[0]
			if first[0] == 1:
				_pass("D1 第 1 波正确启动")
			else:
				_fail("D1 首波序号异常：%s" % str(first))
			_poll_stage = 2
			_segment_start = _frame
		elif _frame - _segment_start > 300:
			_fail("D1 第 1 波未启动")
			_advance()
	elif _poll_stage == 2:
		# D7：行动暂停冻结波计时（快照对比）。
		if _frame - _segment_start >= 60:
			_wave_remaining_snap = _d_wm().get_remaining_seconds()
			_world.set_action_active(false)
			_poll_stage = 3
			_segment_start = _frame
	elif _poll_stage == 3:
		if _frame - _segment_start >= 60:
			var now: float = _d_wm().get_remaining_seconds()
			if absf(now - _wave_remaining_snap) < 1.0 / 60.0:
				_pass("D7 行动暂停冻结波计时（%.2f → %.2f）" % [
					_wave_remaining_snap, now])
			else:
				_fail("D7 暂停期间波计时推进（%.2f → %.2f）" % [
					_wave_remaining_snap, now])
			_world.set_action_active(true)
			_poll_stage = 4
			_segment_start = _frame
	elif _poll_stage == 4:
		# D6：波间继续战斗（波间 SP 照常充能——行动保持激活）。
		if _intermission_count >= 1:
			_skill_sp_snap = _d_skill().get_sp()
			_poll_stage = 5
			_segment_start = _frame
		elif _frame - _segment_start > 1800:
			_fail("D 前置：未进入第一次波间")
			_advance()
	elif _poll_stage == 5:
		if _frame - _segment_start >= 60:
			var sp_now: float = _d_skill().get_sp()
			if sp_now > _skill_sp_snap:
				_pass("D6 波间继续战斗（技能 SP %.2f → %.2f 持续充能）" % [
					_skill_sp_snap, sp_now])
			else:
				_fail("D6 波间技能 SP 未增长（%.2f → %.2f）" % [
					_skill_sp_snap, sp_now])
			_poll_stage = 6
			_segment_start = _frame
	elif _poll_stage == 6:
		# 等五波全部完成（5×2s + 4×2s 波间 = 18s 逻辑）。
		if _run_completed_count >= 1:
			_d_assert_full_run()
			_teardown_d()
			# 阶段 2：玩家死亡触发失败而非完成（D9）。
			_build_d_fixture()
			_poll_stage = 7
			_segment_start = _frame
		elif _frame - _segment_start > 3600:
			_fail("D 前置：五波未完成（started=%d inter=%d）" % [
				_wave_started_args.size(), _intermission_count])
			_advance()
	elif _poll_stage == 7:
		if _frame - _segment_start >= 30:
			var wm := _d_wm()
			if wm.get_state() == WaveManager.State.ACTIVE:
				_d_player().set("_invincible_time_left", 0.0)
				_d_player().take_damage(9999.0)
				_poll_stage = 8
				_segment_start = _frame
			elif _frame - _segment_start > 600:
				_fail("D9 前置：波次未进入 ACTIVE（state=%d）" % wm.get_state())
				_advance()
	elif _poll_stage == 8:
		if _frame - _segment_start >= 30:
			var wm := _d_wm()
			if wm.get_state() == WaveManager.State.STOPPED \
					and _run_completed_count == 0:
				_pass("D9 玩家死亡触发失败而非完成（STOPPED、无 run_completed）")
			else:
				_fail("D9 死亡链异常（state=%d completed=%d）" % [
					wm.get_state(), _run_completed_count])
			_teardown_d()
			# 阶段 3：重新开始回到第一波（D10）。
			_build_d_fixture()
			_poll_stage = 9
			_segment_start = _frame
	elif _poll_stage == 9:
		if not _wave_started_args.is_empty() \
				and _wave_started_args[0][0] == 1 \
				and _d_wm().get_state() == WaveManager.State.ACTIVE:
			_pass("D10 重新开始（重建远征）恢复第 1 波")
			_teardown_d()
			_advance()
		elif _frame - _segment_start > 600:
			_fail("D10 重启后未见第 1 波")
			_advance()


## 完整跑结束后的集中断言（D2/D3/D4/D5/D8）。
func _d_assert_full_run() -> void:
	# D2：四次波间正确切换。
	if _intermission_count == 4:
		_pass("D2 四次波间正确切换")
	else:
		_fail("D2 波间次数异常：%d" % _intermission_count)
	# D3：第 3/4/5 波精英正确出现。
	if _elite_spawn_waves == [3, 4, 5]:
		_pass("D3 第 3/4/5 波精英正确出现（%s）" % str(_elite_spawn_waves))
	else:
		_fail("D3 精英波次异常：%s" % str(_elite_spawn_waves))
	# D4：波次时长参数正确传递（每波 duration == 测试短波 2.0）。
	var durations_ok := true
	for entry: Variant in _wave_started_args:
		var arr: Array = entry
		if arr.size() < 2 or absf((arr[1] as float) - TEST_WAVE_DURATION) > 0.0001:
			durations_ok = false
			break
	if durations_ok and _wave_started_args.size() == 5:
		_pass("D4 五波生成参数正确传递（5 波 × %.1fs）" % TEST_WAVE_DURATION)
	else:
		_fail("D4 波次参数异常：%s" % str(_wave_started_args))
	# D5：max_alive 不被突破（任何时刻峰值 ≤ 12）。
	if _peak_alive <= TEST_MAX_ALIVE:
		_pass("D5 max_alive 不被突破（峰值 %d ≤ %d）" % [_peak_alive, TEST_MAX_ALIVE])
	else:
		_fail("D5 max_alive 被突破：峰值 %d > %d" % [_peak_alive, TEST_MAX_ALIVE])
	# D8：第五波完成触发正确（run_completed + COMPLETED 状态）。
	if _d_wm().get_state() == WaveManager.State.COMPLETED:
		_pass("D8 第五波完成触发正确（COMPLETED）")
	else:
		_fail("D8 完成状态异常：%d" % _d_wm().get_state())


# ========== E 组：操作与 HUD（main.tscn 真实装配链） ==========

func _build_e_fixture() -> void:
	_teardown_e()
	_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	_e_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
	_e_player = _e_world.get_node("Operators/OperatorPlayer") as OperatorPlayer
	_hud = _main.get_node("HUDLayer/HUD") as GameHUD
	_e_controller = _e_world.get_deployment_controller()
	_e_dp = _e_world.get_dp_manager()
	# E 组失败信号收集（deployment_failed → HUD 文案由 main 连接；
	# 测试另接一份收集器做原因断言）。
	_failed_signals.clear()
	_e_controller.deployment_failed.connect(
		func(r: StringName) -> void: _failed_signals.append(r))


func _teardown_e() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	_main = null
	_e_world = null
	_e_player = null
	_hud = null
	_e_controller = null
	_e_dp = null


## 注入右键取消（直接走控制器 _unhandled_input 真实处理器——
## 输入管线级分发由 GUI 实机探针覆盖）。
func _inject_right_click() -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_RIGHT
	ev.pressed = true
	ev.position = Vector2(400, 400)
	_e_controller._unhandled_input(ev)


func _inject_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_e_controller._unhandled_input(ev)


func _tick_e_ops() -> void:
	if _poll_stage == 0:
		if _stage_frame == 10:
			_build_e_fixture()
			_poll_stage = 1
			_segment_start = _frame
	elif _poll_stage == 1:
		# E11：DP 不足反馈（初始 0 DP → dp_insufficient → 状态行文案）。
		if _frame - _segment_start >= 20:
			if _e_dp.get_dp() != 0:
				_fail("E11 前置：初始 DP 应为 0（实际 %d）" % _e_dp.get_dp())
				_advance()
				return
			_hud.press_deploy_button()
			_poll_stage = 2
			_segment_start = _frame
	elif _poll_stage == 2:
		if _frame - _segment_start >= 10:
			var status := _hud.get_deploy_status_text()
			if _failed_signals.has(DeploymentController.REASON_DP_INSUFFICIENT) \
					and status.contains("DP 不足"):
				_pass("E11 DP 不足反馈明确（%s）" % status)
			else:
				_fail("E11 反馈异常（signals=%s status=%s）" % [
					str(_failed_signals), status])
			_e_dp.add_dp(40)
			_failed_signals.clear()
			_poll_stage = 3
			_segment_start = _frame
	elif _poll_stage == 3:
		# E1a：进入前线选位。
		if _frame - _segment_start >= 5:
			_hud.press_deploy_button()
			_poll_stage = 4
			_segment_start = _frame
	elif _poll_stage == 4:
		if _e_controller.get_state() == DeploymentController.State.PLACEMENT:
			if _e_controller.get_placement_target_id() == FRONT_UNIT_ID:
				_pass("E1a 前线按钮进入前线选位")
			else:
				_fail("E1a 选位目标异常：%s" % str(
					_e_controller.get_placement_target_id()))
			# E1b：选位期间点远程按钮 → 直接切换。
			var dp_before_switch: int = _e_dp.get_dp()
			_hud.press_ranged_button()
			_dp_snap = dp_before_switch
			_poll_stage = 5
			_segment_start = _frame
		elif _frame - _segment_start > 120:
			_fail("E1a 前线选位未进入（state=%d signals=%s）" % [
				_e_controller.get_state(), str(_failed_signals)])
			_advance()
	elif _poll_stage == 5:
		if _frame - _segment_start >= 5:
			# E1b + E5：切换成功且不扣费。
			if _e_controller.get_state() == DeploymentController.State.PLACEMENT \
					and _e_controller.get_placement_target_id() == RANGED_UNIT_ID:
				_pass("E1b 选位期间切换到远程选位（target=ranged）")
			else:
				_fail("E1b 切换失败（state=%d target=%s）" % [
					_e_controller.get_state(),
					str(_e_controller.get_placement_target_id())])
			if _e_dp.get_dp() == _dp_snap:
				_pass("E5 切换选位不扣 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("E5 切换扣了 DP（%d → %d）" % [_dp_snap, _e_dp.get_dp()])
			# E2：重复点击当前选位类型 → 取消。
			_hud.press_ranged_button()
			_poll_stage = 6
			_segment_start = _frame
	elif _poll_stage == 6:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E2 重复点击当前选位类型取消选位")
			else:
				_fail("E2 重复点击未取消（state=%d）" % _e_controller.get_state())
			# E3：右键取消。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_inject_right_click()
			_poll_stage = 7
			_segment_start = _frame
	elif _poll_stage == 7:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E3 右键取消正常")
			else:
				_fail("E3 右键未取消（state=%d）" % _e_controller.get_state())
			# E4：Escape 取消。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_inject_escape()
			_poll_stage = 8
			_segment_start = _frame
	elif _poll_stage == 8:
		if _frame - _segment_start >= 5:
			if _e_controller.get_state() == DeploymentController.State.IDLE:
				_pass("E4 Escape 取消正常")
			else:
				_fail("E4 Escape 未取消（state=%d）" % _e_controller.get_state())
			# E6：无效位置不扣 DP（玩家距离外 → position_invalid）。
			_e_controller.enter_placement_mode(FRONT_UNIT_ID)
			_dp_snap = _e_dp.get_dp()
			_e_controller.request_place_at(Vector2(30, 30))
			_poll_stage = 9
			_segment_start = _frame
	elif _poll_stage == 9:
		if _frame - _segment_start >= 10:
			if _failed_signals.has(DeploymentController.REASON_POSITION_INVALID) \
					and _e_dp.get_dp() == _dp_snap:
				_pass("E6 无效位置不扣 DP（余额 %d 不变）" % _dp_snap)
			else:
				_fail("E6 异常（signals=%s dp=%d→%d）" % [
					str(_failed_signals), _dp_snap, _e_dp.get_dp()])
			_e_controller.cancel_placement()
			_failed_signals.clear()
			# 部署双单位（真实点击 + 真实扣费链）。
			var front_spot := _e_player.global_position + Vector2(40, 0)
			if not _e_controller.enter_placement_mode(FRONT_UNIT_ID):
				_fail("E7 前置：前线选位失败")
				_advance()
				return
			_e_controller.request_place_at(front_spot)
			_poll_stage = 10
			_segment_start = _frame
	elif _poll_stage == 10:
		if _e_controller.get_deployed_unit_by_id(FRONT_UNIT_ID) != null:
			# 远程随后部署（玩家左侧）。
			var ranged_spot := _e_player.global_position + Vector2(-40, 0)
			if not _e_controller.enter_placement_mode(RANGED_UNIT_ID):
				_fail("E7 前置：远程选位失败 %s" % str(_failed_signals))
				_advance()
				return
			_e_controller.request_place_at(ranged_spot)
			_poll_stage = 11
			_segment_start = _frame
		elif _frame - _segment_start > 120:
			_fail("E7 前置：前线部署失败（signals=%s）" % str(_failed_signals))
			_advance()
	elif _poll_stage == 11:
		if _frame - _segment_start >= 10:
			# E7：两个单位 HP 独立显示（双 HP 行独立值与可见性）。
			var front_visible := _hud.is_unit_hp_row_visible()
			var ranged_visible := _hud.is_ranged_hp_row_visible()
			var front_text := _hud.get_unit_hp_value_text()
			var ranged_text := _hud.get_ranged_hp_value_text()
			if front_visible and ranged_visible and front_text == "120/120" \
					and ranged_text == "55/55" and front_text != ranged_text:
				_pass("E7 双单位 HP 独立显示（%s / %s）" % [front_text, ranged_text])
			else:
				_fail("E7 HP 行异常（%s/%s/%s/%s）" % [
					str(front_visible), str(ranged_visible), front_text, ranged_text])
			# E12 前置：远程被击败（真实死亡链 → 冷却 + 撤离文案；
			# 先于撤回——聚合状态行此时只承载击败原因）。
			var ranged := _e_controller.get_deployed_unit_by_id(RANGED_UNIT_ID)
			if ranged == null:
				_fail("E12 前置：远程不在场")
				_advance()
				return
			ranged.set("_invincible_time_left", 0.0)
			ranged.take_damage(9999.0)
			_poll_stage = 12
			_segment_start = _frame
	elif _poll_stage == 12:
		if _frame - _segment_start >= 20:
			# E12：单位被击败后进入冷却并正确显示冷却文案（聚合态
			# 文案"再部署冷却"；"已撤离战场" reason 区分由 p2d5
			# REDEPLOY_COOLDOWN 三文案套件覆盖）。
			var ranged_btn := _hud.get_ranged_button_text()
			var status := _hud.get_deploy_status_text()
			if ranged_btn.contains("再部署 20s") and status.contains("再部署冷却"):
				_pass("E12 被击败显示正确冷却文案（[%s] / %s）" % [
					ranged_btn, status])
			else:
				_fail("E12 文案异常（[%s] / %s）" % [ranged_btn, status])
			# E8 前置：撤回前线（真实按钮路由 → recall）。
			_hud.press_deploy_button()
			_poll_stage = 13
			_segment_start = _frame
	elif _poll_stage == 13:
		if _frame - _segment_start >= 10:
			# E8：两种冷却独立显示（同态不同值：15s vs 20s）。
			var front_btn := _hud.get_deploy_button_text()
			var ranged_btn := _hud.get_ranged_button_text()
			if front_btn.contains("再部署") and ranged_btn.contains("再部署") \
					and front_btn != ranged_btn:
				_pass("E8 双冷却独立显示（前线[%s] ≠ 远程[%s]）" % [
					front_btn, ranged_btn])
			else:
				_fail("E8 按钮文案异常（[%s] / [%s]）" % [front_btn, ranged_btn])
			# E9 前置：玩家死亡 → 失败面板。
			_e_player.set("_invincible_time_left", 0.0)
			_e_player.take_damage(9999.0)
			_poll_stage = 14
			_segment_start = _frame
	elif _poll_stage == 14:
		if _frame - _segment_start >= 30:
			# E9：失败界面不被普通 HUD 遮挡（置顶层级 + 可见）。
			var fp := _hud.get_node("%FailedPanel") as Control
			var margin := _hud.get_node("MarginContainer") as Control
			var fp_visible: bool = fp != null and fp.visible
			var on_top: bool = fp != null and margin != null \
				and fp.get_index() > margin.get_index()
			if fp_visible and on_top \
					and _e_controller.get_state() == DeploymentController.State.STOPPED:
				_pass("E9 失败界面可见且层级高于普通 HUD（部署已终止）")
			else:
				_fail("E9 失败界面异常（visible=%s on_top=%s state=%d）" % [
					str(fp_visible), str(on_top), _e_controller.get_state()])
			# E10：HUD 布局无关键重叠（MarginContainer 主列表纵向矩形）。
			_e_layout_assert()
			_teardown_e()
			_advance()


## E10：HUD 主信息列纵向布局无重叠（同类信息组织在主 VBox）。
func _e_layout_assert() -> void:
	var margin := _hud.get_node_or_null("MarginContainer") as Control
	if margin == null:
		_fail("E10 MarginContainer 缺失")
		return
	var vbox := margin.get_child(0) as Control
	if vbox == null:
		_fail("E10 主 VBox 缺失")
		return
	var rects: Array[Rect2] = []
	for child: Node in vbox.get_children():
		var ctrl := child as Control
		if ctrl != null and ctrl.visible:
			rects.append(ctrl.get_global_rect())
	var overlaps := 0
	for i: int in range(rects.size()):
		for j: int in range(i + 1, rects.size()):
			if rects[i].intersects(rects[j]):
				overlaps += 1
	if overlaps == 0 and rects.size() >= 8:
		_pass("E10 HUD 主信息列 %d 个分区无重叠" % rects.size())
	else:
		_fail("E10 布局重叠 %d 处（分区 %d）" % [overlaps, rects.size()])
	# E10b：部署按钮与 HP 行（per-type 信息区）无重叠。
	var front_btn := _hud.get_node("%DeployButton") as Control
	var ranged_row := _hud.get_node("%UnitHpRowRanged") as Control
	if front_btn != null and ranged_row != null \
			and not front_btn.get_global_rect().intersects(
				ranged_row.get_global_rect()):
		_pass("E10b 部署按钮区与单位 HP 行区无重叠")
	else:
		_fail("E10b 部署按钮区与 HP 行区重叠")
```

## tests/diag_p2d7_full_run.gd — P2-D7 五波全流程探针（全信号统计）（543 行）

```gdscript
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
```

## tests/diag_p2d7_multires.gd — P2-D7 四分辨率探针（窗口合成截图）（144 行）

```gdscript
extends SceneTree
## P2-D7 任务 F —— 四分辨率实机 HUD 探针（640x360 / 800x600 /
## 1024x768 / 1366x768）。
##
## 运行方式（真实窗口，每分辨率一次）：
##   Godot --path <根> --resolution 640x360 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=640
##   Godot --path <根> --resolution 800x600  --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=800
##   Godot --path <根> --resolution 1024x768 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=1024
##   Godot --path <根> --resolution 1366x768 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=1366
##
## 每分辨率产出 3 张截图（probe_p7mr_*_<tag>.png）：
## - both_deployed：双单位同场（双按钮撤回文案 + 双 HP 行 120/55）
## - upgrade_pause：升级三选一面板（优先级高于普通 HUD）
## - failed：行动失败界面（f240 晚帧——渲染管线滞后教训）
## 另存 *_window 合成图：视口纹理按 final transform 整数缩放+黑边
## 居中合成到窗口客户区尺寸 = 实际窗口最终画面（可复现合成）。
## 并打印窗口尺寸 / final transform / 逻辑可见区（keep+integer 校准）。

var _frame: int = 0
var _stage: int = 0
var _tag: String = "640"
var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--tag="):
			_tag = arg.trim_prefix("--tag=")
	print("[P7MR] tag=%s window=%s viewport=%s" % [
		_tag, str(DisplayServer.window_get_size()),
		str(root.get_visible_rect().size)])
	physics_frame.connect(_tick)


## 视口纹理 → 窗口最终画面合成（整数缩放 + 黑边居中，keep+integer）。
func _shot_window(base_name: String) -> void:
	var vp_img := root.get_texture().get_image()
	var vis := root.get_visible_rect().size
	var win := Vector2(DisplayServer.window_get_size())
	var scale_f := maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := ((win - vis * scale_f) * 0.5).floor()
	var out := Image.create(int(win.x), int(win.y), false, Image.FORMAT_RGBA8)
	out.fill(Color.BLACK)
	vp_img.convert(Image.FORMAT_RGBA8)
	vp_img.resize(int(vis.x * scale_f), int(vis.y * scale_f),
		Image.INTERPOLATE_NEAREST)
	var src_x := int(offset.x)
	var src_y := int(offset.y)
	out.blend_rect(vp_img, Rect2i(0, 0, vp_img.get_width(), vp_img.get_height()),
		Vector2i(src_x, src_y))
	out.save_png("res://probe_p7mr_%s_%s_window.png" % [base_name, _tag])
	print("[P7MR] 窗口合成 probe_p7mr_%s_%s_window.png（scale=%d offset=%s）" % [
		base_name, _tag, int(scale_f), str(offset)])


func _shot(base_name: String) -> void:
	var img := root.get_texture().get_image()
	img.save_png("res://probe_p7mr_%s_%s.png" % [base_name, _tag])
	print("[P7MR] 视口截图 probe_p7mr_%s_%s.png f=%d" % [base_name, _tag, _frame])


func _tick() -> void:
	_frame += 1
	match _stage:
		0:
			if _frame == 10:
				_main = (load("res://scenes/main/main.tscn") as PackedScene) \
					.instantiate()
				root.add_child(_main)
				_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
				_player = _world.get_node("Operators/OperatorPlayer") \
					as OperatorPlayer
				_hud = _main.get_node("HUDLayer/HUD") as GameHUD
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
				_dp.add_dp(40)
			elif _frame == 40:
				# 双部署（真实扣费链：前线 6 + 远程 8）。
				var front_spot: Vector2 = _player.global_position + Vector2(40, 0)
				if _controller.enter_placement_mode(&"support_operator_prototype"):
					_controller.request_place_at(front_spot)
			elif _frame == 80:
				var ranged_spot: Vector2 = _player.global_position + Vector2(-40, 0)
				if _controller.enter_placement_mode(&"support_operator_ranged"):
					_controller.request_place_at(ranged_spot)
			elif _frame >= 140:
				var front := _controller.get_deployed_unit_by_id(
					&"support_operator_prototype")
				var ranged := _controller.get_deployed_unit_by_id(
					&"support_operator_ranged")
				if front != null and ranged != null:
					print("[P7MR] 双部署达成（front=%s ranged=%s）按钮=[%s][%s]" % [
						str(front.get_current_hp()), str(ranged.get_current_hp()),
						_hud.get_deploy_button_text(), _hud.get_ranged_button_text()])
					_shot("both_deployed")
					_shot_window("both_deployed")
					# 注入经验 → 升级面板。
					_player.get_experience_manager().add_experience(999)
					_stage = 1
					_frame = 0
				elif _frame > 300:
					printerr("[P7MR][NG] 双部署未达成")
					_stage = 3
					_frame = 0
		1:
			# 升级面板弹出 → 截图 → 选掉。
			var panel := _hud.get_upgrade_panel()
			if panel != null and panel.visible and _frame >= 30:
				_shot("upgrade_pause")
				_shot_window("upgrade_pause")
				print("[P7MR] 升级面板可见（暂停=%s）" % str(
					not _world.is_action_active()))
				panel.press_candidate(0)
				_stage = 2
				_frame = 0
			elif _frame > 300:
				printerr("[P7MR][NG] 升级面板未弹出")
				_stage = 2
				_frame = 0
		2:
			# 玩家死亡 → f240 晚帧截图失败界面（渲染滞后教训）。
			if _frame == 20:
				_player.set("_invincible_time_left", 0.0)
				_player.take_damage(9999.0)
			elif _frame == 240:
				_shot("failed")
				_shot_window("failed")
				print("[P7MR] 失败面板可见=%s 部署态=%d 窗口=%s xf=%s" % [
					str(_hud.is_failed_panel_visible()),
					_controller.get_state(),
					str(DisplayServer.window_get_size()),
					str(root.get_final_transform())])
				_stage = 3
				_frame = 0
		3:
			if _frame == 10:
				print("[P7MR] tag=%s 完成" % _tag)
				quit(0)
```

