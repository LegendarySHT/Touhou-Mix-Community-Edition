extends RefCounted

## 一局游戏的预卷与正式播放控制。
## 负责起播、预卷倒计时推进、暂停/继续以及预卷到音频钟的交接；
## 准备阶段仍由 PlayView 负责，进入本会话后预卷与游玩统一按可暂停整体处理。

enum State { IDLE, PRE_ROLL, PLAYING }
enum AdvanceResult { NONE, COUNTDOWN, HANDED_OFF }

var playback_mgr: PlaybackDisplay = null
## 当前会话状态：空闲 / 预卷 / 正式游玩。
var state: State = State.IDLE
## 会话是否处于暂停（含准备阶段的逻辑冻结）。
var paused: bool = false
## 预卷总时长与需要跳过的空白余量（毫秒）。
var pre_roll_duration_ms: float = 0.0
var pre_roll_skip_ms: float = 0.0
## 预卷剩余时长（毫秒）；仅 PRE_ROLL 状态有效。
var pre_roll_remaining_ms: float = -1.0
## 最近一次预卷交接时音频钟是否已越过 0（供上层决定兜底保持时长）。
var last_handoff_crossed: bool = false
## 预卷提前起播后的传输是否因暂停挂起（继续时需恢复传输）。
var _transport_paused_in_pre_roll: bool = false


func _init(mgr: PlaybackDisplay) -> void:
	playback_mgr = mgr


## 复位会话（新一局或离开打歌页时调用）。
func reset() -> void:
	state = State.IDLE
	paused = false
	pre_roll_remaining_ms = -1.0
	last_handoff_crossed = false
	_transport_paused_in_pre_roll = false


## 配置本局预卷时长与跳过余量。
func configure_pre_roll(duration_ms: float, skip_ms: float) -> void:
	pre_roll_duration_ms = duration_ms
	pre_roll_skip_ms = skip_ms


func is_active() -> bool:
	return state != State.IDLE


func is_in_pre_roll() -> bool:
	return state == State.PRE_ROLL


func is_playing() -> bool:
	return state == State.PLAYING


## 暂停预卷或正式游玩；仅在后端确实起播时暂停传输。
func pause() -> void:
	if paused:
		return
	paused = true
	if state == State.IDLE or playback_mgr == null:
		return
	if playback_mgr.is_playing:
		playback_mgr.pause()
		if state == State.PRE_ROLL:
			_transport_paused_in_pre_roll = true
	else:
		# 预卷尚未提前起播，没有需要暂停的传输
		pass


## 继续预卷或正式游玩；返回是否真正恢复了后端传输（需要上层重新锚定游玩钟）。
func resume() -> bool:
	if not paused:
		return false
	paused = false
	match state:
		State.PLAYING:
			return _resume_playing()
		State.PRE_ROLL:
			return _resume_pre_roll()
		_:
			# 准备或空闲阶段没有传输可恢复
			return false


func _resume_playing() -> bool:
	if playback_mgr == null:
		GLogger.warning("Resume failed: playback manager unavailable", "PlaySession")
		return false
	if playback_mgr.is_paused:
		playback_mgr.resume()
		return true
	GLogger.warning("Resume skipped: transport not paused", "PlaySession")
	return false


func _resume_pre_roll() -> bool:
	if pre_roll_remaining_ms <= 0.0 or not _transport_paused_in_pre_roll:
		# 预卷尚未提前起播或倒计时已归零，由 tick_preroll / advance_pre_roll 负责起播
		return false
	_transport_paused_in_pre_roll = false
	if playback_mgr == null:
		GLogger.warning("Pre-roll resume failed: playback manager unavailable", "PlaySession")
		return false
	playback_mgr.resume()
	return true


## 开始预卷倒计时（准备阶段结束或等待继续后调用）。
func start_pre_roll(stage: String) -> void:
	if playback_mgr == null:
		state = State.IDLE
		GLogger.warning("Cannot start pre-roll: playback manager unavailable", "PlaySession")
		return
	state = State.PRE_ROLL
	paused = false
	_transport_paused_in_pre_roll = false
	var remaining_ms: float = maxf(0.0, pre_roll_duration_ms - pre_roll_skip_ms)
	# 关闭准备动画扣掉的空白余量可能让剩余时长短于提前起播所需（输出延迟 + 视觉校准延迟）；
	# 不足时按播放器给出的最小时长补齐，避免起播同步开销落在音符下落途中。
	var required_ms: float = playback_mgr.get_preroll_required_remaining_ms()
	if required_ms > remaining_ms:
		GLogger.info(
			"Pre-roll extended for audio latency: %.0fms -> %.0fms" % [remaining_ms, required_ms],
			"PlaySession")
		remaining_ms = required_ms
	pre_roll_remaining_ms = remaining_ms
	# 起播时机与提前量交给播放器（begin_preroll / tick_preroll / end_preroll），
	# 它掌握自己的输出延迟与视觉校准延迟，上层不自行计算。
	playback_mgr.begin_preroll(pre_roll_remaining_ms)
	GLogger.info(
		"Pre-roll countdown started: %.0fms (%s)" % [pre_roll_remaining_ms, stage],
		"PlaySession")


## 推进预卷倒计时；返回倒计时中、已交接或本帧无需推进（暂停/非预卷态）。
func advance_pre_roll(delta_ms: float) -> AdvanceResult:
	if state != State.PRE_ROLL or paused:
		return AdvanceResult.NONE
	pre_roll_remaining_ms -= delta_ms
	if pre_roll_remaining_ms > 0.0:
		if playback_mgr != null:
			playback_mgr.tick_preroll(pre_roll_remaining_ms)
		else:
			GLogger.warning("Pre-roll tick skipped: playback manager unavailable", "PlaySession")
		return AdvanceResult.COUNTDOWN
	_finish_pre_roll()
	return AdvanceResult.HANDED_OFF


func _finish_pre_roll() -> void:
	pre_roll_remaining_ms = 0.0
	_transport_paused_in_pre_roll = false
	state = State.PLAYING
	if playback_mgr != null:
		last_handoff_crossed = playback_mgr.end_preroll()
	else:
		last_handoff_crossed = false
		GLogger.warning("Pre-roll handoff without playback manager", "PlaySession")
	GLogger.info("Pre-roll finished, playback started", "PlaySession")
