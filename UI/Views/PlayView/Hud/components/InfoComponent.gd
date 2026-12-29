extends HudComponent

## 歌曲信息类组件（专辑 / 歌曲名 / MIDI 名 / 难度）。
## 四种组件只有数据源不同，靠 component_id 直接当 state 的键取用。

const LABEL_DEFAULTS := {
	"album": "专辑",
	"song": "歌名",
	"midi_name": "MIDI",
	"difficulty": "难度",
}

var _value: Label = null
## 最近一次展示的数值原文：语言切换重建控件后原样恢复（歌曲/专辑等数据不翻译）
var _last_txt: String = ""


func get_variants() -> Array:
	return [
		{"name": "仅内容"},
		{"name": "标签: 内容"},
		{"name": "括号"},
	]


func default_params() -> Dictionary:
	return {
		"font_size": 28,
		"label_size": 18,
		"label_text": String(LABEL_DEFAULTS.get(component_id, "信息")),
		"max_width": 0,
		"align": 0,
	}


func get_param_schema() -> Array:
	return [
		{"key": "font_size", "name": "字号", "type": "int", "min": 8, "max": 160, "step": 1},
		{"key": "label_size", "name": "标签字号", "type": "int", "min": 8, "max": 120, "step": 1},
		{"key": "label_text", "name": "标签文本", "type": "string"},
		{"key": "max_width", "name": "最大宽度(0=不限)", "type": "int", "min": 0, "max": 1600, "step": 10},
		{"key": "align", "name": "对齐", "type": "option", "options": ["左", "中", "右"]},
	]


func _align() -> int:
	match int(get_param("align", 0)):
		1:
			return HORIZONTAL_ALIGNMENT_CENTER
		2:
			return HORIZONTAL_ALIGNMENT_RIGHT
		_:
			return HORIZONTAL_ALIGNMENT_LEFT


func _build_content() -> void:
	var fs := maxi(1, int(get_param("font_size", 28)))
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if get_variant() == 1:
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 8)
		h.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var key_label := _make_label(I18n.fmt("%s:", [I18n.t(String(get_param("label_text", "")))]),
			maxi(1, int(get_param("label_size", 18))), _align())
		# 已翻译的标签文本，关闭自动翻译避免二次翻译
		key_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		key_label.add_theme_color_override("font_color", HUD_TEXT_DIM)
		h.add_child(key_label)
		_value = _make_label("—", fs, _align())
		# 显示的是歌曲/专辑等数据原文，关闭自动翻译避免被词典误翻
		_value.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		h.add_child(_value)
		box.add_child(h)
	else:
		_value = _make_label("—", fs, _align())
		# 显示的是歌曲/专辑等数据原文，关闭自动翻译避免被词典误翻
		_value.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
		box.add_child(_value)
	add_child(box)
	_content = box
	_apply_width()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready():
		# 语言切换时重建内容（标签文本已按新语言重算）；延迟到帧末，避免在通知传播中改树
		rebuild.call_deferred()


## 重建后把最近一次数值写回新控件
func rebuild() -> void:
	super.rebuild()
	if _value != null and not _last_txt.is_empty():
		_value.text = _last_txt
		_apply_width()


func _apply_width() -> void:
	var mw := int(get_param("max_width", 0))
	if _content == null or mw <= 0:
		return
	_content.custom_minimum_size = Vector2(mw, 0)
	if _value != null:
		_value.clip_text = true
		_value.custom_minimum_size = Vector2(mw, 0)


func on_state(state: Dictionary) -> void:
	if _value == null:
		return
	var txt := String(state.get(component_id, ""))
	if txt.is_empty():
		txt = "—"
	if get_variant() == 2:
		txt = "(" + txt + ")"
	_last_txt = txt
	if _value.text != txt:
		_value.text = txt
		_apply_width()
		apply_layout()
