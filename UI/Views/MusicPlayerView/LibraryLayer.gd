extends Control
## 曲库子页：从 MusicPlayerView 拆出——卡片对象池/滚动换绑、排序筛选搜索、
## 单曲与批量操作。开合动画自己驱动；主栏让位（上移/回落）经 opened/closed
## 信号由页面驱动（主栏位移和曲库动画是绑定的一对，归页面统一编排）。

## 收藏选择器在页面级（播放列表「加入收藏」共用），这里只上报要收藏的曲目
signal favorite_requested(midis: Array)
signal opened
signal closed

const CARD_SCENE := preload("res://UI/Views/MusicPlayerView/LibraryCard.tscn")
## 通用虚拟化列表（与 DelView/播放列表/SortedMidi 共用）。preload 而非全局类名，避免类缓存问题
const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
## 网格列数
const LIBRARY_COLUMNS := 3
## 行间距 / 列间距
const LIBRARY_ROW_GAP := 20.0
const LIBRARY_COL_GAP := 16.0
## 视窗上下各多绑几行卡片（滑得快时不留白）
const LIBRARY_MARGIN_ROWS := 2
## 每帧最多 instantiate 几张卡（3 的倍数 = 整行）。
## 一屏 40+ 张卡一次建完是本页最后一个百毫秒级尖峰，摊成 3 行/帧后单帧只多几毫秒。
const LIBRARY_GROW_BUDGET := 9

var _lib_items: Array = []
## 卡片池（滚动容器 + 内容层 + 自由槽位复用，见 VirtualList 头注释）
var _vlist: VirtualListLib = null
## 下次绑定是否播入场动画（全量重绑时置位，滚动补位不播）
var _lib_animate_next: bool = false
## 卡片池封面纹理被后台回收放掉过（见 release_cover_state）：下次 open 需全量重绑才会重新加载
var _cover_released: bool = false
## 筛选状态（按状态过滤，照 AlbumView 的做法）
var _lib_status: int = SortingEngine.SortStatField.ALL
var _lib_field: int = SortingEngine.SortDataField.DOWNLOAD_COUNT
var _lib_direction: int = SortingEngine.SortDirection.ASCENDING
## 数据字段循环顺序（同 ShortCutMenu._data_fields）
var _lib_data_fields: Array = [
	SortingEngine.SortDataField.DOWNLOAD_COUNT,
	SortingEngine.SortDataField.TRIAL_COUNT,
	SortingEngine.SortDataField.UP_COUNT,
	SortingEngine.SortDataField.UPLOADED_DATE,
]
## 发起排序。参数与上次相同且已有结果时直接复用——否则每次打开曲库都会
## 重查全库（1882 首），表现为打开瞬间音频卡一下。
var _last_sort_sig := ""
var _open: bool = false

func _ready() -> void:
	_apply_fonts()
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	EvtBus.sort_finished.connect(_on_library_items_ready)
	if not visible:
		ServiceHub.textScroll.suspend_page(self)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

func _apply_fonts() -> void:
	GlassStyle.apply_font(%SearchEdit, "medium", 21)
	for b in [%BatchAddBtn, %BatchFavBtn]:
		GlassStyle.apply_font(b as Button, "medium", 20)
	GlassStyle.apply_font(%LibraryEmpty, "regular", 22)

func _glass_box(bg: Color, border: Color, shadow_size: int = 0) -> StyleBoxFlat:
	return GlassStyle.glass_box(bg, border, 4.0, shadow_size)

func _style_glass_button(btn: Button) -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.78)
	var normal := _glass_box(Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.32), border)
	var hover := _glass_box(Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.42), hover_border)
	var pressed := _glass_box(Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24), hover_border)
	for sb in [normal, hover, pressed]:
		sb.content_margin_left = 12.0
		sb.content_margin_right = 12.0
		sb.content_margin_top = 12.0
		sb.content_margin_bottom = 12.0
	var focus := StyleBoxFlat.new()
	focus.draw_center = false
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("hover_pressed", pressed)
	btn.add_theme_stylebox_override("focus", focus)
	btn.add_theme_color_override("font_color", GlassStyle.text_primary())
	btn.add_theme_color_override("font_hover_color", GlassStyle.text_primary())
	btn.add_theme_color_override("font_pressed_color", accent_text)
	btn.add_theme_color_override("font_focus_color", GlassStyle.text_primary())
	btn.add_theme_color_override("icon_normal_color", GlassStyle.text_secondary())
	btn.add_theme_color_override("icon_hover_color", GlassStyle.text_primary())
	btn.add_theme_color_override("icon_pressed_color", accent_text)
	btn.add_theme_color_override("icon_focus_color", GlassStyle.text_primary())

func apply_theme() -> void:
	if ThemeMGR == null:
		return
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	var input_bg := Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.36)
	var normal := _glass_box(input_bg, border)
	var focus := _glass_box(input_bg, Color(accent.r, accent.g, accent.b, 0.78))
	for sb in [normal, focus]:
		sb.content_margin_left = 14.0
		sb.content_margin_right = 44.0
		sb.content_margin_top = 6.0
		sb.content_margin_bottom = 6.0
	%SearchEdit.add_theme_stylebox_override("normal", normal)
	%SearchEdit.add_theme_stylebox_override("focus", focus)
	%SearchEdit.add_theme_stylebox_override("read_only", normal)
	%SearchEdit.add_theme_color_override("font_color", GlassStyle.text_primary())
	%SearchEdit.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	%SearchEdit.add_theme_color_override("caret_color", accent)
	%SearchEdit.add_theme_color_override("selection_color", Color(accent.r, accent.g, accent.b, 0.35))
	%SearchIcon.self_modulate = GlassStyle.text_secondary()
	for b in [%FilterStatusBtn, %FilterDataBtn, %SortOrderBtn, %BatchAddBtn, %BatchFavBtn]:
		_style_glass_button(b as Button)
	%LibraryEmpty.add_theme_color_override("font_color", GlassStyle.text_secondary())
	# 缩放档位切换时同步行/列间距并重排池项
	if _vlist != null:
		var f := GlassStyle.ui_scale()
		_vlist.row_gap = roundf(LIBRARY_ROW_GAP * f)
		_vlist.col_gap = roundf(LIBRARY_COL_GAP * f)
		_vlist.remeasure()

## 卡片池：本层完全懒加载 —— 首次 open() 才建，且按帧摊开（见 LIBRARY_GROW_BUDGET）。
## 进播放器页时不再预载：那会在用户没看曲库的时候白建一屏卡片 + 白解码一屏封面。
func _ensure_library_pool() -> void:
	if _vlist != null:
		return
	_vlist = VirtualListLib.new()
	_vlist.columns = LIBRARY_COLUMNS
	var f := GlassStyle.ui_scale()
	_vlist.row_gap = roundf(LIBRARY_ROW_GAP * f)
	_vlist.col_gap = roundf(LIBRARY_COL_GAP * f)
	_vlist.margin_rows = LIBRARY_MARGIN_ROWS
	_vlist.grow_budget = LIBRARY_GROW_BUDGET
	_vlist.on_row_ready = _on_card_ready
	_vlist.on_row_bind = _on_card_bind
	_vlist.auto_remeasure_on_scale = false
	_vlist.setup(%LibraryScroll, %LibraryListContent, CARD_SCENE)

## 后台内存回收用（见 Core/MemoryGC.gd）：把卡片池里所有封面纹理放掉。
##
## 刻意不在这里就地重绑：清理发生在后台、主循环暂停中，重绑会立刻重新请求封面，
## 等于把刚释放的内存又装回去。重绑留给下次 open()：
## 那时以"可见窗口只有十几张卡"重绑，代价可接受，且只加载真正要看的那几张。
func release_cover_state() -> void:
	if _vlist == null or _vlist.pool.is_empty():
		return
	for card in _vlist.pool:
		if is_instance_valid(card) and card.has_method("release_cover_state"):
			card.call("release_cover_state")
	_cover_released = true

func open() -> void:
	_open = true
	_ensure_library_pool()
	_apply_sort_icon()
	_request_sort()
	# 排序签名没变时 _request_sort 会直接复用，不会发 items_ready；
	# 这里补一次窗口绑定，保证打开时按当前视窗尺寸铺满可见行
	_reconcile.call_deferred(false)
	# 池内卡片可能刚被后台回收放掉过封面纹理（release_cover_state），
	# 此时窗口内槽位都还"已绑定"，上面那次补位不会给它们重绑 → 封面会一直是空的。
	# 故再补一次全量重绑（force 会先归还全部槽位再按可见窗口重绑）。
	if _cover_released:
		_cover_released = false
		_reconcile.call_deferred(true, true)

	visible = true
	ServiceHub.textScroll.resume_page(self)
	offset_transform_enabled = true
	offset_transform_position_ratio = Vector2(0, 1.0)
	offset_transform_position = Vector2.ZERO
	AniMGR.animate_offset_and_ratio_to(self, Vector2.ZERO, Vector2.ZERO, 0.30, "MpvLibraryIn")
	opened.emit()

func close() -> void:
	if not _open:
		return
	_open = false
	_animate_closed()
	closed.emit()

## 曲库下沉退出。等动画结束再隐藏；期间若重新打开则放弃隐藏
func _animate_closed() -> void:
	offset_transform_enabled = true
	AniMGR.animate_offset_and_ratio_to(self, Vector2.ZERO, Vector2(0, 1.0), 0.22, "MpvLibraryOut")
	await get_tree().create_timer(0.24).timeout
	if _open:
		return
	visible = false
	ServiceHub.textScroll.suspend_page(self)


## 池卡首次创建：只连信号（位置/尺寸/offset_transform 由 VirtualList 统一接管）
func _on_card_ready(node) -> void:
	var card: Panel = node
	card.play_next_requested.connect(_on_card_play_next)
	card.add_to_playlist_requested.connect(_on_card_add)
	card.add_to_favorite_requested.connect(_on_card_favorite)


## 换绑到数据索引：定位由模块做，这里只填内容
func _on_card_bind(node, idx: int) -> void:
	var card: Panel = node
	if idx >= _lib_items.size():
		return
	card.setup_with(_lib_items[idx] as Dictionary, idx, _lib_animate_next)


## 对齐槽位与可见窗口。force=true 全量重绑（数据刷新 / 封面重载后），animate 控制入场动画
func _reconcile(force: bool = false, animate: bool = false) -> void:
	if _vlist == null:
		return
	_lib_animate_next = animate
	_vlist.sync(force)
	_lib_animate_next = false

## 搜索词变化即重查（搜索基于当前筛选字段，由 DB 侧 FilterSearch 完成）
func _on_search_changed(_t: String) -> void:
	if _open:
		_request_sort()

## 排序/筛选：沿用 ShortCutMenu.shortcut_menu.gd 的状态机 + 图标区域表，
## 保证两处筛选语义与图标一致。
func _on_sort_order_pressed() -> void:
	_lib_direction = (_lib_direction + 1) % 2 as SortingEngine.SortDirection
	_apply_sort_icon()
	_request_sort()

func _on_filter_status_pressed() -> void:
	_lib_status = (_lib_status + 1) % 5 as SortingEngine.SortStatField
	_apply_sort_icon()
	_request_sort()

func _on_filter_data_pressed() -> void:
	var cur := _lib_data_fields.find(int(_lib_field))
	var next := (cur + 1) % _lib_data_fields.size() if cur >= 0 else 0
	_lib_field = _lib_data_fields[next] as SortingEngine.SortDataField
	_apply_sort_icon()
	_request_sort()

## 按当前状态刷新三个按钮的图标（AtlasTexture.region 切换）
func _apply_sort_icon() -> void:
	%FilterStatusBtn.icon.region = STATUS_REGION[_lib_status]
	%FilterDataBtn.icon.region = DATA_REGION[_lib_field]
	%SortOrderBtn.icon.region = ASC_REGION if _lib_direction == SortingEngine.SortDirection.ASCENDING else DESC_REGION

func _request_sort() -> void:
	var q: String = %SearchEdit.text.strip_edges()
	var sig := "%d|%d|%d|%s" % [_lib_status, _lib_field, _lib_direction, q]
	if sig == _last_sort_sig and not _lib_items.is_empty():
		return
	_last_sort_sig = sig
	if q.is_empty():
		ServiceHub.sort.set_sort_mode(_lib_status, _lib_field, _lib_direction)
	else:
		ServiceHub.sort.set_sort_mode_with_query(q)

## 排序结果就绪：撑滚动范围 + 跳回顶部按视觉顺序全量重绑
## （照 SortedMidiView 的 refecth 分支——增量对齐会残留旧数据）
func _on_library_items_ready() -> void:
	_lib_items = ServiceHub.sort.get_items()
	%LibraryEmpty.visible = _lib_items.is_empty()
	if _vlist == null:
		return
	# reset_scroll=true：内容换了一批，带着旧滚动位置会停在莫名其妙的段；再全量重绑（含入场动画）
	_vlist.set_total(_lib_items.size(), true)
	_reconcile(true, true)

## 图标区域表（照 ShortCutMenu.shortcut_menu.gd）
const STATUS_REGION := {
	SortingEngine.SortStatField.ALL: Rect2(0, 160, 80, 80),
	SortingEngine.SortStatField.PENDING: Rect2(80, 160, 80, 80),
	SortingEngine.SortStatField.APPROVED: Rect2(160, 160, 80, 80),
	SortingEngine.SortStatField.INCLUDED: Rect2(240, 160, 80, 80),
	SortingEngine.SortStatField.DEAD: Rect2(320, 160, 80, 80),
}
const ASC_REGION := Rect2(0, 240, 80, 80)
const DESC_REGION := Rect2(80, 240, 80, 80)
const DATA_REGION := {
	SortingEngine.SortDataField.DOWNLOAD_COUNT: Rect2(0, 320, 80, 80),
	SortingEngine.SortDataField.TRIAL_COUNT: Rect2(80, 320, 80, 80),
	SortingEngine.SortDataField.UP_COUNT: Rect2(160, 320, 80, 80),
	SortingEngine.SortDataField.UPLOADED_DATE: Rect2(240, 320, 80, 80),
}

# ── 曲库卡片操作 ──────────────────────────────────────

## 把轻量投影的 key 写进播放列表
func _key_of(item: Dictionary) -> String:
	var k := String(item.get("key", ""))
	if k.is_empty():
		k = String(item.get("id", ""))
	return k

func _on_card_play_next(item: Dictionary) -> void:
	var k := _key_of(item)
	if k.is_empty():
		return
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 同上：insert_next 只需要 key，不必为取 key 先水合整份谱面 JSON
	mgr.insert_next_in_playlist(k)

func _on_card_add(item: Dictionary) -> void:
	var k := _key_of(item)
	if k.is_empty():
		return
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 投影的 key 就是规范键（ChartDb.ListItemDict 的 key = _id），而 append 只需要 key
	# （C# KeyOfVariant 认字符串变体）——不必为取一个 key 先水合整份谱面 JSON
	if not mgr.playlist_has_key(k):
		mgr.append_to_playlist([k])

func _on_card_favorite(item: Dictionary) -> void:
	var k := _key_of(item)
	if k.is_empty():
		return
	favorite_requested.emit([k])

func _on_batch_add_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 投影里就带 key（= 规范键 _id），append 只需要 key：零 DB 查询、零水合。
	var add: Array = []
	for it in _lib_items:
		if it is Dictionary:
			var k := _key_of(it)
			if not k.is_empty() and not mgr.playlist_has_key(k):
				add.append(k)
	if not add.is_empty():
		mgr.append_to_playlist(add)

func _on_batch_fav_pressed() -> void:
	# 投影里就有 key（= chart_id），直接收集，零 DB 查询
	var ids: Array = []
	for it in _lib_items:
		if it is Dictionary:
			var k := _key_of(it)
			if not k.is_empty():
				ids.append(k)
	if ids.is_empty():
		return
	favorite_requested.emit(ids)
