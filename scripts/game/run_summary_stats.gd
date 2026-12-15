class_name RunSummaryStats
extends RefCounted
## 本局战绩统计数据（P2-F3）：纯数据持有者，带「结算冻结」语义。
##
## 五项统计：
## - wave_reached：本局最终到达的波次（wave_started 与 intermission_started
##   双路径取最大值——波次开始与进入下一波间隔都算「到达」）。
## - kills：击败敌人总数（来源=Spawner.enemy_died，即 Enemy.die() 真死亡
##   链；自然释放、场景清理等非死亡移除不经过该链，天然不计数）。
## - final_level：玩家最终等级（ExperienceManager.level_changed）。
## - upgrades_applied：成功应用的升级次数（UpgradeController.upgrade_applied，
##   以实际应用为准，与面板按压/待处理数无关）。
## - deployments：成功部署次数（DeploymentController.unit_deployed，选位
##   取消与部署失败不经过该信号）。
##
## 冻结语义：settle（失败/通关结算）后所有 record_* 调用被忽略——
## 结算面板展示的数字在冻结后不再变化；freeze 幂等。
## 同一敌人只能计一次：Enemy.die() 有 _is_dead 幂等守卫，died 恰好
## 发射一次，本层无需自行去重。

## 本局最终到达的波次。
var wave_reached: int = 0
## 击败敌人总数（仅真死亡）。
var kills: int = 0
## 玩家最终等级（初始 1 级）。
var final_level: int = 1
## 成功应用的升级次数。
var upgrades_applied: int = 0
## 成功部署次数。
var deployments: int = 0

## 是否已冻结（失败/通关结算后为 true）。
var _frozen: bool = false


## 归零全部统计并解除冻结（新局初始化用）。
func reset() -> void:
	wave_reached = 0
	kills = 0
	final_level = 1
	upgrades_applied = 0
	deployments = 0
	_frozen = false


## 冻结本局最终统计（失败/通关结算时调用；幂等）。
func freeze() -> void:
	_frozen = true


## 是否已冻结。
func is_frozen() -> bool:
	return _frozen


## 记录到达波次（单调不减：wave_started/intermission_started 双路径
## 携带的波次号只增不减，maxi 防御异常回退）。
func record_wave(number: int) -> void:
	if _frozen:
		return
	wave_reached = maxi(number, wave_reached)


## 记录一次击杀（仅由真死亡链调用）。
func record_kill() -> void:
	if _frozen:
		return
	kills += 1


## 记录等级变化（level_changed 携带的当前等级；level 1 起步）。
func record_level(level: int) -> void:
	if _frozen:
		return
	final_level = maxi(level, 1)


## 记录一次成功应用的升级。
func record_upgrade() -> void:
	if _frozen:
		return
	upgrades_applied += 1


## 记录一次成功部署。
func record_deployment() -> void:
	if _frozen:
		return
	deployments += 1
