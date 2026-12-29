extends TextureButton

## 点击呼出角色详情时触发（携角色 key）
signal chara_activated(chara_key: String)

## 按住放大倍率
const PRESS_SCALE := Vector2.ONE * 1.01
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

@onready var name_label: Label = $Name
@onready var info_label: Label = $Name/Info

var _chara_key: String = ""
var _chara_data: Dictionary = {}
var _press_tween: Tween = null
var _is_pressing: bool = false


func _ready() -> void:
	# 角色名与解锁方式为业务数据，关闭自动翻译原样显示
	name_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	info_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)


## 语言切换：内置角色标签按当前语言刷新
func _on_language_changed(_language_index: int) -> void:
	if not _chara_data.is_empty() and is_inside_tree():
		_apply_info_text()


func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_text("violet")
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.60) if light else Color(0.031, 0.035, 0.051, 0.58)
	sb.border_color = Color(accent.r, accent.g, accent.b, 0.45 if light else 0.55)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)
	sb.shadow_size = 8
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	name_label.add_theme_stylebox_override("normal", sb)
	GlassStyle.apply_font(name_label, "title", 28)
	name_label.add_theme_color_override("font_color",
		GlassStyle.display_text_color() if light else GlassStyle.text_primary())
	GlassStyle.apply_font(info_label, "medium", 17)
	info_label.add_theme_color_override("font_color",
		Color(0.12, 0.13, 0.16, 0.72) if light else Color(1, 1, 1, 0.74))

## 由 CharaView 构建列表时调用：填充角色图、姓名与解锁方式
func setup_chara(chara_key: String, data: Dictionary) -> void:
	_chara_key = chara_key
	_chara_data = data
	name_label.text = str(data.get("name", chara_key.replace(ServiceHub.chara.BUILTIN_SUFFIX, "")))
	_apply_info_text()
	var tex := ServiceHub.chara.get_portrait(chara_key, 0)
	if tex:
		texture_normal = tex

## 解锁方式：内置角色显示本地化固定文字，用户角色显示解锁条件数据
func _apply_info_text() -> void:
	if _chara_data.get("is_builtin", false):
		info_label.text = I18n.t("内置角色")
	else:
		info_label.text = str(_chara_data.get("unlock_condition", str(_chara_data.get("author", ""))))


func _on_button_down() -> void:
	_is_pressing = true
	_press_scale(true)


func _on_button_up() -> void:
	_is_pressing = false
	_press_scale(false)


func _notification(what: int) -> void:
	if what == NOTIFICATION_SCROLL_BEGIN or what == NOTIFICATION_DRAG_BEGIN:
		if _is_pressing or (_press_tween and _press_tween.is_valid()):
			_is_pressing = false
			_reset_press_scale()
	elif what == NOTIFICATION_VISIBILITY_CHANGED:
		if not is_visible_in_tree() and (_is_pressing or (_press_tween and _press_tween.is_valid())):
			_is_pressing = false
			_reset_press_scale()
	elif what == NOTIFICATION_EXIT_TREE:
		if _press_tween and _press_tween.is_valid():
			_press_tween.kill()
		_press_tween = null
		_is_pressing = false
		offset_transform_scale = Vector2.ONE

func _reset_press_scale() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		if _press_tween and _press_tween.is_valid():
			_press_tween.kill()
		_press_tween = null
		offset_transform_scale = Vector2.ONE
		return
	_press_scale(false)


func _on_pressed() -> void:
	if _chara_key.is_empty():
		return
	chara_activated.emit(_chara_key)


## 按住放大/松手恢复缩放动画
func _press_scale(is_pressed_: bool) -> void:
	if _press_tween and _press_tween.is_valid():
		_press_tween.kill()
	offset_transform_enabled = true
	_press_tween = create_tween()
	_press_tween.set_trans(Tween.TRANS_CUBIC)
	_press_tween.set_ease(Tween.EASE_OUT)
	_press_tween.tween_property(self, "offset_transform_scale", PRESS_SCALE if is_pressed_ else Vector2.ONE, 0.15)
