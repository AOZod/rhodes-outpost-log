extends SceneTree
## 多分辨率 HUD 渲染探针（GUI 模式诊断工具，非冒烟测试）。
##
## 运行方式（需真实渲染器，不可 headless）：
##   Godot --path <项目根> --resolution 800x600 -s res://tests/diag_multires_hud.gd
##
## 作用：加载主场景渲染约 20 帧后把视口纹理存为 PNG，
## 供人工核验新增的等级/经验行与进度条在非 16:9 窗口（keep+integer
## 黑边模式）下渲染正常。截图输出到项目根 probe_multires.png。

var _frame: int = 0


func _initialize() -> void:
	print("[PROBE] Godot version: ", Engine.get_version_info()["string"])
	var err := change_scene_to_file("res://scenes/main/main.tscn")
	if err != OK:
		printerr("[PROBE] 主场景加载失败，错误码 %d" % err)
		quit(1)
		return
	process_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	if _frame == 20:
		var window_size := DisplayServer.window_get_size()
		print("[PROBE] 窗口客户区尺寸：", window_size)
		var img := root.get_texture().get_image()
		var out_path := ProjectSettings.globalize_path("res://probe_multires.png")
		img.save_png(out_path)
		print("[PROBE] 视口纹理截图完成：", img.get_size(), " → ", out_path)
		quit(0)
