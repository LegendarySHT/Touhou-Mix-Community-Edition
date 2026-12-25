extends "res://tests/helpers/base_test.gd"

## 谱面统计在线刷新落盘守卫（issue #110）：
## FileSystemManager.update_chart_stats 必须同时更新 info.json、ChartDB 与已水合的 MidiData，
## 且 ChartDB.UpdateChartStats 写回的数值能立即反映到排序结果。

const DB_DIR := "user://test_chart_stats_db/"
const DB_FILE := "user://test_chart_stats_db/charts.ldb"
const TMP_DIR := "user://test_chart_stats_local/"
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
	var info_path := TMP_DIR.path_join(FOLDER).path_join("info.json")
	if FileAccess.file_exists(info_path):
		DirAccess.remove_absolute(info_path)
	var chart_dir := TMP_DIR.path_join(FOLDER)
	if DirAccess.dir_exists_absolute(chart_dir):
		DirAccess.remove_absolute(chart_dir)
	if DirAccess.dir_exists_absolute(TMP_DIR):
		DirAccess.remove_absolute(TMP_DIR)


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
		"download_count": 1,
		"trial_count": 2,
		"up_count": 3,
		"down_count": 4,
		"avg_accuracy": 0.5,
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


func _write_info_json() -> String:
	var info_path := TMP_DIR.path_join(FOLDER).path_join("info.json")
	var json := {
		"hash": CHART_HASH,
		"name": "Song",
		"downloadCount": 1,
		"trialCount": 2,
		"upCount": 3,
		"downCount": 4,
		"avgAccuracy": 0.5,
	}
	var f := FileAccess.open(info_path, FileAccess.WRITE)
	assert_not_null(f, "必须能写临时 info.json：%s" % info_path)
	if f != null:
		f.store_string(JSON.stringify(json, "\t", false))
		f.close()
	return info_path


func test_ChartDB_UpdateChartStats_写回统计并影响排序() -> void:
	var other := "bbb_Song_Normal"
	var ok := _open_db_with({
		FOLDER: _chart_doc(),
		other: {
			"_is_full": true, "folder_name": other,
			"midi_id": "bbb", "file_hash": "bbb", "hash": "bbb",
			"name": "Other", "status": "APPROVED",
			"song_id": "song-2", "song_name": "Other",
			"album_id": "album-2", "album_name": "Album2",
			"song": {"_id": "song-2", "name": "Other", "track": 1},
			"album": {"_id": "album-2", "name": "Album2", "abbr": "A2", "date": "2026-01-01"},
			"download_count": 5,
		},
	})
	assert_true(ok)
	assert_true(ChartDB.UpdateChartStats(FOLDER, 100, 33, 12, 4, 0.9123, 123456))
	var gd: Dictionary = ChartDB.GetChartJson(CHART_HASH)
	assert_eq(int(gd.get("downloadCount", -1)), 100)
	assert_eq(int(gd.get("trialCount", -1)), 33)
	assert_eq(int(gd.get("upCount", -1)), 12)
	assert_eq(int(gd.get("downCount", -1)), 4)
	assert_near(float(gd.get("avgAccuracy", 0.0)), 0.9123)
	# 排序字段 1 = download_count，方向 1 = 降序：更新后 abc 应排到 bbb 前面
	var items: Array = ChartDB.GetSortedMidiListItems("ALL", 1, 1, "")
	assert_eq(items.size(), 2, "应有两条谱面")
	assert_eq(str(items[0].get("key", "")), FOLDER, "下载数更新后应排在第一位")
	# 相同数值再次写回应无变化
	assert_false(ChartDB.UpdateChartStats(FOLDER, 100, 33, 12, 4, 0.9123, 0))


func test_FileSystemManager_update_chart_stats_写回_json_DB_与已水合_MidiData() -> void:
	assert_true(_open_db_with({FOLDER: _chart_doc()}), "临时 DB 应打开成功")
	var info_path := _write_info_json()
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
	var midi := MidiData.new()
	midi.from_json(ChartDB.GetChartJson(CHART_HASH))
	midi.chart_key = FOLDER
	DataMGR.midis[FOLDER] = midi

	var changed: bool = _fs.update_chart_stats(CHART_HASH, {
		"downloadCount": 11,
		"playCount": 22,
		"likeCount": 33,
		"dislikeCount": 44,
		"avgAccuracy": 0.8765,
	})
	assert_true(changed, "统计有变化时应返回 true")

	# 1) info.json 落盘
	var rf := FileAccess.open(info_path, FileAccess.READ)
	assert_not_null(rf, "info.json 应可读")
	var parsed: Variant = JSON.parse_string(rf.get_as_text()) if rf != null else null
	if rf != null:
		rf.close()
	assert_true(parsed is Dictionary, "info.json 应是合法 JSON")
	var disk: Dictionary = parsed
	assert_eq(int(disk.get("downloadCount", -1)), 11)
	assert_eq(int(disk.get("trialCount", -1)), 22)
	assert_eq(int(disk.get("upCount", -1)), 33)
	assert_eq(int(disk.get("downCount", -1)), 44)
	assert_near(float(disk.get("avgAccuracy", 0.0)), 0.8765)

	# 2) ChartDB 文档同步
	var gd: Dictionary = ChartDB.GetChartJson(CHART_HASH)
	assert_eq(int(gd.get("downloadCount", -1)), 11)
	assert_eq(int(gd.get("trialCount", -1)), 22)
	assert_eq(int(gd.get("upCount", -1)), 33)
	assert_eq(int(gd.get("downCount", -1)), 44)

	# 3) 已水合 MidiData 同步（排序外，详情页也直接读它）
	assert_eq(midi.download_count, 11)
	assert_eq(midi.trial_count, 22)
	assert_eq(midi.up_count, 33)
	assert_eq(midi.down_count, 44)
	assert_near(midi.avg_accuracy, 0.8765)

	# 相同统计再次写回：无变化，不重复落盘
	assert_false(_fs.update_chart_stats(CHART_HASH, {
		"downloadCount": 11,
		"playCount": 22,
		"likeCount": 33,
		"dislikeCount": 44,
		"avgAccuracy": 0.8765,
	}))
