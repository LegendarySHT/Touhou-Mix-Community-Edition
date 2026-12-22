extends Button
## Shader Gradient 通用按钮：violet 为紫色实心主按钮，ghost 为半透明玻璃描边次按钮。
## 挂在 Button 节点上即可自动套用样式并随主题刷新。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

@export_enum("violet", "ghost") var variant: String = "violet"


func _ready() -> void:
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)


func apply_theme() -> void:
	if variant == "ghost":
		GlassStyle.apply_ghost_button(self)
	else:
		GlassStyle.apply_violet_button(self)
