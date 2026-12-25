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

# 绘制快照布局（与 C# FlowAreaCore 一致）
const SNAP_HEADER := 5
const REC_STRIDE := 18
const REC_COLOR := 2
const REC_CX := 7
const REC_CY := 8
const REC_HALF := 9
const REC_HEAD_CY := 10
const REC_HEAD_HALF := 11
const REC_TAIL_CY := 12
const REC_TAIL_HALF := 13

var _drawer: NoteBatchDrawer = null

func _draw() -> void:
	if _drawer == null:
		return
	var glow_tex: Texture2D = _drawer._glow_tex
	var mask_tex: Texture2D = _drawer._glow_mask_tex
	if glow_tex == null and mask_tex == null:
		return
	var fa = _drawer.flow_area
	if fa == null:
		return
	var snap: PackedFloat32Array = fa.fetch_draw_snapshot()
	if snap.size() < SNAP_HEADER:
		return
	var rec_count: int = int(snap[0])
	if rec_count <= 0:
		return
	var block_count: int = int(snap[1])
	var slide_count: int = int(snap[2])
	var long_count: int = int(snap[3])

	var view_h = _drawer._viewport_height
	var top_limit = -_drawer._cull_margin_top
	var bottom_limit = view_h + _drawer._cull_margin_bottom
	var note_width = _drawer._note_width
	var glow_intensity = _drawer._glow_intensity
	var use_mask: bool = _drawer._glow_mode != 0 and mask_tex != null
	var part_regions: Array = _drawer._glow_part_regions
	var quad_scale: float = _drawer.get_glow_quad_scale()

	# Block/Slide：每音符一个与音符尺寸一致的方形光效
	for type_idx in range(2):
		var group_start: int = 0
		var group_count: int = block_count
		var part_index: int = 0
		if type_idx == 1:
			group_start = block_count
			group_count = slide_count
			part_index = 1
		var region: Rect2 = part_regions[part_index] if use_mask else Rect2()
		var use_part_mask: bool = region.size.x > 0.0
		for k in range(group_count):
			var rec: int = SNAP_HEADER + (group_start + k) * REC_STRIDE
			var cy: float = snap[rec + REC_CY]
			var half_h: float = snap[rec + REC_HALF]
			if cy + half_h < top_limit or cy - half_h > bottom_limit:
				continue
			var c := Color(snap[rec + REC_COLOR], snap[rec + REC_COLOR + 1],
				snap[rec + REC_COLOR + 2], snap[rec + REC_COLOR + 3])
			var glow_modulate := Color(c.r, c.g, c.b, c.a * glow_intensity)
			_draw_glow_quad(glow_tex, mask_tex, use_part_mask, region,
				snap[rec + REC_CX], cy, half_h, note_width, quad_scale, glow_modulate)

	# Long：头尾各一个与 Block/Slide 相同的方形光效
	var long_start: int = block_count + slide_count
	var head_region: Rect2 = part_regions[2] if use_mask else Rect2()
	var tail_region: Rect2 = part_regions[4] if use_mask else Rect2()
	var head_use_mask: bool = head_region.size.x > 0.0
	var tail_use_mask: bool = tail_region.size.x > 0.0
	for k in range(long_count):
		var rec: int = SNAP_HEADER + (long_start + k) * REC_STRIDE
		var cx: float = snap[rec + REC_CX]
		var c := Color(snap[rec + REC_COLOR], snap[rec + REC_COLOR + 1],
			snap[rec + REC_COLOR + 2], snap[rec + REC_COLOR + 3])
		var glow_modulate := Color(c.r, c.g, c.b, c.a * glow_intensity)
		var head_cy: float = snap[rec + REC_HEAD_CY]
		var head_half: float = snap[rec + REC_HEAD_HALF]
		if head_cy + head_half >= top_limit and head_cy - head_half <= bottom_limit:
			_draw_glow_quad(glow_tex, mask_tex, head_use_mask, head_region,
				cx, head_cy, head_half, note_width, quad_scale, glow_modulate)
		var tail_cy: float = snap[rec + REC_TAIL_CY]
		var tail_half: float = snap[rec + REC_TAIL_HALF]
		if tail_cy + tail_half >= top_limit and tail_cy - tail_half <= bottom_limit:
			_draw_glow_quad(glow_tex, mask_tex, tail_use_mask, tail_region,
				cx, tail_cy, tail_half, note_width, quad_scale, glow_modulate)

## 绘制单个方形光效：取音符宽高较大值 × 动态 quad 倍率，避免方形纹理被非均匀拉伸
func _draw_glow_quad(glow_tex: Texture2D, mask_tex: Texture2D, use_mask: bool, region: Rect2,
		cx: float, cy: float, half_h: float, note_width: float, quad_scale: float, draw_modulate: Color) -> void:
	var glow_size: float = maxf(note_width, half_h * 2.0) * quad_scale
	var rect := Rect2(cx - glow_size * 0.5, cy - glow_size * 0.5, glow_size, glow_size)
	if use_mask:
		draw_texture_rect_region(mask_tex, rect, region, draw_modulate)
	elif glow_tex != null:
		# 强度只乘 alpha 通道：加色混合按 src.rgb * src.a 计算，若 RGB 和 alpha 都乘强度会被平方
		draw_texture_rect(glow_tex, rect, false, draw_modulate)
