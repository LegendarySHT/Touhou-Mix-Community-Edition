extends RefCounted
## Shader Gradient 风格全局样式工具：跟随主题色的配色令牌、系统无衬线字体、毛玻璃材质与样式盒。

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
## 已通过 apply_font 套用字体的控件（WeakRef），切换 UI 缩放档位时统一重算
static var _scaled_font_nodes: Dictionary = {}
static var _scaled_font_prune_count: int = 0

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

## 当前主题主强调色（ThemeMGR 未就绪时退回 Shader Gradient 默认紫色）
static func _theme_primary() -> Color:
	if ThemeMGR != null:
		var primary: Color = ThemeMGR.get_color("primary")
		if primary.a > 0.0:
			return primary
	return VIOLET

## 主题邻近强调色源色：violet=主色，cyan=向冷色偏移，pink=向暖色偏移
static func accent_source(key: String = "violet") -> Color:
	var primary := _theme_primary()
	var h := primary.h
	var s := primary.s
	var v := primary.v
	match key:
		"cyan":
			return Color.from_hsv(fposmod(h - 0.08, 1.0), clampf(maxf(s, 0.55), 0.45, 0.85), clampf(maxf(v, 0.78), 0.78, 0.95))
		"pink":
			return Color.from_hsv(fposmod(h + 0.10, 1.0), clampf(maxf(s * 0.85, 0.45), 0.40, 0.82), clampf(maxf(v, 0.82), 0.82, 0.96))
		_:
			return Color.from_hsv(h, clampf(s, 0.25, 0.90), clampf(maxf(v, 0.72), 0.72, 0.98))

## 强调色填充（用于按钮、进度条、色条），跟随主题主色衍生
static func accent_fill(key: String = "violet") -> Color:
	var c := accent_source(key)
	if is_light():
		return Color.from_hsv(c.h, clampf(maxf(c.s, 0.45), 0.35, 0.88), clampf(c.v * 0.70, 0.38, 0.70))
	return c

## 强调色文字（在玻璃底上保证可读），跟随主题主色衍生
static func accent_text(key: String = "violet") -> Color:
	var c := accent_source(key)
	if is_light():
		return Color.from_hsv(c.h, clampf(maxf(c.s * 0.9, 0.40), 0.35, 0.85), 0.42)
	return Color.from_hsv(c.h, clampf(c.s * 0.85, 0.25, 0.90), maxf(c.v, 0.86))

## 大号粗体展示文字色：浅色下使用主题色压暗后的深色，避免纯黑粗笔画显得生硬
static func display_text_color() -> Color:
	if not is_light():
		return text_primary()
	var primary := _theme_primary()
	return Color.from_hsv(primary.h, clampf(maxf(primary.s * 0.72, 0.28), 0.28, 0.62), 0.30)

## 跟随主题色的渐变背景调色板（背景、主色、冷/暖邻近色、叠加模式与静态回退强度）
static func gradient_palette() -> Dictionary:
	var light := is_light()
	var primary := accent_source("violet")
	var cool := accent_source("cyan")
	var warm := accent_source("pink")
	var base: Color
	if ThemeMGR != null:
		var h := primary.h
		var s := primary.s
		if light:
			base = Color.from_hsv(h, clampf(s * 0.22, 0.03, 0.16), 0.95)
		else:
			base = Color.from_hsv(h, clampf(s * 0.45, 0.12, 0.50), 0.055)
	else:
		base = LIGHT_BASE if light else CANVAS_BLACK
	return {
		"bg": base,
		"primary": primary,
		"cool": cool,
		"warm": warm,
		"additive": 0.0 if light else 1.0,
		"fallback_strength": 0.42 if light else 1.0,
	}

## 当前 UI 缩放系数（ThemeMGR 未就绪时退回 1.0）
static func ui_scale() -> float:
	if ThemeMGR != null and ThemeMGR.has_method("get_ui_scale_factor"):
		return ThemeMGR.get_ui_scale_factor()
	return 1.0

## 玻璃描边色（浅色深线 / 深色亮线）
static func border_soft(light: bool) -> Color:
	return Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)

static func border_medium(light: bool) -> Color:
	return Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)

## 通用玻璃样式盒：填充 + 1px 描边 + 可选柔和阴影
static func glass_box(bg: Color, border: Color, radius: float = 4.0, shadow_size: int = 0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(int(round(radius)))
	if shadow_size > 0:
		sb.shadow_color = Color(0, 0, 0, 0.14) if is_light() else Color(0, 0, 0, 0.30)
		sb.shadow_size = shadow_size
	return sb

## 焦点描边样式盒（只画边框）
static func focus_box(color: Color, width: int = 2, radius: float = 4.0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.draw_center = false
	sb.border_color = color
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(int(round(radius)))
	return sb

## 输入框玻璃样式盒：state 支持 normal/hover/pressed/focus/disabled/read_only
static func input_box(state: String = "normal", radius: float = 4.0,
		pad_left: float = 12.0, pad_right: float = 12.0, pad_v: float = 6.0,
		padding_scale: float = 1.0) -> StyleBoxFlat:
	var light := is_light()
	var accent := accent_fill("violet")
	var fill := Color(1, 1, 1, 0.46) if light else Color(1, 1, 1, 0.07)
	var border := border_medium(light)
	var border_width := 1
	match state:
		"hover":
			fill = Color(1, 1, 1, 0.58) if light else Color(1, 1, 1, 0.11)
			border = Color(accent.r, accent.g, accent.b, 0.55)
		"pressed":
			fill = Color(accent.r, accent.g, accent.b, 0.24 if light else 0.30)
			border = Color(accent.r, accent.g, accent.b, 0.85)
		"focus":
			fill = Color(1, 1, 1, 0.55) if light else Color(1, 1, 1, 0.10)
			border = Color(accent.r, accent.g, accent.b, 0.92)
			border_width = 2
		"disabled", "read_only":
			fill = Color(0.5, 0.5, 0.55, 0.10)
			border = Color(0.5, 0.5, 0.55, 0.16)
	var sb := glass_box(fill, border, radius)
	sb.set_border_width_all(border_width)
	var s := maxf(padding_scale, 0.01)
	sb.content_margin_left = roundf(pad_left * s)
	sb.content_margin_right = roundf(pad_right * s)
	sb.content_margin_top = roundf(pad_v * s)
	sb.content_margin_bottom = roundf(pad_v * s)
	return sb

## 按当前 UI 缩放档位换算字号（桌面 1.0x 原样返回）
static func scale_font_size(size: int) -> int:
	if ThemeMGR != null and ThemeMGR.has_method("scale_font_size"):
		return ThemeMGR.scale_font_size(size)
	return size

## 字体：regular / medium / semibold / display（紧凑大字）/ title（紧凑标题）/ label（宽字距标签）
## 传入字号会按当前 UI 缩放档位换算后再生成（tracking 同步缩放）
static func font(kind: String, size: int = 16) -> Font:
	return _font_for(kind, scale_font_size(size))

static func _font_for(kind: String, actual_size: int) -> Font:
	var key := "%s:%d" % [kind, actual_size]
	if _font_cache.has(key):
		return _font_cache[key]
	var base := _base_font(kind)
	var f: Font = base
	match kind:
		"display":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = -maxi(1, int(round(float(actual_size) * 0.025)))
			f = fv
		"title":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = -maxi(1, int(round(float(actual_size) * 0.015)))
			f = fv
		"label":
			var fv := FontVariation.new()
			fv.base_font = base
			fv.spacing_glyph = maxi(1, int(round(float(actual_size) * 0.12)))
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

## 给控件写入字体与字号；use_scale=false 用于固定尺寸组件（不随 UI 缩放档位变化）
static func apply_font(control: Control, kind: String, size: int, use_scale: bool = true) -> void:
	if control == null:
		return
	if use_scale and ThemeMGR != null and ThemeMGR.has_method("is_ui_scale_exempt") \
			and ThemeMGR.is_ui_scale_exempt(control):
		use_scale = false
	control.set_meta(&"ui_scale_font_skip", true)
	control.set_meta(&"glass_font_kind", kind)
	control.set_meta(&"glass_font_size", size)
	control.set_meta(&"glass_font_scale", use_scale)
	var id := control.get_instance_id()
	if use_scale:
		_scaled_font_nodes[id] = weakref(control)
		_scaled_font_prune_count += 1
		if _scaled_font_prune_count >= 128:
			_scaled_font_prune_count = 0
			_prune_scaled_font_nodes()
		_apply_scaled_font(control, kind, size)
	else:
		_scaled_font_nodes.erase(id)
		control.add_theme_font_override("font", _font_for(kind, size))
		control.add_theme_font_size_override("font_size", size)

static func _apply_scaled_font(control: Control, kind: String, size: int) -> void:
	var actual := scale_font_size(size)
	control.add_theme_font_override("font", _font_for(kind, actual))
	control.add_theme_font_size_override("font_size", actual)

static func _prune_scaled_font_nodes() -> void:
	for id in _scaled_font_nodes.keys():
		var ref: WeakRef = _scaled_font_nodes[id]
		if ref == null or ref.get_ref() == null:
			_scaled_font_nodes.erase(id)

## 切换 UI 缩放档位后重刷所有经 apply_font 设置过的控件字体
static func refresh_scaled_fonts() -> void:
	for id in _scaled_font_nodes.keys():
		var ref: WeakRef = _scaled_font_nodes[id]
		var control: Control = null
		if ref != null:
			control = ref.get_ref() as Control
		if control == null or not is_instance_valid(control):
			_scaled_font_nodes.erase(id)
			continue
		if control.has_meta(&"glass_font_kind") and control.has_meta(&"glass_font_size"):
			_apply_scaled_font(control, String(control.get_meta(&"glass_font_kind")),
				int(control.get_meta(&"glass_font_size")))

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
			var bare_border := accent_text("violet")
			bare_border.a = 0.55 if light else 0.5
			mat.set_shader_parameter("border_color", bare_border)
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
	var focus := focus_box(Color(1, 1, 1, 0.75))
	button.flat = false
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("focus", focus)
	for color_item in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color",
			"font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		button.add_theme_color_override(color_item, Color.WHITE)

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
	var focus := focus_box(hover)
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
