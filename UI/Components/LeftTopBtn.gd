extends Button

class_name LT_Btn

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

static var instance:LT_Btn

enum ShowStat {
	NONE = 0,
	SETTING_BTN,
	TO_DELVIEW,
	DELVIEW_BACK,
	RETRY_BTN
}

## 左上按钮底座/图标/延迟文字的 1x 基准几何
const BASE_OFFSETS := Rect2(24.0, -76.0, 160.0, 480.0)
const BASE_LAG_OFFSETS := Rect2(70.0, 196.0, 80.0, 64.0)
const BASE_ICONS_OFFSETS := Rect2(30.0, -270.0, 130.0, 784.0)
const BASE_ICON_SEP := 236.0
const BASE_ICON_SIZE := 104.0
## 入场/离台/切换图标时的位移基准
const HIDE_OFFSET := Vector2(-500, -134)
const ICON_SHIFT := 340.0

var _ui_scale: float = 1.0

func _ready() -> void:
	instance = self
	UiStatMGR.state_changed.connect(_on_state_change)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()

	# 右下角按钮点击事件
	EvtBus.page_right.connect(switch_display.bind(ShowStat.TO_DELVIEW))

	# 在线状态显示
	EvtBus.online_state_changed.connect(_on_online_state_changed)
	_update_lag_display()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


## 主题/缩放刷新：底座与图标按当前 UI 缩放等比放大
func apply_theme() -> void:
	_apply_ui_scale()


func _apply_ui_scale() -> void:
	var f: float = GlassStyle.ui_scale()
	var scale_changed := not is_equal_approx(f, _ui_scale)
	_ui_scale = f
	offset_left = BASE_OFFSETS.position.x * f
	offset_top = BASE_OFFSETS.position.y * f
	offset_right = (BASE_OFFSETS.position.x + BASE_OFFSETS.size.x) * f
	offset_bottom = (BASE_OFFSETS.position.y + BASE_OFFSETS.size.y) * f
	var lag := %NetConnLag as Control
	lag.offset_left = BASE_LAG_OFFSETS.position.x * f
	lag.offset_top = BASE_LAG_OFFSETS.position.y * f
	lag.offset_right = (BASE_LAG_OFFSETS.position.x + BASE_LAG_OFFSETS.size.x) * f
	lag.offset_bottom = (BASE_LAG_OFFSETS.position.y + BASE_LAG_OFFSETS.size.y) * f
	var icons := %LTBtnIcons as Control
	icons.offset_left = BASE_ICONS_OFFSETS.position.x * f
	icons.offset_top = BASE_ICONS_OFFSETS.position.y * f
	icons.offset_right = (BASE_ICONS_OFFSETS.position.x + BASE_ICONS_OFFSETS.size.x) * f
	icons.offset_bottom = (BASE_ICONS_OFFSETS.position.y + BASE_ICONS_OFFSETS.size.y) * f
	icons.add_theme_constant_override("separation", int(round(BASE_ICON_SEP * f)))
	for child in icons.get_children():
		if child is Control:
			(child as Control).custom_minimum_size = Vector2(BASE_ICON_SIZE, BASE_ICON_SIZE) * f
	if scale_changed:
		_reset_icon_offset()


## 缩放档位切换后立即按当前显示状态重算图标条位移，避免停留在旧档位的偏移上
func _reset_icon_offset() -> void:
	var icons := %LTBtnIcons as Control
	match _current_stat:
		ShowStat.RETRY_BTN:
			icons.offset_transform_position = Vector2(0, ICON_SHIFT * _ui_scale)
		ShowStat.TO_DELVIEW:
			icons.offset_transform_position = Vector2(0, -ICON_SHIFT * _ui_scale)
		_:
			icons.offset_transform_position = Vector2.ZERO


## 在线状态变化回调：更新 Lag 标签显示
func _on_online_state_changed(state: int, latency_ms: int) -> void:
	_update_lag_display(state, latency_ms)


## 根据 NetManager 连接状态更新 Lag 显示
## state == -1 时从 NetManager 读取当前状态（初始化时使用）
func _update_lag_display(state: int = -1, latency_ms: int = -1) -> void:
	if state == -1:
		# 初始化时从 NetManager 读取当前状态
		if ServiceHub.net != null:
			state = ServiceHub.net.connect_state
			latency_ms = ServiceHub.net.get_latency_ms()
		else:
			state = NetManager.ConnectState.OFFLINE_MODE

	%NetConnLag.visible = state != NetManager.ConnectState.OFFLINE_MODE
	match state:
		NetManager.ConnectState.CONNECTING:
			%NetConnLag.text = "正在\n连接"
			tooltip_text = ""
		NetManager.ConnectState.ONLINE:
			%NetConnLag.text = "%d\nms" % latency_ms
			tooltip_text = ""
		NetManager.ConnectState.FAILED:
			%NetConnLag.text = "连接\n失败"
			# 桌面端悬停可看完整诊断码；Android 无悬停，靠排行榜页的失败文案
			tooltip_text = _fail_tooltip()

## 失败诊断信息（供悬停提示）：原因 + result/http/目标地址
func _fail_tooltip() -> String:
	if ServiceHub.net == null:
		return ""
	var reason: String = ServiceHub.net.get_last_fail_reason()
	var detail: String = ServiceHub.net.get_last_fail_detail()
	if reason.is_empty():
		return detail
	return "%s\n%s" % [reason, detail]

func _on_state_change(_old_state, new_state: UIStateManager.UIState):
	if new_state in [UiStatMGR.UIState.SETTINGS_VIEW]:
		switch_display(ShowStat.TO_DELVIEW)
	elif new_state in [UiStatMGR.UIState.STORE_VIEW, UiStatMGR.UIState.PLAY_VIEW, UiStatMGR.UIState.CHARA_VIEW, UiStatMGR.UIState.PROFILE_VIEW, UiStatMGR.UIState.MUSIC_PLAYER_VIEW]:
		switch_display(ShowStat.NONE)
	elif new_state in [UiStatMGR.UIState.SCORE_VIEW]:
		switch_display(ShowStat.RETRY_BTN)
	else:
		switch_display(ShowStat.SETTING_BTN)

var _current_stat: ShowStat = ShowStat.SETTING_BTN
var _visible: bool = true
var _arrow_left: bool = false

## 模态层临时隐藏叠加位：只影响台面上的位置，不动 _current_stat / 图标偏移 / 快捷键。
## 与 _visible 分开记，解锁时按 _visible 决定是否重新入场
var _modal_hidden: bool = false

## 临时离台 / 回台（带位移补间）。商店详情这类内部模态层用：
## 直接改 visible 会让按钮突兀消失，这里复用框架自身的出入场位移
func set_modal_hidden(need_hidden: bool) -> void:
	if need_hidden == _modal_hidden:
		return
	_modal_hidden = need_hidden
	if need_hidden:
		if _visible:
			AniMGR.animate_offset_to(self, HIDE_OFFSET * _ui_scale, 0.28, "LT_VISBLE")
	elif _visible:
		AniMGR.animate_offset_back(self, 0.28, "LT_VISBLE")


# 文本输入时禁用快捷键，避免字母键触发跳转
var _saved_shortcut: Shortcut = null
var _shortcuts_blocked: bool = false

## 根据焦点控件状态，禁用/恢复 LeftTopBtn 与 RightBottomBtn 的快捷键
## 当 LineEdit/TextEdit 获得焦点时禁用，避免输入字符时触发快捷按钮跳转
func _process(_delta: float) -> void:
	var focus_owner := get_viewport().gui_get_focus_owner()
	var should_block := focus_owner is LineEdit or focus_owner is TextEdit
	if should_block == _shortcuts_blocked:
		return
	_shortcuts_blocked = should_block
	_set_shortcut_enabled(not should_block)
	if RB_Btn.instance:
		RB_Btn.instance._set_shortcut_enabled(not should_block)

## 禁用/恢复自身快捷键（禁用时移除 shortcut，恢复时还原）
func _set_shortcut_enabled(enabled: bool) -> void:
	if enabled:
		if _saved_shortcut:
			shortcut = _saved_shortcut
			_saved_shortcut = null
	else:
		if shortcut:
			_saved_shortcut = shortcut
			shortcut = null

func switch_display(content_to_show: ShowStat = ShowStat.SETTING_BTN):
	if content_to_show == _current_stat:
		return

	# 框架自己接管出入场：模态层的临时隐藏作废，避免关闭时重复播一次入场
	_modal_hidden = false

	# 控制按钮框架是否可见
	if content_to_show == ShowStat.NONE:
		if _visible:
			AniMGR.animate_offset_to(self, HIDE_OFFSET * _ui_scale, 0.5, "LT_VISBLE")
	else:
		if not _visible:
			AniMGR.animate_offset_back(self, 0.5, "LT_VISBLE")
	_visible = content_to_show != ShowStat.NONE

	var event = InputEventKey.new()
	# 控制内容显示（用 offset_transform 位移，相对布局位置的偏移）
	match content_to_show:
		ShowStat.RETRY_BTN:
			AniMGR.animate_offset_to(%LTBtnIcons, Vector2(0, ICON_SHIFT * _ui_scale), 0.35, "LT_ICON")
			event.keycode = KEY_R
		ShowStat.SETTING_BTN:
			AniMGR.animate_offset_back(%LTBtnIcons, 0.35, "LT_ICON")
			event.keycode = KEY_U
		ShowStat.DELVIEW_BACK:
			AniMGR.animate_offset_back(%LTBtnIcons, 0.35, "LT_ICON")
			_arrow_left = false
			event.keycode = KEY_E
		ShowStat.TO_DELVIEW:
			AniMGR.animate_offset_to(%LTBtnIcons, Vector2(0, -ICON_SHIFT * _ui_scale), 0.35, "LT_ICON")
			_arrow_left = true
			event.keycode = KEY_Q

	# 快捷键：shortcut 被禁用时更新到 _saved_shortcut，恢复后即生效
	var target := shortcut if shortcut else _saved_shortcut
	if target:
		if target.events.is_empty():
			target.events = [event]
		else:
			target.events[0] = event
	_current_stat = content_to_show

func _on_button_pressed() -> void:
	match UiStatMGR.current_state:
		UiStatMGR.UIState.SETTINGS_VIEW:
			var rb: RB_Btn = RB_Btn.instance
			if _arrow_left:
				rb.switch_display(rb.ShowStat.DELVIEW_BACK)
				switch_display(ShowStat.DELVIEW_BACK)
				EvtBus.page_left.emit()
			else:
				rb.switch_display(rb.ShowStat.BACK_BTN)
				switch_display(ShowStat.TO_DELVIEW)
				EvtBus.page_right.emit()
		UiStatMGR.UIState.SCORE_VIEW:
			UiStatMGR.change_state(UiStatMGR.UIState.PLAY_VIEW, false)
			#await get_tree().create_timer(0.3).timeout
			if GlobalNodes.play_view:
				GlobalNodes.play_view.retry_pressed.emit()
		_:
			UiStatMGR.change_state(UiStatMGR.UIState.SETTINGS_VIEW)
