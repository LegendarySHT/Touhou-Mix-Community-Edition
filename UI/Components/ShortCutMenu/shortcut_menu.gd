extends Control
class_name Shortcut_Menu

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

static var instance:Shortcut_Menu

# 收藏夹列表项场景
const FAVOR_ITEM_SCENE := preload("res://UI/Components/ShortCutMenu/favorListItem.tscn")

# 新建收藏夹状态
var _is_creating: bool = false
# 收藏夹列表在面板收起/不可见期间收到变更时只记脏，展开收藏夹页时再重建
var _favor_list_dirty: bool = false

func _ready() -> void:
	instance = self
	# 初始为收起态：内容区整体隐藏。只把 alpha 淡到 0 的话控件仍参与拾取，
	# 看不见的按钮照样点得到
	%BgPanel.visible = false
	_apply_page_focus()
	_setup_focus_tab_bar()
	# 连接按钮点击事件
	%SortTabBtn.toggled.connect(_on_menu_tab_btn_toggled.bind(%SortTabBtn))
	%FavorListTabBtn.toggled.connect(_on_menu_tab_btn_toggled.bind(%FavorListTabBtn))

	# 按键退出事件
	UiStatMGR.state_changed.connect(_on_state_changed)

	# 按钮聚焦事件
	%SortTabBtn.focus_entered.connect(_on_focus_enter.bind(%SortTabBtn))
	%FavorListTabBtn.focus_entered.connect(_on_focus_enter.bind(%FavorListTabBtn))

	# 收藏夹相关
	%AddBtn.pressed.connect(_on_add_btn_pressed)
	EvtBus.favorites_loaded.connect(_refresh_favor_list)
	EvtBus.favorites_updated.connect(_refresh_favor_list)
	EvtBus.favorite_list_created.connect(_refresh_favor_list)
	EvtBus.favorite_list_deleted.connect(_refresh_favor_list)
	EvtBus.favorite_list_renamed.connect(_refresh_favor_list)
	EvtBus.favorite_midi_changed.connect(_refresh_favor_list)
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not get_viewport().size_changed.is_connected(_on_viewport_layout_invalidated):
		get_viewport().size_changed.connect(_on_viewport_layout_invalidated)
	if not resized.is_connected(_on_self_resized):
		resized.connect(_on_self_resized)
	call_deferred("_apply_responsive_layout")

## 菜单内容基础缩放（相对原设计放大一档）与当前视口设计缩放系数
const BASE_UI_SCALE := 1.1
const PANEL_TOP_OFFSET := 70.0
const PAGE_SIDE_MARGIN := 24.0
const PAGE_GAP := 60.0
var _layout_k: float = 1.0
var _ui_scale: float = BASE_UI_SCALE
var _resize_layout_pending: bool = false
var _last_resize_width: float = -1.0

func _on_viewport_layout_invalidated() -> void:
	if not is_inside_tree():
		return
	_apply_responsive_layout.call_deferred()

## 个人信息面板状态/高度变化后重新计算可用高度
func refresh_layout() -> void:
	_apply_responsive_layout.call_deferred()

## 菜单自身尺寸更新后再刷新页宽与收藏项，确保缩放变化后立即生效
func _on_self_resized() -> void:
	# 展开/收起动画只改高度，宽度未变时无需重排收藏项
	if is_equal_approx(size.x, _last_resize_width):
		return
	if _resize_layout_pending:
		return
	_resize_layout_pending = true
	_refresh_after_resize.call_deferred()

func _refresh_after_resize() -> void:
	_resize_layout_pending = false
	if not is_inside_tree():
		return
	_apply_tab_layout()

## 按父容器锚点宽度与视口高度刷新菜单内部布局
func _apply_responsive_layout() -> void:
	if not is_inside_tree():
		return
	var parent_ctrl := get_parent_control()
	if parent_ctrl == null:
		GLogger.error("父容器缺失，无法计算响应式布局", "shortcut_menu")
		return
	var vp := get_viewport_rect().size
	_layout_k = ThemeMGR.get_design_scale(vp)
	_ui_scale = BASE_UI_SCALE * _layout_k
	var margin := vp.y * tan(deg_to_rad(15.0))
	var right_ratio := ThemeMGR.get_right_region_ratio(vp)
	var x_right := vp.x * (1.0 - right_ratio) - margin * 0.5
	var parent_w := maxf(parent_ctrl.size.x, 1.0)
	anchor_left = clampf((x_right + 6.0 * _layout_k) / parent_w, 0.0, 1.0)
	anchor_right = 1.0
	offset_left = 0.0
	offset_right = 0.0
	offset_top = PANEL_TOP_OFFSET * _layout_k
	_apply_tab_layout()
	_apply_content_scaling()

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)

## 应用主题：快捷菜单面板与搜索框改为毛玻璃样式
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var bg_raw: StyleBox = %BgPanel.get_theme_stylebox("panel")
	if bg_raw is StyleBoxFlat:
		var sb := bg_raw as StyleBoxFlat
		sb.bg_color = Color(1, 1, 1, 0.82) if light else Color(0.031, 0.035, 0.051, 0.84)
		sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(4)
		sb.shadow_color = Color(0, 0, 0, 0.18) if light else Color(0, 0, 0, 0.42)
		sb.shadow_size = 20
	var input := %SearchEdit as LineEdit
	input.add_theme_stylebox_override("normal", _menu_input_box(light, false))
	input.add_theme_stylebox_override("focus", _menu_input_box(light, true))
	input.add_theme_stylebox_override("read_only", _menu_input_box(light, false))
	input.add_theme_color_override("font_color", GlassStyle.text_primary())
	input.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	input.add_theme_color_override("caret_color", GlassStyle.accent_text("violet"))
	input.add_theme_color_override("selection_color", Color(accent, 0.28))
	var create_edit := %NameEdit as LineEdit
	create_edit.add_theme_stylebox_override("normal", _menu_input_box(light, false))
	create_edit.add_theme_stylebox_override("focus", _menu_input_box(light, true))
	create_edit.add_theme_color_override("font_color", GlassStyle.text_primary())
	create_edit.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	var primary_color := ThemeMGR.get_color("primary")
	var surface := ThemeMGR.get_color("surface_high")
	var surface_hover := ThemeMGR.get_color("surface_hover")
	var border_color := ThemeMGR.get_color("border")
	for tab_btn in [%SortTabBtn, %FavorListTabBtn]:
		var b := tab_btn as Button
		var border := b.get_node("Border") as PanelContainer
		var bsb := border.get_theme_stylebox("panel")
		if bsb is StyleBoxFlat:
			(bsb as StyleBoxFlat).border_color = Color(1, 1, 1, 0.16) if not light else Color(0.05, 0.06, 0.1, 0.16)
			(bsb as StyleBoxFlat).set_corner_radius_all(4)
			(bsb as StyleBoxFlat).shadow_color = Color(0, 0, 0, 0.18) if light else Color(0, 0, 0, 0.36)
			(bsb as StyleBoxFlat).shadow_size = 8
		# 按钮样式与 Border 统一为 4px 圆角，避免选中态/阴影轮廓圆角不一致
		b.add_theme_stylebox_override("normal", _tab_box(surface, border_color))
		b.add_theme_stylebox_override("hover", _tab_box(surface_hover, primary_color))
		b.add_theme_stylebox_override("pressed", _tab_box(primary_color.darkened(0.15), primary_color.lightened(0.1)))
		b.add_theme_stylebox_override("hover_pressed", _tab_box(primary_color.darkened(0.25), primary_color))
		b.add_theme_stylebox_override("focus", _tab_box(Color(0, 0, 0, 0), primary_color))
		for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			tab_btn.add_theme_color_override(state, GlassStyle.text_primary())
	var line := %SortPage.get_node("Line") as ColorRect
	line.color = Color(1, 1, 1, 0.12) if not light else Color(0.05, 0.06, 0.1, 0.14)

## 菜单内部文字与搜索/操作控件按基础倍率与设计缩放系数放大
func _apply_content_scaling() -> void:
	var fs := _ui_scale
	GlassStyle.apply_font(%SearchEdit, "medium", maxi(1, roundi(20.0 * fs)))
	var search_edit := %SearchEdit as LineEdit
	search_edit.custom_minimum_size.y = 56.0 * fs
	var search_btn := get_node("BgPanel/Clip/PageContent/SortPage/SearchBox/SearchBtn") as Button
	search_btn.custom_minimum_size = Vector2(56.0, 56.0) * fs
	var line := %SortPage.get_node("Line") as Control
	line.custom_minimum_size.y = maxf(1.0, 2.0 * fs)
	var sort_buttons := %SortPage.get_node("SortButtons") as HBoxContainer
	sort_buttons.custom_minimum_size.y = 56.0 * fs
	sort_buttons.add_theme_constant_override("separation", maxi(1, roundi(24.0 * fs)))
	for btn_name in ["StateBtn", "DataBtn", "OrderingBtn"]:
		var btn := sort_buttons.get_node(btn_name) as Control
		btn.custom_minimum_size = Vector2(56.0, 56.0) * fs
	var right_gap := sort_buttons.get_node("RightGap") as Control
	right_gap.custom_minimum_size.x = 20.0 * fs
	GlassStyle.apply_font(%NameEdit, "medium", maxi(1, roundi(18.0 * fs)))
	var name_edit := %NameEdit as LineEdit
	name_edit.custom_minimum_size.y = 44.0 * fs
	var add_btn := %FavorPage.get_node("CreateList/AddBtn") as Control
	add_btn.custom_minimum_size = Vector2(56.0, 56.0) * fs
	for tab_btn in [%SortTabBtn, %FavorListTabBtn]:
		GlassStyle.apply_font(tab_btn, "medium", maxi(1, roundi(16.0 * fs)))
	var content := %PageContent as Control
	content.add_theme_constant_override("separation", maxi(1, roundi(PAGE_GAP * _layout_k)))

func _tab_box(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := GlassStyle.glass_box(bg, border, 4.0)
	sb.content_margin_left = 0.0
	sb.content_margin_top = 0.0
	sb.content_margin_right = 0.0
	sb.content_margin_bottom = 0.0
	return sb


func _menu_input_box(_light: bool, focused: bool) -> StyleBoxFlat:
	return GlassStyle.input_box("focus" if focused else "normal")

func _on_focus_enter(btn: Button):
	if btn.button_pressed:
		return
	# 鼠标点击场景：按下按钮会先 grab focus 触发本回调，若此刻自动按下，
	# 会在鼠标松开时被按钮自身的 toggle 再翻转一次，导致面板展开又立刻收起。
	# 鼠标正按住按钮时跳过自动按下（点击释放自会 toggle），仅对键盘导航（Tab/方向键）生效。
	if btn.is_hovered() and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		return
	await get_tree().create_timer(0.1).timeout
	# 焦点已经移走（快速 Tab 穿过两个标签）时不再按下：否则会用已经过时的意图把面板切回去
	if not btn.button_pressed and btn.has_focus():
		btn.button_pressed = true

func _on_state_changed(old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> void:
	var valid_state = [UIStateManager.UIState.ALBUM_VIEW, UIStateManager.UIState.SONG_VIEW]
	if new_state != UIStateManager.UIState.SORTED_VIEW and not (old_state in valid_state and new_state in valid_state):
		%SortTabBtn.button_pressed = false
		%FavorListTabBtn.button_pressed = false
	# 仅进入排序筛选页（SORTED_VIEW）清空搜索词；其余导航（含进出 MidiView）保留就地搜索
	if new_state == UIStateManager.UIState.SORTED_VIEW:
		%SearchEdit.text = ""
		if EvtBus.current_search_query != "":
			EvtBus.current_search_query = ""
			EvtBus.search_query_changed.emit("")
	# 从 MidiView 返回 SongView 仍保留就地搜索词时，自动展开快捷菜单以显示当前筛选状态
	if old_state == UIStateManager.UIState.MIDI_VIEW and new_state == UIStateManager.UIState.SONG_VIEW:
		if EvtBus.current_search_query != "" and not %SortTabBtn.button_pressed:
			%SortTabBtn.button_pressed = true

## 展开态面板高度（含顶部标签条）与收起态只剩标签条的高度。
const PANEL_H_OPEN := 860.0
const PANEL_H_BAR := 132.0
## 标签条按钮基础尺寸与展开时增加的宽度：两个标签未展开时同尺寸正方形
const SORT_TAB_BASE := Vector2(124.0, 124.0)
const FAVOR_TAB_BASE := Vector2(124.0, 124.0)
const TAB_EXPAND_EXTRA := 200.0


## 收藏夹列表项按当前菜单页宽与设计缩放收敛，避免窄幅菜单内横向溢出或相对放大
func _favor_inner_width() -> float:
	return maxf(120.0 * _layout_k, size.x - PAGE_SIDE_MARGIN * _layout_k * 2.0 - 16.0 * _layout_k)

func _apply_favor_item_widths() -> void:
	var inner_w := _favor_inner_width()
	for child in %FavorList.get_children():
		if child is FavorListItem:
			var item := child as FavorListItem
			if not is_equal_approx(item.design_scale, _ui_scale):
				item.set_design_scale(_ui_scale)
			if not is_equal_approx(item.custom_minimum_size.x, inner_w):
				item.custom_minimum_size.x = inner_w

func _tab_base(btn: Button) -> Vector2:
	return SORT_TAB_BASE if btn == %SortTabBtn else FAVOR_TAB_BASE


## 当前个人信息面板顶部 y 坐标（快捷菜单底部需停在其上方）
func _player_info_top() -> float:
	var info := GlobalNodes.player_info
	if info == null:
		GLogger.error("个人信息面板节点未注册", "shortcut_menu")
		return get_viewport_rect().size.y
	return info.get_panel_top()

## 展开态面板高度（以个人信息面板顶边为上界，避免两块面板相交）
func _open_panel_height() -> float:
	var bar_h := PANEL_H_BAR * _layout_k
	var max_h := maxf(bar_h, _player_info_top() - offset_top - 12.0 * _layout_k)
	return minf(PANEL_H_OPEN * _layout_k, max_h)


## 应用标签栏布局
func _apply_tab_layout() -> void:
	pivot_offset_ratio = Vector2(0.5, 0.0)
	scale = Vector2.ONE
	var k := _layout_k
	var fs := _ui_scale
	var bar_h := PANEL_H_BAR * k
	var btns := %Btns as HBoxContainer
	btns.custom_minimum_size.y = bar_h
	btns.offset_bottom = bar_h
	btns.add_theme_constant_override("separation", roundi(28.0 * fs))
	(%Clip as Control).offset_top = bar_h + 4.0 * k
	for btn in [%SortTabBtn, %FavorListTabBtn] as Array[Button]:
		var b: Button = btn
		b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var base := _tab_base(b) * k
		var pressed := b.button_pressed
		b.custom_minimum_size = Vector2(base.x + (TAB_EXPAND_EXTRA * k if pressed else 0.0), base.y)
		b.add_theme_constant_override("icon_max_width", roundi(96.0 * fs))
	var side := PAGE_SIDE_MARGIN * k
	var gap := PAGE_GAP * k
	var page_w := maxf(0.0, size.x - side * 2.0)
	var open_h := _open_panel_height()
	var list_h := maxf(200.0 * k, open_h - bar_h - 100.0 * k)
	%FavorList.custom_minimum_size = Vector2(0.0, minf(420.0 * fs, list_h))
	_apply_favor_item_widths()
	var page_content := %PageContent as Control
	page_content.offset_left = side
	page_content.offset_top = 28.0 * k
	page_content.offset_right = side + page_w * 2.0 + gap
	page_content.offset_bottom = maxf(120.0 * k, open_h - bar_h - 12.0 * k)
	page_content.offset_transform_position = Vector2(-(page_w + gap) if %FavorListTabBtn.button_pressed else 0.0, 0.0)
	var closing: bool = not (%SortTabBtn as Button).button_pressed and not (%FavorListTabBtn as Button).button_pressed
	offset_bottom = offset_top + (bar_h if closing else open_h)
	_last_resize_width = size.x

## 展开状态可能在同一帧里连续变化（互斥标签先取消再按下），合并成一次处理：
## 否则中间的「两个标签都没按下」会被当成全部收起，面板缩回只剩标签条
var _menu_state_pending := false

func _on_menu_tab_btn_toggled(_toggled_on: bool, _btn: Button) -> void:
	if _menu_state_pending:
		return
	_menu_state_pending = true
	_apply_menu_state.call_deferred()

func _apply_menu_state() -> void:
	_menu_state_pending = false
	var sort_pressed: bool = %SortTabBtn.button_pressed
	var favor_pressed: bool = %FavorListTabBtn.button_pressed
	var closing := not sort_pressed and not favor_pressed

	# 展开时立即恢复内容区；收起要等淡出结束再整块隐藏
	%BgPanel.visible = true

	# 同名 tween：切页时旧的动画连同回调一起作废，不会和新动画抢同一批属性
	var tween := AniMGR.create_managed_tween(self, "menu_panel")
	tween.set_ease(Tween.EASE_OUT)
	tween.set_trans(Tween.TRANS_QUINT)
	tween.set_parallel(true)

	var extra := TAB_EXPAND_EXTRA * _layout_k
	var sort_base := _tab_base(%SortTabBtn) * _layout_k
	var favor_base := _tab_base(%FavorListTabBtn) * _layout_k
	tween.tween_property(%SortTabBtn, "custom_minimum_size",
		Vector2(sort_base.x + (extra if sort_pressed else 0.0), sort_base.y), 0.45)
	tween.tween_property(%FavorListTabBtn, "custom_minimum_size",
		Vector2(favor_base.x + (extra if favor_pressed else 0.0), favor_base.y), 0.45)
	# 高度按当前 offset_top 算：面板在 Main 里是"距顶 75"定位的，写死绝对值会错位
	tween.tween_property(self, "offset_bottom",
		offset_top + (PANEL_H_BAR * _layout_k if closing else _open_panel_height()), 0.35)
	tween.tween_property(%BgPanel, "self_modulate:a", 0.0 if closing else 1.0, 0.45)
	if closing:
		tween.chain().tween_callback(func() -> void:
			if _is_all_off():
				%BgPanel.visible = false
		)
	else:
		var page_w := maxf(0.0, size.x - PAGE_SIDE_MARGIN * _layout_k * 2.0)
		tween.tween_property(%PageContent, "offset_transform_position:x", (-(page_w + PAGE_GAP * _layout_k) if favor_pressed else 0.0), 0.5)

	# 切到收藏夹页时补建收起期间攒下的变更
	if favor_pressed and _favor_list_dirty:
		_refresh_favor_list()
	# 两页并排，靠平移切换，页内可见性不动，只切焦点：
	# 没展开的那一页整页不可聚焦，两个标签都收起时除标签按钮外全部不可聚焦
	_apply_page_focus()

func _is_all_off() -> bool:
	if %SortTabBtn.button_pressed or %FavorListTabBtn.button_pressed:
		return false
	return true

# ========== 标签栏 ==========

## 两个标签按钮注册成标签栏：面板内按 Tab 切换页签，与其他页面的标签栏一致
var _tab_bar: FocusTabBar = null

func _setup_focus_tab_bar() -> void:
	_tab_bar = FocusTabBar.new()
	_tab_bar.root = %Btns
	_tab_bar.page_root = self
	_tab_bar.buttons_fn = _tab_buttons
	_tab_bar.current_fn = _current_tab_index
	_tab_bar.select_fn = _select_tab
	# 面板是页面上的附属区域：焦点不在面板里时，Tab 不该被它抢去切面板页签
	_tab_bar.only_when_focused = true
	FocusMGR.register_tab_bar(_tab_bar)

func _tab_buttons() -> Array:
	return [%SortTabBtn, %FavorListTabBtn]

## 当前页下标：焦点停在标签按钮上时以它为准（此时面板可能刚收起，没有展开页）
func _current_tab_index() -> int:
	var focused := FocusMGR.focused_control()
	if focused == %FavorListTabBtn:
		return 1
	if focused == %SortTabBtn:
		return 0
	return 1 if %FavorListTabBtn.button_pressed else 0

## 切到第 i 页：直接展开目标页，不等聚焦后的延时自动按下
func _select_tab(index: int) -> void:
	var btns := _tab_buttons()
	if index < 0 or index >= btns.size():
		return
	var btn: Button = btns[index]
	if not btn.button_pressed:
		btn.button_pressed = true

## 面板内控件的原始焦点模式：切页只改 focus_mode，不动可见性与布局
var _page_focus_backup: Dictionary = {}

## 按当前展开状态决定两页的控件能不能被焦点选中
func _apply_page_focus() -> void:
	for key in _page_focus_backup.keys():
		if not is_instance_valid(key):
			_page_focus_backup.erase(key)
	var sort_on: bool = %SortTabBtn.button_pressed
	var favor_on: bool = %FavorListTabBtn.button_pressed
	var dropped := _set_page_focus(%SortPage, sort_on and not favor_on)
	dropped = _set_page_focus(%FavorPage, favor_on) or dropped
	# 焦点原本就在被关掉的那一页上：引擎会直接丢焦点，落到当前页签按钮上
	if dropped:
		_focus_tab_button()

## 设置单页内控件的可聚焦状态，返回是否关掉了正持有焦点的控件
func _set_page_focus(page: Control, enabled: bool) -> bool:
	var dropped := false
	for node in _collect_controls(page):
		if not _page_focus_backup.has(node):
			_page_focus_backup[node] = node.focus_mode
		var original: Control.FocusMode = _page_focus_backup[node]
		var mode: Control.FocusMode = original if enabled else Control.FOCUS_NONE
		if mode == node.focus_mode:
			continue
		if not enabled and node.has_focus():
			dropped = true
		node.focus_mode = mode
	return dropped

## 面板内没有可聚焦内容时把焦点放到当前页签按钮
func _focus_tab_button() -> void:
	# 面板已全部收起：焦点不留在面板里，交给焦点路由落到当前页面
	if _is_all_off():
		return
	var btn: Button = %FavorListTabBtn if %FavorListTabBtn.button_pressed else %SortTabBtn
	if btn.focus_mode == Control.FOCUS_NONE:
		return
	btn.grab_focus.call_deferred()

func _collect_controls(root: Node) -> Array[Control]:
	var out: Array[Control] = []
	for child in root.get_children():
		if child is Control:
			out.append(child as Control)
		out.append_array(_collect_controls(child))
	return out

# ========== 转场动画 ==========

## 15° 倾斜对应的水平偏移量（与 AnimationManager.tan15 保持一致）
const _TAN15 := tan(deg_to_rad(15))

## 播放进/出场转场动画（供 AnimationManager 与 PlayerInfo 等外部调用）
## exit=true: 退场（移出 + 隐藏）；exit=false: 入场（显示 + 移回）
## 注意：仅做位移与显隐，不重置内部按钮状态（与原 AnimationManager 行为一致）
func play_transition_animation(exit: bool) -> Tween:
	var target_offset := Vector2(500.0 * _TAN15, -500.0) * _layout_k
	if exit:
		var t := AniMGR.animate_offset_to(self, target_offset, 0.25, "MenuBarPosition")
		t.finished.connect(func() -> void:
			visible = false
		)
		return t
	# 入场：从偏移位置移回原位
	visible = true
	offset_transform_position = target_offset
	return AniMGR.animate_offset_back(self, 0.25, "MenuBarPosition")

## 收起已展开的快捷面板（排序/收藏页），供 PlayerInfo 展开等外部场景调用
## 通过复位 toggle 按钮触发 _on_menu_tab_btn_toggled 的既有收起动画
func collapse_panel() -> void:
	if %SortTabBtn.button_pressed:
		%SortTabBtn.button_pressed = false
	if %FavorListTabBtn.button_pressed:
		%FavorListTabBtn.button_pressed = false

# 筛选按钮部分
var sortByStatus: SortingEngine.SortStatField = SortingEngine.SortStatField.ALL
var sortByData: SortingEngine.SortDataField = SortingEngine.SortDataField.DOWNLOAD_COUNT
var sortDirection: SortingEngine.SortDirection = SortingEngine.SortDirection.ASCENDING

# icon_set2.png 各筛选图标 region（80x80）：第三行状态 / 第四行升降序 / 第五行数据
const _STATUS_REGION := {
	SortingEngine.SortStatField.ALL: Rect2(0, 160, 80, 80),
	SortingEngine.SortStatField.PENDING: Rect2(80, 160, 80, 80),
	SortingEngine.SortStatField.APPROVED: Rect2(160, 160, 80, 80),
	SortingEngine.SortStatField.INCLUDED: Rect2(240, 160, 80, 80),
	SortingEngine.SortStatField.DEAD: Rect2(320, 160, 80, 80),
}
const _ASC_REGION := Rect2(0, 240, 80, 80)
const _DESC_REGION := Rect2(80, 240, 80, 80)
const _DATA_REGION := {
	SortingEngine.SortDataField.DOWNLOAD_COUNT: Rect2(0, 320, 80, 80),
	SortingEngine.SortDataField.TRIAL_COUNT: Rect2(80, 320, 80, 80),
	SortingEngine.SortDataField.UP_COUNT: Rect2(160, 320, 80, 80),
	SortingEngine.SortDataField.UPLOADED_DATE: Rect2(240, 320, 80, 80),
}
# 数据可切换字段顺序（按第五行图标顺序，已移除收藏/默认排序）
var _data_fields: Array = [
	SortingEngine.SortDataField.DOWNLOAD_COUNT,
	SortingEngine.SortDataField.TRIAL_COUNT,
	SortingEngine.SortDataField.UP_COUNT,
	SortingEngine.SortDataField.UPLOADED_DATE,
]

func _on_status_pressed() -> void:
	# 未进入 SortedMidiView：本此点击仅进入视图并应用当前筛选状态，不切换字段
	if UiStatMGR.current_state != UiStatMGR.UIState.SORTED_VIEW:
		ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)
		UiStatMGR.change_state(UiStatMGR.UIState.SORTED_VIEW)
		return
	# 已进入：Midi状态循环切换（第三行图标）
	sortByStatus=(sortByStatus+1)%5 as SortingEngine.SortStatField
	(%StateBtn.icon as AtlasTexture).region = _STATUS_REGION[sortByStatus]
	ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)

# 数据筛选（第五行图标循环）
func _on_data_pressed() -> void:
	# 未进入 SortedMidiView：本此点击仅进入视图并应用当前筛选状态，不切换字段
	if UiStatMGR.current_state != UiStatMGR.UIState.SORTED_VIEW:
		ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)
		UiStatMGR.change_state(UiStatMGR.UIState.SORTED_VIEW)
		return
	# 已进入：在当前可用字段内循环
	var cur := _data_fields.find(int(sortByData))
	var next := (cur + 1) % _data_fields.size() if cur >= 0 else 0
	sortByData = _data_fields[next] as SortingEngine.SortDataField

	(%DataBtn.icon as AtlasTexture).region = _DATA_REGION[sortByData]
	ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)

func _on_ordering_pressed() -> void:
	# 未进入 SortedMidiView：本此点击仅进入视图并应用当前筛选状态，不切换字段
	if UiStatMGR.current_state != UiStatMGR.UIState.SORTED_VIEW:
		ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)
		UiStatMGR.change_state(UiStatMGR.UIState.SORTED_VIEW)
		return
	# 已进入：升序/降序循环切换（第四行图标）
	sortDirection = (sortDirection + 1) % 2 as SortingEngine.SortDirection
	(%OrderingBtn.icon as AtlasTexture).region = _ASC_REGION if sortDirection == SortingEngine.SortDirection.ASCENDING else _DESC_REGION
	ServiceHub.sort.set_sort_mode(sortByStatus, sortByData, sortDirection)


func _on_search_query(query: String = "") -> void:
	var q: String = query if query else %SearchEdit.text
	EvtBus.current_search_query = q
	EvtBus.search_query_changed.emit(q)


# ========== 收藏夹相关 ==========

## 收藏夹页当前是否可见（标签按下、面板已展开且节点在树中可见）
func _is_favor_page_visible() -> bool:
	return %FavorListTabBtn.button_pressed and %BgPanel.visible and visible and is_visible_in_tree()

## 刷新收藏夹列表：收藏夹页不可见时只置脏标记，等展开收藏夹页再重建，避免后台变更同步重建整表
func _refresh_favor_list(_arg1 = null, _arg2 = null, _arg3 = null) -> void:
	if not ServiceHub.favorite:
		return
	if not _is_favor_page_visible():
		_favor_list_dirty = true
		return
	_favor_list_dirty = false
	# 记住当前聚焦项：重建会销毁节点，重建后恢复焦点（如重命名完成后的场景）
	var focused_id := ""
	for child in %FavorList.get_children():
		if child is FavorListItem and child.has_focus():
			focused_id = child.favorite_id
			break
	# 清空现有列表项
	for child in %FavorList.get_children():
		child.queue_free()
	# 重新填充
	var target_item: FavorListItem = null
	var inner_w := _favor_inner_width()
	for fav in ServiceHub.favorite.favorites:
		var item = FAVOR_ITEM_SCENE.instantiate()
		item.set_design_scale(_ui_scale)
		item.custom_minimum_size.x = inner_w
		%FavorList.add_child(item)
		item.setup(fav, FavorListItem.Mode.BROWSE)
		item.favor_item_clicked.connect(_on_favor_item_clicked)
		if fav.id == focused_id:
			target_item = item
	# 重建后恢复焦点到原项
	if target_item:
		target_item.grab_focus()
	# 新建的项要跟随当前展开状态决定是否可聚焦
	_apply_page_focus()


## AddBtn 点击：根据当前状态切换新建/确认
func _on_add_btn_pressed() -> void:
	if _is_creating:
		_confirm_create()
	else:
		_enter_create_mode()


## 进入新建模式：显示文本框，切换图标为 confirm
func _enter_create_mode() -> void:
	_is_creating = true
	%NameEdit.text = ""
	%NameEdit.visible = true
	# 切换 AddBtn 图标为 confirm
	%AddBtn.icon.region = Rect2(0, 80, 80, 80)
	%NameEdit.grab_focus()


## 确认创建：读取文本，创建收藏夹，恢复 AddBtn 图标
func _confirm_create(_new_text: String = "") -> void:
	if not _is_creating:
		return
	var fav_name: String = %NameEdit.text.strip_edges()
	%NameEdit.visible = false
	_is_creating = false
	# 切换 AddBtn 图标回 add
	%AddBtn.icon.region = Rect2(160, 80, 80, 80)
	# 创建收藏夹
	if not fav_name.is_empty():
		ServiceHub.favorite.create_favorite(fav_name)


## 点击收藏夹项：跳转到 SortedMidiView 浏览
func _on_favor_item_clicked(fav_id: String) -> void:
	if fav_id.is_empty():
		return
	EvtBus.favorite_selected_for_browse.emit(fav_id)
	if UiStatMGR.current_state != UiStatMGR.UIState.SORTED_VIEW:
		UiStatMGR.change_state(UiStatMGR.UIState.SORTED_VIEW)
	%FavorListTabBtn.button_pressed = false
