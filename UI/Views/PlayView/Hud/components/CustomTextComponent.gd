extends HudComponent

## 自定义固定文本：内容、字号、颜色全部由参数指定，不消费任何展示数据。

var _label: Label = null
var _bg_sb: StyleBoxFlat = null


func get_variants() -> Array:
	return [
		{"name": "普通"},
		{"name": "描边"},
		{"name": "背景块"},
	]


func default_params() -> Dictionary:
	return {
		"text": "自定义文本",
		"font_size": 32,
		"color": "#DCE0EA",
		"outline_size": 8,
		"bg_alpha": 0.35,
		"align": 1,
	}


func get_param_schema() -> Array:
	return [
		{"key": "text", "name": "文本内容", "type": "string"},
		{"key": "font_size", "name": "字号", "type": "int", "min": 8, "max": 200, "step": 1},
		{"key": "color", "name": "文字颜色", "type": "color"},
		{"key": "outline_size", "name": "描边宽度", "type": "int", "min": 0, "max": 30, "step": 1},
		{"key": "bg_alpha", "name": "背景块不透明度", "type": "float", "min": 0.0, "max": 1.0, "step": 0.05},
		{"key": "align", "name": "对齐", "type": "option", "options": ["左", "中", "右"]},
	]


func _align() -> int:
	match int(get_param("align", 1)):
		0:
			return HORIZONTAL_ALIGNMENT_LEFT
		2:
			return HORIZONTAL_ALIGNMENT_RIGHT
		_:
			return HORIZONTAL_ALIGNMENT_CENTER


func _color() -> Color:
	return Color.from_string(String(get_param("color", "#F2F5FB")), Color.WHITE)


func _build_content() -> void:
	var v := get_variant()
	var c := _color()
	_label = _make_label(String(get_param("text", "")), maxi(1, int(get_param("font_size", 32))), _align())
	_label.add_theme_color_override("font_color", c)
	if v == 1:
		_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
		_label.add_theme_constant_override("outline_size", maxi(0, int(get_param("outline_size", 8))))
		add_child(_label)
		_content = _label
	elif v == 2:
		var pc := PanelContainer.new()
		pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# 运行时创建的背景块使用半透明暗色玻璃样式盒，边框跟随主题强调色
		_bg_sb = _stage_glass_box("violet", 4.0, 12.0, 8.0)
		_style_bg_sb()
		pc.add_theme_stylebox_override("panel", _bg_sb)
		pc.add_child(_label)
		add_child(pc)
		_content = pc
	else:
		add_child(_label)
		_content = _label


func _style_bg_sb() -> void:
	if _bg_sb == null:
		return
	var a := clampf(float(get_param("bg_alpha", 0.35)), 0.0, 1.0)
	if a <= 0.01:
		_bg_sb.bg_color = Color(0, 0, 0, 0)
		_bg_sb.border_color = Color(0, 0, 0, 0)
		_bg_sb.shadow_color = Color(0, 0, 0, 0)
		_bg_sb.shadow_size = 0
		return
	var ac := GlassStyle.accent_source("violet")
	_bg_sb.bg_color = Color(0.031, 0.035, 0.051, clampf(0.30 + a * 0.45, 0.30, 0.75))
	_bg_sb.border_color = Color(ac.r, ac.g, ac.b, 0.35 + a * 0.25)
	_bg_sb.shadow_color = Color(0, 0, 0, 0.35)
	_bg_sb.shadow_size = 8


func on_theme_changed() -> void:
	if _bg_sb != null:
		_style_bg_sb()
