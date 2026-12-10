## 日志面板的内存展示模型。
## 当前使用内置示例；后续接入时在生产者线程入队，主线程取快照刷新本模型。
extends RefCounted

enum Level { DEBUG, INFO, WARNING, ERROR }

var entries: Array[Dictionary] = []
var enabled_levels: Dictionary = {0: true, 1: true, 2: true, 3: true}
var search_text: String = ""
var following: bool = true
var paused_count: int = 0
var _sample_timer: float = 0.0
var _tick: int = 0

func _init() -> void:
	entries = _sample_entries()

func filtered_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var query := search_text.strip_edges().to_lower()
	for entry in entries:
		if not bool(enabled_levels.get(int(entry.get("level", 0)), true)):
			continue
		if not query.is_empty():
			var haystack := "%s %s %s %s %s" % [
				str(entry.get("message", "")), str(entry.get("source", "")),
				str(entry.get("detail", "")), str(entry.get("stack", "")),
				str(entry.get("code", ""))]
			if not haystack.to_lower().contains(query):
				continue
		out.append(entry)
	return out

func level_count(level: int) -> int:
	var count := 0
	for entry in entries:
		if int(entry.get("level", 0)) == level:
			count += 1
	return count

func clear() -> void:
	entries.clear()
	paused_count = 0

## 恢复内置示例（仅 UI 原型用；接入真实日志后应删除或改为读取真实快照）
func reset_samples() -> void:
	entries = _sample_entries()
	paused_count = 0
	_sample_timer = 0.0
	_tick = 0

func tick_demo(delta: float) -> bool:
	_sample_timer += delta
	if _sample_timer < 9.0:
		return false
	_sample_timer = 0.0
	_tick += 1
	if _tick % 3 == 0:
		append_sample({
			"level": Level.DEBUG, "source": "KeySequence", "time": Time.get_time_string_from_system(),
			"message": "按键序列缓存命中，复用现有序列 (chart_id: 1042)"})
	else:
		append_sample({
			"level": Level.INFO, "source": "Playback", "time": Time.get_time_string_from_system(),
			"message": "音频设备状态正常 · 输出延迟 10.0 ms · 缓冲区 512 samples"})
	return true

func append_sample(entry: Dictionary) -> void:
	# 展示重复合并的 UI 形态，不向磁盘或现有 GLogger 写任何数据。
	if not entries.is_empty():
		var last := entries.back() as Dictionary
		if last.get("message", "") == entry.get("message", "") \
				and last.get("level", -1) == entry.get("level", -2):
			last["count"] = int(last.get("count", 1)) + 1
			last["time"] = entry.get("time", last.get("time", ""))
	else:
		entries.append(entry)
	if not following:
		paused_count += 1

func export_filtered() -> String:
	var lines := PackedStringArray(["=== Touhou Mix CE · 日志导出（UI 示例） ==="])
	for entry in filtered_entries():
		var line := "%s [%s] [%s] %s" % [
			str(entry.get("time", "")), level_name(int(entry.get("level", 0))),
			str(entry.get("source", "")), str(entry.get("message", ""))]
		if int(entry.get("count", 1)) > 1:
			line += " ×%d" % int(entry.get("count", 1))
		lines.append(line)
		if not str(entry.get("detail", "")).is_empty():
			lines.append("    %s:%s · %s" % [entry.get("file", ""), entry.get("line", 0), entry.get("code", "")])
			lines.append("    " + str(entry.get("detail", "")))
			lines.append(str(entry.get("stack", "")))
	return "\n".join(lines)

static func level_name(level: int) -> String:
	return ["DEBUG", "INFO", "WARN", "ERROR"][clampi(level, 0, 3)]

static func _sample_entries() -> Array[Dictionary]:
	return [
		{"level": Level.DEBUG, "time": "23:08:12.041", "source": "Main",
			"message": "核心服务初始化完成，共注册 24 个服务"},
		{"level": Level.INFO, "time": "23:08:12.286", "source": "FileSystem",
			"message": "资源扫描完成 · 91 个专辑 / 2,332 份谱面 · 耗时 245 ms"},
		{"level": Level.INFO, "time": "23:08:13.102", "source": "ThemeManager",
			"message": "主题「Midnight Blue」已应用 · 深色模式"},
		{"level": Level.DEBUG, "time": "23:08:14.659", "source": "ChartDB",
			"message": "谱面索引加载完成 · cache HIT · 2,332 records"},
		{"level": Level.INFO, "time": "23:08:15.031", "source": "AudioManager",
			"message": "音频设备已就绪 · WASAPI · 48,000 Hz · 512 samples"},
		{"level": Level.WARNING, "time": "23:08:17.425", "source": "ResourceManager",
			"message": "谱面封面加载失败，已使用默认封面", "count": 2,
			"file": "res://Core/ResourceManager.gd", "line": 428, "code": "COVER_LOAD_FAILED",
			"detail": "封面资源响应格式不受支持。游戏可以继续运行，但对应谱面将暂时显示默认封面。\nchart: 少女綺想曲 ～ Dream Battle · hash: 2c64a9f1…",
			"stack": "调用堆栈\n  at ResourceManager._on_cover_loaded() :428\n  at HTTPRequest._on_request_completed() :1\n  at CoverLoader._process_queue() :186"},
		{"level": Level.INFO, "time": "23:08:19.007", "source": "AuthManager",
			"message": "登录状态恢复成功 · 玩家「Hakurei_Reimu」"},
		{"level": Level.ERROR, "time": "23:08:21.783", "source": "ScoreManager",
			"message": "成绩上传失败：服务器连接超时，将在稍后自动重试",
			"file": "res://Core/ScoreManager.gd", "line": 612, "code": "NETWORK_TIMEOUT",
			"detail": "请求超过 10,000 ms 未收到响应。成绩已安全保存在本地，不会丢失。\nPOST /api/scores · attempt 1/3 · retry in 30s",
			"stack": "调用堆栈\n  at ScoreManager._upload_score_inner() :612\n  at NetManager._request_async() :294\n  at HTTPRequest._on_request_completed() :1\n\n--- 内部异常 ---\nSystem.TimeoutException: The operation has timed out."},
		{"level": Level.DEBUG, "time": "23:08:22.145", "source": "InputManager",
			"message": "按键映射已加载 · 7K · device: keyboard"},
		{"level": Level.INFO, "time": "23:08:24.538", "source": "ScoreManager",
			"message": "本地成绩已保存 · BAD 3 / MISS 1 · 成绩将在联网后同步"},
		{"level": Level.DEBUG, "time": "23:08:25.000", "source": "MemoryGC",
			"message": "内存状态正常 · 当前纹理缓存 142 MB"},
	]
