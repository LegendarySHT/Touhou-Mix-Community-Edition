class_name ScoreDetailPage
extends Control

## 成绩详情页（PopupWindow 第 11 页）
##
## 数据来源：排行榜条目 / 本地最佳成绩字典（camelCase）。已有字段：
##   id, rank(评级), totalScore, pp, maxCombo, accuracy(0~1),
##   perfectCount/greatCount/goodCount/badCount/missCount,
##   displayName, username, avatarUrl；本地记录另带 timestamp / playDurationMs /
##   earlyCount / lateCount。
## 可选扩展字段（后端或上传侧接入后自动展示，兼容 snake_case / camelCase）：
##   玩家：platform|devicePlatform,
##         totalPp|playerPp（等级缺失时按 floor(sqrt(totalPp)) 推导）, level|playerLevel
##   成绩：totalNotes, earlyCount, lateCount, playDurationMs,
##         uploadedAt|playedAt|createdAt|timestamp,
##         timingMeanMs, timingStddevMs, timingOffsetCount, timingHistogram, perfectTimingCounts,
##         accuracyHistory|accuracy_history（[{timeMs, accuracy}]，accuracy 为 0~1 比例或百分数；
##         也支持 [[timeSec, accuracy], ...] 简写，至少 2 个点）
##   配置：configSnapshot | config | chartConfig | playConfig（字典，键同 config.ini，
##         也支持直接平铺在成绩记录顶层）
##   回放：hasReplay | replayUrl；后端回放元数据经 set_replay_meta 注入后展示
## 举报 / 查看回放 / 查看个人信息 通过 PopupWindow 的 score_*_requested 信号接入。

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const StoreIconsLib := preload("res://UI/Views/StoreView/StoreIcons.gd")
const JudgeDistributionBarScript := preload("res://UI/Views/ScoreView/JudgeDistributionBar.gd")
const MeterBarScript := preload("res://UI/Views/ScoreView/MeterBar.gd")
const TimingDistributionChartScript := preload("res://UI/Views/ScoreView/TimingDistributionChart.gd")
const AccuracyHistoryChartScript := preload("res://UI/Views/ScoreView/AccuracyHistoryChart.gd")

signal report_requested(record: Dictionary)
signal replay_requested(record: Dictionary)
signal profile_requested(record: Dictionary)
## 查看该成绩对应的谱面（由宿主切换到谱面详情）
signal chart_requested(record: Dictionary)

const DEFAULT_AVATAR := preload("res://Resources/icon/NoAvatar.jpg")
const DIFFICULTY_NAMES: Array[String] = ["Easy", "Normal", "Hard", "Lunatic", "Custom"]
const JUDGE_KEYS: Array[String] = ["perfectCount", "greatCount", "goodCount", "badCount", "missCount"]
const JUDGE_NAMES: Array[String] = ["Perfect", "Great", "Good", "Bad", "Miss"]
const JUDGE_COLORS: Array[Color] = [
	Color("#FF50FD"),  # Perfect
	Color("#FF7600"),  # Great
	Color("#0AE000"),  # Good
	Color("#1CB0FF"),  # Bad
	Color("#DC3450"),  # Miss
]
const NOT_PROVIDED := "未提供"
## 回放未记录该字段（仅在回放/接口确实不保存时使用，避免与普通缺省混淆）
const NOT_RECORDED := "回放未记录"
const TIMING_HISTOGRAM_BINS := 12
const PERFECT_BIN_COUNT := 5

## 回放校验状态中文映射（未知值原样显示）
const VERIFY_STATUS_NAMES: Dictionary = {
	"verified": "已校验",
	"pending": "待校验",
	"mismatch": "校验不一致",
	"unsupported": "不支持校验",
	"error": "校验出错",
}

## 配置键中文标签：配置页与回放生成配置共用
const CONFIG_KEY_LABELS: Dictionary = {
	"keyboard_mode": "输入模式",
	"difficulty": "难度",
	"lane_count": "触屏轨道数",
	"keyboard_lane_count": "键盘轨道数",
	"keyboard_mode_keys": "键盘键位",
	"block_size": "音符方块大小",
	"long_block_length_scaling": "长条长度缩放",
	"long_block_max_time": "长条时间上限",
	"max_block_coalesce_time": "音符生成密度上限",
	"max_simultaneous_blocks": "最大并排下落音符",
	"min_block_spacing": "最小横向音符间距",
	"instant_block_max_time": "生成滑块最大时间",
	"short_block_max_time": "生成短块最大时间",
	"min_tap_interval": "连点最小时间间隔",
	"min_touch_cooldown_time": "最小点击冷却时间",
	"max_touch_move_speed": "手指最大移动速度",
	"generate_short_connect": "连接并排点块",
	"generate_instant_connect": "连接上下相邻滑块",
	"instant_connect_max_time": "被连接音符最大时间差",
	"hand_model_enabled": "触屏手势模型",
	"screen_width": "基准屏幕宽度",
	# 回放生成配置中的别名键
	"density_cap_per_sec": "音符生成密度上限",
	"instant_block_threshold": "生成滑块最大时间",
	"short_block_threshold": "生成短块最大时间",
	"cooldown_seconds": "最小点击冷却时间",
	"max_touch_move_velocity": "手指最大移动速度",
	"max_touch_count": "最大并排下落音符",
	"max_instant_connect_seconds": "被连接音符最大时间差",
	"key_width": "音符方块大小",
	"long_max_time": "长条时间上限",
	"long_length_scaling": "长条长度缩放",
	"enabled_indices": "启用音符索引",
	"enabledIndices": "启用音符索引",
}

## 配置项别名：兼容 config.ini 键、KeySequenceManager 运行时字段与 camelCase
const CONFIG_ALIASES: Dictionary = {
	"difficulty": ["difficulty", "difficultyId", "difficulty_id"],
	"keyboard_mode": ["keyboard_mode", "keyboardMode"],
	"lane_count": ["lane_count", "laneCount"],
	"keyboard_lane_count": ["keyboard_lane_count", "keyboardLaneCount", "keyboard_mode_lane_count", "keyboardModeLaneCount"],
	"keyboard_mode_keys": ["keyboard_mode_keys", "keyboardModeKeys"],
	"block_size": ["block_size", "blockSize", "key_width", "keyWidth"],
	"long_block_length_scaling": ["long_block_length_scaling", "longBlockLengthScaling", "long_length_scaling", "longLengthScaling"],
	"long_block_max_time": ["long_block_max_time", "longBlockMaxTime", "long_max_time", "longMaxTime"],
	"max_block_coalesce_time": ["max_block_coalesce_time", "maxBlockCoalesceTime", "density_cap_per_sec", "densityCapPerSec"],
	"max_simultaneous_blocks": ["max_simultaneous_blocks", "maxSimultaneousBlocks", "max_touch_count", "maxTouchCount"],
	"min_block_spacing": ["min_block_spacing", "minBlockSpacing"],
	"instant_block_max_time": ["instant_block_max_time", "instantBlockMaxTime", "instant_block_threshold", "instantBlockThreshold"],
	"short_block_max_time": ["short_block_max_time", "shortBlockMaxTime", "short_block_threshold", "shortBlockThreshold"],
	"min_tap_interval": ["min_tap_interval", "minTapInterval"],
	"min_touch_cooldown_time": ["min_touch_cooldown_time", "minTouchCooldownTime", "cooldown_seconds", "cooldownSeconds"],
	"max_touch_move_speed": ["max_touch_move_speed", "maxTouchMoveSpeed", "max_touch_move_velocity", "maxTouchMoveVelocity"],
	"generate_short_connect": ["generate_short_connect", "generateShortConnect"],
	"generate_instant_connect": ["generate_instant_connect", "generateInstantConnect"],
	"instant_connect_max_time": ["instant_connect_max_time", "instantConnectMaxTime", "max_instant_connect_seconds", "maxInstantConnectSeconds"],
	"hand_model_enabled": ["hand_model_enabled", "handModelEnabled"],
	"screen_width": ["screen_width", "screenWidth"],
	"note_fall_time": ["note_fall_time", "noteFallTime"],
	"note_fall_mode": ["note_fall_mode", "noteFallMode"],
	"note_fall_speed_after_judge_multiplier": [
		"note_fall_speed_after_judge_multiplier", "noteFallSpeedAfterJudgeMultiplier"],
	"judge_criteria": ["judge_criteria", "judgeCriteria"],
	"judge_window_ms": ["judge_window_ms", "judgeWindowMs"],
	"judge_invalid_timing": ["judge_invalid_timing", "judgeInvalidTiming"],
	"check_instant_blocks_when_finger_up": [
		"check_instant_blocks_when_finger_up", "checkSlideWhenFingerUp"],
	"only_perfect_instant_blocks_before_judge": [
		"only_perfect_instant_blocks_before_judge", "onlyPerfectSlides"],
	"judge_line_position": ["judge_line_position", "judgeLinePosition"],
	"long_connect_center": ["long_connect_center", "longConnectCenter"],
	"perfect_time": ["perfect_time", "perfectTime"],
	"great_time": ["great_time", "greatTime"],
	"good_time": ["good_time", "goodTime"],
	"bad_time": ["bad_time", "badTime"],
	"note_visual_width": ["note_visual_width", "noteVisualWidth"],
	"note_judge_width": ["note_judge_width", "noteJudgeWidth"],
}

## 轨道启用配置：随配置快照返回或放在成绩记录顶层即可展示
const TRACK_CONFIG_KEYS: Array[String] = [
	"selected_track_configs", "selectedTrackConfigs", "enabled_track_configs",
	"enabledTrackConfigs", "enabled_tracks", "enabledTracks", "enabled_indices",
	"enabledIndices", "track_configs", "trackConfigs",
]
const TRACK_INIT_KEYS: Array[String] = [
	"_track_config_initialized", "trackConfigInitialized", "track_config_initialized",
]

var _record: Dictionary = {}
var _config: Dictionary = {}
## 当前选中的页内标签页：0 成绩数据 / 1 用户配置 / 2 更多信息
var _selected_tab: int = 0
var _avatar_version: int = 0
var _tab_group: ButtonGroup = null
## 需要随主题刷新颜色的卡片（PlayerCard 与动态生成的卡片）
var _cards: Array[PanelContainer] = []
## 使用语义强调色（cyan / pink / violet）的动态标签
var _tone_labels: Array[Dictionary] = []
## 判定色动态标签：{ label, color }
var _judge_color_labels: Array[Dictionary] = []
## 后端回放元数据（空字典表示无回放元数据）
var _replay_meta: Dictionary = {}
## 回放元数据状态：idle / loading / available / not_found / error
var _replay_meta_state: String = ""
## 回放元数据状态附带的提示文本（失败原因等）
var _replay_meta_hint: String = ""
## 回放元数据请求代次：异步返回时用于丢弃过期结果
var _meta_request_gen: int = 0
## 「回放数据」行的值标签（只更新文本，不重建页面）
var _replay_row_value: Label = null
## 回放元数据动态追加的卡片（更新时只替换这两张）
var _replay_meta_config_card: PanelContainer = null
var _replay_meta_extra_card: PanelContainer = null
## 由回放模拟计算的成绩统计（准度曲线与时间偏移），并入读数容器
var _replay_stats: Dictionary = {}
## 回放统计状态：空字符串（未请求或已就绪）/ loading / unavailable
var _replay_stats_state: String = ""
## 配置页当前是否使用回放 generation 作为配置来源
var _config_uses_generation: bool = false


func _ready() -> void:
	_tab_group = ButtonGroup.new()
	var tabs: Array[Button] = [%StatsTab, %ConfigTab, %ExtraTab]
	for i in range(tabs.size()):
		var btn := tabs[i]
		btn.button_group = _tab_group
		btn.toggled.connect(_on_tab_toggled.bind(i))
	%StatsTab.button_pressed = true
	%ChartBtn.pressed.connect(_on_chart_pressed)
	%ProfileBtn.pressed.connect(_on_profile_pressed)
	%ReplayBtn.pressed.connect(_on_replay_pressed)
	%ReportBtn.pressed.connect(_on_report_pressed)
	%Avatar.texture = DEFAULT_AVATAR
	_cards.append(%PlayerCard)
	_select_tab(0)
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()


func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)


func apply_theme() -> void:
	for card in _cards:
		if not is_instance_valid(card):
			continue
		var sb := card.get_theme_stylebox("panel") as StyleBoxFlat
		if sb != null:
			_apply_card_style(sb)
	for entry in _tone_labels:
		var tone_lbl := entry.get("label") as Label
		if tone_lbl != null and is_instance_valid(tone_lbl):
			tone_lbl.add_theme_color_override("font_color",
				GlassStyle.accent_text(str(entry.get("tone", "violet"))))
	var is_light := GlassStyle.is_light()
	for entry in _judge_color_labels:
		var judge_lbl := entry.get("label") as Label
		if judge_lbl == null or not is_instance_valid(judge_lbl):
			continue
		var base: Color = entry.get("color", Color.WHITE)
		judge_lbl.add_theme_color_override("font_color",
			base.darkened(0.32) if is_light else base)
	if %Avatar.texture == null:
		%Avatar.texture = DEFAULT_AVATAR


## 打开一条成绩前填充页面（由 PopupWindow.show_score_detail 调用）
func setup(record: Dictionary) -> void:
	_record = record.duplicate(true)
	_avatar_version += 1
	_config = _extract_config(_record)
	_replay_stats = {}
	_replay_stats_state = ""
	_config_uses_generation = false
	_cards = [%PlayerCard]
	_tone_labels.clear()
	_judge_color_labels.clear()
	_reset_replay_meta()
	_fill_player_card()
	_build_stats_pane()
	_build_config_pane()
	_build_extra_pane()
	_update_action_hint()
	_select_tab(0)
	apply_theme()


## 重置回放元数据状态；成绩记录自身带 replayMeta 时直接采用
func _reset_replay_meta() -> void:
	_meta_request_gen += 1
	_replay_meta = {}
	_replay_meta_hint = ""
	_replay_meta_state = ""
	_replay_row_value = null
	_replay_meta_config_card = null
	_replay_meta_extra_card = null
	if _is_local_best():
		return
	var embedded_raw := _record_value(["replayMeta", "replay_meta"])
	if embedded_raw["found"] and embedded_raw["value"] is Dictionary:
		var embedded: Dictionary = embedded_raw["value"]
		if not embedded.is_empty():
			_replay_meta = embedded.duplicate(true)
			_replay_meta_state = "available"


## 注入后端回放元数据；空字典视为无回放
func set_replay_meta(meta: Dictionary) -> void:
	if meta.is_empty():
		set_replay_meta_state("not_found")
		return
	_replay_meta = meta.duplicate(true)
	_replay_meta_state = "available"
	_replay_meta_hint = ""
	_refresh_replay_meta_views()


## 设置回放元数据状态（idle / loading / available / not_found / error），只更新回放相关区域
func set_replay_meta_state(state: String, hint: String = "") -> void:
	if state != "available":
		_replay_meta = {}
	_replay_meta_state = state
	_replay_meta_hint = hint
	_refresh_replay_meta_views()


## 供 PopupWindow 判断异步回放元数据结果是否仍对应当前打开的成绩
func get_meta_request_gen() -> int:
	return _meta_request_gen


## 当前打开的是否为本地最佳成绩记录
func is_local_best_record() -> bool:
	return _is_local_best()


## 当前成绩记录是否已带有回放元数据（记录内置或已注入）
func has_replay_meta() -> bool:
	return not _replay_meta.is_empty()


## 当前成绩是否需要从回放补算准度曲线与时间偏移统计
func needs_replay_stats() -> bool:
	if _is_local_best() or not _replay_stats.is_empty():
		return false
	var acc_ok: bool = not _accuracy_history()["points"].is_empty()
	var timing_ok: bool = _record_float_opt(["timingMeanMs", "timing_mean_ms"])["found"] \
		and _histogram_has_data(_timing_histogram())
	return not (acc_ok and timing_ok)


## 设置回放统计加载状态（loading / unavailable / 空字符串清除），只刷新成绩数据页
func set_replay_stats_state(state: String) -> void:
	if _replay_stats_state == state:
		return
	_replay_stats_state = state
	_refresh_stats_pane()


## 注入由回放模拟得到的统计（准度曲线、时间偏移分布），并刷新依赖回放头的成绩数据/谱面配置/更多信息各页
func apply_replay_stats(stats: Dictionary) -> void:
	_replay_stats = stats.duplicate(true) if not stats.is_empty() else {}
	_replay_stats_state = ""
	var scroll_value: int = %Scroll.scroll_vertical
	_build_stats_pane()
	_build_config_pane()
	_build_extra_pane()
	_refresh_player_header_texts()
	if is_inside_tree():
		await get_tree().process_frame
		if is_instance_valid(%Scroll):
			%Scroll.scroll_vertical = scroll_value


## 注入公开玩家资料/统计（成绩详情页打开时由宿主补全头像、昵称、简介与总 PP）
func apply_player_profile(profile: Dictionary, stats: Dictionary = {}) -> void:
	if profile.is_empty() and stats.is_empty():
		return
	if not profile.is_empty():
		_apply_profile_fields(profile)
	if not stats.is_empty():
		_apply_stats_fields(stats)
	_avatar_version += 1
	_fill_player_card()
	var scroll_value: int = %Scroll.scroll_vertical
	_build_extra_pane()
	if is_inside_tree():
		await get_tree().process_frame
		if is_instance_valid(%Scroll):
			%Scroll.scroll_vertical = scroll_value


## 把公开资料字段合并进当前成绩记录
func _apply_profile_fields(profile: Dictionary) -> void:
	var display_name := _first_non_null_text(profile, ["displayName", "display_name"])
	if not display_name.is_empty():
		_record["displayName"] = display_name
	var username := _first_non_null_text(profile, ["username", "userName"])
	if not username.is_empty():
		_record["username"] = username
	if profile.has("bio") and profile["bio"] != null:
		var bio_text := str(profile["bio"]).strip_edges()
		_record["bio"] = "" if bio_text == "<null>" else bio_text
	elif profile.has("signature") and profile["signature"] != null:
		var sig_text := str(profile["signature"]).strip_edges()
		_record["bio"] = "" if sig_text == "<null>" else sig_text
	var avatar_url := _first_non_null_text(profile, ["avatarUrl", "avatar_url"])
	if not avatar_url.is_empty():
		_record["avatarUrl"] = avatar_url


## 把公开玩家统计中的总 PP 合并进当前成绩记录（等级由 _player_subline_text 按 sqrt 推导）
func _apply_stats_fields(stats: Dictionary) -> void:
	var total_pp_raw := _find_numeric_field(stats, [
		"totalPp", "totalPP", "total_pp", "pp", "playerPp", "player_pp",
	])
	if total_pp_raw["found"]:
		_record["totalPp"] = float(total_pp_raw["value"])


func _first_non_null_text(source: Dictionary, keys: Array) -> String:
	for key in keys:
		if not source.has(key) or source[key] == null:
			continue
		var text := str(source[key]).strip_edges()
		if not text.is_empty() and text != "<null>":
			return text
	return ""


func _find_numeric_field(source: Dictionary, keys: Array) -> Dictionary:
	for key in keys:
		if not source.has(key) or source[key] == null:
			continue
		var value := _to_float(source[key])
		if not is_nan(value):
			return {"found": true, "value": value}
	return {"found": false, "value": 0.0}


## 仅刷新顶部玩家卡片中的文本行（不重载头像）
func _refresh_player_header_texts() -> void:
	%HandleLabel.text = _player_subline_text()
	%MetaLabel.text = _meta_text()


## 重建成绩数据页与配置页（加载状态变化会影响配置页的音轨配置提示）并保持滚动位置
func _refresh_stats_pane() -> void:
	var scroll_value: int = %Scroll.scroll_vertical
	_build_stats_pane()
	_build_config_pane()
	if is_inside_tree():
		await get_tree().process_frame
		if is_instance_valid(%Scroll):
			%Scroll.scroll_vertical = scroll_value


## 在当前页底部提示行显示操作结果（供 PopupWindow 在未接入后端时反馈）
func show_hint(text: String) -> void:
	%HandleHint.text = text if not text.is_empty() else _default_hint()


# ── 页签切换 ──────────────────────────────────────────

func _on_tab_toggled(pressed: bool, index: int) -> void:
	if not pressed:
		return
	_select_tab(index)


func _select_tab(index: int) -> void:
	_selected_tab = clampi(index, 0, 2)
	%StatsPane.visible = _selected_tab == 0
	%ConfigPane.visible = _selected_tab == 1
	%ExtraPane.visible = _selected_tab == 2
	var buttons: Array[Button] = [%StatsTab, %ConfigTab, %ExtraTab]
	for i in range(buttons.size()):
		var btn := buttons[i]
		if btn.button_pressed != (i == _selected_tab):
			btn.set_pressed_no_signal(i == _selected_tab)
	%Scroll.scroll_vertical = 0


# ── 顶部玩家卡片 ──────────────────────────────────────

func _fill_player_card() -> void:
	%Avatar.texture = DEFAULT_AVATAR
	var display_name := _display_name()
	if %NameLabel.has_method("set_scroll_text"):
		%NameLabel.call("set_scroll_text", display_name)
	else:
		%NameLabel.text = display_name
	%HandleLabel.text = _player_subline_text()
	%MetaLabel.text = _meta_text()

	var score_raw := _record_int_opt(["totalScore", "total_score", "score"])
	%ScoreLabel.text = StoreIconsLib.format_score(int(score_raw["value"])) if score_raw["found"] else "—"
	%AccLabel.text = _accuracy_text()
	var rank_keys: Array = ["_leaderboard_rank", "leaderboardRank", "rankPosition", "position"]
	var rank_pos_raw := _record_int_opt(rank_keys)
	if rank_pos_raw["found"] and int(rank_pos_raw["value"]) > 0:
		%RankLabel.text = "第 %d 名" % int(rank_pos_raw["value"])
		%RankLabel.visible = true
	elif _record_value(rank_keys)["found"]:
		%RankLabel.text = "未上榜"
		%RankLabel.visible = true
	else:
		# 游玩记录等数据源不带名次字段，隐藏而非显示占位横线
		%RankLabel.text = ""
		%RankLabel.visible = false
	var pp_raw := _record_float_opt(["pp", "performancePoint", "performance_point"])
	%PpLabel.text = "%.2f pp" % float(pp_raw["value"]) if pp_raw["found"] else "—"
	%GradeLabel.text = _record_str_or_missing(["rank", "grade"])
	_load_avatar()


func _display_name() -> String:
	if _is_local_best():
		return "本机最佳成绩"
	return _pick_str(["displayName", "display_name", "nickname", "username"], "Anonymous")


func _player_subline_text() -> String:
	if _is_local_best():
		return "离线本地记录"
	var level_raw := _record_int_opt(["level", "playerLevel", "userLevel"])
	var total_pp_raw := _record_float_opt([
		"totalPp", "totalPP", "total_pp", "playerPp", "player_pp", "playerTotalPp",
	])
	var level := -1
	if level_raw["found"]:
		level = int(level_raw["value"])
	elif total_pp_raw["found"]:
		level = int(floor(sqrt(max(0.0, float(total_pp_raw["value"])))))
	var parts: Array[String] = []
	if level >= 0:
		parts.append("Lv.%d" % level)
	if total_pp_raw["found"]:
		parts.append("总 PP %.2f" % float(total_pp_raw["value"]))
	return " · ".join(parts) if not parts.is_empty() else "总 PP 与等级未提供"


func _meta_text() -> String:
	var parts: Array[String] = []
	var platform := _platform_text()
	if platform != NOT_PROVIDED:
		parts.append(platform)
	var time_text := _time_text()
	if time_text != NOT_PROVIDED:
		parts.append("%s %s" % [_time_caption(), time_text])
	return " · ".join(parts) if not parts.is_empty() else "设备平台与上传时间未提供"


func _load_avatar() -> void:
	var avatar := _pick_str(["avatarUrl", "avatar_url", "avatar"], "")
	if avatar.is_empty():
		return
	var url := avatar
	if not (url.begins_with("http://") or url.begins_with("https://")):
		if ServiceHub.net == null or str(ServiceHub.net.server_url).is_empty():
			return
		url = "%s%s" % [ServiceHub.net.server_url, url]
	var version := _avatar_version
	var on_loaded := func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or version != _avatar_version:
			return
		if tex != null:
			%Avatar.texture = tex
	HttpImageLoader.load_cached(url, self, on_loaded)
	if ServiceHub.net != null and ServiceHub.net.is_online:
		HttpImageLoader.load(url, self, on_loaded)


func _accuracy_text() -> String:
	var raw := _record_float_opt(["accuracy"])
	if not raw["found"]:
		return "—"
	var acc := float(raw["value"])
	var pct := acc * 100.0 if acc <= 1.5 else acc
	return "%.2f%%" % pct


# ── 成绩数据页 ────────────────────────────────────────

func _build_stats_pane() -> void:
	_clear_container(%StatsPane)
	var counts := _judge_counts()
	var has_counts := _has_judge_data()
	var perfect_bins := _perfect_bins()

	var judge_section := _make_section_card("判定明细", "Perfect 细分仅在上传数据包含分档时显示")
	%StatsPane.add_child(judge_section["card"])
	var judge_body: VBoxContainer = judge_section["body"]

	var chips := HBoxContainer.new()
	chips.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chips.add_theme_constant_override("separation", 10)
	for i in range(JUDGE_NAMES.size()):
		var chip := _make_card(10.0, 8.0)
		chip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var chip_box := VBoxContainer.new()
		chip_box.add_theme_constant_override("separation", 2)
		var name_lbl := _make_label(JUDGE_NAMES[i], 13)
		name_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		var val_lbl := _make_label(str(counts[i]) if has_counts else "—", 30)
		val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		chip_box.add_child(name_lbl)
		chip_box.add_child(val_lbl)
		chip.add_child(chip_box)
		chips.add_child(chip)
		_judge_color_labels.append({"label": name_lbl, "color": JUDGE_COLORS[i]})
		_judge_color_labels.append({"label": val_lbl, "color": JUDGE_COLORS[i]})
	judge_body.add_child(chips)

	var dist_bar: Control = JudgeDistributionBarScript.new()
	dist_bar.custom_minimum_size = Vector2(0, 18)
	dist_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	judge_body.add_child(dist_bar)
	dist_bar.call("set_counts", counts, perfect_bins)

	judge_body.add_child(_make_metric_grid([
		["最大连击", _format_combo()],
		["总音符数", _format_total_notes()],
		["游玩耗时", _format_play_duration()],
		["偏移样本数", _format_timing_sample_count()],
	]))

	_append_accuracy_section()

	var timing_section := _make_section_card("时间偏移", "正值偏早（Early），负值偏迟（Late）")
	%StatsPane.add_child(timing_section["card"])
	var timing_body: VBoxContainer = timing_section["body"]

	var early_raw := _record_int_opt(["earlyCount", "early_count"])
	var late_raw := _record_int_opt(["lateCount", "late_count"])
	var split_row := HBoxContainer.new()
	split_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var early_lbl := _make_tone_label("EARLY %s" % (
		str(int(early_raw["value"])) if early_raw["found"] else "—"), 14, "cyan")
	var late_lbl := _make_tone_label("LATE %s" % (
		str(int(late_raw["value"])) if late_raw["found"] else "—"), 14, "pink")
	late_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	late_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	split_row.add_child(early_lbl)
	split_row.add_child(late_lbl)
	timing_body.add_child(split_row)

	if early_raw["found"] or late_raw["found"]:
		var meter: Control = MeterBarScript.new()
		meter.custom_minimum_size = Vector2(0, 12)
		meter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		timing_body.add_child(meter)
		meter.call("set_diverging",
			int(early_raw["value"]) if early_raw["found"] else 0,
			int(late_raw["value"]) if late_raw["found"] else 0)
	else:
		timing_body.add_child(_make_label("该成绩未附带 Early / Late 数据", 14, "muted"))

	timing_body.add_child(_make_metric_grid([
		["平均偏移", _format_timing_mean()],
		["偏移标准差", _format_timing_stddev()],
	], 2))

	var histogram := _timing_histogram()
	if _histogram_has_data(histogram):
		timing_body.add_child(_make_label("偏移分布（10ms 分档）", 14, "secondary"))
		var chart: Control = TimingDistributionChartScript.new()
		chart.custom_minimum_size = Vector2(0, 110)
		chart.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		timing_body.add_child(chart)
		chart.call("set_histogram", histogram)
	elif _replay_stats_state == "loading":
		timing_body.add_child(_make_label("正在从回放计算偏移分布…", 14, "muted"))
	else:
		timing_body.add_child(_make_label("该成绩未附带偏移分布数据", 14, "muted"))


func _append_accuracy_section() -> void:
	var section := _make_section_card("准度曲线", "准度随游玩时间的变化")
	%StatsPane.add_child(section["card"])
	var body: VBoxContainer = section["body"]
	var history := _accuracy_history()
	var points: Array = history["points"]
	if points.is_empty():
		var acc_hint := "该成绩未附带准度随时间变化数据。"
		if _replay_stats_state == "loading":
			acc_hint = "正在从回放计算准度曲线…"
		elif _replay_stats_state == "unavailable":
			acc_hint = "该成绩未附带准度数据，且无法从回放计算准度曲线。"
		body.add_child(_make_paragraph(acc_hint, 14, "muted"))
		return
	var chart: Control = AccuracyHistoryChartScript.new()
	chart.custom_minimum_size = Vector2(0, 240)
	chart.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(chart)
	chart.call("set_series", points, _play_duration_sec())


func _accuracy_history() -> Dictionary:
	var raw := _record_value([
		"accuracyHistory", "accuracy_history", "accuracyTimeline", "accuracy_timeline",
		"accuracyOverTime", "accuracy_over_time", "accuracyPoints", "accuracy_points",
	])
	if not raw["found"]:
		return {"points": []}
	var value = raw["value"]
	if value is Dictionary:
		var dict: Dictionary = value
		value = null
		for sub_key in ["points", "samples", "data", "history", "series"]:
			if dict.has(sub_key) and dict[sub_key] is Array:
				value = dict[sub_key]
				break
	if not (value is Array):
		return {"points": []}
	var points: Array[Vector2] = []
	for item in value:
		var point := _parse_accuracy_point(item)
		if point.x >= 0.0:
			points.append(point)
	if points.size() < 2:
		return {"points": []}
	points.sort_custom(func(a: Vector2, b: Vector2) -> bool:
		return a.x < b.x)
	return {"points": points}


## 解析单个准度曲线点：{timeMs|time|..., accuracy|acc|...} 或 [timeSec, accuracy]
## 非法数据返回 x < 0 的点
func _parse_accuracy_point(item: Variant) -> Vector2:
	if item is Dictionary:
		var d: Dictionary = item
		var time_sec := NAN
		for key in ["timeMs", "time_ms", "tMs", "t_ms", "offsetMs", "offset_ms"]:
			if d.has(key) and d[key] != null:
				var ms := _to_float(d[key])
				if not is_nan(ms):
					time_sec = ms / 1000.0
					break
		if is_nan(time_sec):
			for key in ["timeSec", "time_sec", "seconds", "second", "sec", "time", "t", "offsetSec", "offset_sec", "offset"]:
				if d.has(key) and d[key] != null:
					var sec := _to_float(d[key])
					if not is_nan(sec):
						time_sec = sec
						break
		if is_nan(time_sec):
			return Vector2(-1.0, -1.0)
		var acc_pct := NAN
		for key in ["accuracy", "acc", "value", "percent", "percentage", "accuracyPercent", "accuracy_percent"]:
			if d.has(key) and d[key] != null:
				var acc := _to_float(d[key])
				if not is_nan(acc):
					acc_pct = _accuracy_percent(acc)
					break
		if is_nan(acc_pct):
			return Vector2(-1.0, -1.0)
		return Vector2(maxf(time_sec, 0.0), clampf(acc_pct, 0.0, 100.0))
	if item is Array:
		var arr: Array = item
		if arr.size() < 2:
			return Vector2(-1.0, -1.0)
		var t := _to_float(arr[0])
		var a := _to_float(arr[1])
		if is_nan(t) or is_nan(a):
			return Vector2(-1.0, -1.0)
		return Vector2(maxf(t, 0.0), clampf(_accuracy_percent(a), 0.0, 100.0))
	return Vector2(-1.0, -1.0)


func _accuracy_percent(raw: float) -> float:
	return raw * 100.0 if raw <= 1.5 else raw


func _play_duration_sec() -> float:
	var raw := _record_float_opt(["playDurationMs", "play_duration_ms"])
	if raw["found"] and float(raw["value"]) > 0.0:
		return float(raw["value"]) / 1000.0
	return 0.0


func _judge_count(index: int) -> Dictionary:
	var camel := JUDGE_KEYS[index]
	var raw := _record_value([camel, camel.to_snake_case()])
	if raw["found"]:
		var v := _to_float(raw["value"])
		if not is_nan(v):
			return {"found": true, "value": int(round(v))}
	var judge_name := JUDGE_NAMES[index]
	for container in _record_containers():
		for counts_key in ["judgeCounts", "judge_counts", "counts"]:
			var counts_dict = container.get(counts_key)
			if not (counts_dict is Dictionary):
				continue
			for alias in [judge_name, judge_name.to_lower()]:
				if counts_dict.has(alias) and counts_dict[alias] != null:
					var v2 := _to_float(counts_dict[alias])
					if not is_nan(v2):
						return {"found": true, "value": int(round(v2))}
	return {"found": false, "value": 0}


func _judge_counts() -> PackedInt32Array:
	var out := PackedInt32Array([0, 0, 0, 0, 0])
	for i in range(JUDGE_NAMES.size()):
		out[i] = int(_judge_count(i)["value"])
	return out


func _has_judge_data() -> bool:
	for i in range(JUDGE_NAMES.size()):
		if _judge_count(i)["found"]:
			return true
	return false


func _perfect_bins() -> PackedInt32Array:
	var raw := _record_value(["perfectTimingCounts", "perfect_timing_counts"])
	if not raw["found"]:
		return PackedInt32Array()
	var src = raw["value"]
	if not (src is Array or src is PackedInt32Array):
		return PackedInt32Array()
	if src.size() != PERFECT_BIN_COUNT:
		return PackedInt32Array()
	var out := PackedInt32Array([0, 0, 0, 0, 0])
	for i in range(PERFECT_BIN_COUNT):
		out[i] = maxi(0, int(round(_to_float(src[i])))) if not is_nan(_to_float(src[i])) else 0
	return out


func _timing_histogram() -> PackedInt32Array:
	var raw := _record_value(["timingHistogram", "timing_histogram"])
	if not raw["found"]:
		return PackedInt32Array()
	var src = raw["value"]
	if not (src is Array or src is PackedInt32Array):
		return PackedInt32Array()
	if src.size() != TIMING_HISTOGRAM_BINS:
		return PackedInt32Array()
	var out := PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	for i in range(TIMING_HISTOGRAM_BINS):
		var v := _to_float(src[i])
		out[i] = maxi(0, int(round(v))) if not is_nan(v) else 0
	return out


func _histogram_has_data(histogram: PackedInt32Array) -> bool:
	for v in histogram:
		if v > 0:
			return true
	return false


func _format_combo() -> String:
	var raw := _record_int_opt(["maxCombo", "max_combo"])
	return str(int(raw["value"])) if raw["found"] else NOT_PROVIDED


func _format_total_notes() -> String:
	var raw := _record_int_opt(["totalNotes", "total_notes"])
	if raw["found"]:
		return str(int(raw["value"]))
	if _has_judge_data():
		var total := 0
		for v in _judge_counts():
			total += v
		return str(total)
	return NOT_PROVIDED


func _format_play_duration() -> String:
	var raw := _record_float_opt(["playDurationMs", "play_duration_ms"])
	if not raw["found"]:
		return NOT_PROVIDED
	var ms := float(raw["value"])
	if ms <= 0.0:
		return NOT_PROVIDED
	var seconds := int(round(ms / 1000.0))
	var formatted := StoreIconsLib.format_duration(seconds)
	if formatted.is_empty():
		return "%.1f 秒" % (ms / 1000.0)
	return formatted


func _format_timing_sample_count() -> String:
	var raw := _record_int_opt(["timingOffsetCount", "timing_offset_count"])
	if raw["found"]:
		return str(int(raw["value"]))
	var early_raw := _record_int_opt(["earlyCount", "early_count"])
	var late_raw := _record_int_opt(["lateCount", "late_count"])
	if early_raw["found"] or late_raw["found"]:
		return str(int(early_raw["value"]) + int(late_raw["value"]))
	return NOT_PROVIDED


func _format_timing_mean() -> String:
	var raw := _record_float_opt(["timingMeanMs", "timing_mean_ms"])
	if not raw["found"]:
		return NOT_PROVIDED
	var v := float(raw["value"])
	return "0.00 ms" if absf(v) < 0.005 else "%+.2f ms" % v


func _format_timing_stddev() -> String:
	var raw := _record_float_opt(["timingStddevMs", "timing_stddev_ms"])
	if not raw["found"]:
		return NOT_PROVIDED
	return "%.2f ms" % float(raw["value"])


# ── 用户配置页 ────────────────────────────────────────

func _build_config_pane() -> void:
	_clear_container(%ConfigPane)
	_config_uses_generation = _config.is_empty() and not _generation_config().is_empty()
	var has_generation_source: bool = not _config.is_empty() or _config_uses_generation
	var has_track_data: bool = _track_raw(TRACK_CONFIG_KEYS)["found"] \
		or _track_raw(TRACK_INIT_KEYS)["found"]
	var other_rows: Array = _build_other_config_rows()
	if not has_generation_source and not has_track_data and other_rows.is_empty():
		var empty_section := _make_section_card("配置快照")
		%ConfigPane.add_child(empty_section["card"])
		var empty_body: VBoxContainer = empty_section["body"]
		var message := "该成绩未附带音符生成配置快照。"
		if _is_local_best():
			message = "本地离线成绩只保存成绩数据，未保存音符生成配置。"
		empty_body.add_child(_make_paragraph(message, 16))
		empty_body.add_child(_make_paragraph(
			"接入说明：成绩记录返回 configSnapshot（或 config / chartConfig）字段后，这里会自动展示难度、触屏/键盘轨道数与生成参数。",
			14, "muted"))
		_rebuild_replay_meta_config_section()
		return

	if has_generation_source:
		var snapshot_hint := "以下为成绩上传时的客户端快照，字段名与 config.ini 一致，可用于本地复现。"
		if _config_uses_generation:
			snapshot_hint = "成绩记录未附带配置快照，以下为回放头部记录的谱面生成配置。"
		%ConfigPane.add_child(_make_paragraph(snapshot_hint, 13, "muted"))

		var generation_section := _make_section_card("生成配置")
		%ConfigPane.add_child(generation_section["card"])
		var generation_body: VBoxContainer = generation_section["body"]
		var generation_rows: Array = [
			["输入模式", "keyboard_mode", _fmt_input_mode()],
		]
		# 难度仅在记录显式携带时展示，不使用生成参数反推
		if _cfg_raw("difficulty")["found"]:
			generation_rows.append(["难度", "difficulty", _fmt_difficulty()])
		generation_rows.append(["轨道数", _track_count_key_subtitle(), _fmt_effective_lanes()])
		var input_mode := _config_mode_keyboard()
		if input_mode == 1 or (input_mode < 0 and _cfg_raw("keyboard_mode_keys")["found"]):
			generation_rows.append(["键盘键位", "keyboard_mode_keys", _fmt_keyboard_keys()])
		generation_rows.append_array([
			["音符方块大小", "block_size", _fmt_block_size()],
			["长条长度缩放", "long_block_length_scaling", _fmt_long_scaling()],
			["长条时间上限", "long_block_max_time", _fmt_long_max_time()],
			["音符生成密度上限", "max_block_coalesce_time",
				_fmt_config_number("max_block_coalesce_time", "组/秒", true)],
			["最大并排下落音符", "max_simultaneous_blocks",
				_fmt_config_number("max_simultaneous_blocks", "", true)],
			["最小横向音符间距", "min_block_spacing",
				_fmt_config_number("min_block_spacing", "轨道")],
			["生成滑块最大时间", "instant_block_max_time",
				_fmt_config_number("instant_block_max_time", "s")],
			["生成短块最大时间", "short_block_max_time",
				_fmt_config_number("short_block_max_time", "s")],
			["连点最小时间间隔", "min_tap_interval",
				_fmt_config_number("min_tap_interval", "s")],
			["最小点击冷却时间", "min_touch_cooldown_time",
				_fmt_config_number("min_touch_cooldown_time", "s")],
			["手指最大移动速度", "max_touch_move_speed",
				_fmt_config_number("max_touch_move_speed", "px/s")],
			["连接并排点块", "generate_short_connect", _fmt_bool("generate_short_connect")],
			["连接上下相邻滑块", "generate_instant_connect", _fmt_bool("generate_instant_connect")],
			["被连接音符最大时间差", "instant_connect_max_time",
				_fmt_config_number("instant_connect_max_time", "s")],
			["触屏手势模型", "hand_model_enabled", _fmt_bool("hand_model_enabled")],
			["基准屏幕宽度", "screen_width", _fmt_config_number("screen_width", "px")],
		])
		_add_info_rows(generation_body, generation_rows, true)

	var show_track_section: bool = has_generation_source or has_track_data \
		or _replay_stats_state == "loading" or _replay_stats_state == "unavailable"
	if show_track_section:
		var track_section := _make_section_card("轨道配置")
		%ConfigPane.add_child(track_section["card"])
		var track_body: VBoxContainer = track_section["body"]
		_add_info_rows(track_body, [
			["启用的音轨与通道", "selected_track_configs", _track_config_text()],
		], true)

	if not other_rows.is_empty():
		var other_section := _make_section_card("其它配置", "回放记录的下落外观与判定参数")
		%ConfigPane.add_child(other_section["card"])
		var other_body: VBoxContainer = other_section["body"]
		_add_info_rows(other_body, other_rows, true)
	_rebuild_replay_meta_config_section()


## 其它配置行：仅追加有实际数据来源的字段，避免整页重复显示未提供
func _build_other_config_rows() -> Array:
	var rows: Array = []
	_append_other_config_row(rows, "下落模式", "note_fall_mode", _fmt_note_fall_mode())
	_append_other_config_row(rows, "下落时间", "note_fall_time", _fmt_note_fall_time())
	_append_other_config_row(rows, "下落速度倍率",
		"note_fall_speed_after_judge_multiplier", _fmt_fall_speed_multiplier())
	_append_other_config_row(rows, "判定方式", "judge_criteria", _fmt_judge_criteria())
	_append_other_config_row(rows, "判定有效区域", "judge_window_ms", _fmt_judge_window())
	_append_other_config_row(rows, "音符无效时机", "judge_invalid_timing",
		_fmt_judge_invalid_timing())
	if _has_judge_window_data():
		rows.append(["判定窗口", "perfect/great/good/bad_time", _fmt_judge_windows()])
	_append_other_config_row(rows, "判定线高度", "judge_line_position",
		_fmt_config_number("judge_line_position", "px"))
	_append_other_config_row(rows, "抬手时判定滑块", "check_instant_blocks_when_finger_up",
		_fmt_bool("check_instant_blocks_when_finger_up"))
	_append_other_config_row(rows, "仅判定完美滑块",
		"only_perfect_instant_blocks_before_judge",
		_fmt_bool("only_perfect_instant_blocks_before_judge"))
	_append_other_config_row(rows, "长条连接方式", "long_connect_center",
		_fmt_long_connect_mode())
	_append_other_config_row(rows, "音符视觉宽度", "note_visual_width",
		_fmt_px_int("note_visual_width"))
	_append_other_config_row(rows, "音符判定宽度", "note_judge_width",
		_fmt_px_int("note_judge_width"))
	return rows


func _append_other_config_row(rows: Array, title: String, canonical: String, value: String) -> void:
	if _cfg_raw(canonical)["found"]:
		rows.append([title, canonical, value])


func _extract_config(record: Dictionary) -> Dictionary:
	var candidates: Array[String] = [
		"configSnapshot", "config_snapshot", "config", "chartConfig",
		"chart_config", "playConfig", "play_config", "settings",
	]
	for key in candidates:
		var value = record.get(key)
		if value is Dictionary and not value.is_empty():
			return value
	for nested_key in ["score", "player", "chart"]:
		var nested = record.get(nested_key)
		if not (nested is Dictionary):
			continue
		for key in candidates:
			var value = nested.get(key)
			if value is Dictionary and not value.is_empty():
				return value
	# 顶层平铺兼容：后端若把配置字段直接合并进成绩记录也能读取
	var flat := {}
	for canonical in CONFIG_ALIASES.keys():
		for alias in CONFIG_ALIASES[canonical]:
			if record.has(alias) and record[alias] != null:
				flat[alias] = record[alias]
				break
	return flat


func _cfg_raw(canonical: String) -> Dictionary:
	var aliases: Array = CONFIG_ALIASES.get(canonical, [canonical])
	for alias in aliases:
		if _config.has(alias) and _config[alias] != null:
			return {"found": true, "value": _config[alias], "matched": alias}
	var generation := _generation_config()
	if not generation.is_empty():
		for alias in aliases:
			if generation.has(alias) and generation[alias] != null:
				return {"found": true, "value": generation[alias], "matched": alias}
	for alias in aliases:
		for container in _record_containers():
			if container.has(alias) and container[alias] != null:
				return {"found": true, "value": container[alias], "matched": alias}
	return {"found": false, "value": null, "matched": ""}


## 回放元数据中的生成配置快照（generation），无回放元数据时为空
func _generation_config() -> Dictionary:
	var gen_raw := _meta_value(_replay_meta, "generation")
	if not gen_raw["found"] or not (gen_raw["value"] is Dictionary):
		return {}
	var generation: Dictionary = gen_raw["value"]
	return generation if not generation.is_empty() else {}


func _track_raw(keys: Array) -> Dictionary:
	var containers: Array = [_config]
	containers.append_array(_record_containers())
	for container in containers:
		if not (container is Dictionary):
			continue
		for key in keys:
			if container.has(key) and container[key] != null:
				return {"found": true, "value": container[key], "matched": key}
	return {"found": false, "value": null, "matched": ""}


func _fmt_input_mode() -> String:
	var mode := _config_mode_keyboard()
	if mode == 1:
		return "键盘模式"
	if mode == 0:
		return "触屏模式"
	var raw := _cfg_raw("keyboard_mode")
	if raw["found"]:
		return str(raw["value"])
	return NOT_PROVIDED


func _config_mode_keyboard() -> int:
	var raw := _cfg_raw("keyboard_mode")
	if not raw["found"]:
		return -1
	var value = raw["value"]
	if value is bool:
		return 1 if value else 0
	if value is int or value is float:
		if is_equal_approx(float(value), 1.0):
			return 1
		if is_equal_approx(float(value), 0.0):
			return 0
		return -1
	var text := str(value).strip_edges().to_lower()
	if text in ["1", "true", "on", "yes", "keyboard", "键盘", "键盘模式"]:
		return 1
	if text in ["0", "false", "off", "no", "touch", "触屏", "触屏模式"]:
		return 0
	return -1


func _fmt_difficulty() -> String:
	var raw := _cfg_raw("difficulty")
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	var id := -1
	if value is int or value is float:
		id = int(round(float(value)))
	elif value is String and value.strip_edges().is_valid_int():
		id = value.strip_edges().to_int()
	if id >= 0 and id < DIFFICULTY_NAMES.size():
		return "%s（%d）" % [DIFFICULTY_NAMES[id], id]
	var text := str(value).strip_edges()
	return text if not text.is_empty() else NOT_PROVIDED


func _lane_count_raw() -> Dictionary:
	var raw := _cfg_raw("lane_count")
	if not raw["found"]:
		return {"found": false, "value": 0}
	var v := _to_float(raw["value"])
	if is_nan(v):
		return {"found": false, "value": 0}
	return {"found": true, "value": int(round(v))}


func _keyboard_lane_count_raw() -> Dictionary:
	var explicit := _cfg_raw("keyboard_lane_count")
	if explicit["found"]:
		var v := _to_float(explicit["value"])
		if not is_nan(v):
			return {"found": true, "value": int(round(v))}
	var keys_raw := _cfg_raw("keyboard_mode_keys")
	if keys_raw["found"]:
		var keys_text := str(keys_raw["value"]).strip_edges()
		if not keys_text.is_empty():
			var tokens := ConfigParser.parse_lane_bindings(keys_text)
			return {"found": true, "value": tokens.size()}
	# 回放头 judge.laneCount 记录的是生效轨道数；键盘模式下即键盘轨道数
	if _config_mode_keyboard() == 1:
		var effective := _record_int_opt([
			"effectiveLaneCount", "effective_lane_count", "judgeLaneCount",
		])
		if effective["found"]:
			return {"found": true, "value": int(effective["value"])}
	return {"found": false, "value": 0}


## 轨道数一行对应的配置键说明：按当前输入模式取实际生效的那一项
func _track_count_key_subtitle() -> String:
	return "keyboard_mode_keys" if _config_mode_keyboard() == 1 else "lane_count"


func _fmt_keyboard_keys() -> String:
	var raw := _cfg_raw("keyboard_mode_keys")
	if raw["found"]:
		var keys_text := str(raw["value"]).strip_edges()
		if not keys_text.is_empty():
			return keys_text
	var mode := _config_mode_keyboard()
	if mode == 1:
		return NOT_RECORDED
	if mode == 0:
		return "触屏模式不使用"
	return NOT_PROVIDED


## 有效轨道数：两种模式统一显示为同一行，优先用回放头记录的实际生效轨道数
func _fmt_effective_lanes() -> String:
	var mode := _config_mode_keyboard()
	var effective := _record_int_opt([
		"effectiveLaneCount", "effective_lane_count", "judgeLaneCount",
	])
	if effective["found"]:
		return "%d 轨" % int(effective["value"])
	if mode == 1:
		var kb := _keyboard_lane_count_raw()
		return "%d 轨" % int(kb["value"]) if kb["found"] else NOT_PROVIDED
	if mode == 0:
		var touch := _lane_count_raw()
		return "%d 轨" % int(touch["value"]) if touch["found"] else NOT_PROVIDED
	if _cfg_raw("keyboard_mode_keys")["found"]:
		var kb_fallback := _keyboard_lane_count_raw()
		if kb_fallback["found"]:
			return "%d 轨" % int(kb_fallback["value"])
	var lane_fallback := _lane_count_raw()
	if lane_fallback["found"]:
		return "%d 轨" % int(lane_fallback["value"])
	return NOT_PROVIDED


func _fmt_block_size() -> String:
	var raw := _cfg_raw("block_size")
	if not raw["found"]:
		return NOT_PROVIDED
	var v := _to_float(raw["value"])
	return _trim_number(v) if not is_nan(v) else str(raw["value"])


func _fmt_long_scaling() -> String:
	var raw := _cfg_raw("long_block_length_scaling")
	if not raw["found"]:
		return NOT_PROVIDED
	var v := _to_float(raw["value"])
	if is_nan(v):
		return str(raw["value"])
	if str(raw["matched"]) in ["long_length_scaling", "longLengthScaling"]:
		v *= 100.0
	return _trim_number(v) + "%"


func _fmt_long_max_time() -> String:
	var raw := _cfg_raw("long_block_max_time")
	if not raw["found"]:
		return NOT_PROVIDED
	var v := _to_float(raw["value"])
	if is_nan(v):
		return str(raw["value"])
	if v <= 0.0:
		return "0 s（不限制）"
	return "%s s" % _trim_number(v)


func _fmt_config_number(canonical: String, unit: String, zero_unlimited: bool = false) -> String:
	var raw := _cfg_raw(canonical)
	if not raw["found"]:
		return NOT_PROVIDED
	var v := _to_float(raw["value"])
	if is_nan(v):
		return str(raw["value"])
	var text := _trim_number(v)
	if not unit.is_empty():
		text += " " + unit
	if zero_unlimited and is_zero_approx(v):
		text += "（不限制）"
	return text


func _fmt_bool(canonical: String) -> String:
	var raw := _cfg_raw(canonical)
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	if value is bool:
		return "开启" if value else "关闭"
	if value is int or value is float:
		return "开启" if not is_zero_approx(float(value)) else "关闭"
	var text := str(value).strip_edges().to_lower()
	if text in ["1", "true", "on", "yes", "开启"]:
		return "开启"
	if text in ["0", "false", "off", "no", "关闭"]:
		return "关闭"
	return str(value)


func _fmt_note_fall_mode() -> String:
	var raw := _cfg_raw("note_fall_mode")
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	var mode := -1
	if value is int or value is float:
		mode = int(round(float(value)))
	elif value is String and str(value).strip_edges().is_valid_int():
		mode = str(value).strip_edges().to_int()
	match mode:
		0:
			return "匀速"
		1:
			return "加速下落"
		2:
			return "自定义"
		_:
			return str(value)


func _fmt_note_fall_time() -> String:
	var raw := _cfg_raw("note_fall_time")
	if not raw["found"]:
		return NOT_PROVIDED
	var value := _to_float(raw["value"])
	if is_nan(value):
		return str(raw["value"])
	return "%.2f s" % value


func _fmt_fall_speed_multiplier() -> String:
	var raw := _cfg_raw("note_fall_speed_after_judge_multiplier")
	if not raw["found"]:
		return NOT_PROVIDED
	var value := _to_float(raw["value"])
	if is_nan(value):
		return str(raw["value"])
	return "%.2f×" % value


func _cfg_option_int(canonical: String) -> int:
	var raw := _cfg_raw(canonical)
	if not raw["found"]:
		return -1
	var value := _to_float(raw["value"])
	if is_nan(value):
		return -1
	return int(round(value))


func _fmt_judge_criteria() -> String:
	var mode := _cfg_option_int("judge_criteria")
	if mode < 0:
		return NOT_PROVIDED
	match mode:
		0:
			return "最临近"
		1:
			return "最佳时机(先现先判)"
		_:
			return str(mode)


func _fmt_judge_window() -> String:
	var option := _cfg_option_int("judge_window_ms")
	if option < 0:
		return NOT_PROVIDED
	var options: Array[String] = ["垂直全幅", "1s", "500ms", "250ms"]
	if option < options.size():
		return options[option]
	return str(option)


func _fmt_judge_invalid_timing() -> String:
	var option := _cfg_option_int("judge_invalid_timing")
	if option < 0:
		return NOT_PROVIDED
	var options: Array[String] = ["立即", "Perfect后", "Great后", "Good后"]
	if option < options.size():
		return options[option]
	return str(option)


func _has_judge_window_data() -> bool:
	for key in ["perfect_time", "great_time", "good_time", "bad_time"]:
		if _cfg_raw(key)["found"]:
			return true
	return false


func _fmt_judge_windows() -> String:
	var parts: Array[String] = []
	for key in ["perfect_time", "great_time", "good_time", "bad_time"]:
		var raw := _cfg_raw(key)
		if not raw["found"]:
			parts.append("—")
			continue
		var value := _to_float(raw["value"])
		if is_nan(value):
			parts.append(str(raw["value"]))
			continue
		parts.append(str(int(round(value * 1000.0))))
	return "%s ms" % " / ".join(parts)


func _fmt_long_connect_mode() -> String:
	var raw := _cfg_raw("long_connect_center")
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	if value is bool:
		return "中心连接" if value else "边缘连接"
	if value is int or value is float:
		return "中心连接" if not is_zero_approx(float(value)) else "边缘连接"
	var text := str(value).strip_edges().to_lower()
	if text in ["1", "true", "on", "yes", "center", "中心", "中心连接"]:
		return "中心连接"
	if text in ["0", "false", "off", "no", "edge", "边缘", "边缘连接"]:
		return "边缘连接"
	return str(value)


func _fmt_px_int(canonical: String) -> String:
	var raw := _cfg_raw(canonical)
	if not raw["found"]:
		return NOT_PROVIDED
	var value := _to_float(raw["value"])
	if is_nan(value):
		return str(raw["value"])
	return "%d px" % int(round(value))


func _trim_number(v: float) -> String:
	if is_nan(v):
		return NOT_PROVIDED
	if is_equal_approx(v, roundf(v)):
		return str(int(roundf(v)))
	return String.num(v, 4)


func _track_config_text() -> String:
	var raw := _track_raw(TRACK_CONFIG_KEYS)
	if not raw["found"]:
		if _replay_stats_state == "loading":
			return "加载中…"
		if _replay_stats_state == "unavailable":
			return "无法从回放解析音轨配置"
		return NOT_PROVIDED
	var value = raw["value"]
	if not (value is Dictionary):
		return str(value)
	var dict: Dictionary = value
	if dict.is_empty():
		return "空（未启用轨道）"
	# 按通道汇总启用的轨道：CH0:轨1,轨2; CH1:轨3
	var channel_tracks: Dictionary = {}
	for key in dict.keys():
		var track_key := _index_key_text(key)
		var channels = dict[key]
		if not (channels is Array):
			GLogger.warning("ScoreDetailPage: 轨道配置通道列表格式异常 (%s)" % str(key), "ScoreDetailPage")
			continue
		for ch in channels:
			var channel_key := _index_key_text(ch)
			if not channel_tracks.has(channel_key):
				channel_tracks[channel_key] = {}
			(channel_tracks[channel_key] as Dictionary)[track_key] = true
	if channel_tracks.is_empty():
		return "空（未启用轨道）"
	var channel_keys: Array = channel_tracks.keys()
	channel_keys.sort_custom(_index_key_less)
	var parts: Array[String] = []
	for channel_key in channel_keys:
		var tracks: Array = (channel_tracks[channel_key] as Dictionary).keys()
		tracks.sort_custom(_index_key_less)
		var track_labels: Array[String] = []
		for track_key in tracks:
			track_labels.append("轨%s" % str(track_key))
		parts.append("CH%s:%s" % [str(channel_key), ",".join(track_labels)])
	return "; ".join(parts)


## 轨道/通道编号统一成去掉小数部分的文本（兼容 JSON 缓存读回的浮点数）
func _index_key_text(value: Variant) -> String:
	var number := _to_float(value)
	if is_nan(number):
		return str(value)
	return str(int(round(number)))


## 轨道/通道编号排序：数字按数值升序，非数字排在后面按字符串排序
func _index_key_less(a: Variant, b: Variant) -> bool:
	var num_a := _to_float(a)
	var num_b := _to_float(b)
	if not is_nan(num_a) and not is_nan(num_b):
		return int(round(num_a)) < int(round(num_b))
	if is_nan(num_a) != is_nan(num_b):
		return not is_nan(num_a)
	return str(a) < str(b)


func _fmt_bool_value(value: Variant) -> String:
	if value is bool:
		return "开启" if value else "关闭"
	if value is int or value is float:
		return "开启" if not is_zero_approx(float(value)) else "关闭"
	var text := str(value).strip_edges().to_lower()
	if text in ["1", "true", "on", "yes", "开启"]:
		return "开启"
	if text in ["0", "false", "off", "no", "关闭"]:
		return "关闭"
	return str(value)


# ── 更多信息页 ────────────────────────────────────────

func _build_extra_pane() -> void:
	_clear_container(%ExtraPane)
	var section := _make_section_card("更多信息", "设备平台、成绩上传时间等扩展字段随成绩接口返回后自动显示")
	%ExtraPane.add_child(section["card"])
	var body: VBoxContainer = section["body"]
	_add_info_rows(body, [
		["设备平台", "", _platform_text()],
		[_time_caption(), "", _time_text()],
		["游玩耗时", "", _format_play_duration()],
		["成绩 ID", "", _pick_str(["id", "scoreId", "score_id"], NOT_PROVIDED)],
		["MIDI 哈希", "", _midi_hash_text()],
	], false)
	var replay_row := _make_info_row("回放数据", "", _replay_text())
	_replay_row_value = replay_row.get_child(replay_row.get_child_count() - 1) as Label
	_replay_row_value.tooltip_text = _replay_meta_hint
	body.add_child(replay_row)
	_rebuild_replay_meta_extra_section()


func _platform_text() -> String:
	var raw := _record_value(["platform", "devicePlatform", "device_platform", "os", "clientPlatform", "client_platform"])
	if not raw["found"]:
		return NOT_PROVIDED
	var text := str(raw["value"]).strip_edges()
	if text.is_empty():
		return NOT_PROVIDED
	match text.to_lower():
		"windows", "win32":
			return "Windows"
		"android":
			return "Android"
		"linux":
			return "Linux"
		"ios":
			return "iOS"
		"macos", "osx":
			return "macOS"
		_:
			return text


func _time_caption() -> String:
	if _is_local_best():
		return "记录时间"
	var raw := _record_value(["uploadedAt", "uploaded_at", "playedAt", "played_at", "createdAt", "created_at"])
	if not raw["found"]:
		return "记录时间"
	var matched := str(raw.get("matched", ""))
	if matched == "playedAt" or matched == "played_at":
		return "游玩时间"
	return "上传时间"


func _time_text() -> String:
	var raw := _record_value(["uploadedAt", "uploaded_at", "playedAt", "played_at", "createdAt", "created_at", "timestamp", "time"])
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	if value is int or value is float:
		return _time_text_from_unix(int(value))
	var text := str(value).strip_edges()
	if text.is_empty():
		return NOT_PROVIDED
	if text.is_valid_int():
		return _time_text_from_unix(text.to_int())
	return _format_datetime_text(text)


func _time_text_from_unix(unix: int) -> String:
	var ts := unix
	# 兼容毫秒级时间戳
	if ts > 100000000000:
		ts = int(ts / 1000.0)
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var d := Time.get_datetime_dict_from_unix_time(ts + bias)
	return "%04d-%02d-%02d %02d:%02d:%02d" % [
		int(d.get("year", 0)), int(d.get("month", 0)), int(d.get("day", 0)),
		int(d.get("hour", 0)), int(d.get("minute", 0)), int(d.get("second", 0)),
	]


func _midi_hash_text() -> String:
	return _pick_str(["_midi_hash", "midiHash", "midi_hash", "hash"], NOT_PROVIDED)


func _replay_text() -> String:
	if not _replay_meta.is_empty():
		var parts: Array[String] = []
		var status_raw := _meta_value(_replay_meta, "verifyStatus")
		if status_raw["found"]:
			var status_text := str(status_raw["value"]).strip_edges()
			if not status_text.is_empty():
				parts.append(_verify_status_text(status_text))
		if parts.is_empty():
			parts.append("可用")
		var bytes_raw := _meta_value(_replay_meta, "payloadBytes")
		if bytes_raw["found"]:
			var bytes_float := _to_float(bytes_raw["value"])
			if not is_nan(bytes_float):
				parts.append(_format_payload_bytes(int(round(bytes_float))))
		return " · ".join(parts)
	if _replay_meta_state == "loading":
		return "加载中…"
	if _replay_meta_state == "not_found":
		return _replay_meta_hint if not _replay_meta_hint.is_empty() else "该成绩暂无回放"
	if _replay_meta_state == "error":
		return _replay_meta_hint if not _replay_meta_hint.is_empty() else "回放信息获取失败"
	if _is_local_best():
		return NOT_PROVIDED
	var has_replay_raw := _record_value(["hasReplay", "has_replay"])
	if has_replay_raw["found"] and _fmt_bool_value(has_replay_raw["value"]) == "开启":
		return "可用"
	var url := _pick_str(["replayUrl", "replay_url"], "")
	if not url.is_empty():
		return "可用"
	return NOT_PROVIDED


func _verify_status_text(status: String) -> String:
	return str(VERIFY_STATUS_NAMES.get(status, status))


func _format_payload_bytes(bytes: int) -> String:
	if bytes < 1024:
		return "%d B" % bytes
	if bytes < 1024 * 1024:
		return "%.1f KB" % (float(bytes) / 1024.0)
	return "%.1f MB" % (float(bytes) / (1024.0 * 1024.0))


## 读取 meta 字段，兼容 camelCase 与 snake_case
func _meta_value(meta: Dictionary, camel: String) -> Dictionary:
	if meta.has(camel) and meta[camel] != null:
		return {"found": true, "value": meta[camel]}
	var snake := camel.to_snake_case()
	if meta.has(snake) and meta[snake] != null:
		return {"found": true, "value": meta[snake]}
	return {"found": false, "value": null}


## 刷新回放行文本与回放信息卡片（不重建整页，保持当前页签与滚动位置）
func _refresh_replay_meta_views() -> void:
	if _replay_row_value != null and is_instance_valid(_replay_row_value):
		_replay_row_value.text = _replay_text()
		var tip := ""
		if not _replay_meta.is_empty():
			var sha_raw := _meta_value(_replay_meta, "payloadSha256")
			if sha_raw["found"]:
				tip = str(sha_raw["value"])
		elif not _replay_meta_hint.is_empty():
			tip = _replay_meta_hint
		_replay_row_value.tooltip_text = tip
	if _config.is_empty():
		var uses_generation_now: bool = not _generation_config().is_empty()
		if uses_generation_now != _config_uses_generation:
			_build_config_pane()
			_rebuild_replay_meta_extra_section()
			return
	_rebuild_replay_meta_extra_section()
	_rebuild_replay_meta_config_section()


## 释放一张动态卡片并移出 _cards 列表
func _dispose_meta_card(card: PanelContainer) -> void:
	if card == null or not is_instance_valid(card):
		return
	_cards.erase(card)
	if card.get_parent() != null:
		card.get_parent().remove_child(card)
	card.queue_free()


## 更多信息页：追加「回放信息」卡片（只在存在回放元数据时显示）
func _rebuild_replay_meta_extra_section() -> void:
	_dispose_meta_card(_replay_meta_extra_card)
	_replay_meta_extra_card = null
	if _replay_meta.is_empty():
		return
	var section := _make_section_card("回放信息", "服务端回放元数据")
	var card: PanelContainer = section["card"]
	%ExtraPane.add_child(card)
	var body: VBoxContainer = section["body"]
	_add_info_rows(body, [
		["回放格式版本", "schemaVersion", _meta_scalar_text("schemaVersion")],
		["生成器版本", "generatorVersion", _meta_scalar_text("generatorVersion")],
		["判定版本", "judgeVersion", _meta_scalar_text("judgeVersion")],
		["计分版本", "scoreVersion", _meta_scalar_text("scoreVersion")],
		["校验器版本", "verifierVersion", _meta_scalar_text("verifierVersion")],
		["校验状态", "verifyStatus", _meta_verify_status()],
		["校验时间", "verifiedAt", _meta_verified_at_text()],
		["载荷大小", "payloadBytes", _meta_payload_bytes_text()],
		["载荷 SHA-256", "payloadSha256", _meta_scalar_text("payloadSha256")],
	], true)
	_replay_meta_extra_card = card


## 谱面配置页：追加「回放生成配置」卡片（generation 为空时不显示）
func _rebuild_replay_meta_config_section() -> void:
	_dispose_meta_card(_replay_meta_config_card)
	_replay_meta_config_card = null
	if _config_uses_generation:
		return
	var generation := _generation_config()
	if generation.is_empty():
		return
	var section := _make_section_card("回放生成配置", "回放头部记录的生成参数")
	var card: PanelContainer = section["card"]
	%ConfigPane.add_child(card)
	var body: VBoxContainer = section["body"]
	for key in _ordered_generation_keys(generation):
		var label := str(CONFIG_KEY_LABELS.get(key, key))
		body.add_child(_make_info_row(label, key, _format_generation_value(generation[key])))
	_replay_meta_config_card = card


## 生成配置键排序：已知键按固定顺序，其余键按原顺序排在后面
func _ordered_generation_keys(generation: Dictionary) -> Array:
	var preferred: Array[String] = [
		"lane_count", "enabledIndices", "enabled_indices", "key_width", "screen_width",
		"density_cap_per_sec", "max_touch_count", "min_block_spacing",
		"instant_block_threshold", "short_block_threshold", "min_tap_interval",
		"cooldown_seconds", "max_touch_move_velocity", "generate_short_connect",
		"generate_instant_connect", "max_instant_connect_seconds",
		"hand_model_enabled", "long_max_time", "long_length_scaling",
	]
	var ordered: Array = []
	for key in preferred:
		if generation.has(key):
			ordered.append(key)
	for key in generation.keys():
		if not ordered.has(key):
			ordered.append(key)
	return ordered


func _format_generation_value(value: Variant) -> String:
	if value == null:
		return NOT_PROVIDED
	if value is bool:
		return "开启" if value else "关闭"
	if value is int or value is float:
		return _trim_number(float(value))
	if value is Array or value is PackedInt32Array or value is PackedFloat32Array:
		var items: Array[String] = []
		var min_val := INF
		var max_val := -INF
		for item in value:
			var num := _to_float(item)
			if not is_nan(num):
				min_val = minf(min_val, num)
				max_val = maxf(max_val, num)
				items.append(_trim_number(num))
			else:
				items.append(str(item))
		if items.is_empty():
			return "无"
		if items.size() > 12:
			if min_val <= max_val:
				return "共 %d 项（%s – %s）" % [items.size(), _trim_number(min_val), _trim_number(max_val)]
			return "共 %d 项" % items.size()
		return ", ".join(items)
	var text := str(value).strip_edges()
	return text if not text.is_empty() else NOT_PROVIDED


func _meta_scalar_text(camel: String) -> String:
	var raw := _meta_value(_replay_meta, camel)
	if not raw["found"]:
		return NOT_PROVIDED
	var text := str(raw["value"]).strip_edges()
	return text if not text.is_empty() else NOT_PROVIDED


func _meta_verify_status() -> String:
	var text := _meta_scalar_text("verifyStatus")
	if text == NOT_PROVIDED:
		return NOT_PROVIDED
	return _verify_status_text(text)


func _meta_verified_at_text() -> String:
	var raw := _meta_value(_replay_meta, "verifiedAt")
	if not raw["found"]:
		return NOT_PROVIDED
	var value = raw["value"]
	if value is int or value is float:
		var ts := float(value)
		return _time_text_from_unix(int(ts / 1000.0) if ts > 100000000000.0 else int(ts))
	var text := str(value).strip_edges()
	if text.is_empty():
		return NOT_PROVIDED
	return _format_datetime_text(text)


## 统一格式化服务端时间字符串：UTC（Z 结尾）换算为本地时区，其余按原值截断到秒
func _format_datetime_text(value: String) -> String:
	var text := value.strip_edges()
	if text.is_empty():
		return NOT_PROVIDED
	var normalized := text.replace(" ", "T")
	if normalized.ends_with("Z"):
		var base := normalized.substr(0, normalized.length() - 1)
		if base.contains("."):
			base = base.substr(0, base.find("."))
		var unix := Time.get_unix_time_from_datetime_string(base)
		if unix > 0:
			return _time_text_from_unix(unix)
	text = text.replace("T", " ")
	if text.contains("."):
		text = text.substr(0, text.find("."))
	if text.length() > 19:
		text = text.substr(0, 19)
	return text


func _meta_payload_bytes_text() -> String:
	var raw := _meta_value(_replay_meta, "payloadBytes")
	if not raw["found"]:
		return NOT_PROVIDED
	var v := _to_float(raw["value"])
	if is_nan(v):
		return str(raw["value"])
	return "%s（%d 字节）" % [_format_payload_bytes(int(round(v))), int(round(v))]


# ── 底部操作 ──────────────────────────────────────────

func _update_action_hint() -> void:
	%HandleHint.text = _default_hint()
	var local_tip := "本地离线成绩不支持该操作"
	%ChartBtn.tooltip_text = "查看该成绩对应的谱面"
	%ProfileBtn.tooltip_text = local_tip if _is_local_best() else "查看该玩家的个人信息"
	%ReplayBtn.tooltip_text = local_tip if _is_local_best() else "查看该成绩的回放"
	%ReportBtn.tooltip_text = local_tip if _is_local_best() else "举报该成绩"


func _default_hint() -> String:
	if _is_local_best():
		return "本地离线成绩不支持举报、回放或查看玩家资料"
	return "点击下方按钮查看谱面、玩家资料、回放或提交举报"


func _on_chart_pressed() -> void:
	show_hint("")
	chart_requested.emit(_record)


func _on_profile_pressed() -> void:
	if _is_local_best():
		show_hint("本地离线成绩不支持查看玩家个人信息")
		return
	show_hint("")
	profile_requested.emit(_record)


func _on_replay_pressed() -> void:
	if _is_local_best():
		show_hint("本地离线成绩不支持查看回放")
		return
	if _replay_meta_state == "not_found":
		show_hint(_replay_meta_hint if not _replay_meta_hint.is_empty() else "该成绩暂无回放")
		return
	show_hint("")
	replay_requested.emit(_record)


func _on_report_pressed() -> void:
	if _is_local_best():
		show_hint("本地离线成绩不支持举报")
		return
	show_hint("")
	report_requested.emit(_record)


# ── 通用构建与数据读取 ────────────────────────────────

func _is_local_best() -> bool:
	return bool(_record.get("_is_local_best", false))


func _record_containers() -> Array:
	var containers: Array = [_record]
	for key in ["score", "player", "user", "chart"]:
		var value = _record.get(key)
		if value is Dictionary:
			containers.append(value)
	if not _replay_stats.is_empty():
		containers.append(_replay_stats)
	return containers


func _record_value(keys: Array) -> Dictionary:
	for container in _record_containers():
		for key in keys:
			if container.has(key) and container[key] != null:
				return {"found": true, "value": container[key], "matched": key}
	return {"found": false, "value": null, "matched": ""}


func _record_int_opt(keys: Array) -> Dictionary:
	for container in _record_containers():
		for key in keys:
			if not container.has(key) or container[key] == null:
				continue
			var v := _to_float(container[key])
			if not is_nan(v):
				return {"found": true, "value": int(round(v))}
	return {"found": false, "value": 0}


func _record_float_opt(keys: Array) -> Dictionary:
	for container in _record_containers():
		for key in keys:
			if not container.has(key) or container[key] == null:
				continue
			var v := _to_float(container[key])
			if not is_nan(v):
				return {"found": true, "value": v}
	return {"found": false, "value": 0.0}


func _pick_str(keys: Array, default: String) -> String:
	var raw := _record_value(keys)
	if not raw["found"]:
		return default
	var text := str(raw["value"]).strip_edges()
	return text if not text.is_empty() else default


func _record_str_or_missing(keys: Array) -> String:
	return _pick_str(keys, NOT_PROVIDED)


func _to_float(value: Variant) -> float:
	if value is int or value is float:
		return float(value)
	if value is String:
		var text: String = (value as String).strip_edges()
		if text.is_valid_float():
			return text.to_float()
		return NAN
	return NAN


func _clear_container(container: Container) -> void:
	for child in container.get_children():
		container.remove_child(child)
		child.queue_free()


func _apply_card_style(sb: StyleBoxFlat) -> void:
	var light := GlassStyle.is_light()
	sb.bg_color = Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.52)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)


func _make_card(margin_h: float = 16.0, margin_v: float = 12.0) -> PanelContainer:
	var card := PanelContainer.new()
	# PanelContainer 默认 STOP 会截断滚轮/拖动，允许事件冒泡给外层 ScrollContainer
	card.mouse_filter = Control.MOUSE_FILTER_PASS
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb := StyleBoxFlat.new()
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = margin_h
	sb.content_margin_right = margin_h
	sb.content_margin_top = margin_v
	sb.content_margin_bottom = margin_v
	_apply_card_style(sb)
	card.add_theme_stylebox_override("panel", sb)
	_cards.append(card)
	return card


## 生成一张带标题的卡片，返回 { card, body }：body 挂内容子节点
func _make_section_card(title: String, subtitle: String = "") -> Dictionary:
	var card := _make_card()
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	if not title.is_empty():
		body.add_child(_make_label(title, 24))
	if not subtitle.is_empty():
		body.add_child(_make_paragraph(subtitle, 13, "muted"))
	card.add_child(body)
	return {"card": card, "body": body}


func _make_label(text: String, font_size: int = 16, role: String = "") -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	match role:
		"secondary":
			label.theme_type_variation = &"LabelSecondary"
		"muted":
			label.theme_type_variation = &"LabelMuted"
		"accent":
			label.theme_type_variation = &"LabelAccent"
	return label


func _make_paragraph(text: String, font_size: int = 16, role: String = "") -> Label:
	var label := _make_label(text, font_size, role)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return label


func _make_tone_label(text: String, font_size: int, tone: String) -> Label:
	var label := _make_label(text, font_size)
	label.add_theme_color_override("font_color", GlassStyle.accent_text(tone))
	_tone_labels.append({"label": label, "tone": tone})
	return label


func _make_metric_grid(items: Array, columns: int = 4) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = maxi(columns, 1)
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 16)
	grid.add_theme_constant_override("v_separation", 10)
	for item in items:
		var cell := VBoxContainer.new()
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.add_theme_constant_override("separation", 2)
		var title_lbl := _make_label(str(item[0]), 13, "muted")
		var value_lbl := _make_label(str(item[1]), 20)
		value_lbl.clip_text = true
		cell.add_child(title_lbl)
		cell.add_child(value_lbl)
		grid.add_child(cell)
	return grid


func _add_info_rows(body: Container, rows: Array, show_key: bool) -> void:
	for row in rows:
		body.add_child(_make_info_row(str(row[0]), str(row[1]) if show_key else "", str(row[2])))


func _make_info_row(title: String, key_subtitle: String, value: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 12)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left.add_theme_constant_override("separation", 0)
	left.add_child(_make_label(title, 16))
	if not key_subtitle.is_empty():
		left.add_child(_make_label(key_subtitle, 13, "muted"))
	row.add_child(left)
	var value_lbl := _make_label(value, 16)
	value_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value_lbl.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	row.add_child(value_lbl)
	return row
