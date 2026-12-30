## 专辑视图
## 显示所有专辑列表，支持排序和搜索
extends BaseScrollList

class_name AlbumView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const AlbumVirtualListLib := preload("res://UI/Views/AlbumView/AlbumVirtualList.gd")

## 虚拟列表内容留白与项间距（对应原场景 MarginTop/MarginBottom/separation）
const LIST_TOP_PADDING := 250.0
const LIST_BOTTOM_PADDING := 900.0
const LIST_ROW_GAP := 10.0
## 视窗上下额外保留绑定的缓冲项数
const LIST_MARGIN_ROWS := 3

## 当前显示的专辑列表
var current_albums: Array = []
## 上次构建专辑列表时的投影快照（列宽布局与各项显示字段）；未变时跳过整表重建
var _display_snapshot: Array = []
## 非专辑页期间收到元数据或封面更新时标记为脏，下次加载强制重建
var _cover_metadata_dirty: bool = false

## 上次点进 SongView 的专辑 id（退回 AlbumView 时用于吸附回该专辑）
var _last_opened_album_id: String = ""

## 本次进入 AlbumView 前的旧状态（state_changed 的 old 记录）
## 用于区分"从专辑子视图（Song/Midi/Track）退回"与"从设置等平行视图退回"：
## 前者 _last_opened_album_id 权威，后者应保持当前位置、忽略陈旧专辑
var _prev_state_on_return: UIStateManager.UIState = UIStateManager.UIState.NONE

## 排序引擎引用
@onready var data_manager: DataManager = DataMGR
@onready var event_bus: EventBus = EvtBus

## 池化虚拟列表（内容层 ListContent 上绝对定位窗口内的池项）
var _vlist: AlbumVirtualListLib = null
var _album_button_group: ButtonGroup = null
## 当前展开的专辑索引（-1 表示无）；列表内单选展开，与 selected_item 对应
var _expanded_index: int = -1
## 当前列宽缓存：[折叠宽, 展开宽, 头卡宽, 内部缩放系数]
var _album_widths: Array = []
## 展开/收起动画协调：同一帧内所有变化的项共用同一补间，保证进度一致、高度总和稳定
var _album_toggle_tween: Tween = null
## 正在播放的项索引 -> { from: 起始进度, to: 目标进度, expanded: 目标布局 }
var _album_toggle_targets: Dictionary = {}
var _album_toggle_pending: Dictionary = {}   # 本帧待启动的项索引 -> 目标展开态
var _album_toggle_flush_queued: bool = false
## 展开动画期间同步驱动滚动到最终吸附位置，避免动画结束后再吸附造成列表反向回弹
var _album_toggle_scroll_active: bool = false
var _album_toggle_scroll_target: int = 0
## 本次补间是否由父级同步滚动接管吸附
var _album_toggle_scroll_managed: bool = false

## 当前就地搜索词（非空时 _load_albums 过滤专辑）
var _search_query: String = ""

## 预热目标：直达导航（商店跳转 / 启动恢复 / 外部导入）不经过本页的选中流程，
## 由 album_selected 记下目标专辑，进 SongView 时统一把选中项/滚动/封面摆好
var _warmup_album_id: String = ""

## 独立歌曲列表面板：用户期望展开状态（离开专辑页后保留，返回时恢复）
var _split_open: bool = false
## 独立面板当前显示的专辑
var _split_album_id: String = ""
## 独立面板当前是否显示在专辑页上（含入场/退场动画期间）
var _split_panel_on_screen: bool = false
## 从 MIDI 等子页返回专辑页时待恢复的歌曲
var _split_restore_song_id: String = ""
## 专辑页转场恢复期间忽略选中变化，避免重建列表时误触发面板切换
var _album_transition_pending: bool = false
## AlbumList 当前是否处于左栏比例布局
var _album_column_active: bool = false
## SongList 当前是否套用了独立面板布局
var _songlist_split_layout_active: bool = false
## 面板显隐动画 token（防止旧补间回调干扰新状态）
var _split_anim_token: int = 0
## SongList 普通布局的场景 offset_top（进入独立面板布局时临时改为 20）
var _songlist_normal_offset_top: float = NAN

const SPLIT_COLUMN_GAP := 32.0
const SPLIT_COLLAPSED_EXTRA := 24.0
const SPLIT_MIN_COLUMN_WIDTH := 380.0
const SPLIT_MIN_ITEM_WIDTH := 300.0
const SPLIT_TOP := 40.0
const SPLIT_BOTTOM_MARGIN := 20.0
const SPLIT_SLIDE_MARGIN := 120.0
const NORMAL_LIST_WIDTH_RATIO := 0.34
const NORMAL_LIST_MIN_WIDTH := 700.0
const SPLIT_MIN_VIEWPORT_WIDTH := 2000.0
const SPLIT_TWEEN_ID := "SplitSongSlide"
const SPLIT_AFFECTING_KEYS: Array[String] = ["split_song_list", "ui_scale_mode"]

func _ready() -> void:
	if not data_manager or not event_bus:
		GLogger.error("管理器实例缺失: data_manager 或 event_bus 为空", "AlbumView")
		return

	work_state = UIStateManager.UIState.ALBUM_VIEW
	snap_offset_y = 100
	if not get_viewport().size_changed.is_connected(_on_viewport_size_changed):
		get_viewport().size_changed.connect(_on_viewport_size_changed)
	selection_changed.connect(_on_album_selection_changed)
	# 连接事件
	data_manager.data_loaded.connect(_on_data_loaded)
	event_bus.midi_deleted.connect(func(_id): _load_albums())
	event_bus.midis_deleted.connect(func(_ids): _load_albums())
	# 启动后全量/增量扫描完成，若谱面 album_id / song_id 归属有变化，仅在此统一刷新
	# 覆盖"结构变化但 charts_cache_validated/data_loaded 未触发 AlbumView 重建"的边角场景
	event_bus.charts_structure_changed.connect(_on_charts_structure_changed)
	event_bus.chart_metadata_updated.connect(_on_chart_metadata_updated)
	event_bus.config_changed.connect(_on_config_changed)
	event_bus.album_selected.connect(func(album_id):
		_last_opened_album_id = String(album_id)
		# 直达路径会在本页背面把上下文切走，目标专辑先记下来，等进 SongView 再预热
		_warmup_album_id = String(album_id)
	)
	# 回到 AlbumView 时补检空列表（midi_deleted 在不活跃时触发刷新，不会显示 NoItems）
	UiStatMGR.state_changed.connect(func(old, new):
		if old == UIStateManager.UIState.ALBUM_VIEW and new != UIStateManager.UIState.ALBUM_VIEW:
			_on_leave_album_view(new)
		if new == UIStateManager.UIState.ALBUM_VIEW:
			_album_transition_pending = true
			# 记录返回前状态：区分"从专辑子视图退回"与"从平行视图退回"
			_prev_state_on_return = old
			# 进入专辑视图：应用当前共享搜索词（跨视图就地筛选持久化，仅 SORTED_VIEW 清空）
			_search_query = EvtBus.current_search_query
			# 从子视图退回时保留当前选中专辑：重建会把它清成 -1，
			# 于是选中项先收起、过渡结束后再展开，看起来像跳了一下
			var keep: bool = old in [UIStateManager.UIState.SONG_VIEW,
				UIStateManager.UIState.MIDI_VIEW, UIStateManager.UIState.TRACK_VIEW] or _split_open
			call_deferred("_refresh_album_column_layout")
			call_deferred("_load_albums", keep)
		elif new == UIStateManager.UIState.SONG_VIEW and old != UIStateManager.UIState.ALBUM_VIEW:
			# 正常进入歌曲页时结束独立面板状态，避免之后返回专辑页误展开
			if _split_open:
				_split_open = false
				_split_restore_song_id = ""
			if _songlist_split_layout_active:
				prepare_songlist_normal_layout()
			# 从 MidiView 退回 SongView：下一步多半是退回本页，趁视图不可见先把位置和封面备好
			_apply_warmup()
	)
	# 就地搜索：当前为专辑视图时过滤当前列表
	event_bus.search_query_changed.connect(_on_search_query_changed)
	# AlbumView 入场动画播完后恢复选中：此时视图已完全可见、列表已就绪，
	# 避免在出场动画期间（视图隐藏、布局未就绪）尝试吸附而落空
	AniMGR.scene_transition_fin.connect(func():
		if UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW:
			call_deferred("_on_album_transition_fin")
	)
	modulate.a = 0.0

	super._ready()

	# 注册主题色应用器，由 ThemeManager 在主题切换时广播调用
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	call_deferred("_refresh_album_column_layout")

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）
func apply_theme() -> void:
	_apply_item_accent()

## 把跟随主题的强调色写入全部专辑列表项的计数角标
func _apply_item_accent() -> void:
	var accent := GlassStyle.accent_fill("violet")
	for item in list_items:
		(item as AlbumListItem).song_count_accent = accent

func _exit_tree() -> void:
	_stop_album_toggle_anims()
	if _vlist != null:
		_vlist.release()
		_vlist = null
	ThemeMGR.unregister_theme_applier(self)

## 加载专辑数据并重建虚拟列表
## keep_selection：按 id 保留当前选中专辑（从子视图退回时用，避免选中项收起再展开的跳动）
## force_rebuild：元数据刷新等无法从投影快照察觉封面变化的来源，强制整表重建
func _load_albums(keep_selection: bool = false, force_rebuild: bool = false) -> void:
	if not data_manager:
		return

	_search_query = EvtBus.current_search_query
	var keep_album_id := ""
	if _split_open and not _split_album_id.is_empty():
		keep_album_id = _split_album_id
	elif keep_selection and selected_item >= 0 and selected_item < current_albums.size():
		keep_album_id = String(current_albums[selected_item].get("id", ""))
	current_albums = data_manager.get_sorted_albums()
	# 就地搜索：命中专辑 id 集合与当前列表取交集，保留原排序
	if not _search_query.is_empty():
		_apply_album_search_filter()

	_refresh_display(keep_album_id, force_rebuild or _cover_metadata_dirty)
	_validate_split_album_state()

## 已下载谱面的在线元数据刷新后重载专辑投影：封面不在快照内，记脏并在当前停留专辑页时立即强制重建
func _on_chart_metadata_updated(_chart_key: String) -> void:
	_cover_metadata_dirty = true
	if UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW:
		call_deferred("_load_albums", true, true)

## 数据加载/重建（导入、存储根切换、启动扫描）后刷新专辑：封面路径可能变化，记脏待下次加载强制重建
func _on_data_loaded() -> void:
	_cover_metadata_dirty = true
	_load_albums()

## 扫描后发现结构变化时刷新专辑：同上，封面来源可能变化
func _on_charts_structure_changed() -> void:
	_cover_metadata_dirty = true
	_load_albums()

## 就地搜索词变化：当前为专辑视图时才过滤当前列表
func _on_search_query_changed(query: String) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW:
		return
	if _split_open:
		# 搜索会重排专辑列表，先收起独立歌曲列表面板
		_split_open = false
		_split_restore_song_id = ""
		_dismiss_split_panel(_split_panel_on_screen, true, true, true)
	_search_query = query
	_load_albums()

## 按 _search_query 过滤专辑（任一谱面全文命中含简介即算命中，复用 ChartDB 检索）
func _apply_album_search_filter() -> void:
	var ids := {}
	for id in ChartDB.GetMatchingAlbumIds(_search_query):
		ids[id] = true
	current_albums = current_albums.filter(func(a): return ids.has(String(a.get("id", ""))))

## 会影响专辑列表内容/顺序的配置键（显式白名单：原来的粒度是「[General] 里任何一个键」，
## 但 section 不再是代码可依赖的东西，所以把真正相关的键列出来）
const ALBUM_AFFECTING_KEYS: Array[String] = [
	"album_sort_method", "album_sort_direction", "custom_storage_path",
]

## 配置变更时重新排序（deferred，避免阻塞 save 流程）
func _on_config_changed(key: String, _value: Variant) -> void:
	if key in ALBUM_AFFECTING_KEYS:
		call_deferred("_load_albums")
	if key in SPLIT_AFFECTING_KEYS:
		call_deferred("_on_split_setting_changed")


## 列表项的展开/收起动画入口：同一帧内的多个项合并到同一补间，避免旧项收起与新项展开不同步
func request_album_item_toggle_anim(item: AlbumListItem, toggled_on: bool) -> void:
	if item == null:
		return
	_album_toggle_pending[item.item_index] = toggled_on
	_queue_album_toggle_flush()

func _queue_album_toggle_flush() -> void:
	if not _album_toggle_flush_queued:
		_album_toggle_flush_queued = true
		call_deferred("_flush_album_item_toggle_anims")

## 启动本帧合并后的展开/收起补间；中断上一段动画时沿用各项当前高度作为新起点
func _flush_album_item_toggle_anims() -> void:
	_album_toggle_flush_queued = false
	if _album_toggle_pending.is_empty() or _vlist == null:
		_album_toggle_pending.clear()
		return
	var expand_target := -1
	for idx in _album_toggle_pending:
		if bool(_album_toggle_pending[idx]):
			expand_target = int(idx)
	# 汇总目标：原参与项（可能被中断）、本帧请求项、旧展开项统一收敛到单选展开
	var desired := {}
	for idx in _album_toggle_targets:
		desired[int(idx)] = int(idx) == expand_target
	for idx in _album_toggle_pending:
		desired[int(idx)] = int(idx) == expand_target
	if _expanded_index >= 0:
		desired[_expanded_index] = _expanded_index == expand_target
	_album_toggle_pending.clear()
	if _album_toggle_tween != null and _album_toggle_tween.is_valid():
		_album_toggle_tween.kill()
	_album_toggle_tween = null
	if _album_toggle_scroll_active:
		_album_toggle_scroll_active = false
		end_external_scroll_anim()
	_album_toggle_scroll_managed = false
	_album_toggle_targets.clear()
	_expanded_index = expand_target
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	var height_span := maxf(expanded_h - collapsed_h, 0.001)
	var new_targets := {}
	for idx in desired:
		var i := int(idx)
		if i < 0 or i >= _vlist.total:
			continue
		var to_expanded: bool = bool(desired[idx])
		var to_e := 1.0 if to_expanded else 0.0
		var from_e := clampf((_vlist.heights[i] - collapsed_h) / height_span, 0.0, 1.0)
		if is_equal_approx(from_e, to_e):
			var bound := _vlist.node_at(i) as AlbumListItem
			if bound != null:
				bound.button.set_pressed_no_signal(to_expanded)
				bound.is_selected = to_expanded
				bound._pass_focus = to_expanded
				bound.apply_expand_visual(to_e, to_expanded)
			continue
		new_targets[i] = {"from": from_e, "to": to_e, "expanded": to_expanded}
	if new_targets.is_empty():
		return
	_album_toggle_targets = new_targets
	_apply_album_toggle_progress(0.0)
	var tween := AniMGR.create_managed_tween(self)
	if tween == null:
		GLogger.error("创建专辑展开动画 Tween 失败", "AlbumView")
		_apply_album_toggle_progress(1.0)
		_album_toggle_targets.clear()
		return
	tween.set_ease(Tween.EASE_OUT)
	tween.set_trans(Tween.TRANS_SINE)
	tween.set_parallel(true)
	_album_toggle_tween = tween
	tween.tween_method(_apply_album_toggle_progress, 0.0, 1.0, AlbumListItem.EXPAND_TWEEN_DURATION)
	_add_album_toggle_scroll_anim(tween)
	tween.finished.connect(func() -> void:
		if _album_toggle_tween != tween:
			return
		_apply_album_toggle_progress(1.0)
		var managed := _album_toggle_scroll_managed
		if _album_toggle_scroll_active:
			scroll_vertical = _album_toggle_scroll_target
			_album_toggle_scroll_active = false
			end_external_scroll_anim()
		var expanded_idx := -1
		for idx in _album_toggle_targets:
			var node := _vlist.node_at(int(idx)) as AlbumListItem
			if node != null and node.album_name_label.has_method("refresh"):
				node.album_name_label.call("refresh")
			if bool(_album_toggle_targets[idx]["expanded"]):
				expanded_idx = int(idx)
		_album_toggle_targets.clear()
		_album_toggle_tween = null
		_album_toggle_scroll_managed = false
		tween.kill()
		if not managed and expanded_idx >= 0 and expanded_idx == selected_item:
			need_snap = true
	)

## 应用当前展开进度：更新高度模型与已绑定池项的尺寸/字号/按下态
func _apply_album_toggle_progress(p: float) -> void:
	if _album_toggle_targets.is_empty() or _vlist == null:
		return
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	var height_updates := {}
	for idx in _album_toggle_targets:
		var i := int(idx)
		if i < 0 or i >= _vlist.total:
			continue
		var info: Dictionary = _album_toggle_targets[idx]
		var e := lerpf(float(info["from"]), float(info["to"]), p)
		var expanded_layout: bool = bool(info["expanded"])
		var node := _vlist.node_at(i) as AlbumListItem
		if node != null:
			node.button.set_pressed_no_signal(expanded_layout)
			node.is_selected = expanded_layout
			node._pass_focus = expanded_layout
			node.apply_expand_visual(e, expanded_layout)
		height_updates[i] = collapsed_h + (expanded_h - collapsed_h) * e
	_vlist.set_row_heights(height_updates)

## 在展开/收起动画中同步把滚动滚到新选中项的最终吸附位置，避免动画结束后再吸附造成列表反向回弹
func _add_album_toggle_scroll_anim(tween: Tween) -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		return
	if _vlist == null or selected_item < 0 or selected_item >= current_albums.size() \
			or selected_item >= _vlist.total:
		return
	if not _album_toggle_targets.has(selected_item) \
			or not bool(_album_toggle_targets[selected_item]["expanded"]):
		return
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	var total_delta := 0.0
	var top_delta := 0.0
	for idx in _album_toggle_targets:
		var i := int(idx)
		var info: Dictionary = _album_toggle_targets[idx]
		var final_h := expanded_h if bool(info["expanded"]) else collapsed_h
		var delta := final_h - _vlist.heights[i]
		total_delta += delta
		if i < selected_item:
			top_delta += delta
	# 目标：动画结束时新选中项顶部正好位于 snap_offset_y
	var distance: float = _vlist.item_top(selected_item) - float(scroll_vertical) - snap_offset_y
	var max_scroll_final: float = maxf(_vlist.max_scroll() + total_delta, 0.0)
	var target_scroll := roundi(clampf(
		float(scroll_vertical) + distance + top_delta, 0.0, max_scroll_final))
	_album_toggle_scroll_managed = true
	if target_scroll == scroll_vertical:
		return
	var start_scroll := scroll_vertical
	begin_external_scroll_anim()
	_album_toggle_scroll_active = true
	_album_toggle_scroll_target = target_scroll
	tween.tween_method(_set_album_toggle_scroll, float(start_scroll), float(target_scroll),
		AlbumListItem.EXPAND_TWEEN_DURATION)

## 展开/收起动画的滚动补间回调
func _set_album_toggle_scroll(value: float) -> void:
	scroll_vertical = roundi(value)

## 终止共享补间并清理动画状态
func _clear_album_toggle_refs() -> void:
	var tween: Tween = _album_toggle_tween
	if tween != null and tween.is_valid():
		tween.kill()
	if _album_toggle_scroll_active:
		_album_toggle_scroll_active = false
		end_external_scroll_anim()
	_album_toggle_tween = null
	_album_toggle_targets.clear()
	_album_toggle_scroll_managed = false

## 列表重建或退出时停止展开/收起动画并丢弃待启动项
func _stop_album_toggle_anims() -> void:
	_album_toggle_pending.clear()
	_album_toggle_flush_queued = false
	_clear_album_toggle_refs()

## 生成当前专辑列表的显示快照：列宽布局与各项显示字段按顺序展开
func _build_display_snapshot() -> Array:
	var snapshot: Array = [_current_album_widths()]
	for album in current_albums:
		snapshot.append([
			String(album.get("id", "")),
			String(album.get("name", "")),
			String(album.get("abbr", "")),
			int(album.get("song_count", 0)),
			int(album.get("total_midi_count", 0)),
			String(album.get("date", "")),
			String(album.get("earliest_uploaded_date", "")),
		])
	return snapshot

## 重建虚拟列表数据（同步完成）：高度模型按折叠态重置，可选按 id 保留展开选中项
## force_rebuild：跳过显示快照比对，强制重建（用于封面等快照外字段可能变化的刷新）
func _refresh_display(keep_album_id: String = "", force_rebuild: bool = false) -> void:
	var is_active := UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW
	if current_albums.is_empty():
		clear_items()
		_display_snapshot = []
		if %NoItems and is_active:
			%NoItems.visible = true
		return
	if %NoItems:
		%NoItems.visible = false
	var snapshot := _build_display_snapshot()
	_cover_metadata_dirty = false
	if not force_rebuild and _vlist != null and _vlist.total == current_albums.size() \
			and snapshot == _display_snapshot:
		# 需要展开的专辑与当前展开项一致（或无指定）时保留现状，避免重复重建打断展开动画与封面加载
		var expanded_id := ""
		if _expanded_index >= 0 and _expanded_index < current_albums.size():
			expanded_id = String(current_albums[_expanded_index].get("id", ""))
		if keep_album_id.is_empty() or keep_album_id == expanded_id:
			trigger_cover_chain()
			return
	_stop_album_toggle_anims()
	var had_items: bool = _vlist != null and _vlist.total > 0
	# 重置选中与吸附状态（记录已变，原选中索引不再有效）
	selected_item = -1
	_expanded_index = -1
	need_snap = false
	_snap_active = false
	_album_button_group = ButtonGroup.new()
	_ensure_vlist()
	if _vlist == null:
		_display_snapshot = []
		return
	_album_widths = _current_album_widths()
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	var heights := PackedFloat32Array()
	heights.resize(current_albums.size())
	for i in heights.size():
		heights[i] = collapsed_h
	var keep_idx := -1
	if not keep_album_id.is_empty():
		keep_idx = _album_index(keep_album_id)
	if keep_idx >= 0:
		heights[keep_idx] = expanded_h
		_expanded_index = keep_idx
		selected_item = keep_idx
	_vlist.reset(heights)
	_vlist.clamp_scroll()
	_vlist.sync(true)
	_display_snapshot = _build_display_snapshot()
	if not had_items:
		_on_album_first_step()
	trigger_cover_chain()

## 懒创建虚拟列表与内容层
func _ensure_vlist() -> void:
	if _vlist != null or item_scene == null:
		return
	var content := get_node_or_null("ListContent") as Control
	if content == null:
		GLogger.error("ListContent 节点未找到", "AlbumView")
		return
	_vlist = AlbumVirtualListLib.new()
	_vlist.top_padding = LIST_TOP_PADDING
	_vlist.bottom_padding = LIST_BOTTOM_PADDING
	_vlist.row_gap = LIST_ROW_GAP
	_vlist.margin_rows = LIST_MARGIN_ROWS
	_vlist.on_row_ready = _on_album_row_ready
	_vlist.on_row_bind = _on_album_row_bind
	_vlist.on_row_unbind = _on_album_row_unbind
	_vlist.focus_control_fn = func(node: Control) -> Control:
		return (node as AlbumListItem).button
	_vlist.on_focus_select = func(index: int) -> void:
		select_item(index)
		_focus_album_item(index)
	_vlist.setup(self, content, item_scene)

## 池项首次创建：挂入基类节点表（封面释放/状态复位遍历它）并初始化强调色
func _on_album_row_ready(node: Control) -> void:
	var item := node as AlbumListItem
	if item == null:
		return
	list_items.append(item)
	item.song_count_accent = GlassStyle.accent_fill("violet")
	item.set_process(is_processing())

## 池项换绑：按索引填专辑数据，并按当前展开态/展开进度复位视觉
func _on_album_row_bind(node: Control, idx: int) -> void:
	var item := node as AlbumListItem
	if item == null or idx < 0 or idx >= current_albums.size():
		return
	var widths := _album_widths if _album_widths.size() == 4 else _current_album_widths()
	item.apply_list_widths(widths[0], widths[1], widths[2], widths[3])
	item.bind_with_dict(self, current_albums[idx], idx, _album_button_group)
	item.modulate = Color.WHITE
	item.fill_display(_album_item_expanded_target(idx), _album_item_fraction(idx))

## 池项解绑：清掉按下态与过渡交互状态，避免复用到新索引时残留
func _on_album_row_unbind(node: Control, _idx: int) -> void:
	var item := node as AlbumListItem
	if item == null:
		return
	if item.button != null:
		item.button.set_pressed_no_signal(false)
	item.reset_animation_state()

## 指定索引的目标展开态（动画中的项取目标布局，否则看逻辑展开项）
func _album_item_expanded_target(idx: int) -> bool:
	if _album_toggle_targets.has(idx):
		return bool(_album_toggle_targets[idx]["expanded"])
	return idx == _expanded_index

## 指定索引当前展开进度（由高度模型换算）
func _album_item_fraction(idx: int) -> float:
	if _vlist == null or idx < 0 or idx >= _vlist.total:
		return 1.0 if idx == _expanded_index else 0.0
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	var span := maxf(expanded_h - collapsed_h, 0.001)
	return clampf((_vlist.heights[idx] - collapsed_h) / span, 0.0, 1.0)

func _current_scale() -> float:
	if _album_widths.size() == 4:
		return float(_album_widths[3])
	return float(_current_album_widths()[3])

func _collapsed_item_height() -> float:
	return AlbumListItem.ITEM_SIZE_COLLAPSED.y * _current_scale()

func _expanded_item_height() -> float:
	return AlbumListItem.ITEM_SIZE_EXPANDED.y * _current_scale()

## 首个专辑项出现时：停止 Loading + fade-in
func _on_album_first_step() -> void:
	AniMGR.create_managed_tween(self).tween_property(self, "modulate:a", 1.0, 0.3)

func _process(delta: float) -> void:
	super._process(delta)
	_update_virtual_layout()
	_run_virtual_snap(delta)
	if selected_item == -1 and not is_scrolling():
		need_snap = true

## 每帧驱动：窗口同步 + 已绑定项封面加载 + 封面视差
func _update_virtual_layout() -> void:
	if _vlist == null:
		return
	_vlist.sync(false)
	for node in _vlist.bound_nodes():
		var cb := node as CoverListItemBase
		if cb == null or not is_instance_valid(cb):
			continue
		if not cb._cover_loaded:
			cb.start_cover_load()
		if cb._parallax_enabled:
			cb._apply_parallax_offset()

## 虚拟列表吸附：与基类同一套门控与 P 控制步进，距离改按高度模型计算
func _run_virtual_snap(delta: float) -> void:
	if _vlist == null or _vlist.total <= 0:
		return
	if need_snap and not _external_scroll_anim_active and not _is_dragging_bar \
			and not _pointer_pressed and not _drag_scrolling and (_scroll_stable or _snap_active):
		if not _snap_active:
			_snap_active = true
		_process_virtual_snap(delta)
	elif _snap_active:
		_snap_active = false
		_snap_stable_frames = 0
		_snap_clamped_frames = 0

func _process_virtual_snap(delta: float) -> void:
	# 无选中项时尝试自动寻找可见项
	if selected_item == -1:
		var found := _find_snap_target_from_visible()
		if found != -1:
			select_item(found)
		if selected_item == -1:
			_finish_snap()
			return
	if selected_item < 0 or selected_item >= current_albums.size() or selected_item >= _vlist.total:
		_finish_snap()
		return
	# 目标：项顶部距离 ScrollContainer 顶部 = snap_offset_y 像素
	var distance: float = _vlist.item_top(selected_item) - float(scroll_vertical) - snap_offset_y
	if absf(distance) < 1.0:
		_snap_stable_frames += 1
		if _snap_stable_frames >= 5:
			_finish_snap()
		return
	_snap_stable_frames = 0
	var step: float = distance * clampf(delta * 12.0, 0.0, 1.0)
	var int_step := roundi(step)
	if int_step == 0:
		int_step = 1 if distance > 0.0 else -1
	var before := scroll_vertical
	scroll_vertical += int_step
	if scroll_vertical == before:
		# 滚动已到边界（0 / max），目标不可达：按钳制位置结束吸附
		_snap_clamped_frames += 1
		if _snap_clamped_frames >= 5:
			_finish_snap()
	else:
		_snap_clamped_frames = 0

## 吸附目标：顶部在视口顶边下方的第一项（都没有时取末项）
func _find_snap_target_from_visible() -> int:
	if _vlist == null or _vlist.total <= 0:
		return -1
	var top := float(scroll_vertical)
	var lo := 0
	var hi := _vlist.total - 1
	var found := -1
	while lo <= hi:
		var mid := (lo + hi) >> 1
		if _vlist.item_top(mid) > top:
			found = mid
			hi = mid - 1
		else:
			lo = mid + 1
	return found if found != -1 else _vlist.total - 1

## 判断指定索引的列表项是否在可视视口内（与视口有可见重叠）
func is_item_visible(index: int) -> bool:
	if _vlist == null or index < 0 or index >= _vlist.total:
		return false
	var top := _vlist.item_top(index) - float(scroll_vertical)
	var bottom := top + _vlist.heights[index]
	return top < size.y and bottom > 0.0

## 选中指定数据索引：同步选中态并请求展开动画（旧选中项同帧收起）
func select_item(index: int) -> int:
	if index == selected_item or current_albums.is_empty() or _vlist == null:
		return index
	index = (index + current_albums.size()) % current_albums.size()
	var item := _vlist.node_at(index) as AlbumListItem
	if item != null:
		item.clear_mouse_press_state()
		item.is_selected = true
		item._pass_focus = true
	selected_item = index
	_album_toggle_pending[index] = true
	_queue_album_toggle_flush()
	return index

## 返回当前显示选中项的池节点（不在窗口内返回 null）
func get_selected_node() -> Control:
	if selected_item < 0 or _vlist == null:
		return null
	return _vlist.node_at(selected_item)

func reset_selection() -> void:
	if selected_item == -1:
		return
	var prev := selected_item
	selected_item = -1
	if _vlist != null and prev >= 0 and prev < _vlist.total:
		_album_toggle_pending[prev] = false
		_queue_album_toggle_flush()

## 清理列表数据（保留池项，隐藏并解绑）
func clear_items() -> void:
	_stop_album_toggle_anims()
	if _vlist != null:
		_vlist.clear()
	_release_all_covers()
	_expanded_index = -1
	selected_item = -1
	need_snap = false
	_snap_active = false
	_snap_stable_frames = 0
	_snap_clamped_frames = 0
	_is_dragging_bar = false
	_drag_scrolling = false
	_pointer_pressed = false
	_pointer_release_observed = false
	_scroll_stable = true
	_scroll_speed = 0.0
	_prev_scroll_vertical = 0
	scroll_vertical = 0

## 预设滚动位置（视图仍不可见时的预热用）：同步虚拟列表绑定
func preset_scroll_vertical(value: int) -> void:
	super.preset_scroll_vertical(value)
	if _vlist != null:
		_vlist.sync(false)

## 封面分窗口加载：只加载当前已绑定池项（视窗 + 缓冲）的封面
func trigger_cover_chain() -> void:
	if _vlist == null:
		return
	_vlist.sync(false)
	for node in _vlist.bound_nodes():
		var cb := node as CoverListItemBase
		if cb != null and is_instance_valid(cb) and not cb._cover_loaded:
			cb.start_cover_load()

func _focus_default() -> Control:
	if current_albums.is_empty() or _vlist == null:
		return null
	var index := selected_item
	if index < 0:
		index = 0
	if selected_item != index:
		select_item(index)
	return _focus_album_item(index)

## 让指定索引的池项按钮获得焦点（不在窗口内先最小滚动补绑）
func _focus_album_item(index: int) -> Control:
	var node := _get_album_node_in_window(index)
	if node != null and node.button != null:
		node.button.grab_focus()
		return node.button
	return null

func _get_album_node_in_window(index: int) -> AlbumListItem:
	if _vlist == null or index < 0 or index >= _vlist.total:
		return null
	_vlist.sync(false)
	var node := _vlist.node_at(index) as AlbumListItem
	if node != null:
		return node
	var top := _vlist.item_top(index)
	var bottom := top + _vlist.heights[index]
	var view_top := float(scroll_vertical)
	var target := view_top
	if top < view_top:
		target = top
	elif bottom > view_top + size.y:
		target = bottom - size.y
	scroll_vertical = roundi(clampf(target, 0.0, _vlist.max_scroll()))
	_vlist.sync(false)
	return _vlist.node_at(index) as AlbumListItem

## 转场横向滑动作用的节点：当前绑定的池项中索引落在 [center-3, center+10) 的项
func get_transition_nodes(center_index: int) -> Array:
	var nodes: Array = []
	if _vlist == null:
		return nodes
	var range_left := maxi(center_index - 3, 0)
	var range_right := mini(center_index + 10, _vlist.total)
	for i in range(range_left, range_right):
		var node := _vlist.node_at(i)
		if node != null:
			nodes.append(node)
	return nodes

## 转场入场前复位池项：恢复正常透明度，并把入场补间涉及的项摆到起始横向位移
func reset_transition_visuals(center_index: int, start_offset_x: float = 0.0) -> void:
	if _vlist == null:
		return
	_vlist.sync(false)
	for node in _vlist.bound_nodes():
		if node is Control:
			(node as Control).modulate = Color.WHITE
	var range_left := maxi(center_index - 3, 0)
	var range_right := mini(center_index + 10, _vlist.total)
	for i in range(range_left, range_right):
		var ctrl := _vlist.node_at(i) as Control
		if ctrl != null:
			ctrl.offset_transform_position.x = start_offset_x

## 已绑定池项当前持有封面纹理的纹理列表（供图像预览复用）
func get_bound_cover_textures() -> Array[Texture2D]:
	var covers: Array[Texture2D] = []
	if _vlist == null:
		return covers
	for node in _vlist.bound_nodes():
		var cb := node as CoverListItemBase
		if cb != null and cb.cover_texture != null and cb.cover_texture.texture != null:
			covers.append(cb.cover_texture.texture)
	return covers

## 从浅层视图退回 AlbumView 时恢复选中
## 关键：进入视图时 _process 逐帧自动吸附会抢先 select_item（布局未稳时可能误踩最后一项），
## 因此这里必须区分返回来源再决定优先级：
##  - 从专辑子视图（Song/Midi/Track）返回：真正的恢复目标是刚打开的专辑，_last_opened_album_id 权威，
##    此刻 selected_item 已被自动吸附抢先置值，不能再信它（否则会吸附到错误的可见项/最后一项）。
##  - 从设置等平行视图返回：应保持当前可见位置，自动吸附已正确地停在当前位置，
##    _last_opened_album_id 是陈旧的旧专辑，必须忽略（否则会跳去旧专辑）。
func _restore_selection_on_return() -> void:
	# 等待列表构建完成（最多若干帧），避免列表尚未加载完就尝试吸附而落空
	var wait := 0
	while current_albums.is_empty() and wait < 10:
		await get_tree().process_frame
		wait += 1
	if current_albums.is_empty() or _vlist == null:
		return
	var ui := UIStateManager.UIState
	var from_drill := _prev_state_on_return in [ui.SONG_VIEW, ui.MIDI_VIEW, ui.TRACK_VIEW]
	if from_drill:
		# 定位回 SongView/MidiView 选择的专辑（真正的恢复目标），覆盖被抢占的错误选中项
		if not _last_opened_album_id.is_empty():
			for i in current_albums.size():
				if String(current_albums[i].get("id", "")) == _last_opened_album_id:
					_restore_scroll_to_index(i)
					return
		# 目标专辑可能已被删：回落已有选中项，再兜底第一项
		if selected_item != -1 and selected_item < current_albums.size():
			_restore_scroll_to_index(selected_item)
			return
		_restore_scroll_to_index(0)
		return
	# 平行视图返回：尊重当前选中/当前位置，不跳去陈旧专辑
	if selected_item != -1 and selected_item < current_albums.size():
		_restore_scroll_to_index(selected_item)
	# selected_item == -1（自动吸附尚未选定）时不动，交由 _process 吸附到当前可见项，避免矫位到第一项

## 恢复到指定项：仅当目标距离当前很远（如启动恢复、列表仍停在顶部）时，
## 先把滚动值预置到目标前一屏，再做最后一段短吸附补完；距离短时不做任何滚动
## 值预处理，直接复用原本的强制吸附（避免手动改滚动值打断吸附态、造成选中项收起再重选）
func _restore_scroll_to_index(index: int) -> void:
	if _vlist == null or index < 0 or index >= current_albums.size():
		return
	var target_scroll: int = int(_vlist.item_top(index)) - int(snap_offset_y)
	if absf(target_scroll - scroll_vertical) > size.y:
		# 从远处恢复：预置滚动到目标前一屏，再由 force_snap_to 短吸附补完最后这段
		scroll_vertical = maxi(target_scroll - int(size.y), 0)
	force_snap_to(index)

## 预热返回位置：把选中项、滚动位置与视窗封面提前摆好。
## 只在视图不可见时被调用（从 MidiView 退回 SongView），所以全部按"立即置位、不播动画"处理；
## 真正退回 AlbumView 时就不会再从旧位置大跳一次、封面也不会现加载。
## 同时把选中项切到目标专辑：AnimationManager 取 SelectedAlbum 头卡数据时优先读它。
func _apply_warmup() -> void:
	if _warmup_album_id.is_empty():
		return
	# 列表可能尚未加载完成：等它就绪，避免在残缺列表上算位置
	var wait := 0
	while (_vlist == null or current_albums.is_empty() \
			or _vlist.total != current_albums.size()) and wait < 10:
		if not is_inside_tree():
			return
		await get_tree().process_frame
		wait += 1
	if _vlist == null or current_albums.is_empty() or _vlist.total != current_albums.size():
		return
	var idx := _album_index(_warmup_album_id)
	if idx < 0:
		return  # 目标专辑被删，或当前搜索词把它过滤掉了
	select_item(idx)
	preset_scroll_vertical(_scroll_value_for_album(idx))
	# 选中项的展开 / 旧选中项的收起会改项高（±250px），布局稳定后按最终位置再校一次
	await get_tree().create_timer(0.2).timeout
	# 只在仍停在 SongView 时补第二次：已经回到本页就交给吸附，中途又去了别的页也不必预热
	if not is_inside_tree() or UiStatMGR.current_state != UIStateManager.UIState.SONG_VIEW:
		return
	preset_scroll_vertical(_scroll_value_for_album(idx))
	_preload_album_covers(idx)

func _album_index(album_id: String) -> int:
	for i in current_albums.size():
		if String(current_albums[i].get("id", "")) == album_id:
			return i
	return -1

## 目标滚动值：项顶部对齐到吸附偏移。与吸附同一口径（用内容坐标，与当前滚动值无关）
func _scroll_value_for_album(idx: int) -> int:
	if _vlist == null or idx < 0 or idx >= current_albums.size() or idx >= _vlist.total:
		return scroll_vertical
	return maxi(int(_vlist.item_top(idx)) - int(snap_offset_y), 0)

## 预热目标附近的封面：只补一两屏，多了会和 SongView 自己的封面加载抢队列
func _preload_album_covers(idx: int) -> void:
	if _vlist == null:
		return
	_vlist.sync(false)
	for i in range(maxi(idx - 1, 0), mini(idx + 5, current_albums.size())):
		var cb := _vlist.node_at(i) as CoverListItemBase
		if cb != null and not cb._cover_loaded:
			cb.start_cover_load()

func on_item_button_confirmed(index: int):
	if index < 0 or index >= current_albums.size():
		return
	var album_id: String = String(current_albums[index].get("id", ""))
	# 独立歌曲列表模式：点击已展开项切换右侧歌曲面板的展开/收起，不切换页面状态
	if UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW and _can_use_split():
		if _split_open and _split_panel_on_screen:
			_split_open = false
			_split_restore_song_id = ""
			_dismiss_split_panel(true, true, true, true)
		else:
			_split_open = true
			_split_restore_song_id = ""
			if not _show_split_panel(album_id, "", true):
				_split_open = false
				_abort_split_to_normal(true)
		return
	if _album_toggle_tween != null and _album_toggle_tween.is_valid() \
			and _album_toggle_targets.has(index):
		var wait_tween := _album_toggle_tween
		while is_inside_tree() and _album_toggle_tween == wait_tween and wait_tween.is_valid():
			await get_tree().process_frame
		if not is_inside_tree():
			return
	# 记录导航位置：进入 SongView 时记录所选专辑（清空更深的 song/midi 记录）
	NavigationState.save(album_id, "", "")
	event_bus.album_selected.emit(album_id)
	UiStatMGR.change_state(UIStateManager.UIState.SONG_VIEW)


func _on_random_select_btn_pressed() -> void:
	if work_state != UiStatMGR.current_state:
		return
	if _split_open and _split_panel_on_screen:
		return
	if current_albums.is_empty() or _vlist == null or _vlist.total == 0:
		return
	var random_index := randi() % current_albums.size()
	# 用 force_snap_to：列表滚动中也要立即取消惯性并吸附到随机项（普通 need_snap 会被滚动状态门控）
	force_snap_to(random_index)


# ============================== 独立歌曲列表面板 ==============================

func _get_song_view() -> SongView:
	return GlobalNodes.song_view as SongView

## 列表可用宽度：SkewC 补偿倾斜边距后的逻辑宽度
func _list_available_width() -> float:
	var skew_c := GlobalNodes.skew_c as Control
	return skew_c.size.x

## 普通布局列表宽度：可用宽度的 0.34，低于 700px 时固定 700px
func _normal_list_width() -> float:
	var avail := _list_available_width()
	if avail <= 0.0:
		return NORMAL_LIST_MIN_WIDTH
	return maxf(NORMAL_LIST_MIN_WIDTH, avail * NORMAL_LIST_WIDTH_RATIO)

## 同屏显示时 SongList 的水平偏移位置（紧邻 AlbumList 右侧）
func _split_song_offset_x() -> float:
	var cols := _get_split_columns()
	if cols.is_empty():
		return 0.0
	return float(cols["song_left"])

## 同屏列坐标（SkewC 本地坐标）：需要为右侧个人信息面板留出空间，总宽度达到 2000px 才允许并排
func _get_split_columns() -> Dictionary:
	var vp := get_viewport_rect().size
	if vp.x < SPLIT_MIN_VIEWPORT_WIDTH:
		return {}
	var avail := _list_available_width()
	if avail <= 0.0:
		return {}
	var k := ThemeMGR.get_design_scale(vp)
	var gap := SPLIT_COLUMN_GAP * k
	var list_w := _normal_list_width()
	if list_w <= 0.0 or avail < list_w * 2.0 + gap:
		return {}
	return {
		"col_width": list_w,
		"album_left": 0.0,
		"album_right": list_w,
		"song_left": list_w + gap,
		"song_right": list_w * 2.0 + gap,
		"scale": k,
	}

## 启动恢复导航时：若当前空间支持独立列表，则按双列模式准备待恢复的专辑与歌曲
func prepare_split_startup(album_id: String, song_id: String) -> bool:
	if album_id.is_empty() or not _can_use_split():
		return false
	_split_open = true
	_split_album_id = album_id
	_split_restore_song_id = song_id
	_last_opened_album_id = album_id
	_split_panel_on_screen = false
	return true

## 当前布局下的专辑项宽度（折叠/展开/头卡），第四项为列表项内部缩放系数
func _current_album_widths() -> Array:
	var content_w := get_content_width()
	if _album_column_active:
		var cols := _get_split_columns()
		if not cols.is_empty():
			var k := float(cols["scale"])
			var split_item_w := maxf(SPLIT_MIN_ITEM_WIDTH * k, content_w)
			return [split_item_w - SPLIT_COLLAPSED_EXTRA * k, split_item_w, split_item_w, k]
	var item_w := maxf(SPLIT_MIN_ITEM_WIDTH, content_w)
	return [item_w - SPLIT_COLLAPSED_EXTRA, item_w, item_w, 1.0]

## 启用独立列表时使用场景中定义的左栏锚点，关闭或空间不足时恢复普通布局
func _apply_album_column_layout(enabled: bool) -> void:
	_album_column_active = enabled and not _get_split_columns().is_empty()
	var widths := _current_album_widths()
	if _album_widths.size() == 4 and _album_widths_equal(_album_widths, widths):
		return
	_album_widths = widths
	if _vlist == null:
		return
	# 尺寸/缩放变化打断展开动画，直接落到逻辑展开/折叠终态
	if _album_toggle_tween != null or not _album_toggle_targets.is_empty():
		_stop_album_toggle_anims()
	var collapsed_h := _collapsed_item_height()
	var expanded_h := _expanded_item_height()
	for node in _vlist.bound_nodes():
		var item := node as AlbumListItem
		if item == null:
			continue
		item.apply_list_widths(widths[0], widths[1], widths[2], widths[3])
		var idx := int(item.get_meta(&"row_index", -1))
		var expanded := idx == _expanded_index
		item.button.set_pressed_no_signal(expanded)
		item.apply_expand_visual(1.0 if expanded else 0.0, expanded)
		item.album_name_label.refresh()
	var heights := PackedFloat32Array()
	heights.resize(_vlist.total)
	for i in _vlist.total:
		heights[i] = expanded_h if i == _expanded_index else collapsed_h
	_vlist.set_heights(heights)
	_vlist.sync(false)

func _album_widths_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not is_equal_approx(float(a[i]), float(b[i])):
			return false
	return true

func _refresh_album_column_layout() -> void:
	if not is_inside_tree():
		return
	_apply_album_column_layout(_can_use_split())

## 结束独立面板布局状态（SongList 锚点由场景定义）
func prepare_songlist_normal_layout() -> void:
	if not _songlist_split_layout_active:
		return
	_songlist_split_layout_active = false
	var sl := _get_song_view()
	if is_nan(_songlist_normal_offset_top):
		GLogger.error("SongList 正常布局 offset_top 未记录", "AlbumView")
	else:
		sl.offset_top = _songlist_normal_offset_top
	sl.offset_transform_enabled = true
	sl.offset_transform_position = Vector2.ZERO

## 进入专辑页的入场动画结束后：是否应恢复独立歌曲列表面板（供 AnimationManager 查询）
func split_panel_should_reopen() -> bool:
	return _split_open and _can_use_split() and not _compute_split_rect().is_empty() \
		and UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW

func _split_setting_enabled() -> bool:
	var cfg := ServiceHub.config
	return cfg.get_bool("split_song_list", true)

func _can_use_split() -> bool:
	return _split_setting_enabled() and not _get_split_columns().is_empty()

## 独立面板在 SkewC 中栏的矩形（由可用宽度与列表宽度计算）
func _compute_split_rect() -> Dictionary:
	var cols := _get_split_columns()
	if cols.is_empty():
		return {}
	return {
		"left": float(cols["song_left"]),
		"width": float(cols["col_width"]),
	}

func _apply_songlist_split_layout() -> bool:
	var cols := _get_split_columns()
	if cols.is_empty():
		return false
	var sl := _get_song_view()
	_songlist_split_layout_active = true
	if is_nan(_songlist_normal_offset_top):
		_songlist_normal_offset_top = sl.offset_top
	sl.offset_top = 20.0
	# 同屏位置通过 offset_transform 平移，保持列表正常布局的锚点与尺寸不变
	sl.offset_transform_enabled = true
	sl.offset_transform_position = Vector2(float(cols["song_left"]), 0.0)
	sl.update_responsive_metrics.call_deferred()
	return true

## 专辑列表选中项变化：面板展开时切换歌曲内容；面板收起时不自动展开
func _on_album_selection_changed(index: int) -> void:
	if _album_transition_pending:
		return
	if not _split_open or UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW:
		return
	if not _can_use_split() or not _split_panel_on_screen:
		return
	if index < 0 or index >= current_albums.size():
		return
	var album_id := String(current_albums[index].get("id", ""))
	if album_id.is_empty() or (album_id == _split_album_id and _split_panel_on_screen):
		return
	_swap_split_album(album_id)

func _swap_split_album(album_id: String) -> void:
	var sl := _get_song_view()
	_split_restore_song_id = ""
	_split_album_id = album_id
	_last_opened_album_id = album_id
	if _split_panel_on_screen and sl.visible:
		sl.load_album_for_split(album_id)
	else:
		_open_split_panel_visual(album_id, "")

func _show_split_panel(album_id: String, restore_song_id: String = "", animated: bool = true) -> bool:
	if album_id.is_empty() or not _can_use_split():
		return false
	var sl := _get_song_view()
	if not _apply_songlist_split_layout():
		return false
	_split_anim_token += 1
	var token := _split_anim_token
	_split_panel_on_screen = true
	_split_album_id = album_id
	_last_opened_album_id = album_id
	_hide_selected_album_header()
	_hide_random_select_btn()
	sl.set_split_panel_active(true)
	sl.load_album_for_split(album_id)
	if not animated:
		sl.visible = true
		sl.modulate.a = 1.0
		sl.offset_transform_position = Vector2(_split_song_offset_x(), 0.0)
		ServiceHub.textScroll.resume_page(sl)
		if not restore_song_id.is_empty():
			sl._restore_selected_song(restore_song_id, false)
		return true
	AniMGR.stop_tween(SPLIT_TWEEN_ID)
	sl.visible = false
	call_deferred("_play_split_open_anim", album_id, restore_song_id, token)
	return true

func _play_split_open_anim(album_id: String, restore_song_id: String, token: int) -> void:
	# 等一帧让面板布局尺寸生效，再计算从专辑列表侧淡入的起点
	await get_tree().process_frame
	if not is_inside_tree() or token != _split_anim_token:
		return
	if not _split_panel_on_screen or _split_album_id != album_id:
		return
	if UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW or not _can_use_split():
		return
	var cols := _get_split_columns()
	if cols.is_empty():
		return
	var sl := _get_song_view()
	var k := float(cols["scale"])
	var to_offset := Vector2(float(cols["song_left"]), 0.0)
	var from_offset := Vector2(float(cols["song_left"]) - SPLIT_SLIDE_MARGIN * k, 0.0)
	AniMGR.animate_fade_slide_offset_in(sl, from_offset, to_offset, 0.3, SPLIT_TWEEN_ID)
	if not restore_song_id.is_empty():
		sl._restore_selected_song(restore_song_id, false)

func _dismiss_split_panel(animated: bool, should_clear_items: bool, restore_layout: bool, fade_random_in: bool) -> void:
	var sl := _get_song_view()
	_split_panel_on_screen = false
	_split_anim_token += 1
	var token := _split_anim_token
	if not animated or not sl.visible:
		AniMGR.stop_tween(SPLIT_TWEEN_ID)
		_finish_split_dismiss(sl, should_clear_items, restore_layout, fade_random_in)
		return
	var from_offset := sl.offset_transform_position
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	var out_offset := from_offset - Vector2(SPLIT_SLIDE_MARGIN * k, 0.0)
	var tween := AniMGR.animate_fade_slide_offset_out(sl, from_offset, out_offset, 0.25, SPLIT_TWEEN_ID)
	tween.finished.connect(func() -> void:
		if token != _split_anim_token:
			return
		_finish_split_dismiss(sl, should_clear_items, restore_layout, fade_random_in)
	)

func _finish_split_dismiss(sl: SongView, should_clear_items: bool, restore_layout: bool, fade_random_in: bool = false) -> void:
	sl.visible = false
	ServiceHub.textScroll.suspend_page(sl)
	sl.offset_transform_position = Vector2.ZERO
	sl.modulate.a = 1.0
	sl.set_split_panel_active(false)
	if should_clear_items and not sl.split_panel_active:
		sl.clear_items()
		sl.current_album_id = ""
		sl.current_songs = []
	if restore_layout:
		prepare_songlist_normal_layout()
	if fade_random_in:
		_restore_random_select_btn(true)

func _open_split_panel_visual(album_id: String, restore_song_id: String = "") -> bool:
	if _show_split_panel(album_id, restore_song_id, true):
		return true
	_split_open = false
	_split_restore_song_id = ""
	_abort_split_to_normal(UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW)
	return false

## 取消面板并恢复普通专辑页（停止动画、清空歌曲、还原布局）
func _abort_split_to_normal(show_random: bool = true) -> void:
	AniMGR.stop_tween(SPLIT_TWEEN_ID)
	_split_anim_token += 1
	_split_panel_on_screen = false
	var sl := _get_song_view()
	sl.set_split_panel_active(false)
	sl.visible = false
	ServiceHub.textScroll.suspend_page(sl)
	sl.offset_transform_position = Vector2.ZERO
	sl.modulate.a = 1.0
	sl.clear_items()
	sl.current_album_id = ""
	sl.current_songs = []
	prepare_songlist_normal_layout()
	if show_random:
		_restore_random_select_btn(false)

func _hide_selected_album_header() -> void:
	var sa := GlobalNodes.selected_album
	sa.visible = false
	ServiceHub.textScroll.suspend_page(sa)
	sa.modulate.a = 1.0
	sa.offset_transform_position = Vector2.ZERO

func _hide_random_select_btn() -> void:
	var btn := GlobalNodes.random_select_btn as Control
	AniMGR.stop_tween("RandomSelectFadeIn")
	if btn.visible and btn.modulate.a > 0.001:
		AniMGR.animate_fade_out(btn, 0.25, "RandomSelectFadeOut")
	else:
		btn.visible = false
		btn.modulate.a = 0.0

func _restore_random_select_btn(fade: bool) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW:
		return
	var btn := GlobalNodes.random_select_btn as Control
	AniMGR.stop_tween("RandomSelectFadeOut")
	if fade:
		AniMGR.animate_fade_in(btn, 0.35, "RandomSelectFadeIn")
	else:
		AniMGR.stop_tween("RandomSelectFadeIn")
		btn.visible = true
		btn.modulate.a = 1.0
		ServiceHub.textScroll.resume_page(btn)

## 离开专辑页：收起面板视觉，保留期望状态以便返回时恢复
func _on_leave_album_view(new_state: UIStateManager.UIState) -> void:
	_album_transition_pending = false
	var to_song_view := new_state == UIStateManager.UIState.SONG_VIEW
	if to_song_view:
		_split_open = false
		_split_restore_song_id = ""
	elif _split_open and new_state in [
		UIStateManager.UIState.MIDI_VIEW,
		UIStateManager.UIState.TRACK_VIEW,
		UIStateManager.UIState.PLAY_VIEW,
		UIStateManager.UIState.SCORE_VIEW,
	]:
		var sv := _get_song_view()
		if not sv.last_confirmed_song_id.is_empty():
			_split_restore_song_id = sv.last_confirmed_song_id
	if _split_panel_on_screen:
		_dismiss_split_panel(true, not to_song_view, to_song_view, false)
	elif to_song_view and _songlist_split_layout_active:
		prepare_songlist_normal_layout()

## 专辑页转场结束：恢复选中，并按需重新展开独立歌曲列表面板
func _on_album_transition_fin() -> void:
	var wait := 0
	while current_albums.is_empty() and wait < 10:
		await get_tree().process_frame
		wait += 1
	if not is_inside_tree() or UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW:
		return
	_refresh_album_column_layout()
	_restore_selection_on_return()
	_album_transition_pending = false
	if _split_open and _can_use_split() and not _compute_split_rect().is_empty():
		_reopen_split_after_return()
	else:
		# 当前缩放/空间不再支持独立面板时清掉期望状态，避免之后恢复条件时跳到陈旧专辑
		_split_open = false
		_split_restore_song_id = ""
		if _split_panel_on_screen:
			_dismiss_split_panel(false, true, true, false)
		elif _songlist_split_layout_active:
			prepare_songlist_normal_layout()

func _reopen_split_after_return() -> void:
	var id := _split_album_id
	if id.is_empty() or _album_index(id) < 0:
		_split_open = false
		_split_restore_song_id = ""
		_abort_split_to_normal(true)
		return
	var restore_id := _split_restore_song_id
	_split_restore_song_id = ""
	_open_split_panel_visual(id, restore_id)

func _validate_split_album_state() -> void:
	if not _split_open or _album_transition_pending:
		return
	if not _split_album_id.is_empty() and _album_index(_split_album_id) >= 0:
		return
	_split_open = false
	_split_restore_song_id = ""
	_abort_split_to_normal(UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW)

func _on_viewport_size_changed() -> void:
	call_deferred("_refresh_split_layout_state")

## 配置切换（开关 / 界面缩放）后更新面板状态
func _on_split_setting_changed() -> void:
	if not is_inside_tree():
		return
	if not _split_setting_enabled():
		var in_album := UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW
		var sl := _get_song_view()
		var was_split_used: bool = _split_open or _split_panel_on_screen \
			or _songlist_split_layout_active or sl.split_panel_active
		_split_open = false
		_split_restore_song_id = ""
		if _split_panel_on_screen:
			_dismiss_split_panel(in_album, true, true, in_album)
		elif was_split_used:
			_abort_split_to_normal(in_album)
		_apply_album_column_layout(false)
		return
	_refresh_split_layout_state()

## 视口/缩放变化时重算面板可用性与尺寸
func _refresh_split_layout_state() -> void:
	if not is_inside_tree():
		return
	_refresh_album_column_layout()
	if UiStatMGR.current_state != UIStateManager.UIState.ALBUM_VIEW:
		if not _split_setting_enabled():
			_split_open = false
			prepare_songlist_normal_layout()
		return
	var usable := _can_use_split() and not _compute_split_rect().is_empty()
	if _split_panel_on_screen:
		if not usable:
			_split_open = false
			_split_restore_song_id = ""
			_dismiss_split_panel(true, true, true, true)
		else:
			_apply_songlist_split_layout()
		return
	if not _split_open or _album_transition_pending:
		return
	if not usable:
		_split_open = false
		_split_restore_song_id = ""
		prepare_songlist_normal_layout()
		return
	var id := _split_album_id
	if id.is_empty() or _album_index(id) < 0:
		_split_open = false
		_abort_split_to_normal(true)
		return
	_open_split_panel_visual(id, "")
