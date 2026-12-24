extends Button

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 播放列表中的一行：点击播放 + 移除；排序拖拽由列表容器统一处理
##
## 本体是 Button（toggle_mode）：点击 = 播放该首，button_pressed 由面板按 playlist_index 同步。
## 本体设 PASS，行内拖动不吞事件，会冒泡给上层（列表 → ScrollContainer）去滚列表。

signal remove_requested(index: int)
signal activated(index: int)
## 拖动把手按下/松开。调序状态存在列表容器上，行只上报请求
signal drag_requested(index: int, begin: bool)

## 位移超过此值才算拖动，否则视为点击
const DRAG_THRESHOLD := 8.0

var index: int = -1
var is_current: bool = false
var midi: MidiData = null

## 行内点击追踪
var _row_pressing: bool = false
var _row_accum: float = 0.0
## 行内拖动过（超阈值）后抑制紧随其后的 pressed，避免拖动被当成点击
var _suppress_press: bool = false

func _ready() -> void:
	GlassStyle.apply_font(%TitleText, "medium", 20)
	GlassStyle.apply_font(%DragBtn, "regular", 24)
	GlassStyle.apply_font(%RemoveBtn, "regular", 22)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	pressed.connect(_on_pressed)
	%RemoveBtn.pressed.connect(func(): remove_requested.emit(index))
	# 拖动把手是 STOP（点它不触发"播放该首"），把它的拖拽事件转交列表处理；
	# 拖拽状态存在列表上，所以调序引起的整表重建不会把拖动中断。
	%DragBtn.gui_input.connect(_on_drag_btn_input)
	gui_input.connect(_on_row_input)

## 转交拖动把手的按下/松开给列表：位移由列表按鼠标位置轮询现算（调序会重建行、
## 释放把手节点，焦点会丢，所以不依赖把手收到 motion/release）
func _on_drag_btn_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		drag_requested.emit(index, mb.pressed)

## 面板隐藏/列表重建后放弃当前点击追踪，避免隐藏后仍处理残留事件
func cancel_drag() -> void:
	_row_pressing = false
	_row_accum = 0.0

## current=true 时按钮处于按下态（由面板按 playlist_index 同步）
func setup_with(p_midi: MidiData, idx: int, current: bool, animate_in: bool = false) -> void:
	midi = p_midi
	index = idx
	is_current = current
	if animate_in:
		modulate.a = 0.0
		AniMGR.animate_fade_in(self, 0.22, "plitem_%d" % get_instance_id())
	%TitleText.set_scroll_text("" if p_midi == null else (
		p_midi.song_name if not p_midi.song_name.is_empty() else p_midi.name))
	if button_pressed != current:
		set_pressed_no_signal(current)

func _on_pressed() -> void:
	if _suppress_press:
		_suppress_press = false
		return
	if index >= 0:
		activated.emit(index)

## 行内按下→松开 = 点击（由 Button 自身发 pressed）；拖动则不 accept，
## 事件继续冒泡给上层滚列表；拖动过则置抑制位吞掉这一次 clicked
func _on_row_input(event: InputEvent) -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		cancel_drag()
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			_row_pressing = true
			_row_accum = 0.0
			_suppress_press = false
		else:
			_row_pressing = false
	elif event is InputEventMouseMotion and _row_pressing:
		var mm := event as InputEventMouseMotion
		if mm.button_mask & MOUSE_BUTTON_MASK_LEFT:
			_row_accum += mm.relative.y
			if absf(_row_accum) > DRAG_THRESHOLD:
				_suppress_press = true


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

func _glass_box(bg: Color, border: Color) -> StyleBoxFlat:
	return GlassStyle.glass_box(bg, border, 4.0)

func _style_row_button(btn: Button) -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.75)
	var normal_bg := Color(1, 1, 1, 0.28) if light else Color(0.031, 0.035, 0.051, 0.24)
	var hover_bg := Color(1, 1, 1, 0.45) if light else Color(0.031, 0.035, 0.051, 0.36)
	var pressed_bg := Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24)
	var normal := _glass_box(normal_bg, border)
	var hover := _glass_box(hover_bg, hover_border)
	var pressed_style := _glass_box(pressed_bg, hover_border)
	for sb in [normal, hover, pressed_style]:
		sb.content_margin_left = 8.0
		sb.content_margin_right = 8.0
		sb.content_margin_top = 2.0
		sb.content_margin_bottom = 2.0
	var focus := GlassStyle.focus_box(accent)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed_style)
	btn.add_theme_stylebox_override("hover_pressed", pressed_style)
	btn.add_theme_stylebox_override("focus", focus)
	btn.add_theme_color_override("font_color", GlassStyle.text_secondary())
	btn.add_theme_color_override("font_hover_color", GlassStyle.text_primary())
	btn.add_theme_color_override("font_pressed_color", accent_text)
	btn.add_theme_color_override("font_focus_color", GlassStyle.text_primary())

func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.75)
	var normal := _glass_box(Color(1, 1, 1, 0.30) if light else Color(0.031, 0.035, 0.051, 0.26), border)
	var hover := _glass_box(Color(1, 1, 1, 0.46) if light else Color(0.031, 0.035, 0.051, 0.38), hover_border)
	var pressed_style := _glass_box(Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24), hover_border)
	for sb in [normal, hover, pressed_style]:
		sb.content_margin_left = 10.0
		sb.content_margin_right = 10.0
		sb.content_margin_top = 4.0
		sb.content_margin_bottom = 4.0
	var focus := GlassStyle.focus_box(accent)
	add_theme_stylebox_override("normal", normal)
	add_theme_stylebox_override("hover", hover)
	add_theme_stylebox_override("pressed", pressed_style)
	add_theme_stylebox_override("hover_pressed", pressed_style)
	add_theme_stylebox_override("focus", focus)
	%TitleText.call("set_locked_color", GlassStyle.text_primary())
	%TitleText.add_theme_color_override("font_color", GlassStyle.text_primary())
	%TitleText.add_theme_color_override("font_pressed_color", accent_text)
	_style_row_button(%DragBtn)
	_style_row_button(%RemoveBtn)
