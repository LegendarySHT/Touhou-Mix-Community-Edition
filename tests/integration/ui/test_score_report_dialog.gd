extends "res://tests/helpers/base_test.gd"

## 举报确认弹窗：空原因不可提交，填写原因后关闭并发出 submitted

func _make_dialog():
	var scene = load("res://UI/Components/PopupWindow/ScoreReportDialog.tscn")
	var dialog = scene.instantiate()
	add_child_autofree(dialog)
	return dialog


func test_空举报原因被拒绝且弹窗保持打开() -> void:
	var dialog = _make_dialog()
	var submitted: Array = []
	dialog.submitted.connect(func(reason: String) -> void: submitted.append(reason))
	dialog.open("举报成绩", "说明", "占位", 20)
	dialog.call("_on_submit_pressed")
	assert_true(dialog.is_open(), "空原因应保持打开")
	assert_true(submitted.is_empty(), "空原因不应发出 submitted")


func test_填写原因后提交并关闭弹窗() -> void:
	var dialog = _make_dialog()
	var submitted: Array = []
	dialog.submitted.connect(func(reason: String) -> void: submitted.append(reason))
	dialog.open("举报成绩", "说明", "占位", 20)
	var edit := dialog.find_child("ReasonEdit", true, false) as TextEdit
	assert_not_null(edit, "应存在举报原因输入框")
	edit.text = "  数据异常  "
	dialog.call("_on_submit_pressed")
	assert_false(dialog.is_open(), "提交后弹窗应关闭")
	assert_eq(submitted.size(), 1)
	assert_eq(submitted[0], "数据异常", "提交原因应去除首尾空白")


func test_超长原因被拒绝() -> void:
	var dialog = _make_dialog()
	var submitted: Array = []
	dialog.submitted.connect(func(reason: String) -> void: submitted.append(reason))
	dialog.open("举报成绩", "说明", "占位", 5)
	var edit := dialog.find_child("ReasonEdit", true, false) as TextEdit
	edit.text = "123456"
	dialog.call("_on_submit_pressed")
	assert_true(dialog.is_open(), "超长原因应保持打开")
	assert_true(submitted.is_empty(), "超长原因不应发出 submitted")
