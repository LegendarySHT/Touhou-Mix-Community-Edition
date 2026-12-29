extends Control

## 回放播放控制条：叠在 PlayView 底部的毛玻璃浮动面板。
## 自包含纯代码构建节点，外部通过 setup() / set_time() / set_stats() 等接口驱动，
## 通过 seek_requested / play_pause_requested / speed_changed / exit_requested 接收操作。
## 播放中空闲 3 秒自动淡出，暂停态保持常显；任意输入可调用 wake() 或由内置输入监听唤回。

signal seek_requested(time_ms: float)
signal seek_preview(time_ms: float)
signal play_pause_requested
signal speed_changed(multiplier: float)
signal touch_points_toggled(enabled: bool)
signal exit_requested

const GlassPanelScript := preload("res://UI/Components/GlassPanel.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 设计基准 1920×1080 下的控制条尺寸与边距
const BAR_HEIGHT := 132.0
const SIDE_MARGIN := 32.0
const BOTTOM_MARGIN := 24.0
## 播放中无操作自动淡出的空闲时长（秒）
const AUTO_FADE_IDLE_SECONDS := 3.0
const FADE_IN_SECONDS := 0.2
const FADE_OUT_SECONDS := 0.4
## 倍速档位（点击循环）
const SPEED_OPTIONS: Array[float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
## 判定色（与 ScoreView / PlayHud 保持一致）
const JUDGE_COLORS: Array[Color] = [
	Color("#FF50FD"),
	Color("#FF7600"),
	Color("#0AE000"),
	Color("#1CB0FF"),
	Color("#DC3450"),
]
const JUDGE_ABBR: Array[String] = ["P", "G", "G", "B", "M"]
## 进度条滑块圆形手柄的显示尺寸与贴图分辨率（贴图按 2 倍生成，避免高 DPI 发虚）
const KNOB_SIZE := 24
const KNOB_TEXTURE_SIZE := 48
const VERIFY_BADGE_MAX_WIDTH := 180.0
## 窄屏时依次隐藏非核心统计项的宽度阈值（逻辑像素）
const PP_MIN_WIDTH := 1000.0
const JUDGE_MIN_WIDTH := 1200.0

var _panel: PanelContainer = null
var _content: VBoxContainer = null
var _top_row: HBoxContainer = null
var _meta_box: HBoxContainer = null
var _stats_box: HBoxContainer = null
var _bottom_row: HBoxContainer = null
var _judge_box: HBoxContainer = null

var _title_label: Label = null
var _subtitle_label: Label = null
var _verify_badge: Label = null
var _claim_label: Label = null
var _badge_style: StyleBoxFlat = null
var _score_label: Label = null
var _combo_label: Label = null
var _accuracy_label: Label = null
var _pp_label: Label = null
var _judge_labels: Array[Label] = []
var _current_time_label: Label = null
var _total_time_label: Label = null
var _play_btn: Button = null
var _speed_btn: Button = null
var _touch_btn: Button = null
var _exit_btn: Button = null
var _slider: HSlider = null

## 需要随显示/隐藏切换 mouse_filter 的交互控件：[Control, 正常态 MouseFilter]
var _interactive_controls: Array = []

var _title_text: String = "回放"
var _subtitle_text: String = ""
var _claim_text: String = ""
var _verify_ok: bool = true
var _verify_text: String = ""
var _verify_badge_enabled: bool = false
## 本地化所需的原始数据（语言切换时据此重算文本）
var _claim_raw: Dictionary = {}
var _subtitle_midi_name: String = ""
var _subtitle_claim_rank: String = ""
var _subtitle_player_name: String = ""
var _verify_diff_count: int = 0
## setup 直接传入的已成品文案（旧调用方兼容，非空时优先使用）
var _subtitle_override: String = ""
var _verify_text_override: String = ""

var _total_ms: float = 0.0
var _current_shown_sec: int = -1
var _total_shown_sec: int = -1

var _playing: bool = false
var _speed: float = 1.0
var _speed_index: int = 2
var _touch_points_enabled: bool = true
var _dragging: bool = false
var _programmatic_slider_update: bool = false
var _idle_seconds: float = 0.0

var _hidden: bool = false
## 是否允许交互（set_interactive(false) 后忽略输入事件与唤醒）
var _interactive_enabled: bool = true
var _fading_out: bool = false
var _fade_tween: Tween = null
## 淡入淡出代次：旧 Tween 被替换后其 finished 回调据此丢弃
var _fade_gen: int = 0

var _stat_score: int = 0
var _stat_combo: int = 0
var _stat_accuracy: float = 1.0
var _stat_pp: float = 0.0
var _stat_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_ui()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	_apply_bottom_anchor_layout()
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	else:
		GLogger.warning("ThemeMGR 未就绪，控制条无法注册主题刷新", "ReplayControlBar")
	apply_theme()
	_apply_adaptive_layout()
	set_process(true)


func _exit_tree() -> void:
	_kill_fade_tween()
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)
	else:
		GLogger.warning("ThemeMGR 未就绪，跳过主题注销", "ReplayControlBar")
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)


## 语言切换：重算已缓存的本地化文本并刷新元信息、校验徽章与按钮
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	_rebuild_localized_texts()
	_refresh_meta_labels()
	_refresh_verify_badge()
	_update_play_button_text()
	_update_speed_button_text()
	_update_touch_button_text()
	_refresh_stats_labels()


func _process(delta: float) -> void:
	if not _interactive_enabled:
		return
	if not _playing or _dragging:
		_idle_seconds = 0.0
		if _fading_out:
			_start_fade_in()
		return
	if _hidden or _fading_out:
		return
	_idle_seconds += delta
	if _idle_seconds >= AUTO_FADE_IDLE_SECONDS:
		_idle_seconds = 0.0
		_start_fade_out()


func _input(event: InputEvent) -> void:
	if not _interactive_enabled:
		return
	# 任意用户操作都重置空闲计时；已隐藏/淡出中时同时触发淡入
	if _is_activity_event(event):
		wake()


func _gui_input(event: InputEvent) -> void:
	if _interactive_enabled and _is_activity_event(event):
		wake()


# ==================== 公开接口 ====================


## 初始化回放展示信息：
## title/subtitle/total_ms/speed/playing/verify_text/verify_ok/score_claim。
## score_claim 兼容回放头 claim（camelCase）与成绩快照（snake_case）两种键名。
func setup(info: Dictionary) -> void:
	_dragging = false
	_title_text = String(info.get("title", ""))
	_subtitle_midi_name = String(info.get("midi_name", ""))
	_subtitle_claim_rank = String(info.get("claim_rank", ""))
	_subtitle_player_name = String(info.get("player_name", ""))
	_subtitle_override = String(info.get("subtitle", ""))
	_verify_text_override = String(info.get("verify_text", ""))
	_verify_diff_count = int(info.get("verify_diff_count", 0))
	_subtitle_text = _build_subtitle_text()
	var total_ms := float(info.get("total_ms", 0.0))
	if not is_finite(total_ms) or total_ms < 0.0:
		GLogger.warning("setup: total_ms 无效（%s），按 0 处理" % str(total_ms), "ReplayControlBar")
		total_ms = 0.0
	_total_ms = total_ms
	_current_shown_sec = -1
	_total_shown_sec = -1
	_set_slider_max(_total_ms)
	_slider.set_value_no_signal(0.0)
	_set_current_time_text(0.0)
	_update_total_time_label()
	if info.has("speed"):
		set_speed(float(info.get("speed", 1.0)))
	else:
		set_speed(1.0)
	_touch_points_enabled = bool(info.get("touch_points", true))
	_update_touch_button_text()
	set_playing(bool(info.get("playing", false)))
	if info.has("verify_text") or info.has("verify_ok") or info.has("verify_diff_count"):
		_verify_badge_enabled = true
		_verify_ok = bool(info.get("verify_ok", true))
		_verify_text = _build_verify_text()
	else:
		_verify_badge_enabled = false
		_verify_text = ""
		_verify_ok = true
	_refresh_verify_badge()
	var claim_variant: Variant = info.get("score_claim", {})
	if claim_variant == null:
		_claim_raw = {}
	elif typeof(claim_variant) == TYPE_DICTIONARY:
		_claim_raw = (claim_variant as Dictionary).duplicate(true)
	else:
		GLogger.warning("setup: score_claim 不是 Dictionary，已忽略", "ReplayControlBar")
		_claim_raw = {}
	_apply_claim(_claim_raw)
	_refresh_meta_labels()
	wake()


## 播放进度更新（毫秒）；total_ms >= 0 时同步更新总时长。
## 拖动进度条期间不覆盖滑块值与当前时间显示。
func set_time(time_ms: float, total_ms: float = -1.0) -> void:
	var total_valid := is_finite(total_ms)
	if not total_valid:
		GLogger.warning("set_time: total_ms 非有限值，已忽略", "ReplayControlBar")
	if not is_finite(time_ms):
		GLogger.warning("set_time: time_ms 非有限值，已忽略", "ReplayControlBar")
		return
	if _dragging:
		return
	if total_valid and total_ms >= 0.0 and not is_equal_approx(total_ms, _total_ms):
		_total_ms = total_ms
		_set_slider_max(_total_ms)
		_update_total_time_label()
	var clamped := clampf(time_ms, 0.0, _slider.max_value)
	_slider.set_value_no_signal(clamped)
	_set_current_time_text(clamped)


## 更新播放/暂停按钮文案；暂停态立即淡入并保持常显。
func set_playing(playing: bool) -> void:
	var was_playing := _playing
	_playing = playing
	_update_play_button_text()
	if playing:
		if not was_playing:
			_idle_seconds = 0.0
	else:
		_idle_seconds = 0.0
		if _hidden or _fading_out:
			wake()


## 更新倍速显示（不触发 speed_changed）。
func set_speed(multiplier: float) -> void:
	var value := multiplier
	if not is_finite(value) or value <= 0.0:
		GLogger.warning("set_speed: 无效倍速 %s，已回退为 1.0" % str(multiplier), "ReplayControlBar")
		value = 1.0
	_speed = value
	_speed_index = _nearest_speed_index(value)
	_update_speed_button_text()


## 实时统计刷新。stats 键：total_score / combo / accuracy（0~1，1.0 = 100%）/
## pp / perfect / great / good / bad / miss。每帧调用只做数值比较，文本变化才写 Label。
func set_stats(stats: Dictionary) -> void:
	var score_value := int(stats.get("total_score", _stat_score))
	var combo_value := int(stats.get("combo", _stat_combo))
	var accuracy_value := float(stats.get("accuracy", _stat_accuracy))
	var pp_value := float(stats.get("pp", _stat_pp))
	var perfect_count := int(stats.get("perfect", _stat_counts[0]))
	var great_count := int(stats.get("great", _stat_counts[1]))
	var good_count := int(stats.get("good", _stat_counts[2]))
	var bad_count := int(stats.get("bad", _stat_counts[3]))
	var miss_count := int(stats.get("miss", _stat_counts[4]))
	var same := score_value == _stat_score and combo_value == _stat_combo
	same = same and accuracy_value == _stat_accuracy and pp_value == _stat_pp
	same = same and perfect_count == _stat_counts[0] and great_count == _stat_counts[1]
	same = same and good_count == _stat_counts[2] and bad_count == _stat_counts[3]
	same = same and miss_count == _stat_counts[4]
	if same:
		return
	_stat_score = score_value
	_stat_combo = combo_value
	_stat_accuracy = accuracy_value
	_stat_pp = pp_value
	_stat_counts = PackedInt32Array([perfect_count, great_count, good_count, bad_count, miss_count])
	_refresh_stats_labels()


## 重置空闲计时并淡入显示。
func wake() -> void:
	if not _interactive_enabled:
		return
	_idle_seconds = 0.0
	if _hidden or _fading_out:
		_start_fade_in()


## false：立即隐藏并停止拦截触摸；true：淡入并恢复交互。
func set_interactive(visible_enabled: bool) -> void:
	if visible_enabled:
		_interactive_enabled = true
		wake()
	else:
		_interactive_enabled = false
		_playing = false
		_kill_fade_tween()
		_idle_seconds = 0.0
		_fading_out = false
		_dragging = false
		_hidden = true
		modulate.a = 0.0
		_set_mouse_interaction(false)
		visible = false


## 主题刷新：按语义令牌更新文字、判定色、徽标、按钮与进度条样式。
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var text_primary := ThemeMGR.get_color("text_primary")
	var text_secondary := ThemeMGR.get_color("text_secondary")
	var accent_text := GlassStyle.accent_text("violet")
	var accent_fill := GlassStyle.accent_fill("violet")

	_title_label.add_theme_color_override("font_color", text_primary)
	_subtitle_label.add_theme_color_override("font_color", text_secondary)
	_claim_label.add_theme_color_override("font_color", text_secondary)
	_current_time_label.add_theme_color_override("font_color", text_primary)
	_total_time_label.add_theme_color_override("font_color", text_secondary)
	_score_label.add_theme_color_override("font_color", text_primary)
	_combo_label.add_theme_color_override("font_color", text_primary)
	_accuracy_label.add_theme_color_override("font_color", text_primary)
	_pp_label.add_theme_color_override("font_color", text_primary)
	for i in _judge_labels.size():
		var judge_color: Color = JUDGE_COLORS[i]
		if light:
			judge_color = judge_color.darkened(0.32)
		_judge_labels[i].add_theme_color_override("font_color", judge_color)

	_apply_verify_badge_style()

	for btn: Button in [_play_btn, _speed_btn, _exit_btn]:
		GlassStyle.apply_ghost_button(btn)
		btn.add_theme_color_override("font_pressed_color", accent_text)
		btn.add_theme_color_override("font_hover_pressed_color", accent_text)
		btn.add_theme_color_override("font_focus_color", text_primary)

	var track := StyleBoxFlat.new()
	track.bg_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1.0, 1.0, 1.0, 0.14)
	track.set_corner_radius_all(6)
	track.content_margin_top = 7.0
	track.content_margin_bottom = 7.0
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent_fill
	fill.set_corner_radius_all(6)
	fill.content_margin_top = 7.0
	fill.content_margin_bottom = 7.0
	var fill_highlight := fill.duplicate() as StyleBoxFlat
	fill_highlight.bg_color = accent_fill.lightened(0.12)
	_slider.add_theme_stylebox_override("slider", track)
	_slider.add_theme_stylebox_override("grabber_area", fill)
	_slider.add_theme_stylebox_override("grabber_area_highlight", fill_highlight)
	var knob := _make_knob_texture(accent_fill, text_primary)
	var knob_highlight := _make_knob_texture(accent_fill.lightened(0.12), text_primary)
	_slider.add_theme_icon_override("grabber", knob)
	_slider.add_theme_icon_override("grabber_highlight", knob_highlight)
	_slider.add_theme_icon_override("grabber_disabled", knob)
	_slider.add_theme_constant_override("center_grabber", 1)
	_slider.add_theme_constant_override("grabber_max_size", KNOB_SIZE)


# ==================== 界面构建 ====================


func _build_ui() -> void:
	_panel = GlassPanelScript.new() as PanelContainer
	_panel.name = "Panel"
	_panel.set("variant", "panel")
	_panel.set("accent_key", "")
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.031, 0.035, 0.051, 0.50)
	panel_style.border_color = Color(1, 1, 1, 0.14)
	panel_style.set_border_width_all(1)
	panel_style.set_corner_radius_all(4)
	panel_style.content_margin_left = 24.0
	panel_style.content_margin_right = 24.0
	panel_style.content_margin_top = 12.0
	panel_style.content_margin_bottom = 12.0
	panel_style.shadow_size = 12
	panel_style.shadow_color = Color(0, 0, 0, 0.35)
	_panel.add_theme_stylebox_override("panel", panel_style)
	add_child(_panel)

	_content = VBoxContainer.new()
	_content.name = "Content"
	_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content.alignment = BoxContainer.ALIGNMENT_CENTER
	_content.add_theme_constant_override("separation", 8)
	_panel.add_child(_content)

	_top_row = HBoxContainer.new()
	_top_row.name = "TopRow"
	_top_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_top_row.add_theme_constant_override("separation", 14)
	_content.add_child(_top_row)

	_meta_box = HBoxContainer.new()
	_meta_box.name = "MetaBox"
	_meta_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_meta_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_meta_box.add_theme_constant_override("separation", 10)
	_top_row.add_child(_meta_box)

	_title_label = _make_label("Title", "semibold", 22, true)
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.size_flags_stretch_ratio = 2.0
	_meta_box.add_child(_title_label)

	_subtitle_label = _make_label("Subtitle", "regular", 16, true)
	_subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtitle_label.size_flags_stretch_ratio = 1.2
	_subtitle_label.visible = false
	_meta_box.add_child(_subtitle_label)

	_verify_badge = _make_label("VerifyBadge", "medium", 15, true)
	_verify_badge.mouse_filter = Control.MOUSE_FILTER_STOP
	_verify_badge.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_verify_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_verify_badge.custom_minimum_size.x = 96.0
	_verify_badge.visible = false
	_badge_style = StyleBoxFlat.new()
	_badge_style.set_border_width_all(1)
	_badge_style.set_corner_radius_all(4)
	_badge_style.content_margin_left = 10.0
	_badge_style.content_margin_right = 10.0
	_badge_style.content_margin_top = 3.0
	_badge_style.content_margin_bottom = 3.0
	_verify_badge.add_theme_stylebox_override("normal", _badge_style)
	_meta_box.add_child(_verify_badge)

	_claim_label = _make_label("ClaimInfo", "regular", 15, true)
	_claim_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_claim_label.size_flags_stretch_ratio = 1.0
	_claim_label.visible = false
	_meta_box.add_child(_claim_label)

	_stats_box = HBoxContainer.new()
	_stats_box.name = "StatsBox"
	_stats_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stats_box.size_flags_horizontal = Control.SIZE_SHRINK_END
	_stats_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_stats_box.add_theme_constant_override("separation", 14)
	_top_row.add_child(_stats_box)

	_score_label = _make_label("ScoreStat", "medium", 17, false)
	_stats_box.add_child(_score_label)
	_combo_label = _make_label("ComboStat", "medium", 17, false)
	_stats_box.add_child(_combo_label)
	_accuracy_label = _make_label("AccuracyStat", "medium", 17, false)
	_stats_box.add_child(_accuracy_label)
	_pp_label = _make_label("PpStat", "medium", 17, false)
	_stats_box.add_child(_pp_label)

	_judge_box = HBoxContainer.new()
	_judge_box.name = "JudgeBox"
	_judge_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_judge_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_judge_box.add_theme_constant_override("separation", 8)
	_stats_box.add_child(_judge_box)
	for i in JUDGE_ABBR.size():
		var judge_label := _make_label("Judge%d" % i, "medium", 15, false)
		_judge_labels.append(judge_label)
		_judge_box.add_child(judge_label)

	_bottom_row = HBoxContainer.new()
	_bottom_row.name = "BottomRow"
	_bottom_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bottom_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_bottom_row.add_theme_constant_override("separation", 12)
	_content.add_child(_bottom_row)

	_play_btn = _make_bar_button("PlayPauseButton", "▶ 播放", 20, Vector2(128.0, 48.0))
	_play_btn.pressed.connect(_on_play_pause_pressed)
	_bottom_row.add_child(_play_btn)

	_current_time_label = _make_label("CurrentTime", "medium", 17, false)
	_current_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_current_time_label.custom_minimum_size.x = 64.0
	_bottom_row.add_child(_current_time_label)

	_slider = HSlider.new()
	_slider.name = "ProgressSlider"
	_slider.focus_mode = Control.FOCUS_NONE
	_slider.mouse_filter = Control.MOUSE_FILTER_STOP
	_slider.scrollable = false
	_slider.editable = true
	_slider.min_value = 0.0
	_slider.max_value = 1.0
	_slider.step = 1.0
	_slider.value = 0.0
	_slider.allow_greater = false
	_slider.allow_lesser = false
	_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slider.custom_minimum_size = Vector2(240.0, 44.0)
	_slider.drag_started.connect(_on_slider_drag_started)
	_slider.drag_ended.connect(_on_slider_drag_ended)
	_slider.value_changed.connect(_on_slider_value_changed)
	_bottom_row.add_child(_slider)

	_total_time_label = _make_label("TotalTime", "medium", 17, false)
	_total_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_total_time_label.custom_minimum_size.x = 64.0
	_bottom_row.add_child(_total_time_label)

	_speed_btn = _make_bar_button("SpeedButton", "1.0x", 18, Vector2(92.0, 48.0))
	_speed_btn.tooltip_text = "切换回放倍速"
	_speed_btn.clip_text = true
	_speed_btn.pressed.connect(_on_speed_pressed)
	_bottom_row.add_child(_speed_btn)

	_touch_btn = _make_bar_button("TouchPointsButton", "触摸点：开", 18, Vector2(128.0, 48.0))
	_touch_btn.tooltip_text = "显示或隐藏回放中的触摸/按键位置"
	_touch_btn.clip_text = true
	_touch_btn.pressed.connect(_on_touch_points_pressed)
	_bottom_row.add_child(_touch_btn)

	_exit_btn = _make_bar_button("ExitButton", "退出回放", 18, Vector2(132.0, 48.0))
	_exit_btn.tooltip_text = "退出回放"
	_exit_btn.pressed.connect(_on_exit_pressed)
	_bottom_row.add_child(_exit_btn)

	_interactive_controls = [
		[_panel, Control.MOUSE_FILTER_STOP],
		[_verify_badge, Control.MOUSE_FILTER_STOP],
		[_play_btn, Control.MOUSE_FILTER_STOP],
		[_slider, Control.MOUSE_FILTER_STOP],
		[_speed_btn, Control.MOUSE_FILTER_STOP],
		[_touch_btn, Control.MOUSE_FILTER_STOP],
		[_exit_btn, Control.MOUSE_FILTER_STOP],
	]
	for entry in _interactive_controls:
		var ctrl: Control = entry[0] as Control
		ctrl.gui_input.connect(_on_bar_gui_input)
		ctrl.mouse_entered.connect(_on_pointer_entered)

	resized.connect(_apply_adaptive_layout)
	_refresh_stats_labels()
	_update_play_button_text()
	_update_speed_button_text()
	_update_touch_button_text()
	_set_current_time_text(0.0)
	_update_total_time_label()
	_refresh_meta_labels()
	_refresh_verify_badge()


func _make_label(node_name: String, font_kind: String, font_size: int, ellipsis: bool) -> Label:
	var lbl := Label.new()
	lbl.name = node_name
	# 文本与 tooltip 由 I18n 预翻译，关闭自动翻译避免二次翻译
	lbl.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	lbl.tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	GlassStyle.apply_font(lbl, font_kind, font_size)
	if ellipsis:
		lbl.clip_text = true
		lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	else:
		lbl.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	return lbl


func _make_bar_button(node_name: String, text: String, font_size: int, min_size: Vector2) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = text
	btn.focus_mode = Control.FOCUS_NONE
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.custom_minimum_size = min_size
	btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	GlassStyle.apply_font(btn, "medium", font_size)
	return btn


func _apply_bottom_anchor_layout() -> void:
	set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	anchor_left = 0.0
	anchor_top = 1.0
	anchor_right = 1.0
	anchor_bottom = 1.0
	offset_left = SIDE_MARGIN
	offset_right = -SIDE_MARGIN
	offset_top = -(BAR_HEIGHT + BOTTOM_MARGIN)
	offset_bottom = -BOTTOM_MARGIN
	grow_horizontal = Control.GROW_DIRECTION_BOTH
	grow_vertical = Control.GROW_DIRECTION_BEGIN


func _apply_adaptive_layout() -> void:
	var width := size.x
	if width <= 0.0:
		width = 1920.0
	_subtitle_label.visible = not _subtitle_text.is_empty()
	_verify_badge.visible = _verify_badge_enabled
	_claim_label.visible = not _claim_text.is_empty()
	_pp_label.visible = width >= PP_MIN_WIDTH
	_judge_box.visible = width >= JUDGE_MIN_WIDTH


# ==================== 交互回调 ====================


func _on_play_pause_pressed() -> void:
	wake()
	play_pause_requested.emit()


func _on_speed_pressed() -> void:
	wake()
	_speed_index = (_speed_index + 1) % SPEED_OPTIONS.size()
	_speed = SPEED_OPTIONS[_speed_index]
	_update_speed_button_text()
	speed_changed.emit(_speed)


func _on_touch_points_pressed() -> void:
	wake()
	_touch_points_enabled = not _touch_points_enabled
	_update_touch_button_text()
	touch_points_toggled.emit(_touch_points_enabled)


func _on_exit_pressed() -> void:
	wake()
	exit_requested.emit()


func _on_slider_drag_started() -> void:
	_dragging = true
	wake()


func _on_slider_value_changed(value: float) -> void:
	if _programmatic_slider_update:
		return
	_set_current_time_text(value)
	if _dragging:
		seek_preview.emit(value)
	else:
		seek_requested.emit(value)


func _on_slider_drag_ended(value_changed: bool) -> void:
	_dragging = false
	wake()
	_set_current_time_text(_slider.value)
	if value_changed:
		seek_requested.emit(_slider.value)


func _on_bar_gui_input(event: InputEvent) -> void:
	if _is_activity_event(event):
		wake()


func _on_pointer_entered() -> void:
	wake()


# ==================== 淡入淡出 ====================


func _start_fade_in() -> void:
	_kill_fade_tween()
	_hidden = false
	_fading_out = false
	visible = true
	_set_mouse_interaction(true)
	if not is_inside_tree() or modulate.a >= 1.0:
		modulate.a = 1.0
		return
	var tw := create_tween()
	tw.set_ease(Tween.EASE_OUT)
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.tween_property(self, "modulate:a", 1.0, FADE_IN_SECONDS)
	tw.finished.connect(_on_fade_in_finished.bind(_fade_gen))
	_fade_tween = tw


func _start_fade_out() -> void:
	_kill_fade_tween()
	if not is_inside_tree():
		_fading_out = false
		_hidden = true
		modulate.a = 0.0
		_set_mouse_interaction(false)
		visible = false
		return
	_fading_out = true
	_hidden = false
	var tw := create_tween()
	tw.set_ease(Tween.EASE_OUT)
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.tween_property(self, "modulate:a", 0.0, FADE_OUT_SECONDS)
	tw.finished.connect(_on_fade_out_finished.bind(_fade_gen))
	_fade_tween = tw


func _on_fade_in_finished(gen: int) -> void:
	if gen != _fade_gen:
		return
	_fade_tween = null
	modulate.a = 1.0


func _on_fade_out_finished(gen: int) -> void:
	if gen != _fade_gen:
		return
	_fade_tween = null
	_fading_out = false
	_hidden = true
	modulate.a = 0.0
	_set_mouse_interaction(false)
	visible = false


func _kill_fade_tween() -> void:
	_fade_gen += 1
	if _fade_tween != null:
		if _fade_tween.is_valid():
			_fade_tween.kill()
		_fade_tween = null


func _set_mouse_interaction(enabled: bool) -> void:
	for entry in _interactive_controls:
		var ctrl: Control = entry[0] as Control
		if ctrl == null:
			GLogger.warning("ReplayControlBar: 交互控件为空，跳过 mouse_filter 设置", "ReplayControlBar")
			continue
		ctrl.mouse_filter = (int(entry[1]) as Control.MouseFilter) if enabled else Control.MOUSE_FILTER_IGNORE


func _is_activity_event(event: InputEvent) -> bool:
	var active := false
	if event is InputEventMouseMotion or event is InputEventScreenDrag:
		active = true
	elif event is InputEventMouseButton:
		active = (event as InputEventMouseButton).pressed
	elif event is InputEventScreenTouch:
		active = (event as InputEventScreenTouch).pressed
	elif event is InputEventKey:
		active = (event as InputEventKey).pressed
	elif event is InputEventJoypadButton:
		active = (event as InputEventJoypadButton).pressed
	return active


# ==================== 数据显示 ====================


func _apply_claim(claim: Dictionary) -> void:
	_reset_stats_fields()
	_refresh_stats_labels()
	_claim_text = _build_claim_text(claim)


## 按当前语言生成回放成绩摘要（原文模板 + 数值）
func _build_claim_text(claim: Dictionary) -> String:
	var parts := PackedStringArray()
	if not claim.is_empty():
		var total_variant: Variant = _claim_pick(claim, ["total_score", "totalScore"], null)
		if total_variant != null:
			parts.append(I18n.fmt("回放成绩 %s", [_format_score(int(total_variant))]))
		var combo_variant: Variant = _claim_pick(claim, ["max_combo", "maxCombo"], null)
		if combo_variant != null:
			parts.append(I18n.fmt("最大连击 %d", [int(combo_variant)]))
		var rank_variant: Variant = _claim_pick(claim, ["rank"], null)
		if rank_variant != null:
			var rank_text := String(rank_variant)
			if not rank_text.is_empty():
				parts.append(I18n.fmt("评级 %s", [rank_text]))
		var notes_variant: Variant = _claim_pick(claim, ["total_notes", "totalNotes"], null)
		if notes_variant != null:
			parts.append(I18n.fmt("音符 %d", [int(notes_variant)]))
	return " · ".join(parts)


## 按当前语言生成副标题（MIDI 名 · 评级 · 玩家名）
func _build_subtitle_text() -> String:
	if not _subtitle_override.is_empty():
		return _subtitle_override
	var parts := PackedStringArray()
	if not _subtitle_midi_name.is_empty():
		parts.append(_subtitle_midi_name)
	if not _subtitle_claim_rank.is_empty():
		parts.append(I18n.fmt("评级 %s", [_subtitle_claim_rank]))
	if not _subtitle_player_name.is_empty():
		parts.append(_subtitle_player_name)
	return " · ".join(parts)


## 按当前语言生成校验徽章文本
func _build_verify_text() -> String:
	if not _verify_text_override.is_empty():
		return _verify_text_override
	if _verify_ok:
		return I18n.t("回放一致")
	if _verify_diff_count > 0:
		return I18n.fmt("校验差异 %d 项", [_verify_diff_count])
	return I18n.t("回放自检异常")


func _rebuild_localized_texts() -> void:
	_subtitle_text = _build_subtitle_text()
	_claim_text = _build_claim_text(_claim_raw)
	_verify_text = _build_verify_text()


func _claim_pick(claim: Dictionary, keys: Array, default_value: Variant = null) -> Variant:
	for key in keys:
		if claim.has(key):
			return claim[key]
	return default_value


func _reset_stats_fields() -> void:
	_stat_score = 0
	_stat_combo = 0
	_stat_accuracy = 1.0
	_stat_pp = 0.0
	_stat_counts = PackedInt32Array([0, 0, 0, 0, 0])


func _refresh_stats_labels() -> void:
	_write_label_text(_score_label, "SCORE " + _format_score(_stat_score))
	_write_label_text(_combo_label, "COMBO %d" % _stat_combo)
	_write_label_text(_accuracy_label, "ACC " + _format_accuracy(_stat_accuracy))
	_write_label_text(_pp_label, "PP " + _fmt_fixed(maxf(_stat_pp, 0.0), 2))
	for i in _judge_labels.size():
		_write_label_text(_judge_labels[i], "%s %d" % [JUDGE_ABBR[i], _stat_counts[i]])


func _refresh_meta_labels() -> void:
	var title := _title_text
	if title.is_empty():
		title = I18n.t("回放")
	_write_label_text(_title_label, title)
	_write_label_text(_subtitle_label, _subtitle_text)
	_write_label_text(_claim_label, _claim_text)
	_title_label.tooltip_text = title
	_subtitle_label.tooltip_text = _subtitle_text
	_claim_label.tooltip_text = _claim_text
	_apply_adaptive_layout()


func _refresh_verify_badge() -> void:
	_apply_verify_badge_style()
	if not _verify_badge_enabled:
		_verify_badge.text = ""
		_verify_badge.visible = false
		return
	var badge_text := _verify_text
	if badge_text.is_empty():
		badge_text = I18n.t("回放一致") if _verify_ok else I18n.t("存在差异")
	_write_label_text(_verify_badge, badge_text)
	_update_verify_badge_width(badge_text)
	_verify_badge.tooltip_text = badge_text
	_apply_adaptive_layout()


func _update_verify_badge_width(badge_text: String) -> void:
	var badge_font := GlassStyle.font("medium", 15)
	var text_width := badge_font.get_string_size(badge_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
	_verify_badge.custom_minimum_size.x = clampf(text_width + 24.0, 72.0, VERIFY_BADGE_MAX_WIDTH)


func _apply_verify_badge_style() -> void:
	var light := GlassStyle.is_light()
	var tone := ThemeMGR.get_color("success") if _verify_ok else ThemeMGR.get_color("danger")
	_badge_style.bg_color = Color(tone.r, tone.g, tone.b, 0.16 if light else 0.20)
	_badge_style.border_color = Color(tone.r, tone.g, tone.b, 0.55)
	_verify_badge.add_theme_color_override("font_color", tone)
	_verify_badge.queue_redraw()


# ==================== 时间 / 数值格式 ====================


func _set_slider_max(total_ms: float) -> void:
	_programmatic_slider_update = true
	_slider.max_value = maxf(total_ms, 1.0)
	_programmatic_slider_update = false


func _set_current_time_text(time_ms: float) -> void:
	var sec := _time_ms_to_seconds(time_ms)
	if sec != _current_shown_sec:
		_current_shown_sec = sec
		_write_label_text(_current_time_label, _format_seconds(sec))


func _update_total_time_label() -> void:
	var sec := _time_ms_to_seconds(_total_ms)
	if sec != _total_shown_sec:
		_total_shown_sec = sec
		_write_label_text(_total_time_label, _format_seconds(sec))


func _update_play_button_text() -> void:
	var desired := "⏸ 暂停" if _playing else "▶ 播放"
	_write_button_text(_play_btn, desired)
	var tooltip := "暂停回放" if _playing else "继续播放"
	if _play_btn.tooltip_text != tooltip:
		_play_btn.tooltip_text = tooltip


func _update_speed_button_text() -> void:
	_write_button_text(_speed_btn, _format_speed(_speed))


func _update_touch_button_text() -> void:
	_write_button_text(_touch_btn, "触摸点：开" if _touch_points_enabled else "触摸点：关")


func _write_label_text(label: Label, text: String) -> void:
	if label.text == text:
		return
	label.text = text
	if label == _verify_badge:
		_update_verify_badge_width(text)


func _write_button_text(button: Button, text: String) -> void:
	if button.text != text:
		button.text = text


func _time_ms_to_seconds(time_ms: float) -> int:
	return maxi(int(floor(time_ms / 1000.0)), 0)


func _format_seconds(total_sec: int) -> String:
	var safe_sec := maxi(total_sec, 0)
	var minutes := int(safe_sec / 60.0)
	var seconds := safe_sec % 60
	return "%02d:%02d" % [minutes, seconds]


func _format_speed(multiplier: float) -> String:
	var tenths := multiplier * 10.0
	if absf(tenths - roundf(tenths)) < 0.001:
		return "%.1fx" % multiplier
	return "%.2fx" % multiplier


func _nearest_speed_index(value: float) -> int:
	var best_index := 0
	var best_diff := INF
	for i in SPEED_OPTIONS.size():
		var diff := absf(SPEED_OPTIONS[i] - value)
		if diff < best_diff:
			best_diff = diff
			best_index = i
	return best_index


func _format_accuracy(accuracy: float) -> String:
	return _fmt_fixed(accuracy * 100.0, 2) + "%"


func _fmt_fixed(value: float, decimals: int) -> String:
	var d := clampi(decimals, 0, 4)
	var s := String.num(value, d)
	if not is_finite(value):
		return s
	return s.pad_decimals(d)


func _format_score(value: int) -> String:
	var s := str(maxi(value, 0))
	var out := ""
	var count := 0
	for i in range(s.length() - 1, -1, -1):
		if count > 0 and count % 3 == 0:
			out = "," + out
		out = s[i] + out
		count += 1
	return out


func _make_knob_texture(ring_color: Color, center_color: Color) -> ImageTexture:
	var img := Image.create_empty(KNOB_TEXTURE_SIZE, KNOB_TEXTURE_SIZE, false, Image.FORMAT_RGBA8)
	var center := Vector2((KNOB_TEXTURE_SIZE - 1) * 0.5, (KNOB_TEXTURE_SIZE - 1) * 0.5)
	var outer_r := KNOB_TEXTURE_SIZE * 0.5 - 1.0
	var inner_r := outer_r * 0.58
	for y in KNOB_TEXTURE_SIZE:
		for x in KNOB_TEXTURE_SIZE:
			var dist := Vector2(x, y).distance_to(center)
			var outer_alpha := clampf(outer_r + 0.5 - dist, 0.0, 1.0)
			if outer_alpha <= 0.0:
				img.set_pixel(x, y, Color(0, 0, 0, 0))
			else:
				var inner_alpha := clampf(inner_r + 0.5 - dist, 0.0, 1.0)
				var pixel := ring_color.lerp(center_color, inner_alpha)
				pixel.a = outer_alpha
				img.set_pixel(x, y, pixel)
	return ImageTexture.create_from_image(img)
