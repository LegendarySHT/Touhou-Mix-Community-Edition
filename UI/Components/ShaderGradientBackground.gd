extends Control
## Shader Gradient 实时渐变背景：flow_time 仅在可见时推进，主题切换时更新明暗配色。
## 着色器不可用时退回同配色的静态径向渐变。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const SHADER_PATH := "res://UI/Theme/ShaderGradient.gdshader"

var _mat: ShaderMaterial = null
var _shader_ok: bool = false
var _flow_time: float = 0.0
var _palette: Dictionary = {}

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(_sync_size)
	var shader := load(SHADER_PATH) as Shader
	if shader != null:
		_mat = ShaderMaterial.new()
		_mat.shader = shader
		var field := ColorRect.new()
		field.mouse_filter = Control.MOUSE_FILTER_IGNORE
		field.color = Color.WHITE
		field.material = _mat
		field.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		add_child(field)
		_shader_ok = true
	else:
		GLogger.warning("ShaderGradient shader missing, fallback to static gradient", "ShaderGradientBackground")
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	visibility_changed.connect(_on_visibility_changed)
	set_process(is_visible_in_tree())
	_sync_size()

func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)

func apply_theme() -> void:
	var light := ThemeMGR != null and ThemeMGR.get_appearance() == "light"
	_palette = {
		"bg": GlassStyle.LIGHT_BASE if light else GlassStyle.CANVAS_BLACK,
		"violet": GlassStyle.VIOLET,
		"cyan": GlassStyle.CYAN,
		"pink": GlassStyle.PINK,
		"intensity": 0.0 if light else 1.0,
		"fallback_strength": 0.42 if light else 1.0,
	}
	if _mat != null:
		_mat.set_shader_parameter("color_bg", _palette["bg"])
		_mat.set_shader_parameter("color_violet", _palette["violet"])
		_mat.set_shader_parameter("color_cyan", _palette["cyan"])
		_mat.set_shader_parameter("color_pink", _palette["pink"])
		_mat.set_shader_parameter("use_additive", _palette["intensity"])
	queue_redraw()

func _sync_size() -> void:
	if _mat != null:
		_mat.set_shader_parameter("rect_size", size)
	queue_redraw()

func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	_flow_time += delta
	if _mat != null:
		_mat.set_shader_parameter("flow_time", _flow_time)

func _on_visibility_changed() -> void:
	set_process(is_visible_in_tree())

func _draw() -> void:
	if _shader_ok or _palette.is_empty():
		return
	# 静态回退：同配色径向色斑
	draw_rect(Rect2(Vector2.ZERO, size), _palette["bg"], true)
	var k: float = _palette["fallback_strength"]
	_draw_blob(Vector2(size.x * 0.28, size.y * 0.32), size.x * 0.38, _palette["violet"], 0.62 * k)
	_draw_blob(Vector2(size.x * 0.74, size.y * 0.58), size.x * 0.32, _palette["cyan"], 0.42 * k)
	_draw_blob(Vector2(size.x * 0.58, size.y * 0.80), size.x * 0.34, _palette["pink"], 0.34 * k)

func _draw_blob(center: Vector2, radius: float, color: Color, alpha: float) -> void:
	for i in 10:
		var t := 1.0 - float(i) / 10.0
		draw_circle(center, radius * t, Color(color.r, color.g, color.b, alpha * 0.14))
