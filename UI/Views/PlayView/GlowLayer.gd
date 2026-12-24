extends Control
class_name GlowLayer

## NoteBatchDrawer 的光效子层
## 使用加色混合（BLEND_MODE_ADD）绘制 glow 纹理：中心点模式用径向纹理，其余模式用
## NoteGlowBaker 预烘的部件轮廓 mask
## 直接读父节点 NoteBatchDrawer 的字段，避免数据同步开销

# 基准光效 quad 相对音符尺寸的倍数：屏幕空间 σ 按该倍率换算，
# 实际 quad 大小再按当前发光尺寸放大，保证 3σ 光晕完整落在 quad 内。
const GLOW_REF_QUAD_SCALE := 1.6

## 按发光尺寸计算光效 quad 相对 max(音符宽, 高) 的倍数（运行时与预览共用）：
## 音符轮廓半宽 + 3σ 所需的总边长。
static func quad_scale_for_size(glow_size: float) -> float:
	var sigma_note: float = 0.6 + clampf(glow_size, 1.0, 30.0) * (1.5 - 0.6) / 30.0
	return 1.0 + GLOW_REF_QUAD_SCALE * sigma_note

# _draw 遍历用：复用常量，避免每帧分配 [Block, Slide] 数组字面量
const _BLOCK_SLIDE_TYPES: Array = [FlowNote.NoteType.Block, FlowNote.NoteType.Slide]

var _drawer: NoteBatchDrawer = null

func _draw() -> void:
	if _drawer == null:
		return
	var glow_tex: Texture2D = _drawer._glow_tex
	var mask_tex: Texture2D = _drawer._glow_mask_tex
	if glow_tex == null and mask_tex == null:
		return
	var buckets = _drawer._note_buckets
	if buckets == null or buckets.is_empty():
		return

	var view_h = _drawer._viewport_height
	var top_limit = -_drawer._cull_margin_top
	var bottom_limit = view_h + _drawer._cull_margin_bottom
	var note_width = _drawer._note_width
	var glow_intensity = _drawer._glow_intensity
	var use_mask: bool = _drawer._glow_mode != 0 and mask_tex != null
	var part_regions: Array = _drawer._glow_part_regions
	var quad_scale: float = _drawer.get_glow_quad_scale()

	# 平行数组宿主引用（经 drawer 注入的 FlowArea，读 _rt_* 取运行态）
	var fa = _drawer.flow_area
	if fa == null:
		return
	var flags: PackedByteArray = fa._rt_flags
	var rt_cx: PackedFloat32Array = fa._rt_cx
	var rt_cy: PackedFloat32Array = fa._rt_cy
	var rt_half: PackedFloat32Array = fa._rt_half
	var rt_head_cy: PackedFloat32Array = fa._rt_head_cy
	var rt_head_half: PackedFloat32Array = fa._rt_head_half
	var rt_tail_cy: PackedFloat32Array = fa._rt_tail_cy
	var rt_tail_half: PackedFloat32Array = fa._rt_tail_half
	var REMOVED: int = fa.F_REMOVED

	# 只跳过已移除音符：Long 被按住时 is_judged=true 但仍需显示光效
	# 分桶遍历：Block/Slide 一遍 + Long 一遍（桶元素为 seq 索引）

	# Block/Slide：每音符一个与音符尺寸一致的方形光效
	for type_key in _BLOCK_SLIDE_TYPES:
		var type_bucket: Dictionary = buckets[type_key]  # set_notes_source 后三级键必存在
		var type_region: Rect2 = Rect2()
		if use_mask:
			var part_index: int = 0 if type_key == FlowNote.NoteType.Block else 1
			type_region = part_regions[part_index]
		var type_use_mask: bool = type_region.size.x > 0.0
		for color_key in type_bucket:
			# 同色桶共用同一 modulate（桶键即音符颜色），逐音符构造 Color 是纯浪费
			var glow_modulate := Color(color_key.r, color_key.g, color_key.b, color_key.a * glow_intensity)
			for note_index in type_bucket[color_key]:
				if flags[note_index] & REMOVED:
					continue
				var cy = rt_cy[note_index]
				var half_h = rt_half[note_index]
				if cy + half_h < top_limit or cy - half_h > bottom_limit:
					continue
				# 方形光效矩形：取音符宽高较大值 × 动态 quad 倍率，避免方形纹理被非均匀拉伸
				var note_height = half_h * 2.0
				var glow_size = maxf(note_width, note_height) * quad_scale
				var rect = Rect2(rt_cx[note_index] - glow_size * 0.5, cy - glow_size * 0.5, glow_size, glow_size)
				if type_use_mask:
					draw_texture_rect_region(mask_tex, rect, type_region, glow_modulate)
				elif glow_tex != null:
					# 强度只乘 alpha 通道：加色混合按 src.rgb * src.a 计算，若 RGB 和 alpha 都乘强度会被平方
					draw_texture_rect(glow_tex, rect, false, glow_modulate)

	# Long：头尾各一个与 Block/Slide 相同的方形光效
	var long_bucket: Dictionary = buckets[FlowNote.NoteType.Long]
	var head_region: Rect2 = part_regions[2] if use_mask else Rect2()
	var tail_region: Rect2 = part_regions[4] if use_mask else Rect2()
	var head_use_mask: bool = head_region.size.x > 0.0
	var tail_use_mask: bool = tail_region.size.x > 0.0
	for color_key in long_bucket:
		var glow_modulate := Color(color_key.r, color_key.g, color_key.b, color_key.a * glow_intensity)
		for note_index in long_bucket[color_key]:
			if flags[note_index] & REMOVED:
				continue
			var cx : float = rt_cx[note_index]
			# head 光效
			var head_cy: float = rt_head_cy[note_index]
			var head_half: float = rt_head_half[note_index]
			if head_cy + head_half >= top_limit and head_cy - head_half <= bottom_limit:
				var head_glow := maxf(note_width, head_half * 2.0) * quad_scale
				var head_rect := Rect2(cx - head_glow * 0.5, head_cy - head_glow * 0.5, head_glow, head_glow)
				if head_use_mask:
					draw_texture_rect_region(mask_tex, head_rect, head_region, glow_modulate)
				elif glow_tex != null:
					draw_texture_rect(glow_tex, head_rect, false, glow_modulate)
			# tail 光效
			var tail_cy: float = rt_tail_cy[note_index]
			var tail_half: float = rt_tail_half[note_index]
			if tail_cy + tail_half >= top_limit and tail_cy - tail_half <= bottom_limit:
				var tail_glow := maxf(note_width, tail_half * 2.0) * quad_scale
				var tail_rect := Rect2(cx - tail_glow * 0.5, tail_cy - tail_glow * 0.5, tail_glow, tail_glow)
				if tail_use_mask:
					draw_texture_rect_region(mask_tex, tail_rect, tail_region, glow_modulate)
				elif glow_tex != null:
					draw_texture_rect(glow_tex, tail_rect, false, glow_modulate)
