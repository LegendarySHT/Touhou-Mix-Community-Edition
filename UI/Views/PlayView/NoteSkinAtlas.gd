extends RefCounted
class_name NoteSkinAtlas

## 音符皮肤图集：把一套皮肤的全部 base/core 贴图一次性烘焙进单张固定上限的纹理。
## 运行时所有音符绘制共用这一张纹理，Godot 2D 合批按纹理切分，因此整屏音符
## （含 base/core 双层、Long 各部件与 repeat 分条）落在同一个绘制批次内。
## 图集条目保留原始尺寸（等比烘焙，超限时才整体等比缩小），保证半高、
## body repeat 周期与 stretch 映射比例与未烘焙时一致。

# 固定画布上限：RGBA8 约 4MB，按原始比例烘焙到屏幕所需分辨率即可
const MAX_SIZE := 1024
const PADDING := 2
const MIN_SCALE := 0.05
const PACK_ATTEMPTS := 12

const KEYS: Array[String] = [
	"short", "short_core", "instant", "instant_core",
	"long_b", "long_b_core", "long_f", "long_f_core",
	"long_t", "long_t_core",
]

var texture: Texture2D = null
var regions: Dictionary = {}
var orig_sizes: Dictionary = {}
# 缺失/烘焙条目的透明取样点，构建时按实际画布尺寸定位
var empty_region: Rect2 = Rect2(MAX_SIZE - 1, 0, 1, 1)


## 从逻辑键 -> Texture2D 字典构建图集。
## 缺失的贴图键以透明占位处理；已有贴图读取或转换失败时返回 null，由调用方回退原图绘制。
static func build(textures: Dictionary) -> NoteSkinAtlas:
	var atlas := NoteSkinAtlas.new()
	var items: Array = []
	var total_area: float = 0.0
	var max_edge: int = 0
	for key in KEYS:
		var tex: Texture2D = textures.get(key, null) as Texture2D
		if tex == null or tex.get_width() <= 0 or tex.get_height() <= 0:
			continue
		var w: int = tex.get_width()
		var h: int = tex.get_height()
		atlas.orig_sizes[key] = Vector2(float(w), float(h))
		items.append({"key": key, "tex": tex, "w": w, "h": h})
		total_area += float(w * h)
		max_edge = maxi(max_edge, maxi(w, h))

	# 按高度降序行打包，减少边角浪费
	items.sort_custom(func(a, b): return int(a["h"]) > int(b["h"]))

	var placements: Dictionary = {}
	var canvas_w := 1
	var atlas_h := 1
	if not items.is_empty():
		var limit := float(MAX_SIZE - PADDING * 2)
		var max_scale := 1.0
		if max_edge > 0 and float(max_edge) > limit:
			max_scale = limit / float(max_edge)
		if total_area > 0.0:
			max_scale = minf(max_scale, limit / sqrt(total_area))
		max_scale = maxf(max_scale, MIN_SCALE)

		# 二分查找可装下的最大等比缩放；仍放不下时构建失败
		var packed := _pack(items, max_scale)
		var best_scale := 0.0
		if packed["fits"]:
			best_scale = max_scale
		else:
			var high := max_scale
			for _i in range(PACK_ATTEMPTS):
				var mid := (best_scale + high) * 0.5
				if mid < MIN_SCALE:
					break
				if _pack(items, mid)["fits"]:
					best_scale = mid
				else:
					high = mid
			packed = _pack(items, best_scale) if best_scale >= MIN_SCALE else {"fits": false}
		if not packed["fits"]:
			return null
		placements = packed["placements"]
		canvas_w = int(packed["width"])
		atlas_h = int(packed["height"])

	var canvas := Image.create(canvas_w, atlas_h, false, Image.FORMAT_RGBA8)
	canvas.fill(Color(0, 0, 0, 0))
	atlas.empty_region = Rect2(canvas_w - 1, 0, 1, 1)
	for item in items:
		var rect: Rect2i = placements[item["key"]]
		var src_tex: Texture2D = item["tex"]
		var img: Image = src_tex.get_image()
		if img == null or img.is_empty():
			return null
		img = img.duplicate()
		if img.is_compressed() and img.decompress() != OK:
			return null
		if img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)
		if img.get_format() != Image.FORMAT_RGBA8:
			return null
		var w: int = rect.size.x
		var h: int = rect.size.y
		if img.get_width() != w or img.get_height() != h:
			img.resize(w, h, Image.INTERPOLATE_BILINEAR)
		var px: int = rect.position.x
		var py: int = rect.position.y
		canvas.blit_rect(img, Rect2i(0, 0, w, h), Vector2i(px, py))
		# 边缘外扩 1 像素：线性过滤在子区域边界取到外侧时与整图采样一致，避免边缘变淡
		canvas.blit_rect(img.get_region(Rect2i(0, 0, w, 1)), Rect2i(0, 0, w, 1), Vector2i(px, py - 1))
		canvas.blit_rect(img.get_region(Rect2i(0, h - 1, w, 1)), Rect2i(0, 0, w, 1), Vector2i(px, py + h))
		canvas.blit_rect(img.get_region(Rect2i(0, 0, 1, h)), Rect2i(0, 0, 1, h), Vector2i(px - 1, py))
		canvas.blit_rect(img.get_region(Rect2i(w - 1, 0, 1, h)), Rect2i(0, 0, 1, h), Vector2i(px + w, py))
		canvas.set_pixel(px - 1, py - 1, img.get_pixel(0, 0))
		canvas.set_pixel(px + w, py - 1, img.get_pixel(w - 1, 0))
		canvas.set_pixel(px - 1, py + h, img.get_pixel(0, h - 1))
		canvas.set_pixel(px + w, py + h, img.get_pixel(w - 1, h - 1))
		atlas.regions[item["key"]] = Rect2(rect)

	# 未提供或未烘焙的键指向右上角保留的透明像素
	for key in KEYS:
		if not atlas.regions.has(key):
			atlas.regions[key] = atlas.empty_region

	atlas.texture = ImageTexture.create_from_image(canvas)
	if atlas.texture == null:
		return null
	return atlas


## 行打包：按给定缩放计算放置矩形，同时校验放置区及 1 像素外扩均落在画布内。
## 返回 {fits, placements, width, height}，width/height 为实际使用的画布尺寸（含边距）。
static func _pack(items: Array, scale: float) -> Dictionary:
	var placements: Dictionary = {}
	var cursor_x := PADDING
	var cursor_y := PADDING
	var row_h := 0
	var used_w := PADDING
	for item in items:
		var w := maxi(1, int(round(float(item["w"]) * scale)))
		var h := maxi(1, int(round(float(item["h"]) * scale)))
		if w + PADDING * 2 > MAX_SIZE or h + PADDING * 2 > MAX_SIZE:
			return {"fits": false}
		if cursor_x + w > MAX_SIZE - PADDING:
			cursor_x = PADDING
			cursor_y += row_h + PADDING
			row_h = 0
		var x := cursor_x
		var y := cursor_y
		if x < 1 or y < 1 or x + w + 1 > MAX_SIZE or y + h + 1 > MAX_SIZE:
			return {"fits": false}
		placements[item["key"]] = Rect2i(x, y, w, h)
		cursor_x += w + PADDING
		row_h = maxi(row_h, h)
		used_w = maxi(used_w, cursor_x)
	var height := cursor_y + row_h + 1
	if height > MAX_SIZE:
		return {"fits": false}
	return {
		"fits": true,
		"placements": placements,
		"width": mini(MAX_SIZE, used_w),
		"height": height,
	}


func get_region(key: String) -> Rect2:
	return regions.get(key, empty_region)


## 原始贴图尺寸；缺失的键返回 Vector2.ZERO（绘制器据此回退默认半高/周期）
func get_orig_size(key: String) -> Vector2:
	return orig_sizes.get(key, Vector2.ZERO)
