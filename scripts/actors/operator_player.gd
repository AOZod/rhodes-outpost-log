class_name OperatorPlayer
extends CharacterBody2D
## 通用干员操控角色。
##
## 干员数值完全来自 OperatorData 资源（当前配置为芬），
## 本脚本不硬编码任何具体干员特征；新增干员只需新增资源文件。
## 移动为八方向，斜向速度由 Input.get_vector 自动归一化。
## 运行时属性（P2-C2）：全部战斗/移动/拾取数值保存在 OperatorRuntimeStats
## 运行时副本中，初始化时从 OperatorData 一次性拷贝；升级强化只修改运行时
## 副本，静态 Resource 全程只读。移动速度/受伤结算/拾取半径一律读取运行时
## 属性，不直接读取静态资源。
## 生命系统：take_damage（项目统一防御公式，结算在运行时属性组件内）/
## 0.7 秒受击无敌 / health_changed 与 died 信号；死亡后停止移动与攻击。
## 行动开关（P2-C2）：set_actions_enabled 由 GameWorld.set_action_active
## 统一驱动，升级界面期间与行动失败时冻结移动输入与自动攻击。
## 数据注入范式：静态 Demo 场景由装配层 main.gd 直接读取 operator_data；
## 动态创建干员时明确调用 initialize(data) 后再加入 SceneTree。
## 攻击由子组件 AutoAttackController 承担；经验由 ExperienceManager 承担；
## 经验拾取由 PickupArea（玩家侧 Area2D，半径 = pickup_range）承担。

## 生命值变化时发出（当前值，最大值）。转发自运行时属性组件。
signal health_changed(current_hp: float, max_hp: float)

## 死亡时发出（每次实例只发出一次）。
signal died

## 受击无敌时间（秒），避免一群源石虫同时接触瞬间清空生命值。
## 无敌窗为玩家全局状态：多个敌人的接触伤害共享同一无敌时间。
const INVINCIBLE_DURATION: float = 0.7

@export var operator_data: OperatorData

## 运行时属性副本（P2-C2）：初始化拷贝与升级强化的唯一数值持有者。
var _stats: OperatorRuntimeStats
var _is_dead: bool = false
var _invincible_time_left: float = 0.0
## 行动开关：false 时冻结移动输入与自动攻击（升级界面/行动结束）。
var _actions_enabled: bool = true

@onready var _sprite: Sprite2D = $Sprite
@onready var _auto_attack: AutoAttackController = $AutoAttack
@onready var _experience: ExperienceManager = $Experience
@onready var _pickup_area: Area2D = $PickupArea
@onready var _pickup_shape_node: CollisionShape2D = $PickupArea/CollisionShape2D


func _enter_tree() -> void:
	# 统一战斗目标组（P2-D5）：敌人目标选择遍历该组选择最近有效目标
	# （玩家 + 已部署支援单位）。组注册必须在 _enter_tree，保证敌人
	# 若在更早时机查询组也能看到玩家（与 enemies 组同款时序约束）。
	add_to_group("combat_targets")


func _ready() -> void:
	_stats = OperatorRuntimeStats.new()
	_stats.health_changed.connect(_on_stats_health_changed)
	_stats.stat_changed.connect(_on_stats_changed)
	_setup_pickup_area()
	if operator_data == null:
		push_error("OperatorPlayer: 未配置 operator_data，角色无法初始化。")
		return
	_apply_operator_data()


## 动态创建干员时的显式初始化接口：先 initialize(data) 再 add_child。
## 若已在树内（先 add_child 后 initialize），立即补应用数据。
func initialize(data: OperatorData) -> void:
	operator_data = data
	if is_inside_tree():
		_apply_operator_data()


## 从静态资源拷贝数值到运行时属性副本，并装配攻击与成长组件。
## 静态 Resource 不写入任何运行时状态；经验/等级由 ExperienceManager 持有。
func _apply_operator_data() -> void:
	_stats.initialize_from(operator_data)
	_is_dead = false
	_invincible_time_left = 0.0
	_apply_visual()
	_auto_attack.setup(self)
	_experience.setup(self)


## 视觉分发（P3-A）：按干员数据 visual_id 选择占位贴图——与
## EnemyData.visual_variant 同范式（分发在消费者侧，生成器不依赖数据类）。
## 空值视为默认；未知标识回退芬贴图并告警。
func _apply_visual() -> void:
	match operator_data.visual_id:
		OperatorData.VISUAL_FANG, &"":
			_sprite.texture = PixelArtGenerator.make_operator_texture()
		_:
			push_warning("OperatorPlayer: 未支持的视觉标识 \"%s\"，回退默认贴图。"
				% operator_data.visual_id)
			_sprite.texture = PixelArtGenerator.make_operator_texture()


func _physics_process(delta: float) -> void:
	if _is_dead or not _actions_enabled:
		return
	_update_invincibility(delta)
	var input_dir := Input.get_vector(
		"operator_move_left", "operator_move_right",
		"operator_move_up", "operator_move_down"
	)
	velocity = input_dir * _stats.move_speed
	move_and_slide()


## 行动开关（由 GameWorld.set_action_active 统一驱动）：
## false = 冻结移动输入与自动攻击并原地静止（升级界面/行动结束）；
## true = 恢复正常操控。
func set_actions_enabled(enabled: bool) -> void:
	_actions_enabled = enabled
	_auto_attack.set_enabled(enabled)
	if not enabled:
		velocity = Vector2.ZERO


## 当前行动开关状态（测试与调试用）。
func is_actions_enabled() -> bool:
	return _actions_enabled


## 受到原始伤害（接触伤害等）。项目统一防御公式在运行时属性组件内结算：
## final_damage = max(1.0, raw_damage * 100.0 / (100.0 + defense))
## 含义：每点防御提供 100/(100+defense) 的伤害倍率，防御 20 时受到 5/6 伤害；
## 保底 1 点保证任何攻击都至少造成 1 点伤害。
## 无敌期间忽略伤害；HP 不低于 0；归零触发一次 died。
func take_damage(raw_amount: float) -> void:
	if _is_dead or raw_amount <= 0.0:
		return
	if _invincible_time_left > 0.0:
		return
	_stats.apply_damage(raw_amount)
	if _stats.current_hp <= 0.0:
		die()
	else:
		_start_invincibility()


## 死亡。幂等：只发出一次 died；停止移动（_physics_process 拦截），
## 自动攻击组件自行检查宿主死亡状态而停止攻击。
func die() -> void:
	if _is_dead:
		return
	_is_dead = true
	velocity = Vector2.ZERO
	_sprite.modulate = Color(0.55, 0.45, 0.45)
	died.emit()


## 生命回复（P2-E6C 波间回复入口）。与 collect_experience 相同的转发范式：
## 死亡判断依据是本层 _is_dead 标志（die() 置位）——死亡后拒绝，不允许
## 通过回复复活；数量非正拒绝。实际钳制与 health_changed 发射由
## 运行时属性层 heal 结算（其内另有 current_hp 归零防线兜底）。
func heal(amount: float) -> void:
	if _is_dead or amount <= 0.0:
		return
	_stats.heal(amount)


## 当前生命值。
func get_current_hp() -> float:
	return _stats.current_hp


## 最大生命值。
func get_max_hp() -> float:
	return _stats.max_hp


## 是否已死亡。
func is_dead() -> bool:
	return _is_dead


## 运行时属性副本访问器（战斗系统读取数值、升级应用、HUD 接线均走此处）。
func get_runtime_stats() -> OperatorRuntimeStats:
	return _stats


## 收集经验（供经验物品拾取时调用）。
## 死亡后拒绝；数量非正拒绝。转发给 ExperienceManager 结算（含升级）。
## 返回是否收集成功。
func collect_experience(amount: int) -> bool:
	if _is_dead or amount <= 0:
		return false
	_experience.add_experience(amount)
	return true


## 经验/等级成长组件访问器（装配层用于连接 HUD 信号）。
func get_experience_manager() -> ExperienceManager:
	return _experience


## 自动攻击组件访问器（测试与调试用）。
func get_auto_attack() -> AutoAttackController:
	return _auto_attack


## 装配玩家侧经验拾取区：碰撞形状在代码中新建（避免多实例共享
## 场景内嵌子资源导致半径修改互相污染），半径来自运行时属性。
func _setup_pickup_area() -> void:
	var shape := CircleShape2D.new()
	shape.radius = _stats.pickup_range
	_pickup_shape_node.shape = shape
	if not _pickup_area.area_entered.is_connected(_on_pickup_area_entered):
		_pickup_area.area_entered.connect(_on_pickup_area_entered)


## 拾取范围强化后同步拾取区半径（任何属性变化都触发一次廉价刷新）。
func _update_pickup_radius() -> void:
	var shape := _pickup_shape_node.shape as CircleShape2D
	if shape != null:
		shape.radius = _stats.pickup_range


## PickupArea 检测到经验物品：转交物品的一次性拾取入口。
func _on_pickup_area_entered(area: Area2D) -> void:
	var orb := area as ExperienceOrb
	if orb != null:
		orb.try_collect(self)


## 运行时属性组件的生命变化转发（保持 HUD 装配接线不变）。
func _on_stats_health_changed(current_hp: float, max_hp: float) -> void:
	health_changed.emit(current_hp, max_hp)


## 运行时属性变化：拾取半径需要同步（其余属性表现层自行监听）。
func _on_stats_changed(_stat_name: StringName) -> void:
	_update_pickup_radius()


## 启动受击无敌与闪烁反馈。
func _start_invincibility() -> void:
	_invincible_time_left = INVINCIBLE_DURATION
	_play_invincible_flash()


## 逐帧递减无敌计时，结束时恢复外观。
func _update_invincibility(delta: float) -> void:
	if _invincible_time_left <= 0.0:
		return
	_invincible_time_left -= delta
	if _invincible_time_left <= 0.0:
		_invincible_time_left = 0.0
		_sprite.modulate = Color.WHITE


## 无敌闪烁：透明度脉冲 3 次，总时长约 0.7 秒。
func _play_invincible_flash() -> void:
	var tween := create_tween()
	tween.set_loops(3)
	tween.tween_property(_sprite, "modulate:a", 0.3, 0.116)
	tween.tween_property(_sprite, "modulate:a", 1.0, 0.117)
