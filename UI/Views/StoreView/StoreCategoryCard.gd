## 商店分类卡片（皮肤 / 特效 / 音源）：左侧大图预览 + 右侧标题/简介 + 单个下载按钮。
##
## 与歌曲卡片的差异只有内容字段与默认状态：分类资源当前没有远端下发接口，
## 列表来自本地资源索引（已安装），按钮呈「已安装」状态；详情弹窗结构完全复用。
class_name StoreCategoryCard
extends Button

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

signal detail_requested(item: Dictionary, source_rect: Rect2)
signal download_requested(item: Dictionary)

## 本卡片“已安装”状态（分类资源专用，与 ResourceManager.DownloadState 不冲突）
const STATE_INSTALLED := 100

var item: Dictionary = {}

var _has_ready := false
var _cover_version := 0
var _press_pos := Vector2.INF

func _ready() -> void:
	_has_ready = true
	# Title/Meta 为滚动标签、Desc 直接赋 I18n 译文：关闭引擎自动翻译避免二次翻译
	%Title.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Meta.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Desc.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_apply_fonts()

	button_down.connect(func() -> void: _press_pos = get_global_mouse_position())
	pressed.connect(_on_pressed)
	%DownloadBtn.pressed.connect(_on_download_pressed)

	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not item.is_empty():
		_apply_item(false)


## 语言切换：刷新格式化后的元信息（完整词条由引擎自动翻译）
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	if item.is_empty():
		return
	_apply_item(false, false)


func set_item(p_item: Dictionary, animate_in: bool = false) -> void:
	item = p_item
	if not _has_ready:
		return
	_apply_item(animate_in)


func refresh_download_state() -> void:
	if item.is_empty() or not _has_ready:
		return
	_apply_state()


func _apply_item(animate_in: bool, reload_cover: bool = true) -> void:
	if item.is_empty():
		return
	var kind := str(item.get("kind", ""))
	%Type.text = str(item.get("type_label", _type_label_text(kind)))
	var title_text := str(item.get("title", ""))
	%Title.set_scroll_text(title_text if not title_text.is_empty() else I18n.t("未命名"))
	%Desc.text = _localized_desc(kind)
	var meta := _localized_author()
	var size_text := _localized_size_text()
	if not size_text.is_empty():
		meta = I18n.fmt("%s · %s", [meta, size_text]) if not meta.is_empty() else size_text
	%Meta.set_scroll_text(meta)
	%KindChip.text = "内置" if bool(item.get("is_builtin", false)) else "本地"
	%KindChip.visible = true

	if reload_cover:
		_load_cover(kind)
	_apply_state()

	if animate_in:
		modulate.a = 0.0
		var tw := AniMGR.create_managed_tween(self, "store_card_in_%d" % get_instance_id())
		if tw:
			tw.tween_property(self, "modulate:a", 1.0, 0.24) \
				.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	else:
		modulate.a = 1.0


## 简介按当前语言重建：带原始 key/参数的条目优先，其次数据原文，最后按类型给默认文案
func _localized_desc(kind: String) -> String:
	var desc_key := str(item.get("desc_key", ""))
	if not desc_key.is_empty():
		var args: Array = item.get("desc_args", []).duplicate()
		var roles_key: Variant = item.get("desc_role_keys", null)
		if roles_key is Array:
			var role_keys: Array = roles_key
			var roles: Array[String] = []
			for role_key in role_keys:
				roles.append(I18n.t(str(role_key)))
			args = [" / ".join(roles) if not roles.is_empty() else I18n.t("未声明角色"), args[0], args[1]]
		return I18n.fmt(desc_key, args)
	var desc := str(item.get("desc", ""))
	return desc if not desc.is_empty() else I18n.t(_default_desc(kind))


## 来源按当前语言重建：author_key 为词条 key，否则按数据原文展示
func _localized_author() -> String:
	var author_key := str(item.get("author_key", ""))
	if not author_key.is_empty():
		return I18n.t(author_key)
	return str(item.get("author", ""))


## 尺寸摘要按当前语言重建：带模板 key 的停用旧字段，直接格式化
func _localized_size_text() -> String:
	var size_key := str(item.get("size_text_key", ""))
	if not size_key.is_empty():
		return I18n.fmt(size_key, item.get("size_text_args", []))
	return str(item.get("size_text", ""))


func _type_label_text(kind: String) -> String:
	match kind:
		"skin": return "音符皮肤"
		"effect": return "判定特效"
		"soundfont": return "音源库"
	return "商店资源"


func _default_desc(kind: String) -> String:
	match kind:
		"skin": return "替换演奏界面的音符、长条与判定光效外观。"
		"effect": return "替换 Perfect / Great / Good / Bad 的粒子表现。"
		"soundfont": return "演奏与播放时使用的音源库（.sf2）。"
	return "商店资源。"


func _load_cover(kind: String) -> void:
	_cover_version += 1
	%Cover.texture = null
	%Placeholder.visible = true
	%Placeholder.texture = _placeholder_icon(kind)
	%Placeholder.modulate = ThemeMGR.get_color("text_dim")
	%Placeholder.modulate.a = 0.55

	var local_tex = item.get("cover_tex")
	if local_tex is Texture2D:
		%Cover.texture = local_tex
		%Placeholder.visible = false


func _placeholder_icon(kind: String) -> Texture2D:
	match kind:
		"skin": return StoreIconsLib.skin()
		"effect": return StoreIconsLib.effect()
		"soundfont": return StoreIconsLib.soundfont()
	return StoreIconsLib.download_cloud()


func _apply_state() -> void:
	var state := int(item.get("state", STATE_INSTALLED))
	var variant := &"StoreCategoryDownloadButtonDone"
	var icon_tex: Texture2D = StoreIconsLib.check()
	var label_text := "已安装"
	var tip := "该资源已在本地"
	match state:
		ResourceManager.DownloadState.NOT_DOWNLOADED:
			variant = &"StoreCategoryDownloadButtonIdle"
			icon_tex = StoreIconsLib.download()
			label_text = "获取"
			tip = "下载该资源"
		ResourceManager.DownloadState.DOWNLOADING:
			variant = &"StoreCategoryDownloadButtonBusy"
			icon_tex = StoreIconsLib.download_cloud()
			label_text = "下载中"
			tip = "正在下载…"
		ResourceManager.DownloadState.FAILED:
			variant = &"StoreCategoryDownloadButtonError"
			icon_tex = StoreIconsLib.close()
			label_text = "重试"
			tip = "下载失败，点击重试"
	%DownloadBtn.icon = icon_tex
	%DownloadBtn.tooltip_text = tip
	%StateLabel.text = label_text
	%DownloadBtn.theme_type_variation = variant


func _on_pressed() -> void:
	var dragging := _press_pos != Vector2.INF \
		and get_global_mouse_position().distance_to(_press_pos) > 14.0
	_press_pos = Vector2.INF
	if dragging:
		return
	detail_requested.emit(item, get_global_rect())


func _on_download_pressed() -> void:
	var state := int(item.get("state", STATE_INSTALLED))
	if state == STATE_INSTALLED \
			or state == ResourceManager.DownloadState.DOWNLOADING \
			or state == ResourceManager.DownloadState.DOWNLOADED:
		return
	download_requested.emit(item)


func _apply_fonts() -> void:
	GlassStyle.apply_font(%Type, "label", 15)
	GlassStyle.apply_font(%Title, "semibold", 26)
	GlassStyle.apply_font(%Desc, "regular", 17)
	GlassStyle.apply_font(%Meta, "regular", 17)
	GlassStyle.apply_font(%KindChip, "medium", 14)
	GlassStyle.apply_font(%StateLabel, "medium", 17)

func apply_theme() -> void:
	if not _has_ready:
		return
	GlassStyle.apply_label_glass(%KindChip, "violet", 4.0, 10.0, 2.0)
	%Placeholder.modulate = GlassStyle.text_dim()
	%Placeholder.modulate.a = 0.55
	_apply_layout()
	_apply_state()


func _apply_layout() -> void:
	custom_minimum_size = Vector2(600.0, 204.0)
	var hbox := get_node("HBox") as HBoxContainer
	hbox.offset_left = 12.0
	hbox.offset_top = 12.0
	hbox.offset_right = -12.0
	hbox.offset_bottom = -12.0
	hbox.add_theme_constant_override("separation", 12)
	var cover_wrap := %CoverWrap as Control
	cover_wrap.custom_minimum_size = Vector2(176.0, 176.0)
	var cover := %Cover as Control
	cover.offset_left = 10.0
	cover.offset_top = 10.0
	cover.offset_right = -10.0
	cover.offset_bottom = -10.0
	var placeholder := %Placeholder as Control
	placeholder.custom_minimum_size = Vector2(72.0, 72.0)
	placeholder.offset_left = -36.0
	placeholder.offset_top = -36.0
	placeholder.offset_right = 36.0
	placeholder.offset_bottom = 36.0
	var kind_chip := %KindChip as Control
	kind_chip.offset_left = 10.0
	kind_chip.offset_top = 10.0
	kind_chip.offset_right = 88.0
	kind_chip.offset_bottom = 32.0
	var info := hbox.get_node("Info") as VBoxContainer
	info.add_theme_constant_override("separation", 3)
	var desc := info.get_node("Desc") as Control
	desc.custom_minimum_size.y = 44.0
	var spacer := info.get_node("Spacer") as Control
	spacer.custom_minimum_size.y = 2.0
	var right := hbox.get_node("RightCol") as VBoxContainer
	right.custom_minimum_size.x = 80.0
	right.add_theme_constant_override("separation", 8)
	var btn := %DownloadBtn as Button
	btn.custom_minimum_size = Vector2(68.0, 68.0)
	btn.add_theme_constant_override("icon_max_width", 36)
	(%StateLabel as Control).custom_minimum_size.x = 80.0

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)
