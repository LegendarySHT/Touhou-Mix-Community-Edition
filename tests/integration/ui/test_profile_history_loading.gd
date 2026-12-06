extends "res://tests/helpers/base_test.gd"

## ProfileView 历史成绩列表的加载入口守卫。
##
## 曾经的 bug：三个成绩列表（最近游玩 / 最佳记录 / 最多游玩）只在
## `HistoryPanel/TopBar/TopBtns` 的 `pressed` 里懒加载。从 `Navi/Btns/HistoryBtn`
## （或 Tab 键、程序化切页）进入历史页时没有任何加载动作，列表一直是空的，
## 玩家必须再点一下上面的按钮才「刷新」出来。
##
## 这里锁死两点，防止再次把加载逻辑只挂在某一个按钮上：
##   1. `PageContent` / `HistoryTabs` 的 `tab_changed` 必须接到视图上；
##   2. 「切到历史页」的处理函数必须真正触发当前列表的加载。
##
## 放 integration/ 而不是 unit/：断言对象是视图脚本里的**接线**（信号 ↔ 处理器），
## 属于跨节点协同；用源码文本断言是因为这里要验证的正是「有没有接上」，
## 而不是某个纯函数的返回值（与 test_judging_criteria_setting.gd 同一手法）。

const VIEW_PATH := "res://UI/Views/ProfileView/ProfileView.gd"

## 读取被测脚本源码
func _source() -> String:
	assert_true(FileAccess.file_exists(VIEW_PATH), "ProfileView.gd 必须存在：%s" % VIEW_PATH)
	var f := FileAccess.open(VIEW_PATH, FileAccess.READ)
	assert_not_null(f, "ProfileView.gd 必须可读")
	if f == null:
		return ""
	var src := f.get_as_text()
	f.close()
	return src


## 取出某个函数的函数体（到下一个顶层 func 为止）
func _func_body(src: String, func_name: String) -> String:
	var head := "func %s(" % func_name
	var start := src.find(head)
	if start < 0:
		return ""
	var next := src.find("\nfunc ", start + head.length())
	if next < 0:
		next = src.length()
	return src.substr(start, next - start)


# ========== 信号接线 ==========

func test_切页信号接到了历史页加载逻辑() -> void:
	var src := _source()
	assert_true(src.contains("%PageContent.tab_changed.connect(_on_page_tab_changed)"),
		"PageContent.tab_changed 必须连接到 _on_page_tab_changed，"
		+ "否则从 Navi/HistoryBtn、Tab 键或程序化切页进入历史页时列表不会加载")


func test_历史列表切换信号也接到了加载逻辑() -> void:
	var src := _source()
	assert_true(src.contains("%HistoryTabs.tab_changed.connect(_on_history_tab_changed)"),
		"HistoryTabs.tab_changed 必须连接到 _on_history_tab_changed，"
		+ "保证键盘/程序化切换列表与点击 TopBtns 行为一致")


# ========== 处理器真的会加载 ==========

func test_切到历史页会补加载当前列表() -> void:
	var body := _func_body(_source(), "_on_page_tab_changed")
	assert_false(body.is_empty(), "必须存在 _on_page_tab_changed")
	assert_true(body.contains("TAB_HISTORY"),
		"切到非历史页时不应触发成绩加载（_on_page_tab_changed 需判断 TAB_HISTORY）")
	assert_true(body.contains("_ensure_history_loaded()"),
		"进入历史页必须调用 _ensure_history_loaded()，这正是本 bug 缺失的那一步")


func test_补加载按当前列表分派三个接口() -> void:
	var body := _func_body(_source(), "_ensure_history_loaded")
	assert_false(body.is_empty(), "必须存在 _ensure_history_loaded")
	for fn in ["_load_recent_scores()", "_load_best_scores()", "_load_most_played()"]:
		assert_true(body.contains(fn),
			"_ensure_history_loaded 必须能加载 %s（三个列表都要覆盖）" % fn)


func test_补加载只在历史页可见时发请求() -> void:
	var body := _func_body(_source(), "_ensure_history_loaded")
	assert_true(body.contains("current_tab != TAB_HISTORY"),
		"不在历史页时不应打接口，避免为不可见列表做无谓请求")


# ========== 按钮点击仍走同一条路径 ==========

func test_顶部按钮切换后复用统一加载路径() -> void:
	var body := _func_body(_source(), "_switch_history_list")
	assert_false(body.is_empty(), "必须存在 _switch_history_list")
	assert_true(body.contains("_ensure_history_loaded()"),
		"TopBtns 点击也要走 _ensure_history_loaded()，避免两条入口各写一份加载逻辑")


func test_按钮处理器不再各自写加载分支() -> void:
	# 加载统一收口在 _ensure_history_loaded；三个 pressed 处理器只负责切 tab + 高亮
	for fn in ["_on_recent_play_pressed", "_on_best_play_pressed", "_on_most_play_pressed"]:
		var body := _func_body(_source(), fn)
		assert_false(body.is_empty(), "必须存在 %s" % fn)
		assert_false(body.contains("_load_"),
			"%s 不应再直接调用 _load_*，加载统一由 _ensure_history_loaded 负责" % fn)
