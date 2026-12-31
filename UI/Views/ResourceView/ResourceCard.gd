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
	%Title.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Sub.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Meta.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	button_down.connect(func() -> void: _press_pos = get_global_mouse_position())
	pressed.connect(_on_pressed)
	%SelectedMark.texture = StoreIconsLib.check()
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not item.is_empty():
		_apply(false)


## 语言切换：刷新滚动标签中的已翻译文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or item.is_empty():
		return
	_apply_texts()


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
	_apply_texts()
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


## 写入已翻译的名称 / 副标题 / 元信息与角标（数据参数在 ResourceView 侧按当前语言生成）
func _apply_texts() -> void:
	var title := str(item.get("title", ""))
	%Title.set_scroll_text(title if not title.is_empty() else I18n.t("未命名"))
	%Sub.set_scroll_text(str(item.get("subtitle", "")))
	%Meta.set_scroll_text(str(item.get("meta", "")))
	%Badge.text = str(item.get("badge", ""))
	%Badge.visible = not %Badge.text.is_empty()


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
	if not _has_ready:
		return
	var is_light := GlassStyle.is_light()
	%Placeholder.modulate = ThemeMGR.get_color("text_secondary") if is_light else ThemeMGR.get_color("text_dim")
	%Placeholder.modulate.a = 0.5

	GlassStyle.apply_font(%Title, "medium", 22)
	GlassStyle.apply_font(%Sub, "regular", 16)
	GlassStyle.apply_font(%Meta, "regular", 14)
	GlassStyle.apply_font(%Badge, "label", 14)
	_apply_layout()
	_apply_selected()


## 设置卡片尺寸与内部间距
func _apply_layout() -> void:
	custom_minimum_size = Vector2(600.0, 120.0)
	var hbox := get_node("HBox") as HBoxContainer
	hbox.offset_left = 12.0
	hbox.offset_top = 12.0
	hbox.offset_right = -12.0
	hbox.offset_bottom = -12.0
	hbox.add_theme_constant_override("separation", 12)
	var cover_wrap := %CoverWrap as Control
	cover_wrap.custom_minimum_size = Vector2(96.0, 96.0)
	var placeholder := %Placeholder as Control
	placeholder.custom_minimum_size = Vector2(42.0, 42.0)
	placeholder.offset_left = -21.0
	placeholder.offset_top = -21.0
	placeholder.offset_right = 21.0
	placeholder.offset_bottom = 21.0
	var info := hbox.get_node("Info") as VBoxContainer
	info.add_theme_constant_override("separation", 2)
	var right := hbox.get_node("Right") as VBoxContainer
	right.custom_minimum_size.x = 88.0
	right.add_theme_constant_override("separation", 6)
	(%SelectedMark as Control).custom_minimum_size = Vector2(24.0, 24.0)


func _exit_tree() -> void:
	CoverLoader.cancel("resource_card_%d" % get_instance_id())
	ThemeMGR.unregister_theme_applier(self)
