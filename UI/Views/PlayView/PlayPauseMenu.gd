extends RefCounted

## PlayView 的准备信息面板与暂停菜单控制。
## 统一管理 CenterBackground / PauseMenu 的显隐、淡入淡出与输入拦截，
## 对外只暴露简单的开关和状态查询。

const BG_TWEEN_ID := "_show_bg"
const MENU_TWEEN_ID := "_show_menu"

var _center_bg: Control = null
var _pause_menu: Control = null
## 暂停菜单逻辑开关（不依赖淡入淡出中的 visible）。
var _menu_open: bool = false
## 准备阶段的歌曲信息面板是否仍属于准备流程。
var _ready_panel_active: bool = false
## 准备动画面板自动淡出是否进行中（可被呼出菜单打断）。
var _ready_fade_active: bool = false
## 遮罩是否正在淡出（准备面板退场或收起菜单），呼出菜单时据此打断并恢复。
var _center_fading_out: bool = false


func _init(center_bg: Control, pause_menu: Control) -> void:
	_center_bg = center_bg
	_pause_menu = pause_menu


func is_open() -> bool:
	return _menu_open


func is_ready_panel_active() -> bool:
	return _ready_panel_active


func is_ready_fading_out() -> bool:
	return _ready_fade_active


## 新一局/准备阶段重置遮罩与菜单显示。
func reset(show_ready_panel: bool) -> void:
	_menu_open = false
	_ready_panel_active = show_ready_panel
	_ready_fade_active = false
	_center_fading_out = false
	AniMGR.stop_tween(BG_TWEEN_ID)
	AniMGR.stop_tween(MENU_TWEEN_ID)
	_pause_menu.visible = false
	_pause_menu.modulate.a = 1.0
	_center_bg.visible = show_ready_panel
	_center_bg.modulate.a = 1.0
	set_input_blocked(true)
	if show_ready_panel:
		AniMGR.animate_fade_in(_center_bg, 0.2, BG_TWEEN_ID)


## 离开打歌页时中止残留淡入淡出并清空逻辑状态。
func abort_transitions() -> void:
	_menu_open = false
	_ready_panel_active = false
	_ready_fade_active = false
	_center_fading_out = false
	AniMGR.stop_tween(BG_TWEEN_ID)
	AniMGR.stop_tween(MENU_TWEEN_ID)


## 打开暂停菜单；准备面板淡出期间打开会先取消淡出并恢复遮罩。
func open() -> void:
	_menu_open = true
	if _center_fading_out:
		_center_fading_out = false
		_ready_fade_active = false
		AniMGR.stop_tween(BG_TWEEN_ID)
		_center_bg.visible = true
		_center_bg.modulate.a = 1.0
	elif not _center_bg.visible:
		AniMGR.animate_fade_in(_center_bg, 0.2, BG_TWEEN_ID)
	set_input_blocked(true)
	AniMGR.animate_fade_in(_pause_menu, 0.2, MENU_TWEEN_ID)


## 收起暂停菜单；hide_background 为 true 时同时淡出遮罩。
func close(hide_background: bool) -> void:
	_menu_open = false
	set_input_blocked(false)
	AniMGR.animate_fade_out(_pause_menu, 0.2, MENU_TWEEN_ID)
	if hide_background:
		_fade_out_center(0.2)
	else:
		# 保留准备信息面板，仅收起菜单按钮
		pass


## 开始准备信息面板自动淡出；期间由调用方轮询 is_ready_fading_out 等待结束或被打断。
func start_ready_fade_out() -> bool:
	_ready_panel_active = false
	_ready_fade_active = true
	return _fade_out_center(1.0, true)


## 准备完成进入等待继续：准备面板不再属于准备流程，但保留为菜单遮罩。
func mark_ready_panel_inactive() -> void:
	_ready_panel_active = false


## 控制遮罩子树的鼠标拦截（菜单打开或准备期间拦截，收起后允许点击穿透）。
func set_input_blocked(blocked: bool) -> void:
	var filter := Control.MOUSE_FILTER_STOP if blocked else Control.MOUSE_FILTER_IGNORE
	for child in _center_bg.get_children(true):
		if child is Control:
			child.mouse_filter = filter


func _fade_out_center(duration: float, is_ready_fade: bool = false) -> bool:
	_center_fading_out = true
	var tween := AniMGR.animate_fade_out(_center_bg, duration, BG_TWEEN_ID)
	if tween == null:
		_center_fading_out = false
		if is_ready_fade:
			_ready_fade_active = false
		_center_bg.visible = false
		GLogger.warning("Center background fade-out tween unavailable", "PlayPauseMenu")
		return false
	tween.finished.connect(func() -> void:
		_center_fading_out = false
		if is_ready_fade:
			_ready_fade_active = false
	)
	return true
