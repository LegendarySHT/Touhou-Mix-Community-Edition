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
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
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

	# 页签图标按钮
	GlassStyle.apply_font(get_node("OptTabs/RankPanel/Total") as Label, "label", 16)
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

	# 难度/模式选项按钮
	GlassStyle.apply_font(%DifficultySelect, "medium", 24)
	for ob in [%LimitSelect, %ModeSelect, %GameModeSelect]:
		GlassStyle.apply_font(ob as Control, "medium", 18)
	for ob in [%DifficultySelect, %LimitSelect, %ModeSelect, %GameModeSelect]:
		_style_option_button(ob as OptionButton)

	var total_lbl := get_node_or_null("OptTabs/RankPanel/Total") as Label
	if total_lbl:
		total_lbl.add_theme_color_override("font_color", secondary)
	var fail_lbl := get_node_or_null("OptTabs/FailMessage") as Label
	if fail_lbl:
		GlassStyle.apply_font(fail_lbl, "medium", 28)
		fail_lbl.add_theme_color_override("font_color", GlassStyle.text_dim())
	_apply_ui_scale_layout()


## 右侧面板随 UI 缩放：页签条加高、第二页选项按钮高度/宽度与内边距同步放大
func _apply_ui_scale_layout() -> void:
	var f: float = GlassStyle.ui_scale()
	var tab_h := roundf(88.0 * f)
	var tab_btns := %OptTabBtns as Control
	tab_btns.custom_minimum_size.y = tab_h
	tab_btns.offset_bottom = tab_h
	var tabs := %OptTabs as TabContainer
	if %OptTabBtns.visible:
		tabs.offset_top = tab_h
	var tabs_sb := tabs.get_theme_stylebox("panel") as StyleBoxEmpty
	if tabs_sb != null:
		tabs_sb.content_margin_top = roundf(28.0 * f)
		tabs_sb.content_margin_bottom = roundf(16.0 * f)
	var hflow := get_node_or_null("OptTabs/ModePanel/HFlowC") as HFlowContainer
	if hflow != null:
		hflow.alignment = FlowContainer.ALIGNMENT_BEGIN
		hflow.add_theme_constant_override("h_separation", int(round(12.0 * f)))
		hflow.add_theme_constant_override("v_separation", int(round(12.0 * f)))
	# 第二页面板内容左右留白统一控制，按钮按可用宽度左对齐铺开
	var mode_panel := get_node_or_null("OptTabs/ModePanel") as PanelContainer
	if mode_panel != null:
		var mode_sb := mode_panel.get_theme_stylebox("panel").duplicate() as StyleBox
		mode_sb.content_margin_left = roundf(28.0 * f)
		mode_sb.content_margin_right = roundf(28.0 * f)
		mode_sb.content_margin_top = roundf(20.0 * f)
		mode_sb.content_margin_bottom = roundf(20.0 * f)
		mode_panel.add_theme_stylebox_override("panel", mode_sb)
	for ob in [%DifficultySelect, %LimitSelect, %ModeSelect, %GameModeSelect]:
		var btn := ob as OptionButton
		btn.custom_minimum_size = Vector2(0.0, roundf(64.0 * f))
		btn.custom_maximum_size = Vector2(99999.0, roundf(64.0 * f))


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
	var f: float = GlassStyle.ui_scale()
	sb.content_margin_left = roundf(10.0 * f)
	sb.content_margin_top = roundf(6.0 * f)
	sb.content_margin_right = roundf(10.0 * f)
	sb.content_margin_bottom = roundf(6.0 * f)
	return sb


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
	var f: float = GlassStyle.ui_scale()
	normal.content_margin_left = roundf(14.0 * f)
	normal.content_margin_right = roundf(14.0 * f)
	normal.content_margin_top = roundf(6.0 * f)
	normal.content_margin_bottom = roundf(6.0 * f)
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
