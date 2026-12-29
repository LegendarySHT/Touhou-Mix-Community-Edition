## 下载管理列表行：只显示名字 / 作者 / 状态（封面留给顶部正在下载的主卡）。
## 走 VirtualList 池化，行高固定 68。
class_name StoreDownloadRow
extends Button

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

signal detail_requested(item: Dictionary, source_rect: Rect2)

## 批量队列里的等待项（不是 ResourceManager 的状态）
const STATE_QUEUED := 101

var item: Dictionary = {}

var _press_pos := Vector2.INF
var _has_ready := false
var _style_key: String = ""


func _ready() -> void:
	_has_ready = true
	# Name/Status 接收数据或 I18n 译文，关闭引擎自动翻译避免二次翻译
	%Name.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Status.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	GlassStyle.apply_font(%Name, "medium", 22)
	GlassStyle.apply_font(%Status, "medium", 18)
	button_down.connect(func() -> void: _press_pos = get_global_mouse_position())
	pressed.connect(_on_pressed)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not item.is_empty():
		apply_theme()


## 语言切换：刷新格式化后的下载状态文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	apply_theme()


func set_entry(p_item: Dictionary, state: int, stage: int = -1, percent: float = -1.0) -> void:
	item = p_item
	item["_row_state"] = state
	item["_row_stage"] = stage
	item["_row_percent"] = percent
	if not _has_ready:
		return
	apply_theme()


func _apply_row_style() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.75)
	var normal_bg := Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30)
	var hover_bg := Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.40)
	var pressed_bg := Color(accent.r, accent.g, accent.b, 0.20 if light else 0.22)
	var normal := StyleBoxFlat.new()
	normal.bg_color = normal_bg
	normal.border_color = border
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(4)
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = hover_bg
	hover.border_color = hover_border
	var pressed_style := normal.duplicate() as StyleBoxFlat
	pressed_style.bg_color = pressed_bg
	pressed_style.border_color = hover_border
	var focus := StyleBoxFlat.new()
	focus.draw_center = false
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	add_theme_stylebox_override("normal", normal)
	add_theme_stylebox_override("hover", hover)
	add_theme_stylebox_override("pressed", pressed_style)
	add_theme_stylebox_override("hover_pressed", pressed_style)
	add_theme_stylebox_override("disabled", normal)
	add_theme_stylebox_override("focus", focus)

func apply_theme() -> void:
	if not _has_ready:
		return
	_apply_layout()
	var style_key := ("L" if GlassStyle.is_light() else "D") + GlassStyle.accent_fill("violet").to_html()
	if style_key != _style_key:
		_style_key = style_key
		_apply_row_style()
	%Name.call("set_locked_color", GlassStyle.text_primary())

	var title_text := str(item.get("title", ""))
	%Name.set_scroll_text(title_text if not title_text.is_empty() else I18n.t("未命名"))
	var state := int(item.get("_row_state", STATE_QUEUED))
	var stage := int(item.get("_row_stage", -1))
	var percent := float(item.get("_row_percent", -1.0))
	var muted := GlassStyle.text_secondary() if GlassStyle.is_light() else GlassStyle.text_dim()
	var color := muted
	var status_icon_tex: Texture2D = StoreIconsLib.download_cloud()
	var status_text := I18n.t("等待中")
	match state:
		STATE_QUEUED:
			status_text = I18n.t("等待中")
			color = muted
			status_icon_tex = StoreIconsLib.download_cloud()
		ResourceManager.DownloadState.DOWNLOADING:
			status_text = I18n.t(_stage_text(stage))
			if percent >= 0.0:
				status_text = I18n.fmt("%s %d%%",
					[status_text, int(round(percent * 100.0))])
			color = ThemeMGR.get_color("warning") if ThemeMGR else color
			status_icon_tex = StoreIconsLib.download_cloud()
		ResourceManager.DownloadState.DOWNLOADED:
			status_text = I18n.t("已完成")
			color = ThemeMGR.get_color("success") if ThemeMGR else color
			status_icon_tex = StoreIconsLib.check()
		ResourceManager.DownloadState.FAILED:
			status_text = I18n.t("下载失败")
			color = ThemeMGR.get_color("danger") if ThemeMGR else color
			status_icon_tex = StoreIconsLib.close()
		_:
			status_text = "—"
	%Status.text = status_text
	%Status.add_theme_color_override("font_color", color)
	%StatusIcon.texture = status_icon_tex
	%StatusIcon.modulate = color


func _apply_layout() -> void:
	custom_minimum_size = Vector2(0.0, 68.0)
	var hbox := get_node("HBox") as HBoxContainer
	hbox.offset_left = 16.0
	hbox.offset_top = 6.0
	hbox.offset_right = -16.0
	hbox.offset_bottom = -6.0
	hbox.add_theme_constant_override("separation", 12)
	(%StatusIcon as Control).custom_minimum_size = Vector2(28.0, 28.0)
	(%Status as Control).custom_minimum_size.x = 220.0


func _stage_text(stage: int) -> String:
	match stage:
		ResourceManager.DownloadStage.METADATA: return "获取谱面信息"
		ResourceManager.DownloadStage.COVER: return "下载封面"
		ResourceManager.DownloadStage.MIDI: return "下载 MIDI"
		ResourceManager.DownloadStage.JSON: return "写入谱面信息"
		ResourceManager.DownloadStage.RESCAN: return "刷新曲库"
		ResourceManager.DownloadStage.VOCAL: return "下载人声"
	return "下载中"


func _on_pressed() -> void:
	var dragging := _press_pos != Vector2.INF \
		and get_global_mouse_position().distance_to(_press_pos) > 14.0
	_press_pos = Vector2.INF
	if dragging or item.is_empty():
		return
	detail_requested.emit(item, get_global_rect())

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
