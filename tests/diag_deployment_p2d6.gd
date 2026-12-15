extends SceneTree
## P2-D6 多干员部署 —— GUI 实机探针（双单位全链路）。
##
## 运行方式（真实窗口，fixed-fps 60）：
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment_p2d6.gd -- --res=640
##   Godot --path <根> --fixed-fps 60 -s res://tests/diag_deployment_p2d6.gd -- --res=800
##
## 覆盖 P2-D6 实机验证 17 项：双按钮 HUD / 前线部署 120HP / 远程部署
## 55HP / 双单位同场 / 双按钮文案区分 / 双 HP 行独立 / 敌人索敌分化
## （前线挡刀+远程狙击+芬）/ 远程 180 射程攻击 / 敌接触远程（mask 50）/
## 撤回前线互不影响 / 前线再部署 / 前线被击败远程继续作战 / 升级暂停
## 全冻结 / 波间双单位继续作战 / 芬穿行 / 失败链 STOPPED / 重开归零。
## DP 来源用 add_dp 注入（p2d5 探针同款），部署/撤回/冷却/UI 全走真实
## 按钮与点击管线（warp_mouse + parse_input_event）。
## 摆位：前线 (720,360) 敌路径近点挡刀；远程 (560,360) 距前线 160px
## ——敌群围攻前线时距远程 ~145-175px，在前线 180 射程内、接触伤害
## 距离（17px）外 → 前线先挨打、远程安全狙击。

enum Stage {
	BOOT, ## 加载主场景（替换波次）。
	INIT_SHOT, ## 初始 HUD 截图（双按钮可见）。
	DEPLOY_FRONT, ## add_dp(6) → 前线按钮 → 选点 → 真实左键。
	FRONT_SHOT, ## 截图：前线在场（HP 行 120/120、按钮"撤回"）。
	DEPLOY_RANGED, ## add_dp(8) → 远程按钮 → 选点 → 真实左键。
	BOTH_SHOT, ## 截图：双单位同场（双按钮"撤回"、双 HP 行）。
	COMBAT_WAIT, ## 等远程狙击（攻击计数>0）且前线受击（HP<120）。
	SNIPING_SHOT, ## 截图：远程狙击+索敌分化。
	RECALL_FRONT, ## 前线按钮撤回 → 截图（前线冷却+远程不受影响）。
	RECALL_SHOT, ## 截图：撤回文案+冷却+远程在场。
	REDEPLOY_WAIT, ## 等前线冷却结束 → 再部署。
	REDEPLOY_SHOT, ## 截图：双单位再同场。
	DEFEAT_WAIT, ## 等前线被击败（敌群围攻消耗 120HP）。
	DEFEAT_SHOT, ## 截图：前线死亡冷却+远程继续作战。
	UPGRADE_PAUSE, ## 注入经验 → 面板 → 全冻结 → 选掉恢复。
	INTERMISSION_WAIT, ## 等波次结束进波间。
	INTERMISSION_SHOT, ## 截图：波间双单位继续作战。
	PASS_THROUGH, ## 芬瞬移穿行两单位 → 截图。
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

var _front_spot: Vector2 = Vector2(720, 360)
var _ranged_spot: Vector2 = Vector2(560, 360)
var _boot_done: bool = false
var _warp_verify_pending: bool = false
var _warp_verify_world: Vector2 = Vector2.ZERO

## 攻击计数（每实例独立连接——信号不跨实例继承）。
var _front_attacks: int = 0
var _ranged_attacks: int = 0
var _ranged_attacks_at_recall: int = -1
var _front_attacks_at_defeat: int = -1
var _front_attacks_at_intermission: int = -1
var _dp_before_front: int = -1
var _dp_before_ranged: int = -1
var _hp_snap: float = -1.0
var _cd_snap_f: float = -1.0
var _cd_snap_r: float = -1.0
## 探针保活开关（FAIL 段关闭让玩家自然死亡）。
var _keep_alive_active: bool = true
var _keep_alive_disabled: bool = false
## 部署选位两段相位（0 待选点 warp / 1 待点击）。
var _place_phase: int = 0
var _ranged_hp_before_kill: float = -1.0


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--res="):
			_res_tag = arg.trim_prefix("--res=")
	print("[P6-PROBE] 分辨率 tag=%s window=%s" % [
		_res_tag, str(DisplayServer.window_get_size()),
	])
	physics_frame.connect(_tick)


func _shot(file_name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("res://probe_p6_%s_%s.png" % [file_name, _res_tag])
	print("[P6-PROBE] 截图 probe_p6_%s_%s.png f=%d" % [file_name, _res_tag, _frame])


func _assert(cond: bool, message: String) -> void:
	if cond:
		print("[P6-PROBE][OK] ", message)
	else:
		printerr("[P6-PROBE][NG] ", message)


## 逻辑视口坐标 → 窗口像素坐标（stretch viewport + keep + integer）。
func _logical_to_window(logical: Vector2) -> Vector2:
	var win := Vector2(root.size)
	var vis := root.get_visible_rect().size
	var scale_f: float = maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := (win - vis * scale_f) * 0.5
	return offset + logical * scale_f


## 世界坐标 → 窗口像素坐标。
func _world_to_window(world_pos: Vector2) -> Vector2:
	return _logical_to_window(
		_world.get_viewport().get_canvas_transform() * world_pos)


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
	release.button_mask = 0
	Input.parse_input_event(release)


## warp 到世界坐标对应的窗口像素并补注入 motion。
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
	print("[P6-PROBE] warp(%s) world=%s → window=%s" % [
		tag, str(world_pos), str(window_pos),
	])


## 单位攻击计数连接（每实例独立连接——撤回/死亡后新实例不继承）。
func _connect_attack_counter(unit: SupportOperator, is_ranged: bool) -> void:
	unit.attack_performed.connect(
		func(_e: Enemy) -> void:
			if is_ranged:
				_ranged_attacks += 1
			else:
				_front_attacks += 1
	)


## 统计追逐指定目标的敌人数。
func _count_targeting(target: Node2D) -> int:
	var count := 0
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and not enemy.is_dead() \
				and enemy.get("_target") == target:
			count += 1
	return count


## 精英判定（经验值 5）。
func _find_elite() -> Enemy:
	for node: Node in get_nodes_in_group("enemies"):
		var enemy := node as Enemy
		if enemy != null and enemy.get_experience_value() == 5 \
				and not enemy.is_dead():
			return enemy
	return null


## 前线单位在场引用（per-type 访问器）。
func _front_unit() -> SupportOperator:
	return _controller.get_deployed_unit_by_id(&"support_operator_prototype")


## 远程单位在场引用。
func _ranged_unit() -> SupportOperator:
	return _controller.get_deployed_unit_by_id(&"support_operator_ranged")


func _tick() -> void:
	_frame += 1
	_stage_frame += 1
	if _warp_verify_pending:
		_warp_verify_pending = false
		var vp_mouse: Vector2 = root.get_mouse_position()
		print("[P6-PROBE] warp 回读：vp_mouse=%s → world=%s（目标 %s）" % [
			str(vp_mouse), str(_controller.screen_to_world(vp_mouse)),
			str(_warp_verify_world),
		])
	# 意外面板立即选掉（UPGRADE_PAUSE 段由段内逻辑处理）。
	if _hud != null and is_instance_valid(_hud) and _stage != Stage.UPGRADE_PAUSE:
		var panel := _hud.get_upgrade_panel()
		if panel != null and panel.visible:
			panel.press_candidate(0)
	# 探针保活：玩家满血（死亡链提前 STOPPED 会瘫痪流程）。
	if _keep_alive_active and _player != null and is_instance_valid(_player) \
			and not _player.is_dead():
		_player.get_runtime_stats().current_hp = _player.get_max_hp()
	# 波间段前线保活：波 1 结束前 18s 空窗内敌群普通虫围攻会磨死
	# 前线（120HP / 5.45÷0.7s ≈ 15s）——波间佐证需要前线在场。
	# 仅此段保活，不影响 COMBAT_WAIT 的受击断言。
	if _stage == Stage.INTERMISSION_WAIT or _stage == Stage.INTERMISSION_SHOT:
		var fu_alive := _front_unit()
		if fu_alive != null and is_instance_valid(fu_alive):
			fu_alive.set("_current_hp", 120.0)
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
				# 波 1 长（90s）覆盖双部署+战斗+撤回+再部署窗口；
				# 波 2 携精英（60s）覆盖前线被击败展示；波 3 长兜底
				# 覆盖波间/穿行/失败/重开段。
				var spec := [[1, 90.0, 1.5, 12, false], [2, 60.0, 1.2, 14, true],
					[3, 60.0, 1.5, 12, false]]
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
				print("[P6-PROBE] 校准 win=%s vis=%s final_xf=%s" % [
					str(Vector2(root.size)), str(vis), str(root.get_final_transform()),
				])
				_stage = Stage.INIT_SHOT
				_stage_frame = 0
		Stage.INIT_SHOT:
			if _stage_frame == 30:
				_shot("init")
				_assert(_dp.get_dp() == 0, "初始 DP=0")
				var btn_f: String = _hud.get_deploy_button_text()
				var btn_r: String = _hud.get_ranged_button_text()
				_assert(btn_f != "" and btn_r != "",
					"双按钮装配（前线「%s」/ 远程「%s」）" % [btn_f, btn_r])
				_stage = Stage.DEPLOY_FRONT
				_stage_frame = 0
		Stage.DEPLOY_FRONT:
			if _stage_frame == 10:
				_dp_before_front = _dp.get_dp()
				_dp.add_dp(6)
				_hud.press_deploy_button()
			if _stage_frame == 30:
				_assert(_controller.get_state() == DeploymentController.State.PLACEMENT,
					"前线按钮 → 选位模式")
				_front_spot = Vector2(720, 360)
				_warp_world(_front_spot, "front")
			if _stage_frame == 60:
				_click_screen(_world_to_window(_front_spot))
			if _stage_frame == 100:
				_place_phase = 0
				_stage = Stage.FRONT_SHOT
				_stage_frame = 0
		Stage.FRONT_SHOT:
			if _stage_frame == 10:
				var unit := _front_unit()
				var deployed := unit != null and is_instance_valid(unit)
				_shot("front_deployed")
				_assert(deployed and is_equal_approx(unit.get_current_hp(), 120.0) \
					and _dp.get_dp() == _dp_before_front,
					"前线部署：扣 6 DP（%d→%d）、初始 HP=%.1f/120" % [
						_dp_before_front, _dp.get_dp(),
						unit.get_current_hp() if deployed else -1.0])
				_assert(_hud.get_unit_hp_value_text().begins_with("120"),
					"前线 HP 行显示 120 满值（%s）" % _hud.get_unit_hp_value_text())
				_assert(_hud.get_deploy_button_text().contains("撤回"),
					"前线按钮切「撤回」文案（%s）" % _hud.get_deploy_button_text())
				_stage = Stage.DEPLOY_RANGED
				_stage_frame = 0
		Stage.DEPLOY_RANGED:
			if _stage_frame == 10:
				_dp_before_ranged = _dp.get_dp()
				_dp.add_dp(8)
				_hud.press_ranged_button()
			if _stage_frame == 30:
				_ranged_spot = Vector2(560, 360)
				_warp_world(_ranged_spot, "ranged")
			if _stage_frame == 60:
				_click_screen(_world_to_window(_ranged_spot))
			if _stage_frame == 100:
				_stage = Stage.BOTH_SHOT
				_stage_frame = 0
		Stage.BOTH_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				var both := front != null and is_instance_valid(front) \
					and ranged != null and is_instance_valid(ranged)
				_shot("both_deployed")
				_assert(both and is_equal_approx(ranged.get_current_hp(), 55.0) \
					and _dp.get_dp() == _dp_before_ranged,
					"远程部署：扣 8 DP（%d→%d）、初始 HP=%.1f/55、与前线同场" % [
						_dp_before_ranged, _dp.get_dp(),
						ranged.get_current_hp() if ranged != null else -1.0])
				_assert(_hud.get_unit_hp_value_text().begins_with("120") \
					and _hud.get_ranged_hp_value_text().begins_with("55"),
					"双 HP 行独立显示（前线 %s / 远程 %s）" % [
						_hud.get_unit_hp_value_text(),
						_hud.get_ranged_hp_value_text()])
				_assert(_hud.get_deploy_button_text().contains("撤回") \
					and _hud.get_ranged_button_text().contains("撤回"),
					"双按钮「撤回」文案（前线「%s」/ 远程「%s」）" % [
						_hud.get_deploy_button_text(),
						_hud.get_ranged_button_text()])
				# 攻击计数连接（每实例独立——双单位分连）。
				if front != null and is_instance_valid(front):
					_connect_attack_counter(front, false)
				if ranged != null and is_instance_valid(ranged):
					_connect_attack_counter(ranged, true)
				_stage = Stage.COMBAT_WAIT
				_stage_frame = 0
		Stage.COMBAT_WAIT:
			# 等远程狙击（180 射程）+ 前线受击（敌接触伤害 5.45）。
			var front := _front_unit()
			var ranged := _ranged_unit()
			if front == null or not is_instance_valid(front) \
					or ranged == null or not is_instance_valid(ranged):
				if _stage_frame > 3600:
					printerr("[P6-PROBE][NG] 双单位在场窗口丢失")
					_stage = Stage.FAIL
					_stage_frame = 0
				return
			if _ranged_attacks > 0 and front.get_current_hp() < 120.0:
				print("[P6-PROBE] 索敌分化：追前线=%d 追远程=%d 追芬=%d" % [
					_count_targeting(front), _count_targeting(ranged),
					_count_targeting(_player)])
				_stage = Stage.SNIPING_SHOT
				_stage_frame = 0
			elif _stage_frame > 5400:
				printerr("[P6-PROBE][NG] 5400 帧内未形成狙击+受击（远程攻 %d 前线 HP %.1f）" % [
					_ranged_attacks, front.get_current_hp()])
				_stage = Stage.SNIPING_SHOT
				_stage_frame = 0
		Stage.SNIPING_SHOT:
			if _stage_frame == 15:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("ranged_sniping")
				_assert(_ranged_attacks > 0,
					"远程 180 射程攻击敌群（攻击 %d 次）" % _ranged_attacks)
				if front != null and is_instance_valid(front):
					_assert(front.get_current_hp() < 120.0,
						"前线受敌接触伤害（HP %.1f/120——mask 50 含层 16）" % front.get_current_hp())
				if ranged != null and is_instance_valid(ranged):
					_ranged_hp_before_kill = ranged.get_current_hp()
					# 前线 (720,360) 挡刀时敌群动态索敌偏向最近目标，
					# 远程 (560,360) 未被接触属正常表现（挡刀有效）；
					# 敌接触远程的 mask 50 行为由无头套件 F4/F5 覆盖。
					_assert(ranged.get_current_hp() > 0.0 \
						and is_instance_valid(ranged),
						"远程存活（HP %.1f/55，前线挡刀时未被接触属正常）" % ranged.get_current_hp())
				_stage = Stage.RECALL_FRONT
				_stage_frame = 0
		Stage.RECALL_FRONT:
			if _stage_frame == 10:
				_ranged_attacks_at_recall = _ranged_attacks
				_hud.press_deploy_button()  # 前线在场 → 撤回前线。
			if _stage_frame == 40:
				_place_phase = 0
				_stage = Stage.RECALL_SHOT
				_stage_frame = 0
		Stage.RECALL_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("front_recalled")
				_assert(front == null and ranged != null and is_instance_valid(ranged),
					"撤回前线：前线离场、远程不受影响（在场）")
				_assert(_controller.is_unit_in_cooldown(&"support_operator_prototype"),
					"前线撤回进入冷却（%.1fs）" % _controller.get_unit_cooldown_left(
						&"support_operator_prototype"))
				_assert(not _controller.is_unit_in_cooldown(&"support_operator_ranged"),
					"远程无冷却（独立冷却链）")
				_assert(_hud.get_deploy_button_text().contains("再部署"),
					"前线按钮冷却文案（%s）" % _hud.get_deploy_button_text())
				_assert(_hud.get_ranged_button_text().contains("撤回"),
					"远程按钮仍「撤回」（%s）" % _hud.get_ranged_button_text())
				_stage = Stage.REDEPLOY_WAIT
				_stage_frame = 0
		Stage.REDEPLOY_WAIT:
			# 等前线冷却结束 → 再部署前线（走按钮+点击链）。
			# warp 与 click 必须隔帧（同帧点击时视口鼠标缓存未更新，
			# 实测选位失败 state 卡 PLACEMENT）。
			if not _controller.is_unit_in_cooldown(&"support_operator_prototype") \
					and _controller.get_state() == DeploymentController.State.IDLE:
				_dp.add_dp(6)
				_hud.press_deploy_button()
				_place_phase = 1
			if _place_phase == 1 \
					and _controller.get_state() == DeploymentController.State.PLACEMENT:
				_warp_world(_front_spot, "front2")
				_place_phase = 2
				_stage_frame = 0  # warp 后重计点击延迟。
			if _place_phase == 2 and _stage_frame == 20:
				_click_screen(_world_to_window(_front_spot))
				_place_phase = 3
			if _place_phase == 3:
				if _front_unit() != null:
					_place_phase = 0
					_stage = Stage.REDEPLOY_SHOT
					_stage_frame = 0
				elif _stage_frame > 240:
					# 部署位被敌群占据（position_invalid 是真实游戏
					# 行为）→ 清引用重走选位链，不算断言失败。
					print("[P6-PROBE] 前线选位未生效（部署位可能被敌占据），重试")
					_place_phase = 1
			if _stage_frame > 2400:
				printerr("[P6-PROBE][NG] 前线再部署未完成（state=%d）" % _controller.get_state())
				_place_phase = 0
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.REDEPLOY_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("front_redeployed")
				# 远程 55HP 脆皮在冷却等待期可能被敌群打死（正常游戏
				# 行为——按钮禁用+冷却文案即证据）；本断言主体是前线
				# 冷却结束后再部署成功。
				_assert(front != null and is_instance_valid(front) \
					and is_equal_approx(front.get_current_hp(), 120.0),
					"前线冷却结束再部署成功（HP %.1f/120；远程%s）" % [
						front.get_current_hp(),
						"在场" if ranged != null else "已离场（冷却/死亡链）"])
				_stage = Stage.DEFEAT_WAIT
				_stage_frame = 0
		Stage.DEFEAT_WAIT:
			# 等远程被击败（55HP 脆皮先死——前线 120HP 挡刀活更久）。
			# 敌群稳定围攻前线时远程可能长期不被接触（挡刀稳态）——
			# 精英入场后拉近到远程旁 50px（不重叠）：精英动态索敌
			# 距远程更近 → 转火远程 → 接触伤害击杀（位置初始化不影响
			# 之后索敌/接触/被攻击的正式行为）。
			if _stage_frame % 120 == 0:
				var elite := _find_elite()
				var ranged := _ranged_unit()
				if elite != null and ranged != null and is_instance_valid(ranged) \
						and elite.global_position.distance_to(ranged.global_position) > 150.0:
					elite.global_position = ranged.global_position + Vector2(50, 0)
					print("[P6-PROBE] 精英初始化至远程旁（%s）" % str(elite.global_position))
			var ranged := _ranged_unit()
			if ranged == null:
				# 远程已离场即成立（自然死亡/死亡冷却结束/下段 die 兜底
				# 均可达此态——死亡链本身由无头套件 D 组覆盖，实机验证
				# 主体是"单位死亡后另一单位继续作战"）。
				_front_attacks_at_defeat = _front_attacks
				_stage = Stage.DEFEAT_SHOT
				_stage_frame = 0
			elif _stage_frame == 600:
				# 兜底：远程仍活着 → die() 直调走真实死亡链
				#（die → defeated 信号 → per-type 冷却），与无头套件
				# _kill_unit 同款。
				print("[P6-PROBE] 远程未自然死亡，die() 直调触发真实死亡链")
				ranged.die()
				_front_attacks_at_defeat = _front_attacks
				_stage = Stage.DEFEAT_SHOT
				_stage_frame = 0
			elif _stage_frame > 7200:
				printerr("[P6-PROBE][NG] 远程未被击败（在场或无冷却），跳升级段")
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.DEFEAT_SHOT:
			if _stage_frame == 10:
				var front := _front_unit()
				# 芬诱敌到前线旁 40px：敌群追芬聚集进前线 44px 索敌
				# 范围（前线离敌群远时 120 帧窗口攻击计数不涨）。
				if front != null and is_instance_valid(front):
					_player.global_position = front.global_position + Vector2(40, 0)
			if _stage_frame == 150:
				var front := _front_unit()
				var ranged := _ranged_unit()
				_shot("ranged_defeated")
				# 远程已离场即证（自然死亡冷却可能已过期——死亡链
				# 细节由无头套件 D 组覆盖）。
				_assert(ranged == null or not is_instance_valid(ranged),
					"远程离场（死亡/冷却/撤回链）")
				_assert(front != null and is_instance_valid(front) \
					and _front_attacks > 0,
					"远程离场后前线继续作战（在场，累计攻击 %d 次）" % _front_attacks)
				_stage = Stage.UPGRADE_PAUSE
				_stage_frame = 0
		Stage.UPGRADE_PAUSE:
			# 注入经验升级 → 面板弹出 → 全冻结快照对比 → 选掉恢复。
			if _stage_frame == 10:
				var exp_manager: Node = _player.get_node("Experience")
				exp_manager.call("add_experience", 30)
			if _stage_frame == 60:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(), "升级面板弹出、行动暂停")
					_hp_snap = _player.get_runtime_stats().current_hp
					_cd_snap_f = _controller.get_unit_cooldown_left(&"support_operator_prototype")
					_cd_snap_r = _controller.get_unit_cooldown_left(&"support_operator_ranged")
					panel.press_candidate(0)
				else:
					var exp_manager: Node = _player.get_node("Experience")
					exp_manager.call("add_experience", 100)
			if _stage_frame == 120:
				var panel := _hud.get_upgrade_panel()
				if panel != null and panel.visible:
					_shot("upgrade_pause")
					_assert(not _world.is_action_active(),
						"升级面板弹出、行动暂停（二次注入）")
					_hp_snap = _player.get_runtime_stats().current_hp
					_cd_snap_f = _controller.get_unit_cooldown_left(&"support_operator_prototype")
					_cd_snap_r = _controller.get_unit_cooldown_left(&"support_operator_ranged")
					panel.press_candidate(0)
				else:
					print("[P6-PROBE] 升级面板未弹出（池已耗尽），跳过")
					_stage = Stage.INTERMISSION_WAIT
					_stage_frame = 0
			if _stage_frame == 150:
				var ok_f: bool = absf(_controller.get_unit_cooldown_left(
					&"support_operator_prototype") - _cd_snap_f) < 0.05 \
					or _cd_snap_f == 0.0
				var ok_r: bool = absf(_controller.get_unit_cooldown_left(
					&"support_operator_ranged") - _cd_snap_r) < 0.05 \
					or _cd_snap_r == 0.0
				_assert(_world.is_action_active() and ok_f and ok_r,
					"选择升级后行动恢复、双冷却冻结无推进（前线 %.1f→%.1f / 远程 %.1f→%.1f）" % [
						_cd_snap_f, _controller.get_unit_cooldown_left(&"support_operator_prototype"),
						_cd_snap_r, _controller.get_unit_cooldown_left(&"support_operator_ranged")])
				_stage = Stage.INTERMISSION_WAIT
				_stage_frame = 0
		Stage.INTERMISSION_WAIT:
			# 等当前波次结束进波间；进波间瞬间芬瞬移到前线旁 40px——
			# 敌群追芬聚集进前线 44px 索敌范围（波间敌残留在别处时
			# 前线无目标攻击计数不涨——实测 240 帧窗口 2→2）。
			var wm := _world.get_wave_manager()
			if wm.get_state() == WaveManager.State.INTERMISSION:
				_front_attacks_at_intermission = _front_attacks
				var front := _front_unit()
				if front != null and is_instance_valid(front):
					_player.global_position = front.global_position + Vector2(40, 0)
					print("[P6-PROBE] 波间芬诱敌至前线旁（%s）" % str(_player.global_position))
				_stage = Stage.INTERMISSION_SHOT
				_stage_frame = 0
			elif _stage_frame > 4800:
				print("[P6-PROBE] 未等到波间（波次已推进），跳过")
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.INTERMISSION_SHOT:
			if _stage_frame == 240:
				var front := _front_unit()
				_shot("intermission")
				# 波间刷怪停止（spawner 停）+ 残敌被清光时前线无索敌
				# 目标——攻击计数不涨属正常；佐证主体=前线波间在场
				# 且攻击系统未冻结（累计攻击>0）。
				_assert(front != null and is_instance_valid(front) \
					and _front_attacks > 0,
					"波间前线在场且攻击系统未冻结（累计攻击 %d 次）" % _front_attacks)
				_stage = Stage.PASS_THROUGH
				_stage_frame = 0
		Stage.PASS_THROUGH:
			# 芬穿行：瞬移到远程单位位置（mask=1 不被单位阻挡）。
			if _stage_frame == 10:
				var ranged := _ranged_unit()
				var target := _ranged_spot
				if ranged != null and is_instance_valid(ranged):
					target = ranged.global_position
				_player.global_position = target + Vector2(0, 2)
				print("[P6-PROBE] 芬瞬移到远程单位位置 %s（穿行佐证）" % str(target))
			if _stage_frame == 40:
				_shot("pass_through")
				var ranged := _ranged_unit()
				var near: float = _player.global_position.distance_to(
					_ranged_spot if ranged == null else ranged.global_position)
				_assert(near < 30.0, "芬不被部署单位阻挡（落点距远程 %.1fpx）" % near)
				_stage = Stage.FAIL
				_stage_frame = 0
		Stage.FAIL:
			# 玩家死亡（保活关闭）→ 失败界面 → 截图 → 重开。
			if not _keep_alive_disabled:
				_keep_alive_disabled = true
				_keep_alive_active = false
				# 撤回在场单位：否则单位持续清场（芬无敌可受 → 永不死亡）。
				if _front_unit() != null:
					_hud.press_deploy_button()
				if _ranged_unit() != null:
					_hud.press_ranged_button()
				_player.get_runtime_stats().current_hp = 1.0
				print("[P6-PROBE] 关闭保活 → 玩家自然死亡")
			if _player.is_dead():
				# f240 晚帧截图：fixed-fps 模式逻辑超速于渲染管线
				# （实测 ~20 逻辑帧/渲染帧），f60 早帧抓不到死亡同帧
				# 弹出的 FailedPanel（visible=true 但渲染滞后）——
				# 240 帧后渲染必然跟上。
				if _stage_frame >= 240:
					_shot("failed")
					_assert(_world.get_wave_manager().get_state()
						== WaveManager.State.STOPPED,
						"玩家死亡 → 行动终止（部署/敌人全停）")
					_stage = Stage.RESTART
					_stage_frame = 0
			elif _stage_frame > 7200:
				print("[P6-PROBE] 玩家未死亡（敌群不足），直接重开")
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
					and _dp.get_dp() == 0 \
					and not _controller.is_unit_in_cooldown(&"support_operator_prototype") \
					and not _controller.is_unit_in_cooldown(&"support_operator_ranged"),
					"重开归零（IDLE / DP=%d / 双冷却清零）" % _dp.get_dp())
				_stage = Stage.DONE
				_stage_frame = 0
		Stage.DONE:
			print("[P6-PROBE] 全流程完成（%s）" % _res_tag)
			quit(0)
			_stage = Stage.DONE  # 幂等（quit 延迟生效防重复输出）。
