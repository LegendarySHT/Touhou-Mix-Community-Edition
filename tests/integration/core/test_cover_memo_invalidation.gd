extends "res://tests/helpers/base_test.gd"

## FileSystemManager 的封面路径记忆（_cover_path_memo / _cover_exists_memo）失效守卫。
##
## 事故（2026-12-07，日志 temp/game_2026-12-06.log）：商店里删除一首谱面再重下，
## 封面在整个会话内恒为默认图，重启游戏才正常。根因是这两张记忆表存的是**绝对路径**，
## 而删除谱面（delete_chart → _delete_single_chart_files）与「同 hash 重新索引到新目录」
## （refresh_chart_folders）都不会作废它们：
##   - delete_chart 手工 erase 索引，不调 _remove_chart_index，两张表原封不动；
##   - refresh_chart_folders 对新目录调 _remove_chart_index，但该目录还不在 charts_index 里，
##     `if charts_index.has(...)` 为假 ⇒ 直接跳过，同样不清。
## 于是 get_cover_path_by_ids 一直短路返回已删除的旧目录路径，_cover_exists_memo 还认为
## 那个 cover.jpg 存在，default_cover_if_missing 便把它原样放行，CoverLoader 才报 not found。
##
## 放 integration/ 而不是 unit/：被测对象是 Manager 的索引状态机（charts_index + 反向索引 +
## 两张记忆表的联动），不是单个纯函数。这里只操作内存字典与 user:// 下的临时文件，
## **不碰真实曲库目录**（绝不调用 delete_chart —— 它会递归删 user://Charts/ 下的目录）。

const TMP_DIR := "user://test_cover_memo/"

var _fs: FileSystemManager


func before_each() -> void:
	# 刻意**不入树**：FileSystemManager._ready() 会把自己写进 static instance 并注册
	# singleton 组，测试节点随后被释放会留下指向已释放对象的静态引用，污染后续用例。
	# 被测的这些方法（索引维护 / 记忆失效）都不需要场景树。
	_fs = FileSystemManager.new()
	DirAccess.make_dir_recursive_absolute(TMP_DIR)


func after_each() -> void:
	# 清临时文件与目录（测试自己建的东西自己收）
	for file_name in ["a.jpg", "b.jpg"]:
		var p := TMP_DIR.path_join(file_name)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	if DirAccess.dir_exists_absolute(TMP_DIR):
		DirAccess.remove_absolute(TMP_DIR)
	if is_instance_valid(_fs):
		_fs.free()
	_fs = null


## 在 user:// 下造一个真实存在的封面文件（default_cover_if_missing 会 stat 它）
func _make_cover(cover_name: String) -> String:
	var p := TMP_DIR.path_join(cover_name)
	var f := FileAccess.open(p, FileAccess.WRITE)
	assert_not_null(f, "必须能创建临时封面文件：%s" % p)
	if f == null:
		return ""
	f.store_string("fake-jpeg-bytes")
	f.close()
	return p


## 把某谱面登记进内存索引（等价于扫描/增量刷新后的状态）
func _index(folder_name: String, chart_id: String, cover_path: String) -> void:
	_fs._index_chart_metadata(folder_name, {
		"id": chart_id,
		"folder_name": folder_name,
		"path": TMP_DIR,
		"json_path": "",
		"audio_path": "",
		"cover_path": cover_path,
		"is_complete": true,
		"midi_id": chart_id,
		"file_hash": chart_id,
		"hash": chart_id,
	})


## 记忆表是否已清空（两张必须一起清：只清路径会留下「旧路径存在」的假象）
func _assert_memos_cleared(text: String) -> void:
	assert_eq(_fs._cover_path_memo.size(), 0, "%s：_cover_path_memo 必须清空" % text)
	assert_eq(_fs._cover_exists_memo.size(), 0, "%s：_cover_exists_memo 必须清空" % text)


# ========== 记忆表本身的失效入口 ==========

func test_invalidate_清空两张记忆表() -> void:
	_fs._cover_path_memo["k"] = "user://old/cover.jpg"
	_fs._cover_exists_memo["user://old/cover.jpg"] = "user://old/cover.jpg"

	_fs.invalidate_cover_path_memo()

	_assert_memos_cleared("invalidate_cover_path_memo()")


func test_清反向索引时连带清封面记忆() -> void:
	# _clear_chart_reverse_index 是所有「重建 charts_index」路径的必经点：
	# 少清这里，全量重扫后封面记忆仍停在重扫前的旧目录上
	_fs._cover_path_memo["k"] = "user://old/cover.jpg"
	_fs._cover_exists_memo["user://old/cover.jpg"] = "user://old/cover.jpg"

	_fs._clear_chart_reverse_index()

	_assert_memos_cleared("_clear_chart_reverse_index()")


func test_从索引移除单个谱面时清封面记忆() -> void:
	_index("aaa_Song_Normal", "aaa", _make_cover("a.jpg"))
	_fs.get_cover_path_by_ids("aaa", "aaa")  # 触发记忆写入
	assert_gt(_fs._cover_path_memo.size(), 0, "前置条件：记忆表应已写入")

	_fs._remove_chart_index("aaa_Song_Normal")

	_assert_memos_cleared("_remove_chart_index()")


# ========== 事故现场：删除 → 重下换了目录名 ==========

## 这条就是日志里那段复现：删掉旧目录、重下落到新目录后，
## get_cover_path_by_ids 必须立刻返回**新目录**的封面，而不是会话内一直返回旧路径。
func test_删除后重新索引到新目录时封面路径跟着变() -> void:
	var cover_a := _make_cover("a.jpg")
	var cover_b := _make_cover("b.jpg")
	assert_ne(cover_a, cover_b, "前置条件：两张封面路径必须不同")

	# 1. 首次下载：目录 {hash}_Song_Normal，封面 a.jpg
	_index("aaa_Song_Normal", "aaa", cover_a)
	assert_eq(_fs.get_cover_path_by_ids("aaa", "aaa"), cover_a,
		"首次解析应返回 a.jpg")

	# 2. 玩家删除该谱面（remove_from_charts_index 与 _delete_single_chart_files 同款收尾）
	_fs.remove_from_charts_index("aaa")
	_assert_memos_cleared("删除谱面后")

	# 3. 重下落到另一个目录（difficulty 段缺失时曾造成 `{hash}_Song_` vs `{hash}_Song_Normal`）
	_index("aaa_Song_", "aaa", cover_b)

	assert_eq(_fs.get_cover_path_by_ids("aaa", "aaa"), cover_b,
		"删除重下换目录后必须返回新目录的封面；返回 a.jpg 就是本 bug 复现"
			+ "（旧路径已随目录删除，卡片会一直是默认封面直到重启）")


## 反向保护：同一目录重复登记（正常刷新）不该白白清掉记忆，否则滚动列表会反复查库
func test_同目录重复登记不作废记忆() -> void:
	var cover_a := _make_cover("a.jpg")
	_index("aaa_Song_Normal", "aaa", cover_a)
	_fs.get_cover_path_by_ids("aaa", "aaa")
	var before := _fs._cover_path_memo.size()
	assert_gt(before, 0, "前置条件：记忆表应已写入")

	_fs.register_chart_hash("aaa", "aaa_Song_Normal")

	assert_eq(_fs._cover_path_memo.size(), before,
		"同一 hash 映射到同一目录时不应作废记忆（下载收尾会重复登记）")


func test_换目录登记时作废记忆() -> void:
	_index("aaa_Song_Normal", "aaa", _make_cover("a.jpg"))
	_fs.get_cover_path_by_ids("aaa", "aaa")
	assert_gt(_fs._cover_path_memo.size(), 0, "前置条件：记忆表应已写入")

	_fs.register_chart_hash("aaa", "aaa_Song_")

	_assert_memos_cleared("register_chart_hash 换了目录")


# ========== 接线守卫：靠源码顺序锁死，行为测试碰不到真实曲库 ==========

func _source() -> String:
	var path := "res://Core/FileSystemManager.gd"
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须能读取 %s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


func _func_body(src: String, func_name: String) -> String:
	var head := "func %s(" % func_name
	var start := src.find(head)
	if start < 0:
		return ""
	var next := src.find("\nfunc ", start + head.length())
	if next < 0:
		next = src.length()
	return src.substr(start, next - start)


## refresh_chart_folders 必须**在扫描前无条件**作废记忆：
## 新目录还不在 charts_index 里，靠 _remove_chart_index 的命中判断永远清不掉。
func test_增量刷新在扫描前就作废封面记忆() -> void:
	var body := _func_body(_source(), "refresh_chart_folders")
	assert_false(body.is_empty(), "必须存在 refresh_chart_folders")
	var invalidate_at := body.find("invalidate_cover_path_memo()")
	assert_gt(invalidate_at, -1,
		"refresh_chart_folders 必须调用 invalidate_cover_path_memo()，"
			+ "否则删除重下（同一 hash 换目录）后封面一直解析到已删除的旧目录")
	var scan_at := body.find("_start_charts_scan_tasks(")
	assert_gt(scan_at, -1, "refresh_chart_folders 应通过 _start_charts_scan_tasks 扫描")
	assert_lt(invalidate_at, scan_at,
		"作废必须在扫描**之前**：扫描后目录已进索引，再清就赶不上本轮的封面解析")


## delete_chart 走的 _delete_single_chart_files 是事故真正的那条路
## （它手工 erase 索引，从不调 _remove_chart_index）
func test_单条删除文件后清封面记忆() -> void:
	var body := _func_body(_source(), "_delete_single_chart_files")
	assert_false(body.is_empty(), "必须存在 _delete_single_chart_files")
	assert_true(body.contains("invalidate_cover_path_memo()"),
		"_delete_single_chart_files 必须清封面记忆：delete_chart / delete_charts_batch "
			+ "都走它，且都不经过 _remove_chart_index（这正是 2026-12-07 事故的洞）")
