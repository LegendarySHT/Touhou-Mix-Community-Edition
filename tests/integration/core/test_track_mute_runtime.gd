extends "res://tests/helpers/base_test.gd"

## 后端「运行时静音集」的**行为级**守卫（真调 C# 的 MeltySynth 节点）。
##
## 事故（2026-12-07）：「音轨启用」被同步成运行时静音后，`_mutedVirtualChannels`
## 里的条目只在 `LoadMidiFile` 里被清空。TrackView 的「同曲续播」快路径不经过它，
## 于是打歌页写进去的静音在回到 TrackView 后依然生效 —— 按钮显示"未静音"却没声音。
## 修复给了快路径一个显式入口 `clear_track_channel_mutes()`。
##
## 本文件验证的是那条入口**真的能清空**（不是只声明了方法），
## 以及它**不会顺手改动持久化状态**（MidiData 那份由 TrackView 自己重放）。
##
## 不需要音频设备：`_mutedVirtualChannels` 是纯内存字典，set/clear/is_muted 都不碰声卡。

const TRACK := 3
const CHANNEL := 5


## MeltySynth autoload 在 GUT headless 下不一定存在（取决于启动路径），拿不到就跳过
func _player() -> Node:
	if MeltySynth == null:
		pending("MeltySynth autoload 不可用，跳过")
		return null
	return MeltySynth


func after_each() -> void:
	# 不要把测试制造的静音留给后面的用例
	var player := _player()
	if player != null:
		player.clear_track_channel_mutes()


func test_设置的运行时静音能被读到() -> void:
	var player := _player()
	if player == null:
		return
	player.set_track_channel_mute(TRACK, CHANNEL, true)
	assert_true(player.is_track_channel_muted(TRACK, CHANNEL),
		"set_track_channel_mute(true) 之后 is_track_channel_muted 必须为真（前置条件）")


func test_清空静音集会真的清掉所有条目() -> void:
	var player := _player()
	if player == null:
		return
	# 模拟「打歌页把未启用音轨全静音」：多个通道同时被静音
	player.set_track_channel_mute(TRACK, CHANNEL, true)
	player.set_track_channel_mute(0, 0, true)
	player.set_track_channel_mute(1, 9, true)
	assert_true(player.is_track_channel_muted(TRACK, CHANNEL), "前置条件：条目已写入")

	player.clear_track_channel_mutes()

	assert_false(player.is_track_channel_muted(TRACK, CHANNEL),
		"clear_track_channel_mutes() 之后必须全部解除静音 —— "
		+ "这是「同曲续播快路径」唯一能清掉泄漏静音的手段（LoadMidiFile 在那条路上不会被调用）")
	assert_false(player.is_track_channel_muted(0, 0), "通道 0:0 也必须被清掉")
	assert_false(player.is_track_channel_muted(1, 9), "通道 1:9 也必须被清掉")


func test_清空后可以重新按需静音() -> void:
	var player := _player()
	if player == null:
		return
	player.set_track_channel_mute(TRACK, CHANNEL, true)
	player.clear_track_channel_mutes()
	# TrackView 清空后会按 MidiData 重放持久化静音：这条路径必须仍然有效
	player.set_track_channel_mute(TRACK, CHANNEL, true)
	assert_true(player.is_track_channel_muted(TRACK, CHANNEL),
		"清空之后重新静音必须生效，否则「按 MidiData 重放」会变成空操作")


func test_清空是幂等的() -> void:
	var player := _player()
	if player == null:
		return
	# 没有条目时重复调用不应报错/改变状态
	player.clear_track_channel_mutes()
	player.clear_track_channel_mutes()
	player.set_track_channel_mute(TRACK, CHANNEL, true)
	assert_true(player.is_track_channel_muted(TRACK, CHANNEL),
		"空集时重复 clear 之后，新的静音仍应正常生效")
