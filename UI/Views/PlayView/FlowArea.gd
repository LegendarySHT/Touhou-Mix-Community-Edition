extends Control

class_name FlowArea

@onready var _particle_drawer: ParticleBatchDrawer = %ParticleBatchDrawer

########## 配置参数 #############
var auto_mode: bool = false
# 游玩限制（0=无限制, 1=Full Combo, 2=All Perfect）：出现会导致重试的判定时冻结演出
const LIMIT_NONE: int = 0
const LIMIT_FULL_COMBO: int = 1
const LIMIT_ALL_PERFECT: int = 2
var limit_mode: int = LIMIT_NONE
## 限制失败动画状态
const _LIMIT_DECEL_SEC: float = 1.6       # 屏幕内音符减速到停的时长（整段动画约 2s，结束由 PlayView 控制）
var _limit_fail_active: bool = false       # 失败演出接管 _process（不再生成/判定音符）
var _limit_anim_time_ms: float = 0.0       # 演出期间的模拟渲染时钟（从失败时刻起按减速后的速度推进）
var _limit_anim_elapsed_sec: float = 0.0   # 演出已进行的真实时长（决定减速曲线进度）
# 判定方式（NoteJudger.JudgeMode）：0=最临近, 1=最佳时机(先现先判，默认)
# 从 judge_criteria 配置初始化，默认值与 config.ini 一致
var judge_mode: int = NoteJudger.DEFAULT_MODE
# 判定有效区时间窗（毫秒），0 = 垂直全幅（筛选音符时不受时间限制）
var judge_window_ms: int = 0
# 判定有效区选项 -> 时间窗(ms) 映射（索引与设置页 "judge_window_ms" 选项顺序一致）
const _JUDGE_WINDOW_OPTIONS: Array[int] = [0, 1000, 500, 250]
# 音符无效时机（0=立即, 1=Perfect后, 2=Great后, 3=Good后）：音符出屏后仍可在所选判定窗口内被判定，超出窗口才判 Miss
var judge_invalid_timing: int = 1
# 音符无效窗口（毫秒），-1 = 立即（出屏即失效）
var _invalid_window_ms: float = -1.0
# 音符无效时机选项 -> 判定窗口键（索引与设置页 "judge_invalid_timing" 选项顺序一致）
const _INVALID_TIMING_WINDOW_KEYS: Array[String] = ["", "perfect", "great", "good"]
var note_judge_width: int = 100  # 统一判定宽度，从 Judge/block_judging_width 配置读取
var note_visual_width: int = 200  # 从 Appearance/block_size 配置读取
var glow_intensity: float = 1.0
var glow_size: float = 20.0
# 发光范围模式：0 中心点，1 上色区域，2 整个音符
var glow_mode: int = 0
# 光效绘制层级：0 音符下，1 音符上
var glow_layer_mode: int = 0
var check_slide_when_finger_up: bool = false  # Judge/check_instant_blocks_when_finger_up
var only_perfect_slides: bool = false  # Judge/only_perfect_instant_blocks_before_judge
var note_judger: NoteJudger = NoteJudger.new()

# 音符下落动画
var trans_before_line: int = Tween.TRANS_LINEAR as int
var ease_before_line: int = Tween.EASE_IN_OUT as int
var trans_after_line: int = Tween.TRANS_LINEAR as int
var ease_after_line: int = Tween.EASE_OUT as int

var note_color_short: Color = Color.DEEP_PINK
var note_color_slide: Color = Color.CYAN
var note_color_long: Color = Color.DARK_ORANGE

# 当前皮肤的完整配置（来自 skin.ini 新结构）
# {general:{enable_glow,custom_color}, short:{...}, instant:{...}, long:{...}}（skin 键名保持旧格式：short=点块 Block、instant=滑块 Slide）
var _skin_config: Dictionary = {}

# 光效总开关（来自 [general] enable_glow）
var _is_glow_enabled: bool = false

# long-f 中部贴图应用方式："repeat"（水平拉伸+垂直重复）或 "stretch"（固定比例映射，不随身体压缩）
var _long_f_mode: String = SkinManager.LONG_F_MODE_REPEAT
# stretch 模式的贴图映射方式："screen"（方案 A：屏幕固定映射）或 "length"（方案 B：按身体基准长度映射）
var _long_stretch_mode: String = SkinManager.LONG_STRETCH_MODE_LENGTH

# 长条连接模式："edge"（边缘连接，默认）或 "center"（中心连接）
var _long_connect_mode: String = SkinManager.LONG_CONNECT_MODE_EDGE
var _long_connect_center: bool = false  # 缓存 _long_connect_mode=="center"，热路径避免每帧字符串比较

# 随机颜色（由 PlayView 在 _prepare_game 时生成并传入）
# 结构: {note_type_key: Color}，仅在该类型启用 random_color 时存在对应键
var _random_colors: Dictionary = {}

# 全局随机颜色（非键盘模式 + 皮肤 custom_color 关闭时生效）
# 由 PlayView 在 _prepare_game 时生成并传入，结构同 _random_colors
var _global_random_colors: Dictionary = {}

## 设置随机颜色（PlayView 在 _prepare_game 生成后调用，不再直接写内部字段）
## is_global=true 写入全局随机调色板（非键盘模式），false 写入皮肤内随机颜色
func set_random_colors(colors: Dictionary, is_global: bool) -> void:
	if is_global:
		_global_random_colors = colors
	else:
		_random_colors = colors

# 最终解析出的音符颜色（结合 custom_color 主开关 + enable_color + random_color）
# 结构: {note_type_key: Color}，键为 "short"/"instant"/"long"（short=点块 Block、instant=滑块 Slide）
var _resolved_colors: Dictionary = {}

# 判定参数（毫秒）- 与 ScoreCalculator.JUDGE_WINDOWS（秒）对应
var judge_windows: Dictionary = {
	"perfect": 50,    # < 0.05s
	"great": 150,     # < 0.15s
	"good": 200,      # < 0.20s
	"bad": 500        # < 0.50s
}

# 音符生成提前量（毫秒） - 确保音符在到达判定线前有足够时间显示 - 调下落速度也是用它
var note_generation_lead_time: float = 1000.0

# 下落参数
var _note_fall_time_seconds: float = 1.0
var _note_fall_speed_after_judge_multiplier: float = 1.0
# 渲染裁剪参数：仅影响可见性，不影响判定/时序
var _note_cull_margin_top: float = 120.0
var _note_cull_margin_bottom: float = 180.0
var spark_presets: Dictionary = {}
var spark_emitters: Dictionary = {}
var spark_scalings: Dictionary = {}
var spark_alphas: Dictionary = {}
var spark_emitter_scales: Dictionary = {}
## 判定类型（与判定特效配置键 {j}_spark_* 一一对应）
const _JUDGE_TYPES: Array[String] = ["Perfect", "Great", "Good", "Bad"]
###################################

## note_judged(result: String, offset: String, block_type: int, timing_sec: float, signed_offset_sec: float, long_instance_id: int)
## block_type: KeySequenceManager.BlockType 值 (0=Block=点块,1=Slide=滑块,2=Long=长条)
## 与 FlowNote.NoteType / ScoreCalculator.BlockType 同名同值，可直接透传
## timing_sec: 偏差绝对值(秒)  signed_offset_sec: 带符号偏差(秒)
## long_instance_id: 长条唯一实例 ID（长条双判定的头/尾判定共用同一衰减链；非长条为 -1）
signal note_judged(result: String, offset: String, block_type: int, timing_sec: float, signed_offset_sec: float, long_instance_id: int)
## long_holding(long_instance_id: int) - 长条持续加分 tick
signal long_holding(long_instance_id: int)
## 游玩限制失败：会导致重试的判定已出现，PlayView 据此停止歌曲并启动重试倒计时。
## 减速/闪烁演出由本节点接管，详见 _process_limit_fail_animation。
signal limit_failed

# 音符相关
var lane_width: float = 0
# 音符按 类型(Block/Slide/Long) → 颜色 → Array[int] 三级分桶存储
# 桶元素为 seq 索引（而非对象），_process 免逐音符类型分发；同色桶供 GlowLayer 共用一份 modulate
# （音符本体的绘制顺序改由下面的 _draw_order 决定，不再按颜色桶顺序绘制）
const _TYPE_ORDER: Array = [FlowNote.NoteType.Block, FlowNote.NoteType.Slide, FlowNote.NoteType.Long]
## _process 热路径遍历用：Block/Slide 共用 _update_block_note_fall，避免每帧分配 [Block, Slide] 数组
const _BLOCK_SLIDE_TYPES: Array = [FlowNote.NoteType.Block, FlowNote.NoteType.Slide]
var _note_buckets: Dictionary = {
	FlowNote.NoteType.Block: {},
	FlowNote.NoteType.Slide: {},
	FlowNote.NoteType.Long: {},
}

## 绘制顺序（=覆盖顺序）：每种类型一个 seq 索引数组，按 _st_start 升序存放（先出现=靠下=靠前）。
## NoteBatchDrawer 逆序遍历它绘制：后画者覆盖先画者，于是"先出现的（靠下）"盖在"后出现的"上方。
## 与 _note_buckets（按颜色分桶）并存：spawn 时同时登记（_add_to_bucket / _add_to_draw_order），
## 帧末 _sweep_removed_from_buckets 一起清理已移除项。
var _draw_order: Dictionary = {
	FlowNote.NoteType.Block: [],
	FlowNote.NoteType.Slide: [],
	FlowNote.NoteType.Long: [],
}
var _active_note_count: int = 0  # 活跃音符计数
var _notes_by_lane: Dictionary = {}  # 按轨道分组索引：{lane: Array[int]}，加速音符判定查找

# ===== 并排音符连接线 =====
# 出现时间相同的音符两两相连（按轨道从左到右连成一条折线）。边在 build_seq_data 时
# 一次性预建，运行期只按端点存活状态决定画不画，避免每帧重新聚类。
# 存储为扁平的 seq 索引对：[a0, b0, a1, b1, ...]
const _CONNECT_TIME_TOLERANCE_MS: float = 12.0  # 同刻判定容差，覆盖生成器的 10ms 和弦批
var _connect_edges: PackedInt32Array = PackedInt32Array()
var _connect_lines_enabled: bool = false


# Block/Slide/Long 音符批量绘制器（PlayView.tscn 场景节点，Node2D _draw 替代 N 个 Control 节点）
@onready var _note_drawer: NoteBatchDrawer = %NoteBatchDrawer
# 皮肤图集缓存（键为贴图实例签名），开局/重试命中缓存避免重复烘焙
var _note_atlas_cache: Dictionary = {}
var _colored_atlas_cache: Dictionary = {}
var _glow_source_sig: String = ""
var _last_color_plan_sig: String = ""
var _current_skin_name: String = ""

# 手动触发音符的 NoteOff 调度器（演奏模式，按播放位置驱动）
var _manual_off_scheduler = ManualNoteOffScheduler.new()

var _note_fall_calculator: NoteFallCalculator = NoteFallCalculator.new()
# C# 下落位置计算核心：每帧一次跨语言调用批量计算全部活跃音符位置
var _flow_core: FlowAreaCore = null
var _flow_core_ready: bool = false
# C# 批量路径的固定容量复用缓冲（按写入计数使用，避免每帧清空重分配）
var _cs_bs_indices: PackedInt32Array = PackedInt32Array()
var _cs_bs_halfs: PackedFloat32Array = PackedFloat32Array()
var _cs_long_indices: PackedInt32Array = PackedInt32Array()
var _cs_long_halfs: PackedFloat32Array = PackedFloat32Array()
var _cs_long_held: PackedByteArray = PackedByteArray()
var _cs_long_auto: PackedByteArray = PackedByteArray()

var parent_node: Node = null

# 【方案C】从PlayView同步的当前播放时间（毫秒）
## 这个时间来自 PlaybackDisplay.get_position_ms()，已包含缓冲补偿
## 用于确保note判定与MIDI播放位置完全同步
var _synced_current_time: float = 0.0

# 渲染时钟（毫秒）：来自 PlayView 的平滑视觉墙钟，仅用于计算音符显示位置。
# 判定（过线/Miss/长条结束/滑过认领）仍用 _synced_current_time（音频钟），保证判定与声音对齐。
var _render_time_ms: float = 0.0
## 判定入口用的位置口径（每帧由 PlayView 推一次；见 set_current_time 的说明）
var _judge_time_ms: float = 0.0

# ===== 平行数组（彻底无 FlowNote 对象，直接消费 C# 静态数据 + 本地运行态数组）=====
# 索引 = C# KeySequenceCore 的 seq 索引。静态数据（时间/时长/类型/轨道）在 build_seq_data() 时
# 从 C# 一次快照进 _st_* ；运行态（坐标/判定标志/长条状态）存于 _rt_*。
# 只按索引写数组元素，全程不创建任何音符对象，内存与活动音符数解耦（数组长度=序列总条数，固定分配一次）。
var _st_type: PackedByteArray = PackedByteArray()        # 0=Block 1=Slide 2=Long（与 FlowNote.NoteType 同名同值）
var _st_start: PackedFloat32Array = PackedFloat32Array()
var _st_dur: PackedFloat32Array = PackedFloat32Array()
var _st_lane: PackedInt32Array = PackedInt32Array()
var _count: int = 0                                     # 序列总数（=数组长度）

# 运行态标志位打包到一个字节（_rt_flags）：
const F_REMOVED := 1      # 已从绘制列表移除
const F_JUDGED := 2       # 已被判定过（长条为首判/头部判定）
const F_CAN_JUDGE := 4    # 滑块可被认领（键盘模式）
const F_HELD := 8         # 长条被按住
const F_PASSED := 16      # 已过判定线
const F_TAIL_JUDGED := 32 # 长条尾部已判定（双判定模型的第二次判定：按完=Perfect / 临近结束松手按偏差判定 / 断开=Miss）
var _rt_flags: PackedByteArray = PackedByteArray()
var _rt_x: PackedFloat32Array = PackedFloat32Array()            # cached_x（左缘）
var _rt_cx: PackedFloat32Array = PackedFloat32Array()            # cached_center_x（判定/绘制用）
var _rt_cy: PackedFloat32Array = PackedFloat32Array()            # cached_center_y（每帧更新）
var _rt_half: PackedFloat32Array = PackedFloat32Array()          # Block/Slide 半高
var _rt_color: PackedColorArray = PackedColorArray()             # 每音符颜色（轨道交替色/皮肤解析色）
var _rt_x_base: PackedFloat32Array = PackedFloat32Array()        # Long spawn 基准左缘 x（拖动手势偏移基准）
var _rt_head_cy: PackedFloat32Array = PackedFloat32Array()       # Long 头部中心 y
var _rt_tail_cy: PackedFloat32Array = PackedFloat32Array()       # Long 尾部中心 y
var _rt_head_half: PackedFloat32Array = PackedFloat32Array()     # Long 头部半高
var _rt_tail_half: PackedFloat32Array = PackedFloat32Array()     # Long 尾部半高
var _rt_body_top: PackedFloat32Array = PackedFloat32Array()      # Long body 顶部 y
var _rt_body_h: PackedFloat32Array = PackedFloat32Array()        # Long body 高度
var _rt_body_ref_len: PackedFloat32Array = PackedFloat32Array()  # Long body 基准长度（stretch=length 映射的固定比例基准）
var _rt_cooldown: PackedFloat32Array = PackedFloat32Array()      # 长按触发计时器
var _rt_hold_press_x: PackedFloat32Array = PackedFloat32Array()  # 长按记录触摸 x（NAN=非触摸来源）
var _rt_long_id: PackedInt32Array = PackedInt32Array()           # 长条唯一实例 ID
var _rt_claimed: PackedInt32Array = PackedInt32Array()           # 认领该滑块的触点 ID（-1=无）
var _rt_held_by: PackedInt32Array = PackedInt32Array()           # 按住长条的触点 ID（-1=无）
var _needs_bucket_sweep: bool = false                            # 本帧是否有移除待清理分桶
var _next_long_id: int = 0                                       # 长条唯一实例 ID 生成器

## 唯一长条实例 ID（原 FlowNote._gen_long_id，供 ScoreCalculator 独立衰减链）
func _alloc_long_id() -> int:
	_next_long_id += 1
	return _next_long_id

# ========== 静态数据快照 / 运行态数组生命周期 ==========

## 全量预建：开局前由 PlayView 调用，一次性把 C# KeySequenceCore 全部序列的静态数据
## （时间/时长/类型/轨道）快照进 _st_*，并预分配运行态数组。此后游戏内零对象、零新建。
func build_seq_data() -> void:
	var ksm = ServiceHub.keys
	var cnt := ksm.seq_count()
	_count = cnt
	_st_type.resize(cnt)
	_st_start.resize(cnt)
	_st_dur.resize(cnt)
	_st_lane.resize(cnt)
	_rt_flags.resize(cnt)
	_rt_x.resize(cnt)
	_rt_cx.resize(cnt)
	_rt_cy.resize(cnt)
	_rt_half.resize(cnt)
	_rt_color.resize(cnt)
	_rt_x_base.resize(cnt)
	_rt_head_cy.resize(cnt)
	_rt_tail_cy.resize(cnt)
	_rt_head_half.resize(cnt)
	_rt_tail_half.resize(cnt)
	_rt_body_top.resize(cnt)
	_rt_body_h.resize(cnt)
	_rt_body_ref_len.resize(cnt)
	_rt_cooldown.resize(cnt)
	_rt_hold_press_x.resize(cnt)
	_rt_long_id.resize(cnt)
	_rt_claimed.resize(cnt)
	_rt_held_by.resize(cnt)
	var lc: int = maxi(1, parent_node.get_lane_count())

	var snap: Dictionary = ksm.seq_snapshot()
	if snap.is_empty():
		for i in cnt:
			var lane: int = ksm.seq_lane(i)
			if lane < 0:
				lane = posmod(ksm.seq_pitch(i), lc)
			else:
				lane = lane % lc
			_st_lane[i] = lane
			_st_start[i] = ksm.seq_start_ms(i)
			_st_dur[i] = ksm.seq_dur_ms(i)
			_st_type[i] = _seq_type_to_int(ksm.seq_type(i))
			_rt_claimed[i] = -1
			_rt_held_by[i] = -1
			_rt_long_id[i] = -1
	else:
		var starts: PackedFloat32Array = snap["start"]
		var durs: PackedFloat32Array = snap["dur"]
		var lanes: PackedInt32Array = snap["lane"]
		var pitches: PackedInt32Array = snap["pitch"]
		var types: PackedInt32Array = snap["type"]
		for i in cnt:
			var lane: int = lanes[i]
			if lane < 0:
				lane = posmod(pitches[i], lc)
			else:
				lane = lane % lc
			_st_lane[i] = lane
			_st_start[i] = starts[i]
			_st_dur[i] = durs[i]
			_st_type[i] = _seq_type_to_int(types[i])
			_rt_claimed[i] = -1
			_rt_held_by[i] = -1
			_rt_long_id[i] = -1
	note_idx = 0
	_build_connect_edges()
	_sync_sequences_to_core()

## 预建并排音符连接边：按出现时间聚类（序列按 start 升序，线性扫描即可），
## 同刻的音符按轨道从左到右排序后相邻两两连一条边。长条按其头部时刻参与同刻判定。
func _build_connect_edges() -> void:
	_connect_edges = PackedInt32Array()
	if not _connect_lines_enabled or _count < 2:
		return
	# 索引按 start 升序排序（C# 输出本身有序，这里再排保证稳）
	var indices: Array[int] = []
	indices.resize(_count)
	for i in _count:
		indices[i] = i
	indices.sort_custom(func(a: int, b: int) -> bool:
		var sa := _st_start[a]
		var sb := _st_start[b]
		if is_equal_approx(sa, sb):
			return _st_lane[a] < _st_lane[b]
		return sa < sb
	)
	var group: Array[int] = []  # 当前同刻组（已按轨道升序）
	var group_time: float = 0.0

	# 把当前同刻组按相邻配对写入边表
	for idx in indices:
		var start := _st_start[idx]
		if not group.is_empty() and start - group_time > _CONNECT_TIME_TOLERANCE_MS:
			for j in group.size() - 1:
				_connect_edges.append(group[j])
				_connect_edges.append(group[j + 1])
			group.clear()
		if group.is_empty():
			group_time = start
		group.append(idx)
	# 收尾最后一组
	for j in group.size() - 1:
		_connect_edges.append(group[j])
		_connect_edges.append(group[j + 1])

## C# BlockType → FlowNote.NoteType（三种枚举已统一同名同值，仅做防御性映射）
func _seq_type_to_int(t: int) -> int:
	match t:
		KeySequenceManager.BlockType.Block:
			return FlowNote.NoteType.Block
		KeySequenceManager.BlockType.Slide:
			return FlowNote.NoteType.Slide
		_:
			return FlowNote.NoteType.Long

## 序列总数（= _st_* 数组长度），供 PlayView 结算统计用
func get_sequence_count() -> int:
	return _count

## 判定总数（结算总音符数）：长条计 2（头/尾各一次判定），点块/滑块计 1。
## 长条持续 tick（long_holding，只加分不加 combo）不计入。
func get_note_judgment_count() -> int:
	var total := 0
	for i in _count:
		total += 2 if _st_type[i] == FlowNote.NoteType.Long else 1
	return total

## 清空全部平行数组（clear_flow_area 调用；build_seq_data 会重新分配）
func _reset_seq_arrays() -> void:
	_count = 0
	_st_type.clear()
	_st_start.clear()
	_st_dur.clear()
	_st_lane.clear()
	for arr in [
		_rt_flags, _rt_x, _rt_cx, _rt_cy, _rt_half, _rt_color,
		_rt_x_base, _rt_head_cy, _rt_tail_cy, _rt_head_half, _rt_tail_half,
		_rt_body_top, _rt_body_h, _rt_body_ref_len, _rt_cooldown, _rt_hold_press_x,
		_rt_long_id, _rt_claimed, _rt_held_by
	]:
		arr.clear()
	_flow_core_ready = false
	if _flow_core != null:
		_flow_core.SetSequences(PackedFloat32Array(), PackedFloat32Array())

var note_idx: int = 0  # 生成游标

# 多点触控支持
var touch_positions: Dictionary = {}  # 存储每个触摸点的位置
var active_holds: Dictionary = {}     # 存储正在按住长条音符的触摸点ID和对应的音符（触摸ID -> seq 索引）

# 触点手势状态（滑动事件跟踪）：touch_id -> {
#   "press_pos": Vector2,
#   "press_time_ms": float,
#   "last_pos": Vector2,
#   "last_time_ms": float,
#   "lanes": Array,           # 手指当前覆盖的轨道集合（轨道宽度=音符宽度，可多轨）
# }
# 滑键判定 = 点按(rule 1) + 滑动事件(rule 2/3/4)：
# - rule 1 点按：按 Block 判掉一个音符，同时视为滑入轨道（rule 3 接住列内其余已过线滑键）。
# - rule 2 过线：滑块到判定线瞬间，手指覆盖其轨道 / 键盘键按住 → 判掉（hold-catch）。
# - rule 3 滑入：覆盖集合新增某轨道 → 判掉该轨道已过线且仍在 great 窗口内的滑块。
# - rule 4 滑出/抬手：覆盖集合退出某轨道或抬手 → 判掉该轨道未过线但在 perfect 窗口内的滑块。
# 轨道宽度 = 音符判定宽度：12 轨窄轨下手指可同时覆盖多个轨道，集合差集即滑入/滑出；4 轨宽轨时退化为单轨。
# rule 5 抬手门控：位移 ≥ 一个音符宽度即视为滑出轨道。
var _gestures: Dictionary = {}

# 输入去重：防止桌面环境下鼠标与触摸事件双触发导致一次点击判定多个音符
const _PRESS_DEDUP_MS: float = 5.0
const _PRESS_DEDUP_DISTANCE: float = 6.0
var _last_press_time_ms: float = -1000000.0
var _last_press_pos: Vector2 = Vector2(-1000000.0, -1000000.0)
var _last_press_was_mouse: bool = false

var pressed_keys: Dictionary = {}
# 摇杆轴方向键位的当前状态（token → 是否已越过阈值），用于边沿检测
var _axis_pressed: Dictionary = {}

func init_flow_area():
	clear_flow_area()
	# 分桶模型：drawer 直接遍历 _note_buckets（按引用共享字典），增删无需再同步到 drawer
	_note_drawer.set_notes_source(_note_buckets)
	# 绘制顺序数组（按引用共享）：drawer 逆序遍历它决定覆盖层序
	_note_drawer.set_draw_order_source(_draw_order)
	# 注入本对象引用（drawer/GlowLayer 分桶存 int 索引，连接线边表也在本对象，均经此读取）
	_note_drawer.flow_area = self
	# NoteJudger 平行数组版同样需要宿主读取 _rt_cx/_rt_cy/_rt_flags
	note_judger.flow_area = self
	note_idx = 0

	# 清空手动 NoteOff 挂起队列（上一局的定时器/代数不应残留到下一局）
	_manual_off_scheduler.reset()

	if EvtBus and not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)

	auto_mode = ServiceHub.config.get_int("auto_mode") == 1
	limit_mode = ServiceHub.config.get_int("limit_mode", LIMIT_NONE)
	GLogger.info("FlowArea limit mode = %d" % limit_mode, "FlowArea")
	
	# 从配置读取判定方式（默认：最佳时机(先现先判)）
	judge_mode = clampi(ServiceHub.config.get_int("judge_criteria", NoteJudger.DEFAULT_MODE),
		0, NoteJudger.MAX_MODE)
	# 从配置读取判定有效区（时间窗）
	var judge_window_idx = ServiceHub.config.get_int("judge_window_ms", 0)
	judge_window_ms = _JUDGE_WINDOW_OPTIONS[clampi(judge_window_idx, 0, _JUDGE_WINDOW_OPTIONS.size() - 1)]
	# 从配置读取音符无效时机
	judge_invalid_timing = clampi(ServiceHub.config.get_int("judge_invalid_timing", 1), 0, _INVALID_TIMING_WINDOW_KEYS.size() - 1)
	_apply_invalid_timing_config()
	check_slide_when_finger_up = ServiceHub.config.get_int("check_instant_blocks_when_finger_up", 0) == 1
	only_perfect_slides = ServiceHub.config.get_int("only_perfect_instant_blocks_before_judge", 0) == 1

	# 从配置读取比例系数
	var block_size_ratio = ServiceHub.config.get_float("block_size", 6.5)
	var block_judge_ratio = ServiceHub.config.get_float("block_judging_width", 1.0)
	# 从配置读取音符绘制顺序（长条置底 / 长条置顶）
	_apply_note_draw_order()
	
	_apply_note_fall_config_from_settings()
	var lc = parent_node.get_lane_count()
	
	# 计算可游玩区域宽度
	var safe_width: float = max(1.0, get_viewport().get_visible_rect().size.x - 2.0 * float(parent_node.lane_padding))
	
	# 根据比例计算音符宽度（最小10px防止过小）
	note_visual_width = max(10.0, safe_width / block_size_ratio)
	note_judge_width = max(10.0, note_visual_width * block_judge_ratio)
	
	# 计算轨道间距（中间间距从可用宽度扣除，与 LaneEffect 布局一致，触摸估算不溢出）
	var mid_gap: float = float(parent_node.get_mid_lane_gap())
	if lc <= 1:
		lane_width = safe_width
	else:
		lane_width = max(1.0, (safe_width - mid_gap - float(note_visual_width)) / float(lc - 1))
	
	# 设置判定线位置
	_apply_judge_line_thickness()
	_apply_judge_line_position()
	
	# 配置初始化（基础粒子/散射粒子 preset + 整体缩放/不透明度/发射器缩放）
	_reload_spark_config()
	_init_note_pool()
	# 应用解析后的颜色（由 load_note_skin + PlayView 随机颜色生成共同决定）
	# 新音符颜色在 _spawn_note 时经 _get_note_color → _resolved_colors 应用，此处只刷新已存在音符
	refresh_note_colors()

	# 并排音符连接线：开关与粗细下发到绘制器（线画在音符下方）
	_connect_lines_enabled = ServiceHub.config.get_int("connect_parallel_notes", 0) == 1
	_note_drawer.set_connect_line_thickness(maxf(1.0, ServiceHub.config.get_float("connect_line_thickness", 4.0)))

	set_note_width(note_visual_width)

	# 同步 drawer 的裁剪参数和视口高度
	# 同时初始化 _cached_viewport_height：避免首帧 _process 之前若被其他路径调用 _spawn_note
	# 读到默认 0.0 导致 after_distance 计算错误
	_cached_viewport_height = get_viewport().get_visible_rect().size.y
	_note_drawer.set_cull_margins(_note_cull_margin_top, _note_cull_margin_bottom)
	_note_drawer.set_viewport_height(_cached_viewport_height)

	# 预计算下落距离和速度
	_recompute_fall_constants()

func _apply_judge_line_position() -> void:
	var viewport_height: float = get_viewport().get_visible_rect().size.y
	var offset: int = parent_node.judge_line_offset_y if parent_node else 200
	%JudgeLine.position.y = viewport_height - max(0, offset)
	_judge_line_y = %JudgeLine.position.y
	_recompute_fall_constants()

func _apply_judge_line_thickness() -> void:
	var thickness : int = max(1, ServiceHub.config.get_int("judge_line_thickness", 2))
	%JudgeLine.get_theme_stylebox("separator").thickness = thickness

## 解析音符无效窗口：立即失效为 -1，其余取所选判定等级的毫秒窗口
func _apply_invalid_timing_config() -> void:
	if judge_invalid_timing <= 0:
		_invalid_window_ms = -1.0
	else:
		_invalid_window_ms = float(judge_windows[_INVALID_TIMING_WINDOW_KEYS[judge_invalid_timing]])

func _apply_note_fall_config_from_settings() -> void:
	# 不写内联回退：config.ini 是默认值的权威来源，且 ConfigManager.merge_with_defaults
	# 保证默认层里有的键在读取时一定存在（默认值写两处正是此前漂移的成因）
	var note_fall_time = ServiceHub.config.get_float("note_fall_time")
	note_generation_lead_time = max(1.0, note_fall_time * 1000.0)
	# 把本页实际使用的"生成提前量"推给播放器：开局预卷时长由它推出（+1s 余量），
	# 保证"音符生成窗口"与"预卷"恒等对齐。此前预卷由 PlayView 按同一配置独立算一遍，
	# 两条规则不等价（本处有 1s 下限、那里恒加 1s），note_fall_time > 1.0 时会分叉。
	# 幂等；C# 侧只存一个标量，重复推送无副作用。
	var _mgr = ServiceHub.playback
	if _mgr != null:
		_mgr.set_note_generation_lead_ms(note_generation_lead_time)

	var note_fall_mode = ServiceHub.config.get_int("note_fall_mode")
	var note_fall_speed_after_judge_multiplier = ServiceHub.config.get_float("note_fall_speed_after_judge_multiplier", -1.0)
	if note_fall_speed_after_judge_multiplier <= 0.0:
		# 旧版这里回退读 [Appearance] grace_time（一个从未存在于默认配置的废弃键），
		# 实际永远拿到 1.0。直接写常量，去掉这条隐形的第二默认值。
		note_fall_speed_after_judge_multiplier = 1.0

	match note_fall_mode:
		0:
			var uniform_config = EasingMapper.get_preset_config(0)
			trans_before_line = EasingMapper.string_to_trans(uniform_config["before_func"])
			ease_before_line = EasingMapper.string_to_ease(uniform_config["before_phase"])
			trans_after_line = EasingMapper.string_to_trans(uniform_config["after_func"])
			ease_after_line = EasingMapper.string_to_ease(uniform_config["after_phase"])
		1:
			var accelerate_config = EasingMapper.get_preset_config(1)
			trans_before_line = EasingMapper.string_to_trans(accelerate_config["before_func"])
			ease_before_line = EasingMapper.string_to_ease(accelerate_config["before_phase"])
			trans_after_line = EasingMapper.string_to_trans(accelerate_config["after_func"])
			ease_after_line = EasingMapper.string_to_ease(accelerate_config["after_phase"])
		2:
			var before_func = ServiceHub.config.get_string("note_fall_easing_before_func", "LINEAR")
			var before_phase = ServiceHub.config.get_string("note_fall_easing_before_phase", "IN")
			var after_func = ServiceHub.config.get_string("note_fall_easing_after_func", "LINEAR")
			var after_phase = ServiceHub.config.get_string("note_fall_easing_after_phase", "IN")

			trans_before_line = EasingMapper.string_to_trans(before_func)
			ease_before_line = EasingMapper.string_to_ease(before_phase)
			trans_after_line = EasingMapper.string_to_trans(after_func)
			ease_after_line = EasingMapper.string_to_ease(after_phase)
		_:
			var fallback_config = EasingMapper.get_preset_config(0)
			trans_before_line = EasingMapper.string_to_trans(fallback_config["before_func"])
			ease_before_line = EasingMapper.string_to_ease(fallback_config["before_phase"])
			trans_after_line = EasingMapper.string_to_trans(fallback_config["after_func"])
			ease_after_line = EasingMapper.string_to_ease(fallback_config["after_phase"])

	_note_fall_time_seconds = note_fall_time
	_note_fall_speed_after_judge_multiplier = max(0.01, note_fall_speed_after_judge_multiplier)
	# 预计算下落窗口毫秒并重建缓动查表（每音符每帧的缓动从 O(easing 计算) 降到 O(1) 查表）
	_note_fall_pre_ms = max(1.0, _note_fall_time_seconds * 1000.0)
	_rebuild_curve_luts()

func _on_config_changed(key: String, value: Variant) -> void:
	# 按 key 分派：配置键全局唯一，不依赖 ini 的 section 归属
	match key:
		"auto_mode":
			auto_mode = int(value) == 1
			GLogger.info("FlowArea auto_mode updated: %s" % ("ON" if auto_mode else "OFF"), "FlowArea")
		"limit_mode":
			limit_mode = int(value)
			GLogger.info("FlowArea limit_mode updated: %d" % limit_mode, "FlowArea")
		"judge_window_ms":
			var idx = clampi(int(value), 0, _JUDGE_WINDOW_OPTIONS.size() - 1)
			judge_window_ms = _JUDGE_WINDOW_OPTIONS[idx]
		"judge_invalid_timing":
			judge_invalid_timing = clampi(int(value), 0, _INVALID_TIMING_WINDOW_KEYS.size() - 1)
			_apply_invalid_timing_config()
		"judge_criteria":
			# 判定方式热更新：只影响后续点击，不影响已判定的音符
			judge_mode = clampi(int(value), 0, NoteJudger.MAX_MODE)
			GLogger.info("FlowArea judge_mode updated: %d" % judge_mode, "FlowArea")
		"judge_line_position":
			_apply_judge_line_position()
		"block_judging_width", "block_size":
			# 需要重新计算音符尺寸
			_recalculate_note_dimensions()
		"check_instant_blocks_when_finger_up":
			check_slide_when_finger_up = int(value) == 1
		"only_perfect_instant_blocks_before_judge":
			only_perfect_slides = int(value) == 1
		"judge_line_thickness":
			_apply_judge_line_thickness()
		"connect_parallel_notes":
			_connect_lines_enabled = int(value) == 1
			_build_connect_edges()
			_note_drawer.request_redraw()
		"connect_line_thickness":
			_note_drawer.set_connect_line_thickness(maxf(1.0, float(value)))
		"note_draw_order":
			# 长条绘制层级（置底 / 置顶）热更新
			_apply_note_draw_order()
		"note_fall_time", "note_fall_mode", "note_fall_speed_after_judge_multiplier", \
		"note_fall_easing_before_func", "note_fall_easing_before_phase", \
		"note_fall_easing_after_func", "note_fall_easing_after_phase":
			_apply_note_fall_config_from_settings()
			_recompute_fall_constants()
			GLogger.info("Note fall config hot-reloaded: %s=%s" % [key, str(value)], "FlowArea")
		_:
			# 粒子特效配置（spark_* 一组键）：热更新，暂停中调整立即生效
			if key.ends_with("_spark_preset") or key.ends_with("_spark_emitter") \
					or key.ends_with("_spark_scaling") or key.ends_with("_spark_alpha") \
					or key.ends_with("_spark_emitter_scaling"):
				_reload_spark_config()

## 重新计算音符尺寸（根据比例系数）
func _recalculate_note_dimensions() -> void:
	var block_size_ratio = ServiceHub.config.get_float("block_size", 6.5)
	var block_judge_ratio = ServiceHub.config.get_float("block_judging_width", 1.0)
	var safe_width: float = max(1.0, get_viewport().get_visible_rect().size.x - 2.0 * float(parent_node.lane_padding))
	
	note_visual_width = max(10.0, safe_width / block_size_ratio)
	note_judge_width = max(10.0, note_visual_width * block_judge_ratio)

	set_note_width(note_visual_width)
	GLogger.info("Note dimensions recalculated: visual_width=%d, judge_width=%d" % [int(note_visual_width), int(note_judge_width)], "FlowArea")

## 应用音符绘制顺序设置（长条置底 / 长条置顶）到批量绘制器
func _apply_note_draw_order() -> void:
	var long_on_top = ServiceHub.config.get_int("note_draw_order", 0) == 1
	_note_drawer.set_draw_type_order(long_on_top)
	GLogger.info("Note draw order applied: long_on_top=%s" % str(long_on_top), "FlowArea")

# 修改音符皮肤 数组顺序[短块图片，短块上色区图片，滑块。。。，长条（从头到尾）]
func set_note_texture(texture_array: Array):
	# 把整套皮肤部件烘焙成单张图集：运行时整屏音符共用一张纹理，2D 合批可覆盖所有音符；
	# 图集按贴图实例签名缓存；颜色唯一时进一步合成为上色单层图集，否则回退 base/core 双层图集，
	# 构建失败时回退原图逐部件绘制（皮肤预览等路径仍走原图）
	var keyed: Dictionary = {}
	var keys: Array = NoteSkinAtlas.KEYS
	var key_count := mini(texture_array.size(), keys.size())
	var sig_parts := PackedStringArray()
	for i in range(key_count):
		keyed[keys[i]] = texture_array[i]
		var t = texture_array[i]
		sig_parts.append(str(t.get_instance_id()) if t != null else "0")
	var sig := "|".join(sig_parts)

	# 提取各部件归一化轮廓供轮廓光效预烘；贴图未变化时不重复提取
	if sig != _glow_source_sig:
		_note_drawer.set_glow_source_textures(keyed)
		_glow_source_sig = sig

	var part_colors := _collect_colored_atlas_colors()
	var color_sig := _color_plan_sig(part_colors) if not part_colors.is_empty() else ""
	_last_color_plan_sig = color_sig
	var colored: NoteBodyAtlas = null
	if not part_colors.is_empty():
		var colored_sig := sig + "#" + color_sig
		if _colored_atlas_cache.has(colored_sig):
			colored = _colored_atlas_cache[colored_sig]
		else:
			colored = NoteBodyAtlas.build(keyed, part_colors)
			_colored_atlas_cache[colored_sig] = colored
			while _colored_atlas_cache.size() > 2:
				var oldest_colored_key = _colored_atlas_cache.keys()[0]
				_colored_atlas_cache.erase(oldest_colored_key)
	if colored != null:
		_note_drawer.set_colored_atlas(colored)
	else:
		var atlas: NoteSkinAtlas = null
		if _note_atlas_cache.has(sig):
			# 命中缓存：成功返回图集，失败记录 null 直接走原图回退
			atlas = _note_atlas_cache[sig]
		else:
			atlas = NoteSkinAtlas.build(keyed)
			if atlas == null or atlas.texture == null:
				atlas = null
				GLogger.warning("音符皮肤图集构建失败，回退原图逐部件绘制", "FlowArea")
			_note_atlas_cache[sig] = atlas
			while _note_atlas_cache.size() > 2:
				var oldest_key = _note_atlas_cache.keys()[0]
				_note_atlas_cache.erase(oldest_key)
		if atlas != null:
			_note_drawer.set_skin_atlas(atlas)
		else:
			_note_drawer.set_skin_atlas(null)
			_note_drawer.set_textures(texture_array[0] if texture_array.size() > 0 else null,
				texture_array[1] if texture_array.size() > 1 else null,
				texture_array[2] if texture_array.size() > 2 else null,
				texture_array[3] if texture_array.size() > 3 else null)
			_note_drawer.set_long_textures(texture_array[4] if texture_array.size() > 4 else null,
				texture_array[5] if texture_array.size() > 5 else null,
				texture_array[6] if texture_array.size() > 6 else null,
				texture_array[7] if texture_array.size() > 7 else null,
				texture_array[8] if texture_array.size() > 8 else null,
				texture_array[9] if texture_array.size() > 9 else null)
	_note_drawer.set_long_body_mode(_long_f_mode)
	_note_drawer.set_long_stretch_mode(_long_stretch_mode)
	# 贴图变化会重算各类型半高：同步刷新最大全高，保证 _note_fall_distance/速度在换肤后不过期
	_note_max_size_y = _note_drawer.get_max_half_height() * 2.0
	_recompute_fall_constants()

# 收集每个部件唯一可用的上色颜色；存在多套颜色（如键盘交替轨道色）时返回空字典回退双层面板
func _collect_colored_atlas_colors() -> Dictionary:
	if _resolved_colors.is_empty():
		return {}
	var keyboard_mode: bool = parent_node != null and bool(parent_node.get("keyboard_mode"))
	var type_colors: Dictionary = {}
	for key in ["short", "instant", "long"]:
		var fallback: Color = _resolved_colors.get(key, Color.WHITE)
		var colors: Array = [fallback]
		if keyboard_mode and parent_node != null:
			var lc: int = parent_node.get_lane_count() if parent_node.has_method("get_lane_count") else 0
			for lane in range(lc):
				var lane_color = null
				if parent_node.has_method("get_lane_color"):
					lane_color = parent_node.get_lane_color(lane)
				var c: Color = lane_color if lane_color != null else fallback
				if not colors.has(c):
					colors.append(c)
					if colors.size() > 1:
						return {}
		type_colors[key] = colors[0]
	return {
		"short": type_colors["short"],
		"instant": type_colors["instant"],
		"long_b": type_colors["long"],
		"long_f": type_colors["long"],
		"long_t": type_colors["long"],
	}

func _color_plan_sig(part_colors: Dictionary) -> String:
	var out := PackedStringArray()
	for key in NoteBodyAtlas.PART_KEYS:
		var c: Color = part_colors.get(key, Color.WHITE)
		out.append("%.4f,%.4f,%.4f,%.4f" % [c.r, c.g, c.b, c.a])
	return "|".join(out)

# 颜色变化后按需重建上色图集（贴图签名未变，不会重复提取轮廓或重建普通图集）
func _refresh_colored_atlas_for_colors() -> void:
	var part_colors := _collect_colored_atlas_colors()
	var color_sig := _color_plan_sig(part_colors) if not part_colors.is_empty() else ""
	if color_sig == _last_color_plan_sig:
		return
	if _current_skin_name.is_empty() or not is_instance_valid(ServiceHub.skin):
		return
	var skin_textures: Dictionary = ServiceHub.skin.get_skin_textures(_current_skin_name)
	if skin_textures.is_empty():
		return
	var texture_array = [
		skin_textures.get("short"),
		skin_textures.get("short_core"),
		skin_textures.get("instant"),
		skin_textures.get("instant_core"),
		skin_textures.get("long_b"),
		skin_textures.get("long_b_core"),
		skin_textures.get("long_f"),
		skin_textures.get("long_f_core"),
		skin_textures.get("long_t"),
		skin_textures.get("long_t_core")
	]
	set_note_texture(texture_array)

# 加载并应用指定皮肤的贴图
func load_note_skin(skin_name: String = SkinManager.DEFAULT_SKIN_PRESET) -> void:
	_current_skin_name = skin_name
	# 获取皮肤贴图字典
	var skin_textures = {}
	if is_instance_valid(ServiceHub.skin):
		skin_textures = ServiceHub.skin.get_skin_textures(skin_name)
		# 加载皮肤完整配置（新结构）
		_skin_config = ServiceHub.skin.get_skin_config(skin_name)
		# 长条三项显示模式（连接/延伸/缩放基准）经统一入口一次取回，默认值收敛在 SkinManager
		var long_settings: Dictionary = ServiceHub.skin.get_long_settings(skin_name)
		_long_connect_mode = long_settings.get("connect_mode", SkinManager.LONG_CONNECT_MODE_EDGE)
		_long_connect_center = _long_connect_mode == SkinManager.LONG_CONNECT_MODE_CENTER
		_long_f_mode = long_settings.get("f_mode", SkinManager.LONG_F_MODE_REPEAT)
		_long_stretch_mode = long_settings.get("stretch_mode", SkinManager.LONG_STRETCH_MODE_LENGTH)
		# 读取光效总开关
		_is_glow_enabled = ServiceHub.skin.is_glow_enabled(skin_name)

	# 构建纹理数组，按顺序: short(点块Block), short_core, instant(滑块Slide), instant_core, long_b, long_b_core, long_f, long_f_core, long_t, long_t_core
	var texture_array = [
		skin_textures.get("short"),
		skin_textures.get("short_core"),
		skin_textures.get("instant"),
		skin_textures.get("instant_core"),
		skin_textures.get("long_b"),
		skin_textures.get("long_b_core"),
		skin_textures.get("long_f"),
		skin_textures.get("long_f_core"),
		skin_textures.get("long_t"),
		skin_textures.get("long_t_core")
	]

	# 解析音符颜色（基于新皮肤配置 + 已有 _random_colors），供上色图集构建
	_resolve_note_colors()

	# 应用贴图
	set_note_texture(texture_array)

	# 应用 long-f 中部贴图模式（repeat / stretch）
	_apply_long_f_mode()

	# 同步光效开关到 drawer（Long 与 Block/Slide 同走批量绘制，无需重建对象池）
	_note_drawer.set_glow_enabled(_is_glow_enabled)

	GLogger.info("Loaded note skin: %s, glow=%s, connect_mode=%s" % [skin_name, _is_glow_enabled, _long_connect_mode], "FlowArea")

## 根据 _skin_config + _random_colors + _global_random_colors 解析出最终音符颜色。
## 规则实现集中在 SkinManager.resolve_note_colors（与 NoteSkinAdjust 皮肤预览共用，避免两份逻辑漂移）
func _resolve_note_colors() -> void:
	var keyboard_mode: bool = parent_node != null and bool(parent_node.get("keyboard_mode"))
	_resolved_colors = SkinManager.resolve_note_colors(_skin_config, keyboard_mode,
		_random_colors, _global_random_colors)

## 重新解析颜色并同步到所有活跃音符（用于随机颜色刷新等场景）
## 每音符颜色在 _spawn_note 时由 _get_note_color 应用，此处只刷新已生成仍绘制的音符
func refresh_note_colors() -> void:
	_resolve_note_colors()
	_refresh_colored_atlas_for_colors()
	# 分桶模型：换色的音符从旧色桶移到新色桶（跳过已移除，避免与挂起的延迟删除竞态）
	for type_key in _TYPE_ORDER:
		var color_keys: Array = _note_buckets[type_key].keys()  # 拷贝，允许遍历中增删 key
		for color_key in color_keys:
			var bucket: Array = _note_buckets[type_key][color_key]
			var snapshot: Array = bucket.duplicate()  # 快照，遍历中 _move_note_to_bucket 安全
			for idx in snapshot:
				if _rt_flags[idx] & F_REMOVED:
					continue
				var new_color: Color = _get_note_color(_st_type[idx], _st_lane[idx])
				if new_color != _rt_color[idx]:
					_move_note_to_bucket(idx, new_color)
	_note_drawer.request_redraw()

# 根据皮肤配置设置 long-f 中部贴图的应用方式
# repeat → 水平拉伸+垂直重复（drawer 分条绘制）；stretch → 固定比例映射（映射方式见 long_stretch_mode）
# 模式值由 load_note_skin 经 ServiceHub.skin.get_long_settings 读入并缓存，此处只负责同步到批量绘制器
func _apply_long_f_mode() -> void:
	# 同步到批量绘制器（皮肤热切换时实时更新）
	_note_drawer.set_long_body_mode(_long_f_mode)
	_note_drawer.set_long_stretch_mode(_long_stretch_mode)

# 修改音符宽度
func set_note_width(wid: float):
	# 模板 Control 已移除：宽度同步给 drawer，由 drawer 按纹理比例派生各类型半高
	_note_drawer.set_note_width(wid)
	# 最大音符全高（下落距离用，保证音符在屏幕外生成/消失）
	_note_max_size_y = _note_drawer.get_max_half_height() * 2.0

func clear_flow_area():
	# 清空运行态分桶/索引/手势/平行数组（静态数据 _st_* 由 build_seq_data 重建，此处随数组一并清空）
	_note_drawer.clear()

	# 清空批绘粒子的活跃列表
	_particle_drawer.clear()

	for type_key in _TYPE_ORDER:
		_note_buckets[type_key].clear()
		_draw_order[type_key].clear()
	_active_note_count = 0
	_clear_lane_index()
	active_holds.clear()
	touch_positions.clear()
	_gestures.clear()
	pressed_keys.clear()
	_axis_pressed.clear()
	note_idx = 0
	_needs_bucket_sweep = false
	_connect_edges = PackedInt32Array()  # 清掉上一局的连接线边表
	_reset_seq_arrays()
	_reset_limit_fail_state()
	# 清掉上一局可能残留的轨道强制闪烁（失败演出被中途打断时）
	%LaneEffect.clear_beam()

	# 释放尚未触发的手动 NoteOff（游戏结束/清场时，避免音符一直挂在合成器上）
	_manual_off_scheduler.process(_synced_current_time, true)
	_manual_off_scheduler.reset()

## 检查是否还有活跃音符（用于游戏结束后等待音符自然消除）
func has_active_notes() -> bool:
	return _active_note_count > 0


var _note_max_size_y: float = 0
var _note_fall_speed: float = 0
var _note_fall_distance: float = 0

# 性能优化缓存：每帧热点路径避免重复读取节点属性 / 调用缓动计算
var _judge_line_y: float = 0.0  # %JudgeLine.position.y 缓存（_apply_judge_line_position 维护）
var _note_fall_pre_ms: float = 1000.0  # _note_fall_time_seconds*1000（clamp 后），下落窗口时长
var _after_speed_px_per_ms_inv: float = 0.0  # 判定线后下落速度的倒数 = 1.0 / (_note_fall_speed * 倍率)
const _CURVE_LUT_SIZE: int = 1024  # 缓动曲线查表分辨率（对 BACK/ELASTIC 等振荡曲线足够平滑）
var _curve_lut_before: PackedFloat32Array = PackedFloat32Array()  # 判定线前缓动曲线 LUT
var _curve_lut_after: PackedFloat32Array = PackedFloat32Array()   # 判定线后缓动曲线 LUT

## 根据 NoteType 返回 _resolved_colors 中对应的颜色
func _get_resolved_color_for_type(tp: FlowNote.NoteType) -> Color:
	match tp:
		FlowNote.NoteType.Block:
			# skin 键名保持旧格式：short=点块(Block)
			return _resolved_colors.get("short", Color.WHITE)
		FlowNote.NoteType.Slide:
			# skin 键名保持旧格式：instant=滑块(Slide)
			return _resolved_colors.get("instant", Color.WHITE)
		FlowNote.NoteType.Long:
			return _resolved_colors.get("long", Color.WHITE)
	return Color.WHITE

## 获取音符最终颜色：交替轨道颜色开启（键盘模式）时优先轨道色，否则回退皮肤解析色
func _get_note_color(tp: FlowNote.NoteType, lane_idx: int) -> Color:
	var lane_cl = parent_node.get_lane_color(lane_idx)
	return lane_cl if lane_cl != null else _get_resolved_color_for_type(tp)

## 生成音符：静态数据已快照在 _st_*，此处只初始化运行态坐标/半高/颜色/长条专属字段，
## 并加入分桶与轨道索引。全程不创建任何对象。
func _spawn_note(note_index: int) -> void:
	if note_index >= _count:
		return

	var tp: int = _st_type[note_index]
	var lane: int = _st_lane[note_index]

	# 计算音符位置（轨道几何由 LaneEffect 提供：左缘 x + 光柱宽度）
	# 音符始终以轨道中心为基准居中：margin 可为负（音符宽于光柱时两端对称溢出），
	# 保证音符中心恒等于光柱中心/轨道中心（否则音符宽于光柱时左对齐会导致光效相对偏左）
	var beam_margin : float= (%LaneEffect.get_lane_width() - note_visual_width) / 2.0
	var start_x : float = %LaneEffect.get_lane_x(lane) + beam_margin

	_rt_x[note_index] = start_x
	_rt_cx[note_index] = start_x + note_visual_width * 0.5
	_rt_color[note_index] = _get_note_color(tp, lane)

	if tp == FlowNote.NoteType.Long:
		_rt_x_base[note_index] = start_x  # 拖动手势偏移基准（按住时随触摸平移）
		_rt_head_half[note_index] = _note_drawer.get_long_head_half_height()
		_rt_tail_half[note_index] = _note_drawer.get_long_tail_half_height()
		_rt_held_by[note_index] = -1
		# spawn 即分配唯一实例 ID：首判（按下）与尾判（按完/断开）共用同一衰减链
		if _rt_long_id[note_index] < 0:
			_rt_long_id[note_index] = _alloc_long_id()
	else:
		_rt_half[note_index] = _note_drawer.get_half_height(tp)
		_rt_claimed[note_index] = -1
	_add_to_bucket(note_index)
	# 绘制顺序只在 spawn 时登记：换色（_move_note_to_bucket → _add_to_bucket）不改变时序，不重复插入
	_add_to_draw_order(note_index)
	_add_note_to_lane_index(note_index)
	_update_block_note_fall(note_index, _synced_current_time, _render_time_ms)

# ========== 游玩限制（Full Combo / All Perfect）失败演出 ==========

## 限制失败动画状态复位（开局/清场时调用）
func _reset_limit_fail_state() -> void:
	_limit_fail_active = false
	_limit_anim_time_ms = 0.0
	_limit_anim_elapsed_sec = 0.0

## 该判定是否违反当前游玩限制。AUTO 模式的判定不代表玩家失误，不触发重试。
func _should_limit_fail(result: String) -> bool:
	if _limit_fail_active:
		return false
	if parent_node == null:
		return false
	# AUTO 模式由程序自动演奏，判定抖动不代表玩家失误
	if auto_mode:
		return false
	# 曲终等待剩余音符落完时不再触发重试（否则会卡住结算前的清场流程）
	if parent_node.is_finishing_game():
		return false
	match limit_mode:
		LIMIT_FULL_COMBO:
			return result == "Bad" or result == "Miss"
		LIMIT_ALL_PERFECT:
			return result != "Perfect"
	return false

## 进入限制失败演出：闪烁失败音符所在轨道（音符本体可能已被判定回收，不再依赖它）。
func _begin_limit_fail(note_index: int) -> void:
	if _limit_fail_active:
		return
	_limit_fail_active = true
	_limit_anim_elapsed_sec = 0.0
	_limit_anim_time_ms = _render_time_ms
	%LaneEffect.flash_lane(_st_lane[note_index], _rt_color[note_index])
	limit_failed.emit()
	GLogger.info("Limit violated by note %d (limit=%d), playing retry animation" % [note_index, limit_mode], "FlowArea")

## 失败演出帧驱动：所有屏幕内音符按平滑降到 0 的速度继续下落（不生成/不判定）
func _process_limit_fail_animation(delta: float) -> void:
	_limit_anim_elapsed_sec += delta
	var t: float = clampf(_limit_anim_elapsed_sec / _LIMIT_DECEL_SEC, 0.0, 1.0)
	var speed: float = (1.0 - t) * (1.0 - t)
	_limit_anim_time_ms += delta * 1000.0 * speed

	for type_key in _BLOCK_SLIDE_TYPES:
		for color_key in _note_buckets[type_key]:
			for note_index in _note_buckets[type_key][color_key]:
				_update_block_note_fall(note_index, _limit_anim_time_ms, _limit_anim_time_ms)
	for color_key in _note_buckets[FlowNote.NoteType.Long]:
		for note_index in _note_buckets[FlowNote.NoteType.Long][color_key]:
			_update_long_note_fall(note_index, _limit_anim_time_ms, _limit_anim_time_ms)

	if has_active_notes():
		_note_drawer.request_redraw()
	if _needs_bucket_sweep:
		_sweep_removed_from_buckets()

## 集中刷新下落常量：距离 / 速度 / 线后速度（判定线 Y、音符尺寸、下落配置变化时调用）
func _recompute_fall_constants() -> void:
	_note_fall_distance = _judge_line_y + _note_max_size_y
	_note_fall_speed = _note_fall_calculator.compute_speed_px_per_ms(_note_fall_distance, _note_fall_time_seconds)
	_after_speed_px_per_ms_inv = 1.0 / max(0.0001, _note_fall_speed * _note_fall_speed_after_judge_multiplier)

## 重建两条缓动曲线的查表（配置变化时调用一次；热路径只查表）
func _rebuild_curve_luts() -> void:
	_curve_lut_before = _build_curve_lut(trans_before_line, ease_before_line)
	_curve_lut_after = _build_curve_lut(trans_after_line, ease_after_line)
	_sync_luts_to_core()

func _get_flow_core() -> FlowAreaCore:
	if _flow_core == null:
		_flow_core = FlowAreaCore.new()
	return _flow_core

## 同步谱面静态时间到 C# 核心；序列或 LUT 未就绪时 _process 回退 GDScript 路径
func _sync_sequences_to_core() -> void:
	_get_flow_core().SetSequences(_st_start, _st_dur)
	_flow_core_ready = _st_start.size() > 0 and _curve_lut_before.size() >= 2 and _curve_lut_after.size() >= 2

func _sync_luts_to_core() -> void:
	if _curve_lut_before.size() < 2 or _curve_lut_after.size() < 2:
		return
	_get_flow_core().SetCurveLuts(_curve_lut_before, _curve_lut_after)
	if _st_start.size() > 0:
		_flow_core_ready = true

func _build_curve_lut(trans: int, ease_: int) -> PackedFloat32Array:
	var lut := PackedFloat32Array()
	lut.resize(_CURVE_LUT_SIZE)
	for i in _CURVE_LUT_SIZE:
		lut[i] = _note_fall_calculator.evaluate_curve_progress(float(i) / float(_CURVE_LUT_SIZE - 1), trans, ease_)
	return lut

## Block/Slide 音符的 synced time 驱动位置更新 (替代 Tween)
## 每帧由 _process 调用, 根据 _synced_current_time 计算音符位置
## 同时处理过线回调 (Slide 检查/auto_mode) 和 Miss 判定
## 平行数组版：写 _rt_cy[note_index]，drawer 在 _draw 中读取
## current_time_ms = 判定时钟（音频），render_time_ms = 渲染时钟（平滑视觉，可选）
## 热路径：内联 _compute_center_y_by_judge_time + _evaluate_lut（每音符每帧 3 次函数调用 → 0）
func _update_block_note_fall(note_index: int, current_time_ms: float, render_time_ms: float = -1.0) -> void:
	if _rt_flags[note_index] & F_REMOVED:
		return
	if render_time_ms < 0.0:
		render_time_ms = current_time_ms
	var center_y := _compute_center_y_inlined(_st_start[note_index], render_time_ms,
		_rt_half[note_index], _note_fall_pre_ms, _CURVE_LUT_SIZE - 1)
	_apply_block_note_position(note_index, current_time_ms, center_y)

## 应用 Block/Slide 本帧位置并处理过线/漏击回调（C# 批量路径与逐音符路径共用）
func _apply_block_note_position(note_index: int, current_time_ms: float, center_y: float) -> void:
	if _rt_flags[note_index] & F_REMOVED:
		return
	var judge_time_ms = _st_start[note_index]
	_rt_cy[note_index] = center_y

	# 限制失败演出：只更新位置（减速下落），不再做判定/漏击处理
	if _limit_fail_active:
		return

	# 过线回调: 音符首次到达/超过判定线时触发
	if not (_rt_flags[note_index] & F_PASSED) and current_time_ms >= judge_time_ms:
		_rt_flags[note_index] |= F_PASSED
		if _rt_flags[note_index] & F_JUDGED or _rt_flags[note_index] & F_REMOVED:
			return
		if _st_type[note_index] == FlowNote.NoteType.Slide and _check_slide_stat(note_index):
			return
		if auto_mode:
			_auto_click(note_index)

	# Miss 判定: 音符超出窗口底部且未被击打 (原第二 Tween.finished 逻辑)
	# 音符无效时机：出屏时仍在所选判定窗口内则保留可判定，超出窗口后再判 Miss
	if not (_rt_flags[note_index] & F_JUDGED) and not (_rt_flags[note_index] & F_REMOVED) \
			and center_y >= _cached_viewport_height \
			and (_invalid_window_ms < 0.0 or current_time_ms - judge_time_ms > _invalid_window_ms):
		# 漏击已落到屏幕外：限制失败时闪其轨道，音符照常移除
		if _should_limit_fail("Miss"):
			_begin_limit_fail(note_index)
		_remove_note(note_index)
		note_judged.emit("Miss", "", _st_type[note_index], 1.0, 0.0, _rt_long_id[note_index])

## current_time_ms = 判定时钟（音频），render_time_ms = 渲染时钟（平滑视觉，可选）
## 平行数组版：写 _rt_head_cy/_rt_tail_cy/_rt_body_* 缓存字段，drawer 在 _draw 中读取绘制
func _update_long_note_fall(note_index: int, current_time_ms: float, render_time_ms: float = -1.0) -> void:
	if _rt_flags[note_index] & F_REMOVED:
		return
	if render_time_ms < 0.0:
		render_time_ms = current_time_ms
	var head_half = _rt_head_half[note_index]
	var tail_half = _rt_tail_half[note_index]
	var pre_ms = _note_fall_pre_ms
	var lut_m1 := _CURVE_LUT_SIZE - 1

	# 按住时长条头部钉在判定线，跳过缓动计算
	var head_center: float
	if _rt_flags[note_index] & F_HELD:
		head_center = _judge_line_y
	else:
		head_center = _compute_center_y_inlined(_st_start[note_index], render_time_ms, head_half, pre_ms, lut_m1)
	var tail_center = _compute_center_y_inlined(_st_start[note_index] + max(0.0, _st_dur[note_index]), render_time_ms, tail_half, pre_ms, lut_m1)
	# 长条连接模式：edge（边缘连接，body 从 tail_bottom 到 head_top）
	# 或 center（中心连接，body 从 tail_center 到 head_center，head/tail 各向 body 偏移半高）
	# 两种模式下 head/tail 矩形相同（head 半高居中于 head_center，tail 半高居中于 tail_center）
	var body_top: float
	var body_h: float
	if _long_connect_center:
		body_top = tail_center
		body_h = max(0.0, head_center - tail_center)
	else:
		# 边缘连接（默认）：body 从 tail_bottom（tail_center+tail_half）到 head_top（head_center-head_half）
		body_top = tail_center + tail_half
		body_h = max(0.0, (head_center - head_half) - (tail_center + tail_half))
	# body 基准长度（stretch=length 映射的固定比例基准）：恒速下落时身体的自然像素长度。
	# edge 模式身体两端各内缩头/尾半高；center 模式取头尾中心距。每帧重算，跟随速度配置变化
	var ref_len: float = _st_dur[note_index] * _note_fall_speed
	if not _long_connect_center:
		ref_len -= head_half + tail_half
	_apply_long_note_position(note_index, head_center, tail_center, body_top, body_h, maxf(ref_len, 1.0))

## 应用 Long 本帧位置并处理尾部漏击（C# 批量路径与逐音符路径共用）
func _apply_long_note_position(note_index: int, head_center: float, tail_center: float,
		body_top: float, body_h: float, body_ref_len: float) -> void:
	if _rt_flags[note_index] & F_REMOVED:
		return
	_rt_head_cy[note_index] = head_center
	_rt_tail_cy[note_index] = tail_center
	_rt_cy[note_index] = head_center  # 判定/特效用代表中心（NoteJudger / hit_pos）
	_rt_body_top[note_index] = body_top
	_rt_body_h[note_index] = body_h
	_rt_body_ref_len[note_index] = body_ref_len

	# 限制失败演出：只更新位置（减速下落），不再做尾部漏击处理
	if _limit_fail_active:
		return

	# 长条双判定（从未击打）：尾部落出屏幕底再计一次尾部 Miss 并移除。
	# 注意：头部落出屏幕【不】在此判 Miss——长条头部虽已落屏，但尾部尚未到达判定线时，
	# 音符主体仍在可视区内、整条尚未结束，应当仍可点击重新接住（按住直到尾部）。
	# 头部 Miss 仅在该长条「始终未被接住、尾部也落出屏幕」时，随下方尾部分支一并计入。
	if not (_rt_flags[note_index] & F_TAIL_JUDGED) and not (_rt_flags[note_index] & F_HELD) and _rt_held_by[note_index] < 0:
		# 音符无效时机与首判一致，以头部判定时间计算窗口
		if tail_center >= _cached_viewport_height \
				and (_invalid_window_ms < 0.0 or _synced_current_time - _st_start[note_index] > _invalid_window_ms):
			_judge_long_tail(note_index, "Miss")
			_remove_note(note_index)

## C# 批量路径：收集活跃音符 -> 一次跨语言调用计算全部位置 -> 按原顺序应用位置与判定回调。
## Block/Slide 先于 Long、Long 内先自动点击再更新的顺序与逐音符路径一致。
func _update_all_note_positions_cs() -> void:
	if _active_note_count == 0:
		return
	var flags := _rt_flags
	var bs_indices := _cs_bs_indices
	var bs_halfs := _cs_bs_halfs
	var long_indices := _cs_long_indices
	var long_halfs := _cs_long_halfs
	var long_held := _cs_long_held
	var long_auto := _cs_long_auto
	# 缓冲按活跃音符数扩容一次，后续帧复用；写入量由计数器记录，避免每帧清空后重新分配
	if bs_indices.size() < _active_note_count:
		var bs_cap := maxi(16, _active_note_count)
		bs_indices.resize(bs_cap)
		bs_halfs.resize(bs_cap)
	if long_indices.size() < _active_note_count:
		var long_cap := maxi(16, _active_note_count)
		long_indices.resize(long_cap)
		long_halfs.resize(long_cap * 2)
		long_held.resize(long_cap)
		long_auto.resize(long_cap)
	var bs_count := 0
	for type_key in _BLOCK_SLIDE_TYPES:
		for color_key in _note_buckets[type_key]:
			for note_index in _note_buckets[type_key][color_key]:
				if flags[note_index] & F_REMOVED:
					continue
				if bs_count >= bs_indices.size():
					var bs_cap := maxi(16, bs_indices.size() * 2)
					bs_indices.resize(bs_cap)
					bs_halfs.resize(bs_cap)
				bs_indices[bs_count] = note_index
				bs_halfs[bs_count] = _rt_half[note_index]
				bs_count += 1
	var long_count := 0
	for color_key in _note_buckets[FlowNote.NoteType.Long]:
		for note_index in _note_buckets[FlowNote.NoteType.Long][color_key]:
			if flags[note_index] & F_REMOVED:
				continue
			var auto_now: int = 0
			if auto_mode and not (flags[note_index] & F_HELD):
				if _synced_current_time + 5.0 >= _st_start[note_index]:
					auto_now = 1
			if long_count >= long_indices.size():
				var long_cap := maxi(16, long_indices.size() * 2)
				long_indices.resize(long_cap)
				long_halfs.resize(long_cap * 2)
				long_held.resize(long_cap)
				long_auto.resize(long_cap)
			long_indices[long_count] = note_index
			long_halfs[long_count * 2] = _rt_head_half[note_index]
			long_halfs[long_count * 2 + 1] = _rt_tail_half[note_index]
			long_held[long_count] = 1 if (flags[note_index] & F_HELD) or auto_now == 1 else 0
			long_auto[long_count] = auto_now
			long_count += 1
	if bs_count == 0 and long_count == 0:
		return
	var out: PackedFloat32Array = _flow_core.UpdatePositions(
		bs_indices, bs_halfs, bs_count, long_indices, long_halfs, long_held, long_count,
		_render_time_ms, _judge_line_y, _note_fall_distance, _note_fall_speed,
		_note_fall_pre_ms, _after_speed_px_per_ms_inv, _cached_viewport_height, _long_connect_center)
	if out.size() < bs_count + long_count * 5:
		# C# 未返回足够结果（含失败空数组）：回退逐音符计算，保证位置不丢失
		for k in range(bs_count):
			_update_block_note_fall(bs_indices[k], _synced_current_time, _render_time_ms)
		for k in range(long_count):
			if long_auto[k] != 0:
				_auto_click(long_indices[k])
			_update_long_note_fall(long_indices[k], _synced_current_time, _render_time_ms)
		return
	for k in range(bs_count):
		_apply_block_note_position(bs_indices[k], _synced_current_time, out[k])
	var long_base := bs_count
	for k in range(long_count):
		var note_index := long_indices[k]
		if long_auto[k] != 0:
			_auto_click(note_index)
		var o := long_base + k * 5
		_apply_long_note_position(note_index, out[o], out[o + 1], out[o + 2], out[o + 3], out[o + 4])

## 内联辅助：长条更新用（保留 _compute_center_y_by_judge_time 逻辑，但接收预计算常量避免重复取值）
## 等价于 _compute_center_y_by_judge_time(judge_time_ms, render_time_ms, half_height)，
## 但把 _note_fall_pre_ms / _CURVE_LUT_SIZE-1 作为参数传入，让调用方共享读取
func _compute_center_y_inlined(judge_time_ms: float, render_time_ms: float, half_height: float,
		pre_ms: float, lut_m1: int) -> float:
	var spawn_time_ms := judge_time_ms - pre_ms
	
	var scaled : float = 0.0
	var idx : int = 0
	if render_time_ms <= judge_time_ms:
		if render_time_ms < spawn_time_ms:
			return _judge_line_y - _note_fall_distance - (spawn_time_ms - render_time_ms) * _note_fall_speed
		var progress := clampf((render_time_ms - spawn_time_ms) / pre_ms, 0.0, 1.0)
		scaled = progress * float(lut_m1)
		idx = int(scaled)
		if idx >= lut_m1:
			return _judge_line_y - _note_fall_distance + _curve_lut_before[lut_m1] * _note_fall_distance
		var eased := _curve_lut_before[idx] + (_curve_lut_before[idx + 1] - _curve_lut_before[idx]) * (scaled - float(idx))
		return _judge_line_y - _note_fall_distance + eased * _note_fall_distance
	var after_distance := maxf(_cached_viewport_height - _judge_line_y + half_height, 1.0)
	var after_time_ms := maxf(after_distance * _after_speed_px_per_ms_inv, 1.0)
	var after_progress := clampf((render_time_ms - judge_time_ms) / after_time_ms, 0.0, 1.0)
	scaled = after_progress * float(lut_m1)
	idx = int(scaled)
	var eased_after: float
	if idx >= lut_m1:
		eased_after = _curve_lut_after[lut_m1]
	else:
		eased_after = _curve_lut_after[idx] + (_curve_lut_after[idx + 1] - _curve_lut_after[idx]) * (scaled - float(idx))
	return _judge_line_y + eased_after * after_distance

var _auto_hold_idx: int = 0
## AUTO 模式自动判定：
## - 点块/长条：按自然类型计分；
## - 滑块：完美滑块判定(only_perfect_slides)开启时按滑动触发（Slide，进入滑块衰减链）计分；
##   关闭时与手动点击滑块一致，按点块(Block)计分（固定倍率并重置滑块衰减链）。
## 传入 _synced_current_time 作为 input_time_ms：跳过 _get_realtime_position_ms 实时查询，
## 与 _update_block_note_fall 触发本函数的判定时钟一致（auto 模式无需音频钟精确同步）
func _auto_click(note_index: int):
	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	if _st_type[note_index] == FlowNote.NoteType.Long:
		_judge_note(note_index, false, _synced_current_time)
		_hold_long_note(_auto_hold_idx + 666, note_index)
		_auto_hold_idx += 1
	elif _st_type[note_index] == FlowNote.NoteType.Slide and not only_perfect_slides:
		_judge_note(note_index, false, _synced_current_time, FlowNote.NoteType.Block)
	else:
		_judge_note(note_index, false, _synced_current_time)

# 因为在for循环遍历时erase会导致漏元素，所以推迟元素的移除
func _delay_free(list, item_to_free):
	if list != null:
		list.erase(item_to_free)

# ========== 颜色分桶维护（桶元素为 seq 索引） ==========

## 把音符索引加入其 (type, color) 对应的颜色桶
func _add_to_bucket(note_index: int) -> void:
	var type_bucket: Dictionary = _note_buckets[_st_type[note_index]]
	var color_key: Color = _rt_color[note_index]
	if not type_bucket.has(color_key):
		type_bucket[color_key] = []
	type_bucket[color_key].append(note_index)
	_active_note_count += 1

## 把音符索引按 _st_start 升序插入该类型的绘制顺序数组（先出现 = 更靠下 = 位于数组更前）。
## drawer 逆序遍历绘制，因此先出现的最后画、盖在后出现的上方。
## 序列几乎总是按时间有序，插入点基本就是末尾，从尾部向前线性查找即可（摊销 O(1)）。
func _add_to_draw_order(note_index: int) -> void:
	var order: Array = _draw_order[_st_type[note_index]]
	var start_ms: float = _st_start[note_index]
	var pos: int = order.size()
	while pos > 0 and _st_start[order[pos - 1]] > start_ms:
		pos -= 1
	order.insert(pos, note_index)

## 开局前预热本局判定特效引用的粒子包（填 ParticleMGR 的模板/纹理缓存），
## 避免首次判定 spawn 粒子时同步读盘解码。spark_presets/spark_emitters 已由
## init_flow_area → _reload_spark_config 解析，这里直接取用。
func prewarm_spark_packs_async() -> void:
	var packs: Array = []
	for judge in _JUDGE_TYPES:
		var preset: String = spark_presets.get(judge, "")
		var emitter: String = spark_emitters.get(judge, "")
		if not preset.is_empty():
			packs.append([preset, ServiceHub.particle.ROLE_BASE])
		if not emitter.is_empty():
			packs.append([emitter, ServiceHub.particle.ROLE_EMITTER])
	for i in packs.size():
		if not is_inside_tree():
			return
		ServiceHub.particle.get_layer_template(packs[i][0], packs[i][1])
		if i < packs.size() - 1:
			await get_tree().process_frame

## 换色：从旧颜色桶移除并加入新颜色桶（refresh_note_colors 用）
func _move_note_to_bucket(note_index: int, new_color: Color) -> void:
	var type_key: int = _st_type[note_index]
	var old_color: Color = _rt_color[note_index]
	var old_bucket: Array = _note_buckets[type_key].get(old_color, [])
	old_bucket.erase(note_index)
	_active_note_count -= 1  # 平衡 _add_to_bucket 的 +1（换色净计数不变）
	_rt_color[note_index] = new_color
	_add_to_bucket(note_index)

func set_glow_params(intensity: float, size_val: float) -> void:
	glow_intensity = clampf(intensity, 0.0, 2.0)
	glow_size = clampf(size_val, 1.0, 30.0)
	# 同步到 drawer（Block/Slide 光效由 drawer 管理）
	_note_drawer.set_glow_params(glow_intensity, glow_size)

## 设置发光范围模式：0 中心点，1 上色区域（core 轮廓），2 整个音符（整体外圈）
func set_glow_mode(mode: int) -> void:
	glow_mode = clampi(mode, 0, 2)
	_note_drawer.set_glow_mode(glow_mode)

## 设置光效绘制层级：0 音符下，1 音符上；只调整 GlowLayer 在 FlowArea 中的树序
func set_glow_layer(layer: int) -> void:
	glow_layer_mode = 1 if layer == 1 else 0
	var glow := get_node_or_null("%GlowLayer") as Node
	if glow == null:
		return
	var after_node: Node = _note_drawer if glow_layer_mode == 1 else get_node_or_null("%LaneEffect")
	if after_node == null or after_node.get_parent() != glow.get_parent():
		return
	var parent := glow.get_parent()
	var target: int = after_node.get_index() + 1
	if glow.get_index() < target:
		target -= 1
	parent.move_child(glow, target)

func _init_note_pool() -> void:
	# 初始化 NoteBatchDrawer（PlayView.tscn 场景节点，此处仅同步运行状态）
	_note_drawer.set_note_width(note_visual_width)
	_note_drawer.set_glow_enabled(_is_glow_enabled)
	_note_drawer.set_glow_params(glow_intensity, glow_size)
	_note_drawer.set_glow_mode(glow_mode)
	set_glow_layer(glow_layer_mode)
	_note_drawer.set_cull_margins(_note_cull_margin_top, _note_cull_margin_bottom)
	_note_drawer.set_viewport_height(get_viewport().get_visible_rect().size.y)

func _remove_note(note_index: int) -> void:
	if _rt_flags[note_index] & F_REMOVED:
		return
	_rt_flags[note_index] |= F_REMOVED
	# 分桶模型：drawer 遍历的就是 _note_buckets（同引用），此处只触发重绘立即清除画面；按 F_REMOVED 跳过绘制
	_note_drawer.request_redraw()
	_active_note_count -= 1  # F_REMOVED 守卫后重复调用不会二次递减（幂等）
	# 从颜色桶/轨道索引的移除推迟到帧末执行（见 _sweep_removed_from_buckets）
	_needs_bucket_sweep = true

	# 若是被按住的长条音符，清理触摸点
	if _rt_flags[note_index] & F_HELD and _rt_held_by[note_index] in active_holds:
		call_deferred("_delay_free", active_holds, _rt_held_by[note_index])

## 帧末清理已移除音符：原地双指针压缩，保持原有相对顺序且不分配新数组
func _compact_alive(arr: Array) -> void:
	var write: int = 0
	for read in range(arr.size()):
		var idx: int = arr[read]
		if _rt_flags[idx] & F_REMOVED == 0:
			arr[write] = idx
			write += 1
	if write < arr.size():
		arr.resize(write)

func _sweep_removed_from_buckets() -> void:
	for type_key in _TYPE_ORDER:
		for color_key in _note_buckets[type_key].keys():
			_compact_alive(_note_buckets[type_key][color_key])
		# 绘制顺序数组同步清理（保持 _st_start 升序，仅剔除已移除项）
		_compact_alive(_draw_order[type_key])
	# 轨道索引同步剔除：此前只有 spawn 时加入、从不移除，已判/漏掉的音符永久留在索引里
	for lane in _notes_by_lane.keys():
		_compact_alive(_notes_by_lane[lane])
	_needs_bucket_sweep = false

# ========== 轨道索引维护（用于加速音符判定） ==========
func _add_note_to_lane_index(note_index: int) -> void:
	var lane: int = _st_lane[note_index]
	if not _notes_by_lane.has(lane):
		_notes_by_lane[lane] = []
	_notes_by_lane[lane].append(note_index)

# 移除统一走 _sweep_removed_from_buckets（帧末按 F_REMOVED 重建），
# 不在判定热路径里 erase：那会在遍历 _notes_by_lane 的过程中改数组。

func _clear_lane_index() -> void:
	_notes_by_lane.clear()

## 根据触摸X坐标估算轨道索引
## 必须与音符实际落位（LaneEffect 的 lane_step / start_center_x）用同一套几何：
## 音符中心并不从 lane_padding 起步，而是从 pad + 光柱半宽起步
func _estimate_lane_from_x(x: float) -> int:
	var lc = parent_node.get_lane_count()
	if lc <= 1:
		return 0
	var lane = 0
	var best_dist := INF
	for i in range(lc):
		var d: float = absf(_note_center_x_for_lane(i) - x)
		if d < best_dist:
			best_dist = d
			lane = i
	return lane

func _gui_input(event: InputEvent) -> void:
	if parent_node.is_pause or _limit_fail_active:
		accept_event()
		return

	var event_time_ms := _get_realtime_position_ms()
	if event is InputEventScreenTouch:
		if event.pressed:
			# 手指按下
			touch_positions[event.index] = event.position
			_handle_press(event.index, event.position, event_time_ms)
		else:
			# 手指松开
			if event.index in touch_positions:
				touch_positions.erase(event.index)
				_handle_release(event.index, event_time_ms)
			elif event.index >= 0:
				# 诊断：收到释放事件但无对应按下记录（可能是极快轻触导致按下事件被丢弃）
				push_warning("[FlowArea] Orphan touch release: index=%d, no corresponding press found" % event.index)
	
	# 处理触摸拖动
	elif event is InputEventScreenDrag:
		touch_positions[event.index] = event.position
		_handle_touch_drag(event.index, event.position)

	# 拖动时跟踪轨道切换，触发滑键滑动判定（rule 3 滑入 / rule 4 滑出）
	if event is InputEventScreenDrag and event.index in touch_positions:
		_handle_slide_drag(event.index, touch_positions[event.index], event_time_ms)

func _input(event: InputEvent) -> void:
	if UiStatMGR.current_state != UiStatMGR.UIState.PLAY_VIEW:
		return
	# 摇杆轴是持续量：先按阈值化成「按下/抬起」两个状态，再走与按键相同的判定
	if event is InputEventJoypadMotion:
		_handle_joy_axis(event as InputEventJoypadMotion)
		return
	if not (event is InputEventKey or event is InputEventMIDI
			or event is InputEventMouseButton or event is InputEventJoypadButton):
		return
	# 有 GUI 控件持有键盘焦点时（HUD 编辑器的数值/文本输入框）不抢按键：
	# 这里无条件 accept_event() 会让输入框一个字符都收不到。
	# 正常打歌时焦点恒为 null（焦点路由在 PLAY_VIEW 不接管），行为不变。
	if get_viewport().gui_get_focus_owner() != null:
		return

	# Esc 不作为键位（录入时已在黑名单里），只负责呼出/收起菜单
	if event is InputEventKey:
		var key_event := event as InputEventKey
		if key_event.pressed and not key_event.is_echo() and key_event.keycode == KEY_ESCAPE:
			accept_event()
			parent_node.show_or_hide_menu()
			return

	# 键盘连发（长按重复）不是新的按下，忽略
	if event is InputEventKey and (event as InputEventKey).is_echo():
		return

	var token := ConfigParser.binding_token_from_event(event)
	# 未绑定的输入不吞事件，留给界面与其它系统
	if token == ConfigParser.BINDING_NONE or not parent_node.lane_by_token.has(token):
		return
	# 暂停时把输入让给界面（手柄 A、鼠标键还要能操作菜单），同时不参与判定
	if parent_node.is_pause:
		return
	if _limit_fail_active:
		accept_event()
		return

	accept_event()
	var lane: int = parent_node.lane_by_token[token]
	# 键盘键、MIDI 音符、鼠标键、手柄按钮共用同一条按下/抬起通道
	if ConfigParser.binding_event_pressed(event):
		_press_lane(token, lane)
	else:
		_release_lane(token, lane)


## 摇杆轴转成键位：正负两个方向各算一个键位，越过阈值算按下、回落到阈值内算抬起
## 只有绑定了对应方向的轴才会被处理，其它轴直接忽略
func _handle_joy_axis(event: InputEventJoypadMotion) -> void:
	if get_viewport().gui_get_focus_owner() != null:
		return
	var token_pos := ConfigParser.make_joy_axis_token(event.axis, true)
	var token_neg := ConfigParser.make_joy_axis_token(event.axis, false)
	if parent_node.lane_by_token.has(token_pos):
		_sync_axis_state(token_pos, event.axis_value >= ConfigParser.JOY_AXIS_THRESHOLD)
	if parent_node.lane_by_token.has(token_neg):
		_sync_axis_state(token_neg, event.axis_value <= -ConfigParser.JOY_AXIS_THRESHOLD)


## 轴方向的边沿检测：只有真正跨过阈值才产生一次按下/抬起，避免逐帧重复判定
func _sync_axis_state(token: int, pressed_now: bool) -> void:
	if bool(_axis_pressed.get(token, false)) == pressed_now:
		return
	_axis_pressed[token] = pressed_now
	if parent_node.is_pause or _limit_fail_active:
		return
	var lane: int = int(parent_node.lane_by_token.get(token, -1))
	if lane < 0:
		return
	if pressed_now:
		_press_lane(token, lane)
	else:
		_release_lane(token, lane)


## 按下某个轨道（键盘 / MIDI / 鼠标 / 手柄共用）
## token 只作为按下身份（长条按住、释放配对），与输入来源无关
func _press_lane(token: int, lane: int) -> void:
	pressed_keys[token] = lane
	var event_time_ms := _get_realtime_position_ms()
	# 使用统一的判定函数，支持所有音符类型
	var bn := judge_note_at_lane(lane, lane, event_time_ms)
	if bn >= 0:
		if _st_type[bn] == FlowNote.NoteType.Long:
			_hold_long_note(token, bn)
	else:
		%LaneEffect.light_lane(lane)


## 抬起某个轨道（键盘 / MIDI / 鼠标 / 手柄共用）
func _release_lane(token: int, lane: int) -> void:
	pressed_keys.erase(token)
	_handle_release(token, _get_realtime_position_ms(), lane)

# ========== 触摸/键盘判定 ==========

## 处理触摸按下（平行数组版：候选为 seq 索引数组，判定结果写 _rt_*）
func _handle_press(touch_id: int, pos: Vector2, input_time_ms: float = -1.0) -> void:
	var judge_time_ms := input_time_ms
	if judge_time_ms < 0.0:
		judge_time_ms = _get_realtime_position_ms()

	# 去重逻辑：部分 Android 设备单次触摸会同时发送鼠标+触摸双事件
	var should_dedup := false
	if touch_id == -1:
		should_dedup = abs(judge_time_ms - _last_press_time_ms) <= _PRESS_DEDUP_MS and pos.distance_to(_last_press_pos) <= _PRESS_DEDUP_DISTANCE
	else:
		should_dedup = _last_press_was_mouse and abs(judge_time_ms - _last_press_time_ms) <= _PRESS_DEDUP_MS and pos.distance_to(_last_press_pos) <= _PRESS_DEDUP_DISTANCE
	_last_press_was_mouse = touch_id == -1
	_last_press_time_ms = judge_time_ms
	_last_press_pos = pos
	if should_dedup:
		return

	# 新建手势状态（记录按下/当前覆盖轨道集合，供拖动 rule 3/4 差集检测与抬手门控）
	var g: Dictionary = {
		"press_pos": pos,
		"press_time_ms": judge_time_ms,
		"last_pos": pos,
		"last_time_ms": judge_time_ms,
		"lanes": _finger_lanes(pos.x),
	}
	_gestures[touch_id] = g

	# 候选轨道必须覆盖整个水平判定宽度：轨道较多时间距远小于音符宽度，点击音符边缘
	# 估算出的轨道可能与音符所在轨道相差多轨，只取估算轨道附近的固定范围会让目标音符不参与候选
	var half_judge := note_judge_width * 0.5
	var lane_lo := _estimate_lane_from_x(pos.x - half_judge)
	var lane_hi := _estimate_lane_from_x(pos.x + half_judge)
	if lane_lo > lane_hi:
		var tmp := lane_lo
		lane_lo = lane_hi
		lane_hi = tmp
	var candidate_notes: Array = []
	for lane in range(lane_lo, lane_hi + 1):
		for i in _notes_by_lane.get(lane, []):
			var f: int = _rt_flags[i]
			if (f & (F_JUDGED | F_REMOVED | F_HELD)) == 0 and _rt_claimed[i] < 0:
				candidate_notes.append(i)
	if candidate_notes.is_empty():
		return

	var note_index := note_judger.find_best_note_index(pos, candidate_notes, note_judge_width, judge_mode)
	if note_index < 0:
		return

	# 完美滑块模式：点击滑块不按点块判——仅当处于完美窗口内才以滑块(Perfect)计分，
	# 否则跳过本次点击（不判定其他音符）
	if only_perfect_slides and _st_type[note_index] == FlowNote.NoteType.Slide:
		if abs(_st_start[note_index] - judge_time_ms) > float(judge_windows["perfect"]):
			return
		if parent_node.play_mode:
			_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
		_judge_note(note_index, true, judge_time_ms, -1, "Perfect")
		return

	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	if _st_type[note_index] == FlowNote.NoteType.Slide:
		# 点击滑块按点块(Block)计分（固定倍率并重置滑块衰减链）
		_judge_note(note_index, true, judge_time_ms, FlowNote.NoteType.Block)
	else:
		_judge_note(note_index, true, judge_time_ms)
	if _st_type[note_index] == FlowNote.NoteType.Long:
		_hold_long_note(touch_id, note_index, pos.x)
	# 本次点击已触发限制失败：不再继续判定列内其它滑键
	if _limit_fail_active:
		return
	# 同时视为滑入轨道（rule 3）：接住列内其余已过线仍在 great 窗口的滑键
	# 完美滑块模式下滑键仅按滑动判定，点击不接
	if not only_perfect_slides:
		for lane in g["lanes"]:
			_judge_slides_entering_lane(lane, pos, judge_time_ms)

## 处理触摸松开 释放长条音符
func _handle_release(touch_id: int, input_time_ms: float = -1.0, released_lane: int = -1) -> void:
	var judge_time_ms := input_time_ms if input_time_ms >= 0.0 else _get_realtime_position_ms()

	# rule 4（抬手 = 滑出轨道）：判定当前轨道「未过线但在 perfect 窗口内」的滑键。
	# 键盘抬手（released_lane >= 0）不参与：键盘点击滑键已即时判定，无触摸滑动逻辑
	if released_lane < 0 and check_slide_when_finger_up:
		_judge_slides_on_lift(touch_id, judge_time_ms)
	_clear_gesture(touch_id)

	if touch_id not in active_holds:
		return

	var note_index: int = active_holds[touch_id]
	_rt_flags[note_index] &= ~F_HELD

	# 长条双判定：中途松开按距结束的提前量判尾——不超过 Good 窗口视为接住尾部，
	# 按偏差落入 Perfect/Great/Good；超出 Good 窗口才计 Miss（计入评分与 combo，断开即断 combo）。
	# 尾部已完成的同帧竞态（渲染钟已到结束时刻但 _process 尚未派发 Perfect）不补 Miss，
	# 交给 active_holds 完成路径；按住的时长不足一个画面帧时也不会误判
	var long_end_time = _st_start[note_index] + max(0.0, _st_dur[note_index])
	if not (_rt_flags[note_index] & F_TAIL_JUDGED) and _render_time_ms < long_end_time:
		var remaining_ms: float = long_end_time - judge_time_ms
		if remaining_ms <= float(judge_windows["good"]):
			var tail_result: String = "Good"
			if remaining_ms <= float(judge_windows["perfect"]):
				tail_result = "Perfect"
			elif remaining_ms <= float(judge_windows["great"]):
				tail_result = "Great"
			_judge_long_tail(note_index, tail_result, absf(remaining_ms) / 1000.0, remaining_ms / 1000.0)
		else:
			_judge_long_tail(note_index, "Miss")
			# 演奏模式：按压中断立即 NoteOff——否则合成器里的原音符会一直响到
			# （可能被压缩/缩放的）结束时刻，听感上"手已松开声音还在继续"
			if parent_node.play_mode:
				_manual_off_scheduler.trigger_off_now(note_index)

	# 移除音符
	_remove_note(note_index)
	active_holds.erase(touch_id)

# 处理触摸拖动
func _handle_touch_drag(touch_id: int, pos: Vector2) -> void:
	if touch_id not in active_holds:
		return

	var note_index: int = active_holds[touch_id]
	if not (_rt_flags[note_index] & F_HELD) or _rt_held_by[note_index] != touch_id:
		return

	if is_nan(_rt_hold_press_x[note_index]):
		return  # 非触摸来源（键盘/自动模式）不跟踪手势

	# 批量绘制版：平移 cached_x（相对 spawn 基准偏移），drawer 在 _draw 中读取
	_rt_x[note_index] = _rt_x_base[note_index] + (pos.x - _rt_hold_press_x[note_index])
	_rt_cx[note_index] = _rt_x[note_index] + note_visual_width * 0.5
	_note_drawer.request_redraw()

# 按住长条音符
# 注意：调用方负责在调用此函数之前已通过 _judge_note() 完成判定
func _hold_long_note(touch_id: int, note_index: int, press_x: float = NAN) -> void:
	# 限制失败演出期间不再接管长条按住
	if _limit_fail_active:
		return
	# 兜底：长条进入按住态后不应再走未判定 Miss 分支
	_rt_flags[note_index] |= F_JUDGED
	_rt_flags[note_index] |= F_HELD
	_rt_held_by[note_index] = touch_id
	_rt_hold_press_x[note_index] = press_x  # NAN 表示非触摸来源（键盘/自动模式），_handle_touch_drag 将跳过
	# 为新长条分配唯一实例 ID（用于 ScoreCalculator 独立衰减链）
	if _rt_long_id[note_index] < 0:
		_rt_long_id[note_index] = _alloc_long_id()
	active_holds[touch_id] = note_index

# ========== 滑键滑动判定（事件驱动模型 rule 2/3/4） ==========

## 结束触点手势（抬起时调用）
func _clear_gesture(touch_id: int) -> void:
	_gestures.erase(touch_id)

## 以 Slide 类型判定一个滑键（进入滑块衰减链）
## 滑动事件（rule 2/3/4）与 rule 1 点按的「视为滑入」均走此入口
func _judge_slide_as_slide(note_index: int, judge_time_ms: float) -> void:
	if _rt_flags[note_index] & (F_JUDGED | F_REMOVED | F_HELD):
		return
	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	_judge_note(note_index, false, judge_time_ms)

## 滑键是否可被滑动判定：Slide 类型 + 未判/未移除/未按住 + 手指在判定列内（半宽 = note_judge_width/2）
func _is_slide_catchable(note_index: int, pos: Vector2) -> bool:
	if _st_type[note_index] != FlowNote.NoteType.Slide:
		return false
	if _rt_flags[note_index] & (F_JUDGED | F_REMOVED | F_HELD):
		return false
	if abs(pos.x - _rt_cx[note_index]) > note_judge_width * 0.5:
		return false
	return true

## rule 3 滑入：判定该轨道已过线但仍在 great 窗口内的滑键（仅本轨道，不扫相邻轨）
func _judge_slides_entering_lane(lane: int, pos: Vector2, judge_time_ms: float) -> void:
	var great := float(judge_windows["great"])
	for note_index in _notes_by_lane.get(lane, []):
		if not _is_slide_catchable(note_index, pos):
			continue
		if judge_time_ms < _st_start[note_index] or judge_time_ms > _st_start[note_index] + great:
			continue
		_judge_slide_as_slide(note_index, judge_time_ms)

## rule 4 滑出/抬手：判定该轨道未过线但在 perfect 窗口内的滑键（仅本轨道，不扫相邻轨）
func _judge_slides_exiting_lane(lane: int, pos: Vector2, judge_time_ms: float) -> void:
	var perfect := float(judge_windows["perfect"])
	for note_index in _notes_by_lane.get(lane, []):
		if not _is_slide_catchable(note_index, pos):
			continue
		if judge_time_ms >= _st_start[note_index] or judge_time_ms < _st_start[note_index] - perfect:
			continue
		_judge_slide_as_slide(note_index, judge_time_ms)

## 手指拖动：覆盖轨道集合差集触发 rule 3/4（新进入=滑入，退出=滑出）
func _handle_slide_drag(touch_id: int, pos: Vector2, input_time_ms: float = -1.0) -> void:
	if not _gestures.has(touch_id):
		return
	var judge_time_ms := input_time_ms
	if judge_time_ms < 0.0:
		judge_time_ms = _get_realtime_position_ms()
	var g: Dictionary = _gestures[touch_id]
	# 覆盖集合变化前的旧位置（手指仍在旧轨道内），rule 4 用它判断手指是否在该滑键列内
	var prev_pos: Vector2 = g["last_pos"]
	g["last_pos"] = pos
	g["last_time_ms"] = judge_time_ms

	var new_lanes: Array = _finger_lanes(pos.x)
	var old_lanes: Array = g["lanes"]
	if new_lanes == old_lanes:
		return
	for lane in new_lanes:
		if not lane in old_lanes:
			_judge_slides_entering_lane(lane, pos, judge_time_ms)
	for lane in old_lanes:
		if not lane in new_lanes:
			_judge_slides_exiting_lane(lane, prev_pos, judge_time_ms)
	g["lanes"] = new_lanes

## 手指当前覆盖的轨道集合：轨道宽度 = 音符判定宽度（默认即音符宽度），窄轨下可同时覆盖多轨
func _finger_lanes(x: float) -> Array:
	var lc: int = parent_node.get_lane_count()
	if lc <= 1:
		return [0]
	var half_judge := note_judge_width * 0.5
	var lanes: Array = []
	for lane in range(lc):
		if abs(_note_center_x_for_lane(lane) - x) <= half_judge:
			lanes.append(lane)
	return lanes

## 轨道 lane 内音符的统一中心 X（与 cached_center_x 公式一致；音符始终以轨道中心为基准居中）
func _note_center_x_for_lane(lane: int) -> float:
	return %LaneEffect.get_lane_x(lane) + (%LaneEffect.get_lane_width() - note_visual_width) / 2.0 + note_visual_width * 0.5

## 滑键到达判定线的瞬间回调（rule 2 hold-catch）：手指/键盘键覆盖其轨道即接住
## 返回是否被判定。由 _update_block_note_fall 过线分支调用，每音符仅触发一次
func _check_slide_stat(note_index: int) -> bool:
	# 键盘：对应轨道有按键被按住 → 过线接住
	for keycode in pressed_keys:
		if pressed_keys[keycode] == _st_lane[note_index]:
			if parent_node.play_mode:
				_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
			if only_perfect_slides:
				_judge_note(note_index, false, _st_start[note_index], -1, "Perfect")
			else:
				_judge_note(note_index)
			return true

	# 触摸 hold-catch（rule 2）：手指覆盖音符所在轨道即接住
	for candidate_touch_id in touch_positions:
		if not _gestures.has(candidate_touch_id):
			continue
		if not _st_lane[note_index] in _finger_lanes(touch_positions[candidate_touch_id].x):
			continue
		_judge_slide_as_slide(note_index, _synced_current_time)
		return true
	return false

## 抬手判定：判定当前所在轨道「未过线但在 perfect 窗口内」的滑键（含原地抬手）
## 由「抬手时判定滑块」设置控制的入口（_handle_release 中调用）
func _judge_slides_on_lift(touch_id: int, input_time_ms: float = -1.0) -> void:
	if not _gestures.has(touch_id):
		return
	var g: Dictionary = _gestures[touch_id]
	var judge_time_ms := input_time_ms
	if judge_time_ms < 0.0:
		judge_time_ms = _get_realtime_position_ms()
	# 抬手即判定所在轨道未过线但在完美窗口内的滑键（含原地抬手）
	for lane in _finger_lanes(g["last_pos"].x):
		_judge_slides_exiting_lane(lane, g["last_pos"], judge_time_ms)

## 键盘模式专用：在指定轨道范围内查找最合适的音符并完成判定
## 触摸模式请使用 _handle_press()（通过 NoteJudger 实现）
## 键盘没有点击坐标，判定方式按 judge_mode 解释：
##   最临近           → 选离判定线最近的音符（等效于"以判定线为点击点"）
##   最佳时机(先现先判) → 选最靠近底部（note_y 最大）的音符
## 返回判定的 seq 索引（-1=未判定）
func judge_note_at_lane(lane_l: int, lane_r: int, input_time_ms: float = -1.0) -> int:
	var best_note: int = -1
	var best_score: float = INF

	# 使用轨道索引加速：只遍历目标轨道范围内的音符
	var candidate_notes: Array = []
	for lane in range(lane_l, lane_r + 1):
		if _notes_by_lane.has(lane):
			candidate_notes.append_array(_notes_by_lane[lane])

	for i in candidate_notes:
		if _rt_flags[i] & (F_HELD | F_JUDGED | F_REMOVED | F_CAN_JUDGE):
			continue

		# 代表 Y 坐标：Long 与 Block/Slide 统一用 _rt_cy
		var note_y: float = _rt_cy[i]

		var score: float
		if judge_mode == NoteJudger.JudgeMode.NEAREST:
			# 最临近：无点击位置，以判定线 Y 为参考选最近音符
			score = abs(_judge_line_y - note_y)
		else:
			# 先现先判：选最靠近底部（note_y 最大）的音符
			score = -note_y
		if score < best_score:
			best_score = score
			best_note = i

	if best_note >= 0:
		if parent_node.play_mode:
			_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, best_note)
		# 完美滑块模式：点击滑块不按点块判——仅处于完美窗口内以滑块(Perfect)计分，否则跳过本次点击
		if only_perfect_slides and _st_type[best_note] == FlowNote.NoteType.Slide:
			var eff_time := input_time_ms if input_time_ms >= 0.0 else _get_realtime_position_ms()
			if abs(_st_start[best_note] - eff_time) > float(judge_windows["perfect"]):
				return -1
			_judge_note(best_note, true, input_time_ms, -1, "Perfect")
		elif _st_type[best_note] == FlowNote.NoteType.Slide:
			# 键盘点击滑块按点块(Block)计分（重置滑块衰减链）；与滑过接住（Slide 计分）路径互斥
			_judge_note(best_note, true, input_time_ms, FlowNote.NoteType.Block)
		else:
			_judge_note(best_note, true, input_time_ms)
	return best_note

# 判定震动：Android 的 vibrator.vibrate 是同步 binder 调用（本机实测 ~5ms/次），
# 一波和弦按下 3~4 根手指就在同一帧叠出十几毫秒，顶爆一帧。
# 两条对策：
#   ① 投递全部交给工作线程（见 _vib_worker）—— 渲染线程只付 mutex+semaphore；
#   ② 插件优先（Java 侧 runOnUiThread），插件缺失时兜底 Input.vibrate_handheld。
# 合并窗口只用于"同一帧多指只震一次"（两帧 = 30ms），不做手感层面的话题。
const _VIBRATE_COALESCE_MS := 30
var _android_bridge: Object = null
var _android_bridge_resolved := false
var _last_vibrate_ms: int = -1000000
## 震动投递线程：渲染线程只入队，Java 插件调用与兜底 vibrate_handheld 都在这里跑
var _vib_thread: Thread = null
var _vib_sem := Semaphore.new()
var _vib_mutex := Mutex.new()
var _vib_pending: Array[int] = []
var _vib_stop := false
## 队列上限：工作线程追不上时宁可丢一次震动，也不要堆积延迟反馈
const _VIB_QUEUE_MAX := 2

func _trigger_touch_vibration() -> void:
	if ServiceHub.config.get_int("vibrate_on_touch") != 1:
		return
	var now := Time.get_ticks_msec()
	if now - _last_vibrate_ms < _VIBRATE_COALESCE_MS:
		return
	_last_vibrate_ms = now
	var duration_ms: int = max(1, ServiceHub.config.get_int("vibration_duration"))

	_get_android_bridge()
	if _android_bridge == null:
		if not (OS.has_feature("mobile") or OS.has_feature("android") or OS.has_feature("ios")):
			return
		if not Input.has_method("vibrate_handheld"):
			return
	_ensure_vib_thread()
	_vib_mutex.lock()
	if _vib_pending.size() < _VIB_QUEUE_MAX:
		_vib_pending.append(duration_ms)
	_vib_mutex.unlock()
	_vib_sem.post()

## 插件由引擎在启动早期注册：拿到之前每次重试，拿到之后缓存
func _get_android_bridge() -> Object:
	if _android_bridge_resolved:
		return _android_bridge
	if not Engine.has_singleton("AndroidBridge"):
		return null
	_android_bridge = Engine.get_singleton("AndroidBridge")
	_android_bridge_resolved = true
	return _android_bridge

func _ensure_vib_thread() -> void:
	if _vib_thread != null:
		return
	_vib_stop = false
	_vib_thread = Thread.new()
	if _vib_thread.start(_vib_worker) != OK:
		push_error("[FlowArea] vibration worker thread failed to start; falling back to sync vibrate")
		_vib_thread = null

## 工作线程：只做震动投递，不碰任何 SceneTree 状态。
## 【为什么插件调用也搬到这里】Java 插件对象的方法调用走 JNI 反射分发，实测单次 1~2ms
## （对象本身的 has_method 更是 2~4ms）。判定帧里付这 1~2ms 不值得，
## 这里让渲染线程只付"mutex + semaphore"（微秒级）。Godot 的 Java 封装层在非主线程调用时
## 会自动 AttachCurrentThread，方法内部又只是 runOnUiThread 投递，跨线程安全。
func _vib_worker() -> void:
	while true:
		_vib_sem.wait()
		_vib_mutex.lock()
		if _vib_stop:
			_vib_mutex.unlock()
			return
		var duration_ms := 0
		if not _vib_pending.is_empty():
			duration_ms = _vib_pending.pop_front()
		_vib_mutex.unlock()
		if duration_ms <= 0:
			continue
		if _android_bridge != null:
			_android_bridge.vibrate_async(duration_ms, 0.5)
		else:
			Input.vibrate_handheld(duration_ms, 0.5)

func _stop_vib_thread() -> void:
	if _vib_thread == null:
		return
	_vib_mutex.lock()
	_vib_stop = true
	_vib_pending.clear()
	_vib_mutex.unlock()
	_vib_sem.post()
	_vib_thread.wait_to_finish()
	_vib_thread = null

func _generate_particle(type: String, pos: Vector2) -> void:
	# 取基础/散射粒子包键（_reload_spark_config 已按名字解析好，空=该层关闭，此处防御性校验）
	var base_key: String = spark_presets.get(type, "")
	var emitter_key: String = spark_emitters.get(type, "")
	if base_key.is_empty() and emitter_key.is_empty():
		return
	_particle_drawer.spawn(base_key, emitter_key, pos,
		spark_scalings.get(type, 1.0), spark_alphas.get(type, 1.0), spark_emitter_scales.get(type, 1.5))

## 读取全部判定特效配置（基础粒子/散射粒子 preset + 整体缩放/不透明度/发射器缩放）
## 供 init_flow_area 初始化与 config_changed 热更新共用
func _reload_spark_config() -> void:
	for judge in _JUDGE_TYPES:
		var jl_str := judge.to_lower()
		spark_presets[judge] = ServiceHub.particle.get_particle_pack_by_name(
			ServiceHub.config.get_string(jl_str + "_spark_preset", ""))
		spark_emitters[judge] = ServiceHub.particle.get_particle_pack_by_name(
			ServiceHub.config.get_string(jl_str + "_spark_emitter", ""))
		# 配置存百分比，预换算为倍率/不透明度（0-1），spawn 热路径直接取用免除法
		spark_scalings[judge] = ServiceHub.config.get_float(jl_str + "_spark_scaling", 100) / 100.0
		spark_alphas[judge] = ServiceHub.config.get_float(jl_str + "_spark_alpha", 100) / 100.0
		spark_emitter_scales[judge] = ServiceHub.config.get_float(jl_str + "_spark_emitter_scaling", 150) / 100.0

## 核心判定入口（平行数组版）：note_index 为 seq 索引
func _judge_note(note_index: int, trigger_vibration: bool = false, input_time_ms: float = -1.0,
		block_type_override: int = -1, result_override: String = ""):
	# 限制失败演出期间不再接受新判定（同帧后续判定也不处理）
	if _limit_fail_active:
		return
	# 防止重复判定：如果该 note 已被判定过，直接返回
	if _rt_flags[note_index] & F_JUDGED:
		return

	# input_time_ms 来自 _get_realtime_position_ms() 或 note.start_time（与 current_time 同坐标系）
	var judge_time_ms := input_time_ms if input_time_ms >= 0.0 else _get_realtime_position_ms()
	var time_diff = _st_start[note_index] - judge_time_ms  # 毫秒，优先使用事件时刻的实时播放位置
	var abs_diff = abs(time_diff)
	var result: String = result_override

	if result.is_empty():
		var jw := judge_windows
		var perfect_thr := float(jw["perfect"])
		if abs_diff <= perfect_thr:
			result = "Perfect"
		elif abs_diff <= float(jw["great"]):
			result = "Great"
		elif abs_diff <= float(jw["good"]):
			result = "Good"
		else:
			result = "Bad"

	# 转换为秒，传递给 ScoreCalculator 所需的数据
	var timing_sec: float = abs_diff / 1000.0
	var signed_offset_sec: float = time_diff / 1000.0
	# NoteType 与 BlockType 已统一同名同值；点击滑块时 override 为 Block（按点块计分）
	var block_type: int = block_type_override if block_type_override >= 0 else _st_type[note_index]

	# 标记该 note 已被判定，防止重复
	_rt_flags[note_index] |= F_JUDGED
	var hit_pos := Vector2(_rt_cx[note_index], _rt_cy[note_index])

	# 游玩限制：命中后闪烁失败音符所在轨道（音符本身按正常流程回收）
	if _should_limit_fail(result):
		_begin_limit_fail(note_index)

	note_judged.emit(result, "%s%.1f ms" % ["+" if time_diff>=0 else "", time_diff],
		block_type, timing_sec, signed_offset_sec, _rt_long_id[note_index])
	if trigger_vibration:
		_trigger_touch_vibration()
	if _st_type[note_index] != FlowNote.NoteType.Long:
		_remove_note(note_index)

	# 特效（轨道光束颜色与音符一致：交替轨道颜色开启时按轨道色点亮）
	%LaneEffect.light_lane(_st_lane[note_index], _rt_color[note_index])

	var preset = spark_presets.get(result, "")
	var emitter = spark_emitters.get(result, "")
	if (not preset.is_empty() or not emitter.is_empty()) and _st_type[note_index] != FlowNote.NoteType.Long and hit_pos != Vector2.ZERO:
		_generate_particle(result, hit_pos)

## 长条尾部判定（双判定模型的第二次判定）：
## 持续按完整个长条 = Perfect；临近结束提前松手且距结束不超过 Good 窗口时按偏差判定；
## 超出该窗口的中途断开 / 从未击打而落出屏幕 = Miss。
## 与首判同级计入评分、combo 与准度（is_long_sustain=false，不走 long_holding 的只加分路径）；
## block_type 恒为 Long，long_instance_id 让 ScoreCalculator 走该长条的衰减链（首判之后的下一次）。
## timing_sec: 偏差绝对值（秒），缺省按 Miss=1.0 / 其他=0.0
## signed_offset_sec: 带符号偏差（秒，>0 = Early），用于 Early/Late 统计与偏移显示
## 同一长条仅判定一次（F_TAIL_JUDGED 守卫），调用方负责随后的移除/清场。
func _judge_long_tail(note_index: int, result: String, timing_sec: float = -1.0,
		signed_offset_sec: float = 0.0) -> void:
	if _rt_flags[note_index] & F_TAIL_JUDGED:
		return
	_rt_flags[note_index] |= F_TAIL_JUDGED
	if timing_sec < 0.0:
		timing_sec = 1.0 if result == "Miss" else 0.0
	var offset := ""
	if result != "Miss" and signed_offset_sec != 0.0:
		offset = "%s%.1f ms" % ["+" if signed_offset_sec > 0.0 else "", signed_offset_sec * 1000.0]
	note_judged.emit(result, offset, FlowNote.NoteType.Long, timing_sec, signed_offset_sec, _rt_long_id[note_index])
	if _should_limit_fail(result):
		_begin_limit_fail(note_index)

var _is_pause: bool = false
var _cached_viewport_height: float = 0.0

func _notification(what: int) -> void:
	# 视口尺寸变化时更新缓存（全屏锚定，size == 视口大小），_process 不再每帧查询
	if what == NOTIFICATION_RESIZED:
		_cached_viewport_height = size.y
		# 这里不能读 @onready 的 _note_drawer：RESIZED 在 enter_tree 阶段就会触发，早于 _ready，
		# 那时 @onready 变量还是 null；子节点在实例化时已注册 unique name，按 % 现查即可。
		(%NoteBatchDrawer as NoteBatchDrawer).set_viewport_height(_cached_viewport_height)

func _exit_tree() -> void:
	_stop_vib_thread()

## 【方案C】同步当前播放时间（毫秒）
## 由 PlayView._process() 每帧调用。time_ms = 音频钟（判定用）；render_time_ms = 渲染钟（平滑视觉，可选）
##
## judge_time_ms = 判定入口（触摸/键盘/取消/长条释放）用的那个口径。它**未必等于 time_ms**：
## time_ms 来自 `get_position_ms()`（墙钟锚点 − 设备延迟），而判定入口历史上用
## `get_realtime_position_ms()`（= `get_visual_position_ms()`，再多扣一次校准延迟）。
## 两者在有校准延迟时**本来就不同**，故必须分别传入、不能合并 —— 合并会静默改变判定口径。
## 默认值 -1 表示"与 time_ms 相同"，供 end-of-game 等无判定读取的阶段使用。
func set_current_time(time_ms: float, render_time_ms: float = -1.0, judge_time_ms: float = -1.0) -> void:
	_synced_current_time = time_ms
	_render_time_ms = render_time_ms if render_time_ms >= 0.0 else time_ms
	_judge_time_ms = judge_time_ms if judge_time_ms >= 0.0 else time_ms

## 判定入口的位置读取。
##
## 【为什么用每帧缓存而不是每次现查】本函数被判定路径每帧调用多次（键盘按下/触摸/
## 取消/长条释放/自动判定）。原先每次都实时查一次后端，副作用有二：
##   1. 同一帧内各判定入口拿到**略微不同**的时间（后端位置在帧内仍会推进），
##      与"每帧一次判定时钟"的语义不符；
##   2. C# `get_position_ms()` 内部会递减 `_seekPositionHoldFrames`（seek 后的保持帧），
##      一帧读多次 = 一个保持帧被消耗多次，seek 刚下单时的位置保持会被提前用光。
## 现在每帧由 PlayView 读一次并推进来，本函数只做读取。
func _get_realtime_position_ms() -> float:
	return _judge_time_ms

func _process(delta: float) -> void:
	if not parent_node:
		return

	# 暂停处理（音符下落由 _process 时间驱动，暂停时下方提前 return 即冻结）
	if parent_node.is_pause and not _is_pause:
		_is_pause = true
	elif not parent_node.is_pause and _is_pause:
		_is_pause = false

	if _is_pause:
		return

	# 限制失败演出：接管音符更新（减速下落），不生成也不判定
	if _limit_fail_active:
		_process_limit_fail_animation(delta)
		return

	# 驱动手动音符的 NoteOff（按播放位置触发，暂停时自动停）
	_manual_off_scheduler.process(_synced_current_time)

	# 生成音符（从 _st_* 按 start_time 判断是否进入下落提前量窗口）
	while note_idx < _count and _st_start[note_idx] < parent_node.current_time + note_generation_lead_time:
		_spawn_note(note_idx)
		note_idx += 1

	# 每帧更新所有活跃音符位置
	# Block/Slide/Long 统一写 _rt_* 数组，drawer 在 _draw 中批量绘制
	if _flow_core_ready:
		_update_all_note_positions_cs()
	else:
		# 回退路径：C# 核心未就绪时按类型分桶逐音符计算
		for type_key in _BLOCK_SLIDE_TYPES:
			for color_key in _note_buckets[type_key]:
				for note_index in _note_buckets[type_key][color_key]:
					_update_block_note_fall(note_index, _synced_current_time, _render_time_ms)
		for color_key in _note_buckets[FlowNote.NoteType.Long]:
			for note_index in _note_buckets[FlowNote.NoteType.Long][color_key]:
				# 自动模式
				if auto_mode and not (_rt_flags[note_index] & F_HELD):
					if _synced_current_time + 5 >= _st_start[note_index]:
						_auto_click(note_index)

				_update_long_note_fall(note_index, _synced_current_time, _render_time_ms)

	# 位置已更新，通知 Node2D 批量绘制器重绘
	if has_active_notes():
		_note_drawer.request_redraw()

	# 帧末清理已移除音符（延迟到遍历结束后，避免遍历中 mutate 数组）
	if _needs_bucket_sweep:
		_sweep_removed_from_buckets()

	# 本帧中途触发限制失败：交给演出流程，跳过按住长条的收尾判定
	if _limit_fail_active:
		return

	# 更新长条音符的按住进度和显示
	for touch_id in active_holds.keys():
		var note_index: int = active_holds[touch_id]
		if not (_rt_flags[note_index] & F_HELD):
			continue

		var long_end_time = _st_start[note_index] + max(0.0, _st_dur[note_index])
		# 结束跟随渲染时钟（而非补偿判定钟）：补偿后判定钟在曲终被钳制到不满 delay，
		# 会让长条尾部提前/无法按视觉滑完而残留、回缩。用渲染钟保证"尾巴滑到判定线即收尾"。
		if _render_time_ms >= long_end_time:
			# 长条双判定：持续按完整个长条 = 尾部 Perfect（计入评分与 combo）
			_judge_long_tail(note_index, "Perfect")
			if not spark_presets.get("Perfect", "").is_empty() or not spark_emitters.get("Perfect", "").is_empty():
				_generate_particle("Perfect", Vector2(_rt_cx[note_index], _rt_tail_cy[note_index]))
			_remove_note(note_index)
			active_holds.erase(touch_id)
			continue

		# 加分（长条持续 tick 只加分，不加 combo；combo 仅由首判增加）
		if _rt_cooldown[note_index] > 0.25: # 0.25是触发频率
			_rt_cooldown[note_index] = 0
			long_holding.emit(_rt_long_id[note_index])
		else:
			_rt_cooldown[note_index] += delta
