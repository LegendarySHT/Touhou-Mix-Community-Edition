extends ListItemBase

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

# 组件宽度缩放适配（手机面板宽 / 桌面面板窄，效果不同）：
# 面板宽度 ≥ SCALE_MAX_WIDTH 时子组件不缩放(1)，≤ SCALE_MIN_WIDTH 时缩到 SCALE_MIN_SCALE，中间线性过渡
const SCALE_MIN_WIDTH := 600.0
const SCALE_MAX_WIDTH := 800.0
const SCALE_MIN_SCALE := 0.8

# 使用玩家uid查找玩家信息？
var player_uid

func _ready() -> void:
	resized.connect(_update_scale)
	call_deferred("_update_scale")
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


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

	GlassStyle.apply_font(%Rank, "medium", 24)
	GlassStyle.apply_font(%Name, "semibold", 24)
	GlassStyle.apply_font(%Perfect, "medium", 16)
	GlassStyle.apply_font(%Great, "medium", 16)
	GlassStyle.apply_font(%Good, "medium", 16)
	GlassStyle.apply_font(%Bad, "medium", 16)
	GlassStyle.apply_font(%Miss, "medium", 16)
	GlassStyle.apply_font(%MaxCombo, "medium", 16)
	GlassStyle.apply_font(%Score, "medium", 24)
	GlassStyle.apply_font(%Acc, "regular", 15)
	GlassStyle.apply_font(%PP, "display", 38)
	GlassStyle.apply_font(%PPUnit, "medium", 16)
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
		settings.font = GlassStyle.font("display", 30)
		settings.font_size = 30
		settings.font_color = accent_text
	%Avatar.set("corner_radius", 4.0)
	if %Name.has_method("refresh"):
		%Name.call("refresh")
	_update_scale()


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

## 根据当前面板宽度更新各子组件尺寸（缩放 pivot 由 tscn 配置，各子节点独立缩放）
func _update_scale() -> void:
	var k := maxf(get_viewport_rect().size.y / 1080.0, 0.01)
	custom_minimum_size = Vector2(500.0 * k, 130.0 * k)
	var hbox := get_node_or_null("HBox") as Control
	if hbox != null:
		hbox.offset_left = 12.0 * k
		hbox.offset_right = -140.0 * k
		hbox.add_theme_constant_override("separation", roundi(12.0 * k))
	var sc := _compute_scale(size.x / k) * k
	var settings: LabelSettings = %ScoreRank.label_settings
	if settings:
		settings.font_size = 30
	for child in [%Rank, %PP, %PPUnit, %Score, %Acc, %ScoreRank, %Name, %Perfect, %Great, %Good, %Bad, %Miss, %MaxCombo]:
		child.scale = Vector2.ONE * sc
	# 头像通过最小尺寸参与 HBox 排布，同时跟随面板宽度缩放
	var avatar_px := roundf(64.0 * sc)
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

## 加载玩家头像：avatar_url 为相对路径（如 /avatars/xxx.jpg），空则保持默认
func setup_avatar(avatar_url: String) -> void:
	if avatar_url.is_empty():
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	var full_url := "%s%s" % [ServiceHub.net.server_url, avatar_url]
	HttpImageLoader.load(full_url, self, func(tex: Texture2D) -> void:
		if tex and is_instance_valid(%Avatar):
			%Avatar.texture = tex
	)

## 设置中途退出（W 评级）状态：整体半透明以区分正常完成记录
func set_withdraw_state(withdraw: bool) -> void:
	modulate.a = 0.4 if withdraw else 1.0

## 设置行内显示的玩家名（空值回落为默认文案）
func setup_player_name(player_name: String) -> void:
	var name_text := player_name if not player_name.is_empty() else "Anonymous"
	if %Name.has_method("set_scroll_text"):
		%Name.call("set_scroll_text", name_text)
	else:
		%Name.text = name_text

func setup_player_info(uid):
	player_uid = uid
	# 头像，玩家名
	

# 展开该玩家的相关信息
func _on_btn_pressed():
	pass
