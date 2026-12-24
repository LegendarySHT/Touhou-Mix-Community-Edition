extends Control
## 时间偏移分布直方图：以零线居中，左 Early（偏早）、右 Late（偏迟）。
## 数据为 12 档：0~5 为 Early（0~10ms … 50ms+），6~11 为 Late（0~10ms … 50ms+）。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

const BIN_PER_SIDE: int = 6
const BIN_COUNT: int = BIN_PER_SIDE * 2
const BAR_GAP: float = 3.0
const MIN_BAR_HEIGHT: float = 2.0

var _histogram: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
var _total: int = 0
var _max_bin: int = 0
var _reveal: float = 1.0
var _early_color: Color = Color("#22D3EE")
var _late_color: Color = Color("#F472B6")
var _track_color: Color = Color(1, 1, 1, 0.08)
var _zero_color: Color = Color(1, 1, 1, 0.40)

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
	_early_color = GlassStyle.accent_fill("cyan")
	_late_color = GlassStyle.accent_fill("pink")
	_track_color = Color(0.05, 0.06, 0.1, 0.10) if light else Color(1, 1, 1, 0.07)
	_zero_color = Color(0.05, 0.06, 0.1, 0.35) if light else Color(1, 1, 1, 0.38)
	queue_redraw()

func set_histogram(histogram: PackedInt32Array) -> void:
	_histogram = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	var n := mini(histogram.size(), BIN_COUNT)
	var total := 0
	var max_bin := 0
	for i in n:
		var v := maxi(histogram[i], 0)
		_histogram[i] = v
		total += v
		if v > max_bin:
			max_bin = v
	_total = total
	_max_bin = max_bin
	queue_redraw()

func set_reveal(v: float) -> void:
	_reveal = clampf(v, 0.0, 1.0)
	queue_redraw()

func _draw() -> void:
	var w := size.x
	var h := size.y
	if w <= 0.0 or h <= 0.0:
		return
	# 槽底与基线、零线
	draw_rect(Rect2(Vector2.ZERO, size), _track_color, true)
	var base_y := h - 1.0
	draw_line(Vector2(0.0, base_y), Vector2(w, base_y), Color(_zero_color, 0.5), 1.0)
	var zero_x := w * 0.5
	draw_line(Vector2(zero_x, 0.0), Vector2(zero_x, base_y), _zero_color, 1.0)
	if _total <= 0 or _max_bin <= 0:
		return
	var slot_w := w / float(BIN_COUNT)
	var bar_w := maxf(slot_w - BAR_GAP, 1.0)
	var usable_h := maxf(h - 4.0, 1.0)
	# 左半区槽 0..5 对应 Early 50+ → 0~10ms；右半区槽 6..11 对应 Late 0~10ms → 50+
	for slot in BIN_COUNT:
		var side_early := slot < BIN_PER_SIDE
		var bin_idx := (BIN_PER_SIDE - 1 - slot) if side_early else slot
		var count := _histogram[bin_idx]
		if count <= 0:
			continue
		var ratio := float(count) / float(_max_bin)
		var bh := maxf(MIN_BAR_HEIGHT, usable_h * ratio * _reveal)
		var x := slot * slot_w + BAR_GAP * 0.5
		var y := base_y - bh
		var color := _early_color if side_early else _late_color
		var dist_from_center := (BIN_PER_SIDE - 1 - bin_idx) if side_early else (bin_idx - BIN_PER_SIDE)
		var alpha := lerpf(1.0, 0.55, float(dist_from_center) / float(BIN_PER_SIDE - 1))
		draw_rect(Rect2(x, y, bar_w, bh), Color(color, alpha), true)
