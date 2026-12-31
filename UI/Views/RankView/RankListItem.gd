extends Button
class_name RankListItem

## 全服玩家排行榜行项（VirtualList 池化复用）
## 展示字段与服务端 /api/scores/player-leaderboard 的 entries 对齐：
##   rank / username / displayName / avatarUrl / totalPp / playDurationMs /
##   avgAccuracy / totalScore / totalPlays / sCount / aCount / bCount

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const DEFAULT_AVATAR := preload("res://Resources/icon/NoAvatar.jpg")

const RANK_GOLD := Color("#FFD54A")
const RANK_SILVER := Color("#C8D0E0")
const RANK_BRONZE := Color("#D08A52")

var _entry: Dictionary = {}
var _is_self: bool = false
var _is_target: bool = false
## 玩家真实显示名（空表示无名字，显示「未知玩家」占位词）
var _display_name: String = ""
## 头像异步回调代次：池项换绑到别的玩家后丢弃旧请求的结果
var _avatar_gen: int = 0

func _ready() -> void:
	focus_mode = Control.FOCUS_ALL
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	# 显示名与提示统一由 I18n 产出译文，关闭自动翻译避免二次翻译
	%DisplayName.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)

func _exit_tree() -> void:
	if I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	ThemeMGR.unregister_theme_applier(self)

## 语言切换：重算显示名占位词与提示
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or _entry.is_empty():
		return
	_apply_name_and_tooltip()

func apply_theme() -> void:
	if ThemeMGR == null:
		return
	GlassStyle.apply_font(%RankLabel, "display", 26)
	GlassStyle.apply_font(%DisplayName, "semibold", 22)
	GlassStyle.apply_font(%Username, "regular", 14)
	GlassStyle.apply_font(%PPValue, "display", 26)
	GlassStyle.apply_font(%DurationValue, "medium", 18)
	GlassStyle.apply_font(%AccuracyValue, "medium", 18)
	GlassStyle.apply_font(%ScoreValue, "medium", 18)
	GlassStyle.apply_font(%PlaysValue, "medium", 18)
	GlassStyle.apply_font(%SCount, "semibold", 18)
	GlassStyle.apply_font(%ACount, "semibold", 18)
	GlassStyle.apply_font(%BCount, "semibold", 18)
	for caption in [%PPCaption, %DurationCaption, %AccuracyCaption, %ScoreCaption,
			%PlaysCaption, %SCaption, %ACaption, %BCaption]:
		GlassStyle.apply_font(caption, "label", 12)
	%SCount.add_theme_color_override("font_color", _grade_color("S"))
	%ACount.add_theme_color_override("font_color", _grade_color("A"))
	%BCount.add_theme_color_override("font_color", _grade_color("B"))
	theme_type_variation = &"RankRowSelf" if _is_self else &"RankRow"
	if not _entry.is_empty():
		_refresh_row_state()

func _grade_color(grade: String) -> Color:
	match grade:
		"S":
			return ThemeMGR.get_color("warning")
		"A":
			return ThemeMGR.get_color("success")
		_:
			return ThemeMGR.get_color("info")

## 绑定一条榜单数据；self_username 用于高亮自己的行，target_username 为当前查看的玩家
func setup_entry(entry: Dictionary, self_username: String = "",
		target_username: String = "") -> void:
	_entry = entry
	var username := _text(entry.get("username", ""))
	_is_self = _same_user(username, self_username)
	_is_target = _same_user(username, target_username)
	var rank := int(entry.get("rank", 0))
	%RankLabel.text = "#%d" % rank if rank > 0 else "-"
	var display := _text(entry.get("displayName", ""))
	if display.is_empty():
		display = username
	_display_name = display
	var subline := ""
	if not username.is_empty() and username != display:
		subline = "@" + username
	%Username.text = subline
	%Username.visible = not subline.is_empty()
	%PPValue.text = "%.2f" % float(entry.get("totalPp", 0.0))
	var seconds := int(float(entry.get("playDurationMs", 0)) / 1000.0)
	var duration := StoreIcons.format_duration(seconds)
	%DurationValue.text = duration if not duration.is_empty() else "0:00"
	%AccuracyValue.text = "%.2f%%" % (float(entry.get("avgAccuracy", 0.0)) * 100.0)
	%ScoreValue.text = StoreIcons.format_score(int(entry.get("totalScore", 0)))
	%PlaysValue.text = StoreIcons.format_score(int(entry.get("totalPlays", 0)))
	%SCount.text = str(int(entry.get("sCount", 0)))
	%ACount.text = str(int(entry.get("aCount", 0)))
	%BCount.text = str(int(entry.get("bCount", 0)))
	_apply_name_and_tooltip()
	_refresh_row_state()
	_load_avatar(_text(entry.get("avatarUrl", "")))

## 按当前语言刷新显示名（无名字时用占位词）与悬停提示
func _apply_name_and_tooltip() -> void:
	var display := _display_name if not _display_name.is_empty() else I18n.t("未知玩家")
	if %DisplayName.has_method("set_scroll_text"):
		%DisplayName.call("set_scroll_text", display)
	else:
		%DisplayName.text = display
	var target_display := display if _is_target else I18n.t("玩家")
	tooltip_text = I18n.fmt("查看 %s 的资料", [target_display])

func _refresh_row_state() -> void:
	theme_type_variation = &"RankRowSelf" if _is_self else &"RankRow"
	var rank := int(_entry.get("rank", 0))
	%RankLabel.add_theme_color_override("font_color", _rank_color(rank))

func _rank_color(rank: int) -> Color:
	var light := GlassStyle.is_light()
	match rank:
		1:
			return RANK_GOLD.darkened(0.25) if light else RANK_GOLD
		2:
			return RANK_SILVER.darkened(0.30) if light else RANK_SILVER
		3:
			return RANK_BRONZE.darkened(0.25) if light else RANK_BRONZE
		_:
			return GlassStyle.accent_text("violet")

## 头像：先立即显示默认图，再本地缓存占位 + 在线刷新；池项换绑后丢弃旧回调
func _load_avatar(avatar_url: String) -> void:
	_avatar_gen += 1
	var gen := _avatar_gen
	%Avatar.texture = DEFAULT_AVATAR
	if avatar_url.is_empty() or ServiceHub.net == null:
		return
	var url := avatar_url
	if not url.begins_with("http://") and not url.begins_with("https://"):
		url = "%s%s" % [ServiceHub.net.server_url, url]
	HttpImageLoader.load_cached(url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _avatar_gen:
			return
		if tex != null:
			%Avatar.texture = tex
	)
	if not ServiceHub.net.is_online:
		return
	HttpImageLoader.load(url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _avatar_gen:
			return
		if tex != null:
			%Avatar.texture = tex
	)

func _text(raw: Variant) -> String:
	if raw == null:
		return ""
	var value := str(raw).strip_edges()
	if value == "<null>":
		return ""
	return value

func _same_user(a: String, b: String) -> bool:
	var target := b.strip_edges()
	return not target.is_empty() and a.strip_edges().to_lower() == target.to_lower()
