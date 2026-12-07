extends "res://tests/helpers/base_test.gd"

## Core/ResourceManager.gd —— 下载目录名（`{hash}_{song}_{difficulty}`）的口径一致性。
##
## 为什么值得测：目录名本身只是人类可读标识（谱面识别靠 info.json 的 hash），
## 但**同一个谱面因入口不同落到两个目录**会制造「删除→重下换目录名」，
## 而那正是封面路径记忆失效漏洞（见 test_cover_memo_invalidation.gd）的触发器。
##
## 事故来源（2026-12-07）：服务端自迁移 20261028120713_RemoveChartDifficulty 起
## ChartResponse 已无 `difficulty` 字段，但客户端两条路径取值口径不同：
##   - hint 路径（商店并行下载）：`raw.get("difficulty", "")`  ⇒ 恒空串 ⇒ `{hash}_{song}_`
##   - 元数据路径（串行 / 草稿）：`get("difficulty", "Normal")`  ⇒ `{hash}_{song}_Normal`
## 日志里 `hint/metadata folder mismatch` 警告就是它。现在两条路径统一走
## `_folder_difficulty()`，空串与缺失一律回落 FOLDER_DIFFICULTY_FALLBACK。

var _rm: ResourceManager


func before_each() -> void:
	# 刻意**不入树**：_ready() 会调 _refresh_local_states()（依赖 ServiceHub.fs）。
	# 被测的 _folder_name_for / _folder_difficulty 都是纯函数，不需要场景树。
	_rm = ResourceManager.new()


func after_each() -> void:
	if is_instance_valid(_rm):
		_rm.free()
	_rm = null


# ========== difficulty 段的取值口径 ==========

func test_缺_difficulty_键回落_Normal() -> void:
	assert_eq(_rm._folder_difficulty({}), ResourceManager.FOLDER_DIFFICULTY_FALLBACK,
		"元数据里没有 difficulty 键时必须回落 Normal")


func test_空串_difficulty_回落_Normal() -> void:
	# 这条就是 hint 路径的实际形状：StoreView 用 get("difficulty", "") 填的恒是空串
	assert_eq(_rm._folder_difficulty({"difficulty": ""}), ResourceManager.FOLDER_DIFFICULTY_FALLBACK,
		"difficulty 为空串时必须回落 Normal，否则目录名以结尾下划线收场")


func test_显式_difficulty_原样保留() -> void:
	assert_eq(_rm._folder_difficulty({"difficulty": "Lunatic"}), "Lunatic")


func test_difficulty_里的非法路径字符被替换() -> void:
	assert_eq(_rm._folder_difficulty({"difficulty": "a/b:c"}), "a_b_c",
		"difficulty 段同样要过 _sanitize_folder_name，否则会造出嵌套目录")


# ========== 两条入口必须得到同一个目录名（事故的直接判据） ==========

## 商店并行下载用 hint（difficulty 恒空串），串行/草稿用服务端元数据（无该字段）：
## 两者必须落到**同一个目录**，否则删除重下就会换目录名。
func test_hint_与元数据得到同一目录名() -> void:
	var safe_hash := HASH_A
	# hint 的真实形状：StoreView._get_download_hint() 的产物
	var hint := {
		"fileSize": 1024,
		"hasCover": true,
		"songName": "Main Theme",
		"difficulty": "",
	}
	# 服务端 ChartResponse 的真实形状：压根没有 difficulty 键
	var metadata := {
		"hash": HASH_A,
		"songName": "Main Theme",
		"title": "Main Theme",
	}

	var from_hint := _rm._folder_name_for(safe_hash, hint)
	var from_meta := _rm._folder_name_for(safe_hash, metadata)

	assert_eq(from_hint, from_meta,
		"商店下载（hint）与串行/草稿下载（元数据）必须建同一个目录名；"
			+ "不一致会让同一谱面留下两个目录，删除重下就换目录名")
	assert_eq(from_hint, "%s_Main Theme_Normal" % safe_hash,
		"目录名应为 {hash}_{song}_Normal，而不是以结尾下划线收场")


## 缺 songName 时仍有稳定兜底（两条路径都不该造出 `{hash}__Normal` 之外的空洞）
func test_缺_songName_回落_unknown() -> void:
	assert_eq(_rm._folder_name_for(HASH_A, {}), "%s_unknown_Normal" % HASH_A)


# ========== 接线守卫：StoreView 的 hint 不能再用空串兜底 ==========

func _source(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须能读取 %s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


## `_hint_is_valid` 仍要求 difficulty 键存在（hint 结构契约），
## 但**取值**必须允许空串由 _folder_difficulty 统一兜底——所以这里锁的是
## 「_folder_name_for 不再直接读 difficulty」。
func test_目录名不再直接读_difficulty() -> void:
	var src := _source("res://Core/ResourceManager.gd")
	var head := "func _folder_name_for("
	var start := src.find(head)
	assert_gt(start, -1, "必须存在 _folder_name_for")
	var next := src.find("\nfunc ", start + head.length())
	var body := src.substr(start, (next if next > 0 else src.length()) - start)
	assert_false(body.contains("chart_data.get(\"difficulty\""),
		"_folder_name_for 不得再直接取 difficulty：两条入口口径不同正是本 bug 的根因，"
			+ "必须统一走 _folder_difficulty()")
	assert_true(body.contains("_folder_difficulty("),
		"_folder_name_for 必须经 _folder_difficulty() 取 difficulty 段")
