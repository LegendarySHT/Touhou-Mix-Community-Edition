extends "res://tests/helpers/base_test.gd"

## TrackView「同曲续播快路径」的静音重放 —— **行为级**验证（真调 C# 后端）。
##
## 事故（2026-12-07）：C# 的运行时静音集 `_mutedVirtualChannels` 只在 LoadMidiFile
## 里清空，而快路径（reuse_playback / reuse_paused）不经过它。于是打歌页写进去的
## 运行时静音在回到 TrackView 后仍然生效 —— 按钮显示"未静音"却没声音。
##
## 修复给了快路径两步：
##   1. `PlaybackDisplay.clear_track_channel_mutes()` —— 清掉后端残留；
##   2. `TrackView._apply_persisted_track_mutes()` —— 按 MidiData 权威状态重放。
## 本文件验证这两步**组合起来**的结果：清空后按 MidiData 重放，后端静音集恰好
## 等于用户真正设过的静音（不多不少）。这正是修复的充要条件。
##
## 【刻意不入树】用 `TrackView.gd.new()` 而不是 instantiate 场景：场景的 `_ready`
## 会因 `ServiceHub.playback` 在 GUT 下为 null 而 push_error（GUT 会把任何
## push_error 记成用例失败），且 `@onready` 解析 `%Name` 依赖 owner 关系。
## 这里只需要那一个纯逻辑方法，手动注入两个成员即可。

const TRACK_MUTED := 3
const CHANNEL_MUTED := 5
const TRACK_LEAKED := 1
const CHANNEL_LEAKED := 9

const TRACK_VIEW_SCRIPT := preload("res://UI/Views/TrackView/TrackView.gd")


func _playback() -> Node:
	var pd := PlaybackDisplay.instance
	if pd == null:
		pending("PlaybackDisplay autoload 未就绪，跳过")
	return pd


func after_each() -> void:
	var pd := _playback()
	if pd != null:
		pd.clear_track_channel_mutes()


## 造一个只带"用户真正设过静音"的 MidiData
func _midi_with_user_mute() -> MidiData:
	var midi := MidiData.new()
	midi.set_track_channel_mute(TRACK_MUTED, CHANNEL_MUTED, true)
	return midi


## 只构造脚本实例（不入树），手动注入 manager 与 midi
func _make_track_view(pd: Node, midi: MidiData) -> TrackView:
	var view: TrackView = TRACK_VIEW_SCRIPT.new()
	autoqfree(view)
	view.midi_playback_manager = pd
	view.current_midi_data = midi
	return view


# ========== 核心：清空 + 重放 = 用户设的静音 ==========

func test_重放后只剩用户设的静音_泄漏项被清掉() -> void:
	var pd := _playback()
	if pd == null:
		return
	# 模拟打歌页遗留的门控静音（未启用音轨被静音）
	pd.set_track_channel_mute_runtime(TRACK_LEAKED, CHANNEL_LEAKED, true)
	assert_true(pd.is_track_channel_muted(TRACK_LEAKED, CHANNEL_LEAKED),
		"前置条件：泄漏静音已写入后端")

	var view := _make_track_view(pd, _midi_with_user_mute())

	# 快路径的两步（与 TrackView._load_midi 中的调用顺序一致）
	pd.clear_track_channel_mutes()
	view._apply_persisted_track_mutes()

	assert_false(pd.is_track_channel_muted(TRACK_LEAKED, CHANNEL_LEAKED),
		"泄漏的运行时静音必须被清掉 —— 否则回到 TrackView 后仍只有启用音轨发声（本 bug 现象）")
	assert_true(pd.is_track_channel_muted(TRACK_MUTED, CHANNEL_MUTED),
		"用户真正设过的静音必须被重放回来，不能连带丢掉")


func test_只清空不重放会丢掉用户静音() -> void:
	# 反例守卫：说明"重放"这一步不是多余的
	var pd := _playback()
	if pd == null:
		return
	var view := _make_track_view(pd, _midi_with_user_mute())
	view._apply_persisted_track_mutes()
	assert_true(pd.is_track_channel_muted(TRACK_MUTED, CHANNEL_MUTED),
		"前置条件：重放后用户静音已生效")

	pd.clear_track_channel_mutes()
	assert_false(pd.is_track_channel_muted(TRACK_MUTED, CHANNEL_MUTED),
		"只清空不重放时用户静音会丢 —— 这正是必须有 _apply_persisted_track_mutes 的原因")


func test_没有静音配置时重放是空操作() -> void:
	var pd := _playback()
	if pd == null:
		return
	var view := _make_track_view(pd, MidiData.new())
	pd.clear_track_channel_mutes()
	view._apply_persisted_track_mutes()
	assert_false(pd.is_track_channel_muted(TRACK_MUTED, CHANNEL_MUTED),
		"没有任何持久化静音时，重放不得凭空造出静音")
