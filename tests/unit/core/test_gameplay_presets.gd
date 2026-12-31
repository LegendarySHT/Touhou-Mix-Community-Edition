extends "res://tests/helpers/base_test.gd"


func test_默认生成设置包含全部受控项() -> void:
	var defaults := GameplayPresets.get_generation_defaults()
	for setting_id in GameplayPresets.GENERATION_SETTING_IDS:
		assert_true(defaults.has(setting_id), "生成设置默认值缺少: %s" % setting_id)
	assert_eq(int(defaults["lane_count"]), 12)
	assert_eq(float(defaults["near_note_slide_window_seconds"]), 0.0)
	assert_eq(int(defaults["default_track_preset"]), 1)
	assert_true(GameplayPresets.GENERATION_SETTING_IDS.has("default_track_preset"))


func test_内置预设保留原有难度参数() -> void:
	var presets := GameplayPresets.default_presets()
	assert_eq(presets.size(), 4)
	assert_eq(presets[0]["name"], "Easy")
	assert_eq(presets[1]["name"], "Normal")
	assert_eq(presets[2]["name"], "Hard")
	assert_eq(presets[3]["name"], "Lunatic")
	assert_eq(int(presets[0]["values"]["max_touch_move_speed"]), 800)
	assert_eq(float(presets[0]["values"]["min_tap_interval"]), 0.3)
	assert_eq(int(presets[3]["values"]["max_simultaneous_blocks"]), 8)
	assert_eq(int(presets[3]["values"]["max_block_coalesce_time"]), 0)
	for preset in presets:
		for setting_id in GameplayPresets.GENERATION_SETTING_IDS:
			assert_true(preset["values"].has(setting_id), "预设 %s 缺少 %s" % [preset["name"], setting_id])
		assert_eq(int(preset["values"]["lane_count"]), 12)
		assert_eq(
			float(preset["values"]["near_note_slide_window_seconds"]),
			float(preset["values"]["min_tap_interval"]),
			"内置预设的邻轨近音转滑块时间应跟随连点最小时间间隔"
		)


func test_旧预设补齐邻轨近音转滑块时间并跟随连点间隔() -> void:
	var missing := GameplayPresets.normalize_values({"min_tap_interval": 0.42})
	var legacy := GameplayPresets.normalize_values(
		{"min_tap_interval": 0.37, "near_note_slide_window_seconds": 0.0}, 1)
	var current := GameplayPresets.normalize_values(
		{"min_tap_interval": 0.37, "near_note_slide_window_seconds": 0.08}, 2)

	assert_eq(float(missing["near_note_slide_window_seconds"]), 0.42)
	assert_eq(float(legacy["near_note_slide_window_seconds"]), 0.37)
	assert_eq(float(current["near_note_slide_window_seconds"]), 0.08,
		"当前版预设应保留用户独立设置的值")
