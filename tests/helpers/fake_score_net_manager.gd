extends NetManager

## ScoreManager 上传时序测试用的最小网络替身：成绩请求立即返回，
## 回放请求在测试放行前一直挂起，用于证明 upload_score 不等待回放。

var chart_checks: int = 0
var score_posts: int = 0
var replay_started: bool = false
var replay_finished: bool = false
var release_replay: bool = false


func _init() -> void:
	server_url = "https://example.invalid"


func _ready() -> void:
	pass


func _request(_method: String, _url: String, _body: Variant,
		_headers: PackedStringArray = PackedStringArray(),
		_auth_token: String = "", _timeout: float = 0.0) -> Dictionary:
	if _method == "GET":
		chart_checks += 1
	else:
		score_posts += 1
	return {
		"ok": true,
		"status": 200,
		"data": { "id": 42 } if _method == "POST" else {},
		"result_code": 0,
		"error": "",
	}


func _request_binary(_method: String, _url: String, _body: PackedByteArray,
		_headers: PackedStringArray = PackedStringArray(),
		_auth_token: String = "", _timeout: float = 0.0) -> Dictionary:
	replay_started = true
	while not release_replay:
		await get_tree().process_frame
	replay_finished = true
	return { "ok": true, "status": 200, "data": {}, "result_code": 0, "error": "" }
