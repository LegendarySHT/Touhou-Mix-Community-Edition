## 专辑视图
## 显示所有专辑列表，支持排序和搜索
extends BaseScrollList

class_name AlbumView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 当前显示的专辑列表
var current_albums: Array = []

## 上次点进 SongView 的专辑 id（退回 AlbumView 时用于吸附回该专辑）
var _last_opened_album_id: String = ""

## 本次进入 AlbumView 前的旧状态（state_changed 的 old 记录）
## 用于区分"从专辑子视图（Song/Midi/Track）退回"与"从设置等平行视图退回"：
## 前者 _last_opened_album_id 权威，后者应保持当前位置、忽略陈旧专辑
var _prev_state_on_return: UIStateManager.UIState = UIStateManager.UIState.NONE

## 排序引擎引用
@onready var data_manager: DataManager = DataMGR
@onready var event_bus: EventBus = EvtBus

## 加载 generation（单调递增，使在途加载循环自动失效；替代 LazyListLoader 取消机制）
var _load_generation: int = 0
var _album_build_bg: ButtonGroup
## 展开/收起动画协调：同一帧内所有变化的项共用同一补间，保证进度一致、高度总和稳定
var _album_toggle_tween: Tween = null
var _album_toggle_targets: Dictionary = {}   # 正在播放的项 -> 目标展开态
var _album_toggle_pending: Dictionary = {}   # 本帧待启动的项 -> 目标展开态
var _album_toggle_flush_queued: bool = false
## 展开动画期间同步驱动滚动到最终吸附位置，避免动画结束后再吸附造成列表反向回弹
var _album_toggle_scroll_active: bool = false
var _album_toggle_scroll_target: int = 0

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
		push_error("AlbumView: Missing manager instances")
		return

	work_state = UIStateManager.UIState.ALBUM_VIEW
	snap_offset_y = 100
	if not get_viewport().size_changed.is_connected(_on_viewport_size_changed):
		get_viewport().size_changed.connect(_on_viewport_size_changed)
	selection_changed.connect(_on_album_selection_changed)
	# 设置直接相邻状态：切到不在此集合的状态时释放所有列表项封面
	# ALBUM_VIEW 相邻：SONG_VIEW（点进专辑）、SORTED_VIEW/STORE_VIEW/SETTINGS_VIEW（侧栏切换）
	set_adjacent_states([
		UIStateManager.UIState.SONG_VIEW,
		UIStateManager.UIState.SORTED_VIEW,
		UIStateManager.UIState.STORE_VIEW,
		UIStateManager.UIState.SETTINGS_VIEW,
	])

	# 连接事件
	data_manager.data_loaded.connect(_load_albums)
	event_bus.midi_deleted.connect(func(_id): _load_albums())
	event_bus.midis_deleted.connect(func(_ids): _load_albums())
	# 启动后全量/增量扫描完成，若谱面 album_id / song_id 归属有变化，仅在此统一刷新
	# 覆盖"结构变化但 charts_cache_validated/data_loaded 未触发 AlbumView 重建"的边角场景
	event_bus.charts_structure_changed.connect(_load_albums)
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
	ThemeMGR.unregister_theme_applier(self)

## 加载专辑数据（异步，避免阻塞主线程）
## keep_selection：按 id 保留当前选中专辑（从子视图退回时用，避免选中项收起再展开的跳动）
func _load_albums(keep_selection: bool = false) -> void:
	if not data_manager:
		return

	_search_query = EvtBus.current_search_query
	# 递增 generation，使之前在途的加载循环自动失效（旧循环检测到不匹配后 return）
	_load_generation += 1
	var my_generation := _load_generation
	var keep_album_id := ""
	if _split_open and not _split_album_id.is_empty():
		keep_album_id = _split_album_id
	elif keep_selection and selected_item >= 0 and selected_item < list_items.size():
		keep_album_id = list_items[selected_item].item_id
	current_albums = data_manager.get_sorted_albums()
	# 就地搜索：命中专辑 id 集合与当前列表取交集，保留原排序
	if not _search_query.is_empty():
		_apply_album_search_filter()

	await _refresh_display_async(my_generation, keep_album_id)
	if my_generation != _load_generation:
		return
	_validate_split_album_state()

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
	_album_toggle_pending[item] = toggled_on
	if not _album_toggle_flush_queued:
		_album_toggle_flush_queued = true
		call_deferred("_flush_album_item_toggle_anims")

## 启动本帧合并后的展开/收起补间；中断上一段动画时把其余参与者并入本次，避免旧项停在中间高度
func _flush_album_item_toggle_anims() -> void:
	_album_toggle_flush_queued = false
	if _album_toggle_pending.is_empty():
		return
	if _album_toggle_tween != null and _album_toggle_tween.is_valid():
		for item in _album_toggle_targets:
			if not _album_toggle_pending.has(item):
				_album_toggle_pending[item] = _album_toggle_targets[item]
	_clear_album_toggle_refs()
	var tween := AniMGR.create_managed_tween(self)
	if tween == null:
		push_error("AlbumView: Failed to create album expand animation tween")
		return
	tween.set_ease(Tween.EASE_OUT)
	tween.set_trans(Tween.TRANS_SINE)
	tween.set_parallel(true)
	_album_toggle_tween = tween
	_album_toggle_targets = _album_toggle_pending.duplicate()
	_album_toggle_pending.clear()
	for item in _album_toggle_targets:
		if not is_instance_valid(item) or not (item is AlbumListItem):
			continue
		var album_item := item as AlbumListItem
		album_item.expand_tween = tween
		album_item.add_expand_anim_to_tween(tween, bool(_album_toggle_targets[item]))
	_add_album_toggle_scroll_anim(tween)
	tween.finished.connect(func() -> void:
		if _album_toggle_tween != tween:
			return
		if _album_toggle_scroll_active:
			scroll_vertical = _album_toggle_scroll_target
			_album_toggle_scroll_active = false
			end_external_scroll_anim()
		for item in _album_toggle_targets:
			if is_instance_valid(item) and item is AlbumListItem:
				var album_item := item as AlbumListItem
				if album_item.expand_tween == tween:
					album_item.expand_tween = null
				album_item.album_name_label.refresh()
		_album_toggle_targets.clear()
		_album_toggle_tween = null
		tween.kill()
	)

## 在展开/收起动画中同步把滚动滚到新选中项的最终吸附位置，避免动画结束后再吸附造成列表反向回弹
func _add_album_toggle_scroll_anim(tween: Tween) -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		return
	if container == null or selected_item < 0 or selected_item >= list_items.size():
		return
	var selected := list_items[selected_item] as AlbumListItem
	if not is_instance_valid(selected) or not _album_toggle_targets.has(selected) \
			or not bool(_album_toggle_targets[selected]):
		return
	var selected_control := selected as Control
	if selected_control.get_parent() != container:
		return
	var total_delta: float = 0.0
	var top_delta: float = 0.0
	var before_selected := true
	for child in container.get_children():
		if not (child is AlbumListItem):
			continue
		var item := child as AlbumListItem
		var cur_h: float = item.custom_minimum_size.y
		var final_h: float = cur_h
		if _album_toggle_targets.has(item):
			final_h = item.get_toggle_target_size(bool(_album_toggle_targets[item])).y
		var delta := final_h - cur_h
		total_delta += delta
		if child == selected_control:
			before_selected = false
		elif before_selected:
			top_delta += delta
	# 目标：动画结束时新选中项顶部正好位于 snap_offset_y
	var distance: float = selected_control.global_position.y - global_position.y - snap_offset_y
	var vbar := get_v_scroll_bar()
	var max_scroll_final: float = maxf(vbar.max_value - vbar.page + total_delta, 0.0)
	var target_scroll := roundi(clampf(float(scroll_vertical) + distance + top_delta, 0.0, max_scroll_final))
	selected.expand_snap_managed_by_parent = true
	if target_scroll == scroll_vertical:
		return
	var start_scroll := scroll_vertical
	begin_external_scroll_anim()
	_album_toggle_scroll_active = true
	_album_toggle_scroll_target = target_scroll
	tween.tween_method(_set_album_toggle_scroll, float(start_scroll), float(target_scroll), AlbumListItem.EXPAND_TWEEN_DURATION)

## 展开/收起动画的滚动补间回调
func _set_album_toggle_scroll(value: float) -> void:
	scroll_vertical = roundi(value)

## 终止共享补间并解除参与项的 Tween 引用
func _clear_album_toggle_refs() -> void:
	var tween: Tween = _album_toggle_tween
	if tween != null and tween.is_valid():
		tween.kill()
	if _album_toggle_scroll_active:
		_album_toggle_scroll_active = false
		end_external_scroll_anim()
	for item in _album_toggle_targets:
		if is_instance_valid(item) and item is AlbumListItem:
			var album_item := item as AlbumListItem
			if album_item.expand_tween == tween:
				album_item.expand_tween = null
			album_item.expand_snap_managed_by_parent = false
	_album_toggle_tween = null
	_album_toggle_targets.clear()

## 列表重建或退出时停止展开/收起动画并丢弃待启动项
func _stop_album_toggle_anims() -> void:
	_album_toggle_pending.clear()
	_clear_album_toggle_refs()

## 异步刷新显示：两阶段构建
## Phase A（同步、无 await）：裁剪多余项 + 一帧内建满全部节点，仅绑定身份（bind_with_dict）
##   —— 项高固定（tscn custom_minimum_size），滚动条长度只由 add_child 时机决定，一帧完成即立即稳定
## Phase B（异步）：每帧分批填充显示（fill_display：标签/封面/名称滚动），ChartDB 封面查询摊到帧间
## generation 守卫与复用逻辑保持不变（避免 clear_items 全清重建造成的闪烁 + 封面重载）
## keep_album_id：Phase A 之后按 id 重新选中该专辑（Phase B 填充时 keep_expanded 会保住它的展开态）
func _refresh_display_async(my_generation: int, keep_album_id: String = "") -> void:
	_stop_album_toggle_anims()
	var is_active := UiStatMGR.current_state == UIStateManager.UIState.ALBUM_VIEW
	
	if current_albums.is_empty():
		clear_items()
		if %NoItems and is_active:
			%NoItems.visible = true
		return

	# 列表非空，隐藏空提示
	%NoItems.visible = false

	var had_items: bool = not list_items.is_empty()

	# ===== Phase A：建足节点（滚动条立即稳定） =====
	# 同步项数：多余的从尾部清理（释放封面使在途回调失效）
	var target_count: int = current_albums.size()
	var existing_count: int = list_items.size()
	if existing_count > target_count:
		for i in range(existing_count - 1, target_count - 1, -1):
			var extra_item: ListItemBase = list_items[i]
			if is_instance_valid(extra_item):
				if extra_item is CoverListItemBase:
					(extra_item as CoverListItemBase).release_cover()
				if extra_item.get_parent() == container:
					container.remove_child(extra_item)
				extra_item.queue_free()
			list_items.remove_at(i)
		# 裁剪后等待一帧：让 queue_free 的节点从容器移除，再继续建新项/连头尾
		await get_tree().process_frame
		# await 后校验:若期间被新调用取代,静默退出
		if my_generation != _load_generation:
			return

	# 重置选中与吸附状态（复用项内容已变，原选中索引不再有效）
	selected_item = -1
	need_snap = false
	_snap_active = false

	_album_build_bg = ButtonGroup.new()
	existing_count = list_items.size()

	# 新建节点分帧
	const BUILD_BATCH_SIZE := 24
	var counter := 0
	var built := 0
	for album in current_albums:
		var item
		if counter < existing_count:
			# 复用现有项：仅绑定新身份（显示在 Phase B 填充）
			item = list_items[counter]
		else:
			# 新建项；空列表重建的首项触发停止 Loading + fade-in
			item = create_and_add_item(String(album.get("id", "")), "album")
			if not had_items and counter == 0:
				_on_album_first_step()
			built += 1
		item.bind_with_dict(self, album, counter, _album_build_bg)
		var widths := _current_album_widths()
		item.apply_list_widths(widths[0], widths[1], widths[2], widths[3])
		if counter == 0:
			_apply_item_accent()
		counter += 1
		# 每建满一批让出一帧；放在 bind 之后，确保中途被新 generation 取代时不会留下未绑定按钮的残项
		if built > 0 and built % BUILD_BATCH_SIZE == 0:
			await get_tree().process_frame
			if my_generation != _load_generation:
				return

	# 保留原有选中（返回本页时）：必须在 Phase B 之前选中，
	# 否则 fill_display 会先把该项按折叠态复位，画面上一收一张
	if not keep_album_id.is_empty():
		var keep_idx := _album_index(keep_album_id)
		if keep_idx >= 0:
			select_item(keep_idx)

	# ===== Phase B：异步分批填充显示 =====
	const FILL_BATCH_SIZE := 6
	var filled := 0
	for item in list_items:
		# generation 校验:若期间被新调用取代,静默退出（新调用会自行构建列表）
		if my_generation != _load_generation:
			return
		if is_instance_valid(item):
			(item as AlbumListItem).fill_display()
			filled += 1
			if filled % FILL_BATCH_SIZE == 0:
				await get_tree().process_frame
				# await 后校验:若期间被新调用取代,静默退出
				if my_generation != _load_generation:
					return

	# 最终校验:仅当本次 generation 仍最新时触发未加载项封面加载
	if my_generation == _load_generation:
		trigger_cover_chain()


## 首个专辑项出现时：停止 Loading + fade-in
func _on_album_first_step() -> void:
	AniMGR.create_managed_tween(self).tween_property(self, "modulate:a", 1.0, 0.3)

func _process(delta):
	super._process(delta)

	if selected_item == -1 and not is_scrolling():
		need_snap = true

func _gui_input(event: InputEvent) -> void:
	super._gui_input(event)

func reset_selection():
	if selected_item == -1:
		return
	var node: Variant = get_selected_node()
	if node != null and node.button != null:
		node.button.button_pressed = false
	else:
		push_warning("AlbumView.reset_selection: selected item unavailable")
	selected_item= -1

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
	while list_items.is_empty() and wait < 10:
		await get_tree().process_frame
		wait += 1
	if list_items.is_empty():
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
		if selected_item != -1 and selected_item < list_items.size():
			_restore_scroll_to_index(selected_item)
			return
		_restore_scroll_to_index(0)
		return
	# 平行视图返回：尊重当前选中/当前位置，不跳去陈旧专辑
	if selected_item != -1 and selected_item < list_items.size():
		_restore_scroll_to_index(selected_item)
	# selected_item == -1（自动吸附尚未选定）时不动，交由 _process 吸附到当前可见项，避免矫位到第一项

## 恢复到指定项：仅当目标距离当前很远（如启动恢复、列表仍停在顶部）时，
## 先把滚动值预置到目标前一屏，再做最后一段短吸附补完；距离短时不做任何滚动
## 值预处理，直接复用原本的强制吸附（避免手动改滚动值打断吸附态、造成选中项收起再重选）
func _restore_scroll_to_index(index: int) -> void:
	if list_items.is_empty() or index < 0 or index >= list_items.size():
		return
	var target_scroll: int = int(container.get_child(index).position.y) - int(snap_offset_y)
	if absf(target_scroll - scroll_vertical) > size.y:
		# 从远处恢复：预置滚动到目标前一屏，再由 force_snap_to 短吸附补完最后这段
		scroll_vertical = maxi(target_scroll - int(size.y), 0)
	force_snap_to(index)

## 预热返回位置：把选中项、滚动位置与视窗封面提前摆好。
## 只在视图不可见时被调用（从 MidiView 退回 SongView），所以全部按"立即置位、不播动画"处理；
## 真正退回 AlbumView 时就不会再从旧位置大跳一次、封面也不会现加载。
## 同时把选中项切到目标专辑：AnimationManager 取 SelectedAlbum 头卡数据时优先读它，
## 直达路径（商店跳转 / 启动恢复 / 外部导入）原来会停在旧专辑上。
func _apply_warmup() -> void:
	if _warmup_album_id.is_empty():
		return
	# 列表可能还在分帧构建（启动直达路径）：等它就绪，避免在残缺列表上算位置
	var wait := 0
	while list_items.size() != current_albums.size() and wait < 10:
		if not is_inside_tree():
			return
		await get_tree().process_frame
		wait += 1
	if list_items.is_empty() or list_items.size() != current_albums.size():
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
	if idx < 0 or idx >= list_items.size() or container == null \
			or idx >= container.get_child_count():
		return scroll_vertical
	var item: Control = container.get_child(idx)
	if item == null:
		return scroll_vertical
	return maxi(int(item.position.y) - int(snap_offset_y), 0)

## 预热目标附近的封面：只补一两屏，多了会和 SongView 自己的封面加载抢队列
func _preload_album_covers(idx: int) -> void:
	if list_items.is_empty():
		return
	_load_covers_in_range(maxi(idx - 1, 0), mini(idx + 4, list_items.size() - 1),
		_cover_chain_generation)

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
	if container.get_child(index).expand_tween:
		await container.get_child(index).expand_tween.finished
	# 记录导航位置：进入 SongView 时记录所选专辑（清空更深的 song/midi 记录）
	NavigationState.save(album_id, "", "")
	event_bus.album_selected.emit(album_id)
	UiStatMGR.change_state(UiStatMGR.UIState.SONG_VIEW)


func _on_random_select_btn_pressed() -> void:
	if work_state != UiStatMGR.current_state:
		return
	if _split_open and _split_panel_on_screen:
		return
	if current_albums.is_empty() or list_items.is_empty():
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
	for item in list_items:
		if item is AlbumListItem:
			(item as AlbumListItem).apply_list_widths(widths[0], widths[1], widths[2], widths[3])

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
		push_error("AlbumView: SongList 正常布局 offset_top 未记录")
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
	while list_items.is_empty() and wait < 10:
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
