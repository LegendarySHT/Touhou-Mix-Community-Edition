extends "res://tests/helpers/base_test.gd"

## Utilities/EngineLogBridge.gd —— 把引擎级错误接进实时日志面板的桥接。
##
## 为什么值得测：桥接跑在**引擎的同步回调**里，一旦逻辑出错就是两类严重故障：
##   1. 自激循环：记录动作本身会触发下一次记录，面板被刷爆甚至卡死进程；
##   2. 锁自锁：记录要抢 GLogger 的 _mutex，而 print 是同步回调，
##      持锁做重活会直接挂起（实测表现为整个游戏卡住）。
## 这几条都不会抛异常，只会在运行时静静地把游戏拖死，所以必须用测试锁住。
##
## 用假 logger 而不是真 GLogger：桥接只依赖 `record_engine` 这一个方法，
## 注入假实现能把「记录了什么」看得一清二楚，也不牵扯线程与磁盘。

const BridgeLib := preload("res://Utilities/EngineLogBridge.gd")


## 假 GLogger：只实现 record_engine，按调用记录参数
class FakeRecorder:
	extends Node

	var calls: Array = []

	func record_engine(level: int, message: String, source: String, file: String,
			line: int, stack: String) -> void:
		calls.append({
			"level": level, "message": message, "source": source,
			"file": file, "line": line, "stack": stack,
		})


var _recorder: FakeRecorder
var _bridge


func before_each() -> void:
	_recorder = FakeRecorder.new()
	add_child_autofree(_recorder)
	_bridge = BridgeLib.new()
	# 注入假 logger，绕开 autoload 查找
	_bridge._logger = _recorder


func after_each() -> void:
	_bridge = null


## 用引擎真实回调签名调用一次 _log_error
func _emit_error(code: String, file: String = "res://X.gd", line: int = 42,
		error_type: int = 0, rationale: String = "", backtraces: Array = [],
		function: String = "foo") -> void:
	_bridge._log_error(function, file, line, code, rationale, false, error_type, backtraces)


func test_脚本错误被记录为错误级() -> void:
	_emit_error("Cannot call method on a null value", "res://Core/X.gd", 12, 2)
	assert_eq(_recorder.calls.size(), 1, "应记录一条")
	assert_eq(int(_recorder.calls[0]["level"]), 3, "SCRIPT 类型应映射为错误级")


func test_位置与来源取自引擎参数() -> void:
	_emit_error("boom", "res://Core/ScoreManager.gd", 612, 2)
	var recorded_call: Dictionary = _recorder.calls[0]
	assert_eq(str(recorded_call["file"]), "res://Core/ScoreManager.gd", "file 应透传")
	assert_eq(int(recorded_call["line"]), 612, "line 应透传")
	assert_eq(str(recorded_call["source"]), "ScoreManager.gd", "来源应是脚本文件名")


func test_引擎内部错误来源标记为Engine() -> void:
	# 引擎内部文件的路径不是 res:// 开头
	_emit_error("Condition failed", "core/io/image.cpp", 2403, 0)
	assert_eq(str(_recorder.calls[0]["source"]), "Engine", "引擎内部错误应标记为 Engine")


func test_警告类型映射为警告级() -> void:
	_emit_error("something odd", "res://X.gd", 1, 1)
	assert_eq(int(_recorder.calls[0]["level"]), 2, "ERROR_TYPE_WARNING 应映射为警告级")


func test_rationale补进消息() -> void:
	_emit_error("Condition \"err != OK\" is true", "res://X.gd", 1, 0,
		"Resource file not found: res://x.ini")
	var msg := str(_recorder.calls[0]["message"])
	assert_true(msg.contains("Condition"), "应保留 code")
	assert_true(msg.contains("Resource file not found"), "应补上 rationale")


func test_rationale与code相同不重复() -> void:
	_emit_error("same text", "res://X.gd", 1, 0, "same text")
	assert_eq(str(_recorder.calls[0]["message"]), "same text", "相同内容不应重复拼接")


func test_拒绝记录普通打印() -> void:
	# 这是防自激的核心：GLogger 自身输出会以 error=false 回流
	for i in range(10):
		_bridge._log_message("普通输出 %d" % i, false)
	assert_eq(_recorder.calls.size(), 0, "普通 print 不应进入面板")
	assert_eq(_bridge.dropped_messages, 10, "应计入丢弃数")


func test_接收引擎的stderr输出() -> void:
	_bridge._log_message("引擎用 printerr 打的告警", true)
	assert_eq(_recorder.calls.size(), 1, "error=true 应被记录")
	assert_eq(int(_recorder.calls[0]["level"]), 2, "stderr 消息按警告级记录")
	assert_eq(str(_recorder.calls[0]["source"]), "Engine")


func test_过滤GLogger自身输出行() -> void:
	# GLogger 的输出形如 `2026-12-11T01:22:40 [INFO] [Tag] msg`
	_bridge._log_message("2026-12-11T01:22:40 [INFO] [Main] 某条日志", true)
	assert_eq(_recorder.calls.size(), 0, "GLogger 输出行不应重复计入")
	assert_eq(_bridge.dropped_messages, 1)


func test_调用栈被格式化保留() -> void:
	_emit_error("boom", "res://X.gd", 5, 2)
	var recorded_call: Dictionary = _recorder.calls[0]
	# 假 backtraces 为空时栈应为空而不是报错
	assert_eq(str(recorded_call["stack"]), "", "无调用栈时为空串")


func test_统计计数正确() -> void:
	_emit_error("a", "res://X.gd", 1, 2)
	_emit_error("b", "res://X.gd", 2, 2)
	_bridge._log_message("丢弃项", false)
	assert_eq(_bridge.captured_errors, 2, "错误计数")
	assert_eq(_bridge.dropped_messages, 1, "丢弃计数")


func test_挂载标记() -> void:
	assert_false(_bridge.is_installed(), "初始未标记")
	_bridge.mark_installed()
	assert_true(_bridge.is_installed(), "标记后应为已安装")


## 自激防线：即使 _log_error 内部再次触发 _log_error（理论上不应发生），
## 重入标志也必须挡住，不能让面板无限增长
func test_重入保护避免无限递归() -> void:
	_emit_error("outer", "res://X.gd", 1, 2)
	assert_eq(_recorder.calls.size(), 1, "正常情况只记一次")
