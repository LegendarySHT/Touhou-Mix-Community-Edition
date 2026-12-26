extends RefCounted

## 日志面板专用的可变行高虚拟列表。
## 与 VirtualList 同一套池化思路（绝对定位 + offset_transform + 视窗窗口绑定），
## 区别是日志行展开后高度由正文换行与详情区决定：这里按「每行高度 + 行间距」
## 维护前缀偏移，滚动时只把进入视窗的索引绑到池项，行高变化时只重排偏移并重定位已绑定项。

## 视窗上下额外保留绑定的缓冲行数
const DEFAULT_MARGIN_ROWS := 4
## 池上限：日志面板单屏可见行数有限，超出的池项不再创建
const DEFAULT_MAX_SLOTS := 64

var scroll: ScrollContainer
var list: Control
var row_scene: PackedScene

## 池项首次创建（每项只调一次）：连接信号
var on_row_ready: Callable
## 池项换绑到数据索引：填内容
var on_row_bind: Callable

## 行间距（还原旧 VBox 的 separation）
var row_gap: float = 4.0
var margin_rows: int = DEFAULT_MARGIN_ROWS
var max_slots: int = DEFAULT_MAX_SLOTS

## 折叠状态下的基准行高（首次 ensure 时从场景实测）
var base_height: float = 0.0
var total: int = 0
## 每行高度（长度 = total）
var _heights: PackedFloat32Array = PackedFloat32Array()
## 每行起点 y（长度 = total + 1；偏移末尾下标 = 内容总高）
var _offsets: PackedFloat32Array = PackedFloat32Array()
var pool: Array[Control] = []
var free_slots: Array = []
var occupied: Dictionary = {}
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
	list.resized.connect(func() -> void: sync(false))


## 量基准行高 + 建池。拿不到行高（首帧尺寸未就绪）返回 false，调用方稍后重试
func ensure() -> bool:
	if base_height > 0.0:
		return true
	if scroll == null or list == null or row_scene == null:
		return false
	var sample := row_scene.instantiate() as Control
	if sample == null:
		return false
	list.add_child(sample)
	var h := sample.get_combined_minimum_size().y
	list.remove_child(sample)
	sample.queue_free()
	if h <= 0.0:
		return false
	base_height = h
	if total > 0:
		for i in total:
			if _heights[i] < base_height:
				_heights[i] = base_height
		_recalc_offsets()
	_grow()
	_apply_content_height()
	return true


## 全量换数据：heights 缺失或小于基准行高的项按基准行高处理。
## 不碰滚动位置（归零/恢复由调用方决定）
func set_rows(heights: PackedFloat32Array, reset_scroll: bool = true) -> void:
	total = heights.size()
	_fill_heights(heights)
	_release_all()
	_apply_content_height()
	if reset_scroll and scroll != null:
		scroll.scroll_vertical = 0
	sync(true)


## 尾部追加（增量日志）：保留已有绑定与行高，只重算新增部分。
## added_heights 对应 [old_total, new_total) 这些新行
func append_rows(new_total: int, added_heights: PackedFloat32Array) -> void:
	if new_total <= total:
		return
	var old_total := total
	var merged := PackedFloat32Array()
	merged.resize(new_total)
	for i in old_total:
		merged[i] = _heights[i]
	for i in range(old_total, new_total):
		var add_idx := i - old_total
		var h := added_heights[add_idx] if add_idx < added_heights.size() else 0.0
		merged[i] = h if h >= base_height else base_height
	total = new_total
	_heights = merged
	_recalc_offsets()
	_apply_content_height()
	sync(false)


## 单行高度变化（展开/收起/宽度变化后重排）：只重定位已绑定项，不打断它们
func set_row_height(idx: int, h: float) -> void:
	if idx < 0 or idx >= total:
		return
	var nh := maxf(base_height, h)
	if is_equal_approx(_heights[idx], nh):
		return
	_heights[idx] = nh
	_recalc_offsets()
	_apply_content_height()
	for slot in occupied.keys():
		_place(pool[int(slot)], int(occupied[slot]))
	sync(false)


## 按当前滚动位置把池项对准数据窗口。
## force=true：归还全部槽并按窗口全量重绑；force=false：只处理进出窗口的行
func sync(force: bool = false) -> void:
	if _disposed:
		return
	if base_height <= 0.0 and not ensure():
		return
	if total <= 0:
		_release_all()
		return
	if pool.is_empty():
		_grow()
	var view_h := scroll.size.y
	if pool.is_empty() or view_h <= 0.0:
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
			occupied.erase(slot)
			pool[slot].visible = false
			pool[slot].remove_meta(&"row_index")
			free_slots.append(slot)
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


## 当前正显示指定索引的池项（不在窗口内返回 null）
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


## 内容最大可滚动距离
func max_scroll() -> float:
	if scroll == null:
		return 0.0
	return maxf(0.0, _content_height() - scroll.size.y)


## 把指定索引滚进视窗（展开详情后调用）
func scroll_index_into_view(idx: int) -> void:
	if scroll == null or idx < 0 or idx >= total or _offsets.size() <= total:
		return
	var top := _offsets[idx]
	var bottom := top + _heights[idx]
	var view_top := float(scroll.scroll_vertical)
	var view_bottom := view_top + scroll.size.y
	if top >= view_top and bottom <= view_bottom:
		return
	var target := top if top < view_top else bottom - scroll.size.y
	scroll.scroll_vertical = int(clampf(target, 0.0, max_scroll()))
	sync(false)


## 清空数据（保留池与基准行高）
func clear() -> void:
	total = 0
	_heights = PackedFloat32Array()
	_offsets = PackedFloat32Array()
	_release_all()
	_apply_content_height()


## 销毁池（节点树销毁时调用）
func release() -> void:
	_disposed = true
	for node in pool:
		if is_instance_valid(node):
			node.queue_free()
	pool.clear()
	free_slots.clear()
	occupied.clear()


# ── 内部 ──────────────────────────────────────────────

func _fill_heights(src: PackedFloat32Array) -> void:
	var base := maxf(base_height, 0.0)
	_heights = PackedFloat32Array()
	_heights.resize(total)
	for i in total:
		var h := src[i] if i < src.size() else 0.0
		_heights[i] = h if h >= base else base
	_recalc_offsets()


func _recalc_offsets() -> void:
	_offsets = PackedFloat32Array()
	_offsets.resize(total + 1)
	var y := 0.0
	for i in total:
		_offsets[i] = y
		y += _heights[i] + row_gap
	_offsets[total] = maxf(0.0, y - (row_gap if total > 0 else 0.0))


func _content_height() -> float:
	if total <= 0 or base_height <= 0.0:
		return 0.0
	return _offsets[total] if _offsets.size() > total else 0.0


func _apply_content_height() -> void:
	if list != null:
		list.custom_minimum_size.y = _content_height()


## 给定 y 落在哪一行（二分查找；越界夹到首行/末行）
func _index_at(y: float) -> int:
	if total <= 0:
		return 0
	var lo := 0
	var hi := total - 1
	while lo < hi:
		var mid := (lo + hi + 1) >> 1
		if _offsets[mid] <= y:
			lo = mid
		else:
			hi = mid - 1
	return lo


func _grow() -> void:
	if _disposed or base_height <= 0.0 or list == null or row_scene == null or scroll == null:
		return
	# 面板隐藏时 Scroll 还没布局，按常见视口高度估算池大小，显示后不足会继续扩
	var view_h := scroll.size.y if scroll.size.y > 0.0 else 600.0
	var need := int(ceil(view_h / maxf(1.0, base_height + row_gap))) + 1
	need += margin_rows * 2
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


## 池项基础态：宽度铺满 list，高度先钉基准行高，位置全走 offset_transform
func _make_cell_base(node: Control) -> void:
	node.anchor_left = 0.0
	node.anchor_right = 1.0
	node.anchor_top = 0.0
	node.anchor_bottom = 0.0
	node.offset_left = 0.0
	node.offset_right = 0.0
	node.offset_top = 0.0
	node.offset_bottom = base_height
	node.offset_transform_enabled = true
	node.offset_transform_visual_only = false
	node.offset_transform_position = Vector2.ZERO
	node.visible = false


func _bind(slot: int, idx: int) -> void:
	var node: Control = pool[slot]
	node.set_meta(&"row_index", idx)
	_place(node, idx)
	node.visible = true
	if on_row_bind.is_valid():
		on_row_bind.call(node, idx)


func _place(node: Control, idx: int) -> void:
	var y := _offsets[idx] if idx < _offsets.size() else 0.0
	var h := _heights[idx] if idx < _heights.size() else base_height
	node.offset_bottom = h
	node.offset_transform_position = Vector2(0.0, y)


func _release_all() -> void:
	for slot in occupied.keys():
		var node: Control = pool[int(slot)]
		node.visible = false
		node.remove_meta(&"row_index")
		free_slots.append(int(slot))
	occupied.clear()
