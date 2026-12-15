class_name UpgradeController
extends Node
## 三选一升级控制器（P2-C2）。
##
## 职责链：ExperienceManager.level_changed → 待处理队列计数 →
## 生成有效候选（去重 + 排除已达上限 + 类别多样性优先）→
## 暂停战斗（复用 GameWorld.set_action_active(false)，会话期间
## 玩家移动/自动攻击/刷怪/敌人 AI 全部冻结；不暂停 SceneTree，
## 升级界面保持可操作）→ 玩家选择 → 应用到 OperatorRuntimeStats →
## 队列未清空则继续下一组三选一 → 全部处理完毕后恢复战斗。
## 玩家死亡时取消一切待处理强化（失败状态不得继续获得强化）。
## 不引入全局单例：由装配层（main.tscn）注入升级池并显式 setup。

## 一项升级被应用后发出（升级资源，应用后的新等级）。
signal upgrade_applied(upgrade: UpgradeData, new_level: int)

## 升级会话开始（面板即将显示、战斗即将暂停）时发出。
signal upgrade_session_started

## 升级会话正常结束（队列清空、战斗已恢复）时发出。
signal upgrade_session_finished

## 升级会话因玩家死亡被取消时发出（战斗状态由死亡流程接管）。
signal upgrade_session_cancelled

## 每组展示的候选数量。
const CANDIDATE_COUNT: int = 3

## 升级池（由装配层注入的 UpgradeData 资源数组；setup 时校验去重）。
@export var upgrades: Array = []

var _player: OperatorPlayer
var _game_world: GameWorld
var _panel: UpgradePanel
var _pool: Array = []
## 各升级的已选等级（upgrade_id → level）。
var _levels: Dictionary = {}
## 待处理的升级次数（每次 level_changed +1，每次选择 -1）。
var _pending: int = 0
var _session_active: bool = false
## 本次暂停是否由升级会话发起（死亡取消时不恢复行动）。
var _paused_by_session: bool = false


## 注入宿主玩家、行动状态权威与升级面板，并校验升级池。
func setup(player: OperatorPlayer, game_world: GameWorld, panel: UpgradePanel) -> void:
	_player = player
	_game_world = game_world
	_panel = panel
	_validate_pool()
	if _pool.is_empty():
		push_warning("UpgradeController: 升级池为空，升级系统不生效。")
	var exp_manager := _player.get_experience_manager()
	if not exp_manager.level_changed.is_connected(_on_level_changed):
		exp_manager.level_changed.connect(_on_level_changed)
	if not _player.died.is_connected(_on_player_died):
		_player.died.connect(_on_player_died)
	if _panel != null and not _panel.upgrade_selected.is_connected(_on_panel_selected):
		_panel.upgrade_selected.connect(_on_panel_selected)


## 校验升级池：剔除非 UpgradeData 条目、缺失 id 与重复 id 条目。
func _validate_pool() -> void:
	_pool.clear()
	for entry: Variant in upgrades:
		var upgrade := entry as UpgradeData
		if upgrade == null:
			push_warning("UpgradeController: upgrades 中存在非 UpgradeData 条目，已跳过。")
			continue
		if upgrade.upgrade_id == &"" or upgrade.display_name.is_empty():
			push_warning("UpgradeController: 升级缺少 id 或名称，已跳过：%s" % upgrade.resource_path)
			continue
		if _find_in_pool(upgrade.upgrade_id) != null:
			push_warning("UpgradeController: 升级 id 重复，已跳过：%s" % upgrade.upgrade_id)
			continue
		_pool.append(upgrade)


## 经验组件每发出一次 level_changed（可单次跨多级连发多次），队列 +1。
func _on_level_changed(_new_level: int) -> void:
	_pending += 1
	_process_queue()


## 处理待处理队列：空闲且有待处理项时开启一轮升级会话。
## 玩家已死亡或候选池为空时直接消化队列（不弹窗、不暂停）。
func _process_queue() -> void:
	if _session_active or _pending <= 0:
		return
	if _player == null or _player.is_dead():
		_pending = 0
		return
	var candidates := _generate_candidates(CANDIDATE_COUNT)
	if candidates.is_empty():
		_pending = 0
		return
	if _panel == null:
		push_warning("UpgradeController: 未注入升级面板，跳过本轮升级选择。")
		_pending = 0
		return
	_session_active = true
	_paused_by_session = true
	if _game_world != null:
		_game_world.set_action_active(false)
	upgrade_session_started.emit()
	_panel.open(candidates, _levels)


## 面板选择回调：应用一次强化（重复信号在此被忽略）。
## 队列未清空且玩家存活时立即开启下一组三选一；否则结束会话恢复战斗。
func _on_panel_selected(upgrade: UpgradeData) -> void:
	if not _session_active or _pending <= 0:
		return
	if upgrade == null or _player == null or _player.is_dead():
		return
	_pending -= 1
	var new_level := _level_of(upgrade) + 1
	_levels[upgrade.upgrade_id] = new_level
	_player.get_runtime_stats().apply_upgrade(upgrade.effect_type, upgrade.effect_value)
	upgrade_applied.emit(upgrade, new_level)
	# 无论是否还有后续待处理项，先关闭当前面板（清空候选与按钮），
	# 避免会话结束时残留失效按钮；有后续项时立即用下一组候选重开。
	_panel.close()
	if _pending > 0 and not _player.is_dead():
		var candidates := _generate_candidates(CANDIDATE_COUNT)
		if not candidates.is_empty():
			_panel.open(candidates, _levels)
			return
		_pending = 0
	_end_session()


## 结束会话：仅当暂停由本会话发起且玩家存活时恢复战斗。
func _end_session() -> void:
	_session_active = false
	if _paused_by_session:
		_paused_by_session = false
		if _game_world != null and not _player.is_dead():
			_game_world.set_action_active(true)
	upgrade_session_finished.emit()


## 玩家死亡：清空待处理队列、关闭面板、取消会话。
## 行动状态由死亡流程（main.gd → set_action_active(false)）接管，
## 本处不恢复行动——失败后的玩家不得继续获得强化。
func _on_player_died() -> void:
	_pending = 0
	if _session_active:
		_session_active = false
		_paused_by_session = false
		if _panel != null:
			_panel.close()
		upgrade_session_cancelled.emit()


## 生成最多 count 个候选：
## 1. 候选池 = 未达 max_level 的升级；
## 2. 多样性优先：打乱类别顺序，每个非空类别先各取一个；
## 3. 不足时从剩余有效项随机补齐；
## 4. 池不足 count 时按实际数量降级返回（可为 1～2 个，不为空池外的凑数项）。
func _generate_candidates(count: int) -> Array:
	var valid: Array = []
	for upgrade: UpgradeData in _pool:
		if _level_of(upgrade) < upgrade.max_level:
			valid.append(upgrade)
	if valid.is_empty():
		return []
	var by_category: Dictionary = {}
	for upgrade: UpgradeData in valid:
		if not by_category.has(upgrade.category):
			by_category[upgrade.category] = []
		by_category[upgrade.category].append(upgrade)
	var categories: Array = by_category.keys()
	categories.shuffle()
	var picked: Array = []
	for category: Variant in categories:
		if picked.size() >= count:
			break
		var options: Array = by_category[category]
		options.shuffle()
		picked.append(options[0])
	if picked.size() < count:
		var rest: Array = valid.filter(
			func(u: UpgradeData) -> bool: return not picked.has(u)
		)
		rest.shuffle()
		for upgrade: UpgradeData in rest:
			if picked.size() >= count:
				break
			picked.append(upgrade)
	return picked


func _level_of(upgrade: UpgradeData) -> int:
	return _levels.get(upgrade.upgrade_id, 0)


func _find_in_pool(upgrade_id: StringName) -> UpgradeData:
	for upgrade: UpgradeData in _pool:
		if upgrade.upgrade_id == upgrade_id:
			return upgrade
	return null


## 某项升级的当前已选等级（未选过为 0）。
func get_upgrade_level(upgrade_id: StringName) -> int:
	return _levels.get(upgrade_id, 0)


## 当前是否处于升级会话中（面板显示、战斗暂停）。
func is_session_active() -> bool:
	return _session_active


## 当前待处理升级次数（测试与调试用）。
func get_pending_count() -> int:
	return _pending


## 升级池只读视图（测试与调试用）。
func get_pool() -> Array:
	return _pool.duplicate()


## 测试辅助：直接设定某项升级的等级（模拟历史选择，不影响运行时属性）。
func debug_set_level(upgrade_id: StringName, level: int) -> void:
	_levels[upgrade_id] = maxi(level, 0)
