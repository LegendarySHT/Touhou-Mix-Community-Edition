extends HudComponent

## 尚未计入的分数：真分与显示分的差值，随分数补间回落逐帧减少。

var _num: Label = null
var _cur: int = -1


func get_variants() -> Array:
	return [
		{"name": "N"},
		{"name": "(N)"},
		{"name": "未计入 N"},
	]


func default_params() -> Dictionary:
	return {
		"font_size": 28,
		"hide_when_zero": true,
		"alpha": 0.75,
	}


func get_param_schema() -> Array:
	return [
		{"key": "font_size", "name": "字号", "type": "int", "min": 8, "max": 160, "step": 1},
		{"key": "hide_when_zero", "name": "差值为 0 时隐藏", "type": "bool"},
		{"key": "alpha", "name": "不透明度", "type": "float", "min": 0.0, "max": 1.0, "step": 0.05},
	]


func _build_content() -> void:
	_num = _make_label(_format(0), maxi(1, int(get_param("font_size", 28))),
		HORIZONTAL_ALIGNMENT_RIGHT)
	# 文本由 I18n 预翻译，关闭自动翻译避免二次翻译
	_num.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	add_child(_num)
	_content = _num
	_apply_alpha(maxi(_cur, 0))


func _format(v: int) -> String:
	match get_variant():
		1:
			return "(%d)" % v
		2:
			return I18n.fmt("未计入 %d", [v])
		_:
			return str(v)


func _apply_alpha(v: int) -> void:
	var a := clampf(float(get_param("alpha", 0.75)), 0.0, 1.0)
	if v <= 0 and bool(get_param("hide_when_zero", true)):
		a = 0.0
	modulate.a = a * vis_mul()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_instance_valid(_num):
		_refresh_display()


## 按当前语言与数值刷新文本（语言切换后强制重写）
func _refresh_display() -> void:
	if _num == null:
		return
	var txt := _format(maxi(_cur, 0))
	if _num.text != txt:
		_num.text = txt
		_last_text_len = -1
		apply_layout_on_len(txt)


func on_state(state: Dictionary) -> void:
	if _num == null:
		return
	var v := int(state.get("pending", 0))
	if v == _cur:
		return
	_cur = v
	_refresh_display()
	_apply_alpha(v)
