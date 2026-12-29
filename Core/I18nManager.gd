extends Node
## 多语言管理器（autoload `I18n`）
## 以中文原文作为翻译 key，从 Resources/I18n/<locale>.json 读取词典并注册到 TranslationServer。
## 提供格式化翻译与动态文本绑定接口，切换语言时自动刷新已绑定的文本控件。

const LOCALES: Array[String] = ["en", "zh_CN", "zh_TW", "ja"]
const LOCALE_DIR := "res://Resources/I18n/"
const BUILTIN_SUFFIX := " [内置]"
const DEFAULT_LANGUAGE := 1
const LANGUAGE_EN := 0
const LANGUAGE_ZH_CN := 1
const LANGUAGE_ZH_TW := 2
const LANGUAGE_JA := 3

## 语言切换完成（已更新 TranslationServer，并刷新绑定文本）
signal language_changed(language_index: int)

var _language_index: int = DEFAULT_LANGUAGE
## 动态文本绑定表：node_instance_id -> {ref, kind, template/args 或 builder}
var _bindings: Dictionary = {}
## 已成功注册到全局 TranslationServer 的词典 locale（避免重复 add_translation；每个实例仍各自加载查询映射表）
static var _registered_locales: Dictionary = {}
## 英文词典（原文 -> 英文），供设置描述等需要同时展示原文与英文的场合查询
var _en_map: Dictionary = {}
## 反向映射（译文 -> 原文 key）；同一译文对应多个 key 时记为空串表示有歧义，无法反查
var _reverse_map: Dictionary = {}


func _ready() -> void:
	add_to_group("singleton")
	_load_translations()
	# 配置加载前先用默认中文，避免按系统语言闪现其他语言
	_language_index = DEFAULT_LANGUAGE
	TranslationServer.set_locale(LOCALES[DEFAULT_LANGUAGE])
	if EvtBus:
		EvtBus.config_changed.connect(_on_config_changed)


## 当前语言序号（0=English 1=简体中文 2=繁體中文 3=日本語）
func get_language_index() -> int:
	return _language_index


## 当前语言对应的 locale 标识（en / zh_CN / zh_TW / ja）
func get_locale_code() -> String:
	return LOCALES[clampi(_language_index, 0, LOCALES.size() - 1)]


## 应用语言；会更新 TranslationServer 并广播 language_changed
func apply_language(language_index: int) -> void:
	# 非法或越界的语言序号回落到默认语言，与配置读取的校验规则一致
	var idx := language_index if language_index >= 0 and language_index < LOCALES.size() else DEFAULT_LANGUAGE
	var locale := LOCALES[idx]
	var changed := idx != _language_index or TranslationServer.get_locale() != locale
	if not changed:
		return
	_language_index = idx
	TranslationServer.set_locale(locale)
	_refresh_bindings()
	# OptionButton 的当前显示文本不会随翻译通知自动刷新（引擎只刷新弹出菜单项）
	_refresh_option_buttons.call_deferred()
	language_changed.emit(idx)


## 翻译单条原文
func t(message: String) -> String:
	return String(TranslationServer.translate(message))


## 将带 [内置] 后缀的资源内部键转为当前语言展示名，不改变实际存储键
func resource_display_name(raw_name: String) -> String:
	if raw_name.ends_with(BUILTIN_SUFFIX):
		return raw_name.trim_suffix(BUILTIN_SUFFIX) + t(BUILTIN_SUFFIX)
	return raw_name


## 查询原文对应的英文译文（不随当前语言变化；无译文时返回原文）
func t_en(message: String) -> String:
	if _en_map.has(message):
		var translated := str(_en_map[message])
		if not translated.is_empty():
			return translated
	return message


## 把已是译文的文本反查回原文 key 后按当前语言重译；无法反查时原样返回
## 用于调用方只保留了已翻译文本、无法同时保留 key 的场景（如横幅通知）
func retranslate(text: String) -> String:
	if text.is_empty():
		return text
	var key := str(_reverse_map.get(text, ""))
	if key.is_empty():
		return text
	return t(key)

## 翻译格式化模板并代入参数（占位符顺序与原文保持一致）
func fmt(template: String, args: Array = []) -> String:
	var translated := t(template)
	if args.is_empty():
		return translated
	return translated % args


## 设置并绑定节点文本：语言切换时自动按模板重算
func set_text(node: Node, template: String, args: Array = []) -> void:
	if not is_instance_valid(node):
		return
	_apply_kind(node, "text", fmt(template, args))
	_bind(node.get_instance_id(), node, {
		"kind": "text",
		"template": template,
		"args": args.duplicate(),
	})


## 设置并绑定控件 tooltip_text：语言切换时自动按模板重算
func set_tooltip(control: Control, template: String, args: Array = []) -> void:
	if not is_instance_valid(control):
		return
	_apply_kind(control, "tooltip", fmt(template, args))
	_bind(control.get_instance_id(), control, {
		"kind": "tooltip",
		"template": template,
		"args": args.duplicate(),
	})


## 设置并绑定 LineEdit 的占位文本：语言切换时自动按模板重算
func set_placeholder(line_edit: LineEdit, template: String, args: Array = []) -> void:
	if not is_instance_valid(line_edit):
		return
	_apply_kind(line_edit, "placeholder", fmt(template, args))
	_bind(line_edit.get_instance_id(), line_edit, {
		"kind": "placeholder",
		"template": template,
		"args": args.duplicate(),
	})


## 用回调构建动态文本并在语言切换时重算（回调需返回已翻译好的完整文本）
func bind_dynamic(node: Node, builder: Callable, kind: String = "text") -> void:
	if not is_instance_valid(node):
		return
	var value: Variant = builder.call()
	if value is String:
		_apply_kind(node, kind, value)
	_bind(node.get_instance_id(), node, {
		"kind": kind,
		"builder": builder,
	})


## 记录动态文本绑定；失效节点在刷新或定期清理时移除
func _bind(instance_id: int, node: Node, entry: Dictionary) -> void:
	var existing: Dictionary = _bindings.get(instance_id, {})
	if not existing.is_empty() and String(existing.get("kind", "")) == String(entry.get("kind", "")):
		var same := false
		if existing.has("template") and entry.has("template"):
			same = String(existing.get("template", "")) == String(entry.get("template", "")) \
				and existing.get("args", []) == entry.get("args", [])
		elif existing.has("builder") and entry.has("builder"):
			same = existing.get("builder") == entry.get("builder")
		if same:
			existing["ref"] = weakref(node)
			return
	entry["ref"] = weakref(node)
	_bindings[instance_id] = entry
	if _bindings.size() > 256 and _bindings.size() % 64 == 0:
		_prune_dead_bindings()


## 清理已释放节点的绑定，避免长期运行后绑定表膨胀
func _prune_dead_bindings() -> void:
	var dead: Array = []
	for id in _bindings.keys():
		var b: Dictionary = _bindings[id]
		var ref: WeakRef = b.get("ref", null)
		if ref == null or not is_instance_valid(ref.get_ref()):
			dead.append(id)
	for id in dead:
		_bindings.erase(id)


func _apply_kind(node: Node, kind: String, value: String) -> void:
	match kind:
		"tooltip":
			if node is Control:
				var control := node as Control
				# 译文由 I18n 产出，关闭 tooltip 自动翻译避免二次翻译
				control.tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
				control.tooltip_text = value
			else:
				push_error("I18n: tooltip 目标不是 Control: %s" % node)
		"placeholder":
			if node is LineEdit:
				var line_edit := node as LineEdit
				# 译文由 I18n 产出，关闭节点自动翻译避免二次翻译
				line_edit.set_auto_translate_mode(Control.AUTO_TRANSLATE_MODE_DISABLED)
				line_edit.placeholder_text = value
			else:
				push_error("I18n: placeholder 目标不是 LineEdit: %s" % node)
		_:
			# 译文由 I18n 产出，关闭节点自动翻译避免二次翻译
			if node is Node:
				node.set_auto_translate_mode(Node.AUTO_TRANSLATE_MODE_DISABLED)
			_apply_node_text(node, value)


func _apply_node_text(node: Node, value: String) -> void:
	if node.has_method("set_scroll_text"):
		node.call("set_scroll_text", value)
	elif node.has_method("set_text"):
		node.call("set_text", value)
	else:
		push_error("I18n: 节点不支持文本设置: %s" % node)


## 解除节点上的 I18n 文本/tooltip/placeholder 绑定；节点需自行恢复自动翻译模式
func unbind(node: Node) -> void:
	if not is_instance_valid(node):
		return
	_bindings.erase(node.get_instance_id())


func _refresh_bindings() -> void:
	var dead: Array = []
	for id in _bindings.keys():
		var b: Dictionary = _bindings[id]
		var node: Variant = b["ref"].get_ref()
		if not is_instance_valid(node):
			dead.append(id)
			continue
		var kind := String(b.get("kind", "text"))
		if b.has("builder"):
			var builder: Callable = b["builder"]
			if builder.is_valid():
				var value: Variant = builder.call()
				if value is String:
					_apply_kind(node, kind, value)
			else:
				dead.append(id)
		else:
			_apply_kind(node, kind, fmt(String(b.get("template", "")), b.get("args", [])))
	for id in dead:
		_bindings.erase(id)


func _refresh_option_buttons() -> void:
	var tree := get_tree()
	if tree == null or tree.root == null:
		return
	_refresh_option_buttons_in(tree.root)


func _refresh_option_buttons_in(node: Node) -> void:
	if node is OptionButton:
		var option := node as OptionButton
		var idx := option.selected
		if idx >= 0 and idx < option.item_count:
			option.set_text(option.get_item_text(idx))
	for child in node.get_children(true):
		_refresh_option_buttons_in(child)


func _on_config_changed(key: String, value: Variant) -> void:
	if key == "language":
		apply_language(SettingsMapper.parse_language(value))
	elif key == "*":
		var cfg = ServiceHub.config
		if cfg != null:
			apply_language(SettingsMapper.parse_language(cfg.get_value("language", DEFAULT_LANGUAGE)))


func _load_translations() -> void:
	var tables: Dictionary = {}
	var load_ok: Dictionary = {}
	var all_keys: Dictionary = {}
	for lang_idx in [LANGUAGE_EN, LANGUAGE_ZH_TW, LANGUAGE_JA]:
		var data: Variant = _load_json_dict(LOCALE_DIR + LOCALES[lang_idx] + ".json")
		if data == null:
			load_ok[lang_idx] = false
			tables[lang_idx] = {}
			continue
		load_ok[lang_idx] = true
		tables[lang_idx] = data
		for k in (data as Dictionary).keys():
			all_keys[k] = true
	_en_map = tables.get(LANGUAGE_EN, {})
	# 反向映射：译文 -> 原文；同一译文有多个候选 key 时置空标记歧义，避免反查错配
	_reverse_map.clear()
	for lang_idx in [LANGUAGE_EN, LANGUAGE_ZH_TW, LANGUAGE_JA]:
		var table: Dictionary = tables.get(lang_idx, {})
		for k in table.keys():
			var dst := str(table[k])
			if dst.is_empty() or dst == str(k):
				continue
			if _reverse_map.has(dst):
				if str(_reverse_map[dst]) != str(k):
					_reverse_map[dst] = ""
			else:
				_reverse_map[dst] = str(k)
	# 简体中文以中文原文做恒等映射，避免缺项时落到 fallback 英文
	var source_map: Dictionary = {}
	for k in all_keys.keys():
		source_map[k] = k
	tables[LANGUAGE_ZH_CN] = source_map
	# 源词典只要有一份解析失败就不注册，后续实例继续重试
	var all_sources_loaded := true
	for lang_idx in [LANGUAGE_EN, LANGUAGE_ZH_TW, LANGUAGE_JA]:
		if not bool(load_ok.get(lang_idx, false)):
			all_sources_loaded = false
			break
	if all_sources_loaded:
		for lang_idx in [LANGUAGE_EN, LANGUAGE_ZH_CN, LANGUAGE_ZH_TW, LANGUAGE_JA]:
			var locale := LOCALES[lang_idx]
			if _registered_locales.has(locale):
				continue
			var data: Dictionary = tables.get(lang_idx, {})
			var translation := Translation.new()
			translation.locale = locale
			for k in data.keys():
				var src := str(k)
				if src.is_empty():
					continue
				var dst := str(data[k])
				if dst.is_empty():
					dst = src
				translation.add_message(src, dst)
			TranslationServer.add_translation(translation)
			_registered_locales[locale] = true
	if all_sources_loaded and GLogger:
		GLogger.info("I18n translations loaded: %d keys" % all_keys.size(), "I18n")


## 加载单份词典；缺失/读取失败/JSON 格式错误分别记录并返回 null，由调用方保留未注册状态
func _load_json_dict(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		var missing_msg := "I18n: 翻译文件缺失: %s" % path
		push_error(missing_msg)
		if GLogger:
			GLogger.error(missing_msg, "I18n")
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		var read_msg := "I18n: 无法读取翻译文件: %s" % path
		push_error(read_msg)
		if GLogger:
			GLogger.error(read_msg, "I18n")
		return null
	var content := file.get_as_text()
	file.close()
	var json := JSON.new()
	var err := json.parse(content)
	if err != OK:
		var parse_msg := "I18n: 翻译文件 JSON 格式错误: %s（第 %d 行：%s）" % [
			path, json.get_error_line(), json.get_error_message()]
		push_error(parse_msg)
		if GLogger:
			GLogger.error(parse_msg, "I18n")
		return null
	var parsed: Variant = json.data
	if not (parsed is Dictionary):
		var type_msg := "I18n: 翻译文件格式错误（顶层须为 JSON 对象）: %s" % path
		push_error(type_msg)
		if GLogger:
			GLogger.error(type_msg, "I18n")
		return null
	var result: Dictionary = {}
	for k in (parsed as Dictionary).keys():
		result[str(k)] = str((parsed as Dictionary)[k])
	return result
