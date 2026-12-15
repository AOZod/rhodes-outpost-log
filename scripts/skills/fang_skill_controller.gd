class_name FangSkillController
extends Node
## 技能控制器（历史命名 FangSkillController——P2-D3 随芬第一技能诞生，
## 行为完全由 SkillData 数据驱动，不含任何芬专属逻辑；P3-A 起作为全部
## 干员通用的技能控制器，由 GameWorld 按干员数据装配）。
##
## 作为玩家（当前干员）的普通子组件运行（非 Autoload），与
## AutoAttackController / ExperienceManager 同为干员子组件范式。
## 行为（数值全部来自 SkillData，控制器不硬编码配置）：
## - 技力（SP）从 initial_sp 起按 sp_recovery_per_second 自动回复；
## - 达到 sp_cost 自动触发：DPManager.add_dp(dp_reward) 入账、
##   发出 skill_activated、技力结转剩余继续下一轮充能；
## - 无持续时间、无手动按键、不产生伤害/投射物/控制（技能作用是产 DP），
##   不打断长枪突刺状态机（本组件不触碰玩家行动）。
## 时间与浮点：
## - --fixed-fps 60 下每物理帧 delta=1/60，1800 帧累计的双精度残差
##   会使和值停在 29.999999…——触发判定带 SP_EPSILON 余量，恰好
##   30 秒必触发（提前量 <0.0001 秒，对 1.0/秒回复不可感知）；
## - 单帧大 delta：溢出时间逐周期结算（while：触发→扣消耗→继续），
##   不重复、不遗漏；周期内剩余技力结转保留（不丢失已累计时间）。
##   正常帧长最多触发一次；测试可用可控 delta 验证多周期边界。
## 行动状态（任务书 E——GameWorld 统一下发，组件不自判暂停）：
## - set_action_active(false)：升级暂停/失败/完成——技力冻结不回复；
## - stop_charging()：玩家死亡或全部波次完成的永久终止——此后
##   set_action_active(true) 也不能恢复充能（终止态单向门）；
## - 波间 INTERMISSION：行动仍激活，技力照常回复（GameWorld 只在
##   升级暂停/终止时发 false，波间不发 false）。

## 技力变化时发出（当前技力、技力上限）。充能推进时发出，
## 冻结/终止期无变化不广播。
signal sp_changed(current_sp: float, max_sp: float)

## 技能自动触发时发出（携带技能数据；每次触发恰好一次）。
signal skill_activated(skill: SkillData)

## 触发判定浮点余量：允许提前 <0.0001 秒触发，消除 1/60 累计残差。
const SP_EPSILON: float = 0.0001

## 技能静态配置（setup 注入）。
var _data: SkillData
## DP 奖励入账目标（setup 注入）。
var _dp_manager: DPManager
## 当前技力（运行时状态，不写回 SkillData）。
var _sp: float = 0.0
## 行动开关：false 时技力冻结（GameWorld.set_action_active 转发）。
var _action_active: bool = false
## 永久终止标志：死亡/全部完成后置位，单向门不可恢复。
var _terminated: bool = false


## 注入技能配置与 DP 管理器（由 GameWorld 装配调用）。
## 立即推送一次初始技力，保证 HUD 首帧显示。
func setup(data: SkillData, dp_manager: DPManager) -> void:
	_data = data
	_dp_manager = dp_manager
	_sp = _data.initial_sp if _data != null else 0.0
	sp_changed.emit(_sp, get_max_sp())


## 行动开关（GameWorld.set_action_active 统一转发，组件不自判暂停）。
## false = 技力冻结（升级暂停 / 失败 / 完成期间）；
## true = 恢复充能（终止态除外，见 stop_charging）。
func set_action_active(active: bool) -> void:
	_action_active = active


## 永久终止充能（玩家死亡 / 全部波次完成）。幂等。
## 终止后 set_action_active(true) 不能恢复充能
## （任务书 E："失败后恢复行动不能继续充能"）。
func stop_charging() -> void:
	_terminated = true


## 是否已永久终止（测试与调试用）。
func is_terminated() -> bool:
	return _terminated


## 当前技力（测试与 HUD 初始推送用）。
func get_sp() -> float:
	return _sp


## 技力上限（= SkillData.sp_cost；未注入数据时 0）。
func get_max_sp() -> float:
	return _data.sp_cost if _data != null else 0.0


## 技能静态配置访问器（测试与调试用）。
func get_skill_data() -> SkillData:
	return _data


func _physics_process(delta: float) -> void:
	advance_time(delta)


## 推进技能时间（物理帧经 _physics_process 调用；测试可用可控 delta
## 验证长帧与多周期边界）。冻结或终止时不累计、不发信号。
func advance_time(delta: float) -> void:
	if _terminated or not _action_active:
		return
	if _data == null or delta <= 0.0:
		return
	_sp += delta * _data.sp_recovery_per_second
	var triggered := false
	while _sp >= _data.sp_cost - SP_EPSILON:
		_sp = maxf(_sp - _data.sp_cost, 0.0)
		_activate()
		triggered = true
	sp_changed.emit(_sp, get_max_sp())


## 技能自动触发：DP 入账 + 信号（每次触发恰好一次）。
## 触发不改变行动状态、不打断玩家攻击——技能只产出 DP。
func _activate() -> void:
	if _dp_manager != null:
		_dp_manager.add_dp(_data.dp_reward)
	skill_activated.emit(_data)
