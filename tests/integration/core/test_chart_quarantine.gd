extends "res://tests/helpers/base_test.gd"

## 无效/重复用户谱面隔离机制：解析失败或缺少必备文件的目录移入 QuarantineCharts/invalid/，
## 重复谱面只保留优先级最高的一条，其余移入 QuarantineCharts/duplicate/（与 Charts 平级）。

const TEST_ROOT := "user://test_chart_quarantine/"

var _fs: FileSystemManager
var _prev_root: String = ""


func before_each() -> void:
	_prev_root = PathHelper.get_storage_root()
	_remove_dir_recursive(TEST_ROOT)
	PathHelper.set_storage_root(TEST_ROOT)
	DirAccess.make_dir_recursive_absolute(FileSystemManager.CHARTS_DIR)
	_fs = FileSystemManager.new()


func after_each() -> void:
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


func _make_chart(folder: String, hash_value: String, with_vocal: bool = false) -> String:
	var dir := FileSystemManager.CHARTS_DIR.path_join(folder)
	DirAccess.make_dir_recursive_absolute(dir)
	var doc := {
		"hash": hash_value,
		"file_hash": hash_value,
		"name": folder,
		"desc": "",
		"song": {"_id": "song-1", "name": "Song", "author": "Author"},
		"album": {"_id": "album-1", "name": "Album"},
	}
	var json_file := FileAccess.open(dir.path_join("info.json"), FileAccess.WRITE)
	assert_not_null(json_file, "应能写入 info.json")
	if json_file != null:
		json_file.store_string(JSON.stringify(doc))
		json_file.close()
	var mid_file := FileAccess.open(dir.path_join("song.mid"), FileAccess.WRITE)
	assert_not_null(mid_file, "应能写入 song.mid")
	if mid_file != null:
		mid_file.store_string("MThd")
		mid_file.close()
	if with_vocal:
		var vocal := FileAccess.open(dir.path_join("vocal.ogg"), FileAccess.WRITE)
		assert_not_null(vocal, "应能写入 vocal.ogg")
		if vocal != null:
			vocal.store_string("fake-ogg")
			vocal.close()
	return dir


func _quarantine_dir(reason: String) -> String:
	return PathHelper.get_quarantine_charts_dir().path_join(reason)


func _scan(folder: String) -> Dictionary:
	var metas: Dictionary = {}
	var meta := _fs._scan_chart_folder_metadata(folder, metas)
	if not metas.is_empty():
		return {"meta": meta, "invalid": metas}
	return {"meta": meta, "invalid": {}}


func test_隔离目录与_Charts_平级且不参与列表扫描() -> void:
	var qroot := PathHelper.get_quarantine_charts_dir()
	assert_false(qroot.begins_with(FileSystemManager.CHARTS_DIR), "隔离目录不应位于 Charts 内部")
	assert_eq(qroot, PathHelper.get_storage_root() + "QuarantineCharts/", "隔离目录应与 Charts 同处存储根，名为 QuarantineCharts")
	DirAccess.make_dir_recursive_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_INVALID).path_join("bad_chart"))
	var names: Array = _fs._list_chart_folder_names()
	assert_false(names.has("bad_chart"), "隔离目录内的谱面不能被扫描")
	assert_true(PathHelper.get_quarantine_charts_dir().ends_with("QuarantineCharts/"), "隔离目录名为 QuarantineCharts")


func test_非法或缺失文件的目录被隔离() -> void:
	# 1) 缺少 song.mid
	DirAccess.make_dir_recursive_absolute(FileSystemManager.CHARTS_DIR.path_join("no_mid_hash"))
	var jf := FileAccess.open(FileSystemManager.CHARTS_DIR.path_join("no_mid_hash").path_join("info.json"), FileAccess.WRITE)
	if jf != null:
		jf.store_string(JSON.stringify({"hash": "no_mid_hash", "name": "NoMid"}))
		jf.close()
	# 2) info.json 无法解析
	var bad_json_dir := FileSystemManager.CHARTS_DIR.path_join("bad_json_hash")
	DirAccess.make_dir_recursive_absolute(bad_json_dir)
	var bf := FileAccess.open(bad_json_dir.path_join("info.json"), FileAccess.WRITE)
	if bf != null:
		bf.store_string("{not json")
		bf.close()
	var mf := FileAccess.open(bad_json_dir.path_join("song.mid"), FileAccess.WRITE)
	if mf != null:
		mf.store_string("MThd")
		mf.close()

	var invalid_map: Dictionary = {}
	var chart_tasks_rw: Dictionary = {}
	_fs._scan_charts_chunk_worker(["no_mid_hash", "bad_json_hash"], chart_tasks_rw)
	invalid_map = chart_tasks_rw.get("invalid_user_folders", {})
	assert_true(invalid_map.has("no_mid_hash"), "缺 song.mid 的目录应登记为无效")
	assert_true(invalid_map.has("bad_json_hash"), "解析失败 JSON 的目录应登记为无效")
	assert_true((chart_tasks_rw.get("charts", {}) as Dictionary).is_empty(), "无效目录不进入扫描结果")

	var charts_data: Dictionary = {}
	var result: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_data, invalid_map)
	var removed: Array = result.get("removed", [])
	assert_false(DirAccess.dir_exists_absolute(FileSystemManager.CHARTS_DIR.path_join("no_mid_hash")), "缺文件目录应被移出 Charts")
	assert_false(DirAccess.dir_exists_absolute(bad_json_dir), "解析失败目录应被移出 Charts")
	assert_true(DirAccess.dir_exists_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_INVALID).path_join("no_mid_hash")), "应移入 invalid 隔离目录")
	assert_true(DirAccess.dir_exists_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_INVALID).path_join("bad_json_hash")), "应移入 invalid 隔离目录")
	assert_true(removed.is_empty(), "未进入索引的无效目录不产生索引移除项")


func test_重复谱面保留带人声的目录其余隔离() -> void:
	var hash_value := "abcdef0123456789abcdef0123456789"
	var plain_dir := _make_chart("%s_plain" % hash_value, hash_value, false)
	var vocal_dir := _make_chart("%s_vocal" % hash_value, hash_value, true)
	var charts_data: Dictionary = {}
	charts_data[str(plain_dir.get_file())] = _fs._scan_chart_folder_metadata(str(plain_dir.get_file()))
	charts_data[str(vocal_dir.get_file())] = _fs._scan_chart_folder_metadata(str(vocal_dir.get_file()))
	assert_eq(charts_data.size(), 2)

	var result: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_data, {})
	var removed: Array = result.get("removed", [])
	assert_true(charts_data.has(str(vocal_dir.get_file())), "带人声的目录应保留")
	assert_false(charts_data.has(str(plain_dir.get_file())), "纯重复目录应从活动数据移除")
	assert_false(DirAccess.dir_exists_absolute(plain_dir), "被隔离目录应离开 Charts 根")
	assert_true(DirAccess.dir_exists_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_DUPLICATE).path_join(str(plain_dir.get_file()))), "重复目录应整体移入 duplicate 隔离目录")
	assert_true(FileAccess.file_exists(vocal_dir.path_join("vocal.ogg")), "保留目录的人声文件不受影响")
	assert_eq(removed.size(), 1, "应返回被移除的重复目录名")


func test_重复隔离目标重名时追加后缀不覆盖() -> void:
	var hash_value := "1234567890abcdef1234567890abcdef"
	var folder := "%s_dup" % hash_value
	var first := _quarantine_dir(FileSystemManager.QUARANTINE_REASON_DUPLICATE).path_join(folder)
	DirAccess.make_dir_recursive_absolute(first)
	var keep_f := FileAccess.open(first.path_join("existing.txt"), FileAccess.WRITE)
	if keep_f != null:
		keep_f.store_string("old")
		keep_f.close()
	var src := _make_chart(folder, hash_value)
	var dest := _fs.quarantine_chart_folder(folder, FileSystemManager.QUARANTINE_REASON_DUPLICATE, "test")
	assert_false(dest.is_empty(), "重名时应生成新的隔离目录")
	assert_ne(dest, first, "不能覆盖已有隔离目录")
	assert_true(FileAccess.file_exists(first.path_join("existing.txt")), "已有隔离内容必须保留")
	assert_false(DirAccess.dir_exists_absolute(src), "源目录应已移走")


func test_无效的用户覆盖目录回落到内置并隔离() -> void:
	var builtin_folder := ""
	var dir := DirAccess.open(FileSystemManager.DEFAULT_CHARTS_SRC)
	if dir != null:
		dir.list_dir_begin()
		var fn := dir.get_next()
		while fn != "":
			if dir.current_is_dir() and not fn.begins_with("."):
				var p := FileSystemManager.DEFAULT_CHARTS_SRC.path_join(fn)
				if FileAccess.file_exists(p.path_join("info.json")) and FileAccess.file_exists(p.path_join("song.mid")):
					builtin_folder = fn
					break
			fn = dir.get_next()
		dir.list_dir_end()
	assert_false(builtin_folder.is_empty(), "需要至少一个内置谱面样本")

	var user_dir := FileSystemManager.CHARTS_DIR.path_join(builtin_folder)
	DirAccess.make_dir_recursive_absolute(user_dir)
	var bad := FileAccess.open(user_dir.path_join("info.json"), FileAccess.WRITE)
	if bad != null:
		bad.store_string("{broken")
		bad.close()
	var invalid_map: Dictionary = {}
	var meta := _fs._scan_chart_folder_metadata(builtin_folder, invalid_map)
	assert_true(str(meta.get("path", "")).begins_with("res://"), "损坏的用户覆盖目录应回落到内置 res 目录")
	assert_true(invalid_map.has(builtin_folder), "损坏的用户覆盖目录应被登记为无效")

	var charts_data: Dictionary = {builtin_folder: meta}
	var result: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_data, invalid_map)
	var removed: Array = result.get("removed", [])
	assert_true(charts_data.has(builtin_folder), "回落后的内置条目应保留在索引数据中")
	assert_false(DirAccess.dir_exists_absolute(user_dir), "损坏的用户覆盖目录应移入隔离区")
	assert_true(DirAccess.dir_exists_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_INVALID).path_join(builtin_folder)), "应移入 invalid 隔离目录")
	assert_true(removed.is_empty(), "内置条目未被移除")


func test_非对象根_JSON_判定为解析失败() -> void:
	var dir_path := FileSystemManager.CHARTS_DIR.path_join("array_json")
	DirAccess.make_dir_recursive_absolute(dir_path)
	var json_path := dir_path.path_join("info.json")
	var f := FileAccess.open(json_path, FileAccess.WRITE)
	if f != null:
		f.store_string("[1, 2, 3]")
		f.close()
	var warnings: Array = []
	var parsed := _fs._load_chart_from_json(json_path, "array_json", warnings)
	assert_true(parsed.is_empty(), "数组根 JSON 不应被当作有效谱面")
	assert_false(warnings.is_empty(), "应记录解析失败警告")


func _find_included_builtin_folder() -> String:
	var dir := DirAccess.open(FileSystemManager.DEFAULT_CHARTS_SRC)
	if dir == null:
		return ""
	dir.list_dir_begin()
	var fn := dir.get_next()
	while fn != "":
		if dir.current_is_dir() and not fn.begins_with("."):
			var p := FileSystemManager.DEFAULT_CHARTS_SRC.path_join(fn)
			if FileAccess.file_exists(p.path_join("info.json")) and FileAccess.file_exists(p.path_join("song.mid")):
				var rf := FileAccess.open(p.path_join("info.json"), FileAccess.READ)
				var content := rf.get_as_text() if rf != null else ""
				if rf != null:
					rf.close()
				var parsed: Variant = JSON.parse_string(content)
				if parsed is Dictionary and str((parsed as Dictionary).get("status", "")) == "INCLUDED":
					dir.list_dir_end()
					return fn
		fn = dir.get_next()
	dir.list_dir_end()
	return ""


func _make_builtin_copy(folder: String, with_vocal: bool = false, mutate_mid: bool = false) -> String:
	var src := FileSystemManager.DEFAULT_CHARTS_SRC.path_join(folder)
	var dst := FileSystemManager.CHARTS_DIR.path_join(folder)
	DirAccess.make_dir_recursive_absolute(dst)
	for file_name in ["info.json", "song.mid"]:
		var data := FileAccess.get_file_as_bytes(src.path_join(file_name))
		if file_name == "song.mid" and mutate_mid:
			data.append(0)
		var f := FileAccess.open(dst.path_join(file_name), FileAccess.WRITE)
		assert_not_null(f, "应能写入内置副本文件：%s" % file_name)
		if f != null:
			f.store_buffer(data)
			f.close()
	var cover := FileAccess.open(dst.path_join("cover.jpg"), FileAccess.WRITE)
	if cover != null:
		cover.store_string("fake-cover")
		cover.close()
	if with_vocal:
		var v := FileAccess.open(dst.path_join("vocal.ogg"), FileAccess.WRITE)
		if v != null:
			v.store_string("fake-ogg")
			v.close()
	return dst


func test_同名内置纯副本隔离并改回读取内置() -> void:
	var folder := _find_included_builtin_folder()
	assert_false(folder.is_empty(), "需要至少一个状态为 INCLUDED 的内置谱面")
	var user_dir := _make_builtin_copy(folder)
	var user_meta := _fs._scan_chart_folder_metadata(folder)
	assert_eq(str(user_meta.get("path", "")), user_dir, "扫描应先命中同名用户副本")
	var charts_data: Dictionary = {folder: user_meta}
	var result: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_data, {})
	assert_true((result.get("replaced", []) as Array).has(folder), "纯内置副本应替换为内置元数据")
	assert_true((result.get("removed", []) as Array).is_empty(), "替换后条目仍保留，不算移除")
	assert_true(charts_data.has(folder), "内置条目必须保留")
	assert_true(str((charts_data[folder] as Dictionary).get("path", "")).begins_with("res://"), "替换后的 path 应指向内置 res://")
	assert_false(DirAccess.dir_exists_absolute(user_dir), "纯副本应从 Charts 移走")
	assert_true(DirAccess.dir_exists_absolute(_quarantine_dir(FileSystemManager.QUARANTINE_REASON_DUPLICATE).path_join(folder)), "纯副本应移入 duplicate 隔离目录")


func test_同名用户覆盖带人声或改动_MIDI_时保留() -> void:
	var folder := _find_included_builtin_folder()
	assert_false(folder.is_empty(), "需要至少一个状态为 INCLUDED 的内置谱面")

	# 带人声 → 保留用户覆盖层
	var vocal_dir := _make_builtin_copy(folder, true, false)
	var vocal_meta := _fs._scan_chart_folder_metadata(folder)
	var charts_vocal: Dictionary = {folder: vocal_meta}
	var result_vocal: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_vocal, {})
	assert_true((result_vocal.get("replaced", []) as Array).is_empty(), "带人声的用户副本不能当作冗余内置副本")
	assert_true(DirAccess.dir_exists_absolute(vocal_dir), "带人声的用户副本应保留")
	assert_eq(str((charts_vocal[folder] as Dictionary).get("path", "")), vocal_dir, "仍使用用户覆盖层")
	_remove_dir_recursive(vocal_dir)

	# MIDI 内容不同 → 保留用户覆盖层
	var mutated_dir := _make_builtin_copy(folder, false, true)
	var mutated_meta := _fs._scan_chart_folder_metadata(folder)
	var charts_mutated: Dictionary = {folder: mutated_meta}
	var result_mutated: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_mutated, {})
	assert_true((result_mutated.get("replaced", []) as Array).is_empty(), "改过 MIDI 的用户副本不能当作冗余内置副本")
	assert_true(DirAccess.dir_exists_absolute(mutated_dir), "改过 MIDI 的用户副本应保留")
	_remove_dir_recursive(mutated_dir)

	# info.json 被在线刷新/用户修改 → 保留用户覆盖层
	var edited_dir := _make_builtin_copy(folder, false, false)
	var info_path := edited_dir.path_join("info.json")
	var rf := FileAccess.open(info_path, FileAccess.READ)
	var parsed: Variant = JSON.parse_string(rf.get_as_text()) if rf != null else null
	if rf != null:
		rf.close()
	assert_true(parsed is Dictionary)
	if parsed is Dictionary:
		(parsed as Dictionary)["desc"] = "server refreshed description"
		var wf := FileAccess.open(info_path, FileAccess.WRITE)
		if wf != null:
			wf.store_string(JSON.stringify(parsed))
			wf.close()
	var edited_meta := _fs._scan_chart_folder_metadata(folder)
	var charts_edited: Dictionary = {folder: edited_meta}
	var result_edited: Dictionary = _fs._quarantine_invalid_and_duplicates(charts_edited, {})
	assert_true((result_edited.get("replaced", []) as Array).is_empty(), "info.json 已更新时不能当作冗余内置副本")
	assert_true(DirAccess.dir_exists_absolute(edited_dir), "更新过元数据的用户副本应保留")
	assert_eq(str((charts_edited[folder] as Dictionary).get("path", "")), edited_dir)
