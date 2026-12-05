extends "res://tests/helpers/base_test.gd"

## 「判定方式」这一项在三个地方各有一份声明，必须始终对齐：
##   1. `NoteJudger.JudgeMode` 枚举（判定实现）
##   2. `SettingGroupsData` 的选项列表（设置页显示，索引 = 枚举值）
##   3. `Resources/Config/config.ini` + `SettingsMapper`（默认值与持久化）
##
## 任何一处改动而另一处没跟上，都会表现为「设置页选了最临近但判定没变」或
## 「默认值悄悄变成最临近」——后者会直接改变所有老玩家的手感，属于必须锁死的行为。
##
## 放 integration/ 而不是 unit/：这里要读 res:// 下的真实配置文件，
## 验证的是跨模块（枚举 ↔ 设置表 ↔ 配置文件）的一致性，而不是单个函数。

const SETTING_ID := "judge_criteria"
## 已删除的旧版判定方式键名：**绝不能再出现在默认配置里**。
## 旧键的枚举语义与现在不同（旧 0=最临近、旧 3=先现先判），一旦复用，
## 老配置迁移会把旧值搬进来，让老玩家静默从「先现先判」变成「最临近」。
const LEGACY_SETTING_ID := "touch_judging_criteria"
const CONFIG_PATH := "res://Resources/Config/config.ini"

## 读取默认 config.ini 并解析成 {section: {key: value}}
func _load_default_config() -> Dictionary:
	assert_true(FileAccess.file_exists(CONFIG_PATH), "默认配置文件必须存在：%s" % CONFIG_PATH)
	var f := FileAccess.open(CONFIG_PATH, FileAccess.READ)
	assert_not_null(f, "默认配置文件必须可读")
	if f == null:
		return {}
	var parsed := IniParser.parse(f.get_as_text())
	f.close()
	return parsed


## 在设置表里找到本项的定义
func _find_setting_data() -> Dictionary:
	for group in SettingGroupsData.get_setting_groups():
		for setting in group.get("settings", []):
			if String(setting.get("id", "")) == SETTING_ID:
				return setting
	return {}


# ========== 枚举 ↔ 设置页选项 ==========

func test_设置页存在判定方式这一项() -> void:
	var data := _find_setting_data()
	assert_false(data.is_empty(), "设置表里必须有 %s（否则用户无法切换判定方式）" % SETTING_ID)
	assert_eq(String(data.get("type", "")), "TYPE_OPTION", "判定方式必须是下拉选项")


func test_选项数量与判定方式枚举一致() -> void:
	var data := _find_setting_data()
	if data.is_empty():
		return
	var options: Array = data.get("options", [])
	assert_eq(options.size(), NoteJudger.MAX_MODE + 1,
		"选项个数必须等于 JudgeMode 枚举个数（索引即枚举值），改枚举必须同步改设置表")


func test_选项顺序与枚举值对应() -> void:
	var data := _find_setting_data()
	if data.is_empty():
		return
	var options: Array = data.get("options", [])
	# NEAREST = 0
	assert_eq(String(options[0].get("text_zh", "")), "最临近", "索引 0 必须是「最临近」")
	assert_eq(String(options[0].get("text_en", "")), "Nearest", "索引 0 的英文名")
	# BEST_TIMING_FIFO = 1
	assert_eq(NoteJudger.JudgeMode.BEST_TIMING_FIFO, 1, "枚举值变了就要改这条断言与设置表")
	assert_string_contains(String(options[1].get("text_zh", "")), "先现先判",
		"索引 1 必须是当前默认的「最佳时机(先现先判)」")


func test_设置项说明写清默认值() -> void:
	var data := _find_setting_data()
	if data.is_empty():
		return
	var desc := String(data.get("description", ""))
	assert_string_contains(desc, "默认", "说明里应标出哪一项是默认，避免用户误以为换默认了")


# ========== 配置文件 ↔ 枚举默认值 ==========

func test_默认配置文件里判定方式是先现先判() -> void:
	var cfg := _load_default_config()
	assert_true(cfg.has("Performance"), "默认配置应有 [Performance] 段")
	var raw: Variant = cfg.get("Performance", {}).get(SETTING_ID, null)
	assert_not_null(raw, "config.ini 必须声明 %s，否则该项拿不到默认值" % SETTING_ID)
	assert_eq(int(raw), NoteJudger.DEFAULT_MODE,
		"config.ini 的默认值必须等于 NoteJudger.DEFAULT_MODE（默认必须仍是先现先判）")
	assert_eq(int(raw), NoteJudger.JudgeMode.BEST_TIMING_FIFO,
		"显式锁一次：默认 = 先现先判，不是最临近")


# ========== SettingsMapper 映射 ==========

func test_映射表登记了判定方式且为整型() -> void:
	assert_true(SettingsMapper.mappings.has(SETTING_ID), "SettingsMapper 必须登记 %s" % SETTING_ID)
	if not SettingsMapper.mappings.has(SETTING_ID):
		return
	var m: Dictionary = SettingsMapper.mappings[SETTING_ID]
	assert_eq(String(m.get("key", "")), SETTING_ID, "映射的 ini key 应与设置项 id 一致")
	assert_eq(String(m.get("value_type", "")), "int", "判定方式是选项索引，必须按 int 存取")


func test_ini_转设置字典后拿到的是索引字符串() -> void:
	var cfg := _load_default_config()
	var settings := SettingsMapper.ini_to_settings(cfg)
	assert_true(settings.has(SETTING_ID), "ini_to_settings 应输出该设置项")
	if not settings.has(SETTING_ID):
		return
	assert_eq(str(settings[SETTING_ID]), str(NoteJudger.DEFAULT_MODE),
		"设置页拿到的初始值应是默认索引（字符串形式），下拉框据此选中默认项")


# ========== 旧键名必须彻底消失（防止老配置迁移搬入失效的旧枚举值）==========

func test_默认配置不再声明旧判定方式键() -> void:
	var cfg := _load_default_config()
	var found := ""
	for section in cfg.keys():
		if cfg[section] is Dictionary and cfg[section].has(LEGACY_SETTING_ID):
			found = String(section)
			break
	assert_eq(found, "",
		"config.ini 不得再声明 %s（旧枚举语义已变，复用会让老玩家的判定方式被静默改写）" % LEGACY_SETTING_ID)


func test_映射表与设置表都不再引用旧判定方式键() -> void:
	assert_false(SettingsMapper.mappings.has(LEGACY_SETTING_ID),
		"SettingsMapper 不应再登记 %s" % LEGACY_SETTING_ID)
	for group in SettingGroupsData.get_setting_groups():
		for setting in group.get("settings", []):
			assert_ne(String(setting.get("id", "")), LEGACY_SETTING_ID,
				"设置表不应再出现 %s" % LEGACY_SETTING_ID)


func test_代码里不再读写旧判定方式键() -> void:
	# FlowArea 是唯一读写该键的地方，直接查源码文本，避免"改了设置表忘了改读取路径"
	var path := "res://UI/Views/PlayView/FlowArea.gd"
	assert_true(FileAccess.file_exists(path), "FlowArea.gd 必须存在")
	var f := FileAccess.open(path, FileAccess.READ)
	assert_not_null(f, "FlowArea.gd 必须可读")
	if f == null:
		return
	var src := f.get_as_text()
	f.close()
	assert_false(src.contains(LEGACY_SETTING_ID),
		"FlowArea.gd 不得再出现 %s（读取/热更新都应走 %s）" % [LEGACY_SETTING_ID, SETTING_ID])
