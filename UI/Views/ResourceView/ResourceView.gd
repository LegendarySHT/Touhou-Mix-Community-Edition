## 资源管理页（原 DelView 重做）
##
## 位置与生命周期不变：作为 SettingView 的兄弟节点从左侧滑入，回到设置列表时保留节点。
## 视觉改为商店式：顶部搜索 + 标签页，内容为小卡片；歌曲页额外有底部“待操作列表”抽屉。
##
## 歌曲页：点击卡片加入/移出待操作列表，动作对整个列表生效
##         （删除人声 / 删除歌曲 / 重置歌曲 / 加入收藏夹 / 清空列表）。
## 其它页：点击卡片直接弹确认框删除，没有待操作列表。
extends Control

enum Tab { SONGS, SKINS, EFFECTS, SOUNDFONTS, BACKGROUNDS }
const TAB_COUNT := 5

const CARD_SCENE := preload("res://UI/Views/ResourceView/ResourceCard.tscn")
const PENDING_ROW_SCENE := preload("res://UI/Views/ResourceView/ResourcePendingRow.tscn")
const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

const CARD_COLUMNS := 3
const CARD_ROW_GAP := 12.0
const CARD_COL_GAP := 16.0
const CARD_MARGIN_ROWS := 2
const PENDING_COLLAPSED_H := 148.0
const PENDING_EXPANDED_H := 500.0

const SEARCH_PLACEHOLDERS := [
	"搜索歌曲 / 作者 / 专辑",
	"搜索皮肤",
	"搜索特效",
	"搜索音源",
	"搜索背景",
]
const EMPTY_TEXTS := ["没有找到歌曲", "没有皮肤", "没有特效", "没有音源", "没有背景图"]

var _current_tab: int = Tab.SONGS
var _tab_buttons: Array[Button] = []
var _entered: bool = false
var _busy: bool = false

## 页面容器（TabContainer，内部只有一页可见；下标与 Tab 一致）
## 场景里没给 Pages 标 unique_name_in_owner，这里按路径取
@onready var _page_tabs: TabContainer = $Pages

var _search_text: String = ""
var _search_timer: SceneTreeTimer = null

# ── 歌曲 ──
var _song_items: Array = []
var _song_loaded: bool = false
var _song_applied_query: String = ""
var _vocal_folders: Dictionary = {}
var _song_vlist: VirtualListLib = null

# 封面路径按需解析：只处理当前绑定的可见卡片，每帧少量，避免进入页面时扫全库
var _cover_paths: Dictionary = {}
var _cover_path_queue: Array[String] = []
var _cover_path_queued: Dictionary = {}
var _load_token := 0

# ── 其它资源页 ──
var _resource_items: Dictionary = {}
var _resource_loaded: Dictionary = {}
var _resource_view: Dictionary = {}
var _resource_vlists: Dictionary = {}

# ── 待操作列表（仅歌曲页） ──
var _pending: Dictionary = {}
var _pending_order: Array[String] = []
var _pending_expanded: bool = false
var _pending_vlist: VirtualListLib = null
## 虚拟列表延迟到首次进入资源页时创建，避免设置页初始化时同步构建卡片池
var _vlists_ready: bool = false
## 主题样式延迟到进入资源页时应用，避免设置页初始化时刷新隐藏的整页样式
var _theme_dirty: bool = true

var _bind_animate: bool = false

## 「池里当前绑定对应哪一份数据/筛选」的签名，下标与 Tab 一致。
## 切走再切回来时签名不变就整页跳过：卡片节点本来就还留在各自标签页的池里
var _bound_sig: Dictionary = {}
## 数据版本：每次重新取数（加载 / 重扫 / 删除）都会 +1，进入签名
var _data_ver: int = 0

# 各标签页的空状态文案（空串 = 有内容）。五个页面共用同一个 PageEmpty 标签，
# 切页时按当前标签页的文案刷新，所以不能直接往标签上写状态
var _empty_text: Dictionary = {
	Tab.SONGS: "正在加载…",
	Tab.SKINS: "",
	Tab.EFFECTS: "",
	Tab.SOUNDFONTS: "",
	Tab.BACKGROUNDS: "",
}

# 各标签页的滚动容器与列表内容，下标与 Tab 一致
var _resource_scrolls: Array[ScrollContainer] = []
var _resource_lists: Array[Control] = []

func _ready() -> void:
	%CountText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%PendingCount.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%PageEmpty.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_tab_buttons = [
		%SongsTabBtn,
		%SkinsTabBtn,
		%EffectsTabBtn,
		%SoundfontsTabBtn,
		%BackgroundsTabBtn,
	]
	_resource_scrolls = [
		%SongsScroll, %SkinsScroll, %EffectsScroll, %SoundfontsScroll, %BackgroundsScroll,
	]
	_resource_lists = [
		%SongsList, %SkinsList, %EffectsList, %SoundfontsList, %BackgroundsList,
	]
	_setup_icons()
	_connect_ui()
	_setup_focus_tabs()
	_select_tab(Tab.SONGS, true)
	_update_pending_ui()
	UiStatMGR.state_changed.connect(_on_ui_state_changed)
	if ServiceHub.fs:
		ServiceHub.fs.resources_ready.connect(_on_resources_ready)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not get_viewport().size_changed.is_connected(_on_viewport_size_changed):
		get_viewport().size_changed.connect(_on_viewport_size_changed)
	call_deferred("_update_tab_underline", true)

## 视口尺寸或 UI 缩放变化后重排顶栏与卡片网格
func _on_viewport_size_changed() -> void:
	if is_inside_tree() and _entered:
		_apply_layout()


func _exit_tree() -> void:
	if _song_vlist:
		_song_vlist.release()
	if _pending_vlist:
		_pending_vlist.release()
	for vl in _resource_vlists.values():
		if vl:
			vl.release()
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


func _setup_icons() -> void:
	%SearchIcon.texture = StoreIconsLib.search()
	_tab_buttons[Tab.SONGS].icon = StoreIconsLib.song()
	_tab_buttons[Tab.SKINS].icon = StoreIconsLib.skin()
	_tab_buttons[Tab.EFFECTS].icon = StoreIconsLib.effect()
	_tab_buttons[Tab.SOUNDFONTS].icon = StoreIconsLib.soundfont()
	_tab_buttons[Tab.BACKGROUNDS].icon = StoreIconsLib.atlas(3, 240, 0)


func _setup_song_vlist() -> void:
	_song_vlist = VirtualListLib.new()
	_configure_card_vlist(_song_vlist)
	_song_vlist.margin_rows = CARD_MARGIN_ROWS
	_song_vlist.on_row_ready = _on_card_ready
	_song_vlist.on_row_bind = _bind_song_card
	_song_vlist.setup(%SongsScroll, %SongsList, CARD_SCENE)


func _setup_pending_vlist() -> void:
	_pending_vlist = VirtualListLib.new()
	_pending_vlist.auto_remeasure_on_scale = false
	_pending_vlist.columns = 1
	_pending_vlist.row_gap = 2.0
	_pending_vlist.margin_rows = 4
	_pending_vlist.on_row_ready = _on_pending_row_ready
	_pending_vlist.on_row_bind = _bind_pending_row
	_pending_vlist.setup(%PendingScroll, %PendingList, PENDING_ROW_SCENE)


## 首次进入资源页时再建立歌曲列表与待操作列表
func _ensure_vlists_ready() -> void:
	if _vlists_ready:
		return
	_vlists_ready = true
	_setup_song_vlist()
	_setup_pending_vlist()
	_layout_sig = ""
	_apply_layout()
	_update_pending_ui()


func _connect_ui() -> void:
	for i in _tab_buttons.size():
		_tab_buttons[i].pressed.connect(_on_tab_pressed.bind(i))
		_tab_buttons[i].resized.connect(func() -> void:
			if i == _current_tab:
				_update_tab_underline(true)
		)
	%TopBarPanel.resized.connect(func() -> void: _update_tab_underline(true))
	%SearchEdit.text_changed.connect(_on_search_changed)
	%SearchEdit.text_submitted.connect(_on_search_submitted)
	%SelectAllBtn.pressed.connect(_on_select_all_pressed)
	%ExpandBtn.pressed.connect(_on_expand_pressed)
	%DeleteVocalBtn.pressed.connect(_on_delete_vocal_pressed)
	%DeleteSongBtn.pressed.connect(_on_delete_song_pressed)
	%ResetBtn.pressed.connect(_on_reset_pressed)
	%FavBtn.pressed.connect(_on_favorite_pressed)
	%ClearBtn.pressed.connect(_on_clear_pressed)


# ══════════════════════════════════════════════════════
#  设置页生命周期（SettingView 调用）
# ══════════════════════════════════════════════════════

func on_entered() -> void:
	_entered = true
	_ensure_vlists_ready()
	if _theme_dirty:
		apply_theme()
	ServiceHub.textScroll.resume_page(self)
	var need_load := _current_tab == Tab.SONGS \
		and (not _song_loaded or _song_applied_query != _search_text.strip_edges())
	if _current_tab != Tab.SONGS:
		need_load = not bool(_resource_loaded.get(_current_tab, false))
	if need_load:
		_show_loading_state(_current_tab)
		_schedule_tab_load(_current_tab, 0.55 if _current_tab == Tab.SONGS else 0.20)
	else:
		_rebuild_current_tab()
	_update_pending_ui()
	_update_tab_underline(true)


func _show_loading_state(tab: int) -> void:
	_set_empty(tab, "正在加载…")
	%CountText.text = "…"


## 数据加载分帧/延时：先让页面切换或滑入动画开始，再构建列表。
## token 用于在用户快速切换标签时丢弃过期的加载任务。
func _schedule_tab_load(tab: int, delay: float) -> void:
	_load_token += 1
	var token := _load_token
	await get_tree().create_timer(delay).timeout
	if token != _load_token or not _entered or _current_tab != tab:
		return
	_ensure_tab_data(tab)
	_rebuild_current_tab()
	_update_pending_ui()


func on_exited_to_setting_list() -> void:
	_entered = false
	_load_token += 1
	_stop_search_timer()
	_search_text = ""
	%SearchEdit.text = ""
	_set_pending_expanded(false, true)
	ServiceHub.textScroll.suspend_page(self)


func _on_ui_state_changed(old_state: int, new_state: int) -> void:
	if old_state == UIStateManager.UIState.SETTINGS_VIEW \
			and new_state != UIStateManager.UIState.SETTINGS_VIEW:
		_release_all()


func _release_all() -> void:
	_entered = false
	_load_token += 1
	_stop_search_timer()
	_search_text = ""
	%SearchEdit.text = ""
	_song_items.clear()
	_song_loaded = false
	_song_applied_query = ""
	_vocal_folders.clear()
	_cover_paths.clear()
	_cover_path_queue.clear()
	_cover_path_queued.clear()
	_resource_items.clear()
	_resource_loaded.clear()
	_resource_view.clear()
	_pending.clear()
	_pending_order.clear()
	# 池已清空：签名同步作废，下次进入必然重建
	_bound_sig.clear()
	_set_pending_expanded(false, true)
	if _song_vlist:
		_song_vlist.clear()
	for vl in _resource_vlists.values():
		if vl:
			vl.clear()
	if _pending_vlist:
		_pending_vlist.clear()
	_update_pending_ui()


# ══════════════════════════════════════════════════════
#  标签页 / 搜索
# ══════════════════════════════════════════════════════

func _on_tab_pressed(tab: int) -> void:
	if tab == _current_tab:
		return
	_select_tab(tab, false)


## 顶部页签按 Tab 切换，页内控件交给方向键
func _setup_focus_tabs() -> void:
	var bar := FocusTabBar.new()
	bar.root = _tab_buttons[0].get_parent()
	bar.page_root = self
	bar.buttons_fn = func() -> Array: return _tab_buttons.duplicate()
	bar.current_fn = func() -> int: return _current_tab
	bar.select_fn = func(i: int) -> void: _select_tab(i, false)
	FocusMGR.register_tab_bar(bar)


## 当前页签按钮，供外层设置页决定焦点落点
func active_tab_button() -> Control:
	if _current_tab >= 0 and _current_tab < _tab_buttons.size():
		return _tab_buttons[_current_tab]
	return null


func _select_tab(tab: int, instant: bool) -> void:
	var old_tab := _current_tab
	_current_tab = tab
	if old_tab != tab:
		_stop_search_timer()
		_search_text = ""
		%SearchEdit.text = ""
	for i in _tab_buttons.size():
		_tab_buttons[i].set_pressed_no_signal(i == tab)
	_page_tabs.current_tab = clampi(tab, 0, TAB_COUNT - 1)
	if not instant:
		ServiceHub.textScroll.suspend_page(_page_node(old_tab))
	ServiceHub.textScroll.resume_page(_page_node(tab))
	%SearchEdit.placeholder_text = SEARCH_PLACEHOLDERS[tab]
	# 待操作抽屉现在挂在歌曲页里，切页由容器负责显隐，不再手动开关
	_sync_empty()
	_update_tab_underline(instant)

	# 入场动画先起步：列表构建是同步重活（卡片绑定 + 贴图路径解析），
	# 排在动画前面会把切页那一帧整帧吃掉，看起来就是「卡一下、没有动画」
	if not instant:
		_animate_page_in(_page_node(tab))

	if _entered:
		if _tab_needs_load(tab):
			_show_loading_state(tab)
			_schedule_tab_load(tab, 0.26)
		elif instant:
			_rebuild_current_tab()
		else:
			_rebuild_current_tab.call_deferred()
	else:
		_update_count_for_current()


## 逻辑标签页对应的页面节点（TabContainer 子节点，下标与 Tab 一致）
func _page_node(tab: int) -> Control:
	return _page_tabs.get_child(clampi(tab, 0, TAB_COUNT - 1)) as Control


## 设置某标签页的空状态（text 为空 = 有内容）。共享标签只刷新当前页
func _set_empty(tab: int, text: String) -> void:
	_empty_text[tab] = text
	if tab == _current_tab:
		_sync_empty()


## 把共享空状态标签刷成当前标签页的文案
func _sync_empty() -> void:
	var text := str(_empty_text.get(_current_tab, ""))
	%PageEmpty.text = I18n.t(text) if not text.is_empty() else ""
	%PageEmpty.visible = not text.is_empty()


func _tab_needs_load(tab: int) -> bool:
	if tab == Tab.SONGS:
		return not _song_loaded or _song_applied_query != _search_text.strip_edges()
	return not bool(_resource_loaded.get(tab, false))


func _ensure_tab_data(tab: int) -> void:
	if tab == Tab.SONGS:
		# 搜索词在切 tab 时会被清空；用「已应用的查询」判断，避免拿着上一次的过滤结果不重载
		if not _song_loaded or _song_applied_query != _search_text.strip_edges():
			_load_song_items()
		return
	if not bool(_resource_loaded.get(tab, false)):
		_build_resource_items(tab)
		_resource_loaded[tab] = true


func _rebuild_current_tab() -> void:
	_rebuild_tab_cards(_current_tab)


## 重建指定标签页的卡片。数据版本与筛选词都没变时直接跳过：
## 切标签只是把整个池挪出视口，节点、贴图和绑定都还在，
## 重新 set_total + 全量重绑等于把切页那一帧白送掉
func _rebuild_tab_cards(tab: int) -> void:
	var sig := "%d|%s" % [_data_ver, _search_text.strip_edges()]
	if str(_bound_sig.get(tab, "")) == sig:
		_update_count_for_current()
		return
	_bound_sig[tab] = sig
	if tab == Tab.SONGS:
		_rebuild_song_cards()
	else:
		_rebuild_resource_cards(tab)


func _on_search_changed(text: String) -> void:
	_search_text = text
	if _current_tab == Tab.SONGS:
		_stop_search_timer()
		_search_timer = get_tree().create_timer(0.28)
		_search_timer.timeout.connect(_apply_search)
	elif _current_tab >= Tab.SKINS:
		if _entered:
			_rebuild_tab_cards(_current_tab)


func _on_search_submitted(_text: String) -> void:
	_apply_search()


func _apply_search() -> void:
	_stop_search_timer()
	if not _entered:
		return
	if _current_tab == Tab.SONGS:
		_load_song_items()
		_rebuild_tab_cards(Tab.SONGS)
	else:
		_rebuild_tab_cards(_current_tab)


func _stop_search_timer() -> void:
	if _search_timer and _search_timer.timeout.is_connected(_apply_search):
		_search_timer.timeout.disconnect(_apply_search)
	_search_timer = null


func _update_tab_underline(instant: bool) -> void:
	if _tab_buttons.is_empty():
		return
	var btn := _tab_buttons[clampi(_current_tab, 0, _tab_buttons.size() - 1)]
	if btn.size.x <= 0.0 or %TopBarPanel.size.y <= 0.0:
		return
	var bar_pos: Vector2 = btn.global_position - %TopBarPanel.global_position
	var target_pos := Vector2(bar_pos.x + 8.0, %TopBarPanel.size.y - 4.0)
	var target_size := Vector2(maxf(btn.size.x - 16.0, 16.0), 4.0)
	if instant:
		%TabUnderlinePanel.position = target_pos
		%TabUnderlinePanel.size = target_size
		return
	var tw := AniMGR.create_managed_tween(%TabUnderlinePanel, "resource_tab_underline")
	if tw == null:
		%TabUnderlinePanel.position = target_pos
		%TabUnderlinePanel.size = target_size
		return
	tw.set_parallel(true)
	tw.tween_property(%TabUnderlinePanel, "position", target_pos, 0.24) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.tween_property(%TabUnderlinePanel, "size", target_size, 0.24) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _animate_page_in(page: Control) -> void:
	page.offset_transform_enabled = true
	page.offset_transform_visual_only = false
	page.offset_transform_position = Vector2(0, 16)
	page.modulate.a = 0.0
	var tw := AniMGR.create_managed_tween(page, "resource_page_in")
	if tw == null:
		page.offset_transform_position = Vector2.ZERO
		page.modulate.a = 1.0
		return
	tw.set_parallel(true)
	tw.tween_property(page, "modulate:a", 1.0, 0.18) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.tween_property(page, "offset_transform_position", Vector2.ZERO, 0.24) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _update_count_for_current() -> void:
	if _current_tab == Tab.SONGS:
		%CountText.text = I18n.fmt("%d 首", [_song_items.size()])
	else:
		var arr: Array = _resource_view.get(_current_tab, [])
		%CountText.text = I18n.fmt("%d 项", [arr.size()])


## 语言切换：作废各标签页含文案的缓存并按当前语言重建当前页
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	var tab := _current_tab
	var was_song_loaded := _song_loaded
	var was_resource_loaded := bool(_resource_loaded.get(tab, false))
	_song_items.clear()
	_song_loaded = false
	_song_applied_query = ""
	_resource_items.clear()
	_resource_loaded.clear()
	_resource_view.clear()
	_bound_sig.clear()
	_sync_empty()
	_update_pending_ui()
	if not _entered:
		_update_count_for_loading()
		return
	if tab == Tab.SONGS:
		if was_song_loaded:
			_load_song_items()
			_rebuild_tab_cards(Tab.SONGS)
		else:
			_update_count_for_loading()
	elif was_resource_loaded:
		_build_resource_items(tab)
		_resource_loaded[tab] = true
		_rebuild_tab_cards(tab)
	else:
		_update_count_for_loading()


## 加载态计数保持占位省略号（语言切换时不要被刷新成 0）
func _update_count_for_loading() -> void:
	if _empty_text.get(_current_tab, "") == "正在加载…":
		%CountText.text = "…"
	else:
		_update_count_for_current()


# ══════════════════════════════════════════════════════
#  歌曲卡片 / 待操作列表
# ══════════════════════════════════════════════════════

func _on_card_ready(node) -> void:
	if node.has_signal("clicked"):
		node.clicked.connect(_on_card_clicked)


func _bind_song_card(node, idx: int) -> void:
	if idx < 0 or idx >= _song_items.size():
		return
	var item := _ensure_song_item(idx)
	var key := str(item.get("key", ""))
	if not item.has("cover_path"):
		if _cover_paths.has(key):
			item["cover_path"] = _cover_paths[key]
		else:
			_queue_cover_path(key)
	node.call("setup", item, _pending.has(key), _bind_animate)


func _queue_cover_path(key: String) -> void:
	if key.is_empty() or _cover_paths.has(key) or _cover_path_queued.has(key):
		return
	_cover_path_queued[key] = true
	_cover_path_queue.append(key)


## 每帧只解析极少量封面路径；ChartDB.GetCoverPath 只查 DB，不做 FileAccess 存在性检查。
func _process(_delta: float) -> void:
	if not _entered or _current_tab != Tab.SONGS or _cover_path_queue.is_empty():
		return
	var budget := 2
	while budget > 0 and not _cover_path_queue.is_empty():
		var key: String = _cover_path_queue.pop_front()
		_cover_path_queued.erase(key)
		if _cover_paths.has(key):
			continue
		var path := ""
		if ChartDB != null and ChartDB.IsOpen():
			path = str(ChartDB.GetCoverPath(key))
		_cover_paths[key] = path
		for node in _song_vlist.bound_nodes():
			var bound_item: Dictionary = node.get("item")
			if str(bound_item.get("key", "")) == key:
				node.call("set_cover_path", path)
		budget -= 1


func _load_song_items() -> void:
	_data_ver += 1
	_refresh_vocal_folders()
	_song_items.clear()
	if ChartDB == null or not ChartDB.IsOpen():
		_song_loaded = false
		return
	var query := _search_text.strip_edges()
	# 只取 C# 投影，不在这里为 2000+ 首逐条构造卡片字典；
	# 真正绑定的可见卡片才走 _ensure_song_item，避免进入页面时主线程长阻塞。
	_song_items = ChartDB.GetSortedMidiListItems("", 0, 0, query)
	_song_loaded = true
	_song_applied_query = query.strip_edges()


func _ensure_song_item(idx: int) -> Dictionary:
	var raw: Dictionary = _song_items[idx]
	if str(raw.get("kind", "")) == "song":
		return raw
	var item := _make_song_item(raw)
	_song_items[idx] = item
	return item


func _make_song_item(p: Dictionary) -> Dictionary:
	var key := str(p.get("key", ""))
	var author := str(p.get("author_name", ""))
	if author.is_empty():
		author = str(p.get("artist_name", ""))
	var album := str(p.get("album_name", ""))
	var song := str(p.get("song_name", ""))
	var meta_parts: Array[String] = []
	if not song.is_empty():
		meta_parts.append(song)
	if not album.is_empty():
		meta_parts.append(album)
	var title := str(p.get("name", key))
	if title.is_empty():
		title = key
	var has_vocal := _vocal_folders.has(key)
	var is_builtin := bool(p.get("is_builtin", false)) or str(p.get("path", "")).begins_with("res://")
	if not is_builtin and ServiceHub.fs != null:
		is_builtin = ServiceHub.fs.is_builtin_chart(key)
	return {
		"kind": "song",
		"key": key,
		"title": title,
		"subtitle": author if not author.is_empty() else I18n.t("未知作者"),
		"meta": "  ·  ".join(meta_parts),
		"badge": "有人声" if has_vocal else "纯音乐",
		"has_vocal": has_vocal,
		"is_builtin": is_builtin,
	}

func _refresh_vocal_folders() -> void:
	_vocal_folders.clear()
	var fs_mgr := ServiceHub.fs
	if fs_mgr == null:
		return
	for entry in fs_mgr.audio_files_index:
		if not entry is Dictionary:
			continue
		var file_name := str(entry.get("file_name", ""))
		if file_name.get_basename().to_lower() != "vocal":
			continue
		var path := str(entry.get("path", ""))
		if path.is_empty():
			continue
		_vocal_folders[path.get_base_dir().get_file()] = true


func _rebuild_song_cards() -> void:
	if _song_vlist == null:
		return
	_bind_animate = true
	_song_vlist.set_total(_song_items.size(), true)
	_bind_animate = false
	_set_empty(Tab.SONGS, "" if not _song_items.is_empty() else
		("没有找到歌曲" if not _search_text.strip_edges().is_empty() else "没有谱面数据"))
	_update_count_for_current()
	_update_pending_ui()


func _on_card_clicked(item: Dictionary) -> void:
	if str(item.get("kind", "")) == "song":
		_toggle_pending(item)
		return
	_confirm_delete_resource(item)


func _toggle_pending(item: Dictionary) -> void:
	var key := str(item.get("key", ""))
	if key.is_empty():
		return
	if _pending.has(key):
		_pending.erase(key)
		_pending_order.erase(key)
	else:
		_pending[key] = item
		_pending_order.append(key)
	_refresh_song_card_selection()
	_update_pending_ui()


func _refresh_song_card_selection() -> void:
	if _song_vlist == null:
		return
	for node in _song_vlist.bound_nodes():
		if not is_instance_valid(node):
			continue
		var item = node.get("item")
		if item is Dictionary:
			node.call("set_selected", _pending.has(str(item.get("key", ""))))


func _on_pending_row_ready(node) -> void:
	if node.has_signal("remove_requested"):
		node.remove_requested.connect(_on_pending_remove)


func _bind_pending_row(node, idx: int) -> void:
	if idx < 0 or idx >= _pending_order.size():
		return
	var key := _pending_order[idx]
	var item: Dictionary = _pending.get(key, {})
	node.call("setup", item)


func _on_pending_remove(item: Dictionary) -> void:
	var key := str(item.get("key", ""))
	if key.is_empty():
		return
	_pending.erase(key)
	_pending_order.erase(key)
	_refresh_song_card_selection()
	_update_pending_ui()


func _on_select_all_pressed() -> void:
	if _busy or _song_items.is_empty():
		return
	for i in _song_items.size():
		var item := _ensure_song_item(i)
		var key := str(item.get("key", ""))
		if key.is_empty() or _pending.has(key):
			continue
		_pending[key] = item
		_pending_order.append(key)
	_refresh_song_card_selection()
	_update_pending_ui()


func _on_clear_pressed() -> void:
	_clear_pending()


func _clear_pending() -> void:
	if _pending.is_empty():
		return
	_pending.clear()
	_pending_order.clear()
	_refresh_song_card_selection()
	_update_pending_ui()


func _update_pending_ui() -> void:
	var count := _pending_order.size()
	%PendingTitle.text = "待操作列表"
	%PendingCount.text = I18n.fmt("%d 首", [count])
	%PendingEmpty.visible = _pending_expanded and count == 0
	if _pending_vlist:
		_pending_vlist.set_total(count, false)
		if _pending_expanded:
			_sync_pending_vlist()
	var can_act := count > 0 and not _busy
	for btn in [%DeleteVocalBtn, %DeleteSongBtn, %ResetBtn, %FavBtn]:
		btn.disabled = not can_act
	%ClearBtn.disabled = count == 0 or _busy
	%SelectAllBtn.disabled = _song_items.is_empty() or _busy


func _sync_pending_vlist() -> void:
	if _pending_vlist:
		_pending_vlist.sync(true)


func _on_expand_pressed() -> void:
	_set_pending_expanded(not _pending_expanded)


func _set_pending_expanded(expanded: bool, instant: bool = false) -> void:
	if expanded == _pending_expanded and not instant:
		return
	_pending_expanded = expanded
	%ExpandBtn.text = "收起" if expanded else "展开"
	if expanded:
		%PendingScroll.visible = true
		%PendingEmpty.visible = _pending_order.is_empty()
	var target_top := -_pending_expanded_h() if expanded else -_pending_collapsed_h()
	if instant:
		%PendingBarPanel.offset_top = target_top
		%PendingScroll.visible = expanded
		if expanded:
			_sync_pending_vlist.call_deferred()
		return
	var tw := AniMGR.create_managed_tween(%PendingBarPanel, "resource_pending_bar")
	if tw == null:
		%PendingBarPanel.offset_top = target_top
		%PendingScroll.visible = expanded
		return
	tw.tween_property(%PendingBarPanel, "offset_top", target_top, 0.24) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if not expanded:
		tw.finished.connect(func() -> void:
			if not _pending_expanded:
				%PendingScroll.visible = false
		)
	else:
		_sync_pending_vlist.call_deferred()


# ══════════════════════════════════════════════════════
#  歌曲待操作动作
# ══════════════════════════════════════════════════════

func _on_delete_vocal_pressed() -> void:
	if _busy or _pending.is_empty():
		return
	var keys := _pending_order.duplicate()
	if not await _confirm("确定删除所选 %d 首歌的人声？\n只删除 vocal.*，不会删除 MIDI 本体。", [keys.size()]):
		return
	_set_busy(true)
	var result := _delete_vocals(keys)
	_set_busy(false)
	var deleted := int(result.get("deleted", 0))
	var skipped_builtin := int(result.get("skipped_builtin", 0))
	if deleted > 0:
		_clear_pending()
		_song_loaded = false
		_load_song_items()
		_rebuild_tab_cards(Tab.SONGS)
		var msg := I18n.fmt("已删除 %d 首歌的人声。", [deleted])
		if skipped_builtin > 0:
			msg += I18n.fmt("（已跳过 %d 首内置谱面）", [skipped_builtin])
		await _info(msg)
	elif skipped_builtin > 0:
		await _info("内置谱面不能删除人声。")
	else:
		await _info("没有找到可删除的人声文件。")


func _delete_vocals(keys: Array) -> Dictionary:
	var deleted := 0
	var missing := 0
	var failed := 0
	var skipped_builtin := 0
	var fs_mgr := ServiceHub.fs
	for key in keys:
		if fs_mgr != null and fs_mgr.is_builtin_chart(str(key)):
			skipped_builtin += 1
			continue
		var files := _find_vocal_files(str(key))
		if files.is_empty():
			missing += 1
			continue
		var any := false
		for path in files:
			if fs_mgr and fs_mgr.delete_audio(path):
				any = true
			else:
				failed += 1
		if any:
			deleted += 1
	return {"deleted": deleted, "missing": missing, "failed": failed, "skipped_builtin": skipped_builtin}


func _find_vocal_files(chart_key: String) -> Array[String]:
	var result: Array[String] = []
	var fs_mgr := ServiceHub.fs
	if fs_mgr == null:
		return result
	var folder := fs_mgr.get_chart_folder_path(chart_key)
	if folder.is_empty() or folder.begins_with("res://"):
		return result
	for file_name in DirAccess.get_files_at(folder):
		if str(file_name).get_basename().to_lower() != "vocal":
			continue
		var ext := str(file_name).get_extension().to_lower()
		if ext in ["ogg", "mp3", "wav", "flac", "m4a", "opus", "aac"]:
			result.append(folder.path_join(file_name))
	return result


func _on_delete_song_pressed() -> void:
	if _busy or _pending.is_empty():
		return
	var fs_mgr := ServiceHub.fs
	var all_keys := _pending_order.duplicate()
	var keys: Array[String] = []
	var skipped_builtin := 0
	for key in all_keys:
		if fs_mgr != null and fs_mgr.is_builtin_chart(str(key)):
			skipped_builtin += 1
		else:
			keys.append(str(key))
	if keys.is_empty():
		await _info("内置谱面不能删除。")
		return
	if not await _confirm("确定删除所选 %d 首歌？\n会连同 MIDI、人声和谱面配置一起删除，且不可撤销。", [keys.size()]):
		return
	_set_busy(true)
	var removed: Array = await ServiceHub.fs.delete_charts_batch(keys)
	for id in removed:
		DataMGR.remove_midi(id)
	_set_busy(false)
	if removed.is_empty():
		await _info("删除失败，没有删除任何文件。")
		return
	EvtBus.midis_deleted.emit(removed)
	_clear_pending()
	_song_loaded = false
	_load_song_items()
	_rebuild_tab_cards(Tab.SONGS)
	var msg := I18n.fmt("已删除 %d 首歌。", [removed.size()])
	if skipped_builtin > 0:
		msg += I18n.fmt("（已跳过 %d 首内置谱面，内置谱面不能删除）", [skipped_builtin])
	await _info(msg)


func _on_reset_pressed() -> void:
	if _busy or _pending.is_empty():
		return
	var keys := _pending_order.duplicate()
	if not await _confirm("确定重置所选 %d 首歌的配置？\n会清除音轨选择/音量/静音/独奏等设置。", [keys.size()]):
		return
	_set_busy(true)
	var count := 0
	for key in keys:
		var midi: MidiData = DataMGR.get_midi_by_id(str(key))
		if midi == null:
			continue
		_reset_midi_config(midi)
		count += 1
	_set_busy(false)
	if count > 0:
		_clear_pending()
	await _info("已重置 %d 首歌的配置。", [count])


func _reset_midi_config(midi: MidiData) -> void:
	var chart_id: String = midi.chart_key if not midi.chart_key.is_empty() else midi.id
	midi.selected_track_indices.clear()
	midi.selected_track_configs.clear()
	midi.track_channel_mute_state.clear()
	midi.track_channel_volume_config.clear()
	midi.track_channel_instrument_overrides.clear()
	midi.solo_pairs.clear()
	midi.midi_volume = -1.0
	midi.vocal_volume = -1.0
	midi.track_preset = -1
	midi.set_track_config_initialized(false)
	MidiCore.ClearConfig(chart_id)


func _on_favorite_pressed() -> void:
	if _busy or _pending.is_empty():
		return
	var fav_mgr := ServiceHub.favorite
	if fav_mgr == null or fav_mgr.favorites.is_empty():
		await _info("还没有收藏夹，请先在侧栏收藏夹里新建一个。")
		return
	var names: Array[String] = []
	for fav in fav_mgr.favorites:
		names.append(fav.name)
	var popup := PopupWindow.instance
	if popup == null:
		return
	if not await popup.show_message("加入收藏夹", true, names, false, "", [], true):
		return
	var selected_name := popup.get_selected()
	var target_id := ""
	for fav in fav_mgr.favorites:
		if fav.name == selected_name:
			target_id = fav.id
			break
	if target_id.is_empty():
		return
	fav_mgr.add_ids_to_favorite(target_id, _pending_order.duplicate())
	await _info("已加入收藏夹：%s", [selected_name])


func _set_busy(busy: bool) -> void:
	_busy = busy
	_update_pending_ui()


func _confirm(text: String, args: Array = []) -> bool:
	var popup := PopupWindow.instance
	if popup == null:
		return false
	return await popup.show_message(text, true, [], false, "", args)


func _info(text: String, args: Array = []) -> void:
	var popup := PopupWindow.instance
	if popup != null:
		await popup.show_message(text, false, [], false, "", args)


# ══════════════════════════════════════════════════════
#  其它资源页
# ══════════════════════════════════════════════════════

func _ensure_resource_vlist(tab: int) -> void:
	if _resource_vlists.has(tab):
		return
	var scroll := _resource_scrolls[tab]
	var content := _resource_lists[tab]
	var vl := VirtualListLib.new()
	_configure_card_vlist(vl)
	vl.margin_rows = CARD_MARGIN_ROWS
	vl.on_row_ready = _on_card_ready
	vl.on_row_bind = func(node, idx: int) -> void: _bind_resource_card(node, idx, tab)
	vl.setup(scroll, content, CARD_SCENE)
	_resource_vlists[tab] = vl


func _build_resource_items(tab: int) -> void:
	var items: Array = []
	match tab:
		Tab.SKINS:
			if is_instance_valid(ServiceHub.skin):
				var keys := ServiceHub.skin.skins_index.keys()
				keys.sort()
				for key in keys:
					var meta = ServiceHub.skin.skins_index[key]
					var builtin := false
					var skin_path := ""
					if meta is SkinMetadata:
						builtin = meta.is_builtin
						skin_path = meta.path
					elif meta is Dictionary:
						builtin = bool(meta.get("is_builtin", false))
						skin_path = str(meta.get("path", ""))
					items.append({
						"kind": "skin",
						"key": str(key),
						"title": str(key).replace(" [内置]", ""),
						"subtitle": I18n.t("内置皮肤") if builtin else I18n.t("本地皮肤"),
						"meta": I18n.fmt("%d 张贴图", [_count_image_files(skin_path)]),
						"badge": "内置" if builtin else "用户",
						"is_builtin": builtin,
						"path": skin_path,
					})
		Tab.EFFECTS:
			if is_instance_valid(ServiceHub.particle):
				for key in ServiceHub.particle.get_particle_list():
					var data: Dictionary = ServiceHub.particle.get_particle_data(key)
					var builtin := bool(data.get("is_builtin", false))
					var frame := int(data.get("frame", 0))
					var fps := float(data.get("fps", 0.0))
					items.append({
						"kind": "effect",
						"key": str(key),
						"title": str(key).replace(" [内置]", ""),
						"subtitle": I18n.t("判定特效"),
						"meta": I18n.fmt("%d 帧 · %d FPS", [frame, int(fps)]),
						"badge": "内置" if builtin else "用户",
						"cover_tex": _particle_preview_texture(key, data),
						"is_builtin": builtin,
						"path": str(data.get("path", "")),
					})
		Tab.SOUNDFONTS:
			if ServiceHub.fs != null:
				var index: Dictionary = ServiceHub.fs.soundfonts_index
				var keys := index.keys()
				keys.sort()
				for key in keys:
					var data: Dictionary = index[key]
					var builtin := bool(data.get("is_builtin", false))
					items.append({
						"kind": "soundfont",
						"key": str(key),
						"title": str(key),
						"subtitle": I18n.t("音源库"),
						"meta": "%.1f MB" % float(data.get("size_mb", 0.0)),
						"badge": "内置" if builtin else "用户",
						"is_builtin": builtin,
						"path": str(data.get("path", "")),
					})
		Tab.BACKGROUNDS:
			if ServiceHub.fs != null:
				var index: Dictionary = ServiceHub.fs.get_backgrounds_index()
				var keys := index.keys()
				keys.sort()
				for key in keys:
					var path := str(index[key])
					var builtin := path.begins_with("res://")
					items.append({
						"kind": "background",
						"key": str(key),
						"title": str(key),
						"subtitle": I18n.t("背景图"),
						"meta": path.get_extension().to_upper(),
						"badge": "内置" if builtin else "用户",
						"is_builtin": builtin,
						"path": path,
					})
	_resource_items[tab] = items
	_resource_view[tab] = _filter_resource_items(items)
	_ensure_resource_vlist(tab)
	_data_ver += 1


func _filter_resource_items(items: Array) -> Array:
	var query := _search_text.strip_edges().to_lower()
	var view: Array = []
	for item in items:
		if not query.is_empty():
			var haystack := "%s %s %s" % [
				str(item.get("title", "")), str(item.get("subtitle", "")), str(item.get("meta", ""))
			]
			if not haystack.to_lower().contains(query):
				continue
		view.append(item)
	return view


func _bind_resource_card(node, idx: int, tab: int) -> void:
	var view: Array = _resource_view.get(tab, [])
	if idx < 0 or idx >= view.size():
		return
	node.call("setup", view[idx], false, _bind_animate)


func _rebuild_resource_cards(tab: int) -> void:
	_ensure_resource_vlist(tab)
	var vl: VirtualListLib = _resource_vlists.get(tab)
	if vl == null:
		return
	var view := _filter_resource_items(_resource_items.get(tab, []))
	_resource_view[tab] = view
	_bind_animate = true
	vl.set_total(view.size(), true)
	_bind_animate = false
	_set_empty(tab, "" if not view.is_empty() else
		(EMPTY_TEXTS[tab] if _search_text.strip_edges().is_empty() else "没有匹配的资源"))
	_update_count_for_current()


func _confirm_delete_resource(item: Dictionary) -> void:
	if _busy:
		return
	if bool(item.get("is_builtin", false)):
		await _info("内置资源不能删除。")
		return
	var title := str(item.get("title", ""))
	if title.is_empty():
		title = I18n.t("该资源")
	if not await _confirm("确定删除「%s」？\n该操作不可撤销。", [title]):
		return
	_set_busy(true)
	var ok := false
	match str(item.get("kind", "")):
		"skin":
			ok = ServiceHub.skin.remove_skin(str(item.get("key", "")))
		"effect":
			ok = ServiceHub.particle.remove_particle_pack(str(item.get("key", "")))
		"soundfont":
			ok = ServiceHub.fs.delete_soundfont(str(item.get("path", "")))
		"background":
			ok = ServiceHub.fs.delete_background(str(item.get("path", "")))
			if ok:
				ThemeMGR.invalidate_background_cache(str(item.get("key", "")))
	_set_busy(false)
	if not ok:
		await _info("删除失败，请稍后重试。")
		return
	# 数据源已变化：丢掉当前 tab 缓存并重建（保留搜索词）
	_resource_loaded[_current_tab] = false
	_build_resource_items(_current_tab)
	_resource_loaded[_current_tab] = true
	_rebuild_tab_cards(_current_tab)


func _on_resources_ready() -> void:
	if not _entered:
		return
	_refresh_vocal_folders()
	if _current_tab == Tab.SONGS:
		if _song_loaded:
			_song_loaded = false
			_load_song_items()
			_rebuild_tab_cards(Tab.SONGS)
	else:
		_resource_loaded[_current_tab] = false
		_build_resource_items(_current_tab)
		_resource_loaded[_current_tab] = true
		_rebuild_tab_cards(_current_tab)


# ══════════════════════════════════════════════════════
#  预览图（资源卡）
# ══════════════════════════════════════════════════════

func _count_image_files(skin_path: String) -> int:
	if skin_path.is_empty():
		return 0
	var count := 0
	for file_name in DirAccess.get_files_at(skin_path.trim_suffix("/")):
		if str(file_name).get_extension().to_lower() in ["png", "svg"]:
			count += 1
	return count


func _particle_preview_texture(pack_key: String, data: Dictionary) -> Texture2D:
	var textures: Array = ServiceHub.particle.get_base_textures(pack_key)
	if textures.is_empty():
		textures = ServiceHub.particle.get_emitter_textures(pack_key)
	if textures.is_empty() or not textures[0] is Texture2D:
		return null
	var preview: Texture2D = textures[0]
	var frame_px := int(data.get("size", 0))
	if frame_px > 0 and preview.get_width() >= frame_px and preview.get_height() >= frame_px:
		var atlas := AtlasTexture.new()
		atlas.atlas = preview
		atlas.region = Rect2(0, 0, frame_px, frame_px)
		return atlas
	return preview


# ══════════════════════════════════════════════════════
#  焦点 / 主题
# ══════════════════════════════════════════════════════

## 按可用宽度计算卡片网格列数/间距（保持 600:120 的长宽比）
func _card_grid_metrics() -> Dictionary:
	var avail := maxf(get_viewport_rect().size.x - 56.0, 240.0)
	var card_w := 600.0
	var col_gap := CARD_COL_GAP
	var cols := clampi(int(floor((avail + col_gap) / (card_w + col_gap))), 1, 3)
	return {
		"columns": cols,
		"col_gap": col_gap,
		"row_gap": CARD_ROW_GAP,
	}


func _configure_card_vlist(vl: VirtualListLib) -> void:
	vl.auto_remeasure_on_scale = false
	vl.grow_budget = 3
	var m := _card_grid_metrics()
	var cols := int(m["columns"])
	vl.columns = cols
	vl.row_gap = float(m["row_gap"])
	vl.col_gap = float(m["col_gap"])
	vl.stretch_width = cols > 1
	vl.center_fixed_width = cols == 1


func _pending_collapsed_h() -> float:
	return PENDING_COLLAPSED_H


func _pending_expanded_h() -> float:
	var page := get_node("Pages/SongsPage") as Control
	var page_h: float = page.size.y if page.size.y > 0.0 else get_viewport_rect().size.y
	return minf(PENDING_EXPANDED_H, maxf(_pending_collapsed_h(), page_h - 8.0))


var _layout_sig: String = ""


## 应用顶栏、待操作抽屉与卡片网格布局
func _apply_layout() -> void:
	# 顶栏高度与内边距
	var top_h := 92.0
	var topbar := %TopBarPanel as Control
	topbar.custom_minimum_size.y = top_h
	topbar.offset_bottom = top_h
	var row := topbar.get_node("Row") as HBoxContainer
	row.offset_left = 32.0
	row.offset_top = 12.0
	row.offset_right = -32.0
	row.offset_bottom = -10.0
	row.add_theme_constant_override("separation", 16)
	var toolbar := row.get_node("Toolbar") as HBoxContainer
	toolbar.add_theme_constant_override("separation", 16)
	var search := %SearchEdit as LineEdit
	search.custom_minimum_size = Vector2(240.0, 52.0)
	var search_icon := %SearchIcon as Control
	search_icon.offset_left = -40.0
	search_icon.offset_top = 14.0
	search_icon.offset_right = -14.0
	search_icon.offset_bottom = -14.0
	(%CountText as Control).custom_minimum_size.x = 120.0
	var tabbar := row.get_node("TabBar") as HBoxContainer
	tabbar.add_theme_constant_override("separation", 6)
	for btn in _tab_buttons:
		var b := btn as Button
		b.custom_minimum_size.y = 52.0
		b.add_theme_constant_override("h_separation", 8)
		b.add_theme_constant_override("icon_max_width", 26)
	# 页签内容区与底部待操作抽屉
	var pages := _page_tabs as Control
	pages.offset_left = 28.0
	pages.offset_top = 102.0
	pages.offset_right = -28.0
	pages.offset_bottom = -8.0
	(%SongsScroll as Control).offset_bottom = -160.0
	var pending := %PendingBarPanel as PanelContainer
	pending.custom_minimum_size.y = 132.0
	var pvbox := pending.get_node("VBox") as VBoxContainer
	pvbox.add_theme_constant_override("separation", 8)
	var phead := pvbox.get_node("Head") as Control
	phead.custom_minimum_size.y = 40.0
	(phead as HBoxContainer).add_theme_constant_override("separation", 12)
	var pactions := pvbox.get_node("Actions") as Control
	pactions.custom_minimum_size.y = 44.0
	var metrics := _card_grid_metrics()
	var sig := "%d|%s" % [int(metrics["columns"]), str(get_viewport_rect().size.x)]
	if sig != _layout_sig:
		_layout_sig = sig
		if _vlists_ready:
			_configure_card_vlist(_song_vlist)
			_song_vlist.remeasure()
			for vl in _resource_vlists.values():
				_configure_card_vlist(vl)
				vl.remeasure()
			_pending_vlist.row_gap = 2.0
			_pending_vlist.remeasure()
	call_deferred("_update_tab_underline", true)


func apply_theme() -> void:
	if not ThemeMGR:
		return
	if not _entered:
		_theme_dirty = true
		return
	_theme_dirty = false
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var dim := GlassStyle.text_dim()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var glass_fill := Color(1, 1, 1, 0.56) if light else Color(0.031, 0.035, 0.051, 0.62)
	var shadow := Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.32)

	# 顶栏：全宽毛玻璃面板 + 主题色底边
	var top_sb := StyleBoxFlat.new()
	top_sb.bg_color = glass_fill
	top_sb.border_color = Color(accent.r, accent.g, accent.b, 0.42)
	top_sb.border_width_bottom = 1
	top_sb.corner_radius_bottom_left = 4
	top_sb.corner_radius_bottom_right = 4
	top_sb.shadow_color = shadow
	top_sb.shadow_size = 10
	%TopBarPanel.add_theme_stylebox_override("panel", top_sb)

	# 搜索框与计数
	GlassStyle.apply_font(%SearchEdit, "medium", 20)
	%SearchEdit.add_theme_stylebox_override("normal", _input_box("normal", 36.0))
	%SearchEdit.add_theme_stylebox_override("focus", _input_box("focus", 36.0))
	%SearchEdit.add_theme_stylebox_override("read_only", _input_box("disabled", 36.0))
	%SearchEdit.add_theme_color_override("font_color", primary)
	%SearchEdit.add_theme_color_override("font_placeholder_color", dim)
	%SearchEdit.add_theme_color_override("font_selected_color", primary)
	%SearchEdit.add_theme_color_override("caret_color", accent)
	%SearchEdit.add_theme_color_override("selection_color", Color(accent.r, accent.g, accent.b, 0.30))
	%SearchIcon.modulate = secondary
	GlassStyle.apply_font(%CountText, "medium", 18)
	%CountText.add_theme_color_override("font_color", secondary)

	# 标签页与下划线
	for btn in _tab_buttons:
		_style_tab_button(btn, primary, accent, accent_text)
	var underline := StyleBoxFlat.new()
	underline.bg_color = accent
	%TabUnderlinePanel.add_theme_stylebox_override("panel", underline)

	# 空状态
	GlassStyle.apply_font(%PageEmpty, "regular", 22)
	%PageEmpty.add_theme_color_override("font_color", secondary)

	# 底部待操作抽屉
	var pending_sb := StyleBoxFlat.new()
	pending_sb.bg_color = glass_fill
	pending_sb.border_color = Color(accent.r, accent.g, accent.b, 0.38)
	pending_sb.set_border_width_all(1)
	pending_sb.set_corner_radius_all(4)
	pending_sb.shadow_color = shadow
	pending_sb.shadow_size = 14
	pending_sb.content_margin_left = 16.0
	pending_sb.content_margin_right = 16.0
	pending_sb.content_margin_top = 12.0
	pending_sb.content_margin_bottom = 14.0
	%PendingBarPanel.add_theme_stylebox_override("panel", pending_sb)

	GlassStyle.apply_font(%PendingTitle, "semibold", 20)
	%PendingTitle.add_theme_color_override("font_color", primary)
	GlassStyle.apply_font(%PendingCount, "regular", 16)
	%PendingCount.add_theme_color_override("font_color", dim)
	GlassStyle.apply_font(%PendingEmpty, "regular", 16)
	%PendingEmpty.add_theme_color_override("font_color", dim)

	_style_flat_button(%SelectAllBtn, primary, accent, accent_text, false)
	_style_flat_button(%ExpandBtn, primary, accent, accent_text, false)
	_style_flat_button(%DeleteVocalBtn, primary, accent, accent_text, true)
	_style_flat_button(%DeleteSongBtn, primary, accent, accent_text, true)
	_style_flat_button(%ResetBtn, primary, accent, accent_text, false)
	_style_flat_button(%FavBtn, primary, accent, accent_text, false)
	_style_flat_button(%ClearBtn, primary, accent, accent_text, true)
	_apply_layout()
	_set_pending_expanded(_pending_expanded, true)


## 输入框毛玻璃样式盒（right_margin 为右侧图标预留空间）
func _input_box(state: String = "normal", right_margin: float = 14.0) -> StyleBoxFlat:
	return GlassStyle.input_box(state, 4.0, 14.0, right_margin, 6.0)


## 顶部标签按钮：半透明玻璃底，选中态用主题色淡染
func _style_tab_button(btn: Button, primary: Color, accent: Color, accent_text: Color) -> void:
	var light := GlassStyle.is_light()
	var normal := _input_box("normal", 14.0)
	normal.bg_color = Color(1, 1, 1, 0.35) if light else Color(1, 1, 1, 0.05)
	var hover := _input_box("hover", 14.0)
	var pressed := _input_box("pressed", 14.0)
	pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.20 if light else 0.26)
	var focus := _input_box("focus", 14.0)
	GlassStyle.apply_font(btn, "medium", 19)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("hover_pressed", pressed)
	btn.add_theme_stylebox_override("focus", focus)
	btn.add_theme_stylebox_override("disabled", _input_box("disabled", 14.0))
	btn.add_theme_color_override("font_color", primary)
	btn.add_theme_color_override("font_hover_color", primary)
	btn.add_theme_color_override("font_pressed_color", accent_text)
	btn.add_theme_color_override("font_hover_pressed_color", accent_text)
	btn.add_theme_color_override("font_focus_color", primary)
	btn.add_theme_color_override("icon_normal_color", primary)
	btn.add_theme_color_override("icon_hover_color", primary)
	btn.add_theme_color_override("icon_pressed_color", accent_text)
	btn.add_theme_color_override("icon_hover_pressed_color", accent_text)
	btn.add_theme_color_override("icon_focus_color", primary)


## 待操作抽屉里的扁平操作按钮：玻璃底，删除类用暖/粉强调色
func _style_flat_button(btn: Button, primary: Color, accent: Color, accent_text: Color, destructive: bool) -> void:
	var base := GlassStyle.accent_fill("pink") if destructive else accent
	var base_text := GlassStyle.accent_text("pink") if destructive else accent_text
	var light := GlassStyle.is_light()
	var dim_text := GlassStyle.text_dim()
	var normal := _input_box("normal", 12.0)
	normal.bg_color = Color(1, 1, 1, 0.38) if light else Color(1, 1, 1, 0.06)
	normal.border_color = Color(base.r, base.g, base.b, 0.42)
	var hover := _input_box("hover", 12.0)
	hover.bg_color = Color(base.r, base.g, base.b, 0.16 if light else 0.20)
	hover.border_color = Color(base.r, base.g, base.b, 0.65)
	var pressed := _input_box("pressed", 12.0)
	pressed.bg_color = Color(base.r, base.g, base.b, 0.26 if light else 0.32)
	pressed.border_color = Color(base.r, base.g, base.b, 0.85)
	var focus := _input_box("focus", 12.0)
	focus.border_color = Color(base.r, base.g, base.b, 0.95)
	var disabled := _input_box("disabled", 12.0)
	GlassStyle.apply_font(btn, "medium", 17)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("hover_pressed", pressed)
	btn.add_theme_stylebox_override("focus", focus)
	btn.add_theme_stylebox_override("disabled", disabled)
	btn.add_theme_color_override("font_color", base_text if destructive else primary)
	btn.add_theme_color_override("font_hover_color", base_text if destructive else primary)
	btn.add_theme_color_override("font_pressed_color", base_text)
	btn.add_theme_color_override("font_hover_pressed_color", base_text)
	btn.add_theme_color_override("font_focus_color", base_text if destructive else primary)
	btn.add_theme_color_override("font_disabled_color", dim_text)
