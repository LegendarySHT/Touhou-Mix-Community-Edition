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


## 构造一次左键事件（行内局部坐标）
func _make_click(local_pos: Vector2, pressed: bool = true) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = pressed
	ev.position = local_pos
	return ev


## 模拟一次完整点击（按下 + 松开）。
## 行只在「松开」时切换展开态：展开会让行变高，按下就切会把下面的按钮
## 顶到指针底下，紧接着的松开就误触了它（实测会自动触发复制）。
func _tap(row: Control, local_pos: Vector2) -> void:
	row._on_row_input(_make_click(local_pos, true))
	row._on_row_input(_make_click(local_pos, false))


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


## 行的鼠标过滤必须能接收点击（整行点击靠行自身的 gui_input）。
##
## 【历史纠错】曾误判「ScrollContainer 会吞掉行的 gui_input」——那次是用
## 屏幕外坐标测的。用可见坐标复测，行能正常收到按下/松开各一次。
## 基于错误结论引入的「铺满整行的 ExpandBtn」反而盖住了复制按钮，
## 导致点复制只收起不复制。现在已改回 gui_input。
func test_行可接收鼠标事件() -> void:
	var row := _make_row(1, "很长的日志内容。".repeat(30))
	await _wait_layout(row)
	assert_ne(row.mouse_filter, Control.MOUSE_FILTER_IGNORE,
		"行必须接收鼠标事件（整行点击依赖 gui_input）")


func test_不可展开的行不响应点击() -> void:
	var row := _make_row(1, "短")
	await _wait_layout(row)
	assert_false(row.is_expandable(), "短日志不应被判为可展开")
	# 即使点到行上也不该展开（_on_row_input 首行就判 is_expandable）
	var before: bool = row.expanded
	row._on_row_input(_make_click(Vector2(10, 10)))
	await get_tree().process_frame
	assert_eq(row.expanded, before, "不可展开的行点点击不应改变展开态")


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


## 「复制此条日志」不能被整行点击层盖住。
##
## 点展开详情区（含复制按钮）不应触发展开/收起。
##
## 【为什么值得测】整行点击若不加区域判断，点「复制此条日志」会被当成
## 「点行」从而只收起、复制没执行。这是用户实际反馈过的 bug。
## 现在 `_on_row_input` 用 `_point_in_detail` 把详情区排除在外。
func test_点详情区不切换展开态() -> void:
	var row := _make_row(3, "错误", {
		"file": "res://X.gd", "line": 7,
		"stack": "GDScript backtrace (most recent call first):\n    [0] foo (res://X.gd:7)",
	})
	await _wait_layout(row)
	row.toggle_expanded()
	for i in range(4):
		await get_tree().process_frame

	var copy: Button = row.get_node("%CopyBtn")
	var copy_center: Vector2 = copy.get_global_rect().get_center()
	# 换算成行内局部坐标（与真实点击的 event.position 同源）
	var local := copy_center - row.get_global_rect().position
	assert_true(row._point_in_detail(local), "复制按钮应被判定在详情区内")

	var before: bool = row.expanded
	_tap(row, local)
	await get_tree().process_frame
	assert_eq(row.expanded, before, "点详情区不应收起行")


## 反复展开/收起，行高必须稳定，不能一次比一次大。
##
## 【根因】曾经用 `_message_cell.custom_minimum_size.y = _message_label.size.y + 4`
## 设高度，而 Label 铺满 Cell ⇒ Cell 变高 → Label 变高 → 下次算得更高，
## 正反馈累积，表现为「每按一次条目就长高一点」。
## 现在改成读 Label 的 get_minimum_size（只依赖文本+宽度），幂等。
func test_反复展开行高不累积() -> void:
	var row := _make_row(1, "很长的日志内容，用于验证高度稳定。".repeat(12))
	await _wait_layout(row)
	var cell: Control = row.get_node("%MessageCell")

	# 直接驱动高度同步（不依赖面板的展开流程），重复调用必须是幂等的。
	# 旧实现是 `cell.min_h = label.size.y + 4`，而 Label 铺满 Cell ⇒ 每次调用都涨一点。
	row.expanded = true
	var heights: Array[float] = []
	for i in range(5):
		row._sync_cell_height()
		for k in range(3):
			await get_tree().process_frame
		heights.append(cell.custom_minimum_size.y)

	var min_h: float = heights[0]
	var max_h: float = heights[0]
	for h in heights:
		min_h = minf(min_h, h)
		max_h = maxf(max_h, h)
	assert_lt(max_h - min_h, 2.0,
		"重复同步高度应幂等，实际 %s" % str(heights))


## 展开时不能顺带触发复制。
##
## 【根因】若在「按下」时就切换展开态，行会立刻变高，把「复制此条日志」
## 顶到指针下方，紧接着的松开事件正好落在它上面 → 展开的同时自动复制一次。
## 现在切换放在松开，并在刚切换过的 250ms 内屏蔽复制。
func test_展开不触发复制() -> void:
	var row := _make_row(3, "错误", {
		"file": "res://X.gd", "line": 7,
		"stack": "GDScript backtrace:\n    [0] foo (res://X.gd:7)",
	})
	await _wait_layout(row)
	var copies := {"n": 0}
	row.copy_requested.connect(func(_e): copies["n"] += 1)

	_tap(row, Vector2(60, 15))
	for k in range(4):
		await get_tree().process_frame

	assert_true(row.expanded, "应已展开")
	assert_eq(copies["n"], 0, "展开本身不应触发复制")

	# 屏蔽窗口内直接按复制按钮，也应被忽略（模拟布局变化带来的误触）
	row._on_copy_pressed()
	assert_eq(copies["n"], 0, "刚切换过展开态时，紧跟的复制点击应被屏蔽")

	# 窗口过后再按应正常复制
	row._suppress_copy_until_ms = 0
	row._on_copy_pressed()
	assert_eq(copies["n"], 1, "屏蔽窗口过后复制应正常触发")


## 点摘要行应能展开，再点一次应能收起。
##
## 切换发生在「松开」时（按下只记录位置），模拟一次完整点击要发两个事件。
func test_点摘要行可展开并收起() -> void:
	var row := _make_row(3, "错误", {"file": "res://X.gd", "line": 7, "stack": "trace"})
	await _wait_layout(row)
	assert_false(row.expanded, "初始应收起")

	# 点等级列附近（摘要行内、详情区外）
	_tap(row, Vector2(60, 15))
	await get_tree().process_frame
	assert_true(row.expanded, "点摘要行应展开")

	# 再点同一位置应收起（回归：曾经展开后完全收不回来）
	_tap(row, Vector2(60, 15))
	await get_tree().process_frame
	assert_false(row.expanded, "展开后再点摘要行应能收起")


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
