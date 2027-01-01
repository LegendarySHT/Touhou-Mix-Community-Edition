extends Control

## 回放触摸/按键位置叠加层：按回放时钟回放录制时的触摸点与按键位置，
## 用圆点、移动尾迹与按下波纹展示点击、滑动与长按操作；动画由回放时钟驱动，暂停时静止。

const TOUCH_COLORS: Array[Color] = [
	Color("#FF6B6B"),
	Color("#4DABF7"),
	Color("#51CF66"),
	Color("#FFD43B"),
	Color("#CC5DE8"),
	Color("#FF922B"),
	Color("#20C997"),
	Color("#F06595"),
]
const TOUCH_RADIUS := 26.0
const KEY_RADIUS := 24.0
const TRAIL_LIFETIME_MS := 180.0
const RIPPLE_LIFETIME_MS := 260.0
const FADE_LIFETIME_MS := 160.0
const TRAIL_MAX_POINTS := 24

var _enabled: bool = true
var _clock_ms: float = 0.0
var _src_viewport: Vector2 = Vector2(1920.0, 1080.0)
var _judge_line_y: float = 0.0
var _lane_centers: PackedFloat32Array = PackedFloat32Array()

var _touch_time: PackedFloat32Array = PackedFloat32Array()
var _touch_id: PackedInt32Array = PackedInt32Array()
var _touch_x: PackedFloat32Array = PackedFloat32Array()
var _touch_y: PackedFloat32Array = PackedFloat32Array()
var _touch_phase: PackedInt32Array = PackedInt32Array()
var _touch_cursor: int = 0

var _key_time: PackedFloat32Array = PackedFloat32Array()
var _key_token: PackedInt32Array = PackedInt32Array()
var _key_lane: PackedInt32Array = PackedInt32Array()
var _key_down: PackedInt32Array = PackedInt32Array()
var _key_cursor: int = 0

## 当前活跃触摸：touchId → { pos, down_ms, trail: [{t, pos}], color_index }
var _active_touches: Dictionary = {}
## 当前活跃按键：token → { pos, down_ms, color_index }
var _active_keys: Dictionary = {}
var _fading_touches: Array = []
var _fading_keys: Array = []


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_process(false)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## 设置回放输入事件（打包数组）与录制时的视口尺寸
func set_events(touch_events: Dictionary, key_events: Dictionary, src_viewport: Vector2) -> void:
	_touch_time = _to_float_packed(touch_events.get("timeMs", null))
	_touch_id = _to_int_packed(touch_events.get("touchId", null))
	_touch_x = _to_float_packed(touch_events.get("x", null))
	_touch_y = _to_float_packed(touch_events.get("y", null))
	_touch_phase = _to_int_packed(touch_events.get("phase", null))
	var touch_count := _touch_time.size()
	if _touch_id.size() != touch_count or _touch_x.size() != touch_count \
			or _touch_y.size() != touch_count or _touch_phase.size() != touch_count:
		GLogger.warning("触摸事件数组长度不一致: time=%d, id=%d, x=%d, y=%d, phase=%d，已忽略" % [_touch_time.size(), _touch_id.size(), _touch_x.size(), _touch_y.size(), _touch_phase.size()], "ReplayTouchOverlay")
		_touch_time = PackedFloat32Array()
		_touch_id = PackedInt32Array()
		_touch_x = PackedFloat32Array()
		_touch_y = PackedFloat32Array()
		_touch_phase = PackedInt32Array()
	_key_time = _to_float_packed(key_events.get("timeMs", null))
	_key_token = _to_int_packed(key_events.get("tokenId", null))
	_key_lane = _to_int_packed(key_events.get("lane", null))
	_key_down = _to_int_packed(key_events.get("down", null))
	var key_count := _key_time.size()
	if _key_token.size() != key_count or _key_lane.size() != key_count \
			or _key_down.size() != key_count:
		GLogger.warning("按键事件数组长度不一致: time=%d, token=%d, lane=%d, down=%d，已忽略" % [_key_time.size(), _key_token.size(), _key_lane.size(), _key_down.size()], "ReplayTouchOverlay")
		_key_time = PackedFloat32Array()
		_key_token = PackedInt32Array()
		_key_lane = PackedInt32Array()
		_key_down = PackedInt32Array()
	if src_viewport.x > 0.0 and src_viewport.y > 0.0:
		_src_viewport = src_viewport
	else:
		GLogger.warning("录制视口尺寸无效 (%s)，回退为 1920×1080" % str(src_viewport), "ReplayTouchOverlay")
		_src_viewport = Vector2(1920.0, 1080.0)
	_clear_state()
	queue_redraw()


## 清空事件与运行状态（退出回放时调用）
func clear_events() -> void:
	_touch_time = PackedFloat32Array()
	_touch_id = PackedInt32Array()
	_touch_x = PackedFloat32Array()
	_touch_y = PackedFloat32Array()
	_touch_phase = PackedInt32Array()
	_key_time = PackedFloat32Array()
	_key_token = PackedInt32Array()
	_key_lane = PackedInt32Array()
	_key_down = PackedInt32Array()
	_clear_state()
	queue_redraw()


func _clear_state() -> void:
	_touch_cursor = 0
	_key_cursor = 0
	_active_touches.clear()
	_active_keys.clear()
	_fading_touches.clear()
	_fading_keys.clear()


func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	visible = enabled
	if enabled:
		queue_redraw()


func set_layout(judge_line_y: float, lane_centers: PackedFloat32Array) -> void:
	_judge_line_y = judge_line_y
	_lane_centers = lane_centers
	if _enabled:
		queue_redraw()


## 跳到指定回放时钟并重建该时刻的活跃触摸/按键状态（seek 后调用）
func reset_to_time(time_ms: float) -> void:
	_clear_state()
	_clock_ms = time_ms
	_apply_events_until(time_ms)
	_prune_fading(time_ms)
	queue_redraw()


## 按回放时钟推进事件；时钟回退时自动重置
func update_time(time_ms: float) -> void:
	if time_ms < _clock_ms - 0.001:
		reset_to_time(time_ms)
		return
	_clock_ms = time_ms
	_apply_events_until(time_ms)
	_prune_fading(time_ms)
	if _enabled:
		queue_redraw()


func get_active_touch_count() -> int:
	return _active_touches.size()


func get_active_key_count() -> int:
	return _active_keys.size()


## 当前时刻活跃触摸的位置（touchId -> 映射后的坐标）
func get_touch_position(touch_id: int) -> Variant:
	if _active_touches.has(touch_id):
		return _active_touches[touch_id]["pos"]
	return null


## 查询 time_ms 时刻活跃触摸中距 target_x 最近的一个，用于把回放长条绑定到对应手指。
## 返回 {touchId, x}；该时刻无活跃触摸时返回空字典。
func find_touch_near_at(time_ms: float, target_x: float) -> Dictionary:
	var touches: Dictionary = {}
	var count := _touch_time.size()
	for i in range(count):
		if _touch_time[i] > time_ms:
			break
		var tid := _touch_id[i]
		if _touch_phase[i] == 2:
			touches.erase(tid)
		else:
			touches[tid] = _map_point(_touch_x[i], _touch_y[i])
	var best_id := -1
	var best_dist := INF
	var best_x := 0.0
	for tid in touches:
		var p: Vector2 = touches[tid]
		var d := absf(p.x - target_x)
		if d < best_dist:
			best_dist = d
			best_id = int(tid)
			best_x = p.x
	if best_id < 0:
		return {}
	return {"touchId": best_id, "x": best_x}


func _apply_events_until(time_ms: float) -> void:
	var touch_count := _touch_time.size()
	while _touch_cursor < touch_count and _touch_time[_touch_cursor] <= time_ms:
		_apply_touch_event(_touch_cursor)
		_touch_cursor += 1
	var key_count := _key_time.size()
	while _key_cursor < key_count and _key_time[_key_cursor] <= time_ms:
		_apply_key_event(_key_cursor)
		_key_cursor += 1


func _apply_touch_event(index: int) -> void:
	var event_time := _touch_time[index]
	var tid := _touch_id[index]
	var pos := _map_point(_touch_x[index], _touch_y[index])
	var phase := _touch_phase[index]
	if phase == 0:
		_active_touches[tid] = {
			"pos": pos,
			"down_ms": event_time,
			"trail": [{"t": event_time, "pos": pos}],
			"color_index": posmod(tid, TOUCH_COLORS.size()),
		}
	elif phase == 1:
		if _active_touches.has(tid):
			var state: Dictionary = _active_touches[tid]
			state["pos"] = pos
			var trail: Array = state["trail"]
			trail.append({"t": event_time, "pos": pos})
			while trail.size() > TRAIL_MAX_POINTS:
				trail.pop_front()
		else:
			# 缺失按下事件的移动事件：按当前位置建立活跃触摸
			_active_touches[tid] = {
				"pos": pos,
				"down_ms": event_time,
				"trail": [{"t": event_time, "pos": pos}],
				"color_index": posmod(tid, TOUCH_COLORS.size()),
			}
	elif phase == 2:
		if _active_touches.has(tid):
			var state: Dictionary = _active_touches[tid]
			_fading_touches.append({
				"pos": pos,
				"up_ms": event_time,
				"color_index": int(state["color_index"]),
			})
			_active_touches.erase(tid)
	else:
		GLogger.warning("未知触摸阶段: %d" % phase, "ReplayTouchOverlay")


func _apply_key_event(index: int) -> void:
	var event_time := _key_time[index]
	var token := _key_token[index]
	var lane := _key_lane[index]
	var down := _key_down[index] != 0
	if lane < 0 or lane >= _lane_centers.size():
		GLogger.warning("按键事件轨道越界: lane=%d, lanes=%d" % [lane, _lane_centers.size()], "ReplayTouchOverlay")
		return
	var pos := Vector2(_lane_centers[lane], _judge_line_y)
	if down:
		_active_keys[token] = {
			"pos": pos,
			"down_ms": event_time,
			"color_index": posmod(lane, TOUCH_COLORS.size()),
		}
	elif _active_keys.has(token):
		var state: Dictionary = _active_keys[token]
		_fading_keys.append({
			"pos": state["pos"],
			"up_ms": event_time,
			"color_index": int(state["color_index"]),
		})
		_active_keys.erase(token)


func _prune_fading(time_ms: float) -> void:
	for i in range(_fading_touches.size() - 1, -1, -1):
		if time_ms - float(_fading_touches[i]["up_ms"]) > FADE_LIFETIME_MS:
			_fading_touches.remove_at(i)
	for i in range(_fading_keys.size() - 1, -1, -1):
		if time_ms - float(_fading_keys[i]["up_ms"]) > FADE_LIFETIME_MS:
			_fading_keys.remove_at(i)


func _map_point(x: float, y: float) -> Vector2:
	var w := size.x
	var h := size.y
	if w <= 0.0 or h <= 0.0:
		return Vector2(x, y)
	return Vector2(x * w / _src_viewport.x, y * h / _src_viewport.y)


func _marker_color(color_index: int) -> Color:
	return TOUCH_COLORS[clampi(color_index, 0, TOUCH_COLORS.size() - 1)]


func _draw() -> void:
	if not _enabled or size.x <= 0.0 or size.y <= 0.0:
		return
	if _active_touches.is_empty() and _active_keys.is_empty() \
			and _fading_touches.is_empty() and _fading_keys.is_empty():
		return
	for state in _fading_touches:
		_draw_fading_marker(state)
	for state in _fading_keys:
		_draw_fading_marker(state)
	for tid in _active_touches.keys():
		_draw_touch(_active_touches[tid])
	for token in _active_keys.keys():
		_draw_key(_active_keys[token])


func _draw_touch(state: Dictionary) -> void:
	var color := _marker_color(int(state["color_index"]))
	var pos: Vector2 = state["pos"]
	var age := _clock_ms - float(state["down_ms"])
	var trail: Array = state["trail"]
	var keep_from := 0
	while keep_from < trail.size() and _clock_ms - float(trail[keep_from]["t"]) > TRAIL_LIFETIME_MS:
		keep_from += 1
	if keep_from > 0:
		trail = trail.slice(keep_from)
		state["trail"] = trail
	for point in trail:
		var t := float(point["t"])
		var life := clampf(1.0 - (_clock_ms - t) / TRAIL_LIFETIME_MS, 0.0, 1.0)
		var p: Vector2 = point["pos"]
		draw_circle(p, lerpf(5.0, TOUCH_RADIUS * 0.6, life), Color(color.r, color.g, color.b, 0.06 + 0.22 * life))
	if age >= 0.0 and age <= RIPPLE_LIFETIME_MS:
		var t_ratio := age / RIPPLE_LIFETIME_MS
		var ripple_radius := TOUCH_RADIUS + 10.0 + t_ratio * 30.0
		draw_arc(pos, ripple_radius, 0.0, TAU, 36, Color(color.r, color.g, color.b, (1.0 - t_ratio) * 0.55), 3.0, true)
	var pulse := 1.0 + 0.06 * sin(age * 0.006)
	draw_circle(pos, TOUCH_RADIUS * pulse, Color(color.r, color.g, color.b, 0.32))
	draw_arc(pos, TOUCH_RADIUS * pulse, 0.0, TAU, 36, Color(color.r, color.g, color.b, 0.95), 3.0, true)
	draw_circle(pos, TOUCH_RADIUS * 0.3, Color(1.0, 1.0, 1.0, 0.82))


func _draw_key(state: Dictionary) -> void:
	var color := _marker_color(int(state["color_index"]))
	var pos: Vector2 = state["pos"]
	var age := _clock_ms - float(state["down_ms"])
	if age >= 0.0 and age <= RIPPLE_LIFETIME_MS:
		var t_ratio := age / RIPPLE_LIFETIME_MS
		draw_arc(pos, KEY_RADIUS + 8.0 + t_ratio * 24.0, 0.0, TAU, 32, Color(color.r, color.g, color.b, (1.0 - t_ratio) * 0.5), 3.0, true)
	draw_circle(pos, KEY_RADIUS, Color(color.r, color.g, color.b, 0.3))
	draw_arc(pos, KEY_RADIUS, 0.0, TAU, 32, Color(color.r, color.g, color.b, 0.95), 3.0, true)
	draw_circle(pos, KEY_RADIUS * 0.32, Color(1.0, 1.0, 1.0, 0.82))


func _draw_fading_marker(state: Dictionary) -> void:
	var age := _clock_ms - float(state["up_ms"])
	if age < 0.0 or age > FADE_LIFETIME_MS:
		return
	var ratio := 1.0 - age / FADE_LIFETIME_MS
	var color := _marker_color(int(state["color_index"]))
	var pos: Vector2 = state["pos"]
	var radius := TOUCH_RADIUS + (1.0 - ratio) * 18.0
	draw_arc(pos, radius, 0.0, TAU, 32, Color(color.r, color.g, color.b, ratio * 0.4), 2.5, true)


func _to_float_packed(value: Variant) -> PackedFloat32Array:
	if value is PackedFloat32Array:
		return value
	if value is PackedFloat64Array:
		var src: PackedFloat64Array = value
		var out := PackedFloat32Array()
		out.resize(src.size())
		for i in range(src.size()):
			out[i] = float(src[i])
		return out
	if value is Array:
		return PackedFloat32Array(value)
	return PackedFloat32Array()


func _to_int_packed(value: Variant) -> PackedInt32Array:
	if value is PackedInt32Array:
		return value
	if value is PackedInt64Array:
		var src: PackedInt64Array = value
		var out := PackedInt32Array()
		out.resize(src.size())
		for i in range(src.size()):
			out[i] = int(src[i])
		return out
	if value is Array:
		return PackedInt32Array(value)
	return PackedInt32Array()
