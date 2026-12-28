# 客户端共享 HTTP 连接池（第二批网络优化，已实施）

> 状态：已实施并本机验证（2026-12-24）。第一批见 `thmix-backend/docs/deployment_plan.md` P1-9
> （watchdog 误重启治理、NAS 只读网络监测、`NetManager` 健康检查容错）。

## 背景

- 客户端到 `thmixce.org` 的链路：客户端 → Cloudflare 边缘 → NAS 上的 cloudflared（境外 LAX
  连接器）→ 家庭宽带 NAS；线上实测健康检查延迟约 1 秒量级，且存在间歇性连接失败。
- Godot 4.8 的 `HTTPRequest` 完成一次请求就会走 `_request_done()` → `cancel_request()` →
  `client->close()`，**不能跨请求 keep-alive**。旧实现每次健康检查（10 秒一次）/API 调用/封面
  加载都 `HTTPRequest.new()` 重新 DNS + TCP + TLS，高延迟链路上每次握手都是可观测的等待与失败面。
- 第一批降低了「单次抖动被放大成离线」的概率（连续 3 次失败才离线、30~120 秒退避、手动重试
  不被 `_connecting` 吞掉）；第二批解决重复握手本身。

## 结构

| 层 | 文件 | 职责 |
|---|---|---|
| C# 连接池 | `CSharp/HttpConnectionPool.cs` | `SocketsHttpHandler` + `HttpClient` 按 host 复用连接，优先 HTTP/2 多路复用；每请求独立超时 CTS；完成结果放 `ConcurrentDictionary` |
| GDScript 封装 | `Core/NetworkPool.gd` | 懒创建池节点挂到场景根；`await NetPool.request(...)` 轮询取结果；`is_available()==false` 时调用方回退 HTTPRequest |
| JSON API / 健康检查 | `Core/NetManager.gd` `_request()` | 所有 `/api/*` 与 `/api/health` 走连接池；`{ok,status,data,result_code,error}` 信封与 `EvtBus` 事件语义保持不变 |
| 更新清单 | `Core/VersionManager.gd` `check_for_updates()` | 走连接池；仍只允许 HTTPS，并拒绝自动重定向落到 http（校验 `final_url`） |
| 图片 | `UI/Components/HttpImageLoader.gd` | 6 并发上限、URL 去重、磁盘缓存、失败回退不变；请求改走连接池；无池时保留原 HTTPRequest 槽位兜底 |

**刻意不接入**（继续保持原 `HTTPRequest` 路径）：

- `NetManager._request_multipart()`：草稿上传最大 50MB MIDI + 20MB 人声 + 5MB 封面、超时 300 秒，
  低频大体积原始二进制，保留 `HTTPRequest.request_raw()`。
- `ResourceManager` 大文件下载：`HTTPRequest.download_file()` 的流式落盘、Range 断点续传与进度，
  不塞进按整包字节缓冲的共享池。

## 连接池参数与语义

- 读取/健康检查与带请求体的写请求使用两套独立 `HttpClient`/`SocketsHttpHandler` 连接池：
  大回放上传不会在 HTTP/2 同一连接上阻塞健康检查和小 API 请求，上传连接异常也不会污染读连接池。
- `MaxConnectionsPerServer = 8`（HTTP/1.1 回退时给 6 张图片 + API/健康检查留连接槽）；
  `EnableMultipleHttp2Connections = true`。
- `PooledConnectionIdleTimeout = 90s`，`PooledConnectionLifetime = 10min`，`ConnectTimeout = 15s`；
  开启 HTTP/2 keep-alive ping（`KeepAlivePingDelay = 15s`、`KeepAlivePingTimeout = 5s`、`Always`），
  及时淘汰链路抖动后留下的半死连接。
- `UseCookies = false`（与 `HTTPRequest` 一致，不改变鉴权语义）；`AutomaticDecompression = All`；
  自动重定向最多 6 次。
- 固定 `User-Agent: THMIX-CE/1.0`（Cloudflare BIC 会拦无 UA 请求，Error 1010）。
- `HttpClient.Timeout = Timeout.InfiniteTimeSpan`，**单请求超时一律用各自的
  `CancellationTokenSource.CancelAfter(timeoutMs)`**；取消只影响该请求，不影响共享池与其他请求。
- `result_code` 数值与 `HTTPRequest.Result` 对齐：`0` 成功 / `2` CANT_CONNECT /
  `3` CANT_RESOLVE / `4` CONNECTION_ERROR / `5` TLS_HANDSHAKE_ERROR / `6` NO_RESPONSE /
  `9` REQUEST_FAILED / `13` TIMEOUT。HTTP 非 2xx **仍是 `result_code = 0`**、`status` 为真实
  状态码，由上层（`_request` / `_evaluate_response` / 图片 200 判断）决定业务成败。
- 结果字典：`{ result_code, status, body: PackedByteArray, error, final_url, elapsed_ms }`。

## 线程模型（改 C# 必读）

- `send_request()/take_result()/cancel_request()` 只在 Godot 主线程调用；真正网络 IO 在线程池线程。
- 后台线程只写托管对象 `ConcurrentDictionary`，**不碰任何 Godot 对象、不 emit 信号、不 `CallDeferred`**
  （与 `ChartDb` / `MediaSessionControlCs` 踩过的坑一致）。
- GDScript 侧 `NetworkPool.request()` 每帧 `await get_tree().process_frame` 后 `take_result(id)`；
  任何成功返回路径至少让出一帧，避免同步失败（非法 URL 等）时调用方在 `await` 之后同步链式
  放行下一条请求导致递归。

## 不变式与坑

- `Core/NetworkPool.gd` 故意**不写 `class_name`**：调用方用
  `const NetPool := preload("res://Core/NetworkPool.gd")`，不依赖全局类缓存（本机 `--import`
  曾异常退出，GUT 冷启动也受影响）。
- 不用 `JSON.parse_string()` 解析可能无效的响应体：Godot 4.8 解析失败会向引擎错误通道 push
  `ERR_FAIL`（GUT 记为 Unexpected Errors，线上日志多一条无上下文 ENGINE ERROR）。`NetManager._request`
  改用 `JSON.new().parse()` 判错误码，`invalid_json_response` 语义不变。
- 不给 `HttpClient.Timeout` 设短值（默认 100 秒会掐断需要更长预算的请求）；用单请求 CTS。
- 不在共享池上盲目重试非幂等请求（POST 成绩/上传）；连接复用只依赖 `SocketsHttpHandler` 的安全语义。
- 不向池传 `Content-Length`（由 `ByteArrayContent` 计算）；GET 无 body 时 `Content-Type: application/json`
  会被忽略（没有 Content 可挂）；POST/PUT/PATCH 即使空 body 也建 `ByteArrayContent` 以保留 Content-Type。
- 大 body 流式下载 / multipart 上传继续走 `HTTPRequest`，不要为了统一塞进字节缓冲池。

## 验证

- `tests/integration/core/test_network_pool.gd`（10 用例 / 57 断言）：本机 `TCPServer` 极简 HTTP/1.1
  keep-alive 服务端，验证成功 / 404 / 0.4 秒超时 / 连接被拒绝的结果码映射，两次连续请求
  `connections == 1`（真实复用），读写连接池隔离（GET/POST 各复用一条连接且共两条），3 并发完成，
  `NetManager._request` 信封与 404/无效 JSON 错误码，
  `NetManager` 两次请求复用同一条连接，以及 `online_request_started/finished` 事件顺序与 ok 标志。
- 第一批回归 `tests/integration/core/test_net_manager_health.gd`（5 用例）。
- 引擎启动自检 `--remote-debug local:// --quit-after 300`：无 `SCRIPT ERROR` / 改动文件的
  `GDScript::reload` 警告；实测启动健康检查 `Connection ok (latency=1088ms)`、更新清单获取成功
  （均经连接池，真实 `https://thmixce.org`）。
- 本机回环 `TCPServer` 验证的是 HTTP/1.1 连接复用；连接池默认请求 HTTP/2（服务器不支持时自动
  降级 HTTP/1.1），HTTP/2 多路复用需在真实 Cloudflare 链路上由线上行为验证。
