extends "res://tests/helpers/base_test.gd"

## Game/NoteFallCalculator.gd —— 音符下落数学。
##
## 这个类没有场景树依赖（RefCounted），是「单元测试该长什么样」的样板。
## 重点覆盖：除零保护（内部都做了 max(0.0001, …) 钳位）、单位换算（秒↔毫秒）、
## 以及长条高度公式在边界输入下不会返回负数或 NaN。

var calc: NoteFallCalculator


func before_each() -> void:
	calc = NoteFallCalculator.new()


func after_each() -> void:
	calc = null


func test_速度_基本换算() -> void:
	# 1000px / 1s = 1 px/ms
	assert_near(calc.compute_speed_px_per_ms(1000.0, 1.0), 1.0)

func test_速度_距离为负被钳到最小值() -> void:
	var got := calc.compute_speed_px_per_ms(-500.0, 1.0)
	assert_gt(got, 0.0, "速度必须为正")
	assert_near(got, 0.0001)

## 下落时间为 0 会除零；实现里钳到 1ms，这条测试锁住该行为。
func test_速度_下落时间为零不除零() -> void:
	var got := calc.compute_speed_px_per_ms(1000.0, 0.0)
	assert_true(is_finite(got), "结果必须是有限数")
	assert_near(got, 1000.0 / 1.0, "时间为 0 时按 1ms 处理")

func test_时长_基本换算() -> void:
	# 1000px / (1 px/ms) = 1000ms = 1s
	assert_near(calc.compute_duration_seconds(1000.0, 1.0), 1.0)

func test_时长_速度为零不除零() -> void:
	var got := calc.compute_duration_seconds(1000.0, 0.0)
	assert_true(is_finite(got), "结果必须是有限数")
	assert_gt(got, 0.0)

func test_时长_负距离钳到零() -> void:
	assert_near(calc.compute_duration_seconds(-100.0, 1.0), 0.0)

## 判定线后时长 = 距离 / (基础速度 × 倍率)；倍率越大越快、时长越短。
func test_判定线后时长_倍率越大时长越短() -> void:
	var slow := calc.compute_after_line_duration_seconds(1000.0, 1.0, 1.0)
	var fast := calc.compute_after_line_duration_seconds(1000.0, 1.0, 2.0)
	assert_gt(slow, fast)
	assert_near(fast, slow / 2.0)

func test_判定线后时长_倍率为零被钳到最小() -> void:
	var got := calc.compute_after_line_duration_seconds(1000.0, 1.0, 0.0)
	assert_true(is_finite(got), "结果必须是有限数")
	assert_gt(got, 0.0, "倍率钳到 0.01，速度不为 0，时长必须为正")

## 线性缓动必须原样返回进度；其余缓动曲线被夹到 [0,1]。
func test_缓动_线性原样返回() -> void:
	for p in [0.0, 0.25, 0.5, 0.75, 1.0]:
		assert_near(
			calc.evaluate_curve_progress(p, Tween.TRANS_LINEAR, Tween.EASE_IN_OUT),
			p,
			"线性缓动在 p=%f 处应原样返回" % p
		)

func test_缓动_越界进度被夹紧() -> void:
	assert_near(calc.evaluate_curve_progress(-1.0, Tween.TRANS_LINEAR, Tween.EASE_IN), 0.0)
	assert_near(calc.evaluate_curve_progress(2.0, Tween.TRANS_LINEAR, Tween.EASE_IN), 1.0)

func test_缓动_非线性曲线结果落在零到一之间() -> void:
	for trans in [Tween.TRANS_QUAD, Tween.TRANS_CUBIC, Tween.TRANS_SINE, Tween.TRANS_BACK]:
		for p in [0.0, 0.3, 0.5, 0.9, 1.0]:
			var got := calc.evaluate_curve_progress(p, trans, Tween.EASE_IN_OUT)
			assert_between(got, 0.0, 1.0, "trans=%d p=%f 的结果必须归一化" % [trans, p])

## 长条高度：持续时间为 0 时没有身体，必须返回 0 而不是负数。
func test_长条高度_零时长返回零() -> void:
	assert_near(
		calc.compute_long_total_height_with_easing(
			1000.0, 1.0, 0.0, Tween.TRANS_LINEAR, Tween.EASE_IN_OUT, 1.0
		),
		0.0
	)

func test_长条高度_结果非负() -> void:
	var got := calc.compute_long_total_height_with_easing(
		1000.0, 1.0, 500.0, Tween.TRANS_QUAD, Tween.EASE_IN, 1.0
	)
	assert_gte(got, 0.0, "长条高度不允许为负")

## 线性缓动下的长条高度应等于「匀速走完 hold 时长」的像素数：
## alpha = pre/(pre+hold)，eased_alpha == alpha，
## total = distance/alpha - distance = distance*hold/pre。
func test_长条高度_线性缓动符合解析解() -> void:
	var distance := 1000.0
	var pre_time := 1.0
	var hold_ms := 500.0
	var got := calc.compute_long_total_height_with_easing(
		distance, pre_time, hold_ms, Tween.TRANS_LINEAR, Tween.EASE_IN_OUT, 1.0
	)
	# 期望：1000 * (0.5 / 1.0) = 500
	assert_near(got, distance * (hold_ms / 1000.0) / pre_time)

func test_长条主体高度_扣掉头尾且不为负() -> void:
	assert_near(calc.compute_long_body_height(500.0, 1.0, 100.0), 400.0)
	assert_near(calc.compute_long_body_height(100.0, 1.0, 500.0), 0.0, "头尾比主体还高时钳到 0")
	assert_near(calc.compute_long_body_height(-100.0, 1.0, 0.0), 0.0, "负时长钳到 0")

## 屏幕固定映射：贴图纵向映射到 [0, ref_h]，任意身体高度下缩放系数恒定。
func test_屏幕映射_参数无效返回空字典() -> void:
	assert_eq(NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 0, 1080, 100, 100), {}, "body_h=0")
	assert_eq(NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 100, 0, 100, 100), {}, "ref_h=0")
	assert_eq(NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 100, 1080, 0, 100), {}, "tex_w=0")
	assert_eq(NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 100, 1080, 100, 0), {}, "tex_h=0")

func test_屏幕映射_缩放系数与身体高度无关() -> void:
	var ref_h := 1080.0
	var tex_h := 2160.0
	var small := NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 100, ref_h, 100, tex_h)
	var large := NoteFallCalculator.compute_screen_span_rect(0, 10, 0, 400, ref_h, 100, tex_h)
	var small_ratio: float = small["dst"].size.y / small["src"].size.y
	var large_ratio: float = large["dst"].size.y / large["src"].size.y
	assert_near(small_ratio, large_ratio, "两种身体高度下 屏幕px/贴图px 必须一致")

## 长度映射：贴图按 ref_len 固定比例，不随身体收缩变形。
func test_长度映射_参数无效返回空字典() -> void:
	assert_eq(NoteFallCalculator.compute_length_span_rect(0, 10, 0, 0, 100, 100, 100), {}, "body_h=0")
	assert_eq(NoteFallCalculator.compute_length_span_rect(0, 10, 0, 100, 0, 100, 100), {}, "ref_len=0")

func test_长度映射_贴图顶部锚定身体上端() -> void:
	var got := NoteFallCalculator.compute_length_span_rect(0, 10, 250, 100, 400, 100, 400)
	assert_eq(got["dst"].position.y, 250.0, "dst 顶边对齐 body_top")
	assert_eq(got["src"].position.y, 0.0, "src 从贴图顶部开始取")
