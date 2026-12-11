## 日志面板的图标工具。
##
## 【为什么不用 .svg 资源文件】Godot 的 SVG 需要编辑器导入生成 .import 才能被
## ResourceLoader 识别；导出链路里也会多一层依赖。本项目其它部位（HUD 等）
## 同样是运行时画图标，这里沿用同一思路：直接由 SVG 字符串生成 ImageTexture，
## 颜色可控（跟随日志等级/主题），且不产生导入产物。
##
## 用法：
##   btn.icon = LogConsoleIcons.get_icon("copy")
extends RefCounted

const PATHS := {
	"close": "<path d='M6 6l12 12M18 6L6 18'/>",
	"copy": "<rect x='8' y='3' width='11' height='13' rx='1.5'/><rect x='4' y='8' width='11' height='13' rx='1.5'/>",
	"trash": "<path d='M4 6h16M9 3h6M6 6l1 15h10l1-15M10 10v7M14 10v7'/>",
	"pause": "<path d='M9 5v14M15 5v14'/>",
	"search": "<circle cx='10' cy='10' r='6'/><path d='M14.5 14.5L20 20'/>",
	"restore": "<path d='M4 10a8 8 0 1 1 1.5 6M4 4v6h6'/>",
}

## 填充型图标（暂停/播放这类实心图形）
const FILLED := {
	"play": "<path d='M8 7l10 5-10 5z'/>",
}

## 同一种图标只生成一次贴图
static var _cache: Dictionary = {}

## 取图标纹理（默认白色，由按钮的 icon_*_color 染色）
static func get_icon(kind: String) -> ImageTexture:
	if _cache.has(kind):
		return _cache[kind]
	var body := ""
	if FILLED.has(kind):
		body = str(FILLED[kind])
	else:
		body = str(PATHS.get(kind, ""))
	if body.is_empty():
		return null
	var svg := "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' viewBox='0 0 24 24'"
	if FILLED.has(kind):
		svg += " fill='#ffffff' stroke='none'>"
	else:
		svg += " fill='none' stroke='#ffffff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'>"
	svg += body + "</svg>"
	var img := Image.new()
	if img.load_svg_from_string(svg) != OK:
		return null
	var tex := ImageTexture.create_from_image(img)
	_cache[kind] = tex
	return tex
