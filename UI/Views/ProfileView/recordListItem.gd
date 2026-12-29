extends ListItemBase
class_name RecordListItem

## 记录列表项（ProfileView History 页三个 tab 共用）
## 按 RecordMode 自动调整 MainInfo 显示内容与分数旁 PP 标签的可见性

const GlassStyle := preload("res://UI/Theme/GlassStyle.gd")

## 记录列表类型（对应 History/List 的三个 tab）
enum RecordMode { RECENT, BEST, MOST }

## 点击整行：请求查看该条记录对应谱面的详情（source_rect 供展开动画，source 供关闭后还焦点）
signal detail_requested(record: Dictionary, source_rect: Rect2, source: Control)

## 当前列表类型：决定 MainInfo 显示内容与 PP 标签可见性
var record_mode: int = RecordMode.RECENT
## 当前记录的 MidiHash（用于下载封面）
var _midi_hash: String = ""
## 封面异步回调代次：池项换绑到别的谱面后丢弃旧请求的结果
var _cover_gen: int = 0
## 当前绑定的原始记录（点击时原样带回，避免从控件反查字段）
var _record: Dictionary = {}

## 虚拟列表焦点组需要项内实际可聚焦的按钮
func get_focus_button() -> Button:
	return %Button

func _ready() -> void:
	# MainInfo 由 _update_main_info 写入格式化后的文本，关闭自动翻译避免二次翻译
	%MainInfo.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%Button.pressed.connect(_on_detail_pressed)
	if ThemeMGR != null:
		ThemeMGR.register_theme_applier(self)
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)
	apply_theme()


## 语言切换：刷新格式化后的游玩次数文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or _record.is_empty():
		return
	_update_main_info(float(_record.get("pp", 0.0)), int(_record.get("playCount", 0)))


func _exit_tree() -> void:
	if ThemeMGR != null:
		ThemeMGR.unregister_theme_applier(self)


## 毛玻璃记录行 + 统一字体/配色，随主题刷新
func apply_theme() -> void:
	GlassStyle.configure_glass(self, "card")
	var primary := GlassStyle.text_primary()
	var secondary := GlassStyle.text_secondary()
	var dim := GlassStyle.text_dim()
	GlassStyle.apply_font(%MidiName, "semibold", 28)
	_set_scroll_color(%MidiName, primary)
	GlassStyle.apply_font(%MidiAuthor, "regular", 18)
	_set_scroll_color(%MidiAuthor, secondary)
	GlassStyle.apply_font(%RecordDate, "regular", 18)
	%RecordDate.add_theme_color_override("font_color", dim)
	GlassStyle.apply_font(%Score, "display", 32)
	%Score.add_theme_color_override("font_color", GlassStyle.display_text_color())
	GlassStyle.apply_font(%PP, "semibold", 24)
	%PP.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
	GlassStyle.apply_font(%MainInfo, "semibold", 28)
	%MainInfo.add_theme_color_override("font_color", GlassStyle.accent_text("violet"))
	for label in [%MaxCombo, %Perfect, %Great, %Good, %Bad, %Miss]:
		GlassStyle.apply_font(label, "semibold", 20)
	%MaxCombo.add_theme_color_override("font_color", primary)
	# 判定色在浅色玻璃底上压暗一档，保证可读
	var light := GlassStyle.is_light()
	for pair in [
		[%Perfect, Color("#FF50FD")],
		[%Great, Color("#FF7600")],
		[%Good, Color("#0AE000")],
		[%Bad, Color("#1CB0FF")],
		[%Miss, Color("#DC3450")],
	]:
		var judge_label := pair[0] as Label
		var judge_color: Color = pair[1]
		judge_label.add_theme_color_override("font_color",
			judge_color.darkened(0.30) if light else judge_color)
	var upper := %MaxCombo.get_node_or_null("UpperTitle") as Label
	if upper != null:
		GlassStyle.apply_font(upper, "label", 13)
		upper.add_theme_color_override("font_color", dim)
		upper.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0))


func _set_scroll_color(label: Control, color: Color) -> void:
	if label.has_method("set_locked_color"):
		label.call("set_locked_color", color)


func _on_detail_pressed() -> void:
	detail_requested.emit(_record, get_global_rect(), %Button)

## 设置列表类型（列表加载器在 setup_record 前调用，或直接传给 setup_record 的 mode）
func set_mode(mode: int) -> void:
	record_mode = mode

## 填充一条记录
## data 字段（camelCase，与服务端 DTO 对齐）：
##   midiName / songName  谱面名
##   midiAuthor           MIDI 作者（MIG-1：原 authorName 实为 MIDI 作者，随服务端字段二合一改名）
##   playedAt             游玩时间（ISO 8601 字符串）
##   totalScore / score   总分
##   pp                   pp 值
##   maxCombo             最大连击
##   perfectCount / greatCount / goodCount / badCount / missCount  各判定数
##   playCount            游玩次数（仅 MOST 模式用）
##   rank                 评级（可选，"W" = 中途退出，整体半透明）
## mode: RecordMode，传 -1 沿用 set_mode 设置的值
func setup_record(data: Dictionary, mode: int = -1) -> void:
	if mode >= 0:
		record_mode = mode

	_record = data
	_midi_hash = str(data.get("midiHash", ""))

	%MidiName.set_scroll_text(_pick_str(data, ["midiName", "songName"], "—"))
	%MidiAuthor.set_scroll_text(_pick_str(data, ["midiAuthor"], "—"))
	%RecordDate.text = _format_played_at(_pick_str(data, ["playedAt"], ""))

	%Score.text = _format_number(int(_pick(data, ["totalScore", "score"], 0)))
	var pp := float(data.get("pp", 0.0))
	%PP.text = "%.2f pp" % pp

	%MaxCombo.text = str(int(data.get("maxCombo", 0)))
	%Perfect.text = str(int(data.get("perfectCount", 0)))
	%Great.text = str(int(data.get("greatCount", 0)))
	%Bad.text = str(int(data.get("badCount", 0)))
	%Good.text = str(int(data.get("goodCount", 0)))
	%Miss.text = str(int(data.get("missCount", 0)))

	# W 评级（中途退出）整体半透明
	set_withdraw_state(str(data.get("rank", "")) == "W")

	_update_main_info(pp, int(data.get("playCount", 0)))

	# 池项复用：先清掉上一条记录的封面，再按需加载新封面
	_cover_gen += 1
	%Cover.texture = null
	if bool(data.get("hasCover", false)) and not _midi_hash.is_empty():
		_load_remote_cover(_midi_hash, data, _cover_gen)

## 设置中途退出（W 评级）状态：整体半透明以区分正常完成记录
func set_withdraw_state(withdraw: bool) -> void:
	modulate.a = 0.4 if withdraw else 1.0

## 从服务端加载曲包封面：优先内容寻址 /media/covers/{封面哈希}.{ext}，
## 老服务端回退裸旧端点 /api/charts/{hash}/cover（见 Core/CoverUrl.gd）。
## 内容寻址 URL 同图同 URL，客户端图片缓存因此不会再把共用封面存成 N 份。
func _load_remote_cover(chart_hash: String, data: Dictionary, gen: int) -> void:
	if ServiceHub.net == null or not ServiceHub.net.is_online:
		return
	# 列表项若已拼好绝对 URL（ProfileView._item_for_record）就直接用，
	# 避免二次构造时丢掉 coverUrl 字段。
	var raw_url = data.get("cover_url", "")
	var cover_url := "" if raw_url == null else str(raw_url)
	if cover_url.is_empty():
		cover_url = CoverUrl.from_chart(ServiceHub.net.server_url, chart_hash, data)
	if cover_url.is_empty():
		return
	# 先隐藏默认封面，避免加载失败时显示占位图
	%Cover.texture = null
	if gen != _cover_gen:
		return
	HttpImageLoader.load(cover_url, self, func(tex: Texture2D) -> void:
		if not is_instance_valid(self) or gen != _cover_gen:
			return
		if tex:
			%Cover.texture = tex
	)

## 按 RecordMode 调整 MainInfo 显示内容与 PP 标签可见性
func _update_main_info(pp: float, play_count: int) -> void:
	match record_mode:
		RecordMode.RECENT:
			# 最近游玩：右侧不显示额外信息
			%MainInfo.visible = false
			%PP.visible = true
		RecordMode.BEST:
			# 最佳记录：分数旁不再重复显示 pp，改用 MainInfo 显示
			%PP.visible = false
			%MainInfo.visible = true
			%MainInfo.text = "%.2f pp" % pp
		RecordMode.MOST:
			# 最多游玩：MainInfo 只显示游玩次数
			%PP.visible = true
			%MainInfo.visible = true
			%MainInfo.text = I18n.fmt("%d 次", [play_count])

## 取 data 中第一个存在的键值（Variant）
func _pick(data: Dictionary, keys: Array, default: Variant) -> Variant:
	for k in keys:
		if data.has(k) and data[k] != null:
			return data[k]
	return default

## 取 data 中第一个存在的键值（String）
func _pick_str(data: Dictionary, keys: Array, default: String) -> String:
	return str(_pick(data, keys, default))

## 千位分隔格式化（999999999 → "999,999,999"）
func _format_number(n: int) -> String:
	var neg := n < 0
	var s := str(abs(n))
	var out := ""
	var cnt := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		cnt += 1
		if cnt % 3 == 0 and i > 0:
			out = "," + out
	return ("-" if neg else "") + out

## ISO 8601 时间 → 按设备本地时区显示 "YYYY-MM-DD HH:MM:SS"
func _format_played_at(played_at: String) -> String:
	if played_at.is_empty():
		return ""
	var unix_time := TimeFormat.parse_iso8601(played_at)
	if unix_time >= 0:
		return TimeFormat.format_local(unix_time, true)
	var s := played_at.replace("T", " ")
	if s.contains("."):
		s = s.substr(0, s.find("."))
	if s.length() > 19:
		s = s.substr(0, 19)
	return s
