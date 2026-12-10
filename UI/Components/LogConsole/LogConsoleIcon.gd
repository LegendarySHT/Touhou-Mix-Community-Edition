## 日志面板的轻量线性图标。
## 自绘而非额外引入图标字体，颜色可随日志等级和主题变化。
extends Control

@export var kind: String = "terminal":
	set(value):
		kind = value
		queue_redraw()
@export var glyph_color: Color = Color.WHITE:
	set(value):
		glyph_color = value
		queue_redraw()
@export_range(1.0, 4.0) var stroke: float = 1.8:
	set(value):
		stroke = value
		queue_redraw()

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func _draw() -> void:
	var c := glyph_color
	match kind:
		"terminal":
			draw_polyline(PackedVector2Array([Vector2(4, 6), Vector2(9, 11), Vector2(4, 16)]), c, stroke, true)
			draw_line(Vector2(12, 17), Vector2(20, 17), c, stroke, true)
		"search":
			draw_arc(Vector2(10, 10), 6, 0, TAU, 32, c, stroke, true)
			draw_line(Vector2(14.5, 14.5), Vector2(20, 20), c, stroke, true)
		"close":
			draw_line(Vector2(6, 6), Vector2(18, 18), c, stroke, true)
			draw_line(Vector2(18, 6), Vector2(6, 18), c, stroke, true)
		"copy":
			draw_rect(Rect2(8, 3, 11, 13), c, false, stroke)
			draw_rect(Rect2(4, 8, 11, 13), c, false, stroke)
			draw_line(Vector2(9, 17), Vector2(12, 17), c, stroke, true)
		"trash":
			draw_line(Vector2(4, 6), Vector2(20, 6), c, stroke, true)
			draw_line(Vector2(9, 3), Vector2(15, 3), c, stroke, true)
			draw_polyline(PackedVector2Array([Vector2(6, 6), Vector2(7, 21), Vector2(17, 21), Vector2(18, 6)]), c, stroke, true)
			draw_line(Vector2(10, 10), Vector2(10, 17), c, stroke, true)
			draw_line(Vector2(14, 10), Vector2(14, 17), c, stroke, true)
		"pause":
			draw_line(Vector2(8, 5), Vector2(8, 19), c, stroke * 1.6, true)
			draw_line(Vector2(16, 5), Vector2(16, 19), c, stroke * 1.6, true)
		"play":
			draw_colored_polygon(PackedVector2Array([Vector2(7, 4), Vector2(19, 12), Vector2(7, 20)]), c)
		"chevron_down":
			draw_polyline(PackedVector2Array([Vector2(6, 9), Vector2(12, 15), Vector2(18, 9)]), c, stroke, true)
		"chevron_up":
			draw_polyline(PackedVector2Array([Vector2(6, 15), Vector2(12, 9), Vector2(18, 15)]), c, stroke, true)
		"clock":
			draw_arc(Vector2(12, 12), 9, 0, TAU, 40, c, stroke, true)
			draw_polyline(PackedVector2Array([Vector2(12, 6), Vector2(12, 12), Vector2(16, 14)]), c, stroke, true)
		"info", "debug":
			draw_arc(Vector2(12, 12), 9, 0, TAU, 40, c, stroke, true)
			draw_line(Vector2(12, 11), Vector2(12, 17), c, stroke, true)
			draw_circle(Vector2(12, 7), 1.1, c)
		"warning":
			var points := PackedVector2Array([Vector2(12, 3), Vector2(22, 20), Vector2(2, 20), Vector2(12, 3)])
			draw_polyline(points, c, stroke, true)
			draw_line(Vector2(12, 9), Vector2(12, 14), c, stroke, true)
			draw_circle(Vector2(12, 17), 1.0, c)
		"error":
			draw_arc(Vector2(12, 12), 9, 0, TAU, 40, c, stroke, true)
			draw_line(Vector2(8.5, 8.5), Vector2(15.5, 15.5), c, stroke, true)
			draw_line(Vector2(15.5, 8.5), Vector2(8.5, 15.5), c, stroke, true)
		"check":
			draw_arc(Vector2(12, 12), 9, 0, TAU, 40, c, stroke, true)
			draw_polyline(PackedVector2Array([Vector2(7, 12), Vector2(10.5, 15.5), Vector2(17, 8)]), c, stroke, true)
		"empty":
			draw_rect(Rect2(3, 4, 18, 16), c, false, stroke)
			draw_polyline(PackedVector2Array([Vector2(6, 9), Vector2(9, 12), Vector2(6, 15)]), c, stroke, true)
			draw_line(Vector2(12, 15), Vector2(17, 15), c, stroke, true)
