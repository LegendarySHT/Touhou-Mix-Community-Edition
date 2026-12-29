extends ViewBase

class_name ScoreView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 难度预设显示名（下标即 difficulty id：0=Easy,1=Normal,2=Hard,3=Lunatic,4=Custom）
const DIFFICULTY_NAMES: Array[String] = ["Easy", "Normal", "Hard", "Lunatic", "Custom"]
const DIFFICULTY_CFG_KEY: String = "difficulty"
## 在线排名查询的排行榜条数上限
const RANK_FETCH_LIMIT: int = 100

# 待上传/重试的成绩数据
var _upload_midi: MidiData = null
var _upload_snapshot: Dictionary = {}
## 待上传/重试的 gzip 回放字节（空 = 无回放，例如旧行为或 W 退出）
var _upload_replay: PackedByteArray = PackedByteArray()
var _upload_tween: Tween = null
# 上传状态提示的语气（neutral / accent / success / error）
var _upload_tone: String = "neutral"
# 上传状态提示的模板与参数，语言切换时据此重算
var _upload_state_template: String = ""
var _upload_state_args: Array = []
# 与 _upload_state_args 一一对应：仅 UI 词条参数为 true，数据/错误码不翻译
var _upload_state_arg_translate: Array = []
# 是否已因上传成功弹出玩家等级面板（避免入场动画覆盖已弹出的面板）
var _level_panel_shown: bool = false
# 页面入场动画是否已播放完毕（上传成功后需等它播完再弹等级面板）
var _entry_animation_done: bool = false
# 手动上传模式：是否正等待玩家点击上传
var _manual_pending: bool = false
# 上传代次：每次 set_display 递增，用于丢弃上一次未完成上传的回调结果
var _upload_generation: int = 0
# 排名查询代次：每次新查询/清理递增，丢弃过期排行榜响应
var _rank_fetch_seq: int = 0
# 当前展示的排名键（0 表示隐藏）；用于判断是否需要重播入场动画
var _rank_last_key: int = 0
# 排名提示的入场动画
var _rank_tween: Tween = null
# 设计画布缩放基准（限制结算页最大 1.0 倍）
var _design_scale: float = 1.0

class ScoreData:
	## 由 ScoreCalculator 填充的最终数据（纯数据容器，不含计算逻辑）
	var accuracy: float = 1.0
	var performance_point: float = 0.0
	var max_combo: int = 0
	var total_notes: int = 0
	var score: int = 0
	var count: Dictionary = {
		"Perfect": 0,
		"Great": 0,
		"Good": 0,
		"Bad": 0,
		"Miss": 0
	}
	var early_count: int = 0
	var late_count: int = 0
	## Perfect 按 10ms 分档的命中数，仅用于底部构成条细分着色
	var perfect_timing_counts: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0])
	## 时间偏移统计（毫秒，正值 = Early，负值 = Late）
	var timing_mean_ms: float = 0.0
	var timing_stddev_ms: float = 0.0
	var timing_offset_count: int = 0
	var timing_histogram: PackedInt32Array = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

	## 评级 - 委托 ScoreCalculator（唯一计分真源）
	func get_rank() -> String:
		if ServiceHub.scoreCalc:
			return ServiceHub.scoreCalc.get_rank()
		# 回退：使用本地 accuracy 按阈值查找
		for threshold in ScoreCalculator.RANK_THRESHOLDS:
			if accuracy >= threshold[0]:
				return threshold[1]
		return "F"

	func get_formated_score() -> String:
		var str_num = str(score)
		var regex = RegEx.new()
		regex.compile("(\\d)(?=(\\d{3})+(?!\\d))")
		return regex.sub(str_num, "$1,", true)

	func get_accuracy() -> String:
		return "%0.2f%%" % (accuracy * 100)

	func get_pp() -> String:
		return "%0.2fpp" % performance_point

func _on_view_ready() -> void:
	UiStatMGR.state_changed.connect(_on_state_changed)
	_apply_design_scale()
	if not get_viewport().size_changed.is_connected(_apply_design_scale):
		get_viewport().size_changed.connect(_apply_design_scale)
	_play_exit()  # 实例化即复位为未入场态

	# 监听 PlayerInfoContent 统计刷新信号，成绩上传后自动同步玩家信息
	_connect_stats_refreshed()

	# 手动上传模式下点击提示触发上传
	%UploadState.mouse_filter = Control.MOUSE_FILTER_STOP
	%UploadState.gui_input.connect(_on_upload_state_gui_input)
	# 上传状态与排名提示接收 I18n 译文，关闭引擎自动翻译避免二次翻译
	%UploadState.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%RankInfo.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Name.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Level.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%LevelPp.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	# 难度名为数据英文名，原样显示不做翻译
	%Difficulty.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	# 场景默认文案作为初始模板，按当前语言刷新
	if _upload_state_template.is_empty():
		_upload_state_template = str(%UploadState.text)
		%UploadState.text = I18n.t(_upload_state_template)

	_apply_fonts()
	_update_difficulty()
	for node in [%Album, %Song, %MidiName, %MidiAuthor]:
		# 歌曲信息为业务数据，关闭自动翻译避免被词典误翻译
		node.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)


## 语言切换：刷新上传状态与排名提示中的格式化文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	if not _upload_state_template.is_empty():
		%UploadState.text = I18n.fmt(_upload_state_template, _translated_args(_upload_state_args, _upload_state_arg_translate))
	if %RankInfo.visible and _rank_last_key != 0:
		%RankInfo.text = _rank_text_for_key(_rank_last_key)
	if _pp_displayed >= 0.0:
		_set_pp_display(_pp_displayed)

## 按设计画布缩放结算页：高倍率下限制最大为 1.0 倍设计尺寸，避免内容超出屏幕
func _apply_design_scale() -> void:
	if not is_inside_tree():
		return
	_design_scale = ThemeMGR.apply_design_canvas(self, get_viewport_rect().size, 1.0)

## 统一套用 Shader Gradient 风格的系统无衬线字体与层级字号
func _apply_fonts() -> void:
	GlassStyle.apply_font(%ScoreText, "display", 72)
	GlassStyle.apply_font(%PpText, "medium", 38)
	GlassStyle.apply_font(%AccuracyText, "display", 250)
	GlassStyle.apply_font(%RankText, "display", 350)
	GlassStyle.apply_font(%Album, "medium", 22)
	GlassStyle.apply_font(%Song, "semibold", 34)
	GlassStyle.apply_font(%MidiName, "medium", 26)
	GlassStyle.apply_font(%MidiAuthor, "regular", 24)
	GlassStyle.apply_font(%Difficulty, "label", 18)
	GlassStyle.apply_font(%Name, "medium", 28)
	GlassStyle.apply_font(%Level, "semibold", 28)
	GlassStyle.apply_font(%LevelPp, "medium", 22)
	GlassStyle.apply_font(%UploadState, "medium", 21)
	GlassStyle.apply_font(%RankInfo, "medium", 18)
	GlassStyle.apply_font(%AutoMode, "label", 18)
	GlassStyle.apply_font(%AllPerfect, "label", 18)
	GlassStyle.apply_font(%FullCombo, "label", 18)

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var dim := GlassStyle.text_dim()
	_apply_scrim(light)
	# 面板：毛玻璃填充，替换原本的纯色底
	%ScorePanel.add_theme_stylebox_override("panel", GlassStyle.make_band_stylebox())
	GlassStyle.configure_glass(%BottomPanel, "panel")
	GlassStyle.configure_glass(%AvatarPanel, "bare")
	# 等级面板保留项目原有的斜切造型，用原生半透明玻璃条
	%LevelingProgressPanel.add_theme_stylebox_override("panel", GlassStyle.make_skew_strip())
	%LevelExpBar.add_theme_stylebox_override("background", GlassStyle.make_progress_track())
	%LevelExpBar.add_theme_stylebox_override("fill", GlassStyle.make_progress_fill())
	# 旗帜胶囊：半透明玻璃底 + 语义强调色描边
	_apply_flag_style(%AutoMode, "pink")
	_apply_flag_style(%AllPerfect, "violet")
	_apply_flag_style(%FullCombo, "cyan")
	_apply_upload_state_style()
	_apply_rank_info_style()
	GlassStyle.apply_difficulty_style(%Difficulty)

	# 成绩与大字层：浅色下用主题色压暗的深色，避免粗黑笔画显得生硬
	var display_color := GlassStyle.display_text_color()
	%ScoreText.add_theme_color_override("font_color", display_color)
	%ScoreText.add_theme_color_override("font_shadow_color",
		Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.5))
	%PpText.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
	%PpText.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0))
	%AccuracyText.add_theme_color_override("font_color", Color(0, 0, 0, 0))
	%AccuracyText.add_theme_color_override("font_outline_color",
		Color(0.086, 0.09, 0.114, 0.26) if light else Color(1, 1, 1, 0.30))
	_apply_accuracy_gradient(light)
	%RankText.add_theme_color_override("font_color", display_color)
	%RankText.add_theme_color_override("font_shadow_color",
		Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.45))

	# 玩家等级面板
	%Name.add_theme_color_override("font_color", primary)
	%Level.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
	%LevelPp.add_theme_color_override("font_color", secondary)

	# 歌曲信息滚动文字
	_call_scroll_color(%Album, GlassStyle.accent_text("violet"))
	_call_scroll_color(%Song, primary)
	_call_scroll_color(%MidiName, secondary)
	_call_scroll_color(%MidiAuthor, dim)
	%Difficulty.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))

func _call_scroll_color(label: Control, color: Color) -> void:
	if label.has_method("set_locked_color"):
		label.call("set_locked_color", color)

## 可读性遮罩：文字区域压暗（浅色下提亮），避免直接压在渐变场上
func _apply_scrim(light: bool) -> void:
	var gradient := Gradient.new()
	if light:
		gradient.colors = PackedColorArray([
			Color(0.93, 0.935, 0.95, 0.70),
			Color(0.93, 0.935, 0.95, 0.30),
			Color(0.93, 0.935, 0.95, 0.16),
			Color(0.93, 0.935, 0.95, 0.42),
		])
	else:
		gradient.colors = PackedColorArray([
			Color(0.031, 0.035, 0.051, 0.50),
			Color(0.031, 0.035, 0.051, 0.20),
			Color(0.031, 0.035, 0.051, 0.06),
			Color(0.031, 0.035, 0.051, 0.26),
		])
	gradient.offsets = PackedFloat32Array([0.0, 0.42, 0.68, 1.0])
	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.width = 8
	tex.height = 256
	tex.fill_from = Vector2(0.0, 0.0)
	tex.fill_to = Vector2(0.0, 1.0)
	%Scrim.texture = tex

## 准确率大字填充渐变：随明暗外观切换白/紫/青渐变
func _apply_accuracy_gradient(light: bool) -> void:
	var fill := %AccuracyText.get_child(0) as TextureRect
	var gradient := Gradient.new()
	if light:
		gradient.colors = PackedColorArray([
			GlassStyle.display_text_color(),
			GlassStyle.accent_fill("violet"),
			GlassStyle.accent_fill("cyan"),
		])
	else:
		gradient.colors = PackedColorArray([
			GlassStyle.text_primary(),
			GlassStyle.accent_text("violet"),
			GlassStyle.accent_text("cyan"),
		])
	gradient.offsets = PackedFloat32Array([0.0, 0.55, 1.0])
	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.fill_to = Vector2(1.0, 0.517)
	fill.texture = tex

## 旗帜样式盒
func _apply_flag_style(label: Label, accent_key: String) -> void:
	GlassStyle.apply_label_glass(label, accent_key, 4.0, 16.0, 5.0)

## 上传状态提示：纯文字显示，仅按语气调整文字颜色
func _apply_upload_state_style() -> void:
	%UploadState.add_theme_color_override("font_color", GlassStyle.status_text_color(_upload_tone))

## 更新上传状态文本与语气：neutral / accent / success / error
## text 为完整词条或带占位符模板；args 保留原始值供语言切换时重算，arg_translate 标记其中需翻译的 UI 词条
func _set_upload_state(text: String, tone: String = "neutral", args: Array = [], arg_translate: Array = []) -> void:
	_upload_tone = tone
	_upload_state_template = text
	_upload_state_args = args
	_upload_state_arg_translate = arg_translate
	%UploadState.text = I18n.fmt(text, _translated_args(args, arg_translate))
	_apply_upload_state_style()


## 仅按标记翻译 UI 词条参数，数据与错误码原样保留，避免误翻译
func _translated_args(args: Array, arg_translate: Array) -> Array:
	var out: Array = []
	for i in args.size():
		var a: Variant = args[i]
		var should_translate: bool = i < arg_translate.size() and bool(arg_translate[i])
		out.append(I18n.t(str(a)) if should_translate and a is String else a)
	return out

## 在线排名提示样式：纯文字强调色，随主题刷新
func _apply_rank_info_style() -> void:
	%RankInfo.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	%RankInfo.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))

## 是否处于在线模式（关闭线上模式时不显示在线排名）
func _is_online_mode_enabled() -> bool:
	return ServiceHub.net.connect_state != NetManager.ConnectState.OFFLINE_MODE

## 隐藏在线排名提示并终止其动画/丢弃在途查询
func _hide_rank_info() -> void:
	_kill_rank_tween()
	_rank_fetch_seq += 1
	_rank_last_key = 0
	%RankInfo.visible = false
	%RankInfo.modulate.a = 1.0
	%RankInfo.offset_transform_position = Vector2.ZERO

## 终止排名入场动画
func _kill_rank_tween() -> void:
	if _rank_tween:
		_rank_tween.kill()
		_rank_tween = null

## 查询并展示当前成绩的在线排名（只在上传成功后调用，失败静默保持隐藏）
func _fetch_score_rank(midi: MidiData, snapshot: Dictionary, gen: int) -> void:
	if midi == null or midi.file_hash.is_empty():
		return
	if not _is_online_mode_enabled():
		return
	if str(snapshot.get("rank", "")) == "W":
		_hide_rank_info()
		return
	_rank_fetch_seq += 1
	var seq := _rank_fetch_seq
	var result: Dictionary = await ServiceHub.score.get_leaderboard(
		midi.file_hash, RANK_FETCH_LIMIT, 0)
	if not is_inside_tree() or gen != _upload_generation or seq != _rank_fetch_seq:
		return
	if not result.get("ok", false):
		return
	var data = result.get("data")
	if not data is Dictionary:
		return
	var scores = data.get("scores", [])
	if not scores is Array or scores.is_empty():
		_hide_rank_info()
		return
	var rank_info := _resolve_rank_from_leaderboard(scores, snapshot)
	if not rank_info.get("valid", false):
		_hide_rank_info()
		return
	# 等待整页入场动画完成后再显示，避免提前弹出
	while not _entry_animation_done:
		await get_tree().process_frame
		if not is_inside_tree() or gen != _upload_generation or seq != _rank_fetch_seq:
			return
	var rank_key: int = int(rank_info.get("key", 0))
	var txt := String(rank_info.get("text", ""))
	if txt.is_empty():
		_hide_rank_info()
		return
	%RankInfo.text = txt
	if _rank_last_key == rank_key and %RankInfo.visible:
		return
	_rank_last_key = rank_key
	_animate_rank_info()

## 从排行榜缓存/响应条目中解析当前成绩名次
## 返回 {valid, key, text}；key 用于判断名次是否变化（0 表示超出榜单只显示下限）
func _resolve_rank_from_leaderboard(scores: Array, snapshot: Dictionary) -> Dictionary:
	var my_score := int(snapshot.get("total_score", 0))
	var my_pp := float(snapshot.get("pp", 0.0))
	var my_acc := float(snapshot.get("accuracy", 0.0))
	var username := ""
	if ServiceHub.auth.is_logged_in and ServiceHub.auth.current_user != null:
		username = str(ServiceHub.auth.current_user.get("username", ""))
	var device_id := ServiceHub.score.get_device_id()
	var valid_entries: Array[Dictionary] = []
	for i in scores.size():
		var entry = scores[i]
		if not entry is Dictionary:
			continue
		var s: Dictionary = entry
		valid_entries.append(s)
		# 优先按账号名匹配，其次按设备标识，最后按成绩数值兜底
		var matched := false
		if not username.is_empty() and str(s.get("username", "")) == username:
			matched = true
		elif not device_id.is_empty() and str(s.get("deviceId", "")) == device_id:
			matched = true
		elif int(s.get("totalScore", -1)) == my_score \
				and absf(float(s.get("pp", 0.0)) - my_pp) < 0.005 \
				and absf(float(s.get("accuracy", 0.0)) - my_acc) < 0.001:
			matched = true
		if matched:
			var rank := valid_entries.size()
			return {"valid": true, "key": rank, "text": _rank_text_for_key(rank)}
	var total_returned := valid_entries.size()
	if total_returned <= 0:
		return {"valid": false}
	# 未直接命中条目时按榜单顺序推算：仅当能给出明确名次（榜内插入位）或超出上限下限时显示
	var ahead := 0
	for s in valid_entries:
		var s_pp := float(s.get("pp", 0.0))
		var s_score := int(s.get("totalScore", 0))
		if s_pp > my_pp + 0.0001 \
				or (absf(s_pp - my_pp) <= 0.0001 and s_score > my_score):
			ahead += 1
	if ahead < total_returned:
		var rank := ahead + 1
		return {"valid": true, "key": rank, "text": _rank_text_for_key(rank)}
	if total_returned >= RANK_FETCH_LIMIT:
		return {"valid": true, "key": -1, "text": _rank_text_for_key(-1)}
	return {"valid": false}

## 按排名键生成排名提示文案（-1 表示超出榜单只显示下限）
func _rank_text_for_key(rank_key: int) -> String:
	if rank_key < 0:
		return I18n.fmt("歌曲排名 %d+", [RANK_FETCH_LIMIT])
	return I18n.fmt("歌曲排名 #%d", [rank_key])

## 排名提示入场：从右侧滑入淡入
func _animate_rank_info() -> void:
	_kill_rank_tween()
	%RankInfo.visible = true
	%RankInfo.modulate.a = 0.0
	%RankInfo.offset_transform_enabled = true
	%RankInfo.offset_transform_position = Vector2(80, 0)
	_rank_tween = create_tween()
	_rank_tween.set_parallel(true)
	_rank_tween.set_trans(Tween.TRANS_CUBIC)
	_rank_tween.set_ease(Tween.EASE_OUT)
	_rank_tween.tween_property(%RankInfo, "modulate:a", 1.0, 0.28)
	_rank_tween.tween_property(%RankInfo, "offset_transform_position", Vector2.ZERO, 0.28)

## 难度标签：读取当前游玩难度配置
func _update_difficulty() -> void:
	var difficulty_id := ServiceHub.config.get_int(DIFFICULTY_CFG_KEY, 1)
	if difficulty_id >= 0 and difficulty_id < DIFFICULTY_NAMES.size():
		%Difficulty.text = DIFFICULTY_NAMES[difficulty_id]

func _on_view_exit() -> void:
	_disconnect_stats_refreshed()

## 连接 PlayerInfoContent 的 stats_refreshed 信号
func _connect_stats_refreshed() -> void:
	var pic := _get_player_info_content()
	if pic and not pic.stats_refreshed.is_connected(_on_stats_refreshed):
		pic.stats_refreshed.connect(_on_stats_refreshed)

## 断开 PlayerInfoContent 的 stats_refreshed 信号
func _disconnect_stats_refreshed() -> void:
	var pic := _get_player_info_content()
	if pic and pic.stats_refreshed.is_connected(_on_stats_refreshed):
		pic.stats_refreshed.disconnect(_on_stats_refreshed)

## 获取 PlayerInfoContent 节点（可能在不同路径下）
func _get_player_info_content() -> PlayerInfoContent:
	return GlobalNodes.player_info_tabs as PlayerInfoContent

## 统计刷新回调：重新同步玩家信息（头像、名称、等级、进度条）
func _on_stats_refreshed() -> void:
	_update_player_info()

func _on_state_changed(old_state: UIStateManager.UIState, new_state: UIStateManager.UIState) -> void:
	# 退出 SCORE_VIEW 时停止循环动画，节省 CPU
	if old_state == UIStateManager.UIState.SCORE_VIEW and new_state != UIStateManager.UIState.SCORE_VIEW:
		_cleanup()

## 释放视图内部资源（循环动画 Tween），保留节点壳
func _cleanup() -> void:
	# 离开结算页即作废在途上传回调，并丢弃待重试的成绩/回放缓存
	_upload_generation += 1
	_upload_midi = null
	_upload_snapshot = {}
	_upload_replay = PackedByteArray()
	_manual_pending = false
	_kill_loop_ani()
	_kill_pp_tween()
	%StatsPanel.stop_reveal()
	if _upload_tween:
		_upload_tween.kill()
		_upload_tween = null
	_kill_rank_tween()
	_rank_fetch_seq += 1

func set_display(result: ScoreData, midi: MidiData = null, is_auto: bool = false):
	# 判定数据（判定构成 / 连击 / 偏移统计与直方图统一交给统计面板绘制）
	%StatsPanel.set_result(
		PackedInt32Array([
			result.count.Perfect, result.count.Great, result.count.Good,
			result.count.Bad, result.count.Miss,
		]),
		result.perfect_timing_counts,
		result.early_count, result.late_count,
		result.max_combo, result.total_notes,
		result.timing_mean_ms, result.timing_stddev_ms,
		result.timing_offset_count, result.timing_histogram)

	var rank_text := result.get_rank()
	%RankText.text = rank_text
	GlassStyle.apply_font(%RankText, "display", 350 if rank_text.length() <= 2 else 270)
	%AccuracyText.text = result.get_accuracy()
	_set_score_text(result.get_formated_score())
	%PpText.text = result.get_pp()

	# 立绘：按评级切换人物表情
	_update_chara_art(rank_text)

	# 歌曲信息（专辑/歌名/Midi名/Midi作者/难度）
	_update_song_info(midi)
	_update_difficulty()

	# 旗帜（AUTO / AP / FC）
	_update_flags(result, is_auto)

	# 确保统计刷新信号已连接（_ready 时可能 PlayerInfoContent 尚未就绪）
	_connect_stats_refreshed()
	# 同步玩家信息（头像、名称、等级、进度条）
	_update_player_info()

	# 自动模式不尝试上传成绩，隐藏上传状态提示
	%UploadState.visible = not is_auto
	# 新的一局重置排名提示
	_hide_rank_info()
	# 新的一局，重置玩家等级面板弹出标志与入场动画状态
	_level_panel_shown = false
	_entry_animation_done = false
	# 新一局：递增上传代次，使上一次未完成上传的回调结果失效
	_upload_generation += 1

## 分数位数偏长时降一档字号，避免撑出成绩横带
func _set_score_text(text: String) -> void:
	%ScoreText.text = text
	var fs := 72
	if text.length() > 13:
		fs = 40
	elif text.length() > 11:
		fs = 48
	elif text.length() > 9:
		fs = 58
	GlassStyle.apply_font(%ScoreText, "display", fs)

## 按评级合成并切换人物立绘（人物未就绪或合成失败时静默跳过，保留原立绘）
func _update_chara_art(rank_str: String) -> void:
	if ServiceHub.chara.charas_index.is_empty():
		return
	var tex := ServiceHub.chara.get_current_portrait_by_rank(rank_str)
	if tex:
		%Chara.texture = tex

## 填充歌曲信息（来自本次游玩的 MidiData，与 PlayView 信息面板保持一致）
func _update_song_info(midi: MidiData) -> void:
	if midi == null:
		return
	%SongCover.texture = ServiceHub.fs.get_cover_by_midiData(midi)
	%Album.set_scroll_text(midi.album_name if not midi.album_name.is_empty() else midi.artist_name)
	%Song.set_scroll_text(midi.song_name)
	%MidiName.set_scroll_text(midi.name)
	%MidiAuthor.set_scroll_text(midi.artist_name)

## 根据 AP / FC / AUTO 设置旗帜节点可见性
func _update_flags(result: ScoreData, is_auto: bool) -> void:
	%AutoMode.visible = is_auto
	# AP：所有音符均为 Perfect（其余判定计数为零）
	var is_all_perfect : bool = result.count.Great == 0 and result.count.Good == 0 \
		and result.count.Bad == 0 and result.count.Miss == 0
	%AllPerfect.visible = is_all_perfect
	# FC：无 Miss（连击无断）
	%FullCombo.visible = result.count.Miss == 0

## 从 PlayerInfoContent 同步玩家信息（头像、名称、等级、进度条）
## 在 set_display 后调用，确保结算界面显示最新玩家状态
## 也在 stats_refreshed 信号回调中调用，成绩上传后自动刷新（此时 pp 变化触发上涨动画）
func _update_player_info() -> void:
	_pic = _get_player_info_content()
	# 头像
	%Avatar.texture = _pic.mini_avatar_rect.texture
	# 名称
	var player_data: Dictionary = _pic.get_player_data()
	%Name.text = player_data.display_name if not player_data.display_name.is_empty() else player_data.name
	# PP 上涨动画：进度条/等级/PP 标签随数值变化实时更新
	_animate_pp_to(player_data.pp)

func _on_like_btn_pressed():
	pass

func _on_dislike_btn_pressed():
	pass

func _on_love_btn_pressed():
	pass

############################# 动画 ###############################
@onready var ani: AnimationManager = AniMGR
var _loop_ani_chara: Tween = null
var _loop_ani_rank: Tween = null

# PP 上涨动画状态
var _pic: PlayerInfoContent = null
var _pp_displayed: float = -1.0  # 当前已显示的 pp（-1 表示尚未初始化）
var _pp_tween: Tween = null

## 是否已登录（未登录或在线模式关闭时不播放 LevelingProgress 出现动画，也不做上涨动画）
func _is_logged_in() -> bool:
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return false
	# 在线模式关闭时视为未登录（临时关闭后不展示玩家等级面板）
	if ServiceHub.net == null or ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE:
		return false
	return true

func _kill_loop_ani():
	if _loop_ani_chara:
		_loop_ani_chara.kill()
		_loop_ani_chara = null
	if _loop_ani_rank:
		_loop_ani_rank.kill()
		_loop_ani_rank = null

## 终止 PP 上涨动画
func _kill_pp_tween() -> void:
	if _pp_tween:
		_pp_tween.kill()
		_pp_tween = null

## PP 数值上涨动画：把当前显示的 pp 缓动到目标值，期间实时更新等级/进度条/PP 标签
func _animate_pp_to(target_pp: float) -> void:
	# 终止之前未完成的动画（含延迟期），避免并发调用/打断导致重播
	if _pp_tween:
		_pp_tween.kill()
		_pp_tween = null
	var from_pp := _pp_displayed if _pp_displayed >= 0.0 else target_pp
	if absf(from_pp - target_pp) < 0.001:
		_set_pp_display(target_pp)
		return
	# 延迟并入 tween，立即赋值，重入时可取消掉未完成的延迟并从中断处续播
	_pp_tween = create_tween()
	_pp_tween.set_trans(Tween.TRANS_CUBIC)
	_pp_tween.set_ease(Tween.EASE_OUT)
	_pp_tween.tween_interval(1.0)
	_pp_tween.tween_method(_set_pp_display, from_pp, target_pp, 1.5)

## 按指定 pp 同步刷新等级/进度条/PP 标签（供上涨动画逐帧调用，也可直接设置）
func _set_pp_display(current_pp: float) -> void:
	_pp_displayed = current_pp
	var lvl := 0
	var lvl_progress := 0.0
	if _pic:
		lvl = _pic.calc_level(current_pp)
		lvl_progress = _pic.calc_level_progress(current_pp, lvl) * 100.0
	%Level.text = I18n.fmt("Lv%d", [lvl])
	%LevelExpBar.value = lvl_progress
	%LevelPp.text = I18n.fmt("%.2f pp", [current_pp])

func _play_loop_ani():
	_kill_loop_ani()
	_loop_ani_chara = AniMGR.create_managed_tween(self, "score_loop_chara")
	_loop_ani_rank = AniMGR.create_managed_tween(self, "score_loop_rank")

	_loop_ani_chara.set_loops()
	_loop_ani_rank.set_loops()

	_loop_ani_rank.tween_property(%RankText, "offset_transform_scale", Vector2.ONE*0.99, 1)
	_loop_ani_rank.tween_property(%RankText, "offset_transform_scale", Vector2.ONE*1.01, 1)

	_loop_ani_chara.tween_property(%Chara, "position:y", %Chara.position.y + 10, 1.5)
	_loop_ani_chara.tween_property(%Chara, "position:y", %Chara.position.y - 10, 1.5)

## 整页向中心收缩淡出。
## 设计画布支点固定在左上角，缩放时同步补上位移，使视觉中心保持在屏幕中心
func _play_exit() -> Tween:
	_kill_loop_ani()
	offset_transform_enabled = true
	var end_scale := Vector2.ONE * 0.8 * _design_scale
	var end_pos := get_viewport_rect().size * 0.1
	var tween := ani.create_managed_tween(self, "sv_exit")
	tween.set_ease(AnimationManager.EASING_STANDARD)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.set_parallel(true)
	tween.tween_property(self, "modulate:a", 0.0, 0.2)
	tween.tween_property(self, "offset_transform_scale", end_scale, 0.2)
	tween.tween_property(self, "offset_transform_position", end_pos, 0.2)
	tween.finished.connect(func() -> void:
		if is_instance_valid(self):
			visible = false
			ServiceHub.textScroll.suspend_page(self)
	)
	return tween

## 分阶段入场。三段 await 无法用单个 Tween 表达，故返回 null（自管时序）。
func _play_enter() -> Tween:
	if not _entry_animation_done:
		_play_enter_stages()
	return null

func _play_enter_stages() -> void:
	if _entry_animation_done:
		return

	_entry_animation_done = false
	# 复位整页状态（上次退出可能已缩放淡出隐藏）
	visible = true
	modulate.a = 1.0
	offset_transform_position = Vector2.ZERO
	offset_transform_scale = Vector2.ONE * _design_scale
	# LevelingProgress 不在进入结算时弹出（上传成功后由 _show_level_panel_on_upload_success 触发）
	if not _level_panel_shown:
		%LevelingProgressPanel.visible = false
		%LevelingProgressPanel.offset_transform_position = Vector2(-%LevelingProgressPanel.size.x, 0)

	# 前置隐藏并放置到各自起始偏移，避免轮到它们之前已在目标位置显示
	_place_staged_node(%Background, Vector2.ZERO, Vector2.ONE * 0.8)
	_place_staged_node(%ScorePanel, Vector2(-100, 0), Vector2.ONE)
	_place_staged_node(%BottomPanel, Vector2(0, 150), Vector2.ONE)
	_place_staged_node(%RankText, Vector2(0, 150), Vector2.ONE)
	_place_staged_node(%AccuracyText, Vector2(0, 100), Vector2.ONE)
	_place_staged_node(%Chara, Vector2(0, 150), Vector2.ONE)

	# 第 1 阶段：背景从 0.8 原地缩放淡入（外围按钮入场沿用原有逻辑）
	ani.animate_fade_scale_in(%Background, Vector2.ONE * 0.8, 0.35, "sv_bg")
	await get_tree().create_timer(0.35).timeout

	# 第 2 阶段：Score 左滑、Bottom 上滑淡入；面板落位后判定卡片数字与比例条再生长一轮
	ani.animate_fade_slide_in(%ScorePanel, Vector2(-100, 0), 0.4, "sv_score")
	ani.animate_fade_slide_in(%BottomPanel, Vector2(0, 150), 0.4, "sv_bottom")
	%StatsPanel.play_reveal()
	await get_tree().create_timer(0.4).timeout

	# 第 3 阶段：Rank / Accuracy / Chara 上滑淡入（Accuracy 时长略短）
	ani.animate_fade_slide_in(%RankText, Vector2(0, 150), 0.55, "sv_rank")
	ani.animate_fade_slide_in(%Chara, Vector2(0, 150), 0.4, "sv_chara")
	ani.animate_fade_slide_in(%AccuracyText, Vector2(0, 100), 0.3, "sv_acc")
	await get_tree().create_timer(0.4).timeout

	_entry_animation_done = true
	_play_loop_ani()

## 前置放置动画起始状态（隐藏 + 缩放 + 偏移），供分阶段入场前各组件归位
func _place_staged_node(node: Control, from_offset: Vector2, from_scale: Vector2) -> void:
	node.offset_transform_enabled = true
	node.offset_transform_position = from_offset
	node.offset_transform_scale = from_scale
	node.modulate.a = 0.0

## 由 PlayView 在进入结算界面后调用，异步上传成绩并展示结果/重试按钮
func request_upload(midi: MidiData, snapshot: Dictionary,
		replay_blob: PackedByteArray = PackedByteArray()) -> void:
	_upload_midi = midi
	_upload_snapshot = snapshot
	_upload_replay = replay_blob
	_manual_pending = false
	if _is_auto_upload_enabled():
		_do_upload_score()
	else:
		# 手动上传模式：仅在线时提示点击上传，点击后才触发上传
		if ServiceHub.net != null and ServiceHub.net.connect_state != NetManager.ConnectState.OFFLINE_MODE:
			_manual_pending = true
			_show_upload_slide()
			_set_upload_state("点击此处上传成绩", "accent")
			%RetryBtn.visible = false
		else:
			%UploadState.visible = false
			_hide_rank_info()

## 是否自动上传成绩（读配置，默认开启）
func _is_auto_upload_enabled() -> bool:
	if ServiceHub.config == null:
		return true
	return ServiceHub.config.get_int("auto_upload_score", 1) == 1

## 点击上传提示（手动上传模式）
func _on_upload_state_gui_input(event: InputEvent) -> void:
	if not _manual_pending:
		return
	var pressed := false
	if event is InputEventMouseButton:
		pressed = event.pressed and event.button_index == MOUSE_BUTTON_LEFT
	elif event is InputEventScreenTouch:
		pressed = event.pressed
	if pressed:
		_manual_pending = false
		_do_upload_score()

## 展示上传状态并从右侧 100px 滑入淡入
func _show_upload_slide() -> void:
	%UploadState.visible = true
	if _upload_tween:
		_upload_tween.kill()
		_upload_tween = null
	_upload_tween = ani.animate_fade_slide_in(%UploadState, Vector2(100, 0), 0.3, "sv_upload_state")

## 服务端没有该 MIDI 时属于正常的在线不收录场景，不向玩家展示失败状态。
func _hide_upload_state() -> void:
	_manual_pending = false
	_upload_tone = "neutral"
	%RetryBtn.visible = false
	%UploadState.visible = false
	_hide_rank_info()
	if _upload_tween:
		_upload_tween.kill()
		_upload_tween = null

## 执行成绩上传并更新上传状态提示（支持重试复用）
func _do_upload_score() -> void:
	_manual_pending = false
	var midi := _upload_midi
	if midi == null or midi.file_hash.is_empty():
		# 无有效成绩，不展示上传状态
		%UploadState.visible = false
		_hide_rank_info()
		return
	# 本地成绩记录（无论上传成败都保留）
	if ServiceHub.score:
		ServiceHub.score.save_local_score(midi, _upload_snapshot)
	# 仅在线模式关闭时才不展示/不尝试上传
	# （连接失败也尝试上传，从而展示失败提示与重试按钮）
	if ServiceHub.net == null or ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE:
		%UploadState.visible = false
		_hide_rank_info()
		return
	if ServiceHub.score == null:
		_show_upload_slide()
		_set_upload_state("成绩上传失败", "error")
		%RetryBtn.visible = true
		_hide_rank_info()
		return
	_show_upload_slide()
	if _upload_replay.is_empty():
		_set_upload_state("正在上传成绩...", "accent")
	else:
		_set_upload_state("正在上传成绩与回放...", "accent")
	%RetryBtn.visible = false
	var gen := _upload_generation
	var result = await ServiceHub.score.upload_score(midi, _upload_snapshot, _upload_replay)
	# 期间离开本页或已进入新一局，丢弃本次结果
	if not is_inside_tree() or gen != _upload_generation:
		return
	var outcome := classify_upload_result(result)
	if outcome == "success":
		_set_upload_state("成绩上传成功", "success")
		%RetryBtn.visible = false
		# 上传成功后再查询并展示当前在线排名
		_fetch_score_rank(midi, _upload_snapshot, gen)
		# 上传成功后再弹出玩家等级面板
		_show_level_panel_on_upload_success()
	elif outcome == "replay_failed":
		# 成绩已入库：排名/等级面板与成功一致，仅单独提示回放失败并保留重试
		_fetch_score_rank(midi, _upload_snapshot, gen)
		_show_level_panel_on_upload_success()
		var replay_code := str(result.get("error", ""))
		var replay_err := replay_failure_text(replay_code)
		# 已知错误码与空错误码回退词条需翻译；未知错误码原文本不翻译
		var replay_translate := replay_err != replay_code
		_set_upload_state("成绩已上传，回放上传失败：%s", "error", [replay_err], [replay_translate])
		%RetryBtn.visible = true
	elif outcome == "skipped":
		GLogger.info("Score upload skipped: %s (midi=%s)" % [
			str(result.get("error", "")), midi.file_hash], "ScoreView")
		_hide_rank_info()
		if str(result.get("error", "")) == "draft_chart":
			# 草稿谱面的成绩按设计不上传：这是正常行为，不是失败，不给重试按钮
			_set_upload_state("草稿谱面的成绩不上传，正式发布后才会记录", "neutral")
			%RetryBtn.visible = false
		else:
			# 谱面不在服务端收录范围，属于正常不收录，但仍给出提示避免手动上传时无声反馈
			_set_upload_state("成绩上传失败：服务端未收录该谱面", "neutral")
			%RetryBtn.visible = false
	else:
		_hide_rank_info()
		var err := str(result.get("error", ""))
		if err == "not_logged_in":
			_set_upload_state("登录已断开，请重新登录后再上传成绩", "error")
		elif err == "token_refresh_failed":
			_set_upload_state("登录已过期，请重新登录后再上传成绩", "error")
		else:
			# 上传异常为 UI 词条需翻译，其余错误码/原始错误文本不翻译
			var error_arg := err if not err.is_empty() else "上传异常"
			_set_upload_state("成绩上传失败：%s", "error", [error_arg], [err.is_empty()])
		%RetryBtn.visible = true

## 回放上传失败错误码转可读中文提示；未知错误码保留原文本
static func replay_failure_text(code: String) -> String:
	if code.is_empty():
		return "上传异常"
	match code:
		"replay_too_large":
			return "回放文件过大"
		"replay_invalid":
			return "回放数据无效"
		"replay_claim_mismatch":
			return "回放与成绩不匹配"
		"replay_already_uploaded":
			return "该成绩已上传过其他回放"
		"replay_not_found", "score_not_found":
			return "成绩记录已失效"
		"empty_replay_body":
			return "回放数据无效"
		_:
			return code

## 把 upload_score 的返回字典归类为结算页可处理的结果。
## upload_score 会等待回放上传结束：两步成功返回 success，成绩已入库但回放失败返回
## replay_failed，仍按「成绩已入库」处理并保留重试按钮。
static func classify_upload_result(result: Dictionary) -> String:
	if result.get("ok", false):
		return "success"
	if result.get("skipped", false):
		return "skipped"
	if str(result.get("stage", "")) == "replay" \
			and bool(result.get("score_uploaded", false)):
		return "replay_failed"
	return "failed"

func _on_score_sync_retry_btn_pressed() -> void:
	_show_upload_slide()
	_do_upload_score()

## 成绩上传成功后弹出玩家等级面板，并同步最新玩家信息
func _show_level_panel_on_upload_success() -> void:
	if not _is_logged_in():
		return
	if _level_panel_shown:
		# 回放重试成功会再次走成绩成功分支，等级面板已弹出时避免重复入场动画
		_update_player_info()
		return
	_level_panel_shown = true
	# 等其它页面入场动画播放完毕再弹出，避免看起来像一进来面板就在
	if not _entry_animation_done:
		while not _entry_animation_done:
			await get_tree().process_frame
			if not is_inside_tree():
				return
	%LevelingProgressPanel.visible = true
	ani.animate_fade_slide_in(%LevelingProgressPanel, Vector2(-100, 0), 0.3, "sv_info")
	_update_player_info()
