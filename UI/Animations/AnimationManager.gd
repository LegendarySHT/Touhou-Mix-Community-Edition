## 动画管理器
## 统一管理项目中的动画和Tween，避免重复创建和内存泄漏
extends Node

class_name AnimationManager

## 预定义的动画时长
const DURATION_QUICK = 0.2
const DURATION_NORMAL = 0.3
const DURATION_SLOW = 0.5

## 预定义的缓动方式
const EASING_STANDARD = Tween.EASE_OUT
const EASING_SMOOTH = Tween.EASE_IN_OUT
const EASING_SHARP = Tween.EASE_IN

## 所有活跃Tween的集合（用于统一管理）
var active_tweens: Dictionary[String, Tween] = {}

## Tween计数器（为每个Tween生成唯一ID）
var tween_counter: int = 0

# 场景退出信号
signal scene_transition_fin

var _current_transition_version: int = -1

func _ready() -> void:
	add_to_group("singleton")

	# 连接场景退出信号
	var UI: UIStateManager = UiStatMGR
	if UI:
		UI.state_changed.connect(_scene_transition_exit)
		#UI.state_entering.connect(_scene_transition_enter)

## 创建位置动画
func animate_position(target: Node, to_pos: Vector2, duration: float = DURATION_NORMAL, 
					  tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "position", to_pos, duration)
	return tween

## 把按 1920×1080 设计基准编写的像素位移换算到当前视口：不同 UI 缩放档位下占屏比例一致
func design_offset(offset: Vector2) -> Vector2:
	return offset * ThemeMGR.get_design_scale(get_viewport().get_visible_rect().size)

## 节点在画面中的水平包围范围 [min_x, max_x]（忽略节点自身 offset_transform）
## 适用节点位于 SkewC / Main 等无缩放坐标空间，父级可能带 15° 倾斜
func _screen_bounds_x(node: Control) -> Vector2:
	var parent := node.get_parent() as CanvasItem
	var xf := parent.get_global_transform()
	var min_x := INF
	var max_x := -INF
	for corner: Vector2 in [Vector2.ZERO, Vector2(node.size.x, 0.0), Vector2(0.0, node.size.y), node.size]:
		var sx: float = (xf * (node.position + corner)).x
		min_x = minf(min_x, sx)
		max_x = maxf(max_x, sx)
	return Vector2(min_x, max_x)

## 让节点整体停靠到画面左侧之外的位移（从静止位算起）
func offscreen_left_offset(node: Control, margin: float = 40.0) -> Vector2:
	return Vector2(-(_screen_bounds_x(node).y + margin), 0.0)

## 让节点整体停靠到画面右侧之外的位移（从静止位算起）
func offscreen_right_offset(node: Control, margin: float = 40.0) -> Vector2:
	var vp := get_viewport().get_visible_rect().size
	return Vector2(vp.x - _screen_bounds_x(node).x + margin, 0.0)

## 列表项水平滑动动画
var out_item_idx: int = -1
func animate_list_item_horizontal(target: BaseScrollList, center_index: int, horizon_delta: int, tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)

	var nodes := _list_item_transition_nodes(target, center_index)
	var touched := false
	for tag in nodes:
		if tag == null or not is_instance_valid(tag):
			continue
		tween.tween_property(tag, "offset_transform_position:x", horizon_delta, 0.05)
		touched = true
	# 列表为空 / 范围无子项时没有任何补间：直接收掉，避免空 Tween 报错
	if not touched:
		tween.kill()
		return null
	return tween

## 转场横向滑动作用的列表项节点：普通列表取容器子项，虚拟列表取当前窗口内绑定的池项
func _list_item_transition_nodes(target: BaseScrollList, center_index: int) -> Array:
	var nodes: Array = []
	if target == null or not is_instance_valid(target):
		return nodes
	var container: Container = target.container
	if container != null:
		var range_left := maxi(center_index - 3, 0)
		var range_right := mini(center_index + 10, container.get_child_count())
		for i in range(range_left, range_right):
			nodes.append(container.get_child(i))
	elif target.has_method("get_transition_nodes"):
		nodes = target.call("get_transition_nodes", center_index)
	return nodes

## 创建透明度动画
func animate_modulate(target: Node, to_color: Color, duration: float = DURATION_NORMAL,
					  tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "modulate", to_color, duration)
	return tween

## 创建缩放动画
func animate_scale(target: Node, to_scale: Vector2, duration: float = DURATION_NORMAL,
				   tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "scale", to_scale, duration)
	return tween

## 创建旋转动画
func animate_rotation(target: Node, to_rotation: float, duration: float = DURATION_NORMAL,
					  tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "rotation", to_rotation, duration)
	return tween

## 创建大小动画（仅Control节点）
func animate_size(target: Control, to_size: Vector2, duration: float = DURATION_NORMAL,
				  tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "size", to_size, duration)
	return tween

## 创建淡入效果
func animate_fade_in(target: Node, duration: float = DURATION_NORMAL,
					 tween_id: String = "") -> Tween:
	if not is_instance_valid(target):
		return null
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	if not target.visible:
		target.visible = true
	ServiceHub.textScroll.resume_page(target)

	target.modulate.a = 0.0
	tween.tween_property(target, "modulate:a", 1.0, duration)
	return tween

## 创建淡出效果
func animate_fade_out(target: Node, duration: float = DURATION_NORMAL,
					  tween_id: String = "") -> Tween:
	if not is_instance_valid(target):
		return null
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "modulate:a", 0.0, duration)
	tween.finished.connect(func() -> void:
		if is_instance_valid(target):
			target.visible = false
			ServiceHub.textScroll.suspend_page(target)
	)
	return tween

## 创建菜单展开动画
func animate_menu_expand(target: Control, target_height: float, 
						duration: float = DURATION_NORMAL,
						tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_SMOOTH)
	tween.set_trans(Tween.TRANS_BACK)
	tween.tween_property(target, "custom_minimum_size:y", target_height, duration)
	return tween

## 创建菜单收起动画
func animate_menu_collapse(target: Control, duration: float = DURATION_NORMAL,
						   tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_SMOOTH)
	tween.set_trans(Tween.TRANS_BACK)
	tween.tween_property(target, "custom_minimum_size:y", 0, duration)
	return tween

## 创建弹跳动画
func animate_bounce(target: Node, from_pos: Vector2, to_pos: Vector2,
					duration: float = DURATION_NORMAL,
					tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(Tween.EASE_OUT)
	tween.set_trans(Tween.TRANS_BOUNCE)
	target.position = from_pos
	tween.tween_property(target, "position", to_pos, duration)
	return tween

## 创建脉冲效果
func animate_pulse(target: Node, min_scale: float = 0.9, max_scale: float = 1.0,
				   duration: float = DURATION_QUICK,
				   tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "scale", Vector2(max_scale, max_scale), duration / 2.0)
	tween.tween_property(target, "scale", Vector2(min_scale, min_scale), duration / 2.0)
	return tween

func animate_offset_to(target: Node, to_offset: Vector2, duration: float = DURATION_NORMAL,
					   tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	target.offset_transform_visual_only = false
	tween.tween_property(target, "offset_transform_position", to_offset, duration)
	return tween

func animate_offset_back(target: Node, duration: float = DURATION_NORMAL,
						 tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	tween.tween_property(target, "offset_transform_position", Vector2.ZERO, duration)
	return tween

## 创建 offset_transform_position_ratio 位移动画（比例位移：1.0 = 自身尺寸）。
## 与 animate_offset_to 的区别是位移量随节点尺寸/分辨率自适应，"整屏滑出"这类
## 语义用它才在各种窗口尺寸下都成立（固定像素在别的分辨率下可能位移不足）。
func animate_offset_ratio_to(target: Node, to_ratio: Vector2, duration: float = DURATION_NORMAL,
							 tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	target.offset_transform_visual_only = false
	tween.tween_property(target, "offset_transform_position_ratio", to_ratio, duration)
	return tween

## 创建 offset_transform_scale 缩放动画（用于 Control 节点的非破坏性缩放，不影响布局）
func animate_offset_scale(target: Node, to_scale: Vector2, duration: float = DURATION_NORMAL,
						  tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	tween.tween_property(target, "offset_transform_scale", to_scale, duration)
	return tween

## 创建 offset_transform_rotation 旋转动画（用于 Control 节点的非破坏性旋转，不影响布局）
func animate_offset_rotation(target: Node, to_rotation: float, duration: float = DURATION_NORMAL,
							 tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	tween.tween_property(target, "offset_transform_rotation", to_rotation, duration)
	return tween

######################################## 组合动画（后续通用复用） ########################################

## 原地淡入 + 缩放（from_scale → 1），适合弹窗/面板入场
func animate_fade_scale_in(target: Control, from_scale: Vector2 = Vector2(1.1, 1.1),
							duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	if not target.visible:
		target.visible = true
	ServiceHub.textScroll.resume_page(target)
	target.modulate.a = 0.0
	target.offset_transform_enabled = true
	target.offset_transform_scale = from_scale
	tween.tween_property(target, "modulate:a", 1.0, duration)
	tween.parallel().tween_property(target, "offset_transform_scale", Vector2.ONE, duration)
	return tween

## 原地淡出 + 缩放（轻微缩小/放大），作为 fade_scale_in 的反向动画
func animate_fade_scale_out(target: Control, to_scale: Vector2 = Vector2(0.96, 0.96),
							 duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "modulate:a", 0.0, duration)
	tween.parallel().tween_property(target, "offset_transform_scale", to_scale, duration)
	tween.finished.connect(func() -> void:
		if is_instance_valid(target):
			target.visible = false
			ServiceHub.textScroll.suspend_page(target)
	)
	return tween

## 淡入 + 位移滑入（from_offset → 原位）
func animate_fade_slide_in(target: Control, from_offset: Vector2,
							duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	if not target.visible:
		target.visible = true
	ServiceHub.textScroll.resume_page(target)
	target.modulate.a = 0.0
	target.offset_transform_enabled = true
	target.offset_transform_position = from_offset
	tween.tween_property(target, "modulate:a", 1.0, duration)
	tween.parallel().tween_property(target, "offset_transform_position", Vector2.ZERO, duration)
	return tween

## 同时补间 offset_transform_position 与 offset_transform_position_ratio。
## 必须用同一个 tween 驱动两个属性才能真正同步——若分两次调 animate_offset_to，
## 后者会 kill 同名 tween（见 _create_tween），只能剩一条通道在动。
## 典型用途：页面整体上移时，ratio 负责「从全出屏归位」，offset 负责「再让出固定距离」。
func animate_offset_and_ratio_to(target: Control, to_offset: Vector2, to_ratio: Vector2,
	duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	target.offset_transform_visual_only = false
	tween.tween_property(target, "offset_transform_position", to_offset, duration)
	tween.parallel().tween_property(target, "offset_transform_position_ratio", to_ratio, duration)
	return tween

## 淡入 + 从指定起点滑到指定终点（保留节点在目标位置的固定位移）
func animate_fade_slide_offset_in(target: Control, from_offset: Vector2, to_offset: Vector2,
		duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	if not target.visible:
		target.visible = true
	ServiceHub.textScroll.resume_page(target)
	target.modulate.a = 0.0
	target.offset_transform_enabled = true
	target.offset_transform_position = from_offset
	tween.tween_property(target, "modulate:a", 1.0, duration)
	tween.parallel().tween_property(target, "offset_transform_position", to_offset, duration)
	return tween

## 淡出 + 从指定起点滑到指定终点
func animate_fade_slide_offset_out(target: Control, from_offset: Vector2, to_offset: Vector2,
		duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	target.offset_transform_enabled = true
	target.offset_transform_position = from_offset
	tween.tween_property(target, "modulate:a", 0.0, duration)
	tween.parallel().tween_property(target, "offset_transform_position", to_offset, duration)
	tween.finished.connect(func() -> void:
		if is_instance_valid(target):
			target.visible = false
			ServiceHub.textScroll.suspend_page(target)
	)
	return tween

## 淡出 + 位移滑出（to_offset），作为 fade_slide_in 的反向动画
func animate_fade_slide_out(target: Control, to_offset: Vector2,
							 duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.tween_property(target, "modulate:a", 0.0, duration)
	tween.parallel().tween_property(target, "offset_transform_position", to_offset, duration)
	tween.finished.connect(func() -> void:
		if is_instance_valid(target):
			target.visible = false
			ServiceHub.textScroll.suspend_page(target)
	)
	return tween

## 淡入 + 位移滑入 + 缩放（from_offset + from_scale → 原位 1:1），适合大图入场
func animate_fade_slide_scale_in(target: Control, from_offset: Vector2, from_scale: Vector2 = Vector2.ONE,
								   duration: float = DURATION_NORMAL, tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_ease(EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	if not target.visible:
		target.visible = true
	ServiceHub.textScroll.resume_page(target)
	target.modulate.a = 0.0
	target.offset_transform_enabled = true
	target.offset_transform_position = from_offset
	target.offset_transform_scale = from_scale
	tween.tween_property(target, "modulate:a", 1.0, duration)
	tween.parallel().tween_property(target, "offset_transform_position", Vector2.ZERO, duration)
	tween.parallel().tween_property(target, "offset_transform_scale", Vector2.ONE, duration)
	return tween

## 上下浮动无限循环动画（offset 相对基准 0 上下浮动 amplitude；用 stop_tween 结束）
func animate_floating(target: Control, amplitude: float, duration: float = 1.5,
						tween_id: String = "") -> Tween:
	var tween := _create_tween(tween_id)
	tween.set_loops()
	tween.set_trans(Tween.TRANS_SINE)
	tween.set_ease(Tween.EASE_IN_OUT)
	tween.tween_property(target, "offset_transform_position:y", amplitude, duration)
	tween.tween_property(target, "offset_transform_position:y", 0.0, duration)
	return tween

## 延迟执行回调
func delay_call(callback: Callable, delay: float, tween_id: String = "") -> Tween:
	var tween = _create_tween(tween_id)
	tween.tween_callback(callback).set_delay(delay)
	return tween

## 创建序列动画（多个动画依次执行）
func create_sequence(tween_id: String = "") -> Tween:
	return _create_tween(tween_id)

## 通用 Tween 工厂：绑定到指定节点并纳入统一管理（替代各处的裸 create_tween()）
## tween_id 可选：提供后可用 stop_tween/pause_tween/resume_tween 管理；重名会先杀掉旧 Tween。
## 注意：绑定到 target 节点（与调用方裸 create_tween() 的暂停/生命周期语义一致），
## 仅创建与清理路径经过 AnimationManager 统一管理。
func create_managed_tween(target: Node, tween_id: String = "") -> Tween:
	if not is_instance_valid(target):
		push_warning("AnimationManager.create_managed_tween: invalid target")
		return null
	if not tween_id.is_empty() and active_tweens.has(tween_id):
		active_tweens[tween_id].kill()
	if tween_id.is_empty():
		tween_id = "managed_%d" % tween_counter
		tween_counter += 1
	_prune_active_tweens()
	var tween := target.create_tween()
	active_tweens[tween_id] = tween
	tween.finished.connect(func() -> void:
		if active_tweens.get(tween_id) == tween:
			active_tweens.erase(tween_id)
	)
	return tween

## 清理已失效的 Tween 条目（防止循环动画等长期存活条目无限堆积）
func _prune_active_tweens() -> void:
	if active_tweens.size() < 256:
		return
	var stale: Array[String] = []
	for tid in active_tweens:
		var tw: Tween = active_tweens[tid]
		if tw == null or not tw.is_valid():
			stale.append(tid)
	for tid in stale:
		active_tweens.erase(tid)

## 获取或创建Tween（使用tween_id来保存和重用）
func _create_tween(tween_id: String = "") -> Tween:
	# 如果提供了ID且已存在，则杀死旧Tween
	if not tween_id.is_empty() and active_tweens.has(tween_id):
		active_tweens[tween_id].kill()
	
	# 生成唯一ID（如果未提供）
	if tween_id.is_empty():
		tween_id = "tween_%d" % tween_counter
		tween_counter += 1
	
	# 创建新Tween
	var tween = create_tween()
	active_tweens[tween_id] = tween
	
	# 连接Tween完成信号以清理：同 ID 已被新 Tween 替换时不能误删新条目
	tween.finished.connect(func() -> void:
		if active_tweens.get(tween_id) == tween:
			active_tweens.erase(tween_id)
	)
	
	return tween

## 停止特定ID的Tween
func stop_tween(tween_id: String) -> void:
	if active_tweens.has(tween_id):
		active_tweens[tween_id].kill()
		active_tweens.erase(tween_id)

## 停止所有Tween
func stop_all_tweens() -> void:
	for tween in active_tweens.values():
		if tween and tween.is_valid():
			tween.kill()
	active_tweens.clear()

## 暂停特定ID的Tween
func pause_tween(tween_id: String) -> void:
	if active_tweens.has(tween_id):
		active_tweens[tween_id].pause()

## 恢复特定ID的Tween
func resume_tween(tween_id: String) -> void:
	if active_tweens.has(tween_id):
		active_tweens[tween_id].play()

## 获取活跃Tween数量
func get_active_tween_count() -> int:
	return active_tweens.size()

## 销毁时清理所有Tween
func _exit_tree() -> void:
	stop_all_tweens()

############################## 页面切换动画 #######################################

## 记录所有组件的状态
var ui_exist = {
	"Album_List" : false,
	"Player_Info": false,
	"Character": false,
	"Shortcut_Menu" : false,
	"Song_List" : false,
	"Sorted_List" : false,
	"Midi_Info_View" : false,
	"Store_View": false,
	"Track_List": false,
	"Play_View": false,
	"Setting_View": false,
	"Score_View": false,
	"Chara_View": false,
	"Profile_View": false,
	"Music_Player_View": false,
	"Rank_View": false,
}

## 记录每个页面存在哪些组件
var ui_part = {
	UIStateManager.UIState.NONE: [],  # 启动初始态：无组件，避免 _scene_transition_exit 对 NONE 键取空
	UIStateManager.UIState.ALBUM_VIEW: ["Album_List", "Player_Info", "Shortcut_Menu", "Character"],
	UIStateManager.UIState.SONG_VIEW: ["Song_List", "Player_Info", "Shortcut_Menu", "Character"],
	UIStateManager.UIState.SORTED_VIEW: ["Sorted_List", "Player_Info", "Shortcut_Menu", "Character"],
	UIStateManager.UIState.MIDI_VIEW: ["Midi_Info_View"],
	UIStateManager.UIState.STORE_VIEW: ["Store_View"],
	UIStateManager.UIState.TRACK_VIEW: ["Track_List"],
	UIStateManager.UIState.SETTINGS_VIEW: ["Setting_View"],
	UIStateManager.UIState.PLAY_VIEW: ["Play_View"],
	UIStateManager.UIState.SCORE_VIEW: ["Score_View"],
	UIStateManager.UIState.CHARA_VIEW: ["Chara_View"],
	UIStateManager.UIState.PROFILE_VIEW: ["Profile_View"],
	UIStateManager.UIState.MUSIC_PLAYER_VIEW: ["Music_Player_View"],
	UIStateManager.UIState.RANK_VIEW: ["Rank_View"],
}

## 动画组件名 → 全局节点（未加载的懒加载视图为 null）
func get_comp(ui_part_name: String) -> Node:
	var node: Node = null
	match ui_part_name:
		"Album_List":
			node = GlobalNodes.album_view
		"Song_List":
			node = GlobalNodes.song_view
		"Player_Info":
			node = GlobalNodes.player_info
		"Character":
			node = GlobalNodes.character
		"Sorted_List":
			node = GlobalNodes.sorted_view
		"Shortcut_Menu":
			node = GlobalNodes.shortcut_menu
		"Midi_Info_View":
			node = GlobalNodes.midi_view
		"Store_View":
			node = GlobalNodes.store_view
		"Track_List":
			node = GlobalNodes.track_view
		"Play_View":
			node = GlobalNodes.play_view
		"Setting_View":
			node = GlobalNodes.setting_view
		"Score_View":
			node = GlobalNodes.score_view
		"Chara_View":
			node = GlobalNodes.chara_view
		"Profile_View":
			node = GlobalNodes.profile_view
		"Music_Player_View":
			node = GlobalNodes.music_player_view
		"Rank_View":
			node = GlobalNodes.rank_view
	if node:
		return node
	# 懒加载视图未实例化时返回 null 是合法状态（调用方均用 is_instance_valid 检查）
	# 用 debug 而非 push_error，避免每次切换视图时对未加载视图产生噪音
	GLogger.debug("[AniMGR] COMP %s Not Found" % ui_part_name, "AniMGR")
	return null

var tan15 = tan(deg_to_rad(15))

## 当前要展示在 SelectedAlbum 头部卡片上的专辑数据。
## 以 SongView 的 current_album_id 为权威：直达路径（商店跳转 / 启动恢复 / 外部导入）不经过
## AlbumView 的选中流程，selected_item / out_item_idx 可能还停在上次浏览的专辑上，
## 用它们会让头卡显示成另一张专辑（名称 / 封面与 SongView 对不上）。
## 只有 SongView 没有专辑上下文时才回退到列表选中项。
func _get_selected_album_data() -> Dictionary:
	var album_list: AlbumView = get_comp("Album_List")
	if album_list == null or album_list.current_albums.is_empty():
		return {}
	var song_list_ref: SongView = get_comp("Song_List")
	var target_id := song_list_ref.current_album_id if song_list_ref else ""
	if target_id != "":
		for d in album_list.current_albums:
			if str(d.get("id", "")) == target_id:
				return d
	var idx := album_list.selected_item
	if idx < 0 or idx >= album_list.current_albums.size():
		idx = out_item_idx
	if idx >= 0 and idx < album_list.current_albums.size():
		return album_list.current_albums[idx]
	return {}

## 页面组件退出动画
func _scene_transition_exit(old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> void:
	_current_transition_version = UiStatMGR.transition_version

	# 收集所有退出动画的有效 tween，等待其中任一完成后再进入新场景
	var valid_out_tween: Tween = null
	for key in ui_exist.keys():
		if ui_exist[key] and (key in ui_part[old_state]) and (key not in ui_part[new_state]):
			var tween := animate_ui_out(key, old_state, new_state)
			ui_exist[key] = false
			if tween and tween.is_valid() and not valid_out_tween:
				valid_out_tween = tween

	# 等待其中一个有效的 tween 完成，再触发入场动画
	if valid_out_tween:
		var captured_version := _current_transition_version
		valid_out_tween.finished.connect(func() -> void:
			if UiStatMGR.transition_version != captured_version:
				return
			_scene_transition_enter(old_state, new_state)
		)
	else:
		_scene_transition_enter(old_state, new_state)

func _scene_transition_enter(old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> void:
	if UiStatMGR.transition_version != _current_transition_version:
		return
	# 新组件：播放入场动画，收集所有有效 tween
	var valid_in_tween: Tween = null
	for key in ui_exist.keys():
		if not ui_exist[key] and key in ui_part.get(new_state, []):
			var tween := animate_ui_in(key, old_state)
			ui_exist[key] = true
			if tween and tween.is_valid() and not valid_in_tween:
				valid_in_tween = tween

	# 等待其中一个有效的 tween 完成，再发射结束信号
	if valid_in_tween:
		var captured_version := _current_transition_version
		valid_in_tween.finished.connect(func() -> void:
			if UiStatMGR.transition_version != captured_version:
				return
			scene_transition_fin.emit()
		)
	else:
		scene_transition_fin.emit()

func animate_ui_out(ui_name: String, _old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> Tween:
	GLogger.info("组件退出动画: %s" % ui_name, "AnimationManager")
	var tween_id = "%s_out" % ui_name
	var tween : Tween

	var ani_comp = get_comp(ui_name)
	# 懒加载视图继承 ViewBase 后自管转场（可见性复位、文字滚动挂起都在 play_transition 内），
	# 这里只保留常驻组件的分支。用类型判断而非 has_method：命名不匹配会被伪装成"没做事"。
	if ani_comp is ViewBase:
		return ani_comp.play_transition(false)

	# 播放动画的组件
	var album_list:AlbumView = get_comp("Album_List")
	var song_list:SongView = get_comp("Song_List")

	match ui_name:
		"Album_List":
			var sIndex = album_list.selected_item

			# 静态 SelectedAlbum 头部卡片：退出时只设置展示内容（可见与右移入场在 Song_List 入场时处理，
			# 避免恢复/直达路径下直接 visible 导致的突兀出现）
			if new_state == UIStateManager.UIState.SONG_VIEW:
				var album_data := _get_selected_album_data()
				if not album_data.is_empty():
					var sa := GlobalNodes.selected_album
					if sa:
						sa.set_display_album(album_data)

			# 列表项左移退出（按列表当前屏幕位置算出完整移出所需的距离）
			animate_list_item_horizontal(album_list, sIndex, int(offscreen_left_offset(album_list, 120.0).x), tween_id)

			out_item_idx = sIndex
			tween = animate_fade_out(album_list, 0.5, "AlbumListFadeOut")
			stop_tween("RandomSelectFadeIn")
			animate_fade_out(GlobalNodes.random_select_btn, 0.7, "RandomSelectFadeOut")
		"Song_List":
			# 静态 SelectedAlbum：离开 SongView 时左移退出，结束后隐藏并复位（去向一致）
			var sa := GlobalNodes.selected_album
			if sa:
				sa.offset_transform_enabled = true
				var sa_tween := animate_offset_to(sa, offscreen_left_offset(sa, 120.0), 0.25, "SSPosition")
				sa.modulate.a = 1.0
				sa_tween.finished.connect(func() -> void:
					if is_instance_valid(sa):
						sa.visible = false
						ServiceHub.textScroll.suspend_page(sa)
						sa.offset_transform_position = Vector2.ZERO
				)

			# 歌曲列表收起
			animate_fade_out(song_list, 0.25, "SongListFadeOut")
			tween = animate_offset_to(song_list, Vector2(0, song_list.size.y), 0.25, tween_id)

		"Sorted_List":
			# 池项是滚动容器的子节点，跟着容器一起滑出（无需单独处理覆盖层）
			tween = animate_offset_to(ani_comp, offscreen_left_offset(ani_comp, 120.0), 0.25, tween_id)
			tween.finished.connect(func() -> void:
				ani_comp.visible = false
				ServiceHub.textScroll.suspend_page(ani_comp)
			)
		"Player_Info":
			# 面板已先缩回收起态，整组向右滑出并淡出隐藏
			ani_comp.offset_transform_visual_only = false
			tween = AniMGR.animate_fade_slide_out(ani_comp, Vector2(get_viewport().get_visible_rect().size.x + 40.0, 0), 0.4, "PlayerInfoOut")
		"Character":
			# 位移量按缩放后的实际视觉高度计算，淡出后隐藏；转场期间暂停待机浮动
			var chara := ani_comp as CharaInteract
			chara.stop_floating()
			var scale_y: float = maxf(ani_comp.offset_transform_scale.y, 0.01)
			ani_comp.offset_transform_visual_only = false
			tween = AniMGR.animate_fade_slide_out(ani_comp, Vector2(0, ani_comp.size.y * scale_y + 60.0), 0.35, "CharacterOut")
		"Shortcut_Menu":
			var shortcut_tween: Tween = ani_comp.play_transition_animation(true)
			shortcut_tween.finished.connect(func() -> void:
				if is_instance_valid(ani_comp):
					ServiceHub.textScroll.suspend_page(ani_comp)
			)
	if tween and tween.is_valid() and is_instance_valid(ani_comp):
		tween.finished.connect(func() -> void:
			if is_instance_valid(ani_comp):
				ServiceHub.textScroll.suspend_page(ani_comp)
		)
	return tween

## 保存设置配置已内联到 SettingView._play_exit（原 _save_settings_on_exit）

func animate_ui_in(ui_name: String, _old_state: UIStateManager.UIState) -> Tween:
	GLogger.info("组件进入动画: %s" % ui_name, "AnimationManager")
	var tween_id = "%s_in" % ui_name
	var tween : Tween

	var ani_comp = get_comp(ui_name)
	# 继承 ViewBase 的视图自管转场（含可见性复位与文字滚动恢复）
	if ani_comp is ViewBase:
		return ani_comp.play_transition(true)

	# 播放动画的组件
	var album_list:AlbumView = get_comp("Album_List")
	var song_list:SongView = get_comp("Song_List")
	if is_instance_valid(ani_comp) and ani_comp is CanvasItem:
		ani_comp.visible = true
		ani_comp.modulate.a = 1.0
		ServiceHub.textScroll.resume_page(ani_comp)

	match ui_name:
		"Album_List":
			var split_reopen: bool = album_list.split_panel_should_reopen()
			var album_fade_tween := animate_fade_in(album_list, 0.35, "AlbumListFadeIn")
			if not split_reopen:
				song_list.visible = false
				ServiceHub.textScroll.suspend_page(song_list)
			
			# 静态 SelectedAlbum 常驻：回到 AlbumView 时确保隐藏复位（原 SS 为临时节点此处 queue_free）
			var sa := GlobalNodes.selected_album
			if sa:
				sa.visible = false
				ServiceHub.textScroll.suspend_page(sa)
				sa.modulate.a = 1.0
				sa.offset_transform_position = Vector2.ZERO
			
			var sIndex = out_item_idx
			# 返回时把池项摆回左移起点再滑回原位，同时恢复透明度
			album_list.reset_transition_visuals(sIndex, offscreen_left_offset(album_list, 120.0).x)
			
			tween = animate_list_item_horizontal(album_list, sIndex, 0, tween_id)
			
			if split_reopen:
				# 独立歌曲列表面板由 AlbumView 在转场结束后重新展开，期间保持隐藏并隐藏随机按钮
				var random_btn := GlobalNodes.random_select_btn as Control
				random_btn.visible = false
				random_btn.modulate.a = 0.0
				tween = album_fade_tween
			else:
				song_list.clear_items.call_deferred()
				stop_tween("RandomSelectFadeOut")
				tween = animate_fade_in(GlobalNodes.random_select_btn, 0.35, "RandomSelectFadeIn")
		"Song_List":
			album_list.prepare_songlist_normal_layout()
			var sa := GlobalNodes.selected_album
			# 进入 SongView：头部卡片从左侧起步、右移滑入到位（内容在退出时已设置，此处兜底覆盖恢复/直达路径）
			if sa:
				var album_data := _get_selected_album_data()
				if not album_data.is_empty():
					sa.set_display_album(album_data)
				sa.visible = true
				ServiceHub.textScroll.resume_page(sa)
				sa.modulate.a = 1.0
				sa.offset_transform_enabled = true
				sa.offset_transform_position = offscreen_left_offset(sa, 120.0)
				animate_offset_back(sa, 0.35, "SSPosition")

			song_list.visible = true
			ServiceHub.textScroll.resume_page(song_list)
			# 起点放在列表整体位于画面之上：位移 = 列表顶边 + 自身高度
			song_list.offset_transform_position = Vector2(0.0, -(song_list.position.y + song_list.size.y))
			animate_offset_back(song_list, 0.15, tween_id)
			tween = animate_fade_in(song_list, 0.4, "SongListFadeIn")
		"Sorted_List":
			ani_comp.visible = true

			# 池项是滚动容器的子节点，跟着容器一起滑入（无需单独处理覆盖层）
			tween = animate_offset_back(ani_comp, 0.25, tween_id)
		"Player_Info":
			# 离线模式下不显示玩家面板（仅检查 online_mode 配置，与 RB_Btn 商店图标一致）
			if not NetManager.is_online_mode():
				ani_comp.visible = false
				ServiceHub.textScroll.suspend_page(ani_comp)
				return null
			ani_comp.offset_transform_visual_only = false
			ani_comp.offset_transform_position = Vector2(get_viewport().get_visible_rect().size.x + 40.0, 0)
			tween = animate_offset_back(ani_comp, 0.35, "PlayerInfoIn")
		"Character":
			var chara := ani_comp as CharaInteract
			chara.stop_floating()
			var scale_y: float = maxf(ani_comp.offset_transform_scale.y, 0.01)
			ani_comp.offset_transform_visual_only = false
			var dist: float = ani_comp.size.y * scale_y + 60.0
			tween = AniMGR.animate_fade_slide_in(ani_comp, Vector2(0, dist), 0.35, "CharacterIn")
			tween.finished.connect(func() -> void:
				if is_instance_valid(chara):
					chara.start_floating()
			)
		"Shortcut_Menu":
			tween = ani_comp.play_transition_animation(false)
	return tween
