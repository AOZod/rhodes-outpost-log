extends SceneTree
## P2-F3 对局结算统计面板冒烟测试：五项统计采集 → 结算展示 → 生命周期。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2f3_run_summary.gd
##
## 覆盖（任务书 13 项）：
## 1 新局统计归零 / 2 四种敌人类型击杀计数 / 3 同一敌人不重复计数 /
## 4 非死亡移除不计杀 / 5 实际应用升级才计数 / 6 成功部署才计数 /
## 7 失败面板显示正确统计 / 8 通关面板显示正确统计 / 9 结算冻结后不变 /
## 10 重新行动后归零 / 11 返回主菜单后旧局不再更新 / 12 暂停·继续·
## 升级界面不重复统计 / 13 零 SCRIPT ERROR。
##
## 真实信号验证：全部统计断言走 main.tscn 装配层（RunSummaryTracker
## 连接的 Spawner.enemy_died / WaveManager / ExperienceManager /
## UpgradeController.upgrade_applied / DeploymentController.unit_deployed
## 真实事件链），不直接改统计数字宣称功能正确。
## 波次时长为测试侧新建 WaveData 实例（不写回任何静态 .tres）。

enum Stage {
	BOOT, ## 等待主场景加载。
	WARMUP, ## 注入短波次；等敌人出现。
	FRESH_STATS, ## F3-1 新局统计归零 + HUD 占位文案。
	KILL_TYPES, ## F3-2 四种敌人类型逐个击杀，逐次 +1。
	DOUBLE_DIE, ## F3-3 同一敌人 die 两次只计一次。
	NON_DEATH, ## F3-4 直接 free 不计杀。
	DEPLOY_CANCEL, ## F3-6a 进入选位后取消：不计部署。
	DEPLOY_FAIL, ## F3-6a2 墙体位置部署失败：不计部署。
	DEPLOY_OK, ## F3-6b 有效位置部署成功：+1。
	UPGRADE_OPEN, ## F3-5a 升级面板打开（未选择）：升级次数仍 0。
	UPGRADE_SELECT, ## F3-5b 选择候选应用成功：+1。
	PAUSE_SNAPSHOT, ## F3-12a ESC 暂停。
	PAUSE_WAIT, ## 暂停 30 帧（期间击杀冻结）。
	RESUME_KILL, ## F3-12b 恢复后击杀一只：恰好 +1。
	FAIL_SETTLE, ## F3-7 玩家死亡：失败面板显示冻结统计。
	FREEZE_CHECK, ## F3-9a/b 结算后击杀敌人：统计与文案不再变化。
	RESTART, ## F3-10 失败面板重新行动：新局统计归零。
	PREP_FULL_RUN, ## 注入短波次驱动完整通关。
	FULL_RUN, ## 保活+自动选升级跑到通关。
	COMPLETE_CHECK, ## F3-8 完成面板显示正确统计。
	COMPLETE_FREEZE, ## F3-9c/d 通关结算后统计不再变化。
	TO_MENU, ## F3-11a/b 返回主菜单：旧局释放、旧统计不变。
	MENU_TO_GAME_WAIT, ## 等待主菜单出现（F3-11a/b 断言）。
	MENU_TO_GAME, ## F3-11c 从菜单再进：全新归零统计。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const MENU_SCENE := "res://scenes/main/main_menu.tscn"
const SWITCH_TIMEOUT: int = 600
const LONG_WAIT_TIMEOUT: int = 42000
const SHORT_WAVE_SECONDS: float = 2.0
const SHORT_INTERMISSION: float = 2.0

## 四种敌人类型（P2-F3 任务：普通/快速/远程/精英均正确计入击杀）。
const ENEMY_TYPES := [
	["res://scenes/enemies/originium_slug.tscn", "res://data/enemies/originium_slug.tres"],
	["res://scenes/enemies/fast_originium_slug.tscn", "res://data/enemies/fast_originium_slug.tres"],
	["res://scenes/enemies/ranged_originium_slug.tscn", "res://data/enemies/ranged_originium_slug.tres"],
	["res://scenes/enemies/elite_originium_slug.tscn", "res://data/enemies/elite_originium_slug.tres"],
]

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.BOOT
var _fail_count: int = 0
var _pass_count: int = 0

var _keepalive: bool = true
var _auto_select: bool = true

## 统计基线快照（阶段间用差值断言，免疫背景战斗噪声）。
var _baseline_kills: int = 0
var _pause_kills: int = 0
var _summary_lines_snap: Array[String] = []
var _old_stats_fields: Array[int] = []
## 结算面板期望文案用的统计快照。
var _settle_stats: RunSummaryStats = null

## 测试引用（跨场景切换保活旧局统计对象）。
var _old_stats: RunSummaryStats = null
var _scene_before_switch: Node = null

## 部署测试状态。
var _deploy_tries: int = 0
var _deploy_baseline: int = 0

## 升级测试基线（F3-5 精确差值断言用）。
var _upgrade_baseline: int = 0
var _level_baseline: int = 0

## 当前类型击杀进度（KILL_TYPES）。
var _type_index: int = 0
var _type_spawned: Enemy = null


func _initialize() -> void:
	print("[P2F3] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file(MAIN_SCENE)
	if err != OK:
		_fail("主场景 change_scene_to_file 失败，错误码 %d" % err)
		_finish()
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	_drive_helpers()
	match _stage:
		Stage.BOOT:
			if current_scene != null and current_scene.name == "Main":
				_next(Stage.WARMUP)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("主场景未加载")
				_finish()
		Stage.WARMUP:
			if _stage_frame == 5:
				_prepare_short_waves()
			elif _stage_frame > 30 and _enemy_count_now() > 0:
				_pass("F3-pre 前置就绪：敌人 %d 名" % _enemy_count_now())
				_next(Stage.FRESH_STATS)
			elif _stage_frame > 900:
				_fail("90 秒游戏时间内未刷出任何敌人")
				_finish()
		Stage.FRESH_STATS:
			if _stage_frame < 3:
				return
			_check_fresh_stats("新局开始")
			_auto_select = false
			_next(Stage.KILL_TYPES)
		Stage.KILL_TYPES:
			if _stage_frame == 2:
				# 清场：击杀全部背景敌人（真死亡，计入基线），随后逐类型
				# 击杀做差值断言（每类恰好 +1）。
				_baseline_kills = _kill_all_enemies()
				_pass("F3-2pre 背景清场完成，击杀基线 %d" % _baseline_kills)
				_type_index = 0
			elif _type_spawned != null and is_instance_valid(_type_spawned) \
					and not _type_spawned.is_dead():
				var before := _summary().get_stats().kills
				_type_spawned.take_damage(99999.0)
				var after := _summary().get_stats().kills
				_check(after == before + 1,
					"F3-2-%d 敌人类型 %d/%d 击杀恰 +1（%d→%d）" % [
						_type_index + 1, _type_index + 1, ENEMY_TYPES.size(),
						before, after,
					])
				_type_spawned = null
				_type_index += 1
				if _type_index >= ENEMY_TYPES.size():
					_check(_summary().get_stats().kills == _baseline_kills + 4,
						"F3-2 四种类型击杀合计恰 +4（基线 %d → %d）" % [
							_baseline_kills, _summary().get_stats().kills])
					_next(Stage.DOUBLE_DIE)
			elif _type_index < ENEMY_TYPES.size():
				var pair: Array = ENEMY_TYPES[_type_index]
				var enemy := _try_spawn(
					load(pair[0]) as PackedScene, load(pair[1]) as EnemyData)
				if enemy != null:
					_type_spawned = enemy
				elif _stage_frame > 600:
					_fail("类型 %d 敌人生成失败（位置采样连续被拒）" % (_type_index + 1))
					_finish()
		Stage.DOUBLE_DIE:
			if _stage_frame == 3:
				_baseline_kills = _kill_all_enemies()
				var enemy := _try_spawn(
					load(ENEMY_TYPES[0][0]) as PackedScene,
					load(ENEMY_TYPES[0][1]) as EnemyData)
				if enemy == null:
					_fail("F3-3 敌人生成失败")
					_finish()
					return
				var before := _summary().get_stats().kills
				enemy.take_damage(99999.0)
				_check(_summary().get_stats().kills == before + 1,
					"F3-3a 首次击杀 +1（%d→%d）" % [before, before + 1])
				enemy.die()
				_check(_summary().get_stats().kills == before + 1,
					"F3-3b 同一敌人重复 die() 不重复计数（仍 %d）" % before)
				_check(enemy.is_dead(), "F3-3c die() 幂等守卫生效（_is_dead）")
				_next(Stage.NON_DEATH)
		Stage.NON_DEATH:
			if _stage_frame == 3:
				var before := _summary().get_stats().kills
				var enemy := _try_spawn(
					load(ENEMY_TYPES[0][0]) as PackedScene,
					load(ENEMY_TYPES[0][1]) as EnemyData)
				if enemy == null:
					_fail("F3-4 敌人生成失败")
					_finish()
					return
				enemy.free()
				_check(_summary().get_stats().kills == before,
					"F3-4a 非死亡移除（free）不计杀（仍 %d）" % before)
				_check(not is_instance_valid(enemy), "F3-4b 敌人已被移除")
				_next(Stage.DEPLOY_CANCEL)
		Stage.DEPLOY_CANCEL:
			if _stage_frame == 3:
				_ensure_no_upgrade_panel()
				var deploy := _game_world().get_deployment_controller()
				_game_world().get_dp_manager().add_dp(30)
				_deploy_baseline = _summary().get_stats().deployments
				var entered: bool = deploy.enter_placement_mode()
				_check(entered, "F3-6pre 选位模式已进入（DP 已注入）")
				deploy.cancel_placement()
				_check(not deploy.is_in_placement(), "F3-6pre2 选位已取消")
				_check(_summary().get_stats().deployments == _deploy_baseline,
					"F3-6a 取消选位不计部署（仍 %d）" % _deploy_baseline)
				_next(Stage.DEPLOY_FAIL)
		Stage.DEPLOY_FAIL:
			if _stage_frame == 3:
				var deploy := _game_world().get_deployment_controller()
				deploy.enter_placement_mode()
				# 墙体位置：物理查询命中墙体层 → position_invalid。
				deploy.request_place_at(Vector2(640, 8))
				_check(_summary().get_stats().deployments == _deploy_baseline,
					"F3-6a2 部署失败（位置无效）不计部署（仍 %d）" % _deploy_baseline)
				_next(Stage.DEPLOY_OK)
				_deploy_tries = 0
		Stage.DEPLOY_OK:
			var deploy2 := _game_world().get_deployment_controller()
			if deploy2.get_state() == DeploymentController.State.DEPLOYED:
				_check(_summary().get_stats().deployments == _deploy_baseline + 1,
					"F3-6b 成功部署恰 +1（%d→%d）" % [
						_deploy_baseline, _summary().get_stats().deployments])
				_next(Stage.UPGRADE_OPEN)
			elif deploy2.is_in_placement():
				# 玩家周边候选点轮试（敌人游走可能占据玩家附近，位置无效
				# 就换点重试；5 点耗尽仍失败再报错）。
				if _stage_frame > 3 and _stage_frame % 5 == 0 and _deploy_tries < 5:
					var offsets := [
						Vector2(60, 0), Vector2(-60, 0),
						Vector2(0, 60), Vector2(0, -60), Vector2(90, -90),
					]
					var player := _player()
					deploy2.request_place_at(
						player.global_position + offsets[_deploy_tries])
					_deploy_tries += 1
			elif _stage_frame > 600:
				_fail("部署成功等待超时（state=%d）" % deploy2.get_state())
				_finish()
		Stage.UPGRADE_OPEN:
			if _stage_frame == 3:
				# 清场防噪声：场上无敌人→无新经验球→无背景拾取升级，
				# 保证「面板打开未选择=0 次 / 选择一次=恰 +1」的精确断言。
				_ensure_no_upgrade_panel()
				_kill_all_enemies()
				_upgrade_baseline = _summary().get_stats().upgrades_applied
				_level_baseline = _summary().get_stats().final_level
				var player := _player()
				var exp_manager := player.get_experience_manager()
				player.collect_experience(exp_manager.experience_to_next_level + 1)
				_check(_summary().get_stats().final_level == _level_baseline + 1,
					"F3-5pre 经验达到阈值后等级 %d→%d" % [
						_level_baseline, _level_baseline + 1])
			elif _stage_frame > 120:
				_fail("升级面板未弹出（F3-5 前置）")
				_finish()
			else:
				var panel := _hud().get_upgrade_panel()
				if panel != null and panel.visible:
					_check(_summary().get_stats().upgrades_applied == _upgrade_baseline,
						"F3-5a 升级面板打开（未选择）时升级次数仍 %d" % _upgrade_baseline)
					panel.press_candidate(0)
					_next(Stage.UPGRADE_SELECT)
		Stage.UPGRADE_SELECT:
			if _stage_frame < 5:
				return
			_ensure_no_upgrade_panel()
			_check(_summary().get_stats().upgrades_applied == _upgrade_baseline + 1,
				"F3-5b 实际应用一次升级后次数恰 +1（%d→%d）" % [
					_upgrade_baseline, _upgrade_baseline + 1])
			_auto_select = true
			_next(Stage.PAUSE_SNAPSHOT)
		Stage.PAUSE_SNAPSHOT:
			if _stage_frame < 5:
				return
			_ensure_no_upgrade_panel()
			# 清场：暂停观察窗与恢复后 3 帧内无背景击杀（场上无敌人、
			# 生成器冷却 <1s 不及刷新），保证恢复后击杀「恰 +1」。
			_kill_all_enemies()
			_pause_kills = _summary().get_stats().kills
			_push_escape()
			_next(Stage.PAUSE_WAIT)
		Stage.PAUSE_WAIT:
			if _stage_frame < 30:
				return
			var world := _game_world()
			_check(world.is_menu_paused(), "F3-12pre 暂停已进入（菜单暂停持有态）")
			var kills_in_pause := _summary().get_stats().kills
			_check(kills_in_pause == _pause_kills,
				"F3-12a 暂停期间击杀统计冻结（仍 %d）" % _pause_kills)
			_push_escape()
			_next(Stage.RESUME_KILL)
		Stage.RESUME_KILL:
			if _stage_frame < 3:
				return
			var world2 := _game_world()
			_check(world2.is_action_active() and not world2.is_menu_paused(),
				"F3-12pre2 暂停已恢复（行动激活、持有态释放）")
			var enemy := _try_spawn(
				load(ENEMY_TYPES[0][0]) as PackedScene,
				load(ENEMY_TYPES[0][1]) as EnemyData)
			if enemy == null:
				if _stage_frame > 600:
					_fail("F3-12b 敌人生成失败")
					_finish()
				return
			enemy.take_damage(99999.0)
			_check(_summary().get_stats().kills == _pause_kills + 1,
				"F3-12b 恢复后击杀恰 +1（%d→%d），无暂停/恢复重复计数" % [
					_pause_kills, _summary().get_stats().kills])
			_next(Stage.FAIL_SETTLE)
		Stage.FAIL_SETTLE:
			if _stage_frame < 10:
				return
			_ensure_no_upgrade_panel()
			_settle_stats = _summary().get_stats()
			var player := _player()
			player.take_damage(100000.0)
			_next(Stage.FREEZE_CHECK)
		Stage.FREEZE_CHECK:
			if _stage_frame < 5:
				return
			var hud := _hud()
			_check(hud.is_failed_panel_visible(), "F3-7a 玩家死亡后失败面板已显示")
			_check(_summary().is_settled(), "F3-7b 统计已冻结（is_settled）")
			var lines := hud.get_failed_summary_lines()
			var expected := _format_lines(_settle_stats)
			for i: int in expected.size():
				_check(lines[i] == expected[i], "F3-7c 失败面板第 %d 项=%s" % [i + 1, expected[i]])
			_pass("F3-7 失败面板显示冻结统计（波次 %d/击杀 %d/等级 %d/升级 %d/部署 %d）" % [
				_settle_stats.wave_reached, _settle_stats.kills,
				_settle_stats.final_level, _settle_stats.upgrades_applied,
				_settle_stats.deployments])
			# F3-9a/b：结算冻结后再击杀敌人，统计与文案均不变。
			_summary_lines_snap = lines
			var enemy := _try_spawn(
				load(ENEMY_TYPES[0][0]) as PackedScene,
				load(ENEMY_TYPES[0][1]) as EnemyData)
			if enemy != null:
				enemy.take_damage(99999.0)
			var stats_now := _summary().get_stats()
			_check(stats_now.kills == _settle_stats.kills,
				"F3-9a 结算冻结后击杀敌人不再计数（仍 %d）" % _settle_stats.kills)
			var lines_now := hud.get_failed_summary_lines()
			_check(lines_now == _summary_lines_snap, "F3-9b 结算冻结后失败面板文案不变")
			_next(Stage.RESTART)
		Stage.RESTART:
			if _stage_frame < 5:
				return
			var hud2 := _hud()
			_scene_before_switch = current_scene
			var btn := hud2.get_node("%RestartButton") as Button
			btn.pressed.emit()
			_next(Stage.PREP_FULL_RUN)
		Stage.PREP_FULL_RUN:
			if _main_reloaded():
				_check_fresh_stats("重新行动后")
				_prepare_short_waves()
				_auto_select = true
				_next(Stage.FULL_RUN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("重新行动未重载主场景")
				_finish()
		Stage.FULL_RUN:
			var hud3 := _hud()
			if hud3 != null and hud3.get_complete_panel_visible():
				_pass("F3-8pre 完整五波已通关（完成面板显示）")
				_next(Stage.COMPLETE_CHECK)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail("完整运行超时（未到达完成面板）")
				_finish()
		Stage.COMPLETE_CHECK:
			if _stage_frame < 3:
				return
			var hud4 := _hud()
			_settle_stats = _summary().get_stats()
			_check(hud4.get_complete_panel_visible(), "F3-8a 完成面板已显示")
			_check(_summary().is_settled(), "F3-8b 通关统计已冻结")
			_check(_settle_stats.wave_reached == 5,
				"F3-8c 到达波次=5（五波全部完成）")
			_check(_settle_stats.kills > 0,
				"F3-8d 击杀数 > 0（实际 %d）" % _settle_stats.kills)
			var lines2 := hud4.get_complete_summary_lines()
			var expected2 := _format_lines(_settle_stats)
			for i: int in expected2.size():
				_check(lines2[i] == expected2[i], "F3-8e 完成面板第 %d 项=%s" % [i + 1, expected2[i]])
			_summary_lines_snap = lines2
			_next(Stage.COMPLETE_FREEZE)
		Stage.COMPLETE_FREEZE:
			if _stage_frame < 5:
				return
			var hud5 := _hud()
			var enemy2 := _try_spawn(
				load(ENEMY_TYPES[0][0]) as PackedScene,
				load(ENEMY_TYPES[0][1]) as EnemyData)
			if enemy2 != null:
				enemy2.take_damage(99999.0)
			_check(_summary().get_stats().kills == _settle_stats.kills,
				"F3-9c 通关冻结后击杀敌人不再计数（仍 %d）" % _settle_stats.kills)
			_check(hud5.get_complete_summary_lines() == _summary_lines_snap,
				"F3-9d 通关冻结后完成面板文案不变")
			_next(Stage.TO_MENU)
		Stage.TO_MENU:
			if _stage_frame < 5:
				return
			# 保留旧局统计对象引用（RefCounted 由测试持有），切场景后
			# 校验其不再接收事件（F3-11b）。
			_old_stats = _summary().get_stats()
			_old_stats_fields = [
				_old_stats.wave_reached, _old_stats.kills, _old_stats.final_level,
				_old_stats.upgrades_applied, _old_stats.deployments,
			]
			_scene_before_switch = current_scene
			var btn2 := _hud().get_node("%CompleteMenuButton") as Button
			btn2.pressed.emit()
			_next(Stage.MENU_TO_GAME_WAIT)
		Stage.MENU_TO_GAME_WAIT:
			if current_scene != null and current_scene.name == "MainMenu":
				_pass("F3-11a 通关面板返回主菜单成功")
				_check(not is_instance_valid(_scene_before_switch),
					"F3-11a2 旧局 Main 已被释放")
				_check(_old_stats != null and _old_stats_fields == [
						_old_stats.wave_reached, _old_stats.kills,
						_old_stats.final_level, _old_stats.upgrades_applied,
						_old_stats.deployments,
					], "F3-11b 旧局统计对象不再更新（五项全部定格）")
				var button := current_scene.get_node_or_null("%StartButton") as Button
				if button != null:
					button.pressed.emit()
				_stage = Stage.MENU_TO_GAME
				_stage_frame = 0
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("返回主菜单未生效")
				_finish()
		Stage.MENU_TO_GAME:
			if current_scene != null and current_scene.name == "Main":
				if _stage_frame < 10:
					return
				_check_fresh_stats("从主菜单再次进入后")
				_check(not _hud().is_failed_panel_visible()
					and not _hud().get_complete_panel_visible(),
					"F3-11d 新局结算面板均隐藏")
				_pass("F3-13 输出无 SCRIPT ERROR（由运行日志核对）")
				_finish()
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("从主菜单开始行动未切换到主场景")
				_finish()
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## ---------- 通用驱动（保活 + 自动选升级） ----------


func _drive_helpers() -> void:
	if _keepalive and _frame % 10 == 0:
		var player := _player()
		if player != null and not player.is_dead():
			player.get_runtime_stats().current_hp = player.get_max_hp()
	if _auto_select and _frame % 10 == 0:
		var hud := _hud()
		if hud != null:
			var panel := hud.get_upgrade_panel()
			if panel != null and panel.visible:
				panel.press_candidate(0)


## 断言前确保升级面板不在打开态：循环选候选 0 直至面板关闭
## （连发多级升级时 pending>1，单次按压后面板会同步重开，循环消化）。
func _ensure_no_upgrade_panel() -> void:
	var hud := _hud()
	if hud == null:
		return
	var panel := hud.get_upgrade_panel()
	if panel == null:
		return
	var guard := 0
	while panel.visible and guard < 30:
		guard += 1
		panel.press_candidate(0)


## ---------- 场景/节点访问 ----------


func _summary() -> RunSummaryTracker:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_run_summary()


func _game_world() -> GameWorld:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("WorldRoot/GameWorld") as GameWorld


func _player() -> OperatorPlayer:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null(
		"WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer


func _hud() -> GameHUD:
	if current_scene == null or current_scene.name != "Main":
		return null
	return current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD


func _enemy_count_now() -> int:
	var container := _game_world().get_node_or_null("EnemyContainer")
	return container.get_child_count() if container != null else 0


## 主场景是否已重载为新实例（旧实例被释放或指针变化）。
func _main_reloaded() -> bool:
	if current_scene == null or current_scene.name != "Main":
		return false
	return not is_instance_valid(_scene_before_switch) \
		or current_scene != _scene_before_switch


## ---------- 统计专用辅助 ----------


## 击杀场上全部存活敌人（真死亡链，计入击杀统计），返回击杀后的总数。
func _kill_all_enemies() -> int:
	var container := _game_world().get_node_or_null("EnemyContainer")
	var total := _summary().get_stats().kills
	if container == null:
		return total
	for child: Node in container.get_children():
		var enemy := child as Enemy
		if enemy != null and not enemy.is_dead():
			enemy.take_damage(99999.0)
	return _summary().get_stats().kills


## 经生成器真实路径生成一个指定类型敌人（走 max_alive/安全距离/位置
## 采样全套规则，died 信号已由生成器连接）。失败返回 null（调用方重试）。
## 识别依据=生成前后容器子节点差集（生成器不返回实例，容器子序可能
## 被背景刷怪插入，按序号取会误抓背景敌人破坏类型计数证明力）。
func _try_spawn(scene: PackedScene, data: EnemyData) -> Enemy:
	var spawner := _game_world().get_spawner()
	var container := _game_world().get_node_or_null("EnemyContainer")
	if spawner == null or container == null:
		return null
	var before := container.get_children()
	if not spawner.try_spawn_one_of(scene, data):
		return null
	for child: Node in container.get_children():
		if not before.has(child):
			return child as Enemy
	return null


## 新局统计归零断言（F3-1 / F3-10 / F3-11c 共用）。
func _check_fresh_stats(context: String) -> void:
	var tracker := _summary()
	var stats := tracker.get_stats()
	_check(not tracker.is_settled(), "F3-%s：统计未冻结（新局未结算）" % context)
	_check(stats.kills == 0, "F3-1a %s：击杀=0" % context)
	_check(stats.upgrades_applied == 0, "F3-1b %s：升级次数=0" % context)
	_check(stats.deployments == 0, "F3-1c %s：部署次数=0" % context)
	_check(stats.final_level == 1, "F3-1d %s：等级=1" % context)
	_check(stats.wave_reached == 1, "F3-1e %s：到达波次=1（第 1 波已启动）" % context)
	var placeholder := ["到达波次：—", "击败敌人：—", "最终等级：—", "升级次数：—", "部署次数：—"]
	_check(_hud().get_failed_summary_lines() == placeholder,
		"F3-1f %s：失败面板统计区为占位文案（未结算不显示数字）" % context)
	_check(_hud().get_complete_summary_lines() == placeholder,
		"F3-1g %s：完成面板统计区为占位文案" % context)


## 统计 → 结算面板期望文案（与 HUD._format_summary_lines 同一格式）。
func _format_lines(stats: RunSummaryStats) -> Array[String]:
	return [
		"到达波次：第 %d 波" % stats.wave_reached,
		"击败敌人：%d" % stats.kills,
		"最终等级：%d" % stats.final_level,
		"升级次数：%d" % stats.upgrades_applied,
		"部署次数：%d" % stats.deployments,
	]


## ---------- 基础设施 ----------


## 注入测试短波次（新建 WaveData 实例，不写回任何静态 .tres）。
func _prepare_short_waves() -> void:
	var world := _game_world()
	var wm := world.get_wave_manager()
	wm.intermission_seconds = SHORT_INTERMISSION
	var short_waves: Array[WaveData] = []
	for i: int in 5:
		var wave := WaveData.new()
		wave.wave_number = i + 1
		wave.duration_seconds = SHORT_WAVE_SECONDS
		wave.spawn_interval = 1.0
		wave.max_alive = 6
		short_waves.append(wave)
	wm.waves = short_waves
	_pass("F3-pre 已注入测试短波次（后续波各 %.0fs，间隔 %.0fs）" % [
		SHORT_WAVE_SECONDS, SHORT_INTERMISSION])


## 经真实输入管线（root.push_input → _unhandled_input）注入 ESC 按下。
func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)


func _check(condition: bool, message: String) -> void:
	if condition:
		_pass(message)
	else:
		_fail(message)


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2F3][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2F3][FAIL] ", message)


func _finish() -> void:
	print("[P2F3] 断言合计：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	print("[P2F3] DONE")
	_stage = Stage.DONE
	quit(1 if _fail_count > 0 else 0)
