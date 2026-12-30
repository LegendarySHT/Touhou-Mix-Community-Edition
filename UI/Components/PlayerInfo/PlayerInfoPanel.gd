extends Control

class_name PlayerInfoPanel

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

# ========== 状态 ==========
# LOGGED_OUT:          未登录 mini 收起，只显示 Tip/Label
# LOGGED_IN:           已登录收起，显示 Avatar + Data
# EXPANDED:            未登录展开（登录/注册表单）
# LOGGED_IN_EXPANDED:  已登录半展开，显示个人信息概要
enum State { LOGGED_OUT, LOGGED_IN, EXPANDED, LOGGED_IN_EXPANDED }

# ========== 常量 ==========
const SKEW_COLLAPSED := 0.55
const SKEW_EXPANDED := 0.268
# 面板内容高度与各状态内容区基准宽度（固定设计尺寸）
const PANEL_HEIGHT_COLLAPSED := 200.0
const PANEL_HEIGHT_EXPANDED := 560.0
const CONTENT_WIDTH_LOGGED_IN := 380.0
const CONTENT_WIDTH_EXPANDED := 520.0
const CONTENT_WIDTH_LOGGED_IN_EXPANDED := 640.0
# 「点击登录」露出宽度 = 字体高度 + 该边距
const LOGGED_OUT_TEXT_PADDING := 16.0
# 「点击登录」文字中心在面板高度中的纵向位置（自底部向上）
const LOGGED_OUT_TEXT_CENTER_RATIO := 0.65
# 右下按钮左斜边走向斜率（按钮旋转 30°）
const RB_EDGE_SLOPE := 0.5773502692
# 「点击登录」内容容器左锚点的额外偏移
const LOGGED_OUT_TAB_LEFT_OFFSET := 120.0
# 面板伸展长度下限（相对右下按钮底边长度 a）
const MIN_EXTEND_RATIO := 1.5
const ANIM_DURATION := 0.35
# 角色立绘宽度占视口比例（与 Main.tscn 中 CharaDisplay 锚点宽度一致）
const CHARACTER_WIDTH_RATIO := 0.22
# 对话框底边与个人信息面板顶边的间距（按面板布局缩放）
const DIALOG_BOTTOM_GAP := 16.0
# Tabs 展开状态的额外左偏移（相对 margin）和顶偏移
const TAB_OFFSET_LEFT_EXPANDED := 50.0
const TAB_OFFSET_TOP_EXPANDED := 50.0
const TAB_OFFSET_TOP_COLLAPSED := 10.0

# 外部引用
@onready var info_panel_btn: Button = %InfoPanelBtn
@onready var shortcut_menu := Shortcut_Menu.instance
@onready var rb_btn := RB_Btn.instance

# ========== 运行时 ==========
var _state: State = State.LOGGED_OUT
var _tween: Tween = null
var _login_result: bool = false
var _saved_rb_stat = -1

func _ready() -> void:
	# 启动时默认隐藏：只能由 AnimationManager 在包含玩家面板的页面入场时显示，
	# 避免导航直接恢复到 MidiView 等页面时不可见的 InfoPanelBtn 仍可被点击
	visible = false
	# 供跨场景读取的页签容器（ScoreView 等）
	GlobalNodes.player_info_tabs = %Tabs
	# 跨场景信号：内容容器的登录提交 / 登出 / 详情切换 → 状态机
	%Tabs.login_submitted.connect(set_logged_in)
	%Tabs.logout_submitted.connect(set_logged_out)
	%Tabs.expand_toggled.connect(_on_expand_toggled)
	# 监听认证状态变化（AuthManager 在 Main._ready 中才创建，
	# 其 _ready 恢复会话后 emit auth_changed，此处需要响应）
	if not EvtBus.auth_changed.is_connected(_on_auth_changed):
		EvtBus.auth_changed.connect(_on_auth_changed)
	# 启动时若已登录（AuthManager 可能已恢复会话），直接进入已登录状态
	if not get_viewport().size_changed.is_connected(_on_viewport_size_changed):
		get_viewport().size_changed.connect(_on_viewport_size_changed)
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		_animate_to_state(State.LOGGED_IN)
	else:
		_animate_to_state(State.LOGGED_OUT)
	_apply_geometry_now()
	ThemeMGR.register_theme_applier(self)
	apply_theme()

func _on_viewport_size_changed() -> void:
	if not is_inside_tree():
		return
	_apply_geometry_now()

## 立刻按当前状态摆放面板几何（窗口尺寸/缩放变化时使用）
func _apply_geometry_now() -> void:
	var p := _get_geometry_params(_state)
	%InfoPanelBtn.anchor_left = 1.0
	%InfoPanelBtn.anchor_top = 1.0
	%InfoPanelBtn.anchor_right = 1.0
	%InfoPanelBtn.anchor_bottom = 1.0
	%InfoPanelBtn.offset_transform_position = Vector2(p.margin, 0.0)
	%InfoPanelBtn.offset_left = p.offset_left
	%InfoPanelBtn.offset_top = p.offset_top
	%InfoPanelBtn.offset_right = 0.0
	%InfoPanelBtn.offset_bottom = 0.0
	for sb in [%InfoPanelBtn.get_theme_stylebox("normal"),
			%InfoPanelBtn.get_theme_stylebox("pressed"),
			%InfoPanelBtn.get_theme_stylebox("hover")]:
		(sb as StyleBoxFlat).skew = Vector2(p.skew, 0.0)
	%InfoPanelBtn.skew_x = p.skew
	%Tabs.offset_top = p.tab_top
	%Tabs.offset_bottom = 0.0
	%Tabs.offset_left = p.tab_left
	%Tabs.offset_right = p.tab_right
	_sync_character_layout(get_viewport_rect().size)


func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)

## 应用主题色：面板按钮改为跟随主题的斜切毛玻璃底
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	for state in ["normal", "hover", "pressed"]:
		var raw: StyleBox = %InfoPanelBtn.get_theme_stylebox(state)
		if not (raw is StyleBoxFlat):
			continue
		var sb := raw as StyleBoxFlat
		sb.bg_color = Color(1, 1, 1, 0.74) if light else Color(0.031, 0.035, 0.051, 0.74)
		sb.border_color = accent if state == "pressed" else (Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16))
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(4)
		sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)
		sb.shadow_size = 18

## 认证状态变化回调：根据登录态切换 UI 状态
func _on_auth_changed(user_data: Variant) -> void:
	if user_data != null and user_data is Dictionary:
		# 已登录
		if _state == State.LOGGED_OUT or _state == State.EXPANDED:
			set_logged_in()
	else:
		# 未登录
		set_logged_out()

# ========== 状态应用 ==========

func _animate_to_state(s: State, skip_shortcut_menu: bool = false) -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = AniMGR.create_managed_tween(self)
	_tween.set_parallel(true)
	_tween.set_ease(Tween.EASE_OUT)
	_tween.set_trans(Tween.TRANS_CUBIC)

	_apply_content_visibility(s)
	_animate_panel_geometry(s, _tween)
	_animate_overlay(s, _tween)

	match s:
		State.LOGGED_OUT, State.LOGGED_IN:
			if not skip_shortcut_menu and UiStatMGR.current_state != UIStateManager.UIState.NONE:
				_play_shortcut_menu_enter()
			_setup_rb_btn_for_state(s)
		State.EXPANDED, State.LOGGED_IN_EXPANDED:
			_play_shortcut_menu_exit()
			_setup_rb_btn_for_state(s)

	_state = s
	shortcut_menu.refresh_layout()

# ========== 内容可见性 ==========

func _is_expanded(s: State) -> bool:
	return s == State.EXPANDED or s == State.LOGGED_IN_EXPANDED

## 内容切换：MiniInfo / LogInPage / Summary 用 TabContainer.current_tab 切换
func _apply_content_visibility(s: State) -> void:
	%Tabs.visible = true
	if not _is_expanded(s):
		# 收起状态：MiniInfo (tab 0)
		%Tabs.current_tab = 0
		%Tabs.apply_mini_visibility(s == State.LOGGED_OUT)
	elif s == State.EXPANDED:
		# 登录/注册表单 (tab 1)
		%Tabs.current_tab = 1
	else:
		# LOGGED_IN_EXPANDED → tab 2 概要页
		%Tabs.apply_profile_visibility(false)

# ========== 面板几何 ==========

func _get_skew_margin(skew_x: float, target_h: float) -> float:
	return abs(skew_x) * target_h * 0.5

## 状态对应的内容布局缩放：以 1.0x 为基准柔和响应界面缩放，展开高度不超过屏幕一半
func _state_layout_scale(s: State, vp: Vector2) -> float:
	var damped = ThemeMGR.get_damped_layout_scale(vp)
	var height_base := PANEL_HEIGHT_EXPANDED if _is_expanded(s) else PANEL_HEIGHT_COLLAPSED
	var height_scale := minf(1.0, (vp.y * 0.5) / (height_base * damped))
	return damped * height_scale

## 获取状态对应的几何参数：面板尺寸、斜切边距与 Tabs 内边距
func _get_geometry_params(s: State) -> Dictionary:
	var vp := get_viewport_rect().size
	var triangle_base := RB_Btn.get_triangle_base_length()
	var layout_scale := _state_layout_scale(s, vp)
	# 先同步内容缩放，确保「点击登录」字体高度按当前缩放测量
	%Tabs.set_layout_scale(layout_scale)
	var skew: float
	var height_base: float
	var content_base: float = 0.0
	var extra_base: float = 0.0
	var tab_top_base: float
	match s:
		State.EXPANDED:
			skew = SKEW_EXPANDED
			height_base = PANEL_HEIGHT_EXPANDED
			content_base = CONTENT_WIDTH_EXPANDED
			extra_base = TAB_OFFSET_LEFT_EXPANDED
			tab_top_base = TAB_OFFSET_TOP_EXPANDED
		State.LOGGED_IN_EXPANDED:
			skew = SKEW_EXPANDED
			height_base = PANEL_HEIGHT_EXPANDED
			content_base = CONTENT_WIDTH_LOGGED_IN_EXPANDED
			extra_base = TAB_OFFSET_LEFT_EXPANDED
			tab_top_base = TAB_OFFSET_TOP_EXPANDED
		State.LOGGED_IN:
			skew = SKEW_COLLAPSED
			height_base = PANEL_HEIGHT_COLLAPSED
			content_base = CONTENT_WIDTH_LOGGED_IN
			tab_top_base = TAB_OFFSET_TOP_COLLAPSED
		_:
			skew = SKEW_COLLAPSED
			height_base = PANEL_HEIGHT_COLLAPSED
			tab_top_base = TAB_OFFSET_TOP_COLLAPSED
	var height := height_base * layout_scale
	var margin := _get_skew_margin(skew, height)
	var extra := extra_base * layout_scale
	var tab_top := tab_top_base * layout_scale
	var width: float
	var tab_left: float
	var tab_right: float
	if s == State.LOGGED_OUT:
		# 未登录只露出竖排提示所在窄条：字体高度加边距后再减掉一个字体高度，仅留边距宽度
		width = LOGGED_OUT_TEXT_PADDING * layout_scale + triangle_base
		tab_left = -margin + LOGGED_OUT_TAB_LEFT_OFFSET * layout_scale
		tab_right = -(margin + triangle_base) + LOGGED_OUT_TAB_LEFT_OFFSET * layout_scale
	else:
		var content_w := content_base * layout_scale
		# 左侧保留斜切补偿，右侧只预留右下按钮底边长度 a
		width = content_w + margin + extra + triangle_base
		# 面板伸展长度至少 1.5a，最远到屏幕宽度的一半
		var max_width := vp.x * 0.5
		var min_width := triangle_base * (1.0 + MIN_EXTEND_RATIO)
		width = clampf(width, minf(min_width, max_width), max_width)
		tab_left = margin + extra
		tab_right = -triangle_base
	var params := {
		"skew": skew,
		"offset_left": -width,
		"offset_top": -height,
		"margin": margin,
		"tab_left": tab_left,
		"tab_top": tab_top,
		"tab_right": tab_right,
		"layout_scale": layout_scale,
	}
	if s == State.LOGGED_OUT:
		_sync_tip_text_layout(params, vp)
	return params

## 「点击登录」文字沿面板左斜边与右下按钮斜边之间的通道居中摆放
func _sync_tip_text_layout(p: Dictionary, vp: Vector2) -> void:
	var tip := %TipText as Label
	var font := tip.get_theme_font("font")
	var font_size := tip.get_theme_font_size("font_size")
	if font == null:
		GLogger.error("TipText 缺少主题字体", "PlayerInfoPanel")
		return
	var text_size := font.get_string_size(tip.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var font_height := font.get_height(font_size)
	var label_size := Vector2(text_size.x, font_height)
	var layout_scale := float(p.layout_scale)
	var triangle_base := RB_Btn.get_triangle_base_length()
	# 以未收缩前“字体高度 + 边距 + a”的参考宽度定位文字，面板左边缘收缩时文字保持不动
	var width := font_height + LOGGED_OUT_TEXT_PADDING * layout_scale + triangle_base
	var height := -float(p.offset_top)
	var y_up := height * LOGGED_OUT_TEXT_CENTER_RATIO
	var skew := float(p.skew)
	var panel_left_edge := vp.x - width + skew * y_up
	var rb_edge := vp.x - triangle_base + RB_EDGE_SLOPE * y_up
	var center_global := Vector2((panel_left_edge + rb_edge) * 0.5, vp.y - y_up)
	var tabs_left_global := vp.x - width + float(p.margin) + float(p.tab_left)
	var tabs_top_global := vp.y - height + float(p.tab_top)
	var center_local := center_global - Vector2(tabs_left_global, tabs_top_global)
	tip.anchor_left = 0.0
	tip.anchor_top = 0.0
	tip.anchor_right = 0.0
	tip.anchor_bottom = 0.0
	tip.size = label_size
	tip.position = center_local - label_size * 0.5
	tip.pivot_offset = label_size * 0.5
	tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tip.vertical_alignment = VERTICAL_ALIGNMENT_CENTER

## 显示简要信息面板（已登录收起态）的固定参考几何，角色立绘位置不随面板状态切换移动
func _collapsed_reference_geometry(vp: Vector2) -> Dictionary:
	var layout_scale := _state_layout_scale(State.LOGGED_IN, vp)
	var height := PANEL_HEIGHT_COLLAPSED * layout_scale
	var margin := _get_skew_margin(SKEW_COLLAPSED, height)
	var content_w := CONTENT_WIDTH_LOGGED_IN * layout_scale
	var triangle_base := RB_Btn.get_triangle_base_length()
	var width := content_w + margin + triangle_base
	var max_width := vp.x * 0.5
	var min_width := triangle_base * (1.0 + MIN_EXTEND_RATIO)
	width = clampf(width, minf(min_width, max_width), max_width)
	return {
		"width": width,
		"height": height,
		"margin": margin,
		"layout_scale": layout_scale,
	}

## 同步角色立绘水平居中于简要信息面板顶边，并让对话框底边停在面板顶边上方
func _sync_character_layout(vp: Vector2) -> void:
	var chara := GlobalNodes.character
	if chara == null:
		GLogger.error("角色立绘节点未注册", "PlayerInfoPanel")
		return
	var ref := _collapsed_reference_geometry(vp)
	var triangle_base := RB_Btn.get_triangle_base_length()
	var center_x := vp.x - float(ref.width) * 0.5 + float(ref.margin) - triangle_base * 0.5
	var chara_width := vp.x * CHARACTER_WIDTH_RATIO
	chara.anchor_left = (center_x - chara_width * 0.5) / vp.x
	chara.anchor_right = (center_x + chara_width * 0.5) / vp.x
	chara.offset_left = 0.0
	chara.offset_right = 0.0
	var dialog := chara.get_node_or_null("Dialog") as Label
	if dialog == null:
		GLogger.error("角色立绘缺少 Dialog 节点", "PlayerInfoPanel")
		return
	var chara_top := chara.anchor_top * vp.y + chara.offset_top
	var chara_height := (chara.anchor_bottom - chara.anchor_top) * vp.y + chara.offset_bottom - chara.offset_top
	var panel_top := vp.y - float(ref.height)
	var local_bottom := panel_top - DIALOG_BOTTOM_GAP * float(ref.layout_scale) - chara_top
	var offset_y := local_bottom - dialog.anchor_bottom * chara_height
	dialog.grow_vertical = Control.GROW_DIRECTION_BEGIN
	dialog.offset_top = offset_y
	dialog.offset_bottom = offset_y

## 当前状态下个人信息面板顶部 y 坐标（逻辑像素）
func get_panel_top() -> float:
	var vp := get_viewport_rect().size
	var height_base := PANEL_HEIGHT_EXPANDED if _is_expanded(_state) else PANEL_HEIGHT_COLLAPSED
	return vp.y - height_base * _state_layout_scale(_state, vp)

func _animate_panel_geometry(s: State, t: Tween) -> void:
	var p := _get_geometry_params(s)
	_sync_character_layout(get_viewport_rect().size)
	%InfoPanelBtn.anchor_left = 1.0
	%InfoPanelBtn.anchor_top = 1.0
	%InfoPanelBtn.anchor_right = 1.0
	%InfoPanelBtn.anchor_bottom = 1.0
	t.tween_property(%InfoPanelBtn, "offset_transform_position", Vector2(p.margin, 0), ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_left", p.offset_left, ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_top", p.offset_top, ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_right", 0.0, ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_bottom", 0.0, ANIM_DURATION)
	for sb in [%InfoPanelBtn.get_theme_stylebox("normal"),
			%InfoPanelBtn.get_theme_stylebox("pressed"),
			%InfoPanelBtn.get_theme_stylebox("hover")]:
		t.tween_property(sb, "skew", Vector2(p.skew, 0), ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "skew_x", p.skew, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_top", p.tab_top, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_bottom", 0.0, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_left", p.tab_left, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_right", p.tab_right, ANIM_DURATION)

# ========== 遮罩 ==========

func _animate_overlay(s: State, t: Tween) -> void:
	if _is_expanded(s):
		%ExpandPanelShader.visible = true
		t.tween_property(%ExpandPanelShader, "modulate:a", 1.0, ANIM_DURATION)
	else:
		t.tween_property(%ExpandPanelShader, "modulate:a", 0.0, ANIM_DURATION)
		t.chain().tween_callback(func() -> void:
			if not _is_expanded(_state):
				%ExpandPanelShader.visible = false
		)

# ========== ShortCutMenu 联动 ==========

func _play_shortcut_menu_exit() -> void:
	# 若快捷菜单内部面板（排序/收藏页）已展开，先自动收起再整体退场
	shortcut_menu.collapse_panel()
	if shortcut_menu.visible:
		shortcut_menu.play_transition_animation(true)

func _play_shortcut_menu_enter() -> void:
	# 仅当前视图确实挂载快捷菜单（Album/Song/Sorted）时才入场。
	# 导航恢复到 MidiView 等无菜单视图后，迟到的登录态变化（如在线模式连接成功
	# 触发的 token 续期 → auth_changed）不应再把已隐藏的菜单拉出来。
	var st := UiStatMGR.current_state
	if st != UIStateManager.UIState.ALBUM_VIEW and st != UIStateManager.UIState.SONG_VIEW and st != UIStateManager.UIState.SORTED_VIEW:
		return
	if not shortcut_menu.visible:
		shortcut_menu.play_transition_animation(false)

# ========== RB_Btn 联动 ==========

## 根据目标状态设置 RB_Btn：
## 展开状态 → 保存当前状态，切到 BACK_BTN，设置 pressed_override
## 收起状态 → 恢复 RB_Btn 到展开前的状态
func _setup_rb_btn_for_state(s: State) -> void:
	if not rb_btn:
		return
	if _is_expanded(s):
		# 仅在首次进入展开时保存原始状态（避免展开↔半展开之间切换时覆盖）
		if _saved_rb_stat < 0:
			_saved_rb_stat = rb_btn.get_current_stat()
		rb_btn.pressed_override = Callable(self, "_collapse")
		rb_btn.switch_display(rb_btn.ShowStat.BACK_BTN)
	else:
		rb_btn.pressed_override = Callable()
		if _saved_rb_stat >= 0:
			rb_btn.switch_display(_saved_rb_stat)
			_saved_rb_stat = -1

# ========== 点击逻辑 ==========

func _on_expand_panel_pressed() -> void:
	match _state:
		State.LOGGED_OUT:
			_login_result = false
			_animate_to_state(State.EXPANDED)
		State.LOGGED_IN:
			_animate_to_state(State.LOGGED_IN_EXPANDED)

func _on_shader_overlay_gui_input(event: InputEvent) -> void:
	if not _is_expanded(_state):
		return
	if not (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT):
		return
	_collapse()

## 完全收起：遮罩点击 / RB_Btn
## EXPANDED → LOGGED_IN（登录成功）或 LOGGED_OUT（未登录）
## LOGGED_IN_EXPANDED → LOGGED_IN
func _collapse() -> void:
	var target_state: State
	if _state == State.EXPANDED:
		target_state = State.LOGGED_IN if _login_result else State.LOGGED_OUT
	else:
		target_state = State.LOGGED_IN
	_animate_to_state(target_state)

## 展开详情：面板缩回收起态并向右退场，同时由独立懒加载的 ProfileView 上滑入场
func _open_profile_view() -> void:
	if UiStatMGR.current_state == UIStateManager.UIState.PROFILE_VIEW:
		return
	_animate_to_state(State.LOGGED_IN, true)
	ProfileView.request_self_view()
	UiStatMGR.change_state(UIStateManager.UIState.PROFILE_VIEW, true)

## ProfileView 展开详情按钮（由 PlayerInfoContent.expand_toggled 触发）
func _on_expand_toggled() -> void:
	if _state == State.LOGGED_IN_EXPANDED:
		_open_profile_view()

# ========== 公共 API ==========

func set_login_result(success: bool) -> void:
	_login_result = success

## 强制切到已登录状态（供登录成功后外部直接调用 / login_submitted 信号触发）
func set_logged_in() -> void:
	_login_result = true
	if _state == State.EXPANDED:
		_animate_to_state(State.LOGGED_IN_EXPANDED)
	else:
		_animate_to_state(State.LOGGED_IN)

## 切到未登录状态（登出时调用）
func set_logged_out() -> void:
	_login_result = false
	_animate_to_state(State.LOGGED_OUT)

## 更新玩家数据并刷新显示
func update_player_data(data: Dictionary) -> void:
	%Tabs.update_player_data(data)
