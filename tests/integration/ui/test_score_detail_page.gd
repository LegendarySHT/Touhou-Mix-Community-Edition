extends "res://tests/helpers/base_test.gd"

## 成绩详情页数据补全：回放头补全配置/平台/耗时，公开玩家资料补全总 PP/等级

func _make_page():
	var scene = load("res://UI/Components/PopupWindow/ScoreDetailPage.tscn")
	var page = scene.instantiate()
	add_child_autofree(page)
	page.setup({
		"id": 1, "totalScore": 123456, "accuracy": 0.995, "rank": "SS",
		"username": "tester", "displayName": "Tester",
	})
	return page


func test_回放生成配置补全输入模式轨道与其它配置() -> void:
	var page = _make_page()
	assert_eq((page.get_node("%ConfigTab") as Button).text, "用户配置")
	page.set_replay_meta({"generation": {
		"lane_count": 12, "density_cap_per_sec": 8, "instant_block_threshold": 0.2,
		"short_block_threshold": 1.0, "min_tap_interval": 0.15, "cooldown_seconds": 0.15,
		"max_touch_move_velocity": 1200.0, "max_touch_count": 2,
		"generate_instant_connect": true, "generate_short_connect": true,
		"max_instant_connect_seconds": 1.0, "min_block_spacing": 1,
		"near_note_slide_window_seconds": 0.75,
		"hand_model_enabled": true, "key_width": 40.0, "screen_width": 1920.0,
		"long_max_time": 0.0, "long_length_scaling": 1.0, "enabledIndices": [1, 2, 3, 4],
	}})
	assert_eq(page.call("_fmt_config_number", "near_note_slide_window_seconds", "s"),
		"0.75 s")
	assert_eq(page.call("_fmt_difficulty"), "未提供", "难度仅能推测时不显示")
	assert_eq(page.call("_fmt_input_mode"), "未提供", "仅 meta 时缺 judge 信息")
	page.apply_replay_stats({
		"keyboardMode": true, "effectiveLaneCount": 8, "playDurationMs": 123000.0,
		"platform": "Android", "timingMeanMs": 1.5, "timingStddevMs": 12.0,
		"timingOffsetCount": 100, "timingHistogram": [0, 0, 0, 0, 0, 0, 10, 10, 10, 10, 10, 10],
		"perfectTimingCounts": [1, 2, 3, 4, 5],
		"accuracyHistory": [{"timeMs": 1000, "accuracy": 0.98}, {"timeMs": 50000, "accuracy": 0.995}],
		"earlyCount": 60, "lateCount": 40,
		"selected_track_configs": {"1": [0], "2": [0, 2]},
		"note_fall_mode": 0, "note_fall_time": 0.7,
		"note_fall_speed_after_judge_multiplier": 1.25,
		"judge_criteria": 1, "judge_window_ms": 2, "judge_invalid_timing": 1,
		"perfect_time": 0.05, "great_time": 0.1, "good_time": 0.15, "bad_time": 0.2,
		"judge_line_position": 230, "check_instant_blocks_when_finger_up": true,
		"only_perfect_instant_blocks_before_judge": false, "long_connect_center": false,
		"note_visual_width": 180.45, "note_judge_width": 90.2,
	})
	assert_eq(page.call("_fmt_input_mode"), "键盘模式")
	assert_eq(page.call("_fmt_effective_lanes"), "8 轨")
	assert_true(str(page.call("_fmt_keyboard_keys")).contains("回放未记录"))
	assert_eq(page.call("_platform_text"), "Android")
	assert_true(str(page.call("_format_play_duration")).contains("2:03"))
	assert_eq(page.call("_track_config_text"), "CH0:轨1,轨2; CH2:轨2")
	var early_raw: Dictionary = page.call("_record_int_opt", ["earlyCount", "early_count"])
	var late_raw: Dictionary = page.call("_record_int_opt", ["lateCount", "late_count"])
	assert_eq(int(early_raw.get("value", -1)), 60, "回放统计应补全 Early 计数")
	assert_eq(int(late_raw.get("value", -1)), 40, "回放统计应补全 Late 计数")
	assert_eq(page.call("_fmt_note_fall_mode"), "匀速")
	assert_eq(page.call("_fmt_note_fall_time"), "0.70 s")
	assert_eq(page.call("_fmt_fall_speed_multiplier"), "1.25×")
	assert_eq(page.call("_fmt_judge_criteria"), "最佳时机(先现先判)")
	assert_eq(page.call("_fmt_judge_window"), "500ms")
	assert_eq(page.call("_fmt_judge_invalid_timing"), "Perfect后")
	assert_eq(page.call("_fmt_judge_windows"), "50 / 100 / 150 / 200 ms")
	assert_eq(page.call("_fmt_long_connect_mode"), "边缘连接")
	var other_rows: Array = page.call("_build_other_config_rows")
	assert_eq(other_rows.size(), 13, "其它配置应显示全部已解析字段")


func test_公开玩家资料补全昵称与总PP等级() -> void:
	var page = _make_page()
	page.apply_player_profile(
		{"displayName": "Tester2", "bio": "bio"}, {"totalPp": 169.0})
	assert_eq(page.call("_display_name"), "Tester2")
	var subline := str(page.call("_player_subline_text"))
	assert_true(subline.contains("Lv.13"), "总 PP 169 -> Lv.13")
	assert_true(subline.contains("169.00"), "应显示总 PP")


func test_无榜单名次时隐藏名次占位横线() -> void:
	var page = _make_page()
	var rank_label := page.get_node("%RankLabel") as Label
	assert_false(rank_label.visible, "无排名数据时不应显示占位横线")
	var ranked = _make_page()
	ranked.call("setup", {"id": 2, "totalScore": 1000, "accuracy": 0.9, "rank": "A",
		"_leaderboard_rank": 3})
	var ranked_label := ranked.get_node("%RankLabel") as Label
	assert_true(ranked_label.visible)
	assert_eq(ranked_label.text, "第 3 名")


func test_回放头合并推断下落模式与判定配置() -> void:
	var launcher = load("res://Game/ReplayLauncher.gd").new()
	var calc := NoteFallCalculator.new()
	var linear_lut := PackedFloat32Array()
	var quad_lut := PackedFloat32Array()
	linear_lut.resize(17)
	quad_lut.resize(17)
	for i in range(17):
		var p := float(i) / 16.0
		linear_lut[i] = calc.evaluate_curve_progress(p, Tween.TRANS_LINEAR, Tween.EASE_IN)
		quad_lut[i] = calc.evaluate_curve_progress(p, Tween.TRANS_QUAD, Tween.EASE_IN)
	var stats := {}
	launcher.call("_merge_header_stats", stats, {
		"judge": {
			"keyboardMode": false, "laneCount": 8,
			"fallPreMs": 700.0, "fallSpeed": 1.0, "afterSpeedInv": 0.5,
			"beforeCurveLut": quad_lut, "afterCurveLut": quad_lut,
			"judgeMode": 1, "judgeWindowMs": 1000, "judgeInvalidTiming": 2,
			"checkSlideWhenFingerUp": true, "onlyPerfectSlides": false,
			"longConnectCenter": true, "viewportHeight": 1080.0, "judgeLineY": 850.0,
			"noteJudgeWidth": 120.0, "noteVisualWidth": 180.0,
			"windows": {"perfect": 50.0, "great": 150.0, "good": 200.0, "bad": 500.0},
		},
		"claim": {"playDurationMs": 1000.0},
		"platform": {"os": "Android"},
	})
	assert_eq(int(stats.get("note_fall_mode", -1)), 1, "QUAD/IN 曲线应推断为加速下落")
	assert_almost_eq(float(stats.get("note_fall_time", 0.0)), 0.7, 0.0001)
	assert_almost_eq(float(stats.get("note_fall_speed_after_judge_multiplier", 0.0)), 2.0, 0.0001)
	assert_eq(int(stats.get("judge_window_ms", -1)), 1, "1000ms 应映射为 1s 选项")
	assert_almost_eq(float(stats.get("perfect_time", 0.0)), 0.05, 0.0001)
	assert_eq(int(stats.get("judge_line_position", -1)), 230)
	assert_eq(bool(stats.get("long_connect_center", false)), true)
	stats = {}
	launcher.call("_merge_header_stats", stats, {
		"judge": {
			"keyboardMode": false, "laneCount": 8,
			"beforeCurveLut": linear_lut, "afterCurveLut": linear_lut,
		},
		"claim": {}, "platform": {},
	})
	assert_eq(int(stats.get("note_fall_mode", -1)), 0, "LINEAR 曲线应推断为匀速")


func test_重建成绩数据页后判定颜色标签仍应用主题() -> void:
	var page = _make_page()
	page.apply_replay_stats({
		"earlyCount": 10, "lateCount": 20,
		"timingMeanMs": 1.0, "timingStddevMs": 5.0, "timingOffsetCount": 30,
		"timingHistogram": [0, 0, 0, 0, 0, 0, 5, 5, 5, 5, 5, 5],
	})
	var judge_entries: Array = page.get("_judge_color_labels")
	assert_eq(judge_entries.size(), 10, "重建后只保留当前页的 5 个判定名称与数值标签")
	for entry in judge_entries:
		var label = entry.get("label") as Label
		assert_true(is_instance_valid(label), "判定颜色标签应有效")
		if label != null:
			assert_true(label.has_theme_color_override("font_color"),
				"重建出的判定标签应重新套用颜色")
	var tone_entries: Array = page.get("_tone_labels")
	assert_eq(tone_entries.size(), 2, "重建后只保留当前页的 EARLY/LATE 标签")


func test_异步刷新只更新静态统计节点不重建() -> void:
	var page = _make_page()
	var judge_card = page.get_node("%JudgeCard")
	var perfect_value = page.get_node("%PerfectValue") as Label
	page.apply_replay_stats({
		"earlyCount": 12, "lateCount": 34,
		"timingMeanMs": 2.5, "timingStddevMs": 8.0, "timingOffsetCount": 46,
		"timingHistogram": [0, 0, 0, 0, 0, 0, 12, 12, 6, 6, 5, 5],
	})
	assert_same(page.get_node("%JudgeCard"), judge_card, "统计刷新不应重建判定卡片")
	assert_same(page.get_node("%PerfectValue"), perfect_value, "统计刷新不应重建判定数值节点")
	assert_eq((page.get_node("%EarlyLabel") as Label).text, "EARLY 12")
	assert_eq((page.get_node("%LateLabel") as Label).text, "LATE 34")
	assert_eq((page.get_node("%TimingMeanValue") as Label).text, "+2.50 ms")
	assert_eq((page.get_node("%TimingStddevValue") as Label).text, "8.00 ms")
	assert_true((page.get_node("%TimingHistogramChart") as Control).visible)
	page.set_replay_meta({"verifyStatus": "verified", "payloadBytes": 1024, "payloadSha256": "abc"})
	assert_true((page.get_node("%ExtraReplayCard") as Control).visible)
	assert_eq((page.get_node("%ReplayVerifyStatusValue") as Label).text, "已校验")
	assert_true((page.get_node("%ReplayPayloadBytesValue") as Label).text.contains("1.0 KB"))
