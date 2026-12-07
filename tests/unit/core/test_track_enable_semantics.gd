extends "res://tests/helpers/base_test.gd"

## 「音轨启用」的语义守卫：启用/禁用只决定该轨音符是否参与打歌生成与显示，
## **不得**改变发声状态（发声由静音 / 独奏按钮负责）。
##
## 事故（2026-12-07）：C# 侧曾在打歌（Performance）模式下把 selected_track_configs 里
## 未启用的 (track, channel) 全部 `set_track_channel_mute(t, c, true)`。于是
## 「MidiView 直开 PlayView → 返回 TrackView」后整首只剩启用轨发声，且 TrackView 的
## 静音按钮显示"未静音"（它读 MidiData，而门控只写 C# 的 _mutedVirtualChannels）。
##
## 本文件锁的是**数据层**的语义（MidiData 的启用状态与静音状态必须互不影响）；
## 代码接线（C# 不得门控、TrackView 快路径必须重放静音）见
## tests/integration/ui/test_track_mute_leak_guard.gd。

const TRACK := 3
const CHANNEL := 5


func _make_midi(enabled_tracks: Dictionary = {}) -> MidiData:
	var midi := MidiData.new()
	for track_index in enabled_tracks:
		for ch in enabled_tracks[track_index]:
			midi.set_track_channel_enabled(int(track_index), int(ch), true)
	midi.set_track_config_initialized(true)
	return midi


# ========== 启用状态与静音状态互不影响 ==========

func test_禁用音轨不改动静音状态() -> void:
	var midi := _make_midi({TRACK: [CHANNEL]})
	midi.set_track_channel_enabled(TRACK, CHANNEL, false)
	assert_false(midi.is_track_channel_selected(TRACK, CHANNEL),
		"禁用后该 (track, channel) 不应再属于启用集")
	assert_false(midi.get_track_channel_mute(TRACK, CHANNEL),
		"禁用音轨不得把它标成静音：启用只控制音符生成，发声由静音/独奏负责")


func test_重新启用音轨不改动静音状态() -> void:
	var midi := _make_midi()
	midi.set_track_channel_enabled(TRACK, CHANNEL, true)
	assert_true(midi.is_track_channel_selected(TRACK, CHANNEL), "重新启用后应回到启用集")
	assert_false(midi.get_track_channel_mute(TRACK, CHANNEL),
		"重新启用同样不得触碰静音状态")


func test_静音音轨仍然可以处于启用集() -> void:
	var midi := _make_midi({TRACK: [CHANNEL]})
	midi.set_track_channel_mute(TRACK, CHANNEL, true)
	assert_true(midi.is_track_channel_selected(TRACK, CHANNEL),
		"静音不应把音轨踢出启用集（两个概念必须正交）")
	assert_true(midi.get_track_channel_mute(TRACK, CHANNEL), "静音状态应保留")


# ========== 启用集只喂给音符生成，不进音频配置 ==========

func test_禁用后不再出现在生成用的启用对里() -> void:
	var midi := _make_midi({TRACK: [CHANNEL]})
	midi.set_track_channel_enabled(TRACK, CHANNEL, false)
	assert_false(midi.get_enabled_pairs_flat().has("%d:%d" % [TRACK, CHANNEL]),
		"禁用后该对必须从 enabled_pairs_flat 消失（PlayView 据此过滤音符）")
	assert_eq(midi.get_enabled_pair_keys().size(), 0,
		"禁用后编码数组里不应再有该对")


func test_导出配置里启用与静音是两份独立数据() -> void:
	var midi := _make_midi({TRACK: [CHANNEL]})
	midi.set_track_channel_mute(0, 0, true)
	var cfg := midi.export_runtime_config()
	assert_true(cfg.has("selected_track_configs"),
		"导出配置必须保留 selected_track_configs（音符生成用）")
	assert_true(cfg.has("track_channel_mute_state"),
		"导出配置必须保留 track_channel_mute_state（发声用）")
	var enabled: Dictionary = cfg["selected_track_configs"]
	var muted: Dictionary = cfg["track_channel_mute_state"]
	assert_true(enabled.has(TRACK), "启用集应包含被启用的轨道")
	assert_false(muted.has(TRACK),
		"静音集不得因为'该轨被启用'而被写入（只有用户真的静音才写）")


func test_导出配置不把启用状态写成静音() -> void:
	# 反例守卫：启用某轨后，静音集必须仍为空（历史上正是这里被同步成静音）
	var midi := _make_midi()
	midi.set_track_channel_enabled(2, 1, true)
	var cfg := midi.export_runtime_config()
	var muted: Dictionary = cfg["track_channel_mute_state"]
	assert_true(muted.is_empty(),
		"启用音轨不得在静音集里留下任何条目，否则重进页面就会按它静音")
