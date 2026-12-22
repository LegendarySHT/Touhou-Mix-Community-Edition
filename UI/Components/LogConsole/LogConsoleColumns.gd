## 日志列表的列宽与单元格构造。
##
## 【为什么单独抽一份】表头与日志行必须逐列对齐。原先表头是手工按近似宽度拼的 Label，
## 而行内 Label 的最小宽度会随文本变化（`23:08:14.659` 就比预留的 96px 宽），
## 超出预留宽度时会把后面的列整体推走，两排就一定对不上。
## 这里把「列宽只由常量决定」固定下来：每个单元格是一个固定宽度的 Control，
## Label 铺满并被 clip_contents 裁掉，文本再长也撑不开列宽。
extends RefCounted

## 单元格之间的水平间距（表头与行必须相同）
const SEPARATION := 10.0
## 行内左右内边距（与 PanelContainer 的 content_margin 一致，表头要同步这份缩进）
const PADDING_LEFT := 12.0
const PADDING_RIGHT := 10.0
## 行内最小高度：保证纯文字行与带徽章行的高度一致
const ROW_MIN_HEIGHT := 30.0
## 详情区相对行内容的额外缩进（对齐到「日志内容」列）
const DETAIL_INDENT := 32.0

const CHEVRON := 22.0
const LEVEL := 78.0
const TIME := 118.0
const SOURCE := 168.0
const COUNT := 44.0

## 行底板左侧强调色条的宽度。StyleBox 的 content_margin 本身就是「从边缘算起」的内缩，
## 不会在 border 之外再加一次，所以带色条的行与普通行的文字起点相同，
## 表头只需用同一个 PADDING_LEFT 即可对齐（此常量仅用于画色条）。
const BAR_WIDTH := 3.0
## 表头左缩进：与行底板的内容起点保持一致
const HEADER_INSET_LEFT := PADDING_LEFT

## 行底板：左侧色条用 border_width_left，但 content_margin_left 恒为 PADDING_LEFT，
## 保证带色条的行与普通行的文字起点完全相同。
static func row_box(background: Color, accent: Color, bar: bool) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = background
	box.set_corner_radius_all(8)
	box.content_margin_left = PADDING_LEFT
	box.content_margin_right = PADDING_RIGHT
	box.content_margin_top = 6.0
	box.content_margin_bottom = 6.0
	box.border_width_left = int(BAR_WIDTH) if bar else 0
	box.border_color = accent
	return box

## 固定宽度的单元格：宽度只由参数决定，不受内部文字长度影响
static func cell(width: float, expand: bool = false) -> Control:
	var holder := Control.new()
	holder.custom_minimum_size = Vector2(width, ROW_MIN_HEIGHT)
	# 只有内容列可扩展；其余列固定宽度，不被容器拉宽推走后面的列。
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL if expand else Control.SIZE_FILL
	holder.size_flags_vertical = Control.SIZE_FILL
	holder.clip_contents = true
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return holder

## 内容列：吸收所有剩余宽度（日志正文是唯一需要拉伸的列）。
## 为了让它之后的「计数」列仍能固定位置，把计数列并进内容列内部靠右摆放，
## 而不是让容器去分配两个兄弟列——兄弟列一旦分配，计数列的起点就会随内容长度漂移。
static func message_cell() -> Control:
	var holder := Control.new()
	holder.custom_minimum_size = Vector2(0, ROW_MIN_HEIGHT)
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.size_flags_vertical = Control.SIZE_FILL
	holder.clip_contents = true
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return holder

## 往单元格里放一个铺满的 Label（超出宽度用省略号，不参与布局撑宽）
static func cell_label(holder: Control, text: String, font_size: int, color: Color,
		variation: StringName = &"", align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	if variation != &"":
		label.theme_type_variation = variation
	label.horizontal_alignment = align as HorizontalAlignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(label)
	label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return label
