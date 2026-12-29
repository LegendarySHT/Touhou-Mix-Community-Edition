## 商店歌曲卡片：左封面 + 中信息 + 右侧单个下载按钮。
##
## 交互约定：
##   - 点卡片任意非按钮区域（或键盘确认）→ 请求打开详情弹窗（detail_requested）
##   - 点右下角下载按钮 → 未下载 / 失败时触发下载（download_requested）；
##     已下载时请求跳到该谱面的 MidiView（open_requested）；两者都不打开详情
## 卡片本身是 Button（键盘焦点 + 四态主题样式），子控件统一 mouse_filter=IGNORE/PASS。
##
## 该节点由 `VirtualList` 池化复用：位置/尺寸/offset_transform 全部由池模块接管，
## 这里只负责「换绑数据」与「状态样式」。
class_name StoreSongCard
extends Button

const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 请求查看详情：item = 规范化条目字典，source_rect = 卡片当前全局矩形（供弹窗做展开动画）
signal detail_requested(item: Dictionary, source_rect: Rect2)
## 请求下载/重试
signal download_requested(item: Dictionary)
## 已下载：请求跳到该谱面的 MidiView（导航由 StoreView 负责）
signal open_requested(item: Dictionary)

const TAB_SONG := "song"

## 当前绑定的条目（规范化字典，见 StoreView._make_song_item）
var item: Dictionary = {}

var _has_ready := false
var _cover_version := 0
## 当前挂着的远程封面 URL（换绑时用来撤掉上一个请求）
var _pending_cover_url := ""
## 鼠标按下位置：用于区分「点击卡片」与「拖动滚动」（触摸滚动时不要误开详情）
var _press_pos := Vector2.INF
## 已写入各滚动标签的最终文本。TextScrollHelper.set_scroll_text 会把跑马灯偏移归零，
## 同一页「缓存 → 在线」刷新时重复写入会让标题从左边重新滚一遍，所以文本没变就不重设
var _applied_text: Dictionary = {}
## 下载按钮按状态变体缓存的样式盒（主题切换时清空重建），避免每次刷新下载态都新建 StyleBoxFlat
var _download_btn_styles: Dictionary = {}

func _ready() -> void:
	_has_ready = true
	# 这些标签接收数据或 I18n 译文，关闭引擎自动翻译避免原文/译文被二次翻译
	%Title.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Author.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%SongLine.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Uploader.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Duration.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_apply_fonts()
	button_down.connect(_on_button_down)
	pressed.connect(_on_pressed)
	%DownloadBtn.pressed.connect(_on_download_pressed)

	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if not item.is_empty():
		_apply_item(false)


## 语言切换：刷新格式化/拼接后的文案（完整词条由引擎自动翻译）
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


## 就地刷新：只换文案 / 计数 / 下载态，**不碰封面**。
## 用于「缓存已上屏 → 在线数据到达」的同页刷新：整卡重绑会清空并重载封面，
## 一页 24 张同时闪白比滚动位置跳回顶部还刺眼。封面 URL 含谱面 hash，
## 同一张谱面的封面不会原地变，跳过重载没有陈旧风险。
func refresh_item(p_item: Dictionary) -> void:
	item = p_item
	if not _has_ready:
		return
	_apply_item(false, false)


## 重新按当前下载状态刷按钮（下载完成/失败时由 StoreView 调用）
func refresh_download_state() -> void:
	if item.is_empty() or not _has_ready:
		return
	_apply_download_state()


## 详情页评价成功后只刷点赞行：整卡重绑会触发封面重载，弹窗收起时会闪一下
func refresh_reaction_counts(like_count: int) -> void:
	if item.is_empty() or not _has_ready:
		return
	_update_stat(%Likes, %LikesCount, like_count)


func _apply_item(animate_in: bool, reload_cover: bool = true) -> void:
	if item.is_empty():
		return

	var title := str(item.get("title", ""))
	var author := str(item.get("author", ""))
	var song := str(item.get("song", ""))
	var album := str(item.get("album", ""))
	var uploader := str(item.get("uploader", ""))
	_set_label_scroll(%Title, &"title", title if not title.is_empty() else I18n.t("未命名谱面"))
	_set_label_scroll(%Author, &"author", author if not author.is_empty() else I18n.t("未知作者"))
	var line := ""
	if not song.is_empty() and not album.is_empty():
		line = "%s · %s" % [song, album]
	else:
		line = song if not song.is_empty() else album
	_set_label_scroll(%SongLine, &"song_line", line if not line.is_empty() else I18n.t("未知专辑"))
	_set_label_scroll(%Uploader, &"uploader",
		I18n.fmt("由 %s 上传", [uploader]) if not uploader.is_empty() else I18n.t("本地谱面"))

	_apply_duration_label()

	_update_stat(%Downloads, %DownloadsCount, int(item.get("downloads", -1)))
	_update_stat(%Plays, %PlaysCount, int(item.get("plays", -1)))
	_update_stat(%Likes, %LikesCount, int(item.get("likes", -1)))

	if reload_cover:
		_load_cover()
	_apply_download_state()

	if animate_in:
		modulate.a = 0.0
		var tw := AniMGR.create_managed_tween(self, "store_card_in_%d" % get_instance_id())
		if tw:
			tw.tween_property(self, "modulate:a", 1.0, 0.24) \
				.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	else:
		modulate.a = 1.0


## 写入滚动标签，文本未变时跳过（避免跑马灯被重置回起点）
## 参数名避开 Button.text —— 同名参数会触发 SHADOWED_VARIABLE_BASE_CLASS 警告
func _set_label_scroll(label: Control, key: StringName, value: String) -> void:
	if _applied_text.has(key) and str(_applied_text[key]) == value:
		return
	_applied_text[key] = value
	label.call("set_scroll_text", value)


## 封面右下角的状态行：有无人声 + 曲长（无人声时只显示时长）
func _apply_duration_label() -> void:
	var duration_sec := int(item.get("duration_sec", 0))
	var has_vocal := bool(item.get("has_vocal", false))
	var time_text := StoreIconsLib.format_duration(duration_sec)
	if duration_sec > 0:
		%Duration.text = I18n.fmt("有人声 %s", [time_text]) if has_vocal else time_text
		%Duration.visible = true
	elif has_vocal:
		%Duration.text = I18n.t("有人声")
		%Duration.visible = true
	else:
		%Duration.text = ""
		%Duration.visible = false


func _update_stat(row: HBoxContainer, label: Label, value: int) -> void:
	# 本地资源没有在线计数：整行隐藏，避免一排破折号
	row.visible = value >= 0
	label.text = StoreIconsLib.format_count(value)


func _load_cover() -> void:
	_cover_version += 1
	var version := _cover_version
	%Cover.texture = null
	%Placeholder.visible = true
	%Placeholder.texture = StoreIconsLib.song()

	# 本地分类条目会直接带 Texture（皮肤/粒子预览图），远程谱面走 URL
	var local_tex = item.get("cover_tex")
	if local_tex is Texture2D:
		%Cover.texture = local_tex
		%Placeholder.visible = false
		return
	# 已下载的谱面直接用本地封面：省一次网络请求，也和曲库 / 播放页看到的是同一张
	var local_path := ServiceHub.resource.get_local_cover_path(str(item.get("hash", "")))
	if not local_path.is_empty():
		_release_pending_remote("")
		CoverLoader.request_load("store_card_%d" % get_instance_id(), local_path,
			func(_path: String, tex: Texture2D, _ver: int) -> void:
				if not is_instance_valid(self) or version != _cover_version:
					return
				if tex:
					%Cover.texture = tex
					%Placeholder.visible = false
		)
		return
	var url := str(item.get("cover_url", ""))
	if url.is_empty():
		_release_pending_remote("")
		return
	# 谱面封面 URL 里带谱面 hash，内容不会原地变：本地有缓存就直接读，
	# 翻页回来不再逐张发请求（一页 24 张就是 24 次往返，快慢全看网络抖动）
	_release_pending_remote(url)
	var on_cover := func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or version != _cover_version:
			return
		if tex:
			%Cover.texture = tex
			%Placeholder.visible = false
	HttpImageLoader.load(url, self, on_cover)


## 卡片换绑后，上一张封面的请求就别再占着并发槽位了（排队中的直接撤掉）
func _release_pending_remote(next_url: String) -> void:
	if _pending_cover_url.is_empty() or _pending_cover_url == next_url:
		_pending_cover_url = next_url
		return
	HttpImageLoader.cancel(_pending_cover_url, self)
	_pending_cover_url = next_url


## 下载状态 → 按钮图标/文案/主色
func _apply_download_state() -> void:
	if not _has_ready:
		return
	var state := int(item.get("state", ResourceManager.DownloadState.NOT_DOWNLOADED))
	var needs_vocal := bool(item.get("needs_vocal", false))
	var variant := &"ButtonDownloadIdle"
	var icon_tex: Texture2D = StoreIconsLib.download()
	var label_text := "下载"
	var tip := "下载该谱面"
	if needs_vocal:
		# 谱面已在本地但缺人声（「下载人声」开启）：仍然给下载按钮，点一下只补人声
		icon_tex = StoreIconsLib.mic()
		label_text = "下载人声"
		tip = "本地缺人声，点击补下"
	match state:
		ResourceManager.DownloadState.DOWNLOADING:
			variant = &"ButtonDownloadBusy"
			icon_tex = StoreIconsLib.download_cloud()
			label_text = "下载中"
			tip = "正在下载…"
		ResourceManager.DownloadState.DOWNLOADED:
			variant = &"ButtonDownloadDone"
			icon_tex = StoreIconsLib.check()
			label_text = "已下载"
			tip = "已下载到本地"
		ResourceManager.DownloadState.FAILED:
			variant = &"ButtonDownloadError"
			icon_tex = StoreIconsLib.close()
			label_text = "重试"
			tip = "下载失败，点击重试"
	%DownloadBtn.icon = icon_tex
	%DownloadBtn.tooltip_text = tip
	%StateLabel.text = label_text

	%DownloadBtn.theme_type_variation = variant
	_style_download_button(variant)
	%StateLabel.add_theme_color_override("font_color", GlassStyle.text_secondary())


func _on_button_down() -> void:
	_press_pos = get_global_mouse_position()


func _on_pressed() -> void:
	# 触摸拖动滚动时按钮也会收到 release：位移超过阈值就当成拖拽，不打开详情
	var dragging := _press_pos != Vector2.INF \
		and get_global_mouse_position().distance_to(_press_pos) > 14.0
	_press_pos = Vector2.INF
	if dragging:
		return
	detail_requested.emit(item, get_global_rect())


func _on_download_pressed() -> void:
	# 状态按 hash 实时取，避免卡片里缓存的 state 落后于实际下载结果
	# （排队中的谱面在 ResourceManager 眼里仍是未下载，这种情况保留卡片上的「下载中」）
	var state := int(item.get("state", ResourceManager.DownloadState.NOT_DOWNLOADED))
	var hash_str := str(item.get("hash", ""))
	if not hash_str.is_empty() and state != ResourceManager.DownloadState.DOWNLOADING:
		state = ServiceHub.resource.get_download_state(hash_str)
	if bool(item.get("needs_vocal", false)):
		state = ResourceManager.DownloadState.NOT_DOWNLOADED
	match state:
		ResourceManager.DownloadState.DOWNLOADING:
			return
		ResourceManager.DownloadState.DOWNLOADED:
			open_requested.emit(item)
			return
	download_requested.emit(item)


# ── 主题 ──────────────────────────────────────────────

func _apply_fonts() -> void:
	GlassStyle.apply_font(%Title, "semibold", 28)
	GlassStyle.apply_font(%Author, "medium", 20)
	GlassStyle.apply_font(%SongLine, "regular", 18)
	GlassStyle.apply_font(%Uploader, "regular", 17)
	GlassStyle.apply_font(%Duration, "medium", 16)
	GlassStyle.apply_font(%StateLabel, "medium", 17)
	for label in [%DownloadsCount, %PlaysCount, %LikesCount]:
		GlassStyle.apply_font(label as Label, "regular", 17)

func _glass_box(bg: Color, border: Color, shadow: bool = true, radius: float = 4.0) -> StyleBoxFlat:
	return GlassStyle.glass_box(bg, border, radius, 10 if shadow else 0)

func _focus_box(color: Color) -> StyleBoxFlat:
	return GlassStyle.focus_box(color)

func _apply_card_style() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.75)
	var normal_bg := Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.34)
	var hover_bg := Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.44)
	var pressed_bg := Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24)
	add_theme_stylebox_override("normal", _glass_box(normal_bg, border))
	add_theme_stylebox_override("hover", _glass_box(hover_bg, hover_border))
	add_theme_stylebox_override("pressed", _glass_box(pressed_bg, hover_border))
	add_theme_stylebox_override("hover_pressed", _glass_box(pressed_bg, hover_border))
	add_theme_stylebox_override("disabled", _glass_box(normal_bg, border))
	add_theme_stylebox_override("focus", _focus_box(accent))

func _style_download_button(variant: StringName) -> void:
	var btn := %DownloadBtn
	var styles: Dictionary = _download_btn_styles.get(variant, {})
	if styles.is_empty():
		var key := "violet"
		if variant == &"ButtonDownloadDone":
			key = "cyan"
		elif variant == &"ButtonDownloadError":
			key = "pink"
		var accent := GlassStyle.accent_fill(key)
		var light := GlassStyle.is_light()
		var fill_a := 0.22 if light else 0.20
		var hover_a := 0.34 if light else 0.32
		var border := Color(accent.r, accent.g, accent.b, 0.62)
		var hover_border := Color(accent.r, accent.g, accent.b, 0.9)
		var normal := _glass_box(Color(accent.r, accent.g, accent.b, fill_a), border, false)
		var hover := _glass_box(Color(accent.r, accent.g, accent.b, hover_a), hover_border, false)
		var pressed_style := _glass_box(Color(accent.r, accent.g, accent.b, 0.44), hover_border, false)
		for sb in [normal, hover, pressed_style]:
			sb.content_margin_left = 14.0
			sb.content_margin_right = 14.0
			sb.content_margin_top = 14.0
			sb.content_margin_bottom = 14.0
		styles = {
			"normal": normal,
			"hover": hover,
			"pressed": pressed_style,
			"focus": _focus_box(accent),
			"icon_col": GlassStyle.accent_text(key),
			"disabled_col": GlassStyle.text_dim(),
		}
		_download_btn_styles[variant] = styles
	btn.add_theme_stylebox_override("normal", styles["normal"])
	btn.add_theme_stylebox_override("hover", styles["hover"])
	btn.add_theme_stylebox_override("pressed", styles["pressed"])
	btn.add_theme_stylebox_override("hover_pressed", styles["pressed"])
	btn.add_theme_stylebox_override("focus", styles["focus"])
	var icon_col: Color = styles["icon_col"]
	btn.add_theme_color_override("icon_normal_color", icon_col)
	btn.add_theme_color_override("icon_hover_color", icon_col)
	btn.add_theme_color_override("icon_pressed_color", icon_col)
	btn.add_theme_color_override("icon_focus_color", icon_col)
	btn.add_theme_color_override("icon_disabled_color", styles["disabled_col"])

func apply_theme() -> void:
	if not _has_ready:
		return
	_download_btn_styles.clear()
	_apply_card_style()
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var dim := GlassStyle.text_dim()
	var cover_bg := Color(1, 1, 1, 0.30) if light else Color(0.031, 0.035, 0.051, 0.42)
	var cover_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	%CoverWrap.add_theme_stylebox_override("panel", _glass_box(cover_bg, cover_border, false))
	%Duration.add_theme_color_override("font_color", Color(1, 1, 1, 0.94))
	%Duration.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.75))
	%Title.call("set_locked_color", primary)
	%Author.call("set_locked_color", secondary)
	%SongLine.call("set_locked_color", secondary)
	%Uploader.call("set_locked_color", dim)
	for icon_node in %Stats.find_children("*", "TextureRect", true, false):
		(icon_node as TextureRect).modulate = dim
	for count in [%DownloadsCount, %PlaysCount, %LikesCount]:
		(count as Label).add_theme_color_override("font_color", dim)
	%Placeholder.modulate = dim
	%Placeholder.modulate.a = 0.4
	_apply_layout()
	_apply_download_state()


func _apply_layout() -> void:
	custom_minimum_size = Vector2(600.0, 204.0)
	var hbox := get_node("HBox") as HBoxContainer
	hbox.offset_left = 12.0
	hbox.offset_top = 12.0
	hbox.offset_right = -12.0
	hbox.offset_bottom = -12.0
	hbox.add_theme_constant_override("separation", 14)
	var cover_wrap := %CoverWrap as Control
	cover_wrap.custom_minimum_size = Vector2(176.0, 176.0)
	var placeholder := %Placeholder as Control
	placeholder.custom_minimum_size = Vector2(72.0, 72.0)
	placeholder.offset_left = -36.0
	placeholder.offset_top = -36.0
	placeholder.offset_right = 36.0
	placeholder.offset_bottom = 36.0
	var duration := %Duration as Label
	duration.offset_left = 10.0
	duration.offset_top = 146.0
	duration.offset_right = 166.0
	duration.offset_bottom = 170.0
	duration.add_theme_constant_override("outline_size", 4)
	var info := hbox.get_node("Info") as VBoxContainer
	info.add_theme_constant_override("separation", 2)
	var spacer := info.get_node("Spacer") as Control
	spacer.custom_minimum_size.y = 4.0
	var stats := %Stats as HBoxContainer
	stats.add_theme_constant_override("separation", 12)
	for row in stats.get_children():
		if row is HBoxContainer:
			(row as HBoxContainer).add_theme_constant_override("separation", 4)
	for icon_node in stats.find_children("*", "TextureRect", true, false):
		(icon_node as TextureRect).custom_minimum_size = Vector2(18.0, 18.0)
	var right := hbox.get_node("RightCol") as VBoxContainer
	right.custom_minimum_size.x = 84.0
	right.add_theme_constant_override("separation", 8)
	var btn := %DownloadBtn as Button
	btn.custom_minimum_size = Vector2(72.0, 72.0)
	btn.add_theme_constant_override("icon_max_width", 38)
	(%StateLabel as Control).custom_minimum_size.x = 84.0

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
