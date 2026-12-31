## 难度预设管理器
## 管理预设列表（内置四种难度 + 用户自定义）及「生成设置」整组参数的应用与持久化。
class_name GameplayPresets
extends RefCounted

const PRESET_CFG_KEY := "difficulty"
const DEFAULT_PRESET_ID := 1
const DEFAULT_CONFIG_PATH := "res://Resources/Config/config.ini"
const PRESET_FILE_VERSION := 2

## 受难度预设控制的生成设置项（设置页「生成设置」中除「难度预设」外的全部项）
const GENERATION_SETTING_IDS: Array[String] = [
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

## 内置预设：沿用原 MidiView 四个难度的参数，其余生成设置取 config.ini 默认值
const BUILTIN_PRESETS: Array[Dictionary] = [
	{
		"id": 0,
		"name": "Easy",
		"overrides": {
			"max_simultaneous_blocks": 2,
			"min_tap_interval": 0.3,
			"near_note_slide_window_seconds": 0.3,
			"min_touch_cooldown_time": 0.3,
			"max_touch_move_speed": 800,
			"max_block_coalesce_time": 5,
		},
	},
	{
		"id": 1,
		"name": "Normal",
		"overrides": {
			"max_simultaneous_blocks": 2,
			"min_tap_interval": 0.15,
			"near_note_slide_window_seconds": 0.15,
			"min_touch_cooldown_time": 0.15,
			"max_touch_move_speed": 1200,
			"max_block_coalesce_time": 8,
		},
	},
	{
		"id": 2,
		"name": "Hard",
		"overrides": {
			"max_simultaneous_blocks": 3,
			"min_tap_interval": 0.15,
			"near_note_slide_window_seconds": 0.15,
			"min_touch_cooldown_time": 0.1,
			"max_touch_move_speed": 99999,
			"max_block_coalesce_time": 12,
		},
	},
	{
		"id": 3,
		"name": "Lunatic",
		"overrides": {
			"max_simultaneous_blocks": 8,
			"min_tap_interval": 0.0,
			"near_note_slide_window_seconds": 0.0,
			"min_touch_cooldown_time": 0.0,
			"max_touch_move_speed": 99999,
			"max_block_coalesce_time": 0,
		},
	},
]

static var _generation_defaults_cache: Dictionary = {}

## 预设文件路径（存放在可移动存储根的设置目录）
static func get_preset_file_path() -> String:
	return PathHelper.get_difficulty_presets_path()

## 读取 config.ini 的默认值并按 SettingsMapper 类型转换
static func _read_config_defaults_raw() -> Dictionary:
	var flat: Dictionary = {}
	if not FileAccess.file_exists(DEFAULT_CONFIG_PATH):
		GLogger.warning("默认配置文件不存在: %s" % DEFAULT_CONFIG_PATH, "GameplayPresets")
		return flat
	var f := FileAccess.open(DEFAULT_CONFIG_PATH, FileAccess.READ)
	if f == null:
		GLogger.warning("无法读取默认配置文件: %s" % DEFAULT_CONFIG_PATH, "GameplayPresets")
		return flat
	var parsed: Variant = IniParser.parse(f.get_as_text())
	f.close()
	if not (parsed is Dictionary):
		GLogger.warning("默认配置文件解析失败: %s" % DEFAULT_CONFIG_PATH, "GameplayPresets")
		return flat
	for section in parsed.keys():
		var sec: Variant = parsed[section]
		if sec is Dictionary:
			for k in sec.keys():
				if not flat.has(k):
					flat[k] = sec[k]
	return flat

## 将任意来源的值转换为设置项对应的类型
static func _convert_value(setting_id: String, raw: Variant) -> Variant:
	if raw == null:
		GLogger.warning("设置项值为空: %s" % setting_id, "GameplayPresets")
		return null
	var value_type := "string"
	if SettingsMapper.mappings.has(setting_id):
		value_type = String(SettingsMapper.mappings[setting_id].get("value_type", "string"))
	else:
		GLogger.warning("未找到设置映射: %s" % setting_id, "GameplayPresets")
	match value_type:
		"int":
			if raw is int:
				return raw
			if raw is float:
				return int(raw)
			if raw is bool:
				return 1 if raw else 0
			var s := str(raw).strip_edges()
			if s.is_valid_int():
				return int(s)
			if s.is_valid_float():
				return int(float(s))
			GLogger.warning("无法转换为整数: %s=%s" % [setting_id, str(raw)], "GameplayPresets")
			return null
		"float":
			if raw is float:
				return raw
			if raw is int:
				return float(raw)
			if raw is bool:
				return 1.0 if raw else 0.0
			var sf := str(raw).strip_edges()
			if sf.is_valid_float():
				return float(sf)
			GLogger.warning("无法转换为浮点数: %s=%s" % [setting_id, str(raw)], "GameplayPresets")
			return null
		"bool":
			return ConfigManager.parse_bool(raw)
		_:
			return str(raw)

## 生成设置的默认值（来自 config.ini，按设置项类型转换）
static func get_generation_defaults() -> Dictionary:
	if not _generation_defaults_cache.is_empty():
		return _generation_defaults_cache
	var flat := _read_config_defaults_raw()
	var out: Dictionary = {}
	for setting_id in GENERATION_SETTING_IDS:
		if flat.has(setting_id):
			var converted: Variant = _convert_value(setting_id, flat[setting_id])
			if converted != null:
				out[setting_id] = converted
		else:
			GLogger.warning("config.ini 缺少生成设置默认值: %s" % setting_id, "GameplayPresets")
	# 缺失项按值类型补零值，保证预设始终包含全部键
	for setting_id in GENERATION_SETTING_IDS:
		if out.has(setting_id):
			continue
		var value_type := String(SettingsMapper.mappings.get(setting_id, {}).get("value_type", "string"))
		match value_type:
			"int":
				out[setting_id] = 0
			"float":
				out[setting_id] = 0.0
			"bool":
				out[setting_id] = false
			_:
				out[setting_id] = ""
	_generation_defaults_cache = out
	return _generation_defaults_cache

## 将任意值字典规整为包含全部受控项的完整字典（缺失项取默认值）
## 旧版预设首次引入邻轨近音转滑块参数时，初值跟随该预设的连点最小时间间隔；
## 显式保存过该参数的当前版预设则允许独立调整。
static func normalize_values(raw: Variant, source_version: int = PRESET_FILE_VERSION) -> Dictionary:
	var out := get_generation_defaults().duplicate(true)
	if raw is Dictionary:
		for setting_id in GENERATION_SETTING_IDS:
			if raw.has(setting_id):
				var converted: Variant = _convert_value(setting_id, raw[setting_id])
				if converted != null:
					out[setting_id] = converted
		if source_version < 2 or not raw.has("near_note_slide_window_seconds"):
			out["near_note_slide_window_seconds"] = float(out["min_tap_interval"])
	if out.has("default_track_preset"):
		out["default_track_preset"] = clampi(int(out["default_track_preset"]), 0, 2)
	return out

## 内置默认预设列表
static func default_presets() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for builtin in BUILTIN_PRESETS:
		var values := get_generation_defaults().duplicate(true)
		var overrides: Variant = builtin.get("overrides", {})
		if overrides is Dictionary:
			for key in overrides.keys():
				var converted: Variant = _convert_value(String(key), overrides[key])
				if converted != null:
					values[key] = converted
		result.append({
			"id": int(builtin["id"]),
			"name": String(builtin["name"]),
			"values": values,
		})
	return result

## 读取预设列表；文件不存在或内容无效时回退到内置默认预设
static func load_presets() -> Array[Dictionary]:
	var path := get_preset_file_path()
	if not FileAccess.file_exists(path):
		return default_presets()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		GLogger.warning("无法读取难度预设文件: %s" % path, "GameplayPresets")
		return default_presets()
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if not (parsed is Dictionary) or not (parsed.get("presets", null) is Array):
		GLogger.warning("难度预设文件格式无效，使用默认预设: %s" % path, "GameplayPresets")
		return default_presets()
	var source_version := maxi(1, int(parsed.get("version", 1)))
	var result: Array[Dictionary] = []
	for raw_preset in parsed["presets"]:
		if not (raw_preset is Dictionary):
			continue
		var pid := int(raw_preset.get("id", -1))
		if pid < 0:
			continue
		var pname := str(raw_preset.get("name", "Preset %d" % pid)).strip_edges()
		if pname.is_empty():
			pname = "Preset %d" % pid
		result.append({
			"id": pid,
			"name": pname,
			"values": normalize_values(raw_preset.get("values", {}), source_version),
		})
	if result.is_empty():
		GLogger.warning("难度预设文件没有任何有效预设，使用默认预设: %s" % path, "GameplayPresets")
		return default_presets()
	return result

## 保存预设列表到设置目录
static func save_presets(presets: Array[Dictionary]) -> bool:
	var path := get_preset_file_path()
	var dir := path.get_base_dir()
	if not PathHelper.ensure_dir_exists(dir):
		GLogger.error("无法创建难度预设目录: %s" % dir, "GameplayPresets")
		return false
	var data := {"version": PRESET_FILE_VERSION, "presets": []}
	for preset in presets:
		data["presets"].append({
			"id": int(preset.get("id", -1)),
			"name": str(preset.get("name", "")),
			"values": normalize_values(preset.get("values", {})),
		})
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		GLogger.error("无法写入难度预设文件: %s (错误码 %d)" % [path, FileAccess.get_open_error()], "GameplayPresets")
		return false
	f.store_string(JSON.stringify(data, "\t"))
	f.close()
	return true

## 按 id 查找预设，不存在时返回空字典
static func get_preset(preset_id: int, presets: Array[Dictionary] = []) -> Dictionary:
	var list: Array[Dictionary] = presets if not presets.is_empty() else load_presets()
	for preset in list:
		if int(preset.get("id", -1)) == preset_id:
			return preset
	return {}

## 解析有效预设 id：不存在时回退到默认预设，再回退到列表第一项；列表为空返回 -1
static func resolve_id(preset_id: int, presets: Array[Dictionary] = []) -> int:
	var list: Array[Dictionary] = presets if not presets.is_empty() else load_presets()
	if list.is_empty():
		return -1
	for preset in list:
		if int(preset.get("id", -1)) == preset_id:
			return preset_id
	for preset in list:
		if int(preset.get("id", -1)) == DEFAULT_PRESET_ID:
			return DEFAULT_PRESET_ID
	return int(list[0].get("id", -1))

## 当前生效的难度预设 id
static func get_active_id() -> int:
	var cm: Variant = ServiceHub.config
	var configured_id := DEFAULT_PRESET_ID
	if cm != null:
		configured_id = int(cm.get_int(PRESET_CFG_KEY, DEFAULT_PRESET_ID))
	else:
		GLogger.warning("ConfigManager 未就绪，使用默认难度预设", "GameplayPresets")
	return resolve_id(configured_id)

## 获取预设显示名称
static func get_preset_name(preset_id: int, presets: Array[Dictionary] = []) -> String:
	var preset := get_preset(preset_id, presets)
	if preset.is_empty():
		return ""
	return String(preset.get("name", ""))

## 获取指定预设的完整生成设置值
static func get_values_for_preset(preset_id: int, presets: Array[Dictionary] = []) -> Dictionary:
	var preset := get_preset(preset_id, presets)
	if preset.is_empty():
		return {}
	return normalize_values(preset.get("values", {}))

## 应用指定预设：写入全部受控生成设置与 difficulty 配置，并按需保存
static func apply_preset(preset_id: int, save := true) -> bool:
	var cm: Variant = ServiceHub.config
	if cm == null:
		GLogger.error("ConfigManager 未就绪，无法应用难度预设", "GameplayPresets")
		return false
	var presets := load_presets()
	var actual_id := resolve_id(preset_id, presets)
	if actual_id < 0:
		GLogger.error("没有可用的难度预设", "GameplayPresets")
		return false
	if actual_id != preset_id:
		GLogger.warning("难度预设 %d 不存在，回退为 %d" % [preset_id, actual_id], "GameplayPresets")
	var values := get_values_for_preset(actual_id, presets)
	if values.is_empty():
		GLogger.error("无法读取难度预设值: %d" % actual_id, "GameplayPresets")
		return false
	for setting_id in GENERATION_SETTING_IDS:
		if not SettingsMapper.mappings.has(setting_id):
			GLogger.error("未找到设置映射: %s" % setting_id, "GameplayPresets")
			continue
		var key := String(SettingsMapper.mappings[setting_id].get("key", setting_id))
		if values.has(setting_id):
			cm.set_value_and_notify(key, values[setting_id])
		else:
			GLogger.error("难度预设缺少设置值: %s" % setting_id, "GameplayPresets")
	cm.set_value_and_notify(PRESET_CFG_KEY, actual_id)
	if save:
		if not cm.save_config(ConfigManager.USER_CONFIG_PATH):
			GLogger.error("保存配置文件失败: %s" % ConfigManager.USER_CONFIG_PATH, "GameplayPresets")
	GLogger.info("应用难度预设: %d (%s)" % [actual_id, get_preset_name(actual_id, presets)], "GameplayPresets")
	return true

## 新增预设（复制给定值），返回新预设字典；失败返回空字典
static func add_preset(values: Dictionary) -> Dictionary:
	var presets := load_presets()
	var max_id := -1
	var used_names: Dictionary = {}
	for preset in presets:
		max_id = maxi(max_id, int(preset.get("id", -1)))
		used_names[String(preset.get("name", ""))] = true
	var next_id := maxi(max_id + 1, 4)
	var base_name := "Custom"
	var seq := 1
	var new_name := base_name
	while used_names.has(new_name):
		seq += 1
		new_name = "%s %d" % [base_name, seq]
	var new_preset := {
		"id": next_id,
		"name": new_name,
		"values": normalize_values(values),
	}
	presets.append(new_preset)
	if not save_presets(presets):
		return {}
	return new_preset

## 更新指定预设的生成设置值
static func update_preset_values(preset_id: int, values: Dictionary, save := true) -> bool:
	var presets := load_presets()
	var found := false
	for preset in presets:
		if int(preset.get("id", -1)) == preset_id:
			preset["values"] = normalize_values(values)
			found = true
			break
	if not found:
		GLogger.warning("要更新的难度预设不存在: %d" % preset_id, "GameplayPresets")
		return false
	if not save:
		return true
	return save_presets(presets)

## 重命名指定预设；名称为空、过长或与其它预设重名时拒绝
static func rename_preset(preset_id: int, new_name: String) -> bool:
	var trimmed := new_name.strip_edges()
	if trimmed.is_empty():
		GLogger.warning("难度预设名称不能为空", "GameplayPresets")
		return false
	if trimmed.length() > 32:
		GLogger.warning("难度预设名称过长: %s" % trimmed, "GameplayPresets")
		return false
	var presets := load_presets()
	var found := false
	for preset in presets:
		var pid := int(preset.get("id", -1))
		if pid == preset_id:
			found = true
		elif String(preset.get("name", "")) == trimmed:
			GLogger.warning("难度预设名称已存在: %s" % trimmed, "GameplayPresets")
			return false
	if not found:
		GLogger.warning("要重命名的难度预设不存在: %d" % preset_id, "GameplayPresets")
		return false
	for preset in presets:
		if int(preset.get("id", -1)) == preset_id:
			preset["name"] = trimmed
			break
	return save_presets(presets)

## 删除指定预设；至少保留一个预设
static func delete_preset(preset_id: int) -> bool:
	var presets := load_presets()
	if presets.size() <= 1:
		GLogger.warning("至少需要保留一个难度预设", "GameplayPresets")
		return false
	var remaining: Array[Dictionary] = []
	var removed := false
	for preset in presets:
		if int(preset.get("id", -1)) == preset_id:
			removed = true
			continue
		remaining.append(preset)
	if not removed:
		GLogger.warning("要删除的难度预设不存在: %d" % preset_id, "GameplayPresets")
		return false
	return save_presets(remaining)

## 恢复默认预设列表
static func reset_to_defaults() -> bool:
	return save_presets(default_presets())
