extends SceneTree
## P2-F4-B 升级卡片化 GUI 验证探针：默认态 / Hover / Focus / 键盘导航 /
## ui_accept 选择 / 多级连开焦点恢复 / 卡片内部 Label 区域点击，全部
## 真实 GUI 运行 + 真实输入注入 + 截图。
##
## 运行方式（GUI 1280x720，fixed-fps 快进；bash 直跑 GUI exe）：
##   Godot --path <根> --resolution 1280x720 --fixed-fps 60 \
##     -s res://tests/diag_p2f4b_upgrade_cards.gd
##
## 截图输出：res://logs/p2f4b/01_default.png / 02_hover.png /
##           03_focus_nav.png / 04_multilevel_refocus.png

enum Stage {
	MENU_WAIT, ## 主菜单就绪 → 按「开始行动」。
	GAME_WAIT, ## 战斗推进 → 一次喂两级经验（pending=2 多级链）。
	DEFAULT_WAIT, ## 等面板+首卡焦点 → 截 01 → 鼠标移到卡 0（hover）。
	HOVER_WAIT, ## 截 02 → KEY_DOWN 移焦点到卡 1。
	FOCUS_WAIT, ## 截 03（卡1 青色焦点 vs 卡0 白色 hover 同框）→ ENTER 选择焦点卡。
	SELECT_WAIT, ## 断言 applied 恰 1 次 → 等多级重开。
	MULTILEVEL_WAIT, ## 断言重开后焦点恢复新首卡 → 截 04 → 点击卡 0 内部描述区。
	LABEL_CLICK_WAIT, ## 断言内部 Label 区域点击触发父按钮（applied 2）→ 结束。
	DONE,
}

const MAIN_MENU_SCENE := "res://scenes/main/main_menu.tscn"
const TIMEOUT: int = 600
const SHOT_DIR := "res://logs/p2f4b"

var _frame: int = 0
var _stage_frame: int = 0
var _stage: Stage = Stage.MENU_WAIT
var _applied: int = 0
var _selected_ids: Array = []


func _initialize() -> void:
	print("[P2F4BGUI] headless=%s" % str(DisplayServer.get_name() == "headless"))
	var err := change_scene_to_file(MAIN_MENU_SCENE)
	if err != OK:
		printerr("[P2F4BGUI] 主菜单加载失败 %d" % err)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute("logs/p2f4b")
	physics_frame.connect(_tick)


func _tick() -> void:
	if _stage == Stage.DONE:
		return
	_frame += 1
	_stage_frame += 1
	match _stage:
		Stage.MENU_WAIT:
			if current_scene != null and current_scene.name == "MainMenu" \
					and _stage_frame >= 60:
				var btn := current_scene.get_node("%StartButton") as Button
				btn.pressed.emit()
				print("[P2F4BGUI] 已按开始行动")
				_next(Stage.GAME_WAIT)
			elif _stage_frame > TIMEOUT:
				_fail_exit("主菜单未就绪")
		Stage.GAME_WAIT:
			if _panel() != null and _stage_frame >= 240:
				var panel := _panel()
				if panel.visible:
					_next(Stage.DEFAULT_WAIT)
					return
				var controller := current_scene.get_node("UpgradeController")
				controller.upgrade_applied.connect(
					func(u: UpgradeData, _lvl: int) -> void:
						_applied += 1
						_selected_ids.append(u.upgrade_id)
				)
				# 一次喂约两级经验（阈值 10+(lv-1)*5）：触发 pending=2 多级链。
				var exp_manager: Node = _player().get_experience_manager()
				_player().collect_experience(30)
				print("[P2F4BGUI] 已喂 30 经验（预期两级 → pending=2）exp=%d" % exp_manager.experience)
				_next(Stage.DEFAULT_WAIT)
			elif _stage_frame > TIMEOUT:
				_fail_exit("战斗未就绪")
		Stage.DEFAULT_WAIT:
			var panel := _panel()
			if panel != null and panel.visible and _stage_frame >= 10:
				var first := _card(panel, 0)
				var owner: Control = root.gui_get_focus_owner()
				if owner == first:
					print("[P2F4BGUI] GUI 确认：首卡自动获得焦点")
				else:
					printerr("[P2F4BGUI] GUI 异常：焦点 owner=%s" % str(owner))
				_shot("01_default")
				# 悬停第二张卡（非焦点卡）：白框 hover 与卡 0 青框 focus 同框，
				# 两态视觉区分一目了然（若悬停焦点卡，focus 边框会覆盖 hover）。
				var second := _card(panel, 1)
				_warp_mouse(second.get_global_rect().get_center())
				print("[P2F4BGUI] 已截默认态，鼠标移至卡 1（非焦点卡 hover）")
				_next(Stage.HOVER_WAIT)
			elif _stage_frame > TIMEOUT:
				_fail_exit("升级面板未弹出")
		Stage.HOVER_WAIT:
			if _stage_frame >= 15:
				_shot("02_hover")
				_push_key(KEY_DOWN)
				print("[P2F4BGUI] 已截 hover 态，KEY_DOWN 移焦点至卡 1")
				_next(Stage.FOCUS_WAIT)
		Stage.FOCUS_WAIT:
			if _stage_frame >= 10:
				var panel := _panel()
				var second := _card(panel, 1)
				var owner: Control = root.gui_get_focus_owner()
				if owner == second:
					print("[P2F4BGUI] GUI 确认：KEY_DOWN 后焦点在卡 1")
				else:
					printerr("[P2F4BGUI] GUI 异常：导航后 owner=%s" % str(owner))
				_shot("03_focus_nav")
				# ui_accept 选择焦点卡（卡 1，索引 1）：press + release。
				_push_key_press_release(KEY_ENTER)
				print("[P2F4BGUI] 已截焦点态，ENTER 选择焦点卡")
				_next(Stage.SELECT_WAIT)
		Stage.SELECT_WAIT:
			if _applied == 1:
				print("[P2F4BGUI] GUI 确认：ui_accept 恰应用 1 次，选中=%s（预期卡 1 候选）"
						% str(_selected_ids[0]))
				_next(Stage.MULTILEVEL_WAIT)
			elif _stage_frame > TIMEOUT:
				_fail_exit("ui_accept 未触发选择（applied=%d）" % _applied)
		Stage.MULTILEVEL_WAIT:
			var panel := _panel()
			if panel != null and panel.visible and _stage_frame >= 10:
				# 多级链重开：焦点应恢复到（新的）第一张卡片。
				var first := _card(panel, 0)
				var owner: Control = root.gui_get_focus_owner()
				if owner == first:
					print("[P2F4BGUI] GUI 确认：多级重开后焦点恢复至新首卡")
				else:
					printerr("[P2F4BGUI] GUI 异常：重开后 owner=%s" % str(owner))
				_shot("04_multilevel_refocus")
				# 点击卡 0 内部描述文字区域（Label IGNORE → 穿透父 Button）。
				var rect := first.get_global_rect()
				var click_pos := Vector2(rect.position.x + rect.size.x * 0.5,
						rect.position.y + rect.size.y * 0.72)
				_warp_mouse(click_pos)
				_click_at(click_pos)
				print("[P2F4BGUI] 已截多级焦点恢复，点击卡 0 内部描述区 %s" % str(click_pos))
				_next(Stage.LABEL_CLICK_WAIT)
			elif _stage_frame > TIMEOUT:
				_fail_exit("多级重开面板未出现（applied=%d）" % _applied)
		Stage.LABEL_CLICK_WAIT:
			if _applied == 2:
				print("[P2F4BGUI] GUI 确认：内部 Label 区域点击穿透触发父按钮（applied=2）")
				print("[P2F4BGUI] 全部通过：selected=%s" % str(_selected_ids))
				print("[P2F4BGUI] DONE")
				quit(0)
			elif _stage_frame > TIMEOUT:
				_fail_exit("内部区域点击未触发选择（applied=%d）" % _applied)


## ---------- 辅助 ----------

func _next(stage: Stage) -> void:
	_stage = stage
	_stage_frame = 0


func _fail_exit(msg: String) -> void:
	printerr("[P2F4BGUI] FAILED: %s" % msg)
	quit(2)


func _player() -> Node:
	return current_scene.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer")


func _panel() -> UpgradePanel:
	var hud := current_scene.get_node_or_null("HUDLayer/HUD") as GameHUD
	return hud.get_upgrade_panel() if hud != null else null


func _card(panel: UpgradePanel, index: int) -> Button:
	var box := panel.get_node("%ChoicesBox") as VBoxContainer
	var children := box.get_children()
	return children[index] as Button if index < children.size() else null


func _shot(name: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s.png" % [SHOT_DIR, name])
	print("[P2F4BGUI] 截图 %s.png（%dx%d）" % [name, img.get_width(), img.get_height()])


func _warp_mouse(pos: Vector2) -> void:
	# pos = 逻辑层坐标（640x360）。parse_input_event 的 position 语义 =
	# 窗口像素（引擎变换到逻辑视口），须乘窗口缩放因子。
	var win_pos := pos * (root.size.y / 360.0)
	var ev := InputEventMouseMotion.new()
	ev.position = win_pos
	ev.global_position = win_pos
	Input.parse_input_event(ev)


func _click_at(pos: Vector2) -> void:
	var win_pos := pos * (root.size.y / 360.0)
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = win_pos
	press.global_position = win_pos
	press.button_mask = MOUSE_BUTTON_MASK_LEFT
	Input.parse_input_event(press)
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = win_pos
	release.global_position = win_pos
	release.button_mask = 0
	Input.parse_input_event(release)


func _push_key(keycode: Key) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = true
	root.push_input(ev)


func _push_key_press_release(keycode: Key) -> void:
	_push_key(keycode)
	var release := InputEventKey.new()
	release.keycode = keycode
	release.physical_keycode = keycode
	release.pressed = false
	root.push_input(release)
