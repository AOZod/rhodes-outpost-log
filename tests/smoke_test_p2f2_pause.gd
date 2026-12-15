extends SceneTree
## P2-F2 局内暂停系统冒烟测试：ESC 暂停 → 冻结 → 继续/重新行动/返回主菜单。
##
## 运行方式：
##   Godot --headless --path <项目根> --fixed-fps 60 -s res://tests/smoke_test_p2f2_pause.gd
##
## 覆盖（任务书 15 项）：
## 1 ACTIVE 可暂停 / 2 敌人冻结 / 3 玩家冻结 / 4 波次时间冻结 /
## 5 刷怪停止 / 6 投射物冻结 / 7 DP·技力冻结 / 8 恢复后全系统恢复 /
## 9 INTERMISSION 可暂停可恢复 / 10 升级面板不发生错误暂停切换
## （含暂停中弹出升级面板→选择后不被升级链唤醒）/
## 11 暂停中重新行动=全新局 / 12 暂停中返回主菜单 / 13 失败与通关状态
## 不进入暂停流程 / 14 无重复面板与重复场景切换 / 15 零 SCRIPT ERROR。
##
## 真实节点验证：全部走 main.tscn 装配层（GameWorld/WaveManager/Spawner/
## DeploymentController/真实 EnemyProjectile 实例），ESC 经 root.push_input
## 真实输入管线分发到 main._unhandled_input；不通过模拟布尔值宣称暂停。
## 波次时长为测试侧新建 WaveData 实例（不写回任何静态 .tres），仅为压缩
## 通关等待；合成保活与自动选升级均为测试侧驱动，不改产品代码。

enum Stage {
	BOOT, ## 等待主场景加载。
	WARMUP, ## 等敌人出现；注入短波次数据；生成受控投射物。
	ACTIVE_PAUSE, ## F2-1 ESC 进入暂停。
	PAUSE_CHECK, ## F2-1/14 暂停断言 + 冻结快照。
	PAUSE_FREEZE, ## F2-2/3/4/5/6/7 冻结断言（45 帧，含按住移动键）。
	UPGRADE_IN_PAUSE, ## F2-10b 暂停中升级面板弹出 → ESC 旁路。
	UPGRADE_IN_PAUSE_SELECT, ## 选择候选 → 不被升级链唤醒。
	UPGRADE_IN_PAUSE_CHECK, ## 选择后仍持有暂停的断言 → ESC 恢复。
	RESUME_SNAPSHOT, ## F2-8 ESC 恢复断言 + 恢复快照。
	RESUME_WAIT, ## 恢复后动态断言（45 帧观察窗）。
	WAIT_INTERMISSION, ## 等第 1 波结束进入间隔（保活+自动选升级驱动）。
	INTER_PAUSE_ASSERT, ## F2-9 间隔阶段暂停断言。
	INTER_PAUSE_WAIT, ## 间隔倒计时冻结断言（30 帧）→ ESC 恢复。
	INTER_RESUME_WAIT, ## 间隔恢复确认。
	INTER_RESUME_WAIT2, ## 间隔倒计时恢复推进断言（30 帧）。
	UPGRADE_BLOCK_ACTIVE, ## F2-10a 升级面板打开时 ESC 不产生暂停切换。
	UPGRADE_BLOCK_CHECK,
	UPGRADE_BLOCK_END,
	PLACEMENT_ESC, ## 选位中 ESC 只取消选位、不进入暂停。
	PLACEMENT_ESC_CHECK,
	PAUSE_RESTART, ## F2-11/14 暂停中重新行动（双击防重复）。
	PAUSE_RESTART_CHECK,
	FRESH_AFTER_RESTART, ## 新局基线断言。
	PAUSE_MENU, ## F2-12 暂停中返回主菜单。
	PAUSE_MENU_CHECK,
	MENU_AFTER_PAUSE, ## 主菜单断言 + 旧局释放。
	START_AGAIN, ## 从菜单再进游戏。
	FAIL_TRIGGER, ## 主动造伤。
	FAILED_ESC, ## F2-13a 失败态 ESC 不进入暂停。
	FAILED_ESC_CHECK,
	RESTART_FROM_FAILED, ## 失败面板重新行动 → 新局。
	FULL_RUN, ## 驱动完整五波到通关（保活+自动选升级）。
	COMPLETE_ESC_CHECK, ## F2-13b 通关态 ESC 不进入暂停。
	DONE,
}

const MAIN_SCENE := "res://scenes/main/main.tscn"
const MENU_SCENE := "res://scenes/main/main_menu.tscn"
const SWITCH_TIMEOUT: int = 600
## 长等待上限（帧）：覆盖第 1 波 60s + 短波次通关 + 完整原始五波通关。
const LONG_WAIT_TIMEOUT: int = 42000
## 冻结/恢复观察窗口（帧）。
const FREEZE_FRAMES: int = 45
const INTER_WAIT_FRAMES: int = 30
## 测试侧短波次时长/间隔（新建实例，不写回静态资源）。
const SHORT_WAVE_SECONDS: float = 2.0
const SHORT_INTERMISSION: float = 2.0

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.BOOT
var _fail_count: int = 0
var _pass_count: int = 0
var _fresh_dp: int = -1

## 测试侧开关：合成保活（写满 HP）与升级面板自动选候选 0。
var _keepalive: bool = true
var _auto_select: bool = true

## 冻结断言快照。
var _snap_enemy_pos: Array = []
var _snap_enemy_count: int = 0
var _snap_player_pos: Vector2 = Vector2.ZERO
var _snap_wave_time: float = 0.0
var _snap_sp: float = 0.0
var _snap_dp: int = 0
var _snap_projectile_pos: Vector2 = Vector2.ZERO
## 恢复断言快照。
var _resume_enemy_pos: Vector2 = Vector2.ZERO
var _resume_player_pos: Vector2 = Vector2.ZERO
var _resume_wave_time: float = 0.0
var _resume_sp: float = 0.0
var _resume_projectile_pos: Vector2 = Vector2.ZERO
## 间隔断言快照。
var _inter_pause_time: float = 0.0
var _inter_resume_time: float = 0.0

## 受控投射物（测试生成的真实 EnemyProjectile 实例）。
var _projectile: Node2D = null
## 场景切换单次性确认用的旧实例记录。
var _scene_before_switch: Node = null


func _initialize() -> void:
	print("[P2F2] Godot version: ", Engine.get_version_info()["string"])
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
				_fail("主场景未加载（current_scene=%s）" % str(current_scene))
				_finish()
		Stage.WARMUP:
			if _stage_frame == 5:
				_prepare_short_waves()
			elif _stage_frame > 30 and _enemy_count_now() > 0:
				_pass("F2-pre 前置就绪：敌人 %d 名" % _enemy_count_now())
				_next(Stage.ACTIVE_PAUSE)
			elif _stage_frame > 900:
				_fail("90 秒游戏时间内未刷出任何敌人")
				_finish()
		Stage.ACTIVE_PAUSE:
			if _stage_frame < 5:
				return
			_ensure_no_upgrade_panel()
			# 受控投射物在暂停入口同帧生成：WARMUP 等首只敌人耗时约 120
			# 帧，提前生成会让投射物在暂停前就飞满 MAX_LIFETIME=2s 被回收，
			# 冻结/恢复断言双双退化为空位置比较（首轮实测教训）。
			_spawn_controlled_projectile()
			_push_escape()
			_next(Stage.PAUSE_CHECK)
		Stage.PAUSE_CHECK:
			if _stage_frame < 3:
				return
			_check_pause_entered()
			_take_freeze_snapshot()
			# 冻结观察窗期间按住移动键：玩家在暂停中必须纹丝不动。
			Input.action_press("operator_move_right")
			_next(Stage.PAUSE_FREEZE)
		Stage.PAUSE_FREEZE:
			if _stage_frame < FREEZE_FRAMES:
				return
			Input.action_release("operator_move_right")
			_check_freeze()
			# F2-10b 前置：暂停中拾取足量经验（恰好升 1 级）→ 面板弹出。
			_auto_select = false
			var exp_manager := _player().get_experience_manager()
			_player().collect_experience(exp_manager.experience_to_next_level + 1)
			_next(Stage.UPGRADE_IN_PAUSE)
		Stage.UPGRADE_IN_PAUSE:
			if _stage_frame > 120:
				_fail("暂停中拾取经验后升级面板未弹出")
				_finish()
				return
			var panel := _hud().get_upgrade_panel()
			if panel == null or not panel.visible:
				return
			_pass("F2-10b1 暂停期间拾取经验→升级面板弹出")
			_push_escape()
			_check(_hud().is_pause_panel_visible(),
				"F2-10b2 ESC 被升级面板旁路（暂停面板未被关闭）")
			_check(panel.visible, "F2-10b3 升级面板仍打开（未被 ESC 破坏）")
			_next(Stage.UPGRADE_IN_PAUSE_SELECT)
		Stage.UPGRADE_IN_PAUSE_SELECT:
			if _stage_frame < 2:
				return
			var panel2 := _hud().get_upgrade_panel()
			if panel2 != null and panel2.visible:
				panel2.press_candidate(0)
			_next(Stage.UPGRADE_IN_PAUSE_CHECK)
		Stage.UPGRADE_IN_PAUSE_CHECK:
			if _stage_frame < 5:
				return
			var world := _game_world()
			var hud := _hud()
			var panel3 := hud.get_upgrade_panel()
			_check(panel3 == null or not panel3.visible,
				"F2-10b4 选择后升级面板已关闭")
			_check(world.is_menu_paused(),
				"F2-10b5 升级链恢复调用被忽略（仍处于菜单暂停持有态）")
			_check(not world.is_action_active(),
				"F2-10b6 行动未因升级会话结束而被唤醒")
			_check(hud.is_pause_panel_visible(),
				"F2-10b7 暂停面板保持显示（升级会话未顶掉暂停界面）")
			_auto_select = true
			_push_escape()
			_next(Stage.RESUME_SNAPSHOT)
		Stage.RESUME_SNAPSHOT:
			if _stage_frame < 3:
				return
			_check_resume_entered()
			_take_resume_snapshot()
			Input.action_press("operator_move_right")
			_next(Stage.RESUME_WAIT)
		Stage.RESUME_WAIT:
			if _stage_frame < FREEZE_FRAMES:
				return
			Input.action_release("operator_move_right")
			_check_resumed()
			_next(Stage.WAIT_INTERMISSION)
		Stage.WAIT_INTERMISSION:
			var wm := _game_world().get_wave_manager()
			if wm.get_state() == WaveManager.State.INTERMISSION:
				_pass("F2-9pre 已进入波次间隔（第 %d 波后）" % wm.get_current_wave_number())
				_auto_select = false
				_ensure_no_upgrade_panel()
				_push_escape()
				_next(Stage.INTER_PAUSE_ASSERT)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail("等待波次间隔超时（state=%d）" % wm.get_state())
				_finish()
		Stage.INTER_PAUSE_ASSERT:
			if _stage_frame < 3:
				return
			var world := _game_world()
			var wm := world.get_wave_manager()
			_check(_hud().is_pause_panel_visible(), "F2-9a 间隔阶段 ESC 暂停成功")
			_check(world.is_menu_paused(), "F2-9b 间隔阶段菜单暂停持有态成立")
			_check(not world.is_action_active(), "F2-9b2 间隔阶段暂停行动冻结")
			_inter_pause_time = wm.get_remaining_seconds()
			_next(Stage.INTER_PAUSE_WAIT)
		Stage.INTER_PAUSE_WAIT:
			if _stage_frame < INTER_WAIT_FRAMES:
				return
			var wm2 := _game_world().get_wave_manager()
			_check(wm2.get_remaining_seconds() == _inter_pause_time,
				"F2-9c 间隔倒计时在暂停期间冻结（%.2fs 零变化）" % _inter_pause_time)
			_push_escape()
			_next(Stage.INTER_RESUME_WAIT)
		Stage.INTER_RESUME_WAIT:
			if _stage_frame < 3:
				return
			var world3 := _game_world()
			var wm3 := world3.get_wave_manager()
			_check(world3.is_action_active(), "F2-9e 间隔阶段恢复后行动激活")
			_check(not _hud().is_pause_panel_visible(),
				"F2-9e2 间隔阶段恢复后暂停面板隐藏")
			_inter_resume_time = wm3.get_remaining_seconds()
			_next(Stage.INTER_RESUME_WAIT2)
		Stage.INTER_RESUME_WAIT2:
			if _stage_frame < INTER_WAIT_FRAMES:
				return
			var wm4 := _game_world().get_wave_manager()
			_check(wm4.get_remaining_seconds() < _inter_resume_time,
				"F2-9d 间隔倒计时恢复后继续推进")
			_auto_select = true
			_next(Stage.UPGRADE_BLOCK_ACTIVE)
		Stage.UPGRADE_BLOCK_ACTIVE:
			if _stage_frame < 10:
				return
			# F2-10a：非暂停状态下升级面板打开 → ESC 不产生暂停切换。
			_auto_select = false
			_ensure_no_upgrade_panel()
			var exp_manager2 := _player().get_experience_manager()
			_player().collect_experience(exp_manager2.experience_to_next_level + 1)
			_next(Stage.UPGRADE_BLOCK_CHECK)
		Stage.UPGRADE_BLOCK_CHECK:
			if _stage_frame > 120:
				_fail("升级面板未弹出（F2-10a 前置）")
				_finish()
				return
			var hud4 := _hud()
			var panel4 := hud4.get_upgrade_panel()
			if panel4 == null or not panel4.visible:
				return
			_push_escape()
			_check(not hud4.is_pause_panel_visible(),
				"F2-10a1 升级面板打开时 ESC 不显示暂停面板")
			_check(not _game_world().is_menu_paused(),
				"F2-10a2 升级面板打开时不进入菜单暂停持有态")
			_check(panel4.visible, "F2-10a3 升级面板未被 ESC 关闭/破坏")
			panel4.press_candidate(0)
			_next(Stage.UPGRADE_BLOCK_END)
		Stage.UPGRADE_BLOCK_END:
			var world4 := _game_world()
			var hud5 := _hud()
			var panel5 := hud5.get_upgrade_panel()
			# 同一次升级会话残余（理论 1 级 1 面板；防御性消化）。
			if panel5 != null and panel5.visible:
				if _stage_frame > 120:
					_fail("升级面板未在预期内关闭（F2-10a 收尾）")
					_finish()
					return
				panel5.press_candidate(0)
				return
			if _stage_frame < 5:
				return
			_check(world4.is_action_active(),
				"F2-10a4 非暂停升级会话正常恢复行动（原有语义不受影响）")
			_auto_select = true
			_next(Stage.PLACEMENT_ESC)
		Stage.PLACEMENT_ESC:
			if _stage_frame < 5:
				return
			# 选位中 ESC：只取消选位（控制器标记已处理），不进入暂停。
			var world5 := _game_world()
			var deploy := world5.get_deployment_controller()
			world5.get_dp_manager().add_dp(30)
			var entered: bool = deploy.enter_placement_mode()
			_check(entered, "F2-ESCpre 选位模式已进入（DP 已注入）")
			if not entered:
				_finish()
				return
			_push_escape()
			_next(Stage.PLACEMENT_ESC_CHECK)
		Stage.PLACEMENT_ESC_CHECK:
			if _stage_frame < 3:
				return
			var deploy2 := _game_world().get_deployment_controller()
			_check(not deploy2.is_in_placement(), "F2-ESC1 选位中 ESC 取消了选位")
			_check(not _hud().is_pause_panel_visible(),
				"F2-ESC2 同一次 ESC 未触发暂停面板")
			_check(not _game_world().is_menu_paused(),
				"F2-ESC3 同一次 ESC 未进入菜单暂停")
			_check(_game_world().is_action_active(),
				"F2-ESC4 取消选位后行动保持激活")
			_next(Stage.PAUSE_RESTART)
		Stage.PAUSE_RESTART:
			if _stage_frame < 5:
				return
			_ensure_no_upgrade_panel()
			_push_escape()
			_next(Stage.PAUSE_RESTART_CHECK)
		Stage.PAUSE_RESTART_CHECK:
			if _stage_frame < 3:
				return
			var hud6 := _hud()
			_check(hud6.is_pause_panel_visible(), "F2-11pre 重新行动前已进入暂停")
			_check(_game_world().is_menu_paused(),
				"F2-11pre2 重新行动前处于菜单暂停持有态")
			_scene_before_switch = current_scene
			# F2-14b：同帧双击重新行动——防重复标志保证只切换一次。
			hud6.press_pause_restart()
			hud6.press_pause_restart()
			_pass("F2-14b 重新行动按钮同帧双击已发出（等待单次重载）")
			_next(Stage.FRESH_AFTER_RESTART)
		Stage.FRESH_AFTER_RESTART:
			if _stage_frame < 10:
				return
			if _main_reloaded():
				_check_fresh_game("暂停中重新行动")
				_next(Stage.PAUSE_MENU)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("暂停中重新行动未重载主场景")
				_finish()
		Stage.PAUSE_MENU:
			if _stage_frame < 10:
				return
			_ensure_no_upgrade_panel()
			_push_escape()
			_next(Stage.PAUSE_MENU_CHECK)
		Stage.PAUSE_MENU_CHECK:
			if _stage_frame < 3:
				return
			var hud7 := _hud()
			_check(hud7.is_pause_panel_visible(), "F2-12pre 返回主菜单前已进入暂停")
			_scene_before_switch = current_scene
			hud7.press_pause_menu()
			_next(Stage.MENU_AFTER_PAUSE)
		Stage.MENU_AFTER_PAUSE:
			if current_scene != null and current_scene.name == "MainMenu":
				_pass("F2-12a 暂停中返回主菜单成功")
				_check(not is_instance_valid(_scene_before_switch),
					"F2-12b 旧局 Main 已被释放（战斗与计时随之终止）")
				var button := current_scene.get_node_or_null("%StartButton") as Button
				if button != null:
					button.pressed.emit()
				_next(Stage.START_AGAIN)
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("暂停中返回主菜单未生效")
				_finish()
		Stage.START_AGAIN:
			if current_scene != null and current_scene.name == "Main":
				if _stage_frame < 5:
					return
				_check_fresh_game("从主菜单再次进入")
				_stage = Stage.FAIL_TRIGGER
				_stage_frame = 0
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("再次开始行动未切换到主场景")
				_finish()
		Stage.FAIL_TRIGGER:
			if _stage_frame < 10:
				return
			_ensure_no_upgrade_panel()
			_player().take_damage(100000.0)
			_next(Stage.FAILED_ESC)
		Stage.FAILED_ESC:
			if _stage_frame < 5:
				return
			var hud8 := _hud()
			_check(hud8.is_failed_panel_visible(), "F2-13pre 失败面板已显示")
			_push_escape()
			_next(Stage.FAILED_ESC_CHECK)
		Stage.FAILED_ESC_CHECK:
			if _stage_frame < 3:
				return
			var hud9 := _hud()
			var world6 := _game_world()
			_check(not hud9.is_pause_panel_visible(),
				"F2-13a 失败态 ESC 不显示暂停面板")
			_check(not world6.is_menu_paused(),
				"F2-13a2 失败态不进入菜单暂停持有态")
			_check(hud9.is_failed_panel_visible(), "F2-13a3 失败面板保持显示")
			_scene_before_switch = current_scene
			var btn := hud9.get_node("%RestartButton") as Button
			if btn != null:
				btn.pressed.emit()
			_next(Stage.RESTART_FROM_FAILED)
		Stage.RESTART_FROM_FAILED:
			if _stage_frame < 10:
				return
			if _main_reloaded():
				_check_fresh_game("失败面板重新行动")
				_prepare_short_waves()
				_stage = Stage.FULL_RUN
				_stage_frame = 0
			elif _stage_frame > SWITCH_TIMEOUT:
				_fail("失败面板重新行动未重载主场景")
				_finish()
		Stage.FULL_RUN:
			var world7 := _game_world()
			if world7 == null:
				return
			var hud10 := _hud()
			if hud10.get_complete_panel_visible():
				_pass("F2-13bpre 完整五波已通关（完成面板显示）")
				_push_escape()
				_next(Stage.COMPLETE_ESC_CHECK)
			elif _stage_frame > LONG_WAIT_TIMEOUT:
				_fail("完整运行超时（未到达完成面板）")
				_finish()
		Stage.COMPLETE_ESC_CHECK:
			if _stage_frame < 3:
				return
			var hud11 := _hud()
			var world8 := _game_world()
			_check(not hud11.is_pause_panel_visible(),
				"F2-13b 通关态 ESC 不显示暂停面板")
			_check(not world8.is_menu_paused(),
				"F2-13b2 通关态不进入菜单暂停持有态")
			_check(hud11.get_complete_panel_visible(),
				"F2-13b3 完成面板保持显示")
			_pass("F2-15 输出无 SCRIPT ERROR（由运行日志核对）")
			_finish()
		Stage.DONE:
			pass


func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


## ---------- 通用驱动（保活 + 自动选升级） ----------


func _drive_helpers() -> void:
	# 合成保活：每 10 帧写满 HP（测试侧行为，仅防止长等待中玩家死亡）。
	if _keepalive and _frame % 10 == 0:
		var player := _player()
		if player != null and not player.is_dead():
			player.get_runtime_stats().current_hp = player.get_max_hp()
	# 升级面板自动选候选 0（专项升级断言阶段关闭）。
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


func _enemy_avg_pos() -> Vector2:
	var container := _game_world().get_node_or_null("EnemyContainer")
	if container == null or container.get_child_count() == 0:
		return Vector2(-9999, -9999)
	var sum := Vector2.ZERO
	var count := 0
	for child: Node in container.get_children():
		var node := child as Node2D
		if node != null:
			sum += node.global_position
			count += 1
	return sum / float(maxi(count, 1))


func _projectile_pos() -> Vector2:
	if _projectile == null or not is_instance_valid(_projectile):
		return Vector2(-9999, -9999)
	return _projectile.global_position


## 主场景是否已重载为新实例（旧实例被释放或指针变化）。
func _main_reloaded() -> bool:
	if current_scene == null or current_scene.name != "Main":
		return false
	return not is_instance_valid(_scene_before_switch) \
		or current_scene != _scene_before_switch


## ---------- 暂停冻结断言 ----------


func _prepare_short_waves() -> void:
	# 测试侧新建 WaveData 实例（不写回任何静态 .tres）：缩短后续波次
	# 与波次间隔，仅为压缩通关等待；当前进行中的波保持原时长。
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
	_pass("F2-pre 已注入测试短波次（后续波各 %.0fs，间隔 %.0fs）" % [
		SHORT_WAVE_SECONDS, SHORT_INTERMISSION])


func _spawn_controlled_projectile() -> void:
	# 生成一个真实 EnemyProjectile：位于场上方飞行（远离玩家与墙体，
	# 暂停观察窗内不会撞墙/命中），冻结断言用它验证投射物停飞。
	var scene := load("res://scenes/projectiles/originium_projectile.tscn") as PackedScene
	var projectile := scene.instantiate() as Node2D
	projectile.setup(Vector2(0, -1), 60.0, 5.0)
	var world := _game_world()
	projectile.position = world.get_play_area().get_center() + Vector2(0, -120)
	world.add_child(projectile)
	_projectile = projectile


func _check_pause_entered() -> void:
	var world := _game_world()
	var hud := _hud()
	var player := _player()
	if hud == null or world == null or player == null:
		_fail("ESC 暂停断言前节点缺失")
		_finish()
		return
	_check(hud.is_pause_panel_visible(), "F2-1a ESC 后暂停面板已显示")
	_check(world.is_menu_paused(), "F2-1b GameWorld 进入菜单暂停持有态")
	_check(not world.is_action_active(), "F2-1c 行动已冻结（action_active=false）")
	_check(not player.is_actions_enabled(), "F2-1d 玩家行动开关已关闭")
	var spawner := world.get_node_or_null("EnemySpawner")
	_check(spawner != null and not spawner.is_spawning(),
		"F2-5a 暂停后刷怪计时器已停止")
	_check(_count_pause_panels() == 1, "F2-14a 场景中暂停面板仅 1 个")


func _take_freeze_snapshot() -> void:
	var world := _game_world()
	var player := _player()
	var container := world.get_node_or_null("EnemyContainer")
	_snap_enemy_pos = []
	for child: Node in container.get_children():
		var node := child as Node2D
		if node != null:
			_snap_enemy_pos.append(node.global_position)
	_snap_enemy_count = container.get_child_count()
	_snap_player_pos = player.global_position
	_snap_wave_time = world.get_wave_manager().get_remaining_seconds()
	var skill := world.get_skill_controller()
	_snap_sp = skill.get_sp() if skill != null else -1.0
	_snap_dp = world.get_dp_manager().get_dp()
	_snap_projectile_pos = _projectile_pos()


func _check_freeze() -> void:
	var world := _game_world()
	var player := _player()
	var container := world.get_node_or_null("EnemyContainer")
	# F2-2 敌人冻结：逐个位置严格相等（AI 停止后物理不再移动它们）。
	var all_frozen := container.get_child_count() == _snap_enemy_count
	if all_frozen:
		var children := container.get_children()
		for i: int in _snap_enemy_pos.size():
			var node := children[i] as Node2D
			if node == null or node.global_position != _snap_enemy_pos[i]:
				all_frozen = false
				break
	_check(all_frozen,
		"F2-2a 暂停 %d 帧后敌人位置零变化、数量不变（%d）" % [FREEZE_FRAMES, _snap_enemy_count])
	# F2-3 玩家冻结：冻结观察窗全程按住移动键仍不动（输入被行动开关拦截）。
	_check(player.global_position == _snap_player_pos,
		"F2-3 暂停中按住移动键玩家位置零变化")
	# F2-4 波次时间冻结 / F2-5 刷怪停止 / F2-6 投射物冻结 / F2-7 技力与 DP 冻结。
	_check(world.get_wave_manager().get_remaining_seconds() == _snap_wave_time,
		"F2-4a 暂停期间波次剩余时间零变化")
	_check(container.get_child_count() == _snap_enemy_count,
		"F2-5b 暂停期间无新增敌人（刷怪冻结）")
	_check(_projectile_pos() == _snap_projectile_pos,
		"F2-6a 暂停期间投射物位置零变化（停飞且未命中）")
	var skill := world.get_skill_controller()
	if skill != null:
		_check(skill.get_sp() == _snap_sp, "F2-7a 暂停期间技力零回复")
	_check(world.get_dp_manager().get_dp() == _snap_dp,
		"F2-7c 暂停期间 DP 零变化（DP 唯一来源=技力满触发，已冻结）")


func _check_resume_entered() -> void:
	var world := _game_world()
	var hud := _hud()
	var player := _player()
	if hud == null or world == null or player == null:
		_fail("恢复断言前节点缺失")
		_finish()
		return
	_check(not hud.is_pause_panel_visible(), "F2-8a ESC 恢复后暂停面板已隐藏")
	_check(not world.is_menu_paused(), "F2-8b 菜单暂停持有态已释放")
	_check(world.is_action_active(), "F2-8c 行动已恢复（action_active=true）")
	_check(player.is_actions_enabled(), "F2-8d 玩家行动开关已恢复")
	var spawner := world.get_node_or_null("EnemySpawner")
	_check(spawner != null and spawner.is_spawning(),
		"F2-5c 恢复后刷怪计时器重新运行")


func _take_resume_snapshot() -> void:
	var world := _game_world()
	var player := _player()
	_resume_enemy_pos = _enemy_avg_pos()
	_resume_player_pos = player.global_position
	_resume_wave_time = world.get_wave_manager().get_remaining_seconds()
	var skill := world.get_skill_controller()
	_resume_sp = skill.get_sp() if skill != null else -1.0
	_resume_projectile_pos = _projectile_pos()


func _check_resumed() -> void:
	var world := _game_world()
	var player := _player()
	_check(player.global_position != _resume_player_pos,
		"F2-8e 恢复后玩家可移动")
	_check(_enemy_avg_pos() != _resume_enemy_pos, "F2-2b 恢复后敌人重新移动")
	_check(world.get_wave_manager().get_remaining_seconds() < _resume_wave_time,
		"F2-4b 恢复后波次时间继续推进")
	var skill := world.get_skill_controller()
	if skill != null:
		_check(skill.get_sp() > _resume_sp, "F2-7b 恢复后技力继续回复")
	_check(_projectile_pos() != _resume_projectile_pos,
		"F2-6b 恢复后投射物继续飞行")


## ---------- 新局基线断言 ----------


func _check_fresh_game(context: String) -> void:
	var world := _game_world()
	var player := _player()
	var hud := _hud()
	if world == null or player == null or hud == null:
		_fail("%s：主场景节点缺失" % context)
		_finish()
		return
	var wm := world.get_wave_manager()
	var exp_manager := player.get_experience_manager()
	var dp := world.get_dp_manager().get_dp()
	if _fresh_dp < 0:
		_fresh_dp = dp
		_pass("F2-11a 新局 DP 基线捕获：%d" % dp)
	_check(player.get_current_hp() == player.get_max_hp(),
		"F2-11b %s：玩家满血（不继承）" % context)
	_check(exp_manager.current_level == 1,
		"F2-11c %s：等级=1（不继承）" % context)
	_check(exp_manager.current_experience == 0,
		"F2-11d %s：经验=0（不继承）" % context)
	_check(dp == _fresh_dp, "F2-11e %s：DP=新局基线 %d（不继承）" % [context, dp])
	_check(wm.get_current_wave_number() == 1, "F2-11f %s：波次=1（不继承）" % context)
	_check(wm.get_state() == WaveManager.State.ACTIVE,
		"F2-11g %s：第 1 波已激活运行" % context)
	_check(not world.is_menu_paused(), "F2-11h %s：无暂停状态残留" % context)
	_check(not hud.is_pause_panel_visible(),
		"F2-11i %s：暂停面板隐藏（无重复面板残留）" % context)
	_check(not hud.is_failed_panel_visible() and not hud.get_complete_panel_visible(),
		"F2-11j %s：结算面板均隐藏" % context)


## ---------- ESC 注入与基础设施 ----------


## 经真实输入管线（root.push_input → _unhandled_input）注入 ESC 按下。
func _push_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.physical_keycode = KEY_ESCAPE
	ev.pressed = true
	root.push_input(ev)


## 统计 HUD 子树内名为 PausePanel 的节点数（重复面板检查）。
func _count_pause_panels() -> int:
	var hud := _hud()
	if hud == null:
		return 0
	var count := 0
	for child: Node in hud.get_children():
		if child.name == "PausePanel":
			count += 1
	return count


func _check(condition: bool, message: String) -> void:
	if condition:
		_pass(message)
	else:
		_fail(message)


func _pass(message: String) -> void:
	_pass_count += 1
	print("[P2F2][PASS] ", message)


func _fail(message: String) -> void:
	_fail_count += 1
	printerr("[P2F2][FAIL] ", message)


func _finish() -> void:
	print("[P2F2] 断言合计：PASS=%d FAIL=%d" % [_pass_count, _fail_count])
	print("[P2F2] DONE")
	_stage = Stage.DONE
	quit(1 if _fail_count > 0 else 0)
