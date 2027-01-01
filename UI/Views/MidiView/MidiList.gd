## MIDI视图
## 显示选中歌曲下的所有MIDI谱面列表
extends BaseScrollList

class_name MidiList

## 当前显示的 MIDI 缓存键列表（只存键名，不长期持有 MidiData 实例，按需经 DataMGR 水合）
var current_midi_keys: Array[String] = []

var last_selection:int = -1 # 上一次选中的节点
var _collapsed: bool = false # 列表是否处于收起状态
var _prev_scroll: int = 0  # 上帧滚动位置，变化说明有人在动列表
var _last_item_width: float = 0.0

# MidiView

func _ready() -> void:
	work_state = UIStateManager.UIState.MIDI_VIEW
	snap_offset_y = 0
	super._ready()

	# 列表尺寸变化（窗口/分栏宽度变化）时同步更新项高与指示点尺寸
	resized.connect(refresh_responsive_layout)

	# 注册主题应用者：指示点颜色随主题刷新（选中=暗色，未选中=亮色）
	ThemeMGR.register_theme_applier(self)
	apply_theme()

func _exit_tree() -> void:
	ThemeMGR.unregister_theme_applier(self)

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）：刷新全部指示点颜色
func apply_theme() -> void:
	_apply_indicator_colors()

## 指示点颜色：active（选中）= text_primary，inactive = text_primary 半透明。
## 用 text_primary 而非写死白色，浅色模式下才会自动翻成深色点（写死白色在浅底上不可见）
func get_indicator_color(active: bool) -> Color:
	var tp := ThemeMGR.get_color("text_primary")
	return tp if active else Color(tp.r, tp.g, tp.b, 0.28)

## 按选中态刷新全部指示点颜色
func _apply_indicator_colors() -> void:
	if GlobalNodes.midi_view.indicators:
		for i in GlobalNodes.midi_view.indicators.get_child_count():
			var point := GlobalNodes.midi_view.indicators.get_child(i) as ColorRect
			if point:
				point.color = get_indicator_color(i == selected_item)

## 当前项可用宽度（列表视口宽；尚未布局时回退到上次宽度）
func get_item_width() -> float:
	if size.x > 0.0:
		return size.x
	if _last_item_width > 0.0:
		return _last_item_width
	return 679.0

## 按当前列表宽度重排全部项与指示点（响应视口/布局变化）
func refresh_responsive_layout() -> void:
	if not is_inside_tree():
		return
	if size.x > 0.0:
		_last_item_width = size.x
	var item_w := get_item_width()
	for item in list_items:
		item.call("apply_responsive_layout", item_w)
	_update_indicator_layout()

func _update_indicator_layout() -> void:
	var k := get_responsive_scale()
	var ind: VBoxContainer = GlobalNodes.midi_view.indicators
	ind.add_theme_constant_override("separation", roundi(9.0 * k))
	ind.custom_minimum_size = Vector2(50.0 * k, 200.0 * k)
	for child in ind.get_children():
		if child is ColorRect:
			(child as ColorRect).custom_minimum_size = Vector2(20.0 * k, 20.0 * k)
	if selected_item >= 0:
		ind.offset_transform_position.y = _compute_indicator_offset(selected_item)

# 加载midi
## preferred_id 非空时（导航恢复预选），构建完成后选中对应 midi；找不到或为空则默认选中第一项
func load_midi(midis: Array[MidiData], preferred_id: String = "") -> void:
	current_midi_keys.clear()
	for midi in midis:
		var key := DataManager.key_of(midi)
		if not key.is_empty():
			current_midi_keys.append(key)
	_refresh_display()
	
	await get_tree().process_frame
	refresh_responsive_layout()
	_collapsed = false
	_prev_scroll = scroll_vertical  # 重置滚动追踪
	if preferred_id != "":
		var target := -1
		for i in current_midi_keys.size():
			var midi := get_midi_at(i)
			if midi != null and midi.id == preferred_id:
				target = i
				break
		select_item(target if target >= 0 else 0)
	else:
		select_item(0)
	for item in list_items:
		item.set_expanded(true)
	need_snap = true

## 刷新所有谱面项的元数据展示（在线元数据更新后调用，不重建列表、不丢失滚动位置）
func refresh_metadata() -> void:
	for item in list_items:
		if item.has_method("refresh_metadata"):
			item.call("refresh_metadata")

# 是否有有效选中项（调用方在 get_selection() 前用它判空，避免无选中时的 warning）
func has_selection() -> bool:
	return selected_item >= 0 and selected_item < current_midi_keys.size()

## 按索引取对应 MidiData（经 DataMGR 水合；调用方只作临时使用，不得长期缓存）
func get_midi_at(index: int) -> MidiData:
	if index < 0 or index >= current_midi_keys.size():
		return null
	return DataMGR.get_midi_by_id(current_midi_keys[index])

## 从当前列表移除指定谱面键（不重建列表，调用方随后自行刷新显示）
func erase_midi(midi: MidiData) -> void:
	var key := DataManager.key_of(midi)
	var index := current_midi_keys.find(key)
	if index >= 0:
		current_midi_keys.remove_at(index)

# 返回当前的选择
func get_selection() -> MidiData:
	if selected_item == -1:
		GLogger.warning("未选择Midi", "MidiList")
		return null
	return get_midi_at(selected_item)

## 清理指定 MIDI 的运行时缓存（parsed_notes + GameSequence + 播放管理器）
## 用于切换 MidiList 项或离开 MidiView 时释放内存，避免浏览多个大 MIDI 后累积
## 注意：仅当 pm.current_midi_data == midi 时才 unload，避免误清其他 MIDI 的播放状态
func cleanup_midi_cache(midi: MidiData) -> void:
	if midi == null:
		return
	var ksm := ServiceHub.keys
	if ksm != null:
		ksm.clear_sequences()
	var pm := ServiceHub.playback
	if pm != null and pm.current_midi_data == midi and pm.has_method("unload_midi"):
		pm.unload_midi()
	midi.clear_parsed_notes()

## 清空列表
func _clear_list() -> void:
	clear_items()

	# 清空指示器
	for child in GlobalNodes.midi_view.indicators.get_children():
		child.free() # 因为初始化指示器时根据索引位置来设置颜色的，所以得立即清除

	selected_item = -1

## 展开状态下被滚动了 → 立即收起
func _process(delta):
	super._process(delta)
	# 只有列表可见且滚动值不是被布局变化钳制时，变化才算用户滚动。
	# 简介展开/收起会改变列表尺寸并钳制滚动值，若当成滚动会误收起列表并清空选中。
	if not _collapsed and not _snap_active and not _scroll_clamped_by_layout \
			and visible and scroll_vertical != _prev_scroll:
		_show_midi_list()
	_prev_scroll = scroll_vertical

func _show_midi_list(_index: int = -1) -> void:
	if current_midi_keys.size() == 1:
		return
	if not _collapsed:
		# 展开 → 收起全部
		_collapsed = true
		if selected_item != -1:
			last_selection = selected_item
			get_selected_node().button.button_pressed = false
		selected_item = -1
		for item in list_items:
			item.set_expanded(false)
		need_snap = false
	else:
		# 收起 → 展开全部
		_collapsed = false
		_prev_scroll = scroll_vertical  # 重置滚动追踪
		var target := _index if _index >= 0 else last_selection
		if target >= 0 and target < list_items.size():
			selected_item = target
			last_selection = target
			get_selected_node().button.button_pressed = true
		for item in list_items:
			item.set_expanded(true)
		need_snap = true
		# 指示器移到选中项
		if GlobalNodes.midi_view.indicators and selected_item != -1:
			AniMGR.create_managed_tween(self).tween_property(GlobalNodes.midi_view.indicators, "offset_transform_position:y", _compute_indicator_offset(selected_item), 0.35)

func _previous() -> void:
	if current_midi_keys.size() != 1:
		select_item(selected_item - 1)

func _next() -> void:
	if current_midi_keys.size() != 1:
		select_item(selected_item + 1)

## 计算指示器偏移
func _compute_indicator_offset(index: int) -> float:
	var pitch: float = 29.0 * get_responsive_scale()
	var count: int = GlobalNodes.midi_view.indicators.get_child_count()
	if count <= 1:
		return 0.0
	return (float(floori(count * 0.5) - index)) * pitch + pitch * 0.5

## 刷新显示
func _refresh_display() -> void:
	# 清空现有项
	_clear_list()

	# 先剔除无法水合的键，保证 current_midi_keys、list_items 与指示器三者下标一致
	var valid_keys: Array[String] = []
	var valid_midis: Array[MidiData] = []
	for key in current_midi_keys:
		var midi := DataMGR.get_midi_by_id(key)
		if midi == null:
			continue
		valid_keys.append(key)
		valid_midis.append(midi)
	current_midi_keys = valid_keys

	# 添加新项
	var counter = 0
	var bg = ButtonGroup.new()

	for midi in valid_midis:
		var item = create_and_add_item(midi.id, "midi")
		if item:
			# 添加指示器点
			var point = ColorRect.new()
			point.name = "Indicator"
			var point_px := 20.0 * get_responsive_scale()
			point.custom_minimum_size = Vector2(point_px, point_px)
			point.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
			point.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			point.color = get_indicator_color(false)

			GlobalNodes.midi_view.indicators.add_child(point)

			item.setup_with_midi(self, midi, counter, bg)
			counter += 1
	# 首次默认选第一项后，按选中态统一着色
	_apply_indicator_colors()
	_update_indicator_layout.call_deferred()

func remove_selected_midi():
	var removed_index = selected_item
	if removed_index >= 0 and removed_index < current_midi_keys.size():
		current_midi_keys.remove_at(removed_index)
	_refresh_display()

	if not list_items.size():
		UiStatMGR.go_back()
		return

	# 重建后默认选中并展开剩余项（与 load_midi 行为一致）
	await get_tree().process_frame
	refresh_responsive_layout()
	_collapsed = false
	_prev_scroll = scroll_vertical
	var target = mini(removed_index, list_items.size() - 1)
	select_item(target)
	for item in list_items:
		item.set_expanded(true)
	GlobalNodes.midi_view.indicators.offset_transform_position.y = _compute_indicator_offset(selected_item)
	need_snap = true
