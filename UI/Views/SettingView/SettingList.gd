extends BaseScrollList
class_name SettingList

## 恢复默认配置完成：由 SettingView 重新加载设置列表
signal restore_defaults_applied

var item_separator: String = "res://UI/Views/SettingView/Seperator.tscn"
var setting_items: Dictionary = {}  # 存储所有设置项，键为id，值为SettingItem

const OnlineCache := preload("res://Core/OnlineContentCache.gd")
const ReplayDiagnosticsLib := preload("res://Game/ReplayDiagnostics.gd")
const VALUE_BUTTON_SCENE := preload("res://UI/Views/SettingView/ValueButton.tscn")
# 在线内容缓存与日志目录大小在后台线程统计，避免设置页初始化时扫描磁盘
var _cache_size_gen: int = 0
var _cache_size_value: int = -1
var _log_size_gen: int = 0
var _log_size_value: int = -1

# 受难度预设控制的生成设置项（未进入编辑模式时锁定）
const DIFFICULTY_LOCKED_IDS: Array[String] = [
	"lane_count",
	"min_block_spacing",
	"near_note_slide_window_seconds",
	"perfect_time",
	"great_time",
	"good_time",
	"bad_time",
	"instant_block_max_time",
	"short_block_max_time",
	"long_block_max_time",
	"long_block_length_scaling",
	"default_track_preset",
	"max_simultaneous_blocks",
	"min_tap_interval",
	"min_touch_cooldown_time",
	"max_touch_move_speed",
	"max_block_coalesce_time",
]
const DIFFICULTY_PRESET_ID: String = "difficulty_preset"
const DIFFICULTY_CFG_KEY: String = "difficulty"

# 音符颜色的互斥关系：随机音符颜色开启时，统一颜色才有意义、三个单色设置被随机值覆盖；
# 关闭随机时反过来。两者只能改一边，否则用户会以为改了单色却被随机值顶掉。
const NOTE_COLOR_RANDOM_ID: String = "randomize_block_color"
const NOTE_COLOR_SYNC_ID: String = "sync_color_across_block_type"
const NOTE_COLOR_SINGLE_IDS: Array[String] = [
	"instant_block_color",
	"short_block_color",
	"long_block_color",
]

# 进入 SettingView 时的配置快照（setting_id → 原始值，类型已转换好）
var _initial_config: Dictionary = {}
# 当前待保存的配置（setting_id → 已转换好类型的最终值）
var _pending_config: Dictionary = {}
# 防止「重置内置资源」确认/执行期间重复点击
var _reload_builtin_running: bool = false
# 防止「恢复默认配置」确认/执行期间重复点击
var _restore_default_running: bool = false
# 难度预设是否处于编辑模式（可修改受控生成设置）
var _difficulty_edit_mode: bool = false
# 正在批量应用难度预设，避免响应自身发出的 config_changed
var _applying_difficulty_preset: bool = false
# 防止「刷新所有歌曲信息」运行期间重复点击
var _refresh_chart_info_running: bool = false
# 用户在进度界面点击取消后置位，由刷新协程在页/条目间隙检查
var _refresh_chart_info_cancel_requested: bool = false
# 封面保存位置迁移进行中与取消标记
var _cover_location_running: bool = false
var _cover_location_cancel_requested: bool = false

# 即时型设置的运行时应用器注册表（由设置数据的 "applier" 字段引用）
# 键为 applier 名，值为 Callable(id, converted_value)；仅负责把变更应用到运行时
var APPLIERS: Dictionary = {}

var setting_groups: Array = []

func _ready() -> void:
	setting_groups = SettingGroupsData.get_setting_groups()
	work_state = UIStateManager.UIState.SETTINGS_VIEW
	super._ready()
	get_v_scroll_bar().value_changed.connect(func (_v):
		# 列表被隐藏时（如切到「关于」面板）不做按钮联动：
		# 隐藏期间容器仍可能程序性钳制滚动值，会误触发 toggled 把面板强行切回列表
		if not visible:
			return
		var btns = %ShortCutBtns.get_children()
		var idx = _get_current_para_sepa_idx()
		# 边界检查：分组索引超出快捷按钮数量时跳过
		if idx < 0 or idx >= btns.size():
			return
		var tBtn: Button = btns[idx]
		# await get_tree().process_frame
		if tBtn.get_parent().has_meta("snaping"):
			return

		if tBtn and not tBtn.button_pressed:
			for b in btns:
				b.set_block_signals(true)
				b.call_deferred("set_block_signals", false)
				# 取消所有 ShortCut 按钮的焦点，避免 focus 样式残留
				# release_focus 内部会判断是否持有焦点，对未持有焦点的按钮调用是安全的
				b.release_focus()
			tBtn.button_pressed = true
	)

	# 监听难度变更：SettingView 缓存不重跑 load_settings，需主动刷新 5 个受控项
	if not EvtBus.config_changed.is_connected(_on_difficulty_config_changed):
		EvtBus.config_changed.connect(_on_difficulty_config_changed)

	# 「网络连接」项的展示跟随 NetManager 的连接状态（含自动重试 / 延迟测量 / 手动重试）
	if not EvtBus.online_state_changed.is_connected(_on_net_state_changed):
		EvtBus.online_state_changed.connect(_on_net_state_changed)

	# 语言切换后重建设置列表（名称/描述/选项全部按新语言重算）
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)

	# 即时型设置应用器：与设置数据里的 "applier" 字段对应（"何时/如何生效"随数据声明，而非硬编 if id==）
	APPLIERS = {
		"theme_preset": func(_id: String, v: Variant) -> void: _apply_theme_preset(v),
		"appearance": func(_id: String, v: Variant) -> void: _apply_appearance(v),
		"advanced_visibility": func(_id: String, _v: Variant) -> void: _apply_advanced_visibility(),
		"cover_save_location": func(_id: String, v: Variant) -> void: _apply_cover_save_location(v),
	}

## 语言切换回调：按新的语言文本重建列表，保留当前待保存值与初始快照
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	call_deferred("_reload_for_language")


## 记录当前焦点所属设置项与相对路径，重建列表后据此恢复焦点
func _capture_setting_focus() -> Dictionary:
	var viewport := get_viewport()
	if viewport == null:
		return {}
	var focus_owner := viewport.gui_get_focus_owner()
	if focus_owner == null:
		return {}
	for setting_id in setting_items:
		var item: SettingItem = setting_items[setting_id]
		if item == null or not is_instance_valid(item):
			continue
		if focus_owner == item or item.is_ancestor_of(focus_owner):
			return {"id": setting_id, "root": "item", "path": item.get_path_to(focus_owner)}
		var value_node: Control = item.value_node
		if value_node != null and is_instance_valid(value_node) \
				and (focus_owner == value_node or value_node.is_ancestor_of(focus_owner)):
			return {"id": setting_id, "root": "value_node", "path": value_node.get_path_to(focus_owner)}
	return {}

## 按记录恢复重建后的焦点；节点不存在、不可见或不可聚焦时跳过
func _restore_setting_focus(state: Dictionary) -> void:
	if state.is_empty():
		return
	var setting_id := str(state.get("id", ""))
	var item: SettingItem = setting_items.get(setting_id)
	if item == null or not is_instance_valid(item):
		return
	var root: Node = item if str(state.get("root", "")) == "item" else item.value_node
	if root == null or not is_instance_valid(root):
		return
	var target: Node = root
	var path: NodePath = state.get("path", NodePath())
	if not path.is_empty():
		target = root.get_node_or_null(path)
	if target is Control:
		var control := target as Control
		if control.is_visible_in_tree() and control.focus_mode != Control.FOCUS_NONE:
			control.grab_focus()

func _reload_for_language() -> void:
	if not is_inside_tree():
		return
	var initial := _initial_config.duplicate(true)
	var pending := _pending_config.duplicate(true)
	var scroll := get_v_scroll_bar().value
	var focus_state := _capture_setting_focus()
	load_settings(pending)
	_initial_config = initial
	# 重建后的布局与滚动范围到下一帧才更新，先等布局完成再恢复滚动与焦点
	await get_tree().process_frame
	if not is_inside_tree():
		return
	var bar := get_v_scroll_bar()
	bar.value = clampf(scroll, 0.0, maxf(bar.max_value - bar.page, 0.0))
	_restore_setting_focus(focus_state)


# 传入配置字典加载界面
func load_settings(setting: Dictionary = {}):
	# 清空现有项目
	clear_items()
	# clear_items 只做 queue_free（帧末才真正释放），若在同一帧内重建，
	# 旧节点仍留在容器里会和新建项重叠，故这里立刻把它们摘出容器
	_purge_container_children()
	setting_items.clear()
	separators.clear()

	# 初始化配置快照和待保存配置
	_initial_config = setting.duplicate(true)
	_pending_config = setting.duplicate(true)

	# 遍历所有分组
	var show_advanced := _is_advanced_visible()
	for group in setting_groups:
		# 添加分隔符
		_add_separator()

		# 添加该组的所有设置项
		for setting_data in group.settings:
			# 跳过未实装的设置项（不创建 UI，实装后改 not_implemented=false 即可恢复）
			if setting_data.get("not_implemented", false):
				continue
			# 「显示高级设置项」关闭时，高级项压根不建节点，等用户开启后再懒创建
			# （见 _apply_advanced_visibility）。目的是缩短首次进入设置页的构建耗时
			if setting_data.get("advanced", false) and not show_advanced:
				continue
			var init_value = _pending_config.get(setting_data.id, null)
			add_setting_item(setting_data, init_value)

	# 应用高级设置项可见性（根据 show_advanced_settings 的值）
	_apply_advanced_visibility()

	# 规范化难度预设（无效/旧配置 id 回退到可用预设并同步生成设置）
	_normalize_difficulty_preset_state()
	# 应用难度预设锁定（值已由 load_settings 从文件读入，仅切换锁定态）
	_apply_difficulty_lock_state(true)

	# 应用音符颜色的互斥锁定（随机 → 统一 / 单色 二选一）
	_apply_note_color_dependency_state()

	# 清除缓存/日志按钮的文案带实时占用大小，每次重建设置列表时刷新
	_refresh_cache_clear_button()
	_refresh_log_clear_button()
	_refresh_chart_info_button()

	# 连接状态项同理：文案/按钮态取决于 NetManager 当前状态，重建设置列表时同步一次
	_refresh_connection_item()

var separators = []
@onready var separator_scene = load(item_separator)
func _add_separator():
	# 加载并添加分隔符
	if separator_scene:
		var separator = separator_scene.instantiate()
		container.add_child(separator)
		separators.append(separator)
		separator = separator_scene.instantiate()
		container.add_child(separator)
		separators.append(separator)

## 立刻把容器内的所有子节点摘出（remove_child 会同步触发 _exit_tree）并排队释放。
## SettingItem 的值控件是它在容器里的兄弟节点，由 _exit_tree 一并 queue_free；
## 即使它已被标记删除，这里再摘一次也是幂等的。
func _purge_container_children() -> void:
	if container == null:
		return
	for child in container.get_children():
		container.remove_child(child)
		child.queue_free()
	list_items.clear()

func _get_current_para_sepa_idx():
	# 每个分组的分界线是 separators[2*idx]（_add_separator 给每个分组添加两个 separator）
	# 当分界线越过视口中线（向上越过进入上半屏）时切换到对应按钮
	# 即：找到第一个仍在视口下半屏的分界线，它的前一个分组就是当前分组
	var viewport_mid_y := get_global_rect().get_center().y
	var group_count := floori(separators.size() / 2.0)
	for i in range(group_count):
		if separators[i * 2].global_position.y > viewport_mid_y:
			return max(i - 1, 0)
	# 所有分界线都已越过中线，已滚动到最后一个分组
	return group_count - 1

func _process(delta: float) -> void:
	super._process(delta)

func add_setting_item(setting_data: Dictionary, init_value: Variant = ""):
	# 创建设置项
	var setting_item: SettingItem = create_and_add_item(setting_data.id, "SettingItem")
	# 注入 SettingList 引用，供 on_click / options_provider 回调使用
	setting_item.setting_list = self

	# 解析值类型
	var value_type: SettingItem.ValueType = SettingItem.ValueType.TYPE_LINE_EDIT
	match setting_data.type:
		"TYPE_OPTION":
			value_type = SettingItem.ValueType.TYPE_OPTION
		"TYPE_COLOR":
			value_type = SettingItem.ValueType.TYPE_COLOR
		"TYPE_LINE_EDIT":
			value_type = SettingItem.ValueType.TYPE_LINE_EDIT
		"TYPE_BUTTON":
			value_type = SettingItem.ValueType.TYPE_BUTTON
		"TYPE_PRESET":
			value_type = SettingItem.ValueType.TYPE_PRESET

	# 按当前界面语言取名称与简短双语描述（当前语言 + 英文）
	var display_name = _setting_display_name(setting_data)
	var description = _setting_description(setting_data)

	# 设置初始值：默认值只来自 config.ini（经 SettingsMapper 转成 _pending_config），
	# 数据表不再声明 default_value。不持久化到 INI 的项（主题/外观/背景图）在下面各自兜底。
	var initial_value = init_value if init_value != null and str(init_value) != "" else null
	# theme_preset 不持久化到 INI，从 ThemeManager 读取当前主题名作为初始值，确保下拉框选中当前主题
	if setting_data.id == "theme_preset" and (initial_value == null or str(initial_value) == ""):
		initial_value = ThemeMGR.get_theme_name()
	# appearance 同样从 ThemeManager 读取当前外观模式，映射为选项索引（0=深色 / 1=浅色）
	if setting_data.id == "appearance":
		initial_value = 1 if ThemeMGR.get_appearance() == "light" else 0

	# 读取 JSON 中声明的回调方法名
	var on_click_method := String(setting_data.get("on_click", ""))
	var options_provider_method := String(setting_data.get("options_provider", ""))

	# 调用 setup_item 方法（传入回调方法名供自动连接）
	setting_item.setup_item(
		setting_data.id,
		display_name,
		description,
		value_type,
		initial_value,
		on_click_method,
		options_provider_method
	)

	# 处理未声明 options_provider 的 TYPE_OPTION（静态 options / dynamic_options 空列表 / 自定义缓动）
	if value_type == SettingItem.ValueType.TYPE_OPTION and options_provider_method == "":
		_setup_static_options(setting_item, setting_data, initial_value)
	elif value_type == SettingItem.ValueType.TYPE_COLOR:
		var enable_alpha = setting_data.get("edit_alpha", false)
		setting_item.set_color_picker_options(enable_alpha, false, false)
		# 设置初始颜色值
		if initial_value is String and initial_value.is_valid_html_color():
			setting_item.set_value(Color(initial_value))
	elif value_type == SettingItem.ValueType.TYPE_LINE_EDIT:
		if setting_data.get("unit"):
			setting_item.set_line_edit_properties("", false, setting_data.unit)

	# 连接值改变信号（按钮类型若声明了 on_click 则不走 value_changed，但仍连接以兼容）
	setting_item.connect("value_changed", Callable(self, "_on_setting_value_changed"))
	setting_item.connect("value_committed", Callable(self, "_on_setting_value_committed"))
	if value_type == SettingItem.ValueType.TYPE_PRESET:
		setting_item.connect("preset_selected", Callable(self, "_on_difficulty_preset_selected"))
		setting_item.connect("preset_action", Callable(self, "_on_difficulty_preset_action"))
		setting_item.connect("preset_renamed", Callable(self, "_on_difficulty_preset_renamed"))

	# 存储到字典中
	setting_items[setting_data.id] = setting_item


## 设置项显示名称：英文用 name_en，其余语言按当前 locale 翻译 name_zh
func _setting_display_name(setting_data: Dictionary) -> String:
	var zh := String(setting_data.get("name_zh", setting_data.get("name_en", "")))
	if I18n.get_locale_code() == "en":
		var en := String(setting_data.get("name_en", ""))
		return en if not en.is_empty() else I18n.t(zh)
	return I18n.t(zh)


## 设置项描述：按当前界面语言显示单语言文本
func _setting_description(setting_data: Dictionary) -> String:
	var zh := String(setting_data.get("description", ""))
	return I18n.t(zh)


# 为未声明 options_provider 的 TYPE_OPTION 设置静态选项
func _setup_static_options(setting_item: SettingItem, setting_data: Dictionary, initial_value: Variant) -> void:
	var option_texts = []

	if setting_data.get("dynamic_options", false) and setting_data.get("options", []).is_empty():
		# 动态 options 为空且未声明 provider，先占位
		option_texts = ["Loading..."]
	elif setting_data.get("is_custom_easing", false):
		# 自定义缓动选项，从 EasingMapper 动态生成
		var easing_type = setting_data.get("easing_type", "func")
		var easing_options = []
		if easing_type == "func":
			easing_options = EasingMapper.get_func_options()
		elif easing_type == "phase":
			easing_options = EasingMapper.get_phase_options()
		for easing_opt in easing_options:
			option_texts.append(easing_opt.display_name)
	else:
		# 静态 options：保留中文原文作为翻译 key，由控件自动翻译显示
		for option in setting_data.options:
			option_texts.append(String(option.get("text_zh", option.get("text_en", ""))))

	# 选中初始值对应的索引：声明 option_values 的项先按实际值匹配，
	# 仅未声明 option_values 的项才把整数/数字字符串当选项索引（如 language / appearance）
	var default_index = 0
	var option_values: Array = setting_data.get("option_values", [])
	if setting_data.get("is_custom_easing", false):
		if initial_value is String:
			var easing_type = setting_data.get("easing_type", "func")
			var easing_options = []
			if easing_type == "func":
				easing_options = EasingMapper.get_func_options()
			elif easing_type == "phase":
				easing_options = EasingMapper.get_phase_options()
			for i in range(easing_options.size()):
				if easing_options[i].name.to_upper() == initial_value.to_upper():
					default_index = i
					break
	elif initial_value != null:
		var matched_index := -1
		if not option_values.is_empty():
			for i in range(option_values.size()):
				if str(option_values[i]).to_lower() == str(initial_value).to_lower():
					matched_index = i
					break
			if matched_index < 0:
				for i in range(setting_data.get("options", []).size()):
					var option_data = setting_data.get("options", [])[i]
					if option_data.has("value") and str(option_data["value"]).to_lower() == str(initial_value).to_lower():
						matched_index = i
						break
		if matched_index >= 0:
			default_index = matched_index
		elif option_values.is_empty() and (initial_value is int or (initial_value is String and initial_value.is_valid_int())):
			default_index = clampi(int(initial_value), 0, maxi(option_texts.size() - 1, 0))
		elif initial_value is String:
			var idx = option_texts.find(initial_value)
			if idx >= 0:
				default_index = idx

	setting_item.set_options(option_texts, default_index)

func _on_setting_value_changed(id: String, value: Variant):
	# 按钮类型若声明了 on_click 已直接走 on_click 回调，不会触发此分支
	# 未声明 on_click 的按钮会 emit value_changed(id, null)，此处忽略
	var item: SettingItem = setting_items.get(id)
	if item and item.value_type == SettingItem.ValueType.TYPE_BUTTON:
		return

	GLogger.debug("设置项 %s 值变更: %s" % [id, str(value)], "SettingList")

	# 转换值（索引→实际值、类型转换）
	var converted_value = _convert_setting_value(id, value)
	if converted_value == null:
		return  # 转换失败（如颜色不完整），跳过

	# 数值项超界时钳制到边界，避免输入被静默丢弃
	var clamped_value = SettingsMapper.clamp_value(id, converted_value)
	if str(clamped_value) != str(converted_value):
		GLogger.info("设置项 %s 超出范围，已钳制: %s -> %s" % [id, str(converted_value), str(clamped_value)], "SettingList")
		converted_value = clamped_value

	if not SettingsMapper.validate_value(id, converted_value):
		GLogger.warning("设置项 %s 值非法，已拒绝: %s" % [id, str(converted_value)], "SettingList")
		return

	_pending_config[id] = converted_value
	GLogger.debug("待保存配置: %s = %s" % [id, str(converted_value)], "SettingList")

	# 随机音符颜色开关翻转后，立刻刷新另一侧的可用状态
	if id == NOTE_COLOR_RANDOM_ID:
		_apply_note_color_dependency_state()

	# 即时型设置（数据里 apply_mode == "immediate"）：切换即生效，不等待退出
	var data: Dictionary = _find_setting_data(id)
	if data.get("apply_mode", "on_exit") == "immediate":
		_apply_setting_runtime(id, data, converted_value)
		# 语言切换立即落盘，避免退出设置页前进程被终止导致设置丢失
		if id == "language":
			_persist_language_immediate(converted_value)

## 行编辑结束（失焦/回车）后按钳制并规范化后的待保存值回填显示文本
func _on_setting_value_committed(id: String) -> void:
	if not _pending_config.has(id):
		return
	var item: SettingItem = setting_items.get(id)
	if item == null or item.value_type != SettingItem.ValueType.TYPE_LINE_EDIT:
		return
	item.set_value(_pending_config[id])

## 即时型设置的运行时应用：优先走声明式 applier，否则默认写回 ConfigManager（通用映射设置）
func _apply_setting_runtime(id: String, data: Dictionary, converted: Variant) -> void:
	var applier_name := String(data.get("applier", ""))
	if not applier_name.is_empty() and APPLIERS.has(applier_name):
		APPLIERS[applier_name].call(id, converted)
		return
	if SettingsMapper.mappings.has(id):
		var m: Dictionary = SettingsMapper.mappings[id]
		ServiceHub.config.set_value_and_notify(m["key"], converted)

## 语言切换立即写入 settings.ini，避免退出设置页前进程退出丢失；
## 仅同步语言的初始快照，避免退出设置页时重复比较/通知，其它待保存项保持不变
func _persist_language_immediate(converted: Variant) -> void:
	var cm := ServiceHub.config
	if cm == null:
		GLogger.warning("语言即时写入跳过: ConfigManager 不可用", "SettingList")
		return
	var key := "language"
	var section := cm.get_section_of(key)
	if section.is_empty():
		GLogger.warning("语言即时写入跳过: 未找到配置键 %s 所属分组" % key, "SettingList")
		return
	var user_path := ConfigManager.USER_CONFIG_PATH
	var base_config: Dictionary = {}
	if FileAccess.file_exists(user_path):
		# 已有用户配置只改语言键，保留磁盘上的其他值
		var existing: Dictionary = cm.load_config(user_path)
		if existing.is_empty():
			GLogger.warning("语言即时写入跳过: 加载用户配置失败 %s" % user_path, "SettingList")
			return
		base_config = existing.duplicate(true)
	# 用户配置不存在时只写语言键，其余项继续由默认配置补齐
	cm.set_value(key, converted, section, base_config)
	if cm.save_config(user_path, base_config, true):
		_initial_config["language"] = converted
	else:
		GLogger.error("语言即时写入失败: %s" % user_path, "SettingList")

## 「封面保存位置」即时应用：按新模式保证在线缓存副本、清除/恢复歌曲目录封面文件。
## 取消时按旧模式回滚已处理项并恢复设置选项与配置。
func _apply_cover_save_location(v: Variant) -> void:
	if ServiceHub.fs == null or _cover_location_running:
		return
	var old_mode := 0
	if ServiceHub.config != null:
		old_mode = ServiceHub.config.get_int("cover_save_location", 0)
	_cover_location_running = true
	_cover_location_cancel_requested = false
	var fs := ServiceHub.fs
	var ui: Dictionary = fs.show_progress_ui(I18n.t("正在迁移封面文件"), 1)
	var tip: Label = ui.get("tip")
	var bar: ProgressBar = ui.get("bar")
	var cancel_btn: Button = GlobalNodes.process_cancel
	if cancel_btn != null:
		cancel_btn.visible = true
		cancel_btn.disabled = false
		I18n.set_text(cancel_btn, "取消")
		if not cancel_btn.pressed.is_connected(_cancel_cover_location_migration):
			cancel_btn.pressed.connect(_cancel_cover_location_migration)
	var on_progress := func(done: int, total: int) -> void:
		if bar != null:
			bar.max_value = maxi(total, 1)
			bar.value = clampi(done, 0, int(bar.max_value))
		if tip != null:
			I18n.set_text(tip, "正在迁移封面文件（%d/%d）", [done, total])
	var is_cancelled := func() -> bool: return _cover_location_cancel_requested
	var result: Dictionary = await fs.apply_cover_save_location(int(v), on_progress,
		is_cancelled, old_mode)
	_cover_location_running = false
	_cover_location_cancel_requested = false
	fs.hide_progress_ui()
	if tip != null:
		tip.visible = false
	if bool(result.get("cancelled", false)):
		_pending_config["cover_save_location"] = old_mode
		var item: SettingItem = setting_items.get("cover_save_location")
		if item != null:
			item.set_value(old_mode)
		EvtBus.notify("已取消封面文件迁移")
		return
	if ServiceHub.config != null and SettingsMapper.mappings.has("cover_save_location"):
		ServiceHub.config.set_value_and_notify("cover_save_location", int(v))

## 封面迁移进度界面的取消按钮回调
func _cancel_cover_location_migration() -> void:
	if not _cover_location_running:
		return
	_cover_location_cancel_requested = true
	var cancel_btn: Button = GlobalNodes.process_cancel
	if cancel_btn != null:
		cancel_btn.disabled = true
		I18n.set_text(cancel_btn, "正在取消…")

## theme_preset 即时应用到 ThemeManager（不持久化到 INI，持久化由 ThemeMGR 自身处理）
func _apply_theme_preset(v: Variant) -> void:
	if v is int:
		var presets := ThemeMGR.get_available_presets()
		if v >= 0 and v < presets.size():
			ThemeMGR.apply_preset(presets[v])
	_pending_config["theme_preset"] = v

## appearance 即时应用到 ThemeManager（深色 / 浅色；不持久化到 INI）
func _apply_appearance(v: Variant) -> void:
	var mode := "light" if v == 1 else "dark"
	ThemeMGR.set_appearance(mode)
	_pending_config["appearance"] = mode

# 将 UI 控件返回的值转换为配置存储用的值（索引→文件名、类型转换等）
# 返回 null 表示值不完整，调用方应跳过本次写入
func _convert_setting_value(id: String, value: Variant) -> Variant:
	# 自定义缓动选项：索引→名称（LINEAR / IN 等）
	var setting_data := _find_setting_data(id)
	if not setting_data.is_empty() and setting_data.get("is_custom_easing", false) and value is int:
		var easing_type = setting_data.get("easing_type", "func")
		var easing_options: Array = []
		if easing_type == "func":
			easing_options = EasingMapper.get_func_options()
		elif easing_type == "phase":
			easing_options = EasingMapper.get_phase_options()
		if value >= 0 and value < easing_options.size():
			return easing_options[value].name
		return null

	# soundfont_select: 索引→文件名（取选项原文，去掉 [内置] 标记；翻译后的显示文本不能当文件名）
	if id == "soundfont_select" and value is int:
		var display_text = _raw_option_text(id, value)
		var actual_name = display_text.split(" [")[0] if " [" in display_text else display_text
		if actual_name.to_lower().ends_with(".sf2"):
			actual_name = actual_name.get_basename()
		return actual_name
	# 声明了 option_values 的选项：索引→配置实际值
	if not setting_data.is_empty() and setting_data.get("type", "") == "TYPE_OPTION":
		var option_values: Array = setting_data.get("option_values", [])
		if not option_values.is_empty():
			if value is int:
				if value >= 0 and value < option_values.size():
					return option_values[value]
				return null
			if value is String and option_values.has(value):
				return value

	# 其他走 SettingsMapper 类型转换
	if SettingsMapper.mappings.has(id):
		var info = SettingsMapper.mappings[id]
		var value_type = info.get("value_type", "string")
		match value_type:
			"int":
				if value is int:
					return value
				if value is String:
					var int_text := str(value).strip_edges()
					if not int_text.is_valid_int():
						return null
					return int(int_text)
				return int(value)
			"float":
				if value is float:
					return value
				if value is int:
					return float(value)
				if value is String:
					var float_text := str(value).strip_edges()
					if not float_text.is_valid_float():
						return null
					return float(float_text)
				return float(value)
			"bool":
				if value is int:
					return value != 0
				elif value is String:
					return value.to_lower() in ["1", "true", "yes"]
				else:
					return bool(value)
			"string":
				return str(value)
			"color":
				if value is Color:
					return value
				elif str(value).is_valid_html_color():
					return Color(str(value))
				else:
					return null  # 颜色不完整时跳过
	# 未在 mappings 中的项（如 theme_preset）原样返回
	return value

# 在 setting_groups 中查找指定 id 的 setting_data 字典
func _find_setting_data(id: String) -> Dictionary:
	for group in setting_groups:
		for setting_data in group.settings:
			if setting_data.id == id:
				return setting_data
	return {}

# 弹出皮肤修改窗口，关闭后将选中皮肤名缓存到 _pending_config
# PopupWindow 内部已通过 ConfigManager.set_value_and_notify 即时应用到 PlayView
# _pending_config 仅确保退出 SettingView 时保存到配置文件
func _popup_note_skin_adjust() -> void:
	# 打开弹窗前先把待保存的全局音符颜色等配置刷入 ConfigManager._current_config，
	# 否则预览读 get_global_note_color() 拿到的还是进入 SettingView 时的旧值
	# （_pending_config 只在退出 SettingView 时才写盘 + 合并进 _current_config）
	_flush_pending_to_runtime()
	var skin_name := await PopupWindow.instance.show_note_skin_adjust()
	if skin_name.is_empty():
		return
	_pending_config["block_skin_preset"] = skin_name
	GLogger.info("block_skin_preset 已选择: '%s'（待保存）" % skin_name, "SettingList")

## 将 _pending_config 中所有项写入 ConfigManager._current_config 并 emit config_changed，
## 使弹出窗口（如皮肤预览）能立即读到本次会话内尚未保存的修改。
## 不更新 _initial_config，退出时的 diff/写盘逻辑不受影响。
func _flush_pending_to_runtime() -> void:
	var cm := ServiceHub.config
	for setting_id in _pending_config:
		if not SettingsMapper.mappings.has(setting_id):
			continue
		var key = String(SettingsMapper.mappings[setting_id].get("key", ""))
		if key.is_empty():
			continue
		cm.set_value_and_notify(key, _pending_config[setting_id])

# 弹窗结果统一提交：按声明式 result_map 把弹窗返回值写入 _pending_config，并（可选）即时应用到运行时
## entry: {from, key, type, apply}
##   from  = result 字典中的键；key = 写入 _pending_config / ConfigManager 的键（通常即 setting_id）
##   type  = 转换类型；apply=true 时额外 set_value_and_notify（按 key 落盘，不需要 section）
## 返回值未包含的 entry 自动跳过；此助手消除了各弹窗里逐字段赋值 + 专属 _apply_*_to_runtime 的样板
func _commit_popup_result(result: Dictionary, result_map: Array) -> void:
	var cm := ServiceHub.config
	for entry in result_map:
		var from := String(entry.get("from", ""))
		var key := String(entry.get("key", ""))
		if from.is_empty() or key.is_empty() or not result.has(from):
			continue
		var raw = result.get(from)
		var type := String(entry.get("type", ""))
		var val: Variant
		match type:
			"int": val = int(raw)
			"float": val = float(raw)
			"string": val = str(raw)
			_: val = raw
		if SettingsMapper.mappings.has(key):
			val = SettingsMapper.clamp_value(key, val)
			if not SettingsMapper.validate_value(key, val):
				GLogger.warning("弹窗设置项 %s 值非法，已拒绝: %s" % [key, str(val)], "SettingList")
				continue
		_pending_config[key] = val
		if bool(entry.get("apply", false)):
			cm.set_value_and_notify(key, val)

# ===== 键位设置弹窗入口 =====
# 弹出键位设置窗口，关闭后即时应用（set_value_and_notify）+ 缓存 _pending_config
# 打开弹窗时从 _pending_config 读取当前值传入，确保未保存的修改能接着改
# 即时应用与皮肤/下落弹窗一致；若只靠退出时 diff（str(old)==str(new) 比较），
# 同会话内键盘模式先关再开、最终值绕回初始值时会被判为"无变化"而跳过 emit，
# 导致 PlayView 的 keyboard_mode 字段停留在中间状态不生效
func _popup_kb_mode_adjust() -> void:
	var p := _pending_config
	var result := await PopupWindow.instance.show_kb_mode_adjust(
		String(p.get("keyboard_mode_keys", "")),
		String(p.get("keyboard_mode_display_names", "")),
		int(p.get("keyboard_mode", 0)),
		int(p.get("keyboard_alt_color", 1)),
		int(p.get("keyboard_alt_color_count", 2)),
		String(p.get("keyboard_alt_colors", "#ff0000,#0000ff")),
		int(p.get("keyboard_mode_gap", 0)),
		int(p.get("keyboard_lane_separator", 0)))
	if result.is_empty():
		return
	# 键盘模式弹窗内部未写 ConfigManager，此处统一即时提交（apply=true）
	_commit_popup_result(result, [
		{"from":"keys","key":"keyboard_mode_keys","type":"string","apply":true},
		{"from":"display_names","key":"keyboard_mode_display_names","type":"string","apply":true},
		{"from":"keyboard_mode","key":"keyboard_mode","type":"int","apply":true},
		{"from":"keyboard_mode_gap","key":"keyboard_mode_gap","type":"int","apply":true},
		{"from":"alt_color","key":"keyboard_alt_color","type":"int","apply":true},
		{"from":"alt_count","key":"keyboard_alt_color_count","type":"int","apply":true},
		{"from":"alt_colors","key":"keyboard_alt_colors","type":"string","apply":true},
		{"from":"lane_separator","key":"keyboard_lane_separator","type":"int","apply":true},
	])
	GLogger.info("keyboard_mode_keys 已更新: %s, kb_mode=%s" % [p.get("keyboard_mode_keys"), result.get("keyboard_mode")], "SettingList")

# ===== 下落模式设置弹窗入口 =====
# 弹出下落模式设置窗口，关闭后 FallingAdjust 已通过 set_value_and_notify 即时应用到 FlowArea
# 此处仅把结果缓存进 _pending_config（apply=false），确保退出 SettingView 时 diff 保存到 settings.ini
func _popup_falling_adjust() -> void:
	var result := await PopupWindow.instance.show_falling_adjust()
	if result.is_empty():
		return
	_commit_popup_result(result, [
		{"from":"note_fall_mode","key":"note_fall_mode","type":"int"},
		{"from":"note_fall_time","key":"note_fall_time","type":"float"},
		{"from":"note_fall_speed_after_judge_multiplier","key":"note_fall_speed_after_judge_multiplier","type":"float"},
		{"from":"note_fall_easing_before_func","key":"note_fall_easing_before_func","type":"string"},
		{"from":"note_fall_easing_before_phase","key":"note_fall_easing_before_phase","type":"string"},
		{"from":"note_fall_easing_after_func","key":"note_fall_easing_after_func","type":"string"},
		{"from":"note_fall_easing_after_phase","key":"note_fall_easing_after_phase","type":"string"},
	])
	GLogger.debug("下落参数已更新（待保存）", "SettingList")

# 弹出延迟校准窗口，校准结果写入当前输出类型对应的延迟预设（pending 保存）
# 双预设：蓝牙输出校准写 audio_playback_delay_bt，普通输出校准写 audio_playback_delay
# DelayAdjust 内部用 PlaybackDisplay 实时合成 GM 鼓组节拍音，与 PlayView 演奏模式同音频路径
func _popup_delay_adjust() -> void:
	# 强制刷新检测后再选预设，保证校准目标与状态提示一致
	ServiceHub.audioBt.is_bluetooth_output(true)
	var id := ServiceHub.audioBt.get_active_delay_key()
	var default_value := 200 if id == "audio_playback_delay_bt" else 0
	var current := int(_pending_config.get(id,
		ServiceHub.config.get_int(id, default_value)))
	var result := await PopupWindow.instance.show_delay_adjust(current)
	_pending_config[id] = int(result.get("delay", current))
	_pending_config["bt_auto_disable_performing_mode"] = int(result.get("bt_auto_off_performing", 1))
	GLogger.info("延迟校准结果: %s = %d ms（待保存）" % [id, _pending_config[id]], "SettingList")

# ===== 判定特效设置弹窗入口 =====
# 单个按钮入口：弹窗内部可在 Perfect/Great/Good/Bad 之间切换，一次性编辑全部判定类型
# ParticleAdjust 内部已通过 ConfigManager.set_value_and_notify 即时保存到对应字段
# 关闭后统一把四种判定的配置缓存进 _pending_config，确保退出 SettingView 时 diff 保存到 settings.ini
func _popup_spark_adjust() -> void:
	var result := await PopupWindow.instance.show_particle_adjust()
	if result.is_empty():
		return
	GLogger.debug("判定特效设置已更新（待保存）", "SettingList")
	var all: Dictionary = result.get("by_judge", {})
	for judge_type in ["Perfect", "Great", "Good", "Bad"]:
		var r: Dictionary = all.get(judge_type, {})
		var judge_lower: String = judge_type.to_lower()
		_pending_config[judge_lower + "_spark_preset"] = r.get("preset", "")
		_pending_config[judge_lower + "_spark_emitter"] = r.get("emitter", "")
		_pending_config[judge_lower + "_spark_scaling"] = r.get("scaling", 100)
		_pending_config[judge_lower + "_spark_alpha"] = r.get("alpha", 100)
		_pending_config[judge_lower + "_spark_emitter_scaling"] = r.get("emitter_scaling", 150)

# ===== 各视图背景设置弹窗入口 =====
# 每个视图一个 TYPE_BUTTON 入口，调用统一的 _popup_view_background_adjust(view_name)
# 配置即时保存到 theme.ini 的 [backgrounds] 段（由 ThemeManager.set_view_background 处理）
# 不走 _pending_config（不走 config.ini），因此退出 SettingView 时无需 diff 保存

# ===== 自定义 HUD =====
# 直接切到打歌页（不播放歌曲），由 PlayView 打开 HUD 编辑面板。
# 返回时走 UiStatMGR.go_back()，因为 change_state 带了 stash=true，历史栈里是设置页。
func _open_hud_customize() -> void:
	UiStatMGR.change_state(UIStateManager.UIState.PLAY_VIEW, true)
	var play_view = UiStatMGR.get_loaded_view(UIStateManager.UIState.PLAY_VIEW)
	if play_view == null or not play_view.has_method("enter_hud_edit_mode"):
		GLogger.warning("打歌页未就绪，无法打开自定义 HUD", "SettingList")
		return
	play_view.enter_hud_edit_mode()
	GLogger.info("打开自定义 HUD 编辑", "SettingList")


func _popup_play_background_adjust() -> void:
	await _popup_view_background_adjust("play")

func _popup_main_background_adjust() -> void:
	await _popup_view_background_adjust("main")

func _popup_store_background_adjust() -> void:
	await _popup_view_background_adjust("store")

func _popup_score_background_adjust() -> void:
	await _popup_view_background_adjust("score")

func _popup_track_background_adjust() -> void:
	await _popup_view_background_adjust("track")

func _popup_midi_background_adjust() -> void:
	await _popup_view_background_adjust("midi")

func _popup_setting_background_adjust() -> void:
	await _popup_view_background_adjust("setting")

func _popup_profile_background_adjust() -> void:
	await _popup_view_background_adjust("profile")

## 统一的视图背景设置弹窗
## view_name: main/store/score/play/track/midi/setting/profile
## 仅 play 视图允许选择"封面"类型（allow_cover=true）
func _popup_view_background_adjust(view_name: String) -> void:
	var allow_cover := (view_name == "play")
	var result := await PopupWindow.instance.show_image_adjust(view_name, allow_cover)
	if result.is_empty():
		return
	# 转换为 ThemeManager 期望的格式（值统一为 String，与 theme.ini 读取时一致）
	var type_str := "default"
	match int(result.get("type", 0)):
		ImageAdjust.IMG_TYPE_DEFAULT: type_str = "default"
		ImageAdjust.IMG_TYPE_IMAGE: type_str = "image"
		ImageAdjust.IMG_TYPE_GRADIENT: type_str = "gradient"
		ImageAdjust.IMG_TYPE_SOLID: type_str = "solid"
		ImageAdjust.IMG_TYPE_COVER: type_str = "cover"
		ImageAdjust.IMG_TYPE_SURFACE: type_str = "surface"
	var config: Dictionary = {
		"type": type_str,
		"image_path": str(result.get("image_file", "")),
		"image_stretch": "cover" if int(result.get("fill_mode", 0)) == 0 else "fit",
		"image_align": str(result.get("image_align", "center")),
		"image_blur": str(result.get("image_blur", 0.0)),
		"image_blur_style": str(result.get("image_blur_style", ViewBackground.DEFAULT_COVER_STYLE)),
		"image_dim_color": (result.get("image_dim_color") as Color).to_html(true),
		"solid_color": (result.get("solid_color") as Color).to_html(true),
		"gradient_top": (result.get("start_color") as Color).to_html(true),
		"gradient_bottom": (result.get("end_color") as Color).to_html(true),
	}
	var from: Vector2 = result.get("from", Vector2(0, 0))
	var to: Vector2 = result.get("to", Vector2(0, 1))
	config["gradient_from_x"] = str(from.x)
	config["gradient_from_y"] = str(from.y)
	config["gradient_to_x"] = str(to.x)
	config["gradient_to_y"] = str(to.y)
	if allow_cover:
		config["cover_blur"] = str(result.get("cover_blur", 0.8))
		config["cover_blur_style"] = str(result.get("cover_style", ViewBackground.DEFAULT_COVER_STYLE))
	# 即时保存到 theme.ini + 轻量刷新背景（refresh_backgrounds，不触发完整主题刷新）
	# play 的 cover 模式由 PlayView 在切回 PLAY_VIEW 时通过 Background 节点（ViewBackground）重新应用
	ThemeMGR.set_view_background(view_name, config)
	GLogger.info("视图背景已更新: %s type=%s" % [view_name, type_str], "SettingList")

# ===== 刷新所有歌曲信息入口 =====

## 把「刷新所有歌曲信息」按钮恢复为可点击状态并更新文案
func _refresh_chart_info_button() -> void:
	var item: SettingItem = setting_items.get("refresh_all_chart_info")
	if item == null or item.value_node == null:
		return
	var btn := item.value_node as Button
	if btn == null:
		return
	I18n.set_tooltip(btn, "联网刷新所有本地谱面的歌曲、专辑与统计信息")
	btn.disabled = _refresh_chart_info_running
	if _refresh_chart_info_running:
		I18n.set_text(btn, "刷新中…")
	else:
		I18n.set_text(btn, "开始刷新")


## 联网刷新所有本地谱面的歌曲、专辑与统计信息，完成后通知结果并刷新排序与列表
func _refresh_all_chart_info() -> void:
	if _refresh_chart_info_running:
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		EvtBus.notify("当前未联网，无法刷新歌曲信息")
		return
	var resource := ServiceHub.resource
	if resource == null:
		EvtBus.notify("刷新歌曲信息失败，请稍后重试")
		return
	_refresh_chart_info_running = true
	_refresh_chart_info_cancel_requested = false
	_refresh_chart_info_button()
	var fs := ServiceHub.fs
	var ui: Dictionary = {}
	if fs != null:
		ui = fs.show_progress_ui(I18n.t("正在刷新歌曲信息"), 1)
	var tip: Label = ui.get("tip")
	var bar: ProgressBar = ui.get("bar")
	var cancel_btn: Button = GlobalNodes.process_cancel
	if cancel_btn != null:
		cancel_btn.visible = true
		cancel_btn.disabled = false
		I18n.set_text(cancel_btn, "取消")
		if not cancel_btn.pressed.is_connected(_cancel_refresh_all_chart_info):
			cancel_btn.pressed.connect(_cancel_refresh_all_chart_info)
	var on_progress := func(done: int, total: int) -> void:
		if bar != null:
			bar.max_value = maxi(total, 1)
			bar.value = clampi(done, 0, int(bar.max_value))
		if tip != null:
			I18n.set_text(tip, "正在刷新歌曲信息（%d/%d）", [done, total])
	var is_cancelled := func() -> bool: return _refresh_chart_info_cancel_requested
	var result: Dictionary = await resource.refresh_all_chart_info(on_progress, is_cancelled)
	_refresh_chart_info_running = false
	_refresh_chart_info_cancel_requested = false
	if fs != null:
		fs.hide_progress_ui()
	if tip != null:
		tip.visible = false
	_refresh_chart_info_button()
	if not result.get("ok", false):
		match str(result.get("reason", "")):
			"offline":
				EvtBus.notify("当前未联网，无法刷新歌曲信息")
			"cancelled":
				EvtBus.notify("已取消刷新歌曲信息")
			"partial_failed":
				EvtBus.notify("部分歌曲信息刷新失败（更新 %d 个谱面，跳过 %d 个）", Callable(),
					[int(result.get("updated", 0)), int(result.get("skipped", 0))])
			"running":
				pass
			_:
				EvtBus.notify("刷新歌曲信息失败，请稍后重试")
		return
	EvtBus.notify("歌曲信息刷新完成（更新 %d 个谱面，跳过 %d 个）", Callable(),
		[int(result.get("updated", 0)), int(result.get("skipped", 0))])


## 全屏刷新进度界面的取消按钮回调
func _cancel_refresh_all_chart_info() -> void:
	if not _refresh_chart_info_running:
		return
	_refresh_chart_info_cancel_requested = true
	var cancel_btn: Button = GlobalNodes.process_cancel
	if cancel_btn != null:
		cancel_btn.disabled = true
		I18n.set_text(cancel_btn, "正在取消…")


# ===== 在线内容缓存清除入口 =====
# TYPE_BUTTON 通过 on_click 直连本方法（SettingListItem.gd 用 Callable(setting_list, 方法名)），
# 不进 _pending_config、不写 config.ini。

## 删除全部在线内容快照（只删缓存目录下的文件，保留目录本身）。
func _clear_online_cache() -> void:
	OnlineCache.clear_all()
	HttpImageLoader.clear_cache()
	_cache_size_value = 0
	_refresh_cache_clear_button()
	GLogger.info("在线内容缓存已清除", "SettingList")


## 后台线程统计在线内容缓存占用
static func _worker_online_cache_size() -> int:
	return OnlineCache.total_size_bytes()


## 把当前缓存占用写进按钮文字，用户清完立刻能看到归零。
func _refresh_cache_clear_button() -> void:
	var item: SettingItem = setting_items.get("clear_online_cache")
	if item == null or item.value_node == null:
		return
	var btn := item.value_node as Button
	if btn == null:
		return
	I18n.set_tooltip(btn, "删除本地保存的在线内容缓存，下次进入各页面将重新联网获取")
	_cache_size_gen += 1
	var gen := _cache_size_gen
	if _cache_size_value >= 0:
		I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_cache_size_value)])
	else:
		I18n.set_text(btn, "清除（计算中…）")
	if not is_inside_tree():
		_cache_size_value = _worker_online_cache_size()
		if gen == _cache_size_gen:
			I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_cache_size_value)])
		return
	_update_cache_size_async(gen)


func _update_cache_size_async(gen: int) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var box := {"bytes": 0}
	var task_id := WorkerThreadPool.add_task(
		func(): box["bytes"] = _worker_online_cache_size(),
		false, "OnlineCacheSize"
	)
	while not WorkerThreadPool.is_task_completed(task_id):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task_id)
	if gen != _cache_size_gen or not is_inside_tree():
		return
	_cache_size_value = int(box.get("bytes", 0))
	var item: SettingItem = setting_items.get("clear_online_cache")
	if item == null or item.value_node == null:
		return
	var btn := item.value_node as Button
	if btn != null:
		I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_cache_size_value)])

# ===== 日志文件与回放诊断清除入口 =====

## 日志模块写盘目录与回放诊断目录（清除按钮的统计与删除范围）
func _log_file_directories() -> Array:
	return [PathHelper.get_logs_dir(), ReplayDiagnosticsLib.get_dir_path()]

## 删除日志模块写盘的文件与回放诊断文件（保留目录本身）
func _clear_log_files() -> void:
	# 先记录一条日志（随后随文件一起删除），避免清完立即又生成新文件
	GLogger.info("已清除设置页的日志文件与回放诊断", "SettingList")
	GLogger.clear_log_files(_log_file_directories())
	_log_size_value = 0
	_refresh_log_clear_button()


## 后台线程统计日志与回放诊断目录占用
static func _worker_log_dirs_size(dirs: Array) -> int:
	var total := 0
	for dir_path in dirs:
		total += GameLogger.get_directory_size_bytes(str(dir_path))
	return total


## 把日志文件与回放诊断的占用写进按钮文字，用户清完立刻能看到归零
func _refresh_log_clear_button() -> void:
	var item: SettingItem = setting_items.get("clear_log_files")
	if item == null or item.value_node == null:
		return
	var btn := item.value_node as Button
	if btn == null:
		return
	I18n.set_tooltip(btn, "删除本地日志文件与回放诊断文件")
	_log_size_gen += 1
	var gen := _log_size_gen
	if _log_size_value >= 0:
		I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_log_size_value)])
	else:
		I18n.set_text(btn, "清除（计算中…）")
	if not is_inside_tree():
		_log_size_value = _worker_log_dirs_size(_log_file_directories())
		if gen == _log_size_gen:
			I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_log_size_value)])
		return
	_update_log_size_async(gen)


func _update_log_size_async(gen: int) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var box := {"bytes": 0}
	var dirs := _log_file_directories()
	var task_id := WorkerThreadPool.add_task(
		func(): box["bytes"] = _worker_log_dirs_size(dirs),
		false, "LogDirsSize"
	)
	while not WorkerThreadPool.is_task_completed(task_id):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task_id)
	if gen != _log_size_gen or not is_inside_tree():
		return
	_log_size_value = int(box.get("bytes", 0))
	var item: SettingItem = setting_items.get("clear_log_files")
	if item == null or item.value_node == null:
		return
	var btn := item.value_node as Button
	if btn != null:
		I18n.set_text(btn, "清除（%s）", [OnlineCache.format_size(_log_size_value)])


# ===== 网络连接状态 / 手动重试 =====
# 常规设置里的「网络连接」项：左侧说明文字显示当前连接状况或上次失败原因，
# 右侧按钮在失败时点击立即重试（不必干等 30 秒定期重试），正常时用于重新检测。

## 连接状态变化回调：自动重试、延迟测量、手动重试都会走到这里
func _on_net_state_changed(_state: int, _latency_ms: int) -> void:
	_refresh_connection_item()

## 按钮点击入口（TYPE_BUTTON 的 on_click，由 SettingListItem 用 Callable 直连本方法）
func _retry_connection() -> void:
	var net := ServiceHub.net
	if net == null:
		return
	# 线上模式关闭时不会发出任何请求，点按钮没有意义（该状态下按钮本身也是禁用的，这里兜底）
	if not NetManager.is_online_mode():
		_refresh_connection_item()
		return
	GLogger.info("已从设置页请求手动重连", "SettingList")
	net.retry_now()

## 把 NetManager 的当前状态写进「网络连接」项的说明文字与按钮：
##   已连接 → 延迟 + 服务器地址，按钮变「重新检测」
##   失败   → 失败原因（Android 玩家拿不到应用私有目录的日志，这句是唯一能截图的证据）+「立即重试」
##   连接中 → 按钮禁用并显示「连接中…」，避免连点叠加请求
##   离线   → 说明线上模式已关闭，按钮禁用
func _refresh_connection_item() -> void:
	var item: SettingItem = setting_items.get("retry_connection")
	if item == null or not is_instance_valid(item):
		return

	var net := ServiceHub.net
	var state: int = net.connect_state if net != null else NetManager.ConnectState.OFFLINE_MODE
	var latency: int = net.get_latency_ms() if net != null else -1
	var host: String = net.server_url if net != null else ""

	var status_text := ""
	var button_text := "立即重试"
	var button_enabled := true
	var tooltip := ""

	match state:
		NetManager.ConnectState.OFFLINE_MODE:
			status_text = I18n.t("线上模式已关闭，当前不会连接服务器。")
			button_text = "未启用"
			button_enabled = false
		NetManager.ConnectState.CONNECTING:
			status_text = I18n.fmt("正在连接服务器…\n服务器：%s", [host])
			button_text = "连接中…"
			button_enabled = false
		NetManager.ConnectState.ONLINE:
			var head := I18n.t("已连接")
			if latency >= 0:
				head = I18n.fmt("已连接　延迟 %d ms", [latency])
			status_text = I18n.fmt("%s\n服务器：%s", [head, host])
			button_text = "重新检测"
			tooltip = I18n.fmt("服务器：%s", [host])
		NetManager.ConnectState.FAILED:
			var reason := I18n.t("未知原因")
			if net != null and not net.get_last_fail_reason().is_empty():
				reason = net.get_last_fail_reason()
			status_text = I18n.fmt("连接失败：%s\n服务器：%s　可点击右侧按钮立即重试", [reason, host])
			# 原始诊断码（result / http / url）只放 tooltip：玩家看原因，排查看这里
			if net != null:
				tooltip = I18n.fmt("%s\n%s", [reason, net.get_last_fail_detail()])
			else:
				tooltip = reason
		_:
			status_text = I18n.t("连接状态未知")

	var desc := item.get_node_or_null("Desc") as Label
	if desc != null:
		# status_text 已由 I18n 翻译，关闭自动翻译避免二次翻译
		desc.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		desc.text = status_text
	var btn := item.value_node as Button
	if btn != null:
		# button_text 是原文 key，交由 Button 自动翻译；tooltip 已由 I18n 翻译，关闭自动翻译避免二次翻译
		btn.text = button_text
		btn.disabled = not button_enabled
		btn.tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		btn.tooltip_text = tooltip


# 重置内置资源：确认后调用 FileSystemManager 重新复制默认皮肤与背景图（内置谱面直接读取 res://）
func _reload_builtin_resources() -> void:
	if _reload_builtin_running:
		return
	_reload_builtin_running = true
	var confirmed: bool = await _confirm_action(
		"确定要重置内置资源吗？\n将重新复制内置皮肤和背景图，同名文件会被覆盖；内置谱面直接从应用资源读取，不受影响。")
	if not confirmed:
		_reload_builtin_running = false
		return
	if ServiceHub.fs:
		GLogger.info("开始重置内置资源", "SettingList")
		EvtBus.notify("正在重置内置资源…")
		await ServiceHub.fs.reload_default_resources()
		_reload_builtin_running = false
		GLogger.info("内置资源已重置", "SettingList")
		EvtBus.notify("内置资源已重置")
	else:
		_reload_builtin_running = false
		GLogger.warning("FileSystemManager 不可用，无法重置内置资源", "SettingList")

# 恢复默认配置：确认后将运行时配置重置为默认 config.ini 并写回用户配置文件
func _restore_default_config() -> void:
	if _restore_default_running:
		return
	_restore_default_running = true
	var confirmed: bool = await _confirm_action(
		"确定要将配置项恢复为默认值吗？\n此操作不可撤销，资源存储位置将保持不变。")
	if not confirmed:
		_restore_default_running = false
		return
	var config_manager := ServiceHub.config
	var restored := false
	if config_manager != null:
		restored = config_manager.reset_to_defaults()
	else:
		GLogger.warning("ConfigManager 不可用，无法恢复默认配置", "SettingList")
	_restore_default_running = false
	if not restored:
		GLogger.error("恢复默认配置失败", "SettingList")
		EvtBus.notify("恢复默认配置失败")
		return
	if not GameplayPresets.reset_to_defaults():
		GLogger.warning("恢复默认难度预设失败", "SettingList")
	_difficulty_edit_mode = false
	GLogger.info("配置已恢复为默认值", "SettingList")
	restore_defaults_applied.emit()
	EvtBus.notify("已恢复默认配置")

## 破坏性操作的确认弹窗；弹窗不可用时按取消处理，避免未经确认直接执行
func _confirm_action(text: String) -> bool:
	var popup := PopupWindow.instance
	if popup == null:
		GLogger.warning("PopupWindow 不可用，操作已取消", "SettingList")
		return false
	return await popup.show_message(text, true)

# ===== 存储位置设置弹窗入口 =====
# 流程：弹窗输入/浏览目标路径 → Android 权限检查 → 路径校验 → 非空警告 → 迁移 → 提示重启
# 浏览采用协程贯穿：弹窗关闭 → FileDialog 打开 → 选择后自动重开弹窗填入，不依赖弹窗记忆
func _popup_storage_location_adjust() -> void:
	if ServiceHub.storage == null:
		GLogger.warning("StorageManager 不可用，无法设置存储位置", "SettingList")
		return

	var target := String(_pending_config.get("storage_location", ""))
	# 循环：browsing（弹窗为浏览让路关闭）→ 打开目录选择器 → 重开弹窗填入所选目录
	while true:
		var result := await PopupWindow.instance.show_storage_location_adjust(target)
		if String(result.get("action", "")) == "browsing":
			# Android：浏览公共存储目录前按需引导授权（SAF 选择后写入该路径同样需要权限；
			# 应用私有目录/默认路径无需权限，已授权则直接跳过）
			if PathHelper.is_android() \
					and not ServiceHub.storage.is_android_storage_permission_granted():
				var go := await PopupWindow.instance.show_message(
					"浏览公共存储目录需要外部存储权限。\n点击“确定”前往系统设置开启，返回后请再次点击浏览。", true)
				if go:
					ServiceHub.storage.open_android_permission_settings()
				return
			var picked := await _pick_storage_dir(String(result.get("path", "")))
			if picked.is_empty():
				return  # 用户取消了浏览，不重开弹窗
			# Android：SAF 原生选择器返回 content:// URI（如 tree/primary%3AthmixData），
			# 转换为真实文件路径（/storage/emulated/0/thmixData/）；SD 卡等无法转换时提示手动输入
			if PathHelper.is_android() and not picked.begins_with("/"):
				var real := StorageManager.saf_uri_to_path(picked)
				if real.is_empty():
					GLogger.warning("Android SAF 选择器返回不可用路径: %s" % picked, "SettingList")
					await PopupWindow.instance.show_message(
						"所选位置（SD 卡等外部卷）无法转换为可直接写入的存储路径，请在输入框中手动填写路径。")
					return
				GLogger.info("Android SAF 路径已转换: %s -> %s" % [picked, real], "SettingList")
				picked = real
			target = picked
			continue
		if String(result.get("action", "")) != "confirmed":
			return  # cancelled
		break
	var new_path := target.strip_edges()
	if new_path.is_empty():
		return

	# Android：共享存储公共目录需要"所有文件访问"权限，未授权先引导
	if StorageManager.needs_android_permission(new_path) \
			and not ServiceHub.storage.is_android_storage_permission_granted():
		var go := await PopupWindow.instance.show_message(
			"目标目录位于共享存储中，需要“所有文件访问”权限。\n点击“确定”前往系统设置开启，返回后请再次点击本设置项。", true)
		if go:
			ServiceHub.storage.open_android_permission_settings()
		return

	# 路径校验
	var v := StorageManager.validate_target_path(new_path)
	if not bool(v.get("ok", false)):
		await PopupWindow.instance.show_message(str(v.get("reason", I18n.t("路径无效"))))
		return

	# 目标目录已有游戏数据 → 让玩家决定听哪一侧（默认推荐"保留目标"，但可以翻过来）
	var merge_dirs: Array = v.get("merge_dirs", [])
	var conflict_files: Array = v.get("conflict_files", [])
	var overwrite_target := false
	if not merge_dirs.is_empty() or not conflict_files.is_empty():
		var choice: int = await PopupWindow.instance.show_storage_conflict_adjust(merge_dirs, conflict_files)
		if choice == StorageConflictAdjust.Choice.NONE:
			# 点弹窗外部/返回键关闭 → 中止迁移（不能当成默认选项继续）
			GLogger.info("存储迁移在冲突对话框处取消", "SettingList")
			return
		overwrite_target = choice == StorageConflictAdjust.Choice.OVERWRITE
	elif bool(v.get("target_not_empty", false)):
		# 目标有其它文件（非游戏资源）→ 现有非空警告
		var proceed := await PopupWindow.instance.show_message(
			"目标目录中已存在其他文件/文件夹。\n迁移只会在其中创建游戏资源目录（Charts/Soundfont/Skins/BackgroundImage/Particles/Charas），不会删除其中任何内容。\n是否继续？", true)
		if not proceed:
			return

	# 迁移（弹窗已关闭，进度条遮罩可复用）
	# 路径上一步刚校验过，这里跳过重复校验
	var fs := ServiceHub.fs
	var ui := {}
	if fs and fs.has_method("show_progress_ui"):
		ui = fs.show_progress_ui(I18n.t("正在迁移资源，请勿关闭游戏"), 1)
	var mig: Dictionary = await ServiceHub.storage.migrate(
		PathHelper.get_storage_root(), new_path, ui, true, overwrite_target)
	if not bool(mig.get("ok", false)):
		if fs and fs.has_method("hide_progress_ui"):
			fs.hide_progress_ui()
		var reason := str(mig.get("reason", I18n.t("未知错误")))
		await PopupWindow.instance.show_message("迁移失败：%s", false, [], false, "", [reason])
		return

	# 迁移提交成功：缓存 pending（退出设置页时幂等写回配置）
	# 使用规范化路径，与 migrate 提交到 settings.ini 的值保持一致
	_pending_config["storage_location"] = PathHelper.normalize_storage_path(new_path)

	# 目标自带 settings.ini / theme.ini 时，新根的配置就是玩家选定的那一份，与当前会话
	# 内存里的配置不一致（热切换会让主题/布局等已构建的状态打架），只能重启生效；
	# 目标没有配置时配置原样搬过去，可以原地热切换
	var inherited_config := bool(mig.get("inherited_config", false))
	var main := GlobalNodes.main
	var can_hot_switch := not inherited_config \
			and main != null and main.has_method("reinitialize_after_storage_migration")
	if can_hot_switch:
		var re: Dictionary = await main.reinitialize_after_storage_migration(new_path)
		if fs and fs.has_method("hide_progress_ui"):
			fs.hide_progress_ui()
		if bool(re.get("ok", false)):
			await PopupWindow.instance.show_message("资源已迁移到新位置，本次运行即刻生效。")
			return
		GLogger.warning("存储热切换失败 (%s)，回退为重启" % str(re.get("reason", "")), "SettingList")
	else:
		if fs and fs.has_method("hide_progress_ui"):
			fs.hide_progress_ui()
		if inherited_config:
			GLogger.info("存储已迁移且继承目标配置，需要重启生效", "SettingList")
	# 自动重启（桌面：拉起新进程后退出）；不支持（Android）或失败时强制重启提示
	if not ServiceHub.storage.request_restart():
		await _force_restart_prompt()

## 强制重启提示：迁移必须重启才能生效。自动重启不可用（Android / 桌面失败）时，
## 弹窗以强制模态模式循环显示（exclusive：无法点外部关闭），玩家只能点"确定"退出游戏，
## 从而无法继续游玩（若经 Android 返回键等其他途径关闭，会立即重新弹出）
func _force_restart_prompt() -> void:
	var msg := "资源迁移已完成，游戏必须重启后才能使用新的存储位置。\n请点击“确定”退出游戏，然后重新打开。"
	while true:
		var confirmed := await PopupWindow.instance.show_message(msg, false, [], true)
		if get_tree() == null:
			return
		if confirmed:
			var main := GlobalNodes.main
			if main != null and main.has_method("shutdown_and_quit"):
				main.shutdown_and_quit()
			else:
				get_tree().quit()
			return
		# 其他途径关闭（Android 返回键等）→ 循环重开，直到玩家退出游戏

## 打开系统原生目录选择器并等待选择结果（协程）
## 原生对话框（use_native_dialog=true，OS 级窗口）：dir_selected/canceled 信号由引擎保证
## （Godot 源码 _native_dialog_cb_with_options：取消 emit canceled，OPEN_DIR 选择 emit dir_selected）。
## 注意：原生模式下 FileDialog 节点不置位 visible（走 _native_popup 的 OS 窗口），
## 因此 visible 兜底仅适用于内置对话框，否则会在对话框刚打开时误判为取消。
## 等待采用 信号 + 超时 双重兜底，杜绝挂起。
var _storage_file_dialog: FileDialog = null

func _pick_storage_dir(current: String) -> String:
	if _storage_file_dialog == null or not is_instance_valid(_storage_file_dialog):
		_storage_file_dialog = FileDialog.new()
		_storage_file_dialog.name = "StoragePickDialog"
		_storage_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_storage_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_storage_file_dialog.use_native_dialog = true
		_storage_file_dialog.title = I18n.t("选择资源存储目录")
		get_tree().root.add_child(_storage_file_dialog)
	var fd: FileDialog = _storage_file_dialog
	if not current.is_empty() and DirAccess.dir_exists_absolute(current):
		fd.current_dir = current

	# 用 Dictionary 作为跨 lambda 的状态（GDScript lambda 按值捕获局部变量，修改不对外可见）
	var state := {"picked": "", "done": false}
	var on_dir := func(path: String) -> void:
		state["picked"] = path
		state["done"] = true
		GLogger.info("StoragePickDialog 选中目录: %s" % path, "SettingList")
	var on_canceled := func() -> void:
		state["done"] = true
		GLogger.info("StoragePickDialog 已取消", "SettingList")
	fd.dir_selected.connect(on_dir)
	if fd.has_signal("canceled"):
		fd.canceled.connect(on_canceled)
	fd.popup_centered_clamped(Vector2(1024, 768), 0.7)
	GLogger.info("StoragePickDialog 已打开（native=%s, current=%s）" % [str(fd.use_native_dialog), current], "SettingList")
	var elapsed := 0
	while not bool(state["done"]):
		await get_tree().process_frame
		elapsed += 1
		if elapsed > 7200:
			GLogger.warning("StoragePickDialog 等待超时", "SettingList")
			break
		# visible 兜底仅对内置对话框有效：原生对话框为 OS 级窗口，FileDialog 节点 visible 恒为 false
		if not fd.use_native_dialog and not fd.visible and str(state["picked"]).is_empty():
			GLogger.info("StoragePickDialog 未选择即关闭", "SettingList")
			break
	fd.dir_selected.disconnect(on_dir)
	if fd.has_signal("canceled"):
		fd.canceled.disconnect(on_canceled)
	GLogger.info("StoragePickDialog 结果: %s" % str(state["picked"]), "SettingList")
	return str(state["picked"])

## ========== options_provider 方法（供 SettingListItem 通过 Callable 调用） ==========

# 提供 theme_preset 选项
func _provide_theme_preset_options() -> Array:
	var presets := ThemeMGR.get_available_presets()
	var texts: Array = []
	for p in presets:
		texts.append(p)
	return texts

## appearance 选项原文（0=深色 / 1=浅色；显示时按当前语言翻译）
const APPEARANCE_OPTION_TEXTS: Array[String] = ["深色", "浅色"]

# 提供 appearance 选项（与 SettingList 中映射逻辑保持一致：0=深色 / 1=浅色）
func _provide_appearance_options() -> Array:
	return APPEARANCE_OPTION_TEXTS.duplicate()

# 提供 soundfont_select 选项（内部键仍用于配置匹配，仅展示时翻译内置后缀）
func _provide_soundfont_options() -> Array:
	var sf_list = _scan_all_soundfonts()
	if sf_list.is_empty():
		sf_list = ["GeneralUser-GS [内置]"]
	var options: Array = []
	for entry in sf_list:
		options.append(I18n.resource_display_name(str(entry)))
	return options

## ========== 文件扫描方法（从 SettingView 移入） ==========

## 扫描所有 SoundFont 文件（user 优先）
func _scan_all_soundfonts() -> Array[String]:
	var soundfonts: Dictionary = {}  # {filename_without_ext: {display_name, path, is_builtin}}

	# 第一步：扫描用户音源目录（user 优先）
	var user_dir = PathHelper.get_soundfont_dir()
	if DirAccess.open(user_dir) != null:
		var dir = DirAccess.open(user_dir)
		if dir:
			dir.list_dir_begin()
			var file_name = dir.get_next()
			while file_name != "":
				if file_name.ends_with(".sf2"):
					var font_name = file_name.get_basename()
					soundfonts[font_name] = {
						"display_name": font_name,
						"path": user_dir.path_join(file_name),
						"is_builtin": false
					}
				file_name = dir.get_next()
			dir.list_dir_end()

	# 第二步：扫描 res://Resources/Soundfont/（仅添加 user 中没有的）
	var res_dir = "res://Resources/Soundfont/"
	if DirAccess.open(res_dir) != null:
		var dir = DirAccess.open(res_dir)
		if dir:
			dir.list_dir_begin()
			var file_name = dir.get_next()
			while file_name != "":
				if file_name.ends_with(".sf2"):
					var font_name = file_name.get_basename()
					if not soundfonts.has(font_name):
						soundfonts[font_name] = {
							"display_name": font_name + " [内置]",
							"path": res_dir.path_join(file_name),
							"is_builtin": true
						}
				file_name = dir.get_next()
			dir.list_dir_end()

	# 第三步：整理返回列表
	var result: Array[String] = []
	for font_name in soundfonts.keys():
		result.append(soundfonts[font_name]["display_name"])

	# 排序：用户文件优先，内置文件在后
	result.sort_custom(func(a: String, b: String) -> bool:
		var a_is_builtin = " [内置]" in a
		var b_is_builtin = " [内置]" in b
		if a_is_builtin != b_is_builtin:
			return a_is_builtin  # 内置的排在后面
		return a < b
	)

	return result

## 验证 SoundFont 文件是否存在
func _verify_soundfont_exists(soundfont_name: String) -> bool:
	var user_path = PathHelper.get_soundfont_dir().path_join(soundfont_name + ".sf2")
	if FileAccess.file_exists(user_path):
		return true
	var res_path = ("res://Resources/Soundfont/").path_join(soundfont_name + ".sf2")
	if ResourceLoader.exists(res_path):
		return true
	return false

## 获取 SoundFont 的实际路径
func _get_soundfont_path(soundfont_name: String) -> String:
	var user_path = PathHelper.get_soundfont_dir().path_join(soundfont_name + ".sf2")
	if FileAccess.file_exists(user_path):
		return user_path
	var res_path = ("res://Resources/Soundfont/").path_join(soundfont_name + ".sf2")
	if ResourceLoader.exists(res_path):
		return res_path
	return ""

## ========== 配置保存与应用 ==========

## 退出 SettingView 时调用：将变更写入 ConfigManager._current_config 并 emit config_changed
## 仅处理与 _initial_config 不同的项
## @param sync_applied_snapshot: 是否同时把 _initial_config 同步为当前值。
##   调用方（SettingView.save_config_to_file）须在写盘前以 false 调用发出通知
##   （写盘会字符串化新值，导致判等吞掉通知），写盘成功后再调用
##   sync_applied_config_snapshot() 同步快照；写盘失败则保留 diff 供下次重试。
func apply_pending_config_updates(sync_applied_snapshot: bool = true) -> int:
	var emitted_count = 0
	var cm = ServiceHub.config

	for setting_id in _pending_config:
		if not SettingsMapper.mappings.has(setting_id):
			continue  # theme_preset 等不在 mappings 中的跳过
		var key = String(SettingsMapper.mappings[setting_id].get("key", ""))
		if key.is_empty():
			continue
		var value = SettingsMapper.clamp_value(setting_id, _pending_config[setting_id])
		_pending_config[setting_id] = value
		if not SettingsMapper.validate_value(setting_id, value):
			GLogger.warning("保存时跳过非法设置值: %s = %s" % [setting_id, str(value)], "SettingList")
			continue
		var old_value = _initial_config.get(setting_id, null)
		# 仅处理变更项
		if str(old_value) == str(value):
			continue
		# 用 set_value_and_notify 同时更新 _current_config 并 emit 信号，
		# 避免直接 emit 导致运行时读到的仍是旧 _current_config
		cm.set_value_and_notify(key, value)
		emitted_count += 1

	if sync_applied_snapshot:
		sync_applied_config_snapshot()

	return emitted_count

## 写盘成功后调用：把"已应用"状态同步到进入快照，后续 diff 基于"上次已应用值"。
## 修复同一会话内将设置切回启动时初始值后，退出时被判定为"无变化"而跳过 emit/写盘的问题。
## 注意：必须在写盘成功后调用，写盘失败保留 diff 以便下次退出重试保存。
func sync_applied_config_snapshot() -> void:
	for setting_id in _pending_config:
		_initial_config[setting_id] = _pending_config[setting_id]

## 是否有待保存的变更
func has_pending_changes() -> bool:
	for setting_id in _pending_config:
		var old_value = _initial_config.get(setting_id, null)
		if str(old_value) != str(_pending_config[setting_id]):
			return true
	return false

## 获取当前所有待保存配置的副本（供外部查询用）
func get_all_settings_as_json() -> Dictionary:
	return _pending_config.duplicate(true)

## 获取特定设置项的待保存值
func get_setting_value(setting_id: String) -> Variant:
	return _pending_config.get(setting_id, null)

## 设置特定设置项的值（同时更新 _pending_config）
func set_setting_value(setting_id: String, value: Variant) -> bool:
	if setting_items.has(setting_id):
		value = SettingsMapper.clamp_value(setting_id, value)
		var setting_item = setting_items[setting_id]
		setting_item.set_value(value)
		_pending_config[setting_id] = value
		return true
	return false

## 写入一个当前没有 UI 项的设置值，只进待保存队列。
## 供「设置项已从列表移出、但仍用同一份 config.ini」的入口使用（如关于页的
## auto_check_update）：退出设置页时与其它改动一起走 diff 落盘，不另开写盘路径。
func mark_pending_value(setting_id: String, value: Variant) -> void:
	if not SettingsMapper.mappings.has(setting_id):
		GLogger.warning("未登记的设置项，忽略写入: %s" % setting_id, "SettingList")
		return
	_pending_config[setting_id] = value

## 获取指定选项型设置的显示文本
func get_option_text(setting_id: String, index: int) -> String:
	if not setting_items.has(setting_id):
		return ""
	var setting_item = setting_items[setting_id]
	if setting_item == null:
		return ""
	if not setting_item.value_node or not (setting_item.value_node is OptionButton):
		return ""
	var option_btn: OptionButton = setting_item.value_node
	if index < 0 or index >= option_btn.item_count:
		return ""
	return option_btn.get_item_text(index)

## 获取指定选项的原文（未翻译；用于音源文件名等需要写回配置的值）
func _raw_option_text(setting_id: String, index: int) -> String:
	return get_option_text(setting_id, index)


## ========== 可见性控制 ==========

## 根据 show_advanced_settings 的值显示/隐藏所有标记为 advanced 的设置项。
## 关闭时这些项在 load_settings 阶段不会被创建，首次开启时才在此处懒创建并插回声明位置，
## 避免首次进入设置页就为用不到的项付出实例化开销。
## 高级设置项与 SettingItem（Key VBoxContainer）和其 value_node 是 grid 容器中的兄弟节点，需同时切换
func _apply_advanced_visibility() -> void:
	var show_advanced := _is_advanced_visible()
	var created := false
	for gi in range(setting_groups.size()):
		var group: Dictionary = setting_groups[gi]
		for setting_data in group.settings:
			if not setting_data.get("advanced", false):
				continue
			var setting_id: String = setting_data.id

			if show_advanced and not setting_items.has(setting_id):
				_add_advanced_item(setting_data, gi)
				created = true

			if not setting_items.has(setting_id):
				continue
			var setting_item: SettingItem = setting_items[setting_id]
			if setting_item == null:
				continue
			setting_item.visible = show_advanced
			if setting_item.value_node:
				setting_item.value_node.visible = show_advanced

	if created:
		# 新建项里有 5 个受难度预设控制的下落参数，补一次锁定态
		_apply_difficulty_lock_state(true)
		# 内容依赖运行时状态的项在懒创建后补刷新（如网络连接的状态文案与按钮）
		_refresh_connection_item()
		_refresh_log_clear_button()
		# 容器里做过 move_child，list_items 的相对顺序需同步，
		# 否则基类的按索引访问与 position.y 二分查找会与视觉顺序不一致
		list_items.sort_custom(_sort_list_items_by_tree_order)

## 「显示高级设置项」当前是否开启（待保存配置里可能是 int 也可能是字符串）
func _is_advanced_visible() -> bool:
	return int(_pending_config.get("show_advanced_settings", "0")) == 1

## 懒创建一个高级设置项，并把 SettingItem 与它的值控件一起移回声明位置。
## add_setting_item 一律追加到容器末尾，不移动的话新项会全堆到列表最后。
func _add_advanced_item(setting_data: Dictionary, group_idx: int) -> void:
	var setting_id: String = setting_data.id
	var init_value = _pending_config.get(setting_id, null)
	add_setting_item(setting_data, init_value)

	var setting_item: SettingItem = setting_items.get(setting_id)
	if setting_item == null:
		return
	var target := _calc_declared_index(setting_id, group_idx)
	container.move_child(setting_item, target)
	if setting_item.value_node:
		# SettingItem 与 value_node 在容器里紧邻，值控件放在其后
		container.move_child(setting_item.value_node, target + 1)

## 计算设置项应处的声明位置：跟在同组内它前面最近的已建项之后（跳过该项的 Key + 值控件两个节点）。
## 若前面没有已建项，则放到本组分隔符区之后（每组前置两个分隔符）。
func _calc_declared_index(setting_id: String, group_idx: int) -> int:
	var declared: Array = setting_groups[group_idx].settings
	var pos := -1
	for i in range(declared.size()):
		if declared[i].id == setting_id:
			pos = i
			break
	for i in range(pos - 1, -1, -1):
		if setting_items.has(declared[i].id):
			var prev: SettingItem = setting_items[declared[i].id]
			if prev and is_instance_valid(prev):
				return prev.get_index() + 2
	var sep_idx := group_idx * 2 + 1
	if sep_idx < separators.size() and is_instance_valid(separators[sep_idx]):
		return separators[sep_idx].get_index() + 1
	return container.get_child_count()

func _sort_list_items_by_tree_order(a: ListItemBase, b: ListItemBase) -> bool:
	return a.get_index() < b.get_index()

## ========== 难度预设锁定 ==========

## 难度相关配置变更：刷新难度预设与受控项的显示值 + 锁定态
func _on_difficulty_config_changed(key: String, _value: Variant) -> void:
	if key != DIFFICULTY_CFG_KEY or _applying_difficulty_preset:
		return
	var new_id := _read_configured_difficulty_id()
	_pending_config[DIFFICULTY_PRESET_ID] = new_id
	_initial_config[DIFFICULTY_PRESET_ID] = new_id
	_refresh_difficulty_preset_ui()
	_apply_difficulty_lock_state(false)

## 读取 ConfigManager 中当前生效的难度预设 id
func _read_configured_difficulty_id() -> int:
	var cm: Variant = ServiceHub.config
	if cm == null:
		GLogger.warning("ConfigManager 未就绪，使用默认难度预设", "SettingList")
		return GameplayPresets.DEFAULT_PRESET_ID
	return int(cm.get_int(DIFFICULTY_CFG_KEY, GameplayPresets.DEFAULT_PRESET_ID))

## 当前界面选中的预设 id（优先取待保存值）
func _current_difficulty_preset_id() -> int:
	var raw: Variant = _pending_config.get(DIFFICULTY_PRESET_ID, null)
	if raw == null:
		raw = _read_configured_difficulty_id()
	if raw is int:
		return GameplayPresets.resolve_id(raw)
	if raw is String and raw.strip_edges().is_valid_int():
		return GameplayPresets.resolve_id(int(raw.strip_edges()))
	return GameplayPresets.resolve_id(GameplayPresets.DEFAULT_PRESET_ID)

## 加载设置时确保当前难度预设有效；旧配置/无效 id 回退并同步生成设置
func _normalize_difficulty_preset_state() -> void:
	var configured_id := _read_configured_difficulty_id()
	var presets := GameplayPresets.load_presets()
	if GameplayPresets.resolve_id(configured_id, presets) == configured_id:
		_pending_config[DIFFICULTY_PRESET_ID] = configured_id
		_refresh_difficulty_preset_ui()
		return
	var resolved := GameplayPresets.resolve_id(configured_id, presets)
	if resolved < 0:
		GLogger.warning("没有可用的难度预设，无法同步生成设置", "SettingList")
		_refresh_difficulty_preset_ui()
		return
	_applying_difficulty_preset = true
	var applied := GameplayPresets.apply_preset(resolved, true)
	_applying_difficulty_preset = false
	if not applied:
		GLogger.warning("回退难度预设失败: %d" % resolved, "SettingList")
		_refresh_difficulty_preset_ui()
		return
	var values := GameplayPresets.get_values_for_preset(resolved, presets)
	for setting_id in DIFFICULTY_LOCKED_IDS:
		if not values.has(setting_id):
			GLogger.warning("难度预设缺少设置值: %s" % setting_id, "SettingList")
			continue
		_pending_config[setting_id] = values[setting_id]
		_initial_config[setting_id] = values[setting_id]
		var item: SettingItem = setting_items.get(setting_id)
		if item != null:
			item.set_value(values[setting_id])
	_pending_config[DIFFICULTY_PRESET_ID] = resolved
	_initial_config[DIFFICULTY_PRESET_ID] = resolved
	_refresh_difficulty_preset_ui()

## 刷新难度预设下拉框、编辑/新增/删除按钮状态
func _refresh_difficulty_preset_ui() -> void:
	var item: SettingItem = setting_items.get(DIFFICULTY_PRESET_ID)
	if item == null:
		return
	var presets := GameplayPresets.load_presets()
	var current_id := _current_difficulty_preset_id()
	if current_id < 0:
		current_id = GameplayPresets.resolve_id(GameplayPresets.DEFAULT_PRESET_ID, presets)
	if current_id >= 0:
		_pending_config[DIFFICULTY_PRESET_ID] = current_id
	item.set_preset_options(presets, current_id)
	item.set_preset_edit_mode(_difficulty_edit_mode)
	item.set_preset_delete_enabled(presets.size() > 1)

## 从待保存值收集全部受控生成设置（类型已转换）
func _collect_generation_values_from_pending() -> Dictionary:
	var out: Dictionary = {}
	for setting_id in DIFFICULTY_LOCKED_IDS:
		var raw: Variant = _pending_config.get(setting_id, null)
		if raw == null:
			var mapping: Variant = SettingsMapper.mappings.get(setting_id)
			if mapping is Dictionary:
				raw = ServiceHub.config.get_value(String(mapping.get("key", "")), "")
		var converted: Variant = _convert_setting_value(setting_id, raw)
		if converted == null:
			GLogger.warning("无法转换生成设置值: %s=%s" % [setting_id, str(raw)], "SettingList")
			continue
		out[setting_id] = converted
	return GameplayPresets.normalize_values(out)

## 进入编辑模式：允许修改当前预设的生成设置
func _enter_difficulty_edit_mode() -> void:
	if _difficulty_edit_mode:
		return
	_difficulty_edit_mode = true
	_refresh_difficulty_preset_ui()
	_apply_difficulty_lock_state(true)

## 将当前编辑中的生成设置写回预设文件
func _commit_current_preset_edit() -> bool:
	if not _difficulty_edit_mode:
		return true
	var preset_id := _current_difficulty_preset_id()
	if preset_id < 0:
		GLogger.warning("没有可保存的难度预设", "SettingList")
		return false
	var values := _collect_generation_values_from_pending()
	if not GameplayPresets.update_preset_values(preset_id, values, true):
		GLogger.warning("保存难度预设失败: %d" % preset_id, "SettingList")
		return false
	return true

## 点击「完成」：保存并退出编辑模式，同步应用预设
func _finish_difficulty_edit() -> void:
	if not _commit_current_preset_edit():
		GLogger.warning("保存难度预设失败，保持编辑模式", "SettingList")
		return
	var preset_id := _current_difficulty_preset_id()
	_difficulty_edit_mode = false
	_apply_difficulty_preset_selection(preset_id)

## 退出设置页时调用：自动保存编辑中的预设并退出编辑模式
func finalize_difficulty_preset_edit() -> void:
	if not _difficulty_edit_mode:
		return
	if not _commit_current_preset_edit():
		GLogger.warning("退出时保存难度预设失败，还原为已保存预设", "SettingList")
	var preset_id := _current_difficulty_preset_id()
	_difficulty_edit_mode = false
	_apply_difficulty_preset_selection(preset_id)

## 应用指定预设到配置并同步界面待保存值
func _apply_difficulty_preset_selection(preset_id: int) -> void:
	var presets := GameplayPresets.load_presets()
	var actual_id := GameplayPresets.resolve_id(preset_id, presets)
	if actual_id < 0:
		GLogger.warning("没有可用的难度预设: %d" % preset_id, "SettingList")
		_refresh_difficulty_preset_ui()
		_apply_difficulty_lock_state(true)
		return
	var restore_guard := _applying_difficulty_preset
	_applying_difficulty_preset = true
	var applied := GameplayPresets.apply_preset(actual_id, true)
	_applying_difficulty_preset = restore_guard
	if not applied:
		GLogger.warning("应用难度预设失败: %d" % actual_id, "SettingList")
		_refresh_difficulty_preset_ui()
		_apply_difficulty_lock_state(true)
		return
	var values := GameplayPresets.get_values_for_preset(actual_id, presets)
	for setting_id in DIFFICULTY_LOCKED_IDS:
		if not values.has(setting_id):
			GLogger.warning("难度预设缺少设置值: %s" % setting_id, "SettingList")
			continue
		var v: Variant = values[setting_id]
		_pending_config[setting_id] = v
		_initial_config[setting_id] = v
		var item: SettingItem = setting_items.get(setting_id)
		if item != null:
			item.set_value(v)
	_pending_config[DIFFICULTY_PRESET_ID] = actual_id
	_initial_config[DIFFICULTY_PRESET_ID] = actual_id
	var preset_item: SettingItem = setting_items.get(DIFFICULTY_PRESET_ID)
	if preset_item != null:
		preset_item.set_value(actual_id)
	_refresh_difficulty_preset_ui()
	_apply_difficulty_lock_state(true)

func _on_difficulty_preset_selected(_id: String, preset_id: int) -> void:
	if _applying_difficulty_preset:
		return
	var current_id := _current_difficulty_preset_id()
	if preset_id == current_id:
		return
	if _difficulty_edit_mode:
		if not _commit_current_preset_edit():
			GLogger.warning("切换预设前保存失败: %d" % current_id, "SettingList")
			_refresh_difficulty_preset_ui()
			return
	_apply_difficulty_preset_selection(preset_id)

func _on_difficulty_preset_action(_id: String, action: String) -> void:
	match action:
		"edit":
			if _difficulty_edit_mode:
				_finish_difficulty_edit()
			else:
				_enter_difficulty_edit_mode()
		"add":
			_on_difficulty_preset_add()
		"delete":
			_on_difficulty_preset_delete()
		"rename":
			_on_difficulty_preset_rename()
		_:
			GLogger.warning("未知的难度预设操作: %s" % action, "SettingList")

## 重命名当前预设：在设置行内打开输入框
func _on_difficulty_preset_rename() -> void:
	if _difficulty_edit_mode:
		GLogger.warning("编辑模式下不提供预设重命名", "SettingList")
		return
	var item: SettingItem = setting_items.get(DIFFICULTY_PRESET_ID)
	if item == null:
		GLogger.warning("未找到难度预设设置项，无法重命名", "SettingList")
		return
	var preset_id := _current_difficulty_preset_id()
	if preset_id < 0:
		GLogger.warning("没有可重命名的难度预设", "SettingList")
		return
	item.begin_preset_rename(GameplayPresets.get_preset_name(preset_id))

## 内联重命名提交：保存名称并刷新下拉显示
func _on_difficulty_preset_renamed(_id: String, new_name: String) -> void:
	var preset_id := _current_difficulty_preset_id()
	if preset_id < 0:
		GLogger.warning("没有可重命名的难度预设", "SettingList")
		_refresh_difficulty_preset_ui()
		return
	if not GameplayPresets.rename_preset(preset_id, new_name):
		GLogger.warning("重命名难度预设失败: %d -> %s" % [preset_id, new_name], "SettingList")
	_refresh_difficulty_preset_ui()

## 新增预设：复制当前生成设置并立即进入编辑模式
func _on_difficulty_preset_add() -> void:
	if _difficulty_edit_mode:
		if not _commit_current_preset_edit():
			GLogger.warning("新增预设前保存当前预设失败", "SettingList")
			return
	var values := _collect_generation_values_from_pending()
	var new_preset := GameplayPresets.add_preset(values)
	if new_preset.is_empty():
		GLogger.warning("新增难度预设失败", "SettingList")
		return
	var new_id := int(new_preset.get("id", -1))
	_difficulty_edit_mode = true
	_apply_difficulty_preset_selection(new_id)

## 删除当前预设：至少保留一个，删除后切换到回退预设
func _on_difficulty_preset_delete() -> void:
	var current_id := _current_difficulty_preset_id()
	if current_id < 0:
		GLogger.warning("没有可删除的难度预设", "SettingList")
		return
	if not GameplayPresets.delete_preset(current_id):
		GLogger.warning("删除难度预设失败: %d" % current_id, "SettingList")
		return
	var next_id := GameplayPresets.resolve_id(current_id)
	_apply_difficulty_preset_selection(next_id)

## apply_values_from_config=true: 仅切换锁定态（load_settings 后调用，值已就位）
## apply_values_from_config=false: 同时从 ConfigManager 重读受控项值刷新显示（外部切换难度后调用）
func _apply_difficulty_lock_state(apply_values_from_config: bool) -> void:
	var unlocked := _difficulty_edit_mode
	for setting_id in DIFFICULTY_LOCKED_IDS:
		if not setting_items.has(setting_id):
			continue
		var item: SettingItem = setting_items[setting_id]
		if item == null:
			continue
		if not apply_values_from_config:
			var mapping: Variant = SettingsMapper.mappings.get(setting_id)
			if mapping is Dictionary:
				var raw: Variant = ServiceHub.config.get_value(String(mapping.get("key", "")), "")
				var v: Variant = _convert_setting_value(setting_id, raw)
				if v != null:
					item.set_value(v)
					_pending_config[setting_id] = v
					_initial_config[setting_id] = v
				else:
					GLogger.warning("无法刷新生成设置值: %s=%s" % [setting_id, str(raw)], "SettingList")
		item.set_enabled(unlocked)

## ========== 设置项互斥锁定 ==========

## 刷新「随机音符颜色」与「统一音符颜色 / 三个单色设置」的可用状态。
##   随机 OFF → 单色可改；统一颜色无意义（禁用）
##   随机 ON  → 单色被每次游戏的随机值覆盖（禁用）；统一颜色可改
## 判据取 UI 控件当前值而非 _pending_config：切换的瞬间 option 已选中新项，
## 这样用户一点就能看到另一边灰掉，不必等保存。
func _apply_note_color_dependency_state() -> void:
	var random_item: SettingItem = setting_items.get(NOTE_COLOR_RANDOM_ID)
	if random_item == null:
		return
	# TYPE_OPTION 的 get_value() 返回选中索引，与本项 0=关 / 1=开 的语义一致
	var random_on: bool = int(random_item.get_value()) == 1

	var sync_item: SettingItem = setting_items.get(NOTE_COLOR_SYNC_ID)
	if sync_item != null:
		sync_item.set_enabled(random_on)

	for setting_id in NOTE_COLOR_SINGLE_IDS:
		var item: SettingItem = setting_items.get(setting_id)
		if item != null:
			item.set_enabled(not random_on)

## 供 SettingListItem.setup_item 调用：从场景直接 instantiate 出 TYPE_BUTTON 的 value_node
func make_value_button() -> Button:
	return VALUE_BUTTON_SCENE.instantiate() as Button
