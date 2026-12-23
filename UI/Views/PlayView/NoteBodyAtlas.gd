extends RefCounted
class_name NoteBodyAtlas

## 上色音符本体图集：把每个部件的 base 与 core（按音符颜色着色）合成为一层贴图，
## 再按与 NoteSkinAtlas 相同的行打包规则烘焙到单张上限 1024 的纹理。
## 运行时每个音符部件只需一次绘制（不再分 base/core 两层），图集面积也更小。
## 仅在每组部件颜色唯一时构建；存在多套颜色（如键盘模式交替轨道色）时由调用方回退 NoteSkinAtlas。

const MAX_SIZE := 1024
const PADDING := 2
const MIN_SCALE := 0.05
const PACK_ATTEMPTS := 12

const PART_KEYS: Array[String] = ["short", "instant", "long_b", "long_f", "long_t"]

var texture: Texture2D = null
var regions: Dictionary = {}
var orig_sizes: Dictionary = {}
var empty_region: Rect2 = Rect2()


## textures: 逻辑键 -> Texture2D（键名与 NoteSkinAtlas.KEYS 一致）；
## part_colors: 部件键（PART_KEYS）-> 该部件唯一颜色；缺失颜色的部件按不透明白色处理。
## 没有可合成贴图或打包失败时返回 null。
static func build(textures: Dictionary, part_colors: Dictionary) -> NoteBodyAtlas:
	var atlas := NoteBodyAtlas.new()
	var bake := NoteBake.new()
	var items: Array = []
	var total_area: float = 0.0
	var max_edge: int = 0
	for part_key in PART_KEYS:
		var base_tex: Texture2D = textures.get(part_key, null) as Texture2D
		var core_key: String = part_key + "_core"
		var core_tex: Texture2D = textures.get(core_key, null) as Texture2D
		var has_base: bool = base_tex != null and base_tex.get_width() > 0 and base_tex.get_height() > 0
		var has_core: bool = core_tex != null and core_tex.get_width() > 0 and core_tex.get_height() > 0
		if has_base:
			atlas.orig_sizes[part_key] = Vector2(float(base_tex.get_width()), float(base_tex.get_height()))
		if has_core:
			atlas.orig_sizes[core_key] = Vector2(float(core_tex.get_width()), float(core_tex.get_height()))
		if not has_base and not has_core:
			continue
		var color: Color = part_colors.get(part_key, Color.WHITE)
		var img: Image = bake.ComposeColored(base_tex if has_base else null, core_tex if has_core else null, color)
		if img == null or img.is_empty():
			return null
		var w: int = img.get_width()
		var h: int = img.get_height()
		items.append({"key": part_key, "img": img, "w": w, "h": h})
		total_area += float(w * h)
		max_edge = maxi(max_edge, maxi(w, h))

	if items.is_empty():
		return null

	# 按高度降序行打包，减少边角浪费
	items.sort_custom(func(a, b): return int(a["h"]) > int(b["h"]))

	var placements: Dictionary = {}
	var canvas_w := 1
	var atlas_h := 1
	var limit := float(MAX_SIZE - PADDING * 2)
	var max_scale := 1.0
	if max_edge > 0 and float(max_edge) > limit:
		max_scale = limit / float(max_edge)
	if total_area > 0.0:
		max_scale = minf(max_scale, limit / sqrt(total_area))
	max_scale = maxf(max_scale, MIN_SCALE)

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
	for item in items:
		var rect: Rect2i = placements[item["key"]]
		var img: Image = (item["img"] as Image).duplicate()
		if img.is_compressed() and img.decompress() != OK:
			return null
		if img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)
		if img.get_format() != Image.FORMAT_RGBA8:
			return null
		var w: int = rect.size.x
		var h: int = rect.size.y
		if img.get_width() != w or img.get_height() != h:
			img = bake.ResizePremultiplied(img, w, h)
			if img == null or img.is_empty():
				return null
		var px: int = rect.position.x
		var py: int = rect.position.y
		canvas.blit_rect(img, Rect2i(0, 0, w, h), Vector2i(px, py))
		# 边缘外扩 1 像素，线性过滤子区域边界时取到外侧与整图一致
		canvas.blit_rect(img.get_region(Rect2i(0, 0, w, 1)), Rect2i(0, 0, w, 1), Vector2i(px, py - 1))
		canvas.blit_rect(img.get_region(Rect2i(0, h - 1, w, 1)), Rect2i(0, 0, w, 1), Vector2i(px, py + h))
		canvas.blit_rect(img.get_region(Rect2i(0, 0, 1, h)), Rect2i(0, 0, 1, h), Vector2i(px - 1, py))
		canvas.blit_rect(img.get_region(Rect2i(w - 1, 0, 1, h)), Rect2i(0, 0, 1, h), Vector2i(px + w, py))
		canvas.set_pixel(px - 1, py - 1, img.get_pixel(0, 0))
		canvas.set_pixel(px + w, py - 1, img.get_pixel(w - 1, 0))
		canvas.set_pixel(px - 1, py + h, img.get_pixel(0, h - 1))
		canvas.set_pixel(px + w, py + h, img.get_pixel(w - 1, h - 1))
		atlas.regions[item["key"]] = Rect2(rect)

	for part_key in PART_KEYS:
		if not atlas.regions.has(part_key):
			atlas.regions[part_key] = atlas.empty_region

	atlas.texture = ImageTexture.create_from_image(canvas)
	if atlas.texture == null:
		return null
	return atlas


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


func get_orig_size(key: String) -> Vector2:
	return orig_sizes.get(key, Vector2.ZERO)
