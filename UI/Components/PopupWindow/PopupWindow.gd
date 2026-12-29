extends PopupPanel

class_name PopupWindow

static var instance: PopupWindow

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")
const ReplayLauncherLib := preload("res://Game/ReplayLauncher.gd")
const ScoreReportDialogScene := preload("res://UI/Components/PopupWindow/ScoreReportDialog.tscn")

## 弹窗样式盒缓存：同主题下所有控件共享，降低打开弹窗时的分配与内存占用
var _style_cache: Dictionary = {}
var _style_cache_sig: String = ""

signal window_close
## 详情页点了下载（宿主决定是否真的开始下载）
signal chart_download_requested(item: Dictionary)
## 详情页的在线赞踩计数变化（宿主据此刷新商店卡片）
signal chart_reaction_changed(midi_hash: String, like_count: int, dislike_count: int)
## 成绩详情页举报请求（确认填写原因后发出；record 附带 _report_reason；宿主接入服务端举报接口）
signal score_report_requested(record: Dictionary)
## 成绩详情页查看回放请求（宿主接入回放数据 / 播放器）
signal score_replay_requested(record: Dictionary)
## 成绩详情页查看个人信息请求（宿主跳转到玩家资料页）
signal score_profile_requested(record: Dictionary)
## 成绩详情页查看谱面请求（宿主打开对应谱面详情）
signal score_chart_requested(record: Dictionary)

## 成绩详情页回放元数据请求代次：每次打开/关闭详情递增，丢弃过期异步结果
var _score_detail_meta_gen: int = 0
## 成绩详情回放统计加载器（与回放播放共用统计缓存）
var _replay_stats_launcher = null
## 举报确认弹窗（第二层弹窗，挂载在 Window 下覆盖内容）
var _report_dialog: Control = null
## 等待举报确认的成绩记录
var _report_record: Dictionary = {}

var _confirm: bool = false
## 更新提示弹窗的选择结果："download" / "ignore" / "later"
var _update_prompt_result: String = "later"
## 窗口内遮罩（场景里的 %WindowDim）：面板外的暗化与点击都由它承担
var _dim: ColorRect = null

## 窗口弹出动画时长（秒，与 _window_popup_animate 中 animate_offset_scale 的 duration 一致）
## ParticleAdjust 等子脚本不需要此常量，仅在 PopupWindow 内使用；show_particle_adjust 用它等待动画完成
const _POPUP_ANIM_DURATION: float = 0.4

const _WINDOW_SIZE: Array[Vector2] = [
	Vector2(850, 600),
	Vector2(1500, 700),
	Vector2(950, 850),
	Vector2(1300, 840),
	Vector2(1320, 860),
	Vector2(1040, 760)
	]

## 收藏夹列表项（与快捷菜单同一套视觉）
const FAVOR_ITEM_SCENE := preload("res://UI/Components/ShortCutMenu/favorListItem.tscn")

## 默认入场：从中心稍稍放大（不需要指定来源位置时的通用表现）
const _ENTRY_SCALE := Vector2(0.9, 0.9)
## 窗口内自带遮罩的不透明度（与原 Main 的 %PopupWindowShader 一致）
const _DIM_ALPHA := 0.72
## 面板四周留给阴影的边距（与 %WindowBG 在场景里的 offset 一致）
const _SHADOW_MARGIN := 20.0
## 弹窗距离屏幕边缘的最小安全边距
const _SCREEN_EDGE_MARGIN := 8.0

## 各页标题。标题栏由窗口本身提供，页面里不再各写一份。
const PAGE_TITLES := {
	0: "提示",
	1: "延迟校准",
	2: "音符皮肤",
	3: "判定特效",
	4: "背景图片",
	5: "键盘模式",
	6: "音符下落",
	7: "资源存储位置",
	8: "存储目录冲突",
	9: "选择收藏夹",
	10: "谱面详情",
	11: "成绩详情",
	12: "发现新版本",
}

## 窗口标题记录：区分界面词条模板与数据标题，语言切换时只重算界面词条
enum WindowTitleMode { RAW_KEY, DATA }
var _window_title_mode: WindowTitleMode = WindowTitleMode.RAW_KEY
var _window_title_template: String = ""
var _window_title_args: Array = []
var _message_template: String = ""
var _message_args: Array = []

## title 为空时取 PAGE_TITLES；closable=false 时隐藏右上角关闭按钮（强制提示不给绕过入口）
## from_rect：全局矩形，给了就从那里飞出（卡片详情）；默认从中心放大
## window_title_is_data=true 时 window_title 是歌曲/谱面等数据标题，原样显示不翻译
## window_title_args：界面词条模板的格式化参数（参数本身不翻译）
func _pop_up_window(page: int = 0, window_title: String = "", closable: bool = true,
		from_rect: Rect2 = Rect2(), window_title_is_data: bool = false,
		window_title_args: Array = []) -> void:
	_entry_rect = from_rect
	# 每次开新页前无条件解除模态：exclusive 只在 show_message(force=true) 期间为 true，
	# 由那个协程自己复位。一旦协程在 await window_close 处被丢弃（节点释放、切场景、
	# 信号没等到），复位语句就永远不执行，之后所有弹窗点外部都关不掉 = 玩家没法中止操作。
	# 这里按"打开即恢复可取消"兜底，force 页在 popup 前再置 true。
	exclusive = false
	# 重开时清掉上一次的关闭中状态：关闭动画可能被新动画顶掉，finished 不会触发
	_closing = false
	%CloseBtn.visible = closable
	# 先切页再设标题：切页会触发 tab_changed 把标题重置成本页默认标题
	%Tabs.current_tab = page
	if window_title_is_data and not window_title.is_empty():
		_set_window_title_data(window_title)
	else:
		var title_template: String = window_title if not window_title.is_empty() else String(PAGE_TITLES.get(page, ""))
		_set_window_title_key(title_template, window_title_args)
	var panel_size: Vector2
	if page in [2, 3, 4, 5]:
		panel_size = _WINDOW_SIZE[1]
	elif page in [6]:
		panel_size = _WINDOW_SIZE[2]
	elif page == 10:
		panel_size = _WINDOW_SIZE[3]
	elif page == 11:
		panel_size = _WINDOW_SIZE[4]
	elif page == 12:
		panel_size = _WINDOW_SIZE[5]
	else:
		panel_size = _WINDOW_SIZE[0]
	# 清掉上一次关闭动画留下的变换，新一次入场由 _window_popup_animate 重新给起点
	%WindowBG.offset_transform_position = Vector2.ZERO
	%WindowBG.offset_transform_scale = Vector2.ONE
	%Window.custom_minimum_size = panel_size
	_layout_fullscreen_window()
	await get_tree().process_frame
	# await get_tree().create_timer(0.1).timeout
	popup()
	# popup() 会按 initial_position 重算位置，落地后再摆一次
	_layout_fullscreen_window()
	_apply_popup_tree_theme()
	call_deferred(&"_focus_current_page")

## 窗口铺满主视口，面板在窗口内居中。
## 注意：Popup 会把自己的 Control 子节点强制铺满窗口（wrap_controls / _update_child_rects），
## 所以定位放在 %Window 的下一层 %WindowBG 上，而不是 %Window。
func _layout_fullscreen_window() -> void:
	var screen := _screen_size()
	size = Vector2i(screen)
	position = Vector2i.ZERO
	wrap_controls = false
	var panel_size: Vector2 = %Window.custom_minimum_size
	# 限制面板（含阴影边距）不超过当前画面，避免大倍率下上下/左右超出屏幕
	var edge_limit := Vector2(
		maxf(screen.x - (_SCREEN_EDGE_MARGIN + _SHADOW_MARGIN) * 2.0, 120.0),
		maxf(screen.y - (_SCREEN_EDGE_MARGIN + _SHADOW_MARGIN) * 2.0, 120.0))
	panel_size = Vector2(minf(panel_size.x, edge_limit.x), minf(panel_size.y, edge_limit.y))
	%Window.custom_minimum_size = panel_size
	%WindowBG.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	# 先设尺寸再设位置：尺寸变化会按 grow 方向反推位置，先定位会被尺寸变化带偏
	%WindowBG.size = panel_size + Vector2(_SHADOW_MARGIN, _SHADOW_MARGIN) * 2.0
	# %WindowBG 的坐标相对 %Window，而 %Window 的 rect 由 Popup 管着、起点不一定是 0
	%WindowBG.position = ((screen - panel_size) * 0.5).floor() \
		- Vector2(_SHADOW_MARGIN, _SHADOW_MARGIN) - %Window.position
	%WindowBG.offset_transform_enabled = true

func _screen_size() -> Vector2:
	# 取主界面的逻辑尺寸，与卡片 get_global_rect() 等节点全局坐标处于同一坐标系
	var main := GlobalNodes.main
	if main != null and is_instance_valid(main) and main.size.x > 1.0 and main.size.y > 1.0:
		return main.size
	return get_tree().root.get_visible_rect().size

## 窗口级设置：铺满主视口、遮罩接管面板外点击、Esc 由自己处理
func _setup_fullscreen_layer() -> void:
	initial_position = Window.WINDOW_INITIAL_POSITION_ABSOLUTE
	# Popup 默认在 ui_cancel / 点窗口外时直接 hide()，窗口已不可见，退场动画等于没播；
	# 关掉后由 _input 与 WindowDim 统一走 _request_close()
	popup_window = false
	# %Window 只是个铺满窗口的布局壳，默认 mouse_filter=STOP 会吃掉面板外的点击
	%Window.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dim = %WindowDim
	_dim.color = Color(0, 0, 0, _DIM_ALPHA)
	_dim.gui_input.connect(_on_dim_input)

## 点击面板外关闭（exclusive 时不可跳过）
func _on_dim_input(event: InputEvent) -> void:
	if exclusive:
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		_request_close()

## 关闭中标志：退场动画播放期间挡住重复触发
var _closing := false

## 统一关闭入口：先播退场动画，播完再真正 hide()。
## 直接 hide() 的话窗口在 popup_hide 时已经不可见，退场动画看不到。
func _request_close() -> void:
	if not visible or _closing:
		return
	_close_report_dialog()
	_score_detail_meta_gen += 1
	_closing = true
	var tween := _window_popup_animate(false)
	if tween == null:
		hide()
		return
	tween.finished.connect(hide, CONNECT_ONE_SHOT)

## 入场来源矩形（全局坐标），Rect2() 表示从中心放大
var _entry_rect := Rect2()


## 键盘 / 手柄打开时把焦点放进页面：提示页落在确认按钮，其它页落在页面里第一个可聚焦控件。
## 鼠标 / 触摸打开时不动焦点，避免触摸操作冒出焦点描边。
func _focus_current_page(force: bool = false) -> void:
	if not FocusMGR or not visible:
		return
	if not force and not FocusMGR.is_keyboard_mode():
		return
	var page: Node = %Tabs.get_current_tab_control()
	if page == null:
		return
	var target: Control = null
	if %Tabs.current_tab == 0 and %MessageConfirmBtn.is_visible_in_tree():
		target = %MessageConfirmBtn
	elif %Tabs.current_tab == 12:
		target = %UpdatePromptPage.get_primary_button()
	if target == null:
		target = FocusMGR.first_focusable_in(page)
	if target != null:
		target.grab_focus()

## 弹窗是独立窗口，主窗口的焦点路由收不到这里的按键；
## 页内还没有控件持有焦点时，第一次按方向键 / Tab 就把焦点放进当前页
func _input(event: InputEvent) -> void:
	if not visible:
		return
	# 举报确认弹窗打开时 Esc 只关闭该弹窗，不关闭整个成绩详情弹窗
	if _report_dialog != null and is_instance_valid(_report_dialog) and _report_dialog.is_open():
		return
	# 页内控件（如按键录入）先消费的话不抢
	if get_viewport().is_input_handled():
		return
	# Esc / 返回键：走统一关闭路径，才能和按钮关闭一样有退场动画
	if event.is_action_pressed(&"ui_cancel", true, true):
		_request_close()
		get_viewport().set_input_as_handled()
		return
	if get_viewport().gui_get_focus_owner() != null:
		return
	if not (event is InputEventKey or event is InputEventJoypadButton or event is InputEventJoypadMotion):
		return
	for action in [&"ui_up", &"ui_down", &"ui_left", &"ui_right", &"ui_focus_next", &"ui_focus_prev"]:
		if event.is_action_pressed(action, true, true):
			_focus_current_page(true)
			get_viewport().set_input_as_handled()
			return

func _ready() -> void:
	instance = self
	_setup_fullscreen_layer()
	# 标题与消息文本均由代码产出最终译文，关闭自动翻译避免二次翻译
	%WindowTitle.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%MessageText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	set_window_title(PAGE_TITLES.get(%Tabs.current_tab, ""))
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	# 默认窗口按钮
	%MessageCancelBtn.pressed.connect(_on_cancel_pressed)
	%MessageConfirmBtn.pressed.connect(_on_confirm_pressed)
	# 更新提示页操作结果转成关闭弹窗前的返回值
	%UpdatePromptPage.download_requested.connect(func() -> void:
		_update_prompt_result = "download"
		_request_close()
	)
	%UpdatePromptPage.ignore_requested.connect(func() -> void:
		_update_prompt_result = "ignore"
		_request_close()
	)
	%UpdatePromptPage.dismiss_requested.connect(func() -> void:
		_update_prompt_result = "later"
		_request_close()
	)
	# 标题栏关闭按钮：等同于取消，各页结果值由各自脚本的默认值决定（未选择即取消）
	%CloseBtn.pressed.connect(_request_close)
	# DelayAdjust 校准完成 → 隐藏窗口（→ popup_hide → 退出动画 → window_close）
	%DelayAdjust.finish_requested.connect(_request_close)
	# StorageLocationAdjust 确认/取消 → 隐藏窗口（必须关闭整个弹窗，不能只隐藏 tab 页）
	%StorageLocationAdjust.finish_requested.connect(_request_close)
	# StorageConflictAdjust 选择 → 隐藏窗口
	%StorageConflictAdjust.finish_requested.connect(_request_close)
	# 判定类型切换时页面把判定类型回传给窗口，标题栏始终只有一处来源
	%ParticleAdjust.title_changed.connect(_on_particle_judge_changed)
	# 页面之间直接跳转（例如存储路径校验失败后切回列表）时标题跟随页签
	%Tabs.tab_changed.connect(_on_tab_changed)
	# 详情页的下载请求转给宿主
	%ChartDetailPage.download_requested.connect(func(item: Dictionary) -> void:
		chart_download_requested.emit(item)
	)
	# 赞踩计数变化转给宿主（详情页是共用组件，宿主才知道自己列表里有哪些条目）
	%ChartDetailPage.reaction_changed.connect(
		func(midi_hash: String, like_count: int, dislike_count: int) -> void:
			chart_reaction_changed.emit(midi_hash, like_count, dislike_count)
	)
	# 成绩详情页操作请求：宿主连接对应信号时转发，否则由页面提示接口暂未接入
	%ScoreDetailPage.report_requested.connect(_on_score_report_requested)
	%ScoreDetailPage.replay_requested.connect(_on_score_replay_requested)
	%ScoreDetailPage.profile_requested.connect(_on_score_profile_requested)
	%ScoreDetailPage.chart_requested.connect(_on_score_chart_requested)
	# 谱面详情页从成绩切换回来时发起的请求
	%ChartDetailPage.score_requested.connect(_on_chart_score_requested)

	# 监听内置 popup 生命周期信号
	about_to_popup.connect(func() -> void: _window_popup_animate(true))
	# 任何路径的 hide() 都会到这里：收尾、复位状态并通知调用方
	popup_hide.connect(func() -> void:
		# 任何关闭路径都把模态解除（force 提示的协程可能已被丢弃，不能指望它复位）
		exclusive = false
		%DelayAdjust.stop_calibration()
		%ParticleAdjust.stop_preview()
		%KBModeAdjust._cancel_recording()
		%FallingAdjust.stop_preview()
		_score_detail_meta_gen += 1
		_close_report_dialog()
		# 退场动画已在 _request_close 播过；这里只收尾并通知调用方
		_closing = false
		_dim.visible = false
		window_close.emit()
	)

	# 记录原始最小尺寸，供尺寸归一使用
	_capture_orig_min_sizes(self)
	# 注册主题应用者并首次着色
	if ThemeMGR:
		ThemeMGR.register_theme_applier(self)
		apply_theme()

## 设置界面词条标题（raw key，按当前语言翻译并可随语言切换刷新）
func set_window_title(text: String) -> void:
	_set_window_title_key(text, [])

## 设置数据标题（歌曲/谱面等名称，原样显示不翻译）
func set_window_title_data(text: String) -> void:
	_set_window_title_data(text)

func _set_window_title_key(template: String, args: Array = []) -> void:
	_window_title_mode = WindowTitleMode.RAW_KEY
	_window_title_template = template
	_window_title_args = args.duplicate()
	_display_window_title(I18n.fmt(template, _window_title_args))

func _set_window_title_data(text: String) -> void:
	_window_title_mode = WindowTitleMode.DATA
	_window_title_template = text
	_window_title_args = []
	_display_window_title(text)

func _display_window_title(text: String) -> void:
	%WindowTitle.text = text

func _on_particle_judge_changed(judge_type: String) -> void:
	# 粒子页未显示时忽略判定类型回传，避免覆盖其它页标题
	if %Tabs.current_tab != 3:
		return
	_set_window_title_key("%s 特效设定", [judge_type])

func _on_language_changed(_language_index: int) -> void:
	if _window_title_mode == WindowTitleMode.RAW_KEY:
		_display_window_title(I18n.fmt(_window_title_template, _window_title_args))
	if visible and %Tabs.current_tab == 0 and not _message_template.is_empty():
		%MessageText.text = I18n.fmt(_message_template, _message_args)

func _on_tab_changed(tab: int) -> void:
	set_window_title(PAGE_TITLES.get(tab, ""))
	_apply_popup_tree_theme()
	call_deferred(&"_focus_current_page")

## 应用主题色（由 ThemeManager 广播调用 + _ready 首次自调）
func apply_theme() -> void:
	var light := GlassStyle.is_light()
	# 窗体：无边框毛玻璃面板（半透明填充 + 1px 浅描边 + 柔和阴影）
	var sb: StyleBoxFlat = (%WindowBG as Panel).get_theme_stylebox("panel")
	sb.bg_color = Color(1, 1, 1, 0.80) if light else Color(0.031, 0.035, 0.051, 0.86)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.16)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(0, 0, 0, 0.22) if light else Color(0, 0, 0, 0.45)
	sb.shadow_size = 20
	# 顶部强调线与标题栏分隔线
	(%Accent as Panel).get_theme_stylebox("panel").bg_color = GlassStyle.accent_fill("violet")
	(%HeaderLine as Panel).get_theme_stylebox("panel").bg_color = \
		Color(1, 1, 1, 0.12) if not light else Color(0.05, 0.06, 0.1, 0.14)
	_apply_popup_tree_theme()

## 当前主题/强调色签名：弹窗遍历按签名缓存，避免每次打开或切页重复创建样式盒
func _popup_style_sig() -> String:
	var appearance := "light" if GlassStyle.is_light() else "dark"
	return "%s|%s" % [appearance, GlassStyle.accent_fill("violet").to_html()]

## 记录弹窗内控件的原始 custom_minimum_size（只记一次，供尺寸归一使用）
func _capture_orig_min_sizes(node: Node) -> void:
	for child in node.get_children():
		if child is Control:
			var ctrl := child as Control
			if not ctrl.has_meta("_sg_orig_min"):
				ctrl.set_meta("_sg_orig_min", ctrl.custom_minimum_size)
		_capture_orig_min_sizes(child)

## 遍历弹窗内控件，统一字体、尺寸与玻璃样式（只处理当前页签，按主题签名缓存）
func _apply_popup_tree_theme() -> void:
	if not is_inside_tree():
		return
	var sig := _popup_style_sig()
	if sig != _style_cache_sig:
		_style_cache_sig = sig
		_style_cache.clear()
	_apply_popup_controls(self, sig)

func _apply_popup_controls(root: Node, sig: String) -> void:
	for child in root.get_children():
		if child is TabContainer:
			var tc := child as TabContainer
			_style_popup_control(tc, sig)
			var current := tc.get_current_tab_control()
			if current != null:
				_style_popup_control(current as Control, sig)
				_apply_popup_controls(current, sig)
			continue
		if child is Control:
			_style_popup_control(child as Control, sig)
		_apply_popup_controls(child, sig)

func _style_popup_control(node: Control, sig: String) -> void:
	if String(node.get_meta("_sg_style_sig", "")) == sig:
		return
	node.set_meta("_sg_style_sig", sig)
	var light := GlassStyle.is_light()
	if node == %WindowBG:
		_normalize_control_font(node, "title", 24)
		return
	# 1) 字体与字号归一
	if node == %WindowTitle:
		_normalize_control_font(node, "title", 24)
	elif node is RichTextLabel:
		_normalize_rich_text(node as RichTextLabel)
	elif node is Label:
		_normalize_control_font(node, "regular", -1)
	elif node is OptionButton:
		_normalize_control_font(node, "medium", -1)
		_style_option_button(node as OptionButton, light)
	elif node is LineEdit:
		_normalize_control_font(node, "medium", -1)
		_style_line_edit(node as LineEdit, light)
	elif node is BaseButton:
		_normalize_control_font(node, "medium", -1)
		_style_popup_button(node as BaseButton, light)
	# 2) 面板/卡片玻璃填充
	if node == %WindowBG:
		return
	if node is Panel or node is PanelContainer:
		_style_popup_panel(node, light)
	# 3) 控件尺寸归一
	_normalize_control_size(node)

## 记录原始字号到 meta，按原字号映射到统一层级，避免主题刷新时反复缩小
func _normalize_control_font(node: Control, kind: String, forced_size: int) -> void:
	var orig := 0
	if node.has_meta("_sg_orig_fs"):
		orig = int(node.get_meta("_sg_orig_fs"))
	else:
		orig = node.get_theme_font_size("font_size")
		node.set_meta("_sg_orig_fs", orig)
	var target := forced_size
	if target <= 0:
		target = _map_font_size(orig, node is Label)
	if node is Label:
		GlassStyle.apply_font(node, "label" if orig <= 15 else kind, target)
	else:
		GlassStyle.apply_font(node, kind, target)

func _normalize_rich_text(node: RichTextLabel) -> void:
	var orig := 18
	if node.has_meta("_sg_orig_fs"):
		orig = int(node.get_meta("_sg_orig_fs"))
	else:
		orig = node.get_theme_font_size("normal_font_size")
		node.set_meta("_sg_orig_fs", orig)
	var target := clampi(int(round(orig * 0.8)), 15, 19)
	node.add_theme_font_override("normal_font", GlassStyle.font("regular", target))
	node.add_theme_font_size_override("normal_font_size", target)

func _map_font_size(orig: int, is_label: bool) -> int:
	if is_label:
		if orig >= 30:
			return 22
		if orig >= 24:
			return 19
		if orig >= 20:
			return 18
		if orig >= 16:
			return orig
		return maxi(orig, 13)
	if orig >= 30:
		return 20
	if orig >= 24:
		return 18
	if orig >= 18:
		return mini(orig, 20)
	return maxi(orig, 16)

## 控件尺寸归一：限制过大的按钮/输入框/取色器尺寸
func _normalize_control_size(node: Control) -> void:
	var orig: Vector2
	if node.has_meta("_sg_orig_min"):
		orig = node.get_meta("_sg_orig_min")
	else:
		orig = node.custom_minimum_size
		node.set_meta("_sg_orig_min", orig)
	if orig == Vector2.ZERO:
		if node is OptionButton or node is LineEdit:
			node.custom_minimum_size = Vector2(0, 44)
		elif node is Button and not (node is CheckBox or node is CheckButton):
			node.custom_minimum_size = Vector2(0, 44)
		return
	var out := orig
	if node == %CloseBtn:
		out = Vector2(44, 44)
	elif node == %KBModeAdjustAddBtn:
		out = Vector2(56, 56)
	elif node is ColorPickerButton:
		var picker_min := Vector2(56.0, 48.0)
		out = Vector2(maxf(minf(orig.x, 56.0), picker_min.x) if orig.x > 0.0 else picker_min.x,
			maxf(minf(orig.y, 48.0), picker_min.y) if orig.y > 0.0 else picker_min.y)
	elif node is KeySequenceItem:
		out = Vector2(minf(orig.x, 120.0), minf(orig.y, 56.0))
	elif node is CheckBox or node is CheckButton:
		if orig.x == 60.0 and orig.y == 60.0:
			out = Vector2(44, 44)
		elif orig.y > 40.0:
			out = Vector2(orig.x, 40.0)
	elif node is BaseButton:
		var y := orig.y
		if y <= 0.0:
			y = 44.0
		elif y > 48.0:
			y = 48.0
		out = Vector2(orig.x, y)
	elif node is OptionButton or node is LineEdit:
		var y2 := orig.y
		if y2 <= 0.0:
			y2 = 44.0
		elif y2 > 46.0:
			y2 = 44.0
		out = Vector2(orig.x, y2)
	node.custom_minimum_size = out

## 面板/卡片玻璃填充：跳过装饰细线与无底色的空样式盒
func _style_popup_panel(node: Control, light: bool) -> void:
	var node_name := String(node.name)
	if node_name in ["WindowBG", "Accent", "HeaderLine", "CenterLine", "AdjustLine", "ShadowLine", "Divider", "CdDivider", "InsertPlace", "FallingLine", "Line"]:
		return
	if node_name.contains("Line") or node_name.contains("Divider"):
		return
	# 只处理场景内本地覆写的面板，避免改动共享 Theme 资源（如 PanelSunken）
	if node.theme_type_variation != &"" or not node.has_theme_stylebox_override("panel"):
		return
	var raw: StyleBox = node.get_theme_stylebox("panel")
	if not (raw is StyleBoxFlat):
		return
	var sb := raw as StyleBoxFlat
	var node_min_size := node.custom_minimum_size
	if (node_min_size.x > 0.0 and node_min_size.x <= 8.0) or (node_min_size.y > 0.0 and node_min_size.y <= 8.0):
		return
	if sb.bg_color.a <= 0.001 and sb.border_width_left == 0 and sb.border_width_top == 0:
		return
	sb.bg_color = Color(1, 1, 1, 0.55) if light else Color(0.031, 0.035, 0.051, 0.52)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.16) if light else Color(1, 1, 1, 0.16)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	if sb.shadow_size > 0:
		sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.35)

func _glass_input_box(light: bool, focused: bool = false) -> StyleBoxFlat:
	var key := "input:%s:%s" % [light, focused]
	if _style_cache.has(key):
		return _style_cache[key]
	var sb := GlassStyle.input_box("focus" if focused else "normal")
	_style_cache[key] = sb
	return sb

func _style_line_edit(edit: LineEdit, light: bool) -> void:
	edit.add_theme_stylebox_override("normal", _glass_input_box(light, false))
	edit.add_theme_stylebox_override("focus", _glass_input_box(light, true))
	edit.add_theme_stylebox_override("read_only", _glass_input_box(light, false))
	var primary := GlassStyle.text_primary()
	edit.add_theme_color_override("font_color", primary)
	edit.add_theme_color_override("font_uneditable_color",
		Color(primary.r, primary.g, primary.b, 0.55))
	edit.add_theme_color_override("font_placeholder_color", GlassStyle.text_dim())
	edit.add_theme_color_override("caret_color", GlassStyle.accent_text("violet"))
	edit.add_theme_color_override("selection_color",
		Color(GlassStyle.accent_fill("violet"), 0.28))

func _style_option_button(opt: OptionButton, light: bool) -> void:
	var normal := _glass_input_box(light, false)
	var hover := _glass_option_box(light, "hover")
	var pressed := _glass_option_box(light, "pressed")
	var focus := _glass_input_box(light, true)
	opt.add_theme_stylebox_override("normal", normal)
	opt.add_theme_stylebox_override("hover", hover)
	opt.add_theme_stylebox_override("pressed", pressed)
	opt.add_theme_stylebox_override("focus", focus)
	var primary := GlassStyle.text_primary()
	opt.add_theme_color_override("font_color", primary)
	opt.add_theme_color_override("font_hover_color", primary)
	opt.add_theme_color_override("font_pressed_color", primary)
	opt.add_theme_color_override("font_hover_pressed_color", primary)
	opt.add_theme_color_override("font_focus_color", primary)
	opt.add_theme_color_override("font_disabled_color", GlassStyle.text_dim())

func _style_popup_button(btn: BaseButton, light: bool) -> void:
	if btn is ColorPickerButton:
		_style_popup_color_picker(btn as ColorPickerButton, light)
		return
	if btn is CheckBox or btn is CheckButton:
		var primary := GlassStyle.text_primary()
		btn.add_theme_color_override("font_color", primary)
		btn.add_theme_color_override("font_hover_color", primary)
		btn.add_theme_color_override("font_pressed_color", primary)
		btn.add_theme_color_override("font_focus_color", primary)
		btn.add_theme_color_override("font_hover_pressed_color", primary)
		return
	var button := btn as Button
	if button == null:
		return
	var variation := String(button.theme_type_variation)
	if button == %KBModeAdjustAddBtn or variation == "ButtonPrimary":
		GlassStyle.apply_violet_button(button)
		return
	if variation.begins_with("ButtonDownload"):
		return
	var accent := GlassStyle.accent_fill("violet")
	if button.toggle_mode:
		var normal := _glass_button_box(light, false)
		var hover := _glass_button_box(light, true)
		var pressed := _toggle_pressed_box(light, false)
		var hover_pressed := _toggle_pressed_box(light, true)
		var focus := _accent_focus_box()
		button.flat = false
		button.add_theme_stylebox_override("normal", normal)
		button.add_theme_stylebox_override("hover", hover)
		button.add_theme_stylebox_override("pressed", pressed)
		button.add_theme_stylebox_override("hover_pressed", hover_pressed)
		button.add_theme_stylebox_override("focus", focus)
		var primary := GlassStyle.text_primary()
		for key in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			button.add_theme_color_override(key, primary)
		button.add_theme_color_override("icon_normal_color", primary)
		button.add_theme_color_override("icon_hover_color", accent)
		button.add_theme_color_override("icon_pressed_color", primary)
		button.add_theme_color_override("icon_focus_color", primary)
	else:
		_apply_popup_ghost_button(button, light)

## 弹窗取色按钮：与设置页取色按钮一致的细描边玻璃方框
func _style_popup_color_picker(btn: ColorPickerButton, light: bool) -> void:
	var normal := _glass_picker_box(light, false)
	var hover := _glass_picker_box(light, true)
	var pressed := _glass_picker_box(light, true)
	var accent := GlassStyle.accent_fill("violet")
	pressed.border_color = accent
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("focus", _glass_input_box(light, true))
	btn.add_theme_stylebox_override("disabled", normal)

func _glass_picker_box(light: bool, hovered: bool) -> StyleBoxFlat:
	var key := "picker:%s:%s" % [light, hovered]
	if _style_cache.has(key):
		return _style_cache[key]
	var accent := GlassStyle.accent_fill("violet")
	var sb := StyleBoxFlat.new()
	sb.draw_center = false
	sb.border_color = accent if hovered else (Color(0.05, 0.06, 0.1, 0.30) if light else Color(1, 1, 1, 0.28))
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 2.0
	sb.content_margin_right = 2.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	_style_cache[key] = sb
	return sb

func _glass_option_box(light: bool, state: String) -> StyleBoxFlat:
	var key := "option:%s:%s" % [light, state]
	if _style_cache.has(key):
		return _style_cache[key]
	var accent := GlassStyle.accent_fill("violet")
	var sb := _glass_input_box(light, false).duplicate() as StyleBoxFlat
	if state == "hover":
		sb.bg_color = Color(1, 1, 1, 0.56) if light else Color(1, 1, 1, 0.11)
		sb.border_color = accent
	else:
		sb.bg_color = Color(accent.r, accent.g, accent.b, 0.18 if light else 0.22)
		sb.border_color = accent
	_style_cache[key] = sb
	return sb

func _glass_button_box(light: bool, hovered: bool) -> StyleBoxFlat:
	var key := "btn:%s:%s" % [light, hovered]
	if _style_cache.has(key):
		return _style_cache[key]
	var sb := StyleBoxFlat.new()
	sb.bg_color = (Color(1, 1, 1, 0.56) if light else Color(1, 1, 1, 0.11)) if hovered else (Color(1, 1, 1, 0.34) if light else Color(1, 1, 1, 0.06))
	var accent := GlassStyle.accent_fill("violet")
	sb.border_color = accent if hovered else (Color(0.05, 0.06, 0.1, 0.18) if light else Color(1, 1, 1, 0.15))
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	_style_cache[key] = sb
	return sb

func _toggle_pressed_box(light: bool, hovered: bool) -> StyleBoxFlat:
	var key := "toggle:%s:%s" % [light, hovered]
	if _style_cache.has(key):
		return _style_cache[key]
	var accent := GlassStyle.accent_fill("violet")
	var sb := _glass_button_box(light, false).duplicate() as StyleBoxFlat
	sb.bg_color = Color(accent.r, accent.g, accent.b, (0.26 if hovered else 0.20) if light else (0.30 if hovered else 0.24))
	sb.border_color = accent
	_style_cache[key] = sb
	return sb

func _accent_focus_box() -> StyleBoxFlat:
	if _style_cache.has("accent_focus"):
		return _style_cache["accent_focus"]
	var accent := GlassStyle.accent_fill("violet")
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	_style_cache["accent_focus"] = focus
	return focus

func _apply_popup_ghost_button(button: Button, light: bool) -> void:
	var accent := GlassStyle.accent_fill("violet")
	var normal := _glass_button_box(light, false)
	var hovered := _glass_button_box(light, true)
	var pressed := _toggle_pressed_box(light, false)
	var focus := _accent_focus_box()
	button.flat = false
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hovered)
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("focus", focus)
	var text := GlassStyle.text_primary()
	button.add_theme_color_override("icon_normal_color", text)
	button.add_theme_color_override("icon_hover_color", accent)
	button.add_theme_color_override("icon_pressed_color", accent)
	button.add_theme_color_override("icon_focus_color", text)
	button.add_theme_color_override("font_color", text)
	button.add_theme_color_override("font_hover_color", accent)
	button.add_theme_color_override("font_focus_color", text)
	button.add_theme_color_override("font_pressed_color", accent)

func _exit_tree() -> void:
	if ThemeMGR:
		ThemeMGR.unregister_theme_applier(self)
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)

func _on_cancel_pressed() -> void:
	_confirm = false
	_request_close()

func _on_confirm_pressed() -> void:
	_confirm = true
	_request_close()

func _window_popup_animate(is_popup: bool) -> Tween:
	if _dim == null:
		return null
	# 同一 id：重复开关时旧动画连同回调一起作废
	var tween := AniMGR.create_managed_tween(self, "popup_anim")
	if tween == null:
		# 没有动画系统时至少保证关闭信号不被吞（调用方可能正在 await window_close）
		if not is_popup:
			window_close.emit()
		return null
	tween.set_ease(Tween.EASE_OUT)
	tween.set_trans(Tween.TRANS_CUBIC)
	tween.set_parallel(true)
	%WindowBG.offset_transform_enabled = true

	# 入场与退场共用同一个起点：有来源矩形就缩回那里，否则原地小幅缩放
	var entry := _entry_transform()
	var entry_pos: Vector2 = entry[0]
	var entry_scale: Vector2 = entry[1]

	if is_popup:
		_confirm = false
		%WindowBG.offset_transform_position = entry_pos
		%WindowBG.offset_transform_scale = entry_scale
		%WindowBG.modulate.a = 0.0
		_dim.visible = true
		_dim.color.a = 0.0
		tween.tween_property(_dim, "color:a", _DIM_ALPHA, 0.3)
		tween.tween_property(%WindowBG, "offset_transform_position", Vector2.ZERO, 0.4)
		tween.tween_property(%WindowBG, "offset_transform_scale", Vector2.ONE, 0.4)
		tween.tween_property(%WindowBG, "modulate:a", 1.0, 0.3)
		return tween

	# 退场：缩回起点并淡出。只缩不淡会像「缩一下然后突然消失」；
	# 用 EASE_OUT 而不是 EASE_IN —— 后者前半程几乎不动，看起来像没缩
	tween.set_ease(Tween.EASE_OUT)
	tween.tween_property(_dim, "color:a", 0.0, 0.25)
	tween.tween_property(%WindowBG, "offset_transform_position", entry_pos, 0.28)
	tween.tween_property(%WindowBG, "offset_transform_scale", entry_scale, 0.28)
	tween.tween_property(%WindowBG, "modulate:a", 0.0, 0.26)
	return tween

## 入场 / 退场起点：有来源矩形就用它的中心与相对尺寸，否则原地缩到 _ENTRY_SCALE
func _entry_transform() -> Array:
	if _entry_rect.size.x > 1.0 and _entry_rect.size.y > 1.0:
		# 位移作用在 %Window 坐标系里，中心点要加上 %Window 自身的偏移
		var panel_center: Vector2 = %Window.position + %WindowBG.position + %WindowBG.size * 0.5
		return [_entry_rect.get_center() - panel_center, _entry_rect.size / %WindowBG.size]
	return [Vector2.ZERO, _ENTRY_SCALE]

func _set_option(options: Array, options_are_data: bool = false):
	%MessageOption.clear()
	var idx: int = 0
	for i in options:
		%MessageOption.add_item(i, idx)
		if options_are_data:
			%MessageOption.set_item_auto_translate_mode(idx, Control.AUTO_TRANSLATE_MODE_DISABLED)
		idx += 1

	%MessageOption.visible = true if idx else false

# ===== 公共 API =====

# 设置默认窗口的选项
func get_selected() -> String:
	return %MessageOption.get_item_text(%MessageOption.get_selected_id())

# 用默认窗口显示消息，要获取确认状态需await
## force=true 时弹窗为强制模态（exclusive）：无法点击外部关闭，只能通过按钮/返回键处理，
## 用于"迁移后必须重启"等不可跳过的提示（这种情况下不显示标题栏的关闭按钮）
## title 留空时标题栏显示"提示"
## message 为界面词条模板（raw key），args 为格式化参数（参数本身按传入内容原样显示）
## options_are_data=true 时选项文本为收藏夹名等数据，原样显示不翻译
func show_message(message: String, cancel_visible: bool = false, options: Array = [], force: bool = false,
		window_title: String = "", args: Array = [], options_are_data: bool = false) -> bool:
	_message_template = message
	_message_args = args.duplicate()
	%MessageText.text = I18n.fmt(message, args)
	%MessageCancelBtn.modulate.a = 0 if not cancel_visible else 1
	_set_option(options, options_are_data)

	_pop_up_window(0, window_title, not force)
	if force:
		exclusive = true  # 模态：点击弹窗外区域不会关闭（popup 失去焦点不隐藏）
	await window_close
	if force:
		exclusive = false
	return _confirm

## 弹出启动更新提示窗口；返回 "download"（前往下载）/ "ignore"（忽略此版本）/ "later"（稍后）
func show_update_prompt(result: Dictionary) -> String:
	_update_prompt_result = "later"
	%UpdatePromptPage.setup(result)
	_pop_up_window(12, "发现新版本", true)
	await window_close
	return _update_prompt_result

# 弹出延迟校准窗口
# 返回 Dictionary: {"delay": 校准/输入的延迟值(ms), "bt_auto_off_performing": 蓝牙自动关闭弹奏模式开关(0/1)}
func show_delay_adjust(current_delay: int = 0) -> Dictionary:
	%DelayAdjust.start_calibration(current_delay)

	_pop_up_window(1)
	await window_close
	# 兜底停止（popup_hide 已会调用，此处再保险一次）
	%DelayAdjust.stop_calibration()
	return %DelayAdjust.get_result()

# 弹出皮肤修改窗口
func show_note_skin_adjust() -> String:
	%NoteSkinAdjust.init_adjust()
	
	_pop_up_window(2)
	await window_close
	# 关闭时持久化皮肤配置（颜色/光效/长条模式等）并触发 FlowArea 重载
	%NoteSkinAdjust.save_config()
	return %NoteSkinAdjust.get_selected_skin()

# 弹出粒子设置窗口
# judge_type: Perfect / Great / Good / Bad，决定编辑哪个判定类型的特效
# 返回 Dictionary 字段见 ParticleAdjust.get_result
func show_particle_adjust(judge_type: String = "Perfect") -> Dictionary:
	%ParticleAdjust.init_adjust(judge_type)
	
	_pop_up_window(3, "%s 特效设定", true, Rect2(), false, [judge_type])
	await get_tree().create_timer(_POPUP_ANIM_DURATION).timeout
	%ParticleAdjust.start_preview()
	await window_close
	%ParticleAdjust.stop_preview()
	return %ParticleAdjust.get_result()

# 弹出图片设置窗口
## view_name: 视图名称（main/store/score/play/track/midi/setting），用于从 ThemeManager 读取当前配置初始化控件
## allow_cover: 是否允许选择"封面"类型（仅 play 视图为 true）
## 返回 Dictionary 字段见 ImageAdjust.get_result
func show_image_adjust(view_name: String = "", allow_cover: bool = false) -> Dictionary:
	%ImageAdjust.init_adjust(view_name, allow_cover)
	
	_pop_up_window(4)
	await window_close
	return %ImageAdjust.get_result()

# 弹出键位设置窗口
## current_keys / current_display_names：由调用方从 pending 配置传入，未传则回退到配置文件
## current_kb_mode / current_gap：键盘模式开关与左右间距；current_alt_*：交替轨道颜色
## current_lane_sep：轨道分隔线开关（0/1，仅键盘模式生效）
## 返回 Dictionary: {"keys": "A,M60,MB2,JB0,JA0+,...", "display_names": "P1,,,...",
##                    "keyboard_mode": 0/1, "keyboard_mode_gap": int,
##                    "alt_color": 0/1, "alt_count": int, "alt_colors": "#rrggbb,...",
##                    "lane_separator": 0/1}
## 关闭即返回当前编辑状态（无取消路径，调用方不应依赖空返回值判断取消）
func show_kb_mode_adjust(current_keys: String = "", current_display_names: String = "",
		current_kb_mode: Variant = 1, current_alt_color: Variant = 1, current_alt_count: Variant = 2,
		current_alt_colors: String = "#ff0000,#0000ff", current_gap: Variant = 0,
		current_lane_sep: Variant = 0) -> Dictionary:
	# 优先使用传入的 pending 值；为空时回退到配置文件（兼容直接调用）
	var keys_str := current_keys if not current_keys.is_empty() else \
		ServiceHub.config.get_string("keyboard_mode_keys", "A,S,D,F,J,K,L,;")
	var names_str := current_display_names if not current_display_names.is_empty() else \
		ServiceHub.config.get_string("keyboard_mode_display_names", "")
	%KBModeAdjust.init_adjust(keys_str, names_str, current_kb_mode, current_alt_color, current_alt_count, current_alt_colors, current_gap, current_lane_sep)
	
	_pop_up_window(5)
	await window_close
	# 兜底取消录入状态（popup_hide 已调用，此处再保险一次）
	%KBModeAdjust._cancel_recording()
	return %KBModeAdjust.get_result()

# 弹出下落模式设置窗口
## 关闭时由 FallingAdjust 内部 save_config 即时写入 ConfigManager 并触发 config_changed
## 返回 Dictionary 字段见 FallingAdjust.get_result（供 SettingList 同步 _pending_config）
func show_falling_adjust() -> Dictionary:
	# 等 _pop_up_window 内部 popup() 完成（弹窗可见）后再初始化并启动下落预览：
	# init_adjust 末尾会 await 一帧后调用 _start_preview_loop，其依赖 is_visible_in_tree() 为真
	await _pop_up_window(6)
	%FallingAdjust.init_adjust()
	await window_close
	# 兜底停止预览（popup_hide 已调用，此处再保险一次）
	%FallingAdjust.stop_preview()
	# 关闭时持久化下落参数并触发 FlowArea 热重载
	%FallingAdjust.save_config()
	return %FallingAdjust.get_result()

# 弹出存储位置设置窗口
## current_path：当前存储路径（为空时弹窗显示 PathHelper.get_storage_root()）
## 返回 Dictionary: {"action": "confirmed"|"cancelled", "path": String}
## 确认后由调用方（SettingList）执行路径校验与迁移
func show_storage_location_adjust(current_path: String = "") -> Dictionary:
	%StorageLocationAdjust.init_adjust(current_path)

	_pop_up_window(7)
	await window_close
	return %StorageLocationAdjust.get_result()

# 弹出存储迁移冲突处理窗口（目标目录已存在游戏数据时，决定听哪一侧）
## merge_dirs: 目标已存在的资源目录；conflict_files: 目标已存在的顶层文件
## 返回 int（StorageConflictAdjust.Choice）：-1=未选择/取消，0=保留目标（合并补缺），1=覆盖目标
func show_storage_conflict_adjust(merge_dirs: Array, conflict_files: Array) -> int:
	%StorageConflictAdjust.init_adjust(merge_dirs, conflict_files)

	_pop_up_window(8)
	await window_close
	return %StorageConflictAdjust.get_result()

# 弹出收藏夹选择窗口
## 选中某个收藏夹后关闭，返回其 id；取消（关闭按钮 / 点遮罩）返回空串
func show_favorite_picker() -> String:
	_favor_result = ""
	_rebuild_favor_list()
	_pop_up_window(9)
	await window_close
	return _favor_result

## 选择结果：空串表示取消
var _favor_result: String = ""

## 重建收藏夹列表（复用快捷菜单的列表项，BROWSE 模式下点击只发 favor_item_clicked）
func _rebuild_favor_list() -> void:
	for child in %FpList.get_children():
		if child != %FpEmpty:
			child.queue_free()
	var fav_mgr := ServiceHub.favorite
	if fav_mgr == null or fav_mgr.favorites.is_empty():
		%FpEmpty.visible = true
		return
	%FpEmpty.visible = false
	for f in fav_mgr.favorites:
		var item := FAVOR_ITEM_SCENE.instantiate()
		%FpList.add_child(item)
		item.setup(f, item.Mode.BROWSE)
		item.favor_item_clicked.connect(_on_favor_item_clicked)

func _on_favor_item_clicked(fav_id: String) -> void:
	_favor_result = fav_id
	_request_close()

# 弹出谱面详情页
## from_rect：卡片在屏幕上的矩形，给了就从卡片位置展开
## from_score_record：从成绩详情跳转时传入的成绩记录，谱面详情页据此显示「查看成绩」切换按钮
func show_chart_detail(item: Dictionary, origin_mode: int = 0, from_rect: Rect2 = Rect2(),
		from_score_record: Dictionary = {}) -> void:
	%ChartDetailPage.setup(item, origin_mode, from_score_record)
	var window_title := str(item.get("title", "")).strip_edges()
	var has_window_title := not window_title.is_empty()
	_pop_up_window(10, window_title if has_window_title else "谱面详情", true, from_rect, has_window_title)
	await window_close

## 当前是否停在谱面详情页
func is_chart_detail_open() -> bool:
	return visible and %Tabs.current_tab == 10

## 下载状态变化时刷新详情页按钮（页面没开着就忽略）
func refresh_chart_detail_state() -> void:
	if is_chart_detail_open():
		%ChartDetailPage.refresh_download_state()

## 收起详情页（宿主切视图前调用）
func close_chart_detail() -> void:
	if is_chart_detail_open():
		_request_close()

# 弹出成绩详情页
## from_rect：成绩条目在屏幕上的矩形，给了就从条目位置展开
func show_score_detail(record: Dictionary, from_rect: Rect2 = Rect2()) -> void:
	if record.is_empty():
		GLogger.warning("PopupWindow.show_score_detail: 成绩记录为空")
		return
	_score_detail_meta_gen += 1
	%ScoreDetailPage.setup(record)
	_score_detail_meta_gen = %ScoreDetailPage.get_meta_request_gen()
	# 已缓存的回放元数据、统计与公开玩家资料同步回填，重复打开同一成绩不再重新请求/模拟
	if not %ScoreDetailPage.is_local_best_record():
		_apply_cached_score_player_profile(record)
		var score_id := _score_detail_score_id(record)
		if score_id > 0:
			var cached_meta: Dictionary = {}
			if ServiceHub.score != null:
				cached_meta = ScoreManager.peek_replay_meta(score_id)
			if cached_meta.is_empty():
				cached_meta = ReplayLauncherLib.peek_local_diagnostic_meta(score_id)
			if not cached_meta.is_empty():
				%ScoreDetailPage.set_replay_meta(cached_meta)
				if %ScoreDetailPage.needs_replay_stats():
					var cached_stats: Dictionary = ReplayLauncherLib.get_cached_stats(score_id)
					if not cached_stats.is_empty():
						%ScoreDetailPage.apply_replay_stats(cached_stats)
	_pop_up_window(11, "成绩详情", true, from_rect)
	if not %ScoreDetailPage.is_local_best_record():
		_fetch_score_detail_player_profile(record, _score_detail_meta_gen)
		if not %ScoreDetailPage.has_replay_meta():
			_fetch_score_detail_replay_meta(record, _score_detail_meta_gen)
		elif %ScoreDetailPage.needs_replay_stats():
			_fetch_score_detail_replay_stats(record, _score_detail_meta_gen)
	await window_close


func _score_detail_score_id(record: Dictionary) -> int:
	return int(record.get("id", record.get("scoreId", record.get("score_id", 0))))


## 成绩记录关联的登录用户名（匿名成绩返回空串）
func _score_detail_username(record: Dictionary) -> String:
	for key in ["username", "userName"]:
		if not record.has(key) or record[key] == null:
			continue
		var text := str(record[key]).strip_edges()
		if not text.is_empty() and text != "<null>":
			return text
	return ""


## 先用本地缓存的公开玩家资料/统计填充顶部玩家卡片
func _apply_cached_score_player_profile(record: Dictionary) -> void:
	var username := _score_detail_username(record)
	if username.is_empty():
		return
	var cached_profile: Dictionary = AuthManager.peek_cached_public_profile(username)
	var cached_stats: Dictionary = AuthManager.peek_cached_public_profile_stats(username)
	if cached_profile.is_empty() and cached_stats.is_empty():
		return
	%ScoreDetailPage.apply_player_profile(cached_profile, cached_stats)


## 异步拉取公开玩家资料与统计（总 PP/等级/头像/简介），结果写回本地缓存
func _fetch_score_detail_player_profile(record: Dictionary, gen: int) -> void:
	var username := _score_detail_username(record)
	if username.is_empty():
		return
	if ServiceHub.auth == null:
		GLogger.warning("PopupWindow._fetch_score_detail_player_profile: AuthManager 不可用", "PopupWindow")
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	var page := %ScoreDetailPage
	await get_tree().process_frame
	if not _score_detail_meta_still_current(gen, page):
		return
	var profile_res: Dictionary = await ServiceHub.auth.get_public_profile(username)
	if not _score_detail_meta_still_current(gen, page):
		return
	if bool(profile_res.get("ok", false)):
		var profile_data: Variant = profile_res.get("data")
		if profile_data is Dictionary:
			AuthManager.write_cached_public_profile(username, profile_data as Dictionary)
			page.apply_player_profile(profile_data as Dictionary, {})
		else:
			GLogger.warning("PopupWindow: 公开玩家资料格式异常 (%s)" % username, "PopupWindow")
	else:
		GLogger.warning("PopupWindow: 获取公开玩家资料失败 (%s): %s" % [
			username, str(profile_res.get("error", ""))], "PopupWindow")
	if not _score_detail_meta_still_current(gen, page):
		return
	var stats_res: Dictionary = await ServiceHub.auth.get_public_profile_stats(username)
	if not _score_detail_meta_still_current(gen, page):
		return
	if bool(stats_res.get("ok", false)):
		var stats_data: Variant = stats_res.get("data")
		if stats_data is Dictionary:
			AuthManager.write_cached_public_profile_stats(username, stats_data as Dictionary)
			page.apply_player_profile({}, stats_data as Dictionary)
		else:
			GLogger.warning("PopupWindow: 公开玩家统计格式异常 (%s)" % username, "PopupWindow")
	else:
		GLogger.warning("PopupWindow: 获取公开玩家统计失败 (%s): %s" % [
			username, str(stats_res.get("error", ""))], "PopupWindow")

## 当前是否停在成绩详情页
func is_score_detail_open() -> bool:
	return visible and not _closing and %Tabs.current_tab == 11

## 收起成绩详情页
func close_score_detail() -> void:
	_score_detail_meta_gen += 1
	if is_score_detail_open():
		_request_close()

## 异步拉取成绩回放元数据并回填详情页；代次过期或详情已关闭时丢弃结果
func _fetch_score_detail_replay_meta(record: Dictionary, gen: int) -> void:
	var page := %ScoreDetailPage
	# 等一帧让 _pop_up_window 完成 popup，详情页进入可见状态
	await get_tree().process_frame
	if not _score_detail_meta_still_current(gen, page):
		return
	var score_id := _score_detail_score_id(record)
	if score_id <= 0:
		page.set_replay_meta_state("not_found")
		return
	if ServiceHub.score == null:
		page.set_replay_meta_state("error", "回放信息获取失败")
		GLogger.warning("PopupWindow._fetch_score_detail_replay_meta: ScoreManager 不可用", "PopupWindow")
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		# 离线时仅本地回放诊断文件（如 W 中途退出局）可展示回放元数据
		var local_meta: Dictionary = ReplayLauncherLib.peek_local_diagnostic_meta(score_id)
		if local_meta.is_empty():
			page.set_replay_meta_state("idle")
			return
		page.set_replay_meta(local_meta)
		if page.needs_replay_stats():
			_fetch_score_detail_replay_stats(record, gen)
		return
	page.set_replay_meta_state("loading")
	var res: Dictionary = await ServiceHub.score.fetch_replay_meta(score_id)
	if not _score_detail_meta_still_current(gen, page):
		return
	if bool(res.get("ok", false)):
		var data: Variant = res.get("data")
		if data is Dictionary:
			page.set_replay_meta(data as Dictionary)
			if page.needs_replay_stats():
				_fetch_score_detail_replay_stats(record, gen)
		else:
			page.set_replay_meta_state("error", "回放信息获取失败")
			GLogger.warning("PopupWindow._fetch_score_detail_replay_meta: 回放元数据格式异常", "PopupWindow")
		return
	# 服务端无回放或请求失败时，检查本地回放诊断文件（如 W 中途退出局）
	var local_diag_meta := ReplayLauncherLib.peek_local_diagnostic_meta(score_id)
	if not local_diag_meta.is_empty():
		page.set_replay_meta(local_diag_meta)
		if page.needs_replay_stats():
			_fetch_score_detail_replay_stats(record, gen)
		return
	var error_code := str(res.get("error", ""))
	if error_code == "replay_not_found" or int(res.get("status", 0)) == 404:
		page.set_replay_meta_state("not_found")
		return
	page.set_replay_meta_state("error", "回放信息获取失败")
	GLogger.warning("PopupWindow._fetch_score_detail_replay_meta: 获取失败 (%s)" % error_code, "PopupWindow")


## 异步从回放计算成绩统计（准度曲线、时间偏移）并回填成绩详情页；
## 代次过期或详情已关闭时丢弃结果，失败时标记为不可用。
func _fetch_score_detail_replay_stats(record: Dictionary, gen: int) -> void:
	var page := %ScoreDetailPage
	var cached_stats: Dictionary = ReplayLauncherLib.get_cached_stats(_score_detail_score_id(record))
	if not cached_stats.is_empty():
		if page.needs_replay_stats():
			page.apply_replay_stats(cached_stats)
		return
	await get_tree().process_frame
	if not _score_detail_meta_still_current(gen, page):
		return
	if not page.needs_replay_stats():
		return
	if _replay_stats_launcher == null:
		_replay_stats_launcher = ReplayLauncherLib.new()
	page.set_replay_stats_state("loading")
	var cancel_check := func() -> bool:
		return not _score_detail_meta_still_current(gen, page)
	var res: Dictionary = await _replay_stats_launcher.load_replay_stats(record, cancel_check)
	if not _score_detail_meta_still_current(gen, page):
		return
	if bool(res.get("ok", false)):
		var stats_variant: Variant = res.get("stats", {})
		if stats_variant is Dictionary and not (stats_variant as Dictionary).is_empty():
			page.apply_replay_stats(stats_variant as Dictionary)
		else:
			page.set_replay_stats_state("unavailable")
			GLogger.warning("PopupWindow: 回放统计结果为空", "PopupWindow")
	else:
		page.set_replay_stats_state("unavailable")
		GLogger.warning("PopupWindow._fetch_score_detail_replay_stats: 加载失败 (%s)"
			% str(res.get("error_text", "")), "PopupWindow")


func _score_detail_meta_still_current(gen: int, page: ScoreDetailPage) -> bool:
	if gen != _score_detail_meta_gen or not is_score_detail_open():
		return false
	if not is_instance_valid(page) or %ScoreDetailPage != page:
		return false
	return page.get_meta_request_gen() == gen


func _on_score_report_requested(record: Dictionary) -> void:
	if record.is_empty():
		GLogger.warning("PopupWindow._on_score_report_requested: 成绩记录为空", "PopupWindow")
		%ScoreDetailPage.show_hint("成绩记录为空，无法举报")
		return
	_report_record = record.duplicate(true)
	var dialog := _ensure_report_dialog()
	if dialog == null:
		GLogger.warning("PopupWindow: 举报确认弹窗创建失败", "PopupWindow")
		%ScoreDetailPage.show_hint("无法打开举报确认弹窗")
		return
	var player_name := str(record.get("displayName", record.get("display_name", ""))).strip_edges()
	if player_name.is_empty() or player_name == "<null>":
		player_name = str(record.get("username", "")).strip_edges()
	var message_template := "请填写举报原因，确认后将提交举报"
	var message_args: Array = []
	if not player_name.is_empty() and player_name != "<null>":
		message_template = "举报玩家「%s」的这条成绩。请填写举报原因，确认后将提交举报"
		message_args = [player_name]
	dialog.call("open", "举报成绩", message_template, "请输入举报原因", 200, message_args)


## 惰性创建举报确认弹窗并连接信号
func _ensure_report_dialog() -> Control:
	if _report_dialog != null and is_instance_valid(_report_dialog):
		return _report_dialog
	var host := get_node_or_null("%Window") as Control
	if host == null:
		return null
	var dialog: Control = ScoreReportDialogScene.instantiate()
	dialog.name = "ScoreReportDialog"
	host.add_child(dialog)
	if dialog.has_signal("submitted"):
		dialog.connect("submitted", _on_report_reason_submitted)
	else:
		GLogger.warning("PopupWindow: 举报确认弹窗缺少 submitted 信号", "PopupWindow")
	if dialog.has_signal("cancelled"):
		dialog.connect("cancelled", _on_report_reason_cancelled)
	else:
		GLogger.warning("PopupWindow: 举报确认弹窗缺少 cancelled 信号", "PopupWindow")
	_report_dialog = dialog
	return dialog


## 关闭举报确认弹窗（不触发外部信号）
func _close_report_dialog() -> void:
	_report_record = {}
	if _report_dialog == null or not is_instance_valid(_report_dialog):
		return
	if _report_dialog.has_method("close"):
		_report_dialog.call("close")


## 举报确认提交：把原因随成绩记录转发给宿主，未接入时在详情页提示
func _on_report_reason_submitted(reason: String) -> void:
	var record := _report_record
	_report_record = {}
	if record.is_empty():
		GLogger.warning("PopupWindow: 举报确认对应成绩记录为空", "PopupWindow")
		return
	var payload := record.duplicate(true)
	payload["_report_reason"] = reason
	if _has_signal_listener(&"score_report_requested"):
		score_report_requested.emit(payload)
	else:
		%ScoreDetailPage.show_hint("举报功能暂未接入服务端接口")


func _on_report_reason_cancelled() -> void:
	_report_record = {}

func _on_score_replay_requested(record: Dictionary) -> void:
	if _has_signal_listener(&"score_replay_requested"):
		score_replay_requested.emit(record)
	else:
		%ScoreDetailPage.show_hint("查看回放功能暂未接入服务端接口")

func _on_score_profile_requested(record: Dictionary) -> void:
	if _has_signal_listener(&"score_profile_requested"):
		score_profile_requested.emit(record)
	else:
		%ScoreDetailPage.show_hint("查看个人信息功能暂未接入")

func _on_score_chart_requested(record: Dictionary) -> void:
	if _has_signal_listener(&"score_chart_requested"):
		score_chart_requested.emit(record)
		return
	_open_chart_detail_from_score(record)


## 从成绩详情切换到对应谱面详情（曲库模式），保留成绩记录供「查看成绩」切回
func _open_chart_detail_from_score(record: Dictionary) -> void:
	if record.is_empty():
		GLogger.warning("PopupWindow._open_chart_detail_from_score: 成绩记录为空", "PopupWindow")
		%ScoreDetailPage.show_hint("成绩记录为空，无法查看谱面")
		return
	var hash_str := _score_record_midi_hash(record)
	if hash_str.is_empty():
		GLogger.warning("PopupWindow._open_chart_detail_from_score: 成绩记录缺少 MIDI 哈希", "PopupWindow")
		%ScoreDetailPage.show_hint("该成绩缺少谱面信息，无法查看谱面")
		return
	show_chart_detail(_chart_item_from_score_record(record, hash_str),
		ChartDetailPage.Mode.LIBRARY, Rect2(), record)


## 取成绩记录中的 MIDI 哈希（兼容服务端 camelCase 与本地记录的 _midi_hash 字段）
func _score_record_midi_hash(record: Dictionary) -> String:
	for key in ["midiHash", "_midi_hash", "midi_hash"]:
		var raw: Variant = record.get(key, null)
		if raw == null:
			continue
		var text := str(raw).strip_edges()
		if not text.is_empty() and text != "<null>":
			return text
	return ""


## 成绩记录 + 本地谱面数据拼成 ChartDetailPage 条目
func _chart_item_from_score_record(record: Dictionary, hash_str: String) -> Dictionary:
	var midi: MidiData = DataMGR.get_midi_by_id(hash_str)
	var server := ServiceHub.net.server_url if ServiceHub.net else ""
	# 排行榜记录不带 hasCover：缺省按有封面尝试远程地址，记录显式标记 false 时不请求
	var has_cover := bool(record.get("hasCover", true))
	return {
		"kind": "song",
		"hash": hash_str,
		"title": _score_first_non_empty([
			midi.name if midi else "", str(record.get("midiName", "")),
		], "未命名谱面"),
		"author": _score_first_non_empty([
			midi.author_name if midi else "",
			midi.artist_name if midi else "",
			str(record.get("midiAuthor", "")),
		], ""),
		"album": midi.album_name if midi else "",
		"song": midi.song_name if midi else "",
		"desc": midi.description if midi else "",
		"uploaded_at": midi.uploaded_date if midi else "",
		"downloads": midi.download_count if midi else -1,
		"plays": midi.trial_count if midi else -1,
		"likes": midi.up_count if midi else -1,
		"dislikes": midi.down_count if midi else -1,
		"cover_url": CoverUrl.from_chart(server, hash_str, record) if has_cover else "",
		"coverUrl": str(record.get("coverUrl", "")),
	}


func _score_first_non_empty(values: Array, fallback: String) -> String:
	for v in values:
		if v == null:
			continue
		var text := str(v).strip_edges()
		if not text.is_empty() and text != "<null>":
			return text
	return fallback

## 谱面详情页点「查看成绩」：用打开该谱面详情的成绩记录切回成绩详情页
func _on_chart_score_requested(record: Dictionary) -> void:
	if record.is_empty():
		GLogger.warning("PopupWindow._on_chart_score_requested: 成绩记录为空", "PopupWindow")
		return
	show_score_detail(record, Rect2())


func _has_signal_listener(signal_name: StringName) -> bool:
	for conn in get_signal_connection_list(signal_name):
		if conn.get("callable") != null:
			return true
	return false
