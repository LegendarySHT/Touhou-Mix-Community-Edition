extends "res://tests/helpers/base_test.gd"

const ScoreViewScript := preload("res://UI/Views/ScoreView/ScoreView.gd")


func test_成绩与回放两步都成功() -> void:
	assert_eq(
		ScoreViewScript.classify_upload_result({"ok": true, "replay_uploaded": true}),
		"success")


func test_回放失败但成绩已入库单独归类() -> void:
	assert_eq(
		ScoreViewScript.classify_upload_result({
			"ok": false,
			"stage": "replay",
			"score_uploaded": true,
			"status": 500,
			"error": "HTTP 500 (result=0)",
		}),
		"replay_failed")


func test_成绩上传失败仍是普通失败() -> void:
	assert_eq(
		ScoreViewScript.classify_upload_result({
			"ok": false,
			"status": 500,
			"error": "HTTP 500 (result=0)",
		}),
		"failed")
	assert_eq(
		ScoreViewScript.classify_upload_result({
			"ok": false,
			"stage": "replay",
			"score_uploaded": false,
			"error": "replay_invalid",
		}),
		"failed")


func test_回放失败错误码转为可读中文() -> void:
	assert_eq(ScoreViewScript.replay_failure_text("replay_too_large"), "回放文件过大")
	assert_eq(ScoreViewScript.replay_failure_text("replay_invalid"), "回放数据无效")
	assert_eq(ScoreViewScript.replay_failure_text("HTTP 500 (result=0)"), "HTTP 500 (result=0)")
	assert_eq(ScoreViewScript.replay_failure_text(""), "上传异常")


func test_跳过上传保持原归类() -> void:
	assert_eq(
		ScoreViewScript.classify_upload_result({
			"ok": false,
			"skipped": true,
			"error": "chart_not_found",
		}),
		"skipped")
