## 日志系统
## 用于统一的日志记录和调试输出
##
## 线程模型（生产者 / 消费者）：
##   任意线程调用 info/debug/... → 格式化 + 入队 + sem.post（微秒级）
##   专职 writer 线程 → 排空队列 → print + store_line + flush（所有 IO 都在这里）
## 为什么：Android 上一次真实磁盘写（store_line + flush）实测 ~6ms；`print` 走 logcat
## 也是一次同步写。放主线程就是每几百毫秒一记 6ms 尖峰，对 16.6ms 帧预算直接掉帧。
## 注意：不能用信号/call_deferred 代替本线程 —— 信号默认同步直连，CONNECT_DEFERRED 与
## call_deferred 都靠 SceneTree::process 冲刷，而主循环正是后台被冻结的那一个。
class_name GameLogger
extends Node

## 日志级别
enum LogLevel {
	DEBUG = 0,
	INFO = 1,
	WARNING = 2,
	ERROR = 3
}

## 当前日志级别（低于此级别的日志会被忽略）
var current_level: LogLevel = LogLevel.DEBUG

## 是否输出到文件（_ready 后先等配置就绪再应用 save_log_file）
var log_to_file: bool = true
## save_log_file 配置是否已应用；单元测试直接 new() 不经过 _ready 时按已应用处理
var _file_setting_applied: bool = true
## 配置未就绪前暂存到内存的日志行，等开关确定后落盘或丢弃
var _deferred_file_lines: Array[String] = []
## 暂存上限，避免配置加载异常时无限占用内存
const _DEFERRED_FILE_LINES_LIMIT := 2000

## 是否输出到控制台
var log_to_console: bool = true

## 日志文件路径（会在 _ready 中初始化）
var log_file_path: String = ""

## 日志文件句柄。只允许两种持有者：writer 线程本身，或「writer 已停止」时的调用线程。
var _log_file: FileAccess = null

## 合并窗口：writer 被唤醒后先等这么久，把同一波日志攒成一次落盘，
## 否则一行一次 flush（高日志量时反而比原来更糟）。ERROR 级跳过本窗口。
const _COALESCE_MS := 30
## 合并窗口的切片粒度：停止线程时最坏只等这么久
const _COALESCE_SLICE_MS := 5

## 待写行（_mutex 保护）
var _pending: Array[String] = []
## 有待写 ERROR，writer 跳过合并窗口立即落盘
var _urgent := false

var _writer: Thread = null
var _writer_running := false
var _stop_writer := false
var _wake := Semaphore.new()

## 日志前缀表（Array 下标 = LogLevel 数值；刻意不用 Dictionary——该表会在任意线程的
## _log 里查，避开 Dictionary/StringName 查找是本类可被任意线程调用的前提之一）
var _level_prefixes := ["[DEBUG]", "[INFO]", "[WARN]", "[ERROR]"]

## 串行化队列状态与文件句柄归属
var _mutex := Mutex.new()

# ===== 内存环形缓冲（供实时日志面板读取） =====
# 【为什么放在这里】面板要能实时看到日志，但磁盘日志是 writer 线程攒批落盘的，
# 读文件既有延迟又要和写句柄抢，不适合每帧轮询。这里在入队同一把锁内维护一份
# 定长快照，面板只读它，不碰文件、不碰 writer 线程。
## 环形缓冲容量。超出后丢弃最旧的：内存占用可控，面板也不需要无限历史。
const RING_CAPACITY := 600
## 单条消息 / 调用栈的最大长度，避免一条巨型日志把面板撑爆
const RING_MESSAGE_LIMIT := 2000
const RING_STACK_LIMIT := 1600
## 序号：单调递增，面板按它做增量拉取（避免每帧全量重建列表）
var _ring: Array[Dictionary] = []
var _ring_seq: int = 0
## 主题：面板打开时的容错（GLogger 可能在极早期被调用）
var _main_thread_id: int = -1

func _ready() -> void:
	add_to_group("singleton")
	_main_thread_id = OS.get_thread_caller_id()
	# 配置加载前先不写盘：暂存待写行，等 Main 读取 save_log_file 后统一落盘或丢弃
	_file_setting_applied = false
	log_to_file = false
	_start_writer_thread()
	if EvtBus != null and not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)

## 初始化日志文件路径（含日期）并确保目录存在
func _init_log_path() -> void:
	if not log_to_file:
		return
	var date = Time.get_date_string_from_system()
	var logs_dir = PathHelper.get_logs_dir()  # 通过 PathHelper 获取平台自适应路径

	log_file_path = logs_dir.path_join("game_%s.log" % date)

	_ensure_log_directory()

## 自定义存储根生效后刷新日志路径（Logs/ 随存储根迁移）
## 关闭旧句柄，重新解析到当前存储根下的 Logs/ 目录并重建文件
func refresh_log_path() -> void:
	_stop_writer_thread()
	_mutex.lock()
	_close_file()
	log_file_path = ""
	if _file_setting_applied and log_to_file:
		_init_log_path()
	_mutex.unlock()
	_start_writer_thread()

## 首次读取配置后应用日志写盘开关：启用时补写启动期暂存日志，关闭时丢弃暂存
func apply_log_file_setting(enabled: bool) -> void:
	if _file_setting_applied:
		set_log_to_file(enabled)
		return
	_stop_writer_thread()
	_mutex.lock()
	var deferred := _deferred_file_lines.duplicate()
	_deferred_file_lines.clear()
	_mutex.unlock()
	_file_setting_applied = true
	log_to_file = enabled
	if enabled:
		_mutex.lock()
		_init_log_path()
		if _ensure_file_open():
			for line in deferred:
				_log_file.store_line(line)
			_log_file.flush()
		_mutex.unlock()
	_start_writer_thread()

## 运行时切换是否写盘：关闭时先排空队列并关闭当前日志句柄
func set_log_to_file(enabled: bool) -> void:
	if not _file_setting_applied:
		apply_log_file_setting(enabled)
		return
	if log_to_file == enabled:
		return
	_stop_writer_thread()
	log_to_file = enabled
	if enabled and log_file_path.is_empty():
		_mutex.lock()
		_init_log_path()
		_mutex.unlock()
	_start_writer_thread()

func _on_config_changed(key: String, value: Variant) -> void:
	if not _file_setting_applied:
		return
	if key == "save_log_file":
		set_log_to_file(_parse_enabled_value(value))
	elif key == "*":
		var config := ServiceHub.config
		if config != null:
			set_log_to_file(config.get_int("save_log_file", 1) != 0)

static func _parse_enabled_value(value: Variant) -> bool:
	if value is bool:
		return value
	if value is int or value is float:
		return value != 0
	var s := str(value).strip_edges().to_lower()
	return not (s.is_empty() or s == "0" or s == "false" or s == "off" or s == "no")

## 确保日志目录存在
func _ensure_log_directory() -> void:
	# 获取日志目录路径
	var log_dir = log_file_path.get_base_dir()
	
	# 使用 PathHelper 创建目录（兼容 Android 绝对路径）
	if not PathHelper.ensure_dir_exists(log_dir):
		push_error("Failed to create logs directory: %s" % log_dir)
		return
	
	# 确保日志文件存在，或者追加到现有文件
	if not FileAccess.file_exists(log_file_path):
		var file = FileAccess.open(log_file_path, FileAccess.WRITE)
		if file == null:
			push_error("Failed to create log file: %s" % log_file_path)
		else:
			file.store_line("=== Game Logger Started at %s ===" % Time.get_datetime_string_from_system())
			file.close()
	else:
		# 文件已存在，追加一个会话开始标记
		var file = FileAccess.open(log_file_path, FileAccess.READ_WRITE)
		if file:
			file.seek_end()
			file.store_line("\n=== New Session Started at %s ===" % Time.get_datetime_string_from_system())
			file.close()


## 调试日志
func debug(message: String, context: String = "") -> void:
	_log(LogLevel.DEBUG, message, context)

## 信息日志
func info(message: String, context: String = "") -> void:
	_log(LogLevel.INFO, message, context)

## 警告日志
func warning(message: String, context: String = "") -> void:
	_log(LogLevel.WARNING, message, context)

## 错误日志
func error(message: String, context: String = "") -> void:
	_log(LogLevel.ERROR, message, context)

## 只写内存缓冲、**不打印也不落盘**的专用入口（供 EngineLogBridge 使用）。
##
## 【为什么必须单独开一个入口】引擎级错误是通过 `OS.add_logger()` 的 `_log_error`
## 回调送进来的，而那次回调本身可能正发生在某个 `print` 内部。若这里再走
## `_log()`（末尾会 `print`），就会「print → 引擎 logger → 再 print」无限递归。
## 这里只入环形缓冲，从机制上断开回路，不依赖调用方自觉。
##
## level 用 LogLevel 数值；file/line/stack 由调用方解析好传入（引擎已给出位置）。
func record_engine(level: LogLevel, message: String, context: String, file: String,
		line: int, stack: String) -> void:
	if not log_to_console and not log_to_file:
		# 两者都关时 _log 会整条丢弃；缓冲也保持一致语义
		return
	var timestamp := Time.get_datetime_string_from_system()
	_mutex.lock()
	var entry := {
		"seq": _ring_seq,
		"time": timestamp,
		"level": int(level),
		"source": context,
		"message": message if message.length() <= RING_MESSAGE_LIMIT else message.substr(0, RING_MESSAGE_LIMIT) + "…",
		"count": 1,
		"engine": true,
	}
	_ring_seq += 1
	if not file.is_empty():
		entry["file"] = file
		entry["line"] = line
	if not stack.is_empty():
		var clipped := stack if stack.length() <= RING_STACK_LIMIT else stack.substr(0, RING_STACK_LIMIT) + "…"
		entry["stack"] = clipped
	# 与 _ring_append 相同的相邻合并规则，避免同一错误刷屏把有用信息挤掉
	var last_idx := _ring.size() - 1
	if last_idx >= 0:
		var last: Dictionary = _ring[last_idx]
		if int(last.get("level", -1)) == int(level) \
				and str(last.get("source", "")) == context \
				and str(last.get("message", "")) == str(entry["message"]):
			last["count"] = int(last.get("count", 1)) + 1
			last["time"] = timestamp
			last["seq"] = entry["seq"]
			_mutex.unlock()
			return
	_ring.append(entry)
	while _ring.size() > RING_CAPACITY:
		_ring.pop_front()
	_mutex.unlock()

## 内部日志实现（任意线程可调用；落到这里只做格式化 + 入队）
func _log(level: LogLevel, message: String, context: String = "") -> void:
	# 检查日志级别（锁外读取，int 赋值原子，无需保护）
	if level < current_level:
		return
	if not log_to_console and not log_to_file:
		return

	var timestamp = Time.get_datetime_string_from_system()
	var full_message = "%s %s [%s] %s" % [timestamp, _level_prefixes[level], context, message]

	_mutex.lock()
	_ring_append(level, timestamp, context, message)
	if not _file_setting_applied:
		_deferred_file_lines.append(full_message)
		if _deferred_file_lines.size() > _DEFERRED_FILE_LINES_LIMIT:
			_deferred_file_lines.pop_front()
	if _writer_running:
		_pending.append(full_message)
		if level >= LogLevel.ERROR:
			_urgent = true
		_mutex.unlock()
		_wake.post()
	else:
		# writer 未启动（_ready 之前 / 已停止）：退化为主线程直写，保证日志不丢。
		# 【必须先解锁】`_emit_sync` 内部会 `print`，而 print 会**同步**回调到
		# EngineLogBridge._log_message → GLogger.record_engine，后者要抢同一把 _mutex。
		# 持锁 print 就是自锁（非递归 Mutex 直接死锁，实测表现为进程挂起）。
		# 顺带这也符合「IO 不持锁」的原则。
		_mutex.unlock()
		_emit_sync(full_message)

## 追加一条到内存环形缓冲（调用方必须已持有 _mutex）
##
## 【为什么调用栈在这里采】写文件发生在 writer 线程，而 `get_stack()` 只能反映
## 主线程的调用栈（且非主线程调用不安全）。所以在入队这一刻、也就是真正调用
## `GLogger.xxx()` 的现场采集，才能拿到有意义的帧。
## 只对 WARNING / ERROR 采：这两级需要可展开的详情，DEBUG/INFO 采了没人看还会拖慢日志。
func _ring_append(level: LogLevel, timestamp: String, context: String, message: String) -> void:
	var entry := {
		"seq": _ring_seq,
		"time": timestamp,
		"level": int(level),
		"source": context,
		"message": message if message.length() <= RING_MESSAGE_LIMIT else message.substr(0, RING_MESSAGE_LIMIT) + "…",
		"count": 1,
	}
	_ring_seq += 1
	if level >= LogLevel.WARNING:
		var frames := _capture_stack()
		entry["file"] = str(frames.get("file", ""))
		entry["line"] = int(frames.get("line", 0))
		entry["stack"] = str(frames.get("stack", ""))
		entry["detail"] = message
	# 相邻同源同文的连续日志合并计数，避免同一告警刷屏把有用信息挤掉
	var last_idx := _ring.size() - 1
	if last_idx >= 0:
		var last: Dictionary = _ring[last_idx]
		if int(last.get("level", -1)) == int(level) \
				and str(last.get("source", "")) == context \
				and str(last.get("message", "")) == str(entry["message"]):
			last["count"] = int(last.get("count", 1)) + 1
			last["time"] = timestamp
			last["seq"] = entry["seq"]
			return
	_ring.append(entry)
	while _ring.size() > RING_CAPACITY:
		_ring.pop_front()

## 采集当前调用栈。非主线程直接放弃：`get_stack()` 依赖主线程执行上下文。
##
## 【为什么不能简单 slice】`get_stack()` 的帧从最内层开始，最前面若干帧永远是
## Logger 自己的（`_capture_stack` → `_ring_append` → `_log` → `info/warning/error`），
## 但内部帧数与调用路径有关（外部直接调 `_log` 时还会更少）。
## 所以按**文件名**跳过本文件的所有帧，第一个外部帧才是真正的调用方。
## 之前按固定下标 slice，结果位置永远指向 Logger.gd 自己，等于没有定位信息。
func _capture_stack() -> Dictionary:
	if _main_thread_id >= 0 and OS.get_thread_caller_id() != _main_thread_id:
		return {}
	var frames := get_stack()
	if frames.is_empty():
		return {}
	var self_path: String = get_script().resource_path
	var callers: Array = []
	for frame in frames:
		var source := str((frame as Dictionary).get("source", ""))
		# 本文件内的帧不是「谁调用了日志」，剔掉
		if source == self_path:
			continue
		callers.append(frame)
	if callers.is_empty():
		return {}
	var lines := PackedStringArray()
	var first: Dictionary = callers[0]
	var file := str(first.get("source", ""))
	var line := int(first.get("line", 0))
	for i in range(callers.size()):
		var frame: Dictionary = callers[i]
		lines.append("  at %s() %s:%d" % [
			str(frame.get("function", "")), str(frame.get("source", "")), int(frame.get("line", 0))])
		if i >= 11:
			lines.append("  …")
			break
	return {"file": file, "line": line, "stack": "\n".join(lines)}

## 同步输出一行（仅 writer 未运行时走这里）
##
## 【锁约定】调用方**不得**持有 `_mutex`。函数内部的 print 会同步回调
## EngineLogBridge（引擎 logger 是同步分发），对方要抢同一把锁，持锁调用必然自锁。
## 文件句柄的读写才在锁内做，且 print 前后都不持锁。
func _emit_sync(full_message: String) -> void:
	if log_to_console:
		print(full_message)
	if log_to_file:
		_mutex.lock()
		var ok := _ensure_file_open()
		if ok:
			if _log_file != null:
				_log_file.store_line(full_message)
				_log_file.flush()
		_mutex.unlock()

# ===== writer 线程 =====

func _start_writer_thread() -> void:
	if _writer_running:
		return
	_stop_writer = false
	_writer = Thread.new()
	# 先置位再 start：否则 start 到置位之间的日志会走同步直写，与刚起来的 writer 抢句柄
	_mutex.lock()
	_writer_running = true
	_mutex.unlock()
	if _writer.start(_writer_loop) != OK:
		push_error("Failed to start log writer thread; falling back to synchronous writes")
		_writer = null
		_mutex.lock()
		_writer_running = false
		_write_batch(_pending)
		_pending.clear()
		_urgent = false
		_mutex.unlock()

## 停止 writer：排空队列、flush、关句柄。退出/重开日志/切后台兜底用
func _stop_writer_thread() -> void:
	if _writer_running:
		_stop_writer = true
		_wake.post()
		if _writer != null:
			# 别在等 join 时持锁：writer 收尾要拿 _mutex
			_writer.wait_to_finish()
			_writer = null
		_mutex.lock()
		_writer_running = false
		# join 期间生产者仍可能入队（那时 _writer_running 还是 true），这里补写
		if not _pending.is_empty():
			_write_batch(_pending)
			_pending.clear()
		_urgent = false
		_mutex.unlock()
	_mutex.lock()
	_close_file()
	_mutex.unlock()

func _writer_loop() -> void:
	while true:
		_wake.wait()
		if _stop_writer:
			_drain()
			break
		# 合并窗口：把同一波日志攒进同一次落盘。ERROR 来了就别等
		if not _urgent:
			var waited := 0
			while waited < _COALESCE_MS and not _stop_writer and not _urgent:
				OS.delay_msec(_COALESCE_SLICE_MS)
				waited += _COALESCE_SLICE_MS
		_drain()

## 排空队列并一次性落盘（仅 writer 线程调用）
func _drain() -> void:
	_mutex.lock()
	if _pending.is_empty():
		_urgent = false
		_mutex.unlock()
		return
	var batch := _pending.duplicate()
	_pending.clear()
	_urgent = false
	_mutex.unlock()
	_write_batch(batch)

## 输出一批行：先控制台，再一次性 store_line + flush（仅 writer 线程 / 已停 writer 的调用线程）
func _write_batch(batch: Array) -> void:
	if log_to_console:
		for line in batch:
			print(line)
	if log_to_file:
		if not _ensure_file_open():
			return
		for line in batch:
			_log_file.store_line(line)
		# 整批一次 flush：一次真实磁盘写 ~6ms，攒批才划算
		_log_file.flush()

## 打开日志文件并定位到末尾（仅单线程持有句柄时调用）
func _ensure_file_open() -> bool:
	if _log_file != null:
		return true
	if log_file_path.is_empty():
		return false
	_log_file = FileAccess.open(log_file_path, FileAccess.READ_WRITE)
	if _log_file == null:
		# 文件不存在时尝试创建
		_log_file = FileAccess.open(log_file_path, FileAccess.WRITE)
	if _log_file == null:
		push_error("Failed to open or create log file: %s" % log_file_path)
		return false
	if _log_file.get_length() > 0:
		_log_file.seek_end()
	return true

## 关闭句柄（flush 后置 null，FileAccess 引用归零时自动 close）
func _close_file() -> void:
	if _log_file:
		_log_file.flush()
		_log_file = null

## 把队列吃干净并释放句柄（切后台/失焦/退出时调用）
## Android 进后台后所有线程都会被 freezer 冻住，留着待写队列等于丢日志。
func _flush_log_file() -> void:
	if _writer_running:
		_stop_writer_thread()
		_start_writer_thread()
		return
	_mutex.lock()
	_close_file()
	_mutex.unlock()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED \
			or what == NOTIFICATION_WM_CLOSE_REQUEST \
			or what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_flush_log_file()

func _exit_tree() -> void:
	_stop_writer_thread()

## 设置日志级别
func set_log_level(level: LogLevel) -> void:
	current_level = level

## 清空日志文件
func clear_log_file() -> void:
	_stop_writer_thread()
	_mutex.lock()
	_close_file()
	if log_to_file and not log_file_path.is_empty():
		var file = FileAccess.open(log_file_path, FileAccess.WRITE)
		if file:
			file.truncate_64(0)
			file.close()
	_mutex.unlock()
	_start_writer_thread()

## 获取日志文件内容
func get_log_contents() -> String:
	_stop_writer_thread()
	_mutex.lock()
	_close_file()
	var content := ""
	if not log_file_path.is_empty():
		var file = FileAccess.open(log_file_path, FileAccess.READ)
		if file != null:
			content = file.get_as_text()
			file.close()
	_mutex.unlock()
	_start_writer_thread()
	return content

## 删除给定目录下的所有文件（保留目录本身）。先排空并关闭日志句柄，完成后恢复 writer。
func clear_log_files(directories: Array) -> void:
	_stop_writer_thread()
	for raw in directories:
		var dir_path := str(raw)
		if dir_path.is_empty():
			continue
		clear_directory_files(dir_path)
	_start_writer_thread()

## 统计目录（含子目录）下所有文件占用的总字节数
static func get_directory_size_bytes(dir_path: String) -> int:
	var total := 0
	if dir_path.is_empty():
		return 0
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return 0
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while not entry_name.is_empty():
		if entry_name != "." and entry_name != "..":
			var full := dir_path.path_join(entry_name)
			if dir.current_is_dir():
				total += get_directory_size_bytes(full)
			else:
				total += FileAccess.get_size(full)
		entry_name = dir.get_next()
	dir.list_dir_end()
	return total

## 删除目录（含子目录）下的所有文件，保留目录本身
static func clear_directory_files(dir_path: String) -> void:
	if dir_path.is_empty():
		return
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while not entry_name.is_empty():
		if entry_name != "." and entry_name != "..":
			var full := dir_path.path_join(entry_name)
			if dir.current_is_dir():
				clear_directory_files(full)
			else:
				DirAccess.remove_absolute(full)
		entry_name = dir.get_next()
	dir.list_dir_end()

# ===== 供实时日志面板读取的只读接口 =====

## 当前缓冲里的日志条数与最新序号（面板用来判断「有没有新日志」）
func get_ring_state() -> Dictionary:
	_mutex.lock()
	var state := {"seq": _ring_seq, "count": _ring.size()}
	_mutex.unlock()
	return state

## 取一份日志快照（深拷贝，调用方可安全遍历）
## since_seq: 只取 seq 大于它的条目；传 -1 取全部。
## 返回的是副本：面板在自己的节奏里筛选/渲染，不需要一直占着锁。
func get_ring_snapshot(since_seq: int = -1) -> Array[Dictionary]:
	# 【锁内只做浅拷贝，锁外再深拷贝】
	# 深拷贝 `duplicate(true)` 会分配内存，而调用方往往紧接着 print/JSON 化；
	# 只要在锁内做重活，就有机会撞上「print → 引擎 logger 同步回调 → record_engine 抢同一把锁」
	# 的自锁（实测表现为整个进程挂起）。这里把重活挪到锁外。
	var refs: Array = []
	_mutex.lock()
	for entry in _ring:
		if since_seq >= 0 and int(entry.get("seq", 0)) <= since_seq:
			continue
		refs.append(entry)
	_mutex.unlock()

	var out: Array[Dictionary] = []
	for ref in refs:
		var copy: Dictionary = (ref as Dictionary).duplicate(true)
		out.append(copy)
	return out

## 清空内存缓冲（只影响面板可见的历史，不动磁盘日志文件）
## 【为什么不清磁盘】玩家反馈问题时要保留完整日志文件，这里只是整理查看列表。
func clear_ring() -> void:
	_mutex.lock()
	_ring.clear()
	_mutex.unlock()
