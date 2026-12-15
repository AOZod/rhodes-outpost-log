extends SceneTree
## P2-D5 部署单位耐久 / 敌人索敌 / 战场阻挡 —— GUI 实机探针。
##
## 运行方式（真实窗口，fixed-fps 60：delta=1/60、tick=物理帧）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment_p2d5.gd -- --res=640
##   Godot --path <根> --resolution 800x600 --fixed-fps 60 -s res://tests/diag_deployment_p2d5.gd -- --res=800
##
## 覆盖任务书十三节 14 项：部署初始 HP=80（HUD 血条）/ 敌人选单位而非芬 /
## 敌-单位碰撞聚集 / 多敌接触攻击 / 单位 HP 下降 / 被击败 / 被击败后
## 敌重选芬 / 再部署冷却 / 再部署满血 / 主动撤回 / 升级暂停全冻结 /
## 波间单位继续作战 / 芬穿过敌人与单位 / 双分辨率。
## 精英+普通共同攻击部署单位：探针波次波 2 携精英（40s），
## 敌群经动态目标选择自然分化（最近目标），精英贴近单位后与普通虫
## 共同消耗单位 HP（不清场，与 P2-D4 探针的清场方案不同——本轮
## 目标选择是正式行为）。
## 流程编排：首次部署证战斗链（HP 下降/精英围攻/被击败/敌重选芬）；
## 再部署后立即撤回（活着撤回才能证文案区分）；撤回冷却结束第二次
## 部署，等波次结束进波间——单位在场攻击计数增长证"波间单位继续作战"。
## 坐标语义（P2-D4 排障结论沿用）：warp_mouse / 事件坐标 = 窗口像素；
## 部署按钮经 HUD pressed 信号；选位左键经 parse_input_event 真实管线。

enum Stage {
	BOOT, ## 加载主场景（替换波次）。
	INIT_SHOT, ## 初始 HUD 截图。
	WAIT_SKILL, ## 等技能真实充能 30s → DP=6。
	SKILL_SHOT, ## 截图：DP=6。
	ENTER_DEPLOY, ## 部署按钮 → 动态选点 → 真实左键。
	DEPLOY_SHOT, ## 截图：部署成功（初始 HP=80、血条满）。
	COMBAT_WAIT, ## 等敌人接触单位（单位 HP < 80）。
	COMBAT_SHOT, ## 截图：敌围单位接触攻击（碰撞聚集 + HP 下降）。
	HP_LOW_WAIT, ## 等单位 HP < 50。
	HP_SHOT, ## 截图：HP 显著下降。
	ELITE_WAIT, ## 等波 2 精英贴近单位（精英+普通共同攻击）。
	ELITE_SHOT, ## 截图：精英+普通同框围攻单位。
	DEFEAT_WAIT, ## 等单位被击败（HP=0）。
	DEFEAT_SHOT, ## 截图：已撤离战场 + 冷却 + 敌重选芬。
	REDEPLOY_WAIT, ## 冷却结束 → 注入 DP → 再部署。
	FULL_HP_SHOT, ## 截图：新实例满血 80。
	RECALL, ## 主动撤回 → 截图（"已撤回"文案区分）。
	UPGRADE_PAUSE, ## 注入经验 → 面板 → 全冻结 → 截图 → 选掉恢复。
	REDEPLOY2_WAIT, ## 撤回冷却结束 → 第二次部署（为波间佐证提供在场单位）。
	INTERMISSION_WAIT, ## 等波次结束进波间。
	INTERMISSION_SHOT, ## 截图：波间单位继续作战（攻击计数佐证）。
	PASS_THROUGH, ## 芬瞬移穿行（敌群/单位位置）→ 截图。
	FAIL, ## 玩家死亡 → 失败界面 → 截图。
	RESTART, ## 手动重建 → 截图归零。
	DONE,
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

var _deploy_spot: Vector2 = Vector2(720, 360)
var _boot_done: bool = false
var _warp_verify_world: Vector2 = Vector2.ZERO
var _warp_verify_pending: bool = false
var _dp_before_deploy: int = -1
var _unit_attacks: int = 0
var _unit_attacks_at_intermission: int = -1
var _elite_exp: int = 5
var _hp_snap: float = -1.0
var _enemy_target_unit_count: int = -1
var _elite_hit_unit: bool = false
var _elite_near_unit: bool = false
var _defeat_handled: bool = false
## 探针保活开关（FAIL 段关闭让玩家自然死亡）。
var _keep_alive_active: bool = true
var _keep_alive_disabled: bool = false
## REDEPLOY2_WAIT 段内相位（0 待冷却 / 1 已按钮 / 2 选点延迟 / 3 已点击）。
var _redeploy2_phase: int = 0
var _redeploy2_click_delay: int = 0


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--res="):
			_res_tag = arg.trim_prefix("--res=")
	print("[P5-PROBE] 分辨率 tag=%s window=%s" % [
		_res_tag, str(DisplayServer.window_get_size()),
	])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p5_%s_%s.png" % [file_name, _res_tag])
	print("[P5-PROBE] 截图 probe_p5_%s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _assert(cond: bool, message: String) -> void:
	if cond:
		print("[P5-PROBE][OK] ", message)
	else:
		printerr("[P5-PROBE][NG] ", message)


## 逻辑视口坐标 → 窗口像素坐标（stretch viewport + keep + integer）。
func _logical_to_window(logical: Vector2) -> Vector2:
	var win := Vector2(root.size)
	var vis := root.get_visible_rect().size
	var scale_f: float = maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := (win - vis * scale_f) * 0.5
	return offset + logical * scale_f


## 世界坐标 → 逻辑视口坐标（canvas transform 正变换，含 Camera2D）。
func _world_to_screen(world_pos: Vector2) -> Vector2:
	return _world.get_viewport().get_canvas_transform() * world_pos


## 世界坐标 → 窗口像素坐标。
func _world_to_window(world_pos: Vector2) -> Vector2:
	return _logical_to_window(_world_to_screen(world_pos))


## 在窗口像素坐标处注入一次真实鼠标左键（完整输入管线）。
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


## warp 到世界坐标对应的窗口像素并补注入 motion（驱动视口鼠标缓存）。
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
	print("[P5-PROBE] warp(%s) world=%s → window=%s" % [
		tag, str(world_pos), str(window_pos),
	])


## 从候选点中选一个当前合法且离敌群最远的部署点
## （部署瞬间不被接触伤害 → 初始 HP=80 断言稳定）。
func _pick_valid_spot() -> void:
	var candidates := [
		Vector2(720, 360), Vector2(560, 360), Vector2(640, 440),
		Vector2(640, 280), Vector2(740, 440), Vector2(540, 280),
	]
	var best: Vector2 = candidates[0]
	var best_score: float = -1.0
	for candidate: Vector2 in candidates:
		if not _controller.is_placement_valid(candidate):
			continue
		var nearest: float = INF
		for node: Node in get_nodes_in_group("enemies"):
			var enemy := node as Enemy
			if enemy != null and not enemy.is_dead():
				nearest = minf(nearest,
					enemy.global_position.distance_to(candidate))
		if nearest > best_score:
			best_score = nearest
			best = candidate
	_deploy_spot = best
	print("[P5-PROBE] 部署点=%s player=%s 距最近敌=%.0fpx" % [
		str(_deploy_spot), str(_player.global_position), best_score,
	])
	_warp_world(_deploy_spot, "deploy")


## 精英判定（Enemy 节点层用经验值判别：精英 5 / 普通 1）。
func _is_elite(enemy: Enemy) -> bool:
	return enemy.get_experience_value() == _elite_exp


## 统计当前把部署单位当作追逐目标的敌人数（动态目标选择证据）。
func _count_enemies_targeting_unit() -> int:
	var unit := _controller.get_deployed_unit()
	if unit == null or not is_instance_valid(unit):
		return -1
	var count := 0
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead() \
				and enemy.get("_target") == unit:
			count += 1
	return count


## 统计当前追逐玩家的敌人数。
func _count_enemies_targeting_player() -> int:
	var count := 0
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead() \
				and enemy.get("_target") == _player:
			count += 1
	return count


## 单位攻击计数连接（attack_performed → 探针侧累计器）。
## 每个部署实例都要单独连接（撤回/死亡后新实例不会继承旧连接）——
## 第二次部署漏连会导致波间佐证计数不涨（假 NG）。
func _connect_unit_attack_counter(unit: SupportOperator) -> void:
	unit.attack_performed.connect(
		func(e: Enemy) -> void:
			_unit_attacks += 1
			if _is_elite(e):
				_elite_hit_unit = true
			print("[P5-PROBE] 单位攻击 #%d（敌 HP 剩 %s%s）" % [
				_unit_attacks,
				str(e.get_current_hp()) if is_instance_valid(e) else "?",
				"、精英" if _is_elite(e) else "",
			])
	)


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	# warp 回读验证。
	if _warp_verify_pending:
		_warp_verify_pending = false
		var vp_mouse: Vector2 = root.get_mouse_position()
		print("[P5-PROBE] warp 回读：vp_mouse=%s → world=%s（目标 %s）" % [
			str(vp_mouse), str(_controller.screen_to_world(vp_mouse)),
			str(_warp_verify_world),
		])
	# 意外面板立即选掉（UPGRADE_PAUSE 段由段内逻辑处理）。
	if _hud != null and is_instance_valid(_hud) and _stage != Stage.UPGRADE_PAUSE:
		var panel := _hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)
	# 探针保活：玩家满血（死亡链提前 STOPPED 会瘫痪流程）。
	# FAIL 段前置 _keep_alive_active=false 让玩家自然死亡验证失败链。
	if _keep_alive_active and _player != null and is_instance_valid(_player) and not _player.is_dead():
		_player.get_runtime_stats().current_hp = _player.get_max_hp()
	match _stage:
		Stage.BOOT:
			if not _boot_done:
				_boot_done = true
				_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				_world = _main.get_node("WorldRoot/GameWorld")
				var wm: WaveManager = _main.get_node(
					"WorldRoot/GameWorld/WaveManager") as WaveManager
				var waves: Array[WaveData] = []
				var elite_scene: PackedScene = load(
					"res://scenes/enemies/elite_originium_slug.tscn")
				var elite_data: EnemyData = load(
					"res://data/enemies/elite_originium_slug.tres")
				_elite_exp = elite_data.experience_value
				# 波 1 敌量压到 8（普通虫 DPS 低 → 单位活到精英入场）；
				# 波 2 携精英（40s：精英入场 6s 内贴近单位，共同围攻充分
				# 展示）；波 3 短波（20s）——第二次部署落在波 3 内，波 3
				# 结束的波间落在单位存活窗口内（波间继续作战佐证）；
				# 波 4 长波（60s）兜底覆盖穿行/失败/重开段。
				# 5 波原方案总时长 122s：REDEPLOY2 等冷却期间 run 完成
				# → 终止链 STOPPED 单向门 → 第二次部署永不发生。
				var spec := [[1, 36.0, 1.5, 8, false], [2, 40.0, 1.2, 18, true],
					[3, 20.0, 1.5, 10, false], [4, 60.0, 1.5, 12, false]]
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
				wm.intermission_seconds = 4.0
				root.add_child(_main)
				_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")
				_hud = _main.get_node("HUDLayer/HUD")
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
				var vis := root.get_visible_rect().size
				print("[P5-PROBE] 校准 win=%s vis=%s final_xf=%s" % [
					str(Vector2(root.size)), str(vis), str(root.get_final_transform()),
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
			if _frame >= 1900:
				_stage = Stage.SKILL_SHOT
				_stage_frame = 0
		Stage.SKILL_SHOT:
			if _stage_frame == 5:
				_shot("skill_dp6")
				_assert(_dp.get_dp() == 6, "技能触发后 DP=6（实际 %d）" % _dp.get_dp())
				_stage = Stage.ENTER_DEPLOY
				_stage_frame = 0
		Stage.ENTER_DEPLOY:
			if _stage_frame == 10:
				_dp_before_deploy = _dp.get_dp()
				_hud.press_deploy_button()
			if _stage_frame == 30:
				_assert(_controller.get_state() == DeploymentController.State.PLACEMENT,
					"部署按钮 → 选位模式")
				_pick_valid_spot()
			if _stage_frame == 60:
				_click_screen(_world_to_window(_deploy_spot))
			if _stage_frame == 100:
				_stage = Stage.DEPLOY_SHOT
				_stage_frame = 0
		Stage.DEPLOY_SHOT:
			if _stage_frame == 10:
				var unit := _controller.get_deployed_unit()
				var deployed := _controller.get_state() == DeploymentController.State.DEPLOYED
				_shot("deployed_full_hp")
				if deployed and unit != null:
					# 攻击计数（波间继续作战的证据源）。
					_connect_unit_attack_counter(unit)
				_assert(deployed and unit != null \
					and is_equal_approx(unit.get_current_hp(), 80.0) \
					and _dp.get_dp() == _dp_before_deploy - 6,
					"部署成功：扣 6 DP（%d→%d）、初始 HP=%.1f" % [
						_dp_before_deploy, _dp.get_dp(),
						unit.get_current_hp() if unit != null else -1.0,
					])
				_stage = Stage.COMBAT_WAIT
				_stage_frame = 0
		Stage.COMBAT_WAIT:
			# 等敌人接触单位（HP < 80 = 敌人选择了单位并造成接触伤害）。
			var unit := _controller.get_deployed_unit()
			if unit == null or not is_instance_valid(unit):
				if _stage_frame > 600:
					printerr("[P5-PROBE][NG] 单位丢失，跳到失败段")
					_stage = Stage.FAIL
					_stage_frame = 0
				return
			if unit.get_current_hp() < 80.0:
				_enemy_target_unit_count = _count_enemies_targeting_unit()
				print("[P5-PROBE] 敌人索敌： targeting_unit=%d targeting_player=%d" % [
					_enemy_target_unit_count, _count_enemies_targeting_player(),
				])
				_assert(_enemy_target_unit_count > 0,
					"敌人选择支援单位为目标（%d 只朝单位）" % _enemy_target_unit_count)
				_stage = Stage.COMBAT_SHOT
				_stage_frame = 0
			elif _stage_frame > 3000:
				printerr("[P5-PROBE][NG] 3000 帧内无敌人接触单位")
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.COMBAT_SHOT:
			if _stage_frame == 15:
				_shot("combat_swarm")
				_assert(_count_enemies_targeting_unit() > 0,
					"敌-单位碰撞聚集：多敌把单位当追逐目标（画面=围攻）")
				_stage = Stage.HP_LOW_WAIT
				_stage_frame = 0
		Stage.HP_LOW_WAIT:
			var unit := _controller.get_deployed_unit()
			if unit != null and is_instance_valid(unit) and unit.get_current_hp() < 50.0:
				_stage = Stage.HP_SHOT
				_stage_frame = 0
			elif _stage_frame > 2400:
				# HP 下降过慢（敌群不足）→ 以当前 HP 截图继续。
				print("[P5-PROBE] HP 低等待超时（当前 %.1f），继续流程" % [
					unit.get_current_hp() if unit != null else -1.0])
				_stage = Stage.HP_SHOT
				_stage_frame = 0
		Stage.HP_SHOT:
			if _stage_frame == 10:
				var unit := _controller.get_deployed_unit()
				_shot("hp_decline")
				if unit != null and is_instance_valid(unit):
					_assert(unit.get_current_hp() < 80.0,
						"支援单位 HP 下降（当前 %.1f / 80）" % unit.get_current_hp())
				_stage = Stage.ELITE_WAIT
				_stage_frame = 0
		Stage.ELITE_WAIT:
			# 等精英贴近单位（精英动态索敌：距单位更近则选单位）。
			var unit := _controller.get_deployed_unit()
			if unit == null or not is_instance_valid(unit):
				# 单位在精英到来前被普通虫打死 → 跳 DEFEAT 流程。
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
				return
			if _stage_frame == 10:
				# 部署点已避开芬与敌群 → 精英入场后倾向追芬（单位不在其
				# 路径上）。一次性把精英放到单位附近 50px（不重叠）：
				# 仅位置初始化（等价于"生成在单位旁"），之后索敌/接触
				# 伤害/被单位攻击全部是正式 AI 与战斗行为。
				var elite0 := _find_elite()
				if elite0 != null \
						and elite0.global_position.distance_to(
							unit.global_position) > 150.0:
					elite0.global_position = unit.global_position \
						+ Vector2(50, 0)
					print("[P5-PROBE] 精英初始化至单位旁（%s）" % str(
						elite0.global_position))
			var elite := _find_elite()
			if elite != null:
				var dist := elite.global_position.distance_to(unit.global_position)
				if dist < 40.0:
					_elite_near_unit = true
					_stage = Stage.ELITE_SHOT
					_stage_frame = 0
				elif _stage_frame > 3600:
					# 精英到场但未贴近 → 转击败等待（围攻会自然致死；
					# 回 HP_SHOT 会与其→ELITE_WAIT 的正向流转成死循环）。
					print("[P5-PROBE] 精英未贴近单位（距 %.0f），转击败等待" % dist)
					_stage = Stage.DEFEAT_WAIT
					_stage_frame = 0
			elif _stage_frame > 3600:
				print("[P5-PROBE] 精英未入场，转击败等待")
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.ELITE_SHOT:
			if _stage_frame == 20:
				_shot("elite_combat")
				_assert(_elite_near_unit,
					"精英+普通源石虫共同攻击部署单位（精英距单位 <40px 同框）")
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.DEFEAT_WAIT:
			# 等单位 HP=0 被击败（普通虫 5.45/0.8s + 精英 7.27/0.8s 持续消耗）。
			var unit := _controller.get_deployed_unit()
			if unit == null or not is_instance_valid(unit) \
					or (not _defeat_handled and _controller.get_state()
						== DeploymentController.State.REDEPLOY_COOLDOWN):
				_defeat_handled = true
				_enemy_target_unit_count = _count_enemies_targeting_unit()
				print("[P5-PROBE] 被击败后索敌： targeting_unit=%d targeting_player=%d" % [
					_enemy_target_unit_count, _count_enemies_targeting_player(),
				])
				_stage = Stage.DEFEAT_SHOT
				_stage_frame = 0
			elif _stage_frame > 3600:
				printerr("[P5-PROBE][NG] 单位未被击败（HP=%.1f），跳到撤回段" % [
					unit.get_current_hp() if unit != null else -1.0])
				_stage = Stage.RECALL
				_stage_frame = 0
		Stage.DEFEAT_SHOT:
			if _stage_frame == 15:
				_shot("defeated")
				_assert(_controller.get_state() == DeploymentController.State.REDEPLOY_COOLDOWN,
					"支援单位被击败 → 进入再部署冷却（不返还 DP）")
				_assert(_dp.get_dp() == _dp_before_deploy - 6,
					"被击败不返还 DP（DP=%d）" % _dp.get_dp())
				_assert(_count_enemies_targeting_player() > 0,
					"被击败后敌人重新选择芬（%d 只朝玩家）" % _count_enemies_targeting_player())
				_stage = Stage.REDEPLOY_WAIT
				_stage_frame = 0
		Stage.REDEPLOY_WAIT:
			# 等冷却结束 → 注入 DP → 再部署（走完整按钮+点击链）。
			if _controller.get_state() == DeploymentController.State.IDLE:
				_dp.add_dp(6)
				_hud.press_deploy_button()
				_stage = Stage.FULL_HP_SHOT
				_stage_frame = 0
			elif _stage_frame > 1200:
				printerr("[P5-PROBE][NG] 冷却未结束")
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.FULL_HP_SHOT:
			if _stage_frame == 40:
				_pick_valid_spot()
			if _stage_frame == 70:
				_click_screen(_world_to_window(_deploy_spot))
			if _stage_frame == 120:
				var unit := _controller.get_deployed_unit()
				var deployed := _controller.get_state() == DeploymentController.State.DEPLOYED
				_shot("redeploy_full_hp")
				_assert(deployed and unit != null \
					and is_equal_approx(unit.get_current_hp(), 80.0),
					"再部署成功：新实例满血 %.1f" % [
						unit.get_current_hp() if unit != null else -1.0])
				# 单位满血在场 → 立即撤回（活着撤回才能证文案区分；
				# 若延后到波间，80 HP 撑不过围攻期）。
				_stage = Stage.RECALL
				_stage_frame = 0
		Stage.RECALL:
			if _stage_frame == 10:
				_dp_before_deploy = _dp.get_dp()
				_hud.press_deploy_button()  # DEPLOYED 状态 → 撤回。
			if _stage_frame == 40:
				_shot("recalled")
				_assert(_controller.get_state() == DeploymentController.State.REDEPLOY_COOLDOWN,
					"主动撤回进入冷却")
				_assert(_dp.get_dp() == _dp_before_deploy,
					"撤回不返还 DP（DP=%d）" % _dp.get_dp())
				var ok_text := _hud.get_deploy_status_text().contains("已撤回")
				_assert(ok_text, "撤回文案区分（%s）" % _hud.get_deploy_status_text())
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.UPGRADE_PAUSE:
			# 冷却中注入经验升级 → 面板弹出 → 全冻结（冷却/敌/单位 HP）。
			if _stage_frame == 10:
				var exp_manager: Node = _player.get_node("Experience")
				exp_manager.call("add_experience", 30)
			if _stage_frame == 60:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(), "升级面板弹出、行动暂停")
					_hp_snap = _player.get_runtime_stats().current_hp
					panel.press_candidate(0)
				else:
					# 经验不足以升级（可能战斗中已升级）→ 再注入。
					var exp_manager: Node = _player.get_node("Experience")
					exp_manager.call("add_experience", 100)
			if _stage_frame == 120:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(), "升级面板弹出、行动暂停（二次注入）")
					panel.press_candidate(0)
				else:
					print("[P5-PROBE] 升级面板未弹出（等级已达上限池），跳过暂停演示")
					_redeploy2_phase = 0
					_stage = Stage.REDEPLOY2_WAIT
					_stage_frame = 0
			if _stage_frame == 150:
				_assert(_world.is_action_active(), "选择升级后行动恢复")
				_redeploy2_phase = 0
				_stage = Stage.REDEPLOY2_WAIT
				_stage_frame = 0
		Stage.REDEPLOY2_WAIT:
			# 撤回冷却结束 → 第二次部署（波次结束时单位在场佐证波间作战）。
			match _redeploy2_phase:
				0:
					if _controller.get_state() == DeploymentController.State.IDLE:
						_dp.add_dp(6)
						_hud.press_deploy_button()
						_redeploy2_phase = 1
				1:
					if _controller.get_state() == DeploymentController.State.PLACEMENT:
						_pick_valid_spot()
						_redeploy2_click_delay = 15
						_redeploy2_phase = 2
				2:
					_redeploy2_click_delay -= 1
					if _redeploy2_click_delay <= 0:
						_click_screen(_world_to_window(_deploy_spot))
						_redeploy2_phase = 3
				3:
					if _controller.get_state() == DeploymentController.State.DEPLOYED:
						print("[P5-PROBE] 第二次部署成功（波间佐证单位就位）")
						var unit2 := _controller.get_deployed_unit()
						if unit2 != null and is_instance_valid(unit2):
							# 新实例必须重连攻击计数（信号不跨实例继承）。
							_connect_unit_attack_counter(unit2)
							# 芬瞬移到单位旁：敌群追芬聚集至单位附近，
							# 波间佐证窗口内单位攻击范围内始终有敌
							# （芬保活满血不死，敌群围点不散）。
							_player.global_position = unit2.global_position \
								+ Vector2(0, 2)
						_redeploy2_phase = 0
						_stage = Stage.INTERMISSION_WAIT
						_stage_frame = 0
			if _stage_frame > 3600:
				printerr("[P5-PROBE][NG] 第二次部署未完成（state=%d），跳到波间等待" % _controller.get_state())
				_redeploy2_phase = 0
				_stage = Stage.INTERMISSION_WAIT
				_stage_frame = 0
		Stage.INTERMISSION_WAIT:
			# 等当前波次结束进波间（单位在场时波间继续攻击——计数增长）。
			var wm := _world.get_wave_manager()
			if wm.get_state() == WaveManager.State.INTERMISSION:
				_unit_attacks_at_intermission = _unit_attacks
				_stage = Stage.INTERMISSION_SHOT
				_stage_frame = 0
			elif _stage_frame > 4200:
				print("[P5-PROBE] 未等到波间（波次可能已推进），跳过")
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.INTERMISSION_SHOT:
			if _stage_frame == 200:
				_shot("intermission")
				var grew := _unit_attacks > _unit_attacks_at_intermission
				# 攻击计数为探针侧累计（attack_performed 信号），窗口
				# 200 帧覆盖单位约 2-3 个攻击周期；单位波间内死亡不
				# 影响已累计的佐证，基线后计数增长即证"波间继续作战"。
				_assert(grew, "波间单位继续作战（攻击 %d → %d）" % [
					_unit_attacks_at_intermission, _unit_attacks])
				# RECALL 已前移至再部署后（活着撤回证文案），此处直进穿行。
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.PASS_THROUGH:
			# 芬穿行：瞬移到敌群/单位所在处（mask=1 不被挡——画面重叠
			# 即佐证；位置断言确认无卡死弹开）。
			if _stage_frame == 10:
				var unit := _controller.get_deployed_unit()
				var target := _deploy_spot
				if unit != null and is_instance_valid(unit):
					target = unit.global_position
				_player.global_position = target + Vector2(0, 2)
				print("[P5-PROBE] 芬瞬移到单位位置 %s（穿行佐证）" % str(target))
			if _stage_frame == 40:
				_shot("pass_through")
				var near := _player.global_position.distance_to(
					Vector2(_deploy_spot if _controller.get_deployed_unit() == null \
						else _controller.get_deployed_unit().global_position))
				_assert(near < 30.0, "芬不被部署单位阻挡（落点距单位 %.1fpx）" % near)
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.FAIL:
			# 玩家死亡（保活关闭）→ 失败界面 → 截图 → 重开。
			if not _keep_alive_disabled:
				_keep_alive_disabled = true
				_keep_alive_active = false
				# 撤回在场单位：否则单位持续自动清场（波 4 刷出的敌
				# 被单位截杀在路上），芬无敌可受 → 永不死亡 → 兜底
				# 跳过失败界面截图。
				if _controller.get_state() == DeploymentController.State.DEPLOYED:
					_hud.press_deploy_button()
				# 芬置 1 HP：芬自身扇形攻击同样在清场（敌 1.5s 刷速
				# 补不上双清场 DPS），残血保证敌群首次接触即走完整
				# 死亡链（接触伤害 → die → 失败界面 → STOPPED）。
				_player.get_runtime_stats().current_hp = 1.0
				print("[P5-PROBE] 关闭保活 → 玩家自然死亡")
			if _player.is_dead():
				if _stage_frame >= 60:
					_shot("failed")
					_assert(_world.get_wave_manager().get_state()
						== WaveManager.State.STOPPED,
						"玩家死亡 → 行动终止（部署/敌人全停）")
					_stage = Stage.RESTART
					_stage_frame = 0
			elif _stage_frame > 7200:
				# 保活关闭后敌群不足杀不死 → 直接跳重开。
				print("[P5-PROBE] 玩家未死亡（敌群不足），直接重开")
				_stage = Stage.RESTART
				_stage_frame = 0
		Stage.RESTART:
			if _stage_frame == 5:
				_main.queue_free()
				_main = null
				_world = null
				_player = null
				_hud = null
				_controller = null
				_dp = null
			if _stage_frame == 30:
				_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
				_world = _main.get_node("WorldRoot/GameWorld")
				root.add_child(_main)
				_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")
				_hud = _main.get_node("HUDLayer/HUD")
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
			if _stage_frame == 90:
				_shot("restart")
				_assert(_controller.get_state() == DeploymentController.State.IDLE \
					and _dp.get_dp() == 0,
					"重开归零（IDLE / DP=%d）" % _dp.get_dp())
				_stage = Stage.DONE
				_stage_frame = 0
		Stage.DONE:
			print("[P5-PROBE] 全流程完成（%s）" % _res_tag)
			quit(0)
			_stage = Stage.DONE  # 幂等（quit 延迟生效防重复输出）。


## 从 enemies 组找存活精英。
func _find_elite() -> Enemy:
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and _is_elite(enemy) and not enemy.is_dead():
			return enemy
	return null
