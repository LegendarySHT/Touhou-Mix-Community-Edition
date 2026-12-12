extends "res://tests/helpers/base_test.gd"

## UI/Components/LogConsole/LogEntryRow.gd —— 日志行的展开/收起与主题配色。
##
## 为什么值得测：这三个行为都是「用户点了没反应 / 看不清」这类体验问题，
## 不会抛异常、不会被 CI 拦住，只能靠测试锁住：
##   1. 整行可点击展开，且**能再点收回**（曾经只有警告/错误能点，且展开后收不回）；
##   2. 正文被省略号截断的普通日志也能展开看全；
##   3. 调用栈块在浅色主题下必须「浅底深字」，不能深底压深字。
##
## 用真实场景实例：这些行为依赖 Label 的实际排版尺寸，脱离场景树测不出来。

const RowScene := preload("res://UI/Components/LogConsole/LogEntryRow.tscn")


func _make_row(level: int, message: String, extra: Dictionary = {}) -> PanelContainer:
	var row: PanelContainer = RowScene.instantiate()
	row.level = level
	var entry := {
		"level": level, "time_text": "12:00:00", "source": "Test",
		"message": message, "count": 1,
	}
	entry.merge(extra, true)
	row.entry = entry
	add_child_autofree(row)
	row.accent_color = Color("#5b8cff")
	return row


func test_警告与错误行可展开() -> void:
	var row := _make_row(2, "警告")
	assert_true(row.is_expandable(), "警告行应可展开")


func test_短信息行不可展开() -> void:
	var row := _make_row(1, "短")
	await _wait_layout(row)
	assert_false(row.is_expandable(), "放得下的短日志不应显示可展开")


func test_被截断的长信息行可展开() -> void:
	# 足够长，必然超出列宽被省略号截断
	var long_text := "很长的日志内容。".repeat(30)
	var row := _make_row(1, long_text)
	await _wait_layout(row)
	assert_true(row.is_expandable(), "被 … 截断的普通日志应可展开")


## 等一帧让 Label 完成排版：截断判定依赖实际宽度，布局前无法判断
func _wait_layout(row: Control) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	row.refresh_truncation()


func test_展开后仍可展开以便收回() -> void:
	var row := _make_row(2, "警告")
	row.toggle_expanded()
	assert_true(row.expanded, "第一次点击应展开")
	assert_true(row.is_expandable(), "已展开的行必须仍判定为可展开，否则收不回去")


func test_可重复展开与收起() -> void:
	var row := _make_row(3, "错误")
	for i in range(3):
		row.toggle_expanded()
		var expected := (i % 2 == 0)
		assert_eq(row.expanded, expected, "第 %d 次点击后展开态应为 %s" % [i + 1, str(expected)])


## 展开后正文换行，行必须跟着变高，文字不能向上溢出所在行。
##
## 【为什么值得测】MessageLabel 是全矩形锚点 + 垂直居中，而 MessageCell 在
## HBoxContainer 里原本固定 30px。展开后正文从 30 涨到 200+，却仍以 30px 高的
## Cell 为中心，结果向上溢出 87px（实测）。现在展开时会延迟一帧把 Cell 高度
## 同步为 Label 的实际布局高度，让整行一起长高。
func test_展开后正文不溢出所在行() -> void:
	var row := _make_row(1, "很长的日志内容，展开后会换行显示。".repeat(12))
	await _wait_layout(row)
	var row_box: Control = row.get_node("Root/Row")
	var msg: Label = row.get_node("%MessageLabel")
	var cell: Control = row.get_node("%MessageCell")
	var collapsed_height := row.size.y

	row.toggle_expanded()
	# _sync_cell_height 延迟一帧，等两帧让布局稳定
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame

	var top_offset := msg.get_global_rect().position.y - row_box.get_global_rect().position.y
	assert_gt(cell.size.y, collapsed_height, "展开后内容单元格应随正文变高")
	assert_gt(row.size.y, collapsed_height, "整行应随正文变高")
	assert_lt(absf(top_offset), 1.0, "正文顶端应贴齐所在行，不能向上溢出（实际 %.1f）" % top_offset)


func test_收起后行高恢复() -> void:
	var row := _make_row(1, "很长的日志内容，展开后会换行显示。".repeat(12))
	await _wait_layout(row)
	var collapsed_height := row.size.y
	var cell: Control = row.get_node("%MessageCell")

	row.toggle_expanded()
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
	assert_gt(row.size.y, collapsed_height, "展开应变高")

	row.toggle_expanded()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_almost_eq(row.size.y, collapsed_height, 1.0, "收起后应恢复到原行高")
	assert_eq(cell.custom_minimum_size.y, 0.0, "收起后应清除内容单元格的额外高度")


## 点击层必须铺满整行且可接收事件。
##
## 【为什么值得测】行在 ScrollContainer 里，滚动容器会先吃掉行的 gui_input
## （实测行收到次数为 0），所以「点整行」只能靠一个真正 STOP 的子控件。
## 曾经用 `_expand_btn.disabled = not can_expand` 控制，而布局完成前判定必然为
## false，按钮被永久禁用 —— 表现就是「可展开的行点不动」。
func test_点击层铺满整行且可接收事件() -> void:
	var row := _make_row(1, "很长的日志内容。".repeat(30))
	await _wait_layout(row)
	var btn: Button = row.get_node("%ExpandBtn")
	assert_eq(btn.mouse_filter, Control.MOUSE_FILTER_STOP, "可展开时点击层必须接收事件")
	assert_false(btn.disabled, "不能用 disabled 控制：布局前判错会永久禁用")
	# 铺满整行：宽高应接近行的内容尺寸
	assert_gt(btn.size.x, row.size.x * 0.9, "点击层应横向铺满整行")
	assert_gt(btn.size.y, 20.0, "点击层应有可点高度")


func test_不可展开的行不接收点击() -> void:
	var row := _make_row(1, "短")
	await _wait_layout(row)
	var btn: Button = row.get_node("%ExpandBtn")
	assert_eq(btn.mouse_filter, Control.MOUSE_FILTER_IGNORE,
		"不可展开的行应让出事件，避免吞掉滚动/拖拽")
	assert_false(row.is_expandable(), "短日志不应被判为可展开")


## 面板刷新新日志时不能重建已有行，否则正在展开的行会被销毁。
func test_展开态在行刷新后仍可恢复() -> void:
	var row := _make_row(1, "很长的日志内容。".repeat(30))
	await _wait_layout(row)
	row.toggle_expanded()
	assert_true(row.expanded, "应已展开")
	# 模拟面板重建（_expanded_ids 会记住这个 key）
	var key := "%s|%s" % [row.entry.get("time", ""), row.entry.get("message", "")]
	var expanded_ids := {key: true}
	var row2 := _make_row(1, "很长的日志内容。".repeat(30))
	row2.expanded = bool(expanded_ids.get(key, false))
	await _wait_layout(row2)
	assert_true(row2.expanded, "重建后应按记忆恢复展开态")
	assert_true(row2.is_expandable(), "已展开的行必须仍可收起")


func test_展开后正文换行完整显示() -> void:
	var long_text := "很长的日志内容。".repeat(30)
	var row := _make_row(1, long_text)
	await _wait_layout(row)
	row.toggle_expanded()
	var msg: Label = row.get_node("%MessageLabel")
	assert_eq(msg.autowrap_mode, TextServer.AUTOWRAP_WORD_SMART, "展开后应换行")
	assert_eq(msg.text_overrun_behavior, TextServer.OVERRUN_NO_TRIMMING, "展开后不应再截断")


func test_收起后恢复单行省略() -> void:
	var row := _make_row(1, "很长的日志内容。".repeat(30))
	await _wait_layout(row)
	row.toggle_expanded()
	row.toggle_expanded()
	var msg: Label = row.get_node("%MessageLabel")
	assert_eq(msg.autowrap_mode, TextServer.AUTOWRAP_OFF, "收起后应关闭换行")
	assert_eq(msg.text_overrun_behavior, TextServer.OVERRUN_TRIM_ELLIPSIS, "收起后应恢复省略号")


func test_详情区随展开显隐() -> void:
	var row := _make_row(3, "错误", {"file": "res://X.gd", "line": 7,
		"stack": "GDScript backtrace (most recent call last):\n    [0] foo (res://X.gd:7)"})
	var detail: Control = row.get_node("%Detail")
	assert_false(detail.visible, "初始应收起")
	row.toggle_expanded()
	assert_true(detail.visible, "展开后详情区应可见")
	row.toggle_expanded()
	assert_false(detail.visible, "再次点击应收起")


func test_调用栈配色浅色下可读() -> void:
	var row := _make_row(3, "错误", {"file": "res://X.gd", "line": 7,
		"stack": "GDBacktrace\n    [0] foo (res://X.gd:7)"})
	row.toggle_expanded()
	# 浅色主题下的取值（与 LogConsole._stack_bg / _stack_text_color 一致）
	var light_bg := Color(0.90, 0.93, 0.97, 1.0)
	var light_text := Color("#2f3338")
	row.apply_theme_colors(Color("#2f3338"), Color("#5c6883"), Color("#ffffff"),
		light_bg, light_text)

	var label: Label = row.get_node("%StackLabel")
	var panel: PanelContainer = row.get_node("%StackPanel")
	var text_col: Color = label.get_theme_color("font_color")
	var bg_col: Color = (panel.get_theme_stylebox("panel") as StyleBoxFlat).bg_color
	# WCAG AA 正文标准 4.5；浅色下修复前是深底深字，远达不到
	var ratio := _contrast_ratio(text_col, bg_col)
	assert_gt(ratio, 4.5, "浅色下调用栈对比度应 >= 4.5，实际 %.2f" % ratio)


func test_调用栈配色深色下可读() -> void:
	var row := _make_row(3, "错误", {"stack": "GDBacktrace"})
	row.toggle_expanded()
	row.apply_theme_colors(Color("#f2f5fb"), Color("#a6b1c9"), Color("#181e2b"),
		Color(0.025, 0.035, 0.06, 0.75), Color("#a6b1c9"))

	var label: Label = row.get_node("%StackLabel")
	var panel: PanelContainer = row.get_node("%StackPanel")
	var ratio := _contrast_ratio(
		label.get_theme_color("font_color"),
		(panel.get_theme_stylebox("panel") as StyleBoxFlat).bg_color)
	assert_gt(ratio, 4.5, "深色下调用栈对比度应 >= 4.5，实际 %.2f" % ratio)


## WCAG 2.x 相对亮度对比度
func _contrast_ratio(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


func _luminance(c: Color) -> float:
	return 0.2126 * _linear(c.r) + 0.7152 * _linear(c.g) + 0.0722 * _linear(c.b)


func _linear(v: float) -> float:
	return v / 12.92 if v <= 0.03928 else pow((v + 0.055) / 1.055, 2.4)
