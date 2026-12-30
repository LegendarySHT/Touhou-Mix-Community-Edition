# 日志输出规范

> 适用于全部 GDScript 与 C# 源码。日志是排查现场的主要依据：失败必须留痕，冗余信息不入日志。

## 入口

- **GDScript**：统一调用 `GLogger.debug / info / warning / error(message, context)`。
  仅确实是启动早期、可能早于 `GLogger` 可用的底层模块（`Services/ServiceHub.gd`、
  `Services/ScriptedNodeFactory.gd`、`Utilities/Logger.gd`、`Utilities/EngineLogBridge.gd`、
  `Utilities/PathHelper.gd`、纯静态工具）才允许直接 `push_error` / `push_warning`。
- **C#**：统一走 `ThreadSafeLog.Print` / `ThreadSafeLog.PrintErr`（主线程直接输出，后台线程入队，
  由主线程 `Flush`）。主线程必要时可用 `GD.PushWarning` / `GD.PushError` 进入引擎错误通道；
  非主线程**禁止**调用任何 Godot API，也**禁止**跨语言调用 `GLogger`。
- 同一事件只记一条：已有 `GLogger` 调用时删除旁边重复的 `push_error` / `push_warning`。
  不要为了“万一”同时写两处。线程内收集后再由主线程统一输出的既有模式（内容管理器扫描 worker）保持不变。

## context / 标签

- **GDScript**：`context` 统一用**脚本文件名去掉 `.gd`**（如 `FileSystemManager`、`DataManager`、
  `PlaybackDisplay`、`OptionPanel`、`SettingListItem`、`TouchScrollOptionButton`、`Main`），
  同一文件内全部一致，不使用 `FileSystemMGR` / `DataMGR` / `UiStatMGR` / `KSM` / `TSOB` 之类缩写。
- **C#**：消息开头保留方括号标签 `[MeltySynthPlayer]` / `[ChartDb]` / `[MidiCore]` /
  `[MiniaudioNative]` / `[AudioRouteDetector]` / `[MediaSessionControlCs]` /
  `[MediaSessionControlLinux]`，同一文件内一致。

## 消息风格

- **统一中文**（专有名词、类名、配置键、路径、原始异常文本保留原文），不再在中英文之间混用。
- 消息里**不再重复** context / 类名 / 方法名前缀：去掉 `MemoryGC: `、`[MEMGC] `、`[UiStatMGR] `、
  `[TrackView] `、`[AniMGR] `、`PopupWindow.xxx: `、`PlaybackDisplay: `、`ReplayLauncher: `、
  `ScoreList: `、`ensure_writable_chart_folder: `、`reset_to_defaults: ` 等；
  context 列已经标明来源。
- 细节统一放 ASCII 冒号加空格后：`"加载失败: %s"`；多个值用 `%` 格式化或 `%s=%s`。
- 不写无主语的抱怨（如 `"can not change state"`），要写清**什么对象、什么操作、什么结果、关键值**。

## 级别语义

| 级别 | 用途 |
|---|---|
| `debug` | 诊断细节：状态切换、缓存命中、逐项参数、可开关的追踪信息 |
| `info` | 生命周期里程碑、用户动作的明确结果、关键状态变化（如加载完成、迁移完成） |
| `warning` | 可恢复失败、走了回退/兜底、检测到异常但已处理、调用方未就绪导致跳过 |
| `error` | 功能不可用、失败无兜底、数据可能丢失/损坏、关键资源缺失、持久化写入失败 |

- 会静默失败后引发更大问题的地方必须补错误输出（读取/写入失败、解析失败、数据库操作失败、
  网络响应异常、空指针/空节点导致提前 return、空 `catch` 等），日志带上关键参数与原始错误码/异常消息。
- 预期内的正常分支（可选文件不存在、首次启动无缓存、缓存命中）不要记 warning/error。
- 明显属于“过程播报”且无有效信息、或与相邻日志重复的 info/debug 应删除（如 `_emit_data_loaded() called`、
  `Emitting data_loaded signal...`、`data_loaded signal emitted!`、`排序完成`、每次设置变更的重复条目）。
- 高频重复日志（每帧、每项、每次状态同步）降级为 `debug` 或合并为一条汇总，避免刷屏。

## 判断与保护

- `GLogger`、`EvtBus` 等 autoload 在运行时 100% 存在：删除 `if GLogger:`、`if GLogger != null`、
  `if EvtBus != null:` 之类多余判断及其 `else: push_warning(...)` 兜底，直接调用。
- 除日志用途外的业务空判断不要顺手改语义。

## 不可改动/不可删除的标记串

以下字符串被冒烟测试、CI 或文档引用，必须原样保留（context 可随规范修改）：

- `Config loaded from PCK`
- `MIDI data loaded successfully`
- `Core Systems Initialized`
- `主题预设已应用`
- `[MiniaudioNative] Loaded native library`
- `ChartDB opened`

## 参考示例

```gdscript
# 规范
GLogger.warning("谱面目录不可写: %s (错误码 %d)" % [dir, err], "FileSystemManager")

# 不规范
GLogger.warning("FileSystemMGR: ensure_writable_chart_folder: dir not writable, err=%d" % err)
```

```csharp
// 规范
ThreadSafeLog.PrintErr($"[ChartDb] 异步排序失败: {e.Message}");

// 不规范
GD.PrintErr($"ChartDb sort failed: {e}");
```
