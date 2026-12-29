## 顶部横幅通知
## 收到消息后从屏幕上方下滑入场 → 停留 HOLD_DURATION 秒 → 上滑出场。
## 显示期间再来消息则排队，等上一条走完依次弹出；鼠标悬停时暂停倒计时。
##
## 外部调用：
##   EvtBus.notify("已保存", func(): print("clicked"))
##   EvtBus.notify("已导入 %s", Callable(), ["song.mid"])
extends PanelContainer

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 点击横幅（回调之外额外广播，便于埋点/联动）
signal clicked(text: String)
## 一条通知完整走完（出场上滑结束）
signal closed

## 停留时长（秒）
const HOLD_DURATION := 5.0
## 入场 / 出场时长（秒）
const SLIDE_IN_DURATION := 0.35
const SLIDE_OUT_DURATION := 0.26
## 相邻两条通知之间的间隔（秒）
const QUEUE_GAP := 0.12
## 出场滑出屏幕的额外余量（px）
const SLIDE_MARGIN := 16.0
## 横幅最大宽度（占视口比例），超出按省略号截断
const MAX_WIDTH_RATIO := 0.8
## 按钮高亮圆角与各态不透明度
const BTN_CORNER_RADIUS := 4
const BTN_STATE_ALPHA := {"hover": 0.06, "pressed": 0.12, "hover_pressed": 0.08}

## 场景里配置的默认图标
var _default_icon: Texture2D = null
## 当前显示中的条目 {text, args, on_click, icon}
var _current: Dictionary = {}
## 待显示队列
var _queue: Array[Dictionary] = []
## 入场 → 停留 → 出场整条补间（悬停暂停用）
var _tween: Tween = null
var _playing := false
## 当前这条是否带点击回调：不带则不给手型光标与 hover 高亮，避免暗示可点
var _clickable := false

func _ready() -> void:
	_default_icon = %NotiBannerBtn.icon
	visible = false
	offset_transform_position = Vector2.ZERO
	custom_minimum_size = Vector2(0, 48)
	%NotiBannerBtn.add_theme_constant_override("h_separation", 10)
	%NotiBannerBtn.add_theme_constant_override("icon_max_width", 24)
	%NotiBannerBtn.expand_icon = true
	%NotiBannerBtn.mouse_filter = Control.MOUSE_FILTER_STOP
	# 文本由本控件按当前语言格式化后写入，关闭自动翻译避免二次翻译
	%NotiBannerBtn.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%NotiBannerBtn.pressed.connect(_on_btn_pressed)
	%NotiBannerBtn.mouse_entered.connect(_pause_tween)
	%NotiBannerBtn.mouse_exited.connect(_resume_tween)
	if not EvtBus.notify_requested.is_connected(_on_notify_requested):
		EvtBus.notify_requested.connect(_on_notify_requested)
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	ThemeMGR.register_theme_applier(self)
	apply_theme()

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)
	if EvtBus and EvtBus.notify_requested.is_connected(_on_notify_requested):
		EvtBus.notify_requested.disconnect(_on_notify_requested)
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)

## 弹一条通知
## text: 原文模板 key（args 为空时为纯原文 key）
## on_click: 点击横幅后的回调（可选）
## icon: 覆盖场景默认图标（可选）
## args: 格式化参数（可选）
func notify(text: String, on_click: Callable = Callable(), icon: Texture2D = null,
		args: Array = []) -> void:
	if text.strip_edges().is_empty():
		return
	var item := {"text": text, "args": args.duplicate(), "on_click": on_click, "icon": icon}
	if _playing:
		_queue.append(item)
	else:
		_play_item(item)

## 立即收起当前通知（队列里的继续弹）
func dismiss() -> void:
	_slide_out(true)

## 清空队列并收起
func clear() -> void:
	_queue.clear()
	dismiss()

## 主题刷新：毛玻璃横幅底 + 统一字体尺寸
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var panel: StyleBoxFlat = get_theme_stylebox("panel")
	panel.bg_color = Color(1, 1, 1, 0.82) if light else Color(0.031, 0.035, 0.051, 0.84)
	panel.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(4)
	panel.content_margin_left = 12.0
	panel.content_margin_right = 12.0
	panel.content_margin_top = 4.0
	panel.content_margin_bottom = 4.0
	panel.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)
	panel.shadow_size = 10
	var primary := GlassStyle.text_primary()
	var accent := GlassStyle.accent_text("violet")
	var btn := %NotiBannerBtn as Button
	GlassStyle.apply_font(btn, "medium", 18)
	btn.add_theme_color_override("font_color", primary)
	btn.add_theme_color_override("font_hover_color", accent)
	btn.add_theme_color_override("font_pressed_color", accent)
	btn.add_theme_color_override("font_focus_color", primary)
	btn.add_theme_color_override("icon_normal_color", GlassStyle.accent_fill("violet"))
	btn.add_theme_color_override("icon_hover_color", accent)
	btn.add_theme_color_override("icon_pressed_color", accent)

# ========== 内部 ==========

## 按当前语言把条目的原文模板与参数格式化为显示文本
func _format_item_text(item: Dictionary) -> String:
	var template := str(item.get("text", ""))
	var args: Array = item.get("args", [])
	if I18n != null:
		return I18n.fmt(template, args)
	if args.is_empty():
		return template
	return template % args

## 语言切换后按当前条目重新计算显示文本并重新量宽
func _on_language_changed(_language_index: int) -> void:
	if not _playing or not is_instance_valid(%NotiBannerBtn):
		return
	var final := _format_item_text(_current)
	%NotiBannerBtn.text = final
	_apply_text_layout(final)


func _on_notify_requested(text: String, on_click: Callable, args: Array) -> void:
	notify(text, on_click, null, args)

func _play_item(item: Dictionary) -> void:
	_playing = true
	_current = item
	var final := _format_item_text(item)
	%NotiBannerBtn.text = final
	var icon: Texture2D = item["icon"]
	%NotiBannerBtn.icon = icon if icon != null else _default_icon
	var cb: Variant = item["on_click"]
	_clickable = cb is Callable and cb.is_valid()
	%NotiBannerBtn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if _clickable else Control.CURSOR_ARROW
	visible = true
	_apply_text_layout(final)

	if _tween != null and _tween.is_valid():
		_tween.kill()
	# 起点在屏幕上方外
	offset_transform_position = Vector2(0.0, -(get_combined_minimum_size().y + SLIDE_MARGIN))
	_tween = create_tween()
	_tween.set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_CUBIC)
	_tween.tween_property(self, "offset_transform_position:y", 0.0, SLIDE_IN_DURATION)
	_tween.tween_interval(HOLD_DURATION)
	_tween.tween_callback(_slide_out.bind(false))

## 上滑出场
## from_chain=true 表示由入场补间链的尾回调触发，此时旧补间已走完无需 kill
func _slide_out(from_chain: bool) -> void:
	if not _playing:
		return
	if not from_chain and _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.set_ease(Tween.EASE_IN).set_trans(Tween.TRANS_CUBIC)
	_tween.tween_property(self, "offset_transform_position:y", -(size.y + SLIDE_MARGIN), SLIDE_OUT_DURATION)
	_tween.tween_interval(QUEUE_GAP)
	_tween.tween_callback(_on_closed)

func _on_closed() -> void:
	_playing = false
	_current = {}
	visible = false
	offset_transform_position = Vector2.ZERO
	closed.emit()
	if not _queue.is_empty():
		_play_item(_queue.pop_front())

func _on_btn_pressed() -> void:
	var text := _format_item_text(_current)
	var cb: Variant = _current.get("on_click", null)
	clicked.emit(text)
	# 回调先执行：回调里再 notify 会被排到队尾，随本次收起一起弹出
	if cb is Callable and cb.is_valid():
		cb.call()
	_slide_out(true)

func _pause_tween() -> void:
	if _tween != null and _tween.is_valid() and _tween.is_running():
		_tween.pause()

func _resume_tween() -> void:
	if _tween != null and _tween.is_valid() and not _tween.is_running():
		_tween.play()

## 按视口比例限制宽度，超长文本用省略号截断
func _apply_text_layout(text: String) -> void:
	var _btn: Button = %NotiBannerBtn
	var font := _btn.get_theme_font("font")
	var font_size := _btn.get_theme_font_size("font_size")
	var text_w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var icon_w: float = float(_btn.icon.get_width() + _btn.get_theme_constant("h_separation")) if _btn.icon != null else 0.0
	var padding := get_theme_stylebox("panel").get_minimum_size().x
	var max_w := get_viewport_rect().size.x * MAX_WIDTH_RATIO
	if text_w + icon_w + padding > max_w:
		_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		size = Vector2(max_w, size.y)
	else:
		_btn.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		reset_size()
