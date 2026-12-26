extends Control
## 准度随时间变化折线图：横轴为游玩时间（m:ss），纵轴为准度百分比。
## 数据为按时间排序的点数组（Vector2：x=时间秒，y=准度百分比 0~100）。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 纵轴刻度候选步长（百分比）
const Y_STEPS: Array[float] = [0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 25.0, 50.0]
## 横轴刻度候选步长（秒）
const X_STEPS: Array[float] = [1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 180.0, 300.0, 600.0, 900.0, 1800.0]
const FONT_SIZE := 13
const LINE_WIDTH := 2.6

var _points: Array[Vector2] = []
var _x_max: float = 1.0
var _y_min: float = 0.0
var _y_max: float = 100.0
var _y_step: float = 10.0

var _line_color: Color = Color("#22D3EE")
var _grid_color: Color = Color(1, 1, 1, 0.07)
var _axis_color: Color = Color(1, 1, 1, 0.18)
var _text_color: Color = Color(0.929, 0.933, 0.949, 0.66)
var _font: Font = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)


func apply_theme() -> void:
	var light := GlassStyle.is_light()
	_line_color = GlassStyle.accent_fill("cyan")
	_grid_color = Color(0.05, 0.06, 0.1, 0.10) if light else Color(1, 1, 1, 0.07)
	_axis_color = Color(0.05, 0.06, 0.1, 0.20) if light else Color(1, 1, 1, 0.18)
	_text_color = GlassStyle.text_secondary()
	_font = GlassStyle.font("regular", FONT_SIZE)
	queue_redraw()


## 设置数据点（x=时间秒，y=准度百分比）与横轴总时长（秒）
func set_series(points: Array, duration_sec: float = 0.0) -> void:
	_points.clear()
	for p in points:
		if p is Vector2:
			_points.append(p)
	_points.sort_custom(func(a: Vector2, b: Vector2) -> bool:
		return a.x < b.x)
	var max_x := 0.0
	for p in _points:
		if p.x > max_x:
			max_x = p.x
	_x_max = maxf(maxf(max_x, duration_sec), 1.0)
	_compute_y_axis()
	queue_redraw()


func _compute_y_axis() -> void:
	if _points.is_empty():
		_y_min = 0.0
		_y_max = 100.0
		_y_step = 20.0
		return
	var min_y := 100.0
	var max_y := 0.0
	for p in _points:
		min_y = minf(min_y, p.y)
		max_y = maxf(max_y, p.y)
	var pad := clampf((max_y - min_y) * 0.12, 0.25, 2.0)
	var raw_lo := maxf(0.0, min_y - pad)
	var raw_hi := minf(100.0, max_y + pad)
	var raw_span := maxf(raw_hi - raw_lo, 0.1)
	var raw_step := raw_span / 7.0
	var step: float = Y_STEPS[Y_STEPS.size() - 1]
	for candidate in Y_STEPS:
		if candidate >= raw_step:
			step = candidate
			break
	var lo := maxf(0.0, floorf(raw_lo / step) * step)
	var hi := minf(100.0, ceilf(raw_hi / step) * step)
	if hi - lo < step * 2.0:
		hi = minf(100.0, lo + step * 2.0)
		if hi - lo < step * 2.0:
			lo = maxf(0.0, hi - step * 2.0)
	if hi - lo < step:
		lo = maxf(0.0, hi - step)
	_y_min = lo
	_y_max = maxf(hi, lo + step)
	_y_step = step


func _draw() -> void:
	var w := size.x
	var h := size.y
	if w <= 0.0 or h <= 0.0:
		return
	if _font == null:
		_font = GlassStyle.font("regular", FONT_SIZE)
	var y_count := maxi(1, int(round((_y_max - _y_min) / _y_step)))
	var y_labels: Array[String] = []
	var max_label_w := 0.0
	for i in range(y_count + 1):
		var value := _y_min + float(i) * _y_step
		var text := _format_percent(value)
		y_labels.append(text)
		var tw := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
		max_label_w = maxf(max_label_w, tw)

	var pad_left := maxf(44.0, max_label_w + 14.0)
	var pad_right := 14.0
	var pad_top := 10.0
	var pad_bottom := 28.0
	var plot_w := maxf(w - pad_left - pad_right, 1.0)
	var plot_h := maxf(h - pad_top - pad_bottom, 1.0)
	var plot_bottom := pad_top + plot_h

	# 横向网格与纵轴百分比刻度
	var y_span := maxf(_y_max - _y_min, 0.0001)
	var ascent := _font.get_ascent(FONT_SIZE)
	var descent := _font.get_descent(FONT_SIZE)
	for i in range(y_count + 1):
		var value := _y_min + float(i) * _y_step
		var ratio := clampf((value - _y_min) / y_span, 0.0, 1.0)
		var y := pad_top + plot_h * (1.0 - ratio)
		draw_line(Vector2(pad_left, y), Vector2(pad_left + plot_w, y), _grid_color, 1.0, true)
		var text := y_labels[i]
		var tw := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
		draw_string(_font, Vector2(pad_left - 10.0 - tw, y + (ascent - descent) * 0.5),
			text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, _text_color)

	# 纵向网格与横轴时间刻度
	var x_step := _choose_x_step(plot_w)
	var t := 0.0
	while t <= _x_max + 0.0001:
		var ratio_x := clampf(t / _x_max, 0.0, 1.0)
		var x := pad_left + plot_w * ratio_x
		draw_line(Vector2(x, pad_top), Vector2(x, plot_bottom), _grid_color, 1.0, true)
		var label := _format_seconds(t)
		var tw := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
		var lx := clampf(x - tw * 0.5, 0.0, maxf(w - tw, 0.0))
		draw_string(_font, Vector2(lx, plot_bottom + 19.0), label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, _text_color)
		t += x_step

	# 坐标轴
	draw_line(Vector2(pad_left, pad_top), Vector2(pad_left, plot_bottom), _axis_color, 1.0, true)
	draw_line(Vector2(pad_left, plot_bottom), Vector2(pad_left + plot_w, plot_bottom),
		_axis_color, 1.0, true)

	if _points.is_empty():
		return
	var screen_points := PackedVector2Array()
	for p in _points:
		var nx := clampf(p.x / _x_max, 0.0, 1.0)
		var ny := clampf((p.y - _y_min) / y_span, 0.0, 1.0)
		screen_points.append(Vector2(pad_left + plot_w * nx, pad_top + plot_h * (1.0 - ny)))
	if screen_points.size() == 1:
		draw_circle(screen_points[0], LINE_WIDTH + 1.2, _line_color)
		return
	draw_polyline(screen_points, _line_color, LINE_WIDTH, true)


func _choose_x_step(plot_w: float) -> float:
	var max_ticks := clampi(int(plot_w / 85.0), 3, 8)
	var raw := _x_max / float(max_ticks)
	for step in X_STEPS:
		if step >= raw:
			return step
	return X_STEPS[X_STEPS.size() - 1]


func _format_percent(value: float) -> String:
	if _y_step < 1.0:
		return "%.1f%%" % value
	return "%d%%" % int(round(value))


func _format_seconds(seconds: float) -> String:
	var total := maxi(0, int(floor(seconds + 0.0001)))
	var minutes := int(float(total) / 60.0)
	return "%d:%02d" % [minutes, total % 60]
