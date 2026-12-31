## 待操作列表的单行（纯文字 + 右侧移除按钮）。池化复用，只按 row_index 取当前项。
extends Button

signal remove_requested(item: Dictionary)

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

var item: Dictionary = {}
var _has_ready := false


func _ready() -> void:
	_has_ready = true
	%Name.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%RemoveBtn.icon = StoreIconsLib.close()
	%RemoveBtn.pressed.connect(func() -> void: remove_requested.emit(item))
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not item.is_empty():
		_apply()


func setup(p_item: Dictionary) -> void:
	item = p_item
	if _has_ready:
		_apply()


func _apply() -> void:
	var title := str(item.get("title", ""))
	%Name.set_scroll_text(title if not title.is_empty() else I18n.t("未命名"))


## 语言切换：刷新标题缺省占位文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or item.is_empty():
		return
	_apply()


func apply_theme() -> void:
	if not _has_ready:
		return
	custom_minimum_size.y = 40.0
	%Name.offset_left = 12.0
	%Name.offset_top = 3.0
	%Name.offset_right = -48.0
	%Name.offset_bottom = -3.0
	var remove_btn := %RemoveBtn as Button
	remove_btn.custom_minimum_size = Vector2(36.0, 36.0)
	remove_btn.add_theme_constant_override("icon_max_width", 18)
	%RemoveBtn.icon = StoreIconsLib.close()
	GlassStyle.apply_font(%Name, "medium", 18)


func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)
