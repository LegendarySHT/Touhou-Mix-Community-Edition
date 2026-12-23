## 排序MIDI列表项组件
## 继承自 CoverListItemBase，显示排序视图中的MIDI谱面信息
extends CoverListItemBase

class_name SortedMidiListItem

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 列表项圆角（克制，与斜切卡片协调）
const FRAME_RADIUS := 4.0
## 封面/遮罩上的固定浅色文字
const COVER_TEXT_COLOR := Color("#F4F5FA")
## 设计基准尺寸（900×150，保持 6:1 长宽比）
const DESIGN_WIDTH: float = 900.0
const DESIGN_HEIGHT: float = 150.0
const DESIGN_TEXT_FONT_SIZE := 18
const DESIGN_TITLE_FONT_SIZE := 24

## 当前布局缩放系数
var _layout_scale: float = 1.0

## 引用节点
@onready var status_label: Label = $MidiName/Status
@onready var midi_name_label: Label = $MidiName
@onready var author_label: Label = $MidiName/Author
@onready var data_label: Label = $Data
# cover_texture 继承自 CoverListItemBase，在 _ready() 中赋值

@onready var state_manager:UIStateManager = UiStatMGR

## 轻量投影数据（ChartDB.GetSortedMidiListItems / GetMidiListItemsByKeys 返回的字典）
## 替代完整 MidiData，避免列表全量水合；点击时由 SortedMidiView 惰性水合完整对象
var item_dict: Dictionary = {}

## 选择动画补间
var select_tween: Tween

## 刷新入场动画补间（复用时从左侧滑入）
var _refresh_ani_tween: Tween

## 入场动画抑制开关：滚动复用/虚拟化补位时不播滑入动画，仅普通刷新（切筛选进顶）播放
var _suppress_refresh_animation: bool = false

signal _init_fin

var _has_ready: bool = false

var _frame_normal: StyleBoxFlat = null
var _frame_hover: StyleBoxFlat = null
var _frame_selected: StyleBoxFlat = null
var _frame_focus: StyleBoxFlat = null
var _data_sb: StyleBoxFlat = null
var _status_sb: StyleBoxFlat = null

func _ready() -> void:
	cover_texture = $C/Cover
	_layout_scale = _resolve_layout_scale()
	_setup_item_styles()
	_apply_visual_scale()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	await _init_fin
	# 先置位 _has_ready 再刷新：_refresh_display 里据此走"复用"分支（含播放入场动画），
	# 否则首次构建恒跳过动画（必须在 _play_refresh_slide_in / switch_cover_data 判断之前置位）
	_has_ready = true
	_refresh_display()

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

## 当前列表项缩放：跟随宿主列表宽度（列表宽 1020 对应 1.0）
func _resolve_layout_scale() -> float:
	if parent_node != null and parent_node.has_method("get_item_layout_scale"):
		return maxf(float(parent_node.call("get_item_layout_scale")), 0.01)
	var vp := get_viewport_rect().size
	var skew_w := vp.x - vp.y * 0.2679491924311227
	return maxf(skew_w * 2.0 / 3.0 / 1020.0, 0.01)

func _apply_visual_scale() -> void:
	if not is_node_ready():
		return
	var s := _layout_scale
	var w := DESIGN_WIDTH * s
	var h := DESIGN_HEIGHT * s
	custom_minimum_size = Vector2(w, h)
	if anchor_left == 0.0 and anchor_right == 0.0:
		offset_left = 0.0
		offset_right = w
	if anchor_top == 0.0 and anchor_bottom == 0.0:
		offset_top = 0.0
		offset_bottom = h
	var cover := get_node_or_null("C/Cover") as Control
	if cover:
		cover.offset_left = 2.0 * s
		cover.offset_top = 2.0 * s
		cover.offset_right = -2.0 * s
		cover.offset_bottom = 450.0 * s

func _apply_font_sizes() -> void:
	var s := _layout_scale
	GlassStyle.apply_font(data_label, "medium", maxi(1, roundi(DESIGN_TEXT_FONT_SIZE * s)))
	GlassStyle.apply_font(midi_name_label, "semibold", maxi(1, roundi(DESIGN_TITLE_FONT_SIZE * s)))
	GlassStyle.apply_font(author_label, "regular", maxi(1, roundi(DESIGN_TEXT_FONT_SIZE * s)))
	GlassStyle.apply_font(status_label, "label", maxi(1, roundi(DESIGN_TEXT_FONT_SIZE * s)))

## 响应式缩放：更新项尺寸与内部文字排版
func apply_layout_scale(scale: float) -> void:
	if scale <= 0.0 or not is_inside_tree():
		return
	_layout_scale = scale
	_apply_visual_scale()
	_apply_font_sizes()
	_apply_text_layout()

## 创建列表项边框、数据标签与状态标签的本地样式盒
func _setup_item_styles() -> void:
	_frame_normal = StyleBoxFlat.new()
	_frame_hover = StyleBoxFlat.new()
	_frame_selected = StyleBoxFlat.new()
	_frame_focus = StyleBoxFlat.new()
	_data_sb = StyleBoxFlat.new()
	_status_sb = StyleBoxFlat.new()
	for sb in [_frame_normal, _frame_hover, _frame_selected, _frame_focus, _data_sb, _status_sb]:
		sb.set_corner_radius_all(int(FRAME_RADIUS))
	_frame_normal.shadow_size = 6
	_frame_hover.shadow_size = 6
	_frame_selected.shadow_size = 10
	_frame_focus.draw_center = false
	_frame_focus.set_border_width_all(2)
	_data_sb.set_border_width_all(1)
	_data_sb.shadow_size = 4
	_data_sb.shadow_color = Color(0, 0, 0, 0.24)
	_data_sb.content_margin_left = 10.0
	_data_sb.content_margin_right = 10.0
	_data_sb.content_margin_top = 4.0
	_data_sb.content_margin_bottom = 4.0
	_status_sb.set_border_width_all(1)
	_status_sb.content_margin_left = 8.0
	_status_sb.content_margin_right = 8.0
	_status_sb.content_margin_top = 2.0
	_status_sb.content_margin_bottom = 2.0
	add_theme_stylebox_override("normal", _frame_normal)
	add_theme_stylebox_override("hover", _frame_hover)
	add_theme_stylebox_override("pressed", _frame_selected)
	add_theme_stylebox_override("hover_pressed", _frame_selected)
	add_theme_stylebox_override("focus", _frame_focus)
	data_label.add_theme_stylebox_override("normal", _data_sb)
	status_label.add_theme_stylebox_override("normal", _status_sb)

## 主题刷新：边框、文字层级与玻璃标签随主题色/深浅色重算
func apply_theme() -> void:
	if _frame_normal == null:
		return
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_source("violet")
	var border_soft := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var fill_glass := Color(1, 1, 1, 0.16) if light else Color(1, 1, 1, 0.05)
	var fill_glass_hi := Color(accent.r, accent.g, accent.b, 0.16) if light else Color(accent.r, accent.g, accent.b, 0.10)
	_frame_normal.bg_color = fill_glass
	_frame_normal.draw_center = false
	_frame_normal.border_color = border_soft
	_frame_normal.set_border_width_all(1)
	_frame_normal.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.28)
	_frame_hover.bg_color = fill_glass_hi
	_frame_hover.draw_center = false
	_frame_hover.border_color = Color(accent.r, accent.g, accent.b, 0.72)
	_frame_hover.set_border_width_all(1)
	_frame_hover.shadow_color = Color(accent.r, accent.g, accent.b, 0.25)
	_frame_selected.bg_color = fill_glass_hi
	_frame_selected.border_color = accent
	_frame_selected.set_border_width_all(2)
	_frame_selected.shadow_color = Color(accent.r, accent.g, accent.b, 0.38)
	_frame_focus.border_color = accent
	# 顶部元数据标签：深色玻璃胶囊
	_data_sb.bg_color = Color(0.02, 0.02, 0.03, 0.30) if not light else Color(0.04, 0.04, 0.08, 0.38)
	_data_sb.border_color = Color(1, 1, 1, 0.18)
	_apply_font_sizes()
	data_label.add_theme_color_override("font_color", COVER_TEXT_COLOR)
	# 标题与作者
	midi_name_label.add_theme_color_override("font_color", COVER_TEXT_COLOR)
	author_label.add_theme_color_override("font_color", Color(0.96, 0.97, 1.0, 0.92))
	# 状态标签：主题色玻璃描边
	_status_sb.bg_color = Color(accent.r, accent.g, accent.b, 0.18) if not light else Color(accent.r, accent.g, accent.b, 0.22)
	_status_sb.border_color = Color(accent.r, accent.g, accent.b, 0.72)
	status_label.add_theme_color_override("font_color", accent.lightened(0.18))
	_apply_text_layout()


## 按当前字号重排顶部数据条与封面底部两行文字，保持合适间距
func _apply_text_layout() -> void:
	var s := _layout_scale
	var item_h := DESIGN_HEIGHT * s
	# 数据条：左上角贴边，自身高度随字号与内边距撑开
	var data_margin_h := 10.0 * s
	var data_margin_v := 4.0 * s
	_data_sb.content_margin_left = data_margin_h
	_data_sb.content_margin_right = data_margin_h
	_data_sb.content_margin_top = data_margin_v
	_data_sb.content_margin_bottom = data_margin_v
	var data_h := maxf(data_label.get_theme_font("font").get_height(data_label.get_theme_font_size("font_size")) + data_margin_v * 2.0, 28.0 * s)
	var data_top := 4.0 * s
	data_label.offset_left = 16.0 * s
	data_label.offset_top = data_top
	data_label.offset_right = 780.0 * s
	data_label.offset_bottom = data_top + data_h
	# 标题与作者两行：底边贴近卡片底部，按实际字高留出间距
	var title_h := midi_name_label.get_theme_font("font").get_height(midi_name_label.get_theme_font_size("font_size"))
	var author_h := author_label.get_theme_font("font").get_height(author_label.get_theme_font_size("font_size"))
	var gap := 6.0 * s
	var bottom_margin := 4.0 * s
	var block_bottom := item_h - bottom_margin
	var title_top := block_bottom - title_h - gap - author_h
	var min_top := data_top + data_h + 2.0 * s
	if title_top < min_top:
		# 空间不足时先压缩两行间距与底边距
		gap = maxf(0.0, gap - (min_top - title_top))
		title_top = block_bottom - title_h - gap - author_h
		if title_top < min_top:
			bottom_margin = maxf(0.0, bottom_margin - (min_top - title_top))
			block_bottom = item_h - bottom_margin
			title_top = block_bottom - title_h - gap - author_h
	midi_name_label.offset_left = 32.0 * s
	midi_name_label.offset_right = -32.0 * s
	midi_name_label.offset_top = title_top - item_h
	midi_name_label.offset_bottom = block_bottom - item_h
	author_label.offset_left = 0.0
	author_label.offset_top = -author_h
	author_label.offset_right = 600.0 * s
	author_label.offset_bottom = 0.0
	status_label.offset_left = -150.0 * s
	status_label.offset_top = -author_h
	status_label.offset_right = 0.0
	status_label.offset_bottom = 0.0
	_status_sb.content_margin_left = 8.0 * s
	_status_sb.content_margin_right = 8.0 * s
	_status_sb.content_margin_top = 2.0 * s
	_status_sb.content_margin_bottom = 2.0 * s

## 刷新显示数据并重新加载封面（新建与复用共用）
## 复用时先 switch_cover_data 重置加载状态（保留旧 texture 显示），再 start_cover_load 加载新封面；
## 新建节点 _cover_loaded=false 无需 switch_cover_data（避免冗余操作）
## 注:新建项若 path 暂不可用,start_cover_load 直接 return,由列表 trigger_cover_chain 统一重试
func _refresh_display() -> void:
	# 显示MIDI信息：下载/游玩/赞/踩，数字右对齐留六位
	get_node("Data").text = "下载 %6d | 游玩 %6d | 赞 %6d | 踩 %6d" % [
		item_dict.get("download_count", 0),
		item_dict.get("trial_count", 0),
		item_dict.get("up_count", 0),
		item_dict.get("down_count", 0)]
	status_label.text = String(item_dict.get("status", ""))
	midi_name_label.text = String(item_dict.get("name", "")).strip_edges()
	var artist := String(item_dict.get("artist_name", ""))
	author_label.text = artist if not artist.is_empty() else "Unknown"

	if _has_ready:
		switch_cover_data()
		_play_refresh_slide_in()

## 复用刷新时的滑入动画：offset_transform_position_ratio.x 从 -2 回到 0
## 仅当项自然位置（ratio=0）与父级可见区域重合时播放；不可见则直接归零
func _play_refresh_slide_in() -> void:
	if _refresh_ani_tween:
		_refresh_ani_tween.kill()
		_refresh_ani_tween = null

	# 滚动复用/虚拟化补位：直接归零，不播放滑入动画
	if _suppress_refresh_animation:
		offset_transform_position_ratio.x = 0.0
		return

	# 切换筛选已跳回顶部，固定为可见项播放入场动画：
	# 观感上整列表重新入场，掩盖"跳回顶部"的瞬时切位；不可见项不建动画省资源

	# 临时重置 x ratio 到 0，检测自然位置是否可见
	offset_transform_position_ratio.x = 0.0
	var in_view := _is_in_viewport()

	if in_view:
		# 可见：从左侧 -2 滑入到 0
		offset_transform_position_ratio.x = -2.0
		_refresh_ani_tween = AniMGR.create_managed_tween(self)
		_refresh_ani_tween.tween_property(
			self, "offset_transform_position_ratio:x", 0.0, 0.4
		).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_CUBIC)
	else:
		# 不可见：保持 0，无动画
		offset_transform_position_ratio.x = 0.0

## 检测自身是否与父级（ScrollContainer）当前可视视窗相交。
## 项位置写在 offset_transform_position 里（内容坐标，还没被滚动容器平移），
## 故用 global_position 换算回「相对滚动容器的屏幕局部 y」再比较。
## 项目启用了"鼠标模拟触摸"，Godot ScrollContainer 自带惯性滚动，无需手动处理
func _is_in_viewport() -> bool:
	if not parent_node or not is_instance_valid(parent_node):
		return false
	var sc := parent_node as ScrollContainer
	if not sc or sc.size.y <= 0.0:
		return false
	var y := global_position.y - sc.global_position.y
	return (y + size.y > 0.0) and (y < sc.size.y)

## 重写基类虚函数：返回 MIDI 封面 Texture2D
func _get_cover_texture() -> Texture2D:
	if item_dict.is_empty():
		return null
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return null
	return fs_mgr.get_cover_by_ids(String(item_dict.get("file_hash", "")), String(item_dict.get("id", "")))

## 重写基类虚函数：返回封面文件路径（主线程调用，供异步加载器使用）
func _resolve_cover_path() -> String:
	if item_dict.is_empty():
		return ""
	var fs_mgr := ServiceHub.fs
	if not fs_mgr:
		return ""
	var real := fs_mgr.get_cover_path_by_ids(String(item_dict.get("file_hash", "")), String(item_dict.get("id", "")))
	# 同一 coverHash 的封面内容一致，复用首个解析路径作为缓存键，
	# 同 hash 谱面（不同文件夹各存一份拷贝）共享一份 Texture，避免按路径重复上传
	return fs_mgr.canonicalize_cover_key(real, String(item_dict.get("coverHash", "")))

## 从轻量投影字典初始化显示（DB 返回，无完整 MidiData）
## 新建节点（_has_ready=false）：emit _init_fin 触发 _ready 中的 await 继续
## 复用节点（_has_ready=true）：直接调 _refresh_display 刷新数据
func setup_with_dict(d: Dictionary, index: int, bg:ButtonGroup) -> void:
	item_dict = d
	item_id = String(d.get("id", ""))
	item_type = "sorted_midi"
	item_index = index

	# 初始化按钮（MidiNode 本身即 Button，复用时已初始化，跳过重复初始化）
	if not button:
		button = self
		enable_selected_animation(button, GlobalNodes.sorted_view)
	button.button_group = bg

	if _has_ready:
		# 复用：清理残留 tween + 重置选中状态 + 刷新显示
		# pulse_tween 为 infinite loop，必须 kill 避免持续占用 CPU
		if pulse_tween:
			pulse_tween.kill()
			pulse_tween = null
		if press_tween:
			press_tween.kill()
		offset_transform_scale = Vector2.ONE
		if button:
			button.set_pressed_no_signal(false)
		is_selected = false
		_refresh_display()
	else:
		# 新建：触发 _ready 中的 await 继续
		_init_fin.emit()
