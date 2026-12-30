extends ViewBase

class_name SettingView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

# 焦点管理器引用了这个
@onready var short_cut_btns = %ShortCutBtns

## 「关于」按钮在 ShortCut 中的下标。
## 该按钮不对应任何设置分组——按下它时把列表区整体换成 AboutPage，而非滚动到某个分组。
## 因此它必须 >= SettingGroupsData 的组数，否则会与真实分组抢下标。
const ABOUT_BTN_INDEX: int = 6

# ============ 关于页链接 ============
const PROJECT_URL := "https://github.com/LegendarySHT/Touhou-Mix-Community-Edition"
const WEBSITE_URL := "https://thmixce.org"
## 富文本链接颜色（暗/亮背景都可读的中蓝）
const LINK_COLOR := "#5aa9ff"

# ============ 许可证页链接 ============
## 本项目许可：CC BY-NC-SA 4.0（中文摘要页 / 英文法律全文）
const CC_LICENSE_DEED_URL := "https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans"
const CC_LICENSE_FULL_URL := "https://creativecommons.org/licenses/by-nc-sa/4.0/legalcode"
## 第三方组件与内置资源的主页，均为上游官方地址
const GODOT_LICENSE_URL := "https://godotengine.org/license/"
const MELTYSYNTH_URL := "https://github.com/sinshu/meltysynth"
const MINIAUDIO_URL := "https://github.com/mackron/miniaudio"
const STB_VORBIS_URL := "https://github.com/nothings/stb"
const OPENCC_URL := "https://github.com/BYVoid/OpenCC"
const LITEDB_URL := "https://github.com/litedb-org/LiteDB"
const GENERALUSER_GS_URL := "https://github.com/mrbumpy409/GeneralUser-GS"
## 内置立绘作者 dairi 的主页与素材 / 约稿入口（原文中给出的地址）
const DAIRI_PIXIV_URL := "https://www.pixiv.net/users/4920496/"
const DAIRI_NICO_URL := "https://www.nicovideo.jp/user/3494232"
const DAIRI_FANBOX_URL := "https://dairi.fanbox.cc/"
const DAIRI_SKEB_URL := "https://skeb.jp/@dairi155"
## 原项目 Touhou Mix 的公开仓库
const ORIGINAL_PROJECT_URL := "https://github.com/DotLab/TouhouMix"

## 进入「关于」前停留的分组按钮下标，从关于页返回时用它还原位置
var _last_group_btn_idx: int = 0

## 关于页主题与内容延迟到首次进入时初始化，避免拖慢设置页打开
var _about_ready: bool = false

## 检查更新结果里的下载候选（主地址 + 镜像），供「前往下载」按钮按序回退
var _pending_download_urls: PackedStringArray = PackedStringArray()

## 配置文件路径（通过 PathHelper 动态获取，兼容 Android）
## 使用 getter 确保运行时才求值
static var CONFIG_PATH: String:
	get: return PathHelper.get_user_config_path()
const DEFAULT_CONFIG_PATH = "res://Resources/Config/config.ini"


func _on_view_ready() -> void:
	# 关于页动态文本已由 I18n 预翻译，关闭自动翻译避免二次翻译
	%AboutProjectText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%LicenseText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%VersionHistoryText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%UpdateStatusText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	# 面板初始态：设置列表在前，关于页隐藏。两者互斥显示，由 _show_about 统一切换
	_show_about(false)

	var idx: int = 0
	for btn:Button in %ShortCutBtns.get_children():
		btn.toggled.connect(_on_button_toggled.bind(idx))
		btn.focus_entered.connect(_btn_focus_entered.bind(btn))
		idx += 1

	# 页面切换
	EvtBus.page_left.connect(switch_page.bind(-1))
	EvtBus.page_right.connect(switch_page.bind(1))

	_setup_focus_tabs()

	# 恢复默认配置完成后重新读取配置并重建设置列表
	%SettingList.restore_defaults_applied.connect(_load_config_from_file)

	# 从 ConfigLoader 加载配置
	_load_config_from_file()

	# 语言切换后刷新关于页动态文本（标签页标题/按钮文本由引擎自动翻译）
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)


func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or not _about_ready:
		return
	refresh_about_page()

## 左侧导航栏是设置页的标签栏：Tab / Shift+Tab 切换分组，页内控件交给方向键
func _setup_focus_tabs() -> void:
	var bar := FocusTabBar.new()
	bar.root = short_cut_btns
	bar.page_root = self
	bar.buttons_fn = func() -> Array:
		return short_cut_btns.get_children().filter(func(b): return b is Button and b.is_visible_in_tree())
	bar.current_fn = func() -> int:
		var list := bar.buttons()
		for i in list.size():
			if (list[i] as Button).button_pressed:
				return i
		return 0
	bar.select_fn = func(i: int) -> void:
		var list := bar.buttons()
		if i >= 0 and i < list.size():
			(list[i] as Button).button_pressed = true
	FocusMGR.register_tab_bar(bar)

## 页面默认落点：资源管理子页优先，其次是当前按下的分组按钮
func _focus_default() -> Control:
	var resource_view := %ResourceView
	if resource_view != null and is_instance_valid(resource_view) and resource_view.visible:
		return resource_view.active_tab_button()
	for btn in short_cut_btns.get_children():
		if btn is Button and btn.button_pressed:
			return btn
	return short_cut_btns.get_child(0) if short_cut_btns.get_child_count() > 0 else null

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）
func apply_theme() -> void:
	%SettingList.apply_button_theme(GlassStyle.accent_fill("violet"))
	_style_nav_buttons()
	_style_setting_list()
	if _about_ready:
		_style_about_page_theme()


## 毛玻璃样式盒：用于设置页的导航按钮、面板与输入控件
func _make_glass_box(state: String = "normal", radius: int = 4, with_shadow: bool = true) -> StyleBoxFlat:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var fill := Color(1, 1, 1, 0.44) if light else Color(1, 1, 1, 0.07)
	var border := Color(0.05, 0.06, 0.1, 0.22) if light else Color(1, 1, 1, 0.16)
	var shadow := Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.32)
	var border_width := 1
	match state:
		"hover":
			fill = Color(1, 1, 1, 0.58) if light else Color(1, 1, 1, 0.11)
			border = Color(accent.r, accent.g, accent.b, 0.55)
		"pressed":
			fill = Color(accent.r, accent.g, accent.b, 0.24 if light else 0.30)
			border = Color(accent.r, accent.g, accent.b, 0.85)
		"disabled":
			fill = Color(0.5, 0.5, 0.55, 0.10)
			border = Color(0.5, 0.5, 0.55, 0.16)
			shadow = Color(0, 0, 0, 0)
		"focus":
			fill = Color(0, 0, 0, 0)
			border = Color(accent.r, accent.g, accent.b, 0.95)
			border_width = 2
			shadow = Color(0, 0, 0, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(radius)
	if state != "focus":
		sb.content_margin_left = 16.0
		sb.content_margin_right = 16.0
		sb.content_margin_top = 8.0
		sb.content_margin_bottom = 8.0
	sb.shadow_color = shadow
	sb.shadow_size = 8 if with_shadow and state == "normal" else 0
	return sb


## 左侧分组导航按钮：半透明玻璃标签，选中态使用主题强调色淡染与描边
func _style_nav_buttons() -> void:
	var primary := GlassStyle.text_primary()
	var accent_text := GlassStyle.accent_text("violet")
	short_cut_btns.custom_minimum_size.x = 200.0
	for btn in short_cut_btns.get_children():
		if not (btn is Button):
			continue
		var b := btn as Button
		b.custom_minimum_size.y = 84.0
		GlassStyle.apply_font(b, "medium", 28)
		b.add_theme_stylebox_override("normal", _make_glass_box("normal"))
		b.add_theme_stylebox_override("hover", _make_glass_box("hover"))
		b.add_theme_stylebox_override("pressed", _make_glass_box("pressed"))
		b.add_theme_stylebox_override("hover_pressed", _make_glass_box("pressed"))
		b.add_theme_stylebox_override("focus", _make_glass_box("focus"))
		b.add_theme_stylebox_override("disabled", _make_glass_box("disabled"))
		b.add_theme_color_override("font_color", primary)
		b.add_theme_color_override("font_hover_color", primary)
		b.add_theme_color_override("font_pressed_color", accent_text)
		b.add_theme_color_override("font_hover_pressed_color", accent_text)
		b.add_theme_color_override("font_focus_color", primary)


## 设置列表容器：半透明玻璃面板
func _style_setting_list() -> void:
	var light := GlassStyle.is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.52)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)
	sb.shadow_size = 16
	sb.content_margin_left = 28.0
	sb.content_margin_right = 56.0
	sb.content_margin_top = 14.0
	sb.content_margin_bottom = 14.0
	%SettingList.add_theme_stylebox_override("panel", sb)
	var grid := %SettingList.get_node("GridC") as GridContainer
	grid.add_theme_constant_override("h_separation", 32)
	grid.add_theme_constant_override("v_separation", 18)


## 关于页首次进入时的一次性初始化：先套固定字体与布局，再填充文本
func _ensure_about_ready() -> void:
	if _about_ready:
		return
	_about_ready = true
	_init_about_static()
	_style_about_page_theme()
	refresh_about_page()


## 关于页固定字体与布局（与主题色无关，只需执行一次）
func _init_about_static() -> void:
	var name_label := %AboutPage.get_node("Project/Info/Name") as Label
	GlassStyle.apply_font(name_label, "semibold", 36)
	var version_label := %AboutPage.get_node("Project/Info/Version") as Label
	GlassStyle.apply_font(version_label, "regular", 24)
	var tabs := %AboutPage.get_node("TabContainer") as TabContainer
	tabs.add_theme_font_override("font", GlassStyle.font("medium", 20))
	tabs.add_theme_font_size_override("font_size", 20)
	for btn in [%AutoUpdateBtn, %ManualUpdateBtn, %DownloadUpdateBtn]:
		if btn is Button:
			GlassStyle.apply_font(btn as Button, "medium", 22)
	GlassStyle.apply_font(%UpdateStatusText, "regular", 20)
	for rt in [%AboutProjectText, %LicenseText, %VersionHistoryText]:
		if rt is RichTextLabel:
			var label := rt as RichTextLabel
			label.add_theme_font_override("normal_font", GlassStyle.font("regular", 17))
			label.add_theme_font_override("bold_font", GlassStyle.font("semibold", 18))
			label.add_theme_font_size_override("normal_font_size", 17)
			label.add_theme_font_size_override("bold_font_size", 18)
	_apply_about_scale()


## 关于页随主题变化的配色与样式盒
func _style_about_page_theme() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent_text := GlassStyle.accent_text("violet")
	var accent := GlassStyle.accent_fill("violet")
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.52)
	panel.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(4)
	panel.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)
	panel.shadow_size = 16
	%AboutPage.add_theme_stylebox_override("panel", panel)

	# 头部：标题 / 版本
	var name_label := %AboutPage.get_node("Project/Info/Name") as Label
	name_label.add_theme_color_override("font_color", primary)
	var version_label := %AboutPage.get_node("Project/Info/Version") as Label
	version_label.add_theme_color_override("font_color", secondary)
	var line := %AboutPage.get_node("Line") as PanelContainer
	var line_sb := StyleBoxFlat.new()
	line_sb.bg_color = Color(accent.r, accent.g, accent.b, 0.45)
	line.add_theme_stylebox_override("panel", line_sb)

	# 标签页
	var tabs := %AboutPage.get_node("TabContainer") as TabContainer
	tabs.add_theme_color_override("font_selected_color", accent_text)
	tabs.add_theme_color_override("font_unselected_color", secondary)
	tabs.add_theme_color_override("font_hovered_color", primary)
	tabs.add_theme_stylebox_override("panel", _make_glass_box("normal", 4, false))
	tabs.add_theme_stylebox_override("tab_selected", _make_glass_box("pressed", 4, false))
	tabs.add_theme_stylebox_override("tab_unselected", _make_glass_box("normal", 4, false))
	tabs.add_theme_stylebox_override("tab_hovered", _make_glass_box("hover", 4, false))
	tabs.add_theme_stylebox_override("tab_focus", _make_glass_box("focus", 4, false))
	tabs.add_theme_stylebox_override("tab_disabled", _make_glass_box("disabled", 4, false))

	# 更新操作按钮
	for btn in [%AutoUpdateBtn, %ManualUpdateBtn, %DownloadUpdateBtn]:
		if btn is Button:
			var b := btn as Button
			b.add_theme_stylebox_override("normal", _make_glass_box("normal"))
			b.add_theme_stylebox_override("hover", _make_glass_box("hover"))
			b.add_theme_stylebox_override("pressed", _make_glass_box("pressed"))
			b.add_theme_stylebox_override("hover_pressed", _make_glass_box("pressed"))
			b.add_theme_stylebox_override("focus", _make_glass_box("focus"))
			b.add_theme_stylebox_override("disabled", _make_glass_box("disabled"))
			b.add_theme_color_override("font_color", primary)
			b.add_theme_color_override("font_hover_color", primary)
			b.add_theme_color_override("font_pressed_color", accent_text)
			b.add_theme_color_override("font_hover_pressed_color", accent_text)
			b.add_theme_color_override("font_focus_color", primary)
			b.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())

	%UpdateStatusText.add_theme_color_override("font_color", secondary)

	for rt in [%AboutProjectText, %LicenseText, %VersionHistoryText]:
		if rt is RichTextLabel:
			(rt as RichTextLabel).add_theme_color_override("default_color", primary)


## 关于页头部/标签页/富文本边距使用设计基准尺寸
func _apply_about_scale() -> void:
	var about := %AboutPage
	var project := about.get_node("Project") as Control
	project.offset_left = -60.0
	project.offset_top = 18.0
	project.offset_right = 0.0
	project.offset_bottom = 174.0
	project.custom_minimum_size.y = 156.0
	var icon := project.get_node("Icon") as Control
	icon.custom_minimum_size = Vector2(120.0, 120.0)
	var info := project.get_node("Info") as VBoxContainer
	info.custom_minimum_size.x = 600.0
	info.add_theme_constant_override("separation", 14)
	var line := about.get_node("Line") as Control
	line.offset_top = 182.0
	line.offset_right = -90.0
	line.offset_bottom = line.offset_top + 2.0
	var tabs := about.get_node("TabContainer") as Control
	tabs.offset_left = 10.0
	tabs.offset_top = 194.0
	tabs.offset_right = -100.0
	for page_name in ["About", "License"]:
		var page := tabs.get_node(page_name) as Control
		var margin := page.get_node("Margin") as MarginContainer
		margin.add_theme_constant_override("margin_left", 20)
		margin.add_theme_constant_override("margin_top", 14)
		margin.add_theme_constant_override("margin_right", 20)
		margin.add_theme_constant_override("margin_bottom", 18)
	var history := tabs.get_node("History") as Control
	var update := history.get_node("Update") as Control
	update.offset_left = 16.0
	update.offset_top = 12.0
	update.offset_right = -16.0
	update.custom_minimum_size.y = 44.0
	(update as HBoxContainer).add_theme_constant_override("separation", 12)
	var content := history.get_node("Content") as Control
	content.offset_left = 16.0
	content.offset_top = 64.0
	content.offset_right = -16.0
	content.offset_bottom = -16.0
	var hmargin := content.get_node("Margin") as MarginContainer
	var mv := 8
	for side in ["margin_left", "margin_top", "margin_right", "margin_bottom"]:
		hmargin.add_theme_constant_override(side, mv)

## 出场：导航栏/设置列表左滑 + 整页淡出。有未保存改动则先落盘。
## save_config_to_file 内部已做 soundfont 回退 + 同步应用，磁盘写入与通知推迟到下一帧，
## 不阻塞退场动画首帧。
func _play_exit() -> Tween:
	# 退出设置页时自动保存并退出难度预设编辑模式
	%SettingList.finalize_difficulty_preset_edit()
	if has_pending_changes():
		var ok := save_config_to_file()
		if ok:
			GLogger.info("Settings applied successfully", "SettingView")
		else:
			push_warning("[SettingView] Failed to apply settings")

	AniMGR.animate_offset_to(%ShortCutBtns, AniMGR.offscreen_left_offset(%ShortCutBtns, 40.0), 0.35, "sv_btns")
	AniMGR.animate_offset_to(%SettingList, AniMGR.offscreen_left_offset(%SettingList, 40.0), 0.25, "sv_info")
	var tw := AniMGR.animate_fade_out(self, 0.35, "%s_out" % name)

	switch_page_instant()
	return tw

## 入场：导航栏/设置列表从左滑回
func _play_enter() -> Tween:
	%ShortCutBtns.offset_transform_position = AniMGR.offscreen_left_offset(%ShortCutBtns, 40.0)
	%SettingList.offset_transform_position = AniMGR.offscreen_left_offset(%SettingList, 40.0)
	var tw := AniMGR.animate_offset_back(%ShortCutBtns, 0.25, "sv_btns")
	AniMGR.animate_offset_back(%SettingList, 0.35, "sv_info")
	return tw

func _btn_focus_entered(btn: Button):
	if not btn.button_pressed:
		%ShortCutBtns.set_meta("snaping", true)
		btn.button_pressed = true
	
	for i in btn.get_parent().get_children():
		if i is Button and i != btn:
			i.z_index = 0
		else:
			i.z_index = 1

## 从文件加载配置
func _load_config_from_file() -> void:
	# 使用 ConfigManager 单例
	var config_manager = ServiceHub.config

	# 优先从用户配置文件加载，如果不存在则使用默认配置
	var config_path = CONFIG_PATH if FileAccess.file_exists(CONFIG_PATH) else DEFAULT_CONFIG_PATH
	var ini_config = config_manager.load_config(config_path)

	if ini_config.is_empty():
		push_error("[SettingView] Failed to load config from: %s" % config_path)
		# 使用空字典，让 SettingList 使用默认值
		%SettingList.load_settings({})
		return

	# 检查并迁移配置版本。
	# 只对用户配置做迁移：内置 res:// 默认配置永远是最新结构，而且导出版里是只读的 PCK，
	# 拿它去迁移只会尝试写一个不可写路径。
	if config_path == CONFIG_PATH:
		ini_config = config_manager.check_and_migrate(ini_config, config_path)

	# 用默认配置补齐用户文件里缺失的键。新增设置项不会触发版本迁移，旧 settings.ini
	# 里没有这些键，直接映射会让对应控件拿到空值；config.ini 是默认值唯一来源，
	# 这里按 key 合并（用户文件优先），保证新项显示默认值、已保存的值不被覆盖。
	var default_config = config_manager.load_config(DEFAULT_CONFIG_PATH)
	if not default_config.is_empty():
		ini_config = config_manager.merge_with_defaults(ini_config, default_config)

	# 转换 INI 格式为 SettingList 格式
	var settings_dict = SettingsMapper.ini_to_settings(ini_config)
	# 移动端未显式配置时运行时默认使用更高缩放，设置页显示实际生效档位
	if settings_dict.has("ui_scale_mode"):
		settings_dict["ui_scale_mode"] = str(ThemeMGR.get_ui_scale_mode())

	# 加载到 SettingList（内部会触发 options_provider 自动填充下拉选项、应用可见性等）
	%SettingList.load_settings(settings_dict)

	GLogger.info("Loaded %d settings from: %s" % [settings_dict.size(), config_path], "SettingView")

## 保存配置到文件（由 AnimationManager 在退出时调用）
## 同步：构造待写盘配置（内存计算，含 soundfont 回退 + 类型化→字符串，颜色转 hex）+ 应用运行时变更。
##   这一步让运行时在退场动画开始前即更新，回去的界面读到的是新值，消除"卡得比较旧"。
## 异步：INI 序列化 + 磁盘写入较重，推到下一帧执行（call_deferred），避免阻塞退场动画首帧导致卡顿。
func save_config_to_file() -> bool:
	var config_manager = ServiceHub.config

	# 1. 构造待写盘配置：基于磁盘已有内容做 diff，仅写变更项（内存计算，load_config 多数为缓存命中）
	#    value_type 统一字符串化；颜色转 hex（ConfigManager._serialize_ini 对 Color 只会写成 Color(...) 而非 hex，
	#    故必须在此显式处理，否则改过的配色会写坏）。
	var pending = %SettingList._pending_config
	var initial = %SettingList._initial_config
	var base_config = config_manager.load_config(
		CONFIG_PATH if FileAccess.file_exists(CONFIG_PATH) else DEFAULT_CONFIG_PATH).duplicate(true)

	for setting_id in pending:
		if not SettingsMapper.mappings.has(setting_id):
			continue  # theme_preset 等不在 mappings 中的项跳过（不写入 INI）
		var mapping = SettingsMapper.mappings[setting_id]
		var key = String(mapping.key)
		var value = pending[setting_id]

		var old_value = initial.get(setting_id, null)
		if str(old_value) == str(value):
			continue  # 仅保存变更项

		var value_type = mapping.get("value_type", "string")
		match value_type:
			"int":
				value = str(int(value))
			"float":
				value = str(float(value))
			"bool":
				value = "1" if ConfigManager.parse_bool(value) else "0"
			"color":
				value = value.to_html() if value is Color else str(value)
			_:
				value = str(value)

		# soundfont 文件存在性校验，不存在则回退默认
		if setting_id == "soundfont_select":
			if not %SettingList._verify_soundfont_exists(str(value)):
				GLogger.warning("Soundfont '%s' not found, falling back to default" % value, "SettingView")
				value = "GeneralUser-GS"
				pending[setting_id] = value  # 同步待保存值：通知与写盘须一致

		# 落点 section 从 ConfigManager 的 key 索引取（唯一真相），不写死字符串：
		# ini 分组怎么重排，这里都跟着走。
		var section := config_manager.get_section_of(key)
		if section.is_empty():
			GLogger.warning("Save diff: key 未登记，跳过写入: %s" % key, "SettingView")
			continue
		if not (base_config.get(section) is Dictionary):
			base_config[section] = {}
		base_config[section][key] = value
		GLogger.info("Save diff: [%s] %s = %s" % [section, key, str(value)], "SettingView")

	# 版本号同样按键写入（原先写死 [Game] 段，导致 [System] 里的版本号永远不更新）
	config_manager.set_value("config_version", ConfigManager.CONFIG_VERSION, "System", base_config)

	# 2. 先统一 emit config_changed（运行时即时生效），再写盘。
	var applied_count = %SettingList.apply_pending_config_updates(false)
	GLogger.info("Applied %d deferred config updates" % applied_count, "SettingView")

	# 同步发出 settings_changed：必须在退场动画之前。
	#    PlaybackDisplay 据此异步重载音源，重载完成回调在 is_playing=false（退场/暂停态）时
	#    会跳过人声 resync；若推迟到下一帧，TrackView 已 resume 并启动人声，重载完成会再次重启人声
	if EvtBus:
		EvtBus.settings_changed.emit("*", null)

	# 3. 磁盘写入较重，推迟到下一帧，避免阻塞退场动画首帧导致卡顿
	call_deferred("_persist_config_to_disk", base_config)
	return true

## 退场帧之后执行：把构造好的配置序列化并写盘。
## 写盘成功后才同步"已应用"快照；失败则保留 diff，下次退出会重试保存并重新通知。
func _persist_config_to_disk(base_config: Dictionary) -> void:
	var config_manager = ServiceHub.config
	var success = config_manager.save_config(CONFIG_PATH, base_config)
	if success:
		GLogger.info("Saved config to: %s" % CONFIG_PATH, "SettingView")
		%SettingList.sync_applied_config_snapshot()
	else:
		push_error("[SettingView] Failed to save config to: %s" % CONFIG_PATH)

var _snap_tween: Tween = null
# 左侧快速跳转按钮的事件
func _on_button_toggled(_toggled_on: bool, idx: int):
	# 「关于」不是设置分组：切面板后直接返回。
	# 它没有对应的分隔符，继续走下面的滚动定位会算不到目标而空转
	if idx == ABOUT_BTN_INDEX:
		_enter_about()
		return

	_last_group_btn_idx = idx
	# 若当前停在关于页，先播退出动画，结束后再揭示目标分组；否则直接显示并吸附
	if %AboutPage.visible:
		_exit_about(_reveal_group.bind(idx))
	else:
		_show_about(false)
		_reveal_group(idx)

## 揭示指定分组：显示设置列表并吸附滚动到该组（原 _on_button_toggled 内的滚动定位逻辑）
func _reveal_group(idx: int) -> void:
	var target_idx = idx*2
	var c_idx = 0
	
	for node in %SettingList.container.get_children():
		if node is Separator:
			if c_idx == target_idx:
				if _snap_tween:
					_snap_tween.kill()
				_snap_tween = AniMGR.create_managed_tween(self)
				_snap_tween.tween_property(%SettingList, "scroll_vertical", node.position.y + node.size.y, 0.25).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
				_snap_tween.finished.connect(func ():
					_snap_tween = null
					%ShortCutBtns.remove_meta("snaping")
				)
			c_idx += 1

## 切换「设置列表 ↔ 关于页」。
## 两者都是 HBoxC 的直接子节点且都设了 expand，互斥显示即可让 HBoxContainer
## 只给可见的那个分配宽度——左侧 ShortCut 按钮栏因此保持原位，不会被挤压。
func _show_about(is_about: bool) -> void:
	%SettingList.visible = not is_about
	%AboutPage.visible = is_about

## 关于页入场：从右侧滑入 + 淡入；子元素轻微上移错峰增加层次（不改 alpha，避免与整体淡入叠加）
func _enter_about() -> void:
	if %AboutPage.visible:
		return
	_ensure_about_ready()
	_show_about(true)   # setting_list 隐藏、about_page 显示
	AniMGR.animate_fade_slide_in(%AboutPage, _about_slide_offset(), AniMGR.DURATION_NORMAL, "about_enter")
	_stagger_about_children()
	# 版本历史只有远端一个来源（本地快照由 VersionManager 自动接管）。
	# 本次会话还没联网拿到过时（例如关了「启动时自动检查」）静默补拉一次：
	# 不显示「正在检查」，结果由 update_check_finished 统一渲染。
	if not ServiceHub.version.has_fresh_history() and not ServiceHub.version.is_checking():
		ServiceHub.version.check_for_updates()

## 关于页子元素错峰入场（仅位移，不改 alpha）
func _stagger_about_children() -> void:
	# AboutPage 的三个直接子节点：项目头（Project）/ 分隔线（Line）/ 标签页（TabContainer）
	var child_names := ["Project", "Line", "TabContainer"]
	var i := 0
	for child_name in child_names:
		var node := %AboutPage.get_node(child_name) as Control
		node.offset_transform_enabled = true
		node.offset_transform_position = Vector2(0, 40)
		var tw := AniMGR.create_managed_tween(node, "about_child_%d" % i)
		if tw == null:
			i += 1
			continue
		tw.set_ease(AnimationManager.EASING_STANDARD)
		tw.set_trans(Tween.TRANS_CUBIC)
		tw.tween_property(node, "offset_transform_position", Vector2.ZERO, 0.3).set_delay(0.08 * i)
		i += 1

## 关于页整体滑到画面右边缘之外所需的位移。
## 首次显示时容器尚未完成排版、AboutPage 尺寸仍为 0，此时按 HBox 剩余宽度推算其布局矩形
func _about_slide_offset() -> Vector2:
	var page := %AboutPage as Control
	if page.size.x > 1.0 and page.size.y > 1.0:
		return AniMGR.offscreen_right_offset(page, 40.0)
	var box := %SettingView as Control
	var btns := %ShortCutBtns as Control
	var sep: float = float(box.get_theme_constant("separation"))
	var left: float = btns.position.x + btns.size.x + sep
	var right: float = maxf(box.size.x, left + 1.0)
	var xf: Transform2D = box.get_global_transform()
	var min_x: float = INF
	for corner: Vector2 in [Vector2(left, 0.0), Vector2(left, box.size.y), Vector2(right, 0.0), Vector2(right, box.size.y)]:
		min_x = minf(min_x, (xf * corner).x)
	return Vector2(get_viewport_rect().size.x - min_x + 40.0, 0.0)

## 关于页出场：滑出 + 淡出，结束后显示设置列表并回调（p_on_done 通常为揭示目标分组）
func _exit_about(p_on_done: Callable = Callable()) -> void:
	if not %AboutPage.visible:
		if p_on_done.is_valid():
			p_on_done.call()
		return
	var tween := AniMGR.animate_fade_slide_out(%AboutPage, _about_slide_offset(), AniMGR.DURATION_QUICK, "about_exit")
	if tween and tween.is_valid():
		tween.finished.connect(func() -> void:
			%SettingList.visible = true
			ServiceHub.textScroll.resume_page(%SettingList)
			if p_on_done.is_valid():
				p_on_done.call()
		)
	else:
		%SettingList.visible = true
		if p_on_done.is_valid():
			p_on_done.call()

## 从关于页返回上一次停留的分组。
## 直接置 button_pressed 会重新触发 toggled → _on_button_toggled，从而复用那里的
## 滚动吸附与右邻焦点重建，不必在这里重复实现一遍定位逻辑。
func _restore_last_group() -> void:
	var btn := %ShortCutBtns.get_child(_last_group_btn_idx)
	if btn is Button and not (btn as Button).button_pressed:
		(btn as Button).button_pressed = true
	else:
		# 按钮已是按下态则不会触发 toggled，兜底播退出动画并把面板切回去
		_exit_about(func() -> void: _show_about(false))

# 获取当前ui中的配置
func _get_config():
	var config = %SettingList.get_all_settings_as_json()
	return config

## 关于页版本号动态绑定（版本以 VersionManager 读到的 current 为准）。
## 编辑器内运行（F5）时版本文件尚未被发布流程同步，固定显示「开发版本」；
## 导出包仍显示 version_history.json 里的真实版本号。
## 读不到时明确写「版本信息未获取」，不再显示形如 v1.0.0.645 的占位版本号误导玩家。
func _refresh_about_version() -> void:
	var ver_label := %AboutPage.get_node("Project/Info/Version") as Label
	if OS.has_feature("editor"):
		ver_label.text = "开发版本"
		return
	var label := ServiceHub.version.get_version_label()
	ver_label.text = label if not label.is_empty() else "版本信息未获取"

## 刷新关于页全部动态内容：版本号、关于项目正文、更新历史、链接与更新按钮。
## _ready 时调用一次；外部需要时也可再次调用强制刷新。
func refresh_about_page() -> void:
	_refresh_about_version()
	_setup_about_content()

## 构建关于项目的 BBCode（含可点击链接）
func _about_project_bbcode() -> String:
	var lines := PackedStringArray()
	lines.append(I18n.t("Touhou Mix Community Edition 是由 Touhou Mix 的爱好者共同开发的 THMIX 社区版"))
	lines.append(I18n.t("如有问题或者改进建议可在 Github 或在 THMIX QQ群 (β群: 1020610194 γ群: 140497416) 中提出"))
	lines.append(I18n.t("目前项目缺少IOS端的测试及擅长UI设计的成员，如果你对此项目感兴趣，欢迎加入我们~"))
	lines.append("")
	lines.append(I18n.t("项目贡献者: LegendarySHT, YangQwQ"))
	lines.append("")
	lines.append(I18n.t("[b]相关链接[/b]"))
	lines.append(I18n.fmt("[url=%s][color=%s]项目地址[/color][/url]	[url=%s][color=%s]临时官网[/color][/url]", [PROJECT_URL, LINK_COLOR, WEBSITE_URL, LINK_COLOR]))
	return "\n".join(lines)

## 生成可点击的 BBCode 链接（meta_clicked 统一由 _on_link_clicked 处理）
func _license_link(url: String, label: String) -> String:
	return "[url=%s][color=%s]%s[/color][/url]" % [url, LINK_COLOR, I18n.t(label)]


## 链接显示文字为专名（仓库路径/产品名），不做翻译
func _license_link_raw(url: String, label: String) -> String:
	return "[url=%s][color=%s]%s[/color][/url]" % [url, LINK_COLOR, label]

## 构建许可证页的 BBCode。
## 内容刻意内嵌在代码里：导出预设（尤其 Android 的 include_filter）不包含 *.txt，
## 运行时读 res://LICENSE.txt 在发行包里可能读不到，内嵌可保证离线一定有内容。
## 本页是便于查阅的中文摘要，具约束力的条款以各许可证原文、作者规约原文与随附文件为准。
func _license_bbcode() -> String:
	var lines := PackedStringArray()

	# 1) 本项目许可
	lines.append(I18n.t("[b][font_size=34]本项目许可[/font_size][/b]"))
	lines.append(I18n.t("TouHou Mix Community Edition 采用 [b]CC BY-NC-SA 4.0[/b]（知识共享 署名-非商业性使用-相同方式共享 4.0 国际）许可。"))
	lines.append(I18n.t("    • 署名：使用、转载时须保留作者、来源与许可说明"))
	lines.append(I18n.t("    • 非商业性使用：不得将本作品用于商业目的"))
	lines.append(I18n.t("    • 相同方式共享：基于本作品的演绎作品须以相同许可发布"))
	lines.append("    " + _license_link(CC_LICENSE_DEED_URL, "中文条款摘要") + "　" + _license_link(CC_LICENSE_FULL_URL, "许可全文（英文）") + "　" + _license_link(PROJECT_URL, "项目仓库"))
	lines.append(I18n.t("    [color=#8b93a1][i]仓库根目录 LICENSE.txt 附完整许可文本；以上仅为便于阅读的摘要。[/i][/color]"))

	# 2) 第三方开源组件致谢
	lines.append("")
	lines.append(I18n.t("[b][font_size=34]第三方开源组件[/font_size][/b]"))
	lines.append(I18n.t("感谢以下开源项目，各自的版权声明与许可原文见其上游仓库。"))
	lines.append(I18n.t("    • [b]Godot Engine[/b] — MIT · ") + _license_link(GODOT_LICENSE_URL, "许可说明"))
	lines.append(I18n.t("    • [b]MeltySynth[/b]（含 C# Synth、TinySoundFont、SFZero）— MIT · ") + _license_link(MELTYSYNTH_URL, "源码"))
	lines.append(I18n.t("    • [b]miniaudio[/b] — 公有领域（Unlicense）或 MIT-0（二选一） · ") + _license_link(MINIAUDIO_URL, "源码"))
	lines.append(I18n.t("    • [b]stb_vorbis[/b] — MIT 或公有领域（二选一） · ") + _license_link(STB_VORBIS_URL, "源码"))
	lines.append(I18n.t("    • [b]OpenCC[/b]（词典数据）— Apache-2.0 · ") + _license_link(OPENCC_URL, "项目主页"))
	lines.append(I18n.t("    • [b]LiteDB / OpenccNetLib[/b]（.NET 依赖）— MIT · ") + _license_link_raw(LITEDB_URL, "LiteDB"))

	# 3) 内置资源（音源 / 词典 / 社区素材）
	lines.append("")
	lines.append(I18n.t("[b][font_size=34]内置资源[/font_size][/b]"))
	lines.append(I18n.t("    • [b]GeneralUser GS 2.0.2[/b] 音源 — S. Christian Collins，GeneralUser GS License v2.0：允许在软件项目中免费使用、修改与再分发；所含采样沿用各自来源的授权，完整许可文本内嵌于音源文件。 ") + _license_link(GENERALUSER_GS_URL, "项目主页"))
	lines.append(I18n.t("    • [b]OpenCC 词典[/b]（CSharp/ChartDb/dicts/dictionary_maxlength.zstd）— Apache-2.0，用于中文简繁转换与名称规范化。 ") + _license_link(OPENCC_URL, "项目主页"))
	lines.append(I18n.t("    • 游戏内收录的谱面、封面与人声音频由社区作者提供，权利归各自权利人所有。"))

	# 4) 立绘素材（dairi 的免费素材利用规约）
	lines.append("")
	lines.append(I18n.t("[b][font_size=34]立绘素材（dairi）[/font_size][/b]"))
	lines.append(I18n.t("内置角色立绘作者为 [b]dairi[/b]，按其公开的免费素材利用规约使用。"))
	lines.append("    " + _license_link(DAIRI_PIXIV_URL, "Pixiv 主页") + "　" + _license_link(DAIRI_NICO_URL, "niconico（素材差分）") + "　" + _license_link(DAIRI_FANBOX_URL, "FANBOX") + "　" + _license_link(DAIRI_SKEB_URL, "Skeb"))

	# 5) 原项目 Touhou Mix（与「东方 Project 原作」区分开）
	lines.append("")
	lines.append(I18n.t("[b][font_size=34]原项目[/font_size][/b]"))
	lines.append(I18n.t("本作是 [b]Touhou Mix[/b] 的社区版本，原项目公开仓库：") + _license_link_raw(ORIGINAL_PROJECT_URL, "DotLab/TouhouMix") + I18n.t("。"))

	# 6) 东方 Project 原作版权声明与侵权反馈
	lines.append("")
	lines.append(I18n.t("[b][font_size=34]关于原作[/font_size][/b]"))
	lines.append(I18n.t("本作是爱好者制作的非官方二次创作作品，与上海爱丽丝幻乐团（ZUN）及任何官方机构无关联。"))
	lines.append(I18n.t("「东方 Project」系列原作的游戏、角色、音乐及相关素材，著作权归上海爱丽丝幻乐团及各权利方所有，本项目不主张任何权利。"))
	lines.append(I18n.t("如认为本作收录的内容涉及侵权或授权信息有误，请通过 ") + _license_link(PROJECT_URL, "GitHub 项目仓库") + I18n.t(" 或 THMIX QQ 群（β群: 1020610194 γ群: 140497416）联系我们，我们会及时处理。"))
	lines.append("")
	lines.append(I18n.t("[color=#8b93a1][i]本页为授权信息摘要，不具有法律效力；完整条款以各许可证原文、作者规约原文与随附文件为准。[/i][/color]"))
	return "\n".join(lines)

## 绑定关于页各 RichTextLabel 的动态内容与链接点击、检查更新按钮。
## 外观/滚动/字号/布局等静态属性全部在 SettingView.tscn 中定义，代码不覆盖。
func _setup_about_content() -> void:
	# 关于项目
	_bind_link_signal(%AboutProjectText)
	%AboutProjectText.text = _about_project_bbcode()

	# 许可证（项目许可 / 第三方致谢 / 内置资源 / 立绘规约 / 原项目 / 原作声明，内容内嵌不读文件）
	_bind_link_signal(%LicenseText)
	%LicenseText.text = _license_bbcode()

	# 版本历史
	_bind_link_signal(%VersionHistoryText)
	%VersionHistoryText.text = _history_bbcode()

	# 检查更新
	if %ManualUpdateBtn and not %ManualUpdateBtn.pressed.is_connected(_on_manual_update_pressed):
		%ManualUpdateBtn.pressed.connect(_on_manual_update_pressed)
	if %DownloadUpdateBtn and not %DownloadUpdateBtn.pressed.is_connected(_on_download_update_pressed):
		%DownloadUpdateBtn.pressed.connect(_on_download_update_pressed)
	if %AutoUpdateBtn and not %AutoUpdateBtn.toggled.is_connected(_on_auto_update_toggled):
		%AutoUpdateBtn.toggled.connect(_on_auto_update_toggled)
	# 结果信号常驻监听：启动时的自动检查也能在这里回显
	if not ServiceHub.version.update_check_finished.is_connected(_on_update_check_finished):
		ServiceHub.version.update_check_finished.connect(_on_update_check_finished)
	if not EvtBus.config_changed.is_connected(_on_update_config_changed):
		EvtBus.config_changed.connect(_on_update_config_changed)
	_sync_auto_update_toggle()

	# 重新进入关于页时回显本次会话内的上一次检查结果
	var last_result := ServiceHub.version.get_last_result()
	if last_result.is_empty():
		_set_update_status("")
		_set_download_visible(false)
	else:
		_render_update_result(last_result)

## 统一配置 RichTextLabel：只负责行为（[url] 点击），
## 富文本/滚动/字号/布局等静态属性全部在 SettingView.tscn 中定义。
func _bind_link_signal(rt: RichTextLabel) -> void:
	if not rt.meta_clicked.is_connected(_on_link_clicked):
		rt.meta_clicked.connect(_on_link_clicked)

## 点击富文本里的 [url] 链接：交给系统浏览器打开
func _on_link_clicked(meta: Variant) -> void:
	var url := str(meta).strip_edges()
	if url.is_empty():
		return
	var err := OS.shell_open(url)
	if err != OK:
		GLogger.warning("打开链接失败(%d): %s" % [err, url], "SettingView")

## 生成版本历史的 BBCode。
## 没有数据时明确说明未获取（而不是退回到内置的旧版本条目），并区分「网络没通」与
## 「服务端清单里还没有 history」两种成因，避免玩家以为是自己的网络问题。
func _history_bbcode() -> String:
	var entries: Array = ServiceHub.version.get_history(true)
	if entries.is_empty():
		if ServiceHub.version.get_last_result().get("ok", false):
			return I18n.t("[b]暂无版本记录[/b]\n\n[color=#8b93a1]更新检查已成功，但服务端清单暂未提供发布记录；发版后会自动出现。[/color]")
		return I18n.t("[b]未能获取版本信息[/b]\n\n[color=#8b93a1]版本记录需要联网获取。请检查网络后点击上方「手动检查更新」重试。[/color]")
	var blocks := PackedStringArray()
	for entry in entries:
		if entry is Dictionary:
			blocks.append(_history_entry_bbcode(entry))
	if ServiceHub.version.history_is_cached():
		blocks.append(I18n.fmt("[color=#8b93a1][i]以上为本地缓存（最近同步：%s），联网后会自动刷新。[/i][/color]", [_format_history_cached_at()]))
	return "\n\n".join(blocks)

## 缓存快照时间转本地时间文本（unix 秒 → "YYYY-MM-DD HH:MM"）
func _format_history_cached_at() -> String:
	var ts := ServiceHub.version.get_history_cached_at()
	if ts <= 0:
		return I18n.t("时间未知")
	return TimeFormat.format_local(ts, false)

## 单条版本记录：标题 版本号 / 更新内容 / 发布频道 时间 / 下载链接
func _history_entry_bbcode(entry: Dictionary) -> String:
	var title := str(entry.get("title", "")).strip_edges()
	var ver := str(entry.get("version", "")).strip_edges()
	var channel := str(entry.get("channel", "")).strip_edges()
	var date := str(entry.get("date", "")).strip_edges()
	var download := str(entry.get("download_url", "")).strip_edges()
	var changes: Array = entry.get("changes", [])

	var lines := PackedStringArray()
	# 1) 标题 版本号
	var head := ""
	if not title.is_empty():
		head += "[b][font_size=34]%s[/font_size][/b]" % title
	if not ver.is_empty():
		if not head.is_empty():
			head += "    "
		head += "[color=#8b93a1][font_size=28]v%s[/font_size][/color]" % ver
	if not head.is_empty():
		lines.append(head)
	# 2) 更新内容
	if changes is Array and not changes.is_empty():
		for c in changes:
			lines.append("    • %s" % str(c))
	# 3) 发布频道 时间
	var meta_parts := PackedStringArray()
	if not channel.is_empty():
		meta_parts.append(I18n.fmt("发布频道：%s", [_channel_label(channel)]))
	if not date.is_empty():
		meta_parts.append(I18n.fmt("时间：%s", [date]))
	if not meta_parts.is_empty():
		lines.append("[color=#8b93a1][i]%s[/i][/color]" % "　　".join(meta_parts))
	# 4) 下载链接（可点击）
	if not download.is_empty():
		lines.append(I18n.fmt("[url=%s][color=%s]下载链接[/color][/url]", [download, LINK_COLOR]))
	return "\n".join(lines)

## 发布频道值转中文标签（未知值原样返回）
func _channel_label(channel: String) -> String:
	match channel.to_lower():
		"stable", "release", "lts":
			return I18n.t("稳定版")
		"beta":
			return I18n.t("测试版")
		"alpha":
			return I18n.t("内测版")
		"dev", "nightly", "snapshot":
			return I18n.t("开发版")
		_:
			return channel

## 「手动检查更新」按钮
func _on_manual_update_pressed() -> void:
	if ServiceHub.version.is_checking():
		return
	_set_update_status(I18n.t("正在检查更新…"))
	_set_update_buttons_busy(true)
	ServiceHub.version.check_for_updates()

## 「启动时自动检查」开关：关闭后下次启动不再联网检查。
## 该设置项已从常规设置页移出、由本页独占，没有 SettingItem 帮忙改 _pending_config，
## 因此这里手动写入待保存队列：退出设置页时随其它改动一起 diff 落盘。
## 只调 set_value_and_notify 只会改运行时内存，重启后会丢失。
func _on_auto_update_toggled(on: bool) -> void:
	var value := 1 if on else 0
	ServiceHub.config.set_value_and_notify("auto_check_update", value)
	%SettingList.mark_pending_value("auto_check_update", value)
	if on:
		_on_manual_update_pressed()

## 检查结束统一入口（启动自动检查 / 手动检查共用）
func _on_update_check_finished(result: Dictionary) -> void:
	_set_update_buttons_busy(false)
	_render_update_result(result)
	# 检查成功时远端历史可能刚到手（首次进入关于页 / 之前只有缓存或空），需要重渲染
	if result.get("ok", false) and _about_ready and %VersionHistoryText:
		%VersionHistoryText.text = _history_bbcode()

## 把检查结果映射到状态文案与「前往下载」按钮
func _render_update_result(result: Dictionary) -> void:
	if result.is_empty():
		_set_update_status("")
		_set_download_visible(false)
		return

	if not result.get("ok", false):
		var reason := str(result.get("reason", ""))
		if reason == "busy":
			_set_update_status(I18n.t("正在检查更新…"))
			_set_update_buttons_busy(true)
			return
		_set_update_status(I18n.fmt("检查更新失败：%s", [_friendly_update_reason(reason)]))
		_set_download_visible(false)
		return

	if not result.get("has_update", false):
		if str(result.get("reason", "")) == "platform_not_listed":
			_set_update_status(I18n.t("当前平台暂无可用更新"))
		else:
			var current := str(result.get("current", ""))
			if current.is_empty():
				_set_update_status(I18n.t("已是最新版本"))
			else:
				_set_update_status(I18n.fmt("已是最新版本（v%s）", [current]))
		_set_download_visible(false)
		return

	var status := I18n.fmt("发现新版本：v%s", [str(result.get("latest", ""))])
	if result.get("forced", false):
		status += I18n.t("（当前版本已不再支持，请尽快更新）")
	_set_update_status(status)
	_pending_download_urls = _collect_download_urls(result)
	_set_download_visible(not _pending_download_urls.is_empty())

## 主下载地址 + 镜像（均已在 VersionManager 侧过滤为 HTTPS）
func _collect_download_urls(result: Dictionary) -> PackedStringArray:
	var urls := PackedStringArray()
	var entry: Variant = result.get("latest_entry", {})
	if not (entry is Dictionary):
		return urls
	var primary := str(entry.get("url", "")).strip_edges()
	if not primary.is_empty():
		urls.append(primary)
	var mirrors: Variant = entry.get("mirrors", [])
	if mirrors is Array:
		for mirror in mirrors:
			var url := str(mirror).strip_edges()
			if not url.is_empty() and not urls.has(url):
				urls.append(url)
	return urls

## 「前往下载」：按主地址→镜像顺序尝试，交给系统浏览器/下载管理器
func _on_download_update_pressed() -> void:
	for url in _pending_download_urls:
		if OS.shell_open(url) == OK:
			return
	GLogger.warning("打开更新下载链接失败（全部地址不可用）", "SettingView")
	_set_update_status(I18n.t("无法打开下载链接，请手动访问项目发布页"))

func _friendly_update_reason(reason: String) -> String:
	match reason:
		"disabled":
			return I18n.t("在线更新尚未配置")
		"invalid_manifest_url":
			return I18n.t("更新地址无效")
		"invalid_json":
			return I18n.t("更新清单格式错误")
	if reason.begins_with("HTTP "):
		return I18n.fmt("服务暂不可用（%s）", [reason])
	if reason.begins_with("request_failed"):
		return I18n.t("网络请求发送失败")
	if reason.begins_with("manifest_"):
		return I18n.t("更新清单内容异常")
	return reason if not reason.is_empty() else I18n.t("未知错误")

func _set_update_status(text: String) -> void:
	if %UpdateStatusText:
		%UpdateStatusText.text = text

func _set_update_buttons_busy(busy: bool) -> void:
	if %ManualUpdateBtn:
		%ManualUpdateBtn.disabled = busy

func _set_download_visible(_is_visible: bool) -> void:
	%DownloadUpdateBtn.visible = _is_visible

## 常规设置里的同名开关改动时，保持关于页开关同步（set_pressed_no_signal 不会反向触发）
func _on_update_config_changed(key: String, _value: Variant) -> void:
	if key == "auto_check_update":
		_sync_auto_update_toggle()

## 用配置文件的值回填开关，且不触发 toggled（避免每次进入关于页都主动联网）
func _sync_auto_update_toggle() -> void:
	%AutoUpdateBtn.set_pressed_no_signal(ServiceHub.config.get_int("auto_check_update", 1) == 1)

## 获取特定设置的值
## 此方法由其他模块（如TrackView、PlayView）调用，用于查询当前设置值
## 优先从 SettingList 的 _pending_config 读取（包含本次会话的修改），未命中则回退到配置文件
func get_setting_value(setting_id: String) -> Variant:
	if %SettingList == null:
		push_warning("[SettingView] SettingList not initialized when querying: %s" % setting_id)
		return null

	# 优先从待保存配置中读取（已转换好类型）
	var pending_value = %SettingList.get_setting_value(setting_id)
	if pending_value != null:
		return pending_value

	# 回退：从配置文件读取
	var config_path = CONFIG_PATH if FileAccess.file_exists(CONFIG_PATH) else DEFAULT_CONFIG_PATH
	var ini_config = ServiceHub.config.load_config(config_path)
	if not ini_config.is_empty():
		var settings_dict = SettingsMapper.ini_to_settings(ini_config)
		if settings_dict.has(setting_id):
			var value_str = settings_dict[setting_id]
			# 根据类型转换值
			match setting_id:
				"default_midi_volume", "default_vocal_volume", "audio_sync_threshold":
					if value_str.is_valid_int():
						return int(value_str)
			return value_str

	GLogger.warning("Setting not found: %s" % setting_id, "SettingView")
	return null

func switch_page(direction: int = 0):
	var op: bool = true
	var wid = %SettingView.size.x + 600
	if direction == -1:
		op = false
		# 显示前先放到当前视图宽度对应的屏外位置，避免宽视口下初始偏移不足而露出内容
		%ResourceView.position = Vector2(-wid, 0)
		%ResourceView.visible = true
		ServiceHub.textScroll.resume_page(%ResourceView)
		# 提前触发构建：页面在左滑入时就已经有内容，不会滑到一半才开始加载卡片
		%ResourceView.on_entered()
	else:
		%SettingView.visible = true
		ServiceHub.textScroll.resume_page(%SettingView)
	AniMGR.animate_position(%SettingView, Vector2(wid * 1 if not op else 0, 0), 0.5, "SV_PAGE_SW_1")
	await AniMGR.animate_position(%ResourceView, Vector2(-wid * 1 if op else 0, 0), 0.5, "SV_PAGE_SW_2").finished

	%SettingView.visible = op
	%ResourceView.visible = not op
	if op:
		ServiceHub.textScroll.suspend_page(%ResourceView)
		%ResourceView.on_exited_to_setting_list()
	else:
		ServiceHub.textScroll.suspend_page(%SettingView)

func has_pending_changes() -> bool:
	return %SettingList and %SettingList.has_pending_changes()

func switch_page_instant() -> void:
	%SettingView.visible = true
	ServiceHub.textScroll.resume_page(%SettingView)
	%ResourceView.visible = false
	ServiceHub.textScroll.suspend_page(%ResourceView)
	%ResourceView.on_exited_to_setting_list()

## 返回处理：ResourceView 子页面可见时先切回设置主页（Esc / Android 返回键调用）
## 返回 true 表示已消费返回事件，上层不应再执行 go_back
func handle_back_request() -> bool:
	if %ResourceView and %ResourceView.visible and not %SettingView.visible:
		EvtBus.page_right.emit()
		return true
	# 关于页可见时，返回键先回设置列表（还原进入前的分组），而不是直接退出设置
	if %AboutPage and %AboutPage.visible:
		_restore_last_group()
		return true
	return false
