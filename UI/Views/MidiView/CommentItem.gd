extends ListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 单条评论：展示用户信息，并以服务端目标状态切换点赞。

signal interaction_invalidated(result: Dictionary)

@onready var like_btn: Button = $HBox/VBox/Foot/Like


func _ready() -> void:
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


## 按当前界面比例缩放评论卡片最小尺寸、内边距与字号
func _apply_layout_scale(k: float) -> void:
	custom_minimum_size = Vector2(540.0 * k, 112.0 * k)
	var hbox := get_node_or_null("HBox") as Control
	if hbox:
		hbox.add_theme_constant_override("separation", roundi(16.0 * k))
	var avatar := get_node_or_null("HBox/Avator") as Control
	if avatar:
		avatar.custom_minimum_size = Vector2(56.0 * k, 56.0 * k)
	var vbox := get_node_or_null("HBox/VBox") as Control
	if vbox:
		vbox.add_theme_constant_override("separation", roundi(6.0 * k))
	var head := get_node_or_null("HBox/VBox/Head") as Control
	if head:
		head.add_theme_constant_override("separation", roundi(8.0 * k))
	for path in ["HBox/VBox/Head/Name", "HBox/VBox/Head/Time"]:
		var lbl := get_node_or_null(path) as Control
		if lbl:
			lbl.custom_minimum_size.y = 30.0 * k
	var content := get_node_or_null("HBox/VBox/Content") as Control
	if content:
		content.custom_minimum_size.x = 100.0 * k
	var foot := get_node_or_null("HBox/VBox/Foot") as Control
	if foot:
		foot.add_theme_constant_override("separation", roundi(8.0 * k))
	if like_btn != null:
		like_btn.custom_minimum_size = Vector2(64.0 * k, 32.0 * k)
		like_btn.add_theme_constant_override("h_separation", roundi(8.0 * k))
		like_btn.add_theme_constant_override("icon_max_width", roundi(18.0 * k))
		like_btn.add_theme_font_size_override("font_size", maxi(1, roundi(16.0 * k)))

## 应用 Shader Gradient 毛玻璃卡片样式
func apply_theme() -> void:
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	_apply_layout_scale(k)
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent := GlassStyle.accent_fill("violet")
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.44)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 16.0 * k
	sb.content_margin_top = 12.0 * k
	sb.content_margin_right = 16.0 * k
	sb.content_margin_bottom = 12.0 * k
	sb.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.32)
	sb.shadow_size = roundi(10.0 * k)
	sb.shadow_offset = Vector2(0.0, 3.0 * k)
	add_theme_stylebox_override("panel", sb)
	GlassStyle.apply_font(get_node("HBox/VBox/Head/Name") as Label, "medium", maxi(1, roundi(20.0 * k)))
	GlassStyle.apply_font(get_node("HBox/VBox/Head/Time") as Label, "regular", maxi(1, roundi(15.0 * k)))
	GlassStyle.apply_font(get_node("HBox/VBox/Content") as Label, "regular", maxi(1, roundi(19.0 * k)))
	GlassStyle.apply_font(like_btn, "medium", maxi(1, roundi(16.0 * k)))
	(get_node("HBox/VBox/Head/Name") as Label).add_theme_color_override("font_color", primary)
	(get_node("HBox/VBox/Head/Time") as Label).add_theme_color_override("font_color", secondary)
	(get_node("HBox/VBox/Content") as Label).add_theme_color_override("font_color", primary)
	like_btn.add_theme_color_override("font_color", GlassStyle.text_secondary())
	like_btn.add_theme_color_override("font_pressed_color", GlassStyle.accent_text("violet"))
	like_btn.add_theme_color_override("font_hover_color", GlassStyle.accent_text("violet"))
	like_btn.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())
	like_btn.add_theme_color_override("icon_normal_color", GlassStyle.text_secondary())
	like_btn.add_theme_color_override("icon_pressed_color", GlassStyle.accent_text("violet"))
	var avatar_node := get_node_or_null("HBox/Avator") as PanelContainer
	if avatar_node:
		var avatar_sb := avatar_node.get_theme_stylebox("panel") as StyleBoxFlat
		if avatar_sb:
			avatar_sb.border_color = Color(accent.r, accent.g, accent.b, 0.65)
			avatar_sb.set_border_width_all(1)
			avatar_sb.set_corner_radius_all(4)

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
	var value := str(maxi(count, 0))
	like_btn.text = value
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	var shrink := maxi(value.length() - 3, 0) * 2
	GlassStyle.apply_font(like_btn, "medium", maxi(1, roundi(maxf(16.0 - shrink, 12.0) * k)))


## ASP.NET Core 返回 UTC ISO-8601；按系统时区显示到分钟。解析失败时保留原文。
func _format_created_at(value: String) -> String:
	if value.is_empty():
		return ""
	var unix_time := int(Time.get_unix_time_from_datetime_string(value))
	if unix_time <= 0:
		return value.replace("T", " ").trim_suffix("Z")
	var zone: Dictionary = Time.get_time_zone_from_system()
	var local_time := unix_time + int(zone.get("bias", 0)) * 60
	var dt: Dictionary = Time.get_datetime_dict_from_unix_time(local_time)
	return "%04d-%02d-%02d %02d:%02d" % [
		int(dt.get("year", 0)), int(dt.get("month", 0)), int(dt.get("day", 0)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0))
	]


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
