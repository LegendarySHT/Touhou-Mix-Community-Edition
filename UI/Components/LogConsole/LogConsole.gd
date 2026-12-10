## 全局实时日志抽屉。
## 数据源是 GLogger 的内存环形缓冲（真实日志），不读写日志文件、不参与视图状态机。
## 入口：桌面 F12 / Esc、移动端顶部三指下滑。
extends Control

const ModelLib := preload("res://UI/Components/LogConsole/LogConsoleModel.gd")
const IconLib := preload("res://UI/Components/LogConsole/LogConsoleIcon.gd")
const EntryRowLib := preload("res://UI/Components/LogConsole/LogEntryRow.gd")
## 列宽/内边距的唯一来源：表头与行都从这里取，避免两处各猜一套宽度
const Cols := preload("res://UI/Components/LogConsole/LogConsoleColumns.gd")

## 刷新间隔（秒）：日志面板不需要每帧重建列表，0.25s 足够「实时」又不浪费帧预算
const REFRESH_INTERVAL := 0.25

var _model = ModelLib.new()
## 距下次拉取新日志的剩余时间
var _refresh_accum: float = 0.0
var _panel: PanelContainer
var _layout: VBoxContainer
var _search: LineEdit
var _filters: HBoxContainer
var _filter_buttons: Dictionary = {}
var _scroll: ScrollContainer
var _list: VBoxContainer
var _list_header: HBoxContainer
var _rows: Array = []
var _empty: VBoxContainer
var _empty_title: Label
var _empty_hint: Label
var _result_label: Label
var _follow_btn: Button
var _pending_label: Label
var _status_dot: Control
var _status_label: Label
var _header: PanelContainer
var _body_panel: PanelContainer
var _footer: PanelContainer
var _session_label: Label
var _copy_btn: Button
var _clear_btn: Button
var _clear_mode: bool = false
var _clear_reset_ms: int = 0
var _expanded_ids: Dictionary = {}
var _filter_row: HBoxContainer
var _footer_row: HBoxContainer
var _source_buttons: HBoxContainer
var _toolbar_actions: HBoxContainer
## 列头（等级 / 时间 / 来源）引用：窄屏时按引用隐藏，不依赖子节点下标
## 表头各列单元格（键与行内的列一一对应），窄屏时按同一套规则显隐
var _header_cells: Dictionary = {}
var _title_label: Label = null
var _subtitle_label: Label = null
var _badge_label: Label = null
var _shortcut_label: Label = null
var _restore_btn: Button = null
var _reset_btn: Button = null
var _colors: Dictionary = {}
var _panel_width: float = 0.0
var _input_touches: Dictionary = {}
var _gesture_start: Dictionary = {}
var _drag_captured: bool = false
var _previous_focus: Control = null

const LEVEL_NAMES := ["调试", "信息", "警告", "错误"]
## 面板贴近顶部时的留白（与 Main 里快捷菜单「距顶 75」的视觉重心一致）
const PANEL_TOP_MARGIN := 24.0

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS
	# 保持普通输入阶段：debug 快捷键也不能穿透正在录入按键的控件。
	process_priority = 100
	z_index = 110
	visible = false
	_cache_colors()
	_build_ui()
	apply_theme()
	_load_logs()
	get_viewport().size_changed.connect(_layout_panel)
	_layout_panel.call_deferred()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

func _cache_colors() -> void:
	for key in ["primary", "primary_light", "primary_dark", "surface_low", "surface", "surface_high",
			"surface_hover", "border", "border_soft", "text_primary", "text_secondary", "text_dim",
			"danger", "warning", "info", "success"]:
		_colors[key] = ThemeMGR.get_color(key)
	_colors["level_debug"] = _tint(_colors.text_secondary, 0.85)
	_colors["level_info"] = _colors.info
	_colors["level_warning"] = _colors.warning
	_colors["level_error"] = _colors.danger

func _level_color(level: int) -> Color:
	return [_colors.level_debug, _colors.level_info, _colors.level_warning, _colors.level_error][level]

func _tint(color: Color, alpha: float) -> Color:
	return Color(color.r, color.g, color.b, alpha)

func _box(color: Color, border: Color = Color.TRANSPARENT, radius: int = 10, shadow: bool = false) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.border_color = border
	box.set_border_width_all(1 if border.a > 0.0 else 0)
	box.set_corner_radius_all(radius)
	if shadow:
		box.shadow_color = Color(0, 0, 0, 0.5)
		box.shadow_size = 24
		box.shadow_offset = Vector2(0, 8)
	return box

func _panel_container(parent: Node, color: Color, border: Color = Color.TRANSPARENT,
		radius: int = 10, shadow: bool = false) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _box(color, border, radius, shadow))
	parent.add_child(panel)
	return panel

func _label(parent: Node, text: String, font_size: int = 20, color: Color = Color.WHITE) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	parent.add_child(label)
	return label

func _icon(parent: Node, kind: String, color: Color, extent: float = 22.0) -> Control:
	var icon := IconLib.new()
	icon.kind = kind
	icon.glyph_color = color
	icon.custom_minimum_size = Vector2(extent, extent)
	parent.add_child(icon)
	return icon

func _button(parent: Node, text: String, kind: String = "", compact: bool = false) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.theme_type_variation = &"ButtonFlat"
	btn.custom_minimum_size.y = 42 if compact else 48
	btn.add_theme_font_size_override("font_size", 18 if compact else 19)
	btn.add_theme_constant_override("icon_max_width", 19)
	if not kind.is_empty():
		btn.icon = _icon_texture(kind)
	parent.add_child(btn)
	return btn

func _icon_texture(kind: String) -> ImageTexture:
	var img := Image.create(24, 24, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	var icon := IconLib.new()
	icon.kind = kind
	icon.glyph_color = Color.WHITE
	# 小图标直接由 SVG 绘制，按钮仍能复用项目 Theme 的 icon_*_color。
	var svg := "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' fill='none' stroke='white' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'>"
	match kind:
		"copy": svg += "<rect x='8' y='3' width='11' height='13' rx='1'/><rect x='4' y='8' width='11' height='13' rx='1'/>"
		"trash": svg += "<path d='M4 6h16M9 3h6M6 6l1 15h10l1-15M10 10v7M14 10v7'/>"
		"pause": svg += "<path d='M8 5v14M16 5v14'/>"
		"play": svg += "<path d='M7 4l12 8-12 8z'/>"
		"close": svg += "<path d='M6 6l12 12M18 6L6 18'/>"
		"search": svg += "<circle cx='10' cy='10' r='6'/><path d='M14.5 14.5L20 20'/>"
		"clock": svg += "<circle cx='12' cy='12' r='9'/><path d='M12 6v6l4 2'/>"
		"restore": svg += "<path d='M4 10a8 8 0 1 1 1 7M4 4v6h6'/>"
		"warning": svg += "<path d='M12 3l10 17H2zM12 9v5M12 17v.1'/>"
	svg += "</svg>"
	var loaded := Image.new()
	if loaded.load_svg_from_string(svg) == OK:
		img = loaded
	icon.free()
	return ImageTexture.create_from_image(img)

func _build_ui() -> void:
	_panel = _panel_container(self, _colors.surface, _tint(_colors.primary_light, 0.38), 16, true)
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.clip_contents = true
	_layout = VBoxContainer.new()
	_layout.add_theme_constant_override("separation", 0)
	_panel.add_child(_layout)
	_build_header()
	_build_toolbar()
	_build_list()
	_build_footer()

func _build_header() -> void:
	_header = _panel_container(_layout, _tint(_colors.surface_high, 0.48))
	var margin := MarginContainer.new()
	for side in ["left", "right"]: margin.add_theme_constant_override("margin_" + side, 20)
	for side in ["top", "bottom"]: margin.add_theme_constant_override("margin_" + side, 12)
	_header.add_child(margin)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	margin.add_child(row)
	var mark := _panel_container(row, _tint(_colors.primary, 0.12), _tint(_colors.primary, 0.25), 9)
	mark.custom_minimum_size = Vector2(42, 42)
	var icon := _icon(mark, "terminal", _colors.primary_light, 24)
	icon.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	var titles := VBoxContainer.new()
	titles.add_theme_constant_override("separation", 1)
	titles.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(titles)
	var title_row := HBoxContainer.new()
	title_row.add_theme_constant_override("separation", 10)
	titles.add_child(title_row)
	_title_label = _label(title_row, "实时日志", 26, _colors.text_primary)
	_badge_label = _label(title_row, "实时", 13, _colors.primary_light)
	_badge_label.add_theme_stylebox_override("normal", _box(_tint(_colors.primary, 0.10), Color.TRANSPARENT, 4))
	_subtitle_label = _label(titles, "运行诊断与问题反馈", 15, _colors.text_dim)
	var right := HBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.alignment = BoxContainer.ALIGNMENT_END
	right.add_theme_constant_override("separation", 12)
	row.add_child(right)
	_status_dot = _status_indicator(right, _colors.success)
	_status_label = _label(right, "会话进行中", 17, _colors.text_secondary)
	_status_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var shortcut := _label(right, "F12", 15, _colors.text_dim)
	shortcut.add_theme_stylebox_override("normal", _box(_colors.surface_low, _colors.border, 5))
	shortcut.custom_minimum_size = Vector2(45, 28)
	shortcut.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	shortcut.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_shortcut_label = shortcut
	var close := _button(right, "", "close", true)
	close.custom_minimum_size = Vector2(42, 42)
	close.tooltip_text = "收起日志面板 · Esc"
	close.pressed.connect(hide_console)

## 表头单元格：与行内单元格同一套构造，保证列宽与对齐完全一致
func _header_cell(title: String, width: float, expand: bool = false) -> Control:
	var holder := Cols.cell(width, expand) if not expand else Cols.message_cell()
	Cols.cell_label(holder, title, 14, _colors.text_dim, &"LabelMuted")
	_list_header.add_child(holder)
	return holder

func _status_indicator(parent: Node, color: Color) -> Control:
	var dot := Control.new()
	dot.custom_minimum_size = Vector2(8, 8)
	dot.draw.connect(func() -> void: dot.draw_circle(Vector2(4, 4), 3, color))
	parent.add_child(dot)
	return dot

func _build_toolbar() -> void:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 20)
	margin.add_theme_constant_override("margin_right", 20)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 12)
	_layout.add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	margin.add_child(column)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	column.add_child(row)
	_search = LineEdit.new()
	_search.theme_type_variation = &"LineEditDeep"
	_search.placeholder_text = "搜索日志内容、来源、错误码或调用栈…"
	_search.custom_minimum_size.y = 44
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.add_theme_font_size_override("font_size", 19)
	_search.right_icon = _icon_texture("search")
	_search.tooltip_text = "同时搜索已折叠的详细信息和调用栈"
	_search.text_changed.connect(_on_search_changed)
	row.add_child(_search)
	_toolbar_actions = HBoxContainer.new()
	_toolbar_actions.add_theme_constant_override("separation", 8)
	row.add_child(_toolbar_actions)
	_follow_btn = _button(_toolbar_actions, "实时跟随", "pause", true)
	_follow_btn.tooltip_text = "暂停自动滚动，不停止日志采集"
	_follow_btn.pressed.connect(_toggle_follow)
	_filter_row = HBoxContainer.new()
	_filter_row.add_theme_constant_override("separation", 8)
	column.add_child(_filter_row)
	_filters = HBoxContainer.new()
	_filters.add_theme_constant_override("separation", 8)
	_filters.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter_row.add_child(_filters)
	for level in range(4):
		var btn := _button(_filters, "", "", true)
		btn.toggle_mode = true
		btn.button_pressed = true
		btn.custom_minimum_size.x = 120 if level == 0 else 112
		btn.add_theme_font_size_override("font_size", 17)
		btn.add_theme_color_override("font_color", _level_color(level))
		btn.add_theme_color_override("font_hover_color", _level_color(level))
		btn.add_theme_color_override("font_pressed_color", _level_color(level))
		btn.add_theme_color_override("font_hover_pressed_color", _level_color(level))
		for state in ["normal", "hover", "pressed", "hover_pressed"]:
			var alpha := 0.17 if state in ["pressed", "hover_pressed"] else 0.05
			btn.add_theme_stylebox_override(state, _box(_tint(_level_color(level), alpha), _tint(_level_color(level), 0.65 if state != "normal" else 0.24), 8))
		btn.pressed.connect(_on_filter_pressed.bind(level, btn))
		_filter_buttons[level] = btn
	_pending_label = _label(_filter_row, "", 16, _colors.warning)
	_pending_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER

func _build_list() -> void:
	_body_panel = _panel_container(_layout, _tint(_colors.surface_low, 0.78), _colors.border_soft, 10)
	_body_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_panel.custom_minimum_size.y = 260
	var body_margin := MarginContainer.new()
	body_margin.add_theme_constant_override("margin_left", 12)
	body_margin.add_theme_constant_override("margin_right", 12)
	body_margin.add_theme_constant_override("margin_top", 8)
	body_margin.add_theme_constant_override("margin_bottom", 8)
	_body_panel.add_child(body_margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	body_margin.add_child(column)
	_list_header = HBoxContainer.new()
	_list_header.add_theme_constant_override("separation", int(Cols.SEPARATION))
	# 表头与行同处一个缩进基准：行的底板有自己的 content_margin，表头这里补上同样的左右内边距，
	# 两者才能逐列对齐（只靠猜宽度一定会错位）。
	var header_margin := MarginContainer.new()
	header_margin.add_theme_constant_override("margin_left", int(Cols.HEADER_INSET_LEFT))
	header_margin.add_theme_constant_override("margin_right", int(Cols.PADDING_RIGHT))
	column.add_child(header_margin)
	header_margin.add_child(_list_header)
	_header_cells["chevron"] = Cols.cell(Cols.CHEVRON)
	_list_header.add_child(_header_cells["chevron"])
	_header_cells["level"] = _header_cell("等级", Cols.LEVEL)
	_header_cells["time"] = _header_cell("时间", Cols.TIME)
	_header_cells["source"] = _header_cell("来源", Cols.SOURCE)
	_header_cells["message"] = _header_cell("日志内容", 0.0, true)
	# 计数列现在嵌在内容列内部，表头不再单独占位
	_scroll = ScrollContainer.new()
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 4)
	_scroll.add_child(_list)
	_empty = VBoxContainer.new()
	_empty.visible = false
	_empty.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty.alignment = BoxContainer.ALIGNMENT_CENTER
	_empty.add_theme_constant_override("separation", 8)
	column.add_child(_empty)
	var empty_icon := _icon(_empty, "empty", _colors.text_dim, 42)
	empty_icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_empty_title = _label(_empty, "没有符合条件的日志", 23, _colors.text_secondary)
	_empty_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_hint = _label(_empty, "试试调整日志等级或更换搜索关键词", 17, _colors.text_dim)
	_empty_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var reset := _button(_empty, "重置筛选", "restore", true)
	reset.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	reset.pressed.connect(_reset_filters)
	_reset_btn = reset
	# 清空后专用的「恢复示例日志」：常驻隐藏，避免每次清空都新建按钮堆叠。
	_restore_btn = _button(_empty, "重新载入日志", "restore", true)
	_restore_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_restore_btn.visible = false
	_restore_btn.pressed.connect(_restore_demo)

func _build_footer() -> void:
	_footer = _panel_container(_layout, Color.TRANSPARENT)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 20)
	margin.add_theme_constant_override("margin_right", 20)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	_footer.add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	margin.add_child(column)
	_footer_row = HBoxContainer.new()
	_footer_row.add_theme_constant_override("separation", 14)
	column.add_child(_footer_row)
	_result_label = _label(_footer_row, "", 17, _colors.text_secondary)
	_result_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_result_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_source_buttons = HBoxContainer.new()
	_source_buttons.add_theme_constant_override("separation", 8)
	_footer_row.add_child(_source_buttons)
	_copy_btn = _button(_source_buttons, "复制日志", "copy", true)
	_copy_btn.tooltip_text = "复制当前筛选结果，包含警告和错误的调用栈"
	_copy_btn.pressed.connect(copy_visible_logs)
	_clear_btn = _button(_source_buttons, "清空日志", "trash", true)
	_clear_btn.tooltip_text = "清空面板中显示的历史（不会删除日志文件）"
	_clear_btn.pressed.connect(_on_clear_pressed)
	_session_label = _label(column, "日志来自本次运行的实时缓冲 · 清空不影响磁盘日志文件", 14, _colors.text_dim)
	_session_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS

## 底部会话行：带上日期，列表里的时间列就只显示时分秒（否则会被省略号吃掉）
func _update_session_label() -> void:
	_session_label.text = "%s · 本会话实时缓冲 · 清空不影响磁盘日志文件" % Time.get_date_string_from_system()

## 首次载入 / 手动刷新：把当前缓冲全量对齐到列表
func _load_logs() -> void:
	_model.sync()
	_refresh_counts()
	_rebuild_list()

func _refresh_counts() -> void:
	for level in range(4):
		_filter_buttons[level].text = "%s  %d" % [LEVEL_NAMES[level], _model.level_count(level)]
	# 筛选后的条数直接复用列表已算过的那次结果，避免又深拷贝一遍全部条目
	var shown: int = _rows.size()
	var total: int = _model.entries.size()
	if shown == total:
		_result_label.text = "%d 条日志  ·  %d 个警告  ·  %d 个错误" % [
			total, _model.level_count(2), _model.level_count(3)]
	else:
		_result_label.text = "显示 %d / %d 条  ·  %d 个警告  ·  %d 个错误" % [
			shown, total, _model.level_count(2), _model.level_count(3)]
	_copy_btn.disabled = total == 0
	_clear_btn.disabled = total == 0
	_update_session_label()

func _on_filter_pressed(level: int, btn: Button) -> void:
	_model.enabled_levels[level] = btn.button_pressed
	_rebuild_list()

func _on_search_changed(text: String) -> void:
	_model.search_text = text
	_rebuild_list()

func _rebuild_list() -> void:
	var old_scroll := _scroll.scroll_vertical
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_rows.clear()
	var filtered: Array[Dictionary] = _model.filtered_entries()
	for i in range(filtered.size()):
		var entry: Dictionary = filtered[i]
		var row = EntryRowLib.new()
		row.entry = entry
		row.level = int(entry.get("level", 0))
		row.accent_color = _level_color(row.level)
		row.compact = _panel_width < 800
		row.show_source = _panel_width >= 820
		row.show_time = _panel_width >= 600
		var key := "%s|%s" % [entry.get("time", ""), entry.get("message", "")]
		row.expanded = bool(_expanded_ids.get(key, false))
		row.expansion_changed.connect(_on_row_expansion.bind(row, key))
		row.copy_requested.connect(_copy_entry)
		_list.add_child(row)
		row.apply_theme_colors(_colors.text_primary, _colors.text_secondary,
			_colors.surface_high, Color(0.025, 0.035, 0.06, 0.75))
		_rows.append(row)
	_list.visible = not filtered.is_empty()
	_empty.visible = filtered.is_empty()
	# 空状态两种成因要分开说：被筛选/搜索滤掉（可重置）与日志真的被清空（可恢复示例）。
	# _model 无类型（Variant），返回值必须显式标注类型，否则编译期无法推断
	var cleared: bool = _model.entries.is_empty()
	if cleared:
		_empty_title.text = "日志已清空"
		_empty_hint.text = "新的日志将在这里实时显示"
	else:
		_empty_title.text = "没有符合条件的日志"
		_empty_hint.text = "试试调整日志等级或更换搜索关键词"
	_restore_btn.visible = cleared
	# 清空后没有任何日志，重置筛选毫无意义；此时只留「重新载入日志」。
	_reset_btn.visible = not cleared
	# 计数必须在列表重建之后刷：_refresh_counts 依赖 _rows 才能报出「显示 N / M 条」
	_refresh_counts()
	_scroll.set_deferred("scroll_vertical", maxi(0, int(_scroll.get_v_scroll_bar().max_value)) if _model.following else old_scroll)

func _on_row_expansion(row: Variant, key: String) -> void:
	_expanded_ids[key] = row.expanded
	# 展开后主动把这一行滚进可视区：详情很长时，玩家会以为点了没反应。
	if row.expanded:
		_scroll_row_into_view.call_deferred(row)

func _scroll_row_into_view(row: Control) -> void:
	if not is_instance_valid(row) or not row.is_inside_tree():
		return
	await get_tree().process_frame
	if not is_instance_valid(row) or not row.is_inside_tree():
		return
	var bar: VScrollBar = _scroll.get_v_scroll_bar()
	# 行坐标是 _list 的局部坐标，两者同源（_list 直接挂在 ScrollContainer 下）
	var row_top := row.position.y
	var row_bottom := row_top + row.size.y
	var view_top := float(_scroll.scroll_vertical)
	var view_bottom := view_top + _scroll.size.y
	if row_top >= view_top and row_bottom <= view_bottom:
		return
	var target: float = row_top if row_top < view_top else row_bottom - _scroll.size.y
	bar.value = clampf(target, 0.0, maxf(0.0, bar.max_value - bar.page))

func _reset_filters() -> void:
	_search.text = ""
	_model.search_text = ""
	for level in range(4):
		_model.enabled_levels[level] = true
		_filter_buttons[level].button_pressed = true
	_refresh_counts()
	_rebuild_list()

func _toggle_follow() -> void:
	_model.following = not _model.following
	_model.paused_count = 0
	_follow_btn.text = "实时跟随" if _model.following else "已暂停滚动"
	_follow_btn.icon = _icon_texture("pause" if _model.following else "play")
	_status_label.text = "会话进行中" if _model.following else "滚动已暂停"
	_pending_label.text = ""
	if _model.following:
		_scroll.scroll_vertical = int(_scroll.get_v_scroll_bar().max_value)

func copy_visible_logs() -> void:
	var text: String = _model.export_filtered()
	DisplayServer.clipboard_set(text)
	_show_toast("已复制当前筛选结果 · 共 %d 条" % _model.filtered_entries().size())

func _copy_entry(entry: Dictionary) -> void:
	DisplayServer.clipboard_set(_model.export_entry(entry))
	_show_toast("已复制此条日志的详细信息")

func _on_clear_pressed() -> void:
	if _model.entries.is_empty():
		return
	if not _clear_mode:
		_clear_mode = true
		_clear_btn.text = "再次点击确认"
		_clear_btn.add_theme_color_override("font_color", _colors.warning)
		_clear_reset_ms = Time.get_ticks_msec() + 3500
		return
	_clear_mode = false
	_clear_btn.text = "清空日志"
	_clear_btn.add_theme_color_override("font_color", _colors.text_secondary)
	_model.clear()
	_expanded_ids.clear()
	_refresh_counts()
	_rebuild_list()
	_show_toast("已清空面板历史（磁盘日志文件未受影响）")

## 清空后重新拉取一次缓冲：这期间新产生的日志会重新出现在列表里
func _restore_demo() -> void:
	_expanded_ids.clear()
	_model.request_full_resync()
	_model.sync()
	_refresh_counts()
	_rebuild_list()
	_show_toast("已重新载入实时日志")

func _show_toast(text: String) -> void:
	_result_label.text = text
	_result_label.add_theme_color_override("font_color", _colors.success)
	_clear_reset_ms = Time.get_ticks_msec() + 2600 if not _clear_mode else _clear_reset_ms

func _process(delta: float) -> void:
	if not visible:
		return
	if _clear_reset_ms > 0 and Time.get_ticks_msec() > _clear_reset_ms:
		if _clear_mode:
			_clear_mode = false
			_clear_btn.text = "清空日志"
			_clear_btn.add_theme_color_override("font_color", _colors.text_secondary)
		_clear_reset_ms = 0
		_refresh_counts()
		_result_label.add_theme_color_override("font_color", _colors.text_secondary)
	# 只拉新增：每次同步都做的是增量合并，列表按需重建
	_refresh_accum += delta
	if _refresh_accum < REFRESH_INTERVAL:
		return
	_refresh_accum = 0.0
	if not _model.sync():
		return
	_refresh_counts()
	if _model.following:
		_rebuild_list()
	else:
		# 暂停跟随时不重建列表（会打断阅读），只提示有新日志
		_pending_label.text = "+%d 条新日志 · 点击「实时跟随」查看" % _model.paused_count

func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo and key.keycode == KEY_F12:
			toggle_console()
			get_viewport().set_input_as_handled()
		elif visible and key.pressed and key.keycode == KEY_ESCAPE:
			hide_console()
			get_viewport().set_input_as_handled()
		elif visible and key.pressed and key.ctrl_pressed and key.keycode == KEY_F:
			_search.grab_focus()
			get_viewport().set_input_as_handled()
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			# 面板已打开时只把触摸交给面板内的控件，不再识别开启手势。
			if not visible and touch.position.y <= get_viewport_rect().size.y * 0.24:
				_input_touches[touch.index] = touch.position
				_gesture_start[touch.index] = touch.position
		else:
			_input_touches.erase(touch.index)
			_gesture_start.erase(touch.index)
		if not visible and _input_touches.size() == 3:
			_drag_captured = true
	if not visible and _drag_captured and event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		# 只认已经从顶部开始的手势；后续移动可以滑出顶部区域。
		if _gesture_start.has(drag.index):
			_input_touches[drag.index] = drag.position
		if _input_touches.size() == 3:
			var downward := 0
			for index in _input_touches:
				var start: Vector2 = _gesture_start.get(index, Vector2.ZERO)
				if (_input_touches[index] as Vector2).y - start.y > 85.0:
					downward += 1
			if downward == 3:
				show_console()
				_drag_captured = false
				_input_touches.clear()
				_gesture_start.clear()
	if _input_touches.is_empty():
		_drag_captured = false

func toggle_console() -> void:
	if visible:
		hide_console()
	else:
		show_console()

func show_console() -> void:
	_previous_focus = get_viewport().gui_get_focus_owner()
	visible = true
	# 打开时先拉一次最新日志：面板关闭期间产生的日志也要能看到
	_refresh_accum = 0.0
	_load_logs()
	# 先按当前视口摆好位置再入动画，否则首帧会从旧尺寸的旧坐标滑入。
	_layout_panel()
	_panel.position.y = -_panel.size.y - 20
	_panel.modulate.a = 0.0
	AniMGR.animate_position(_panel, Vector2(_panel.position.x, PANEL_TOP_MARGIN), 0.32, "log_console_drawer")
	AniMGR.animate_fade_in(_panel, 0.22, "log_console_fade")
	if FocusMGR and FocusMGR.is_keyboard_mode():
		_search.grab_focus.call_deferred()

func hide_console() -> void:
	visible = false
	# 关掉时把抽屉移出可视区，下次展开不需要先闪一帧旧位置。
	_panel.position.y = -_panel.size.y - 20
	_panel.modulate.a = 1.0
	if _previous_focus and is_instance_valid(_previous_focus):
		_previous_focus.grab_focus()

func _layout_panel() -> void:
	var viewport_size := get_viewport_rect().size
	_panel_width = clampf(viewport_size.x - 48.0, 0.0, 1500.0)
	var panel_height := minf(viewport_size.y * 0.82, 850.0)
	_panel.size = Vector2(_panel_width, panel_height)
	_panel.position = Vector2((viewport_size.x - _panel_width) * 0.5, PANEL_TOP_MARGIN)
	var narrow := _panel_width < 800
	var show_time := _panel_width >= 600
	_status_label.visible = not narrow
	_session_label.visible = _panel_width >= 600
	# 表头常驻：窄屏只按同一套规则隐藏「时间 / 来源」两列，剩下的列仍与行一一对应
	_list_header.visible = true
	for row in _rows:
		row.show_source = not narrow
		row.show_time = show_time
		# 隐藏整列单元格（连同固定宽度一起让出），而不是只藏文字留下空列
		row._source_cell.visible = not narrow
		row._time_cell.visible = show_time
	# 表头用同一套规则显隐，列宽才能继续和行一一对应
	_header_cells["source"].visible = not narrow
	_header_cells["time"].visible = show_time

func apply_theme() -> void:
	if not is_instance_valid(_panel):
		return
	_cache_colors()
	var light := ThemeMGR.get_appearance() == "light"
	_panel.add_theme_stylebox_override("panel", _box(_tint(_colors.surface, 0.99), _tint(_colors.primary_light if not light else _colors.primary_dark, 0.50), 16, true))
	# 深色模式下 surface_high 与 surface 几乎同亮度，标题栏改用纯亮度差表达层级（不叠透明度，
	# 否则面板会透出背后的游戏画面、文字发糊）
	var header_bg: Color = _colors.surface_high if not light else _tint(_colors.surface_low, 0.42)
	_header.add_theme_stylebox_override("panel", _box(header_bg, Color.TRANSPARENT, 0))
	_body_panel.add_theme_stylebox_override("panel", _box(_colors.surface_low if not light else _tint(_colors.surface_low, 0.78), _colors.border_soft, 10))
	# 面板底是 surface，标题栏压一档；文字色必须跟着当前外观走（浅色下文字本来就是深色，
	# 只要标题底不再用接近白的高亮面，就不会出现浅底浅字）。
	var title_color: Color = _colors.text_primary
	var dim_color: Color = _colors.text_dim
	_title_label.add_theme_color_override("font_color", title_color)
	_subtitle_label.add_theme_color_override("font_color", dim_color)
	_badge_label.add_theme_color_override("font_color", _colors.primary_dark if light else _colors.primary_light)
	_badge_label.add_theme_stylebox_override("normal",
		_box(_tint(_colors.primary, 0.10), Color.TRANSPARENT, 4))
	_status_label.add_theme_color_override("font_color", _colors.text_secondary)
	_shortcut_label.add_theme_color_override("font_color", dim_color)
	_shortcut_label.add_theme_stylebox_override("normal",
		_box(_colors.surface_high if not light else _tint(_colors.surface_low, 0.72), _colors.border, 5))
	_session_label.add_theme_color_override("font_color", dim_color)
	_result_label.add_theme_color_override("font_color", _colors.text_secondary)
	# 筛选按钮：文字与描边都用当前外观的语义色（浅色板的语义色本身更深，已可读）；
	# 按钮底是半透明语义色，浅色下需要更淡，否则整排按钮会糊成色块。
	for level in range(4):
		var btn: Button = _filter_buttons[level]
		var tone: Color = _level_color(level)
		for slot in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			btn.add_theme_color_override(slot, tone)
		for state in ["normal", "hover", "pressed", "hover_pressed"]:
			var active: bool = state in ["pressed", "hover_pressed"]
			var alpha: float = (0.16 if active else 0.05) if not light else (0.22 if active else 0.0)
			var border_alpha: float = 0.70 if active else 0.28
			btn.add_theme_stylebox_override(state, _box(
				_tint(tone, alpha), _tint(tone, border_alpha), 8))
	_refresh_counts()
	_rebuild_list()
