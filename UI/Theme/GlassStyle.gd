extends RefCounted
## Shader Gradient 风格全局样式工具：配色令牌、系统无衬线字体、毛玻璃材质与样式盒。

const GLASS_SHADER := preload("res://UI/Theme/GlassPanel.gdshader")

const CANVAS_BLACK := Color("#08090D")
const LIGHT_BASE := Color("#EDEFF4")
const TEXT_DARK := Color("#EDEEF2")
const TEXT_LIGHT := Color("#2F3342")
const VIOLET := Color("#7C5CFF")
const VIOLET_HOVER := Color("#8F72FF")
const CYAN := Color("#22D3EE")
const PINK := Color("#F472B6")

const FONT_FAMILIES: Array[String] = [
	"Inter", "Noto Sans CJK SC", "Noto Sans SC", "Source Han Sans SC",
	"Microsoft YaHei", "PingFang SC", "sans-serif",
]

static var _font_cache: Dictionary = {}
static var _base_cache: Dictionary = {}

## 当前是否浅色外观
static func is_light() -> bool:
	return ThemeMGR != null and ThemeMGR.get_appearance() == "light"

## 主文字色
static func text_primary() -> Color:
	return TEXT_LIGHT if is_light() else TEXT_DARK

## 次级文字色
static func text_secondary() -> Color:
	if is_light():
		return Color(TEXT_LIGHT.r, TEXT_LIGHT.g, TEXT_LIGHT.b, 0.68)
	return Color(0.929, 0.933, 0.949, 0.66)

## 弱化说明文字色
static func text_dim() -> Color:
	if is_light():
		return Color(TEXT_LIGHT.r, TEXT_LIGHT.g, TEXT_LIGHT.b, 0.50)
	return Color(0.929, 0.933, 0.949, 0.46)

## 状态提示文字色（纯文字提示不加重底色/描边）
static func status_text_color(tone: String = "neutral") -> Color:
	match tone:
		"accent":
			return accent_text("violet")
		"success":
			return accent_text("cyan")
		"error":
			return accent_text("pink")
		_:
			return text_primary()

## 强调色填充（用于按钮、进度条、色条）
static func accent_fill(key: String = "violet") -> Color:
	var light := is_light()
	match key:
		"cyan":
			return Color("#0891B2") if light else CYAN
		"pink":
			return Color("#DB2777") if light else PINK
		_:
			return Color("#5B3FE0") if light else VIOLET

## 强调色文字（在玻璃底上保证可读）
static func accent_text(key: String = "violet") -> Color:
	var light := is_light()
	match key:
		"cyan":
			return Color("#0E7490") if light else Color("#67E8F9")
		"pink":
			return Color("#BE185D") if light else Color("#F9A8D4")
		_:
			return Color("#5B3FE0") if light else Color("#B4A3FF")

## 字体：regular / medium / semibold / display（紧凑大字）/ title（紧凑标题）/ label（宽字距标签）
static func font(kind: String, size: int = 16) -> Font:
	var key := "%s:%d" % [kind, size]
	if _font_cache.has(key):
		return _font_cache[key]
	var base := _base_font(kind)
	var f: Font = base
	match kind:
		"display":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = -maxi(1, int(round(float(size) * 0.025)))
			f = fv
		"title":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = -maxi(1, int(round(float(size) * 0.015)))
			f = fv
		"label":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = maxi(1, int(round(float(size) * 0.12)))
			f = fv
	_font_cache[key] = f
	return f

static func _base_font(kind: String) -> SystemFont:
	if _base_cache.has(kind):
		return _base_cache[kind]
	var weight := 400
	match kind:
		"medium", "label":
			weight = 500
		"semibold", "display", "title":
			weight = 600
	var sf := SystemFont.new()
	var names := PackedStringArray()
	for n in FONT_FAMILIES:
		names.append(n)
	sf.font_names = names
	sf.font_weight = weight
	sf.allow_system_fallback = true
	_base_cache[kind] = sf
	return sf

## 给控件写入字体与字号
static func apply_font(control: Control, kind: String, size: int) -> void:
	if control == null:
		return
	control.add_theme_font_override("font", font(kind, size))
	control.add_theme_font_size_override("font_size", size)

## 给控件挂毛玻璃材质（只作用于控件自身的 StyleBox 绘制，不会影响子节点内容）
## variant: band / panel / card / bare；accent_key 非空时在底部绘制 2px 强调线
static func configure_glass(control: Control, variant: String = "panel", accent_key: String = "",
		accent_override: Color = Color(0, 0, 0, 0)) -> ShaderMaterial:
	if control == null:
		return null
	var mat: ShaderMaterial = null
	if control.has_meta("_glass_mat"):
		mat = control.get_meta("_glass_mat") as ShaderMaterial
	if mat == null:
		mat = ShaderMaterial.new()
		mat.shader = GLASS_SHADER
		control.material = mat
		control.set_meta("_glass_mat", mat)
		control.resized.connect(_sync_glass_size.bind(control, mat))
	mat.set_shader_parameter("rect_size", control.size)
	var light := is_light()
	match variant:
		"band":
			# 顶部成绩横带：更厚的暗色玻璃，左右通栏
			mat.set_shader_parameter("tint", Color(1, 1, 1, 0.52) if light else Color(0.031, 0.035, 0.051, 0.48))
			mat.set_shader_parameter("fill", Color(1, 1, 1, 0.16) if light else Color(1, 1, 1, 0.045))
			mat.set_shader_parameter("border_color", Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16))
			mat.set_shader_parameter("radius", 0.0)
			mat.set_shader_parameter("blur_lod", 2.5)
		"bare":
			# 头像底：玻璃填充 + 较亮描边
			mat.set_shader_parameter("tint", Color(1, 1, 1, 0.38) if light else Color(0.031, 0.035, 0.051, 0.36))
			mat.set_shader_parameter("fill", Color(1, 1, 1, 0.22) if light else Color(1, 1, 1, 0.08))
			mat.set_shader_parameter("border_color", Color(0.36, 0.25, 0.88, 0.55) if light else Color(0.71, 0.64, 1.0, 0.5))
			mat.set_shader_parameter("radius", 4.0)
			mat.set_shader_parameter("blur_lod", 2.0)
		"card":
			# 小卡片：更通透的浅玻璃
			mat.set_shader_parameter("tint", Color(1, 1, 1, 0.38) if light else Color(0.031, 0.035, 0.051, 0.36))
			mat.set_shader_parameter("fill", Color(1, 1, 1, 0.24) if light else Color(1, 1, 1, 0.075))
			mat.set_shader_parameter("border_color", Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.17))
			mat.set_shader_parameter("radius", 4.0)
			mat.set_shader_parameter("blur_lod", 2.5)
		_:
			# 大面板：较厚的暗色玻璃，透出流动渐变
			mat.set_shader_parameter("tint", Color(1, 1, 1, 0.48) if light else Color(0.031, 0.035, 0.051, 0.50))
			mat.set_shader_parameter("fill", Color(1, 1, 1, 0.22) if light else Color(1, 1, 1, 0.05))
			mat.set_shader_parameter("border_color", Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16))
			mat.set_shader_parameter("radius", 4.0)
			mat.set_shader_parameter("blur_lod", 3.0)
	# 底部强调色条
	var accent := Color(0, 0, 0, 0)
	var has_accent := false
	if accent_key != "":
		accent = accent_fill(accent_key)
		accent.a = 0.9
		has_accent = true
	if accent_override.a > 0.0:
		accent = accent_override
		has_accent = true
	mat.set_shader_parameter("accent_color", accent)
	mat.set_shader_parameter("accent_bottom", 2.0 if has_accent else 0.0)
	# 柔和阴影：沿用 StyleBox 的 shadow 区域，实际由着色器绘制
	var shadow_size := 0.0
	var sb := control.get_theme_stylebox("panel") as StyleBoxFlat
	if sb == null:
		sb = control.get_theme_stylebox("normal") as StyleBoxFlat
	if sb != null:
		shadow_size = float(sb.shadow_size)
	mat.set_shader_parameter("shadow_size", shadow_size)
	mat.set_shader_parameter("shadow_color", Color(0.02, 0.02, 0.03, 0.20) if light else Color(0.0, 0.0, 0.0, 0.42))
	return mat

static func _sync_glass_size(control: Control, mat: ShaderMaterial) -> void:
	if is_instance_valid(mat) and is_instance_valid(control):
		mat.set_shader_parameter("rect_size", control.size)

## 给 Label（旗帜、状态提示等）套上半透明玻璃样式盒
static func apply_label_glass(label: Label, accent_key: String = "", radius: float = 4.0,
		margin_h: float = 16.0, margin_v: float = 6.0, dark_fill: bool = false) -> void:
	if label == null:
		return
	var light := is_light()
	var sb := StyleBoxFlat.new()
	if dark_fill:
		sb.bg_color = Color(1, 1, 1, 0.62) if light else Color(0.031, 0.035, 0.051, 0.60)
	else:
		sb.bg_color = Color(1, 1, 1, 0.30) if light else Color(1, 1, 1, 0.08)
	var accent := accent_text(accent_key) if accent_key != "" else text_primary()
	if not dark_fill:
		sb.bg_color = sb.bg_color.lerp(Color(accent.r, accent.g, accent.b, sb.bg_color.a), 0.14)
	sb.border_color = Color(accent.r, accent.g, accent.b, 0.45 if light else 0.5)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(int(round(radius)))
	sb.content_margin_left = margin_h
	sb.content_margin_right = margin_h
	sb.content_margin_top = margin_v
	sb.content_margin_bottom = margin_v
	label.add_theme_stylebox_override("normal", sb)
	label.add_theme_color_override("font_color", accent)

## 主操作按钮（重试上传）：唯一的紫色实心 CTA，白图标，带柔和紫色发光
static func apply_violet_button(button: Button) -> void:
	if button == null:
		return
	var light := is_light()
	var base := accent_fill("violet")
	var normal := _make_button_box(base, 4.0)
	normal.shadow_color = Color(base.r, base.g, base.b, 0.30)
	normal.shadow_size = 14
	var hover := _make_button_box(base.lightened(0.14) if not light else base.lightened(0.10), 4.0)
	hover.shadow_color = Color(base.r, base.g, base.b, 0.42)
	hover.shadow_size = 18
	var pressed := _make_button_box(base.darkened(0.12), 4.0)
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = Color(1, 1, 1, 0.75)
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	button.flat = false
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("focus", focus)
	button.add_theme_color_override("icon_normal_color", Color.WHITE)
	button.add_theme_color_override("icon_hover_color", Color.WHITE)
	button.add_theme_color_override("icon_pressed_color", Color.WHITE)
	button.add_theme_color_override("icon_focus_color", Color.WHITE)

## 次要/幽灵按钮：半透明玻璃底 + 细描边，悬浮时描边转为强调色
static func apply_ghost_button(button: Button) -> void:
	if button == null:
		return
	var light := is_light()
	var border := Color(0.05, 0.06, 0.1, 0.24) if light else Color(1, 1, 1, 0.20)
	var hover := accent_fill("violet")
	var normal := _make_button_box(Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.07), 4.0)
	normal.border_color = border
	normal.set_border_width_all(1)
	var hovered := _make_button_box(Color(1, 1, 1, 0.60) if light else Color(1, 1, 1, 0.12), 4.0)
	hovered.border_color = hover
	hovered.set_border_width_all(1)
	var pressed := _make_button_box(Color(1, 1, 1, 0.34) if light else Color(1, 1, 1, 0.05), 4.0)
	pressed.border_color = hover.darkened(0.15)
	pressed.set_border_width_all(1)
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = hover
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	button.flat = false
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hovered)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("focus", focus)
	var text := text_primary()
	button.add_theme_color_override("icon_normal_color", text)
	button.add_theme_color_override("icon_hover_color", hover)
	button.add_theme_color_override("icon_pressed_color", hover)
	button.add_theme_color_override("icon_focus_color", text)
	button.add_theme_color_override("font_color", text)
	button.add_theme_color_override("font_hover_color", hover)

static func _make_button_box(color: Color, radius: float) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(int(round(radius)))
	sb.content_margin_left = 4.0
	sb.content_margin_right = 4.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb

## 等级/进度条等原生样式盒：半透明玻璃槽 + 强调色填充
static func make_progress_track() -> StyleBoxFlat:
	var light := is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.10)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.14)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(2)
	return sb

static func make_progress_fill() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = accent_fill("violet")
	sb.set_corner_radius_all(2)
	return sb

## 通栏横带：平滑背景上没有可模糊的细节，用半透明原生玻璃条即可
static func make_band_stylebox() -> StyleBoxFlat:
	var light := is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.52) if light else Color(0.031, 0.035, 0.051, 0.48)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	return sb

## 斜切玻璃条：保留项目原有的 StyleBox skew 倾斜
static func make_skew_strip() -> StyleBoxFlat:
	var light := is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.55) if light else Color(1, 1, 1, 0.07)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.18)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.skew = Vector2(0.268, 0)
	sb.shadow_color = Color(0, 0, 0, 0.18) if light else Color(0, 0, 0, 0.38)
	sb.shadow_size = 14
	return sb

## 难度标签样式盒
static func apply_difficulty_style(label: Label) -> void:
	if label == null:
		return
	var light := is_light()
	var accent := accent_text("violet")
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(accent.r, accent.g, accent.b, 0.14 if light else 0.16)
	sb.border_color = Color(accent.r, accent.g, accent.b, 0.5)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	label.add_theme_stylebox_override("normal", sb)
	label.add_theme_color_override("font_color", accent)
