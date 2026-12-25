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
	_note_drawer.flow_area = self
	note_judger.flow_area = self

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
			GLogger.info("Note fall config hot-reloaded: %s=%s" % [key, str(value)], "FlowArea")
		_:
			# 粒子特效配置（spark_* 一组键）：热更新，暂停中调整立即生效
			if key.ends_with("_spark_preset") or key.ends_with("_spark_emitter") \
					or key.ends_with("_spark_scaling") or key.ends_with("_spark_alpha") \
					or key.ends_with("_spark_emitter_scaling"):
				_reload_spark_config()

## 重新计算音符尺寸（根据比例系数）
func _recalculate_note_dimensions() -> void:
	var block_size_ratio = _read_block_size_ratio()
	var block_judge_ratio = _read_block_judge_ratio()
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
	_sync_spawn_config_to_core()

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

func clear_flow_area():
	# 清空核心序列与运行态（缓动 LUT/生成配置保留）
	_get_flow_core().ClearSequences()
	_flow_core_ready = false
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
	GLogger.info("Limit violated by note %d (limit=%d), playing retry animation" % [note_index, limit_mode], "FlowArea")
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
func _build_curve_lut(trans: int, ease_: int) -> PackedFloat32Array:
	var lut := PackedFloat32Array()
	lut.resize(_CURVE_LUT_SIZE)
	for i in _CURVE_LUT_SIZE:
		lut[i] = _note_fall_calculator.evaluate_curve_progress(float(i) / float(_CURVE_LUT_SIZE - 1), trans, ease_)
	return lut

## 处理 C# 核心本帧产出的事件：扁平数组 [kind, noteIndex, ...]，按顺序回写状态/触发特效
func _handle_core_events(events: PackedInt32Array) -> void:
	var i := 0
	var n: int = events.size()
	while i + 1 < n:
		var kind: int = events[i]
		var idx: int = events[i + 1]
		i += 2
		match kind:
			EV_PASS:
				_on_core_pass(idx)
			EV_MISS_BLOCK:
				_on_core_miss_block(idx)
			EV_AUTO_LONG:
				_on_core_auto_long(idx)
			EV_LONG_TAIL_MISS:
				_on_core_long_tail_miss(idx)
			_:
				GLogger.error("Unknown FlowAreaCore event kind: %d" % kind, "FlowArea")

## 过线（Block/Slide）：滑块 hold-catch / AUTO 自动判定
func _on_core_pass(note_index: int) -> void:
	if _limit_fail_active:
		return
	var core := _get_flow_core()
	if core.GetFlags(note_index) & (F_JUDGED | F_REMOVED):
		return
	if core.GetType(note_index) == FlowNote.NoteType.Slide and _check_slide_stat(note_index):
		return
	if auto_mode:
		_auto_click(note_index)

## 漏击（Block/Slide 落出屏幕）
func _on_core_miss_block(note_index: int) -> void:
	if _limit_fail_active:
		return
	var core := _get_flow_core()
	if core.GetFlags(note_index) & (F_JUDGED | F_REMOVED):
		return
	if _should_limit_fail("Miss"):
		_begin_limit_fail(note_index)
	var note_type: int = core.GetType(note_index)
	_remove_note(note_index)
	note_judged.emit("Miss", "", note_type, 1.0, 0.0, core.GetLongId(note_index),
		maxf(0.0, core.GetDurMs(note_index)) / 1000.0)

## AUTO 模式长条到达起点：自动判定头部并按住
func _on_core_auto_long(note_index: int) -> void:
	if _limit_fail_active:
		return
	_auto_click(note_index)

## 长条尾部从未接住并落出屏幕
func _on_core_long_tail_miss(note_index: int) -> void:
	if _limit_fail_active:
		return
	if _get_flow_core().GetFlags(note_index) & F_TAIL_JUDGED:
		return
	_judge_long_tail(note_index, "Miss")
	_remove_note(note_index)

var _auto_hold_idx: int = 0
## AUTO 模式自动判定：
## - 点块/长条：按自然类型计分；
## - 滑块：完美滑块判定(only_perfect_slides)开启时按滑动触发（Slide，进入滑块衰减链）计分；
##   关闭时与手动点击滑块一致，按点块(Block)计分（固定倍率并重置滑块衰减链）。
func _auto_click(note_index: int):
	var core := _get_flow_core()
	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	var note_type: int = core.GetType(note_index)
	if note_type == FlowNote.NoteType.Long:
		_judge_note(note_index, false, _game_clock_ms)
		_hold_long_note(_auto_hold_idx + 666, note_index)
		_auto_hold_idx += 1
	elif note_type == FlowNote.NoteType.Slide and not only_perfect_slides:
		_judge_note(note_index, false, _game_clock_ms, FlowNote.NoteType.Block)
	else:
		_judge_note(note_index, false, _game_clock_ms)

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
		GLogger.warning("RemoveNote skipped invalid or removed index %d" % note_index, "FlowArea")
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
		if _get_flow_core().GetType(bn) == FlowNote.NoteType.Long:
			_hold_long_note(token, bn)
	else:
		%LaneEffect.light_lane(lane)

## 抬起某个轨道（键盘 / MIDI / 鼠标 / 手柄共用）
func _release_lane(token: int, lane: int) -> void:
	pressed_keys.erase(token)
	_handle_release(token, _get_realtime_position_ms(), lane)

# ========== 触摸/键盘判定 ==========

## 处理触摸按下
func _handle_press(touch_id: int, pos: Vector2, input_time_ms: float = NAN) -> void:
	var core := _get_flow_core()
	var judge_time_ms := _resolve_judge_time_ms(input_time_ms)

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
	var candidate_notes: Array = Array(core.CollectPressCandidates(lane_lo, lane_hi))
	if candidate_notes.is_empty():
		return

	var note_index := note_judger.find_best_note_index(pos, candidate_notes, note_judge_width, judge_mode)
	if note_index < 0:
		return

	var note_type: int = core.GetType(note_index)
	# 完美滑块模式：点击滑块不按点块判——仅当处于完美窗口内才以滑块(Perfect)计分，
	# 否则跳过本次点击（不判定其他音符）
	if only_perfect_slides and note_type == FlowNote.NoteType.Slide:
		if abs(core.GetStartMs(note_index) - judge_time_ms) > float(judge_windows["perfect"]):
			return
		if parent_node.play_mode:
			_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
		_judge_note(note_index, true, judge_time_ms, -1, "Perfect")
		return

	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	if note_type == FlowNote.NoteType.Slide:
		# 点击滑块按点块(Block)计分（固定倍率并重置滑块衰减链）
		_judge_note(note_index, true, judge_time_ms, FlowNote.NoteType.Block)
	else:
		_judge_note(note_index, true, judge_time_ms)
	if note_type == FlowNote.NoteType.Long:
		_hold_long_note(touch_id, note_index, pos.x)
	# 本次点击已触发限制失败：不再继续判定列内其它滑键
	if _limit_fail_active:
		return
	# 同时视为滑入轨道（rule 3）：接住列内其余已过线仍在 great 窗口的滑键
	# 完美滑块模式下滑键仅按滑动判定，点击不接
	if not only_perfect_slides:
		for lane in g["lanes"]:
			_judge_slides_entering_lane(lane, pos, judge_time_ms)

## 派发长条按住进度（按游玩时间归一化到长条起止区间）
func _emit_long_hold_progress(core: FlowAreaCore, note_index: int, time_ms: float) -> void:
	var start_ms: float = core.GetStartMs(note_index)
	var dur_ms: float = maxf(0.0, core.GetDurMs(note_index))
	var progress: float = 1.0
	if dur_ms > 0.0:
		progress = clampf((time_ms - start_ms) / dur_ms, 0.0, 1.0)
	long_hold_progress.emit(core.GetLongId(note_index), progress)

## 处理触摸松开 释放长条音符
func _handle_release(touch_id: int, input_time_ms: float = NAN, released_lane: int = -1) -> void:
	var judge_time_ms := _resolve_judge_time_ms(input_time_ms)

	# rule 4（抬手 = 滑出轨道）：判定当前轨道「未过线但在 perfect 窗口内」的滑键。
	# 键盘抬手（released_lane >= 0）不参与：键盘点击滑键已即时判定，无触摸滑动逻辑
	if released_lane < 0 and check_slide_when_finger_up:
		_judge_slides_on_lift(touch_id, judge_time_ms)
	_clear_gesture(touch_id)

	if touch_id not in active_holds:
		return

	var core := _get_flow_core()
	var note_index: int = active_holds[touch_id]
	core.ClearHeld(note_index)
	_emit_long_hold_progress(core, note_index, judge_time_ms)

	# 中途松开按距结束的提前量判尾——不超过 Good 窗口视为接住尾部，
	# 按偏差落入 Perfect/Great/Good；超出 Good 窗口才计 Miss（计入评分与 combo，断开即断 combo）。
	# 已到结束时刻但 _process 尚未结算的同帧竞态按完整按住处理，补尾部 Perfect 判定
	var long_end_time = core.GetStartMs(note_index) + max(0.0, core.GetDurMs(note_index))
	if not (core.GetFlags(note_index) & F_TAIL_JUDGED):
		if _game_clock_ms < long_end_time:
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
		else:
			_emit_long_hold_progress(core, note_index, long_end_time)
			_judge_long_tail(note_index, "Perfect")

	# 移除音符
	_remove_note(note_index)
	active_holds.erase(touch_id)

# 处理触摸拖动
func _handle_touch_drag(touch_id: int, pos: Vector2) -> void:
	if touch_id not in active_holds:
		return
	var note_index: int = active_holds[touch_id]
	if not _get_flow_core().DragHeldLong(note_index, touch_id, pos.x):
		return
	_snapshot_dirty = true
	_note_drawer.request_redraw()

# 按住长条音符
# 注意：调用方负责在调用此函数之前已通过 _judge_note() 完成判定
func _hold_long_note(touch_id: int, note_index: int, press_x: float = NAN) -> void:
	# 限制失败演出期间不再接管长条按住
	if _limit_fail_active:
		return
	_get_flow_core().HoldLong(note_index, touch_id, press_x)
	active_holds[touch_id] = note_index

# ========== 滑键滑动判定（事件驱动模型 rule 2/3/4） ==========

## 结束触点手势（抬起时调用）
func _clear_gesture(touch_id: int) -> void:
	_gestures.erase(touch_id)

## 以 Slide 类型判定一个滑键（进入滑块衰减链）
## 滑动事件（rule 2/3/4）与 rule 1 点按的「视为滑入」均走此入口
func _judge_slide_as_slide(note_index: int, judge_time_ms: float) -> void:
	if _get_flow_core().GetFlags(note_index) & (F_JUDGED | F_REMOVED | F_HELD):
		return
	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
	_judge_note(note_index, false, judge_time_ms)

## rule 3 滑入：判定该轨道已过线但仍在 great 窗口内的滑键（仅本轨道，不扫相邻轨）
func _judge_slides_entering_lane(lane: int, pos: Vector2, judge_time_ms: float) -> void:
	var core := _get_flow_core()
	var great := float(judge_windows["great"])
	var slides: PackedInt32Array = core.FindSlidesInStartRange(lane, pos.x, note_judge_width * 0.5,
		judge_time_ms - great, judge_time_ms, true, true)
	for note_index in slides:
		_judge_slide_as_slide(note_index, judge_time_ms)

## rule 4 滑出/抬手：判定该轨道未过线但在 perfect 窗口内的滑键（仅本轨道，不扫相邻轨）
func _judge_slides_exiting_lane(lane: int, pos: Vector2, judge_time_ms: float) -> void:
	var core := _get_flow_core()
	var perfect := float(judge_windows["perfect"])
	var slides: PackedInt32Array = core.FindSlidesInStartRange(lane, pos.x, note_judge_width * 0.5,
		judge_time_ms, judge_time_ms + perfect, false, true)
	for note_index in slides:
		_judge_slide_as_slide(note_index, judge_time_ms)

## 手指拖动：覆盖轨道集合差集触发 rule 3/4（新进入=滑入，退出=滑出）
func _handle_slide_drag(touch_id: int, pos: Vector2, input_time_ms: float = NAN) -> void:
	if not _gestures.has(touch_id):
		return
	var judge_time_ms := _resolve_judge_time_ms(input_time_ms)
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
## 返回是否被判定。由核心过线事件分支调用，每音符仅触发一次
func _check_slide_stat(note_index: int) -> bool:
	var core := _get_flow_core()
	var lane: int = core.GetLane(note_index)
	# 键盘：对应轨道有按键被按住 → 过线接住
	for keycode in pressed_keys:
		if pressed_keys[keycode] == lane:
			if parent_node.play_mode:
				_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, note_index)
			if only_perfect_slides:
				_judge_note(note_index, false, core.GetStartMs(note_index), -1, "Perfect")
			else:
				_judge_note(note_index)
			return true

	# 触摸 hold-catch（rule 2）：手指覆盖音符所在轨道即接住
	for candidate_touch_id in touch_positions:
		if not _gestures.has(candidate_touch_id):
			continue
		if not lane in _finger_lanes(touch_positions[candidate_touch_id].x):
			continue
		_judge_slide_as_slide(note_index, _game_clock_ms)
		return true
	return false

## 抬手判定：判定当前所在轨道「未过线但在 perfect 窗口内」的滑键（含原地抬手）
## 由「抬手时判定滑块」设置控制的入口（_handle_release 中调用）
func _judge_slides_on_lift(touch_id: int, input_time_ms: float = NAN) -> void:
	if not _gestures.has(touch_id):
		return
	var g: Dictionary = _gestures[touch_id]
	var judge_time_ms := _resolve_judge_time_ms(input_time_ms)
	# 抬手即判定所在轨道未过线但在完美窗口内的滑键（含原地抬手）
	for lane in _finger_lanes(g["last_pos"].x):
		_judge_slides_exiting_lane(lane, g["last_pos"], judge_time_ms)

## 键盘模式专用：在指定轨道范围内查找最合适的音符并完成判定
## 触摸模式请使用 _handle_press()（通过 NoteJudger 实现）
## 键盘没有点击坐标，判定方式按 judge_mode 解释：
##   最临近           → 选离判定线最近的音符（等效于"以判定线为点击点"）
##   最佳时机(先现先判) → 选最靠近底部（note_y 最大）的音符
## 返回判定的 seq 索引（-1=未判定）
func judge_note_at_lane(lane_l: int, lane_r: int, input_time_ms: float = NAN) -> int:
	var core := _get_flow_core()
	var best_note: int = core.FindBestLaneNote(lane_l, lane_r, judge_mode, _judge_line_y)
	if best_note < 0:
		return best_note
	if parent_node.play_mode:
		_manual_off_scheduler.trigger_from_sequence(ServiceHub.keys, best_note)
	var note_type: int = core.GetType(best_note)
	# 完美滑块模式：点击滑块不按点块判——仅处于完美窗口内以滑块(Perfect)计分，否则跳过本次点击
	if only_perfect_slides and note_type == FlowNote.NoteType.Slide:
		var eff_time := _resolve_judge_time_ms(input_time_ms)
		if abs(core.GetStartMs(best_note) - eff_time) > float(judge_windows["perfect"]):
			return -1
		_judge_note(best_note, true, input_time_ms, -1, "Perfect")
	elif note_type == FlowNote.NoteType.Slide:
		# 键盘点击滑块按点块(Block)计分（重置滑块衰减链）；与滑过接住（Slide 计分）路径互斥
		_judge_note(best_note, true, input_time_ms, FlowNote.NoteType.Block)
	else:
		_judge_note(best_note, true, input_time_ms)
	return best_note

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

## 核心判定入口：note_index 为 seq 索引
func _judge_note(note_index: int, trigger_vibration: bool = false, input_time_ms: float = NAN,
		block_type_override: int = -1, result_override: String = ""):
	# 限制失败演出期间不再接受新判定（同帧后续判定也不处理）
	if _limit_fail_active:
		return
	var core := _get_flow_core()
	if not core.MarkJudged(note_index):
		return

	# input_time_ms 来自 _get_realtime_position_ms() 或 note.start_time（与统一游玩钟同坐标系）
	var judge_time_ms := _resolve_judge_time_ms(input_time_ms)
	var time_diff = core.GetStartMs(note_index) - judge_time_ms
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
	var note_type: int = core.GetType(note_index)
	# NoteType 与 BlockType 已统一同名同值；点击滑块时 override 为 Block（按点块计分）
	var block_type: int = block_type_override if block_type_override >= 0 else note_type
	var hit_pos := Vector2(core.GetCenterX(note_index), core.GetCenterY(note_index))

	# 游玩限制：命中后闪烁失败音符所在轨道（音符本身按正常流程回收）
	if _should_limit_fail(result):
		_begin_limit_fail(note_index)

	note_judged.emit(result, "%s%.1f ms" % ["+" if time_diff>=0 else "", time_diff],
		block_type, timing_sec, signed_offset_sec, core.GetLongId(note_index),
		maxf(0.0, core.GetDurMs(note_index)) / 1000.0)
	if trigger_vibration:
		_trigger_touch_vibration()
	if note_type != FlowNote.NoteType.Long:
		_remove_note(note_index)

	# 特效（轨道光束颜色与音符一致：交替轨道颜色开启时按轨道色点亮）
	%LaneEffect.light_lane(core.GetLane(note_index), core.GetColor(note_index))

	var preset = spark_presets.get(result, "")
	var emitter = spark_emitters.get(result, "")
	if (not preset.is_empty() or not emitter.is_empty()) and note_type != FlowNote.NoteType.Long and hit_pos != Vector2.ZERO:
		_generate_particle(result, hit_pos)

## 长条尾部判定（双判定模型的第二次判定）：
## 持续按完整个长条 = Perfect；临近结束提前松手且距结束不超过 Good 窗口时按偏差判定；
## 超出该窗口的中途断开 / 从未击打而落出屏幕 = Miss。
## 与首判同级计入评分、combo 与准度；block_type 恒为 Long，long_duration_sec 供尾判按持续时间计分。
## timing_sec: 偏差绝对值（秒），缺省按 Miss=1.0 / 其他=0.0
## signed_offset_sec: 带符号偏差（秒，>0 = Early），用于 Early/Late 统计与偏移显示
## 同一长条仅判定一次（F_TAIL_JUDGED 守卫），调用方负责随后的移除/清场。
func _judge_long_tail(note_index: int, result: String, timing_sec: float = -1.0,
		signed_offset_sec: float = 0.0) -> void:
	var core := _get_flow_core()
	if not core.MarkTailJudged(note_index):
		return
	if timing_sec < 0.0:
		timing_sec = 1.0 if result == "Miss" else 0.0
	var offset := ""
	if result != "Miss" and signed_offset_sec != 0.0:
		offset = "%s%.1f ms" % ["+" if signed_offset_sec > 0.0 else "", signed_offset_sec * 1000.0]
	note_judged.emit(result, offset, FlowNote.NoteType.Long, timing_sec, signed_offset_sec, core.GetLongId(note_index),
		maxf(0.0, core.GetDurMs(note_index)) / 1000.0)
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

## 同步当前游玩时间（毫秒）：PlayView 每帧传入统一游玩钟，渲染与判定共用同一口径
func set_current_time(time_ms: float) -> void:
	_game_clock_ms = time_ms

## 判定入口的当前时间（每帧由 PlayView 同步，同帧内所有判定入口一致）
func _get_realtime_position_ms() -> float:
	return _game_clock_ms

## 判定入口时间缺省时跟随统一游玩钟；显式传入的预卷负时间必须原样保留。
func _resolve_judge_time_ms(input_time_ms: float = NAN) -> float:
	return _get_realtime_position_ms() if is_nan(input_time_ms) else input_time_ms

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
	_manual_off_scheduler.process(_game_clock_ms)

	# 由核心推进生成/位置计算/过线漏击事件
	if _flow_core_ready and _flow_core != null:
		var events: PackedInt32Array = _flow_core.UpdateFrame(_game_clock_ms, note_generation_lead_time,
			auto_mode, _note_fall_pre_ms, _note_fall_speed, _after_speed_px_per_ms_inv,
			_judge_line_y, _note_fall_distance, _cached_viewport_height, _long_connect_center,
			_invalid_window_ms)
		_handle_core_events(events)
		_snapshot_dirty = true

	# 位置已更新，通知批量绘制器重绘
	if has_active_notes():
		_note_drawer.request_redraw()

	# 本帧中途触发限制失败：交给演出流程，跳过按住长条的收尾判定
	if _limit_fail_active:
		return

	# 更新长条音符的按住进度和显示
	var core := _get_flow_core()
	for touch_id in active_holds.keys():
		var note_index: int = active_holds[touch_id]
		if not (core.GetFlags(note_index) & F_HELD):
			continue
		var long_end_time = core.GetStartMs(note_index) + max(0.0, core.GetDurMs(note_index))
		if _game_clock_ms >= long_end_time:
			_emit_long_hold_progress(core, note_index, long_end_time)
			# 长条双判定：持续按完整个长条 = 尾部 Perfect（计入评分与 combo，类比尾部 Slide）
			_judge_long_tail(note_index, "Perfect")
			if not spark_presets.get("Perfect", "").is_empty() or not spark_emitters.get("Perfect", "").is_empty():
				_generate_particle("Perfect", Vector2(core.GetCenterX(note_index), core.GetTailCenterY(note_index)))
			_remove_note(note_index)
			active_holds.erase(touch_id)
		else:
			_emit_long_hold_progress(core, note_index, _game_clock_ms)
