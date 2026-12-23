## 专辑列表项组件
## 继承自 CoverListItemBase，显示专辑信息
## 两阶段构建：bind_with_dict（Phase A 绑定身份，不查 ChartDB/不刷新显示）→ fill_display（Phase B 填内容）
class_name AlbumListItem
extends CoverListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 标题字号（折叠 / 展开）
const TITLE_FONT_COLLAPSED := 26
const TITLE_FONT_EXPANDED := 40
## 列表项圆角（克制，与斜切卡片协调）
const FRAME_RADIUS := 4.0
## 封面/遮罩上的固定浅色文字
const COVER_TEXT_COLOR := Color("#F4F5FA")

## 引用节点
@onready var album_name_label: Label = $AlbumName
@onready var abbr_label: Label = $Abbr
@onready var line: Control = $Line
@onready var song_count_label: Label = %SongCount
# cover_texture 继承自 CoverListItemBase，在 _ready() 中赋值

## 专辑轻量投影数据（ChartDB.GetSortedAlbumItems 返回的字典）
var item_dict: Dictionary = {}

## 歌曲计数角标的强调色（列表容器或主题刷新写入）
var song_count_accent: Color = Color("#A06BFF"):
	set(value):
		song_count_accent = value
		_apply_badge_style()

# 玻璃边框样式盒（每个列表项独立持有，随主题刷新）
var _frame_normal: StyleBoxFlat = null
var _frame_hover: StyleBoxFlat = null
var _frame_selected: StyleBoxFlat = null
var _frame_focus: StyleBoxFlat = null
var _badge_sb: StyleBoxFlat = null
var _abbr_sb: StyleBoxFlat = null

## 展开动画补间
var expand_tween: Tween

## 是否已 ready 且填充过显示（fill_display 后置 true；bind 阶段保持 false 等待 Phase B）
var _has_ready: bool = false

## 列表项整体布局缩放（以 1020 宽的列表内容区为设计基准）
var _layout_scale: float = 1.0

func _ready() -> void:
	cover_texture = $C/Cover
	_layout_scale = _resolve_layout_scale()
	_setup_item_styles()
	_apply_visual_scale()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	# 显示填充由 fill_display() 统一驱动（Phase B），_ready 不再阻塞等待信号
	if name == "SelectedAlbum" and self.button_pressed:
		on_item_button_toggled(true)

## 当前列表项缩放：列表内跟随宿主列表宽度，头部卡片按倾斜区域 2/3 宽度推导
func _resolve_layout_scale() -> float:
	if parent_node != null and parent_node.has_method("get_item_layout_scale"):
		return maxf(float(parent_node.call("get_item_layout_scale")), 0.01)
	var vp := get_viewport_rect().size
	var skew_w := vp.x - vp.y * 0.2679491924311227
	return maxf(skew_w * 2.0 / 3.0 / 1020.0, 0.01)

func _collapsed_size() -> Vector2:
	return Vector2(600.0, 150.0) * _layout_scale

func _expanded_size() -> Vector2:
	return Vector2(950.0, 400.0) * _layout_scale

func _title_font_size(expanded: bool) -> int:
	var base: float = float(TITLE_FONT_EXPANDED if expanded else TITLE_FONT_COLLAPSED)
	return maxi(1, roundi(base * _layout_scale))

## 按当前缩放系数更新子节点几何尺寸
func _apply_visual_scale() -> void:
	if not is_node_ready():
		return
	var s := _layout_scale
	var content := get_node_or_null("C") as Control
	if content:
		content.offset_left = 8.0 * s
		content.offset_top = 8.0 * s
		content.offset_right = -8.0 * s
		content.offset_bottom = -8.0 * s
	if cover_texture != null:
		cover_texture.offset_bottom = 592.0 * s
		cover_texture.pivot_offset = Vector2(0.0, 350.0 * s)
	var scrim := get_node_or_null("Scrim") as Control
	if scrim:
		scrim.offset_top = -90.0 * s
	abbr_label.custom_minimum_size = Vector2(0.0, 32.0 * s)
	abbr_label.offset_left = 20.0 * s
	abbr_label.offset_top = 16.0 * s
	abbr_label.offset_right = 150.0 * s
	abbr_label.offset_bottom = 48.0 * s
	line.custom_minimum_size = Vector2(0.0, 70.0 * s)
	line.offset_left = 9.0 * s
	line.offset_top = -48.0 * s
	line.offset_right = -14.0 * s
	line.offset_bottom = -10.0 * s
	album_name_label.custom_minimum_size = Vector2(0.0, 70.0 * s)
	album_name_label.offset_left = 12.0 * s
	album_name_label.offset_top = 72.0 * s
	album_name_label.offset_right = -70.0 * s
	album_name_label.offset_bottom = -8.0 * s
	song_count_label.offset_left = -140.0 * s
	song_count_label.offset_top = 10.0 * s
	song_count_label.offset_right = -10.0 * s
	song_count_label.offset_bottom = 140.0 * s
	# 样式盒内的边距与圆角同样跟随缩放
	if _abbr_sb != null:
		_abbr_sb.content_margin_left = 8.0 * s
		_abbr_sb.content_margin_right = 8.0 * s
		_abbr_sb.content_margin_top = 2.0 * s
		_abbr_sb.content_margin_bottom = 2.0 * s
	if _badge_sb != null:
		_badge_sb.set_corner_radius_all(int(75.0 * s))
	var line_sb := line.get_theme_stylebox("panel") as StyleBoxLine
	if line_sb != null:
		line_sb.content_margin_top = 8.0 * s
		line_sb.grow_begin = -15.0 * s
		line_sb.grow_end = -15.0 * s

func _apply_font_sizes(expanded: bool) -> void:
	var s := _layout_scale
	GlassStyle.apply_font(song_count_label, "semibold", maxi(1, roundi(60.0 * s)))
	GlassStyle.apply_font(abbr_label, "label", maxi(1, roundi(24.0 * s)))
	GlassStyle.apply_font(album_name_label, "semibold", _title_font_size(expanded))

## 响应式缩放：更新整体比例后按当前展开态复位尺寸与字号
func apply_layout_scale(scale: float) -> void:
	if scale <= 0.0 or not is_inside_tree():
		return
	_layout_scale = scale
	_apply_visual_scale()
	if expand_tween:
		expand_tween.kill()
		expand_tween = null
	var expanded: bool = self.button_pressed
	var target_size := _expanded_size() if expanded else _collapsed_size()
	custom_minimum_size = target_size
	# 头部卡片不在容器内，需要显式同步尺寸
	if name == "SelectedAlbum":
		size = target_size
	_apply_font_sizes(expanded)
	abbr_label.offset_transform_scale = Vector2.ONE * (1.5 if expanded else 1.0)
	line.self_modulate.a = 1.0 if expanded else 0.0
	if album_name_label.has_method("refresh"):
		album_name_label.call("refresh")

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

## 创建列表项边框、角标与缩写标签的本地样式盒
func _setup_item_styles() -> void:
	_frame_normal = StyleBoxFlat.new()
	_frame_hover = StyleBoxFlat.new()
	_frame_selected = StyleBoxFlat.new()
	_frame_focus = StyleBoxFlat.new()
	_badge_sb = StyleBoxFlat.new()
	_abbr_sb = StyleBoxFlat.new()
	for sb in [_frame_normal, _frame_hover, _frame_selected, _frame_focus, _abbr_sb]:
		sb.set_corner_radius_all(int(FRAME_RADIUS))
	_badge_sb.set_corner_radius_all(75)
	_frame_normal.shadow_size = 6
	_frame_hover.shadow_size = 6
	_frame_selected.shadow_size = 10
	_badge_sb.shadow_size = 0
	_badge_sb.set_border_width_all(0)
	_abbr_sb.shadow_size = 4
	_abbr_sb.shadow_color = Color(0, 0, 0, 0.25)
	_abbr_sb.set_border_width_all(1)
	_abbr_sb.content_margin_left = 8.0
	_abbr_sb.content_margin_right = 8.0
	_abbr_sb.content_margin_top = 2.0
	_abbr_sb.content_margin_bottom = 2.0
	_frame_focus.draw_center = false
	_frame_focus.set_border_width_all(2)
	add_theme_stylebox_override("normal", _frame_normal)
	add_theme_stylebox_override("hover", _frame_hover)
	add_theme_stylebox_override("pressed", _frame_selected)
	add_theme_stylebox_override("hover_pressed", _frame_selected)
	add_theme_stylebox_override("focus", _frame_focus)
	abbr_label.add_theme_stylebox_override("normal", _abbr_sb)
	song_count_label.add_theme_stylebox_override("normal", _badge_sb)

## 主题刷新：边框、角标、标签与文字颜色随主题色/深浅色重算
func apply_theme() -> void:
	if _frame_normal == null:
		return
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_source("violet")
	song_count_accent = GlassStyle.accent_fill("violet")
	var border_soft := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var fill_glass := Color(1, 1, 1, 0.16) if light else Color(1, 1, 1, 0.05)
	var fill_glass_hi := Color(accent.r, accent.g, accent.b, 0.16) if light else Color(accent.r, accent.g, accent.b, 0.10)
	# 普通态：半透明玻璃细描边
	_frame_normal.bg_color = fill_glass
	_frame_normal.border_color = border_soft
	_frame_normal.set_border_width_all(1)
	_frame_normal.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.28)
	_frame_hover.bg_color = fill_glass_hi
	_frame_hover.border_color = Color(accent.r, accent.g, accent.b, 0.72)
	_frame_hover.set_border_width_all(1)
	_frame_hover.shadow_color = Color(accent.r, accent.g, accent.b, 0.25)
	# 选中态：主题色描边 + 柔和辉光
	_frame_selected.bg_color = fill_glass_hi
	_frame_selected.border_color = accent
	_frame_selected.set_border_width_all(2)
	_frame_selected.shadow_color = Color(accent.r, accent.g, accent.b, 0.38)
	_frame_focus.border_color = accent
	# 计数角标：圆形主题色底 + 白色数字
	_apply_font_sizes(self.button_pressed)
	song_count_label.add_theme_color_override("font_color", Color("#FFFFFF"))
	# 专辑缩写标签：半透明玻璃小标签
	_abbr_sb.bg_color = Color(0.02, 0.02, 0.03, 0.52) if not light else Color(0.04, 0.04, 0.08, 0.60)
	_abbr_sb.border_color = Color(1, 1, 1, 0.26)
	abbr_label.add_theme_color_override("font_color", COVER_TEXT_COLOR)
	# 展开时底部主题色分隔线
	var line_sb := line.get_theme_stylebox("panel") as StyleBoxLine
	if line_sb != null:
		line_sb.color = Color(accent.r, accent.g, accent.b, 0.85)
		line_sb.thickness = maxf(1.0, roundf(3.0 * _layout_scale))
	if album_name_label.has_method("set_locked_color"):
		album_name_label.call("set_locked_color", COVER_TEXT_COLOR)
	if album_name_label.has_method("refresh"):
		album_name_label.call("refresh")
	_apply_badge_style()

func _apply_badge_style() -> void:
	if _badge_sb == null or song_count_label == null or not is_instance_valid(song_count_label):
		return
	_badge_sb.bg_color = Color(song_count_accent.r, song_count_accent.g, song_count_accent.b, 0.95)

## 绑定专辑身份（两阶段构建 Phase A：仅设身份字段与按钮装配，不查 ChartDB、不刷新显示）
func bind_with_dict(parent: AlbumView, d: Dictionary, index: int, bg: ButtonGroup) -> void:
	item_dict = d
	item_id = String(d.get("id", ""))
	item_type = "album"
	item_index = index

	button = self
	button.button_group = bg

	enable_selected_animation(button, parent)

## 填充显示（两阶段构建 Phase B：标签/封面/名称滚动；复用项同时复位展开/选中动画态）
func fill_display() -> void:
	_refresh_display()
	_has_ready = true

## 兼容入口：bind + fill 一次完成（外部调用方仍可用；AlbumView 两阶段构建分开调用）
func setup_with_dict(parent: AlbumView, d: Dictionary, index: int, bg: ButtonGroup) -> void:
	bind_with_dict(parent, d, index, bg)
	fill_display()

## 设置显示的专辑内容（静态 SelectedAlbum 头部卡片用：不接按钮组、不绑定列表，仅填充显示）
## 头部卡片恒为展开态：若处于收起态（点击返回 AlbumView 后）先复位展开再刷内容
func set_display_album(d: Dictionary) -> void:
	item_dict = d
	item_id = String(d.get("id", ""))
	if not is_inside_tree() or album_name_label == null:
		return
	_refresh_labels()
	switch_cover_data()
	start_cover_load()

## 更新名称/计数标签（新建与复用共用）
func _refresh_labels() -> void:
	if item_dict.is_empty():
		push_error("AlbumListItem: Missing album data")
		return
	album_name_label.set_scroll_text(" %s" % String(item_dict.get("name", "")) if item_dict.get("name", "") else "Unknown")
	# Abbr：专辑有 abbr 字段则显示，否则隐藏
	var abbr := String(item_dict.get("abbr", ""))
	if abbr.is_empty():
		abbr_label.visible = false
	else:
		abbr_label.visible = true
		abbr_label.text = abbr
	song_count_label.text = "%d" % item_dict.get("song_count", 0)

## 复用刷新：重置展开/选中动画态 + 更新显示 + 重新加载封面
## 保留旧封面显示直到新封面加载完成（switch_cover_data 不清空 texture）
func _refresh_display() -> void:
	_refresh_labels()

	# 清理残留动画/选中态（展开动画改过尺寸/字号/NameBox 透明度，需复位到折叠默认）
	if expand_tween:
		expand_tween.kill()
		expand_tween = null
	if pulse_tween:
		pulse_tween.kill()
		pulse_tween = null
	if press_tween:
		press_tween.kill()
		press_tween = null
	offset_transform_scale = Vector2.ONE
	# 两阶段构建中，当前选中项可能已被 toggle 展开（select_item 置位 selected_item）。
	# Phase B 分批填充走到该项时需保留展开态，否则会被复位成折叠（表现为"展开后自动收起"）。
	var keep_expanded: bool = parent_node != null \
		and parent_node.selected_item == item_index \
		and button.button_pressed
	_layout_scale = _resolve_layout_scale()
	_apply_visual_scale()
	if keep_expanded:
		custom_minimum_size = _expanded_size()
		_apply_font_sizes(true)
		line.self_modulate.a = 1.0
		abbr_label.offset_transform_scale = Vector2.ONE * 1.5
		button.set_pressed_no_signal(true)
		is_selected = true
	else:
		custom_minimum_size = _collapsed_size()
		_apply_font_sizes(false)
		line.self_modulate.a = 0.0
		abbr_label.offset_transform_scale = Vector2.ONE
		button.set_pressed_no_signal(false)
		is_selected = false
	if album_name_label.has_method("refresh"):
		album_name_label.call("refresh")

	switch_cover_data()

## 重写基类虚函数：返回专辑封面 Texture2D
## 选择专辑下首个歌曲的首个 MIDI 的封面，否则由 FileSystemManager 返回默认封面
func _get_cover_texture() -> Texture2D:
	if item_dict.is_empty():
		return null
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return null
	return fs_mgr.load_cover_with_cache(fs_mgr.default_cover_if_missing(ChartDB.GetAlbumCoverPath(String(item_dict.get("id", "")))))

## 重写基类虚函数：返回封面文件路径（主线程调用，供异步加载器使用）
## 路径查询在主线程完成，后台线程只负责读盘
func _resolve_cover_path() -> String:
	if item_dict.is_empty():
		return ""
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return ""
	return fs_mgr.default_cover_if_missing(ChartDB.GetAlbumCoverPath(String(item_dict.get("id", ""))))

## 专辑按钮切换回调
func on_item_button_toggled(toggled_on: bool) -> void:
	if expand_tween:
		expand_tween.kill()
	
	expand_tween = AniMGR.create_managed_tween(self)
	expand_tween.set_ease(Tween.EASE_OUT)
	expand_tween.set_trans(Tween.TRANS_SINE)
	expand_tween.set_parallel(true)
	
	var expa: int = 1 if toggled_on else 0
	var collapsed := _collapsed_size()
	var expanded := _expanded_size()
	var target_size := expanded if expa == 1 else collapsed
	var target_font := roundi(lerpf(float(_title_font_size(false)), float(_title_font_size(true)), float(expa)))
	expand_tween.tween_property(self, "custom_minimum_size", target_size, 0.15)
	expand_tween.tween_property(album_name_label, "theme_override_font_sizes/font_size", target_font, 0.15)
	expand_tween.tween_property(line, "self_modulate:a", float(expa), 0.15)
	# abbr 标签：展开放大到 1.5，收起还原 1
	expand_tween.tween_property(abbr_label, "offset_transform_scale", Vector2.ONE * (1.0 + 0.5 * expa), 0.15)

	if toggled_on and parent_node:
		parent_node.selected_item = item_index
	
	expand_tween.finished.connect(func ():
		expand_tween.kill()
		expand_tween = null
		# 字号变化后重算滚动布局
		album_name_label.refresh()
	)

	# 因为塞在tween里的话，节点在屏幕外似乎无法触发，所以就成下面这样了
	await get_tree().create_timer(0.15).timeout
	if toggled_on and parent_node and parent_node.selected_item == item_index:
		parent_node.need_snap = true


func _on_selected_album_pressed() -> void:
	UiStatMGR.change_state(UiStatMGR.UIState.ALBUM_VIEW)
