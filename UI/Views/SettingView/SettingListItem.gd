extends ListItemBase
class_name SettingItem

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const VALUE_LINE_EDIT_SCENE := preload("res://UI/Views/SettingView/ValueLineEdit.tscn")
const VALUE_COLOR_SCENE := preload("res://UI/Views/SettingView/ValueColor.tscn")
const VALUE_OPTION_SCENE := preload("res://UI/Views/SettingView/ValueOption.tscn")
const VALUE_BUTTON_SCENE := preload("res://UI/Views/SettingView/ValueButton.tscn")

# 输入框样式盒按主题与参数缓存，避免每个设置项重复分配
static var _input_box_cache: Dictionary = {}
static var _picker_box_cache: Dictionary = {}

var id: String = ""

enum ValueType {
	TYPE_OPTION,
	TYPE_COLOR,
	TYPE_LINE_EDIT,
	TYPE_BUTTON,
}

var value_type: ValueType
var value_node: Control

var _can_edit_alpha: bool = false

# 持有 SettingList 引用，用于 on_click / options_provider 回调
var setting_list: Node = null

# 添加信号，用于通知值改变
signal value_changed(id: String, value: Variant)
signal value_committed(id: String)
signal option_popup_about_to_show(id: String)

func _ready() -> void:
	ThemeMGR.register_theme_applier(self)


## 固定字体只应用一次；值控件在 setup_item 中计算
func _apply_static_fonts() -> void:
	GlassStyle.apply_font(get_node("Name") as Label, "semibold", 32)
	GlassStyle.apply_font(get_node("Desc") as Label, "regular", 20)
	if not is_instance_valid(value_node):
		return
	match value_type:
		ValueType.TYPE_OPTION:
			var opt := value_node as OptionButton
			GlassStyle.apply_font(opt, "medium", 26)
			GlassStyle.apply_popup_font(opt.get_popup(), "medium", 26)
		ValueType.TYPE_LINE_EDIT:
			GlassStyle.apply_font(value_node.get_node("LineEdit") as LineEdit, "medium", 24)
			GlassStyle.apply_font(value_node.get_node("Label") as Label, "medium", 24)
		ValueType.TYPE_COLOR:
			GlassStyle.apply_font(value_node.get_node("HexColor") as LineEdit, "medium", 24)
		ValueType.TYPE_BUTTON:
			GlassStyle.apply_font(value_node as Button, "medium", 26)


## 固定尺寸只计算一次，与主题配色无关
func _apply_static_layout() -> void:
	if not is_instance_valid(value_node):
		return
	match value_type:
		ValueType.TYPE_OPTION:
			var opt := value_node as OptionButton
			opt.custom_minimum_size = Vector2(maxf(opt.custom_minimum_size.x, 220.0), 56.0)
		ValueType.TYPE_LINE_EDIT:
			var edit := value_node.get_node("LineEdit") as LineEdit
			edit.custom_minimum_size.y = maxf(edit.custom_minimum_size.y, 56.0)
		ValueType.TYPE_COLOR:
			var color_btn := value_node.get_node("ColorPickerButton") as ColorPickerButton
			color_btn.custom_minimum_size = Vector2(maxf(color_btn.custom_minimum_size.x, 60.0), 56.0)
			var hex_edit := value_node.get_node("HexColor") as LineEdit
			hex_edit.custom_minimum_size.y = maxf(hex_edit.custom_minimum_size.y, 56.0)
		ValueType.TYPE_BUTTON:
			var btn := value_node as Button
			btn.custom_minimum_size = Vector2(maxf(btn.custom_minimum_size.x, 220.0), 56.0)
	value_node.custom_minimum_size.y = maxf(value_node.custom_minimum_size.y, 56.0)


## 按当前明暗外观刷新标签与值控件的毛玻璃样式
func apply_theme() -> void:
	var name_label := get_node("Name") as Label
	name_label.add_theme_color_override("font_color", GlassStyle.text_primary())
	var desc_label := get_node("Desc") as Label
	desc_label.add_theme_color_override("font_color", GlassStyle.text_secondary())
	if not is_instance_valid(value_node):
		return
	match value_type:
		ValueType.TYPE_OPTION:
			_style_option(value_node as OptionButton)
		ValueType.TYPE_LINE_EDIT:
			_style_line_edit(value_node.get_node("LineEdit") as LineEdit)
			var unit := value_node.get_node("Label") as Label
			unit.add_theme_color_override("font_color", GlassStyle.text_secondary())
		ValueType.TYPE_COLOR:
			_style_line_edit(value_node.get_node("HexColor") as LineEdit)
			_style_color_picker(value_node.get_node("ColorPickerButton") as ColorPickerButton)
		ValueType.TYPE_BUTTON:
			_style_value_button(value_node as Button)


func _style_cache_key(state: String, radius: int, right_margin: float) -> String:
	var light := "light" if GlassStyle.is_light() else "dark"
	return "%s|%s|%d|%.1f|%s" % [light, state, radius, right_margin, GlassStyle.accent_fill("violet").to_html(false)]


## 输入类控件玻璃底样式盒
func _glass_input_box(state: String = "normal", radius: int = 4, right_margin: float = 12.0) -> StyleBoxFlat:
	var key := _style_cache_key(state, radius, right_margin)
	var cached: StyleBoxFlat = _input_box_cache.get(key)
	if cached != null:
		return cached
	var sb := GlassStyle.input_box(state, float(radius), 16.0, right_margin + 4.0, 8.0)
	_input_box_cache[key] = sb
	return sb


## 取色按钮只画边框，保留中间色块本身
func _glass_picker_box(state: String = "normal") -> StyleBoxFlat:
	var key := _style_cache_key(state, 4, 0.0)
	var cached: StyleBoxFlat = _picker_box_cache.get(key)
	if cached != null:
		return cached
	var sb := GlassStyle.input_box(state, 4.0, 16.0, 4.0, 8.0)
	sb.draw_center = false
	sb.content_margin_left = 2.0
	sb.content_margin_right = 2.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	_picker_box_cache[key] = sb
	return sb

func _style_option(opt: OptionButton) -> void:
	var primary := GlassStyle.text_primary()
	var accent_text := GlassStyle.accent_text("violet")
	opt.add_theme_stylebox_override("normal", _glass_input_box("normal", 4, 34.0))
	opt.add_theme_stylebox_override("hover", _glass_input_box("hover", 4, 34.0))
	opt.add_theme_stylebox_override("pressed", _glass_input_box("pressed", 4, 34.0))
	opt.add_theme_stylebox_override("focus", _glass_input_box("focus", 4, 34.0))
	opt.add_theme_stylebox_override("disabled", _glass_input_box("disabled", 4, 34.0))
	opt.add_theme_color_override("font_color", primary)
	opt.add_theme_color_override("font_hover_color", primary)
	opt.add_theme_color_override("font_pressed_color", accent_text)
	opt.add_theme_color_override("font_hover_pressed_color", accent_text)
	opt.add_theme_color_override("font_focus_color", primary)
	opt.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())


func _style_line_edit(edit: LineEdit) -> void:
	var primary := GlassStyle.text_primary()
	var accent := GlassStyle.accent_fill("violet")
	edit.add_theme_stylebox_override("normal", _glass_input_box("normal"))
	edit.add_theme_stylebox_override("focus", _glass_input_box("focus"))
	edit.add_theme_stylebox_override("read_only", _glass_input_box("read_only"))
	edit.add_theme_color_override("font_color", primary)
	edit.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	edit.add_theme_color_override("font_uneditable_color", GlassStyle.text_dim())
	edit.add_theme_color_override("caret_color", accent)
	edit.add_theme_color_override("selection_color", Color(accent.r, accent.g, accent.b, 0.30))
	edit.add_theme_color_override("font_selected_color", primary)


func _style_color_picker(btn: ColorPickerButton) -> void:
	btn.add_theme_stylebox_override("normal", _glass_picker_box("normal"))
	btn.add_theme_stylebox_override("hover", _glass_picker_box("hover"))
	btn.add_theme_stylebox_override("pressed", _glass_picker_box("pressed"))
	btn.add_theme_stylebox_override("focus", _glass_picker_box("focus"))
	btn.add_theme_stylebox_override("disabled", _glass_picker_box("disabled"))


func _style_value_button(btn: Button) -> void:
	var primary := GlassStyle.text_primary()
	var accent_text := GlassStyle.accent_text("violet")
	btn.add_theme_stylebox_override("normal", _glass_input_box("normal"))
	btn.add_theme_stylebox_override("hover", _glass_input_box("hover"))
	btn.add_theme_stylebox_override("pressed", _glass_input_box("pressed"))
	btn.add_theme_stylebox_override("hover_pressed", _glass_input_box("pressed"))
	btn.add_theme_stylebox_override("focus", _glass_input_box("focus"))
	btn.add_theme_stylebox_override("disabled", _glass_input_box("disabled"))
	btn.add_theme_color_override("font_color", accent_text)
	btn.add_theme_color_override("font_hover_color", primary)
	btn.add_theme_color_override("font_pressed_color", primary)
	btn.add_theme_color_override("font_hover_pressed_color", primary)
	btn.add_theme_color_override("font_focus_color", accent_text)
	btn.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())

func setup_item(ID: String, content: String, desc: String, valueType: ValueType, initial_value: Variant = null, on_click_method: String = "", options_provider_method: String = "") -> Control:
	self.id = ID
	self.value_type = valueType  # 设置value_type

	# 设置标题和描述
	var name_label := get_node("Name") as Label
	name_label.text = content

	var desc_label := get_node("Desc") as Label
	desc_label.text = desc

	# 创建对应的值控件
	var v_node: Control = null
	match valueType:
		ValueType.TYPE_OPTION:
			v_node = VALUE_OPTION_SCENE.instantiate()
			var option_btn: OptionButton = v_node
			# 连接拖拽判定后的确认信号，仅在有效点选时通知值变化
			option_btn.connect("item_confirmed", Callable(self, "_on_option_selected"))

			var popup_menu: PopupMenu = option_btn.get_popup()
			popup_menu.about_to_popup.connect(_on_popup_menu_popup.bind(popup_menu))

			# 若声明了 options_provider，调用它填充选项，并在 about_to_popup 时刷新
			if options_provider_method != "" and setting_list:
				var provider := Callable(setting_list, options_provider_method)
				_refresh_options_from_provider(provider, option_btn, initial_value)
				# about_to_popup 时重新刷新
				popup_menu.about_to_popup.connect(_on_popup_refresh_provider.bind(provider, option_btn))

		ValueType.TYPE_COLOR:
			v_node = VALUE_COLOR_SCENE.instantiate()
			var btn: ColorPickerButton = v_node.get_node("ColorPickerButton")

			var color_edit: LineEdit = v_node.get_node("HexColor")
			btn.color_changed.connect(_on_color_changed.bind(color_edit))
			color_edit.text_changed.connect(_on_color_changed.bind(btn))

			ThemeMGR.setup_color_picker(btn, false)

		ValueType.TYPE_LINE_EDIT:
			v_node = VALUE_LINE_EDIT_SCENE.instantiate()
			var line_edit: LineEdit = v_node.get_node("LineEdit")
			if line_edit:
				line_edit.connect("text_changed", Callable(self, "_on_text_changed"))
				line_edit.editing_toggled.connect(Callable(self, "_on_line_edit_editing_toggled"))

		ValueType.TYPE_BUTTON:
			v_node = setting_list.make_value_button()
			var btn: Button = v_node
			# 若声明了 on_click，直接连接到 SettingList 上的方法（绕过 value_changed 信号）
			if on_click_method != "" and setting_list:
				btn.connect("pressed", Callable(setting_list, on_click_method))
			else:
				# 回退：未声明 on_click 时走原 value_changed 流程
				btn.connect("pressed", Callable(self, "_on_button_pressed"))

	value_node = v_node

	# 父节点是grid容器，所以添加到父节点
	get_parent().add_child(v_node)

	# 设置初始值（TYPE_OPTION 已在 _refresh_options_from_provider 内选中，避免覆盖）
	if initial_value != null and valueType != ValueType.TYPE_OPTION:
		set_value(initial_value)
	_apply_static_fonts()
	_apply_static_layout()
	apply_theme()

	return v_node

# 从 provider 获取选项列表并填充 OptionButton，同时尝试选中当前值对应的索引
func _refresh_options_from_provider(provider: Callable, option_btn: OptionButton, initial_value: Variant) -> void:
	var options: Array = provider.call()
	option_btn.clear()
	for i in range(options.size()):
		option_btn.add_item(options[i], i)
	# 尝试选中当前值对应的索引
	var default_index := 0
	if initial_value is String and not initial_value.is_empty():
		for i in range(options.size()):
			if options[i] == initial_value:
				default_index = i
				break
	if default_index >= 0 and default_index < options.size():
		option_btn.select(default_index)

# about_to_popup 时重新从 provider 刷新选项列表，保持当前选中项不变
func _on_popup_refresh_provider(provider: Callable, option_btn: OptionButton) -> void:
	var current_text := option_btn.text
	var options: Array = provider.call()
	option_btn.clear()
	for i in range(options.size()):
		option_btn.add_item(options[i], i)
	# 尝试恢复选中项
	var idx := options.find(current_text)
	if idx >= 0:
		option_btn.select(idx)
	else:
		option_btn.select(0)

# 更新弹出菜单样式
func _on_popup_menu_popup(popup_menu: PopupMenu) -> void:
	option_popup_about_to_show.emit(id)
	await get_tree().process_frame
	popup_menu.position.y += 20
	popup_menu.position.x -= 20

# 获取当前值
func get_value() -> Variant:
	if not value_node:
		return null

	match value_type:
		ValueType.TYPE_OPTION:
			var option_btn: OptionButton = value_node
			if option_btn:
				return option_btn.selected
			return 0

		ValueType.TYPE_COLOR:
			var color_btn: ColorPickerButton = value_node.get_node("ColorPickerButton")
			if color_btn:
				return color_btn.color
			return Color.WHITE

		ValueType.TYPE_LINE_EDIT:
			var line_edit: LineEdit = value_node.get_node("LineEdit")
			if line_edit:
				return line_edit.text
			return ""

		ValueType.TYPE_BUTTON:
			# 按钮类型无持久值
			return null

	return null

# 设置值
func set_value(value: Variant) -> void:
	if not value_node:
		return

	match value_type:
		ValueType.TYPE_OPTION:
			var option_btn: OptionButton = value_node
			if option_btn and value is int:
				option_btn.select(value)

		ValueType.TYPE_COLOR:
			var color_btn: ColorPickerButton = value_node.get_node("ColorPickerButton")
			if color_btn:
				if value is Color:
					color_btn.color = value
				elif value is String and value.is_valid_html_color():
					color_btn.color = Color(value)
				value_node.get_node("HexColor").text = "#%s" % (value if value is String else value.to_html(_can_edit_alpha))

		ValueType.TYPE_LINE_EDIT:
			var line_edit: LineEdit = value_node.get_node("LineEdit")
			if line_edit:
				line_edit.text = str(value)

		ValueType.TYPE_BUTTON:
			# 按钮类型无需设置值
			pass

# 设置选项（仅用于TYPE_OPTION）
func set_options(options: Array, default_index: int = 0) -> void:
	if value_type != ValueType.TYPE_OPTION or not value_node:
		return
	
	var option_btn: OptionButton = value_node
	if option_btn:
		option_btn.clear()
		for i in range(options.size()):
			option_btn.add_item(options[i], i)
		
		if default_index >= 0 and default_index < options.size():
			option_btn.select(default_index)

# 设置颜色按钮参数（presets/sampler 参数已废弃：统一由 ThemeMGR.setup_color_picker 固定为关闭）
func set_color_picker_options(edit_alpha: bool = true, _presets_visible: bool = false, _sampler_visible: bool = false) -> void:
	if value_type != ValueType.TYPE_COLOR or not value_node:
		return
	
	_can_edit_alpha = edit_alpha

	var color_btn: ColorPickerButton = value_node.get_node("ColorPickerButton")
	if color_btn:
		ThemeMGR.setup_color_picker(color_btn, edit_alpha)

# 设置行编辑属性
func set_line_edit_properties(placeholder: String = "", secret: bool = false, unit: String = "") -> void:
	if value_type != ValueType.TYPE_LINE_EDIT or not value_node:
		return
	
	var line_edit: LineEdit = value_node.get_node("LineEdit")
	if line_edit:
		line_edit.placeholder_text = placeholder
		line_edit.secret = secret
		
		var un: Label = value_node.get_node("Label")
		if not unit.is_empty():
			un.text = unit
			un.visible = true


# 信号处理函数
func _on_option_selected(index: int) -> void:
	emit_signal("value_changed", id, index)

func _on_color_changed(color, node) -> void:
	node.set_block_signals(true)

	if node is LineEdit:
		node.text = "#%s"% color.to_html(_can_edit_alpha)
	elif node is ColorPickerButton and color.is_valid_html_color():
		node.color = color

	node.set_block_signals(false)
	emit_signal("value_changed", id, color)

func _on_text_changed(new_text: String) -> void:
	emit_signal("value_changed", id, new_text)

## 行编辑结束（失焦或回车）后通知列表按最终合法值回填显示
func _on_line_edit_editing_toggled(toggled_on: bool) -> void:
	if not toggled_on:
		emit_signal("value_committed", id)

# 按钮点击：emit value_changed(id, null)，由 SettingList 区分处理
func _on_button_pressed() -> void:
	emit_signal("value_changed", id, null)

# 启用/禁用设置项
func set_enabled(enabled: bool) -> void:
	match value_type:
		ValueType.TYPE_OPTION:
			var option_btn: OptionButton = value_node
			if option_btn:
				option_btn.disabled = not enabled

		ValueType.TYPE_COLOR:
			var color_btn: ColorPickerButton = value_node.get_node("ColorPickerButton")
			if color_btn:
				color_btn.disabled = not enabled
				# 禁用不止降透明度：整体降到 0.45 之后，浅色下几乎看不出这个方块"熄火"了。
				# 叠一层灰罩（灰 + 白符号）让它在两种模式下都明确是"不可用"。
				color_btn.modulate = Color(0.6, 0.6, 0.6, 0.55) if not enabled else Color.WHITE
			# HexColor 是 ColorPickerButton 的兄弟节点，只禁按钮的话输入框还能打字
			var hex_edit: LineEdit = value_node.get_node("HexColor")
			hex_edit.editable = enabled
			hex_edit.focus_mode = Control.FOCUS_ALL if enabled else Control.FOCUS_NONE

		ValueType.TYPE_LINE_EDIT:
			var line_edit: LineEdit = value_node.get_node("LineEdit")
			if line_edit:
				line_edit.editable = enabled
				# LineEdit 在 editable=false 时仍可被 Tab/方向键聚焦，一并关掉才真的"跳过"
				line_edit.focus_mode = Control.FOCUS_ALL if enabled else Control.FOCUS_NONE

		ValueType.TYPE_BUTTON:
			var btn: Button = value_node
			if btn:
				btn.disabled = not enabled

# 清理函数
func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)
	if value_node:
		value_node.queue_free()
