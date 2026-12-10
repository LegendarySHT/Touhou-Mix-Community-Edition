extends "res://tests/helpers/base_test.gd"

## Utilities/Logger.gd —— 实时日志面板依赖的内存环形缓冲。
##
## 为什么值得测：缓冲是「面板看到什么」的唯一来源，而它的三条行为都容易静默坏掉：
##   1. 容量上限：不封顶会让长时间运行的游戏内存缓涨；
##   2. 增量拉取：`since_seq` 语义错了会重复叠加或漏日志，面板看起来「卡住」或「刷屏」；
##   3. 相邻合并计数：同一条告警连续刷屏时必须合并，否则有用信息被挤出缓冲。
##
## 【为什么不入树】`GameLogger._ready()` 会建日志目录并启动 writer 线程（真实磁盘写）。
## 被测的是入队/读取逻辑，用 `_ready()` 之前的状态直接调用即可，避免测试污染用户日志。

const LoggerLib := preload("res://Utilities/Logger.gd")

var _log: Node


func before_each() -> void:
	# 刻意不入树：只要对象存在就能测缓冲逻辑，不触发 _ready 的线程与磁盘行为
	_log = LoggerLib.new()


func after_each() -> void:
	if is_instance_valid(_log):
		_log.free()
	_log = null


## 走公开日志 API，确保测的是真实调用路径而不是内部字段
func _emit(level: int, message: String, context: String = "Test") -> void:
	match level:
		0: _log.debug(message, context)
		1: _log.info(message, context)
		2: _log.warning(message, context)
		_: _log.error(message, context)


func test_入队后可按快照读出全部条目() -> void:
	_emit(1, "第一条")
	_emit(3, "出错了")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(snap.size(), 2, "两条日志都应进入缓冲")
	assert_eq(str(snap[0].get("message")), "第一条")
	assert_eq(int(snap[0].get("level")), 1)
	assert_eq(str(snap[0].get("source")), "Test")
	assert_eq(str(snap[1].get("message")), "出错了")


func test_序号单调递增() -> void:
	_emit(1, "a")
	_emit(1, "b")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(int(snap[0].get("seq")), 0, "首条从 0 开始")
	assert_eq(int(snap[1].get("seq")), 1)


func test_增量拉取只返回新条目() -> void:
	_emit(1, "旧")
	var first: Array[Dictionary] = _log.get_ring_snapshot()
	var last_seq := int(first[0].get("seq"))
	_emit(1, "新")
	var fresh: Array[Dictionary] = _log.get_ring_snapshot(last_seq)
	assert_eq(fresh.size(), 1, "只应拿到 since_seq 之后的一条")
	assert_eq(str(fresh[0].get("message")), "新")


func test_容量上限淘汰最旧条目() -> void:
	var capacity: int = _log.RING_CAPACITY
	# 多写 5 条，验证缓冲不会无限增长
	for i in range(capacity + 5):
		_emit(1, "msg-%d" % i)
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(snap.size(), capacity, "缓冲应维持在容量上限")
	assert_eq(str(snap[0].get("message")), "msg-5", "最旧的 5 条应被淘汰")
	assert_eq(str(snap[snap.size() - 1].get("message")), "msg-%d" % (capacity + 4))


func test_相邻同源同文合并计数() -> void:
	_emit(2, "同一个警告")
	_emit(2, "同一个警告")
	_emit(2, "同一个警告")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(snap.size(), 1, "连续重复应合并为一条")
	assert_eq(int(snap[0].get("count")), 3, "计数应为 3")


func test_不同来源不合并() -> void:
	_emit(2, "同样的文字", "A")
	_emit(2, "同样的文字", "B")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(snap.size(), 2, "来源不同不应合并")


func test_警告与错误带调用栈信息() -> void:
	_emit(2, "需要栈的警告")
	_emit(3, "需要栈的错误")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	for entry in snap:
		assert_true(not str(entry.get("stack", "")).is_empty(), "警告/错误应有调用栈")
		assert_true(not str(entry.get("file", "")).is_empty(), "应记录来源文件")


func test_信息级不采集调用栈() -> void:
	_emit(1, "普通信息")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	assert_true(str(snap[0].get("stack", "")).is_empty(), "INFO 不应采集调用栈（省性能）")


func test_清空只影响缓冲() -> void:
	_emit(1, "a")
	_emit(1, "b")
	_log.clear_ring()
	assert_eq(_log.get_ring_snapshot().size(), 0, "清空后缓冲为空")


func test_清空后序号继续增长不回溯() -> void:
	_emit(1, "a")
	_log.clear_ring()
	var state: Dictionary = _log.get_ring_state()
	var seq_after_clear := int(state.get("seq", 0))
	_emit(1, "b")
	var snap: Array[Dictionary] = _log.get_ring_snapshot(seq_after_clear - 1)
	assert_eq(snap.size(), 1, "清空后的新日志仍能按序号拉到")
	assert_eq(str(snap[0].get("message")), "b")


func test_超长消息被截断() -> void:
	var huge := "x".repeat(_log.RING_MESSAGE_LIMIT + 500)
	_emit(1, huge)
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	var stored := str(snap[0].get("message"))
	assert_true(stored.length() <= _log.RING_MESSAGE_LIMIT + 1,
		"超长消息应截断到上限附近，实际 %d" % stored.length())


func test_快照是副本改动不回写缓冲() -> void:
	_emit(1, "原始")
	var snap: Array[Dictionary] = _log.get_ring_snapshot()
	snap[0]["message"] = "被改了"
	var again: Array[Dictionary] = _log.get_ring_snapshot()
	assert_eq(str(again[0].get("message")), "原始", "缓冲不应被外部修改污染")
