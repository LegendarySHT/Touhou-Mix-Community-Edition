extends Panel
## 曲库网格中的单首歌曲卡片：左封面 / 中信息 / 右上中下三个操作按钮

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const COVER_ITEM_PREFIX := "music_player_card_"

## 数据索引（排序结果数组下标），供页面做节点池窗口对齐
var item_index: int = -1
var data_index: int = -1

var _cover_version: int = 0

## 回传轻量投影（Dictionary）
signal play_next_requested(item: Dictionary)
signal add_to_playlist_requested(item: Dictionary)
signal add_to_favorite_requested(item: Dictionary)

## 当前绑定的轻量投影
var item: Dictionary = {}

## 节点是否已 _ready。未 ready 时 @onready 变量为 null，setup_with 里的赋值会静默失败，
## 表现为卡片全是空值。数据先存着，ready 后补刷一次（机制同 SortedMidiListItem._has_ready）
var _has_ready: bool = false

func _ready() -> void:
	_has_ready = true
	_apply_fonts()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	%NextBtn.pressed.connect(func(): play_next_requested.emit(item))
	%AddBtn.pressed.connect(func(): add_to_playlist_requested.emit(item))
	%FavBtn.pressed.connect(_on_fav_pressed)
	# 进树时若已有数据（节点池先 instantiate 再 add_child 后立刻 setup_with），补刷一次
	if not item.is_empty():
		_apply_item()

## item 是 ChartDB.GetSortedMidiListItems 的轻量投影（见 ChartDb.ListItemDict）
## animate_in：数据刷新后首次绑定该槽时播入场动画（滚动补位不播，同 SortedMidiListItem）
func setup_with(p_item: Dictionary, idx: int, animate_in: bool = false) -> void:
	if animate_in:
		modulate.a = 0.0
		AniMGR.animate_fade_in(self, 0.22, "libcard_%d" % get_instance_id())
	item = p_item
	item_index = idx
	data_index = idx
	if not _has_ready:
		return   # 节点还没进树，等 _ready 里补刷
	_apply_item()

func _ready_apply() -> void:
	_apply_item()

## 把 item 的内容刷到界面。文本必须走 set_scroll_text（节点池换绑后才会重算滚动）；
## 五个字段全部取自 ChartDb.ListItemDict 投影（绑定零 DB 查询），映射同 PlayView
func _apply_item() -> void:
	var album := String(item.get("album_name", ""))
	var song := String(item.get("song_name", ""))
	var author := String(item.get("author_name", ""))
	%AlbumText.set_scroll_text(album if not album.is_empty() else String(item.get("artist_name", "")))
	%SongText.set_scroll_text(song if not song.is_empty() else String(item.get("name", "")))
	%ArtistText.set_scroll_text(author if not author.is_empty() else "Unknown")
	%MidiNameText.set_scroll_text(String(item.get("name", "")))
	%MidiAuthorText.set_scroll_text(String(item.get("artist_name", "")))
	%CoverImage.texture = null
	var cover_path := _cover_path_of(item)
	if cover_path.is_empty():
		_cover_version = 0
		return
	_cover_version += 1
	# 用过期的判定用本卡自己的版本号：CoverLoader 的版本是「每 item 各自计数、投递后清零」，
	# 与本卡单调递增的计数会错位（尤其封面路径为空把它重置为 0 之后），拿它的版本比对会永久不显示
	var ver := _cover_version
	CoverLoader.request_load(COVER_ITEM_PREFIX + str(get_instance_id()), cover_path,
		func(_p: String, tex: Texture2D, _v: int): if ver == _cover_version: %CoverImage.texture = tex)

## 封面：投影已带 file_hash / coverHash，直接走 FileSystemManager 的按 id 取图
func _cover_path_of(midi_item: Dictionary) -> String:
	var fs_mgr := ServiceHub.fs
	if fs_mgr == null:
		return ""
	return fs_mgr.get_cover_path_by_ids(String(midi_item.get("file_hash", "")),
		String(midi_item.get("id", "")))

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
	CoverLoader.cancel(COVER_ITEM_PREFIX + str(get_instance_id()))

## 后台内存回收用（见 Core/MemoryGC.gd）：放掉封面纹理引用，并作废在途请求。
## 递增版本号使在途回调失效——否则回调回来还会再把刚刚释放的纹理装回去。
## 下次进曲库时由 LibraryLayer.release_cover_state() → _reconcile_library_pool(true)
## 全量重绑，届时会重新走 _apply_item 重新加载。
func release_cover_state() -> void:
	_cover_version += 1
	CoverLoader.cancel(COVER_ITEM_PREFIX + str(get_instance_id()))
	%CoverImage.texture = null

func _on_fav_pressed() -> void:
	add_to_favorite_requested.emit(item)


## 卡片字体与配色：毛玻璃卡片 + 统一字号层级
func _apply_fonts() -> void:
	GlassStyle.apply_font(%SongText, "semibold", 26)
	GlassStyle.apply_font(%ArtistText, "medium", 20)
	GlassStyle.apply_font(%AlbumText, "regular", 17)
	GlassStyle.apply_font(%MidiNameText, "medium", 18)
	GlassStyle.apply_font(%MidiAuthorText, "regular", 16)

func _glass_box(bg: Color, border: Color, shadow_size: int = 0) -> StyleBoxFlat:
	return GlassStyle.glass_box(bg, border, 4.0, shadow_size)

func _style_action_button(btn: Button) -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.8)
	var normal := _glass_box(Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30), border)
	var hover := _glass_box(Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.42), hover_border)
	var pressed := _glass_box(Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24), hover_border)
	for sb in [normal, hover, pressed]:
		sb.content_margin_left = 12.0
		sb.content_margin_right = 12.0
		sb.content_margin_top = 8.0
		sb.content_margin_bottom = 8.0
	var focus := StyleBoxFlat.new()
	focus.draw_center = false
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("hover_pressed", pressed)
	btn.add_theme_stylebox_override("disabled", normal)
	btn.add_theme_stylebox_override("focus", focus)
	var icon_col := GlassStyle.accent_text("violet")
	btn.add_theme_color_override("icon_normal_color", icon_col)
	btn.add_theme_color_override("icon_hover_color", icon_col)
	btn.add_theme_color_override("icon_pressed_color", icon_col)
	btn.add_theme_color_override("icon_focus_color", icon_col)
	btn.add_theme_color_override("icon_disabled_color", GlassStyle.text_dim())

func apply_theme() -> void:
	if not _has_ready:
		return
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var dim := GlassStyle.text_dim()
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	add_theme_stylebox_override("panel",
		_glass_box(Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.34), border, 10))
	%SongText.call("set_locked_color", primary)
	%ArtistText.call("set_locked_color", secondary)
	%AlbumText.call("set_locked_color", secondary)
	%MidiNameText.call("set_locked_color", secondary)
	%MidiAuthorText.call("set_locked_color", dim)
	for btn in [%NextBtn, %AddBtn, %FavBtn]:
		_style_action_button(btn as Button)
	_apply_ui_scale_layout()


## 卡片高度、封面与内部间距随 UI 缩放等比放大
func _apply_ui_scale_layout() -> void:
	var f: float = GlassStyle.ui_scale()
	custom_minimum_size = Vector2(roundf(600.0 * f), roundf(204.0 * f))
	var cover := %CoverImage as Control
	cover.custom_minimum_size = Vector2(176.0, 176.0) * f
	cover.custom_maximum_size = Vector2(-1.0, roundf(176.0 * f))
	cover.offset_right = roundf(176.0 * f)
	var info := get_node_or_null("Info") as Control
	if info != null:
		info.offset_left = roundf(188.0 * f)
		info.offset_top = roundf(16.0 * f)
		info.offset_right = -roundf(68.0 * f)
		info.offset_bottom = -roundf(16.0 * f)
	var btns := get_node_or_null("Btns") as Control
	if btns != null:
		btns.offset_left = -roundf(64.0 * f)
		btns.add_theme_constant_override("separation", int(round(8.0 * f)))
	for b in [%NextBtn, %AddBtn, %FavBtn]:
		var btn := b as Button
		btn.set_meta(&"ui_scale_touch_target_skip", true)
		btn.custom_minimum_size = Vector2(52.0, 44.0) * f
