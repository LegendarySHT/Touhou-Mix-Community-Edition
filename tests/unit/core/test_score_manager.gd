extends "res://tests/helpers/base_test.gd"

const ScoreManagerScript := preload("res://Core/ScoreManager.gd")


func _snapshot(total_score: int = 1000000, play_duration_ms: int = 12345) -> Dictionary:
	return {
		"total_score": total_score,
		"max_combo": 450,
		"accuracy": 0.98,
		"pp": 123.45,
		"rank": "S",
		"judge_counts": {
			ScoreCalculator.Judgment.PERFECT: 400,
			ScoreCalculator.Judgment.GREAT: 50,
			ScoreCalculator.Judgment.GOOD: 20,
			ScoreCalculator.Judgment.BAD: 10,
			ScoreCalculator.Judgment.MISS: 20,
		},
		"early_count": 12,
		"late_count": 8,
		"total_notes": 500,
		"play_duration_ms": play_duration_ms,
	}


func test_相同成绩与回放会话可复用() -> void:
	var key := ScoreManagerScript.replay_payload_key("hash-a", _snapshot())
	var blob := PackedByteArray([1, 2, 3])
	var session := ScoreManagerScript.build_replay_session("hash-a", key, 42, blob)
	assert_true(
		ScoreManagerScript.is_replay_session_reusable(session, "hash-a", key, blob),
		"同一成绩 + 同一回放应允许只补传第 2 步")


func test_会话不可复用时必须完整重传() -> void:
	var snapshot := _snapshot()
	var key := ScoreManagerScript.replay_payload_key("hash-a", snapshot)
	var blob := PackedByteArray([1, 2, 3])
	var session := ScoreManagerScript.build_replay_session("hash-a", key, 42, blob)
	assert_false(
		ScoreManagerScript.is_replay_session_reusable({}, "hash-a", key, blob),
		"空会话不可复用")
	assert_false(
		ScoreManagerScript.is_replay_session_reusable(session, "hash-a", key, PackedByteArray()),
		"无回放字节不可复用")
	assert_false(
		ScoreManagerScript.is_replay_session_reusable(session, "hash-b", key, blob),
		"不同谱面不可复用")
	assert_false(
		ScoreManagerScript.is_replay_session_reusable(
			session, "hash-a", ScoreManagerScript.replay_payload_key("hash-a", _snapshot(999)),
			blob),
		"不同成绩不可复用")
	assert_false(
		ScoreManagerScript.is_replay_session_reusable(
			session, "hash-a", key, PackedByteArray([9, 9, 9])),
		"不同回放字节不可复用")
	var no_score_id := ScoreManagerScript.build_replay_session("hash-a", key, 0, blob)
	assert_false(
		ScoreManagerScript.is_replay_session_reusable(no_score_id, "hash-a", key, blob),
		"缺少成绩 Id 不可复用")


func test_回放会话键区分不同游玩() -> void:
	var base := ScoreManagerScript.replay_payload_key("hash-a", _snapshot())
	assert_eq(ScoreManagerScript.replay_payload_key("hash-a", _snapshot()), base)
	assert_ne(
		ScoreManagerScript.replay_payload_key("hash-a", _snapshot(1000001)), base,
		"分数变化必须换键")
	assert_ne(
		ScoreManagerScript.replay_payload_key("hash-a", _snapshot(1000000, 12346)), base,
		"游玩耗时变化必须换键（同谱面新一局不能复用旧成绩 Id）")
	assert_ne(
		ScoreManagerScript.replay_payload_key("hash-b", _snapshot()), base,
		"谱面变化必须换键")


func test_回放上传地址与请求头() -> void:
	assert_eq(
		ScoreManagerScript.replay_upload_url("https://thmixce.org", 42),
		"https://thmixce.org/api/scores/42/replay")
	var headers := ScoreManagerScript.replay_upload_headers("dev-123")
	assert_true(headers.has("Content-Type: application/octet-stream"))
	assert_true(headers.has("X-Device-Id: dev-123"))
	var anonymous_headers := ScoreManagerScript.replay_upload_headers("")
	assert_eq(anonymous_headers.size(), 2, "空设备标识只应保留 Content-Type 与 Accept")
	for header in anonymous_headers:
		assert_false(header.begins_with("X-Device-Id:"), "空设备标识不应发送 X-Device-Id")


func test_回放错误码优先取响应体() -> void:
	assert_eq(
		ScoreManagerScript.replay_error_code({
			"ok": false,
			"status": 400,
			"data": {"error": "replay_claim_mismatch"},
			"error": "HTTP 400 (result=0)",
		}),
		"replay_claim_mismatch")
	assert_eq(
		ScoreManagerScript.replay_error_code({
			"ok": false,
			"status": 0,
			"data": null,
			"error": "request_failed: 2",
		}),
		"request_failed: 2")
