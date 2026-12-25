extends "res://tests/helpers/base_test.gd"

## FlowArea 时间参数语义。
##
## 统一游玩钟在预卷期间本身就是负值；判定入口不能用 < 0 判断“未传入”。

var flow_area: FlowArea


func before_each() -> void:
	flow_area = FlowArea.new()
	autofree(flow_area)


func after_each() -> void:
	flow_area = null


func test_负时间原样写入统一游玩钟() -> void:
	flow_area.set_current_time(-300.0)
	assert_near(flow_area._game_clock_ms, -300.0, "统一游玩钟应保留预卷负值")
	assert_near(flow_area._get_realtime_position_ms(), -300.0, "判定入口应读取同一负值")


func test_显式负判定时间不会被当成缺省值() -> void:
	flow_area.set_current_time(50.0)
	assert_near(
		flow_area._resolve_judge_time_ms(-180.0),
		-180.0,
		"显式传入的预卷时间必须原样保留"
	)


func test_未传判定时间时才回退到本帧判定钟() -> void:
	flow_area.set_current_time(-300.0)
	assert_near(flow_area._resolve_judge_time_ms(), -300.0)
