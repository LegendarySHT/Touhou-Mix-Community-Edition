extends HudComponent

## 调试信息组件：实时显示 FPS / 帧时间 / 渲染与内存指标。
## 不消费 PlayHud 展示数据，按 refresh_interval 自行定时刷新；
## 编辑模式下同样实时刷新，并可在参数里调整字号、开关与颜色。

## 预留宽度用的样例文本（按最宽数值估算，避免数值位数变化导致布局抖动）
const SAMPLE_FPS := "FPS: 999 (99.99 ms)"
const SAMPLE_RENDER_COMPACT := "DC 99999 | Obj 99999"

var _label: Label = null
var _elapsed: float = 0.0
## 是否已按最宽样例预留宽度（字体还未就绪时退回每次文本变化都重排）
var _fixed_width: bool = false


func get_variants() -> Array:
	return [
		{"name": "多行"},
		{"name": "单行"},
	]


func default_params() -> Dictionary:
	return {
		"font_size": 20,
		"refresh_interval": 0.5,
		"show_render": true,
		"show_memory": true,
		"color": "#D8DCE6",
		"align": 0,
	}


func get_param_schema() -> Array:
	return [
		{"key": "font_size", "name": "字号", "type": "int", "min": 8, "max": 120, "step": 1},
		{"key": "refresh_interval", "name": "刷新间隔(秒)", "type": "float",
			"min": 0.1, "max": 5.0, "step": 0.1},
		{"key": "show_render", "name": "显示渲染信息", "type": "bool"},
		{"key": "show_memory", "name": "显示内存信息", "type": "bool"},
		{"key": "color", "name": "文字颜色", "type": "color"},
		{"key": "align", "name": "对齐", "type": "option", "options": ["左", "中", "右"]},
	]


func _align() -> int:
	match int(get_param("align", 0)):
		1:
			return HORIZONTAL_ALIGNMENT_CENTER
		2:
			return HORIZONTAL_ALIGNMENT_RIGHT
		_:
			return HORIZONTAL_ALIGNMENT_LEFT


func _build_content() -> void:
	var fs := maxi(1, int(get_param("font_size", 20)))
	_label = _make_label("", fs, _align())
	# 文本由 I18n 预翻译，关闭自动翻译避免二次翻译
	_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_label.add_theme_color_override("font_color",
		Color.from_string(String(get_param("color", "#D8DCE6")), HUD_TEXT))
	add_child(_label)
	_content = _label
	_fixed_width = false
	_reserve_width(fs)
	_elapsed = 0.0
	_refresh_text()


## 语言切换后按新译文重算预留宽度与当前文本
func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_instance_valid(_label):
		_reserve_width(maxi(1, int(get_param("font_size", 20))))
		_elapsed = maxf(0.1, float(get_param("refresh_interval", 0.5)))
		_refresh_text()


## 按当前变体与开关最宽的样例文本预留宽度，避免数字位数变化时重排
func _reserve_width(fs: int) -> void:
	var font := _label.get_theme_font("font")
	if font == null:
		return
	var show_render := bool(get_param("show_render", true))
	var show_memory := bool(get_param("show_memory", true))
	var samples: PackedStringArray = PackedStringArray([SAMPLE_FPS])
	if get_variant() == 1:
		if show_render:
			samples.append(SAMPLE_RENDER_COMPACT)
		if show_memory:
			samples.append(I18n.fmt("内存 %.1f/%.1f MB", [9999.9, 9999.9]))
		samples = PackedStringArray([" | ".join(samples)])
	else:
		if show_render:
			samples.append(I18n.fmt("渲染: DrawCalls %d | Objects %d", [99999, 99999]))
		if show_memory:
			samples.append(I18n.fmt("内存: %.1f MB / 峰值 %.1f MB", [9999.9, 9999.9]))
	var w := 0.0
	for t in samples:
		w = maxf(w, font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x)
	if w <= 0.0:
		return
	_fixed_width = true
	_label.custom_minimum_size.x = w


func _process(delta: float) -> void:
	if _label == null:
		return
	var interval := maxf(0.1, float(get_param("refresh_interval", 0.5)))
	if not is_visible_in_tree():
		# 隐藏期间不刷新；重新显示后第一帧立即补一次
		_elapsed = interval
		return
	_elapsed += delta
	if _elapsed < interval:
		return
	_elapsed = 0.0
	_refresh_text()


func _refresh_text() -> void:
	if _label == null:
		return
	var fps := Engine.get_frames_per_second()
	var frame_ms := 1000.0 / maxf(1.0, float(fps))
	var draw_calls := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	var objects_in_frame := int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
	var bytes_per_mb := 1024.0 * 1024.0
	var static_bytes := float(Performance.get_monitor(Performance.MEMORY_STATIC))
	var static_max_bytes := float(Performance.get_monitor(Performance.MEMORY_STATIC_MAX))
	var memory_static_mb := static_bytes / bytes_per_mb
	var memory_static_max_mb := static_max_bytes / bytes_per_mb
	var show_render := bool(get_param("show_render", true))
	var show_memory := bool(get_param("show_memory", true))
	var txt := ""
	if get_variant() == 1:
		var parts := PackedStringArray()
		parts.append("FPS: %d (%.2f ms)" % [fps, frame_ms])
		if show_render:
			parts.append("DC %d | Obj %d" % [draw_calls, objects_in_frame])
		if show_memory:
			parts.append(I18n.fmt("内存 %.1f/%.1f MB", [memory_static_mb, memory_static_max_mb]))
		txt = " | ".join(parts)
	else:
		var lines := PackedStringArray()
		lines.append("FPS: %d (%.2f ms)" % [fps, frame_ms])
		if show_render:
			lines.append(I18n.fmt("渲染: DrawCalls %d | Objects %d", [draw_calls, objects_in_frame]))
		if show_memory:
			lines.append(I18n.fmt("内存: %.1f MB / 峰值 %.1f MB", [memory_static_mb, memory_static_max_mb]))
		txt = "\n".join(lines)
	if _label.text == txt:
		return
	_label.text = txt
	if not _fixed_width:
		apply_layout()


func on_state(_state: Dictionary) -> void:
	pass
