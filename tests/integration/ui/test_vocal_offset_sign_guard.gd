extends "res://tests/helpers/base_test.gd"

## 人声偏移符号约定的源码守卫（2026-12-10）。
##
## 事故：CE 原语义是「正=人声落后」，与原版 thmix「正=人声领先」相反，
## 导致从原版迁移的谱面（简介 0.05 是原版 MP3 解码补偿）在 CE 里方向错位。
## 2026-12-10 起统一翻转为原版语义并支持负值（正=领先、负=落后）。
##
## 这是「接线守卫」而非行为单测：符号约定散落在 C# 的 seek 公式、装配路径、
## 门控阈值、漂移同步四处，任何一处写反都不会让其它测试失败，但方向就错了。
## 这里用源码断言锁死关键行，防止未来维护把符号改回去。GUT/普通单测覆盖不到。

const CSHARP_PLAYER := "res://CSharp/MeltySynthPlayer.cs"
const CSHARP_TRANSPORT := "res://CSharp/MeltySynthPlayer.Transport.cs"
const BRIDGE := "res://CSharp/MeltySynthPlayer.MiniaudioBridge.cs"
const PLAYBACK_DISPLAY := "res://Game/PlaybackDisplay.gd"
const PARSER := "res://Core/MidiDescriptionParser.gd"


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


# ========== seek 公式：必须是 midi + offset ==========

func test_seek_公式为正号_经纯函数() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	assert_true(src.contains("midiPositionMs + offsetMs"),
		"ComputeVocalSeekPos 必须是 midi + offset（正=人声领先）；写回 midi - offset 就是复现符号 bug")
	assert_false(src.contains("midiPositionMs - get_vocal_offset_ms()"),
		"旧的 midi - offset 公式不得复活")


func test_装配路径补了_seek_否则提前方向反() -> void:
	var src := _strip_comments(_source(CSHARP_PLAYER))
	# ApplyChartVocal 里必须在设完 offset 后调一次 SeekVocalToMidi(0.0)，
	# 否则人声领先场景会从 0 起播、方向相反。
	assert_true(src.contains("SeekVocalToMidi(0.0)"),
		"装配路径必须按 offset 定位人声（SeekVocalToMidi(0.0)），漏掉则人声领先方向反")


# ========== 负值支持：三处 clamp 不得复活 ==========

func test_bridge_不再把负值_clamp_成零() -> void:
	var src := _strip_comments(_source(BRIDGE))
	assert_false(src.contains("offsetMs < 0.0 ? 0.0 : offsetMs"),
		"SetVocalOffsetMs 不得再把负值 clamp 成 0（负值=人声落后，是合法值）")


func test_start_vocal_at_不再把负值_clamp_成零() -> void:
	var src := _strip_comments(_source(CSHARP_TRANSPORT))
	assert_false(src.contains("offsetMs > 0.0 ? offsetMs : 0.0"),
		"start_vocal_at 不得再 clamp 负值")


# ========== 漂移同步公式：必须是 midi + offset ==========

func test_漂移同步期望位置为正号() -> void:
	var src := _strip_comments(_source(CSHARP_TRANSPORT))
	assert_true(src.contains("GetMidiContentClockMs() + offsetMs"),
		"漂移同步期望人声位置必须是 midi + offset，否则每 1.5s 把领先的人声拉回")
	assert_false(src.contains("GetMidiContentClockMs() - offsetMs"),
		"旧的 midi - offset 漂移公式不得复活")


# ========== 门控：只有人声落后（负值）才需要按住 ==========

func test_门控复位按正值放行() -> void:
	var src := _strip_comments(_source(BRIDGE))
	assert_true(src.contains("GetVocalOffsetMs() >= 0.0"),
		"门控复位：人声领先/零（offset>=0）立即放行，只有落后才等门控")


func test_门控阈值取负值绝对值() -> void:
	var src := _strip_comments(_source(BRIDGE))
	assert_true(src.contains("Math.Max(0.0, -offsetMs)"),
		"门控延迟阈值必须取负 offset 的绝对值（人声落后多少）")


# ========== 解析层：哨兵用 null、符号不翻转 ==========

func test_解析哨兵为_null_且写入不取反() -> void:
	var parser := _strip_comments(_source(PARSER))
	assert_true(parser.contains("return null"),
		"解析器未提及偏移必须返回 null 哨兵")
	var display := _strip_comments(_source(PLAYBACK_DISPLAY))
	assert_false(display.contains('desc_parse["audio_offset_ms"] >= 0'),
		"不得再用 >= 0 判断哨兵（会吞掉真实负值），应判断 != null")
