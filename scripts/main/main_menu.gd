extends Control
## 主菜单（P2-F1）：游戏启动入口。
##
## 职责：展示游戏标题与「开始行动」入口，切换到游戏主场景 main.tscn。
## 不承载任何对局状态——对局状态由 main.tscn 全新装配（GameWorld /
## WaveManager / Spawner / DPManager / 玩家全部新建），从主菜单进入的
## 一局总是从第 1 波开始，不继承上一局任何数据。
##
## 场景切换纪律：使用 Godot 原生 change_scene_to_file（引擎在帧末
## 延迟执行切换，不在信号回调中途释放节点）；_starting 标志防止
## 按钮重复点击导致同帧多次切换。

const GAME_SCENE_PATH := "res://scenes/main/main.tscn"

@onready var _start_button: Button = %StartButton

## 防重复切换标志（点击后置位；场景切换完成时本节点随之释放）。
var _starting: bool = false


func _ready() -> void:
	_start_button.pressed.connect(_on_start_pressed)
	# 键盘焦点：进入菜单即可用 Enter/Space 开始行动。
	_start_button.grab_focus()


func _on_start_pressed() -> void:
	if _starting:
		return
	_starting = true
	get_tree().change_scene_to_file(GAME_SCENE_PATH)
