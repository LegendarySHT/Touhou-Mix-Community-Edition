## 文件系统管理器
## 负责管理游戏资源目录（谱面、皮肤、音源、日志等）
## 支持自动初始化默认内容和玩家自定义内容的热加载
## Android 平台使用外部可见路径，其他平台使用 user://
extends Node

class_name FileSystemManager

## ServiceHub 服务声明：id 与依赖，注册时自动读取（见 Services/ServiceHub.gd）
const SERVICE_ID := "FileSystemManager"
const SERVICE_DEPS := ["ConfigManager", "ChartDB", "SkinMGR", "ParticleMGR", "CharaMGR"]

## 单例实例
static var instance: FileSystemManager

## ========== 目录路径定义（通过 PathHelper 动态获取） ==========
## 使用 getter 确保运行时才求值，避免类加载期间 OS.has_feature() 未就绪的问题
static var BASE_DIR: String:
	get: return PathHelper.get_base_dir()
static var CHARTS_DIR: String:
	get: return PathHelper.get_charts_dir()
static var SKINS_DIR: String:
	get: return PathHelper.get_skins_dir()
static var PARTICLES_DIR: String:
	get: return PathHelper.get_particles_dir()
static var SOUNDFONT_DIR: String:
	get: return PathHelper.get_soundfont_dir()
static var BACKGROUND_DIR: String:
	get: return PathHelper.get_background_dir()
static var LOGS_DIR: String:
	get: return PathHelper.get_logs_dir()
static var SETTINGS_DIR: String:
	get: return PathHelper.get_settings_dir()

## 默认资源源目录
const DEFAULT_CHARTS_SRC = "res://Resources/Charts/"
const DEFAULT_SOUNDFONT_SRC = "res://Resources/Soundfont/"
const DEFAULT_BACKGROUND_SRC = "res://Resources/BackgroundImage/"
## 中央封面目录：封面以 {coverHash}.{ext} 命名，由谱面 JSON 的 coverHash 引用
const DEFAULT_COVERS_SRC = "res://Resources/Covers/"
## 查找中央封面时尝试的扩展名（coverHash 纯哈希不带扩展名）
const COVER_HASH_EXTS = ["jpg", "jpeg", "png", "webp"]
## 默认封面路径（兜底用，res:// 中的默认封面资源）
const DEFAULT_COVER_PATH := "res://Resources/Covers/423be8d161a8a972c9014454921864a9.jpg"
## 封面保存位置：0 = 歌曲目录与在线缓存文件夹都保留，1 = 仅在线缓存文件夹
const COVER_SAVE_LOCATION_BOTH := 0
const COVER_SAVE_LOCATION_CACHE_ONLY := 1

## 内置谱面目录位于只读的 res:// 资源中；写操作前需复制到用户 Charts 目录形成覆盖层
static func is_res_path(path: String) -> bool:
	return path.begins_with("res://")

## 路径是否位于内置谱面目录（只读）
static func is_builtin_chart_path(path: String) -> bool:
	return path.begins_with(DEFAULT_CHARTS_SRC)

## 通用加载/导入提示文案（ProcessTip，与 Main.tscn 默认文案一致）
const LOADING_TIP_TEXT := "加载中，请稍后"
const COPY_TIP_TEXT := "正在初始化资源，请稍后"
const SCAN_TIP_TEXT := "正在扫描谱面，请稍后"

## 图片文件扩展名列表（Godot 导出时会被转换为 .ctex，无法通过 FileAccess 直接读取）
## SVG 同样经导入器转为纹理资源，复制到 user:// 时栅格化为 PNG（见 _copy_image_via_resource_loader）
const IMAGE_EXTENSIONS = ["jpg", "jpeg", "png", "webp", "svg"]

## .import 文件后缀（Godot 导出后，res:// 中的图片以 xxx.jpg.import 形式存在）
const IMPORT_SUFFIX = ".import"

## charts 扫描分片大小：每片包含的目录数
## 2000 谱面 → ~32 片，由 WorkerThreadPool 按核心数调度，足够并行粒度
const CHART_SCAN_CHUNK_SIZE := 64

## 隔离原因子目录名：扫描时发现的无效/重复用户谱面整体移入存储根 QuarantineCharts/<reason>/
const QUARANTINE_REASON_INVALID := "invalid"
const QUARANTINE_REASON_DUPLICATE := "duplicate"

## 曲库保留目录名（隐藏目录不参与扫描与去重枚举）
static func is_reserved_chart_dir_name(folder_name: String) -> bool:
	return folder_name.begins_with(".")

## ========== 资源索引 ==========
## 谱面索引 {chart_id: ChartMetadata}
var charts_index: Dictionary = {}

## 音源索引 {soundfont_name: {path, size_mb, is_builtin}}
var soundfonts_index: Dictionary = {}

## 背景图索引 {background_name: String(path)}
var backgrounds_index: Dictionary = {}

## 封面纹理缓存上限：滚动回看不重新读盘的窗口大小，超出按最久未用淘汰
## 单张封面 512~600px RGBA8 约 1MB，上限 64 时纹理可占 60MB+（实测纹理总量 92MB 的大头）
const COVER_TEXTURE_CACHE_MAX := 24

## 封面纹理强引用 LRU 缓存 {cover_path: Texture2D}，上限 COVER_TEXTURE_CACHE_MAX
## 旧 WeakRef 方案下滚出窗口的卡片一释放纹理就被 GC，快速滚动滚回必然重新读盘解码；
## 强引用 + 容量上限后，近期看过的封面直接命中，超出上限才淘汰最早的
var _cover_texture_cache: Dictionary = {}

## coverHash → 稳定封面缓存键路径
## 同一 coverHash 的封面内容必然一致，复用首个解析到的真实路径作为缓存键，
## 使不同歌曲（不同 cover_path）指向同一份 Texture，实现封面去重
## clear_cover_cache 时一并清空，防止谱面删除后键指向已不存在的路径
var _cover_hash_to_path: Dictionary = {}

## ========== 反向索引 ==========
## {chart_id: folder_name}
var _chart_id_to_folder: Dictionary = {}
## {file_hash: folder_name}
var _hash_to_folder: Dictionary = {}
## 封面路径查询结果记忆 {file_hash\u0001midi_id: path}。
## 列表滚动时同一批 ids 会被反复问（每次卡片绑定都问一次），而反向索引没命中时
## lookup_chart 会退化成 charts_index 全表线性扫描（2000+ 项），不记下来就是每帧几十次全扫。
## ⚠️ 记忆的是**绝对路径**，所以任何「同一 hash 的封面路径可能变了」的操作都必须作废它：
## 删除谱面、同 hash 重新索引到新目录（重下/导入/换存储根）。统一走
## invalidate_cover_path_memo()，别在各处手写 clear()。
var _cover_path_memo: Dictionary = {}
## 封面文件存在性记忆 {path: 最终路径}：`default_cover_if_missing` 的 FileAccess.file_exists
## 一次约 1.5ms（Android 走 SAF 更贵），而绑定一屏卡片就是几十次同路径询问。
## 不存在 → 记成 DEFAULT_COVER_PATH，存在 → 记成原路径，两种情况都只需要 stat 一次。
## 同上：记住「不存在」后文件才落盘，也会变成永久的假缺失，必须随路径记忆一起作废。
var _cover_exists_memo: Dictionary = {}
## ========== 音频文件索引 ==========
## [{file_name, path, format, chart_id, song_name}]
var audio_files_index: Array[Dictionary] = []

## ========== 人声文件速查索引 ==========
## {folder_name: vocal_path} —— 扫描时同步构建（标准 vocal.<ext> 优先，回退该谱面首个音频），
## 供人声解析 / 播放侧 O(1) 查询，不再逐个目录遍历
var vocal_files_index: Dictionary = {}

## 音频文件条目（DB 速查库 audio_files 集合的落盘形状，含 is_vocal 标记）
## [{path, folder_name, chart_id, file_name, format, song_name, size, mtime, is_vocal}]
## 与 audio_files_index 同源同时构建，只用于写库，运行时查询走上面两个索引
var _audio_file_entries: Array[Dictionary] = []

## ========== 状态标志 ==========
var is_initialized: bool = false
var is_scanning: bool = false
var resources_scanned: bool = false  ## 标记资源扫描是否已完成
## 存储根迁移后强制全量扫描（跳过 DB 缓存恢复，重建投影中的绝对路径）
## 由 StorageManager.recover_and_resolve() 在检测到刚迁移时置位，扫描结束后复位
var force_full_rescan: bool = false
## 后台缓存校验进行中标志（fire-and-forget 协程 _await_cache_validation 运行期间为 true）
## 此期间 charts_index 可能被协程 clear + 重建，外部若要安全读取/删除需 await await_busy_done()
var _is_validating: bool = false

## 结构变更检测：扫描前拍下的 (folder_name -> "album_id|song_id") 快照
## 扫描/校验完成后对比，不一致则 emit charts_structure_changed 让 AlbumView/SongView 统一刷新
var _pre_scan_structure: Dictionary = {}

## ========== 信号 ==========
signal resources_ready

## 是否正忙于扫描或后台校验（外部判断 charts_index 是否稳定）
func is_busy() -> bool:
	return is_scanning or _is_validating

## 等待扫描 + 后台校验全部完成（charts_index 稳定可读）
## DelView 构建页 / rescan 前调用，防止与后台校验协程并发 clobber charts_index
func await_busy_done() -> void:
	while is_scanning or _is_validating:
		await get_tree().process_frame

## 在 worker 线程执行 work 并逐帧等待，返回 work 的返回值
## 用于把 DB 读写、目录清理等耗时操作移出主线程（work 内不得操作场景树/UI）
func _await_worker_task(task_name: String, work: Callable) -> Variant:
	var rw: Dictionary = {}
	var runner := func() -> void:
		rw["result"] = work.call()
	var tid := WorkerThreadPool.add_task(runner, false, task_name)
	while not WorkerThreadPool.is_task_completed(tid):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(tid)
	if not rw.has("result"):
		GLogger.error("后台任务未返回结果: %s" % task_name, "FileSystemManager")
		return null
	return rw["result"]

## 记录当前 DB 内的结构快照（扫描/校验前调用，全表读取在 worker 线程执行）
func _snapshot_structure_pre() -> void:
	if ChartDB.IsOpen():
		var snapshot: Variant = await _await_worker_task("StructureSnapshot", func(): return ChartDB.GetStructureSnapshot())
		if snapshot is Dictionary:
			_pre_scan_structure = snapshot
		else:
			GLogger.error("读取结构快照失败: 后台任务返回类型异常", "FileSystemManager")
			_pre_scan_structure.clear()
	else:
		_pre_scan_structure.clear()

## 对比快照 + DB 最新结构；不一致则 emit charts_structure_changed 让 UI 统一刷新
## 仅扫描/校验全部完成后调用一次，避免中间刷新卡顿
func _snapshot_structure_check_and_emit() -> void:
	if not ChartDB.IsOpen():
		return
	var after_v: Variant = await _await_worker_task("StructureSnapshot", func(): return ChartDB.GetStructureSnapshot())
	if not (after_v is Dictionary):
		GLogger.error("读取结构快照失败: 后台任务返回类型异常", "FileSystemManager")
		return
	var after: Dictionary = after_v
	if after == _pre_scan_structure:
		return
	var before_size: int = _pre_scan_structure.size()
	var after_size: int = after.size()
	_pre_scan_structure = after
	EvtBus.charts_structure_changed.emit()
	GLogger.info("结构已变化: 谱面数 %d -> %d，已发出 charts_structure_changed" % [
		before_size, after_size
	], "FileSystemManager")

func _ready() -> void:
	if instance == null:
		instance = self
	else:
		queue_free()
	
	add_to_group("singleton")
	
	# 输出平台信息以便调试
	var platform = OS.get_name()
	var user_data_dir = OS.get_user_data_dir()
	GLogger.debug("平台: %s" % platform, "FileSystemManager")
	GLogger.debug("用户数据目录: %s" % user_data_dir, "FileSystemManager")
	GLogger.debug("基础目录: %s" % BASE_DIR, "FileSystemManager")
	GLogger.debug("谱面目录: %s" % CHARTS_DIR, "FileSystemManager")
	if PathHelper.is_android():
		GLogger.info("Android 外部存储已启用", "FileSystemManager")
		GLogger.debug(PathHelper.get_debug_info(), "FileSystemManager")
	GLogger.info("初始化完成", "FileSystemManager")

## 检查关键 res:// 资源是否在导出包中存在（Android 调试用）
func check_critical_resources() -> void:
	GLogger.info("检查 PCK 关键资源", "FileSystemManager")
	
	var critical_resources = {
		"Config": "res://Resources/Config/config.ini",
		"Charts Directory": DEFAULT_CHARTS_SRC,
		"Soundfont Directory": DEFAULT_SOUNDFONT_SRC,
		"Background Directory": DEFAULT_BACKGROUND_SRC,
		"Skins Directory": SkinManager.DEFAULT_SKINS_SRC,
		"Particles Directory": ServiceHub.particle.DEFAULT_PARTICLES_SRC,
		"Charas Directory": ServiceHub.chara.DEFAULT_CHARAS_SRC
	}
	
	for resource_name in critical_resources.keys():
		var resource_path = critical_resources[resource_name]
		var exists = false
		
		# 检查文件或目录是否存在
		if resource_path.ends_with("/"):
			exists = DirAccess.dir_exists_absolute(resource_path)
		else:
			exists = FileAccess.file_exists(resource_path)
		
		if not exists:
			GLogger.error("关键资源缺失: %s [%s]（请检查导出配置）" % [resource_name, resource_path], "FileSystemManager")

## 初始化目录结构（修改为异步等待资源复制完成）
func initialize_directory_structure() -> void:
	if is_initialized:
		GLogger.warning("目录结构已初始化，忽略重复调用", "FileSystemManager")
		return
	
	GLogger.info("开始初始化目录结构", "FileSystemManager")
	
	# Android 平台：首先检查关键资源是否被正确导出
	check_critical_resources()
	
	# 创建所有必需目录
	var directories = [
		CHARTS_DIR,
		SKINS_DIR,
		PARTICLES_DIR,
		SOUNDFONT_DIR,
		BACKGROUND_DIR,
		LOGS_DIR,
		SETTINGS_DIR
	]
	
	for dir_path in directories:
		_ensure_directory_exists(dir_path)

	# 媒体库隔离标记必须早于任何媒体文件落盘：玩家把存储位置设到公共目录后，
	# 谱面封面/背景图/皮肤贴图会被系统相册索引（见 PathHelper.NOMEDIA_GUARD_DIRS）
	_ensure_media_scanner_guard()

	# 启动文件处理串行管线：先复制默认资源 → 再导入外部文件 → 最后扫描并更新数据库缓存
	await _copy_default_resources_async()
	if ServiceHub.importer != null:
		var can_continue := await ServiceHub.importer.process_startup_files()
		if not can_continue:
			# 导入的配置需要重启：不再继续扫描，等待导入模块退出游戏
			return
	_scan_all_resources()

## 媒体库隔离：给存储根下的游戏媒体目录立 .nomedia 标记（仅 Android + 非私有路径生效）
## 调用时机必须早于媒体文件落盘：启动建目录之后、存储根热切换重建索引之前。
## create_missing=true 时连投放目录（Charts/Skins/...）一起建好——玩家往这些目录里
## 丢自己的封面/皮肤时，目录与标记都已在位，不必等某次扫描才发现。
## 标记是 "." 开头的隐藏文件，各目录扫描循环都跳过它，不影响任何索引。
##
## 【只写标记，绝不碰 MediaStore —— 这是已经踩爆过的坑】
## 早先这里还会调 AndroidBridge 按路径前缀 delete MediaStore 行，想"清掉已被索引进
## 相册的旧封面"。实测证明那个 API 在持有 MANAGE_EXTERNAL_STORAGE 时是**物理删除**：
## 玩家把存储位置设到公共目录后，Charts/ 下 789 个谱面目录、Skins/ 贴图、
## BackgroundImage/ 被整体清空且不进回收站，不可恢复。
## 现在只做标记这一件事：标记能阻止**之后**落盘的媒体被索引（实测有效），
## 代价是先前已索引的少量旧缩略图会留在相册里——那只是视觉噪音，点开仍能正常显示。
## 为了消掉这点噪音去冒删玩家数据的风险，是绝对不能接受的取舍。
func _ensure_media_scanner_guard(create_missing: bool = true) -> void:
	if not PathHelper.needs_nomedia_guard():
		return
	var created := PathHelper.ensure_nomedia_guard("", create_missing)
	if created > 0:
		GLogger.info("已为 %d 个媒体目录添加 .nomedia 标记 (存储根 %s)"
			% [created, PathHelper.get_storage_root()], "FileSystemManager")

## 确保目录存在，不存在则创建
## 使用 make_dir_recursive_absolute 以兼容 Android 绝对路径
func _ensure_directory_exists(dir_path: String) -> bool:
	if DirAccess.dir_exists_absolute(dir_path):
		return true
	
	var error = DirAccess.make_dir_recursive_absolute(dir_path)
	if error == OK:
		GLogger.debug("已创建目录: %s" % dir_path, "FileSystemManager")
		return true
	else:
		GLogger.error("创建目录失败: %s (err=%d)" % [dir_path, error], "FileSystemManager")
		return false

## 异步复制默认资源（目录为空才复制；带统一进度条 UI）
## 仅负责文件复制，导入与数据库扫描由 initialize_directory_structure 串行编排
func _copy_default_resources_async() -> void:
	# 统计本次需要执行的操作总数（皮肤/背景各计 1 步；内置谱面直接读取 res://，不复制）
	var total_steps := 0
	if _is_directory_empty(SKINS_DIR):
		total_steps += 1
	if _is_directory_empty(BACKGROUND_DIR):
		total_steps += 1

	var bar: ProgressBar = null
	if total_steps > 0:
		bar = show_progress_ui(COPY_TIP_TEXT, total_steps)["bar"]

	var done := 0
	# 内置谱面始终从 res://Resources/Charts 直接读取，不再复制到用户 Charts 目录
	_ensure_directory_exists(CHARTS_DIR)

	# 复制皮肤（目录为空，或只剩空壳：skin.ini 在、贴图全没了）
	# 皮肤只有几个目录，判定代价可忽略，仍在启动时直接检查。
	if _is_directory_empty(SKINS_DIR):
		GLogger.info("皮肤目录为空，复制默认皮肤", "FileSystemManager")
		await _copy_directory_recursive_async(SkinManager.DEFAULT_SKINS_SRC, SKINS_DIR)
		done += 1
		if bar:
			bar.value = minf(done, bar.max_value)
	elif _is_skins_dir_hollow(SKINS_DIR):
		GLogger.warning("皮肤目录疑似空壳（有 skin.ini 但无贴图），从 PCK 恢复默认皮肤", "FileSystemManager")
		await _copy_directory_recursive_async(SkinManager.DEFAULT_SKINS_SRC, SKINS_DIR)
		done += 1
		if bar:
			bar.value = minf(done, bar.max_value)

	# 音源目录：仅创建目录，不复制默认资源
	_ensure_directory_exists(SOUNDFONT_DIR)

	# 复制背景图（若目录为空）
	if _is_directory_empty(BACKGROUND_DIR):
		GLogger.info("背景图目录为空，复制默认背景图", "FileSystemManager")
		await _copy_directory_contents_async(DEFAULT_BACKGROUND_SRC, BACKGROUND_DIR, "jpg,jpeg,png,webp")
		done += 1
		if bar:
			bar.value = minf(done, bar.max_value)

	if total_steps > 0:
		hide_progress_ui()

## 显示统一进度 UI（遮罩 + 提示 + 进度条），供启动期复制/导入/扫描复用
## 返回值：{overlay, tip, bar} 字典，调用方在循环中推进 "bar".value 即可
func show_progress_ui(text: String, max_value: int) -> Dictionary:
	var ui := {
		"overlay": GlobalNodes.popup_window_shader,
		"tip": GlobalNodes.process_tip,
		"bar": GlobalNodes.process_progress,
	}
	var overlay: Control = ui["overlay"]
	var tip: Label = ui["tip"]
	var bar: ProgressBar = ui["bar"]
	if overlay:
		overlay.modulate.a = 1.0  # 复位透明度（与 PopupWindow 的 fade 共享此节点，防御残留 0）
		overlay.visible = true
	if tip:
		tip.visible = true
		tip.text = text
	if bar:
		bar.visible = true
		bar.min_value = 0
		bar.max_value = maxf(max_value, 1)
		bar.value = 0
		bar.show_percentage = true
	return ui

## ========== 顶部细条进度（Main.tscn 的 TaskProgress） ==========
## 与 show_progress_ui 的「遮罩 + 居中提示」互补：这里只有顶部一条细进度，无遮罩、不拦交互，
## 专供"界面仍可操作但后台在跑"的场景（启动后的缓存校验、DelView 删除后的重扫），
## 解决"看不到进度、界面内容突然刷新"的观感问题
func _task_progress_begin(total: int) -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.min_value = 0
	bar.max_value = maxi(total, 1)
	bar.value = 0
	bar.visible = true

## 推进顶部细条进度（已处理项 / 总数由 begin 时给定）
func _task_progress_set(done: int) -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.value = clampi(done, 0, int(bar.max_value))

## 收尾：走满后隐藏（避免残留一条空进度条常驻顶部）
func _task_progress_end() -> void:
	var bar := GlobalNodes.task_progress
	if bar == null:
		return
	bar.value = bar.max_value
	bar.visible = false

## 隐藏统一进度 UI 并复位提示文案
func hide_progress_ui() -> void:
	var overlay: Control = GlobalNodes.popup_window_shader
	var tip: Label = GlobalNodes.process_tip
	var bar: ProgressBar = GlobalNodes.process_progress
	var cancel: Button = GlobalNodes.process_cancel
	if bar:
		bar.visible = false
	if cancel:
		cancel.visible = false
	if tip:
		tip.text = LOADING_TIP_TEXT
	if overlay:
		overlay.visible = false

## 把新导入的谱面文件夹扫描并写入 DB 缓存（复用分片扫描 worker）
## 使随后的 _scan_all_resources 阶段 A 从缓存即可构建 charts_index，谱面立即可见
func _sync_imported_charts_to_db(imported_folders: Array) -> void:
	var chart_tasks := _start_charts_scan_tasks(imported_folders)
	while not _all_chart_tasks_completed(chart_tasks):
		await get_tree().process_frame
	for t in chart_tasks:
		WorkerThreadPool.wait_for_task_completion(t.id)

	var new_data: Dictionary = {}
	for t in chart_tasks:
		var task_rw: Dictionary = t.result
		var charts_data: Dictionary = task_rw.get("charts", {})
		for folder_name in charts_data.keys():
			new_data[folder_name] = charts_data[folder_name]
	if new_data.is_empty():
		return
	await _save_charts_cache(new_data)
	GLogger.info("导入完成，已将 %d 个新谱面同步到 DB 缓存（无需等后台校验）" % new_data.size(), "FileSystemManager")

## 运行期导入完成后刷新索引与数据层
## 纯单文件谱面/人声导入走 refresh_chart_folders 增量刷新，避免全量扫描；
## 含皮肤/特效/音源/背景等非谱面资源时才走 rescan_resources 全量重建。
## 最后通知 DataManager 重建水合缓存。
func refresh_after_import(imported_chart_folders: Array, imported_assets: bool = true) -> void:
	await await_busy_done()
	var charts_changed := not imported_chart_folders.is_empty()
	if charts_changed:
		if imported_assets:
			# 有皮肤/特效/音源/背景等非谱面资源，仍需全量重建这些索引
			if ChartDB.IsOpen():
				await _sync_imported_charts_to_db(imported_chart_folders)
			await rescan_resources()
		else:
			# 纯单文件谱面/人声导入：只增量刷新涉及的谱面，不做全量扫描
			await refresh_chart_folders(imported_chart_folders)
	elif imported_assets:
		await rescan_resources()
	if charts_changed:
		DataMGR.reload_after_import()

## 统计默认谱面源目录下的子目录数（供复制进度条 max 使用）
func _count_default_chart_folders() -> int:
	var source_dir := DirAccess.open(DEFAULT_CHARTS_SRC)
	if source_dir == null:
		return 0
	var count := 0
	source_dir.list_dir_begin()
	var entry_name := source_dir.get_next()
	while entry_name != "":
		if source_dir.current_is_dir() and not entry_name.begins_with("."):
			count += 1
		entry_name = source_dir.get_next()
	source_dir.list_dir_end()
	return count

## 统计目录下所有非隐藏文件数（递归，供复制进度条使用）
func _count_files_recursive(dir_path: String) -> int:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return 0
	var count := 0
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while entry_name != "":
		if not entry_name.begins_with("."):
			if dir.current_is_dir():
				count += _count_files_recursive(dir_path.path_join(entry_name))
			else:
				count += 1
		entry_name = dir.get_next()
	dir.list_dir_end()
	return count

## 统计目录顶层匹配扩展名的文件数（判定规则与 _copy_directory_contents_async 一致）
func _count_directory_files(dir_path: String, extensions: String) -> int:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return 0
	var ext_list := extensions.split(",")
	var count := 0
	dir.list_dir_begin()
	var entry_name := dir.get_next()
	while entry_name != "":
		if not dir.current_is_dir() and not entry_name.begins_with("."):
			var original_name := _strip_import_suffix(entry_name) if _is_image_import_file(entry_name) else entry_name
			if ext_list.has(original_name.get_extension().to_lower()):
				count += 1
		entry_name = dir.get_next()
	dir.list_dir_end()
	return count

## 异步复制所有默认谱面（在每个文件夹复制后让步）
## progress_bar: 非空则每复制完一个谱面目录推进一次进度；progress_cb: 可选，每处理一个目录回调 1 次
## 返回实际复制的目录数
## skip_existing=true 时只补"目标目录里一个文件都没有"的谱面（修复用）：
##   修复可能被玩家中途退出/系统杀进程打断，必须可续跑 —— 每次启动只补剩下的空目录，
##   已恢复的跳过，直到全部补完。绝不能"整体判一次空壳"就决定做不做：
##   部分恢复后整体不再算空壳，剩下的目录就永远补不回来了（实测踩过）。
func _copy_default_charts_async(progress_bar: ProgressBar = null, skip_existing: bool = false, progress_cb: Callable = Callable()) -> int:
	var source_base = DEFAULT_CHARTS_SRC
	var dest_base = CHARTS_DIR
	
	if not DirAccess.dir_exists_absolute(source_base):
		GLogger.warning("PCK 中缺少内置谱面目录: %s" % source_base, "FileSystemManager")
		return 0
	
	GLogger.info("开始从 PCK 复制默认谱面", "FileSystemManager")
	
	var source_dir = DirAccess.open(source_base)
	if not source_dir:
		GLogger.error("打开内置谱面目录失败: %s (err=%d)" % [source_base, DirAccess.get_open_error()], "FileSystemManager")
		return 0
	
	source_dir.list_dir_begin()
	var chart_folder = source_dir.get_next()
	var copied_count := 0
	
	while chart_folder != "":
		if source_dir.current_is_dir() and not chart_folder.begins_with("."):
			var source_chart_path = source_base + chart_folder
			var dest_chart_path = dest_base + chart_folder
			
			if not DirAccess.dir_exists_absolute(dest_chart_path):
				DirAccess.make_dir_absolute(dest_chart_path)
			elif skip_existing and not _is_directory_empty(dest_chart_path):
				# 已有内容：修复模式下不动它（可能是玩家自己改过的谱面）
				if progress_cb.is_valid():
					progress_cb.call(1)
				chart_folder = source_dir.get_next()
				continue
			
			# 复制该文件夹内的所有文件（内部已改为可让步的版本）
			if await _copy_chart_files_from_pck_async(source_chart_path, dest_chart_path):
				copied_count += 1

			# 依据 JSON coverHash 从中央封面目录复制封面（封面已移出曲包）
			_copy_default_cover(dest_chart_path)

			if progress_bar:
				progress_bar.value = minf(copied_count, progress_bar.max_value)
			if progress_cb.is_valid():
				progress_cb.call(1)
			
			# 每处理完一个 chart 文件夹，让出一帧，保持界面响应
			await get_tree().process_frame
		
		chart_folder = source_dir.get_next()
	
	source_dir.list_dir_end()
	GLogger.info("已从 PCK 复制 %d 个谱面文件夹" % copied_count, "FileSystemManager")
	return copied_count

## 异步复制单个 chart 文件夹的所有文件（内部处理图片时使用资源加载器）
func _copy_chart_files_from_pck_async(source_path: String, dest_path: String) -> bool:
	var source_dir = DirAccess.open(source_path)
	if not source_dir:
		GLogger.warning("打开谱面文件夹失败: %s (err=%d)" % [source_path, DirAccess.get_open_error()], "FileSystemManager")
		return false
	
	var success = false
	source_dir.list_dir_begin()
	var file_name = source_dir.get_next()
	
	while file_name != "":
		if not source_dir.current_is_dir():
			if _is_image_import_file(file_name):
				var original_name = _strip_import_suffix(file_name)
				var source_resource = source_path + "/" + original_name
				var dest_file = dest_path + "/" + original_name
				if _copy_image_via_resource_loader(source_resource, dest_file):
					success = true
			else:
				var source_file = source_path + "/" + file_name
				var dest_file = dest_path + "/" + file_name
				if _copy_file_from_pck(source_file, dest_file):
					success = true
			
			# 每复制一个文件后让出（可选，可减少卡顿感）
			await get_tree().process_frame
		
		file_name = source_dir.get_next()
	
	source_dir.list_dir_end()
	return success


## 判断目录是否包含可用的谱面核心文件（info.json/{id}.json 与 song.mid/{id}.mid）
static func _dir_has_chart_files(chart_path: String, folder_name: String) -> bool:
	if chart_path.is_empty() or folder_name.is_empty():
		return false
	var chart_id := folder_name.split("_")[0]
	var has_json := FileAccess.file_exists(chart_path.path_join("info.json")) \
		or FileAccess.file_exists(chart_path.path_join(chart_id + ".json"))
	if not has_json:
		return false
	return FileAccess.file_exists(chart_path.path_join("song.mid")) \
		or FileAccess.file_exists(chart_path.path_join(chart_id + ".mid"))

## 解析谱面可读目录：用户 Charts/<folder> 存在优先，否则内置 res://Resources/Charts/<folder>；都不存在返回空串
func resolve_chart_dir(folder_name: String) -> String:
	if folder_name.is_empty():
		return ""
	var user_path := CHARTS_DIR.path_join(folder_name)
	if DirAccess.dir_exists_absolute(user_path):
		return user_path
	var builtin_path := DEFAULT_CHARTS_SRC.path_join(folder_name)
	if DirAccess.dir_exists_absolute(builtin_path):
		return builtin_path
	return ""

## 按用户目录优先、内置目录兜底的顺序返回存在的谱面目录候选（worker 线程可用）
static func _chart_dir_candidates(folder_name: String) -> Array:
	var result: Array = []
	if folder_name.is_empty():
		return result
	var user_path := CHARTS_DIR.path_join(folder_name)
	if DirAccess.dir_exists_absolute(user_path):
		result.append(user_path)
	var builtin_path := DEFAULT_CHARTS_SRC.path_join(folder_name)
	if DirAccess.dir_exists_absolute(builtin_path) and not result.has(builtin_path):
		result.append(builtin_path)
	return result

## 加载单个谱面：用户目录优先，用户目录损坏/不完整时回落内置目录。
## 用户目录无法解析或缺少必备文件时，在 invalid_out 中登记 folder_name → {reason, path}，
## 由主线程隔离到 QuarantineCharts，不在这里做文件移动（可能在 worker 线程调用）。
func _scan_chart_folder_metadata(folder_name: String, invalid_out: Dictionary = {}) -> Dictionary:
	var last_warnings: Array = []
	var user_path := CHARTS_DIR.path_join(folder_name)
	for chart_path in _chart_dir_candidates(folder_name):
		var candidate := str(chart_path)
		var metadata := _load_chart_metadata(candidate, folder_name)
		if candidate == user_path:
			var invalid_reason := ""
			if not metadata.has("id"):
				var ws = metadata.get("_warnings", [])
				invalid_reason = str(ws[0]) if not ws.is_empty() else "无法解析 info.json"
			elif not _dir_has_chart_files(candidate, folder_name):
				invalid_reason = "缺少 info.json 或 song.mid"
			if not invalid_reason.is_empty():
				invalid_out[folder_name] = {"reason": invalid_reason, "path": candidate}
				for w in metadata.get("_warnings", []):
					last_warnings.append(w)
				continue
			return metadata
		if metadata.has("id"):
			return metadata
		for w in metadata.get("_warnings", []):
			last_warnings.append(w)
	if last_warnings.is_empty():
		last_warnings.append("未找到谱面文件夹: %s" % folder_name)
	return {"_warnings": last_warnings}

## 同步复制内置谱面目录中用户目录缺失的文件（已有文件不覆盖）
func _copy_missing_chart_files_sync(src_dir: String, dest_dir: String) -> bool:
	var src := DirAccess.open(src_dir)
	if src == null:
		GLogger.error("打开内置谱面目录失败: %s (err=%d)" % [src_dir, DirAccess.get_open_error()], "FileSystemManager")
		return false
	src.list_dir_begin()
	var file_name := src.get_next()
	while file_name != "":
		if not src.current_is_dir() and not file_name.begins_with("."):
			if _is_image_import_file(file_name):
				var original_name := _strip_import_suffix(file_name)
				var dest_image := dest_dir.path_join(original_name)
				if not FileAccess.file_exists(dest_image) \
						and not _copy_image_via_resource_loader(src_dir.path_join(original_name), dest_image):
					src.list_dir_end()
					return false
			else:
				var dest_file := dest_dir.path_join(file_name)
				if not FileAccess.file_exists(dest_file) \
						and not _copy_file_from_pck(src_dir.path_join(file_name), dest_file):
					src.list_dir_end()
					return false
		file_name = src.get_next()
	src.list_dir_end()
	return true

## 确保谱面存在可写的用户目录（内置谱面首次写入前复制到用户 Charts，形成用户覆盖层）。
## 返回可写目录路径；失败返回空串并记录错误，不静默继续。
func ensure_writable_chart_folder(folder_name: String) -> String:
	if folder_name.is_empty():
		GLogger.error("准备可写谱面目录失败: folder_name 为空", "FileSystemManager")
		return ""
	var target := CHARTS_DIR.path_join(folder_name)
	var builtin := DEFAULT_CHARTS_SRC.path_join(folder_name)
	var target_exists := DirAccess.dir_exists_absolute(target)
	if not target_exists:
		if not DirAccess.dir_exists_absolute(builtin):
			GLogger.error("准备可写谱面目录失败: 谱面目录不存在 %s" % folder_name, "FileSystemManager")
			return ""
		var mk_err := DirAccess.make_dir_recursive_absolute(target)
		if mk_err != OK:
			GLogger.error("准备可写谱面目录失败: 创建目录失败 %s (err=%d)" % [target, mk_err], "FileSystemManager")
			return ""
		if not _copy_missing_chart_files_sync(builtin, target):
			delete_directory_recursive(target)
			GLogger.error("准备可写谱面目录失败: 复制内置谱面失败 %s" % folder_name, "FileSystemManager")
			return ""
	elif not _dir_has_chart_files(target, folder_name):
		if DirAccess.dir_exists_absolute(builtin):
			if not _copy_missing_chart_files_sync(builtin, target):
				GLogger.error("准备可写谱面目录失败: 补齐用户谱面目录失败 %s" % target, "FileSystemManager")
				return ""
	if not _dir_has_chart_files(target, folder_name):
		GLogger.error("准备可写谱面目录失败: 可写目录缺少 info.json/song.mid: %s" % target, "FileSystemManager")
		return ""
	return target

## 是否为内置谱面条目（索引中 path 为 res://）
func is_builtin_chart(chart_id: String) -> bool:
	var found := lookup_chart(chart_id)
	if found.is_empty():
		return false
	var meta: ChartMetadata = found["metadata"]
	return meta.path.begins_with("res://")

## 把用户 Charts 下的谱面文件夹整体移入存储根 QuarantineCharts/<reason>/，不删除任何文件。
## 目标已存在时追加时间戳与序号避免覆盖。成功返回目标路径；失败返回空串并记录错误。
func quarantine_chart_folder(folder_name: String, reason: String, detail: String = "") -> String:
	if folder_name.is_empty() or is_reserved_chart_dir_name(folder_name):
		GLogger.error("隔离谱面失败: 非法目录名 %s" % folder_name, "FileSystemManager")
		return ""
	if reason != QUARANTINE_REASON_INVALID and reason != QUARANTINE_REASON_DUPLICATE:
		GLogger.error("隔离谱面失败: 未知原因 %s" % reason, "FileSystemManager")
		return ""
	var src := CHARTS_DIR.path_join(folder_name)
	if not DirAccess.dir_exists_absolute(src):
		GLogger.warning("隔离谱面跳过: 目录不存在 %s" % src, "FileSystemManager")
		return ""
	var quarantine_root := PathHelper.get_quarantine_charts_dir()
	var reason_dir := quarantine_root.path_join(reason)
	var mk_err := DirAccess.make_dir_recursive_absolute(reason_dir)
	if mk_err != OK:
		GLogger.error("隔离谱面失败: 无法创建目录 %s (err=%d)" % [reason_dir, mk_err], "FileSystemManager")
		return ""
	if not PathHelper.ensure_nomedia_guard_dir(quarantine_root):
		GLogger.warning("隔离目录无法写入 .nomedia 标记: %s" % quarantine_root, "FileSystemManager")
	var dest := reason_dir.path_join(folder_name)
	if DirAccess.dir_exists_absolute(dest) or FileAccess.file_exists(dest):
		var stamp := Time.get_datetime_string_from_system().replace("-", "").replace(":", "").replace("T", "_")
		var base := "%s_%s" % [folder_name, stamp]
		dest = reason_dir.path_join(base)
		var seq := 2
		while DirAccess.dir_exists_absolute(dest) or FileAccess.file_exists(dest):
			dest = reason_dir.path_join("%s_%d" % [base, seq])
			seq += 1
	var err := DirAccess.rename_absolute(src, dest)
	if err != OK:
		GLogger.error("隔离谱面失败: 无法移动 %s -> %s (err=%d)" % [src, dest, err], "FileSystemManager")
		return ""
	var detail_suffix := ("；" + detail) if not detail.is_empty() else ""
	GLogger.warning("已隔离谱面文件夹: %s -> %s (%s%s)" % [folder_name, dest, reason, detail_suffix], "FileSystemManager")
	return dest

## charts_data[meta] 是否带有人声/音频（用于重复项保留优先级与避免误隔离带人声的用户副本）
func _chart_meta_has_extra_audio(meta: Dictionary) -> bool:
	var entries: Variant = meta.get("audio_entries", [])
	if entries is Array and not (entries as Array).is_empty():
		return true
	return not str(meta.get("audio_path", "")).is_empty()

## 重复项保留优先级：带音频/人声 > 目录修改时间更新 > 目录名升序（保证确定性）
func _duplicate_entry_precedes(a: String, b: String, charts_data: Dictionary) -> bool:
	var ma: Dictionary = charts_data.get(a, {})
	var mb: Dictionary = charts_data.get(b, {})
	var ha := 1 if _chart_meta_has_extra_audio(ma) else 0
	var hb := 1 if _chart_meta_has_extra_audio(mb) else 0
	if ha != hb:
		return ha > hb
	var ta := int(ma.get("_folder_mtime", 0))
	var tb := int(mb.get("_folder_mtime", 0))
	if ta != tb:
		return ta > tb
	return a < b

## 谱面身份别名（小写）：file_hash / hash / midi_id / id / 目录名前缀，任一相同即视为同一谱面
func _chart_identity_aliases(folder_name: String, meta: Dictionary) -> Array:
	var aliases: Array = []
	for key in ["file_hash", "hash", "midi_id", "id"]:
		var v := str(meta.get(key, "")).strip_edges().to_lower()
		if not v.is_empty() and not aliases.has(v):
			aliases.append(v)
	var prefix := folder_name.split("_")[0].strip_edges().to_lower()
	if not prefix.is_empty() and not aliases.has(prefix):
		aliases.append(prefix)
	return aliases

## 隔离无法解析/缺文件的用户谱面，并处理重复谱面：
##   - 无效用户目录整体移入 QuarantineCharts/invalid/；同名内置可回退时保留内置条目
##   - 重复用户目录只保留优先级最高的一条，其余整体移入 QuarantineCharts/duplicate/
##   - 与内置谱面重复的用户目录：无额外音频则隔离用户目录；带额外音频则保留用户目录并隐藏内置重复项
## 直接修改 charts_data：被隔离/隐藏的条目会被 erase，与内置内容相同的同名用户副本会替换为内置元数据。
## 返回 {"removed": [被移除的 folder_name], "replaced": [改为内置元数据的 folder_name]}。
func _quarantine_invalid_and_duplicates(charts_data: Dictionary, invalid_folders: Dictionary) -> Dictionary:
	var removed: Array = []
	var replaced: Array = []

	# 1) 解析失败 / 缺少必备文件的用户目录
	var invalid_names: Array = invalid_folders.keys()
	invalid_names.sort()
	for folder_name in invalid_names:
		var info: Dictionary = invalid_folders[folder_name]
		var detail := str(info.get("reason", "无法解析谱面"))
		var dest := quarantine_chart_folder(str(folder_name), QUARANTINE_REASON_INVALID, detail)
		if dest.is_empty():
			continue
		if charts_data.has(folder_name):
			var meta: Variant = charts_data[folder_name]
			var meta_path := str(meta.get("path", "")) if meta is Dictionary else ""
			if meta_path.begins_with("res://"):
				# 同名内置谱面回退仍在索引中，保留该条目
				continue
			charts_data.erase(folder_name)
			removed.append(folder_name)

	# 1.5) 与内置谱面同名且内容完全是内置副本的用户目录：隔离用户副本并改回直接读取内置资源
	var builtin_folder_set: Dictionary = {}
	var builtin_dir_access := DirAccess.open(DEFAULT_CHARTS_SRC)
	if builtin_dir_access != null:
		builtin_dir_access.list_dir_begin()
		var builtin_name := builtin_dir_access.get_next()
		while builtin_name != "":
			if builtin_dir_access.current_is_dir() and not builtin_name.begins_with("."):
				builtin_folder_set[builtin_name] = true
			builtin_name = builtin_dir_access.get_next()
		builtin_dir_access.list_dir_end()
	else:
		GLogger.warning("打开内置谱面目录失败: %s (err=%d)" % [DEFAULT_CHARTS_SRC, DirAccess.get_open_error()], "FileSystemManager")
	var redundant_candidates: Array = []
	for folder_name in charts_data.keys():
		var meta_v: Variant = charts_data[folder_name]
		if not (meta_v is Dictionary):
			continue
		if str(meta_v.get("path", "")).begins_with("res://"):
			continue
		if builtin_folder_set.has(str(folder_name)):
			redundant_candidates.append(str(folder_name))
	redundant_candidates.sort()
	for folder_name in redundant_candidates:
		var user_meta: Dictionary = charts_data[folder_name]
		var builtin_dir := DEFAULT_CHARTS_SRC.path_join(folder_name)
		var builtin_meta := _load_chart_metadata(builtin_dir, folder_name)
		if not builtin_meta.has("id"):
			continue
		if not _user_chart_is_redundant_builtin_copy(folder_name, user_meta, builtin_meta):
			continue
		var dest := quarantine_chart_folder(folder_name, QUARANTINE_REASON_DUPLICATE,
			"与内置谱面内容相同，改回直接读取内置资源")
		if dest.is_empty():
			continue
		builtin_meta.erase("_warnings")
		charts_data[folder_name] = builtin_meta
		replaced.append(folder_name)

	# 2) 按身份别名构造连通分组（共享任一别名即同一谱面）
	# 别名一次算好缓存，避免 DFS 阶段对每个谱面重复计算；无共享别名时无需分组
	var aliases_by_folder: Dictionary = {}
	var alias_to_folders: Dictionary = {}
	var has_shared_alias := false
	for folder_name in charts_data.keys():
		var meta_v: Variant = charts_data[folder_name]
		if not (meta_v is Dictionary):
			continue
		var aliases := _chart_identity_aliases(str(folder_name), meta_v)
		aliases_by_folder[folder_name] = aliases
		for alias in aliases:
			if alias_to_folders.has(alias):
				has_shared_alias = true
				(alias_to_folders[alias] as Array).append(folder_name)
			else:
				alias_to_folders[alias] = [folder_name]
	if not has_shared_alias:
		return {"removed": removed, "replaced": replaced}
	var visited: Dictionary = {}
	for start in charts_data.keys():
		if visited.has(start):
			continue
		var group: Array = []
		var stack: Array = [start]
		visited[start] = true
		while not stack.is_empty():
			var cur: String = stack.pop_back()
			group.append(cur)
			for alias in aliases_by_folder.get(cur, []):
				for other in alias_to_folders.get(alias, []):
					var other_name := str(other)
					if not visited.has(other_name):
						visited[other_name] = true
						stack.append(other_name)
		if group.size() <= 1:
			continue
		group.sort()
		var builtin_entries: Array = []
		var user_entries: Array = []
		for fn in group:
			var meta: Dictionary = charts_data.get(fn, {})
			if str(meta.get("path", "")).begins_with("res://"):
				builtin_entries.append(fn)
			else:
				user_entries.append(fn)
		if user_entries.is_empty():
			continue
		if not builtin_entries.is_empty():
			# 与内置重复：纯重复的用户目录移入隔离；带额外音频的用户目录保留并隐藏内置重复项
			var kept_builtin := str(builtin_entries[0])
			for fn in user_entries:
				if _chart_meta_has_extra_audio(charts_data[fn]):
					continue
				var dest := quarantine_chart_folder(fn, QUARANTINE_REASON_DUPLICATE,
					"与内置谱面 %s 重复" % kept_builtin)
				if not dest.is_empty():
					charts_data.erase(fn)
					removed.append(fn)
			var remaining_users: Array = []
			for fn in user_entries:
				if charts_data.has(fn):
					remaining_users.append(fn)
			if not remaining_users.is_empty():
				for bfn in builtin_entries:
					if charts_data.has(bfn):
						charts_data.erase(bfn)
						removed.append(bfn)
						GLogger.info("重复的内置谱面条目由用户目录覆盖显示: %s (用户目录 %s)" % [bfn, remaining_users[0]], "FileSystemManager")
			continue
		if user_entries.size() <= 1:
			continue
		user_entries.sort_custom(_duplicate_entry_precedes.bind(charts_data))
		var keeper := str(user_entries[0])
		for fn in user_entries:
			if fn == keeper:
				continue
			var dest := quarantine_chart_folder(str(fn), QUARANTINE_REASON_DUPLICATE,
				"与 %s 重复（保留 %s）" % [keeper, keeper])
			if not dest.is_empty():
				charts_data.erase(fn)
				removed.append(fn)
	return {"removed": removed, "replaced": replaced}

## 查找谱面文件夹里的 MIDI 文件（标准 song.mid 优先，兼容旧命名 {hash}.mid）
func _chart_mid_file_path(dir_path: String, folder_name: String) -> String:
	var standard := dir_path.path_join("song.mid")
	if FileAccess.file_exists(standard):
		return standard
	var chart_id := folder_name.split("_")[0]
	var legacy := dir_path.path_join(chart_id + ".mid")
	if FileAccess.file_exists(legacy):
		return legacy
	return ""

## 用户谱面目录是否包含谱面基础文件（json/mid/封面）之外的额外文件或子目录
func _user_chart_has_extra_files(folder_name: String) -> bool:
	var dir := DirAccess.open(CHARTS_DIR.path_join(folder_name))
	if dir == null:
		return true
	var chart_id := folder_name.split("_")[0].to_lower()
	dir.list_dir_begin()
	var fn := dir.get_next()
	while fn != "":
		if dir.current_is_dir():
			if not fn.begins_with("."):
				dir.list_dir_end()
				return true
		elif not fn.begins_with("."):
			var base := _strip_import_suffix(fn).to_lower() if _is_image_import_file(fn) else fn.to_lower()
			var allowed := base == "info.json" or base == "song.mid" 				or base == chart_id + ".json" or base == chart_id + ".mid"
			if not allowed and (base.contains("cover") or base.contains("thumbnail")) \
					and (base.ends_with(".jpg") or base.ends_with(".jpeg") 					or base.ends_with(".png") or base.ends_with(".webp")):
				allowed = true
			if not allowed:
				dir.list_dir_end()
				return true
		fn = dir.get_next()
	dir.list_dir_end()
	return false

## 读取谱面 info.json 的 status（缓存投影不含 status 字段时回退读盘）
func _read_chart_status(meta: Dictionary, dir_path: String, folder_name: String) -> String:
	var st := str(meta.get("status", ""))
	if not st.is_empty():
		return st
	var json_path := str(meta.get("json_path", ""))
	if json_path.is_empty() or not FileAccess.file_exists(json_path):
		json_path = dir_path.path_join("info.json")
		if not FileAccess.file_exists(json_path):
			var chart_id := folder_name.split("_")[0]
			json_path = dir_path.path_join(chart_id + ".json")
	if not FileAccess.file_exists(json_path):
		return ""
	var f := FileAccess.open(json_path, FileAccess.READ)
	if f == null:
		return ""
	var parser := JSON.new()
	var err := parser.parse(f.get_as_text())
	f.close()
	if err != OK or not (parser.data is Dictionary):
		return ""
	return str((parser.data as Dictionary).get("status", ""))

## 读取并规范化谱面 info.json 为可比较字符串（键排序、完整浮点精度）；读取/解析失败返回空串
func _chart_json_canonical(dir_path: String, folder_name: String, meta: Dictionary = {}) -> String:
	var json_path := str(meta.get("json_path", ""))
	if json_path.is_empty() or not FileAccess.file_exists(json_path):
		json_path = dir_path.path_join("info.json")
		if not FileAccess.file_exists(json_path):
			var chart_id := folder_name.split("_")[0]
			json_path = dir_path.path_join(chart_id + ".json")
	if not FileAccess.file_exists(json_path):
		return ""
	var f := FileAccess.open(json_path, FileAccess.READ)
	if f == null:
		return ""
	var parser := JSON.new()
	var err := parser.parse(f.get_as_text())
	f.close()
	if err != OK or not (parser.data is Dictionary):
		return ""
	return JSON.stringify(parser.data, "", true, true)

## 判断同名用户谱面目录是否只是内置谱面的纯副本：
## 内置/用户状态 INCLUDED、无音频/额外文件、MIDI 字节一致且 info.json 语义一致
func _user_chart_is_redundant_builtin_copy(folder_name: String, user_meta: Dictionary, builtin_meta: Dictionary) -> bool:
	if str(builtin_meta.get("status", "")) != "INCLUDED":
		return false
	var user_dir := CHARTS_DIR.path_join(folder_name)
	var builtin_dir := DEFAULT_CHARTS_SRC.path_join(folder_name)
	if _read_chart_status(user_meta, user_dir, folder_name) != "INCLUDED":
		return false
	if _chart_meta_has_extra_audio(user_meta):
		return false
	if _user_chart_has_extra_files(folder_name):
		return false
	var user_mid := _chart_mid_file_path(user_dir, folder_name)
	var builtin_mid := _chart_mid_file_path(builtin_dir, folder_name)
	if user_mid.is_empty() or builtin_mid.is_empty():
		return false
	var user_bytes := FileAccess.get_file_as_bytes(user_mid)
	var builtin_bytes := FileAccess.get_file_as_bytes(builtin_mid)
	if user_bytes.is_empty() or user_bytes != builtin_bytes:
		return false
	var user_json := _chart_json_canonical(user_dir, folder_name, user_meta)
	var builtin_json := _chart_json_canonical(builtin_dir, folder_name, builtin_meta)
	return not user_json.is_empty() and user_json == builtin_json

## 检查文件是否为图片文件（基于扩展名）
static func _is_image_file(file_path: String) -> bool:
	var ext = file_path.get_extension().to_lower()
	return ext in IMAGE_EXTENSIONS

## 检查文件是否为图片的 .import 文件（Godot 导出后的形式）
## 例如: cover.jpg.import, instant.png.import
static func _is_image_import_file(file_name: String) -> bool:
	if not file_name.ends_with(IMPORT_SUFFIX):
		return false
	# 去掉 .import 后缀后检查原始扩展名
	var original_name = file_name.substr(0, file_name.length() - IMPORT_SUFFIX.length())
	return _is_image_file(original_name)

## 从 .import 文件名获取原始图片文件名
## cover.jpg.import → cover.jpg
static func _strip_import_suffix(file_name: String) -> String:
	if file_name.ends_with(IMPORT_SUFFIX):
		return file_name.substr(0, file_name.length() - IMPORT_SUFFIX.length())
	return file_name

## 通过 Godot 资源加载器复制图片文件（Android/导出兼容）
## Godot 导出时图片被导入系统转换为 .ctex（压缩纹理），原始 JPG/PNG 不在 PCK/APK 中
## 因此需要通过 ResourceLoader 加载纹理资源，再从 Image 对象重新保存为原始格式
func _copy_image_via_resource_loader(src_path: String, dest_path: String) -> bool:
	if not ResourceLoader.exists(src_path):
		GLogger.warning("PCK 中缺少图片资源: %s" % src_path, "FileSystemManager")
		return false
	
	var texture = ResourceLoader.load(src_path, "Texture2D")
	if texture == null or not (texture is Texture2D):
		GLogger.warning("图片加载为 Texture2D 失败: %s" % src_path, "FileSystemManager")
		return false
	
	var image: Image = (texture as Texture2D).get_image()
	if image == null:
		GLogger.warning("从纹理获取 Image 失败: %s" % src_path, "FileSystemManager")
		return false
	
	# SVG 只能经 ResourceLoader 取到栅格结果，落盘统一转为 PNG（user:// 侧不需要保留矢量源）
	if dest_path.get_extension().to_lower() == "svg":
		dest_path = dest_path.get_basename() + ".png"

	# 根据目标文件扩展名选择保存格式
	var ext = dest_path.get_extension().to_lower()
	var error: Error
	
	match ext:
		"jpg", "jpeg":
			error = image.save_jpg(dest_path, 0.95)
		"png":
			error = image.save_png(dest_path)
		"webp":
			error = image.save_webp(dest_path)
		_:
			# 未知格式默认保存为 PNG（无损）
			error = image.save_png(dest_path)
	
	if error != OK:
		GLogger.error("保存图片失败: %s (err=%d)" % [dest_path, error], "FileSystemManager")
		return false
	return true

## 依据谱面 JSON 的 coverHash，从中央封面目录复制封面到谱面文件夹（cover.jpg）
## 封面已移出曲包，统一按 {coverHash}.{ext} 存于 res://Resources/Covers/
## 与 _copy_image_via_resource_loader 一致，导出后经 ResourceLoader 解码回原始格式
func _copy_default_cover(dest_chart_path: String) -> bool:
	# 在目标（user://）谱面文件夹中定位元数据 JSON
	var chart_id := dest_chart_path.get_file().split("_")[0]
	var json_path := ""
	var dir := DirAccess.open(dest_chart_path)
	if dir == null:
		GLogger.warning("打开谱面目录失败，跳过默认封面复制: %s (err=%d)" % [dest_chart_path, DirAccess.get_open_error()], "FileSystemManager")
		return false
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "" and json_path.is_empty():
		if not dir.current_is_dir():
			var lower := file_name.to_lower()
			if lower == "info.json" or lower == (chart_id + ".json").to_lower():
				json_path = dest_chart_path.path_join(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	if json_path.is_empty():
		return false

	var metadata := _load_chart_from_json(json_path, chart_id)
	var cover_hash := str(metadata.get("coverHash", ""))
	if cover_hash.is_empty():
		return false

	# 按扩展名候选从中央目录查找并复制为 cover.jpg
	for ext in COVER_HASH_EXTS:
		var src := "%s%s.%s" % [DEFAULT_COVERS_SRC, cover_hash, ext]
		if ResourceLoader.exists(src):
			return _copy_image_via_resource_loader(src, dest_chart_path.path_join("cover.jpg"))
	GLogger.warning("未找到默认封面: hash=%s (%s)" % [cover_hash, dest_chart_path], "FileSystemManager")
	return false

## 从 PCK 复制单个文件（关键方法）
## 注意：.import 图片文件应在目录遍历层处理，此方法作为防御性回退
func _copy_file_from_pck(source_path: String, dest_path: String) -> bool:
	# 跳过非图片的 .import 文件（无用的元数据）
	if source_path.ends_with(IMPORT_SUFFIX):
		if _is_image_import_file(source_path.get_file()):
			# .import 图片文件：转换为原始资源路径后通过 ResourceLoader 复制
			var original_source = _strip_import_suffix(source_path)
			var original_dest = _strip_import_suffix(dest_path)
			return _copy_image_via_resource_loader(original_source, original_dest)
		# 其他 .import 文件直接跳过
		return false
	
	# Android/导出兼容：res:// 下的图片文件需要通过资源加载器复制
	# 因为 Godot 导出时图片被转换为 .ctex，FileAccess 无法直接读取原始数据
	if source_path.begins_with("res://") and _is_image_file(source_path):
		return _copy_image_via_resource_loader(source_path, dest_path)
	
	# 非图片文件：使用 FileAccess 直接复制
	if not FileAccess.file_exists(source_path):
		GLogger.warning("PCK 中缺少源文件: %s" % source_path, "FileSystemManager")
		return false
	
	var source_file = FileAccess.open(source_path, FileAccess.READ)
	if not source_file:
		GLogger.warning("读取 PCK 文件失败: %s (err=%d)" % [source_path, FileAccess.get_open_error()], "FileSystemManager")
		return false
	
	var dest_file = FileAccess.open(dest_path, FileAccess.WRITE)
	if not dest_file:
		GLogger.error("写入用户目录文件失败: %s (err=%d)" % [dest_path, FileAccess.get_open_error()], "FileSystemManager")
		source_file.close()
		return false
	
	# 复制数据
	var file_size = source_file.get_length()
	if file_size > 0:
		var buffer = source_file.get_buffer(file_size)
		dest_file.store_buffer(buffer)
	
	source_file.close()
	dest_file.close()
	return true

## 皮肤目录是否需要"空壳修复"：是否存在**至少一个**内置皮肤同名、但里面一张贴图都没有的目录。
## 可续跑：只补还没补上的，已补的跳过。
## 只认内置同名目录，玩家自建的空皮肤目录不当作损坏。
func _is_skins_dir_hollow(dir_path: String) -> bool:
	var root := DirAccess.open(dir_path)
	if root == null:
		return false
	var builtin := DirAccess.open(SkinManager.DEFAULT_SKINS_SRC)
	if builtin == null:
		return false
	var builtin_names := {}
	builtin.list_dir_begin()
	var bn := builtin.get_next()
	while bn != "":
		if builtin.current_is_dir() and not bn.begins_with("."):
			builtin_names[bn] = true
		bn = builtin.get_next()
	builtin.list_dir_end()
	if builtin_names.is_empty():
		return false

	root.list_dir_begin()
	var entry_name := root.get_next()
	while entry_name != "":
		if root.current_is_dir() and not entry_name.begins_with(".") and builtin_names.has(entry_name):
			# 是内置皮肤目录：里面一张图都没有 → 需要修复
			if _dir_has_no_image(dir_path.path_join(entry_name)):
				root.list_dir_end()
				return true
		entry_name = root.get_next()
	root.list_dir_end()
	return false

## 目录（含子目录）里是否一张图片都没有
func _dir_has_no_image(dir_path: String) -> bool:
	var d := DirAccess.open(dir_path)
	if d == null:
		return true
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		var full := dir_path.path_join(n)
		if d.current_is_dir():
			if not _dir_has_no_image(full):
				d.list_dir_end()
				return false
		elif _is_image_file(n):
			d.list_dir_end()
			return false
		n = d.get_next()
	d.list_dir_end()
	return true

## 检查目录是否为空
func _is_directory_empty(dir_path: String) -> bool:
	var dir = DirAccess.open(dir_path)
	if dir == null:
		return true
	
	dir.list_dir_begin()
	var file_name = dir.get_next()
	
	while file_name != "":
		if not file_name.begins_with("."):
			dir.list_dir_end()
			return false
		file_name = dir.get_next()
	
	dir.list_dir_end()
	return true

## 异步复制目录内容（仅顶层文件）
func _copy_directory_contents_async(src_dir: String, dest_dir: String, extensions: String, progress_cb: Callable = Callable()) -> void:
	if src_dir.begins_with("res://"):
		if not DirAccess.dir_exists_absolute(src_dir):
			GLogger.warning("PCK 中缺少源目录: %s" % src_dir, "FileSystemManager")
			return
	
	var dir = DirAccess.open(src_dir)
	if dir == null:
		GLogger.warning("打开源目录失败: %s (err=%d)" % [src_dir, DirAccess.get_open_error()], "FileSystemManager")
		return
	
	var ext_list = extensions.split(",")
	dir.list_dir_begin()
	var file_name = dir.get_next()
	var copied_count = 0
	
	while file_name != "":
		if not dir.current_is_dir() and not file_name.begins_with("."):
			if _is_image_import_file(file_name):
				var original_name = _strip_import_suffix(file_name)
				var original_ext = original_name.get_extension().to_lower()
				if ext_list.has(original_ext):
					var src_resource = src_dir.path_join(original_name)
					var dest_path = dest_dir.path_join(original_name)
					if _copy_image_via_resource_loader(src_resource, dest_path):
						copied_count += 1
					if progress_cb.is_valid():
						progress_cb.call(1)
			else:
				var file_ext = file_name.get_extension().to_lower()
				if ext_list.has(file_ext):
					var src_path = src_dir.path_join(file_name)
					var dest_path = dest_dir.path_join(file_name)
					if _copy_file_from_pck(src_path, dest_path):
						copied_count += 1
					if progress_cb.is_valid():
						progress_cb.call(1)
			
			# 每复制一个文件后让步
			await get_tree().process_frame
		
		file_name = dir.get_next()
	
	dir.list_dir_end()
	GLogger.debug("已复制 %d 个文件: %s -> %s" % [copied_count, src_dir, dest_dir], "FileSystemManager")

## 异步递归复制整个目录（在文件循环中让步）
func _copy_directory_recursive_async(src_dir: String, dest_dir: String, progress_cb: Callable = Callable()) -> void:
	if src_dir.begins_with("res://"):
		if not DirAccess.dir_exists_absolute(src_dir):
			GLogger.warning("PCK 中缺少源目录: %s" % src_dir, "FileSystemManager")
			return
	
	var dir = DirAccess.open(src_dir)
	if dir == null:
		GLogger.warning("打开源目录失败: %s (err=%d)" % [src_dir, DirAccess.get_open_error()], "FileSystemManager")
		return
	
	dir.list_dir_begin()
	var file_name = dir.get_next()
	var copied_count = 0
	
	while file_name != "":
		if not file_name.begins_with("."):
			if dir.current_is_dir():
				var src_path = src_dir.path_join(file_name)
				var dest_path = dest_dir.path_join(file_name)
				_ensure_directory_exists(dest_path)
				await _copy_directory_recursive_async(src_path, dest_path, progress_cb)
			elif _is_image_import_file(file_name):
				var original_name = _strip_import_suffix(file_name)
				var src_resource = src_dir.path_join(original_name)
				var dest_path = dest_dir.path_join(original_name)
				if _copy_image_via_resource_loader(src_resource, dest_path):
					copied_count += 1
				if progress_cb.is_valid():
					progress_cb.call(1)
			else:
				var src_path = src_dir.path_join(file_name)
				var dest_path = dest_dir.path_join(file_name)
				if _copy_file_from_pck(src_path, dest_path):
					copied_count += 1
				if progress_cb.is_valid():
					progress_cb.call(1)
			
			# 每处理一个文件后让步
			await get_tree().process_frame
		
		file_name = dir.get_next()
	
	dir.list_dir_end()
	GLogger.debug("递归复制完成: %d 个文件，来源 %s" % [copied_count, src_dir], "FileSystemManager")


## 扫描所有资源（两阶段：快速缓存恢复 + 后台校验）
## 阶段 A（主线程，<1秒）：读缓存 → 构建 charts_index → 启动 skins/sf/bg 并行扫描 → emit resources_ready
## 阶段 B（后台 worker）：校验 charts 缓存有效性 → 发现差异时 emit charts_cache_validated
## 用户在阶段 A 后即可操作，阶段 B 异步刷新 UI
func _scan_all_resources(show_overlay_ui: bool = true) -> void:
	if is_scanning:
		return
	# 若后台缓存校验仍在进行，先等其完成再开始 rescan，避免与校验协程并发 clobber charts_index
	while _is_validating:
		await get_tree().process_frame

	is_scanning = true
	var t_start := Time.get_ticks_usec()
	GLogger.info("开始扫描全部资源（缓存 + 并行）", "FileSystemManager")

	# 清空所有索引（主线程，避免 worker 并发写）
	charts_index.clear()
	_clear_chart_reverse_index()
	audio_files_index.clear()
	ServiceHub.skin.clear_index()
	ServiceHub.particle.clear_index()
	ServiceHub.chara.clear_index()
	soundfonts_index.clear()
	backgrounds_index.clear()

	# === 阶段 A.1：主线程列出所有 charts 目录 + 加载缓存 ===
	var all_chart_folders := _list_chart_folder_names()
	var cached_charts := await _load_charts_cache()

	# 阶段 A.2：从缓存恢复 charts_index（缓存命中的文件夹直接用缓存数据）
	# 新增文件夹（缓存中没有的）暂时跳过，由后台校验 worker 扫描
	var all_charts_data: Dictionary = {}
	for folder_name in all_chart_folders:
		if cached_charts.has(folder_name):
			all_charts_data[folder_name] = cached_charts[folder_name]
	var cache_hit_count := all_charts_data.size()

	# 缓存策略决策：
	# - 缓存命中率 > 0（有缓存数据）：走快速路径，后台校验增量
	# - 缓存命中率为 0（首次启动或缓存失效）：走全量扫描路径，前台等待完成
	# - force_full_rescan（存储根刚迁移）：即使缓存命中也走全量扫描，
	#   因为缓存投影中的 path/json_path/cover_path/audio_path 等绝对路径仍指向旧根
	# 避免首次启动时用户看到空列表等 18 秒
	var use_fast_path := cache_hit_count > 0 and not force_full_rescan
	if use_fast_path:
		GLogger.info("谱面缓存命中 %d/%d，新增 %d 个（后台扫描）" % [
			cache_hit_count, all_chart_folders.size(),
			all_chart_folders.size() - cache_hit_count
		], "FileSystemManager")
	else:
		GLogger.info("谱面缓存为空或未命中，执行全量扫描", "FileSystemManager")

	# 阶段 A.3：构建 charts_index + 反向索引 + audio_files_index（主线程，纯 CPU）
	# 快速路径：用缓存数据构建，让 resources_ready 时 charts_index 已有数据
	# 全量路径：跳过（_scan_charts_full_sync 会从 worker 结果构建）
	if use_fast_path:
		_build_charts_index_from_data(all_charts_data, [])

	# === 阶段 A.4：启动 skins/particles/sf/bg 并行扫描 ===
	# 先在主线程解析出管理器实例再交给 worker：worker 线程禁止触碰场景树，
	# 而 ServiceHub 的 getter 带「未启动则 add_child」副作用，不能留在 lambda 里访问。
	var skin_mgr := ServiceHub.skin
	var particle_mgr := ServiceHub.particle
	var chara_mgr := ServiceHub.chara
	var skins_rw: Dictionary = {}
	var skins_task := WorkerThreadPool.add_task(
		func(): skin_mgr._build_skins_index_worker(skins_rw),
		false, "ScanSkins"
	)
	var particles_rw: Dictionary = {}
	var particles_task := WorkerThreadPool.add_task(
		func(): particle_mgr._build_particles_index_worker(particles_rw),
		false, "ScanParticles"
	)
	var charas_rw: Dictionary = {}
	var charas_task := WorkerThreadPool.add_task(
		func(): chara_mgr._build_charas_index_worker(charas_rw),
		false, "ScanCharas"
	)
	var sf_rw: Dictionary = {}
	var sf_task := WorkerThreadPool.add_task(
		func(): _scan_soundfonts_worker(sf_rw),
		false, "ScanSoundfonts"
	)
	var bg_rw: Dictionary = {}
	var bg_task := WorkerThreadPool.add_task(
		func(): _scan_backgrounds_worker(bg_rw),
		false, "ScanBackgrounds"
	)

	# === 阶段 A.5：charts 扫描 ===
	# 快速路径：启动后台校验 worker（不阻塞 emit resources_ready）
	# 全量路径：调用 _scan_charts_full_sync 同步扫描 + 构建索引 + 保存缓存
	if use_fast_path:
		_start_charts_cache_validation(all_chart_folders, cached_charts)
	else:
		# 首次全量扫描复用统一进度 UI（遮罩 + 提示 + 进度条），扫完隐藏
		var total_folders: int = all_chart_folders.size()
		var ui := {}
		var bar: ProgressBar = null
		if total_folders > 0 and show_overlay_ui:
			ui = show_progress_ui(SCAN_TIP_TEXT, total_folders)
			bar = ui["bar"]
		var scan_progress := func(done: int, total: int) -> void:
			if bar:
				bar.max_value = maxf(total, 1)
				bar.value = minf(done, total)
		# 全量扫描会写 DB，扫描前拍下结构快照供末尾对比
		await _snapshot_structure_pre()
		await _scan_charts_full_sync(scan_progress)
		if total_folders > 0 and show_overlay_ui:
			hide_progress_ui()

	# === 阶段 A.6：等待 skins/sf/bg 完成 ===
	# 快速路径：只等 skins/sf/bg（charts 已从缓存恢复）
	# 全量路径：_scan_charts_full_sync 已完成，只等 skins/sf/bg
	var simple_tasks := [skins_task, particles_task, charas_task, sf_task, bg_task]
	while not _all_simple_tasks_completed(simple_tasks):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(skins_task)
	WorkerThreadPool.wait_for_task_completion(particles_task)
	WorkerThreadPool.wait_for_task_completion(charas_task)
	WorkerThreadPool.wait_for_task_completion(sf_task)
	WorkerThreadPool.wait_for_task_completion(bg_task)

	# 合并 skins/particles/sf/bg 结果
	var skins_data: Dictionary = skins_rw.get("skins", {})
	for skin_key in skins_data:
		ServiceHub.skin.skins_index[skin_key] = SkinMetadata.from_dict(skins_data[skin_key])
	_forward_worker_logs(skins_rw.get("logs", []), "SkinManager")
	ServiceHub.particle.particles_index = particles_rw.get("particles", {})
	_forward_worker_logs(particles_rw.get("logs", []), "ParticleManager")
	ServiceHub.chara.charas_index = charas_rw.get("charas", {})
	_forward_worker_logs(charas_rw.get("logs", []), "CharaManager")
	soundfonts_index = sf_rw.get("soundfonts", {})
	for w in sf_rw.get("warnings", []):
		GLogger.warning(w, "FileSystemManager")
	backgrounds_index = bg_rw.get("backgrounds", {})
	for w in bg_rw.get("warnings", []):
		GLogger.warning(w, "FileSystemManager")

	# === 阶段 A.7：emit resources_ready，用户可立即操作 ===
	# 快速路径：charts_index 已从缓存恢复，后台校验仍在进行，完成后会 emit charts_cache_validated
	# 全量路径：charts_index 已从 worker 结果构建完成
	# 全量路径：扫描完成且 DB upsert + 聚合重算已全部结束，此时对比结构变更；
	# 快速路径：_await_cache_validation 末尾自行对比
	if not use_fast_path:
		await _snapshot_structure_check_and_emit()
	is_scanning = false
	resources_scanned = true
	resources_ready.emit()
	is_initialized = true
	# 存储根迁移后的强制全量扫描已完成，复位标志（下次启动走常规缓存路径）
	if force_full_rescan:
		force_full_rescan = false
		GLogger.info("存储迁移后的全量扫描已完成", "FileSystemManager")

	var t_end := Time.get_ticks_usec()
	if use_fast_path:
		GLogger.info("资源就绪: 耗时 %.0fms (谱面=%d 来自缓存, 皮肤=%d, 粒子=%d, 人物=%d, 音源=%d, 背景=%d)" % [
			(t_end - t_start) / 1000.0,
			charts_index.size(), ServiceHub.skin.skins_index.size(),
			ServiceHub.particle.particles_index.size(), ServiceHub.chara.charas_index.size(),
			soundfonts_index.size(), backgrounds_index.size()
		], "FileSystemManager")
	else:
		GLogger.info("目录结构初始化完成: 耗时 %.0fms (谱面=%d, 皮肤=%d, 粒子=%d, 人物=%d, 音源=%d, 背景=%d)" % [
			(t_end - t_start) / 1000.0,
			charts_index.size(), ServiceHub.skin.skins_index.size(),
			ServiceHub.particle.particles_index.size(), ServiceHub.chara.charas_index.size(),
			soundfonts_index.size(), backgrounds_index.size()
		], "FileSystemManager")

## 转发 worker 收集的日志到主线程输出（context 用日志所属脚本名）
func _forward_worker_logs(log_entries: Array, context: String) -> void:
	for log_entry in log_entries:
		var level := str(log_entry.get("level", "warning" if log_entry.get("is_warning", true) else "info"))
		match level:
			"error":
				GLogger.error(log_entry.msg, context)
			"warning":
				GLogger.warning(log_entry.msg, context)
			"debug":
				GLogger.debug(log_entry.msg, context)
			_:
				GLogger.info(log_entry.msg, context)

## 启动 charts 缓存后台校验（分片并行 + 顶部细条进度）
## 主线程先做 O(N) 纯内存集合运算（removed / new / 待校验集），再按 CHART_SCAN_CHUNK_SIZE 分片
## 交给 worker 校验 mTime；主线程逐帧累计已完成分片数推进 TaskProgress，
## 校验完合并差异后交 _await_cache_validation 扫描增量 → emit charts_cache_validated
## 不阻塞启动流程，用户在 resources_ready 后即可操作
func _start_charts_cache_validation(all_chart_folders: Array, cached_charts: Dictionary) -> void:
	_is_validating = true
	var folder_set: Dictionary = {}
	for f in all_chart_folders:
		folder_set[f] = true

	# 1. 缓存里有、磁盘上没了 → removed；仍在 → 待 worker 校验 mTime
	var removed_folders: Array = []
	var pending_folders: Array = []
	for folder_name in cached_charts.keys():
		if folder_set.has(folder_name):
			pending_folders.append(folder_name)
		else:
			removed_folders.append(folder_name)
	# 2. 磁盘上有、缓存里没有 → new（新增谱面，直接扫）
	var new_folders: Array = []
	for f in all_chart_folders:
		if not cached_charts.has(f):
			new_folders.append(f)

	# 分片分批提交：2000+ 谱面 ≈ 37 个分片，一次性全提交会占满 WorkerThreadPool，
	# 主线程与渲染抢不到核，单帧被拉到数百毫秒（视图切换动画会明显卡一下）。
	# 限制在途分片数，让后台校验始终给主线程留核。
	var chunks: Array = []
	for i in range(0, pending_folders.size(), CHART_SCAN_CHUNK_SIZE):
		chunks.append(pending_folders.slice(i, i + CHART_SCAN_CHUNK_SIZE))

	var total_units: int = pending_folders.size() + new_folders.size()
	_task_progress_begin(total_units)
	# 新增文件夹无需校验，但会紧接着被扫描，先按"已确认"计入进度更贴近真实体感
	var confirmed: int = new_folders.size()
	_task_progress_set(confirmed)

	var validate_tasks: Array = []
	var inflight: Array = []
	var next_chunk: int = 0
	var checked: int = 0
	while next_chunk < chunks.size() or not inflight.is_empty():
		while next_chunk < chunks.size() and inflight.size() < _validate_max_concurrency():
			var chunk: Array = chunks[next_chunk]
			next_chunk += 1
			var rw: Dictionary = {}
			var tid := WorkerThreadPool.add_task(
				func(): _validate_charts_chunk_worker(chunk, cached_charts, rw),
				false, "ValidateChartsChunk"
			)
			var t := {"id": tid, "result": rw, "count": chunk.size()}
			inflight.append(t)
			validate_tasks.append(t)
		var still: Array = []
		for t in inflight:
			if WorkerThreadPool.is_task_completed(t.id):
				WorkerThreadPool.wait_for_task_completion(t.id)  # 已完成，仅 join
				checked += int(t.get("count", 0))
			else:
				still.append(t)
		inflight = still
		_task_progress_set(confirmed + checked)
		await get_tree().process_frame
	_task_progress_end()

	var changed_folders: Array = []
	for t in validate_tasks:
		changed_folders.append_array(t.result.get("changed_folders", []))

	_await_cache_validation({
		"changed_folders": changed_folders,
		"removed_folders": removed_folders,
		"new_folders": new_folders,
	}, cached_charts)

## 启动缓存校验分片的在途并发上限：只占 1/4 的核，余下留给主线程/渲染
## （Android 8 核 → 2；纯粹 stat 组成，少并发只拉长后台耗时，不影响 UI 响应）
func _validate_max_concurrency() -> int:
	return clampi(int(OS.get_processor_count() / 4.0), 1, 3)

## 在 worker 线程中校验一组缓存条目（纯文件 stat，无引擎 API 调用）
## 结果：{changed_folders} —— mTime 变化或 json/mid 缺失、需重扫的文件夹
func _validate_charts_chunk_worker(folder_names: Array, cached_charts: Dictionary, result_wrapper: Dictionary) -> void:
	var changed: Array = []
	for folder_name in folder_names:
		var meta: Dictionary = cached_charts[folder_name]
		var chart_path := str(meta.get("path", ""))
		if chart_path.is_empty():
			chart_path = CHARTS_DIR.path_join(folder_name)
		if chart_path.begins_with("res://"):
			# 内置谱面只读且 PCK 内 mTime 不可靠：仅当用户新建了完整的同名覆盖目录时判为变化
			var user_override := CHARTS_DIR.path_join(folder_name)
			if DirAccess.dir_exists_absolute(user_override) \
					and _dir_has_chart_files(user_override, folder_name):
				changed.append(folder_name)
			continue
		var chart_id: String = folder_name.split("_")[0]
		# 只用 get_modified_time（不存在返回 0），不再先 file_exists 再 stat：
		# 每谱面 stat 从 7 次降到 3 次，Android 上 IO 争用是启动卡顿的主要来源之一
		var json_path := chart_path.path_join("info.json")
		var json_mtime := FileAccess.get_modified_time(json_path)
		if json_mtime == 0:
			json_path = chart_path.path_join(chart_id + ".json")
			json_mtime = FileAccess.get_modified_time(json_path)
		var mid_path := chart_path.path_join("song.mid")
		var mid_mtime := FileAccess.get_modified_time(mid_path)
		if mid_mtime == 0:
			mid_path = chart_path.path_join(chart_id + ".mid")
			mid_mtime = FileAccess.get_modified_time(mid_path)
		if json_mtime == 0 or mid_mtime == 0:
			changed.append(folder_name)
			continue
		# 两级 mTime：文件夹 mTime 变 → 必有增删改名；未变仍可能就地改内容 → 再比 json/mid
		var cached_folder_mtime: int = int(meta.get("_folder_mtime", 0))
		var cur_folder_mtime := FileAccess.get_modified_time(chart_path)
		if cached_folder_mtime != 0 and cur_folder_mtime != cached_folder_mtime:
			changed.append(folder_name)
			continue
		if json_mtime != int(meta.get("_json_mtime", 0)) \
				or mid_mtime != int(meta.get("_mid_mtime", 0)):
			changed.append(folder_name)
	result_wrapper["changed_folders"] = changed

## 后台 await 缓存校验完成，处理差异后 emit 信号
## 通过 _is_validating 标志保护：期间 DelView / rescan 等可通过 await_busy_done() 等待
func _await_cache_validation(rw: Dictionary, cached_charts: Dictionary) -> void:
	_is_validating = true

	var changed_folders: Array = rw.get("changed_folders", [])
	var removed_folders: Array = rw.get("removed_folders", [])
	var new_folders: Array = rw.get("new_folders", [])
	var is_clean: bool = changed_folders.is_empty() and removed_folders.is_empty() and new_folders.is_empty()

	GLogger.info("谱面缓存校验: 变化 %d, 移除 %d, 新增 %d (无变化=%s)" % [
		changed_folders.size(), removed_folders.size(), new_folders.size(), is_clean
	], "FileSystemManager")

	var chart_tasks: Array = []
	var invalid_user_folders: Dictionary = {}
	var broken_folders: Array = []
	if not is_clean:
		# 有变化：扫描新增 + 变化的文件夹，更新 charts_index，emit 信号刷新 UI
		var folders_to_scan: Array = []
		for f in new_folders:
			folders_to_scan.append(f)
		for f in changed_folders:
			folders_to_scan.append(f)

		# 启动 worker 扫描新增 + 变化的文件夹
		chart_tasks = _start_charts_scan_tasks(folders_to_scan)
		while not _all_chart_tasks_completed(chart_tasks):
			await get_tree().process_frame
		for t in chart_tasks:
			WorkerThreadPool.wait_for_task_completion(t.id)

		# 合并结果：移除已删除文件夹 + 更新变化的 + 添加新增的
		# 1. 移除已删除的
		for folder_name in removed_folders:
			cached_charts.erase(folder_name)
		# 2. 更新变化的（先移除旧的，下面会被新的覆盖）
		for folder_name in changed_folders:
			cached_charts.erase(folder_name)
		# 3. 添加新增/重扫的，并收集无法解析的用户目录
		for t in chart_tasks:
			var task_rw: Dictionary = t.result
			var charts_data: Dictionary = task_rw.get("charts", {})
			for folder_name in charts_data.keys():
				cached_charts[folder_name] = charts_data[folder_name]
			var invalid_info: Dictionary = task_rw.get("invalid_user_folders", {})
			for folder_name in invalid_info.keys():
				invalid_user_folders[folder_name] = invalid_info[folder_name]

		# 3.5 重扫后仍未回到缓存的 changed 文件夹 = 谱面已损坏（info.json/song.mid 被删的
		# 半残目录——典型现场：删谱面时人声被播放器占用、目录删一半）。与 removed 同等
		# 清理：只 erase 内存缓存不够（SaveChartsCache 不删行），下次启动又会从 DB 水合出
		# 鬼影，必须同步 RemoveCharts 才能自愈。用户目录可整体移入隔离区保留现场。
		for f in changed_folders:
			if not cached_charts.has(f):
				broken_folders.append(f)
				var user_path := CHARTS_DIR.path_join(f)
				if DirAccess.dir_exists_absolute(user_path):
					invalid_user_folders[f] = {"reason": "缺少 info.json 或 song.mid", "path": user_path}
		if not broken_folders.is_empty():
			GLogger.warning("清理了 %d 个损坏的谱面文件夹（重扫后缺少 json/mid）: %s" % [
				broken_folders.size(), ", ".join(broken_folders)
			], "FileSystemManager")
			# 内置谱面直接读取 res://，用户目录损坏只清理该用户目录的索引，不再自动灌回内置副本

	# 清理在 worker 线程执行：目录探测/移动与别名分组不阻塞主线程；
	# 每次校验都执行，覆盖外部拖入旧版本谱面与重复目录的情况
	var cleanup_v: Variant = await _await_worker_task("QuarantineCharts",
		func(): return _quarantine_invalid_and_duplicates(cached_charts, invalid_user_folders))
	var cleanup_result: Dictionary = {}
	if cleanup_v is Dictionary:
		cleanup_result = cleanup_v
	else:
		GLogger.error("清理无效/重复谱面失败: 后台任务返回类型异常", "FileSystemManager")
	var quarantine_removed: Array = cleanup_result.get("removed", [])
	var quarantine_replaced: Array = cleanup_result.get("replaced", [])

	# 无任何变化且未隔离/替换任何目录 → 不刷新 UI
	if is_clean and quarantine_removed.is_empty() and quarantine_replaced.is_empty():
		_is_validating = false
		EvtBus.charts_cache_validated.emit(false)
		return

	# 真正写 DB 前才拍结构快照（全表读取在 worker 线程）
	await _snapshot_structure_pre()
	# 增量更新 charts_index：只移除/重建本次变化与清理涉及的文件夹，避免全量重建
	_log_chart_scan_diagnostics(chart_tasks)
	var index_dirty: Array = []
	for f in removed_folders + broken_folders + changed_folders + new_folders + quarantine_removed + quarantine_replaced:
		if not index_dirty.has(f):
			index_dirty.append(f)
	for f in index_dirty:
		_remove_chart_index(f)
	for f in index_dirty:
		if cached_charts.has(f):
			_index_chart_metadata(f, cached_charts[f])

	# 保存更新后的缓存（SaveChartsCache 只写带 _is_full 标记的新增/变化条目，轻量投影条目自动跳过不覆盖）
	await _save_charts_cache(cached_charts)
	# 音频/人声速查库：变化 + 删除的谱面先清旧条目，再用重建后的全量条目 upsert 校正
	var audio_dirty: Array = []
	for f in changed_folders:
		audio_dirty.append(f)
	for f in new_folders:
		audio_dirty.append(f)
	for f in removed_folders:
		audio_dirty.append(f)
	for f in broken_folders:
		audio_dirty.append(f)
	for f in quarantine_removed:
		if not audio_dirty.has(f):
			audio_dirty.append(f)
	for f in quarantine_replaced:
		if not audio_dirty.has(f):
			audio_dirty.append(f)
	await _update_audio_files_cache(audio_dirty)
	# 已删除/已损坏/已隔离文件夹同步移除 DB 中的 chart（含 chart_runtime + 聚合重算）
	if ChartDB.IsOpen():
		var db_removed: Array = []
		for f in removed_folders + broken_folders + quarantine_removed:
			if not db_removed.has(f):
				db_removed.append(f)
		if not db_removed.is_empty():
			await _await_worker_task("RemoveCharts", func(): ChartDB.RemoveCharts(db_removed))

	# 人声路径自愈：变化/新增的谱面按新索引重指失效路径、补齐空缺路径
	# 传 changed+new 供第 2 层校正未水合谱面持久化配置里的脏路径（removed 已随 RemoveCharts 清掉）
	_refresh_vocal_paths(changed_folders + new_folders)

	# 结构变更检测：SaveChartsCache + RemoveCharts 均已触发 RebuildAlbumsSongs，
	# 此时与扫描前快照对比，不一致才通知 UI 刷新 AlbumView + SongView（避免无意义卡顿）
	await _snapshot_structure_check_and_emit()

	_is_validating = false
	# emit 信号通知 UI 刷新
	EvtBus.charts_cache_validated.emit(true)
	GLogger.info("谱面缓存校验完成: 谱面=%d（已刷新）" % charts_index.size(), "FileSystemManager")

## 检查所有 simple task（单个 task_id 数组）是否全部完成
func _all_simple_tasks_completed(task_ids: Array) -> bool:
	for tid in task_ids:
		if not WorkerThreadPool.is_task_completed(tid):
			return false
	return true

## 扫描谱面目录（公共 API，并行分片）
## 仅扫描新的谱面文件夹格式（每个文件夹一个谱面）
## 通过 WorkerThreadPool 分片并行扫描，主线程 await 全部完成
## 注意：此方法不走缓存（用于 DelView 删除资源后的强制重扫），启动时走 _scan_all_resources 的缓存路径
func scan_charts() -> void:
	await _snapshot_structure_pre()
	await _scan_charts_full_sync()
	await _snapshot_structure_check_and_emit()

## 全量扫描 charts 并构建索引 + 保存缓存（公共逻辑）
## 内部：list folders → start chunk tasks → await → collect → clear+build index → save cache
## 由 scan_charts() 公共 API 和 _scan_all_resources() 全量路径复用
## progress_cb（可选）：主线程逐帧回调(已扫描数, 总数)，供全量路径显示进度条
## 返回：扫描耗时（毫秒），用于调用方日志
func _scan_charts_full_sync(progress_cb: Callable = Callable()) -> float:
	var t_start := Time.get_ticks_usec()

	var all_chart_folders := _list_chart_folder_names()
	if all_chart_folders.is_empty():
		GLogger.info("没有可扫描的谱面", "FileSystemManager")
		charts_index.clear()
		_clear_chart_reverse_index()
		audio_files_index.clear()
		return 0.0

	var chart_tasks := _start_charts_scan_tasks(all_chart_folders)
	var total_folders: int = all_chart_folders.size()
	# 顶部细条同步推进（DelView 删除后的重扫没有遮罩 UI，全靠它给反馈）
	_task_progress_begin(total_folders)

	# 主线程轮询 await，保持 UI 响应；每帧累计已完成片数用于进度
	while not _all_chart_tasks_completed(chart_tasks):
		var done: int = 0
		for t in chart_tasks:
			if WorkerThreadPool.is_task_completed(t.id):
				done += int(t.get("count", 0))
		_task_progress_set(done)
		if progress_cb.is_valid():
			progress_cb.call(done, total_folders)
		await get_tree().process_frame
	_task_progress_end()
	if progress_cb.is_valid():
		progress_cb.call(total_folders, total_folders)

	# wait_for_task_completion 仅做线程 join（瞬时）
	for t in chart_tasks:
		WorkerThreadPool.wait_for_task_completion(t.id)

	# 从 worker 结果收集所有 charts data（不走缓存，完整扫描）
	var all_charts_data: Dictionary = {}
	var invalid_user_folders: Dictionary = {}
	for t in chart_tasks:
		var rw: Dictionary = t.result
		var charts_data: Dictionary = rw.get("charts", {})
		for folder_name in charts_data.keys():
			all_charts_data[folder_name] = charts_data[folder_name]
		var invalid_info: Dictionary = rw.get("invalid_user_folders", {})
		for folder_name in invalid_info.keys():
			invalid_user_folders[folder_name] = invalid_info[folder_name]

	# 隔离解析失败/缺文件的用户目录与重复谱面（worker 线程执行文件探测与移动）
	var cleanup_v: Variant = await _await_worker_task("QuarantineCharts",
		func(): return _quarantine_invalid_and_duplicates(all_charts_data, invalid_user_folders))
	if not (cleanup_v is Dictionary):
		GLogger.error("清理无效/重复谱面失败: 后台任务返回类型异常", "FileSystemManager")

	# 重建 charts_index（全量扫描结果）
	charts_index.clear()
	_clear_chart_reverse_index()
	audio_files_index.clear()
	_build_charts_index_from_data(all_charts_data, chart_tasks)

	# 保存缓存（DelView 重扫后也更新缓存，保持一致）
	await _save_charts_cache(all_charts_data)
	# 音频/人声速查库全量覆盖（扫描结果即权威，旧的残留条目一并清掉）
	await _save_audio_files_cache()

	# 清理 DB 中已不在磁盘上的谱面（全量重扫不跑缓存校验，需手动 diff，防止删除残留）
	if ChartDB.IsOpen():
		var db_keys_v: Variant = await _await_worker_task("GetAllChartKeys", func(): return ChartDB.GetAllChartKeys())
		if not (db_keys_v is Array):
			GLogger.error("读取谱面主键失败: 后台任务返回类型异常", "FileSystemManager")
		else:
			var db_keys: Array = db_keys_v
			var folder_set: Dictionary = {}
			for fn in all_charts_data.keys():
				folder_set[fn] = true
			var removed_from_db: Array = []
			for k: String in db_keys:
				if not folder_set.has(k):
					removed_from_db.append(k)
			if not removed_from_db.is_empty():
				await _await_worker_task("RemoveCharts", func(): ChartDB.RemoveCharts(removed_from_db))
				await _await_worker_task("RemoveAudioFiles", func(): ChartDB.RemoveAudioFiles(removed_from_db))
				GLogger.info("重扫: 从 DB 清理了 %d 个失效谱面" % removed_from_db.size(), "FileSystemManager")

	# 人声路径自愈：已水合谱面里失效/空缺的 vocal_file_path 按新索引重指
	# 不传 dirty：全量重扫变化面过大，增删已由 RemoveCharts / hydrate 覆盖
	_refresh_vocal_paths()

	# 内置谱面直接从 res:// 读取；用户目录中无法解析的谱面在扫描时已跳过，不再自动回灌内置副本

	var elapsed_ms := (Time.get_ticks_usec() - t_start) / 1000.0
	GLogger.info("扫描谱面完成: %d 个，耗时 %.0fms" % [
		charts_index.size(), elapsed_ms
	], "FileSystemManager")
	return elapsed_ms

## 主线程一次性列出所有 chart 文件夹名（用户 Charts 优先，合并内置 res://Resources/Charts）
func _list_chart_folder_names() -> Array:
	var folder_names: Array = []
	var seen: Dictionary = {}
	for base_dir in [CHARTS_DIR, DEFAULT_CHARTS_SRC]:
		var dir = DirAccess.open(base_dir)
		if dir == null:
			if base_dir == CHARTS_DIR:
				GLogger.warning("打开谱面目录失败: %s (err=%d)" % [base_dir, DirAccess.get_open_error()], "FileSystemManager")
			continue
		dir.list_dir_begin()
		var folder_name = dir.get_next()
		while folder_name != "":
			if dir.current_is_dir() and not is_reserved_chart_dir_name(folder_name) and not seen.has(folder_name):
				seen[folder_name] = true
				folder_names.append(folder_name)
			folder_name = dir.get_next()
		dir.list_dir_end()
	return folder_names

## ========== charts 扫描缓存 ==========
## 缓存存于 LiteDB（ChartDb），替代原 .charts_scan_cache.json
## 缓存策略：对比当前文件夹列表，只扫描新增/变化文件夹，未变的从 DB 恢复（轻量投影，不物化 JSON）

## 加载 charts 扫描缓存（DB 全表读取在 worker 线程执行）
## 返回 {folder_name: metadata_dict}，加载失败返回空 Dictionary
## metadata_dict 是 ChartDb 轻量投影（含路径/mtime/扁平化 id 字段，不含 data 大块）
func _load_charts_cache() -> Dictionary:
	# 从 LiteDB 读取缓存（替代原 .charts_scan_cache.json 文本解析）
	# schema 版本校验已在 ChartDB.OpenDb 中处理（版本不符 → 重建导入）
	if not ChartDB.IsOpen():
		GLogger.warning("加载谱面缓存跳过: ChartDB 未打开", "FileSystemManager")
		return {}
	var t_start := Time.get_ticks_usec()
	var loaded: Variant = await _await_worker_task("LoadChartsCache", func(): return ChartDB.LoadChartsCache())
	if not (loaded is Dictionary):
		GLogger.error("加载谱面缓存失败: 后台任务返回类型异常", "FileSystemManager")
		return {}
	var charts: Dictionary = loaded
	var t_end := Time.get_ticks_usec()
	GLogger.info("已从 DB 加载谱面缓存: %d 条，耗时 %.0fms" % [
		charts.size(), (t_end - t_start) / 1000.0
	], "FileSystemManager")
	return charts

## 保存 charts 扫描缓存（DB 事务在 worker 线程执行）
## charts_data: {folder_name: metadata_dict}
func _save_charts_cache(charts_data: Dictionary) -> void:
	# 写入 LiteDB（替代原 .charts_scan_cache.json 文本序列化）
	if not ChartDB.IsOpen():
		GLogger.warning("保存谱面缓存跳过: ChartDB 未打开", "FileSystemManager")
		return
	await _await_worker_task("SaveChartsCache", func(): ChartDB.SaveChartsCache(charts_data))
	GLogger.info("已向 DB 保存谱面缓存: %d 条" % charts_data.size(), "FileSystemManager")

## 全量覆盖写入音频/人声速查库（全量扫描后调用，DB 写入在 worker 线程执行）
func _save_audio_files_cache() -> void:
	if not ChartDB.IsOpen():
		GLogger.warning("保存音频索引跳过: ChartDB 未打开", "FileSystemManager")
		return
	var entries: Array = _audio_file_entries.duplicate()
	await _await_worker_task("ReplaceAudioFiles", func(): ChartDB.ReplaceAudioFiles(entries))
	GLogger.info("已向 DB 保存音频文件索引: %d 条 (人声=%d)" % [
		_audio_file_entries.size(), vocal_files_index.size()
	], "FileSystemManager")

## 增量校正音频/人声速查库（后台校验合并后调用）
## folders：本次发生变化的谱面文件夹（先删其旧条目）。只提交这些文件夹的条目——
## 传全量的话每下/删一首都要重写整个曲库的音频索引，库越大越慢
func _update_audio_files_cache(folders: Array) -> void:
	if not ChartDB.IsOpen():
		if not folders.is_empty():
			GLogger.warning("更新音频索引跳过: ChartDB 未打开 folders=%d" % folders.size(), "FileSystemManager")
		return
	if folders.is_empty():
		return
	var changed: Dictionary = {}
	for f in folders:
		changed[str(f)] = true
	var entries: Array = []
	for e in _audio_file_entries:
		if changed.has(str(e.get("folder_name", ""))):
			entries.append(e)
	var folder_names: Array = folders.duplicate()
	await _await_worker_task("UpsertAudioFiles", func(): ChartDB.UpsertAudioFiles(folder_names, entries))
	GLogger.info("已更新 DB 音频文件索引: %d 个文件夹, %d 条 (人声=%d)" % [
		folders.size(), entries.size(), vocal_files_index.size()
	], "FileSystemManager")

## 快速变更检测：基于文件夹 mTime 一次性找出 新增/删除/修改 的谱面文件夹
## 只做轻量 stat（每文件夹 1 次），绝不读 JSON —— 供运行时自动检测歌曲变更复用
## cached_charts: {folder_name: metadata_dict}（须含 _folder_mtime，来自 _load_charts_cache）
## 返回 {new_folders, removed_folders, changed_folders, is_clean}
##
## 局限：Linux/Android 上文件夹 mTime 只随"增/删/改名"变化，不感知"文件内容就地修改"
##   —— 需要捕捉就地编辑（如直接改 chart JSON）时，用 _validate_charts_chunk_worker 的
##      文件级 _json_mtime/_mid_mtime 校验兜底。本函数适合运行时轮询的快速第一道闸。
func detect_chart_folder_changes_fast(cached_charts: Dictionary) -> Dictionary:
	var current_folders := _list_chart_folder_names()
	var folder_set: Dictionary = {}
	for f in current_folders:
		folder_set[f] = true

	var new_folders: Array = []
	var removed_folders: Array = []
	var changed_folders: Array = []

	# 缓存中有的：先查是否被删除，再对比文件夹 mTime
	for folder_name in cached_charts.keys():
		if not folder_set.has(folder_name):
			removed_folders.append(folder_name)
			continue
		var meta: Dictionary = cached_charts[folder_name]
		var cached_path := str(meta.get("path", ""))
		if cached_path.begins_with("res://"):
			# 内置谱面只读：用户新建完整同名覆盖目录时视为变化，其余情况不变
			var user_override := CHARTS_DIR.path_join(folder_name)
			if DirAccess.dir_exists_absolute(user_override) \
					and _dir_has_chart_files(user_override, folder_name):
				changed_folders.append(folder_name)
			continue
		if cached_path.is_empty():
			cached_path = CHARTS_DIR.path_join(folder_name)
		var cached_folder_mtime: int = int(meta.get("_folder_mtime", 0))
		if cached_folder_mtime == 0:
			# 缓存无 mTime（旧数据），保守视为变化，交调用方重扫
			changed_folders.append(folder_name)
			continue
		var cur_folder_mtime := FileAccess.get_modified_time(cached_path)
		if cur_folder_mtime != cached_folder_mtime:
			changed_folders.append(folder_name)

	# 磁盘上存在但缓存中没有 = 新增
	for f in current_folders:
		if not cached_charts.has(f):
			new_folders.append(f)

	return {
		"new_folders": new_folders,
		"removed_folders": removed_folders,
		"changed_folders": changed_folders,
		"is_clean": new_folders.is_empty() and removed_folders.is_empty() and changed_folders.is_empty(),
	}

## 启动 charts 分片扫描的多个 worker task
## 返回 [{id: task_id, result: result_wrapper}, ...]
## 主线程在启动后 await 全部完成，再调用 _build_charts_index_from_data 合并
func _start_charts_scan_tasks(all_chart_folders: Array) -> Array:
	var chart_tasks: Array = []
	if all_chart_folders.is_empty():
		return chart_tasks
	for i in range(0, all_chart_folders.size(), CHART_SCAN_CHUNK_SIZE):
		var chunk: Array = all_chart_folders.slice(i, i + CHART_SCAN_CHUNK_SIZE)
		var rw: Dictionary = {}
		var tid := WorkerThreadPool.add_task(
			func(): _scan_charts_chunk_worker(chunk, rw),
			false, "ScanChartsChunk"
		)
		chart_tasks.append({"id": tid, "result": rw, "count": chunk.size()})
	return chart_tasks

## 检查所有 charts task 是否全部完成
func _all_chart_tasks_completed(chart_tasks: Array) -> bool:
	for t in chart_tasks:
		if not WorkerThreadPool.is_task_completed(t.id):
			return false
	return true

## 在 worker 线程中扫描一组 chart 文件夹
## 全部为纯文件 I/O + Dictionary 操作，无引擎 API 调用（不调 GLogger / 不写全局字段）
## 结果通过 result_wrapper 回传，由主线程 _build_charts_index_from_data 合并
## 反向索引 / audio_entries 由主线程统一从 metadata dict 提取，worker 不再单独构建
func _scan_charts_chunk_worker(folder_names: Array, result_wrapper: Dictionary) -> void:
	var local_charts: Dictionary = {}          # folder_name → metadata Dictionary
	var local_warnings: Array = []
	var local_invalid: Dictionary = {}         # 无法解析/缺文件的用户目录 → {reason, path}
	var t_start := Time.get_ticks_usec()

	for folder_name in folder_names:
		var invalid_info: Dictionary = {}
		var metadata = _scan_chart_folder_metadata(folder_name, invalid_info)
		if invalid_info.has(folder_name):
			local_invalid[folder_name] = invalid_info[folder_name]

		# _load_chart_metadata 出错时返回 {"_warnings": [...]}，没有 "id" 字段
		# 只收集有效 metadata（有 id 字段）
		if not metadata.has("id"):
			var ws = metadata.get("_warnings", [])
			for w in ws:
				local_warnings.append(w)
			continue

		local_charts[folder_name] = metadata

		# 收集 warnings（有效 metadata 也可能有 warnings，如 .mid 缺失但 metadata 仍返回）
		# 收集后立即 erase：避免 _warnings 字段被写入缓存文件膨胀体积
		var ws2 = metadata.get("_warnings", [])
		for w in ws2:
			local_warnings.append(w)
		if not ws2.is_empty():
			metadata.erase("_warnings")

	# 性能诊断：单分片耗时 + 平均每文件夹耗时（写入 result_wrapper，主线程统一打印）
	var elapsed_ms := (Time.get_ticks_usec() - t_start) / 1000.0
	result_wrapper["chunk_elapsed_ms"] = elapsed_ms
	result_wrapper["chunk_folder_count"] = folder_names.size()

	result_wrapper["charts"] = local_charts
	result_wrapper["warnings"] = local_warnings
	result_wrapper["invalid_user_folders"] = local_invalid

## 输出分片扫描的性能诊断与 worker 收集的 warnings（主线程调用 GLogger）
func _log_chart_scan_diagnostics(chart_tasks: Array) -> void:
	var total_chunk_ms := 0.0
	var max_chunk_ms := 0.0
	var total_new_folders := 0
	for t in chart_tasks:
		var rw: Dictionary = t.result
		var chunk_ms: float = rw.get("chunk_elapsed_ms", 0.0)
		var folder_count: int = rw.get("chunk_folder_count", 0)
		total_chunk_ms += chunk_ms
		if chunk_ms > max_chunk_ms:
			max_chunk_ms = chunk_ms
		total_new_folders += folder_count
	if total_new_folders > 0:
		GLogger.info("谱面扫描: 新增 %d 个文件夹，%d 个分片，总耗时 %.0fms 最大 %.0fms 平均/文件夹 %.2fms" % [
			total_new_folders, chart_tasks.size(), total_chunk_ms, max_chunk_ms,
			total_chunk_ms / total_new_folders
		], "FileSystemManager")
	for t in chart_tasks:
		var rw: Dictionary = t.result
		for w in rw.get("warnings", []):
			GLogger.warning(w, "FileSystemManager")

## 从 charts metadata dict 构建 charts_index + 反向索引 + audio_files_index
## 主线程调用：统一处理缓存恢复和 worker 新扫描的结果
## all_charts_data: {folder_name: metadata_dict}（缓存恢复 + worker 新扫描合并后的完整集合）
## chart_tasks: worker 结果（用于打印性能诊断 + warnings）
func _build_charts_index_from_data(all_charts_data: Dictionary, chart_tasks: Array) -> void:
	# charts_index 重建 ⇒ 音频/人声派生索引一并重建（三者同源，避免残留旧谱面的条目）
	audio_files_index.clear()
	vocal_files_index.clear()
	_audio_file_entries.clear()

	_log_chart_scan_diagnostics(chart_tasks)

	# 构建 charts_index + 反向索引 + audio_files_index
	# 统一从 metadata dict 收集 audio_entries（缓存和 worker 结果处理方式一致）
	for folder_name in all_charts_data.keys():
		_index_chart_metadata(folder_name, all_charts_data[folder_name])

## 把单个谱面的扫描 metadata 合并进 charts_index / 反向索引 / 音频索引
## 调用方负责在合并前清理该文件夹的旧条目（全量重建时由调用方清空三个索引）
func _index_chart_metadata(folder_name: String, meta_dict: Dictionary) -> void:
	# 跳过无效 metadata（_load_chart_metadata 出错时返回 {"_warnings": [...]}）
	if not meta_dict.has("id"):
		return

	# v3：统一补全扁平化字段（缓存恢复投影已带；扫描结果需从 data 提取一次，避免物化整块 JSON）
	if not meta_dict.has("midi_id") and meta_dict.has("data"):
		var jd: Variant = meta_dict.get("data", {})
		if jd is Dictionary:
			meta_dict["midi_id"] = jd.get("_id", "")
			meta_dict["file_hash"] = jd.get("file_hash", "")
			meta_dict["hash"] = jd.get("hash", "")
	# 封面可能只保留在在线缓存文件夹（封面保存位置=仅在线缓存）：扫描不到歌曲目录封面时回退到缓存副本
	var existing_cover_path := str(meta_dict.get("cover_path", ""))
	if existing_cover_path.is_empty() or not _cover_path_exists(existing_cover_path):
		var cached_cover := _find_online_cover_cache_for_meta(meta_dict)
		if not cached_cover.is_empty():
			var chart_dir := str(meta_dict.get("path", ""))
			if get_cover_save_location() == COVER_SAVE_LOCATION_BOTH and not chart_dir.is_empty() and not chart_dir.begins_with("res://"):
				var chart_cover := chart_dir.path_join("cover.jpg")
				if _write_cover_file(cached_cover, chart_cover):
					_remove_chart_cover_files(chart_dir, chart_cover)
					meta_dict["cover_path"] = chart_cover
				else:
					meta_dict["cover_path"] = cached_cover
			else:
				meta_dict["cover_path"] = cached_cover
	charts_index[folder_name] = ChartMetadata.from_dict(meta_dict)

	# 构建反向索引（扁平化字段，不再读 data 大块）
	var chart_meta: ChartMetadata = charts_index[folder_name]
	var meta_id: String = chart_meta.id
	if not meta_id.is_empty():
		_chart_id_to_folder[meta_id] = folder_name
	var fh: String = chart_meta.file_hash
	if not fh.is_empty():
		_hash_to_folder[fh] = folder_name
	var ah: String = chart_meta.hash
	if not ah.is_empty() and ah != fh:
		_hash_to_folder[ah] = folder_name

	# 收集 audio 条目（统一从 metadata dict 提取，不再依赖 worker 的单独 audio 数组）
	# 同步产出人声速查索引（标准 vocal.<ext> 优先，回退该谱面首个音频）与 DB 落库条目
	var entries = meta_dict.get("audio_entries", [])
	var fallback_vocal := ""
	for e in entries:
		var audio_entry: Dictionary = e.duplicate()
		audio_entry["folder_name"] = folder_name
		audio_files_index.append(audio_entry)
		var e_path := str(e.get("path", ""))
		var e_name := str(e.get("file_name", ""))
		var is_vocal := e_name.to_lower().begins_with("vocal.")
		_audio_file_entries.append({
			"path": e_path,
			"folder_name": folder_name,
			"chart_id": str(e.get("chart_id", "")),
			"file_name": e_name,
			"format": str(e.get("format", "")),
			"song_name": str(e.get("song_name", "")),
			"size": 0,
			"mtime": 0,
			"is_vocal": is_vocal,
		})
		if is_vocal:
			if not vocal_files_index.has(folder_name):
				vocal_files_index[folder_name] = e_path
		elif fallback_vocal.is_empty():
			fallback_vocal = e_path
	if not vocal_files_index.has(folder_name) and not fallback_vocal.is_empty():
		vocal_files_index[folder_name] = fallback_vocal

## 从内存索引移除单个谱面（增量重扫前调用）
func _remove_chart_index(folder_name: String) -> void:
	if charts_index.has(folder_name):
		var meta: ChartMetadata = charts_index[folder_name]
		charts_index.erase(folder_name)
		if not meta.id.is_empty() and str(_chart_id_to_folder.get(meta.id, "")) == folder_name:
			_chart_id_to_folder.erase(meta.id)
			_repoint_chart_id_after_remove(meta.id, folder_name)
		for hk in [meta.file_hash, meta.hash]:
			var hash_key := str(hk)
			if hash_key.is_empty():
				continue
			if str(_hash_to_folder.get(hash_key, "")) == folder_name:
				_hash_to_folder.erase(hash_key)
				_repoint_hash_after_remove(hash_key, folder_name)
		# 封面路径记忆按 id 全局存，删一条就要整体作废（增量删除很少发生，代价可忽略）
		invalidate_cover_path_memo()
	vocal_files_index.erase(folder_name)

	for i in range(audio_files_index.size() - 1, -1, -1):
		if str(audio_files_index[i].get("folder_name", "")) == folder_name:
			audio_files_index.remove_at(i)
	for i in range(_audio_file_entries.size() - 1, -1, -1):
		if str(_audio_file_entries[i].get("folder_name", "")) == folder_name:
			_audio_file_entries.remove_at(i)

## 只重扫指定谱面文件夹，并增量更新内存索引 + DB 缓存 + 音频速查
## 单文件 MIDI / 人声导入用：避免触发 _scan_all_resources 的全资源重建
func refresh_chart_folders(folders: Array) -> void:
	var names: Array[String] = []
	for f in folders:
		var folder_name := str(f)
		if folder_name.is_empty():
			continue
		if DirAccess.dir_exists_absolute(CHARTS_DIR.path_join(folder_name)) \
				or DirAccess.dir_exists_absolute(DEFAULT_CHARTS_SRC.path_join(folder_name)):
			names.append(folder_name)
	if names.is_empty():
		return

	# 增量重扫的典型场景就是「同一 hash 换了目录」（删除后重下、重新导入、换存储根）。
	# 此时新目录还不在 charts_index 里，_remove_chart_index 会因 has() 为假直接跳过、
	# 封面路径记忆清不掉，于是整个会话内封面解析一直返回**旧目录**的路径。
	# 所以在扫描前无条件作废一次，别把它交给 _remove_chart_index 的命中判断。
	invalidate_cover_path_memo()

	await await_busy_done()
	var scan_tasks := _start_charts_scan_tasks(names)
	while not _all_chart_tasks_completed(scan_tasks):
		await get_tree().process_frame
	for t in scan_tasks:
		WorkerThreadPool.wait_for_task_completion(t.id)

	var data: Dictionary = {}
	var invalid_user_folders: Dictionary = {}
	for t in scan_tasks:
		var rw: Dictionary = t.result
		var charts_data: Dictionary = rw.get("charts", {})
		for folder_name in charts_data.keys():
			data[folder_name] = charts_data[folder_name]
		var invalid_info: Dictionary = rw.get("invalid_user_folders", {})
		for folder_name in invalid_info.keys():
			invalid_user_folders[folder_name] = invalid_info[folder_name]
	_log_chart_scan_diagnostics(scan_tasks)

	# 与现有谱面同别名冲突的目录也纳入清理集合：需读取其元数据，
	# 按「带音频 > 修改时间 > 目录名」规则决定保留哪一份（覆盖导入旧版本重复目录）
	var conflict_names: Array[String] = []
	for folder_name in data.keys():
		for alias in _chart_identity_aliases(str(folder_name), data[folder_name]):
			var existing: Dictionary = lookup_chart(alias)
			if existing.is_empty():
				continue
			var existing_folder := str(existing.get("folder_name", ""))
			if existing_folder.is_empty() or data.has(existing_folder) or conflict_names.has(existing_folder):
				continue
			conflict_names.append(existing_folder)
	if not conflict_names.is_empty():
		var conflict_tasks := _start_charts_scan_tasks(conflict_names)
		while not _all_chart_tasks_completed(conflict_tasks):
			await get_tree().process_frame
		for t in conflict_tasks:
			WorkerThreadPool.wait_for_task_completion(t.id)
		for t in conflict_tasks:
			var rw: Dictionary = t.result
			var charts_data: Dictionary = rw.get("charts", {})
			for folder_name in charts_data.keys():
				data[folder_name] = charts_data[folder_name]
			var invalid_info: Dictionary = rw.get("invalid_user_folders", {})
			for folder_name in invalid_info.keys():
				invalid_user_folders[folder_name] = invalid_info[folder_name]
		_log_chart_scan_diagnostics(conflict_tasks)

	# 清理无效目录、冗余内置副本与重复谱面（worker 线程执行文件探测/移动）
	var cleanup_v: Variant = await _await_worker_task("QuarantineCharts",
		func(): return _quarantine_invalid_and_duplicates(data, invalid_user_folders))
	var cleanup_result: Dictionary = {}
	if cleanup_v is Dictionary:
		cleanup_result = cleanup_v
	else:
		GLogger.error("增量刷新清理失败: 后台任务返回类型异常", "FileSystemManager")
	var cleanup_removed: Array = cleanup_result.get("removed", [])
	var cleanup_replaced: Array = cleanup_result.get("replaced", [])

	# 涉及的文件夹统一增量刷新索引（导入集 + 冲突集 + 无效/移除/替换集）
	var touched: Array = []
	for f in names + conflict_names + invalid_user_folders.keys() + cleanup_removed + cleanup_replaced:
		if not touched.has(f):
			touched.append(f)
	var removed_folders: Array = []
	var kept_folders: Array = []
	for f in touched:
		if data.has(f):
			kept_folders.append(f)
		else:
			removed_folders.append(f)
	for f in touched:
		_remove_chart_index(str(f))
	for f in removed_folders:
		GLogger.warning("增量刷新谱面: 目录无效或已被隔离，已移除 %s" % str(f), "FileSystemManager")
	for f in kept_folders:
		_index_chart_metadata(str(f), data[f])

	# DB 同步（worker 线程）：先移除清理掉的记录，再保存仍有效的新/变更条目与音频索引
	if ChartDB.IsOpen():
		if not removed_folders.is_empty():
			var db_remove_names: Array = removed_folders.duplicate()
			await _await_worker_task("RemoveCharts", func(): ChartDB.RemoveCharts(db_remove_names))
			await _await_worker_task("RemoveAudioFiles", func(): ChartDB.RemoveAudioFiles(db_remove_names))
	elif not removed_folders.is_empty():
		GLogger.warning("增量刷新谱面跳过 DB 清理: ChartDB 未打开 folders=%d" % removed_folders.size(), "FileSystemManager")
	if not data.is_empty():
		await _save_charts_cache(data)
		await _update_audio_files_cache(touched)
		_refresh_vocal_paths(kept_folders)
	GLogger.info("增量刷新谱面完成: 有效=%d，移除/隔离=%d" % [kept_folders.size(), removed_folders.size()], "FileSystemManager")

## 把服务端谱面统计合并进本地 info.json 字典（就地更新），返回是否有字段变化。
## 服务端字段：downloadCount / playCount / likeCount / dislikeCount / avgAccuracy；
## 本地 info.json 与 MidiData 沿用旧键名：downloadCount / trialCount / upCount / downCount / avgAccuracy。
## 服务端缺字段（或为 null）时保留本地原值；旧键名（trialCount 等）仅在服务端键缺失时兜底。
static func apply_chart_stats_to_local_json(json: Dictionary, stats: Dictionary) -> bool:
	var changed := false
	var new_download := maxi(0, int(_stat_or(stats, "downloadCount", json.get("downloadCount", 0))))
	if int(json.get("downloadCount", 0)) != new_download:
		json["downloadCount"] = new_download
		changed = true
	var new_play := maxi(0, int(_stat_or(stats, "playCount",
		_stat_or(stats, "trialCount", json.get("trialCount", 0)))))
	if int(json.get("trialCount", 0)) != new_play:
		json["trialCount"] = new_play
		changed = true
	var new_like := maxi(0, int(_stat_or(stats, "likeCount",
		_stat_or(stats, "upCount", json.get("upCount", 0)))))
	if int(json.get("upCount", 0)) != new_like:
		json["upCount"] = new_like
		changed = true
	var new_dislike := maxi(0, int(_stat_or(stats, "dislikeCount",
		_stat_or(stats, "downCount", json.get("downCount", 0)))))
	if int(json.get("downCount", 0)) != new_dislike:
		json["downCount"] = new_dislike
		changed = true
	var new_avg := clampf(float(_stat_or(stats, "avgAccuracy", json.get("avgAccuracy", 0.0))), 0.0, 1.0)
	if not is_equal_approx(float(json.get("avgAccuracy", 0.0)), new_avg):
		json["avgAccuracy"] = new_avg
		changed = true
	return changed

static func _stat_or(stats: Dictionary, key: String, fallback: Variant) -> Variant:
	if stats.has(key) and stats[key] != null:
		return stats[key]
	return fallback

## 把服务端谱面元数据合并进本地 info.json（就地更新），返回是否有字段变化。
## 只更新服务端响应实际携带且非 null 的字段；缺键保留本地原值，避免旧服务端清空本地信息。
static func apply_chart_meta_to_local_json(json: Dictionary, data: Dictionary) -> bool:
	var changed := false
	# 本地 info.json 键 <- 服务端 ChartResponse 键
	var str_fields: Dictionary = {
		"name": "title",
		"desc": "description",
		"artistName": "midiAuthor",
		"artistUrl": "midiAuthorUrl",
		"uploaderName": "uploaderName",
		"uploaderId": "uploaderId",
		"uploaderAvatarUrl": "uploaderAvatarUrl",
		"coverHash": "coverHash",
		"coverUrl": "coverUrl",
		"uploadedDate": "uploadedAt",
		"approvedDate": "approvedAt",
		"status": "status",
	}
	for local_key in str_fields:
		var remote_key: String = str_fields[local_key]
		if not data.has(remote_key) or data[remote_key] == null:
			continue
		var new_value := str(data[remote_key])
		# 空字符串不覆盖本地已有值（旧谱面/缺字段可能返回空串）
		if new_value.is_empty() and not str(json.get(local_key, "")).is_empty():
			continue
		if str(json.get(local_key, "")) != new_value:
			json[local_key] = new_value
			changed = true
	# song / album 子文档：只更新服务端提供的键，保留本地已有字段（track/abbr/date 等）
	var song_map: Array = [["songId", "_id"], ["songName", "name"], ["authorName", "author"]]
	if _merge_meta_subdoc(json, "song", song_map, data, "song"):
		changed = true
	var album_map: Array = [["albumId", "_id"], ["albumName", "name"]]
	if _merge_meta_subdoc(json, "album", album_map, data, "album"):
		changed = true
	# 音轨预设字段 trackPresets：数组含嵌套 pairs，按规范化结果比较后整体替换
	if data.has("trackPresets") and data["trackPresets"] != null and data["trackPresets"] is Array:
		var new_presets := TrackPresets.normalize_presets(data["trackPresets"])
		var old_presets := TrackPresets.normalize_presets(json.get("trackPresets", []))
		if JSON.stringify(old_presets, "", false) != JSON.stringify(new_presets, "", false):
			json["trackPresets"] = new_presets
			changed = true
	return changed

static func _merge_meta_subdoc(json: Dictionary, local_key: String, field_map: Array,
		data: Dictionary, id_prefix: String) -> bool:
	var any_present := false
	for mapping in field_map:
		var remote_key: String = mapping[0]
		if data.has(remote_key) and data[remote_key] != null:
			any_present = true
			break
	if not any_present:
		return false
	var sub_variant: Variant = json.get(local_key, null)
	var had_sub := sub_variant is Dictionary
	var sub: Dictionary = sub_variant if had_sub else {}
	var old_name := str(sub.get("name", ""))
	var old_id := str(sub.get("_id", ""))
	var changed := false
	for mapping in field_map:
		var remote_key: String = mapping[0]
		var local_field: String = mapping[1]
		if local_field == "_id":
			continue
		if not data.has(remote_key) or data[remote_key] == null:
			continue
		var new_value := str(data[remote_key])
		if new_value.is_empty() and not str(sub.get(local_field, "")).is_empty():
			continue
		if str(sub.get(local_field, "")) != new_value:
			sub[local_field] = new_value
			changed = true
	# 服务端旧谱面可能不提供 albumId/songId：按名称生成与 ChartNormalizer 一致的稳定标识，
	# 保留本地已有的真实非合成 ID；仅空/__unknown/旧合成 ID 才按当前名称重算
	var remote_id_key: String = field_map[0][0]
	var remote_id_val: Variant = data.get(remote_id_key, null)
	var remote_id := str(remote_id_val) if remote_id_val != null else ""
	var target_id := old_id
	if not remote_id.is_empty():
		target_id = remote_id
	else:
		var old_synth := ""
		if not old_name.is_empty():
			old_synth = "%s_%s" % [id_prefix, old_name.sha256_text().substr(0, 16)]
		var local_is_unknown := old_id.is_empty() or old_id.begins_with("__unknown")
		var local_is_synth := not old_synth.is_empty() and old_id == old_synth
		if local_is_unknown or local_is_synth:
			var display_name := str(sub.get("name", ""))
			if not display_name.is_empty():
				target_id = "%s_%s" % [id_prefix, display_name.sha256_text().substr(0, 16)]
	if not target_id.is_empty() and old_id != target_id:
		sub["_id"] = target_id
		changed = true
	if changed:
		json[local_key] = sub
	return changed

static func _build_chart_db_update_fields(flat: Dictionary, data: Dictionary) -> Dictionary:
	var fields: Dictionary = {}
	var meta_map: Dictionary = {
		"title": "name",
		"description": "description",
		"status": "status",
		"midiAuthor": "artist_name",
		"midiAuthorUrl": "artist_url",
		"uploaderName": "uploader_name",
		"uploaderId": "uploader_id",
		"uploaderAvatarUrl": "uploader_avatar_url",
		"coverHash": "coverHash",
		"coverUrl": "coverUrl",
		"uploadedAt": "uploaded_date",
		"approvedAt": "approved_date",
		"trackPresets": "track_presets",
	}
	for remote_key in meta_map:
		if data.has(remote_key) and data[remote_key] != null:
			var flat_key: String = meta_map[remote_key]
			fields[flat_key] = flat.get(flat_key, "")
	var flat_song: Variant = flat.get("song", null)
	if flat_song is Dictionary and not (flat_song as Dictionary).is_empty() \
			and (_stat_or(data, "songId", null) != null or _stat_or(data, "songName", null) != null \
			or _stat_or(data, "authorName", null) != null):
		fields["song"] = flat_song
		fields["author_name"] = flat.get("author_name", "")
	var flat_album: Variant = flat.get("album", null)
	if flat_album is Dictionary and not (flat_album as Dictionary).is_empty() \
			and (_stat_or(data, "albumId", null) != null or _stat_or(data, "albumName", null) != null):
		fields["album"] = flat_album
	var has_stats := false
	for stats_key in ["downloadCount", "playCount", "likeCount", "dislikeCount", "avgAccuracy",
			"trialCount", "upCount", "downCount"]:
		if data.has(stats_key) and data[stats_key] != null:
			has_stats = true
			break
	if has_stats:
		for flat_key in ["download_count", "trial_count", "up_count", "down_count", "avg_accuracy"]:
			fields[flat_key] = flat.get(flat_key, 0)
	return fields

static func _apply_meta_to_hydrated_midi(midi: MidiData, json: Dictionary, flat: Dictionary,
		folder_name: String) -> void:
	midi.name = str(json.get("name", ""))
	midi.description = str(json.get("desc", ""))
	midi.status = str(json.get("status", "PENDING"))
	midi.artist_name = str(json.get("artistName", ""))
	midi.uploader_name = str(json.get("uploaderName", ""))
	midi.uploaded_date = str(json.get("uploadedDate", ""))
	var song_variant: Variant = json.get("song", null)
	var song: Dictionary = song_variant if song_variant is Dictionary else {}
	midi.song_id = str(song.get("_id", ""))
	midi.song_name = str(song.get("name", ""))
	midi.author_name = str(flat.get("author_name", song.get("author", "")))
	var album_variant: Variant = json.get("album", null)
	var album: Dictionary = album_variant if album_variant is Dictionary else {}
	midi.album_id = str(album.get("_id", ""))
	midi.album_name = str(album.get("name", ""))
	midi.download_count = int(flat.get("download_count", midi.download_count))
	midi.trial_count = int(flat.get("trial_count", midi.trial_count))
	midi.up_count = int(flat.get("up_count", midi.up_count))
	midi.down_count = int(flat.get("down_count", midi.down_count))
	midi.avg_accuracy = float(flat.get("avg_accuracy", midi.avg_accuracy))
	midi.track_presets = TrackPresets.normalize_presets(json.get("trackPresets", []))
	if ChartDB.IsOpen():
		var fresh: Dictionary = ChartDB.GetChartJson(folder_name)
		midi.search_song_name = str(fresh.get("_search_song_name", ""))
		midi.search_author_name = str(fresh.get("_search_author_name", ""))
		midi.search_album_name = str(fresh.get("_search_album_name", ""))
		midi.search_artist_name = str(fresh.get("_search_artist_name", ""))
		midi.search_name = str(fresh.get("_search_name", ""))
		midi.search_uploader_name = str(fresh.get("_search_uploader_name", ""))

## 把服务端谱面元数据与统计写回本地：info.json + ChartDB + 已水合的 MidiData。
## 返回 {changed, metadata_changed, stats_changed, chart_key}；字段无变化时不写盘、不刷 DB。
## 封面路径是否真实可用（res:// 需考虑导出后只剩导入资源的情况）
func _cover_path_exists(path: String) -> bool:
	if path.is_empty():
		return false
	if path.begins_with("res://"):
		return ResourceLoader.exists(path) or FileAccess.file_exists(path)
	return FileAccess.file_exists(path)

## 在中央封面目录按 coverHash 查找已导入封面资源
func _find_central_cover(cover_hash: String) -> String:
	if cover_hash.is_empty():
		return ""
	for ext in COVER_HASH_EXTS:
		var path := "%s%s.%s" % [DEFAULT_COVERS_SRC, cover_hash, ext]
		if ResourceLoader.exists(path) or FileAccess.file_exists(path):
			return path
	return ""

## 读取内置谱面原始 info.json 里的旧 coverHash（谱面被刷新复制到用户目录后旧值仍可从内置资源找回）
func _read_builtin_cover_hash(folder_name: String) -> String:
	var json_path := DEFAULT_CHARTS_SRC.path_join(folder_name).path_join("info.json")
	if not FileAccess.file_exists(json_path):
		return ""
	var f := FileAccess.open(json_path, FileAccess.READ)
	if f == null:
		return ""
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if not parsed is Dictionary:
		return ""
	return str((parsed as Dictionary).get("coverHash", ""))

## 查找本地已有可用封面：谱面封面路径 → 谱面目录 cover.* → 旧 hash 中央封面 →
## 内置原始 info.json 的旧 hash 中央封面 → 新 hash 中央封面
func _find_existing_cover_path(folder_name: String, meta: ChartMetadata,
		old_cover_hash: String, new_cover_hash: String) -> String:
	if not meta.cover_path.is_empty() and _cover_path_exists(meta.cover_path):
		return meta.cover_path
	if not meta.path.is_empty():
		for cover_name in ["cover.jpg", "cover.jpeg", "cover.png", "cover.webp"]:
			var local_path := meta.path.path_join(cover_name)
			if FileAccess.file_exists(local_path):
				return local_path
	var from_old := _find_central_cover(old_cover_hash)
	if not from_old.is_empty():
		return from_old
	var builtin_hash := _read_builtin_cover_hash(folder_name)
	var from_builtin := _find_central_cover(builtin_hash)
	if not from_builtin.is_empty():
		return from_builtin
	return _find_central_cover(new_cover_hash)

## 采用回退封面路径；若来自中央只读封面且谱面目录可写，复制为本地 cover.jpg 以便重扫后仍能找到
func _adopt_cover_path(meta: ChartMetadata, cover_path: String) -> String:
	if cover_path.begins_with(DEFAULT_COVERS_SRC) and not meta.path.is_empty() \
			and not meta.path.begins_with("res://"):
		var dest := meta.path.path_join("cover.jpg")
		if not FileAccess.file_exists(dest) and _copy_image_via_resource_loader(cover_path, dest):
			return dest
	return cover_path

## 检查本地谱面封面是否已有可用路径（全量刷新的跳过判断用）
func chart_cover_ready(meta: ChartMetadata) -> bool:
	return meta != null and _cover_path_exists(meta.cover_path)

## 本地封面文件的内容哈希前缀（与服务端 coverHash 同算法：封面字节 SHA-256 前 32 位）
func compute_local_cover_hash(file_path: String) -> String:
	if file_path.is_empty() or not FileAccess.file_exists(file_path):
		return ""
	return FileAccess.get_sha256(file_path).to_lower().substr(0, 32)

## 检查本地谱面封面文件内容是否已与给定 coverHash 一致（避免哈希相同仍重复下载）
func local_cover_matches_hash(chart_key: String, cover_hash: String) -> bool:
	var target := cover_hash.strip_edges().to_lower()
	if target.is_empty():
		return false
	var found := lookup_chart(chart_key)
	if found.is_empty():
		return false
	var meta: ChartMetadata = found["metadata"]
	var candidates: Array[String] = []
	if not meta.cover_path.is_empty():
		candidates.append(meta.cover_path)
	if not meta.path.is_empty():
		for cover_name in ["cover.jpg", "cover.png", "cover.webp"]:
			var path := meta.path.path_join(cover_name)
			if not candidates.has(path):
				candidates.append(path)
	for path in candidates:
		if FileAccess.file_exists(path) and compute_local_cover_hash(path) == target:
			return true
	return false

## 当前「封面保存位置」设置
func get_cover_save_location() -> int:
	if ServiceHub.config == null:
		return COVER_SAVE_LOCATION_BOTH
	return ServiceHub.config.get_int("cover_save_location", COVER_SAVE_LOCATION_BOTH)

## 构造某 URL 在在线缓存文件夹中的命名路径（md5(URL) + 扩展名）
func _cover_server_base_url() -> String:
	if ServiceHub.config == null:
		return ""
	return ServiceHub.config.get_string("server_address", "https://thmixce.org").rstrip("/")

## 构造谱面封面的在线内容寻址 URL（用于匹配 HttpImageLoader 的缓存键）
func build_chart_cover_cache_url(chart_hash: String, cover_hash: String, cover_url: String, ext_hint: String = "jpg") -> String:
	var server := _cover_server_base_url()
	if server.is_empty():
		return ""
	var raw := cover_url.strip_edges()
	if not raw.is_empty():
		if raw.begins_with("http://") or raw.begins_with("https://"):
			return raw
		return CoverUrl.from_cover_url(server, raw)
	if not cover_hash.is_empty():
		var ext := ext_hint.to_lower().trim_prefix(".")
		if ext not in ["jpg", "jpeg", "png", "webp"]:
			ext = "jpg"
		var tried: Array[String] = []
		for cand_ext in [ext, "jpg", "jpeg", "png", "webp"]:
			if tried.has(cand_ext):
				continue
			tried.append(cand_ext)
			var cand := CoverUrl.from_cover_url(server, "/media/covers/%s.%s" % [cover_hash, cand_ext])
			if HttpImageLoader.has_cache_file(cand):
				return cand
		return CoverUrl.from_cover_url(server, "/media/covers/%s.%s" % [cover_hash, ext])
	if not chart_hash.is_empty():
		return CoverUrl.build(server, chart_hash)
	return ""

## 把本地封面文件写入在线缓存文件夹；返回缓存路径（失败返回空串）
func store_cover_in_online_cache(source_path: String, chart_hash: String, cover_hash: String,
		cover_url: String, ext_hint: String = "jpg") -> String:
	if source_path.is_empty() or source_path == DEFAULT_COVER_PATH or not _cover_path_exists(source_path):
		return ""
	var url := build_chart_cover_cache_url(chart_hash, cover_hash, cover_url, ext_hint)
	if url.is_empty():
		return ""
	var dest := HttpImageLoader.cache_path_for_url(url)
	if dest.is_empty():
		return ""
	if source_path.begins_with("res://"):
		if source_path == dest:
			return dest
		if not PathHelper.ensure_nomedia_guard_dir(PathHelper.get_image_cache_dir()):
			return ""
		if _copy_image_via_resource_loader(source_path, dest):
			return dest
		return ""
	return HttpImageLoader.store_file_for_url(url, source_path)

## 把文件写入谱面封面文件（支持 res:// 来源）
func _write_cover_file(source_path: String, dest_path: String) -> bool:
	if source_path.is_empty() or dest_path.is_empty():
		return false
	if source_path == dest_path:
		return _cover_path_exists(dest_path)
	if source_path.begins_with("res://"):
		return _copy_image_via_resource_loader(source_path, dest_path)
	if not FileAccess.file_exists(source_path):
		return false
	var src := FileAccess.open(source_path, FileAccess.READ)
	if src == null:
		return false
	var bytes := src.get_buffer(src.get_length())
	src.close()
	var f := FileAccess.open(dest_path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true

## 删除谱面目录中的封面图片文件（keep_path 非空时保留该文件）
func _remove_chart_cover_files(dir_path: String, keep_path: String = "") -> void:
	if dir_path.is_empty():
		return
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	for file_name in dir.get_files():
		var lower := file_name.to_lower()
		var is_cover_name := lower.contains("cover") or lower.contains("thumbnail")
		var is_image := lower.ends_with(".jpg") or lower.ends_with(".jpeg") 			or lower.ends_with(".png") or lower.ends_with(".webp")
		if not is_cover_name or not is_image:
			continue
		var full := dir_path.path_join(file_name)
		if not keep_path.is_empty() and full == keep_path:
			continue
		DirAccess.remove_absolute(full)

## 按「封面保存位置」落位谱面封面：非默认封面时同步在线缓存；仅缓存模式下清掉歌曲目录封面。
## 返回该谱面最终应记录的封面路径（失败/默认封面时保持原路径）。
func apply_cover_storage_policy(folder_name: String, chart_hash: String, cover_hash: String,
		cover_url: String, source_path: String, meta: ChartMetadata = null,
		mode_override: int = -1) -> String:
	if source_path.is_empty() or source_path == DEFAULT_COVER_PATH or not _cover_path_exists(source_path):
		return source_path
	if meta == null:
		var found := lookup_chart(folder_name)
		if not found.is_empty():
			meta = found["metadata"]
	if meta == null:
		return source_path
	var ext_hint := source_path.get_extension().to_lower()
	var cache_path := store_cover_in_online_cache(source_path, chart_hash, cover_hash, cover_url, ext_hint)
	if meta.path.is_empty() or meta.path.begins_with("res://"):
		return source_path
	var mode := get_cover_save_location() if mode_override < 0 else mode_override
	var chart_cover := meta.path.path_join("cover.jpg")
	if mode == COVER_SAVE_LOCATION_CACHE_ONLY:
		if cache_path.is_empty() or not FileAccess.file_exists(cache_path):
			return source_path
		_remove_chart_cover_files(meta.path)
		return cache_path
	var source_in_chart := source_path.begins_with(meta.path + "/") or source_path.begins_with(meta.path + "\\")
	if not source_in_chart:
		if not _write_cover_file(source_path, chart_cover):
			return cache_path if not cache_path.is_empty() else source_path
		_remove_chart_cover_files(meta.path, chart_cover)
		return chart_cover
	if source_path != chart_cover:
		# 非标准命名的封面统一落为 cover.jpg，避免后续扫描选到旧文件
		if _write_cover_file(source_path, chart_cover):
			_remove_chart_cover_files(meta.path, chart_cover)
			return chart_cover
	return source_path

## 从扫描/缓存恢复的元数据字典中，按 coverHash/coverUrl 找在线缓存文件夹里已有的封面
func _find_online_cover_cache_for_meta(meta_dict: Dictionary) -> String:
	var chart_hash := str(meta_dict.get("file_hash", ""))
	if chart_hash.is_empty():
		chart_hash = str(meta_dict.get("hash", meta_dict.get("midi_id", "")))
	var cover_hash := str(meta_dict.get("coverHash", meta_dict.get("cover_hash", "")))
	var cover_url := str(meta_dict.get("coverUrl", meta_dict.get("cover_url", "")))
	if cover_hash.is_empty() and cover_url.is_empty():
		return ""
	var ext_hint := "jpg"
	var cp := str(meta_dict.get("cover_path", ""))
	if not cp.is_empty():
		ext_hint = cp.get_extension()
	var url := build_chart_cover_cache_url(chart_hash, cover_hash, cover_url, ext_hint)
	if url.is_empty():
		return ""
	var cache_path := HttpImageLoader.cache_path_for_url(url)
	return cache_path if FileAccess.file_exists(cache_path) else ""

## 切换「封面保存位置」时迁移全部本地谱面的封面文件：
## - 两者模式：保证在线缓存也有副本，若歌曲目录缺失则从缓存复制回 cover.jpg
## - 仅缓存模式：先确保在线缓存有副本，再删除歌曲目录中的封面并更新 cover_path
## 按指定模式迁移一组谱面的封面文件（内部实现；返回本次需要的 DB 路径更新）
func _migrate_cover_folders(folders: Array, mode: int, on_progress: Callable,
		is_cancelled: Callable) -> Dictionary:
	var db_updates: Dictionary = {}
	var total := folders.size()
	var processed := 0
	var cancelled := false
	if on_progress.is_valid():
		on_progress.call(0, total)
	var tree := get_tree()
	var since_yield := 0
	for folder_name_variant in folders:
		if is_cancelled.is_valid() and bool(is_cancelled.call()):
			cancelled = true
			break
		processed += 1
		var folder_name := str(folder_name_variant)
		var meta: ChartMetadata = charts_index.get(folder_name)
		if meta != null and not meta.path.is_empty() and not meta.path.begins_with("res://"):
			var chart_hash := meta.file_hash
			if chart_hash.is_empty():
				chart_hash = meta.hash
			if chart_hash.is_empty():
				chart_hash = folder_name.split("_")[0]
			var source_path := ""
			if not meta.cover_path.is_empty() and meta.cover_path != DEFAULT_COVER_PATH:
				if _cover_path_exists(meta.cover_path):
					source_path = meta.cover_path
			if source_path.is_empty():
				for cover_name in ["cover.jpg", "cover.jpeg", "cover.png", "cover.webp"]:
					var candidate := meta.path.path_join(cover_name)
					if FileAccess.file_exists(candidate):
						source_path = candidate
						break
			if source_path.is_empty():
				var ext_hint := "jpg"
				if not meta.cover_path.is_empty():
					ext_hint = meta.cover_path.get_extension()
				var url := build_chart_cover_cache_url(chart_hash, meta.cover_hash, meta.cover_url, ext_hint)
				if not url.is_empty():
					var cached := HttpImageLoader.cache_path_for_url(url)
					if not cached.is_empty() and FileAccess.file_exists(cached):
						source_path = cached
			if not source_path.is_empty():
				var final_path := apply_cover_storage_policy(folder_name, chart_hash, meta.cover_hash,
					meta.cover_url, source_path, meta, mode)
				if not final_path.is_empty() and meta.cover_path != final_path:
					meta.cover_path = final_path
					db_updates[folder_name] = final_path
		since_yield += 1
		if since_yield >= 8:
			since_yield = 0
			if on_progress.is_valid():
				on_progress.call(processed, total)
			if tree != null:
				await tree.process_frame
	if on_progress.is_valid() and not cancelled:
		on_progress.call(processed, total)
	return {"db_updates": db_updates, "processed": processed, "total": total,
		"cancelled": cancelled}

## 切换「封面保存位置」时迁移全部本地谱面的封面文件：
## - 两者模式：保证在线缓存也有副本，若歌曲目录缺失则从缓存复制回 cover.jpg
## - 仅缓存模式：先确保在线缓存有副本，再删除歌曲目录中的封面并更新 cover_path
## 取消时若提供 rollback_mode，会把已处理项按旧模式反向迁移并恢复原状态。
func apply_cover_save_location(mode: int, on_progress: Callable = Callable(),
		is_cancelled: Callable = Callable(), rollback_mode: int = -1) -> Dictionary:
	if mode != COVER_SAVE_LOCATION_CACHE_ONLY:
		mode = COVER_SAVE_LOCATION_BOTH
	if rollback_mode >= 0 and rollback_mode != COVER_SAVE_LOCATION_CACHE_ONLY:
		rollback_mode = COVER_SAVE_LOCATION_BOTH
	var folders: Array = charts_index.keys()
	var first_pass := await _migrate_cover_folders(folders, mode, on_progress, is_cancelled)
	var db_updates: Dictionary = first_pass.get("db_updates", {})
	var cancelled := bool(first_pass.get("cancelled", false))
	if cancelled and rollback_mode >= 0 and not db_updates.is_empty():
		var changed_folders: Array = db_updates.keys()
		var rollback := await _migrate_cover_folders(changed_folders, rollback_mode,
			on_progress, Callable())
		var rollback_updates: Dictionary = rollback.get("db_updates", {})
		for folder in rollback_updates:
			db_updates[folder] = rollback_updates[folder]
	if not db_updates.is_empty() and ChartDB.IsOpen():
		ChartDB.UpdateChartCoverPathsBatch(db_updates)
	invalidate_cover_path_memo()
	clear_cover_cache()
	EvtBus.chart_metadata_updated.emit("")
	GLogger.info("封面保存位置已应用: mode=%d 更新路径=%d cancelled=%s rolled_back=%s" % [
		mode, db_updates.size(), str(cancelled), str(cancelled and rollback_mode >= 0)],
		"FileSystemManager")
	return {"ok": true, "cancelled": cancelled, "rolled_back": cancelled and rollback_mode >= 0,
		"processed": int(first_pass.get("processed", 0)), "total": int(first_pass.get("total", 0)),
		"updated": db_updates.size()}

func update_chart_from_server(chart_id: String, data: Dictionary) -> Dictionary:
	var result := {"changed": false, "metadata_changed": false, "stats_changed": false, "chart_key": "",
		"cover_changed": false, "chart_dir": "", "cover_url": ""}
	if chart_id.is_empty() or data.is_empty():
		return result
	var found := lookup_chart(chart_id)
	if found.is_empty():
		return result
	var folder_name := str(found.get("folder_name", ""))
	var meta: ChartMetadata = found["metadata"]
	var json_path: String = meta.json_path
	if json_path.is_empty():
		json_path = meta.path.path_join("info.json")
	if json_path.is_empty() or not FileAccess.file_exists(json_path):
		GLogger.warning("刷新谱面跳过: 找不到 JSON 文件 folder=%s path=%s" % [folder_name, json_path], "FileSystemManager")
		return result
	var rf := FileAccess.open(json_path, FileAccess.READ)
	if rf == null:
		GLogger.warning("刷新谱面跳过: 打开 JSON 失败 %s (err=%d)" % [json_path, FileAccess.get_open_error()], "FileSystemManager")
		return result
	var parsed: Variant = JSON.parse_string(rf.get_as_text())
	rf.close()
	if not parsed is Dictionary:
		GLogger.warning("刷新谱面跳过: JSON 解析失败或根不是对象 %s" % json_path, "FileSystemManager")
		return result
	var json: Dictionary = parsed
	# 先规范化旧格式，保证后续合并与 DB 字段基于完整的 song/album 文档；
	# 规范化返回值受 JSON 整数转 float 影响每次都为真，故以清理后的内容快照判断是否真有结构变化
	var before_clean: Dictionary = json.duplicate(true)
	ChartNormalizer.cleanup_types_recursive(before_clean)
	var before_snapshot := JSON.stringify(before_clean, "", false)
	ChartNormalizer.normalize_chart_json(json)
	ChartNormalizer.cleanup_types_recursive(json)
	var normalized_changed := JSON.stringify(json, "", false) != before_snapshot
	var old_cover_hash := str(json.get("coverHash", ""))
	var old_cover_url := str(json.get("coverUrl", ""))
	var stats_changed := apply_chart_stats_to_local_json(json, data)
	var meta_changed := apply_chart_meta_to_local_json(json, data) or normalized_changed
	var new_cover_hash := str(json.get("coverHash", ""))
	# 已刷新过但封面路径为空的旧记录（如内置谱面刷新后覆盖了旧 coverHash）：只修复封面路径
	if not stats_changed and not meta_changed:
		var repair_source := _find_existing_cover_path(folder_name, meta, old_cover_hash, new_cover_hash)
		if not repair_source.is_empty() and repair_source != meta.cover_path:
			var adopted := _adopt_cover_path(meta, repair_source)
			var repair_hash := meta.file_hash if not meta.file_hash.is_empty() else meta.hash
			adopted = apply_cover_storage_policy(folder_name, repair_hash, new_cover_hash,
				str(json.get("coverUrl", "")), adopted, meta)
			if meta.cover_path != adopted:
				meta.cover_path = adopted
				if ChartDB.IsOpen():
					ChartDB.UpdateChartInfo(folder_name, {"cover_path": adopted}, 0)
				invalidate_cover_path_memo()
				clear_cover_cache()
				result["changed"] = true
				result["metadata_changed"] = true
				result["chart_dir"] = meta.path
				result["chart_key"] = folder_name
		return result
	var need_cow := meta.path.begins_with("res://") or json_path.begins_with("res://")
	var writable_dir := meta.path
	if need_cow:
		writable_dir = ensure_writable_chart_folder(folder_name)
		if writable_dir.is_empty():
			GLogger.error("刷新谱面失败: 无法准备可写目录 %s" % folder_name, "FileSystemManager")
			return result
		json_path = writable_dir.path_join(json_path.get_file())
	var wf := FileAccess.open(json_path, FileAccess.WRITE)
	if wf == null:
		GLogger.error("刷新谱面失败: 无法写入 %s (err=%d)" % [json_path, FileAccess.get_open_error()], "FileSystemManager")
		return result
	wf.store_string(JSON.stringify(json, "	", false))
	wf.close()
	var json_mtime := FileAccess.get_modified_time(json_path)
	var flat := _extract_chart_fields(json)
	var db_fields := _build_chart_db_update_fields(flat, data)
	if need_cow:
		db_fields["path"] = writable_dir
		db_fields["json_path"] = json_path
		meta.path = writable_dir
		meta.json_path = json_path
		var builtin_dir := DEFAULT_CHARTS_SRC.path_join(folder_name)
		if meta.cover_path.begins_with(builtin_dir):
			meta.cover_path = writable_dir.path_join(meta.cover_path.get_file())
			db_fields["cover_path"] = meta.cover_path
		if not meta.audio_path.is_empty() and meta.audio_path.begins_with(builtin_dir):
			meta.audio_path = writable_dir.path_join(meta.audio_path.get_file())
			db_fields["audio_path"] = meta.audio_path
		GLogger.info("谱面已复制到用户目录以供写入: %s -> %s" % [folder_name, writable_dir], "FileSystemManager")
	# 封面路径回退修复：旧 info.json 的 coverHash 被服务端新哈希覆盖后，确保仍有可用封面路径
	var existing_cover := _find_existing_cover_path(folder_name, meta, old_cover_hash, new_cover_hash)
	if not existing_cover.is_empty():
		existing_cover = _adopt_cover_path(meta, existing_cover)
		var cover_chart_hash := meta.file_hash if not meta.file_hash.is_empty() else meta.hash
		existing_cover = apply_cover_storage_policy(folder_name, cover_chart_hash, new_cover_hash,
			str(json.get("coverUrl", "")), existing_cover, meta)
		if meta.cover_path != existing_cover:
			meta.cover_path = existing_cover
			db_fields["cover_path"] = existing_cover
			invalidate_cover_path_memo()
			clear_cover_cache()
	if ChartDB.IsOpen():
		ChartDB.UpdateChartInfo(folder_name, db_fields, json_mtime)
	# 已移出缓存但被会话/异步任务持有的实例也要同步元数据，避免之后复活出旧对象
	var midi: MidiData = DataMGR.peek_midi(folder_name)
	if midi != null:
		_apply_meta_to_hydrated_midi(midi, json, flat, folder_name)
	var new_cover_url := str(json.get("coverUrl", ""))
	# coverHash 内容寻址：hash 未变说明封面文件未变。仅旧 info.json 缺少 coverUrl 时
	# 不应触发重新下载封面，避免首次进入谱面产生无谓的网络/写盘卡顿。
	var cover_changed := new_cover_hash != old_cover_hash
	if not cover_changed and new_cover_url != old_cover_url and not new_cover_url.is_empty():
		cover_changed = old_cover_hash.is_empty() and new_cover_hash.is_empty()
	# 旧 info.json 可能没有记录 coverHash：先比对本地封面文件内容哈希，相同视为未变化
	if cover_changed and not new_cover_hash.is_empty() \
			and local_cover_matches_hash(folder_name, new_cover_hash):
		cover_changed = false
	if cover_changed:
		invalidate_cover_path_memo()
		clear_cover_cache()
	result["changed"] = true
	result["cover_changed"] = cover_changed
	result["chart_dir"] = meta.path
	result["cover_url"] = str(json.get("coverUrl", ""))
	result["metadata_changed"] = meta_changed
	result["stats_changed"] = stats_changed
	result["chart_key"] = folder_name
	if meta_changed:
		GLogger.info("已刷新谱面元数据: %s" % folder_name, "FileSystemManager")
	if stats_changed:
		GLogger.info("已刷新谱面统计: %s (downloads=%d plays=%d likes=%d dislikes=%d)" % [
			folder_name, int(json.get("downloadCount", 0)), int(json.get("trialCount", 0)),
			int(json.get("upCount", 0)), int(json.get("downCount", 0))], "FileSystemManager")
	return result

## 兼容旧调用：只关心是否有字段变化（统计/元数据任一）
func update_chart_stats(chart_id: String, stats: Dictionary) -> bool:
	var result := update_chart_from_server(chart_id, stats)
	return bool(result.get("changed", false))


## 加载谱面元数据（从谱面文件夹）
## 文件夹命名格式：{hash}_{song_name}_{difficulty}/
## 文件标准命名：info.json / song.mid / cover.jpg / vocal.<ext>
## 旧命名（{hash}.json / {hash}.mid / {hash}-cover.jpg / {hash}.<ext>）作为回退兼容扫描
## 纯函数：无全局副作用，错误信息通过返回字典的 _warnings 数组返回，audio 条目通过 audio_entries 字段返回
## 由调用方决定如何处理（写入 audio_files_index / 打印日志），便于在 worker 线程安全调用
##
## 性能优化：单次 DirAccess 遍历一次性收集 json/mid/audio/cover，避免多次独立 stat
## 在 Android emmc/ufs 存储上，readdir 走系统目录缓存，比单独 stat 快一个数量级
func _load_chart_metadata(chart_path: String, folder_name: String) -> Dictionary:
	var warnings: Array = []
	# 从文件夹名称提取 chart_id（哈希值）
	var chart_id = folder_name.split("_")[0]
	# 旧命名回退候选（标准命名 info.json / song.mid 存在时优先使用）
	var json_name = chart_id + ".json"
	var mid_name = chart_id + ".mid"

	# 从文件夹名提取 song_name（用于 audio 条目）
	var _song_name = folder_name
	var _hash_idx = _song_name.find("_")
	if _hash_idx >= 0:
		_song_name = _song_name.substr(_hash_idx + 1)

	# === 单次 DirAccess 遍历，一次性收集所有需要的文件 ===
	var json_path: String = ""
	var mid_path: String = ""
	var cover_path: String = ""
	var has_audio = false
	# 音频按格式分组收集：标准命名 vocal.<ext> 优先，旧命名 {hash}.<ext> 回退
	var std_audio: Dictionary = {}       # ext -> {file_name, path}
	var fallback_audio: Dictionary = {}  # ext -> {file_name, path}

	var dir = DirAccess.open(chart_path)
	if dir == null:
		warnings.append("打开谱面文件夹失败: %s (err=%d)" % [chart_path, DirAccess.get_open_error()])
		return {"_warnings": warnings}

	# 旧命名音频格式映射（小写匹配，避免大小写问题）
	var fallback_ext_map = {
		(chart_id + ".ogg").to_lower(): "ogg",
		(chart_id + ".mp3").to_lower(): "mp3",
		(chart_id + ".wav").to_lower(): "wav",
		(chart_id + ".flac").to_lower(): "flac",
	}

	dir.list_dir_begin()
	var file_name = dir.get_next()
	while file_name != "":
		if not dir.current_is_dir():
			var lower_name = file_name.to_lower()
			# JSON：标准 info.json 优先，旧 {hash}.json 回退
			if lower_name == "info.json":
				json_path = chart_path.path_join(file_name)
			elif lower_name == "song.mid":
				mid_path = chart_path.path_join(file_name)
			elif json_path.is_empty() and lower_name == json_name.to_lower():
				json_path = chart_path.path_join(file_name)
			elif mid_path.is_empty() and lower_name == mid_name.to_lower():
				mid_path = chart_path.path_join(file_name)
			elif lower_name.begins_with("vocal."):
				# 音频标准命名：vocal.<ext>
				var vext := lower_name.substr("vocal.".length())
				if ["ogg", "mp3", "wav", "flac"].has(vext):
					std_audio[vext] = {"file_name": file_name, "path": chart_path.path_join(file_name)}
			elif fallback_ext_map.has(lower_name):
				# 音频旧命名：{hash}.<ext>
				var fext: String = fallback_ext_map[lower_name]
				if not fallback_audio.has(fext):
					fallback_audio[fext] = {"file_name": file_name, "path": chart_path.path_join(file_name)}
			else:
				# 封面（标准 cover.jpg 与旧命名均含 cover/thumbnail 关键词；导出包内图片以 .import 形式存在）
				var cover_file_name: String = _strip_import_suffix(file_name) if _is_image_import_file(file_name) else str(file_name)
				var cover_lower := cover_file_name.to_lower()
				if cover_path.is_empty() \
						and (cover_lower.contains("cover") or cover_lower.contains("thumbnail")) \
						and (cover_lower.ends_with(".jpg") or cover_lower.ends_with(".jpeg") \
						or cover_lower.ends_with(".png") or cover_lower.ends_with(".webp")):
					cover_path = chart_path.path_join(cover_file_name)
		file_name = dir.get_next()
	dir.list_dir_end()

	# 合并音频条目：标准命名优先，同格式旧命名忽略
	var audio_entries: Array = []
	for ext in std_audio.keys():
		var e: Dictionary = std_audio[ext]
		audio_entries.append({
			"file_name": e["file_name"], "path": e["path"], "format": ext,
			"chart_id": chart_id, "song_name": _song_name,
		})
	for ext in fallback_audio.keys():
		if std_audio.has(ext):
			continue
		var e: Dictionary = fallback_audio[ext]
		audio_entries.append({
			"file_name": e["file_name"], "path": e["path"], "format": ext,
			"chart_id": chart_id, "song_name": _song_name,
		})
	if not audio_entries.is_empty():
		has_audio = true

	# === 检查必需文件 ===
	if json_path.is_empty():
		warnings.append("谱面文件夹 %s 缺少 JSON 文件: %s" % [folder_name, chart_path.path_join(json_name)])
		return {"_warnings": warnings}

	# === 读取 JSON 元数据 ===
	var metadata = _load_chart_from_json(json_path, chart_id, warnings)
	if metadata.is_empty():
		return {"_warnings": warnings}

	# === MIDI 文件检查 ===
	if mid_path.is_empty():
		warnings.append("谱面 %s 缺少 MIDI 文件: %s" % [chart_id, chart_path.path_join(mid_name)])
		metadata["is_complete"] = false
		metadata["_warnings"] = warnings
		return metadata

	# === 设置可选字段 ===
	if not cover_path.is_empty():
		metadata["cover_path"] = cover_path
	if has_audio:
		# audio_entries 已按遍历顺序填充，第一个作为 audio_path
		metadata["audio_path"] = audio_entries[0]["path"]

	metadata["is_complete"] = has_audio  # 仅当有音频文件时才算完整
	metadata["path"] = chart_path
	metadata["folder_name"] = folder_name
	metadata["audio_entries"] = audio_entries
	# 记录 json + mid 文件的 mTime（Unix 时间戳），用于后台缓存校验
	# 校验时对比 mTime，变化则重扫该文件夹；res:// 内置资源只读且 PCK 内 mTime 不可靠，统一记 0
	if chart_path.begins_with("res://"):
		metadata["_json_mtime"] = 0
		metadata["_mid_mtime"] = 0
		metadata["_folder_mtime"] = 0
	else:
		metadata["_json_mtime"] = FileAccess.get_modified_time(json_path)
		metadata["_mid_mtime"] = FileAccess.get_modified_time(mid_path)
		# 记录文件夹自身 mTime，供 detect_chart_folder_changes_fast 做快速变更检测（一次性 stat 比 2 次文件 stat 便宜）
		# 注意：Linux/Android 上文件夹 mTime 只随 增/删/改名 变化，不感知"文件内容就地修改"
		metadata["_folder_mtime"] = FileAccess.get_modified_time(chart_path)
	if not warnings.is_empty():
		metadata["_warnings"] = warnings
	return metadata

## 从 JSON 文件加载谱面数据
## 纯函数：错误信息追加到 warnings 数组由调用方处理，避免在 worker 线程调用 GLogger
func _load_chart_from_json(json_path: String, chart_id: String, warnings: Array = []) -> Dictionary:
	var file = FileAccess.open(json_path, FileAccess.READ)
	if file == null:
		warnings.append("打开谱面 JSON 失败: %s (err=%d)" % [json_path, FileAccess.get_open_error()])
		return {}
	
	var content = file.get_as_text()
	file.close()
	var parser := JSON.new()
	var parse_err := parser.parse(content)
	if parse_err != OK:
		warnings.append("解析谱面 JSON 失败: %s (%s)" % [json_path, parser.get_error_message()])
		return {}
	var json: Variant = parser.data
	if not (json is Dictionary):
		warnings.append("谱面 JSON 根节点不是对象: %s" % json_path)
		return {}
	
	# Normalize JSON format (merge song/album/author + source* into 3 fields)
	# 仅在值有修改时写回磁盘；res:// 内置谱面只读，规范化结果只保留在内存中
	if ChartNormalizer.normalize_chart_json(json):
		if not json_path.begins_with("res://"):
			var wf = FileAccess.open(json_path, FileAccess.WRITE)
			if wf:
				wf.store_string(JSON.stringify(json, "\t", false))
				wf.close()
			else:
				warnings.append("写回规范化谱面 JSON 失败: %s (err=%d)" % [json_path, FileAccess.get_open_error()])
	
	var flat := _extract_chart_fields(json)
	flat["id"] = chart_id
	flat["json_path"] = json_path
	flat["is_complete"] = false
	# 标记该 dict 为「需 upsert 进 DB」的全量扫描结果（替代原 data 整块判据）
	flat["_is_full"] = true
	return flat

## 从已规范化 chart JSON 提取白名单字段（扁平化到顶层，供内存 / DB 直接消费）。
## 非白名单键一律忽略（loveCount/avgAccuracy/passCount/failCount/评级分布等实际 JSON 无源）。
static func _extract_chart_fields(json: Dictionary) -> Dictionary:
	var flat: Dictionary = {}
	# midi_id 为谱面唯一标识：规范化/导入 JSON 只保留 hash（无 _id），故回落为 hash，
	# 保证水合出的 MidiData.id 非空（否则 DataManager._ensure_midi 判空返回 null，midi 列表为空）
	var midi_id_val := str(json.get("_id", ""))
	flat["midi_id"] = midi_id_val if not midi_id_val.is_empty() else str(json.get("hash", ""))
	flat["name"] = str(json.get("name", ""))
	flat["description"] = str(json.get("desc", ""))
	flat["status"] = str(json.get("status", "PENDING"))
	flat["artist_name"] = str(json.get("artistName", ""))
	flat["uploader_name"] = str(json.get("uploaderName", ""))
	flat["uploader_id"] = str(json.get("uploaderId", ""))
	flat["uploader_avatar_url"] = str(json.get("uploaderAvatarUrl", ""))
	flat["artist_url"] = str(json.get("artistUrl", ""))
	flat["coverHash"] = str(json.get("coverHash", ""))
	flat["coverUrl"] = str(json.get("coverUrl", ""))
	flat["uploaded_date"] = str(json.get("uploadedDate", ""))
	flat["approved_date"] = str(json.get("approvedDate", ""))
	flat["trial_count"] = int(json.get("trialCount", 0))
	flat["download_count"] = int(json.get("downloadCount", 0))
	flat["up_count"] = int(json.get("upCount", 0))
	flat["down_count"] = int(json.get("downCount", 0))
	flat["avg_accuracy"] = float(json.get("avgAccuracy", 0.0))
	flat["track_presets"] = TrackPresets.normalize_presets(json.get("trackPresets", []))
	flat["hash"] = str(json.get("hash", ""))
	var fh: String = str(json.get("file_hash", ""))
	flat["file_hash"] = fh if not fh.is_empty() else str(json.get("hash", ""))
	# author 优先 song.author（新白名单落位），回退顶层 author（兼容旧格式/过渡期目录）
	var author_val: Variant = ""
	if json.has("song") and json["song"] is Dictionary:
		author_val = (json["song"] as Dictionary).get("author", "")
	if author_val == "" and json.has("author"):
		author_val = json.get("author", "")
	flat["author_name"] = author_val if author_val is String else ""
	# song / album 子文档原样保留（RebuildAlbumsSongs / GetChartJson 复用）
	if json.has("song") and json["song"] is Dictionary:
		var song_dict: Dictionary = json["song"].duplicate(true)
		ChartNormalizer.cleanup_types_recursive(song_dict)
		flat["song"] = song_dict
	if json.has("album") and json["album"] is Dictionary:
		var album_dict: Dictionary = json["album"].duplicate(true)
		ChartNormalizer.cleanup_types_recursive(album_dict)
		flat["album"] = album_dict
	# 磁盘 JSON 内嵌的旧运行时配置（仅供 SaveChartsCache 播种 chart_runtime，非持久化字段）
	if json.has("_runtime") and json["_runtime"] is Dictionary:
		flat["_seed_runtime"] = json["_runtime"]
	return flat

## 扫描音源目录（公共 API，worker 线程扫描）
## 在 worker 中扫描用户目录和内置目录，主线程合并到 soundfonts_index
func scan_soundfonts() -> void:
	soundfonts_index.clear()
	var t_start := Time.get_ticks_usec()
	var rw: Dictionary = {}
	var task_id := WorkerThreadPool.add_task(
		func(): _scan_soundfonts_worker(rw),
		false, "ScanSoundfonts"
	)
	while not WorkerThreadPool.is_task_completed(task_id):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task_id)
	soundfonts_index = rw.get("soundfonts", {})
	for w in rw.get("warnings", []):
		GLogger.warning(w, "FileSystemManager")
	var t_end := Time.get_ticks_usec()
	GLogger.info("扫描音源完成: %d 个，耗时 %.0fms" % [
		soundfonts_index.size(), (t_end - t_start) / 1000.0
	], "FileSystemManager")

## 在 worker 线程中扫描音源目录
## 扫描 SOUNDFONT_DIR（用户）和 res://Resources/Soundfont/（内置）
## 用户目录优先级高于内置目录（同名不覆盖）
## 纯文件 I/O，结果通过 result_wrapper 回传，主线程合并
func _scan_soundfonts_worker(result_wrapper: Dictionary) -> void:
	var local_soundfonts: Dictionary = {}
	var local_warnings: Array = []

	# 辅助函数：扫描单个目录
	var _scan_dir = func(dir_path: String, is_builtin: bool):
		var dir = DirAccess.open(dir_path)
		if dir == null:
			local_warnings.append("打开音源目录失败: %s (err=%d)" % [dir_path, DirAccess.get_open_error()])
			return
		dir.list_dir_begin()
		var file_name = dir.get_next()
		while file_name != "":
			if not dir.current_is_dir() and file_name.ends_with(".sf2"):
				var sf_path = dir_path.path_join(file_name)
				var sf_name = file_name.get_basename()

				# 如果用户目录有同名文件，内置版本不覆盖
				if is_builtin and local_soundfonts.has(sf_name):
					file_name = dir.get_next()
					continue

				var size_mb = 0.0
				var f = FileAccess.open(sf_path, FileAccess.READ)
				if f:
					size_mb = snapped(f.get_length() / 1048576.0, 0.1)
					f.close()
				else:
					local_warnings.append("打开音源文件失败，大小按 0 记录: %s (err=%d)" % [sf_path, FileAccess.get_open_error()])

				local_soundfonts[sf_name] = {
					"path": sf_path,
					"size_mb": size_mb,
					"is_builtin": is_builtin,
				}
			file_name = dir.get_next()
		dir.list_dir_end()

	# 先扫描用户目录，再扫描内置目录
	_scan_dir.call(SOUNDFONT_DIR, false)
	_scan_dir.call("res://Resources/Soundfont/", true)

	result_wrapper["soundfonts"] = local_soundfonts
	result_wrapper["warnings"] = local_warnings

## 扫描背景图目录（公共 API，worker 线程扫描）
func scan_backgrounds() -> void:
	backgrounds_index.clear()
	var t_start := Time.get_ticks_usec()
	var rw: Dictionary = {}
	var task_id := WorkerThreadPool.add_task(
		func(): _scan_backgrounds_worker(rw),
		false, "ScanBackgrounds"
	)
	while not WorkerThreadPool.is_task_completed(task_id):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task_id)
	backgrounds_index = rw.get("backgrounds", {})
	for w in rw.get("warnings", []):
		GLogger.warning(w, "FileSystemManager")
	var t_end := Time.get_ticks_usec()
	GLogger.info("扫描背景图完成: %d 个，耗时 %.0fms" % [
		backgrounds_index.size(), (t_end - t_start) / 1000.0
	], "FileSystemManager")

## 在 worker 线程中扫描背景图目录
## 纯文件 I/O，结果通过 result_wrapper 回传，主线程合并
func _scan_backgrounds_worker(result_wrapper: Dictionary) -> void:
	var local_backgrounds: Dictionary = {}
	var local_warnings: Array = []

	var dir = DirAccess.open(BACKGROUND_DIR)
	if dir == null:
		local_warnings.append("打开背景图目录失败: %s (err=%d)" % [BACKGROUND_DIR, DirAccess.get_open_error()])
		result_wrapper["backgrounds"] = local_backgrounds
		result_wrapper["warnings"] = local_warnings
		return

	dir.list_dir_begin()
	var file_name = dir.get_next()
	while file_name != "":
		if not dir.current_is_dir():
			var ext = file_name.get_extension().to_lower()
			if ext in ["jpg", "jpeg", "png", "webp"]:
				var bg_path = BACKGROUND_DIR.path_join(file_name)
				local_backgrounds[file_name.get_basename()] = bg_path
		file_name = dir.get_next()
	dir.list_dir_end()

	result_wrapper["backgrounds"] = local_backgrounds
	result_wrapper["warnings"] = local_warnings

## ========== 公共查询接口 ==========

## 获取谱面索引
func get_charts_index() -> Dictionary:
	return charts_index

## 获取音源索引
## 获取音源索引（完整信息）
func get_soundfonts_index() -> Dictionary:
	return soundfonts_index

## 获取指定音源的文件路径
func get_soundfont_path(sf2_name: String) -> String:
	var entry = soundfonts_index.get(sf2_name, {})
	return entry.get("path", "") if entry is Dictionary else ""

## 获取背景图索引
func get_backgrounds_index() -> Dictionary:
	return backgrounds_index

## 获取音频文件索引
## 返回: Array[Dictionary] 含 file_name/path/format/chart_id/song_name
func get_audio_files_index() -> Array[Dictionary]:
	return audio_files_index

## 从 DB 速查库（audio_files 集合）读全部音频文件条目
## 内存索引为空时的兜底：一次表扫描远快于遍历 Charts/ 全部子目录
## 返回: Array[Dictionary] 含 path/file_name/format/song_name/chart_id/folder_name/is_vocal
func load_audio_files_from_db() -> Array:
	if not ChartDB.IsOpen():
		return []
	return ChartDB.GetAllAudioFiles()

## 查询谱面的人声文件路径：先查内存 vocal_files_index（O(1)），未命中回退 DB 速查库
## 返回的路径已校验存在；无可用人声返回空串
func get_vocal_path(chart_id: String) -> String:
	var p := _vocal_path_of_folder(chart_id)
	if not p.is_empty():
		return p
	if not ChartDB.IsOpen():
		return ""
	var db_path: String = ChartDB.GetVocalPath(chart_id)
	if db_path.is_empty() or not FileAccess.file_exists(db_path):
		return ""
	return db_path

## 按谱面键（folder_name 或任意别名）取人声路径，未命中返回空串
func _vocal_path_of_folder(chart_key: String) -> String:
	var folder := chart_key
	if not vocal_files_index.has(folder):
		var res := lookup_chart(chart_key)
		if not res.is_empty():
			folder = str(res["folder_name"])
	var p := str(vocal_files_index.get(folder, ""))
	if p.is_empty() or not FileAccess.file_exists(p):
		return ""
	return p

## 人声路径自愈（扫描重建索引后调用）：让「谱面里记着的人声路径」跟上磁盘现状。
## 覆盖两类：
##   - **失效**：路径指向的文件已不存在（换人声文件 / 存储根迁移 / 文件改名）→ 按新索引重指
##   - **空缺**：路径为空但索引里现在有人声（当初导入时没音频、后来补上了）→ 补上
## 两者都按「用户是否显式配置过 vocal_enabled」决定是否连带改人声开关，避免覆盖用户选择。
## 落盘只 patch 人声字段，不用 export_runtime_config() 整包覆盖——
## 后者会把 _track_config_initialized / selected_track_configs 一并写死，破坏"未初始化=默认全启用"语义。
##
## dirty_folders：本次发生变化的谱面（后台缓存校验传入），用于第 2 层。
## 全量重扫传空：变化面过大，且增删已由 RemoveCharts / hydrate 覆盖。
func _refresh_vocal_paths(dirty_folders: Array = []) -> void:
	var fixed := 0
	var filled := 0
	var cleared := 0
	var persisted := 0

	# ---- 第 1 层：已水合或被会话/异步任务持有的存活谱面对象（数量很小）----
	for chart_key: String in DataMGR.get_live_midi_keys():
		var midi: MidiData = DataMGR.peek_midi(chart_key)
		if midi == null:
			continue
		var cur: String = midi.vocal_file_path
		if not cur.is_empty() and FileAccess.file_exists(cur):
			continue  # 路径有效，不动
		var new_path := _vocal_path_of_folder(chart_key)
		if new_path.is_empty():
			midi.vocal_file_path = ""
			cleared += 1
		else:
			if cur.is_empty():
				filled += 1
			else:
				fixed += 1
			midi.vocal_file_path = new_path
		# 人声开关：用户显式配置过（runtime 里存着 vocal_enabled）就尊重，否则跟随文件有无自动判定
		if not _has_saved_vocal_enabled(chart_key):
			midi.vocal_enabled = not new_path.is_empty()
		# 只 patch 人声字段，不动轨道配置
		MidiCore.UpdateConfig(chart_key, {"vocal_file_path": midi.vocal_file_path})

	# ---- 第 2 层：未水合、但持久化配置里存过人声路径的变更谱面 ----
	# 未水合的谱面其路径只存在于 chart_runtime，自己不会刷新；不处理的话下次水合会拿到失效旧路径，
	# 靠 resolve_vocal_path / ApplyChartVocal 兜底虽能播，但库里一直留着脏路径。
	for folder in dirty_folders:
		var key := str(folder)
		if DataMGR.peek_midi(key) != null:
			continue  # 第 1 层已处理
		var cfg: Variant = MidiCore.GetConfig(key)
		if not (cfg is Dictionary):
			continue
		var c := cfg as Dictionary
		if not c.has("vocal_file_path"):
			continue  # 从未配置过人声 → 交给 hydrate 的自动判定，不落盘
		var saved: String = str(c.get("vocal_file_path", ""))
		if not saved.is_empty() and FileAccess.file_exists(saved):
			continue
		var new_path := _vocal_path_of_folder(key)
		if new_path.is_empty() or new_path == saved:
			continue
		MidiCore.UpdateConfig(key, {"vocal_file_path": new_path})
		persisted += 1

	if fixed > 0 or filled > 0 or cleared > 0 or persisted > 0:
		GLogger.info("人声路径刷新: 重指 %d, 补齐 %d, 清空 %d, 持久化 %d" % [
			fixed, filled, cleared, persisted
		], "FileSystemManager")

## 该谱面的 vocal_enabled 是否被用户显式配置过（runtime 配置里存在该键）
## 用于区分「用户选过」与「系统按有无音频自动判定的默认值」，后者可随文件变化自动翻转
func _has_saved_vocal_enabled(chart_key: String) -> bool:
	var cfg: Variant = MidiCore.GetConfig(chart_key)
	return cfg is Dictionary and (cfg as Dictionary).has("vocal_enabled")

## 获取谱面目录路径
func get_charts_directory() -> String:
	return CHARTS_DIR

## 获取日志目录路径
func get_logs_directory() -> String:
	return LOGS_DIR

## 获取设置目录路径
func get_settings_directory() -> String:
	return SETTINGS_DIR

## 通过 chart_id/hash 查找 charts_index 条目（O(1)反向索引，未命中时回退到线性扫描）
## 磁盘侧规范解析器：chart 文档规范键 = folder_name；DB 打开时优先经 ChartDB.LookupChartKey 统一解析
## 清空谱面反向索引。所有重建 charts_index 的地方都要走它：
## 少清一个就会留下指向已删 folder 的陈旧映射，封面路径记忆还会停在旧结果上。
func _clear_chart_reverse_index() -> void:
	_chart_id_to_folder.clear()
	_hash_to_folder.clear()
	invalidate_cover_path_memo()

## 作废封面路径记忆 + 封面存在性记忆。
## 两者必须一起清：只清路径会留下「旧路径存在」的假象，`default_cover_if_missing`
## 于是把已删除的旧路径原样放行，CoverLoader 才报 `Cover file not found`。
## 所有「同一 hash 的封面路径可能变了」的操作都要调用：
##   - 删除谱面（目录消失，见 _delete_single_chart_files / remove_from_charts_index）
##   - 同 hash 重新索引到新目录（重下 / 导入 / 换存储根，见 refresh_chart_folders）
##   - 下载收尾登记新目录（见 register_chart_hash）
## 记忆的是**绝对路径**且按 id 全局存，不清就会在整个会话里一直返回旧目录的封面，
## 玩家看到的就是「封面文件明明已落盘，卡片却一直是默认图，重启游戏才正常」。
## 增量删除/重下都很少发生，整体清空的代价（下次绑定重新查一次 DB）可忽略。
func invalidate_cover_path_memo() -> void:
	_cover_path_memo.clear()
	_cover_exists_memo.clear()

## 按 hash 查找本地用户曲库中已有的谱面目录名。
## 下载前用它复用旧目录（目录名仅人类可读，旧版本命名可能与新规则不同，避免生成同 hash 重复目录）。
func find_local_chart_folder_by_hash(chart_hash: String) -> String:
	var low := chart_hash.strip_edges().to_lower()
	if low.is_empty():
		return ""
	var found := lookup_chart(low)
	if not found.is_empty():
		var folder_name := str(found.get("folder_name", ""))
		var meta: ChartMetadata = found["metadata"]
		if not folder_name.is_empty() and _dir_has_chart_files(meta.path, folder_name):
			return folder_name
	for base_dir in [CHARTS_DIR, DEFAULT_CHARTS_SRC]:
		var dir := DirAccess.open(base_dir)
		if dir == null:
			continue
		dir.list_dir_begin()
		var fn := dir.get_next()
		while fn != "":
			if dir.current_is_dir() and not is_reserved_chart_dir_name(fn):
				var fn_low := fn.to_lower()
				if (fn_low == low or fn_low.begins_with(low + "_")) \
						and _read_chart_info_hash(fn, base_dir) == low:
					dir.list_dir_end()
					return fn
			fn = dir.get_next()
		dir.list_dir_end()
	return ""

## 读取谱面目录 info.json（或旧版 {hash}.json）中的 hash，用于目录前缀命中后的二次校验
func _read_chart_info_hash(folder_name: String, base_dir: String = "") -> String:
	var chart_dir := (base_dir if not base_dir.is_empty() else CHARTS_DIR).path_join(folder_name)
	var json_path := chart_dir.path_join("info.json")
	if not FileAccess.file_exists(json_path):
		var prefix := folder_name.split("_")[0]
		var legacy_path := chart_dir.path_join(prefix + ".json")
		if not FileAccess.file_exists(legacy_path):
			return ""
		json_path = legacy_path
	var rf := FileAccess.open(json_path, FileAccess.READ)
	if rf == null:
		return ""
	var parsed: Variant = JSON.parse_string(rf.get_as_text())
	rf.close()
	if not parsed is Dictionary:
		return ""
	var d: Dictionary = parsed
	var h := str(d.get("hash", "")).strip_edges()
	if h.is_empty():
		h = str(d.get("file_hash", "")).strip_edges()
	return h.to_lower()

func lookup_chart(chart_id: String) -> Dictionary:
	# folder_name 直达（chart 文档 _id，与 C# LookupChartKey 别名漏斗第一项一致；
	# DelView 懒加载以 folder_name 作 key 收集/删除，需支持）
	if charts_index.has(chart_id):
		return {"folder_name": chart_id, "metadata": charts_index[chart_id]}
	if not _chart_id_to_folder.is_empty():
		if _chart_id_to_folder.has(chart_id):
			var fn: String = _chart_id_to_folder[chart_id]
			if charts_index.has(fn):
				return {"folder_name": fn, "metadata": charts_index[fn]}
		if _hash_to_folder.has(chart_id):
			var fn: String = _hash_to_folder[chart_id]
			if charts_index.has(fn):
				return {"folder_name": fn, "metadata": charts_index[fn]}
	# 回退到线性扫描（扁平化字段，不读 data 大块）
	# 直接遍历 dict（GDScript 迭代键不拷贝数组）；keys() 每次会分配 2000+ 元素的数组
	for folder_name in charts_index:
		var meta: ChartMetadata = charts_index[folder_name]
		if meta.id == chart_id:
			return {"folder_name": folder_name, "metadata": meta}
		if meta.midi_id == chart_id or meta.file_hash == chart_id or meta.hash == chart_id:
			return {"folder_name": folder_name, "metadata": meta}
	return {}

## 判断谱面是否存在于磁盘扫描结果中（按 id/file_hash/midi_id/hash 任一别名）
## 供收藏夹校验等不依赖 DB 的存在性判断使用：DB 不可用时（如 charts.ldb 被占用），
## 磁盘扫描的 charts_index 是唯一可靠的数据源，避免误删收藏引用
func chart_exists_on_disk(chart_id: String) -> bool:
	if chart_id.is_empty():
		return false
	return not lookup_chart(chart_id).is_empty()

## 从 chart_id 反向查询对应的曲包文件夹路径
## 参数: chart_id - MidiData 中的 id 字段或 file_hash 字段
## 返回: user://files/Charts/[folder_name]/ 或空字符串（未找到）
func get_chart_folder_path(chart_id: String) -> String:
	# 事先检查 charts_index 是否已初始化
	if charts_index.is_empty():
		GLogger.warning("定位谱面文件夹失败: charts_index 为空 chart_id=%s" % chart_id, "FileSystemManager")
		return ""
	
	var result = lookup_chart(chart_id)
	if not result.is_empty():
		var path: String = result["metadata"].path
		if not path.is_empty():
			return path
	GLogger.warning("未找到谱面文件夹路径: chart_id=%s" % chart_id, "FileSystemManager")
	return ""

## 验证文件是否为有效的音频文件
## 参数: file_path - 文件路径
## 返回: bool - 是否是有效的音频文件
func is_valid_audio_file(file_path: String) -> bool:
	# 检查文件是否存在
	if not FileAccess.file_exists(file_path):
		return false
	
	# 检查文件是否不是空文件
	var file = FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		GLogger.warning("无法读取音频文件: %s (err=%d)" % [file_path, FileAccess.get_open_error()], "FileSystemManager")
		return false
	
	var file_size = file.get_length()
	file.close()
	
	# 检查文件大小（小于1KB的文件不是有效的音频）
	if file_size < 1024:
		return false
	
	# 检查文件扩展名
	var valid_extensions = ["ogg", "mp3", "wav", "flac"]
	var file_ext = file_path.get_extension().to_lower()
	return valid_extensions.has(file_ext)

## 下载收尾即时登记谱面 hash → 目录映射。
## 缓存快速路径下新增目录由后台校验协程异步扫描，resources_ready 发出时
## _hash_to_folder 可能还没有该 hash，ResourceManager.get_download_state() 的自愈
## 逻辑会据此把刚落盘的 DOWNLOADED 误判成 NOT_DOWNLOADED。文件已写入就先登记；
## 后台校验稍后全量重建反向索引，结果一致（多对一映射，额外 key 无害）。
func register_chart_hash(chart_hash: String, folder_name: String) -> void:
	var hash_key := chart_hash.strip_edges().to_lower()
	if hash_key.is_empty() or folder_name.is_empty():
		return
	var previous := str(_hash_to_folder.get(hash_key, ""))
	_hash_to_folder[hash_key] = folder_name
	# 同一 hash 换了目录（删除后重下 / 重新导入）：封面路径记忆还停在旧目录上，
	# 必须作废，否则本会话内封面一直解析到已删除的路径（2026-12-07 实测事故）
	if not previous.is_empty() and previous != folder_name:
		invalidate_cover_path_memo()

## 重新扫描资源（热重载）
## 协程：内部 await _scan_all_resources()，调用方需 await 此函数
func rescan_resources() -> void:
	GLogger.info("开始重新扫描资源", "FileSystemManager")
	clear_cover_cache()
	await _scan_all_resources()

## 存储根热切换后重建目录与全部索引
## 与 initialize_directory_structure 的差别：允许在已初始化状态下重跑，且强制全量扫描
## （索引与 DB 投影里的绝对路径全部指向旧根，只有全量扫描才能重建）
func reinitialize_after_storage_change() -> void:
	await await_busy_done()
	clear_cover_cache()
	resources_scanned = false
	force_full_rescan = true
	# 新根可能缺少个别空目录（迁移只复制已存在的目录），补齐后再扫描
	for dir_path in [CHARTS_DIR, SKINS_DIR, PARTICLES_DIR, SOUNDFONT_DIR,
			BACKGROUND_DIR, LOGS_DIR, SETTINGS_DIR]:
		_ensure_directory_exists(dir_path)
	# 换根后新根上没有任何标记（迁移复制会跳过 "." 开头的隐藏条目），必须重立一次
	_ensure_media_scanner_guard(false)
	await _scan_all_resources()

## 重置内置资源：重新复制默认皮肤、背景图到 user:// 目录；内置谱面直接读取 res://，无需复制
func reload_default_resources() -> void:
	GLogger.info("开始重载内置资源", "FileSystemManager")
	await await_busy_done()

	# 强制覆盖会重新落一大批封面/背景图；标记缺失时先补上，否则它们会出现在系统相册里
	_ensure_media_scanner_guard()
	clear_cover_cache()

	# 顶部细条进度：复制阶段按各来源实际项目数推进
	var skins_total := _count_files_recursive(SkinManager.DEFAULT_SKINS_SRC)
	var bg_total := _count_directory_files(DEFAULT_BACKGROUND_SRC, "jpg,jpeg,png,webp")
	var copy_total := maxi(skins_total + bg_total, 1)
	var progress_state := {"done": 0}
	var copy_progress := func(count: int) -> void:
		progress_state["done"] += count
		_task_progress_set(int(progress_state["done"]))
	_task_progress_begin(copy_total)

	# 复制默认皮肤（强制）
	GLogger.info("复制默认皮肤", "FileSystemManager")
	await _copy_directory_recursive_async(SkinManager.DEFAULT_SKINS_SRC, SKINS_DIR, copy_progress)

	# 复制默认背景图（强制）
	GLogger.info("复制默认背景图", "FileSystemManager")
	await _copy_directory_contents_async(DEFAULT_BACKGROUND_SRC, BACKGROUND_DIR, "jpg,jpeg,png,webp", copy_progress)
	_task_progress_end()

	# 强制全量扫描，确保覆盖后的内置文件被重新读入；扫描进度沿用顶部细条
	force_full_rescan = true
	await _scan_all_resources(false)

	GLogger.info("内置资源重载完成", "FileSystemManager")

## 验证谱面完整性
func validate_chart(chart_id: String) -> bool:
	if not charts_index.has(chart_id):
		return false
	
	var metadata: ChartMetadata = charts_index[chart_id]
	return metadata.is_complete

## 获取谱面路径
func get_chart_path(chart_id: String) -> String:
	if not charts_index.has(chart_id):
		return ""
	
	var metadata: ChartMetadata = charts_index[chart_id]
	return metadata.path

## 封面路径兜底：为空或 user:// 文件不存在 → 返回默认封面路径（与 load_cover_with_cache 回退一致）
## Album/Song 列表项（DB 直查 cover_path）与 _cover_path_from_chart 共用
func default_cover_if_missing(path: String) -> String:
	if path.is_empty():
		return DEFAULT_COVER_PATH
	# res:// 内置资源不需要 stat；其余路径（user:// 封面）走一次带记忆的存在性检查
	if path.begins_with("res://"):
		return path
	var memo: Variant = _cover_exists_memo.get(path)
	if memo != null:
		return memo
	var resolved := DEFAULT_COVER_PATH if not FileAccess.file_exists(path) else path
	_cover_exists_memo[path] = resolved
	return resolved

## 在线刷新下载新封面后，把本地封面路径写回内存索引与 ChartDB，并作废封面路径/纹理缓存。
## 返回是否成功；失败记录错误不静默。
func update_chart_cover_path(chart_id: String, cover_path: String) -> bool:
	if chart_id.is_empty() or cover_path.is_empty():
		GLogger.error("更新谱面封面路径失败: chart_id 或 cover_path 为空 (chart_id=%s)" % chart_id, "FileSystemManager")
		return false
	var found := lookup_chart(chart_id)
	if found.is_empty():
		GLogger.error("更新谱面封面路径失败: 找不到谱面 %s" % chart_id, "FileSystemManager")
		return false
	var folder_name := str(found.get("folder_name", ""))
	var meta: ChartMetadata = found["metadata"]
	meta.cover_path = cover_path
	if ChartDB.IsOpen():
		ChartDB.UpdateChartInfo(folder_name, {"cover_path": cover_path}, 0)
	else:
		GLogger.warning("封面路径只更新内存索引，未写入 DB: ChartDB 未打开 folder=%s" % folder_name, "FileSystemManager")
	invalidate_cover_path_memo()
	clear_cover_cache()
	return true

## 封面查询公共实现：优先 DB 直查（ChartDB.GetCoverPath 会优先中央目录的已导入压缩纹理），
## 回退内存 charts_index。未命中或为空返回默认封面路径；user:// 路径校验文件存在性
func _cover_path_from_chart(file_hash: String, midi_id: String) -> String:
	# 优先问 DB：中央目录 res://Resources/Covers/{coverHash} 的封面是已导入的压缩纹理，
	# 加载免运行时解码、显存更小；只有中央封面不存在时 DB 才回退曲包内 user:// cover.jpg。
	# 结果由 _cover_path_memo 记住，每个谱面只走一次 DB。
	var db_key := file_hash if not file_hash.is_empty() else midi_id
	if not db_key.is_empty():
		var db_path := str(ChartDB.GetCoverPath(db_key))
		if not db_path.is_empty():
			return default_cover_if_missing(db_path)
	# DB 未打开/未命中：回退内存索引
	var result = lookup_chart(file_hash)
	if result.is_empty():
		result = lookup_chart(midi_id)
	if not result.is_empty():
		return default_cover_if_missing(result["metadata"].cover_path)
	return default_cover_if_missing("")

## 按 file_hash / midi_id 查询封面文件路径（不读盘，主线程调用，供异步加载器使用）
## 与 get_cover_path_by_midiData 行为一致，供轻量投影列表项（无 MidiData 对象）使用
func get_cover_path_by_ids(file_hash: String, midi_id: String) -> String:
	# 列表滚动时同一批 id 会被反复问（每次卡片绑定一次），而反向索引未命中会退化成
	# charts_index 全表扫描 —— 实测 4ms/次 × 48 张卡就是一次转场卡顿，必须记住结果。
	var memo_key := file_hash + "\u0001" + midi_id
	var hit: Variant = _cover_path_memo.get(memo_key)
	if hit != null:
		return hit
	var path := _cover_path_from_chart(file_hash, midi_id)
	_cover_path_memo[memo_key] = path
	return path

## 按 file_hash / midi_id 加载封面 Texture2D（同步，走 load_cover_with_cache）
func get_cover_by_ids(file_hash: String, midi_id: String) -> Texture2D:
	return load_cover_with_cache(_cover_path_from_chart(file_hash, midi_id))

func get_cover_by_midiData(midi: MidiData) -> Texture2D:
	if not midi:
		return load_cover_with_cache(DEFAULT_COVER_PATH)
	return get_cover_by_ids(midi.file_hash, midi.id)

## 查询封面文件路径（不读盘，主线程调用，供异步加载器使用）
## 返回 path 字符串：命中返回 metadata.cover_path，未命中或为空返回默认封面路径
## 与 load_cover_with_cache 的回退行为一致：user:// 文件不存在时回退到默认封面
## 避免异步加载器读到 null 后无回退逻辑导致封面空白
func get_cover_path_by_midiData(midi: MidiData) -> String:
	if not midi:
		return DEFAULT_COVER_PATH
	return get_cover_path_by_ids(midi.file_hash, midi.id)

## 主线程查 LRU 缓存，命中返回 Texture 并刷新使用顺序，未命中返回 null
## 供 CoverListItemBase 在入队异步加载前先查缓存
func get_cached_cover_texture(path: String) -> Texture2D:
	if not _cover_texture_cache.has(path):
		return null
	var cached: Texture2D = _cover_texture_cache[path]
	# LRU 触碰：erase + 重插移到队尾（Dictionary 保持插入序，队首即最久未用）
	_cover_texture_cache.erase(path)
	_cover_texture_cache[path] = cached
	return cached

## 主线程写入 LRU 缓存（供 CoverLoader 回调调用），超出上限淘汰队首（最久未用）
func _cache_cover_texture(path: String, tex: Texture2D) -> void:
	if tex == null:
		return
	if _cover_texture_cache.has(path):
		_cover_texture_cache.erase(path)
	_cover_texture_cache[path] = tex
	while _cover_texture_cache.size() > COVER_TEXTURE_CACHE_MAX:
		_cover_texture_cache.erase(_cover_texture_cache.keys()[0])

## 带缓存的封面纹理加载（同步）
func load_cover_with_cache(path: String) -> Texture2D:
	var cached := get_cached_cover_texture(path)
	if cached:
		return cached

	var texture: Texture2D = null
	# 区分 res:// 和 user:// 路径
	if path.begins_with("res://"):
		texture = load(path)
	else:
		if not FileAccess.file_exists(path):
			GLogger.warning("封面文件不存在，回退默认封面: %s" % path, "FileSystemManager")
			return load_cover_with_cache(DEFAULT_COVER_PATH)
		var image := ImageUtil.load_image_file(path)
		if image:
			texture = ImageUtil.create_display_texture(image)
		else:
			GLogger.warning("封面图片加载失败，回退默认封面: %s" % path, "FileSystemManager")
			return load_cover_with_cache(DEFAULT_COVER_PATH)

	if texture:
		_cache_cover_texture(path, texture)
	return texture

## 清除封面纹理缓存（封面文件更新后调用）
## keep_path：保留该路径的纹理不淘汰。后台内存回收（Core/MemoryGC.gd）传
## "当前播放曲的封面"——播放页正展示着它，清了回前台就要重解码；且 LRU 本身
## 已有容量上限（COVER_TEXTURE_CACHE_MAX），后台清缓存只为腾内存，没有必要
## 把正在播放的这首也搭上。其余调用方（删谱面/重扫）不传，整表清空。
func clear_cover_cache(keep_path: String = "") -> void:
	if not keep_path.is_empty() and _cover_texture_cache.has(keep_path):
		var kept: Texture2D = _cover_texture_cache[keep_path]
		_cover_texture_cache.clear()
		_cover_texture_cache[keep_path] = kept
		# 去重键一并保留：丢掉后同一封面的另一路径会再缓存一份纹理（同内容两份 GPU 纹理）
		for h in _cover_hash_to_path.keys():
			if _cover_hash_to_path[h] != keep_path:
				_cover_hash_to_path.erase(h)
		return
	_cover_texture_cache.clear()
	_cover_hash_to_path.clear()

## 返回稳定的封面缓存键路径：同一 coverHash 的封面内容必然一致，
## 复用首个解析到的真实路径作为缓存键，实现跨歌曲封面去重（同 hash 只读入一份 Texture）
## cover_hash 为空时无法去重，直接返回原路径。
## 默认封面不是该 coverHash 的真实内容，不能写入共享映射，否则会让同 hash 的所有项都退回默认封面。
func canonicalize_cover_key(real_path: String, cover_hash: String) -> String:
	if cover_hash.is_empty():
		return real_path
	var real_exists := real_path != DEFAULT_COVER_PATH and _cover_path_exists(real_path)
	if _cover_hash_to_path.has(cover_hash):
		var cached := str(_cover_hash_to_path[cover_hash])
		if cached != DEFAULT_COVER_PATH and _cover_path_exists(cached):
			return cached
		if real_exists:
			_cover_hash_to_path[cover_hash] = real_path
			return real_path
		return real_path
	if real_exists:
		_cover_hash_to_path[cover_hash] = real_path
	return real_path

## 获取指定chart ID对应的JSON文件完整路径
## 参数: chart_id - MidiData中的id字段或file_hash字段
## 返回: user://files/Charts/[folder_name]/[chart_id].json
func get_chart_json_path(chart_id: String) -> String:
	var result = lookup_chart(chart_id)
	if not result.is_empty():
		var meta: ChartMetadata = result["metadata"]
		# 优先使用已缓存的json_path
		var cached_json_path = meta.json_path
		if not cached_json_path.is_empty():
			return cached_json_path
		var chart_path = meta.path
		if not chart_path.is_empty():
			# 优先标准命名 info.json，旧命名 {id}.json 回退
			var info_path := chart_path.path_join("info.json")
			if FileAccess.file_exists(info_path):
				return info_path
			return chart_path.path_join(meta.id + ".json")
	GLogger.warning("未找到谱面 JSON 路径: chart_id=%s (charts_index 共 %d 条)" % [chart_id, charts_index.size()], "FileSystemManager")
	return ""

## 删除单个文件
## 参数: absolute_path - 文件绝对路径（user:// 路径或系统路径均可）
## 返回: 是否成功删除
func delete_file(absolute_path: String) -> bool:
	if absolute_path.is_empty():
		GLogger.warning("删除文件失败: 路径为空", "FileSystemManager")
		return false
	if absolute_path.begins_with("res://"):
		GLogger.warning("删除文件失败: 拒绝删除只读内置资源 %s" % absolute_path, "FileSystemManager")
		return false
	if not FileAccess.file_exists(absolute_path):
		GLogger.warning("删除文件失败: 文件不存在 %s" % absolute_path, "FileSystemManager")
		return false
	var err = DirAccess.remove_absolute(absolute_path)
	if err != OK:
		GLogger.error("删除文件失败: %s (err=%d)" % [absolute_path, err], "FileSystemManager")
		return false
	GLogger.info("已删除文件: %s" % absolute_path, "FileSystemManager")
	return true

## 递归删除整个目录及其所有内容
## 参数: absolute_path - 目录绝对路径
## 返回: 是否成功删除
func delete_directory_recursive(absolute_path: String) -> bool:
	if absolute_path.is_empty():
		GLogger.warning("删除目录失败: 路径为空", "FileSystemManager")
		return false
	if absolute_path.begins_with("res://"):
		GLogger.warning("删除目录失败: 拒绝删除只读内置目录 %s" % absolute_path, "FileSystemManager")
		return false

	# 手动递归删除（不再依赖外部 rm 命令，避免平台/权限依赖；
	# 若 Android 上出现删除大目录卡顿，另行评估 DirAccess 批量删除方案）
	var dir = DirAccess.open(absolute_path)
	if dir == null:
		if not DirAccess.dir_exists_absolute(absolute_path):
			GLogger.debug("目录已不存在: %s" % absolute_path, "FileSystemManager")
			return true
		GLogger.warning("删除目录失败: 无法打开目录 %s (err=%d)" % [absolute_path, DirAccess.get_open_error()], "FileSystemManager")
		return false

	var failed_count := 0
	dir.list_dir_begin()
	var entry_name = dir.get_next()
	while entry_name != "":
		if entry_name != "." and entry_name != "..":
			var full_path = absolute_path.path_join(entry_name)
			if dir.current_is_dir():
				delete_directory_recursive(full_path)
			else:
				var err_f := DirAccess.remove_absolute(full_path)
				if err_f != OK:
					GLogger.warning("删除目录时移除文件失败: %s (err=%d)" % [full_path, err_f], "FileSystemManager")
					failed_count += 1
		entry_name = dir.get_next()
	dir.list_dir_end()

	var err = DirAccess.remove_absolute(absolute_path)
	if err != OK:
		if failed_count > 0:
			GLogger.warning("删除目录未完成: %s（%d 个文件未删除, err=%d）" % [absolute_path, failed_count, err], "FileSystemManager")
		else:
			GLogger.error("删除目录失败: %s (err=%d)" % [absolute_path, err], "FileSystemManager")
		return false
	GLogger.info("已删除目录: %s" % absolute_path, "FileSystemManager")
	return true

## 从 charts_index 中移除指定 chart_id 对应的条目
## 参数: chart_id - MidiData 中的 file_hash 或 id
func remove_from_charts_index(chart_id: String) -> void:
	var result = lookup_chart(chart_id)
	if not result.is_empty():
		var folder_name: String = result["folder_name"]
		var meta: ChartMetadata = result["metadata"]
		charts_index.erase(folder_name)
		# 同步清理反向索引；仅清理仍指向该目录的映射，并回指到同 hash 的其它副本
		if not meta.id.is_empty() and str(_chart_id_to_folder.get(meta.id, "")) == folder_name:
			_chart_id_to_folder.erase(meta.id)
			_repoint_chart_id_after_remove(meta.id, folder_name)
		for hk in [meta.hash, meta.file_hash]:
			var hash_key := str(hk)
			if hash_key.is_empty():
				continue
			if str(_hash_to_folder.get(hash_key, "")) == folder_name:
				_hash_to_folder.erase(hash_key)
				_repoint_hash_after_remove(hash_key, folder_name)
		# 封面路径记忆按 id 全局存，删一条就要整体作废（见 invalidate_cover_path_memo）
		invalidate_cover_path_memo()
		GLogger.info("已从索引移除谱面: %s (folder=%s)" % [chart_id, folder_name], "FileSystemManager")
		return
	GLogger.warning("从索引移除谱面失败: 未找到 chart_id=%s" % chart_id, "FileSystemManager")
## 在目录中查找匹配通配符模式（如 "*.mp3"）的所有文件名
## 返回文件名列表（非完整路径）
func find_files_in_dir(dir_path: String, pattern: String) -> PackedStringArray:
	var result: PackedStringArray = []
	if dir_path.is_empty():
		return result
	var d := DirAccess.open(dir_path)
	if d == null:
		GLogger.warning("打开目录失败: %s (err=%d)" % [dir_path, DirAccess.get_open_error()], "FileSystemManager")
		return result
	var ext := pattern.replace("*.", ".")
	d.list_dir_begin()
	var fn := d.get_next()
	while fn != "":
		if fn.ends_with(ext) and not d.current_is_dir():
			result.append(fn)
		fn = d.get_next()
	d.list_dir_end()
	return result

# ============================================================
# 统一删除函数（文件 + 索引同步清理）
# ============================================================

## 删除谱面及其全部关联资源，并同步清理所有相关索引
## 返回: 是否成功
func delete_chart(chart_id: String) -> bool:
	var info := _delete_single_chart_files(chart_id)
	if info.is_empty():
		return false
	# 同步移除 DB 中的 chart（含 chart_runtime + 聚合重算），修复原删除残留缓存的洞
	# 用 folder_name 而非 meta.id/hash 定位：同 hash 可能有多份同名 MIDI 目录，避免误删另一条记录
	if ChartDB.IsOpen():
		ChartDB.RemoveChart(info["folder_name"])
	clear_cover_cache()
	invalidate_cover_path_memo()
	GLogger.info("已删除谱面: %s (folder=%s)" % [chart_id, info["folder_name"]], "FileSystemManager")
	return true

## 批量删除谱面（DelView 批量删除用）：逐条删目录 + 清内存索引，最后一次性写 DB
## （单锁 + 单次 RebuildAlbumsSongs，替代逐条 RemoveChart 的 N 次全量聚合重建）
## 每 3 条让一帧，避免大批量删除时主线程长时间无响应
## 返回: 成功删除的 chart_id 数组
func delete_charts_batch(chart_ids: Array) -> Array:
	var removed: Array = []
	var db_keys: Array = []
	var folders: Array = []
	var i := 0
	_task_progress_begin(chart_ids.size())
	for chart_id in chart_ids:
		# 音频速查库的删除攒到最后一次性提交（见 _delete_single_chart_files 的 persist_audio）
		var info := _delete_single_chart_files(chart_id, false)
		if not info.is_empty():
			removed.append(chart_id)
			db_keys.append(info["folder_name"])
			folders.append(info["folder_name"])
		i += 1
		_task_progress_set(i)
		if i % 3 == 0:
			await get_tree().process_frame
	if ChartDB.IsOpen() and not db_keys.is_empty():
		ChartDB.RemoveAudioFiles(folders)
		ChartDB.RemoveCharts(db_keys)
	clear_cover_cache()
	invalidate_cover_path_memo()
	_task_progress_end()
	GLogger.info("批量删除谱面完成: %d 个" % removed.size(), "FileSystemManager")
	return removed

## 删除单个谱面的文件目录 + 清内存索引（不触碰 DB；DB 由调用方单次/批量提交）
## persist_audio=false 时连音频速查库也不逐条落库，交给批量删除收尾时一次性提交
## （每首一次 LiteDB 事务 = 一次 fsync，几百首时是删除卡顿的主要来源）
## 返回: {"folder_name", "meta"}；未找到或删除失败返回空字典
func _delete_single_chart_files(chart_id: String, persist_audio: bool = true) -> Dictionary:
	var result = lookup_chart(chart_id)
	if result.is_empty():
		GLogger.warning("删除谱面失败: 未找到谱面 %s" % chart_id, "FileSystemManager")
		return {}

	var folder_name: String = result["folder_name"]
	var meta: ChartMetadata = result["metadata"]
	if meta.path.begins_with("res://"):
		GLogger.warning("删除谱面失败: 内置谱面只读 %s" % chart_id, "FileSystemManager")
		return {}
	var folder_path := meta.path if not meta.path.is_empty() else CHARTS_DIR.path_join(folder_name)

	# 删除前释放播放器对该谱面人声的占用：Windows 上被 miniaudio decoder 打开中的
	# vocal.* 无法删除（DirAccess.remove 直接失败），曾导致"删除曲包失败"且目录删一半、
	# 索引清一半的残局，重开该谱面必崩（2026-10-24 实测，见 _release_vocal_lock）。
	release_vocal_lock(chart_id)

	# 先删目录：失败则整体保持原状（索引/DB 均未动），用户重试即可。
	# 【历史坑】旧实现先清索引再删目录，删除失败会留下"索引已清、目录半残"的不一致：
	# charts_index 仍持该曲（erase 在删除之后），但音频索引/DB 已清、盘中只剩删不掉的
	# vocal.* → 重开谱面 midi 解析不到 → transport 硬报错。
	if not delete_directory_recursive(folder_path):
		return {}

	# 目录删除成功，再清音频索引 + DB 速查库（该谱面的音频条目随目录一起消失）
	# 从 audio_files_index 中移除关联的音频条目（条目 chart_id 为目录 hash 前缀）
	var chart_hash_prefix := folder_name.split("_")[0]
	for i in range(audio_files_index.size() - 1, -1, -1):
		var entry_chart_id := str(audio_files_index[i].get("chart_id", ""))
		if entry_chart_id == chart_id or entry_chart_id == chart_hash_prefix:
			audio_files_index.remove_at(i)
	# 人声速查索引 + DB 速查库同步（该谱面的音频条目随目录一起消失）
	vocal_files_index.erase(folder_name)
	for i in range(_audio_file_entries.size() - 1, -1, -1):
		if _audio_file_entries[i].get("folder_name", "") == folder_name:
			_audio_file_entries.remove_at(i)
	if ChartDB.IsOpen() and persist_audio:
		ChartDB.RemoveAudioFiles([folder_name])

	# 从 charts_index 移除；哈希映射仅在仍指向被删目录时才清理，并尝试指向同 hash 的剩余目录
	if str(_chart_id_to_folder.get(meta.id, "")) == folder_name:
		_chart_id_to_folder.erase(meta.id)
		_repoint_chart_id_after_remove(meta.id, folder_name)
	charts_index.erase(folder_name)
	for hk in [meta.hash, meta.file_hash]:
		var hash_key := str(hk)
		if hash_key.is_empty():
			continue
		if str(_hash_to_folder.get(hash_key, "")) == folder_name:
			_hash_to_folder.erase(hash_key)
			_repoint_hash_after_remove(hash_key, folder_name)
	# 封面路径记忆必须在这里清：delete_chart 走的是本函数（不是 _remove_chart_index），
	# 目录已经删掉而记忆还留着旧绝对路径 —— 2026-12-07 的「删除重下后封面一直默认图、
	# 重启游戏才恢复」就是这个洞：_cover_exists_memo 还认为旧 cover.jpg 存在，
	# default_cover_if_missing 于是把已删路径原样放行。
	invalidate_cover_path_memo()
	return {"folder_name": folder_name, "meta": meta}

## 删除目录后把哈希反向索引指向同 hash 的剩余目录（同 hash 存在多份时避免被误判为未下载）
func _repoint_hash_after_remove(hash_key: String, removed_folder: String) -> void:
	for fn in charts_index:
		if fn == removed_folder:
			continue
		var m: ChartMetadata = charts_index[fn]
		if m.hash == hash_key or m.file_hash == hash_key or m.midi_id == hash_key:
			_hash_to_folder[hash_key] = fn
			return

## 删除目录后把 chart id 反向索引指向同 id 的剩余目录
func _repoint_chart_id_after_remove(chart_id: String, removed_folder: String) -> void:
	for fn in charts_index:
		if fn == removed_folder:
			continue
		var m: ChartMetadata = charts_index[fn]
		if m.id == chart_id:
			_chart_id_to_folder[chart_id] = fn
			return

## 公开：删除谱面/人声文件前调用，释放播放器对目标谱面人声的文件占用。
## chart_id 接受 lookup_chart 同款语义（folder_name / id / midi_id / file_hash / hash）。
## 无匹配（播放器没在播这首、或根本没播）时零动作。
func release_vocal_lock(chart_id: String) -> void:
	if chart_id.is_empty():
		return
	var keys: Array = [chart_id]
	var result = lookup_chart(chart_id)
	if not result.is_empty():
		var meta: ChartMetadata = result["metadata"]
		for k in [result["folder_name"], meta.id, meta.midi_id, meta.hash, meta.file_hash]:
			var ks := str(k)
			if not ks.is_empty() and not keys.has(ks):
				keys.append(ks)
	_release_vocal_lock(keys)

## 释放播放器对当前曲人声的占用（停播 + 卸载原生 decoder）。
## 【为什么必须停播+卸载】人声走 miniaudio 流式解码，decoder 在整个播放期间持有
## vocal.* 的文件句柄；Windows 上打开中的文件删不掉（DirAccess.remove 返回非 OK）。
## 只 unload_vocal 不停播会留下"MIDI 从内存缓存继续渲染、文件却已不在"的定时炸弹
## （循环/seek 时会再炸），所以删除当前曲时停播是正确语义。
## chart_keys：待删谱面的所有可能键（folder_name/id/hash/file_hash），与播放器
## 当前曲（get_current_key，规范键=folder_name）比对，命中才动作。
func _release_vocal_lock(chart_keys: Array) -> void:
	if chart_keys.is_empty():
		return
	if not MeltySynth.has_method("get_current_key"):
		return
	var current_key: String = str(MeltySynth.get_current_key())
	if current_key.is_empty() or not chart_keys.has(current_key):
		return
	if MeltySynth.has_method("stop_transport"):
		MeltySynth.stop_transport()
	if MeltySynth.has_method("unload_vocal"):
		MeltySynth.unload_vocal()
	GLogger.info("删除前已释放播放器人声占用: %s" % current_key, "FileSystemManager")

## 删除音频文件，并从 audio_files_index 移除；同步清理引用该文件的 MidiData 人声配置
func delete_audio(file_path: String) -> bool:
	if file_path.begins_with("res://"):
		GLogger.warning("删除音频失败: 拒绝删除只读内置音频 %s" % file_path, "FileSystemManager")
		return false
	# 先只读解析引用关系（folder + chart_id），用于删文件前释放播放锁——
	# 人声正在播放时 Windows 上文件删不掉（err 1），必须先让播放器卸载 decoder。
	var affected_chart_ids: Array[String] = []
	var affected_folders: Array = []
	for e in audio_files_index:
		if e.get("path", "") == file_path:
			var chart_id := str(e.get("chart_id", ""))
			if not chart_id.is_empty() and not affected_chart_ids.has(chart_id):
				affected_chart_ids.append(chart_id)
	for e in _audio_file_entries:
		if e.get("path", "") == file_path:
			var fn := str(e.get("folder_name", ""))
			if not fn.is_empty() and not affected_folders.has(fn):
				affected_folders.append(fn)
	var lock_keys: Array = affected_folders.duplicate()
	for cid: String in affected_chart_ids:
		if not lock_keys.has(cid):
			lock_keys.append(cid)
	_release_vocal_lock(lock_keys)

	# 先删文件：失败则索引原样保留（与 _delete_single_chart_files 同序：先盘后索引）
	if not delete_file(file_path):
		return false
	for i in range(audio_files_index.size() - 1, -1, -1):
		if audio_files_index[i].get("path", "") == file_path:
			audio_files_index.remove_at(i)
	# 人声速查索引 / 落库条目 / DB 速查库同步移除该音频
	for i in range(_audio_file_entries.size() - 1, -1, -1):
		if _audio_file_entries[i].get("path", "") == file_path:
			_audio_file_entries.remove_at(i)
	for fn: String in affected_folders:
		if vocal_files_index.get(fn, "") == file_path:
			# 该谱面还有其它音频（旧命名多格式）则改指其一，否则移除
			var next_path := ""
			for e in _audio_file_entries:
				if str(e.get("folder_name", "")) == fn:
					next_path = str(e.get("path", ""))
					break
			if next_path.is_empty():
				vocal_files_index.erase(fn)
			else:
				vocal_files_index[fn] = next_path
	if ChartDB.IsOpen():
		ChartDB.RemoveAudioFileByPath(file_path)
	_clear_vocal_config_for_deleted_audio(file_path, affected_chart_ids)
	return true

## 音频文件删除后，清空引用它的 MidiData 人声路径/开关并写回 chart_runtime
func _clear_vocal_config_for_deleted_audio(file_path: String, chart_ids: Array[String]) -> void:
	if chart_ids.is_empty():
		return
	for chart_id in chart_ids:
		var midi = DataMGR.get_midi_by_id(chart_id)
		if midi == null:
			GLogger.warning("已删音频找不到对应 MIDI 数据，无法清理人声配置: %s (chart=%s)" % [file_path, chart_id], "FileSystemManager")
			continue
		if midi.vocal_file_path != file_path:
			continue
		midi.vocal_file_path = ""
		midi.vocal_enabled = false
		if MidiCore.UpdateConfig(chart_id, midi.export_runtime_config()):
			GLogger.info("已清除谱面 %s 的人声配置（音频已删除）: %s" % [chart_id, file_path], "FileSystemManager")
		else:
			GLogger.warning("清除谱面人声配置失败: chart=%s" % chart_id, "FileSystemManager")

## 删除 SF2 音源文件，并从 soundfonts_index 移除
func delete_soundfont(file_path: String) -> bool:
	if not delete_file(file_path):
		return false
	for sf_name in soundfonts_index.keys():
		if soundfonts_index[sf_name].get("path", "") == file_path:
			soundfonts_index.erase(sf_name)
			break
	return true

## 删除背景图片文件，并从 backgrounds_index 移除
func delete_background(file_path: String) -> bool:
	if not delete_file(file_path):
		return false
	for bg_name in backgrounds_index.keys():
		if backgrounds_index[bg_name] == file_path:
			backgrounds_index.erase(bg_name)
			break
	return true
