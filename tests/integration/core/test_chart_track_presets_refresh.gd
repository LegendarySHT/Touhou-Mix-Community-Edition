extends "res://tests/helpers/base_test.gd"

## 谱面音轨预设字段 trackPresets 的元数据刷新链路：
## 服务端响应 → info.json / ChartDB / 已水合 MidiData，并覆盖下载落盘白名单。

const DB_DIR := "user://test_track_presets_db/"
const DB_FILE := "user://test_track_presets_db/charts.ldb"
const TMP_DIR := "user://test_track_presets_local/"
const FOLDER := "abc_Song_Normal"
const CHART_HASH := "abc"

var _fs: FileSystemManager
var _had_prev_midi: bool = false
var _prev_midi: Variant = null


func before_each() -> void:
	DirAccess.make_dir_recursive_absolute(DB_DIR)
	DirAccess.make_dir_recursive_absolute(TMP_DIR.path_join(FOLDER))
	_fs = FileSystemManager.new()
	_had_prev_midi = DataMGR.midis.has(FOLDER)
	_prev_midi = DataMGR.midis.get(FOLDER)


func after_each() -> void:
	if _had_prev_midi:
		DataMGR.midis[FOLDER] = _prev_midi
	else:
		DataMGR.midis.erase(FOLDER)
	if is_instance_valid(_fs):
		_fs.free()
	_fs = null
	if ChartDB != null and ChartDB.IsOpen():
		ChartDB.CloseDb()
	for file_name in ["charts.ldb", "charts.ldb-log.ldb"]:
		var p := DB_DIR.path_join(file_name)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	if DirAccess.dir_exists_absolute(DB_DIR):
		DirAccess.remove_absolute(DB_DIR)
	var chart_dir := TMP_DIR.path_join(FOLDER)
	for file_name in ["info.json", "song.mid"]:
		var p := chart_dir.path_join(file_name)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	if DirAccess.dir_exists_absolute(chart_dir):
		DirAccess.remove_absolute(chart_dir)
	if DirAccess.dir_exists_absolute(TMP_DIR):
		DirAccess.remove_absolute(TMP_DIR)


func _presets() -> Array:
	return [
		{"role": "normal", "name": "中等", "pairs": [[1, 0], [1, 1], [2, 0]]},
		{"role": "", "name": "演出用", "pairs": [[0, 0]]},
	]


func _chart_doc() -> Dictionary:
	return {
		"_is_full": true,
		"folder_name": FOLDER,
		"path": TMP_DIR.path_join(FOLDER),
		"json_path": TMP_DIR.path_join(FOLDER).path_join("info.json"),
		"audio_path": "",
		"cover_path": "",
		"is_complete": true,
		"midi_id": CHART_HASH,
		"file_hash": CHART_HASH,
		"hash": CHART_HASH,
		"name": "Song",
		"description": "",
		"status": "APPROVED",
		"artist_name": "",
		"artist_url": "",
		"uploader_name": "",
		"uploader_id": "",
		"uploader_avatar_url": "",
		"author_name": "",
		"uploaded_date": "2026-01-01",
		"approved_date": "2026-01-01",
		"song_id": "song-1",
		"song_name": "Song",
		"album_id": "album-1",
		"album_name": "Album",
		"song": {"_id": "song-1", "name": "Song", "track": 1},
		"album": {"_id": "album-1", "name": "Album", "abbr": "ALB", "date": "2026-01-01"},
		"download_count": 0,
		"trial_count": 0,
		"up_count": 0,
		"down_count": 0,
		"avg_accuracy": 0.0,
		"track_presets": [],
	}


func _open_db_with(docs: Dictionary) -> bool:
	if ChartDB.IsOpen():
		ChartDB.CloseDb()
	var opened: bool = ChartDB.OpenDb(ProjectSettings.globalize_path(DB_FILE), "")
	assert_true(opened, "必须能打开临时 LiteDB：%s" % DB_FILE)
	if not opened:
		return false
	ChartDB.SaveChartsCache(docs)
	return true


func _write_info_json(presets: Array = []) -> String:
	var info_path := TMP_DIR.path_join(FOLDER).path_join("info.json")
	var json := {
		"hash": CHART_HASH,
		"name": "Song",
		"desc": "",
		"status": "APPROVED",
		"artistName": "",
		"artistUrl": "",
		"uploaderName": "",
		"uploaderId": "",
		"uploaderAvatarUrl": "",
		"uploadedDate": "2026-01-01",
		"approvedDate": "2026-01-01",
		"downloadCount": 0,
		"trialCount": 0,
		"upCount": 0,
		"downCount": 0,
		"avgAccuracy": 0.0,
		"trackPresets": presets,
		"song": {"_id": "song-1", "name": "Song", "track": 1, "author": ""},
		"album": {"_id": "album-1", "name": "Album", "abbr": "ALB", "date": "2026-01-01"},
	}
	var f := FileAccess.open(info_path, FileAccess.WRITE)
	assert_not_null(f, "必须能写临时 info.json：%s" % info_path)
	if f != null:
		f.store_string(JSON.stringify(json, "\t", false))
		f.close()
	return info_path


func _index_chart(info_path: String) -> void:
	_fs._index_chart_metadata(FOLDER, {
		"id": CHART_HASH,
		"folder_name": FOLDER,
		"path": TMP_DIR.path_join(FOLDER),
		"json_path": info_path,
		"audio_path": "",
		"cover_path": "",
		"is_complete": true,
		"midi_id": CHART_HASH,
		"file_hash": CHART_HASH,
		"hash": CHART_HASH,
	})


func _read_disk_info(info_path: String) -> Dictionary:
	var rf := FileAccess.open(info_path, FileAccess.READ)
	assert_not_null(rf, "info.json 应可读")
	if rf == null:
		return {}
	var parsed: Variant = JSON.parse_string(rf.get_as_text())
	rf.close()
	assert_true(parsed is Dictionary, "info.json 应是合法 JSON")
	return parsed if parsed is Dictionary else {}


func test_apply_chart_meta_to_local_json_合并_trackPresets并按规范化比较() -> void:
	var json := {"name": "Song", "trackPresets": [{"role": "easy", "name": "旧", "pairs": [[0, 0]]}]}
	var changed := FileSystemManager.apply_chart_meta_to_local_json(json, {
		"trackPresets": [
			{"role": "normal", "name": "中等", "pairs": [[2, 0], [1, 1], [1, 0], [1, 0]]},
			{"role": "", "name": "演出用", "pairs": [[0, 0]]},
		],
	})
	assert_true(changed, "trackPresets 有变化时应返回 true")
	assert_eq(json.get("trackPresets", []), _presets(), "应保存规范化后的预设（去重排序）")

	var unchanged := FileSystemManager.apply_chart_meta_to_local_json(json, {
		"trackPresets": _presets(),
	})
	assert_false(unchanged, "规范化后一致时不应判定为有变化")

	var missing := FileSystemManager.apply_chart_meta_to_local_json(json, {"title": "Song"})
	assert_false(missing, "响应缺 trackPresets 时保留本地旧值")
	assert_eq(json.get("trackPresets", []), _presets())


func test_FileSystemManager__extract_chart_fields_输出规范化的_track_presets() -> void:
	var flat := FileSystemManager._extract_chart_fields({
		"hash": CHART_HASH,
		"trackPresets": [
			{"role": "NORMAL", "name": " 中等 ", "pairs": [[2, 1], [0, 2], [2, 1]]},
		],
	})
	assert_eq(flat.get("track_presets", []), [
		{"role": "normal", "name": "中等", "pairs": [[0, 2], [2, 1]]},
	])


func test_ChartDB_UpdateChartInfo_写入并比较_track_presets() -> void:
	assert_true(_open_db_with({FOLDER: _chart_doc()}), "临时 DB 应打开成功")
	var flat := FileSystemManager._extract_chart_fields({"hash": CHART_HASH, "trackPresets": _presets()})
	var res: Dictionary = ChartDB.UpdateChartInfo(FOLDER, {"track_presets": flat["track_presets"]}, 0)
	assert_true(bool(res.get("changed", false)), "首次写入 track_presets 应返回 changed")

	var gd: Dictionary = ChartDB.GetChartJson(CHART_HASH)
	assert_eq(TrackPresets.normalize_presets(gd.get("trackPresets", [])), _presets(), "GetChartJson 应返回 trackPresets")

	var res2: Dictionary = ChartDB.UpdateChartInfo(FOLDER, {"track_presets": flat["track_presets"]}, 0)
	assert_false(bool(res2.get("changed", true)), "相同 track_presets 再次写回应返回 changed=false")


func test_update_chart_from_server_刷新_info_ChartDB_与已加载_MidiData() -> void:
	assert_true(_open_db_with({FOLDER: _chart_doc()}), "临时 DB 应打开成功")
	var info_path := _write_info_json([{"role": "easy", "name": "旧", "pairs": [[0, 0]]}])
	_index_chart(info_path)
	var midi := MidiData.new()
	midi.from_json(ChartDB.GetChartJson(CHART_HASH))
	midi.chart_key = FOLDER
	DataMGR.midis[FOLDER] = midi

	var updated: Dictionary = _fs.update_chart_from_server(CHART_HASH, {"trackPresets": _presets()})
	assert_true(bool(updated.get("changed", false)), "trackPresets 变化应触发刷新")
	assert_true(bool(updated.get("metadata_changed", false)), "应标记为元数据变化")

	var disk := _read_disk_info(info_path)
	assert_eq(TrackPresets.normalize_presets(disk.get("trackPresets", [])), _presets(), "info.json 应落盘新预设")
	var gd: Dictionary = ChartDB.GetChartJson(CHART_HASH)
	assert_eq(TrackPresets.normalize_presets(gd.get("trackPresets", [])), _presets(), "ChartDB 文档应同步新预设")
	assert_eq(midi.track_presets, _presets(), "已水合 MidiData 应同步新预设")

	var again: Dictionary = _fs.update_chart_from_server(CHART_HASH, {"trackPresets": _presets()})
	assert_false(bool(again.get("changed", true)), "预设未变化时不应重复刷新")


func test_ResourceManager__build_local_json_保留_trackPresets() -> void:
	var rm := ResourceManager.new()
	var local: Dictionary = rm._build_local_json({
		"hash": CHART_HASH,
		"title": "Song",
		"trackPresets": _presets(),
	})
	rm.free()
	assert_eq(local.get("trackPresets", []), _presets(), "下载落盘应保留服务端 trackPresets")
