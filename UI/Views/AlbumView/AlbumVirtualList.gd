## 专辑列表专用的可变行高虚拟列表
##
## 与 VirtualList 同一套池化做法：ScrollContainer → 纯 Control(list)，池项绝对定位
## （offset_transform_position），滚动/惯性/拖动交给 ScrollContainer。
## 区别是专辑项高度会变（折叠/展开、展开高度动画、布局缩放），因此维护每项高度与
## 起点偏移（前缀和），高度变化时只重排偏移并平移已绑定池项，滚动时只给进入视窗
## 缓冲区的索引绑定池项、移出的归还。
##
## 位置只写 `offset_transform_position`，池项的 layout 矩形（offset_bottom/offset_right）
## 只描述自身尺寸；纵向位置随滚动平移交给外层 ScrollContainer，不要在这里再减一次
## scroll_vertical。
class_name AlbumVirtualList
extends RefCounted

## 视窗上下各保留绑定的缓冲项数
const DEFAULT_MARGIN_ROWS := 3
## 池上限：视窗再高也不超过这个槽数
const DEFAULT_MAX_SLOTS := 40

var scroll: ScrollContainer
var list: Control
var row_scene: PackedScene

## 池项首次创建（每项只调一次）：连信号、追加到宿主节点表
var on_row_ready: Callable
## 池项绑定到数据索引：填数据；定位由本模块完成
var on_row_bind: Callable
## 池项解绑（回收前）：复位临时交互状态
var on_row_unbind: Callable

## 内容顶部/底部留白（对应原场景的 MarginTop/MarginBottom）
var top_padding: float = 0.0
var bottom_padding: float = 0.0
## 项间距
var row_gap: float = 0.0
var margin_rows: int = DEFAULT_MARGIN_ROWS
var max_slots: int = DEFAULT_MAX_SLOTS

## 数据总条数
var total: int = 0
## 每项当前高度（展开动画期间为中间值）
var heights: PackedFloat32Array = PackedFloat32Array()
## 每项起点 y（不含 top_padding；长度 = total）
var offsets: PackedFloat32Array = PackedFloat32Array()

## 池项节点（下标 = 槽位）
var pool: Array[Control] = []
var free_slots: Array = []
## 占用表：槽位下标 → 数据索引
var occupied: Dictionary = {}

## 焦点组：整个列表对方向键/Tab 表现为一个整体，成员是当前已绑定池项里的按钮
var focus_group: FocusGroup = null
var on_focus_select: Callable = Callable()
var focus_control_fn: Callable = Callable()

var _min_height: float = 0.0
var _disposed: bool = false


func setup(p_scroll: ScrollContainer, p_list: Control, p_row_scene: PackedScene) -> void:
	scroll = p_scroll
	list = p_list
	row_scene = p_row_scene
	# 纯 Control 默认 STOP 会截住指针事件，外层 ScrollContainer 的拖动滚动就废了
	if list.mouse_filter == Control.MOUSE_FILTER_STOP:
		list.mouse_filter = Control.MOUSE_FILTER_PASS
	scroll.get_v_scroll_bar().value_changed.connect(func(_v: float) -> void: sync(false))
	scroll.resized.connect(func() -> void: sync(false))
	_setup_focus_group()


## 全量设置高度并保留已有绑定：只重排偏移和平移池项（宽度/缩放变化后调用）
func set_heights(new_heights: PackedFloat32Array) -> void:
	total = new_heights.size()
	heights = new_heights.duplicate()
	_update_min_height()
	_recalc_offsets()
	_apply_content_height()
	_place_occupied()


## 全量换数据：高度数组重建，释放全部绑定（滚动位置由宿主决定）
func reset(new_heights: PackedFloat32Array) -> void:
	total = new_heights.size()
	heights = new_heights.duplicate()
	_update_min_height()
	_recalc_offsets()
	_release_all()
	_apply_content_height()


## 单项高度变化（展开/收起动画逐帧调用）：重排偏移并平移已绑定项
func set_row_height(idx: int, h: float) -> void:
	set_row_heights({idx: h})


## 批量设置多项高度（同帧原子更新，避免中间高度使内容变矮而钳制滚动）
func set_row_heights(new_heights: Dictionary) -> void:
	if new_heights.is_empty():
		return
	var changed := false
	for key in new_heights:
		var idx := int(key)
		if idx < 0 or idx >= total:
			continue
		var h := maxf(float(new_heights[key]), 0.0)
		if is_equal_approx(heights[idx], h):
			continue
		heights[idx] = h
		changed = true
	if not changed:
		return
	_recalc_offsets()
	_apply_content_height()
	_place_occupied()


## 内容总高（list 的 custom_minimum_size.y 与滚动范围都由它决定）
func content_height() -> float:
	if total <= 0:
		return 0.0
	return top_padding + offsets[total - 1] + heights[total - 1] + bottom_padding


## 当前最大可滚动距离
func max_scroll() -> float:
	if scroll == null:
		return 0.0
	return maxf(0.0, content_height() - scroll.size.y)


## 指定项顶部在内容坐标中的 y（含 top_padding）
func item_top(idx: int) -> float:
	if idx < 0 or idx >= total:
		return 0.0
	return top_padding + offsets[idx]


func item_height(idx: int) -> float:
	if idx < 0 or idx >= total:
		return 0.0
	return heights[idx]


func item_bottom(idx: int) -> float:
	return item_top(idx) + item_height(idx)


## 把滚动位置夹进有效区间
func clamp_scroll() -> void:
	if scroll == null:
		return
	scroll.scroll_vertical = int(clampf(float(scroll.scroll_vertical), 0.0, max_scroll()))


## 按当前滚动位置把池项对准数据窗口。
## force=true：归还全部槽并按窗口全量重绑；force=false：只处理进出窗口的项
func sync(force: bool = false) -> void:
	if _disposed or scroll == null or list == null or row_scene == null:
		return
	if total <= 0:
		_release_all()
		return
	var view_h := _effective_view_height()
	if view_h <= 0.0:
		return
	_grow()
	if pool.is_empty():
		return
	var vtop := float(scroll.scroll_vertical)
	var lo := maxi(0, _index_at(vtop) - margin_rows)
	var hi := mini(total - 1, _index_at(vtop + view_h) + margin_rows)
	if hi < lo:
		_release_all()
		return
	if force:
		_release_all()
		for idx in range(lo, hi + 1):
			if free_slots.is_empty():
				_grow()
				if free_slots.is_empty():
					break
			var slot: int = free_slots.pop_back()
			occupied[slot] = idx
			_bind(slot, idx)
		return
	var bound := {}
	for slot in occupied.keys():
		var idx: int = occupied[slot]
		if idx < lo or idx > hi:
			_unbind(slot)
		else:
			bound[idx] = true
	for idx in range(lo, hi + 1):
		if bound.has(idx):
			continue
		if free_slots.is_empty():
			_grow()
			if free_slots.is_empty():
				break
		var slot: int = free_slots.pop_back()
		occupied[slot] = idx
		_bind(slot, idx)


## 返回当前正显示指定数据索引的池项（不在窗口内返回 null）
func node_at(idx: int) -> Control:
	for slot in occupied.keys():
		if int(occupied[slot]) == idx:
			return pool[int(slot)]
	return null


## 当前已绑定的池项节点
func bound_nodes() -> Array:
	var out: Array = []
	for slot in occupied.keys():
		out.append(pool[int(slot)])
	return out


## 隐藏所有项并解除绑定（清空列表用，池保留）
func clear() -> void:
	total = 0
	heights = PackedFloat32Array()
	offsets = PackedFloat32Array()
	_min_height = 0.0
	_release_all()
	_apply_content_height()


## 销毁池
func release() -> void:
	_disposed = true
	if focus_group != null:
		FocusMGR.unregister_group(focus_group)
		focus_group = null
	for node in pool:
		if is_instance_valid(node):
			node.queue_free()
	pool.clear()
	free_slots.clear()
	occupied.clear()
	heights = PackedFloat32Array()
	offsets = PackedFloat32Array()
	total = 0
	_min_height = 0.0


# ── 内部 ──────────────────────────────────────────────

func _update_min_height() -> void:
	_min_height = 0.0
	for h in heights:
		if h > 0.0 and (_min_height <= 0.0 or h < _min_height):
			_min_height = h


func _recalc_offsets() -> void:
	offsets = PackedFloat32Array()
	offsets.resize(total)
	var y := 0.0
	for i in total:
		offsets[i] = y
		y += heights[i] + row_gap


func _apply_content_height() -> void:
	if list != null:
		list.custom_minimum_size.y = content_height()


## 视窗高度：尚未布局（隐藏/首帧）时按设计基准高度估算，布局后由 resized/帧同步修正
func _effective_view_height() -> float:
	if scroll == null:
		return 0.0
	if scroll.size.y > 0.0:
		return scroll.size.y
	return 1080.0


## 给定内容坐标 y 落在哪一项（二分查找；越界夹到首/末项）
func _index_at(y: float) -> int:
	if total <= 0:
		return 0
	var rel := y - top_padding
	if rel <= 0.0:
		return 0
	var lo := 0
	var hi := total - 1
	while lo < hi:
		var mid := (lo + hi + 1) >> 1
		if offsets[mid] <= rel:
			lo = mid
		else:
			hi = mid - 1
	return lo


func _grow() -> void:
	if _disposed or list == null or row_scene == null or scroll == null:
		return
	var view_h := _effective_view_height()
	var min_h := _min_height if _min_height > 0.0 else 108.0
	var need := int(ceil(view_h / maxf(min_h + row_gap, 1.0))) + 1 + margin_rows * 2
	need = clampi(need, 1, max_slots)
	while pool.size() < need:
		var node := row_scene.instantiate() as Control
		if node == null:
			return
		list.add_child(node)
		_make_cell_base(node)
		if on_row_ready.is_valid():
			on_row_ready.call(node)
		pool.append(node)
		free_slots.append(pool.size() - 1)


## 池项基础态：铺在 list 左上角（尺寸由 _place 随项更新），位置全走 offset_transform
func _make_cell_base(node: Control) -> void:
	node.anchor_left = 0.0
	node.anchor_right = 0.0
	node.anchor_top = 0.0
	node.anchor_bottom = 0.0
	node.offset_left = 0.0
	node.offset_top = 0.0
	node.offset_right = node.custom_minimum_size.x
	node.offset_bottom = node.custom_minimum_size.y
	node.offset_transform_enabled = true
	node.offset_transform_visual_only = false
	node.offset_transform_position = Vector2.ZERO
	node.visible = false


func _bind(slot: int, idx: int) -> void:
	var node: Control = pool[slot]
	node.set_meta(&"row_index", idx)
	node.visible = true
	_place(node, idx, true)
	if on_row_bind.is_valid():
		on_row_bind.call(node, idx)
	_place(node, idx, true)


func _unbind(slot: int) -> void:
	if not occupied.has(slot):
		return
	var idx: int = int(occupied[slot])
	var node: Control = pool[int(slot)]
	occupied.erase(slot)
	if on_row_unbind.is_valid():
		on_row_unbind.call(node, idx)
	if is_instance_valid(node):
		node.visible = false
		node.remove_meta(&"row_index")
	free_slots.append(slot)


## 摆位：纵向坐标始终由数据偏移决定；横向保留切换动画写的 x，重新绑定时归零
func _place(node: Control, idx: int, reset_x: bool) -> void:
	if node == null or idx < 0 or idx >= total:
		return
	var y := top_padding + offsets[idx]
	var x := 0.0 if reset_x else node.offset_transform_position.x
	node.offset_transform_position = Vector2(x, y)
	node.offset_bottom = heights[idx]
	var w := node.custom_minimum_size.x
	if w > 0.0:
		node.offset_right = w


func _place_occupied() -> void:
	for slot in occupied.keys():
		_place(pool[int(slot)], int(occupied[slot]), false)


func _release_all() -> void:
	for slot in occupied.keys():
		_unbind(int(slot))


# ── 焦点 ──────────────────────────────────────────────

func _setup_focus_group() -> void:
	if focus_group != null:
		FocusMGR.unregister_group(focus_group)
	focus_group = FocusGroup.new()
	focus_group.root = list
	focus_group.axis = FocusGroup.Axis.VERTICAL
	focus_group.count_fn = func() -> int: return total
	focus_group.index_fn = func() -> int: return focused_index()
	focus_group.map_fn = func() -> Dictionary: return _focus_map()
	focus_group.member_fn = func(index: int) -> Control: return focus_control(index)
	focus_group.select_fn = func(index: int) -> void: focus_index(index)
	FocusMGR.register_group(focus_group)


## 焦点所在槽对应的数据索引（焦点可能落在池项自身或其内部按钮上）
func focused_index() -> int:
	var owner := FocusMGR.focused_control()
	if owner == null:
		return -1
	for slot in occupied.keys():
		var node: Control = pool[int(slot)]
		if is_instance_valid(node) and (node == owner or node.is_ancestor_of(owner)):
			return int(occupied[slot])
	return -1


func _focus_map() -> Dictionary:
	var map := {}
	for slot in occupied.keys():
		var node: Control = pool[int(slot)]
		if not is_instance_valid(node) or not node.visible:
			continue
		var ctl := node
		if focus_control_fn.is_valid():
			ctl = focus_control_fn.call(node) as Control
		if ctl != null and ctl.focus_mode == Control.FOCUS_ALL:
			map[ctl] = int(occupied[slot])
	return map


## 取指定数据索引当前可聚焦的控件（不在窗口内返回 null）
func focus_control(index: int) -> Control:
	var node := node_at(index)
	if node == null:
		return null
	if focus_control_fn.is_valid():
		return focus_control_fn.call(node) as Control
	return node


## 把焦点移到指定数据索引
func focus_index(index: int) -> void:
	if on_focus_select.is_valid():
		on_focus_select.call(index)
		return
	scroll_to_index(index)
	var ctl := focus_control(index)
	if ctl != null:
		ctl.grab_focus()


## 把指定数据索引滚进视窗并重绑窗口
func scroll_to_index(index: int) -> void:
	if scroll == null or index < 0 or index >= total:
		return
	var top := item_top(index)
	var bottom := item_bottom(index)
	var view_top := float(scroll.scroll_vertical)
	if top < view_top:
		scroll.scroll_vertical = int(top)
	elif bottom > view_top + scroll.size.y:
		scroll.scroll_vertical = int(ceil(bottom - scroll.size.y))
	sync(false)
