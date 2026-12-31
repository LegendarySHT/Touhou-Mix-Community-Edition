extends Node
class_name ResourceManager

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "ResourceManager"
const SERVICE_DEPS := []

## 资源下载管理器：管理 MIDI 等资源的下载、状态追踪
## 按需单例 `ServiceHub.resource`（见 Services/ServiceHub.gd），不是 autoload：
## 只有商店页会用到，没必要在启动时就占一个常驻节点。
## 顺带修正了一个时序问题：autoload 的 _ready 早于 FileSystemManager 建立，
## 那时的 _refresh_local_states() 恒为空转；改为懒加载后首次访问时索引已经就绪。

## 下载状态枚举
enum DownloadState { NOT_DOWNLOADED, DOWNLOADING, DOWNLOADED, FAILED }

## 下载阶段枚举（进度上报用，UI 侧映射为中文文案）。
## VOCAL 追加在末尾（2026-10-24 人声下载）：保持既有数值稳定
enum DownloadStage { METADATA, COVER, MIDI, JSON, RESCAN, VOCAL }

## 下载进度轮询间隔（秒）：引擎 HTTPRequest 无下载进度信号，
## 只能定时轮询 get_downloaded_bytes() 逼近（完成回调的最大附加延迟即此值）
const PROGRESS_POLL_INTERVAL := 0.15

## 曲库重载防抖（秒）：下载串行执行，每落一首就通知一次 UI 重建专辑/歌曲列表纯属浪费，
## 等这一阵下载停下来再通知一次
const DATA_RELOAD_DEBOUNCE := 1.0

## 按需单例：首次访问时由 ServiceHub 创建并挂到懒挂载点
static var instance: ResourceManager:
	get:
		if _instance == null:
			_instance = ServiceHub.service("ResourceManager") as ResourceManager
		return _instance

static var _instance: ResourceManager = null

## 下载状态缓存 {hash: DownloadState}
var _download_states: Dictionary = {}

## 本地人声存在性缓存 {hash: bool}：商店页的状态刷新会反复问同一批谱面，
## 每次开目录列表的代价太大。下载收尾 / 全量重扫时整体作废
var _local_vocal_memo: Dictionary = {}

## 曲库重载倒计时（见 _schedule_data_reload）
var _data_reload_delay := 0.0

## 谱面统计在线刷新在途表（hash -> true）：同一 hash 不重复发请求
var _chart_stats_inflight: Dictionary = {}

## 是否正在执行「刷新所有歌曲信息」：避免设置页重复点击并发翻页
var _refresh_all_chart_info_running := false

## 全量刷新每页拉取的服务端谱面数
const REFRESH_ALL_CHART_PAGE_SIZE := 100
## 全量刷新同时拉取的页数（经 NetworkPool 并发请求，避免逐页串行等待）
const REFRESH_ALL_CONCURRENCY := 4
## 单页/列表请求最大尝试次数与指数退避基数（秒）
const REFRESH_ALL_MAX_ATTEMPTS := 4
const REFRESH_ALL_RETRY_BASE_DELAY := 1.0
## 全量刷新跳过时间窗口（秒）：近一小时内成功刷新过的谱面不再重复写盘
const CHART_REFRESH_SKIP_SECONDS := 3600.0
## 刷新时间缓存文件（按服务器隔离，存设置目录）
const CHART_REFRESH_CACHE_FILE := "chart_refresh_cache.json"

## 刷新时间缓存在内存中的副本：{hash -> unix秒}，按当前服务器隔离
var _chart_refresh_times_cache: Dictionary = {}
var _chart_refresh_times_server: String = ""
var _chart_refresh_times_loaded: bool = false

## 后台封面补充并发数与待处理队列（按封面内容分组，避免同一封面重复下载）
const BACKGROUND_COVER_CONCURRENCY := 4
var _cover_sync_queue: Dictionary = {}
var _cover_sync_running := false

## 封面并行下载信箱（download_chart 与 _on_cover_downloaded 回调之间传递结果）。
## _cover_done 初始 true（无任务），启动封面下载时置 false，回调置 true 并写 _cover_result。
var _cover_done := true
var _cover_result: Dictionary = {"ok": false, "error": "not_started"}

## 元数据 / MIDI 并行下载信箱（三请求并行路径用，语义同封面信箱）
var _meta_done := true
var _meta_result: Dictionary = {"ok": false, "error": "not_started"}
var _midi_done := true
var _midi_result: Dictionary = {"ok": false, "error": "not_started"}

## 人声并行下载信箱（第四路，语义同封面信箱；设置关闭或谱面无人声时初始 true 不参与 join）
var _vocal_done := true
var _vocal_result: Dictionary = {"ok": false, "error": "not_started"}

func _ready() -> void:
	add_to_group("singleton")
	set_process(false)
	# 初始化本地已下载状态（此时 FileSystemManager 必然已建立，索引可读）
	_refresh_local_states()

func _process(delta: float) -> void:
	_data_reload_delay -= delta
	if _data_reload_delay > 0.0:
		return
	set_process(false)
	DataMGR.reload_after_import()

## 排一次曲库重载（防抖）：批量下载时只在最后通知一次
func _schedule_data_reload() -> void:
	_data_reload_delay = DATA_RELOAD_DEBOUNCE
	set_process(true)

## 刷新本地下载状态：扫描 FileSystemManager._hash_to_folder
func _refresh_local_states() -> void:
	_download_states.clear()
	invalidate_local_vocal_cache()
	if ServiceHub.fs == null:
		return
	for hash_key in ServiceHub.fs._hash_to_folder:
		_download_states[hash_key] = DownloadState.DOWNLOADED

# ========== MIDI 资源 API ==========

## 获取 MIDI 列表（分页 + 搜索 + 排序）
## sort: uploaded_at(默认) | download_count | play_count | like_count
## order: desc(默认) | asc
## 返回 {ok, data: {charts: [], total: int}}
func get_chart_list(page: int = 1, limit: int = 20, search: String = "",
		sort: String = "", order: String = "") -> Dictionary:
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return {"ok": false, "error": "offline"}
	var url := "%s/api/charts?page=%d&limit=%d&search=%s&sort=%s&order=%s" % [
		ServiceHub.net.server_url, page, limit,
		search.uri_encode(), sort.uri_encode(), order.uri_encode()
	]
	return await ServiceHub.net._request("GET", url, null)

## 在线刷新已下载谱面的元数据与统计字段（简介/专辑/歌曲/作者/状态/封面哈希及统计）。
## 由 MidiView 刷新排行榜在线信息时顺带调用（见 ScoreList.load_scores），
## 把服务端权威值写回本地 info.json + ChartDB + 已水合 MidiData，供筛选排序与界面展示使用。
## 离线 / 404 / 网络错误一律静默保留本地旧值；同一 hash 在途时不重复发请求。
func refresh_chart_stats(chart_hash: String, chart_key: String = "") -> void:
	var hash_key := chart_hash.strip_edges().to_lower()
	if hash_key.is_empty() or ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	# 同 hash 存在多份目录时用规范键精确定位到当前谱面条目；未传时退回按 hash 查找
	var target_key := chart_key.strip_edges()
	if target_key.is_empty():
		target_key = hash_key
	if _chart_stats_inflight.has(target_key):
		return
	_chart_stats_inflight[target_key] = true
	var url := "%s/api/charts/%s" % [ServiceHub.net.server_url, hash_key.uri_encode()]
	var result: Dictionary = await ServiceHub.net._request("GET", url, null)
	_chart_stats_inflight.erase(target_key)
	if not result.get("ok", false):
		if int(result.get("status", 0)) != 404:
			GLogger.warning("刷新谱面统计失败: hash=%s status=%d error=%s" % [hash_key, int(result.get("status", 0)), str(result.get("error", ""))], "ResourceManager")
		return
	var data: Variant = result.get("data")
	if not data is Dictionary:
		GLogger.warning("刷新谱面统计响应格式无效: hash=%s" % hash_key, "ResourceManager")
		return
	if ServiceHub.fs == null:
		return
	if not ServiceHub.fs.lookup_chart(target_key).is_empty():
		_mark_chart_refreshed(hash_key)
	var data_dict: Dictionary = data as Dictionary
	var updated: Dictionary = ServiceHub.fs.update_chart_from_server(target_key, data_dict)
	# 封面：哈希变化或本地封面文件缺失时才下载（全量刷新会跳过封面，留给单谱面按需补齐）
	var need_cover := bool(updated.get("cover_changed", false))
	var remote_cover_hash := str(data_dict.get("coverHash", ""))
	if not need_cover and not remote_cover_hash.is_empty():
		need_cover = not ServiceHub.fs.local_cover_matches_hash(target_key, remote_cover_hash)
	if need_cover:
		var cover_updated: Dictionary = updated
		if not bool(updated.get("changed", false)):
			var found_cover := ServiceHub.fs.lookup_chart(target_key)
			if not found_cover.is_empty():
				var meta_cover: ChartMetadata = found_cover["metadata"]
				cover_updated = {"chart_key": str(found_cover.get("folder_name", "")),
					"chart_dir": meta_cover.path}
		if await _refresh_chart_cover(hash_key, data_dict, cover_updated):
			if not bool(updated.get("changed", false)):
				EvtBus.chart_metadata_updated.emit(str(cover_updated.get("chart_key", "")))
	if not bool(updated.get("changed", false)):
		return
	var meta_changed := bool(updated.get("metadata_changed", false))
	if meta_changed:
		EvtBus.chart_metadata_updated.emit(str(updated.get("chart_key", "")))
	var sort_engine: SortingEngine = ServiceHub.sort
	if sort_engine != null:
		if meta_changed:
			sort_engine.refresh_after_chart_metadata_changed()
		elif updated.get("stats_changed", false):
			sort_engine.refresh_after_chart_stats_changed()

## 联网刷新所有本地谱面的元数据与统计：分页拉取服务端谱面列表，按 hash 匹配本地谱面并写回
## info.json / ChartDB / 已水合 MidiData。分页请求并发执行、失败自动退避重试，
## 近 CHART_REFRESH_SKIP_SECONDS 内刷新过的谱面跳过。on_progress 可选
## Callable(done: int, total: int)，每处理完一个服务端谱面条目回调一次；
## is_cancelled 可选 Callable() -> bool，返回 true 时尽快停止。
## 返回 {ok, reason, error, total, matched, skipped, updated, metadata_changed, stats_changed,
## cover_downloaded, failed_cover, failed_pages}；取消时 ok=false、reason="cancelled"。
func refresh_all_chart_info(on_progress: Callable = Callable(), is_cancelled: Callable = Callable()) -> Dictionary:
	if _refresh_all_chart_info_running:
		return {"ok": false, "reason": "running"}
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return {"ok": false, "reason": "offline"}
	if ServiceHub.fs == null:
		return {"ok": false, "reason": "unavailable"}
	_refresh_all_chart_info_running = true
	var summary := {
		"ok": true, "reason": "", "error": "", "total": 0, "matched": 0, "skipped": 0,
		"updated": 0, "metadata_changed": 0, "stats_changed": 0,
		"cover_downloaded": 0, "failed_cover": 0, "failed_pages": 0,
	}
	var server_url := ServiceHub.net.server_url
	var refresh_times := _get_chart_refresh_times(server_url)
	var now := int(Time.get_unix_time_from_system())
	var local_by_hash := _build_local_chart_hash_map()
	var pending_covers: Dictionary = {}
	var first_response: Dictionary = await _get_chart_list_with_retry(1, is_cancelled)
	if not first_response.get("ok", false):
		var cancelled_first := str(first_response.get("error", "")) == "cancelled"
		_refresh_all_chart_info_running = false
		_finish_refresh_all_chart_info(refresh_times, now, false, "", false, false)
		summary["ok"] = false
		summary["reason"] = "cancelled" if cancelled_first else "request_failed"
		summary["error"] = str(first_response.get("error", ""))
		GLogger.warning("刷新所有歌曲信息失败: 首页请求失败 error=%s" % str(summary["error"]), "ResourceManager")
		return summary
	var first_payload: Variant = first_response.get("data")
	var first_charts_variant: Variant = null
	if first_payload is Dictionary:
		first_charts_variant = (first_payload as Dictionary).get("charts", [])
	if not first_payload is Dictionary or not first_charts_variant is Array:
		_refresh_all_chart_info_running = false
		_finish_refresh_all_chart_info(refresh_times, now, false, "", false, false)
		summary["ok"] = false
		summary["reason"] = "invalid_response"
		GLogger.warning("刷新所有歌曲信息失败: 首页响应格式无效", "ResourceManager")
		return summary
	var first_charts: Array = first_charts_variant
	var total := int((first_payload as Dictionary).get("total", first_charts.size()))
	summary["total"] = total
	var total_pages := 1
	if not first_charts.is_empty() and total > 0:
		total_pages = maxi(1, ceili(float(total) / float(REFRESH_ALL_CHART_PAGE_SIZE)))
	var page_state := {"in_flight": 0, "results": {1: first_response}}
	var next_page := 2
	while next_page <= total_pages and int(page_state["in_flight"]) < REFRESH_ALL_CONCURRENCY:
		page_state["in_flight"] = int(page_state["in_flight"]) + 1
		_fetch_chart_page_worker(next_page, page_state, is_cancelled)
		next_page += 1
	var handled := 0
	var any_metadata := false
	var any_stats := false
	var last_meta_key := ""
	var cancelled := false
	while true:
		if not cancelled and is_cancelled.is_valid() and bool(is_cancelled.call()):
			cancelled = true
		if cancelled:
			break
		if (page_state["results"] as Dictionary).is_empty() and int(page_state["in_flight"]) == 0:
			break
		var done_pages: Array = (page_state["results"] as Dictionary).keys()
		done_pages.sort()
		for page_variant in done_pages:
			if is_cancelled.is_valid() and bool(is_cancelled.call()):
				cancelled = true
				break
			var page := int(page_variant)
			var response: Dictionary = page_state["results"][page]
			(page_state["results"] as Dictionary).erase(page)
			if not response.get("ok", false):
				summary["failed_pages"] = int(summary["failed_pages"]) + 1
				if str(summary["error"]).is_empty():
					summary["error"] = str(response.get("error", ""))
				GLogger.warning("刷新所有歌曲信息: 第 %d 页请求失败 status=%d error=%s" % [
					page, int(response.get("status", 0)), str(response.get("error", ""))], "ResourceManager")
				continue
			var payload_variant: Variant = response.get("data")
			if not payload_variant is Dictionary or not (payload_variant as Dictionary).get("charts", []) is Array:
				summary["failed_pages"] = int(summary["failed_pages"]) + 1
				continue
			var chart_list: Array = (payload_variant as Dictionary).get("charts", [])
			for item_variant in chart_list:
				if is_cancelled.is_valid() and bool(is_cancelled.call()):
					cancelled = true
					break
				handled += 1
				if not item_variant is Dictionary:
					continue
				var item: Dictionary = item_variant
				var hash_key := str(item.get("hash", "")).strip_edges().to_lower()
				if hash_key.is_empty():
					continue
				var keys: Array = local_by_hash.get(hash_key, [])
				if keys.is_empty():
					continue
				var last_refresh := int(refresh_times.get(hash_key, 0))
				var covers_ready := true
				if last_refresh > 0 and now - last_refresh < int(CHART_REFRESH_SKIP_SECONDS):
					for key_variant in keys:
						var found_local: Dictionary = ServiceHub.fs.lookup_chart(str(key_variant))
						if found_local.is_empty():
							covers_ready = false
							break
						var local_meta: ChartMetadata = found_local["metadata"]
						if not ServiceHub.fs.chart_cover_ready(local_meta):
							covers_ready = false
							break
				if last_refresh > 0 and now - last_refresh < int(CHART_REFRESH_SKIP_SECONDS) and covers_ready:
					summary["skipped"] = int(summary["skipped"]) + keys.size()
					if on_progress.is_valid():
						on_progress.call(handled, total)
					continue
				var key_results: Dictionary = {}
				for key_variant in keys:
					summary["matched"] = int(summary["matched"]) + 1
					var key := str(key_variant)
					var updated: Dictionary = ServiceHub.fs.update_chart_from_server(key, item)
					key_results[key] = updated
					if not updated.get("changed", false):
						continue
					summary["updated"] = int(summary["updated"]) + 1
					if bool(updated.get("metadata_changed", false)):
						summary["metadata_changed"] = int(summary["metadata_changed"]) + 1
						any_metadata = true
						last_meta_key = str(updated.get("chart_key", key))
					if bool(updated.get("stats_changed", false)):
						summary["stats_changed"] = int(summary["stats_changed"]) + 1
						any_stats = true
				# 封面不在刷新进度里同步下载：收集缺失/变化的封面交给后台队列
				var remote_cover_hash := str(item.get("coverHash", "")).strip_edges().to_lower()
				var remote_cover_url := str(item.get("coverUrl", ""))
				if not remote_cover_hash.is_empty() or not remote_cover_url.is_empty():
					for key_variant in keys:
						var key := str(key_variant)
						var key_updated: Dictionary = key_results.get(key, {})
						var needs_cover := bool(key_updated.get("cover_changed", false))
						var found_local: Dictionary = ServiceHub.fs.lookup_chart(key)
						if found_local.is_empty():
							continue
						var local_meta: ChartMetadata = found_local["metadata"]
						if not needs_cover:
							needs_cover = not ServiceHub.fs.chart_cover_ready(local_meta)
						if not needs_cover:
							continue
						var group_key := remote_cover_hash
						if group_key.is_empty():
							group_key = "url:" + remote_cover_url
						var group: Dictionary = pending_covers.get(group_key, {})
						if group.is_empty():
							group = {"data": item, "chart_hash": hash_key, "targets": {}}
							pending_covers[group_key] = group
						var targets: Dictionary = group["targets"]
						if not targets.has(key):
							targets[key] = {"chart_key": key, "chart_dir": local_meta.path}
				refresh_times[hash_key] = now
				if on_progress.is_valid():
					on_progress.call(handled, total)
			if cancelled:
				break
		while next_page <= total_pages and int(page_state["in_flight"]) < REFRESH_ALL_CONCURRENCY:
			page_state["in_flight"] = int(page_state["in_flight"]) + 1
			_fetch_chart_page_worker(next_page, page_state, is_cancelled)
			next_page += 1
		if cancelled:
			break
		await get_tree().process_frame
	if cancelled:
		# 等在途请求收尾，避免下一轮刷新与残留协程并发
		while int(page_state["in_flight"]) > 0:
			await get_tree().process_frame
		summary["ok"] = false
		summary["reason"] = "cancelled"
	elif int(summary["failed_pages"]) > 0:
		summary["ok"] = false
		summary["reason"] = "partial_failed"
	_refresh_all_chart_info_running = false
	_finish_refresh_all_chart_info(refresh_times, now, any_metadata, last_meta_key, any_stats, int(summary["updated"]) > 0)
	_enqueue_background_covers(pending_covers)
	GLogger.info("刷新所有歌曲信息完成: ok=%s reason=%s total=%d matched=%d skipped=%d updated=%d metadata=%d stats=%d cover=%d failed_cover=%d failed_pages=%d pending_covers=%d" % [
		str(summary["ok"]), str(summary["reason"]), int(summary["total"]), int(summary["matched"]),
		int(summary["skipped"]), int(summary["updated"]), int(summary["metadata_changed"]),
		int(summary["stats_changed"]), int(summary["cover_downloaded"]), int(summary["failed_cover"]),
		int(summary["failed_pages"]), pending_covers.size()], "ResourceManager")
	return summary

## 全量刷新收尾：持久化刷新时间，并按变化类型刷新排序与视图
func _finish_refresh_all_chart_info(refresh_times: Dictionary, now: int,
		any_metadata: bool, last_meta_key: String, any_stats: bool, any_updated: bool) -> void:
	_prune_chart_refresh_times(refresh_times, now)
	_chart_refresh_times_cache = refresh_times
	_save_chart_refresh_times()
	if not any_updated:
		return
	if any_metadata:
		EvtBus.chart_metadata_updated.emit(last_meta_key)
	var sort_engine: SortingEngine = ServiceHub.sort
	if sort_engine != null:
		if any_metadata:
			sort_engine.refresh_after_chart_metadata_changed()
		elif any_stats:
			sort_engine.refresh_after_chart_stats_changed()

## 并发拉取一页并写入共享状态；由 refresh_all_chart_info 以语句形式启动（不等 await）
func _fetch_chart_page_worker(page: int, state: Dictionary, is_cancelled: Callable) -> void:
	var response: Dictionary = await _get_chart_list_with_retry(page, is_cancelled)
	state["results"][page] = response
	state["in_flight"] = int(state["in_flight"]) - 1

## 拉取一页服务端谱面列表，网络/5xx/408/429 失败按指数退避重试
func _get_chart_list_with_retry(page: int, is_cancelled: Callable) -> Dictionary:
	var attempt := 0
	while true:
		if is_cancelled.is_valid() and bool(is_cancelled.call()):
			return {"ok": false, "status": 0, "error": "cancelled", "data": null}
		attempt += 1
		var response: Dictionary = await get_chart_list(page, REFRESH_ALL_CHART_PAGE_SIZE, "", "", "")
		if response.get("ok", false):
			return response
		var status := int(response.get("status", 0))
		if status >= 400 and status < 500 and status != 408 and status != 429:
			return response
		if attempt >= REFRESH_ALL_MAX_ATTEMPTS:
			return response
		var delay := REFRESH_ALL_RETRY_BASE_DELAY * pow(2.0, float(attempt - 1))
		GLogger.warning("刷新歌曲信息拉取第 %d 页失败（第 %d 次）: status=%d error=%s，%.1f 秒后重试" % [
			page, attempt, status, str(response.get("error", "")), delay], "ResourceManager")
		await _wait_cancellable(delay, is_cancelled)
	return {}

## 可被取消信号打断的等待（按帧轮询，保持 UI 刷新与取消响应）
func _wait_cancellable(seconds: float, is_cancelled: Callable) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var end_ms := Time.get_ticks_msec() + int(maxf(seconds, 0.0) * 1000.0)
	while Time.get_ticks_msec() < end_ms:
		if is_cancelled.is_valid() and bool(is_cancelled.call()):
			return
		await tree.process_frame

## 读取当前服务器的谱面刷新时间缓存；服务器变化时丢弃旧记录
func _get_chart_refresh_times(server_url: String) -> Dictionary:
	if _chart_refresh_times_loaded and _chart_refresh_times_server == server_url:
		return _chart_refresh_times_cache
	_chart_refresh_times_server = server_url
	_chart_refresh_times_loaded = true
	_chart_refresh_times_cache = {}
	var payload: Dictionary = ServiceHub.config.load_json_file(PathHelper.get_chart_refresh_cache_path())
	if str(payload.get("server", "")) != server_url:
		return _chart_refresh_times_cache
	var items: Variant = payload.get("items", {})
	if not items is Dictionary:
		return _chart_refresh_times_cache
	for hash_key in (items as Dictionary):
		_chart_refresh_times_cache[str(hash_key)] = int((items as Dictionary)[hash_key])
	return _chart_refresh_times_cache

## 单条在线刷新成功后记录刷新时间，供全量刷新跳过时间窗口
func _mark_chart_refreshed(hash_key: String) -> void:
	if ServiceHub.net == null:
		return
	var refresh_times := _get_chart_refresh_times(ServiceHub.net.server_url)
	var now := int(Time.get_unix_time_from_system())
	refresh_times[hash_key] = now
	_prune_chart_refresh_times(refresh_times, now)
	_save_chart_refresh_times()

## 清理远超跳过窗口的旧记录，避免缓存文件无限增长
func _prune_chart_refresh_times(refresh_times: Dictionary, now: int) -> void:
	var expire_before := now - int(CHART_REFRESH_SKIP_SECONDS) * 2
	for hash_key in refresh_times.keys():
		if int(refresh_times[hash_key]) < expire_before:
			refresh_times.erase(hash_key)

## 持久化当前服务器的刷新时间缓存
func _save_chart_refresh_times() -> void:
	if not _chart_refresh_times_loaded or ServiceHub.config == null:
		return
	ServiceHub.config.save_json_file(PathHelper.get_chart_refresh_cache_path(), {
		"server": _chart_refresh_times_server,
		"items": _chart_refresh_times_cache,
		"saved_at": int(Time.get_unix_time_from_system()),
	}, false)

## 把待补封面合并进后台队列并启动后台同步（按封面哈希分组去重）
func _enqueue_background_covers(pending: Dictionary) -> void:
	if pending.is_empty():
		return
	var added := 0
	for group_key in pending:
		var incoming: Dictionary = pending[group_key]
		var group: Dictionary = _cover_sync_queue.get(group_key, {})
		if group.is_empty():
			group = {
				"data": incoming.get("data", {}),
				"chart_hash": str(incoming.get("chart_hash", "")),
				"targets": {},
			}
			_cover_sync_queue[group_key] = group
		var targets: Dictionary = group["targets"]
		var incoming_targets: Dictionary = incoming.get("targets", {})
		for chart_key in incoming_targets:
			if not targets.has(chart_key):
				targets[chart_key] = incoming_targets[chart_key]
				added += 1
	if added <= 0:
		return
	EvtBus.notify("正在后台补充 %d 张封面", Callable(), [added])
	if not _cover_sync_running:
		_cover_sync_running = true
		_run_background_cover_sync()

## 后台封面同步主循环：每批并发下载不同封面，完成后一次性广播刷新
func _run_background_cover_sync() -> void:
	var total_ok := 0
	var total_failed := 0
	var tree := get_tree()
	while not _cover_sync_queue.is_empty():
		var groups: Array = _cover_sync_queue.values()
		_cover_sync_queue = {}
		var state := {"next": 0, "done": 0, "total": groups.size(), "ok": 0, "failed": 0}
		var worker_count := mini(BACKGROUND_COVER_CONCURRENCY, groups.size())
		for _i in worker_count:
			_background_cover_worker(groups, state)
		while int(state["done"]) < int(state["total"]):
			if tree == null:
				break
			await tree.process_frame
		total_ok += int(state["ok"])
		total_failed += int(state["failed"])
	_covers_sync_finished(total_ok, total_failed)

func _covers_sync_finished(total_ok: int, total_failed: int) -> void:
	_cover_sync_running = false
	if total_ok > 0:
		EvtBus.chart_metadata_updated.emit("")
	EvtBus.notify("后台封面补充完成（成功 %d 张，失败 %d 张）", Callable(), [total_ok, total_failed])
	GLogger.info("后台封面补充完成: 成功=%d 失败=%d" % [total_ok, total_failed], "ResourceManager")

## 后台封面 worker：从共享队列取下一张封面分组下载
func _background_cover_worker(groups: Array, state: Dictionary) -> void:
	while true:
		var idx := int(state["next"])
		if idx >= groups.size():
			break
		state["next"] = idx + 1
		var group: Dictionary = groups[idx]
		var res: Dictionary = await _sync_cover_group(group)
		state["ok"] = int(state["ok"]) + int(res.get("ok", 0))
		state["failed"] = int(state["failed"]) + int(res.get("failed", 0))
		state["done"] = int(state["done"]) + 1

## 下载一张封面并复制到该封面哈希对应的所有本地谱面目录
func _sync_cover_group(group: Dictionary) -> Dictionary:
	var targets: Dictionary = group.get("targets", {})
	if targets.is_empty():
		return {"ok": 0, "failed": 0}
	if ServiceHub.net == null or not ServiceHub.net.is_online or ServiceHub.fs == null:
		return {"ok": 0, "failed": targets.size()}
	var data: Dictionary = group.get("data", {})
	var chart_hash := str(group.get("chart_hash", ""))
	var cover_url := CoverUrl.from_chart(ServiceHub.net.server_url, chart_hash, data)
	if cover_url.is_empty():
		return {"ok": 0, "failed": targets.size()}
	var prepared: Array = []
	for chart_key_variant in targets:
		var chart_key := str(chart_key_variant)
		var target: Dictionary = targets[chart_key_variant]
		var chart_dir := str(target.get("chart_dir", ""))
		if chart_dir.is_empty() or chart_dir.begins_with("res://"):
			chart_dir = ServiceHub.fs.ensure_writable_chart_folder(chart_key)
		if chart_dir.is_empty():
			continue
		prepared.append({"chart_key": chart_key, "chart_dir": chart_dir})
	if prepared.is_empty():
		return {"ok": 0, "failed": 0}
	var first_path := str(prepared[0]["chart_dir"]).path_join("cover.jpg")
	var download: Dictionary = {"ok": false}
	var cached_cover := HttpImageLoader.get_cache_file(cover_url)
	if not cached_cover.is_empty():
		var cached_src := FileAccess.open(cached_cover, FileAccess.READ)
		if cached_src != null:
			var cached_bytes := cached_src.get_buffer(cached_src.get_length())
			cached_src.close()
			var wf := FileAccess.open(first_path, FileAccess.WRITE)
			if wf != null:
				wf.store_buffer(cached_bytes)
				wf.close()
				download = {"ok": true}
	if not download.get("ok", false):
		download = await _download_file(cover_url, first_path, 0, 3,
			Callable(), Callable(), DownloadStage.COVER)
	if not download.get("ok", false):
		GLogger.warning("后台封面下载失败: chart=%s url=%s error=%s" % [
			chart_hash, cover_url, str(download.get("error", ""))], "ResourceManager")
		return {"ok": 0, "failed": prepared.size()}
	var ok_count := 0
	var failed_count := 0
	var first_bytes := PackedByteArray()
	var first_file := FileAccess.open(first_path, FileAccess.READ)
	if first_file != null:
		first_bytes = first_file.get_buffer(first_file.get_length())
		first_file.close()
	var cover_hash := str(data.get("coverHash", ""))
	var raw_cover_url := str(data.get("coverUrl", ""))
	var cache_only := ServiceHub.fs.get_cover_save_location() == FileSystemManager.COVER_SAVE_LOCATION_CACHE_ONLY
	var shared_final := ""
	for target_variant in prepared:
		var target: Dictionary = target_variant
		var chart_key := str(target["chart_key"])
		var dest := str(target["chart_dir"]).path_join("cover.jpg")
		var source_path := dest
		if cache_only:
			if shared_final.is_empty():
				shared_final = ServiceHub.fs.apply_cover_storage_policy(chart_key, chart_hash,
					cover_hash, raw_cover_url, first_path)
				if shared_final.is_empty():
					shared_final = first_path
			source_path = shared_final
		else:
			if dest != first_path:
				if first_bytes.is_empty():
					failed_count += 1
					continue
				var wf := FileAccess.open(dest, FileAccess.WRITE)
				if wf == null:
					failed_count += 1
					continue
				wf.store_buffer(first_bytes)
				wf.close()
		var final_path := ServiceHub.fs.apply_cover_storage_policy(chart_key, chart_hash,
			cover_hash, raw_cover_url, source_path)
		if final_path.is_empty():
			final_path = source_path
		if ServiceHub.fs.update_chart_cover_path(chart_key, final_path):
			ok_count += 1
		else:
			failed_count += 1
	return {"ok": ok_count, "failed": failed_count}

## 构建本地谱面 hash -> [folder_name] 映射：同一 hash 的多份目录都会写入刷新结果
func _build_local_chart_hash_map() -> Dictionary:
	var local_by_hash: Dictionary = {}
	var index: Dictionary = ServiceHub.fs.get_charts_index()
	for folder_name in index:
		var meta: ChartMetadata = index[folder_name]
		if meta == null:
			continue
		for hash_value in [meta.file_hash, meta.hash, meta.midi_id]:
			var hash_key := str(hash_value).strip_edges().to_lower()
			if hash_key.is_empty():
				continue
			var keys: Array = local_by_hash.get(hash_key, [])
			if not keys.has(folder_name):
				keys.append(folder_name)
				local_by_hash[hash_key] = keys
	return local_by_hash

## 元数据刷新后封面发生变化时，按新的内容寻址 URL 重新拉取本地 cover.jpg
func _refresh_chart_cover(hash_key: String, data: Dictionary, updated: Dictionary) -> bool:
	var chart_dir := str(updated.get("chart_dir", ""))
	if chart_dir.is_empty():
		GLogger.warning("封面刷新跳过: 谱面目录为空 hash=%s" % hash_key, "ResourceManager")
		return false
	if chart_dir.begins_with("res://"):
		if ServiceHub.fs == null:
			return false
		var writable: String = ServiceHub.fs.ensure_writable_chart_folder(chart_dir.get_file())
		if writable.is_empty():
			GLogger.error("封面刷新失败: 无法准备可写谱面目录 hash=%s dir=%s" % [hash_key, chart_dir], "ResourceManager")
			return false
		chart_dir = writable
	var cover_url := CoverUrl.from_chart(ServiceHub.net.server_url, hash_key, data)
	if cover_url.is_empty():
		GLogger.warning("封面刷新跳过: 无法生成封面地址 hash=%s" % hash_key, "ResourceManager")
		return false
	var cover_path := chart_dir.path_join("cover.jpg")
	var result: Dictionary = {"ok": false}
	var cached_cover := HttpImageLoader.get_cache_file(cover_url)
	if not cached_cover.is_empty():
		# 在线缓存已有该封面（商店等界面下载过）：直接复制到歌曲目录，避免重复联网
		var cached_src := FileAccess.open(cached_cover, FileAccess.READ)
		if cached_src != null:
			var cached_bytes := cached_src.get_buffer(cached_src.get_length())
			cached_src.close()
			var wf := FileAccess.open(cover_path, FileAccess.WRITE)
			if wf != null:
				wf.store_buffer(cached_bytes)
				wf.close()
				result = {"ok": true}
	if not result.get("ok", false):
		result = await _download_file(cover_url, cover_path, 0, 2,
			Callable(), Callable(), DownloadStage.COVER)
	if not result.get("ok", false):
		GLogger.warning("封面刷新下载失败: hash=%s error=%s" % [hash_key, str(result.get("error", ""))], "ResourceManager")
		return false
	var chart_key := str(updated.get("chart_key", ""))
	if ServiceHub.fs == null:
		return false
	var final_cover := ServiceHub.fs.apply_cover_storage_policy(chart_key, hash_key,
		str(data.get("coverHash", "")), str(data.get("coverUrl", "")), cover_path)
	if final_cover.is_empty():
		final_cover = cover_path
	if not ServiceHub.fs.update_chart_cover_path(chart_key, final_cover):
		GLogger.error("封面刷新失败: 无法记录封面路径 hash=%s" % hash_key, "ResourceManager")
		return false
	return true

## 下载 MIDI 到本地
## on_progress: 可选进度回调 Callable(stage: int, percent: float)——阶段见 DownloadStage，
##               percent < 0 表示该阶段无字节进度（仅阶段文案）。主线程定时调用，需保持轻量。
## hint: 可选列表项预取字段（ChartResponse 全量：fileSize/hasCover/songName/difficulty，
##        另含人声四键 hasVocal/vocalSize/vocalFormat/vocalUrl）。
##        四键齐全时走**并行流程**（元数据/MIDI/封面同时发起，省一次元数据 TTFB；
##        人声在有且设置开启时第四路并行）；否则回退串行流程（元数据前置）。
##        商店入口传 hint，其他调用方可不传。
## 返回 {"ok": bool, "error": String}
func download_chart(chart_hash: String, on_progress: Callable = Callable(),
		hint: Dictionary = {}) -> Dictionary:
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return {"ok": false, "error": "offline"}
	if chart_hash.is_empty():
		GLogger.warning("下载谱面跳过: hash 为空", "ResourceManager")
		return {"ok": false, "error": "hash_empty"}
	
	var safe_hash := _sanitize_hash(chart_hash)
	if safe_hash.is_empty():
		GLogger.error("下载谱面失败: hash 非法 %s" % chart_hash, "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "invalid_hash"}
	
	_download_states[chart_hash] = DownloadState.DOWNLOADING

	if _hint_is_valid(hint):
		return await _download_chart_parallel(chart_hash, safe_hash, on_progress, hint)
	return await _download_chart_sequential(chart_hash, safe_hash, on_progress)

## 并行下载路径：元数据/MIDI/封面互不依赖同时发起，人声（可选）第四路并行后 join。
## 前置条件：hint 四键齐全（fileSize/hasCover/songName/difficulty）——目录可先行建立，
## MIDI 的期望大小与封面的有无也不必等元数据。人声四键（hasVocal/vocalSize/vocalFormat/vocalUrl）
## 随 hint 附带：设置开启且有 vocal 时并行下载，失败不阻塞整体流程。
func _download_chart_parallel(chart_hash: String, safe_hash: String,
		on_progress: Callable, hint: Dictionary) -> Dictionary:
	var base_url := ServiceHub.net.server_url
	var meta_url := "%s/api/charts/%s" % [base_url, safe_hash]
	var midi_url := "%s/media/charts/%s.mid" % [base_url, safe_hash]
	# 封面地址走内容寻址 coverUrl（hint 由商店列表项透传）：同图同 URL、换图换 URL，
	# 并行下载在元数据回来之前就能发请求；老服务端缺该字段时回退裸旧端点。
	var cover_url := CoverUrl.from_chart(base_url, safe_hash, hint)

	# 1. 先用 hint 建目录。目录名仅人类可读：FileSystemManager 按 info.json 的
	#    hash 字段识别目录（_hash_to_folder），songName 变化不影响映射
	var hint_folder := _folder_name_for(safe_hash, hint)
	var folder_name := _existing_download_folder(safe_hash)
	if folder_name.is_empty():
		folder_name = hint_folder
	var chart_dir := FileSystemManager.CHARTS_DIR.path_join(folder_name)
	var mkdir_err := DirAccess.make_dir_recursive_absolute(chart_dir)
	if mkdir_err != OK:
		GLogger.error("下载谱面失败: 无法创建目录 %s (err=%d)" % [chart_dir, mkdir_err], "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "mkdir_failed"}
	var created_files: Array[String] = []
	var cover_path := chart_dir.path_join("cover.jpg")
	var midi_path := chart_dir.path_join("song.mid")
	var preexisting_midi := FileAccess.file_exists(midi_path)
	var preexisting_cover := FileAccess.file_exists(cover_path)
	var preexisting_vocal := false

	# 2. 三路同时发起（均为语句形式 Callable 启动 + 信箱回调回收结果，
	#    见下方 _fetch_metadata / _on_*_downloaded 注释）
	_report_progress(on_progress, DownloadStage.METADATA, -1.0)
	_meta_done = false
	_meta_result = {"ok": false, "error": "not_started"}
	Callable(self, "_fetch_metadata").call(meta_url, Callable(self, "_on_metadata_downloaded"))

	var cover_needed := bool(hint.get("hasCover", false))
	_cover_done = not cover_needed
	if cover_needed:
		if _try_cover_from_cache(cover_url, cover_path):
			_cover_result = {"ok": true}
			_cover_done = true
		else:
			Callable(self, "_download_file").call(cover_url, cover_path, 0, 3,
				Callable(self, "_on_cover_downloaded"), on_progress, DownloadStage.COVER)

	_midi_done = false
	_midi_result = {"ok": false, "error": "not_started"}
	_report_download(safe_hash)  # beacon 与文件下载并行，不等待
	Callable(self, "_download_file").call(midi_url, midi_path,
		int(hint.get("fileSize", 0)), 3,
		Callable(self, "_on_midi_downloaded"), on_progress, DownloadStage.MIDI)

	# 2.5 人声（可选第四路，2026-10-24）：设置开启且 hint 表明有 vocal 才发起。
	#     与封面同策略——失败不阻塞整体流程（本地可玩，只是没人声）。
	#     vocalFormat 为空（脏数据）时跳过：无法推定本地文件名 vocal.<ext>
	var vocal_needed := _vocal_download_enabled() and bool(hint.get("hasVocal", false))
	var vocal_format := str(hint.get("vocalFormat", ""))
	var vocal_path := ""
	if vocal_needed and vocal_format.is_empty():
		vocal_needed = false
		GLogger.warning("有 vocal 但 vocalFormat 为空，跳过人声下载: hash=%s" % safe_hash, "ResourceManager")
	_vocal_done = not vocal_needed
	if vocal_needed:
		vocal_path = chart_dir.path_join("vocal.%s" % vocal_format)
		preexisting_vocal = FileAccess.file_exists(vocal_path)
		# 人声地址走 VocalUrl（hint 由商店列表项透传）：优先服务端内容寻址 vocalUrl
		# ——路径带真实扩展名，边缘才能缓存；老服务端缺该字段时回退旧端点。
		var vocal_url := VocalUrl.from_chart(base_url, safe_hash, hint)
		Callable(self, "_download_file").call(vocal_url, vocal_path,
			int(hint.get("vocalSize", 0)), 3,
			Callable(self, "_on_vocal_downloaded"), on_progress, DownloadStage.VOCAL)

	# 3. join 四路：先判断后轮询，任一先完成都不会漏等待（信箱见成员变量区）
	while not (_meta_done and _midi_done and _cover_done and _vocal_done):
		await get_tree().create_timer(0.05).timeout

	# 只登记本次新建的文件，失败时不能删除复用的旧文件
	if _midi_result.get("ok", false) and not preexisting_midi:
		created_files.append(midi_path)
	if cover_needed and _cover_result.get("ok", false) and not preexisting_cover:
		created_files.append(cover_path)
	if vocal_needed and _vocal_result.get("ok", false) and not preexisting_vocal:
		created_files.append(vocal_path)

	# 4. 元数据失败 → 清理（三路均已收尾，无文件写入竞态）
	if not _meta_result.get("ok", false):
		return _fail_download(chart_hash, chart_dir, created_files,
			"metadata_fetch_failed: %s" % str(_meta_result.get("error", "")))
	var chart_data: Dictionary = _meta_result.get("data", {})

	# 元数据与 hint 的 songName/difficulty 不一致（极端脏数据）：目录名保持已建版本
	# （识别靠 info.json hash），仅 warning；info.json 内容以元数据为准
	var meta_folder := _folder_name_for(safe_hash, chart_data)
	if meta_folder != hint_folder:
		GLogger.warning("hint 与元数据目录名不一致: hint=%s meta=%s (保留 %s)" % [
			hint_folder, meta_folder, folder_name], "ResourceManager")

	if not _midi_result.get("ok", false):
		return _fail_download(chart_hash, chart_dir, created_files,
			"midi_download_failed: %s" % str(_midi_result.get("error", "")))

	if cover_needed and not _cover_result.get("ok", false):
		# 封面下载失败不阻塞整体流程
		GLogger.warning("封面下载失败: hash=%s error=%s" % [safe_hash, str(_cover_result.get("error", ""))], "ResourceManager")
	if vocal_needed and not _vocal_result.get("ok", false):
		# 人声下载失败不阻塞整体流程（与封面同策略）
		GLogger.warning("人声下载失败: hash=%s error=%s" % [safe_hash, str(_vocal_result.get("error", ""))], "ResourceManager")

	return await _finalize_download(chart_hash, chart_data, chart_dir, created_files, on_progress)

## 串行下载路径（回退）：无列表项上下文时元数据前置，再并行下载封面/MIDI。
## 保留给非商店入口（如未来的人声/其他调用方）与 hint 不完整时使用。
func _download_chart_sequential(chart_hash: String, safe_hash: String,
		on_progress: Callable) -> Dictionary:
	# 1. 获取元数据
	_report_progress(on_progress, DownloadStage.METADATA, -1.0)
	var meta_url := "%s/api/charts/%s" % [ServiceHub.net.server_url, safe_hash]
	var meta_result := await ServiceHub.net._request("GET", meta_url, null)
	if not meta_result.get("ok", false):
		GLogger.error("下载谱面失败: 元数据获取失败 hash=%s status=%d error=%s" % [safe_hash, int(meta_result.get("status", 0)), str(meta_result.get("error", ""))], "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "metadata_fetch_failed: %s" % str(meta_result.get("error", ""))}
	
	var chart_data: Dictionary = meta_result.data

	# 2. 构建本地文件夹路径并确保目录存在（已有同 hash 目录则复用，避免重复目录）
	var folder_name := _existing_download_folder(safe_hash)
	if folder_name.is_empty():
		folder_name = _folder_name_for(safe_hash, chart_data)
	var chart_dir := FileSystemManager.CHARTS_DIR.path_join(folder_name)
	var mkdir_err := DirAccess.make_dir_recursive_absolute(chart_dir)
	if mkdir_err != OK:
		GLogger.error("下载谱面失败: 无法创建目录 %s (err=%d)" % [chart_dir, mkdir_err], "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "mkdir_failed"}
	# 记录本次新建的文件，下载失败时清理（复用旧目录时不能删旧文件）
	var created_files: Array[String] = []
	var cover_path := chart_dir.path_join("cover.jpg")
	var midi_path := chart_dir.path_join("song.mid")
	var preexisting_cover := FileAccess.file_exists(cover_path)
	var preexisting_midi := FileAccess.file_exists(midi_path)
	var preexisting_vocal := false

	# 3. 封面与 MIDI 并行下载（互不依赖；封面失败不阻塞整体流程）
	var cover_needed := bool(chart_data.get("hasCover", false))
	_cover_done = not cover_needed
	if cover_needed:
		# 封面地址走内容寻址 coverUrl：串行路径没有列表项 hint，URL 来自刚取回的元数据；
		# 换图必换 URL，不会把边缘旧图存成本地 cover.jpg。
		var cover_url := CoverUrl.from_chart(ServiceHub.net.server_url, safe_hash, chart_data)
		if _try_cover_from_cache(cover_url, cover_path):
			_cover_result = {"ok": true}
			_cover_done = true
		else:
			# ⚠️ 必须用**语句形式**调用（丢弃返回值）：把协程状态对象
			# （GDScriptFunctionState）赋值给变量会触发引擎运行时错误
			# "Trying to call an async function without await"（gdscript_vm.cpp
			# 对 call_ret 且返回协程对象的检查）。下载结果经 on_done 回调回收。
			Callable(self, "_download_file").call(cover_url, cover_path, 0, 3,
				Callable(self, "_on_cover_downloaded"), on_progress, DownloadStage.COVER)

	# 3.5 人声（可选，2026-10-24）：设置开启且元数据表明有 vocal 时与封面并联发起。
	#     与封面同策略——失败不阻塞整体流程；vocalFormat 为空（脏数据）时跳过
	var vocal_needed := _vocal_download_enabled() and bool(chart_data.get("hasVocal", false))
	var vocal_format := str(chart_data.get("vocalFormat", ""))
	var vocal_path := ""
	if vocal_needed and vocal_format.is_empty():
		vocal_needed = false
		GLogger.warning("有 vocal 但 vocalFormat 为空，跳过人声下载: hash=%s" % safe_hash, "ResourceManager")
	_vocal_done = not vocal_needed
	if vocal_needed:
		vocal_path = chart_dir.path_join("vocal.%s" % vocal_format)
		preexisting_vocal = FileAccess.file_exists(vocal_path)
		# 串行路径没有列表项 hint，URL 来自刚取回的元数据；同样走 VocalUrl。
		var vocal_url := VocalUrl.from_chart(ServiceHub.net.server_url, safe_hash, chart_data)
		Callable(self, "_download_file").call(vocal_url, vocal_path,
			int(chart_data.get("vocalSize", 0)), 3,
			Callable(self, "_on_vocal_downloaded"), on_progress, DownloadStage.VOCAL)

	# 4. 下载 MIDI：走可缓存媒体路径 /media/charts/{hash}.mid（CF 边缘命中 ~2s），
	#    计数用并行 beacon 上报（不等待、失败静默）
	var midi_url := "%s/media/charts/%s.mid" % [ServiceHub.net.server_url, safe_hash]
	_report_download(safe_hash)
	var midi_result: Dictionary = await _download_file(midi_url, midi_path,
		int(chart_data.get("fileSize", 0)), 3, Callable(), on_progress, DownloadStage.MIDI)

	# 等封面收尾再处理 MIDI 成败（避免失败清理目录与封面写入竞态）。
	# _cover_done 先判断后等待：封面即使先于 MIDI 完成也不会漏等待。
	while not _cover_done:
		await get_tree().create_timer(0.05).timeout
	# 人声同理：收尾后再做失败清理（vocal.<ext> 写入与目录删除不能竞态）
	while not _vocal_done:
		await get_tree().create_timer(0.05).timeout
	if cover_needed:
		if _cover_result.get("ok", false):
			if not preexisting_cover:
				created_files.append(cover_path)
		else:
			# 封面下载失败不阻塞整体流程
			GLogger.warning("封面下载失败: hash=%s error=%s" % [safe_hash, str(_cover_result.get("error", ""))], "ResourceManager")
	if vocal_needed:
		if _vocal_result.get("ok", false):
			if not preexisting_vocal:
				created_files.append(vocal_path)
		else:
			# 人声下载失败不阻塞整体流程（与封面同策略）
			GLogger.warning("人声下载失败: hash=%s error=%s" % [safe_hash, str(_vocal_result.get("error", ""))], "ResourceManager")

	if not midi_result.get("ok", false):
		return _fail_download(chart_hash, chart_dir, created_files, "midi_download_failed: %s" % str(midi_result.get("error", "")))
	if not preexisting_midi:
		created_files.append(midi_path)

	return await _finalize_download(chart_hash, chart_data, chart_dir, created_files, on_progress)

## 下载**自己上传的草稿**到本地曲库（需求 R6：「未下载到本地的草稿」按钮从删除改为下载）。
## 与商店下载的区别只有数据源与鉴权：
##   - 元数据 GET /api/drafts/{hash}（需 Bearer，草稿是私有资源）
##   - MIDI GET /api/drafts/{hash}/midi（需 Bearer，no-store）
##   - 人声 GET /api/drafts/{hash}/vocal（需 Bearer）：草稿人声始终下载——它是玩家自己传的，
##     不受「商店人声下载开关」约束（关掉商店人声语不影响自己想拿回自己的草稿）
##   - 封面走公开共享池 /media/covers/...（内容寻址，无需鉴权）
## 收尾复用 _finalize_download：草稿 DTO 的键名刻意与 ChartResponse 对齐，
## _build_local_json 因此不需要第二份映射。
## ⚠ 落盘时**不**把 DRAFT 写进 info.json：谱面状态机只有四个值
## （ChartStatus），塞第五个会波及 ChartDB / DataMGR / 各 View。
## 草稿谱面的成绩不上传由 ScoreManager 的草稿闸门保证（见 has_draft_hash）。
## 返回 {"ok": bool, "error": String}
func download_draft(chart_hash: String, on_progress: Callable = Callable()) -> Dictionary:
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return {"ok": false, "error": "not_logged_in"}
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return {"ok": false, "error": "offline"}
	var safe_hash := _sanitize_hash(chart_hash)
	if safe_hash.is_empty():
		GLogger.error("下载草稿失败: hash 非法 %s" % chart_hash, "ResourceManager")
		return {"ok": false, "error": "invalid_hash"}
	if not await ServiceHub.auth.ensure_valid_token():
		return {"ok": false, "error": "token_expired"}

	var token: String = ServiceHub.auth.current_user.access_token
	var auth_headers := PackedStringArray(["Authorization: Bearer %s" % token])
	var base_url := ServiceHub.net.server_url

	_download_states[chart_hash] = DownloadState.DOWNLOADING

	# 1. 元数据（草稿接口，带鉴权）
	_report_progress(on_progress, DownloadStage.METADATA, -1.0)
	var meta_url := "%s/api/drafts/%s" % [base_url, safe_hash]
	var meta_result: Dictionary = await ServiceHub.net._request(
		"GET", meta_url, null, auth_headers)
	if not meta_result.get("ok", false):
		GLogger.error("下载草稿失败: 元数据获取失败 hash=%s status=%d error=%s" % [safe_hash, int(meta_result.get("status", 0)), str(meta_result.get("error", ""))], "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "metadata_fetch_failed: %s" % str(meta_result.get("error", ""))}
	var draft_data_raw: Variant = meta_result.get("data")
	if not draft_data_raw is Dictionary:
		GLogger.error("下载草稿失败: 元数据格式无效 hash=%s" % safe_hash, "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "metadata_invalid"}
	var draft_data: Dictionary = draft_data_raw

	# 2. 建目录（已有同 hash 目录则复用；识别靠 info.json 的 hash）
	var folder_name := _existing_download_folder(safe_hash)
	if folder_name.is_empty():
		folder_name = _folder_name_for(safe_hash, draft_data)
	var chart_dir := FileSystemManager.CHARTS_DIR.path_join(folder_name)
	var mkdir_err := DirAccess.make_dir_recursive_absolute(chart_dir)
	if mkdir_err != OK:
		GLogger.error("下载草稿失败: 无法创建目录 %s (err=%d)" % [chart_dir, mkdir_err], "ResourceManager")
		_download_states[chart_hash] = DownloadState.FAILED
		return {"ok": false, "error": "mkdir_failed"}

	var created_files: Array[String] = []
	var midi_path := chart_dir.path_join("song.mid")
	var cover_path := chart_dir.path_join("cover.jpg")
	var preexisting_midi := FileAccess.file_exists(midi_path)
	var preexisting_cover := FileAccess.file_exists(cover_path)

	# 3. MIDI（草稿端点，带鉴权）
	var midi_url := "%s/api/drafts/%s/midi" % [base_url, safe_hash]
	var midi_result: Dictionary = await _download_file(midi_url, midi_path,
		int(draft_data.get("fileSize", 0)), 3, Callable(), on_progress, DownloadStage.MIDI,
		auth_headers)
	if not midi_result.get("ok", false):
		return _fail_download(chart_hash, chart_dir, created_files,
			"midi_download_failed: %s" % str(midi_result.get("error", "")))
	if not preexisting_midi:
		created_files.append(midi_path)

	# 4. 封面（公开共享池，无需鉴权）：失败不阻塞（本地可玩，只是没图）
	if bool(draft_data.get("hasCover", false)):
		# ⚠ 第二个参数是**封面内容哈希**（coverHash），不是谱面 hash——
		# 它是 from_chart 里 coverUrl 缺失时兜底拼 /api/charts/{coverHash}/cover 用的。
		# 草稿 DTO 恒带 coverUrl（共享池内容寻址），所以实际走的是第一条分支。
		var cover_url := CoverUrl.from_chart(base_url, str(draft_data.get("coverHash", "")), draft_data)
		if not cover_url.is_empty():
			var cover_result: Dictionary = await _download_file(cover_url, cover_path, 0, 2,
				Callable(), on_progress, DownloadStage.COVER)
			if cover_result.get("ok", false):
				if not preexisting_cover:
					created_files.append(cover_path)
			else:
				GLogger.warning("草稿封面下载失败: hash=%s error=%s" % [
					safe_hash, str(cover_result.get("error", ""))], "ResourceManager")

	# 5. 人声（草稿端点，带鉴权）：失败不阻塞（与商店同策略）
	var vocal_format := str(draft_data.get("vocalFormat", ""))
	if bool(draft_data.get("hasVocal", false)) and not vocal_format.is_empty():
		var vocal_path := chart_dir.path_join("vocal.%s" % vocal_format)
		var preexisting_vocal := FileAccess.file_exists(vocal_path)
		var vocal_url := "%s/api/drafts/%s/vocal" % [base_url, safe_hash]
		var vocal_result: Dictionary = await _download_file(vocal_url, vocal_path,
			int(draft_data.get("vocalSize", 0)), 3, Callable(), on_progress,
			DownloadStage.VOCAL, auth_headers)
		if vocal_result.get("ok", false):
			if not preexisting_vocal:
				created_files.append(vocal_path)
		else:
			GLogger.warning("草稿人声下载失败: hash=%s error=%s" % [
				safe_hash, str(vocal_result.get("error", ""))], "ResourceManager")

	# 6. 写 info.json + 刷新索引（与商店下载同一条收尾链路）
	return await _finalize_download(chart_hash, draft_data, chart_dir, created_files, on_progress)

## 草稿 MIDI 地址（客户端「下载」草稿用的端点，与 create 时同构）
func get_draft_midi_url(chart_hash: String) -> String:
	if ServiceHub.net == null or ServiceHub.net.server_url.is_empty():
		return ""
	return "%s/api/drafts/%s/midi" % [ServiceHub.net.server_url, chart_hash.uri_encode()]

## 下载收尾（并行/串行路径共用）：写 info.json + 刷新本地曲库索引
func _finalize_download(chart_hash: String, chart_data: Dictionary, chart_dir: String,
		created_files: Array, on_progress: Callable) -> Dictionary:
	# 5. 写入元数据 JSON（白名单结构，匹配 ChartNormalizer / ChartDb 派生）
	_report_progress(on_progress, DownloadStage.JSON, -1.0)
	var json_data := _build_local_json(chart_data)
	# 类型清理：整数 float → int，字符串字段 null → ""
	ChartNormalizer.cleanup_types_recursive(json_data)
	var json_path := chart_dir.path_join("info.json")
	var json_existed := FileAccess.file_exists(json_path)
	var json_content := JSON.stringify(json_data, "\t", false)
	var f := FileAccess.open(json_path, FileAccess.WRITE)
	if f == null:
		GLogger.error("写入 info.json 失败: path=%s err=%d" % [json_path, FileAccess.get_open_error()], "ResourceManager")
		return _fail_download(chart_hash, chart_dir, created_files, "json_write_failed")
	if not json_existed:
		created_files.append(json_path)
	f.store_string(json_content)
	f.close()
	_cleanup_stale_chart_media(chart_dir, chart_data)
	
	# 6. 刷新 FileSystemManager 索引：只增量刷这一个目录。
	# 全量 rescan 会清空重建全部索引、重扫皮肤/特效/音源/背景，还要等整个曲库的
	# 后台校验跑完才算收尾——单首要白等一秒多，批量下载时这笔开销会逐首累积
	_report_progress(on_progress, DownloadStage.RESCAN, -1.0)
	if ServiceHub.fs:
		var folder_name := chart_dir.get_file()
		await ServiceHub.fs.refresh_chart_folders([folder_name])
		# 兜底：文件既已落盘就直接登记反向索引，不再把状态判定绑在扫描时序上
		ServiceHub.fs.register_chart_hash(chart_hash, folder_name)
		# 按「封面保存位置」同步在线缓存/歌曲目录并按需迁移
		var downloaded_cover := chart_dir.path_join("cover.jpg")
		if FileAccess.file_exists(downloaded_cover):
			var policy_hash := str(chart_data.get("hash", chart_hash))
			var final_cover := ServiceHub.fs.apply_cover_storage_policy(folder_name, policy_hash,
				str(chart_data.get("coverHash", "")), str(chart_data.get("coverUrl", "")), downloaded_cover)
			if not final_cover.is_empty() and final_cover != downloaded_cover:
				ServiceHub.fs.update_chart_cover_path(folder_name, final_cover)
		# 曲库数据层跟着重建（与单文件导入后走的是同一条链路；批量下载时防抖成一次）
		_schedule_data_reload()

	_download_states[chart_hash] = DownloadState.DOWNLOADED
	invalidate_local_vocal_cache()
	GLogger.info("谱面下载完成: %s" % str(chart_data.get("hash", "")), "ResourceManager")
	return {"ok": true}

## 下载成功后清理不再属于本次谱面数据的旧封面/旧格式人声文件，避免复用旧目录时残留
func _cleanup_stale_chart_media(chart_dir: String, chart_data: Dictionary) -> void:
	var dir := DirAccess.open(chart_dir)
	if dir == null:
		return
	var has_cover := bool(chart_data.get("hasCover", false))
	var has_vocal := bool(chart_data.get("hasVocal", false))
	var keep_vocal := ""
	if has_vocal:
		var vocal_format := str(chart_data.get("vocalFormat", "")).to_lower()
		if not vocal_format.is_empty():
			keep_vocal = "vocal." + vocal_format
	var cover_jpg_ready := FileAccess.file_exists(chart_dir.path_join("cover.jpg"))
	for file_name in dir.get_files():
		var lower := file_name.to_lower()
		if lower.begins_with("vocal.") and not lower.ends_with(".part") and not lower.ends_with(".tmp"):
			var drop_vocal := not has_vocal
			if not drop_vocal and not keep_vocal.is_empty() and lower != keep_vocal \
					and FileAccess.file_exists(chart_dir.path_join(keep_vocal)):
				drop_vocal = true
			if drop_vocal:
				DirAccess.remove_absolute(chart_dir.path_join(file_name))
		elif lower.begins_with("cover.") and (lower.ends_with(".jpg") or lower.ends_with(".jpeg") \
				or lower.ends_with(".png") or lower.ends_with(".webp")):
			if not has_cover or (cover_jpg_ready and lower != "cover.jpg"):
				DirAccess.remove_absolute(chart_dir.path_join(file_name))

## 目录名里 difficulty 段的缺省值。
## 服务端自迁移 20261028120713_RemoveChartDifficulty 起已无 Difficulty 字段
## （ChartResponse 不再下发 `difficulty`，见后端 ChartDtos.cs），所以这条兜底是常态而非例外。
const FOLDER_DIFFICULTY_FALLBACK := "Normal"

## hint 有效性：四键齐全才允许三请求并行（目录先行建立 + MIDI 期望大小已知）。
## songName 允许空串（按 has() 判断而非真值——空串是合法谱面名）
func _hint_is_valid(hint: Dictionary) -> bool:
	return hint.has("fileSize") and hint.has("hasCover") \
		and hint.has("songName") and hint.has("difficulty")

## 取目录名里的 difficulty 段：**空串与缺失一律回落 FOLDER_DIFFICULTY_FALLBACK**。
## 历史坑（2026-12-07 实测）：hint 侧曾写 get("difficulty", "")，服务端又不发该字段，
## 于是商店下载建出 `{hash}_{song}_`（结尾下划线），而元数据/串行路径用 "Normal" 建出
## `{hash}_{song}_Normal` —— 同一谱面因入口不同落进两个目录。目录名虽只是人类可读标识
## （识别靠 info.json 的 hash），但两个目录会让「删除→重下」换目录名，进而暴露封面路径
## 记忆的失效漏洞。这里统一口径，让两条路径必然得到同一个目录名。
func _folder_difficulty(chart_data: Dictionary) -> String:
	var raw := str(chart_data.get("difficulty", ""))
	if raw.is_empty():
		raw = FOLDER_DIFFICULTY_FALLBACK
	return _sanitize_folder_name(raw)

## 由 chart 数据派生本地目录名（并行路径用 hint、串行路径用元数据，同一函数保证一致）
## 下载前查找本地已有的同 hash 目录，存在则复用
func _existing_download_folder(safe_hash: String) -> String:
	if ServiceHub.fs == null:
		return ""
	return str(ServiceHub.fs.find_local_chart_folder_by_hash(safe_hash))

func _folder_name_for(safe_hash: String, chart_data: Dictionary) -> String:
	var song_name := _sanitize_folder_name(str(chart_data.get("songName", "unknown")))
	var difficulty := _folder_difficulty(chart_data)
	return "%s_%s_%s" % [safe_hash, song_name, difficulty]

## 校验下载 hash 是否可安全用于本地路径（仅允许 URL-safe 字符，拒绝分隔符/点号/控制字符）
func _sanitize_hash(chart_hash: String) -> String:
	if chart_hash.is_empty() or chart_hash.length() > 128:
		return ""
	for c in chart_hash:
		var code := c.unicode_at(0)
		var is_alnum := (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		if not is_alnum and c != "_" and c != "-":
			return ""
	return chart_hash

## 下载失败清理：删除本次已写入的部分文件；目录为空时一并删除
func _fail_download(chart_hash: String, chart_dir: String, created_files: Array, error_msg: String) -> Dictionary:
	for file_path in created_files:
		if FileAccess.file_exists(file_path):
			DirAccess.remove_absolute(file_path)
	# 清理下载中间产物（.part/.part.tmp），否则非空目录删除会失败、留下垃圾目录
	DirAccess.remove_absolute(chart_dir.path_join("song.mid.part"))
	DirAccess.remove_absolute(chart_dir.path_join("song.mid.part.tmp"))
	DirAccess.remove_absolute(chart_dir.path_join("cover.jpg.part"))
	DirAccess.remove_absolute(chart_dir.path_join("cover.jpg.part.tmp"))
	# 人声扩展名不固定（vocal.ogg/.wav/.mp3/.flac），按前缀扫描清理
	var fail_dir := DirAccess.open(chart_dir)
	if fail_dir != null:
		for part_file in fail_dir.get_files():
			if part_file.begins_with("vocal.") and \
					(part_file.ends_with(".part") or part_file.ends_with(".part.tmp")):
				DirAccess.remove_absolute(chart_dir.path_join(part_file))
	DirAccess.remove_absolute(chart_dir)  # 非空目录删除会失败，忽略
	GLogger.warning("下载失败并已清理残留: hash=%s dir=%s error=%s" % [chart_hash, chart_dir, error_msg], "ResourceManager")
	_download_states[chart_hash] = DownloadState.FAILED
	invalidate_local_vocal_cache()
	return {"ok": false, "error": error_msg}

## 构建本地 JSON 元数据（白名单结构，camelCase 键，对齐 ChartNormalizer / ChartDb 派生）
func _build_local_json(chart_data: Dictionary) -> Dictionary:
	return {
		"hash": str(chart_data.get("hash", "")),
		"uploaderId": str(chart_data.get("uploaderId", "")),
		"uploaderName": str(chart_data.get("uploaderName", "")),
		"uploaderAvatarUrl": str(chart_data.get("uploaderAvatarUrl", "")),
		"name": str(chart_data.get("title", "")),
		"desc": str(chart_data.get("description", "")),
		# MIG-1（2026-10-22）：服务端字段改名为 midiAuthor/midiAuthorUrl；
		# 本地 info.json 仍用旧键 artistName/artistUrl（ChartDb/MidiData 本地管线未变）
		"artistName": str(chart_data.get("midiAuthor", "")),
		"artistUrl": str(chart_data.get("midiAuthorUrl", "")),
		"coverHash": str(chart_data.get("coverHash", "")),
		# 2026-11-08：记下内容寻址 URL，供已下载谱面日后比对刷新——
		# 本地 cover.jpg 不会自动更新，重下或按此 URL 重拉才能换图。
		"coverUrl": str(chart_data.get("coverUrl", "")),
		"uploadedDate": str(chart_data.get("uploadedAt", "")),
		"approvedDate": str(chart_data.get("approvedAt", "")),
		"status": str(chart_data.get("status", "APPROVED")),
		"downloadCount": int(chart_data.get("downloadCount", 0)),
		# 服务端字段是 playCount/likeCount/dislikeCount；trialCount/upCount/downCount
		# 是旧命名，保留兜底（与 StoreView 的归一化口径一致）
		"trialCount": int(chart_data.get("playCount", chart_data.get("trialCount", 0))),
		"upCount": int(chart_data.get("likeCount", chart_data.get("upCount", 0))),
		"downCount": int(chart_data.get("dislikeCount", chart_data.get("downCount", 0))),
		"avgAccuracy": float(chart_data.get("avgAccuracy", 0.0)),
		"trackPresets": chart_data.get("trackPresets", []),
		# 嵌套 song/album 供 ChartNormalizer/ChartDb 派生读取；author 写入 song.author（不在顶层）
		"song": {
			"_id": str(chart_data.get("songId", "")),
			"name": str(chart_data.get("songName", "")),
			"author": str(chart_data.get("authorName", ""))
		},
		"album": {
			"_id": str(chart_data.get("albumId", "")),
			"name": str(chart_data.get("albumName", ""))
		}
	}

## 从 web 缓存复制封面到曲包：商店列表已经用同一个 URL 展示过这张图，
## 缓存字节即同一张封面，没必要再整张下一遍。
## 返回 true 表示封面已就位；false 表示缓存不可用，调用方自行发起下载
func _try_cover_from_cache(cover_url: String, cover_path: String) -> bool:
	var cached := HttpImageLoader.get_cache_file(cover_url)
	if cached.is_empty():
		return false
	return DirAccess.copy_absolute(cached, cover_path) == OK

## 下载二进制文件到本地路径（流式落盘 + 自适应超时 + 断点续传）
## on_done: 可选完成回调，供「即发即弃」式并行启动回收结果——语句形式调用协程
## 拿不到返回值（且引擎禁止把协程状态对象赋值给变量，见 download_chart 注释），
## 结果经此回调传出；直接 await 调用时回调同样触发（无害）。
## on_progress: 可选进度回调 Callable(stage, percent)，经 _download_file_impl 轮询上报；
## stage: 进度上报时标注的下载阶段（DownloadStage）
func _download_file(url: String, save_path: String, expected_size: int = 0,
		max_attempts: int = 3, on_done: Callable = Callable(),
		on_progress: Callable = Callable(), stage: int = DownloadStage.MIDI,
		headers_extra: PackedStringArray = PackedStringArray()) -> Dictionary:
	var result := await _download_file_impl(url, save_path, expected_size, max_attempts,
		on_progress, stage, headers_extra)
	if on_done.is_valid():
		on_done.call(result)
	return result

func _download_file_impl(url: String, save_path: String, expected_size: int, max_attempts: int,
		on_progress: Callable = Callable(), stage: int = DownloadStage.MIDI,
		headers_extra: PackedStringArray = PackedStringArray()) -> Dictionary:
	var part_path := save_path + ".part"
	var tmp_path := save_path + ".part.tmp"
	var attempt := 0
	while attempt < max_attempts:
		attempt += 1
		
		# 断点续传：从 .part 已落盘字节处继续（URL 内容寻址，旧片段永远有效）
		var resumed_from := 0
		if FileAccess.file_exists(part_path):
			resumed_from = _file_size(part_path)
		
		# 自适应超时：剩余字节按 100KB/s 保守估算 ×1.5 余量，封顶 300s。
		# MB 级文件走 CF 边缘命中时几秒完成，回源慢时也不至于被固定 60s 掐断
		var timeout := 60.0
		if expected_size > resumed_from:
			timeout = clampf((expected_size - resumed_from) / 100000.0 * 1.5, 60.0, 300.0)
		
		var headers := PackedStringArray()
		if resumed_from > 0:
			headers.append("Range: bytes=%d-" % resumed_from)
		# 鉴权头（草稿下载用）：必须在 Range 之后追加，两者可共存
		if not headers_extra.is_empty():
			for h in headers_extra:
				headers.append(h)
		
		if FileAccess.file_exists(tmp_path):
			DirAccess.remove_absolute(tmp_path)
		
		var http := HTTPRequest.new()
		add_child(http)
		http.timeout = timeout
		# Godot 的 download_file 以截断方式打开目标文件：206 片段先落临时文件，
		# 成功后再拼接进 .part，避免 Range 尾巴覆写文件头部
		http.download_file = tmp_path
		# 先上报一次阶段文案（percent=-1）：请求秒失败时 UI 也知道当前在下什么
		_report_progress(on_progress, stage, -1.0)
		var err := http.request(url, headers)
		if err != OK:
			http.queue_free()
			if attempt >= max_attempts:
				return {"ok": false, "error": "request_failed: %d" % err}
			continue

		# 等待完成：带进度回调时轮询上报（HTTPRequest 无进度信号），否则直接 await 信号
		var resp: Array
		if on_progress.is_valid():
			resp = await _await_completed_with_progress(http, on_progress, stage, expected_size, resumed_from)
		else:
			resp = await http.request_completed
		http.queue_free()
		var result_code = resp[0]
		var response_code = resp[1]
		
		if result_code != HTTPRequest.RESULT_SUCCESS:
			# 超时/连接失败：引擎已自动删除未完成的临时文件；保留 .part 下一轮续传
			if attempt >= max_attempts:
				return {"ok": false, "error": "download_failed: result=%d" % result_code}
			continue
		
		if response_code == 416:
			# .part 超出服务端范围：丢弃重新全量下载（内容寻址下不应发生）
			DirAccess.remove_absolute(part_path)
			if attempt >= max_attempts:
				return {"ok": false, "error": "http_416"}
			continue
		
		if response_code != 200 and response_code != 206:
			# 4xx 直接失败；5xx（边缘瞬时错误）可重试
			if response_code >= 500 and attempt < max_attempts:
				continue
			return {"ok": false, "error": "http_%d" % response_code}
		
		# 空响应（如误配 200 空体）按失败处理，避免落下 0 字节文件
		if _file_size(tmp_path) == 0:
			return {"ok": false, "error": "empty_response"}
		
		# 200 = 服务端未理会 Range，返回全量：整体替换 .part；
		# 206 = Range 片段：追加到 .part 末尾
		if response_code == 200:
			if FileAccess.file_exists(part_path):
				DirAccess.remove_absolute(part_path)
			if DirAccess.rename_absolute(tmp_path, part_path) != OK:
				return {"ok": false, "error": "rename_failed"}
		else:
			var part_handle := FileAccess.open(part_path, FileAccess.READ_WRITE)
			if part_handle == null:
				return {"ok": false, "error": "part_open_failed"}
			part_handle.seek_end()
			var chunk_file := FileAccess.open(tmp_path, FileAccess.READ)
			if chunk_file == null:
				part_handle.close()
				return {"ok": false, "error": "tmp_read_failed"}
			part_handle.store_buffer(chunk_file.get_buffer(chunk_file.get_length()))
			chunk_file.close()
			part_handle.close()
			DirAccess.remove_absolute(tmp_path)
		
		# 大小校验（期望值已知时）：不符则重下（内容寻址下不应发生）
		if expected_size > 0 and _file_size(part_path) != expected_size:
			if attempt >= max_attempts:
				DirAccess.remove_absolute(part_path)
				return {"ok": false, "error": "size_mismatch"}
			continue
		# 封面图片必须校验字节完整，避免网络截断的 JPEG/PNG 落入缓存或替换正常封面
		if stage == DownloadStage.COVER and not _file_is_complete_image(part_path):
			DirAccess.remove_absolute(part_path)
			if attempt >= max_attempts:
				return {"ok": false, "error": "invalid_image"}
			continue
		# 校验通过必须 break 跳出重试循环（去循环外执行 .part → 正式路径重命名）。
		# ⚠️ 曾缺此 break：校验通过后循环进入下一轮，.part 已满 → 服务端 416 →
		# 丢弃重下，每次下载白白多传 2 倍字节（最终 ok=true，冒烟测不出）
		break

	# 成功：.part → 正式路径
	if DirAccess.rename_absolute(part_path, save_path) != OK:
		return {"ok": false, "error": "rename_failed"}
	return {"ok": true}

## 文件内容是否为完整图片字节（用于封面下载落盘前校验）
func _file_is_complete_image(path: String) -> bool:
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	return ImageUtil.is_complete_image_bytes(bytes)

## 下载计数上报（beacon）：与文件下载并行触发，不等待结果。
## 大文件改走可缓存媒体路径后，/file 的服务端权威计数不在下载路径上，
## 计数由本端点上报；失败/丢失仅影响商店排序，可接受。
## ⚠️ NetManager._request 是协程：此处为**语句形式**调用（丢弃返回值）即发即弃，
## 是合法姿势；切勿改成 `var r = _request(...)`——那会触发引擎运行时错误
## "Trying to call an async function without await"。
func _report_download(chart_hash: String) -> void:
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	var url := "%s/api/charts/%s/downloaded" % [ServiceHub.net.server_url, chart_hash]
	ServiceHub.net._request("POST", url, null)

## 封面并行下载完成回调（经 _download_file 的 on_done 触发）：置位信箱，
## 唤醒 download_chart 中的 join 轮询
func _on_cover_downloaded(result: Dictionary) -> void:
	_cover_result = result
	_cover_done = true

## 元数据并行拉取完成回调（经 _fetch_metadata 的 on_done 触发）
func _on_metadata_downloaded(result: Dictionary) -> void:
	_meta_result = result
	_meta_done = true

## MIDI 并行下载完成回调（经 _download_file 的 on_done 触发）
func _on_midi_downloaded(result: Dictionary) -> void:
	_midi_result = result
	_midi_done = true

## 人声并行下载完成回调（经 _download_file 的 on_done 触发）：置位信箱，
## 唤醒 download_chart 中的 join 轮询（第四路）
func _on_vocal_downloaded(result: Dictionary) -> void:
	_vocal_result = result
	_vocal_done = true

## 是否随谱面一并下载人声：[General] download_vocal（0=关，1=开，默认开）。
## 与 config.ini 默认值一致——ConfigManager 不可用（单测/极早期初始化）时按开启处理。
## 关闭时仅影响「随谱面一并下载」，不影响 download_vocal() 单独补下入口
func _vocal_download_enabled() -> bool:
	if ServiceHub.config == null:
		return true
	return ServiceHub.config.get_int("download_vocal", 1) == 1

## 拉取谱面元数据（供三请求并行路径使用）：完成时经 on_done 回调回收结果。
## ⚠️ 由 download_chart 以**语句形式** Callable 启动（协程状态禁止赋值给变量，
## 见 download_chart 注释），结果经 on_done 传回信箱
func _fetch_metadata(meta_url: String, on_done: Callable) -> void:
	var result: Dictionary = await ServiceHub.net._request("GET", meta_url, null)
	if on_done.is_valid():
		on_done.call(result)

## 上报下载进度（on_progress 无效时静默跳过——无调用方关心进度时零开销）
func _report_progress(on_progress: Callable, stage: int, percent: float) -> void:
	if on_progress.is_valid():
		on_progress.call(stage, percent)

## 轮询等待 HTTPRequest 完成，期间周期性上报下载进度。
## 引擎 HTTPRequest 只有 request_completed 信号（无下载进度信号），且经 call_deferred 发射，
## 故用「连接信号置完成标记 + 定时轮询字节数」实现：信号到达后下一轮询 tick 退出，
## 完成回调的最大附加延迟为一个轮询间隔（PROGRESS_POLL_INTERVAL）。
## expected_size: 元数据里的整文件字节数（0=未知）；base_bytes: 本次续传前已落盘的字节数
## ⚠️ 完成状态必须经 Dictionary（引用类型）传递，不能直接写协程局部变量：
## GDScript 协程内 lambda 对外层局部变量的写回不可靠（Godot 4.7.2 实测：
## lambda 里 `done = true` 后外层 while 永远看不到，轮询停住→下载卡死），
## 而改 Dictionary 内容（引用共享）可正常可见（探针验证）。resp 同理。
func _await_completed_with_progress(http: HTTPRequest, on_progress: Callable,
		stage: int, expected_size: int, base_bytes: int) -> Array:
	var state := {"resp": [], "finished": false}
	http.request_completed.connect(func(result: int, response_code: int,
			_headers: PackedStringArray, _body: PackedByteArray) -> void:
		state["resp"] = [result, response_code]
		state["finished"] = true
	)
	while not state["finished"]:
		await get_tree().create_timer(PROGRESS_POLL_INTERVAL).timeout
		if state["finished"]:
			break
		# 总量优先取元数据 fileSize；未知时用响应头 Content-Length + 已续传字节推算
		# （206 的 Content-Length 只是剩余片段，需加 base_bytes 才是整文件总量）
		var total_expected := expected_size
		if total_expected <= 0:
			var body_len := http.get_body_size()
			if body_len > 0:
				total_expected = base_bytes + body_len
		if total_expected > 0:
			var downloaded := base_bytes + http.get_downloaded_bytes()
			_report_progress(on_progress, stage,
				clampf(float(downloaded) / float(total_expected), 0.0, 1.0))
		else:
			# 无 Content-Length（chunked）且元数据缺 fileSize：仅报阶段
			_report_progress(on_progress, stage, -1.0)
	return state["resp"]

## 取文件字节数（不存在返回 0）
func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var size := f.get_length()
	f.close()
	return size

## 清理文件夹名中的非法字符
func _sanitize_folder_name(folder_name: String) -> String:
	var illegal := ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]
	var result := folder_name
	for c in illegal:
		result = result.replace(c, "_")
	return result

## 检查 MIDI 是否已下载
func is_chart_downloaded(chart_hash: String) -> bool:
	return get_download_state(chart_hash) == DownloadState.DOWNLOADED

## 已下载谱面的本地封面路径（未下载 / 只剩默认封面时返回空串）。
## 供商店这类远程列表复用本地封面，避免同一张图再走一次网络
func get_local_cover_path(chart_hash: String) -> String:
	if chart_hash.is_empty() or ServiceHub.fs == null:
		return ""
	if get_download_state(chart_hash) != DownloadState.DOWNLOADED:
		return ""
	var path := ServiceHub.fs.get_cover_path_by_ids(chart_hash, chart_hash)
	if path.is_empty() or path == FileSystemManager.DEFAULT_COVER_PATH:
		return ""
	return path

## 本地谱面目录里是否已带人声文件（只认标准命名 vocal.<ext>）。
## 不用 get_vocal_path()：它对无人声的谱面会回退到目录里的首个音频，
## 只有 BGM 的谱面也会被判成有人声，这里要的是「人声是否真的下过」
func has_local_vocal(chart_hash: String) -> bool:
	if _local_vocal_memo.has(chart_hash):
		return bool(_local_vocal_memo[chart_hash])
	var result := _probe_local_vocal(chart_hash)
	_local_vocal_memo[chart_hash] = result
	return result

## 作废本地人声缓存：外部改动（重扫曲库 / 手动放文件）后由调用方显式清一次
func invalidate_local_vocal_cache() -> void:
	_local_vocal_memo.clear()

func _probe_local_vocal(chart_hash: String) -> bool:
	if ServiceHub.fs == null:
		return false
	var folder := str(ServiceHub.fs._hash_to_folder.get(chart_hash, ""))
	if folder.is_empty():
		return false
	var dir_path := ServiceHub.fs.resolve_chart_dir(folder)
	if dir_path.is_empty():
		return false
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return false
	for file_name in dir.get_files():
		if str(file_name).to_lower().begins_with("vocal."):
			return true
	return false

## 获取下载状态
func get_download_state(chart_hash: String) -> DownloadState:
	if _download_states.has(chart_hash):
		var cached: int = _download_states[chart_hash]
		# 本地谱面删除后（MidiView 删除曲包 / DelView 批量删除 / 外部删除后重扫），
		# 缓存的 DOWNLOADED 会残留，导致 StoreView 仍显示"已下载"且点击无反应。
		# 已下载状态以文件系统索引为准：命中缓存时再校验 _hash_to_folder，不存在则自愈回落。
		if cached == DownloadState.DOWNLOADED:
			if ServiceHub.fs and ServiceHub.fs._hash_to_folder.has(chart_hash):
				return cached as DownloadState
			_download_states.erase(chart_hash)
			return DownloadState.NOT_DOWNLOADED
		return cached as DownloadState
	# 检查 FileSystemManager 是否有该 hash
	if ServiceHub.fs and ServiceHub.fs._hash_to_folder.has(chart_hash):
		_download_states[chart_hash] = DownloadState.DOWNLOADED
		return DownloadState.DOWNLOADED
	return DownloadState.NOT_DOWNLOADED

# ========== 预留接口（未来实现） ==========

## 下载人声音频到本地**已下载**谱面的目录（vocal.{格式}，2026-10-24 实装）。
## 服务端权威：先拉元数据取 hasVocal/vocalFormat/vocalSize，无人声直接返回。
## StoreView 下载流程内的「一并下载」走 _download_chart_* 的并联逻辑，不经此函数；
## 本函数供「已下载谱面从服务端单独补下人声」的 UI 调用（当前无入口，接口就绪）。
## 幂等：本地 vocal.<ext> 已存在且字节数与服务端一致时直接返回 ok。
## 返回 {"ok": bool, "error": String}
func download_vocal(target_hash: String) -> Dictionary:
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return {"ok": false, "error": "offline"}
	var safe_hash := _sanitize_hash(target_hash)
	if safe_hash.is_empty():
		return {"ok": false, "error": "invalid_hash"}
	# 本地必须已有该谱面目录：本函数是「补下」，不负责谱面本体
	var folder_name := ""
	if ServiceHub.fs and ServiceHub.fs._hash_to_folder.has(safe_hash):
		folder_name = str(ServiceHub.fs._hash_to_folder[safe_hash])
	if folder_name.is_empty():
		return {"ok": false, "error": "chart_not_downloaded"}
	# 补人声写入谱面目录：内置谱面先复制到用户 Charts 形成覆盖层，其余路径核对可写目录
	var chart_dir := ""
	if ServiceHub.fs != null:
		chart_dir = ServiceHub.fs.ensure_writable_chart_folder(folder_name)
	if chart_dir.is_empty():
		GLogger.error("人声下载失败: 谱面目录不可写 %s" % folder_name, "ResourceManager")
		return {"ok": false, "error": "chart_dir_unwritable"}

	# 元数据：hasVocal / vocalFormat / vocalSize（与列表/详情同源）
	var meta_url := "%s/api/charts/%s" % [ServiceHub.net.server_url, safe_hash]
	var meta_result: Dictionary = await ServiceHub.net._request("GET", meta_url, null)
	if not meta_result.get("ok", false):
		GLogger.warning("人声下载失败: 元数据获取失败 hash=%s status=%d error=%s" % [safe_hash, int(meta_result.get("status", 0)), str(meta_result.get("error", ""))], "ResourceManager")
		return {"ok": false, "error": "metadata_fetch_failed: %s" % str(meta_result.get("error", ""))}
	var chart_data: Dictionary = meta_result.data
	if not bool(chart_data.get("hasVocal", false)):
		return {"ok": false, "error": "no_vocal"}
	var vocal_format := str(chart_data.get("vocalFormat", ""))
	if vocal_format.is_empty():
		GLogger.warning("人声下载失败: vocalFormat 为空 hash=%s" % safe_hash, "ResourceManager")
		return {"ok": false, "error": "vocal_format_missing"}
	var vocal_path := chart_dir.path_join("vocal.%s" % vocal_format)

	# 幂等：已有同字节数文件视为已下载
	if FileAccess.file_exists(vocal_path) and _file_size(vocal_path) == int(chart_data.get("vocalSize", 0)):
		return {"ok": true}

	# 人声地址走 VocalUrl：优先元数据里的内容寻址 vocalUrl（真实扩展名 → 边缘可缓存），
	# 老服务端缺该字段时回退旧端点。
	var vocal_url := VocalUrl.from_chart(ServiceHub.net.server_url, safe_hash, chart_data)
	var result: Dictionary = await _download_file(vocal_url, vocal_path,
		int(chart_data.get("vocalSize", 0)), 3)
	invalidate_local_vocal_cache()
	if not result.get("ok", false):
		GLogger.warning("人声下载失败: hash=%s error=%s" % [safe_hash, str(result.get("error", ""))], "ResourceManager")
		return result

	# 刷新本地索引（vocal_files_index / DB audio_files），让 MidiData 立刻指到新人声
	if ServiceHub.fs:
		await ServiceHub.fs.rescan_resources()
	GLogger.info("人声下载完成: %s (%s)" % [safe_hash, vocal_format], "ResourceManager")
	return {"ok": true}

## 下载 SF2 音源（预留接口）
func download_soundfont(_id: String) -> Dictionary:
	return {"ok": false, "error": "not_implemented"}

## 下载皮肤包（预留接口）
func download_skin(_id: String) -> Dictionary:
	return {"ok": false, "error": "not_implemented"}
