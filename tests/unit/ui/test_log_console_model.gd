extends "res://tests/helpers/base_test.gd"

## UI/Components/LogConsole/LogConsoleModel.gd —— 日志面板的数据适配层。
##
## 为什么值得测：它是 `GLogger` 环形缓冲与界面之间的唯一转换层，三个行为坏了都不会报错：
##   1. 增量同步：`since_seq` 用错会重复叠加（面板疯狂刷屏）或漏条（看起来卡住）；
##   2. 相邻合并：缓冲把「同一条日志的计数更新」当作新条目发回来时，
##      必须**替换**末条而不是再 append 一条；
##   3. 等级/搜索过滤：筛错等级会让玩家以为「没有报错」，这是最误导人的那种坏法。
##
## 用假数据源而不是真 GLogger：这里测的是转换逻辑，不需要线程与磁盘。

const ModelLib := preload("res://UI/Components/LogConsole/LogConsoleModel.gd")


## 最小假数据源：只实现模型用到的三个接口，行为完全可控
class FakeLogger:
	extends Node

	const RING_CAPACITY := 600

	var entries: Array = []
	var seq: int = -1
	var clear_calls: int = 0

	func push(level: int, message: String, source: String = "Fake", count: int = 1) -> void:
		seq += 1
		# 与真实现一致：相邻同源同文合并计数（seq 前移，不新增条目）
		if not entries.is_empty():
			var last: Dictionary = entries.back()
			if int(last.get("level", -1)) == level \
					and str(last.get("source", "")) == source \
					and str(last.get("message", "")) == message:
				last["count"] = int(last.get("count", 1)) + 1
				last["seq"] = seq
				return
		entries.append({
			"seq": seq, "time": "12:00:00", "level": level,
			"source": source, "message": message, "count": count,
		})

	func push_error_entry(message: String) -> void:
		push(3, message)
		entries.back()["file"] = "res://X.gd"
		entries.back()["line"] = 42
		entries.back()["stack"] = "  at X.foo() res://X.gd:42"

	func get_ring_state() -> Dictionary:
		return {"seq": seq, "count": entries.size()}

	func get_ring_snapshot(since_seq: int = -1) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for entry in entries:
			if since_seq >= 0 and int(entry.get("seq", 0)) <= since_seq:
				continue
			var copy: Dictionary = (entry as Dictionary).duplicate(true)
			out.append(copy)
		return out

	func clear_ring() -> void:
		clear_calls += 1
		entries.clear()


var _fake: FakeLogger
var _model: RefCounted


func before_each() -> void:
	_fake = FakeLogger.new()
	add_child_autofree(_fake)
	_model = ModelLib.new(_fake)


func after_each() -> void:
	_model = null


func test_首次同步全量载入() -> void:
	_fake.push(1, "a")
	_fake.push(1, "b")
	assert_true(_model.sync(), "首次同步应有变化")
	assert_eq(_model.entries.size(), 2)


func test_无新日志时同步返回false() -> void:
	_fake.push(1, "a")
	_model.sync()
	assert_false(_model.sync(), "没有新日志时不应报告变化")


func test_增量同步不重复叠加() -> void:
	_fake.push(1, "a")
	_model.sync()
	_fake.push(1, "b")
	_model.sync()
	assert_eq(_model.entries.size(), 2, "增量同步后仍是 2 条，不应重复")


func test_合并计数更新替换末条而不是追加() -> void:
	_fake.push(2, "同一个警告")
	_model.sync()
	# 第二次推送同文：假数据源把 seq 前移并合并进末条（与真实 GLogger 一致）
	_fake.push(2, "同一个警告")
	var changed: bool = _model.sync()
	assert_true(changed, "计数变化应被视为有变化")
	assert_eq(_model.entries.size(), 1, "不应新增一条")
	assert_eq(int(_model.entries[0].get("count")), 2, "计数应更新为 2")


func test_等级过滤() -> void:
	_fake.push(1, "info")
	_fake.push(2, "warn")
	_fake.push(3, "error")
	_model.sync()
	_model.enabled_levels[1] = false
	var shown: Array[Dictionary] = _model.filtered_entries()
	assert_eq(shown.size(), 2, "关闭 INFO 后应剩 2 条")
	for entry in shown:
		assert_ne(int(entry.get("level")), 1, "不应包含被关掉的等级")


func test_搜索命中正文与调用栈() -> void:
	_fake.push_error_entry("服务器连接超时")
	_model.sync()
	_model.search_text = "超时"
	assert_eq(_model.filtered_entries().size(), 1, "应能按正文搜索到")
	_model.search_text = "X.foo"
	assert_eq(_model.filtered_entries().size(), 1, "应能按调用栈搜索到")


## file 路径刻意不参与搜索：文件名几乎每条报错都相同，纳入后搜 .gd 会命中全部报错
func test_搜索不命中仅存在于文件路径的内容() -> void:
	_fake.push_error_entry("普通错误")
	_model.sync()
	# 这个串只出现在 file 里，stack 与正文都没有
	_fake.entries[0]["file"] = "res://OnlyInFilePath.gd"
	_model.request_full_resync()
	_model.sync()
	_model.search_text = "OnlyInFilePath"
	assert_eq(_model.filtered_entries().size(), 0, "file 不应参与搜索")


func test_搜索忽略大小写() -> void:
	_fake.push(1, "Timeout Occurred")
	_model.sync()
	_model.search_text = "timeout"
	assert_eq(_model.filtered_entries().size(), 1, "搜索应忽略大小写")


func test_清空会同时清缓冲并重置对齐() -> void:
	_fake.push(1, "a")
	_model.sync()
	_model.clear()
	assert_eq(_model.entries.size(), 0, "面板列表应清空")
	assert_eq(_fake.clear_calls, 1, "应通知数据源清空缓冲")
	# 清空后新日志仍应出现（不能被旧的 _last_seq 挡住）
	_fake.push(1, "after-clear")
	assert_true(_model.sync(), "清空后应有新变化")
	assert_eq(_model.entries.size(), 1)


func test_导出包含警告与错误的调用栈() -> void:
	_fake.push(1, "普通信息")
	_fake.push_error_entry("炸了")
	_model.sync()
	var text: String = _model.export_filtered()
	assert_true(text.contains("普通信息"), "应包含正文")
	assert_true(text.contains("炸了"))
	assert_true(text.contains("res://X.gd:42"), "应包含来源位置")
	assert_true(text.contains("at X.foo()"), "应包含调用栈")


func test_导出只含当前筛选结果() -> void:
	_fake.push(1, "保留这条")
	_fake.push(3, "过滤掉这条")
	_model.sync()
	_model.enabled_levels[3] = false
	var text: String = _model.export_filtered()
	assert_true(text.contains("保留这条"))
	assert_false(text.contains("过滤掉这条"), "被筛掉的条目不应出现在导出里")


func test_单条导出含位置与栈() -> void:
	_fake.push_error_entry("单条")
	_model.sync()
	var text: String = _model.export_entry(_model.entries[0])
	assert_true(text.contains("单条"))
	assert_true(text.contains("res://X.gd:42"))
	assert_true(text.contains("X.foo"))


func test_等级计数按合并次数统计() -> void:
	_fake.push(2, "重复警告")
	_fake.push(2, "重复警告")
	_fake.push(2, "重复警告")
	_model.sync()
	assert_eq(_model.level_count(2), 3, "计数应累加合并次数而不是条目数")


func test_暂停跟随时累计待看条数() -> void:
	_fake.push(1, "a")
	_model.sync()
	_model.following = false
	_fake.push(1, "b")
	_fake.push(1, "c")
	_model.sync()
	assert_eq(_model.paused_count, 2, "暂停期间应累计 2 条新日志")
	_model.following = true
	_model.paused_count = 0
	assert_eq(_model.paused_count, 0)


## GLogger 的时间戳带完整日期；列表时间列很窄，必须压成时分秒，
## 否则每条都显示成同一个「2026-12-1…」，等于没有时间信息。
func test_时间压缩到时分秒() -> void:
	assert_eq(ModelLib.short_time("2026-12-11T00:47:12"), "00:47:12", "ISO 风格")
	assert_eq(ModelLib.short_time("2026-12-11 00:47:12"), "00:47:12", "空格分隔")
	assert_eq(ModelLib.short_time("00:47:12"), "00:47:12", "已是短格式时原样返回")
	assert_eq(ModelLib.short_time(""), "", "空串安全")


func test_筛选结果带压缩时间字段() -> void:
	_fake.push(1, "带时间")
	_fake.entries[0]["time"] = "2026-12-11T00:47:12"
	_model.request_full_resync()
	_model.sync()
	var shown: Array[Dictionary] = _model.filtered_entries()
	assert_eq(str(shown[0].get("time_text")), "00:47:12", "列表用压缩时间")
	assert_eq(str(shown[0].get("time")), "2026-12-11T00:47:12", "原始时间保留给导出")


func test_筛选返回副本不改动缓冲() -> void:
	_fake.push(1, "原始")
	_model.sync()
	var shown: Array[Dictionary] = _model.filtered_entries()
	shown[0]["message"] = "被改了"
	assert_eq(str(_model.entries[0].get("message")), "原始", "列表项改动不应回写模型")
