extends RefCounted

## 回放加载器：拉取回放元数据与二进制、准备谱面并运行共享回放模拟，产出可直接交给 PlayView 的回放数据包。
## 另提供成绩详情用的回放统计加载（准度曲线与时间偏移），结果按成绩 ID 缓存。
## 只负责数据准备，不切换 UI 状态。

## 下载谱面后等待曲库重载完成的最长时间（毫秒）
const MAX_CHART_WAIT_MS := 8000
## 回放统计内存缓存条数上限
const STATS_CACHE_LIMIT := 32

## 所有实例共享回放播放互斥与统计缓存，避免重复加载同一回放
static var _playback_busy: bool = false
## 进行中的统计加载数量，仅用于状态查询
static var _stats_active: int = 0
static var _stats_cache: Dictionary = {}
static var _stats_cache_order: Array[int] = []


func is_busy() -> bool:
	return _playback_busy or _stats_active > 0


## 读取已缓存的成绩统计副本；未缓存返回空字典
static func get_cached_stats(score_id: int) -> Dictionary:
	if score_id <= 0 or not _stats_cache.has(score_id):
		return {}
	var cached: Variant = _stats_cache[score_id]
	if not (cached is Dictionary):
		return {}
	return (cached as Dictionary).duplicate(true)


## 读取并模拟一条成绩的回放。
## cancel_check 为可选取消回调，返回 true 时尽快中止加载。
## 返回 { ok: bool, payload: Dictionary, stats: Dictionary, error_text: String }
func load_replay(record: Dictionary, cancel_check: Callable = Callable()) -> Dictionary:
	if _playback_busy:
		return _fail("正在加载另一条回放，请稍候")
	_playback_busy = true
	var result: Dictionary = await _load_inner(record, false, cancel_check)
	_playback_busy = false
	return result


## 仅计算成绩详情所需统计（准度曲线、时间偏移分布），不触发界面提示与弹窗关闭。
## cancel_check 为可选取消回调，返回 true 时尽快中止加载。
## 返回 { ok: bool, payload: Dictionary, stats: Dictionary, error_text: String }
func load_replay_stats(record: Dictionary, cancel_check: Callable = Callable()) -> Dictionary:
	var score_id := _score_id_of(record)
	if score_id <= 0:
		return _fail("该成绩缺少回放标识")
	if _stats_cache.has(score_id):
		var cached: Dictionary = _stats_cache[score_id]
		return { "ok": true, "payload": {}, "stats": cached.duplicate(true), "error_text": "" }
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	_stats_active += 1
	var result: Dictionary = await _load_inner(record, true, cancel_check)
	_stats_active -= 1
	if bool(result.get("ok", false)):
		_cache_stats(score_id, result.get("stats", {}) as Dictionary)
	return result


func _is_cancelled(cancel_check: Callable) -> bool:
	return cancel_check.is_valid() and bool(cancel_check.call())


func _load_inner(record: Dictionary, stats_only: bool, cancel_check: Callable = Callable()) -> Dictionary:
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	if record.is_empty():
		return _fail("成绩记录为空，无法查看回放")
	if bool(record.get("_is_local_best", false)):
		return _fail("本地离线成绩不支持查看回放")
	var score_id := _score_id_of(record)
	if score_id <= 0:
		return _fail("该成绩缺少回放标识")
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return _fail("当前未连接在线服务，无法查看回放")
	if ServiceHub.score == null:
		GLogger.warning("ReplayLauncher: ScoreManager 不可用", "Replay")
		return _fail("成绩服务不可用，无法查看回放")

	if not stats_only:
		if PopupWindow.instance != null:
			PopupWindow.instance.close_score_detail()
		EvtBus.notify("正在加载回放…")

	var meta_res: Dictionary = await ServiceHub.score.fetch_replay_meta(score_id)
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	if not bool(meta_res.get("ok", false)):
		return _fail(_map_meta_error(meta_res))
	var meta_data: Variant = meta_res.get("data", {})
	if not (meta_data is Dictionary):
		GLogger.warning("ReplayLauncher: 回放元数据格式异常", "Replay")
		return _fail("获取回放信息失败")
	var meta: Dictionary = meta_data
	var midi_hash := _meta_str(meta, "midiHash")
	if midi_hash.is_empty():
		midi_hash = _record_midi_hash(record)
	if midi_hash.is_empty():
		return _fail("回放缺少谱面标识")

	var dl_res: Dictionary = await ServiceHub.score.download_replay(score_id)
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	if not bool(dl_res.get("ok", false)):
		return _fail(_map_download_error(dl_res))
	var replay_bytes: PackedByteArray = dl_res.get("body", PackedByteArray())
	if replay_bytes.is_empty():
		return _fail("回放数据为空")

	var midi_result: Dictionary = await _resolve_midi(midi_hash, not stats_only, cancel_check)
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	if not bool(midi_result.get("ok", false)):
		return _fail(str(midi_result.get("error_text", "找不到对应谱面")))
	var midi: MidiData = midi_result.get("midi")
	if midi == null:
		return _fail("找不到对应谱面")
	if ServiceHub.playback == null:
		GLogger.warning("ReplayLauncher: PlaybackDisplay 不可用", "Replay")
		return _fail("播放器不可用，无法查看回放")
	if not ServiceHub.playback.ensure_parsed(midi):
		GLogger.warning("ReplayLauncher: 谱面解析失败 (%s)" % midi_hash, "Replay")
		return _fail("谱面解析失败，无法查看回放")
	var midi_path := midi.midi_file_path
	if midi_path.is_empty():
		return _fail("找不到谱面文件，无法查看回放")
	var midi_bytes := FileAccess.get_file_as_bytes(midi_path)
	if midi_bytes.is_empty():
		return _fail("读取谱面文件失败")

	var viewer := ReplayViewerNative.new()
	if not viewer.Load(replay_bytes):
		GLogger.warning("ReplayLauncher: 回放解析失败: %s" % viewer.GetLastError(), "Replay")
		return _fail("回放数据解析失败：%s" % viewer.GetLastError())
	var header: Dictionary = viewer.GetHeader()
	if header.is_empty():
		return _fail("回放头部信息缺失")
	if not viewer.GenerateChart(midi_bytes):
		GLogger.warning("ReplayLauncher: 谱面重建失败: %s" % viewer.GetLastError(), "Replay")
		return _fail("回放谱面重建失败：%s" % viewer.GetLastError())
	var chart: Dictionary = {}
	if not stats_only:
		chart = viewer.GetChartArrays()
		if chart.is_empty():
			return _fail("回放谱面数据缺失")
	if not viewer.Simulate():
		GLogger.warning("ReplayLauncher: 回放模拟失败: %s" % viewer.GetLastError(), "Replay")
		return _fail("回放模拟失败：%s" % viewer.GetLastError())
	var claim: Dictionary = viewer.GetResultClaim()
	if claim.is_empty():
		GLogger.warning("ReplayLauncher: 回放结果缺失", "Replay")
		return _fail("回放结果缺失")
	var stats: Dictionary = viewer.GetReplayStats()
	if stats_only:
		if stats.is_empty():
			GLogger.warning("ReplayLauncher: 回放统计缺失: %s" % viewer.GetLastError(), "Replay")
			return _fail("回放统计计算失败")
		return { "ok": true, "payload": {}, "stats": stats, "error_text": "" }
	var lane_count: int = viewer.GetLaneCount()
	if lane_count <= 0:
		GLogger.warning("ReplayLauncher: 回放轨道数无效: %d" % lane_count, "Replay")
		return _fail("回放轨道数据无效")
	var judgments: Array = viewer.GetJudgments()
	var score_updates: Array = viewer.GetScoreUpdates()
	var verify_diffs: Array = viewer.GetVerifyDiffs()
	var player_name := str(record.get("displayName", "")).strip_edges()
	if player_name.is_empty():
		player_name = str(record.get("username", "")).strip_edges()
	var payload := {
		"midi": midi,
		"midi_hash": midi_hash,
		"score_id": score_id,
		"meta": meta,
		"header": header,
		"chart": chart,
		"lane_count": lane_count,
		"judgments": judgments,
		"score_updates": score_updates,
		"claim": claim,
		"verify_diffs": verify_diffs,
		"judgment_count": viewer.GetJudgmentCount(),
		"chart_fingerprint": viewer.GetChartFingerprint(),
		"config_fingerprint": viewer.GetConfigFingerprint(),
		"player_name": player_name,
		"touch_events": viewer.GetTouchEvents(),
		"key_events": viewer.GetKeyEvents(),
	}
	GLogger.info("Replay loaded: score=%d judgments=%d updates=%d diffs=%d" % [
		score_id, judgments.size(), score_updates.size(), verify_diffs.size()], "Replay")
	return { "ok": true, "payload": payload, "stats": stats, "error_text": "" }


func _cache_stats(score_id: int, stats: Dictionary) -> void:
	if stats.is_empty():
		return
	if _stats_cache_order.has(score_id):
		_stats_cache_order.erase(score_id)
	_stats_cache_order.append(score_id)
	_stats_cache[score_id] = stats.duplicate(true)
	while _stats_cache_order.size() > STATS_CACHE_LIMIT:
		var oldest: int = _stats_cache_order.pop_front()
		_stats_cache.erase(oldest)


## 查找本地谱面；缺失时尝试联网下载并等待曲库重载
func _resolve_midi(midi_hash: String, notify_download: bool, cancel_check: Callable = Callable()) -> Dictionary:
	if _is_cancelled(cancel_check):
		return { "ok": false, "midi": null, "error_text": "已取消" }
	var midi: MidiData = _find_local_midi(midi_hash)
	if midi != null:
		return { "ok": true, "midi": midi, "error_text": "" }
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return { "ok": false, "midi": null, "error_text": "本地没有该谱面且当前未联网，无法查看回放" }
	if ServiceHub.resource == null:
		GLogger.warning("ReplayLauncher: ResourceManager 不可用", "Replay")
		return { "ok": false, "midi": null, "error_text": "资源管理器不可用，无法下载谱面" }
	if notify_download:
		EvtBus.notify("正在下载对应谱面…")
	var dl: Dictionary = await ServiceHub.resource.download_chart(midi_hash)
	if _is_cancelled(cancel_check):
		return { "ok": false, "midi": null, "error_text": "已取消" }
	if not bool(dl.get("ok", false)):
		GLogger.warning("ReplayLauncher: 谱面下载失败: %s" % str(dl.get("error", "")), "Replay")
		return { "ok": false, "midi": null, "error_text": "找不到对应谱面，且下载失败" }
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		GLogger.warning("ReplayLauncher: 场景树不可用，无法等待曲库重载", "Replay")
		return { "ok": false, "midi": null, "error_text": "谱面下载后未能载入，请稍后重试" }
	var deadline := Time.get_ticks_msec() + MAX_CHART_WAIT_MS
	while midi == null and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		if _is_cancelled(cancel_check):
			return { "ok": false, "midi": null, "error_text": "已取消" }
		midi = _find_local_midi(midi_hash)
	if midi == null:
		GLogger.warning("ReplayLauncher: 谱面下载后曲库未就绪 (%s)" % midi_hash, "Replay")
		return { "ok": false, "midi": null, "error_text": "谱面下载后未能载入，请稍后重试" }
	return { "ok": true, "midi": midi, "error_text": "" }


func _find_local_midi(midi_hash: String) -> MidiData:
	var midi: MidiData = DataMGR.get_midi_by_id(midi_hash)
	if midi != null:
		return midi
	if ServiceHub.fs != null:
		var lookup: Dictionary = ServiceHub.fs.lookup_chart(midi_hash)
		var folder := str(lookup.get("folder_name", ""))
		if not folder.is_empty():
			midi = DataMGR.get_midi_by_id(folder)
	return midi


func _score_id_of(record: Dictionary) -> int:
	for key in ["id", "scoreId", "score_id"]:
		if record.has(key) and record[key] != null:
			return int(record[key])
	return 0


func _record_midi_hash(record: Dictionary) -> String:
	for key in ["_midi_hash", "midiHash", "midi_hash"]:
		if record.has(key) and record[key] != null:
			var text := str(record[key]).strip_edges()
			if not text.is_empty() and text != "<null>":
				return text
	return ""


func _meta_str(meta: Dictionary, camel: String) -> String:
	for key in [camel, camel.to_snake_case()]:
		if meta.has(key) and meta[key] != null:
			var text := str(meta[key]).strip_edges()
			if not text.is_empty() and text != "<null>":
				return text
	return ""


func _map_meta_error(res: Dictionary) -> String:
	var err := str(res.get("error", ""))
	var status := int(res.get("status", 0))
	if err == "replay_not_found" or status == 404:
		return "该成绩暂无回放"
	if err == "replay_corrupt":
		return "回放数据已损坏，无法查看"
	if err == "network_not_ready" or status == 0:
		return "当前未连接在线服务，无法查看回放"
	return "获取回放信息失败，请稍后重试"


func _map_download_error(res: Dictionary) -> String:
	var err := str(res.get("error", ""))
	var status := int(res.get("status", 0))
	if err == "replay_not_found" or status == 404:
		return "该成绩暂无回放"
	if err == "empty_replay_body" or err == "replay_corrupt" or err == "invalid_binary_response":
		return "回放数据无效或已损坏"
	if err == "network_not_ready" or status == 0:
		return "当前未连接在线服务，无法查看回放"
	return "回放下载失败，请稍后重试"


func _fail(text: String) -> Dictionary:
	return { "ok": false, "payload": {}, "stats": {}, "error_text": text }
