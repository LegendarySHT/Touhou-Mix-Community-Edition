extends GutTest

## 测试公共基类：放跨测试复用的常量与小工具。
##
## 这个文件**不**以 test_ 开头，GUT 不会把它当测试收集；用
##   extends "res://tests/helpers/base_test.gd"
## 继承即可（项目里没给它 class_name，避免污染全局类缓存）。
##
## 只放「无副作用、无状态」的东西。需要假实现请另建 helpers/fake_*.gd。

## 服务端地址样本：与线上一致，测试里拼 URL 时统一用它，避免各文件各写一个。
const SERVER_URL := "https://thmixce.org"

## 与线上同形的 32 位内容 hash 样本。
const HASH_A := "aa85f2a7edd016ca94515a04e6c87e75"
const HASH_B := "11111111111111111111111111111111"

## 断言字符串「以…开头」，失败消息比裸 assert_true 更好读。
func assert_begins_with(got: String, prefix: String, text: String = "") -> void:
	var msg := text if not text.is_empty() else "期望以 [%s] 开头，实际 [%s]" % [prefix, got]
	assert_true(got.begins_with(prefix), msg)

## 断言字符串「以…结尾」。
func assert_ends_with(got: String, suffix: String, text: String = "") -> void:
	var msg := text if not text.is_empty() else "期望以 [%s] 结尾，实际 [%s]" % [suffix, got]
	assert_true(got.ends_with(suffix), msg)

## 断言浮点近似相等（默认 0.0001），失败消息带上期望与实际。
func assert_near(got: float, expected: float, text: String = "", tolerance: float = 0.0001) -> void:
	var msg := text if not text.is_empty() else "期望 ≈ %f，实际 %f" % [expected, got]
	assert_almost_eq(got, expected, tolerance, msg)
