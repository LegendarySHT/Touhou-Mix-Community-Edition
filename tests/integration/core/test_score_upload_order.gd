extends "res://tests/helpers/base_test.gd"

const FakeNetScript := preload("res://tests/helpers/fake_score_net_manager.gd")
const ScoreManagerScript := preload("res://Core/ScoreManager.gd")
const OnlineCache := preload("res://Core/OnlineContentCache.gd")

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
	clear_signal_watcher()
	OnlineCache.invalidate(OnlineCache.DIR_REPLAYS, "data|42")
	ScoreManagerScript._replay_data_cache.erase(ScoreManagerScript._replay_memory_key("data", 42))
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


## 以协程方式发起上传并把结果写入 holder，供测试在放行前后检查是否已返回
func _start_upload(manager: ScoreManager, midi: MidiData, holder: Dictionary,
		replay_blob: PackedByteArray) -> void:
	holder["result"] = await manager.upload_score(midi, _snapshot(), replay_blob)


func test_上传等待成绩与回放两步都完成() -> void:
	var manager: ScoreManager = ScoreManagerScript.new()
	add_child_autofree(manager)
	var midi := MidiData.new()
	midi.file_hash = "hash-upload-order"
	var fake := _fake_net as FakeNetScript
	fake.replay_progress_steps.append(0.5)
	var holder: Dictionary = {}
	# 达到进度条阈值（64KB）才会传入进度回调
	var replay_blob := PackedByteArray()
	replay_blob.resize(64 * 1024)

	_start_upload(manager, midi, holder, replay_blob)
	for _index in range(5):
		await get_tree().process_frame
	assert_eq(fake.chart_checks, 1)
	assert_eq(fake.score_posts, 1)
	assert_true(fake.replay_started, "成绩成功后应继续发起回放上传")
	assert_false(fake.replay_finished, "回放未放行时应保持挂起")
	assert_true(holder.is_empty(), "回放未完成时 upload_score 不应返回")

	fake.release_replay = true
	for _index in range(5):
		await get_tree().process_frame
	assert_true(fake.replay_finished, "放行后回放请求应完成")
	assert_false(holder.is_empty(), "回放完成后 upload_score 应返回")
	var result: Dictionary = holder.get("result", {})
	assert_true(result.get("ok", false), "两步都完成才返回成功")
	assert_true(result.get("replay_uploaded", false), "成功结果应标记回放已上传")
	assert_eq(fake.replay_progress_events, [0.5, 1.0], "进度回调应包含中间进度与完成 1.0")
	assert_true(manager.is_replay_data_cached(42), "回放上传成功后应写入本地回放缓存")
	var cached_blob: PackedByteArray = ScoreManagerScript._peek_cached_replay_data(42)
	assert_true(cached_blob == replay_blob, "缓存内容应为刚上传的回放字节")


func test_上传完成由_ScoreManager_发出成功事件且已清在途标记() -> void:
	var manager: ScoreManager = ScoreManagerScript.new()
	add_child_autofree(manager)
	var midi := MidiData.new()
	midi.file_hash = "hash-upload-event-success"
	watch_signals(EvtBus)
	var in_flight_at_event: Array[bool] = []
	var on_uploaded := func(_midi_hash: String) -> void:
		in_flight_at_event.append(manager.is_upload_in_flight(midi.file_hash))
	EvtBus.score_uploaded.connect(on_uploaded)
	var holder: Dictionary = {}

	_start_upload(manager, midi, holder, PackedByteArray())
	for _index in range(5):
		await get_tree().process_frame
	EvtBus.score_uploaded.disconnect(on_uploaded)

	assert_false(holder.is_empty(), "上传应已完成")
	assert_signal_emit_count(EvtBus, "score_uploaded", 1)
	assert_signal_emitted_with_parameters(EvtBus, "score_uploaded", [midi.file_hash])
	assert_signal_not_emitted(EvtBus, "score_upload_failed")
	assert_eq(in_flight_at_event, [false], "事件发出时在途标记应已清除")


func test_回放失败但成绩已入库仍发出成功事件() -> void:
	var manager: ScoreManager = ScoreManagerScript.new()
	add_child_autofree(manager)
	var midi := MidiData.new()
	midi.file_hash = "hash-upload-event-replay-failed"
	var fake := _fake_net as FakeNetScript
	fake.release_replay = true
	fake.fail_replay = true
	watch_signals(EvtBus)
	var holder: Dictionary = {}

	_start_upload(manager, midi, holder, PackedByteArray([1, 2, 3]))
	for _index in range(5):
		await get_tree().process_frame

	var result: Dictionary = holder.get("result", {})
	assert_false(result.get("ok", false), "回放失败时整次上传不应返回成功")
	assert_eq(str(result.get("stage", "")), "replay")
	assert_signal_emit_count(EvtBus, "score_uploaded", 1)
	assert_signal_emitted_with_parameters(EvtBus, "score_uploaded", [midi.file_hash])
	assert_signal_not_emitted(EvtBus, "score_upload_failed")


func test_成绩上传失败发出失败事件() -> void:
	var manager: ScoreManager = ScoreManagerScript.new()
	add_child_autofree(manager)
	var midi := MidiData.new()
	midi.file_hash = "hash-upload-event-score-failed"
	var fake := _fake_net as FakeNetScript
	fake.fail_score = true
	watch_signals(EvtBus)
	var holder: Dictionary = {}

	_start_upload(manager, midi, holder, PackedByteArray())
	for _index in range(5):
		await get_tree().process_frame

	var result: Dictionary = holder.get("result", {})
	assert_false(result.get("ok", false), "成绩 POST 失败时上传不应返回成功")
	assert_signal_emit_count(EvtBus, "score_upload_failed", 1)
	assert_signal_emitted_with_parameters(EvtBus, "score_upload_failed", [midi.file_hash])
	assert_signal_not_emitted(EvtBus, "score_uploaded")
