extends "res://tests/helpers/base_test.gd"

## PlayView 的预卷时钟。
##
## 上游已把渲染与判定合并为统一游玩钟；预卷必须保留本地负时间，
## 不能改用尚未起播、会被钳到 0 的音频位置。

var view: PlayView


func before_each() -> void:
	view = PlayView.new()
	autofree(view)


func after_each() -> void:
	view = null


func test_预卷本地负时钟不被音频位置钳零() -> void:
	view._set_game_clock_direct(-300.0)
	assert_near(view._game_clock_ms, -300.0, "预卷统一游玩钟必须保留负号")
