extends RefCounted

## 回放加载器：拉取回放元数据与二进制、准备谱面并运行共享回放模拟，产出可直接交给 PlayView 的回放数据包。
## 另提供成绩详情用的回放统计加载（准度曲线与时间偏移），结果按成绩 ID 缓存。
## 只负责数据准备，不切换 UI 状态。

## 在线内容缓存（回放统计持久化）
const OnlineCache := preload("res://Core/OnlineContentCache.gd")
## 本地回放诊断文件（中途退出 W 局的回放来源）
const ReplayDiagnosticsLib := preload("res://Game/ReplayDiagnostics.gd")
## 下载谱面后等待曲库重载完成的最长时间（毫秒）
const MAX_CHART_WAIT_MS := 8000
## 回放统计内存缓存条数上限
const STATS_CACHE_LIMIT := 32
## 回放统计持久化缓存命名空间
const STATS_CACHE_NAMESPACE := "replays"

## 所有实例共享回放播放互斥与统计缓存，避免重复加载同一回放
static var _playback_busy: bool = false
## 进行中的统计加载数量，仅用于状态查询
static var _stats_active: int = 0
static var _stats_cache: Dictionary = {}
static var _stats_cache_order: Array[String] = []


func is_busy() -> bool:
	return _playback_busy or _stats_active > 0


## 当前服务器地址；用于内存统计缓存按服务器隔离
static func _current_server_url() -> String:
	if ServiceHub.net != null:
		var url := str(ServiceHub.net.server_url).strip_edges()
		if not url.is_empty():
			return url
	if ServiceHub.config == null:
		GLogger.warning("ReplayLauncher: ConfigManager 不可用，无法读取服务器地址", "Replay")
		return ""
	return str(ServiceHub.config.get_string("server_address", "")).strip_edges()


## 内存统计缓存键：成绩 ID 加当前服务器地址，切换服务器后互不串用
static func _stats_memory_key(score_id: int) -> String:
	return "%d@%s" % [score_id, _current_server_url()]


## 持久化统计缓存键（v5 起恒定准度也会保留首尾两点）
static func _stats_disk_key(score_id: int) -> String:
	return "stats5|%d" % score_id


## 读取已缓存的成绩统计副本：先查内存缓存，未命中再读持久化缓存；未缓存返回空字典
static func get_cached_stats(score_id: int) -> Dictionary:
	if score_id <= 0:
		return {}
	var memory_key := _stats_memory_key(score_id)
	if _stats_cache.has(memory_key):
		var cached: Variant = _stats_cache[memory_key]
		if cached is Dictionary:
			_touch_stats_memory(memory_key)
			return (cached as Dictionary).duplicate(true)
		GLogger.warning("ReplayLauncher: 内存统计缓存格式异常 (score=%d)" % score_id, "Replay")
		_stats_cache.erase(memory_key)
		_stats_cache_order.erase(memory_key)
	if not OnlineCache.is_read_allowed():
		return {}
	var entry: Dictionary = OnlineCache.read(STATS_CACHE_NAMESPACE, _stats_disk_key(score_id))
	if entry.is_empty():
		return {}
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not (payload is Dictionary):
		GLogger.warning("ReplayLauncher: 磁盘统计缓存格式异常 (score=%d)" % score_id, "Replay")
		return {}
	var stats: Dictionary = payload
	_store_stats_memory(score_id, stats)
	return stats.duplicate(true)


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
	var cached: Dictionary = get_cached_stats(score_id)
	if not cached.is_empty():
		return { "ok": true, "payload": {}, "stats": cached, "error_text": "" }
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
	if ServiceHub.score == null:
		GLogger.warning("ReplayLauncher: ScoreManager 不可用", "Replay")
		return _fail("成绩服务不可用，无法查看回放")
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		# 本地回放缓存或本地回放诊断文件（如 W 中途退出局）不依赖网络
		if not ServiceHub.score.is_replay_data_cached(score_id) \
				and not ReplayDiagnosticsLib.has_local_replay(score_id):
			return _fail("当前未连接在线服务，无法查看回放")

	var meta_res: Dictionary = await ServiceHub.score.fetch_replay_meta(score_id)
	if _is_cancelled(cancel_check):
		return _fail("已取消")
	var local_diagnostic_blob := PackedByteArray()
	var use_local_diagnostic := false
	if not bool(meta_res.get("ok", false)):
		# 服务端不存回放（如 W 中途退出）时，回放诊断目录中的本地回放作为来源
		local_diagnostic_blob = ReplayDiagnosticsLib.read_local_replay(score_id)
		if not local_diagnostic_blob.is_empty():
			var local_meta := _build_local_diagnostic_meta(local_diagnostic_blob)
			if not local_meta.is_empty():
				meta_res = { "ok": true, "status": 200, "data": local_meta, "result_code": 0, "error": "" }
				use_local_diagnostic = true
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

	var replay_bytes := PackedByteArray()
	if use_local_diagnostic:
		replay_bytes = local_diagnostic_blob
	else:
		var expected_bytes := _meta_int(meta, "payloadBytes")
		var show_download_progress := false
		var download_progress := Callable()
		if not stats_only and not ServiceHub.score.is_replay_data_cached(score_id):
			show_download_progress = true
			_download_progress_begin()
			download_progress = _download_progress_set
		var dl_res: Dictionary = await ServiceHub.score.download_replay(
			score_id, download_progress, expected_bytes)
		if show_download_progress:
			_download_progress_end()
		if _is_cancelled(cancel_check):
			return _fail("已取消")
		if not bool(dl_res.get("ok", false)):
			return _fail(_map_download_error(dl_res))
		replay_bytes = dl_res.get("body", PackedByteArray())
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
		return _fail(I18n.fmt("回放数据解析失败：%s", [viewer.GetLastError()]))
	var header: Dictionary = viewer.GetHeader()
	if header.is_empty():
		return _fail("回放头部信息缺失")
	if not viewer.GenerateChart(midi_bytes):
		GLogger.warning("ReplayLauncher: 谱面重建失败: %s" % viewer.GetLastError(), "Replay")
		return _fail(I18n.fmt("回放谱面重建失败：%s", [viewer.GetLastError()]))
	var chart: Dictionary = {}
	if not stats_only:
		chart = viewer.GetChartArrays()
		if chart.is_empty():
			return _fail("回放谱面数据缺失")
	var simulated: bool = viewer.SimulateForStats() if stats_only else viewer.Simulate()
	if not simulated:
		GLogger.warning("ReplayLauncher: 回放模拟失败: %s" % viewer.GetLastError(), "Replay")
		return _fail(I18n.fmt("回放模拟失败：%s", [viewer.GetLastError()]))
	var claim: Dictionary = viewer.GetResultClaim()
	if claim.is_empty():
		GLogger.warning("ReplayLauncher: 回放结果缺失", "Replay")
		return _fail("回放结果缺失")
	var stats: Dictionary = viewer.GetReplayStats()
	if stats_only and stats.is_empty():
		GLogger.warning("ReplayLauncher: 回放统计缺失: %s" % viewer.GetLastError(), "Replay")
		return _fail("回放统计计算失败")
	if not stats.is_empty():
		_merge_header_stats(stats, header)
		_merge_track_configs(stats, midi, header)
	elif not stats_only:
		GLogger.warning("ReplayLauncher: 回放统计缺失: %s" % viewer.GetLastError(), "Replay")
	if stats_only:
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
		"end_time_ms": viewer.GetEndTimeMs(),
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
	var plain := _plain_stats(stats)
	_store_stats_memory(score_id, plain)
	OnlineCache.write(STATS_CACHE_NAMESPACE, _stats_disk_key(score_id), plain)


## 统计中的直方图/分档计数统一转成普通 Array，保证写入 JSON 缓存后语义不变
static func _plain_stats(stats: Dictionary) -> Dictionary:
	var out: Dictionary = stats.duplicate(true)
	for key in ["timingHistogram", "perfectTimingCounts"]:
		if not out.has(key):
			continue
		var raw: Variant = out[key]
		if raw is PackedInt32Array or raw is PackedFloat32Array or raw is Array:
			var items: Array = []
			for item in raw:
				items.append(int(item))
			out[key] = items
	return out


## 写入内存统计缓存并维护 LRU 顺序
static func _store_stats_memory(score_id: int, stats: Dictionary) -> void:
	if stats.is_empty():
		return
	var memory_key := _stats_memory_key(score_id)
	_stats_cache[memory_key] = _plain_stats(stats)
	_touch_stats_memory(memory_key)
	while _stats_cache_order.size() > STATS_CACHE_LIMIT:
		var oldest: String = _stats_cache_order.pop_front()
		_stats_cache.erase(oldest)


## 把内存缓存键移到 LRU 队尾
static func _touch_stats_memory(memory_key: String) -> void:
	if _stats_cache_order.has(memory_key):
		_stats_cache_order.erase(memory_key)
	_stats_cache_order.append(memory_key)


## 把回放头中后端未暴露但弹窗需要的字段补充进统计结果；已有字段与空值不覆盖
func _merge_header_stats(stats: Dictionary, header: Dictionary) -> void:
	var judge: Variant = header.get("judge", null)
	if judge is Dictionary:
		var judge_dict: Dictionary = judge
		if judge_dict.has("keyboardMode") and judge_dict["keyboardMode"] != null:
			if judge_dict["keyboardMode"] is bool:
				if not stats.has("keyboardMode"):
					stats["keyboardMode"] = judge_dict["keyboardMode"]
			else:
				GLogger.warning("ReplayLauncher: 回放头部 keyboardMode 类型异常", "Replay")
		if judge_dict.has("laneCount") and judge_dict["laneCount"] != null:
			if (judge_dict["laneCount"] is int) or (judge_dict["laneCount"] is float):
				if not stats.has("effectiveLaneCount"):
					stats["effectiveLaneCount"] = int(judge_dict["laneCount"])
			else:
				GLogger.warning("ReplayLauncher: 回放头部 laneCount 类型异常", "Replay")
		_merge_judge_display_stats(stats, judge_dict)
	else:
		GLogger.warning("ReplayLauncher: 回放头部缺少判定配置", "Replay")
	var claim: Variant = header.get("claim", null)
	if claim is Dictionary:
		var claim_dict: Dictionary = claim
		if claim_dict.has("playDurationMs") and claim_dict["playDurationMs"] != null:
			if (claim_dict["playDurationMs"] is int) or (claim_dict["playDurationMs"] is float):
				if not stats.has("playDurationMs"):
					stats["playDurationMs"] = float(claim_dict["playDurationMs"])
			else:
				GLogger.warning("ReplayLauncher: 回放头部 playDurationMs 类型异常", "Replay")
	else:
		GLogger.warning("ReplayLauncher: 回放头部缺少成绩声明", "Replay")
	var platform: Variant = header.get("platform", null)
	if platform is Dictionary:
		var platform_dict: Dictionary = platform
		if platform_dict.has("os") and platform_dict["os"] != null:
			var os_text := str(platform_dict["os"]).strip_edges()
			if not os_text.is_empty():
				if not stats.has("platform"):
					stats["platform"] = os_text
			else:
				GLogger.warning("ReplayLauncher: 回放头部平台系统为空", "Replay")
	else:
		GLogger.warning("ReplayLauncher: 回放头部缺少平台信息", "Replay")


## 把回放头 judge 中的下落、判定与外观参数补全为配置页可直接展示的字段；LUT 仅用于推断模式，不写入统计缓存
func _merge_judge_display_stats(stats: Dictionary, judge: Dictionary) -> void:
	var fall_pre := _dict_float_opt(judge, "fallPreMs")
	if bool(fall_pre["found"]) and float(fall_pre["value"]) > 0.0:
		_set_stat_if_absent(stats, "note_fall_time", float(fall_pre["value"]) / 1000.0)
	var fall_mode := _infer_note_fall_mode(judge)
	if fall_mode >= 0:
		_set_stat_if_absent(stats, "note_fall_mode", fall_mode)
	var fall_speed := _dict_float_opt(judge, "fallSpeed")
	var after_speed_inv := _dict_float_opt(judge, "afterSpeedInv")
	if bool(fall_speed["found"]) and bool(after_speed_inv["found"]):
		var speed_value := float(fall_speed["value"])
		var inv_value := float(after_speed_inv["value"])
		if speed_value > 0.0 and inv_value > 0.0:
			var multiplier := 1.0 / (speed_value * inv_value)
			if multiplier > 0.0 and not is_nan(multiplier) and not is_inf(multiplier):
				_set_stat_if_absent(stats, "note_fall_speed_after_judge_multiplier", multiplier)
	var judge_mode := _dict_int_opt(judge, "judgeMode")
	if bool(judge_mode["found"]):
		_set_stat_if_absent(stats, "judge_criteria", int(judge_mode["value"]))
	var judge_window := _dict_int_opt(judge, "judgeWindowMs")
	if bool(judge_window["found"]):
		var window_idx := _judge_window_option_index(int(judge_window["value"]))
		if window_idx >= 0:
			_set_stat_if_absent(stats, "judge_window_ms", window_idx)
	var invalid_timing := _dict_int_opt(judge, "judgeInvalidTiming")
	if bool(invalid_timing["found"]):
		_set_stat_if_absent(stats, "judge_invalid_timing", int(invalid_timing["value"]))
	if judge.has("checkSlideWhenFingerUp") and judge["checkSlideWhenFingerUp"] is bool:
		_set_stat_if_absent(stats, "check_instant_blocks_when_finger_up",
			bool(judge["checkSlideWhenFingerUp"]))
	if judge.has("onlyPerfectSlides") and judge["onlyPerfectSlides"] is bool:
		_set_stat_if_absent(stats, "only_perfect_instant_blocks_before_judge",
			bool(judge["onlyPerfectSlides"]))
	if judge.has("longConnectCenter") and judge["longConnectCenter"] is bool:
		_set_stat_if_absent(stats, "long_connect_center", bool(judge["longConnectCenter"]))
	var viewport_height := _dict_float_opt(judge, "viewportHeight")
	var judge_line_y := _dict_float_opt(judge, "judgeLineY")
	if bool(viewport_height["found"]) and bool(judge_line_y["found"]):
		var vp_height := float(viewport_height["value"])
		var line_y := float(judge_line_y["value"])
		if vp_height > 1.0 and line_y >= 0.0:
			var offset_px := vp_height - line_y
			if offset_px >= 0.0:
				_set_stat_if_absent(stats, "judge_line_position", int(round(offset_px)))
	var judge_width := _dict_float_opt(judge, "noteJudgeWidth")
	if bool(judge_width["found"]) and float(judge_width["value"]) > 0.0:
		_set_stat_if_absent(stats, "note_judge_width", float(judge_width["value"]))
	var visual_width := _dict_float_opt(judge, "noteVisualWidth")
	if bool(visual_width["found"]) and float(visual_width["value"]) > 0.0:
		_set_stat_if_absent(stats, "note_visual_width", float(visual_width["value"]))
	var windows_raw: Variant = judge.get("windows", null)
	if windows_raw is Dictionary:
		var windows: Dictionary = windows_raw
		var window_keys: Dictionary = {
			"perfect": "perfect_time",
			"great": "great_time",
			"good": "good_time",
			"bad": "bad_time",
		}
		for source_key in window_keys.keys():
			var window_raw := _dict_float_opt(windows, str(source_key))
			if bool(window_raw["found"]) and float(window_raw["value"]) >= 0.0:
				_set_stat_if_absent(stats, str(window_keys[source_key]),
					float(window_raw["value"]) / 1000.0)
	else:
		GLogger.warning("ReplayLauncher: 回放头部缺少判定窗口配置", "Replay")


## 通过回放头保存的缓动查表推断下落模式：0=匀速, 1=加速下落, 2=自定义；无法判断返回 -1
func _infer_note_fall_mode(judge: Dictionary) -> int:
	var before_lut: Variant = judge.get("beforeCurveLut", null)
	var after_lut: Variant = judge.get("afterCurveLut", null)
	if _curve_lut_size(before_lut) < 2 or _curve_lut_size(after_lut) < 2:
		return -1
	for preset_mode in [0, 1]:
		var preset := EasingMapper.get_preset_config(preset_mode)
		var before_ok := _curve_lut_matches(before_lut,
			str(preset.get("before_func", "LINEAR")), str(preset.get("before_phase", "IN")))
		var after_ok := _curve_lut_matches(after_lut,
			str(preset.get("after_func", "LINEAR")), str(preset.get("after_phase", "IN")))
		if before_ok and after_ok:
			return preset_mode
	return 2


func _curve_lut_matches(lut: Variant, func_name: String, phase_name: String) -> bool:
	var size := _curve_lut_size(lut)
	if size < 2:
		return false
	var trans := EasingMapper.string_to_trans(func_name)
	var ease_type := EasingMapper.string_to_ease(phase_name)
	var calculator := NoteFallCalculator.new()
	for step in range(1, 4):
		var fraction := float(step) / 4.0
		var idx := int(round(fraction * float(size - 1)))
		var progress := float(idx) / float(size - 1)
		var actual := _curve_lut_value(lut, idx)
		var expected := calculator.evaluate_curve_progress(progress, trans, ease_type)
		if absf(actual - expected) > 1e-3:
			return false
	return true


func _curve_lut_size(lut: Variant) -> int:
	if lut is PackedFloat32Array:
		return (lut as PackedFloat32Array).size()
	if lut is PackedFloat64Array:
		return (lut as PackedFloat64Array).size()
	if lut is Array:
		return (lut as Array).size()
	return 0


func _curve_lut_value(lut: Variant, index: int) -> float:
	if lut is PackedFloat32Array:
		return (lut as PackedFloat32Array)[index]
	if lut is PackedFloat64Array:
		return (lut as PackedFloat64Array)[index]
	if lut is Array:
		return float((lut as Array)[index])
	return NAN


func _judge_window_option_index(window_ms: int) -> int:
	match window_ms:
		0:
			return 0
		1000:
			return 1
		500:
			return 2
		250:
			return 3
		_:
			return -1


func _dict_float_opt(container: Dictionary, key: String) -> Dictionary:
	if not container.has(key) or container[key] == null:
		return {"found": false, "value": 0.0}
	var raw = container[key]
	if raw is int or raw is float:
		var value := float(raw)
		if is_nan(value) or is_inf(value):
			return {"found": false, "value": 0.0}
		return {"found": true, "value": value}
	if raw is String:
		var text := str(raw).strip_edges()
		if text.is_valid_float():
			return {"found": true, "value": text.to_float()}
	return {"found": false, "value": 0.0}


func _dict_int_opt(container: Dictionary, key: String) -> Dictionary:
	var float_raw := _dict_float_opt(container, key)
	if not bool(float_raw["found"]):
		return {"found": false, "value": 0}
	return {"found": true, "value": int(round(float(float_raw["value"])))}


func _set_stat_if_absent(stats: Dictionary, key: String, value: Variant) -> void:
	if not stats.has(key) or stats[key] == null:
		stats[key] = value


## 从回放头的 enabledIndices 与解析后的 MIDI 音符轨道/通道还原本局启用的 (track, channel) 配置。
## 回放 v1 头部只保存启用音符索引，不直接保存音轨配置；按索引映射回音符的轨道/通道即可还原。
func _merge_track_configs(stats: Dictionary, midi: MidiData, header: Dictionary) -> void:
	if stats.has("selected_track_configs"):
		return
	if midi == null or midi.notes_soa == null or midi.notes_soa.size() <= 0:
		GLogger.warning("ReplayLauncher: 谱面音符未解析，无法还原启用音轨配置", "Replay")
		return
	var indices := _extract_enabled_indices(header)
	if indices.is_empty():
		GLogger.warning("ReplayLauncher: 回放头缺少 enabledIndices，无法还原启用音轨配置", "Replay")
		return
	var soa := midi.notes_soa
	var note_count := soa.size()
	var pairs: Dictionary = {}
	for raw_index in indices:
		var index := int(raw_index)
		if index < 0 or index >= note_count:
			continue
		var track := soa.track(index)
		var channel := soa.channel(index)
		if not pairs.has(track):
			pairs[track] = {}
		(pairs[track] as Dictionary)[channel] = true
	if pairs.is_empty():
		GLogger.warning("ReplayLauncher: 启用音符索引无法映射到任何音轨", "Replay")
		return
	var result: Dictionary = {}
	var tracks: Array = pairs.keys()
	tracks.sort()
	for track in tracks:
		var channels: Array = (pairs[track] as Dictionary).keys()
		channels.sort()
		var channel_list: Array = []
		for channel in channels:
			channel_list.append(int(channel))
		result[str(int(track))] = channel_list
	stats["selected_track_configs"] = result


## 从回放头 generation 中取出启用的音符索引数组；缺失或类型异常返回空数组
func _extract_enabled_indices(header: Dictionary) -> Array:
	var generation: Variant = header.get("generation", null)
	if not (generation is Dictionary):
		GLogger.warning("ReplayLauncher: 回放头部缺少生成配置", "Replay")
		return []
	var generation_dict: Dictionary = generation
	for key in ["enabledIndices", "enabled_indices"]:
		if not generation_dict.has(key) or generation_dict[key] == null:
			continue
		var raw: Variant = generation_dict[key]
		if raw is Array:
			return raw
		if raw is PackedInt32Array:
			var indices: Array = []
			for value in raw:
				indices.append(int(value))
			return indices
		GLogger.warning("ReplayLauncher: 回放头部 enabledIndices 类型异常", "Replay")
		return []
	return []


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


## 从回放诊断目录中的本地回放文件读取并构造元数据；无文件或解码失败返回空字典
static func peek_local_diagnostic_meta(score_id: int) -> Dictionary:
	if score_id <= 0:
		return {}
	var blob := ReplayDiagnosticsLib.read_local_replay(score_id)
	if blob.is_empty():
		return {}
	return _build_local_diagnostic_meta(blob)


static func _build_local_diagnostic_meta(replay_blob: PackedByteArray) -> Dictionary:
	if replay_blob.is_empty():
		return {}
	var viewer := ReplayViewerNative.new()
	if not viewer.Load(replay_blob):
		return {}
	var header: Dictionary = viewer.GetHeader()
	if header.is_empty():
		return {}
	return {
		"schemaVersion": int(header.get("schemaVersion", 1)),
		"generatorVersion": int(header.get("generatorVersion", 0)),
		"judgeVersion": int(header.get("judgeVersion", 0)),
		"scoreVersion": int(header.get("scoreVersion", 0)),
		"midiHash": str(header.get("midiHash", "")),
		"chartFingerprint": str(header.get("chartFingerprint", "")),
		"configFingerprint": str(header.get("configFingerprint", "")),
		"generation": header.get("generation", {}),
		"claim": header.get("claim", {}),
		"platform": header.get("platform", {}),
		"payloadBytes": replay_blob.size(),
		"payloadSha256": _sha256_hex(replay_blob),
		"verifyStatus": "local",
		"verifiedAt": int(Time.get_unix_time_from_system() * 1000.0),
	}


static func _sha256_hex(data: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish().hex_encode()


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


func _meta_int(meta: Dictionary, camel: String) -> int:
	for key in [camel, camel.to_snake_case()]:
		if not meta.has(key) or meta[key] == null:
			continue
		var raw = meta[key]
		if raw is int or raw is float:
			return int(round(float(raw)))
		if raw is String and str(raw).strip_edges().is_valid_int():
			return str(raw).strip_edges().to_int()
	return 0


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


func _download_progress_begin() -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.min_value = 0
	bar.max_value = 100
	bar.value = 0
	bar.visible = true


## 回调参数为 0..1 的下载进度，映射到顶部进度条的 0..100
func _download_progress_set(progress: float) -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.visible = true
	bar.value = clampf(progress, 0.0, 1.0) * 100.0


func _download_progress_end() -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.value = bar.max_value
	bar.visible = false


func _fail(text: String) -> Dictionary:
	return { "ok": false, "payload": {}, "stats": {}, "error_text": text }
