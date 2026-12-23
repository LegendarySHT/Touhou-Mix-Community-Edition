## TrackView 场景根（ViewBase）。
##
## 拆分原因：TrackView 的列表逻辑必须继承 BaseScrollList（ScrollContainer 分支），
## 而 GDScript 单继承让同一个脚本无法同时是 ViewBase。所以根 Control 只承载
## 「转场 + 主题转发 + 挂载层级」三件事，列表/播放逻辑仍在 PageContent 的 TrackView.gd。
##
## 转场动画写在根节点上：offset_transform_* 是 Control 原生属性（4.7），
## 作用在根节点上等价于原来的整页滑动，且淡入淡出覆盖整棵子树。
extends ViewBase

class_name TrackViewRoot

@onready var content: TrackView = %PageContent


func _on_view_ready() -> void:
	get_viewport().size_changed.connect(_apply_design_scale)
	_apply_design_scale.call_deferred()

## 按设计基准画布（1080 高）等比映射到当前逻辑视口，避免大倍率下整页溢出屏幕
func _apply_design_scale() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport_rect().size
	var k := ThemeMGR.get_design_scale(vp)
	# 本视图挂在 SkewC 下，设计画布取 SkewC 的逻辑尺寸除以当前缩放系数
	var parent_ctrl := get_parent_control()
	var design_size := ((parent_ctrl.size if parent_ctrl != null else vp) / k)
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 0.0
	anchor_bottom = 0.0
	offset_left = 0.0
	offset_top = 0.0
	offset_right = design_size.x
	offset_bottom = design_size.y
	offset_transform_enabled = true
	offset_transform_visual_only = false
	offset_transform_pivot = Vector2.ZERO
	offset_transform_pivot_ratio = Vector2.ZERO
	offset_transform_scale = Vector2(k, k)
	if content != null:
		content.custom_minimum_size = Vector2.ZERO
		var h_margin := clampf((design_size.x - 1600.0) * 0.5, 0.0, 30.0)
		content.offset_left = h_margin
		content.offset_right = -h_margin
		content.offset_top = 16.0
		content.offset_bottom = -16.0


## 主题转发给列表脚本（TrackView.gd 不再自行注册主题应用者）
func apply_theme() -> void:
	content.apply_theme()

## 整屏滑移距离：设计画布缩放后节点自身高度会按 1/k 放大，
## 转场位移要按父容器高度换算才是完整的一屏
func _slide_distance() -> float:
	var parent_ctrl := get_parent_control()
	if parent_ctrl != null and parent_ctrl.size.y > 0.0:
		return parent_ctrl.size.y
	return get_viewport_rect().size.y

## 入场：从整屏下方滑回 + 淡入（原 AnimationManager 的 Track_List 分支）
func _play_enter() -> Tween:
	content.scroll_vertical = 300
	var tw := AniMGR.animate_fade_in(self, 0.45, "track_in")
	offset_transform_enabled = true
	offset_transform_visual_only = false
	offset_transform_position_ratio = Vector2.ZERO
	offset_transform_position = Vector2(0, _slide_distance())
	AniMGR.animate_offset_to(self, Vector2.ZERO, 0.3, "track_pos")
	return tw

## 出场：淡出 + 整屏滑出
func _play_exit() -> Tween:
	offset_transform_enabled = true
	offset_transform_visual_only = false
	offset_transform_position_ratio = Vector2.ZERO
	offset_transform_position = Vector2.ZERO
	var tw := AniMGR.animate_fade_out(self, 0.3, "track_out")
	AniMGR.animate_offset_to(self, Vector2(0, _slide_distance()), 0.3, "track_pos")
	return tw
