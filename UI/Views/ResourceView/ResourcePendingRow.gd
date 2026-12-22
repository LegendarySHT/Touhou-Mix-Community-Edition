## 待操作列表的单行（纯文字 + 右侧移除按钮）。池化复用，只按 row_index 取当前项。
extends Button

signal remove_requested(item: Dictionary)

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

var item: Dictionary = {}
var _has_ready := false


func _ready() -> void:
	_has_ready = true
	%RemoveBtn.icon = StoreIconsLib.close()
	%RemoveBtn.pressed.connect(func() -> void: remove_requested.emit(item))
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if not item.is_empty():
		_apply()


func setup(p_item: Dictionary) -> void:
	item = p_item
	if _has_ready:
		_apply()


func _apply() -> void:
	%Name.set_scroll_text(str(item.get("title", "未命名")))


func apply_theme() -> void:
	if not _has_ready or not ThemeMGR:
		return
	var f: float = GlassStyle.ui_scale()
	custom_minimum_size.y = roundf(40.0 * f)
	%Name.offset_left = roundf(12.0 * f)
	%Name.offset_top = roundf(3.0 * f)
	%Name.offset_right = -roundf(48.0 * f)
	%Name.offset_bottom = -roundf(3.0 * f)
	var remove_btn := %RemoveBtn as Button
	remove_btn.set_meta(&"ui_scale_touch_target_skip", true)
	remove_btn.custom_minimum_size = Vector2(36.0, 36.0) * f
	remove_btn.add_theme_constant_override("icon_max_width", int(round(18.0 * f)))
	%RemoveBtn.icon = StoreIconsLib.close()
	GlassStyle.apply_font(%Name, "medium", 18)
	if %Name.has_method("set_locked_color"):
		%Name.call("set_locked_color", GlassStyle.text_primary())
	%RemoveBtn.add_theme_color_override("icon_normal_color", GlassStyle.text_secondary())
	%RemoveBtn.add_theme_color_override("icon_hover_color", GlassStyle.accent_text("pink"))
	%RemoveBtn.add_theme_color_override("icon_pressed_color", GlassStyle.accent_text("pink"))

	add_theme_stylebox_override("normal", _row_box("normal"))
	add_theme_stylebox_override("hover", _row_box("hover"))
	add_theme_stylebox_override("pressed", _row_box("pressed"))
	add_theme_stylebox_override("focus", _row_box("focus"))
	%RemoveBtn.add_theme_stylebox_override("normal", _remove_box("normal"))
	%RemoveBtn.add_theme_stylebox_override("hover", _remove_box("hover"))
	%RemoveBtn.add_theme_stylebox_override("pressed", _remove_box("pressed"))


## 待操作行底：常态透明，悬浮/按下给淡玻璃与主题强调色
func _row_box(state: String) -> StyleBoxFlat:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var sb := StyleBoxFlat.new()
	sb.set_corner_radius_all(4)
	if state == "hover":
		sb.bg_color = Color(accent.r, accent.g, accent.b, 0.14 if light else 0.18)
		sb.border_color = Color(accent.r, accent.g, accent.b, 0.45)
		sb.set_border_width_all(1)
	elif state == "pressed":
		sb.bg_color = Color(accent.r, accent.g, accent.b, 0.22 if light else 0.26)
		sb.border_color = Color(accent.r, accent.g, accent.b, 0.70)
		sb.set_border_width_all(1)
	elif state == "focus":
		sb.bg_color = Color(0, 0, 0, 0)
		sb.border_color = Color(accent.r, accent.g, accent.b, 0.85)
		sb.set_border_width_all(2)
	else:
		sb.bg_color = Color(0, 0, 0, 0)
	return sb


## 行内移除按钮：透明底，悬浮时淡粉强调
func _remove_box(state: String) -> StyleBoxFlat:
	var pink := GlassStyle.accent_fill("pink")
	var sb := StyleBoxFlat.new()
	sb.set_corner_radius_all(4)
	if state == "hover" or state == "pressed":
		sb.bg_color = Color(pink.r, pink.g, pink.b, 0.18 if state == "hover" else 0.28)
		sb.border_color = Color(pink.r, pink.g, pink.b, 0.55)
		sb.set_border_width_all(1)
	else:
		sb.bg_color = Color(0, 0, 0, 0)
	return sb


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
