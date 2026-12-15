extends SceneTree
## P2-D2 重甲源石虫精英敌人 GUI 实机探针：主场景真实装配链下的
## 精英生成/追逐/碰撞/双命中/暂停/死亡/经验/波次整合/HUD 提示验证。
##
## 运行方式：
##   Godot --path <项目根> -s res://tests/diag_elite.gd
##   （可加 --resolution 800x600 验证整数缩放下的显示）
##
## 产物：项目根下 probe_elite_*.png 截图 + stdout 文字实证（PROBE 行）。
##
## 流程：主场景正式 5 波装配 → _begin_wave 跳波驱动（不改正式资源）：
## 波 3 精英生成 + HUD 提示 → 追逐截图 → 普通虫+精英同屏敌群 →
## 芬突刺自动双命中（attack_started+5 帧抓扇形闪光）→ 升级暂停精英
## 静止 → 恢复 → 精英贴脸击杀 → 死亡动画+经验掉落拾取 → 波 4/5 精英
## 出场记录（含跨波遗留）。

enum Phase {
	BUILD, ## 主场景加载（波 1 正常开始）。
	W3_JUMP, ## 跳波 3：精英生成 + HUD 出场提示。
	W3_ALERT, ## 提示显示中截图。
	W3_CHASE, ## 精英自然追逐 90 帧 + 波内普通虫刷出 → 敌群截图。
	W3_CROWD, ## 摆近普通虫与精英 → 等待自动突刺。
	W3_STRIKE, ## attack_started +5 帧截图（扇形闪光 + 双命中瞬间）。
	W3_STRIKE_CHECK, ## 血量文字记录（双命中证据）。
	W3_PAUSE, ## 升级暂停 → 精英静止截图。
	W3_RESUME, ## 选择升级恢复行动。
	W3_KILL, ## 精英贴脸后击杀。
	W3_DEATH, ## 死亡动画 + 经验生成截图。
	W3_PICKUP, ## 经验拾取验证（exp +5）。
	W4_W5, ## 波 4/5 精英出场记录（含跨波遗留）。
	DONE,
}

var _frame: int = 0
var _phase: Phase = Phase.BUILD
var _phase_frame: int = 0
var _poll_stage: int = 0

var _main: Node
var _player: OperatorPlayer
var _wave_manager: WaveManager
var _hud: GameHUD
var _container: EnemyContainer
var _upgrade_panel: UpgradePanel
var _elite: Enemy
var _exp_before: int = 0
var _elite_pos_before_pause: Vector2 = Vector2.ZERO
var _attack_frame: int = -1
var _resolution_tag: String = "640"


func _initialize() -> void:
	var window_width := DisplayServer.window_get_size().x
	_resolution_tag = "800" if window_width == 800 else "640"
	print("[ELITE] probe start (resolution tag = %s, window = %dx%d)" % [
		_resolution_tag, window_width, DisplayServer.window_get_size().y,
	])
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	_phase_frame += 1
	match _phase:
		Phase.BUILD: _tick_build()
		Phase.W3_JUMP: _tick_w3_jump()
		Phase.W3_CHASE: _tick_w3_chase()
		Phase.W3_CROWD: _tick_w3_crowd()
		Phase.W3_STRIKE: _tick_w3_strike()
		Phase.W3_STRIKE_CHECK: _tick_w3_strike_check()
		Phase.W3_PAUSE: _tick_w3_pause()
		Phase.W3_RESUME: _tick_w3_resume()
		Phase.W3_KILL: _tick_w3_kill()
		Phase.W3_DEATH: _tick_w3_death()
		Phase.W3_PICKUP: _tick_w3_pickup()
		Phase.W4_W5: _tick_w4_w5()
		Phase.DONE:
			# 全部阶段完成：退出进程（截图与 PROBE 已落盘）。
			if _phase_frame == 2:
				quit(0)


func _enter(phase: Phase) -> void:
	_phase = phase
	_phase_frame = 0
	_poll_stage = 0


func _shot(name: String) -> void:
	var image := root.get_viewport().get_texture().get_image()
	image.save_png("res://probe_elite_%s_%s.png" % [name, _resolution_tag])
	print("[ELITE][PROBE] saved probe_elite_%s_%s.png" % [name, _resolution_tag])


func _count_elites() -> int:
	var count := 0
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == 5:
			count += 1
	return count


func _find_elite() -> Enemy:
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == 5 \
				and not enemy.is_dead():
			return enemy
	return null


func _find_alive_slug() -> Enemy:
	for child: Node in _container.get_children():
		var enemy := child as Enemy
		if enemy != null and enemy.get_experience_value() == 1 \
				and not enemy.is_dead():
			return enemy
	return null


func _tick_build() -> void:
	if _phase_frame == 1:
		_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
		root.add_child(_main)
	if _phase_frame >= 40:
		_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
		_wave_manager = _main.get_node("WorldRoot/GameWorld/WaveManager") as WaveManager
		_hud = _main.get_node("HUDLayer/HUD") as GameHUD
		_container = _main.get_node("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
		_upgrade_panel = _hud.get_upgrade_panel()
		_player.get_auto_attack().attack_started.connect(_on_attack_started)
		print("[ELITE][PROBE] build ok: wave=%d state=%d" % [
			_wave_manager.get_current_wave_number(), _wave_manager.get_state() as int,
		])
		_enter(Phase.W3_JUMP)


func _on_attack_started(_target: Enemy) -> void:
	if _attack_frame < 0:
		_attack_frame = _frame


func _tick_w3_jump() -> void:
	if _phase_frame == 1:
		# 跳波 3（正式 wave_03.tres：精英 1 只）——真实装配链生成+提示。
		_wave_manager._begin_wave(2)
	if _phase_frame >= 8:
		_elite = _find_elite()
		var alert_visible := _hud.is_elite_alert_visible()
		var elite_count := _count_elites()
		print("[ELITE][PROBE] wave3 jump: elite_count=%d alert_visible=%s elite_pos=%s player_pos=%s dist=%.0f" % [
			elite_count, str(alert_visible),
			_elite.global_position if _elite != null else Vector2.INF,
			_player.global_position,
			_elite.global_position.distance_to(_player.global_position) if _elite != null else -1.0,
		])
		if elite_count == 1 and alert_visible:
			print("[ELITE][PROBE] wave3 elite spawn + HUD alert: OK")
		else:
			printerr("[ELITE][PROBE] wave3 elite spawn FAIL: count=%d alert=%s" % [
				elite_count, str(alert_visible),
			])
		_shot("alert")
		_enter(Phase.W3_CHASE)


func _tick_w3_chase() -> void:
	if _phase_frame >= 100:
		_elite = _find_elite()
		var slug := _find_alive_slug()
		var dist := _elite.global_position.distance_to(_player.global_position)
		print("[ELITE][PROBE] chase: elite_dist=%.0f（生成环 260-340 → 已逼近）slugs=%d elites=%d" % [
			dist, 0 if slug == null else 1, _count_elites(),
		])
		if dist < 262.0:
			print("[ELITE][PROBE] elite chase player: OK（305→%.0f，32px/s×100帧≈53px）" % dist)
		else:
			printerr("[ELITE][PROBE] elite chase FAIL: dist=%.0f" % dist)
		_shot("chase")
		_enter(Phase.W3_CROWD)


func _tick_w3_crowd() -> void:
	if _phase_frame == 1:
		# 受控摆位：普通虫与精英同屏（波内自然刷出的普通虫 + 精英）。
		_elite = _find_elite()
		var slug := _find_alive_slug()
		if _elite != null:
			_elite.global_position = Vector2(676, 360)
		if slug != null:
			slug.global_position = Vector2(662, 348)
		_attack_frame = -1
	if _phase_frame >= 120 or _attack_frame >= 0:
		if _attack_frame < 0:
			# 攻击未触发：等待索敌冷却（芬攻击间隔 1.2s）。
			if _phase_frame >= 200:
				printerr("[ELITE][PROBE] strike not triggered FAIL")
				_enter(Phase.W3_PAUSE)
			return
		print("[ELITE][PROBE] strike triggered at f%d" % _attack_frame)
		_enter(Phase.W3_STRIKE)


func _tick_w3_strike() -> void:
	# attack_started 后 5 帧（EXTEND 0.08s≈5 帧，突刺到位+扇形闪光可见）。
	if _frame >= _attack_frame + 5:
		_shot("strike")
		_enter(Phase.W3_STRIKE_CHECK)


func _tick_w3_strike_check() -> void:
	if _phase_frame >= 30:
		_elite = _find_elite()
		var slug := _find_alive_slug()
		var elite_hp := _elite.get_current_hp() if _elite != null else -1.0
		var slug_hp := slug.get_current_hp() if slug != null else -1.0
		print("[ELITE][PROBE] strike check: elite_hp=%.0f（120 基线，<120 即被突刺命中）slug_hp=%.0f（30 基线）" % [
			elite_hp, slug_hp,
		])
		if elite_hp >= 0.0 and elite_hp < 120.0:
			print("[ELITE][PROBE] sector hit elite: OK")
		else:
			printerr("[ELITE][PROBE] sector hit elite FAIL: hp=%.0f" % elite_hp)
		_enter(Phase.W3_PAUSE)


func _tick_w3_pause() -> void:
	if _phase_frame == 1:
		_exp_before = _player.get_experience_manager().current_experience
		var need := _player.get_experience_manager().experience_to_next_level
		_player.get_experience_manager().add_experience(need) # 触发升级 → 暂停
		if _elite != null and is_instance_valid(_elite):
			_elite_pos_before_pause = _elite.global_position
	if _phase_frame >= 30:
		var active: bool = _main.get_node("WorldRoot/GameWorld").is_action_active()
		var moved: bool = _elite.global_position != _elite_pos_before_pause \
				if _elite != null and is_instance_valid(_elite) else true
		print("[ELITE][PROBE] upgrade pause: action_active=%s elite_moved=%s panel_visible=%s" % [
			str(active), str(moved), str(_upgrade_panel.visible),
		])
		if not active and not moved and _upgrade_panel.visible:
			print("[ELITE][PROBE] elite frozen during upgrade: OK")
		else:
			printerr("[ELITE][PROBE] upgrade freeze FAIL")
		_shot("pause")
		_enter(Phase.W3_RESUME)


func _tick_w3_resume() -> void:
	if _phase_frame == 1:
		_upgrade_panel.press_candidate(0) # 选择第一个升级 → 恢复行动
	if _phase_frame >= 10:
		var active: bool = _main.get_node("WorldRoot/GameWorld").is_action_active()
		print("[ELITE][PROBE] resume: action_active=%s" % str(active))
		_enter(Phase.W3_KILL)


func _tick_w3_kill() -> void:
	# 等精英贴脸（追逐恢复后继续逼近），距离 < 22px 时击杀。
	_elite = _find_elite()
	if _elite == null:
		if _phase_frame >= 300:
			printerr("[ELITE][PROBE] kill FAIL: elite lost")
			_enter(Phase.W4_W5)
		return
	if _phase_frame == 1:
		# 经验基线在击杀前记录：死亡瞬间经验晶体若落在拾取半径内
		# （拾取强化升级可能已被随机选中）会立即被自然拾取。
		_exp_before = _player.get_experience_manager().current_experience
	var dist := _elite.global_position.distance_to(_player.global_position)
	if dist < 22.0 or _phase_frame >= 300:
		print("[ELITE][PROBE] kill at dist=%.0f pickup_range=%.0f（经验晶体落点≈玩家位置）" % [
			dist, _player.get_runtime_stats().pickup_range,
		])
		_elite.take_damage(99999.0)
		_enter(Phase.W3_DEATH)


func _tick_w3_death() -> void:
	if _phase_frame == 6:
		# 死亡动画中（0.15s=9 帧）：缩小淡出 + 经验物品已生成。
		_shot("death")
		var count_alive := 0
		for child: Node in _container.get_children():
			var enemy := child as Enemy
			if enemy != null and not enemy.is_dead():
				count_alive += 1
		print("[ELITE][PROBE] death: alive_count=%d（精英已注销存活计数）" % count_alive)
	if _phase_frame >= 9:
		_enter(Phase.W3_PICKUP)


func _tick_w3_pickup() -> void:
	if _phase_frame == 1:
		# 诊断保底：死亡位置 > 拾取半径时晶体未拾取，挪到玩家脚下。
		var orbs := _main.get_node("WorldRoot/GameWorld/ExperienceContainer").get_children()
		for orb_node: Node in orbs:
			var orb := orb_node as ExperienceOrb
			if orb != null and not orb.is_picked_up():
				orb.global_position = _player.global_position
	if _phase_frame >= 40:
		var exp_now := _player.get_experience_manager().current_experience
		var gained := exp_now - _exp_before
		print("[ELITE][PROBE] pickup: exp %d→%d（击杀前基线 +%d；精英 5 点 + 期间普通虫掉落）" % [
			_exp_before, exp_now, gained,
		])
		if gained >= 5:
			print("[ELITE][PROBE] elite exp pickup: OK")
		else:
			printerr("[ELITE][PROBE] elite exp pickup FAIL: gained=%d" % gained)
		_shot("pickup")
		_enter(Phase.W4_W5)


func _tick_w4_w5() -> void:
	match _poll_stage:
		0:
			if _phase_frame == 1:
				# 拾取经验可能触发升级 → 面板弹出会遮挡后续截图，先选掉。
				if _upgrade_panel.visible:
					_upgrade_panel.press_candidate(0)
			elif _phase_frame >= 3:
				if not _upgrade_panel.visible:
					_wave_manager._begin_wave(3) # 波 4：再生成 1 只精英
					_poll_stage = 1
					_phase_frame = 0
				elif _phase_frame >= 20:
					_upgrade_panel.press_candidate(0) # 面板残留再选一次
			return
		1:
			if _phase_frame == 1:
				_wave_manager._begin_wave(4) # 波 5：再生成 1 只精英
		1:
			if _phase_frame == 1:
				_wave_manager._begin_wave(4) # 波 5：再生成 1 只精英
		2:
			if _phase_frame >= 8:
				var elites := _count_elites()
				var alert := _hud.is_elite_alert_visible()
				print("[ELITE][PROBE] wave4/5: elites_on_field=%d（波 4 精英遗留 + 波 5 新生 = 跨波共存）alert=%s" % [
					elites, str(alert),
				])
				if elites >= 2:
					print("[ELITE][PROBE] wave4/5 elite spawn: OK")
				else:
					printerr("[ELITE][PROBE] wave4/5 elite FAIL: elites=%d" % elites)
				_shot("wave5")
				print("[ELITE][PROBE] done")
				_enter(Phase.DONE)
			return
	# 推进 poll_stage（每阶段停留 8 帧记录）。
	if _phase_frame >= 8:
		_poll_stage += 1
		_phase_frame = 0
		if _poll_stage == 1:
			var elites := _count_elites()
			print("[ELITE][PROBE] wave4: elites=%d（波 4 精英生成）" % elites)
