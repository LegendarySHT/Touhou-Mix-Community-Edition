extends ListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const DEFAULT_AVATAR := preload("res://Resources/icon/NoAvatar.jpg")

## 点击条目请求展开成绩详情（携带完整成绩记录与条目在屏幕上的矩形）
signal detail_requested(record: Dictionary, source_rect: Rect2)

# 组件宽度缩放适配（手机面板宽 / 桌面面板窄，效果不同）：
# 面板宽度 ≥ SCALE_MAX_WIDTH 时子组件不缩放(1)，≤ SCALE_MIN_WIDTH 时缩到 SCALE_MIN_SCALE，中间线性过渡
const SCALE_MIN_WIDTH := 600.0
const SCALE_MAX_WIDTH := 800.0
const SCALE_MIN_SCALE := 0.8

# 使用玩家uid查找玩家信息？
var player_uid

## 当前条目对应的完整成绩记录（排行榜条目或本地最佳记录）
var _record: Dictionary = {}
## 头像加载代次：重新绑定头像时丢弃旧的异步回调
var _avatar_gen: int = 0
## 原始玩家名（空值回落为本地化占位文案）
var _player_name: String = ""

func _ready() -> void:
	resized.connect(_update_scale)
	call_deferred("_update_scale")
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)
	ThemeMGR.unregister_theme_applier(self)


## 语言切换：空玩家名的占位文案按当前语言刷新
func _on_language_changed(_language_index: int) -> void:
	if is_inside_tree():
		_apply_player_name()


## 应用 Shader Gradient 毛玻璃成绩卡片样式
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var normal := _make_box(
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.46),
		Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16))
	var hover := _make_box(
		Color(1, 1, 1, 0.68) if light else Color(0.031, 0.035, 0.051, 0.56),
		Color(accent.r, accent.g, accent.b, 0.65))
	var pressed := _make_box(
		Color(accent.r, accent.g, accent.b, 0.16 if light else 0.20),
		Color(accent.r, accent.g, accent.b, 0.85))
	var focus := _make_box(Color(0, 0, 0, 0), Color(accent.r, accent.g, accent.b, 0.85))
	focus.draw_center = false
	focus.set_border_width_all(2)
	add_theme_stylebox_override("normal", normal)
	add_theme_stylebox_override("hover", hover)
	add_theme_stylebox_override("pressed", pressed)
	add_theme_stylebox_override("hover_pressed", pressed.duplicate() as StyleBoxFlat)
	add_theme_stylebox_override("focus", focus)

	%Rank.add_theme_color_override("font_color", accent_text)
	if %Name.has_method("set_locked_color"):
		%Name.call("set_locked_color", primary)
	else:
		%Name.add_theme_color_override("font_color", primary)
	for lbl in [%Perfect, %Great, %Good, %Bad, %Miss]:
		(lbl as Label).add_theme_color_override("font_color", primary)
	%MaxCombo.add_theme_color_override("font_color", secondary)
	%Score.add_theme_color_override("font_color", primary)
	%Acc.add_theme_color_override("font_color", secondary)
	%PP.add_theme_color_override("font_color", accent_text)
	%PPUnit.add_theme_color_override("font_color", accent_text)
	var settings: LabelSettings = %ScoreRank.label_settings
	if settings:
		settings.font_color = accent_text
	%Avatar.set("corner_radius", 4.0)
	if %Name.has_method("refresh"):
		%Name.call("refresh")


func _make_box(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.14)
	sb.shadow_size = 8
	sb.shadow_offset = Vector2(0, 3)
	return sb

## 根据当前面板宽度更新各子组件字号与尺寸
func _update_scale() -> void:
	if not is_inside_tree():
		return
	var k := ThemeMGR.get_design_scale(get_viewport_rect().size)
	custom_minimum_size = Vector2(500.0 * k, 130.0 * k)
	var sc := _compute_scale(size.x / k) * k
	var hbox := get_node("HBox") as Control
	hbox.offset_left = 12.0 * k
	hbox.offset_right = -140.0 * k
	hbox.add_theme_constant_override("separation", maxi(1, roundi(12.0 * sc)))
	var font_sizes := {
		%Rank: ["medium", 24.0], %Name: ["semibold", 24.0],
		%Perfect: ["medium", 16.0], %Great: ["medium", 16.0], %Good: ["medium", 16.0],
		%Bad: ["medium", 16.0], %Miss: ["medium", 16.0], %MaxCombo: ["medium", 16.0],
		%Score: ["medium", 24.0], %Acc: ["regular", 15.0], %PP: ["display", 38.0], %PPUnit: ["medium", 16.0],
	}
	for lbl in font_sizes:
		var ctrl := lbl as Control
		var spec: Array = font_sizes[lbl]
		ctrl.scale = Vector2.ONE
		GlassStyle.apply_font(ctrl, str(spec[0]), maxi(1, roundi(float(spec[1]) * sc)))
	%ScoreRank.scale = Vector2.ONE
	var settings: LabelSettings = %ScoreRank.label_settings
	if settings:
		settings.font = GlassStyle.font("display", 30)
		settings.font_size = maxi(1, roundi(30.0 * sc))
	if %Name.has_method("refresh"):
		%Name.call("refresh")
	%Rank.custom_minimum_size.x = 44.0 * sc
	%ScoreRank.custom_minimum_size.x = 50.0 * sc
	%MaxCombo.custom_minimum_size.x = 80.0 * sc
	var vbox := get_node("HBox/VBox") as VBoxContainer
	vbox.add_theme_constant_override("separation", maxi(1, roundi(20.0 * sc)))
	var count_box := get_node("HBox/VBox/Count") as HBoxContainer
	count_box.add_theme_constant_override("separation", maxi(1, roundi(10.0 * sc)))
	# 右侧成绩与 PP 使用固定锚点偏移，按基准高度换算避免与相邻文字重叠
	%Score.offset_left = -194.0 * k
	%Score.offset_top = 6.0 * k
	%Score.offset_right = -102.0 * k
	%Score.offset_bottom = 40.0 * k
	%Acc.offset_left = 12.0 * k
	%PP.offset_left = -90.0 * k
	%PP.offset_top = -18.0 * k
	%PP.offset_right = -42.0 * k
	%PPUnit.offset_transform_position = Vector2(5.0 * k, 10.0 * k)
	# 头像通过最小尺寸参与 HBox 排布，同时跟随面板宽度缩放
	var avatar_px := roundf(80.0 * sc)
	var avatar := %Avatar as Control
	avatar.custom_minimum_size = Vector2(avatar_px, avatar_px)
	avatar.scale = Vector2.ONE

## 线性缩放系数：宽度越窄缩放越小
func _compute_scale(width: float) -> float:
	if width >= SCALE_MAX_WIDTH:
		return 1.0
	if width <= SCALE_MIN_WIDTH:
		return SCALE_MIN_SCALE
	return lerpf(SCALE_MIN_SCALE, 1.0, (width - SCALE_MIN_WIDTH) / (SCALE_MAX_WIDTH - SCALE_MIN_WIDTH))

func setup_score(rank, score, scoreRank, accuracy, pp: float, max_combo: int, perfect_ctn: int, great_ctn: int, good_ctn: int, bad_ctn: int, miss_ctn: int):
	_update_scale()
	%Rank.text = str(rank)
	%Score.text = str(score)
	%ScoreRank.text = str(scoreRank)

	%Acc.text = "%.2f%%" % accuracy
	%PP.text = "%.2f" % pp

	%MaxCombo.text = str(max_combo)
	%Perfect.text = str(perfect_ctn)
	%Great.text = str(great_ctn)
	%Good.text = str(good_ctn)
	%Bad.text = str(bad_ctn)
	%Miss.text = str(miss_ctn)

## 加载玩家头像：先立即显示默认图，再读本地图片缓存占位，在线时继续刷新。
## avatar_url 为相对路径（如 /avatars/xxx.jpg），空则保持默认。
func setup_avatar(avatar_url: String) -> void:
	_avatar_gen += 1
	var gen := _avatar_gen
	%Avatar.texture = DEFAULT_AVATAR
	var avatar_path := avatar_url.strip_edges()
	if avatar_path.is_empty() or ServiceHub.net == null:
		return
	var full_url := avatar_path
	if not full_url.begins_with("http://") and not full_url.begins_with("https://"):
		var server_url := str(ServiceHub.net.server_url)
		if server_url.is_empty():
			return
		full_url = "%s%s" % [server_url, avatar_path]
	HttpImageLoader.load_cached(full_url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _avatar_gen:
			return
		if tex != null:
			%Avatar.texture = tex
	)
	if not ServiceHub.net.is_online:
		return
	HttpImageLoader.load(full_url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _avatar_gen:
			return
		if tex != null:
			%Avatar.texture = tex
	)

## 设置中途退出（W 评级）状态：整体半透明以区分正常完成记录
func set_withdraw_state(withdraw: bool) -> void:
	modulate.a = 0.4 if withdraw else 1.0

## 设置行内显示的玩家名（空值回落为当前语言的占位文案）
func setup_player_name(player_name: String) -> void:
	_player_name = player_name
	_apply_player_name()

func _apply_player_name() -> void:
	var name_text := _player_name if not _player_name.is_empty() else I18n.t("未知玩家")
	if %Name.has_method("set_scroll_text"):
		%Name.call("set_scroll_text", name_text)
	else:
		%Name.text = name_text

func setup_player_info(uid):
	player_uid = uid
	# 头像，玩家名
	

## 设置条目对应的完整成绩记录，点击时随详情请求发出
func set_record(record: Dictionary) -> void:
	_record = record.duplicate(true)
	if _record.has("uid"):
		player_uid = _record.get("uid")
	elif _record.has("userId"):
		player_uid = _record.get("userId")


# 展开该玩家的相关信息
func _on_btn_pressed():
	if _record.is_empty():
		GLogger.warning("ScoreListItem: 成绩记录为空，无法打开详情")
		return
	detail_requested.emit(_record, get_global_rect())
