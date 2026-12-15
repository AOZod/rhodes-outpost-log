extends SceneTree
## P2-D1 补充验证：main.tscn 完整死亡链（main.gd 胶水行）。
## 玩家死亡 → main._on_player_died → set_action_active(false) + stop_run
## → WaveManager STOPPED + 失败面板；随后恢复行动不得复活已失败行动。

var _frame: int = 0
var _main: Node
var _player: OperatorPlayer


func _initialize() -> void:
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_main = (load("res://scenes/main/main.tscn") as PackedScene).instantiate()
			root.add_child(_main)
			_player = _main.get_node("WorldRoot/GameWorld/Operators/OperatorPlayer") as OperatorPlayer
		20:
			_player.die()
		30:
			var wm := _main.get_node("WorldRoot/GameWorld/WaveManager") as WaveManager
			var world := _main.get_node("WorldRoot/GameWorld") as GameWorld
			var hud := _main.get_node("HUDLayer/HUD") as GameHUD
			var spawner := _main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
			print("[WAVEFAIL] death_chain: state_stopped=%s action_off=%s spawner_off=%s failed_panel=%s" % [
				str(wm.get_state() == WaveManager.State.STOPPED),
				str(not world.is_action_active()),
				str(not spawner.is_spawning()),
				str(hud.is_failed_panel_visible()),
			])
			world.set_action_active(true)
		40:
			var wm := _main.get_node("WorldRoot/GameWorld/WaveManager") as WaveManager
			var spawner := _main.get_node("WorldRoot/GameWorld/EnemySpawner") as EnemySpawner
			print("[WAVEFAIL] resume_guard: state=%d(4=STOPPED) spawning=%s（应保持终止）" % [
				wm.get_state(), str(spawner.is_spawning()),
			])
			quit(0)
