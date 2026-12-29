extends NetManager

## ScoreManager 上传时序测试用的最小网络替身：成绩请求立即返回，
## 回放请求在测试放行前一直挂起，用于验证 upload_score 需等待两步都完成。

var chart_checks: int = 0
var score_posts: int = 0
var replay_started: bool = false
var replay_finished: bool = false
var release_replay: bool = false
var fail_score: bool = false
var fail_replay: bool = false
## 回放请求期间依次上报的中间进度（0..1），完成时固定补报 1.0
var replay_progress_steps: Array[float] = []
var replay_progress_events: Array[float] = []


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
		if fail_score:
			return {
				"ok": false,
				"status": 500,
				"data": {"error": "score_post_failed"},
				"result_code": 0,
				"error": "HTTP 500 (result=0)",
			}
	return {
		"ok": true,
		"status": 200,
		"data": { "id": 42 } if _method == "POST" else {},
		"result_code": 0,
		"error": "",
	}


func _request_binary(_method: String, _url: String, _body: PackedByteArray,
		_headers: PackedStringArray = PackedStringArray(),
		_auth_token: String = "", _timeout: float = 0.0,
		_on_progress: Callable = Callable()) -> Dictionary:
	replay_started = true
	if _on_progress.is_valid():
		for step in replay_progress_steps:
			replay_progress_events.append(step)
			_on_progress.call(step)
	while not release_replay:
		await get_tree().process_frame
	replay_finished = true
	if fail_replay:
		return {
			"ok": false,
			"status": 400,
			"data": {"error": "replay_invalid"},
			"result_code": 0,
			"error": "HTTP 400 (result=0)",
		}
	if _on_progress.is_valid():
		replay_progress_events.append(1.0)
		_on_progress.call(1.0)
	return { "ok": true, "status": 200, "data": {}, "result_code": 0, "error": "" }
