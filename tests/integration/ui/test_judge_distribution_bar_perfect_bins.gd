extends "res://tests/helpers/base_test.gd"

## 结算判定构成条：Perfect 细分只影响底部条的分段与配色，不碰上方统计数字。
## 放 integration/：JudgeDistributionBar 是 Control，_ready 会接主题广播，需要场景树。

const BarScript = preload("res://UI/Views/ScoreView/JudgeDistributionBar.gd")

var bar: Control


func before_each() -> void:
	bar = Control.new()
	bar.set_script(BarScript)
	# 避免测试依赖 ThemeMGR / autoload；只验证分段数据与配色。
	bar.call("apply_theme")
	add_child_autofree(bar)


func after_each() -> void:
	bar = null


func test_perfect细分后条内按五个偏差档生成独立段() -> void:
	bar.call("set_counts", PackedInt32Array([10, 2, 1, 0, 0]),
		PackedInt32Array([1, 2, 3, 2, 2]))
	var draw_counts: PackedInt32Array = bar.get("_draw_counts")
	assert_eq(draw_counts.size(), 9, "五个 Perfect 档 + 原五判定槽位")
	assert_eq(draw_counts[0], 1)
	assert_eq(draw_counts[1], 2)
	assert_eq(draw_counts[2], 3)
	assert_eq(draw_counts[3], 2)
	assert_eq(draw_counts[4], 2)
	assert_eq(bar.get("_total"), 13)


func test_细分数据不完整时回退到单段perfect() -> void:
	bar.call("set_counts", PackedInt32Array([10, 2, 1, 0, 0]),
		PackedInt32Array([1, 2, 3]))
	var draw_counts: PackedInt32Array = bar.get("_draw_counts")
	assert_eq(draw_counts[0], 10, "分档和 Perfect 总数不一致时必须回退到单段 Perfect")
	assert_eq(bar.get("_total"), 13)


func test_五档紫色按精准度从浅到深() -> void:
	var colors: Array[Color] = BarScript.PERFECT_BIN_COLORS
	assert_eq(colors.size(), 5)
	assert_eq(colors[4], Color("#A62ED6"), "最深档必须保持不变")
	for i in range(colors.size() - 1):
		assert_gt(colors[i].r, colors[i + 1].r, "第 %d 档应比下一档更浅" % i)
		assert_gt(colors[i].g, colors[i + 1].g, "第 %d 档应比下一档更浅" % i)


func test_最浅档加深后与最深档色差收窄() -> void:
	var colors: Array[Color] = BarScript.PERFECT_BIN_COLORS
	# 原最浅档 #F9C8FF 已改为更深的紫色，但仍保持紫色语义（R/B 高于 G）。
	assert_true(colors[0].r < 0.95, "最浅档应明显加深，不再接近白色")
	assert_true(colors[0].r > colors[0].g, "最浅档仍应是紫色而非灰色")
	assert_true(colors[0].b > colors[0].g, "最浅档仍应是紫色而非灰色")
	assert_lt(colors[0].r - colors[4].r, 0.3, "最浅与最深的红通道差应比原来更接近")


func test_perfect内部间隙为零外部仍保持原间隙() -> void:
	bar.call("set_counts", PackedInt32Array([10, 2, 1, 0, 0]),
		PackedInt32Array([1, 2, 3, 2, 2]))
	var factors: PackedFloat32Array = bar.get("_draw_gap_factors")
	assert_eq(factors.size(), 9)
	assert_almost_eq(factors[0], 0.0, 0.0001, "Perfect 第1档与第2档直边相接")
	assert_almost_eq(factors[1], 0.0, 0.0001, "Perfect 第2档与第3档直边相接")
	assert_almost_eq(factors[2], 0.0, 0.0001, "Perfect 第3档与第4档直边相接")
	assert_almost_eq(factors[3], 0.0, 0.0001, "Perfect 第4档与第5档直边相接")
	assert_almost_eq(factors[4], 1.0, 0.0001, "Perfect 与 Great 之间保持原间距")
	assert_almost_eq(factors[5], 1.0, 0.0001, "Great 与 Good 之间保持原间距")
