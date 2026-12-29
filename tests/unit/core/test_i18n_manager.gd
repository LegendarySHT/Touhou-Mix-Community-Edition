extends "res://tests/helpers/base_test.gd"

## Core/I18nManager.gd —— 多语言核心行为。
##
## 覆盖：词典文件加载、四语言切换、格式化模板翻译、动态文本绑定随语言刷新。
## 切换语言后恢复默认语言，避免影响同进程其他测试。

const I18nScript := preload("res://Core/I18nManager.gd")


func after_each() -> void:
	# 恢复默认语言，避免污染后续用例
	TranslationServer.set_locale("zh_CN")


func test_加载词典覆盖全部键() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	for lang in ["en", "zh_TW", "ja"]:
		var path: String = "res://Resources/I18n/%s.json" % lang
		assert_true(FileAccess.file_exists(path), "词典文件应存在: " + path)
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		assert_true(parsed is Dictionary, "词典应为 JSON 对象: " + path)
		assert_gt((parsed as Dictionary).size(), 100, "词典条目数量应充足: " + path)


func test_切换语言可翻译原文() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	assert_eq(manager.get_locale_code(), "zh_CN", "默认应为简体中文")
	manager.apply_language(manager.LANGUAGE_EN)
	assert_eq(manager.get_locale_code(), "en")
	assert_eq(manager.t("语言"), "Language", "英文应命中词典")
	manager.apply_language(manager.LANGUAGE_ZH_TW)
	assert_eq(manager.t("语言"), "語言", "繁体中文应命中词典")
	manager.apply_language(manager.LANGUAGE_JA)
	assert_eq(manager.t("语言"), "言語", "日语应命中词典")
	manager.apply_language(manager.LANGUAGE_ZH_CN)
	assert_eq(manager.t("语言"), "语言", "简体中文为原文恒等映射")


func test_格式化模板先翻译再代入() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	manager.apply_language(manager.LANGUAGE_EN)
	var text: String = manager.fmt("第 %d 名", [3])
	assert_string_contains(text, "3", "占位符应被代入")
	assert_false(text.contains("%"), "不应残留占位符")
	assert_ne(text, "第 3 名", "英文下模板应被翻译")
	manager.apply_language(manager.LANGUAGE_ZH_CN)
	assert_eq(manager.fmt("第 %d 名", [3]), "第 3 名", "简体中文下结果应与原文格式化一致")


func test_设置文本随语言切换刷新() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	var label := Label.new()
	add_child_autofree(label)
	manager.set_text(label, "正在检查更新…")
	manager.apply_language(manager.LANGUAGE_EN)
	assert_ne(label.text, "正在检查更新…", "切换英文后绑定文本应刷新")
	manager.apply_language(manager.LANGUAGE_ZH_CN)
	assert_eq(label.text, "正在检查更新…", "切回中文后应恢复原文")


func test_查询英文译文不受当前语言影响() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	manager.apply_language(manager.LANGUAGE_JA)
	assert_eq(manager.t_en("语言"), "Language", "t_en 应返回英文译文")
	assert_eq(manager.t("语言"), "言語", "当前语言仍为日语")
	assert_eq(manager.t_en("不存在的键"), "不存在的键", "缺条目时应返回原文")


func test_非法语言序号回落默认语言() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	manager.apply_language(manager.LANGUAGE_EN)
	manager.apply_language(-1)
	assert_eq(manager.get_language_index(), manager.DEFAULT_LANGUAGE, "负数应回落默认语言")
	assert_eq(manager.get_locale_code(), "zh_CN")
	manager.apply_language(manager.LANGUAGE_JA)
	manager.apply_language(99)
	assert_eq(manager.get_language_index(), manager.DEFAULT_LANGUAGE, "越界值应回落默认语言")
	assert_eq(manager.get_locale_code(), "zh_CN")


func test_多实例共用全局翻译注册且各自可查询() -> void:
	var first = I18nScript.new()
	var second = I18nScript.new()
	add_child_autofree(first)
	add_child_autofree(second)
	first.apply_language(first.LANGUAGE_EN)
	second.apply_language(second.LANGUAGE_JA)
	assert_eq(second.get_locale_code(), "ja", "后创建的实例应能切换语言")
	assert_eq(second.t_en("语言"), "Language", "后创建的实例仍应能查询英文")
	assert_eq(second.t("语言"), "言語", "后创建的实例应能按当前语言翻译")
	var en_text: String = second.t("语言")
	second.apply_language(second.LANGUAGE_EN)
	assert_eq(second.retranslate(en_text), second.t("语言"), "后创建的实例应能反查重译")


func test_SettingsMapper_语言校验与越界钳制() -> void:
	assert_true(SettingsMapper.validate_value("language", 0), "0 是合法语言序号")
	assert_true(SettingsMapper.validate_value("language", "3"), "整数字符串应合法")
	assert_false(SettingsMapper.validate_value("language", "abc"), "非数字字符串应判非法")
	assert_false(SettingsMapper.validate_value("language", ""), "空串应判非法")
	assert_false(SettingsMapper.validate_value("language", 4), "越界序号应判非法")
	assert_false(SettingsMapper.validate_value("language", -1), "负值应判非法")
	assert_eq(SettingsMapper.clamp_value("language", "abc"), SettingsMapper.DEFAULT_LANGUAGE,
		"非法字符串应回退默认语言")
	assert_eq(SettingsMapper.clamp_value("language", 9), 3, "越界值应钳制到上限")
	assert_eq(SettingsMapper.clamp_value("language", -2), 0, "负值应钳制到下限")
	assert_eq(SettingsMapper.clamp_value("language", "2"), 2, "合法字符串应转为序号")


func test_SettingsMapper_ini转设置字典统一归一化语言() -> void:
	var from_invalid := SettingsMapper.ini_to_settings({"General": {"language": "abc"}})
	assert_eq(from_invalid.get("language", ""), "1", "非法字符串应回落默认语言")
	var from_overflow := SettingsMapper.ini_to_settings({"General": {"language": "9"}})
	assert_eq(from_overflow.get("language", ""), "1", "越界值应回落默认语言")
	var from_valid := SettingsMapper.ini_to_settings({"General": {"language": "2"}})
	assert_eq(from_valid.get("language", ""), "2", "合法序号应原样输出")


func test_配置回调用非法语言字符串回落默认语言() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	manager.apply_language(manager.LANGUAGE_EN)
	manager._on_config_changed("language", "abc")
	assert_eq(manager.get_language_index(), manager.DEFAULT_LANGUAGE, "非数字字符串应回落默认语言")
	manager.apply_language(manager.LANGUAGE_JA)
	manager._on_config_changed("language", "99")
	assert_eq(manager.get_language_index(), manager.DEFAULT_LANGUAGE, "越界字符串应回落默认语言")
	manager.apply_language(manager.LANGUAGE_JA)
	manager._on_config_changed("language", "0")
	assert_eq(manager.get_language_index(), manager.LANGUAGE_EN, "合法字符串应正常切换")


func test_SettingGroupsData_语言项位于首位且无重复id() -> void:
	var groups: Array = SettingGroupsData.get_setting_groups()
	assert_gt(groups.size(), 0, "设置分组不应为空")
	var settings: Array = groups[0].get("settings", [])
	assert_gt(settings.size(), 0, "首个分组不应为空")
	var first: Dictionary = settings[0]
	assert_eq(String(first.get("id", "")), "language", "首项应为语言设置")
	assert_eq(String(first.get("apply_mode", "")), "immediate", "语言切换应立即生效")
	var options: Array = first.get("options", [])
	assert_eq(options.size(), 4, "语言应提供四种选项")
	var seen := {}
	var duplicates: Array[String] = []
	for group in groups:
		for setting in group.get("settings", []):
			var id := String(setting.get("id", ""))
			if seen.has(id):
				duplicates.append(id)
			else:
				seen[id] = true
	assert_true(duplicates.is_empty(), "设置 id 不应重复: %s" % ", ".join(duplicates))


func test_英文译文反查当前语言() -> void:
	var manager = I18nScript.new()
	add_child_autofree(manager)
	manager.apply_language(manager.LANGUAGE_EN)
	var en_text: String = manager.t("语言")
	assert_eq(manager.retranslate(en_text), en_text, "英文下反查应保持英文")
	manager.apply_language(manager.LANGUAGE_JA)
	assert_eq(manager.retranslate(en_text), manager.t("语言"), "日文下应重译为日语")
	assert_eq(manager.retranslate("not a dictionary value"), "not a dictionary value", "未知文本应原样返回")


func test_三份词典键集合一致() -> void:
	var paths := {}
	for lang in ["en", "zh_TW", "ja"]:
		var path: String = "res://Resources/I18n/%s.json" % lang
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		assert_true(parsed is Dictionary, "词典应为 JSON 对象: " + path)
		paths[lang] = parsed
	var en_keys: Array = (paths["en"] as Dictionary).keys()
	en_keys.sort()
	for lang in ["zh_TW", "ja"]:
		var keys: Array = (paths[lang] as Dictionary).keys()
		keys.sort()
		assert_eq(keys, en_keys, "词典键集合应与英文一致: " + lang)

func test_三份词典译文非空且占位符与原文一致() -> void:
	var regex := RegEx.new()
	regex.compile("%(?:%|[-+0-9.#]*([sdif]))")
	for lang in ["en", "zh_TW", "ja"]:
		var path: String = "res://Resources/I18n/%s.json" % lang
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		assert_true(parsed is Dictionary, "词典应为 JSON 对象: " + path)
		var dict: Dictionary = parsed
		for key in dict:
			var value := str(dict[key])
			assert_false(value.strip_edges().is_empty(), "%s 译文不应为空: %s" % [lang, key])
			assert_eq(_placeholder_types(regex, str(key)), _placeholder_types(regex, value),
				"%s 占位符类型与数量应与原文一致: %s" % [lang, key])


func test_英文译文不含残留中文() -> void:
	var path := "res://Resources/I18n/en.json"
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	assert_true(parsed is Dictionary, "词典应为 JSON 对象: " + path)
	var dict: Dictionary = parsed
	for key in dict:
		var value := str(dict[key])
		if value in ["简体中文", "繁體中文", "日本語"]:
			continue
		var has_cjk := false
		for i in range(value.length()):
			var code := value.unicode_at(i)
			if code >= 0x4E00 and code <= 0x9FFF:
				has_cjk = true
				break
		assert_false(has_cjk, "英文译文不应残留中文: %s -> %s" % [key, value])


func _placeholder_types(regex: RegEx, text: String) -> Array:
	var types: Array = []
	for m in regex.search_all(text.replace("%%", "")):
		types.append(m.get_string(1))
	types.sort()
	return types
