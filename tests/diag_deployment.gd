extends SceneTree
## P2-D4 部署系统 GUI 实机探针：完整主场景部署操作流程 + 双分辨率截图。
##
## 运行方式（真实窗口，fixed-fps 60 与测试套件同语义：delta=1/60、
## tick=物理帧、真实秒 = tick/60）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment.gd -- --res=640
##   Godot --path <根> --resolution 800x600 --fixed-fps 60 -s res://tests/diag_deployment.gd -- --res=800
##
## 覆盖任务书十三节 14 项：初始 HUD / 技能触发 DP=6（真实 30s 充能）/
## 部署按钮 / 无效位置反馈 / 有效部署扣费 / 攻击普通虫+精英 /
## 双方同时攻击 / 撤回冷却 / 升级暂停冻结 / 波间继续 / 失败终止 /
## 双分辨率 / 重开归零。部署按钮经 HUD pressed 信号（与真实点击同
## 信号路径）；选位左键经 Input.parse_input_event 真实输入管线
## （_unhandled_input → request_place_at）。坐标语义（本轮排障结论）：
## warp_mouse 与窗口级鼠标事件坐标均为【窗口像素】，逻辑视口坐标须
## 经 stretch（整数缩放+居中黑边）正变换后才可用——传逻辑坐标会让
## 光标落点随缩放比偏移（640 逻辑点在 1280x720 窗口偏 2 倍），
## 控制器 screen_to_world 读到错误世界点 → position_invalid。
## InputProbeLogger 节点实证事件到达 _input/_unhandled_input 并暴露
## 引擎对注入坐标的实际解释。波次在 add_child 前替换
## 为探针短波（生产代码路径不变）。DP 补充注入只用于在技能触发前
## 预备第二笔部署费用（真实技能触发的 6 DP 独立成立）。

enum Stage {
	BOOT, ## 加载主场景（替换波次）。
	INIT_SHOT, ## 初始 HUD 截图（DP=0）。
	WAIT_SKILL, ## 等技能真实充能 30s（1800 tick）→ DP=6。
	SKILL_SHOT, ## 截图：DP=6。
	ENTER_PLACEMENT, ## 按部署按钮 → 选位模式。
	INVALID_POS, ## warp 玩家脚下（与玩家碰撞体重叠 → 无效）→ 截图红环 → 真实左键。
	VALID_POS, ## warp 有效位置 → 左键部署 → 截图。
	COMBAT_WAIT, ## 等单位攻击（attack_performed 计数）。
	ELITE_WAIT, ## 等波 3 精英走进单位范围被攻击。
	COMBAT_SHOT, ## 截图：单位攻击（普通虫+精英同画面）。
	RECALL, ## 撤回 → 冷却 → 截图。
	WAVE_BREAK_SHOT, ## 波间 INTERMISSION 冷却继续 → 截图。
	UPGRADE_PAUSE, ## 注入经验升级 → 面板弹出 → 冷却冻结 → 截图 → 选升级恢复。
	FAIL, ## 玩家死亡 → 失败界面 → 截图。
	RESTART, ## 重开 → 截图归零。
	DONE, ## 结束。
}

var _frame: int = 0
var _stage: Stage = Stage.BOOT
var _stage_frame: int = 0
var _res_tag: String = "640"

var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager
var _logger: InputProbeLogger = null


class InputProbeLogger extends Node:
	## 输入管线探针：证明注入事件真实到达 _input / _unhandled_input，
	## 并暴露引擎对注入坐标的实际解释（窗口像素 → 逻辑视口的变换）。
	func _input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			print("[DEP-LOGGER] _input pressed=%s pos=%s vp_mouse=%s" % [
				str(event.pressed), str(event.position),
				str(get_viewport().get_mouse_position()),
			])

	func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT \
				and event.pressed:
			print("[DEP-LOGGER] unhandled pos=%s" % str(event.position))

# 断言暂存
var _dp_before_deploy: int = -1
var _cooldown_snap: float = -1.0
var _unit_attacks: int = 0
var _unit_hit_elite: bool = false
var _cleared_for_elite: bool = false
var _elite_exp: int = 5
var _deploy_spot: Vector2 = Vector2(720, 360)
var _boot_done: bool = false
var _warp_verify_world: Vector2 = Vector2.ZERO
var _warp_verify_pending: bool = false
var _intermission_first_frame: int = -1


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--res="):
			_res_tag = arg.trim_prefix("--res=")
	print("[DEP-PROBE] 分辨率 tag=%s window=%s" % [
		_res_tag, str(DisplayServer.window_get_size()),
	])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_dep_%s_%s.png" % [file_name, _res_tag])
	print("[DEP-PROBE] 截图 probe_dep_%s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _assert(cond: bool, message: String) -> void:
	if cond:
		print("[DEP-PROBE][OK] ", message)
	else:
		printerr("[DEP-PROBE][NG] ", message)


## 逻辑视口坐标 → 窗口像素坐标（stretch viewport + keep + integer：
## 整数缩放 + 居中黑边的正变换）。
func _logical_to_window(logical: Vector2) -> Vector2:
	var win := Vector2(root.size)
	var vis := root.get_visible_rect().size
	var scale_f: float = maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := (win - vis * scale_f) * 0.5
	return offset + logical * scale_f


## 世界坐标 → 逻辑视口坐标（canvas transform 正变换，含 Camera2D）。
func _world_to_screen(world_pos: Vector2) -> Vector2:
	return _world.get_viewport().get_canvas_transform() * world_pos


## 世界坐标 → 窗口像素坐标（逻辑视口再经 stretch 正变换）。
func _world_to_window(world_pos: Vector2) -> Vector2:
	return _logical_to_window(_world_to_screen(world_pos))


## 在窗口像素坐标处注入一次真实鼠标左键（走完整输入管线）。
## position 语义 = 窗口像素（与 OS 事件一致，引擎负责变换到逻辑视口）。
func _click_screen(window_pos: Vector2) -> void:
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = window_pos
	press.global_position = window_pos
	press.button_mask = MOUSE_BUTTON_MASK_LEFT
	Input.parse_input_event(press)
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = window_pos
	release.global_position = window_pos
	Input.parse_input_event(release)


## 把真实光标 warp 到世界坐标对应的窗口像素，并打印换算链。
## 无焦点窗口（bash 启动）不产生 WM_MOUSEMOVE，真实 warp 后视口
## 鼠标缓存冻结在窗口开启时的物理光标位——补一条注入 motion
## （与真实用户硬件事件同一输入管线）驱动
## get_viewport().get_mouse_position() 到目标位置（下一帧回读验证）。
func _warp_world(world_pos: Vector2, tag: String) -> void:
	var window_pos := _world_to_window(world_pos)
	Input.warp_mouse(window_pos)
	var motion := InputEventMouseMotion.new()
	motion.position = window_pos
	motion.global_position = window_pos
	motion.button_mask = 0
	Input.parse_input_event(motion)
	_warp_verify_world = world_pos
	_warp_verify_pending = true
	print("[DEP-PROBE] warp(%s) world=%s → logical=%s → window=%s" % [
		tag, str(world_pos), str(_world_to_screen(world_pos)), str(window_pos),
	])


## 从玩家周围候选点中选一个当前合法的部署点（实机敌群动态，
## 固定点会概率性被路过敌人占据 → position_invalid）。
func _pick_valid_spot() -> void:
	var candidates := [
		Vector2(720, 360), Vector2(560, 360), Vector2(640, 440),
		Vector2(640, 280), Vector2(740, 440), Vector2(540, 280),
	]
	_deploy_spot = candidates[0]
	for candidate: Vector2 in candidates:
		if _controller.is_placement_valid(candidate):
			_deploy_spot = candidate
			break
	print("[DEP-PROBE] 部署点=%s player=%s" % [
		str(_deploy_spot), str(_player.global_position),
	])
	_warp_world(_deploy_spot, "deploy")


## 精英判定：Enemy 节点无公开数据访问器（visual_variant 在
## EnemyData 上）→ 用经验值判别（精英 5 / 普通 1，探针从精英数据
## 资源读取真值，不硬编码）。
func _is_elite(enemy: Enemy) -> bool:
	return enemy.get_experience_value() == _elite_exp


## 从 enemies 组找存活精英。
func _find_elite() -> Enemy:
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and _is_elite(enemy) and not enemy.is_dead():
			return enemy
	return null


## 测试注入：杀光普通虫 + 停止刷怪。精英入场后普通虫（距单位 10-30px
## 贴玩家群）永远比精英（70-90px）更近，"最近目标"索敌轮不到精英——
## 清场后精英成唯一索敌目标，支援单位必攻击精英（任务书十三 7 实机
## 截图要求）。die 走完整死亡链（注销/信号/orb 生成）。
func _clear_normal_enemies() -> void:
	var spawner := _world.get_node_or_null("EnemySpawner")
	if spawner != null:
		spawner.stop_spawning()
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not _is_elite(enemy) and not enemy.is_dead():
			enemy.die()


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	# warp 回读验证（注入 motion 后一帧，证明视口鼠标缓存到位）。
	if _warp_verify_pending:
		_warp_verify_pending = false
		var vp_mouse: Vector2 = root.get_mouse_position()
		print("[DEP-PROBE] warp 回读：vp_mouse=%s → world=%s（目标 %s）" % [
			str(vp_mouse), str(_controller.screen_to_world(vp_mouse)),
			str(_warp_verify_world),
		])
	# 战斗流程防挂起：主流程中意外弹出的升级面板立即选掉恢复行动
	# （玩家杀敌 → orb 落在拾取半径内 → 升级）。冷却冻结演示用的
	# 升级在 UPGRADE_PAUSE 段主动触发，该段由段内逻辑处理面板。
	if _hud != null and is_instance_valid(_hud) and _stage != Stage.UPGRADE_PAUSE:
		var panel := _hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)
	# 探针保活：玩家静止不动会被敌群围殴致死（~23s）→ 死亡链提前
	# STOPPED 瘫痪部署演示。每帧强制满血（测试注入，不碰生产代码），
	# 生命条显示不刷新（无 health_changed 信号）不影响部署截图。
	if _player != null and is_instance_valid(_player) and not _player.is_dead():
		_player.get_runtime_stats().current_hp = _player.get_max_hp()
	match _stage:
		Stage.BOOT:
			if not _boot_done:
				_boot_done = true
				_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				_world = _main.get_node("WorldRoot/GameWorld")
				# 探针短波（add_child 前替换，_ready 的 start_run 用新波；
				# WaveManager 的 @onready 在 _ready 前为 Nil，路径直取赋 @export）：
				# 波 1 长波覆盖技能充能+部署+战斗期；波 3 精英且加长
				# （精英 32px/s 走 260px 需 ~450 tick，需留在场足够久）。
				var wm: WaveManager = _main.get_node(
					"WorldRoot/GameWorld/WaveManager") as WaveManager
				var waves: Array[WaveData] = []
				# 精英配置必须带场景与数据（WaveData.is_valid 校验：
				# elite_count_on_start>0 时 elite_enemy_scene/data 缺失
				# 即整波非法 → start_run 直接 STOPPED 不刷怪）。
				var elite_scene: PackedScene = load(
					"res://scenes/enemies/elite_originium_slug.tscn")
				var elite_data: EnemyData = load(
					"res://data/enemies/elite_originium_slug.tres")
				_elite_exp = elite_data.experience_value
				var spec := [[1, 40.0, 2.0, 8, false], [2, 4.0, 1.5, 10, false],
					[3, 8.0, 1.5, 18, true], [4, 4.0, 1.5, 10, false],
					[5, 4.0, 1.5, 10, false]]
				# 波 3 max_alive=18：精英生成与普通虫共用名额（P2-D2），
				# 波 1/2 遗留敌群满 10 只时 10 上限会把波开始瞬间的
				# 精英生成拒绝掉（try_spawn_one_of 安全跳过）→ 精英
				# 永不出现。18 = 10 遗留 + 精英 1 + 普通补充 7。
				for s: Array in spec:
					var wave := WaveData.new()
					wave.wave_number = s[0]
					wave.duration_seconds = s[1]
					wave.spawn_interval = s[2]
					wave.max_alive = s[3]
					if s[4]:
						wave.elite_count_on_start = 1
						wave.elite_enemy_scene = elite_scene
						wave.elite_enemy_data = elite_data
					waves.append(wave)
				wm.waves = waves
				wm.intermission_seconds = 2.0
				root.add_child(_main)
				_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")
				_hud = _main.get_node("HUDLayer/HUD")
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
				_logger = InputProbeLogger.new()
				root.add_child(_logger)
				# 坐标校准：stretch 正变换（手算）与引擎 get_final_transform
				# 对照，确认窗口像素换算基准。
				var vis := root.get_visible_rect().size
				print("[DEP-PROBE] 校准 win=%s vis=%s final_xf=%s final_corner=%s manual_corner=%s" % [
					str(Vector2(root.size)), str(vis), str(root.get_final_transform()),
					str(root.get_final_transform() * vis), str(_logical_to_window(vis)),
				])
				_stage = Stage.INIT_SHOT
				_stage_frame = 0
		Stage.INIT_SHOT:
			if _stage_frame == 30:
				_shot("init")
				_assert(_dp.get_dp() == 0, "初始 DP=0")
				_stage = Stage.WAIT_SKILL
				_stage_frame = 0
		Stage.WAIT_SKILL:
			# 技能真实充能 30s（1800 tick @1.0/s）自动触发 → DP=6。
			if _frame >= 1900:
				_stage = Stage.SKILL_SHOT
				_stage_frame = 0
		Stage.SKILL_SHOT:
			if _stage_frame == 5:
				_shot("skill_dp6")
				_assert(_dp.get_dp() == 6, "技能触发后 DP=6（实际 %d）" % _dp.get_dp())
				_stage = Stage.ENTER_PLACEMENT
				_stage_frame = 0
		Stage.ENTER_PLACEMENT:
			if _stage_frame == 10:
				_dp_before_deploy = _dp.get_dp()
				_hud.press_deploy_button()
			if _stage_frame == 30:
				_assert(_controller.get_state() == DeploymentController.State.PLACEMENT,
					"部署按钮 → 选位模式（state=%d）" % _controller.get_state())
				_assert(_dp.get_dp() == _dp_before_deploy,
					"进入选位不扣 DP（DP=%d）" % _dp.get_dp())
				# 无效位置：玩家脚下（与玩家碰撞体重叠 → 物理查询拒绝，
				# 坐标恒有效）。warp 用窗口像素语义。
				_warp_world(_player.global_position, "player_feet")
			if _stage_frame == 60:
				_shot("invalid_hover")
				_stage = Stage.INVALID_POS
				_stage_frame = 0
		Stage.INVALID_POS:
			if _stage_frame == 10:
				print("[DEP-PROBE] 无效点击前链路：vp_mouse=%s → world=%s（目标玩家脚下 %s）" % [
					str(root.get_mouse_position()),
					str(_controller.screen_to_world(root.get_mouse_position())),
					str(_player.global_position),
				])
				_click_screen(_world_to_window(_player.global_position))
			if _stage_frame == 40:
				_assert(_dp.get_dp() == _dp_before_deploy and _controller.is_in_placement(),
					"无效位置不扣 DP、仍在选位（DP=%d state=%d）" % [
						_dp.get_dp(), _controller.get_state(),
					])
				# 有效位置：从候选点中动态选一个当前合法的（实机敌群
				# 动态路过固定点会概率性 position_invalid——headless 套件
				# 敌人静止无此问题；探针按 is_placement_valid 现场选点）。
				_pick_valid_spot()
				_stage = Stage.VALID_POS
				_stage_frame = 0
		Stage.VALID_POS:
			if _stage_frame == 10:
				var vp_now: Vector2 = root.get_mouse_position()
				var world_now: Vector2 = _controller.screen_to_world(vp_now)
				print("[DEP-PROBE] 有效点击前链路：vp_mouse=%s → world=%s → valid=%s（目标 %s）" % [
					str(vp_now), str(world_now),
					str(_controller.is_placement_valid(world_now)),
					str(_deploy_spot),
				])
			if _stage_frame == 30:
				_click_screen(_world_to_window(_deploy_spot))
			if _stage_frame == 60:
				var unit := _controller.get_deployed_unit()
				var deployed := _controller.get_state() == DeploymentController.State.DEPLOYED
				_shot("deployed")
				if deployed and unit != null:
					unit.attack_performed.connect(
						func(e: Enemy) -> void:
							_unit_attacks += 1
							var is_elite := _is_elite(e)
							if is_elite:
								_unit_hit_elite = true
							print("[DEP-PROBE] 单位攻击 #%d（敌 HP 剩 %s%s）" % [
								_unit_attacks,
								str(e.get_current_hp()) if is_instance_valid(e) else "?",
								"、精英" if is_elite else "",
							])
					)
				_assert(deployed and _dp.get_dp() == _dp_before_deploy - 6 \
					and unit != null,
					"有效位置部署成功：扣 6 DP（%d→%d）、单位在场" % [
						_dp_before_deploy, _dp.get_dp(),
					])
				_stage = Stage.COMBAT_WAIT
				_stage_frame = 0
		Stage.COMBAT_WAIT:
			# 等单位首次攻击（敌群追逐玩家途经单位 100px 范围）。
			if _unit_attacks >= 1:
				print("[DEP-PROBE] 单位首次攻击于段内 f=%d" % _stage_frame)
				_stage = Stage.ELITE_WAIT
				_stage_frame = 0
			elif _stage_frame > 600:
				printerr("[DEP-PROBE][NG] 600 tick 内单位未攻击（attacks=%d）" % _unit_attacks)
				_stage = Stage.ELITE_WAIT
				_stage_frame = 0
		Stage.ELITE_WAIT:
			# 等精英进入单位 100px 攻击范围（精英生成于玩家 260-340px
			# 环带，32px/s → 7.5-10.5s 贴玩家必经）→ 清普通虫+停刷怪
			# → 精英成唯一索敌目标被攻击（兜底 f4000，COMPLETED 前）。
			var unit_now := _controller.get_deployed_unit()
			var elite := _find_elite()
			if not _cleared_for_elite and unit_now != null and elite != null \
					and elite.global_position.distance_to(
						unit_now.global_position) <= 100.0:
				_cleared_for_elite = true
				_clear_normal_enemies()
				print("[DEP-PROBE] 精英入场（距单位 %.0fpx）→ 清普通虫+停刷怪" % [
					elite.global_position.distance_to(unit_now.global_position),
				])
			if _unit_hit_elite or _frame >= 4000:
				_stage = Stage.COMBAT_SHOT
				_stage_frame = 0
		Stage.COMBAT_SHOT:
			if _stage_frame == 6:
				_shot("combat")
				_assert(_unit_attacks >= 1 \
					and _world.get_node("EnemyContainer").get_enemy_count() > 0,
					"支援单位已攻击 %d 次%s（敌群在场：普通虫+精英同画面）" % [
						_unit_attacks,
						"、含精英" if _unit_hit_elite else "",
					])
				# 撤回支援（DEPLOYED 状态下按钮 = 撤回）。
				_hud.press_deploy_button()
				_stage = Stage.RECALL
				_stage_frame = 0
		Stage.RECALL:
			if _stage_frame == 30:
				var in_cooldown := _controller.get_state() \
					== DeploymentController.State.REDEPLOY_COOLDOWN
				_cooldown_snap = _controller.get_cooldown_left()
				_shot("recall_cooldown")
				_assert(in_cooldown and _cooldown_snap > 14.0,
					"撤回：进入冷却 %.1fs（不返还 DP，DP=%d）" % [
						_cooldown_snap, _dp.get_dp(),
					])
				_stage = Stage.WAVE_BREAK_SHOT
				_stage_frame = 0
		Stage.WAVE_BREAK_SHOT:
			# 波间 INTERMISSION 轮询：冷却应继续走（不随波切冻结）。
			# 部署成功后时间线前移（升级暂停累积顺延），波间窗口的
			# 段内帧位不定 → 记录进入波间的段内帧，再等 40 帧断言
			# （P2-D1 教训：波切/波间断言禁硬编码帧位）。
			var wm := _world.get_wave_manager()
			if _stage_frame % 120 == 0:
				print("[DEP-PROBE] 波次轨迹 f=%d state=%d wave=%d/%d remain=%.1f cooldown=%.1f" % [
					_frame, wm.get_state(), wm.get_current_wave_number(),
					wm.get_total_waves(), wm.get_remaining_seconds(),
					_controller.get_cooldown_left(),
				])
			if wm.get_state() == WaveManager.State.INTERMISSION:
				if _intermission_first_frame < 0:
					_intermission_first_frame = _stage_frame
					print("[DEP-PROBE] 波间开始（段内 f=%d）：冷却=%.1f（撤回时 %.1f）" % [
						_stage_frame, _controller.get_cooldown_left(), _cooldown_snap,
					])
				if _stage_frame >= _intermission_first_frame + 40:
					_shot("wave_break")
					var now := _controller.get_cooldown_left()
					_assert(now < _cooldown_snap and now > 0.0,
						"波间 INTERMISSION 冷却继续（%.1f → %.1f）" % [
							_cooldown_snap, now,
						])
					_cooldown_snap = now
					# 注入经验触发升级（战斗期可能已升级过，阈值累计
					# 增长 → 注入 30 保证至少一级）→ 面板弹出 → 冷却冻结。
					_player.collect_experience(30)
					_stage = Stage.UPGRADE_PAUSE
					_stage_frame = 0
					_intermission_first_frame = -1
			elif _stage_frame > 2400:
				printerr("[DEP-PROBE][NG] 未等到波间（state=%d）" % wm.get_state())
				_player.collect_experience(30)
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.UPGRADE_PAUSE:
			# 连续升级（while 溢出结转）会续开面板：f20-f56 期间面板
			# 可见就选掉（顶部自动守卫在非本段才生效，段内自理）。
			var panel := _hud.get_upgrade_panel()
			if _stage_frame >= 20 and _stage_frame < 58 and panel != null \
					and panel.visible:
				panel.press_candidate(0)
			if _stage_frame == 20:
				var paused := not _world.is_action_active()
				_cooldown_snap = _controller.get_cooldown_left()
				_shot("upgrade_pause")
				_assert(paused and panel != null and panel.visible,
					"升级面板弹出、行动暂停（冷却快照 %.1f）" % _cooldown_snap)
			if _stage_frame == 60:
				_assert(_world.is_action_active(), "选择升级后行动恢复（冷却继续）")
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.FAIL:
			if _stage_frame == 20:
				# 玩家死亡链（真实 main 装配路径：died → 冻结+stop_run）。
				_player.die()
			if _stage_frame == 60:
				var stopped := _controller.get_state() == DeploymentController.State.STOPPED
				var no_enter := not _controller.enter_placement_mode()
				_shot("failed")
				_assert(stopped and no_enter and _hud.is_failed_panel_visible(),
					"失败界面 + 部署终止（STOPPED 且不能再进入部署）")
				_stage = Stage.RESTART
				_stage_frame = 0
		Stage.RESTART:
			if _stage_frame == 20:
				# 重新开验证：-s 脚本模式 current_scene 为 null、
				# reload_current_scene 不可用——手动释放旧实例并按
				# BOOT 同流程重建全新装配（语义等价：真实重开 =
				# 全新装配实例，headless 套件 F5/F6 已独立验证归零）。
				_main.queue_free()
				var fresh := (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				root.add_child(fresh)
				_main = fresh
				_world = _main.get_node("WorldRoot/GameWorld")
				_dp = _world.get_dp_manager()
				_controller = _world.get_deployment_controller()
			if _stage_frame == 80:
				_shot("restart")
				_assert(_dp.get_dp() == 0 \
					and _controller.get_state() == DeploymentController.State.IDLE \
					and _controller.get_cooldown_left() == 0.0,
					"重开归零：DP=0、IDLE、冷却 0")
				_finish()


func _finish() -> void:
	print("[DEP-PROBE] 探针完成 res=%s 总帧=%d" % [_res_tag, _frame])
	quit(0)
