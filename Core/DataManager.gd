## 数据管理器
## 负责歌曲数据的惰性水合缓存与查询（数据唯一源 = ChartDb LiteDB）
## 启动不再构造全部 MidiData；视图需要时经 _ensure_midi 按需水合
extends Node

class_name DataManager

## 所有MIDI谱面数据 (folder_name -> MidiData) —— 惰性水合缓存
## 规范键 = ChartDb 的主键（folder_name），经 LookupChartKey 统一解析别名
var midis: Dictionary[String, MidiData] = {}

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
	if EvtBus:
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
		GLogger.info("Charts cache validated with changes, but data is loading, pending reload", "DataMGR")
		_pending_reload = true
		return
	GLogger.info("Charts cache validated with changes, rebuilding data caches...", "DataMGR")
	_rebuild_data_tree()

## 从 DB 轻量加载门：不再构造全部 MidiData（性能主菜）
## 数据全部在 ChartDb，视图需要时惰性水合；这里只做就绪门 + emit data_loaded
func load_all_midis_async() -> void:
	if not is_loading:
		return

	if ServiceHub.fs == null:
		push_error("FileSystemManager not initialized")
		return

	while not ServiceHub.fs.is_initialized:
		await get_tree().process_frame
	_emit_data_loaded()

func _emit_data_loaded():
	GLogger.info("_emit_data_loaded() called", "DataMGR")
	is_loading = false
	# 检查是否在校验期间发现了缓存变化，需要重新加载
	if _pending_reload:
		_pending_reload = false
		GLogger.info("Pending reload triggered by cache validation, rebuilding...", "DataMGR")
		_rebuild_data_tree()
		return
	var stats = get_statistics()
	GLogger.info("Stats - Albums: %d, Songs: %d, MIDIs: %d" % [stats.total_albums, stats.total_songs, stats.total_midis], "DataMGR")
	GLogger.info("Emitting data_loaded signal...", "DataMGR")
	data_loaded.emit()
	GLogger.info("data_loaded signal emitted!", "DataMGR")

## 清空旧水合缓存，重新进入轻量加载
func _rebuild_data_tree() -> void:
	midis.clear()
	is_loading = true
	load_all_midis_async()

## 存储根热切换后重建数据缓存
## 已水合的 MidiData 里带旧根绝对路径（json / 音频 / 封面），必须全部丢弃重查；
## DB 已指向新根，视图收到 data_loaded 后会重新按 DB 查询
func rebuild_after_storage_change() -> void:
	_reload_from_db("storage root switch")

## 外部文件导入完成后重建数据缓存
## 新谱面/人声已由 FileSystemManager 写入 DB 与索引，这里丢弃旧水合对象并广播刷新
func reload_after_import() -> void:
	_reload_from_db("resource import")

func _reload_from_db(reason: String) -> void:
	midis.clear()
	is_loading = false
	_pending_reload = false
	GLogger.info("Data caches rebuilt after %s" % reason, "DataMGR")
	data_loaded.emit()

## ========== 惰性水合 ==========

## 按规范键（folder_name）水合 MidiData，缓存命中返回同一实例（对象身份稳定）
func _ensure_midi(chart_key: String) -> MidiData:
	if chart_key.is_empty():
		return null
	if midis.has(chart_key):
		return midis[chart_key]
	if ChartDB == null or not ChartDB.IsOpen():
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
	var runtime_cfg: Variant = MidiCore.GetConfig(chart_key) if MidiCore != null else null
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
	if ChartDB == null or not ChartDB.IsOpen():
		return []
	var method_str := ServiceHub.config.get_string("album_sort_method", "creation_time")
	# 兼容旧版本设置页写入的选项索引
	method_str = "download_time" if method_str in ["download_time", "1"] else "creation_time"
	var dir_str := ServiceHub.config.get_string("album_sort_direction", "asc")
	var direction := 0 if dir_str in ["asc", "0"] else 1
	var albums: Array = ChartDB.GetSortedAlbumItems(method_str, direction)
	GLogger.info("专辑投影返回 %d 个（C# 排序 %s %s）" % [albums.size(), method_str, dir_str], "DataMGR")
	return albums

## 获取所有专辑列表（委托到 get_sorted_albums）
func get_all_albums() -> Array:
	return get_sorted_albums()

## 获取专辑下的所有歌曲（轻量投影字典 {id, name, midi_count}）
func get_songs_by_album(album_id: String) -> Array:
	if ChartDB == null or not ChartDB.IsOpen():
		return []
	return ChartDB.GetSongItemsByAlbum(album_id)

## 获取歌曲下的所有MIDI谱面
## album_id 非空时只返回该专辑下的谱面：不同专辑可能存在相同 song_id 的同名歌曲，
## 仅按 song_id 查询会把其它专辑的谱面一并混入
func get_midis_by_song(song_id: String, album_id: String = "") -> Array[MidiData]:
	var result: Array[MidiData] = []
	if ChartDB == null or not ChartDB.IsOpen():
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
	if ChartDB == null or not ChartDB.IsOpen():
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
	if ChartDB == null or not ChartDB.IsOpen():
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
	if ChartDB == null or not ChartDB.IsOpen() or query.is_empty():
		return result
	for chart_key: String in ChartDB.SearchMidiKeys(query):
		var midi: MidiData = _ensure_midi(chart_key)
		if midi:
			result.append(midi)
	return result

## 预览用：只水合前 N 张谱面（避免全量水合）
func get_midis_preview(count: int) -> Array[MidiData]:
	var result: Array[MidiData] = []
	if ChartDB == null or not ChartDB.IsOpen() or count <= 0:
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
	if ChartDB == null or not ChartDB.IsOpen():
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

## 从内存水合缓存中移除指定 MIDI（DB 删除由 FileSystemManager.delete_chart → ChartDB.RemoveChart 完成）
## 参数: midi_id - MidiData 的 id 字段或 file_hash
func remove_midi(midi_id: String) -> void:
	if ChartDB != null and ChartDB.IsOpen():
		var chart_key: String = ChartDB.LookupChartKey(midi_id)
		if not chart_key.is_empty():
			midis.erase(chart_key)
			GLogger.info("Removed midi from memory: %s (key: %s)" % [midi_id, chart_key], "DataMGR")
			return
	midis.erase(midi_id)
	GLogger.info("Removed midi from memory: %s" % midi_id, "DataMGR")
