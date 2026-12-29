## 歌曲列表项组件
## 继承自 CoverListItemBase，显示歌曲信息（含封面视差）
class_name SongListItem
extends CoverListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 列表项圆角（克制，与斜切卡片协调）
const FRAME_RADIUS := 4.0
## 封面/遮罩上的固定浅色文字
const COVER_TEXT_COLOR := Color("#F4F5FA")
## 布局缩放系数（普通歌曲页为 1，独立面板随设计缩放收缩）
var layout_scale: float = 1.0
var _pending_list_layout: bool = false

## 按当前缩放系数调整列表项内部尺寸，项宽由列表容器自动填充
func apply_list_layout(target_scale: float = 1.0) -> void:
	layout_scale = maxf(target_scale, 0.01)
	_pending_list_layout = true
	custom_minimum_size = Vector2(0.0, 108.0 * layout_scale)
	if not is_node_ready():
		return
	_pending_list_layout = false
	_apply_internal_layout()

func _apply_internal_layout() -> void:
	hbox.offset_left = 6.0 * layout_scale
	hbox.offset_top = 6.0 * layout_scale
	hbox.offset_right = -6.0 * layout_scale
	hbox.offset_bottom = -6.0 * layout_scale
	scrim.offset_top = -67.0 * layout_scale
	scrim.offset_bottom = 3.0 * layout_scale
	song_name_label.custom_minimum_size = Vector2(0.0, 44.0 * layout_scale)
	song_name_label.offset_top = -44.0 * layout_scale
	name_box.custom_minimum_size = Vector2(0.0, 36.0 * layout_scale)
	name_box.offset_left = 16.0 * layout_scale
	name_box.offset_top = 62.0 * layout_scale
	name_box.offset_bottom = 98.0 * layout_scale
	midi_count_label.custom_minimum_size = Vector2(116.0 * layout_scale, 0.0)
	midi_count_label.custom_maximum_size = Vector2(-1.0, 108.0 * layout_scale)
	_apply_item_fonts()

## 引用节点（需要根据实际场景结构调整）
@onready var hbox: HBoxContainer = $HBoxC
@onready var song_name_label: Label = $HBoxC/C/SongName
@onready var name_box: Control = $HBoxC/C/NameBox
@onready var scrim: TextureRect = $HBoxC/C/Scrim
@onready var midi_count_label: Label = %SongCount
@onready var cover: TextureRect = $HBoxC/C/Cover

@onready var animation_manager: AnimationManager = AniMGR

## 歌曲轻量投影数据（ChartDB.GetSongItemsByAlbum 返回的字典）
var item_dict: Dictionary = {}

## 谱面计数角标的强调色（列表容器或主题刷新写入）
var midi_count_accent: Color = Color("#A06BFF"):
	set(value):
		midi_count_accent = value
		_apply_badge_style()

var _frame_normal: StyleBoxFlat = null
var _frame_hover: StyleBoxFlat = null
var _frame_selected: StyleBoxFlat = null
var _frame_focus: StyleBoxFlat = null
var _badge_sb: StyleBoxFlat = null

signal _init_fin

func _ready() -> void:
	_pending_list_layout = false
	_apply_internal_layout()
	# SongListItem 不使用视差滚动（封面静态显示）
	_parallax_enabled = false
	# 给基类 cover_texture 赋值，启用封面加载/释放机制
	cover_texture = $HBoxC/C/Cover
	_setup_item_styles()
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	await _init_fin
	_refresh_labels()

func _on_language_changed(_language_index: int) -> void:
	if is_node_ready() and not item_dict.is_empty():
		_refresh_labels()

func _refresh_labels() -> void:
	var name_str: String = " %s" % String(item_dict.get("name", "")) if item_dict.get("name", "") else I18n.t("未知")
	# track 兼容 int/float（旧 JSON 可能被存为 1.0，roundi 确保 0.6→1、1.0→1 一致）
	var track_raw = item_dict.get("track", 0)
	var track_val: int = track_raw if typeof(track_raw) == TYPE_INT else int(roundf(float(track_raw)))
	if track_val != 0:
		name_str = "%02d:%s" % [track_val, name_str]
	song_name_label.set_scroll_text(name_str)
	midi_count_label.text = "%d" % item_dict.get("midi_count", 0)

	# 直接开始加载封面（不等列表构建完毕）
	# 命中 WeakRef 缓存时零开销同步应用；未命中则入 CoverLoader 异步队列，不阻塞主线程
	# 列表的 trigger_cover_chain 仍处理"释放后重载"场景（状态切换回视图时）与 path 暂不可用的重试
	start_cover_load()

## 从歌曲轻量投影字典初始化显示（DB 返回，无完整 SongData）
func setup_with_dict(parent: SongView, d: Dictionary, index: int, bg: ButtonGroup) -> void:
	item_dict = d
	item_id = String(d.get("id", ""))
	item_type = "song"
	item_index = index

	button = self
	button.button_group = bg

	enable_selected_animation(button, parent)

	_init_fin.emit()

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)

## 创建列表项边框与计数角标的本地样式盒
func _setup_item_styles() -> void:
	_frame_normal = StyleBoxFlat.new()
	_frame_hover = StyleBoxFlat.new()
	_frame_selected = StyleBoxFlat.new()
	_frame_focus = StyleBoxFlat.new()
	_badge_sb = StyleBoxFlat.new()
	for sb in [_frame_normal, _frame_hover, _frame_selected, _frame_focus]:
		sb.set_corner_radius_all(int(FRAME_RADIUS))
	# 计数角标：原版实色方块
	_badge_sb.set_corner_radius_all(0)
	_frame_normal.shadow_size = 6
	_frame_hover.shadow_size = 6
	_frame_selected.shadow_size = 10
	_badge_sb.shadow_size = 0
	_badge_sb.set_border_width_all(0)
	_frame_focus.draw_center = false
	_frame_focus.set_border_width_all(2)
	add_theme_stylebox_override("normal", _frame_normal)
	add_theme_stylebox_override("hover", _frame_hover)
	add_theme_stylebox_override("pressed", _frame_selected)
	add_theme_stylebox_override("hover_pressed", _frame_selected)
	add_theme_stylebox_override("focus", _frame_focus)
	midi_count_label.add_theme_stylebox_override("normal", _badge_sb)

## 主题刷新：边框、计数角标与标题文字随主题色/深浅色重算
func apply_theme() -> void:
	if _frame_normal == null:
		return
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_source("violet")
	var border_soft := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var fill_glass := Color(1, 1, 1, 0.16) if light else Color(1, 1, 1, 0.05)
	var fill_glass_hi := Color(accent.r, accent.g, accent.b, 0.16) if light else Color(accent.r, accent.g, accent.b, 0.10)
	_frame_normal.bg_color = fill_glass
	_frame_normal.border_color = border_soft
	_frame_normal.set_border_width_all(1)
	_frame_normal.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.28)
	_frame_hover.bg_color = fill_glass_hi
	_frame_hover.border_color = Color(accent.r, accent.g, accent.b, 0.72)
	_frame_hover.set_border_width_all(1)
	_frame_hover.shadow_color = Color(accent.r, accent.g, accent.b, 0.25)
	_frame_selected.bg_color = fill_glass_hi
	_frame_selected.border_color = accent
	_frame_selected.set_border_width_all(2)
	_frame_selected.shadow_color = Color(accent.r, accent.g, accent.b, 0.38)
	_frame_focus.border_color = accent
	# 计数角标：主题色实心方块
	_badge_sb.bg_color = Color(accent.r, accent.g, accent.b, 0.9)
	_badge_sb.border_width_left = 0
	_badge_sb.border_width_top = 0
	_badge_sb.border_width_right = 0
	_badge_sb.border_width_bottom = 0
	_badge_sb.shadow_size = 0
	midi_count_label.add_theme_color_override("font_color", Color("#FFFFFF"))
	if song_name_label.has_method("set_locked_color"):
		song_name_label.call("set_locked_color", COVER_TEXT_COLOR)
	if song_name_label.has_method("refresh"):
		song_name_label.call("refresh")
	midi_count_accent = GlassStyle.accent_fill("violet")

func _apply_item_fonts() -> void:
	GlassStyle.apply_font(midi_count_label, "semibold", maxi(1, roundi(58.0 * layout_scale)))
	GlassStyle.apply_font(song_name_label, "semibold", maxi(1, roundi(28.0 * layout_scale)))

func _apply_badge_style() -> void:
	if _badge_sb == null:
		return
	_badge_sb.bg_color = Color(midi_count_accent.r, midi_count_accent.g, midi_count_accent.b, 0.9)

## 重写基类钩子：封面 texture 设置完成后应用 item_index 静态错位
## 不同歌曲项显示封面图的不同区域，避免所有歌曲显示同一部分
func _on_cover_texture_set() -> void:
	_apply_static_cover_offset(0)

## 应用基于 item_index 的静态错位
## 若布局未稳定（size 为 0），延迟到下一帧重试，最多 10 次后放弃（避免异常布局下无限重试）
func _apply_static_cover_offset(retry: int = 0) -> void:
	if not is_instance_valid(self) or not cover or not cover.texture:
		return
	if cover.size.y <= 0 or self.size.y <= 0:
		if retry < 10:
			# 布局未稳定，下一帧重试（不阻塞 start_cover_load 的 emit 传播）
			call_deferred("_apply_static_cover_offset", retry + 1)
		return
	var cover_h: int = int(max(cover.size.y - self.size.y, 1))
	cover.offset_transform_position.y = -(floori(self.size.y * item_index) % cover_h)

## 重写基类虚函数：返回歌曲封面 Texture2D
## 使用当前专辑下该歌曲的谱面封面：同名歌曲在不同专辑可能共用 song_id，不能按 song_id 查全局歌曲
func _get_cover_texture() -> Texture2D:
	if item_dict.is_empty():
		return null
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return null
	return fs_mgr.load_cover_with_cache(fs_mgr.default_cover_if_missing(String(item_dict.get("cover_path", ""))))

## 重写基类虚函数：返回封面文件路径（主线程调用，供异步加载器使用）
## 路径查询在主线程完成，后台线程只负责读盘
func _resolve_cover_path() -> String:
	if item_dict.is_empty():
		return ""
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return ""
	var real := fs_mgr.default_cover_if_missing(String(item_dict.get("cover_path", "")))
	# 同一 coverHash 的封面内容一致，复用首个解析路径作为缓存键，同 hash 歌曲共享一份 Texture
	return fs_mgr.canonicalize_cover_key(real, String(item_dict.get("coverHash", "")))
