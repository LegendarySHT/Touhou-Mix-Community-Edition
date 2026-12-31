## 图片辅助工具
## 提供不依赖扩展名匹配的稳健文件加载，以及外部图片（封面/头像）的显存优化
class_name ImageUtil
extends RefCounted

## 按文件内容加载图片：优先读文件头选择解码器，扩展名只作辅助。
## 避免“PNG 内容命名为 .jpg”时 Image.load_from_file 先按扩展名解码并输出引擎错误。
## 线程安全（load_*_from_buffer 均为纯解码操作）
static func load_image_file(path: String) -> Image:
	if path.is_empty() or not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.is_empty():
		return null
	var image := decode_image_buffer(bytes)
	if image != null:
		return image
	# 已知格式签名但解码失败（截断/损坏）不再交给 Godot 兜底，避免 libjpeg 对残缺文件刷警告
	if is_supported_image_bytes(bytes):
		return null
	# 极少数签名不在支持列表里的格式（如 BMP/TGA）再交给 Godot 兜底
	return Image.load_from_file(path)

## 检查图片字节是否完整（防止截断的下载/半写入文件被当作有效图片使用或缓存）。
## 只做文件尾完整性判断，不重新解码；支持 png / jpg / webp / svg。
static func is_complete_image_bytes(bytes: PackedByteArray) -> bool:
	if bytes.is_empty():
		return false
	if _has_png_signature(bytes):
		return _png_has_iend(bytes)
	if _has_jpeg_signature(bytes):
		return _jpeg_has_eoi(bytes)
	if _has_webp_signature(bytes):
		return _webp_size_complete(bytes)
	if _has_svg_signature(bytes):
		return bytes.get_string_from_utf8().find("</svg>") != -1
	return false

static func _png_has_iend(bytes: PackedByteArray) -> bool:
	var size := bytes.size()
	if size < 12:
		return false
	var off := size - 8
	return bytes[off] == 0x49 and bytes[off + 1] == 0x45 \
		and bytes[off + 2] == 0x4E and bytes[off + 3] == 0x44

static func _jpeg_has_eoi(bytes: PackedByteArray) -> bool:
	var i := bytes.size() - 1
	# 跳过文件尾可能存在的空白/零填充
	while i >= 0 and (bytes[i] == 0x00 or bytes[i] == 0x0A or bytes[i] == 0x0D or bytes[i] == 0x20):
		i -= 1
	return i >= 1 and bytes[i - 1] == 0xFF and bytes[i] == 0xD9

static func _webp_size_complete(bytes: PackedByteArray) -> bool:
	if bytes.size() < 12:
		return false
	var riff_size := int(bytes[4]) | (int(bytes[5]) << 8) | (int(bytes[6]) << 16) | (int(bytes[7]) << 24)
	return riff_size >= 4 and bytes.size() >= riff_size + 8

## 按文件签名选择唯一解码器；用错误解码器探测会触发 Godot 引擎错误日志
## 线程安全（纯解码操作）
static func decode_image_buffer(bytes: PackedByteArray) -> Image:
	if bytes.is_empty():
		return null
	if not is_complete_image_bytes(bytes):
		return null
	var image := Image.new()
	var decode_error := ERR_FILE_UNRECOGNIZED
	if _has_png_signature(bytes):
		decode_error = image.load_png_from_buffer(bytes)
	elif _has_jpeg_signature(bytes):
		decode_error = image.load_jpg_from_buffer(bytes)
	elif _has_webp_signature(bytes):
		decode_error = image.load_webp_from_buffer(bytes)
	elif _has_svg_signature(bytes):
		decode_error = image.load_svg_from_buffer(bytes)
	if decode_error != OK:
		return null
	return image

## 文件头是否落在 decode_image_buffer 覆盖的格式内。
## 供调用方判断「解码失败是文件损坏还是格式不在支持列表」，后一种情况可交给引擎兜底。
static func is_supported_image_bytes(bytes: PackedByteArray) -> bool:
	if bytes.is_empty():
		return false
	return _has_png_signature(bytes) or _has_jpeg_signature(bytes) \
		or _has_webp_signature(bytes) or _has_svg_signature(bytes)

## SVG 是文本 XML：只检查文件头是否含 <svg 根节点，避免整文件转字符串
static func _has_svg_signature(bytes: PackedByteArray) -> bool:
	var head := bytes.slice(0, mini(bytes.size(), 1024)).get_string_from_utf8()
	return head.find("<svg") != -1

## 是否已探测过显示格式（后台线程只看结果，不做探测）
static var _probed := false
## 显示纹理的目标格式；-1 表示不转换（拿不到 RenderingDevice 时保持原格式）
static var _display_format: int = -1

## 探测 GPU 可采样的 16 位格式（仅主线程调用）
## 部分移动 GPU 的 B5G6R5 缺少采样特性，直接用它建纹理会得到空 RID、封面白屏；
## 因此按 RGB565 → RGBA4444 → RGBA8 的顺序选择实际可用的格式。
static func _probe_display_format() -> int:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		# 兼容渲染器没有 RenderingDevice，无法探测；保持解码后的原格式即可显示
		return -1
	# usage 与 ImageTexture 创建时保持一致，探测结果才与引擎校验相符
	var usage := RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	if rd.texture_is_format_supported_for_usage(RenderingDevice.DATA_FORMAT_B5G6R5_UNORM_PACK16, usage):
		return Image.FORMAT_RGB565
	if rd.texture_is_format_supported_for_usage(RenderingDevice.DATA_FORMAT_B4G4R4A4_UNORM_PACK16, usage):
		return Image.FORMAT_RGBA4444
	return Image.FORMAT_RGBA8

## 取显示纹理格式：主线程首次调用时探测并缓存，后台线程只读缓存
static func get_display_format() -> int:
	if not _probed and Thread.is_main_thread():
		_display_format = _probe_display_format()
		_probed = true
	return _display_format

## 外部图片的显存优化（纯 CPU 操作，可在后台线程调用）：
## 导出模板只保留块压缩解码器，没有 ETC2/ASTC/S3TC 编码器，运行时无法生成压缩纹理；
## 封面和头像不需要透明通道，转成 GPU 可用的 16 位格式，显存约为 RGBA8 的 1/2。
## 不改变图片尺寸，避免缩放造成失真。
## 注：Godot 中 FORMAT_RGB565 的格式名沿用 "RGBA5551"，实际存储的是 16 位 RGB565。
static func prepare_display_image(image: Image) -> Image:
	if image == null or image.is_empty() or image.is_compressed():
		return image
	var format := get_display_format()
	if format == -1:
		return image
	if image.get_format() != format:
		image.convert(format)
	return image

## 加载文件并做显存优化（线程安全，供 CoverLoader 后台线程使用）
static func load_display_image(path: String) -> Image:
	return prepare_display_image(load_image_file(path))

## 创建显示用纹理（主线程）
static func create_display_texture(image: Image) -> Texture2D:
	if image == null or image.is_empty():
		return null
	var prepared := prepare_display_image(image)
	if prepared == null or prepared.is_empty():
		return null
	return ImageTexture.create_from_image(prepared)

## 路径 → 显示纹理（同步加载；大文件或主线程敏感场景请走 CoverLoader）
static func load_display_texture(path: String) -> Texture2D:
	return create_display_texture(load_image_file(path))

## 让 Image 具备 mipmap 链。压缩格式不能直接生成 mipmap，先解压。
## 返回 false 表示无法生成，调用方应回退到原纹理。
static func ensure_mipmaps(image: Image) -> bool:
	if image == null or image.is_empty():
		return false
	if image.has_mipmaps():
		return true
	if image.is_compressed() and image.decompress() != OK:
		return false
	return image.generate_mipmaps() == OK

static func _has_png_signature(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 8 \
		and bytes[0] == 0x89 and bytes[1] == 0x50 and bytes[2] == 0x4E and bytes[3] == 0x47 \
		and bytes[4] == 0x0D and bytes[5] == 0x0A and bytes[6] == 0x1A and bytes[7] == 0x0A

static func _has_jpeg_signature(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 3 and bytes[0] == 0xFF and bytes[1] == 0xD8 and bytes[2] == 0xFF

static func _has_webp_signature(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 12 \
		and bytes[0] == 0x52 and bytes[1] == 0x49 and bytes[2] == 0x46 and bytes[3] == 0x46 \
		and bytes[8] == 0x57 and bytes[9] == 0x45 and bytes[10] == 0x42 and bytes[11] == 0x50
