extends GutTest

## 客户端共享 HTTP 连接池（CSharp/HttpConnectionPool.cs + Core/NetworkPool.gd）测试。
## 用本机 TCPServer 充当极简 HTTP/1.1 keep-alive 服务端，覆盖：
##   - 成功 / 非 2xx / 超时 / 连接被拒绝 的 result_code 映射（与 HTTPRequest.Result 对齐）
##   - 连续两次请求真正复用同一条 TCP 连接（第二批「复用连接」的核心验收点）
##   - 并发请求都能完成
##   - NetManager._request 走连接池后仍返回原有 { ok, status, data, result_code, error } 信封
## 全程只连 127.0.0.1，不访问外网。

const NetPool := preload("res://Core/NetworkPool.gd")


class FakeNetManager extends NetManager:
	var started_urls: Array[String] = []
	var finished_events: Array = []

	func _ready() -> void:
		pass

	func _emit_request_started(url: String) -> void:
		started_urls.append(url)

	func _emit_request_finished(url: String, ok: bool) -> void:
		finished_events.append({"url": url, "ok": ok})


func _listen() -> Dictionary:
	for _attempt in range(32):
		var port := randi_range(20000, 60000)
		var server := TCPServer.new()
		if server.listen(port, "127.0.0.1") == OK:
			return {"server": server, "port": port}
	return {}


## 极简 HTTP/1.1 keep-alive 服务端：按顺序返回 responses 里的 [status_line, body]。
## stats["connections"] 记录实际 accept 了多少条 TCP 连接（复用生效时应小于请求数）。
func _serve(server: TCPServer, responses: Array, stats: Dictionary, timeout_ms: int = 5000) -> void:
	var start := Time.get_ticks_msec()
	var peers: Array = []
	var buffers: Array = []
	var served := 0
	while served < responses.size() and Time.get_ticks_msec() - start < timeout_ms:
		while server.is_connection_available():
			peers.append(server.take_connection())
			buffers.append("")
			stats["connections"] = int(stats.get("connections", 0)) + 1
		for i in range(peers.size()):
			var peer: StreamPeerTCP = peers[i]
			peer.poll()
			if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
				continue
			var avail := peer.get_available_bytes()
			if avail > 0:
				var chunk: Array = peer.get_data(avail)
				if int(chunk[0]) == OK:
					buffers[i] = str(buffers[i]) + (chunk[1] as PackedByteArray).get_string_from_utf8()
			while served < responses.size() and str(buffers[i]).contains("\r\n\r\n"):
				var text: String = buffers[i]
				var header_end := text.find("\r\n\r\n")
				buffers[i] = text.substr(header_end + 4)
				var spec: Array = responses[served]
				var status_line: String = str(spec[0])
				var body: String = str(spec[1]) if spec.size() > 1 else ""
				var body_bytes := body.to_utf8_buffer()
				var head := "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: keep-alive\r\n\r\n" % [
					status_line, body_bytes.size()]
				peer.put_data(head.to_utf8_buffer())
				peer.put_data(body_bytes)
				served += 1
		await get_tree().process_frame
	for peer in peers:
		if peer is StreamPeerTCP and (peer as StreamPeerTCP).get_status() == StreamPeerTCP.STATUS_CONNECTED:
			(peer as StreamPeerTCP).disconnect_from_host()


## 接受连接但永不回包，用来验证客户端单请求超时（state["stop"]=true 结束）。
func _hold_connection(server: TCPServer, state: Dictionary, timeout_ms: int = 5000) -> void:
	var start := Time.get_ticks_msec()
	var peer: StreamPeerTCP = null
	while peer == null and Time.get_ticks_msec() - start < timeout_ms:
		if server.is_connection_available():
			peer = server.take_connection()
			state["accepted"] = true
			break
		await get_tree().process_frame
	if peer == null:
		return
	while not bool(state.get("stop", false)) and Time.get_ticks_msec() - start < timeout_ms:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			break
		await get_tree().process_frame
	peer.disconnect_from_host()


func _wait_until(predicate: Callable, timeout_ms: int) -> void:
	var start := Time.get_ticks_msec()
	while not bool(predicate.call()):
		if Time.get_ticks_msec() - start >= timeout_ms:
			return
		await get_tree().process_frame


func _collect_request(url: String, out: Array) -> void:
	var result: Dictionary = await NetPool.request(
		"GET", url, PackedStringArray(), PackedByteArray(), 3.0)
	out.append(result)


func test_连接池可用() -> void:
	assert_true(NetPool.is_available(), "C# HttpConnectionPool 应能加载并挂到场景根下")


func test_成功请求返回状态码与响应体() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [["200 OK", "{\"ok\":true}"]], stats)
	var result: Dictionary = await NetPool.request(
		"GET", "http://127.0.0.1:%d/api/health" % port, PackedStringArray(), PackedByteArray(), 3.0)
	server.stop()
	assert_eq(int(result.get("result_code", -1)), HTTPRequest.RESULT_SUCCESS)
	assert_eq(int(result.get("status", 0)), 200)
	var body: PackedByteArray = result.get("body", PackedByteArray())
	assert_eq(body.get_string_from_utf8(), "{\"ok\":true}")


func test_非2xx响应保留状态码() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [["404 Not Found", "{\"error\":\"not_found\"}"]], stats)
	var result: Dictionary = await NetPool.request(
		"GET", "http://127.0.0.1:%d/api/missing" % port, PackedStringArray(), PackedByteArray(), 3.0)
	server.stop()
	assert_eq(int(result.get("result_code", -1)), HTTPRequest.RESULT_SUCCESS, "HTTP 非 2xx 仍是传输成功")
	assert_eq(int(result.get("status", 0)), 404)
	var body: PackedByteArray = result.get("body", PackedByteArray())
	assert_true(body.get_string_from_utf8().contains("not_found"))


func test_超时返回RESULT_TIMEOUT() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var state := {"accepted": false, "stop": false}
	_hold_connection(server, state)
	await _wait_until(func() -> bool: return bool(state.get("accepted", false)), 2000)
	var started := Time.get_ticks_msec()
	var result: Dictionary = await NetPool.request(
		"GET", "http://127.0.0.1:%d/slow" % port, PackedStringArray(), PackedByteArray(), 0.4)
	var elapsed := Time.get_ticks_msec() - started
	state["stop"] = true
	server.stop()
	assert_eq(int(result.get("result_code", -1)), HTTPRequest.RESULT_TIMEOUT)
	assert_eq(int(result.get("status", -1)), 0)
	assert_lt(elapsed, 3000, "超时后应很快返回，不能挂住")


func test_连接被拒绝返回RESULT_CANT_CONNECT() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	server.stop()
	var result: Dictionary = await NetPool.request(
		"GET", "http://127.0.0.1:%d/api/health" % port, PackedStringArray(), PackedByteArray(), 3.0)
	assert_eq(int(result.get("result_code", -1)), HTTPRequest.RESULT_CANT_CONNECT)
	assert_eq(int(result.get("status", -1)), 0)


func test_连续请求复用同一条连接() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [["200 OK", "{\"n\":1}"], ["200 OK", "{\"n\":2}"]], stats)
	var url := "http://127.0.0.1:%d/api/x" % port
	var first: Dictionary = await NetPool.request("GET", url, PackedStringArray(), PackedByteArray(), 3.0)
	var second: Dictionary = await NetPool.request("GET", url, PackedStringArray(), PackedByteArray(), 3.0)
	server.stop()
	assert_eq(int(first.get("status", 0)), 200)
	assert_eq(int(second.get("status", 0)), 200)
	assert_eq(int(stats.get("connections", 0)), 1, "两次请求应复用同一条 TCP 连接")


func test_并发请求都能完成() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [["200 OK", "{}"], ["200 OK", "{}"], ["200 OK", "{}"]], stats)
	var url := "http://127.0.0.1:%d/api/x" % port
	var results: Array = []
	for _i in range(3):
		_collect_request(url, results)
	await _wait_until(func() -> bool: return results.size() >= 3, 5000)
	server.stop()
	assert_eq(results.size(), 3, "并发请求都应完成")
	for entry in results:
		var result: Dictionary = entry
		assert_eq(int(result.get("result_code", -1)), HTTPRequest.RESULT_SUCCESS)
		assert_eq(int(result.get("status", 0)), 200)


func test_NetManager请求走池并保持返回信封() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [
		["200 OK", "{\"status\":\"ok\",\"version\":\"1\"}"],
		["404 Not Found", "{\"error\":\"nf\"}"],
	], stats)
	var net := FakeNetManager.new()
	add_child_autofree(net)
	var url := "http://127.0.0.1:%d/api/health" % port
	var first: Dictionary = await net._request("GET", url, null)
	var second: Dictionary = await net._request("GET", url, null)
	server.stop()
	assert_true(bool(first.get("ok", false)))
	assert_eq(int(first.get("status", 0)), 200)
	assert_eq(int(first.get("result_code", -1)), HTTPRequest.RESULT_SUCCESS)
	assert_eq(str(first.get("error", "x")), "")
	var data: Variant = first.get("data")
	assert_true(data is Dictionary, "响应体应解析为 JSON 字典")
	if data is Dictionary:
		assert_eq(str((data as Dictionary).get("status", "")), "ok")
	assert_false(bool(second.get("ok", true)), "404 应判为请求失败")
	assert_eq(int(second.get("status", 0)), 404)
	assert_eq(str(second.get("error", "")), "HTTP 404 (result=0)")
	assert_eq(int(stats.get("connections", 0)), 1, "NetManager 的两次请求应复用同一条连接")
	assert_eq(net.started_urls.size(), 2, "每次请求前应 emit online_request_started")
	assert_eq(net.started_urls[0], url)
	assert_eq(net.finished_events.size(), 2, "每次请求后应 emit online_request_finished")
	assert_eq(str((net.finished_events[0] as Dictionary).get("url", "")), url)
	assert_true(bool((net.finished_events[0] as Dictionary).get("ok", false)), "200 应 emit finished(true)")
	assert_false(bool((net.finished_events[1] as Dictionary).get("ok", true)), "404 应 emit finished(false)")


func test_NetManager无效JSON返回原有错误码() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [["200 OK", "not-json"]], stats)
	var net := FakeNetManager.new()
	add_child_autofree(net)
	var result: Dictionary = await net._request("GET", "http://127.0.0.1:%d/api/weird" % port, null)
	server.stop()
	assert_false(bool(result.get("ok", true)))
	assert_eq(str(result.get("error", "")), "invalid_json_response")
	assert_eq(int(result.get("status", 0)), 200)
	assert_eq(net.finished_events.size(), 1)
	assert_false(bool((net.finished_events[0] as Dictionary).get("ok", true)), "无效 JSON 应 emit finished(false)")


func test_读请求与写请求使用独立连接池() -> void:
	var listening := _listen()
	assert_false(listening.is_empty(), "应能监听本机随机端口")
	if listening.is_empty():
		return
	var server: TCPServer = listening["server"]
	var port: int = listening["port"]
	var stats := {}
	_serve(server, [
		["200 OK", "{\"n\":1}"],
		["200 OK", "{\"n\":2}"],
		["200 OK", "{\"n\":3}"],
		["200 OK", "{\"n\":4}"],
	], stats)
	var url := "http://127.0.0.1:%d/api/x" % port
	var get_first: Dictionary = await NetPool.request(
		"GET", url, PackedStringArray(), PackedByteArray(), 3.0)
	var post_first: Dictionary = await NetPool.request(
		"POST", url, PackedStringArray(), "{}".to_utf8_buffer(), 3.0)
	var get_second: Dictionary = await NetPool.request(
		"GET", url, PackedStringArray(), PackedByteArray(), 3.0)
	var post_second: Dictionary = await NetPool.request(
		"POST", url, PackedStringArray(), "{}".to_utf8_buffer(), 3.0)
	server.stop()
	assert_eq(int(get_first.get("status", 0)), 200)
	assert_eq(int(post_first.get("status", 0)), 200)
	assert_eq(int(get_second.get("status", 0)), 200)
	assert_eq(int(post_second.get("status", 0)), 200)
	assert_eq(int(stats.get("connections", 0)), 2, "读写连接池应各自复用一条连接且互不共享")
