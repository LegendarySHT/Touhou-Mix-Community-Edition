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


func test_回放生成配置可推断难度并补全输入模式与轨道() -> void:
	var page = _make_page()
	page.set_replay_meta({"generation": {
		"lane_count": 12, "density_cap_per_sec": 8, "instant_block_threshold": 0.2,
		"short_block_threshold": 1.0, "min_tap_interval": 0.15, "cooldown_seconds": 0.15,
		"max_touch_move_velocity": 1200.0, "max_touch_count": 2,
		"generate_instant_connect": true, "generate_short_connect": true,
		"max_instant_connect_seconds": 1.0, "min_block_spacing": 1,
		"hand_model_enabled": true, "key_width": 40.0, "screen_width": 1920.0,
		"long_max_time": 0.0, "long_length_scaling": 1.0, "enabledIndices": [1, 2, 3, 4],
	}})
	assert_eq(page.call("_fmt_difficulty"), "Normal（1，由生成参数推断）")
	assert_eq(page.call("_fmt_input_mode"), "未提供", "仅 meta 时缺 judge 信息")
	page.apply_replay_stats({
		"keyboardMode": true, "effectiveLaneCount": 8, "playDurationMs": 123000.0,
		"platform": "Android", "timingMeanMs": 1.5, "timingStddevMs": 12.0,
		"timingOffsetCount": 100, "timingHistogram": [0, 0, 0, 0, 0, 0, 10, 10, 10, 10, 10, 10],
		"perfectTimingCounts": [1, 2, 3, 4, 5],
		"accuracyHistory": [{"timeMs": 1000, "accuracy": 0.98}, {"timeMs": 50000, "accuracy": 0.995}],
		"earlyCount": 60, "lateCount": 40,
		"selected_track_configs": {"1": [0], "2": [0, 2]},
	})
	assert_eq(page.call("_fmt_input_mode"), "键盘模式")
	assert_eq(page.call("_fmt_keyboard_lanes"), "8 轨")
	assert_eq(page.call("_fmt_effective_lanes"), "8（键盘）")
	assert_true(str(page.call("_fmt_keyboard_keys")).contains("8 轨"))
	assert_eq(page.call("_platform_text"), "Android")
	assert_true(str(page.call("_format_play_duration")).contains("2:03"))
	assert_eq(page.call("_track_config_text"), "轨 1: 通道 0；轨 2: 通道 0,2")
	var early_raw: Dictionary = page.call("_record_int_opt", ["earlyCount", "early_count"])
	var late_raw: Dictionary = page.call("_record_int_opt", ["lateCount", "late_count"])
	assert_eq(int(early_raw.get("value", -1)), 60, "回放统计应补全 Early 计数")
	assert_eq(int(late_raw.get("value", -1)), 40, "回放统计应补全 Late 计数")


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
