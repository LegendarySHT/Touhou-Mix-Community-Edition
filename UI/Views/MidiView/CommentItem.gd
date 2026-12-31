extends ListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 单条评论：展示用户信息，并以服务端目标状态切换点赞。

signal interaction_invalidated(result: Dictionary)

@onready var like_btn: Button = $HBox/VBox/Foot/Like


func _ready() -> void:
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	refresh_layout()


func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)


## 按当前界面比例缩放评论卡片最小尺寸、内边距与字号（不重刷主题配色）
func refresh_layout() -> void:
	_apply_layout_scale(ThemeMGR.get_design_scale(get_viewport_rect().size))

func _apply_layout_scale(k: float) -> void:
	_apply_card_stylebox(k)
	custom_minimum_size = Vector2(540.0 * k, 112.0 * k)
	var hbox := get_node("HBox") as Control
	hbox.add_theme_constant_override("separation", roundi(16.0 * k))
	var avatar := get_node("HBox/Avator") as Control
	avatar.custom_minimum_size = Vector2(56.0 * k, 56.0 * k)
	var vbox := get_node("HBox/VBox") as Control
	vbox.add_theme_constant_override("separation", roundi(6.0 * k))
	var head := get_node("HBox/VBox/Head") as Control
	head.add_theme_constant_override("separation", roundi(8.0 * k))
	for path in ["HBox/VBox/Head/Name", "HBox/VBox/Head/Time"]:
		var lbl := get_node(path) as Control
		lbl.custom_minimum_size.y = 30.0 * k
	var content := get_node("HBox/VBox/Content") as Control
	content.custom_minimum_size.x = 100.0 * k
	var foot := get_node("HBox/VBox/Foot") as Control
	foot.add_theme_constant_override("separation", roundi(8.0 * k))
	like_btn.custom_minimum_size = Vector2(64.0 * k, 32.0 * k)
	like_btn.add_theme_constant_override("h_separation", roundi(8.0 * k))
	like_btn.add_theme_constant_override("icon_max_width", roundi(18.0 * k))
	_apply_like_font(k)
	var name_label := get_node("HBox/VBox/Head/Name") as Label
	var time_label := get_node("HBox/VBox/Head/Time") as Label
	var content_label := get_node("HBox/VBox/Content") as Label
	GlassStyle.apply_font(name_label, "medium", maxi(1, roundi(20.0 * k)))
	GlassStyle.apply_font(time_label, "regular", maxi(1, roundi(15.0 * k)))
	GlassStyle.apply_font(content_label, "regular", maxi(1, roundi(19.0 * k)))

func _apply_like_font(k: float) -> void:
	var shrink := maxi(like_btn.text.length() - 3, 0) * 2
	GlassStyle.apply_font(like_btn, "medium", maxi(1, roundi(maxf(16.0 - shrink, 12.0) * k)))

## 评论卡片与点赞按钮配色由 CommentCard / CommentAvatar / CommentLikeButton 主题变体提供
func apply_theme() -> void:
	_apply_card_stylebox(ThemeMGR.get_design_scale(get_viewport_rect().size))

## 按缩放系数重建卡片样式盒覆盖：主题变体的 panel 样式盒为共享资源，直接改写会触发全局主题刷新
func _apply_card_stylebox(k: float) -> void:
	if has_theme_stylebox_override("panel"):
		remove_theme_stylebox_override("panel")
	var source := get_theme_stylebox("panel") as StyleBoxFlat
	if source == null:
		GLogger.error("评论卡片缺少 panel 样式盒", "CommentItem")
		return
	var card_sb := source.duplicate() as StyleBoxFlat
	card_sb.content_margin_left = 16.0 * k
	card_sb.content_margin_top = 12.0 * k
	card_sb.content_margin_right = 16.0 * k
	card_sb.content_margin_bottom = 12.0 * k
	card_sb.shadow_size = roundi(10.0 * k)
	card_sb.shadow_offset = Vector2(0.0, 3.0 * k)
	add_theme_stylebox_override("panel", card_sb)

var _comment_id: int = 0
var _liked_by_me: bool = false
var _can_interact: bool = false
var _busy: bool = false
var _comment_data: Dictionary = {}

func setup_comment(comment: Dictionary, can_interact: bool = false) -> void:
	_comment_data = comment
	_comment_id = int(comment.get("id", 0))
	_liked_by_me = bool(comment.get("likedByMe", false))

	$HBox/VBox/Head/Name.text = str(comment.get("username", "Anonymous"))
	$HBox/VBox/Head/Time.text = _format_created_at(str(comment.get("createdAt", "")))
	$HBox/VBox/Content.text = str(comment.get("content", ""))
	_set_like_count(int(comment.get("likeCount", 0)))
	like_btn.button_pressed = _liked_by_me
	set_interaction_enabled(can_interact)

	var avatar_url = comment.get("avatarUrl")
	setup_avatar(str(avatar_url) if avatar_url != null else "")


func set_interaction_enabled(enabled: bool) -> void:
	_can_interact = enabled
	like_btn.disabled = not _can_interact or _busy or _comment_id <= 0


func _on_like_pressed() -> void:
	if not _can_interact or _busy or _comment_id <= 0 or ServiceHub.community == null:
		like_btn.button_pressed = _liked_by_me
		return
	var target := not _liked_by_me
	_busy = true
	like_btn.button_pressed = target
	like_btn.disabled = true
	var result: Dictionary = await ServiceHub.community.set_comment_like(_comment_id, target)
	var data = result.get("data")
	if result.get("ok", false) and not data is Dictionary:
		result = {
			"ok": false,
			"status": int(result.get("status", 0)),
			"data": null,
			"error": "invalid_response",
		}
	if result.get("ok", false) and data is Dictionary:
		_liked_by_me = bool(data.get("likedByMe", false))
		_comment_data["likedByMe"] = _liked_by_me
		_comment_data["likeCount"] = int(data.get("likeCount", 0))
	if not is_inside_tree() or is_queued_for_deletion():
		return
	_busy = false
	if not result.get("ok", false):
		like_btn.button_pressed = _liked_by_me
		_can_interact = false
		set_interaction_enabled(false)
		interaction_invalidated.emit(result)
		return
	if data is Dictionary:
		_set_like_count(int(data.get("likeCount", 0)))
	like_btn.button_pressed = _liked_by_me
	set_interaction_enabled(_can_interact)


func _set_like_count(count: int) -> void:
	like_btn.text = str(maxi(count, 0))
	_apply_like_font(ThemeMGR.get_design_scale(get_viewport_rect().size))


## ASP.NET Core 返回 UTC ISO-8601；按设备本地时区显示到分钟。解析失败时保留原文。
func _format_created_at(value: String) -> String:
	if value.is_empty():
		return ""
	var unix_time := TimeFormat.parse_iso8601(value)
	if unix_time < 0:
		return value.replace("T", " ").trim_suffix("Z")
	return TimeFormat.format_local(unix_time, false)


## avatarUrl 为服务端相对路径；空值保留场景默认头像。
func setup_avatar(avatar_url: String) -> void:
	if avatar_url.is_empty() or ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	var img_node := get_node_or_null("HBox/Avator/Img")
	if img_node == null:
		return
	var full_url := "%s%s" % [ServiceHub.net.server_url, avatar_url]
	HttpImageLoader.load(full_url, self, func(tex: Texture2D) -> void:
		if tex and is_instance_valid(img_node):
			img_node.texture = tex
	)
