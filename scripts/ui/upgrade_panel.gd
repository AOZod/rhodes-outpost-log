class_name UpgradePanel
extends Control
## 三选一升级界面（P2-C2）。
##
## 全屏覆盖层（与行动失败面板同范式）：Dim 遮罩 + 居中面板 +
## 动态生成的候选按钮（每项含名称/分类/稀有度/描述/等级进度）。
## 战斗"暂停"通过 set_action_active(false) 实现（不暂停 SceneTree），
## 因此本界面在暂停期间保持可操作。
## 候选数量可少于 3（候选池不足时的降级策略），但不会出现空白按钮。

## 玩家点选一个候选时发出（控制器负责应用与关闭）。
signal upgrade_selected(upgrade: UpgradeData)

const _CATEGORY_NAMES: Dictionary = {
	UpgradeData.Category.GENERAL: "通用强化",
	UpgradeData.Category.TACTIC: "先锋战术",
	UpgradeData.Category.EXCLUSIVE: "芬专属强化",
	UpgradeData.Category.SUPPORT: "战术支援",
}

const _RARITY_NAMES: Dictionary = {
	UpgradeData.Rarity.COMMON: "普通",
	UpgradeData.Rarity.ADVANCED: "高级",
	UpgradeData.Rarity.RARE: "稀有",
}

## 当前展示的候选（与按钮索引一一对应）。
var _candidates: Array = []

## 卡片尺寸（P2-F4-B）：宽 340 与 PanelBox 内宽匹配；高 80 容纳四行
## 信息（分类 9px / 名称 12px / 描述 11px / 等级 9px）+ 上下边距。
const _CARD_SIZE := Vector2(340, 80)

@onready var _choices_box: VBoxContainer = %ChoicesBox


## 打开界面并重建候选按钮。current_levels 为 upgrade_id → 已选等级。
func open(candidates: Array, current_levels: Dictionary) -> void:
	_candidates = candidates.duplicate()
	_rebuild_choices(current_levels)
	visible = true


## 关闭界面并清空候选（后续重复的选择信号自然失效）。
func close() -> void:
	visible = false
	_candidates = []
	_clear_choices()


## 当前候选数量（测试与调试用）。
func get_candidate_count() -> int:
	return _candidates.size()


## 按索引取候选（越界返回 null）。
func get_candidate(index: int) -> UpgradeData:
	if index < 0 or index >= _candidates.size():
		return null
	return _candidates[index] as UpgradeData


## 测试辅助：模拟按下第 index 个候选按钮（等价真实点击）。
func press_candidate(index: int) -> void:
	var buttons := _choices_box.get_children()
	if index >= 0 and index < buttons.size():
		(buttons[index] as Button).pressed.emit()


## 重建候选卡片（P2-F4-B）：每张卡片 = 一个 Button 容器（方案 A 改良版），
## text 保留强化名称（语义数据 + 测试断言依赖非空），可见内容由内部
## 子 Label 分层：分类·稀有度（9px 灰蓝）/ 名称（12px 白）/ 描述
## （11px 浅灰白）/ 等级进度（9px 琥珀）。
##
## 关于原生文字透明的说明（任务书三豁免路径）：Godot Button 的原生 text
## 固定绘制于按钮垂直中心，无法参与四行流式布局，与内部 Label 必然重叠。
## 因此经 upgrade_card_theme.tres 将 Button 原生文字全部状态设为透明
## （font_color alpha=0），Button.text 数据保留（供测试断言与语义使用），
## 可见标题由内部 NameLabel 唯一承担，避免文字重复显示。
func _rebuild_choices(current_levels: Dictionary) -> void:
	_clear_choices()
	for index: int in _candidates.size():
		var upgrade := _candidates[index] as UpgradeData
		if upgrade == null:
			continue
		var button := Button.new()
		var current_level: int = current_levels.get(upgrade.upgrade_id, 0)
		var level_text := "新强化" if current_level == 0 \
				else "Lv %d → %d" % [current_level, current_level + 1]
		button.text = upgrade.display_name
		button.custom_minimum_size = _CARD_SIZE
		button.pressed.connect(_on_choice_pressed.bind(index))
		_choices_box.add_child(button)
		_build_card_content(button, upgrade, level_text)
	_focus_first_card()


## 构建卡片内部四行信息。全部 Label mouse_filter=IGNORE：
## 不拦截 Button 点击、不抢键盘焦点、不影响 pressed 信号。
func _build_card_content(button: Button, upgrade: UpgradeData, level_text: String) -> void:
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	box.offset_left = 12.0
	box.offset_top = 6.0
	box.offset_right = -12.0
	box.offset_bottom = -6.0
	box.add_theme_constant_override("separation", 2)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	button.add_child(box)

	var meta := Label.new()
	meta.text = "%s · %s" % [
		_CATEGORY_NAMES.get(upgrade.category, "?"),
		_RARITY_NAMES.get(upgrade.rarity, "?"),
	]
	_style_card_label(meta, 9, Color(0.62, 0.72, 0.82))

	var name_label := Label.new()
	name_label.text = upgrade.display_name
	_style_card_label(name_label, 12, Color(0.94, 0.95, 0.92))

	var desc := Label.new()
	desc.text = upgrade.description
	_style_card_label(desc, 11, Color(0.78, 0.8, 0.85))

	var level := Label.new()
	level.text = level_text
	_style_card_label(level, 9, Color(0.92, 0.78, 0.45))

	box.add_child(meta)
	box.add_child(name_label)
	box.add_child(desc)
	box.add_child(level)


## 卡片内 Label 统一样式：字号/颜色 + 项目惯用黑描边（与全局像素风一致），
## 水平居中（参考战术终端布局），鼠标过滤 IGNORE。
func _style_card_label(label: Label, font_size: int, color: Color) -> void:
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_constant_override("outline_size", 2)
	label.add_theme_color_override("font_outline_color", Color(0.08, 0.09, 0.11))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE


## 首张卡片自动获得焦点（键盘导航入口）。deferred 等待进入场景树完成
## 布局后再抢焦点；多级升级连续 open 时每次重建后都会重新聚焦第一张，
## 旧焦点目标随旧卡片 queue_free 释放，无残留。
func _focus_first_card() -> void:
	var first := _choices_box.get_child(0) as Button if _choices_box.get_child_count() > 0 else null
	if first == null:
		return
	first.call_deferred("grab_focus")


## 清空候选卡片。先同步 remove_child 再 queue_free：queue_free 帧末才
## 真正释放，若仅 queue_free，重开时旧卡片仍占据 ChoicesBox 首位——
## _focus_first_card 的 deferred grab_focus 会聚焦到即将释放的旧卡，
## 导致焦点残留丢失（P2-F4-B 实测修复）。
func _clear_choices() -> void:
	for child: Node in _choices_box.get_children():
		_choices_box.remove_child(child)
		child.queue_free()


func _on_choice_pressed(index: int) -> void:
	# 界面已关闭时忽略残留点击；候选缺失时忽略无效索引。
	if not visible:
		return
	var upgrade := get_candidate(index)
	if upgrade == null:
		return
	upgrade_selected.emit(upgrade)
