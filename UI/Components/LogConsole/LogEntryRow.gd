## 单条日志行。
##
## 界面结构在 LogEntryRow.tscn 里（可直接在编辑器里改布局、字号、列宽），
## 本脚本只做三件事：绑定一条日志数据 → 应用主题色 → 维护展开态。
##
## 【列宽改动约定】列宽现在是场景里各 Cell 的 custom_minimum_size。
## 表头与行必须逐列对齐，所以改完这里的宽度要同步改 LogConsole.tscn 的 HeaderCells，
## 或者两边都引用 LogConsoleColumns 的常量（见该文件顶部说明）。
extends PanelContainer

const Icons := preload("res://UI/Components/LogConsole/LogConsoleIcons.gd")

## 展开态变化（供面板记住哪些行是展开的）
signal expansion_changed
## 请求复制这一条日志
signal copy_requested(entry: Dictionary)

@onready var _expand_btn: Button = %ExpandBtn
@onready var _chevron: Control = %Chevron
@onready var _badge: PanelContainer = %Badge
@onready var _level_label: Label = %LevelLabel
@onready var _time_cell: Control = %TimeCell
@onready var _time_label: Label = %TimeLabel
@onready var _source_cell: Control = %SourceCell
@onready var _source_label: Label = %SourceLabel
@onready var _message_label: Label = %MessageLabel
@onready var _count_cell: Control = %CountCell
@onready var _count_label: Label = %CountLabel
@onready var _detail: VBoxContainer = %Detail
@onready var _location_label: Label = %LocationLabel
@onready var _detail_label: Label = %DetailLabel
@onready var _stack_panel: PanelContainer = %StackPanel
@onready var _stack_label: Label = %StackLabel
@onready var _copy_btn: Button = %CopyBtn

## 一条日志（字段见 GLogger 的环形缓冲条目）
var entry: Dictionary = {}
## 等级：0 DEBUG / 1 INFO / 2 WARNING / 3 ERROR
var level: int = 0
var expanded: bool = false:
	set(value):
		expanded = value
		if is_node_ready():
			_apply_expanded()

## 等级色（由面板按主题注入）
var accent_color := Color.WHITE:
	set(value):
		accent_color = value
		if is_node_ready():
			_apply_accent()

const LEVEL_TEXTS := ["DEBUG", "INFO", "WARN", "ERROR"]

func _ready() -> void:
	# 与面板保持同步的整行最小高度由场景决定，这里只保证横向撑满
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_copy_btn.icon = Icons.get_icon("copy")
	_expand_btn.pressed.connect(toggle_expanded)
	_copy_btn.pressed.connect(func() -> void: copy_requested.emit(entry))
	_bind_entry()
	_apply_accent()
	_apply_expanded()
	# 警告与错误整行可点展开：只认小箭头命中率太低，尤其触摸端
	if level >= 2:
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		gui_input.connect(_on_row_input)
	else:
		mouse_default_cursor_shape = Control.CURSOR_ARROW

## 绑定数据到各控件（不改任何布局属性）
func _bind_entry() -> void:
	_level_label.text = LEVEL_TEXTS[clampi(level, 0, 3)]
	_time_label.text = str(entry.get("time_text", entry.get("time", "")))
	_source_label.text = str(entry.get("source", ""))
	_message_label.text = str(entry.get("message", ""))
	_message_label.tooltip_text = _message_label.text
	_expand_btn.tooltip_text = _message_label.text

	var repeats := int(entry.get("count", 1))
	_count_cell.visible = repeats > 1
	_count_label.text = "×%d" % repeats

	# 详情区：位置 / 说明 / 调用栈，缺哪块就藏哪块，不留空面板
	var file := str(entry.get("file", ""))
	if file.is_empty():
		_location_label.text = "来源：%s" % str(entry.get("source", "未知"))
	else:
		_location_label.text = "%s:%d" % [file, int(entry.get("line", 0))]
	var detail_text := str(entry.get("detail", ""))
	# detail 与 message 同源时不重复一遍正文
	var show_detail := not detail_text.is_empty() and detail_text != str(entry.get("message", ""))
	_detail_label.text = detail_text if show_detail else ""
	_detail_label.visible = show_detail
	var stack_text := str(entry.get("stack", ""))
	_stack_label.text = stack_text
	_stack_panel.visible = not stack_text.is_empty()

## 展开/收起：只切显隐与箭头朝向
func _apply_expanded() -> void:
	_detail.visible = expanded
	_chevron.kind = "chevron_up" if expanded else "chevron_down"

func _on_row_input(event: InputEvent) -> void:
	var clicked := false
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		clicked = mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT
	elif event is InputEventScreenTouch:
		clicked = (event as InputEventScreenTouch).pressed
	if clicked:
		toggle_expanded()
		accept_event()

## 切换展开态（点箭头与点整行走同一入口，保证状态一致）
func toggle_expanded() -> void:
	expanded = not expanded
	expansion_changed.emit()

## 应用等级色：徽章、正文（警告/错误着色）、左侧色条
func _apply_accent() -> void:
	_level_label.add_theme_color_override("font_color", accent_color)
	var box := _badge.get_theme_stylebox("panel") as StyleBoxFlat
	if box != null:
		box.bg_color = Color(accent_color, 0.10)
		box.border_color = Color(accent_color, 0.38)
	_chevron.glyph_color = accent_color
	if level >= 2:
		_message_label.add_theme_color_override("font_color", accent_color)
	# 左侧色条只给警告/错误，扫读时不必逐行读徽章
	var row_box := get_theme_stylebox("panel") as StyleBoxFlat
	if row_box != null:
		row_box.border_width_left = 3 if level >= 2 else 0
		row_box.border_color = accent_color

## 面板在尺寸变化/主题切换时调用：按当前宽度决定隐藏哪几列
## （列宽由场景固定，这里只切显隐，避免运行时改宽度导致表头错位）
func set_column_visibility(show_time: bool, show_source: bool) -> void:
	_time_cell.visible = show_time
	_source_cell.visible = show_source

## 主题色刷新：只改颜色，不动尺寸
func apply_theme_colors(text_color: Color, muted_color: Color, row_bg: Color, stack_bg: Color) -> void:
	if not is_node_ready():
		return
	_message_label.add_theme_color_override("font_color", accent_color if level >= 2 else text_color)
	_time_label.add_theme_color_override("font_color", muted_color)
	_source_label.add_theme_color_override("font_color", muted_color)
	var row_box := get_theme_stylebox("panel") as StyleBoxFlat
	if row_box != null:
		row_box.bg_color = row_bg
	var stack_box := _stack_panel.get_theme_stylebox("panel") as StyleBoxFlat
	if stack_box != null:
		stack_box.bg_color = stack_bg
