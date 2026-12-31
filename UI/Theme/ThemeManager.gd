## 主题管理器（单例）
## 统一管理全局颜色调色板、背景图片和字号配置
## 通过 autoload 注册，引擎启动时自动实例化
##
## 颜色来源：theme.ini 的 [preset_*] 段 → active_preset 选择 → _palette（7 色）
## 背景色由 primary_dark 自动衍生，语义色（danger/success 等）写死在代码中
##
## 外部接口：
##   ThemeMGR.get_color("primary")
##   ThemeMGR.apply_preset("pink")
##   ThemeMGR.refresh_theme_only()   # 主题变更后刷新主题色（背景由 register_background 的节点自管）
##   ThemeMGR.refresh_backgrounds()  # 通知所有背景节点重新应用
class_name ThemeManager
extends Node

# MainTheme.tres 里 PopupMenu/icons/submenu 的 SVG 描线原色（灰）。重着色时按它做 color_map 的键。
const SUBMENU_ARROW_SRC_COLOR := "#b2b2b2"
## 内置标点回退字体（与 GlassStyle 共用），挂到引擎默认字体上覆盖使用默认主题字体的控件
const UI_FALLBACK_FONT := preload("res://Resources/Fonts/UiFallback.ttf")
## 变体配色公式来源（明暗/强调色衍生色）
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

func _ready() -> void:
	# autoload 早于 Main 与 StorageManager 服务启动，先一次性迁移旧版顶层配置/缓存目录
	StorageManager.migrate_legacy_layout()
	add_to_group("singleton")
	_install_default_font_fallback()
	load_theme()
	apply_clear_color()
	_apply_boot_background_color()
	_save_timer = Timer.new()
	_save_timer.one_shot = true
	_save_timer.wait_time = SAVE_DEBOUNCE_SECONDS
	_save_timer.timeout.connect(_flush_scheduled_save)
	add_child(_save_timer)
	EvtBus.theme_changed.connect(_on_theme_changed)
	EvtBus.config_changed.connect(_on_ui_scale_config_changed)
	# 监听 UI 状态变化，触发主背景交叉淡入淡出
	UiStatMGR.state_changed.connect(_on_state_changed_for_bg)
	# 延迟初始化主背景节点引用，确保 GlobalNodes.main 已就绪
	call_deferred("_init_main_bg_nodes")

## 给引擎默认字体挂接内置标点回退字体，保证未指定 GlassStyle 字体的控件也能正确显示全角标点
func _install_default_font_fallback() -> void:
	var default_font: Font = ThemeDB.fallback_font
	if default_font == null:
		GLogger.error("引擎默认字体不可用，无法挂接标点回退字体", "ThemeManager")
		return
	if default_font.fallbacks.has(UI_FALLBACK_FONT):
		return
	var fallbacks: Array[Font] = []
	for f in default_font.fallbacks:
		fallbacks.append(f)
	fallbacks.append(UI_FALLBACK_FONT)
	default_font.fallbacks = fallbacks

# ============ 配置路径 ============

const DEFAULT_THEME_PATH := "res://Resources/Config/theme.ini"
const DEFAULT_PRESET := "blue"
## 主题配置版本。2.1.0 起背景默认值不再是「每页写死的渐变色」，而是「不设颜色 + 按主题衍生」，
## 因此版本不一致时丢弃旧 theme.ini 的 [backgrounds] 段——否则老配置会盖住新默认值，看起来像没生效。
const THEME_VERSION := "2.1.0"

# 共享按钮 Theme 资源（几何参数收在 .tres，颜色由本管理器按主题统一刷新）
const SHARED_LIST_BTN_THEME_PATH := "res://UI/Theme/BtnTheme/ListBtn-ColorBorder.tres"
const SHARED_R12_BTN_THEME_PATH := "res://UI/Theme/BtnTheme/R12NoBorder.tres"
# 主题目主题资源（从 Main.tscn 抽出，gui/theme/custom 指向它）。运行时换肤直接改此资源，
# 因它是项目默认主题、覆盖全部 Control（含 skew 下 Node2D 子树），无需手动把 Main.theme 往下推。
const MAIN_THEME_PATH := "res://UI/Theme/MainTheme.tres"

static var USER_THEME_PATH: String:
	get: return PathHelper.get_user_theme_path()

# ============ 内部状态 ============

var _palette: Dictionary = {}
var _font_sizes: Dictionary = {}
var _backgrounds: Dictionary = {}
var _presets: Dictionary = {}
# 中性色板（[common] 段，深色模式用）。浅色模式不读取此字典，
# 而是从当前强调色实时衍生（见 _apply_light_neutral_layer），保证浅色也以主题色为主。
var _common: Dictionary = {}
# 外观模式：dark（深色，默认）/ light（浅色）。独立于预设（强调色），可任意组合。
var _appearance: String = "dark"
# UI 缩放档位：0=1.0x/1080p，1=0.75x/1440p，3=1.5x/720p，4=1.25x/864p（索引 2 已废弃）
# 冷启动由 Main 在读配置后调 apply_configured_ui_scale() 注入（ThemeMGR 是早于 core 段的 autoload）
var _ui_scale_mode: int = 0
# 主题目 Theme 资源缓存（首次刷新时 load，之后复用同一实例，改色即全局生效）
var _main_theme: Theme = null
var _theme_name: String = "default"
var _loaded: bool = false

# 背景图片纹理缓存（file_name → Texture2D），避免主题切换时重复读盘
var _bg_image_cache: Dictionary = {}

# 主题保存防抖（颜色选择器拖动等高频回调只落盘一次）
var _save_timer: Timer = null
var _save_pending: bool = false
const SAVE_DEBOUNCE_SECONDS := 0.25

# 背景图异步加载（TMX-037）：缓存未命中时由后台线程读盘，避免主线程同步 IO 卡顿
var _bg_load_thread: Thread = null
var _bg_pending_nodes: Dictionary = {}   # file_name -> Array[{node, stretch}]
var _bg_load_queue: Array[String] = []

# 颜色令牌一览（get_color 可取的键，均来自 theme.ini 的 [common] + 预设）：
#   强调：primary / primary_light / primary_dark / secondary
#   板面：surface_low / surface / surface_high / surface_hover
#   描边：border / border_soft
#   语义：danger / success / warning / info
#   文字：text_primary / text_secondary / text_dim / text_disabled（禁用态专用）
# 说明：语义色也统一走 get_color("danger") 等取值，不再另设常量，避免两处定义漂移。
# 浅色板面层级（v 值）：surface_low 0.80 < surface 0.93 < surface_high 0.99。
# surface_low 是"最凹陷"的一层，LineEdit 默认态 / Button disabled / ProgressBar 槽底都用它，
# 千万别为了"看起来更亮"把它拉高，否则禁用态和输入框会失去凹陷语义。

# 语义色的兜底默认值（用户配置缺键时 get_color 的返回值）
const SEMANTIC_FALLBACK := {
	"danger": Color("#FF5C6C"),
	"success": Color("#3ED88C"),
	"warning": Color("#FFC24B"),
	"info": Color("#5B8CFF"),
	"surface_low": Color("#090C13"),
	"surface": Color("#10141D"),
	"surface_high": Color("#181E2B"),
	"surface_hover": Color("#222A3B"),
	"border": Color("#2B3446"),
	"border_soft": Color("#1F2634"),
	"text_primary": Color("#F2F5FB"),
	"text_secondary": Color("#A6B1C9"),
	"text_dim": Color("#5C6883"),
	"text_disabled": Color("#565E70"),
}

# ============ 颜色 API ============

func get_color(key: String, default: Color = Color.WHITE) -> Color:
	var k := key.to_lower()
	if _palette.has(k):
		return _palette[k]
	if SEMANTIC_FALLBACK.has(k):
		GLogger.warning("主题色键缺失，使用回退值: %s" % key, "ThemeManager")
		return SEMANTIC_FALLBACK[k]
	GLogger.warning("未找到主题色键: %s" % key, "ThemeManager")
	return default

func set_color(key: String, value: Color) -> void:
	# 注意：此方法会立即同步落盘 + 触发完整主题刷新（含 4 帧分帧），
	# 不适合连接到颜色选择器拖动等高频回调（每帧调用会堆叠 I/O 与 refresh 协程）。
	_palette[key.to_lower()] = value
	GLogger.debug("主题色已修改: %s = %s" % [key, value.to_html(true)], "ThemeManager")
	_schedule_save_theme()
	refresh_theme_only()
	EvtBus.theme_changed.emit(_theme_name)

# ============ 预设颜色方案 ============

func get_available_presets() -> PackedStringArray:
	var names: PackedStringArray = []
	for key in _presets:
		names.append(key)
	return names

func apply_preset(preset_name: String) -> void:
	if not _presets.has(preset_name):
		GLogger.warning("预设不存在: %s，回退到 %s" % [preset_name, DEFAULT_PRESET], "ThemeManager")
		if preset_name != DEFAULT_PRESET and _presets.has(DEFAULT_PRESET):
			apply_preset(DEFAULT_PRESET)
		return

	var p: Dictionary = _presets[preset_name]
	for key in p:
		var val: String = p[key]
		if val.is_valid_html_color():
			_palette[key.to_lower()] = Color(val)

	# 强调色就位后，按当前外观模式并入中性层（深色读 _common，浅色从强调色衍生）
	_apply_neutral_layer()

	_theme_name = preset_name
	GLogger.info("主题预设已应用: %s (%d 色)" % [preset_name, _palette.size()], "ThemeManager")

	# apply_preset 自身负责 save + refresh；emit theme_changed 仅通知外部监听者
	# _on_theme_changed 收到信号时 _theme_name 已等于 preset_name，会跳过 re-apply 并跳过重复 save/refresh
	save_theme()
	refresh_theme_only()
	EvtBus.theme_changed.emit(_theme_name)

func set_palette_colors(pri: Color, pri_light: Color, pri_dark: Color) -> void:
	_palette["primary"] = pri
	_palette["primary_light"] = pri_light
	_palette["primary_dark"] = pri_dark
	_theme_name = "custom"
	# 强调色变了，浅色模式的中性层依赖强调色，需重新衍生
	_apply_neutral_layer()
	GLogger.info("主题色已自定义设置", "ThemeManager")
	_schedule_save_theme()
	refresh_theme_only()
	EvtBus.theme_changed.emit(_theme_name)

# ============ 外观模式（深色 / 浅色） ============

func get_appearance() -> String:
	return _appearance

## 切换外观模式（dark / light）。浅色模式的中性层从当前强调色实时衍生，
## 因此浅色界面以主题色为主，而非通用灰白；切换同时刷新主题色与背景。
func set_appearance(mode: String) -> void:
	if mode != "dark" and mode != "light":
		GLogger.warning("未知的外观模式: %s，已忽略" % mode, "ThemeManager")
		return
	if mode == _appearance:
		return
	_appearance = mode
	_apply_neutral_layer()
	GLogger.debug("外观模式已切换: %s" % _appearance, "ThemeManager")
	_schedule_save_theme()
	# refresh_theme_only 末尾会重算默认背景（深浅色变了默认背景也要跟着变）
	refresh_theme_only()
	EvtBus.theme_changed.emit(_theme_name)

## 根据当前外观模式把中性层并入 _palette：
##   dark  → 直接采用 [common] 静态中性色
##   light → 从当前强调色（primary 色相）衍生浅色中性层，确保浅色也以主题色为主
func _apply_neutral_layer() -> void:
	if _appearance == "light":
		_apply_light_neutral_layer()
		return
	for key in _common:
		_palette[key] = _common[key]

## 从强调色衍生浅色中性层。
## 思路：取 primary 的色相 h 与饱和 s，把板面/描边做成「高亮度 + 同色相明显染色」。
## 参考上个提交（深色模式）之前那套「以主题色为主」的配色：当时的板面/按钮都强绑定强调色，
## 因此这里刻意拉高染色饱和，让浅色板面不只是灰白而是一眼看出主题色（蓝主题→浅蓝、粉主题→浅粉……）。
## 文字取同色相近黑，语义色取在该浅底上可读的固定值。
func _apply_light_neutral_layer() -> void:
	var accent := get_color("primary")
	var h := accent.h
	var s := accent.s
	# 板面/描边的「同色相染色」：越靠前的面越浅，但都保留可辨识的主题色偏
	var light := {
		# surface_low 必须是**最深**一层：LineEdit 默认态、按钮 disabled、ProgressBar 槽底
		# 都靠它表达「凹陷 / 不可用」。原先取 v=0.97 比 surface 还亮，导致禁用按钮看起来
		# 比可用按钮更"高级"、输入框失去凹陷感。层级顺序与深色模式保持一致。
		"surface_low":   Color.from_hsv(h, min(s * 0.55, 0.38), 0.80),
		"surface":       Color.from_hsv(h, min(s * 0.48, 0.34), 0.93),
		# surface_high 是「凸起面」（卡片/按钮），必须比 surface 亮一档而不是暗一档。
		# 原先取 0.87 比 surface 还暗，浅色下按钮看起来像"凹进去的坑"。
		"surface_high":  Color.from_hsv(h, min(s * 0.44, 0.30), 0.99),
		"surface_hover": Color.from_hsv(h, min(s * 0.62, 0.50), 0.80),
		"border":        Color.from_hsv(h, min(s * 0.58, 0.46), 0.60),
		"border_soft":   Color.from_hsv(h, min(s * 0.42, 0.30), 0.86),
		# 文字：同色相「现代深灰」而非近黑。v=0.13 视觉上等于纯黑，压到 0.22 才有灰调；
		# 二阶/三阶同步提一档，保证三阶之间仍有明显层级（0.22 → 0.38 → 0.52）。
		"text_primary":  Color.from_hsv(h, min(s * 0.30, 0.16), 0.22),
		"text_secondary":Color.from_hsv(h, min(s * 0.28, 0.15), 0.38),
		"text_dim":      Color.from_hsv(h, min(s * 0.26, 0.14), 0.52),
		# 禁用态专用：同色相低饱和深灰。禁用靠「去饱和 + 底色压暗」表达，
		# 不靠把字洗淡——洗到 0.62 在浅蓝板上基本看不清了。这里比 text_dim 更深一档，读得清且明显熄火
		"text_disabled": Color.from_hsv(h, min(s * 0.20, 0.10), 0.44),
		# 语义色：浅底上需更深更收敛，避免刺眼且保证可读
		"danger":  Color("#C7303F"),
		"success": Color("#128A4C"),
		"warning": Color("#A8700A"),
		"info":    Color("#245FC4")
	}
	for key in light:
		_palette[key] = light[key]

# ============ 主题加载/保存 ============

func load_theme(file_path: String = "") -> bool:
	_palette.clear()
	_presets.clear()
	_font_sizes.clear()
	_backgrounds.clear()

	var default_cfg := ServiceHub.config.load_config(DEFAULT_THEME_PATH)
	if default_cfg.is_empty():
		GLogger.error("默认主题配置加载失败: %s" % DEFAULT_THEME_PATH, "ThemeManager")
		return false

	var user_path := file_path if not file_path.is_empty() else USER_THEME_PATH
	var user_cfg: Dictionary = {}
	if FileAccess.file_exists(user_path):
		user_cfg = ServiceHub.config.load_config(user_path)

	# 版本迁移：丢弃旧版存下的 [backgrounds]（背景默认值语义变了，见 THEME_VERSION）
	if _get_str(user_cfg, "Theme", "version", "") != THEME_VERSION:
		if user_cfg.has("backgrounds"):
			GLogger.info("旧版背景配置已丢弃，改用主题衍生默认背景", "ThemeManager")
			user_cfg.erase("backgrounds")

	var merged := ServiceHub.config.merge_with_defaults(user_cfg, default_cfg)
	_parse_theme_config(merged)

	var active: String = _get_str(merged, "Theme", "active_preset", DEFAULT_PRESET)
	# 外观模式独立于预设：读取后校验，非法值回退 dark
	var appr: String = _get_str(merged, "Theme", "appearance", "dark")
	_appearance = "light" if appr == "light" else "dark"
	apply_preset(active)

	_loaded = true
	EvtBus.theme_changed.emit(_theme_name)
	return true

## 把启动图（boot image）底色刷成主界面背景色。
## 引擎在 autoload 实例化之前就画好了默认启动图（灰色），而启动图会在主场景首帧渲染后才淡出，
## 所以 autoload 阶段仍可重设它——但必须在首帧之前调用才有意义（主场景 _ready 跑完即出首帧）。
func _apply_boot_background_color() -> void:
	if OS.has_feature("editor"):
		return  # 编辑器内无启动图，跳过

	# 每次启动只算一次代表色：主界面没配背景时直接用默认背景的中值（深浅色 + 主题色都已含在内）
	var boot_color := get_main_bg_base_color()

	var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	img.set_pixel(0, 0, Color(0, 0, 0, 0))  # 透明：只保留底色，不画 logo
	RenderingServer.set_boot_image_with_stretch(img, boot_color, RenderingServer.SPLASH_STRETCH_MODE_DISABLED, true)

## 主界面背景的代表色（单色场景用：启动图底色、引擎清屏色）。
## 没配背景色 → 默认背景（主题衍生）中值；image/cover 取不到代表色 → 同样退回默认背景色。
func get_main_bg_base_color() -> Color:
	var bg := get_view_background("main")
	match String(bg.get("type", "default")):
		"solid":
			var c := String(bg.get("solid_color", ""))
			if c.is_valid_html_color():
				return Color(c)
		"gradient":
			var top := String(bg.get("gradient_top", ""))
			var bottom := String(bg.get("gradient_bottom", ""))
			if top.is_valid_html_color() and bottom.is_valid_html_color():
				return (Color(top) + Color(bottom)) * 0.5
	return get_default_background_color()

## 引擎清屏色跟随主题背景色。
## 页面/根视口露出底色时（切场景、UI 隐藏、透明区域）会是这张清屏色，
## 不设置就是引擎默认灰，浅色主题下格外突兀。跟随主题后深浅色/强调色变化自动同步。
func apply_clear_color() -> void:
	RenderingServer.set_default_clear_color(get_main_bg_base_color())

func save_theme(file_path: String = "") -> bool:
	var user_path := file_path if not file_path.is_empty() else USER_THEME_PATH
	var cfg: Dictionary = {}

	cfg["Theme"] = {"version": THEME_VERSION, "active_preset": _theme_name, "appearance": _appearance}
	cfg["preset_" + _theme_name] = {}
	for key in _palette:
		cfg["preset_" + _theme_name][key] = (_palette[key] as Color).to_html(true)

	for p_name in _presets:
		if p_name != _theme_name:
			cfg["preset_" + p_name] = _presets[p_name].duplicate()

	cfg["backgrounds"] = {}
	for key in _backgrounds:
		cfg["backgrounds"][key] = str(_backgrounds[key])

	cfg["font_sizes"] = {}
	for key in _font_sizes:
		cfg["font_sizes"][key] = str(_font_sizes[key])

	return ServiceHub.config.save_config(user_path, cfg)

# ============ 字号 API ============

func get_font_size(key: String, default: int = 32) -> int:
	if _font_sizes.has(key):
		return _font_sizes[key]
	GLogger.warning("未找到字号键: %s" % key, "ThemeManager")
	return default

# ============ UI 缩放 ============
#
# 通过运行时切换窗口基准分辨率（Window.content_scale_size）整体缩放 UI：
# canvas_items 拉伸会按比例缩放全部控件、字体与偏移，各组件以 1920×1080 为 1.0x 设计基准。
# 倍率越大界面越大，基准分辨率 = 1080p / 倍率。

## 各档位基准分辨率（0=1.0x/1080p，1=0.75x/1440p，3=1.5x/720p，4=1.25x/864p；索引 2 保留为废弃位）
const UI_SCALE_RESOLUTIONS: Array[Vector2i] = [
	Vector2i(1920, 1080),
	Vector2i(2560, 1440),
	Vector2i(1920, 1080),
	Vector2i(1280, 720),
	Vector2i(1536, 864),
]
## 组件布局受界面缩放倍率影响的比例（0.5 表示 1.5x 实际放大 1.25 倍）
const UI_SCALE_LAYOUT_INFLUENCE := 0.5
## 已下线的 0.5x 档位索引，读取旧配置时回退到 1.0x
const UI_SCALE_DEPRECATED_4K := 2
## 默认档位：1080p（1.0x），桌面与移动端一致
const UI_SCALE_DEFAULT := 0

func get_ui_scale_mode() -> int:
	return _ui_scale_mode

## 设计画布缩放基准：逻辑视口相对 1920×1080 设计基准的缩放系数。
## 取宽高约束的较小值，使非 16:9 视口（16:10 / 4:3 / 竖屏）也能得到实际 UI 缩放倍率的倒数。
func get_design_scale(vp: Vector2 = Vector2.ZERO) -> float:
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = get_viewport().get_visible_rect().size
	return maxf(minf(vp.x / 1920.0, vp.y / 1080.0), 0.01)

## 以 1.0x 为基准、压低界面缩放倍率影响的组件布局缩放系数（逻辑像素）。
## 实际物理尺寸随倍率按 1 + (倍率 - 1) * UI_SCALE_LAYOUT_INFLUENCE 变化。
func get_damped_layout_scale(vp: Vector2 = Vector2.ZERO) -> float:
	var k := get_design_scale(vp)
	return lerpf(1.0, k, UI_SCALE_LAYOUT_INFLUENCE)

## 主界面右侧常驻区占视口宽度的比例。
## 1.0x 及更小缩放等分三栏；1.5x 等屏幕尺寸下右侧内容逻辑空间收缩，改为左 4 右 3，避免面板内容溢出。
func get_right_region_ratio(vp: Vector2 = Vector2.ZERO) -> float:
	var k := get_design_scale(vp)
	return clampf((1.0 / 3.0) / k, 1.0 / 3.0, 3.0 / 7.0)

## 把全屏设计画布铺满当前逻辑视口，返回实际缩放系数。
## max_scale > 0 时限制最大缩放倍率；design_size = vp / k，节点内按设计尺寸布局。
func apply_design_canvas(node: Control, vp: Vector2, max_scale: float = 0.0) -> float:
	var k := get_design_scale(vp)
	if max_scale > 0.0:
		k = minf(k, max_scale)
	var design_size := vp / k
	node.anchor_left = 0.0
	node.anchor_top = 0.0
	node.anchor_right = 0.0
	node.anchor_bottom = 0.0
	node.offset_left = 0.0
	node.offset_top = 0.0
	node.offset_right = design_size.x
	node.offset_bottom = design_size.y
	node.offset_transform_enabled = true
	node.offset_transform_visual_only = false
	node.offset_transform_pivot = Vector2.ZERO
	node.offset_transform_pivot_ratio = Vector2.ZERO
	node.offset_transform_scale = Vector2(k, k)
	return k

func _on_ui_scale_config_changed(key: String, value: Variant) -> void:
	if key == "ui_scale_mode":
		set_ui_scale(int(value))
	elif key == "*":
		apply_configured_ui_scale()

## 冷启动应用：由 Main 在配置预加载后调用。默认档位只在用户未显式配置时生效。
func apply_configured_ui_scale() -> void:
	var cfg := ServiceHub.config
	var mode := cfg.get_int("ui_scale_mode", UI_SCALE_DEFAULT)
	if not _user_config_has_key("ui_scale_mode"):
		mode = UI_SCALE_DEFAULT
	set_ui_scale(mode)

func _user_config_has_key(key: String) -> bool:
	var cfg := ServiceHub.config
	if not FileAccess.file_exists(ConfigManager.USER_CONFIG_PATH):
		return false
	var user_cfg: Dictionary = cfg.load_config(ConfigManager.USER_CONFIG_PATH)
	for section in user_cfg.keys():
		var sec: Variant = user_cfg[section]
		if sec is Dictionary and (sec as Dictionary).has(key):
			return true
	return false

## 切换 UI 缩放档位，修改当前窗口基准分辨率；同档重复调用直接返回。
func set_ui_scale(mode: int) -> void:
	if mode == UI_SCALE_DEPRECATED_4K:
		mode = 0
	mode = clampi(mode, 0, UI_SCALE_RESOLUTIONS.size() - 1)
	var changed := mode != _ui_scale_mode
	_ui_scale_mode = mode
	_apply_ui_scale_resolution()
	if changed:
		var res := UI_SCALE_RESOLUTIONS[mode]
		GLogger.info("UI 缩放档位已切换为 %d×%d" % [res.x, res.y], "ThemeManager")

func _apply_ui_scale_resolution() -> void:
	get_window().content_scale_size = UI_SCALE_RESOLUTIONS[_ui_scale_mode]

# ============ 背景管理 ============
#
# 分工：
#   ThemeManager —— 配置读写（theme.ini [backgrounds]）、背景图缓存/异步读盘、默认背景生成、主背景双缓冲切换
#   ViewBackground（UI/Theme/ViewBackground.gd）—— 挂在背景 TextureRect 上，自己解析类型并应用纹理
#
# 页面背景不要在这里手动 apply，也不要再往背景上叠主题色：节点自管。

## 已注册的背景节点（instance_id → ViewBackground）
var _background_nodes: Dictionary[int, Node] = {}
func get_view_background(view_name: String) -> Dictionary:
	var bg: Dictionary = {}
	var prefix := "bg_" + view_name + "_"
	for key in _backgrounds:
		if key.begins_with(prefix):
			bg[key.substr(prefix.length())] = _backgrounds[key]
	return bg

func set_view_background(view_name: String, config: Dictionary) -> void:
	var prefix := "bg_" + view_name + "_"
	for key in config:
		_backgrounds[prefix + key] = config[key]
	GLogger.info("视图背景设置已更新: %s" % view_name, "ThemeManager")
	save_theme()
	# 仅刷新背景（不 emit theme_changed，避免触发 refresh_theme_only 完整主题刷新导致卡顿）
	refresh_backgrounds()

## 背景节点在 _ready 里自注册（ViewBackground）
func register_background(node: Node) -> void:
	if node:
		_background_nodes[node.get_instance_id()] = node

func unregister_background(node: Node) -> void:
	if node:
		_background_nodes.erase(node.get_instance_id())

## 通知所有背景节点按当前配置/主题重新应用。
## ViewBackground 内部有配置指纹，未变化时不会重建纹理。
func refresh_all_backgrounds() -> void:
	var stale: Array[int] = []
	for id in _background_nodes.keys():
		var node: Node = _background_nodes[id]
		if is_instance_valid(node):
			node.apply()
		else:
			stale.append(id)
	for id in stale:
		_background_nodes.erase(id)

# ---- 默认背景色（未设置颜色的页面用，背景纹理由 ShaderGradientBackground 实时着色器绘制） ----

## 默认背景两端颜色：
##   深色 → 近黑的板面底 → 主题强调色暗部（一眼看出当前主题色，又不抢内容）
##   浅色 → 浅板面 → 浅主题色（浅色模式下不许留下整块深底）
func get_default_background_colors() -> Array[Color]:
	if _appearance == "light":
		var top := get_color("surface_low").lightened(0.05)
		return [top, get_color("primary_light").lerp(get_color("surface_low"), 0.35)]
	return [get_color("surface_low").darkened(0.15), get_color("primary_dark").darkened(0.55)]

## 默认背景的代表色（启动图底色等单色场景用）
func get_default_background_color() -> Color:
	var cols := get_default_background_colors()
	return (cols[0] + cols[1]) * 0.5

## 默认背景的颜色指纹（背景节点判断是否跟随主题色刷新）
func get_default_background_key() -> String:
	var cols := get_default_background_colors()
	return cols[0].to_html() + cols[1].to_html()

## 获取已缓存的背景图（不触发磁盘 IO）；未缓存返回 null
func get_cached_background_image(file_name: String) -> Texture2D:
	if file_name.is_empty():
		return null
	# 缓存命中检查（同时校验纹理是否仍有效，避免引用已释放资源）
	if _bg_image_cache.has(file_name):
		var cached = _bg_image_cache[file_name]
		if is_instance_valid(cached):
			return cached
		_bg_image_cache.erase(file_name)
	return null

## 同步加载背景图（读盘 + 缓存）。仅限用户触发的单图预览（如 ImageAdjust 弹窗），
## 批量应用背景请走 ViewBackground.apply（缓存命中立即、未命中走异步加载）。
func load_background_image(file_name: String) -> Texture2D:
	var cached := get_cached_background_image(file_name)
	if cached:
		return cached
	var full_path := PathHelper.get_background_dir().path_join(file_name)
	if not FileAccess.file_exists(full_path):
		return null
	var img := ImageUtil.load_image_file(full_path)
	if img == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	if tex:
		_bg_image_cache[file_name] = tex
	return tex

## 请求异步加载背景图：命中缓存立即应用；否则入队由后台线程读盘（TMX-037）
func request_background_image(file_name: String, node: Node, stretch: String, align_name: String = "center") -> void:
	if file_name.is_empty() or not is_instance_valid(node):
		return
	var cached := get_cached_background_image(file_name)
	if cached:
		node.set_background_image(cached, stretch, align_name)
		return
	if not _bg_pending_nodes.has(file_name):
		_bg_pending_nodes[file_name] = []
		_bg_load_queue.append(file_name)
	_bg_pending_nodes[file_name].append({"node": node, "stretch": stretch, "align": align_name})
	_start_bg_load_if_idle()

func _start_bg_load_if_idle() -> void:
	if _bg_load_thread != null or _bg_load_queue.is_empty():
		return
	var file_name: String = _bg_load_queue[0]
	_bg_load_queue.pop_front()
	_bg_load_thread = Thread.new()
	_bg_load_thread.start(_bg_image_load_worker.bind(file_name))

## 后台线程：读取图片文件（纯文件 IO，不在主线程执行）
func _bg_image_load_worker(file_name: String) -> void:
	var full_path := PathHelper.get_background_dir().path_join(file_name)
	var img: Image = null
	if FileAccess.file_exists(full_path):
		img = ImageUtil.load_image_file(full_path)
	# call_deferred 跨线程投递到主线程是安全的
	call_deferred("_on_bg_image_loaded", file_name, img)

## 主线程：把后台加载的图片应用到所有等待中的背景节点
func _on_bg_image_loaded(file_name: String, img: Image) -> void:
	if _bg_load_thread:
		_bg_load_thread.wait_to_finish()
		_bg_load_thread = null
	var tex: Texture2D = null
	if img:
		tex = ImageTexture.create_from_image(img)
		if tex:
			_bg_image_cache[file_name] = tex
	var entries: Array = _bg_pending_nodes.get(file_name, [])
	_bg_pending_nodes.erase(file_name)
	for entry in entries:
		var node: Variant = entry.get("node")
		# 加载失败：保持占位（ViewBackground 已铺默认背景）
		if tex and is_instance_valid(node):
			node.set_background_image(tex, str(entry.get("stretch", "cover")), str(entry.get("align", "center")))
	_start_bg_load_if_idle()

func _exit_tree() -> void:
	_flush_scheduled_save()
	if _bg_load_thread:
		_bg_load_thread.wait_to_finish()
		_bg_load_thread = null

## 计划一次延迟落盘（高频调用合并为最后一次变更后 0.25s 写一次）
func _schedule_save_theme() -> void:
	_save_pending = true
	if _save_timer:
		_save_timer.start()

func _flush_scheduled_save() -> void:
	if not _save_pending:
		return
	_save_pending = false
	if not save_theme():
		GLogger.error("主题延迟保存失败", "ThemeManager")

## 清除背景图片缓存（删除背景文件后调用，避免缓存指向已删除的文件）
## 传空字符串清空全部缓存，否则只清除指定 file_name
func invalidate_background_cache(file_name: String = "") -> void:
	if file_name.is_empty():
		_bg_image_cache.clear()
	else:
		_bg_image_cache.erase(file_name)

# ============ 样式工具方法 ============

## 判断节点是否对某个状态持有「本地覆盖」的 StyleBox（theme_override_styles）。
## 只有本地覆盖的 StyleBox 才是该节点私有的，可以安全就地改色；
## 若某状态没有覆盖，get_theme_stylebox 会沿 Theme 链返回**共享**的 StyleBox，
## 就地修改会连带改掉所有使用该 Theme 的控件（别名污染），故一律跳过。
func has_local_stylebox(node: Control, state: String) -> bool:
	return node != null and node.has_theme_stylebox_override(state)

## 修改节点已有 StyleBox 的 bg_color（不新建 StyleBox，保留 tscn 预设的圆角/边框等配置）
## 仅作用于节点自带的 theme_override_styles，避免误改共享 Theme 资源
func _modify_panel_color(node: Control, color_key: String) -> void:
	if not has_local_stylebox(node, "panel"):
		return
	_apply_color_to_stylebox(node.get_theme_stylebox("panel"), get_color(color_key))

## 只替换 RGB，保留目标 StyleBox 原有的 alpha（避免主题改色时把作者设定的透明度覆盖掉）
func _tint_keep_alpha(color: Color, alpha: float) -> Color:
	return Color(color.r, color.g, color.b, alpha)

## 由底色推导描边色：深色模式往上提亮、浅色模式往下压暗，
## 否则浅色模式下 lightened(0.3) 会趋近纯白而导致面板边框「蒸发」。
func _border_from(color: Color) -> Color:
	return color.darkened(0.18) if _appearance == "light" else color.lightened(0.3)

## 统一给（原生 StyleBoxFlat 或自定义自绘风格框）设置 bg_color/border_color
## 只改色相，透明度沿用各 StyleBox 自身配置
func _apply_color_to_stylebox(sb: StyleBox, color: Color) -> void:
	# StyleBoxFlat 与原生/自定义渐变风格框（StyleBoxHighlightGradient 继承 StyleBox 基类，属性命名一致）走同一套改色
	sb.bg_color = _tint_keep_alpha(color, sb.bg_color.a)
	sb.border_color = _tint_keep_alpha(_border_from(color), sb.border_color.a)

## 对按钮各状态（normal/hover/pressed/hover_pressed）stylebox 应用主题色，各状态自带明暗变体
## 仅处理按钮本地覆盖的状态样式（见 has_local_stylebox）
func _modify_button_states_color(btn: Button, color_key: String) -> void:
	var base := get_color(color_key)
	for spec in [
		["normal", base],
		["hover", base.lightened(0.12)],
		["pressed", base.darkened(0.15)],
		["hover_pressed", base],
	]:
		if not has_local_stylebox(btn, spec[0]):
			continue
		_apply_color_to_stylebox(btn.get_theme_stylebox(spec[0]), spec[1])

## 原地改 theme 里某个状态 StyleBox 的颜色。几何（圆角/边框宽/边距/阴影尺寸）全部来自
## MainTheme.tres，这里只碰颜色；唯一的例外是 corner_detail —— 它由圆角半径推导，
## 半径不同的样式盒写死同一个值反而更糟，故按 r/3 归一化。
## 取到的就是 theme 内那一份实例，改完即生效，不需要再 set_stylebox 写回一次。
## alpha 给禁用态整体降不透明度用。
## 取主题里某类型/状态的样式盒；主题没定义时返回 null。
## 不能直接 `get_stylebox`：它在缺项时会回落到基类型（或引擎默认主题）的那一份，
## 对它赋色等于把基类型染了。
func _theme_box(thm: Theme, type: String, state: String) -> StyleBox:
	if not thm.has_theme_item(Theme.DATA_TYPE_STYLEBOX, state, type):
		return null
	return thm.get_stylebox(state, type)

func _set_theme_stylebox(theme: Theme, type: String, state: String, bg: Color, border: Color, shadow: Color = Color(0, 0, 0, 0), alpha: float = 1.0) -> void:
	if not theme.has_theme_item(Theme.DATA_TYPE_STYLEBOX, state, type):
		return
	var sb := theme.get_stylebox(state, type)
	var bg_c := Color(bg.r, bg.g, bg.b, bg.a * alpha)
	var bd_c := Color(border.r, border.g, border.b, border.a * alpha)
	
	sb.bg_color = bg_c
	sb.border_color = bd_c
	sb.shadow_color = shadow
	
	if sb is StyleBoxFlat:
		var r := maxi(sb.corner_radius_top_left, maxi(sb.corner_radius_top_right,
			maxi(sb.corner_radius_bottom_right, sb.corner_radius_bottom_left)))
		sb.corner_detail = clampi(int(r / 3.0), 3, 8)

## 取色器（ColorPicker）主题里唯一还随主题变的东西：取色光标颜色。
## 尺寸（label_width/sv_width/sv_height/h_width/margin）已全部收进 MainTheme.tres，
## 不再每帧/每次切主题都重写一遍常量。
func _style_color_picker(tmp: Theme) -> void:
	# 取色光标：外圈用正文色，浅色模式下避免白圈糊在浅色色板上
	tmp.set_color("focused_not_editing_cursor_color", "ColorPicker", get_color("text_primary"))

## 取色器弹层（ColorPickerButton.get_popup() 返回的 PopupPanel）
func style_color_picker_popup(btn: ColorPickerButton) -> void:
	if not btn:
		return
	var pop := btn.get_popup()
	if not pop:
		return
	if pop.has_theme_stylebox_override("panel"):
		pop.remove_theme_stylebox_override("panel")

## 取色器尺寸。
## label_width / sv_width / sv_height / h_width / margin 这些纯静态常量已经写进
## MainTheme.tres 的 ColorPicker/constants/*，不必每个实例再 override 一遍。
## 这里只处理「主题常量管不到」的两件事——它们都得靠遍历节点才能做：
##   1. GridContainer 里 SpinBox 太宽会把滑条挤扁（spin_box 最小宽 = LineEdit 最小宽 + 按钮块）；
##   2. 滑块默认只有 ~16px 高，触摸点不中。
func _enlarge_color_picker(pk: ColorPicker) -> void:
	# 滑条热区：滑块本身要有足够高度才点得中（默认 ~16px）
	for child in pk.find_children("*", "HSlider", true, false):
		var s := child as HSlider
		s.custom_minimum_size.y = maxf(s.custom_minimum_size.y, 44.0)
		s.focus_mode = Control.FOCUS_NONE
	# 数值输入框（R/G/B/A/I 右侧那格）压窄：它是滑条的竞争对手，不是主角。
	# 只动横向最小宽度，纵向保持原样，触摸热区不受影响。
	for child in pk.find_children("*", "SpinBox", true, false):
		var sb := child as SpinBox
		sb.custom_minimum_size.x = 96
		sb.size_flags_horizontal = Control.SIZE_FILL
		# 内部 LineEdit 也要一并收窄，否则 get_bound_minimum_size() 仍按大字撑开
		sb.get_line_edit().custom_minimum_size.x = 0
	pk.custom_minimum_size = Vector2(maxf(pk.custom_minimum_size.x, 640.0), 0)

## TabContainer 主题样式
## 几何（content margin 撑高度/左右留白、圆角、字号）与基础样式全部由 Main.tscn 的
##   - 选中标签：背景 = 内容面板同色(surface)，与面板视觉合并；
##   - 未选中标签：tscn 已设纯透明，这里不额外上色；
##   - 标签按钮在顶部时，底部与内容相接故不圆角、仅顶部圆角（默认按"上方"布局，不区分左右）。
func _style_tab_container(theme: Theme, tmp: Theme) -> void:
	var surface := get_color("surface")
	var border_soft := get_color("border_soft")

	# 选中标签与内容面板同色 → 无缝合并（几何沿用 tscn，仅改底色）
	_set_theme_stylebox(theme, "TabContainer", "tab_selected", surface, Color(0, 0, 0, 0))
	# 内容面板：surface + 弱描边
	_set_theme_stylebox(theme, "TabContainer", "panel", surface, border_soft)
	# 未选中标签保持 tscn 的透明，不在这里上色

	# 文字色随外观模式翻转（深色浅字 / 浅色深字），字号仍由 tscn 的 font_size 决定
	tmp.set_color("font_selected_color", "TabContainer", get_color("text_primary"))
	tmp.set_color("font_unselected_color", "TabContainer", get_color("text_secondary"))

func _theme_button_set_color(theme: Theme, base_color: Color, type: String = "Button") -> void:
	var surface := get_color("surface_high")
	var surface_hover := get_color("surface_hover")
	var surface_low := get_color("surface_low")
	var border := get_color("border")
	var border_soft := get_color("border_soft")

	_set_theme_stylebox(theme, type, "normal", surface, border)
	_set_theme_stylebox(theme, type, "hover", surface_hover, Color(base_color.r, base_color.g, base_color.b, 0.85))
	_set_theme_stylebox(theme, type, "pressed", base_color.darkened(0.15), base_color.lightened(0.1))
	_set_theme_stylebox(theme, type, "hover_pressed", base_color.darkened(0.32), base_color.darkened(0.05))
	_set_theme_stylebox(theme, type, "focus", Color(0, 0, 0, 0), base_color)
	# 禁用态：底色压到 surface_low（浅色下这是最深的一层）+ 弱描边，让它明确"凹下去且不可点"。
	# 不做整体降透明度——降了会把里面的文字/图标一起洗淡，禁用字必须仍然读得清。
	var dis_bg := surface_low.darkened(0.06) if _appearance == "light" else surface_low
	_set_theme_stylebox(theme, type, "disabled", dis_bg, border_soft)

## 共享 R12 按钮是实心强调色填充，禁用后就算换成 surface_low 仍显得"能按"，
## 额外降到 0.6 不透明度拉开对比。主 Theme 的按钮不走这条（保持全不透明，字才清楚）。
func _style_shared_r12_disabled(theme: Theme) -> void:
	var dis_bg := get_color("surface_low").darkened(0.06) \
		if _appearance == "light" else get_color("surface_low")
	_set_theme_stylebox(theme, "Button", "disabled", dis_bg, get_color("border_soft"), Color.TRANSPARENT, 0.6)

# ============ 共享按钮 Theme（几何 .tres，颜色随主题） ============

## 刷新共享按钮 Theme 资源的四态颜色。
## 几何参数（圆角/边框宽度/边距）收在 UI/Theme/BtnTheme/*.tres 里，颜色在此按当前主题统一写入。
## 资源按 uid 单例缓存，改一次即同步所有引用场景（含 duplicate 的列表项）。
func _refresh_shared_btn_themes() -> void:
	# 每个 Theme 各自静默写入、末尾抛一次 changed（原因同 _refresh_theme_colors：
	# 原地改 StyleBox 属性每次都会触发一轮整树重算，这里 5 态 × 3 属性 = 15 轮）
	# ListBtn-ColorBorder — 列表项按钮（album/song/sorted 共用）：与专辑节点同款（边框 pri_light + 半透明底 + focus 阴影）
	var list_theme := load(SHARED_LIST_BTN_THEME_PATH) as Theme
	list_theme.set_block_signals(true)
	_style_shared_list_btn_theme(list_theme)
	list_theme.set_block_signals(false)
	list_theme.emit_changed()
	# R12NoBorder — 圆角12 无边框按钮（PopupWindow/KeySequenceItem/MidiView/PlayView/ValueButton 共用）：与主 Theme 按钮同款（primary 三阶）
	var r12_theme := load(SHARED_R12_BTN_THEME_PATH) as Theme
	r12_theme.set_block_signals(true)
	_style_shared_flat_btn_theme(r12_theme)
	_style_shared_r12_disabled(r12_theme)
	r12_theme.set_block_signals(false)
	r12_theme.emit_changed()

## 列表项按钮 Theme 四态颜色（现代风格：不透明描边 + 透明底，四态用不同色阶区分）。
## 列表项的封面/标题是 show_behind_parent（画在 StyleBox 之下），因此这里**不使用任何填充**
## （哪怕半透明也会盖住封面、透出封面方角）；交互态改用卡片外侧的辉光来表达。
## 色阶：normal 中性描边 → hover 强调色 → pressed/hover_pressed 亮强调色（选中）→ focus 亮强调色
func _style_shared_list_btn_theme(theme: Theme) -> void:
	var p := get_color("primary")
	var pl := get_color("primary_light")
	var border := get_color("border")
	# normal — 中性描边，透明底，无辉光。border 在深色模式偏暗，压在暗背景上看不出卡片轮廓，故提亮一档
	_set_theme_stylebox(theme, "Button", "normal", Color(0, 0, 0, 0), border.lightened(0.18) if _appearance != "light" else border, Color(0, 0, 0, 0))
	# hover — 强调色描边 + 强调色辉光
	_set_theme_stylebox(theme, "Button", "hover", Color(0, 0, 0, 0), p, Color(p.r, p.g, p.b, 0.45))
	# pressed / hover_pressed — 亮强调色描边 + 更强辉光（.tres 中二者共享同一 StyleBox）
	_set_theme_stylebox(theme, "Button", "pressed", Color(0, 0, 0, 0), pl, Color(pl.r, pl.g, pl.b, 0.6))
	_set_theme_stylebox(theme, "Button", "hover_pressed", Color(0, 0, 0, 0), pl, Color(pl.r, pl.g, pl.b, 0.6))
	# focus — 亮强调色描边 + 轻微辉光
	_set_theme_stylebox(theme, "Button", "focus", Color(0, 0, 0, 0), pl, Color(pl.r, pl.g, pl.b, 0.35))

## 圆角12 无边框按钮 Theme 四态颜色（solid 强调填充，交互态提亮/压暗）
func _style_shared_flat_btn_theme(theme: Theme) -> void:
	var base := get_color("primary")
	var colors: Dictionary
	if _appearance == "light":
		# 浅色模式：实心强调色填充（呼应浅色前「以主题色为主」的风格），文字深色（见 _refresh_theme_colors 的 Button font_color）
		colors = {
			"normal": base,
			"hover": base.lightened(0.10),
			"pressed": base.darkened(0.18),
			"focus": base.lightened(0.10),
		}
	else:
		colors = {
			"normal": base.darkened(0.28),
			"hover": base.darkened(0.05),
			"pressed": base.darkened(0.48),
			"focus": base.lightened(0.05),
		}
	for state in colors:
		_set_theme_stylebox(theme, "Button", state, colors[state], Color(0, 0, 0, 0))
	# focus 态在 .tres 里是「空心描边」（draw_center=false），bg_color 不生效，需同步描边色
	_set_theme_stylebox(theme, "Button", "focus", Color(0, 0, 0, 0), base)

func _style_panel_set_bg_color(panel: Control, color: Color) -> void:
	if not has_local_stylebox(panel, "panel"):
		return
	var sb := panel.get_theme_stylebox("panel")
	sb.bg_color = _tint_keep_alpha(color, sb.bg_color.a)
	sb.border_color = _tint_keep_alpha(_border_from(color), sb.border_color.a)

## 修改按钮自带的 normal/pressed/hover StyleBoxFlat 颜色（保留 tscn 的 skew/border/shadow/alpha 配置）
## 仅处理按钮本地覆盖的状态样式（见 has_local_stylebox），避免误改共享 Theme 资源
func _style_button_set_bg_color(btn: Button, color: Color) -> void:
	for spec in [
		["normal", color],
		["pressed", color.darkened(0.25)],
		["hover", color.lightened(0.15)],
	]:
		if not has_local_stylebox(btn, spec[0]):
			continue
		var sb := btn.get_theme_stylebox(spec[0])
		sb.bg_color = _tint_keep_alpha(spec[1], sb.bg_color.a)

## 次级扁平按钮（商店/资源页的工具条、分页、标签页按钮）统一上色。
## 几何（圆角/边距）仍由各 .tscn 的本地样式盒决定，这里只写三态底色与字色。
## 常态底=surface_high、悬停=surface_hover、按下=primary_dark，描边=border；
## 字色常态走 text_secondary（弱化），悬停/焦点回到 text_primary。
## 原先 StoreView 与 ResourceView 各有一份几乎相同的 _style_flat_button，
## 调用点传的 5 个参数也全都一样，故合并到此处。
func style_flat_button(btn: Button) -> void:
	var surface_high := get_color("surface_high")
	var surface_hover := get_color("surface_hover")
	var primary_dark := get_color("primary_dark")
	var primary_light := get_color("primary_light")
	var border := get_color("border")
	var hover_border := get_color("primary") if _appearance == "light" else primary_light

	for spec in [
		["normal", surface_high, border],
		["hover", surface_hover, hover_border],
		["pressed", primary_dark, primary_light],
	]:
		var sb: StyleBoxFlat = btn.get_theme_stylebox(spec[0])
		sb.bg_color = _tint_keep_alpha(spec[1], sb.bg_color.a)
		sb.border_color = spec[2]

	btn.add_theme_color_override("font_color", get_color("text_secondary"))
	btn.add_theme_color_override("font_hover_color", get_color("text_primary"))
	# 禁用态统一走 text_disabled（低饱和深灰）。不要再额外降透明度：
	# 颜色本身已经够"熄火"，再叠 alpha 会淡到看不清
	var disabled_text := get_color("text_disabled")
	btn.add_theme_color_override("font_disabled_color", disabled_text)
	btn.add_theme_color_override("icon_disabled_color", disabled_text)

# ============ 取色器统一配置 ============

## 统一所有 ColorPicker 的可见元素与交互参数。
## 手机上学一个复杂取色器毫无意义：色板点选 + HSV/Alpha 滑条足够，其余全关。
## 任何新建 ColorPickerButton 的地方都应调用本函数，避免各处各写一套导致风格漂移。
##   edit_alpha — 是否显示透明度滑条（背景色类需要，音符颜色类不需要）
func setup_color_picker(btn: ColorPickerButton, edit_alpha: bool = false) -> void:
	var pk := btn.get_picker()
	pk.edit_alpha = edit_alpha
	# 纯色模式下不需要强度滑条
	pk.edit_intensity = false
	# 以下全是"占地方且在小屏上点不动"的元素，统一关掉
	pk.sampler_visible = false      # 屏幕吸管
	pk.presets_visible = false      # 预设色块网格
	pk.can_add_swatches = false     # 自定义色板增删
	pk.sliders_visible = true       # 保留：HSV / Alpha / Hex 滑条（这是唯一需要的输入方式）
	pk.color_modes_visible = false   # RGB/HSV/RAW 模式切换标签
	pk.hex_visible = true           # 保留十六进制输入
	_enlarge_color_picker(pk)
	style_color_picker_popup(btn)

# ============ 全局刷新 ============

## 主题应用者注册表：视图/组件在 _ready 时注册，refresh_theme_only 遍历调用其 apply_theme()
## 懒加载视图实例化后自动注册，不再依赖 ThemeManager 主动按路径查找节点，从根本上解决懒加载时序问题
## 用 instance_id → Node 的字典而非 Array：DelView 展开 2200 首会注册数千个
## TextScrollHelper，Array.has() 的线性查找会让注册退化成O(N²)
var _theme_appliers: Dictionary[int, Node] = {}

## 注册主题应用者（视图/组件 _ready 时调用，并自调一次 apply_theme() 完成首次着色）
func register_theme_applier(node: Node) -> void:
	if node:
		_theme_appliers[node.get_instance_id()] = node

## 注销主题应用者（视图/组件 _exit_tree 时调用，防止 refresh 时访问已释放节点）
func unregister_theme_applier(node: Node) -> void:
	if node:
		_theme_appliers.erase(node.get_instance_id())

## 刷新主题色（同时刷新由主题衍生的默认背景）
## 仅刷新调色板、Theme 资源，并广播通知所有已注册应用者各自更新内部样式；
## 背景图不再重新读盘（用户配了具体背景的节点会因配置指纹未变而跳过），
## 只有 type=default 的页面会重新生成主题渐变。
##
## 注意：本函数是协程（含 await get_tree().process_frame），但调用方无需 await：
## - 主题色挨个帧更新在视觉上可接受；
## - 真正的痛点是 godot 内部对 StyleBox/Theme 的批量重绘卡顿，分帧是把卡顿摊到多帧而非消除。
## - 短时间内连续调用会并发执行多个协程，但 _palette 已是终态值，每帧的阶段幂等。
func refresh_theme_only() -> void:
	# 清屏色纯 Palette 计算，不依赖 Main，先同步掉（避免露底时看到上一套主题的底色）
	apply_clear_color()
	var main := GlobalNodes.main
	if not main:
		return

	# 第一阶段：全局 Theme 资源（触发大面积重绘，单独一帧）
	# 注意：切换主题色不再清空背景缓存，背景与主题色独立（避免 Image.load_from_file 同步阻塞）
	# 主题已抽成独立 .tres（gui/theme/custom 指向它），作为项目默认主题覆盖全部 Control，
	# 不再需要把 Main 的 theme 手动下推（含 skew 下 Node2D 子树）—— 那些节点自动继承项目默认主题。
	if _main_theme == null:
		_main_theme = load(MAIN_THEME_PATH) as Theme
	_refresh_theme_colors(_main_theme)
	_refresh_popup_theme()
	# 共享按钮 Theme（几何 .tres，颜色随主题）—— 资源单例，改一次即同步所有引用场景
	_refresh_shared_btn_themes()
	await get_tree().process_frame

	# 第二阶段：广播通知所有已注册应用者各自更新内部样式
	# 视图/组件在 _ready 时 register_theme_applier(self) 并自调 apply_theme() 完成首次着色；
	# 懒加载视图实例化后自动注册，不再有"启动阶段查找节点落空"的问题。
	# apply_theme() 可能触发节点释放进而 unregister，故先收集再统一 erase（不在迭代中改字典）
	var stale: Array[int] = []
	# 先取 key 快照：apply_theme 期间可能有节点注销/新注册，不能边遍历边改字典。
	var ids: Array = _theme_appliers.keys()
	var applied := 0
	for id in ids:
		if not _theme_appliers.has(id):
			continue
		var applier: Node = _theme_appliers[id]
		if is_instance_valid(applier) and applier.has_method("apply_theme"):
			applier.apply_theme()
			applied += 1
			# 分帧广播：即使个别视图较重，也不会一次性冻结整个切换过程
			if applied % 12 == 0:
				await get_tree().process_frame
		else:
			stale.append(id)
	for id in stale:
		_theme_appliers.erase(id)
	# 第三阶段：默认背景由主题色衍生，强调色/深浅色变了必须重算
	# （配了 solid/gradient/image/cover 的节点指纹未变，apply 直接返回，不会重建纹理）
	refresh_backgrounds()
	GLogger.debug("主题刷新完成: %s" % _theme_name, "ThemeManager")

func _on_theme_changed(preset_name: String) -> void:
	# 如果信号携带的预设名在配置中存在且与当前不同，应用它
	if _presets.has(preset_name) and preset_name != _theme_name:
		var p: Dictionary = _presets[preset_name]
		for key in p:
			var val: String = p[key]
			if val.is_valid_html_color():
				_palette[key.to_lower()] = Color(val)
		# 强调色就位后，按当前外观模式并入中性层（浅色需重新从强调色衍生）
		_apply_neutral_layer()
		_theme_name = preset_name
		GLogger.info("主题预设已应用: %s (%d 色)" % [preset_name, _palette.size()], "ThemeManager")
		# 外部驱动的预设切换：re-apply 后需要 save + refresh
		save_theme()
		refresh_theme_only()

## 仅刷新背景（设置界面改背景、或主题色/深浅色变化后调用）
func refresh_backgrounds() -> void:
	apply_clear_color()
	refresh_all_backgrounds()

func get_theme_name() -> String:
	return _theme_name

func is_loaded() -> bool:
	return _loaded

# ============ 主背景交叉淡入淡出切换 ============

# 主背景交叉淡入淡出状态
var _active_bg: ViewBackground = null       # 当前可见的背景节点（初始为 Background）
var _inactive_bg: ViewBackground = null      # 备用背景节点（初始为 Background2）
var _current_main_bg_view: String = "main" # 当前主背景所属的 view_name
var _bg_switch_tween: Tween = null        # 切换补间
const _BG_SWITCH_DURATION := 0.4         # 交叉淡入淡出时长（秒）

## 初始化主背景节点引用（延迟调用确保 Main 就绪）
func _init_main_bg_nodes() -> void:
	var main := GlobalNodes.main
	if not main:
		return
	_active_bg = main.get_node_or_null("Background") as ViewBackground
	_inactive_bg = main.get_node_or_null("Background2") as ViewBackground
	if _active_bg and _inactive_bg:
		_active_bg.modulate.a = 1.0
		_active_bg.visible = true
		_inactive_bg.modulate.a = 0.0
		_inactive_bg.visible = false
		# 应用初始背景（main 组）
		_active_bg.set_view("main")
		_current_main_bg_view = "main"

## UIState → 主背景组映射（空字符串表示不切主背景，使用独立节点）
func _get_bg_view_name_for_state(state: int) -> String:
	match state:
		UIStateManager.UIState.ALBUM_VIEW, \
		UIStateManager.UIState.SONG_VIEW, \
		UIStateManager.UIState.SORTED_VIEW:
			return "main"
		UIStateManager.UIState.MIDI_VIEW:
			return "midi"
		UIStateManager.UIState.STORE_VIEW:
			return "store"
		UIStateManager.UIState.SCORE_VIEW:
			return "score"
		UIStateManager.UIState.TRACK_VIEW:
			return "track"
		UIStateManager.UIState.SETTINGS_VIEW:
			return "setting"
		# 个人资料与排行榜共用 profile 背景组：两页互切时主背景保持不动
		UIStateManager.UIState.PROFILE_VIEW, \
		UIStateManager.UIState.RANK_VIEW:
			return "profile"
		_:
			return ""

## 主背景节点是否被独立背景页面隐藏（暂停实时渐变绘制与刷新）
var _main_bg_hidden: bool = false

## state_changed 回调：触发主背景交叉淡入淡出
func _on_state_changed_for_bg(_old_state: int, new_state: int) -> void:
	var target_view := _get_bg_view_name_for_state(new_state)
	if target_view.is_empty():
		# PLAY_VIEW 自身有打歌封面背景与专属效果，隐藏主背景避免其渐变着色器空跑；
		# 其它没有独立背景的页面（Profile/Chara/MusicPlayer）需要恢复主背景
		_set_main_bg_hidden(new_state == UIStateManager.UIState.PLAY_VIEW)
		return
	if _main_bg_hidden:
		_set_main_bg_hidden(false)
		if target_view != _current_main_bg_view:
			_switch_main_bg(target_view)
		return
	if target_view == _current_main_bg_view:
		return  # 同组内不切换（如 main 组内 AlbumView↔SongView）
	_switch_main_bg(target_view)

func _set_main_bg_hidden(hidden: bool) -> void:
	if not _active_bg or not _inactive_bg:
		return
	if _main_bg_hidden == hidden:
		return
	_main_bg_hidden = hidden
	if _bg_switch_tween and _bg_switch_tween.is_valid():
		_bg_switch_tween.kill()
		_bg_switch_tween = null
		_current_main_bg_view = _active_bg.get_view()
	if hidden:
		_active_bg.visible = false
		_inactive_bg.visible = false
		_active_bg.modulate.a = 1.0
		_inactive_bg.modulate.a = 0.0
	else:
		_active_bg.visible = true
		_active_bg.modulate.a = 1.0
		_inactive_bg.visible = false
		_inactive_bg.modulate.a = 0.0

## 切换主背景到 target_view：新背景不透明铺在下方，旧背景在上层淡出露出新背景
func _switch_main_bg(target_view: String) -> void:
	if not _active_bg or not _inactive_bg:
		return
	# 杀掉正在进行的切换补间，并同步状态（避免补间中途被 kill 时角色未交换导致闪烁）
	if _bg_switch_tween and _bg_switch_tween.is_valid():
		_bg_switch_tween.kill()
		_active_bg.modulate.a = 1.0
		_active_bg.visible = true
		_inactive_bg.modulate.a = 0.0
		_inactive_bg.visible = false
		_current_main_bg_view = _active_bg.get_view()
	# 新背景必须先于旧背景绘制（位于下层），否则淡出方向会反过来
	var parent := _inactive_bg.get_parent()
	if parent != null and parent == _active_bg.get_parent():
		parent.move_child(_inactive_bg, _active_bg.get_index())
	else:
		GLogger.warning("主背景双缓冲节点不在同一父节点下，无法调整层级", "ThemeManager")
	_inactive_bg.visible = true
	_inactive_bg.modulate.a = 1.0
	_inactive_bg.set_view(target_view)
	_bg_switch_tween = AniMGR.create_managed_tween(self)
	_bg_switch_tween.tween_property(_active_bg, "modulate:a", 0.0, _BG_SWITCH_DURATION)
	_bg_switch_tween.tween_callback(func():
		_active_bg.modulate.a = 0.0
		_active_bg.visible = false
		# 交换 active/inactive 角色，下次切换时新背景应用到刚变成 inactive 的节点
		var tmp := _active_bg
		_active_bg = _inactive_bg
		_inactive_bg = tmp
	)
	_current_main_bg_view = target_view

# ============ Theme 颜色刷新 ============

## 更新 Main 节点上已有 Theme 资源的 StyleBoxFlat 颜色（不新建 Theme）。
## 颜色（set_color / set_constant / set_font_size）先汇入临时 Theme，末尾 merge_with 一次性
## 并入 thm：Godot 在 merge_with 内部 freeze 期间完成全部写入、帧末只 emit 一次 changed，
## 避免每次 set_color 都触发一轮整树主题传播。
## 注意 StyleBox 的颜色不在此列——它们是原地改 .tres 里的共享实例，改的瞬间就生效，
## 既没法也不该塞进 tmp 再合并。
## 主题写入必须整段静默，避免主题树反复重算
func _refresh_theme_colors(thm: Theme) -> void:
	thm.set_block_signals(true)
	_refresh_theme_colors_impl(thm)
	thm.set_block_signals(false)
	thm.emit_changed()

## 弹窗专属主题：ButtonPrimary / ButtonClose 只在 PopupWindow 子树内可见
const POPUP_THEME_PATH := "res://UI/Theme/PopupTheme.tres"
var _popup_theme: Theme = null

## 按当前调色板刷新弹窗专属变体的颜色（结构与几何在 PopupTheme.tres 内）
func _refresh_popup_theme() -> void:
	if _popup_theme == null:
		_popup_theme = load(POPUP_THEME_PATH) as Theme
	if _popup_theme == null:
		return
	var p := get_color("primary")
	var pl := get_color("primary_light")
	var surface_low := get_color("surface_low")
	var surface_hover := get_color("surface_hover")
	var border_soft := get_color("border_soft")

	_popup_theme.set_block_signals(true)

	# ButtonPrimary：实心强调填充的主操作按钮（确认 / 应用 / 继续这类）
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "normal", p, _tint_keep_alpha(pl, 0.8))
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "hover", p.lightened(0.15), pl)
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "pressed", p.darkened(0.25), _tint_keep_alpha(pl, 0.8))
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "hover_pressed", p.darkened(0.25), _tint_keep_alpha(pl, 0.8))
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "disabled", surface_low, border_soft)
	_set_theme_stylebox(_popup_theme, "ButtonPrimary", "focus", Color(0, 0, 0, 0), pl)

	# ButtonClose：窗口右上角的关闭按钮。常态只有细边框不填色，悬停才给面
	_set_theme_stylebox(_popup_theme, "ButtonClose", "normal", surface_low, border_soft)
	_set_theme_stylebox(_popup_theme, "ButtonClose", "hover", surface_hover, p)
	_set_theme_stylebox(_popup_theme, "ButtonClose", "pressed", _tint_keep_alpha(p, 0.22), p)
	_set_theme_stylebox(_popup_theme, "ButtonClose", "focus", Color(0, 0, 0, 0), p)
	_popup_theme.set_color("icon_normal_color", "ButtonClose", get_color("text_secondary"))
	_popup_theme.set_color("icon_hover_color", "ButtonClose", get_color("text_primary"))
	_popup_theme.set_color("icon_pressed_color", "ButtonClose", p)
	_popup_theme.set_color("icon_focus_color", "ButtonClose", p)

	_refresh_popup_variants(_popup_theme)

	_popup_theme.set_block_signals(false)
	_popup_theme.emit_changed()

## 改写主题中已定义的 StyleBoxFlat 颜色（几何与 corner_detail 保留在 tres 内）
func _recolor_theme_box(thm: Theme, type: String, state: String, bg: Color, border: Color, shadow: Color = Color(0, 0, 0, 0)) -> void:
	if not thm.has_theme_item(Theme.DATA_TYPE_STYLEBOX, state, type):
		GLogger.error("主题缺少样式盒: %s/%s" % [type, state], "ThemeManager")
		return
	var sb := thm.get_stylebox(state, type) as StyleBoxFlat
	if sb == null:
		GLogger.error("主题样式盒类型不符: %s/%s" % [type, state], "ThemeManager")
		return
	sb.bg_color = bg
	if sb.border_width_left > 0 or sb.border_width_top > 0 or sb.border_width_right > 0 or sb.border_width_bottom > 0:
		sb.border_color = border
	sb.shadow_color = shadow

## 改写主题中已定义的颜色项
func _recolor_theme_item(thm: Theme, type: String, key: String, color: Color) -> void:
	if not thm.has_theme_item(Theme.DATA_TYPE_COLOR, key, type):
		GLogger.error("主题缺少颜色项: %s/%s" % [type, key], "ThemeManager")
		return
	thm.set_color(key, type, color)

## 输入框玻璃样式盒（GlassStyle.input_box）的底色与描边
func _glass_input_box_colors(state: String, light: bool, accent: Color) -> Array:
	var fill := Color(1, 1, 1, 0.46) if light else Color(1, 1, 1, 0.07)
	var border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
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
		"disabled", "read_only":
			fill = Color(0.5, 0.5, 0.55, 0.10)
			border = Color(0.5, 0.5, 0.55, 0.16)
		"normal":
			pass
		_:
			GLogger.error("未知的输入框样式状态: %s" % state, "ThemeManager")
	return [fill, border]

## 设置页导航/标签玻璃样式盒（_make_glass_box）的底色、描边与阴影色
func _glass_nav_colors(state: String, light: bool, accent: Color, shadow: Color) -> Array:
	var fill := Color(1, 1, 1, 0.44) if light else Color(1, 1, 1, 0.07)
	var border := Color(0.05, 0.06, 0.1, 0.22) if light else Color(1, 1, 1, 0.16)
	var shadow_color := shadow
	match state:
		"hover":
			fill = Color(1, 1, 1, 0.58) if light else Color(1, 1, 1, 0.11)
			border = Color(accent.r, accent.g, accent.b, 0.55)
		"pressed":
			fill = Color(accent.r, accent.g, accent.b, 0.24 if light else 0.30)
			border = Color(accent.r, accent.g, accent.b, 0.85)
		"disabled":
			fill = Color(0.5, 0.5, 0.55, 0.10)
			border = Color(0.5, 0.5, 0.55, 0.16)
			shadow_color = Color(0, 0, 0, 0)
		"focus":
			fill = Color(0, 0, 0, 0)
			border = Color(accent.r, accent.g, accent.b, 0.95)
			shadow_color = Color(0, 0, 0, 0)
		"normal":
			pass
		_:
			GLogger.error("未知的导航样式状态: %s" % state, "ThemeManager")
	return [fill, border, shadow_color]

## 刷新 GlassStyle 系列变体（MainTheme.tres 内定义）随主题与明暗变化的颜色
func _refresh_glass_variants(thm: Theme) -> void:
	var light := _appearance == "light"
	var gp := GlassStyle.text_primary()
	var gs := GlassStyle.text_secondary()
	var gd := GlassStyle.text_dim()
	var af := GlassStyle.accent_fill("violet")
	var at := GlassStyle.accent_text("violet")
	var afp := GlassStyle.accent_fill("pink")
	var atp := GlassStyle.accent_text("pink")
	var surface_low := get_color("surface_low")
	var border_soft := get_color("border_soft")
	var disabled_text := get_color("text_disabled")
	var zero := Color(0, 0, 0, 0)
	var shadow_glass := Color(0, 0, 0, 0.16 if light else 0.32)
	var shadow_card := Color(0, 0, 0, 0.14 if light else 0.30)
	var border_card := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var border_row := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	var border_soft_glass := Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12)
	var btn_press_bg := Color(af.r, af.g, af.b, 0.22 if light else 0.24)

	# 实心紫按钮（评论区发送按钮同形但样式盒独立）/ 幽灵按钮
	for t in ["GlassButtonViolet", "CommentSendButton"]:
		_recolor_theme_box(thm, t, "normal", af, Color(0.8, 0.8, 0.8, 1), Color(af.r, af.g, af.b, 0.30))
		_recolor_theme_box(thm, t, "hover", af.lightened(0.10 if light else 0.14), Color(0.8, 0.8, 0.8, 1), Color(af.r, af.g, af.b, 0.42))
		_recolor_theme_box(thm, t, "pressed", af.darkened(0.12), Color(0.8, 0.8, 0.8, 1), zero)
		_recolor_theme_box(thm, t, "focus", zero, Color(1, 1, 1, 0.75), zero)
		_recolor_theme_box(thm, t, "disabled", surface_low, border_soft, zero)
		_recolor_theme_item(thm, t, "font_disabled_color", disabled_text)
		_recolor_theme_item(thm, t, "icon_disabled_color", disabled_text)

	# 角色主按钮（选角页用）：禁用态玻璃淡底
	_recolor_theme_box(thm, "CharaSelectButton", "normal", af, Color(0.8, 0.8, 0.8, 1), Color(af.r, af.g, af.b, 0.30))
	_recolor_theme_box(thm, "CharaSelectButton", "hover", af.lightened(0.10 if light else 0.14), Color(0.8, 0.8, 0.8, 1), Color(af.r, af.g, af.b, 0.42))
	_recolor_theme_box(thm, "CharaSelectButton", "pressed", af.darkened(0.12), Color(0.8, 0.8, 0.8, 1), zero)
	_recolor_theme_box(thm, "CharaSelectButton", "focus", zero, Color(1, 1, 1, 0.75), zero)
	_recolor_theme_box(thm, "CharaSelectButton", "disabled",
		Color(0.05, 0.06, 0.1, 0.10) if light else Color(1, 1, 1, 0.08),
		Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.14), zero)
	_recolor_theme_item(thm, "CharaSelectButton", "font_disabled_color", gd)
	_recolor_theme_item(thm, "CharaSelectButton", "icon_disabled_color", gd)

	# 选角页标题与角色列表文字
	_recolor_theme_box(thm, "CharaViewTitleLabel", "normal",
		Color(1, 1, 1, 0.56) if light else Color(0.031, 0.035, 0.051, 0.52),
		Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_item(thm, "CharaViewTitleLabel", "font_color", GlassStyle.display_text_color())
	_recolor_theme_box(thm, "CharaListNameLabel", "normal",
		Color(1, 1, 1, 0.60) if light else Color(0.031, 0.035, 0.051, 0.58),
		Color(at.r, at.g, at.b, 0.45 if light else 0.55),
		Color(0, 0, 0, 0.16 if light else 0.35))
	_recolor_theme_item(thm, "CharaListNameLabel", "font_color", GlassStyle.display_text_color() if light else gp)
	_recolor_theme_item(thm, "CharaListInfoLabel", "font_color",
		Color(0.12, 0.13, 0.16, 0.72) if light else Color(1, 1, 1, 0.74))

	var ghost_border := Color(0.05, 0.06, 0.1, 0.24) if light else Color(1, 1, 1, 0.20)
	_recolor_theme_box(thm, "GlassButtonGhost", "normal", Color(1, 1, 1, 0.42 if light else 0.07), ghost_border, zero)
	_recolor_theme_box(thm, "GlassButtonGhost", "hover", Color(1, 1, 1, 0.60 if light else 0.12), af, zero)
	_recolor_theme_box(thm, "GlassButtonGhost", "pressed", Color(1, 1, 1, 0.34 if light else 0.05), af.darkened(0.15), zero)
	_recolor_theme_box(thm, "GlassButtonGhost", "focus", zero, af, zero)
	_recolor_theme_item(thm, "GlassButtonGhost", "font_color", gp)
	_recolor_theme_item(thm, "GlassButtonGhost", "font_hover_color", af)
	_recolor_theme_item(thm, "GlassButtonGhost", "icon_normal_color", gp)
	_recolor_theme_item(thm, "GlassButtonGhost", "icon_hover_color", af)
	_recolor_theme_item(thm, "GlassButtonGhost", "icon_pressed_color", af)
	_recolor_theme_item(thm, "GlassButtonGhost", "icon_focus_color", gp)

	# 文字角色变体
	_recolor_theme_item(thm, "GlassLabel", "font_color", gp)
	_recolor_theme_item(thm, "GlassLabelSecondary", "font_color", gs)
	_recolor_theme_item(thm, "GlassLabelDim", "font_color", gd)
	_recolor_theme_item(thm, "GlassLabelAccent", "font_color", at)
	_recolor_theme_item(thm, "GlassLabelDisplay", "font_color", GlassStyle.display_text_color())

	# 设置页导航 / 更新按钮与关于页标签页
	for t in ["GlassNavButton", "GlassUpdateButton"]:
		for st in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			var nav_state: String = "pressed" if st == "hover_pressed" else st
			var nav_cols := _glass_nav_colors(nav_state, light, af, shadow_glass)
			_recolor_theme_box(thm, t, st, nav_cols[0], nav_cols[1], nav_cols[2])
		_recolor_theme_item(thm, t, "font_color", gp)
		_recolor_theme_item(thm, t, "font_hover_color", gp)
		_recolor_theme_item(thm, t, "font_pressed_color", at)
		_recolor_theme_item(thm, t, "font_hover_pressed_color", at)
		_recolor_theme_item(thm, t, "font_focus_color", gp)
	_recolor_theme_item(thm, "GlassUpdateButton", "font_disabled_color", gd)

	var tab_states := {
		"panel": "normal", "tab_selected": "pressed", "tab_unselected": "normal",
		"tab_hovered": "hover", "tab_focus": "focus", "tab_disabled": "disabled",
	}
	for st in tab_states:
		var tab_cols := _glass_nav_colors(tab_states[st], light, af, shadow_glass)
		_recolor_theme_box(thm, "AboutTabContainer", st, tab_cols[0], tab_cols[1], tab_cols[2])
	_recolor_theme_item(thm, "AboutTabContainer", "font_selected_color", at)
	_recolor_theme_item(thm, "AboutTabContainer", "font_unselected_color", gs)
	_recolor_theme_item(thm, "AboutTabContainer", "font_hovered_color", gp)

	# 关于页 / 设置列表玻璃面板
	var panel_glass_bg := Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.52)
	var panel_glass_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	var panel_glass_shadow := Color(0, 0, 0, 0.16 if light else 0.35)
	for t in ["PanelGlassList", "PanelAbout"]:
		_recolor_theme_box(thm, t, "panel", panel_glass_bg, panel_glass_border, panel_glass_shadow)

	# 设置项输入控件
	for st in ["normal", "hover", "pressed", "focus", "disabled"]:
		var opt_cols := _glass_input_box_colors(st, light, af)
		_recolor_theme_box(thm, "GlassOption", st, opt_cols[0], opt_cols[1], zero)
	for key in ["font_color", "font_hover_color", "font_focus_color"]:
		_recolor_theme_item(thm, "GlassOption", key, gp)
	_recolor_theme_item(thm, "GlassOption", "font_pressed_color", at)
	_recolor_theme_item(thm, "GlassOption", "font_hover_pressed_color", at)
	_recolor_theme_item(thm, "GlassOption", "font_disabled_color", gd)

	for t in ["GlassLineEdit", "CommentInputEdit"]:
		for st in ["normal", "focus", "read_only"]:
			var le_cols := _glass_input_box_colors(st, light, af)
			_recolor_theme_box(thm, t, st, le_cols[0], le_cols[1], zero)
		_recolor_theme_item(thm, t, "font_color", gp)
		_recolor_theme_item(thm, t, "font_placeholder_color", gd)
		_recolor_theme_item(thm, t, "font_uneditable_color", gd)
		_recolor_theme_item(thm, t, "caret_color", af)
		_recolor_theme_item(thm, t, "selection_color", Color(af.r, af.g, af.b, 0.30))
		_recolor_theme_item(thm, t, "font_selected_color", gp)

	var picker_rest := Color(0.05, 0.06, 0.1, 0.30) if light else Color(1, 1, 1, 0.28)
	_recolor_theme_box(thm, "GlassColorPicker", "normal", zero, picker_rest, zero)
	_recolor_theme_box(thm, "GlassColorPicker", "hover", zero, af, zero)
	_recolor_theme_box(thm, "GlassColorPicker", "pressed", zero, af, zero)
	var picker_focus := _glass_input_box_colors("focus", light, af)
	_recolor_theme_box(thm, "GlassColorPicker", "focus", picker_focus[0], picker_focus[1], zero)
	_recolor_theme_box(thm, "GlassColorPicker", "disabled", zero, Color(0.5, 0.5, 0.55, 0.16), zero)

	for st in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
		var vb_state: String = "pressed" if st == "hover_pressed" else st
		var vb_cols := _glass_input_box_colors(vb_state, light, af)
		_recolor_theme_box(thm, "GlassValueButton", st, vb_cols[0], vb_cols[1], zero)
	_recolor_theme_item(thm, "GlassValueButton", "font_color", at)
	for key in ["font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		_recolor_theme_item(thm, "GlassValueButton", key, gp)
	_recolor_theme_item(thm, "GlassValueButton", "font_focus_color", at)
	_recolor_theme_item(thm, "GlassValueButton", "font_disabled_color", gd)

	for st in ["normal", "hover", "pressed", "focus", "disabled"]:
		var yo_cols := _glass_input_box_colors(st, light, af)
		_recolor_theme_box(thm, "GlassYearOption", st, yo_cols[0], yo_cols[1], zero)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
		_recolor_theme_item(thm, "GlassYearOption", key, gp)
	_recolor_theme_item(thm, "GlassYearOption", "font_disabled_color", gd)

	# 资源管理页：搜索框 / 标签按钮 / 扁平操作按钮 / 移除按钮
	for st in ["normal", "focus", "read_only"]:
		var rs_state: String = "disabled" if st == "read_only" else st
		var rs_cols := _glass_input_box_colors(rs_state, light, af)
		_recolor_theme_box(thm, "ResourceSearchEdit", st, rs_cols[0], rs_cols[1], zero)
	_recolor_theme_item(thm, "ResourceSearchEdit", "font_color", gp)
	_recolor_theme_item(thm, "ResourceSearchEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "ResourceSearchEdit", "font_selected_color", gp)
	_recolor_theme_item(thm, "ResourceSearchEdit", "caret_color", af)
	_recolor_theme_item(thm, "ResourceSearchEdit", "selection_color", Color(af.r, af.g, af.b, 0.30))

	_recolor_theme_box(thm, "ResourceTabButton", "normal", Color(1, 1, 1, 0.35 if light else 0.05), Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18), zero)
	var rt_hover := _glass_input_box_colors("hover", light, af)
	_recolor_theme_box(thm, "ResourceTabButton", "hover", rt_hover[0], rt_hover[1], zero)
	_recolor_theme_box(thm, "ResourceTabButton", "pressed", Color(af.r, af.g, af.b, 0.20 if light else 0.26), Color(af.r, af.g, af.b, 0.85), zero)
	_recolor_theme_box(thm, "ResourceTabButton", "hover_pressed", Color(af.r, af.g, af.b, 0.20 if light else 0.26), Color(af.r, af.g, af.b, 0.85), zero)
	var rt_focus := _glass_input_box_colors("focus", light, af)
	_recolor_theme_box(thm, "ResourceTabButton", "focus", rt_focus[0], rt_focus[1], zero)
	var rt_disabled := _glass_input_box_colors("disabled", light, af)
	_recolor_theme_box(thm, "ResourceTabButton", "disabled", rt_disabled[0], rt_disabled[1], zero)
	for key in ["font_color", "font_hover_color", "font_focus_color", "icon_normal_color", "icon_hover_color", "icon_focus_color"]:
		_recolor_theme_item(thm, "ResourceTabButton", key, gp)
	for key in ["font_pressed_color", "font_hover_pressed_color", "icon_pressed_color", "icon_hover_pressed_color"]:
		_recolor_theme_item(thm, "ResourceTabButton", key, at)

	for spec in [["ResourceFlatButton", af, at, false], ["ResourceDestructiveButton", afp, atp, true]]:
		var t: String = spec[0]
		var base: Color = spec[1]
		var base_text: Color = spec[2]
		var destructive: bool = spec[3]
		_recolor_theme_box(thm, t, "normal", Color(1, 1, 1, 0.38 if light else 0.06), Color(base.r, base.g, base.b, 0.42), zero)
		_recolor_theme_box(thm, t, "hover", Color(base.r, base.g, base.b, 0.16 if light else 0.20), Color(base.r, base.g, base.b, 0.65), zero)
		_recolor_theme_box(thm, t, "pressed", Color(base.r, base.g, base.b, 0.26 if light else 0.32), Color(base.r, base.g, base.b, 0.85), zero)
		_recolor_theme_box(thm, t, "hover_pressed", Color(base.r, base.g, base.b, 0.26 if light else 0.32), Color(base.r, base.g, base.b, 0.85), zero)
		_recolor_theme_box(thm, t, "focus", rt_focus[0], Color(base.r, base.g, base.b, 0.95), zero)
		_recolor_theme_box(thm, t, "disabled", rt_disabled[0], rt_disabled[1], zero)
		var idle := base_text if destructive else gp
		for key in ["font_color", "font_hover_color", "font_focus_color"]:
			_recolor_theme_item(thm, t, key, idle)
		_recolor_theme_item(thm, t, "font_pressed_color", base_text)
		_recolor_theme_item(thm, t, "font_hover_pressed_color", base_text)
		_recolor_theme_item(thm, t, "font_disabled_color", gd)

	_recolor_theme_box(thm, "GlassRemoveButton", "normal", zero, zero, zero)
	_recolor_theme_box(thm, "GlassRemoveButton", "hover", Color(afp.r, afp.g, afp.b, 0.18), Color(afp.r, afp.g, afp.b, 0.55), zero)
	_recolor_theme_box(thm, "GlassRemoveButton", "pressed", Color(afp.r, afp.g, afp.b, 0.28), Color(afp.r, afp.g, afp.b, 0.55), zero)
	_recolor_theme_item(thm, "GlassRemoveButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "GlassRemoveButton", "icon_hover_color", atp)
	_recolor_theme_item(thm, "GlassRemoveButton", "icon_pressed_color", atp)

	# 音乐播放器页变体
	_recolor_theme_box(thm, "MPVBottomBar", "panel", Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.46), border_card, Color(0, 0, 0, 0.14 if light else 0.32))
	_recolor_theme_box(thm, "MPVLibraryCard", "panel", Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.34), border_card, shadow_card)
	_recolor_theme_box(thm, "MPVPanel", "panel", Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48), border_card, shadow_card)

	var panel_btn_bg := Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30)
	var panel_hover_bg := Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.42)
	_recolor_theme_box(thm, "MPVCardActionButton", "normal", panel_btn_bg, border_card, zero)
	_recolor_theme_box(thm, "MPVCardActionButton", "disabled", panel_btn_bg, border_card, zero)
	_recolor_theme_box(thm, "MPVCardActionButton", "hover", panel_hover_bg, Color(af.r, af.g, af.b, 0.80), zero)
	_recolor_theme_box(thm, "MPVCardActionButton", "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.80), zero)
	_recolor_theme_box(thm, "MPVCardActionButton", "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.80), zero)
	_recolor_theme_box(thm, "MPVCardActionButton", "focus", zero, af, zero)
	for key in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color"]:
		_recolor_theme_item(thm, "MPVCardActionButton", key, at)
	_recolor_theme_item(thm, "MPVCardActionButton", "icon_disabled_color", gd)

	_recolor_theme_box(thm, "MPVGlassButton", "normal", Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.32), border_card, zero)
	_recolor_theme_box(thm, "MPVGlassButton", "hover", panel_hover_bg, Color(af.r, af.g, af.b, 0.78), zero)
	_recolor_theme_box(thm, "MPVGlassButton", "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.78), zero)
	_recolor_theme_box(thm, "MPVGlassButton", "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.78), zero)
	_recolor_theme_box(thm, "MPVGlassButton", "focus", zero, af, zero)
	for key in ["font_color", "font_hover_color", "font_focus_color"]:
		_recolor_theme_item(thm, "MPVGlassButton", key, gp)
	_recolor_theme_item(thm, "MPVGlassButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "MPVGlassButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "MPVGlassButton", "icon_hover_color", gp)
	_recolor_theme_item(thm, "MPVGlassButton", "icon_pressed_color", at)
	_recolor_theme_item(thm, "MPVGlassButton", "icon_focus_color", gp)

	for t in ["MPVPanelButton", "MPVPanelOptionButton"]:
		_recolor_theme_box(thm, t, "normal", panel_btn_bg, border_card, zero)
		_recolor_theme_box(thm, t, "disabled", panel_btn_bg, border_card, zero)
		_recolor_theme_box(thm, t, "hover", panel_hover_bg, Color(af.r, af.g, af.b, 0.78), zero)
		_recolor_theme_box(thm, t, "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.78), zero)
		_recolor_theme_box(thm, t, "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.78), zero)
		_recolor_theme_box(thm, t, "focus", zero, af, zero)
		for key in ["font_color", "font_hover_color", "font_focus_color"]:
			_recolor_theme_item(thm, t, key, gp)
	_recolor_theme_item(thm, "MPVPanelButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "MPVPanelOptionButton", "font_pressed_color", at)

	_recolor_theme_box(thm, "MPVPlaylistRowButton", "normal", Color(1, 1, 1, 0.30) if light else Color(0.031, 0.035, 0.051, 0.26), border_soft_glass, zero)
	_recolor_theme_box(thm, "MPVPlaylistRowButton", "hover", Color(1, 1, 1, 0.46) if light else Color(0.031, 0.035, 0.051, 0.38), Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVPlaylistRowButton", "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVPlaylistRowButton", "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVPlaylistRowButton", "focus", zero, af, zero)

	_recolor_theme_box(thm, "MPVRowButton", "normal", Color(1, 1, 1, 0.28) if light else Color(0.031, 0.035, 0.051, 0.24), border_soft_glass, zero)
	_recolor_theme_box(thm, "MPVRowButton", "hover", Color(1, 1, 1, 0.45) if light else Color(0.031, 0.035, 0.051, 0.36), Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVRowButton", "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVRowButton", "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "MPVRowButton", "focus", zero, af, zero)
	_recolor_theme_item(thm, "MPVRowButton", "font_color", gs)
	_recolor_theme_item(thm, "MPVRowButton", "font_hover_color", gp)
	_recolor_theme_item(thm, "MPVRowButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "MPVRowButton", "font_focus_color", gp)

	var search_bg := Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.36)
	var search_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	_recolor_theme_box(thm, "MPVSearchEdit", "normal", search_bg, search_border, zero)
	_recolor_theme_box(thm, "MPVSearchEdit", "read_only", search_bg, search_border, zero)
	_recolor_theme_box(thm, "MPVSearchEdit", "focus", search_bg, Color(af.r, af.g, af.b, 0.78), zero)
	_recolor_theme_item(thm, "MPVSearchEdit", "font_color", gp)
	_recolor_theme_item(thm, "MPVSearchEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "MPVSearchEdit", "caret_color", af)
	_recolor_theme_item(thm, "MPVSearchEdit", "selection_color", Color(af.r, af.g, af.b, 0.35))

	# 排行榜行 / 个人资料历史筛选按钮
	var rk_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	var rk_shadow := Color(0, 0, 0, 0.14)
	var rk_normal_bg := Color(1, 1, 1, 0.48) if light else Color(0.031, 0.035, 0.051, 0.44)
	var rk_hover_bg := Color(1, 1, 1, 0.66) if light else Color(0.031, 0.035, 0.051, 0.56)
	var rk_pressed_bg := Color(af.r, af.g, af.b, 0.16 if light else 0.20)
	_recolor_theme_box(thm, "RankRow", "normal", rk_normal_bg, rk_border, rk_shadow)
	_recolor_theme_box(thm, "RankRow", "disabled", rk_normal_bg, rk_border, rk_shadow)
	_recolor_theme_box(thm, "RankRow", "hover", rk_hover_bg, Color(af.r, af.g, af.b, 0.65), rk_shadow)
	_recolor_theme_box(thm, "RankRow", "pressed", rk_pressed_bg, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRow", "hover_pressed", rk_pressed_bg, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRow", "focus", zero, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "normal", Color(af.r, af.g, af.b, 0.14 if light else 0.16), Color(af.r, af.g, af.b, 0.60), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "hover", Color(af.r, af.g, af.b, 0.20 if light else 0.24), Color(af.r, af.g, af.b, 0.90), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "pressed", rk_pressed_bg, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "hover_pressed", rk_pressed_bg, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "focus", zero, Color(af.r, af.g, af.b, 0.85), rk_shadow)
	_recolor_theme_box(thm, "RankRowSelf", "disabled", rk_normal_bg, rk_border, rk_shadow)

	_recolor_theme_box(thm, "ProfileHistoryButton", "normal", Color(1, 1, 1, 0.28) if light else Color(1, 1, 1, 0.05), Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.14), zero)
	_recolor_theme_box(thm, "ProfileHistoryButton", "hover", Color(af.r, af.g, af.b, 0.10), Color(af.r, af.g, af.b, 0.45), zero)
	_recolor_theme_box(thm, "ProfileHistoryButton", "pressed", Color(af.r, af.g, af.b, 0.20), Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "ProfileHistoryButton", "hover_pressed", Color(af.r, af.g, af.b, 0.20), Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "ProfileHistoryButton", "focus", zero, Color(af.r, af.g, af.b, 0.80), zero)
	_recolor_theme_item(thm, "ProfileHistoryButton", "font_color", gs)
	_recolor_theme_item(thm, "ProfileHistoryButton", "font_hover_color", gp)
	var active_text := at if light else gp
	_recolor_theme_item(thm, "ProfileHistoryButton", "font_pressed_color", active_text)
	_recolor_theme_item(thm, "ProfileHistoryButton", "font_hover_pressed_color", active_text)
	_recolor_theme_item(thm, "ProfileHistoryButton", "font_focus_color", gp)

	# 商店 / 资源卡片与下载行、封面、徽标
	_recolor_theme_box(thm, "ButtonCardLarge", "normal", Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.34), border_card, shadow_card)
	_recolor_theme_box(thm, "ButtonCardLarge", "disabled", Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.34), border_card, shadow_card)
	_recolor_theme_box(thm, "ButtonCardLarge", "hover", Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.44), Color(af.r, af.g, af.b, 0.75), shadow_card)
	_recolor_theme_box(thm, "ButtonCardLarge", "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), shadow_card)
	_recolor_theme_box(thm, "ButtonCardLarge", "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), shadow_card)
	_recolor_theme_box(thm, "ButtonCardLarge", "focus", zero, af, zero)

	var cc_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	_recolor_theme_box(thm, "ButtonCardCompact", "normal", Color(1, 1, 1, 0.52) if light else Color(0.031, 0.035, 0.051, 0.48), cc_border, shadow_card)
	_recolor_theme_box(thm, "ButtonCardCompact", "hover", Color(1, 1, 1, 0.64) if light else Color(0.031, 0.035, 0.051, 0.56), Color(af.r, af.g, af.b, 0.55), shadow_card)
	_recolor_theme_box(thm, "ButtonCardCompact", "pressed", Color(af.r, af.g, af.b, 0.22 if light else 0.28), Color(af.r, af.g, af.b, 0.80), shadow_card)
	_recolor_theme_box(thm, "ButtonCardCompact", "hover_pressed", Color(af.r, af.g, af.b, 0.22 if light else 0.28), Color(af.r, af.g, af.b, 0.80), shadow_card)
	_recolor_theme_box(thm, "ButtonCardCompact", "focus", zero, Color(af.r, af.g, af.b, 0.90), zero)
	_recolor_theme_box(thm, "ButtonCardCompact", "disabled", Color(0.5, 0.5, 0.55, 0.10), Color(0.5, 0.5, 0.55, 0.16), zero)

	_recolor_theme_box(thm, "ButtonRowDownload", "normal", Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30), border_row, zero)
	_recolor_theme_box(thm, "ButtonRowDownload", "disabled", Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30), border_row, zero)
	_recolor_theme_box(thm, "ButtonRowDownload", "hover", Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.40), Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "ButtonRowDownload", "pressed", Color(af.r, af.g, af.b, 0.20 if light else 0.22), Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "ButtonRowDownload", "hover_pressed", Color(af.r, af.g, af.b, 0.20 if light else 0.22), Color(af.r, af.g, af.b, 0.75), zero)
	_recolor_theme_box(thm, "ButtonRowDownload", "focus", zero, af, zero)

	_recolor_theme_box(thm, "ButtonRowPending", "normal", zero, zero, zero)
	_recolor_theme_box(thm, "ButtonRowPending", "hover", Color(af.r, af.g, af.b, 0.14 if light else 0.18), Color(af.r, af.g, af.b, 0.45), zero)
	_recolor_theme_box(thm, "ButtonRowPending", "pressed", Color(af.r, af.g, af.b, 0.22 if light else 0.26), Color(af.r, af.g, af.b, 0.70), zero)
	_recolor_theme_box(thm, "ButtonRowPending", "focus", zero, Color(af.r, af.g, af.b, 0.85), zero)

	var cover_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	_recolor_theme_box(thm, "PanelCardCover", "panel", Color(1, 1, 1, 0.30) if light else Color(0.031, 0.035, 0.051, 0.42), cover_border, zero)
	_recolor_theme_box(thm, "PanelCardCoverCompact", "panel", Color(1, 1, 1, 0.30) if light else Color(0, 0, 0, 0.25), cover_border, zero)
	_recolor_theme_box(thm, "PanelCardSelected", "panel", zero, Color(af.r, af.g, af.b, 0.95), Color(af.r, af.g, af.b, 0.30))
	_recolor_theme_box(thm, "LabelCardBadge", "normal", Color(af.r, af.g, af.b, 0.18 if light else 0.22), Color(af.r, af.g, af.b, 0.55), zero)
	_recolor_theme_item(thm, "LabelCardBadge", "font_color", at)

	# 个人资料统计小格 / 底部导航 / 玩家面板输入框
	_recolor_theme_box(thm, "PanelStatTile", "panel",
		Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.07),
		Color(0.05, 0.06, 0.1, 0.12) if light else Color(1, 1, 1, 0.13), zero)
	_recolor_theme_box(thm, "ProfileNaviPanel", "panel",
		Color(1, 1, 1, 0.58) if light else Color(0.031, 0.035, 0.051, 0.58),
		Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.15),
		Color(0, 0, 0, 0.16 if light else 0.38))
	_recolor_theme_box(thm, "ProfileNavButton", "normal",
		Color(1, 1, 1, 0.22) if light else Color(1, 1, 1, 0.04), Color(0, 0, 0, 0), zero)
	_recolor_theme_box(thm, "ProfileNavButton", "hover",
		Color(af.r, af.g, af.b, 0.10 if light else 0.12), Color(af.r, af.g, af.b, 0.45), zero)
	_recolor_theme_box(thm, "ProfileNavButton", "pressed",
		Color(af.r, af.g, af.b, 0.18 if light else 0.22), Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "ProfileNavButton", "hover_pressed",
		Color(af.r, af.g, af.b, 0.18 if light else 0.22), Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "ProfileNavButton", "focus", zero, Color(af.r, af.g, af.b, 0.80), zero)
	_recolor_theme_item(thm, "ProfileNavButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "ProfileNavButton", "icon_hover_color", at)
	_recolor_theme_item(thm, "ProfileNavButton", "icon_pressed_color", at)
	_recolor_theme_item(thm, "ProfileNavButton", "icon_focus_color", at)
	var pl_normal := _glass_input_box_colors("normal", light, af)
	var pl_focus := _glass_input_box_colors("focus", light, af)
	_recolor_theme_box(thm, "PlayerLineEdit", "normal", pl_normal[0], pl_normal[1], zero)
	_recolor_theme_box(thm, "PlayerLineEdit", "read_only", pl_normal[0], pl_normal[1], zero)
	_recolor_theme_box(thm, "PlayerLineEdit", "focus", pl_focus[0], pl_focus[1], zero)
	_recolor_theme_item(thm, "PlayerLineEdit", "font_color", gp)
	_recolor_theme_item(thm, "PlayerLineEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "PlayerLineEdit", "caret_color", at)
	_recolor_theme_item(thm, "PlayerLineEdit", "selection_color", Color(af.r, af.g, af.b, 0.28))

	# 商店工具条 / 标签页 / 搜索框 / 分页框
	var store_btn_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var store_n_bg := Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.32)
	var store_h_bg := Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.42)
	for t in ["StoreGlassButton", "StoreTabButton"]:
		_recolor_theme_box(thm, t, "normal", store_n_bg, store_btn_border, zero)
		_recolor_theme_box(thm, t, "disabled", store_n_bg, store_btn_border, zero)
		_recolor_theme_box(thm, t, "hover", store_h_bg, Color(af.r, af.g, af.b, 0.75), zero)
		_recolor_theme_box(thm, t, "pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
		_recolor_theme_box(thm, t, "hover_pressed", btn_press_bg, Color(af.r, af.g, af.b, 0.75), zero)
		_recolor_theme_box(thm, t, "focus", zero, af, zero)
		_recolor_theme_item(thm, t, "icon_hover_color", gp)
		_recolor_theme_item(thm, t, "icon_pressed_color", at)
		_recolor_theme_item(thm, t, "icon_hover_pressed_color", at)
		_recolor_theme_item(thm, t, "icon_focus_color", gp)
		_recolor_theme_item(thm, t, "icon_disabled_color", gd)
	_recolor_theme_item(thm, "StoreGlassButton", "font_color", gp)
	_recolor_theme_item(thm, "StoreGlassButton", "font_hover_color", gp)
	_recolor_theme_item(thm, "StoreGlassButton", "font_focus_color", gp)
	_recolor_theme_item(thm, "StoreGlassButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "StoreGlassButton", "font_hover_pressed_color", at)
	_recolor_theme_item(thm, "StoreGlassButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "StoreTabButton", "font_color", gs)
	_recolor_theme_item(thm, "StoreTabButton", "font_hover_color", gp)
	_recolor_theme_item(thm, "StoreTabButton", "font_focus_color", gp)
	_recolor_theme_item(thm, "StoreTabButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "StoreTabButton", "font_hover_pressed_color", at)
	_recolor_theme_item(thm, "StoreTabButton", "icon_normal_color", gs)

	var store_search_bg := Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.36)
	var store_search_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	for t in ["StoreSearchEdit", "StorePagerEdit"]:
		_recolor_theme_box(thm, t, "normal", store_search_bg, store_search_border, zero)
		_recolor_theme_box(thm, t, "read_only", store_search_bg, store_search_border, zero)
		_recolor_theme_box(thm, t, "focus", store_search_bg, Color(af.r, af.g, af.b, 0.75), zero)
		_recolor_theme_item(thm, t, "font_color", gp)
		_recolor_theme_item(thm, t, "caret_color", af)
		_recolor_theme_item(thm, t, "selection_color", Color(af.r, af.g, af.b, 0.35))
	_recolor_theme_item(thm, "StoreSearchEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "StorePagerEdit", "font_uneditable_color", gs)

	# 商店卡片下载按钮（StoreSongCard / StoreCategoryCard）
	var store_dl_keys := {"Idle": "violet", "Busy": "violet", "Done": "cyan", "Error": "pink"}
	for prefix in ["StoreDownloadButton", "StoreCategoryDownloadButton"]:
		for st in store_dl_keys:
			var dl_key: String = store_dl_keys[st]
			var dl_acc := GlassStyle.accent_fill(dl_key)
			var dl_acc_text := GlassStyle.accent_text(dl_key)
			var dl_type: String = prefix + st
			var dl_border := Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.62)
			var dl_border_hi := Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.90)
			_recolor_theme_box(thm, dl_type, "normal",
				Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.22 if light else 0.20), dl_border, zero)
			_recolor_theme_box(thm, dl_type, "hover",
				Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.34 if light else 0.32), dl_border_hi, zero)
			_recolor_theme_box(thm, dl_type, "pressed",
				Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.44), dl_border_hi, zero)
			_recolor_theme_box(thm, dl_type, "hover_pressed",
				Color(dl_acc.r, dl_acc.g, dl_acc.b, 0.44), dl_border_hi, zero)
			_recolor_theme_box(thm, dl_type, "focus", zero, dl_acc, zero)
			for ckey in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color"]:
				_recolor_theme_item(thm, dl_type, ckey, dl_acc_text)
			_recolor_theme_item(thm, dl_type, "icon_disabled_color", gd)

	# 列表行边框 / 列表标签 / 评论头像
	var asrc := GlassStyle.accent_source("violet")
	var row_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var row_fill := Color(1, 1, 1, 0.16) if light else Color(1, 1, 1, 0.05)
	var row_fill_hi := Color(asrc.r, asrc.g, asrc.b, 0.16 if light else 0.10)
	var row_shadow := Color(0, 0, 0, 0.14 if light else 0.28)
	var row_shadow_hover := Color(asrc.r, asrc.g, asrc.b, 0.25)
	var row_shadow_press := Color(asrc.r, asrc.g, asrc.b, 0.38)
	for t in ["AlbumRow", "SongRow", "SortedMidiRow"]:
		_recolor_theme_box(thm, t, "normal", row_fill, row_border, row_shadow)
		_recolor_theme_box(thm, t, "hover", row_fill_hi, Color(asrc.r, asrc.g, asrc.b, 0.72), row_shadow_hover)
		_recolor_theme_box(thm, t, "pressed", row_fill_hi, asrc, row_shadow_press)
		_recolor_theme_box(thm, t, "hover_pressed", row_fill_hi, asrc, row_shadow_press)
		_recolor_theme_box(thm, t, "focus", zero, asrc, zero)
	_recolor_theme_box(thm, "AlbumRow", "pressed", row_fill, asrc, row_shadow_press)
	_recolor_theme_box(thm, "AlbumRow", "hover_pressed", row_fill, asrc, row_shadow_press)
	_recolor_theme_box(thm, "AlbumAbbr", "normal",
		Color(0.04, 0.04, 0.08, 0.60) if light else Color(0.02, 0.02, 0.03, 0.52),
		Color(1, 1, 1, 0.26), Color(0, 0, 0, 0.25))
	_recolor_theme_box(thm, "SortedMidiDataBadge", "normal",
		Color(0.04, 0.04, 0.08, 0.38) if light else Color(0.02, 0.02, 0.03, 0.30),
		Color(1, 1, 1, 0.18), Color(0, 0, 0, 0.24))
	_recolor_theme_box(thm, "SortedMidiStatusBadge", "normal",
		Color(asrc.r, asrc.g, asrc.b, 0.22 if light else 0.18),
		Color(asrc.r, asrc.g, asrc.b, 0.72), zero)
	_recolor_theme_item(thm, "SortedMidiStatusBadge", "font_color", asrc.lightened(0.18))

	var midi_border := Color(af.r, af.g, af.b, 0.85)
	_recolor_theme_box(thm, "MidiRow", "normal", zero, Color(1, 1, 1, 0.18), zero)
	_recolor_theme_box(thm, "MidiRow", "hover", zero, Color(af.r, af.g, af.b, 0.60), zero)
	_recolor_theme_box(thm, "MidiRow", "pressed", Color(af.r, af.g, af.b, 0.12), midi_border, zero)
	_recolor_theme_box(thm, "MidiRow", "hover_pressed", Color(af.r, af.g, af.b, 0.12), midi_border, zero)
	_recolor_theme_box(thm, "MidiRow", "focus", zero, midi_border, zero)

	var score_shadow := Color(0, 0, 0, 0.14)
	_recolor_theme_box(thm, "ScoreRow", "normal",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.46),
		Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16), score_shadow)
	_recolor_theme_box(thm, "ScoreRow", "hover",
		Color(1, 1, 1, 0.68) if light else Color(0.031, 0.035, 0.051, 0.56),
		Color(af.r, af.g, af.b, 0.65), score_shadow)
	_recolor_theme_box(thm, "ScoreRow", "pressed",
		Color(af.r, af.g, af.b, 0.16 if light else 0.20), midi_border, score_shadow)
	_recolor_theme_box(thm, "ScoreRow", "hover_pressed",
		Color(af.r, af.g, af.b, 0.16 if light else 0.20), midi_border, score_shadow)
	_recolor_theme_box(thm, "ScoreRow", "focus", zero, midi_border, score_shadow)

	_recolor_theme_box(thm, "CommentAvatar", "panel", zero, Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "CommentCard", "panel",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.44),
		border_card,
		Color(0, 0, 0, 0.14 if light else 0.32))
	_recolor_theme_item(thm, "CommentLikeButton", "font_color", gs)
	_recolor_theme_item(thm, "CommentLikeButton", "font_hover_color", at)
	_recolor_theme_item(thm, "CommentLikeButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "CommentLikeButton", "font_disabled_color", gd)
	_recolor_theme_item(thm, "CommentLikeButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "CommentLikeButton", "icon_pressed_color", at)

	# 谱面详情选项面板、评论点赞/点踩与输入区
	_recolor_theme_box(thm, "OptionPanelGlass", "panel",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48),
		Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16),
		Color(0, 0, 0, 0.16 if light else 0.36))
	var opt_tab_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.14)
	_recolor_theme_box(thm, "OptionTabButton", "normal",
		Color(1, 1, 1, 0.12) if light else Color(1, 1, 1, 0.04), opt_tab_border, zero)
	_recolor_theme_box(thm, "OptionTabButton", "hover",
		Color(1, 1, 1, 0.30) if light else Color(1, 1, 1, 0.09), opt_tab_border, zero)
	_recolor_theme_box(thm, "OptionTabButton", "pressed",
		Color(af.r, af.g, af.b, 0.20 if light else 0.24), Color(af.r, af.g, af.b, 0.55), zero)
	_recolor_theme_box(thm, "OptionTabButton", "hover_pressed",
		Color(af.r, af.g, af.b, 0.20 if light else 0.24), Color(af.r, af.g, af.b, 0.55), zero)
	_recolor_theme_box(thm, "OptionTabButton", "focus", zero, Color(af.r, af.g, af.b, 0.8), zero)
	_recolor_theme_item(thm, "OptionTabButton", "icon_normal_color", gs)
	_recolor_theme_item(thm, "OptionTabButton", "icon_hover_color", gp)
	_recolor_theme_item(thm, "OptionTabButton", "icon_pressed_color", at)
	_recolor_theme_item(thm, "OptionTabButton", "icon_hover_pressed_color", at)
	_recolor_theme_item(thm, "OptionTabButton", "icon_focus_color", at)
	var opt_sel_glass := Color(1, 1, 1, 0.45) if light else Color(0.031, 0.035, 0.051, 0.40)
	var opt_sel_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.18)
	var opt_sel_hover := Color(1, 1, 1, 0.65) if light else Color(1, 1, 1, 0.10)
	_recolor_theme_box(thm, "OptionSelectButton", "normal", opt_sel_glass, opt_sel_border, zero)
	_recolor_theme_box(thm, "OptionSelectButton", "hover", opt_sel_hover, Color(af.r, af.g, af.b, 0.55), zero)
	_recolor_theme_box(thm, "OptionSelectButton", "pressed",
		Color(af.r, af.g, af.b, 0.22 if light else 0.26), opt_sel_border, zero)
	_recolor_theme_box(thm, "OptionSelectButton", "disabled",
		Color(opt_sel_glass.r, opt_sel_glass.g, opt_sel_glass.b, opt_sel_glass.a * 0.7),
		Color(opt_sel_border.r, opt_sel_border.g, opt_sel_border.b, opt_sel_border.a * 0.6), zero)
	_recolor_theme_box(thm, "OptionSelectButton", "focus", zero, Color(af.r, af.g, af.b, 0.8), zero)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		_recolor_theme_item(thm, "OptionSelectButton", key, gp)
	_recolor_theme_item(thm, "OptionSelectButton", "font_disabled_color", Color(gp.r, gp.g, gp.b, 0.65))
	var comment_action_border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	_recolor_theme_box(thm, "CommentActionButton", "normal",
		Color(1, 1, 1, 0.30) if light else Color(1, 1, 1, 0.07), comment_action_border,
		Color(0, 0, 0, 0.12) if light else Color(0, 0, 0, 0.28))
	_recolor_theme_box(thm, "CommentActionButton", "hover",
		Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.11),
		Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "CommentActionButton", "pressed",
		Color(af.r, af.g, af.b, 0.25 if light else 0.30),
		Color(af.r, af.g, af.b, 0.8), zero)
	_recolor_theme_box(thm, "CommentActionButton", "disabled",
		Color(1, 1, 1, 0.18) if light else Color(1, 1, 1, 0.04),
		comment_action_border, zero)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
		_recolor_theme_item(thm, "CommentActionButton", key, gp)
	_recolor_theme_item(thm, "CommentActionButton", "font_focus_color", at)
	_recolor_theme_item(thm, "CommentActionButton", "font_disabled_color", gd)
	_recolor_theme_item(thm, "CommentActionButton", "icon_normal_color", gp)
	_recolor_theme_item(thm, "CommentActionButton", "icon_hover_color", at)
	_recolor_theme_item(thm, "CommentActionButton", "icon_pressed_color", at)

## 刷新日志面板 / 通知横幅 / 音轨页 / 乐器菜单等组件变体（MainTheme.tres 内定义）随主题与明暗变化的颜色
func _refresh_component_variants(thm: Theme) -> void:
	var light := _appearance == "light"
	var gp := GlassStyle.text_primary()
	var gs := GlassStyle.text_secondary()
	var gd := GlassStyle.text_dim()
	var af := GlassStyle.accent_fill("violet")
	var at := GlassStyle.accent_text("violet")
	var zero := Color(0, 0, 0, 0)
	var border_col := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)

	_recolor_theme_box(thm, "LogConsolePanel", "panel",
		Color(1, 1, 1, 0.86) if light else Color(0.031, 0.035, 0.051, 0.88), border_col,
		Color(0, 0, 0, 0.2 if light else 0.45))
	_recolor_theme_box(thm, "LogConsoleHeader", "panel",
		Color(0.05, 0.06, 0.1, 0.04) if light else Color(1, 1, 1, 0.04), zero, zero)
	_recolor_theme_box(thm, "LogConsoleBodyPanel", "panel",
		Color(1, 1, 1, 0.48) if light else Color(0.031, 0.035, 0.051, 0.46), border_col, zero)

	var p := get_color("primary")
	_recolor_theme_box(thm, "LogConsoleBadge", "normal", Color(p.r, p.g, p.b, 0.14),
		Color(p.r, p.g, p.b, 0.35), zero)
	_recolor_theme_item(thm, "LogConsoleBadge", "font_color",
		get_color("primary_dark") if light else get_color("primary_light"))
	_recolor_theme_box(thm, "LogConsoleKeyHint", "normal",
		Color(1, 1, 1, 0.42 if light else 0.08), border_col, zero)
	_recolor_theme_item(thm, "LogConsoleKeyHint", "font_color", get_color("text_dim"))

	var le_normal := _glass_input_box_colors("normal", light, af)
	var le_focus := _glass_input_box_colors("focus", light, af)
	_recolor_theme_box(thm, "LogConsoleSearchEdit", "normal", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "LogConsoleSearchEdit", "read_only", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "LogConsoleSearchEdit", "focus", le_focus[0], le_focus[1], zero)
	_recolor_theme_item(thm, "LogConsoleSearchEdit", "font_color", gp)
	_recolor_theme_item(thm, "LogConsoleSearchEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "LogConsoleSearchEdit", "caret_color", at)
	_recolor_theme_item(thm, "LogConsoleSearchEdit", "selection_color", Color(af.r, af.g, af.b, 0.28))

	var text_secondary := get_color("text_secondary")
	var filter_tones := {
		"LogFilterDebug": Color(text_secondary.r, text_secondary.g, text_secondary.b, 0.85),
		"LogFilterInfo": get_color("info"),
		"LogFilterWarning": get_color("warning"),
		"LogFilterError": get_color("danger"),
	}
	for t in filter_tones.keys():
		var tone: Color = filter_tones[t]
		var idle_bg := Color(tone.r, tone.g, tone.b, 0.0 if light else 0.05)
		var active_bg := Color(tone.r, tone.g, tone.b, 0.22 if light else 0.16)
		_recolor_theme_box(thm, t, "normal", idle_bg, Color(tone.r, tone.g, tone.b, 0.28), zero)
		_recolor_theme_box(thm, t, "hover", idle_bg, Color(tone.r, tone.g, tone.b, 0.28), zero)
		_recolor_theme_box(thm, t, "pressed", active_bg, Color(tone.r, tone.g, tone.b, 0.70), zero)
		_recolor_theme_box(thm, t, "hover_pressed", active_bg, Color(tone.r, tone.g, tone.b, 0.70), zero)
		for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			_recolor_theme_item(thm, t, key, tone)

	_recolor_theme_box(thm, "NotificationBannerPanel", "panel",
		Color(1, 1, 1, 0.82) if light else Color(0.031, 0.035, 0.051, 0.84), border_col,
		Color(0, 0, 0, 0.16 if light else 0.35))
	_recolor_theme_item(thm, "NotificationBannerButton", "font_color", gp)
	_recolor_theme_item(thm, "NotificationBannerButton", "font_hover_color", at)
	_recolor_theme_item(thm, "NotificationBannerButton", "font_pressed_color", at)
	_recolor_theme_item(thm, "NotificationBannerButton", "font_focus_color", gp)
	_recolor_theme_item(thm, "NotificationBannerButton", "icon_normal_color", af)
	_recolor_theme_item(thm, "NotificationBannerButton", "icon_hover_color", at)
	_recolor_theme_item(thm, "NotificationBannerButton", "icon_pressed_color", at)

	var pte_readonly := _glass_input_box_colors("read_only", light, af)
	_recolor_theme_box(thm, "PopupTextEdit", "normal", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "PopupTextEdit", "read_only", pte_readonly[0], pte_readonly[1], zero)
	_recolor_theme_box(thm, "PopupTextEdit", "focus", le_focus[0], le_focus[1], zero)
	_recolor_theme_item(thm, "PopupTextEdit", "font_color", gp)
	_recolor_theme_item(thm, "PopupTextEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "PopupTextEdit", "font_readonly_color", gd)
	_recolor_theme_item(thm, "PopupTextEdit", "caret_color", at)
	_recolor_theme_item(thm, "PopupTextEdit", "selection_color", Color(af.r, af.g, af.b, 0.28))

	_recolor_theme_box(thm, "ScoreDetailCard", "panel",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.52), border_col, zero)

	_recolor_theme_box(thm, "TrackGlassPanel", "panel",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48), border_col,
		Color(0, 0, 0, 0.16 if light else 0.38))
	_recolor_theme_box(thm, "TrackNoteFlowPanel", "panel",
		Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.30), border_col, zero)
	_recolor_theme_box(thm, "TrackNoteCounterPanel", "panel",
		Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.30), border_col,
		Color(0, 0, 0, 0.14 if light else 0.32))

	_recolor_theme_box(thm, "TrackExpandButton", "normal", zero, zero, zero)
	_recolor_theme_box(thm, "TrackExpandButton", "hover", zero, Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "TrackExpandButton", "hover_pressed", zero, Color(af.r, af.g, af.b, 0.65), zero)
	_recolor_theme_box(thm, "TrackExpandButton", "pressed", zero, zero, zero)
	var expand_pressed: StyleBoxFlat = _theme_box(thm, "TrackExpandButton", "pressed") as StyleBoxFlat
	if expand_pressed != null:
		expand_pressed.border_color = Color(af.r, af.g, af.b, 0.45)
	else:
		GLogger.error("主题缺少样式盒: TrackExpandButton/pressed", "ThemeManager")

	var danger := get_color("danger")
	var vocal_shadow := Color(0, 0, 0, 0.14 if light else 0.30)
	_recolor_theme_box(thm, "TrackVocalEnableButton", "normal",
		Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48), border_col, vocal_shadow)
	_recolor_theme_box(thm, "TrackVocalEnableButton", "hover",
		Color(1, 1, 1, 0.66) if light else Color(1, 1, 1, 0.10), Color(af.r, af.g, af.b, 0.55), vocal_shadow)
	_recolor_theme_box(thm, "TrackVocalEnableButton", "pressed",
		Color(danger.r, danger.g, danger.b, 0.92),
		Color(danger.r, danger.g, danger.b, 0.9).lightened(0.25), vocal_shadow)
	_recolor_theme_box(thm, "TrackVocalEnableButton", "hover_pressed",
		Color(danger.r, danger.g, danger.b, 0.96).lightened(0.12),
		Color(danger.r, danger.g, danger.b, 0.9).lightened(0.35), vocal_shadow)
	_recolor_theme_item(thm, "TrackVocalEnableButton", "font_color", gp)
	_recolor_theme_item(thm, "TrackVocalEnableButton", "font_hover_color", gp)
	_recolor_theme_item(thm, "TrackVocalEnableButton", "font_focus_color", gp)
	_recolor_theme_item(thm, "TrackVocalEnableButton", "font_pressed_color", Color.WHITE)
	_recolor_theme_item(thm, "TrackVocalEnableButton", "font_hover_pressed_color", Color.WHITE)

	_recolor_theme_box(thm, "TrackLatencyEdit", "normal",
		Color(1, 1, 1, 0.45) if light else Color(1, 1, 1, 0.07), border_col, zero)
	_recolor_theme_box(thm, "TrackLatencyEdit", "focus",
		Color(1, 1, 1, 0.45) if light else Color(1, 1, 1, 0.07), Color(af.r, af.g, af.b, 0.8), zero)
	_recolor_theme_item(thm, "TrackLatencyEdit", "font_color", gp)
	_recolor_theme_item(thm, "TrackLatencyEdit", "caret_color", at)

	_recolor_theme_box(thm, "TrackSlider", "slider",
		Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12), zero, zero)
	_recolor_theme_box(thm, "TrackSlider", "grabber_area", af, zero, zero)
	_recolor_theme_box(thm, "TrackSlider", "grabber_area_highlight", af.lightened(0.12), zero, zero)

	_recolor_theme_box(thm, "InstrumentMenu", "panel",
		Color(1, 1, 1, 0.92) if light else Color(0.055, 0.060, 0.085, 0.96),
		Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16),
		Color(0, 0, 0, 0.18 if light else 0.42))
	_recolor_theme_box(thm, "InstrumentMenu", "hover",
		Color(af.r, af.g, af.b, 0.20 if light else 0.26), zero, zero)
	_recolor_theme_item(thm, "InstrumentMenu", "font_color", gp)
	_recolor_theme_item(thm, "InstrumentMenu", "font_hover_color", gp)
	_recolor_theme_item(thm, "InstrumentMenu", "font_disabled_color", gd)
	_recolor_theme_item(thm, "InstrumentMenu", "font_accelerator_color", gs)

## 刷新弹窗主题中新增的 Popup* 变体颜色
func _refresh_popup_variants(thm: Theme) -> void:
	var light := _appearance == "light"
	var gp := GlassStyle.text_primary()
	var gd := GlassStyle.text_dim()
	var af := GlassStyle.accent_fill("violet")
	var at := GlassStyle.accent_text("violet")
	var zero := Color(0, 0, 0, 0)
	_recolor_theme_box(thm, "PopupWindowBG", "panel", Color(1, 1, 1, 0.80) if light else Color(0.031, 0.035, 0.051, 0.86), Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16), Color(0, 0, 0, 0.22 if light else 0.45))
	_recolor_theme_box(thm, "PopupAccentBar", "panel", af, zero, zero)
	_recolor_theme_box(thm, "PopupHeaderLine", "panel", Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12), zero, zero)

	var ghost_border := Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.15)
	for t in ["PopupButtonGhost", "PopupButtonToggle"]:
		_recolor_theme_box(thm, t, "normal", Color(1, 1, 1, 0.34) if light else Color(1, 1, 1, 0.06), ghost_border, zero)
		_recolor_theme_box(thm, t, "hover", Color(1, 1, 1, 0.56) if light else Color(1, 1, 1, 0.11), af, zero)
		_recolor_theme_box(thm, t, "pressed", Color(af.r, af.g, af.b, 0.20 if light else 0.24), af, zero)
		_recolor_theme_box(thm, t, "focus", zero, af, zero)
	_recolor_theme_box(thm, "PopupButtonToggle", "hover_pressed", Color(af.r, af.g, af.b, 0.26 if light else 0.30), af, zero)
	_recolor_theme_item(thm, "PopupButtonGhost", "font_color", gp)
	_recolor_theme_item(thm, "PopupButtonGhost", "font_hover_color", af)
	_recolor_theme_item(thm, "PopupButtonGhost", "font_focus_color", gp)
	_recolor_theme_item(thm, "PopupButtonGhost", "font_pressed_color", af)
	_recolor_theme_item(thm, "PopupButtonGhost", "icon_normal_color", gp)
	_recolor_theme_item(thm, "PopupButtonGhost", "icon_hover_color", af)
	_recolor_theme_item(thm, "PopupButtonGhost", "icon_pressed_color", af)
	_recolor_theme_item(thm, "PopupButtonGhost", "icon_focus_color", gp)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
		_recolor_theme_item(thm, "PopupButtonToggle", key, gp)
	_recolor_theme_item(thm, "PopupButtonToggle", "icon_normal_color", gp)
	_recolor_theme_item(thm, "PopupButtonToggle", "icon_hover_color", af)
	_recolor_theme_item(thm, "PopupButtonToggle", "icon_pressed_color", gp)
	_recolor_theme_item(thm, "PopupButtonToggle", "icon_focus_color", gp)

	var le_normal := _glass_input_box_colors("normal", light, af)
	var le_focus := _glass_input_box_colors("focus", light, af)
	_recolor_theme_box(thm, "PopupLineEdit", "normal", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "PopupLineEdit", "read_only", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "PopupLineEdit", "focus", le_focus[0], le_focus[1], zero)
	_recolor_theme_item(thm, "PopupLineEdit", "font_color", gp)
	_recolor_theme_item(thm, "PopupLineEdit", "font_uneditable_color", Color(gp.r, gp.g, gp.b, 0.55))
	_recolor_theme_item(thm, "PopupLineEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "PopupLineEdit", "caret_color", at)
	_recolor_theme_item(thm, "PopupLineEdit", "selection_color", Color(af.r, af.g, af.b, 0.28))

	var pte_readonly := _glass_input_box_colors("read_only", light, af)
	_recolor_theme_box(thm, "PopupTextEdit", "normal", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "PopupTextEdit", "read_only", pte_readonly[0], pte_readonly[1], zero)
	_recolor_theme_box(thm, "PopupTextEdit", "focus", le_focus[0], le_focus[1], zero)
	_recolor_theme_item(thm, "PopupTextEdit", "font_color", gp)
	_recolor_theme_item(thm, "PopupTextEdit", "font_placeholder_color", gd)
	_recolor_theme_item(thm, "PopupTextEdit", "font_readonly_color", gd)
	_recolor_theme_item(thm, "PopupTextEdit", "caret_color", at)
	_recolor_theme_item(thm, "PopupTextEdit", "selection_color", Color(af.r, af.g, af.b, 0.28))

	_recolor_theme_box(thm, "PopupOptionButton", "normal", le_normal[0], le_normal[1], zero)
	_recolor_theme_box(thm, "PopupOptionButton", "hover", Color(1, 1, 1, 0.56) if light else Color(1, 1, 1, 0.11), af, zero)
	_recolor_theme_box(thm, "PopupOptionButton", "pressed", Color(af.r, af.g, af.b, 0.18 if light else 0.22), af, zero)
	_recolor_theme_box(thm, "PopupOptionButton", "focus", le_focus[0], le_focus[1], zero)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
		_recolor_theme_item(thm, "PopupOptionButton", key, gp)
	_recolor_theme_item(thm, "PopupOptionButton", "font_disabled_color", gd)

	var picker_border := Color(0.05, 0.06, 0.1, 0.30) if light else Color(1, 1, 1, 0.28)
	_recolor_theme_box(thm, "PopupColorPicker", "normal", zero, picker_border, zero)
	_recolor_theme_box(thm, "PopupColorPicker", "disabled", zero, picker_border, zero)
	_recolor_theme_box(thm, "PopupColorPicker", "hover", zero, af, zero)
	_recolor_theme_box(thm, "PopupColorPicker", "pressed", zero, af, zero)
	_recolor_theme_box(thm, "PopupColorPicker", "focus", le_focus[0], le_focus[1], zero)

func _refresh_theme_colors_impl(thm: Theme) -> void:
	var p := get_color("primary")
	var pl := get_color("primary_light")
	var surface := get_color("surface")
	var surface_low := get_color("surface_low")
	var surface_high := get_color("surface_high")
	var surface_hover := get_color("surface_hover")
	var border := get_color("border")
	var border_soft := get_color("border_soft")
	var text_primary := get_color("text_primary")
	var tmp := Theme.new()

	# 按钮 / 选项按钮：中性板面 + 强调色交互态
	_theme_button_set_color(thm, p, "Button")
	_theme_button_set_color(thm, p, "OptionButton")

	# 全局面板底色（Panel / PanelContainer）
	for type in ["Panel", "PanelContainer"]:
		_set_theme_stylebox(thm, type, "panel", surface, border_soft)

	# CheckBox 悬停按下底色
	_set_theme_stylebox(thm, "CheckBox", "hover_pressed", surface_hover, border)

	tmp.set_color("font_disabled_color", "Button", get_color("text_disabled"))
	# 按钮文字色：深色模式为浅色文字、浅色模式为深色文字（text_primary 随模式翻转），
	# 保证两种模式下实心按钮（R12 / 主操作）文字均可读
	tmp.set_color("font_color", "Button", text_primary)
	# 按钮交互态字色（Main.tscn 里写死近白，浅色模式会变成「浅底浅字」）
	tmp.set_color("font_hover_color", "Button", text_primary)
	tmp.set_color("font_pressed_color", "Button", text_primary)
	tmp.set_color("font_hover_pressed_color", "Button", text_primary)
	# 按钮图标着色：图标贴图是白色描线，浅色模式下必须翻成深色才能在浅底上可见
	tmp.set_color("icon_normal_color", "Button", text_primary)
	tmp.set_color("icon_hover_color", "Button", get_color("primary"))
	tmp.set_color("icon_pressed_color", "Button", get_color("primary"))
	tmp.set_color("icon_disabled_color", "Button", get_color("text_disabled"))
	# OptionButton / CheckBox / CheckButton / PopupMenu 的字色（Main.tscn 同样写死近白）
	tmp.set_color("font_color", "OptionButton", text_primary)
	tmp.set_color("font_hover_color", "OptionButton", text_primary)
	tmp.set_color("font_pressed_color", "OptionButton", text_primary)
	tmp.set_color("font_focus_color", "OptionButton", text_primary)
	# 下拉箭头：OptionButton 的 arrow 图标**不吃** icon_*_color（option_button.cpp 里
	# arrow_icon->draw(ci, ofs, clr) 的 clr 由常量 modulate_arrow 决定）。该常量已在
	# MainTheme.tres 里设为 1，箭头于是跟随 font_*_color 自动变色，无需在这里重复设置。
	tmp.set_color("font_color", "CheckBox", text_primary)
	tmp.set_color("font_color", "CheckButton", text_primary)
	# CheckBox/CheckButton 的勾选图标是自带白底贴图，不应随 Button 图标色被染色，显式保持白色
	tmp.set_color("icon_normal_color", "CheckBox", Color.WHITE)
	tmp.set_color("icon_disabled_color", "CheckBox", Color(1, 1, 1, 0.4))
	tmp.set_color("icon_normal_color", "CheckButton", text_primary)
	# PopupMenu（所有下拉菜单）面板在浅色模式变浅，文字必须跟着翻深
	tmp.set_color("font_color", "PopupMenu", text_primary)
	tmp.set_color("font_hover_color", "PopupMenu", text_primary)
	tmp.set_color("font_separator_color", "PopupMenu", get_color("text_secondary"))
	tmp.set_color("font_disabled_color", "PopupMenu", get_color("text_disabled"))
	tmp.set_color("selection_color", "LineEdit", p)
	tmp.set_color("caret_color", "LineEdit", get_color("text_primary"))
	tmp.set_color("font_color", "LineEdit", get_color("text_primary"))
	tmp.set_color("font_placeholder_color", "LineEdit", get_color("text_dim"))
	tmp.set_color("font_uneditable_color", "LineEdit", get_color("text_disabled"))

	# LineEdit 三态：可编辑态与 OptionButton/Button 默认态（surface_high）同色，
	# 保证设置页里"输入框 + 选项按钮"并排时不出现"一个像禁用"的色差。
	# 凹陷感改由描边表达（border + 2px，见 MainTheme.tres 的 StyleBoxFlat_gb15f）；
	# read_only 才用 surface_low（真正更深的面）+ border_soft，用来区分"不可编辑"。
	_set_theme_stylebox(thm, "LineEdit", "normal", surface_high, border)
	_set_theme_stylebox(thm, "LineEdit", "focus", Color(0, 0, 0, 0), p)
	_set_theme_stylebox(thm, "LineEdit", "read_only", surface_low, border_soft)

	# 深色输入框变体：基类型 LineEdit 刻意用 surface_high（与 OptionButton 并排时不显色差），
	# 但搜索框、面板内嵌输入框需要真正"凹"下去一档，于是把底色压到 surface_low。
	# LineEditDeep 是通用款；LineEditSearch 右侧多留 70 给搜索图标（图标是 LineEdit 子节点，
	# 靠 content_margin_right 让出位置，用样式盒而不是结构）。
	var is_light := _appearance == "light"
	var placeholder_c := get_color("text_secondary") if is_light else get_color("text_dim")
	for t in ["LineEditDeep", "LineEditSearch"]:
		_set_theme_stylebox(thm, t, "normal", surface_low, border)
		_set_theme_stylebox(thm, t, "focus", surface_low.lightened(0.04), _tint_keep_alpha(p, 0.9))
		_set_theme_stylebox(thm, t, "read_only", surface_low.darkened(0.05), border_soft)
		tmp.set_color("caret_color", t, p)
		tmp.set_color("font_placeholder_color", t, placeholder_c)

	# TextEdit（多行输入，如个人简介）与 LineEdit 同形：
	# 引擎默认的 TextEdit 是深灰方角框，和同一张卡片里的单行输入框并排会明显割裂。
	# 多行框按段落阅读，正文色与占位色都直接复用 LineEdit 那一套语义色。
	tmp.set_color("selection_color", "TextEdit", p)
	tmp.set_color("caret_color", "TextEdit", get_color("text_primary"))
	tmp.set_color("font_color", "TextEdit", get_color("text_primary"))
	tmp.set_color("font_placeholder_color", "TextEdit", get_color("text_dim"))
	tmp.set_color("font_readonly_color", "TextEdit", get_color("text_disabled"))
	_set_theme_stylebox(thm, "TextEdit", "normal", surface_high, border)
	_set_theme_stylebox(thm, "TextEdit", "focus", Color(0, 0, 0, 0), p)
	_set_theme_stylebox(thm, "TextEdit", "read_only", surface_low, border_soft)

	# Label
	tmp.set_color("font_color", "Label", get_color("text_primary"))
	# 文字角色变体：只覆盖 font_color，字体/字号/描边全部回落 Label（变体项是稀疏的）。
	# 原先这些字色散落在 StoreView / ResourceView / ChartDetailPanel / 卡片脚本里逐个 override，
	# 现在一处定义，节点只在 tscn 挂 variation 名字。
	tmp.set_color("font_color", "LabelMuted", get_color("text_secondary") if is_light else get_color("text_dim"))
	tmp.set_color("font_color", "LabelDim", get_color("text_dim"))
	tmp.set_color("font_color", "LabelSecondary", get_color("text_secondary"))
	tmp.set_color("font_color", "LabelAccent", get_color("primary_dark") if is_light else get_color("primary_light"))
	tmp.set_color("font_color", "LabelOnAccent", Color.WHITE)

	# 按钮角色变体：原先 StoreView / ResourceView 各自把手写一遍的六态颜色（20 个按钮、
	# 每个约 12 行 override）现在收进主题。节点只在 tscn 挂 theme_type_variation，
	# 几何（圆角 12 / 内边距 / 描边）全在 MainTheme.tres，这里只刷颜色与状态语义。
	var pd := get_color("primary_dark")
	var text_secondary := get_color("text_secondary")
	var text_disabled := get_color("text_disabled")
	var accent := pd if is_light else pl

	# ButtonTab：未选中是透明底（alpha 0，不能给纯色，否则标签变成一排实心块）
	# 悬停淡浮起；选中态深色模式实心强调底、浅色模式淡主色底 + 深字，避免白字压浅蓝。
	var tab_fill := p if is_light else pd
	var tab_alpha := 0.16 if is_light else 0.55
	_set_theme_stylebox(thm, "ButtonTab", "normal", surface_high, border, Color(0, 0, 0, 0), 0.0)
	_set_theme_stylebox(thm, "ButtonTab", "hover", surface_hover, border, Color(0, 0, 0, 0), 0.85)
	_set_theme_stylebox(thm, "ButtonTab", "pressed", tab_fill, accent, Color(0, 0, 0, 0), tab_alpha)
	_set_theme_stylebox(thm, "ButtonTab", "hover_pressed", tab_fill, accent, Color(0, 0, 0, 0), tab_alpha)
	_set_theme_stylebox(thm, "ButtonTab", "disabled", surface_low, border_soft, Color(0, 0, 0, 0), 0.0)
	_set_theme_stylebox(thm, "ButtonTab", "focus", Color(0, 0, 0, 0), accent)

	# ButtonFlat：工具条按钮。常态浅凸面 → 悬停提亮描边 → 按下实心强调底。
	# 原本各处的 alpha 在 0.76~0.95 之间浮动，统一为不透明（差异肉眼不可辨）。
	var flat_disabled_bg := surface_low.darkened(0.06) if is_light else surface_low
	_set_theme_stylebox(thm, "ButtonFlat", "normal", surface_high, border)
	_set_theme_stylebox(thm, "ButtonFlat", "hover", surface_hover, p if is_light else pl)
	_set_theme_stylebox(thm, "ButtonFlat", "pressed", pd, pl)
	_set_theme_stylebox(thm, "ButtonFlat", "hover_pressed", pd, pl)
	_set_theme_stylebox(thm, "ButtonFlat", "disabled", flat_disabled_bg, border_soft)
	_set_theme_stylebox(thm, "ButtonFlat", "focus", Color(0, 0, 0, 0), accent)

	# ButtonPrimary / ButtonClose 只服务弹窗，结构与配色都在 PopupTheme.tres，
	# 由 _refresh_popup_theme() 一并刷新（项目主题里不再保留这两个变体）。

	# 字色 / 图标色：常态次要 → 悬停正文 → 按下强调。
	# ButtonFlat 按下底色是实心主色，文字必须反白；ButtonTab 浅色下底色很淡，仍用深强调色。
	var on_fill := Color.WHITE if is_light else pl
	for t in ["ButtonTab", "ButtonFlat"]:
		var press_c := accent if t == "ButtonTab" else on_fill
		tmp.set_color("font_color", t, text_secondary)
		tmp.set_color("font_hover_color", t, get_color("text_primary"))
		tmp.set_color("font_pressed_color", t, press_c)
		tmp.set_color("font_hover_pressed_color", t, press_c)
		tmp.set_color("font_focus_color", t, get_color("text_primary"))
		tmp.set_color("font_disabled_color", t, text_disabled)
		tmp.set_color("icon_normal_color", t, text_secondary)
		tmp.set_color("icon_hover_color", t, get_color("text_primary"))
		tmp.set_color("icon_pressed_color", t, press_c)
		tmp.set_color("icon_hover_pressed_color", t, press_c)
		tmp.set_color("icon_focus_color", t, accent)
		tmp.set_color("icon_disabled_color", t, text_disabled)

	# 下载按钮：状态只有四种（未下载 / 下载中 / 已下载 / 失败），基色由状态唯一决定，
	# 所以四个变体共享整套样式盒，卡片不再 resource_local_to_scene 各复制一份。
	# 原先三处 _set_download_colors 的压暗系数还各不相同（0.12 vs 0.15、0.2 vs 0.22），这里统一。
	var dl_specs := {
		"ButtonDownloadIdle": p,
		"ButtonDownloadBusy": get_color("warning"),
		"ButtonDownloadDone": get_color("success"),
		"ButtonDownloadError": get_color("danger"),
	}
	var dl_disabled_bg := surface_high if is_light else surface_low
	var dl_disabled_text := get_color("text_secondary") if is_light else get_color("text_dim")
	for t in dl_specs:
		var base: Color = dl_specs[t]
		_set_theme_stylebox(thm, t, "normal", base.darkened(0.13), base.lightened(0.35))
		_set_theme_stylebox(thm, t, "hover", base, base.lightened(0.55))
		_set_theme_stylebox(thm, t, "pressed", base.darkened(0.21), base)
		_set_theme_stylebox(thm, t, "focus", Color(0, 0, 0, 0),
			base.darkened(0.08) if is_light else base.lightened(0.5),
			Color(base.r, base.g, base.b, 0.4))
		_set_theme_stylebox(thm, t, "disabled", dl_disabled_bg, border)
		# 饱和底色上字与图标固定白（浅色模式也不翻深色，否则浅底深字会糊）
		for c in ["font_color", "font_hover_color", "font_pressed_color",
				"font_hover_pressed_color", "font_focus_color",
				"icon_normal_color", "icon_hover_color", "icon_pressed_color",
				"icon_hover_pressed_color", "icon_focus_color"]:
			tmp.set_color(c, t, Color.WHITE)
		tmp.set_color("font_disabled_color", t, dl_disabled_text)
		tmp.set_color("icon_disabled_color", t, dl_disabled_text)
	# 卡片 / 列表项 / GlassStyle 变体：几何收在 MainTheme.tres，这里按当前主题刷色
	_refresh_glass_variants(thm)
	_refresh_component_variants(thm)
	var record_box := _theme_box(thm, "PanelRecordRow", "panel")
	record_box.bg_color = surface_high
	record_box.border_color = border_soft
	var record_box_container := _theme_box(thm, "PanelRecordRowContainer", "panel")
	record_box_container.bg_color = surface_high
	record_box_container.border_color = border_soft
	var comment_box := _theme_box(thm, "PanelContainerCommentCard", "panel")
	comment_box.bg_color = _tint_keep_alpha(surface_high, 0.9)
	comment_box.border_color = border_soft

	_set_theme_stylebox(thm, "PanelSunken", "panel", surface_low, border)
	# 浮起卡片（详情页的资料块 / 表单块）：surface_high + 常规描边，阴影几何写在 tres 里
	_set_theme_stylebox(thm, "PanelCard", "panel", surface_high, border, Color(0, 0, 0, 0.28))

	# RichTextLabel（如 MidiView 谱面简介）：正文色走 default_color，不设会停留在引擎默认的浅色上
	tmp.set_color("default_color", "RichTextLabel", get_color("text_primary"))

	# PopupMenu：面板用凸起面，悬停用半透明强调色
	_set_theme_stylebox(thm, "PopupMenu", "panel", surface_high, border)
	_set_theme_stylebox(thm, "PopupMenu", "hover", Color(p.r, p.g, p.b, 0.22), border_soft)
	# 子菜单右箭头
	thm.get_icon("submenu", "PopupMenu").set_color_map({Color(SUBMENU_ARROW_SRC_COLOR): text_primary})
	# PopupPanel：所有弹层容器（含 ColorPickerButton 的取色器弹窗）
	_set_theme_stylebox(thm, "PopupPanel", "panel", surface_high, border, Color(0, 0, 0, 0.34))

	# 滚动条：几何统一收在 MainTheme.tres（V/HScrollBar 的 grabber/scroll 样式盒 content_margin=10
	for type in ["VScrollBar", "HScrollBar"]:
		_set_theme_stylebox(thm, type, "grabber", border, border)
		_set_theme_stylebox(thm, type, "grabber_highlight", p, p)
		_set_theme_stylebox(thm, type, "grabber_pressed", pl, pl)

	# HSlider（音量条等）：滑轨在浅色下需压暗、已填充段用强调色（原写死的近白填充在浅底上不可见）
	var groove := Color(0, 0, 0, 0.22) if _appearance == "light" else Color(0, 0, 0, 0.6)
	_set_theme_stylebox(thm, "HSlider", "slider", groove, Color(0, 0, 0, 0))
	_set_theme_stylebox(thm, "HSlider", "grabber_area", p, p)
	_set_theme_stylebox(thm, "HSlider", "grabber_area_highlight", pl, pl)

	# ProgressBar（等级/经验条 / 下载进度）
	_set_theme_stylebox(thm, "ProgressBar", "background", Color(0, 0, 0, 0.12) if _appearance == "light" else surface_hover, border)
	_set_theme_stylebox(thm, "ProgressBar", "fill", p, p)
	tmp.set_color("font_color", "ProgressBar", text_primary)

	# TabContainer
	_style_tab_container(thm, tmp)

	# 工具提示（鼠标悬停 tooltip_text / 触屏长按）：面板几何在 MainTheme.tres 的
	# TooltipPanel/styles/panel，这里只刷底色/描边，跟随明暗模式。
	_set_theme_stylebox(thm, "TooltipPanel", "panel", surface_high, border, Color(0, 0, 0, 0.28))
	tmp.set_color("font_color", "TooltipLabel", get_color("text_primary"))
	# 触屏上 tooltip 由长按触发，字号比正文小一档，避免挡住内容
	tmp.set_font_size("font_size", "TooltipLabel", int(get_font_size("body", 32) * 0.8))

	# 取色器（ColorPicker 弹窗）：默认样式是深灰方角 + 细碎控件，手机上好点的只有色板与滑条。
	_style_color_picker(tmp)

	# Tree
	tmp.set_font_size("font_size", "Tree", get_font_size("body", 32))

	thm.merge_with(tmp)

# ============ 内部方法 ============

func _parse_theme_config(cfg: Dictionary) -> void:
	# 全局中性色 / 语义色（[common] 段）收进 _common，apply_preset 时再按外观模式并入 _palette
	if cfg.has("common"):
		for key in cfg["common"]:
			var val: String = str(cfg["common"][key])
			if val.is_valid_html_color():
				_common[key.to_lower()] = Color(val)

	for section in cfg:
		if section is String and (section as String).begins_with("preset_"):
			var _name: String = (section as String).replace("preset_", "")
			_presets[_name] = cfg[section].duplicate()

	GLogger.debug("加载了 %d 个主题预设" % _presets.size(), "ThemeManager")

	if cfg.has("backgrounds"):
		for key in cfg["backgrounds"]:
			_backgrounds[key] = cfg["backgrounds"][key]

	if cfg.has("font_sizes"):
		for key in cfg["font_sizes"]:
			_font_sizes[key] = int(cfg["font_sizes"][key])

func _get_str(cfg: Dictionary, section: String, key: String, default: String) -> String:
	if cfg.has(section) and cfg[section].has(key):
		return cfg[section][key]
	return default
