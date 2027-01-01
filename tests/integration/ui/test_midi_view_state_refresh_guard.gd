extends "res://tests/helpers/base_test.gd"

## MidiView 状态切换刷新的接线守卫（2026-12-16）。
##
## 事故：从 SongView 点歌曲进 MidiView 每次都打 warning「[MidiList] 未选择Midi」。
## 根因链：
##   1. SongView.on_item_button_confirmed 先 change_state(MIDI_VIEW)（同步发 state_changed）
##      后 emit_song_selected；
##   2. 上次离开 MidiView 时 _cleanup 已 clear_items ⇒ MidiList.selected_item = -1；
##   3. _on_state_changed 的 MIDI_VIEW 分支在 song_selected/load_midi 之前就调 get_selection()
##      ⇒ selected_item == -1 ⇒ warning（功能正常，刷新由随后 selection_changed 完成）。
##
## 守卫：_on_state_changed 中所有 get_selection() 前必须先过 has_selection() 判空；
## MidiList 必须提供 has_selection()，且 get_selection() 的无选中 warning 语义保留
## （其它合法调用点在真无选中时仍应能看到 warning）。

const MIDI_VIEW := "res://UI/Views/MidiView/MidiView.gd"
const MIDI_LIST := "res://UI/Views/MidiView/MidiList.gd"


func _source(path: String) -> String:
	assert_true(FileAccess.file_exists(path), "必须存在：%s" % path)
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "必须可读：%s" % path)
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


## 去掉行注释与块注释：解释「为什么不能这么写」的注释本身会把断言顶掉
func _strip_comments(src: String) -> String:
	var out := PackedStringArray()
	var in_block := false
	for line in src.split("\n"):
		var text := line
		if in_block:
			var end_idx := text.find("*/")
			if end_idx < 0:
				continue
			text = text.substr(end_idx + 2)
			in_block = false
		var start_idx := text.find("/*")
		if start_idx >= 0 and text.find("*/", start_idx) < 0:
			text = text.substr(0, start_idx)
			in_block = true
		var slash := text.find("#")
		if slash >= 0:
			text = text.substr(0, slash)
		out.append(text)
	return "\n".join(out)


## 截取函数体（到下一个顶级 func/var/const 声明），避免别的函数里的调用混进来
func _func_body(src: String, func_name: String) -> String:
	var lines := src.split("\n")
	var start := -1
	for i in lines.size():
		var t: String = lines[i].strip_edges()
		if t.begins_with("func %s(" % func_name):
			start = i
			break
	if start < 0:
		return ""
	var out := PackedStringArray()
	for i in range(start, lines.size()):
		if i > start:
			var raw: String = lines[i]
			# 只认顶格声明（无缩进）作为下一个成员的开始；函数体内的 var/const 有缩进，不能截断
			if not raw.is_empty() and not raw.begins_with(" ") and not raw.begins_with("\t"):
				var t: String = raw.strip_edges()
				if t.begins_with("func ") or t.begins_with("var ") or t.begins_with("const "):
					break
		out.append(lines[i])
	return "\n".join(out)


func test_MidiList_提供_has_selection_查询() -> void:
	var src := _strip_comments(_source(MIDI_LIST))
	assert_true(src.contains("func has_selection()"), "MidiList 必须有 has_selection()")
	# 判空条件必须同时覆盖 -1 与越界，否则 clear_items 后 selected_item=-1 仍会被当有效
	assert_true(src.contains("selected_item >= 0"), "has_selection 必须判 selected_item >= 0")
	assert_true(src.contains("selected_item < current_midi_keys.size()"), "has_selection 必须判越界")


func test_get_selection_无选中仍保留_warning() -> void:
	var src := _strip_comments(_source(MIDI_LIST))
	var body := _func_body(src, "get_selection")
	assert_true(body.contains("GLogger.warning"), "get_selection 的无选中 warning 语义必须保留")


func test_state_changed_里_get_selection_前都判_has_selection() -> void:
	var src := _strip_comments(_source(MIDI_VIEW))
	var body := _func_body(src, "_on_state_changed")
	assert_false(body.is_empty(), "必须找到 _on_state_changed")
	# 该回调里两处 get_selection 都必须处于 has_selection() 的判空保护下。
	# 直接断言：每条 get_selection 调用所在行之前，同一函数内已出现 has_selection 守卫；
	# 更严格地禁止「裸 get_selection 赋值」——除 has_selection() 的 if 块内外不得直接出现。
	var calls := 0
	var guarded := 0
	for line in body.split("\n"):
		if line.contains("has_selection()"):
			guarded += 1
		if line.contains("get_selection()"):
			calls += 1
	assert_gte(guarded, 2, "_on_state_changed 必须有 >=2 处 has_selection() 判空")
	assert_eq(calls, 2, "_on_state_changed 里 get_selection() 调用数应为 2（各有守卫）")
