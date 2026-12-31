## 音轨预设管理器
## 负责规范化谱面公开字段 trackPresets、按全局默认档位选择预设、应用到 MidiData 的轨道启用配置，
## 以及按当前启用集合精确匹配预设（不匹配则视为“自定义”）。
class_name TrackPresets
extends RefCounted

const LEVEL_EASY := 0
const LEVEL_NORMAL := 1
const LEVEL_HARD := 2
const LEVEL_COUNT := 3
const DEFAULT_LEVEL := LEVEL_NORMAL
const CFG_KEY := "default_track_preset"

const ROLE_KEYS: Array[String] = ["easy", "normal", "hard"]
const LEVEL_NAME_KEYS: Array[String] = ["简单", "中等", "困难"]

## 读取全局默认音轨预设档位
static func get_default_level() -> int:
	var cm: Variant = ServiceHub.config
	if cm == null:
		return DEFAULT_LEVEL
	return clampi(int(cm.get_int(CFG_KEY, DEFAULT_LEVEL)), 0, LEVEL_COUNT - 1)

## 档位显示名称
static func level_label(level: int) -> String:
	var raw := LEVEL_NAME_KEYS[clampi(level, 0, LEVEL_COUNT - 1)]
	return I18n.t(raw)

## 档位 → 稳定 role
static func level_to_role(level: int) -> String:
	return ROLE_KEYS[clampi(level, 0, LEVEL_COUNT - 1)]

## 规范化预设列表（保持字段顺序；role 仅 easy/normal/hard 或空；pairs 去重排序）
static func normalize_presets(raw: Variant) -> Array:
	var out: Array = []
	if not (raw is Array):
		return out
	var seen_names: Dictionary = {}
	var seen_roles: Dictionary = {}
	for item in raw:
		if not (item is Dictionary):
			continue
		var role := str(item.get("role", "")).strip_edges().to_lower()
		if role != "" and role not in ROLE_KEYS:
			role = ""
		if role != "" and seen_roles.has(role):
			role = ""
		var preset_name := str(item.get("name", "")).strip_edges()
		if preset_name.is_empty():
			continue
		var name_key := preset_name.to_lower()
		if seen_names.has(name_key):
			continue
		var pairs := normalize_pairs(item.get("pairs", []))
		if pairs.is_empty():
			continue
		seen_names[name_key] = true
		if role != "":
			seen_roles[role] = true
		out.append({"role": role, "name": preset_name, "pairs": pairs})
	return out

## 规范化 (track, channel) 列表：0 基轨道号、0–15 通道号，去重升序
static func normalize_pairs(raw: Variant) -> Array:
	var seen: Dictionary = {}
	if raw is Array:
		for item in raw:
			if not (item is Array) or item.size() < 2:
				continue
			var track_idx := int(item[0])
			var channel := int(item[1])
			if track_idx < 0 or channel < 0 or channel > 15:
				continue
			seen[_pair_key(track_idx, channel)] = true
	var keys: Array = seen.keys()
	keys.sort()
	var out: Array = []
	for key in keys:
		out.append([int(key) >> 8, int(key) & 0xFF])
	return out

static func _pair_key(track_idx: int, channel: int) -> int:
	return (track_idx << 8) | (channel & 0xFF)

## 获取曲目实际含音符的 (track, channel) 对列表
static func get_pairs(midi: MidiData) -> Array:
	if midi == null or midi.midi_file_path.is_empty():
		return []
	return PlaybackDisplay.soa_pairs_of(midi)

## 从 pairs 中提取唯一轨道编号（升序）
static func tracks_of_pairs(pairs: Array) -> Array[int]:
	var tracks: Array[int] = []
	for pair in pairs:
		if not (pair is Array) or pair.size() < 2:
			continue
		var track_idx := int(pair[0])
		if track_idx not in tracks:
			tracks.append(track_idx)
	tracks.sort()
	return tracks

## 当前启用集合的 pair key（升序）。未初始化 = 全部启用（来自 actual_pairs）
static func _current_pair_keys(midi: MidiData, actual_pairs: Array) -> Array:
	var keys: Dictionary = {}
	if midi == null:
		return []
	if not midi.is_track_config_initialized():
		for pair in actual_pairs:
			if pair is Array and pair.size() >= 2:
				keys[_pair_key(int(pair[0]), int(pair[1]))] = true
	else:
		for track_key in midi.selected_track_configs.keys():
			var channels: Variant = midi.selected_track_configs[track_key]
			if channels is Array:
				for ch in channels:
					keys[_pair_key(int(track_key), int(ch))] = true
	var out: Array = keys.keys()
	out.sort()
	return out

static func _preset_pair_keys(preset: Dictionary) -> Array:
	var pairs := normalize_pairs(preset.get("pairs", []))
	var keys: Array = []
	for pair in pairs:
		keys.append(_pair_key(int(pair[0]), int(pair[1])))
	keys.sort()
	return keys

## 按 role 查找预设下标（未找到 -1）
static func find_preset_index_by_role(presets: Array, role: String) -> int:
	if role.is_empty():
		return -1
	for i in range(presets.size()):
		if str((presets[i] as Dictionary).get("role", "")) == role:
			return i
	return -1

## 按当前启用集合精确匹配预设下标；多个相同取最前；无匹配返回 -1（自定义）
static func current_match_index(midi: MidiData, actual_pairs: Array = []) -> int:
	if midi == null:
		return -1
	var presets := normalize_presets(midi.track_presets)
	if presets.is_empty():
		return -1
	var pairs := actual_pairs if not actual_pairs.is_empty() else get_pairs(midi)
	var current_keys := _current_pair_keys(midi, pairs)
	for i in range(presets.size()):
		if _preset_pair_keys(presets[i]) == current_keys:
			return i
	return -1

## 指定档位的默认预设解析：
## 先按档位对应 role，再按 中等→简单→困难 回退其他 role，最后回退全部启用（index = -1）。
static func resolve_default_preset_for_level(midi: MidiData, level: int) -> Dictionary:
	var presets := normalize_presets(midi.track_presets) if midi != null else []
	var requested_role := level_to_role(level)
	var idx := find_preset_index_by_role(presets, requested_role)
	if idx >= 0:
		return {"index": idx, "preset": presets[idx], "fallback": false, "used_all": false}
	for fallback_level in [LEVEL_NORMAL, LEVEL_EASY, LEVEL_HARD]:
		var role := level_to_role(fallback_level)
		if role == requested_role:
			continue
		idx = find_preset_index_by_role(presets, role)
		if idx >= 0:
			return {"index": idx, "preset": presets[idx], "fallback": true, "used_all": false}
	return {"index": -1, "preset": {}, "fallback": false, "used_all": true}

static func resolve_default_preset(midi: MidiData) -> Dictionary:
	return resolve_default_preset_for_level(midi, get_default_level())

## 持久化曲目轨道配置到 ChartDb
static func persist_midi(midi: MidiData) -> bool:
	if midi == null:
		GLogger.warning("持久化音轨配置失败: MidiData 为空", "TrackPresets")
		return false
	var chart_id_cfg: String = midi.chart_key
	if chart_id_cfg.is_empty():
		chart_id_cfg = midi.file_hash if not midi.file_hash.is_empty() else midi.id
	if chart_id_cfg.is_empty():
		GLogger.error("持久化音轨配置失败: 谱面标识为空", "TrackPresets")
		return false
	if not MidiCore.UpdateConfig(chart_id_cfg, midi.export_runtime_config()):
		GLogger.error("持久化音轨配置失败: 数据库写入失败 (%s)" % chart_id_cfg, "TrackPresets")
		return false
	return true

## 把预设应用到曲目轨道配置；持久化可选。只改启用集合，不改音量/静音/独奏/乐器覆盖。
## index < 0 表示全部启用（无预设时的默认回退）。
static func apply_preset(midi: MidiData, index: int, persist := true, actual_pairs: Array = []) -> Dictionary:
	if midi == null:
		return {"ok": false, "index": index, "name": "", "tracks": [], "fallback_all": false, "persisted": false}
	var presets := normalize_presets(midi.track_presets)
	var pairs := actual_pairs if not actual_pairs.is_empty() else get_pairs(midi)
	if pairs.is_empty():
		return {"ok": false, "index": index, "name": "", "tracks": [], "fallback_all": false, "persisted": false}
	var allowed_keys: Dictionary = {}
	var allowed_pairs: Array = []
	var preset_name := ""
	if index >= 0 and index < presets.size():
		var preset: Dictionary = presets[index]
		preset_name = str(preset.get("name", ""))
		allowed_pairs = normalize_pairs(preset.get("pairs", []))
		for pair in allowed_pairs:
			allowed_keys[_pair_key(int(pair[0]), int(pair[1]))] = true
	midi.selected_track_configs.clear()
	var applied := 0
	if not allowed_keys.is_empty():
		for pair in pairs:
			if not (pair is Array) or pair.size() < 2:
				continue
			var track_idx := int(pair[0])
			var channel := int(pair[1])
			if allowed_keys.has(_pair_key(track_idx, channel)):
				midi.set_track_channel_enabled(track_idx, channel, true)
				applied += 1
	var fallback_all := false
	if applied == 0:
		fallback_all = true
		for pair in pairs:
			if not (pair is Array) or pair.size() < 2:
				continue
			midi.set_track_channel_enabled(int(pair[0]), int(pair[1]), true)
			applied += 1
	midi.set_track_config_initialized(true)
	var result: Dictionary = {
		"ok": applied > 0,
		"index": index,
		"name": preset_name,
		"tracks": _tracks_from_enabled_configs(midi) if not fallback_all else tracks_of_pairs(pairs),
		"fallback_all": fallback_all,
		"persisted": false,
	}
	if persist:
		result["persisted"] = persist_midi(midi)
	return result

static func _tracks_from_enabled_configs(midi: MidiData) -> Array[int]:
	var tracks: Array[int] = []
	if midi == null:
		return tracks
	for track_key in midi.selected_track_configs.keys():
		var channels: Variant = midi.selected_track_configs[track_key]
		if channels is Array and not (channels as Array).is_empty():
			tracks.append(int(track_key))
	tracks.sort()
	return tracks

## 新曲目首次加载：按全局默认档位解析并应用预设（不在此处落盘，由 EnsureDefaultsOnce 统一写）
static func apply_default_for_new_midi(midi: MidiData, actual_pairs: Array = []) -> Dictionary:
	if midi == null:
		return {"ok": false, "index": -1, "name": "", "tracks": [], "fallback_all": false, "persisted": false}
	var resolved := resolve_default_preset(midi)
	var result := apply_preset(midi, int(resolved.get("index", -1)), false, actual_pairs)
	result["resolved"] = resolved
	return result

## 供 UI 调用：应用音轨预设并落盘
static func apply_to_midi(midi: MidiData, index: int, persist := true) -> Dictionary:
	return apply_preset(midi, index, persist)

## 生成选项面板条目：谱面字段顺序的全部预设 + 末尾“自定义”
static func get_entries(midi: MidiData, actual_pairs: Array = []) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if midi == null:
		return entries
	var presets := normalize_presets(midi.track_presets)
	for i in range(presets.size()):
		var preset: Dictionary = presets[i]
		var pairs := normalize_pairs(preset.get("pairs", []))
		entries.append({
			"index": i,
			"role": str(preset.get("role", "")),
			"name": str(preset.get("name", "")),
			"pairs": pairs,
			"tracks": tracks_of_pairs(pairs),
			"is_custom": false,
		})
	var pairs_all := actual_pairs if not actual_pairs.is_empty() else get_pairs(midi)
	var current_keys := _current_pair_keys(midi, pairs_all)
	var current_pairs: Array = []
	for key in current_keys:
		current_pairs.append([int(key) >> 8, int(key) & 0xFF])
	entries.append({
		"index": -1,
		"role": "",
		"name": I18n.t("自定义"),
		"pairs": current_pairs,
		"tracks": tracks_of_pairs(current_pairs),
		"is_custom": true,
	})
	return entries

## 选项面板文本：音轨预设名称 + 启用轨道编号
static func format_entry_text(entry: Dictionary) -> String:
	var preset_label := I18n.t("音轨预设")
	var tracks_label := I18n.t("启用音轨")
	var name_text := String(entry.get("name", ""))
	var tracks: Array = entry.get("tracks", [])
	if tracks.is_empty():
		tracks = tracks_of_pairs(entry.get("pairs", []))
	var track_parts: PackedStringArray = PackedStringArray()
	for t in tracks:
		track_parts.append(str(int(t)))
	if track_parts.is_empty():
		return "%s: %s" % [preset_label, name_text]
	return "%s: %s | %s: %s" % [preset_label, name_text, tracks_label, ", ".join(track_parts)]
