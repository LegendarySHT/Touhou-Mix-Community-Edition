extends "res://tests/helpers/base_test.gd"

## 人声「装配 ≠ 起播」的源码守卫（2026-12-13）。
##
## 事故：带人声的谱面进打歌页，**准备动画/歌曲信息面板期间人声就唱起来**，
## 动画结束 MIDI 起播瞬间才"对上"。
##
## 根因：`ApplyChartVocal` 末尾无条件 `PlayVocal()`，而 Performance 模式下
## `apply_chart_audio_config` 只是装配 —— sequencer 没起播，设备却已被
## `prewarm_audio_device()` 开流。native 的 `vocal_mix` 排在 C# `dataCallback`
## 之后、只认 `vocalPlaying`，于是人声立刻出声（`_renderMuted` 也拦不住：
## 门在回调内，人声在它之后混）。
##
## 修法是把"起播"从装配里摘出来：
##   1. `ApplyChartVocal` 的 PlayVocal 必须带会话状态门控；
##   2. 真正起播收敛到 `play()` 同一栈的 `StartVocalWithPlayback()`。
##
## 这是「接线守卫」而非行为单测：这条不变式散在 C# 两个文件里，行为测试
## （GUT 跑不到 C# 音频线程）覆盖不到，改回去也不会有任何测试变红 ——
## 只有玩家的耳朵能发现。故用源码断言锁住三根线。

const CSHARP_PLAYER := "res://CSharp/MeltySynthPlayer.cs"


func _source(path: String) -> String:
	assert_true(FileAccess.file_exists(path), "必须存在：%s" % path)
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须可读：%s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


## 去注释，避免「解释为什么不能这么写」的注释把断言顶掉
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
		var slash := text.find("//")
		if slash >= 0 and (slash == 0 or text[slash - 1] != ":"):
			text = text.substr(0, slash)
		out.append(text)
	return "\n".join(out)


# ========== 1. 装配路径不得无条件起播 ==========

func test_装配路径的起播条件带会话状态() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_true(src.contains("bool startVocalNow = offsetMs >= 0.0"),
		"ApplyChartVocal 的起播必须收敛成 startVocalNow 变量（便于门控与日志）")
	assert_true(
		src.contains("_currentSongMode != (int)SongMode.Performance || playing"),
		"起播条件必须排除「Performance 装配未起播」这一刻 —— 否则人声在准备动画期间就唱起来"
	)
	assert_false(src.contains("if (offsetMs >= 0.0)\n\t\t{\n\t\t\tma.PlayVocal();"),
		"无条件 PlayVocal 不得复活（正是本 bug 的写法）")


# ========== 2. play() 必须在同一栈拉起人声 ==========

func test_play_同栈拉起人声() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_true(src.contains("StartVocalWithPlayback();"),
		"play() 末尾必须调用 StartVocalWithPlayback() —— 装配阶段人声被按住，须在同一栈拉起")
	# 只靠下一帧 TickVocalSync 不够：预卷提前量只有 150ms 量级。
	assert_true(src.contains("private void StartVocalWithPlayback()"),
		"StartVocalWithPlayback 必须存在（判据与 TickVocalSync 一致）")


# ========== 3. 已唱完的人声不得被重新拉起 ==========

func test_起播不得复活已唱完的人声() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	# native 的 ma_bridge_vocal_play 在 vocalEndReached 时会先 seek(0) 再播：
	# 长伴奏尾巴的曲子上就是"曲尾又唱一遍"。
	assert_true(src.contains("ma.IsVocalPlaying() || ma.IsVocalFinished()"),
		"StartVocalWithPlayback 必须同时挡「已在播」与「已自然唱完」")
	assert_true(src.contains("_vocalSeekSuspended"),
		"必须尊重「人声目标不可达」闩锁，否则 seek 挂起期间会被反复拉起")
