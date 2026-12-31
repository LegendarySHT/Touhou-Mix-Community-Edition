extends "res://tests/helpers/base_test.gd"


func test_邻轨近音转滑块时间保留小数() -> void:
	assert_true(SettingsMapper.validate_value("near_note_slide_window_seconds", "0.125"))
	assert_eq(
		SettingsMapper.clamp_value("near_note_slide_window_seconds", "0.125"),
		0.125,
		"浮点生成设置不能在提交时被转成整数"
	)
