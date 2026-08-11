class_name IngameUI
extends CanvasLayer

## 游戏内 2D UI：
## - 准星中心点
## - 准星下方的交互提示 Label（无目标时隐藏）
## - 左下角圆形“按R回溯”图标

@onready var _interaction_label: Label = $InteractionRoot/InteractionLabel
@onready var _restore_panel: Control = $RestorePanel

## 显示交互文本（准星下方）
func show_interaction(text: String) -> void:
	_interaction_label.text = text
	_interaction_label.visible = true

## 隐藏交互文本（准星没有检测到可交互/可拾取物体时调用）
func hide_interaction() -> void:
	_interaction_label.visible = false