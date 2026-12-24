extends GutTest


class FakeNetManager extends NetManager:
	var scripted_results: Array[bool] = []
	var probe_calls: int = 0
	var periodic_started: bool = false
	var latency_started: bool = false
	var delay_next_frames: int = 0

	func _ready() -> void:
		pass

	func _do_connect_attempt(keep_online_on_failure: bool = false) -> bool:
		var generation := _attempt_generation
		_connecting = true
		probe_calls += 1
		var wait_frames := delay_next_frames
		delay_next_frames = 0
		for _frame in range(wait_frames):
			await get_tree().process_frame
		if generation != _attempt_generation:
			return false
		_connecting = false
		var ok: bool = false
		if not scripted_results.is_empty():
			ok = scripted_results.pop_front()
		if ok:
			is_online = true
		else:
			_last_fail_reason = "scripted"
			if not keep_online_on_failure:
				_latency_ms = -1
				is_online = false
		return ok

	func _set_connect_state(state: ConnectState) -> void:
		connect_state = state

	func _start_periodic_retry() -> void:
		periodic_started = true

	func _start_latency_timer() -> void:
		latency_started = true


var net: FakeNetManager


func before_each() -> void:
	net = FakeNetManager.new()
	add_child_autofree(net)
	net._online_mode_enabled = true
	net.is_online = true
	net.connect_state = NetManager.ConnectState.ONLINE
	net._latency_ms = 123


func test_single_health_failure_keeps_online() -> void:
	net.scripted_results.assign([false])
	await net._on_latency_timer_timeout()
	assert_true(net.is_online, "单次健康检查失败不应立即判离线")
	assert_eq(net.connect_state, NetManager.ConnectState.ONLINE)
	assert_eq(net._health_fail_streak, 1)
	assert_eq(net._latency_ms, 123, "短暂失败期间保留上次成功延迟")
	assert_false(net.periodic_started, "未达到连续失败阈值时不应启动定期重试")


func test_three_consecutive_health_failures_mark_failed() -> void:
	net.scripted_results.assign([false, false, false])
	await net._on_latency_timer_timeout()
	await net._on_latency_timer_timeout()
	assert_true(net.is_online, "第二次失败仍不应立即判离线")
	assert_false(net.periodic_started)
	await net._on_latency_timer_timeout()
	assert_false(net.is_online)
	assert_eq(net.connect_state, NetManager.ConnectState.FAILED)
	assert_eq(net._latency_ms, -1)
	assert_true(net.periodic_started)


func test_success_resets_failure_streak() -> void:
	net.scripted_results.assign([false, true])
	await net._on_latency_timer_timeout()
	await net._on_latency_timer_timeout()
	assert_true(net.is_online)
	assert_eq(net._health_fail_streak, 0)
	assert_eq(net.connect_state, NetManager.ConnectState.ONLINE)


func test_manual_retry_is_not_blocked_by_connecting_flag() -> void:
	net.is_online = false
	net.connect_state = NetManager.ConnectState.FAILED
	net._connecting = true
	net.scripted_results.assign([true])
	var ok: bool = await net.retry_now()
	assert_true(ok)
	assert_eq(net.probe_calls, 1)
	assert_true(net.is_online)
	assert_eq(net.connect_state, NetManager.ConnectState.ONLINE)
	assert_true(net.latency_started)


func test_manual_retry_supersedes_inflight_probe_result() -> void:
	net.scripted_results.assign([true])
	net.delay_next_frames = 5
	net._on_latency_timer_timeout()
	await get_tree().process_frame
	assert_true(net._connecting, "确认旧探测仍在途")
	var ok: bool = await net.retry_now()
	assert_true(ok, "手动重试应立即发起新探测并成功")
	assert_eq(net.probe_calls, 2)
	assert_eq(net.connect_state, NetManager.ConnectState.ONLINE)
	for _frame in range(8):
		await get_tree().process_frame
	assert_true(net.is_online, "旧探测返回后不能覆盖手动重试的在线状态")
	assert_eq(net._health_fail_streak, 0)
