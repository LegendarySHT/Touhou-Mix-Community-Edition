# 架构总览

> 适用版本：THMIX Community Edition（Godot 4.7.2 Mono）
> 与代码核对：2026-12-06

## 分层结构

项目采用四层结构：

1. `Services/`：服务注册中心与依赖图启动器（`ServiceHub` / `ServiceDef` / `ScriptedNodeFactory` / `ParallelUtil`）
2. `Core/`：数据模型、索引、存储根、状态机、事件总线、在线/账号子系统
3. `Game/`：播放门面、按键序列、计分、下落计算、播放类型
4. `UI/`：视图与组件（`Views/` + `Components/` + `Animations/` + `Theme/`）
5. `Utilities/`：`ConfigManager`、`PathHelper`、`Logger`、`IniParser`、`SettingsMapper` 等

跨层通信的原则：
- 全局管理器统一通过 autoload 别名或 `ServiceHub.xxx` 类型化 getter 访问
- 跨模块通知优先用 `EventBus` 信号
- UI 切换统一经 `UiStatMGR.change_state()`

## 服务获取方式（三种）

| 方式 | 适用 | 例子 |
|---|---|---|
| autoload 别名（13 个） | 引擎启动即在树中 | `DataMGR`、`EvtBus`、`ThemeMGR`、`MeltySynth`、`PlaybackDisplay` |
| `ServiceHub.xxx` getter | 由依赖图在 core/pre/post 阶段启动 | `ServiceHub.config`、`ServiceHub.fs`、`ServiceHub.keys` |
| `ServiceHub.version` / `.resource` | lazy，首次访问才创建 | `ServiceHub.version.get_version_label()` |

完整清单与依赖见 `singleton_pattern_guide.md`。

## 核心管理器

### autoload 锚点（引擎启动即实例化）
- `ServiceHub`（无 `class_name`，靠节点名访问）：服务注册与启动
- `DataMGR` / `EvtBus` / `UiStatMGR`：数据树、全局信号（35 个）、UI 状态机
- `FocusMGR`（FocusRouter）：焦点路由
- `AniMGR`（AnimationManager）：统一 Tween 管理
- `ThemeMGR`（ThemeManager）：主题色、字号、视图背景
- `GLogger`（GameLogger）：统一日志
- `ChartDB` / `MidiCore`（C#）：谱面库 / 播放列表权威
- `MeltySynth`（C# MeltySynthPlayer，分部类）：**播放真值**
- `PlaybackDisplay`：GDScript 播放门面
- `CoverLoader`：封面异步加载

### 依赖图启动的服务（非 autoload）
- core：`StorageManager` → `ConfigManager` → 内容管理器（`SkinMGR` / `ParticleMGR` / `CharaMGR` /
  `SortEngine` / `TextScrollMGR`）→ `AudioBtDetector` → `FileSystemManager` → `ImportManager`
- pre：`FavoriteManager`、`ScoreCalculator`
- post：`KeySequenceManager`、`NetManager`、`AuthManager`、`ScoreManager`、
  `CommunityManager`、`DraftManager`、`MemoryGC`
- lazy：`VersionManager`、`ResourceManager`

### Game 层（纯逻辑 / 非单例）
- `ScoreCalculator`：判定、准确率、评级
- `KeySequenceManager`：按键序列分类与可视化输入数据
- `NoteFallCalculator`：音符下落计算
- `PlaybackTypes`：播放相关枚举与常量（数值须与 `CSharp/PlaybackEnums.cs` 同序）

> **播放侧不在 GDScript 层**：`MidiPlaybackManager` / `AudioManager` / `MidiPlaybackInterfaces` /
> `MeltySynthPlayerWrapper` 均已删除。播放真值在 **autoload `MeltySynth`（C#）**，
> GDScript 侧经 **autoload `PlaybackDisplay`** 访问；播放列表权威在 `MidiCore`（C#）。
> 播放器分层设计见 `player_intent_api.md`（**设计稿，未实施**）。

### Utilities 层
- `ConfigManager`：懒加载单例（`ServiceHub.config` / `ConfigManager.instance`），统一 INI 读写与通知
- `PathHelper`：纯静态工具类，存储根解析与跨平台路径（桌面 / Android）

## 数据主链路

```text
StorageManager.recover_and_resolve()      # 存储根恢复/迁移（可被玩家改到公共目录）
  -> ConfigManager.load_and_set_current() # 默认值 config.ini + 用户 settings.ini
  -> FileSystemManager.initialize_directory_structure()
       -> 建目录 → 复制默认资源 → 导入外部文件 → 扫描 Charts/Soundfont/Skins/BackgroundImage
       -> 更新 charts_index 与资源索引
  -> DataManager.load_all_midis_async()
       -> 读取 charts_index
       -> 构建 Album / Song 聚合视图 + MidiData（运行时聚合，无 AlbumData/SongData 模型类）
       -> 发 DataManager.data_loaded
  -> Main._on_data_loaded() -> EvtBus.data_loaded_complete
  -> 各 View 开始绑定和渲染
```

## UI 状态枚举（`UIStateManager.UIState`）

```gdscript
enum UIState {
    NONE = -1,
    ALBUM_VIEW = 0, SONG_VIEW = 1, MIDI_VIEW = 2, SORTED_VIEW = 3,
    STORE_VIEW = 4, SETTINGS_VIEW = 5, PLAY_VIEW = 6,
    TRACK_VIEW = 21, SCORE_VIEW = 61,
    CHARA_VIEW = 7, PROFILE_VIEW = 8, MUSIC_PLAYER_VIEW = 9,
}
```

另有 `ViewLayer`（`SKEW_C` / `MAIN_AFTER_RB` / `MAIN_BEFORE_RB` / `MAIN_BEFORE_LT`）
决定懒加载视图的挂载位置——遮挡关系只由树序表达，不再设 `z_index`。
视图自身在 tscn 根节点声明 `view_layer`；`LAZY_VIEW_LAYERS` 只是兜底表。

> `ResourceView` 不是独立 `UIState`，它是 `SettingView` 内部的子页面（`%ResourceView`）。

## 关键约束

- 不要在业务代码中使用 `get_node("/root/..." )` 访问管理器，统一走 autoload 别名或 `ServiceHub.xxx`。
- `DataManager.load_all_midis_async()` 前必须保证 `FileSystemManager` 资源扫描已完成或超时兜底
  （`Main._load_midi_data()` 内含等待逻辑）。
- 与播放时间有关的模块要明确单位：**全链路毫秒**（tick 只在 `PlaybackDisplay.tick_to_ms()` 处转换）。
- 项目当前**不存在** `GameplayManager`，游戏流程由 `PlayView.gd`、`ScoreCalculator`、
  `KeySequenceManager` 协同承担；播放侧已移至 autoload `MeltySynth` / `PlaybackDisplay`。
- 一切用户数据路径从 `PathHelper` 取，不要自己拼 `user://files/...`。

## 关联文档

- `singleton_pattern_guide.md`
- `initialization_sequence.md`
- `player_intent_api.md`（播放器分层设计稿）
- `../quickref/developer_cheatsheet.md`
- `../quickref/pitfalls.md`
