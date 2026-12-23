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
const TIP_WIDTH_LOGGED_OUT := 100.0
const TIP_WIDTH_LOGGED_IN := 0.0
const MINI_COLLAPSE_OFFSET := Vector2(-300, -200)
const COLLAPSE_OFFSET := Vector2(-850, -200)
const EXPAND_OFFSET := Vector2(-1050, -680)
const ANIM_DURATION := 0.35
# TabC 展开状态的额外左偏移（相对 margin）和顶偏移
const TAB_OFFSET_LEFT_EXPANDED := 50.0
const TAB_OFFSET_TOP_EXPANDED := 50.0
const TAB_OFFSET_TOP_COLLAPSED := 10.0
# TabC 右侧预留（给 RB_Btn 等留位置）
const TAB_RIGHT_RESERVE_NORM := 150.0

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
	_apply_design_scale()
	if not get_viewport().size_changed.is_connected(_on_viewport_size_changed):
		get_viewport().size_changed.connect(_on_viewport_size_changed)
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		_animate_to_state(State.LOGGED_IN)
	else:
		_animate_to_state(State.LOGGED_OUT)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()

func _design_k() -> float:
	return ThemeMGR.get_design_scale(get_viewport_rect().size)

## 面板按设计画布比例缩放，保持与 1x 相同的物理尺寸
func _apply_design_scale() -> void:
	var btn := %InfoPanelBtn as Control
	if btn == null:
		return
	var k := _design_k()
	btn.offset_transform_enabled = true
	btn.offset_transform_visual_only = false
	btn.offset_transform_pivot = Vector2.ZERO
	btn.offset_transform_pivot_ratio = Vector2(1.0, 1.0)
	btn.offset_transform_scale = Vector2(k, k)

func _on_viewport_size_changed() -> void:
	if not is_inside_tree():
		return
	_apply_design_scale()
	_apply_geometry_now()

## 立刻按当前状态摆放面板几何（窗口尺寸/缩放变化时使用）
func _apply_geometry_now() -> void:
	var p := _get_geometry_params(_state)
	var k := _design_k()
	%InfoPanelBtn.offset_transform_position = Vector2(p.margin * k, 0.0)
	%InfoPanelBtn.offset_left = p.offset.x - 10.0
	%InfoPanelBtn.offset_top = p.offset.y
	for sb in [%InfoPanelBtn.get_theme_stylebox("normal"),
			%InfoPanelBtn.get_theme_stylebox("pressed"),
			%InfoPanelBtn.get_theme_stylebox("hover")]:
		if sb is StyleBoxFlat:
			(sb as StyleBoxFlat).skew = Vector2(p.skew, 0.0)
	%InfoPanelBtn.skew_x = p.skew
	%Tabs.offset_top = p.tab_top
	%Tabs.offset_bottom = 0.0
	%Tabs.offset_left = p.margin + p.tab_left_extra
	%Tabs.offset_right = -p.margin - max(TAB_RIGHT_RESERVE_NORM, p.tab_left_extra)


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

## 应用主题色：面板按钮改为跟随主题的斜切毛玻璃底
func apply_theme() -> void:
	if ThemeMGR == null:
		return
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

## 获取状态对应的几何参数：skew、offset、margin、tab_left_extra、tab_top
func _get_geometry_params(s: State) -> Dictionary:
	var skew: float
	var offset: Vector2
	var tab_left_extra: float = 0.0
	var tab_top: float
	if s == State.EXPANDED or s == State.LOGGED_IN_EXPANDED:
		skew = SKEW_EXPANDED
		offset = EXPAND_OFFSET
		tab_left_extra = TAB_OFFSET_LEFT_EXPANDED
		tab_top = TAB_OFFSET_TOP_EXPANDED
	elif s == State.LOGGED_IN:
		skew = SKEW_COLLAPSED
		offset = COLLAPSE_OFFSET
		tab_top = TAB_OFFSET_TOP_COLLAPSED
	else:  # LOGGED_OUT
		skew = SKEW_COLLAPSED
		offset = MINI_COLLAPSE_OFFSET
		tab_top = TAB_OFFSET_TOP_COLLAPSED
	var margin := _get_skew_margin(skew, abs(offset.y))
	return {
		"skew": skew,
		"offset": offset,
		"margin": margin,
		"tab_left_extra": tab_left_extra,
		"tab_top": tab_top,
	}

func _animate_panel_geometry(s: State, t: Tween) -> void:
	var p := _get_geometry_params(s)
	var k := _design_k()
	t.tween_property(%InfoPanelBtn, "offset_transform_position", Vector2(p.margin * k, 0), ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_left", p.offset.x-10, ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "offset_top", p.offset.y, ANIM_DURATION)
	for sb in [%InfoPanelBtn.get_theme_stylebox("normal"),
			%InfoPanelBtn.get_theme_stylebox("pressed"),
			%InfoPanelBtn.get_theme_stylebox("hover")]:
		t.tween_property(sb, "skew", Vector2(p.skew, 0), ANIM_DURATION)
	t.tween_property(%InfoPanelBtn, "skew_x", p.skew, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_top", p.tab_top, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_bottom", 0, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_left", p.margin + p.tab_left_extra, ANIM_DURATION)
	t.tween_property(%Tabs, "offset_right", -p.margin - max(TAB_RIGHT_RESERVE_NORM, p.tab_left_extra), ANIM_DURATION)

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
