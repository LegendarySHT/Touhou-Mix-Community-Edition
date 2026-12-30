extends Node
class_name ScoreManager

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "ScoreManager"
const SERVICE_DEPS := ["AuthManager"]

## 成绩管理器：成绩上传、排行榜查询、设备标识管理
## 通过 Main.gd 手动 add_child，使用 ServiceHub.score 访问

static var instance: ScoreManager = null

## 设备标识文件路径（固定引导目录，设备级数据，不随存储根迁移）
static func get_device_id_file() -> String:
	return PathHelper.ensure_pinned_file("device_id.txt")
const CHART_NOT_FOUND_ERROR: String = "chart_not_found"

## 草稿谱面：按需求「草稿游玩成绩不上传」，与「服务端未收录」区分开供 UI 分别提示
const DRAFT_CHART_ERROR: String = "draft_chart"

const OnlineCache := preload("res://Core/OnlineContentCache.gd")

## 当前设备标识（首次启动时生成，持久化存储）
var _device_id: String = ""

## 正在上传成绩的谱面：hash → 并发计数。
## 供 UI 判断「回页时该谱面的成绩还在路上」——此时排行榜刷新应推迟到
## score_uploaded / score_upload_failed，避免回页刷新与上传完成刷新连刷两次。
var _uploading_hashes: Dictionary = {}

## 两步上传会话（单槽）：第一步成绩已入库但第二步回放失败时，
## 相同成绩 + 相同回放的重试只补传回放，不重复 POST 成绩。
## { midi_hash, payload_key, score_id, replay_blob }
var _replay_session: Dictionary = {}

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
		return
	add_to_group("singleton")
	_load_or_create_device_id()
	GLogger.info("初始化完成 (device_id=%s)" % _device_id, "ScoreManager")


## 加载或生成设备标识
## 首次启动生成 UUIDv4，存入 user://files/device_id.txt
func _load_or_create_device_id() -> void:
	if FileAccess.file_exists(get_device_id_file()):
		var file := FileAccess.open(get_device_id_file(), FileAccess.READ)
		if file:
			_device_id = file.get_as_text().strip_edges()
			if not _device_id.is_empty():
				return
	# 生成新设备标识
	_device_id = _generate_uuid_v4()
	# 确保目录存在（随存储根迁移）
	var dir := DirAccess.open(PathHelper.get_files_dir())
	if dir == null:
		DirAccess.make_dir_recursive_absolute(PathHelper.get_files_dir())
	var f := FileAccess.open(get_device_id_file(), FileAccess.WRITE)
	if f:
		f.store_string(_device_id)
		GLogger.info("已生成新 device_id: %s" % _device_id, "ScoreManager")
	else:
		GLogger.error("写入 device_id 失败: path=%s err=%d" % [get_device_id_file(), FileAccess.get_open_error()], "ScoreManager")


## 生成简化版 UUIDv4（不依赖外部库）
func _generate_uuid_v4() -> String:
	var bytes := PackedByteArray()
	bytes.resize(16)
	for i in range(16):
		bytes[i] = randi() % 256
	# RFC 4122 版本位：第 6 字节高 4 位为 0100（版本 4）
	bytes[6] = (bytes[6] & 0x0F) | 0x40
	# 变体位：第 8 字节高 2 位为 10
	bytes[8] = (bytes[8] & 0x3F) | 0x80
	# 格式化为 8-4-4-4-12
	var hex := bytes.hex_encode()
	return "%s-%s-%s-%s-%s" % [hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4), hex.substr(16, 4), hex.substr(20, 12)]


## 保存本地最佳成绩：打歌完成后调用，无论在线与否都写入
## 每首 MIDI 只保留 pp 最高的一条记录；中途退出（W 评级）不计入
func save_local_score(midi: MidiData, snapshot: Dictionary) -> void:
	if midi == null or midi.file_hash.is_empty():
		GLogger.warning("本地成绩保存跳过: 谱面或 hash 为空", "ScoreManager")
		return
	var rank := str(snapshot.get("rank", "F"))
	if rank == "W":
		return
	if not ChartDB.IsOpen():
		GLogger.warning("本地成绩保存跳过: ChartDB 未就绪", "ScoreManager")
		return
	var midi_hash := midi.file_hash
	var cur: Dictionary = ChartDB.GetLocalBest(midi_hash)
	if not cur.is_empty() and float(cur.get("pp", 0.0)) >= float(snapshot.get("pp", 0.0)):
		return  # 已有更高或相同 pp，不覆盖
	var record: Dictionary = _extract_payload(midi, snapshot)
	record["timestamp"] = Time.get_unix_time_from_system()
	# 本地成绩附带统计字段，供成绩详情页展示准度曲线与时间偏移分布（上传载荷不包含）
	if snapshot.has("accuracy_history"):
		var history: Variant = snapshot["accuracy_history"]
		if history is Array and not (history as Array).is_empty():
			record["accuracyHistory"] = history
	if snapshot.has("timing_mean_ms"):
		record["timingMeanMs"] = float(snapshot.get("timing_mean_ms", 0.0))
		record["timingStddevMs"] = float(snapshot.get("timing_stddev_ms", 0.0))
		record["timingOffsetCount"] = int(snapshot.get("timing_offset_count", 0))
		record["timingHistogram"] = _plain_int_array(snapshot.get("timing_histogram", []))
		record["perfectTimingCounts"] = _plain_int_array(snapshot.get("perfect_timing_counts", []))
	ChartDB.SaveLocalScore(midi_hash, record)
	GLogger.info("本地成绩已保存: midi=%s pp=%s" % [midi_hash, str(record.get("pp", 0))], "ScoreManager")


## Packed/普通整数数组统一转成普通 Array，便于 JSON 式存储
static func _plain_int_array(value: Variant) -> Array:
	var result: Array = []
	if value is PackedInt32Array or value is Array:
		for item in value:
			result.append(int(item))
	return result


## 读取某 MIDI 的本地最佳成绩（无记录返回空字典）
func get_local_best(midi_hash: String) -> Dictionary:
	if not ChartDB.IsOpen():
		return {}
	return ChartDB.GetLocalBest(midi_hash)


## 从 ScoreCalculator.get_snapshot() 和 MidiData 提取上传载荷
## 注意：键名使用 camelCase，与服务端 ASP.NET Core DTO 反序列化默认格式匹配
func _extract_payload(midi: MidiData, snapshot: Dictionary) -> Dictionary:
	var counts: Dictionary = snapshot.get("judge_counts", {})
	var rank := str(snapshot.get("rank", "F"))
	return {
		"midiHash": midi.file_hash,
		"deviceId": _device_id,
		"totalScore": int(snapshot.get("total_score", 0)),
		"maxCombo": int(snapshot.get("max_combo", 0)),
		"accuracy": float(snapshot.get("accuracy", 0.0)),
		"pp": float(snapshot.get("pp", 0.0)),
		"rank": rank,
		"perfectCount": int(counts.get(ScoreCalculator.Judgment.PERFECT, 0)),
		"greatCount": int(counts.get(ScoreCalculator.Judgment.GREAT, 0)),
		"goodCount": int(counts.get(ScoreCalculator.Judgment.GOOD, 0)),
		"badCount": int(counts.get(ScoreCalculator.Judgment.BAD, 0)),
		"missCount": int(counts.get(ScoreCalculator.Judgment.MISS, 0)),
		"earlyCount": int(snapshot.get("early_count", 0)),
		"lateCount": int(snapshot.get("late_count", 0)),
		"totalNotes": int(snapshot.get("total_notes", 0)),
		# cleared: 完成（非 F 且非 W）。W = 中途退出，不算完成
		"cleared": rank != "F" and rank != "W",
		"playDurationMs": int(snapshot.get("play_duration_ms", 0)),
	}


## 当前设备标识（只读，供结算页在排行榜中匹配本机成绩）
func get_device_id() -> String:
	return _device_id


## 该谱面是否有成绩上传尚未结束（并行上传会计数，含回放步骤，全部结束才回落 false）
func is_upload_in_flight(midi_hash: String) -> bool:
	return not midi_hash.is_empty() and _uploading_hashes.has(midi_hash)


## 回放会话的身份键：覆盖回放头 claim 比对涉及的全部计分字段。
## play_duration_ms 让同一谱面的两次游玩不会得到相同的键。
static func replay_payload_key(midi_hash: String, snapshot: Dictionary) -> String:
	var counts: Dictionary = snapshot.get("judge_counts", {})
	return JSON.stringify([
		midi_hash,
		int(snapshot.get("total_score", 0)),
		int(snapshot.get("max_combo", 0)),
		float(snapshot.get("accuracy", 0.0)),
		float(snapshot.get("pp", 0.0)),
		str(snapshot.get("rank", "F")),
		int(counts.get(ScoreCalculator.Judgment.PERFECT, 0)),
		int(counts.get(ScoreCalculator.Judgment.GREAT, 0)),
		int(counts.get(ScoreCalculator.Judgment.GOOD, 0)),
		int(counts.get(ScoreCalculator.Judgment.BAD, 0)),
		int(counts.get(ScoreCalculator.Judgment.MISS, 0)),
		int(snapshot.get("early_count", 0)),
		int(snapshot.get("late_count", 0)),
		int(snapshot.get("total_notes", 0)),
		int(snapshot.get("play_duration_ms", 0)),
	])


static func build_replay_session(midi_hash: String, payload_key: String, score_id: int,
		replay_blob: PackedByteArray) -> Dictionary:
	return {
		"midi_hash": midi_hash,
		"payload_key": payload_key,
		"score_id": score_id,
		"replay_blob": replay_blob,
	}


static func is_replay_session_reusable(session: Dictionary, midi_hash: String,
		payload_key: String, replay_blob: PackedByteArray) -> bool:
	if session.is_empty() or replay_blob.is_empty():
		return false
	if str(session.get("midi_hash", "")) != midi_hash:
		return false
	if str(session.get("payload_key", "")) != payload_key:
		return false
	if int(session.get("score_id", 0)) <= 0:
		return false
	var saved: Variant = session.get("replay_blob", null)
	if not (saved is PackedByteArray):
		return false
	var saved_bytes: PackedByteArray = saved
	return saved_bytes == replay_blob


static func replay_upload_url(server_url: String, score_id: int) -> String:
	return "%s/api/scores/%d/replay" % [server_url, score_id]


static func replay_download_url(server_url: String, score_id: int) -> String:
	return "%s/api/scores/%d/replay" % [server_url, score_id]


static func replay_meta_url(server_url: String, score_id: int) -> String:
	return "%s/api/scores/%d/replay/meta" % [server_url, score_id]


static func replay_upload_headers(device_id: String) -> PackedStringArray:
	var headers := PackedStringArray()
	headers.append("Content-Type: application/octet-stream")
	headers.append("Accept: application/json")
	if not device_id.is_empty():
		headers.append("X-Device-Id: %s" % device_id)
	return headers


static func replay_error_code(result: Dictionary) -> String:
	var data: Variant = result.get("data", null)
	if data is Dictionary:
		var data_dict: Dictionary = data
		var code := str(data_dict.get("error", ""))
		if not code.is_empty():
			return code
	return str(result.get("error", "replay_upload_failed"))


## 上传成绩（对外入口）：传入回放时等待成绩 POST 与回放 POST 两步都结束才返回；
## 回放失败会返回 stage="replay" 的结果供结算页提示并重试。在途标记覆盖整个两步流程。
## 上传完成事件在这里统一发出，不依赖调用方页面是否仍在场。
func upload_score(midi: MidiData, snapshot: Dictionary,
		replay_blob: PackedByteArray = PackedByteArray()) -> Dictionary:
	if midi.file_hash.is_empty():
		GLogger.warning("成绩上传失败: midi_hash_empty", "ScoreManager")
		return { "ok": false, "status": 0, "data": null, "error": "midi_hash_empty" }
	if ServiceHub.net == null:
		GLogger.warning("成绩上传失败: network_not_ready", "ScoreManager")
		return { "ok": false, "status": 0, "data": null, "error": "network_not_ready" }
	var midi_hash := midi.file_hash
	_uploading_hashes[midi_hash] = int(_uploading_hashes.get(midi_hash, 0)) + 1
	var result: Dictionary = await _upload_score_inner(midi, snapshot, replay_blob)
	var left := int(_uploading_hashes.get(midi_hash, 0)) - 1
	if left > 0:
		_uploading_hashes[midi_hash] = left
	else:
		_uploading_hashes.erase(midi_hash)
	# 先清在途标记再发事件：监听方收到事件时已可判定上传结束。
	if _upload_wrote_score(result):
		EvtBus.score_uploaded.emit(midi_hash)
	else:
		EvtBus.score_upload_failed.emit(midi_hash)
	return result


## 成绩是否已写入服务端：两步成功，或成绩已入库但第 2 步回放上传失败。
static func _upload_wrote_score(result: Dictionary) -> bool:
	if result.get("ok", false):
		return true
	return str(result.get("stage", "")) == "replay" \
		and bool(result.get("score_uploaded", false))


## 上传成绩的实际流程：先 POST 成绩，再 POST 回放，两步完成后才返回成功
## midi: MidiData 对象（需要 file_hash 非空）
## snapshot: ScoreCalculator.get_snapshot() 返回的字典
## replay_blob: 第 2 步上传的 gzip 回放字节（空 = 只传成绩）
## 返回 { ok, status, data, error, skipped? }
## 去重逻辑由服务端处理：同设备/同用户 + 同 MIDI 只保留最高分
func _upload_score_inner(midi: MidiData, snapshot: Dictionary,
		replay_blob: PackedByteArray) -> Dictionary:
	var upload_started_ms := Time.get_ticks_msec()
	# 草稿谱面的成绩不上传（2026-11-21 需求 R8）。
	# 这里的判断**在**服务端预检之前：不依赖一次网络往返，也不受"将来某个优化让草稿
	# 也能查详情"的影响。草稿不在 Charts 表里，下面的 404 分支本来也能挡住它，
	# 但那属于「碰巧成立」——写成显式闸门后这条规则才不会被后来的改动悄悄破坏。
	if ServiceHub.drafts != null and ServiceHub.drafts.is_local_draft(midi.file_hash):
		return _draft_chart_result()

	var midi_hash := midi.file_hash
	var payload_key := replay_payload_key(midi_hash, snapshot)
	if is_replay_session_reusable(_replay_session, midi_hash, payload_key, replay_blob):
		var retry_auth := await _resolve_upload_auth()
		if not retry_auth.get("ok", false):
			return _auth_error_result(str(retry_auth.get("error", "not_logged_in")))
		var retry_score_id := int(_replay_session.get("score_id", 0))
		var retry_result := {
			"ok": true,
			"status": 200,
			"data": { "id": retry_score_id },
			"result_code": 0,
			"error": "",
		}
		return await _upload_replay_step(
			retry_score_id, replay_blob, str(retry_auth.get("token", "")), retry_result)

	# 服务端谱面表是在线成绩的权威来源。本地存在但服务端不存在时静默跳过，
	# 不进入鉴权和成绩 POST；服务端仍会在 POST 内重复校验以覆盖并发删除。
	var chart_result: Dictionary = await _check_server_chart(midi.file_hash)
	if not chart_result.get("ok", false):
		if int(chart_result.get("status", 0)) == 404:
			return _chart_not_found_result()
		_log_upload_failure("chart_check", chart_result, upload_started_ms)
		return chart_result

	var auth := await _resolve_upload_auth()
	if not auth.get("ok", false):
		return _auth_error_result(str(auth.get("error", "not_logged_in")))
	var token := str(auth.get("token", ""))
	var body := _extract_payload(midi, snapshot)
	var url := "%s/api/scores" % ServiceHub.net.server_url
	var result: Dictionary = await ServiceHub.net._request(
		"POST", url, body, PackedStringArray(), token, NetManager.SCORE_UPLOAD_TIMEOUT)
	# 预检通过后谱面仍可能被并发删除；统一按静默跳过处理。
	if not result.get("ok", false) and int(result.get("status", 0)) == 404:
		return _chart_not_found_result()
	if not result.get("ok", false):
		_log_upload_failure("score_post", result, upload_started_ms)
		return result
	if replay_blob.is_empty():
		return result
	var data: Variant = result.get("data", null)
	var score_id := 0
	if data is Dictionary:
		var data_dict: Dictionary = data
		score_id = int(data_dict.get("id", 0))
	if score_id <= 0:
		GLogger.warning(
			"回放上传跳过: 成绩响应缺少 id", "ScoreManager")
		return result
	_replay_session = build_replay_session(midi_hash, payload_key, score_id, replay_blob)
	return await _upload_replay_step(score_id, replay_blob, token, result)


## 已登录：确保 access token 有效（过期则自动 refresh）；否则保持匿名上传。
func _resolve_upload_auth() -> Dictionary:
	var token := ""
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		if await ServiceHub.auth.ensure_valid_token(NetManager.SCORE_UPLOAD_TIMEOUT):
			token = ServiceHub.auth.current_user.access_token
		elif ServiceHub.auth.ever_authenticated:
			# 曾登录过但续期失败（会话异常）→ 提示重新登录，不匿名上传
			return { "ok": false, "error": "token_refresh_failed" }
		# 未真正登录却残留失效会话（异常边界），回退匿名上传
	elif ServiceHub.auth != null and ServiceHub.auth.ever_authenticated:
		# 曾登录过但会话已断 → 提示重新登录，不匿名上传
		return { "ok": false, "error": "not_logged_in" }
	return { "ok": true, "token": token }


func _auth_error_result(error: String) -> Dictionary:
	GLogger.warning("成绩上传鉴权失败: error=%s" % error, "ScoreManager")
	return { "ok": false, "status": 0, "data": null, "error": error }


## 回放体积达到该阈值时在顶部显示上传进度条（小回放请求很快，不打扰界面）
const REPLAY_PROGRESS_MIN_BYTES: int = 64 * 1024

## 第 2 步：回放字节 POST 到成绩对应的回放端点（服务端按 SHA-256 幂等）。
## 大回放在上传期间复用顶部细进度条展示 0..100 进度，结束（无论成败）隐藏。
func _upload_replay_step(score_id: int, replay_blob: PackedByteArray, token: String,
		score_result: Dictionary) -> Dictionary:
	var replay_started_ms := Time.get_ticks_msec()
	var url := replay_upload_url(ServiceHub.net.server_url, score_id)
	var headers := replay_upload_headers(_device_id)
	var show_progress := replay_blob.size() >= REPLAY_PROGRESS_MIN_BYTES
	var on_progress := Callable()
	if show_progress:
		_replay_progress_begin()
		on_progress = _replay_progress_set
	var replay_result: Dictionary = await ServiceHub.net._request_binary(
		"POST", url, replay_blob, headers, token, NetManager.REPLAY_UPLOAD_TIMEOUT, on_progress)
	if show_progress:
		_replay_progress_end()
	if replay_result.get("ok", false):
		if int(_replay_session.get("score_id", 0)) == score_id:
			_replay_session = {}
		_cache_uploaded_replay(score_id, replay_blob)
		var success := score_result.duplicate()
		success["replay_uploaded"] = true
		return success
	var error_code := replay_error_code(replay_result)
	if int(replay_result.get("status", 0)) == 404 and error_code == "score_not_found":
		# 成绩行已不存在：清掉旧会话，下一次重试重新走完整两步上传。
		if int(_replay_session.get("score_id", 0)) == score_id:
			_replay_session = {}
	var failure := _replay_failure_result(score_id, replay_result, score_result)
	GLogger.warning("回放上传失败: score=%d error=%s status=%s result=%d elapsed=%dms" % [
		score_id, error_code, str(failure.get("status", 0)),
		int(replay_result.get("result_code", -1)),
		Time.get_ticks_msec() - replay_started_ms], "ScoreManager")
	return failure


func _replay_progress_begin() -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.min_value = 0
	bar.max_value = 100
	bar.value = 0
	bar.visible = true


## 回调参数为 0..1 的上传进度，映射到顶部进度条的 0..100
func _replay_progress_set(progress: float) -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.value = clampf(progress, 0.0, 1.0) * 100.0


func _replay_progress_end() -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.value = bar.max_value
	bar.visible = false


func _replay_failure_result(score_id: int, replay_result: Dictionary,
		score_result: Dictionary) -> Dictionary:
	return {
		"ok": false,
		"status": int(replay_result.get("status", 0)),
		"data": score_result.get("data", null),
		"error": replay_error_code(replay_result),
		"stage": "replay",
		"score_uploaded": true,
		"score_id": score_id,
	}


## 上传前确认服务端仍保存该 MIDI。404 由 upload_score 转换为 skipped，
## 其他网络/协议错误原样返回，供结算页展示失败并允许重试。
func _check_server_chart(midi_hash: String) -> Dictionary:
	var url := "%s/api/charts/%s" % [
		ServiceHub.net.server_url, midi_hash.uri_encode()
	]
	return await ServiceHub.net._request("GET", url, null,
		PackedStringArray(), "", NetManager.SCORE_UPLOAD_TIMEOUT)


func _log_upload_failure(stage: String, result: Dictionary, started_ms: int) -> void:
	GLogger.warning("成绩上传阶段失败: stage=%s status=%d result=%d error=%s elapsed=%dms" % [
		stage, int(result.get("status", 0)), int(result.get("result_code", -1)),
		str(result.get("error", "")), Time.get_ticks_msec() - started_ms], "ScoreManager")


func _chart_not_found_result() -> Dictionary:
	return {
		"ok": false,
		"status": 404,
		"data": null,
		"error": CHART_NOT_FOUND_ERROR,
		"skipped": true,
	}


## 草稿谱面：成绩**按设计**不上传（见 _upload_score_inner 里的显式闸门）。
## 与 _chart_not_found_result 的区别只在 error 码——结算页据此显示中性的
## 「草稿谱面的成绩不上传」而不是「服务端未收录该谱面」（后者对草稿是误导）。
func _draft_chart_result() -> Dictionary:
	return {
		"ok": false,
		"status": 0,
		"data": null,
		"error": DRAFT_CHART_ERROR,
		"skipped": true,
	}


## 回放元数据内存缓存条数上限（回放内容封存后不变，按成绩 ID 复用）
const REPLAY_META_CACHE_LIMIT := 32
const REPLAY_DATA_CACHE_LIMIT := 4
static var _replay_meta_cache: Dictionary = {}
static var _replay_meta_cache_order: Array[String] = []
static var _replay_data_cache: Dictionary = {}
static var _replay_data_cache_order: Array[String] = []

## 内存缓存按服务器地址隔离，切换服务器后不会串用旧服务器的回放数据
static func _replay_cache_server_key() -> String:
	var server := ""
	if ServiceHub.net != null:
		server = str(ServiceHub.net.server_url)
	if server.is_empty() and ServiceHub.config != null:
		server = str(ServiceHub.config.get_string("server_address", ""))
	return server.strip_edges()

static func _replay_memory_key(kind: String, score_id: int) -> String:
	return "%s|%s|%d" % [_replay_cache_server_key(), kind, score_id]

static func _replay_meta_disk_key(score_id: int) -> String:
	return "meta|%d" % score_id

static func _replay_data_disk_key(score_id: int) -> String:
	return "data|%d" % score_id

static func _store_replay_meta_memory(score_id: int, data: Dictionary) -> void:
	if score_id <= 0 or data.is_empty():
		return
	var key := _replay_memory_key("meta", score_id)
	if _replay_meta_cache_order.has(key):
		_replay_meta_cache_order.erase(key)
	_replay_meta_cache_order.append(key)
	_replay_meta_cache[key] = data.duplicate(true)
	while _replay_meta_cache_order.size() > REPLAY_META_CACHE_LIMIT:
		var oldest: String = _replay_meta_cache_order.pop_front()
		_replay_meta_cache.erase(oldest)

static func _load_replay_meta_from_disk(score_id: int) -> void:
	if not OnlineCache.is_read_allowed():
		return
	var entry := OnlineCache.read(OnlineCache.DIR_REPLAYS, _replay_meta_disk_key(score_id))
	if entry.is_empty():
		return
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not (payload is Dictionary):
		return
	var data: Dictionary = payload
	if data.is_empty():
		return
	_store_replay_meta_memory(score_id, data)

## 读取已缓存的回放元数据副本；内存未命中时尝试读磁盘缓存，都未命中返回空字典
static func peek_replay_meta(score_id: int) -> Dictionary:
	if score_id <= 0:
		return {}
	var key := _replay_memory_key("meta", score_id)
	if not _replay_meta_cache.has(key):
		_load_replay_meta_from_disk(score_id)
	if not _replay_meta_cache.has(key):
		return {}
	var cached: Variant = _replay_meta_cache[key]
	if not (cached is Dictionary):
		return {}
	return (cached as Dictionary).duplicate(true)

static func _cache_replay_meta(score_id: int, data: Dictionary) -> void:
	if score_id <= 0 or data.is_empty():
		return
	_store_replay_meta_memory(score_id, data)
	OnlineCache.write(OnlineCache.DIR_REPLAYS, _replay_meta_disk_key(score_id), data)

static func _store_replay_data_memory(score_id: int, data: PackedByteArray) -> void:
	if score_id <= 0 or data.is_empty():
		return
	var key := _replay_memory_key("data", score_id)
	if _replay_data_cache_order.has(key):
		_replay_data_cache_order.erase(key)
	_replay_data_cache_order.append(key)
	_replay_data_cache[key] = data.duplicate()
	while _replay_data_cache_order.size() > REPLAY_DATA_CACHE_LIMIT:
		var oldest: String = _replay_data_cache_order.pop_front()
		_replay_data_cache.erase(oldest)

static func _cache_replay_data(score_id: int, data: PackedByteArray) -> void:
	if score_id <= 0 or data.is_empty():
		return
	_store_replay_data_memory(score_id, data)
	OnlineCache.write(OnlineCache.DIR_REPLAYS, _replay_data_disk_key(score_id),
		Marshalls.raw_to_base64(data))

## 自己上传成功的回放字节与诊断文件、服务端保存内容一致；开启保存回放诊断时
## 同步写入回放数据缓存，查看自己的成绩时可直接命中缓存，无需重新联网下载。
func _cache_uploaded_replay(score_id: int, replay_blob: PackedByteArray) -> void:
	if score_id <= 0 or replay_blob.is_empty():
		return
	var config := ServiceHub.config
	if config != null and config.get_int("save_replay_diagnostics", 1) == 0:
		return
	_cache_replay_data(score_id, replay_blob)

## 先查内存 LRU，再查磁盘缓存（base64 文本）；未命中返回空字节
static func _peek_cached_replay_data(score_id: int) -> PackedByteArray:
	var key := _replay_memory_key("data", score_id)
	if _replay_data_cache.has(key):
		var cached: Variant = _replay_data_cache[key]
		if cached is PackedByteArray:
			return (cached as PackedByteArray).duplicate()
		_replay_data_cache.erase(key)
		_replay_data_cache_order.erase(key)
	if not OnlineCache.is_read_allowed():
		return PackedByteArray()
	var entry := OnlineCache.read(OnlineCache.DIR_REPLAYS, _replay_data_disk_key(score_id))
	if entry.is_empty():
		return PackedByteArray()
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not (payload is String):
		return PackedByteArray()
	var bytes := Marshalls.base64_to_raw(str(payload))
	if bytes.is_empty():
		return PackedByteArray()
	_store_replay_data_memory(score_id, bytes)
	return bytes.duplicate()

## 读取某条成绩的回放元数据（供回放页展示与下载前确认）。
func fetch_replay_meta(score_id: int) -> Dictionary:
	if score_id <= 0:
		return { "ok": false, "status": 0, "data": null, "result_code": -1, "error": "invalid_score_id" }
	var cached := peek_replay_meta(score_id)
	if not cached.is_empty():
		return { "ok": true, "status": 200, "data": cached, "result_code": 0, "error": "" }
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "data": null, "result_code": -1, "error": "network_not_ready" }
	var result: Dictionary = await ServiceHub.net._request(
		"GET", replay_meta_url(ServiceHub.net.server_url, score_id),
		{}, PackedStringArray(), "", NetManager.REQUEST_TIMEOUT)
	var normalized := _normalize_replay_http_error(result)
	if bool(normalized.get("ok", false)):
		var data: Variant = normalized.get("data", null)
		if data is Dictionary:
			_cache_replay_meta(score_id, data as Dictionary)
	return normalized


## 回放二进制是否已在内存或磁盘缓存中，可供调用方提前判断是否需要显示下载进度
func is_replay_data_cached(score_id: int) -> bool:
	if score_id <= 0:
		return false
	return not _peek_cached_replay_data(score_id).is_empty()


## 下载某条成绩的回放二进制数据；body 为 gzip 压缩的回放字节。
## 内存 LRU 或磁盘缓存命中直接返回，网络成功后写入两处缓存。
## on_progress: 可选下载进度回调（0..1 的 float）；expected_bytes 为回放元数据记录的字节数。
func download_replay(score_id: int, on_progress: Callable = Callable(),
		expected_bytes: int = 0) -> Dictionary:
	if score_id <= 0:
		return { "ok": false, "status": 0, "body": PackedByteArray(),
			"result_code": -1, "error": "invalid_score_id", "cached": false }
	var cached_body := _peek_cached_replay_data(score_id)
	if not cached_body.is_empty():
		return {
			"ok": true,
			"status": 200,
			"body": cached_body,
			"result_code": 0,
			"error": "",
			"cached": true,
		}
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "body": PackedByteArray(),
			"result_code": -1, "error": "network_not_ready", "cached": false }
	var result: Dictionary = await ServiceHub.net._request_bytes(
		"GET", replay_download_url(ServiceHub.net.server_url, score_id),
		PackedStringArray(["Accept: application/octet-stream"]),
		NetManager.UPLOAD_REQUEST_TIMEOUT, on_progress, expected_bytes)
	result["cached"] = false
	var raw_body: Variant = result.get("body", PackedByteArray())
	if raw_body is PackedByteArray:
		result["body"] = raw_body
	else:
		result["body"] = PackedByteArray()
		GLogger.warning("下载回放响应体类型异常: score=%d" % score_id, "ScoreManager")
	_normalize_replay_http_error(result)
	if result.get("ok", false):
		var body: PackedByteArray = result["body"]
		if body.is_empty():
			result["ok"] = false
			result["error"] = "empty_replay_body"
		else:
			_cache_replay_data(score_id, body)
	return result


## 404 统一映射为 replay_not_found；其余失败优先沿用服务端业务错误码，否则保留原传输错误。
func _normalize_replay_http_error(result: Dictionary) -> Dictionary:
	if result.get("ok", false):
		return result
	if int(result.get("status", 0)) == 404:
		result["error"] = "replay_not_found"
		return result
	var data: Variant = result.get("data", null)
	if data is Dictionary:
		var business_code := str((data as Dictionary).get("error", ""))
		if not business_code.is_empty():
			result["error"] = business_code
	return result


## 获取排行榜
func get_leaderboard(midi_hash: String, limit: int = 20, offset: int = 0) -> Dictionary:
	var url := "%s/api/scores/leaderboard?midi_hash=%s&limit=%d&offset=%d" % [
		ServiceHub.net.server_url, midi_hash.uri_encode(), limit, offset
	]
	return await ServiceHub.net._request("GET", url, null)


## 获取全服玩家排行榜（总榜或 UTC+8 单一年度榜，无需鉴权）
## year <= 0 表示累计总榜；返回 data = {entries, total, offset, limit, year, availableYears}
func get_player_leaderboard(year: int = 0, limit: int = 50, offset: int = 0) -> Dictionary:
	var path := "/api/scores/player-leaderboard?limit=%d&offset=%d" % [limit, offset]
	if year > 0:
		path += "&year=%d" % year
	var url := "%s%s" % [ServiceHub.net.server_url, path]
	return await ServiceHub.net._request("GET", url, null)


## 获取当前用户在该 MIDI 的最佳成绩（需登录）
func get_my_best(midi_hash: String) -> Dictionary:
	var url := "%s/api/scores/mine?midi_hash=%s" % [
		ServiceHub.net.server_url, midi_hash.uri_encode()
	]
	var token := ""
	if ServiceHub.auth and ServiceHub.auth.is_logged_in:
		token = ServiceHub.auth.current_user.access_token
	return await ServiceHub.net._request("GET", url, null, PackedStringArray(), token)


## 获取某 MIDI 的聚合统计
func get_stats(midi_hash: String) -> Dictionary:
	var url := "%s/api/scores/stats?midi_hash=%s" % [
		ServiceHub.net.server_url, midi_hash.uri_encode()
	]
	return await ServiceHub.net._request("GET", url, null)
