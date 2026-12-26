extends "res://tests/helpers/base_test.gd"

## 「运行时静音跨页泄漏」的接线守卫（2026-12-07）。
##
## 事故链（三个缺陷叠加，缺一不可）：
##   1. C# `ApplyTrackMuteConfig` 在打歌（Performance）模式下把**未启用**的
##      (track, channel) 全部 `set_track_channel_mute(t, c, true)` —— 违反
##      「启用只管音符生成」的语义（39a5f1e 修过一次，6cc5f51 又加回来）。
##   2. 那条门控只写 C# 的 `_mutedVirtualChannels`，**不写** MidiData；
##      而 TrackView 静音按钮的显示状态读 MidiData ⇒ 按钮显示"未静音"却没声音。
##   3. `_mutedVirtualChannels.Clear()` 全仓只有一处（LoadMidiFile），
##      而 TrackView 的「同曲续播」快路径（reuse_playback / reuse_paused）不经过它。
##      再加上 PlayView 退出时先 stop() 再 `is_pause = true`（setter 无条件 pause()），
##      后端被留在 Paused ⇒ 快路径必命中 ⇒ 门控静音永久残留。
##      手动静音开关一次能恢复，是因为那条路会 TryRemove 掉门控项。
##
## 症状：MidiView 直开 PlayView 后，回 TrackView 仍只有启用音轨发声。
##
## 这里用源码文本断言锁「接线」（与 test_profile_history_loading.gd 同一手法）：
## 这几处都是"某处必须调用某方法"的约束，单测覆盖不到，但改动它们就是重新引入 bug。

const CSHARP_PLAYER := "res://CSharp/MeltySynthPlayer.cs"
const CSHARP_TRANSPORT := "res://CSharp/MeltySynthPlayer.Transport.cs"
const TRACK_VIEW := "res://UI/Views/TrackView/TrackView.gd"
const PLAY_VIEW := "res://UI/Views/PlayView/PlayView.gd"
const PLAY_SESSION := "res://UI/Views/PlayView/PlaySession.gd"
const PLAYBACK_DISPLAY := "res://Game/PlaybackDisplay.gd"


func _source(path: String) -> String:
	assert_true(FileAccess.file_exists(path), "必须存在：%s" % path)
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须可读：%s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


## 去掉行注释与块注释：解释「为什么不能这么写」的注释本身会把断言顶掉
func _strip_comments(src: String) -> String:
	var out := PackedStringArray()
	var in_block := false
	for line in src.split("\n"):
		var text := line
		if in_block:
			var end_idx := text.find("*/")
			if end_idx < 0:
				continue
			text = text.substr(end_idx + 2)
			in_block = false
		var start_idx := text.find("/*")
		if start_idx >= 0 and text.find("*/", start_idx) < 0:
			text = text.substr(0, start_idx)
			in_block = true
		# 行注释：整行以 // 开头或行内 // 之后的部分
		var slash := text.find("//")
		if slash >= 0:
			# 跳过 "://" 这类字符串里的伪注释
			if slash == 0 or text[slash - 1] != ":":
				text = text.substr(0, slash)
		out.append(text)
	return "\n".join(out)


# ========== 缺陷 1：C# 不得把「音轨启用」门控成静音 ==========

func test_打歌配置不再按音轨启用门控静音() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_false(src.contains("IsChannelSelected"),
		"C# 不得再按 selected_track_configs 决定静音：启用只控制音符生成，"
		+ "发声由静音/独奏负责（重新引入 = 复现「只有启用音轨发声」）")
	assert_false(src.contains("useGameplayConfig"),
		"打歌门控参数必须彻底删除，不能只置空调用点（留着就会被再次接上）")


func test_静音配置只按持久化状态与独奏下发() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_true(src.contains("private void ApplyTrackMuteConfig(Dictionary<string, object> cfg, int[] pairs)"),
		"ApplyTrackMuteConfig 的签名必须只剩 (cfg, pairs)：多一个开关就是门控的入口")
	assert_true(src.contains("\"track_channel_mute_state\""),
		"静音必须仍按持久化状态下发")
	assert_true(src.contains("\"solo_pairs\""),
		"独奏必须仍按 solo_pairs 下发")


func test_换曲入口不再传打歌门控() -> void:
	var src := _strip_comments(_source(CSHARP_TRANSPORT))
	assert_false(src.contains("useGameplayConfig"),
		"LoadAndPlayCore 不得再传打歌门控：Performance 与 Preview 的音频配置必须一致")


# ========== 缺陷 3：快路径必须重放静音，且后端不能停在 Paused ==========

func test_同曲续播快路径会清空并重放静音() -> void:
	var src := _strip_comments(_source(TRACK_VIEW))
	assert_true(src.contains("clear_track_channel_mutes()"),
		"reuse_playback / reuse_paused 分支必须清空后端运行时静音集，"
		+ "否则任何静音残留都会跨页泄漏（_mutedVirtualChannels 只在 LoadMidiFile 清空）")
	assert_true(src.contains("_apply_persisted_track_mutes()"),
		"清空之后必须按 MidiData 权威状态重放持久化静音，否则会把用户设的静音丢掉")


func test_静音重放只处理静音不碰其它配置() -> void:
	var src := _strip_comments(_source(TRACK_VIEW))
	var body_start := src.find("func _apply_persisted_track_mutes")
	assert_true(body_start >= 0, "必须存在 _apply_persisted_track_mutes")
	if body_start < 0:
		return
	var next_func := src.find("\nfunc ", body_start + 10)
	var body := src.substr(body_start, (next_func - body_start) if next_func > 0 else -1)
	assert_true(body.contains("track_channel_mute_state"),
		"重放必须读 MidiData 的 track_channel_mute_state")
	assert_true(body.contains("set_track_channel_mute_runtime"),
		"重放必须走 runtime 静音接口（不改持久化状态，避免重复落盘）")
	assert_false(body.contains("selected_track_configs"),
		"重放不得把启用状态混进静音（这正是本 bug 的语义错误）")


func test_离开打歌页不会把后端按成暂停() -> void:
	var src := _strip_comments(_source(PLAY_VIEW))
	# 定位 is_pause 的 setter 块
	var setter_start := src.find("var is_pause: bool = false:")
	assert_true(setter_start >= 0, "PlayView 必须仍以 is_pause 表达 UI 暂停态")
	if setter_start < 0:
		return
	var setter_end := src.find("\nfunc ", setter_start)
	var setter := src.substr(setter_start, (setter_end - setter_start) if setter_end > 0 else -1)
	assert_true(setter.contains("_play_session.pause()"),
		"is_pause 的 setter 必须把暂停委托给 PlaySession")
	var session_src := _strip_comments(_source(PLAY_SESSION))
	var pause_start := session_src.find("func pause() -> void:")
	assert_true(pause_start >= 0, "PlaySession 必须提供 pause()")
	if pause_start < 0:
		return
	var pause_end := session_src.find("\nfunc ", pause_start + 10)
	var pause_body := session_src.substr(pause_start, (pause_end - pause_start) if pause_end > 0 else -1)
	assert_true(pause_body.contains("is_playing"),
		"PlaySession.pause 必须在 pause() 前判断 is_playing：离开页面时已经 stop()，"
		+ "再无条件 pause() 会把后端留在 Paused，让 TrackView 误走同曲续播快路径")


func test_播放门面提供静音集清理入口() -> void:
	var src := _strip_comments(_source(PLAYBACK_DISPLAY))
	assert_true(src.contains("func clear_track_channel_mutes()"),
		"PlaybackDisplay 必须暴露 clear_track_channel_mutes()（TrackView 的唯一调用入口）")


func test_后端清空静音集的实现存在() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_true(src.contains("public void clear_track_channel_mutes()"),
		"C# 必须提供 clear_track_channel_mutes()：它是快路径上唯一能清空"
		+ "_mutedVirtualChannels 的入口（LoadMidiFile 在快路径上不会被调用）")
