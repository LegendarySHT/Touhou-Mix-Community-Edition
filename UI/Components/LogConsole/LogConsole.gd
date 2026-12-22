## 全局实时日志抽屉。
##
## 界面结构在 LogConsole.tscn 里（可直接在编辑器里改布局、字号、间距、配色），
## 本脚本只负责：数据同步、筛选/搜索、展开态、复制/清空、开关动画与手势。
##
## 数据源是 GLogger 的内存环形缓冲（真实日志），不读写日志文件、不参与视图状态机。
## 入口：桌面 F12 / Esc、移动端顶部双指下滑（三指会被部分系统截屏手势抢先消费）。
extends Control

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const ModelLib := preload("res://UI/Components/LogConsole/LogConsoleModel.gd")
const EntryRowScene := preload("res://UI/Components/LogConsole/LogEntryRow.tscn")
const Icons := preload("res://UI/Components/LogConsole/LogConsoleIcons.gd")

## 刷新间隔（秒）：日志面板不需要每帧重建列表，0.25s 足够「实时」又不浪费帧预算
const REFRESH_INTERVAL := 0.25
## 面板贴近顶部时的留白
const PANEL_TOP_MARGIN := 24.0
## 面板与屏幕边缘的最小间距
const PANEL_MARGIN := 24.0
## 面板最大宽度（超宽屏不铺满）
const PANEL_MAX_WIDTH := 1500.0
## 面板高度占视口比例与上限
const PANEL_HEIGHT_RATIO := 0.82
const PANEL_MAX_HEIGHT := 850.0
## 窄屏阈值：低于它隐藏「来源」列；再低隐藏「时间」列
const WIDTH_HIDE_SOURCE := 800.0
const WIDTH_HIDE_TIME := 600.0
## 双指下滑手势：起手必须在屏幕上方这段比例内，且两指都要下滑超过这个距离。
## 【为什么不是三指】部分设备的系统三指手势是截屏，会抢先消费事件导致面板打不开。
const GESTURE_TOP_RATIO := 0.24
const GESTURE_MIN_DISTANCE := 85.0
const GESTURE_FINGERS := 2

const LEVEL_NAMES := ["调试", "信息", "警告", "错误"]

@onready var _panel: PanelContainer = %Panel
@onready var _header: PanelContainer = %Header
@onready var _body_panel: PanelContainer = %BodyPanel

@onready var _title_label: Label = %TitleLabel
@onready var _subtitle_label: Label = %SubtitleLabel
@onready var _badge_label: Label = %BadgeLabel
@onready var _status_dot: Control = %StatusDot
@onready var _status_label: Label = %StatusLabel
@onready var _shortcut_label: Label = %ShortcutLabel
@onready var _close_btn: Button = %CloseBtn

@onready var _search: LineEdit = %SearchEdit
@onready var _follow_btn: Button = %FollowBtn
@onready var _pending_label: Label = %PendingLabel
@onready var _filter_buttons: Array[Button] = [%FilterDebug, %FilterInfo, %FilterWarning, %FilterError]

@onready var _header_time: Control = %HC_Time
@onready var _header_source: Control = %HC_Source
@onready var _scroll: ScrollContainer = %Scroll
@onready var _list: VBoxContainer = %List

@onready var _empty: VBoxContainer = %Empty
@onready var _empty_title: Label = %EmptyTitle
@onready var _empty_hint: Label = %EmptyHint
@onready var _reset_btn: Button = %ResetBtn
@onready var _reload_btn: Button = %ReloadBtn

@onready var _result_label: Label = %ResultLabel
@onready var _copy_btn: Button = %CopyBtn
@onready var _clear_btn: Button = %ClearBtn
@onready var _session_label: Label = %SessionLabel

var _model = ModelLib.new()
## 距下次拉取新日志的剩余时间
var _refresh_accum: float = 0.0
## 当前渲染的日志行（供计数与窄屏显隐）
var _rows: Array = []
## 已展开行的键（跨重建保留）
var _expanded_ids: Dictionary = {}
## 「清空」的二次确认态
var _clear_mode: bool = false
var _clear_reset_ms: int = 0
## 主题色缓存（由 apply_theme 刷新）
var _colors: Dictionary = {}
var _panel_width: float = 0.0
## 双指手势状态
var _input_touches: Dictionary = {}
var _gesture_start: Dictionary = {}
var _drag_captured: bool = false
## 打开前的焦点控件，关闭时还回去
var _previous_focus: Control = null
## 设置项 enable_log_console 的运行时镜像；false 时不响应任何入口
var _enabled: bool = true

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS
	# 保持普通输入阶段：debug 快捷键也不能穿透正在录入按键的控件
	process_priority = 100
	z_index = 110
	visible = false
	# 启动时读取设置项初值（Main 会在配置就绪后再同步一次）
	if ServiceHub.config != null and ServiceHub.config.has_key("enable_log_console"):
		_enabled = ServiceHub.config.get_int("enable_log_console", 1) == 1
	_connect_signals()
	_cache_colors()
	apply_theme()
	_load_logs()
	get_viewport().size_changed.connect(_layout_panel)
	_layout_panel.call_deferred()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

func _connect_signals() -> void:
	# 图标在这里注入而不是写进 .tscn：SVG 需要编辑器导入产物，运行时生成则零依赖，
	# 且颜色能跟随主题（按钮的 icon_*_color 会统一染色）
	_close_btn.icon = Icons.get_icon("close")
	_search.right_icon = Icons.get_icon("search")
	_copy_btn.icon = Icons.get_icon("copy")
	_clear_btn.icon = Icons.get_icon("trash")
	_reset_btn.icon = Icons.get_icon("restore")
	_reload_btn.icon = Icons.get_icon("restore")
	_follow_btn.icon = Icons.get_icon("pause")

	_close_btn.pressed.connect(hide_console)
	_search.text_changed.connect(_on_search_changed)
	_follow_btn.pressed.connect(_toggle_follow)
	_copy_btn.pressed.connect(copy_visible_logs)
	_clear_btn.pressed.connect(_on_clear_pressed)
	_reset_btn.pressed.connect(_reset_filters)
	_reload_btn.pressed.connect(_reload_logs)
	for level in range(4):
		_filter_buttons[level].pressed.connect(_on_filter_pressed.bind(level))

# ===== 主题 =====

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

## 调用栈代码块的底色。
##
## 【为什么不能写死深色】原先固定 `Color(0.025,0.035,0.06,0.75)`，在浅色主题下
## 仍是深底，而栈文字用的是浅色模式的深色 `text_secondary` —— 深底压深字，几乎看不清。
## 按外观取色：深色模式比行底再深一档；浅色模式用不透明的浅灰蓝中性底，
## 与深色代码文字形成强对比，同时和白色正文行区分开（代码块语义）。
func _stack_bg() -> Color:
	if ThemeMGR.get_appearance() == "light":
		# 不透明浅底：叠透明度会让它透出行底色，对比度不稳定
		return Color(0.90, 0.93, 0.97, 1.0)
	return Color(0.025, 0.035, 0.06, 0.75)

## 调用栈正文颜色：在对应底色上必须可读。
## 浅色下用更深的 text_primary（栈是代码，宁可对比强一点），深色下用 text_secondary。
func _stack_text_color() -> Color:
	if ThemeMGR.get_appearance() == "light":
		return _colors.text_primary
	return _colors.text_secondary

func _box(color: Color, border: Color = Color.TRANSPARENT, radius: int = 4, shadow: bool = false) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.border_color = border
	box.set_border_width_all(1 if border.a > 0.0 else 0)
	box.set_corner_radius_all(mini(radius, 4))
	if shadow:
		box.shadow_color = Color(0, 0, 0, 0.2 if ThemeMGR.get_appearance() == "light" else 0.45)
		box.shadow_size = 20
		box.shadow_offset = Vector2(0, 6)
	return box

## 主题刷新：只改颜色与样式盒，不动任何布局尺寸
func apply_theme() -> void:
	if not is_node_ready():
		return
	_cache_colors()
	var light := ThemeMGR.get_appearance() == "light"

	var border_col := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	_panel.add_theme_stylebox_override("panel", _box(
		Color(1, 1, 1, 0.86) if light else Color(0.031, 0.035, 0.051, 0.88), border_col, 4, true))
	_header.add_theme_stylebox_override("panel", _box(
		Color(0.05, 0.06, 0.1, 0.04) if light else Color(1, 1, 1, 0.04), Color.TRANSPARENT, 0))
	_body_panel.add_theme_stylebox_override("panel", _box(
		Color(1, 1, 1, 0.48) if light else Color(0.031, 0.035, 0.051, 0.46), border_col, 4))

	var dim_color: Color = _colors.text_dim
	_title_label.add_theme_color_override("font_color", _colors.text_primary)
	_subtitle_label.add_theme_color_override("font_color", dim_color)
	_badge_label.add_theme_color_override("font_color",
		_colors.primary_dark if light else _colors.primary_light)
	_badge_label.add_theme_stylebox_override("normal",
		_box(_tint(_colors.primary, 0.14), _tint(_colors.primary, 0.35), 4))
	_status_label.add_theme_color_override("font_color", _colors.text_secondary)
	_shortcut_label.add_theme_color_override("font_color", dim_color)
	_shortcut_label.add_theme_stylebox_override("normal",
		_box(Color(1, 1, 1, 0.08) if not light else Color(1, 1, 1, 0.42), border_col, 4))
	_session_label.add_theme_color_override("font_color", dim_color)
	_result_label.add_theme_color_override("font_color", _colors.text_secondary)
	_empty_title.add_theme_color_override("font_color", _colors.text_secondary)
	_empty_hint.add_theme_color_override("font_color", dim_color)
	_pending_label.add_theme_color_override("font_color", _colors.warning)

	# 状态点：绿=跟随中，黄=已暂停
	var dot_color: Color = _colors.success if _model.following else _colors.warning
	_status_dot.draw.connect(func() -> void:
		_status_dot.draw_circle(_status_dot.size * 0.5, 3.0, dot_color), CONNECT_ONE_SHOT)
	_status_dot.queue_redraw()

	# 筛选按钮：文字与描边用当前外观的语义色；浅色下底色更淡，否则整排糊成色块
	for level in range(4):
		var btn: Button = _filter_buttons[level]
		var tone: Color = _level_color(level)
		for slot in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			btn.add_theme_color_override(slot, tone)
		for state in ["normal", "hover", "pressed", "hover_pressed"]:
			var active: bool = state in ["pressed", "hover_pressed"]
			var alpha: float = (0.16 if active else 0.05) if not light else (0.22 if active else 0.0)
			var border_alpha: float = 0.70 if active else 0.28
			btn.add_theme_stylebox_override(state,
				_box(_tint(tone, alpha), _tint(tone, border_alpha), 4))
	_apply_log_console_fonts_and_inputs(light)
	_refresh_counts()
	_rebuild_list()

## 字体与输入/按钮玻璃样式：统一日志面板的尺寸与层级
func _apply_log_console_fonts_and_inputs(light: bool) -> void:
	GlassStyle.apply_font(_title_label, "title", 20)
	GlassStyle.apply_font(_subtitle_label, "regular", 14)
	GlassStyle.apply_font(_badge_label, "label", 12)
	GlassStyle.apply_font(_status_label, "medium", 15)
	GlassStyle.apply_font(_shortcut_label, "label", 13)
	GlassStyle.apply_font(_session_label, "regular", 13)
	GlassStyle.apply_font(_result_label, "regular", 15)
	GlassStyle.apply_font(_pending_label, "medium", 14)
	GlassStyle.apply_font(_empty_title, "medium", 18)
	GlassStyle.apply_font(_empty_hint, "regular", 14)
	GlassStyle.apply_font(_search, "medium", 16)
	GlassStyle.apply_font(_follow_btn, "medium", 15)
	for btn in _filter_buttons:
		GlassStyle.apply_font(btn, "medium", 14)
	for btn in [_close_btn, _follow_btn, _reset_btn, _reload_btn, _copy_btn, _clear_btn]:
		GlassStyle.apply_ghost_button(btn)
		GlassStyle.apply_font(btn, "medium", 15)
	# 搜索框毛玻璃样式
	_search.add_theme_stylebox_override("normal", _input_box(light, false))
	_search.add_theme_stylebox_override("focus", _input_box(light, true))
	_search.add_theme_stylebox_override("read_only", _input_box(light, false))
	_search.add_theme_color_override("font_color", GlassStyle.text_primary())
	_search.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	_search.add_theme_color_override("caret_color", GlassStyle.accent_text("violet"))
	_search.add_theme_color_override("selection_color", Color(GlassStyle.accent_fill("violet"), 0.28))

func _input_box(_light: bool, focused: bool) -> StyleBoxFlat:
	return GlassStyle.input_box("focus" if focused else "normal", 4.0, 10.0, 10.0, 6.0)

# ===== 数据 =====

## 首次载入 / 手动刷新：把当前缓冲全量对齐到列表
func _load_logs() -> void:
	_model.sync()
	_refresh_counts()
	_rebuild_list()

## 重新拉取一次缓冲（清空后或点「重新载入」）
func _reload_logs() -> void:
	_expanded_ids.clear()
	_model.request_full_resync()
	_load_logs()
	_show_toast("已重新载入实时日志")

func _refresh_counts() -> void:
	if not is_node_ready():
		return
	for level in range(4):
		_filter_buttons[level].text = "%s  %d" % [LEVEL_NAMES[level], _model.level_count(level)]
	# 筛选后的条数复用列表已算过的那次结果，避免又深拷贝一遍全部条目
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
	_session_label.text = "%s · 本会话实时缓冲 · 清空不影响磁盘日志文件" % Time.get_date_string_from_system()

func _on_filter_pressed(level: int) -> void:
	_model.enabled_levels[level] = _filter_buttons[level].button_pressed
	_rebuild_list()

func _on_search_changed(text: String) -> void:
	_model.search_text = text
	_rebuild_list()

## 全量重建列表（筛选/搜索/主题变更时用）。
## 【注意】不要用它做「新日志到达」的刷新：重建会销毁所有行，
## 正在展开的行会被打断（用户点了展开又立刻被重建，看起来像「点了没反应」）。
## 新日志走 `_append_new_rows()` 增量追加。
func _rebuild_list() -> void:
	if not is_node_ready():
		return
	var old_scroll := _scroll.scroll_vertical
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_rows.clear()

	var filtered: Array[Dictionary] = _model.filtered_entries()
	for entry in filtered:
		_rows.append(_create_row(entry))

	_finish_list_update(filtered.is_empty())
	_scroll.set_deferred("scroll_vertical",
		maxi(0, int(_scroll.get_v_scroll_bar().max_value)) if _model.following else old_scroll)

## 增量追加：只把新出现的条目补到列表末尾，已有的行原地不动。
## 这样展开状态、滚动位置、正在阅读的行都不会被刷新打断。
func _append_new_rows() -> void:
	if not is_node_ready():
		return
	var filtered: Array[Dictionary] = _model.filtered_entries()
	# 现有行的键序列；新列表如果以它开头，就只需追加尾部
	var existing_keys := PackedStringArray()
	for row in _rows:
		existing_keys.append(_row_key(row.entry))

	var same_prefix := filtered.size() >= existing_keys.size()
	if same_prefix:
		for i in range(existing_keys.size()):
			if _row_key(filtered[i]) != existing_keys[i]:
				same_prefix = false
				break

	if not same_prefix:
		# 顺序变了（例如环形缓冲淘汰了最旧的），退回全量重建
		_rebuild_list()
		return

	for i in range(existing_keys.size(), filtered.size()):
		_rows.append(_create_row(filtered[i]))

	_finish_list_update(filtered.is_empty())
	if _model.following:
		_scroll.set_deferred("scroll_vertical", int(_scroll.get_v_scroll_bar().max_value))

## 行的稳定标识（时间+正文）：用于判断是不是同一行
func _row_key(entry: Dictionary) -> String:
	return "%s|%s" % [entry.get("time", ""), entry.get("message", "")]

## 创建一行并接入信号与主题
func _create_row(entry: Dictionary) -> Control:
	var row := EntryRowScene.instantiate()
	row.entry = entry
	row.level = int(entry.get("level", 0))
	row.accent_color = _level_color(row.level)
	var key := _row_key(entry)
	row.expanded = bool(_expanded_ids.get(key, false))
	row.expansion_changed.connect(_on_row_expansion.bind(row, key))
	row.copy_requested.connect(_copy_entry)
	_list.add_child(row)
	row.set_column_visibility(_panel_width >= WIDTH_HIDE_TIME, _panel_width >= WIDTH_HIDE_SOURCE)
	var light := ThemeMGR.get_appearance() == "light"
	row.apply_theme_colors(_colors.text_primary, _colors.text_secondary,
		Color(1, 1, 1, 0.34) if light else Color(1, 1, 1, 0.045),
		_stack_bg(), _stack_text_color())
	return row

## 列表更新后的公共收尾：空状态、计数、空态文案
func _finish_list_update(is_empty: bool) -> void:
	_list.visible = not is_empty
	_empty.visible = is_empty
	# 空状态两种成因分开说：被筛选/搜索滤掉（可重置）与日志真的被清空（可重新载入）
	var cleared: bool = _model.entries.is_empty()
	if cleared:
		_empty_title.text = "日志已清空"
		_empty_hint.text = "新的日志将在这里实时显示"
	else:
		_empty_title.text = "没有符合条件的日志"
		_empty_hint.text = "试试调整日志等级或更换搜索关键词"
	_reload_btn.visible = cleared
	_reset_btn.visible = not cleared
	# 计数必须在列表更新之后刷：_refresh_counts 依赖 _rows
	_refresh_counts()

func _on_row_expansion(row: Variant, key: String) -> void:
	_expanded_ids[key] = row.expanded
	# 展开后主动滚进可视区：详情很长时，玩家会以为点了没反应
	if row.expanded:
		_scroll_row_into_view.call_deferred(row)

func _scroll_row_into_view(row: Control) -> void:
	if not is_instance_valid(row) or not row.is_inside_tree():
		return
	await get_tree().process_frame
	if not is_instance_valid(row) or not row.is_inside_tree():
		return
	var bar: VScrollBar = _scroll.get_v_scroll_bar()
	var row_top := row.position.y
	var row_bottom := row_top + row.size.y
	var view_top := float(_scroll.scroll_vertical)
	var view_bottom := view_top + _scroll.size.y
	if row_top >= view_top and row_bottom <= view_bottom:
		return
	var target: float = row_top if row_top < view_top else row_bottom - _scroll.size.y
	bar.value = clampf(target, 0.0, maxf(0.0, bar.max_value - bar.page))

# ===== 操作 =====

func _reset_filters() -> void:
	_search.text = ""
	_model.search_text = ""
	for level in range(4):
		_model.enabled_levels[level] = true
		_filter_buttons[level].button_pressed = true
	_rebuild_list()

func _toggle_follow() -> void:
	_model.following = not _model.following
	_model.paused_count = 0
	_follow_btn.text = "实时跟随" if _model.following else "已暂停滚动"
	_follow_btn.icon = Icons.get_icon("pause" if _model.following else "play")
	_status_label.text = "会话进行中" if _model.following else "滚动已暂停"
	_pending_label.text = ""
	if _model.following:
		_scroll.scroll_vertical = int(_scroll.get_v_scroll_bar().max_value)
	# 状态点颜色跟随「是否在跟随」，由 apply_theme 统一刷
	apply_theme()

func copy_visible_logs() -> void:
	DisplayServer.clipboard_set(_model.export_filtered())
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
	_reset_clear_mode()
	_model.clear()
	_expanded_ids.clear()
	_rebuild_list()
	_show_toast("已清空面板历史（磁盘日志文件未受影响）")

func _reset_clear_mode() -> void:
	_clear_mode = false
	_clear_btn.text = "清空日志"
	_clear_btn.add_theme_color_override("font_color", _colors.text_secondary)

func _show_toast(text: String) -> void:
	_result_label.text = text
	_result_label.add_theme_color_override("font_color", _colors.success)
	_clear_reset_ms = Time.get_ticks_msec() + 2600 if not _clear_mode else _clear_reset_ms

func _process(delta: float) -> void:
	if not visible:
		return
	if _clear_reset_ms > 0 and Time.get_ticks_msec() > _clear_reset_ms:
		if _clear_mode:
			_reset_clear_mode()
		_clear_reset_ms = 0
		_refresh_counts()
		_result_label.add_theme_color_override("font_color", _colors.text_secondary)
	# 只拉新增：每次同步都是增量合并，列表按需重建
	_refresh_accum += delta
	if _refresh_accum < REFRESH_INTERVAL:
		return
	_refresh_accum = 0.0
	if not _model.sync():
		return
	if _model.following:
		# 增量追加而不是全量重建：重建会销毁正在展开的行，
		# 表现为「点了展开又立刻弹回去 / 点了收不起来」。
		_append_new_rows()
	else:
		# 暂停跟随时不动列表（会打断阅读），只提示有新日志
		_refresh_counts()
		_pending_label.text = "+%d 条新日志 · 点击「实时跟随」查看" % _model.paused_count

# ===== 开关与布局 =====

func _input(event: InputEvent) -> void:
	# 设置里关闭面板后，快捷键与手势一律不响应
	if not _enabled:
		return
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
			# 面板已打开时只把触摸交给面板内的控件，不再识别开启手势
			if not visible and touch.position.y <= get_viewport_rect().size.y * GESTURE_TOP_RATIO:
				_input_touches[touch.index] = touch.position
				_gesture_start[touch.index] = touch.position
		else:
			_input_touches.erase(touch.index)
			_gesture_start.erase(touch.index)
		if not visible and _input_touches.size() == GESTURE_FINGERS:
			_drag_captured = true
	if not visible and _drag_captured and event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		# 只认已经从顶部起手的手指；后续移动可以滑出顶部区域
		if _gesture_start.has(drag.index):
			_input_touches[drag.index] = drag.position
		if _input_touches.size() == GESTURE_FINGERS:
			var downward := 0
			for index in _input_touches:
				var start: Vector2 = _gesture_start.get(index, Vector2.ZERO)
				if (_input_touches[index] as Vector2).y - start.y > GESTURE_MIN_DISTANCE:
					downward += 1
			if downward == GESTURE_FINGERS:
				show_console()
				_drag_captured = false
				_input_touches.clear()
				_gesture_start.clear()
	if _input_touches.is_empty():
		_drag_captured = false

## 设置项的运行时开关：关闭后收起面板、清掉手势状态，且不再响应 F12 / 双指下滑。
func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	if not enabled:
		_input_touches.clear()
		_gesture_start.clear()
		_drag_captured = false
		if visible:
			hide_console()

func toggle_console() -> void:
	if not _enabled:
		return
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
	# 先按当前视口摆好位置再入动画，否则首帧会从旧尺寸的旧坐标滑入
	_layout_panel()
	_panel.position.y = -_panel.size.y - 20
	_panel.modulate.a = 0.0
	AniMGR.animate_position(_panel, Vector2(_panel.position.x, PANEL_TOP_MARGIN), 0.32, "log_console_drawer")
	AniMGR.animate_fade_in(_panel, 0.22, "log_console_fade")
	if FocusMGR and FocusMGR.is_keyboard_mode():
		_search.grab_focus.call_deferred()

func hide_console() -> void:
	visible = false
	# 关掉时把抽屉移出可视区，下次展开不需要先闪一帧旧位置
	_panel.position.y = -_panel.size.y - 20
	_panel.modulate.a = 1.0
	if _previous_focus and is_instance_valid(_previous_focus):
		_previous_focus.grab_focus()

## 面板尺寸与窄屏列显隐。尺寸仍由代码算（要随视口变化），布局细节都在场景里。
func _layout_panel() -> void:
	if not is_node_ready():
		return
	var viewport_size := get_viewport_rect().size
	_panel_width = clampf(viewport_size.x - PANEL_MARGIN * 2.0, 0.0, PANEL_MAX_WIDTH)
	var panel_height := minf(viewport_size.y * PANEL_HEIGHT_RATIO, PANEL_MAX_HEIGHT)
	_panel.size = Vector2(_panel_width, panel_height)
	_panel.position = Vector2((viewport_size.x - _panel_width) * 0.5, PANEL_TOP_MARGIN)

	var narrow := _panel_width < WIDTH_HIDE_SOURCE
	var show_time := _panel_width >= WIDTH_HIDE_TIME
	_status_label.visible = not narrow
	_session_label.visible = _panel_width >= 600.0
	# 表头与行用同一套规则显隐，列宽才能继续一一对应
	_header_source.visible = not narrow
	_header_time.visible = show_time
	for row in _rows:
		if is_instance_valid(row):
			row.set_column_visibility(show_time, not narrow)
			# 宽度变了，正文是否被省略号截断也可能变，需要重算「能不能展开」
			row.refresh_truncation()
