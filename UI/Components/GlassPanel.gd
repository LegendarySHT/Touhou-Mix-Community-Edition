extends PanelContainer
## 毛玻璃面板容器：可直接复用的卡片/浮层背景，自动挂载毛玻璃材质并随主题刷新。
## 节点原有 StyleBox 的内容边距与阴影尺寸会保留，填充与描边由 GlassStyle 的着色器绘制。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

@export_enum("card", "panel", "bare") var variant: String = "card"
## 底部强调线使用的调色板键（violet / cyan / pink），留空则不加强调线
@export var accent_key: String = ""

var _accent_override: Color = Color(0, 0, 0, 0)
var _accent_overridden: bool = false


func _ready() -> void:
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)


## 动态指定底部强调线颜色（覆盖 accent_key），传入透明色等同于清除覆盖
func set_accent_override(color: Color) -> void:
	_accent_override = color
	_accent_overridden = color.a > 0.0
	if is_node_ready():
		apply_theme()


## 清除动态强调色，恢复按 accent_key 取色
func clear_accent_override() -> void:
	_accent_overridden = false
	if is_node_ready():
		apply_theme()


func apply_theme() -> void:
	GlassStyle.configure_glass(self, variant, accent_key,
		_accent_override if _accent_overridden else Color(0, 0, 0, 0))
