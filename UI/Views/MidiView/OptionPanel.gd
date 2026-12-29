extends Control

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

const MODE_NORMAL_ID: int = 0
const MODE_AUTO_ID: int = 1

# 难度预设：difficulty_id → {setting_id: value}（Custom 不在此表中，沿用配置现有值）
const DIFFICULTY_PRESETS: Dictionary = {
	0: {"max_simultaneous_blocks": 2, "min_tap_interval": 0.3, "min_touch_cooldown_time": 0.3, "max_touch_move_speed": 800, "max_block_coalesce_time": 5},
	1: {"max_simultaneous_blocks": 2, "min_tap_interval": 0.15, "min_touch_cooldown_time": 0.15, "max_touch_move_speed": 1200, "max_block_coalesce_time": 8},
	2: {"max_simultaneous_blocks": 3, "min_tap_interval": 0.15, "min_touch_cooldown_time": 0.1, "max_touch_move_speed": 99999, "max_block_coalesce_time": 12},
	3: {"max_simultaneous_blocks": 8, "min_tap_interval": 0.0, "min_touch_cooldown_time": 0.0, "max_touch_move_speed": 99999, "max_block_coalesce_time": 0},
}
const DIFFICULTY_CUSTOM_ID: int = 4
const DIFFICULTY_CFG_KEY: String = "difficulty"
const LIMIT_CFG_KEY: String = "limit_mode"

var _is_syncing_mode_ui: bool = false
var _is_syncing_difficulty_ui: bool = false
var _is_syncing_limit_ui: bool = false

func _ready():
	# 连接选项卡按钮
	for i in %OptTabBtns.get_children():
		if i is Button:
			i.toggled.connect(_on_button_toggled.bind(i))
			i.focus_entered.connect(func ():
				if not i.button_pressed:
					i.button_pressed = true
			)
	
	for i in [%ModeSelect, %LimitSelect, %GameModeSelect, %DifficultySelect]:
		i.get_popup().about_to_popup.connect(_on_popup_menu_popup.bind(i.get_popup()))

	_sync_mode_from_config()
	_sync_difficulty_from_config()
	_sync_limit_from_config()
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	refresh_layout()


func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)


## 应用 Shader Gradient 毛玻璃主题样式并随主题刷新
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var glass_bg := Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48)
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)

	# 右侧选项面板玻璃底
	var sb := StyleBoxFlat.new()
	sb.bg_color = glass_bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.36)
	sb.shadow_size = 16
	sb.shadow_offset = Vector2(0, 4)
	add_theme_stylebox_override("panel", sb)

	# 汇总行配色
	var total_lbl := get_node("OptTabs/RankPanel/Total") as Label
	if total_lbl.has_method("set_locked_color"):
		total_lbl.call("set_locked_color", secondary)
	else:
		total_lbl.add_theme_color_override("font_color", secondary)
	for i in %OptTabBtns.get_children():
		if not i is Button:
			continue
		var btn := i as Button
		btn.add_theme_stylebox_override("normal", _tab_box(light, false, false))
		btn.add_theme_stylebox_override("hover", _tab_box(light, true, false))
		btn.add_theme_stylebox_override("pressed", _tab_box(light, false, true))
		btn.add_theme_stylebox_override("hover_pressed", _tab_box(light, true, true))
		var focus := _tab_box(light, false, false)
		focus.draw_center = false
		focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
		focus.set_border_width_all(2)
		btn.add_theme_stylebox_override("focus", focus)
		btn.add_theme_color_override("icon_normal_color", secondary)
		btn.add_theme_color_override("icon_hover_color", primary)
		btn.add_theme_color_override("icon_pressed_color", accent_text)
		btn.add_theme_color_override("icon_hover_pressed_color", accent_text)
		btn.add_theme_color_override("icon_focus_color", accent_text)

	# 难度/模式选项按钮样式
	for ob in [%DifficultySelect, %LimitSelect, %ModeSelect, %GameModeSelect]:
		_style_option_button(ob as OptionButton)

	var fail_lbl := get_node("OptTabs/FailMessage") as Label
	fail_lbl.add_theme_color_override("font_color", GlassStyle.text_dim())


## 当前界面布局缩放基准
func _layout_k() -> float:
	return ThemeMGR.get_design_scale(get_viewport_rect().size)

## 响应布局变化时刷新右侧面板排版
func refresh_layout() -> void:
	_apply_layout()

## 应用右侧面板布局：页签条高度、第二页选项按钮高度/宽度与内边距
func _apply_layout() -> void:
	var k := _layout_k()
	# 缩放相关字体与控件内边距
	var total_lbl_font := get_node("OptTabs/RankPanel/Total") as Label
	GlassStyle.apply_font(total_lbl_font, "label", maxi(1, roundi(16.0 * k)))
	if total_lbl_font.has_method("refresh"):
		total_lbl_font.call("refresh")
	GlassStyle.apply_font(%DifficultySelect, "medium", maxi(1, roundi(24.0 * k)))
	for ob in [%LimitSelect, %ModeSelect, %GameModeSelect]:
		GlassStyle.apply_font(ob as Control, "medium", maxi(1, roundi(18.0 * k)))
	var fail_font := get_node("OptTabs/FailMessage") as Label
	GlassStyle.apply_font(fail_font, "medium", maxi(1, roundi(28.0 * k)))
	for child in %OptTabBtns.get_children():
		if child is Button:
			for state in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
				var tab_sb := (child as Button).get_theme_stylebox(state) as StyleBoxFlat
				if tab_sb != null:
					tab_sb.content_margin_left = 10.0 * k
					tab_sb.content_margin_right = 10.0 * k
					tab_sb.content_margin_top = 6.0 * k
					tab_sb.content_margin_bottom = 6.0 * k
	for ob in [%DifficultySelect, %LimitSelect, %ModeSelect, %GameModeSelect]:
		for state in ["normal", "hover", "pressed", "focus"]:
			var opt_sb := (ob as Button).get_theme_stylebox(state) as StyleBoxFlat
			if opt_sb != null:
				opt_sb.content_margin_left = 14.0 * k
				opt_sb.content_margin_right = 14.0 * k
				opt_sb.content_margin_top = 6.0 * k
				opt_sb.content_margin_bottom = 6.0 * k
	var tab_h := 88.0 * k
	var tab_btns := %OptTabBtns as Control
	tab_btns.custom_minimum_size.y = tab_h
	tab_btns.offset_bottom = tab_h
	for child in %OptTabBtns.get_children():
		if child is Button:
			(child as Button).add_theme_constant_override("icon_max_width", roundi(64.0 * k))
	var tabs := %OptTabs as TabContainer
	tabs.custom_minimum_size = Vector2.ZERO
	if %OptTabBtns.visible:
		tabs.offset_top = tab_h
	var tabs_sb := tabs.get_theme_stylebox("panel") as StyleBoxEmpty
	if tabs_sb != null:
		tabs_sb.content_margin_top = 28.0 * k
		tabs_sb.content_margin_bottom = 16.0 * k
	# 排行榜顶部汇总行在页签条与列表之间垂直居中，列表边距随基准高度缩放
	var total_lbl := get_node("OptTabs/RankPanel/Total") as Label
	total_lbl.offset_transform_enabled = false
	total_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	var score_list := get_node("OptTabs/RankPanel/ScoreList") as ScrollContainer
	var score_sb := score_list.get_theme_stylebox("panel").duplicate() as StyleBox
	score_sb.content_margin_left = 24.0 * k
	score_sb.content_margin_top = 32.0 * k
	score_sb.content_margin_right = 24.0 * k
	score_sb.content_margin_bottom = 8.0 * k
	score_list.add_theme_stylebox_override("panel", score_sb)
	var hflow := get_node("OptTabs/ModePanel/HFlowC") as HFlowContainer
	hflow.alignment = FlowContainer.ALIGNMENT_BEGIN
	hflow.add_theme_constant_override("h_separation", roundi(12.0 * k))
	hflow.add_theme_constant_override("v_separation", roundi(12.0 * k))
	# 第二页面板内容留白与按钮网格随基准高度缩放
	var mode_panel := get_node("OptTabs/ModePanel") as PanelContainer
	var mode_sb := mode_panel.get_theme_stylebox("panel").duplicate() as StyleBox
	mode_sb.content_margin_left = 28.0 * k
	mode_sb.content_margin_right = 28.0 * k
	mode_sb.content_margin_top = 20.0 * k
	mode_sb.content_margin_bottom = 20.0 * k
	mode_panel.add_theme_stylebox_override("panel", mode_sb)
	if not hflow.resized.is_connected(_apply_option_grid):
		hflow.resized.connect(_apply_option_grid)
	_apply_option_grid()
	_apply_option_grid.call_deferred()
	# 评论页顶部/底部行与失败提示按比例缩放
	for row_path in ["OptTabs/CommentPanel/Top", "OptTabs/CommentPanel/Bottom"]:
		var row := get_node(row_path) as Control
		row.custom_minimum_size.y = 72.0 * k
	var top_row := get_node("OptTabs/CommentPanel/Top") as Control
	top_row.add_theme_constant_override("separation", roundi(10.0 * k))
	var top_label := get_node("OptTabs/CommentPanel/Top/Label") as Control
	top_label.custom_minimum_size = Vector2(250.0 * k, 0.0)
	top_label.add_theme_font_size_override("font_size", maxi(1, roundi(24.0 * k)))
	for path in ["OptTabs/CommentPanel/Top/Like", "OptTabs/CommentPanel/Top/Dislike"]:
		var like_btn := get_node(path) as Button
		like_btn.custom_minimum_size = Vector2(120.0 * k, 48.0 * k)
		like_btn.add_theme_constant_override("icon_max_width", roundi(28.0 * k))
		like_btn.add_theme_font_size_override("font_size", maxi(1, roundi(20.0 * k)))
	for path in ["OptTabs/CommentPanel/Top/PadL", "OptTabs/CommentPanel/Top/PadR", "OptTabs/CommentPanel/Bottom/PadL", "OptTabs/CommentPanel/Bottom/PadR"]:
		var pad := get_node(path) as Control
		pad.custom_minimum_size.x = 14.0 * k
	var bottom_row := get_node("OptTabs/CommentPanel/Bottom") as Control
	bottom_row.add_theme_constant_override("separation", roundi(16.0 * k))
	var line_edit := get_node("OptTabs/CommentPanel/Bottom/LineEdit") as LineEdit
	line_edit.custom_minimum_size.y = 50.0 * k
	line_edit.add_theme_font_size_override("font_size", maxi(1, roundi(18.0 * k)))
	var send_btn := get_node("OptTabs/CommentPanel/Bottom/Button") as Button
	send_btn.custom_minimum_size = Vector2(104.0 * k, 48.0 * k)
	send_btn.add_theme_font_size_override("font_size", maxi(1, roundi(22.0 * k)))
	var fail_lbl := get_node("OptTabs/FailMessage") as Control
	fail_lbl.custom_minimum_size.x = 600.0 * k
	fail_lbl.offset_transform_position = Vector2(0.0, -50.0 * k)
	_style_option_popups()


func _tab_box(light: bool, hover: bool, pressed: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	var accent := GlassStyle.accent_fill("violet")
	if pressed:
		sb.bg_color = Color(accent.r, accent.g, accent.b, 0.20 if light else 0.24)
		sb.border_color = Color(accent.r, accent.g, accent.b, 0.55)
	else:
		sb.bg_color = Color(1, 1, 1, 0.30 if hover else 0.12) if light else Color(1, 1, 1, 0.09 if hover else 0.04)
		sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	var k := _layout_k()
	sb.content_margin_left = 10.0 * k
	sb.content_margin_top = 6.0 * k
	sb.content_margin_right = 10.0 * k
	sb.content_margin_bottom = 6.0 * k
	return sb


## 选项按钮固定两列等宽铺开，并限制选中项图标尺寸避免溢出
func _apply_option_grid() -> void:
	if not is_inside_tree():
		return
	var k := _layout_k()
	var hflow := get_node("OptTabs/ModePanel/HFlowC") as HFlowContainer
	var gap := 12.0 * k
	var avail := hflow.size.x
	if avail <= 1.0:
		var mode_panel := get_node("OptTabs/ModePanel") as PanelContainer
		avail = mode_panel.size.x - 56.0 * k
	if avail <= 1.0:
		avail = size.x - 56.0 * k
	var col_w := 0.0
	if avail > gap:
		col_w = floorf((avail - gap) * 0.5)
	for ob in [%DifficultySelect, %LimitSelect, %ModeSelect, %GameModeSelect]:
		var btn := ob as OptionButton
		if col_w > 0.0:
			btn.custom_minimum_size = Vector2(col_w, 64.0 * k)
			btn.custom_maximum_size = Vector2(col_w, 64.0 * k)
		else:
			btn.custom_minimum_size = Vector2(0.0, 64.0 * k)
			btn.custom_maximum_size = Vector2(99999.0, 64.0 * k)
		btn.add_theme_constant_override("icon_max_width", roundi(36.0 * k))
		btn.clip_text = true


## 下拉弹出菜单沿用按钮字号与字体，避免回落到主题默认大字号
func _style_option_popups() -> void:
	var k := _layout_k()
	var icon_w := roundi(32.0 * k)
	var entries := [
		[%DifficultySelect, 24.0],
		[%LimitSelect, 18.0],
		[%ModeSelect, 18.0],
		[%GameModeSelect, 18.0],
	]
	for entry in entries:
		var btn := entry[0] as OptionButton
		var popup := btn.get_popup()
		GlassStyle.apply_popup_font(popup, "medium", maxi(1, roundi(float(entry[1]) * k)))
		popup.add_theme_constant_override("icon_max_width", icon_w)

func _style_option_button(btn: OptionButton) -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var accent := GlassStyle.accent_fill("violet")
	var glass_bg := Color(1, 1, 1, 0.45) if light else Color(0.031, 0.035, 0.051, 0.40)
	var border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var hover_bg := Color(1, 1, 1, 0.65) if light else Color(1, 1, 1, 0.10)
	var normal := StyleBoxFlat.new()
	normal.bg_color = glass_bg
	normal.border_color = border
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(4)
	var k := _layout_k()
	normal.content_margin_left = 14.0 * k
	normal.content_margin_right = 14.0 * k
	normal.content_margin_top = 6.0 * k
	normal.content_margin_bottom = 6.0 * k
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = hover_bg
	hover.border_color = Color(accent.r, accent.g, accent.b, 0.55)
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.22 if light else 0.26)
	var focus := normal.duplicate() as StyleBoxFlat
	focus.draw_center = false
	focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
	focus.set_border_width_all(2)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("focus", focus)
	for color_key in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		btn.add_theme_color_override(color_key, primary)

func _sync_mode_from_config() -> void:
	var is_auto := ServiceHub.config.get_int("auto_mode") == 1
	var target_id := MODE_AUTO_ID if is_auto else MODE_NORMAL_ID
	var target_index: int = %ModeSelect.get_item_index(target_id)

	if target_index < 0:
		target_index = 0

	_is_syncing_mode_ui = true
	%ModeSelect.select(target_index)
	_is_syncing_mode_ui = false

func _on_mode_selected(index: int) -> void:
	if _is_syncing_mode_ui:
		return

	var selected_id: int = %ModeSelect.get_item_id(index)
	var is_auto := selected_id == MODE_AUTO_ID
	var value := 1 if is_auto else 0

	ServiceHub.config.set_value_and_notify("auto_mode", value)
	var save_ok := ServiceHub.config.save_config(ConfigManager.USER_CONFIG_PATH)
	if not save_ok:
		GLogger.warning("Failed to persist Playback.auto_mode to user config", "OptionUI")
	else:
		GLogger.info("Playback.auto_mode set to %d" % value, "OptionUI")

## 从配置恢复难度 OptionButton 选中态
func _sync_difficulty_from_config() -> void:
	var difficulty_id := ServiceHub.config.get_int(DIFFICULTY_CFG_KEY, 1)
	var idx: int = %DifficultySelect.get_item_index(difficulty_id)
	if idx < 0:
		idx = 1  # 回退 Normal
	_is_syncing_difficulty_ui = true
	%DifficultySelect.select(idx)
	_is_syncing_difficulty_ui = false

## 难度切换：写预设值到配置 + 锁定设置项（Custom 仅解锁，不覆盖值）
func _on_difficulty_selected(index: int) -> void:
	if _is_syncing_difficulty_ui:
		return
	var difficulty_id: int = %DifficultySelect.get_item_id(index)
	# 先写 5 个预设值（触发 KeySequenceManager 运行时更新），最后写 difficulty
	# 保证 SettingList 的 difficulty 监听器触发时 5 个值已就位
	if difficulty_id != DIFFICULTY_CUSTOM_ID:
		var preset: Dictionary = DIFFICULTY_PRESETS.get(difficulty_id, {})
		for setting_id in preset:
			var mapping = SettingsMapper.mappings.get(setting_id)
			if mapping == null:
				continue
			ServiceHub.config.set_value_and_notify(mapping.key, preset[setting_id])
	ServiceHub.config.set_value_and_notify(DIFFICULTY_CFG_KEY, difficulty_id)
	var save_ok := ServiceHub.config.save_config(ConfigManager.USER_CONFIG_PATH)
	if not save_ok:
		GLogger.warning("Failed to persist difficulty to user config", "OptionUI")
	else:
		GLogger.info("Difficulty set to %d" % difficulty_id, "OptionUI")

# 修改popupmenu的弹出位置
func _on_popup_menu_popup(popup_menu: PopupMenu) -> void:
	await get_tree().process_frame
	popup_menu.position.y += 20
	popup_menu.position.x -= 60

## 选项卡切换回调
func _on_button_toggled(toggle_on, button):
	
	if toggle_on:
		var t_page = %OptTabs.get_child(button.get_index())
		if t_page.visible:
			return
		t_page.visible = true
		AniMGR.animate_fade_in(t_page, 0.2, "tabSwitch")


func _on_game_mode_selected(_index: int) -> void:
	pass # Replace with function body.

## 从配置恢复 Limit OptionButton 选中态
func _sync_limit_from_config() -> void:
	var limit_id := ServiceHub.config.get_int(LIMIT_CFG_KEY, 0)
	var idx: int = %LimitSelect.get_item_index(limit_id)
	if idx < 0:
		idx = 0  # 回退无限制
	_is_syncing_limit_ui = true
	%LimitSelect.select(idx)
	_is_syncing_limit_ui = false

## Limit 切换：写入配置（PlayView 开局时读取并生效）
func _on_limit_selected(index: int) -> void:
	if _is_syncing_limit_ui:
		return
	var selected_id: int = %LimitSelect.get_item_id(index)
	ServiceHub.config.set_value_and_notify(LIMIT_CFG_KEY, selected_id)
	var save_ok := ServiceHub.config.save_config(ConfigManager.USER_CONFIG_PATH)
	if not save_ok:
		GLogger.warning("Failed to persist limit mode to user config", "OptionUI")
	else:
		GLogger.info("Limit mode set to %d" % selected_id, "OptionUI")
