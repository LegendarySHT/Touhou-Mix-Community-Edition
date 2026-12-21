extends Control

## 判定分布条：按各判定的数量占比绘制一条分段圆角条，
## 用颜色宽度代替「五个数字排一行」的表格观感。
## Perfect 段再按 10ms 偏差档拆成 5 段紫色，越精准颜色越浅；其余判定保持语义色。
## 只负责画，数据由 ScoreView 通过 set_counts() 推入。

## 判定配色（与 PlayHud / 排行榜保持同一套语义色）
const JUDGE_COLORS: Array[Color] = [
	Color("#FF50FD"),  # Perfect
	Color("#FF7600"),  # Great
	Color("#0AE000"),  # Good
	Color("#1CB0FF"),  # Bad
	Color("#DC3450"),  # Miss
]
## Perfect 细分档配色：0~10ms 最浅，40~50ms 最深，仍属于紫色系。
## 色差刻意收窄，只保留可辨识的深浅层次；最深档保持不变。
const PERFECT_BIN_COLORS: Array[Color] = [
	Color("#DC96F0"),
	Color("#CF7CE9"),
	Color("#C262E2"),
	Color("#B548DB"),
	Color("#A62ED6"),
]
## 段与段之间的留白（像素）
const SEGMENT_GAP := 4.0
## Perfect 内部相邻档之间的额外留白系数：0 表示紧密相接、相接处为直线。
## Perfect 与其他判定、以及其他判定彼此之间仍使用 SEGMENT_GAP。
const PERFECT_INNER_GAP_FACTOR := 0.0
## 单段最小可见宽度占条高的比例（数量极少的判定也要看得见）
const MIN_SEGMENT_RATIO := 0.85

## 入场进度 0..1：入场时由 0 补间到 1，表现条形「生长」出来
var _reveal: float = 1.0

var _counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
var _perfect_bins: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
var _draw_counts: PackedInt32Array = PackedInt32Array()
var _draw_colors: Array[Color] = []
## 每段右侧的留白系数：Perfect 内部相邻档之间为 0（直边相接），其余为 1（原有半圆空隙）。
var _draw_gap_factors: PackedFloat32Array = PackedFloat32Array()
var _total: int = 0
var _colors: Array[Color] = []
var _perfect_bin_colors: Array[Color] = []
var _sb_track := StyleBoxFlat.new()
var _sb_segment := StyleBoxFlat.new()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


## 主题刷新：槽底跟随板面层级，判定色在浅色模式下压暗一档保证对比度
func apply_theme() -> void:
	if ThemeMGR == null:
		return
	var is_light := ThemeMGR.get_appearance() == "light"
	var track: Color = ThemeMGR.get_color("surface_low")
	_sb_track.bg_color = Color(track.r, track.g, track.b, 0.55 if is_light else 1.0)
	_colors.clear()
	for c in JUDGE_COLORS:
		_colors.append(c.darkened(0.22) if is_light else c)
	_perfect_bin_colors.clear()
	for c in PERFECT_BIN_COLORS:
		# 浅色模式下最浅档也要压暗，否则接近白色槽底会看不清
		_perfect_bin_colors.append(c.darkened(0.18) if is_light else c)
	_rebuild_draw_segments()
	queue_redraw()


## 设置入场生长进度（0 只画槽底，1 为完整条形）
func set_reveal(v: float) -> void:
	v = clampf(v, 0.0, 1.0)
	if is_equal_approx(v, _reveal):
		return
	_reveal = v
	queue_redraw()


## 推入判定数量（顺序固定：Perfect / Great / Good / Bad / Miss）
## perfect_bins 为 Perfect 的 5 个 10ms 档；缺省或数量不合法时退化为单一 Perfect 色。
func set_counts(counts: PackedInt32Array, perfect_bins: PackedInt32Array = PackedInt32Array()) -> void:
	_counts = counts
	var total := 0
	var perfect_count := 0
	for i in counts.size():
		var c := maxi(counts[i], 0)
		total += c
		if i == 0:
			perfect_count = c
	var bins_sum := 0
	for c in perfect_bins:
		bins_sum += maxi(c, 0)
	# 细分数据必须与 Perfect 总数严格对齐；缺失或不合法时退回原来的单段 Perfect，
	# 避免用不完整分档算出错误的 Perfect 占比。
	if perfect_bins.size() == PERFECT_BIN_COLORS.size() and bins_sum > 0 \
			and bins_sum == perfect_count:
		_perfect_bins = perfect_bins.duplicate()
	else:
		_perfect_bins = PackedInt32Array()
	_total = total
	_rebuild_draw_segments()
	queue_redraw()


## 只重算可见段与配色，不在这里分配宽度；宽度仍由 _compute_widths() 按总数处理。
func _rebuild_draw_segments() -> void:
	_draw_counts = PackedInt32Array()
	_draw_colors.clear()
	_draw_gap_factors = PackedFloat32Array()
	if _counts.size() == 0:
		return
	var has_perfect_bins := _perfect_bins.size() == PERFECT_BIN_COLORS.size() and _counts[0] > 0
	if has_perfect_bins:
		for i in _perfect_bins.size():
			_draw_counts.append(_perfect_bins[i])
			_draw_colors.append(_perfect_bin_colors[i] if i < _perfect_bin_colors.size() else Color.WHITE)
			# 只有 Perfect 档彼此相接时收紧；第 5 档右侧仍保留与其他判定的原间距。
			_draw_gap_factors.append(
				PERFECT_INNER_GAP_FACTOR if i < _perfect_bins.size() - 1 else 1.0)
	else:
		_draw_counts.append(_counts[0])
		_draw_colors.append(_colors[0] if _colors.size() > 0 else Color.WHITE)
		_draw_gap_factors.append(1.0)
	for i in range(1, _counts.size()):
		_draw_counts.append(_counts[i])
		_draw_colors.append(_colors[i] if i < _colors.size() else Color.WHITE)
		_draw_gap_factors.append(1.0)


func _draw() -> void:
	var h := size.y
	if h <= 0.0 or size.x <= 0.0:
		return
	var radius := int(h * 0.5)
	_sb_track.set_corner_radius_all(radius)
	draw_style_box(_sb_track, Rect2(Vector2.ZERO, size))
	if _total <= 0 or _reveal <= 0.0:
		return
	_sb_segment.set_corner_radius_all(radius)

	var widths := _compute_widths()
	var x := 0.0
	for i in widths.size():
		var w: float = widths[i] * _reveal
		if w <= 0.0:
			continue
		var color: Color = _draw_colors[i] if i < _draw_colors.size() else Color.WHITE
		var gap_factor: float = _draw_gap_factors[i] if i < _draw_gap_factors.size() else 1.0
		# Perfect 内部相邻档左/右圆角封平，形成直边相接且无空隙；
		# 其余边界保留原来的半圆端帽与段间空隙。左侧是否封平取决于前一段右侧间隙，
		# 因此第 5 档左侧封平，但右侧保留圆角与它和 Great 的原间距。
		var left_inner := i > 0 and i - 1 < _draw_gap_factors.size() \
			and is_equal_approx(_draw_gap_factors[i - 1], PERFECT_INNER_GAP_FACTOR)
		var right_inner := is_equal_approx(gap_factor, PERFECT_INNER_GAP_FACTOR)
		_sb_segment.set_corner_radius_all(radius)
		if right_inner:
			_sb_segment.corner_radius_top_right = 0
			_sb_segment.corner_radius_bottom_right = 0
		if left_inner:
			_sb_segment.corner_radius_top_left = 0
			_sb_segment.corner_radius_bottom_left = 0
		_sb_segment.bg_color = Color(color.r, color.g, color.b, color.a)
		draw_style_box(_sb_segment, Rect2(x, 0.0, w, h))
		x += w + SEGMENT_GAP * gap_factor * _reveal


## 按数量占比分配各段宽度：先按比例分，再把过窄的段撑到最小可见宽度，
## 缺口从够宽的段里等比例扣回来，保证总宽不溢出。
func _compute_widths() -> PackedFloat32Array:
	var visible_idx: Array[int] = []
	for i in _draw_counts.size():
		if _draw_counts[i] > 0:
			visible_idx.append(i)
	var out := PackedFloat32Array()
	out.resize(_draw_counts.size())
	if visible_idx.is_empty():
		return out
	var gap_factors_total := 0.0
	# 只统计相邻可见段之间的间隙，最后一段右侧不占空间。
	for j in range(visible_idx.size() - 1):
		var i: int = visible_idx[j]
		gap_factors_total += _draw_gap_factors[i] if i < _draw_gap_factors.size() else 1.0
	var avail := size.x - SEGMENT_GAP * gap_factors_total
	if avail <= 0.0:
		return out
	var min_w := size.y * MIN_SEGMENT_RATIO
	for i in visible_idx:
		out[i] = avail * float(_draw_counts[i]) / float(_total)
	# 撑开过窄段
	var deficit := 0.0
	for i in visible_idx:
		if out[i] < min_w:
			deficit += min_w - out[i]
			out[i] = min_w
	if deficit <= 0.0:
		return out
	# 从还能让出空间的段里按当前宽度比例扣回
	var give_total := 0.0
	for i in visible_idx:
		if out[i] > min_w:
			give_total += out[i] - min_w
	if give_total <= 0.0:
		# 容器窄到连每段的最小宽度都放不下：退回纯比例分配，宁可变窄也不画出界
		for i in visible_idx:
			out[i] = avail * float(_draw_counts[i]) / float(_total)
		return out
	var ratio := minf(deficit / give_total, 1.0)
	for i in visible_idx:
		if out[i] > min_w:
			out[i] -= (out[i] - min_w) * ratio
	return out
