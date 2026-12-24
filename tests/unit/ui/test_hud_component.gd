extends "res://tests/helpers/base_test.gd"

## UI/Views/PlayView/Hud/HudComponent.gd 的 `fmt_fixed` —— HUD 数值的定点小数格式化。
##
## 事故来源（2026-12-09）：准度 / PP 组件原先直接 `String.num(value, decimals)`，
## 而引擎的 `String::num` 会**删掉小数末尾的 0**
## （core/string/ustring.cpp 里 "Destroy trailing zeroes, except one after period"，
## 只保留小数点后一位）。于是「小数位 = 2」时：
##   100.0  → "100.0%"   （少了 1 位）
##   10.0   → "10.0pp"   （少了 1 位）
##   33.3333 → "33.33%"  （恰好正常）
## 同一个标签的小数位随数值大小变化，看起来像「整数和小数显示口径不一致」。
##
## 正确做法：`fmt_fixed` = `String.num` 之后再 `pad_decimals` 补齐被删的位。
## 这里同时锁行为与接线：组件不得再直接调 `String.num`。

const HUD_COMPONENT := "res://UI/Views/PlayView/Hud/HudComponent.gd"
const ACCURACY_COMPONENT := "res://UI/Views/PlayView/Hud/components/AccuracyComponent.gd"
const PP_COMPONENT := "res://UI/Views/PlayView/Hud/components/PPComponent.gd"

## 定点格式化的典型样本：(value, decimals, expected)
## 前三组就是 bug 现场的数值（整数被截成 1 位小数）。
const FIXED_CASES := [
	[100.0, 2, "100.00"],
	[10.0, 2, "10.00"],
	[0.0, 2, "0.00"],
	[1.0, 2, "1.00"],
	[33.3333, 2, "33.33"],
	[12.222, 2, "12.22"],
	[33.3333, 0, "33"],
	[10.0, 0, "10"],
	[10.0, 1, "10.0"],
	[10.0, 3, "10.000"],
	[10.0, 4, "10.0000"],
	[5.5, 4, "5.5000"],
	[1234.5, 2, "1234.50"],
]


func _source(path: String) -> String:
	assert_true(FileAccess.file_exists(path), "必须存在：%s" % path)
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须可读：%s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


func _strip_comments(src: String) -> String:
	var out := PackedStringArray()
	for line in src.split("\n"):
		var text := line
		var comment_idx := text.find("#")
		if comment_idx >= 0:
			text = text.substr(0, comment_idx)
		out.append(text)
	return "\n".join(out)


func _new_hud() -> HudComponent:
	# 刻意不入树：被测的 fmt_fixed 是纯函数，不依赖 _ready 与父容器尺寸。
	# 不入树的节点要用 autofree（free）回收，queue_free 依赖场景树处理队列。
	var scr: Script = load(HUD_COMPONENT)
	var comp: HudComponent = scr.new()
	autofree(comp)
	return comp


# ========== 行为：小数位设置 = 实际显示位数 ==========

func test_整数也补齐到设定的小数位() -> void:
	var hud := _new_hud()
	for c in FIXED_CASES:
		assert_eq(hud.fmt_fixed(float(c[0]), int(c[1])), String(c[2]),
			"数值 %s 在 %d 位小数下必须显示为 %s（末尾补 0，不能只留一位）"
				% [str(c[0]), int(c[1]), String(c[2])])


## 关键判据：同一个约定下，所有数值的小数点后位数必须**恒定**等于 decimals，
## 这与「数值碰巧有几位有效小数」无关（正是旧实现的漏洞）。
func test_小数位恒定不随数值变化() -> void:
	var hud := _new_hud()
	var values := [0.0, 1.0, 9.5, 10.0, 33.3333, 99.999, 100.0, 1234.5, 0.0001]
	for d in [0, 1, 2, 3, 4]:
		for v in values:
			var got := hud.fmt_fixed(float(v), d)
			if d == 0:
				assert_false(got.contains("."), "%s 在 0 位小数下不该有小数点，实际 %s" % [str(v), got])
				continue
			var dot := got.find(".")
			assert_true(dot >= 0, "%s 在 %d 位小数下必须带小数点，实际 %s" % [str(v), d, got])
			if dot < 0:
				continue
			assert_eq(got.length() - dot - 1, d,
				"%s 在 %d 位小数下必须恰好 %d 位小数，实际 %s" % [str(v), d, d, got])


func test_小数位参数被夹到_0_4() -> void:
	var hud := _new_hud()
	assert_eq(hud.fmt_fixed(10.0, -3), "10", "负数小数位应夹到 0")
	assert_eq(hud.fmt_fixed(10.0, 9), "10.0000", "超过 4 位的小数位应夹到 4")


## 非有限值不能走补零（"inf" + pad_decimals ⇒ "inf.00" 这种怪文本）
func test_非有限值原样返回() -> void:
	var hud := _new_hud()
	assert_eq(hud.fmt_fixed(INF, 2), "inf")
	assert_eq(hud.fmt_fixed(-INF, 2), "-inf")
	assert_eq(hud.fmt_fixed(NAN, 2), "nan")


# ========== 行为：两个组件的实际文案 ==========

func _make_component(path: String, component_id: String, params: Dictionary) -> HudComponent:
	# 只填 _compose / _build_content 需要的字段，不调 setup()：
	# setup() 会 rebuild() 并因父容器不存在而走 _place() 的早退分支，测文案不需要它。
	var scr: Script = load(path)
	var comp: HudComponent = scr.new()
	autofree(comp)
	comp.component_id = component_id
	comp.data = {"id": component_id, "variant": 0, "params": params}
	return comp


func test_准度_满准度显示两位小数() -> void:
	var comp := _make_component(ACCURACY_COMPONENT, "accuracy", {"decimals": 2, "prefix": "ACC"})
	assert_eq(comp._compose(1.0), "100.00%", "满准度必须显示 100.00%，不能是 100.0%")
	assert_eq(comp._compose(0.333333), "33.33%", "非整数准度仍按两位小数显示")
	assert_eq(comp._compose(0.5), "50.00%", "50% 也要补满两位")


func test_PP_整数显示两位小数() -> void:
	var comp := _make_component(PP_COMPONENT, "pp", {"decimals": 2, "suffix": "pp"})
	assert_eq(comp._compose(10.0), "10.00pp", "整数 PP 必须显示 10.00pp，不能是 10.0pp")
	assert_eq(comp._compose(12.222), "12.22pp", "非整数 PP 仍按两位小数显示")
	assert_eq(comp._compose(0.0), "0.00pp")


func test_小数位设为0时不留小数点() -> void:
	var acc := _make_component(ACCURACY_COMPONENT, "accuracy", {"decimals": 0, "prefix": "ACC"})
	var pp := _make_component(PP_COMPONENT, "pp", {"decimals": 0, "suffix": "pp"})
	assert_eq(acc._compose(1.0), "100%")
	assert_eq(pp._compose(10.0), "10pp")


# ========== 接线守卫：不得退回 String.num ==========

func test_组件不得直接调_String_num() -> void:
	for path in [ACCURACY_COMPONENT, PP_COMPONENT]:
		var body := _strip_comments(_source(path))
		assert_false(body.contains("String.num("),
			"%s 不得直接调 String.num：它会删掉小数末尾的 0，"
				% path
				+ "让整数只显示一位小数（必须走 HudComponent.fmt_fixed）")
		assert_true(body.contains("fmt_fixed("),
			"%s 的数值格式化必须经 HudComponent.fmt_fixed()" % path)


func test_基类提供定点格式化且内部补齐小数位() -> void:
	var body := _strip_comments(_source(HUD_COMPONENT))
	assert_true(body.contains("func fmt_fixed("), "HudComponent 必须提供 fmt_fixed()")
	assert_true(body.contains("pad_decimals("),
		"fmt_fixed 必须用 pad_decimals 补齐被 String.num 删掉的小数位")


# ========== 端到端：on_state() 写进 Label 的真实文本 ==========

## 用户看到的是 Label.text，不是 _compose 的返回值；这里走完整 setup + on_state。
## 节点挂在测试自身下（Node，不是 Control）⇒ _place() 早退，不需要真实视口。
func _spawn_component(path: String, component_id: String, params: Dictionary) -> HudComponent:
	var scr: Script = load(path)
	var comp: HudComponent = scr.new()
	add_child_autofree(comp)
	comp.setup({"id": component_id, "variant": 0, "anchor": [0.5, 0.5],
		"offset": [0.0, 0.0], "scale": 1.0, "visible": true, "params": params}, false)
	return comp


func test_准度_满准度时_Label_显示两位小数() -> void:
	var comp := _spawn_component(ACCURACY_COMPONENT, "accuracy", {"decimals": 2, "prefix": "ACC"})
	comp.on_state({"accuracy": 1.0, "judge_seq": 0})
	assert_eq((comp.get_child(0).get_child(0) as Label).text, "100.00%",
		"HUD 准度在满准度时必须显示 100.00%")
	comp.on_state({"accuracy": 0.333333, "judge_seq": 1})
	assert_eq((comp.get_child(0).get_child(0) as Label).text, "33.33%")


func test_PP_整数时_Label_显示两位小数() -> void:
	var comp := _spawn_component(PP_COMPONENT, "pp", {"decimals": 2, "suffix": "pp"})
	comp.on_state({"pp": 10.0, "judge_seq": 0})
	assert_eq((comp.get_child(0).get_child(0) as Label).text, "10.00pp",
		"HUD PP 在整数时必须显示 10.00pp")
	comp.on_state({"pp": 12.222, "judge_seq": 1})
	assert_eq((comp.get_child(0).get_child(0) as Label).text, "12.22pp")

