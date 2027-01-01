extends ViewBase

class_name PlayView

## 播放相关枚举（换曲入口的 SongMode 等；真值在 C# MeltySynth）
const PlaybackTypesLib := preload("res://Game/PlaybackTypes.gd")
## 预卷与正式游玩会话控制（起播、倒计时、暂停/继续、预卷交接）
const PlaySessionLib := preload("res://UI/Views/PlayView/PlaySession.gd")
## 准备信息面板与暂停菜单表现控制
const PlayPauseMenuLib := preload("res://UI/Views/PlayView/PlayPauseMenu.gd")
const ReplayDiagnosticsLib := preload("res://Game/ReplayDiagnostics.gd")
## 回放控制条脚本（纯代码构建，1920x1080 设计基准）
const ReplayControlBarLib := preload("res://UI/Views/PlayView/ReplayControlBar.gd")

## 结算界面返回演奏并重开一局时触发（LT_Btn 在 SCORE_VIEW 点击触发）
signal retry_pressed

# 音符显示区
@onready var flow_area: Control = %FlowArea
# 背景节点自管（ViewBackground 脚本挂在 Background 上）：封面/模糊/暗化/闪光都在那边
@onready var bg: ViewBackground = %Background

const DIFFICULTY_CFG_KEY: String = "difficulty"

var current_midi: MidiData = null
## play_result 仅作为传递给 ScoreView 的展示数据容器
var play_result: ScoreView.ScoreData = null

@onready var playback_mgr: PlaybackDisplay = ServiceHub.playback
@onready var key_sequence_mgr: KeySequenceManager = ServiceHub.keys
@onready var score_calc: ScoreCalculator = ServiceHub.scoreCalc

var midi_start_time: float = 0.0

## 本次游玩开始时间（毫秒，墙钟），用于计算游玩时长统计
var _play_start_time: int = 0

## 演奏模式标志：true = 演奏模式（响应键盘触发音符），false = 听奏模式（MIDI只在背景播放）
var play_mode: bool = true

var _is_finishing_game: bool = false

## 退出请求进行中标记：网络上传与状态切换之间不再 await，但按钮仍可能被连点，
## 用它把同一局的多次退出请求折叠成一次，避免连续回退多级页面
var _is_quitting: bool = false

## 本局流程阶段：准备 →（暂停等待）→ 预卷/正式游玩。
enum GamePhase { IDLE, PREPARING, READY_WAIT, RUNNING }

## 当前流程阶段。
var _phase: GamePhase = GamePhase.IDLE
## 预卷与正式游玩会话。
var _play_session: PlaySessionLib = null
## 准备信息面板与暂停菜单控制。
var _play_menu: PlayPauseMenuLib = null

## 自定义 HUD 编辑模式：进入打歌页但不播放，只调 HUD 布局
var _hud_edit_mode: bool = false
@onready var _hud_editor: HudEditor = %HudEditor

## 游戏代次：每次 _prepare_game 自增，用于让已启动的 _on_game_finished 协程在
## 用户重试（仍停留在 PLAY_VIEW）时失效，避免等待结束后被强切回 ScoreView
var _game_generation: int = 0

## 同谱面后跨场景初始化的复用状态：重试或限制重来时保留，离开打歌页去其它页面或结算页再离开时失效
var _reuse_session_valid: bool = false

## 本次游玩是否开启 AUTO 模式（开局时快照，AUTO 模式成绩不上传）
var _is_auto_mode_play: bool = false

## Phase 0 只在内存中保留本局回放与自校验结果；Phase 1 再由结算上传会话接管。
var _replay_recorder: ReplayRecorderNative = null
var _pending_replay_blob: PackedByteArray = PackedByteArray()
var _pending_replay_self_check: Dictionary = {}

# ---- 回放查看模式（从成绩详情进入，独立于正常游玩流程） ----
var _replay_active: bool = false
var _replay_paused: bool = false
var _replay_ended: bool = false
var _replay_speed: float = 1.0
var _replay_touch_points_visible: bool = true
var _replay_lane_count_override: int = 0
var _replay_judgments: Array = []
var _replay_score_updates: Array = []
var _replay_claim: Dictionary = {}
var _replay_verify_diffs: Array = []
var _replay_verify_ok: bool = true
var _replay_total_ms: float = 0.0
var _replay_clock_ms: float = 0.0
var _replay_judgment_idx: int = 0
var _replay_score_update_idx: int = 0
var _replay_prev_total: int = 0
var _replay_stats: Dictionary = {}
## 本帧内已应用但尚未对应分数更新的判定（回放 HUD 展示用）
var _replay_bar: Control = null
var _replay_bar_root: Control = null

## 游玩限制（Full Combo / All Perfect）失败后的重试流程：
## 判定出现会导致重试的结果时，FlowArea 播放减速/闪烁演出，本页停止歌曲并在此倒计时，
## 动画结束后自动重开本局（不进入结算、不上传成绩）。
const LIMIT_RETRY_DELAY_SEC: float = 2.0
var _limit_retry_active: bool = false
var _limit_retry_elapsed: float = 0.0

## position stall 检测：当 loop=false 时 MIDI 播放结束后 position 被 clamp 到 midiFile.Length
## 若 duration_ms 与 midiFile.Length 不一致，进度条可能永远无法达到 max_value
## 通过检测 position 停止增长来触发游戏结束
var _last_playback_position: float = -1.0
var _position_stall_frames: int = 0
const _PLAYBACK_STALL_THRESHOLD := 30  # 30帧 ≈ 0.5秒

########## 配置参数 #############
# 有一部分配置参数在flow_area里面
var lane_count: int = 12
var lane_padding: int = 100 # 左右填充安全区
var keyboard_mode: bool = false
# 每个轨道一个绑定 token（0 = 该轨道未绑定），编码见 ConfigParser
var lane_tokens: Array[int] = []
# 绑定 token → 轨道索引（输入端 O(1) 查表）
var lane_by_token: Dictionary = {}
var key_display_names: Array[String] = []

var judge_line_offset_y: int = 250

# 光柱特效不透明度
var beam_alpha: float = 0.5
# 交替轨道颜色（仅键盘模式生效，开启时覆盖音符颜色及轨道光效颜色）
var keyboard_alt_color: bool = true
var keyboard_alt_color_count: int = 2
var keyboard_alt_colors: Array[Color] = [Color.RED, Color.BLUE] # 交替颜色序列，颜色数量可大于轨道数一半（多余的不会被用到）
# 左右间距（像素；键盘模式且键位数为偶数时在中间额外加此间距，分隔左右手）
var keyboard_mode_gap: int = 0
# 轨道分隔线（仅键盘模式生效，相邻轨道之间与两端生成竖线）
var keyboard_lane_separator: bool = false

#################################

## 演奏界面（舞台 + 其上的菜单/歌曲信息/背景遮罩）整体恒为深色，
## 因此其文字与图标必须固定为浅色，不能跟随主题的 text_primary
## （浅色模式下 text_primary 会翻成深色，落在深色舞台上就会「深底深字」不可读）。
## 用一个仅覆盖文字/图标色的局部 Theme 挂在根节点上，UI 组件的样式框仍向上回落主 Theme。
const STAGE_TEXT := Color("#F2F5FB")
const STAGE_TEXT_DIM := Color("#A6B1C9")

func _apply_stage_theme() -> void:
	var t := Theme.new()
	for type in ["Label", "Button", "OptionButton", "CheckBox", "CheckButton"]:
		t.set_color("font_color", type, STAGE_TEXT)
	for type in ["Button", "OptionButton"]:
		t.set_color("font_hover_color", type, STAGE_TEXT)
		t.set_color("font_pressed_color", type, STAGE_TEXT)
	t.set_color("font_hover_pressed_color", "Button", STAGE_TEXT)
	t.set_color("font_disabled_color", "Button", STAGE_TEXT_DIM)
	t.set_color("icon_disabled_color", "Button", Color(STAGE_TEXT_DIM.r, STAGE_TEXT_DIM.g, STAGE_TEXT_DIM.b, 0.85))
	# 局部 Theme 里只写了颜色，样式框回落到主 Theme —— 而主 Theme 的禁用框是 surface_low（浅色下几乎白），
	# 压在深色舞台上会变成一块"亮膏药"。这里给舞台按钮配一个透明的深色禁用框。
	var stage_disabled := StyleBoxFlat.new()
	stage_disabled.bg_color = Color(1, 1, 1, 0.06)
	stage_disabled.set_corner_radius_all(10)
	stage_disabled.set_content_margin_all(8)
	stage_disabled.corner_detail = 5
	t.set_stylebox("disabled", "Button", stage_disabled)
	t.set_color("font_focus_color", "OptionButton", STAGE_TEXT)
	# 图标为白色描线，深色舞台上保持浅色即正确观感
	t.set_color("icon_normal_color", "Button", STAGE_TEXT)
	t.set_color("icon_hover_color", "Button", STAGE_TEXT)
	t.set_color("icon_pressed_color", "Button", STAGE_TEXT)
	theme = t

func _enter_tree() -> void:
	# 舞台固定使用浅色文字/图标（与外观模式无关）。
	# 必须在 _enter_tree 里挂：子节点（含 TextScrollHelper 自绘滚动文字）的 _ready 先于本节点 _ready 执行，
	# 若拖到 _ready 才设置，子节点会先按主主题（浅色模式下是深字）解析并缓存文字色，导致黑底上出现深字。
	_apply_stage_theme()

## 主题刷新：同步 HUD 与 HUD 编辑器的主题样式（暂停菜单沿用舞台自身的暗色遮罩）
func apply_theme() -> void:
	if not is_inside_tree():
		return
	%Hud.apply_theme()
	if _hud_editor.has_method("apply_theme"):
		_hud_editor.call("apply_theme")

func _on_view_ready() -> void:
	# 打歌期间背景改用静态同色调渐变，省掉全屏实时渐变着色开销
	bg.set_realtime_motion(false)
	# 从配置加载键盘和轨道相关的参数
	# 歌曲/谱面名称、作者与难度为业务数据，关闭自动翻译原样显示
	for node in [%Album, %Song, %Artist, %MidiName, %MidiAuthor, %Difficulty]:
		(node as Control).auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	_load_lane_parameters()
	_load_note_skin_setting()

	if playback_mgr == null:
		GLogger.error("PlaybackDisplay 未初始化，无法创建打歌会话", "PlayView")
		return
	_play_session = PlaySessionLib.new(playback_mgr)
	_play_menu = PlayPauseMenuLib.new(%CenterBackground, %PauseMenu)

	# 窗口大小变化
	get_window().size_changed.connect(_init_lane_display)
	if not get_viewport().size_changed.is_connected(_apply_overlay_design_scale):
		get_viewport().size_changed.connect(_apply_overlay_design_scale)
	_apply_overlay_design_scale()
	_apply_overlay_design_scale.call_deferred()
	# 窗口焦点变化仅在移动端作为切后台处理；桌面端窗口失焦不代表音频被打断，不据此暂停
	if _uses_window_focus_pause() and not get_window().focus_exited.is_connected(_on_window_focus_exited):
		get_window().focus_exited.connect(_on_window_focus_exited)

	EvtBus.start_game_with.connect(_prepare_game)
	if not EvtBus.start_replay_with.is_connected(_on_start_replay_with):
		EvtBus.start_replay_with.connect(_on_start_replay_with)
	EvtBus.import_started.connect(_on_import_started)
	UiStatMGR.state_changed.connect(_on_state_changed)
	_on_state_changed(UiStatMGR.UIState.NONE, UiStatMGR.current_state)

	flow_area.note_judged.connect(_on_note_judged)
	flow_area.long_hold_progress.connect(_on_long_hold_progress)
	if not flow_area.limit_failed.is_connected(_on_limit_failed):
		flow_area.limit_failed.connect(_on_limit_failed)
	flow_area.parent_node = self

	# HUD 展示层回调（结算检测 / 背景闪光请求 / 暂停按钮）
	%Hud.game_finished_requested.connect(_on_hud_progress_finished)
	%Hud.flash_requested.connect(bg.flash)
	%Hud.pause_requested.connect(_on_hud_pause_requested)
	%Retry.pressed.connect(func ():
		_prepare_game()
	)
	retry_pressed.connect(func ():
		_prepare_game()
	)
	
	# 【midi_finished 的订阅跟随"本页是否活跃"，见 _set_game_signal_subscribed】
	# 它是**后端全局**信号：播放器页（唯一合法的背景播放页）放完一首时同样会发。
	# 常驻订阅会让播放器页的歌一放完就触发本页的结算流程 —— 它内部会 stop() 掉
	# 后端播放，直接把播放器页的"播完自动下一首"杀死。故进入本页才订阅、离开即退订。
	_set_game_signal_subscribed(UiStatMGR.current_state == UIStateManager.UIState.PLAY_VIEW)
	# 音频焦点（Android）：焦点丢失即刻暂停，焦点归还时才恢复 —— 后者是恢复音频设备
	# 唯一可能成功的时刻，比"音频钟停滞 0.5s 后拆桥重建"既快又准。
	if playback_mgr.has_signal("audio_focus_changed") \
			and not playback_mgr.audio_focus_changed.is_connected(_on_audio_focus_changed):
		playback_mgr.audio_focus_changed.connect(_on_audio_focus_changed)
	# 音频设备失效/恢复：失效时强制暂停并压住结算，恢复后由 C# 原位重启或整桥重建。
	if playback_mgr.has_signal("audio_device_lost") \
			and not playback_mgr.audio_device_lost.is_connected(_on_audio_output_lost):
		playback_mgr.audio_device_lost.connect(_on_audio_output_lost)
	if playback_mgr.has_signal("audio_device_recovered") \
			and not playback_mgr.audio_device_recovered.is_connected(_on_audio_output_recovered):
		playback_mgr.audio_device_recovered.connect(_on_audio_output_recovered)
	
	# 从配置加载演奏模式设置
	_load_play_mode_setting()
	
	# 连接配置变更信号
	if not EvtBus.config_changed.is_connected(_on_lane_config_changed):
		EvtBus.config_changed.connect(_on_lane_config_changed)
	if not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)

## 转场：整页淡入淡出。比常规慢（0.45s），用于掩盖打歌页首次布局的成本。
func _play_enter() -> Tween:
	return AniMGR.animate_fade_in(self, 0.45, "%s_in" % name)

func _play_exit() -> Tween:
	return AniMGR.animate_fade_out(self, 0.45, "%s_out" % name)

## 按设计画布对齐覆盖层：HUD 固定为 1080 设计尺寸，不受 UI 缩放影响；
## 准备/暂停遮罩限制最大为 1.0 倍，避免高倍率下超出屏幕
func _apply_overlay_design_scale() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport_rect().size
	var k_raw := ThemeMGR.get_design_scale(vp)
	var hud: Control = %Hud
	var design_hud := vp / k_raw
	var margin := 10.0
	hud.anchor_left = 0.0
	hud.anchor_top = 0.0
	hud.anchor_right = 0.0
	hud.anchor_bottom = 0.0
	hud.offset_left = margin * k_raw
	hud.offset_top = 0.0
	hud.offset_right = margin * k_raw + design_hud.x - margin * 2.0
	hud.offset_bottom = design_hud.y
	hud.offset_transform_enabled = true
	hud.offset_transform_visual_only = false
	hud.offset_transform_pivot = Vector2.ZERO
	hud.offset_transform_pivot_ratio = Vector2.ZERO
	hud.offset_transform_scale = Vector2(k_raw, k_raw)
	var overlay: Control = %CenterBackground.get_node("VBox") as Control
	ThemeMGR.apply_design_canvas(overlay, vp, 1.0)
	if _replay_bar_root != null and is_instance_valid(_replay_bar_root):
		ThemeMGR.apply_design_canvas(_replay_bar_root, vp)

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_auto_pause_on_background("app_notification_%d" % what)
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT and _uses_window_focus_pause():
		_auto_pause_on_background("app_notification_%d" % what)

var current_time: float = 0
var max_time: float = 20

# 统一游玩时钟（毫秒）：单调墙钟推进，渲染位置与判定共用同一口径；音频钟只负责播放与同步
var _game_clock_ms: float = 0.0
# 上次推进墙钟的单调时钟读数（微秒）
var _game_clock_last_usec: int = 0
# 需要硬锚定（开始播放/暂停恢复/预卷交接时对齐音频钟，避免大跳）
var _game_clock_needs_anchor: bool = true
# 音频钟与墙钟偏差超过此值时直接硬同步，避免长时间分叉
const _CLOCK_HARD_SYNC_MS := 120.0
# 小偏差死区内不校正，避免音频钟抖动传导到画面
const _CLOCK_SOFT_DEADBAND_MS := 1.0
# 死区外按偏差比例慢速校正，并限制单帧校正量避免可见跳变
const _CLOCK_SOFT_RATE := 0.05
const _CLOCK_SOFT_MAX_MS := 2.0
# 起播对齐保持（毫秒，>0 生效）：音频钟被钉在 0（设备延迟补偿）期间让墙钟跟着停，
# 避免渲染钟抢跑到音频前面（表现为音符生成点偏低、到线了却没声音）。
# 提前起播把这段推迟到预卷剩余段里消化掉，正常路径交接时音频钟已经 ≈0，一帧内即解除；
# 这里的剩余额度只是"延迟估小"时的兜底。
const _HANDOFF_HOLD_MS := 100.0
var _game_clock_hold_ms: float = 0.0
# 方向 3（输入及时性）：演奏视图内关闭 Input 事件累积，触摸事件立即派发，
# 可减少 Godot 输入按帧合并带来的 0~16.7ms 延迟；退出播放视图时恢复原值。
var _saved_accumulated_input: bool = true
var _accumulated_input_override_active: bool = false

func _process(delta: float) -> void:
	# 自定义 HUD 编辑：不推进任何游玩逻辑（不读播放位置、不刷进度条）
	if _hud_edit_mode:
		return
	# 回放查看：独立时钟与时间线，不走正常游玩/预卷流程
	if _replay_active:
		_process_replay()
		return
	# 游玩限制失败：歌曲已停，等待演出结束后自动重开
	if _limit_retry_active:
		_limit_retry_elapsed += delta
		if _limit_retry_elapsed >= LIMIT_RETRY_DELAY_SEC:
			_limit_retry_active = false
			_limit_retry_elapsed = 0.0
			GLogger.info("限制失败重试动画结束，重新开局", "PlayView")
			_prepare_game()
		return
	# 暂停中音频栈崩溃：设备看门狗会修复音频桥并发 audio_device_recovered，
	# 该函数负责自动继续本局；此处不重复拉设备，避免与暂停态互相打架。
	if _audio_recovery_wait_sec >= 0.0:
		_audio_recovery_wait_sec += delta
		if _audio_recovery_wait_sec >= AUDIO_RECOVERY_NOTIFY_SEC:
			_audio_recovery_wait_sec = -1.0
			EvtBus.notify("音频设备暂时无法恢复，可点击本条提示返回", _on_quit_pressed)
	if not is_pause:
		if _is_finishing_game:
			# 游戏结束阶段：用delta模拟时间推进，让剩余音符自然下落
			current_time += delta * 1000.0
			_game_clock_ms = current_time
			_game_clock_needs_anchor = true
			flow_area.set_current_time(_game_clock_ms)
		else:
			# 预卷倒计时：主线程 delta 累加，显示负时间轴；设备与 sequencer 都停着，到期显式起播。
			# 起播后的显示链（hud/统一游玩钟/FlowArea）对预卷与正常播放一致执行——
			# 音符从屏幕上方落下正是靠预卷期间持续喂负位置。
			var clock_from_audio := false
			match _play_session.advance_pre_roll(delta * 1000.0):
				PlaySessionLib.AdvanceResult.COUNTDOWN:
					_set_game_clock_direct(-_play_session.pre_roll_remaining_ms)
				PlaySessionLib.AdvanceResult.HANDED_OFF:
					_apply_handoff_clock(_play_session.last_handoff_crossed)
					clock_from_audio = true
				PlaySessionLib.AdvanceResult.NONE:
					# 预卷暂停时不推进；已进入正式游玩后按音频钟推进
					clock_from_audio = _play_session.is_playing()
			if clock_from_audio:
				_update_game_clock_from_audio(delta)
			current_time = _game_clock_ms
			# 音频栈崩溃时判定钟由墙钟继续推进，不能让它把进度条推到曲终而误触发结算；
			# 转为强制暂停并让设备健康评估走恢复流程。
			if _play_session.is_playing() \
					and playback_mgr.is_playing \
					and playback_mgr.is_audio_output_failed():
				_on_audio_output_lost(-1)
				return
			%Hud.set_progress(current_time)
			# 统一游玩钟：渲染位置与判定共用同一时钟，音频钟只负责同步
			flow_area.set_current_time(_game_clock_ms)
		# 检测音频停滞：判定钟（current_time）已改为墙钟锚点推导，音频卡顿时不再停滞，
		# 故停滞检测必须改用音频回调钟（get_raw_position_ms）——音频中断/曲终时停止增长的是它。
		# 预卷倒计时期间音频设备刻意停着，raw 钟本就不动，检测不适用。
		# 暂停期间同理（raw 钟被冻结），必须跳过，否则会被误判成音频中断。
		if _play_session.is_playing() and not is_pause:
			var stall_clock_ms: float = playback_mgr.get_raw_position_ms() if playback_mgr else current_time
			if stall_clock_ms > 0.0 and abs(stall_clock_ms - _last_playback_position) < 0.5:
				_position_stall_frames += 1
				if _position_stall_frames >= _PLAYBACK_STALL_THRESHOLD:
					_position_stall_frames = 0
					# 区分曲终与音频中断：播放位置被后端 clamp 到 midiFile.Length，
					# 以实际后端总时长为主、解析器 duration_ms 为辅判定曲终（两者可能不一致）
					var backend_ms: float = playback_mgr.get_backend_duration_ms() if playback_mgr else 0.0
					var at_end: bool = (current_midi != null and current_time >= current_midi.duration_ms - 100.0) \
							or (backend_ms > 0.0 and current_time >= backend_ms - 100.0)
					if at_end:
						if playback_mgr and playback_mgr.is_audio_output_failed():
							GLogger.warning("播放位置停滞在末尾 %.1fms，等待音频恢复" % current_time, "PlayView")
							_on_audio_output_lost(-1)
					elif OS.get_name() == "Android":
						# 安卓设备被系统打断（来电/切后台/被别的应用抢音频焦点）。
						#
						# 【顺序：先评估恢复，再决定要不要弹暂停菜单】不能反过来。
						# 就地在多数打断下会成功，此时根本不该出现暂停菜单 ——
						# 先弹再收会闪一下，且逻辑颠倒（菜单只为"真的恢复不了"而存在）。
						# 注意此处 is_pause 仍为 false，FlowArea 继续按旧位置渲染，不闪。
						#
						# 【不再在这里决定"怎么恢复设备"】上层只在正确时机**触发**健康评估，
						# 判断与执行（先就地 Play、失败才整桥重建）都在 C# 内部完成。
						if playback_mgr:
							playback_mgr.evaluate_audio_device_health("stall")
						if playback_mgr and playback_mgr.is_playing:
							# 就地恢复成功：不打断玩家，硬锚定统一游玩钟后继续
							_game_clock_needs_anchor = true
							GLogger.info("音频停滞已就地恢复，继续播放", "PlayView")
						else:
							# 真的起不来：弹暂停并记下"是我们的自动暂停"，等焦点归还或用户继续。
							# 标记只在真的暂停成功时置位，否则曲终后会被误判成待恢复。
							if _auto_pause_on_background("audio_interrupted"):
								_interrupted_pause = true
							GLogger.info("音频停滞: 已暂停，等待焦点归还或用户继续", "PlayView")
					else:
						GLogger.warning("播放位置停滞于 %.1fms，等待音频恢复" % current_time, "PlayView")
						_on_audio_output_lost(-1)
			else:
				_position_stall_frames = 0
			_last_playback_position = stall_clock_ms
	

## 预卷倒计时期间直接设置游玩时钟（与负时间轴同源）
func _set_game_clock_direct(time_ms: float) -> void:
	_game_clock_ms = time_ms
	_game_clock_last_usec = Time.get_ticks_usec()

## 每帧推进统一游玩钟：墙钟单调推进，音频钟每帧只读一次用于同步
func _update_game_clock_from_audio(delta: float) -> void:
	var audio_pos: float = playback_mgr.get_position_ms()
	var now_usec: int = Time.get_ticks_usec()
	# 起播/暂停恢复/音频钟钉在 0 时对齐音频钟，避免墙钟抢跑
	if _game_clock_needs_anchor or _game_clock_hold_ms > 0.0 or audio_pos <= 0.0:
		_game_clock_ms = audio_pos
		_game_clock_needs_anchor = false
		_game_clock_last_usec = now_usec
		if _game_clock_hold_ms > 0.0:
			_game_clock_hold_ms -= delta * 1000.0
			if audio_pos > 0.0:
				_game_clock_hold_ms = 0.0
		return
	var elapsed_ms: float = float(now_usec - _game_clock_last_usec) / 1000.0
	_game_clock_last_usec = now_usec
	if elapsed_ms < 0.0:
		elapsed_ms = 0.0
	_game_clock_ms += elapsed_ms
	var drift: float = audio_pos - _game_clock_ms
	if absf(drift) > _CLOCK_HARD_SYNC_MS:
		_game_clock_ms = audio_pos
	elif absf(drift) > _CLOCK_SOFT_DEADBAND_MS:
		_game_clock_ms += clampf(drift * _CLOCK_SOFT_RATE, -_CLOCK_SOFT_MAX_MS, _CLOCK_SOFT_MAX_MS)

## 演奏视图专用：关闭/恢复 Input 事件累积（低延迟输入路径）
func _apply_input_low_latency(enable: bool) -> void:
	if enable and not _accumulated_input_override_active:
		_saved_accumulated_input = Input.use_accumulated_input
		Input.use_accumulated_input = false
		_accumulated_input_override_active = true
		GLogger.debug("已关闭输入的累积处理以降低触摸延迟", "PlayView")
	elif not enable and _accumulated_input_override_active:
		Input.use_accumulated_input = _saved_accumulated_input
		_accumulated_input_override_active = false
		GLogger.debug("已恢复输入的累积处理: %s" % str(_saved_accumulated_input), "PlayView")

func get_lane_count() -> int:
	if _replay_lane_count_override > 0:
		return _replay_lane_count_override
	return lane_count if not keyboard_mode else lane_tokens.size()

## 获取轨道交替颜色（仅键盘模式 + 交替轨道颜色开启时返回，否则返回 null）
## 交替方式：两端对称，colors[lane_idx % int(轨道数/2) % colors.size()]
## 返回 null 时调用方回退到皮肤解析色
func get_lane_color(lane_idx: int):
	if lane_idx == -1 or not keyboard_mode or not keyboard_alt_color:
		return null
	if keyboard_alt_colors.is_empty():
		return null
	@warning_ignore("integer_division")
	var lc = int(get_lane_count() / 2)
	if lc <= 0:
		return null
	return keyboard_alt_colors[lane_idx % lc % keyboard_alt_colors.size()]

## 解析交替颜色序列字符串（逗号分隔的 #RRGGBB / RRGGBB），空串或无效项跳过
func _parse_alt_colors(colors_str: String) -> Array[Color]:
	var result: Array[Color] = []
	for part in colors_str.split(",", false):
		var p := part.strip_edges()
		if p.is_empty() or not Color.html_is_valid(p):
			continue
		result.append(Color.from_string(p, Color.WHITE))
	return result

## 中间间距：键盘模式且键位数为偶数时返回设置的间距，否则 0
## 用于把左右手轨道分隔更远（LaneEffect 布局与触摸轨道估算共用）
func get_mid_lane_gap() -> int:
	if not keyboard_mode:
		return 0
	if get_lane_count() % 2 != 0:
		return 0
	return keyboard_mode_gap

## 轨道分隔线是否显示（键盘模式开启且选项开启；LaneEffect.init_beam 据此生成竖线）
func get_lane_separator_enabled() -> bool:
	return keyboard_mode and keyboard_lane_separator

## 订阅/退订"后端自然曲终"信号。只在打歌页活跃期间订阅。
##
## 为什么必须跟随活跃状态：`midi_finished` 是**后端全局**信号，不区分是谁在放。
## 而播放器页是唯一合法的背景播放页（放完会自动切下一首），它放完时同样会发这个信号。
## 若本页常驻订阅，播放器页的歌一放完就会触发本页的结算流程，而 `_on_game_finished`
## 内部会 `playback_mgr.stop()` —— 表现就是"在播放器页听着歌，一首放完直接不切歌了"。
func _set_game_signal_subscribed(on: bool) -> void:
	if playback_mgr == null or not playback_mgr.has_signal("midi_finished"):
		return
	var connected := playback_mgr.midi_finished.is_connected(_on_game_finished)
	if on and not connected:
		playback_mgr.midi_finished.connect(_on_game_finished)
	elif not on and connected:
		playback_mgr.midi_finished.disconnect(_on_game_finished)

func _on_state_changed(_oldState: UIStateManager.UIState, state: UIStateManager.UIState) -> void:
	# 离开打歌页/结算页到其它页面后，下一局重新做展示初始化，避免复用已被释放或改变的资源
	if state != UIStateManager.UIState.PLAY_VIEW and state != UIStateManager.UIState.SCORE_VIEW:
		_reuse_session_valid = false
	# 离开打歌/结算/设置链路后释放谱面引用；下一局由 start_game_with 重新提供
	if state not in [
		UIStateManager.UIState.PLAY_VIEW,
		UIStateManager.UIState.SCORE_VIEW,
		UIStateManager.UIState.SETTINGS_VIEW,
	]:
		current_midi = null
	var enable:bool = state == UIStateManager.UIState.PLAY_VIEW
	_apply_input_low_latency(enable)
	set_process(enable)
	%Hud.visible = enable
	_set_game_signal_subscribed(enable)

	# 离开播放视图时统一清理所有资源（无论从哪条路径退出都走这里）
	if _oldState == UIStateManager.UIState.PLAY_VIEW and state != UIStateManager.UIState.PLAY_VIEW:
		if _replay_active:
			_exit_replay_state()
		if _hud_edit_mode:
			exit_hud_edit_mode()
		if playback_mgr:
			# 预卷中途退出（还没归零）：把播放器里的起播调度一起作废，
			# 否则下次进入别的视图时播放器仍持有上一次的预卷状态
			playback_mgr.cancel_preroll()
			playback_mgr.stop()
			playback_mgr.clear_manual_control_notes()
		flow_area.clear_flow_area()
		# 释放本局判定特效的粒子精灵图缓存
		if is_instance_valid(ServiceHub.particle):
			ServiceHub.particle.clear_texture_cache()
		# 游戏序列数据由 C# KeySequenceCore 持有（跨视图复用），离开时本地无需持有引用
		# 结算页(from SCORE_VIEW 重试)与播放页同 MIDI，保留已烘焙的模糊背景以便重试复用；
		# 仅离开播放到其它视图时才清理，避免重试触发重新烘焙、闪现清晰原图
		if state != UIStateManager.UIState.SCORE_VIEW:
			bg.clear_bake()
		# 不 unload_midi / 不 clear_sequences / 不 clear_parsed_notes：
		# 同一 MIDI 在 MidiView/TrackView/PlayView 间切换时复用解析数据与 GameSequence 缓存，
		# 避免反复重解析/重生成。离开 MidiView 或切换 MidiList 项时才彻底清理
		# 重置状态，供下次 _prepare_game 使用
		_is_finishing_game = false
		_limit_retry_active = false
		_limit_retry_elapsed = 0.0
		_phase = GamePhase.IDLE
		_play_session.reset()
		_play_menu.abort_transitions()
		# 置回 UI 暂停态（上面已 stop()，会话仅在 is_playing 时才 pause()，
		# 不会把后端从 Stopped 按成 Paused —— 那会让 TrackView 误走同曲续播快路径，
		# 使打歌期间写入的运行时静音跨页残留）
		is_pause = true

	if enable:
		# 每次重新进入打歌页都允许再次退出（同一节点会跨局复用）
		_is_quitting = false
		# 重新进入打歌页时判定演奏模式（设置页可能改过配置，蓝牙输出下需再次自动关闭）
		if not _replay_active and _oldState != UIStateManager.UIState.NONE:
			var prev_mode := play_mode
			_load_play_mode_setting()
			if play_mode != prev_mode:
				_apply_play_mode_transition()
		# 从设置界面切回时，背景配置可能已变更，重新应用 play 背景（含 cover 模式烘焙）
		if _oldState == UIStateManager.UIState.SETTINGS_VIEW and current_midi != null:
			bg.set_cover(ServiceHub.fs.get_cover_by_midiData(current_midi), _midi_key(current_midi))

## 新增：配置变更回调（只按 key 分派）
func _on_config_changed(key: String, value: Variant) -> void:
	if key == "background_dim_color" or key == "background_image_flash_color":
		bg.refresh_dim()
		return

	if key in ["note_glow_intensity", "note_glow_size", "note_glow_mode", "note_glow_layer"]:
		var gi = ServiceHub.config.get_float("note_glow_intensity", 1.0)
		var gs = ServiceHub.config.get_float("note_glow_size", 20.0)
		flow_area.set_glow_params(gi, gs)
		flow_area.set_glow_mode(ServiceHub.config.get_int("note_glow_mode", 0))
		flow_area.set_glow_layer(ServiceHub.config.get_int("note_glow_layer", 0))
		return
	
	if key == "block_skin_preset":
		var skin_name = str(value)
		flow_area.load_note_skin(skin_name)
		return

	if key in [
		"randomize_block_color",
		"sync_color_across_block_type",
		"short_block_color",
		"instant_block_color",
		"long_block_color",
	]:
		_regenerate_global_random_colors()
		flow_area.refresh_note_colors()
		return

	if key == "auto_mode":
		if _replay_active:
			return
		var auto_enabled = int(value) == 1
		flow_area.auto_mode = auto_enabled
		%AutoLabel.visible = auto_enabled
		GLogger.debug("auto_mode 已切换为 %s" % ("开启" if auto_enabled else "关闭"), "PlayView")
		return

	if key == "performing_mode":
		if _replay_active:
			return
		var prev_mode := play_mode
		play_mode = int(value) == 1
		_apply_bluetooth_auto_disable()
		if play_mode != prev_mode:
			_apply_play_mode_transition()
		return

	if key == "bt_auto_disable_performing_mode":
		if _replay_active:
			return
		var prev_mode := play_mode
		_load_play_mode_setting()
		if play_mode != prev_mode:
			_apply_play_mode_transition()
		return


func _load_note_skin_setting() -> void:
	# 如果 FileSystemManager 还未完成资源扫描，等待扫描完成
	if ServiceHub.fs and not ServiceHub.fs.resources_scanned:
		GLogger.debug("等待 FileSystemManager 扫描资源完成", "PlayView")
		if not ServiceHub.fs.resources_ready.is_connected(_on_skin_resources_ready):
			ServiceHub.fs.resources_ready.connect(_on_skin_resources_ready)
		return
	
	_do_load_note_skin()

func _on_skin_resources_ready() -> void:
	_do_load_note_skin()

func _do_load_note_skin() -> void:
	# 从配置加载皮肤设置
	var skin_name = ServiceHub.config.get_string("block_skin_preset", SkinManager.DEFAULT_SKIN_PRESET)

	# 应用皮肤
	flow_area.load_note_skin(skin_name)
	GLogger.debug("打歌页已加载音符皮肤: %s" % skin_name, "PlayView")

## 根据当前皮肤的 random_color 配置生成随机颜色并推送到 FlowArea
## 仅在 custom_color 主开关 + 该类型 enable_color + random_color 均开启时生成
## 必须在 flow_area.init_flow_area() 之前调用，使新音符按新颜色生成
func _regenerate_random_note_colors() -> void:
	var skin_name = ServiceHub.config.get_string("block_skin_preset", SkinManager.DEFAULT_SKIN_PRESET)
	var skin_config = ServiceHub.skin.get_skin_config(skin_name)
	if skin_config.is_empty():
		return
	var custom_color_on := false
	if skin_config.has("general"):
		custom_color_on = bool(skin_config["general"].get("custom_color", false))
	if not custom_color_on:
		# 主开关关闭，清空随机颜色（_resolve_note_colors 会回退到 WHITE）
		flow_area.set_random_colors({}, false)
		return

	var random_colors: Dictionary = {}
	for key in ["short", "instant", "long"]:
		# skin/粒子键名保持旧格式：short=点块(Block)、instant=滑块(Slide)、long=长条
		if not skin_config.has(key):
			continue
		var sec: Dictionary = skin_config[key]
		if bool(sec.get("enable_color", false)) and bool(sec.get("random_color", false)):
			# 强制饱和度 1.0：纯色相至少一个通道恒为 0，加色同色叠加不会发白，颜色也不淡
			# （饱和 <1 的粉彩色三个通道都 >0，同色光效叠加会往白里走）
			random_colors[key] = Color.from_hsv(randf(), 1.0, 1.0)
	flow_area.set_random_colors(random_colors, false)
	GLogger.debug("已生成随机音符颜色: %s" % str(random_colors.keys()), "PlayView")

## 根据全局设置（非键盘模式 + 皮肤 custom_color 关闭时生效）生成随机调色板并推送到 FlowArea
## 必须在 flow_area.init_flow_area() 之前调用，使新音符按新颜色生成
func _regenerate_global_random_colors() -> void:
	var random_on := ServiceHub.config.get_int("randomize_block_color", 0) == 1
	if not random_on:
		flow_area.set_random_colors({}, true)
		return
	var unified := ServiceHub.config.get_int("sync_color_across_block_type", 0) == 1
	var palette := NoteColorPalette.generate(unified)
	flow_area.set_random_colors(palette, true)
	GLogger.debug("已生成全局随机音符颜色: %s" % str(palette.keys()), "PlayView")

## 是否处于游玩冻结态（准备、等待继续或暂停菜单打开）：FlowArea/HUD 据此冻结表现与输入。
var is_pause: bool = false:
	set(v):
		var was_pause := is_pause
		is_pause = v
		_last_playback_position = -1.0
		_position_stall_frames = 0
		if _play_session == null:
			GLogger.warning("打歌会话尚未初始化，忽略暂停状态变更", "PlayView")
			return
		if was_pause == is_pause:
			return
		if is_pause:
			_play_session.pause()
		elif _play_session.resume():
			_game_clock_needs_anchor = true

func show_or_hide_menu() -> void:
	# 回放模式：返回键/退出键直接离开回放
	if _replay_active:
		_request_exit_replay()
		return
	# 限制失败演出期间不响应暂停菜单，等重试自动开始
	if _limit_retry_active:
		return
	# 自定义 HUD 编辑中：返回键 / 暂停按钮等同于「关闭编辑器」
	if _hud_edit_mode:
		_hud_editor.request_close()
		return
	if _play_menu.is_open():
		_resume_from_pause_menu()
	else:
		_show_pause_menu()

## 收起暂停菜单并按当前阶段恢复流程。
func _resume_from_pause_menu() -> void:
	_interrupted_pause = false
	match _phase:
		GamePhase.PREPARING:
			# 准备未完成：只收菜单，准备流程继续；可开始时再检查暂停状态
			_play_menu.close(not _play_menu.is_ready_panel_active())
		GamePhase.READY_WAIT:
			_play_menu.close(true)
			_start_game_from_ready("menu resume (ready wait)")
		GamePhase.RUNNING:
			_play_menu.close(true)
			is_pause = false
			if _play_session.is_playing() and playback_mgr:
				playback_mgr.evaluate_audio_device_health("menu_resume")
		GamePhase.IDLE:
			_play_menu.close(true)
			GLogger.warning("暂停菜单继续时没有进行中的对局", "PlayView")
		_:
			_play_menu.close(true)
			GLogger.warning("暂停菜单继续时处于意外阶段: %s" % str(_phase), "PlayView")

## 打开暂停菜单：冻结流程并显示遮罩与按钮。
func _show_pause_menu() -> void:
	is_pause = true
	_play_menu.open()

## 准备完成但处于暂停时进入等待，继续后由 _resume_from_pause_menu 起局。
func _enter_ready_wait(reason: String) -> void:
	_phase = GamePhase.READY_WAIT
	_play_menu.mark_ready_panel_inactive()
	is_pause = true
	GLogger.info("准备已就绪，等待继续 (%s)" % reason, "PlayView")

## 准备阶段结束，启动预卷并进入游玩。
func _start_game_from_ready(stage: String) -> void:
	_play_menu.mark_ready_panel_inactive()
	_play_start_time = Time.get_ticks_msec()
	_phase = GamePhase.RUNNING
	# 视觉钟硬锚定：预卷从负时间起，正式起播时对齐音频钟
	_game_clock_needs_anchor = true
	_game_clock_hold_ms = 0.0
	is_pause = false
	_play_session.start_pre_roll(stage)

## 准备动画信息面板自动淡出；期间呼出暂停菜单会中断淡出并返回。
func _fade_out_ready_panel(gen: int) -> bool:
	if not _play_menu.start_ready_fade_out():
		return false
	while _play_menu.is_ready_fading_out():
		await get_tree().process_frame
		if not _is_prepare_active(gen, "ready fade"):
			return false
	return true

## 预卷交接时按播放器返回结果设置统一游玩钟的起播锚定与保持。
func _apply_handoff_clock(crossed: bool) -> void:
	_game_clock_needs_anchor = true
	_game_clock_hold_ms = 0.0 if crossed else _HANDOFF_HOLD_MS

# ==================== 自定义 HUD 编辑模式 ====================

## 从设置页「自定义 HUD」进入：停在打歌页但不放歌，只显示 HUD 与编辑面板
func enter_hud_edit_mode() -> void:
	if _hud_edit_mode:
		return
	_hud_edit_mode = true
	set_process(false)
	%CenterBackground.visible = false
	%PauseMenu.visible = false
	%SongInfo.visible = false
	%AutoLabel.visible = false
	flow_area.visible = false
	%LaneEffect.visible = false
	_start_hud_editor()


func exit_hud_edit_mode() -> void:
	if not _hud_edit_mode:
		return
	_hud_edit_mode = false
	_close_hud_editor()
	%Hud.set_edit_mode(false)
	flow_area.visible = true
	%LaneEffect.visible = true
	%SongInfo.visible = true
	%AutoLabel.visible = flow_area.auto_mode
	set_process(UiStatMGR.current_state == UIStateManager.UIState.PLAY_VIEW)


func _start_hud_editor() -> void:
	%Hud.set_edit_mode(true)
	%Hud.apply_all_layouts()
	# 面板是场景里的常驻节点，只切启用状态，不再每次进出重建
	_hud_editor.setup(%Hud)
	GLogger.info("进入自定义 HUD 编辑模式", "PlayView")


func _close_hud_editor() -> void:
	_hud_editor.deactivate()


func _on_hud_editor_closed() -> void:
	exit_hud_edit_mode()
	if UiStatMGR.current_state == UIStateManager.UIState.PLAY_VIEW:
		if not UiStatMGR.go_back():
			GLogger.warning("HUD 编辑结束但无历史可退，停留在打歌页", "PlayView")

## 窗口焦点变化是否作为暂停条件：仅移动端；桌面端仅由音频焦点/设备与系统暂停驱动
func _uses_window_focus_pause() -> bool:
	return OS.has_feature("mobile")

func _on_window_focus_exited() -> void:
	if not _uses_window_focus_pause():
		return
	_auto_pause_on_background("window_focus_exited")

func _auto_pause_on_background(reason: String) -> bool:
	# 限制失败演出期间歌曲已停，不再弹暂停菜单（否则会覆盖重试流程）
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW \
			or _limit_retry_active or _play_menu.is_open():
		return false
	# 回放模式：切后台只暂停回放，不弹暂停菜单
	if _replay_active:
		if _replay_ended or _replay_paused:
			return false
		_set_replay_paused(true)
		GLogger.debug("回放因后台事件自动暂停: %s" % reason, "PlayView")
		return true
	# 准备阶段自动暂停同样只打开菜单，准备完成后由就绪检查等待继续
	if _phase == GamePhase.PREPARING:
		_show_pause_menu()
		GLogger.debug("准备阶段触发自动暂停: %s" % reason, "PlayView")
		return true
	if is_pause:
		return false
	if playback_mgr and not playback_mgr.is_playing:
		return false
	_show_pause_menu()
	GLogger.debug("后台事件触发自动暂停: %s" % reason, "PlayView")
	return true

## 音频输出设备失效：强制暂停并压住结算，等待设备恢复后继续。
func _on_audio_output_lost(reason: int) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		return
	if _replay_active:
		if _replay_ended:
			return
		if not _replay_paused:
			_set_replay_paused(true)
			_interrupted_pause = true
			GLogger.warning("回放音频输出丢失 (reason=%d)，已暂停等待恢复" % reason, "PlayView")
		# 暂停态下由 C# 修复输出设备，恢复后经 audio_device_recovered 自动续播
		if playback_mgr != null:
			playback_mgr.evaluate_audio_device_health("output_lost")
		return
	if _limit_retry_active or _is_finishing_game:
		return
	if not _play_session.is_active():
		return
	if is_pause:
		# 暂停中再次失效：保留待恢复标记，交由 C# 暂停态修复重试
		_interrupted_pause = true
		if _audio_recovery_wait_sec < 0.0:
			_audio_recovery_wait_sec = 0.0
		return
	GLogger.warning("音频输出丢失 (reason=%d)，暂停游玩等待恢复" % reason, "PlayView")
	_audio_recovery_wait_sec = 0.0
	if _auto_pause_on_background("audio_output_lost"):
		_interrupted_pause = true
		# 暂停完成后立刻修设备；修好会发 audio_device_recovered 自动继续本局
		playback_mgr.evaluate_audio_device_health("output_lost")

## 音频输出设备已恢复：由 C# 完成就地重启或整桥重建，恢复游玩。
func _on_audio_output_recovered(_rebuilt: bool) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		return
	if _replay_active:
		if _interrupted_pause and _replay_paused and not _replay_ended:
			_interrupted_pause = false
			_set_replay_paused(false)
			GLogger.info("回放音频输出已恢复，继续回放", "PlayView")
		return
	if not _interrupted_pause or not _play_session.is_active() or not is_pause:
		return
	GLogger.info("音频输出已恢复，继续游玩", "PlayView")
	_resume_after_interruption("output_recovered", false)

## 音频中断恢复后统一收起暂停菜单并解除传输暂停。
func _resume_after_interruption(trigger: String, evaluate_health: bool) -> void:
	_interrupted_pause = false
	_audio_recovery_wait_sec = -1.0
	_play_menu.close(true)
	is_pause = false
	if evaluate_health and _play_session.is_playing() and playback_mgr:
		playback_mgr.evaluate_audio_device_health(trigger)
	_game_clock_needs_anchor = true

## 音频焦点事件（Android AudioManager）：
##   GAIN(0) → 焦点归还：这是恢复音频设备唯一能成功的时刻，就地拉起设备并继续播放。
##   其余(1/2/3) → 焦点丢失/闪避：立即暂停并弹暂停菜单，同时**记住"是被打断的"**，
##   以便焦点归还时自动继续（用户没主动暂停的话）。
##
## 相比旧的"音频钟停滞 0.5s → 拆桥重建"：那条路在通话期间必然失败并反复重试，
## 而焦点事件是系统直接告知的确定时刻，一次就对。
func _on_audio_focus_changed(state: int) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		return
	if state == 0:
		# 焦点归还
		if _replay_active:
			if _interrupted_pause and _replay_paused and not _replay_ended:
				_interrupted_pause = false
				_set_replay_paused(false)
			return
		if not _interrupted_pause:
			return
		if not _play_session.is_active():
			_interrupted_pause = false
			if _phase == GamePhase.PREPARING or _phase == GamePhase.READY_WAIT:
				if _play_menu.is_open():
					_resume_from_pause_menu()
			return
		GLogger.info("音频焦点已归还，继续播放", "PlayView")
		_resume_after_interruption("focus_gain", true)
		return

	# 焦点丢失：暂停。只有在真的暂停成功时才记录为自动暂停。
	if _play_menu.is_open():
		return
	if is_pause and _phase != GamePhase.PREPARING:
		return
	if _auto_pause_on_background("audio_focus_lost_%d" % state):
		_interrupted_pause = true

## 是否因音频焦点丢失而自动暂停（焦点归还时据此自动继续；用户手动暂停则不自动继续）
var _interrupted_pause: bool = false
## 音频设备故障等待恢复的累计时长（秒）；超时给出退出提示
var _audio_recovery_wait_sec: float = 0.0
const AUDIO_RECOVERY_NOTIFY_SEC: float = 3.0

func _begin_replay_recording() -> void:
	if _is_auto_mode_play or current_midi == null or current_midi.file_hash.is_empty():
		return
	var generation := key_sequence_mgr.get_current_generation_snapshot()
	if generation.is_empty():
		GLogger.warning("回放录制跳过: 生成快照为空", "PlayView")
		return
	var chart_fingerprint := key_sequence_mgr.get_current_chart_fingerprint()
	if chart_fingerprint.is_empty():
		GLogger.warning("回放录制跳过: 谱面指纹为空", "PlayView")
		return
	var recorder := ReplayRecorderNative.new()
	var client_version := ""
	if ServiceHub.version != null:
		client_version = ServiceHub.version.get_version_string()
	var engine_version := str(Engine.get_version_info().get("string", ""))
	var started := recorder.Begin(
		current_midi.file_hash,
		chart_fingerprint,
		client_version,
		OS.get_name(),
		Engine.get_architecture_name(),
		engine_version,
		generation,
		flow_area.get_judge_state_json()
	)
	if not started:
		return
	_replay_recorder = recorder
	flow_area.set_replay_recorder(recorder)
	if _is_replay_diagnostics_enabled():
		_dump_replay_chart_diagnostic(generation, chart_fingerprint)


func _is_replay_diagnostics_enabled() -> bool:
	if ServiceHub.config == null:
		return true
	return ReplayDiagnosticsLib.is_enabled(
		ServiceHub.config.get_int(ReplayDiagnosticsLib.CONFIG_KEY, 1))

## 本地诊断：把本局实际谱面音符数组与时间参数落入当前存储根，供与桌面重算结果
## 逐字节比对。受 save_replay_diagnostics 开关控制（默认开），绝不自动上传。
func _dump_replay_chart_diagnostic(generation: Dictionary, chart_fingerprint: String) -> void:
	var chart_dir := ReplayDiagnosticsLib.get_dir_path()
	if not PathHelper.ensure_dir_exists(chart_dir):
		GLogger.warning("回放谱面诊断目录创建失败: %s" % chart_dir, "PlayView")
		return
	var nonce := Time.get_ticks_usec()
	var file_name := ReplayDiagnosticsLib.build_chart_file_name(
		current_midi.file_hash, chart_fingerprint, nonce)
	var chart_path := chart_dir.path_join(file_name)
	if not key_sequence_mgr.dump_current_chart_array(chart_path):
		return
	var meta := {
		"midiHash": current_midi.file_hash,
		"chartFingerprint": chart_fingerprint,
		"timebase": int(generation.get("timebase", 0)),
		"bpmTimeline": generation.get("bpmTimeline", []),
		"generationConfig": generation.get("config", {}),
		"enabledIndices": generation.get("enabledIndices", []),
		"engine": Engine.get_version_info(),
		"osName": OS.get_name(),
		"architecture": Engine.get_architecture_name(),
		"processorName": OS.get_processor_name(),
		"processorCount": OS.get_processor_count(),
	}
	var runtime_meta: Variant = JSON.parse_string(
		str(key_sequence_mgr.get_runtime_diagnostic_json()))
	if runtime_meta is Dictionary:
		meta["runtime"] = runtime_meta
	var meta_file := FileAccess.open(chart_path.get_basename() + ".json", FileAccess.WRITE)
	if meta_file == null:
		GLogger.warning("回放谱面诊断元数据写入失败: %s (错误码 %d)" % [chart_path.get_basename() + ".json", FileAccess.get_open_error()], "PlayView")
		return
	meta_file.store_string(JSON.stringify(meta))
	meta_file.close()
	GLogger.info("回放谱面诊断已保存: %s" % chart_path, "PlayView")

func _discard_replay_recording() -> void:
	if flow_area != null:
		flow_area.set_replay_recorder(null)
	if _replay_recorder != null:
		_replay_recorder.Abort()
		_replay_recorder = null
	_pending_replay_blob = PackedByteArray()
	_pending_replay_self_check = {}

func _finalize_replay_recording(snapshot: Dictionary) -> void:
	if _replay_recorder == null:
		return
	flow_area.set_replay_recorder(null)
	var recorder := _replay_recorder
	_replay_recorder = null
	var midi_path := current_midi.midi_file_path if current_midi != null else ""
	var midi_bytes := FileAccess.get_file_as_bytes(midi_path)
	if midi_bytes.is_empty():
		GLogger.warning("回放收尾失败: 无法读取 MIDI %s" % midi_path, "PlayView")
		recorder.Abort()
		_pending_replay_blob = PackedByteArray()
		_pending_replay_self_check = {}
		return
	var result := recorder.Finalize(midi_bytes, snapshot)
	_pending_replay_self_check = {
		"ok": bool(result.get("selfCheckOk", false)),
		"diffs": result.get("diffs", PackedStringArray()),
		"chartFingerprint": str(result.get("chartFingerprint", "")),
		"configFingerprint": str(result.get("configFingerprint", "")),
	}
	if not bool(result.get("ok", false)):
		_pending_replay_blob = PackedByteArray()
		return
	_pending_replay_blob = result.get("replay", PackedByteArray())
	var event_count := int(result.get("eventCount", 0))
	var compressed_bytes := int(result.get("compressedBytes", 0))
	var chart_fp := str(result.get("chartFingerprint", ""))
	var config_fp := str(result.get("configFingerprint", ""))
	var diagnostics_dir := ReplayDiagnosticsLib.get_dir_path()
	var diagnostic_path := ReplayDiagnosticsLib.maybe_dump(
		diagnostics_dir,
		current_midi.file_hash,
		_pending_replay_blob,
		bool(result.get("selfCheckOk", false)),
		OS.get_environment(ReplayDiagnosticsLib.ENV_VAR),
		Time.get_datetime_string_from_system(true),
		Time.get_ticks_usec(),
		_is_replay_diagnostics_enabled())
	if not diagnostic_path.is_empty():
		GLogger.info("回放诊断已保存: %s" % diagnostic_path, "PlayView")
	if bool(result.get("selfCheckOk", false)):
		GLogger.info("回放自检通过: midi=%s events=%d bytes=%d chart=%s config=%s" % [
			current_midi.file_hash, event_count, compressed_bytes, chart_fp, config_fp], "PlayView")
	else:
		GLogger.warning("回放自检未通过: midi=%s events=%d bytes=%d chart=%s config=%s diffs=%s" % [
			current_midi.file_hash, event_count, compressed_bytes, chart_fp, config_fp,
			str(result.get("diffs", []))], "PlayView")

func _prepare_game(midi:MidiData = current_midi) -> void:
	if _replay_active:
		_exit_replay_state()
	if midi == null:
		GLogger.warning("无法开始对局: 未指定谱面", "PlayView")
		return
	_game_generation += 1
	_discard_replay_recording()
	# 本轮的代次：本方法有多个 await（序列生成 / 准备动画 / 人声预加载），
	# 期间再来一次 start_game_with（重复点开始、叠加导航）会启动第二轮。
	# 没有守卫时两轮会各自 seek + build_seq_data + _finish_playback_setup，
	# 交错覆盖 FlowArea 快照与后端播放位置 —— 表现为"音符显示不对劲、位置像有残留"。
	var my_gen := _game_generation
	var cur_key := _midi_key(current_midi)
	var next_key := _midi_key(midi)
	var same_chart := _reuse_session_valid and not cur_key.is_empty() and cur_key == next_key
	_reuse_session_valid = false
	current_midi = midi
	play_result = ScoreView.ScoreData.new()
	_is_finishing_game = false
	_limit_retry_active = false
	_limit_retry_elapsed = 0.0
	_phase = GamePhase.PREPARING
	_play_session.reset()
	_audio_recovery_wait_sec = -1.0
	_is_auto_mode_play = false
	_last_playback_position = -1.0
	_position_stall_frames = 0
	# 新一局：清除"因焦点丢失而暂停"的标记，否则上一局的打断状态会把本局开局误判成待恢复
	_interrupted_pause = false

	# 读取“播放准备动画”设置（0=关闭, 1=开启）
	var play_ready_animation: bool = ServiceHub.config.get_int("play_ready_animation") == 1
	# 歌曲信息面板开始显示的时刻（遮罩期起点，用于动态计算剩余等待时长）
	var panel_start_ms := Time.get_ticks_msec()
	# 初始化显示；开启准备动画时显示歌曲信息面板
	_init_display(play_ready_animation, same_chart)

	# 重置 ScoreCalculator
	if score_calc:
		score_calc.reset()
	# 生成随机颜色（若皮肤配置启用）— 必须在 init_flow_area 前完成，使新音符按新颜色生成
	# 同谱面重试保留上一局的颜色方案与已烘焙图集，避免随机色变化触发图集重建
	if not same_chart:
		_regenerate_random_note_colors()
		_regenerate_global_random_colors()
	# 确保皮肤贴图就绪：正常情况下命中缓存；后台 GC 释放过皮肤贴图时在此重建，
	# 避免释放后重进打歌出现音符无贴图
	_do_load_note_skin()
	# 申请音频焦点：本页开局走 "seek + resume"，不经过 PlaybackDisplay.play()，
	# 不显式申请的话打歌期间没有焦点会话 —— 来电时又只剩事后停滞检测。
	playback_mgr.ensure_audio_focus()
	flow_area.init_flow_area()
	_is_auto_mode_play = flow_area.auto_mode
	%AutoLabel.visible = flow_area.auto_mode

	# 预解析 MIDI（同步，命中缓存时几乎零开销），
	# 后续 play_song 直接命中解析缓存，仅做配置应用 + 后端加载
	if not playback_mgr.ensure_parsed(midi):
		GLogger.error("MIDI 预解析失败: %s" % midi.name, "PlayView")
	# 加载 MIDI（此时已命中解析缓存，仅做配置应用 + 后端加载）
	_load_and_convert_midi_notes(midi)
	# 认领会话所有权：本局由本页驱动，故后端全局信号（midi_finished / 设备类）归本页响应。
	# 判据是"所有权"而非"页面可见" —— 后台播放时页面可以不可见却仍归它管，反之亦然。
	playback_mgr.claim_session(self)

	# 从配置加载演奏模式设置（含蓝牙输出自动关闭判定）
	_load_play_mode_setting()

	# 新增：连接配置变更信号
	if not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)

	# 计算初始seek位置：-1000ms（固定：给予UI准备时间）- 音符下落时间（配置项）。
	# 只读预卷时长，倒计时在准备动画结束后由 game start 起算。
	_configure_pre_roll(play_ready_animation)
	# 视觉钟硬锚定：开局 pre-roll 从负时间起，首次 resume 对齐音频钟
	_game_clock_needs_anchor = true
	is_pause = true

	# 读取并设置音频同步阈值
	# 优先取设置页当前值（含未落盘的待保存值）；设置页已被后台内存回收时回退到配置值
	var sync_threshold = null
	var setting_view = GlobalNodes.setting_view
	if setting_view and setting_view.has_method("get_setting_value"):
		sync_threshold = setting_view.get_setting_value("audio_sync_threshold")
	if sync_threshold == null:
		sync_threshold = ServiceHub.config.get_int("audio_sync_threshold")
	playback_mgr.set_sync_threshold(float(sync_threshold))
	GLogger.debug("音频同步阈值已设置: %.0fms" % float(sync_threshold), "PlayView")

	# 提前启动 generate_keys 的 worker 线程（主线程筛选音符 + 后台线程跑全量 generate_keys）
	# 通常 MidiView 已触发过 generate_keys，此处命中缓存直接返回（0ms）
	# 若未命中（如跳过 MidiView 直接进 PlayView），主线程 await 等待全量生成完成后再开局，不再流式抢先
	var gen_task_id := await _start_generate_game_sequences(midi)
	if gen_task_id >= 0:
		await key_sequence_mgr.await_generate_keys(gen_task_id)

	# 代次/视图守卫：等待期间被新一轮 _prepare_game 取代或离开打歌页则整轮作废
	if not _is_prepare_active(my_gen, "note generation"):
		return

	# 全量快照：把 C# KeySequenceCore 全部序列的静态数据一次写入平行数组 + 结算总音符数
	flow_area.build_seq_data()
	_begin_replay_recording()
	_finish_playback_setup()
	_reuse_session_valid = true
	GLogger.info("FlowArea 序列数据已构建: %d 条" % flow_area.get_sequence_count(), "PlayView")
	# 设置进度条最大值
	%Hud.set_progress_max(current_midi.duration_ms)

	# 歌曲信息面板显示期间预装载人声：加载 + 定位，**不**起播（装配 ≠ 起播，
	# 见 C# ApplyChartVocal 的会话状态门控 —— 此刻设备已被 prewarm 开流，
	# 一放行就变成"准备动画期间人声先唱"）。起播交给预卷到期的那次 play()。
	# 此处主线程可阻塞（有歌曲信息面板遮罩），消除起播时才装载/解码的卡顿
	# 同时预热演奏模式手动音符触发路径（首次点击的一次性 JIT/通道分配成本移到开局前）；
	# 同谱面重试时合成器通道状态已预热，跳过
	if not same_chart:
		playback_mgr.warmup_manual_path()
	# 输出设备开流是 ~30ms 的阻塞 native 调用。
	playback_mgr.prewarm_audio_device()
	await get_tree().process_frame
	if not _is_prepare_active(my_gen, "audio prewarm"):
		return
	# 判定粒子精灵图在预卷前分包预热，避免打歌期间同步读盘解码。
	await flow_area.prewarm_spark_packs_async()
	if not _is_prepare_active(my_gen, "spark prewarm"):
		return
	playback_mgr.prepare_vocal_playback()

	if play_ready_animation:
		# 面板总显示时长动态补偿：固定等 1s 改为 3s - 遮罩期内耗时操作已用时，
		# 操作耗时 ≥3s 则不再额外等待（遮罩至少已覆盖 0.2s 淡入，不会闪现即没）
		var remain_ms := 3000 - (Time.get_ticks_msec() - panel_start_ms)
		if remain_ms > 0:
			await get_tree().create_timer(remain_ms / 1000.0).timeout
		if not _is_prepare_active(my_gen, "ready phase"):
			return
		# 准备阶段内暂停菜单可自由开关，只有可以开始时才检查是否处于暂停
		if _play_menu.is_open():
			_enter_ready_wait("pause menu opened during ready phase")
			return
		var fade_ok: bool = await _fade_out_ready_panel(my_gen)
		if not fade_ok:
			return
		if not _is_prepare_active(my_gen, "ready fade"):
			return
		if _play_menu.is_open():
			_enter_ready_wait("pause menu opened during ready fade")
			return

	if not _is_prepare_active(my_gen, "ready phase"):
		return
	if _play_menu.is_open():
		_enter_ready_wait("pause menu opened during preparation")
		return
	_play_menu.set_input_blocked(false)
	# 预卷在此刻起算，第一批音符从屏幕上方正常落下
	_start_game_from_ready("game start")

## 加载MIDI（不再处理FlowArea初始化，该部分由KeySequenceManager处理）
func _load_and_convert_midi_notes(midi_data: MidiData) -> void:
	if playback_mgr == null:
		GLogger.error("PlaybackDisplay 不可用，无法加载谱面", "PlayView")
		return

	# 打歌一局换曲：统一入口一步完成"载入 + 应用谱面配置 + 装配单曲槽会话（不循环）"。
	# PERFORMANCE 模式只装配不起播（DeferToCaller）：起播时机由预卷决定
	# （PlaybackDisplay.begin_preroll / tick_preroll），不由本入口决定。
	# TrackView 中保存的运行时配置（音量/静音/独奏/启用通道门控/人声偏移）由入口内部
	# C# apply_chart_audio_config 统一应用（含启用通道门控，与熄屏后台换曲同一份），
	# 此处不再重复下发。
	# 音量来源按换曲路径区分：PERFORMANCE 只读本谱面保存的 midi_volume / vocal_volume
	# （没配置才回退全局默认），播放器页音量只属于播放器页会话；同时按音轨启用状态门控发声。
	if not playback_mgr.play_song(
			playback_mgr.chart_key_of(midi_data), PlaybackTypesLib.SongMode.PERFORMANCE):
		GLogger.error("加载打歌 MIDI 失败: %s" % midi_data.midi_file_path, "PlayView")
		return

	GLogger.info("MIDI 已加载并应用运行时配置", "PlayView")

## 启动游戏序列生成（主线程筛选音符 + 启动 worker 线程跑全量 generate_keys）
## 返回 worker task_id（-1 表示未启动/命中缓存/无启用音符，如缺 key_sequence_mgr 或无启用音符）
## 生成完成后经 await_generate_keys(task_id) 等待，随后由调用方 build_seq_data 快照平行数组
func _start_generate_game_sequences(midi_data: MidiData) -> int:
	if key_sequence_mgr == null:
		GLogger.warning("KeySequenceManager 不可用，跳过键序列生成", "PlayView")
		return -1

	# 音符数据以 SOA 形式存储，parsed_notes 恒为空；改用 has_notes() 判断数据就绪
	if not midi_data.has_notes():
		GLogger.warning("无可用音符数据，跳过键序列生成: %s" % midi_data.midi_file_path, "PlayView")
		key_sequence_mgr.clear_sequences()
		return -1

	if not playback_mgr.ensure_parsed(midi_data):
		GLogger.warning("MIDI 预解析失败，跳过键序列生成: %s" % midi_data.midi_file_path, "PlayView")
		key_sequence_mgr.clear_sequences()
		return -1
	var path := midi_data.midi_file_path
	var enabled_pairs := midi_data.get_enabled_pairs_flat()
	var enabled_indices: PackedInt32Array
	if enabled_pairs.is_empty():
		# 空对语义取决于轨道配置是否已初始化（与 MidiListItem 一致）：
		# 已初始化 → 用户主动禁用了所有轨道（空局，清序列返回）；未初始化 → 全部启用
		if midi_data.is_track_config_initialized():
			GLogger.warning("所有 (track, channel) 组合均被禁用，跳过键序列生成", "PlayView")
			key_sequence_mgr.clear_sequences()
			return -1
		enabled_indices = MidiCore.GetAllIndices(path)
	else:
		enabled_indices = MidiCore.GetEnabledIndices(path, midi_data.get_enabled_pair_keys())

	if enabled_indices.is_empty():
		GLogger.warning("启用的 (track, channel) 组合中没有音符", "PlayView")
		key_sequence_mgr.clear_sequences()
		return -1

	# 启动 worker 线程跑全量 generate_keys；C# 在 worker 中直读解析缓存并产出。
	# 显式传入 midi 自己的 timebase/bpm_timeline，不依赖/改写 PlaybackDisplay 全局时间线字段
	# （MidiListItem 的统计生成也用同一 midi 的显式参数，二者 cache_key 一致可互相命中）
	var task_id := await key_sequence_mgr.generate_keys_async(
		path, enabled_indices, midi_data.id,
		midi_data.midi_timebase, midi_data.bpm_timeline
	)
	return task_id

## 本轮开局是否仍然有效。用于 _prepare_game 里每个 await 之后的中止判断。
## 判据是代次（不是"是否还在 PLAY_VIEW"）：重复点开始会在同一视图内再起一轮，
## 那时视图没变、只有代次变了 —— 旧轮必须让位，否则两轮交错写同一份运行态。
func _is_current_game_gen(gen: int, stage: String) -> bool:
	if gen == _game_generation:
		return true
	GLogger.info("准备流程中止: 已被新一轮开局取代 (%s, gen=%d -> %d)" %
		[stage, gen, _game_generation], "PlayView")
	return false

## 本轮准备是否仍有效：代次未变且仍停留在打歌页。
func _is_prepare_active(gen: int, stage: String) -> bool:
	if not _is_current_game_gen(gen, stage):
		return false
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		GLogger.info("准备流程中止: 已离开 PLAY_VIEW (%s)" % stage, "PlayView")
		return false
	return true

## 读取并配置本局预卷时长与跳过余量。
## 预卷 = PrerollMarginMs(1000) + 音符下落时间，其中余量段屏幕上还没有任何音符；
## 有准备动画面板遮着时看不见，关闭动画后扣掉，只保留下落时间。
func _configure_pre_roll(play_ready_animation: bool) -> void:
	var duration_ms: float = playback_mgr.get_pre_roll_duration_ms()
	var skip_ms: float = 0.0 if play_ready_animation else \
			maxf(0.0, duration_ms - flow_area.note_generation_lead_time)
	_play_session.configure_pre_roll(duration_ms, skip_ms)

## 全量生成完成后的收尾（应用手动分类 + 结算总音符数），仅在 _prepare_game 内调用一次
func _finish_playback_setup() -> void:
	# 分类数据由 C# KeySequenceCore 保存，经 KSM 访问器读取（manual/auto 计数）
	var manual_count := key_sequence_mgr.manual_count()
	var auto_count := key_sequence_mgr.auto_count()

	# 将真实分类提交给PlaybackDisplay
	# 仅在演奏模式开启时下发手动控制；关闭时必须清空以恢复自动播放
	if playback_mgr:
		if play_mode:
			playback_mgr.set_manual_control_from_core(key_sequence_mgr)
			GLogger.debug("演奏模式开启，已提交音符分类: %d 手动, %d 自动" %
				[manual_count, auto_count], "PlayView")
		else:
			playback_mgr.clear_manual_control_notes()
			GLogger.debug("演奏模式关闭，已清除手动控制音符: 全部自动播放 (manual=%d, auto=%d)" %
				[manual_count, auto_count], "PlayView")

	# 结算总音符数（长条计 2：头/尾各一次判定）：平行数组快照完成后已确定
	var seq_total: int = flow_area.get_note_judgment_count()
	if score_calc:
		score_calc.total_notes = seq_total
	play_result.total_notes = seq_total
	GLogger.info("开局装配完成: %d 个判定 (长条计 2)" % seq_total, "PlayView")

## 判定线偏移合法范围：0 到视口高度，避免越界后下落距离为负
func _clamp_judge_line_offset(offset: int) -> int:
	var viewport_h := int(get_viewport().get_visible_rect().size.y)
	if viewport_h <= 0:
		viewport_h = 1080
	return clampi(offset, 0, viewport_h)

## 从ConfigManager加载键盘和轨道相关的参数
func _load_lane_parameters() -> void:
	var config_mgr = ServiceHub.config
	
	# 加载轨道数量（默认12，范围 1..MAX_LANE_COUNT）
	lane_count = clampi(config_mgr.get_int("lane_count", 12), 1, ConfigParser.MAX_LANE_COUNT)
	# 加载左右安全区（默认100）
	lane_padding = clampi(config_mgr.get_int("canvas_horizontal_padding", 100), 0, 10000)
	# 加载判定线高度（默认200）
	judge_line_offset_y = _clamp_judge_line_offset(config_mgr.get_int("judge_line_position", 200))
	
	# 加载键盘模式（0=关闭，1=开启，默认0）
	keyboard_mode = config_mgr.get_int("keyboard_mode", 0) == 1
	
	# 加载键位（键盘键 / MIDI 音符 / 鼠标键 / 手柄按钮与轴共用一个槽位表）
	var keyboard_keys_str = config_mgr.get_string("keyboard_mode_keys", "A,S,D,F,J,K,L,;")
	apply_lane_bindings(ConfigParser.parse_lane_bindings(keyboard_keys_str))
	# 加载键位显示名称（与 lane_tokens 对齐，空字符串=使用绑定默认名）
	var keyboard_names_str = config_mgr.get_string("keyboard_mode_display_names", "")
	key_display_names = ConfigParser.parse_keyboard_display_names(keyboard_names_str, lane_tokens.size())

	# 加载交替轨道颜色（默认开启；仅键盘模式生效）
	keyboard_alt_color = config_mgr.get_bool("keyboard_alt_color", true)
	keyboard_alt_color_count = clampi(config_mgr.get_int("keyboard_alt_color_count", 2), 1, 16)
	keyboard_alt_colors = _parse_alt_colors(
		config_mgr.get_string("keyboard_alt_colors", "#ff0000,#0000ff")
	)
	# 颜色数组对齐到声明的数量（不足补白，多余截断）
	while keyboard_alt_colors.size() < keyboard_alt_color_count:
		keyboard_alt_colors.append(Color.WHITE)
	keyboard_alt_colors.resize(keyboard_alt_color_count)

	# 左右间距（偶数键位时中间额外间距）
	keyboard_mode_gap = clampi(config_mgr.get_int("keyboard_mode_gap", 0), 0, 2000)
	# 轨道分隔线（仅键盘模式生效）
	keyboard_lane_separator = config_mgr.get_bool("keyboard_lane_separator", false)

	GLogger.debug(
		"轨道参数已加载: lane_count=%d, lane_padding=%d, keyboard_mode=%s, lane_tokens=%d" %
		[lane_count, lane_padding, str(keyboard_mode), lane_tokens.size()],
		"PlayView"
	)
	beam_alpha = clampf(config_mgr.get_float("flash_alpha", 0.8), 0.0, 1.0)
	%LaneEffect.set_beam_alpha(beam_alpha)
	var note_glow_intensity = config_mgr.get_float("note_glow_intensity", 1.0)
	var note_glow_size = config_mgr.get_float("note_glow_size", 20.0)
	flow_area.set_glow_params(note_glow_intensity, note_glow_size)
	flow_area.set_glow_mode(config_mgr.get_int("note_glow_mode", 0))
	flow_area.set_glow_layer(config_mgr.get_int("note_glow_layer", 0))


## 处理轨道/键位/判定线相关的配置变更（轨道数量、键位、左右安全区、光柱）
## 只按 key 分派：这些键原本跨 Gameplay/Performance/Appearance 三个 section，
## 现在不需要入口放行也不需要 section 二次校验，ini 分组怎么变都不影响这里。
func _on_lane_config_changed(key: String, value: Variant) -> void:
	
	var should_reinit = false

	if key == "judge_line_position":
		var new_offset : int = _clamp_judge_line_offset(int(value))
		if new_offset != judge_line_offset_y:
			judge_line_offset_y = new_offset
			should_reinit = true
			flow_area._apply_judge_line_position()
			GLogger.debug("judge_line_position 已更新: %d" % judge_line_offset_y, "PlayView")

	if key == "canvas_horizontal_padding":
		var new_lane_padding = clampi(int(value), 0, 10000)
		if new_lane_padding != lane_padding:
			lane_padding = new_lane_padding
			should_reinit = true
			GLogger.debug("canvas_horizontal_padding 已更新: %d" % lane_padding, "PlayView")
	
	match key:
		"lane_count":
			var new_lane_count = clampi(int(value), 1, ConfigParser.MAX_LANE_COUNT)
			if new_lane_count != lane_count:
				lane_count = new_lane_count
				# 仅在非键盘模式时需要重初始化轨道显示
				if not keyboard_mode:
					should_reinit = true
				GLogger.debug("lane_count 已更新: %d" % lane_count, "PlayView")
	
		"keyboard_mode":
			if _replay_active:
				return
			var new_mode = int(value) == 1
			if new_mode != keyboard_mode:
				keyboard_mode = new_mode
				should_reinit = true
				GLogger.debug("keyboard_mode 已更新: %s" % str(keyboard_mode), "PlayView")
	
		"keyboard_mode_keys":
			var new_bindings := ConfigParser.parse_lane_bindings(str(value))
			if not _is_same_bindings(new_bindings):
				apply_lane_bindings(new_bindings)
				# 键位变化时同步重算 display_names（按新轨道数对齐）
				key_display_names = ConfigParser.parse_keyboard_display_names(
					ServiceHub.config.get_string("keyboard_mode_display_names", ""),
					lane_tokens.size()
				)
				# 仅在键盘模式时需要重初始化
				if keyboard_mode:
					should_reinit = true
				GLogger.debug("keyboard_mode_keys 已更新: %d 个键位" % lane_tokens.size(), "PlayView")

		"keyboard_mode_display_names":
			key_display_names = ConfigParser.parse_keyboard_display_names(str(value), lane_tokens.size())
			# 仅在键盘模式时需要重初始化（刷新标签文本）
			if keyboard_mode:
				should_reinit = true
			GLogger.debug("keyboard_mode_display_names 已更新: %d 个名称" % key_display_names.size(), "PlayView")

		"keyboard_alt_color", "keyboard_alt_color_count", "keyboard_alt_colors":
			var old_alt_color := keyboard_alt_color
			var old_alt_count := keyboard_alt_color_count
			var old_alt_colors: Array = keyboard_alt_colors.duplicate()
			keyboard_alt_color = int(value) == 1 if key == "keyboard_alt_color" else keyboard_alt_color
			if key == "keyboard_alt_color_count":
				keyboard_alt_color_count = clampi(int(value), 1, 16)
			if key == "keyboard_alt_colors":
				keyboard_alt_colors = _parse_alt_colors(str(value))
				while keyboard_alt_colors.size() < keyboard_alt_color_count:
					keyboard_alt_colors.append(Color.WHITE)
				keyboard_alt_colors.resize(keyboard_alt_color_count)
			# 仅键盘模式且颜色配置有变化时重初始化（刷新音符/光束颜色）
			if keyboard_mode and (keyboard_alt_color != old_alt_color or keyboard_alt_color_count != old_alt_count or keyboard_alt_colors != old_alt_colors):
				should_reinit = true
			GLogger.debug("keyboard_alt_color 已更新: enabled=%s count=%d colors=%s" %
				[str(keyboard_alt_color), keyboard_alt_color_count, str(keyboard_alt_colors)], "PlayView")

		"keyboard_mode_gap":
			var new_gap: int = clampi(int(value), 0, 2000)
			if new_gap != keyboard_mode_gap:
				keyboard_mode_gap = new_gap
				should_reinit = true
				GLogger.debug("keyboard_mode_gap 已更新: %d" % keyboard_mode_gap, "PlayView")

		"keyboard_lane_separator":
			var new_sep := int(value) == 1
			if new_sep != keyboard_lane_separator:
				keyboard_lane_separator = new_sep
				if keyboard_mode:
					should_reinit = true
				GLogger.debug("keyboard_lane_separator 已更新: %s" % str(keyboard_lane_separator), "PlayView")

		"flash_alpha":
			beam_alpha = clampf(float(value), 0.0, 1.0)
			%LaneEffect.set_beam_alpha(beam_alpha)

	if should_reinit:
		# 回放中轨道布局由回放数据决定，忽略会清空回放序列的重初始化
		if _replay_active:
			return
		# 仅在游戏未开始或者允许的情况下重新初始化轨道
		if not (playback_mgr and playback_mgr.is_playing):
			_reinit_lane_display()

## 应用一组轨道绑定 token，并重建 token → 轨道的查表
func apply_lane_bindings(tokens: Array) -> void:
	lane_tokens.clear()
	if tokens.size() > ConfigParser.MAX_LANE_COUNT:
		GLogger.warning("轨道绑定数量超过上限 %d，多余项已忽略 (共 %d 项)" % [ConfigParser.MAX_LANE_COUNT, tokens.size()], "PlayView")
		for i in range(ConfigParser.MAX_LANE_COUNT):
			lane_tokens.append(int(tokens[i]))
	else:
		for token in tokens:
			lane_tokens.append(int(token))
	lane_by_token.clear()
	for i in lane_tokens.size():
		if lane_tokens[i] != ConfigParser.BINDING_NONE:
			lane_by_token[lane_tokens[i]] = i

## 当前绑定是否与给定绑定一致，避免重复重建轨道显示
func _is_same_bindings(tokens: Array) -> bool:
	if tokens.size() != lane_tokens.size():
		return false
	for i in lane_tokens.size():
		if int(tokens[i]) != lane_tokens[i]:
			return false
	return true

## 重新初始化轨道显示
## 清空旧轨道并根据当前配置重新初始化
func _reinit_lane_display() -> void:
	# 重新初始化流动区域（内部已按当前配置重新解析颜色并刷新上色图集）
	flow_area.init_flow_area()

	# 重新初始化轨道光效（%LaneEffect 已经是 LaneEffect 实例）
	%LaneEffect.init_beam(get_lane_count(), self)
	%LaneEffect.set_beam_alpha(beam_alpha)
	
	# 如果启用了键盘模式，显示键位提示（回放轨道数可能少于当前键位数量）
	if keyboard_mode and lane_tokens.size() > 0 and lane_tokens.size() <= get_lane_count():
		%LaneEffect.init_key_display(lane_tokens, key_display_names)
	
	GLogger.debug("轨道显示已重新初始化: lanes=%d" % get_lane_count(), "PlayView")

## 从配置加载演奏模式设置
func _load_play_mode_setting() -> void:
	var performing_mode = ServiceHub.config.get_int("performing_mode")
	play_mode = (performing_mode == 1)
	_apply_bluetooth_auto_disable()

## 蓝牙输出时自动关闭演奏模式（高延迟下演奏手感不佳）；
## 仅本次会话生效（不覆写全局 performing_mode 配置）
func _apply_bluetooth_auto_disable() -> bool:
	if not play_mode:
		return false
	if ServiceHub.config.get_int("bt_auto_disable_performing_mode") != 1:
		return false
	var audio_bt := ServiceHub.audioBt
	if audio_bt == null:
		GLogger.warning("蓝牙音频输出检测器未就绪，无法判断是否自动关闭演奏模式", "PlayView")
		return false
	if not audio_bt.is_bluetooth_output(true):
		return false
	play_mode = false
	GLogger.info("检测到蓝牙音频输出，本次会话自动关闭演奏模式", "PlayView")
	return true

## 按当前演奏模式切换手动控制音符标记
func _apply_play_mode_transition() -> void:
	if playback_mgr == null:
		return
	if play_mode:
		# 演奏模式开启：重新应用手动控制notes标记（数据在 C# 端，经访问器读取）
		if key_sequence_mgr != null and key_sequence_mgr.seq_count() > 0:
			playback_mgr.set_manual_control_from_core(key_sequence_mgr)
			GLogger.debug("演奏模式开启，重新应用手动控制音符 (%d)" % key_sequence_mgr.manual_count(), "PlayView")
	else:
		# 演奏模式关闭：清除手动控制notes标记，恢复全自动播放
		playback_mgr.clear_manual_control_notes()
		GLogger.debug("演奏模式关闭，已清除手动控制音符", "PlayView")

## 应用TrackView中保存的MIDI运行时配置（音量、静音、独奏等）
## 游戏结束回调
func _on_game_finished() -> void:
	# 限制失败演出期间后端若仍排到曲终信号：忽略，本局会由重试流程直接重开
	if _limit_retry_active:
		GLogger.debug("重试动画进行中，忽略曲终信号", "PlayView")
		return
	# 回放模式曲终：停在回放末尾，不进入结算与上传
	if _replay_active:
		_on_replay_finished()
		return
	if _is_finishing_game:
		return
	# 音频栈崩溃导致墙钟判定钟/进度条走到曲尾时，不结算；转为强制暂停等待恢复
	if _play_session.is_active() and playback_mgr.is_audio_output_failed():
		_on_audio_output_lost(-1)
		return
	_is_finishing_game = true
	flow_area.notify_judge_state_changed()
	# 记录本次游戏结束开始时的代次，等待期间若用户重试（ _prepare_game 自增代次）则本协程作废
	var start_generation := _game_generation

	GLogger.info("对局结束", "PlayView")

	# 【只有本页在驱动这次播放时才允许碰后端】本函数可能被后端全局事件触发，
	# 而播放器页正在背景播放时那播放不归本页管 —— 停掉它等于把"播完自动下一首"杀死
	# 判据是**会话所有权**而非"页面是否可见"：后台播放时页面可以不可见却仍归它管。
	var owns_playback: bool = playback_mgr != null and playback_mgr.is_session_owner(self)
	if playback_mgr and owns_playback:
		playback_mgr.stop()
	elif not owns_playback:
		# 不归本页管：不碰后端也不跳结算（后端会自行推进下一首）
		_is_finishing_game = false
		flow_area.notify_judge_state_changed()
		GLogger.debug("会话归其它视图所有，忽略曲终信号", "PlayView")
		return

	# 等待所有音符自然消除（被判定或落出屏幕），最长等待10秒
	var safety_timer := get_tree().create_timer(10.0)
	while flow_area.has_active_notes():
		if safety_timer.time_left <= 0.0:
			break
		await get_tree().process_frame

	# 音符全部消除后，从 ScoreCalculator 拿最终快照（包含自然Miss）
	var snap = score_calc.get_snapshot()
	# 记录本次游玩实际耗时（毫秒），用于服务端统计
	snap["play_duration_ms"] = Time.get_ticks_msec() - _play_start_time
	_finalize_replay_recording(snap)
	play_result.score = snap["total_score"]
	play_result.max_combo = snap["max_combo"]
	play_result.accuracy = snap["accuracy"]
	play_result.performance_point = snap["pp"]
	play_result.count["Perfect"] = snap["judge_counts"][ScoreCalculator.Judgment.PERFECT]
	play_result.count["Great"] = snap["judge_counts"][ScoreCalculator.Judgment.GREAT]
	play_result.count["Good"] = snap["judge_counts"][ScoreCalculator.Judgment.GOOD]
	play_result.count["Bad"] = snap["judge_counts"][ScoreCalculator.Judgment.BAD]
	play_result.count["Miss"] = snap["judge_counts"][ScoreCalculator.Judgment.MISS]
	play_result.early_count = snap["early_count"]
	play_result.late_count = snap["late_count"]
	play_result.perfect_timing_counts = snap.get("perfect_timing_counts",
		PackedInt32Array([0, 0, 0, 0, 0]))
	play_result.timing_mean_ms = snap.get("timing_mean_ms", 0.0)
	play_result.timing_stddev_ms = snap.get("timing_stddev_ms", 0.0)
	play_result.timing_offset_count = snap.get("timing_offset_count", 0)
	play_result.timing_histogram = snap.get("timing_histogram",
		PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))

	# 进入结算界面（资源清理已统一由 _on_state_changed 处理）
	await get_tree().create_timer(1).timeout
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW or _game_generation != start_generation:
		return
	UiStatMGR.change_state(UIStateManager.UIState.SCORE_VIEW, false)
	GlobalNodes.score_view.set_display(play_result, current_midi, _is_auto_mode_play)
	# 异步上传成绩（由 ScoreView 展示结果与重试按钮，不阻塞结算界面）
	if not _is_auto_mode_play:
		GlobalNodes.score_view.request_upload(current_midi, snap, _pending_replay_blob)

## 异步上传成绩（失败仅记日志）；未上传时返回空字典
func _upload_score_async(midi: MidiData, snapshot: Dictionary) -> Dictionary:
	if midi == null or midi.file_hash.is_empty():
		GLogger.warning("跳过成绩上传: midi 为空或 file_hash 为空 (midi=%s hash=%s)" % [str(midi), str(midi.file_hash) if midi else "null"], "PlayView")
		return {}
	if _is_auto_mode_play:
		GLogger.debug("跳过成绩上传: 自动模式 (midi=%s)" % midi.file_hash, "PlayView")
		return {}
	# 本地成绩：无论在线与否都记录（中途退出 W 由 save_local_score 内部过滤）
	if ServiceHub.score:
		ServiceHub.score.save_local_score(midi, snapshot)
	else:
		GLogger.warning("本地成绩保存跳过: ScoreManager 未就绪 (midi=%s)" % midi.file_hash, "PlayView")
	# 手动上传模式：不自动上传（结算页改由玩家手动触发；中途退出不做自动补传）
	if ServiceHub.config != null and ServiceHub.config.get_int("auto_upload_score", 1) != 1:
		GLogger.debug("跳过成绩上传: 手动上传模式 (midi=%s)" % midi.file_hash, "PlayView")
		return {}
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		GLogger.warning("跳过成绩上传: 未联网 (NetManager=%s is_online=%s)" % [str(ServiceHub.net), str(ServiceHub.net.is_online) if ServiceHub.net else "null"], "PlayView")
		return {}
	if ServiceHub.score == null:
		GLogger.warning("跳过成绩上传: ScoreManager 未就绪", "PlayView")
		return {}
	GLogger.info("开始上传成绩: midi=%s pp=%s" % [midi.file_hash, str(snapshot.get("pp", 0))], "PlayView")
	# 完成事件由 ScoreManager.upload_score 统一发出，调用方离场后也能刷新 MidiView。
	var result: Dictionary = await ServiceHub.score.upload_score(midi, snapshot)
	if result.get("ok", false):
		GLogger.info("成绩上传成功: midi=%s pp=%s" % [midi.file_hash, str(snapshot.get("pp", 0))], "PlayView")
	elif result.get("skipped", false):
		GLogger.info("跳过成绩上传: 服务端未找到该谱面 (midi=%s)" % midi.file_hash, "PlayView")
	else:
		GLogger.warning("成绩上传失败: %s (status=%s)" % [result.get("error", "unknown"), str(result.get("status", 0))], "PlayView")
	return result

## 外部文件导入开始：打歌中收到导入请求时正常退出打歌页。
## 走与中途退出相同的 _on_quit_pressed 流程（W 成绩、播放停止、资源清理都由既有逻辑处理）。
func _on_import_started() -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		return
	GLogger.info("收到外部导入请求，退出打歌页", "PlayView")
	_on_quit_pressed()

## 退出游戏（中途退出）
func _on_quit_pressed() -> void:
	if _is_quitting:
		return
	if _replay_active:
		_request_exit_replay()
		return
	_is_quitting = true
	# 不等待上传：上传要经过「查谱面 + 鉴权续期 + 提交成绩」多次网络往返，
	# 等待它只会把页面转场推迟数秒；完成后由 EvtBus.score_uploaded 通知排行榜刷新。
	# 上传协程在首个 await 前已同步取好快照与本地成绩，可安全脱离本函数继续执行。
	_upload_score_on_quit()
	# 返回上级界面（_on_state_changed 统一处理 MIDI 停止、音符回收、背景清理等）
	if not UiStatMGR.go_back():
		# 无历史可退（异常边界）：放开标记，避免本页退出按钮永久失效
		GLogger.warning("退出打歌页失败: 无历史页面可退回", "PlayView")
		_is_quitting = false

## 中途退出时上传成绩：评级强制 W，cleared=false
## 调用方不需要等待；成绩写入后通过 score_uploaded 事件刷新排行榜
func _upload_score_on_quit() -> void:
	if current_midi == null or current_midi.file_hash.is_empty():
		GLogger.warning("中途退出成绩上传跳过: 谱面为空或 file_hash 为空", "PlayView")
		_discard_replay_recording()
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		GLogger.debug("中途退出成绩上传跳过: 未联网", "PlayView")
		_discard_replay_recording()
		return
	if ServiceHub.score == null:
		GLogger.warning("中途退出成绩上传跳过: ScoreManager 未就绪", "PlayView")
		_discard_replay_recording()
		return
	if score_calc == null:
		GLogger.warning("中途退出成绩上传跳过: ScoreCalculator 不可用", "PlayView")
		_discard_replay_recording()
		return
	var snap = score_calc.get_snapshot()
	# 记录本次游玩实际耗时（毫秒），W 评级时长仍计入统计
	snap["play_duration_ms"] = Time.get_ticks_msec() - _play_start_time
	# 中途退出的回放不上传服务器：开启保存回放诊断时按本局实际进度收尾，
	# 上传成绩拿到成绩 Id 后写入回放诊断目录，供最近游玩记录本地查看；
	# 回放声明取未强制 W 的统计，保证自检与回放模拟一致
	var diagnostics_enabled := _is_replay_diagnostics_enabled()
	var local_replay: PackedByteArray = PackedByteArray()
	if diagnostics_enabled:
		_finalize_replay_recording(snap)
		local_replay = _pending_replay_blob
	_discard_replay_recording()
	# 强制评级为 W（中途退出），服务端据此排序到最后并允许完成记录覆盖
	snap["rank"] = "W"
	var result: Dictionary = await _upload_score_async(current_midi, snap)
	if not diagnostics_enabled or not bool(result.get("ok", false)) or local_replay.is_empty():
		return
	var data: Variant = result.get("data", null)
	if not (data is Dictionary):
		GLogger.warning("跳过本地回放诊断: 成绩上传响应缺少 data", "PlayView")
		return
	var score_id := int((data as Dictionary).get("id", 0))
	if score_id <= 0:
		GLogger.warning("跳过本地回放诊断: 响应缺少成绩 id", "PlayView")
		return
	var saved_path := ReplayDiagnosticsLib.write_local_replay(score_id, local_replay)
	if saved_path.is_empty():
		GLogger.warning("本地回放诊断写入失败: score=%d" % score_id, "PlayView")
	else:
		GLogger.info("本地回放诊断已保存: %s" % saved_path, "PlayView")

## 谱面标识（背景封面烘焙的复用判断）
func _midi_key(midi: MidiData) -> String:
	if midi == null:
		return ""
	return midi.chart_key if not midi.chart_key.is_empty() else midi.file_hash

# 初始化分数等内容的显示
## 语言切换：刷新作者为空时显示的本地化占位文案
func _on_language_changed(_language_index: int) -> void:
	if is_inside_tree() and current_midi != null:
		_refresh_artist_label()

## 作者为空时使用当前语言的占位文案，作者数据原样显示
func _refresh_artist_label() -> void:
	if current_midi == null:
		return
	%Artist.set_scroll_text(current_midi.author_name if not current_midi.author_name.is_empty() else I18n.t("未知作者"))


func _init_display(show_ready_animation: bool = true, same_chart: bool = false):
	_is_finishing_game = false
	%Hud.init_display()
	_play_menu.reset(show_ready_animation)

	# 同谱面重试复用已加载的封面与已烘焙的背景；背景烘焙已被释放或配置变更时重新应用
	var bg_key := _midi_key(current_midi)
	if not same_chart or not bg.has_valid_cover(bg_key):
		var cover_texture = ServiceHub.fs.get_cover_by_midiData(current_midi)
		if cover_texture:
			%Cover.texture = cover_texture
		bg.set_cover(cover_texture, bg_key)

	%Album.set_scroll_text(current_midi.album_name if not current_midi.album_name.is_empty() else current_midi.artist_name)
	%Song.set_scroll_text(current_midi.song_name)
	_refresh_artist_label()
	var s := int(current_midi.duration_ms / 1000.0)
	@warning_ignore("integer_division")
	%MidiDuration.text = "%02d:%02d" % [s / 60, s % 60]
	%MidiName.set_scroll_text(current_midi.name)
	%MidiAuthor.set_scroll_text(current_midi.artist_name)

	# 显示当前选中的难度预设
	var difficulty_id := ServiceHub.config.get_int(DIFFICULTY_CFG_KEY, GameplayPresets.DEFAULT_PRESET_ID)
	var difficulty_name := GameplayPresets.get_preset_name(GameplayPresets.resolve_id(difficulty_id))
	if difficulty_name.is_empty():
		GLogger.warning("无法获取难度预设名称 (id=%d)，使用默认显示" % difficulty_id, "PlayView")
		difficulty_name = "Normal"
	%Difficulty.text = difficulty_name

	# 自定义 HUD 里的信息类组件用同一份数据
	%Hud.set_song_info(
		current_midi.album_name if not current_midi.album_name.is_empty() else current_midi.artist_name,
		current_midi.song_name,
		current_midi.name,
		%Difficulty.text)

	%SongInfo.visible = true
	is_pause = true
	
	# 恢复flow_area显示
	flow_area.visible = true

	if not same_chart:
		_init_lane_display()

	%AutoLabel.visible = flow_area.auto_mode


func _init_lane_display():
	# 窗口大小变化时重新计算音符尺寸
	flow_area._recalculate_note_dimensions()
	%LaneEffect.init_beam(get_lane_count(), self)
	%LaneEffect.set_beam_alpha(beam_alpha)
	if keyboard_mode and lane_tokens.size() <= get_lane_count():
		%LaneEffect.init_key_display(lane_tokens, key_display_names)
	flow_area.notify_lane_layout_changed()

# ========== 回放查看模式 ==========

func _on_hud_pause_requested() -> void:
	if _replay_active:
		_on_replay_play_pause_requested()
		return
	show_or_hide_menu()


## HUD 进度条满值：正常对局触发结算；回放由播放位置/曲终信号判定结束
func _on_hud_progress_finished() -> void:
	if _replay_active:
		return
	_on_game_finished()


func _empty_replay_stats() -> Dictionary:
	return {
		"total_score": 0,
		"combo": 0,
		"accuracy": 1.0,
		"pp": 0.0,
		"perfect": 0,
		"great": 0,
		"good": 0,
		"bad": 0,
		"miss": 0,
	}


func _on_start_replay_with(payload: Dictionary) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		GLogger.warning("非打歌页状态下收到回放数据，已忽略", "PlayView")
		return
	if payload.is_empty():
		GLogger.warning("收到空回放数据，已忽略", "PlayView")
		return
	_start_replay(payload)


## 进入回放查看：装配谱面、显示核心、音频走带与控制条。
func _start_replay(payload: Dictionary) -> void:
	if _replay_active:
		_exit_replay_state()
	if _hud_edit_mode:
		exit_hud_edit_mode()
	_game_generation += 1
	_discard_replay_recording()
	if playback_mgr == null:
		GLogger.error("回放加载失败: PlaybackDisplay 未初始化", "PlayView")
		return

	var midi_variant: Variant = payload.get("midi")
	if not (midi_variant is MidiData):
		GLogger.warning("回放数据缺少谱面 (midi)", "PlayView")
		return
	var midi: MidiData = midi_variant
	var replay_lane_count := int(payload.get("lane_count", 0))
	if replay_lane_count <= 0:
		GLogger.warning("回放轨道数无效: %d" % replay_lane_count, "PlayView")
		return
	var chart_variant: Variant = payload.get("chart", {})
	if not (chart_variant is Dictionary):
		GLogger.warning("回放谱面数据无效 (chart 不是 Dictionary)", "PlayView")
		return

	var header_variant: Variant = payload.get("header", {})
	var replay_header: Dictionary = header_variant if header_variant is Dictionary else {}
	var judge_cfg_variant: Variant = replay_header.get("judge", {})
	var replay_judge_cfg: Dictionary = judge_cfg_variant if judge_cfg_variant is Dictionary else {}
	var judgments_variant: Variant = payload.get("judgments", [])
	_replay_judgments = judgments_variant if judgments_variant is Array else []
	var updates_variant: Variant = payload.get("score_updates", [])
	_replay_score_updates = updates_variant if updates_variant is Array else []
	var claim_variant: Variant = payload.get("claim", {})
	_replay_claim = claim_variant if claim_variant is Dictionary else {}
	var diffs_variant: Variant = payload.get("verify_diffs", [])
	_replay_verify_diffs = diffs_variant if diffs_variant is Array else []
	var self_check_ok := true
	var self_check: Variant = replay_header.get("clientSelfCheck", {})
	if self_check is Dictionary:
		self_check_ok = bool((self_check as Dictionary).get("ok", true))
	_replay_verify_ok = _replay_verify_diffs.is_empty() and self_check_ok

	_replay_lane_count_override = replay_lane_count
	_replay_active = true
	_replay_paused = false
	_replay_ended = false
	_replay_speed = 1.0
	_replay_clock_ms = 0.0
	_replay_judgment_idx = 0
	_replay_score_update_idx = 0
	_replay_prev_total = 0
	_replay_stats = _empty_replay_stats()

	current_midi = midi
	current_time = 0.0
	_game_clock_ms = 0.0
	play_result = ScoreView.ScoreData.new()
	_is_finishing_game = false
	_limit_retry_active = false
	_limit_retry_elapsed = 0.0
	_audio_recovery_wait_sec = -1.0
	_interrupted_pause = false
	_is_auto_mode_play = true
	_last_playback_position = -1.0
	_position_stall_frames = 0
	_phase = GamePhase.IDLE
	_play_session.reset()

	# 回放头的键盘模式决定本次回放的显示与轨道布局；旧回放缺少字段时沿用本地设置
	if replay_judge_cfg.has("keyboardMode"):
		keyboard_mode = bool(replay_judge_cfg.get("keyboardMode", false))

	# 显示初始化（不走准备动画），隐藏准备面板，只保留 HUD/音符/控制条
	_init_display(false, false)
	%CenterBackground.visible = false
	%PauseMenu.visible = false
	%SongInfo.visible = false
	%AutoLabel.visible = false
	_play_menu.set_input_blocked(false)

	# 皮肤/颜色与正常开局同口径
	_regenerate_random_note_colors()
	_regenerate_global_random_colors()
	_do_load_note_skin()
	playback_mgr.ensure_audio_focus()
	flow_area.init_flow_area()
	flow_area.auto_mode = false
	flow_area.limit_mode = FlowArea.LIMIT_NONE
	play_mode = false
	%AutoLabel.visible = false

	if not playback_mgr.ensure_parsed(midi):
		GLogger.warning("回放谱面解析失败: %s" % midi.midi_file_path, "PlayView")
		_exit_replay_state()
		_show_replay_load_failed()
		return
	if not playback_mgr.play_song(playback_mgr.chart_key_of(midi),
			PlaybackTypesLib.SongMode.PERFORMANCE):
		GLogger.warning("回放加载音频失败: %s" % midi.midi_file_path, "PlayView")
		_exit_replay_state()
		_show_replay_load_failed()
		return
	playback_mgr.claim_session(self)

	var backend_total := playback_mgr.get_backend_duration_ms()
	_replay_total_ms = backend_total if backend_total > 0.0 else float(midi.duration_ms)
	# 中途结束的回放按事件流实际结束时间收口，进度条长度与播放终点一致
	var replay_end_ms := float(payload.get("end_time_ms", 0.0))
	if is_finite(replay_end_ms) and replay_end_ms > 0.0 and replay_end_ms < _replay_total_ms:
		_replay_total_ms = replay_end_ms
	if _replay_total_ms <= 0.0:
		GLogger.warning("回放总时长无效: %.1fms" % _replay_total_ms, "PlayView")
		_exit_replay_state()
		_show_replay_load_failed()
		return

	var src_viewport := Vector2(1920.0, 1080.0)
	if not replay_judge_cfg.is_empty():
		flow_area.set_replay_display_config(replay_judge_cfg)
		var vp_w := float(replay_judge_cfg.get("viewportWidth", 0.0))
		var vp_h := float(replay_judge_cfg.get("viewportHeight", 0.0))
		if vp_w > 0.0 and vp_h > 0.0:
			src_viewport = Vector2(vp_w, vp_h)
	else:
		GLogger.warning("回放缺少判定配置快照，使用本地显示设置", "PlayView")
	flow_area.set_replay_mode(true)
	var touch_events_variant: Variant = payload.get("touch_events", {})
	var key_events_variant: Variant = payload.get("key_events", {})
	var touch_events: Dictionary = {}
	if touch_events_variant is Dictionary:
		touch_events = touch_events_variant
	else:
		GLogger.warning("回放触摸事件数据无效 (%s)，触摸点将不显示" % type_string(typeof(touch_events_variant)), "PlayView")
	var key_events: Dictionary = {}
	if key_events_variant is Dictionary:
		key_events = key_events_variant
	else:
		GLogger.warning("回放按键事件数据无效 (%s)，按键点将不显示" % type_string(typeof(key_events_variant)), "PlayView")
	flow_area.set_replay_input_events(touch_events, key_events, src_viewport)
	flow_area.set_replay_touch_points_visible(_replay_touch_points_visible)
	flow_area.set_replay_judgment_notes(_replay_judgments)
	flow_area.build_replay_sequences(chart_variant as Dictionary, replay_lane_count)
	flow_area.set_replay_paused(false)
	flow_area.set_replay_clock(0.0)
	# 后台预热判定粒子资源，避免首个判定时同步读盘解码造成卡顿
	flow_area.prewarm_spark_packs_async()

	%Hud.set_progress_max(_replay_total_ms)
	%Hud.sync_state(_replay_stats)
	%Hud.reset_progress_segments()
	%Hud.set_progress(0.0)

	_ensure_replay_bar()
	var title := midi.song_name if not midi.song_name.is_empty() else midi.name
	var player_name := str(payload.get("player_name", "")).strip_edges()
	var claim_rank := str(_replay_claim.get("rank", ""))
	_replay_bar.setup({
		"title": title,
		"midi_name": midi.name,
		"claim_rank": claim_rank,
		"player_name": player_name,
		"total_ms": _replay_total_ms,
		"speed": _replay_speed,
		"playing": true,
		"verify_ok": _replay_verify_ok,
		"verify_diff_count": _replay_verify_diffs.size(),
		"score_claim": _replay_claim,
		"touch_points": _replay_touch_points_visible,
	})
	_replay_bar.set_stats(_replay_stats)
	_replay_bar.set_time(0.0, _replay_total_ms)
	if _replay_bar_root != null and is_instance_valid(_replay_bar_root):
		_replay_bar_root.visible = true
	_replay_bar.set_interactive(true)
	_replay_bar.set_playing(true)

	# PERFORMANCE 模式只装配不起播：resume() 会启动 sequencer、拉起设备并标记已进入时间轴
	is_pause = false
	playback_mgr.resume()
	playback_mgr.set_playback_speed(_replay_speed)
	GLogger.info("回放已开始: score=%s total=%.0fms judgments=%d updates=%d" % [
		str(payload.get("score_id", 0)), _replay_total_ms,
		_replay_judgments.size(), _replay_score_updates.size()], "PlayView")


func _show_replay_load_failed() -> void:
	EvtBus.notify("回放加载失败，请稍后重试")
	if UiStatMGR.current_state == UIStateManager.UIState.PLAY_VIEW:
		if not UiStatMGR.go_back():
			GLogger.warning("回放加载失败且无历史页面可退回", "PlayView")


## 创建回放控制条（全屏设计画布容器，贴底显示），只创建一次。
func _ensure_replay_bar() -> void:
	if _replay_bar != null and is_instance_valid(_replay_bar):
		return
	if _replay_bar_root == null or not is_instance_valid(_replay_bar_root):
		_replay_bar_root = Control.new()
		_replay_bar_root.name = "ReplayBarRoot"
		_replay_bar_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_replay_bar_root)
		move_child(_replay_bar_root, get_child_count() - 1)
	_replay_bar = ReplayControlBarLib.new()
	_replay_bar.name = "ReplayControlBar"
	_replay_bar_root.add_child(_replay_bar)
	_replay_bar.seek_requested.connect(_on_replay_seek_requested)
	_replay_bar.seek_preview.connect(_on_replay_seek_preview)
	_replay_bar.play_pause_requested.connect(_on_replay_play_pause_requested)
	_replay_bar.speed_changed.connect(_on_replay_speed_changed)
	_replay_bar.touch_points_toggled.connect(_on_replay_touch_points_toggled)
	_replay_bar.exit_requested.connect(_request_exit_replay)
	_apply_overlay_design_scale()


func _request_exit_replay() -> void:
	if not _replay_active or _is_quitting:
		return
	_is_quitting = true
	_exit_replay_state()
	if UiStatMGR.current_state != UIStateManager.UIState.PLAY_VIEW:
		_is_quitting = false
		return
	if not UiStatMGR.go_back():
		GLogger.warning("退出回放失败: 无历史页面可退回", "PlayView")
		_is_quitting = false
		if playback_mgr != null:
			playback_mgr.stop()
		_show_pause_menu()


func _exit_replay_state() -> void:
	var was_active := _replay_active
	_replay_active = false
	_replay_paused = false
	_replay_ended = false
	_interrupted_pause = false
	_replay_speed = 1.0
	_replay_lane_count_override = 0
	_replay_judgments = []
	_replay_score_updates = []
	_replay_claim = {}
	_replay_verify_diffs = []
	_replay_verify_ok = true
	_replay_total_ms = 0.0
	_replay_clock_ms = 0.0
	_replay_judgment_idx = 0
	_replay_score_update_idx = 0
	_replay_prev_total = 0
	_replay_stats = {}
	_is_auto_mode_play = false
	if playback_mgr != null:
		playback_mgr.set_playback_speed(1.0)
	if flow_area != null:
		flow_area.set_replay_mode(false)
		flow_area.clear_flow_area()
		if ServiceHub.config != null:
			flow_area.auto_mode = ServiceHub.config.get_int("auto_mode") == 1
			flow_area.limit_mode = ServiceHub.config.get_int("limit_mode", FlowArea.LIMIT_NONE)
	if ServiceHub.config != null:
		keyboard_mode = ServiceHub.config.get_int("keyboard_mode", 0) == 1
		_load_play_mode_setting()
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_interactive(false)
	if _replay_bar_root != null and is_instance_valid(_replay_bar_root):
		_replay_bar_root.visible = false
	if was_active:
		GLogger.info("已退出回放", "PlayView")


func _process_replay() -> void:
	if not _replay_active or _replay_ended or _replay_paused:
		return
	if current_midi == null or playback_mgr == null:
		return
	var pos: float = playback_mgr.get_position_ms()
	if not is_finite(pos):
		return
	# 到达回放实际终点即结束并暂停，即使音频本身还没播完
	if pos >= _replay_total_ms:
		_on_replay_finished()
		return
	var t := clampf(pos, 0.0, _replay_total_ms)
	_replay_clock_ms = t
	current_time = t
	_game_clock_ms = t
	flow_area.set_replay_clock(t)
	_process_replay_timeline(t, true)
	%Hud.set_progress(t)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_time(t, _replay_total_ms)
	# 曲终兜底：midi_finished 丢失时按播放停止且到达末尾结束
	if not playback_mgr.is_playing:
		if t >= _replay_total_ms - 100.0:
			_on_replay_finished()
		else:
			# 音频意外停止（设备失效等）：暂停并尝试修复设备，恢复后自动续播
			GLogger.warning("回放播放意外停止于 %.1fms" % t, "PlayView")
			_set_replay_paused(true)
			_interrupted_pause = true
			if playback_mgr != null:
				playback_mgr.evaluate_audio_device_health("replay_stall")


func _process_replay_timeline(t: float, with_effects: bool) -> void:
	while _replay_judgment_idx < _replay_judgments.size():
		var entry_variant: Variant = _replay_judgments[_replay_judgment_idx]
		if not (entry_variant is Dictionary):
			_replay_judgment_idx += 1
			continue
		var entry := entry_variant as Dictionary
		if float(entry.get("timeMs", 0.0)) > t:
			break
		_replay_judgment_idx += 1
		flow_area.apply_replay_judgment(entry, with_effects)
	while _replay_score_update_idx < _replay_score_updates.size():
		var upd_variant: Variant = _replay_score_updates[_replay_score_update_idx]
		if not (upd_variant is Dictionary):
			_replay_score_update_idx += 1
			continue
		var upd := upd_variant as Dictionary
		if float(upd.get("timeMs", 0.0)) > t:
			break
		_replay_score_update_idx += 1
		_apply_replay_score_update(upd, with_effects)


func _apply_replay_score_update(upd: Dictionary, with_effects: bool) -> void:
	# C# 在每条分数更新上记录所属事件的判定区间，直接取该区间最后一条判定用于 HUD 展示
	var judge_entry: Dictionary = {}
	var judge_start := int(upd.get("judgmentStart", -1))
	var judge_end := int(upd.get("judgmentEnd", -1))
	if judge_start >= 0 and judge_end > judge_start and judge_end <= _replay_judgments.size():
		var last_variant: Variant = _replay_judgments[judge_end - 1]
		if last_variant is Dictionary:
			judge_entry = last_variant as Dictionary
	var total := int(upd.get("totalScore", 0))
	var combo := int(upd.get("combo", 0))
	var accuracy := float(upd.get("accuracy", 1.0))
	var pp := float(upd.get("pp", 0.0))
	_replay_stats = {
		"total_score": total,
		"combo": combo,
		"accuracy": accuracy,
		"pp": pp,
		"perfect": int(upd.get("perfect", 0)),
		"great": int(upd.get("great", 0)),
		"good": int(upd.get("good", 0)),
		"bad": int(upd.get("bad", 0)),
		"miss": int(upd.get("miss", 0)),
	}
	var last_add := total - _replay_prev_total
	_replay_prev_total = total
	if with_effects:
		if not judge_entry.is_empty():
			var result := str(judge_entry.get("resultName", ""))
			var is_tail := bool(judge_entry.get("isTail", false))
			var offset := _replay_offset_text(result,
				float(judge_entry.get("signedOffsetSeconds", 0.0)), is_tail)
			var snap := {
				"total_score": total,
				"combo": combo,
				"accuracy": accuracy,
				"pp": pp,
				"last_score_add": last_add,
			}
			%Hud.on_note_judged(result, offset, snap)
		else:
			%Hud.on_live_stats(_replay_stats)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_stats(_replay_stats)


func _replay_offset_text(result: String, signed_offset_sec: float, is_tail: bool) -> String:
	if result == "Miss":
		return ""
	if is_tail:
		if signed_offset_sec != 0.0:
			return "%s%.1f ms" % [
				"+" if signed_offset_sec > 0.0 else "", signed_offset_sec * 1000.0]
		return ""
	var time_diff_ms := signed_offset_sec * 1000.0
	return "%s%.1f ms" % ["+" if time_diff_ms >= 0.0 else "", time_diff_ms]


func _replay_upper_bound(entries: Array, target: float) -> int:
	var lo := 0
	var hi := entries.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		var v: Variant = entries[mid]
		var tm := float((v as Dictionary).get("timeMs", 0.0)) if v is Dictionary else 0.0
		if tm <= target + 0.001:
			lo = mid + 1
		else:
			hi = mid
	return lo


func _on_replay_seek_preview(_time_ms: float) -> void:
	# 拖动过程中控制条自行刷新当前时间文案，松手后的 seek_requested 再统一重建
	pass


func _on_replay_seek_requested(time_ms: float) -> void:
	if not _replay_active:
		return
	_replay_seek_to(clampf(time_ms, 0.0, _replay_total_ms))


func _replay_seek_to(target: float) -> void:
	var was_ended := _replay_ended
	# 负视觉校准延迟时视觉位置的物理下限为 -audio_delay_ms，目标同样钳到该下限
	if playback_mgr != null:
		target = maxf(target, maxf(0.0, -playback_mgr.audio_delay_ms))
	_replay_clock_ms = target
	current_time = target
	_game_clock_ms = target
	if playback_mgr != null:
		playback_mgr.seek_visual(target)
	flow_area.set_replay_clock(target)
	flow_area.replay_rebuild(target, _replay_judgments)
	_replay_judgment_idx = _replay_upper_bound(_replay_judgments, target)
	_replay_score_update_idx = _replay_upper_bound(_replay_score_updates, target)

	var stats := _empty_replay_stats()
	var last_update: Dictionary = {}
	for i in range(_replay_score_update_idx - 1, -1, -1):
		var v: Variant = _replay_score_updates[i]
		if v is Dictionary:
			last_update = v
			break
	if not last_update.is_empty():
		stats = {
			"total_score": int(last_update.get("totalScore", 0)),
			"combo": int(last_update.get("combo", 0)),
			"accuracy": float(last_update.get("accuracy", 1.0)),
			"pp": float(last_update.get("pp", 0.0)),
			"perfect": int(last_update.get("perfect", 0)),
			"great": int(last_update.get("great", 0)),
			"good": int(last_update.get("good", 0)),
			"bad": int(last_update.get("bad", 0)),
			"miss": int(last_update.get("miss", 0)),
		}
	_replay_stats = stats
	_replay_prev_total = int(stats["total_score"])
	%Hud.reset_progress_segments()
	%Hud.sync_state(stats)
	%Hud.set_progress(target)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_stats(stats)
		_replay_bar.set_time(target, _replay_total_ms)
	# 曲终后的 seek 保持停止态，用户再点播放时从新位置起播
	if was_ended:
		_replay_ended = true
		_replay_paused = true
		if _replay_bar != null and is_instance_valid(_replay_bar):
			_replay_bar.set_playing(false)
			_replay_bar.wake()


func _on_replay_play_pause_requested() -> void:
	if not _replay_active:
		return
	if _replay_ended:
		var start_ms := _replay_clock_ms
		if start_ms >= _replay_total_ms - 1.0:
			# 曲终后直接点播放：从头重播
			start_ms = 0.0
			_replay_seek_to(0.0)
		_replay_start_playback_from(start_ms)
		return
	_interrupted_pause = false
	_set_replay_paused(not _replay_paused)


func _set_replay_paused(paused: bool) -> void:
	if not _replay_active or _replay_ended or _replay_paused == paused:
		return
	_replay_paused = paused
	if playback_mgr != null:
		if paused:
			playback_mgr.pause()
		else:
			playback_mgr.resume()
			playback_mgr.set_playback_speed(_replay_speed)
	flow_area.set_replay_paused(paused)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_playing(not paused)


## 曲终后重新起播：后端曲终时已复位速度与 sequencer，需要从指定位置重新装配播放状态。
func _replay_start_playback_from(start_ms: float) -> void:
	if not _replay_active:
		return
	if playback_mgr == null:
		GLogger.warning("回放重新起播失败: PlaybackDisplay 不可用", "PlayView")
		return
	_replay_ended = false
	_replay_paused = false
	# 先设置倍速并在停止态写入目标位置，play() 会直接按该位置起播，避免从曲首渲染
	_interrupted_pause = false
	playback_mgr.set_playback_speed(_replay_speed)
	playback_mgr.seek_visual(start_ms)
	playback_mgr.play()
	flow_area.set_replay_paused(false)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_playing(true)


func _on_replay_speed_changed(multiplier: float) -> void:
	_replay_speed = clampf(multiplier, 0.25, 4.0)
	if not _replay_active:
		return
	if playback_mgr != null:
		playback_mgr.set_playback_speed(_replay_speed)


func _on_replay_touch_points_toggled(enabled: bool) -> void:
	_replay_touch_points_visible = enabled
	if flow_area != null:
		flow_area.set_replay_touch_points_visible(enabled)


func _on_replay_finished() -> void:
	if not _replay_active or _replay_ended:
		return
	if playback_mgr != null and playback_mgr.is_playing:
		playback_mgr.pause()
	_replay_ended = true
	_replay_paused = true
	var total := _replay_total_ms
	_replay_clock_ms = total
	current_time = total
	_game_clock_ms = total
	flow_area.set_replay_clock(total)
	flow_area.set_replay_paused(true)
	_process_replay_timeline(total, true)
	_apply_replay_claim_stats()
	%Hud.set_progress(total)
	if _replay_bar != null and is_instance_valid(_replay_bar):
		_replay_bar.set_stats(_replay_stats)
		_replay_bar.set_playing(false)
		_replay_bar.set_time(total, total)
		_replay_bar.wake()
	GLogger.info("回放播放结束: score=%d" % int(_replay_stats.get("total_score", 0)), "PlayView")


func _apply_replay_claim_stats() -> void:
	if _replay_claim.is_empty():
		return
	_replay_stats = {
		"total_score": int(_replay_claim.get("totalScore", _replay_stats.get("total_score", 0))),
		"combo": int(_replay_claim.get("maxCombo", _replay_stats.get("combo", 0))),
		"accuracy": float(_replay_claim.get("accuracy", _replay_stats.get("accuracy", 1.0))),
		"pp": float(_replay_claim.get("pp", _replay_stats.get("pp", 0.0))),
		"perfect": int(_replay_claim.get("perfect", _replay_stats.get("perfect", 0))),
		"great": int(_replay_claim.get("great", _replay_stats.get("great", 0))),
		"good": int(_replay_claim.get("good", _replay_stats.get("good", 0))),
		"bad": int(_replay_claim.get("bad", _replay_stats.get("bad", 0))),
		"miss": int(_replay_claim.get("miss", _replay_stats.get("miss", 0))),
	}
	_replay_prev_total = int(_replay_stats["total_score"])
	%Hud.sync_state(_replay_stats)


# ---- 判定回调（计分数据源留在 PlayView，展示委托 HUD） ----

func _on_note_judged(result: String, offset: String, block_type: int, timing_sec: float, signed_offset_sec: float, long_instance_id: int = -1, long_duration_sec: float = 0.0):
	if _replay_active:
		return
	# 委托 ScoreCalculator 计算（数据源，逐判定实时）
	var judgment = ScoreCalculator.Judgment.MISS
	match result:
		"Perfect": judgment = ScoreCalculator.Judgment.PERFECT
		"Great":   judgment = ScoreCalculator.Judgment.GREAT
		"Good":    judgment = ScoreCalculator.Judgment.GOOD
		"Bad":     judgment = ScoreCalculator.Judgment.BAD
		"Miss":    judgment = ScoreCalculator.Judgment.MISS

	var snap = score_calc.record_judgment_live(judgment, block_type, timing_sec, signed_offset_sec,
		long_instance_id, long_duration_sec, _game_clock_ms)
	%Hud.on_note_judged(result, offset, snap)

## 长条按住进度回调：按住奖励只更新分数显示，不触发判定 UI 与判定统计
func _on_long_hold_progress(long_instance_id: int, progress: float) -> void:
	if _replay_active:
		return
	if score_calc.record_long_hold_progress(long_instance_id, progress):
		%Hud.on_long_hold_score(int(score_calc.total_score))

## 游玩限制被打破（FlowArea 已开始减速/闪烁演出）：停止歌曲并启动重试倒计时。
## 本局不结算、不上传：2 秒动画结束后直接 _prepare_game 重开。
## 模式/曲终等前置条件已由 FlowArea 过滤，这里只保证同一次失败不被重复处理。
## 注意：这里刻意不置 is_pause（FlowArea 的演出要继续跑），只停音频，
## 期间的暂停菜单/自动暂停已在对应入口屏蔽。
func _on_limit_failed() -> void:
	if _replay_active:
		return
	if _limit_retry_active:
		return
	_limit_retry_active = true
	_limit_retry_elapsed = 0.0
	_discard_replay_recording()
	if playback_mgr:
		playback_mgr.pause()
	GLogger.info("触发限制失败，停止歌曲并播放重试动画", "PlayView")

## FlowArea 查询入口：本局是否已进入结算流程（结算期间不再触发限制重试）
func is_finishing_game() -> bool:
	return _is_finishing_game
