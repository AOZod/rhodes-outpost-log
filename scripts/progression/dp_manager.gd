class_name DPManager
extends Node
## 部署费用（DP）资源管理（P2-D3）。
##
## 作为 GameWorld 的普通子节点运行（非 Autoload）。职责：
## - 管理本次远征（一次行动）的当前 DP 总量；
## - 累积（add_dp）、安全消费（try_spend_dp，P2-D4 部署费用）与重置；
##   未来部署系统在此基础上扩展，消费方一律经 try_spend_dp 扣费。
## 数值规则：
## - 初始 DP 为 0；DP 恒为非负整数；
## - 非正数奖励不改变 DP、不发信号（一次有效奖励只发一次信号）；
## - try_spend_dp 不足额拒绝（DP 不变、不发信号）；非法金额拒绝；
## - 成功消费发出恰好一次 dp_changed（变化后总值）；
## - reset 仅在数值实际变化时发信号（无变化的 reset 无冗余信号）。
## 生命周期：
## - 玩家死亡 / 全部波次完成后技能充能永久终止
##   （FangSkillController.stop_charging），不再产生 add_dp 调用，
##   最终 DP 保持到失败/完成界面结束；
## - 重新开始 = reload_current_scene（全新实例，DP 天然归 0）；
##   reset() 供显式重置场景（测试）使用。
## DP 不写入任何静态 Resource（fang.tres 等），运行时状态只在本节点。

## 当前 DP 变化时发出（变化后的总 DP）。
signal dp_changed(current_dp: int)

## 当前 DP（非负整数）。
var _dp: int = 0


## 获得部署费用奖励。
## 非正数奖励（0/负数）直接忽略——DP 不能因奖励而减少，
## 也不产生信号；有效奖励累加后发出恰好一次 dp_changed。
func add_dp(amount: int) -> void:
	if amount <= 0:
		return
	_dp += amount
	dp_changed.emit(_dp)


## 重置为初始值 0（显式重置 / 测试用）。
## 仅在数值实际变化时发出 dp_changed(0)。
func reset() -> void:
	if _dp == 0:
		return
	_dp = 0
	dp_changed.emit(0)


## 尝试消费 DP（P2-D4 部署费用）。
## 语义：
## - amount 必须为正整数：非正金额是非法请求，直接拒绝（不改变 DP、
##   不发信号）——DP 只能因消费减少，且消费必须足额支付；
## - 当前 DP 不足时返回 false：DP 不变、不发信号；
## - 当前 DP 足够时扣除 amount 并返回 true：DP 不会低于 0
##   （足额校验保证），发出恰好一次 dp_changed（变化后总值）。
## 所有消费方（部署控制器等）都必须经本接口扣费，
## 禁止直接修改内部变量。失败路径不产生任何副作用。
func try_spend_dp(amount: int) -> bool:
	if amount <= 0:
		return false
	if _dp < amount:
		return false
	_dp -= amount
	dp_changed.emit(_dp)
	return true


## 当前 DP（测试与 HUD 初始推送用）。
func get_dp() -> int:
	return _dp
