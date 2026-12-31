extends "res://tests/helpers/base_test.gd"

## 音轨预设字段 trackPresets：规范化、精确集合匹配、默认档位回退与只改启用集合的语义。

const ACTUAL_PAIRS := [[0, 0], [1, 0], [1, 1], [2, 0]]


func _make_midi(presets: Array = []) -> MidiData:
	var midi := MidiData.new()
	midi.track_presets = presets
	return midi


func test_规范化预设_保留字段顺序且去重排序_pairs() -> void:
	var norm := TrackPresets.normalize_presets([
		{"role": "NORMAL", "name": " 中等 ", "pairs": [[2, 1], [0, 2], [2, 1]]},
		{"role": "", "name": "自定义版", "pairs": [[1, 0], [0, 0]]},
	])
	assert_eq(norm.size(), 2)
	assert_eq(norm[0]["role"], "normal")
	assert_eq(norm[0]["name"], "中等")
	assert_eq(norm[0]["pairs"], [[0, 2], [2, 1]], "pairs 应去重并按 (track, channel) 升序")
	assert_eq(norm[1]["name"], "自定义版", "任意名称保留在字段顺序中")
	assert_eq(norm[1]["role"], "")


func test_规范化预设_丢弃空名空对重复名与非法项() -> void:
	var norm := TrackPresets.normalize_presets([
		{"role": "easy", "name": "", "pairs": [[0, 0]]},
		{"role": "easy", "name": "无对", "pairs": []},
		{"name": "简单", "pairs": [[0, 0]]},
		{"name": "简单", "pairs": [[1, 0]]},
		"not-a-dict",
	])
	assert_eq(norm.size(), 1)
	assert_eq(norm[0]["name"], "简单")
	assert_eq(norm[0]["pairs"], [[0, 0]], "重名保留先出现的一项")


func test_精确集合匹配_命中预设下标() -> void:
	var midi := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[0, 0], [2, 0]]},
		{"role": "hard", "name": "困难", "pairs": [[0, 0], [0, 0], [1, 0]]},
		{"role": "", "name": "同集合后项", "pairs": [[1, 0], [0, 0]]},
	])
	midi.set_track_channel_enabled(0, 0, true)
	midi.set_track_channel_enabled(2, 0, true)
	midi.set_track_config_initialized(true)
	assert_eq(TrackPresets.current_match_index(midi, ACTUAL_PAIRS), 0)


func test_重复集合预设_选择排在最前的一个() -> void:
	var midi := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[1, 0], [0, 0]]},
		{"role": "hard", "name": "困难", "pairs": [[0, 0], [1, 0]]},
	])
	midi.set_track_channel_enabled(0, 0, true)
	midi.set_track_channel_enabled(1, 0, true)
	midi.set_track_config_initialized(true)
	assert_eq(TrackPresets.current_match_index(midi, ACTUAL_PAIRS), 0, "多个预设相同取最前")


func test_未匹配任何预设_返回自定义() -> void:
	var midi := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
	])
	midi.set_track_channel_enabled(1, 1, true)
	midi.set_track_config_initialized(true)
	assert_eq(TrackPresets.current_match_index(midi, ACTUAL_PAIRS), -1, "未精确匹配视为自定义")


func test_没有预设_始终自定义_且未初始化视为全部启用() -> void:
	var midi := _make_midi([])
	assert_eq(TrackPresets.current_match_index(midi, ACTUAL_PAIRS), -1)
	var entries := TrackPresets.get_entries(midi, ACTUAL_PAIRS)
	assert_eq(entries.size(), 1, "无预设时仅剩自定义项")
	assert_true(bool(entries[0].get("is_custom", false)))
	assert_eq(int(entries[0].get("index", 0)), -1)
	assert_eq(entries[0]["pairs"], [[0, 0], [1, 0], [1, 1], [2, 0]], "未初始化默认启用全部实际 pairs")


func test_未初始化时全部启用与全部轨道预设精确匹配() -> void:
	var midi := _make_midi([
		{"role": "", "name": "全开", "pairs": ACTUAL_PAIRS},
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
	])
	assert_eq(TrackPresets.current_match_index(midi, ACTUAL_PAIRS), 0, "未初始化等价于全部启用")


func test_选项条目按字段顺序显示任意名称并追加自定义() -> void:
	var midi := _make_midi([
		{"role": "", "name": "演出用", "pairs": [[1, 0]]},
		{"role": "easy", "name": "Alpha", "pairs": [[0, 0]]},
	])
	var entries := TrackPresets.get_entries(midi, ACTUAL_PAIRS)
	assert_eq(entries.size(), 3)
	assert_eq(entries[0]["name"], "演出用")
	assert_eq(entries[1]["name"], "Alpha")
	assert_false(bool(entries[0].get("is_custom", true)))
	assert_true(bool(entries[2].get("is_custom", false)))


func test_默认档位_先按对应_role_选择() -> void:
	var midi := _make_midi([
		{"role": "normal", "name": "中等", "pairs": [[1, 0]]},
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
		{"role": "hard", "name": "困难", "pairs": [[2, 0]]},
	])
	var easy := TrackPresets.resolve_default_preset_for_level(midi, TrackPresets.LEVEL_EASY)
	assert_eq(int(easy["index"]), 1)
	assert_false(bool(easy["fallback"]))
	assert_false(bool(easy["used_all"]))


func test_默认档位_缺失时按中等简单困难回退() -> void:
	var easy_and_hard := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
		{"role": "hard", "name": "困难", "pairs": [[2, 0]]},
	])
	# 请求中等 → 回退顺序 中等(缺) → 简单(有) → 困难
	var res := TrackPresets.resolve_default_preset_for_level(easy_and_hard, TrackPresets.LEVEL_NORMAL)
	assert_eq(int(res["index"]), 0, "中等缺失时先回退简单")
	assert_true(bool(res["fallback"]))

	var only_easy := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
	])
	# 请求困难 → 回退顺序 中等(缺) → 简单(有)
	var res2 := TrackPresets.resolve_default_preset_for_level(only_easy, TrackPresets.LEVEL_HARD)
	assert_eq(int(res2["index"]), 0, "困难缺失时先回退中等，再回退简单")
	assert_true(bool(res2["fallback"]))

	var only_hard := _make_midi([
		{"role": "hard", "name": "困难", "pairs": [[2, 0]]},
	])
	# 请求简单 → 回退顺序 中等(缺) → 简单(即自身已缺) → 困难(有)
	var res3 := TrackPresets.resolve_default_preset_for_level(only_hard, TrackPresets.LEVEL_EASY)
	assert_eq(int(res3["index"]), 0, "简单缺失时最后回退困难")
	assert_true(bool(res3["fallback"]))


func test_默认档位_无任何角色预设时回退全部启用() -> void:
	var midi := _make_midi([
		{"role": "", "name": "自定义", "pairs": [[0, 0]]},
	])
	var res := TrackPresets.resolve_default_preset_for_level(midi, TrackPresets.LEVEL_NORMAL)
	assert_eq(int(res["index"]), -1)
	assert_true(bool(res["used_all"]))


func test_应用预设_只启用精确_pairs_不改其它运行时配置() -> void:
	var midi := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[1, 1]]},
	])
	midi.set_track_channel_volume(1, 1, 0.8)
	midi.set_track_channel_mute(0, 0, true)
	midi.solo_pairs[1] = [1]
	midi.set_track_channel_instrument_override(0, 0, 1, 2, "Piano")
	var res := TrackPresets.apply_preset(midi, 0, false, ACTUAL_PAIRS)
	assert_true(bool(res["ok"]))
	assert_eq(midi.get_enabled_pairs_flat().keys(), ["1:1"], "只启用预设里的 (track, channel)")
	assert_true(midi.is_track_config_initialized())
	assert_near(midi.get_track_channel_volume(1, 1), 0.8)
	assert_true(midi.get_track_channel_mute(0, 0), "启用状态不得改动静音")
	assert_eq(midi.solo_pairs.get(1, []), [1], "启用状态不得改动独奏")
	assert_eq(midi.get_track_channel_instrument_override(0, 0).get("program", -1), 2)


func test_应用预设_无命中对时回退全部启用() -> void:
	var midi := _make_midi([
		{"role": "", "name": "失效", "pairs": [[9, 0]]},
	])
	var res := TrackPresets.apply_preset(midi, 0, false, ACTUAL_PAIRS)
	assert_true(bool(res["ok"]))
	assert_true(bool(res["fallback_all"]))
	assert_eq(midi.get_enabled_pairs_flat().size(), 4, "无任何命中对时回退全部启用")


func test_应用预设_负下标表示全部启用() -> void:
	var midi := _make_midi([])
	var res := TrackPresets.apply_preset(midi, -1, false, ACTUAL_PAIRS)
	assert_true(bool(res["ok"]))
	assert_eq(midi.get_enabled_pairs_flat().size(), 4)


func test_应用预设_无MIDI实际对时不标记已初始化() -> void:
	var midi := _make_midi([
		{"role": "easy", "name": "简单", "pairs": [[0, 0]]},
	])
	var res := TrackPresets.apply_preset(midi, 0, false, [])
	assert_false(bool(res["ok"]))
	assert_false(midi.is_track_config_initialized(), "没有实际 pairs 时不能假装已初始化")
