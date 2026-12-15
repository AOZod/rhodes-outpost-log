extends SceneTree
## P2-C2 突刺动作渲染探针（GUI 诊断工具，非冒烟测试）。
##
## 运行方式（需真实渲染器，不可 headless）：
##   Godot --path <项目根> -s res://tests/diag_melee_thrust.gd
##
## 作用：加载主场景 → 停刷怪 → 手动投放一只敌人于玩家东方 34px（攻击
## 范围 44 内）→ 在突刺伸出阶段中段截取视口 PNG，供人工核验长枪
## 突刺动作可见、方向正确。输出 probe_melee_thrust.png。

var _frame: int = 0
var _shot_frame: int = -1


## 突刺开始时记录截图帧位（伸出阶段中段 = 起始后 3 帧）。
func _on_attack_started(_target: Enemy) -> void:
	if _shot_frame < 0:
		_shot_frame = _frame + 3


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
		var spawner := main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
		var container := main.get_node("WorldRoot/GameWorld/EnemyContainer") as EnemyContainer
		spawner.stop_spawning()
		if not spawner.try_spawn_one():
			printerr("[PROBE] 敌人投放失败")
			quit(1)
			return
		for node: Node in container.get_children():
			var e := node as Enemy
			if e != null and not e.is_dead():
				e.global_position = player.global_position + Vector2(34, 0)
		var auto_attack := player.get_auto_attack()
		auto_attack.attack_started.connect(_on_attack_started)
	elif _shot_frame > 0 and _frame >= _shot_frame:
		var img := root.get_texture().get_image()
		var out_path := ProjectSettings.globalize_path("res://probe_melee_thrust.png")
		img.save_png(out_path)
		print("[PROBE] 突刺截图完成：frame=%d（突刺起始后 %d 帧）→ %s" % [
			_frame, _frame - (_shot_frame - 3), out_path,
		])
		quit(0)
