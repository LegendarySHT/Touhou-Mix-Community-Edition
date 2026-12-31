class_name ViewBackground
extends TextureRect

## 页面背景自管理节点。
##
## 给页面背景的 TextureRect 挂上本脚本即可：读 theme.ini 的 [backgrounds] 段 → 选纹理 → 跟随主题自动刷新。
## 视图脚本不要再自己 set texture / modulate / stretch_mode，也不要再往背景上叠主题色——
## 颜色只由 theme.ini 决定；没配置（type=default）时用跟随主题色的实时 Shader Gradient 背景。
##
## view_name 留空表示由外部驱动（Main 的 Background / Background2 双缓冲交叉淡入淡出用 set_view()）。

const ShaderGradientBackgroundScript := preload("res://UI/Components/ShaderGradientBackground.gd")
const COVER_BLUR_SHADER := "res://UI/Views/PlayView/Shaders/BackgroundBlur.gdshader"
const COMPOSITE_SHADER := "res://UI/Views/PlayView/Shaders/BackgroundComposite.gdshader"
## 封面模糊未配置时的兜底强度
const DEFAULT_COVER_BLUR := 0.8
## 封面模糊算法表。索引即 shader 的 style 值，顺序必须与 BackgroundBlur.gdshader 一致。
## 设置界面下拉项（PopupWindow.tscn 的 BlurStyle）也按这个顺序排列。
const COVER_BLUR_STYLES: Array[String] = [
	"none",      # 原图
	"gaussian",  # 高斯
	"box",       # 盒式均值
	"tent",      # 三角/帐篷
	"bokeh",     # 圆盘散景
	"glass",     # 磨砂玻璃
	"pixelate",  # 方块马赛克
	"soft",      # 模糊马赛克
	"cells",     # 瓷砖马赛克
]
const DEFAULT_COVER_STYLE := "gaussian"
## 背景图片对齐锚点名称（仅覆盖模式生效，顺序与 ImageAdjust 弹窗 ImgAlign 选项一致）
const IMAGE_ALIGN_NAMES: Array[String] = [
	"top_left", "top_center", "top_right",
	"center_left", "center", "center_right",
	"bottom_left", "bottom_center", "bottom_right",
]

## 风格名 -> shader style 索引（未知值退回默认）
static func cover_blur_style_index(style_name: String) -> int:
	var idx := COVER_BLUR_STYLES.find(style_name)
	if idx < 0:
		idx = COVER_BLUR_STYLES.find(DEFAULT_COVER_STYLE)
	return idx

## 背景图片对齐名称 -> 归一化锚点（未知值退回居中）
static func image_align_point(align_name: String) -> Vector2:
	match align_name:
		"top_left": return Vector2(0.0, 0.0)
		"top_center": return Vector2(0.5, 0.0)
		"top_right": return Vector2(1.0, 0.0)
		"center_left": return Vector2(0.0, 0.5)
		"center_right": return Vector2(1.0, 0.5)
		"bottom_left": return Vector2(0.0, 1.0)
		"bottom_center": return Vector2(0.5, 1.0)
		"bottom_right": return Vector2(1.0, 1.0)
	return Vector2(0.5, 0.5)

## 下拉索引 -> 对齐名称（越界取居中）
static func image_align_name(index: int) -> String:
	return IMAGE_ALIGN_NAMES[clampi(index, 0, IMAGE_ALIGN_NAMES.size() - 1)]

## 对齐名称 -> 下拉索引（未知值取居中）
static func image_align_index(align_name: String) -> int:
	var idx := IMAGE_ALIGN_NAMES.find(align_name)
	if idx < 0:
		idx = IMAGE_ALIGN_NAMES.find("center")
	return idx

## 计算图片在容器中的绘制矩形：cover 按对齐锚点选择裁剪方向；fit/center 居中；keep 左上；scale/tile 铺满
static func compute_image_rect(container: Vector2, tex_size: Vector2, stretch: String, align: Vector2) -> Rect2:
	if stretch == "scale" or stretch == "tile":
		return Rect2(Vector2.ZERO, container)
	if container.x <= 0.0 or container.y <= 0.0 or tex_size.x <= 0.0 or tex_size.y <= 0.0:
		return Rect2(Vector2.ZERO, container)
	match stretch:
		"cover":
			var cover_scale := maxf(container.x / tex_size.x, container.y / tex_size.y)
			var cover_size := tex_size * cover_scale
			return Rect2((container - cover_size) * align, cover_size)
		"fit":
			var fit_scale := minf(container.x / tex_size.x, container.y / tex_size.y)
			var fit_size := tex_size * fit_scale
			return Rect2((container - fit_size) * 0.5, fit_size)
		"keep":
			return Rect2(Vector2.ZERO, tex_size)
		"center":
			return Rect2((container - tex_size) * 0.5, tex_size)
	return Rect2(Vector2.ZERO, container)

## 视图名：main / midi / track / setting / score / store / play
@export var view_name: String = ""
## 是否挂「暗化 + 判定闪光」合成材质（只有游玩界面需要）
@export var use_dim: bool = false

var _view: String = ""
## 上次应用的配置指纹：配置/主题没变就不重建纹理（避免切换主题时无谓重建）
var _applied_tag: String = ""

var _dim_material: ShaderMaterial = null
var _flash_color: Color = Color(1, 1, 1, 0)
var _flash_progress: float = 0.0
var _dim_color_cached: Color = Color(0, 0, 0, 0)
var _flash_tween: Tween = null
## 默认渐变背景是否实时流动（打歌页关闭以降低 GPU 消耗）
var _realtime_motion: bool = true
## 跟随主题时的实时渐变背景子节点（type=default 时显示，其它类型隐藏）
var _shader_bg: Control = null
## 图片模式子节点：自行计算绘制矩形以支持 cover 对齐裁剪 / fit 居中留白
var _image_bg: TextureRect = null
var _image_texture: Texture2D = null
var _image_stretch: String = "cover"
var _image_align: Vector2 = Vector2(0.5, 0.5)
var _image_blur: float = 0.0
var _image_style: int = 1
var _image_dim: Color = Color(0, 0, 0, 0)
var _image_material: ShaderMaterial = null
## 带 mipmap 的图片副本（模糊 shader 的 textureLod 依赖 mipmap）
var _image_mip_source: Texture2D = null
var _image_mip_texture: Texture2D = null

# 封面模式（play 专用）：纹理由视图通过 set_cover() 提供，模糊在本节点烘焙
var _cover_texture: Texture2D = null
var _cover_key: String = ""
var _bake_viewport: SubViewport = null
var _bake_rect: TextureRect = null
## clear_bake() 请求了释放，但本节点还在退出淡出中（可见）→ 等隐藏了再真正释放
var _bake_free_pending: bool = false
var _bake_id: int = 0
var _baked_key: String = ""
var _baked_blur: float = -1.0
var _baked_style: int = -1
## 带 mipmap 的封面副本（shader 的 textureLod 依赖它，原纹理由文件管理器持有，不能就地加 mip）
var _cover_mip_texture: Texture2D = null
var _cover_mip_key: String = ""
## 纹理代次：异步操作（mipmap 生成）回主线程时用它判断背景是否已被换掉
var _texture_gen: int = 0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	clip_contents = true
	_image_bg = TextureRect.new()
	_image_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_image_bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_image_bg.stretch_mode = TextureRect.STRETCH_SCALE
	_image_bg.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	_image_bg.visible = false
	add_child(_image_bg)
	resized.connect(_layout_image_bg)
	_shader_bg = ShaderGradientBackgroundScript.new()
	_shader_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_shader_bg.visible = false
	add_child(_shader_bg)
	_shader_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if _shader_bg.has_method("set_realtime_enabled"):
		_shader_bg.call("set_realtime_enabled", _realtime_motion)
	_view = view_name
	ThemeMGR.register_background(self)
	apply()

func _exit_tree() -> void:
	ThemeMGR.unregister_background(self)
	_discard_bake()

# ============ 对外接口 ============

## 当前应用的视图名（主背景中断切换时用于同步状态）
func get_view() -> String:
	return _view

## 切换本节点所属视图（双缓冲主背景用）。view 变化才重新应用。
func set_view(view: String) -> void:
	if view == _view:
		return
	_view = view
	_applied_tag = ""
	apply()

## 按当前配置重新应用背景。配置指纹没变则直接返回。
func apply(force: bool = false) -> void:
	if _view.is_empty() or not is_inside_tree() or not ThemeMGR.is_loaded():
		return
	var cfg := ThemeMGR.get_view_background(_view)
	var type := String(cfg.get("type", "default"))
	var tag := type + "|" + str(cfg)
	if type == "cover":
		tag += "|%s|%.3f|%s" % [
			_cover_key,
			float(cfg.get("cover_blur", DEFAULT_COVER_BLUR)),
			String(cfg.get("cover_blur_style", DEFAULT_COVER_STYLE)),
		]
	elif type == "default":
		# 默认背景的颜色是主题色衍生的，深浅色/强调色变了必须重算
		tag += "|" + ThemeMGR.get_default_background_key()
	elif type == "surface":
		# 面板色跟随主题，深浅色/主题色变了必须重算
		tag += "|" + ThemeMGR.get_color("surface").to_html()
	if not force and tag == _applied_tag:
		return
	_applied_tag = tag

	match type:
		"surface":
			_apply_surface()
		"solid":
			_apply_solid(cfg)
		"gradient":
			_apply_gradient(cfg)
		"image":
			_apply_image(cfg)
		"cover":
			_apply_cover(cfg)
		_:
			_apply_default()

	if use_dim:
		refresh_dim()

## 设置封面（play 专用）。key 用于复用已烘焙结果，同谱面重试不再重新烘焙。
func set_cover(tex: Texture2D, key: String = "") -> void:
	# 重新设置封面取消此前的延后释放请求
	_bake_free_pending = false
	var key_changed := key != _cover_key
	if key_changed:
		_cover_mip_texture = null
		_cover_mip_key = ""
	_cover_texture = tex
	_cover_key = key
	if key_changed:
		_discard_bake()
	_applied_tag = ""
	apply()

## 当前封面缓存是否可直接复用：同 key 且烘焙未被释放、当前配置不需要烘焙或烘焙参数依旧匹配。
func has_valid_cover(key: String) -> bool:
	if _bake_free_pending or _cover_texture == null or key.is_empty() or _cover_key != key:
		return false
	if _view.is_empty() or not ThemeMGR.is_loaded():
		return _bake_viewport != null
	var cfg := ThemeMGR.get_view_background(_view)
	if String(cfg.get("type", "default")) != "cover":
		return true
	var blur := float(cfg.get("cover_blur", DEFAULT_COVER_BLUR))
	var style := cover_blur_style_index(String(cfg.get("cover_blur_style", DEFAULT_COVER_STYLE)))
	if blur <= 0.001 or style == 0:
		return true
	return _can_reuse_bake(blur, style)

## 释放封面模糊烘焙的 SubViewport（离开游玩界面时调用）。
## 不立即释放：调用时本节点通常还在做退出淡出（PlayView 0.45s modulate 淡出后才 visible=false），
## 期间纹理还在画面上；一旦提前释放，TextureRect 的 ViewportTexture 就指向已销毁的 viewport，
## 采样兜底为白色，再叠上暗化色（#0000007F）就是一整片 #808080 的灰——不是清屏色，看着很突兀。
## 开关默认渐变背景的实时流动（打歌页切到静态光斑以省掉逐帧全屏渐变着色）
func set_realtime_motion(enabled: bool) -> void:
	_realtime_motion = enabled
	if _shader_bg != null and _shader_bg.has_method("set_realtime_enabled"):
		_shader_bg.call("set_realtime_enabled", enabled)

func clear_bake() -> void:
	_bake_free_pending = true
	_try_free_bake()

func _try_free_bake() -> void:
	if not _bake_free_pending:
		return
	# 还在淡出/仍然可见：等隐藏了再释放（见 _notification）
	if visible and is_visible_in_tree():
		return
	_bake_free_pending = false
	_discard_bake()

func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED:
		_try_free_bake()

## 重新读取暗化/闪光色（config_changed 热更新）
func refresh_dim() -> void:
	if not use_dim:
		return
	var dim_html := ServiceHub.config.get_string("background_dim_color", "#0000007F")
	_dim_color_cached = Color(dim_html) if dim_html.is_valid_html_color() else Color(0, 0, 0, 0.5)
	var flash_html := ServiceHub.config.get_string("background_image_flash_color", "#FFFFFF00")
	_flash_color = Color(flash_html) if flash_html.is_valid_html_color() else Color(1, 1, 1, 0)
	var image_active := _image_bg != null and _image_bg.visible
	# 默认渐变背景由子节点着色器承担暗化/闪光，纹理背景才用父层合成材质；图片模式由图片材质承担
	if not image_active and not (_shader_bg != null and _shader_bg.visible):
		var mat := _ensure_dim_material()
		if mat != null:
			mat.set_shader_parameter("dim_color", _dim_color_cached)
			mat.set_shader_parameter("flash_color", _flash_color)
			mat.set_shader_parameter("flash_progress", _flash_progress)
	if image_active:
		_sync_image_material()
	_sync_dim_to_shader_bg()

## 判定命中闪光
func flash() -> void:
	if _flash_color.a <= 0:
		return
	if _flash_tween and _flash_tween.is_valid():
		_flash_tween.kill()
	_set_flash_progress(1.0)
	_flash_tween = AniMGR.create_managed_tween(self)
	_flash_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_flash_tween.tween_method(_set_flash_progress, 1.0, 0.0, 1.0)

func _set_flash_progress(v: float) -> void:
	_flash_progress = v
	if _dim_material != null:
		_dim_material.set_shader_parameter("flash_progress", v)
	if _image_material != null:
		_image_material.set_shader_parameter("flash_progress", v if use_dim else 0.0)
	if _shader_bg != null and _shader_bg.has_method("set_dim_params"):
		_shader_bg.call("set_dim_params", _dim_color_cached, _flash_color, v)

func _sync_dim_to_shader_bg() -> void:
	if _shader_bg != null and _shader_bg.has_method("set_dim_params"):
		_shader_bg.call("set_dim_params", _dim_color_cached, _flash_color, _flash_progress)

## 后台线程读完背景图后由 ThemeManager 回调（模糊/暗化参数取当前视图配置）
func set_background_image(tex: Texture2D, stretch: String, align_name: String = "center") -> void:
	if tex == null or not is_inside_tree():
		return
	var blur := 0.0
	var style := cover_blur_style_index(DEFAULT_COVER_STYLE)
	var dim := Color(0, 0, 0, 0)
	if not _view.is_empty():
		var params := _image_config(ThemeMGR.get_view_background(_view))
		blur = float(params.get("blur", 0.0))
		style = int(params.get("style", style))
		dim = params.get("dim", dim) as Color
	_apply_image_texture(tex, stretch, image_align_point(align_name), blur, style, dim)

# ============ 各类型应用 ============

## 默认背景：不设置颜色的页面用，替换为跟随主题色的实时 Shader Gradient 背景
func _apply_default() -> void:
	_discard_bake()
	_activate_default_gradient()

## 启用跟随主题的实时渐变背景子节点（清空纹理，保留 modulate.a 供主背景交叉淡入淡出使用）
func _activate_default_gradient() -> void:
	_hide_image_layer()
	texture = null
	modulate = Color(1, 1, 1, modulate.a)
	_texture_gen += 1
	# 默认渐变由其子节点的着色器承担暗化/闪光，父层不再重复跑合成材质
	material = null
	if _shader_bg != null:
		_shader_bg.visible = true
		if _shader_bg.has_method("set_realtime_enabled"):
			_shader_bg.call("set_realtime_enabled", _realtime_motion)
		_sync_dim_to_shader_bg()

## 主题面板色背景：纯 surface 色，随深浅色与主题色刷新
func _apply_surface() -> void:
	_apply_color_texture(ThemeMGR.get_color("surface"))

func _apply_solid(cfg: Dictionary) -> void:
	var html := String(cfg.get("solid_color", ""))
	var color := Color(html) if html.is_valid_html_color() else ThemeMGR.get_default_background_color()
	_apply_color_texture(color)

func _apply_color_texture(color: Color) -> void:
	var img := Image.create_empty(1, 1, false, Image.FORMAT_RGBA8)
	img.fill(color)
	_set_texture(ImageTexture.create_from_image(img), TextureRect.STRETCH_SCALE, CanvasItem.TEXTURE_FILTER_LINEAR)
	_discard_bake()

func _apply_gradient(cfg: Dictionary) -> void:
	var top_html := String(cfg.get("gradient_top", ""))
	var bottom_html := String(cfg.get("gradient_bottom", ""))
	if not top_html.is_valid_html_color() or not bottom_html.is_valid_html_color():
		_apply_default()
		return
	var gradient := Gradient.new()
	gradient.set_color(0, Color(top_html))
	gradient.set_color(1, Color(bottom_html))
	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.width = 256
	tex.height = 256
	tex.fill_from = Vector2(
		float(cfg.get("gradient_from_x", 0.0)), float(cfg.get("gradient_from_y", 0.0))
	)
	tex.fill_to = Vector2(
		float(cfg.get("gradient_to_x", 0.0)), float(cfg.get("gradient_to_y", 1.0))
	)
	_set_texture(tex, TextureRect.STRETCH_SCALE, CanvasItem.TEXTURE_FILTER_LINEAR)
	_discard_bake()

func _apply_image(cfg: Dictionary) -> void:
	var image_path := String(cfg.get("image_path", ""))
	if image_path.is_empty():
		_apply_default()
		return
	var stretch := String(cfg.get("image_stretch", "cover"))
	var align_name := String(cfg.get("image_align", "center"))
	var params := _image_config(cfg)
	var tex := ThemeMGR.get_cached_background_image(image_path)
	if tex:
		_apply_image_texture(tex, stretch, image_align_point(align_name),
			float(params.get("blur", 0.0)), int(params.get("style", 1)), params.get("dim", Color(0, 0, 0, 0)) as Color)
		return
	# 未命中缓存：先铺默认背景，再由后台线程读盘（避免主线程同步 IO 卡顿）
	_apply_default()
	ThemeMGR.request_background_image(image_path, self, stretch, align_name)

## 解析图片背景的模糊/暗化配置
func _image_config(cfg: Dictionary) -> Dictionary:
	var blur := clampf(float(cfg.get("image_blur", 0.0)), 0.0, 1.0)
	var style := cover_blur_style_index(String(cfg.get("image_blur_style", DEFAULT_COVER_STYLE)))
	var dim := Color(0, 0, 0, 0)
	var dim_html := String(cfg.get("image_dim_color", ""))
	if dim_html.is_valid_html_color():
		dim = Color(dim_html)
	return {"blur": blur, "style": style, "dim": dim}

## 应用图片背景：由子节点按对齐方式计算矩形绘制（cover 裁剪方向可调，fit/center/keep 保持居中或左上）
func _apply_image_texture(tex: Texture2D, stretch: String, align: Vector2,
		blur: float = 0.0, style: int = 1, dim: Color = Color(0, 0, 0, 0)) -> void:
	_discard_bake()
	texture = null
	modulate = Color(1, 1, 1, modulate.a)
	_texture_gen += 1
	if _shader_bg != null:
		_shader_bg.visible = false
	_image_texture = tex
	_image_stretch = stretch
	# 对齐只在覆盖模式下生效：适应模式整图可见，固定居中
	_image_align = align if stretch == "cover" else Vector2(0.5, 0.5)
	_image_blur = clampf(blur, 0.0, 1.0)
	_image_style = style
	_image_dim = dim
	var blur_active := _image_blur > 0.001 and _image_style != 0
	_image_bg.texture = _get_image_mip_texture(tex) if blur_active else tex
	_image_bg.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if blur_active else CanvasItem.TEXTURE_FILTER_LINEAR
	_image_bg.modulate = Color.WHITE
	_image_bg.visible = true
	material = null
	_sync_image_material()
	_layout_image_bg()

## 图片模糊/暗化材质：仅在需要模糊、图片暗化或游玩页全局暗化时挂载
func _sync_image_material() -> void:
	if _image_bg == null or _image_texture == null:
		return
	var blur_active := _image_blur > 0.001 and _image_style != 0
	if not (blur_active or _image_dim.a > 0.001 or use_dim):
		_image_bg.material = null
		return
	var mat := _ensure_image_material()
	if mat == null:
		_image_bg.material = null
		return
	mat.set_shader_parameter("style", _image_style)
	mat.set_shader_parameter("blur_strength", _image_blur)
	var effective_dim := _image_dim
	if use_dim:
		effective_dim = _blend_dim_colors(_image_dim, _dim_color_cached)
	mat.set_shader_parameter("dim_color", effective_dim)
	mat.set_shader_parameter("flash_color", _flash_color)
	mat.set_shader_parameter("flash_progress", _flash_progress if use_dim else 0.0)
	mat.set_shader_parameter("flash_radius", 0.85)
	_image_bg.material = mat

func _ensure_image_material() -> ShaderMaterial:
	if _image_material != null:
		return _image_material
	var shader := load(COVER_BLUR_SHADER) as Shader
	if shader == null:
		return null
	_image_material = ShaderMaterial.new()
	_image_material.shader = shader
	return _image_material

## 两张半透明暗化色叠加（overlay 叠在 base 之上）
static func _blend_dim_colors(base: Color, overlay: Color) -> Color:
	if overlay.a <= 0.0:
		return base
	if base.a <= 0.0:
		return overlay
	var out_a := overlay.a + base.a * (1.0 - overlay.a)
	if out_a <= 0.0001:
		return Color(0, 0, 0, 0)
	var w_base := base.a * (1.0 - overlay.a)
	return Color(
		(overlay.r * overlay.a + base.r * w_base) / out_a,
		(overlay.g * overlay.a + base.g * w_base) / out_a,
		(overlay.b * overlay.a + base.b * w_base) / out_a,
		out_a
	)

## 取带 mipmap 的图片副本：模糊 shader 的 textureLod 需要 mipmap，缓存副本避免重复生成
func _get_image_mip_texture(tex: Texture2D) -> Texture2D:
	if _image_mip_texture != null and tex == _image_mip_source:
		return _image_mip_texture
	var img := tex.get_image()
	if img == null or img.is_empty() or img.has_mipmaps() or not ImageUtil.ensure_mipmaps(img):
		return tex
	_image_mip_texture = ImageTexture.create_from_image(img)
	_image_mip_source = tex
	return _image_mip_texture

## 按当前纹理/拉伸方式/对齐方式摆放图片子节点
func _layout_image_bg() -> void:
	if _image_bg == null or not _image_bg.visible or _image_texture == null:
		return
	_image_bg.position = Vector2.ZERO
	_image_bg.size = size
	_image_bg.texture_repeat = CanvasItem.TEXTURE_REPEAT_DISABLED
	if _image_stretch == "scale":
		_image_bg.stretch_mode = TextureRect.STRETCH_SCALE
	elif _image_stretch == "tile":
		_image_bg.stretch_mode = TextureRect.STRETCH_TILE
		_image_bg.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	else:
		_image_bg.stretch_mode = TextureRect.STRETCH_SCALE
		var rect := compute_image_rect(size, _image_texture.get_size(), _image_stretch, _image_align)
		_image_bg.position = rect.position
		_image_bg.size = rect.size

func _hide_image_layer() -> void:
	if _image_bg != null:
		_image_bg.visible = false
		_image_bg.texture = null
		_image_bg.material = null
	_image_texture = null

func _apply_cover(cfg: Dictionary) -> void:
	var blur := float(cfg.get("cover_blur", DEFAULT_COVER_BLUR))
	var style_name := String(cfg.get("cover_blur_style", DEFAULT_COVER_STYLE))
	var style := cover_blur_style_index(style_name)
	if _cover_texture == null:
		# 没有封面可用：退回默认背景，不要把界面刷成纯色
		_apply_default()
		return
	# 不模糊（强度 0，或显式选 none）：直接铺原图
	if blur <= 0.001 or style == 0:
		_set_texture(_cover_texture, TextureRect.STRETCH_KEEP_ASPECT_COVERED, CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS)
		_discard_bake()
		_ensure_mipmaps(_cover_texture)
		return
	if _can_reuse_bake(blur, style):
		_set_texture(_bake_viewport.get_texture(), TextureRect.STRETCH_KEEP_ASPECT_COVERED, CanvasItem.TEXTURE_FILTER_LINEAR)
		return
	# 烘焙前先铺原图当占位（烘焙完成才换成结果纹理）
	_set_texture(_cover_texture, TextureRect.STRETCH_KEEP_ASPECT_COVERED, CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS)
	_ensure_mipmaps(_cover_texture)
	_bake(blur, style)

# ============ 纹理与材质 ============

## 统一设置纹理。保留 modulate.a：主背景双缓冲靠 modulate.a 做交叉淡入淡出
func _set_texture(tex: Texture2D, stretch: TextureRect.StretchMode, filter: CanvasItem.TextureFilter) -> void:
	_hide_image_layer()
	texture = tex
	stretch_mode = stretch
	texture_filter = filter
	modulate = Color(1, 1, 1, modulate.a)
	_texture_gen += 1
	if _shader_bg != null:
		_shader_bg.visible = false
	if use_dim:
		_ensure_dim_material()

func _ensure_dim_material() -> ShaderMaterial:
	if _dim_material != null:
		return _dim_material
	var shader := load(COMPOSITE_SHADER)
	if shader == null:
		return null
	_dim_material = ShaderMaterial.new()
	_dim_material.shader = shader
	_dim_material.set_shader_parameter("flash_progress", 0.0)
	material = _dim_material
	return _dim_material

# ============ 封面模糊烘焙 ============

## 异步补 mipmap：先按原图显示（不阻塞当前帧），下一帧再换成带 mipmap 的版本
func _ensure_mipmaps(source: Texture2D) -> void:
	if source == null:
		return
	var image := source.get_image()
	if image == null or image.is_empty() or image.has_mipmaps():
		return
	_generate_mipmaps_deferred(image, _texture_gen)

func _generate_mipmaps_deferred(image: Image, gen: int) -> void:
	await RenderingServer.frame_post_draw
	# 等待期间背景已被换掉（切谱面 / 切主题）就丢弃这次结果
	if gen != _texture_gen or image == null or image.is_empty():
		return
	if not ImageUtil.ensure_mipmaps(image):
		return
	texture = ImageTexture.create_from_image(image)

## 是否可复用已烘焙结果：同谱面 + 同模糊强度 + 同算法 + SubViewport 仍有效
func _can_reuse_bake(blur: float, style: int) -> bool:
	if _bake_viewport == null or _baked_key.is_empty():
		return false
	return _baked_key == _cover_key and absf(_baked_blur - blur) < 0.001 and _baked_style == style

## 取带 mipmap 的封面副本。shader 用 textureLod 做大半径降采样，必须依赖 mipmap；
## 原纹理由 FileSystemManager 缓存并可能被别处引用，用副本承载 mipmap 链。
## 副本按封面 key 缓存，同一谱面反复进页不重复回读。
func _get_mip_source(key: String) -> Texture2D:
	if _cover_texture == null:
		return null
	if _cover_mip_texture != null and _cover_mip_key == key:
		return _cover_mip_texture
	var img := _cover_texture.get_image()
	if img == null or img.is_empty() or not ImageUtil.ensure_mipmaps(img):
		return _cover_texture
	_cover_mip_texture = ImageTexture.create_from_image(img)
	_cover_mip_key = key
	return _cover_mip_texture

func _bake(blur: float, style: int) -> void:
	_discard_bake()
	_bake_free_pending = false
	_bake_id += 1
	var my_id := _bake_id

	var window_size := DisplayServer.window_get_size()
	var bake_size := Vector2i(window_size)
	if bake_size.x > 1920 or bake_size.y > 1080:
		var s := minf(1920.0 / bake_size.x, 1080.0 / bake_size.y)
		bake_size = Vector2i(Vector2(bake_size) * s)
	if bake_size.x <= 0 or bake_size.y <= 0:
		return

	_bake_viewport = SubViewport.new()
	_bake_viewport.size = bake_size
	_bake_viewport.transparent_bg = true
	_bake_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(_bake_viewport)

	_bake_rect = TextureRect.new()
	# 只有带 mipmap 的源纹理才能让 shader 的 textureLod 拿到低分辨率层
	_bake_rect.texture = _get_mip_source(_cover_key)
	if _bake_rect.texture == null:
		_bake_rect.texture = _cover_texture
	_bake_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_bake_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_bake_rect.position = Vector2.ZERO
	_bake_rect.size = Vector2(bake_size)
	_bake_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bake_viewport.add_child(_bake_rect)

	var mat := ShaderMaterial.new()
	mat.shader = load(COVER_BLUR_SHADER)
	mat.set_shader_parameter("style", style)
	mat.set_shader_parameter("blur_strength", clampf(blur, 0.0, 1.0))
	_bake_rect.material = mat

	await RenderingServer.frame_post_draw

	if my_id != _bake_id or _bake_viewport == null:
		return
	_set_texture(_bake_viewport.get_texture(), TextureRect.STRETCH_KEEP_ASPECT_COVERED, CanvasItem.TEXTURE_FILTER_LINEAR)
	_baked_key = _cover_key
	_baked_blur = blur
	_baked_style = style

func _discard_bake() -> void:
	if _bake_viewport:
		var baked_tex := _bake_viewport.get_texture()
		_bake_viewport.queue_free()
		_bake_viewport = null
		_bake_rect = null
		_bake_id += 1
		# 纹理还指着刚销毁的 ViewportTexture 时立刻换成有效纹理。
		# 死纹理的采样兜底是白色，配上暗化层就是一片灰（退出打歌页时肉眼可见）。
		if texture == baked_tex:
			if _cover_texture != null:
				_set_texture(_cover_texture, TextureRect.STRETCH_KEEP_ASPECT_COVERED, CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS)
				_ensure_mipmaps(_cover_texture)
			else:
				_activate_default_gradient()
	# SubViewport 释放后 ViewportTexture 失效，不再可复用
	_baked_key = ""
	_baked_blur = -1.0
	_baked_style = -1

# ============ 工具 ============

func _parse_stretch(mode: String) -> TextureRect.StretchMode:
	match mode:
		"scale": return TextureRect.STRETCH_SCALE
		"tile": return TextureRect.STRETCH_TILE
		"fit": return TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		"center": return TextureRect.STRETCH_KEEP_CENTERED
		"keep": return TextureRect.STRETCH_KEEP
	return TextureRect.STRETCH_KEEP_ASPECT_COVERED
