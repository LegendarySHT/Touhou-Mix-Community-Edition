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
@onready var _message_cell: Control = %MessageCell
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
	# 整行点击由铺满全行的 ExpandBtn 承担。
	#
	# 【为什么不用行的 gui_input】行在 ScrollContainer 里，滚动容器会先吃掉
	# 鼠标按下事件（实测行收到 gui_input 次数为 0），所以「点整行」必须有一个
	# 真正 STOP 的子控件来接。ExpandBtn 铺满全行、flat、mouse_filter=STOP，
	# 这样点正文/时间/来源任意位置都能触发展开与收起。
	_expand_btn.pressed.connect(toggle_expanded)
	_copy_btn.pressed.connect(func() -> void: copy_requested.emit(entry))
	_bind_entry()
	_apply_accent()
	_apply_expanded()
	_update_interactive()
	# 【必须等布局完成再判一次】`_ready` 时 Label 宽度还是 0，
	# 截断判定必然为 false，此时把按钮 disabled 掉就再也不会启用——
	# 表现就是「可展开的行点不动」。这里延迟一帧重新判定。
	_refresh_interactive_deferred()


## 布局完成后再刷新一次可交互状态（宽度为 0 时判定不可靠，见 _is_message_truncated）
func _refresh_interactive_deferred() -> void:
	await get_tree().process_frame
	if not is_inside_tree():
		return
	refresh_truncation()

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

## 这一行是否有「展开后能多看到点东西」的内容。
##
## 两类：
##   1. 警告/错误：有位置、说明、调用栈；
##   2. 正文被「…」截断的普通日志：展开后完整显示正文（用户反馈里明确要求）。
## 没有可展开内容的行不显示箭头、不响应点击，避免「点了没反应」。
##
## 【已展开的一律可展开】展开后正文换行，`size.x` 与排版都会变，
## 此时再靠截断判定可能算出「不可展开」→ 点了收不回去。
## 这条短路保证「能打开就一定关得上」。
func is_expandable() -> bool:
	if expanded:
		return true
	if level >= 2:
		return true
	return _is_message_truncated()

## 正文在当前宽度下是否被省略号截断。
## 用 Label 的实际排版结果判断，而不是估算字数：字体、字号、中英文混排都会影响。
##
## 【宽度无效时保守返回 false】刚实例化、还没走过布局的行 `size.x` 是 0，
## 此时任何文本都「放不下」，会把所有短日志误判成可展开。
## 宁可先不显示箭头，等 `refresh_truncation()`（面板在布局后调用）再纠正。
func _is_message_truncated() -> bool:
	if _message_label == null or not _message_label.is_inside_tree():
		return false
	if _message_label.text.is_empty():
		return false
	var font := _message_label.get_theme_font("font")
	var font_size := _message_label.get_theme_font_size("font_size")
	if font == null:
		return false
	var avail := _message_label.size.x
	# 布局未完成（宽度为 0）时无法判断，按「未截断」处理
	if avail <= 1.0:
		return false
	var needed := font.get_string_size(_message_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	return needed > avail + 0.5

## 刷新「可交互」外观：箭头显隐、鼠标指针、点击层是否接收事件
##
## 【为什么不用 disabled】Button 一旦 `disabled` 就不再接收点击，
## 而「能否展开」的判定依赖布局（宽度），布局完成前必然判成不可展开。
## 用 `mouse_filter` 控制更安全：判错时最多是「这次没响应」，下次刷新还能纠正；
## 用 disabled 则会让按钮永久失效（实测踩过：可展开的行点不动）。
func _update_interactive() -> void:
	var can_expand := is_expandable()
	_chevron.visible = can_expand
	var cursor := Control.CURSOR_POINTING_HAND if can_expand else Control.CURSOR_ARROW
	mouse_default_cursor_shape = cursor
	_expand_btn.mouse_default_cursor_shape = cursor
	_expand_btn.mouse_filter = Control.MOUSE_FILTER_STOP if can_expand else Control.MOUSE_FILTER_IGNORE

## 面板在窗口尺寸变化后调用：宽度变了，截断判定也要重算
func refresh_truncation() -> void:
	_update_interactive()
	# 展开中的行如果收起后仍可展开，箭头要保持正确朝向
	_apply_expanded()

## 展开/收起：正文完整显示 + 详情区显隐 + 箭头朝向
##
## 【为什么要动 MessageCell 的高度】正文 Label 用全矩形锚点 + 垂直居中，
## 而它所在的 MessageCell 在 Row(HBoxContainer) 里高度被撑满成 30px 固定值。
## 展开后正文换行，Label 高度从 30 涨到 200+，但仍以 30px 高的 Cell 中心为轴，
## 于是文字以中心为轴向上溢出（实测顶端相对行顶 -87.5px）。
## 所以展开时必须把 MessageCell 的最小高度设为正文实际换行高度，
## 让整行（HBox）跟着变高，Label 才有足够空间，不再溢出。
func _apply_expanded() -> void:
	_detail.visible = expanded
	_chevron.kind = "chevron_up" if expanded else "chevron_down"
	if _message_label == null or _message_cell == null:
		return
	if expanded:
		_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_message_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		# 【必须等一帧】autowrap 刚打开时 Label.size 还是旧的单行高度，
		# 立刻读会拿到 30px（实测），撑不开 Cell。
		# 用两次 call_deferred（而不是 await）：call_deferred 挂在消息队列上，
		# 节点被 queue_free 后会自动取消；`await process_frame` 则会在节点释放后
		# 强行恢复协程并报 "class instance is gone"（实测 GUT 里踩到）。
		call_deferred("_sync_cell_height")
	else:
		_message_label.autowrap_mode = TextServer.AUTOWRAP_OFF
		_message_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		# 恢复默认行高（场景里 HBox 会把 Cell 拉到 Row 的统一高度）
		_message_cell.custom_minimum_size.y = 0.0

## 展开后把正文单元格高度同步为 Label 的实际换行高度。
## 不用自己估算行数：字体、中英文混排、断行规则都会让估算失真，
## 直接读布局后的 Label.size.y 最准（实测展开后是 205px）。
func _sync_cell_height() -> void:
	# call_deferred 在下一帧空闲时执行，布局已跑完；节点若已释放这里不会被调用。
	if not is_instance_valid(self) or not is_inside_tree():
		return
	if not is_instance_valid(_message_cell) or not is_instance_valid(_message_label):
		return
	if not expanded:
		return
	# Label 铺满 Cell，它的高度就是正文换行所需的高度。
	# 再留几像素余量，避免行高取整导致最后一行被裁。
	_message_cell.custom_minimum_size.y = _message_label.size.y + 4.0

## 切换展开态（点箭头与点整行走同一入口，保证状态一致）
## 不可展开的行直接忽略：避免面板按 key 恢复展开态时把无内容的行撑开。
func toggle_expanded() -> void:
	if not is_expandable() and not expanded:
		return
	expanded = not expanded
	# 显式应用一次：`expanded` 的 setter 在节点未 ready 时会跳过应用，
	# 只靠 setter 会导致「值变了但界面没变」（展开后正文不换行就是这个原因）。
	if is_node_ready():
		_apply_expanded()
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
##
## stack_bg / stack_text 必须成对传入：调用栈块是「深底浅字 / 浅底深字」，
## 只传底色会导致浅色模式下深底压深字（用户反馈的看不清问题）。
func apply_theme_colors(text_color: Color, muted_color: Color, row_bg: Color,
		stack_bg: Color, stack_text: Color) -> void:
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
	_stack_label.add_theme_color_override("font_color", stack_text)
	_detail_label.add_theme_color_override("font_color", muted_color)
