extends Control
## 成绩举报确认弹窗：全屏遮罩 + 居中毛玻璃面板，收集举报原因后提交。
## 由 PopupWindow 实例化并挂到弹窗根节点，作为第二层确认弹窗；布局与信号连接见同名 .tscn。

signal submitted(reason: String)
signal cancelled()

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

var _max_length: int = 200
## 标题/正文/占位/提示均保存模板与参数，语言切换时重算
var _title_template: String = ""
var _title_args: Array = []
var _message_template: String = ""
var _message_args: Array = []
var _placeholder_template: String = ""
var _hint_template: String = ""
var _hint_args: Array = []

@onready var _dim: ColorRect = %Dim
@onready var _panel: PanelContainer = %Panel
@onready var _title_label: Label = %TitleLabel
@onready var _message_label: Label = %MessageLabel
@onready var _input_edit: TextEdit = %ReasonEdit
@onready var _hint_label: Label = %HintLabel
@onready var _cancel_btn: Button = %CancelButton
@onready var _submit_btn: Button = %SubmitButton

func _ready() -> void:
	# 标题/说明/占位/提示均来自 I18n 译文，关闭自动翻译避免二次翻译
	for node in [_title_label, _message_label, _hint_label]:
		(node as Control).auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_input_edit.set_auto_translate_mode(Control.AUTO_TRANSLATE_MODE_DISABLED)
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	else:
		push_warning("ScoreReportDialog: ThemeMGR 不可用，未能注册主题刷新")
	apply_theme()

func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
	else:
		push_warning("ScoreReportDialog: ThemeMGR 不可用，跳过主题注销")

## 打开举报弹窗：title/message/placeholder 为界面词条模板（raw key），message_args 为格式化参数；重置输入与提示
func open(title: String = "举报成绩",
		message: String = "请填写举报原因，确认后将提交举报",
		placeholder: String = "请输入举报原因", max_length: int = 200,
		message_args: Array = []) -> void:
	_max_length = maxi(max_length, 1)
	_title_template = title
	_title_args = []
	_message_template = message
	_message_args = message_args.duplicate()
	_placeholder_template = placeholder
	_refresh_texts()
	_input_edit.text = ""
	_set_hint("")
	visible = true
	if FocusMGR == null:
		push_warning("ScoreReportDialog: FocusMGR 不可用，跳过焦点设置")
	elif FocusMGR.is_keyboard_mode():
		call_deferred(&"_focus_input")

## 按当前语言刷新标题/正文/输入框占位
func _refresh_texts() -> void:
	_title_label.text = I18n.fmt(_title_template, _title_args)
	_message_label.text = I18n.fmt(_message_template, _message_args)
	_input_edit.placeholder_text = I18n.t(_placeholder_template)

func _on_language_changed(_language_index: int) -> void:
	if not visible:
		return
	_refresh_texts()
	if not _hint_template.is_empty():
		_hint_label.text = I18n.fmt(_hint_template, _hint_args)

## 当前是否处于打开状态
func is_open() -> bool:
	return visible

## 供外层弹窗判断是否应把 Esc 交给本弹窗处理
func wants_escape() -> bool:
	return visible

## 隐藏弹窗（不发出信号）
func close() -> void:
	if not visible:
		return
	visible = false

## 按当前深浅色刷新遮罩、面板、文字、输入框与按钮样式
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	_dim.color = Color(0.0, 0.0, 0.0, 0.55 if light else 0.66)

	var panel_bg := Color(1.0, 1.0, 1.0, 0.92) \
		if light else Color(0.031, 0.035, 0.051, 0.92)
	var panel_border := Color(0.05, 0.06, 0.1, 0.18) \
		if light else Color(1.0, 1.0, 1.0, 0.16)
	var panel_sb := GlassStyle.glass_box(panel_bg, panel_border, 4.0, 20)
	panel_sb.content_margin_left = 28.0
	panel_sb.content_margin_right = 28.0
	panel_sb.content_margin_top = 24.0
	panel_sb.content_margin_bottom = 24.0
	_panel.add_theme_stylebox_override("panel", panel_sb)

	GlassStyle.apply_font(_title_label, "semibold", 22)
	_title_label.add_theme_color_override("font_color", GlassStyle.text_primary())
	GlassStyle.apply_font(_message_label, "regular", 15)
	_message_label.add_theme_color_override("font_color", GlassStyle.text_secondary())
	GlassStyle.apply_font(_hint_label, "regular", 13)
	_hint_label.add_theme_color_override("font_color", GlassStyle.status_text_color("error"))

	_input_edit.add_theme_stylebox_override("normal",
		GlassStyle.input_box("normal", 4.0, 12.0, 12.0, 10.0))
	_input_edit.add_theme_stylebox_override("focus",
		GlassStyle.input_box("focus", 4.0, 12.0, 12.0, 10.0))
	_input_edit.add_theme_stylebox_override("read_only",
		GlassStyle.input_box("read_only", 4.0, 12.0, 12.0, 10.0))
	GlassStyle.apply_font(_input_edit, "regular", 16)
	var primary := GlassStyle.text_primary()
	_input_edit.add_theme_color_override("font_color", primary)
	_input_edit.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	_input_edit.add_theme_color_override("font_readonly_color", GlassStyle.text_dim())
	_input_edit.add_theme_color_override("caret_color", GlassStyle.accent_text("violet"))
	_input_edit.add_theme_color_override("selection_color",
		Color(GlassStyle.accent_fill("violet"), 0.28))

	GlassStyle.apply_font(_cancel_btn, "medium", 16)
	GlassStyle.apply_ghost_button(_cancel_btn)
	var accent := GlassStyle.accent_fill("violet")
	_cancel_btn.add_theme_color_override("font_focus_color", primary)
	_cancel_btn.add_theme_color_override("font_pressed_color", accent)
	_cancel_btn.add_theme_color_override("font_hover_pressed_color", accent)

	GlassStyle.apply_font(_submit_btn, "medium", 16)
	GlassStyle.apply_violet_button(_submit_btn)

func _focus_input() -> void:
	if not visible:
		return
	_input_edit.grab_focus()

func _set_hint(template: String, args: Array = []) -> void:
	_hint_template = template
	_hint_args = args.duplicate()
	_hint_label.text = I18n.fmt(template, args) if not template.is_empty() else ""

func _on_text_changed() -> void:
	_set_hint("")

func _on_submit_pressed() -> void:
	var reason := _input_edit.text.strip_edges()
	if reason.is_empty():
		_set_hint("请填写举报原因")
		_focus_input()
		return
	if reason.length() > _max_length:
		_set_hint("举报原因不能超过 %d 字", [_max_length])
		_focus_input()
		return
	_set_hint("")
	close()
	submitted.emit(reason)

func _request_cancel() -> void:
	if not visible:
		return
	close()
	cancelled.emit()

func _on_dim_gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null:
		return
	if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		_request_cancel()

func _input(event: InputEvent) -> void:
	if not visible:
		return
	if get_viewport().is_input_handled():
		return
	if event.is_action_pressed(&"ui_cancel", true, true):
		_request_cancel()
		get_viewport().set_input_as_handled()
