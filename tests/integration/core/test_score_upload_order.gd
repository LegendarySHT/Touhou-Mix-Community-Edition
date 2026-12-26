extends "res://tests/helpers/base_test.gd"

const FakeNetScript := preload("res://tests/helpers/fake_score_net_manager.gd")
const ScoreManagerScript := preload("res://Core/ScoreManager.gd")

var _fake_net: NetManager = null
var _old_net_def: Variant = null
var _old_net_instance: Variant = null
var _had_net_def: bool = false
var _had_net_instance: bool = false
var _old_score_instance: ScoreManager = null


func before_each() -> void:
	_had_net_def = ServiceHub._defs.has("NetManager")
	_old_net_def = ServiceHub._defs.get("NetManager")
	_had_net_instance = ServiceHub._instances.has("NetManager")
	_old_net_instance = ServiceHub._instances.get("NetManager")
	_fake_net = FakeNetScript.new()
	_fake_net.name = "FakeScoreNet"
	add_child_autofree(_fake_net)
	ServiceHub.adopt("NetManager", _fake_net)
	_old_score_instance = ScoreManagerScript.instance
	ScoreManagerScript.instance = null


func after_each() -> void:
	ScoreManagerScript.instance = _old_score_instance
	if _had_net_def:
		ServiceHub._defs["NetManager"] = _old_net_def
	else:
		ServiceHub._defs.erase("NetManager")
	if _had_net_instance:
		ServiceHub._instances["NetManager"] = _old_net_instance
	else:
		ServiceHub._instances.erase("NetManager")
	_fake_net = null


func _snapshot() -> Dictionary:
	return {
		"total_score": 1000000,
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
		"play_duration_ms": 12345,
	}


func test_成绩先返回而回放在后台完成() -> void:
	var manager: ScoreManager = ScoreManagerScript.new()
	add_child_autofree(manager)
	var midi := MidiData.new()
	midi.file_hash = "hash-upload-order"
	var fake := _fake_net as FakeNetScript

	var result: Dictionary = await manager.upload_score(
		midi, _snapshot(), PackedByteArray([1, 2, 3]))

	assert_true(result.get("ok", false), "成绩请求成功应立即返回")
	assert_eq(fake.chart_checks, 1)
	assert_eq(fake.score_posts, 1)
	assert_true(fake.replay_started, "成绩成功后应已启动回放上传")
	assert_false(fake.replay_finished, "upload_score 返回时不能等回放上传完成")

	fake.release_replay = true
	for _index in range(5):
		await get_tree().process_frame
	assert_true(fake.replay_finished, "放行后回放后台协程应完成")
