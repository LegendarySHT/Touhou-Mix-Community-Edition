extends Control
## 启动更新提示页：展示新版本信息与更新内容，以及前往下载/忽略此版本/稍后提醒操作。
## 由 PopupWindow 作为页签 12 加载，操作结果通过信号交给 PopupWindow。

signal download_requested
signal ignore_requested
signal dismiss_requested

var _result: Dictionary = {}
var _has_result: bool = false

func _ready() -> void:
	%DownloadBtn.pressed.connect(func() -> void: download_requested.emit())
	%IgnoreBtn.pressed.connect(func() -> void: ignore_requested.emit())
	%LaterBtn.pressed.connect(func() -> void: dismiss_requested.emit())
	# 动态文案统一由 I18n 产出译文，关闭自动翻译避免二次翻译
	%VersionLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%MetaLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%ChangesLabel.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	%DownloadBtn.auto_translate_mode = Control.AUTO_TRANSLATE_MODE_DISABLED
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)

func _exit_tree() -> void:
	if I18n and I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.disconnect(_on_language_changed)

## 语言切换后按保存的更新结果重新生成本页文案
func _on_language_changed(_language_index: int) -> void:
	if not is_inside_tree() or not _has_result:
		return
	_refresh()

## 用 VersionManager.check_for_updates() 的结果字典填充提示内容
func setup(result: Dictionary) -> void:
	_result = result
	_has_result = true
	_refresh()

func _refresh() -> void:
	var latest := str(_result.get("latest", "")).strip_edges()
	var current := str(_result.get("current", "")).strip_edges()
	var forced := bool(_result.get("forced", false))
	var entry_variant: Variant = _result.get("latest_entry", {})
	var entry: Dictionary = entry_variant if entry_variant is Dictionary else {}
	%VersionLabel.text = I18n.fmt("发现新版本 v%s", [latest]) if not latest.is_empty() else I18n.t("发现新版本")

	var meta := PackedStringArray()
	if not current.is_empty():
		meta.append(I18n.fmt("当前版本 v%s", [current]))
	var date := str(entry.get("published_at", "")).strip_edges()
	if not date.is_empty():
		meta.append(I18n.fmt("发布日期 %s", [date]))
	%MetaLabel.text = " · ".join(meta)
	%MetaLabel.visible = not meta.is_empty()

	%ForcedLabel.visible = forced

	var lines := PackedStringArray()
	var changes_variant: Variant = entry.get("changes", [])
	if changes_variant is Array:
		for change in changes_variant:
			var line := str(change).strip_edges()
			if not line.is_empty():
				lines.append("• " + line)
	%ChangesLabel.text = "\n".join(lines) if not lines.is_empty() else I18n.t("暂无更新说明")

	%IgnoreBtn.visible = not forced
	var urls := VersionManager.collect_download_urls(_result)
	%DownloadBtn.disabled = urls.is_empty()
	%DownloadBtn.text = I18n.t("前往下载") if not urls.is_empty() else I18n.t("暂无下载地址")

## 键盘/手柄打开弹窗时的默认焦点：有下载地址时落在「前往下载」
func get_primary_button() -> Control:
	if %DownloadBtn != null and not %DownloadBtn.disabled:
		return %DownloadBtn
	return %LaterBtn
