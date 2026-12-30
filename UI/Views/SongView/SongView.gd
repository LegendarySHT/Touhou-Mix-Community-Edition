## 歌曲视图
## 显示选中专辑下的所有歌曲列表
extends BaseScrollList

class_name SongView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 当前显示的歌曲列表
var current_songs: Array = []
## 当前已选中的专辑 ID
var current_album_id: String = ""

## 标记 _load_songs 刚被调用（album_selected 触发，先于 state_changed）
## 用于跳过 state_changed lambda 中的冗余 _refresh_from_data 重建
## （_load_songs 已创建列表项，lambda 再重建会导致封面加载被中断重发）
var _load_songs_just_called: bool = false

## 从 MidiView 返回时待回选的歌曲 id（列表刷新完成后自动选中并滚动定位）
var _pending_restore_song_id: String = ""

## 当前就地搜索词（非空时歌曲列表过滤）
var _search_query: String = ""
## 上次构建歌曲列表时的投影快照（布局系数、搜索上下文与各项显示字段）；未变时跳过整表重建
var _display_snapshot: Array = []

## 独立歌曲列表面板激活中（在专辑页右侧并排显示，由 AlbumView 驱动）
var split_panel_active: bool = false

## 最近一次确认进入的歌曲 id（独立面板返回专辑页时用于恢复选中）
var last_confirmed_song_id: String = ""

## 管理器引用
@onready var data_manager: DataManager = DataMGR
@onready var event_bus: EventBus = EvtBus
@onready var state_manager = UiStatMGR

## 独立歌曲列表面板激活时，专辑页状态下也保持本列表可交互
func _is_active_state(state: UIStateManager.UIState) -> bool:
	if state == work_state:
		return true
	return split_panel_active and state == UIStateManager.UIState.ALBUM_VIEW

## 是否为独立歌曲列表面板上下文（不套用专辑搜索词）
func _is_split_context() -> bool:
	return split_panel_active and state_manager.current_state == UIStateManager.UIState.ALBUM_VIEW

## 设置独立歌曲列表面板的激活状态并同步列表处理开关
func set_split_panel_active(active: bool) -> void:
	if split_panel_active == active:
		return
	split_panel_active = active
	_refresh_active_state()
	_apply_item_layout()
	_update_list_height()

## 独立面板激活时列表内部尺寸随设计缩放系数收缩，普通歌曲页保持 UI 缩放后的基准尺寸
func _layout_scale() -> float:
	if split_panel_active:
		return ThemeMGR.get_design_scale(get_viewport_rect().size)
	return 1.0

## 按当前布局刷新全部歌曲项缩放与内部尺寸（项宽由列表容器自动填充）
func _apply_item_layout() -> void:
	var item_scale := _layout_scale()
	for item in list_items:
		if item is SongListItem:
			(item as SongListItem).apply_list_layout(item_scale)

## 布局尺寸变化后刷新列表项缩放与容器高度
func update_responsive_metrics() -> void:
	_apply_item_layout()
	_update_list_height()

func _on_song_view_resized() -> void:
	update_responsive_metrics()

## 为独立歌曲列表面板加载指定专辑的歌曲（不走 album_selected 导航链路）
func load_album_for_split(album_id: String) -> void:
	current_album_id = album_id
	_search_query = ""
	current_songs = data_manager.get_songs_by_album(album_id)
	_refresh_display()
	_update_ss_count()
	_update_list_height()

func _ready() -> void:
	# 获取管理器引用
	if not data_manager or not event_bus:
		GLogger.error("管理器实例缺失: data_manager 或 event_bus 为空", "SongView")
		return

	work_state = UIStateManager.UIState.SONG_VIEW
	# 连接事件
	event_bus.album_selected.connect(_load_songs)
	event_bus.midi_deleted.connect(func(_id): if not current_album_id.is_empty(): _load_songs(current_album_id))
	event_bus.midis_deleted.connect(func(_ids): if not current_album_id.is_empty(): _load_songs(current_album_id))
	# 启动后全量/增量扫描完成，若发现谱面的 album_id / song_id 归属发生变更（结构变化），
	# 仅在此统一信号到来时刷新；避免中间每步变化都刷新导致卡顿
	event_bus.charts_structure_changed.connect(func():
		if not current_album_id.is_empty():
			_load_songs(current_album_id)
	)
	event_bus.chart_metadata_updated.connect(_on_chart_metadata_updated)
	# 回到 SongView 时自动刷新，确保删除等操作后数据最新
	# 但 _load_songs 已处理首次进入和 album_selected 触发的场景，
	# 需跳过冗余重建避免封面加载被中断
	state_manager.state_changed.connect(func(old, new):
		if new == UIStateManager.UIState.SONG_VIEW and not current_album_id.is_empty():
			if _load_songs_just_called:
				_load_songs_just_called = false
				return  # _load_songs 已创建列表项,跳过冗余重建
			# 从 MidiView 返回：记录上次选中的歌曲，待列表刷新后自动选中并滚动定位
			if old == UIStateManager.UIState.MIDI_VIEW:
				_pending_restore_song_id = NavigationState.get_song_id()
				# 清除持久化的 song/midi 选中（仅保留 album），避免下次启动误恢复到 MidiView
				NavigationState.save(current_album_id, "", "")
			# 进入歌曲视图：应用当前共享搜索词（跨视图就地筛选持久化，仅 SORTED_VIEW 清空）
			_search_query = EvtBus.current_search_query
			call_deferred("_refresh_from_data")
	)
	# 就地搜索：当前为歌曲视图时过滤当前列表
	event_bus.search_query_changed.connect(_on_search_query_changed)
	if not resized.is_connected(_on_song_view_resized):
		resized.connect(_on_song_view_resized)

	super._ready()

	# 注册主题色应用器，由 ThemeManager 在主题切换时广播调用
	ThemeMGR.register_theme_applier(self)
	apply_theme()

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）
func apply_theme() -> void:
	_apply_item_accent()


## 列表项行高与原始长宽比保持紧凑尺寸
func _row_height() -> float:
	return 108.0 * _layout_scale()


func _row_spacing() -> float:
	return 20.0 * _layout_scale()


func _update_list_height() -> void:
	if container == null:
		return
	container.custom_minimum_size.y = (_row_height() + _row_spacing()) * (current_songs.size() + 1)

## 把跟随主题的强调色写入全部歌曲列表项的计数角标
func _apply_item_accent() -> void:
	var accent := GlassStyle.accent_fill("violet")
	for item in list_items:
		var song_item := item as SongListItem
		if is_instance_valid(song_item):
			song_item.midi_count_accent = accent

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)

## 加载指定专辑的歌曲
func _load_songs(album_id: String) -> void:
	if not data_manager:
		return
	_search_query = EvtBus.current_search_query
	_load_songs_just_called = true  # 标记,供 state_changed lambda 跳过冗余重建
	current_album_id = album_id
	current_songs = data_manager.get_songs_by_album(album_id)
	# 就地搜索：命中歌曲 id 集合与当前列表取交集，保留原顺序（独立面板不套用专辑搜索词）
	if _is_split_context():
		_search_query = ""
	elif not _search_query.is_empty():
		_apply_song_search_filter()
	_refresh_display()

	_update_ss_count()

	# 加长
	_update_list_height()

	# 安全网：若歌曲列表为空且 Album 也被删除（级联），延迟退回 AlbumView
	# 若 Song 被删除但 Album 仍存在，则显示该 Album 的空列表（不退回）
	if current_songs.is_empty() and state_manager.current_state == UIStateManager.UIState.SONG_VIEW:
		if ChartDB.GetAlbum(current_album_id).is_empty():
			# Album 也被删除，安全退回
			call_deferred("_deferred_go_back")

## 已下载谱面的在线元数据刷新后，若当前停留在歌曲页则重载歌曲投影
func _on_chart_metadata_updated(_chart_key: String) -> void:
	if state_manager.current_state == UIStateManager.UIState.SONG_VIEW and not current_album_id.is_empty():
		call_deferred("_refresh_from_data")

## 就地搜索词变化：当前为歌曲视图时才过滤当前列表
func _on_search_query_changed(query: String) -> void:
	if state_manager.current_state != UIStateManager.UIState.SONG_VIEW:
		return
	_search_query = query
	_refresh_from_data()

## 按 _search_query 过滤歌曲（任一谱面全文命中含简介即算命中，复用 ChartDB 检索）
func _apply_song_search_filter() -> void:
	var ids := {}
	for id in ChartDB.GetMatchingSongIds(_search_query):
		ids[id] = true
	current_songs = current_songs.filter(func(s): return ids.has(String(s.get("id", ""))))

## 设置空列表提示的显隐（唯一名解析失败时回退到同级节点）
func _set_no_items_visible(should_show: bool) -> void:
	var label := get_node_or_null("%NoItems") as Control
	if label == null:
		label = get_node_or_null("../NoItems") as Control
	if label == null:
		GLogger.error("NoItems 节点未找到", "SongView")
		return
	label.visible = should_show

## 生成当前歌曲列表的显示快照：布局缩放、分屏上下文与各项显示字段按顺序展开
func _build_display_snapshot() -> Array:
	var snapshot: Array = [_layout_scale(), split_panel_active, _is_split_context()]
	for song in current_songs:
		# track 可能为 int 或 float，按显示用的整数归一
		var track_raw = song.get("track", 0)
		var track_val: int = track_raw if typeof(track_raw) == TYPE_INT else int(roundf(float(track_raw)))
		snapshot.append([
			String(song.get("id", "")),
			String(song.get("name", "")),
			track_val,
			int(song.get("midi_count", 0)),
			String(song.get("cover_path", "")),
			String(song.get("coverHash", "")),
		])
	return snapshot

## 刷新显示
func _refresh_display() -> void:
	var is_active := UiStatMGR.current_state == UIStateManager.UIState.SONG_VIEW
	if not current_songs.is_empty():
		# 数据、布局与现有列表项都一致时保留原样，避免重复销毁重建打断封面加载与滚动状态
		var snapshot := _build_display_snapshot()
		var items_complete := list_items.size() == current_songs.size()
		if items_complete:
			for i in list_items.size():
				var it = list_items[i]
				if not is_instance_valid(it) or String(it.item_id) != String(current_songs[i].get("id", "")):
					items_complete = false
					break
		if items_complete and snapshot == _display_snapshot:
			if not _is_split_context():
				_set_no_items_visible(false)
			trigger_cover_chain()
			return
		# 清空现有项
		clear_items()
		_display_snapshot = []
	else:
		# 清空现有项
		clear_items()
		_display_snapshot = []

	if not _is_split_context():
		if current_songs.is_empty():
			if is_active:
				_set_no_items_visible(true)
			return
		# 列表非空，隐藏空提示
		_set_no_items_visible(false)

	var counter:int = 0
	var bg = ButtonGroup.new()
	# 添加新项
	for song in current_songs:
		var item = create_and_add_item(String(song.get("id", "")), "song")
		if item:
			(item as SongListItem).apply_list_layout(_layout_scale())
			item.setup_with_dict(self, song, counter, bg)
			if counter == 0:
				_apply_item_accent()
			counter += 1
	_display_snapshot = _build_display_snapshot()
	# 列表构建完成，触发未加载项的封面加载
	trigger_cover_chain()

func _gui_input(event: InputEvent) -> void:
	super._gui_input(event)

func _deferred_go_back() -> void:
	if current_songs.is_empty() and state_manager.current_state == UIStateManager.UIState.SONG_VIEW:
		state_manager.go_back()

## 从 DataManager 重新拉取并刷新列表（call_deferred 调用，确保在状态转换完成后执行）
func _refresh_from_data() -> void:
	if current_album_id.is_empty():
		return
	current_songs = data_manager.get_songs_by_album(current_album_id)
	# 就地搜索：命中歌曲 id 集合与当前列表取交集，保留原顺序（独立面板不套用专辑搜索词）
	if _is_split_context():
		_search_query = ""
	elif not _search_query.is_empty():
		_apply_song_search_filter()
	_refresh_display()
	_update_ss_count()
	# 先把容器高度按歌曲数撑开，确保 _restore_selected_song 等布局稳定时项位置已就绪
	_update_list_height()
	# 从 MidiView 返回：自动选中上次选中的歌曲并滚动定位
	if not _pending_restore_song_id.is_empty():
		var sid := _pending_restore_song_id
		_pending_restore_song_id = ""
		_restore_selected_song(sid)
	if current_songs.is_empty():
		if ChartDB.GetAlbum(current_album_id).is_empty():
			_deferred_go_back()

## 同步更新 SelectedAlbum 头部卡片（SongView 过渡时展示的选中专辑）的歌曲计数
func _update_ss_count() -> void:
	var album: Dictionary = ChartDB.GetAlbum(current_album_id)
	if album.is_empty():
		return
	var ss_node = GlobalNodes.selected_album
	if not is_instance_valid(ss_node):
		return
	var count_label = ss_node.get_node_or_null("%SongCount")
	if is_instance_valid(count_label):
		count_label.text = "%d" % album.get("song_ids", []).size()


func on_item_button_confirmed(index: int):
	if index < 0 or index >= current_songs.size():
		return
	var song: Dictionary = current_songs[index]
	GLogger.info("选择歌曲: %s" % song.get("name", ""), "SongView")
	last_confirmed_song_id = String(song.get("id", ""))
	# 记录导航位置：进入 MidiView 时记录歌曲（保留 album；midi 由 MidiList 选中变化记录）
	NavigationState.save(current_album_id, last_confirmed_song_id, "")
	# 切换到MIDI视图
	state_manager.change_state(state_manager.UIState.MIDI_VIEW)
	event_bus.emit_song_selected(String(song.get("id", "")))

## 从 MidiView 返回时自动选中上次选中的歌曲
## 找到索引后先选中，等 Song_List 入场动画播完（布局已稳定）再平滑滚动到视口中部
func _restore_selected_song(song_id: String, wait_transition: bool = true) -> void:
	if list_items.is_empty() or song_id.is_empty():
		return
	var idx := -1
	for i in list_items.size():
		var it: Control = list_items[i]
		if is_instance_valid(it) and String(it.item_id) == song_id:
			idx = i
			break
	if idx < 0:
		GLogger.info("恢复选中歌曲: id=%s 不在列表中" % song_id, "SongView")
		return
	# 等 Song_List 入场动画播完（此时列表布局已稳定），避免过早定位把目标算成 0
	if wait_transition:
		await AniMGR.scene_transition_fin
	await get_tree().process_frame
	select_item(idx)
	if not is_inside_tree() or idx >= list_items.size():
		return
	_center_snap_to(idx)

## 平滑滚动到指定项，使其顶部对齐到本视图视口的中部高度
## 项的局部 position.y 即内容坐标（与当前滚动位置无关），目标滚动值 = 内容坐标 - 视口一半
func _center_snap_to(index: int) -> void:
	var item: Control = container.get_child(index)
	if item == null:
		return
	var center := maxf((size.y - item.size.y) / 2.0, 0.0)
	var maxv := int(get_v_scroll_bar().max_value)
	var target_scroll := clampi(int(item.position.y - center), 0, maxv)
	GLogger.debug("恢复选中歌曲滚动: target=%d max=%d" % [target_scroll, maxv], "SongView")
	# 平滑吸附动画：直接补间 scroll_vertical 到位
	var tween := create_tween()
	tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_property(self, "scroll_vertical", float(target_scroll), 0.3)
