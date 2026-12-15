extends SceneTree
## P2-C2 升级界面渲染探针（GUI 诊断工具，非冒烟测试）。
##
## 运行方式（需真实渲染器，不可 headless）：
##   Godot --path <项目根> --resolution 800x600 -s res://tests/diag_upgrade_ui.gd
##   Godot --path <项目根> --resolution 640x360 -s res://tests/diag_upgrade_ui.gd
##
## 作用：加载主场景 → 注入一次升级经验（三选一面板打开 + 战斗暂停）→
## 截取视口纹理存 PNG，供人工核验升级界面在 640x360 / 800x600
## （keep+integer 黑边模式）下渲染正常。输出 probe_upgrade_ui.png。

var _frame: int = 0


func _initialize() -> void:
	print("[PROBE] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		printerr("[PROBE] 主场景加载失败，错误码 %d" % err)
		quit(1)
		return
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	if _frame == 8:
		var main := current_scene
		var player := main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
		var hud := main.get_node("HUDLayer/HUD") as GameHUD
		var panel := hud.get_upgrade_panel()
		player.get_experience_manager().add_experience(10)
		print("[PROBE] 面板可见=%s 候选数=%d 行动暂停=%s" % [
			str(panel.visible), panel.get_candidate_count(),
			str((main.get_node("WorldRoot/GameWorld") as GameWorld).is_action_active()),
		])
	elif _frame == 20:
		var window_size := DisplayServer.window_get_size()
		print("[PROBE] 窗口客户区尺寸：", window_size)
		var img := root.get_texture().get_image()
		var out_path := ProjectSettings.globalize_path("res://probe_upgrade_ui.png")
		img.save_png(out_path)
		print("[PROBE] 视口纹理截图完成：", img.get_size(), " → ", out_path)
		quit(0)
