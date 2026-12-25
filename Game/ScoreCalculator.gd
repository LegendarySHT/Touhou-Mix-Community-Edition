## 分数计算器（唯一计分真源）
## 负责游戏中的打分、准度、PP、等级评定
## 所有计分逻辑集中于此，PlayView 和 ScoreView 仅消费快照
extends Node

class_name ScoreCalculator

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "ScoreCalculator"
const SERVICE_DEPS := ["DataMGR"]

# ============================================================
#  常量 & 枚举
# ============================================================

## 判定等级
enum Judgment { PERFECT, GREAT, GOOD, BAD, MISS }

## 键型（与 KeySequenceManager.BlockType / FlowNote.NoteType 保持同名同值）
enum BlockType { Block = 0, Slide = 1, Long = 2 }

## 判定窗口（秒）
const JUDGE_WINDOWS: Dictionary = {
	Judgment.PERFECT: 0.05,
	Judgment.GREAT:   0.15,
	Judgment.GOOD:    0.20,
	Judgment.BAD:     0.50,
}

## Perfect 细分档：仅用于结算构成条，0~10 / 10~20 / 20~30 / 30~40 / 40~50 ms。
## 不改变 Perfect 判定等级、计分、准度、上传数据或上方统计数字。
const PERFECT_BIN_MS: float = 10.0
const PERFECT_BIN_COUNT: int = 5

## 时序偏移分布直方图：每 10ms 一档，每侧 6 档（0~10ms … 50ms+），用于结算页分布图。
const TIMING_HIST_BIN_MS: float = 10.0
const TIMING_HIST_BIN_PER_SIDE: int = 6
const TIMING_HIST_BIN_COUNT: int = TIMING_HIST_BIN_PER_SIDE * 2

## 准度权重
const ACCURACY_WEIGHTS: Dictionary = {
	Judgment.PERFECT: 300,
	Judgment.GREAT:   200,
	Judgment.GOOD:    100,
	Judgment.BAD:      50,
	Judgment.MISS:      0,
}

## 评级阈值（降序）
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

## 基础分
const SCORE_BASE: float = 100.0

## 滑块(Slide) 初始衰减系数 & 衰减因子
const SLIDE_INITIAL_MULTIPLIER: float = 0.5
const SLIDE_DECAY_FACTOR: float = 0.6

## 长条(Long) 计分：头判固定倍率；按住期间按进度发放持续性加分，尾判释放剩余基础倍率。
## 按住奖励与尾判基础倍率只与长条持续时间绑定，不随按住期间的帧数/tick 数变化。
const LONG_FIRST_MULTIPLIER: float = 1.0
## 尾判释放的基础倍率（尾判倍率下限）与按住奖励对应的总倍率上限
const LONG_TAIL_MIN_MULTIPLIER: float = 0.2
const LONG_TAIL_MAX_MULTIPLIER: float = 0.5
## 按住期间持续加分的倍率缩放（相对原持续时间倍率中超出尾判基础的部分）
const LONG_HOLD_SCORE_SCALE: float = 3.0
## 总倍率随持续时间的收敛因子与节拍（每秒 4 拍，对应 250ms）
const LONG_TAIL_DECAY_FACTOR: float = 0.6
const LONG_TAIL_BEATS_PER_SECOND: float = 4.0

# ============================================================
#  单例
# ============================================================
static var _score_regex: RegEx = null
static var instance: ScoreCalculator

# ============================================================
#  运行时状态
# ============================================================

## 总分
var total_score: float = 0.0

## 连击
var combo: int = 0
var max_combo: int = 0

## 判定计数
var judge_counts: Dictionary = {
	Judgment.PERFECT: 0,
	Judgment.GREAT: 0,
	Judgment.GOOD: 0,
	Judgment.BAD: 0,
	Judgment.MISS: 0,
}

## Perfect 各 10ms 档的命中数（结算构成条专用）
var perfect_timing_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])

## 准度因子累加
var accuracy_factor: float = 0.0
var perfect_accuracy_factor: float = 0.0

## Early / Late
var early_count: int = 0
var late_count: int = 0

## 时间偏移统计（仅统计非 Miss 的有效判定；>0 = Early, <0 = Late）
var timing_offset_sum: float = 0.0
var timing_offset_sq_sum: float = 0.0
var timing_offset_count: int = 0
## 偏移分布直方图：0~5 为 Early（0~10ms … 50ms+），6~11 为 Late（0~10ms … 50ms+）
var timing_histogram: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

## 总音符数（由 PlayView 在开局时设置）
var total_notes: int = 0

## 滑块(Slide) 衰减追踪：当前 SLIDE 乘数
var _slide_current_multiplier: float = SLIDE_INITIAL_MULTIPLIER

## 长条(Long) 头判追踪：long_instance_id → 长条持续时间（秒），尾判时取出并计算倍率
var _long_heads: Dictionary = {}
## 长条(Long) 按住进度追踪：long_instance_id → 已发放进度（0.0 ~ 1.0）
var _long_hold_progress: Dictionary = {}

# ============================================================
#  生命周期
# ============================================================

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
	add_to_group("singleton")

# ============================================================
#  公共 API
# ============================================================

## 把 Perfect 偏差（秒，绝对值）映射到 0..4 档；非 Perfect / 越界值钳到边界档。
static func get_perfect_bin_index(abs_timing_sec: float) -> int:
	if abs_timing_sec <= 0.0:
		return 0
	var bin := int(floor(absf(abs_timing_sec) * 1000.0 / PERFECT_BIN_MS))
	return clampi(bin, 0, PERFECT_BIN_COUNT - 1)

## 把带符号时间偏移（秒，>0 = Early, <0 = Late）映射到直方图分档。
## 返回 0..5 为 Early 的 0~10ms … 50ms+ 档，6..11 为 Late 的 0~10ms … 50ms+ 档。
static func get_timing_histogram_bin(signed_offset_sec: float) -> int:
	var side := 0 if signed_offset_sec > 0.0 else 1
	var ms := absf(signed_offset_sec) * 1000.0
	var idx := clampi(int(floor(ms / TIMING_HIST_BIN_MS)), 0, TIMING_HIST_BIN_PER_SIDE - 1)
	return side * TIMING_HIST_BIN_PER_SIDE + idx

## 根据偏差秒数（绝对值）返回判定等级
static func judge_from_timing(abs_timing_sec: float) -> Judgment:
	if abs_timing_sec <= JUDGE_WINDOWS[Judgment.PERFECT]:
		return Judgment.PERFECT
	elif abs_timing_sec <= JUDGE_WINDOWS[Judgment.GREAT]:
		return Judgment.GREAT
	elif abs_timing_sec <= JUDGE_WINDOWS[Judgment.GOOD]:
		return Judgment.GOOD
	elif abs_timing_sec <= JUDGE_WINDOWS[Judgment.BAD]:
		return Judgment.BAD
	else:
		return Judgment.MISS

## 记录一次判定（核心入口）
## block_type: BlockType 枚举值
## timing_sec: 偏差绝对值（秒），用于 timingMultiplier
## signed_offset_sec: 带符号偏差（>0 = Early, <0 = Late），仅用于 Early/Late 统计
## long_instance_id: 同一条长条的唯一标识，用于区分头判与尾判
## long_duration_sec: 长条持续时间（秒），仅长条使用，按住奖励与尾判倍率按其计算
func record_judgment(judgment: Judgment, block_type: int, timing_sec: float,
		signed_offset_sec: float = 0.0, long_instance_id: int = -1,
		long_duration_sec: float = 0.0) -> Dictionary:

	# 1. 判定计数
	judge_counts[judgment] += 1
	# Perfect 再按 10ms 分档，只供结算构成条细分着色
	if judgment == Judgment.PERFECT:
		perfect_timing_counts[get_perfect_bin_index(timing_sec)] += 1

	# 2. Combo
	if judgment == Judgment.BAD or judgment == Judgment.MISS:
		if combo > max_combo:
			max_combo = combo
		combo = 0
	else:
		combo += 1
		if combo > max_combo:
			max_combo = combo

	# 3. Early / Late 与时间偏移统计（Miss 无偏移方向）
	if judgment != Judgment.MISS:
		if signed_offset_sec > 0:
			early_count += 1
		elif signed_offset_sec < 0:
			late_count += 1
		timing_offset_sum += signed_offset_sec
		timing_offset_sq_sum += signed_offset_sec * signed_offset_sec
		timing_offset_count += 1
		if signed_offset_sec != 0.0:
			timing_histogram[get_timing_histogram_bin(signed_offset_sec)] += 1

	# 4. 准度
	accuracy_factor += ACCURACY_WEIGHTS[judgment]
	perfect_accuracy_factor += ACCURACY_WEIGHTS[Judgment.PERFECT]

	# 5. 计分
	var note_score = _calculate_note_score(judgment, block_type, timing_sec,
			long_instance_id, long_duration_sec)
	total_score += note_score

	# 6. 发射快照
	var snap = get_snapshot()
	snap["last_score_add"] = note_score
	return snap

## 记录 Miss（未击打，简化入口）
func record_miss() -> Dictionary:
	return record_judgment(Judgment.MISS, BlockType.Block, 1.0)

## 获取当前准度（0.0 ~ 1.0）
func get_accuracy() -> float:
	if perfect_accuracy_factor <= 0:
		return 1.0  # 尚无判定时显示 100%
	return accuracy_factor / perfect_accuracy_factor

## 获取 PP
func get_pp() -> float:
	var acc = get_accuracy()
	return log(1.0 + total_score) * pow(acc, 2)

## 获取评级
func get_rank() -> String:
	var acc = get_accuracy()
	for threshold in RANK_THRESHOLDS:
		if acc >= threshold[0]:
			return threshold[1]
	return "F"

## 时间偏移均值（毫秒，带符号：>0 偏 Early，<0 偏 Late）
func get_timing_mean_ms() -> float:
	if timing_offset_count <= 0:
		return 0.0
	return (timing_offset_sum / float(timing_offset_count)) * 1000.0

## 时间偏移方差（毫秒²，总体方差）
func get_timing_variance_ms2() -> float:
	if timing_offset_count <= 0:
		return 0.0
	var mean := timing_offset_sum / float(timing_offset_count)
	var variance_sec2 := timing_offset_sq_sum / float(timing_offset_count) - mean * mean
	return maxf(variance_sec2, 0.0) * 1000000.0

## 时间偏移标准差（毫秒）
func get_timing_stddev_ms() -> float:
	return sqrt(get_timing_variance_ms2())

## 获取格式化分数字符串（千分位逗号）
func get_formatted_score() -> String:
	var s = str(int(total_score))
	if _score_regex == null:
		_score_regex = RegEx.new()
		_score_regex.compile("(\\d)(?=(\\d{3})+(?!\\d))")
	return _score_regex.sub(s, "$1,", true)
func get_snapshot() -> Dictionary:
	return {
		"total_score": int(total_score),
		"combo": combo,
		"max_combo": max_combo,
		"accuracy": get_accuracy(),
		"accuracy_text": "%0.2f%%" % (get_accuracy() * 100),
		"pp": get_pp(),
		"pp_text": "%0.2fpp" % get_pp(),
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
		"last_score_add": 0,
	}

## 重置（新一局开始时调用）
func reset() -> void:
	total_score = 0.0
	combo = 0
	max_combo = 0
	judge_counts = {
		Judgment.PERFECT: 0,
		Judgment.GREAT: 0,
		Judgment.GOOD: 0,
		Judgment.BAD: 0,
		Judgment.MISS: 0,
	}
	perfect_timing_counts = PackedInt32Array([0, 0, 0, 0, 0])
	accuracy_factor = 0.0
	perfect_accuracy_factor = 0.0
	early_count = 0
	late_count = 0
	timing_offset_sum = 0.0
	timing_offset_sq_sum = 0.0
	timing_offset_count = 0
	timing_histogram = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	total_notes = 0
	_slide_current_multiplier = SLIDE_INITIAL_MULTIPLIER
	_long_heads.clear()
	_long_hold_progress.clear()

# ============================================================
#  内部计算
# ============================================================

## noteScore = scoreBase × blockTypeMultiplier × timingMultiplier × comboMultiplier
func _calculate_note_score(judgment: Judgment, block_type: int, timing_sec: float,
		long_instance_id: int, long_duration_sec: float) -> float:
	# 长条头/尾各一次判定：先取出本次倍率（同时推进头判/尾判状态），Miss 也要取出以免残留
	var block_mult: float = 0.0
	if block_type == BlockType.Long:
		block_mult = _get_long_multiplier(long_instance_id, long_duration_sec, judgment)
	if judgment == Judgment.MISS:
		return 0.0
	if block_type != BlockType.Long:
		block_mult = _get_block_type_multiplier(block_type)
	var timing_mult = _get_timing_multiplier(timing_sec)
	var combo_mult = _get_combo_multiplier()

	return max(1.0, SCORE_BASE * block_mult * timing_mult * combo_mult)

## 长条头/尾倍率：同 id 首次调用记头判（固定倍率并登记持续时间），第二次为尾判释放基础倍率。
## 头判、按住奖励与尾判倍率均随持续时间单调增长并收敛到上限，与帧率无关。
func _get_long_multiplier(long_instance_id: int, long_duration_sec: float, judgment: Judgment) -> float:
	if long_instance_id < 0:
		return LONG_FIRST_MULTIPLIER

	if not _long_heads.has(long_instance_id):
		# 首判：登记持续时间供按住奖励与尾判使用；未击中的 Miss 不登记，避免残留条目
		if judgment != Judgment.MISS:
			_long_heads[long_instance_id] = long_duration_sec
			_long_hold_progress[long_instance_id] = 0.0
		return LONG_FIRST_MULTIPLIER

	_long_heads.erase(long_instance_id)
	_long_hold_progress.erase(long_instance_id)
	return LONG_TAIL_MIN_MULTIPLIER

## 长条按住进度计分：progress 为从长条开始到结束的时间进度（0.0 ~ 1.0）。
## 按住奖励倍率 = 持续时间倍率超出尾判基础倍率的部分 × LONG_HOLD_SCORE_SCALE，按进度增量发放；
## 只增加分数，不计入判定次数、连击、准确度或偏移统计。返回本次是否实际加分。
func record_long_hold_progress(long_instance_id: int, progress: float) -> bool:
	if not _long_heads.has(long_instance_id):
		return false
	var clamped_progress: float = clampf(progress, 0.0, 1.0)
	var prev_progress: float = float(_long_hold_progress.get(long_instance_id, 0.0))
	if clamped_progress <= prev_progress:
		return false
	_long_hold_progress[long_instance_id] = clamped_progress
	var dur_sec: float = maxf(float(_long_heads[long_instance_id]), 0.0)
	var beats: float = dur_sec * LONG_TAIL_BEATS_PER_SECOND
	var max_total_mult: float = (LONG_TAIL_MAX_MULTIPLIER
		- (LONG_TAIL_MAX_MULTIPLIER - LONG_TAIL_MIN_MULTIPLIER) * pow(LONG_TAIL_DECAY_FACTOR, beats))
	var hold_mult: float = maxf(max_total_mult - LONG_TAIL_MIN_MULTIPLIER, 0.0) * LONG_HOLD_SCORE_SCALE
	if hold_mult <= 0.0:
		return false
	var delta_progress: float = clamped_progress - prev_progress
	var score_add: float = (SCORE_BASE * hold_mult * delta_progress
		* _get_timing_multiplier(0.0) * _get_combo_multiplier())
	total_score += score_add
	return true

## blockTypeMultiplier（Block / Slide；Long 走 _get_long_multiplier）
func _get_block_type_multiplier(block_type: int) -> float:
	match block_type:
		BlockType.Block:
			# 命中点块(Block)时重置滑块(Slide)衰减
			_slide_current_multiplier = SLIDE_INITIAL_MULTIPLIER
			return 1.0

		BlockType.Slide:
			var mult = _slide_current_multiplier
			# 后续滑块(Slide)递减
			_slide_current_multiplier *= SLIDE_DECAY_FACTOR
			return mult

		_:
			return 1.0

## timingMultiplier = 1.06 * exp(-7.16 * timing)
func _get_timing_multiplier(timing_sec: float) -> float:
	return 1.06 * exp(-7.16 * timing_sec)

## comboMultiplier = 0.0809 + 0.199 * ln(combo)
func _get_combo_multiplier() -> float:
	if combo <= 1:
		return 1.0  # combo=0/1 时给基础值，避免 ln(0) 问题
	return 0.0809 + 0.199 * log(combo)

## 清理已结束的长条(Long)头判追踪（长条结束时调用）
func clear_long_instance(long_instance_id: int) -> void:
	_long_heads.erase(long_instance_id)
	_long_hold_progress.erase(long_instance_id)
