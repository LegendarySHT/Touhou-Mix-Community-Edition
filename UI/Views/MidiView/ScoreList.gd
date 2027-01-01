extends BaseScrollList

class_name ScoreList

## 新脚本一律 preload 后按常量调用，不依赖 .godot/global_script_class_cache.cfg
const OnlineCache := preload("res://Core/OnlineContentCache.gd")
const UploadRefreshGate := preload("res://UI/Views/MidiView/UploadRefreshGate.gd")
const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const SCORE_NODE_SCENE := preload("res://UI/Views/MidiView/scoreNode.tscn")

## 排行榜单次加载条数
const LOAD_LIMIT := 50
## 滚动到距底部多少像素内触发加载下一页
const LOAD_MORE_MARGIN := 240.0

## 当前关联谱面的文件哈希 / 规范键（只存标识，不持有 MidiData 实例）
var _current_midi_hash: String = ""
var _current_midi_chart_key: String = ""

## 加载中标记
var _loading: bool = false

## 请求版本号：快速切换 MIDI 时丢弃过期响应
var _request_version: int = 0

## FailMessage 显示前的标签页索引（隐藏时恢复，见 _hide_message）
var _fail_prev_tab: int = -1

## 待显示的提示信息：排行榜标签页未激活时先缓存，切回时经 FailMessage 展示
var _pending_message: String = ""
## 当前提示是否为连接失败格式化文案（语言切换时需要重新拼接）
var _pending_message_is_connect_fail: bool = false

## 「在线模式已开启但尚未连上服务器」的等待标记
## 连接成功后据此自动刷新排行榜
var _waiting_online: bool = false

## 当前 MIDI 是否已经得到过一次有效的在线排行榜响应。
## 空排行榜也是有效响应，不能再被后续连接状态提示覆盖。
var _has_loaded_online_result: bool = false

## 在线内容缓存：统计行当前展示的是缓存数字时非空。
## 失败分支据此保留已上屏的缓存数字，不用「暂不可用」盖掉。
var _cached_stats_text: String = ""
## 当前统计行对应的原始统计字典，语言切换时据此重算
var _stats_source_dict: Dictionary = {}
## 当前占位文案的原文 key（区间内无统计数据时用于语言切换重译）
var _stats_message_key: String = ""
## 缓存排行榜是否已上屏；为真时跳过会 clear_items() 的 _show_message。
var _cache_rendered: bool = false

## 排行榜池化列表：池项复用，滚动/惯性/拖动由外层 ScrollContainer 负责
var _vlist: VirtualListLib = null
## 当前已加载的榜单条目（服务端原始条目；离线时仅本地最佳一条）
var _rows: Array = []
## 服务端返回的总条数（-1 = 响应未提供）
var _total_count: int = -1
## 是否还有下一页
var _has_more: bool = false
## 下一页请求进行中
var _loading_more: bool = false
## 当前展示的是离线本地最佳成绩（单条）
var _local_best_mode: bool = false

## Top 汇总行（OptionPanel/OptTabs/RankPanel/Total）是 ScoreList 的兄弟节点。
## 用相对路径取，不必给场景节点加 unique_name_in_owner。
@onready var _stats_label: Label = get_node("../Total") as Label
@onready var _list_content: Control = get_node("ListContent") as Control

## 汇总行降级文案：拿不到在线数据时显示一句提示，绝不回落占位假数字。
# 汇总行占位文案保留原文 key，由 I18n.t 按当前语言翻译
const _STATS_LOADING: String = "在线统计加载中..."
const _STATS_OFFLINE: String = "离线模式，暂无在线统计"
const _STATS_CONNECTING: String = "正在连接在线服务..."
const _STATS_UNAVAILABLE: String = "在线统计暂不可用"
const _STATS_EMPTY: String = "暂无在线成绩统计"

func _ready() -> void:
	super._ready()
	_setup_vlist()
	var bar := get_v_scroll_bar()
	if not bar.value_changed.is_connected(_on_scroll_value_changed):
		bar.value_changed.connect(_on_scroll_value_changed)
	if not resized.is_connected(_schedule_load_more_check):
		resized.connect(_schedule_load_more_check)
	EvtBus.online_state_changed.connect(_on_online_state_changed)
	EvtBus.score_uploaded.connect(_on_score_uploaded)
	EvtBus.score_upload_failed.connect(_on_score_upload_failed)
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	# 汇总行文案由本列表按当前语言预翻译，关闭自动翻译避免二次翻译
	if _stats_label != null:
		_stats_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	# FailMessage 文案由本列表按当前语言预翻译，关闭自动翻译避免二次翻译
	var fail := get_node_or_null("../../FailMessage") as Label
	if fail != null:
		fail.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	_set_stats_placeholder(_STATS_LOADING)


## 语言切换：已上屏的格式化文案按当前语言重算
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	# 汇总行占位/统计文字按当前语言重算
	if not _stats_source_dict.is_empty():
		_set_stats_line(_stats_source_dict)
	elif not _stats_message_key.is_empty():
		_set_stats_placeholder(_stats_message_key)
	# FailMessage 已关闭自动翻译，连接失败提示需重拼后写回
	if _pending_message_is_connect_fail and not _pending_message.is_empty():
		_pending_message = _connect_fail_message()
	if not _pending_message.is_empty():
		var fail := get_node_or_null("../../FailMessage") as Label
		if fail != null and (is_visible_in_tree() or fail.visible):
			_apply_message()

func _setup_vlist() -> void:
	if _vlist != null or _list_content == null:
		return
	_vlist = VirtualListLib.new()
	_vlist.columns = 1
	_vlist.row_gap = 10.0
	_vlist.stretch_width = true
	_vlist.margin_rows = 3
	_vlist.on_row_ready = _on_score_row_ready
	_vlist.on_row_bind = _on_score_row_bind
	_vlist.setup(self, _list_content, SCORE_NODE_SCENE)

func _on_score_row_ready(node: Control) -> void:
	var item = node
	if item == null or not item.has_method("setup_score"):
		GLogger.warning("排行榜列表项类型不符", "ScoreList")
		return
	item.detail_requested.connect(_on_score_detail_requested)

func _on_score_row_bind(node: Control, idx: int) -> void:
	var item = node
	if item == null or not item.has_method("setup_score"):
		GLogger.warning("排行榜列表项类型不符", "ScoreList")
		return
	if idx < 0 or idx >= _rows.size():
		GLogger.warning("排行榜列表项索引越界: %d" % idx, "ScoreList")
		return
	var raw: Variant = _rows[idx]
	if not (raw is Dictionary):
		GLogger.warning("排行榜列表项数据格式错误: %d" % idx, "ScoreList")
		return
	_apply_score_row(item, raw as Dictionary, idx)

func _apply_score_row(item, s: Dictionary, idx: int) -> void:
	var is_local := _local_best_mode
	var rank_pos := 1 if is_local else idx + 1
	var record: Dictionary = s.duplicate(true)
	record["_leaderboard_rank"] = rank_pos
	record["_midi_hash"] = _current_midi_hash
	record["_is_local_best"] = is_local
	item.set_record(record)
	var rank_str := str(s.get("rank", "F"))
	item.setup_score(
		rank_pos,
		int(s.get("totalScore", 0)),
		rank_str,
		float(s.get("accuracy", 0.0)) * 100.0,
		float(s.get("pp", 0.0)),
		int(s.get("maxCombo", 0)),
		int(s.get("perfectCount", 0)),
		int(s.get("greatCount", 0)),
		int(s.get("goodCount", 0)),
		int(s.get("badCount", 0)),
		int(s.get("missCount", 0))
	)
	# W 评级（中途退出）：整体半透明
	item.set_withdraw_state(rank_str == "W")
	if is_local:
		# 本地最佳固定排名第 1，成绩行无头像需求，保持默认头像占位
		item.setup_avatar("")
		item.setup_player_name("Offline Score")
		return
	# 展示名优先 displayName（昵称），回落登录名 username；username 仍用于账号定位
	var display_name = s.get("displayName")
	var username = s.get("username")
	var shown: String = ""
	if display_name != null and not str(display_name).is_empty():
		shown = str(display_name)
	elif username != null:
		shown = str(username)
	item.setup_player_name(shown)
	# 加载玩家头像（服务端返回 avatarUrl，可能为 null）
	var avatar_url = s.get("avatarUrl")
	item.setup_avatar(str(avatar_url) if avatar_url != null else "")

func _focus_default() -> Control:
	if _vlist == null or _rows.is_empty():
		return null
	return _vlist.focus_control(0)

func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree():
		if not _pending_message.is_empty():
			_apply_message()
		_schedule_load_more_check()

## 连接失败提示：带上 NetManager 记录的具体原因（解析失败/超时/握手失败…）。
## Android 玩家拿不到应用私有目录里的日志，截图这一句就是最直接可回传的证据。
func _connect_fail_message() -> String:
	var reason := ""
	if ServiceHub.net != null:
		reason = ServiceHub.net.get_last_fail_reason().strip_edges()
	if reason.is_empty():
		return I18n.t("无法连接到在线服务器，请检查网络设置")
	return I18n.fmt("无法连接到在线服务器：%s", [reason])

## 连接状态变化：区分在线模式关闭、连接中、连接失败，并在连接成功后补刷。
## 不依赖 ScoreList 是否当前显示：排行榜页可能是 TabContainer 的非当前页，
## 但仍应在进入 MidiView 后及时拿到已经建立的连接结果。
func _on_online_state_changed(state: int, _latency_ms: int) -> void:
	if _current_midi_hash.is_empty():
		return

	match state:
		NetManager.ConnectState.OFFLINE_MODE:
			# 在线模式被关闭时切回本地最佳成绩。
			reload_scores()
		NetManager.ConnectState.CONNECTING:
			if _has_loaded_online_result:
				return
			_waiting_online = true
			# 缓存已上屏时保留内容，但仍要等上线补刷
			if _cache_rendered:
				return
			_set_stats_placeholder(_STATS_CONNECTING)
			_show_message("正在连接在线服务...")
		NetManager.ConnectState.FAILED:
			if _has_loaded_online_result:
				return
			_waiting_online = true
			if _cache_rendered:
				return
			_set_stats_placeholder(_STATS_UNAVAILABLE)
			_show_connect_fail_message()
		NetManager.ConnectState.ONLINE:
			if _waiting_online:
				reload_scores()

## 成绩上传成功 / 未写入（失败、服务端未收录）后刷新当前 MIDI，覆盖用户快速返回 MidiView 时的竞态。
func _on_score_uploaded(midi_hash: String) -> void:
	_refresh_after_upload(midi_hash)

func _on_score_upload_failed(midi_hash: String) -> void:
	_refresh_after_upload(midi_hash)

## 上传结束后的刷新：只在「本页正是当前视图」时拉取（判定见 UploadRefreshGate）。
## - 不在 MIDI_VIEW（如上传还在结算页就完成）：拉取没有意义，因为下次进入 MIDI_VIEW 的
##   回页刷新会拿到最新数据，否则一次打歌会白打一轮排行榜 + 统计请求；
## - 中途退出时回页刷新已经推迟到这里（MidiView._on_state_changed），这里刷完即止，不会重复。
func _refresh_after_upload(midi_hash: String) -> void:
	if _current_midi_hash.is_empty():
		return
	if not UploadRefreshGate.should_refresh(_current_midi_hash, midi_hash,
			UiStatMGR.current_state, ServiceHub.net != null \
			and ServiceHub.net.connect_state == NetManager.ConnectState.ONLINE):
		return
	reload_scores()

## 加载排行榜数据 + 顶部汇总行（汇总行取 /api/scores/stats 的全服聚合统计）
## midi: 要查询的 MidiData（只取 file_hash / chart_key，不持有引用）
func load_scores(midi: MidiData) -> void:
	_current_midi_hash = midi.file_hash if midi != null else ""
	_current_midi_chart_key = midi.chart_key if midi != null else ""
	reload_scores()

## 按最近一次设置的谱面标识重新加载排行榜
func reload_scores() -> void:
	_request_version += 1
	var request_version := _request_version
	_hide_message()
	clear_items()
	_loading = false
	_waiting_online = false
	_has_loaded_online_result = false
	_cached_stats_text = ""
	_cache_rendered = false
	# 每次刷新先清掉上一首谱面的统计，避免过期数值残留
	_set_stats_placeholder(_STATS_LOADING)

	var midi_hash := _current_midi_hash
	var offline_mode := ServiceHub.net != null \
		and ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
	# 线上模式关闭且二级开关为 0（默认）时不展示缓存，保持原有的本地最佳成绩表现
	var cache_allowed := OnlineCache.is_enabled() and not midi_hash.is_empty() \
		and (not offline_mode or OnlineCache.show_when_offline())

	# ① SWR 的 stale 部分：先把本地快照渲染上屏，不等网络
	if cache_allowed:
		var stats_entry := OnlineCache.read("charts", midi_hash + "|stats")
		var scores_entry := OnlineCache.read("charts", midi_hash + "|leaderboard50")
		if not stats_entry.is_empty():
			var cached_stats: Variant = OnlineCache.payload_of(stats_entry, null)
			if cached_stats is Dictionary:
				var stats_dict: Dictionary = cached_stats
				_cached_stats_text = _stats_line(stats_dict)
				_set_stats_line(stats_dict)
		if not scores_entry.is_empty():
			var cached_scores: Variant = OnlineCache.payload_of(scores_entry, null)
			if cached_scores is Array:
				var scores_arr: Array = cached_scores
				_render_scores(scores_arr)
				_cache_rendered = true

	# ② 原有在线分支；有缓存时只保留统计行，绝不 _show_message（它会 clear_items）
	if ServiceHub.net == null:
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("在线服务未就绪")
		return

	# 在线模式关闭：默认显示本地最佳成绩（离线排行榜）
	if offline_mode:
		if _cache_rendered and OnlineCache.show_when_offline():
			return
		_set_stats_placeholder(_STATS_OFFLINE)
		_show_local_best(midi_hash)
		return

	# 在线模式开启但尚未建立连接：按连接阶段显示具体状态，不伪装成未开启。
	if ServiceHub.net.connect_state == NetManager.ConnectState.CONNECTING:
		_waiting_online = true
		_fail_stats(_STATS_CONNECTING)
		if not _cache_rendered:
			_show_message("正在连接在线服务...")
		return
	if ServiceHub.net.connect_state == NetManager.ConnectState.FAILED:
		_waiting_online = true
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_connect_fail_message()
		return
	if not ServiceHub.net.is_online:
		_waiting_online = true
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("在线服务连接已失效，正在重试...")
		return

	if midi_hash.is_empty():
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("无法获取 MIDI 信息")
		return

	# 与排行榜刷新同一时机：顺带把服务端最新谱面统计写回本地
	# （下载/游玩/赞踩/平均准度），供排序筛选页与详情使用。不 await，不阻塞榜单渲染。
	if ServiceHub.resource != null:
		ServiceHub.resource.refresh_chart_stats(midi_hash, _current_midi_chart_key)

	if ServiceHub.score == null:
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("成绩服务未就绪")
		return

	_loading = true
	if not _cache_rendered:
		_show_message("加载中...")

	var result = await ServiceHub.score.get_leaderboard(midi_hash, LOAD_LIMIT, 0)
	if request_version != _request_version:
		return  # 已有更新的请求，丢弃过期响应
	_loading = false

	if not result.get("ok", false):
		GLogger.warning("加载排行榜失败: midi=%s error=%s" % [
			midi_hash, str(result.get("error", ""))], "ScoreList")
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("加载失败")
		return

	var data = result.get("data")
	if data == null or not data is Dictionary:
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("数据格式错误")
		return

	var scores_raw = data.get("scores", [])
	if not (scores_raw is Array):
		_fail_stats(_STATS_UNAVAILABLE)
		if not _cache_rendered:
			_show_message("数据格式错误")
		return
	var scores: Array = scores_raw
	_has_loaded_online_result = true
	# 成功响应（含合法空数组）才写回，且在代次校验之后，慢响应不会污染新谱面
	OnlineCache.write("charts", midi_hash + "|leaderboard50", scores)
	_cache_rendered = false
	if scores.is_empty():
		_set_stats_placeholder(_STATS_EMPTY)
		_show_message("暂无成绩记录")
		return

	var total_count := _response_total(data as Dictionary)
	var has_more := _page_has_more(total_count, scores.size(), LOAD_LIMIT)
	_render_scores(scores, total_count, has_more)
	_schedule_load_more_check()

	# 列表渲染完后再取全服聚合统计：只在确实有在线成绩时才请求，
	# 与列表共用 request_version，切谱面时丢弃过期响应。
	await _load_stats(midi_hash, request_version)

## 服务端响应中的总条数；未提供返回 -1
func _response_total(data: Dictionary) -> int:
	var raw = data.get("total", null)
	if raw is int or raw is float:
		return int(raw)
	return -1

## 根据总条数与当前页大小判断是否还有下一页
func _page_has_more(total_count: int, loaded_after: int, page_size: int) -> bool:
	if total_count >= 0:
		return loaded_after < total_count
	return page_size >= LOAD_LIMIT

func _on_scroll_value_changed(_value: float) -> void:
	_check_load_more()

## 等一帧布局完成后再检查是否接近底部，避免刚填充列表时滚动范围尚未更新
func _schedule_load_more_check() -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if is_inside_tree():
		_check_load_more()

## 当前可见列表接近底部时继续加载下一页
func _check_load_more() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		return
	if _loading or _loading_more or not _has_more or _local_best_mode:
		return
	if _current_midi_hash.is_empty():
		return
	if _rows.is_empty():
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	if ServiceHub.score == null:
		return
	var bar := get_v_scroll_bar()
	if bar.max_value - (bar.value + bar.page) > LOAD_MORE_MARGIN:
		return
	_load_more_page()

## 请求下一页排行榜条目并追加到列表尾部
func _load_more_page() -> void:
	if _loading_more or not _has_more or _current_midi_hash.is_empty():
		return
	if ServiceHub.score == null:
		return
	var request_version := _request_version
	var midi_hash := _current_midi_hash
	var offset := _rows.size()
	_loading_more = true
	var result: Dictionary = await ServiceHub.score.get_leaderboard(
		midi_hash, LOAD_LIMIT, offset)
	if request_version != _request_version:
		return  # 切谱面/刷新后旧请求作废，load_scores 已重置状态
	_loading_more = false
	if not result.get("ok", false):
		GLogger.warning("加载下一页失败: offset=%d error=%s" % [
			offset, str(result.get("error", ""))], "ScoreList")
		return
	var data = result.get("data")
	if not (data is Dictionary):
		GLogger.warning("下一页数据格式错误: offset=%d" % offset, "ScoreList")
		return
	var scores_raw = data.get("scores", [])
	if not (scores_raw is Array):
		GLogger.warning("下一页 scores 字段格式错误: offset=%d" % offset, "ScoreList")
		return
	var page_scores: Array = scores_raw
	if page_scores.is_empty():
		_has_more = false
		return
	var loaded_after := _rows.size() + page_scores.size()
	var total_count := _response_total(data as Dictionary)
	if total_count >= 0:
		_total_count = maxi(total_count, loaded_after)
		_has_more = loaded_after < _total_count
	else:
		_total_count = -1
		_has_more = page_scores.size() >= LOAD_LIMIT
	_rows.append_array(page_scores)
	if _vlist != null:
		_vlist.set_total(_rows.size(), false)
	_schedule_load_more_check()

## 拉取 /api/scores/stats 并刷新 RankPanel/Total 汇总行。
## 字段口径：totalPlays = 全服非 W（中途退出）游玩次数，avgScore/avgPp/avgAccuracy 为均值；
## avgAccuracy 是 0~1 的比率，与 ScoreListItem / PlayerInfoContent 一致，×100 后显示百分比。
func _load_stats(midi_hash: String, request_version: int) -> void:
	if ServiceHub.score == null:
		_set_stats_placeholder(_STATS_UNAVAILABLE)
		return
	var result: Dictionary = await ServiceHub.score.get_stats(midi_hash)
	if request_version != _request_version:
		return  # 切谱面了，丢弃过期统计
	if not result.get("ok", false):
		# 404：服务端该谱面还没有任何非 W 成绩（权威空结果，可盖掉缓存数字）
		if int(result.get("status", 0)) == 404:
			_cached_stats_text = ""
			_set_stats_placeholder(_STATS_EMPTY)
		else:
			GLogger.warning("加载成绩统计失败: midi=%s error=%s" % [
				midi_hash, str(result.get("error", ""))], "ScoreList")
			_fail_stats(_STATS_UNAVAILABLE)
		return
	var data: Variant = result.get("data")
	if data == null or not data is Dictionary:
		_fail_stats(_STATS_UNAVAILABLE)
		return
	var s: Dictionary = data
	OnlineCache.write("charts", midi_hash + "|stats", s)
	_cached_stats_text = ""
	_set_stats_line(s)


## 全服统计行的统一格式化；缓存路径与在线路径共用，避免两套数字口径。
func _stats_line(s: Dictionary) -> String:
	return I18n.fmt("游玩次数 %d | 平均成绩 %.0f | 平均PP %.2f | 平均准度 %.2f%%", [
		int(s.get("totalPlays", 0)),
		float(s.get("avgScore", 0.0)),
		float(s.get("avgPp", 0.0)),
		float(s.get("avgAccuracy", 0.0)) * 100.0,
	])


## 显示全服统计行并记录原始数据，供语言切换重算
func _set_stats_line(s: Dictionary) -> void:
	_stats_message_key = ""
	_set_stats_message(_stats_line(s))
	_stats_source_dict = s


## 在线统计拿不到时：已有缓存数字就保留，否则才显示降级文案。
func _fail_stats(fallback: String) -> void:
	if _cached_stats_text.is_empty():
		_set_stats_placeholder(fallback)


## 排行榜列表渲染（缓存快照与在线响应共用同一套渲染逻辑）。
func _render_scores(scores: Array, total_count: int = -1, has_more: bool = false) -> void:
	_hide_message()
	_rows = scores.duplicate(true)
	_total_count = total_count
	_has_more = has_more
	_loading_more = false
	_local_best_mode = false
	if _vlist != null:
		_vlist.set_total(_rows.size(), true)

## 设置汇总行占位文案；记下原文 key 供语言切换重译
func _set_stats_placeholder(key: String) -> void:
	_stats_message_key = key
	_set_stats_message(I18n.t(key))

## 只改汇总行文案
func _set_stats_message(msg: String) -> void:
	_stats_source_dict = {}
	if _stats_label.has_method("set_scroll_text"):
		_stats_label.call("set_scroll_text", msg)
	else:
		_stats_label.text = msg

## 显示本地最佳成绩（单条，离线排行榜）
## 未登录/在线模式关闭时使用，仅展示本机每首 pp 最高的记录
func _show_local_best(midi_hash: String) -> void:
	if midi_hash.is_empty():
		_show_message("无法获取 MIDI 信息")
		return
	if ServiceHub.score == null:
		_show_message("成绩服务未就绪")
		return
	var local := ServiceHub.score.get_local_best(midi_hash)
	if local.is_empty():
		_show_message("暂无本地成绩")
		return
	_hide_message()
	clear_items()
	_local_best_mode = true
	_rows = [local.duplicate(true)]
	_total_count = 1
	_has_more = false
	if _vlist != null:
		_vlist.set_total(_rows.size(), true)

## 清空排行榜列表（保留池，释放当前绑定）
func clear_items() -> void:
	_rows.clear()
	_total_count = -1
	_has_more = false
	_loading_more = false
	_local_best_mode = false
	if _vlist != null:
		_vlist.clear()
	selected_item = -1
	need_snap = false
	_snap_active = false
	scroll_vertical = 0

## 点击排行榜条目：从条目矩形展开成绩详情弹窗
func _on_score_detail_requested(record: Dictionary, source_rect: Rect2) -> void:
	if PopupWindow.instance == null:
		GLogger.warning("PopupWindow 实例不可用，无法打开成绩详情", "ScoreList")
		return
	PopupWindow.instance.show_score_detail(record, source_rect)


## 显示连接失败提示：格式化文案需在语言切换时重拼
func _show_connect_fail_message() -> void:
	_show_message(_connect_fail_message(), true)

## 显示提示信息（经 TabView 下 FailMessage 节点，作为独立页展示）
## 排行榜标签页未激活时仅缓存，切回时再展示，避免抢占其它标签页
func _show_message(msg: String, connect_fail: bool = false) -> void:
	clear_items()
	_pending_message = msg
	_pending_message_is_connect_fail = connect_fail
	if is_visible_in_tree():
		_apply_message()
	else:
		# FailMessage 当前仍由本列表占用（可见）时，ScoreList 不可见也要立即更新文案。
		var fail := get_node_or_null("../../FailMessage") as Label
		if fail != null and fail.visible:
			_apply_message()

## 把待显示消息写入 FailMessage（显示时 TabContainer 会切到该页）
func _apply_message() -> void:
	var fail := get_node_or_null("../../FailMessage") as Label
	if fail == null:
		return
	if not fail.visible:
		var tab_view := get_parent().get_parent()
		if tab_view is TabContainer:
			_fail_prev_tab = tab_view.current_tab
	fail.text = _pending_message if _pending_message_is_connect_fail else I18n.t(_pending_message)
	fail.visible = true

## 隐藏 FailMessage 并恢复到显示前的标签页。
## FailMessage 可使 ScoreList 暂时不可见，因此不能用 is_visible_in_tree() 作为前置条件。
## _fail_prev_tab 只会在本列表显示消息时设置，可避免干预其它标签页的提示。
func _hide_message() -> void:
	_pending_message = ""
	_pending_message_is_connect_fail = false
	if _fail_prev_tab < 0:
		return  # FailMessage 非本列表显示，不干预
	var fail := get_node_or_null("../../FailMessage") as Label
	if fail == null or not fail.visible:
		_fail_prev_tab = -1
		return
	fail.visible = false
	var tab_view := get_parent().get_parent()
	if tab_view is TabContainer:
		tab_view.current_tab = _fail_prev_tab
	_fail_prev_tab = -1
