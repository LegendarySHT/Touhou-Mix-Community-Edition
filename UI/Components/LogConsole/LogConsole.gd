## 全局实时日志抽屉。
##
## 界面结构在 LogConsole.tscn 里（可直接在编辑器里改布局、字号、间距、配色），
## 本脚本只负责：数据同步、筛选/搜索、展开态、复制/清空、开关动画、面板拖动/缩放与手势。
##
## 数据源是 GLogger 的内存环形缓冲（真实日志），不读写日志文件、不参与视图状态机。
## 入口：桌面 F12 / Esc、移动端顶部双指下滑（三指会被部分系统截屏手势抢先消费）。
extends Control

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const ModelLib := preload("res://UI/Components/LogConsole/LogConsoleModel.gd")
const EntryRowScene := preload("res://UI/Components/LogConsole/LogEntryRow.tscn")
const Icons := preload("res://UI/Components/LogConsole/LogConsoleIcons.gd")
const VirtualListLib := preload("res://UI/Components/LogConsole/LogConsoleVirtualList.gd")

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
## 拖动缩放时的最小面板尺寸
const MIN_PANEL_WIDTH := 480.0
const MIN_PANEL_HEIGHT := 400.0
## 面板被拖出屏幕时至少留在视口内的边缘宽度/高度
const PANEL_KEEP_VISIBLE_X := 80.0
const PANEL_KEEP_VISIBLE_Y := 60.0
## 右下角缩放手柄尺寸与相对面板右下角的偏移（压在面板外角上）
const GRIP_SIZE := 56.0
const GRIP_OFFSET := Vector2(36.0, 40.0)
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
@onready var _grip: Button = %Grip

@onready var _search: LineEdit = %SearchEdit
@onready var _follow_btn: Button = %FollowBtn
@onready var _pending_label: Label = %PendingLabel
@onready var _filter_buttons: Array[Button] = [%FilterDebug, %FilterInfo, %FilterWarning, %FilterError]

@onready var _header_time: Control = %HC_Time
@onready var _header_source: Control = %HC_Source
@onready var _scroll: ScrollContainer = %Scroll
@onready var _list: Control = %List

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
## 日志列表的池化虚拟列表（只绑定视窗内的行）
var _vlist = null
## 距下次拉取新日志的剩余时间
var _refresh_accum: float = 0.0
## 当前显示的日志条目（筛选/搜索后的结果）
var _rows: Array = []
## 与 _rows 一一对应的稳定键（时间+正文）
var _row_keys: PackedStringArray = PackedStringArray()
## 已展开行的键（跨重建保留）
var _expanded_ids: Dictionary = {}
## 展开行高度缓存（键 → 高度，筛选/重绑后沿用）
var _row_height_cache: Dictionary = {}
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
## 面板拖动 / 缩放手柄状态
var _panel_moved: bool = false
var _want_size: Vector2 = Vector2.ZERO
var _drag_panel: bool = false
var _drag_touch: bool = false
var _drag_pending: bool = false
var _panel_anchor: Vector2 = Vector2.ZERO
var _resizing: bool = false
var _resize_pending: bool = false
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
	# 计数、会话、提示与筛选按钮文本由 I18n 预翻译，关闭自动翻译避免二次翻译
	for node in [%PendingLabel, %FilterDebug, %FilterInfo, %FilterWarning, %FilterError, %ResultLabel, %SessionLabel]:
		(node as Control).auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	_connect_signals()
	_setup_virtual_list()
	_cache_colors()
	apply_theme()
	_load_logs()
	get_viewport().size_changed.connect(_layout_panel)
	_layout_panel.call_deferred()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)

func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	if _vlist != null:
		_vlist.release()
		_vlist = null
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


## 语言切换：重算计数、会话信息、待查看提示与空态文案
func _on_language_changed(_language_index: int) -> void:
	if not is_node_ready() or not is_inside_tree():
		return
	_rebuild_list()
	if not _model.following and _model.paused_count > 0:
		_pending_label.text = I18n.fmt("+%d 条新日志 · 点击「实时跟随」查看", [_model.paused_count])

func _connect_signals() -> void:
	# 图标在这里注入而不是写进 .tscn：SVG 需要编辑器导入产物，运行时生成则零依赖，
	# 且颜色能跟随主题（按钮的 icon_*_color 会统一染色）
	_search.right_icon = Icons.get_icon("search")
	_copy_btn.icon = Icons.get_icon("copy")
	_clear_btn.icon = Icons.get_icon("trash")
	_reset_btn.icon = Icons.get_icon("restore")
	_reload_btn.icon = Icons.get_icon("restore")
	_follow_btn.icon = Icons.get_icon("pause")

	_close_btn.pressed.connect(hide_console)
	_header.gui_input.connect(_on_header_input)
	_grip.gui_input.connect(_on_grip_input)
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
	for btn in [_reset_btn, _reload_btn, _copy_btn, _clear_btn]:
		GlassStyle.apply_ghost_button(btn)
		GlassStyle.apply_font(btn, "medium", 15)
	# 缩放手柄无底板，只随主题改文字色
	GlassStyle.apply_font(_grip, "medium", 20)
	_grip.add_theme_color_override("font_color", _colors.text_dim)
	_grip.add_theme_color_override("font_hover_color", _colors.text_primary)
	_grip.add_theme_color_override("font_pressed_color", _colors.text_primary)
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
	_row_height_cache.clear()
	_model.request_full_resync()
	_load_logs()
	_show_toast("已重新载入实时日志")

func _refresh_counts() -> void:
	if not is_node_ready():
		return
	for level in range(4):
		_filter_buttons[level].text = I18n.fmt("%s  %d", [I18n.t(LEVEL_NAMES[level]), _model.level_count(level)])
	# 筛选后的条数复用列表已算过的那次结果，避免又深拷贝一遍全部条目
	var shown: int = _rows.size()
	var total: int = _model.entries.size()
	if shown == total:
		_result_label.text = I18n.fmt("%d 条日志  ·  %d 个警告  ·  %d 个错误", [
			total, _model.level_count(2), _model.level_count(3)])
	else:
		_result_label.text = I18n.fmt("显示 %d / %d 条  ·  %d 个警告  ·  %d 个错误", [
			shown, total, _model.level_count(2), _model.level_count(3)])
	_copy_btn.disabled = total == 0
	_clear_btn.disabled = total == 0
	_session_label.text = I18n.fmt("%s · 本会话实时缓冲 · 清空不影响磁盘日志文件", [Time.get_date_string_from_system()])

func _on_filter_pressed(level: int) -> void:
	_model.enabled_levels[level] = _filter_buttons[level].button_pressed
	_rebuild_list()

func _on_search_changed(text: String) -> void:
	_model.search_text = text
	_rebuild_list()

## 全量刷新列表数据（筛选/搜索/主题变更时用）。
## 虚拟列表只重绑视窗内的池项，不再实例化/销毁整批行节点。
func _rebuild_list() -> void:
	if not is_node_ready():
		return
	var old_scroll := _scroll.scroll_vertical
	var filtered: Array[Dictionary] = _model.filtered_entries()
	_set_rows_data(filtered)
	_finish_list_update(filtered.is_empty())
	if filtered.is_empty():
		return
	if _model.following:
		_scroll_to_bottom()
	else:
		_scroll.set_deferred("scroll_vertical", maxi(0, old_scroll))

## 跟随模式滚到底部：等容器布局与基准行高就绪后再按真实最大滚动距离定位
func _scroll_to_bottom() -> void:
	if _vlist == null:
		return
	if _vlist.base_height > 0.0 and _scroll.size.y > 0.0:
		_scroll.scroll_vertical = int(ceil(_vlist.max_scroll()))
	await get_tree().process_frame
	if not is_inside_tree() or not _model.following or _vlist == null:
		return
	_scroll.scroll_vertical = int(ceil(_vlist.max_scroll()))
	_vlist.sync(false)

## 把筛选结果写进虚拟列表数据（不碰滚动位置，归位由调用方决定）
func _set_rows_data(filtered: Array[Dictionary]) -> void:
	_rows.clear()
	_row_keys.clear()
	for entry in filtered:
		_rows.append(entry)
		_row_keys.append(_row_key(entry))
	if _vlist == null:
		return
	var heights := PackedFloat32Array()
	heights.resize(_rows.size())
	for i in _rows.size():
		heights[i] = float(_row_height_cache.get(_row_keys[i], 0.0))
	_vlist.set_rows(heights, false)

## 增量追加：只把新出现的条目补到数据末尾，已绑定的池项原地不动。
## 这样展开状态、滚动位置、正在阅读的行都不会被刷新打断。
func _append_new_rows() -> void:
	if not is_node_ready():
		return
	var filtered: Array[Dictionary] = _model.filtered_entries()
	var old_count := _row_keys.size()
	# 新列表如果以现有键序列开头，就只需追加尾部
	var same_prefix := filtered.size() >= old_count
	if same_prefix:
		for i in range(old_count):
			if _row_key(filtered[i]) != _row_keys[i]:
				same_prefix = false
				break
	if not same_prefix:
		# 顺序变了（例如环形缓冲淘汰了最旧的），退回整体刷新
		_rebuild_list()
		return
	for i in range(old_count, filtered.size()):
		_rows.append(filtered[i])
		_row_keys.append(_row_key(filtered[i]))
	var added := PackedFloat32Array()
	added.resize(_rows.size() - old_count)
	for i in range(old_count, _rows.size()):
		added[i - old_count] = float(_row_height_cache.get(_row_keys[i], 0.0))
	if _vlist != null:
		_vlist.append_rows(_rows.size(), added)
	_finish_list_update(_rows.is_empty())
	if _model.following:
		_scroll_to_bottom()

## 行的稳定标识（时间+正文）：用于判断是不是同一行
func _row_key(entry: Dictionary) -> String:
	return "%s|%s" % [entry.get("time", ""), entry.get("message", "")]

## 初始化虚拟列表（池项首次创建时连信号；换绑时填数据与主题）
func _setup_virtual_list() -> void:
	if _vlist != null:
		return
	_vlist = VirtualListLib.new()
	_vlist.row_gap = 4.0
	_vlist.on_row_ready = _on_row_ready
	_vlist.on_row_bind = _on_row_bind
	_vlist.setup(_scroll, _list, EntryRowScene)

## 池项首次创建：信号只连一次，回调里按 row_index / 当前数据取值
func _on_row_ready(row: Variant) -> void:
	row.expansion_changed.connect(_on_row_expansion.bind(row))
	row.copy_requested.connect(_copy_entry)
	row.height_changed.connect(_on_row_height_changed.bind(row))

## 池项换绑到数据索引：填日志数据、展开态与主题色
func _on_row_bind(row: Variant, idx: int) -> void:
	if idx < 0 or idx >= _rows.size():
		return
	var entry: Dictionary = _rows[idx]
	var level := int(entry.get("level", 0))
	row.bind_entry(entry, level, _level_color(level),
		bool(_expanded_ids.get(_row_keys[idx], false)))
	row.set_column_visibility(_panel_width >= WIDTH_HIDE_TIME, _panel_width >= WIDTH_HIDE_SOURCE)
	_apply_row_theme(row)

## 行主题色（池项换绑时重刷，避免沿用旧等级/旧主题的颜色）
func _apply_row_theme(row: Variant) -> void:
	var light := ThemeMGR.get_appearance() == "light"
	row.apply_theme_colors(_colors.text_primary, _colors.text_secondary,
		Color(1, 1, 1, 0.34) if light else Color(1, 1, 1, 0.045),
		_stack_bg(), _stack_text_color())

## 行高变化（展开/收起/宽度变化）：写回虚拟列表，让后续行跟着重排
func _on_row_height_changed(row: Variant) -> void:
	if _vlist == null or not is_instance_valid(row):
		return
	var idx := _row_index_of(row)
	if idx < 0 or idx >= _row_keys.size():
		return
	var h := float(row.measured_height())
	if h <= 1.0:
		return
	_row_height_cache[_row_keys[idx]] = h
	_vlist.set_row_height(idx, h)

## 池项当前绑定的数据索引（未绑定时为 -1）
func _row_index_of(row: Variant) -> int:
	if not is_instance_valid(row):
		return -1
	return int(row.get_meta(&"row_index", -1))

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

func _on_row_expansion(row: Variant) -> void:
	var idx := _row_index_of(row)
	if idx < 0 or idx >= _row_keys.size():
		return
	_expanded_ids[_row_keys[idx]] = row.expanded
	# 展开后主动滚进可视区：详情很长时，玩家会以为点了没反应
	if row.expanded:
		_scroll_row_into_view.call_deferred(row)

## 展开行滚进视窗：等一帧让展开后的高度先上报到虚拟列表，再按新偏移定位
func _scroll_row_into_view(row: Variant) -> void:
	if not is_instance_valid(row) or not row.is_inside_tree():
		return
	# 先记下展开行的索引：等帧期间池项可能被换绑
	var idx := _row_index_of(row)
	if idx < 0:
		return
	await get_tree().process_frame
	if not is_inside_tree() or _vlist == null or idx >= _vlist.total:
		return
	_vlist.scroll_index_into_view(idx)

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
	_follow_btn.text = "实时跟随" if _model.following else "暂停滚动"
	_follow_btn.icon = Icons.get_icon("pause" if _model.following else "play")
	_status_label.text = "会话进行中" if _model.following else "滚动已暂停"
	_pending_label.text = ""
	if _model.following and _vlist != null:
		_scroll_to_bottom()
	# 状态点颜色跟随「是否在跟随」，由 apply_theme 统一刷
	apply_theme()

func copy_visible_logs() -> void:
	DisplayServer.clipboard_set(_model.export_filtered())
	_show_toast("已复制当前筛选结果 · 共 %d 条", [_model.filtered_entries().size()])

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
	_row_height_cache.clear()
	_rebuild_list()
	_show_toast("已清空面板历史（磁盘日志文件未受影响）")

func _reset_clear_mode() -> void:
	_clear_mode = false
	_clear_btn.text = "清空日志"
	_clear_btn.add_theme_color_override("font_color", _colors.text_secondary)

func _show_toast(template: String, args: Array = []) -> void:
	_result_label.text = I18n.fmt(template, args)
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
		_pending_label.text = I18n.fmt("+%d 条新日志 · 点击「实时跟随」查看", [_model.paused_count])

# ===== 开关与布局 =====

func _input(event: InputEvent) -> void:
	# 设置里关闭面板后，快捷键与手势一律不响应
	if not _enabled:
		return
	if _resizing:
		_resize_event(event)
		return
	if _drag_panel:
		_panel_drag_event(event)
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
		_drag_panel = false
		_resizing = false
		_drag_pending = false
		_resize_pending = false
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
	if _vlist != null:
		# 显示后容器要过一帧才完成布局，届时再按真实视窗绑定行
		_vlist.call_deferred(&"sync", false)
	if _panel_moved:
		# 玩家拖动/缩放过：保留原位置与尺寸，直接淡入
		_panel.modulate.a = 0.0
		AniMGR.animate_fade_in(_panel, 0.22, "log_console_fade")
	else:
		_panel.position.y = -_panel.size.y - 20
		_update_grip()
		# 滑入期间手柄不跟手：先隐藏，入场结束再显示
		_grip.visible = false
		_panel.modulate.a = 0.0
		var tween: Tween = AniMGR.animate_position(_panel,
			Vector2(_panel.position.x, PANEL_TOP_MARGIN), 0.32, "log_console_drawer")
		if tween != null:
			tween.finished.connect(_on_drawer_shown)
		else:
			_on_drawer_shown()
		AniMGR.animate_fade_in(_panel, 0.22, "log_console_fade")
	if FocusMGR and FocusMGR.is_keyboard_mode():
		_search.grab_focus.call_deferred()

func _on_drawer_shown() -> void:
	if visible:
		_grip.visible = true
		_update_grip()

func hide_console() -> void:
	visible = false
	_drag_panel = false
	_resizing = false
	_drag_pending = false
	_resize_pending = false
	_grip.visible = true
	# 未手动移动过时把抽屉移出可视区，下次展开不需要先闪一帧旧位置
	if not _panel_moved:
		_panel.position.y = -_panel.size.y - 20
	_panel.modulate.a = 1.0
	if _previous_focus and is_instance_valid(_previous_focus):
		_previous_focus.grab_focus()

## 面板尺寸、位置与窄屏列显隐。
## 没被拖动/缩放过时按视口居中并随视口自适应；动过后保留自定义位置与尺寸并夹在视口内。
func _layout_panel() -> void:
	if not is_node_ready():
		return
	var viewport_size := get_viewport_rect().size
	var max_w := maxf(1.0, viewport_size.x - PANEL_MARGIN * 2.0)
	var max_h := maxf(1.0, viewport_size.y - PANEL_MARGIN * 2.0)
	# 面板自身内容（工具栏/表头等）也有最小尺寸，下限取两者较大值
	var content_min := _panel.get_combined_minimum_size()
	var min_w := minf(maxf(MIN_PANEL_WIDTH, content_min.x), max_w)
	var min_h := minf(maxf(MIN_PANEL_HEIGHT, content_min.y), max_h)
	var target_size := _default_panel_size(viewport_size)
	if _want_size.x > 0.0 or _want_size.y > 0.0:
		target_size = _want_size
	target_size.x = clampf(target_size.x, min_w, max_w)
	target_size.y = clampf(target_size.y, min_h, max_h)
	_panel.size = target_size
	if _panel_moved:
		_clamp_panel()
	else:
		_panel.position = Vector2((viewport_size.x - _panel.size.x) * 0.5, PANEL_TOP_MARGIN)
	_update_grip()
	_apply_column_layout(true)
	if _vlist != null:
		_vlist.sync(false)

## 默认自适应尺寸（未手动调整过时随视口变化）
func _default_panel_size(viewport_size: Vector2) -> Vector2:
	var w := clampf(viewport_size.x - PANEL_MARGIN * 2.0, 0.0, PANEL_MAX_WIDTH)
	var h := minf(viewport_size.y * PANEL_HEIGHT_RATIO, PANEL_MAX_HEIGHT)
	return Vector2(w, h)

## 把面板夹回视口：允许拖出屏幕，但必须保留一段能抓回来的区域
func _clamp_panel() -> void:
	var viewport_size := get_viewport_rect().size
	var keep_x := minf(PANEL_KEEP_VISIBLE_X, _panel.size.x)
	var keep_y := minf(PANEL_KEEP_VISIBLE_Y, _panel.size.y)
	_panel.position.x = clampf(_panel.position.x,
		keep_x - _panel.size.x,
		maxf(keep_x - _panel.size.x, viewport_size.x - keep_x))
	_panel.position.y = clampf(_panel.position.y, 0.0,
		maxf(0.0, viewport_size.y - keep_y))

## 手柄贴在面板右下角（位于面板外，不受 PanelContainer 的 clip_contents 裁剪）
func _update_grip() -> void:
	_grip.position = _panel.position + _panel.size - GRIP_OFFSET
	_grip.size = Vector2(GRIP_SIZE, GRIP_SIZE)

## 按面板宽度更新窄屏列显隐（表头与行同一套规则，列宽才能一一对应）
func _apply_column_layout(refresh_truncation: bool) -> void:
	_panel_width = _panel.size.x
	var narrow := _panel_width < WIDTH_HIDE_SOURCE
	var show_time := _panel_width >= WIDTH_HIDE_TIME
	_status_label.visible = not narrow
	_session_label.visible = _panel_width >= 600.0
	_header_source.visible = not narrow
	_header_time.visible = show_time
	if _vlist == null:
		return
	for row in _vlist.bound_nodes():
		if not is_instance_valid(row):
			continue
		row.set_column_visibility(show_time, not narrow)
		# 宽度变了，正文是否被省略号截断、展开行高度都可能变，需要重算
		if refresh_truncation:
			row.refresh_truncation()

# ===== 面板拖动与缩放 =====

## 标题栏按下：只记录状态，位移在 _input 里按「首次移动当基准」做增量，
## 避免混用 _gui_input 的局部坐标与 _input 的视口坐标
func _on_header_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			_begin_panel_drag(false)
		accept_event()
	elif event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_begin_panel_drag(true)
		accept_event()

## 开始拖动标题栏：若还在入场滑动动画里，先停掉位移 tween 并恢复手柄显示
func _begin_panel_drag(touch: bool) -> void:
	AniMGR.stop_tween("log_console_drawer")
	_grip.visible = true
	_update_grip()
	_drag_panel = true
	_drag_touch = touch
	_drag_pending = true

func _on_grip_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			_resizing = true
			_drag_touch = false
			_resize_pending = true
		accept_event()
	elif event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_resizing = true
			_drag_touch = true
			_resize_pending = true
		accept_event()

func _panel_drag_event(event: InputEvent) -> void:
	if event is InputEventMouseMotion and not _drag_touch:
		_panel_move_to((event as InputEventMouseMotion).position)
	elif event is InputEventScreenDrag and _drag_touch:
		_panel_move_to((event as InputEventScreenDrag).position)
	elif event is InputEventMouseButton:
		# 松手不看来源：真机同时有触摸与模拟鼠标两路事件，任一路抬起都结束拖动
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
			_drag_panel = false
			_drag_pending = false
	elif event is InputEventScreenTouch:
		if not (event as InputEventScreenTouch).pressed:
			_drag_panel = false
			_drag_pending = false

func _panel_move_to(pos: Vector2) -> void:
	if _drag_pending:
		_drag_pending = false
		_panel_anchor = pos
		return
	if pos == _panel_anchor:
		return
	_panel.position += pos - _panel_anchor
	_panel_anchor = pos
	_panel_moved = true
	_clamp_panel()
	_update_grip()

func _resize_event(event: InputEvent) -> void:
	if event is InputEventMouseMotion and not _drag_touch:
		_resize_to((event as InputEventMouseMotion).position)
	elif event is InputEventScreenDrag and _drag_touch:
		_resize_to((event as InputEventScreenDrag).position)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
			_resizing = false
			_resize_pending = false
			_apply_column_layout(true)
	elif event is InputEventScreenTouch:
		if not (event as InputEventScreenTouch).pressed:
			_resizing = false
			_resize_pending = false
			_apply_column_layout(true)

func _resize_to(pos: Vector2) -> void:
	if _resize_pending:
		_resize_pending = false
		_panel_anchor = pos
		return
	if pos == _panel_anchor:
		return
	var d := pos - _panel_anchor
	_panel_anchor = pos
	var viewport_size := get_viewport_rect().size
	var max_w := maxf(1.0, viewport_size.x - PANEL_MARGIN * 2.0)
	var max_h := maxf(1.0, viewport_size.y - PANEL_MARGIN * 2.0)
	# 面板自身内容（工具栏/表头等）也有最小尺寸，下限取两者较大值
	var content_min := _panel.get_combined_minimum_size()
	var min_w := minf(maxf(MIN_PANEL_WIDTH, content_min.x), max_w)
	var min_h := minf(maxf(MIN_PANEL_HEIGHT, content_min.y), max_h)
	var new_size := _panel.size + d
	new_size.x = clampf(new_size.x, min_w, max_w)
	new_size.y = clampf(new_size.y, min_h, max_h)
	_panel.size = new_size
	_want_size = _panel.size
	_panel_moved = true
	# 往右下拖时面板可能顶出屏幕：把整块往里推，保证右下角不出界
	_panel.position.x = clampf(_panel.position.x, PANEL_MARGIN,
		maxf(PANEL_MARGIN, viewport_size.x - PANEL_MARGIN - _panel.size.x))
	_panel.position.y = clampf(_panel.position.y, 0.0,
		maxf(0.0, viewport_size.y - PANEL_MARGIN - _panel.size.y))
	_update_grip()
	# 拖动过程中每帧只切列显隐，不重算截断/展开行高，松手后再统一刷新
	_apply_column_layout(false)
