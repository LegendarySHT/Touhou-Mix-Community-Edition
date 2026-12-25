extends "res://tests/helpers/base_test.gd"

## 谱面统计（下载/游玩/赞踩/平均准度）键名映射与本地 info.json 合并守卫（issue #110）。
##
## 服务端 ChartResponse 字段：downloadCount / playCount / likeCount / dislikeCount / avgAccuracy；
## 本地 info.json 与 MidiData 沿用旧键名：downloadCount / trialCount / upCount / downCount / avgAccuracy。
## 下载落盘只写一次数据是旧行为；这里同时守住下载时的键名映射与在线刷新时的合并规则。

var _rm: ResourceManager


func before_each() -> void:
	_rm = ResourceManager.new()


func after_each() -> void:
	if is_instance_valid(_rm):
		_rm.free()
	_rm = null


func test_下载落盘把服务端统计键映射到本地键() -> void:
	var local := _rm._build_local_json({
		"hash": HASH_A,
		"title": "Song",
		"downloadCount": 12,
		"playCount": 34,
		"likeCount": 56,
		"dislikeCount": 7,
		"avgAccuracy": 0.9123,
	})
	assert_eq(int(local.get("downloadCount", -1)), 12, "downloadCount 应直传")
	assert_eq(int(local.get("trialCount", -1)), 34, "服务端 playCount 应落到本地 trialCount")
	assert_eq(int(local.get("upCount", -1)), 56, "服务端 likeCount 应落到本地 upCount")
	assert_eq(int(local.get("downCount", -1)), 7, "服务端 dislikeCount 应落到本地 downCount")
	assert_near(float(local.get("avgAccuracy", 0.0)), 0.9123)


func test_下载落盘缺少新键时兼容旧键() -> void:
	var local := _rm._build_local_json({
		"hash": HASH_A,
		"trialCount": 3,
		"upCount": 4,
		"downCount": 5,
	})
	assert_eq(int(local.get("trialCount", -1)), 3)
	assert_eq(int(local.get("upCount", -1)), 4)
	assert_eq(int(local.get("downCount", -1)), 5)


func test_写回服务端统计并返回有变化() -> void:
	var json := {
		"downloadCount": 1,
		"trialCount": 2,
		"upCount": 3,
		"downCount": 4,
		"avgAccuracy": 0.5,
	}
	var changed := FileSystemManager.apply_chart_stats_to_local_json(json, {
		"downloadCount": 10,
		"playCount": 20,
		"likeCount": 30,
		"dislikeCount": 40,
		"avgAccuracy": 0.8,
	})
	assert_true(changed)
	assert_eq(int(json.get("downloadCount")), 10)
	assert_eq(int(json.get("trialCount")), 20)
	assert_eq(int(json.get("upCount")), 30)
	assert_eq(int(json.get("downCount")), 40)
	assert_near(float(json.get("avgAccuracy")), 0.8)


func test_统计无变化返回_false() -> void:
	var json := {
		"downloadCount": 10,
		"trialCount": 20,
		"upCount": 30,
		"downCount": 40,
		"avgAccuracy": 0.8,
	}
	var changed := FileSystemManager.apply_chart_stats_to_local_json(json, {
		"downloadCount": 10,
		"playCount": 20,
		"likeCount": 30,
		"dislikeCount": 40,
		"avgAccuracy": 0.8,
	})
	assert_false(changed, "字段完全一致时不应判定为有变化（避免无谓写盘）")


func test_服务端缺字段保留本地旧值() -> void:
	var json := {
		"downloadCount": 10,
		"trialCount": 20,
		"upCount": 30,
		"downCount": 40,
		"avgAccuracy": 0.8,
	}
	var changed := FileSystemManager.apply_chart_stats_to_local_json(json, {
		"downloadCount": 99,
		"playCount": null,
	})
	assert_true(changed)
	assert_eq(int(json.get("downloadCount")), 99)
	assert_eq(int(json.get("trialCount")), 20, "playCount 为 null 时应保留旧值")
	assert_eq(int(json.get("upCount")), 30)
	assert_eq(int(json.get("downCount")), 40)
	assert_near(float(json.get("avgAccuracy")), 0.8)


func test_统计负数与越界准度被钳制() -> void:
	var json := {
		"downloadCount": 1,
		"trialCount": 1,
		"upCount": 1,
		"downCount": 1,
		"avgAccuracy": 0.5,
	}
	var changed := FileSystemManager.apply_chart_stats_to_local_json(json, {
		"downloadCount": -5,
		"playCount": -1,
		"likeCount": -2,
		"dislikeCount": -3,
		"avgAccuracy": 1.5,
	})
	assert_true(changed)
	assert_eq(int(json.get("downloadCount")), 0)
	assert_eq(int(json.get("trialCount")), 0)
	assert_eq(int(json.get("upCount")), 0)
	assert_eq(int(json.get("downCount")), 0)
	assert_near(float(json.get("avgAccuracy")), 1.0)


func test_MidiData_水合读取刷新后的本地统计() -> void:
	var json := {
		"hash": HASH_A,
		"downloadCount": 10,
		"trialCount": 20,
		"upCount": 30,
		"downCount": 40,
		"avgAccuracy": 0.8,
	}
	var midi := MidiData.new()
	midi.from_json(json)
	assert_eq(midi.download_count, 10)
	assert_eq(midi.trial_count, 20)
	assert_eq(midi.up_count, 30)
	assert_eq(midi.down_count, 40)
	assert_near(midi.avg_accuracy, 0.8)
