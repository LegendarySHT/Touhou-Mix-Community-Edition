extends "res://tests/helpers/base_test.gd"

## Utilities/Logger.gd —— 日志文件占用统计与文件清理辅助（设置页「清除所有日志文件」）。
## 不启动 writer 线程、不碰真实日志目录，用临时目录验证递归统计与删除行为。

const LoggerLib := preload("res://Utilities/Logger.gd")

var _root: String
var _sub: String

func before_each() -> void:
	_root = "user://logger_log_files_test_%d/" % Time.get_ticks_usec()
	_sub = _root.path_join("ReplayDiagnostics")
	DirAccess.make_dir_recursive_absolute(_sub)

func after_each() -> void:
	LoggerLib.clear_directory_files(_root)
	if DirAccess.dir_exists_absolute(_sub):
		DirAccess.remove_absolute(_sub)
	if DirAccess.dir_exists_absolute(_root):
		DirAccess.remove_absolute(_root)


func _write_file(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert_not_null(f, "测试文件应可写入: %s" % path)
	if f != null:
		f.store_string(text)
		f.close()


func test_目录占用统计包含子目录文件() -> void:
	_write_file(_root.path_join("game_2026-12-28.log"), "12345")
	_write_file(_sub.path_join("replay_failed_abcdef01.thmreplay"), "1234567")
	assert_eq(LoggerLib.get_directory_size_bytes(_root), 12, "应合并统计日志与回放诊断文件大小")


func test_清理目录文件保留目录本身() -> void:
	_write_file(_root.path_join("game_2026-12-28.log"), "12345")
	_write_file(_sub.path_join("replay_failed_abcdef01.thmreplay"), "1234567")
	LoggerLib.clear_directory_files(_root)
	assert_eq(LoggerLib.get_directory_size_bytes(_root), 0, "清理后占用应归零")
	assert_true(DirAccess.dir_exists_absolute(_root), "根目录本身应保留")
	assert_true(DirAccess.dir_exists_absolute(_sub), "子目录本身应保留")
	assert_false(FileAccess.file_exists(_root.path_join("game_2026-12-28.log")), "日志文件应被删除")
	assert_false(FileAccess.file_exists(_sub.path_join("replay_failed_abcdef01.thmreplay")),
		"回放诊断文件应被删除")


func test_不存在的目录统计为零且清理不报错() -> void:
	var missing := "user://logger_log_files_missing_%d/" % Time.get_ticks_usec()
	assert_eq(LoggerLib.get_directory_size_bytes(missing), 0)
	LoggerLib.clear_directory_files(missing)
