extends "res://tests/helpers/base_test.gd"

## Core/ChartNormalizer.gd —— 旧格式谱面 JSON 的规范化（集成级）。
##
## 放 integration/ 而不是 unit/ 的原因：它验证的是「旧服务端 DTO → 当前数据结构」
## 这条跨版本兼容路径，输入是完整的 JSON 形状而不只是单个函数，
## 断言覆盖多个字段的联动结果。失败通常意味着线上老谱面会显示异常。
##
## 注意：ChartNormalizer 是纯静态工具（无场景树依赖），所以这里**不需要** autoload
## 初始化，可以直接调用——这正是 integration/ 也能在 headless CI 里稳定跑的前提。

## 入口是 normalize_chart_json（不是 normalize）。
func test_旧字段合并为统一字段() -> void:
	var data := {
		"song": {"name": "旧歌名"},
		"album": {"name": "旧专辑名"},
		"author": "旧作者",
	}
	var changed := ChartNormalizer.normalize_chart_json(data)
	assert_true(changed, "首次规范化必须返回 true（表示发生了改动）")

## 幂等契约：第二次调用已规范化的 JSON 必须返回 false。
## 这条很重要——调用方靠返回值决定要不要回写磁盘，恒 true 会导致每次启动都写文件。
func test_规范化幂等() -> void:
	var data := {"song": "歌", "album": "专", "author": "人"}
	assert_true(ChartNormalizer.normalize_chart_json(data), "首次应返回 true")
	assert_false(ChartNormalizer.normalize_chart_json(data), "第二次必须返回 false")

## song/album 被规范化成字典后，必须带 _id 与 name 两个关键键。
func test_字符串形式被重建成字典() -> void:
	var data := {"song": "某首歌", "album": "某张专辑"}
	ChartNormalizer.normalize_chart_json(data)
	assert_eq(typeof(data["song"]), TYPE_DICTIONARY, "song 应被重建成字典")
	assert_eq(typeof(data["album"]), TYPE_DICTIONARY, "album 应被重建成字典")
	assert_true(data["song"].has("_id"), "song 必须有 _id")
	assert_true(data["song"].has("name"), "song 必须有 name")
	assert_true(data["album"].has("_id"), "album 必须有 _id")
	assert_true(data["album"].has("name"), "album 必须有 name")

## 旧格式顶层 author 必须迁移进 song.author，且顶层不再保留。
func test_顶层_author_迁移进_song() -> void:
	var data := {"song": "歌", "album": "专", "author": "某位作者"}
	ChartNormalizer.normalize_chart_json(data)
	assert_false(data.has("author"), "顶层 author 应被移除")
	assert_eq(data["song"].get("author", ""), "某位作者", "作者应落在 song.author")

## author 三种历史形状都必须能抽出名字（String / Dictionary / Array）。
func test_作者字段三种形状都能抽出名字() -> void:
	var shapes := {
		"纯字符串": "作者A",
		"字典式": {"name": "作者B"},
		"数组式": [{"name": "作者C"}],
	}
	var expected := {
		"纯字符串": "作者A",
		"字典式": "作者B",
		"数组式": "作者C",
	}
	for key: String in shapes:
		var data := {"song": "歌", "album": "专", "author": shapes[key]}
		ChartNormalizer.normalize_chart_json(data)
		assert_eq(
			data["song"].get("author", ""),
			expected[key],
			"author 形状 %s 应抽出正确名字" % key
		)

## 顶层冗余字段（旧服务端遗留）必须被清掉。
func test_清除顶层冗余字段() -> void:
	var data := {
		"song": "歌",
		"album": "专",
		"sourceSongName": "源歌名",
		"sourceAlbumName": "源专辑",
		"sourceArtistName": "源作者",
		"authorId": "x",
		"songId": "y",
	}
	ChartNormalizer.normalize_chart_json(data)
	for field: String in ["sourceSongName", "sourceAlbumName", "sourceArtistName", "authorId", "songId"]:
		assert_false(data.has(field), "顶层字段 %s 应被移除" % field)

## 整数值的 float 要归一成 int（JSON 写出 1.0 会让 C#/GDScript 类型不一致）。
func test_track_浮点整数值归一为_int() -> void:
	var data := {"song": {"name": "歌", "track": 3.0}, "album": "专"}
	ChartNormalizer.normalize_chart_json(data)
	assert_eq(typeof(data["song"]["track"]), TYPE_INT, "track 应为 int")

## 空输入不应崩溃，且必然产生改动（缺失的 song/album 会被补齐）。
func test_空字典不崩溃并补齐结构() -> void:
	var data := {}
	var changed := ChartNormalizer.normalize_chart_json(data)
	assert_true(changed, "空字典会被补齐，应返回 true")
	assert_true(data.has("song"), "应补出 song")
	assert_true(data.has("album"), "应补出 album")

## 缺失 sourceSongName 时用 Unknown Song 兜底，不允许出现空名字。
func test_缺失歌名时兜底() -> void:
	var data := {"album": "专"}
	ChartNormalizer.normalize_chart_json(data)
	assert_eq(data["song"]["name"], "Unknown Song", "缺失歌名应兜底为 Unknown Song")
