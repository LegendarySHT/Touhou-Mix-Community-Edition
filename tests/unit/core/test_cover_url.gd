extends "res://tests/helpers/base_test.gd"

## Core/CoverUrl.gd —— 封面 URL 的唯一构造入口。
##
## 为什么值得测：这张表里的每条规则都对应一次线上事故或一次刻意兼容。
## 手拼封面地址的地方不会报错，只会在某个页面悄悄退回旧 URL（见 Core/CoverUrl.gd 顶部注释）。

func test_from_cover_url_拼出绝对地址() -> void:
	assert_eq(
		CoverUrl.from_cover_url(SERVER_URL, "/media/covers/5fd01a8f459718d95fd01a8f459718d9.jpg"),
		SERVER_URL + "/media/covers/5fd01a8f459718d95fd01a8f459718d9.jpg"
	)

func test_from_cover_url_server_尾斜杠不产生双斜杠() -> void:
	assert_eq(
		CoverUrl.from_cover_url(SERVER_URL + "/", "/media/covers/a.jpg"),
		SERVER_URL + "/media/covers/a.jpg"
	)

func test_from_cover_url_相对路径无前导斜杠也补上分隔符() -> void:
	assert_eq(
		CoverUrl.from_cover_url(SERVER_URL, "media/covers/a.jpg"),
		SERVER_URL + "/media/covers/a.jpg"
	)

func test_from_cover_url_空参数返回空串() -> void:
	assert_eq(CoverUrl.from_cover_url("", "/media/covers/a.jpg"), "", "server 为空")
	assert_eq(CoverUrl.from_cover_url(SERVER_URL, ""), "", "相对路径为空")

func test_build_是裸旧端点() -> void:
	assert_eq(CoverUrl.build(SERVER_URL, HASH_A), SERVER_URL + "/api/charts/" + HASH_A + "/cover")

func test_build_空参数返回空串() -> void:
	assert_eq(CoverUrl.build("", HASH_A), "", "server 为空")
	assert_eq(CoverUrl.build(SERVER_URL, ""), "", "hash 为空")

## 这条是内容寻址的核心契约：DTO 带 coverUrl 时必须优先，且不再拼 ?v=。
func test_from_chart_优先用_coverUrl() -> void:
	var rel := "/media/covers/5fd01a8f459718d95fd01a8f459718d9.jpg"
	assert_eq(
		CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": rel}),
		SERVER_URL + rel
	)

## 旧服务端 / 尚未回填的行没有 coverUrl，必须退回裸旧端点，否则封面全空。
func test_from_chart_缺_coverUrl_时回退旧端点() -> void:
	var expected := CoverUrl.build(SERVER_URL, HASH_A)
	assert_eq(CoverUrl.from_chart(SERVER_URL, HASH_A, {}), expected, "空 DTO")
	assert_eq(CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": ""}), expected, "空串")
	assert_eq(CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": null}), expected, "null")
	assert_eq(CoverUrl.from_chart(SERVER_URL, HASH_A, {"hasCover": true}), expected, "只有 hasCover")

## 已删除的 coverVersion 字段即使还在 DTO 里也必须被忽略（2026-11-09 移除该字段）。
func test_from_chart_忽略已废弃的_coverVersion() -> void:
	assert_eq(
		CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverVersion": "1731000000000"}),
		CoverUrl.build(SERVER_URL, HASH_A)
	)

## 内容寻址的意义：同图同 URL（跨谱面复用）、换图必换 URL（缓存天然失效）。
func test_同封面跨谱面得到同一_URL() -> void:
	var rel := "/media/covers/5fd01a8f459718d95fd01a8f459718d9.jpg"
	assert_eq(
		CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": rel}),
		CoverUrl.from_chart(SERVER_URL, HASH_B, {"coverUrl": rel})
	)

func test_换封面内容则_URL_必变() -> void:
	var jpg := "/media/covers/5fd01a8f459718d95fd01a8f459718d9.jpg"
	var png := "/media/covers/5fd01a8f459718d95fd01a8f459718d9.png"
	assert_ne(
		CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": jpg}),
		CoverUrl.from_chart(SERVER_URL, HASH_A, {"coverUrl": png})
	)
