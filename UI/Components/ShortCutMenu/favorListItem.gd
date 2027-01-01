## 收藏夹列表项
## 支持两种交互模式：
## - BROWSE: AlbumView 中点击列表项，跳转到 SortedMidiView 浏览收藏夹内容
## - MANAGE: MidiView 弹窗中点击列表项，切换当前 MIDI 的收藏状态
## 根节点为 Button：提供焦点效果 + 点击主操作（pressed 信号），替代旧 _gui_input 触摸点击判定
extends Button

class_name FavorListItem

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

enum Mode { BROWSE, MANAGE }

## 列表项点击（BROWSE 模式）
signal favor_item_clicked(fav_id: String)
## 当前 MIDI 收藏状态切换（MANAGE 模式）
signal favor_midi_toggled(fav_id: String)
## 收藏夹已重命名（组件已自行落盘，此信号仅作通知）
signal favor_item_renamed(fav_id: String, new_name: String)
## 收藏夹已删除（组件已自行落盘，此信号仅作通知）
signal favor_item_deleted(fav_id: String)

var mode: Mode = Mode.BROWSE
var favorite_id: String = ""
## MANAGE 模式下当前 MIDI 的收藏条目 id（只存 id，不持有 MidiData）
var current_chart_id: String = ""
## 宿主额外缩放系数（宿主自身已完成设计缩放时保持 1）
var design_scale: float = 1.0

@onready var hbox: HBoxContainer = $HBox
@onready var detail: VBoxContainer = $HBox/Detail
@onready var cover: TextureRect = $HBox/Cover
@onready var name_label: Label = $HBox/Detail/Name
@onready var midi_count_label: Label = $HBox/Detail/MidiCount
@onready var name_edit: LineEdit = $HBox/Detail/NameEdit
@onready var action_icon_wrap: Control = $HBox/Cover/ActionIconWrap
@onready var action_icon: TextureRect = $HBox/Cover/ActionIconWrap/ActionIcon
@onready var delete_btn: Button = $HBox/DeleteBtn

# 点击 vs 滚动 判定阈值
# 移动距离超过此值视为滚动（非点击），用于避免滚动收藏夹时误触
const TAP_MOVE_THRESHOLD := 15.0

# 名称完整文本（用于重命名交互）
var _name_full_text: String = ""
# 封面异步加载状态：请求 ID 与在途路径（回调据此校验并丢弃过期结果）
var _cover_item_id: String = ""
var _cover_loading_path: String = ""

# 样式盒按主题缓存（只读共享）；最近一次已应用的视觉状态键
static var _style_cache: Dictionary = {}
var _applied_visual_key: String = ""

# 名称触摸追踪状态：用于区分“点击重命名”与“滚动拖拽”
var _touch_start_pos: Vector2 = Vector2.ZERO
var _touch_pending: bool = false   # 是否有待释放的触摸

func _ready() -> void:
	_apply_design_scale_layout()
	ThemeMGR.register_theme_applier(self)
	apply_theme()

## 设置组件缩放系数（在加入场景树前调用）；按设计尺寸同步压缩内部布局与字号
func set_design_scale(p_scale: float) -> void:
	var next_scale := maxf(p_scale, 0.01)
	if is_equal_approx(design_scale, next_scale):
		return
	design_scale = next_scale
	if is_node_ready():
		_apply_design_scale_layout()

func _apply_design_scale_layout() -> void:
	var s := design_scale
	custom_minimum_size.y = 104.0 * s
	hbox.offset_left = 2.0 * s
	hbox.add_theme_constant_override("separation", maxi(1, roundi(24.0 * s)))
	cover.custom_minimum_size = Vector2(96.0 * s, 96.0 * s)
	cover.set("corner_radius", 4.0 * s)
	detail.custom_minimum_size.x = 120.0 * s
	detail.add_theme_constant_override("separation", maxi(1, roundi(6.0 * s)))
	name_edit.custom_minimum_size.y = 44.0 * s
	name_label.custom_minimum_size.y = 44.0 * s
	midi_count_label.custom_minimum_size.y = 30.0 * s
	delete_btn.custom_minimum_size = Vector2(44.0 * s, 44.0 * s)
	delete_btn.offset_transform_position = Vector2(-10.0 * s, 0.0)
	action_icon_wrap.custom_minimum_size = Vector2(40.0 * s, 40.0 * s)
	action_icon_wrap.offset_left = -50.0 * s
	action_icon_wrap.offset_top = -50.0 * s
	GlassStyle.apply_font(name_label, "medium", maxi(1, roundi(20.0 * s)))
	GlassStyle.apply_font(name_edit, "medium", maxi(1, roundi(18.0 * s)))
	GlassStyle.apply_font(midi_count_label, "regular", maxi(1, roundi(14.0 * s)))

## 按主题生成并缓存四种状态的样式盒，避免反复修改场景共享样式资源
static func _theme_styleboxes(light: bool, accent: Color) -> Dictionary:
	var key := "%s:%s" % [light, accent.to_html()]
	if _style_cache.has(key):
		return _style_cache[key]
	var bg_normal := Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.06)
	var bg_hover := Color(1, 1, 1, 0.58) if light else Color(1, 1, 1, 0.11)
	var bg_pressed := Color(accent.r, accent.g, accent.b, 0.18 if light else 0.22)
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var bg_map := {"normal": bg_normal, "hover": bg_hover, "pressed": bg_pressed, "focus": bg_hover}
	var border_map := {"normal": border, "hover": accent, "pressed": accent, "focus": accent}
	var styles := {}
	for state in bg_map:
		var sb := StyleBoxFlat.new()
		sb.bg_color = bg_map[state]
		sb.border_color = border_map[state]
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(4)
		if state == "focus":
			sb.draw_center = false
		styles[state] = sb
	_style_cache[key] = styles
	return styles

## 应用主题色：根按钮四态随主题改色（原本写死的深色在浅色模式下会残留）
## normal 用 surface_low：ShortCutMenu 面板是 surface_high、MidiFavorPanel 面板是 surface，
## 只有 surface_low 能同时与其拉开层次；边框用 border 增强轮廓。
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var visual_key := "%s|%s" % [light, accent.to_html()]
	if visual_key == _applied_visual_key:
		return
	_applied_visual_key = visual_key
	var styles := _theme_styleboxes(light, accent)
	for state in styles:
		add_theme_stylebox_override(state, styles[state])
	var name_color := GlassStyle.text_primary()
	var count_color := GlassStyle.text_dim()
	name_label.add_theme_color_override("font_color", name_color)
	midi_count_label.add_theme_color_override("font_color", count_color)

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)
	if not _cover_item_id.is_empty():
		CoverLoader.cancel(_cover_item_id)

## 点击名称区域：进入重命名模式
## 仅在"按下后未发生明显移动"时才判定为点击，避免滚动误触
## name Label 设为 MOUSE_FILTER_STOP，事件被其消费后不再冒泡到根 Button，
## 因此点击名称只会进入重命名，不会同时触发列表项主操作
func _on_name_label_gui_input(event: InputEvent) -> void:
	if not (event is InputEventScreenTouch):
		return
	if event.pressed:
		_touch_start_pos = event.position
		_touch_pending = true
	elif _touch_pending:
		_touch_pending = false
		if _is_tap(event.position):
			_enter_rename_mode()


## 判定触摸释放是否构成有效点击（移动距离小于阈值）
func _is_tap(release_pos: Vector2) -> bool:
	return release_pos.distance_to(_touch_start_pos) <= TAP_MOVE_THRESHOLD


# ========== 键盘快捷键（根节点聚焦时） ==========

## 聚焦到列表项时拦截按键：
## - Del / Backspace → 触发删除按钮（_on_delete_pressed）
## - F2 / R → 触发重命名（_enter_rename_mode）
## 说明：定义 _gui_input 不会覆盖 Button 原生处理（_call_gui_input 中 GDVIRTUAL 调用后
## 仍会调原生 gui_input），仅对拦截的按键 accept_event()，其余事件继续传给原生逻辑（点击照常触发 pressed）
func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	if not event.pressed or event.echo:
		return
	# 重命名编辑中不响应（name_edit 已 grab_focus，按键走 LineEdit；此守卫兜底）
	if name_edit.visible:
		return
	match event.keycode:
		KEY_DELETE, KEY_BACKSPACE:
			_on_delete_pressed()
			accept_event()
		KEY_F2, KEY_R:
			_enter_rename_mode()
			accept_event()


## 初始化列表项
func setup(fav: FavoriteListData, p_mode: Mode, p_chart_id: String = "") -> void:
	favorite_id = fav.id
	mode = p_mode
	current_chart_id = p_chart_id
	# 需要等节点准备好
	if not is_node_ready():
		await ready
	_name_full_text = fav.name
	name_label.set_scroll_text(fav.name)
	I18n.set_text(midi_count_label, "%d midis", [fav.midi_ids.size()])
	# 封面：最近添加的 midi（midi_ids 末尾）
	_load_cover(fav)
	# 模式切换
	_apply_mode()


func _load_cover(fav: FavoriteListData) -> void:
	# 空收藏夹保留场景里的占位纹理
	if fav.midi_ids.is_empty():
		return
	# 封面路径走磁盘索引反查（与 FavoriteManager._validate_favorites 一致）：
	# 不依赖 DataMGR/ChartDB 水合出 MidiData，谱面未加载 / DB 不可用时仍能取到封面；
	# 未命中时 _cover_path_from_chart 内部已回退默认封面，避免直接置 null 导致空白。
	var fs := ServiceHub.fs
	var key: String = fav.midi_ids.back()
	var path: String = fs.get_cover_path_by_ids(key, key)
	_cover_item_id = "favor_item_%d" % get_instance_id()
	_cover_loading_path = path
	CoverLoader.request_load(_cover_item_id, path, _on_cover_loaded)


## 封面异步加载回调：缓存命中 / 后台线程读盘结束后在主线程应用
func _on_cover_loaded(path: String, texture: Texture2D, _version: int) -> void:
	if not is_instance_valid(self) or path != _cover_loading_path:
		return
	_cover_loading_path = ""
	if texture != null:
		cover.texture = texture
		return
	# 读盘/解码失败：回退默认封面
	var fs := ServiceHub.fs
	if fs != null:
		cover.texture = fs.load_cover_with_cache(FileSystemManager.DEFAULT_COVER_PATH)
	else:
		GLogger.error("FileSystemManager 缺失，无法加载默认封面", "FavorListItem")

func _apply_mode() -> void:
	var show_action := (mode == Mode.MANAGE) and not current_chart_id.is_empty()
	# 切换 Wrap 可见性即可控制图标整体显隐（含黑色背景），ActionIcon 默认可见
	action_icon_wrap.visible = show_action
	if show_action:
		var in_fav := ServiceHub.favorite.is_id_in_favorite(favorite_id, current_chart_id)
		action_icon.texture.region = (Rect2(240, 80, 80, 80) if in_fav else Rect2(160, 80, 80, 80))


# ========== 文字滚动动画 ==========

## 重命名时文本不滚动（由脚本自动滚动，此处仅保持左对齐约定）
## 视觉规范：名称始终左对齐（与协作者微调一致）


# ========== 重命名交互 ==========

func _enter_rename_mode() -> void:
	name_edit.text = _name_full_text
	name_label.visible = false
	name_edit.visible = true
	name_edit.grab_focus()
	name_edit.select_all()


func _on_rename_submitted(_new_name: String) -> void:
	_confirm_rename()


func _on_rename_focus_exited() -> void:
	_confirm_rename()


## 收尾重命名中标记：grab_focus 会触发 name_edit 的 focus_exited 重入 _confirm_rename，此守卫防止重复处理
var _finalizing_rename: bool = false

func _confirm_rename() -> void:
	if not name_edit.visible:
		return
	if _finalizing_rename:
		return
	_finalizing_rename = true
	var new_name := name_edit.text.strip_edges()
	# 先转移焦点回列表项根 Button 再隐藏 name_edit：
	# 隐藏持有焦点的控件会让引擎释放焦点（viewport 对不可见焦点项 release_focus）；
	# 且列表重建时 _refresh_favor_list 依赖该项的焦点状态来定位并恢复焦点
	grab_focus()
	# grab_focus 使 name_edit 同步触发 focus_exited → _on_rename_focus_exited → _confirm_rename，由上述守卫拦截
	name_edit.visible = false
	name_label.visible = true
	if not new_name.is_empty() and new_name != _name_full_text:
		# 组件自行落盘：改名在每一个复用点的行为都一致，交给宿主转发就会漏连
		# （收藏选择页漏过一次，表现为「能进编辑框但改不动」）
		_name_full_text = new_name
		name_label.set_scroll_text(new_name)
		if ServiceHub.favorite != null:
			ServiceHub.favorite.rename_favorite(favorite_id, new_name)
		favor_item_renamed.emit(favorite_id, new_name)
	else:
		# 恢复显示并重启滚动（标签实际文本存于 TextScrollHelper，引擎 text 恒为空，取绑定时的值）
		name_label.set_scroll_text(_name_full_text)
	_finalizing_rename = false


# ========== 删除交互 ==========

## 删除是破坏性操作，走确认弹窗；确认与落盘同样由组件负责，理由同 _confirm_rename
func _on_delete_pressed() -> void:
	var mgr := ServiceHub.favorite
	var popup := PopupWindow.instance
	if popup != null:
		var fav := mgr.get_favorite(favorite_id) if mgr != null else null
		var fav_name := fav.name if fav else ""
		if not await popup.show_message("确定要删除收藏夹 \"%s\" 吗？", true, [], false, "", [fav_name]):
			return
		# 确认期间列表可能已被重建（收藏夹变化会触发宿主刷新），自身已出树就别再删
		if not is_instance_valid(self) or not is_inside_tree():
			return
	if mgr != null:
		mgr.delete_favorite(favorite_id)
	favor_item_deleted.emit(favorite_id)


# ========== 主操作（根 Button pressed） ==========

## 点击列表项主体触发主操作（替换旧 _gui_input 触摸点击判定）
## DeleteBtn 是独立 Button（MOUSE_FILTER_STOP），其自身 pressed 已连接 _on_delete_pressed，
## 触摸事件在 DeleteBtn 处被消费，不会冒泡到根 Button，故无需再拦截删除按钮触摸
func _on_favor_list_item_pressed() -> void:
	# 重命名编辑中不响应点击（name_edit 为 LineEdit 会消费事件，此守卫兜底）
	if name_edit.visible:
		return
	if mode == Mode.BROWSE:
		favor_item_clicked.emit(favorite_id)
	else:
		favor_midi_toggled.emit(favorite_id)
