extends "res://tests/helpers/base_test.gd"

## MidiDescriptionParser 的音频偏移解析（2026-12-10 符号约定）。
##
## 约定：与原版 thmix 一致——正=人声领先、负=人声落后。解析只做「秒→毫秒」，
## 不翻转符号。未提及返回 null（不是 -1，避免与真实 -1ms 冲突）。
## 这个测试锁住「解析值符号正确 + 哨兵语义」，防止再出现符号翻转。


func test_正值解析为正毫秒_人声领先() -> void:
	assert_eq(
		MidiDescriptionParser._parse_audio_offset("参考音频偏移：0.05秒（因设备而异）"),
		50,
		"0.05 秒 → +50ms（人声领先），符号不翻转"
	)
	assert_eq(
		MidiDescriptionParser._parse_audio_offset("音频偏移：0.1"),
		100,
		"0.1 秒 → +100ms"
	)


func test_负值解析为负毫秒_人声落后() -> void:
	assert_eq(
		MidiDescriptionParser._parse_audio_offset("音频偏移：-0.05"),
		-50,
		"-0.05 秒 → -50ms（人声落后），符号不翻转"
	)
	assert_eq(
		MidiDescriptionParser._parse_audio_offset("参考音频偏移：-0.4秒（因设备而异）"),
		-400,
		"原版真实负值 -0.4 秒 → -400ms"
	)


func test_未提及返回_null_哨兵() -> void:
	assert_null(
		MidiDescriptionParser._parse_audio_offset("这是一段没有偏移信息的简介"),
		"未提及音频偏移必须返回 null，不能用 -1（会与真实 -1ms 冲突）"
	)


func test_parse_结果中偏移字段默认_null() -> void:
	var result := MidiDescriptionParser.parse("普通简介，无任何偏移")
	assert_true(result.has("audio_offset_ms"), "parse 结果必须含 audio_offset_ms 键")
	assert_null(result["audio_offset_ms"], "未提及偏移时字段值为 null")


func test_零偏移解析为零而非空() -> void:
	assert_eq(
		MidiDescriptionParser._parse_audio_offset("音频偏移：0"),
		0,
		"0 是合法显式值，不能当未提及"
	)
