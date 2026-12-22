extends VBoxContainer

## 结算统计区：判定卡片 + 判定构成条 + 连击 / 时间偏移统计卡（均值、标准差、偏移分布图）。

const MeterBarScript := preload("res://UI/Views/ScoreView/MeterBar.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 判定顺序（与 ScoreData.count 的键、场景里五组卡片节点一一对应）
const JUDGE_KEYS: Array[String] = ["Perfect", "Great", "Good", "Bad", "Miss"]
## 判定配色（与 PlayHud / 排行榜保持同一套语义色）
const JUDGE_COLORS: Array[Color] = [
	Color("#FF50FD"),  # Perfect
	Color("#FF7600"),  # Great
	Color("#0AE000"),  # Good
	Color("#1CB0FF"),  # Bad
	Color("#DC3450"),  # Miss
]
## 数值位数偏多时降一档字号，避免撑破卡片
const CHIP_FONT_SIZE := 38
const CHIP_FONT_SIZE_SMALL := 27
const METRIC_FONT_SIZE := 22
const METRIC_FONT_SIZE_SMALL := 17
## 入场生长动画的延迟与时长（秒）
const REVEAL_DELAY := 0.25
const REVEAL_DURATION := 0.6
## 偏移均值判定阈值（毫秒）：小于该值视为无偏向
const MEAN_BIAS_THRESHOLD_MS := 0.05

# ---- 数据 ----
var _counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
var _perfect_bins: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
var _early: int = 0
var _late: int = 0
var _max_combo: int = 0
var _total_notes: int = 0
var _timing_mean_ms: float = 0.0
var _timing_stddev_ms: float = 0.0
var _timing_sample_count: int = 0
var _timing_histogram: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

# ---- 场景节点引用 ----
var _chips: Array[Dictionary] = []
# 两个自绘组件没有 class_name（避免依赖编辑器生成的全局类缓存），统一用 call 调其方法
var _bar: Control = null
var _combo_meter: Control = null
var _timing_chart: Control = null
var _combo_value: Label = null
var _mean_value: Label = null
var _std_value: Label = null
var _early_value: Label = null
var _late_value: Label = null
var _timing_samples: Label = null
var _total_label: Label = null
var _captions: Array[Label] = []
var _sub_captions: Array[Label] = []
## 入场生长进度：0 表示数字与比例条尚未展开
var _reveal_t: float = 1.0
var _reveal_tween: Tween = null
## 是否已取到场景节点（数据可能早于入树到达，先存着等就绪再刷）
var _bound: bool = false
## 数据是否已到达：入场动画早于 set_result 时要等数据到位再生长，否则会长成空条
var _has_data: bool = false
## 已请求但还没播放的入场动画
var _reveal_pending: bool = false


func _ready() -> void:
	_bind_nodes()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	_refresh_views()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
	_kill_reveal()


## 取场景里的静态节点，并按判定顺序组装成易遍历的表；同时套用字体
func _bind_nodes() -> void:
	_chips.clear()
	for i in JUDGE_KEYS.size():
		var key := JUDGE_KEYS[i]
		var chip := get_node("%" + key + "Chip") as PanelContainer
		var title := get_node("%" + key + "Title") as Label
		var value := get_node("%" + key + "Value") as Label
		GlassStyle.apply_font(title, "label", 16)
		GlassStyle.apply_font(value, "semibold", CHIP_FONT_SIZE)
		_chips.append({
			"node": chip,
			"dot_sb": (get_node("%" + key + "Dot") as Panel).get_theme_stylebox("panel") as StyleBoxFlat,
			"title": title,
			"value": value,
		})
	_bar = get_node("%Bar")
	_total_label = get_node("%TotalNotes") as Label
	_combo_value = get_node("%Value") as Label
	_combo_meter = get_node("%ComboMeter")
	_timing_chart = get_node("%TimingChart")
	_timing_samples = get_node("%TimingSamples") as Label
	_mean_value = get_node("%MeanValue") as Label
	_std_value = get_node("%StdValue") as Label
	_early_value = get_node("%EarlyLabel") as Label
	_late_value = get_node("%LateLabel") as Label

	_captions.clear()
	for scope_name in ["RatioCaption", "ComboCaption", "TimingCaption"]:
		var cap := get_node("%" + scope_name) as Label
		GlassStyle.apply_font(cap, "label", 17)
		_captions.append(cap)
	_sub_captions.clear()
	for sub_name in ["MeanCaption", "StdCaption", "TimingSamples", "TotalNotes"]:
		var sub := get_node("%" + sub_name) as Label
		GlassStyle.apply_font(sub, "label", 15)
		_sub_captions.append(sub)
	GlassStyle.apply_font(_combo_value, "semibold", METRIC_FONT_SIZE)
	GlassStyle.apply_font(_mean_value, "semibold", METRIC_FONT_SIZE)
	GlassStyle.apply_font(_std_value, "semibold", METRIC_FONT_SIZE)
	GlassStyle.apply_font(_early_value, "label", 15)
	GlassStyle.apply_font(_late_value, "label", 15)
	_bound = true


## 主题刷新：毛玻璃填充、判定色与文字色按当前调色板重算
func apply_theme() -> void:
	if not _bound:
		return
	var is_light := GlassStyle.is_light()
	var text_primary := GlassStyle.text_primary()
	var text_secondary := GlassStyle.text_secondary()
	var text_dim := GlassStyle.text_dim()
	for i in _chips.size():
		var chip: Dictionary = _chips[i]
		var accent := _judge_color(i, is_light)
		var accent_override := Color(accent.r, accent.g, accent.b, 0.85)
		var chip_node := chip.node as Control
		if chip_node.has_method("set_accent_override"):
			chip_node.call("set_accent_override", accent_override)
		else:
			GlassStyle.configure_glass(chip_node, "card", "", accent_override)
		var dot_sb: StyleBoxFlat = chip.dot_sb
		dot_sb.bg_color = accent
		dot_sb.set_corner_radius_all(2)
		(chip.title as Label).add_theme_color_override("font_color", accent)
		(chip.value as Label).add_theme_color_override("font_color", text_primary)
	if _combo_value:
		_combo_value.add_theme_color_override("font_color", text_primary)
	if _std_value:
		_std_value.add_theme_color_override("font_color", text_primary)
	if _early_value:
		_early_value.add_theme_color_override("font_color", GlassStyle.accent_text("cyan"))
	if _late_value:
		_late_value.add_theme_color_override("font_color", GlassStyle.accent_text("pink"))
	for caption in _captions:
		caption.add_theme_color_override("font_color", text_secondary)
	for sub in _sub_captions:
		sub.add_theme_color_override("font_color", text_dim)
	_refresh_mean_color()


## 偏移均值着色：明显偏早（正值）偏青，偏迟（负值）偏粉，无明显偏向保持主文字色
func _refresh_mean_color() -> void:
	if _mean_value == null:
		return
	var color := GlassStyle.text_primary()
	if _timing_sample_count > 0:
		if _timing_mean_ms > MEAN_BIAS_THRESHOLD_MS:
			color = GlassStyle.accent_text("cyan")
		elif _timing_mean_ms < -MEAN_BIAS_THRESHOLD_MS:
			color = GlassStyle.accent_text("pink")
	_mean_value.add_theme_color_override("font_color", color)


## 推入本局数据。已展开过则直接显示最终值，否则交给 play_reveal() 生长。
func set_result(counts: PackedInt32Array, perfect_bins: PackedInt32Array,
		early: int, late: int, max_combo: int, total_notes: int,
		timing_mean_ms: float = 0.0, timing_stddev_ms: float = 0.0,
		timing_offset_count: int = 0,
		timing_histogram: PackedInt32Array = PackedInt32Array()) -> void:
	_counts = counts
	_perfect_bins = perfect_bins
	_early = early
	_late = late
	_max_combo = max_combo
	_total_notes = total_notes
	_timing_mean_ms = timing_mean_ms
	_timing_stddev_ms = timing_stddev_ms
	_timing_sample_count = timing_offset_count
	_timing_histogram = timing_histogram
	_has_data = true
	_refresh_views()
	if _reveal_pending:
		_reveal_pending = false
		play_reveal()


## 把当前数据刷进各子控件（节点就绪前调用只更新数据）
func _refresh_views() -> void:
	if not _bound:
		return
	_bar.call("set_counts", _counts, _perfect_bins)
	_combo_meter.call("set_ratio",
		0.0 if _total_notes <= 0 else float(_max_combo) / float(_total_notes))
	_timing_chart.call("set_histogram", _timing_histogram)
	_combo_value.text = "%d / %d" % [_max_combo, _total_notes]
	_set_font_size(_combo_value,
		METRIC_FONT_SIZE if _combo_value.text.length() <= 12 else METRIC_FONT_SIZE_SMALL)
	if _timing_sample_count > 0:
		_mean_value.text = "0.00 ms" if absf(_timing_mean_ms) < 0.005 else "%+.2f ms" % _timing_mean_ms
		_std_value.text = "%.2f ms" % _timing_stddev_ms
	else:
		_mean_value.text = "--"
		_std_value.text = "--"
	_set_font_size(_mean_value,
		METRIC_FONT_SIZE if _mean_value.text.length() <= 9 else METRIC_FONT_SIZE_SMALL)
	_set_font_size(_std_value,
		METRIC_FONT_SIZE if _std_value.text.length() <= 9 else METRIC_FONT_SIZE_SMALL)
	_timing_samples.text = "%d HITS" % _timing_sample_count
	_early_value.text = "EARLY %d" % _early
	_late_value.text = "LATE %d" % _late
	_total_label.text = "%d NOTES" % _total_notes
	_refresh_mean_color()
	_commit_counts(_reveal_t)


## 仅在字号真正变化时写 override，避免逐帧重复插入
func _set_font_size(label: Label, font_size: int) -> void:
	if not is_instance_valid(label):
		return
	label.set_meta(&"glass_font_size", font_size)
	var actual: int = GlassStyle.scale_font_size(font_size)
	if label.get_theme_font_size("font_size") != actual:
		label.add_theme_font_size_override("font_size", actual)


## 入场动效：数字由 0 滚到终值，判定构成条、计量条与分布图从零生长
func play_reveal() -> void:
	if not _bound:
		return
	if not _has_data:
		# 入场动画先到：等 set_result 拿到本局数据后再生长
		_reveal_pending = true
		return
	_reveal_pending = false
	_kill_reveal()
	_reveal_t = 0.0
	_commit_counts(0.0)
	_bar.call("set_reveal", 0.0)
	_combo_meter.call("set_reveal", 0.0)
	_timing_chart.call("set_reveal", 0.0)
	_reveal_tween = create_tween()
	_reveal_tween.set_trans(Tween.TRANS_CUBIC)
	_reveal_tween.set_ease(Tween.EASE_OUT)
	# 延后启动：等底部面板自身滑入淡入接近完成，数字生长才不会被半透明位移盖住
	_reveal_tween.tween_interval(REVEAL_DELAY)
	_reveal_tween.tween_method(_apply_reveal, 0.0, 1.0, REVEAL_DURATION)


func _apply_reveal(t: float) -> void:
	_reveal_t = t
	_bar.call("set_reveal", t)
	_combo_meter.call("set_reveal", t)
	_timing_chart.call("set_reveal", t)
	_commit_counts(t)


## 直接把统计区置为完整终态
func _finish_reveal() -> void:
	_reveal_t = 1.0
	_bar.call("set_reveal", 1.0)
	_combo_meter.call("set_reveal", 1.0)
	_timing_chart.call("set_reveal", 1.0)
	_commit_counts(1.0)


## 按进度写入卡片数字；位数多的判定数降一档字号，避免撑破卡片
func _commit_counts(t: float) -> void:
	for i in _chips.size():
		var v := 0 if i >= _counts.size() else _counts[i]
		var label := _chips[i].value as Label
		label.text = str(roundi(float(v) * t))
		_set_font_size(label, CHIP_FONT_SIZE if label.text.length() <= 4 else CHIP_FONT_SIZE_SMALL)


## 结束入场动画并归位到终态（离开页面时调用，避免下次进入停在半截规模）
func stop_reveal() -> void:
	_kill_reveal()
	_finish_reveal()


func _kill_reveal() -> void:
	if _reveal_tween:
		_reveal_tween.kill()
		_reveal_tween = null


## 判定色在浅色玻璃板上压暗两档，保证标题在淡染底上仍有对比
func _judge_color(idx: int, is_light: bool) -> Color:
	var c: Color = JUDGE_COLORS[idx] if idx < JUDGE_COLORS.size() else Color.WHITE
	return c.darkened(0.32) if is_light else c
