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

## 后台回放上传去重：score_id → true。成绩上传完成后回放在此独立继续，
## 不阻塞结算页，也不计入 is_upload_in_flight()。
var _background_replay_uploads: Dictionary = {}

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
		return
	add_to_group("singleton")
	_load_or_create_device_id()
	GLogger.info("ScoreManager initialized (device_id=%s)" % _device_id, "ScoreMGR")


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
		GLogger.info("Generated new device_id: %s" % _device_id, "ScoreMGR")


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
		return
	var rank := str(snapshot.get("rank", "F"))
	if rank == "W":
		return
	if ChartDB == null or not ChartDB.IsOpen():
		GLogger.warning("Local score save skipped: ChartDB not ready", "ScoreMGR")
		return
	var midi_hash := midi.file_hash
	var cur: Dictionary = ChartDB.GetLocalBest(midi_hash)
	if not cur.is_empty() and float(cur.get("pp", 0.0)) >= float(snapshot.get("pp", 0.0)):
		return  # 已有更高或相同 pp，不覆盖
	var record: Dictionary = _extract_payload(midi, snapshot)
	record["timestamp"] = Time.get_unix_time_from_system()
	ChartDB.SaveLocalScore(midi_hash, record)
	GLogger.info("Local score saved: midi=%s pp=%s" % [midi_hash, str(record.get("pp", 0))], "ScoreMGR")


## 读取某 MIDI 的本地最佳成绩（无记录返回空字典）
func get_local_best(midi_hash: String) -> Dictionary:
	if ChartDB == null or not ChartDB.IsOpen():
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


## 该谱面是否有成绩上传尚未结束（并行上传会计数，全部结束才回落 false）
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


## 上传成绩（对外入口）：只等待第一步成绩入库，成功后由内层启动后台回放上传
## 并立即返回。这样结算页/经验面板不必等回放 POST；成绩上传的「在途」标记
## 也在回放开始时已经注销，不会被慢回放拖住。
func upload_score(midi: MidiData, snapshot: Dictionary,
		replay_blob: PackedByteArray = PackedByteArray()) -> Dictionary:
	if midi.file_hash.is_empty():
		return { "ok": false, "status": 0, "data": null, "error": "midi_hash_empty" }
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "data": null, "error": "network_not_ready" }
	var midi_hash := midi.file_hash
	_uploading_hashes[midi_hash] = int(_uploading_hashes.get(midi_hash, 0)) + 1
	var result: Dictionary = await _upload_score_inner(midi, snapshot, replay_blob)
	var left := int(_uploading_hashes.get(midi_hash, 0)) - 1
	if left > 0:
		_uploading_hashes[midi_hash] = left
	else:
		_uploading_hashes.erase(midi_hash)
	return result


## 上传成绩的实际流程（只 await 成绩 POST；回放作为后台任务继续）
## midi: MidiData 对象（需要 file_hash 非空）
## snapshot: ScoreCalculator.get_snapshot() 返回的字典
## replay_blob: 后台第 2 步上传的 gzip 回放字节（空 = 只传成绩）
## 返回 { ok, status, data, error, skipped? }
## 去重逻辑由服务端处理：同设备/同用户 + 同 MIDI 只保留最高分
func _upload_score_inner(midi: MidiData, snapshot: Dictionary,
		replay_blob: PackedByteArray) -> Dictionary:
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
		_start_background_replay_upload(
			retry_score_id, replay_blob, str(retry_auth.get("token", "")), retry_result)
		return retry_result

	# 服务端谱面表是在线成绩的权威来源。本地存在但服务端不存在时静默跳过，
	# 不进入鉴权和成绩 POST；服务端仍会在 POST 内重复校验以覆盖并发删除。
	var chart_result: Dictionary = await _check_server_chart(midi.file_hash)
	if not chart_result.get("ok", false):
		if int(chart_result.get("status", 0)) == 404:
			return _chart_not_found_result()
		return chart_result

	var auth := await _resolve_upload_auth()
	if not auth.get("ok", false):
		return _auth_error_result(str(auth.get("error", "not_logged_in")))
	var token := str(auth.get("token", ""))
	var body := _extract_payload(midi, snapshot)
	var url := "%s/api/scores" % ServiceHub.net.server_url
	var result: Dictionary = await ServiceHub.net._request("POST", url, body, PackedStringArray(), token)
	# 预检通过后谱面仍可能被并发删除；统一按静默跳过处理。
	if not result.get("ok", false) and int(result.get("status", 0)) == 404:
		return _chart_not_found_result()
	if not result.get("ok", false):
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
			"Replay upload skipped: score id missing from score response", "ScoreMGR")
		return result
	_replay_session = build_replay_session(midi_hash, payload_key, score_id, replay_blob)
	_start_background_replay_upload(score_id, replay_blob, token, result)
	return result


## 成绩已经入库后，在 ScoreManager 节点上启动独立回放上传协程。
## 不 await：即使调用方（结算页）已经离开，回放仍会继续发送。
func _start_background_replay_upload(score_id: int, replay_blob: PackedByteArray,
		token: String, score_result: Dictionary) -> void:
	if score_id <= 0 or replay_blob.is_empty():
		return
	if _background_replay_uploads.has(score_id):
		return
	_background_replay_uploads[score_id] = true
	_run_background_replay_upload(score_id, replay_blob, token, score_result)


func _run_background_replay_upload(score_id: int, replay_blob: PackedByteArray,
		token: String, score_result: Dictionary) -> void:
	var replay_result: Dictionary = await _upload_replay_step(
		score_id, replay_blob, token, score_result)
	_background_replay_uploads.erase(score_id)
	if replay_result.get("ok", false):
		GLogger.info("Replay uploaded in background: score=%d" % score_id, "ScoreMGR")


## 已登录：确保 access token 有效（过期则自动 refresh）；否则保持匿名上传。
func _resolve_upload_auth() -> Dictionary:
	var token := ""
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		if await ServiceHub.auth.ensure_valid_token():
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
	return { "ok": false, "status": 0, "data": null, "error": error }


## 第 2 步：回放字节 POST 到成绩对应的回放端点（服务端按 SHA-256 幂等）。
func _upload_replay_step(score_id: int, replay_blob: PackedByteArray, token: String,
		score_result: Dictionary) -> Dictionary:
	var url := replay_upload_url(ServiceHub.net.server_url, score_id)
	var headers := replay_upload_headers(_device_id)
	var replay_result: Dictionary = await ServiceHub.net._request_binary(
		"POST", url, replay_blob, headers, token, NetManager.UPLOAD_REQUEST_TIMEOUT)
	if replay_result.get("ok", false):
		if int(_replay_session.get("score_id", 0)) == score_id:
			_replay_session = {}
		var success := score_result.duplicate()
		success["replay_uploaded"] = true
		return success
	var error_code := replay_error_code(replay_result)
	if int(replay_result.get("status", 0)) == 404 and error_code == "score_not_found":
		# 成绩行已不存在：清掉旧会话，下一次重试重新走完整两步上传。
		if int(_replay_session.get("score_id", 0)) == score_id:
			_replay_session = {}
	var failure := _replay_failure_result(score_id, replay_result, score_result)
	GLogger.warning("Replay upload failed: score=%d error=%s status=%s" % [
		score_id, error_code, str(failure.get("status", 0))], "ScoreMGR")
	return failure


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
	return await ServiceHub.net._request("GET", url, null)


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


## 获取排行榜
func get_leaderboard(midi_hash: String, limit: int = 20, offset: int = 0) -> Dictionary:
	var url := "%s/api/scores/leaderboard?midi_hash=%s&limit=%d&offset=%d" % [
		ServiceHub.net.server_url, midi_hash.uri_encode(), limit, offset
	]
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
