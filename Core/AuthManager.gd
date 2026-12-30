extends Node
class_name AuthManager

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "AuthManager"
const SERVICE_DEPS := ["NetManager"]

const OnlineCache := preload("res://Core/OnlineContentCache.gd")

## 认证管理器：登录态、token 持久化、带认证的请求
## 通过 Main.gd 手动 add_child，使用 ServiceHub.auth 访问

static var instance: AuthManager = null

## Token 文件路径（固定引导目录，账号级数据，不随存储根迁移）
static func get_token_file() -> String:
	return PathHelper.ensure_pinned_file("auth.json")

## 当前用户数据（null 表示未登录）
## 结构：{ "username": "...", "access_token": "...", "refresh_token": "...",
##         "expires_at": int, "refresh_expires_at": int, "role": "..." }
var current_user: Variant = null

## 是否已登录
var is_logged_in: bool:
	get:
		return current_user != null and not current_user.get("access_token", "").is_empty()

## 本次启动是否曾处于登录态（用于区分「从未登录/已主动登出」与「登录后异常掉线」）
## 匿名上传成绩时，仅从未登录或主动登出走匿名；曾登录但会话异常丢失则提示重新登录
var ever_authenticated: bool = false

## 是否正在执行 refresh（防止重复续期）
var _is_refreshing: bool = false

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
		return
	add_to_group("singleton")
	_load_session()
	GLogger.info("初始化完成, logged_in=%s" % is_logged_in, "AuthManager")

## 从本地加载已保存的会话
func _load_session() -> void:
	var data = ServiceHub.config.load_json_file(get_token_file())
	if data.is_empty():
		return
	var expires_at = data.get("expires_at", 0)
	var refresh_expires_at = data.get("refresh_expires_at", 0)
	var now = Time.get_unix_time_from_system()
	if expires_at > 0 and now > expires_at:
		# access token 过期，检查 refresh token 是否有效
		if refresh_expires_at > 0 and now < refresh_expires_at:
			# refresh token 仍有效，暂存 current_user 供 _try_refresh 使用，异步续期
			current_user = data
			ever_authenticated = true
			_try_refresh()  # 不 await（_ready 中不能阻塞）
			return
		else:
			_clear_session()
			return
	current_user = data
	ever_authenticated = true
	EvtBus.auth_changed.emit(current_user)

## 保存会话到本地
func _save_session(data: Dictionary) -> void:
	current_user = data
	ever_authenticated = true
	ServiceHub.config.save_json_file(get_token_file(), data, true)
	EvtBus.auth_changed.emit(current_user)

## 清除本地会话
func _clear_session() -> void:
	current_user = null
	if FileAccess.file_exists(get_token_file()):
		DirAccess.remove_absolute(get_token_file())
	EvtBus.auth_changed.emit(null)

## 尝试用 refresh token 续期 access token
## timeout 为本次 refresh 请求超时（秒），<=0 使用普通请求默认值
## 返回 true 表示续期成功。内置重入保护：并发调用会等待首次完成。
func _try_refresh(timeout: float = 0.0) -> bool:
	if _is_refreshing:
		# 已有 refresh 进行中，等待完成
		while _is_refreshing:
			await get_tree().process_frame
			if not is_instance_valid(self):
				return false
		return is_logged_in
	_is_refreshing = true
	var refresh_token := ""
	if current_user != null:
		refresh_token = current_user.get("refresh_token", "")
	if refresh_token.is_empty():
		GLogger.warning("刷新令牌为空，清除会话", "AuthManager")
		_is_refreshing = false
		_clear_session()
		return false
	var result = await ServiceHub.net._request(
		"POST",
		"%s/api/auth/refresh" % ServiceHub.net.server_url,
		{ "refreshToken": refresh_token }, PackedStringArray(), "", timeout
	)
	if not result.ok or result.data == null or not result.data is Dictionary:
		_is_refreshing = false
		# 网络/服务端临时故障（status==0 或 5xx）保留本地会话，待网络恢复后由后续请求重试续期；
		# 仅当服务端明确拒绝凭证（401/400，如 refresh token 失效）时才清除会话，避免误登出
		var status := int(result.get("status", 0))
		if status == 401 or status == 400:
			GLogger.warning("刷新令牌被服务端拒绝，清除会话: status=%d error=%s" % [status, str(result.get("error", ""))], "AuthManager")
			_clear_session()
		else:
			GLogger.warning("刷新令牌请求失败，保留本地会话: status=%d error=%s" % [status, str(result.get("error", ""))], "AuthManager")
		return false
	var data: Dictionary = result.data
	var session := {
		"username": data.get("username", current_user.get("username", "")),
		"access_token": data.get("accessToken", ""),
		"refresh_token": data.get("refreshToken", ""),
		"expires_at": data.get("expiresAt", 0),
		"refresh_expires_at": data.get("refreshExpiresAt", 0),
		"role": data.get("role", "user")
	}
	_save_session(session)
	_is_refreshing = false
	GLogger.info("令牌已刷新: %s" % session.username, "AuthManager")
	return true

## 确保当前 access token 有效，过期则自动续期
## 供 ScoreManager / authed_request 在发请求前调用；timeout 透传给 refresh 请求
func ensure_valid_token(timeout: float = 0.0) -> bool:
	if not is_logged_in:
		return false
	var now = Time.get_unix_time_from_system()
	var expires_at = current_user.get("expires_at", 0)
	# access token 仍有效（留 10 秒缓冲避免请求途中过期）
	if expires_at == 0 or now < expires_at - 10:
		return true
	# access token 过期或即将过期，尝试 refresh
	return await _try_refresh(timeout)

## 注册（已下线：服务端强制人机验证，客户端调不通）
## 返回 { "ok": bool, "status": int, "error": String, "code": String, "message": String }
##
## 服务端的 /api/auth/register 现在无条件要求 Cloudflare Turnstile token，
## 而 HTTPRequest 没有浏览器环境、解不出验证码，所以这里正常情况会拿到 428。
## 保留方法是为了给调用方一个明确语义（code == "register_requires_web"），
## UI 据此引导玩家去网页注册，而不是显示"HTTP 428"这种无从下手的提示。
func register(username: String, password: String) -> Dictionary:
	var result = await ServiceHub.net._request(
		"POST",
		"%s/api/auth/register" % ServiceHub.net.server_url,
		{ "username": username, "password": password }
	)
	if not result.ok:
		var rejected := _describe_failure(result)
		GLogger.info("注册被拒绝: status=%s code=%s" % [rejected.status, rejected.code], "AuthManager")
		return rejected
	return { "ok": true, "status": 200, "error": "", "code": "", "message": "" }

## 把一次失败响应归一成 { ok=false, status, code, message }。
## code 是给 UI 分支用的稳定标识，message 是服务端给的中文提示（可能为空）。
func _describe_failure(result: Dictionary) -> Dictionary:
	var status := int(result.get("status", 0))
	var code := ""
	match status:
		401:
			code = "invalid_credentials"
		428:
			# 连续失败后服务端要求人机验证：客户端永远过不了，只能去网页
			code = "login_requires_web"
		429:
			code = "too_many_attempts"
		409:
			code = "username_taken"
	var message := ""
	var data = result.get("data")
	if data is Dictionary:
		message = str(data.get("error", ""))
	return {
		"ok": false,
		"status": status,
		"error": str(result.get("error", "")),
		"code": code,
		"message": message
	}

## 登录
## 成功后自动保存 token
## 返回 { "ok": bool, "status": int, "error": String, "code": String, "message": String }
func login(username: String, password: String) -> Dictionary:
	var result = await ServiceHub.net._request(
		"POST",
		"%s/api/auth/login" % ServiceHub.net.server_url,
		{ "username": username, "password": password }
	)
	if not result.ok:
		var rejected := _describe_failure(result)
		return rejected
	var data = result.data
	if data == null or not data is Dictionary:
		GLogger.warning("登录响应格式无效: username=%s" % username, "AuthManager")
		return { "ok": false, "status": 200, "error": "invalid_response", "code": "invalid_response", "message": "" }
	var session = {
		"username": data.get("username", username),
		"access_token": data.get("accessToken", ""),
		"refresh_token": data.get("refreshToken", ""),
		"expires_at": data.get("expiresAt", 0),
		"refresh_expires_at": data.get("refreshExpiresAt", 0),
		"role": data.get("role", "user")
	}
	_save_session(session)
	GLogger.info("登录成功: %s" % username, "AuthManager")
	return { "ok": true, "status": 200, "error": "", "code": "", "message": "" }

## 登出
func logout() -> void:
	ever_authenticated = false
	_clear_session()
	GLogger.info("已登出", "AuthManager")

## 带认证的请求（封装 NetManager._request，自动附加 token + 自动续期）
## timeout 用于上传这类耗时接口，<=0 时按 NetManager 默认超时
func authed_request(method: String, path: String, body: Variant = null, timeout: float = 0.0) -> Dictionary:
	if not is_logged_in:
		return { "ok": false, "status": 0, "data": null, "error": "not_logged_in" }
	# 确保 access token 有效（过期则自动 refresh）
	if not await ensure_valid_token(timeout):
		return { "ok": false, "status": 0, "data": null, "error": "token_expired" }
	var url = "%s%s" % [ServiceHub.net.server_url, path]
	return await ServiceHub.net._request(
		method, url, body, PackedStringArray(), current_user.access_token, timeout
	)

## 验证当前 token 是否有效：GET /api/auth/me
func verify_token() -> bool:
	if not is_logged_in:
		return false
	var result = await authed_request("GET", "/api/auth/me")
	var valid = result.ok
	if not valid:
		GLogger.warning("令牌校验失败，清除会话: status=%d error=%s" % [int(result.get("status", 0)), str(result.get("error", ""))], "AuthManager")
		_clear_session()
	return valid

# ========== 资料管理 ==========

## 获取当前用户资料：GET /api/users/me
func get_profile() -> Dictionary:
	return await authed_request("GET", "/api/users/me")

## 更新昵称/简介（传 null 表示不修改该字段）：PATCH /api/users/me
func update_profile(display_name: Variant, bio: Variant) -> Dictionary:
	var body := {}
	if display_name != null:
		body["displayName"] = display_name
	if bio != null:
		body["bio"] = bio
	return await authed_request("PATCH", "/api/users/me", body)

## 修改密码：PATCH /api/users/me/password
func change_password(old_password: String, new_password: String) -> Dictionary:
	return await authed_request("PATCH", "/api/users/me/password", {
		"oldPassword": old_password,
		"newPassword": new_password
	})

## 上传头像（base64 编码）：POST /api/users/me/avatar
func upload_avatar(image_base64: String, content_type: String = "") -> Dictionary:
	var body := { "imageBase64": image_base64 }
	if not content_type.is_empty():
		body["contentType"] = content_type
	return await authed_request("POST", "/api/users/me/avatar", body, NetManager.UPLOAD_REQUEST_TIMEOUT)

## 获取当前用户统计：GET /api/users/me/stats
func get_user_stats() -> Dictionary:
	return await authed_request("GET", "/api/users/me/stats")

## 获取当前用户最近两年（UTC+8 当前年 + 上一年）的年度玩家榜名次：GET /api/users/me/rankings
## 返回 data.ranks = [{year, rank(null=未上榜), rankedPlayers, totalPp}, ...]，按年份降序。
## 总榜名次不在这里，直接读 me/stats 的 globalRank。
func get_my_rankings() -> Dictionary:
	return await authed_request("GET", "/api/users/me/rankings")

## 获取最近游玩记录：GET /api/users/me/scores/recent?limit=&offset=
func get_recent_scores(limit: int = 20, offset: int = 0) -> Dictionary:
	return await authed_request("GET", "/api/users/me/scores/recent?limit=%d&offset=%d" % [limit, offset])

## 获取最佳记录（按 MIDI 去重）：GET /api/users/me/scores/best?limit=&offset=
func get_best_scores(limit: int = 20, offset: int = 0) -> Dictionary:
	return await authed_request("GET", "/api/users/me/scores/best?limit=%d&offset=%d" % [limit, offset])

## 获取最多游玩：GET /api/users/me/scores/most?limit=&offset=
func get_most_played(limit: int = 20, offset: int = 0) -> Dictionary:
	return await authed_request("GET", "/api/users/me/scores/most?limit=%d&offset=%d" % [limit, offset])

# ========== 公开玩家资料 ==========

## 获取公开玩家资料：GET /api/users/profile?username=...
## 匿名可读，不附带 token
func get_public_profile(username: String) -> Dictionary:
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "data": null, "error": "net_unavailable" }
	var url := "%s/api/users/profile?username=%s" % [
		ServiceHub.net.server_url, username.strip_edges().uri_encode()
	]
	return await ServiceHub.net._request("GET", url, null)

## 获取公开玩家统计：GET /api/users/profile/stats?username=...
func get_public_profile_stats(username: String) -> Dictionary:
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "data": null, "error": "net_unavailable" }
	var url := "%s/api/users/profile/stats?username=%s" % [
		ServiceHub.net.server_url, username.strip_edges().uri_encode()
	]
	return await ServiceHub.net._request("GET", url, null)

## 获取公开玩家成绩列表：GET /api/users/profile/scores?username=&tab=&limit=&offset=
## tab 取 recent / best / most
func get_public_profile_scores(username: String, tab: String = "recent", limit: int = 20, offset: int = 0) -> Dictionary:
	if ServiceHub.net == null:
		return { "ok": false, "status": 0, "data": null, "error": "net_unavailable" }
	var url := "%s/api/users/profile/scores?username=%s&tab=%s&limit=%d&offset=%d" % [
		ServiceHub.net.server_url,
		username.strip_edges().uri_encode(),
		tab.strip_edges().uri_encode(),
		limit,
		offset,
	]
	return await ServiceHub.net._request("GET", url, null)

## 判断给定用户名是否为当前登录账号（忽略大小写与首尾空白）
static func is_self_username(username: String) -> bool:
	var target := username.strip_edges()
	if target.is_empty():
		return false
	var auth := instance
	if auth == null or not is_instance_valid(auth) or not auth.is_logged_in:
		return false
	var current = auth.current_user
	if not current is Dictionary:
		return false
	var current_name := str((current as Dictionary).get("username", "")).strip_edges()
	return not current_name.is_empty() and current_name.to_lower() == target.to_lower()

## 读取公开玩家资料缓存（当前不允许读缓存时返回空字典）
static func peek_cached_public_profile(username: String) -> Dictionary:
	return _peek_public_cache(_public_cache_key("public_profile", username))

## 读取公开玩家统计缓存（当前不允许读缓存时返回空字典）
static func peek_cached_public_profile_stats(username: String) -> Dictionary:
	return _peek_public_cache(_public_cache_key("public_stats", username))

## 写入公开玩家资料缓存
static func write_cached_public_profile(username: String, data: Dictionary) -> void:
	var key := _public_cache_key("public_profile", username)
	if key.is_empty():
		GLogger.warning("公开玩家资料缓存 key 为空，忽略写入", "AuthManager")
		return
	OnlineCache.write("users", key, data, false)

## 写入公开玩家统计缓存
static func write_cached_public_profile_stats(username: String, data: Dictionary) -> void:
	var key := _public_cache_key("public_stats", username)
	if key.is_empty():
		GLogger.warning("公开玩家统计缓存 key 为空，忽略写入", "AuthManager")
		return
	OnlineCache.write("users", key, data, false)

static func _public_cache_key(prefix: String, username: String) -> String:
	var user := username.strip_edges().to_lower()
	if user.is_empty():
		return ""
	return "%s|%s" % [prefix, user]

static func _peek_public_cache(key: String) -> Dictionary:
	if key.is_empty() or not OnlineCache.is_read_allowed():
		return {}
	var entry := OnlineCache.read("users", key, false)
	if entry.is_empty():
		return {}
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not payload is Dictionary:
		return {}
	return (payload as Dictionary).duplicate(true)
