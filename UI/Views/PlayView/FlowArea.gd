extends Control

class_name FlowArea

const ReplayTouchOverlayScript := preload("res://UI/Views/PlayView/ReplayTouchOverlay.gd")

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

## note_judged(result: String, offset: String, block_type: int, timing_sec: float, signed_offset_sec: float, long_instance_id: int, long_duration_sec: float)
## block_type: KeySequenceManager.BlockType 值 (0=Block=点块,1=Slide=滑块,2=Long=长条)
## 与 FlowNote.NoteType / ScoreCalculator.BlockType 同名同值，可直接透传
## timing_sec: 偏差绝对值(秒)  signed_offset_sec: 带符号偏差(秒)
## long_instance_id: 长条唯一实例 ID（头/尾两次判定共用；非长条为 -1）
## long_duration_sec: 长条持续时间（秒，供按住奖励与尾判计分；非长条为 0）
signal note_judged(result: String, offset: String, block_type: int, timing_sec: float, signed_offset_sec: float, long_instance_id: int, long_duration_sec: float)
## 长条按住进度（0.0 ~ 1.0）：按游玩时间推进，供计分器发放按住期间加分
signal long_hold_progress(long_instance_id: int, progress: float)
## 游玩限制失败：会导致重试的判定已出现，PlayView 据此停止歌曲并启动重试倒计时。
## 减速/闪烁演出由本节点接管，详见 _process_limit_fail_animation。
signal limit_failed
## 判定有效参数/几何快照发生变化，ReplayRecorder 据此追加 STATE 事件。
signal judge_state_changed

# 音符相关
var lane_width: float = 0
# 并排音符连接线开关（实际边表由 C# FlowAreaCore 构建并随绘制快照下发）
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
# C# 音符数据与位置计算核心：持有静态序列与运行态，每帧一次跨语言调用推进并产出事件
var _flow_core: FlowAreaCore = null
var _flow_core_ready: bool = false
var parent_node: Node = null

# 统一游玩时钟（毫秒）：渲染与判定共用同一口径，由 PlayView 每帧同步
var _game_clock_ms: float = 0.0

# 每帧绘制快照（C# 生成，drawer 与 GlowLayer 共享；只保留当前帧可视记录）
var _draw_snapshot: PackedFloat32Array = PackedFloat32Array()
var _snapshot_dirty: bool = true

# 运行态标志位（与 C# FlowAreaCore 一致）：
const F_REMOVED := 1      # 已从绘制列表移除
const F_JUDGED := 2       # 已被判定过（长条为首判/头部判定）
const F_CAN_JUDGE := 4    # 滑块可被认领（键盘模式）
const F_HELD := 8         # 长条被按住
const F_PASSED := 16      # 已过判定线
const F_TAIL_JUDGED := 32 # 长条尾部已判定（双判定模型的第二次判定：按完=Perfect / 临近结束松手按偏差判定 / 断开=Miss）

# 核心帧事件类型（与 C# FlowAreaCore 一致）
const EV_PASS := 1
const EV_MISS_BLOCK := 2
const EV_AUTO_LONG := 3
const EV_LONG_TAIL_MISS := 4

# 共享 JudgeCore 输出类型（与 CSharp/FlowAreaCore.cs 的 JSON 字段一致）
const JUDGE_OUT_JUDGMENT := 1
const JUDGE_OUT_LONG_PROGRESS := 2
const JUDGE_OUT_LIMIT_FAILED := 3
const JUDGE_OUT_MANUAL_NOTE_ON := 4
const JUDGE_OUT_MANUAL_NOTE_OFF := 5

# ========== 谱面数据构建 / 生命周期 ==========

## 开局前由 PlayView 调用：让 C# KeySequenceCore 把静态序列直接构建进 FlowAreaCore，
## GDScript 侧不再保存音符序列副本，只保留当前帧绘制快照。
func build_seq_data() -> void:
	var ksm = ServiceHub.keys
	var core := _get_flow_core()
	var lc: int = maxi(1, parent_node.get_lane_count() if parent_node != null else 1)
	ksm.build_flow_core(core, lc, _connect_lines_enabled)
	_flow_core_ready = core.GetSequenceCount() > 0
	_snapshot_dirty = true
	_sync_spawn_config_to_core()
	_sync_luts_to_core()
	_sync_judge_state_to_core(true)

## 序列总数（供 PlayView 结算/日志用）
func get_sequence_count() -> int:
	return _flow_core.GetSequenceCount() if _flow_core != null else 0

## 判定总数（结算总音符数）：长条计 2（头/尾各一次判定），点块/滑块计 1。
func get_note_judgment_count() -> int:
	return _flow_core.GetJudgmentCount() if _flow_core != null else 0

## 取当前帧绘制快照（有改动时向 C# 核心刷新一次）
func fetch_draw_snapshot() -> PackedFloat32Array:
	if _snapshot_dirty:
		_snapshot_dirty = false
		if _flow_core != null and _flow_core_ready:
			_draw_snapshot = _flow_core.GetDrawSnapshot()
		else:
			_draw_snapshot = PackedFloat32Array()
	return _draw_snapshot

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

var pressed_keys: Dictionary = {}
# 摇杆轴方向键位的当前状态（token → 是否已越过阈值），用于边沿检测
var _axis_pressed: Dictionary = {}
# Replay v1 录制器由 PlayView 按局挂载；所有记录都发生在判定核心调用之前。
var _replay_recorder: ReplayRecorderNative = null

# ========== 回放查看模式 ==========
## 回放查看模式：只渲染模拟核心的音符与历史判定，不响应玩家输入、不推进判定逻辑
var _replay_mode: bool = false
## 回放是否冻结（暂停/曲终）
var _replay_paused: bool = false
# 回放谱面的静态序列（seek 重建时复用）
var _replay_starts: PackedFloat32Array = PackedFloat32Array()
var _replay_durs: PackedFloat32Array = PackedFloat32Array()
var _replay_lanes: PackedInt32Array = PackedInt32Array()
var _replay_pitches: PackedInt32Array = PackedInt32Array()
var _replay_types: PackedInt32Array = PackedInt32Array()
var _replay_lane_count: int = 0
## 回放显示参数覆盖（来自回放 header.judge：键盘模式/下落窗口/速度/缓动/线后速度/长条连接方式）
var _replay_judge_override: Dictionary = {}
## 回放判定时间线中出现的音符索引：这些音符由时间线负责移除，不在出屏帧事件里提前移除
var _replay_judged_notes: Dictionary = {}
## 回放中按住的长条索引 -> 绑定的录制触摸 id（用于随触摸横向拖动）
var _replay_held_touches: Dictionary = {}
## 回放触摸/按键位置叠加层（按需创建）
var _replay_touch_overlay: Control = null
## 回放是否显示触摸点（由控制条开关控制）
var _replay_touch_points_visible: bool = true

func init_flow_area():
	clear_flow_area()
	_note_drawer.flow_area = self
	note_judger.flow_area = self

	# 清空手动 NoteOff 挂起队列（上一局的定时器/代数不应残留到下一局）
	_manual_off_scheduler.reset()

	if not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)

	auto_mode = ServiceHub.config.get_int("auto_mode") == 1
	limit_mode = ServiceHub.config.get_int("limit_mode", LIMIT_NONE)
	GLogger.debug("Limit 模式 = %d，auto_mode = %s" % [limit_mode, str(auto_mode)], "FlowArea")
	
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
	var block_size_ratio = _read_block_size_ratio()
	var block_judge_ratio = _read_block_judge_ratio()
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
	_note_drawer.set_connect_line_thickness(clampf(ServiceHub.config.get_float("connect_line_thickness", 4.0), 1.0, 32.0))

	set_note_width(note_visual_width)

	# 同步 drawer 的裁剪参数和视口高度
	# 同时初始化 _cached_viewport_height：避免首帧 _process 之前若被其他路径调用 _spawn_note
	# 读到默认 0.0 导致 after_distance 计算错误
	_cached_viewport_height = get_viewport().get_visible_rect().size.y
	_note_drawer.set_cull_margins(_note_cull_margin_top, _note_cull_margin_bottom)
	_note_drawer.set_viewport_height(_cached_viewport_height)

	# 预计算下落距离和速度
	_recompute_fall_constants()
	_sync_spawn_config_to_core()

## 读取音符尺寸比例并钳制，避免 0/负值导致除零或超大宽度
func _read_block_size_ratio() -> float:
	return clampf(ServiceHub.config.get_float("block_size", 6.5), 0.1, 100.0)

func _read_block_judge_ratio() -> float:
	return clampf(ServiceHub.config.get_float("block_judging_width", 1.0), 0.05, 10.0)

func _apply_judge_line_position() -> void:
	var viewport_height: float = get_viewport().get_visible_rect().size.y
	var offset: int = parent_node.judge_line_offset_y if parent_node else 200
	offset = clampi(offset, 0, int(max(1.0, viewport_height)))
	%JudgeLine.position.y = viewport_height - float(offset)
	_judge_line_y = %JudgeLine.position.y
	_recompute_fall_constants()

func _apply_judge_line_thickness() -> void:
	var thickness : int = clampi(ServiceHub.config.get_int("judge_line_thickness", 2), 1, 32)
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
	var note_fall_time = clampf(ServiceHub.config.get_float("note_fall_time"), 0.05, 60.0)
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
	_note_fall_speed_after_judge_multiplier = clampf(note_fall_speed_after_judge_multiplier, 0.01, 100.0)
	# 预计算下落窗口毫秒并重建缓动查表（每音符每帧的缓动从 O(easing 计算) 降到 O(1) 查表）
	_note_fall_pre_ms = max(1.0, _note_fall_time_seconds * 1000.0)
	_rebuild_curve_luts()

func _on_config_changed(key: String, value: Variant) -> void:
	# 按 key 分派：配置键全局唯一，不依赖 ini 的 section 归属
	var judge_state_dirty := false
	match key:
		"auto_mode":
			auto_mode = int(value) == 1
			judge_state_dirty = true
			GLogger.debug("auto_mode 更新为 %s" % ("开启" if auto_mode else "关闭"), "FlowArea")
		"limit_mode":
			limit_mode = int(value)
			judge_state_dirty = true
			GLogger.debug("limit_mode 更新为 %d" % limit_mode, "FlowArea")
		"judge_window_ms":
			var idx = clampi(int(value), 0, _JUDGE_WINDOW_OPTIONS.size() - 1)
			judge_window_ms = _JUDGE_WINDOW_OPTIONS[idx]
			judge_state_dirty = true
		"judge_invalid_timing":
			judge_invalid_timing = clampi(int(value), 0, _INVALID_TIMING_WINDOW_KEYS.size() - 1)
			_apply_invalid_timing_config()
			judge_state_dirty = true
		"judge_criteria":
			# 判定方式热更新：只影响后续点击，不影响已判定的音符
			judge_mode = clampi(int(value), 0, NoteJudger.MAX_MODE)
			judge_state_dirty = true
			GLogger.debug("judge_mode 更新为 %d" % judge_mode, "FlowArea")
		"judge_line_position":
			_apply_judge_line_position()
			judge_state_dirty = true
		"block_judging_width", "block_size":
			# 需要重新计算音符尺寸
			_recalculate_note_dimensions()
			judge_state_dirty = true
		"check_instant_blocks_when_finger_up":
			check_slide_when_finger_up = int(value) == 1
			judge_state_dirty = true
		"only_perfect_instant_blocks_before_judge":
			only_perfect_slides = int(value) == 1
			judge_state_dirty = true
		"judge_line_thickness":
			_apply_judge_line_thickness()
		"connect_parallel_notes":
			_connect_lines_enabled = int(value) == 1
			_get_flow_core().SetConnectLinesEnabled(_connect_lines_enabled)
			_snapshot_dirty = true
			_note_drawer.request_redraw()
		"connect_line_thickness":
			_note_drawer.set_connect_line_thickness(clampf(float(value), 1.0, 32.0))
		"note_draw_order":
			# 长条绘制层级（置底 / 置顶）热更新
			_apply_note_draw_order()
		"note_fall_time", "note_fall_mode", "note_fall_speed_after_judge_multiplier", \
		"note_fall_easing_before_func", "note_fall_easing_before_phase", \
		"note_fall_easing_after_func", "note_fall_easing_after_phase":
			_apply_note_fall_config_from_settings()
			_recompute_fall_constants()
			judge_state_dirty = true
			GLogger.debug("音符下落配置热更新: %s=%s" % [key, str(value)], "FlowArea")
		_:
			# 粒子特效配置（spark_* 一组键）：热更新，暂停中调整立即生效
			if key.ends_with("_spark_preset") or key.ends_with("_spark_emitter") \
					or key.ends_with("_spark_scaling") or key.ends_with("_spark_alpha") \
					or key.ends_with("_spark_emitter_scaling"):
				_reload_spark_config()
	if judge_state_dirty and _flow_core_ready:
		_sync_judge_state_to_core()

## 重新计算音符尺寸（根据比例系数）
func _recalculate_note_dimensions() -> void:
	var block_size_ratio = _read_block_size_ratio()
	var block_judge_ratio = _read_block_judge_ratio()
	var safe_width: float = max(1.0, get_viewport().get_visible_rect().size.x - 2.0 * float(parent_node.lane_padding))
	
	note_visual_width = max(10.0, safe_width / block_size_ratio)
	note_judge_width = max(10.0, note_visual_width * block_judge_ratio)

	set_note_width(note_visual_width)
	GLogger.debug("音符尺寸已重算: visual_width=%d, judge_width=%d" % [int(note_visual_width), int(note_judge_width)], "FlowArea")

## 应用音符绘制顺序设置（长条置底 / 长条置顶）到批量绘制器
func _apply_note_draw_order() -> void:
	var long_on_top = ServiceHub.config.get_int("note_draw_order", 0) == 1
	_note_drawer.set_draw_type_order(long_on_top)
	GLogger.debug("音符绘制顺序已应用: long_on_top=%s" % str(long_on_top), "FlowArea")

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
	_sync_spawn_config_to_core()
	if _replay_recorder != null and _flow_core_ready:
		_sync_judge_state_to_core()

# 收集每个部件唯一可用的上色颜色；存在多套颜色（如键盘交替轨道色）时返回空字典回退双层面板
func _collect_colored_atlas_colors() -> Dictionary:
	if _resolved_colors.is_empty():
		return {}
	var keyboard_mode: bool = _get_effective_keyboard_mode()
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

	GLogger.info("已加载音符皮肤: %s (glow=%s, connect_mode=%s)" % [skin_name, str(_is_glow_enabled), str(_long_connect_mode)], "FlowArea")

## 根据 _skin_config + _random_colors + _global_random_colors 解析出最终音符颜色。
## 规则实现集中在 SkinManager.resolve_note_colors（与 NoteSkinAdjust 皮肤预览共用，避免两份逻辑漂移）
func _resolve_note_colors() -> void:
	var keyboard_mode: bool = _get_effective_keyboard_mode()
	_resolved_colors = SkinManager.resolve_note_colors(_skin_config, keyboard_mode,
		_random_colors, _global_random_colors)

## 重新解析颜色并同步到所有活跃音符（用于随机颜色刷新等场景）
## 每音符颜色在 _spawn_note 时由 _get_note_color 应用，此处只刷新已生成仍绘制的音符
func refresh_note_colors() -> void:
	_resolve_note_colors()
	_refresh_colored_atlas_for_colors()
	_sync_spawn_config_to_core()
	if _flow_core != null:
		_flow_core.RefreshActiveColors()
	_snapshot_dirty = true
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
	_sync_spawn_config_to_core()
	if _replay_recorder != null and _flow_core_ready:
		_sync_judge_state_to_core()

func clear_flow_area():
	# 清空核心序列与运行态（缓动 LUT/生成配置保留）
	_get_flow_core().ClearSequences()
	_flow_core_ready = false
	_replay_mode = false
	_replay_paused = false
	_replay_starts = PackedFloat32Array()
	_replay_durs = PackedFloat32Array()
	_replay_lanes = PackedInt32Array()
	_replay_pitches = PackedInt32Array()
	_replay_types = PackedInt32Array()
	_replay_lane_count = 0
	_replay_judge_override = {}
	_replay_held_touches.clear()
	if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
		_replay_touch_overlay.clear_events()
		_replay_touch_overlay.set_enabled(false)
	_draw_snapshot = PackedFloat32Array()
	_snapshot_dirty = true

	_note_drawer.clear()
	_particle_drawer.clear()
	active_holds.clear()
	touch_positions.clear()
	_gestures.clear()
	pressed_keys.clear()
	_axis_pressed.clear()
	_reset_limit_fail_state()
	# 清掉上一局可能残留的轨道强制闪烁（失败演出被中途打断时）
	%LaneEffect.clear_beam()

	# 释放尚未触发的手动 NoteOff（游戏结束/清场时，避免音符一直挂在合成器上）
	_manual_off_scheduler.process(_game_clock_ms, true)
	_manual_off_scheduler.reset()

## 检查是否还有活跃音符（用于游戏结束后等待音符自然消除）
func has_active_notes() -> bool:
	return _flow_core != null and _flow_core.GetActiveCount() > 0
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
	_limit_anim_time_ms = _game_clock_ms
	var core := _get_flow_core()
	%LaneEffect.flash_lane(core.GetLane(note_index), core.GetColor(note_index))
	limit_failed.emit()
	GLogger.info("音符 %d 触发限制失败 (limit=%d)，播放重试动画" % [note_index, limit_mode], "FlowArea")
## 失败演出帧驱动：所有屏幕内音符按平滑降到 0 的速度继续下落（不生成/不判定）
func _process_limit_fail_animation(delta: float) -> void:
	_limit_anim_elapsed_sec += delta
	var t: float = clampf(_limit_anim_elapsed_sec / _LIMIT_DECEL_SEC, 0.0, 1.0)
	var speed: float = (1.0 - t) * (1.0 - t)
	_limit_anim_time_ms += delta * 1000.0 * speed
	if _flow_core != null:
		_flow_core.UpdateLimitPositions(_limit_anim_time_ms, _note_fall_pre_ms, _note_fall_speed,
			_after_speed_px_per_ms_inv, _judge_line_y, _note_fall_distance, _cached_viewport_height,
			_long_connect_center)
		_snapshot_dirty = true
	if has_active_notes():
		_note_drawer.request_redraw()
## 集中刷新下落常量：距离 / 速度 / 线后速度（判定线 Y、音符尺寸、下落配置变化时调用）
func _recompute_fall_constants() -> void:
	_note_fall_distance = _judge_line_y + _note_max_size_y
	_note_fall_speed = _note_fall_calculator.compute_speed_px_per_ms(_note_fall_distance, _note_fall_time_seconds)
	_after_speed_px_per_ms_inv = 1.0 / max(0.0001, _note_fall_speed * _note_fall_speed_after_judge_multiplier)

## 重建两条缓动曲线的查表（配置变化时调用一次；热路径只查表）
func _rebuild_curve_luts() -> void:
	var before := _build_curve_lut(trans_before_line, ease_before_line)
	var after := _build_curve_lut(trans_after_line, ease_after_line)
	# 曲线未变时复用已同步到 C# 核心的 LUT，避免重试时重复跨语言上传
	if before != _curve_lut_before or after != _curve_lut_after:
		_curve_lut_before = before
		_curve_lut_after = after
		_sync_luts_to_core()

func _get_flow_core() -> FlowAreaCore:
	if _flow_core == null:
		_flow_core = FlowAreaCore.new()
	return _flow_core

## 同步缓动查表到 C# 核心
func _sync_luts_to_core() -> void:
	if _curve_lut_before.size() < 2 or _curve_lut_after.size() < 2:
		return
	_get_flow_core().SetCurveLuts(_curve_lut_before, _curve_lut_after)
	if _replay_recorder != null and _flow_core_ready:
		_sync_judge_state_to_core()

## 构造判定内核与回放 STATE 共用的完整有效参数快照。
func _build_judge_state() -> Dictionary:
	var lc: int = maxi(1, parent_node.get_lane_count() if parent_node != null else 1)
	var lane_centers := PackedFloat32Array()
	lane_centers.resize(lc)
	for lane in range(lc):
		lane_centers[lane] = _note_center_x_for_lane(lane)
	var viewport_size := get_viewport().get_visible_rect().size
	var disp := _get_replay_display_params()
	var keyboard_mode: bool = bool(disp["keyboardMode"])
	var finishing: bool = parent_node != null and parent_node.has_method("is_finishing_game") \
		and parent_node.is_finishing_game()
	return {
		"windows": {
			"perfect": float(judge_windows["perfect"]),
			"great": float(judge_windows["great"]),
			"good": float(judge_windows["good"]),
			"bad": float(judge_windows["bad"]),
		},
		"judgeMode": judge_mode,
		"judgeWindowMs": judge_window_ms,
		"judgeInvalidTiming": judge_invalid_timing,
		"invalidWindowMs": _invalid_window_ms,
		"checkSlideWhenFingerUp": check_slide_when_finger_up,
		"onlyPerfectSlides": only_perfect_slides,
		"autoMode": auto_mode,
		"limitMode": limit_mode,
		"isFinishingGame": finishing,
		"noteJudgeWidth": note_judge_width,
		"noteVisualWidth": note_visual_width,
		"laneCount": lc,
		"keyboardMode": keyboard_mode,
		"viewportWidth": viewport_size.x,
		"viewportHeight": maxf(1.0, _cached_viewport_height),
		"judgeLineY": _judge_line_y,
		"blockHalfHeight": _note_drawer.get_half_height(FlowNote.NoteType.Block),
		"slideHalfHeight": _note_drawer.get_half_height(FlowNote.NoteType.Slide),
		"longHeadHalfHeight": _note_drawer.get_long_head_half_height(),
		"longTailHalfHeight": _note_drawer.get_long_tail_half_height(),
		"leadTimeMs": float(disp["leadTimeMs"]),
		"fallPreMs": float(disp["fallPreMs"]),
		"fallSpeed": float(disp["fallSpeed"]),
		"afterSpeedInv": float(disp["afterSpeedInv"]),
		"fallDistance": float(disp["fallDistance"]),
		"longConnectCenter": bool(disp["longConnectCenter"]),
		"laneCenters": lane_centers,
		"beforeCurveLut": disp["beforeCurveLut"],
		"afterCurveLut": disp["afterCurveLut"],
	}

func get_judge_state_json() -> String:
	return _get_flow_core().GetJudgeStateJson()

func _sync_judge_state_to_core(reset: bool = false) -> void:
	_get_flow_core().ConfigureJudge(_build_judge_state(), reset)
	if not reset and _replay_recorder != null:
		_replay_recorder.State(_get_flow_core().GetJudgeStateJson())
	if not reset:
		judge_state_changed.emit()

## 挂载本局录制器并立即写入开局全量 STATE；传 null 即解除录制。
func set_replay_recorder(recorder: ReplayRecorderNative) -> void:
	_replay_recorder = recorder
	if recorder != null:
		if not recorder.State(_get_flow_core().GetJudgeStateJson()):
			_replay_recorder = null

## 启用/关闭回放查看模式：关闭时释放回放序列缓存。
func set_replay_mode(enabled: bool) -> void:
	if _replay_mode == enabled:
		return
	_replay_mode = enabled
	_replay_paused = false
	_clear_replay_input_state()
	if not enabled:
		_replay_starts = PackedFloat32Array()
		_replay_durs = PackedFloat32Array()
		_replay_lanes = PackedInt32Array()
		_replay_pitches = PackedInt32Array()
		_replay_types = PackedInt32Array()
		_replay_lane_count = 0
		_replay_judge_override = {}
		_replay_judged_notes.clear()
		if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
			_replay_touch_overlay.clear_events()
			_replay_touch_overlay.set_enabled(false)


## 写入回放头部判定快照：回放显示使用其键盘模式、下落时长/缓动/线后速度/长条连接方式等参数；
## 轨道坐标、判定线位置与音符尺寸仍跟随当前界面布局，保证与 LaneEffect/皮肤对齐。
func set_replay_display_config(judge_cfg: Dictionary) -> void:
	_replay_judge_override = judge_cfg.duplicate(true) if not judge_cfg.is_empty() else {}

## 写入回放输入事件（触摸/按键）与录制时视口尺寸，供触摸点叠加层按时间回放
func set_replay_input_events(touch_events: Dictionary, key_events: Dictionary, src_viewport: Vector2) -> void:
	var overlay := _ensure_replay_touch_overlay()
	overlay.set_layout(_judge_line_y, _build_replay_lane_centers())
	overlay.set_events(touch_events, key_events, src_viewport)
	overlay.set_enabled(_replay_touch_points_visible)
	overlay.reset_to_time(_game_clock_ms)


## 显示/隐藏回放触摸点
func set_replay_touch_points_visible(enabled: bool) -> void:
	_replay_touch_points_visible = enabled
	if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
		_replay_touch_overlay.set_enabled(enabled)


func _ensure_replay_touch_overlay() -> Control:
	if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
		return _replay_touch_overlay
	var overlay: Control = ReplayTouchOverlayScript.new()
	overlay.name = "ReplayTouchOverlay"
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(overlay)
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_replay_touch_overlay = overlay
	return overlay


func _build_replay_lane_centers() -> PackedFloat32Array:
	var lc: int = _replay_lane_count if _replay_lane_count > 0 \
		else maxi(1, parent_node.get_lane_count() if parent_node != null else 1)
	var centers := PackedFloat32Array()
	centers.resize(lc)
	for lane in range(lc):
		centers[lane] = _note_center_x_for_lane(lane)
	return centers


func _clear_replay_input_state() -> void:
	pressed_keys.clear()
	_axis_pressed.clear()
	_gestures.clear()
	touch_positions.clear()
	active_holds.clear()
	_replay_held_touches.clear()

## 记录回放判定时间线覆盖的音符索引（回放出屏帧事件只清理时间线没有记录的音符）。
func set_replay_judgment_notes(judgments: Array) -> void:
	_replay_judged_notes.clear()
	for entry in judgments:
		if not (entry is Dictionary):
			continue
		var idx := int((entry as Dictionary).get("noteIndex", -1))
		if idx >= 0:
			_replay_judged_notes[idx] = true

## 写入回放谱面的静态序列并重置运行态（进入回放或 seek 重建时调用）。
func build_replay_sequences(arrays: Dictionary, lane_count: int) -> void:
	if lane_count <= 0:
		GLogger.warning("回放谱面轨道数无效: %d" % lane_count, "FlowArea")
		return
	_replay_lane_count = lane_count
	_replay_starts = arrays.get("starts", PackedFloat32Array())
	_replay_durs = arrays.get("durations", PackedFloat32Array())
	_replay_lanes = arrays.get("lanes", PackedInt32Array())
	_replay_pitches = arrays.get("pitches", PackedInt32Array())
	_replay_types = arrays.get("types", PackedInt32Array())
	var core := _get_flow_core()
	core.ClearSequences()
	core.BuildSequences(_replay_starts, _replay_durs, _replay_lanes, _replay_pitches,
		_replay_types, _replay_lane_count, _connect_lines_enabled)
	_flow_core_ready = core.GetSequenceCount() > 0
	_snapshot_dirty = true
	_sync_spawn_config_to_core()
	_sync_luts_to_core()
	_sync_judge_state_to_core(true)
	_game_clock_ms = 0.0
	_replay_update_frame(0.0)
	_note_drawer.request_redraw()

## 回放时钟：由 PlayView 每帧写入，FlowArea 在 _process 中据此更新音符位置。
func set_replay_clock(time_ms: float) -> void:
	_game_clock_ms = time_ms

## 回放冻结开关（暂停/曲终时停止更新）。
func set_replay_paused(paused: bool) -> void:
	_replay_paused = paused

## 回放 seek 后重建显示：清空运行态，按目标时间重新生成音符并回放此前判定（无特效）。
func replay_rebuild(target_ms: float, judgments: Array) -> void:
	if not _replay_mode or _replay_lane_count <= 0:
		return
	set_replay_judgment_notes(judgments)
	_clear_replay_input_state()
	_note_drawer.clear()
	_particle_drawer.clear()
	%LaneEffect.clear_beam()
	var core := _get_flow_core()
	core.ClearSequences()
	core.BuildSequences(_replay_starts, _replay_durs, _replay_lanes, _replay_pitches,
		_replay_types, _replay_lane_count, _connect_lines_enabled)
	_flow_core_ready = core.GetSequenceCount() > 0
	_snapshot_dirty = true
	_sync_spawn_config_to_core()
	_sync_luts_to_core()
	_sync_judge_state_to_core(true)
	_game_clock_ms = target_ms
	_replay_update_frame(target_ms)
	for entry in judgments:
		if not (entry is Dictionary):
			continue
		if float((entry as Dictionary).get("timeMs", 0.0)) > target_ms + 0.001:
			break
		apply_replay_judgment(entry as Dictionary, false)
	_replay_update_frame(target_ms)
	_note_drawer.request_redraw()

## 应用一条回放判定记录：只修改显示状态与核心标志，不触发判定逻辑。
func apply_replay_judgment(entry: Dictionary, with_effects: bool) -> void:
	if _flow_core == null or not _flow_core_ready:
		return
	var core := _flow_core
	var idx := int(entry.get("noteIndex", -1))
	if idx < 0 or idx >= core.GetSequenceCount():
		GLogger.warning("回放判定音符索引越界: %d" % idx, "FlowArea")
		return
	var result := str(entry.get("resultName", ""))
	if result.is_empty():
		var result_id := clampi(int(entry.get("result", 0)), 0, _JUDGE_RESULT_NAMES.size() - 1)
		result = _JUDGE_RESULT_NAMES[result_id]
	var note_type := int(entry.get("noteType", core.GetType(idx)))
	var is_tail := bool(entry.get("isTail", false))
	var lane := core.GetLane(idx)
	if with_effects:
		if bool(entry.get("lightLane", false)):
			%LaneEffect.light_lane(lane, core.GetColor(idx))
		if note_type != FlowNote.NoteType.Long:
			var hit_pos := Vector2(core.GetCenterX(idx), core.GetCenterY(idx))
			if not spark_presets.get(result, "").is_empty() \
					or not spark_emitters.get(result, "").is_empty():
				if hit_pos != Vector2.ZERO:
					_generate_particle(result, hit_pos)
		elif is_tail and result == "Perfect" and bool(entry.get("playTailEffect", false)):
			var tail_pos := Vector2(core.GetCenterX(idx), core.GetTailCenterY(idx))
			if not spark_presets.get("Perfect", "").is_empty() \
					or not spark_emitters.get("Perfect", "").is_empty():
				_generate_particle("Perfect", tail_pos)
	if note_type == FlowNote.NoteType.Long:
		if is_tail:
			_replay_held_touches.erase(idx)
			core.ClearHeld(idx)
			core.MarkTailJudged(idx)
			core.RemoveNote(idx)
		elif result == "Miss":
			_replay_held_touches.erase(idx)
			core.MarkJudged(idx)
			core.RemoveNote(idx)
		else:
			_bind_replay_long_touch(idx, float(entry.get("timeMs", _game_clock_ms)))
	else:
		if result != "Miss":
			core.MarkJudged(idx)
		core.RemoveNote(idx)
	_snapshot_dirty = true
	_note_drawer.request_redraw()

## 回放生成提前量下限：保证判定时刻已提前生成的音符覆盖最大判定窗口（500ms）内的早晚判定
const _REPLAY_MIN_LEAD_TIME_MS := 1000.0

func _to_packed_float_lut(value: Variant, fallback: PackedFloat32Array) -> PackedFloat32Array:
	if value is PackedFloat32Array and (value as PackedFloat32Array).size() >= 2:
		return value as PackedFloat32Array
	if value is Array and (value as Array).size() >= 2:
		var src := value as Array
		var out := PackedFloat32Array()
		out.resize(src.size())
		for i in src.size():
			out[i] = float(src[i])
		return out
	return fallback

## 当前生效的键盘模式：回放优先读取 header.judge.keyboardMode，缺失时回退父节点当前设置。
func _get_effective_keyboard_mode() -> bool:
	if _replay_judge_override.has("keyboardMode"):
		return bool(_replay_judge_override.get("keyboardMode", false))
	return parent_node != null and bool(parent_node.get("keyboard_mode"))

## 当前帧生效的显示参数：正常对局用本地设置；回放优先采用 header.judge 的键盘模式/下落/缓动/长条连接参数，
## 并按当前/记录视口高度比例换算 Y 向距离与速度，保持跨分辨率下落观感一致。
func _get_replay_display_params() -> Dictionary:
	var params := {
		"leadTimeMs": note_generation_lead_time,
		"invalidWindowMs": _invalid_window_ms,
		"fallPreMs": _note_fall_pre_ms,
		"fallSpeed": _note_fall_speed,
		"afterSpeedInv": _after_speed_px_per_ms_inv,
		"fallDistance": _note_fall_distance,
		"longConnectCenter": _long_connect_center,
		"beforeCurveLut": _curve_lut_before,
		"afterCurveLut": _curve_lut_after,
		"keyboardMode": _get_effective_keyboard_mode(),
	}
	if not _replay_mode or _replay_judge_override.is_empty():
		return params
	var vp_h := get_viewport().get_visible_rect().size.y if is_inside_tree() else _cached_viewport_height
	if vp_h <= 0.0:
		vp_h = _cached_viewport_height
	var hdr_vp_h := float(_replay_judge_override.get("viewportHeight", vp_h))
	var height_scale := 1.0
	if hdr_vp_h > 1.0 and vp_h > 1.0:
		height_scale = vp_h / hdr_vp_h
	var fall_pre := maxf(1.0, float(_replay_judge_override.get("fallPreMs", _note_fall_pre_ms)))
	var fall_distance := float(_replay_judge_override.get("fallDistance", _note_fall_distance)) * height_scale
	var fall_speed := float(_replay_judge_override.get("fallSpeed", _note_fall_speed)) * height_scale
	var after_inv := float(_replay_judge_override.get("afterSpeedInv", _after_speed_px_per_ms_inv)) / maxf(0.0001, height_scale)
	var header_lead := float(_replay_judge_override.get("leadTimeMs", note_generation_lead_time))
	params["leadTimeMs"] = maxf(maxf(header_lead, fall_pre), _REPLAY_MIN_LEAD_TIME_MS)
	params["fallPreMs"] = fall_pre
	params["fallSpeed"] = maxf(1.0e-6, fall_speed)
	params["afterSpeedInv"] = maxf(1.0e-6, after_inv)
	params["fallDistance"] = maxf(1.0, fall_distance)
	params["longConnectCenter"] = bool(_replay_judge_override.get("longConnectCenter", _long_connect_center))
	params["keyboardMode"] = bool(_replay_judge_override.get("keyboardMode", params["keyboardMode"]))
	params["beforeCurveLut"] = _to_packed_float_lut(
		_replay_judge_override.get("beforeCurveLut", null), _curve_lut_before)
	params["afterCurveLut"] = _to_packed_float_lut(
		_replay_judge_override.get("afterCurveLut", null), _curve_lut_after)
	params["invalidWindowMs"] = float(
		_replay_judge_override.get("invalidWindowMs", _invalid_window_ms))
	return params

## 回放长条头命中：按录制触摸绑定长条与按下横向坐标，后续帧随触摸位置拖动跟随
func _bind_replay_long_touch(note_index: int, hit_time_ms: float) -> void:
	var core := _get_flow_core()
	var touch_id := -1
	var press_x := NAN
	if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
		var lane_x := _note_center_x_for_lane(core.GetLane(note_index))
		var found: Dictionary = _replay_touch_overlay.find_touch_near_at(hit_time_ms, lane_x)
		if not found.is_empty():
			touch_id = int(found.get("touchId", -1))
			press_x = float(found.get("x", NAN))
	if touch_id >= 0 and is_finite(press_x):
		_replay_held_touches[note_index] = touch_id
		core.HoldLong(note_index, touch_id, press_x)
	else:
		core.HoldLong(note_index, note_index + 1, NAN)

## 回放每帧把按住的长条横向位置同步到对应触摸的当前位置
func _sync_replay_long_drags() -> void:
	if _replay_held_touches.is_empty():
		return
	if _replay_touch_overlay == null or not is_instance_valid(_replay_touch_overlay):
		return
	var core := _get_flow_core()
	for note_index in _replay_held_touches.keys():
		var touch_id := int(_replay_held_touches[note_index])
		var pos: Variant = _replay_touch_overlay.get_touch_position(touch_id)
		if pos is Vector2:
			core.DragHeldLong(int(note_index), touch_id, (pos as Vector2).x)

func _replay_update_frame(time_ms: float) -> void:
	if _replay_touch_overlay != null and is_instance_valid(_replay_touch_overlay):
		_replay_touch_overlay.set_layout(_judge_line_y, _build_replay_lane_centers())
		_replay_touch_overlay.update_time(time_ms)
	if _flow_core == null or not _flow_core_ready:
		return
	_sync_replay_long_drags()
	var disp := _get_replay_display_params()
	var events: PackedInt32Array = _flow_core.UpdateFrame(
		time_ms, float(disp["leadTimeMs"]), false,
		float(disp["fallPreMs"]), float(disp["fallSpeed"]), float(disp["afterSpeedInv"]),
		_judge_line_y, float(disp["fallDistance"]), _cached_viewport_height,
		bool(disp["longConnectCenter"]), float(disp["invalidWindowMs"]))
	_handle_replay_frame_events(events)
	_snapshot_dirty = true
	if has_active_notes():
		_note_drawer.request_redraw()

## 回放模式下处理 C# 帧事件：把已落出屏幕的漏击音符从显示核心移除，
## 避免回放判定时间线缺失或晚于显示几何时音符在屏幕外持续累积。
func _handle_replay_frame_events(events: PackedInt32Array) -> void:
	if events.is_empty():
		return
	var core := _flow_core
	var changed := false
	var offset := 0
	while offset + 1 < events.size():
		var kind := events[offset]
		var idx := events[offset + 1]
		offset += 2
		match kind:
			EV_PASS, EV_AUTO_LONG:
				pass
			EV_MISS_BLOCK, EV_LONG_TAIL_MISS:
				# 时间线有该音符的判定记录时不提前移除，保留出屏后判定窗口内点击的回放表现
				if _replay_judged_notes.has(idx):
					continue
				if core.RemoveNote(idx):
					changed = true
			_:
				GLogger.warning("回放帧事件类型未知: %d" % kind, "FlowArea")
	if changed:
		_snapshot_dirty = true
		_note_drawer.request_redraw()

## 同步生成配置到 C# 核心：轨道中心、音符尺寸与当前颜色
func _sync_spawn_config_to_core() -> void:
	var core := _get_flow_core()
	var lc: int = maxi(1, parent_node.get_lane_count() if parent_node != null else 1)
	var lane_centers := PackedFloat32Array()
	lane_centers.resize(lc)
	for i in range(lc):
		lane_centers[i] = _note_center_x_for_lane(i)
	var type_colors := PackedFloat32Array()
	type_colors.resize(12)
	var type_color_list: Array = [
		_get_resolved_color_for_type(FlowNote.NoteType.Block),
		_get_resolved_color_for_type(FlowNote.NoteType.Slide),
		_get_resolved_color_for_type(FlowNote.NoteType.Long),
	]
	for tp in range(3):
		var c: Color = type_color_list[tp]
		var o := tp * 4
		type_colors[o] = c.r
		type_colors[o + 1] = c.g
		type_colors[o + 2] = c.b
		type_colors[o + 3] = c.a
	var lane_colors := PackedFloat32Array()
	lane_colors.resize(lc * 4)
	var lane_has := PackedByteArray()
	lane_has.resize(lc)
	for i in range(lc):
		var lane_color = parent_node.get_lane_color(i) if parent_node != null and parent_node.has_method("get_lane_color") else null
		if lane_color != null:
			var c: Color = lane_color
			var o := i * 4
			lane_colors[o] = c.r
			lane_colors[o + 1] = c.g
			lane_colors[o + 2] = c.b
			lane_colors[o + 3] = c.a
			lane_has[i] = 1
		else:
			lane_has[i] = 0
	var block_half: float = _note_drawer.get_half_height(FlowNote.NoteType.Block)
	var slide_half: float = _note_drawer.get_half_height(FlowNote.NoteType.Slide)
	var long_head_half: float = _note_drawer.get_long_head_half_height()
	var long_tail_half: float = _note_drawer.get_long_tail_half_height()
	core.ConfigureSpawn(lc, lane_centers, note_visual_width, type_colors, lane_colors, lane_has,
		block_half, slide_half, long_head_half, long_tail_half)
	_snapshot_dirty = true

## 轨道布局变化（窗口尺寸/轨道数变化）后通知核心刷新生成配置
func notify_lane_layout_changed() -> void:
	_sync_spawn_config_to_core()
	if _flow_core_ready:
		_sync_judge_state_to_core()

## 外部状态（如进入局末收尾）改变判定语义后，通知核心与录制器刷新 STATE。
func notify_judge_state_changed() -> void:
	if _flow_core_ready:
		_sync_judge_state_to_core()
func _build_curve_lut(trans: int, ease_: int) -> PackedFloat32Array:
	var lut := PackedFloat32Array()
	lut.resize(_CURVE_LUT_SIZE)
	for i in _CURVE_LUT_SIZE:
		lut[i] = _note_fall_calculator.evaluate_curve_progress(float(i) / float(_CURVE_LUT_SIZE - 1), trans, ease_)
	return lut

const _JUDGE_RESULT_NAMES: Array[String] = ["Perfect", "Great", "Good", "Bad", "Miss"]

# 判定输出扁平数组的每条步长与字段下标（与 C# FlowAreaCore.JUDGE_OUT_STRIDE / OUT_* 保持一致）
const _JUDGE_OUT_STRIDE := 14
const OUT_KIND := 0
const OUT_NOTE_INDEX := 1
const OUT_RESULT := 2
const OUT_BLOCK_TYPE := 3
const OUT_TIMING_SECONDS := 4
const OUT_SIGNED_OFFSET_SECONDS := 5
const OUT_LONG_INSTANCE_ID := 6
const OUT_LONG_DURATION_SECONDS := 7
const OUT_PROGRESS := 8
const OUT_NOTE_TYPE := 9
const OUT_TRIGGER_VIBRATION := 10
const OUT_IS_TAIL_JUDGMENT := 11
const OUT_LIGHT_LANE := 12
const OUT_PLAY_TAIL_EFFECT := 13

## 消费共享判定状态机的有序输出。这里只做信号、震动、粒子和重绘，不再包含判定决策。
func _handle_judge_outputs(outputs: PackedFloat64Array) -> void:
	var count := outputs.size()
	var offset := 0
	while offset < count:
		var kind := int(outputs[offset + OUT_KIND])
		match kind:
			JUDGE_OUT_JUDGMENT:
				_apply_judgment_output(outputs, offset)
			JUDGE_OUT_LONG_PROGRESS:
				long_hold_progress.emit(
					int(outputs[offset + OUT_LONG_INSTANCE_ID]),
					outputs[offset + OUT_PROGRESS]
				)
			JUDGE_OUT_LIMIT_FAILED:
				_begin_limit_fail(int(outputs[offset + OUT_NOTE_INDEX]))
			JUDGE_OUT_MANUAL_NOTE_ON:
				if parent_node.play_mode:
					_manual_off_scheduler.trigger_from_sequence(
						ServiceHub.keys, int(outputs[offset + OUT_NOTE_INDEX]))
			JUDGE_OUT_MANUAL_NOTE_OFF:
				if parent_node.play_mode:
					_manual_off_scheduler.trigger_off_now(int(outputs[offset + OUT_NOTE_INDEX]))
			_:
				GLogger.error("未知的 JudgeCore 输出类型: %d" % kind, "FlowArea")
		offset += _JUDGE_OUT_STRIDE

func _apply_judgment_output(outputs: PackedFloat64Array, base: int) -> void:
	var core := _get_flow_core()
	var note_index := int(outputs[base + OUT_NOTE_INDEX])
	var result_id := clampi(int(outputs[base + OUT_RESULT]), 0, _JUDGE_RESULT_NAMES.size() - 1)
	var result := _JUDGE_RESULT_NAMES[result_id]
	var block_type := int(outputs[base + OUT_BLOCK_TYPE])
	var note_type := int(outputs[base + OUT_NOTE_TYPE])
	var timing_sec := outputs[base + OUT_TIMING_SECONDS]
	var signed_offset_sec := outputs[base + OUT_SIGNED_OFFSET_SECONDS]
	var long_id := int(outputs[base + OUT_LONG_INSTANCE_ID])
	var long_duration_sec := outputs[base + OUT_LONG_DURATION_SECONDS]
	var is_tail := outputs[base + OUT_IS_TAIL_JUDGMENT] != 0.0

	var offset_text := ""
	if result == "Miss":
		offset_text = ""
	elif is_tail:
		if result != "Miss" and signed_offset_sec != 0.0:
			offset_text = "%s%.1f ms" % [
				"+" if signed_offset_sec > 0.0 else "",
				signed_offset_sec * 1000.0
			]
	else:
		var time_diff_ms := signed_offset_sec * 1000.0
		offset_text = "%s%.1f ms" % ["+" if time_diff_ms >= 0.0 else "", time_diff_ms]

	note_judged.emit(result, offset_text, block_type, timing_sec, signed_offset_sec,
		long_id, long_duration_sec)
	if outputs[base + OUT_TRIGGER_VIBRATION] != 0.0:
		_trigger_touch_vibration()

	if outputs[base + OUT_LIGHT_LANE] != 0.0:
		%LaneEffect.light_lane(core.GetLane(note_index), core.GetColor(note_index))
	if note_type != FlowNote.NoteType.Long:
		_snapshot_dirty = true
		_note_drawer.request_redraw()
		var hit_pos := Vector2(core.GetCenterX(note_index), core.GetCenterY(note_index))
		var preset: String = spark_presets.get(result, "")
		var emitter: String = spark_emitters.get(result, "")
		if (not preset.is_empty() or not emitter.is_empty()) and hit_pos != Vector2.ZERO:
			_generate_particle(result, hit_pos)
	elif is_tail:
		_snapshot_dirty = true
		_note_drawer.request_redraw()
		if result == "Perfect" and outputs[base + OUT_PLAY_TAIL_EFFECT] != 0.0:
			var tail_pos := Vector2(core.GetCenterX(note_index), core.GetTailCenterY(note_index))
			if not spark_presets.get("Perfect", "").is_empty() \
					or not spark_emitters.get("Perfect", "").is_empty():
				_generate_particle("Perfect", tail_pos)

# 因为在for循环遍历时erase会导致漏元素，所以推迟元素的移除
func _delay_free(list, item_to_free):
	if list != null:
		list.erase(item_to_free)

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
	var core := _get_flow_core()
	var flags: int = core.GetFlags(note_index)
	if flags & F_REMOVED:
		return
	var held_by: int = core.GetHeldBy(note_index)
	if not core.RemoveNote(note_index):
		GLogger.warning("移除音符跳过非法或已移除索引: %d" % note_index, "FlowArea")
		return
	_snapshot_dirty = true
	_note_drawer.request_redraw()
	if flags & F_HELD and held_by in active_holds:
		call_deferred("_delay_free", active_holds, held_by)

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
	if _replay_mode:
		accept_event()
		return
	if parent_node.is_pause or _limit_fail_active:
		accept_event()
		return

	if event is InputEventScreenTouch:
		# Android 长按手势超时会补发一次同 index 的按下事件（long_press=true），
		# 并非新的触摸；忽略它，避免长按期间把尚未到线的音符提前判定
		if event.long_press:
			accept_event()
			return
		if event.pressed:
			# 手指按下
			touch_positions[event.index] = event.position
			_touch_judge(event.index, event.position, 0)
		else:
			# 手指松开
			if event.index in touch_positions:
				touch_positions.erase(event.index)
				_touch_judge(event.index, event.position, 2)
			elif event.index >= 0:
				# 诊断：收到释放事件但无对应按下记录（可能是极快轻触导致按下事件被丢弃）
				GLogger.warning("孤立触摸释放事件: index=%d，无对应按下记录" % event.index, "FlowArea")
	
	# 处理触摸拖动
	elif event is InputEventScreenDrag:
		touch_positions[event.index] = event.position
		_touch_judge(event.index, event.position, 1)

func _touch_judge(touch_id: int, pos: Vector2, phase: int) -> void:
	if _replay_mode:
		return
	if _replay_recorder != null and not _replay_recorder.Touch(touch_id, pos.x, pos.y, phase):
		_replay_recorder = null
	_handle_judge_outputs(_get_flow_core().TouchJudge(touch_id, pos.x, pos.y, phase))

func _input(event: InputEvent) -> void:
	if UiStatMGR.current_state != UiStatMGR.UIState.PLAY_VIEW:
		return
	# 回放模式：屏蔽音符输入（仅吞掉绑定了轨道的输入，保留 Esc 与界面操作）
	if _replay_mode:
		if event is InputEventKey:
			var replay_key := event as InputEventKey
			if replay_key.pressed and not replay_key.is_echo() and replay_key.keycode == KEY_ESCAPE:
				accept_event()
				parent_node.show_or_hide_menu()
				return
		if event is InputEventJoypadMotion:
			return
		# 有控件持有键盘焦点时不抢按键，让界面能正常操作
		if get_viewport().gui_get_focus_owner() != null:
			return
		# 鼠标悬停在可交互控件上时让给界面（如回放控制条）
		if event is InputEventMouseButton:
			var hovered := get_viewport().gui_get_hovered_control()
			if hovered != null and hovered.mouse_filter == Control.MOUSE_FILTER_STOP:
				return
		if event is InputEventKey or event is InputEventMIDI \
				or event is InputEventMouseButton or event is InputEventJoypadButton:
			var replay_token := ConfigParser.binding_token_from_event(event)
			if replay_token != ConfigParser.BINDING_NONE and parent_node.lane_by_token.has(replay_token):
				accept_event()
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
	if _replay_mode:
		return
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
	if _replay_mode:
		return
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
	if _replay_mode:
		return
	if _replay_recorder != null and not _replay_recorder.Key(token, lane, true):
		_replay_recorder = null
	pressed_keys[token] = lane
	var outputs: PackedFloat64Array = _get_flow_core().KeyJudge(token, lane, true)
	_handle_judge_outputs(outputs)
	var judged := false
	var offset := 0
	while offset < outputs.size():
		if int(outputs[offset + OUT_KIND]) == JUDGE_OUT_JUDGMENT:
			judged = true
			break
		offset += _JUDGE_OUT_STRIDE
	if not judged:
		%LaneEffect.light_lane(lane)

## 抬起某个轨道（键盘 / MIDI / 鼠标 / 手柄共用）
func _release_lane(token: int, lane: int) -> void:
	if _replay_mode:
		return
	if _replay_recorder != null and not _replay_recorder.Key(token, lane, false):
		_replay_recorder = null
	pressed_keys.erase(token)
	_handle_judge_outputs(_get_flow_core().KeyJudge(token, lane, false))

# ========== 触摸/键盘判定 ==========

## 处理触摸按下
func _handle_press(touch_id: int, pos: Vector2, _input_time_ms: float = NAN) -> void:
	if _replay_mode:
		return
	if not _limit_fail_active:
		_touch_judge(touch_id, pos, 0)

## 处理触摸松开 释放长条音符
func _handle_release(touch_id: int, _input_time_ms: float = NAN, released_lane: int = -1) -> void:
	if _replay_mode or _limit_fail_active:
		return
	if released_lane < 0:
		touch_positions.erase(touch_id)
		_touch_judge(touch_id, Vector2.ZERO, 2)

# 处理触摸拖动
func _handle_touch_drag(touch_id: int, pos: Vector2) -> void:
	if _replay_mode:
		return
	if not _limit_fail_active:
		_touch_judge(touch_id, pos, 1)

## 轨道 lane 内音符的统一中心 X（与 cached_center_x 公式一致；音符始终以轨道中心为基准居中）
func _note_center_x_for_lane(lane: int) -> float:
	return %LaneEffect.get_lane_x(lane) + (%LaneEffect.get_lane_width() - note_visual_width) / 2.0 + note_visual_width * 0.5

## 触摸模式在候选音符中选取最优解（委托 C# 核心）
func find_best_note_core(click_pos: Vector2, active_indices, note_judge_width_val: float, mode: int) -> int:
	var ids: PackedInt32Array
	if active_indices is PackedInt32Array:
		ids = active_indices
	else:
		ids = PackedInt32Array(active_indices)
	return _get_flow_core().FindBestNote(click_pos.x, click_pos.y, ids, note_judge_width_val,
		mode, float(judge_window_ms), _game_clock_ms)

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
	var duration_ms: int = clampi(ServiceHub.config.get_int("vibration_duration"), 1, 5000)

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
		GLogger.error("震动工作线程启动失败，回退为主线程同步震动", "FlowArea")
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

var _is_pause: bool = false
var _cached_viewport_height: float = 0.0

func _notification(what: int) -> void:
	# 视口尺寸变化时更新缓存（全屏锚定，size == 视口大小），_process 不再每帧查询
	if what == NOTIFICATION_RESIZED:
		_cached_viewport_height = size.y
		# 这里不能读 @onready 的 _note_drawer：RESIZED 在 enter_tree 阶段就会触发，早于 _ready，
		# 那时 @onready 变量还是 null；子节点在实例化时已注册 unique name，按 % 现查即可。
		(%NoteBatchDrawer as NoteBatchDrawer).set_viewport_height(_cached_viewport_height)
		if _flow_core != null and _flow_core_ready:
			_sync_judge_state_to_core()

func _exit_tree() -> void:
	_stop_vib_thread()

## 同步当前游玩时间（毫秒）：PlayView 每帧传入统一游玩钟，渲染与判定共用同一口径
func set_current_time(time_ms: float) -> void:
	if _replay_recorder != null and not _replay_recorder.Tick(time_ms):
		_replay_recorder = null
	_game_clock_ms = time_ms
	_get_flow_core().SetJudgeClock(time_ms)

## 判定入口的当前时间（每帧由 PlayView 同步，同帧内所有判定入口一致）
func _get_realtime_position_ms() -> float:
	return _game_clock_ms

## 判定入口时间缺省时跟随统一游玩钟；显式传入的预卷负时间必须原样保留。
func _resolve_judge_time_ms(input_time_ms: float = NAN) -> float:
	return _get_realtime_position_ms() if is_nan(input_time_ms) else input_time_ms

func _process(delta: float) -> void:
	if not parent_node:
		return

	# 回放查看：只按回放时钟更新显示，不走判定与输入
	if _replay_mode:
		if _replay_paused:
			return
		_replay_update_frame(_game_clock_ms)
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
	_manual_off_scheduler.process(_game_clock_ms)

	# 共享 JudgeCore 一次推进生成、位置、过线/漏击、输入结算与长条进度。
	if _flow_core_ready and _flow_core != null:
		_handle_judge_outputs(_flow_core.TickJudge(_game_clock_ms))
		_snapshot_dirty = true

	# 位置已更新，通知批量绘制器重绘
	if has_active_notes():
		_note_drawer.request_redraw()

	# 本帧中途触发限制失败：交给演出流程。
	if _limit_fail_active:
		return
