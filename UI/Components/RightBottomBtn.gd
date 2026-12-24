extends Button
class_name RB_Btn

static var instance: RB_Btn

enum ShowStat {
	NONE = 0,
	BACK_BTN,
	STORE_BTN,
	DELVIEW_BACK,
	CHARA_BTN,
}

## 右下按钮底座/图标区的基准几何（相对右下锚点）
const BASE_OFFSETS := Rect2(-182.0, -337.0, 199.0, 462.0)
const BASE_PIVOT := Vector2(192.0, 342.0)
const BASE_ICONS_OFFSETS := Rect2(11.0, 257.0, 120.0, 720.0)
const BASE_ICON_SEP := 180.0
const BASE_ICON_SIZE := 120.0
const HIDE_OFFSET := Vector2(500, 134)
const ICON_SHIFT := 300.0
## 场景中右下按钮的旋转角度（30 度）
const TRIANGLE_ROTATION := 0.5235988

## 右下按钮旋转后与屏幕底边交线在屏幕内的长度（设计像素）
static func get_triangle_base_length() -> float:
	var pivot := Vector2(
		BASE_OFFSETS.position.x + BASE_PIVOT.x,
		BASE_OFFSETS.position.y + BASE_PIVOT.y
	)
	var corners: Array[Vector2] = [
		BASE_OFFSETS.position,
		Vector2(BASE_OFFSETS.end.x, BASE_OFFSETS.position.y),
		BASE_OFFSETS.end,
		Vector2(BASE_OFFSETS.position.x, BASE_OFFSETS.end.y),
	]
	var rotated: Array[Vector2] = []
	for corner in corners:
		rotated.append(pivot + (corner - pivot).rotated(TRIANGLE_ROTATION))
	var base_left := 0.0
	for i in range(rotated.size()):
		var p1 := rotated[i]
		var p2 := rotated[(i + 1) % rotated.size()]
		if (p1.y <= 0.0) == (p2.y <= 0.0):
			continue
		var t := (0.0 - p1.y) / (p2.y - p1.y)
		var cross_x := p1.x + (p2.x - p1.x) * t
		if cross_x <= 0.0 and cross_x < base_left:
			base_left = cross_x
	return absf(base_left)

func _ready():
	instance = self
	UiStatMGR.state_changed.connect(_on_state_change)
	ThemeMGR.register_theme_applier(self)
	apply_theme()

	EvtBus.page_right.connect(func ():
		if UiStatMGR.current_state == UiStatMGR.UIState.SETTINGS_VIEW:
			switch_display(ShowStat.BACK_BTN)
	)
	EvtBus.page_left.connect(func ():
		if UiStatMGR.current_state == UiStatMGR.UIState.SETTINGS_VIEW:
			switch_display(ShowStat.DELVIEW_BACK)
	)


func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)


## 主题刷新：底座与图标使用设计基准几何
func apply_theme() -> void:
	_apply_layout()


func _apply_layout() -> void:
	offset_left = BASE_OFFSETS.position.x
	offset_top = BASE_OFFSETS.position.y
	offset_right = BASE_OFFSETS.position.x + BASE_OFFSETS.size.x
	offset_bottom = BASE_OFFSETS.position.y + BASE_OFFSETS.size.y
	pivot_offset = BASE_PIVOT
	var icons := %RTBtnIcons as Control
	icons.offset_left = BASE_ICONS_OFFSETS.position.x
	icons.offset_top = BASE_ICONS_OFFSETS.position.y
	icons.offset_right = BASE_ICONS_OFFSETS.position.x + BASE_ICONS_OFFSETS.size.x
	icons.offset_bottom = BASE_ICONS_OFFSETS.position.y + BASE_ICONS_OFFSETS.size.y
	icons.add_theme_constant_override("separation", int(round(BASE_ICON_SEP)))
	for child in icons.get_children():
		if child is Control:
			(child as Control).custom_minimum_size = Vector2(BASE_ICON_SIZE, BASE_ICON_SIZE)
	_reset_icon_offset()


## 按当前显示状态重算图标条位移
func _reset_icon_offset() -> void:
	var icons := %RTBtnIcons as Control
	match _current_stat:
		ShowStat.BACK_BTN, ShowStat.DELVIEW_BACK:
			icons.offset_transform_position = Vector2(0, -ICON_SHIFT)
		ShowStat.CHARA_BTN:
			icons.offset_transform_position = Vector2(0, -ICON_SHIFT * 2.0)
		_:
			icons.offset_transform_position = Vector2.ZERO

func _on_state_change(_old_state, new_state: UIStateManager.UIState):
	if new_state in [UiStatMGR.UIState.ALBUM_VIEW]:
		switch_display(ShowStat.STORE_BTN)
	elif new_state in [UiStatMGR.UIState.PLAY_VIEW, UiStatMGR.UIState.MUSIC_PLAYER_VIEW]:
		switch_display(ShowStat.NONE)
	else:
		switch_display(ShowStat.BACK_BTN)

var _current_stat: ShowStat = ShowStat.STORE_BTN

## 读取当前显示状态（外部只读统一走此方法，避免跨类直读私有字段，TMX-019）
func get_current_stat() -> ShowStat:
	return _current_stat

var _visible: bool = true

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
			AniMGR.animate_offset_to(self, HIDE_OFFSET, 0.28, "RB_VISBLE")
	elif _visible:
		AniMGR.animate_offset_back(self, 0.28, "RB_VISBLE")


# 文本输入时禁用快捷键，避免字母键触发跳转（由 LeftTopBtn 统一驱动）
var _saved_shortcut: Shortcut = null

## 按钮点击的覆盖回调：设置后点击按钮优先调用此回调，用于外部接管（如 PlayerInfo 展开时）
var pressed_override: Callable = Callable()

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

func switch_display(content_to_show: ShowStat = ShowStat.NONE):
	# 离线模式下不显示商店图标：请求 STORE_BTN 时改为显示离线专用按钮（CHARA_BTN），其它图标正常入场
	if content_to_show == ShowStat.STORE_BTN and not NetManager.is_online_mode():
		content_to_show = ShowStat.CHARA_BTN
	if content_to_show == _current_stat:
		return

	# 框架自己接管出入场：模态层的临时隐藏作废，避免关闭时重复播一次入场
	_modal_hidden = false

	# 控制按钮框架是否可见
	if content_to_show == ShowStat.NONE:
		if _visible:
			AniMGR.animate_offset_to(self, HIDE_OFFSET, 0.5, "RB_VISBLE")
			_visible = false
	else:
		if not _visible:
			AniMGR.animate_offset_back(self, 0.5, "RB_VISBLE")
			_visible = true

	var event = InputEventKey.new()
	# 控制内容显示
	match content_to_show:
		ShowStat.BACK_BTN:
			AniMGR.animate_offset_to(%RTBtnIcons, Vector2(0, -ICON_SHIFT))
			event.keycode = KEY_ESCAPE
		ShowStat.STORE_BTN:
			AniMGR.animate_offset_to(%RTBtnIcons, Vector2(0, 0))
			event.keycode = KEY_O
		ShowStat.DELVIEW_BACK:
			AniMGR.animate_offset_to(%RTBtnIcons, Vector2(0, -ICON_SHIFT))
			event.keycode = KEY_RIGHT
		ShowStat.CHARA_BTN:
			AniMGR.animate_offset_to(%RTBtnIcons, Vector2(0, -ICON_SHIFT * 2.0))
			event.keycode = KEY_O
	
	# 快捷键：shortcut 被禁用时更新到 _saved_shortcut，恢复后即生效
	var target := shortcut if shortcut else _saved_shortcut
	if target:
		if target.events.is_empty():
			target.events = [event]
		else:
			target.events[0] = event
	_current_stat = content_to_show

func _on_button_pressed() -> void:
	if pressed_override.is_valid():
		pressed_override.call()
		return
	match _current_stat:
		ShowStat.BACK_BTN:
			UiStatMGR.go_back()
		ShowStat.STORE_BTN:
			UiStatMGR.change_state(UiStatMGR.UIState.STORE_VIEW)
		ShowStat.DELVIEW_BACK:
			EvtBus.page_right.emit()
		ShowStat.CHARA_BTN:
			UiStatMGR.change_state(UiStatMGR.UIState.CHARA_VIEW)
