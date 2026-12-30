## 在线内容缓存（stale-while-revalidate 的本地快照层）
##
## 职责单一：只负责「按 key 存/取一份在线响应的快照」，不发起任何网络请求、
## 不参与视图渲染。各视图保持原有在线请求不变，自行决定：
##   ① 进入时 read() → 命中就立刻渲染；
##   ② 照常 await 原来的在线请求；
##   ③ ok 且代次校验通过后覆盖渲染，并 write() 回写；失败则保留 ① 的内容。
##
## 开关 cache_online_content 关闭时 read() 恒为空、write() 恒不落盘，
## 因此调用方只要把「读缓存 / 写缓存 / 失败时保留缓存」三处都包进 is_enabled()，
## 就能保证与未实装本功能前的行为逐字节等价。
##
## 隔离：每条记录带 server（server_address 短哈希）与 user（账号短哈希）。
## 账号相关内容（myReaction/likedByMe/canInteract/totalPp/globalRank/历史成绩等）
## 必须传 account_scoped=true，读取时校验 user，切账号或登出即自然失效。
##
## 不做 TTL：SWR 语义下在线成功就会覆盖，缓存永不过期；fetched_at 只作为
## 快照元信息保留，容量淘汰按文件 mtime 进行。
extends RefCounted
class_name OnlineContentCache

const SCHEMA_VERSION := 1
const MAX_CACHE_BYTES := 32 * 1024 * 1024
const MAX_CACHE_FILES := 600
const TRIM_RATIO := 0.9
const HOUSEKEEPING_INTERVAL := 32
## 内存副本最多保留的快照条数；超出按最久未使用淘汰
const MAX_MEMORY_ENTRIES := 48
## 超过该字符数的快照不进内存副本（例如 base64 回放字节），避免常驻大对象
const MAX_MEMORY_ENTRY_CHARS := 128 * 1024

const DIR_CHARTS := "charts"
const DIR_STORE := "store"
const DIR_USERS := "users"
## 与具体服务器无关的元信息快照（版本清单等）。这类内容由调用方用 scope 参数
## 指定隔离键，不受 server_address 影响（更新清单是官方固定地址，不跟随自建服务器漂移）。
const DIR_META := "meta"
## 回放相关：封存后的回放元数据、统计结果与压缩字节（公开数据，按服务器隔离）
const DIR_REPLAYS := "replays"
const NAMESPACES := [DIR_CHARTS, DIR_STORE, DIR_USERS, DIR_META, DIR_REPLAYS]

static var _housekeeping_done: bool = false
static var _housekeeping_scheduled: bool = false
static var _write_counter: int = 0
## 已读快照的内存副本（键为 文件路径|scope），同一帧内多处读取不再重复读盘与 JSON 解析
static var _memory: Dictionary = {}
static var _memory_order: Array[String] = []


# ============ 开关 ============

## 主开关：默认开启。每次实时读取配置，不做静态缓存，保证设置页关闭后立即失效。
static func is_enabled() -> bool:
	return ServiceHub.config.get_int("cache_online_content", 1) == 1


## 二级开关：线上模式关闭时是否仍显示缓存。默认 0（保持原有离线表现）。
## 开启只显示本地缓存，绝不发起联网请求。
static func show_when_offline() -> bool:
	return is_enabled() and ServiceHub.config.get_int("cache_show_when_offline", 0) == 1


## 当前是否允许读取本地缓存（总开关开启，且不在关闭在线模式或禁止离线展示时）。
## 供 SWR 读缓存路径统一判断，避免各调用方重复拼同样条件。
static func is_read_allowed() -> bool:
	if not is_enabled():
		return false
	if ServiceHub.net == null:
		return true
	var offline_mode := ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
	return not offline_mode or show_when_offline()


# ============ 读 / 写 ============

## 读取快照。未开启、无记录、已损坏、schema 或 scope/user 不匹配一律返回空字典。
## scope 为空时按 server_address 隔离（默认行为）；传入非空字符串则改用该隔离键，
## 供与服务器无关的元信息（如版本清单）跨服务器复用。
## 命中时返回 {"payload": Variant, "fetched_at": int}；payload 本身可以是空字典/空数组。
static func read(ns: String, key: String, account_scoped: bool = false, scope: String = "") -> Dictionary:
	if not is_enabled() or key.is_empty():
		return {}
	var expected_user := _user_key() if account_scoped else ""
	if account_scoped and expected_user.is_empty():
		return {}
	_schedule_housekeeping()
	var path := _file_path(ns, key, expected_user)
	var scope_key := _scope_key(scope)
	var mem_key := path + "|" + scope_key
	if _memory.has(mem_key):
		_touch_memory(mem_key)
		var cached: Dictionary = _memory[mem_key]
		return {
			"payload": _duplicate_value(cached.get("payload")),
			"fetched_at": int(cached.get("fetched_at", 0)),
		}
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		return {}
	var rec: Dictionary = parsed
	if int(rec.get("v", 0)) != SCHEMA_VERSION:
		return {}
	if str(rec.get("server", "")) != scope_key:
		return {}
	if str(rec.get("user", "")) != expected_user:
		return {}
	if not rec.has("payload"):
		return {}
	var entry_payload: Variant = rec.get("payload")
	var fetched_at := int(rec.get("fetched_at", 0))
	if text.length() <= MAX_MEMORY_ENTRY_CHARS:
		_memory[mem_key] = {"payload": _duplicate_value(entry_payload), "fetched_at": fetched_at}
		_memory_order.append(mem_key)
		while _memory_order.size() > MAX_MEMORY_ENTRIES:
			_memory.erase(_memory_order.pop_front())
	return {
		"payload": entry_payload,
		"fetched_at": fetched_at,
	}


## 写入快照。只应由「在线请求成功且结构合法且代次校验通过」的路径调用。
static func write(ns: String, key: String, payload: Variant, account_scoped: bool = false, scope: String = "") -> void:
	if not is_enabled() or key.is_empty():
		return
	var user := _user_key() if account_scoped else ""
	if account_scoped and user.is_empty():
		return
	var dir_path := _root().path_join(ns)
	if not PathHelper.ensure_dir_exists(dir_path):
		return
	var path := _file_path(ns, key, user)
	var fetched_at := int(Time.get_unix_time_from_system())
	var rec := {
		"v": SCHEMA_VERSION,
		"server": _scope_key(scope),
		"user": user,
		"fetched_at": fetched_at,
		"payload": payload,
	}
	var text := JSON.stringify(rec)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		# 不用 GLogger：缓存层是纯静态工具，不该依赖 autoload 是否已初始化
		push_warning("[OnlineCache] write failed: %s" % key)
		return
	f.store_string(text)
	f.close()
	var mem_key := path + "|" + str(rec["server"])
	if text.length() <= MAX_MEMORY_ENTRY_CHARS:
		_memory[mem_key] = {"payload": _duplicate_value(payload), "fetched_at": fetched_at}
		_touch_memory(mem_key)
		while _memory_order.size() > MAX_MEMORY_ENTRIES:
			_memory.erase(_memory_order.pop_front())
	elif _memory.has(mem_key):
		_memory.erase(mem_key)
		_memory_order.erase(mem_key)
	_write_counter += 1
	if _write_counter % HOUSEKEEPING_INTERVAL == 0:
		_enforce_budget()


## 从 read() 的返回值里安全取 payload。
static func payload_of(entry: Dictionary, fallback: Variant = null) -> Variant:
	return entry.get("payload", fallback) if not entry.is_empty() else fallback


## 主动失效单条快照（例如服务端 404：谱面已不存在，不能继续展示旧计数）。
static func invalidate(ns: String, key: String, account_scoped: bool = false) -> void:
	if key.is_empty():
		return
	var user := _user_key() if account_scoped else ""
	if account_scoped and user.is_empty():
		return
	var path := _file_path(ns, key, user)
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	_drop_memory_for_path(path)


# ============ 清除 / 容量 ============

## 清空所有快照文件与图片缓存（只删各子目录第一层，保留目录本身与 .nomedia 标记）。
static func clear_all() -> void:
	var root := _root()
	for ns in NAMESPACES:
		var dir_path := root.path_join(ns)
		if not DirAccess.dir_exists_absolute(dir_path):
			continue
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		for file_name in dir.get_files():
			DirAccess.remove_absolute(dir_path.path_join(file_name))
	_clear_image_cache()
	# 仅复位完成标记：若已有挂起的一次性清理回调，让其继续执行而不是重复排队
	_housekeeping_done = false
	_write_counter = 0
	_memory.clear()
	_memory_order.clear()


static func total_size_bytes() -> int:
	var total := 0
	for entry in _collect_files():
		total += int(entry.get("size", 0))
	for entry in _collect_image_files():
		total += int(entry.get("size", 0))
	return total


static func format_size(bytes: int) -> String:
	if bytes < 1024:
		return "%d B" % bytes
	if bytes < 1024 * 1024:
		return "%.1f KB" % (float(bytes) / 1024.0)
	return "%.1f MB" % (float(bytes) / (1024.0 * 1024.0))


# ============ 内部实现 ============

static func _root() -> String:
	return PathHelper.get_online_cache_dir()


## 账号相关内容按 username 分键；未登录返回空串，使读写都被拒绝。
static func _user_key() -> String:
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return ""
	var username := str(ServiceHub.auth.current_user.get("username", ""))
	if username.is_empty():
		return ""
	return username.md5_text().substr(0, 12)


## 所有记录都带隔离键，改服务器地址后旧缓存自动失效（avatarUrl 是相对路径，
## 跨服务器复用会指向错误的图片）。
static func _server_key() -> String:
	var url := ""
	if ServiceHub.net != null:
		url = str(ServiceHub.net.server_url)
	if url.is_empty():
		url = ServiceHub.config.get_string("server_address", "")
	return url.strip_edges().md5_text().substr(0, 12)


## 记录里的隔离键：显式 scope 优先，否则退回服务器地址哈希。
static func _scope_key(scope: String) -> String:
	return scope.strip_edges() if not scope.strip_edges().is_empty() else _server_key()


static func _file_path(ns: String, key: String, user: String) -> String:
	var file_name := key.md5_text()
	if not user.is_empty():
		file_name = "%s_%s" % [user, file_name]
	return _root().path_join(ns).path_join(file_name + ".json")


static func _collect_files() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var root := _root()
	for ns in NAMESPACES:
		var dir_path := root.path_join(ns)
		if not DirAccess.dir_exists_absolute(dir_path):
			continue
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		for file_name in dir.get_files():
			var path := dir_path.path_join(file_name)
			out.append({
				"path": path,
				"size": FileAccess.get_size(path),
				"mtime": FileAccess.get_modified_time(path),
			})
	return out


## 图片缓存由 HttpImageLoader 维护（独立容量上限），这里只用于统计与清空。
static func _collect_image_files() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var dir_path := PathHelper.get_image_cache_dir()
	if not DirAccess.dir_exists_absolute(dir_path):
		return out
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return out
	for file_name in dir.get_files():
		if file_name.begins_with("."):
			continue
		var path := dir_path.path_join(file_name)
		out.append({
			"path": path,
			"size": FileAccess.get_size(path),
			"mtime": FileAccess.get_modified_time(path),
		})
	return out


static func _clear_image_cache() -> void:
	var dir_path := PathHelper.get_image_cache_dir()
	if not DirAccess.dir_exists_absolute(dir_path):
		return
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.begins_with("."):
			DirAccess.remove_absolute(dir_path.path_join(file_name))


## 把首次清理/淘汰延到下一帧执行，避免在页面转场等同步调用栈里扫描缓存目录。
static func _schedule_housekeeping() -> void:
	if _housekeeping_done or _housekeeping_scheduled:
		return
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		_housekeeping_scheduled = true
		(loop as SceneTree).process_frame.connect(_run_housekeeping, CONNECT_ONE_SHOT)
	else:
		_ensure_housekeeping()


static func _run_housekeeping() -> void:
	_housekeeping_scheduled = false
	_ensure_housekeeping()


## 首次访问时清理 .tmp 残留并做一次容量淘汰；目录尚不存在则等下次再试。
static func _ensure_housekeeping() -> void:
	if _housekeeping_done:
		return
	if not DirAccess.dir_exists_absolute(_root()):
		return
	for entry in _collect_files():
		if str(entry.get("path", "")).ends_with(".tmp"):
			DirAccess.remove_absolute(str(entry.get("path", "")))
	_housekeeping_done = true
	_enforce_budget()


## 把内存副本键移到 LRU 队尾。
static func _touch_memory(mem_key: String) -> void:
	_memory_order.erase(mem_key)
	_memory_order.append(mem_key)


## 删除指向同一文件路径的所有内存副本（任何 scope）。
static func _drop_memory_for_path(path: String) -> void:
	var prefix := path + "|"
	for mem_key in _memory_order.duplicate():
		if str(mem_key).begins_with(prefix):
			_memory.erase(mem_key)
			_memory_order.erase(mem_key)


## payload 复制一份，避免调用方原地修改污染内存副本；基础类型直接返回。
static func _duplicate_value(value: Variant) -> Variant:
	if value is Dictionary or value is Array:
		return value.duplicate(true)
	return value


## 按 mtime 从旧到新淘汰到 90%（与 HttpImageLoader 的图片缓存策略一致）。
static func _enforce_budget() -> void:
	var entries := _collect_files()
	var total := 0
	for entry in entries:
		total += int(entry.get("size", 0))
	var count := entries.size()
	var byte_target := int(MAX_CACHE_BYTES * TRIM_RATIO)
	var file_target := int(MAX_CACHE_FILES * TRIM_RATIO)
	if total <= MAX_CACHE_BYTES and count <= MAX_CACHE_FILES:
		return
	entries.sort_custom(func(a, b): return int(a.get("mtime", 0)) < int(b.get("mtime", 0)))
	for entry in entries:
		if total <= byte_target and count <= file_target:
			break
		var removed_path := str(entry.get("path", ""))
		if DirAccess.remove_absolute(removed_path) == OK:
			_drop_memory_for_path(removed_path)
			total -= int(entry.get("size", 0))
			count -= 1
