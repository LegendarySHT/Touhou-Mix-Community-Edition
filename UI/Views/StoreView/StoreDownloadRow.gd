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


func _ready() -> void:
	_has_ready = true
	# Name/Status 接收数据或 I18n 译文，关闭引擎自动翻译避免二次翻译
	%Name.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Status.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	GlassStyle.apply_font(%Name, "medium", 22)
	GlassStyle.apply_font(%Status, "medium", 18)
	button_down.connect(func() -> void: _press_pos = get_global_mouse_position())
	pressed.connect(_on_pressed)
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not I18n.language_changed.is_connected(_on_language_changed):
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


func apply_theme() -> void:
	if not _has_ready:
		return
	_apply_layout()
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
			color = ThemeMGR.get_color("warning")
			status_icon_tex = StoreIconsLib.download_cloud()
		ResourceManager.DownloadState.DOWNLOADED:
			status_text = I18n.t("已完成")
			color = ThemeMGR.get_color("success")
			status_icon_tex = StoreIconsLib.check()
		ResourceManager.DownloadState.FAILED:
			status_text = I18n.t("下载失败")
			color = ThemeMGR.get_color("danger")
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
	ThemeMGR.unregister_theme_applier(self)
