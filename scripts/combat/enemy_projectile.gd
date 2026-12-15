class_name EnemyProjectile
extends Area2D
## 敌人结晶弹丸（P2-E2）：直线飞行、单次结算、超时/撞墙销毁。
##
## 碰撞配置：layer 64（独立层，不与任何现有实体碰撞）；
## mask 51 = 墙体 1 + 玩家 2 + 前线单位 16 + 远程单位 32。
## 不检测敌人层 4——弹丸不会伤害任何敌人，发射者（layer 4）也
## 不会触发弹丸。伤害结算完全委托目标的 take_damage 接口
## （统一防御公式在目标内部实现，弹丸不感知防御）。
## 行动冻结（P2-E2 任务 E）：由 GameWorld 经 "enemy_projectiles" 组
## 广播 set_projectile_active——升级暂停/终止态下弹丸停止移动、
## 寿命计时冻结、不造成伤害；恢复后从当前位置继续飞行（不补飞）。
## 不持有发射者引用：发射者死亡/释放不影响弹丸飞行（无无效引用）。

## 进入 "enemy_projectiles" 组（GameWorld 行动状态广播目标）。
const GROUP_NAME := "enemy_projectiles"
## 弹丸最长存活时间（秒），防止无人命中时永久存在。
const MAX_LIFETIME: float = 2.0

var _velocity := Vector2.ZERO
var _damage: float = 0.0
var _lifetime_left: float = MAX_LIFETIME
## 单次结算门闩：命中后立即置位，同帧/重复 body_entered 不再伤害。
var _consumed: bool = false
## 行动激活状态（GameWorld 广播）：false = 冻结（不移动/不计时/不伤害）。
var _action_active: bool = true

@onready var _visual: Sprite2D = $Visual


func _ready() -> void:
	add_to_group(GROUP_NAME)
	body_entered.connect(_on_body_entered)
	_apply_visual()


## 发射配置：方向（单位向量）、速度（px/s）、伤害（统一公式由目标结算）。
## 在加入树之前调用。
func setup(direction: Vector2, speed: float, damage: float) -> void:
	_velocity = direction.normalized() * speed
	_damage = damage


## 生成结晶弹丸占位纹理（5x5 紫蓝色菱形晶体，P2-E2）。
func _apply_visual() -> void:
	if _visual == null:
		return
	var img := Image.create(5, 5, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	var crystal := Color("7f7fe8")
	var highlight := Color("63d8e8")
	var outline := Color("1a1030")
	# 菱形晶体：外圈轮廓、内部结晶体、左上高光。
	for y: int in 5:
		for x: int in 5:
			if absi(x - 2) + absi(y - 2) <= 2:
				img.set_pixel(x, y, crystal)
	img.set_pixel(2, 0, outline)
	img.set_pixel(0, 2, outline)
	img.set_pixel(4, 2, outline)
	img.set_pixel(2, 4, outline)
	img.set_pixel(2, 2, highlight)
	img.set_pixel(1, 1, highlight)
	_visual.texture = ImageTexture.create_from_image(img)


func _physics_process(delta: float) -> void:
	# 冻结态：位置、寿命、结算全部静止（弹丸不会在暂停期间命中）。
	if not _action_active or _consumed:
		return
	_lifetime_left -= delta
	if _lifetime_left <= 0.0:
		queue_free()
		return
	position += _velocity * delta


## 行动状态广播入口（GameWorld 经组调用）：false = 冻结，true = 恢复。
## 恢复时不做任何位置补偿——从冻结点继续飞行即可。
func set_projectile_active(active: bool) -> void:
	_action_active = active


## 碰撞回调：墙体（无 take_damage）或战斗目标均销毁弹丸；
## 战斗目标结算一次伤害。敌人（layer 4）不在 mask 中不会进入本回调。
func _on_body_entered(body: Node2D) -> void:
	if _consumed or not _action_active:
		return
	_consumed = true
	# 目标侧统一入口：内部拦截死亡/无敌窗，并按防御公式折算最终伤害。
	if body.has_method("take_damage"):
		body.call("take_damage", _damage)
	queue_free()
