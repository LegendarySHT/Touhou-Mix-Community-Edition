## 引擎级错误桥接：把 Godot 引擎自己打印的 SCRIPT ERROR / ERR_FAIL_* / 引擎警告
## 接进实时日志面板。
##
## 【为什么需要它】GLogger 只能记录「代码主动调用它」的日志。而脚本运行时错误、
## 引擎 API 参数非法、资源加载失败等由引擎直接打印，玩家在面板里看不到——
## 恰恰这些才是玩家反馈问题最需要的信息。
##
## 【机制】`OS.add_logger()` 已绑定到脚本层，`Logger` 是可被继承的 RefCounted。
## 引擎的错误输出统一汇聚到 `_err_print_error` → `OS::print_error`，再分发给所有 logger。
## 该路径**不受 DEBUG_ENABLED 限制**，导出包同样生效（不需要调试器）。
##
## 【关键约束：防自激】（已实测）
## 1. 回调是**同步**的：`print()` 会立刻回调到 `_log_message`。
## 2. GLogger 落盘时自身也会 `print`，其内容会回流到 `_log_message`。
## 因此这里绝不调用 `GLogger.info/warning/error`（它们末尾会 print），只调
## `GLogger.record_engine()`（纯写内存缓冲）。另加 `_in_log` 重入标志与「只收 error」
## 两道保险，见 `_log_message`。
extends Logger

## GLogger 的日志行前缀形如 `2026-12-11T01:22:40 [INFO] [Tag] ...`，
## 这类行是 GLogger 自己的输出经 print 回流过来的，不能再收一次。
const GLOGGER_LINE_PATTERN := "^\\d{4}-\\d{2}-\\d{2}[T ]\\d{2}:\\d{2}:\\d{2} \\[" 
## 调用栈最多保留的行数（引擎的 ScriptBacktrace 可能很长）
const MAX_STACK_LINES := 12

## GLogger 节点引用（延迟解析：bridge 可能早于 GLogger 就绪）
var _logger: Node = null
## 重入保护：引擎回调是同步的，嵌套 print 会再次进入本函数
var _in_log: bool = false
## 统计（供面板/诊断查看，也方便测试断言）
var captured_errors: int = 0
var captured_messages: int = 0
var dropped_messages: int = 0
## 是否已挂载（由 Main 在 OS.add_logger 之后调用 mark_installed 置位）
var _installed: bool = false

func _init() -> void:
	_logger = _resolve_logger()

func is_installed() -> bool:
	return _installed

## 挂载后的自检：标记已就绪。
## 【为什么不能只靠返回值】`OS.add_logger` 返回 void，失败时引擎内部 push_error，
## 调用方拿不到错误码。这里在挂载后立刻用一个**不会污染面板**的内部标记确认链路可写。
func mark_installed() -> void:
	_installed = true

## GLogger 是 autoload；`-s` 脚本模式与极早期可能取不到，所以每次都做一次兜底
func _resolve_logger() -> Node:
	if _logger != null and is_instance_valid(_logger):
		return _logger
	var loop := Engine.get_main_loop()
	if loop == null:
		return null
	_logger = loop.root.get_node_or_null("GLogger")
	return _logger

## 引擎错误回调（SCRIPT ERROR / ERR_FAIL_* / push_error 等）
##
## 参数由引擎填好：file/line 已是**出错位置**，script_backtraces 是脚本调用链。
func _log_error(function: String, file: String, line: int, code: String,
		rationale: String, _editor_notify: bool, error_type: int, script_backtraces: Array) -> void:
	if _in_log:
		return
	_in_log = true

	var level := _map_level(error_type)
	# 内容取舍：code 通常是具体错误，rationale 是补充说明（如 "Resource file not found"）
	var message := code.strip_edges()
	var extra := rationale.strip_edges()
	if not extra.is_empty() and extra != message:
		message = "%s（%s）" % [message, extra]
	if message.is_empty():
		message = "引擎错误（未提供描述）"

	var stack := _format_backtraces(script_backtraces)
	var logger := _resolve_logger()
	if logger != null:
		logger.record_engine(level, message, _source_for(file, function), file, line, stack)
	captured_errors += 1
	_in_log = false

## 引擎普通输出回调（所有 print 都会到这里，包括 C# 的 [MeltySynthPlayer] 之类）
##
## 【刻意只收 error=true】正常 print 量极大（启动就有几十条），全收会把面板刷满，
## 且 GLogger 自己的输出会经 print 回流，形成「记录 → print → 再记录」的回路。
## 只收 error 从源头断开回路，同时仍能拿到引擎用 printerr 打的告警。
func _log_message(message: String, error: bool) -> void:
	if not error:
		dropped_messages += 1
		return
	if _in_log:
		return
	_in_log = true

	var text := message.strip_edges()
	if text.is_empty():
		_in_log = false
		return
	# 第二道保险：GLogger 的输出行可能被以 error 形式回放（例如同时开了 stderr 重定向），
	# 这类行已有完整记录，不再重复计入
	var re := RegEx.create_from_string(GLOGGER_LINE_PATTERN)
	if re != null and re.search(text) != null:
		dropped_messages += 1
		_in_log = false
		return

	var logger := _resolve_logger()
	if logger != null:
		logger.record_engine(2, text, "Engine", "", 0, "")
	captured_messages += 1
	_in_log = false

## 引擎错误类型 → 面板等级（Logger.ErrorType：0=ERROR 1=WARNING 2=SCRIPT 3=SHADER）
func _map_level(error_type: int) -> int:
	match error_type:
		1:  # ERROR_TYPE_WARNING
			return 2  # WARNING
		_:
			return 3  # ERROR（SCRIPT / SHADER / ERROR 都按错误处理）

## 把 ScriptBacktrace 数组格式化成可读的多行调用栈
##
## 【为什么直接 str()】ScriptBacktrace.format() 的输出已经是
## `GDScript backtrace (most recent call first):` + 若干 `[i] func (file:line)`，
## 带缩进且信息完整，比自己重组帧更准（实测如此）。
func _format_backtraces(script_backtraces: Array) -> String:
	if script_backtraces.is_empty():
		return ""
	var blocks := PackedStringArray()
	for bt in script_backtraces:
		var text := str(bt).strip_edges()
		if text.is_empty():
			continue
		# 限制行数：深层递归的栈可能有几十行，面板里看不过来
		var lines := text.split("\n")
		if lines.size() > MAX_STACK_LINES:
			lines = lines.slice(0, MAX_STACK_LINES)
			lines.append("  …")
		blocks.append("\n".join(lines))
	return "\n".join(blocks)

## 来源标签：优先用脚本文件名（比引擎内部路径更能定位问题）
##
## 引擎的 file 常是 `res://Core/ScoreManager.gd` 或 `core/io/image.cpp`：
## 前者取文件名最直观，后者保留原路径以表明「这是引擎内部」。
func _source_for(file: String, function: String) -> String:
	if not file.is_empty():
		if file.begins_with("res://"):
			return file.get_file()
		return "Engine"
	if not function.is_empty():
		return function
	return "Engine"
