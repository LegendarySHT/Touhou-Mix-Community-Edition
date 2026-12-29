extends Panel
## 播放列表面板：从 MusicPlayerView 拆出的全部播放列表逻辑——
## 行池滚动换绑、高亮同步、收藏夹选择、行内删除/调序、面板开合动画。
## 行节点的排序拖拽在 PlList（列表容器）上。

## 收藏选择器在页面级（曲库批量收藏共用），面板只上报要收藏的曲目
signal favorite_requested(midis: Array)

## preload 常量做类型标注，不依赖全局类缓存
const ITEM_SCRIPT := preload("res://UI/Views/MusicPlayerView/PlaylistItem.gd")
const LIST_SCRIPT := preload("res://UI/Views/MusicPlayerView/PlaylistList.gd")
const PL_ITEM_SCENE := preload("res://UI/Views/MusicPlayerView/PlaylistItem.tscn")
## 播放方式枚举直接引用 manager 的，避免两处字面量漂移。
## 用 preload 拿而不是全局类名：全局类表可能因编辑器缓存过期而缺失该条目（实测掉过），
## 那样本脚本会在解析期直接报错。preload 不依赖全局类表。
const PlaybackTypesLib := preload("res://Game/PlaybackTypes.gd")
const RepeatMode := PlaybackTypesLib.RepeatMode
## 通用虚拟化列表（与 DelView/曲库/SortedMidi 共用）。preload 而非全局类名，理由同 ITEM_SCRIPT
const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 视窗外保留的缓冲行数
const POOL_MARGIN_ROWS := 3
## 页面一次能显示 ~15 行，池 = 可见 + margin 就够；上限只防窗口异常大时无节制膨胀
const POOL_MAX_ROWS := 24

@onready var _pl_list: LIST_SCRIPT = %PlList
@onready var _pl_scroll: ScrollContainer = %PlScroll

## 上次构建播放列表时的内容签名（keys 序列）。
## 面板每次打开都调 _rebuild_playlist_list，列表没变时靠它跳过全量重建
var _pl_last_sig: PackedStringArray = PackedStringArray()

## 可见窗口行的 MidiData 缓存：只对可视行按 key 水合，不整表水合（省内存）。
## 行池有上限，缓存随之有界；超限整体清空，丢的重水合很快。
var _row_data_cache: Dictionary = {}

## 当前歌跟随：面板打开且用户无操作时，定期把视图滚到当前歌（不在可视区才滚）。
## 滚动带动画；动画期间 scrollbar 的 value_changed 不算用户操作
const FOLLOW_CHECK_INTERVAL := 3.0
const FOLLOW_IDLE_MS := 10000
const FOLLOW_SCROLL_MIN := 0.25
const FOLLOW_SCROLL_MAX := 0.8
const FOLLOW_SCROLL_SPEED := 3000.0   # px/s，换算动画时长用
var _follow_accum: float = 0.0
var _last_user_scroll_ms: int = 0
var _follow_tween: Tween = null
## 程序化滚动标志：置位期间 scrollbar 的 value_changed 不算用户操作
var _auto_scrolling: bool = false

## 行池（ScrollContainer + 纯 Control 内容层 + offset_transform 换绑，与 DelView/曲库/SortedMidi 共用）
var _vlist: VirtualListLib = null
## 列表总条目数（跟随逻辑用；池的 total 由 _sync_row_window 按 manager 校正）
var _playlist_total: int = 0

## 首次 open 才做的初始化（虚列表 / 状态信号）。
## 面板在进页那一帧是隐藏的，这些活压在建页帧上只是拖慢转场启动；
## 挪到用户按下「播放列表」时做，代价转移到只有本面板受益的那一帧。
var _setup_done: bool = false

func _ready() -> void:
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
	apply_theme()
	if not visible:
		ServiceHub.textScroll.suspend_page(self)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)

func _ensure_setup() -> void:
	if _setup_done:
		return
	_setup_done = true
	_vlist = VirtualListLib.new()
	_vlist.setup(_pl_scroll, _pl_list, PL_ITEM_SCENE)
	_vlist.margin_rows = POOL_MARGIN_ROWS
	_vlist.max_slots = POOL_MAX_ROWS
	_vlist.row_gap = 5.0   # 还原旧 PlList(VBox) 的 separation=5
	_vlist.on_row_ready = _on_row_ready
	_vlist.on_row_bind = _on_row_bind
	# resized（建池/补行）由 VirtualList 内部接管，这里只跟用户滚动
	_pl_scroll.get_v_scroll_bar().value_changed.connect(_on_scroll_moved)
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.playlist_index_changed.connect(_refresh_playlist_highlight)
		# 列表被手动改动 → 歌单选择框复位（视图常驻，绑一次即可）
		mgr.playlist_user_edited.connect(_rebuild_fav_select)
		# 列表本体变化（打乱、增删）→ 行池内容强制重绑
		mgr.playlist_changed.connect(_on_playlist_list_changed)
		# 打乱按钮只在随机模式下显示（顺序/循环模式下没有意义）
		mgr.repeat_mode_changed.connect(_on_repeat_mode_changed)
	# 收藏夹是异步就绪的（先发 favorites_loaded 占位、扫描完再发 favorites_updated）：
	# 期间重建下拉会找不到当前来源歌单的条目，于是选择框停在「未选择歌单」，
	# 而列表内容仍是那个歌单的 —— 看起来就是"默认显示了别的歌单"。故跟着一起重建
	EvtBus.favorites_loaded.connect(_rebuild_fav_select)
	EvtBus.favorites_updated.connect(_rebuild_fav_select)
	# 增删改只发各自的 *_created/_deleted/_renamed（不发 favorites_updated），
	# 不连的话下拉里会一直挂着旧名/已删除的歌单
	EvtBus.favorite_list_created.connect(_rebuild_fav_select)
	EvtBus.favorite_list_deleted.connect(_rebuild_fav_select)
	EvtBus.favorite_list_renamed.connect(_rebuild_fav_select)

## 打乱按钮跟随播放模式显隐。
## 播放模式存在盘里、由 MidiCore 懒加载读回，所以本面板建好那一刻读到的可能还是默认模式；
## _ready / 打开面板 / 收到 playlist_changed 都刷一次，保证显示的是当前模式
func _refresh_mode_ui() -> void:
	var mgr := ServiceHub.playback
	%ReshuffleBtn.visible = mgr != null and mgr.repeat_mode == RepeatMode.SHUFFLE

func _on_repeat_mode_changed(_mode: int) -> void:
	_refresh_mode_ui()

## 「打乱列表」：整表打乱并从头播（manager 侧清空历史/重放栈，全新收听会话）
func _on_reshuffle_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.shuffle_playlist_from_head()

func _glass_box(bg: Color, border: Color, shadow_size: int = 0) -> StyleBoxFlat:
	return GlassStyle.glass_box(bg, border, 4.0, shadow_size)

func _style_button(btn: Button) -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	var hover_border := Color(accent.r, accent.g, accent.b, 0.78)
	var normal := _glass_box(Color(1, 1, 1, 0.34) if light else Color(0.031, 0.035, 0.051, 0.30), border)
	var hover := _glass_box(Color(1, 1, 1, 0.50) if light else Color(0.031, 0.035, 0.051, 0.42), hover_border)
	var pressed := _glass_box(Color(accent.r, accent.g, accent.b, 0.22 if light else 0.24), hover_border)
	for sb in [normal, hover, pressed]:
		sb.content_margin_left = 10.0
		sb.content_margin_right = 10.0
		sb.content_margin_top = 4.0
		sb.content_margin_bottom = 4.0
	var focus := GlassStyle.focus_box(accent)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("hover_pressed", pressed)
	btn.add_theme_stylebox_override("disabled", normal)
	btn.add_theme_stylebox_override("focus", focus)
	btn.add_theme_color_override("font_color", GlassStyle.text_primary())
	btn.add_theme_color_override("font_hover_color", GlassStyle.text_primary())
	btn.add_theme_color_override("font_pressed_color", accent_text)
	btn.add_theme_color_override("font_focus_color", GlassStyle.text_primary())

func apply_theme() -> void:
	var light := GlassStyle.is_light()
	var border := Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.15)
	add_theme_stylebox_override("panel",
		_glass_box(Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.48), border, 20))
	GlassStyle.apply_font(%PlTitle, "semibold", 24)
	%PlTitle.add_theme_color_override("font_color", GlassStyle.text_primary())
	GlassStyle.apply_font(%ReshuffleBtn, "medium", 18)
	_style_button(%ReshuffleBtn)
	GlassStyle.apply_font(%FavSelectLabel, "medium", 18)
	%FavSelectLabel.add_theme_color_override("font_color", GlassStyle.text_secondary())
	_style_button(%FavSelectBtn)
	%FavSelectBtn.add_theme_color_override("font_color", GlassStyle.text_primary())
	%FavSelectBtn.add_theme_color_override("font_hover_color", GlassStyle.text_primary())
	%FavSelectBtn.add_theme_color_override("font_pressed_color", GlassStyle.text_primary())
	%FavSelectBtn.add_theme_color_override("font_focus_color", GlassStyle.text_primary())
	GlassStyle.apply_font(%PlaylistAddFavBtn, "medium", 18)
	_style_button(%PlaylistAddFavBtn)
	GlassStyle.apply_font(%PlaylistClearBtn, "medium", 18)
	_style_button(%PlaylistClearBtn)
	GlassStyle.apply_font(%PlEmpty, "regular", 20)
	%PlEmpty.add_theme_color_override("font_color", GlassStyle.text_dim())

func _process(delta: float) -> void:
	if not visible:
		return
	_follow_accum += delta
	if _follow_accum >= FOLLOW_CHECK_INTERVAL:
		_follow_accum = 0.0
		_follow_current_song_if_needed()

## 面板打开且用户 4 秒内没碰过滚动，当前歌不在可视区时滚到居中。
## force=true 跳过"用户刚操作过"的等待（刚展开面板时不跳，等于要等满 10s 才归位），
## 并把滚动改为瞬时——刚展开时面板自己还在滑入，再叠一段滚动动画会显得很乱。
func _follow_current_song_if_needed(force: bool = false) -> void:
	if _vlist == null or _vlist.row_stride <= 0.0:
		return
	if not force and Time.get_ticks_msec() - _last_user_scroll_ms < FOLLOW_IDLE_MS:
		return
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	var idx := mgr.playlist_index
	if idx < 0 or idx >= _playlist_total:
		return
	var stride := _vlist.row_stride
	var top := float(idx) * stride
	var view_h := _pl_scroll.size.y
	var scroll := float(_pl_scroll.scroll_vertical)
	# 已完整可见（含一点余量）就不动
	if top >= scroll and top + stride <= scroll + view_h:
		return
	var bar := _pl_scroll.get_v_scroll_bar()
	var target := clampf(top - (view_h - stride) * 0.5, 0.0, maxf(bar.max_value - bar.page, 0.0))
	_kill_follow_tween()
	if force:
		# 瞬时归位：面板正在滑入，跟着滚一段动画会和面板动画抢视线
		_auto_scrolling = true
		_pl_scroll.scroll_vertical = int(round(target))
		_auto_scrolling = false
		return
	# 带动画滚过去；动画期间 _auto_scrolling 保持置位
	_auto_scrolling = true
	var dist := absf(target - float(_pl_scroll.scroll_vertical))
	var dur := clampf(dist / FOLLOW_SCROLL_SPEED, FOLLOW_SCROLL_MIN, FOLLOW_SCROLL_MAX)
	_follow_tween = AniMGR.create_managed_tween(_pl_scroll, "PlFollowScroll")
	_follow_tween.tween_property(_pl_scroll, "scroll_vertical", int(round(target)), dur) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_follow_tween.finished.connect(func(): _auto_scrolling = false)

func _kill_follow_tween() -> void:
	if _follow_tween != null and _follow_tween.is_valid():
		_follow_tween.kill()
	_auto_scrolling = false

func _on_scroll_moved(_value: float) -> void:
	# 程序化滚动不算用户操作，否则跟随会被自己的滚动一直续期
	if not _auto_scrolling:
		_last_user_scroll_ms = Time.get_ticks_msec()
	_sync_row_window()

func open() -> void:
	_ensure_setup()
	visible = true
	ServiceHub.textScroll.resume_page(self)
	_refresh_mode_ui()
	_rebuild_fav_select()
	_rebuild_playlist_list()
	# 从右侧滑入。走 AnimationManager 统一管理 tween，避免快速连点时叠加冲突
	offset_transform_position.x = get_viewport_rect().size.x
	AniMGR.animate_offset_to(self, Vector2.ZERO, 0.25, "PlaylistPanelIn")
	_snap_to_current_song_soon()

## 展开即把当前播放项带进视野。不看"用户最近滚过没有"，否则要等满 _process 的
## 空转周期才归位；也刻意不写 _last_user_scroll_ms —— 那是"用户操作过滚动"的时间戳，
## 不该由程序化滚动伪造。
## 必须等布局：面板刚 visible 当帧 ScrollContainer 的 size / scrollbar.max_value 还是旧值
## （甚至为 0），此时算出来的目标位与钳制上限都不对，会被钳到 0 而什么都不做。
func _snap_to_current_song_soon() -> void:
	var my_gen := _snap_generation + 1
	_snap_generation = my_gen
	await get_tree().process_frame
	await get_tree().process_frame
	# 期间被重新 open 或被 close 都不要继续
	if my_gen != _snap_generation or not visible:
		return
	_follow_current_song_if_needed(true)

## 展开归位的代次守卫：连续开合 / 关闭时作废在途的等待
var _snap_generation: int = 0

func close() -> void:
	if not visible:
		return
	_snap_generation += 1   # 作废在途的展开归位
	AniMGR.animate_offset_to(self, Vector2(get_viewport_rect().size.x, 0), 0.2, "PlaylistPanelOut")
	await get_tree().create_timer(0.2).timeout
	# 正在被拖动的项会继续收 gui_input，先停掉再隐藏
	_stop_all_dragging()
	visible = false
	ServiceHub.textScroll.suspend_page(self)

# ── 行池 ──────────────────────────────────────────────

## 池行首次创建：连信号（池行复用，只能连一次）
func _on_row_ready(node) -> void:
	var item: ITEM_SCRIPT = node
	item.remove_requested.connect(_on_pl_remove)
	item.activated.connect(_on_pl_activated)


## 池行换绑到数据索引 idx：按 key 惰性水合并填入。
## 已绑同一索引的行由 VirtualList 直接跳过（文字测宽是重绑的大头）；
## 落在视窗 ±margin 之外的行不参与绘制，否则长歌名的字形（阴影+描边+填充三遍）
## 会把图元数顶上去
func _on_row_bind(node, idx: int) -> void:
	var item: ITEM_SCRIPT = node
	var mgr := ServiceHub.playback
	var cur := mgr.playlist_index if mgr != null else -1
	item.setup_with(_midi_for_key(MidiCore.GetKeyAt(idx)), idx, idx == cur)


## 把池行对准当前滚动窗口。
## 总数以 manager 为唯一事实来源（增删/打乱不走 set_total 也会变），故每次先校正再 sync。
## 传 reset_scroll=false：列表本体变化不该把视图拽回顶部
func _sync_row_window(force: bool = false) -> void:
	if _vlist == null or _vlist.row_stride <= 0.0:
		return
	var mgr := ServiceHub.playback
	var n := mgr.playlist_count() if mgr != null else 0
	if n != _vlist.total:
		_vlist.set_total(n, false)
	_pl_list.row_stride_px = _vlist.row_stride   # 调序拖拽按实测行距换算目标行
	_vlist.sync(force)

# ── 列表重建 ──────────────────────────────────────────

## 按 key 取（并缓存）MidiData：只对可视行水合，避免整表水合占内存
func _midi_for_key(key: String) -> MidiData:
	if key.is_empty():
		return null
	if _row_data_cache.has(key):
		return _row_data_cache[key]
	var m: MidiData = DataMGR.get_midi_by_id(key)
	_row_data_cache[key] = m
	# 有界：超过池行数两倍就整体清空（丢的重水合很快）
	if _row_data_cache.size() > POOL_MAX_ROWS * 2:
		_row_data_cache.clear()
		_row_data_cache[key] = m
	return m

func _playlist_sig(keys: Array) -> PackedStringArray:
	var sig := PackedStringArray()
	sig.resize(keys.size())
	for i in keys.size():
		sig[i] = str(keys[i])
	return sig

func _rebuild_playlist_list() -> void:
	var mgr := ServiceHub.playback
	# 列表以 C# MidiCore 为唯一事实来源（改收藏夹/增删/打乱时 manager 已推过去）；
	# 这里只读 keys 做签名与总数，不整表水合 MidiData
	var keys: Array = mgr.playlist_keys() if mgr != null else []
	var sig := _playlist_sig(keys)
	# 内容没变且池已就绪才走复用；池未建（首次打开当帧 PlScroll 尚未布局，建池失败
	# 走 deferred 重试）时必须放行，否则重试被这里挡死，面板永远空白
	if sig == _pl_last_sig and _vlist.row_stride > 0.0:
		# 内容没变：行节点全部复用，只同步高亮 + 窗口
		_refresh_playlist_highlight()
		_sync_row_window()
		return
	_pl_last_sig = sig
	if not _vlist.ensure():
		# 行高还没量出来（首帧未布局），下一帧再试
		_rebuild_playlist_list.call_deferred()
		return
	_playlist_total = keys.size()
	_pl_list.total_count = keys.size()
	%PlEmpty.visible = keys.is_empty()
	_sync_row_window(true)

## 列表本体变化（切随机/顺序重排、外部增删）→ 强制重绑池行内容 + 同步模式显示
func _on_playlist_list_changed() -> void:
	if not visible:
		return
	_refresh_mode_ui()
	_sync_row_window(true)
	_refresh_playlist_highlight()

## 直连 playlist_index_changed（信号带索引参数，这里不用它，自行读 manager 的当前值）。
## 面板未打开时行池内容仍是旧的，打开时 open() 会全量重绑
func _refresh_playlist_highlight(_changed_index: int = -1) -> void:
	# 面板未打开时行池内容仍是旧的，打开时 open() 会全量重绑
	if not visible:
		return
	var mgr := ServiceHub.playback
	var cur: int = mgr.playlist_index if mgr != null else -1
	# 只遍历真在显示的槽位：pool 里含已解绑但仍在树上（平移出视口）的行
	for item in _vlist.bound_nodes():
		# 行内容没变，只切高亮；走 setup_with 会触发 set_scroll_text 重新测宽
		var is_cur: bool = item.index == cur
		item.is_current = is_cur
		if item.button_pressed != is_cur:
			item.set_pressed_no_signal(is_cur)
	# 切歌信号直达这里：空闲状态下立即跟随新歌（内部自检空闲/拖拽/可见性），
	# 不空闲则由 _process 的周期检查兜底
	_follow_current_song_if_needed()

# ── 行操作回调 ────────────────────────────────────────

## 注意：下面是 PlaylistItem 信号的回调。immediate 重建会 queue_free「正在处理
## 输入事件的那个节点」，其后续语句访问已释放的 self 而崩溃，故一律 call_deferred。
func _on_pl_remove(idx: int) -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.remove_from_playlist(idx)
	_rebuild_playlist_list.call_deferred()

func _on_pl_move(from_idx: int, to_idx: int) -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.move_in_playlist(from_idx, to_idx)
	_rebuild_playlist_list.call_deferred()

func _on_pl_activated(idx: int) -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.play_playlist_index(idx)
	_rebuild_playlist_list.call_deferred()

func _on_pl_add_fav_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	# 列表 key 即规范键（folder_name）= 收藏夹条目 id，直接上报，无需水合 MidiData
	var ids: Array = []
	for k in mgr.playlist_keys():
		if not k.is_empty():
			ids.append(k)
	if ids.is_empty():
		return
	favorite_requested.emit(ids)

func _on_pl_clear_pressed() -> void:
	var mgr := ServiceHub.playback
	if mgr != null:
		mgr.clear_playlist()
	_rebuild_playlist_list()

# ── 收藏夹下拉 ────────────────────────────────────────

## 收藏夹下拉：首项为「未选择歌单」
func _rebuild_fav_select() -> void:
	%FavSelectBtn.clear()
	%FavSelectBtn.add_item("未选择歌单")
	%FavSelectBtn.set_item_metadata(0, "")
	var fav_mgr := ServiceHub.favorite
	if fav_mgr != null:
		for f in fav_mgr.favorites:
			%FavSelectBtn.add_item(f.name)
			var item_idx: int = %FavSelectBtn.item_count - 1
			# 收藏夹名为数据，不参与自动翻译
			%FavSelectBtn.set_item_auto_translate_mode(item_idx, Control.AUTO_TRANSLATE_MODE_DISABLED)
			%FavSelectBtn.set_item_metadata(item_idx, f.id)
	# 恢复当前选择
	var src := String(MidiCore.GetSourceFavId())
	if src.is_empty():
		%FavSelectBtn.select(0)
		return
	for i in %FavSelectBtn.item_count:
		if str(%FavSelectBtn.get_item_metadata(i)) == src:
			%FavSelectBtn.select(i)
			return
	# 源歌单已被删除：下拉会停在「未选择歌单」，同步解除关联，避免显示与状态不一致
	MidiCore.SetSourceFavId("")
	%FavSelectBtn.select(0)

## 收藏夹 → 规范键数组（收藏夹按 chart_id/chart_key 存储，与列表 key 同源）
func _keys_of_favorite(fav_id: String) -> Array:
	var fav_mgr := ServiceHub.favorite
	if fav_mgr == null:
		return []
	var out: Array = []
	for m in fav_mgr.get_midis_of_favorite(fav_id):
		out.append(fav_mgr.chart_id_of(m))
	return out

func _on_fav_select_selected(idx: int) -> void:
	var fav_id := str(%FavSelectBtn.get_item_metadata(idx))
	var mgr := ServiceHub.playback
	if mgr == null:
		return
	if fav_id.is_empty():
		# 「未选择歌单」：只解除关联，不动列表内容
		MidiCore.SetSourceFavId("")
		return
	# 选中收藏夹 = 用它整表替换当前播放列表（空收藏夹即替换为空列表）
	# 直接用 keys 开会话，免去把整表水合成 MidiData（省内存）
	var keys := _keys_of_favorite(fav_id)
	MidiCore.SetSourceFavId(fav_id)
	# 选歌单是「要记住」的会话（persist=true）；播完由 EndOfSequence 推进到下一首
	mgr.start_session_keys(keys, 0)
	if not keys.is_empty():
		mgr.play_playlist_index(0)
	_rebuild_fav_select()
	_rebuild_playlist_list()

# ── 用户滚动跟踪 ──────────────────────────────────────

func _on_pl_scroll_gui_input(event: InputEvent) -> void:
	# 只把「按下去」类操作当作用户滚动（悬停/划过不算），否则跟随永远不会触发。
	# 用户按下即打断跟随动画，避免和手抢滚动条
	if event is InputEventMouseButton:
		_last_user_scroll_ms = Time.get_ticks_msec()
		if (event as InputEventMouseButton).pressed:
			_kill_follow_tween()
	elif event is InputEventScreenTouch:
		_last_user_scroll_ms = Time.get_ticks_msec()
		if (event as InputEventScreenTouch).pressed:
			_kill_follow_tween()

## 停掉所有播放列表项的拖动状态：隐藏后它们仍可能收到残留的鼠标事件
func _stop_all_dragging() -> void:
	# 取消原生拖拽会话（含惯性），防止面板隐藏后仍跟着指针滚动
	_pl_scroll.set_v_scroll(_pl_scroll.scroll_vertical)
	_pl_list.end_handle_drag()   # 拖拽状态在列表上，面板收起时一并收尾
	if _vlist == null:
		return
	# 遍历整个池：正在被拖动的行可能刚好在收起前滚出窗口而解绑
	for item in _vlist.pool:
		item.cancel_drag()
