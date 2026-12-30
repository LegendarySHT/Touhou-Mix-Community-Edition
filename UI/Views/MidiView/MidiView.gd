extends ViewBase

class_name MidiView

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
## 右侧选项页签高度（展开/收起收藏夹面板动画使用）
const OPT_TAB_HEIGHT := 88.0
## 倾斜布局切变系数（tan 15°）
const SKEW_LAYOUT_TAN: float = 0.2679491924311227

# 下面的三个主要按钮
@onready var track_view_btn: Button =%TrackViewBtn
@onready var play_btn: Button = %PlayBtn
@onready var favor_list_btn: Button = %FavorListBtn

# 被MidiListItem引用
@onready var indicators: VBoxContainer = %MidiListIndicator
@onready var description: RichTextLabel = %MidiDescription
# 数据
@onready var data_duration: Label = %Duration
@onready var data_note_total: Label = %NoteTotal
@onready var data_npm: Label = %NotePerMinute
@onready var data_track_ctn: Label = %TrackCtn
@onready var data_midi_hash: Label = %MidiHash
@onready var data_vocal_state: Label = %VocalState

# MidiListItem 脚本引用（用于访问其 static var _info_cache）
const _MidiListItem = preload("res://UI/Views/MidiView/MidiListItem.gd")

# 收藏夹面板状态
var _favor_panel_visible: bool = false
var _prev_tab_idx: int = 0
var _is_animating: bool = false
# 退回 SongView 时标记，等退出动画完毕后由 restore_panel_state() 执行清理
# 避免动画播放过程中列表已被清空
var _pending_cleanup: bool = false

# midi信息框左边的三个按钮
@onready var left_btns: Array[Button] = [%PreviBtn, %FoldBtn, %NextBtn]

# DetailData 内两块面板按设计尺寸绝对摆放（ForePanel 0~900，BackPanel 错位后 20~920），
# 内容总宽 920，可用宽度窄于此值时整体按比例缩小
const _DETAIL_DESIGN_WIDTH := 920.0
## 左侧中部数据面板/主按钮的设计高度
const _DETAIL_FORE_HEIGHT := 150.0
const _DETAIL_BACK_SHIFT_Y := 54.0
const _MAIN_SIDE_HEIGHT := 150.0
const _MAIN_PLAY_HEIGHT := 200.0


var showing_info: bool = false

## 简介下方按钮组「服务端存在性探测」的代次计数（见 _refresh_redirect_buttons）。
## 每次刷新自增；异步探测返回时代次不匹配即丢弃结果，避免迟到的旧结果覆盖新状态。
var _redirect_gen: int = 0

## 草稿上传进行中（防重复点击：HTTPRequest 无进度信号，只能靠按钮禁用 + 这个标志）
var _draft_uploading: bool = false

func _on_view_ready() -> void:
	# 简介与详情数值为业务数据，关闭自动翻译原样显示；固定标签显式本地化并随语言切换刷新
	for node in [%MidiDescription, %Duration, %NoteTotal, %NotePerMinute, %TrackCtn, %MidiHash, %VocalState]:
		(node as Control).auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	I18n.set_text(%Duration.get_node("Label") as Label, "时长")
	I18n.set_text(%NoteTotal.get_node("Label") as Label, "总音符数")
	I18n.set_text(%NotePerMinute.get_node("Label") as Label, "每分钟音符数")
	# 供跨场景读取的谱面列表
	GlobalNodes.midi_list = %MidiList
	# 连接事件
	EvtBus.song_selected.connect(_on_song_selected)
	EvtBus.midi_selected.connect(_on_midi_selected)
	EvtBus.chart_metadata_updated.connect(_on_chart_metadata_updated)
	# 简介里的 http/https 链接点击：统一交给简介解析模块校验并打开
	%MidiDescription.meta_clicked.connect(_on_description_meta_clicked)
	# 「显示上传按钮」在简介展开期间变更时即时刷新按钮组
	EvtBus.config_changed.connect(_on_config_changed)
	# 联网状态翻转时重探：离线期间两条按钮都是隐藏的（判据未知不猜），
	# 恢复在线后不重探的话要手动切一次歌才出现
	EvtBus.online_status_changed.connect(_on_online_status_changed)
	# 登录态翻转：需求要求未登录时**不显示**「上传为草稿」，
	# 不订阅的话登录/登出后要切一次歌按钮才刷新
	EvtBus.auth_changed.connect(_on_auth_changed)
	# 草稿变化（上传/删除/发布）：发布后该 hash 已在服务端存在，
	# 按钮应从「上传为草稿」切回「在网页查看」，故重探一次
	EvtBus.chart_drafts_changed.connect(_on_chart_drafts_changed)
	# 监听 UI 状态变化，进入 MIDI_VIEW 时若 FavorPanel 可见则刷新
	UiStatMGR.state_changed.connect(_on_state_changed)

	_setup_focus_tabs()
	_apply_fonts()
	%DetailData.resized.connect(_update_detail_scale)
	get_viewport().size_changed.connect(_on_viewport_size_changed)
	_update_detail_scale.call_deferred()

func _on_viewport_size_changed() -> void:
	if not is_inside_tree():
		return
	_apply_fonts()
	_apply_layout()
	if %OptionPanel.has_method("refresh_layout"):
		%OptionPanel.call("refresh_layout")
	if %CommentPanel.has_method("refresh_layout"):
		%CommentPanel.call("refresh_layout")

## 按 DetailData 的可用宽度整体缩放其内容
func _update_detail_scale() -> void:
	var dd: Control = %DetailData
	var sz: Vector2 = dd.size
	# 尚未完成首次布局时没有可用宽度，等下次尺寸事件再算
	if sz.x <= 0.0:
		return
	var sc := sz.x / _DETAIL_DESIGN_WIDTH
	# 以左上角为基准缩放：绝对/相对 pivot 都要清零，否则默认的相对 pivot 0.5 会按中心缩放
	dd.offset_transform_enabled = true
	# 参与全局变换，让鼠标点击命中跟着缩放后的画面走（visual_only 只挪渲染，命中会错位）
	dd.offset_transform_visual_only = false
	dd.offset_transform_pivot = Vector2.ZERO
	dd.offset_transform_pivot_ratio = Vector2.ZERO
	dd.offset_transform_scale = Vector2(sc, sc)
	# 内容按同一比例缩放后，布局占位与向下偏移同步换算
	var total_h := (_DETAIL_BACK_SHIFT_Y + _DETAIL_FORE_HEIGHT + 30.0) * sc
	if not is_equal_approx(dd.custom_minimum_size.y, total_h):
		dd.custom_minimum_size.y = total_h
	dd.offset_transform_position = Vector2(0.0, 30.0 * sc)

## 右侧面板的三个页签按 Tab 切换，页内控件交给方向键
func _setup_focus_tabs() -> void:
	var bar := FocusTabBar.new()
	bar.root = %OptTabBtns
	bar.page_root = self
	bar.buttons_fn = func() -> Array:
		return %OptTabBtns.get_children().filter(func(b): return b is Button and b.is_visible_in_tree())
	bar.current_fn = func() -> int:
		var list := bar.buttons()
		for i in list.size():
			if (list[i] as Button).button_pressed:
				return i
		return 0
	bar.select_fn = func(i: int) -> void:
		var list := bar.buttons()
		if i >= 0 and i < list.size():
			(list[i] as Button).button_pressed = true
	FocusMGR.register_tab_bar(bar)

## 应用主题色（由 ThemeManager 广播调用 + ViewBase._ready 首次自调）
func apply_theme() -> void:
	_apply_fonts()
	_style_individual_nodes()
	_apply_layout()


## 当前界面布局缩放基准
func _get_layout_k() -> float:
	return ThemeMGR.get_design_scale(get_viewport_rect().size)

## 调整左右两栏各占屏幕一半，并同步内部组件的高度/比例
func _apply_layout() -> void:
	var vp := get_viewport_rect().size
	var k := _get_layout_k()
	# 根容器边距与栏间距随基准高度缩放
	offset_left = 50.0 * k
	offset_right = -100.0 * k
	offset_top = 50.0 * k
	offset_bottom = -50.0 * k
	add_theme_constant_override("separation", roundi(100.0 * k))
	var skew_w := vp.x - vp.y * SKEW_LAYOUT_TAN
	var side_w := maxf((skew_w - 250.0 * k) * 0.5, 1.0)
	var left_area := $LeftArea as Control
	left_area.custom_minimum_size.x = side_w
	left_area.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if left_area is VBoxContainer:
		(left_area as VBoxContainer).add_theme_constant_override("separation", roundi(18.0 * k))
	var option_panel := %OptionPanel as Control
	option_panel.custom_minimum_size.x = side_w
	option_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# 左右翻页/信息/删除按钮列宽与滚动区左右留白
	var col_w := 64.0 * k
	for node_name in ["Left", "Right"]:
		var col := %InfoWindow.get_node(node_name) as Control
		col.custom_minimum_size.x = col_w
		if node_name == "Left":
			col.offset_right = col_w
		else:
			col.offset_left = -col_w
	for btn in left_btns + [%InfoBtn, %DeleteBtn]:
		(btn as Button).custom_minimum_size.y = 56.0 * k
		(btn as Button).add_theme_constant_override("icon_max_width", roundi(40.0 * k))
	var desc := %MidiDescription as Control
	desc.custom_minimum_size = Vector2.ZERO
	desc.offset_left = col_w
	desc.offset_right = -col_w
	var midi_list_control := %MidiList as Control
	midi_list_control.offset_left = col_w
	midi_list_control.offset_right = -col_w
	# InfoWindow 基准高度与当前宽度下的展开项高度一致（展开简介时改为纵向填满）
	var list_inner_w := maxf(side_w - col_w * 2.0, 1.0)
	var info_fixed := %InfoWindow as Control
	info_fixed.size_flags_vertical = Control.SIZE_EXPAND_FILL if showing_info else Control.SIZE_FILL
	info_fixed.custom_minimum_size.y = _MidiListItem.expanded_height_for_width(list_inner_w)
	# 数据面板承接剩余纵向空间并居中摆放
	(%DetailData as Control).size_flags_vertical = Control.SIZE_EXPAND | Control.SIZE_SHRINK_CENTER
	# 选项页签与内容区起点保持一致
	var tab_h := _opt_tab_height()
	(%OptTabBtns as Control).custom_minimum_size.y = tab_h
	(%OptTabs as Control).offset_top = tab_h if %OptTabBtns.visible else 0.0
	# 底部三个按钮高度与两侧按钮微调偏移
	track_view_btn.custom_minimum_size.y = _MAIN_SIDE_HEIGHT * k
	play_btn.custom_minimum_size.y = _MAIN_PLAY_HEIGHT * k
	favor_list_btn.custom_minimum_size.y = _MAIN_SIDE_HEIGHT * k
	track_view_btn.offset_transform_position = Vector2(5.0 * k, 0.0)
	favor_list_btn.offset_transform_position = Vector2(-5.0 * k, 0.0)
	# 重定向按钮
	var redirect := %RedirectButtons as Control
	redirect.custom_minimum_size = Vector2(0.0, 64.0 * k)
	for b in [%CheckinWebBtn, %UploadSongBtn]:
		(b as Button).custom_minimum_size = Vector2(160.0 * k, 48.0 * k)
	# 左侧数据面板尺寸与内部比例
	_apply_detail_geometry()
	# 面板内数值与说明文字按实际字高上下排布，避免说明文字压在数字上
	for value_node in [%Duration, %NoteTotal, %NotePerMinute]:
		var value := value_node as Label
		var cap := value.get_node("Label") as Label
		var vh := value.get_theme_font("font").get_height(value.get_theme_font_size("font_size"))
		var ch := cap.get_theme_font("font").get_height(cap.get_theme_font_size("font_size"))
		var gap := 4.0 * k
		cap.anchor_top = 1.0
		cap.anchor_bottom = 1.0
		cap.offset_top = -(vh + gap + ch)
		cap.offset_bottom = -(vh + gap)
		cap.custom_minimum_size = Vector2(0.0, ch)
	_update_detail_scale()
	if %OptionPanel.has_method("refresh_layout"):
		%OptionPanel.call("refresh_layout")
	(%MidiList as MidiList).call_deferred("refresh_responsive_layout")

## 收藏夹面板滑入/滑出偏移与页签高度（跟随布局比例）
func _opt_tab_height() -> float:
	return OPT_TAB_HEIGHT * _get_layout_k()

func _favor_panel_slide_offset() -> float:
	return 800.0 * _get_layout_k()


## 更新 DetailData 内两块面板的基准尺寸（未计入整体 width 缩放）
func _apply_detail_geometry() -> void:
	var fore_h := _DETAIL_FORE_HEIGHT
	var back_shift := _DETAIL_BACK_SHIFT_Y
	var fore := %ForePanel as Control
	fore.custom_minimum_size = Vector2(900.0, fore_h)
	fore.offset_right = 900.0
	fore.offset_bottom = fore_h
	var back := %BackPanel as Control
	back.custom_minimum_size = Vector2(900.0, fore_h)
	back.offset_left = 16.0
	back.offset_top = back_shift
	back.offset_right = 900.0 + 16.0
	back.offset_bottom = back_shift + fore_h
	# DetailData 的实际占位高度由 _update_detail_scale 按当前缩放比例写入

## 统一套用 Shader Gradient 字体层级
func _apply_fonts() -> void:
	GlassStyle.apply_font(%Duration, "semibold", 36)
	GlassStyle.apply_font(%NoteTotal, "semibold", 36)
	GlassStyle.apply_font(%NotePerMinute, "semibold", 36)
	GlassStyle.apply_font(%Duration.get_node("Label") as Label, "label", 16)
	GlassStyle.apply_font(%NoteTotal.get_node("Label") as Label, "label", 16)
	GlassStyle.apply_font(%NotePerMinute.get_node("Label") as Label, "label", 16)
	GlassStyle.apply_font(%TrackCtn, "regular", 18)
	GlassStyle.apply_font(%MidiHash, "regular", 18)
	GlassStyle.apply_font(%VocalState, "regular", 18)
	var k := _get_layout_k()
	var btn_font := maxi(1, roundi(22.0 * k))
	var desc_font := maxi(1, roundi(18.0 * k))
	GlassStyle.apply_font(%CheckinWebBtn, "medium", btn_font)
	GlassStyle.apply_font(%UploadSongBtn, "medium", btn_font)
	%MidiDescription.add_theme_font_override("normal_font", GlassStyle.font("regular", desc_font))
	%MidiDescription.add_theme_font_override("bold_font", GlassStyle.font("semibold", desc_font))
	%MidiDescription.add_theme_font_override("italics_font", GlassStyle.font("regular", desc_font))
	%MidiDescription.add_theme_font_override("bold_italics_font", GlassStyle.font("semibold", desc_font))
	%MidiDescription.add_theme_font_override("mono_font", GlassStyle.font("regular", desc_font))

## 本视图里用 theme_override_styles 单独设色的节点：统一为跟随主题色的毛玻璃样式
func _style_individual_nodes() -> void:
	var light := GlassStyle.is_light()
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var accent := GlassStyle.accent_fill("violet")
	var accent_border := Color(accent.r, accent.g, accent.b, 0.55)
	var glass_bg := Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48)
	var glass_bg_soft := Color(1, 1, 1, 0.40) if light else Color(0.031, 0.035, 0.051, 0.32)
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)

	# InfoWindow 整体玻璃底
	var info_sb := %InfoWindow.get_theme_stylebox("panel") as StyleBoxFlat
	if info_sb:
		info_sb.bg_color = glass_bg
		info_sb.border_color = border
		info_sb.set_corner_radius_all(4)
		info_sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.38)
		info_sb.shadow_size = 16
		info_sb.shadow_offset = Vector2(0, 4)

	# Fold/Center 内嵌玻璃面（共享 StyleBox）
	var fold_sb := %FoldPanel.get_theme_stylebox("panel") as StyleBoxFlat
	if fold_sb:
		fold_sb.bg_color = Color(1, 1, 1, 0.26) if light else Color(0.031, 0.035, 0.051, 0.22)
	var fold_hover := %FoldBtn.get_theme_stylebox("hover") as StyleBoxFlat
	if fold_hover:
		fold_hover.bg_color = Color(1, 1, 1, 0.45) if light else Color(1, 1, 1, 0.08)
	var fold_pressed := %FoldBtn.get_theme_stylebox("pressed") as StyleBoxFlat
	if fold_pressed:
		fold_pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.22)

	# 谱面简介玻璃底 + 强调色焦点描边
	var desc_sb := (%MidiDescription as RichTextLabel).get_theme_stylebox("normal") as StyleBoxFlat
	if desc_sb:
		desc_sb.bg_color = glass_bg_soft
		desc_sb.border_color = border
		desc_sb.set_corner_radius_all(4)
	var desc_focus := (%MidiDescription as RichTextLabel).get_theme_stylebox("focus") as StyleBoxFlat
	if desc_focus:
		desc_focus.border_color = accent_border
		desc_focus.set_corner_radius_all(4)
	%MidiDescription.add_theme_color_override("default_color", primary)
	%MidiDescription.add_theme_color_override("selection_color", Color(accent.r, accent.g, accent.b, 0.30))

	# 左侧翻页/折叠按钮与右侧信息/删除按钮：玻璃描边按钮
	GlassStyle.apply_ghost_button(%PreviBtn)
	GlassStyle.apply_ghost_button(%NextBtn)
	GlassStyle.apply_ghost_button(%InfoBtn)
	GlassStyle.apply_ghost_button(%DeleteBtn)

	# 主操作按钮
	GlassStyle.apply_ghost_button(%TrackViewBtn)
	GlassStyle.apply_violet_button(%PlayBtn)
	GlassStyle.apply_ghost_button(%FavorListBtn)

	# 简介下方跳转按钮
	GlassStyle.apply_ghost_button(%CheckinWebBtn)
	GlassStyle.apply_ghost_button(%UploadSongBtn)

	# DetailData 的两块面板：上层不透明面板 + 下层错位投影，避免半透明叠加出现色块分层
	var fore_sb := %ForePanel.get_theme_stylebox("panel") as StyleBoxFlat
	if fore_sb:
		fore_sb.bg_color = Color(1, 1, 1, 0.96) if light else Color(0.045, 0.05, 0.07, 0.98)
		fore_sb.border_color = border
		fore_sb.set_corner_radius_all(4)
		fore_sb.shadow_size = 0
	var back_sb := %BackPanel.get_theme_stylebox("panel") as StyleBoxFlat
	if back_sb:
		back_sb.bg_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(0, 0, 0, 0.42)
		back_sb.border_color = Color(1, 1, 1, 0.08) if light else Color(1, 1, 1, 0.10)
		back_sb.set_corner_radius_all(4)
		back_sb.shadow_size = 0
	%Duration.add_theme_color_override("font_color", primary)
	%NoteTotal.add_theme_color_override("font_color", primary)
	%NotePerMinute.add_theme_color_override("font_color", primary)
	for lbl in [%Duration.get_node("Label"), %NoteTotal.get_node("Label"), %NotePerMinute.get_node("Label")]:
		(lbl as Label).add_theme_color_override("font_color", secondary)
	var note_sb := %NoteTotal.get_theme_stylebox("normal") as StyleBoxFlat
	if note_sb:
		note_sb.border_color = accent_border
	%TrackCtn.add_theme_color_override("font_color", primary)
	%MidiHash.add_theme_color_override("font_color", secondary)
	%VocalState.add_theme_color_override("font_color", secondary)

## 出场：整页淡出，播完后收起详情面板
func _play_exit() -> Tween:
	var tw := AniMGR.animate_fade_out(self, 0.3, "%s_out" % name)
	if tw and tw.is_valid():
		tw.finished.connect(func() -> void:
			if is_instance_valid(self):
				restore_panel_state()
		)
	return tw

## 入场：整页淡入 + 从上方滑回
func _play_enter() -> Tween:
	AniMGR.animate_fade_in(self, 0.1, "%s_fade_in" % name)
	offset_transform_position = AniMGR.design_offset(Vector2(0, -500))
	# 每次入场都校验选中项的音轨配置签名并刷新统计（覆盖 TrackView 返回等所有入口）
	_refresh_selected_note_stats()
	if %OptionPanel.has_method("refresh_difficulty_preset"):
		%OptionPanel.call("refresh_difficulty_preset")
	if %OptionPanel.has_method("refresh_track_preset"):
		%OptionPanel.call("refresh_track_preset")
	return AniMGR.animate_offset_back(self, 0.5, "%s_in" % name)

# MIDI 选择变化：加载列表（收藏夹面板/排行榜由 selection_changed 信号统一刷新）
func _on_midi_selected(_midi_id: String, midi: MidiData) -> void:
	# 记录导航位置：直达路径（排序/搜索/收藏夹浏览/商店等非 Album→Song 入口）进入 MidiView 时，
	# 从 MIDI 反查 album/song 补全记录，下次启动当作从 AlbumView 一路点入恢复
	# （不会恢复到 SortedMidiList/商店等直达页面；Album→Song→Midi 正常路径走 song_selected，不经此处）
	NavigationState.save(midi.album_id, midi.song_id, midi.id)
	# 需要 as 成真实类型：`%` 的静态类型是 Node，动态调用时编译器看不到参数签名，
	# `[midi]` 会保持无类型 Array，被 load_midi(Array[MidiData]) 的运行时检查拒绝
	(%MidiList as MidiList).load_midi([midi])


# 歌曲选择：加载该歌曲的 midi 列表（选中项刷新由 selection_changed 信号处理）
## 已下载谱面的在线元数据刷新：刷新当前歌曲下命中该谱面的列表项与详情展示
func _on_chart_metadata_updated(chart_key: String) -> void:
	if UiStatMGR.current_state != UIStateManager.UIState.MIDI_VIEW:
		return
	var midi_list := %MidiList as MidiList
	if midi_list == null:
		return
	var key_low := chart_key.to_lower()
	var matched := false
	for midi in midi_list.current_midis:
		if midi == null:
			continue
		if midi.chart_key == chart_key \
				or (not midi.file_hash.is_empty() and midi.file_hash.to_lower() == key_low):
			matched = true
			break
	if matched:
		midi_list.refresh_metadata()

func _on_song_selected(song_id: String) -> void:
	# 导航恢复/预选：若记录中的歌曲就是本歌曲且记录了 midi，进入时选中对应 midi（默认第一项）
	# 正常导航时 SongView 进入已清空 midi_id，preferred 为空 → 默认选中第一项，行为不变
	var preferred_id := NavigationState.get_midi_id() if NavigationState.get_song_id() == song_id else ""
	# 按当前专辑过滤：不同专辑的同名歌曲可能共用 song_id，不能只看 song_id
	await %MidiList.load_midi(DataMGR.get_midis_by_song(song_id, NavigationState.get_album_id()), preferred_id)


# UI 状态变化：进入 MIDI_VIEW 时若 FavorPanel 可见，用当前选中 midi 刷新
func _on_state_changed(old_state: int, new_state: int) -> void:
	# 从 SongView 进来时 change_state 先于 emit_song_selected：此刻 MidiList 还是空的
	# （选中项在随后 load_midi → selection_changed 里才建立），get_selection() 会误报 warning。
	# 用 has_selection() 判空跳过，刷新交给随后到达的 selection_changed 处理。
	if new_state == UIStateManager.UIState.MIDI_VIEW and _favor_panel_visible and %MidiList.has_selection():
		var midi: MidiData = %MidiList.get_selection()
		if midi:
			%FavorPanel.show_with_midi(midi)
	# 离开 MidiView 去 SONG_VIEW/ALBUM_VIEW/SORTED_VIEW 时标记清理
	# （去 TrackView/PlayView/ScoreView/SettingsView 不清理，同一 MIDI 复用解析数据）
	# 实际清理延迟到退出动画完毕后由 restore_panel_state() 执行，避免动画播放过程中列表已被清空
	if old_state == UIStateManager.UIState.MIDI_VIEW and new_state in [
		UIStateManager.UIState.SONG_VIEW,
		UIStateManager.UIState.ALBUM_VIEW,
		UIStateManager.UIState.SORTED_VIEW,
	]:
		_pending_cleanup = true
	# 重新进入 MidiView 时：清除残留 pending 标志 + 刷新排行榜（打歌结束后数据可能已更新）
	elif new_state == UIStateManager.UIState.MIDI_VIEW:
		_pending_cleanup = false
		# 从 TrackView 返回：轨道启用配置可能已变，清除 Note 统计缓存并按新启用集重算
		if old_state == UIStateManager.UIState.TRACK_VIEW:
			_MidiListItem.clear_note_cache()
			_refresh_selected_note_stats()
		# 回到本页 = 上一次开局流程已结束，解除"开始"防重标志
		_start_requested = false
		# 从 SongView 进来时列表尚未加载（选中项由随后 load_midi → selection_changed 建立），
		# 此时无选中可刷新；跳过刷新块即可，刷新交给 selection_changed 处理。
		if %MidiList.has_selection():
			var midi: MidiData = %MidiList.get_selection()
			if midi:
				# 隐藏期间若在线元数据已刷新，重新进入时补刷列表项与详情文本
				%MidiList.refresh_metadata()
				# 中途退出时成绩上传是 fire-and-forget：回到本页时它很可能还在路上。
				# 此刻不刷新，交给随后到达的 score_uploaded / score_upload_failed 统一刷一次，
				# 否则「回页刷新 + 上传完成刷新」会连刷两次（列表被 clear_items 清空、
				# 滚动位置弹回顶部，并多打一轮排行榜/统计/评论请求）。
				if ServiceHub.score != null and ServiceHub.score.is_upload_in_flight(midi.file_hash):
					GLogger.debug("成绩上传进行中，暂缓刷新 (midi=%s)" % midi.file_hash, "MidiView")
				else:
					%ScoreList.load_scores(midi)
					%CommentPanel.load_comments(midi)
		# 从其它页面返回时布局可能已变化（如窗口尺寸、简介展开状态），按当前宽度重算缩放
		_update_detail_scale()

## 请求当前选中项按最新音轨配置刷新 Note/NPM 统计
func _refresh_selected_note_stats() -> void:
	if not %MidiList.has_selection():
		return
	var cur_item: Control = %MidiList.get_selected_node()
	if cur_item != null and cur_item.has_method("refresh_note_stats"):
		cur_item.call("refresh_note_stats")
	elif cur_item != null:
		GLogger.warning("当前列表项不支持刷新音符统计: %s" % cur_item.name, "MidiView")

## 释放视图内部资源（midi 列表项 + 当前 MIDI 运行时缓存），保留节点壳和信号连接
## 重新进入时由 song_selected 信号重新加载
func _cleanup() -> void:
	# 先清理当前 MIDI 的运行时缓存（parsed_notes + GameSequence + 播放管理器）
	# 同一 MIDI 在 MidiView/TrackView/PlayView 间切换时已保留缓存，此处是真正离开 MidiView 时释放
	var midi = %MidiList.get_selection()
	if midi != null:
		%MidiList.cleanup_midi_cache(midi)
	%MidiList.clear_items()
	# 清空 MidiListItem 的静态信息缓存（_info_cache），避免浏览多个大 MIDI 后
	# bpm_timeline 等字段累积导致长期内存泄漏（每条 1+ MB）
	_MidiListItem._info_cache.clear()


# midilist 内部切换检测（prev/next/list 展开/列表项点击均直接改 selected_item，
# 由 BaseScrollList 的 selection_changed 信号统一通知，替代原先 _process 逐帧轮询）
# 选中项变化时刷新导航位置 + 收藏夹面板 + 排行榜
func _on_selection_changed(index: int) -> void:
	if index == -1:
		return
	var midi: MidiData = %MidiList.get_selection()
	if midi:
		# 记录导航位置：切换 midi 时记录具体选中项（仅在有 album/song 上下文的导航链内，
		# 收藏夹直达等路径不写，避免残缺记录干扰恢复）
		if NavigationState.get_song_id() != "":
			NavigationState.update({"midi_id": midi.id})
		if _favor_panel_visible:
			%FavorPanel.show_with_midi(midi)
		# 同步刷新排行榜
		%ScoreList.load_scores(midi)
		# 同步刷新评论区
		%CommentPanel.load_comments(midi)
		# 简介展开时同步刷新简介操作按钮（在网页查看 / 上传歌曲）
		if showing_info:
			_refresh_redirect_buttons(midi)
		# 同步刷新音轨预设选项（显示当前谱面各档位启用的音轨编号）
		if %OptionPanel.has_method("refresh_track_preset"):
			%OptionPanel.call("refresh_track_preset")

# 点击开始游戏的事件
func _on_click_start_btn() -> void:
	var midi:MidiData = %MidiList.get_selection()
	if not midi:
		return
	GLogger.info("选择歌曲: %s" % midi.name, "MidiView")

	# 重复触发防护：连点开始会连续 emit 两次 start_game_with。
	# 判据用本地标志而不是 current_state —— 本函数是"先 change_state 再 deferred emit"，
	# 连点当帧 current_state 已经是 PLAY_VIEW，用它判会连正常进入都被挡掉。
	# PlayView 侧另有代次守卫兜底；这里只是省掉一轮白跑的序列生成 + 后端 seek。
	if _start_requested:
		return
	_start_requested = true

	# 先 change_state 触发 PlayView 懒加载（_ready 连接 start_game_with 信号），
	# 再用 call_deferred emit，确保信号不丢失（与 _on_click_track_btn 模式一致）
	UiStatMGR.change_state(UIStateManager.UIState.PLAY_VIEW)
	EvtBus.start_game_with.emit.call_deferred(midi)

var _start_requested: bool = false

func _on_click_track_btn():
	var midi:MidiData = %MidiList.get_selection()
	if not midi:
		return
	
	UiStatMGR.change_state(UIStateManager.UIState.TRACK_VIEW)
	EvtBus.enter_track_view_with.emit.call_deferred(midi)

# 收藏夹按钮：切换 RightArea 中 OptionPanel 和 FavorPanel 的滑动显示
func _on_click_favor_list_btn() -> void:
	if _is_animating:
		return
	if _favor_panel_visible:
		_hide_favor_panel()
	else:
		var midi: MidiData = %MidiList.get_selection()
		if not midi:
			return
		%FavorPanel.show_with_midi(midi)
		_show_favor_panel()


# 显示收藏夹面板：两阶段动画，避免布局跳变
func _show_favor_panel() -> void:
	_is_animating = true
	_favor_panel_visible = true
	favor_list_btn.icon.region = Rect2(160, 160, 80, 80)
	_prev_tab_idx = %OptTabs.current_tab
	var current_page = %OptTabs.get_tab_control(_prev_tab_idx) if _prev_tab_idx >= 0 else null
	# FavorPanel 提前就位（布局占位，视觉偏移到下方）
	%FavorPanel.visible = true
	%FavorPanel.modulate.a = 0.0
	%FavorPanel.offset_transform_position.y = _favor_panel_slide_offset()
	# 第一阶段：TabBtn 淡出 + 高度收缩，布局空间平滑释放
	var tween1 := AniMGR.create_managed_tween(self).set_parallel(true)
	tween1.set_ease(Tween.EASE_IN_OUT).set_trans(Tween.TRANS_CUBIC)
	tween1.tween_property(%OptTabBtns, "modulate:a", 0.0, 0.2)
	tween1.tween_property(%OptTabBtns, "custom_minimum_size:y", 0.0, 0.2)
	tween1.tween_property(%OptTabs, "offset_top", 0.0, 0.2)
	if current_page:
		tween1.tween_property(current_page, "modulate:a", 0.0, 0.2)
	await tween1.finished
	%OptTabBtns.visible = false
	# 切换到 FavorPanel 标签页，使其成为当前可见标签后，再执行下方滑入 + 淡入
	%OptTabs.current_tab = 3
	# 第二阶段：FavorPanel 从下方滑入 + 淡入
	var tween2 := AniMGR.create_managed_tween(self).set_parallel(true)
	tween2.set_ease(Tween.EASE_IN_OUT).set_trans(Tween.TRANS_CUBIC)
	tween2.tween_property(%FavorPanel, "modulate:a", 1.0, 0.3)
	tween2.tween_property(%FavorPanel, "offset_transform_position:y", 0, 0.4)
	await tween2.finished
	_is_animating = false


# 隐藏收藏夹面板：两阶段反向动画
func _hide_favor_panel(exiting_page: bool = false) -> void:
	_is_animating = true
	_favor_panel_visible = false
	favor_list_btn.icon.region = Rect2(320, 0, 80, 80)
	%FavorPanel.cancel_create()
	var target_page: Control = %OptTabs.get_tab_control(_prev_tab_idx)
	if not exiting_page:
		# 第一阶段：FavorPanel 滑出到下方 + 淡出
		var tween1 := AniMGR.create_managed_tween(self).set_parallel(true)
		tween1.set_ease(Tween.EASE_IN_OUT).set_trans(Tween.TRANS_CUBIC)
		tween1.tween_property(%FavorPanel, "modulate:a", 0.0, 0.2)
		tween1.tween_property(%FavorPanel, "offset_transform_position:y", _favor_panel_slide_offset(), 0.3)
		await tween1.finished
	else:
		%FavorPanel.modulate.a = 0.0
		%FavorPanel.offset_transform_position.y = _favor_panel_slide_offset()
	%OptTabs.current_tab = _prev_tab_idx
	# 显式隐藏并复位 FavorPanel：清掉下移偏移与透明度，避免残留 800 偏移 + 可见状态卡在下方
	%FavorPanel.visible = false
	%FavorPanel.offset_transform_position.y = 0
	%FavorPanel.modulate.a = 1.0
	# 第二阶段：TabBtn 高度恢复 + 淡入 + 目标标签页淡入
	%OptTabBtns.visible = true
	%OptTabBtns.modulate.a = 1.0 if exiting_page else 0.0
	var tab_h := _opt_tab_height()
	%OptTabBtns.custom_minimum_size.y = tab_h if exiting_page else 0.0
	%OptTabs.offset_top = tab_h if exiting_page else 0.0
	
	target_page.visible = true
	target_page.modulate.a = 1.0 if exiting_page else 0.0
	if not exiting_page:
		var tween2 := AniMGR.create_managed_tween(self).set_parallel(true)
		tween2.set_ease(Tween.EASE_IN_OUT).set_trans(Tween.TRANS_CUBIC)
		tween2.tween_property(%OptTabBtns, "modulate:a", 1.0, 0.25)
		tween2.tween_property(%OptTabBtns, "custom_minimum_size:y", _opt_tab_height(), 0.25)
		tween2.tween_property(%OptTabs, "offset_top", _opt_tab_height(), 0.25)
		tween2.tween_property(target_page, "modulate:a", 1.0, 0.25)
		await tween2.finished
	_is_animating = false

	if exiting_page:
		%RankBtn.button_pressed=true

# 显示简介什么的
func _on_info_btn_pressed():
	# 展开简介需要选中项；收起不受选中状态限制，否则选中项丢失后简介永远关不掉
	if not showing_info and %MidiList.selected_item == -1:
		return
	_set_info_visible(not showing_info)

## 设置展开简介面板的可见性（true=展开简介隐藏列表，false=显示列表收起简介）
## _on_info_btn_pressed 和 restore_panel_state 共用此函数
func _set_info_visible(v: bool) -> void:
	showing_info = v
	# 窗口部分
	%MidiDescription.visible = v
	%MidiList.visible = not v
	# 禁用按钮，防止点击
	for btn in left_btns:
		btn.disabled = v
	%DeleteBtn.disabled = v
	# 展开简介时才让 InfoWindow 纵向拉伸填满剩余高度，普通列表状态维持 400 固定高度
	(%InfoWindow as Control).size_flags_vertical = Control.SIZE_EXPAND_FILL if v else Control.SIZE_FILL
	# 数据区
	%DetailData.visible = not v
	if v:
		_refresh_redirect_buttons(%MidiList.get_selection())
	else:
		%RedirectButtons.visible = false
	# 只在重新显示列表时请求吸附：简介展开期间列表不可见，吸附没有意义
	%MidiList.need_snap = not v

## 刷新简介下方的操作按钮组。分流判据是「该谱面的 MIDI hash 在服务端是否存在」
## （唯一可靠判据，见 NetManager.probe_chart_remote_state）：
## - 服务端存在（含 INCLUDED 内置曲）→ 只显示「在网页查看」
## - 服务端不存在 → 只显示「上传歌曲」，且需高级选项「显示上传按钮」开启
## - 无法判断（离线模式 / 未连接 / 请求失败）→ 两个都不显示，绝不猜测
## 探测是异步的：先按「未知」隐藏，结果回来再应用。用 _redirect_gen 做代次守卫，
## 避免快速切换选中项或收起简介后，迟到的旧结果把按钮重新点出来。
func _refresh_redirect_buttons(midi: MidiData) -> void:
	_redirect_gen += 1
	var gen := _redirect_gen
	_apply_redirect_buttons(false, false)
	if midi == null or not showing_info:
		return

	var file_hash := midi.file_hash.strip_edges()
	if file_hash.is_empty() or ServiceHub.net == null:
		return

	# 先用已有缓存即时渲染（同一首歌反复展开简介时不闪一下），再按需异步补探测
	var cached: int = ServiceHub.net.get_cached_chart_remote_state(file_hash)
	if cached != NetManager.ChartRemoteState.UNKNOWN:
		_apply_redirect_state(cached)
		return

	var state: int = await ServiceHub.net.probe_chart_remote_state(file_hash)
	# 代次已变（换了选中项 / 收起过简介）、已不在简介页、或视图已出树：丢弃本次结果
	if gen != _redirect_gen or not showing_info or not is_inside_tree():
		return
	_apply_redirect_state(state)

## 按服务端存在性状态应用按钮显隐（见 _refresh_redirect_buttons 的三分支约定）
func _apply_redirect_state(state: int) -> void:
	match state:
		NetManager.ChartRemoteState.EXISTS:
			_apply_redirect_buttons(true, false)
		NetManager.ChartRemoteState.MISSING:
			# 服务端没有该谱面才可能上传草稿；未登录时连按钮都不显示（需求 R2）
			_apply_redirect_buttons(false, _is_upload_button_enabled() and _is_logged_in())
		_:
			_apply_redirect_buttons(false, false)

## 应用按钮显隐：两个按钮互斥，都没有时整个按钮组不占位（简介直接铺满）
func _apply_redirect_buttons(show_web: bool, show_upload: bool) -> void:
	%CheckinWebBtn.visible = show_web
	%UploadSongBtn.visible = show_upload
	%RedirectButtons.visible = showing_info and (show_web or show_upload)

## 「显示上传按钮」开关（高级选项，默认关闭）
## 只作为上传按钮的显隐闸门：「在网页查看」不受它影响
func _is_upload_button_enabled() -> bool:
	if ServiceHub.config == null:
		return false
	return ServiceHub.config.get_int("show_upload_button", 0) == 1

## 是否已登录账号：需求要求未登录时不显示「上传为草稿」
func _is_logged_in() -> bool:
	return ServiceHub.auth != null and ServiceHub.auth.is_logged_in

## 配置变更：简介展开期间即时响应「显示上传按钮」
func _on_config_changed(key: String, _value: Variant) -> void:
	if key == "show_upload_button" and showing_info:
		_refresh_redirect_buttons(%MidiList.get_selection())

## 登录态变化：简介展开期间重算按钮显隐（登录后立即出现「上传为草稿」）
func _on_auth_changed(_user_data: Variant) -> void:
	_refresh_redirect_buttons_for_current()

## 草稿变化：作废存在性缓存后重探。
## 必须作废缓存——240s 的 TTL 内草稿被发布成正式谱面后，
## 缓存里还是 MISSING，玩家会看到一个点了会 409 的「上传为草稿」。
func _on_chart_drafts_changed() -> void:
	if ServiceHub.net != null:
		ServiceHub.net.invalidate_chart_remote_state("")
	_refresh_redirect_buttons_for_current()

## 简介展开期间按当前选中项重算按钮组（未展开时什么都不做）
func _refresh_redirect_buttons_for_current() -> void:
	if showing_info:
		_refresh_redirect_buttons(%MidiList.get_selection())

## 联网状态翻转：简介展开期间重探当前谱面
## 判据依赖服务端，离线时一律 UNKNOWN（两边都不显示）。不重探的话，玩家从离线恢复后
## 要手动切一次歌才会出现按钮；这里只在展开时补一次，代价是一首歌一个请求。
func _on_online_status_changed(_online: bool, _message: String) -> void:
	if showing_info:
		_refresh_redirect_buttons(%MidiList.get_selection())

## 简介里的链接点击（BBCode [url] 的 meta 为清洗后的 URL）
func _on_description_meta_clicked(meta: Variant) -> void:
	if not MidiDescriptionParser.open_url(str(meta)):
		EvtBus.notify("链接无效或无法打开")

## 在网页查看：服务端存在该谱面时跳转对应详情页
## 按钮可见性本身就代表「服务端存在」，此处不再重复判定（免得再多打一次探测请求）
func _on_click_checkin_web_btn() -> void:
	var midi: MidiData = %MidiList.get_selection()
	if midi == null:
		return
	var url := ""
	if ServiceHub.net != null:
		url = ServiceHub.net.get_chart_web_url(midi.file_hash if not midi.file_hash.is_empty() else midi.id)
	if url.is_empty():
		# 详情页地址接口尚未提供：保留占位，不做跳转
		EvtBus.notify("详情页链接尚未提供")
		return
	if not MidiDescriptionParser.open_url(url):
		EvtBus.notify("无法打开详情页")

## 上传为草稿：仅「服务端不存在」且已登录的谱面可见。
## MIDI / 人声 / 封面由 NetManager.upload_chart_draft 收集后打成 multipart 上传。
## 上传的是**草稿**，不等于正式发布（GET /api/charts/{hash} 仍 404），
## 因此**不**调用 invalidate_chart_remote_state —— 按钮保持「上传为草稿」，
## 重复点击 = 覆盖更新同一份草稿（服务端按 (userId, hash) 幂等）。
func _on_click_upload_song_btn() -> void:
	var midi: MidiData = %MidiList.get_selection()
	if midi == null:
		return
	if ServiceHub.net == null:
		EvtBus.notify("网络管理器未就绪")
		return
	if not _is_logged_in():
		EvtBus.notify("请先登录账号再上传草稿")
		return
	if _draft_uploading:
		return

	var btn: Button = %UploadSongBtn
	var original_text := btn.text
	_draft_uploading = true
	btn.disabled = true
	btn.text = "上传中…"

	var result: Dictionary = await ServiceHub.net.upload_chart_draft(midi)

	_draft_uploading = false
	if not is_instance_valid(self) or not is_instance_valid(btn):
		return
	btn.disabled = false
	btn.text = original_text

	if bool(result.get("ok", false)):
		EvtBus.notify("已上传为草稿，可在个人资料页查看，或到网页补充信息并发布")
		# DraftManager 并入内存列表（避免 ProfileView 立刻整份重拉）；
		# 它随后发 chart_drafts_changed，本视图据此重探按钮状态
		if ServiceHub.drafts != null:
			ServiceHub.drafts.note_uploaded(midi.file_hash, result.get("data"))
		else:
			EvtBus.chart_draft_uploaded.emit(midi.file_hash)
		return

	match str(result.get("code", "")):
		"chart_exists":
			EvtBus.notify("该谱面已在社区中，无需上传草稿")
		"draft_limit":
			EvtBus.notify("草稿已达 10 份上限，请先到个人资料页移除")
		"draft_conflict":
			EvtBus.notify("草稿正在被另一个请求写入，请稍后重试")
		_:
			EvtBus.notify("上传失败：%s", Callable(), [I18n.t(_draft_upload_error_text(result))])

## 上传失败文案：把 NetManager 的错误码翻成玩家看得懂的话
func _draft_upload_error_text(result: Dictionary) -> String:
	match str(result.get("error", "")):
		"not_logged_in":
			return "请先登录账号"
		"token_expired":
			return "登录已过期，请重新登录"
		"midi_missing":
			return "找不到本地 MIDI 文件"
		"midi_unreadable":
			return "MIDI 文件读取失败"
		"midi_too_large":
			return "MIDI 文件超过 50 MB"
		"vocal_too_large":
			return "人声音频超过 20 MB，请先移除人声再上传"
		"server_unavailable":
			return "服务器地址无效"
		_:
			return str(result.get("error", "未知错误"))

func _on_del_btn_pressed():
	var window = PopupWindow.instance
	var midi_to_del: MidiData = %MidiList.get_selection()

	if not midi_to_del:
		window.show_message("请先选择歌曲")
		return

	# 填充三档删除选项
	if not await window.show_message("请选择要删除的内容", true, ["删除曲包", "删除设定", "删除人声音频"]):
		return

	# 统一使用规范键（folder_name）发起删除/写回，避免 id / file_hash 别名混用（TMX-020）
	var chart_id: String = midi_to_del.chart_key if not midi_to_del.chart_key.is_empty() \
		else (midi_to_del.file_hash if not midi_to_del.file_hash.is_empty() else midi_to_del.id)

	match window.get_selected():
		"删除人声音频": # 删除人声音频文件，并清除人声相关设置
			var vocal_path: String = midi_to_del.vocal_file_path
			if vocal_path.is_empty():
				window.show_message("该谱面没有设置人声音频")
				return
			if vocal_path.begins_with("res://"):
				window.show_message("内置谱面的人声不能删除")
				return
			# 人声可能正被播放器持有（Windows 上打开中的文件删不掉，err 1），先释放再删
			ServiceHub.fs.release_vocal_lock(chart_id)
			if not ServiceHub.fs.delete_file(vocal_path):
				GLogger.warning("删除人声文件失败: %s" % vocal_path, "MidiView")
				window.show_message("删除人声文件失败")
				return
			# 更新内存
			midi_to_del.vocal_file_path = ""
			midi_to_del.vocal_offset_ms = 0
			midi_to_del.vocal_volume = -1.0  # -1=未配置（跟随全局 default_vocal_volume）
			# 写回 chart_runtime（权威 DB），经 MidiCore 配置权威入口
			if not MidiCore.UpdateConfig(chart_id, midi_to_del.export_runtime_config()):
				GLogger.warning("清除人声配置写回 chart_runtime 失败: %s" % chart_id, "MidiView")
			GLogger.info("已删除人声音频: %s" % vocal_path, "MidiView")

		"删除设定": # 重置设定：清除音轨/音量/静音/独奏配置，保留人声路径
			# 更新内存
			midi_to_del.selected_track_indices.clear()
			midi_to_del.selected_track_configs.clear()
			midi_to_del.track_channel_mute_state.clear()
			midi_to_del.track_channel_volume_config.clear()
			midi_to_del.track_channel_instrument_overrides.clear()
			midi_to_del.solo_pairs.clear()
			midi_to_del.midi_volume = -1.0  # -1=未配置（跟随全局 default_midi_volume）
			midi_to_del.vocal_volume = -1.0  # -1=未配置（跟随全局 default_vocal_volume）
			midi_to_del.track_preset = -1
			# 重置 _track_config_initialized=false：使下次进入 TrackView 时 PlaybackDisplay.load_midi
			# 重新解析简介并应用推荐轨道（修复 #59：删除设定后不会回落到从简介读取音轨配置的状态）
			midi_to_del.set_track_config_initialized(false)
			# 清空 chart_runtime（文档存在=已配置，删除=从未配置；与旧 JSON 整块移除 _runtime 语义一致）
			MidiCore.ClearConfig(chart_id)
			if %OptionPanel.has_method("refresh_track_preset"):
				%OptionPanel.call("refresh_track_preset")
			_refresh_selected_note_stats()
			GLogger.info("已重置谱面设定: %s" % midi_to_del.name, "MidiView")

		"删除曲包": # 删除曲包：删除整个文件夹，并从内存中移除
			if ServiceHub.fs.is_builtin_chart(chart_id):
				window.show_message("内置谱面不能删除")
				return
			if not ServiceHub.fs.delete_chart(chart_id):
				GLogger.warning("删除曲包文件夹失败: %s" % chart_id, "MidiView")
				window.show_message("删除曲包文件夹失败")
				return
			# 删除前先记录 song_id 和 album_id，用于判断是否被级联删除
			var song_id_before: String = midi_to_del.song_id
			var album_id_before: String = midi_to_del.album_id
			var deleted_id: String = midi_to_del.id
			DataMGR.remove_midi(chart_id)
			# 判断 Song 和 Album 是否被级联删除（DB 聚合权威，不依赖内存水合缓存）
			var song_still_exists: bool = not song_id_before.is_empty() and ChartDB.IsOpen() and ChartDB.SongExists(song_id_before)
			var album_still_exists: bool = not album_id_before.is_empty() and ChartDB.IsOpen() and ChartDB.AlbumExists(album_id_before)
			
			if song_still_exists:
				# Song 仍存在，正常返回 SongView
				%MidiList.remove_selected_midi()
			elif album_still_exists:
				# Song 被删除但 Album 仍存在，重新加载该 Album 的 SongView（空列表）
				%MidiList.current_midis.erase(midi_to_del)
				%MidiList._refresh_display()
				EvtBus.album_selected.emit(album_id_before)
				UiStatMGR.go_back()
			else:
				# Song 和 Album 都被删除，直接跳回 AlbumView
				# 确保静态 SelectedAlbum 头部卡片隐藏复位（直接跳转时可能跳过 SongView 的退出流程）
				var sa_node = GlobalNodes.selected_album
				if is_instance_valid(sa_node):
					sa_node.visible = false
					sa_node.modulate.a = 1.0
				UiStatMGR.go_back_to(UIStateManager.UIState.ALBUM_VIEW)
			EvtBus.midi_deleted.emit(deleted_id)
			GLogger.info("已删除曲包: %s" % midi_to_del.name, "MidiView")

# 退出界面时恢复页面状态
# 由 AnimationManager 在 Midi_Info_View 退出动画完毕后调用
func restore_panel_state() -> void:
	if _favor_panel_visible:
		_hide_favor_panel(true)
	%RankBtn.button_pressed=true
	# 重置展开简介状态（若已展开则收起）
	if showing_info:
		_set_info_visible(false)
	# 退出动画完毕，执行延迟的列表清理
	if _pending_cleanup:
		_pending_cleanup = false
		_cleanup()
