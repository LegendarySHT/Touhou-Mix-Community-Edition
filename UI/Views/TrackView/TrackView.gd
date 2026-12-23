extends BaseScrollList

class_name TrackView

## 音量映射系数来源。用 preload 而非全局类名：全局类表可能因编辑器缓存过期而缺失该条目
const PlaybackTypesLib := preload("res://Game/PlaybackTypes.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

# 主面板
@onready var current_time: Label = %CurrentTime
@onready var progress_bar: HSlider = %ProgressBar

@onready var latency_container: HBoxContainer = %VocalLatencyRow

@onready var midi_vol_btn: TextureButton = %MidiVolIconBtn
@onready var midi_vol_slider: HSlider = %MidiVolSlider
@onready var vocal_vol_btn: TextureButton = %VocalVolIconBtn
@onready var vocal_vol_slider: HSlider = %VocalVolSlider


# MIDI播放相关
@onready var midi_playback_manager: PlaybackDisplay = ServiceHub.playback
@onready var ui_stat_mgr: UIStateManager = UiStatMGR

var current_midi_data: MidiData = null
var is_progress_dragging: bool = false

# 静音按钮记住的上一次音量条值（<0 表示本次会话尚未静音过，恢复时用默认值）
var _prev_midi_vol: float = -1.0
var _prev_vocal_vol: float = -1.0
# 本页载入时 MIDI 音量条的生效值（可能是全局默认）。滑块改动时立即写回 MidiData：
var midi_volume_at_load: float = -1.0
var midi_volume_cfg_at_load: float = -1.0
# 人声音量同构：at_load 为载入时生效值（含全局默认回落），cfg_at_load 为配置里的原值
# （-1 = 未配置哨兵）。改动回到生效值时还原原值，不把默认值钉进配置。
var vocal_volume_at_load: float = -1.0
var vocal_volume_cfg_at_load: float = -1.0

var current_tick: int = 0
var last_position_ms: float = 0.0  # 用于检测循环播放重置
# 显式 seek（进度条/返回续播）后短暂抑制循环检测：避免 seek 越过循环尾回绕被误判为循环而重置到 0
var _seek_suppress_loop_frames: int = 0
# 进页前的播放位置（毫秒，<0 = 不恢复）：同一首歌从播放器页切过来时保持进度用，
# 见 _load_midi 里的捕获与恢复；音源未就绪被推迟续播时挂起，等 deferred_play_resumed 再落。
var _pending_resume_pos_ms: float = -1.0

# 给midi轨道访问的默认值，临时占位用。
var instrument_options: Array = [] # 全局乐器列表（会被 _extract_instruments_from_midi() 填充）
var regular_instruments: Array = []  # 常规乐器
var drum_instruments: Array = []     # GM/GS/GM2 鼓组 bank（B120+）

# 全页唯一的乐器两级菜单（大类 + 16 子菜单都在它下面）。各音轨行只在自己的按钮按下时
# 请求它弹到自己下方，选中结果再回到那一行 —— 子菜单不再在弹窗之间搬家。
const InstrumentMenuLib := preload("res://UI/Views/TrackView/InstrumentMenu.gd")
var _instrument_menu: InstrumentMenuLib = null

# 子系统控制器
var _vocal_controller: VocalTrackController = null
var _config_persistence: MidiConfigPersistence = null


# 按 (track, channel) 分组的音轨容器（由 _build_buckets 一次性构建）
# %MasterNoteDisplayer 直接引用；子 displayer 在 _init_track_note_displayer 中独立构建
var _all_buckets: Array[NoteDisplayer.TrackNoteBucket] = []

# Additive Solo 状态
var solo_pairs: Dictionary = {}  # {"track:channel": true}
var solo_mute_snapshot: Dictionary = {}  # {"track:channel": bool}

func _ready() -> void:
	work_state = UIStateManager.UIState.TRACK_VIEW

	# 检查管理器引用
	if midi_playback_manager == null:
		push_error("PlaybackDisplay not initialized in Main! MIDI features will not work.")
		return

	# 反推MIDI音量slider值（映射的逆：UI值 = 后端线性增益 / MIDI_VOLUME_GAIN）
	# 读后端真值而不是 midi_player_config：后者是初值投影，永远停在 -20dB
	midi_vol_slider.value = clampf(
		db_to_linear(midi_playback_manager.get_backend_volume_db()) / PlaybackTypesLib.MIDI_VOLUME_GAIN,
		0.0, 1.0)
	_set_display_midi_volume(midi_vol_slider.value)

	# 连接信号（检查防止重复连接）
	if not EvtBus.is_connected("enter_track_view_with", Callable(self, "_load_midi")):
		EvtBus.enter_track_view_with.connect(_load_midi)

	if not ui_stat_mgr.is_connected("state_changed", Callable(self, "_on_ui_state_changed")):
		ui_stat_mgr.state_changed.connect(_on_ui_state_changed)

	# 监听SoundFont变更信号（用于实时更新乐器列表）
	if midi_playback_manager.midi_player and not midi_playback_manager.midi_player.is_connected("soundfont_changed", Callable(self, "_on_soundfont_changed")):
		midi_playback_manager.midi_player.soundfont_changed.connect(_on_soundfont_changed)

	# 音源未就绪时推迟的续播在音源就绪后真正开始：延迟启动轨道显示，避免静止音符
	if not midi_playback_manager.is_connected("deferred_play_resumed", Callable(self, "_on_deferred_play_resumed")):
		midi_playback_manager.deferred_play_resumed.connect(_on_deferred_play_resumed)

	# 系统媒体/外部命令生效后的伴生同步 + 曲目被换掉时换页
	# （MediaSess 已下沉 C#，这两条是它当年那条 command_received 连接的替代）
	if not midi_playback_manager.is_connected("transport_changed", Callable(self, "_on_transport_changed")):
		midi_playback_manager.transport_changed.connect(_on_transport_changed)
	if not midi_playback_manager.is_connected("current_song_changed", Callable(self, "_on_transport_song_changed")):
		midi_playback_manager.current_song_changed.connect(_on_transport_song_changed)

	if not midi_vol_btn.is_connected("toggled", Callable(self, "_on_volume_btn_toggled")):
		midi_vol_btn.toggled.connect(_on_volume_btn_toggled.bind(midi_vol_btn))

	if not vocal_vol_btn.is_connected("toggled", Callable(self, "_on_volume_btn_toggled")):
		vocal_vol_btn.toggled.connect(_on_volume_btn_toggled.bind(vocal_vol_btn))

	# 初始化子系统控制器（file_dialog 由 controller 惰性创建，不再传入）
	if _vocal_controller == null:
		_vocal_controller = VocalTrackController.new()
		_vocal_controller.name = "VocalTrackController"
		add_child(_vocal_controller)
		_vocal_controller.setup(self, null, %VocalImportBtn, %VocalEnableBtn,
			vocal_vol_btn, vocal_vol_slider, %VocalVolText)

	if _config_persistence == null:
		_config_persistence = MidiConfigPersistence.new()
		_config_persistence.name = "MidiConfigPersistence"
		add_child(_config_persistence)
		_config_persistence.setup(self)

	super._ready()

## 应用主题色（由 TrackViewRoot.apply_theme 转发调用）
func apply_theme() -> void:
	_apply_fonts()
	_style_view()
	if _instrument_menu != null and is_instance_valid(_instrument_menu):
		_instrument_menu.call("apply_theme")

## 统一套用 Shader Gradient 字体层级
func _apply_fonts() -> void:
	GlassStyle.apply_font(%NotePassed, "semibold", 36)
	GlassStyle.apply_font(%NoteTotal, "semibold", 36)
	GlassStyle.apply_font(%CurrentTime, "medium", 18)
	GlassStyle.apply_font(%TotalTime, "medium", 18)
	GlassStyle.apply_font(%VocalEnableBtn, "medium", 38)
	GlassStyle.apply_font(%VocalLatencyEdit, "regular", 27)
	var latency_label := %VocalLatencyRow.get_child(1) as Label
	if latency_label:
		GlassStyle.apply_font(latency_label, "regular", 27)
	GlassStyle.apply_font(%MidiVolText, "medium", 30)
	GlassStyle.apply_font(%VocalVolText, "medium", 30)

## 面板/滑条/按钮统一为跟随主题色的毛玻璃样式
func _style_view() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	var glass_bg := Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48)
	var glass_soft := Color(1, 1, 1, 0.42) if light else Color(0.031, 0.035, 0.051, 0.30)

	# TotalView / VolumeView 共享玻璃大面板
	for panel in [%TotalView, get_node("VBox/VolumeView")]:
		var sb := (panel as Panel).get_theme_stylebox("panel") as StyleBoxFlat
		if sb:
			sb.bg_color = glass_bg
			sb.border_color = border
			sb.set_corner_radius_all(4)
			sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.38)
			sb.shadow_size = 16
			sb.shadow_offset = Vector2(0, 4)

	# 频谱/音符浏览窗与计数面板
	var flow := %MasterNoteDisplayer.get_node_or_null("NoteFlowArea") as Panel
	if flow:
		var flow_sb := flow.get_theme_stylebox("panel") as StyleBoxFlat
		if flow_sb:
			flow_sb.bg_color = glass_soft
			flow_sb.border_color = border
			flow_sb.set_corner_radius_all(4)
		var expand := flow.get_node_or_null("ExpandBtn") as Button
		if expand:
			for state in ["hover", "hover_pressed"]:
				var hov := expand.get_theme_stylebox(state) as StyleBoxFlat
				if hov:
					hov.border_color = Color(accent.r, accent.g, accent.b, 0.65)
					hov.set_corner_radius_all(4)
			var press := expand.get_theme_stylebox("pressed") as StyleBoxFlat
			if press:
				press.border_color = Color(accent.r, accent.g, accent.b, 0.45)
	var counter_sb := %NoteCounterPanel.get_theme_stylebox("panel") as StyleBoxFlat
	if counter_sb:
		counter_sb.bg_color = glass_soft
		counter_sb.border_color = border
		counter_sb.set_corner_radius_all(4)
		counter_sb.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.32)
		counter_sb.shadow_size = 10
		counter_sb.shadow_offset = Vector2(0, 3)
	%NoteCounterSeparator.get_theme_stylebox("separator").color = Color(accent.r, accent.g, accent.b, 0.55)

	# 文本与滑条
	for lbl in [%CurrentTime, %TotalTime, %NotePassed, %NoteTotal, %MidiVolText, %VocalVolText]:
		(lbl as Label).add_theme_color_override("font_color", primary)
	var latency_label := %VocalLatencyRow.get_child(1) as Label
	if latency_label:
		latency_label.add_theme_color_override("font_color", secondary)
	for slider in [%ProgressBar, %MidiVolSlider, %VocalVolSlider]:
		_style_slider(slider as HSlider, light, accent)

	# 人声启用按钮（开启=玻璃中性，按下=主题危险色）
	var ve := %VocalEnableBtn as Button
	var danger := ThemeMGR.get_color("danger") if ThemeMGR != null else Color("#FF5C6C")
	_style_button_box(ve, "normal", glass_bg, border)
	_style_button_box(ve, "hover", Color(1, 1, 1, 0.66) if light else Color(1, 1, 1, 0.10),
		Color(accent.r, accent.g, accent.b, 0.55))
	_style_button_box(ve, "pressed", Color(danger.r, danger.g, danger.b, 0.92),
		Color(danger.r, danger.g, danger.b, 0.9).lightened(0.25))
	_style_button_box(ve, "hover_pressed", Color(danger.r, danger.g, danger.b, 0.96).lightened(0.12),
		Color(danger.r, danger.g, danger.b, 0.9).lightened(0.35))
	ve.add_theme_color_override("font_color", primary)
	ve.add_theme_color_override("font_hover_color", primary)
	ve.add_theme_color_override("font_focus_color", primary)
	ve.add_theme_color_override("font_pressed_color", Color.WHITE)
	ve.add_theme_color_override("font_hover_pressed_color", Color.WHITE)
	var latency_sb := StyleBoxFlat.new()
	latency_sb.bg_color = Color(1, 1, 1, 0.45) if light else Color(1, 1, 1, 0.07)
	latency_sb.border_color = border
	latency_sb.set_border_width_all(1)
	latency_sb.set_corner_radius_all(4)
	latency_sb.content_margin_left = 12.0
	latency_sb.content_margin_right = 12.0
	latency_sb.content_margin_top = 6.0
	latency_sb.content_margin_bottom = 6.0
	%VocalLatencyEdit.add_theme_stylebox_override("normal", latency_sb)
	var latency_focus := latency_sb.duplicate() as StyleBoxFlat
	latency_focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
	latency_focus.set_border_width_all(2)
	%VocalLatencyEdit.add_theme_stylebox_override("focus", latency_focus)
	%VocalLatencyEdit.add_theme_color_override("font_color", primary)
	%VocalLatencyEdit.add_theme_color_override("caret_color", accent_text)


func _style_button_box(btn: Button, state: String, bg: Color, border: Color) -> void:
	var sb := btn.get_theme_stylebox(state) as StyleBoxFlat
	if sb == null:
		return
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.14) if GlassStyle.is_light() else Color(0, 0, 0, 0.30)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 3)
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0


func _style_slider(slider: HSlider, light: bool, accent: Color) -> void:
	var track := StyleBoxFlat.new()
	track.bg_color = Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.12)
	track.set_corner_radius_all(2)
	track.content_margin_top = 4.0
	track.content_margin_bottom = 4.0
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent
	fill.set_corner_radius_all(2)
	fill.content_margin_top = 4.0
	fill.content_margin_bottom = 4.0
	var fill_hl := fill.duplicate() as StyleBoxFlat
	fill_hl.bg_color = accent.lightened(0.12)
	slider.add_theme_stylebox_override("slider", track)
	slider.add_theme_stylebox_override("grabber_area", fill)
	slider.add_theme_stylebox_override("grabber_area_highlight", fill_hl)

# 加载并播放midi
func _load_midi(midi: MidiData) -> void:
	# 换到另一首之前，先把上一首尚未落盘的显式改动写掉（本页内切歌也会走到这里）
	if _config_persistence != null and current_midi_data != null and current_midi_data != midi:
		_config_persistence.flush_save()
	current_midi_data = midi
	# 清空独奏状态
	solo_pairs.clear()
	solo_mute_snapshot.clear()

	# 清空现有的轨道
	clear_items()

	# 重置列表高度
	await get_tree().process_frame
	container.custom_minimum_size.y = 0
	container.size.y = 0

	_vocal_controller.vocal_file_path = current_midi_data.vocal_file_path
	# 在执行同步耗时的换曲（set_current 显示侧重合 + play_song 载入起播）之前先让 UI 渲染一帧
	# （此时转场动画刚启动，避免被 MIDI 解析/JSON 写入阻塞导致首帧卡顿）
	await get_tree().process_frame
	# 预解析 MIDI（同步，命中缓存时几乎零开销），让换曲入口跳过重复解析
	if not midi_playback_manager.ensure_parsed(midi):
		push_error("Failed to preparse MIDI: " + midi.name)
	midi_playback_manager.ensure_original_instruments(midi)

	var same_song := _is_same_song_loaded(midi)
	var reuse_playback := same_song and midi_playback_manager.is_playing
	var reuse_paused := same_song and not reuse_playback and midi_playback_manager.is_paused
	var resume_pos_ms := -1.0
	if reuse_playback:
		GLogger.info("TrackView: same song already playing -> reuse playback (no reload / no seek)", "TrackView")
	elif reuse_paused:
		GLogger.info("TrackView: same song paused -> resume in place (no reload / no seek)", "TrackView")
	else:
		resume_pos_ms = _capture_resume_position(midi)
		if not midi_playback_manager.set_current(midi):
			push_error("Failed to set current MIDI: " + midi.name)
	# 快路径不经过 play_song → LoadMidiFile，而 C# 的运行时静音集只在 LoadMidiFile 里清空。
	# 任何运行时静音残留（独奏/中途改动/历史遗留的打歌门控）都会跨页泄漏：
	# 按钮显示"未静音"却没声音。故先清空后端静音集，稍后由
	# restore_midi_data_config / restore_midi_ui_config 按 MidiData 权威状态重放。
	if reuse_playback or reuse_paused:
		midi_playback_manager.clear_track_channel_mutes()
		midi_playback_manager.clear_track_channel_instruments()
	await get_tree().process_frame

	# 更新进度条最大范围
	if midi.duration_ms > 0:
		_set_display_total_time(midi.duration_ms)
	midi_playback_manager.begin_preview_session(midi_playback_manager.chart_key_of(midi))
	midi_playback_manager.claim_session(self)

	# 新增：从加载的 MIDI 和 SoundFont 提取可用乐器选项
	_extract_instruments_from_midi()
	# 提取乐器列表是同步操作（遍历 SoundFont presets），让它后让出一帧给 UI
	await get_tree().process_frame

	# 恢复用户配置的数据部分（音量值、进度条、独奏状态）
	_config_persistence.restore_midi_data_config()
	if reuse_playback or reuse_paused:
		# 上一步清空了后端静音集，这里按 MidiData（显示侧权威）重放持久化静音；
		# 独奏状态由 restore_midi_ui_config 末尾的 _apply_solo_state 负责（需要 list_items）。
		_apply_persisted_track_mutes()

	# 加载音符
	if (current_midi_data.notes_soa == null or current_midi_data.notes_soa.size() == 0) \
			and current_midi_data.runtime_track_channel_notes.is_empty():
		push_warning("No track_channel_notes available (preparse may have failed)")
		return
	if current_midi_data.notes_soa != null and current_midi_data.notes_soa.size() > 0 \
			and current_midi_data.runtime_track_channel_notes.is_empty():
		current_midi_data.runtime_track_channel_notes = current_midi_data.notes_soa.grouped_indices()
	# 按 (track, channel) 分组构建 TrackNoteBucket（主线程仅 O(Buckets)）
	_build_buckets()
	# 构建 buckets 后让出一帧，避免 _init_master_note_displayer 紧接其后再阻塞
	await get_tree().process_frame

	# 先设置 is_master 标志，确保 init_displayer_with_buckets 内的 is_master 分支正确执行
	%MasterNoteDisplayer.is_master = true
	# 初始化总览的音符显示器
	_init_master_note_displayer()
	await get_tree().process_frame

	# 创建轨道UI
	await _create_track_views()

	# 初始化新MIDI的轨道音量为50%（如果没有保存过配置）
	_initialize_track_volumes_for_new_midi()

	# 恢复用户配置的UI部分（按钮状态、文本标签等）
	_config_persistence.restore_midi_ui_config()

	# 检测并初始化人声文件
	_vocal_controller.init_vocal_btn_display()

	# 初始化Latency输入框
	_init_latency_edit()

	# 起播前无条件把循环检测基线归零并开抑制窗口
	last_position_ms = 0.0
	current_tick = 0
	_seek_suppress_loop_frames = 30

	# 启动播放（UI 已完全加载，避免 _prepare_to_play 阻塞 UI 渲染）
	#
	# 三条路：同一首歌在播 → 不动播放；同一首歌暂停 → 只续播；否则重载 + 起播 + 定位。
	if reuse_playback:
		# 后端一直在播（同一首歌）：不 play()、不 seek，只把显示侧对齐到当前可听位置。
		# 人声也不用重定位 —— init_vocal_btn_display 只动 UI，而它触发的
		# start_vocal_playback 本身就按当前 MIDI 位置对齐（不是归零）。
		_sync_playheads(midi_playback_manager.get_audible_position_ms())
	elif reuse_paused:
		# 同一首歌但暂停着：只续播（不重载、不 seek）。音源异步加载时 resume() 会被推迟，
		# 那就把暂停位置挂起到 deferred_play_resumed 再定位（与 _resume_after_settings_return 同款
		# —— 门面的 resume() 是 void，推迟与否只能看 deferred_play_pending）。
		var paused_pos_ms: float = midi_playback_manager.get_audible_position_ms()
		midi_playback_manager.resume()
		if midi_playback_manager.deferred_play_pending:
			_pending_resume_pos_ms = paused_pos_ms
			GLogger.info("TrackView: deferred resume pending at %.1f ms" % paused_pos_ms, "TrackView")
		else:
			_sync_playheads(paused_pos_ms)
	else:
		var midi_key: String = midi_playback_manager.chart_key_of(midi)
		if not midi_playback_manager.play_song(midi_key, PlaybackTypesLib.SongMode.PREVIEW, resume_pos_ms):
			push_error("Failed to play song: " + midi.name)

		# 显示侧对齐：last_position_ms / current_tick / 所有播放头 + 抑制若干帧循环检测。
		# 音源异步加载时 play_song 被推迟（返回 false，位置会被后续重载再清一次），
		# 故这种情况挂起到 deferred_play_resumed 再落（与 _resume_after_settings_return 同款处理）。
		if resume_pos_ms >= 0.0:
			if midi_playback_manager.deferred_play_pending:
				_pending_resume_pos_ms = resume_pos_ms
				GLogger.info("TrackView: deferred play pending, will resume at %.1f ms" % resume_pos_ms, "TrackView")
			else:
				_sync_playheads(resume_pos_ms)

	# 启用 TrackView 进度更新和音符显示器
	set_process(true)
	# 音源未就绪时 play() 会推迟续播：轨道显示同样延后，待 deferred_play_resumed 再启动
	if not midi_playback_manager.deferred_play_pending:
		_set_note_displayers_process(true)

	# 等容器尺寸更新，再增加上下边距 （这个不是一定会触发，请勿在后面加总是需要执行的代码）
	await get_tree().process_frame
	container.custom_minimum_size.y = container.size.y + 300

## 后端是否"已经加载/正在播这一首"：对象同一个或 id 相同
func _is_same_song_loaded(midi: MidiData) -> bool:
	if midi_playback_manager == null or midi == null:
		return false
	var loaded_midi: MidiData = midi_playback_manager.current_midi_data
	if loaded_midi == null:
		return false
	return loaded_midi == midi \
		or (not loaded_midi.id.is_empty() and loaded_midi.id == midi.id)

## 进页前记下"该不该保持进度、保持到哪里"（毫秒；返回 <0 表示不恢复）
func _capture_resume_position(midi: MidiData) -> float:
	if midi_playback_manager == null or midi == null:
		return -1.0
	var playing_midi: MidiData = midi_playback_manager.current_midi_data
	if playing_midi == null:
		return -1.0
	var same_song: bool = playing_midi == midi \
		or (not playing_midi.id.is_empty() and playing_midi.id == midi.id)
	if not same_song:
		return -1.0
	var pos_ms: float = midi_playback_manager.get_audible_position_ms()
	if pos_ms <= 1.0:
		return -1.0
	var duration_ms: float = midi.duration_ms
	if duration_ms > 0.0 and pos_ms > duration_ms - 1500.0:
		return -1.0
	return pos_ms

# 创建轨道视图
func _create_track_views() -> void:
	if not current_midi_data:
		return

	if _all_buckets.is_empty():
		push_warning("No buckets available")
		return

	# 轨道名统一 "Track %d"（过去 TrackInfo.name 从未填充，恒为此串）
	# 按 (channel asc, track asc) 排序 buckets，与原逻辑一致
	_all_buckets.sort_custom(func(a, b):
		if a.channel != b.channel:
			return a.channel < b.channel
		return a.track_index < b.track_index
	)

	# 为每个 bucket 创建 MidiTrack UI 项
	for bucket in _all_buckets:
		if bucket.notes.is_empty():
			continue

		var track_idx = bucket.track_index
		var channel = bucket.channel
		var track_name := "Track %d" % track_idx

		# 创建MidiTrack UI项
		var track_scene = create_and_add_item(track_name, "MidiTrack") as MidiTrack
		track_scene.setup_track(self, track_idx, track_name, instrument_options, channel, current_midi_data)

		# 设置该 (track, channel) 的正确乐器
		_set_track_instrument_from_midi_data(track_scene, track_idx, channel)

		# 初始化该(track, channel)对的音符显示（子 displayer 共享 bucket.notes 但独立 cursor）
		_init_track_note_displayer(track_scene, bucket)
		await get_tree().process_frame

	


# ============= 信号回调函数 ===============

# 进度条拖拽开始
func _on_progress_bar_drag_started() -> void:
	# 拖拽开始时停止自动更新进度条
	is_progress_dragging = true
	GLogger.info("Progress bar drag started", "TrackView")

# 进度条拖拽结束 - 执行跳转
func _on_progress_bar_drag_ended(_value_changed: bool) -> void:
	is_progress_dragging = false
	_seek_to(progress_bar.value)

## 跳转到指定毫秒位置，并同步各轨道播放头
func _seek_to(target_ms: float) -> void:
	if midi_playback_manager == null:
		return

	GLogger.info("Seek to: %.1f ms" % target_ms, "TrackView")

	# 执行跳转
	midi_playback_manager.seek(target_ms)
	_sync_playheads(target_ms)

## 只把 GDScript 侧的位置基线/播放头对齐到 target_ms（不含后端 seek 本身）。
## 与 _seek_to 分开是因为"先定位再起播"路径要先 seek 再 play，之后再调这里做显示同步。
func _sync_playheads(target_ms: float) -> void:
	# 【关键】更新 last_position_ms 和 current_tick，防止下一帧循环检测误判
	last_position_ms = target_ms
	current_tick = int(midi_playback_manager.position)

	# Reset individual track displayers first
	for track in list_items:
		if track.note_display:
			track.note_display.reset_playhead_position(target_ms)

	# Then reset master displayer
	%MasterNoteDisplayer.reset_playhead_position(target_ms)

	# 显式跳转后抑制循环检测若干帧：seek 越过循环尾回绕（位置由大跳小）不应触发重置到 0
	_seek_suppress_loop_frames = 30

## 外部/系统媒体命令执行完毕后的"伴生同步"（transport_changed 由 C# 在命令真正生效后发出）
func _on_transport_changed() -> void:
	if not _owns_session():
		return
	if midi_playback_manager == null:
		return
	var pos: float = midi_playback_manager.position_ms
	last_position_ms = pos
	current_tick = int(midi_playback_manager.position)
	for track in list_items:
		if track.note_display:
			track.note_display.reset_playhead_position(pos)
	%MasterNoteDisplayer.reset_playhead_position(pos)
	# 与 _seek_to 同理：位置被外部改动后抑制循环检测若干帧
	_seek_suppress_loop_frames = 30
	if midi_playback_manager.is_playing and not midi_playback_manager.deferred_play_pending:
		_set_note_displayers_process(true)
	else:
		_set_note_displayers_process(false)

## 正在播放的曲子被换掉（熄屏后台自动切歌、系统媒体上下首、播放器页选曲）时，
## 本页必须跟着换到新曲：显示侧会重建，但本视图的轨道列表/音符桶仍是旧曲的，
## 表现为"回前台后轨道与正在播放的歌对不上、可视化不动"。
## 用 deferred：该信号在 C# 的 _Process 栈里同步发出，重活不该压在信号发射栈上。
func _on_transport_song_changed(data: MidiData) -> void:
	# 用统一的会话所有权判据（与 PlayView / MusicPlayerView 同一形式）：
	# "这次播放归我管吗"比"页面是否可见"更准 —— 后台播放时页面可以不可见却仍归它管。
	if not _owns_session():
		return
	if data == null or data == current_midi_data:
		return
	_reload_for_song.call_deferred(data)

## 本次播放是否归本页管（页内复用；判据见 PlaybackDisplay.is_session_owner）
func _owns_session() -> bool:
	var mgr := ServiceHub.playback
	return mgr != null and mgr.is_session_owner(self)

func _reload_for_song(data: MidiData) -> void:
	if not _owns_session():
		return
	if data == null or data == current_midi_data:
		return
	GLogger.info("TrackView: song changed underneath, reloading for %s" % data.id, "TrackView")
	_load_midi(data)


# 进度条值改变 - 预览时间
func _on_progress_bar_value_changed(value: float) -> void:
	# 只在拖拽时预览时间
	if is_progress_dragging:
		current_time.text = _format_time(value)


# 音量按钮回调：按下→把对应音量条拉到0静音（记住原值），再按→恢复原值。
# 不禁止滑块：静音状态下滑动滑块会解除静音并采用新值（见 _on_midi/vocal_volume_changed）
func _on_volume_btn_toggled(toggle_on: bool, btn: TextureButton) -> void:
	# 静音时的体积（dB），避免 linear_to_db(0) 产生 -inf
	const MUTE_DB: float = -80.0
	const DEFAULT_MIDI_VOL: float = 0.5  # 无历史值时恢复的默认MIDI音量（50%）
	const DEFAULT_VOCAL_VOL: float = 1.0 # 无历史值时恢复的默认人声音量（100%）

	if btn == midi_vol_btn:
		if toggle_on:
			_prev_midi_vol = midi_vol_slider.value
			_set_display_midi_volume(0.0)
			midi_playback_manager.set_volume_db(MUTE_DB)
			# 静音也是一次显式改动：记 0 并落盘，否则 PlayView 仍按旧配置发声
			# （_set_display_midi_volume 屏蔽了信号，不会触发 _on_midi_volume_changed）
			if current_midi_data != null:
				current_midi_data.midi_volume = 0.0
				_config_persistence.schedule_save_midi_config()
		else:
			_on_midi_volume_changed(_prev_midi_vol if _prev_midi_vol >= 0.0 else DEFAULT_MIDI_VOL)
	elif btn == vocal_vol_btn:
		if toggle_on:
			_prev_vocal_vol = vocal_vol_slider.value
			_vocal_controller.set_display_vocal_volume(0.0)
			midi_playback_manager.set_vocal_volume_db(MUTE_DB)
			if current_midi_data != null:
				current_midi_data.vocal_volume = 0.0
				_config_persistence.schedule_save_midi_config()
		else:
			_on_vocal_volume_changed(_prev_vocal_vol if _prev_vocal_vol >= 0.0 else DEFAULT_VOCAL_VOL)

# MIDI音量改变回调
func _on_midi_volume_changed(value: float) -> void:
	if midi_playback_manager == null:
		return

	# 静音状态下拖动滑块到非0 → 视为解除静音并采用新值
	if midi_vol_btn.button_pressed and value > 0.0:
		_prev_midi_vol = value
		midi_vol_btn.set_pressed_no_signal(false)

	# MIDI音量实际效果为UI值的 MIDI_VOLUME_GAIN 倍（0.5=+6dB, 1.0=+12dB）
	midi_playback_manager.apply_ui_midi_volume(value)

	# 立即写回 MidiData：拖回载入时的生效值就还原配置原值（-1=未配置），否则记下新值。
	if current_midi_data != null:
		if is_equal_approx(value, midi_volume_at_load):
			current_midi_data.midi_volume = midi_volume_cfg_at_load
		else:
			current_midi_data.midi_volume = value
		# 去抖落盘：留在本页时也尽快写入 DB，PlayView 开局读到的就是最新值
		_config_persistence.schedule_save_midi_config()

	# 更新标签
	_set_display_midi_volume(value)

func _on_vocal_volume_changed(value: float) -> void:
	if midi_playback_manager == null:
		return

	# 静音状态下拖动滑块到非0 → 解除静音并采用新值
	if vocal_vol_btn.button_pressed and value > 0.0:
		_prev_vocal_vol = value
		vocal_vol_btn.set_pressed_no_signal(false)

	# 人声音量1:1映射（0-1 线性）
	var volume_db = linear_to_db(value)
	volume_db = maxf(volume_db, -80.0)
	midi_playback_manager.set_vocal_volume_db(volume_db)

	# 更新MidiData中的音量值，用于持久化
	if current_midi_data != null:
		if is_equal_approx(value, vocal_volume_at_load):
			current_midi_data.vocal_volume = vocal_volume_cfg_at_load
		else:
			current_midi_data.vocal_volume = value
		# 与 MIDI 音量一致：改动后立即去抖落盘，不依赖退出时的延迟保存
		_config_persistence.schedule_save_midi_config()

	# 更新标签
	_vocal_controller.set_display_vocal_volume(value)

## VocalImportBtn.pressed 代理（信号已在 tscn 中连接到 self）
func _on_vocal_import_btn_pressed() -> void:
	_vocal_controller.on_vocal_import_btn_pressed()

## VocalEnableBtn.toggled 代理（信号已在 tscn 中连接到 self）
func _on_vocal_enable_btn_toggled(toggle_on: bool) -> void:
	_vocal_controller.on_vocal_enable_btn_toggled(toggle_on)

func _on_expand_master_area_btn_toggled(is_expanded: bool) -> void:
	# 视口高度换算到本页设计画布高度（含 SkewC 切变补偿），展开目标约占屏幕垂直空间的 90%
	var vp := get_viewport_rect().size
	var k := ThemeMGR.get_design_scale(vp)
	var design_h := vp.y / k / cos(deg_to_rad(15.0))
	var expd_y: int = int(roundf(design_h * 0.9))

	# 先把目标车道数的几何重画完，高度变化期间由音符显示器纵向拉伸铺满
	%MasterNoteDisplayer.lane_count = 88 if is_expanded else 24
	%MasterNoteDisplayer.refresh_notes_lane(%MasterNoteDisplayer.lane_count)

	var tween: Tween = AniMGR.create_managed_tween(self)
	tween.pause()
	tween.set_parallel(true)
	
	var finl_size = Vector2(%TotalView.custom_minimum_size.x, expd_y if is_expanded else 310)
	tween.tween_property(%TotalView, "custom_minimum_size", finl_size, 0.25)
	
	container.custom_minimum_size.y += expd_y if is_expanded else -expd_y
	await get_tree().process_frame
	
	tween.tween_property(self, "scroll_vertical", 0, 0.2)
	
	tween.play()
	await tween.finished
	%MasterNoteDisplayer.refresh_notes_lane(%MasterNoteDisplayer.lane_count)

# ============= 音轨信号回调 =======================

# 轨道启用状态切换
func _on_track_enable_toggled(is_checked: bool, track_index: int, channel: int) -> void:
	if current_midi_data == null:
		return

	# 更新指定(track, channel)启用状态
	# 初始化回填按钮时也会触发 toggled：只有状态真的变了才算一次用户显式改动
	var changed := current_midi_data.is_track_channel_selected(track_index, channel) != is_checked
	current_midi_data.set_track_channel_enabled(track_index, channel, is_checked)
	if changed:
		# 显式改动：去抖落盘（打歌时该状态还参与发声门控）
		_config_persistence.schedule_save_midi_config()

	# 同步主音符显示器（按 selected_track_configs 过滤音符可见性）
	%MasterNoteDisplayer.sync_from_midi_data(current_midi_data)

# 轨道静音切换
func _on_track_mute_toggled(is_muted: bool, track_index: int, channel: int) -> void:
	GLogger.info("Track %d Channel %d mute: %s" % [track_index, channel, is_muted], "TrackView")
	if midi_playback_manager == null:
		return

	# 调用PlaybackDisplay的实时mute接口（会同步MidiData）
	midi_playback_manager.set_track_channel_mute(track_index, channel, is_muted)
	# 显式改动：去抖落盘
	_config_persistence.schedule_save_midi_config()

# 轨道独奏切换
func _on_track_solo_toggled(is_solo: bool, track_index: int, channel: int) -> void:
	GLogger.info("Track %d Channel %d solo: %s" % [track_index, channel, is_solo], "TrackView")
	if midi_playback_manager == null:
		return

	var key = _make_pair_key(track_index, channel)

	# 第一次进入独奏时，记录当前mute状态
	if is_solo and solo_pairs.is_empty():
		_capture_solo_snapshot()

	if is_solo:
		solo_pairs[key] = true
	else:
		solo_pairs.erase(key)

	# 更新MIDI播放的mute状态（根据独奏状态调整）
	if solo_pairs.is_empty():
		_restore_solo_snapshot()
	else:
		for track_ui in list_items:
			var tc_key = _make_pair_key(track_ui.track_index, track_ui.track_channel)
			var should_solo = solo_pairs.has(tc_key)
			var is_muted_in_snapshot = solo_mute_snapshot.get(tc_key, false)
			var target_muted = true if not should_solo else is_muted_in_snapshot
			midi_playback_manager.set_track_channel_mute_runtime(track_ui.track_index, track_ui.track_channel, target_muted)

	# 独奏贴图是全局语义：任一音轨开启独奏后，未开启独奏的音轨要换成斜杠麦克风
	_refresh_all_solo_icons()

	# 显式改动：去抖落盘（solo_pairs 由导出时写入）
	_config_persistence.schedule_save_midi_config()

# 刷新所有音轨的独奏按钮贴图（本轨/全局独奏态变化后调用）
func _refresh_all_solo_icons() -> void:
	for track_ui in list_items:
		if track_ui is MidiTrack and track_ui.solo_btn:
			track_ui.refresh_solo_icon()

# 轨道音量改变
func _on_track_volume_changed(value: float, track_index: int, channel: int ) -> void:
	if midi_playback_manager == null:
		return
	
	# 获取对应的轨道UI（需要同时匹配 track_index 和 channel）
	var track_ui: MidiTrack = null
	for track in list_items:
		if track.track_index == track_index and track.track_channel == channel:
			track_ui = track
			break
	
	if track_ui == null:
		return
	
	# 滑块已是线性 0-1 值，直接透传
	var volume_linear = value

	# 调用PlaybackDisplay设置轨道音量（立即生效）
	midi_playback_manager.set_track_channel_volume(track_index, channel, volume_linear)
	
	# 同时保存到MidiData以支持持久化
	if current_midi_data != null:
		current_midi_data.set_track_channel_volume(track_index, channel, volume_linear)
		# 显式改动：去抖落盘
		_config_persistence.schedule_save_midi_config()
	
	GLogger.info("Track %d Channel %d volume changed: %.1f%%" % [track_index, channel, value], "TrackView")
	
# 乐器选择（新签名：由 MidiTrack 子菜单直接传乐器数据）
func _on_track_instrument_changed(track_index: int, channel: int, bank: int, program: int, preset_name: String) -> void:
	var instr_data := {"bank": bank, "program": program, "name": preset_name}

	# 获取对应的轨道UI并同步大类图标
	var track_item: MidiTrack = null
	for track in list_items:
		if track.track_index == track_index and track.track_channel == channel:
			track_item = track
			break
	if track_item:
		track_item.set_instrument_category(InstrumentCategory.get_category(bank, program))
	
	# 1. 保存到 MidiData
	current_midi_data.set_track_channel_instrument_override(
		track_index,
		channel,
		instr_data["bank"],
		instr_data["program"],
		instr_data["name"]
	)
	# 显式改动：去抖落盘
	_config_persistence.schedule_save_midi_config()
	
	# 2. 立即应用到后端播放器
	if not midi_playback_manager:
		push_error("[TrackView] midi_playback_manager is null")
		return

	var midi_player_ref = midi_playback_manager.midi_player

	if midi_player_ref == null:
		push_error("[TrackView] midi_player is null - backend probably not initialized")
		return

	if not midi_player_ref.has_method("set_track_channel_instrument"):
		push_error("[TrackView] midi_player doesn't have set_track_channel_instrument method")
		return
	
	GLogger.info("【调用】 set_track_channel_instrument(track=%d, channel=%d, bank=%d, program=%d)" %
		[track_index, channel, instr_data["bank"], instr_data["program"]], "TrackView")
	
	midi_player_ref.set_track_channel_instrument(
		track_index,
		channel,
		instr_data["bank"],
		instr_data["program"]
	)
	
	GLogger.info("Track %d Channel %d: 乐器设置为 %s (Bank %d Program %d)" %
		[track_index, channel, instr_data["name"], instr_data["bank"], instr_data["program"]], "TrackView")

# 解析乐器字符串 "乐器名 (BX:PY)" 返回 {name, bank, program}
func _parse_instrument_string(instrument_str: String) -> Dictionary:
	var regex = RegEx.new()
	regex.compile(r"^(.+?)\s*\(B(\d+):P(\d+)\)$")
	var result = regex.search(instrument_str)
	
	if result:
		return {
			"name": result.get_string(1).strip_edges(),
			"bank": int(result.get_string(2)),
			"program": int(result.get_string(3))
		}
	return {}

# 重置轨道-通道的乐器到 MIDI 原始值
func _on_track_instrument_reset(track_index: int, channel: int) -> void:
	if not current_midi_data:
		return
	
	# 清除用户覆盖
	current_midi_data.clear_track_channel_instrument_override(track_index, channel)
	# 显式改动：去抖落盘
	_config_persistence.schedule_save_midi_config()
	
	# 从 MIDI 原始数据恢复，同时移除后端覆盖，避免残留覆盖影响后续 MIDI 事件
	if midi_playback_manager:
		var original_instr = midi_playback_manager.get_original_track_channel_instrument(track_index, channel)
		midi_playback_manager.reset_track_channel_instrument(
			track_index,
			channel,
			original_instr.get("bank", 0),
			original_instr.get("program", 0)
		)
		
		# 更新 UI 下拉框（需要遍历查找匹配 track_index 和 channel 的UI项）
		var track_ui: MidiTrack = null
		for track in list_items:
			if track.track_index == track_index and track.track_channel == channel:
				track_ui = track
				break
		
		if track_ui:
			_set_track_instrument_from_midi_data(track_ui, track_index, channel)
	
	GLogger.info("Track %d Channel %d: 已重置为原始乐器" % [track_index, channel], "TrackView")

# 更新预览（当轨道或音源改变时）
func _update_preview() -> void:
	var current_pos = midi_playback_manager.position_ms
	midi_playback_manager.play_song(
		midi_playback_manager.chart_key_of(current_midi_data),
		PlaybackTypesLib.SongMode.PREVIEW, current_pos)

## 更新主音符显示器（显示所有音符，不按轨道启用状态过滤）
func _update_master_note_displayer() -> void:
	if current_midi_data == null:
		return

	if _all_buckets.is_empty():
		push_warning("No buckets available")
		return

	# 传入全部 buckets（未过滤），由 sync_from_midi_data 控制 bucket.is_enabled
	# max_end_tick 直接读 MidiData（preparse 已缓存），避免遍历所有音符
	%MasterNoteDisplayer.init_displayer_with_buckets(self, _all_buckets, current_midi_data.max_end_tick)
	if not current_midi_data.selected_track_configs.is_empty():
		%MasterNoteDisplayer.sync_from_midi_data(current_midi_data)


func _make_pair_key(track_index: int, channel: int) -> String:
	return "%d:%d" % [track_index, channel]

## 把 MidiData 里记录的持久化静音重放回后端（只处理静音，不动音量/乐器/独奏）。
##
## 用于「同曲续播」快路径：C# 的运行时静音集在那条路上不会被 LoadMidiFile 清空，
## 需要先清空（PlaybackDisplay.clear_track_channel_mutes）再按显示侧权威状态重建，
## 否则会出现"后端静音集与 UI 显示不一致"——表现就是按钮显示未静音却听不到声音。
func _apply_persisted_track_mutes() -> void:
	if midi_playback_manager == null or current_midi_data == null:
		return
	var mute_state: Dictionary = current_midi_data.track_channel_mute_state
	for track_index in mute_state:
		var channels: Dictionary = mute_state[track_index]
		for channel in channels:
			if bool(channels[channel]):
				midi_playback_manager.set_track_channel_mute_runtime(
					int(track_index), int(channel), true)

func _capture_solo_snapshot() -> void:
	solo_mute_snapshot.clear()
	if current_midi_data == null:
		return
	for track_ui in list_items:
		var key = _make_pair_key(track_ui.track_index, track_ui.track_channel)
		solo_mute_snapshot[key] = current_midi_data.get_track_channel_mute(track_ui.track_index, track_ui.track_channel)

func _restore_solo_snapshot() -> void:
	if midi_playback_manager == null or current_midi_data == null:
		solo_mute_snapshot.clear()
		return
	for track_ui in list_items:
		var key = _make_pair_key(track_ui.track_index, track_ui.track_channel)
		if solo_mute_snapshot.has(key):
			var muted = solo_mute_snapshot[key]
			midi_playback_manager.set_track_channel_mute_runtime(track_ui.track_index, track_ui.track_channel, muted)
	solo_mute_snapshot.clear()

func _apply_solo_state() -> void:
	if midi_playback_manager == null:
		return
	if solo_pairs.is_empty():
		_restore_solo_snapshot()
		return

	for track_ui in list_items:
		var key = _make_pair_key(track_ui.track_index, track_ui.track_channel)
		var should_solo = solo_pairs.has(key)
		var is_muted_in_snapshot = solo_mute_snapshot.get(key, false)
		var target_muted = true if not should_solo else is_muted_in_snapshot
		# 使用runtime mute来应用临时的独奏状态（不持久化）
		midi_playback_manager.set_track_channel_mute_runtime(track_ui.track_index, track_ui.track_channel, target_muted)

# =============== MIDI播放器信号回调 ====================

func _set_note_displayers_process(enable: bool) -> void:
	# 仅 master 承载 _process；子 displayer 由 master 每帧派发重绘
	_displayers_active = enable
	%MasterNoteDisplayer.set_process(enable)

## 音符显示器是否在跑（所有启停都过 _set_note_displayers_process，这里记一份）
var _displayers_active: bool = false
## 因页面不可见而被 _process 停掉的显示器：可见时只恢复"自己停的那一次"，
## 不覆盖暂停 / 换曲 / deferred play 等其它路径的启停决定
var _hidden_paused_displayers: bool = false

# ============== UI 显示函数 ========================

# 更新MIDI音量标签
func _set_display_midi_volume(value: float) -> void:
	# value 是线性 0-1 值
	midi_vol_slider.set_block_signals(true)
	midi_vol_slider.value = value
	midi_vol_slider.set_block_signals(false)

	%MidiVolText.text = "%d%%" % int(round(value * 100.0))

# 格式化时间（毫秒到 HH:MM:SS）
func _format_time(ms: float) -> String:
	var total_seconds: int = int(ms / 1000)
	@warning_ignore("integer_division")
	var minutes: int = total_seconds / 60
	var seconds: int = total_seconds % 60
	@warning_ignore("integer_division")
	var hours: int = minutes / 60
	if hours:
		return "%02d:%02d:%02d" % [hours, minutes, seconds]
	else:
		return "%02d:%02d" % [minutes, seconds]

# 设置总时间
func _set_display_total_time(total_ms: float) -> void:
	progress_bar.set_block_signals(true)
	progress_bar.max_value = total_ms
	progress_bar.set_block_signals(false)
	
	%TotalTime.text = _format_time(total_ms)

func _set_display_current_time(current_ms: float) -> void:
	# 只在不拖拽时更新进度条位置和时间文本
	if not is_progress_dragging:
		progress_bar.set_block_signals(true)
		progress_bar.value = current_ms
		progress_bar.set_block_signals(false)
		
		current_time.text = _format_time(current_ms)

func _process(delta: float) -> void:
	# 页面不可见（切到播放器页/设置页）时停掉整页每帧工作：音符显示器一次派发重绘
	# 是 4ms 量级，藏在别的页面后面纯烧 CPU；进度条与时间文本也没人看。
	# 注意 _process 本身不关（靠它做可见性恢复），只在函数开头短路。
	if not is_visible_in_tree():
		if _displayers_active:
			_set_note_displayers_process(false)
			_hidden_paused_displayers = true
		return
	if _hidden_paused_displayers:
		_hidden_paused_displayers = false
		# 离开期间位置可能推进/回绕，回来先对齐基准，否则首帧会被判成整曲回绕而重置显示
		last_position_ms = midi_playback_manager.position_ms
		current_tick = int(midi_playback_manager.position)
		_seek_suppress_loop_frames = 30
		if midi_playback_manager.is_playing and not midi_playback_manager.deferred_play_pending:
			_set_note_displayers_process(true)

	if midi_playback_manager.is_playing:
		var current_position = midi_playback_manager.position_ms

		# 检测循环播放重置（位置从大跳到小，说明循环了）
		if _seek_suppress_loop_frames > 0:
			_seek_suppress_loop_frames -= 1
		elif _is_playback_looped(current_position):
			GLogger.info("Loop detected: %.1f -> %.1f ms, resetting noteDisplayers" % [last_position_ms, current_position], "TrackView")
			_reset_player()

		# 更新当前时间
		_set_display_current_time(current_position)
		# 更新当前 tick（从 position 获取）
		current_tick = int(midi_playback_manager.position)
		# 记录本帧位置
		last_position_ms = current_position

	super._process(delta)

## 是否发生整曲回绕（用于重置音符显示）
func _is_playback_looped(current_position: float) -> bool:
	var back := last_position_ms - current_position
	if back <= 0.0:
		return false
	var dur := midi_playback_manager.get_backend_duration_ms()
	if dur <= 0.0:
		return back >= 5000.0
	if last_position_ms >= dur - 3000.0:
		return back >= 1000.0
	return back >= dur * 0.5

## 窗口/应用重新获得焦点：同步循环检测基准
func _on_focus_regained() -> void:
	if midi_playback_manager == null:
		return
	# 音频设备可能在后台被系统抢占，重建后位置会归零，此时应按"新起点"重置显示
	if not midi_playback_manager.is_playing:
		last_position_ms = 0.0
		_seek_suppress_loop_frames = 30
		return
	last_position_ms = midi_playback_manager.position_ms
	current_tick = int(midi_playback_manager.position)
	_seek_suppress_loop_frames = 30
	%MasterNoteDisplayer.reset_playhead_position(last_position_ms)
	for track in list_items:
		if track.note_display:
			track.note_display.reset_playhead_position(last_position_ms)
	_set_display_current_time(last_position_ms)
	GLogger.info("Focus regained: resynced loop baseline to %.1f ms" % last_position_ms, "TrackView")

func _notification(what: int) -> void:
	# 节点初始化早期也会收到这些通知，此时 @onready 成员尚未赋值，访问会中断 autoload 初始化
	if midi_playback_manager == null or ui_stat_mgr == null \
			or get_node_or_null("%MasterNoteDisplayer") == null:
		return
	# 只在 Android 切后台时停显示：该平台主循环随渲染线程挂起，_process 不再运行。
	# 桌面端不因失焦停——系统媒体浮层/音量面板弹出同样夺走焦点（且浮层存活期间焦点
	# 不会回到游戏），按失焦判断会把画面停住，看起来像卡死。桌面端同时运行其他程序
	# 是常态，失焦不代表该停。
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_set_note_displayers_process(false)
		# 切后台可能被系统回收：把还没到点的去抖保存立刻落盘
		flush_config_save()
	elif what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
		_on_focus_regained()
		if ui_stat_mgr.current_state == work_state and midi_playback_manager.is_playing:
			_set_note_displayers_process(true)

func _gui_input(event: InputEvent) -> void:
	super._gui_input(event)

# 初始化主音符显示器（显示所有音符，不按轨道启用状态过滤）
func _init_master_note_displayer() -> void:
	
	if current_midi_data == null:
		push_warning("No MIDI data loaded")
		return
	
	_reset_player()

	# 获取所有音符
	if _all_buckets.is_empty():
		push_warning("No notes found in selected tracks")
		return
	
	# 推荐轨道的首次应用与 _track_config_initialized 标记已在 set_current（显示侧重合）中完成
	# TrackView 只需根据已恢复的 selected_track_configs 显示 UI（由 restore_midi_ui_config 处理）
	# 这里仅记录日志，不再重复应用推荐轨道
	if current_midi_data.is_track_config_initialized():
		GLogger.info("MIDI config already initialized: %d tracks have enabled channels" %
			current_midi_data.selected_track_configs.size(), "TrackView")
	else:
		# 理论上不应走到这里（set_current 已设置 _track_config_initialized=true），防御性日志
		push_warning("[TrackView] Unexpected: track config not initialized, selected_track_configs may be incomplete")
	
	# 统计音符总数（从 buckets 汇总）
	var total_notes = 0
	for bucket in _all_buckets:
		total_notes += bucket.notes.size()
	GLogger.info("Master note displayer: %d total notes across %d buckets" % [total_notes, _all_buckets.size()], "TrackView")
	# 初始化主音符显示器（传入所有 buckets + max_end_tick 从 MidiData 直接读取），随后按 selected_track_configs 过滤可见性
	%MasterNoteDisplayer.init_displayer_with_buckets(self, _all_buckets, current_midi_data.max_end_tick)
	if not current_midi_data.selected_track_configs.is_empty():
		%MasterNoteDisplayer.sync_from_midi_data(current_midi_data)

## 按 (track, channel) 分组构建 TrackNoteBucket
## groups 直接读 set_parsed_soa 构建的 runtime_track_channel_notes（与 SOA 强一致），只读复用；
## 仅当缓存缺失/空分组时才从 SOA 兜底重建并回写
func _build_buckets() -> void:
	_all_buckets.clear()
	var soa := current_midi_data.notes_soa
	var use_soa := soa != null and soa.size() > 0
	# 分组唯一权威来源是 set_parsed_soa 与 SOA 一并构建的 runtime_track_channel_notes（与 SOA 强一致）。
	# 只读复用，不再每次进入重复 O(N) 重建；仅当缓存缺失/空分组时才从 SOA 兜底重建。
	var groups: Dictionary = current_midi_data.runtime_track_channel_notes
	if groups.is_empty() and use_soa:
		groups = soa.grouped_indices()
		current_midi_data.runtime_track_channel_notes = groups
	# 每个 (track, channel) 的最大音符时长（tick）：供每桶收紧窗口回溯下限
	var group_max_dur: Dictionary = {}
	var parse_key: String = current_midi_data.midi_file_path
	if not parse_key.is_empty() and MidiCore != null and MidiCore.HasParsed(parse_key):
		group_max_dur = MidiCore.GetGroupMaxDurationTicks(parse_key)
	for key in groups:
		var parts = key.split(":")
		var track_idx = int(parts[0])
		var channel = int(parts[1])
		var indices = groups[key]

		var bucket = NoteDisplayer.TrackNoteBucket.new()
		bucket.track_index = track_idx
		bucket.channel = channel
		bucket.hue = MidiTrack.colors_set[track_idx % MidiTrack.colors_set.size()].h
		bucket.color = Color.from_hsv(bucket.hue, 1, 0.9, 0.8)
		bucket.max_duration_ticks = float(group_max_dur.get(key, 0))
		# 统一透传到 bucket：soa != null 时 indices 为 PackedInt32Array（SOA 索引），显示路径
		# 只读直引 bucket.soa，不物化全量 22w NoteEvent（音符数据唯一来源仍是 SOA）
		bucket.notes = indices
		bucket.soa = soa if use_soa else null
		_all_buckets.append(bucket)
	# SOA 来源数组已按 start_tick 升序，每组内天然有序，无需再 sort
	var diag_total := 0
	for b in _all_buckets:
		diag_total += b.notes.size()
	GLogger.info("Build buckets: soa_size=%d use_soa=%s buckets=%d total_notes=%d" %
		[soa.size() if soa != null else -1, use_soa, _all_buckets.size(), diag_total], "TrackView")

func _init_track_note_displayer(track_scene: MidiTrack, source_bucket: NoteDisplayer.TrackNoteBucket) -> void:
	if track_scene.note_display == null:
		return

	if source_bucket.notes.is_empty():
		push_warning("No notes found for track %d channel %d" % [source_bucket.track_index, source_bucket.channel])
		return

	# 子 displayer 不再独立推算：生命周期/计数/计时统一由 master 推进，
	# 共享 master 的 bucket + 活动音符数组，绘制时按自身几何换算
	var child := track_scene.note_display
	child.is_master = false
	var max_end_tick := current_midi_data.max_end_tick if current_midi_data != null else 0.0
	child.init_displayer_with_buckets(self, [source_bucket], max_end_tick)
	%MasterNoteDisplayer.register_child(child, source_bucket.track_index, source_bucket.channel)

	GLogger.info("Track %d Channel %d: %d notes (time-sorted)" %
		[source_bucket.track_index, source_bucket.channel, source_bucket.notes.size()], "TrackView")

# 重置音符显示器索引
func _reset_player() -> void:	
	current_tick = 0
	last_position_ms = 0.0
	_set_display_current_time(0)

	# 重置音符显示器位置
	%MasterNoteDisplayer.reset_playhead_position(0)
	for track in list_items:
		if track.note_display:
			track.note_display.reset_playhead_position(0)

## 初始化新MIDI的轨道音量为50%
## 只在首次加载MIDI时调用（如果没有保存过音量配置）
func _initialize_track_volumes_for_new_midi() -> void:
	if current_midi_data == null or midi_playback_manager == null:
		return
	
	# 检查是否已有音量配置（旧MIDI或已保存过）
	if not current_midi_data.track_channel_volume_config.is_empty():
		# 已有配置，跳过初始化
		return
	
	# 新MIDI：为所有已创建的轨道初始化音量为50%（0.5线性值）
	var initialized_count = 0
	for track_item in list_items:
		if track_item is MidiTrack:
			var track_idx = track_item.track_index
			var channel = track_item.track_channel
			
			# 设置默认音量为50%（0.5）
			var default_volume = 0.5
			midi_playback_manager.set_track_channel_volume(track_idx, channel, default_volume)
			current_midi_data.set_track_channel_volume(track_idx, channel, default_volume)
			initialized_count += 1
	
	GLogger.info("Initialized %d tracks with default volume 50%%" % initialized_count, "TrackView")

## 标记一次「用户显式改动」并去抖落盘（供子控制器调用）。
## 只有真的改了值才调用它：退出本页时只 flush 这些改动，不会整份重写。
func schedule_config_save() -> void:
	if _config_persistence != null and current_midi_data != null:
		_config_persistence.schedule_save_midi_config()

## 立即把当前 MIDI 配置落盘（取消待执行的去抖保存）。
## 离开本页、切后台、退出应用时调用：这些时刻之后配置可能立刻被读取或被进程丢弃。
func flush_config_save() -> void:
	if _config_persistence != null and current_midi_data != null:
		_config_persistence.flush_save()

# 页面状态回调
func _on_ui_state_changed(old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> void:
	if old_state == work_state and current_midi_data != null:
		flush_config_save()

	# 去播放器页 / 设置页都不算退出播放
	if old_state == work_state \
			and new_state != UIStateManager.UIState.MUSIC_PLAYER_VIEW \
			and new_state != UIStateManager.UIState.SETTINGS_VIEW:
		ServiceHub.playback.unregister_view(self)
		if midi_playback_manager:
			if new_state == ui_stat_mgr.UIState.MIDI_VIEW:
				midi_playback_manager.stop()
				_cleanup()

		_set_note_displayers_process(false)
		# 收起主面板的展开状态
		%ExpandBtn.button_pressed = false

	# 进入本视图时接管系统媒体控制（切后台继续播放由 miniaudio 音频线程维持）
	if new_state == work_state:
		ServiceHub.playback.register_view(self)

	# Reload MIDI when returning from settings (handles backend switch)
	if old_state == ui_stat_mgr.UIState.SETTINGS_VIEW and new_state == work_state:
		if current_midi_data:
			midi_playback_manager.begin_preview_session(
				midi_playback_manager.chart_key_of(current_midi_data))
			midi_playback_manager.claim_session(self)
			# 若本次退出设置触发了音源重载，须等重载完成后再 resume
			if midi_playback_manager.is_soundfont_reload_pending():
				if not midi_playback_manager.soundfont_reload_completed.is_connected(_on_soundfont_reload_completed):
					midi_playback_manager.soundfont_reload_completed.connect(_on_soundfont_reload_completed)
			else:
				_resume_after_settings_return()

## 音源重载完成后再续播（避免人声被重载回调二次重启）
func _on_soundfont_reload_completed() -> void:
	if midi_playback_manager.soundfont_reload_completed.is_connected(_on_soundfont_reload_completed):
		midi_playback_manager.soundfont_reload_completed.disconnect(_on_soundfont_reload_completed)
	_resume_after_settings_return()

## 从设置返回后真正续播（音源已就绪）
func _resume_after_settings_return() -> void:
	if current_midi_data == null:
		return
	var resume_pos_ms = midi_playback_manager.position_ms
	midi_playback_manager.resume()
	# 音源重载会把后端合成器位置清零：续播后立即恢复到暂停时的位置，避免从头重播
	if resume_pos_ms > 0.001:
		midi_playback_manager.seek(resume_pos_ms)
	# 音源仍在后台加载/切换时，resume() 会推迟续播：轨道显示也一并延后，
	# 待 deferred_play_resumed 信号（音源就绪、从头续播真正开始）再启动，避免静止音符。
	if not midi_playback_manager.deferred_play_pending:
		_set_note_displayers_process(true)
	# 显式续播跳转后抑制循环检测若干帧，避免回绕被误判为循环而重置到 0
	_seek_suppress_loop_frames = 30
	GLogger.info("Reloaded MIDI after returning from settings", "TrackView")

## 释放视图内部资源（列表项、音符数据），保留节点壳和信号连接
func _cleanup() -> void:
	clear_items()
	_all_buckets.clear()
	_set_note_displayers_process(false)

## 初始化Latency输入框（从MidiData读取偏移值）
func _init_latency_edit() -> void:
	if current_midi_data == null:
		return

	# 从MidiData读取人声偏移量并显示
	%VocalLatencyEdit.set_block_signals(true)
	%VocalLatencyEdit.text = str(int(current_midi_data.vocal_offset_ms))
	%VocalLatencyEdit.set_block_signals(false)

	# 将偏移值应用到PlaybackDisplay
	midi_playback_manager.set_vocal_offset_ms(current_midi_data.vocal_offset_ms)

## 人声偏移输入的合理上限（毫秒）：防止误输入极端值把人声 seek 到离谱位置
const VOCAL_OFFSET_LIMIT_MS := 30000

## 处理人声偏移输入框文本变化（正=人声领先，负=人声落后，与原版 thmix 一致）
func _on_latency_changed(new_text: String) -> void:
	if current_midi_data == null or midi_playback_manager == null:
		return

	# 验证输入（is_valid_int 已接受前导负号，如 "-50"）
	var offset_ms: int = 0
	if not new_text.is_empty():
		if new_text.is_valid_int():
			offset_ms = clampi(int(new_text), -VOCAL_OFFSET_LIMIT_MS, VOCAL_OFFSET_LIMIT_MS)
		else:
			# 如果输入无效，恢复为之前的值
			%VocalLatencyEdit.set_block_signals(true)
			%VocalLatencyEdit.text = str(int(current_midi_data.vocal_offset_ms))
			%VocalLatencyEdit.set_block_signals(false)
			return

	# 更新MidiData中的偏移值
	current_midi_data.vocal_offset_ms = offset_ms
	# 显式改动：去抖落盘
	_config_persistence.schedule_save_midi_config()

	# 应用到PlaybackDisplay
	midi_playback_manager.set_vocal_offset_ms(offset_ms)

	# 如果人声正在播放，立即应用偏移
	if midi_playback_manager.is_playing:
		midi_playback_manager.apply_vocal_offset()

	GLogger.info("vocal offset changed to %d ms" % offset_ms, "TrackView")

## 缓存上次提取乐器列表时使用的 SoundFont 路径
## 乐器列表只依赖 SoundFont（与 MIDI 文件无关），同 SoundFont 下无需重复提取
var _instruments_soundfont_path: String = ""

## 从当前加载的 MIDI 和 SoundFont 提取可用的乐器选项
func _extract_instruments_from_midi() -> void:
	if midi_playback_manager == null:
		return

	# 缓存命中：SoundFont 未变且已提取过，直接跳过
	var current_sf_path: String = midi_playback_manager.current_soundfont_path
	if not current_sf_path.is_empty() and current_sf_path == _instruments_soundfont_path \
			and not instrument_options.is_empty():
		return

	var presets_list = midi_playback_manager.get_presets_list()

	if presets_list.is_empty():
		GLogger.warning("No presets available from SoundFont", "TrackView")
		instrument_options = ["Unknown (B0:P0)"]
		regular_instruments = instrument_options.duplicate()
		drum_instruments = []
		return

	# 清空之前的列表
	instrument_options.clear()
	regular_instruments.clear()
	drum_instruments.clear()
	
	var seen_options = {}  # 用于去重
	var entries: Array = []  # 收集 {display_name, bank, program}，填充前统一排序

	for preset in presets_list:
		var bank = preset["bank"]
		var program = preset["program"]
		var preset_name = preset["name"].strip_edges()
		
		if preset_name.is_empty():
			preset_name = "#%d" % program
		
		# 构建显示名称："乐器名 (BX:PY)"
		var display_name = "%s (B%d:P%d)" % [preset_name, bank, program]
		
		# 去重
		if seen_options.has(display_name):
			continue
		seen_options[display_name] = true
		entries.append({"display_name": display_name, "bank": bank, "program": program})

	# 固定排序：按 16 乐器大类分组，同类内 program 升序，再按 bank 升序
	entries.sort_custom(func(a, b):
		var cat_a: int = InstrumentCategory.get_category(a["bank"], a["program"])
		var cat_b: int = InstrumentCategory.get_category(b["bank"], b["program"])
		if cat_a != cat_b:
			return cat_a < cat_b
		if a["program"] != b["program"]:
			return a["program"] < b["program"]
		return a["bank"] < b["bank"]
	)

	for entry in entries:
		# 根据 GM/GS/GM2 bank 分类；部分 SoundFont 将 kit 放在 B120 而非 B128。
		if InstrumentCategory.is_drum_bank(entry["bank"]):
			# 鼓组乐器
			drum_instruments.append(entry["display_name"])
		else:
			# 常规乐器
			regular_instruments.append(entry["display_name"])
		# 全局列表包含所有
		instrument_options.append(entry["display_name"])

	GLogger.info("已提取 %d 个常规乐器, %d 个鼓组乐器" %
		[regular_instruments.size(), drum_instruments.size()], "TrackView")

	# 提取成功后记录所用 SoundFont 路径，供下次进入时跳过重复提取
	_instruments_soundfont_path = current_sf_path

## 根据 MIDI 数据设置轨道的正确乐器
func _set_track_instrument_from_midi_data(track_scene: MidiTrack, track_idx: int, channel: int) -> void:
	if current_midi_data == null or midi_playback_manager == null:
		return
	
	# 首先检查是否有用户覆盖
	var override_instr = current_midi_data.get_track_channel_instrument_override(track_idx, channel)
	var bank: int
	var program: int
	var preset_name: String
	
	if not override_instr.is_empty():
		# 使用用户覆盖的乐器
		bank = override_instr.get("bank", 0)
		program = override_instr.get("program", 0)
		preset_name = str(override_instr.get("name", ""))
		if preset_name.is_empty():
			preset_name = midi_playback_manager.get_preset_name(program, bank)
		GLogger.info("Track %d Channel %d: 使用用户覆盖乐器 %s" % [track_idx, channel, preset_name], "TrackView")
	else:
		# 只读当前 MIDI 的原始乐器：后端运行时覆盖表在 play_song 重载前仍是上一首的，不能用来显示
		var instrument_info = midi_playback_manager.get_original_track_channel_instrument(track_idx, channel)
		bank = instrument_info.get("bank", 0)
		program = instrument_info.get("program", 0)
		preset_name = midi_playback_manager.get_preset_name(program, bank)
		if preset_name.is_empty():
			preset_name = "#%d" % program  # 音源里没有该 bank/program（如部分 GS bank）

	# 构建显示名称
	var display_name = "%s (B%d:P%d)" % [preset_name, bank, program]

	# 根据初始乐器设置轨道大类图标（区域由 InstrumentCategory 计算）
	track_scene.set_instrument_category(InstrumentCategory.get_category(bank, program))

	# 设置菜单按钮显示当前乐器并高亮对应大类（默认显示使用中的乐器）
	track_scene.set_current_instrument(InstrumentCategory.get_category(bank, program), display_name)

	GLogger.info("轨道 %d 通道 %d: 设置乐器为 '%s' (program: %d, bank: %d)" %
		[track_idx, channel, preset_name, program, bank], "TrackView")

## 当SoundFont变更时，重新提取乐器列表并更新UI
func _on_soundfont_changed(soundfont_path: String) -> void:
	GLogger.info("SoundFont changed: %s" % soundfont_path, "TrackView")

	# 重新提取乐器列表
	_extract_instruments_from_midi()

	# 更新所有现有的MidiTrack UI项的乐器选项
	_refresh_all_track_instruments()

## 音源未就绪时推迟的续播在音源就绪后真正开始：启动轨道音符显示
## （此前为避免静止音符而延后，待 MIDI 从头续播真正推进位置后再显示）
func _on_deferred_play_resumed() -> void:
	if _owns_session():
		_set_note_displayers_process(true)
	# 进页时因音源未就绪而被推迟的"保持进度"在这里落地（见 _load_midi 末尾）
	if _pending_resume_pos_ms >= 0.0:
		var pos := _pending_resume_pos_ms
		_pending_resume_pos_ms = -1.0
		_seek_to(pos)

## 当乐器列表变更时，快速更新所有MidiTrack的选项
func _refresh_all_track_instruments() -> void:
	GLogger.info("Refreshing all track instrument options", "TrackView")

	if current_midi_data == null:
		return

	for item in list_items:
		if item is MidiTrack:
			item.refresh_instrument_options(regular_instruments, drum_instruments)
			GLogger.info("Updated instrument options for track %d channel %d" % [item.track_index, item.track_channel], "TrackView")

# ===== 全页唯一的乐器菜单 =====

## 音轨行按下乐器按钮时调用：把共用菜单弹到那个按钮下方。
## options 是该行当前可用的乐器列表（鼓轨与常规轨可能不同），菜单按它的指纹决定要不要重建。
func request_instrument_menu(track: Node, anchor: Control, options: Array,
		current_display: String) -> void:
	if track == null or anchor == null:
		return
	if _instrument_menu == null or not is_instance_valid(_instrument_menu):
		_instrument_menu = InstrumentMenuLib.new()
		_instrument_menu.name = "InstrumentMenu"
		add_child(_instrument_menu)
	if _instrument_menu.has_method("apply_theme"):
		_instrument_menu.call("apply_theme")
	_instrument_menu.open_for(track, anchor, options, current_display)
