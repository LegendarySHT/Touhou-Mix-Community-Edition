extends ViewBase
class_name RankView

## 全服玩家排行榜页：累计总榜 / 年度榜切换，虚拟列表双向分页。
## 数据来自 /api/scores/player-leaderboard（匿名可读）；从个人资料页排名卡片进入，
## 已知目标玩家名次时先请求其附近的一页并定位到该行，上下滚动接近边缘自动续载。

const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const RANK_ROW_SCENE := preload("res://UI/Views/RankView/RankListItem.tscn")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 单页条数（服务端 limit 上限 100）
const PAGE_SIZE := 50
## 初始定位时在目标名次前额外加载的行数
const INITIAL_ROWS_BEFORE := 4
## 滚动到距顶部/底部多少像素内触发加载相邻页
const EDGE_LOAD_MARGIN := 240.0

## 懒加载视图尚未创建时的待处理入口
const PENDING_NONE := 0
const PENDING_OPEN := 1
static var _pending_mode: int = PENDING_NONE
static var _pending_year: int = 0
static var _pending_username: String = ""
static var _pending_ranks: Dictionary = {}

var _vlist: VirtualListLib = null
## 当前榜单周期：0 = 累计总榜，其余为 UTC+8 年度
var _year: int = 0
var _available_years: Array = []
## 需要定位的玩家用户名（空表示只看榜首）
var _center_username: String = ""
## 已知名次表：0 = 累计总榜，其余为年份 → 名次
var _ranks_by_period: Dictionary = {}
## 已加载区间 [_base_offset, _base_offset + _entries.size())
var _entries: Array = []
var _base_offset: int = 0
var _total: int = 0
var _up_exhausted: bool = false
var _down_exhausted: bool = false
var _initial_loaded: bool = false
var _loading: bool = false
var _gen: int = 0
var _pending_center_scroll: bool = false
var _state_error: bool = false
## 当前状态文案的原文模板与参数：切语言时按新语言重算
var _state_text_key: String = ""
var _state_text_args: Array = []
## 当前加载提示的原文 key
var _loading_text_key: String = ""

func _on_view_ready() -> void:
	# 状态/副标题/加载提示统一由 I18n 产出译文，关闭自动翻译避免二次翻译
	%SubtitleLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%StateLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%LoadingLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_setup_vlist()
	%YearOption.item_confirmed.connect(_on_year_selected)
	%RefreshBtn.pressed.connect(_on_refresh_pressed)
	%RetryBtn.pressed.connect(_on_retry_pressed)
	%Scroll.resized.connect(_on_scroll_resized)
	%Scroll.get_v_scroll_bar().value_changed.connect(_on_scroll_value_changed)
	if not EvtBus.online_status_changed.is_connected(_on_online_status_changed):
		EvtBus.online_status_changed.connect(_on_online_status_changed)
	if not EvtBus.auth_changed.is_connected(_on_auth_changed):
		EvtBus.auth_changed.connect(_on_auth_changed)
	if not get_viewport().size_changed.is_connected(_apply_design_scale):
		get_viewport().size_changed.connect(_apply_design_scale)
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	_apply_design_scale.call_deferred()
	_populate_year_options()
	_update_subtitle()
	_apply_pending_request()

func _on_view_exit() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	if get_viewport() != null and get_viewport().size_changed.is_connected(_apply_design_scale):
		get_viewport().size_changed.disconnect(_apply_design_scale)
	if _vlist != null:
		_vlist.release()
		_vlist = null

## 语言切换：刷新周期下拉、副标题、状态/加载提示与可见行提示
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	_populate_year_options()
	_update_subtitle()
	if %StatePanel.visible and not _state_text_key.is_empty():
		_apply_state_text()
	if not _loading_text_key.is_empty():
		%LoadingLabel.text = I18n.t(_loading_text_key)
	if _vlist != null:
		_vlist.refresh_all()

func _focus_default() -> Control:
	if %RetryBtn.visible:
		return %RetryBtn
	return null

func _apply_design_scale() -> void:
	if not is_inside_tree():
		return
	ThemeMGR.apply_design_canvas(self, get_viewport_rect().size)

func apply_theme() -> void:
	if ThemeMGR == null:
		return
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	%Background.color = ThemeMGR.get_color("surface")
	GlassStyle.configure_glass(%TopBar, "band")
	GlassStyle.apply_font(%EyebrowLabel, "label", 13)
	%EyebrowLabel.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
	GlassStyle.apply_font(%TitleLabel, "display", 32)
	%TitleLabel.add_theme_color_override("font_color", GlassStyle.display_text_color())
	GlassStyle.apply_font(%SubtitleLabel, "regular", 15)
	%SubtitleLabel.add_theme_color_override("font_color", secondary)
	_style_year_option()
	GlassStyle.apply_ghost_button(%RefreshBtn)
	GlassStyle.apply_font(%RefreshBtn, "semibold", 18)
	GlassStyle.apply_font(%YearOption, "medium", 17)
	GlassStyle.configure_glass(%StatePanel, "card")
	GlassStyle.apply_font(%StateLabel, "medium", 20)
	%StateLabel.add_theme_color_override("font_color", primary)
	GlassStyle.apply_violet_button(%RetryBtn)
	GlassStyle.apply_font(%RetryBtn, "semibold", 17)
	GlassStyle.apply_font(%LoadingLabel, "medium", 16)
	%LoadingLabel.add_theme_color_override("font_color", secondary)
	%LoadingLabel.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.45))
	%LoadingLabel.add_theme_constant_override("outline_size", 4)

func _style_year_option() -> void:
	var opt: OptionButton = %YearOption
	for state in ["normal", "hover", "pressed", "focus", "disabled"]:
		opt.add_theme_stylebox_override(state, GlassStyle.input_box(state, 4.0, 16.0, 16.0, 10.0))
	var primary := GlassStyle.text_primary()
	for key in ["font_color", "font_hover_color", "font_pressed_color",
			"font_hover_pressed_color", "font_focus_color"]:
		opt.add_theme_color_override(key, primary)
	opt.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())

func _setup_vlist() -> void:
	if _vlist != null:
		return
	_vlist = VirtualListLib.new()
	_vlist.columns = 1
	_vlist.row_gap = 10.0
	_vlist.stretch_width = true
	_vlist.margin_rows = 3
	_vlist.on_row_ready = _on_row_ready
	_vlist.on_row_bind = _on_row_bind
	_vlist.setup(%Scroll, %ListContent, RANK_ROW_SCENE)

func _on_row_ready(node: Control) -> void:
	var item := node as RankListItem
	if item == null:
		GLogger.warning("RankView: 排行榜行项类型不符", "RankView")
		return
	item.pressed.connect(_on_row_pressed.bind(item))

func _on_row_bind(node: Control, idx: int) -> void:
	var item := node as RankListItem
	if item == null:
		GLogger.warning("RankView: 排行榜行项类型不符", "RankView")
		return
	if idx < 0 or idx >= _entries.size():
		GLogger.warning("RankView: 排行榜行索引越界 %d" % idx, "RankView")
		return
	var entry: Dictionary = _entries[idx]
	item.setup_entry(entry, _self_username(), _center_username)

func _on_row_pressed(item: RankListItem) -> void:
	var idx := int(item.get_meta(&"row_index", -1))
	if idx < 0 or idx >= _entries.size():
		return
	_open_player_profile(_entries[idx])

func _self_username() -> String:
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		var user: Variant = ServiceHub.auth.current_user
		if user is Dictionary:
			return str((user as Dictionary).get("username", "")).strip_edges()
	return ""

## 点击榜单行：切到对应玩家资料页，并把排行榜压入历史栈，返回时先回到排行榜
func _open_player_profile(entry: Dictionary) -> void:
	var username := str(entry.get("username", "")).strip_edges()
	if username.is_empty():
		EvtBus.notify("该玩家未关联账号")
		return
	var seed_data := {}
	var display_raw: Variant = entry.get("displayName", null)
	if display_raw != null and not str(display_raw).strip_edges().is_empty():
		seed_data["displayName"] = str(display_raw).strip_edges()
	var avatar_raw: Variant = entry.get("avatarUrl", null)
	if avatar_raw != null and not str(avatar_raw).strip_edges().is_empty():
		seed_data["avatarUrl"] = str(avatar_raw).strip_edges()
	if AuthManager.is_self_username(username):
		ProfileView.request_self_view()
	else:
		ProfileView.request_public_view(username, seed_data)
	var profile_state := UIStateManager.UIState.PROFILE_VIEW
	if UiStatMGR.current_state != profile_state:
		UiStatMGR.change_state(profile_state, true)

# ========== 入口与周期切换 ==========

## 请求打开排行榜（可在视图尚未懒加载时调用）
static func request_open(year: int, center_username: String,
		ranks_by_period: Dictionary = {}) -> void:
	var view := _get_ready_view()
	if view != null:
		_clear_pending_request()
		view.open_ranking(year, center_username, ranks_by_period)
		return
	_pending_mode = PENDING_OPEN
	_pending_year = year
	_pending_username = center_username
	_pending_ranks = ranks_by_period.duplicate(true)

static func _get_ready_view() -> RankView:
	var view = GlobalNodes.rank_view
	if view == null or not is_instance_valid(view) or not view.is_node_ready():
		return null
	return view as RankView

static func _clear_pending_request() -> void:
	_pending_mode = PENDING_NONE
	_pending_year = 0
	_pending_username = ""
	_pending_ranks = {}

func _apply_pending_request() -> void:
	if _pending_mode == PENDING_NONE:
		return
	var year := _pending_year
	var username := _pending_username
	var ranks := _pending_ranks.duplicate(true)
	_clear_pending_request()
	open_ranking(year, username, ranks)

func open_ranking(year: int, center_username: String, ranks_by_period: Dictionary = {}) -> void:
	_year = maxi(year, 0)
	_center_username = center_username.strip_edges()
	_ranks_by_period = ranks_by_period.duplicate(true)
	_populate_year_options()
	_reload()

func _on_year_selected(index: int) -> void:
	var year := int(%YearOption.get_item_metadata(index))
	if year == _year:
		return
	_year = year
	_reload()

func _on_refresh_pressed() -> void:
	_reload()

func _on_retry_pressed() -> void:
	_reload()

func _populate_year_options() -> void:
	var option: OptionButton = %YearOption
	option.clear()
	var years: Array = []
	var seen := {}
	for raw in _available_years:
		var y := int(raw)
		if y > 0 and not seen.has(y):
			seen[y] = true
			years.append(y)
	if _year > 0 and not seen.has(_year):
		seen[_year] = true
		years.append(_year)
	years.sort()
	years.reverse()
	var entries: Array = [0]
	entries.append_array(years)
	var selected := 0
	for i in entries.size():
		var y := int(entries[i])
		if y == 0:
			option.add_item(I18n.t("累计总榜"))
		else:
			option.add_item(I18n.fmt("%d 年度", [y]))
		# 文本已是当前语言译文，关闭自动翻译避免二次翻译
		option.set_item_auto_translate_mode(i, Control.AUTO_TRANSLATE_MODE_DISABLED)
		option.set_item_metadata(i, y)
		if y == _year:
			selected = i
	if option.item_count > 0:
		option.select(selected)
	option.disabled = option.item_count <= 1

func _set_available_years(years: Array) -> void:
	if years == _available_years:
		return
	_available_years = years.duplicate()
	_populate_year_options()

## 某周期下已知的目标名次（0 表示未知 / 未上榜）
func _center_rank_for_period(year: int) -> int:
	var key := 0 if year <= 0 else year
	var raw: Variant = _ranks_by_period.get(key, 0)
	if raw == null:
		return 0
	return maxi(int(raw), 0)

func _play_enter() -> Tween:
	_apply_pending_request()
	if _pending_center_scroll:
		_try_center_scroll.call_deferred()
	return AniMGR.animate_fade_in(self, 0.3, "%s_in" % name)

func _on_online_status_changed(online: bool, _message: String) -> void:
	if online and _state_error and _entries.is_empty():
		_reload()
	elif not online and _entries.is_empty():
		_gen += 1
		_loading = false
		%LoadingLabel.visible = false
		_state_error = true
		_show_state("当前离线，无法加载排行榜", true)

func _on_auth_changed(_user_data: Variant) -> void:
	if _vlist != null and _vlist.total > 0:
		_vlist.refresh_all()

# ========== 数据加载 ==========

func _reload() -> void:
	_gen += 1
	_loading = false
	_entries = []
	_base_offset = 0
	_total = 0
	_up_exhausted = false
	_down_exhausted = false
	_initial_loaded = false
	_pending_center_scroll = false
	_state_error = false
	if _vlist != null:
		_vlist.set_total(0, true)
	_hide_state()
	_update_subtitle()
	%LoadingLabel.visible = false
	if ServiceHub.net == null:
		_state_error = true
		_show_state("网络管理器不可用，无法加载排行榜", true)
		return
	if not ServiceHub.net.is_online:
		_state_error = true
		_show_state("当前离线，无法加载排行榜", true)
		return
	if ServiceHub.score == null:
		_state_error = true
		_show_state("成绩服务不可用，无法加载排行榜", true)
		return
	var gen := _gen
	var target_rank := _center_rank_for_period(_year)
	var offset := 0
	if target_rank > 0:
		offset = maxi(target_rank - 1 - INITIAL_ROWS_BEFORE, 0)
	_loading = true
	%LoadingLabel.visible = true
	_loading_text_key = "正在加载…"
	%LoadingLabel.text = I18n.t(_loading_text_key)
	_show_state("正在加载排行榜…", false)
	_request_initial(gen, offset, target_rank > 0)

func _request_initial(gen: int, offset: int, retry_tail: bool) -> void:
	var result: Dictionary = await ServiceHub.score.get_player_leaderboard(_year, PAGE_SIZE, offset)
	if not is_instance_valid(self):
		return
	if gen != _gen:
		return
	var data := _extract_page(result)
	if data.is_empty():
		_loading = false
		%LoadingLabel.visible = false
		_state_error = true
		if _entries.is_empty():
			var error: Array = _error_text(result)
			_show_state(str(error[0]), true, error[1])
		return
	var entries: Array = data["entries"]
	var total := int(data["total"])
	var actual_offset := int(data["offset"])
	if entries.is_empty() and total > 0 and retry_tail and offset > 0:
		_request_initial(gen, maxi(total - PAGE_SIZE, 0), false)
		return
	_loading = false
	%LoadingLabel.visible = false
	_set_available_years(data["available_years"])
	_entries = entries.duplicate(true)
	_base_offset = maxi(actual_offset, 0)
	_total = maxi(total, _base_offset + _entries.size())
	_up_exhausted = _base_offset <= 0 or _entries.is_empty()
	_down_exhausted = _entries.is_empty() or (_base_offset + _entries.size()) >= _total
	_initial_loaded = true
	_state_error = false
	_hide_state()
	_update_subtitle()
	if _vlist != null:
		_vlist.set_total(_entries.size(), true)
	if _entries.is_empty():
		_show_state("暂无上榜玩家" if total <= 0 else "没有更多数据", false)
		return
	_pending_center_scroll = true
	_try_center_scroll.call_deferred()
	_maybe_load_edges.call_deferred()

func _on_scroll_value_changed(_value: float) -> void:
	_maybe_load_edges()

func _on_scroll_resized() -> void:
	_try_center_scroll()
	_maybe_load_edges()

func _can_load_up() -> bool:
	return not _up_exhausted and _base_offset > 0

func _can_load_down() -> bool:
	return not _down_exhausted and (_base_offset + _entries.size()) < _total

## 滚动接近顶部 / 底部时加载相邻页
func _maybe_load_edges() -> void:
	if not _initial_loaded or _loading or not is_visible_in_tree():
		return
	var scroll: ScrollContainer = %Scroll
	var bar: VScrollBar = scroll.get_v_scroll_bar()
	var at_top: bool = bar.value <= EDGE_LOAD_MARGIN
	var at_bottom: bool = bar.value + bar.page >= bar.max_value - EDGE_LOAD_MARGIN
	if at_bottom and _can_load_down():
		_start_edge_load(false)
	elif at_top and _can_load_up():
		_start_edge_load(true)

func _start_edge_load(up: bool) -> void:
	if _loading:
		return
	var offset := 0
	var limit := PAGE_SIZE
	if up:
		offset = maxi(_base_offset - PAGE_SIZE, 0)
		limit = mini(PAGE_SIZE, _base_offset)
		if limit <= 0:
			_up_exhausted = true
			return
	else:
		offset = _base_offset + _entries.size()
		if offset >= _total:
			_down_exhausted = true
			return
	_loading = true
	%LoadingLabel.visible = true
	_loading_text_key = "加载中…"
	%LoadingLabel.text = I18n.t(_loading_text_key)
	_request_edge(_gen, offset, limit, up)

func _request_edge(gen: int, offset: int, limit: int, up: bool) -> void:
	var result: Dictionary = await ServiceHub.score.get_player_leaderboard(_year, limit, offset)
	if not is_instance_valid(self):
		return
	if gen != _gen:
		return
	_loading = false
	%LoadingLabel.visible = false
	var data := _extract_page(result)
	if data.is_empty():
		# 失败保留已加载内容并允许下次滚动重试，不标记该方向耗尽
		GLogger.warning("Failed to load leaderboard page (%s offset=%d): %s" % [
			"up" if up else "down", offset, str(result.get("error", ""))], "RankView")
		return
	var page_entries: Array = data["entries"]
	var server_offset := int(data["offset"])
	_set_available_years(data["available_years"])
	if up:
		if page_entries.is_empty() or server_offset >= _base_offset:
			_up_exhausted = true
		else:
			var added := page_entries.size()
			var merged: Array = page_entries.duplicate(true)
			merged.append_array(_entries)
			_entries = merged
			_base_offset = server_offset
			_up_exhausted = server_offset <= 0
			var keep_scroll := float(%Scroll.scroll_vertical)
			var stride := _vlist.row_stride if _vlist != null else 0.0
			if _vlist != null:
				_vlist.set_total(_entries.size(), false)
			if _vlist != null and stride > 0.0:
				_vlist.set_scroll(keep_scroll + float(added) * stride)
	else:
		if page_entries.is_empty():
			_down_exhausted = true
		else:
			_entries.append_array(page_entries)
			if _vlist != null:
				_vlist.set_total(_entries.size(), false)
	var server_total := int(data["total"])
	_total = maxi(server_total, _base_offset + _entries.size())
	if (_base_offset + _entries.size()) >= _total:
		_down_exhausted = true
	if _base_offset <= 0:
		_up_exhausted = true
	_update_subtitle()
	_maybe_load_edges.call_deferred()

func _extract_page(result: Dictionary) -> Dictionary:
	if not result.get("ok", false) or not result.data is Dictionary:
		return {}
	var data: Dictionary = result.data
	var entries_raw: Variant = data.get("entries", [])
	var entries: Array = entries_raw if entries_raw is Array else []
	var years: Array = []
	var years_raw: Variant = data.get("availableYears", [])
	if years_raw is Array:
		for raw in years_raw:
			var y := int(raw)
			if y > 0:
				years.append(y)
	return {
		"entries": entries,
		"total": int(data.get("total", entries.size())),
		"offset": int(data.get("offset", 0)),
		"available_years": years,
	}

## 返回 [原文模板, 参数]：错误文案随语言切换重算
func _error_text(result: Dictionary) -> Array:
	var status := int(result.get("status", 0))
	if status == 429:
		return ["请求过于频繁，请稍后再试", []]
	if status >= 400:
		return ["排行榜加载失败（HTTP %d）", [status]]
	var detail := str(result.get("error", "")).strip_edges()
	if not detail.is_empty():
		return ["排行榜加载失败：%s", [detail]]
	return ["排行榜加载失败，请检查网络后重试", []]

# ========== 定位与状态显示 ==========

## 初始定位：优先匹配目标用户名（切换年度后可能不在窗口内），其次按已知名次换算
func _find_center_index() -> int:
	var target := _center_username.strip_edges().to_lower()
	if not target.is_empty():
		for i in _entries.size():
			var entry: Dictionary = _entries[i]
			var username := str(entry.get("username", "")).strip_edges().to_lower()
			if username == target:
				return i
	var rank := _center_rank_for_period(_year)
	if rank > 0:
		var idx := rank - 1 - _base_offset
		if idx >= 0 and idx < _entries.size():
			return idx
	return 0

func _try_center_scroll() -> void:
	if not _pending_center_scroll:
		return
	if _vlist == null or _vlist.row_stride <= 0.0 or _vlist.total <= 0:
		return
	if %Scroll.size.y <= 0.0:
		return
	var idx := _find_center_index()
	var stride := _vlist.row_stride
	var target_y := maxf(0.0, float(idx) * stride - stride * 3.0)
	_vlist.set_scroll(target_y)
	_pending_center_scroll = false

func _update_subtitle() -> void:
	var period_text := I18n.t("累计所有年份的完整演奏成绩")
	if _year > 0:
		period_text = I18n.fmt("%d 年度完整演奏成绩（按 UTC+8 自然年）", [_year])
	if _total > 0:
		%SubtitleLabel.text = I18n.fmt("共 %s 位玩家 · %s", [StoreIcons.format_score(_total), period_text])
	else:
		%SubtitleLabel.text = period_text

func _show_state(text_key: String, show_retry: bool, args: Array = []) -> void:
	_state_text_key = text_key
	_state_text_args = args
	%RetryBtn.visible = show_retry
	%StatePanel.visible = true
	_apply_state_text()

func _apply_state_text() -> void:
	%StateLabel.text = I18n.t(_state_text_key) if _state_text_args.is_empty() \
		else I18n.fmt(_state_text_key, _state_text_args)

func _hide_state() -> void:
	_state_text_key = ""
	_state_text_args = []
	%StatePanel.visible = false
