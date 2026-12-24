extends Control
## Shader Gradient 实时渐变背景：配色跟随主题主色及其冷/暖邻近色，flow_time 仅在可见时推进。
## 着色器不可用时退回同配色的静态径向渐变。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const SHADER_PATH := "res://UI/Theme/ShaderGradient.gdshader"

var _mat: ShaderMaterial = null
var _field: ColorRect = null
var _shader_ok: bool = false
var _flow_time: float = 0.0
var _palette: Dictionary = {}
## 是否启用逐帧实时渐变；关闭后改用同配色的静态光斑绘制，供打歌页等重负载场景降耗
var realtime_enabled: bool = true
var _dim_color: Color = Color(0, 0, 0, 0)
var _flash_color: Color = Color(1, 1, 1, 0)
var _flash_progress: float = 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(_sync_size)
	var shader := load(SHADER_PATH) as Shader
	if shader != null:
		_mat = ShaderMaterial.new()
		_mat.shader = shader
		_field = ColorRect.new()
		_field.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_field.color = Color.WHITE
		_field.material = _mat
		_field.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		add_child(_field)
		_shader_ok = true
	else:
		GLogger.warning("ShaderGradient shader missing, fallback to static gradient", "ShaderGradientBackground")
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	visibility_changed.connect(_on_visibility_changed)
	_apply_realtime_state()
	_sync_size()

func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)

func apply_theme() -> void:
	_palette = GlassStyle.gradient_palette()
	if _mat != null:
		_mat.set_shader_parameter("color_bg", _palette["bg"])
		_mat.set_shader_parameter("color_primary", _palette["primary"])
		_mat.set_shader_parameter("color_secondary", _palette["cool"])
		_mat.set_shader_parameter("color_tertiary", _palette["warm"])
		_mat.set_shader_parameter("use_additive", _palette["additive"])
	queue_redraw()

func _sync_size() -> void:
	if _mat != null:
		_mat.set_shader_parameter("rect_size", size)
	queue_redraw()

## 开关实时渐变：关闭时隐藏着色器层并用静态光斑绘制（不更新 uniform，不跑逐像素渐变）
func set_realtime_enabled(enabled: bool) -> void:
	if realtime_enabled == enabled:
		return
	realtime_enabled = enabled
	_apply_realtime_state()

## 设置暗化/闪光合成参数；实时模式下写入着色器，静态模式下绘制到光斑上方
func set_dim_params(dim: Color, flash: Color, flash_progress: float = 0.0) -> void:
	_dim_color = dim
	_flash_color = flash
	_flash_progress = clampf(flash_progress, 0.0, 1.0)
	if _mat != null:
		_mat.set_shader_parameter("dim_color", _dim_color)
		_mat.set_shader_parameter("flash_color", _flash_color)
		_mat.set_shader_parameter("flash_progress", _flash_progress)
	if not realtime_enabled:
		queue_redraw()

func _apply_realtime_state() -> void:
	if _field != null:
		_field.visible = realtime_enabled
	set_process(realtime_enabled and is_visible_in_tree())
	queue_redraw()

func _process(delta: float) -> void:
	if not realtime_enabled or not is_visible_in_tree():
		return
	_flow_time += delta
	if _mat != null:
		_mat.set_shader_parameter("flow_time", _flow_time)

func _on_visibility_changed() -> void:
	set_process(realtime_enabled and is_visible_in_tree())

var _radial_texture: GradientTexture2D = null

func _draw() -> void:
	if _palette.is_empty() or (_shader_ok and realtime_enabled):
		return
	# 静态回退：同配色径向色斑（共用一张白色径向贴图，通过 modulate 上色）
	draw_rect(Rect2(Vector2.ZERO, size), _palette["bg"], true)
	var k: float = _palette["fallback_strength"]
	_draw_blob(Vector2(size.x * 0.28, size.y * 0.32), size.x * 0.38, _palette["primary"], 0.58 * k)
	_draw_blob(Vector2(size.x * 0.74, size.y * 0.58), size.x * 0.32, _palette["cool"], 0.38 * k)
	_draw_blob(Vector2(size.x * 0.58, size.y * 0.80), size.x * 0.34, _palette["warm"], 0.30 * k)
	# 静态模式下按实时着色器顺序合成暗化与判定闪光
	if _dim_color.a > 0.0:
		draw_rect(Rect2(Vector2.ZERO, size), _dim_color, true)
	if _flash_progress > 0.0 and _flash_color.a > 0.0:
		var radius := minf(size.x, size.y) * 0.55 * 0.85
		var center := size * 0.5
		var flash_alpha := clampf(_flash_progress * _flash_color.a * 0.5, 0.0, 1.0)
		draw_texture_rect(_get_radial_texture(),
			Rect2(center - Vector2(radius, radius), Vector2(radius * 2.0, radius * 2.0)), false,
			Color(_flash_color.r, _flash_color.g, _flash_color.b, flash_alpha))

func _draw_blob(center: Vector2, radius: float, color: Color, alpha: float) -> void:
	if alpha <= 0.001:
		return
	draw_texture_rect(_get_radial_texture(),
		Rect2(center - Vector2(radius, radius), Vector2(radius * 2.0, radius * 2.0)), false,
		Color(color.r, color.g, color.b, clampf(alpha, 0.0, 1.0)))

func _get_radial_texture() -> GradientTexture2D:
	if _radial_texture != null:
		return _radial_texture
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 1, 1, 1))
	grad.set_color(1, Color(1, 1, 1, 0))
	grad.set_offset(0, 0.0)
	grad.set_offset(1, 1.0)
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 128
	tex.height = 128
	_radial_texture = tex
	return tex
