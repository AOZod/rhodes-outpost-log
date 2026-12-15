class_name ExperienceOrb
extends Area2D
## 经验物品：敌人死亡后掉落，玩家进入拾取范围即自动拾取。
##
## 拾取判定方向（P2-C2 起）：由玩家侧 PickupArea（半径 = 运行时属性
## pickup_range，可被升级强化）检测本物品（collision_layer = 8），
## 检测结果经回调携带的玩家引用转交 try_collect()——本物品不依赖
## 任何硬编码玩家节点路径，自身也不主动监测。
## 一次性拾取：try_collect 幂等（拾取成功后立即标记并关闭可监测），
## 同帧多次触发只入账一次；消失动画播放完毕后 queue_free。
## 经验数量由 setup(amount) 注入（来自 EnemyData.experience_value），
## 支持未来不同价值档位的经验物品。

## 拾取成功时发出（本物品提供的经验数量，仅供表现层/结算层参考）。
signal picked_up(amount: int)

## 本物品提供的经验数量（setup 注入，默认 1）。
var experience_amount: int = 1

## 是否已被拾取（幂等防重复标记）。
var _is_picked_up: bool = false

@onready var _visual: Sprite2D = $Visual


func _ready() -> void:
	_visual.texture = PixelArtGenerator.make_experience_orb_texture()
	# 出现动画：轻微弹出，与敌人的死亡收缩动画形成方向对比。
	_visual.scale = Vector2(0.3, 0.3)
	var tween := create_tween()
	tween.tween_property(_visual, "scale", Vector2.ONE, 0.12)


## 注入经验数量。必须在加入 SceneTree 前调用（不影响节点状态）。
func setup(amount: int) -> void:
	experience_amount = maxi(amount, 0)


## 一次性拾取入口（由玩家侧 PickupArea 检测回调转交）。
## 玩家死亡（含拾取瞬间死亡）或入账被拒时不拾取，物品留在原地；
## 重复触发（同帧多次/多检测源）只入账一次。
func try_collect(player: OperatorPlayer) -> bool:
	if _is_picked_up:
		return false
	if player == null or player.is_dead():
		return false
	if not player.collect_experience(experience_amount):
		return false
	_is_picked_up = true
	set_deferred("monitorable", false)
	picked_up.emit(experience_amount)
	_play_pickup_animation()
	return true


## 拾取表现：放大并淡出，结束后从树中移除。
func _play_pickup_animation() -> void:
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(_visual, "scale", Vector2(1.6, 1.6), 0.12)
	tween.tween_property(_visual, "modulate:a", 0.0, 0.12)
	tween.chain().tween_callback(queue_free)


## 是否已被拾取（测试与调试用）。
func is_picked_up() -> bool:
	return _is_picked_up
