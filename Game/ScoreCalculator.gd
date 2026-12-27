## 分数计算器（Godot 兼容薄壳）
## 唯一计分实现位于 Thmix.Core.Scoring.ScoreCore；本节点只同步字段、格式化文本与发射 UI 快照。
extends Node

class_name ScoreCalculator

const SERVICE_ID := "ScoreCalculator"
const SERVICE_DEPS := ["DataMGR"]

enum Judgment { PERFECT, GREAT, GOOD, BAD, MISS }
enum BlockType { Block = 0, Slide = 1, Long = 2 }

const JUDGE_WINDOWS: Dictionary = {
	Judgment.PERFECT: 0.05,
	Judgment.GREAT: 0.15,
	Judgment.GOOD: 0.20,
	Judgment.BAD: 0.50,
}
const PERFECT_BIN_MS: float = 10.0
const PERFECT_BIN_COUNT: int = 5
const TIMING_HIST_BIN_MS: float = 10.0
const TIMING_HIST_BIN_PER_SIDE: int = 6
const TIMING_HIST_BIN_COUNT: int = TIMING_HIST_BIN_PER_SIDE * 2
const ACCURACY_WEIGHTS: Dictionary = {
	Judgment.PERFECT: 300,
	Judgment.GREAT: 200,
	Judgment.GOOD: 100,
	Judgment.BAD: 50,
	Judgment.MISS: 0,
}
const RANK_THRESHOLDS: Array = [
	[1.0000, "Ω"],
	[0.9990, "SSS"],
	[0.9970, "SS"],
	[0.9900, "S"],
	[0.9700, "A+"],
	[0.9300, "A"],
	[0.9000, "A-"],
	[0.8700, "B+"],
	[0.8300, "B"],
	[0.8000, "B-"],
	[0.7700, "C+"],
	[0.7300, "C"],
	[0.7000, "C-"],
	[0.6700, "D+"],
	[0.6300, "D"],
	[0.6000, "D-"],
]
const SCORE_BASE: float = 100.0
const SLIDE_INITIAL_MULTIPLIER: float = 0.5
const SLIDE_DECAY_FACTOR: float = 0.6
const LONG_FIRST_MULTIPLIER: float = 1.0
const LONG_TAIL_MIN_MULTIPLIER: float = 0.2
const LONG_TAIL_MAX_MULTIPLIER: float = 0.5
const LONG_HOLD_SCORE_SCALE: float = 3.0
const LONG_TAIL_DECAY_FACTOR: float = 0.6
const LONG_TAIL_BEATS_PER_SECOND: float = 4.0

static var _score_regex: RegEx = null
static var _static_core: ScoreCoreNative = null
static var instance: ScoreCalculator

var total_score: float = 0.0
var combo: int = 0
var max_combo: int = 0
var judge_counts: Dictionary = {
	Judgment.PERFECT: 0,
	Judgment.GREAT: 0,
	Judgment.GOOD: 0,
	Judgment.BAD: 0,
	Judgment.MISS: 0,
}
var perfect_timing_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
var accuracy_factor: float = 0.0
var perfect_accuracy_factor: float = 0.0
var early_count: int = 0
var late_count: int = 0
var timing_offset_sum: float = 0.0
var timing_offset_sq_sum: float = 0.0
var timing_offset_count: int = 0
var timing_histogram: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
var total_notes: int = 0
## 准度随时间变化序列（交错存储 timeMs, accuracy），供本地成绩详情页绘制曲线
var accuracy_history: PackedFloat32Array = PackedFloat32Array()

var _core: ScoreCoreNative = null

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
	add_to_group("singleton")
	_ensure_core()

func _ensure_core() -> ScoreCoreNative:
	if _core == null:
		_core = ScoreCoreNative.new()
	return _core

static func _ensure_static_core() -> ScoreCoreNative:
	if _static_core == null:
		_static_core = ScoreCoreNative.new()
	return _static_core

static func get_perfect_bin_index(abs_timing_sec: float) -> int:
	return _ensure_static_core().GetPerfectBinIndex(abs_timing_sec)

static func get_timing_histogram_bin(signed_offset_sec: float) -> int:
	return _ensure_static_core().GetTimingHistogramBin(signed_offset_sec)

static func judge_from_timing(abs_timing_sec: float) -> Judgment:
	return _ensure_static_core().JudgeFromTiming(abs_timing_sec) as Judgment

func _sync_from_core() -> void:
	var core := _ensure_core()
	total_score = core.TotalScore
	combo = core.Combo
	max_combo = core.MaxCombo
	accuracy_factor = core.AccuracyFactor
	perfect_accuracy_factor = core.PerfectAccuracyFactor
	early_count = core.EarlyCount
	late_count = core.LateCount
	timing_offset_sum = core.TimingOffsetSum
	timing_offset_sq_sum = core.TimingOffsetSqSum
	timing_offset_count = core.TimingOffsetCount

	var counts: PackedInt32Array = core.GetJudgeCounts()
	for judgment in range(5):
		judge_counts[judgment] = counts[judgment]
	perfect_timing_counts = core.GetPerfectTimingCounts()
	timing_histogram = core.GetTimingHistogram()

func record_judgment(judgment: Judgment, block_type: int, timing_sec: float,
		signed_offset_sec: float = 0.0, long_instance_id: int = -1,
		long_duration_sec: float = 0.0, time_ms: float = -1.0) -> Dictionary:
	var score_add := _ensure_core().RecordJudgment(
		int(judgment), block_type, timing_sec, signed_offset_sec,
		long_instance_id, long_duration_sec
	)
	_sync_from_core()
	if time_ms >= 0.0:
		_append_accuracy_history(time_ms, get_accuracy())
	var snap := _build_snapshot()
	snap["last_score_add"] = score_add
	return snap

## 打歌热路径的判定记录：只回传 HUD 当帧需要的字段，跳过整份快照的数组拷贝与格式化。
## 结算读取 get_snapshot() 时会再从核心同步一次全部字段。
func record_judgment_live(judgment: Judgment, block_type: int, timing_sec: float,
		signed_offset_sec: float = 0.0, long_instance_id: int = -1,
		long_duration_sec: float = 0.0, time_ms: float = -1.0) -> Dictionary:
	var core := _ensure_core()
	var score_add := core.RecordJudgment(
		int(judgment), block_type, timing_sec, signed_offset_sec,
		long_instance_id, long_duration_sec
	)
	total_score = core.TotalScore
	combo = core.Combo
	max_combo = core.MaxCombo
	if time_ms >= 0.0:
		_append_accuracy_history(time_ms, core.Accuracy)
	return {
		"total_score": int(total_score),
		"combo": combo,
		"accuracy": core.Accuracy,
		"pp": core.Pp,
		"last_score_add": score_add,
	}


func _append_accuracy_history(time_ms: float, accuracy: float) -> void:
	accuracy_history.append(time_ms)
	accuracy_history.append(accuracy)

func record_miss() -> Dictionary:
	return record_judgment(Judgment.MISS, BlockType.Block, 1.0)

func get_accuracy() -> float:
	return _ensure_core().Accuracy

func get_pp() -> float:
	return _ensure_core().Pp

func get_rank() -> String:
	return _ensure_core().Rank

func get_timing_mean_ms() -> float:
	return _ensure_core().TimingMeanMs

func get_timing_variance_ms2() -> float:
	return _ensure_core().TimingVarianceMs2

func get_timing_stddev_ms() -> float:
	return _ensure_core().TimingStddevMs

func get_formatted_score() -> String:
	var score_text := str(int(total_score))
	if _score_regex == null:
		_score_regex = RegEx.new()
		_score_regex.compile("(\\d)(?=(\\d{3})+(?!\\d))")
	return _score_regex.sub(score_text, "$1,", true)

func get_snapshot() -> Dictionary:
	_sync_from_core()
	return _build_snapshot()

func _build_snapshot() -> Dictionary:
	var accuracy := get_accuracy()
	var pp := get_pp()
	return {
		"total_score": int(total_score),
		"combo": combo,
		"max_combo": max_combo,
		"accuracy": accuracy,
		"accuracy_text": "%0.2f%%" % (accuracy * 100),
		"pp": pp,
		"pp_text": "%0.2fpp" % pp,
		"rank": get_rank(),
		"formatted_score": get_formatted_score(),
		"judge_counts": judge_counts.duplicate(),
		"perfect_timing_counts": perfect_timing_counts.duplicate(),
		"early_count": early_count,
		"late_count": late_count,
		"timing_mean_ms": get_timing_mean_ms(),
		"timing_variance_ms2": get_timing_variance_ms2(),
		"timing_stddev_ms": get_timing_stddev_ms(),
		"timing_offset_count": timing_offset_count,
		"timing_histogram": timing_histogram.duplicate(),
		"total_notes": total_notes,
		"accuracy_history": _build_accuracy_history_points(),
		"last_score_add": 0,
	}


## 准度历史降采样（最多 180 点），保持首尾点
func _build_accuracy_history_points() -> Array:
	@warning_ignore("integer_division")
	var count := accuracy_history.size() / 2
	var result: Array = []
	if count <= 0:
		return result
	var max_points := 180
	var step := maxi(1, int(ceil(float(count) / float(max_points))))
	for i in range(0, count, step):
		result.append({
			"timeMs": accuracy_history[i * 2],
			"accuracy": accuracy_history[i * 2 + 1],
		})
	if count > 1 and (count - 1) % step != 0:
		var last := count - 1
		result.append({
			"timeMs": accuracy_history[last * 2],
			"accuracy": accuracy_history[last * 2 + 1],
		})
	return result

func reset() -> void:
	_ensure_core().Reset()
	total_notes = 0
	accuracy_history = PackedFloat32Array()
	_sync_from_core()

func record_long_hold_progress(long_instance_id: int, progress: float) -> bool:
	var changed := _ensure_core().RecordLongHoldProgress(long_instance_id, progress)
	if changed:
		# 按住奖励只增加总分，其余判定统计与分档不变
		total_score = _ensure_core().TotalScore
	return changed

func clear_long_instance(long_instance_id: int) -> void:
	_ensure_core().ClearLongInstance(long_instance_id)
