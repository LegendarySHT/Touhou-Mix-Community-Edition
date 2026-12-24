extends Control

## 横向计量条：单色填充（连击保持率）与居中发散（Early / Late 偏移分布）两种模式。
## 自绘而不复用 ProgressBar，避免改动全局 Theme 里的进度条样式。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## Early / Late 语义色（与分布直方图保持一致）
const EARLY_COLOR := Color("#22D3EE")
const LATE_COLOR := Color("#F472B6")

## 填充色强调色键（violet / cyan / pink），随主题刷新
@export var fill_role: String = "violet"
## 单色模式填充比例 0..1
var _ratio: float = 0.0
## 发散模式两侧数值
var _early: int = 0
var _late: int = 0
## 是否发散模式
var _diverging: bool = false
## 入场生长进度 0..1
var _reveal: float = 1.0

var _track_color: Color = Color(1, 1, 1, 0.08)
var _center_color: Color = Color(1, 1, 1, 0.35)
var _fill_color: Color = Color("#7C5CFF")
var _early_color: Color = EARLY_COLOR
var _late_color: Color = LATE_COLOR
var _sb := StyleBoxFlat.new()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


func apply_theme() -> void:
	var light := GlassStyle.is_light()
	_track_color = Color(0.05, 0.06, 0.1, 0.10) if light else Color(1, 1, 1, 0.08)
	_center_color = Color(0.05, 0.06, 0.1, 0.35) if light else Color(1, 1, 1, 0.38)
	var role_key := "violet"
	match fill_role:
		"cyan", "info":
			role_key = "cyan"
		"pink", "danger", "warning":
			role_key = "pink"
		_:
			role_key = "violet"
	_fill_color = GlassStyle.accent_fill(role_key)
	_early_color = GlassStyle.accent_fill("cyan")
	_late_color = GlassStyle.accent_fill("pink")
	queue_redraw()


## 设置单色填充比例（0..1）
func set_ratio(v: float) -> void:
	_ratio = clampf(v, 0.0, 1.0)
	_diverging = false
	queue_redraw()


## 设置发散模式：以条中点为零，Early 向左、Late 向右按各自占比铺开
func set_diverging(early: int, late: int) -> void:
	_diverging = true
	_early = maxi(early, 0)
	_late = maxi(late, 0)
	queue_redraw()


## 入场生长进度（0 时只显示槽底）
func set_reveal(v: float) -> void:
	_reveal = clampf(v, 0.0, 1.0)
	queue_redraw()


func _draw() -> void:
	var h := size.y
	if h <= 0.0 or size.x <= 0.0:
		return
	_sb.set_corner_radius_all(0)
	_sb.bg_color = _track_color
	draw_style_box(_sb, Rect2(Vector2.ZERO, size))
	if _reveal <= 0.0:
		return
	if _diverging:
		_draw_diverging(h)
	else:
		_draw_single(h)


func _draw_single(h: float) -> void:
	if _ratio <= 0.0:
		return
	var w := size.x * _ratio * _reveal
	_sb.set_corner_radius_all(0)
	_sb.bg_color = _fill_color
	draw_style_box(_sb, Rect2(0.0, 0.0, maxf(w, 1.0), h))


func _draw_diverging(h: float) -> void:
	var total := _early + _late
	var center := size.x * 0.5
	_sb.set_corner_radius_all(0)
	_sb.bg_color = _center_color
	draw_style_box(_sb, Rect2(center - 1.0, 0.0, 2.0, h))
	if total <= 0:
		return
	var early_w := center * float(_early) / float(total) * _reveal
	var late_w := center * float(_late) / float(total) * _reveal
	if early_w > 0.0:
		_sb.bg_color = _early_color
		draw_style_box(_sb, Rect2(center - early_w, 0.0, early_w, h))
	if late_w > 0.0:
		_sb.bg_color = _late_color
		draw_style_box(_sb, Rect2(center, 0.0, late_w, h))
