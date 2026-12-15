class_name WaveManager
extends Node
## 波次管理器（P2-D1）：把持续刷怪组织为"波次进行 → 间隔 → 下一波"的节奏。
##
## 作为 GameWorld 的普通子节点运行（非 Autoload）。职责：
## - 按顺序推进注入的 WaveData 列表（第 1 波在 start_run() 时立即启动）；
## - 把当前波次的 spawn_interval / max_alive 传给 EnemySpawner，并控制
##   其启停——本组件是生成器启停与波次参数的**唯一控制者**；
## - 管理波次剩余时间与波次间隔（8 秒）倒计时，整秒变化才发信号
##   （HUD 不逐帧刷新）；波次切换/进入间隔/最终完成立即发对应信号；
## - 接收行动暂停（set_action_active）：暂停期间波次计时、间隔计时
##   与刷怪冷却全部冻结，剩余时间不减少；恢复后从原阶段原时刻继续，
##   不跳波、不重置时长；刷怪冷却从暂停前的剩余时间继续本周期
##   （不重置完整间隔、不立即生成，P2-D1.1）。
## - 玩家失败（stop_run）后进入 STOPPED：一切计时与刷怪终止，
##   此后 set_action_active(true) 不能恢复行动或重新开始波次。
## - 第五波计时归零进入 COMPLETED 并发出 run_completed（恰好一次）。
## 波次切换不清理场上敌人：已有敌人继续追逐，只停止新增刷怪。
## 数据合法性：start_run 时逐波校验 WaveData，非法即报错并 STOPPED，
## 不静默进入错误状态。
## 测试支持：waves 与 intermission_seconds 均可注入覆盖，
## 便于用短时长测试波次验证完整生命周期。

## 波次开始时发出（本波序号、总波数、本波持续时间秒）。
signal wave_started(wave_number: int, total_waves: int, duration_seconds: float)

## 当前波次剩余整秒变化时发出（每跨过一个整数秒边界发一次）。
signal wave_time_changed(remaining_seconds: int)

## 波次间隔开始时发出（下一波序号、间隔时长秒）。
signal intermission_started(next_wave_number: int, duration_seconds: float)

## 间隔剩余整秒变化时发出。
signal intermission_time_changed(remaining_seconds: int)

## 全部波次完成时发出（恰好一次）。
signal run_completed()

## 精英敌人在波次开始时成功生成时发出（P2-D2，波次序号）。
## 仅在实际生成成功时发出；生成失败（找不到合法位置等）安全跳过不发，
## 保证"精英已出现"提示不会误报。同一波的多只精英逐次发出。
signal elite_spawned(wave_number: int)

## 波次阶段状态。
enum State {
	PREPARING, ## 已构造尚未启动（start_run 之前）。
	ACTIVE, ## 当前波次进行中（刷怪开启）。
	INTERMISSION, ## 波次之间的间隔（停止新增刷怪，既有敌人照常行动）。
	COMPLETED, ## 全部波次完成（终止态，不可恢复）。
	STOPPED, ## 行动失败/被终止（终止态，不可恢复）。
}

## 波次列表（按数组顺序推进；场景注入正式波次，测试可注入短时长波次）。
@export var waves: Array[WaveData] = []

## 波次之间的间隔时长（秒）。资源化波次间隔的需求出现前保持常量默认。
@export var intermission_seconds: float = 8.0

var _spawner: EnemySpawner
var _state: State = State.PREPARING
## 当前波次索引（waves 数组下标；0 基）。
var _index: int = 0
## 当前阶段剩余时间（ACTIVE=波次剩余；INTERMISSION=间隔剩余）。
var _time_left: float = 0.0
## 行动开关：false 时计时冻结、生成器停止（升级界面/失败时由 GameWorld 转发）。
## 默认 true：波次系统默认随 start_run 立即运行。
var _action_active: bool = true
## start_run 幂等标志（第 1 波只启动一次）。
var _run_started: bool = false
## 上一次发出的剩余整秒（-1 保证阶段开始时立即发一次）。
var _last_sent_second: int = -1


## 注入生成器引用（波次参数与启停的唯一作用对象）。
## waves 由注入方（场景 export 或测试）在 start_run 前提供。
func setup(spawner: EnemySpawner) -> void:
	_spawner = spawner


## 启动本次行动：校验波次数据后立即进入第 1 波。
## 幂等：重复调用无效果（第 1 波只启动一次）。
## 数据非法时报告错误并进入 STOPPED——不静默带错运行。
func start_run() -> void:
	if _run_started:
		return
	_run_started = true
	if _waves_invalid():
		return
	_begin_wave(0)


## 行动开关（由 GameWorld 统一转发；false = 升级暂停或行动失败）。
## false：计时冻结（_physics_process 直接跳过），生成器进入暂停态——
## 保存刷怪冷却剩余时间后停止计时器（P2-D1.1）；
## true：仅当处于 ACTIVE 阶段且生成器未运行时恢复刷怪——
## 有暂停快照则从剩余冷却继续（resume_spawning，不重置完整间隔、
## 不立即生成）；无快照（如波间未刷过怪的最小环境）才回退到
## start_spawning 开新周期。INTERMISSION 本来就不刷怪；
## COMPLETED/STOPPED 是终止态，两种恢复都不触发。
## is_spawning 检查保证重复恢复不会重复启动计时器（重置刷怪节奏）。
func set_action_active(active: bool) -> void:
	_action_active = active
	if _spawner == null:
		return
	if not active:
		_spawner.pause_spawning()
	elif _state == State.ACTIVE and not _spawner.is_spawning():
		if _spawner.has_saved_cooldown():
			_spawner.resume_spawning()
		else:
			_spawner.start_spawning()


## 终止本次行动（玩家死亡/失败链路调用）：
## 进入 STOPPED 并停止生成器、丢弃暂停快照（P2-D2 快照生命周期加固——
## 终止态下任何旧冷却快照都不允许复活）。此后 set_action_active(true)
## 不能恢复行动、重新开始波次或重启生成器。幂等。
func stop_run() -> void:
	if _state == State.STOPPED:
		return
	_state = State.STOPPED
	if _spawner != null:
		_spawner.stop_spawning()
		_spawner.discard_paused_spawn_snapshot()


## 当前阶段状态（测试与调试用）。
func get_state() -> State:
	return _state


## 当前波次序号（1 基；未启动或完成/终止时为最近一次的有效值）。
func get_current_wave_number() -> int:
	return _index + 1


## 总波数（测试与调试用）。
func get_total_waves() -> int:
	return waves.size()


## 当前阶段剩余秒数（ACTIVE=波次剩余；INTERMISSION=间隔剩余）。
func get_remaining_seconds() -> float:
	return _time_left


## 计时推进：只在行动激活且处于可计时阶段时运行。
## 暂停期间剩余时间不减少（任务书七：暂停 10 秒恢复后仍是暂停前时刻）。
## 波次计时归零 → 停止本波刷怪 → 进入间隔（或完成）；
## 间隔归零 → 进入下一波（恢复刷怪并应用新波参数）。
func _physics_process(delta: float) -> void:
	if not _action_active:
		return
	match _state:
		State.ACTIVE:
			_time_left -= delta
			_emit_time(_time_left, true)
			if _time_left <= 0.0:
				if _index + 1 >= waves.size():
					_complete_run()
				else:
					_begin_intermission()
		State.INTERMISSION:
			_time_left -= delta
			_emit_time(_time_left, false)
			if _time_left <= 0.0:
				_begin_wave(_index + 1)
		_:
			pass


## 进入第 index 波（0 基）：应用新波参数、按波次配置生成精英、恢复刷怪、
## 发出 wave_started。生成器 start() 会重置计时——新波第一个普通敌人在
## 完整 spawn_interval 后生成，不会因波次切换额外多刷一次。
## 精英生成先于普通刷怪启动（任务书顺序：设参数 → 精英 → 普通周期），
## 精英占用与普通敌人相同的 max_alive 名额。
func _begin_wave(index: int) -> void:
	_index = index
	_state = State.ACTIVE
	var wave := waves[index]
	_time_left = wave.duration_seconds
	_last_sent_second = -1
	if _spawner != null:
		_spawner.set_wave_parameters(
			wave.spawn_interval, wave.max_alive,
			wave.fast_enemy_chance, wave.ranged_enemy_chance)
		_spawn_elites_on_start(wave)
		if _action_active:
			_spawner.start_spawning()
	wave_started.emit(wave.wave_number, waves.size(), wave.duration_seconds)
	_emit_time(_time_left, true)


## 波次开始时的精英生成请求（P2-D2）：按 elite_count_on_start 逐只请求。
## 生成入口 try_spawn_one_of 统一执行全部生成规则（名额/安全距离/采样/
## 动态间距）；失败安全跳过（警告日志，不重试、不占名额、不发信号）。
## 本波只请求配置数量，不会因失败而无限重试。
func _spawn_elites_on_start(wave: WaveData) -> void:
	if wave.elite_count_on_start <= 0:
		return
	for _i: int in wave.elite_count_on_start:
		if _spawner.try_spawn_one_of(wave.elite_enemy_scene, wave.elite_enemy_data):
			elite_spawned.emit(wave.wave_number)
		else:
			push_warning("WaveManager: 第 %d 波精英生成失败，已安全跳过。" % wave.wave_number)


## 进入波次间隔：停止新增刷怪（既有敌人不受影响），倒计时到下一波。
func _begin_intermission() -> void:
	if _spawner != null:
		_spawner.stop_spawning()
	_state = State.INTERMISSION
	_time_left = intermission_seconds
	_last_sent_second = -1
	intermission_started.emit(waves[_index + 1].wave_number, intermission_seconds)
	_emit_time(_time_left, false)


## 全部波次完成：停止生成器、丢弃暂停快照（P2-D2 快照生命周期加固）、
## 进入 COMPLETED、发出 run_completed（一次）。
func _complete_run() -> void:
	if _spawner != null:
		_spawner.stop_spawning()
		_spawner.discard_paused_spawn_snapshot()
	_state = State.COMPLETED
	run_completed.emit()


## 剩余整秒变化才发信号（剩余秒按向上取整：0.4 秒显示为 1，
## 归零那一刻由阶段切换信号接管，不会误发 0）。
func _emit_time(time_left: float, is_wave: bool) -> void:
	var second := ceili(maxf(time_left, 0.0))
	if second == _last_sent_second:
		return
	_last_sent_second = second
	if is_wave:
		wave_time_changed.emit(second)
	else:
		intermission_time_changed.emit(second)


## 启动校验：waves 非空、全部为合法 WaveData、序号从 1 连续递增。
## 任一失败：push_error 报告具体原因并 STOPPED（不静默运行）。
func _waves_invalid() -> bool:
	if waves.is_empty():
		push_error("WaveManager: 波次列表为空，行动无法开始。")
		_state = State.STOPPED
		return true
	for i: int in waves.size():
		var wave := waves[i] as WaveData
		if wave == null:
			push_error("WaveManager: 第 %d 项不是 WaveData 资源。" % (i + 1))
			_state = State.STOPPED
			return true
		if not wave.is_valid():
			push_error("WaveManager: 波次 %s 参数非法（duration>0 / interval>0 / 0<max_alive<=%d）。" % [
				wave.resource_path, WaveData.GLOBAL_MAX_ALIVE,
			])
			_state = State.STOPPED
			return true
		if wave.wave_number != i + 1:
			push_error("WaveManager: 波次序号不连续（第 %d 项 wave_number=%d，应为 %d）。" % [
				i + 1, wave.wave_number, i + 1,
			])
			_state = State.STOPPED
			return true
	return false
