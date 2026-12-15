class_name DamageNumberDisplay
extends Node2D
## 战斗伤害数字显示层（P2-E7-A）。
##
## 监听 EnemyContainer 内全部敌人的 damaged 信号，在敌人头顶生成
## 「向上飘散 + 淡出」的伤害数字。浮字使用战场世界坐标，游离于
## HUD 布局之外——不进入 HUD VBox，不参与 HUD 结构测试的红线计数。
## 生成纪律：
## - 数字为一次性 Label：动画结束自动回收（不做池化，压力优化留待 P6-E）。
## - 单屏上限 MAX_ACTIVE_LABELS：达到上限后跳过新数字（简单防御，
##   避免极端敌群下节点无界膨胀）。
## - 冻结语义与受击白闪一致：升级暂停 / 终止态下已生成的数字继续
##   播完动画（纯视觉表现，无任何数值或机制语义）。

## 同屏浮字上限（防御性常量；正常战斗远低于此值）。
const MAX_ACTIVE_LABELS: int = 48
## 向上飘散距离（px）。
const RISE_DISTANCE: float = 14.0
## 浮字生命周期（秒）：飘散与淡出并行，结束回收。
const FLOAT_DURATION: float = 0.45
## 数字字号（与 HUD 正文一致，640x360 下经截图验证可读）。
const FONT_SIZE: int = 10
## 数字相对敌人的偏移（头顶居中，约按两位数字宽度估）。
const OFFSET_FROM_ENEMY: Vector2 = Vector2(-6.0, -18.0)

## 浮字样式（共享单例：颜色/描边与 HUD 正文同族，像素风）。
var _label_settings: LabelSettings


func _ready() -> void:
	_label_settings = LabelSettings.new()
	_label_settings.font_size = FONT_SIZE
	_label_settings.font_color = Color(0.92, 0.94, 0.9, 1)
	_label_settings.outline_size = 2
	_label_settings.outline_color = Color(0.08, 0.09, 0.11, 1)


## 绑定敌人容器：对容器内已有敌人补连（夹具先行入敌的顺序防御），
## 之后新加入的敌人经 child_entered_tree 自动连接 damaged 信号。
func setup(container: EnemyContainer) -> void:
	if container == null:
		return
	for node: Node in container.get_children():
		_connect_enemy(node as Enemy)
	container.child_entered_tree.connect(_on_child_entered)


func _on_child_entered(node: Node) -> void:
	_connect_enemy(node as Enemy)


func _connect_enemy(enemy: Enemy) -> void:
	if enemy == null:
		return
	if not enemy.damaged.is_connected(_on_enemy_damaged):
		enemy.damaged.connect(_on_enemy_damaged)


## damaged 信号处理：在敌人头顶生成一次性伤害数字。
func _on_enemy_damaged(enemy: Enemy, amount: float) -> void:
	if enemy == null or not is_instance_valid(enemy):
		return
	if get_child_count() >= MAX_ACTIVE_LABELS:
		return
	var label := Label.new()
	label.label_settings = _label_settings
	label.text = "%d" % ceili(amount)
	label.z_index = 20
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(label)
	label.global_position = enemy.global_position + OFFSET_FROM_ENEMY
	var tween := label.create_tween()
	tween.set_parallel(true)
	tween.tween_property(label, "position:y",
		label.position.y - RISE_DISTANCE, FLOAT_DURATION)
	tween.tween_property(label, "modulate:a", 0.0, FLOAT_DURATION)
	tween.chain().tween_callback(label.queue_free)
