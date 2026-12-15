class_name RangedAttackController
extends Node
## 远程敌人攻击子组件（P2-E2，干员子组件范式：挂载于远程敌人场景）。
##
## 只承担"攻击"职责——移动/索敌/接触伤害仍由 Enemy 通用脚本处理：
## - Enemy 在远程模式下进入 ranged_attack_range 后自动停止主动接近；
## - 本组件按 ranged_attack_interval 周期检查：目标在射程内则发射
##   一枚直线结晶弹丸（方向按发射瞬间目标位置确定，不追踪）；
## - 弹丸加入 ProjectileContainer（"projectile_container" 组，在
##   GameWorld 场景装配）——不作为敌人子节点，发射者死亡不影响飞行。
## - 行动冻结兼容：Enemy 被 GameWorld 广播 set_ai_enabled(false) 后，
##   本组件逐帧检查宿主 is_ai_enabled/is_dead 停止计时与发射——
##   恢复后从剩余冷却继续，不补发暂停期间错过的攻击。
## - 目标选择完全复用 Enemy 的 combat_targets 索敌结果（_get_target），
##   不另建目标选择算法；目标死亡/撤回后由 Enemy 自动重选。

## 结晶弹丸场景（在远程敌人场景中注入）。
@export var projectile_scene: PackedScene

## 宿主敌人（场景父节点）。
var _enemy: Enemy
## 攻击冷却计时（0 = 立即可发射；发射后重置为攻击间隔）。
var _cooldown: float = 0.0


func _ready() -> void:
	var parent := get_parent() as Enemy
	if parent == null:
		push_error("RangedAttackController: 必须挂载在 Enemy 场景下。")
		set_physics_process(false)
		return
	_enemy = parent


func _physics_process(delta: float) -> void:
	if _enemy == null or not is_instance_valid(_enemy):
		return
	# 行动冻结（升级暂停/终止态）与死亡：冷却计时不推进、不发射——
	# 恢复行动后从剩余冷却继续（冷却只被行动帧消耗，不补发）。
	if _enemy.is_dead() or not _enemy.is_ai_enabled():
		return
	if _cooldown > 0.0:
		_cooldown -= delta
		return
	var target := _enemy.get_target()
	if not _is_valid_target(target):
		return
	var data := _enemy.get_data()
	if data == null:
		return
	var distance := target.global_position.distance_to(_enemy.global_position)
	if distance > data.ranged_attack_range:
		return
	_fire(target, data)
	_cooldown = data.ranged_attack_interval


## 发射一枚结晶弹丸：方向按发射瞬间目标位置确定（不追踪、可被走位躲避）。
## 弹丸加入 projectile_container 组内的统一容器；容器缺失（最小测试
## 环境）时跳过本次发射并保持冷却为 0（下次进射程重试）。
func _fire(target: Node2D, data: EnemyData) -> void:
	if projectile_scene == null:
		return
	var container := get_tree().get_first_node_in_group("projectile_container")
	if container == null:
		return
	var projectile := projectile_scene.instantiate() as EnemyProjectile
	if projectile == null:
		push_error("RangedAttackController: 弹丸场景实例化失败。")
		return
	var direction := (target.global_position - _enemy.global_position).normalized()
	projectile.setup(direction, data.ranged_projectile_speed, data.ranged_attack_damage)
	projectile.global_position = _enemy.global_position
	container.add_child(projectile)


## 目标有效性检查（与 Enemy._is_valid_combat_target 同语义的鸭子类型）。
func _is_valid_target(candidate: Node2D) -> bool:
	if candidate == null or not is_instance_valid(candidate):
		return false
	if not candidate.has_method("is_dead"):
		return false
	return not bool(candidate.call("is_dead"))
