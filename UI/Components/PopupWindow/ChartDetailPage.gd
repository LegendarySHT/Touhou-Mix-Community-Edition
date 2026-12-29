## 谱面详情页（PopupWindow 的一个页面）
##
## 内容与旧的内嵌详情面板一致：左上封面 + 排行榜 / 右侧简介 + 统计 + 底部操作按钮。
## 外壳（遮罩、标题栏、关闭按钮、开合动画、焦点）由 PopupWindow 统一提供，
## 本页只负责填充数据、下载状态机与跳转。
##
## Mode.STORE   商店：按钮承载下载状态机，未下载时发 download_requested 交由宿主处理
## Mode.LIBRARY 曲库 / 游玩记录等非商店入口：不发起下载，仅当谱面在本地时提供跳转
##
## 赞踩：打开详情时拉 GET /api/charts/{hash}/community，由服务端 canInteract
##（该谱面有非 W 成绩）决定是否可点。列表里带来的 likeCount 只做首屏兜底，
## 真正的计数 / 我的评价 / 权限一律以 community 汇总为准。
class_name ChartDetailPage
extends Control

const OnlineCache := preload("res://Core/OnlineContentCache.gd")
const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

signal download_requested(item: Dictionary)
## 即将跳转 MIDI_VIEW 时通知宿主（跳转本身由本页完成）
signal open_requested(item: Dictionary)
## 在线计数变化（宿主可据此刷新商店卡片，避免返回列表时还是旧数字）
signal reaction_changed(midi_hash: String, like_count: int, dislike_count: int)
## 从成绩详情跳转而来时，用户点击「查看成绩」切回成绩详情
signal score_requested(record: Dictionary)

enum Mode { STORE, LIBRARY }

var _item: Dictionary = {}
var _mode: int = Mode.STORE
## 打开本页时携带的成绩记录（空表示非成绩详情入口）
var _from_score_record: Dictionary = {}
var _cover_version := 0
var _req_version := 0
## 排行榜已渲染的数据快照：语言切换时据此原地重渲染，不重新请求网络
var _rank_scores: Array = []
## 排行榜是否已渲染过分数列表（含空列表）
var _rank_has_render := false
## 排行榜当前占位提示的原文 key（无分数时用于语言切换重译）
var _rank_message_key := ""

# ── 评价状态 ──────────────────────────────────────────
## 本轮评价请求的代号：换谱面 / 重新拉汇总 / 提交写入都会 +1，用来丢弃迟到的响应
var _reaction_version := 0
## 服务端 canInteract 且当前在线；false 时两个按钮一律 disabled
var _can_react := false
var _my_reaction := ""
var _reaction_busy := false
var _reaction_loading := false
## 在线心跳每次都会发信号，只在「在线↔离线」翻转时才重拉汇总
var _reaction_was_online := false

func _ready() -> void:
	# 这些节点直接接收 I18n 译文或原始数据，关闭引擎自动翻译避免二次翻译
	%Sub.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Desc.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Date.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%SizeLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%DownloadBtn.pressed.connect(_on_download_pressed)
	%ScoreBtn.pressed.connect(_on_score_pressed)
	%LikeBtn.pressed.connect(_on_like_pressed)
	%DislikeBtn.pressed.connect(_on_dislike_pressed)
	# 赞踩是「我的评价」状态按钮，需要持久的按下态；toggle_mode 在场景里也要同步设上
	%LikeBtn.toggle_mode = true
	%DislikeBtn.toggle_mode = true
	EvtBus.auth_changed.connect(_on_auth_changed)
	EvtBus.online_state_changed.connect(_on_online_state_changed)
	EvtBus.score_uploaded.connect(_on_score_uploaded)
	_reaction_was_online = _is_online_ready()
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)

## 换一份数据重填（每次打开详情页调用）
## from_score_record：从成绩详情跳转时传入的成绩记录，非空时显示「查看成绩」按钮
func setup(item: Dictionary, mode: int = Mode.STORE, from_score_record: Dictionary = {}) -> void:
	_req_version += 1
	_item = item
	_mode = mode
	_from_score_record = from_score_record.duplicate(true) if not from_score_record.is_empty() else {}
	_can_react = false
	_my_reaction = ""
	_reaction_busy = false
	_reaction_loading = true
	_fill_content()
	_load_cover()
	_load_rank()
	_load_reaction()

## 当前数据（弹窗标题用）
func get_item() -> Dictionary:
	return _item

func refresh_download_state() -> void:
	if str(_item.get("kind", "")) == "song":
		_apply_download_state()

# ── 内容 ──────────────────────────────────────────────

func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or _item.is_empty():
		return
	_refresh_localized_content()
	_rerender_rank_localized()
	_apply_download_state()
	_update_reaction_controls()


## 刷新随语言变化的本地文本（副标题、简介、上传时间、文件大小与标签）
func _refresh_localized_content() -> void:
	%Sub.set_scroll_text(_subtitle())

	%Desc.text = ""
	%Desc.add_text(_localized_desc())

	var uploaded := str(_item.get("uploaded_at", ""))
	if uploaded.is_empty():
		%Date.text = ""
	else:
		var uploaded_unix := TimeFormat.parse_iso8601(uploaded)
		if uploaded_unix >= 0:
			%Date.text = I18n.fmt("上传于 %s", [TimeFormat.format_local(uploaded_unix, false)])
		else:
			%Date.text = I18n.fmt("上传于 %s", [uploaded.replace("T", " ").substr(0, 16)])

	var size_bytes := int(_item.get("size_bytes", 0))
	var extra: Array[String] = []
	var duration_sec := int(_item.get("duration_sec", 0))
	if duration_sec > 0:
		extra.append(StoreIconsLib.format_duration(duration_sec))
	if bool(_item.get("has_vocal", false)):
		extra.append(I18n.t("含人声"))
	if str(_item.get("difficulty", "")) != "":
		extra.append(I18n.fmt("难度 %s", [str(_item.get("difficulty"))]))
	# 歌曲显示「文件 6.2 MB」，本地分类显示按当前语言重建的尺寸描述（如「10 张贴图」）
	%SizeLabel.text = I18n.fmt("文件 %s", [StoreIconsLib.format_size(size_bytes)]) if size_bytes > 0 else _localized_size_text()
	if not extra.is_empty():
		%SizeLabel.text += "  ·  " + "  ·  ".join(extra)


## 简介：带原始 key/参数的条目按当前语言格式化，其余按数据原文展示，空值回退默认文案
func _localized_desc() -> String:
	var desc_key := str(_item.get("desc_key", ""))
	if not desc_key.is_empty():
		var args: Array = _item.get("desc_args", []).duplicate()
		var roles_key: Variant = _item.get("desc_role_keys", null)
		if roles_key is Array:
			var role_keys: Array = roles_key
			var roles: Array[String] = []
			for role_key in role_keys:
				roles.append(I18n.t(str(role_key)))
			args = [" / ".join(roles) if not roles.is_empty() else I18n.t("未声明角色"), args[0], args[1]]
		return I18n.fmt(desc_key, args)
	var desc := str(_item.get("desc", "")).strip_edges()
	if desc.is_empty():
		return I18n.t(_desc_fallback())
	return desc


## 非歌曲条目的尺寸描述按当前语言格式化
func _localized_size_text() -> String:
	var size_key := str(_item.get("size_text_key", ""))
	if not size_key.is_empty():
		return I18n.fmt(size_key, _item.get("size_text_args", []))
	var size_text := str(_item.get("size_text", "—"))
	return size_text if not size_text.is_empty() else "—"


func _fill_content() -> void:
	_refresh_localized_content()

	var downloads := int(_item.get("downloads", -1))
	var plays := int(_item.get("plays", -1))
	%DownloadsCount.text = StoreIconsLib.format_count(downloads)
	%PlaysCount.text = StoreIconsLib.format_count(plays)
	var is_song := str(_item.get("kind", "")) == "song"
	# 列表里的赞踩数只做首屏兜底；汇总回来后由 _set_reaction_counts 覆盖
	_set_reaction_counts(int(_item.get("likes", -1)), int(_item.get("dislikes", -1)))
	_set_reaction_visual("")
	# 分类资源没有在线点赞/游玩统计：整行统计隐藏，信息由左下「资源信息」承担
	%Stats.visible = is_song
	%CdDivider.visible = is_song
	%LikeBtn.visible = is_song
	%DislikeBtn.visible = is_song
	# 未拿到服务端 canInteract 之前一律不可点（含未游玩 / 未登录 / 离线）
	_update_reaction_controls()

	_apply_download_state()
	%ScoreBtn.visible = not _from_score_record.is_empty()

func _kind_text() -> String:
	match str(_item.get("kind", "")):
		"song": return "谱面"
		"skin": return "音符皮肤"
		"effect": return "判定特效"
		"soundfont": return "音源库"
	return "商店资源"

func _subtitle() -> String:
	var parts: Array[String] = []
	var author_key := str(_item.get("author_key", ""))
	if not author_key.is_empty():
		parts.append(I18n.t(author_key))
	for key in ["author", "album", "song"]:
		if key == "author" and not author_key.is_empty():
			continue
		var v := str(_item.get(key, ""))
		if not v.is_empty():
			parts.append(v)
	if parts.is_empty():
		var uploader := str(_item.get("uploader", ""))
		if not uploader.is_empty():
			parts.append(I18n.fmt("由 %s 上传", [uploader]))
	return "  ·  ".join(parts)

func _desc_fallback() -> String:
	match str(_item.get("kind", "")):
		"skin": return "音符皮肤包，可替换演奏界面的音符、长条与判定光效外观。"
		"effect": return "判定特效包，可替换 Perfect / Great / Good / Bad 的粒子表现。"
		"soundfont": return "音源库（.sf2），用于演奏与音乐播放时的音色合成。"
	return "暂无简介。"

func _load_cover() -> void:
	_cover_version += 1
	var version := _cover_version
	%Cover.texture = null
	%Placeholder.visible = true
	%Placeholder.texture = _kind_icon()
	var local_tex = _item.get("cover_tex")
	if local_tex is Texture2D:
		%Cover.texture = local_tex
		%Placeholder.visible = false
		return
	# 已下载的谱面直接用本地封面，省一次网络请求（与商店卡片同一口径）
	var local_path := ServiceHub.resource.get_local_cover_path(str(_item.get("hash", "")))
	if not local_path.is_empty():
		CoverLoader.request_load("chart_detail_%d" % get_instance_id(), local_path,
			func(_path: String, tex: Texture2D, _ver: int) -> void:
				if not is_instance_valid(self) or version != _cover_version:
					return
				if tex:
					%Cover.texture = tex
					%Placeholder.visible = false
		)
		return
	var url := str(_item.get("cover_url", ""))
	if url.is_empty():
		return
	var on_cover := func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or version != _cover_version:
			return
		if tex:
			%Cover.texture = tex
			%Placeholder.visible = false
	HttpImageLoader.load(url, self, on_cover)

func _kind_icon() -> Texture2D:
	match str(_item.get("kind", "")):
		"song": return StoreIconsLib.song()
		"skin": return StoreIconsLib.skin()
		"effect": return StoreIconsLib.effect()
		"soundfont": return StoreIconsLib.soundfont()
	return StoreIconsLib.download_cloud()

## 语言切换时按已缓存的数据原地重渲染排行榜/资源信息，不再重新请求网络
func _rerender_rank_localized() -> void:
	if str(_item.get("kind", "")) != "song":
		_render_resource_info()
		return
	if _rank_has_render:
		_render_rank_scores(_rank_scores)
	elif not _rank_message_key.is_empty():
		_set_rank_message(_rank_message_key)


## 非歌曲资源的「资源信息」行（类型/大小/来源）
func _render_resource_info() -> void:
	_clear_rank_list()
	%RankTitle.text = "资源信息"
	_add_info_row("类型", _kind_text())
	_add_info_row("大小", StoreIconsLib.format_size(int(_item.get("size_bytes", 0))) \
		if int(_item.get("size_bytes", 0)) > 0 else _localized_size_text(), true)
	_add_info_row("来源", "本地已安装" if bool(_item.get("is_builtin", false)) else "本地资源")


## 记录并显示排行榜占位提示，供语言切换时重译
func _set_rank_message(key: String) -> void:
	_rank_scores = []
	_rank_has_render = false
	_rank_message_key = key
	_clear_rank_list()
	_add_rank_message(key)


func _load_rank() -> void:
	_clear_rank_list()
	_rank_scores = []
	_rank_has_render = false
	_rank_message_key = ""
	var version := _req_version
	var kind := str(_item.get("kind", ""))
	if kind != "song":
		_render_resource_info()
		return

	%RankTitle.text = "排行榜"
	var hash_str := str(_item.get("hash", ""))
	var offline_mode := ServiceHub.net != null \
		and ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
	var cache_allowed := OnlineCache.is_enabled() and not hash_str.is_empty() \
		and (not offline_mode or OnlineCache.show_when_offline())
	var cache_rendered := false
	# ① 先显示缓存排行榜。与 MidiView 的 50 条分开存，避免两种 limit 互相覆盖。
	if cache_allowed:
		var entry := OnlineCache.read("charts", hash_str + "|leaderboard5")
		var payload: Variant = OnlineCache.payload_of(entry, null)
		if payload is Array:
			var cached: Array = payload
			_render_rank_scores(cached)
			cache_rendered = true

	if hash_str.is_empty() or ServiceHub.net == null or not ServiceHub.net.is_online \
			or ServiceHub.score == null:
		if not cache_rendered:
			_set_rank_message("暂无排行数据")
		return
	if not cache_rendered:
		_set_rank_message("加载中…")
	var result: Dictionary = await ServiceHub.score.get_leaderboard(hash_str, 5, 0)
	if not is_inside_tree() or version != _req_version:
		return
	if not result.get("ok", false):
		if not cache_rendered:
			_set_rank_message("排行榜加载失败")
		return
	var data = result.get("data")
	if not data is Dictionary:
		if not cache_rendered:
			_set_rank_message("暂无排行数据")
		return
	var scores: Array = data.get("scores", [])
	OnlineCache.write("charts", hash_str + "|leaderboard5", scores)
	%RankTitle.text = "排行榜"
	_render_rank_scores(scores)


## 排行榜行渲染（缓存快照与在线响应共用）。
func _render_rank_scores(scores: Array) -> void:
	_rank_scores = scores
	_rank_has_render = true
	_rank_message_key = ""
	_clear_rank_list()
	if scores.is_empty():
		_add_rank_message("暂无排行数据")
		return
	var i := 0
	for s in scores:
		i += 1
		if not s is Dictionary:
			continue
		# 展示名优先 displayName（昵称），回落登录名 username
		var display_name = s.get("displayName")
		var player_name: String = I18n.t("未知玩家")
		if display_name != null and not str(display_name).is_empty():
			player_name = str(display_name)
		else:
			var username = s.get("username")
			if username != null and not str(username).is_empty():
				player_name = str(username)
		_add_rank_row(i,
			player_name,
			int(s.get("totalScore", 0)),
			str(s.get("rank", "")))

# ── 评价（赞 / 踩） ──────────────────────────────────

## 打开详情 / 登录态、在线态、成绩变化时重拉汇总。
## 未游玩者拿到的 canInteract=false，两个按钮会一直保持 disabled。
func _load_reaction() -> void:
	_reaction_version += 1
	var version := _reaction_version
	var hash_str := str(_item.get("hash", ""))
	if str(_item.get("kind", "")) != "song" or hash_str.is_empty():
		_reaction_loading = false
		_update_reaction_controls()
		return
	# 列表没给计数时先用本地缓存顶一下（离线也不至于显示「—」）
	if int(_item.get("likes", -1)) < 0 and ServiceHub.community != null:
		var cached := ServiceHub.community.get_cached_counts(hash_str)
		if not cached.is_empty():
			_set_reaction_counts(
				int(cached.get("like_count", -1)), int(cached.get("dislike_count", -1)))
			_update_reaction_controls()
	if not _is_online_ready() or ServiceHub.community == null:
		_reaction_loading = false
		_update_reaction_controls()
		return
	var result: Dictionary = await ServiceHub.community.get_summary(hash_str)
	if not _is_current_reaction(hash_str, version):
		return
	_reaction_loading = false
	if not result.get("ok", false):
		_can_react = false
		if int(result.get("status", 0)) == 404:
			_set_reaction_counts(0, 0, true)
		_update_reaction_controls()
		return
	var data = result.get("data")
	if data is Dictionary:
		_apply_summary(data)
		_update_reaction_controls()
	else:
		_can_react = false
		_update_reaction_controls()


func _on_like_pressed() -> void:
	_submit_reaction("" if _my_reaction == "like" else "like")


func _on_dislike_pressed() -> void:
	_submit_reaction("" if _my_reaction == "dislike" else "dislike")


## 再次点击已选中的按钮 = 撤回评价（发 null），与网页社区站 / MidiView 评论区一致
func _submit_reaction(target: String) -> void:
	var hash_str := str(_item.get("hash", ""))
	if not _can_react or _reaction_busy or hash_str.is_empty() \
			or not _is_online_ready() or ServiceHub.community == null:
		_set_reaction_visual(_my_reaction)
		return
	var previous := _my_reaction
	_reaction_busy = true
	# 提交期间也让版本号前进，丢弃可能还在路上的汇总响应
	_reaction_version += 1
	var version := _reaction_version
	_set_reaction_visual(target)
	_update_reaction_controls()
	var body: Variant = null
	if not target.is_empty():
		body = target
	var result: Dictionary = await ServiceHub.community.set_reaction(hash_str, body)
	if not _is_current_reaction(hash_str, version):
		return
	_reaction_busy = false
	if not result.get("ok", false):
		_set_reaction_visual(previous)
		_handle_reaction_failure(result)
		return
	var data = result.get("data")
	if data is Dictionary:
		_apply_summary(data)
		return
	_set_reaction_visual(previous)
	EvtBus.notify("评价保存失败，请稍后重试")
	_update_reaction_controls()


func _apply_summary(data: Dictionary) -> void:
	_set_reaction_counts(
		int(data.get("likeCount", 0)), int(data.get("dislikeCount", 0)), true)
	var reaction = data.get("myReaction")
	_my_reaction = str(reaction) if reaction != null else ""
	_set_reaction_visual(_my_reaction)
	_can_react = bool(data.get("canInteract", false)) and _is_online_ready()
	_reaction_loading = false
	_update_reaction_controls()


func _set_reaction_counts(likes: int, dislikes: int, publish: bool = false) -> void:
	%LikeBtn.text = "  " + StoreIconsLib.format_count(likes)
	%DislikeBtn.text = "  " + StoreIconsLib.format_count(dislikes)
	if publish and likes >= 0 and dislikes >= 0:
		var hash_str := str(_item.get("hash", ""))
		if not hash_str.is_empty():
			reaction_changed.emit(hash_str, likes, dislikes)


func _set_reaction_visual(reaction: String) -> void:
	%LikeBtn.set_pressed_no_signal(reaction == "like")
	%DislikeBtn.set_pressed_no_signal(reaction == "dislike")


func _update_reaction_controls() -> void:
	var is_song := str(_item.get("kind", "")) == "song"
	var hash_ready := not str(_item.get("hash", "")).is_empty()
	var enabled := is_song and hash_ready and _can_react and not _reaction_busy \
		and _is_online_ready()
	var reason := ""
	if not is_song:
		reason = "该资源不支持在线评价"
	elif not hash_ready:
		reason = "该谱面缺少在线标识"
	elif _reaction_busy:
		reason = "正在保存评价…"
	elif not _is_online_ready():
		reason = "联网后可参与评价"
	elif ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		reason = "登录后并完成该谱面可参与评价"
	elif _reaction_loading:
		reason = "正在读取评价状态…"
	elif not _can_react:
		reason = "完成一次该谱面并上传非 W 成绩后可评价"
	for btn: Button in [%LikeBtn, %DislikeBtn]:
		btn.disabled = not enabled
		if enabled:
			btn.tooltip_text = "点赞该谱面" if btn == %LikeBtn else "不赞同该谱面"
		else:
			btn.tooltip_text = reason


func _handle_reaction_failure(result: Dictionary) -> void:
	# 权限 / 会话发生变化时不能再让按钮保持可点，重开详情会重新拉汇总
	_can_react = false
	_my_reaction = ""
	_set_reaction_visual("")
	var status := int(result.get("status", 0))
	var error := str(result.get("error", ""))
	var message := "评价保存失败，请稍后重试"
	if status == 401 or error in ["not_logged_in", "token_expired"]:
		message = "请先登录账号"
	elif status == 403:
		message = "请先完成该谱面并上传非 W 成绩"
	elif status == 404:
		message = "服务端未收录该谱面"
		_set_reaction_counts(0, 0, true)
	EvtBus.notify(message)
	_update_reaction_controls()


func _is_current_reaction(hash_str: String, version: int) -> bool:
	return is_inside_tree() and version == _reaction_version \
		and str(_item.get("hash", "")) == hash_str


func _is_online_ready() -> bool:
	return ServiceHub.net != null \
		and ServiceHub.net.connect_state == NetManager.ConnectState.ONLINE \
		and ServiceHub.net.is_online


## 登录 / 登出、上下线、成绩上传都可能改变 canInteract；写入进行中不打断
func _on_auth_changed(_user: Variant) -> void:
	_refresh_reaction_context()


func _on_online_state_changed(_state: int, _latency_ms: int) -> void:
	var online_now := _is_online_ready()
	if online_now == _reaction_was_online:
		return
	_reaction_was_online = online_now
	_refresh_reaction_context()


func _on_score_uploaded(midi_hash: String) -> void:
	if midi_hash == str(_item.get("hash", "")):
		_refresh_reaction_context()


func _refresh_reaction_context() -> void:
	if _reaction_busy or str(_item.get("kind", "")) != "song" \
			or str(_item.get("hash", "")).is_empty():
		return
	var popup := PopupWindow.instance
	if popup == null or not is_instance_valid(popup) or not popup.is_chart_detail_open():
		return
	_load_reaction()

# ── 排行榜 / 信息行 ──────────────────────────────────

func _clear_rank_list() -> void:
	for child in %RankList.get_children():
		%RankList.remove_child(child)
		child.queue_free()

func _add_rank_message(text: String) -> void:
	var label := Label.new()
	# 提示文案由本页按当前语言翻译后写入，关闭自动翻译避免二次翻译
	label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	label.text = I18n.t(text)
	GlassStyle.apply_font(label, "regular", 17)
	var is_light := ThemeMGR != null and ThemeMGR.get_appearance() == "light"
	label.add_theme_color_override("font_color",
		ThemeMGR.get_color("text_secondary") if is_light else (ThemeMGR.get_color("text_dim") if ThemeMGR else Color(0.6, 0.65, 0.72)))
	%RankList.add_child(label)

func _add_rank_row(rank: int, player: String, score: int, grade: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	var rank_label := Label.new()
	rank_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	rank_label.text = "%d" % rank
	rank_label.custom_minimum_size = Vector2(22, 0)
	GlassStyle.apply_font(rank_label, "medium", 17)
	var rank_color := ThemeMGR.get_color("text_dim") if ThemeMGR else Color(0.6, 0.65, 0.72)
	if ThemeMGR:
		if rank == 1:
			rank_color = ThemeMGR.get_color("warning")
		elif rank == 2:
			rank_color = ThemeMGR.get_color("primary_dark") \
				if ThemeMGR.get_appearance() == "light" else ThemeMGR.get_color("primary_light")
		elif rank == 3:
			rank_color = ThemeMGR.get_color("info")
	rank_label.add_theme_color_override("font_color", rank_color)
	row.add_child(rank_label)

	var name_label := Label.new()
	name_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	name_label.text = player
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.clip_text = true
	GlassStyle.apply_font(name_label, "regular", 17)
	name_label.add_theme_color_override("font_color",
		ThemeMGR.get_color("text_secondary") if ThemeMGR else Color(0.8, 0.84, 0.9))
	row.add_child(name_label)

	var score_label := Label.new()
	score_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	score_label.text = StoreIconsLib.format_score(score)
	GlassStyle.apply_font(score_label, "medium", 17)
	score_label.add_theme_color_override("font_color",
		ThemeMGR.get_color("text_primary") if ThemeMGR else Color.WHITE)
	row.add_child(score_label)

	if not grade.is_empty():
		var grade_label := Label.new()
		grade_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		grade_label.text = grade
		GlassStyle.apply_font(grade_label, "medium", 17)
		grade_label.add_theme_color_override("font_color", rank_color)
		row.add_child(grade_label)

	%RankList.add_child(row)

func _add_info_row(key: String, value: String, value_translated: bool = false) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	# 信息行标签统一由 I18n 管：key/value 传原文 key 或已翻译文本都按当前语言显示
	var key_label := Label.new()
	key_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	key_label.text = I18n.t(key)
	key_label.custom_minimum_size = Vector2(56, 0)
	GlassStyle.apply_font(key_label, "regular", 17)
	var is_light := ThemeMGR != null and ThemeMGR.get_appearance() == "light"
	key_label.add_theme_color_override("font_color",
		ThemeMGR.get_color("text_secondary") if is_light else (ThemeMGR.get_color("text_dim") if ThemeMGR else Color(0.6, 0.65, 0.72)))
	row.add_child(key_label)
	var value_label := Label.new()
	value_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	value_label.text = value if value_translated else I18n.t(value)
	value_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	value_label.clip_text = true
	GlassStyle.apply_font(value_label, "regular", 17)
	value_label.add_theme_color_override("font_color",
		ThemeMGR.get_color("text_primary") if is_light else (ThemeMGR.get_color("text_secondary") if ThemeMGR else Color(0.8, 0.84, 0.9)))
	row.add_child(value_label)
	%RankList.add_child(row)

# ── 下载状态 ──────────────────────────────────────────

func _apply_download_state() -> void:
	if not is_inside_tree():
		return
	if _mode == Mode.LIBRARY:
		_apply_library_action()
		return
	var is_song := str(_item.get("kind", "")) == "song"
	if not is_song:
		%DownloadBtn.text = "已安装"
		%DownloadBtn.icon = StoreIconsLib.check()
		%DownloadBtn.tooltip_text = "本地资源已安装"
		%DownloadBtn.disabled = true
		%DownloadBtn.theme_type_variation = &"ButtonDownloadDone"
		return

	var state := _resolve_state()
	var variant := &"ButtonDownloadIdle"
	var icon: Texture2D = StoreIconsLib.download()
	var text := "下载谱面"
	var tip := "下载该谱面"
	%DownloadBtn.disabled = false
	match state:
		ResourceManager.DownloadState.DOWNLOADING:
			variant = &"ButtonDownloadBusy"
			icon = StoreIconsLib.download_cloud()
			text = "正在下载…"
			tip = "正在下载…"
		ResourceManager.DownloadState.DOWNLOADED:
			if bool(_item.get("needs_vocal", false)):
				# 谱面已在本地但缺人声（「下载人声」开启）：按钮回到下载态，点一下只补人声
				variant = &"ButtonDownloadIdle"
				icon = StoreIconsLib.mic()
				text = "下载人声"
				tip = "本地缺人声，点击补下"
			else:
				# 本地已有：按钮改成「进入曲库查看」，不再是终止态
				variant = &"ButtonDownloadDone"
				icon = StoreIconsLib.song()
				text = "查看谱面"
				tip = "在曲库中打开该谱面"
		ResourceManager.DownloadState.FAILED:
			variant = &"ButtonDownloadError"
			icon = StoreIconsLib.close()
			text = "重试下载"
			tip = "下载失败，点击重试"
	%DownloadBtn.text = text
	%DownloadBtn.icon = icon
	%DownloadBtn.tooltip_text = tip
	%DownloadBtn.theme_type_variation = variant

## 谱面当前状态：商店页会把「已进下载队列」的条目也标成 DOWNLOADING，这里以它为准；
## 但本地已经失败时必须按失败走，否则下载记录里点进来的详情会永远停在「正在下载」
func _resolve_state() -> int:
	var state := int(_item.get("state", ResourceManager.DownloadState.NOT_DOWNLOADED))
	var hash_str := str(_item.get("hash", ""))
	if hash_str.is_empty():
		return state
	var local_state := ServiceHub.resource.get_download_state(hash_str)
	if state == ResourceManager.DownloadState.DOWNLOADING \
			and local_state != ResourceManager.DownloadState.FAILED:
		return state
	return local_state

## 非商店入口：不参与下载状态机，只按本地曲库有无该谱面决定按钮是否可跳
func _apply_library_action() -> void:
	var hash_str := str(_item.get("hash", ""))
	var available := not hash_str.is_empty() and DataMGR.get_midi_by_id(hash_str) != null
	%DownloadBtn.disabled = not available
	%DownloadBtn.text = "查看谱面" if available else "本地没有该谱面"
	%DownloadBtn.icon = StoreIconsLib.song() if available else StoreIconsLib.close()
	%DownloadBtn.tooltip_text = "在曲库中打开该谱面" if available else "该谱面不在本地曲库中"
	if available:
		%DownloadBtn.theme_type_variation = &"ButtonDownloadDone"

func _on_score_pressed() -> void:
	if _from_score_record.is_empty():
		GLogger.warning("ChartDetailPage.score_requested: 当前详情未携带成绩记录", "ChartDetailPage")
		return
	score_requested.emit(_from_score_record.duplicate(true))

func _on_download_pressed() -> void:
	if str(_item.get("kind", "")) != "song":
		return
	if _mode == Mode.LIBRARY:
		_open_midi_view()
		return
	var state := _resolve_state()
	if state == ResourceManager.DownloadState.DOWNLOADING:
		return
	if state == ResourceManager.DownloadState.DOWNLOADED \
			and not bool(_item.get("needs_vocal", false)):
		_open_midi_view()
		return
	download_requested.emit(_item)

## 按 hash 反查本地曲库后进 MIDI_VIEW。有专辑 / 歌曲归属时走标准导航，
## 让 MidiView 带出同歌曲的其它谱面；返回路径由“重置返回路径”设置决定，
## 默认返回来源页，开启后固定落在歌曲 / 专辑层级；归属失效时退回直达路径，保证点击一定有响应。
## 弹窗是全屏层，必须先收起再切视图，否则会盖住新页面。
func _open_midi_view() -> void:
	var hash_str := str(_item.get("hash", ""))
	if hash_str.is_empty():
		return
	var midi: MidiData = DataMGR.get_midi_by_id(hash_str)
	if midi == null:
		GLogger.warning("谱面已标记本地可用但曲库查不到: %s" % hash_str, "ChartDetailPage")
		return
	open_requested.emit(_item)
	if PopupWindow.instance != null and is_instance_valid(PopupWindow.instance):
		PopupWindow.instance.close_chart_detail()
	if not midi.album_id.is_empty() and not midi.song_id.is_empty():
		UiStatMGR.navigate_to_album_song(midi.album_id, midi.song_id, midi.id)
		if UiStatMGR.current_state != UIStateManager.UIState.MIDI_VIEW:
			UiStatMGR.change_state(UIStateManager.UIState.MIDI_VIEW)
			EvtBus.emit_midi_selected(midi.id, midi)
	else:
		UiStatMGR.change_state(UIStateManager.UIState.MIDI_VIEW)
		EvtBus.emit_midi_selected(midi.id, midi)

# ── 主题 ──────────────────────────────────────────────

func apply_theme() -> void:
	if not ThemeMGR:
		return
	var primary := ThemeMGR.get_color("primary")
	var is_light := GlassStyle.is_light()
	var muted_text := ThemeMGR.get_color("text_secondary") if is_light else ThemeMGR.get_color("text_dim")
	var glass_border := Color(0.05, 0.06, 0.1, 0.16) if is_light else Color(1, 1, 1, 0.16)

	var cover_sb: StyleBoxFlat = %CoverWrap.get_theme_stylebox("panel")
	cover_sb.bg_color = Color(1, 1, 1, 0.50) if is_light else Color(0.031, 0.035, 0.051, 0.50)
	cover_sb.border_color = glass_border
	cover_sb.set_border_width_all(1)
	cover_sb.set_corner_radius_all(4)

	var rank_sb: StyleBoxFlat = %RankBox.get_theme_stylebox("panel")
	rank_sb.bg_color = Color(1, 1, 1, 0.46) if is_light else Color(0.031, 0.035, 0.051, 0.46)
	rank_sb.border_color = Color(GlassStyle.accent_fill("violet"), 0.45)
	rank_sb.set_border_width_all(1)
	rank_sb.set_corner_radius_all(4)

	# Sub / SizeLabel / DownloadsCount / PlaysCount 走 LabelMuted 变体、
	# RankTitle 走 LabelAccent 变体（字色在主题里按明暗模式统一给）
	%Desc.add_theme_color_override("default_color", ThemeMGR.get_color("text_secondary"))
	%Placeholder.modulate = muted_text
	%Placeholder.modulate.a = 0.4
	for icon in %Stats.find_children("*", "TextureRect", true, false):
		(icon as TextureRect).modulate = muted_text

	# 赞踩按钮的字色与图标色（按下态＝我投过这一票，禁用态＝还没有评价权限）
	for btn: Button in [%LikeBtn, %DislikeBtn]:
		btn.add_theme_color_override("font_color", ThemeMGR.get_color("text_secondary"))
		btn.add_theme_color_override("font_hover_color", ThemeMGR.get_color("text_primary"))
		btn.add_theme_color_override("font_pressed_color", primary)
		btn.add_theme_color_override("font_disabled_color", muted_text)
		btn.add_theme_color_override("icon_normal_color", ThemeMGR.get_color("text_secondary"))
		btn.add_theme_color_override("icon_hover_color", ThemeMGR.get_color("text_primary"))
		btn.add_theme_color_override("icon_pressed_color", primary)
		btn.add_theme_color_override("icon_disabled_color", muted_text)

	# 下载按钮：六态样式与白字白图标全在 ButtonDownload* 变体里，这里只需按状态切换变体
	_apply_download_state()
