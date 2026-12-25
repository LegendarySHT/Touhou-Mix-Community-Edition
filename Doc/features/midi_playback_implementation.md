# MIDI 播放实现说明

> 与代码核对：2026-12-06（Godot 4.7.2 / miniaudio）；引擎版本同步至 4.8：2026-12-22
> 本文描述**当前**播放链路。相关但不同的文档：
> - 播放器分层**设计稿**（未实施）→ `../architecture/player_intent_api.md`
> - 架构总览 → `../architecture/architecture_overview.md`
> - API 签名速查 → `../quickref/developer_cheatsheet.md`

## 一句话架构

播放真值全部在 **C# `MeltySynthPlayer`**（autoload 名 `MeltySynth`，由 6 个 partial 文件组成）；
GDScript 侧只经 **autoload `PlaybackDisplay`** 一个门面访问，它自己**不持有任何播放真值**；
播放列表的权威在 **C# `MidiCore`**；音频输出走 **miniaudio 原生库**，完全绕开 Godot 音频总线。

```text
UI (PlayView / TrackView / MusicPlayerView / MidiView)
        │  播放控制 → PlaybackDisplay；解析缓存/运行时配置 → MidiCore
        ▼
Game/PlaybackDisplay.gd  ── 门面：转发信号 + 合水显示数据 + tick↔ms
        │  转发到 autoload MeltySynth
        ▼
CSharp/MeltySynthPlayer（partial）
  ├─ .cs                  合成器 / sequencer / 音源 / 设备健康
  ├─ .Transport.cs        传输状态机、换曲、位置钟、人声门面
  ├─ .Playlist.cs         随机/顺序两份排列快照 + 编辑算法
  ├─ .Preroll.cs          开局预卷三件套（begin/tick/end）
  ├─ .BackgroundAdvance.cs 熄屏/深后台自动切歌 + 全局配置缓存
  └─ .MiniaudioBridge.cs  miniaudio 输出桥（含人声环形缓冲混音）
        │
        ▼
addons/miniaudio/native/miniaudio_bridge.c → 平台原生音频设备
```

> **UI 可以直连 `MidiCore` 的纯查询/配置 API**（`HasParsed` / `GetEnabledIndices` /
> `GetAllIndices` / `UpdateConfig` / `ClearConfig` / `GetKeyAt` 等），这是既有且合理的用法；
> 但**传输控制（播放/暂停/seek/换曲）必须经 `PlaybackDisplay`**，
> 不要直接对 `MeltySynth` 调机制动词。

## 组件清单

| 文件 | 角色 |
|---|---|
| `Game/PlaybackDisplay.gd` | GDScript 唯一播放门面（autoload `PlaybackDisplay`） |
| `Game/PlaybackTypes.gd` | GDScript 侧枚举镜像（`Phase` / `SongMode` / `DeviceState` / `InterruptReason` / `RepeatMode`），数值须与 `CSharp/PlaybackEnums.cs` **严格同序** |
| `Game/PlayerSettings.gd` | 播放器相关配置键 → 如何下发的**声明式清单**（唯一一份） |
| `CSharp/MeltySynthPlayer*.cs` | C# 播放器（6 个 partial，见上） |
| `CSharp/MidiCore.cs` | 播放列表权威（keys 顺序 / 当前索引 / 模式 / 落盘 / 解析缓存） |
| `CSharp/ChartDb/ChartDb.cs` | 谱面数据唯一数据源（LiteDB），`SchemaVersion = 4` |
| `CSharp/MidiParserNative.cs` | C# 原生 SMF 解析器，替代已删除的 `addons/midi`（GDScript SMF） |
| `CSharp/MiniaudioNative.cs` | miniaudio 的 P/Invoke 绑定 |
| `CSharp/AudioRouteDetector.cs` | Windows WASAPI 默认端点枚举（判断是否蓝牙）；**不是 autoload**，由 `AudioBtDetector` 懒实例化 |
| `CSharp/PlaybackEnums.cs` / `PlaybackSnapshot.cs` / `PlaybackPosition.cs` | 跨语言枚举与只读快照类型 |
| `addons/miniaudio/native/miniaudio_bridge.c` | 原生桥：设备回调 + 人声解码/环形缓冲/混音 |

> **不存在**：`Game/MidiPlaybackManager.gd`、`Game/MidiPlaybackInterfaces.gd`、
> `Game/AudioManager.gd`、`CSharp/MeltySynthPlayerWrapper.gd`、`addons/midi/`。
> 这些是重构前的东西，看到任何文档提它们都是过时的。

## 唯一后端

只有 MeltySynth（C#）一个后端。历史上曾有的 GDScript 后端（`addons/midi`）已下线，
**不支持运行时切换后端**——没有 `set_backend()` 这个方法。

## 换曲：唯一入口 `play_song`

```gdscript
PlaybackDisplay.play_song(chart_key, PlaybackTypes.SongMode.PERFORMANCE, resume_pos_ms)
```

`SongMode` 三档决定会话语义：

| 模式 | 值 | 语义 | 谁用 |
|---|---|---|---|
| `PLAYLIST` | 0 | 沿用调用方已装配的列表会话，入口不碰会话 | 播放器页列表换曲 |
| `PREVIEW` | 1 | 单曲槽 + 文件级循环 + 起播 | TrackView 试听 |
| `PERFORMANCE` | 2 | 单曲槽 + 不循环 + **只装配不起播** | PlayView 打歌（起播由预卷到期显式 `play()`） |

C# 侧实现是 `LoadAndPlayCore`（`MeltySynthPlayer.Transport.cs`），
前台 `LoadAndPlayKey` 与后台 `BackgroundLoadAndPlay` **共用同一主体**——这条是硬约束：
曾有两份拷贝，差异导致连续 5 个跨曲残留 bug，此后不再允许复制。

`LoadAndPlayCore` 的执行顺序：`StopForSongSwap()`（软停，挂渲染静默门而非关音频流）→
`LoadMidiFile` → `apply_chart_audio_config` → resumePos 的 seek（**在 Play 之前**）→
按 `startPlayback` 门控起播。

> **装配 ≠ 起播（2026-12-13 起是硬约束）**：`apply_chart_audio_config` 只让谱面"就位"，
> **不负责让声音出来**。典型反例是人声：`ApplyChartVocal` 曾经无条件 `PlayVocal()`，
> 而 Performance 模式下设备早已被 `prewarm_audio_device()` 开流、sequencer 却没起播 ——
> 结果"准备动画期间人声先唱，动画结束 MIDI 起播才对齐"。现在起播条件带
> `_currentSongMode != Performance || playing`，打歌的真正起播点是预卷到期
> `IssuePrerollPlayback` → `play()` 里的 `StartVocalWithPlayback()`。
> 明细见 `Doc/quickref/pitfalls.md` 第 14 条。

> **seek-before-play 纪律**：`resume_pos_ms` 必须落到 sequencer 之后才起播，
> 否则第一份渲染是曲首音频（TrackView 历史事故）。

### 音轨启用 ≠ 发声（硬约束）

`apply_chart_audio_config` **不再有 `useGameplayConfig` 参数**（2026-12-07 删除）。
`selected_track_configs`（TrackView 的音轨启用开关）只决定该轨音符是否参与打歌生成与显示；
是否发声由**静音 / 独奏**按钮负责。`ApplyTrackMuteConfig(cfg, pairs)` 只按
`track_channel_mute_state`（持久化静音）与 `solo_pairs` 下发运行时静音。

> 历史上这条被违反过两次（`cf109c2` / `6cc5f51`）：把未启用的 (track, channel) 全部
> `set_track_channel_mute(t, c, true)`。后果是「MidiView 直开 PlayView → 返回 TrackView」
> 后整首只剩启用轨发声，且 TrackView 的静音按钮显示"未静音"（它读 MidiData，
> 门控只写 C# 的 `_mutedVirtualChannels`）。护栏：
> `tests/unit/core/test_track_enable_semantics.gd` +
> `tests/integration/ui/test_track_mute_leak_guard.gd`。

### 运行时静音集的生命周期

`_mutedVirtualChannels` **只在 `LoadMidiFile` 里清空**。TrackView 的「同曲续播」快路径
（`reuse_playback` / `reuse_paused`）不经过 `play_song` → `LoadMidiFile`，因此那条路上
必须显式做两步：

```gdscript
midi_playback_manager.clear_track_channel_mutes()   # 清掉后端残留
_apply_persisted_track_mutes()                      # 按 MidiData 重放用户真正设的静音
```

否则任何运行时静音（独奏、中途改动、历史遗留的门控）都会跨页泄漏：
页面显示"未静音"却听不到声音。**手动静音开关一次能恢复**，正是因为那条路会
`TryRemove` 掉残留项 —— 这是识别本类 bug 的特征。

另外 PlayView 的 `is_pause` setter 现在**只在 `playback_mgr.is_playing` 时**才调
`pause()`：离开打歌页时上面已经 `stop()`（`playing=false`），再无条件 `pause()`
会把后端从 Stopped 按成 Paused，让 TrackView 误命中快路径。

## 开局预卷：三件套

预卷的**倒计时**在 UI 侧（`PlayView._pre_roll_remaining_ms`，主线程 delta 累加），
C# 侧只负责「什么时候该真正起播」：

```gdscript
PlaybackDisplay.begin_preroll(remaining_ms)   # 拉起设备 + 算出提前起播量，返回该量
PlaybackDisplay.tick_preroll(remaining_ms)    # 每帧喂一次，到点自行 play()
PlaybackDisplay.end_preroll()                 # 兜底起播，返回「位置是否已越过 0」
PlaybackDisplay.cancel_preroll()              # 放弃预卷（未起播就取消）
```

**为什么必须提前起播**：`get_visual_position_ms()` 是两层钳制
（`judge = max(0, wall - 输出延迟)`、`visual = max(0, judge - 校准延迟)`）。
起播后要爬满「输出延迟 + 校准延迟」位置才 > 0，这段时间上层读到的永远是 0。
若等倒计时归零才 `play()`，音符在屏幕上会静止 141~149ms（真机实测），观感是"开局顿一下"。
提前这段时间起播，**听到的位置**仍在倒计时归零时为 0，音画不错位。

`Preroll.cs` 还会学习「起播 → 位置越过 0」的实测时长（`_prerollLearnedAheadMs`），
下一局按实测值兜底；但它**绑定了当时的校准延迟**，校准一改立即作废。

> C# 侧**没有**负时间轴机制。`PlaybackPhase.PreRolling` 已删除，数值因此重排为
> `Idle=0, Preparing=1, Playing=2, Paused=3, Ended=4, Stopped=5`。
> 预卷等待期在 C# 看来就是「未起播的 Preparing」。

## 位置钟：两套，不是三套

| 口径 | 函数 | 扣什么 | 用途 |
|---|---|---|---|
| 判定 · 感知钟 | `get_position_ms()` | 扣设备延迟（结果钳到 ≥0） | 判定、显示、进度条 |
| 判定 − 校准 | `get_visual_position_ms()` / `get_realtime_position_ms()` | 再扣校准延迟（同样钳到 ≥0） | 判定入口专用（`FlowArea` 第三参） |
| 原始时间轴 | `get_raw_position_ms()` | 不扣、不锚墙钟 | 停滞检测、人声同步、状态恢复 |

三者**都是毫秒**。`PlaybackDisplay.get_audible_position_ms()` 是 C# 的 `get_position_ms()`
（不扣校准延迟），**恢复播放位置要用它**——用带校准延迟的位置去「从哪儿继续播」会让音频回退一个校准延迟。

> 注意钳制的实际后果：`0 <= pos < 设备延迟 + 校准延迟` 这一小段会被钳成 0。
> 这就是「开局必须提前起播」的由来（见上一节），也是排查"开局音符静止"时的关键线索。
> `PlaybackSnapshot.JudgeMs` 才是**不钳制**的口径（负值原样透出），但 GDScript 侧尚未迁移到快照
> （迁移属 `player_intent_api.md` 的设计稿范围）。

判定钟的实现是「**墙钟锚点推进 + 音频参考慢速校准**」，不是「已渲染帧 + 外推」：
后者在音频回调被延迟调度时外推封顶、判定位置冻结，玩家看到音符到线却判不到。
音频渲染钟大幅回跳（loop 回绕）时会 `InvalidateJudgeClock()` 重锚。

> `get_position_ms()` 有副作用：更新 `_lastPositionMs`、递减 `_seekPositionHoldFrames`。
> 所以**每帧只能读一次**（`PlayView._process()` 读一次后下发给 `FlowArea`）。
> 同帧读多次会把 seek 保持帧提前用光，且同帧各判定入口拿到略微不同的时间。

## 播放列表：`MidiCore` 是权威

- 只存 `chart_key`（字符串），不存 `MidiData` —— 列表不水合，内存不随歌单长度膨胀。
- 负责 keys 顺序、当前索引、`RepeatMode`（`SEQUENTIAL/ALL/ONE/SHUFFLE`）、落盘、剪枝。
- **"下一首是谁"的决策在这里**——深后台（Godot 主循环挂起）时由音频侧直接来问，不依赖 GDScript 回调。
- 解析缓存只留 **2 首**（LRU）。是否命中缓存/需要重新解析统一由 C# `MidiCore.EnsureParsed` 判定，
  GDScript 只经 `PlaybackDisplay` 的统一入口调用，不再在各页面分别 `HasParsed` 判断。
  `PlaybackDisplay.ensure_parse_cache()` 把「MidiData 快照就绪」与「C# 解析缓存就绪」合并成同一前提
  —— 浏览过别的谱面后 C# 缓存可能已被挤掉，此时直读 C# 缓存的消费方会全部拿到空集
  （表现：进 MidiView 转一圈再打歌，一个音符都没有）。

> **不要给 `MidiCore` 加 `[GlobalClass]`**：autoload 键名与类同名（`MidiCore`），
> 一旦注册为全局类，GDScript 里的 `MidiCore` 会优先解析成「类」而不是 autoload 实例，
> 调用实例方法会报 "Cannot call non-static function ... directly"。
> 随之而来的限制：GDScript 侧拿不到方法签名，所有返回值都是 `Variant`，
> **不要用 `:=` 接收**，要显式标注类型（`var i: int = MidiCore.GetIndex()`）。

## 深后台自动切歌

熄屏/深后台时 Godot 主循环（含 C# 节点的 `_Process`）被挂起，只有音频回调与后台线程在跑。
若曲终回绕只靠 GDScript 推进，就会"曲终后不切歌"。

分工：
- **前台（主循环存活）**：`_Process` 取走回绕标志 → GDScript 走常规换曲路径
  （重解析 SOA / 轨道配置 / 人声 / UI 对齐）。
- **后台（主循环停摆，判定阈值 `MainLoopStaleSec = 1.5s`）**：后台线程（轮询间隔 200ms）
  取走同一标志 → 在 C# 侧加载并起播下一首。谱面音频配置走的是与前台**完全相同**的
  `apply_chart_audio_config`，所以"后台换的那首"与"前台换的那首"听感一致。
- 回前台只需 GDScript 把显示侧对账（`ConvergeBackgroundAdvance()` 补发
  `current_song_changed` / `playlist_index_changed` / `playback_state_changed`）。

跨线程可见性用 `Volatile.Read/Write`（C# 不允许 `volatile long`）；
`ChartDb` 引用在主线程 `_Process` 里缓存后交给后台线程只读，后台线程不自己 `GetNodeOrNull`。

## 人声：与 MIDI 共用一条设备回调

人声**不走** Godot `AudioStreamPlayer`，而是与 MIDI 在同一条 miniaudio 回调里混音：

- **C 桥**（`addons/miniaudio/native/miniaudio_bridge.c`）：内置 `ma_decoder` 解码
  WAV/MP3/OGG/FLAC（OGG 通过捆绑的 `thirdparty/stb_vorbis/stb_vorbis.c` 启用）。
  生产者线程按 `MA_BRIDGE_VOCAL_CHUNK_FRAMES = 4096` 帧块填充环形缓冲
  （容量 = `max(vocal_next_pow2(device.sampleRate), 4096)`，即约 1 秒），
  `ma_device_callback` 在 C# 数据回调后把人声混入 `pOutput`。
- **C#**（`MiniaudioNative.cs` + `MeltySynthPlayer.MiniaudioBridge.cs`）：暴露
  `load/play/pause/stop/seek/set_volume/get_position/get_length/is_playing/is_finished`
  等 vocal API；自然结束时发 `vocal_finished` 信号。
- **GDScript**（`PlaybackDisplay`）：`play_vocal_file` / `stop_vocal_file` / `unload_vocal` /
  `seek_vocal` / `set_vocal_playing` / `set_vocal_volume_db` 等纯转发。
- **路径解析**：`UI/Views/TrackView/VocalTrackController.gd` 的静态方法
  `resolve_vocal_path(midi_data)`，由 `PlaybackDisplay.set_current()` 调用。
  查找顺序：`midi_data.vocal_file_path`（已保存的路径，文件仍存在则直接用）→
  文件夹内扫描 → `FileSystemManager.get_vocal_path(chart_id)`（再查 `ChartDB`）。

时间语义：人声位置按设备时钟计时 = 已混音帧 + 欠载期间设备推进但未混音的帧，
与 MIDI 使用同一时钟。欠载时把欠账帧从环形缓冲丢弃以追平内容（不等轮询同步）；
`skip_frames` 用于 MIDI post-seek 静音期间同步丢弃人声帧。

### 人声什么时候出声（约束）

`vocal_mix` 在 C 桥里排在 C# `dataCallback` **之后**，它只认 `vocalPlaying` 标志 ——
设备一旦开流（`prewarm_audio_device`）且 `vocalPlaying=1`，人声就出声，与 sequencer
是否在跑毫无关系；`_renderMuted`（换曲静默门）也拦不住它。

因此**装载/定位 ≠ 起播**：

| 场景 | 人声起播点 |
|---|---|
| 打歌（`SongMode.PERFORMANCE`） | 装配阶段按住；预卷到期 `IssuePrerollPlayback` → `play()` → `StartVocalWithPlayback()` |
| 播放器页 / 后台自动换曲（`PLAYLIST`） | `apply_chart_audio_config` 内直接起播（与 `sequencer.Play` + 设备 start 同一栈） |
| TrackView 试听（`PREVIEW`） | 同上 |
| 音源重载 / 曲终重启 / 暂停恢复 | `play()` / `resume_with_vocal()` / 桥重建恢复分支，均按播放态门控 |

offset<0（人声落后）另有一层门控：`TickVocalOffsetGateInCallback` 在 MIDI 走到 `|offset|`
之前一直按住，因此那条路径从来不会提前出声。

**已知限制**：部分格式（如 OGG）可能无法报告总长度，`get_vocal_length_ms()` 返回 `-1`，
此时 GDScript 跳过 seek 上限钳制。

## SoundFont

- 默认路径常量：`PlaybackDisplay.DEFAULT_SOUNDFONT_PATH` =
  `res://Resources/Soundfont/GeneralUser-GS.sf2`
- 查找顺序（`_locate_soundfont`）：`PathHelper.get_soundfont_dir()`（用户目录，可随存储根迁移）
  → `res://Resources/Soundfont/`（内置）→ 回退 `GeneralUser-GS`
- 启动：`Main` 在 UI 初始化后调 `load_soundfont_from_config()` + `preload_soundfont()`，
  **后台异步解析约 30MB，不阻塞主线程**，绑定由 `MeltySynth._Process` 完成
- 切换：`set_soundfont(name)`；保位置重载：`reload_soundfont_preserving_position()`
- 即时音符（DelayAdjust 校准等）要确保音源就绪：`ensure_soundfont_loaded()`
  —— 它内部 `MeltySynth.wait_for_soundfont_ready()` 会 **`Thread.Join()` 同步阻塞**
  等待解析线程结束，所以**不要在每帧路径或主线程高频处调用**，只用于"即将发声前的一次性确保"。
- 配置缺失时回退默认音源

## 配置联动：`PlayerSettings` 是唯一清单

`Game/PlayerSettings.gd` 的 `ENTRIES` 表声明「这个配置键改了之后播放器要不要动作、动作是什么」。
`Main._on_config_changed()` 只做分发（`_apply_player_setting`），**不再逐键 `elif`**。

| `apply` 值 | 行为 |
|---|---|
| `push_global` | 推全局播放配置（音量 / 系统时钟 / 同步阈值）并重载播放器页音量 |
| `delay_if_active` | 仅当该键是**当前生效**的延迟预设时才下发 |
| `polyphony` | 置复音数 + 保位置重载音源（复音数是合成器创建期参数） |
| `soundfont` | 切换音源 |
| `preroll` | 影响预卷时长/下落窗口，由消费方 `FlowArea` 在解析后推给 C# |

受管键：`default_midi_volume`、`default_vocal_volume`、`audio_sync_threshold`、
`use_system_stopwatch`、`audio_playback_delay`、`audio_playback_delay_bt`、
`max_polyphony`、`soundfont_file`、`note_fall_time`。

**新增播放器设置只需在表里加一条** —— 漏加分支导致「改了不生效要重启」的旧坑由此关闭
（`audio_playback_delay` 当年就踩过）。

> **为什么必须"推送"而不是 C# 自己读**：`ConfigManager` 是 GDScript 懒创建单例，
> 只 `add_to_group("singleton")`、**从不加入场景树**，C# 侧
> `GetNodeOrNull("/root/ConfigManager")` 恒为 null。历史上那套「C# 每帧自己读配置并缓存」
> 从未生效，三项设置因此静默失效（默认 MIDI 音量永远 0.5、`use_system_stopwatch` 永远关、
> 人声同步阈值从不应用）。现改为由显示侧推纯标量，后台换曲线程也能安全读。

## 校准延迟（视觉位置补偿）

`PlaybackDisplay.audio_delay_ms` 按**输出类型**二选一：

- 有线/普通输出 → 配置键 `audio_playback_delay`（默认 0）
- 蓝牙输出 → 配置键 `audio_playback_delay_bt`（默认 200）

下发到 C# 后由 `get_visual_position_ms()` 扣减。`refresh_audio_delay()` 在启动、焦点回归、
校准窗、播放中兜底轮询时触发；输出类型变化时（Windows）会走
`evaluate_audio_device_health("endpoint_change", ...)` 重建音频桥跟随新端点。

> 注意 `refresh_audio_delay()` **不会**因为"输出类型没变"就整体早退：
> 校准值可能刚被设置页改过（同一输出类型下），早退会让新值永不生效。

## 设备健康：决策权在 C#

GDScript **不自己恢复设备**。C# 的 `evaluate_audio_device_health(trigger, ...)` 是唯一决策点，
触发源为焦点变化 / 应用回前台 / 输出端点切换 / 音频钟停摆看门狗。
结果通过 `audio_device_lost(reason)` / `audio_device_recovered(rebuilt)` 广播，
上层只消费「断了 / 回来了」，最多提示"声音断了"。

`DeviceState`：`ABSENT=0` / `STOPPED=1`（正常：暂停/预卷）/ `RUNNING=2` /
`START_FAILED=3`（流已失效，只有整桥重建能救）。

## 信号清单（C# 播放器共 17 个，`PlaybackDisplay` 转发其中 13 个）

`MeltySynthPlayer.cs`（3）：`finished`、`vocal_finished`、`soundfont_changed`
`Transport.cs`（14）：`current_song_changed(key)`、`playback_state_changed`、
`transport_changed`、`playlist_changed`、`playlist_index_changed(index)`、
`repeat_mode_changed(mode)`、`playlist_user_edited`、`deferred_play_resumed`、
`soundfont_reload_completed`、`midi_finished`、`navigate_to_player_requested`、
`audio_focus_changed(state)`、`audio_device_lost(reason)`、`audio_device_recovered(rebuilt)`

> 另有两个 `CommandReceivedEventHandler` 属于 `MediaSessionControlCs.cs` /
> `MediaSessionControlLinux.cs`（系统媒体控制，非播放器信号），不要计入。

`PlaybackDisplay` 另有 2 个自有声明：`display_song_changed(data)`（显示数据已重建）、
`current_song_changed(data)`（转发时把 key 换成 `MidiData`，payload 与 C# 不同）。

> **后端全局信号必须由「活跃页」订阅**：`midi_finished` / `vocal_finished` /
> `audio_device_*` 由后端发出，**不区分是谁在放**。常驻订阅会跨页误触发
> （PlayView 常驻订阅 `midi_finished` → 播放器页一首放完 → PlayView 的 `_on_game_finished`
> 被触发 → 把后端停掉 → 播放器页不再自动切下一首）。
> 规则：在 `state == 本页对应状态` 时建立订阅、离开时解除，handler 内部再判一次归属。

## 排障

| 现象 | 先查 |
|---|---|
| 完全没声音 | SoundFont 文件是否存在（`PathHelper.get_soundfont_dir()` 与 `res://Resources/Soundfont/`）；`soundfont_reload_completed` 是否到达 |
| 开局音符静止约 150ms | 预卷是否走了 `begin_preroll`/`tick_preroll` 三件套（见「开局预卷」） |
| 判定滞后 / 音符到线判不到 | 是否有人绕过 `get_position_ms()` 自己外推位置；判定钟是否被误用成 raw 钟 |
| 进度条正常但没声音 | 音频桥 `START_FAILED`；看 `audio_device_lost` 与 `evaluate_audio_device_health` 日志 |
| 后台切歌不生效 | 主循环是否被判为存活（`MainLoopStaleSec`）；后台线程是否在跑 |
| 人声不同步 | `get_vocal_length_ms()` 是否为 -1（OGG 无长度）；`vocal_offset_ms` 与 `audio_sync_threshold` |
| 改设置不生效要重启 | 该键是否在 `PlayerSettings.ENTRIES` 里；`apply` 类型是否匹配 |
| 播放器页一首放完不切下一首 | 是否有别的页面常驻订阅了 `midi_finished` |
| 进 MidiView 转一圈再打歌没音符 | C# 解析缓存被 LRU 挤掉；用 `ensure_parse_cache()` 兜底 |
| 只有启用音轨发声 / 回 TrackView 后仍如此 | 是否有代码把 `selected_track_configs` 同步成运行时静音；快路径是否漏了 `clear_track_channel_mutes()` + 重放（见「音轨启用 ≠ 发声」） |

## 关联文档

- `../architecture/player_intent_api.md` — 播放器分层设计（**设计稿，未实施**）
- `../architecture/architecture_overview.md` — 分层与数据主链路
- `../quickref/developer_cheatsheet.md` — API 签名
- `../quickref/pitfalls.md` — 踩坑长文（§3 播放器共享状态、§12 miniaudio 低延迟）
- `soundfont_selection_feature.md` — SoundFont 选择功能
