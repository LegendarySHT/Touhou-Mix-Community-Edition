extends "res://tests/helpers/base_test.gd"

## Game/ScoreCalculator.gd —— Perfect 10ms 细分档。
## 细分只服务结算构成条，不改变 Perfect 判定等级、准度、计分或上传载荷。

var calc: ScoreCalculator


func before_each() -> void:
	# ScoreCalculator 的 _ready 有静态 instance 守卫；先清掉上一例的引用，
	# 否则新建实例会被 queue_free()。Node 登记到 GutTest 场景树统一回收。
	ScoreCalculator.instance = null
	calc = ScoreCalculator.new()
	add_child_autofree(calc)


func after_each() -> void:
	calc = null


func test_分档边界_按十毫秒递进() -> void:
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.0), 0)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.010), 1)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.020), 2)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.030), 3)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.040), 4)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.049), 4)


func test_分档边界_越界值钳到端点() -> void:
	assert_eq(ScoreCalculator.get_perfect_bin_index(-1.0), 0)
	assert_eq(ScoreCalculator.get_perfect_bin_index(0.999), 4)


func test_记录判定_perfect写入对应分档() -> void:
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Block, 0.005)
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Block, 0.025)
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Block, 0.045)
	var bins: PackedInt32Array = calc.get_snapshot()["perfect_timing_counts"]
	assert_eq(bins[0], 1)
	assert_eq(bins[2], 1)
	assert_eq(bins[4], 1)


func test_记录判定_非perfect不写分档() -> void:
	calc.record_judgment(ScoreCalculator.Judgment.GREAT, ScoreCalculator.BlockType.Block, 0.005)
	calc.record_judgment(ScoreCalculator.Judgment.MISS, ScoreCalculator.BlockType.Block, 1.0)
	var bins: PackedInt32Array = calc.get_snapshot()["perfect_timing_counts"]
	var total := 0
	for c in bins:
		total += c
	assert_eq(total, 0)


func test_长条首尾两次判定各计入一次Perfect分档() -> void:
	# 长条只有头/尾两次判定，按住期间不产生额外判定
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Long, 0.005, 0.0, 42, 1.0)
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Long, 0.0, 0.0, 42, 1.0)
	var snap: Dictionary = calc.get_snapshot()
	var bins: PackedInt32Array = snap["perfect_timing_counts"]
	assert_eq(bins[0], 2)
	assert_eq(snap["judge_counts"][ScoreCalculator.Judgment.PERFECT], 2)


func test_重置后分档清零() -> void:
	calc.record_judgment(ScoreCalculator.Judgment.PERFECT, ScoreCalculator.BlockType.Block, 0.005)
	calc.reset()
	var bins: PackedInt32Array = calc.get_snapshot()["perfect_timing_counts"]
	var total := 0
	for c in bins:
		total += c
	assert_eq(bins.size(), 5)
	assert_eq(total, 0)
