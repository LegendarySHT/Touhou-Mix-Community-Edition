## 单条日志的展示与展开状态。仅消费 Dictionary，不依赖日志后端。
##
## 列宽统一走 LogConsoleColumns：表头与行共用同一份常量，
## 文本再长也只会省略号截断，不会把后面的列推走（否则表头与内容必然错位）。
extends PanelContainer

const IconLib := preload("res://UI/Components/LogConsole/LogConsoleIcon.gd")
const Cols := preload("res://UI/Components/LogConsole/LogConsoleColumns.gd")

signal expansion_changed
signal copy_requested(entry: Dictionary)

var entry: Dictionary = {}
var level: int = 0
var expanded: bool = false
var compact: bool = false
var show_time: bool = true
var show_source: bool = true
var accent_color := Color.WHITE

var _expand_btn: Button = null
var _message: Label = null
var _count: Label = null
var _detail: VBoxContainer = null
var _chevron: Control = null
var _source_label: Label = null
var _time_label: Label = null
var _time_cell: Control = null
var _source_cell: Control = null
var _count_cell: Control = null
var _chevron_cell: Control = null
var _stack_panel: PanelContainer = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_stylebox_override("panel", Cols.row_box(Color(0.1, 0.125, 0.18, 0.6), accent_color, level >= 2))
	_build()
	# 整行都可展开：只认小箭头时命中率太低，尤其触摸端。
	if level >= 2:
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		gui_input.connect(_on_row_input)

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
	_detail.visible = expanded
	_chevron.kind = "chevron_up" if expanded else "chevron_down"
	expansion_changed.emit()

func _build() -> void:
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", int(Cols.SEPARATION))
	root.add_child(row)
	_build_chevron_cell(row)
	_build_level_cell(row)
	_build_time_cell(row)
	_build_source_cell(row)
	_build_message_cell(row)
	_build_detail(root)

## 展开箭头：固定宽度，只占自己的列，不参与横向拉伸
func _build_chevron_cell(row: HBoxContainer) -> void:
	_chevron_cell = Cols.cell(Cols.CHEVRON)
	row.add_child(_chevron_cell)
	_expand_btn = Button.new()
	_expand_btn.flat = true
	_expand_btn.focus_mode = Control.FOCUS_ALL if level >= 2 else Control.FOCUS_NONE
	_expand_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if level >= 2 else Control.CURSOR_ARROW
	_expand_btn.mouse_filter = Control.MOUSE_FILTER_IGNORE if level < 2 else Control.MOUSE_FILTER_STOP
	_expand_btn.add_theme_constant_override("h_separation", 0)
	_expand_btn.tooltip_text = str(entry.get("message", ""))
	_chevron_cell.add_child(_expand_btn)
	_expand_btn.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_expand_btn.pressed.connect(toggle_expanded)
	_chevron = IconLib.new()
	_chevron.kind = "chevron_down"
	_chevron.visible = level >= 2
	_chevron.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_expand_btn.add_child(_chevron)
	_chevron.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

func _build_level_cell(row: HBoxContainer) -> void:
	var holder := Cols.cell(Cols.LEVEL)
	row.add_child(holder)
	# 徽章在单元格内左对齐、固定宽度，保证四种等级的时间列起点一致
	var badge := PanelContainer.new()
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.add_theme_stylebox_override("panel", _badge_box())
	badge.custom_minimum_size = Vector2(72, 26)
	badge.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	holder.add_child(badge)
	var label := Label.new()
	label.text = ["DEBUG", "INFO", "WARN", "ERROR"][clampi(level, 0, 3)]
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 15)
	label.add_theme_color_override("font_color", accent_color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.add_child(label)

func _badge_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(accent_color, 0.10)
	box.border_color = Color(accent_color, 0.38)
	box.set_border_width_all(1)
	box.set_corner_radius_all(5)
	box.content_margin_left = 4.0
	box.content_margin_right = 4.0
	return box

func _build_time_cell(row: HBoxContainer) -> void:
	_time_cell = Cols.cell(Cols.TIME)
	_time_cell.visible = show_time
	row.add_child(_time_cell)
	_time_label = Cols.cell_label(_time_cell, str(entry.get("time_text", entry.get("time", ""))),
		18, Color.WHITE, &"LabelSecondary")

func _build_source_cell(row: HBoxContainer) -> void:
	_source_cell = Cols.cell(Cols.SOURCE)
	_source_cell.visible = show_source
	row.add_child(_source_cell)
	_source_label = Cols.cell_label(_source_cell, str(entry.get("source", "")), 18, Color.WHITE, &"LabelMuted")

func _build_message_cell(row: HBoxContainer) -> void:
	# 内容列吸收剩余宽度；计数徽章嵌在它内部靠右，因此计数不会影响任何列的起点
	var holder := Cols.message_cell()
	row.add_child(holder)
	_message = Cols.cell_label(holder, str(entry.get("message", "")), 20 if not compact else 18,
		accent_color if level >= 2 else Color.WHITE)
	_message.tooltip_text = _message.text
	# 正文右侧给计数徽章让位，避免长文本压在「×N」下面
	_message.offset_right = -float(Cols.COUNT + Cols.SEPARATION)
	_build_count_badge(holder)

## 重复次数徽章：嵌在内容列内部靠右，因此它的出现与否不影响任何列的起点
func _build_count_badge(holder: Control) -> void:
	var count_value := int(entry.get("count", 1))
	_count_cell = Control.new()
	_count_cell.custom_minimum_size = Vector2(Cols.COUNT, 0)
	_count_cell.size_flags_vertical = Control.SIZE_FILL
	_count_cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_count_cell.visible = count_value > 1
	_count_cell.anchor_left = 1.0
	_count_cell.anchor_right = 1.0
	_count_cell.anchor_top = 0.0
	_count_cell.anchor_bottom = 1.0
	_count_cell.offset_left = -Cols.COUNT
	_count_cell.offset_right = 0.0
	holder.add_child(_count_cell)
	_count = Cols.cell_label(_count_cell, "×%d" % count_value, 16, Color.WHITE, &"LabelSecondary",
		HORIZONTAL_ALIGNMENT_CENTER)

func _build_detail(root: VBoxContainer) -> void:
	_detail = VBoxContainer.new()
	_detail.visible = expanded
	_detail.add_theme_constant_override("separation", 8)
	root.add_child(_detail)
	# 详情整体缩进到「日志内容」列起点，视觉上从属于这条日志而不是另起一段
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", int(Cols.DETAIL_INDENT))
	_detail.add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	margin.add_child(column)
	var location := Label.new()
	# 真实日志的位置来自调用栈采集；个别日志没有来源文件时不要显示一个孤零零的 ":0"
	var file := str(entry.get("file", ""))
	if file.is_empty():
		location.text = "来源：%s" % str(entry.get("source", "未知"))
	else:
		location.text = "%s:%d" % [file, int(entry.get("line", 0))]
	location.theme_type_variation = &"LabelAccent"
	location.add_theme_font_size_override("font_size", 16)
	location.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	column.add_child(location)
	var detail_label := Label.new()
	var detail_text := str(entry.get("detail", ""))
	# detail 与 message 相同时不重复一遍正文（真实日志里两者本来就同源）
	detail_label.text = "" if detail_text == str(entry.get("message", "")) else detail_text
	detail_label.visible = not detail_label.text.is_empty()
	detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail_label.add_theme_font_size_override("font_size", 17)
	detail_label.theme_type_variation = &"LabelSecondary"
	column.add_child(detail_label)
	var stack_text := str(entry.get("stack", ""))
	var stack_panel := PanelContainer.new()
	stack_panel.add_theme_stylebox_override("panel", _stack_box())
	# 没有调用栈（例如后台线程打的日志）就不显示空面板
	stack_panel.visible = not stack_text.is_empty()
	_stack_panel = stack_panel
	column.add_child(stack_panel)
	var stack := Label.new()
	stack.text = stack_text
	stack.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	stack.add_theme_font_size_override("font_size", 15)
	stack.theme_type_variation = &"LabelSecondary"
	stack_panel.add_child(stack)
	var actions := HBoxContainer.new()
	actions.alignment = BoxContainer.ALIGNMENT_END
	column.add_child(actions)
	var copy := Button.new()
	copy.text = "复制此条日志"
	copy.theme_type_variation = &"ButtonFlat"
	copy.custom_minimum_size = Vector2(0, 34)
	copy.add_theme_font_size_override("font_size", 16)
	copy.pressed.connect(func() -> void: copy_requested.emit(entry))
	actions.add_child(copy)

func _stack_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.025, 0.035, 0.06, 0.75)
	box.set_corner_radius_all(6)
	box.content_margin_left = 12
	box.content_margin_right = 12
	box.content_margin_top = 9
	box.content_margin_bottom = 9
	return box

## 主题刷新：只改颜色，不动任何尺寸，避免刷新后列宽漂移
func apply_theme_colors(text_color: Color, muted_color: Color, row_bg: Color, stack_bg: Color) -> void:
	_message.add_theme_color_override("font_color", accent_color if level >= 2 else text_color)
	_time_label.add_theme_color_override("font_color", muted_color)
	_source_label.add_theme_color_override("font_color", muted_color)
	var box: StyleBoxFlat = get_theme_stylebox("panel")
	box.bg_color = row_bg
	box.border_color = accent_color
	# 用引用而不是子节点下标：详情区结构以后再加/减一行就会让下标失配
	if _stack_panel != null and is_instance_valid(_stack_panel):
		(_stack_panel.get_theme_stylebox("panel") as StyleBoxFlat).bg_color = stack_bg
