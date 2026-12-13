extends "res://tests/helpers/base_test.gd"

## UI/Components/LogConsole/LogConsole.gd —— 移动端手势与设置项开关。
##
## 为什么值得测：
##   1. 三指下滑在部分设备是系统截屏，会抢先消费事件导致面板永远打不开 ——
##      改成双指后必须防止有人改回三指；
##   2. 设置项 enable_log_console 关闭后，F12 / 手势都不能打开面板。
##
## 注意：这里刻意不调用 show_console()（它依赖 AniMGR/TextScroll，GUT 环境下
## ServiceHub.textScroll 为空会报错）。只测输入判定与开关状态本身。

const ConsoleScene := preload("res://UI/Components/LogConsole/LogConsole.tscn")


func _make_console() -> Control:
	var c: Control = ConsoleScene.instantiate()
	add_child_autofree(c)
	autoqfree(c)
	return c


func _touch(c: Control, index: int, pressed: bool, pos: Vector2) -> void:
	var t := InputEventScreenTouch.new()
	t.index = index
	t.pressed = pressed
	t.position = pos
	c._input(t)


func test_顶部双指按下进入手势捕获() -> void:
	var c := _make_console()
	await get_tree().process_frame
	_touch(c, 0, true, Vector2(200.0, 40.0))
	_touch(c, 1, true, Vector2(300.0, 40.0))
	assert_true(c._drag_captured, "顶部双指按下应进入手势捕获")


func test_单指不触发手势捕获() -> void:
	var c := _make_console()
	await get_tree().process_frame
	_touch(c, 0, true, Vector2(200.0, 40.0))
	assert_false(c._drag_captured, "单指不应触发面板手势")


func test_离开顶部区域不捕获() -> void:
	var c := _make_console()
	await get_tree().process_frame
	# 用视口实际高度算阈值之外的位置
	var below_top: float = c.get_viewport_rect().size.y * 0.5 + 100.0
	_touch(c, 0, true, Vector2(200.0, below_top))
	_touch(c, 1, true, Vector2(300.0, below_top))
	assert_false(c._drag_captured, "非顶部起手不应捕获（避免误触打歌）")


func test_关闭开关后不响应F12() -> void:
	var c := _make_console()
	await get_tree().process_frame
	c.set_enabled(false)
	var key := InputEventKey.new()
	key.keycode = KEY_F12
	key.pressed = true
	c._input(key)
	await get_tree().process_frame
	assert_false(c.visible, "关闭开关后 F12 不应打开面板")


func test_关闭开关后不响应手势() -> void:
	var c := _make_console()
	await get_tree().process_frame
	c.set_enabled(false)
	_touch(c, 0, true, Vector2(200.0, 40.0))
	_touch(c, 1, true, Vector2(300.0, 40.0))
	assert_false(c._drag_captured, "关闭开关后不应捕获手势")


func test_关闭开关会清掉手势状态() -> void:
	var c := _make_console()
	await get_tree().process_frame
	_touch(c, 0, true, Vector2(200.0, 40.0))
	_touch(c, 1, true, Vector2(300.0, 40.0))
	assert_true(c._drag_captured, "前置条件：已进入手势捕获")
	c.set_enabled(false)
	assert_false(c._drag_captured, "关闭开关应清空手势状态")
	assert_eq(c._input_touches.size(), 0, "触点记录也应清空")


func test_开关状态可切换() -> void:
	var c := _make_console()
	await get_tree().process_frame
	c.set_enabled(false)
	assert_false(c._enabled, "关闭后应为 false")
	c.set_enabled(true)
	assert_true(c._enabled, "重新开启后应为 true")
