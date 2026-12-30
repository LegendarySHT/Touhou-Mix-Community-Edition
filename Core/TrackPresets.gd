## 音轨预设管理器
## 负责把谱面简介解析出的推荐音轨按难度档位归类、解析回退，并应用到 MidiData 的轨道启用配置。
class_name TrackPresets
extends RefCounted

const LEVEL_EASY := 0
const LEVEL_NORMAL := 1
const LEVEL_HARD := 2
const LEVEL_COUNT := 3
const DEFAULT_LEVEL := LEVEL_NORMAL
const CFG_KEY := "default_track_preset"

const PRESET_KEYS: Array[String] = ["easy", "normal", "hard"]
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

## 将任意来源的轨预设字典规整为 {easy: [], normal: [], hard: []}（0-based 轨道号、去重、升序）
static func normalize_presets(raw: Variant) -> Dictionary:
	var out := {"easy": [], "normal": [], "hard": []}
	if not (raw is Dictionary):
		return out
	for key in PRESET_KEYS:
		var arr: Variant = raw.get(key, [])
		var tracks: Array[int] = []
		if arr is Array:
			for t in arr:
				var idx := int(t)
				if idx >= 0 and idx not in tracks:
					tracks.append(idx)
		tracks.sort()
		out[key] = tracks
	return out

## 从谱面简介解析各档位推荐音轨
static func parse_presets(description: String) -> Dictionary:
	var parsed: Dictionary = MidiDescriptionParser.parse(description)
	return normalize_presets(parsed.get("track_presets", {}))

## 解析指定档位的实际可用音轨；当前档位无推荐时按 中等→简单→困难 依次回退
static func resolve(presets: Variant, level: int) -> Dictionary:
	var norm := normalize_presets(presets)
	var requested := clampi(level, 0, LEVEL_COUNT - 1)
	var order: Array[int] = [requested]
	for fallback_level in [LEVEL_NORMAL, LEVEL_EASY, LEVEL_HARD]:
		if fallback_level not in order:
			order.append(fallback_level)
	for candidate in order:
		var tracks: Array = norm[PRESET_KEYS[candidate]]
		if not tracks.is_empty():
			var out_tracks: Array[int] = []
			for t in tracks:
				out_tracks.append(int(t))
			return {
				"tracks": out_tracks,
				"requested_level": requested,
				"resolved_level": candidate,
				"fallback": candidate != requested,
				"has_presets": true,
			}
	return {
		"tracks": [],
		"requested_level": requested,
		"resolved_level": requested,
		"fallback": false,
		"has_presets": false,
	}

## 当前曲目使用的档位：优先曲目已保存档位，否则取全局默认音轨预设
static func current_level(midi: MidiData) -> int:
	if midi != null and midi.track_preset >= 0 and midi.track_preset < LEVEL_COUNT:
		return midi.track_preset
	return get_default_level()

## 获取曲目可用的 (track, channel) 对列表
static func get_pairs(midi: MidiData) -> Array:
	if midi == null or midi.midi_file_path.is_empty():
		return []
	return PlaybackDisplay.soa_pairs_of(midi)

## 从 pairs 中提取实际生效的轨道编号列表（升序）
static func effective_tracks(pairs: Array, allowed: Dictionary, use_all: bool) -> Array[int]:
	var tracks: Array[int] = []
	for pair in pairs:
		if not (pair is Array) or pair.size() < 2:
			continue
		var track_idx := int(pair[0])
		if (use_all or allowed.has(track_idx)) and track_idx not in tracks:
			tracks.append(track_idx)
	tracks.sort()
	return tracks

## 把档位应用到曲目轨道配置（不落盘），返回应用结果
static func assign_preset(midi: MidiData, level: int, desc_presets: Variant) -> Dictionary:
	var requested := clampi(level, 0, LEVEL_COUNT - 1)
	var res := resolve(desc_presets, requested)
	var tracks: Array = res.get("tracks", [])
	var allowed: Dictionary = {}
	for t in tracks:
		allowed[int(t)] = true
	var pairs := get_pairs(midi)
	if pairs.is_empty():
		# 无法取得轨道-通道对时不改动现有配置，避免把启用集合清空
		GLogger.warning("无法获取曲目的轨道-通道对，保留现有轨道配置: %s" % (midi.chart_key if midi != null else ""), "TrackPresets")
		return {
			"ok": false,
			"requested_level": requested,
			"resolved_level": int(res.get("resolved_level", requested)),
			"fallback": bool(res.get("fallback", false)),
			"fallback_all": false,
			"used_all_tracks": false,
			"tracks": [],
		}
	var use_all := not bool(res.get("has_presets", false)) or tracks.is_empty()
	var fallback_all := false
	midi.selected_track_configs.clear()
	var applied := 0
	for pair in pairs:
		if not (pair is Array) or pair.size() < 2:
			continue
		var track_idx := int(pair[0])
		var channel := int(pair[1])
		if use_all or allowed.has(track_idx):
			midi.set_track_channel_enabled(track_idx, channel, true)
			applied += 1
	# 推荐音轨在谱面中不存在时回退为全部启用，避免没有任何启用音轨
	if applied == 0:
		fallback_all = true
		use_all = true
		for pair in pairs:
			if not (pair is Array) or pair.size() < 2:
				continue
			midi.set_track_channel_enabled(int(pair[0]), int(pair[1]), true)
			applied += 1
	midi.track_preset = requested
	midi.set_track_config_initialized(true)
	var enabled := effective_tracks(pairs, allowed, use_all)
	return {
		"ok": applied > 0,
		"requested_level": requested,
		"resolved_level": int(res.get("resolved_level", requested)),
		"fallback": bool(res.get("fallback", false)),
		"fallback_all": fallback_all,
		"used_all_tracks": use_all,
		"tracks": enabled,
	}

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

## 供 UI 调用：应用音轨预设并落盘
static func apply_to_midi(midi: MidiData, level: int, persist := true) -> Dictionary:
	if midi == null:
		return {"ok": false, "requested_level": clampi(level, 0, LEVEL_COUNT - 1), "tracks": []}
	var desc_presets := parse_presets(midi.description)
	var result := assign_preset(midi, level, desc_presets)
	if not bool(result.get("ok", false)):
		result["persisted"] = false
		return result
	if persist:
		result["persisted"] = persist_midi(midi)
	else:
		result["persisted"] = false
	return result

## 生成用于选项面板展示的三个档位条目
static func get_entries(midi: MidiData) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var presets := parse_presets(midi.description) if midi != null else normalize_presets({})
	var pairs := get_pairs(midi) if midi != null else []
	var all_tracks: Array[int] = []
	for pair in pairs:
		if not (pair is Array) or pair.size() < 2:
			continue
		var track_idx := int(pair[0])
		if track_idx not in all_tracks:
			all_tracks.append(track_idx)
	all_tracks.sort()
	for level in LEVEL_COUNT:
		var res := resolve(presets, level)
		var tracks: Array = res.get("tracks", [])
		var allowed: Dictionary = {}
		for t in tracks:
			allowed[int(t)] = true
		var used_all := false
		var display_tracks: Array[int] = []
		if not pairs.is_empty():
			var effective := effective_tracks(pairs, allowed, false)
			if tracks.is_empty() or effective.is_empty():
				used_all = true
				for t in all_tracks:
					display_tracks.append(t)
			else:
				for t in effective:
					display_tracks.append(t)
		else:
			for t in tracks:
				display_tracks.append(int(t))
		var resolved_level := int(res.get("resolved_level", level))
		entries.append({
			"level": level,
			"name": level_label(level),
			"tracks": display_tracks,
			"resolved_level": resolved_level,
			"fallback": bool(res.get("fallback", false)),
			"fallback_name": level_label(resolved_level),
			"used_all_tracks": used_all,
		})
	return entries

## 选项面板文本：音轨预设名称 + 当前生效的启用音轨编号
static func format_entry_text(entry: Dictionary) -> String:
	var preset_label := I18n.t("音轨预设")
	var tracks_label := I18n.t("启用音轨")
	var name_text := String(entry.get("name", ""))
	if bool(entry.get("fallback", false)):
		name_text = "%s (%s %s)" % [name_text, I18n.t("回退"), String(entry.get("fallback_name", ""))]
	if bool(entry.get("used_all_tracks", false)):
		name_text = "%s (%s)" % [name_text, I18n.t("全部音轨")]
	var tracks: Array = entry.get("tracks", [])
	var track_parts: PackedStringArray = PackedStringArray()
	for t in tracks:
		track_parts.append(str(int(t)))
	if track_parts.is_empty():
		return "%s: %s" % [preset_label, name_text]
	return "%s: %s | %s: %s" % [preset_label, name_text, tracks_label, ", ".join(track_parts)]
