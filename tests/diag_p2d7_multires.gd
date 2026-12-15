extends SceneTree
## P2-D7 任务 F —— 四分辨率实机 HUD 探针（640x360 / 800x600 /
## 1024x768 / 1366x768）。
##
## 运行方式（真实窗口，每分辨率一次）：
##   Godot --path <根> --resolution 640x360 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=640
##   Godot --path <根> --resolution 800x600  --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=800
##   Godot --path <根> --resolution 1024x768 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=1024
##   Godot --path <根> --resolution 1366x768 --fixed-fps 60 -s res://tests/diag_p2d7_multires.gd -- --tag=1366
##
## 每分辨率产出 3 张截图（probe_p7mr_*_<tag>.png）：
## - both_deployed：双单位同场（双按钮撤回文案 + 双 HP 行 120/55）
## - upgrade_pause：升级三选一面板（优先级高于普通 HUD）
## - failed：行动失败界面（f240 晚帧——渲染管线滞后教训）
## 另存 *_window 合成图：视口纹理按 final transform 整数缩放+黑边
## 居中合成到窗口客户区尺寸 = 实际窗口最终画面（可复现合成）。
## 并打印窗口尺寸 / final transform / 逻辑可见区（keep+integer 校准）。

var _frame: int = 0
var _stage: int = 0
var _tag: String = "640"
var _main: Node
var _world: GameWorld
var _player: OperatorPlayer
var _hud: GameHUD
var _controller: DeploymentController
var _dp: DPManager


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--tag="):
			_tag = arg.trim_prefix("--tag=")
	print("[P7MR] tag=%s window=%s viewport=%s" % [
		_tag, str(DisplayServer.window_get_size()),
		str(root.get_visible_rect().size)])
	physics_frame.connect(_tick)


## 视口纹理 → 窗口最终画面合成（整数缩放 + 黑边居中，keep+integer）。
func _shot_window(base_name: String) -> void:
	var vp_img := root.get_texture().get_image()
	var vis := root.get_visible_rect().size
	var win := Vector2(DisplayServer.window_get_size())
	var scale_f := maxf(1.0, floorf(minf(win.x / vis.x, win.y / vis.y)))
	var offset := ((win - vis * scale_f) * 0.5).floor()
	var out := Image.create(int(win.x), int(win.y), false, Image.FORMAT_RGBA8)
	out.fill(Color.BLACK)
	vp_img.convert(Image.FORMAT_RGBA8)
	vp_img.resize(int(vis.x * scale_f), int(vis.y * scale_f),
		Image.INTERPOLATE_NEAREST)
	var src_x := int(offset.x)
	var src_y := int(offset.y)
	out.blend_rect(vp_img, Rect2i(0, 0, vp_img.get_width(), vp_img.get_height()),
		Vector2i(src_x, src_y))
	out.save_png("res://probe_p7mr_%s_%s_window.png" % [base_name, _tag])
	print("[P7MR] 窗口合成 probe_p7mr_%s_%s_window.png（scale=%d offset=%s）" % [
		base_name, _tag, int(scale_f), str(offset)])


func _shot(base_name: String) -> void:
	var img := root.get_texture().get_image()
	img.save_png("res://probe_p7mr_%s_%s.png" % [base_name, _tag])
	print("[P7MR] 视口截图 probe_p7mr_%s_%s.png f=%d" % [base_name, _tag, _frame])


func _tick() -> void:
	_frame += 1
	match _stage:
		0:
			if _frame == 10:
				_main = (load("res://scenes/main/main.tscn") as PackedScene) \
					.instantiate()
				root.add_child(_main)
				_world = _main.get_node("WorldRoot/GameWorld") as GameWorld
				_player = _world.get_node("Operators/OperatorPlayer") \
					as OperatorPlayer
				_hud = _main.get_node("HUDLayer/HUD") as GameHUD
				_controller = _world.get_deployment_controller()
				_dp = _world.get_dp_manager()
				_dp.add_dp(40)
			elif _frame == 40:
				# 双部署（真实扣费链：前线 6 + 远程 8）。
				var front_spot: Vector2 = _player.global_position + Vector2(40, 0)
				if _controller.enter_placement_mode(&"support_operator_prototype"):
					_controller.request_place_at(front_spot)
			elif _frame == 80:
				var ranged_spot: Vector2 = _player.global_position + Vector2(-40, 0)
				if _controller.enter_placement_mode(&"support_operator_ranged"):
					_controller.request_place_at(ranged_spot)
			elif _frame >= 140:
				var front := _controller.get_deployed_unit_by_id(
					&"support_operator_prototype")
				var ranged := _controller.get_deployed_unit_by_id(
					&"support_operator_ranged")
				if front != null and ranged != null:
					print("[P7MR] 双部署达成（front=%s ranged=%s）按钮=[%s][%s]" % [
						str(front.get_current_hp()), str(ranged.get_current_hp()),
						_hud.get_deploy_button_text(), _hud.get_ranged_button_text()])
					_shot("both_deployed")
					_shot_window("both_deployed")
					# 注入经验 → 升级面板。
					_player.get_experience_manager().add_experience(999)
					_stage = 1
					_frame = 0
				elif _frame > 300:
					printerr("[P7MR][NG] 双部署未达成")
					_stage = 3
					_frame = 0
		1:
			# 升级面板弹出 → 截图 → 选掉。
			var panel := _hud.get_upgrade_panel()
			if panel != null and panel.visible and _frame >= 30:
				_shot("upgrade_pause")
				_shot_window("upgrade_pause")
				print("[P7MR] 升级面板可见（暂停=%s）" % str(
					not _world.is_action_active()))
				panel.press_candidate(0)
				_stage = 2
				_frame = 0
			elif _frame > 300:
				printerr("[P7MR][NG] 升级面板未弹出")
				_stage = 2
				_frame = 0
		2:
			# 玩家死亡 → f240 晚帧截图失败界面（渲染滞后教训）。
			if _frame == 20:
				_player.set("_invincible_time_left", 0.0)
				_player.take_damage(9999.0)
			elif _frame == 240:
				_shot("failed")
				_shot_window("failed")
				print("[P7MR] 失败面板可见=%s 部署态=%d 窗口=%s xf=%s" % [
					str(_hud.is_failed_panel_visible()),
					_controller.get_state(),
					str(DisplayServer.window_get_size()),
					str(root.get_final_transform())])
				_stage = 3
				_frame = 0
		3:
			if _frame == 10:
				print("[P7MR] tag=%s 完成" % _tag)
				quit(0)
