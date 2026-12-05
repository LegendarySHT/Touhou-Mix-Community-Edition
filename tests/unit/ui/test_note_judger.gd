extends "res://tests/helpers/base_test.gd"

## UI/Views/PlayView/NoteJudger.gd —— 触摸判定的「选哪个音符」逻辑。
##
## NoteJudger 是 RefCounted 纯函数，只通过注入的 flow_area 读平行数组，
## 所以这里用一个假宿主（内层类）就能覆盖全部判定分支，不需要场景树。
##
## 重点锁住三件事：
##   1. 默认判定方式必须是「最佳时机(先现先判)」——用户明确要求保持既有手感；
##   2. 「最临近」按欧氏距离选，且与先现先判在同一份候选里会选出不同音符；
##   3. 两种方式共用同一套候选过滤（水平半宽 / 时间窗 / 已判定标志）。

## 假 FlowArea：只提供 NoteJudger 会读的字段，常量值与 FlowArea 保持一致
class FakeFlowArea:
	const F_REMOVED := 1
	const F_JUDGED := 2
	const F_CAN_JUDGE := 4
	const F_HELD := 8
	const F_PASSED := 16
	const F_TAIL_JUDGED := 32

	var _rt_cx: PackedFloat32Array = PackedFloat32Array()
	var _rt_cy: PackedFloat32Array = PackedFloat32Array()
	var _rt_flags: PackedByteArray = PackedByteArray()
	var _st_start: PackedFloat32Array = PackedFloat32Array()
	var judge_window_ms: int = 0
	var _synced_current_time: float = 0.0

	## 批量灌入候选：xs/ys 为屏幕坐标，starts 为音符起始时间（毫秒）
	func fill(xs: Array, ys: Array, starts: Array, flags: Array = []) -> void:
		var n := xs.size()
		_rt_cx.resize(n)
		_rt_cy.resize(n)
		_rt_flags.resize(n)
		_st_start.resize(n)
		for i in range(n):
			_rt_cx[i] = float(xs[i])
			_rt_cy[i] = float(ys[i])
			_st_start[i] = float(starts[i])
			_rt_flags[i] = int(flags[i]) if i < flags.size() else 0

var judger: NoteJudger
var host: FakeFlowArea


func before_each() -> void:
	judger = NoteJudger.new()
	host = FakeFlowArea.new()
	judger.flow_area = host


func after_each() -> void:
	judger = null
	host = null


# ========== 默认值（最关键：不能改变既有手感）==========

func test_默认判定方式为先现先判() -> void:
	assert_eq(NoteJudger.DEFAULT_MODE, NoteJudger.JudgeMode.BEST_TIMING_FIFO,
		"默认必须是「最佳时机(先现先判)」")
	assert_eq(NoteJudger.JudgeMode.NEAREST, 0, "选项索引 0 = 最临近，与设置页顺序一致")
	assert_eq(NoteJudger.JudgeMode.BEST_TIMING_FIFO, 1, "选项索引 1 = 先现先判，与设置页顺序一致")


func test_不传判定方式时按默认方式判定() -> void:
	# 上面 100、下面 500，点击点在 (100, 100)：先现先判选下面那个
	host.fill([100.0, 100.0], [100.0, 500.0], [0.0, 0.0])
	var got := judger.find_best_note_index(Vector2(100, 100), [0, 1], 100.0)
	assert_eq(got, 1, "省略 mode 时应按先现先判，选最靠近底部的音符")


func test_未知判定方式回退到先现先判() -> void:
	host.fill([100.0, 100.0], [100.0, 500.0], [0.0, 0.0])
	assert_eq(judger.find_best_note_index(Vector2(100, 100), [0, 1], 100.0, 99), 1,
		"越界 mode 必须回退默认方式，不能返回 -1 或崩溃")
	assert_eq(judger.find_best_note_index(Vector2(100, 100), [0, 1], 100.0, -1), 1,
		"负数 mode 同样回退默认方式")


# ========== 两种方式的差异 ==========

## 关键区分用例：上面那个音符离点击点更近，但下面那个更早到达。
## 先现先判选下面（1），最临近选上面（0）。
func test_最临近与先现先判在同一候选集上选出不同音符() -> void:
	host.fill([100.0, 100.0], [150.0, 500.0], [0.0, 0.0])
	var click := Vector2(100, 130)

	var fifo := judger.find_best_note_index(click, [0, 1], 100.0, NoteJudger.JudgeMode.BEST_TIMING_FIFO)
	var nearest := judger.find_best_note_index(click, [0, 1], 100.0, NoteJudger.JudgeMode.NEAREST)

	assert_eq(fifo, 1, "先现先判：选最靠近底部（最早到达）的音符")
	assert_eq(nearest, 0, "最临近：选离点击位置欧氏距离最小的音符")


func test_最临近_按欧氏距离而不是只看垂直() -> void:
	# 判定宽度 400 → 半宽 200，两个候选都在水平范围内
	# 0 号正下方 230px；1 号斜下方 (280, 260) → 距离 sqrt(180² + 160²) ≈ 240.8
	host.fill([100.0, 280.0], [330.0, 260.0], [0.0, 0.0])
	var got := judger.find_best_note_index(Vector2(100, 100), [0, 1], 400.0, NoteJudger.JudgeMode.NEAREST)
	assert_eq(got, 0, "欧氏距离更小的音符优先")

	# 把 1 号挪近：距离 sqrt(180² + 60²) ≈ 189.7 < 230
	host.fill([100.0, 280.0], [330.0, 160.0], [0.0, 0.0])
	var got2 := judger.find_best_note_index(Vector2(100, 100), [0, 1], 400.0, NoteJudger.JudgeMode.NEAREST)
	assert_eq(got2, 1, "换成更近的斜向音符后应改选它")


func test_先现先判_同高时选水平更近的() -> void:
	# 点击 x=150：0 号水平距离 50，1 号水平距离 30 → 应选 1
	host.fill([100.0, 180.0], [500.0, 500.0], [0.0, 0.0])
	var got := judger.find_best_note_index(Vector2(150, 100), [0, 1], 200.0,
		NoteJudger.JudgeMode.BEST_TIMING_FIFO)
	assert_eq(got, 1, "同高音符按与点击位置的水平距离决定（50 vs 30，选更近的 1 号）")

	# 把点击点挪到 0 号附近：水平距离 10 vs 70 → 应选 0
	var got2 := judger.find_best_note_index(Vector2(110, 100), [0, 1], 200.0,
		NoteJudger.JudgeMode.BEST_TIMING_FIFO)
	assert_eq(got2, 0, "换到 0 号附近后应改选 0 号")


func test_先现先判_更低优先于更近() -> void:
	# 0 号更近（x 几乎对齐）但更高；1 号更低但水平偏一点（110 < 半宽 150）
	host.fill([150.0, 260.0], [300.0, 600.0], [0.0, 0.0])
	var got := judger.find_best_note_index(Vector2(150, 100), [0, 1], 300.0,
		NoteJudger.JudgeMode.BEST_TIMING_FIFO)
	assert_eq(got, 1, "先现先判的主判据是「更靠底部」，不能退化成选最近的")


# ========== 共用过滤：水平半宽 ==========

func test_两种方式都过滤掉水平超出半宽的音符() -> void:
	# 判定宽度 100 → 半宽 50；两个音符都在 x=400，点击 x=100
	host.fill([400.0, 400.0], [150.0, 500.0], [0.0, 0.0])
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 100), [0, 1], 100.0, mode), -1,
			"水平超出半宽的候选必须全部排除（mode=%d）" % mode)


func test_边界上半宽内仍可判定() -> void:
	# 半宽 50，x 差正好 50 → 仍在范围内
	host.fill([150.0], [500.0], [0.0])
	assert_eq(judger.find_best_note_index(Vector2(100, 100), [0], 100.0, NoteJudger.JudgeMode.NEAREST), 0,
		"恰好落在半宽边界上的音符应可判定")


# ========== 共用过滤：判定有效区时间窗 ==========

func test_时间窗_两种方式都跳过过远的未来音符() -> void:
	# 0 号已过线（start 在过去），1 号在 2000ms 之后
	host.fill([100.0, 100.0], [400.0, 120.0], [-500.0, 2000.0])
	host.judge_window_ms = 500
	host._synced_current_time = 0.0
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 400), [0, 1], 100.0, mode), 0,
			"超出时间窗的未来音符必须被排除（mode=%d）" % mode)


func test_时间窗_关闭时不限制() -> void:
	host.fill([100.0, 100.0], [400.0, 120.0], [-500.0, 2000.0])
	host.judge_window_ms = 0
	host._synced_current_time = 0.0
	assert_eq(judger.find_best_note_index(Vector2(100, 120), [0, 1], 100.0, NoteJudger.JudgeMode.NEAREST), 1,
		"垂直全幅（window=0）时未来音符同样可判，按距离选最近的那个")


# ========== 共用过滤：已判定 / 按住 / 移除 ==========

func test_两种方式都排除已判定按住移除的音符() -> void:
	# 1 号在下方且更近，但带 F_JUDGED
	host.fill([100.0, 100.0], [200.0, 500.0], [0.0, 0.0],
		[0, FakeFlowArea.F_JUDGED])
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 200), [0, 1], 100.0, mode), 0,
			"已判定的音符不能再被选中（mode=%d）" % mode)

	host.fill([100.0, 100.0], [200.0, 500.0], [0.0, 0.0],
		[0, FakeFlowArea.F_HELD])
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 200), [0, 1], 100.0, mode), 0,
			"被按住的长条不能再被选中（mode=%d）" % mode)

	host.fill([100.0, 100.0], [200.0, 500.0], [0.0, 0.0],
		[0, FakeFlowArea.F_REMOVED])
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 200), [0, 1], 100.0, mode), 0,
			"已移除的音符不能再被选中（mode=%d）" % mode)


func test_无候选返回负一() -> void:
	host.fill([100.0], [500.0], [0.0])
	for mode in [NoteJudger.JudgeMode.NEAREST, NoteJudger.JudgeMode.BEST_TIMING_FIFO]:
		assert_eq(judger.find_best_note_index(Vector2(100, 100), [], 100.0, mode), -1,
			"空候选集返回 -1（mode=%d）" % mode)
