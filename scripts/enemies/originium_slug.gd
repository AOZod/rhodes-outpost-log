class_name Enemy
extends CharacterBody2D
## 通用敌人控制器。
##
## 敌人数值完全来自 EnemyData 资源（当前配置为普通源石虫），
## 本脚本不硬编码任何具体敌人特征；新增敌人只需新增资源文件与场景。
## 目标选择（P2-D5）：从 combat_targets 组（玩家 + 已部署支援单位）
## 动态选择当前距离最近的有效目标：
## - 当前目标失效（死亡 / 撤回 / 释放）时立即重新选择；
## - 当前目标仍有效时按 TARGET_REEVALUATE_INTERVAL 周期重评估，
##   且新目标需明显更近（领先 TARGET_SWITCH_ADVANTAGE px）才切换——
##   防止每帧无条件切换导致目标抖动；
## - 接触伤害目标 = 当前追逐目标（同一时刻只对追逐目标结算接触
##   伤害；另一目标同时处于接触区也不会被同一敌人重复伤害）。
## 追逐 AI：按目标当前位置计算归一化方向移动，不含寻路（当前地图无
## 障碍物；不引入 NavigationAgent2D，保留简单追逐逻辑）。
## 物理碰撞（P2-C2.2 / P2-D5）：本体 collision_layer=4、
## collision_mask=21（墙体 1 + 其他敌人 4 + 部署单位 16）——敌人之间
## 经 move_and_slide 互相阻挡、不能完全重叠，追逐同一目标时自然形成
## 拥挤敌群（沿同伴绕行，无附加分离力）；敌人不能穿过部署单位本体；
## 敌人不检测玩家层 2，与玩家之间保持原有关卡关系（本体可穿过玩家，
## 伤害由 ContactArea 独立结算），玩家也不被敌人身体阻挡。
## ContactArea（Area2D）检测玩家层 2 + 部署单位层 16（mask 18）：
## 敌人相撞不产生任何伤害；对非追逐目标的接触不结算。
## 死亡时延迟关闭本体碰撞层：死亡动画中的尸体不再阻挡活敌人移动。
## 接触伤害（P2-C1 周期模型）：ContactArea 检测到当前追逐目标时
## 立即尝试一次伤害，此后每 0.8 秒尝试一次；目标离开接触范围 /
## 更换追逐目标即停止。伤害频率由目标侧全局无敌窗限流（玩家与
## 部署单位各自独立），多个敌人接触共享目标的无敌窗。
## 死亡（P2-C1 语义）：HP 归零立即从 EnemyContainer 注销存活计数，
## 停止移动/接触伤害/被索敌，随后播放 0.15 秒死亡动画并移除节点。
## 初始化时序：推荐 instantiate → initialize(data, target) → add_child；
## 若先 add_child 后 initialize 也可正确工作（双路补齐，逐帧防御）。

## 敌人死亡时发出（每次敌人实例只发出一次；不参与计数，供结算层使用）。
signal died(enemy: Enemy)

## 敌人受到伤害时发出（P2-E7-A）：每次 take_damage 有效结算后发出一次
## （致死与非致死都发；死亡/非正伤害的提前返回不发）。
## 参数为结算后的实际伤害值（敌人无防御公式，amount 原值透传）。
## 供战场浮字层（DamageNumberDisplay）监听——不参与任何数值结算。
signal damaged(enemy: Enemy, amount: float)

## 持续接触伤害的尝试间隔（秒）。首触立即尝试一次，此后按此间隔重试。
const CONTACT_DAMAGE_INTERVAL: float = 0.8
## 目标重评估周期（秒）：当前目标有效时的定期重选频率（防抖）。
const TARGET_REEVALUATE_INTERVAL: float = 0.25
## 目标切换优势阈值（px）：候选目标必须比当前目标近这么多才切换。
const TARGET_SWITCH_ADVANTAGE: float = 16.0

# 运行时状态：由 initialize() 从 EnemyData 拷贝，静态配置与运行状态分离。
var _data: EnemyData
var _target: Node2D
var _current_hp: float = 0.0
var _max_hp: float = 0.0
var _move_speed: float = 0.0
var _contact_damage: float = 0.0
var _is_dead: bool = false
var _ai_enabled: bool = true

# 远程敌人模式（P2-E2）：ranged_attack_damage > 0 时启用——
# 进入 ranged_attack_range 后停止主动接近（保持朝向反馈），
# 攻击行为由挂载在场景上的 RangedAttackController 承担。
var _ranged_mode: bool = false
var _ranged_attack_range: float = 0.0

# 目标选择状态（P2-D5）：动态目标选择开关——仅当 initialize 注入的
# 初始目标位于 combat_targets 组时启用（生产路径玩家总在组内）；
# null 目标 / 组外占位目标保持 P2-C1 静态追逐语义（不追逐 / 按注入
# 目标直线追逐），既有测试夹具行为不变。
var _dynamic_targeting: bool = false
# 目标重评估计时。
var _reevaluate_timer: float = 0.0

# 周期接触伤害状态：接触中的目标引用与计时器（进入接触立即尝试后重置）。
var _contact_target: Node2D = null
var _contact_timer: float = 0.0

@onready var _visual: Sprite2D = $Visual
@onready var _contact_area: Area2D = $ContactArea


func _enter_tree() -> void:
	# 组注册必须在 _enter_tree：EnemyContainer 的 child_entered_tree 信号
	# 在子节点 _ready 之前触发，若在 _ready 里入组会错过计数。
	add_to_group("enemies")


func _ready() -> void:
	if _data == null:
		push_error("Enemy: 未通过 initialize() 配置 EnemyData，敌人保持静止。")
		return
	_apply_visual()
	_contact_area.body_entered.connect(_on_contact_body_entered)
	_contact_area.body_exited.connect(_on_contact_body_exited)


## 明确设置敌人数据与初始追逐目标（通常是玩家）。
## 可在加入 SceneTree 前调用：不访问场景节点；
## 若已在树内（先 add_child 后 initialize 的顺序），补齐视觉初始化。
## 动态目标选择（P2-D5）：初始目标位于 combat_targets 组时启用
## （此后从组内动态维护）；null 或组外目标保持静态追逐语义
## （不追逐 / 按注入目标直线追逐）。
func initialize(data: EnemyData, target: Node2D) -> void:
	_data = data
	_target = target
	_dynamic_targeting = target != null and target.is_in_group("combat_targets")
	_max_hp = data.max_hp
	_current_hp = data.max_hp
	_move_speed = data.move_speed
	_contact_damage = data.contact_damage
	# 远程模式（P2-E2）：伤害大于 0 才启用停止接近语义；
	# 近战敌人（0）保持原追逐行为，既有数据与夹具零影响。
	_ranged_mode = data.ranged_attack_damage > 0.0
	_ranged_attack_range = data.ranged_attack_range
	_apply_visual()


## 生成占位像素纹理。数据与节点都就绪时才执行，可安全重复调用。
## 视觉变体（P2-D2）：EnemyData.visual_variant 为 &"elite" 时使用
## 重甲源石虫精英纹理（更大体型 + 暗红装甲配色）；
## &"fast"（P2-E1）使用快速型源石虫纹理（瘦长体型 + 蓝青配色）；
## 其余用普通源石虫纹理。
func _apply_visual() -> void:
	if _data == null or _visual == null:
		return
	match _data.visual_variant:
		&"elite":
			_visual.texture = PixelArtGenerator.make_elite_slug_texture()
		&"fast":
			_visual.texture = PixelArtGenerator.make_fast_slug_texture()
		&"ranged":
			_visual.texture = PixelArtGenerator.make_ranged_slug_texture()
		_:
			_visual.texture = PixelArtGenerator.make_slug_texture()


## 行动状态开关（由 GameWorld 通过 enemies 组广播）。
## false 时停止追逐、目标选择与周期接触伤害并原地静止
## （恢复行动后若仍处于接触范围，最多 0.8 秒后恢复伤害尝试）。
func set_ai_enabled(enabled: bool) -> void:
	if _is_dead:
		return
	_ai_enabled = enabled
	if not enabled:
		velocity = Vector2.ZERO


func _physics_process(delta: float) -> void:
	if _data == null or _is_dead or not _ai_enabled:
		return
	_update_target(delta)
	_update_contact_damage(delta)
	velocity = _get_chase_direction() * _move_speed
	move_and_slide()


## 目标选择更新（P2-D5，仅动态模式；静态模式保持 P2-C1 注入语义）：
## - 当前目标失效（死亡 / 撤回 / 释放）→ 清除并立即重选；
## - 无目标 → 立即从 combat_targets 组选最近有效目标；
## - 有目标 → 每 TARGET_REEVALUATE_INTERVAL 重评估一次，只有候选
##   比当前目标近 TARGET_SWITCH_ADVANTAGE 以上才切换（防抖）；
## - 目标变更经 _set_chase_target 统一处理（含接触状态重估）。
func _update_target(delta: float) -> void:
	if not _dynamic_targeting:
		return
	if _target != null and not _is_valid_combat_target(_target):
		_target = null
		_set_chase_target(_find_nearest_combat_target(INF))
		return
	if _target == null:
		_set_chase_target(_find_nearest_combat_target(INF))
		return
	_reevaluate_timer -= delta
	if _reevaluate_timer > 0.0:
		return
	_reevaluate_timer = TARGET_REEVALUATE_INTERVAL
	var current_distance := _target.global_position.distance_to(global_position)
	var candidate := _find_nearest_combat_target(
		current_distance - TARGET_SWITCH_ADVANTAGE)
	if candidate != null:
		_set_chase_target(candidate)


## 切换追逐目标（目标变更的统一入口，仅动态模式路径可达）：
## 旧接触目标不是新目标时终止其接触伤害状态；新目标若已处于接触
## 范围（ContactArea 重叠），按首触语义立即建立接触并尝试伤害。
func _set_chase_target(new_target: Node2D) -> void:
	if new_target == _target:
		return
	_target = new_target
	_dynamic_targeting = true
	if _contact_target != null and _contact_target != _target:
		_contact_target = null
		_contact_timer = 0.0
	if _target != null and is_instance_valid(_contact_area) \
			and _contact_area.overlaps_body(_target):
		_contact_target = _target
		_try_contact_damage()
		_contact_timer = CONTACT_DAMAGE_INTERVAL


## 从 combat_targets 组选择距离小于 max_distance 的最近有效目标。
## 无匹配返回 null。有效性 = 有效实例 + 实现存活检查且存活。
func _find_nearest_combat_target(max_distance: float) -> Node2D:
	var nearest: Node2D = null
	var nearest_distance := INF
	for node: Node in get_tree().get_nodes_in_group("combat_targets"):
		var candidate := node as Node2D
		if not _is_valid_combat_target(candidate):
			continue
		var distance := candidate.global_position.distance_to(global_position)
		if distance < max_distance and distance < nearest_distance:
			nearest = candidate
			nearest_distance = distance
	return nearest


## 统一战斗目标有效性检查（鸭子类型：目标须实现 is_dead() -> bool）。
## 玩家与部署单位都有该接口；不依赖具体类型，组内新增目标类型
## 只需提供 is_dead 即可被索敌。
func _is_valid_combat_target(candidate: Node2D) -> bool:
	if candidate == null or not is_instance_valid(candidate):
		return false
	if not candidate.has_method("is_dead"):
		return false
	return not bool(candidate.call("is_dead"))


## 周期接触伤害更新：仅在行动进行中（本函数被 _ai_enabled 拦截）且
## 存在有效接触目标时逐帧计时，计时归零尝试一次伤害并重置间隔。
## 目标失效（死亡 / 释放）即终止该目标的接触伤害尝试。
func _update_contact_damage(delta: float) -> void:
	if _contact_target == null:
		return
	if not _is_valid_combat_target(_contact_target):
		_contact_target = null
		_contact_timer = 0.0
		return
	_contact_timer -= delta
	if _contact_timer <= 0.0:
		_try_contact_damage()
		_contact_timer = CONTACT_DAMAGE_INTERVAL


## 计算朝向目标的归一化追逐方向。
## 目标为空或已从树上移除时返回零向量，不报错、不移动。
## 远程模式（P2-E2）：目标已进入 ranged_attack_range 时返回零向量
## （停止主动接近，不再贴近目标）；朝向反馈照常更新。
func _get_chase_direction() -> Vector2:
	if _target == null or not is_instance_valid(_target):
		return Vector2.ZERO
	var direction := _target.global_position - global_position
	if direction.length_squared() < 0.01:
		return Vector2.ZERO
	var distance := direction.length()
	# 朝向反馈：向左移动时水平翻转贴图。
	_visual.flip_h = direction.x < 0.0
	if _ranged_mode and distance <= _ranged_attack_range:
		return Vector2.ZERO
	return direction / distance


## 通过目标公开受伤接口尝试一次接触伤害（take_damage 签名相容：
## 玩家与部署单位均在内部拦截无敌 / 死亡——多敌共享目标无敌窗的
## 统一入口）。
func _try_contact_damage() -> void:
	# 接触伤害关闭的敌人（P2-E2 远程虫 contact_damage=0）完全不进入
	# 接触伤害链：不调用目标 take_damage、不消耗目标无敌窗——
	# 弹丸是其唯一伤害来源。其他三种敌人伤害大于 0，行为不变。
	if _contact_damage <= 0.0:
		return
	if _is_dead or _contact_target == null:
		return
	if not _is_valid_combat_target(_contact_target):
		return
	_contact_target.call("take_damage", _contact_damage)


## ContactArea 检测到战斗目标本体：建立接触状态并立即尝试一次伤害
##（保持 P2-B"碰上即有反馈"的手感，随后转入周期尝试）。
## 目标分配规则（任务书 D）：
## - 追逐目标优先：有追逐目标时只对追逐目标建立接触——另一战斗目标
##   同时处于接触区也不会被该敌人伤害（接触伤害目标 = 追逐目标）；
## - 无追逐目标（静态模式敌人）对首个接触到的有效目标建立接触
##   （P2-B 语义：接触伤害独立于追逐 AI）；
## - 已有接触目标时不因新目标进入而切换（单通道，不重复扣血）。
func _on_contact_body_entered(body: Node2D) -> void:
	if _is_dead:
		return
	if not body.has_method("take_damage"):
		return
	if not _is_valid_combat_target(body):
		return
	if _target != null and body != _target:
		return
	if _contact_target != null:
		return
	_contact_target = body
	_try_contact_damage()
	_contact_timer = CONTACT_DAMAGE_INTERVAL


## 接触目标离开接触范围：停止周期伤害；追逐目标仍在接触区时按首触
## 语义立即续接（目标切换 / 原目标离开时的无缝重建）。
func _on_contact_body_exited(body: Node2D) -> void:
	if body == _contact_target:
		_contact_target = null
		_contact_timer = 0.0
		if _target != null and _is_valid_combat_target(_target) \
				and is_instance_valid(_contact_area) \
				and _contact_area.overlaps_body(_target):
			_contact_target = _target
			_try_contact_damage()
			_contact_timer = CONTACT_DAMAGE_INTERVAL


## 受到伤害。死亡状态下忽略；伤害值非正时忽略。
## HP 不会低于 0；归零触发 die()；非致命伤害播放受击闪烁。
## P2-E7-A：有效结算后发出 damaged 信号（致死与非致死都发，
## 在 die() 之前——浮字层据此刻敌人仍在树上）。
func take_damage(amount: float) -> void:
	if _is_dead or amount <= 0.0:
		return
	_current_hp = maxf(_current_hp - amount, 0.0)
	damaged.emit(self, amount)
	if _current_hp <= 0.0:
		die()
	else:
		_play_hit_flash()


## 死亡。幂等：重复调用不会重复执行死亡逻辑或重复发出信号。
## 死亡瞬间：
## 1. 立即从 EnemyContainer（父节点）注销存活计数——不等死亡动画结束；
## 2. 停止物理与接触伤害，延迟关闭本体碰撞层（0.15 秒动画期间
##    尸体不再阻挡活敌人移动；ContactArea 已独立关闭）；
## 3. 发出 died 信号（结算层据此生成经验物品等）；
## 4. 播放 0.15 秒死亡动画（白闪消散，P2-E7-C）后 queue_free。
## 父节点不是 EnemyContainer 时（如测试夹具直接挂 root）安全跳过注销。
func die() -> void:
	if _is_dead:
		return
	_is_dead = true
	set_physics_process(false)
	_contact_area.set_deferred("monitoring", false)
	set_deferred("collision_layer", 0)
	_contact_target = null
	_contact_timer = 0.0
	var container := get_parent() as EnemyContainer
	if container != null:
		container.unregister_enemy(self)
	died.emit(self)
	_play_death_animation()


## 当前生命值。
func get_current_hp() -> float:
	return _current_hp


## 是否已死亡。
func is_dead() -> bool:
	return _is_dead


## 当前 AI 是否启用（P2-E2：RangedAttackController 判断攻击冻结用）。
func is_ai_enabled() -> bool:
	return _ai_enabled


## 敌人静态数据访问器（P2-E2：攻击子组件读取远程攻击配置用）。
func get_data() -> EnemyData:
	return _data


## 当前追逐目标访问器（P2-E2：远程攻击子组件复用 Enemy 索敌结果）。
func get_target() -> Node2D:
	return _target


## 击败可获得的经验数量（来自 EnemyData.experience_value）。
func get_experience_value() -> int:
	if _data == null:
		return 0
	return _data.experience_value


## 受击反馈：短暂过曝闪白后复原（简单像素风命中反馈）。
func _play_hit_flash() -> void:
	_visual.modulate = Color(3.0, 3.0, 3.0)
	var tween := create_tween()
	tween.tween_property(_visual, "modulate", Color.WHITE, 0.1)


## 死亡表现：受击白闪高亮 + 短暂缩小并淡出，动画结束后移除节点。
## P2-E7-C：致死瞬间立即过曝白闪（与受击白闪同款 HDR 颜色），
## 随 0.15 秒淡出一并消退——击杀反馈从「缩小消失」增强为「白闪消散」。
## 时序不变：动画总时长保持 0.15 秒（diag_elite 9 帧观察口径不变）。
func _play_death_animation() -> void:
	_visual.modulate = Color(3.0, 3.0, 3.0)
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(self, "scale", Vector2(0.2, 0.2), 0.15)
	tween.tween_property(_visual, "modulate:a", 0.0, 0.15)
	tween.chain().tween_callback(queue_free)
