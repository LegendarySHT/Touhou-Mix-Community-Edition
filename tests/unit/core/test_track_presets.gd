extends "res://tests/helpers/base_test.gd"


func test_解析各难度档位的推荐音轨() -> void:
	var presets := TrackPresets.parse_presets("普通版：开启Track1,2\n困难版：开启Track3,4\n简单版：开启Track5")
	assert_eq(presets["easy"], [5])
	assert_eq(presets["normal"], [1, 2])
	assert_eq(presets["hard"], [3, 4])


func test_直接推荐归入中等档位() -> void:
	var presets := TrackPresets.parse_presets("推荐启用音轨：6, 9, 10")
	assert_eq(presets["normal"], [6, 9, 10])
	assert_true(presets["easy"].is_empty())
	assert_true(presets["hard"].is_empty())


func test_未识别难度名称归入中等档位() -> void:
	var presets := TrackPresets.parse_presets("特别版：开启Track2,5")
	assert_eq(presets["normal"], [2, 5])


func test_缺失档位按顺序回退() -> void:
	var presets := {"easy": [], "normal": [2, 4], "hard": []}
	var res := TrackPresets.resolve(presets, 2)
	assert_eq(res["tracks"], [2, 4])
	assert_eq(int(res["resolved_level"]), 1)
	assert_true(bool(res["fallback"]))

	var only_easy := {"easy": [7], "normal": [], "hard": []}
	var res2 := TrackPresets.resolve(only_easy, 2)
	assert_eq(res2["tracks"], [7])
	assert_eq(int(res2["resolved_level"]), 0)
	assert_true(bool(res2["fallback"]))


func test_全部档位为空时返回无预设() -> void:
	var res := TrackPresets.resolve({"easy": [], "normal": [], "hard": []}, 0)
	assert_eq((res["tracks"] as Array).size(), 0)
	assert_false(bool(res["has_presets"]))


func test_规整轨道列表去重并排序() -> void:
	var norm := TrackPresets.normalize_presets({"easy": [3, 1, 3], "hard": ["5", 2]})
	assert_eq(norm["easy"], [1, 3])
	assert_eq(norm["hard"], [2, 5])
