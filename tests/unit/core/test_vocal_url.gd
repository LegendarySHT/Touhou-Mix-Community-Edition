extends "res://tests/helpers/base_test.gd"

## Core/VocalUrl.gd —— 人声 URL 的唯一构造入口。
##
## 与 CoverUrl 同构，但多一条硬约束：路径**必须带真实扩展名**。
## 旧的无扩展名 `/media/charts/{hash}.vocal` 不在 Cloudflare 的缓存白名单里，
## 实测恒 `cf-cache-status: DYNAMIC`，每次 3MB 人声都跨太平洋回源
## （这是七天 Percent Cached 只有 13.61% 的主因，见 Core/VocalUrl.gd 注释）。

const ADDRESSED := "/media/vocals/aa85f2a7edd016ca94515a04e6c87e75-1787552340000.ogg"

func test_from_vocal_url_拼出绝对地址() -> void:
	assert_eq(VocalUrl.from_vocal_url(SERVER_URL, ADDRESSED), SERVER_URL + ADDRESSED)

func test_from_vocal_url_server_尾斜杠不产生双斜杠() -> void:
	assert_eq(VocalUrl.from_vocal_url(SERVER_URL + "/", ADDRESSED), SERVER_URL + ADDRESSED)

func test_from_vocal_url_无前导斜杠也补分隔符() -> void:
	assert_eq(
		VocalUrl.from_vocal_url(SERVER_URL, "media/vocals/x-1.ogg"),
		SERVER_URL + "/media/vocals/x-1.ogg"
	)

func test_from_vocal_url_空参数返回空串() -> void:
	assert_eq(VocalUrl.from_vocal_url("", ADDRESSED), "", "server 为空")
	assert_eq(VocalUrl.from_vocal_url(SERVER_URL, ""), "", "相对路径为空")

## 旧端点不带扩展名——这正是它无法被 CF 缓存的原因，测试把这一点钉住。
func test_build_legacy_是无扩展名的旧端点() -> void:
	var got := VocalUrl.build_legacy(SERVER_URL, HASH_A)
	assert_eq(got, SERVER_URL + "/media/charts/" + HASH_A + ".vocal")
	assert_ends_with(got, ".vocal", "旧端点必须以 .vocal 结尾（无真实扩展名）")

func test_build_legacy_空参数返回空串() -> void:
	assert_eq(VocalUrl.build_legacy("", HASH_A), "", "server 为空")
	assert_eq(VocalUrl.build_legacy(SERVER_URL, ""), "", "hash 为空")

func test_from_chart_优先用_vocalUrl() -> void:
	assert_eq(
		VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": ADDRESSED}),
		SERVER_URL + ADDRESSED
	)

## 老服务端没有 vocalUrl 时必须能回退，否则老谱面人声全哑。
func test_from_chart_缺_vocalUrl_时回退旧端点() -> void:
	var expected := VocalUrl.build_legacy(SERVER_URL, HASH_A)
	assert_eq(VocalUrl.from_chart(SERVER_URL, HASH_A, {}), expected, "空 DTO")
	assert_eq(VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": ""}), expected, "空串")
	assert_eq(VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": null}), expected, "null")

## 内容寻址契约：版本段（毫秒戳）变化 ⇒ URL 变化 ⇒ 可放心 immutable 长缓存。
func test_版本段变化则_URL_必变() -> void:
	var v1 := "/media/vocals/" + HASH_A + "-1787552340000.ogg"
	var v2 := "/media/vocals/" + HASH_A + "-1787552349999.ogg"
	assert_ne(
		VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": v1}),
		VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": v2})
	)

## 真实扩展名是 CF 能缓存的前提，服务端四种合法扩展名都必须原样保留。
func test_保留真实扩展名() -> void:
	for ext: String in ["ogg", "wav", "mp3", "flac"]:
		var rel: String = "/media/vocals/" + HASH_A + "-1787552340000." + ext
		assert_ends_with(
			VocalUrl.from_chart(SERVER_URL, HASH_A, {"vocalUrl": rel}),
			"." + ext,
			"扩展名 %s 必须保留" % ext
		)
