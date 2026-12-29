extends VBoxContainer

## 新脚本一律 preload 后按常量调用，不依赖 .godot/global_script_class_cache.cfg
const OnlineCache := preload("res://Core/OnlineContentCache.gd")
const UploadRefreshGate := preload("res://UI/Views/MidiView/UploadRefreshGate.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 当前 MIDI 的评价与评论区。公开内容在线可读；写操作由服务端按非 W 成绩授权。

const DEFAULT_INPUT_HINT: String = "发表评论..."
const MAX_COMMENT_LENGTH: int = 500

@onready var comments_list: BaseScrollList = $Comments
@onready var input: LineEdit = $Bottom/LineEdit
@onready var send_btn: Button = $Bottom/Button
@onready var like_btn: Button = $Top/Like
@onready var dislike_btn: Button = $Top/Dislike

var _current_midi: MidiData = null
var _request_version: int = 0
var _comments_data: Array[Dictionary] = []
var _can_interact: bool = false
var _my_reaction: String = ""
var _reaction_busy: bool = false
var _comment_busy: bool = false
var _was_online_ready: bool = false
var _retry_on_online_heartbeat: bool = false
## 缓存评论正文是否已上屏：在线请求失败时据此保留缓存，不清空列表
var _cache_rendered_comments: bool = false
## 输入框状态提示的模板与参数，语言切换时据此重算
var _input_status_template: String = ""
var _input_status_args: Array = []


func _ready() -> void:
	EvtBus.online_state_changed.connect(_on_online_state_changed)
	EvtBus.auth_changed.connect(_on_auth_changed)
	EvtBus.score_uploaded.connect(_on_score_uploaded)
	EvtBus.score_upload_failed.connect(_on_score_upload_failed)
	# 输入框占位与提示由 I18n 产出译文，关闭自动翻译避免二次翻译
	input.set_auto_translate_mode(Control.AUTO_TRANSLATE_MODE_DISABLED)
	input.tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	input.max_length = MAX_COMMENT_LENGTH
	_reset_input_status()
	_was_online_ready = _is_online_ready()
	_set_interaction_enabled(false)
	_set_counts(0, 0)
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	refresh_layout()


func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	ThemeMGR.unregister_theme_applier(self)


## 语言切换：重设输入框占位与已显示的格式化提示
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	if _input_status_template.is_empty():
		input.placeholder_text = I18n.t(DEFAULT_INPUT_HINT)
		return
	if input.tooltip_text.is_empty():
		input.placeholder_text = I18n.t(DEFAULT_INPUT_HINT)
		return
	_apply_input_status_text()


## 恢复输入框默认占位并清空状态提示
func _reset_input_status() -> void:
	_input_status_template = ""
	_input_status_args = []
	input.placeholder_text = I18n.t(DEFAULT_INPUT_HINT)
	input.tooltip_text = ""


## 把当前输入框状态提示按当前语言写回占位与提示
func _apply_input_status_text() -> void:
	var text := I18n.fmt(_input_status_template, _input_status_args) \
		if not _input_status_args.is_empty() else I18n.t(_input_status_template)
	input.placeholder_text = text
	input.tooltip_text = text


## 应用 Shader Gradient 毛玻璃主题
func apply_theme() -> void:
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)

	var title := get_node("Top/Label") as Label
	title.add_theme_color_override("font_color", primary)
	var like_pad_left := 24.0 * k
	var like_pad_right := 16.0 * k
	var like_pad_v := 8.0 * k
	for btn in [like_btn, dislike_btn]:
		var normal := btn.get_theme_stylebox("normal") as StyleBoxFlat
		if normal:
			normal.bg_color = Color(1, 1, 1, 0.30) if light else Color(1, 1, 1, 0.07)
			normal.border_color = border
			normal.set_border_width_all(1)
			normal.set_corner_radius_all(4)
			normal.content_margin_left = like_pad_left
			normal.content_margin_right = like_pad_right
			normal.content_margin_top = like_pad_v
			normal.content_margin_bottom = like_pad_v
			normal.shadow_color = Color(0, 0, 0, 0.12) if light else Color(0, 0, 0, 0.28)
			normal.shadow_size = roundi(6.0 * k)
		var hover := btn.get_theme_stylebox("hover") as StyleBoxFlat
		if hover:
			hover.bg_color = Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.11)
			hover.border_color = Color(accent.r, accent.g, accent.b, 0.65)
			hover.set_border_width_all(1)
			hover.set_corner_radius_all(4)
			hover.content_margin_left = like_pad_left
			hover.content_margin_right = like_pad_right
			hover.content_margin_top = like_pad_v
			hover.content_margin_bottom = like_pad_v
		var pressed := btn.get_theme_stylebox("pressed") as StyleBoxFlat
		if pressed:
			pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.25 if light else 0.30)
			pressed.border_color = Color(accent.r, accent.g, accent.b, 0.8)
			pressed.set_border_width_all(1)
			pressed.set_corner_radius_all(4)
			pressed.content_margin_left = like_pad_left
			pressed.content_margin_right = like_pad_right
			pressed.content_margin_top = like_pad_v
			pressed.content_margin_bottom = like_pad_v
		var disabled := StyleBoxFlat.new()
		disabled.bg_color = Color(1, 1, 1, 0.18) if light else Color(1, 1, 1, 0.04)
		disabled.border_color = border
		disabled.set_border_width_all(1)
		disabled.set_corner_radius_all(4)
		disabled.content_margin_left = like_pad_left
		disabled.content_margin_right = like_pad_right
		disabled.content_margin_top = like_pad_v
		disabled.content_margin_bottom = like_pad_v
		btn.add_theme_stylebox_override("disabled", disabled)
		for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			btn.add_theme_color_override(key, primary)
		btn.add_theme_color_override("font_focus_color", accent_text)
		btn.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())
		btn.add_theme_color_override("icon_normal_color", primary)
		btn.add_theme_color_override("icon_hover_color", accent_text)
		btn.add_theme_color_override("icon_pressed_color", accent_text)

	# 评论输入框玻璃样式
	var input_normal := StyleBoxFlat.new()
	input_normal.bg_color = Color(1, 1, 1, 0.45) if light else Color(1, 1, 1, 0.07)
	input_normal.border_color = border
	input_normal.set_border_width_all(1)
	input_normal.set_corner_radius_all(4)
	input_normal.content_margin_left = 14.0 * k
	input_normal.content_margin_right = 14.0 * k
	input_normal.content_margin_top = 8.0 * k
	input_normal.content_margin_bottom = 8.0 * k
	input.add_theme_stylebox_override("normal", input_normal)
	var input_focus := input_normal.duplicate() as StyleBoxFlat
	input_focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
	input_focus.set_border_width_all(2)
	input.add_theme_stylebox_override("focus", input_focus)
	input.add_theme_stylebox_override("read_only", input_normal)
	input.add_theme_color_override("font_color", primary)
	input.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	input.add_theme_color_override("caret_color", accent_text)

	# 发送按钮
	GlassStyle.apply_violet_button(send_btn)
	var disabled_sb := StyleBoxFlat.new()
	disabled_sb.bg_color = Color(1, 1, 1, 0.22) if light else Color(1, 1, 1, 0.06)
	disabled_sb.border_color = border
	disabled_sb.set_border_width_all(1)
	disabled_sb.set_corner_radius_all(4)
	send_btn.add_theme_stylebox_override("disabled", disabled_sb)
	send_btn.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())
	send_btn.add_theme_color_override("font_color", Color.WHITE)
	send_btn.add_theme_color_override("font_hover_color", Color.WHITE)
	send_btn.add_theme_color_override("font_pressed_color", Color.WHITE)

## 视口尺寸或 UI 缩放变化后刷新评论区与已有评论项的字号/布局（不重刷主题配色）
func refresh_layout() -> void:
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	_apply_layout_scale(k)
	for item in comments_list.list_items:
		if item.has_method("refresh_layout"):
			item.call("refresh_layout")
		else:
			item.call("apply_theme")

func _apply_layout_scale(k: float) -> void:
	GlassStyle.apply_font(get_node("Top/Label") as Label, "medium", maxi(1, roundi(24.0 * k)))
	var like_pad_left := 24.0 * k
	var like_pad_right := 16.0 * k
	var like_pad_v := 8.0 * k
	for btn in [like_btn, dislike_btn]:
		GlassStyle.apply_font(btn as Button, "medium", maxi(1, roundi(20.0 * k)))
		for state in ["normal", "hover", "pressed", "disabled"]:
			var sb := (btn as Button).get_theme_stylebox(state) as StyleBoxFlat
			if sb == null:
				continue
			sb.content_margin_left = like_pad_left
			sb.content_margin_right = like_pad_right
			sb.content_margin_top = like_pad_v
			sb.content_margin_bottom = like_pad_v
			if state == "normal":
				sb.shadow_size = roundi(6.0 * k)
	GlassStyle.apply_font(input, "regular", maxi(1, roundi(18.0 * k)))
	for state in ["normal", "focus", "read_only"]:
		var sb := input.get_theme_stylebox(state) as StyleBoxFlat
		if sb == null:
			continue
		sb.content_margin_left = 14.0 * k
		sb.content_margin_right = 14.0 * k
		sb.content_margin_top = 8.0 * k
		sb.content_margin_bottom = 8.0 * k
	GlassStyle.apply_font(send_btn, "medium", maxi(1, roundi(22.0 * k)))
	var top_row := get_node("Top") as Control
	top_row.custom_minimum_size.y = 72.0 * k
	var bottom_row := get_node("Bottom") as Control
	bottom_row.custom_minimum_size.y = 72.0 * k


## 由 MidiView 在 MIDI 选中变化或重新进入视图时调用。
func load_comments(midi: MidiData) -> void:
	_current_midi = midi
	_request_version += 1
	var version := _request_version
	_comments_data.clear()
	comments_list.clear_items()
	_reaction_busy = false
	_comment_busy = false
	_retry_on_online_heartbeat = false
	_my_reaction = ""
	_cache_rendered_comments = false
	_set_reaction_visual("")
	_set_interaction_enabled(false)
	_reset_input_status()

	if midi == null or midi.file_hash.is_empty():
		_set_counts(0, 0)
		return

	_show_cached_counts(midi.file_hash)

	# ① SWR 的 stale 部分：先渲染缓存的评论正文，不等网络。
	# 线上模式关闭且二级开关为 0（默认）时不展示，保持原有表现。
	var offline_mode := ServiceHub.net != null \
		and ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
	if OnlineCache.is_enabled() \
			and (not offline_mode or OnlineCache.show_when_offline()):
		_load_cached_comments(midi.file_hash)

	if not _is_online_ready() or ServiceHub.community == null:
		return

	_request_summary(midi.file_hash, version)
	_request_comments(midi.file_hash, version)


## 读取并渲染缓存评论。likedByMe 是账号态，缓存渲染时一律按未点赞处理，
## 等在线汇总/评论响应给出权威值，避免切账号后按钮显示错误。
func _load_cached_comments(midi_hash: String) -> bool:
	var entry := OnlineCache.read("charts", midi_hash + "|comments50")
	if entry.is_empty():
		return false
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not payload is Array:
		return false
	var cached: Array = payload
	_comments_data.clear()
	for value in cached:
		if value is Dictionary:
			var raw: Dictionary = value
			var comment := raw.duplicate(true)
			comment["likedByMe"] = false
			_comments_data.append(comment)
	_render_comments()
	_cache_rendered_comments = true
	return true


func _request_summary(midi_hash: String, version: int) -> void:
	var result: Dictionary = await ServiceHub.community.get_summary(midi_hash)
	if not _is_current_request(midi_hash, version):
		return
	if not result.get("ok", false):
		_set_interaction_enabled(false)
		if int(result.get("status", 0)) == 404:
			_set_counts(0, 0)
			_request_version += 1
		else:
			_schedule_online_retry(result)
		return
	var data = result.get("data")
	if not data is Dictionary:
		_set_interaction_enabled(false)
		_schedule_online_retry(result)
		return
	_set_counts(int(data.get("likeCount", 0)), int(data.get("dislikeCount", 0)))
	var reaction = data.get("myReaction")
	_my_reaction = str(reaction) if reaction != null else ""
	_set_reaction_visual(_my_reaction)
	_set_interaction_enabled(bool(data.get("canInteract", false)))


func _request_comments(midi_hash: String, version: int) -> void:
	var result: Dictionary = await ServiceHub.community.get_comments(midi_hash)
	if not _is_current_request(midi_hash, version):
		return
	if not result.get("ok", false):
		# 404 是权威空结果（谱面未收录），可以清空；网络/5xx 失败则保留已上屏的缓存
		if _cache_rendered_comments and int(result.get("status", 0)) != 404:
			_schedule_online_retry(result)
			return
		comments_list.clear_items()
		_comments_data.clear()
		_cache_rendered_comments = false
		_input_status_template = ""
		_input_status_args = []
		input.tooltip_text = ""
		if int(result.get("status", 0)) == 404:
			_set_counts(0, 0)
			_set_interaction_enabled(false)
			_request_version += 1
		else:
			_schedule_online_retry(result)
		return
	var data = result.get("data")
	if not data is Dictionary:
		_schedule_online_retry(result)
		return
	var comments = data.get("comments", [])
	if not comments is Array:
		return
	OnlineCache.write("charts", midi_hash + "|comments50", comments)
	_cache_rendered_comments = false
	_input_status_template = ""
	_input_status_args = []
	input.tooltip_text = ""
	_comments_data.clear()
	for value in comments:
		if value is Dictionary:
			_comments_data.append(value)
	_render_comments()


func _render_comments() -> void:
	comments_list.clear_items()
	for i in range(_comments_data.size()):
		var comment := _comments_data[i]
		var item_id := str(comment.get("id", i))
		var node := comments_list.create_and_add_item(item_id, "comment")
		if node != null:
			if node.has_signal("interaction_invalidated"):
				node.connect("interaction_invalidated", _on_comment_interaction_invalidated)
			node.setup_comment(comment, _can_interact)


func _on_send_pressed(_text: String = "") -> void:
	if not _can_interact or _comment_busy or _current_midi == null:
		return
	var content := input.text.strip_edges()
	if content.is_empty():
		_set_input_status("评论内容不能为空")
		return
	if content.length() > MAX_COMMENT_LENGTH:
		_set_input_status("评论不能超过 %d 字", [MAX_COMMENT_LENGTH])
		return
	_submit_comment(content)


func _submit_comment(content: String) -> void:
	_comment_busy = true
	_update_controls()
	var version := _request_version
	var midi_hash := _current_midi.file_hash
	var result: Dictionary = await ServiceHub.community.create_comment(midi_hash, content)
	if not _is_current_request(midi_hash, version):
		return
	_comment_busy = false
	if not result.get("ok", false):
		_handle_write_failure(result)
		_update_controls()
		return
	var data = result.get("data")
	if data is Dictionary:
		_comments_data.push_front(data)
		input.clear()
		_reset_input_status()
		_render_comments()
	else:
		_handle_write_failure({
			"ok": false,
			"status": int(result.get("status", 0)),
			"data": null,
			"error": "invalid_response",
		})
	_update_controls()


func _on_like_pressed() -> void:
	var target := "" if _my_reaction == "like" else "like"
	_submit_reaction(target)


func _on_dislike_pressed() -> void:
	var target := "" if _my_reaction == "dislike" else "dislike"
	_submit_reaction(target)


func _submit_reaction(target: String) -> void:
	if not _can_interact or _reaction_busy or _current_midi == null:
		_set_reaction_visual(_my_reaction)
		return
	var previous := _my_reaction
	_reaction_busy = true
	_set_reaction_visual(target)
	_update_controls()
	var version := _request_version
	var midi_hash := _current_midi.file_hash
	var body_value: Variant = null
	if not target.is_empty():
		body_value = target
	var result: Dictionary = await ServiceHub.community.set_reaction(midi_hash, body_value)
	if not _is_current_request(midi_hash, version):
		return
	_reaction_busy = false
	if not result.get("ok", false):
		_set_reaction_visual(previous)
		_handle_write_failure(result)
		_update_controls()
		return
	var data = result.get("data")
	if data is Dictionary:
		_set_counts(int(data.get("likeCount", 0)), int(data.get("dislikeCount", 0)))
		var reaction = data.get("myReaction")
		_my_reaction = str(reaction) if reaction != null else ""
		_set_reaction_visual(_my_reaction)
		_set_interaction_enabled(bool(data.get("canInteract", false)))
	else:
		_set_reaction_visual(previous)
		_handle_write_failure({
			"ok": false,
			"status": int(result.get("status", 0)),
			"data": null,
			"error": "invalid_response",
		})
	_update_controls()


func _on_online_state_changed(state: int, _latency_ms: int) -> void:
	var online_now := state == NetManager.ConnectState.ONLINE \
		and ServiceHub.net != null and ServiceHub.net.is_online
	var became_online := online_now and not _was_online_ready
	var became_unavailable := not online_now and _was_online_ready
	_was_online_ready = online_now
	if _current_midi == null:
		return
	if online_now and (became_online or _retry_on_online_heartbeat):
		_retry_on_online_heartbeat = false
		load_comments(_current_midi)
	elif became_unavailable:
		_request_version += 1
		_my_reaction = ""
		_set_reaction_visual("")
		_set_interaction_enabled(false)
		_show_cached_counts(_current_midi.file_hash)
		# 掉线时回落到缓存评论，而不是留一片空白；开关关闭时走原清空逻辑
		if not _load_cached_comments(_current_midi.file_hash):
			_comments_data.clear()
			comments_list.clear_items()
			_cache_rendered_comments = false


func _on_auth_changed(_user: Variant) -> void:
	if _current_midi == null:
		return
	if _is_online_ready():
		load_comments(_current_midi)
	else:
		_my_reaction = ""
		_set_reaction_visual("")
		_set_interaction_enabled(false)


## W 上传也会发出 score_uploaded；是否解锁始终以服务端 canInteract 为准。
func _on_score_uploaded(midi_hash: String) -> void:
	_refresh_after_upload(midi_hash)


## 上传结束但未写入时同样补刷：中途退出回页时若成绩还在上传，
## MidiView 会推迟评论刷新到这里（否则会回页刷一次 + 上传完成再刷一次）。
func _on_score_upload_failed(midi_hash: String) -> void:
	_refresh_after_upload(midi_hash)


## 只在「本页正是当前视图」时刷新（判定见 UploadRefreshGate）：不在 MIDI_VIEW 时
## 下次进入的刷新会拿到最新数据，这里再拉一次只会白打一轮 summary + 评论请求。
func _refresh_after_upload(midi_hash: String) -> void:
	if _current_midi == null:
		return
	if not UploadRefreshGate.should_refresh(_current_midi.file_hash, midi_hash,
			UiStatMGR.current_state, _is_online_ready()):
		return
	load_comments(_current_midi)


func _set_interaction_enabled(enabled: bool) -> void:
	_can_interact = enabled and _is_online_ready()
	_update_controls()
	for item in comments_list.list_items:
		if item != null and item.has_method("set_interaction_enabled"):
			item.set_interaction_enabled(_can_interact)


func _update_controls() -> void:
	like_btn.disabled = not _can_interact or _reaction_busy
	dislike_btn.disabled = not _can_interact or _reaction_busy
	send_btn.disabled = not _can_interact or _comment_busy
	input.editable = _can_interact and not _comment_busy


func _set_reaction_visual(reaction: String) -> void:
	like_btn.button_pressed = reaction == "like"
	dislike_btn.button_pressed = reaction == "dislike"


func _show_cached_counts(midi_hash: String) -> void:
	var cached: Dictionary = {}
	if ServiceHub.community != null:
		cached = ServiceHub.community.get_cached_counts(midi_hash)
	_set_counts(
		int(cached.get("like_count", 0)),
		int(cached.get("dislike_count", 0))
	)


func _set_counts(like_count: int, dislike_count: int) -> void:
	_set_button_count(like_btn, maxi(like_count, 0), 20)
	_set_button_count(dislike_btn, maxi(dislike_count, 0), 20)


func _set_button_count(button: Button, count: int, base_size: int) -> void:
	var value := str(count)
	button.text = value
	var shrink := maxi(value.length() - 5, 0) * 2
	GlassStyle.apply_font(button, "medium", maxi(base_size - shrink, 14))


func _handle_write_failure(result: Dictionary) -> void:
	var status := int(result.get("status", 0))
	var error := str(result.get("error", ""))
	var response_data = result.get("data")
	var api_error := str(response_data.get("error", "")) if response_data is Dictionary else ""
	if status == 401 or error in ["not_logged_in", "token_expired"]:
		_set_input_status("请先登录账号")
		_set_interaction_enabled(false)
	elif status == 403:
		_set_input_status("请先完成该谱面并成功上传非 W 成绩")
		_set_interaction_enabled(false)
	elif status == 404 and api_error == "comment_not_found":
		_set_input_status("该评论已不存在，请刷新后重试")
		_set_interaction_enabled(false)
	elif status == 404:
		_set_input_status("服务端未收录该谱面")
		_set_counts(0, 0)
		_set_interaction_enabled(false)
	elif status == 400:
		_set_input_status("提交内容无效")
	else:
		_set_input_status("在线操作失败，请稍后重试")
		_set_interaction_enabled(false)
		if _current_midi != null:
			_show_cached_counts(_current_midi.file_hash)
		_schedule_online_retry(result)


func _set_input_status(message: String, args: Array = []) -> void:
	_input_status_template = message
	_input_status_args = args
	_apply_input_status_text()


func _on_comment_interaction_invalidated(result: Dictionary) -> void:
	_handle_write_failure(result)


## 请求层失败时等待下一次在线心跳补刷；正常的 4xx 由用户状态变化触发刷新。
func _schedule_online_retry(result: Dictionary) -> void:
	var status := int(result.get("status", 0))
	if status == 0 or status >= 500 or (status >= 200 and status < 300):
		_retry_on_online_heartbeat = true


func _is_current_request(midi_hash: String, version: int) -> bool:
	return is_inside_tree() and version == _request_version \
		and _current_midi != null and _current_midi.file_hash == midi_hash


func _is_online_ready() -> bool:
	return ServiceHub.net != null \
		and ServiceHub.net.connect_state == NetManager.ConnectState.ONLINE \
		and ServiceHub.net.is_online
