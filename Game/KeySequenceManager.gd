## 键序列管理器（薄封装）
## 完整算法与输出存储已迁移到 C# KeySequenceCore；本节点只保留：
##   - 配置加载 / 单任务槽 / 全量生成 / 缓存
##   - 向 GDScript 消费方（PlayView/FlowArea/ManualNoteOffScheduler/PlaybackDisplay）暴露 C# 输出的只读访问器
## 输出（game sequences / 背景 / 手动 / 自动）全部以紧凑平行数组存放于 C#，消除 GDScript 数万对象开销
class_name KeySequenceManager
extends Node

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "KeySequenceManager"
const SERVICE_DEPS := ["ChartDB", "DataMGR"]

## 单例实例
static var instance: KeySequenceManager

## 块类型枚举（与 ScoreCalculator.BlockType / FlowNote.NoteType 保持同名同值）
enum BlockType {
	Block = 0,  # 点块（duration <= short_block_threshold）
	Slide = 1,  # 滑块（duration <= instant_block_threshold）
	Long = 2    # 长条（duration > short_block_threshold，需按住）
}

## ========== 屏幕/键位 ==========
var screen_width: float = 1920.0
var key_width: float = 40.0

## ========== 键生成配置参数 ==========
var lane_count: int = 12
var density_cap_per_sec: int = 8
var instant_block_threshold: float = 0.2
var short_block_threshold: float = 1.0
var min_tap_interval: float = 1.0
var cooldown_seconds: float = 2.0
var max_touch_move_velocity: float = 300.0
var max_touch_count: int = 2
var generate_instant_connect: bool = true
var generate_short_connect: bool = true
var max_instant_connect_seconds: float = 1.0
var min_block_spacing: int = 1
var near_note_slide_window_seconds: float = 0.0
var hand_model_enabled: bool = true
# 长条时长调整（生成设置）：时间上限（秒，<=0 不限制）+ 长度缩放倍率（1.0 = 不缩放）。
# 语义与生效顺序见 C# KeySequenceCore.SetLongDurationPolicy：先缩放、后钳上限，仅影响 Long。
var long_max_time: float = 0.0
var long_length_scaling: float = 1.0

## ========== C# 核心与运行态 ==========
var _core: KeySequenceCore = null
var _cache_key: String = ""
## 与当前 C# 输出严格对应的一份生成输入快照。只由成功生成该输出的一方写入；
## ReplayRecorder 在开局读取，不能回读之后可能变化的全局配置。
var _output_snapshot: Dictionary = {}
## 单任务槽（唯一 join 点见 _finalize_task；多等待方只轮询槽）
var _generate_task_id: int = -1

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
		return
	add_to_group("singleton")
	_load_config_parameters()
	EvtBus.config_changed.connect(_on_config_changed)

func set_screen_size(width: float) -> void:
	screen_width = width

func _get_core() -> KeySequenceCore:
	if _core == null:
		_core = KeySequenceCore.new()
	return _core

## 捕获当前生成配置快照（主线程调用，随任务一起传入 worker；避免排队期间配置变化
## 导致 worker 用新配置生成序列却写回旧 cache_key，后续命中旧键时拿到错轨道的谱面）
func _capture_config() -> Dictionary:
	return {
		"lane_count": lane_count,
		"density_cap_per_sec": density_cap_per_sec,
		"instant_block_threshold": instant_block_threshold,
		"short_block_threshold": short_block_threshold,
		"min_tap_interval": min_tap_interval,
		"cooldown_seconds": cooldown_seconds,
		"max_touch_move_velocity": max_touch_move_velocity,
		"max_touch_count": max_touch_count,
		"generate_instant_connect": generate_instant_connect,
		"generate_short_connect": generate_short_connect,
		"max_instant_connect_seconds": max_instant_connect_seconds,
		"min_block_spacing": min_block_spacing,
		"near_note_slide_window_seconds": near_note_slide_window_seconds,
		"hand_model_enabled": hand_model_enabled,
		"key_width": key_width,
		"screen_width": screen_width,
		"long_max_time": long_max_time,
		"long_length_scaling": long_length_scaling,
	}

func _make_generation_snapshot(midi_id: String, chart_path: String,
		enabled_indices: PackedInt32Array, cache_key: String, config: Dictionary,
		timebase: int, bpm_timeline_data: Array) -> Dictionary:
	var indices: Array[int] = []
	for index in enabled_indices:
		indices.append(int(index))
	var timeline: Array[Dictionary] = []
	for entry in bpm_timeline_data:
		timeline.append({
			"tick": int(entry.get("tick", 0)),
			"bpm": float(entry.get("bpm", 120.0)),
		})
	return {
		"midiId": midi_id,
		"chartPath": chart_path,
		"cacheKey": cache_key,
		"config": config.duplicate(true),
		"enabledIndices": indices,
		"timebase": timebase if timebase > 0 else 480,
		"bpmTimeline": timeline,
	}

## 当前输出序列对应的生成输入快照。返回深拷贝，调用方不能污染缓存状态。
func get_current_generation_snapshot() -> Dictionary:
	return _output_snapshot.duplicate(true)

## 当前已生成输出序列的指纹；与回放头里的生成快照共同锁定本局实际游玩谱面。
func get_current_chart_fingerprint() -> String:
	if _output_snapshot.is_empty() or _core == null or _core.GameSeqCount <= 0:
		return ""
	var config: Dictionary = _output_snapshot.get("config", {})
	if not config.has("lane_count"):
		return ""
	return _core.GetChartFingerprint(int(config["lane_count"]))

## 诊断用：导出当前输出谱面音符数组（与桌面复算工具同格式）。仅本地诊断开关开启时调用。
func dump_current_chart_array(path: String) -> bool:
	if _core == null or _output_snapshot.is_empty():
		GLogger.warning("回放谱面诊断导出跳过: 核心或输出快照未就绪", "KeySequenceManager")
		return false
	var config: Dictionary = _output_snapshot.get("config", {})
	if not config.has("lane_count"):
		GLogger.warning("回放谱面诊断导出跳过: 输出快照缺少 lane_count", "KeySequenceManager")
		return false
	if _core.GameSeqCount <= 0:
		GLogger.warning("回放谱面诊断导出跳过: 输出谱面为空", "KeySequenceManager")
		return false
	return _core.DumpChartArray(path, int(config["lane_count"]))

func get_runtime_diagnostic_json() -> String:
	if _core == null:
		return ""
	return _core.GetRuntimeDiagnosticJson()

## 将快照配置 + 时间参数写入 C# 核心（worker 线程调用；每次运行前应用）
func _configure_core(core: KeySequenceCore, config: Dictionary, timebase: int, bpm_timeline_data: Array) -> void:
	core.Configure(int(config["lane_count"]), int(config["density_cap_per_sec"]),
		float(config["instant_block_threshold"]), float(config["short_block_threshold"]),
		float(config["min_tap_interval"]), float(config["cooldown_seconds"]),
		float(config["max_touch_move_velocity"]), int(config["max_touch_count"]),
		bool(config["generate_instant_connect"]), bool(config["generate_short_connect"]),
		float(config["max_instant_connect_seconds"]), int(config["min_block_spacing"]),
		bool(config["hand_model_enabled"]), float(config["key_width"]), float(config["screen_width"]))
	# 长条时长调整策略（时间上限 + 长度缩放）单独下发：Configure 形参已很长，且这两项
	# 有安全默认（不限制/不缩放），漏调不影响既有行为
	core.SetLongDurationPolicy(float(config["long_max_time"]), float(config["long_length_scaling"]))
	core.SetNearNoteSlideWindow(float(config["near_note_slide_window_seconds"]))
	var bpm_ticks := PackedInt32Array()
	var bpm_values := PackedFloat32Array()
	for e in bpm_timeline_data:
		bpm_ticks.append(int(e.get("tick", 0)))
		bpm_values.append(float(e.get("bpm", 120.0)))
	core.SetMidiTimeParameters(timebase if timebase > 0 else 480, bpm_ticks, bpm_values)

## ========== 单任务槽 ==========
## join 指定任务并清空槽（幂等：仅当该任务仍是当前槽任务时 join + 清槽）
func _finalize_task(task_id: int) -> void:
	if task_id == -1:
		return
	if _generate_task_id == task_id:
		WorkerThreadPool.wait_for_task_completion(task_id)
		_generate_task_id = -1

func _launch_generate_task(run: Callable) -> int:
	while _generate_task_id != -1:
		# 槽内任务已完成但消费者被中断/放弃未 finalize：就地释放，避免后续生成永久等待槽
		if WorkerThreadPool.is_task_completed(_generate_task_id):
			_generate_task_id = -1
			break
		await Engine.get_main_loop().process_frame
	# high_priority=true：这是"用户正盯着等结果"的交互任务，不能排在大批量后台任务后面
	var task_id := WorkerThreadPool.add_task(run, true, "KSM generate_keys")
	_generate_task_id = task_id
	return task_id

func await_generate_keys(task_id: int) -> void:
	if task_id == -1:
		return
	while not WorkerThreadPool.is_task_completed(task_id):
		await Engine.get_main_loop().process_frame
	_finalize_task(task_id)
	while _generate_task_id != -1:
		await Engine.get_main_loop().process_frame

## ========== 键序列生成（worker 线程）==========
## chart_path: MIDI 文件路径（= C# MidiCore 解析缓存的键）。
## SOA 数组不再跨语言传入：C# 直读自己的解析缓存（MidiCore.TryGetSoa），
## 省掉每次生成都把 6 条 PackedInt32Array 拷进拷出。
func _run_generate(chart_path: String, enabled_indices: PackedInt32Array,
		cache_key: String, config: Dictionary, timebase: int, bpm_timeline_data: Array,
		snapshot: Dictionary) -> void:
	var core := _get_core()
	_configure_core(core, config, timebase, bpm_timeline_data)
	if not core.RunGenerateGatherFromPath(chart_path, enabled_indices):
		GLogger.error("键序列生成失败: MidiCore 缺少解析缓存 %s" % chart_path, "KeySequenceManager")
		_cache_key = ""
		_output_snapshot = {}
		return
	_cache_key = cache_key
	_output_snapshot = snapshot
	GLogger.debug("键序列生成完成: seq=%d" % core.GameSeqCount, "KeySequenceManager")

func _build_cache_key(midi_id: String, enabled_indices: PackedInt32Array, config: Dictionary) -> String:
	# 自定义 Godot 构建的 PackedInt32Array 无 hash()；用手动滚动哈希（确定性，同内容必同键）
	var h: int = 2166136261
	for i in enabled_indices.size():
		h = (h * 16777619) ^ (enabled_indices[i] & 0xFFFFFFFF)
	# 配置指纹进 cache_key：生成参数变更（轨道数/阈值/冷却等）后旧缓存必须整体失效，
	# 否则同 midi + 同启用子集仍命中旧配置的过期序列；指纹与随任务传入的快照出自同一份配置，
	# 保证缓存键与输出序列的生成参数严格一致
	return _config_fingerprint(config) + "|" + midi_id + str(h)

## 生成参数指纹（cache_key 组成部分）：任一生成相关配置变更即视为全新缓存域
func _config_fingerprint(config: Dictionary) -> String:
	return "%d_%d_%d_%d_%.4f_%.4f_%.4f_%.4f_%.4f_%d_%d_%.4f_%d_%.2f_%.1f_%.4f_%.4f_%s" % [
		config["lane_count"], config["density_cap_per_sec"], config["max_touch_count"],
		config["min_block_spacing"], config["instant_block_threshold"],
		config["short_block_threshold"], config["min_tap_interval"],
		config["cooldown_seconds"], config["max_touch_move_velocity"],
		int(config["generate_instant_connect"]), int(config["generate_short_connect"]),
		config["max_instant_connect_seconds"], int(config["hand_model_enabled"]),
		config["key_width"], config["screen_width"],
		config["long_max_time"], config["long_length_scaling"],
		config["near_note_slide_window_seconds"]
	]

## 启动键序列生成（WorkerThreadPool 后台线程），返回 task_id
## chart_path: MIDI 文件路径（C# 解析缓存键，C# 直读数组，不再传 SOA arrays）
## enabled_indices: 启用子集的 SOA 索引（PackedInt32Array，升序；来自 MidiCore.GetEnabledIndices/GetAllIndices）
## 返回约定：-1=无启用音符或命中缓存（直接完成）；>=0=独立启动的任务，须经 await_generate_keys 等待完成
func generate_keys_async(chart_path: String, enabled_indices: PackedInt32Array,
		midi_id: String = "", timebase: int = -1, bpm_timeline_data: Array = []) -> int:
	if enabled_indices.is_empty() or chart_path.is_empty():
		_get_core().ClearOutput()
		_cache_key = ""
		_output_snapshot = {}
		return -1
	var packed: PackedInt32Array = enabled_indices.duplicate()
	var config := _capture_config()
	var cache_key := _build_cache_key(midi_id, packed, config)
	var snapshot := _make_generation_snapshot(
		midi_id, chart_path, packed, cache_key, config, timebase, bpm_timeline_data
	)
	# 命中缓存：直接复用 C# 已保存输出，无需重新生成
	if cache_key == _cache_key and _get_core().GameSeqCount > 0:
		# 槽内若有进行中任务，其完成时会覆盖共享输出与 _cache_key：
		# 此时不能再当命中直接返回（命中方可能读到该任务刚写出的其他键序列），
		# 降级为 miss 重新排队生成本键，等槽释放后产出正确输出
		if _generate_task_id != -1:
			return await _launch_generate_task(func():
				_run_generate(chart_path, packed, cache_key, config, timebase,
					bpm_timeline_data, snapshot)
			)
		_output_snapshot = snapshot
		GLogger.debug("键序列生成命中缓存: seq=%d" % _get_core().GameSeqCount, "KeySequenceManager")
		return -1
	return await _launch_generate_task(func():
		_run_generate(chart_path, packed, cache_key, config, timebase, bpm_timeline_data, snapshot)
	)

## ========== C# 输出访问器（只读）==========
func seq_count() -> int:
	return _get_core().GameSeqCount if _core else 0
## 判定总数（结算总音符数）：长条计 2（头/尾各一次判定），点块/滑块计 1。
## 与 FlowArea.get_note_judgment_count 同口径，供 MidiView 音符量统计使用
func get_note_judgment_count() -> int:
	return _get_core().JudgmentCount if _core else 0
func seq_key_id(i: int) -> int: return _core.SeqKeyId(i)
func seq_pitch(i: int) -> int: return _core.SeqPitch(i)
func seq_start_ms(i: int) -> float: return _core.SeqStartMs(i)
func seq_dur_ms(i: int) -> float: return _core.SeqDurMs(i)
func seq_type(i: int) -> int: return _core.SeqType(i)
func seq_lane(i: int) -> int: return _core.SeqLane(i)

## 把当前输出序列直接构建到 FlowAreaCore（静态序列由 C# 持有，GDScript 不再保存快照）
func build_flow_core(core: FlowAreaCore, target_lane_count: int, connect_lines: bool) -> void:
	if core == null:
		return
	_get_core().BuildFlowAreaCore(core, target_lane_count, connect_lines)

## 批量快照（SOA 整条数组）：FlowArea.build_seq_data 用。
## 逐 index 访问器每次跨 C#/GDScript 边界约 17us，506 音符 × 5 次 ≈ 35ms 整帧冻结；
## 整条数组一次 marshal 后由 GDScript 纯内存循环填平行数组。
## 返回空字典 = 核心不可用（调用方回退逐 index）。
func seq_snapshot() -> Dictionary:
	var core = _get_core()
	if core == null or core.GameSeqCount <= 0:
		return {}
	return {
		"start": core.SnapshotStartMs(),
		"dur": core.SnapshotDurMs(),
		"lane": core.SnapshotLane(),
		"pitch": core.SnapshotPitch(),
		"type": core.SnapshotType(),
	}

## 输入（enabled 子集）音符访问器
func input_pitch_at(i: int) -> int: return _core.InputPitchAt(i)
func input_velocity_at(i: int) -> int: return _core.InputVelocityAt(i)
func input_track_at(i: int) -> int: return _core.InputTrackAt(i)
func input_channel_at(i: int) -> int: return _core.InputChannelAt(i)
func input_start_tick_at(i: int) -> int: return _core.InputStartTickAt(i)

## 分类访问器（manual/auto/背景 索引均指向 enabled 输入数组）
func manual_count() -> int: return _core.ManualCount
func manual_at(i: int) -> int: return _core.ManualAt(i)
func auto_count() -> int: return _core.AutoCount
func auto_at(i: int) -> int: return _core.AutoAt(i)
func bg_count() -> int: return _core.BgNoteCount
func bg_at(i: int) -> int: return _core.BgNoteAt(i)

## ========== 配置 ==========
func _validate_min_block_spacing(value: int) -> int:
	return 1 if (value < 0 or value >= lane_count) else value

func _validate_nonnegative_time(value: float) -> float:
	return value if is_finite(value) and value > 0.0 else 0.0

func _load_config_parameters() -> void:
	var cfg = ServiceHub.config
	lane_count = clampi(cfg.get_int("lane_count", 12), 1, ConfigParser.MAX_LANE_COUNT)
	instant_block_threshold = maxf(0.0, cfg.get_float("instant_block_max_time", 0.2))
	short_block_threshold = maxf(0.0, cfg.get_float("short_block_max_time", 1.0))
	max_touch_count = maxi(0, cfg.get_int("max_simultaneous_blocks", 2))
	min_tap_interval = maxf(0.0, cfg.get_float("min_tap_interval", 1.0))
	cooldown_seconds = maxf(0.0, cfg.get_float("min_touch_cooldown_time", 2.0))
	max_touch_move_velocity = maxf(0.0, cfg.get_float("max_touch_move_speed", 300.0))
	density_cap_per_sec = maxi(0, cfg.get_int("max_block_coalesce_time", 8))
	min_block_spacing = _validate_min_block_spacing(cfg.get_int("min_block_spacing", 1))
	near_note_slide_window_seconds = _validate_nonnegative_time(
		cfg.get_float("near_note_slide_window_seconds", 0.0))
	# 长条时长调整：时间上限（秒，<=0 不限制）；长度缩放存的是百分比，内部换算为倍率并钳到
	# (0, 1]——设置项取值范围为小于等于 100%（100 = 不缩放），手改配置 >100 也不允许拉长
	long_max_time = max(0.0, cfg.get_float("long_block_max_time", 0.0))
	long_length_scaling = clampf(cfg.get_float("long_block_length_scaling", 100.0) / 100.0, 0.01, 1.0)
	generate_short_connect = cfg.get_bool("generate_short_connect", true)
	generate_instant_connect = cfg.get_bool("generate_instant_connect", true)
	max_instant_connect_seconds = maxf(0.0, cfg.get_float("instant_connect_max_time", 1.0))
	key_width = clampf(cfg.get_float("block_size", key_width), 0.1, 100.0)
	var keyboard_mode = cfg.get_int("keyboard_mode", 0) == 1
	if keyboard_mode:
		max_touch_move_velocity = 999999.0
		hand_model_enabled = false
		var lanes: int = ConfigParser.parse_lane_bindings(
			cfg.get_string("keyboard_mode_keys", "A,S,D,F,J,K,L,;")).size()
		if lanes > 0:
			lane_count = lanes

## 配置变更：清除缓存并要求重新生成
## 只按 key 分派 —— 配置键全局唯一，所以这里不需要（也不该）知道某项在 ini 的哪个 section，
## 设置页重新分组不会再让这段代码失效。
func _on_config_changed(key: String, value: Variant) -> void:
	_cache_key = ""
	match key:
		# 生成规则与轨道几何：音符什么时候存在、能同时点多快
		"lane_count":
			# 键盘模式轨道数由键位数量决定，配置里的 lane_count 不生效
			if ServiceHub.config.get_int("keyboard_mode", 0) == 0:
				lane_count = clampi(int(value), 1, ConfigParser.MAX_LANE_COUNT)
		"instant_block_max_time":
			instant_block_threshold = maxf(0.0, float(value))
		"short_block_max_time":
			short_block_threshold = maxf(0.0, float(value))
		"max_simultaneous_blocks":
			max_touch_count = maxi(0, int(value))
		"min_tap_interval":
			min_tap_interval = maxf(0.0, float(value))
		"min_touch_cooldown_time":
			cooldown_seconds = maxf(0.0, float(value))
		"max_touch_move_speed":
			if ServiceHub.config.get_int("keyboard_mode", 0) == 0:
				max_touch_move_velocity = maxf(0.0, float(value))
		"max_block_coalesce_time":
			density_cap_per_sec = maxi(0, int(value))
		"long_block_max_time":
			long_max_time = max(0.0, float(value))
		"long_block_length_scaling":
			long_length_scaling = clampf(float(value) / 100.0, 0.01, 1.0)
		"generate_short_connect":
			generate_short_connect = ConfigManager.parse_bool(value, true)
		"generate_instant_connect":
			generate_instant_connect = ConfigManager.parse_bool(value, true)
		"instant_connect_max_time":
			max_instant_connect_seconds = maxf(0.0, float(value))
		"min_block_spacing":
			min_block_spacing = _validate_min_block_spacing(int(value))
		"near_note_slide_window_seconds":
			near_note_slide_window_seconds = _validate_nonnegative_time(float(value))
		# 输入与读谱几何
		"keyboard_mode":
			var km = int(value) == 1
			if km:
				max_touch_move_velocity = 999999.0
				hand_model_enabled = false
				var lanes: int = ConfigParser.parse_lane_bindings(
					ServiceHub.config.get_string("keyboard_mode_keys", "A,S,D,F,J,K,L,;")).size()
				if lanes > 0:
					lane_count = lanes
			else:
				max_touch_move_velocity = maxf(0.0, ServiceHub.config.get_float("max_touch_move_speed"))
				hand_model_enabled = true
				lane_count = clampi(ServiceHub.config.get_int("lane_count", 12), 1, ConfigParser.MAX_LANE_COUNT)
		"keyboard_mode_keys":
			if ServiceHub.config.get_int("keyboard_mode", 0) == 1:
				var lanes: int = ConfigParser.parse_lane_bindings(str(value)).size()
				if lanes > 0:
					lane_count = lanes
		"block_size":
			key_width = clampf(float(value), 0.1, 100.0)

## 清空 C# 输出与缓存（PlayView/离开 MidiList 项时调用，释放常驻）
func clear_sequences() -> void:
	if _core:
		_get_core().ClearOutput()
	_cache_key = ""
