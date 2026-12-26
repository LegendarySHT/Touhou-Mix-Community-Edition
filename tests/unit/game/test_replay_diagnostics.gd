extends "res://tests/helpers/base_test.gd"

const ReplayDiagnostics := preload("res://Game/ReplayDiagnostics.gd")


func test_自校验失败默认保存且忽略环境变量() -> void:
	assert_true(ReplayDiagnostics.should_dump(false, ""))
	assert_true(ReplayDiagnostics.should_dump(false, "0"))


func test_总开关关闭时不保存任何诊断() -> void:
	assert_false(ReplayDiagnostics.is_enabled(0))
	assert_true(ReplayDiagnostics.is_enabled(1))
	assert_false(ReplayDiagnostics.should_dump(false, "", false))
	assert_false(ReplayDiagnostics.should_dump(true, "all", false))
	var dir := "user://replay_diagnostics_disabled_test_%d" % Time.get_ticks_usec()
	var path := ReplayDiagnostics.maybe_dump(
		dir, "abcdef0123456789", PackedByteArray([1, 2, 3]), false, "",
		"2026-12-26T01:02:03", 7, false)
	assert_eq(path, "")
	assert_false(DirAccess.dir_exists_absolute(dir))


func test_自校验成功仅在显式开启时保存() -> void:
	assert_false(ReplayDiagnostics.should_dump(true, ""))
	assert_false(ReplayDiagnostics.should_dump(true, "0"))
	assert_true(ReplayDiagnostics.should_dump(true, "1"))
	assert_true(ReplayDiagnostics.should_dump(true, " all "))


func test_诊断文件名包含状态短哈希和时间且路径安全() -> void:
	var name := ReplayDiagnostics.build_file_name(
		"0123456789abcdef0123456789abcdef",
		false,
		"2026-12-26T01:02:03",
		42)
	assert_eq(name, "replay_failed_01234567_2026-12-26T01-02-03_42.thmreplay")


func test_仅在需要时写入完整回放字节() -> void:
	var dir := "user://replay_diagnostics_test_%d" % Time.get_ticks_usec()
	var blob := PackedByteArray([0x1f, 0x8b, 0x08, 0x00])
	var path := ReplayDiagnostics.maybe_dump(
		dir, "abcdef0123456789", blob, true, "all",
		"2026-12-26T01:02:03", 7)
	assert_true(path.ends_with("replay_ok_abcdef01_2026-12-26T01-02-03_7.thmreplay"), path)
	assert_eq(FileAccess.get_file_as_bytes(path), blob)
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(dir)


func test_谱面诊断文件名包含短哈希短指纹与序号() -> void:
	var name := ReplayDiagnostics.build_chart_file_name(
		"0123456789abcdef0123456789abcdef",
		"abcdef0123456789abcdef0123456789",
		42)
	assert_eq(name, "chart_01234567_abcdef012345_42.bin")
