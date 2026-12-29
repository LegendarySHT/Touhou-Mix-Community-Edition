extends "res://tests/helpers/base_test.gd"

## 内置谱面直接读取 res://Resources/Charts 的路径解析、扫描、只读保护与 copy-on-write。

const TEST_ROOT := "user://test_builtin_charts_res/"
const DB_FILE := "user://test_builtin_charts_res/charts.ldb"

var _fs: FileSystemManager
var _prev_root: String = ""
var _builtin_folder: String = ""
var _builtin_meta: Dictionary = {}


func before_each() -> void:
	_prev_root = PathHelper.get_storage_root()
	_remove_dir_recursive(TEST_ROOT)
	PathHelper.set_storage_root(TEST_ROOT)
	DirAccess.make_dir_recursive_absolute(FileSystemManager.CHARTS_DIR)
	_fs = FileSystemManager.new()
	_builtin_folder = _find_builtin_sample_folder()
	assert_false(_builtin_folder.is_empty(), "res://Resources/Charts 应至少有一个内置谱面样本")
	_builtin_meta = _fs._scan_chart_folder_metadata(_builtin_folder)


func after_each() -> void:
	if ChartDB != null and ChartDB.IsOpen():
		ChartDB.CloseDb()
	if is_instance_valid(_fs):
		_fs.free()
	_fs = null
	_remove_dir_recursive(TEST_ROOT)
	PathHelper.set_storage_root(_prev_root)


func _remove_dir_recursive(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		_remove_dir_recursive(path.path_join(d))
	DirAccess.remove_absolute(path)


func _find_builtin_sample_folder() -> String:
	var dir := DirAccess.open(FileSystemManager.DEFAULT_CHARTS_SRC)
	if dir == null:
		return ""
	dir.list_dir_begin()
	var fn := dir.get_next()
	while fn != "":
		if dir.current_is_dir() and not fn.begins_with("."):
			var p := FileSystemManager.DEFAULT_CHARTS_SRC.path_join(fn)
			if FileAccess.file_exists(p.path_join("info.json")) \
					and FileAccess.file_exists(p.path_join("song.mid")):
				dir.list_dir_end()
				return fn
		fn = dir.get_next()
	dir.list_dir_end()
	return ""


func _builtin_dir() -> String:
	return FileSystemManager.DEFAULT_CHARTS_SRC.path_join(_builtin_folder)


func _user_dir() -> String:
	return FileSystemManager.CHARTS_DIR.path_join(_builtin_folder)


func _builtin_doc() -> Dictionary:
	var hash := _builtin_folder.split("_")[0]
	var dir := _builtin_dir()
	return {
		"_is_full": true,
		"folder_name": _builtin_folder,
		"path": dir,
		"json_path": dir.path_join("info.json"),
		"audio_path": "",
		"cover_path": "",
		"is_complete": true,
		"midi_id": hash,
		"file_hash": hash,
		"hash": hash,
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


func test_列表合并内置目录且_用户同名优先() -> void:
	var user_only: String = FileSystemManager.CHARTS_DIR.path_join("zzz_user_only_test")
	DirAccess.make_dir_recursive_absolute(user_only)
	DirAccess.make_dir_recursive_absolute(_user_dir())
	var names: Array = _fs._list_chart_folder_names()
	assert_true(names.has(_builtin_folder), "内置目录应包含在列表里")
	assert_eq(names.count(_builtin_folder), 1, "同名用户覆盖目录与内置目录只能出现一次")
	assert_true(names.has("zzz_user_only_test"))
	var builtin_only := ""
	for fn in DirAccess.get_directories_at(FileSystemManager.DEFAULT_CHARTS_SRC):
		if fn != _builtin_folder and not fn.begins_with("."):
			builtin_only = fn
			break
	assert_false(builtin_only.is_empty(), "res://Resources/Charts 应至少有两个内置谱面")
	assert_true(names.has(builtin_only), "仅内置目录应包含在列表里")
	assert_true(names.find("zzz_user_only_test") < names.find(builtin_only), "用户目录应排在仅内置目录前面")


func test_扫描直接读取内置_res_资源() -> void:
	assert_true(_builtin_meta.has("id"), "内置谱面应扫描出有效元数据")
	assert_eq(str(_builtin_meta.get("path", "")), _builtin_dir(), "内置谱面路径应为 res://")
	assert_begins_with(str(_builtin_meta.get("json_path", "")), "res://", "内置 JSON 路径应为 res://")
	assert_eq(int(_builtin_meta.get("_json_mtime", -1)), 0, "内置条目不依赖 PCK mTime")


func test_用户目录不完整时回落内置_写入时补齐并保留旧数据() -> void:
	var user_dir := _user_dir()
	DirAccess.make_dir_recursive_absolute(user_dir)
	var vocal_file := FileAccess.open(user_dir.path_join("vocal.ogg"), FileAccess.WRITE)
	assert_not_null(vocal_file)
	if vocal_file != null:
		vocal_file.store_string("fake-vocal")
		vocal_file.close()

	var meta := _fs._scan_chart_folder_metadata(_builtin_folder)
	assert_eq(str(meta.get("path", "")), _builtin_dir(), "不完整用户目录应回落内置")
	assert_true(DirAccess.dir_exists_absolute(user_dir), "回落内置时不应删除用户目录")

	var writable := _fs.ensure_writable_chart_folder(_builtin_folder)
	assert_eq(writable, user_dir, "copy-on-write 应复用已有用户目录")
	assert_true(FileAccess.file_exists(user_dir.path_join("info.json")), "应补齐 info.json")
	assert_true(FileAccess.file_exists(user_dir.path_join("song.mid")), "应补齐 song.mid")
	assert_true(FileAccess.file_exists(user_dir.path_join("vocal.ogg")), "已有用户文件必须保留")

	var meta_after := _fs._scan_chart_folder_metadata(_builtin_folder)
	assert_eq(str(meta_after.get("path", "")), user_dir, "补齐后用户目录优先")


func test_ensure_writable_chart_folder_复制内置文件() -> void:
	assert_false(DirAccess.dir_exists_absolute(_user_dir()), "前置条件：用户目录尚不存在")
	var writable := _fs.ensure_writable_chart_folder(_builtin_folder)
	assert_eq(writable, _user_dir(), "应返回用户 Charts 下的可写目录")
	assert_true(FileAccess.file_exists(_user_dir().path_join("info.json")))
	assert_true(FileAccess.file_exists(_user_dir().path_join("song.mid")))
	assert_true(FileAccess.file_exists(_builtin_dir().path_join("info.json")), "内置源文件不能被移动/删除")


func test_删除内置谱面被拒绝() -> void:
	var res_json := _builtin_dir().path_join("info.json")
	assert_false(_fs.delete_file(res_json), "delete_file 必须拒绝 res://")
	assert_true(FileAccess.file_exists(res_json))
	assert_false(_fs.delete_directory_recursive(FileSystemManager.DEFAULT_CHARTS_SRC), "delete_directory_recursive 必须拒绝 res://")

	_fs._index_chart_metadata(_builtin_folder, _builtin_meta.duplicate(true))
	var info := _fs._delete_single_chart_files(_builtin_folder)
	assert_true(info.is_empty(), "内置谱面删除应返回空结果")
	assert_true(_fs.charts_index.has(_builtin_folder), "内置谱面索引不能被假删")
	assert_true(FileAccess.file_exists(res_json), "内置文件必须保持可读")
	assert_false(DirAccess.dir_exists_absolute(_user_dir()), "拒绝删除不应创建用户目录")


func test_load_chart_from_json_res_不写盘() -> void:
	var res_json := _builtin_dir().path_join("info.json")
	var before := FileAccess.get_file_as_bytes(res_json)
	var parsed := _fs._load_chart_from_json(res_json, _builtin_folder.split("_")[0])
	assert_true(parsed.has("id"), "内存规范化结果应可用")
	var after := FileAccess.get_file_as_bytes(res_json)
	assert_eq(after, before, "内置 res JSON 不应被规范化写回")


func test_缓存校验内置条目不依赖_mtime() -> void:
	var meta := {"path": _builtin_dir()}
	var rw: Dictionary = {}
	_fs._validate_charts_chunk_worker([_builtin_folder], {_builtin_folder: meta}, rw)
	assert_eq((rw.get("changed_folders", []) as Array).size(), 0, "无用户覆盖的内置条目不判为变化")

	# 不完整的用户目录不算覆盖层，不应触发重扫
	DirAccess.make_dir_recursive_absolute(_user_dir())
	var f := FileAccess.open(_user_dir().path_join("vocal.ogg"), FileAccess.WRITE)
	if f != null:
		f.store_string("x")
		f.close()
	rw = {}
	_fs._validate_charts_chunk_worker([_builtin_folder], {_builtin_folder: meta}, rw)
	assert_eq((rw.get("changed_folders", []) as Array).size(), 0, "不完整用户目录不视为内置覆盖")

	# 完整的同名用户目录出现 → 判为变化，交给重扫切换到用户目录
	var writable := _fs.ensure_writable_chart_folder(_builtin_folder)
	assert_eq(writable, _user_dir())
	rw = {}
	_fs._validate_charts_chunk_worker([_builtin_folder], {_builtin_folder: meta}, rw)
	assert_true((rw.get("changed_folders", []) as Array).has(_builtin_folder), "用户覆盖目录出现应判为变化")


func test_在线刷新内置谱面走_copy_on_write() -> void:
	assert_true(ChartDB.OpenDb(ProjectSettings.globalize_path(DB_FILE), ""), "临时 DB 应打开成功")
	ChartDB.SaveChartsCache({_builtin_folder: _builtin_doc()})
	_fs._index_chart_metadata(_builtin_folder, _builtin_meta.duplicate(true))

	var items_before: Array = ChartDB.GetSortedMidiListItems("ALL", 0, 0, "")
	assert_eq(items_before.size(), 1)
	assert_true(bool(items_before[0].get("is_builtin", false)), "内置谱面列表项应带 is_builtin=true")

	var res_json := _builtin_dir().path_join("info.json")
	var res_before := FileAccess.get_file_as_bytes(res_json)
	var result := _fs.update_chart_from_server(_builtin_folder, {
		"downloadCount": 777,
		"playCount": 888,
		"likeCount": 1,
		"dislikeCount": 2,
		"avgAccuracy": 0.9,
	})
	assert_true(bool(result.get("changed", false)), "统计变化应返回 changed=true")
	assert_eq(str(result.get("chart_dir", "")), _user_dir(), "刷新后 chart_dir 应为可写用户目录")

	var user_json := _user_dir().path_join("info.json")
	assert_true(FileAccess.file_exists(user_json), "应复制到用户目录并写入 info.json")
	var rf := FileAccess.open(user_json, FileAccess.READ)
	var parsed: Variant = JSON.parse_string(rf.get_as_text()) if rf != null else null
	if rf != null:
		rf.close()
	assert_true(parsed is Dictionary)
	if parsed is Dictionary:
		assert_eq(int((parsed as Dictionary).get("downloadCount", -1)), 777)
		assert_eq(int((parsed as Dictionary).get("trialCount", -1)), 888)
	assert_eq(FileAccess.get_file_as_bytes(res_json), res_before, "内置 res JSON 不可被改写")
	assert_eq(str(ChartDB.GetFolderPath(_builtin_folder)), _user_dir(), "DB 路径应更新为用户目录")
	assert_eq(str(_fs.charts_index[_builtin_folder].path), _user_dir(), "内存索引路径应更新")

	var items_after: Array = ChartDB.GetSortedMidiListItems("ALL", 0, 0, "")
	assert_false(bool(items_after[0].get("is_builtin", true)), "覆盖层用户目录不再是内置只读条目")


func test_封面刷新后写回_cover_path_并刷新查询结果() -> void:
	assert_true(ChartDB.OpenDb(ProjectSettings.globalize_path(DB_FILE), ""), "临时 DB 应打开成功")
	ChartDB.SaveChartsCache({_builtin_folder: _builtin_doc()})
	_fs._index_chart_metadata(_builtin_folder, _builtin_meta.duplicate(true))
	var new_hash := "ffffffffffffffffffffffffffffffff"
	# 模拟服务端元数据更新后 coverHash 变成中央目录不存在的新哈希
	ChartDB.UpdateChartInfo(_builtin_folder, {"coverHash": new_hash}, 0)
	_fs.invalidate_cover_path_memo()
	var midi_id := str(_builtin_meta.get("id", ""))
	var before := _fs.get_cover_path_by_ids(new_hash, midi_id)
	assert_eq(before, FileSystemManager.DEFAULT_COVER_PATH, "新封面尚未落盘时应回退默认封面")

	var cover_path := FileSystemManager.CHARTS_DIR.path_join("cover.jpg")
	DirAccess.make_dir_recursive_absolute(FileSystemManager.CHARTS_DIR)
	var f := FileAccess.open(cover_path, FileAccess.WRITE)
	assert_not_null(f, "应能写入测试封面")
	if f != null:
		f.store_string("fake-cover")
		f.close()
	assert_true(_fs.update_chart_cover_path(_builtin_folder, cover_path), "写回封面路径应成功")
	assert_eq(str((_fs.charts_index[_builtin_folder] as ChartMetadata).cover_path), cover_path, "内存索引应更新 cover_path")
	assert_eq(str(ChartDB.GetCoverPath(_builtin_folder)), cover_path, "DB 查询应返回新下载的封面路径")
	assert_eq(_fs.get_cover_path_by_ids(new_hash, midi_id), cover_path, "封面路径缓存已作废并返回新路径")
