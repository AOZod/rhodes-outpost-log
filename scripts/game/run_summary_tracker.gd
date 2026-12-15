class_name RunSummaryTracker
extends RefCounted
## 本局战绩统计追踪器（P2-F3）：集中连接真实游戏信号，向 RunSummaryStats
## 汇入五项统计。计数逻辑只存在于本文件，不散落在 UI 回调中。
##
## 数据来源（全部为权威事件/状态，不经 HUD 文本、节点数量或探针反推）：
## - 击杀：EnemySpawner.enemy_died（Enemy.die() 真死亡链的唯一转发口；
##   die() 幂等保证同一敌人只计一次；自然释放/场景清理不经过此链）。
## - 到达波次：WaveManager.wave_started（进入第 N 波）与
##   intermission_started（进入第 N 波的间隔准备期），record_wave 单调
##   取最大——失败于波内或波间都能得到正确的「最终到达波次」。
## - 最终等级：ExperienceManager.level_changed。
## - 升级次数：UpgradeController.upgrade_applied（实际应用才发射）。
## - 部署次数：DeploymentController.unit_deployed（部署成功才发射；
##   选位取消/部署失败走 deployment_failed，不经过此信号）。
##
## 生命周期：由装配层（main.gd）在新局创建并 setup；失败/通关时装配层
## 调用 settle() 冻结统计；场景切换（重新行动/返回主菜单）时本对象随
## main 场景释放，旧局信号源（GameWorld 子树）一并释放，不存在旧局
## 统计对象继续接收事件的路径。

## 本局统计数据（冻结前持续累积，冻结后只读）。
var _stats := RunSummaryStats.new()


## 连接本局全部统计信号源。
## 注意装配顺序：GameWorld._ready 先于 main._ready 执行，第 1 波的
## wave_started 在本方法调用前已发射——连接后用波次管理器当前状态补推。
func setup(game_world: GameWorld, upgrade_controller: UpgradeController,
		player: OperatorPlayer) -> void:
	if game_world == null or player == null:
		push_warning("RunSummaryTracker: 未注入 GameWorld 或玩家，本局统计不生效。")
		return
	var wave_manager := game_world.get_wave_manager()
	if wave_manager != null:
		wave_manager.wave_started.connect(_on_wave_started)
		wave_manager.intermission_started.connect(_on_intermission_started)
		_stats.record_wave(wave_manager.get_current_wave_number())
	var spawner := game_world.get_spawner()
	if spawner != null:
		spawner.enemy_died.connect(_on_enemy_died)
	else:
		push_warning("RunSummaryTracker: 未找到 EnemySpawner，击杀统计不生效。")
	player.get_experience_manager().level_changed.connect(_on_level_changed)
	if upgrade_controller != null:
		upgrade_controller.upgrade_applied.connect(_on_upgrade_applied)
	var deployment := game_world.get_deployment_controller()
	if deployment != null:
		deployment.unit_deployed.connect(_on_unit_deployed)


## 本局统计数据只读视图（装配层在结算时交给 HUD 展示）。
func get_stats() -> RunSummaryStats:
	return _stats


## 结算冻结（失败/通关时调用；幂等——失败与完成同帧竞争时先到者
## 定格最终统计，与现有「失败优先」结算优先级一致）。
func settle() -> void:
	_stats.freeze()


## 统计是否已冻结（测试用）。
func is_settled() -> bool:
	return _stats.is_frozen()


func _on_wave_started(wave_number: int, _total_waves: int, _duration: float) -> void:
	_stats.record_wave(wave_number)


func _on_intermission_started(next_wave_number: int, _duration: float) -> void:
	# 进入第 N 波的准备间隔即视为「到达第 N 波」（与 HUD「下一波：第 N 波」
	# 文案一致）。
	_stats.record_wave(next_wave_number)


func _on_enemy_died(_enemy: Enemy) -> void:
	_stats.record_kill()


func _on_level_changed(level: int) -> void:
	_stats.record_level(level)


func _on_upgrade_applied(_upgrade: UpgradeData, _new_level: int) -> void:
	_stats.record_upgrade()


func _on_unit_deployed(_unit: SupportOperator) -> void:
	_stats.record_deployment()
