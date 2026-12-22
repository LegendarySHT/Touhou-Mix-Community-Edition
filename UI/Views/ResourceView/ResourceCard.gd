## 资源管理页的小卡片：左侧封面/预览，中间名称/副标题/元信息，右侧状态角标。
##
## 与商店卡片不同，这里不展开详情：歌曲页点击 = 加入/移出待操作列表；
## 资源页点击 = 交给 ResourceView 弹确认框删除。
extends Button

signal clicked(item: Dictionary)

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

const CardVisualKind := {
	"song": "song",
	"skin": "skin",
	"effect": "effect",
	"soundfont": "soundfont",
	"background": "background",
}

var item: Dictionary = {}
var _selected := false
var _has_ready := false
var _cover_version := 0
var _press_pos := Vector2.INF


func _ready() -> void:
	_has_ready = true
	button_down.connect(func() -> void: _press_pos = get_global_mouse_position())
	pressed.connect(_on_pressed)
	%SelectedMark.texture = StoreIconsLib.check()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if not item.is_empty():
		_apply(false)


func setup(p_item: Dictionary, selected: bool = false, animate_in: bool = false) -> void:
	item = p_item
	_selected = selected
	if not _has_ready:
		return
	_apply(animate_in)


func set_selected(on: bool) -> void:
	_selected = on
	if _has_ready:
		_apply_selected()


func _apply(animate_in: bool) -> void:
	if item.is_empty():
		return
	%Title.set_scroll_text(str(item.get("title", "未命名")))
	%Sub.set_scroll_text(str(item.get("subtitle", "")))
	%Meta.set_scroll_text(str(item.get("meta", "")))
	%Badge.text = str(item.get("badge", ""))
	%Badge.visible = not %Badge.text.is_empty()
	_apply_selected()
	_load_cover()
	if animate_in:
		modulate.a = 0.0
		var tw := AniMGR.create_managed_tween(self, "resource_card_in_%d" % get_instance_id())
		if tw:
			tw.tween_property(self, "modulate:a", 1.0, 0.2) \
				.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	else:
		modulate.a = 1.0


func set_cover_path(path: String) -> void:
	if str(item.get("cover_path", "")) == path:
		return
	item["cover_path"] = path
	if _has_ready:
		_load_cover()


func _apply_selected() -> void:
	%SelectedBorder.visible = _selected
	%SelectedMark.visible = _selected
	%SelectedMark.modulate = GlassStyle.accent_text("violet")


func _load_cover() -> void:
	_cover_version += 1
	var version := _cover_version
	var is_skin := str(item.get("kind", "")) == "skin"
	%NotePreview.visible = is_skin
	%Cover.visible = not is_skin
	if is_skin:
		%Cover.texture = null
		%Placeholder.visible = false
		%NotePreview.call("setup", item)
		return
	%NotePreview.call("clear")
	%Cover.texture = null
	%Placeholder.visible = true
	%Placeholder.texture = _placeholder_icon(str(item.get("kind", "")))

	var local_tex = item.get("cover_tex")
	if local_tex is Texture2D:
		%Cover.texture = local_tex
		%Placeholder.visible = false
		return

	var cover_path := str(item.get("cover_path", ""))
	if cover_path.is_empty():
		return
	if cover_path.begins_with("res://"):
		if ResourceLoader.exists(cover_path):
			var builtin_tex := load(cover_path) as Texture2D
			if builtin_tex and version == _cover_version:
				%Cover.texture = builtin_tex
				%Placeholder.visible = false
		return
	var item_id := "resource_card_%d" % get_instance_id()
	CoverLoader.request_load(item_id, cover_path, func(_path: String, tex: Texture2D, _v: int) -> void:
		if not is_instance_valid(self) or version != _cover_version:
			return
		if tex:
			%Cover.texture = tex
			%Placeholder.visible = false
	)


func _placeholder_icon(kind: String) -> Texture2D:
	match CardVisualKind.get(kind, ""):
		"skin": return StoreIconsLib.skin()
		"effect": return StoreIconsLib.effect()
		"soundfont": return StoreIconsLib.soundfont()
		"background": return StoreIconsLib.atlas(3, 240, 0)
		_: return StoreIconsLib.song()


func _on_pressed() -> void:
	var dragging := _press_pos != Vector2.INF \
		and get_global_mouse_position().distance_to(_press_pos) > 12.0
	_press_pos = Vector2.INF
	if dragging or item.is_empty():
		return
	clicked.emit(item)


func apply_theme() -> void:
	if not _has_ready or not ThemeMGR:
		return
	var is_light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent_text := GlassStyle.accent_text("violet")
	%Placeholder.modulate = ThemeMGR.get_color("text_secondary") if is_light else ThemeMGR.get_color("text_dim")
	%Placeholder.modulate.a = 0.5

	GlassStyle.apply_font(%Title, "medium", 22)
	GlassStyle.apply_font(%Sub, "regular", 16)
	GlassStyle.apply_font(%Meta, "regular", 14)
	GlassStyle.apply_font(%Badge, "label", 14)
	if %Title.has_method("set_locked_color"):
		%Title.call("set_locked_color", primary)
	if %Sub.has_method("set_locked_color"):
		%Sub.call("set_locked_color", secondary)
	if %Meta.has_method("set_locked_color"):
		%Meta.call("set_locked_color", GlassStyle.text_dim())

	add_theme_stylebox_override("normal", _glass_card_box("normal"))
	add_theme_stylebox_override("hover", _glass_card_box("hover"))
	add_theme_stylebox_override("pressed", _glass_card_box("pressed"))
	add_theme_stylebox_override("hover_pressed", _glass_card_box("pressed"))
	add_theme_stylebox_override("focus", _glass_card_box("focus"))
	add_theme_stylebox_override("disabled", _glass_card_box("disabled"))
	%SelectedBorder.add_theme_stylebox_override("panel", _selected_border_box())
	%CoverWrap.add_theme_stylebox_override("panel", _cover_box())

	var accent := GlassStyle.accent_fill("violet")
	var badge_sb := StyleBoxFlat.new()
	badge_sb.bg_color = Color(accent.r, accent.g, accent.b, 0.18 if is_light else 0.22)
	badge_sb.border_color = Color(accent.r, accent.g, accent.b, 0.55)
	badge_sb.set_border_width_all(1)
	badge_sb.set_corner_radius_all(4)
	var f: float = GlassStyle.ui_scale()
	badge_sb.content_margin_left = roundf(10.0 * f)
	badge_sb.content_margin_right = roundf(10.0 * f)
	badge_sb.content_margin_top = roundf(3.0 * f)
	badge_sb.content_margin_bottom = roundf(3.0 * f)
	%Badge.add_theme_stylebox_override("normal", badge_sb)
	%Badge.add_theme_color_override("font_color", accent_text)
	_apply_ui_scale_layout(f)
	_apply_selected()


## 卡片尺寸与内部间距随 UI 缩放等比放大，避免字号增大后文字溢出卡片
func _apply_ui_scale_layout(f: float) -> void:
	custom_minimum_size = Vector2(roundf(600.0 * f), roundf(120.0 * f))
	var hbox := get_node_or_null("HBox") as HBoxContainer
	if hbox != null:
		hbox.offset_left = roundf(12.0 * f)
		hbox.offset_top = roundf(12.0 * f)
		hbox.offset_right = -roundf(12.0 * f)
		hbox.offset_bottom = -roundf(12.0 * f)
		hbox.add_theme_constant_override("separation", int(round(12.0 * f)))
	var cover_wrap := %CoverWrap as Control
	cover_wrap.custom_minimum_size = Vector2(96.0, 96.0) * f
	var placeholder := %Placeholder as Control
	placeholder.custom_minimum_size = Vector2(42.0, 42.0) * f
	placeholder.offset_left = -roundf(21.0 * f)
	placeholder.offset_top = -roundf(21.0 * f)
	placeholder.offset_right = roundf(21.0 * f)
	placeholder.offset_bottom = roundf(21.0 * f)
	var info := hbox.get_node_or_null("Info") as VBoxContainer
	if info != null:
		info.add_theme_constant_override("separation", int(round(2.0 * f)))
	var right := hbox.get_node_or_null("Right") as VBoxContainer
	if right != null:
		right.custom_minimum_size.x = roundf(88.0 * f)
		right.add_theme_constant_override("separation", int(round(6.0 * f)))
	(%SelectedMark as Control).custom_minimum_size = Vector2(24.0, 24.0) * f


## 卡片毛玻璃底：不同交互状态切换填充/描边亮度
func _glass_card_box(state: String) -> StyleBoxFlat:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var fill := Color(1, 1, 1, 0.52) if light else Color(0.031, 0.035, 0.051, 0.48)
	var border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	var shadow := Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.30)
	var border_width := 1
	match state:
		"hover":
			fill = Color(1, 1, 1, 0.64) if light else Color(0.031, 0.035, 0.051, 0.56)
			border = Color(accent.r, accent.g, accent.b, 0.55)
		"pressed":
			fill = Color(accent.r, accent.g, accent.b, 0.22 if light else 0.28)
			border = Color(accent.r, accent.g, accent.b, 0.80)
		"focus":
			fill = Color(0, 0, 0, 0)
			border = Color(accent.r, accent.g, accent.b, 0.90)
			border_width = 2
			shadow = Color(0, 0, 0, 0)
		"disabled":
			fill = Color(0.5, 0.5, 0.55, 0.10)
			border = Color(0.5, 0.5, 0.55, 0.16)
			shadow = Color(0, 0, 0, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(4)
	sb.shadow_color = shadow
	sb.shadow_size = 10 if state == "normal" else 0
	return sb


func _selected_border_box() -> StyleBoxFlat:
	var accent := GlassStyle.accent_fill("violet")
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.border_color = Color(accent.r, accent.g, accent.b, 0.95)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(accent.r, accent.g, accent.b, 0.30)
	sb.shadow_size = 10
	return sb


func _cover_box() -> StyleBoxFlat:
	var light := GlassStyle.is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.30) if light else Color(0, 0, 0, 0.25)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	return sb


func _exit_tree() -> void:
	CoverLoader.cancel("resource_card_%d" % get_instance_id())
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
