## 数据管理器
## 负责歌曲数据的惰性水合缓存与查询（数据唯一源 = ChartDb LiteDB）
## 启动不再构造全部 MidiData；视图需要时经 _ensure_midi 按需水合
extends Node

class_name DataManager

## 所有MIDI谱面数据 (folder_name -> MidiData) —— 惰性水合缓存
## 规范键 = ChartDb 的主键（folder_name），经 LookupChartKey 统一解析别名
var midis: Dictionary[String, MidiData] = {}

## 被 MemoryGC 移出水合缓存、但仍可能被会话/异步任务临时持有的 MidiData 弱引用
## （chart_key -> WeakRef）。长期持有者应只存键名、按需经 _ensure_midi 取回；
## 这里兜底保证异步期间若缓存被回收，重新水合仍复用同一实例，避免同一谱面出现两份对象。
## 无引用的实例可被正常回收。
var _midi_weak: Dictionary[String, WeakRef] = {}

## MidiData → 缓存查找键（规范键优先，退回 id）
static func key_of(midi: MidiData) -> String:
	if midi == null:
		return ""
	return midi.chart_key if not midi.chart_key.is_empty() else midi.id

## 取当前已知的 MidiData（水合缓存优先；否则探测弱引用表里仍存活的实例，不触发水合）
func peek_midi(chart_key: String) -> MidiData:
	if midis.has(chart_key):
		return midis[chart_key]
	if _midi_weak.has(chart_key):
		var weak: WeakRef = _midi_weak[chart_key]
		var parked: Variant = weak.get_ref()
		if parked is MidiData:
			return parked
		_midi_weak.erase(chart_key)
	return null

## 所有存活 MidiData 的缓存键（水合缓存 + 弱引用表中仍被会话/异步任务持有的实例）
func get_live_midi_keys() -> Array[String]:
	var keys: Array[String] = []
	var seen: Dictionary = {}
	for key in midis:
		var midi: MidiData = midis[key]
		if midi == null:
			continue
		var id := midi.get_instance_id()
		if not seen.has(id):
			seen[id] = true
			keys.append(key)
	for key in _midi_weak:
		var weak: WeakRef = _midi_weak[key]
		var parked: Variant = weak.get_ref()
		if parked is MidiData:
			var id := (parked as MidiData).get_instance_id()
			if not seen.has(id):
				seen[id] = true
				keys.append(key)
	return keys

## 数据加载状态 (初始为True防止还没启动就被读取)
var is_loading: bool = true
## 待重载标志：charts 缓存校验发现变化但当前正在加载，标记待重载
## 当前加载完成后检查此标志，若为 true 则重新加载
var _pending_reload: bool = false

## 加载完成信号
signal data_loaded

func _ready() -> void:
	add_to_group("singleton")
	# 监听 charts 缓存后台校验完成信号
	# 启动时 FileSystemManager 先从缓存恢复 charts_index 让用户立即操作
	# 后台校验若发现变化（新增/删除/修改文件夹），清空水合缓存重新加载并 emit data_loaded
	# 这样 UI 通过已监听的 data_loaded 信号自动刷新，无需额外耦合
	EvtBus.charts_cache_validated.connect(_on_charts_cache_validated)

## charts 缓存校验完成回调
## changed=true 表示发现了新增/删除/修改的文件夹，需清空水合缓存并重新加载
## changed=false 表示缓存完全有效，无需重建
func _on_charts_cache_validated(changed: bool) -> void:
	if not changed:
		return
	# 如果当前正在加载（基于缓存数据的第一次加载），标记待重载
	# 当前加载完成后会检查此标志并重新加载
	if is_loading:
		GLogger.info("缓存校验发现变化但数据正在加载，标记待重载", "DataManager")
		_pending_reload = true
		return
	GLogger.info("缓存校验发现变化，重建数据缓存", "DataManager")
	_rebuild_data_tree()

## 从 DB 轻量加载门：不再构造全部 MidiData（性能主菜）
## 数据全部在 ChartDb，视图需要时惰性水合；这里只做就绪门 + emit data_loaded
func load_all_midis_async() -> void:
	if not is_loading:
		return

	if ServiceHub.fs == null:
		GLogger.error("FileSystemManager 未初始化，无法加载谱面数据", "DataManager")
		return

	while not ServiceHub.fs.is_initialized:
		await get_tree().process_frame
	_emit_data_loaded()

func _emit_data_loaded():
	is_loading = false
	# 检查是否在校验期间发现了缓存变化，需要重新加载
	if _pending_reload:
		_pending_reload = false
		GLogger.info("校验期间发现缓存变化，重建数据缓存", "DataManager")
		_rebuild_data_tree()
		return
	var stats = get_statistics()
	GLogger.info("数据加载完成: 专辑=%d 歌曲=%d 谱面=%d" % [stats.total_albums, stats.total_songs, stats.total_midis], "DataManager")
	data_loaded.emit()

## 清空旧水合缓存，重新进入轻量加载
func _rebuild_data_tree() -> void:
	midis.clear()
	_midi_weak.clear()
	is_loading = true
	load_all_midis_async()

## 存储根热切换后重建数据缓存
## 已水合的 MidiData 里带旧根绝对路径（json / 音频 / 封面），必须全部丢弃重查；
## DB 已指向新根，视图收到 data_loaded 后会重新按 DB 查询
func rebuild_after_storage_change() -> void:
	_reload_from_db("storage root switch", true)

## 外部文件导入完成后重建数据缓存
## 新谱面/人声已由 FileSystemManager 写入 DB 与索引，这里丢弃旧水合对象并广播刷新
func reload_after_import() -> void:
	_reload_from_db("resource import")

func _reload_from_db(reason: String, drop_parked: bool = false) -> void:
	midis.clear()
	# 存储根切换后旧实例带旧根绝对路径，必须丢弃；导入仅新增谱面，保留存活弱引用避免会话持有者与新水合实例分叉
	if drop_parked:
		_midi_weak.clear()
	is_loading = false
	_pending_reload = false
	GLogger.info("数据缓存已重建: %s" % reason, "DataManager")
	data_loaded.emit()

## ========== 惰性水合 ==========

## 按规范键（folder_name）水合 MidiData，缓存命中返回同一实例（对象身份稳定）
func _ensure_midi(chart_key: String) -> MidiData:
	if chart_key.is_empty():
		return null
	if midis.has(chart_key):
		return midis[chart_key]
	# 旧实例仍被会话/异步任务持有时沿用同一对象，保证对象身份稳定
	if _midi_weak.has(chart_key):
		var weak: WeakRef = _midi_weak[chart_key]
		_midi_weak.erase(chart_key)
		var revived: Variant = weak.get_ref()
		if revived is MidiData:
			midis[chart_key] = revived
			return revived
	if not ChartDB.IsOpen():
		return null

	var json_data: Dictionary = ChartDB.GetChartJson(chart_key)
	if json_data.is_empty():
		return null

	var midi := MidiData.new()
	midi.from_json(json_data, chart_key)
	if midi.id.is_empty():
		return null
	midi.chart_key = chart_key  # 规范键（folder_name）随对象携带，跨模块 ID 传递统一使用（TMX-020）

	# 初始化人声配置：仅对未保存过 vocal_enabled 配置的新 MIDI 生效，已保存的配置尊重用户选择。
	#
	# 守卫是【键存在性】检查而非值检查：用户显式禁用过的谱面，其 _runtime 里存着
	# vocal_enabled=false，若改成"值为 false 就重新判定"，会把用户的禁用悄悄重置。
	# 配置从 MidiCore（权威）读，与播放侧/后台换曲同源。
	var runtime_cfg: Variant = MidiCore.GetConfig(chart_key)
	var has_saved_vocal_enabled = runtime_cfg is Dictionary and (runtime_cfg as Dictionary).has("vocal_enabled")
	if not has_saved_vocal_enabled:
		var audio_path: String = ChartDB.GetAudioPath(chart_key)
		if not audio_path.is_empty() and FileAccess.file_exists(audio_path):
			midi.vocal_enabled = true
			midi.vocal_file_path = audio_path
		else:
			midi.vocal_enabled = false

	midis[chart_key] = midi
	return midi

## ========== 专辑 / 歌曲轻量查询（DB 投影，无 AlbumData/SongData 对象） ==========

## 获取排序后的专辑轻量投影（按 ConfigManager [Browse] 设置排序，C# 内完成）
func get_sorted_albums() -> Array:
	if not ChartDB.IsOpen():
		return []
	var method_str := ServiceHub.config.get_string("album_sort_method", "creation_time")
	# 兼容旧版本设置页写入的选项索引
	method_str = "download_time" if method_str in ["download_time", "1"] else "creation_time"
	var dir_str := ServiceHub.config.get_string("album_sort_direction", "asc")
	var direction := 0 if dir_str in ["asc", "0"] else 1
	var albums: Array = ChartDB.GetSortedAlbumItems(method_str, direction)
	GLogger.debug("专辑投影: %d 个（排序 %s %s）" % [albums.size(), method_str, dir_str], "DataManager")
	return albums

## 获取所有专辑列表（委托到 get_sorted_albums）
func get_all_albums() -> Array:
	return get_sorted_albums()

## 获取专辑下的所有歌曲（轻量投影字典 {id, name, midi_count}）
func get_songs_by_album(album_id: String) -> Array:
	if not ChartDB.IsOpen():
		return []
	return ChartDB.GetSongItemsByAlbum(album_id)

## 获取歌曲下的所有MIDI谱面
## album_id 非空时只返回该专辑下的谱面：不同专辑可能存在相同 song_id 的同名歌曲，
## 仅按 song_id 查询会把其它专辑的谱面一并混入
func get_midis_by_song(song_id: String, album_id: String = "") -> Array[MidiData]:
	var result: Array[MidiData] = []
	if not ChartDB.IsOpen():
		return result
	for chart_key: String in ChartDB.GetMidiKeysBySong(song_id):
		var midi: MidiData = _ensure_midi(chart_key)
		if midi and (album_id.is_empty() or midi.album_id == album_id):
			result.append(midi)
	return result

## 按MIDI ID/别名获取单个MIDI谱面（统一经 LookupChartKey 解析到规范键，返回同一实例）
func get_midi_by_id(midi_id: String) -> MidiData:
	if midi_id.is_empty():
		return null
	if midis.has(midi_id):
		return midis[midi_id]
	if not ChartDB.IsOpen():
		# DB 未打开：仅在已水合缓存中按别名兜底（chart_key / id / file_hash）
		for midi: MidiData in midis.values():
			if midi.chart_key == midi_id or midi.id == midi_id or midi.file_hash == midi_id:
				return midi
		return null
	var chart_key: String = ChartDB.LookupChartKey(midi_id)
	if chart_key.is_empty():
		return null
	return _ensure_midi(chart_key)

## 按状态过滤MIDI谱面
func get_midis_by_status(status: String) -> Array[MidiData]:
	var result: Array[MidiData] = []
	if not ChartDB.IsOpen():
		return result
	for chart_key: String in ChartDB.GetChartsByStatus(status):
		var midi: MidiData = _ensure_midi(chart_key)
		if midi:
			result.append(midi)
	return result

## 全库搜索（DB 驱动，只水合命中项；DelView 扁平搜索等"整个库"场景用）
## 与 ServiceHub.sort.search_midis（当前集内过滤，保持顺序）互补
func search_all_midis(query: String) -> Array[MidiData]:
	var result: Array[MidiData] = []
	if not ChartDB.IsOpen() or query.is_empty():
		return result
	for chart_key: String in ChartDB.SearchMidiKeys(query):
		var midi: MidiData = _ensure_midi(chart_key)
		if midi:
			result.append(midi)
	return result

## 预览用：只水合前 N 张谱面（避免全量水合）
func get_midis_preview(count: int) -> Array[MidiData]:
	var result: Array[MidiData] = []
	if not ChartDB.IsOpen() or count <= 0:
		return result
	var keys: Array = ChartDB.GetAllChartKeys()
	var limit: int = min(count, keys.size())
	for i in range(limit):
		var midi: MidiData = _ensure_midi(String(keys[i]))
		if midi:
			result.append(midi)
	return result

## 获取数据统计信息（DB 聚合，零水合）
func get_statistics() -> Dictionary:
	if not ChartDB.IsOpen():
		return {
			"total_albums": 0,
			"total_songs": 0,
			"total_midis": 0,
			"pending_count": 0,
			"approved_count": 0,
			"included_count": 0,
			"dead_count": 0
		}
	return {
		"total_albums": ChartDB.CountAlbums(),
		"total_songs": ChartDB.CountSongs(),
		"total_midis": ChartDB.CountCharts(),
		"pending_count": ChartDB.CountByStatus("PENDING"),
		"approved_count": ChartDB.CountByStatus("APPROVED"),
		"included_count": ChartDB.CountByStatus("INCLUDED"),
		"dead_count": ChartDB.CountByStatus("DEAD")
	}

## 清空所有数据缓存
func clear_data() -> void:
	midis.clear()
	_midi_weak.clear()

## 回收水合缓存中除 keep_midi 外的全部条目（MemoryGC 后台清理用），返回移除条数。
## 被移除的实例可能仍被视图列表持有，故保留弱引用供下次水合时复用同一实例。
func trim_hydration_cache(keep_midi: MidiData) -> int:
	if midis.size() <= 1:
		return 0
	var dropped := 0
	for key in midis.keys():
		var midi: MidiData = midis[key]
		if keep_midi != null and midi == keep_midi:
			continue
		midis.erase(key)
		if midi != null:
			var canonical: String = midi.chart_key if not midi.chart_key.is_empty() else key
			_midi_weak[canonical] = weakref(midi)
		dropped += 1
	return dropped

## 从内存水合缓存中移除指定 MIDI（DB 删除由 FileSystemManager.delete_chart → ChartDB.RemoveChart 完成）
## 参数: midi_id - MidiData 的 id 字段或 file_hash
func remove_midi(midi_id: String) -> void:
	if ChartDB.IsOpen():
		var chart_key: String = ChartDB.LookupChartKey(midi_id)
		if not chart_key.is_empty():
			midis.erase(chart_key)
			_midi_weak.erase(chart_key)
			GLogger.info("已从内存移除谱面: %s (key: %s)" % [midi_id, chart_key], "DataManager")
			return
	midis.erase(midi_id)
	_midi_weak.erase(midi_id)
	GLogger.info("已从内存移除谱面: %s" % midi_id, "DataManager")
