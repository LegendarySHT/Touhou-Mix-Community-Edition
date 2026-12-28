## 客户端共享 HTTP 连接池的 GDScript 封装（底层是 CSharp/HttpConnectionPool.cs）。
##
## 为什么需要它：Godot 4.8 的 HTTPRequest 每次请求完成都会 cancel_request() → close()，
## 不能跨请求 keep-alive；客户端每次健康检查 / API 调用 / 封面加载都要重做 DNS + TCP + TLS，
## 在「客户端 → Cloudflare 边缘 → NAS 隧道」这类高延迟链路上代价被逐次放大。
## 这里用 C# 的 SocketsHttpHandler + HttpClient 维护按 host 复用的连接池（优先 HTTP/2 多路复用）。
##
## 使用约定：
##   - 没有 class_name，调用方用 `const NetPool := preload("res://Core/NetworkPool.gd")` 访问，
##     不依赖全局类缓存；池节点首次需要时才创建并挂在场景根下常驻。
##   - C# 侧不 emit 信号（运行时 load().new() 创建的 C# 节点 [Signal] 不可靠），
##     本封装用 `await get_tree().process_frame` 轮询取结果，调用方仍按普通异步函数 await。
##   - C# 脚本/连接池不可用时 is_available() 返回 false，调用方回退到 HTTPRequest。
##   - 大文件流式下载（ResourceManager 的 download_file / Range 断点续传）与 multipart 草稿上传
##     不走这里：它们依赖 HTTPRequest 的流式落盘/原生二进制 body，且不是高频请求。
extends RefCounted

const POOL_SCRIPT_PATH := "res://CSharp/HttpConnectionPool.cs"

static var _pool: Node = null
static var _unavailable: bool = false

## 当前环境是否可用共享连接池（首次调用会尝试创建 C# 池节点）。
static func is_available() -> bool:
	return _get_pool() != null

## 通过共享连接池发起一次请求并等待完成。
##   method       "GET" / "POST" / "PUT" / "PATCH" / "DELETE" ...
##   headers      "Name: value" 形式的请求头数组（可空）
##   body         已编码的请求体字节（可空；JSON 由调用方自行 stringify 后转 UTF-8）
##   timeout_sec  本次请求的超时秒数（<= 0 时由 C# 侧按 10 秒处理）
##   on_progress  可选上传进度回调：参数为 0..1 的 float，变化与完成时触发
##   on_download_progress  可选下载进度回调：参数为 0..1 的 float，变化与完成时触发
##   expected_download_bytes  已知的预期响应体字节数，供服务端未返回 Content-Length 时估算进度
## 返回原始结果字典（主线程）：
##   { result_code: int, status: int, body: PackedByteArray, error: String,
##     final_url: String, elapsed_ms: int }
## result_code 数值与 Godot HTTPRequest.Result 一致；HTTP 非 2xx 仍是 result_code = 0。
static func request(method: String, url: String, headers: PackedStringArray = PackedStringArray(),
		body: PackedByteArray = PackedByteArray(), timeout_sec: float = 10.0,
		on_progress: Callable = Callable(), on_download_progress: Callable = Callable(),
		expected_download_bytes: int = 0) -> Dictionary:
	var tree := _get_tree()
	var pool := _get_pool()
	if tree == null or pool == null:
		return _error_result("pool_unavailable")
	var timeout_ms := int(maxf(timeout_sec, 0.05) * 1000.0)
	var request_id := int(pool.call("send_request", method, url, headers, body, timeout_ms,
		maxi(expected_download_bytes, 0)))
	if request_id <= 0:
		return _error_result("pool_rejected")
	var first_poll := true
	var last_progress := -1.0
	var last_download_progress := -1.0
	var progress_tracking := on_progress.is_valid()
	var download_tracking := on_download_progress.is_valid()
	while is_instance_valid(pool):
		var result: Variant = pool.call("take_result", request_id)
		if result is Dictionary:
			if first_poll:
				# 保证任何请求都至少让出一帧：同步失败（如非法 URL）返回时，
				# 调用方在 await 之后同步链式发下一条（图片加载放行队列）不会层层递归
				await tree.process_frame
			if progress_tracking and last_progress < 1.0:
				on_progress.call(1.0)
			if download_tracking and last_download_progress < 1.0:
				on_download_progress.call(1.0)
			return result
		if progress_tracking:
			var progress := float(pool.call("get_upload_progress", request_id))
			if progress >= 0.0 and not is_equal_approx(progress, last_progress):
				last_progress = progress
				on_progress.call(progress)
		if download_tracking:
			var download_progress := float(pool.call("get_download_progress", request_id))
			if download_progress >= 0.0 and not is_equal_approx(download_progress, last_download_progress):
				last_download_progress = download_progress
				on_download_progress.call(download_progress)
		first_poll = false
		await tree.process_frame
	return _error_result("pool_freed")

## 取消一个尚未完成的请求（丢弃结果时调用）。请求号已取走结果则无事发生。
static func cancel(request_id: int) -> void:
	if _pool != null and is_instance_valid(_pool):
		_pool.call("cancel_request", request_id)

static func _error_result(message: String) -> Dictionary:
	return {
		"result_code": HTTPRequest.RESULT_REQUEST_FAILED,
		"status": 0,
		"body": PackedByteArray(),
		"error": message,
		"final_url": "",
		"elapsed_ms": 0,
	}

static func _get_tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree

static func _get_pool() -> Node:
	if _pool != null and is_instance_valid(_pool):
		return _pool
	if _unavailable:
		return null
	var tree := _get_tree()
	if tree == null or tree.root == null:
		return null
	if not ResourceLoader.exists(POOL_SCRIPT_PATH):
		_unavailable = true
		return null
	var script_res: Variant = load(POOL_SCRIPT_PATH)
	if script_res == null:
		_unavailable = true
		return null
	var node := Node.new()
	node.name = "HttpConnectionPool"
	node.set_script(script_res)
	tree.root.add_child(node)
	if not node.has_method("send_request") or not node.has_method("take_result"):
		# C# 程序集未编译/脚本加载失败：节点没有导出方法，销毁后走 HTTPRequest 兜底
		node.queue_free()
		_unavailable = true
		return null
	_pool = node
	return _pool
