## 音符触摸判定查找器
## 从活跃音符索引列表中找到最适合被判定的音符
## 无状态纯函数，可安全被 FlowArea 持有并反复调用
class_name NoteJudger
extends RefCounted

## 判定方式（枚举值即设置项 "judge_criteria" 的选项索引，两者必须一一对应）
## 说明：历史上曾有四种判定方式（最临近 / 最佳时机 / 距判定线最近 / 最佳时机(先现先判)），
## 后来只保留「最佳时机(先现先判)」；本枚举把「最临近」作为可选项加回，
## 默认值仍是「最佳时机(先现先判)」，保证既有玩家的判定手感不变。
## 键名不用旧版的 touch_judging_criteria：旧键的枚举语义与现在不同，
## 复用会让老配置迁移把旧值（如 0=最临近）搬进来，静默改掉老玩家的判定方式。
enum JudgeMode {
	## 最临近：水平矩形范围内，选与点击位置欧式距离最小的音符（垂直方向不限）
	NEAREST = 0,
	## 最佳时机(先现先判)：水平矩形范围内，选 note_y 最大（最靠近底部/最早到达）的音符
	BEST_TIMING_FIFO = 1,
}

## 默认判定方式：与 config.ini 的 judge_criteria 默认值保持一致
const DEFAULT_MODE: int = JudgeMode.BEST_TIMING_FIFO

## 判定方式的合法索引上界（= 选项个数 - 1），配置值越界时用它钳位
const MAX_MODE: int = JudgeMode.BEST_TIMING_FIFO

## 平行数组宿主（FlowArea 注入）：判定读取 _rt_cx/_rt_cy/_rt_flags/_st_start 与时间窗，无需对象
var flow_area: Object = null

## 同高判定容差（像素）：两音符中心 y 差值落在此范围内视为"同高"，
## 此时不再按"先现先判"决定，而按其与点击位置的远近作为次级优先级
const SAME_HEIGHT_TOLERANCE := 1.0

## 从活跃音符索引列表中找到最适合被判定的音符
## [param click_pos] 点击 / 触摸位置（屏幕坐标）
## [param active_indices] FlowArea 的候选 seq 索引数组
## [param note_judge_width] 判定宽度：矩形全宽（半宽 = note_judge_width / 2）
## [param mode] JudgeMode 枚举值（int）；越界/未知值一律按默认方式处理
## 返回最优 seq 索引；若无满足条件的音符则返回 -1
func find_best_note_index(click_pos: Vector2, active_indices: Array,
		note_judge_width: float, mode: int = DEFAULT_MODE) -> int:
	# 生产 FlowArea 委托 C# 核心计算；保留下方旧路径供单元测试的轻量假宿主使用
	if flow_area != null and flow_area.has_method("find_best_note_core"):
		return flow_area.find_best_note_core(click_pos, active_indices, note_judge_width, mode)
	if mode == JudgeMode.NEAREST:
		return _find_nearest(click_pos, active_indices, note_judge_width)
	return _find_best_timing_fifo(click_pos, active_indices, note_judge_width)

## 最临近：水平矩形范围内，选与点击位置欧式距离最小的音符
## 垂直方向不做限制（全屏范围），因此点击时更"跟手"，不会被远处先落的音符抢走
func _find_nearest(click_pos: Vector2, active_indices: Array, note_judge_width: float) -> int:
	var best_index: int = -1
	var best_dist: float = INF
	var half_width: float = note_judge_width * 0.5
	var rt_cx: PackedFloat32Array = flow_area._rt_cx
	var rt_cy: PackedFloat32Array = flow_area._rt_cy
	var rt_flags: PackedByteArray = flow_area._rt_flags
	var st_start: PackedFloat32Array = flow_area._st_start
	var window_ms: float = flow_area.judge_window_ms
	var current_time: float = flow_area._synced_current_time

	for i in active_indices:
		if rt_flags[i] & (flow_area.F_HELD | flow_area.F_JUDGED | flow_area.F_REMOVED):
			continue

		# 统一水平过滤：矩形半宽
		if abs(rt_cx[i] - click_pos.x) > half_width:
			continue

		# 判定有效区（时间窗）：音符起始时间比当前播放时间早超过 window_ms 则跳过，
		# 防止点击提前判定到过远的音符；已过线音符差值为负，天然不受影响，无需特殊处理
		if window_ms > 0.0 and (st_start[i] - current_time) > window_ms:
			continue

		var dist: float = click_pos.distance_to(Vector2(rt_cx[i], rt_cy[i]))
		if dist < best_dist:
			best_dist = dist
			best_index = i

	return best_index

## 最佳时机(先现先判)：水平矩形范围内，选 note_y 最大（最靠近底部/最早到达）的音符
## 同高（y 差值在 SAME_HEIGHT_TOLERANCE 内）时按与点击位置的水平距离决定，防止并排音符乱序
func _find_best_timing_fifo(click_pos: Vector2, active_indices: Array, note_judge_width: float) -> int:
	var best_index: int = -1
	var best_y: float = -INF        # 当前最优音符的 y（越大越靠底部/越早到达）
	var best_click_dist_x: float = INF  # 同高时最优音符到点击位置的水平距离（次级优先级）
	var half_width: float = note_judge_width * 0.5
	var rt_cx: PackedFloat32Array = flow_area._rt_cx
	var rt_cy: PackedFloat32Array = flow_area._rt_cy
	var rt_flags: PackedByteArray = flow_area._rt_flags
	var st_start: PackedFloat32Array = flow_area._st_start
	var window_ms: float = flow_area.judge_window_ms
	var current_time: float = flow_area._synced_current_time

	for i in active_indices:
		if rt_flags[i] & (flow_area.F_HELD | flow_area.F_JUDGED | flow_area.F_REMOVED):
			continue

		# 统一水平过滤：矩形半宽
		if abs(rt_cx[i] - click_pos.x) > half_width:
			continue

		# 判定有效区（时间窗）：音符起始时间比当前播放时间早超过 window_ms 则跳过，
		# 防止点击提前判定到过远的音符；已过线音符差值为负，天然不受影响，无需特殊处理
		if window_ms > 0.0 and (st_start[i] - current_time) > window_ms:
			continue

		var center_y: float = rt_cy[i]

		if best_index < 0:
			best_index = i
			best_y = center_y
			best_click_dist_x = abs(rt_cx[i] - click_pos.x)
			continue

		# 主判据（先现先判）：明显更早到达（y 明显更大）的音符优先，防止跳过早期音符
		if center_y - best_y > SAME_HEIGHT_TOLERANCE:
			best_index = i
			best_y = center_y
			best_click_dist_x = abs(rt_cx[i] - click_pos.x)
		# 当前音符明显更晚到达（y 明显更小），保留原最优
		elif best_y - center_y <= SAME_HEIGHT_TOLERANCE:
			# 次级判据：面对同在判定区域的同高音符，优先判离点击位置最近的音符
			var click_dist: float = abs(rt_cx[i] - click_pos.x)
			if click_dist < best_click_dist_x:
				best_index = i
				best_y = center_y
				best_click_dist_x = click_dist

	return best_index
