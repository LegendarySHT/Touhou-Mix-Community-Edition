extends "res://tests/helpers/base_test.gd"

## CSharp/ChartDb/ChartDb.cs —— 中央封面记忆（_centralCoverMemo）的失效守卫。
##
## 事故（2026-12-07）：`PreferCentralCover` 曾把 **fallback**（谱面自带的
## user:// 曲包内 cover_path）也按 coverHash 记进 `_centralCoverMemo`，而这张表
## 全仓只有声明/读/写三处，**从不清空**。于是同一 coverHash 换了目录之后，
## GetCoverPath 在整个会话里一直返回**已删除的旧目录**的封面路径，
## 卡片恒显示默认封面，重启游戏才恢复。
##
## 修法：只记忆**中央命中**（res://Resources/Covers/{hash}.{ext}，内容寻址、
## 路径由 coverHash 唯一确定）；未命中直接返回 fallback、不记忆，下次重新判断。
##
## 这里的断言是**行为级**的（真开一个临时 LiteDB 再查），不是源码文本断言：
## 同一 coverHash 的两个谱面必须各自拿到自己的 fallback，这是修复的充要条件。

const DB_DIR := "user://test_chartdb_cover/"
const DB_FILE := "user://test_chartdb_cover/charts.ldb"

## 刻意选一个 res://Resources/Covers/ 里不存在的 coverHash：
## 让它走 fallback 分支，正是本 bug 的现场。
const MISSING_COVER_HASH := "ffffffffffffffffffffffffffffffff"


func before_each() -> void:
	DirAccess.make_dir_recursive_absolute(DB_DIR)


func after_each() -> void:
	# 关库再删文件：LiteDB 持有文件句柄时删不掉
	if ChartDB != null and ChartDB.IsOpen():
		ChartDB.CloseDb()
	for file_name in ["charts.ldb", "charts.ldb-log.ldb"]:
		var p := DB_DIR.path_join(file_name)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	if DirAccess.dir_exists_absolute(DB_DIR):
		DirAccess.remove_absolute(DB_DIR)


## 造一条最小可用谱面文档（SaveChartsCache 只认带 _is_full 标记的条目）
func _chart_doc(folder_name: String, cover_path: String) -> Dictionary:
	return {
		"_is_full": true,
		"folder_name": folder_name,
		"path": "user://Charts/" + folder_name,
		"json_path": "user://Charts/" + folder_name + "/info.json",
		"audio_path": "",
		"cover_path": cover_path,
		"is_complete": true,
		"midi_id": folder_name.split("_")[0],
		"file_hash": folder_name.split("_")[0],
		"hash": folder_name.split("_")[0],
		"coverHash": MISSING_COVER_HASH,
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
	}


func _open_db_with(charts: Dictionary) -> bool:
	if ChartDB.IsOpen():
		ChartDB.CloseDb()
	var opened: bool = ChartDB.OpenDb(ProjectSettings.globalize_path(DB_FILE), "")
	assert_true(opened, "必须能打开临时 LiteDB：%s" % DB_FILE)
	if not opened:
		return false
	ChartDB.SaveChartsCache(charts)
	return true


## 事故复现：同一 coverHash 的两个谱面（不同目录、不同 cover_path）必须各拿各的。
## 修复前第二个会返回第一个的 fallback（记忆命中），本用例直接失败。
func test_同一_coverHash_不同目录各自返回自己的_fallback() -> void:
	var ok := _open_db_with({
		"aaa_Song_Normal": _chart_doc("aaa_Song_Normal", "user://Charts/aaa_Song_Normal/cover.jpg"),
		"bbb_Song_Normal": _chart_doc("bbb_Song_Normal", "user://Charts/bbb_Song_Normal/cover.jpg"),
	})
	if not ok:
		return

	assert_eq(ChartDB.GetCoverPath("aaa_Song_Normal"),
		"user://Charts/aaa_Song_Normal/cover.jpg",
		"第一个谱面应返回自己的 fallback")
	assert_eq(ChartDB.GetCoverPath("bbb_Song_Normal"),
		"user://Charts/bbb_Song_Normal/cover.jpg",
		"同一 coverHash 的第二个谱面必须返回**自己的** fallback；"
			+ "返回 aaa 的路径就是本 bug 复现（fallback 被按 coverHash 记忆了）")


## 删除 → 重下落到新目录（真实事故路径）：GetCoverPath 必须跟着换。
func test_删除后重下换目录时封面路径跟着变() -> void:
	var ok := _open_db_with({
		"aaa_Song_Normal": _chart_doc("aaa_Song_Normal", "user://Charts/aaa_Song_Normal/cover.jpg"),
	})
	if not ok:
		return
	assert_eq(ChartDB.GetCoverPath("aaa"),
		"user://Charts/aaa_Song_Normal/cover.jpg", "前置条件：首次解析命中旧目录")

	# 玩家删除该谱面
	ChartDB.RemoveChart("aaa_Song_Normal")
	assert_false(ChartDB.ChartExists("aaa"), "前置条件：删除后谱面不应再存在")

	# 重下落到新目录（difficulty 段口径不同曾造成 `{hash}_Song_` vs `{hash}_Song_Normal`）
	ChartDB.SaveChartsCache({
		"aaa_Song_": _chart_doc("aaa_Song_", "user://Charts/aaa_Song_/cover.jpg"),
	})

	assert_eq(ChartDB.GetCoverPath("aaa"),
		"user://Charts/aaa_Song_/cover.jpg",
		"删除重下换目录后必须返回新目录的封面；返回旧目录路径就是本 bug 复现")


## 中央封面命中时仍然记忆（性能契约：滚动列表不该反复 stat res://）
func test_中央封面命中仍被记忆() -> void:
	# 取一个真实存在于 res://Resources/Covers/ 的 coverHash
	var real_hash := ""
	var dir := DirAccess.open("res://Resources/Covers")
	if dir != null:
		for f in dir.get_files():
			if f.ends_with(".import") or f.ends_with(".ctex"):
				continue
			var base := f.get_basename()
			if not base.is_empty():
				real_hash = base
				break
	if real_hash.is_empty():
		pending("res://Resources/Covers/ 里没有可用封面，跳过")
		return

	var doc := _chart_doc("ccc_Song_Normal", "user://Charts/ccc_Song_Normal/cover.jpg")
	doc["coverHash"] = real_hash
	if not _open_db_with({"ccc_Song_Normal": doc}):
		return

	var expected := "res://Resources/Covers/%s.%s" % [real_hash, "jpg"]
	var got: String = ChartDB.GetCoverPath("ccc_Song_Normal")
	assert_begins_with(got, "res://Resources/Covers/",
		"中央目录存在同名封面时必须优先返回中央路径（免解码、显存更小）")
	# 命中路径由 coverHash 唯一确定，记忆与否结果一致 —— 这里只锁「优先中央」语义
	assert_eq(got.get_basename(), expected.get_basename())
