# 快速上手（开发者）

> 与代码核对：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22

## 5 分钟了解项目

1. `Services/ServiceHub.gd` —— 启动编排（依赖图拓扑排序，取代手写 `new()` 顺序）
2. `Main.gd._initialize_core_systems()` —— 注册服务 + 分阶段启动
3. `Core/EventBus.gd` —— 全局信号（35 个）
4. `Core/DataManager.gd` + `Core/FileSystemManager.gd` —— 数据与资源索引
5. `Game/PlaybackDisplay.gd` —— 播放门面（真值在 C# `MeltySynth`）
6. `UI/Views/MidiView/` —— 典型 UI 消费方式

## 最小调试路径

1. 启动项目
2. 观察日志是否出现 `Core Systems Initialized`
3. 确认 `charts_index` 条目数大于 0
4. 确认收到 `EventBus.data_loaded_complete`

## 常用调用

```gdscript
# 数据（没有 DataManager.instance，只有 autoload 别名 DataMGR）
var albums = DataMGR.get_all_albums()
var songs  = DataMGR.get_songs_by_album(album_id)
var midis  = DataMGR.get_midis_by_song(song_id)

# 状态切换
UiStatMGR.change_state(UIStateManager.UIState.MIDI_VIEW)

# 配置读取（key 全局唯一，无 section 参数）
var lane_count = ServiceHub.config.get_int("lane_count", 12)

# 播放（唯一门面）
PlaybackDisplay.set_current(midi)
PlaybackDisplay.play_song(key, PlaybackTypes.SongMode.PREVIEW)
```

## 新增 View 的最低要求

- `_ready()` 中连接必要信号（如 `data_loaded_complete` / `config_changed`）
- 不在 `_ready()` 直接假设数据已可用
- 通过 `UiStatMGR.change_state()` 管理页面切换，不直接改全局状态
- 新视图要登记到 `Core/UIStateManager.gd` 的 `UIState` 枚举 + `LAZY_VIEW_PATHS`
- **内联在 `Main.tscn` 里的视图 `_ready` 早于 core 段**：不要用 `@onready` 捕获服务实例
  （届时为 null），改用 `ServiceHub.xxx` 每次现取

## 下一步阅读

- `../architecture/architecture_overview.md`
- `../architecture/initialization_sequence.md`
- `developer_cheatsheet.md`
- `pitfalls.md`（踩坑长文，改代码前值得扫一眼）
