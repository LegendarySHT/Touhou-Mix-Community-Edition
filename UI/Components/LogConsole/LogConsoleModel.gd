## 日志面板的展示模型：真实数据源适配层。
##
## 数据来自 GLogger 的内存环形缓冲（见 Utilities/Logger.gd）。本类只做三件事：
##   1. 按 seq 增量同步（避免每帧全量重建列表）
##   2. 等级过滤 + 全文搜索
##   3. 导出可复制的文本
## 它不写日志、不碰文件、不持有 GLogger 的锁——快照由 GLogger 加锁拷贝后交出来。
extends RefCounted

enum Level { DEBUG, INFO, WARNING, ERROR }

## 日志来源：为空时走 autoload。测试里可注入替代实现（需提供 get_ring_state/get_ring_snapshot/clear_ring）。
var _source: Node = null

var entries: Array[Dictionary] = []
var enabled_levels: Dictionary = {0: true, 1: true, 2: true, 3: true}
var search_text: String = ""
var following: bool = true
## 暂停跟随期间新到的条数（只统计被等级/搜索筛掉的之外的可见新增）
var paused_count: int = 0
## 已同步到的最大 seq，用于增量拉取
var _last_seq: int = -1

func _init(source: Node = null) -> void:
	_source = source

func _logger() -> Node:
	if _source != null:
		return _source
	# 不用全局标识符：GUT 预编译期看不到 autoload，统一走运行时查找
	return Engine.get_main_loop().root.get_node_or_null("GLogger")

## 从 GLogger 拉取新日志。返回是否有变化。
## 首次调用（_last_seq < 0）会全量载入当前缓冲。
func sync() -> bool:
	var logger := _logger()
	if logger == null:
		return false
	var state: Dictionary = logger.get_ring_state()
	var latest := int(state.get("seq", 0))
	if latest == _last_seq:
		return false
	var incremental := _last_seq >= 0
	var fresh: Array[Dictionary] = logger.get_ring_snapshot(_last_seq if incremental else -1)
	_last_seq = latest
	if fresh.is_empty():
		return false
	# 缓冲满了会丢最旧的：此时增量合并可能留下已过期的旧条目，直接按缓冲全量对齐更稳
	if int(state.get("count", 0)) >= logger.RING_CAPACITY:
		var all: Array[Dictionary] = logger.get_ring_snapshot(-1)
		entries = all
		if not following:
			paused_count += fresh.size()
		return true
	if incremental:
		# 增量里可能带着对「已显示条目」的合并计数更新：GLogger 合并相邻同文日志时
		# 会推进该条的 seq（不新增条目），因此不能只看 seq 是否相等。
		# 判据：同文同源同等级，且它是当前末条 —— 那就是末条被合并计数了，替换而不是追加。
		for entry in fresh:
			var tail_idx := entries.size() - 1
			if tail_idx >= 0 and _is_same_entry(entries[tail_idx], entry):
				entries[tail_idx] = entry
			else:
				entries.append(entry)
		if not following:
			paused_count += fresh.size()
	else:
		entries = fresh
	return true

## 是否为「同一条日志的更新」（合并计数）：等级、来源、正文一致
static func _is_same_entry(a: Dictionary, b: Dictionary) -> bool:
	return int(a.get("level", -1)) == int(b.get("level", -2)) \
		and str(a.get("source", "")) == str(b.get("source", "")) \
		and str(a.get("message", "")) == str(b.get("message", "")) \
		and str(a.get("file", "")) == str(b.get("file", ""))

## 已显示条目的最大 seq（清空后从当前时刻重新计数）
func current_seq() -> int:
	return _last_seq

## 下一次 sync 强制全量重拉（用于「重新载入」与缓冲被清空后的对齐）
func request_full_resync() -> void:
	_last_seq = -1

func filtered_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var query := search_text.strip_edges().to_lower()
	for entry in entries:
		if not bool(enabled_levels.get(int(entry.get("level", 0)), true)):
			continue
		if not query.is_empty():
			# 搜索范围刻意**不含** file 路径：文件名几乎每条警告/错误都相同，
			# 纳入后搜「gd」会命中全部报错，反而让搜索失去筛选意义。
			var haystack := "%s %s %s %s" % [
				str(entry.get("message", "")), str(entry.get("source", "")),
				str(entry.get("detail", "")), str(entry.get("stack", ""))]
			if not haystack.to_lower().contains(query):
				continue
		# 列表用压缩后的时间（时分秒）；原始带日期的值保留在 time 里供导出核对
		var view: Dictionary = entry.duplicate()
		view["time_text"] = short_time(str(entry.get("time", "")))
		out.append(view)
	return out

func level_count(level: int) -> int:
	var count := 0
	for entry in entries:
		if int(entry.get("level", 0)) == level:
			count += int(entry.get("count", 1))
	return count

## 清空展示：同时清 GLogger 的缓冲，使面板与后续采集保持一致。
## 【不动磁盘日志】玩家反馈问题仍需要完整日志文件。
func clear() -> void:
	var logger := _logger()
	if logger != null:
		logger.clear_ring()
	entries.clear()
	paused_count = 0
	var state := {"seq": 0}
	if logger != null:
		state = logger.get_ring_state()
	# 清空后序号可能继续增长，重新对齐避免把旧条目又拉回来
	_last_seq = int(state.get("seq", 0))

## 导出当前筛选结果为可粘贴的文本（含调用栈，便于贴给开发者）
func export_filtered() -> String:
	var lines := PackedStringArray()
	lines.append(I18n.fmt("=== Touhou Mix CE · 日志导出 (%s) ===", [Time.get_datetime_string_from_system()]))
	lines.append(I18n.fmt("平台: %s   版本: %s", [OS.get_name(), str(Engine.get_version_info().get("string", ""))]))
	lines.append("")
	for entry in filtered_entries():
		var line := "%s [%s] [%s] %s" % [
			short_time(str(entry.get("time", ""))), level_name(int(entry.get("level", 0))),
			str(entry.get("source", "")), str(entry.get("message", ""))]
		var repeats := int(entry.get("count", 1))
		if repeats > 1:
			line += "  (×%d)" % repeats
		lines.append(line)
		if not str(entry.get("file", "")).is_empty():
			lines.append(I18n.fmt("    位置: %s:%d", [entry.get("file", ""), entry.get("line", 0)]))
		var stack := str(entry.get("stack", ""))
		if not stack.is_empty():
			lines.append(stack)
	return "\n".join(lines)

## 把 `GLogger` 的完整日期时间（2026-12-11T00:47:12）压成时分秒（00:47:12）。
##
## 【为什么要压】列表的时间列只有百来像素，完整日期必然被省略号吃掉，
## 结果是「每条都显示同一个 2026-12-1…」，等于没有时间信息。
## 日期属于「本次会话」这一层信息，放在面板底部统一说明即可。
static func short_time(raw: String) -> String:
	if raw.is_empty():
		return ""
	var t := raw
	# 兼容 "T" 分隔与空格分隔两种系统格式
	var sep := t.rfind("T")
	if sep < 0:
		sep = t.rfind(" ")
	if sep >= 0 and sep + 1 < t.length():
		t = t.substr(sep + 1)
	return t

## 单条日志的完整文本（供「复制此条日志」）
func export_entry(entry: Dictionary) -> String:
	var lines := PackedStringArray()
	lines.append("%s [%s] [%s] %s" % [
		short_time(str(entry.get("time", ""))), level_name(int(entry.get("level", 0))),
		str(entry.get("source", "")), str(entry.get("message", ""))])
	if not str(entry.get("file", "")).is_empty():
		lines.append(I18n.fmt("位置: %s:%d", [entry.get("file", ""), entry.get("line", 0)]))
	var stack := str(entry.get("stack", ""))
	if not stack.is_empty():
		lines.append(stack)
	return "\n".join(lines)

static func level_name(level: int) -> String:
	return ["DEBUG", "INFO", "WARN", "ERROR"][clampi(level, 0, 3)]
