extends ViewBase

class_name MusicPlayerView
## 音乐播放器页
##
## 与其他页面不同，本页不驱动播放——系统媒体控件与页面按钮的命令都经
## PlaybackDisplay.handle_media_command 执行，本页只订阅状态信号并更新界面。
## 这样页面切换、后台、失焦都不影响播放控制。
##
## 结构：TopBar（返回）/ Stage（封面 or 音符可视化）/ BottomBar（播放控制）。
## 曲库为 Stage 内覆盖的子页（逻辑在 LibraryLayer.gd），播放列表为右侧滑入
## 面板（逻辑在 PlaylistPanel.gd）。本脚本只留页面骨架：播放控制、媒体会话、
## 进度/封面/歌曲信息、主题、面板开关按钮与主栏让位动画。

const WORK_STATE := UIStateManager.UIState.MUSIC_PLAYER_VIEW
## 播放方式枚举直接引用 manager 的，避免两处字面量漂移。
## 用 preload 拿而不是全局类名：全局类表可能因编辑器缓存过期而缺失该条目，
## 那样本脚本会在**解析期**直接报错（整页加载失败）。preload 不依赖全局类表。
const PlaybackTypesLib := preload("res://Game/PlaybackTypes.gd")
const RepeatMode := PlaybackTypesLib.RepeatMode
## 子页脚本用 preload 常量做类型标注，不依赖全局类缓存
const LibraryLayerScript := preload("res://UI/Views/MusicPlayerView/LibraryLayer.gd")
const PlaylistPanelScript := preload("res://UI/Views/MusicPlayerView/PlaylistPanel.gd")
const NoteRollViewScript := preload("res://UI/Views/MusicPlayerView/NoteRollView.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 进度条拖动中，避免被 _process 回写打断
var _progress_dragging: bool = false

func _on_view_ready() -> void:
	_apply_fonts()
	UiStatMGR.state_changed.connect(_on_ui_state_changed)
	EvtBus.chart_metadata_updated.connect(_on_chart_metadata_updated)
	# _process 只在播放器页启用，进入/离开由 state_changed 驱动，避免常驻每帧空转
	set_process(false)
	if not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)

	%ProgressSlider.drag_started.connect(func(): _progress_dragging = true)

	# 主栏让位动画与曲库开合是绑定的一对，由页面统一编排
	%LibraryLayer.opened.connect(_main_slide_out)
	%LibraryLayer.closed.connect(_main_slide_in)
	%LibraryLayer.favorite_requested.connect(_on_favorite_requested)
	%PlaylistPanel.favorite_requested.connect(_on_favorite_requested)

	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.current_song_changed.connect(_on_current_song_changed)
		mgr.transport_changed.connect(_on_transport_changed)
		mgr.playback_state_changed.connect(_on_playback_state_changed)
		mgr.repeat_mode_changed.connect(_on_repeat_mode_changed)
		# 本页会话读自己的总音量配置（[Playback]），不读谱面音量：滑块初值取自本页音量
		# （不用 per-MIDI 值回填，否则会把上一首的 per-MIDI 音量固化成页面设置）
		%MidiVolSlider.set_block_signals(true)
		%VocalVolSlider.set_block_signals(true)
		%MidiVolSlider.value = mgr.get_player_midi_linear()
		%VocalVolSlider.value = mgr.get_player_vocal_db()
		%MidiVolSlider.set_block_signals(false)
		%VocalVolSlider.set_block_signals(false)

	_apply_stage_mode()
	# 收藏夹内容变化时，若当前播放列表来源于该收藏夹则同步刷新
	if not EvtBus.favorites_loaded.is_connected(_refresh_playlist_from_source_favorite_if_active):
		EvtBus.favorites_loaded.connect(_refresh_playlist_from_source_favorite_if_active)
	if not EvtBus.favorites_updated.is_connected(_refresh_playlist_from_source_favorite_if_active):
		EvtBus.favorites_updated.connect(_refresh_playlist_from_source_favorite_if_active)
	if not EvtBus.favorite_midi_changed.is_connected(_on_favorite_midi_changed):
		EvtBus.favorite_midi_changed.connect(_on_favorite_midi_changed)
	if not EvtBus.favorite_list_deleted.is_connected(_on_favorite_list_deleted):
		EvtBus.favorite_list_deleted.connect(_on_favorite_list_deleted)
	# 扫描/校验完成后补一次刷新（进入页面时索引可能尚未就绪）
	var fsm := ServiceHub.fs
	if fsm != null and not fsm.resources_ready.is_connected(_on_resources_ready_for_favorite_refresh):
		fsm.resources_ready.connect(_on_resources_ready_for_favorite_refresh)
	if not EvtBus.charts_cache_validated.is_connected(_on_charts_validated_for_favorite_refresh):
		EvtBus.charts_cache_validated.connect(_on_charts_validated_for_favorite_refresh)
	# 懒加载视图的 _ready 可能晚于 state_changed，两处都调 _activate_page（幂等）
	if UiStatMGR.current_state == WORK_STATE:
		_activate_page()

func _on_view_exit() -> void:
	if EvtBus.favorites_loaded.is_connected(_refresh_playlist_from_source_favorite_if_active):
		EvtBus.favorites_loaded.disconnect(_refresh_playlist_from_source_favorite_if_active)
	if EvtBus.favorites_updated.is_connected(_refresh_playlist_from_source_favorite_if_active):
		EvtBus.favorites_updated.disconnect(_refresh_playlist_from_source_favorite_if_active)
	if EvtBus.favorite_midi_changed.is_connected(_on_favorite_midi_changed):
		EvtBus.favorite_midi_changed.disconnect(_on_favorite_midi_changed)
	if EvtBus.favorite_list_deleted.is_connected(_on_favorite_list_deleted):
		EvtBus.favorite_list_deleted.disconnect(_on_favorite_list_deleted)
	var fsm := ServiceHub.fs
	if fsm != null and fsm.resources_ready.is_connected(_on_resources_ready_for_favorite_refresh):
		fsm.resources_ready.disconnect(_on_resources_ready_for_favorite_refresh)
	if EvtBus.charts_cache_validated.is_connected(_on_charts_validated_for_favorite_refresh):
		EvtBus.charts_cache_validated.disconnect(_on_charts_validated_for_favorite_refresh)

func _on_language_changed(_language_index: int) -> void:
	if is_inside_tree():
		_refresh_song_info()

func _on_current_song_changed(data) -> void:
	_refresh_song_info()
	_refresh_cover()
	%NoteRollView.bind(data)

func _on_transport_changed() -> void:
	_refresh_song_info()

## 播放/暂停键跟随实际播放态。current_song_changed 在 play() 之前发出（点歌单、
## 自动换曲都走 play_playlist_index），彼时 is_playing 还是 false，只靠它同步
## 按钮会慢一拍——真正的状态翻转在 playback_state_changed 里
func _on_playback_state_changed() -> void:
	var mgr := ServiceHub.playback
	_set_play_pause_pressed(mgr != null and mgr.is_playing)

func _on_repeat_mode_changed(_mode: int) -> void:
	_sync_repeat_btn()

func _on_ui_state_changed(_old: int, new: int) -> void:
	if new == WORK_STATE:
		_activate_page()
	elif _old == WORK_STATE:
		# 离开本页停掉每帧进度刷新，并恢复默认帧率（0 = vsync 主导）
		set_process(false)
		# 交叉淡入到一半就离场：杀掉 tween 并把两侧视图归位 —— 被 kill 的 tween 不会触发
		# 收尾回调，不收就会留下两个半透明的视图（且 NoteRollView 会一直每帧重绘）。
		# 注意顺序：归位会按舞台态设一次帧率，下面紧接着恢复 0，别调换。
		AniMGR.stop_tween(STAGE_FADE_TWEEN_ID)
		_snap_stage_views(%StageSwitchBtn.button_pressed)
		Engine.max_fps = 0
		var mgr := ServiceHub.playback
		# 去 TrackView（同一首歌的另一种视图）与设置页都保留媒体会话：
		# unregister_view 会 clear() 通知并 stop() 播放，切回来又要重建 —— 表现为
		# 通知闪一下、歌曲被停掉再重播。其余出口才注销并交还会话。
		if new != UIStateManager.UIState.TRACK_VIEW \
				and new != UIStateManager.UIState.SETTINGS_VIEW:
			# 离开本页 = 退出播放；同时把活动会话交还给单曲槽(B)，A 只在本页期间活动
			if mgr != null:
				mgr.unregister_view(self)
				mgr.end_user_session()

func _process(_delta: float) -> void:
	_refresh_progress()

## 进度条：拖动中不回写，其余按播放位置更新
func _refresh_progress() -> void:
	if _progress_dragging:
		return
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 时长是 load 后才可知的；若 max 停在 HSlider 默认 100，value 会被 clamp 满
	var dur: float = mgr.get_backend_duration_ms()
	if dur > 0.0 and absf(%ProgressSlider.max_value - dur) > 0.5:
		%ProgressSlider.max_value = dur
	%ProgressSlider.value = clampf(mgr.get_realtime_position_ms(), 0.0, %ProgressSlider.max_value)
	_update_time_labels(mgr)


func _on_progress_drag_ended(value_changed: bool) -> void:
	_progress_dragging = false
	if not value_changed:
		return
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.seek(%ProgressSlider.value)

## 页面激活：注册媒体会话、灌入播放列表、起播、刷新界面。
## 幂等，且需在 _ready 之后再跑一遍——懒加载视图 add_child 后才进入树，_ready
## 可能晚于 state_changed，那时机 @onready 尚未赋值、_on_ui_state_changed 会静默失效。
func _activate_page() -> void:
	set_process(true)
	# 每次进页面都要重新注册：离开本页时 _on_ui_state_changed 会 unregister_view，
	# 不重新注册则 has_view() 为 false，系统媒体卡片不显示、媒体命令被直接丢弃。
	ServiceHub.playback.register_view(self)
	var mgr := ServiceHub.playback
	if mgr != null:
		# 本页会话读自己的总音量配置（[Playback]），不读谱面音量：回页面后重新下发
		mgr.set_player_volumes(%MidiVolSlider.value, %VocalVolSlider.value)
		# 熄屏/深后台期间 C# 可能已自行切到下一首（纯音频）：先对账把显示/配置补齐，
		# 再决定是否起播（对账后 current_midi_data 才与 C# 当前曲一致）
		mgr.reconcile_current_song()
		_ensure_playing(mgr)
	# 从其它页面返回本页时复位全部开关：面板/模式是子页状态，不跨页面保留。
	# 曲库/播放列表/音量连 toggled，取消按下即收起；StageSwitchBtn 连的是 pressed，
	# 程序化取消按下不触发，由下方 _apply_stage_mode 同步视图。
	for b in [%LibraryBtn, %PlaylistBtn, %VolumeBtn, %StageSwitchBtn]:
		if b.button_pressed:
			b.button_pressed = false
	_refresh_panel_btn_tint()
	_refresh_song_info()
	_refresh_cover()
	_apply_stage_mode()
	# 回页面/回前台时复位进度条：拖动若被切后台打断会残留 _progress_dragging，
	# 之后 _refresh_progress 会一直提前返回（条冻结、而时长文案另算会显得"数字在走"）。
	# 这里强制收尾并重算量程，保证两者同源同步。
	_progress_dragging = false
	_sync_progress_range()
	if mgr != null:
		%NoteRollView.bind(mgr.current_midi_data)
	# 曲库不再预载：池子/排序/封面全部推迟到用户按下「曲库」，且建卡按帧摊开
	# （LibraryLayer.LIBRARY_GROW_BUDGET）。进页时预热等于在用户没看曲库的时候
	# 白建一屏卡片 + 白解码一屏封面，代价却落在刚进页面、还在看封面的那一秒。

func _apply_fonts() -> void:
	GlassStyle.apply_font(%SongTitleText, "semibold", 26)
	GlassStyle.apply_font(%SongArtistText, "regular", 20)
	GlassStyle.apply_font(%CurrentTimeText, "medium", 19)
	GlassStyle.apply_font(%TotalTimeText, "medium", 19)
	GlassStyle.apply_font(%MidiVolLabel, "medium", 17)
	GlassStyle.apply_font(%VocalVolLabel, "medium", 17)

## 接入主题色：底栏与文字色由主题变体提供，这里刷新图标贴图染色。
func apply_theme() -> void:
	_apply_icon_tints()

## 出场：整页缩放淡出
func _play_exit() -> Tween:
	# 打断进行中的入场，避免它继续把已隐藏的区块淡回来
	_entry_pending = false
	return AniMGR.animate_fade_scale_out(self, Vector2.ONE * 0.97, 0.18, "mpv_exit")

## 入场：两段（先复位+置起始态，再逐块滑入）。await 无法用单个 Tween 表达，返回 null。
## 关键：每段动画用各自的 tween id。AnimationManager._create_tween 会 kill 同名
## tween，被 kill 的属性会停在设定值上（曾导致底栏永久透明却仍可点）。
func _play_enter() -> Tween:
	if not _entry_pending:
		_play_enter_stages()
	return null

func _play_enter_stages() -> void:
	if _entry_pending:
		return   # 入场进行中，忽略重复触发
	_entry_pending = true
	# 复位整页状态（上次退出可能已缩放淡出）
	visible = true
	modulate.a = 1.0
	offset_transform_position = Vector2.ZERO
	offset_transform_scale = Vector2.ONE
	%MainColumn.offset_transform_position_ratio = Vector2.ZERO
	%MainColumn.offset_transform_position = Vector2.ZERO

	var staged := _stage_staged_nodes()
	await get_tree().create_timer(0.22).timeout
	if not _entry_pending:
		return
	_animate_staged_in(staged)
	_entry_pending = false

## 预置各区块的起始态（隐藏 + 偏移），避免轮到它们之前已在目标位置显示
func _stage_staged_nodes() -> Dictionary:
	var staged := {}
	# 偏移量取控件高度的量级才有「从边缘进入」的感觉（50px 在 1080p 上几乎看不出）
	var bh: float = (%BottomBar as Panel).size.y + 40.0
	var sw: float = %StageSwitchBtn.size.x + 40.0
	_stage_one(staged, "stage", %Stage, Vector2.ZERO, Vector2(0.94, 0.94))
	_stage_one(staged, "bottom", %BottomBar, Vector2(0, bh))
	_stage_one(staged, "switch", %StageSwitchBtn, Vector2(sw, 0))
	return staged

func _stage_one(staged: Dictionary, key: String, node: CanvasItem, from_offset: Vector2,
		from_scale: Vector2 = Vector2.ONE) -> void:
	var c := node as Control
	if c != null:
		c.offset_transform_enabled = true
		c.offset_transform_position = from_offset
		c.offset_transform_scale = from_scale
	node.modulate.a = 0.0
	staged[key] = [node, from_offset, from_scale]

## 第 2 阶段：各区块归位淡入
func _animate_staged_in(staged: Dictionary) -> void:
	# 错峰入场：舞台先落定，控件随后从边缘滑入，避免四个区块同时到齐显得平
	if staged.has("stage"):
		AniMGR.animate_fade_scale_in(staged["stage"][0], staged["stage"][2], 0.30, "mpv_stage")
	if staged.has("top"):
		AniMGR.animate_fade_slide_in(staged["top"][0], staged["top"][1], 0.26, "mpv_top")
	if staged.has("bottom"):
		AniMGR.animate_fade_slide_in(staged["bottom"][0], staged["bottom"][1], 0.30, "mpv_bottom")
	if staged.has("switch"):
		AniMGR.animate_fade_slide_in(staged["switch"][0], staged["switch"][1], 0.24, "mpv_switch")

## 入场进行中（用于中途退出时打断）
var _entry_pending: bool = false

## 播放器页帧率上限：封面态 30 / 可视化态 60（见 _apply_stage_mode）
const FPS_COVER_MODE := 30
const FPS_STAGE_MODE := 60

## 封面 ↔ 可视化交叉淡入：tween id 与时长。
## id 必须独立于入场动画的 "mpv_stage"/"mpv_exit"/封面翻面的 "mpv_cover_flip"——
## create_managed_tween 同名会 kill，混用会互相打断（被 kill 的属性会停在设定值上）。
const STAGE_FADE_TWEEN_ID := "mpv_stage_fade"
const STAGE_FADE_SEC := 0.22

## 进入页面时确保在播。列表权威在 C# MidiCore（唯一事实来源），
## 跨重启由 MidiCore 落盘 / restore_playlist 读回，这里不再做第二份副本的同步。
## 判据只看 is_playing：stop() 不清 current_midi_data，用它判断会永远不重播。
## 随机重排只发生在初次进入（列表从盘恢复）与「打乱列表」按钮，返回本页不重洗。
func _ensure_playing(mgr) -> void:
	# 要用用户播放列表(A)时先确保它就绪：C# 侧为空先读盘恢复，仍为空则借单曲槽那首(B)。
	# 正常通道（演奏/试听/媒体播种）只写单曲槽、不碰 A，所以这里必须自己确保 A 可用；
	# 为此本页的播放动作天然就是"开始播放 A"，与用户从 TrackView 试听过来不冲突。
	mgr.ensure_user_playlist()
	# 播放列表来源于收藏夹时，按收藏夹最新内容重同步，避免沿用旧列表
	_refresh_playlist_from_source_favorite(mgr)
	# 本页 = 用户播放列表(A)会话：显式清掉可能残留的单曲槽标记，
	# 否则 A 有内容也会被当作单曲槽而"播完不推进"
	mgr.begin_user_session()
	mgr.align_index_to_current()
	if mgr.is_playing:
		return
	# 从设置页返回等"同曲暂停"场景：直接续播，不重新起曲
	# （play_playlist_index 会重新 load_midi + 从 0 起播，把暂停位置丢掉）
	if mgr.is_paused:
		var resume_pos_ms: float = mgr.position_ms
		mgr.resume()
		# 音源重载会把后端合成器位置清零：续播后恢复到暂停时的位置
		if resume_pos_ms > 0.001 and not mgr.deferred_play_pending:
			mgr.seek(resume_pos_ms)
		return
	if MidiCore.GetCount() == 0:
		return
	# restore 已把索引对准 saved 位置；已恢复列表则从当前索引续播
	mgr.play_playlist_index(mgr.playlist_index)


## 进入本页或收藏夹变化时，若播放列表关联了收藏夹，则用收藏夹当前内容刷新列表
func _refresh_playlist_from_source_favorite_if_active() -> void:
	if UiStatMGR.current_state != WORK_STATE:
		return
	var mgr := ServiceHub.playback
	if mgr != null:
		_refresh_playlist_from_source_favorite(mgr)

func _on_favorite_midi_changed(favorite_id: String, _midi_id: String, _added: bool) -> void:
	if favorite_id != String(MidiCore.GetSourceFavId()):
		return
	_refresh_playlist_from_source_favorite_if_active()

func _on_favorite_list_deleted(favorite_id: String) -> void:
	if favorite_id != String(MidiCore.GetSourceFavId()):
		return
	_refresh_playlist_from_source_favorite_if_active()

func _on_resources_ready_for_favorite_refresh() -> void:
	_refresh_playlist_from_source_favorite_if_active()

func _on_charts_validated_for_favorite_refresh(_changed: bool) -> void:
	_refresh_playlist_from_source_favorite_if_active()

func _refresh_playlist_from_source_favorite(mgr) -> void:
	var fav_id: String = String(MidiCore.GetSourceFavId())
	if fav_id.is_empty():
		return
	var fav_mgr := ServiceHub.favorite
	if fav_mgr == null:
		GLogger.warning("收藏夹管理器未就绪，跳过收藏夹播放列表刷新 fav_id=%s" % fav_id, "MusicPlayerView")
		return
	if fav_mgr.get_favorite(fav_id) == null:
		# 源收藏夹已被删除：解除关联并落盘，保留现有播放列表
		if not MidiCore.ClearSourceFavIdAndSave():
			GLogger.warning("源收藏夹已删除，但解除关联未能落盘 fav_id=%s" % fav_id, "MusicPlayerView")
		return
	var fsm := ServiceHub.fs
	if not ChartDB.IsOpen() or fsm == null or not fsm.resources_scanned or fsm.charts_index.is_empty():
		# 索引尚未就绪：资源扫描/校验完成后经 resources_ready / charts_cache_validated 重试
		GLogger.debug("谱面索引未就绪，收藏夹播放列表刷新延后 fav_id=%s" % fav_id, "MusicPlayerView")
		return
	var keys: Array = fav_mgr.get_chart_keys_of_favorite(fav_id)
	if _same_playlist_keys(keys, mgr.playlist_keys()):
		return
	if not mgr.refresh_user_playlist_from_keys(keys):
		GLogger.warning("按收藏夹刷新播放列表失败 fav_id=%s" % fav_id, "MusicPlayerView")

## 比较两份播放列表内容（忽略顺序，收藏夹按加入顺序存储而持久化列表为规范序）
func _same_playlist_keys(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	var sorted_a: Array = a.duplicate()
	var sorted_b: Array = b.duplicate()
	sorted_a.sort()
	sorted_b.sort()
	for i in sorted_a.size():
		if str(sorted_a[i]) != str(sorted_b[i]):
			return false
	return true


# ── 舞台 ──────────────────────────────────────────────

func _on_stage_switch_pressed() -> void:
	_fade_stage_to(%StageSwitchBtn.button_pressed)

## 封面 ↔ 可视化交叉淡入（唯一带过渡的切换入口：用户点击）。
##
## 【为什么不用 AniMGR.animate_fade_in/out】那两个方法会写 visible（fade_out 收尾时隐藏）
## 并调 ServiceHub.textScroll.resume/suspend_page —— 那是**页面级**语义，用在 Stage 子视图上会让
## 淡出的一方当场消失、还会误动页面文字滚动（同 NoteSkinAdjust 里记下的教训）。
## 这里只补 modulate:a，避开三处属性所有权：
##   - Stage 自己的 modulate 归入场动画（"mpv_stage"）
##   - _cover_panel.offset_transform_scale 归封面翻面（"mpv_cover_flip"）
##   - Engine.max_fps 归 _apply_stage_mode / _on_ui_state_changed
##
## 【收尾必须 visible=false】NoteRollView 的 _process 只看 is_visible_in_tree()：
## 只把 alpha 归 0 会让它继续每帧 queue_redraw（白白重扫窗口 + 绘制）。
func _fade_stage_to(show_roll: bool) -> void:
	var incoming: Control = %NoteRollView if show_roll else %CoverPanel
	var outgoing: Control = %CoverPanel if show_roll else %NoteRollView

	# 同名 tween 会被 create_managed_tween 直接 kill，而被 kill 的属性停在当前插值处：
	# 不假设两侧 alpha，直接从当前值续跑到目标（快速连点也不会跳变）。
	AniMGR.stop_tween(STAGE_FADE_TWEEN_ID)
	incoming.visible = true
	outgoing.visible = true
	# 可视化侧必须"可见 + alpha 0"才谈得上淡入：_draw 在不可见时根本不会被调用
	if show_roll:
		incoming.queue_redraw()
	# 过渡期间钉 60fps（封面态本身 30fps 够用，但淡入要顺）
	_apply_stage_fps(FPS_STAGE_MODE)

	var tw := AniMGR.create_managed_tween(self, STAGE_FADE_TWEEN_ID)
	if tw == null:
		# 拿不到 tween（管理器异常）：退回瞬时切换，别把页面留在两个视图重叠的状态
		_apply_stage_mode()
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	tw.tween_property(incoming, "modulate:a", 1.0, STAGE_FADE_SEC)
	tw.tween_property(outgoing, "modulate:a", 0.0, STAGE_FADE_SEC)
	tw.chain()
	tw.tween_callback(func() -> void:
		_snap_stage_views(show_roll)
		_apply_stage_fps(FPS_STAGE_MODE if show_roll else FPS_COVER_MODE)
	)

## 把两侧视图直接摆到目标态（无动画）：活动方可见且 alpha=1，非活动方 alpha=0 **且隐藏**。
## 被 kill 的 tween 不会触发收尾回调，所以"进页面复位 / 离场打断 / 无 tween 兜底"都要显式调它。
func _snap_stage_views(show_roll: bool) -> void:
	%CoverPanel.visible = not show_roll
	%NoteRollView.visible = show_roll
	%CoverPanel.modulate.a = 0.0 if show_roll else 1.0
	%NoteRollView.modulate.a = 1.0 if show_roll else 0.0

## 帧率上限落定。本页未激活（预加载等场景）时不抢全局帧率，交给 _activate_page 在入场时设置。
func _apply_stage_fps(fps: int) -> void:
	if is_inside_tree() and is_visible_in_tree():
		Engine.max_fps = fps

## 舞台模式由 StageSwitchBtn 的 button_pressed 表达：未按下=封面，按下=可视化。
## 按钮是 toggle_mode，两态贴图（texture_normal / texture_pressed）已由 tscn 给好。
## 帧率随内容定：封面态近乎静态 30fps 足够（高刷设备上省一半以上渲染功耗），
## 可视化态音符跟拍滚动保 60；离开本页时恢复 0 交还 vsync 主导。
##
## 本函数是**瞬时**路径（初值同步 / 每次进页面复位），用户点击走 _fade_stage_to。
func _apply_stage_mode() -> void:
	var show_roll: bool = %StageSwitchBtn.button_pressed
	# 淡入到一半被叫回（进页面复位）时先杀掉在飞的 tween 并归位，否则会停在两侧半透明
	AniMGR.stop_tween(STAGE_FADE_TWEEN_ID)
	_snap_stage_views(show_roll)
	_apply_stage_fps(FPS_STAGE_MODE if show_roll else FPS_COVER_MODE)

# ── 底部控制 ──────────────────────────────────────────

func _on_back_pressed() -> void:
	UiStatMGR.go_back_to(UIStateManager.UIState.ALBUM_VIEW)

## 去音轨编辑页：把当前播放的 MIDI 整给 TrackView（当前没有在播的歌则不响应）
func _on_track_view_pressed() -> void:
	var mgr := ServiceHub.playback
	var midi: MidiData = mgr.current_midi_data if mgr != null else null
	if midi == null:
		return
	if midi.chart_key.is_empty() and not midi.id.is_empty():
		# 投影来源的 MidiData 可能没带规范键，按 id 补一次水合
		var m: MidiData = DataMGR.get_midi_by_id(midi.id)
		if m != null:
			midi = m
	UiStatMGR.change_state(UIStateManager.UIState.TRACK_VIEW)
	EvtBus.enter_track_view_with.emit.call_deferred(midi)

func _on_prev_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.handle_media_command("prev", -1.0)

func _on_next_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.handle_media_command("next", -1.0)

## button_pressed 语义：正在播放。默认（未按下）显示播放图标，按下显示暂停图标。
func _on_play_pause_toggled(_pressed: bool) -> void:
	# 只处理「因播放状态变化而被动更新」之外的用户点击，避免与状态同步互相触发
	if _syncing_pause_btn:
		return
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 点击时的目标状态 = 本次点击后按钮将处的状态
	var want_playing: bool = %PlayPauseBtn.button_pressed
	if want_playing == mgr.is_playing and not mgr.is_paused:
		return
	mgr.handle_media_command("play" if want_playing else "pause", -1.0)

var _syncing_pause_btn: bool = false

## 播放方式两态：默认=循环播放（顺序），按下=随机。
## 三态循环（顺序/列表循环/单曲）由媒体控件的 repeat 键承担，按钮只做两态。
func _on_repeat_toggled(pressed: bool) -> void:
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	if _syncing_repeat_btn:
		return
	var want := RepeatMode.SHUFFLE if pressed else RepeatMode.REPEAT_ALL
	if mgr.repeat_mode == want:
		return
	mgr.set_repeat_mode(want)

var _syncing_repeat_btn: bool = false

## 三个面板按钮的 toggle 状态即面板开关：想关面板就把它 button_pressed 置 false。
## 按下态同时用主题强调色点亮（未按下为原色）。
func _on_volume_toggled(on: bool) -> void:
	%VolumePopup.visible = on
	_refresh_panel_btn_tint()

func _on_library_toggled(on: bool) -> void:
	if on:
		%PlaylistBtn.button_pressed = false   # 打开曲库即收起播放列表（其 toggled 会执行收起）
		%LibraryLayer.open()
	else:
		%LibraryLayer.close()
	_refresh_panel_btn_tint()

func _on_playlist_toggled(on: bool) -> void:
	if on:
		%LibraryBtn.button_pressed = false
		%PlaylistPanel.open()
	else:
		%PlaylistPanel.close()
	_refresh_panel_btn_tint()

## 图标贴图是白色描线，浅色模式下会消失在浅底上，需按主题翻成常规文字色
func _icon_color() -> Color:
	return GlassStyle.text_primary()

## TextureButton 没有 icon_*_color 主题项（只有 StyleBox），贴图不会被主题染色，
## 只能逐节点 self_modulate 接入主题。
func _apply_icon_tints() -> void:
	var normal := _icon_color()
	var dim := GlassStyle.text_dim()
	for b in [%BackBtn, %TrackViewBtn, %StageSwitchBtn, %PrevBtn, %PlayPauseBtn, %NextBtn, %RepeatBtn]:
		b.self_modulate = normal
	%EqualizerBtn.self_modulate = dim
	_refresh_panel_btn_tint()

func _refresh_panel_btn_tint() -> void:
	var off := _icon_color()
	var on := GlassStyle.accent_fill("violet")
	for b in [%VolumeBtn, %LibraryBtn, %PlaylistBtn]:
		b.self_modulate = on if b.button_pressed else off

func _on_midi_volume_changed(value: float) -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.set_player_volumes(value, %VocalVolSlider.value)

func _on_vocal_volume_changed(value: float) -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.set_player_volumes(%MidiVolSlider.value, value)

# ── 曲库开合（页面侧）─────────────────────────────────

## 打开曲库时主页面整体上移：offset_transform_position 与 offset_transform_position_ratio 一起动。
## ratio.y: -1（全出屏）→ 0（屏幕内基准位），同时
## offset_transform_position.y: 0 → MAIN_UP_SHIFT，两者叠加使播放栏刚好停在顶部。
const MAIN_UP_SHIFT := 160.0

func _main_slide_out() -> void:
	%MainColumn.offset_transform_enabled = true
	%MainColumn.offset_transform_position_ratio = Vector2(0, -1.0)
	%MainColumn.offset_transform_position = Vector2.ZERO
	# 两条通道同一个 tween 驱动，真正同步
	AniMGR.animate_offset_and_ratio_to(%MainColumn, Vector2(0, MAIN_UP_SHIFT),
		Vector2(0, -1), 0.28, "MpvMainUp")

## 回落：同样两通道一起反向
func _main_slide_in() -> void:
	%MainColumn.offset_transform_enabled = true
	AniMGR.animate_offset_and_ratio_to(%MainColumn, Vector2.ZERO,
		Vector2(0, 0), 0.24, "MpvMainDown")

# ── 收藏选择器（曲库单曲/批量与播放列表共用）──────────

## 收到的是 chart_id 列表（曲库投影的 key / 播放列表项的 chart_id），选择收藏夹后批量入
func _on_favorite_requested(midis: Array) -> void:
	if midis.is_empty() or PopupWindow.instance == null:
		return
	var fav_id: String = await PopupWindow.instance.show_favorite_picker()
	if fav_id.is_empty():
		return
	ServiceHub.favorite.add_ids_to_favorite(fav_id, midis)

# ── 状态刷新 ──────────────────────────────────────────

func _refresh_song_info() -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		# 后台换曲后显示侧可能还没对账：读之前先按需对齐，避免页面停在旧歌
		mgr.sync_display_if_needed()
	var data: MidiData = mgr.current_midi_data if mgr != null else null
	if data == null:
		%SongTitleText.set_scroll_text(I18n.t("未在播放"))
		%SongArtistText.set_scroll_text("")
		_set_play_pause_pressed(false)
	else:
		%SongTitleText.set_scroll_text(data.song_name if not data.song_name.is_empty() else data.name)
		# 与 PlayView 的显示逻辑一致：第二行显示作曲（author_name），不是 MIDI 作者
		%SongArtistText.set_scroll_text(data.author_name if not data.author_name.is_empty() else I18n.t("未知作者"))
		# 正在播放 → 按下态（暂停图标）；已暂停 → 默认态（播放图标）
		_set_play_pause_pressed(mgr != null and mgr.is_playing)
	_sync_repeat_btn()
	_sync_progress_range()

## mm:ss 格式
func _fmt_time(ms: float) -> String:
	var total_s := int(maxf(ms, 0.0) / 1000.0)
	return "%d:%02d" % [int(total_s / 60.0), total_s % 60]

## 当前时间 / 总时间标签
func _update_time_labels(mgr) -> void:
	var pos: float = mgr.get_realtime_position_ms()
	%CurrentTimeText.text = _fmt_time(pos)
	%TotalTimeText.text = _fmt_time(mgr.get_backend_duration_ms())

## 进度条上限随当前曲目时长
func _sync_progress_range() -> void:
	var mgr := ServiceHub.playback
	var dur: float = mgr.get_backend_duration_ms() if mgr != null else 0.0
	%ProgressSlider.max_value = maxf(dur, 1.0)
	%ProgressSlider.step = 1.0

## 以 button_pressed 反映播放态。用 _syncing_* 防止「状态同步」与「用户点击」互相触发
func _set_play_pause_pressed(playing: bool) -> void:
	if %PlayPauseBtn.button_pressed == playing:
		return
	_syncing_pause_btn = true
	%PlayPauseBtn.button_pressed = playing
	_syncing_pause_btn = false

## 以 button_pressed 反映播放方式：按下=随机，默认=循环
func _sync_repeat_btn() -> void:
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	var random_on := mgr.repeat_mode == RepeatMode.SHUFFLE
	if %RepeatBtn.button_pressed == random_on:
		return
	_syncing_repeat_btn = true
	%RepeatBtn.button_pressed = random_on
	_syncing_repeat_btn = false

# ── 封面 ──────────────────────────────────────────────

const COVER_ITEM_ID := "music_player_cover"

## 翻面动画时长：前半程收窄（贴图还在旧的），后半程展开（已换成新的）。
## 两段用同一个 tween 串行驱动，不能并行——并行的话会在贴图还没换时就展开。
const COVER_FLIP_SHRINK_SEC := 0.15
const COVER_FLIP_EXPAND_SEC := 0.19
const COVER_FLIP_TWEEN_ID := "mpv_cover_flip"
const COVER_FLIP_MIN_SCALE_X := 0.03

## 首张封面直出不翻面（还没有"上一张"可翻）；换曲才翻
var _cover_first_load: bool = true

## 后台补充/刷新封面后重新加载当前播放曲目的封面
func _on_chart_metadata_updated(_chart_key: String) -> void:
	if UiStatMGR.current_state == WORK_STATE:
		_refresh_cover()

## 当前封面所属曲子（file_hash/id）。翻面的语义是"换了一首歌"，不是"重新请求了封面"：
## 离开页面再回来、或 CoverLoader 命中缓存同步回调时，曲子没变就不该翻。
var _cover_chart_id: String = ""

func _refresh_cover() -> void:
	var mgr := ServiceHub.playback
	var data: MidiData = mgr.current_midi_data if mgr != null else null
	if data == null:
		CoverLoader.cancel(COVER_ITEM_ID)
		_kill_cover_flip()
		_cover_first_load = true
		_cover_chart_id = ""
		%CoverImage.texture = null
		%CoverEmptyText.visible = true
		return
	var fs_mgr := ServiceHub.fs
	if fs_mgr == null:
		return
	var chart_id := data.file_hash if not data.file_hash.is_empty() else data.id
	var song_changed := chart_id != _cover_chart_id
	_cover_chart_id = chart_id
	CoverLoader.request_load(COVER_ITEM_ID, fs_mgr.get_cover_path_by_midiData(data),
		_on_cover_loaded.bind(song_changed))

## song_changed 由 _refresh_cover 绑定传入（CoverLoader 固定只回传三个参数）。
## 这里不写默认值：默认值只在直接调用时生效，callv/bind 路径下不参与，留着反而误导。
func _on_cover_loaded(_path: String, tex: Texture2D, _version: int, song_changed: bool) -> void:
	# 首次（进页面）或仍是同一首（回页面复用缓存/重复刷新）直接换图
	if _cover_first_load or not song_changed or not is_inside_tree():
		_cover_first_load = false
		_kill_cover_flip()
		%CoverImage.texture = tex
		%CoverEmptyText.visible = tex == null
		return
	_start_cover_flip(tex)

## 封面左右翻转：缩放到 x≈0 → 换贴图 → 展开回 1。
## 作用在 CoverPanel（Stage 下的封面容器，含 AspectRatio 与占位文字）而不是封面贴图本身：
## 整块内容一起翻，"新封面从侧棱展开"的感觉才成立，也顺带翻掉了占位标签。
## 用 offset_transform_scale（纯视觉，不动布局）——改 size 会触发 AspectRatioContainer
## 重排 + 圆角 shader 重算，翻一次就是一次布局抖动。
func _start_cover_flip(tex: Texture2D) -> void:
	_kill_cover_flip()
	var flip_node: Control = %CoverPanel
	flip_node.offset_transform_enabled = true
	flip_node.offset_transform_scale = Vector2.ONE
	var tw := AniMGR.create_managed_tween(flip_node, COVER_FLIP_TWEEN_ID)
	if tw == null:
		%CoverImage.texture = tex
		%CoverEmptyText.visible = tex == null
		return
	tw.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	tw.tween_property(flip_node, "offset_transform_scale:x", COVER_FLIP_MIN_SCALE_X, COVER_FLIP_SHRINK_SEC)
	# 收窄到棱边时换图：这一刻宽度只有几个像素，看不到跳变。
	# set_trans/set_ease 只作用于"之后追加"的 tweener，故换图后要重新设一遍。
	tw.tween_callback(func() -> void:
		%CoverImage.texture = tex
		%CoverEmptyText.visible = tex == null
	)
	tw.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	tw.tween_property(flip_node, "offset_transform_scale:x", 1.0, COVER_FLIP_EXPAND_SEC)

## 打断翻面并把封面缩放复位（换曲/离开页面时调用，避免停在压扁状态）
func _kill_cover_flip() -> void:
	AniMGR.stop_tween(COVER_FLIP_TWEEN_ID)
	%CoverPanel.offset_transform_scale = Vector2.ONE

## 全局封面缓存被后台回收（见 Core/MemoryGC.gd）后复位本页封面状态。
## 关键是把 _cover_chart_id 清掉：回页面时 _refresh_cover 才算"换了一首"→ 走直出分支，
## 否则会被判为"同一首"而跳过（本该重载的那次不重载）。
## 两种来路，语义不同：
##   - 回前台自愈（MemoryGC._refresh_current_view_after_trim，当前页）：补一次封面请求。
##     后台回收保留了当前曲封面（MemoryGC keep_path）时命中缓存即回图；万一整表被清，
##     CoverLoader 走异步重载也能补上。旧实现只置空 texture 而不补请求——回前台后
##     封面永远空着，直到下次进页面/换曲，是"后台回来封面没了"的直接原因。
##   - 后台 trim 非当前页（MemoryGC._trim_view_recursive）：只放引用不重载，
##     否则刚腾出的内存立刻被补回去（视图不可见，重载没有意义）。
func invalidate_cover_state() -> void:
	_kill_cover_flip()
	_cover_chart_id = ""
	_cover_first_load = true
	if UiStatMGR.current_state != WORK_STATE:
		%CoverImage.texture = null
		return
	_refresh_cover()
