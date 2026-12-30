# 开发者速查表

> 与代码核对：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22。更长的踩坑说明见 `pitfalls.md`。

## 单例访问

```gdscript
# autoload 别名（共 13 个，见 AGENTS.md）
DataMGR / EvtBus / UiStatMGR / FocusMGR / AniMGR / GLogger / ThemeMGR
ChartDB / MidiCore / MeltySynth / PlaybackDisplay / CoverLoader / ServiceHub

# 非 autoload 服务：一律经 ServiceHub 的类型化 getter
ServiceHub.config      # ConfigManager（未启动时自动回退 ConfigManager.instance）
ServiceHub.storage     # StorageManager
ServiceHub.fs          # FileSystemManager
ServiceHub.sort        # SortingEngine
ServiceHub.skin / particle / chara / textScroll / audioBt
ServiceHub.keys        # KeySequenceManager
ServiceHub.scoreCalc   # ScoreCalculator
ServiceHub.net / auth / score / community / drafts / memory
ServiceHub.version / resource   # lazy，首次访问才创建
ServiceHub.playback    # PlaybackDisplay（等价 autoload 别名）
```

## 常用信号（EventBus 共 35 个）

```gdscript
EvtBus.data_loaded_complete.connect(_on_data_ready)
EvtBus.config_changed.connect(_on_config_changed)      # (key: String, value: Variant)
EvtBus.theme_changed.connect(_on_theme_changed)
EvtBus.midi_selected.connect(_on_midi_selected)        # (midi_id, MidiData)
EvtBus.notify_requested.connect(_on_notify)            # (text, on_click: Callable)
UiStatMGR.state_changed.connect(_on_state_changed)
```

## 配置接口

```gdscript
var cfg := ServiceHub.config
var lane := cfg.get_int("lane_count", 12)              # key 全局唯一，无 section 参数
var vol  := cfg.get_float("master_volume", 80.0)
var on   := cfg.get_bool("auto_play", false)
var name := cfg.get_string("soundfont_file", "GeneralUser-GS.sf2")
var sec  := cfg.get_section_of("lane_count")           # 反查该 key 落在哪个 section

cfg.set_value_and_notify("lane_count", 16)             # 自动 emit EvtBus.config_changed
cfg.set_value_and_notify("player_midi_linear", 0.8, "System")  # 键不在默认 ini 时才给 section_hint

ConfigManager.parse_bool(variant, false)               # 值类型解析，勿手写字符串比较
cfg.validate_defaults()                                # 键唯一性 + 默认值自检
```

- 默认值唯一来源：`res://Resources/Config/config.ini`
- 用户值：`PathHelper.get_user_config_path()`（= 存储根下 `settings.ini`，可随存储根迁移）

## 播放接口

```gdscript
# 唯一门面：PlaybackDisplay（= ServiceHub.playback）
PlaybackDisplay.set_current(midi_data)                 # 只换显示数据，不动传输
PlaybackDisplay.play_song(key, PlaybackTypes.SongMode.PERFORMANCE, resume_ms)
PlaybackDisplay.begin_preview_session(key)             # 只装配不起播
PlaybackDisplay.tick_to_ms(tick)                       # tick → ms
PlaybackDisplay.set_soundfont("GeneralUser-GS.sf2")
PlaybackDisplay.load_soundfont_from_config()

# 位置（全部毫秒；别混 tick/秒）
PlaybackDisplay.get_position_ms()          # 判定/显示钟（扣校准延迟）
PlaybackDisplay.get_realtime_position_ms() # 同上（历史别名）
PlaybackDisplay.get_visual_position_ms()   # 同上
PlaybackDisplay.get_audible_position_ms()  # 可听位置：恢复播放位置用它，别用上面三个
PlaybackDisplay.get_raw_position_ms()      # 音频回调钟：停滞检测 / 人声同步
PlaybackDisplay.get_backend_duration_ms()

# 预卷（UI 侧倒计时驱动）
PlaybackDisplay.begin_preroll(remaining_ms)
PlaybackDisplay.tick_preroll(remaining_ms)
PlaybackDisplay.end_preroll()
```

`PlaybackTypes`：`Phase` / `SongMode` / `DeviceState` / `InterruptReason` / `RepeatMode` /
`MIDI_VOLUME_GAIN` / `MIN_VOLUME_DB`。数值必须与 `CSharp/PlaybackEnums.cs` 严格同序。

## 数据接口

```gdscript
DataMGR.get_all_albums()
DataMGR.get_songs_by_album(album_id)
DataMGR.get_midis_by_song(song_id)          # Array[MidiData]
DataMGR.get_midi_by_id(midi_id)
DataMGR.search_all_midis(query)
DataMGR.get_statistics()
# 注意：没有 DataManager.instance，只有 DataMGR autoload

ServiceHub.sort.search_midis(midis, keyword)
ServiceHub.fs.get_charts_index()
ServiceHub.fs.lookup_chart(chart_id)
```

## 按键序列（毫秒）

```gdscript
ServiceHub.keys.generate_keys_async(chart_path, enabled_indices)
await ServiceHub.keys.await_generate_keys(task_id)
ServiceHub.keys.seq_count()
ServiceHub.keys.seq_start_ms(i) / seq_dur_ms(i) / seq_lane(i) / seq_pitch(i)
# 没有 update_position()；位置由 PlayView 每帧传给 FlowArea
flow_area.set_current_time(time_ms, render_time_ms, judge_time_ms)
```

## 计分

```gdscript
ServiceHub.scoreCalc.record_judgment(judgment, block_type, timing_sec)
ServiceHub.scoreCalc.record_miss()
ServiceHub.scoreCalc.get_accuracy()
ServiceHub.scoreCalc.get_snapshot()
```

## 主题

```gdscript
ThemeMGR.get_color("primary")        # primary / primary_light / primary_dark / secondary
ThemeMGR.get_color("danger")         # danger / success / warning / info
ThemeMGR.get_color("surface")        # surface_low / surface / surface_high / surface_hover
ThemeMGR.get_color("text_primary")   # text_primary / text_secondary / text_dim / text_disabled
ThemeMGR.get_font_size("title")
ThemeMGR.apply_preset("blue")
ThemeMGR.set_appearance("light")
# 没有 DANGER_COLOR 之类常量；没有 apply_background()
```

视图背景：节点用 `UI/Theme/ViewBackground.gd`（`extends TextureRect`），
`ThemeMGR.register_background(node)` + `ThemeMGR.request_background_image(name, node, stretch)`；
读取/写入某视图的配置用 `get_view_background(view_name)` / `set_view_background(view_name, cfg)`。

## 长文本滚动

```gdscript
# 把 UI/Components/TextScrollHelper.gd 挂到 Label 的 script 属性即可（extends Label）
%TitleText.set_scroll_text("很长很长的一段标题")
%TitleText.refresh()                 # 字号/尺寸变化后重算
%TitleText.theme_color_key = "text_secondary"   # 可选：跟随主题语义色
# 没有 setup() / stop() / State；不需要外层 NameBox + clip_contents
```

## 存储与路径

```gdscript
PathHelper.get_storage_root()        # 可迁移的用户数据根
PathHelper.get_files_dir()           # == get_storage_root()
PathHelper.get_charts_dir() / get_soundfont_dir() / get_background_dir()
PathHelper.get_skins_dir() / get_particles_dir() / get_charas_dir()
PathHelper.get_user_config_path()    # <存储根>/settings.ini
PathHelper.get_logs_dir() / get_settings_dir() / get_online_cache_dir()
PathHelper.ensure_nomedia_guard()    # 公共目录必须写 .nomedia
# 不要自己拼 user://files/...
```

## 禁止事项

- 不要用 `get_node("/root/...")` 查找管理器
- 不要在 View 中直接改其他 Manager 内部数据
- 不要混用 tick / ms / 秒而不显式转换
- 不要用 `DataManager.instance`、`MidiPlaybackManager`、`TextScrollHelper.setup()`
  —— 这些都不存在了

## 网络请求

```gdscript
const NetPool := preload("res://Core/NetworkPool.gd")

# JSON API / 健康检查：统一走 ServiceHub.net._request()
# （内部走共享连接池，池不可用时自动回退 HTTPRequest）
var r: Dictionary = await ServiceHub.net._request(
    "GET", "%s/api/health" % ServiceHub.net.server_url, null)
# r = { ok, status, data, result_code, error }

# 非 JSON 小请求（图片、更新清单等）可直接用连接池，返回原始响应：
if NetPool.is_available():
    var raw: Dictionary = await NetPool.request("GET", url, PackedStringArray(), PackedByteArray(), 10.0)
    # raw = { result_code, status, body: PackedByteArray, error, final_url, elapsed_ms }
# 大文件流式下载（Range/进度）与 multipart 草稿上传继续用 HTTPRequest，不要塞进连接池
```

- 不要用 `HTTPRequest.new()` 发高频 JSON 请求：Godot 的 `HTTPRequest` 每次完成都会关闭连接，
  无法 keep-alive，每次都要重做 DNS + TCP + TLS。
- 详见 `Doc/features/client_network_pool.md`。

## 日志

```gdscript
# GDScript 统一用 GLogger；context 用脚本文件名（去 .gd），消息统一中文
GLogger.debug("缓存命中: %s" % key, "ScoreManager")
GLogger.info("数据加载完成: %d 条" % count, "DataManager")
GLogger.warning("配置文件缺失，使用默认值: %s" % path, "ConfigManager")
GLogger.error("谱面配置写入失败: %s" % err, "ScoreManager")
```

- C# 统一走 `ThreadSafeLog.Print` / `ThreadSafeLog.PrintErr`，消息带 `[标签]` 前缀。
- 不要用 `push_error` / `push_warning` 代替 `GLogger`（底层工具与启动最早的模块除外）。
- 不要写 `if GLogger:` / `if EvtBus:` 之类的 autoload 空判断。
- 冒烟测试依赖的标记串（`Config loaded from PCK`、`MIDI data loaded successfully`、`主题预设已应用` 等）不可改动。
- 完整规范见 `Doc/quickref/logging_conventions.md`。

## 快速定位

| 关注点 | 文件 |
|---|---|
| 启动编排 | `Services/ServiceHub.gd` / `Main.gd` |
| 事件 | `Core/EventBus.gd` |
| 状态 | `Core/UIStateManager.gd` |
| 数据 | `Core/DataManager.gd` |
| 存储根 | `Core/StorageManager.gd` |
| 文件系统 | `Core/FileSystemManager.gd` / `Core/ImportManager.gd` |
| 播放 | `Game/PlaybackDisplay.gd` / `Game/PlaybackTypes.gd` / `CSharp/MeltySynthPlayer.*.cs` |
| 主题 | `UI/Theme/ThemeManager.gd` / `UI/Theme/ViewBackground.gd` |
