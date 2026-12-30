#nullable enable

using Godot;
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Threading;
using System.Threading.Tasks;
using HttpClient = System.Net.Http.HttpClient;

/// <summary>
/// 客户端共享 HTTP 连接池（不是 autoload：由 Core/NetworkPool.gd 首次需要时懒创建，
/// 挂在场景根节点下常驻，直到退出）。
///
/// 【为什么需要它】
///   Godot 4.8 的 HTTPRequest 在每次请求完成时都会 cancel_request() → client->close()，
///   无法跨请求 keep-alive：每次健康检查 / API 调用 / 封面加载都要重做 DNS + TCP + TLS。
///   这里用 .NET 的 SocketsHttpHandler + HttpClient 维护按 host 复用的连接池，并优先
///   HTTP/2（单条 TCP/TLS 连接可多路复用多个并发请求），避免重复握手和队头阻塞。
///
/// 【线程模型】
///   send_request()/take_result()/cancel_request() 只在 Godot 主线程调用。
///   真正的网络 IO 在线程池线程执行，完成后只写托管对象（ConcurrentDictionary），
///   不碰任何 Godot 对象、不 emit 信号；GDScript 侧每帧轮询 take_result() 取结果。
///
/// 【语义对齐】
///   result_code 沿用 Godot HTTPRequest.Result 的数值（0 成功 / 2 连不上 / 3 解析失败 /
///   4 连接中断 / 5 TLS / 6 无响应 / 9 请求失败 / 13 超时），HTTP 非 2xx 仍算传输成功
///   （result_code = 0，status = 真实状态码），由上层业务判断是否 ok。
///
/// 【连接隔离与保活】
///   读取/健康检查与带请求体的写请求分别使用独立的 HttpClient/连接池：大回放上传不会在
///   HTTP/2 同一 TCP 连接上阻塞健康检查与小 API 请求，上传连接异常也不会污染读连接池。
///   同时开启 HTTP/2 keep-alive ping，及时发现并淘汰半死连接。
/// </summary>
public partial class HttpConnectionPool : Node
{
	private const int ResultSuccess = 0;
	private const int ResultCantConnect = 2;
	private const int ResultCantResolve = 3;
	private const int ResultConnectionError = 4;
	private const int ResultTlsHandshakeError = 5;
	private const int ResultNoResponse = 6;
	private const int ResultRequestFailed = 9;
	private const int ResultTimeout = 13;

	private const int DefaultTimeoutMs = 10000;
	// 6 张图片并发时仍给 API/健康检查留出连接槽（HTTP/1.1 兜底时按连接数计）
	private const int MaxConnectionsPerServer = 8;
	// 固定 UA：Cloudflare Browser Integrity Check 会拦截无 UA 的请求（Error 1010）
	private const string UserAgentValue = "THMIX-CE/1.0";

	private sealed class RequestState
	{
		public readonly CancellationTokenSource Cts = new();
		public volatile bool CancelledByUser;
	}

	private readonly struct PoolResult
	{
		public readonly int ResultCode;
		public readonly int Status;
		public readonly byte[] Body;
		public readonly string Error;
		public readonly string FinalUrl;
		public readonly int ElapsedMs;

		public PoolResult(int resultCode, int status, byte[] body, string error, string finalUrl, int elapsedMs)
		{
			ResultCode = resultCode;
			Status = status;
			Body = body;
			Error = error;
			FinalUrl = finalUrl;
			ElapsedMs = elapsedMs;
		}
	}

	private sealed class UploadProgress
	{
		public long Sent;
		public readonly long Total;

		public UploadProgress(long total)
		{
			Total = total;
		}
	}

	private sealed class DownloadProgress
	{
		public long Received;
		public long Total;

		public DownloadProgress(long total)
		{
			Total = total;
		}
	}

	/// <summary>
	/// 按块写出请求体并原子累计已发送字节，供主线程轮询上传进度。
	/// 只操作托管内存与流，不触碰任何 Godot 对象。
	/// </summary>
	private sealed class ProgressHttpContent : HttpContent
	{
		private const int ChunkSize = 32 * 1024;
		private readonly byte[] _payload;
		private readonly UploadProgress _progress;

		public ProgressHttpContent(byte[] payload, UploadProgress progress)
		{
			_payload = payload;
			_progress = progress;
		}

		protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context)
		{
			return WriteChunksAsync(stream, CancellationToken.None);
		}

		protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context,
			CancellationToken cancellationToken)
		{
			return WriteChunksAsync(stream, cancellationToken);
		}

		protected override bool TryComputeLength(out long length)
		{
			length = _payload.Length;
			return true;
		}

		private async Task WriteChunksAsync(Stream stream, CancellationToken cancellationToken)
		{
			int offset = 0;
			while (offset < _payload.Length)
			{
				int count = Math.Min(ChunkSize, _payload.Length - offset);
				await stream.WriteAsync(_payload.AsMemory(offset, count), cancellationToken).ConfigureAwait(false);
				Interlocked.Add(ref _progress.Sent, count);
				offset += count;
			}
		}
	}

	private readonly object _clientLock = new();
	private readonly ConcurrentDictionary<int, RequestState> _pending = new();
	private readonly ConcurrentDictionary<int, PoolResult> _completed = new();
	private readonly ConcurrentDictionary<int, UploadProgress> _uploads = new();
	private readonly ConcurrentDictionary<int, DownloadProgress> _downloads = new();
	private HttpClient? _client;
	private HttpClient? _uploadClient;
	private int _nextId;
	private volatile bool _shutdown;

	/// <summary>
	/// 发起一次请求并立即返回请求号（&gt; 0）。结果由 take_result() 轮询取走。
	/// headers 为 GDScript 风格的 "Name: value" 数组；body 为空字节数组表示无请求体。
	/// timeoutMs &lt;= 0 时使用默认 10 秒；超时只取消本次请求，不影响共享连接池。
	/// </summary>
	public int send_request(string method, string url, string[]? headers, byte[]? body, int timeoutMs,
		long expectedDownloadBytes = 0)
	{
		int id = Interlocked.Increment(ref _nextId);
		long startedAt = System.Environment.TickCount64;
		byte[] payload = body ?? Array.Empty<byte>();
		string verb = string.IsNullOrWhiteSpace(method) ? "GET" : method.Trim().ToUpperInvariant();
		if (timeoutMs <= 0)
		{
			timeoutMs = DefaultTimeoutMs;
		}

		if (_shutdown)
		{
			_completed[id] = new PoolResult(ResultRequestFailed, 0, Array.Empty<byte>(), "pool_shutdown", "", 0);
			return id;
		}
		if (!Uri.TryCreate(url, UriKind.Absolute, out Uri? uri)
			|| (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
		{
			ThreadSafeLog.PrintErr($"[HttpConnectionPool] 非法 URL: {verb} {url}");
			_completed[id] = new PoolResult(ResultRequestFailed, 0, Array.Empty<byte>(), "invalid_url: " + url, "", 0);
			return id;
		}

		var progress = new UploadProgress(payload.Length);
		HttpRequestMessage request;
		try
		{
			request = BuildRequest(verb, uri, headers, payload, progress);
		}
		catch (Exception ex)
		{
			ThreadSafeLog.PrintErr($"[HttpConnectionPool] 构建请求失败: {verb} {url}: {ex.Message}");
			_completed[id] = new PoolResult(ResultRequestFailed, 0, Array.Empty<byte>(),
				"build_request: " + ex.Message, "", 0);
			return id;
		}

		bool useUploadClient = request.Content != null;
		HttpClient? client = EnsureClient(useUploadClient);
		if (client == null)
		{
			ThreadSafeLog.PrintErr($"[HttpConnectionPool] 连接池不可用（已关闭）: {verb} {url}");
			request.Dispose();
			_completed[id] = new PoolResult(ResultRequestFailed, 0, Array.Empty<byte>(), "pool_unavailable", "", 0);
			return id;
		}

		var state = new RequestState();
		state.Cts.CancelAfter(timeoutMs);
		_pending[id] = state;
		if (request.Content != null)
		{
			_uploads[id] = progress;
		}
		var downloadProgress = new DownloadProgress(expectedDownloadBytes > 0 ? expectedDownloadBytes : 0);
		_downloads[id] = downloadProgress;
		_ = RunAsync(client, id, request, state, startedAt, downloadProgress);
		return id;
	}

	/// <summary>
	/// 读取指定请求的请求体发送进度（0..1）；没有请求体或请求已结束返回 -1。
	/// 只在 Godot 主线程调用；进度值由后台线程原子写入。
	/// </summary>
	public double get_upload_progress(int id)
	{
		if (!_uploads.TryGetValue(id, out UploadProgress? progress))
		{
			return -1.0;
		}
		if (progress.Total <= 0)
		{
			return 1.0;
		}
		long sent = Interlocked.Read(ref progress.Sent);
		double ratio = (double)sent / progress.Total;
		return Math.Clamp(ratio, 0.0, 1.0);
	}

	/// <summary>
	/// 读取指定请求的响应体下载进度（0..1）；请求已结束或总长度未知返回 -1。
	/// 只在 Godot 主线程调用；进度值由后台线程原子写入。
	/// </summary>
	public double get_download_progress(int id)
	{
		if (!_downloads.TryGetValue(id, out DownloadProgress? progress))
		{
			return -1.0;
		}
		long total = Interlocked.Read(ref progress.Total);
		if (total <= 0)
		{
			return -1.0;
		}
		long received = Interlocked.Read(ref progress.Received);
		double ratio = (double)received / total;
		return Math.Clamp(ratio, 0.0, 1.0);
	}

	/// <summary>
	/// 取走指定请求的完成结果；尚未完成返回 null（GDScript 里为 null）。
	/// 返回字典：result_code / status / body / error / final_url / elapsed_ms。
	/// </summary>
	public Variant take_result(int id)
	{
		if (!_completed.TryRemove(id, out PoolResult result))
		{
			return default;
		}
		var dict = new Godot.Collections.Dictionary
		{
			{ "result_code", result.ResultCode },
			{ "status", result.Status },
			{ "body", result.Body },
			{ "error", result.Error },
			{ "final_url", result.FinalUrl },
			{ "elapsed_ms", result.ElapsedMs },
		};
		return dict;
	}

	/// <summary>取消一个尚未完成的请求（请求方已经不再关心结果时调用）。</summary>
	public void cancel_request(int id)
	{
		if (_completed.TryRemove(id, out _))
		{
			return;
		}
		if (_pending.TryRemove(id, out RequestState? state))
		{
			state.CancelledByUser = true;
			try
			{
				state.Cts.Cancel();
			}
			catch (ObjectDisposedException)
			{
				// 请求结束时会释放 CTS，取消请求时的释放竞态无需处理
			}
		}
	}

	public override void _ExitTree()
	{
		_shutdown = true;
		foreach (var pair in _pending)
		{
			if (_pending.TryRemove(pair.Key, out RequestState? state))
			{
				state.CancelledByUser = true;
				try
				{
					state.Cts.Cancel();
				}
				catch (ObjectDisposedException)
				{
					// 请求结束时会释放 CTS，退出清理时的释放竞态无需处理
				}
			}
		}
		_completed.Clear();
		_downloads.Clear();
		lock (_clientLock)
		{
			_client?.Dispose();
			_client = null;
			_uploadClient?.Dispose();
			_uploadClient = null;
		}
	}

	private HttpClient? EnsureClient(bool upload)
	{
		HttpClient? existing = upload ? _uploadClient : _client;
		if (existing != null)
		{
			return existing;
		}
		lock (_clientLock)
		{
			existing = upload ? _uploadClient : _client;
			if (existing != null)
			{
				return existing;
			}
			if (_shutdown)
			{
				return null;
			}
			var handler = new SocketsHttpHandler
			{
				MaxConnectionsPerServer = MaxConnectionsPerServer,
				EnableMultipleHttp2Connections = true,
				AutomaticDecompression = DecompressionMethods.All,
				AllowAutoRedirect = true,
				MaxAutomaticRedirections = 6,
				// 不共享 cookie：Godot HTTPRequest 也不跨请求保留 cookie，避免改变鉴权语义
				UseCookies = false,
				PooledConnectionIdleTimeout = TimeSpan.FromSeconds(90),
				PooledConnectionLifetime = TimeSpan.FromMinutes(10),
				ConnectTimeout = TimeSpan.FromSeconds(15),
				// 主动发送 HTTP/2 PING，及时淘汰链路抖动后留下的半死连接
				KeepAlivePingDelay = TimeSpan.FromSeconds(15),
				KeepAlivePingTimeout = TimeSpan.FromSeconds(5),
				KeepAlivePingPolicy = HttpKeepAlivePingPolicy.Always,
			};
			var client = new HttpClient(handler, disposeHandler: true)
			{
				// 单请求超时由每个请求自己的 CancellationTokenSource 控制，
				// 不能把 HttpClient.Timeout 设成短值（大请求需要更长的单次预算）
				Timeout = Timeout.InfiniteTimeSpan,
				DefaultRequestVersion = HttpVersion.Version20,
				DefaultVersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
			};
			client.DefaultRequestHeaders.UserAgent.ParseAdd(UserAgentValue);
			if (upload)
			{
				_uploadClient = client;
				return _uploadClient;
			}
			_client = client;
			return _client;
		}
	}

	private static HttpRequestMessage BuildRequest(string verb, Uri uri, string[]? headers, byte[] payload,
		UploadProgress progress)
	{
		var request = new HttpRequestMessage(new HttpMethod(verb), uri);
		bool methodHasBody = verb == "POST" || verb == "PUT" || verb == "PATCH";
		HttpContent? content = null;
		if (payload.Length > 0 || methodHasBody)
		{
			content = new ProgressHttpContent(payload, progress);
			request.Content = content;
		}
		if (headers == null)
		{
			return request;
		}
		foreach (string line in headers)
		{
			if (string.IsNullOrEmpty(line))
			{
				continue;
			}
			int colon = line.IndexOf(':');
			if (colon <= 0)
			{
				continue;
			}
			string name = line.Substring(0, colon).Trim();
			string value = line.Substring(colon + 1).Trim();
			if (name.Length == 0)
			{
				continue;
			}
			// Content-Length 由 HttpClient 按实际 payload 计算，手填的值可能不一致
			if (string.Equals(name, "Content-Length", StringComparison.OrdinalIgnoreCase))
			{
				continue;
			}
			if (request.Headers.TryAddWithoutValidation(name, value))
			{
				continue;
			}
			if (content != null && content.Headers.TryAddWithoutValidation(name, value))
			{
				continue;
			}
			// 例如 GET 无请求体时附带的 Content-Type：没有内容可挂，忽略即可
		}
		return request;
	}

	private async Task RunAsync(HttpClient client, int id, HttpRequestMessage request, RequestState state,
		long startedAt, DownloadProgress downloadProgress)
	{
		const int readChunkSize = 32 * 1024;
		int resultCode = ResultRequestFailed;
		int status = 0;
		byte[] body = Array.Empty<byte>();
		string error = "";
		string finalUrl = "";
		try
		{
			using (request)
			{
				using HttpResponseMessage response = await client
					.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, state.Cts.Token)
					.ConfigureAwait(false);
				status = (int)response.StatusCode;
				if (response.Content != null)
				{
					long contentLength = response.Content.Headers.ContentLength ?? 0;
					if (contentLength > 0)
					{
						Interlocked.Exchange(ref downloadProgress.Total, contentLength);
					}
					await using Stream stream = await response.Content
						.ReadAsStreamAsync(state.Cts.Token).ConfigureAwait(false);
					using var bufferStream = new MemoryStream();
					byte[] buffer = new byte[readChunkSize];
					while (true)
					{
						int read = await stream.ReadAsync(buffer.AsMemory(0, readChunkSize), state.Cts.Token)
							.ConfigureAwait(false);
						if (read <= 0)
						{
							break;
						}
						bufferStream.Write(buffer, 0, read);
						Interlocked.Add(ref downloadProgress.Received, read);
					}
					body = bufferStream.ToArray();
				}
				finalUrl = response.RequestMessage?.RequestUri?.ToString() ?? "";
				resultCode = ResultSuccess;
			}
		}
		catch (OperationCanceledException ex)
		{
			if (state.CancelledByUser)
			{
				resultCode = ResultRequestFailed;
				error = "cancelled";
			}
			else
			{
				resultCode = ResultTimeout;
				error = "timeout";
				ThreadSafeLog.PrintErr($"[HttpConnectionPool] 请求超时: id={id} {request.Method} {request.RequestUri}: {ex.Message}");
			}
		}
		catch (HttpRequestException ex)
		{
			(resultCode, error) = MapHttpRequestException(ex);
			ThreadSafeLog.PrintErr($"[HttpConnectionPool] HTTP 请求失败: id={id} {request.Method} {request.RequestUri} result_code={resultCode} error={error}: {ex.Message}");
		}
		catch (Exception ex)
		{
			resultCode = ResultRequestFailed;
			error = ex.GetType().Name + ": " + ex.Message;
			ThreadSafeLog.PrintErr($"[HttpConnectionPool] 请求异常: id={id} {request.Method} {request.RequestUri}: {ex.GetType().Name}: {ex.Message}");
		}
		finally
		{
			_pending.TryRemove(id, out _);
			_uploads.TryRemove(id, out _);
			_downloads.TryRemove(id, out _);
			state.Cts.Dispose();
			if (!state.CancelledByUser && !_shutdown)
			{
				long elapsed = System.Environment.TickCount64 - startedAt;
				int elapsedMs = (int)Math.Min(int.MaxValue, Math.Max(0, elapsed));
				_completed[id] = new PoolResult(resultCode, status, body, error, finalUrl, elapsedMs);
			}
		}
	}

	private static (int Code, string Error) MapHttpRequestException(HttpRequestException ex)
	{
		// 先看内层异常：不同平台（Windows / Android）的 HttpRequestError 归类可能不同，
		// 但 SocketException / AuthenticationException 的类型是稳定的
		for (Exception? inner = ex.InnerException; inner != null; inner = inner.InnerException)
		{
			if (inner is AuthenticationException)
			{
				return (ResultTlsHandshakeError, "tls: " + inner.Message);
			}
			if (inner is SocketException socketError)
			{
				switch (socketError.SocketErrorCode)
				{
					case SocketError.HostNotFound:
					case SocketError.TryAgain:
					case SocketError.NoData:
						return (ResultCantResolve, "dns: " + socketError.Message);
					case SocketError.ConnectionRefused:
					case SocketError.NetworkUnreachable:
					case SocketError.HostUnreachable:
					case SocketError.AddressNotAvailable:
						return (ResultCantConnect, "connect: " + socketError.Message);
					default:
						return (ResultConnectionError,
							"socket(" + socketError.SocketErrorCode + "): " + socketError.Message);
				}
			}
			if (inner is IOException)
			{
				return (ResultConnectionError, "io: " + inner.Message);
			}
		}

		switch (ex.HttpRequestError)
		{
			case HttpRequestError.NameResolutionError:
				return (ResultCantResolve, "dns: " + ex.Message);
			case HttpRequestError.ConnectionError:
				return (ResultCantConnect, "connect: " + ex.Message);
			case HttpRequestError.SecureConnectionError:
				return (ResultTlsHandshakeError, "tls: " + ex.Message);
			case HttpRequestError.HttpProtocolError:
			case HttpRequestError.VersionNegotiationError:
			case HttpRequestError.InvalidResponse:
			case HttpRequestError.ResponseEnded:
				return (ResultConnectionError, ex.HttpRequestError + ": " + ex.Message);
			default:
				return (ResultRequestFailed, ex.Message);
		}
	}
}
