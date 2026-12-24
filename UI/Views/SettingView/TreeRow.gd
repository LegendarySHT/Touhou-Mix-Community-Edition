## DelView 统一列表行（组行 / 子行 / 扁平行共用同一场景）
##
## 统一行高 52px，层级靠**缩进 + 字号**区分：
##   - 组行 / 扁平行：无缩进，字号 24 / 20
##   - 子行：缩进 56px，字号 20 / 18
##
## 本脚本只管"长什么样"，数据填充由 DelView 在换绑时通过 set_content() 完成。
## 行是池化复用的，任何"属于某条数据"的状态都不能存在节点里 —— 一律走
## node.get_meta(&"row_index") 反查（见 VirtualList 的说明）。
extends HBoxContainer
class_name TreeRow

const CHILD_INDENT := 56.0
const GROUP_FONT_SIZE := 24
const CHILD_FONT_SIZE := 20
const GROUP_SUB_SIZE := 20
const CHILD_SUB_SIZE := 18

## 当前是否为子行样式（影响缩进与字号）
var is_child_row: bool = false


func _ready() -> void:
	apply_style(false)


## 切换组行 / 子行样式。样式相同的重绑不重复改字号（换字号会触发字形重排）
func apply_style(child: bool) -> void:
	if is_child_row == child and %Indent.visible == child:
		return
	is_child_row = child
	%Indent.visible = child
	%Indent.custom_minimum_size.x = CHILD_INDENT if child else 0.0
	%LeftLabel.add_theme_font_size_override("font_size",
		CHILD_FONT_SIZE if child else GROUP_FONT_SIZE)
	%RightLabel.add_theme_font_size_override("font_size",
		CHILD_SUB_SIZE if child else GROUP_SUB_SIZE)


## 填文本（走 TextScrollHelper 的滚动文本，超长自动滚）
func set_content(left_text: String, right_text: String) -> void:
	%LeftLabel.set_scroll_text(left_text)
	%RightLabel.set_scroll_text(right_text)


## 设置勾选态（不触发 toggled 信号）
func set_checked(on: bool) -> void:
	%CheckBox.set_pressed_no_signal(on)


## 设置半选态（组内部分选中）
func set_indeterminate(on: bool) -> void:
	if on:
		%CheckBox.self_modulate = Color(0.5, 0.5, 0.5, 1.0)
		%CheckBox.tooltip_text = "部分选中"
	else:
		%CheckBox.self_modulate = Color.WHITE
		%CheckBox.tooltip_text = ""


## 复选框是否禁用（内置资源不可删）
func set_check_disabled(on: bool) -> void:
	%CheckBox.disabled = on


var checkbox: CheckBox:
	get:
		return %CheckBox
