## 专辑列表项组件
## 继承自 CoverListItemBase，显示专辑信息
## 两阶段构建：bind_with_dict（Phase A 绑定身份，不查 ChartDB/不刷新显示）→ fill_display（Phase B 填内容）
class_name AlbumListItem
extends CoverListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 标题字号（折叠 / 展开）
const TITLE_FONT_COLLAPSED := 22
const TITLE_FONT_EXPANDED := 29
## 静态选中专辑头卡标题字号与尺寸
const TITLE_FONT_HEADER := 29
const HEADER_SIZE := Vector2(700.0, 300.0)
## 列表项尺寸：未展开项与 Song/SortedMidi 列表项同宽高，展开项宽高同时增大
const ITEM_SIZE_COLLAPSED := Vector2(660.0, 108.0)
const ITEM_SIZE_EXPANDED := Vector2(700.0, 300.0)
## 展开态标题与分隔线、底边的统一间距
const EXPANDED_TEXT_MARGIN := 18.0
const EXPANDED_LINE_THICKNESS := 3.0
## 展开/收起动画时长（同一帧内多个项由共享补间同步驱动）
const EXPAND_TWEEN_DURATION := 0.15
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
## 本次切换的吸附是否由父级展开动画统一驱动（避免计时器结束后再次触发吸附）
var expand_snap_managed_by_parent: bool = false
## 当前自适应宽度下的项尺寸与内部缩放系数
var item_size_collapsed: Vector2 = ITEM_SIZE_COLLAPSED
var item_size_expanded: Vector2 = ITEM_SIZE_EXPANDED
var header_size: Vector2 = HEADER_SIZE
var layout_scale: float = 1.0

## 是否已 ready 且填充过显示（fill_display 后置 true；bind 阶段保持 false 等待 Phase B）
var _has_ready: bool = false
## 折叠态标题/分隔线布局基线，用于展开后恢复
var _base_title_min_y: float = 0.0
var _base_title_top: float = 0.0
var _base_title_bottom: float = 0.0
var _base_line_min_y: float = 0.0
var _base_line_top: float = 0.0
var _base_line_bottom: float = 0.0
var _base_title_valign: int = VERTICAL_ALIGNMENT_BOTTOM

func _ready() -> void:
	cover_texture = $C/Cover
	_setup_item_styles()
	_apply_internal_metrics()
	if _is_header():
		_apply_header_layout()
	_save_text_layout_baseline()
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	# 显示填充由 fill_display() 统一驱动（Phase B），_ready 不再阻塞等待信号
	if _is_header() and self.button_pressed:
		on_item_button_toggled(true)


## 按列宽与内部缩放系数更新列表项尺寸
func apply_list_widths(collapsed_w: float, expanded_w: float, header_w: float, target_scale: float = 1.0) -> void:
	var new_scale := maxf(target_scale, 0.01)
	var new_collapsed := Vector2(collapsed_w, ITEM_SIZE_COLLAPSED.y * new_scale)
	var new_expanded := Vector2(expanded_w, ITEM_SIZE_EXPANDED.y * new_scale)
	var new_header := Vector2(header_w, HEADER_SIZE.y * new_scale)
	if is_equal_approx(layout_scale, new_scale) \
			and item_size_collapsed.is_equal_approx(new_collapsed) \
			and item_size_expanded.is_equal_approx(new_expanded) \
			and header_size.is_equal_approx(new_header):
		return
	var scale_changed := not is_equal_approx(layout_scale, new_scale)
	layout_scale = new_scale
	item_size_collapsed = new_collapsed
	item_size_expanded = new_expanded
	header_size = new_header
	if is_node_ready():
		_apply_internal_metrics()
		if expand_tween == null or not expand_tween.is_valid():
			if _is_header():
				custom_minimum_size = header_size
			elif button != null and button.button_pressed:
				custom_minimum_size = item_size_expanded
			else:
				custom_minimum_size = item_size_collapsed
			# 仅缩放系数或展开态/头卡需要重排字体与分隔线；纯宽度变化只更新内部偏移
			if scale_changed or _is_header() or (button != null and button.button_pressed):
				apply_theme()
	else:
		# 节点尚未 ready 时由 _ready 按缓存的尺寸与缩放系数完成应用
		pass

## 更新随布局缩放系数变化的内部节点尺寸与偏移
func _apply_internal_metrics() -> void:
	var k := layout_scale
	abbr_label.custom_minimum_size = Vector2(0.0, 28.0 * k)
	abbr_label.offset_left = 16.0 * k
	abbr_label.offset_top = 8.0 * k
	abbr_label.offset_right = 140.0 * k
	abbr_label.offset_bottom = 36.0 * k
	line.offset_left = 10.0 * k
	line.offset_top = -36.0 * k
	line.offset_right = -14.0 * k
	line.offset_bottom = -8.0 * k
	album_name_label.offset_left = 14.0 * k
	album_name_label.offset_top = 40.0 * k
	album_name_label.offset_right = -84.0 * k
	album_name_label.offset_bottom = -8.0 * k
	song_count_label.offset_left = -84.0 * k
	song_count_label.offset_top = 10.0 * k
	song_count_label.offset_right = -12.0 * k
	song_count_label.offset_bottom = 82.0 * k

## 是否为 SongView 过渡展示的静态选中专辑头卡
func _is_header() -> bool:
	return name == "SelectedAlbum"


## 静态头卡沿用展开态尺寸与内部排版，与列表项的紧凑布局区分
func _apply_header_layout() -> void:
	custom_minimum_size = header_size
	abbr_label.custom_minimum_size = Vector2(0, 26)
	abbr_label.offset_left = 16.0
	abbr_label.offset_top = 13.0
	abbr_label.offset_right = 120.0
	abbr_label.offset_bottom = 38.0
	line.custom_minimum_size = Vector2(0, 56)
	line.offset_left = 7.0
	line.offset_top = -38.0
	line.offset_right = -11.0
	line.offset_bottom = -8.0
	album_name_label.custom_minimum_size = Vector2(0, 56)
	album_name_label.offset_left = 10.0
	album_name_label.offset_top = 58.0
	album_name_label.offset_right = -56.0
	album_name_label.offset_bottom = -6.0
	song_count_label.offset_left = -112.0
	song_count_label.offset_top = 8.0
	song_count_label.offset_right = -8.0
	song_count_label.offset_bottom = 112.0

func _save_text_layout_baseline() -> void:
	var k := layout_scale
	_base_title_min_y = album_name_label.custom_minimum_size.y
	_base_title_top = 40.0 * k
	_base_title_bottom = -8.0 * k
	_base_title_valign = album_name_label.vertical_alignment
	_base_line_min_y = line.custom_minimum_size.y
	_base_line_top = -36.0 * k
	_base_line_bottom = -8.0 * k

func _restore_text_layout() -> void:
	var k := layout_scale
	album_name_label.custom_minimum_size.y = 0.0
	album_name_label.offset_top = 40.0 * k
	album_name_label.offset_bottom = -8.0 * k
	album_name_label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	line.custom_minimum_size.y = 0.0
	line.offset_top = -36.0 * k
	line.offset_bottom = -8.0 * k

## 展开态下让标题被分隔线与底边夹住，并且上下间距相等
func _layout_expanded_title(height: float, font_size: int = -1) -> void:
	var fs := font_size if font_size > 0 else album_name_label.get_theme_font_size("font_size")
	var font := album_name_label.get_theme_font("font")
	var text_h := font.get_height(fs)
	var margin := EXPANDED_TEXT_MARGIN * layout_scale
	var thickness := EXPANDED_LINE_THICKNESS * layout_scale
	var line_y := height - margin * 2.0 - text_h - thickness
	line.custom_minimum_size.y = 0.0
	line.offset_top = line_y - height
	line.offset_bottom = line_y + thickness - height
	album_name_label.custom_minimum_size.y = 0.0
	album_name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	album_name_label.offset_top = line_y + thickness + margin
	album_name_label.offset_bottom = -margin

func _exit_tree() -> void:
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
	var k := layout_scale
	var count_fs := maxi(1, roundi(44.0 * k))
	GlassStyle.apply_font(song_count_label, "semibold", count_fs)
	song_count_label.add_theme_color_override("font_color", Color("#FFFFFF"))
	# 专辑缩写标签：半透明玻璃小标签
	_abbr_sb.bg_color = Color(0.02, 0.02, 0.03, 0.52) if not light else Color(0.04, 0.04, 0.08, 0.60)
	_abbr_sb.border_color = Color(1, 1, 1, 0.26)
	GlassStyle.apply_font(abbr_label, "label", maxi(1, roundi(18.0 * k)))
	abbr_label.add_theme_color_override("font_color", COVER_TEXT_COLOR)
	# 展开时底部主题色分隔线
	var line_sb := line.get_theme_stylebox("panel") as StyleBoxLine
	if line_sb != null:
		line_sb.color = Color(accent.r, accent.g, accent.b, 0.85)
		line_sb.thickness = maxi(1, roundi(3.0 * k))
	# 专辑标题：字体随当前展开态保持大小，颜色固定为封面上的浅色
	var title_size := maxi(1, roundi(float(TITLE_FONT_COLLAPSED) * k))
	var expanded_size := maxi(1, roundi(float(TITLE_FONT_HEADER) * k))
	if _is_header():
		title_size = expanded_size
	elif self.button_pressed:
		expanded_size = maxi(1, roundi(float(TITLE_FONT_EXPANDED) * k))
		title_size = expanded_size
	GlassStyle.apply_font(album_name_label, "semibold", title_size)
	if album_name_label.has_method("set_locked_color"):
		album_name_label.call("set_locked_color", COVER_TEXT_COLOR)
	if album_name_label.has_method("refresh"):
		album_name_label.call("refresh")
	if _is_header():
		_layout_expanded_title(header_size.y, expanded_size)
	elif self.button_pressed:
		_layout_expanded_title(item_size_expanded.y, expanded_size)
	else:
		_restore_text_layout()
	_apply_badge_style()

func _apply_badge_style() -> void:
	if _badge_sb == null:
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
	if not is_inside_tree():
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
	if keep_expanded:
		var expanded_size := header_size if _is_header() else item_size_expanded
		var expanded_font := maxi(1, roundi(float(TITLE_FONT_HEADER if _is_header() else TITLE_FONT_EXPANDED) * layout_scale))
		custom_minimum_size = expanded_size
		GlassStyle.apply_font(album_name_label, "semibold", expanded_font)
		_layout_expanded_title(expanded_size.y, expanded_font)
		line.self_modulate.a = 1.0
		abbr_label.offset_transform_scale = Vector2.ONE * 1.5
		button.set_pressed_no_signal(true)
		is_selected = true
	else:
		custom_minimum_size = item_size_collapsed
		GlassStyle.apply_font(album_name_label, "semibold", maxi(1, roundi(float(TITLE_FONT_COLLAPSED) * layout_scale)))
		_restore_text_layout()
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
	expand_snap_managed_by_parent = false
	if parent_node != null and parent_node.has_method("request_album_item_toggle_anim"):
		parent_node.request_album_item_toggle_anim(self, toggled_on)
	else:
		if expand_tween:
			expand_tween.kill()
			expand_tween = null
		var tween := AniMGR.create_managed_tween(self)
		expand_tween = tween
		tween.set_ease(Tween.EASE_OUT)
		tween.set_trans(Tween.TRANS_SINE)
		tween.set_parallel(true)
		add_expand_anim_to_tween(tween, toggled_on)
		tween.finished.connect(func ():
			if expand_tween == tween:
				expand_tween = null
			tween.kill()
			# 字号变化后重算滚动布局
			album_name_label.refresh()
		)

	if toggled_on and parent_node:
		parent_node.selected_item = item_index

	# 因为塞在tween里的话，节点在屏幕外似乎无法触发，所以就成下面这样了
	await get_tree().create_timer(EXPAND_TWEEN_DURATION).timeout
	if toggled_on and parent_node and parent_node.selected_item == item_index \
			and not expand_snap_managed_by_parent:
		parent_node.need_snap = true

## 返回切换动画完成后的目标尺寸
func get_toggle_target_size(toggled_on: bool) -> Vector2:
	if _is_header():
		return header_size
	return item_size_expanded if toggled_on else item_size_collapsed

## 将当前项的展开/收起属性动画追加到指定补间，并立即应用文本布局
func add_expand_anim_to_tween(tween: Tween, toggled_on: bool) -> void:
	var expa: int = 1 if toggled_on else 0
	var target_size := get_toggle_target_size(toggled_on)
	var base_font := maxi(1, roundi(float(TITLE_FONT_COLLAPSED) * layout_scale))
	var expanded_font := maxi(1, roundi(float(TITLE_FONT_HEADER if _is_header() else TITLE_FONT_EXPANDED) * layout_scale))
	tween.tween_property(self, "custom_minimum_size", target_size, EXPAND_TWEEN_DURATION)
	tween.tween_property(album_name_label, "theme_override_font_sizes/font_size",
		base_font + (expanded_font - base_font) * expa, EXPAND_TWEEN_DURATION)
	tween.tween_property(line, "self_modulate:a", float(expa), EXPAND_TWEEN_DURATION)
	# abbr 标签：展开放大到 1.5，收起还原 1
	tween.tween_property(abbr_label, "offset_transform_scale", Vector2.ONE * (1.0 + 0.5 * expa), EXPAND_TWEEN_DURATION)
	if toggled_on:
		_layout_expanded_title(target_size.y, expanded_font)
	else:
		_restore_text_layout()


func _on_selected_album_pressed() -> void:
	UiStatMGR.change_state(UiStatMGR.UIState.ALBUM_VIEW)
