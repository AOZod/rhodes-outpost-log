class_name EnemyContainer
extends Node2D
## 敌人容器：全项目存活敌人数量的唯一权威统计点。
##
## 计数语义（P2-C1 起明确区分两个概念）：
## - 存活敌人数（本容器的权威值）：敌人 HP 归零进入死亡状态时立即注销，
##   不等 0.15 秒死亡动画结束；后续不再移动、不再被索敌、不再造成接触伤害。
## - 场景树中的敌人节点数：死亡动画期间的节点仍存在，但已不在存活统计中。
## 注销渠道（幂等，不可能双重递减）：
## 1. Enemy.die() 主动调用 unregister_enemy()（死亡即注销）；
## 2. 敌人退出树时兜底注销（覆盖不经过 die() 直接被移除的敌人）。
## 在册判定基于节点实例 id 集合：同一敌人只可能占用一个名额。

## 存活敌人数量变化时发出。
signal enemy_count_changed(count: int)

var _count: int = 0

## 在册敌人实例 id 集合（注销判定依据）。
var _registered: Dictionary = {}


func _ready() -> void:
	child_entered_tree.connect(_on_child_entered_tree)
	child_exiting_tree.connect(_on_child_exiting_tree)


func _on_child_entered_tree(node: Node) -> void:
	if node.is_in_group("enemies") and not _registered.has(node.get_instance_id()):
		_registered[node.get_instance_id()] = true
		_count += 1
		enemy_count_changed.emit(_count)


func _on_child_exiting_tree(node: Node) -> void:
	_unregister(node)


## 立即注销一个敌人的存活名额（幂等：未在册的敌人不做任何事）。
## 由 Enemy.die() 在死亡瞬间调用，使存活计数不等死亡动画结束。
func unregister_enemy(node: Node) -> void:
	_unregister(node)


## 统一注销入口：在册才递减，天然防双重递减。
func _unregister(node: Node) -> void:
	var id := node.get_instance_id()
	if _registered.has(id):
		_registered.erase(id)
		_count = maxi(_count - 1, 0)
		enemy_count_changed.emit(_count)


## 当前存活敌人数（权威值）。
func get_enemy_count() -> int:
	return _count
