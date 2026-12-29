extends ViewBase
class_name ProfileView

## 个人信息详情页：Profile / History / Edit 三页切换
## Profile 页显示资料，Edit 页提供修改功能

## 资料更新成功后通知外部刷新（PlayerInfoContent 监听）
signal profile_updated()
## 头像上传成功后的新 URL（PlayerInfoContent 据此立即刷新各处头像）
signal avatar_uploaded(url: String)

# 评级构成环的脚本类型：直接用路径引用，免得依赖全局类名缓存
const GRADE_RING := preload("res://UI/Views/ProfileView/ProfileGradeRing.gd")
const OnlineCache := preload("res://Core/OnlineContentCache.gd")
const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 大号展示文字规则：节点名 -> [字体类型, 字号]
const DISPLAY_FONT_RULES := {
	"ProfileNameText": ["display", 32],
	"ProfilePPText": ["display", 34],
	"ProfileLevelText": ["medium", 24],
	"RankTotalValue": ["display", 34],
	"RankPastValue": ["display", 34],
	"RankPast2Value": ["display", 34],
	"GradeRingDominant": ["display", 42],
	"CharaInfoName": ["title", 28],
	"CharaInfoAuthor": ["medium", 18],
	"CollectProgress": ["semibold", 20],
}

@onready var page_content: TabContainer = %PageContent
# 需要调用 AvatarPreview 的专有方法
@onready var avatar_preview: AvatarPreview = %AvatarPreviewBorder
# 评级构成环，需要喂扇段数据
@onready var _grade_ring: GRADE_RING = %GradeRing
# 八项概览的值标签；说明文字固定在场景里，这里只按字段名取引用
@onready var _stat_values := {
	"plays": %StatPlays,
	"charts": %StatCharts,
	"accuracy": %StatAccuracy,
	"score": %StatScore,
	"avg_pp": %StatAvgPp,
	"best_pp": %StatBestPp,
	"combo": %StatCombo,
	"time": %StatTime,
}

# PageContent tab 索引
const TAB_PROFILE := 0
const TAB_HISTORY := 1
const TAB_EDIT := 2
# History/List tab 索引
const LIST_RECENT := 0
const LIST_BEST := 1
const LIST_MOST := 2

# 记录列表项场景（preload 避免每次加载）
const RECORD_ITEM_SCENE := preload("res://UI/Views/ProfileView/recordListItem.tscn")
## 默认头像：公开玩家未设置头像或无法加载时使用
const DEFAULT_AVATAR := preload("res://Resources/icon/NoAvatar.jpg")
# 单页记录数
const RECORD_PAGE_LIMIT := 20
## 排名卡片「-」：未上榜 / 未登录 / 离线 / 接口失败
const RANK_PLACEHOLDER := "-"

## 评级从高到低：环图与图例都按这个顺序排
const GRADE_ORDER: Array[String] = ["S", "A", "B", "C", "D", "F"]
## 判定顺序与显示名
const JUDGE_ORDER: Array[String] = ["perfect", "great", "good", "bad", "miss"]
const JUDGE_NAMES := {
	"perfect": "Perfect",
	"great": "Great",
	"good": "Good",
	"bad": "Bad",
	"miss": "Miss",
}
## 判定色：与 PlayHud 的判定色保持一致
const JUDGE_COLORS := {
	"perfect": Color("#FF50FD"),
	"great": Color("#FF7600"),
	"good": Color("#0AE000"),
	"bad": Color("#1CB0FF"),
	"miss": Color("#DC3450"),
}

## 头像源图上限（字节）：解码后的位图要占数倍内存，超过直接拒绝
const AVATAR_MAX_FILE_BYTES := 8 * 1024 * 1024
## 预览与裁剪使用的源图最长边
const AVATAR_MAX_SOURCE_SIDE := 2048
## 上传输出图的最长边
const AVATAR_MAX_OUTPUT_SIDE := 512
## 缩放滑条的默认上限（场景里也是这个值），小图铺满画框时按需临时放宽
const AVATAR_ZOOM_MAX_DEFAULT := 1.5
## 简介长度上限：与服务端 /api/users/me 的 bio 限制保持一致
const BIO_MAX_LENGTH := 500
## 简介占位文案：未填写时展示页与编辑框都用它，不写进玩家数据
const BIO_PLACEHOLDER := "还没有填写简介..."
## 可选图片类型：真正解码按文件头判定，扩展名只用于文件对话框过滤
const AVATAR_FILE_FILTERS := [
	"*.png ; PNG 图片",
	"*.jpg ; JPEG 图片",
	"*.jpeg ; JPEG 图片",
	"*.webp ; WebP 图片",
]

## 操作进行中（防止重复点击）
var _busy: bool = false
## 打开详情的那条记录的按钮：关闭后把焦点还回去
## 头像 FileDialog（运行时创建）
var _avatar_file_dialog: FileDialog = null
## 待保存头像源图（本地选图解码后，保存时裁剪方形区域）
var _pending_avatar: Image = null

## 简介正在编辑（用户改过且尚未保存）：期间资料刷新不得覆盖输入框，
## 否则一次后台刷新就把没保存的草稿冲掉，用户看到的就是"内容没了"
var _desc_dirty: bool = false

# 历史页三个列表的虚拟列表实例与分页状态（key: recent / best / most）
const VirtualListLib := preload("res://UI/Components/VirtualList.gd")
const HISTORY_KINDS: Array[String] = ["recent", "best", "most"]
## 距列表底部多少像素内触发加载下一页
const HISTORY_LOAD_MORE_MARGIN := 320.0
var _history_vlists: Dictionary = {}
var _history_records := {"recent": [], "best": [], "most": []}
var _history_total := {"recent": 0, "best": 0, "most": 0}
var _history_loaded := {"recent": false, "best": false, "most": false}
var _history_loading := {"recent": false, "best": false, "most": false}
var _history_exhausted := {"recent": false, "best": false, "most": false}
var _history_gen := {"recent": 0, "best": 0, "most": 0}

# 年度排名：缓存 key = 账号 + 当前 pp（pp 变化即名次可能变化），避免资料/统计多次刷新重复打接口
## 当前展示的总榜名次（0 表示未上榜），点击排名卡片打开排行榜时用作初始定位
var _display_rank: int = 0
## 最近一次展示的年度名次（按年份降序），点击年度排名卡片时取年份与名次
var _last_yearly_ranks: Array = []
var _ranks_busy: bool = false
var _ranks_cache_key: String = ""
var _ranks_cache: Array = []
var _last_pp: float = -1.0
## 在线内容缓存：年度名次当前展示的是缓存值（在线失败时不要被 placeholder 盖掉）
var _ranks_from_cache: bool = false

const _CACHE_NS := "users"

## 懒加载视图尚未创建时的待处理展示入口
const PENDING_MODE_NONE := 0
const PENDING_MODE_SELF := 1
const PENDING_MODE_PUBLIC := 2
static var _pending_mode: int = PENDING_MODE_NONE
static var _pending_username: String = ""
static var _pending_seed: Dictionary = {}

## 当前是否在查看他人公开资料
var _viewing_other: bool = false
## 他人模式目标用户名（保留调用方传入的原始大小写）
var _target_username: String = ""
## 他人模式资料 / 统计原始响应（含 seed 与缓存补齐）
var _public_profile_data: Dictionary = {}
var _public_stats_data: Dictionary = {}
## 本人资料与头像快照：他人模式下只更新快照，切回本人时恢复显示
var _self_data: Dictionary = {}
var _self_avatar_texture: Texture2D = null
## 目标切换代次：丢弃切换目标或离开后过期的异步结果
var _public_gen: int = 0

## 最近一次收到的评级 / 判定分布：换主题时按当前数据重画环图与条带
var _grades: Dictionary = {}
var _judgments: Dictionary = {}

## 草稿箱：真实数据来自 ServiceHub.drafts（服务端 /api/drafts），
## 这里只保留渲染用的副本与加载状态；_draft_busy 防止同一行被连点
var _drafts: Array = []
var _drafts_loading: bool = false
var _drafts_loaded: bool = false
## 正在操作的草稿 hash（下载/删除期间禁用该行按钮）
var _draft_busy_hash: String = ""

func _on_view_ready() -> void:
	# 这些标签直接接收 I18n 译文或等级/排名格式化文本，关闭引擎自动翻译避免二次翻译
	%ProfileLevelText.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%RankTotalCount.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%RankPastYear.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%RankPast2Year.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%GradeRingCount.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%JudgmentTotal.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%DraftCount.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%ProfileDescription.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	# 数据标签关闭自动翻译，避免用户名/作者名等数据被词典误翻译
	for data_node in [%ProfileNameText, %ProfilePPText, %HistoryPp, %CharaInfoName,
			%CharaInfoAuthor, %RankTotalValue, %RankPastValue, %RankPast2Value,
			%GradeRingDominant, %GradeCountS, %GradeCountA, %GradeCountB,
			%GradeCountC, %GradeCountD, %GradeCountF, %StatPlays, %StatCharts,
			%StatAccuracy, %StatScore, %StatAvgPp, %StatBestPp, %StatCombo, %StatTime]:
		data_node.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	var collect_progress := %CharaInfoPanel.find_child("CollectProgress", true, false) as Label
	if collect_progress != null:
		collect_progress.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	else:
		GLogger.warning("ProfileView: 收集进度节点不存在", "ProfileView")
	if not %HistoryPanel.resized.is_connected(_update_history_tabs_offset):
		%HistoryPanel.resized.connect(_update_history_tabs_offset)
	%ProfileBtn.pressed.connect(_on_navi_profile_pressed)
	%HistoryBtn.pressed.connect(_on_navi_history_pressed)
	%EditBtn.pressed.connect(_on_navi_edit_pressed)
	%RecentPlayBtn.pressed.connect(_on_recent_play_pressed)
	%BestPlayBtn.pressed.connect(_on_best_play_pressed)
	%MostPlayBtn.pressed.connect(_on_most_play_pressed)
	# 历史页的成绩列表是懒加载的，且原先**只有** TopBtns 的 pressed 会触发加载。
	# 从 Navi/HistoryBtn（或 Tab 键、程序化切页）进来时列表一直是空的，
	# 玩家看到的就是「成绩不显示，必须点一下上面的按钮才刷新出来」。
	# 把「进入历史页 / 切换历史列表」统一接到 tab_changed 上，任何入口都能补加载。
	if not %PageContent.tab_changed.is_connected(_on_page_tab_changed):
		%PageContent.tab_changed.connect(_on_page_tab_changed)
	if not %HistoryTabs.tab_changed.is_connected(_on_history_tab_changed):
		%HistoryTabs.tab_changed.connect(_on_history_tab_changed)
	_setup_history_vlists()
	# 编辑页的控件分散在多个卡片里，按唯一名连接，布局调整不影响信号
	%AvatarZoomSlider.value_changed.connect(_on_avatar_zoom_changed)
	%AvatarUploadBtn.pressed.connect(_on_upload_avatar_btn_pressed)
	%AvatarSaveBtn.pressed.connect(_on_save_avatar_btn_pressed)
	%NicknameConfirmBtn.pressed.connect(_on_save_nickname_btn_pressed)
	%DescConfirmBtn.pressed.connect(_on_save_desc_btn_pressed)
	%PasswordConfirmBtn.pressed.connect(_on_save_pwd_btn_pressed)
	# 简介是多行框：回车只换行，不会提交。用户改动后置脏标记，
	# 期间的后台资料刷新不再回写输入框（见 update_display）
	if not %DescEdit.text_changed.is_connected(_on_desc_text_changed):
		%DescEdit.text_changed.connect(_on_desc_text_changed)
	_sync_navi_selection(%PageContent.current_tab)
	_sync_topbtn_z_index(%RecentPlayBtn)
	# 密码输入框设为密文
	%PasswordEdit.secret = true
	%NewPasswordEdit.secret = true
	_reset_avatar_adjust()
	_apply_pending_request()
	_render_drafts()
	# 草稿列表：进入本页就按登录态拉一次（关闭页面/切换 tab 不重复打接口）
	_load_drafts()
	_setup_focus_tabs()
	# 头像卡（Border 整块卡片框）点击进入 Chara_View：卡片框接收点击，头像图透传
	%CharaCardBorder.gui_input.connect(_on_card_border_gui_input)
	_connect_rank_cards()
	# 角色展示：初始加载当前人物，并监听切换（选中角色后刷新）
	_load_chara_display()
	if not EvtBus.config_changed.is_connected(_on_config_changed):
		EvtBus.config_changed.connect(_on_config_changed)
	# 排名缓存失效源：成绩上传 / 网络状态 / 登录态变化。随后到来的资料刷新会重新拉取年度名次
	if not EvtBus.score_uploaded.is_connected(_on_rank_score_uploaded):
		EvtBus.score_uploaded.connect(_on_rank_score_uploaded)
	if not EvtBus.online_status_changed.is_connected(_on_rank_online_changed):
		EvtBus.online_status_changed.connect(_on_rank_online_changed)
	if not EvtBus.auth_changed.is_connected(_on_rank_auth_changed):
		EvtBus.auth_changed.connect(_on_rank_auth_changed)
	# 草稿列表：登录态/联网翻转、以及游戏内上传草稿后都要重拉
	if not EvtBus.auth_changed.is_connected(_on_drafts_auth_changed):
		EvtBus.auth_changed.connect(_on_drafts_auth_changed)
	if not EvtBus.online_status_changed.is_connected(_on_drafts_online_changed):
		EvtBus.online_status_changed.connect(_on_drafts_online_changed)
	if not EvtBus.chart_draft_uploaded.is_connected(_on_chart_draft_uploaded):
		EvtBus.chart_draft_uploaded.connect(_on_chart_draft_uploaded)
	_init_rank_year_labels()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	# FileSystemManager 由 Main._ready 创建（晚于本节点 _ready），故延迟一帧再连扫描完成信号，
	# 保证启动扫描完成后能按最终选中的角色加载一次
	call_deferred("_connect_scan_ready")
	_update_history_tabs_offset.call_deferred()
	get_viewport().size_changed.connect(_apply_design_scale)
	_apply_design_scale.call_deferred()

## 按设计基准画布（1080 高）等比映射到当前逻辑视口：
## 1.5x 等大倍率下内部固定尺寸与字号保持与 1x 相同的物理大小，不撑出屏幕
func _apply_design_scale() -> void:
	if not is_inside_tree():
		return
	ThemeMGR.apply_design_canvas(self, get_viewport_rect().size)


## 历史列表起点跟随顶栏实际高度，避免与列表内容重叠
func _update_history_tabs_offset() -> void:
	var top_h := maxf(%HistoryPanel.size.y, %HistoryPanel.get_combined_minimum_size().y)
	%HistoryTabs.offset_top = top_h + 12.0


## 顶部导航按钮是资料页的标签栏：Tab / Shift+Tab 切换三页，页内控件交给方向键
func _setup_focus_tabs() -> void:
	var bar := FocusTabBar.new()
	bar.root = %ProfileBtn.get_parent()
	bar.page_root = self
	bar.buttons_fn = func() -> Array:
		var buttons: Array = [%ProfileBtn, %HistoryBtn]
		if %EditBtn.visible:
			buttons.append(%EditBtn)
		return buttons
	bar.current_fn = func() -> int: return %PageContent.current_tab
	bar.select_fn = func(i: int) -> void:
		var max_tab := TAB_EDIT if %EditBtn.visible else TAB_HISTORY
		%PageContent.current_tab = clampi(i, TAB_PROFILE, max_tab)
		_sync_navi_selection(%PageContent.current_tab)
	FocusMGR.register_tab_bar(bar)

func _connect_scan_ready() -> void:
	if not ServiceHub.fs.resources_ready.is_connected(_load_chara_display):
		ServiceHub.fs.resources_ready.connect(_load_chara_display)

## 角色切换（[Chara] chara_id）时刷新展示
func _on_config_changed(key: String, _value: Variant) -> void:
	if key == "chara_id":
		_load_chara_display()

## 加载当前选中角色的立绘、背景与名字/作者到 Displayer
func _load_chara_display() -> void:
	var key := ServiceHub.chara.get_current_chara_key()
	if key.is_empty():
		return
	var data: Dictionary = ServiceHub.chara.get_chara_data(key)
	var tex := ServiceHub.chara.get_portrait(key, 0)
	if tex:
		%CharaPortrait.texture = tex
	var bg := ServiceHub.chara.get_background(key)
	if bg:
		%CharaBackground.texture = bg
	# 名字与作者
	%CharaInfoName.text = str(data.get("name", key))
	%CharaInfoAuthor.text = "%s: %s" % [I18n.t("作者"), str(data.get("author", ""))]

## 头像卡点击：进入 CHARA_VIEW（标准视图导航，返回键经 UiState 栈回 PROFILE_VIEW）
func _on_card_border_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		UiStatMGR.change_state(UIStateManager.UIState.CHARA_VIEW)

## 出场：底栏下滑 + 内容区淡出，播完后隐藏（独立视图，避免盖住其它页面）
func _play_exit() -> Tween:
	if PopupWindow.instance != null:
		PopupWindow.instance.close_chart_detail()
		PopupWindow.instance.close_score_detail()
	else:
		GLogger.warning("PopupWindow 实例不可用，无法清理详情弹窗", "ProfileView")
	_reset_avatar_adjust()
	var screen_h := get_viewport_rect().size.y
	offset_transform_enabled = true
	offset_transform_visual_only = false
	var tw := AniMGR.animate_offset_to(self, Vector2(0, screen_h + 32.0), 0.3, "%s_out" % name)
	if tw and tw.is_valid():
		tw.finished.connect(func() -> void:
			if is_instance_valid(self) and UiStatMGR.current_state != UIStateManager.UIState.PROFILE_VIEW:
				visible = false
		)
	return tw

## 入场：整页（含主题背景）自下而上滑入，内容区淡入
func _play_enter() -> Tween:
	_apply_pending_request()
	# 每次进入详情页强制刷一次年度名次：别人的成绩也会改变我的名次，不能只靠本机 pp 变化判断
	_refresh_yearly_ranks(true)
	# 上次离开时停在历史页的玩家，再次进来应当直接看到成绩（列表可能在期间被
	# 成绩上传/登出清空过，_ensure_history_loaded 会按已加载标记决定是否重拉）。
	_ensure_history_loaded()
	var navi := %Navi
	navi.offset_transform_position = Vector2.ZERO
	var screen_h := get_viewport_rect().size.y
	offset_transform_enabled = true
	offset_transform_visual_only = false
	offset_transform_position = Vector2(0, screen_h + 32.0)
	var tw := AniMGR.animate_offset_back(self, 0.35, "%s_in_offset" % name)
	var content := %PageContent
	content.modulate.a = 0.0
	AniMGR.animate_fade_in(content, 0.35, "%s_in" % name)
	return tw

# ========== 主题色应用 ==========

## 语言切换：刷新格式化文案与草稿列表，并按当前展示模式重渲资料/公开页
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree():
		return
	apply_theme()
	_init_rank_year_labels()
	_load_chara_display()
	if _viewing_other:
		_render_public_display()
	else:
		if not _ranks_cache.is_empty():
			_apply_yearly_ranks(_ranks_cache)
		elif not _last_yearly_ranks.is_empty():
			_apply_yearly_ranks(_last_yearly_ranks)
		if not _self_data.is_empty():
			%ProfileNameText.text = _display_name_text(_self_data)
			_refresh_pp_texts(_self_data)
			_update_level(_self_data)
			_update_total_rank(_self_data)
			_refresh_description_text(_self_data)


func apply_theme() -> void:
	%Background.color = ThemeMGR.get_color("surface")
	_apply_glass_panels()
	_apply_avatar_theme()
	_apply_navi_theme()
	_apply_history_theme()
	_apply_page_fonts()
	_render_grade_mix()
	_render_judgment_mix()
	_render_drafts()


## 主卡片面板：毛玻璃材质 + 收敛圆角与内边距；共享 PanelCard 样式盒先复制为本地覆盖，避免改动全局主题资源
func _apply_glass_panels() -> void:
	var entries: Array = [
		[%CharaInfoPanel, "card"],
		[%ProfileHeaderPanel, "panel"],
		[%StatsPanel, "card"],
		[%GradePanel, "card"],
		[%JudgmentPanel, "card"],
		[%HistoryPanel, "card"],
	]
	var history_stats: Node = %HistoryPanel.get_node("TopBar/HistoryStatsPanel")
	entries.append([history_stats, "card"])
	var edit_root: Node = %PageContent.get_node("Edit")
	for card_name in ["AvatarCard", "NicknameCard", "DescCard", "PasswordCard", "DraftCard"]:
		var card := _find_descendant_named(edit_root, card_name)
		if card == null:
			push_error("ProfileView: Edit card not found: %s" % card_name)
		else:
			entries.append([card, "card"])
	for entry in entries:
		var node := entry[0] as Control
		_prepare_glass_stylebox(node)
		GlassStyle.configure_glass(node, String(entry[1]))
	# 年度排名卡片：底部语义强调线区分总榜/往届
	_prepare_glass_stylebox(%RankTotal)
	GlassStyle.configure_glass(%RankTotal, "card", "violet")
	_prepare_glass_stylebox(%RankPast)
	GlassStyle.configure_glass(%RankPast, "card", "cyan")
	_prepare_glass_stylebox(%RankPast2)
	GlassStyle.configure_glass(%RankPast2, "card", "pink")
	# 数据概览小格：本地半透明玻璃底 + 1px 描边
	var grid: Node = %StatsPanel.get_node("Box/StatGrid")
	for tile in grid.get_children():
		if tile is Panel and String(tile.name).begins_with("StatTile"):
			_apply_glass_tile(tile as Control)


func _prepare_glass_stylebox(node: Control) -> void:
	var sb := node.get_theme_stylebox("panel") as StyleBoxFlat
	if sb == null:
		return
	if not node.has_theme_stylebox_override("panel"):
		sb = sb.duplicate() as StyleBoxFlat
		node.add_theme_stylebox_override("panel", sb)
	sb.set_corner_radius_all(4)
	sb.shadow_size = 12
	sb.shadow_color = Color(0, 0, 0, 0.14) if GlassStyle.is_light() else Color(0, 0, 0, 0.34)
	match String(node.name):
		"CharaInfoPanel":
			sb.content_margin_left = 16.0
			sb.content_margin_right = 16.0
			sb.content_margin_top = 16.0
			sb.content_margin_bottom = 16.0
		"ProfileHeaderPanel":
			sb.content_margin_left = 24.0
			sb.content_margin_right = 24.0
			sb.content_margin_top = 20.0
			sb.content_margin_bottom = 20.0
		"HistoryPanel":
			sb.content_margin_left = 24.0
			sb.content_margin_right = 24.0
			sb.content_margin_top = 8.0
			sb.content_margin_bottom = 8.0
		"HistoryStatsPanel":
			sb.content_margin_left = 16.0
			sb.content_margin_right = 16.0
			sb.content_margin_top = 6.0
			sb.content_margin_bottom = 6.0
		"RankTotal", "RankPast", "RankPast2":
			sb.content_margin_left = 14.0
			sb.content_margin_right = 14.0
			sb.content_margin_top = 10.0
			sb.content_margin_bottom = 10.0
		_:
			pass


func _apply_glass_tile(tile: Control) -> void:
	var light := GlassStyle.is_light()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.42) if light else Color(1, 1, 1, 0.07)
	sb.border_color = Color(0.05, 0.06, 0.1, 0.12) if light else Color(1, 1, 1, 0.13)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	tile.add_theme_stylebox_override("panel", sb)


func _find_descendant_named(root: Node, target_name: String) -> Control:
	for child in root.get_children():
		if child is Control and String(child.name) == target_name:
			return child as Control
		var found := _find_descendant_named(child, target_name)
		if found != null:
			return found
	return null


## 头像/角色展示边框：细 1px 主题色描边 + 克制圆角
func _apply_avatar_theme() -> void:
	var light := GlassStyle.is_light()
	var ring := _avatar_ring_color()
	for node in [%CharaCardBorder, %ProfileAvatarBorder, avatar_preview]:
		var sb := node.get_theme_stylebox("panel") as StyleBoxFlat
		if sb == null:
			continue
		sb.set_corner_radius_all(4)
		sb.set_border_width_all(1)
		sb.border_color = Color(ring.r, ring.g, ring.b, 0.8 if light else 0.9)
		sb.shadow_size = 8
		sb.shadow_color = Color(0, 0, 0, 0.14) if light else Color(0, 0, 0, 0.30)
	# 头像圆形裁剪 shader 的圆角也收敛
	var avatar_mat := %ProfileAvatar.material as ShaderMaterial
	if avatar_mat != null:
		avatar_mat.set_shader_parameter("corner_radius", 4.0)


## 底部导航：半透明玻璃底栏 + 主题色选中态
func _apply_navi_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var panel_sb := %Navi.get_theme_stylebox("panel") as StyleBoxFlat
	if panel_sb != null:
		panel_sb.bg_color = Color(1, 1, 1, 0.58) if light else Color(0.031, 0.035, 0.051, 0.58)
		panel_sb.border_color = Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.15)
		panel_sb.set_border_width_all(0)
		panel_sb.border_width_top = 1
		panel_sb.set_corner_radius_all(4)
		panel_sb.shadow_color = Color(0, 0, 0, 0.16) if light else Color(0, 0, 0, 0.38)
		panel_sb.shadow_size = 12
	var normal := %ProfileBtn.get_theme_stylebox("normal") as StyleBoxFlat
	if normal != null:
		normal.bg_color = Color(1, 1, 1, 0.22) if light else Color(1, 1, 1, 0.04)
		normal.set_border_width_all(0)
		normal.set_corner_radius_all(4)
	var pressed := %ProfileBtn.get_theme_stylebox("pressed") as StyleBoxFlat
	if pressed != null:
		pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.18 if light else 0.22)
		pressed.border_color = Color(accent.r, accent.g, accent.b, 0.65)
		pressed.set_border_width_all(0)
		pressed.border_width_bottom = 2
		pressed.set_corner_radius_all(4)
	var hover := %ProfileBtn.get_theme_stylebox("hover") as StyleBoxFlat
	if hover != null:
		hover.bg_color = Color(accent.r, accent.g, accent.b, 0.10 if light else 0.12)
		hover.border_color = Color(accent.r, accent.g, accent.b, 0.45)
		hover.set_border_width_all(0)
		hover.border_width_bottom = 1
		hover.set_corner_radius_all(4)
	var hover_pressed := %ProfileBtn.get_theme_stylebox("hover_pressed") as StyleBoxFlat
	if hover_pressed != null:
		hover_pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.18 if light else 0.22)
		hover_pressed.border_color = Color(accent.r, accent.g, accent.b, 0.65)
		hover_pressed.set_border_width_all(0)
		hover_pressed.border_width_bottom = 2
		hover_pressed.set_corner_radius_all(4)
	var focus := %ProfileBtn.get_theme_stylebox("focus") as StyleBoxFlat
	if focus != null:
		focus.bg_color = Color(0, 0, 0, 0)
		focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
		focus.set_border_width_all(2)
		focus.set_corner_radius_all(4)
	for btn in [%ProfileBtn, %HistoryBtn, %EditBtn]:
		btn.add_theme_color_override("icon_normal_color", GlassStyle.text_secondary())
		btn.add_theme_color_override("icon_pressed_color", accent_text)
		btn.add_theme_color_override("icon_hover_color", accent_text)


## 历史页顶部筛选按钮：统一为半透明玻璃胶囊按钮
func _apply_history_theme() -> void:
	var light := GlassStyle.is_light()
	var accent := GlassStyle.accent_fill("violet")
	var accent_text := GlassStyle.accent_text("violet")
	var normal := _make_state_box(Color(1, 1, 1, 0.28) if light else Color(1, 1, 1, 0.05),
		Color(0.05, 0.06, 0.1, 0.14) if light else Color(1, 1, 1, 0.14))
	var pressed := _make_state_box(Color(accent.r, accent.g, accent.b, 0.20),
		Color(accent.r, accent.g, accent.b, 0.65))
	var hover := _make_state_box(Color(accent.r, accent.g, accent.b, 0.10),
		Color(accent.r, accent.g, accent.b, 0.45))
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = Color(accent.r, accent.g, accent.b, 0.8)
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	for btn in [%RecentPlayBtn, %BestPlayBtn, %MostPlayBtn]:
		btn.custom_minimum_size = Vector2(140, 44)
		btn.add_theme_stylebox_override("normal", normal)
		btn.add_theme_stylebox_override("pressed", pressed)
		btn.add_theme_stylebox_override("hover", hover)
		btn.add_theme_stylebox_override("hover_pressed", pressed)
		btn.add_theme_stylebox_override("focus", focus)
		var idle_color := GlassStyle.text_secondary()
		var active_color := accent_text if light else GlassStyle.text_primary()
		btn.add_theme_color_override("font_color", idle_color)
		btn.add_theme_color_override("font_hover_color", GlassStyle.text_primary())
		btn.add_theme_color_override("font_pressed_color", active_color)
		btn.add_theme_color_override("font_hover_pressed_color", active_color)
		btn.add_theme_color_override("font_focus_color", GlassStyle.text_primary())


func _make_state_box(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 16.0
	sb.content_margin_right = 16.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	return sb


## 静态页面字体统一：按节点角色套用 GlassStyle 字体，并收敛过大字号
func _apply_page_fonts() -> void:
	_apply_fonts_recursive(%PageContent)
	_apply_fonts_recursive(%Navi)


func _apply_fonts_recursive(node: Node) -> void:
	if node != %PageContent and node.has_method("apply_theme"):
		return
	if node is Label:
		var label := node as Label
		var label_name := String(label.name)
		if DISPLAY_FONT_RULES.has(label_name):
			var rule: Array = DISPLAY_FONT_RULES[label_name]
			GlassStyle.apply_font(label, String(rule[0]), int(rule[1]))
			if label_name in ["ProfileNameText", "RankTotalValue", "RankPastValue", "RankPast2Value", "GradeRingDominant"]:
				label.add_theme_color_override("font_color", GlassStyle.display_text_color())
			elif label_name in ["ProfilePPText", "CollectProgress"]:
				label.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
		elif label_name == "GradeHeaderCaption":
			GlassStyle.apply_font(label, "semibold", 32)
			label.add_theme_color_override("font_color", GlassStyle.text_primary())
		elif label_name.begins_with("GradeCount"):
			GlassStyle.apply_font(label, "semibold", 22)
			label.add_theme_color_override("font_color", GlassStyle.text_primary())
		elif label_name == "HistoryPp":
			GlassStyle.apply_font(label, "semibold", 22)
			label.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
		elif label_name.begins_with("Stat") and not label_name.ends_with("Caption"):
			GlassStyle.apply_font(label, "semibold", 26)
		elif label_name == "Title":
			GlassStyle.apply_font(label, "semibold", 22)
		else:
			var font_size := label.get_theme_font_size("font_size")
			if font_size <= 0:
				font_size = 16
			if label.theme_type_variation == &"LabelAccent":
				GlassStyle.apply_font(label, "label", maxi(font_size, 15))
			elif label.theme_type_variation == &"LabelSecondary" or label.theme_type_variation == &"LabelMuted":
				GlassStyle.apply_font(label, "medium", maxi(font_size, 15))
			else:
				font_size = maxi(font_size, 15)
				var kind := "semibold" if font_size >= 26 else ("medium" if font_size >= 18 else "regular")
				GlassStyle.apply_font(label, kind, font_size)
	elif node is Button:
		var btn := node as Button
		var font_size := btn.get_theme_font_size("font_size")
		if font_size <= 0:
			font_size = 18
		font_size = clampi(font_size, 16, 20)
		var kind := "semibold" if btn.theme_type_variation == &"ButtonPrimary" else "medium"
		GlassStyle.apply_font(btn, kind, font_size)
	elif node is LineEdit or node is TextEdit:
		var input := node as Control
		var font_size := maxi(input.get_theme_font_size("font_size"), 18)
		GlassStyle.apply_font(input, "regular", font_size)
	elif node is RichTextLabel:
		var rtl := node as RichTextLabel
		rtl.add_theme_font_override("normal_font", GlassStyle.font("regular", 20))
		rtl.add_theme_font_override("bold_font", GlassStyle.font("semibold", 20))
		rtl.add_theme_font_size_override("normal_font_size", 20)
		rtl.add_theme_font_size_override("bold_font_size", 20)
		rtl.add_theme_color_override("default_color", GlassStyle.text_primary())
	for child in node.get_children():
		_apply_fonts_recursive(child)


## 设置面板 bg + border
func _set_panel(node: Control, bg: Color, border: Color) -> void:
	if not node:
		return
	var sb := node.get_theme_stylebox("panel")
	sb.bg_color = bg
	sb.border_color = border

## 仅设置面板 border（保留原 bg）
func _set_panel_border(node: Control, border: Color) -> void:
	if not node:
		return
	node.get_theme_stylebox("panel").border_color = border

## 仅设置面板 border，并保留该 StyleBox 原有的 border alpha。
## 头像描边的 alpha 是刻意调过的（头像 0.9 / 角色卡 0.7），刷主题色时不能被冲掉。
func _set_panel_border_keep_alpha(node: Control, border: Color) -> void:
	if not node:
		return
	var sb := node.get_theme_stylebox("panel")
	sb.border_color = Color(border.r, border.g, border.b, sb.border_color.a)

## 头像/角色卡外圈描边的颜色：深色用亮调强调色，浅色用强调色本身
func _avatar_ring_color() -> Color:
	if ThemeMGR.get_appearance() == "light":
		return ThemeMGR.get_color("primary")
	return ThemeMGR.get_color("primary_light")

## 设置按钮某状态的 bg + border
func _set_btn(btn: Button, state: String, bg: Color, border: Color) -> void:
	if not btn:
		return
	var sb := btn.get_theme_stylebox(state)
	sb.bg_color = bg
	sb.border_color = border

## 仅设置按钮某状态的 border（保留原 bg 和 border alpha）
func _set_btn_border(btn: Button, state: String, border: Color) -> void:
	if not btn:
		return
	var sb := btn.get_theme_stylebox(state)
	sb.border_color = Color(border.r, border.g, border.b, sb.border_color.a)

# ========== Navi → PageContent 切换 ==========

func _on_navi_profile_pressed() -> void:
	%PageContent.current_tab = TAB_PROFILE

func _on_navi_history_pressed() -> void:
	%PageContent.current_tab = TAB_HISTORY

func _on_navi_edit_pressed() -> void:
	if _is_public_mode():
		return
	%PageContent.current_tab = TAB_EDIT

func _sync_navi_selection(tab_idx: int) -> void:
	%ProfileBtn.button_pressed = (tab_idx == TAB_PROFILE)
	%HistoryBtn.button_pressed = (tab_idx == TAB_HISTORY)
	%EditBtn.button_pressed = (tab_idx == TAB_EDIT)

# ========== History TopBar → List 切换 + z_index ==========

func _on_recent_play_pressed() -> void:
	_switch_history_list(LIST_RECENT, %RecentPlayBtn)

func _on_best_play_pressed() -> void:
	_switch_history_list(LIST_BEST, %BestPlayBtn)

func _on_most_play_pressed() -> void:
	_switch_history_list(LIST_MOST, %MostPlayBtn)

## 切换 History/List 的 tab，并把激活按钮 z_index 抬到 1，其余压回 0
## 避免相邻按钮 stylebox 超边界部分被遮挡。
## 列表数据不在这里加载：统一由 HistoryTabs.tab_changed 触发，避免两条入口各写一遍。
func _switch_history_list(tab_idx: int, active_btn: Button) -> void:
	if tab_idx < %HistoryTabs.get_tab_count():
		%HistoryTabs.current_tab = tab_idx
	_sync_topbtn_z_index(active_btn)
	# current_tab 未变化时 TabContainer 不会发 tab_changed，这里补一次（内部有已加载标记去重）
	_ensure_history_loaded()

## PageContent 切页：进入历史页时补加载当前列表。
## 历史页的三个列表都是懒加载，原先只有 TopBtns 的 pressed 会触发加载，
## 从 Navi/HistoryBtn、Tab 键或程序化切页进来时列表一直空白，
## 玩家必须再点一下上面的按钮才「刷新」出来——这就是本 bug 的根因。
func _on_page_tab_changed(tab_idx: int) -> void:
	if tab_idx != TAB_HISTORY:
		return
	_sync_topbtn_z_index(_topbtn_for_list(%HistoryTabs.current_tab))
	_ensure_history_loaded()

## HistoryTabs 切换（TopBtns 点击 / 键盘 / 程序化）时同步按钮高亮并补加载
func _on_history_tab_changed(tab_idx: int) -> void:
	_sync_topbtn_z_index(_topbtn_for_list(tab_idx))
	_ensure_history_loaded()

## 历史列表索引 → 对应的高亮按钮
func _topbtn_for_list(tab_idx: int) -> Button:
	match tab_idx:
		LIST_BEST:
			return %BestPlayBtn
		LIST_MOST:
			return %MostPlayBtn
		_:
			return %RecentPlayBtn

## 按当前选中的历史列表补加载对应成绩（已加载/加载中的列表内部会自行去重）。
## 未登录或离线时 _load_* 会先渲染缓存再返回，不会留下「永远空白」的状态。
## 只在历史页可见时加载：切到 Profile/Edit 时不必为不可见列表打接口。
func _ensure_history_loaded() -> void:
	if %PageContent.current_tab != TAB_HISTORY:
		return
	match %HistoryTabs.current_tab:
		LIST_BEST:
			if not bool(_history_loaded.get("best", false)):
				_load_best_scores()
		LIST_MOST:
			if not bool(_history_loaded.get("most", false)):
				_load_most_played()
		_:
			if not bool(_history_loaded.get("recent", false)):
				_load_recent_scores()
	_schedule_history_edge_check(_history_kind_for_tab(%HistoryTabs.current_tab))

func _sync_topbtn_z_index(active_btn: Button) -> void:
	%RecentPlayBtn.z_index = 1 if %RecentPlayBtn == active_btn else 0
	%BestPlayBtn.z_index = 1 if %BestPlayBtn == active_btn else 0
	%MostPlayBtn.z_index = 1 if %MostPlayBtn == active_btn else 0

# ========== 公开玩家资料查看 ==========

## 请求查看指定公开玩家资料（可在视图尚未懒加载时调用）
static func request_public_view(username: String, seed_data: Dictionary = {}) -> void:
	var target := username.strip_edges()
	if target.is_empty():
		GLogger.warning("ProfileView.request_public_view: 用户名为空", "ProfileView")
		return
	var view := _get_ready_view()
	if view != null:
		_clear_pending_request()
		view.show_public_user(target, seed_data)
		return
	_pending_mode = PENDING_MODE_PUBLIC
	_pending_username = target
	_pending_seed = seed_data.duplicate(true)

## 请求查看本人资料（可在视图尚未懒加载时调用）
static func request_self_view() -> void:
	var view := _get_ready_view()
	if view != null:
		_clear_pending_request()
		view.show_self_user()
		return
	_pending_mode = PENDING_MODE_SELF
	_pending_username = ""
	_pending_seed = {}

## 取已创建且就绪的 ProfileView 实例，未就绪返回 null
static func _get_ready_view() -> ProfileView:
	var view = GlobalNodes.profile_view
	if view == null or not is_instance_valid(view) or not view.is_node_ready():
		return null
	return view as ProfileView

static func _clear_pending_request() -> void:
	_pending_mode = PENDING_MODE_NONE
	_pending_username = ""
	_pending_seed = {}

## 消费待处理入口：视图首次创建或入场时应用
func _apply_pending_request() -> void:
	var mode := _pending_mode
	if mode == PENDING_MODE_NONE:
		return
	var username := _pending_username
	var seed_data := _pending_seed
	_clear_pending_request()
	if mode == PENDING_MODE_PUBLIC:
		show_public_user(username, seed_data)
	elif mode == PENDING_MODE_SELF:
		show_self_user()
	else:
		GLogger.warning("ProfileView: 未知的待处理展示模式 %d" % mode, "ProfileView")

## 当前是否处于他人资料模式
func _is_public_mode() -> bool:
	return _viewing_other

## 进入指定公开玩家的资料页：立即展示 seed 与本地缓存，再在线刷新
func show_public_user(username: String, seed_data: Dictionary = {}) -> void:
	var target := username.strip_edges()
	if target.is_empty():
		GLogger.warning("ProfileView.show_public_user: 用户名为空", "ProfileView")
		return
	_viewing_other = true
	_target_username = target
	_public_gen += 1
	var gen := _public_gen
	%EditBtn.visible = false
	if %PageContent.current_tab == TAB_EDIT:
		%PageContent.current_tab = TAB_PROFILE
	%PageContent.set_tab_hidden(TAB_EDIT, true)
	%RankPast.visible = false
	%RankPast2.visible = false
	var normalized_seed := _normalize_public_seed(seed_data)
	var cached_profile: Dictionary = AuthManager.peek_cached_public_profile(target)
	var cached_stats: Dictionary = AuthManager.peek_cached_public_profile_stats(target)
	_public_profile_data = _merge_public_profile(cached_profile, normalized_seed)
	if not cached_stats.is_empty():
		_public_stats_data = cached_stats.duplicate(true)
	else:
		_public_stats_data = {}
	_sync_navi_selection(%PageContent.current_tab)
	_reset_history_lists()
	_render_public_display()
	_apply_public_avatar(str(_public_profile_data.get("avatarUrl", "")), gen)
	_ensure_history_loaded()
	if ServiceHub.net != null and ServiceHub.net.is_online:
		_fetch_public_profile(target, gen)
		_fetch_public_profile_stats(target, gen)
	else:
		GLogger.debug("ProfileView: 离线，仅展示公开玩家缓存 (%s)" % target, "ProfileView")

## 切回本人资料页：恢复本人数据、头像与编辑入口，并刷新历史列表
func show_self_user() -> void:
	_viewing_other = false
	_target_username = ""
	_public_gen += 1
	_public_profile_data = {}
	_public_stats_data = {}
	%EditBtn.visible = true
	%PageContent.set_tab_hidden(TAB_EDIT, false)
	%RankPast.visible = true
	%RankPast2.visible = true
	if not _self_data.is_empty():
		_apply_display_data(_self_data)
		_refresh_yearly_ranks(true)
	if _self_avatar_texture != null:
		_apply_avatar_texture(_self_avatar_texture)
	else:
		_apply_avatar_texture(DEFAULT_AVATAR)
	_sync_navi_selection(%PageContent.current_tab)
	_reset_history_lists()
	_ensure_history_loaded()
	_load_drafts()

## 统一 seed 字段名（兼容驼峰与下划线），过滤空值与占位符
func _normalize_public_seed(seed_data: Dictionary) -> Dictionary:
	var out := {}
	var display_raw: Variant = seed_data.get("displayName", null)
	if display_raw == null:
		display_raw = seed_data.get("display_name", null)
	if display_raw != null:
		var display_name := str(display_raw).strip_edges()
		if not display_name.is_empty() and display_name != "<null>":
			out["displayName"] = display_name
	var avatar_raw: Variant = seed_data.get("avatarUrl", null)
	if avatar_raw == null:
		avatar_raw = seed_data.get("avatar_url", null)
	if avatar_raw != null:
		var avatar_url := str(avatar_raw).strip_edges()
		if not avatar_url.is_empty() and avatar_url != "<null>":
			out["avatarUrl"] = avatar_url
	if seed_data.has("bio") and seed_data["bio"] != null:
		var bio := str(seed_data["bio"])
		out["bio"] = "" if bio == "<null>" else bio
	return out

## 缓存资料与 seed 合并：seed 的非空字段优先，缺失字段保留缓存值
func _merge_public_profile(cached: Dictionary, seed_data: Dictionary) -> Dictionary:
	var merged := cached.duplicate(true)
	for key in ["displayName", "avatarUrl", "bio"]:
		var raw: Variant = seed_data.get(key, null)
		if raw == null:
			continue
		var text := str(raw)
		if text.is_empty() or text == "<null>":
			continue
		merged[key] = text
	return merged

## 拉取公开玩家资料并回写缓存
func _fetch_public_profile(username: String, gen: int) -> void:
	if ServiceHub.auth == null:
		GLogger.warning("ProfileView: AuthManager 不可用，无法获取公开玩家资料", "ProfileView")
		return
	var result: Dictionary = await ServiceHub.auth.get_public_profile(username)
	if not is_instance_valid(self):
		return
	if gen != _public_gen or not _is_public_mode() or username != _target_username:
		return
	if not result.get("ok", false) or not result.data is Dictionary:
		GLogger.warning("Failed to load public profile (%s): %s" % [username, str(result.get("error", ""))], "ProfileView")
		return
	var data: Dictionary = result.data
	AuthManager.write_cached_public_profile(username, data)
	_public_profile_data = data.duplicate(true)
	_render_public_display()
	_apply_public_avatar(str(_public_profile_data.get("avatarUrl", "")), gen)

## 拉取公开玩家统计并回写缓存
func _fetch_public_profile_stats(username: String, gen: int) -> void:
	if ServiceHub.auth == null:
		GLogger.warning("ProfileView: AuthManager 不可用，无法获取公开玩家统计", "ProfileView")
		return
	var result: Dictionary = await ServiceHub.auth.get_public_profile_stats(username)
	if not is_instance_valid(self):
		return
	if gen != _public_gen or not _is_public_mode() or username != _target_username:
		return
	if not result.get("ok", false) or not result.data is Dictionary:
		GLogger.warning("Failed to load public profile stats (%s): %s" % [username, str(result.get("error", ""))], "ProfileView")
		return
	var data: Dictionary = result.data
	AuthManager.write_cached_public_profile_stats(username, data)
	_public_stats_data = data.duplicate(true)
	_render_public_display()

## 将当前公开资料 / 统计映射为展示页数据结构并刷新
func _render_public_display() -> void:
	_apply_display_data(_build_public_display_data(_public_profile_data, _public_stats_data, _target_username))

## 公开接口字段 → ProfileView 现有展示字段
func _build_public_display_data(profile: Dictionary, stats: Dictionary, username: String) -> Dictionary:
	var display_name := ""
	var display_raw: Variant = profile.get("displayName", null)
	if display_raw != null:
		display_name = str(display_raw).strip_edges()
	if display_name.is_empty() or display_name == "<null>":
		display_name = username
	var bio := ""
	var bio_raw: Variant = profile.get("bio", null)
	if bio_raw != null:
		bio = str(bio_raw)
		if bio == "<null>":
			bio = ""
	var avatar_url := ""
	var avatar_raw: Variant = profile.get("avatarUrl", null)
	if avatar_raw != null:
		avatar_url = str(avatar_raw)
	var global_rank: Variant = stats.get("globalRank", null)
	var rank := 0
	if global_rank != null and int(global_rank) > 0:
		rank = int(global_rank)
	return {
		"name": username,
		"display_name": display_name,
		"bio": bio,
		"avatar_url": avatar_url,
		"pp": float(stats.get("totalPp", 0.0)),
		"rank": rank,
		"ranked_players": int(stats.get("rankedPlayers", 0)),
		"total_plays": int(stats.get("totalPlays", 0)),
		"unique_charts": int(stats.get("uniqueCharts", 0)),
		"accuracy": float(stats.get("avgAccuracy", 0.0)) * 100.0,
		"avg_score": float(stats.get("avgScore", 0.0)),
		"avg_pp": float(stats.get("avgPp", 0.0)),
		"best_pp": float(stats.get("bestPp", 0.0)),
		"max_combo": int(stats.get("maxCombo", 0)),
		"play_duration_ms": int(stats.get("playDurationMs", 0)),
		"grades": _group_grades(stats.get("gradeDistribution", {})),
		"judgments": _parse_judgments(stats.get("judgmentDistribution", {})),
	}

## 公开头像：先读本地图片缓存，再在线刷新；背景/目标切换后丢弃旧回调
func _apply_public_avatar(avatar_url: String, gen: int) -> void:
	var trimmed := avatar_url.strip_edges()
	if trimmed.is_empty():
		_apply_avatar_texture(DEFAULT_AVATAR)
		return
	if ServiceHub.net == null:
		GLogger.warning("ProfileView: NetManager 不可用，无法加载公开玩家头像", "ProfileView")
		_apply_avatar_texture(DEFAULT_AVATAR)
		return
	var url := trimmed
	if not url.begins_with("http://") and not url.begins_with("https://"):
		url = "%s%s" % [ServiceHub.net.server_url, url]
	_apply_avatar_texture(DEFAULT_AVATAR)
	HttpImageLoader.load_cached(url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _public_gen or not _is_public_mode():
			return
		if tex != null:
			_apply_avatar_texture(tex)
	)
	if not ServiceHub.net.is_online:
		return
	HttpImageLoader.load(url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _public_gen or not _is_public_mode():
			return
		if tex != null:
			_apply_avatar_texture(tex)
	)

## 原始评级分布按字母前缀分组为 S/A/B/C/D/F
func _group_grades(raw_dist: Variant) -> Dictionary:
	var grouped := {"S": 0, "A": 0, "B": 0, "C": 0, "D": 0, "F": 0}
	if not raw_dist is Dictionary:
		return grouped
	var dist := raw_dist as Dictionary
	for rank_key in dist:
		var count := int(dist[rank_key])
		var rank_str := str(rank_key).to_upper()
		if rank_str == "Ω" or rank_str.begins_with("S"):
			grouped["S"] += count
		elif rank_str.begins_with("A"):
			grouped["A"] += count
		elif rank_str.begins_with("B"):
			grouped["B"] += count
		elif rank_str.begins_with("C"):
			grouped["C"] += count
		elif rank_str.begins_with("D"):
			grouped["D"] += count
		elif rank_str.begins_with("F"):
			grouped["F"] += count
	return grouped

## 原始判定分布：服务端键名大小写不敏感，只取界面需要的五项
func _parse_judgments(raw_dist: Variant) -> Dictionary:
	var parsed := {"perfect": 0, "great": 0, "good": 0, "bad": 0, "miss": 0}
	if not raw_dist is Dictionary:
		return parsed
	var dist := raw_dist as Dictionary
	for key in dist:
		var k := str(key).to_lower()
		if parsed.has(k):
			parsed[k] = int(dist[key])
	return parsed

## 清空三个历史列表并重置已加载 / 加载中标记
func _reset_history_lists() -> void:
	for kind in HISTORY_KINDS:
		_reset_history_list(kind)

## 重置单个历史列表的分页状态并清空其虚拟列表（保留池）
func _reset_history_list(kind: String) -> void:
	_history_gen[kind] = int(_history_gen.get(kind, 0)) + 1
	_history_records[kind] = []
	_history_total[kind] = 0
	_history_loaded[kind] = false
	_history_loading[kind] = false
	_history_exhausted[kind] = false
	var vl: VirtualListLib = _history_vlists.get(kind, null)
	if vl != null:
		vl.clear()

## 公开玩家成绩缓存 key（按目标用户名小写隔离）
func _public_records_cache_key(username: String, kind: String) -> String:
	return "public_records|%s|%s" % [username.strip_edges().to_lower(), kind]

# ========== 资料显示（由 PlayerInfoContent 调用） ==========

## 从 PlayerInfoContent 传入本人玩家数据：始终保存快照，他人模式只存不应用
func update_display(data: Dictionary) -> void:
	_self_data = data.duplicate(true)
	if _viewing_other:
		return
	_apply_display_data(data)

## 把一套玩家展示数据渲染到 Profile 页
func _apply_display_data(data: Dictionary) -> void:
	var display_name := _display_name_text(data)
	%ProfileNameText.text = display_name
	_refresh_pp_texts(data)
	_refresh_description_text(data)
	_update_stats(data)
	# 同步 History 页统计：各评级数量
	var grades: Dictionary = _dict_field(data, "grades")
	%GradeCountS.text = str(int(grades.get("S", 0)))
	%GradeCountA.text = str(int(grades.get("A", 0)))
	%GradeCountB.text = str(int(grades.get("B", 0)))
	%GradeCountC.text = str(int(grades.get("C", 0)))
	%GradeCountD.text = str(int(grades.get("D", 0)))
	%GradeCountF.text = str(int(grades.get("F", 0)))
	_grades = grades
	_render_grade_mix()
	_judgments = _dict_field(data, "judgments")
	_render_judgment_mix()
	# 同步 Edit 页输入框为当前值（他人模式不触碰本人编辑草稿）。
	# 简介正在编辑时跳过：资料刷新带的是服务端旧值（刚保存完那次也不例外），
	# 直接写回会把用户没保存的草稿冲掉。
	if not _viewing_other:
		%NicknameEdit.text = _raw_display_name(data)
		if not _desc_dirty:
			_write_multiline(%DescEdit, _raw_bio(data))
	_update_level(data)
	_update_total_rank(data)
	_last_pp = float(data.get("pp", 0.0))
	_refresh_yearly_ranks()

## 原始展示名：优先 display_name，其次 name；用于编辑框等不应写入占位译文的场景
func _raw_display_name(data: Dictionary) -> String:
	var display_name_raw = data.get("display_name", "")
	var display_name := str(display_name_raw) if display_name_raw != null else ""
	if display_name.is_empty() or display_name == "<null>":
		var name_raw = data.get("name", "")
		display_name = str(name_raw) if name_raw != null else ""
	if display_name.is_empty() or display_name == "Anonymous Player":
		return ""
	return display_name


## 展示名：缺失或默认占位时显示本地化未知玩家
func _display_name_text(data: Dictionary) -> String:
	var display_name := _raw_display_name(data)
	return display_name if not display_name.is_empty() else I18n.t("未知玩家")


## 展示名是否为默认占位（未登录未知玩家）
func _is_placeholder_player_name(display_name: String) -> bool:
	return display_name.is_empty() or display_name == "Anonymous Player" \
		or display_name == I18n.t("未知玩家")


## PP 数值格式；单位走词典，统一关闭标签自动翻译后由此处输出当前语言译文
func _pp_text(pp: float) -> String:
	return I18n.fmt("%.2f pp", [pp])


func _refresh_pp_texts(data: Dictionary) -> void:
	var pp := float(data.get("pp", 0.0))
	%ProfilePPText.text = _pp_text(pp)
	%HistoryPp.text = _pp_text(pp)


## 简介文本：原始简介数据不翻译，空简介与残留占位文案按当前语言显示占位词条
func _raw_bio(data: Dictionary) -> String:
	var bio_raw = data.get("bio", "")
	var bio := str(bio_raw) if bio_raw != null else ""
	if bio == "<null>" or bio == BIO_PLACEHOLDER or bio == I18n.t(BIO_PLACEHOLDER):
		return ""
	return bio


func _refresh_description_text(data: Dictionary) -> void:
	var bio := _raw_bio(data)
	%ProfileDescription.text = bio if not bio.is_empty() else I18n.t(BIO_PLACEHOLDER)


# ========== 等级进度条与排名卡片 ==========

## 等级与进度：level = floor(sqrt(pp))，progress = (pp - level²) / ((level+1)² - level²)
func _update_level(data: Dictionary) -> void:
	var pp := maxf(0.0, float(data.get("pp", 0.0)))
	var lvl := int(floor(sqrt(pp)))
	var threshold := float(lvl) * float(lvl)
	var span := float(lvl + 1) * float(lvl + 1) - threshold
	var progress := clampf((pp - threshold) / span, 0.0, 1.0) if span > 0.0 else 0.0
	%ProfileLevelText.text = I18n.fmt("Level %d", [lvl])
	var bar: ProgressBar = %ProfileLevelingBar
	bar.min_value = 0.0
	bar.max_value = 100.0
	bar.value = progress * 100.0
	bar.show_percentage = true

## 总榜名次来自 me/stats 的 globalRank，右侧补充上榜总人数（rankedPlayers）
func _update_total_rank(data: Dictionary) -> void:
	var rank_val: Variant = data.get("rank", 0)
	_display_rank = int(rank_val) if rank_val != null and int(rank_val) > 0 else 0
	%RankTotalValue.text = _format_rank(rank_val)
	var ranked := int(data.get("ranked_players", 0))
	if rank_val != null and int(rank_val) > 0 and ranked > 0:
		%RankTotalCount.text = I18n.fmt("共 %s 人", [StoreIcons.format_score(ranked)])
	else:
		%RankTotalCount.text = I18n.t("完成谱面后参与排名")

## 未上榜（null / 0 / 非正数）统一显示「-」
func _format_rank(value: Variant) -> String:
	if value == null:
		return RANK_PLACEHOLDER
	var r := int(value)
	return "#%d" % r if r > 0 else RANK_PLACEHOLDER

## 年度榜按服务端 UTC+8 自然年划分，本地先按同一口径摆好「当前年 + 上一年」占位年份；
## 接口返回后再用响应里的年份覆盖（服务端才是年份真相）。
func _init_rank_year_labels() -> void:
	var y := _current_utc8_year()
	%RankPastYear.text = I18n.fmt("%d 年度", [y])
	%RankPast2Year.text = I18n.fmt("%d 年度", [y - 1])

func _current_utc8_year() -> int:
	# get_datetime_dict_from_unix_time 没有 utc 形参（4.7）：时间戳本身按 UTC 解释，
	# 因此先 +8h 再取年份，得到的就是 UTC+8 的当前年，与服务端年度榜划分一致。
	var shifted := int(Time.get_unix_time_from_system()) + 8 * 3600
	return int(Time.get_datetime_dict_from_unix_time(shifted).get("year", 2026))

## 排名缓存失效：只清 key，等随后必然到来的 update_display 重新拉取，避免同一次刷新打两次接口
func _on_rank_score_uploaded(_midi_hash: String) -> void:
	_ranks_cache_key = ""

func _on_rank_auth_changed(_user_data: Variant) -> void:
	_ranks_cache_key = ""
	_ranks_cache = []
	_last_yearly_ranks = []
	_ranks_from_cache = false

## 登录态变化：草稿列表整体作废并重拉。
## 登出时必须清空，否则会残留上一个账号的草稿清单（DraftManager 已清空内存，
## 这里只是同步 UI）。
func _on_drafts_auth_changed(_user_data: Variant) -> void:
	_drafts = []
	_drafts_loaded = false
	_render_drafts()
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		_load_drafts(true)

## 恢复到在线后补拉一次草稿（离线时列表停在缓存/空态）
func _on_drafts_online_changed(online: bool, _message: String) -> void:
	if online and not _drafts_loaded:
		_load_drafts(true)

## 游戏内刚上传了草稿：重拉列表，玩家切到个人页就能看到
func _on_chart_draft_uploaded(_midi_hash: String) -> void:
	_load_drafts(true)

func _on_rank_online_changed(online: bool, _message: String) -> void:
	_ranks_cache_key = ""
	if not online and not _ranks_from_cache:
		_set_yearly_rank_values(RANK_PLACEHOLDER, RANK_PLACEHOLDER)

## 拉取当前用户最近两年的年度名次。force 用于每次进入详情页时绕过缓存取新值。
func _refresh_yearly_ranks(force: bool = false) -> void:
	if _is_public_mode():
		return
	if _ranks_busy:
		return
	_ranks_from_cache = false
	var logged_in := ServiceHub.auth != null and ServiceHub.auth.is_logged_in
	var online := ServiceHub.net != null and ServiceHub.net.is_online

	# ① 先渲染缓存的年度名次（SWR 的 stale 部分）
	if OnlineCache.is_enabled() and logged_in:
		var offline_mode := ServiceHub.net != null \
			and ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
		if not offline_mode or OnlineCache.show_when_offline():
			var entry := OnlineCache.read(_CACHE_NS, "ranks", true)
			var payload: Variant = OnlineCache.payload_of(entry, null)
			if payload is Array:
				var cached_ranks: Array = payload
				_ranks_cache = cached_ranks.duplicate(true)
				_apply_yearly_ranks(_ranks_cache)
				_ranks_from_cache = true

	if not logged_in or not online:
		_ranks_cache_key = ""
		_ranks_cache = []
		if not _ranks_from_cache:
			_set_yearly_rank_values(RANK_PLACEHOLDER, RANK_PLACEHOLDER)
		return
	var username := str(ServiceHub.auth.current_user.get("username", ""))
	var key := "%s|%s" % [username, "%.2f" % _last_pp]
	if not force and key == _ranks_cache_key:
		# 缓存名次已上屏时不要被空的内存缓存刷成 placeholder
		if not _ranks_from_cache:
			_apply_yearly_ranks(_ranks_cache)
		return
	_ranks_busy = true
	# 语句形式调用协程＝合法的即发即忘；结果由函数内部异步处理
	_fetch_yearly_ranks(key, username)

func _fetch_yearly_ranks(key: String, username: String) -> void:
	var result: Dictionary = await ServiceHub.auth.get_my_rankings()
	_ranks_busy = false
	if not is_instance_valid(self):
		return
	# 请求期间切换账号 / 登出：丢弃过期结果
	var current := ""
	if ServiceHub.auth and ServiceHub.auth.is_logged_in:
		current = str(ServiceHub.auth.current_user.get("username", ""))
	if current != username:
		return
	if not result.get("ok", false) or not result.data is Dictionary:
		GLogger.warning("Failed to load yearly rankings: %s" % str(result.get("error", "")), "ProfileView")
		# 失败也记下这一代 key，避免同一次资料刷新里反复重试；网络/登录态变化会重新失效
		_ranks_cache_key = key
		_ranks_cache = []
		if not _ranks_from_cache:
			_set_yearly_rank_values(RANK_PLACEHOLDER, RANK_PLACEHOLDER)
		return
	var raw: Variant = result.data.get("ranks", null)
	var ranks: Array = []
	if raw is Array:
		ranks = raw
	_ranks_cache = ranks
	_ranks_cache_key = key
	OnlineCache.write(_CACHE_NS, "ranks", ranks, true)
	_ranks_from_cache = false
	_apply_yearly_ranks(_ranks_cache)

## 名次按年份降序：ranks[0] = 当前年，ranks[1] = 上一年
func _apply_yearly_ranks(ranks: Array) -> void:
	_last_yearly_ranks = ranks.duplicate(true)
	var first: Dictionary = {}
	var second: Dictionary = {}
	if ranks.size() > 0 and ranks[0] is Dictionary:
		first = ranks[0]
	if ranks.size() > 1 and ranks[1] is Dictionary:
		second = ranks[1]
	if not first.is_empty():
		%RankPastYear.text = I18n.fmt("%d 年度", [int(first.get("year", 0))])
	if not second.is_empty():
		%RankPast2Year.text = I18n.fmt("%d 年度", [int(second.get("year", 0))])
	_set_yearly_rank_values(_format_rank(first.get("rank", null)),
		_format_rank(second.get("rank", null)))

func _set_yearly_rank_values(current_year_rank: String, previous_year_rank: String) -> void:
	%RankPastValue.text = current_year_rank
	%RankPast2Value.text = previous_year_rank

# ========== 排名卡片 → 全服排行榜 ==========

## 排名卡片整块可点击：进入 RankView 查看总榜或对应年度榜
func _connect_rank_cards() -> void:
	for card in [%RankTotal, %RankPast, %RankPast2]:
		var ctl := card as Control
		if ctl == null:
			GLogger.warning("ProfileView: 排名卡片节点类型不符", "ProfileView")
			continue
		ctl.mouse_filter = Control.MOUSE_FILTER_STOP
		ctl.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		ctl.tooltip_text = "查看完整排行榜"
		_ignore_mouse_recursive(ctl)
		ctl.gui_input.connect(_on_rank_card_gui_input.bind(ctl))

func _ignore_mouse_recursive(node: Node) -> void:
	for child in node.get_children():
		if child is Control:
			(child as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
		_ignore_mouse_recursive(child)

func _on_rank_card_gui_input(event: InputEvent, card: Control) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb := event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_LEFT or not mb.pressed:
		return
	if card == %RankTotal:
		_open_rank_view(0)
	elif card == %RankPast:
		var first := _year_rank_card_info(0)
		_open_rank_view(int(first.get("year", 0)), int(first.get("rank", 0)))
	elif card == %RankPast2:
		var second := _year_rank_card_info(1)
		_open_rank_view(int(second.get("year", 0)), int(second.get("rank", 0)))
	else:
		return
	card.accept_event()

## 取第 slot 张年度排名卡片的年份与名次（名次未知时为 0）
func _year_rank_card_info(slot: int) -> Dictionary:
	if slot >= 0 and slot < _last_yearly_ranks.size() and _last_yearly_ranks[slot] is Dictionary:
		var entry: Dictionary = _last_yearly_ranks[slot]
		var year := int(entry.get("year", 0))
		var rank_raw: Variant = entry.get("rank", null)
		var rank := int(rank_raw) if rank_raw != null and int(rank_raw) > 0 else 0
		if year > 0:
			return {"year": year, "rank": rank}
	return {"year": _current_utc8_year() - slot, "rank": 0}

## 当前资料页对应的用户名：他人模式取目标用户名，本人模式取当前登录账号
func _rank_view_username() -> String:
	if _is_public_mode():
		return _target_username.strip_edges()
	if ServiceHub.auth != null and ServiceHub.auth.is_logged_in:
		var user: Variant = ServiceHub.auth.current_user
		if user is Dictionary:
			return str((user as Dictionary).get("username", "")).strip_edges()
	return ""

## 已知的周期名次表：0 = 累计总榜，其余为年份
func _rank_view_rank_map(extra_year: int = 0, extra_rank: int = 0) -> Dictionary:
	var ranks := {}
	if _display_rank > 0:
		ranks[0] = _display_rank
	# 年度名次只属于当前登录账号；查看他人资料时不带自己的年度名次，避免定位到错误名次
	if not _is_public_mode():
		for raw in _last_yearly_ranks:
			if not (raw is Dictionary):
				continue
			var entry: Dictionary = raw
			var year := int(entry.get("year", 0))
			var rank_raw: Variant = entry.get("rank", null)
			if year > 0 and rank_raw != null and int(rank_raw) > 0:
				ranks[year] = int(rank_raw)
	if extra_year > 0 and extra_rank > 0:
		ranks[extra_year] = extra_rank
	return ranks

func _open_rank_view(year: int, year_rank: int = 0) -> void:
	RankView.request_open(year, _rank_view_username(), _rank_view_rank_map(year, year_rank))
	if UiStatMGR.current_state != UIStateManager.UIState.RANK_VIEW:
		UiStatMGR.change_state(UIStateManager.UIState.RANK_VIEW, true)

# ========== 数据统计：八项概览 / 评级构成 / 判定构成 ==========

## 八项概览：数量类统一千分位，比率类保留两位小数
func _update_stats(data: Dictionary) -> void:
	_stat_values.plays.text = StoreIcons.format_score(int(data.get("total_plays", 0)))
	_stat_values.charts.text = StoreIcons.format_score(int(data.get("unique_charts", 0)))
	_stat_values.accuracy.text = "%.2f%%" % maxf(0.0, float(data.get("accuracy", 0.0)))
	_stat_values.score.text = StoreIcons.format_score(int(round(float(data.get("avg_score", 0.0)))))
	_stat_values.avg_pp.text = "%.2f" % maxf(0.0, float(data.get("avg_pp", 0.0)))
	_stat_values.best_pp.text = "%.2f" % maxf(0.0, float(data.get("best_pp", 0.0)))
	_stat_values.combo.text = StoreIcons.format_score(int(data.get("max_combo", 0)))
	@warning_ignore("integer_division")
	var seconds := int(data.get("play_duration_ms", 0)) / 1000
	var duration := StoreIcons.format_duration(seconds)
	_stat_values.time.text = duration if not duration.is_empty() else "0:00"

## 评级构成：环图 + 图例，只列有记录的评级
func _render_grade_mix() -> void:
	var total := 0
	var dominant := ""
	var dominant_count := 0
	var segments: Array = []
	for grade in GRADE_ORDER:
		var count := maxi(0, int(_grades.get(grade, 0)))
		total += count
		if count <= 0:
			continue
		segments.append({"color": _grade_color(grade), "weight": float(count)})
		if count > dominant_count:
			dominant_count = count
			dominant = grade
	_grade_ring.set_segments(segments)
	%GradeRingCount.text = I18n.fmt("%s 次记录", [StoreIcons.format_score(total)])
	%GradeRingDominant.text = dominant if not dominant.is_empty() else "-"
	# 图例按数据重建：出现的评级随记录变化，不适合写死在场景里
	var legend: VBoxContainer = %GradeLegend
	_clear_children(legend)
	if total <= 0:
		legend.add_child(_make_hint("暂无可统计的成绩"))
		return
	for grade in GRADE_ORDER:
		var count := maxi(0, int(_grades.get(grade, 0)))
		if count <= 0:
			continue
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		row.custom_minimum_size = Vector2(0, 26)
		row.add_child(_make_dot(_grade_color(grade)))
		row.add_child(_make_text(grade, 16, ThemeMGR.get_color("text_primary"), 24.0))
		var pct := _make_text("%.1f%%" % (float(count) / float(total) * 100.0),
			14, ThemeMGR.get_color("text_secondary"), 0.0)
		pct.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(pct)
		row.add_child(_make_text(StoreIcons.format_score(count),
			13, ThemeMGR.get_color("text_dim"), 0.0))
		legend.add_child(row)

## 判定构成：条带 + 五列图例，判定项固定，缺数据也按 0 显示
func _render_judgment_mix() -> void:
	var total := 0
	for key in JUDGE_ORDER:
		total += maxi(0, int(_judgments.get(key, 0)))
	%JudgmentTotal.text = I18n.fmt("%s 个音符", [StoreIcons.format_score(total)])
	# 条带：每段宽度按记录数占比分配，0 的段不占位
	var stack: HBoxContainer = %JudgmentStack
	_clear_children(stack)
	for key in JUDGE_ORDER:
		var count := maxi(0, int(_judgments.get(key, 0)))
		if count <= 0:
			continue
		var seg := ColorRect.new()
		seg.color = JUDGE_COLORS[key]
		seg.custom_minimum_size = Vector2(0, 22)
		seg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		seg.size_flags_stretch_ratio = float(count)
		seg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stack.add_child(seg)
	# 图例：五项固定，便于横向比较
	var legend: GridContainer = %JudgmentLegend
	_clear_children(legend)
	for key in JUDGE_ORDER:
		var count := maxi(0, int(_judgments.get(key, 0)))
		var pct := 0.0
		if total > 0:
			pct = float(count) / float(total) * 100.0
		var col := VBoxContainer.new()
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col.add_theme_constant_override("separation", 2)
		var head := HBoxContainer.new()
		head.add_theme_constant_override("separation", 6)
		head.add_child(_make_dot(JUDGE_COLORS[key]))
		head.add_child(_make_text(JUDGE_NAMES[key], 14, ThemeMGR.get_color("text_primary"), 0.0))
		col.add_child(head)
		col.add_child(_make_text("%.1f%%" % pct, 12, ThemeMGR.get_color("text_secondary"), 0.0))
		col.add_child(_make_text(StoreIcons.format_score(count),
			16, ThemeMGR.get_color("text_primary"), 0.0))
		legend.add_child(col)

## 评级配色：从高到低依次取语义色，换主题自动跟随
func _grade_color(grade: String) -> Color:
	match grade:
		"S":
			return ThemeMGR.get_color("warning")
		"A":
			return ThemeMGR.get_color("success")
		"B":
			return ThemeMGR.get_color("info")
		"C":
			return ThemeMGR.get_color("secondary", ThemeMGR.get_color("primary"))
		"D":
			return ThemeMGR.get_color("text_secondary")
		_:
			return ThemeMGR.get_color("danger")

## 图例文字：字号与配色统一在这里收口
func _make_text(text: String, font_size: int, color: Color, min_width: float) -> Label:
	var label := Label.new()
	# 图例数值与提示由调用方翻译后传入，关闭自动翻译避免二次翻译
	label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	label.text = text
	var kind := "label" if font_size <= 15 else "medium"
	GlassStyle.apply_font(label, kind, maxi(font_size, 14))
	label.add_theme_color_override("font_color", color)
	if min_width > 0.0:
		label.custom_minimum_size = Vector2(min_width, 0)
	return label

## 无数据时的提示行
func _make_hint(text: String) -> Label:
	var label := _make_text(I18n.t(text), 16, ThemeMGR.get_color("text_dim"), 0.0)
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return label

## 图例前的小圆点：ColorRect 只能画方块，这里用小面板拿克制圆角
func _make_dot(color: Color) -> Control:
	var dot := Panel.new()
	dot.custom_minimum_size = Vector2(8, 8)
	dot.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(2)
	dot.add_theme_stylebox_override("panel", sb)
	return dot

## 清空容器的子节点（图例每次按数据重建）
func _clear_children(node: Node) -> void:
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()

## 取字典字段，缺失或类型不符时退回空字典
func _dict_field(data: Dictionary, key: String) -> Dictionary:
	var raw: Variant = data.get(key, {})
	return raw if raw is Dictionary else {}

# ========== 编辑页：草稿箱 ==========

## 拉取当前账号的草稿列表并重渲染。登录态/联网状态都满足才发请求。
## 失败时保留上一次的渲染结果（不把列表刷成"暂无草稿"，那会让玩家以为草稿丢了）。
func _load_drafts(force: bool = false) -> void:
	if _is_public_mode():
		return
	if _drafts_loading:
		return
	if ServiceHub.drafts == null:
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		_drafts = []
		_drafts_loaded = false
		_render_drafts()
		return
	if not force and _drafts_loaded:
		_drafts = ServiceHub.drafts.get_drafts()
		_render_drafts()
		return
	_drafts_loading = true
	var result: Dictionary = await ServiceHub.drafts.refresh(force)
	_drafts_loading = false
	if not is_instance_valid(self):
		return
	if result.get("ok", false):
		_drafts = ServiceHub.drafts.get_drafts()
		_drafts_loaded = true
	else:
		GLogger.warning("草稿列表加载失败: %s" % str(result.get("error", "")), "ProfileView")
	_render_drafts()

## 草稿箱列表：一行「歌名 + 更新时间 + 操作」
## 操作按「该 MIDI 是否已在本地」分两态（需求 R6/R7）：
##   本地已有 → 「删除」= 撤销服务端草稿（**不动本地文件**），点行跳 MidiView
##   本地没有 → 「下载」= 把草稿下载到曲库，点行同样走下载
func _render_drafts() -> void:
	%DraftCount.text = I18n.fmt("%d 首", [_drafts.size()])
	# 文案随登录态/是否有草稿变化（需求 R5：有草稿时提示可到网页修改并上传）
	%Hint.text = _draft_hint_text()
	var list: VBoxContainer = %DraftList
	_clear_children(list)
	if _drafts.is_empty():
		list.add_child(_make_hint("暂无已上传的草稿"))
		return
	for i in _drafts.size():
		var draft: Dictionary = _drafts[i]
		list.add_child(_make_draft_row(draft, i))

## 草稿箱底部提示（需求 R5 的新文案）
func _draft_hint_text() -> String:
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return "登录后可在游戏内把本地谱面上传为草稿"
	if _drafts.is_empty():
		return "在谱面简介页点「上传为草稿」即可把本地谱面暂存到服务端"
	return "草稿已上传，可到网页修改并上传"

## 单条草稿卡片：标题 + 更新时间 + 一个两态操作按钮。
## 行本身可点击（本地已有 → 跳 MidiView；本地没有 → 下载），
## 用独立的透明 Button 承载点击是为了键盘/手柄可达（FocusMGR 要求可聚焦控件）。
func _make_draft_row(draft: Dictionary, index: int) -> PanelContainer:
	var row := PanelContainer.new()
	row.theme_type_variation = &"PanelRecordRow"
	GlassStyle.configure_glass(row, "card")

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_bottom", 10)
	row.add_child(margin)

	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	margin.add_child(box)

	var hash_str := str(draft.get("hash", ""))
	var on_disk := _draft_is_on_disk(hash_str)

	var text := VBoxContainer.new()
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.add_theme_constant_override("separation", 2)
	# 标题本身就是可点击按钮（行点击跳转）：比额外叠一层透明按钮更省事，
	# 也不会和「文字占满剩余宽度」的布局打架；自带焦点，键盘/手柄可达。
	var title_btn := Button.new()
	title_btn.theme_type_variation = &"ButtonFlat"
	title_btn.flat = true
	title_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	# 标题可能是译文占位文案，关闭自动翻译避免二次翻译
	title_btn.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	title_btn.text = _draft_title(draft)
	GlassStyle.apply_font(title_btn, "semibold", 20)
	title_btn.add_theme_color_override("font_color", GlassStyle.text_primary())
	title_btn.add_theme_color_override("font_hover_color", GlassStyle.accent_text("violet"))
	title_btn.add_theme_color_override("font_focus_color", GlassStyle.accent_text("violet"))
	title_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_btn.clip_text = true
	title_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	title_btn.tooltip_auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	title_btn.tooltip_text = I18n.t("打开该谱面" if on_disk else "下载该草稿到本地")
	title_btn.pressed.connect(_on_draft_open_pressed.bind(index))
	text.add_child(title_btn)
	var subtitle_label := _make_text(_draft_subtitle(draft, on_disk), 15,
		GlassStyle.text_dim(), 0.0)
	subtitle_label.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	text.add_child(subtitle_label)
	box.add_child(text)

	var action := Button.new()
	action.custom_minimum_size = Vector2(84, 40)
	action.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	action.theme_type_variation = &"ButtonFlat"
	action.text = "删除" if on_disk else "下载"
	var action_accent := ThemeMGR.get_color("danger") if on_disk else GlassStyle.accent_text("violet")
	_style_draft_action(action, action_accent)
	if on_disk:
		# 撤销服务端草稿：本地文件不动，要删曲包去 MidiView
		action.tooltip_text = "撤销已上传的草稿（不会删除本地谱面）"
	else:
		action.tooltip_text = "把这份草稿下载到本地曲库"
	if not _draft_busy_hash.is_empty() and _draft_busy_hash == hash_str:
		action.disabled = true
		action.text = "处理中…"
	action.pressed.connect(_on_draft_action_pressed.bind(index))
	box.add_child(action)
	return row


## 草稿行操作按钮：半透明主题色玻璃描边按钮
func _style_draft_action(btn: Button, accent: Color) -> void:
	var light := GlassStyle.is_light()
	var normal := _make_state_box(Color(accent.r, accent.g, accent.b, 0.14 if not light else 0.10),
		Color(accent.r, accent.g, accent.b, 0.55))
	normal.content_margin_left = 12.0
	normal.content_margin_right = 12.0
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color(accent.r, accent.g, accent.b, 0.24)
	hover.border_color = accent
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color(accent.r, accent.g, accent.b, 0.30)
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(4)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("focus", focus)
	for color_name in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		btn.add_theme_color_override(StringName(color_name), accent)
	GlassStyle.apply_font(btn, "semibold", 16)

## 草稿标题：优先 title，回退 hash 前缀（脏数据兜底）
func _draft_title(draft: Dictionary) -> String:
	var title := str(draft.get("title", "")).strip_edges()
	if not title.is_empty():
		return title
	var h := str(draft.get("hash", ""))
	return I18n.t("未命名曲目") if h.is_empty() else I18n.fmt("未命名曲目 (%s)", [h.substr(0, 8)])

## 副标题：更新时间 + 本地状态 + 人声/封面标记
func _draft_subtitle(draft: Dictionary, on_disk: bool) -> String:
	var parts: Array[String] = []
	var updated := str(draft.get("updatedAt", draft.get("uploadedAt", "")))
	if not updated.is_empty():
		parts.append(I18n.fmt("更新于 %s", [_format_datetime_short(updated)]))
	parts.append(I18n.t("已在本地" if on_disk else "未下载"))
	if bool(draft.get("hasVocal", false)):
		parts.append(I18n.t("含人声"))
	if bool(draft.get("hasCover", false)):
		parts.append(I18n.t("含封面"))
	return " · ".join(parts)

## ISO 时间戳 → 按设备本地时区显示 "YYYY-MM-DD HH:MM"
func _format_datetime_short(raw: String) -> String:
	var s := raw.strip_edges()
	if s.is_empty():
		return ""
	var unix_time := TimeFormat.parse_iso8601(s)
	if unix_time >= 0:
		return TimeFormat.format_local(unix_time, false)
	var normalized := s.replace("Z", "").replace("T", " ")
	var dot := normalized.find(".")
	if dot > 0:
		normalized = normalized.substr(0, dot)
	if normalized.length() > 16:
		normalized = normalized.substr(0, 16)
	return normalized

## 该草稿的 MIDI 是否已在本地（唯一判据：磁盘扫描索引，不看服务端字段）
func _draft_is_on_disk(hash_str: String) -> bool:
	if hash_str.is_empty() or ServiceHub.fs == null:
		return false
	return ServiceHub.fs.chart_exists_on_disk(hash_str)

## 行点击：本地已有 → 跳 MidiView（需求 R7）；本地没有 → 下载（需求 R6）
func _on_draft_open_pressed(index: int) -> void:
	if _is_public_mode():
		return
	if index < 0 or index >= _drafts.size():
		return
	var draft: Dictionary = _drafts[index]
	var hash_str := str(draft.get("hash", ""))
	if hash_str.is_empty():
		return
	if _draft_is_on_disk(hash_str):
		_open_draft_in_midi_view(hash_str)
	else:
		_on_draft_action_pressed(index)

## 操作按钮：本地已有 → 撤销草稿；本地没有 → 下载
func _on_draft_action_pressed(index: int) -> void:
	if _is_public_mode():
		return
	if index < 0 or index >= _drafts.size() or not _draft_busy_hash.is_empty():
		return
	var draft: Dictionary = _drafts[index]
	var hash_str := str(draft.get("hash", ""))
	if hash_str.is_empty():
		return
	if _draft_is_on_disk(hash_str):
		_undo_draft(hash_str)
	else:
		_download_draft(hash_str)

## 撤销服务端草稿（删除语义确定为此：**不动本地文件**）
func _undo_draft(hash_str: String) -> void:
	var window = PopupWindow.instance
	if window != null:
		# 注意：await 的结果不要写成 `var x: bool = await f()`——本引擎的解析器
		# 在「带类型标注 + await」组合下会报 "Assignment is not allowed inside an expression"。
		var confirmed = await window.show_message(
			"撤销后该草稿会从服务端移除，本地谱面文件不受影响。要撤销吗？", true)
		if not confirmed:
			return
	_draft_busy_hash = hash_str
	_render_drafts()
	var result: Dictionary = await ServiceHub.drafts.delete_draft(hash_str)
	_draft_busy_hash = ""
	if not is_instance_valid(self):
		return
	if result.get("ok", false):
		await _load_drafts(true)
		EvtBus.notify("已撤销草稿")
	else:
		EvtBus.notify("撤销失败：%s", Callable(), [_draft_download_error_text(result)])
		_render_drafts()

## 下载自己的草稿到本地曲库
func _download_draft(hash_str: String) -> void:
	_draft_busy_hash = hash_str
	_render_drafts()
	var result: Dictionary = await ServiceHub.drafts.download_draft(hash_str)
	_draft_busy_hash = ""
	if not is_instance_valid(self):
		return
	if result.get("ok", false):
		EvtBus.notify("草稿已下载到本地曲库")
	else:
		EvtBus.notify("下载失败：%s", Callable(), [_draft_download_error_text(result)])
	await _load_drafts(true)

## 下载/撤销失败文案：按当前语言返回可读文本，未知错误码保留原值便于排查
func _draft_download_error_text(result: Dictionary) -> String:
	var err := str(result.get("error", ""))
	if err.begins_with("metadata_fetch_failed"):
		return I18n.t("无法获取草稿信息（请检查登录状态）")
	if err.begins_with("midi_download_failed"):
		return I18n.t("草稿 MIDI 下载失败")
	if err.begins_with("request_failed"):
		return I18n.t("网络请求发送失败")
	if err.begins_with("download_failed"):
		return I18n.t("下载失败")
	if err.begins_with("http_"):
		var status_code := err.substr(5).to_int()
		if status_code == 416:
			return I18n.t("下载失败")
		if status_code == 403:
			return I18n.t("服务器拒绝访问（403）")
		if status_code == 429:
			return I18n.t("请求过于频繁（429）")
		return I18n.fmt("服务器返回异常（HTTP %d）", [status_code])
	if err.begins_with("HTTP "):
		var http_token := err.substr(5).get_slice(" ", 0)
		if http_token.is_valid_int():
			return I18n.fmt("服务器返回异常（HTTP %d）", [http_token.to_int()])
	match err:
		"not_logged_in":
			return I18n.t("请先登录账号")
		"offline":
			return I18n.t("当前离线")
		"token_expired":
			return I18n.t("登录已过期，请重新登录")
		"resource_manager_missing":
			return I18n.t("资源管理器不可用，无法下载谱面")
		"hash_empty", "invalid_hash":
			return I18n.t("路径无效")
		"metadata_invalid":
			return I18n.t("请求发送失败")
		"mkdir_failed":
			return I18n.t("无法创建目标目录（可能无权限或路径非法）")
		"json_write_failed":
			return I18n.t("保存失败，请检查存储目录是否可写")
		"empty_response":
			return I18n.t("服务器无响应")
		"rename_failed", "part_open_failed", "tmp_read_failed", "size_mismatch":
			return I18n.t("保存失败，请检查存储目录是否可写")
		"chart_not_downloaded":
			return I18n.t("找不到对应谱面，且下载失败")
		"no_vocal":
			return I18n.t("该谱面没有设置人声音频")
		"not_implemented":
			return I18n.t("操作失败")
		"net_unavailable":
			return I18n.t("无法连接到服务器")
		"invalid_response", "invalid_json_response":
			return I18n.t("请求发送失败")
		"network_error", "timeout", "server_unavailable":
			return I18n.t("网络错误，请重试")
		"vocal_format_missing":
			return I18n.t("该谱面没有设置人声音频")
		"not_started":
			return I18n.t("下载失败")
		"pool_unavailable", "invalid_binary_response":
			return I18n.t("网络错误，请重试")
		_:
			if err.is_empty():
				return I18n.t("操作失败")
			return err

## 跳转到该草稿对应的 MidiView（需求 R7）。
## 复用 ChartDetailPage._open_midi_view 的策略：有专辑/歌曲归属走标准导航，
## 让 MidiView 带出同歌曲的其它谱面；返回路径由“重置返回路径”设置决定，默认返回来源页；否则直达。
func _open_draft_in_midi_view(hash_str: String) -> void:
	var midi: MidiData = DataMGR.get_midi_by_id(hash_str)
	if midi == null:
		EvtBus.notify("本地曲库中找不到该谱面")
		return
	if not midi.album_id.is_empty() and not midi.song_id.is_empty():
		UiStatMGR.navigate_to_album_song(midi.album_id, midi.song_id, midi.id)
		if UiStatMGR.current_state != UIStateManager.UIState.MIDI_VIEW:
			UiStatMGR.change_state(UIStateManager.UIState.MIDI_VIEW)
			EvtBus.emit_midi_selected(midi.id, midi)
	else:
		UiStatMGR.change_state(UIStateManager.UIState.MIDI_VIEW)
		EvtBus.emit_midi_selected(midi.id, midi)

## 头像上屏：Profile 页大图 + Edit 页预览。
## 头像由 PlayerInfoContent 统一加载（MiniInfo/Summary 也要用），这里只负责显示。
## 他人模式下只保存本人头像快照，不覆盖当前展示。
func set_avatar_texture(tex: Texture2D) -> void:
	if tex == null:
		return
	_self_avatar_texture = tex
	if _viewing_other:
		return
	_apply_avatar_texture(tex)

## 直接应用头像纹理到展示页
func _apply_avatar_texture(tex: Texture2D) -> void:
	if tex == null:
		return
	%ProfileAvatar.texture = tex
	avatar_preview.set_display_texture(tex)

# ========== Edit 页面：资料修改 ==========

## 保存昵称
func _on_save_nickname_btn_pressed() -> void:
	if _is_public_mode():
		return
	if _busy:
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return
	var new_name := (%NicknameEdit as LineEdit).text.strip_edges()
	if new_name.is_empty():
		return
	_busy = true
	%NicknameConfirmBtn.disabled = true
	var result: Dictionary = await ServiceHub.auth.update_profile(new_name, null)
	_busy = false
	%NicknameConfirmBtn.disabled = false
	if result.get("ok", false):
		GLogger.info("Nickname updated: %s" % new_name, "ProfileView")
		profile_updated.emit()
	else:
		GLogger.warning("Nickname update failed: %s" % str(result.get("error", "")), "ProfileView")

## 保存简介
func _on_save_desc_btn_pressed() -> void:
	if _is_public_mode():
		return
	if _busy:
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		EvtBus.notify("请先登录后再修改简介")
		return
	var new_bio := _read_multiline(%DescEdit).strip_edges()
	# 输入框里可能残留展示用的占位文案，不能当成用户简介存进服务端
	if new_bio == BIO_PLACEHOLDER or new_bio == I18n.t(BIO_PLACEHOLDER):
		new_bio = ""
	if new_bio.length() > BIO_MAX_LENGTH:
		EvtBus.notify("简介最多 %d 个字符", Callable(), [BIO_MAX_LENGTH])
		return
	_busy = true
	%DescConfirmBtn.disabled = true
	var result: Dictionary = await ServiceHub.auth.update_profile(null, new_bio)
	if not is_instance_valid(self):
		return
	_busy = false
	%DescConfirmBtn.disabled = false
	if result.get("ok", false):
		GLogger.info("Bio updated", "ProfileView")
		# 已保存：解除脏标记，后续资料刷新可以正常回写输入框
		_desc_dirty = false
		_write_multiline(%DescEdit, new_bio)
		profile_updated.emit()
		EvtBus.notify("简介已更新")
	else:
		GLogger.warning("Bio update failed: %s" % str(result.get("error", "")), "ProfileView")
		EvtBus.notify("简介保存失败，请稍后重试")

## 简介输入框被用户改动：置脏标记，阻止随后到来的资料刷新覆盖草稿。
## 程序化写入（update_display / 保存后回写）走 TextEdit.text，不触发 text_changed，
## 因此不会误标脏。
func _on_desc_text_changed() -> void:
	_desc_dirty = true

## 简介输入框可能是单行 LineEdit 也可能是多行 TextEdit（长简介要换行），
## 按控件类型取值：两者互不继承，用 as 强转会拿到 null 导致保存成空内容。
func _read_multiline(node: Control) -> String:
	if node is TextEdit:
		return (node as TextEdit).text
	if node is LineEdit:
		return (node as LineEdit).text
	return ""

## 写入简介输入框：同样按控件类型写，并清掉展示用占位文案。
## TextEdit 没有 max_length 属性，长度上限在保存时校验。
func _write_multiline(node: Control, text: String) -> void:
	var value := text
	if value == BIO_PLACEHOLDER or value == I18n.t(BIO_PLACEHOLDER) or value == "<null>":
		value = ""
	if node is TextEdit:
		(node as TextEdit).text = value
	elif node is LineEdit:
		(node as LineEdit).text = value

## 修改密码
func _on_save_pwd_btn_pressed() -> void:
	if _is_public_mode():
		return
	if _busy:
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		return
	var old_pwd: String = %PasswordEdit.text
	var new_pwd: String = %NewPasswordEdit.text
	if old_pwd.is_empty() or new_pwd.is_empty():
		return
	if new_pwd.length() < 6:
		%NewPasswordEdit.text = ""
		return
	_busy = true
	%PasswordConfirmBtn.disabled = true
	var result: Dictionary = await ServiceHub.auth.change_password(old_pwd, new_pwd)
	_busy = false
	%PasswordConfirmBtn.disabled = false
	if result.get("ok", false):
		GLogger.info("Password changed", "ProfileView")
		%PasswordEdit.text = ""
		%NewPasswordEdit.text = ""
	else:
		GLogger.warning("Password change failed: %s" % str(result.get("error", "")), "ProfileView")
		%PasswordEdit.text = ""

## 上传头像：弹出 FileDialog 选择图片
func _on_upload_avatar_btn_pressed() -> void:
	if _is_public_mode():
		return
	if _busy:
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		EvtBus.notify("请先登录后再修改头像")
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		EvtBus.notify("当前不在线，无法上传头像")
		return
	if _avatar_file_dialog == null:
		_avatar_file_dialog = FileDialog.new()
		_avatar_file_dialog.use_native_dialog = true
		_avatar_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_avatar_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_avatar_file_dialog.filters = PackedStringArray(AVATAR_FILE_FILTERS)
		_avatar_file_dialog.title = "选择头像图片"
		add_child(_avatar_file_dialog)
		_avatar_file_dialog.file_selected.connect(_on_avatar_file_selected)
	_avatar_file_dialog.popup_centered_clamped(Vector2i(800, 600))

## 保存头像：裁剪预览方形区域 → PNG 编码 → 上传
func _on_save_avatar_btn_pressed() -> void:
	if _is_public_mode():
		return
	if _busy:
		return
	if _pending_avatar == null:
		EvtBus.notify("请先点「选取头像」选择一张图片")
		return
	if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
		EvtBus.notify("请先登录后再修改头像")
		return
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		EvtBus.notify("当前不在线，无法上传头像")
		return
	var square := _build_avatar_square()
	if square == null:
		GLogger.warning("Avatar crop region empty", "ProfileView")
		EvtBus.notify("头像裁剪失败，请重新选取图片")
		return
	var png := square.save_png_to_buffer()
	if png.is_empty():
		GLogger.warning("Avatar PNG encode failed", "ProfileView")
		EvtBus.notify("头像编码失败，请换一张图片")
		return
	_busy = true
	%AvatarSaveBtn.disabled = true
	var image_base64 := Marshalls.raw_to_base64(png)
	var result: Dictionary = await ServiceHub.auth.upload_avatar(image_base64, "image/png")
	if not is_instance_valid(self):
		return
	_busy = false
	%AvatarSaveBtn.disabled = false
	if not result.get("ok", false):
		GLogger.warning("Avatar upload failed: %s" % str(result.get("error", "")), "ProfileView")
		_notify_avatar_upload_error(result)
		return
	GLogger.info("Avatar uploaded", "ProfileView")
	# 上传响应里的新头像 URL 交给 PlayerInfoContent 统一加载，避免等一次资料拉取
	var new_url := ""
	if result.data is Dictionary:
		var av = result.data.get("avatarUrl", "")
		new_url = str(av) if av != null else ""
	# 预览先用本地裁剪结果上屏：不必等新头像下载完成，保存后立刻能看到变化
	var local_tex := ImageUtil.create_display_texture(square)
	if local_tex != null:
		set_avatar_texture(local_tex)
	if not new_url.is_empty():
		avatar_uploaded.emit(new_url)
	profile_updated.emit()
	# 保存成功：复位预览变换并隐藏调整控件（回到「仅显示当前头像」）
	_reset_avatar_adjust()
	EvtBus.notify("头像已更新")

## 按预览的偏移/缩放反推裁剪区（源图像素坐标），输出服务端要求的正方形头像。
## 缩放以画框左上角为锚点：off 即缩放后图片左上角，源图像素 q=(p-off)/s，
## 画框 [0, view] 对应源图区域 = -off/s + view/s。
func _build_avatar_square() -> Image:
	var img := _pending_avatar
	var s: float = %AvatarZoomSlider.value
	if img == null or s <= 0.0:
		return null
	var view := avatar_preview.get_box_size()
	var crop_rect := Rect2(-avatar_preview.offset / s, view / s)
	crop_rect = crop_rect.intersection(Rect2(0, 0, img.get_width(), img.get_height()))
	if crop_rect.size.x < 1.0 or crop_rect.size.y < 1.0:
		return null
	var region := img.get_region(Rect2i(crop_rect))
	# 服务端按中心裁方：本地先裁成正方形，上传结果才与预览所见一致
	var side := mini(region.get_width(), region.get_height())
	if side < 1:
		return null
	@warning_ignore("integer_division")
	region = region.get_region(Rect2i(
		(region.get_width() - side) / 2, (region.get_height() - side) / 2, side, side))
	if side > AVATAR_MAX_OUTPUT_SIDE:
		region.resize(AVATAR_MAX_OUTPUT_SIDE, AVATAR_MAX_OUTPUT_SIDE, Image.INTERPOLATE_LANCZOS)
	return region

## 上传失败提示：按状态码区分登录失效、文件被拒与网络故障
func _notify_avatar_upload_error(result: Dictionary) -> void:
	var status := int(result.get("status", 0))
	if status == 401 or status == 403 or str(result.get("error", "")) == "token_expired":
		EvtBus.notify("登录状态已失效，请重新登录后再上传头像")
		return
	if status == 413:
		EvtBus.notify("头像文件过大，服务器拒绝接收")
		return
	if status >= 400:
		# 服务端会带上拒绝原因（如「无法解析图片文件头」），直接透给用户
		var detail := ""
		if result.data is Dictionary:
			detail = str((result.data as Dictionary).get("error", "")).strip_edges()
		if not detail.is_empty():
			EvtBus.notify("头像上传失败：%s", Callable(), [detail])
			return
		EvtBus.notify("头像上传被服务器拒绝（HTTP %d）", Callable(), [status])
		return
	EvtBus.notify("头像上传失败，请检查网络后重试")

## FileDialog 选择图片后：解码载入预览（保存时再裁剪上传）
func _on_avatar_file_selected(path: String) -> void:
	if _is_public_mode():
		return
	if not FileAccess.file_exists(path):
		EvtBus.notify("找不到所选图片文件")
		return
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		EvtBus.notify("所选文件为空")
		return
	# 源图过大时直接拒绝（解码占用内存）
	if bytes.size() > AVATAR_MAX_FILE_BYTES:
		@warning_ignore("integer_division")
		EvtBus.notify("图片超过 %d MB，请换一张", Callable(),
			[AVATAR_MAX_FILE_BYTES / (1024 * 1024)])
		return
	# 按文件头选择解码器：扩展名与内容不符时也不会用错解码器，
	# 同时避免「用 PNG 解码器试 JPEG」在日志里刷引擎错误
	var img := ImageUtil.decode_image_buffer(bytes)
	if img == null and path.get_extension().to_lower() in ["bmp", "tga"]:
		# 签名不在 ImageUtil 覆盖范围的位图交给引擎按内容兜底，其余格式直接判失败
		img = Image.load_from_file(path)
	if img == null or img.is_empty() or img.get_width() <= 0 or img.get_height() <= 0:
		GLogger.warning("Avatar image decode failed (unsupported or corrupt): %s" % path, "ProfileView")
		if ImageUtil.is_supported_image_bytes(bytes):
			EvtBus.notify("图片文件已损坏，无法解析，请换一张")
		else:
			EvtBus.notify("不支持的图片格式，请换 PNG / JPEG / WebP 图片")
		return
	# 过长边降到上限内，避免预览/记忆体浪费
	var max_side := maxi(img.get_width(), img.get_height())
	if max_side > AVATAR_MAX_SOURCE_SIDE:
		var ratio := float(AVATAR_MAX_SOURCE_SIDE) / float(max_side)
		img.resize(maxi(1, int(img.get_width() * ratio)), maxi(1, int(img.get_height() * ratio)),
			Image.INTERPOLATE_LANCZOS)
	_show_avatar_preview(img)
	GLogger.info("Avatar loaded for preview: %s (%dx%d)" % [path, img.get_width(), img.get_height()], "ProfileView")

## 载入源图到预览：交给 Border 自绘（可平移/缩放）
func _show_avatar_preview(img: Image) -> void:
	_pending_avatar = img
	avatar_preview.set_source_image(img)
	# 初始缩放按「铺满画框」计算并居中：图片小于画框会露出空白，无法正确取景
	var box := avatar_preview.get_box_size()
	var cover := maxf(box.x / float(maxi(1, img.get_width())), box.y / float(maxi(1, img.get_height())))
	# 小图需要更大的缩放上限才能铺满画框，滑条上限按本次图片放宽
	%AvatarZoomSlider.max_value = maxf(1.5, cover)
	var zoom := clampf(cover, %AvatarZoomSlider.min_value, %AvatarZoomSlider.max_value)
	%AvatarZoomSlider.value = zoom
	avatar_preview.set_zoom(zoom)
	avatar_preview.center_offset()
	%AvatarZoomSlider.visible = true

## 缩放滑条：更新缩放并保持位置边界
func _on_avatar_zoom_changed(value: float) -> void:
	if _pending_avatar == null:
		return
	avatar_preview.set_zoom(value)

## 回到「仅显示当前头像」状态：清除待调整图、隐藏滑条
## 拖拽/缩放/裁剪状态由 Border 内部持有，退出详情页时清空即可恢复显示当前头像
func _reset_avatar_adjust() -> void:
	_pending_avatar = null
	avatar_preview.clear_preview()
	%AvatarZoomSlider.max_value = AVATAR_ZOOM_MAX_DEFAULT
	%AvatarZoomSlider.value = 1.0
	%AvatarZoomSlider.visible = false

# ========== History 页成绩列表加载 ==========

## 历史列表的三个虚拟列表：行高固定，滚动在池内复用；上下滚动接近底部时由分页逻辑续载
func _setup_history_vlists() -> void:
	if not _history_vlists.is_empty():
		return
	for kind in HISTORY_KINDS:
		var vl := VirtualListLib.new()
		vl.columns = 1
		vl.row_gap = 12.0
		vl.stretch_width = true
		vl.margin_rows = 3
		vl.on_row_ready = _on_history_row_ready
		vl.on_row_bind = _on_history_row_bind.bind(kind)
		vl.focus_control_fn = func(node: Control) -> Control:
			var item := node as RecordListItem
			if item == null:
				return null
			return item.get_focus_button()
		vl.setup(_history_scroll(kind), _history_list_node(kind), RECORD_ITEM_SCENE)
		var bar := _history_scroll(kind).get_v_scroll_bar()
		bar.value_changed.connect(_on_history_scroll_changed.bind(kind))
		_history_vlists[kind] = vl

func _history_scroll(kind: String) -> ScrollContainer:
	match kind:
		"best":
			return %BestPlay
		"most":
			return %MostPlay
		_:
			return %RecentPlay

func _history_list_node(kind: String) -> Control:
	match kind:
		"best":
			return %BestPlayList
		"most":
			return %MostPlayList
		_:
			return %RecentPlayList

## HistoryTabs 页下标 → 分页 kind
func _history_kind_for_tab(tab_idx: int) -> String:
	match tab_idx:
		LIST_BEST:
			return "best"
		LIST_MOST:
			return "most"
		_:
			return "recent"

func _history_mode(kind: String) -> int:
	match kind:
		"best":
			return RecordListItem.RecordMode.BEST
		"most":
			return RecordListItem.RecordMode.MOST
		_:
			return RecordListItem.RecordMode.RECENT

func _on_history_row_ready(node: Control) -> void:
	var item := node as RecordListItem
	if item == null:
		GLogger.warning("ProfileView: 历史列表项类型不符", "ProfileView")
		return
	item.detail_requested.connect(_on_record_detail_requested)

func _on_history_row_bind(node: Control, idx: int, kind: String) -> void:
	var item := node as RecordListItem
	if item == null:
		GLogger.warning("ProfileView: 历史列表项类型不符", "ProfileView")
		return
	var records: Array = _history_records.get(kind, [])
	if idx < 0 or idx >= records.size():
		GLogger.warning("ProfileView: 历史列表项索引越界 (%s:%d)" % [kind, idx], "ProfileView")
		return
	item.setup_record(records[idx], _history_mode(kind))

func _on_history_scroll_changed(_value: float, kind: String) -> void:
	_check_history_load_more(kind)

## 当前可见列表接近底部时继续加载下一页
func _check_history_load_more(kind: String) -> void:
	if not is_inside_tree():
		return
	if %PageContent.current_tab != TAB_HISTORY:
		return
	if _history_kind_for_tab(%HistoryTabs.current_tab) != kind:
		return
	var scroll := _history_scroll(kind)
	if not scroll.is_visible_in_tree():
		return
	if not bool(_history_loaded.get(kind, false)):
		return
	if bool(_history_loading.get(kind, false)):
		return
	if bool(_history_exhausted.get(kind, false)):
		return
	var records: Array = _history_records.get(kind, [])
	if records.size() >= int(_history_total.get(kind, 0)):
		return
	var bar := scroll.get_v_scroll_bar()
	var remaining := bar.max_value - (bar.value + bar.page)
	if remaining > HISTORY_LOAD_MORE_MARGIN:
		return
	_load_history_page(kind, false)

## 等一帧布局完成后检查是否需要补页，避免刚填充列表时滚动条范围尚未更新
func _schedule_history_edge_check(kind: String) -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if is_inside_tree():
		_check_history_load_more(kind)

## 先渲染缓存的历史记录（SWR 的 stale 部分）。账号相关内容按 username 隔离。
func _render_cached_records(kind: String) -> bool:
	var key := "records|" + kind
	var account_scoped := true
	if _is_public_mode():
		if not OnlineCache.is_read_allowed():
			return false
		key = _public_records_cache_key(_target_username, kind)
		account_scoped = false
	else:
		if not OnlineCache.is_enabled():
			return false
		var offline_mode := ServiceHub.net != null \
			and ServiceHub.net.connect_state == NetManager.ConnectState.OFFLINE_MODE
		if offline_mode and not OnlineCache.show_when_offline():
			return false
	var entry := OnlineCache.read(_CACHE_NS, key, account_scoped)
	if entry.is_empty():
		return false
	var payload: Variant = OnlineCache.payload_of(entry, null)
	if not payload is Array:
		return false
	var records: Array = payload
	_history_records[kind] = records.duplicate(true)
	_history_total[kind] = records.size()
	var vl: VirtualListLib = _history_vlists.get(kind, null)
	if vl != null:
		vl.set_total(records.size(), true)
	return true

## 加载最近游玩记录
func _load_recent_scores() -> void:
	_load_history_first("recent")

## 加载最佳记录（按 MIDI 去重）
func _load_best_scores() -> void:
	_load_history_first("best")

## 加载最多游玩记录
func _load_most_played() -> void:
	_load_history_first("most")

## 首次进入某历史列表：重置分页、展示缓存后联网刷新第一页
func _load_history_first(kind: String) -> void:
	if bool(_history_loading.get(kind, false)):
		return
	_history_gen[kind] = int(_history_gen.get(kind, 0)) + 1
	_history_loading[kind] = false
	_history_exhausted[kind] = false
	_history_records[kind] = []
	_history_total[kind] = 0
	_history_loaded[kind] = false
	var vl: VirtualListLib = _history_vlists.get(kind, null)
	if vl != null:
		vl.set_total(0, true)
	_render_cached_records(kind)
	if _is_public_mode():
		if ServiceHub.auth == null:
			GLogger.warning("ProfileView: AuthManager 不可用，无法加载公开玩家成绩", "ProfileView")
			return
		if ServiceHub.net == null or not ServiceHub.net.is_online:
			return
	else:
		if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
			return
		if ServiceHub.net == null or not ServiceHub.net.is_online:
			return
	_load_history_page(kind, true)

## 请求一页历史记录：reset=true 取第一页并替换；false 按已加载条数续载
func _load_history_page(kind: String, reset: bool) -> void:
	if bool(_history_loading.get(kind, false)):
		return
	if not reset:
		if not bool(_history_loaded.get(kind, false)):
			return
		if bool(_history_exhausted.get(kind, false)):
			return
		var loaded_records: Array = _history_records.get(kind, [])
		if loaded_records.size() >= int(_history_total.get(kind, 0)):
			return
		if ServiceHub.net == null or not ServiceHub.net.is_online:
			return
		if not _is_public_mode():
			if ServiceHub.auth == null or not ServiceHub.auth.is_logged_in:
				return
	_history_loading[kind] = true
	var gen := int(_history_gen.get(kind, 0))
	var pub_gen := _public_gen
	var target := _target_username
	var public_mode := _is_public_mode()
	var offset := 0 if reset else int((_history_records.get(kind, []) as Array).size())
	var result: Dictionary = {}
	if public_mode:
		if ServiceHub.auth == null:
			_history_loading[kind] = false
			GLogger.warning("ProfileView: AuthManager 不可用，无法加载公开玩家成绩", "ProfileView")
			return
		result = await ServiceHub.auth.get_public_profile_scores(target, kind, RECORD_PAGE_LIMIT, offset)
	else:
		if ServiceHub.auth == null:
			_history_loading[kind] = false
			GLogger.warning("ProfileView: AuthManager 不可用，无法加载历史成绩", "ProfileView")
			return
		match kind:
			"best":
				result = await ServiceHub.auth.get_best_scores(RECORD_PAGE_LIMIT, offset)
			"most":
				result = await ServiceHub.auth.get_most_played(RECORD_PAGE_LIMIT, offset)
			_:
				result = await ServiceHub.auth.get_recent_scores(RECORD_PAGE_LIMIT, offset)
	if not is_instance_valid(self):
		return
	if gen != int(_history_gen.get(kind, 0)):
		return
	if public_mode != _is_public_mode() or pub_gen != _public_gen:
		return
	if public_mode and target != _target_username:
		return
	_history_loading[kind] = false
	if not result.get("ok", false) or not result.data is Dictionary:
		GLogger.warning("Failed to load %s scores: %s" % [kind, str(result.get("error", ""))], "ProfileView")
		return
	var data: Dictionary = result.data
	var page_records_raw: Variant = data.get("records", [])
	var page_records: Array = page_records_raw if page_records_raw is Array else []
	var total := int(data.get("total", page_records.size()))
	if page_records.is_empty():
		_history_exhausted[kind] = true
	if reset:
		_history_records[kind] = page_records.duplicate(true)
		_history_total[kind] = maxi(total, page_records.size())
		_write_history_cache(kind, public_mode, target, page_records)
	else:
		var merged: Array = _history_records.get(kind, [])
		if not page_records.is_empty():
			merged.append_array(page_records)
		_history_records[kind] = merged
		_history_total[kind] = maxi(total, merged.size())
	_history_loaded[kind] = true
	var vl: VirtualListLib = _history_vlists.get(kind, null)
	if vl != null:
		vl.set_total((_history_records[kind] as Array).size(), reset)
	_schedule_history_edge_check(kind)

func _write_history_cache(kind: String, public_mode: bool, target: String, records: Array) -> void:
	var key := _public_records_cache_key(target, kind) if public_mode else "records|" + kind
	OnlineCache.write(_CACHE_NS, key, records, not public_mode)

# ========== 记录详情 ==========

func _on_record_detail_requested(record: Dictionary, source_rect: Rect2, _source: Control) -> void:
	if PopupWindow.instance == null:
		GLogger.warning("PopupWindow 实例不可用，无法打开成绩详情", "ProfileView")
		return
	if record.is_empty():
		GLogger.warning("成绩记录为空，无法打开成绩详情", "ProfileView")
		return
	# 游玩记录接口不带玩家资料字段，按当前查看模式补齐成绩详情展示
	var detail_record := record.duplicate(true)
	if _is_public_mode():
		if str(detail_record.get("displayName", "")).strip_edges().is_empty():
			var public_name: String = str(%ProfileNameText.text).strip_edges()
			if _is_placeholder_player_name(public_name):
				public_name = _target_username
			detail_record["displayName"] = public_name
		if str(detail_record.get("username", "")).strip_edges().is_empty():
			detail_record["username"] = _target_username
	else:
		if str(detail_record.get("displayName", "")).strip_edges().is_empty():
			var profile_name: String = str(%ProfileNameText.text).strip_edges()
			if not _is_placeholder_player_name(profile_name):
				detail_record["displayName"] = profile_name
		if str(detail_record.get("username", "")).strip_edges().is_empty():
			var user: Variant = ServiceHub.auth.current_user if ServiceHub.auth != null else null
			if user is Dictionary:
				detail_record["username"] = str((user as Dictionary).get("username", ""))
			else:
				GLogger.warning("ProfileView: 当前用户信息不可用，成绩详情缺少用户名", "ProfileView")
	PopupWindow.instance.show_score_detail(detail_record, source_rect)


## Main 的全局返回键调用：详情打开时先关详情
func handle_back_request() -> bool:
	if PopupWindow.instance == null:
		return false
	if PopupWindow.instance.is_score_detail_open():
		PopupWindow.instance.close_score_detail()
		return true
	if PopupWindow.instance.is_chart_detail_open():
		PopupWindow.instance.close_chart_detail()
		return true
	return false


## 刷新所有历史列表（成绩上传后调用）：清空已加载标记并重新加载当前 Tab
func refresh_history_lists() -> void:
	if _is_public_mode():
		return
	_reset_history_lists()
	# 重新加载当前可见的 Tab
	match %HistoryTabs.current_tab:
		LIST_RECENT:
			_load_recent_scores()
		LIST_BEST:
			_load_best_scores()
		LIST_MOST:
			_load_most_played()

## 清空所有历史列表（退出登录时调用）
func clear_history_lists() -> void:
	_reset_history_lists()
