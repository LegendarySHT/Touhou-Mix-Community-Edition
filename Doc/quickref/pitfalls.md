# 踩坑与长期规范（权威长文）

> 本文件是 `AGENTS.md` 的细节分册：`AGENTS.md` 只留高频不变式，长解释与事故复盘放这里。
> 每条格式统一为「**根因 → 正确做法 → 验证判据**」。改动对应区域时视为强制约束。

---

## 1. 键名 / 接口改名守则（教训：TMX-030 → TMX-044）

**根因**：改名只改了「调用最频繁的那条路径」，其余消费点静默降级（读不到 key 就拿默认值，
不报错），问题在很久之后才以「数据恒为 0」的形式出现。

**正确做法**：改解析结果键、字段名、方法名之前，先全仓列出消费点再动手：

```powershell
rg -n "old_key|旧键名|旧方法名" . -g "*.gd" -g "*.cs" -g "!temp/**" -g "!.godot/**"
```

- `.get("old_key")`、`["old_key"]`、`has("old_key")`、文档注释里的引用**都算消费点**。
- 改名后对**每一条真实消费路径**各验证一次，不能只验证调用最频繁的那条。

**事故实例**：`duration` → `duration_ms` 时漏改 `UI/Views/MidiView/MidiListItem.gd`，
导致全部 MIDI `duration_ms` 恒为 0 —— 时长不显示、BPM 加权异常偏高、TrackView 显示
tscn 默认文案 "99:60:60"。

**验证判据**：改名后跑一次 `python tools/run_tests.py` + 启动 `--quit-after 300`，
并手工打开受影响的每个视图确认数值非默认值。

---

## 2. 类型化数组与「缓存命中」路径守则（教训：TMX-021 → 迭代 6.1）

**根因**：未类型化 `Array` 赋给类型化数组在**运行时**才报错，解析期发现不了；
只测首次生成（MISS）通过，不代表 HIT 分支安全。

**正确做法**：

- 向类型化成员（如 `game_sequences: Array[GameSequence]`）赋值的函数，
  参数与返回值**必须显式声明同类型**。
- **缓存命中 / 复用路径必须单独测试**。`GLogger.debug("generate_keys HIT cache...")`
  是现成的命中标记，用它确认真的走了 HIT 分支。
- 深拷贝/克隆函数要明确「复制哪些字段、共享哪些对象」，并写进注释
  （如 `flow_note_ref` 为什么不复制）。

**验证判据**：同一次会话内连续进入同一视图两次（第一次 MISS、第二次 HIT），两次结果一致。

---

## 3. 播放器共享状态与视图切换（教训：TMX-045）

**根因**：播放器是全局共享的，任何视图进入时都不得假设后端已停止。
TrackView 循环播放中直接进 PlayView 曾导致 pre-roll / 跨零点状态机错乱
（判定时钟异常、位置冻结、游戏提前结束）。

**正确做法**：

- 换曲统一走 C# `LoadAndPlayCore`（`CSharp/MeltySynthPlayer.Transport.cs`）——
  它首句就 `stop()` 清空 playing / sequencer / 位置状态。不要再新增绕过它的入口。
- 页面侧统一走 `PlaybackDisplay.play_song(chart_key, mode, resume_pos_ms)`，
  `mode` 用 `PlaybackTypes.SongMode`（PLAYLIST / PREVIEW / PERFORMANCE）。
- **seek-before-play 纪律**：`resume_pos_ms` 必须在 `Play` 之前落到 sequencer，
  否则第一份渲染是曲首音频（TrackView 历史事故）。
- 预卷是 **UI 时序知识**：倒计时在 `PlayView._pre_roll_remaining_ms` 主线程累加，
  到期由 PlayView 显式起播；C# 侧 `begin_preroll/tick_preroll/end_preroll` 只负责判定起播时机。
  预卷期间设备与 sequencer 都必须停着。

**验证判据**：涉及 pre-roll / seek / 位置语义的改动，人工路径**必须**覆盖
「TrackView 播放中 → PlayView」「自然结束」「暂停恢复」「seek 后重播」四条。

---

## 3b. 「音轨启用」不得同步成静音 + 运行时静音集跨页泄漏（2026-12-07）

**根因（三层叠加，缺一不可）**：

1. C# `ApplyTrackMuteConfig` 曾在打歌（Performance）模式下把 `selected_track_configs`
   里**未启用**的 (track, channel) 全部 `set_track_channel_mute(t, c, true)` ——
   违反「启用只管音符生成」的语义（`39a5f1e` 修过一次，`6cc5f51` 又加回来）。
2. 那条门控只写 C# 的 `_mutedVirtualChannels`，**不写** `MidiData`；而 TrackView
   静音按钮的显示状态读 `MidiData` ⇒ 按钮显示"未静音"却没声音。
3. `_mutedVirtualChannels.Clear()` 全仓只有一处（`LoadMidiFile`），而 TrackView 的
   「同曲续播」快路径（`reuse_playback` / `reuse_paused`）不经过它。再加上 PlayView
   退出时先 `stop()` 再 `is_pause = true`（setter 无条件 `pause()`），后端被留在
   Paused ⇒ 快路径必命中 ⇒ 静音永久残留。

**症状特征**：从 MidiView 直开 PlayView 后，回 TrackView 仍只有启用音轨发声；
**把未发声的音轨手动静音再取消就恢复正常**（那条路会 `TryRemove` 掉残留项）。
先 TrackView 再 PlayView 不明显 —— 起点状态不同，掩盖了现象而非不存在。

**正确做法**：

- `apply_chart_audio_config` **没有 `useGameplayConfig` 参数**，不要加回来。
  `ApplyTrackMuteConfig(cfg, pairs)` 只按 `track_channel_mute_state` + `solo_pairs` 下发。
- 快路径必须显式两步：`clear_track_channel_mutes()`（清后端）→
  `_apply_persisted_track_mutes()`（按 MidiData 重放用户真正设的静音）。
- `PlayView.is_pause` 的 setter **只在 `playback_mgr.is_playing` 时**才 `pause()`。
- 新增任何「不改曲但继续用同一后端会话」的快路径时，都要问一句：
  `_mutedVirtualChannels` 会不会带过来？

**验证判据**：

- 护栏测试 3 个文件：`tests/unit/core/test_track_enable_semantics.gd`（6 例，数据层语义）、
  `tests/integration/ui/test_track_mute_leak_guard.gd`（8 例，接线源码断言）、
  `tests/integration/ui/test_track_view_mute_reapply.gd`（3 例，真调后端的行为验证）。
- 端到端探针（一次性，`temp/`）：开真库写一份「只启用 0:0」的 runtime，
  调 `apply_chart_audio_config`，断言 `pairs` 里被静音的数量为 **0**。
  修复前实测 `checked=2 muted=1`（1:1 被静音），修复后 `muted=0`。

---

## 4. C# 音频跨线程规范（教训：TMX-005）

**根因**：主线程写、音频线程读的普通 `Dictionary` / `HashSet` 会在扩容或 GC 时崩溃，
且崩在音频线程、堆栈不可读。

**正确做法**：

- 跨线程共享数据**必须**用 `ConcurrentDictionary`，或「不可变快照 + `volatile` 引用交换」；
  禁止普通 `Dictionary` / `HashSet` 跨线程裸读写。
- 跨线程标量字段先做线程模型核对再决定是否加 `volatile`
  （`double` 无法 `volatile`，需改锁或快照）；**核对结论要写进代码注释**。
- 音频线程只能通过桥接器提供的受保护路径接触合成器（`_synthLock`、
  `_volumeLinear` / `_playing` 副本），不得直接访问播放器标量字段。
- 改跨线程数据结构后，跑 `temp/iter4test` 式并发压力测试
  （无 Godot 依赖的 C# 工程，覆盖「音频线程 + 写入线程 + 快照重建」）。

**验证判据**：压力测试无异常 + 真机播放 10 分钟以上不崩。

---

## 5. 配置值类型统一（教训：迭代 1）

**根因**：`ConfigManager` 内存里的配置值可能是 int/bool（`SettingsMapper` 的 typed 值），
对 Variant 直接 `.to_lower()` 或 `value in ["1","true",...]` 会抛类型错误或静默判错。

**正确做法**：

- 一律走 `ConfigManager.parse_bool(value, default)` / `get_int` / `get_float` / `get_string`。
- 新增配置项必须在 `Utilities/SettingsMapper.gd` 登记 `value_type`；
  UI 与 `config_changed` 消费方不得假设值是字符串。
- **配置默认值的唯一来源是 `res://Resources/Config/config.ini`**，`SettingsMapper` 不写默认值。
- 配置键在整份 ini 里**全局唯一**（`ConfigManager.validate_defaults()` 会自检），
  所以 `get_*` / `set_*` 都不接受 section 参数；只有「该键不在默认 ini 里」时才需要
  `set_value_and_notify(key, value, section_hint)` 指定落点 section
  （例：`PlaybackDisplay` 的 `player_midi_linear` / `player_vocal_db` 用 `"System"`）。

**验证判据**：改完配置项后启动，`validate_defaults()` 不报错；设置页改值后重启仍生效。

---

## 6. 测试与临时诊断纪律

**权威规则在 `tests/README.md`**，这里只列最容易忘的几条：

- **正式测试一律放 `tests/`**，镜像源码目录：
  `Core/X.gd` → `tests/unit/core/test_x.gd`；`tests/unit/` 与 `tests/integration/` 是唯一两个根。
- **跑测试用 `python tools/run_tests.py`**，不要直接调 GUT —— 它把 GUT 的几种「假绿灯」变成真失败。
- **GUT 在目录不存在、脚本 Parse Error 时退出码仍是 0，并照样打印 `All tests passed!`**。
  判据必须同时满足：输出里有 `Run Summary` 段；`Tests` 计数 > 0 且等于 `Passing Tests`；
  没有 `Failed to load script` / `SCRIPT ERROR: Parse Error`；退出码为 0。
- GUT 里 `ServiceHub.started` 恒为 `false`，`ServiceHub.service("X")` 返回 `null`；
  要测 Manager 请自己 `new()` 后手动 `add_child`，或在 `integration/` 里显式走启动流程。
- 临时诊断日志必须带 `TEMP DIAG` 标记，验证完成后移除；一次性脚本放 `temp/`（已 gitignore）。
- headless `-s` 模式下 autoload 标识符（`EvtBus` 等）在脚本**预编译期不可见**，
  须运行时 `load()` 被测脚本；`:=` 对 Variant 方法返回值无法推断类型，需显式类型标注。
- 新增 `class_name` 脚本后须先跑一次 `--import` 重建全局类缓存，否则报 "Identifier not declared"。
- headless 跑完会改写 `.csproj`（SDK 版本 / 换行），收尾记得 `git checkout` 还原。

---

## 7. 存储根可迁移（2026-11 架构变化）

**根因**：Android 上 `user://` 落在 `Android/data/<pkg>/files`，卸载即丢；
玩家要求把数据放到公共目录。

**正确做法**：

- 一切用户数据路径都从 `PathHelper` 取：`get_storage_root()` / `get_files_dir()` /
  `get_charts_dir()` / `get_soundfont_dir()` / `get_user_config_path()` …
  **不要**自己拼 `user://files/...`。
- `PathHelper.get_storage_root()` 会在首次读取时**非破坏性**探测
  `storage_pointer.ini` 并注入 override —— 这是为了让「早于 `StorageManager` 的 autoload」
  （典型是 `ThemeMGR`）也能读到正确路径。校验/迁移仍归 `StorageManager.recover_and_resolve()`。
- 迁移走 `StorageManager.migrate()` + 日志文件 `storage_migration_journal.json`，
  失败要能按 journal 回滚；搬完置 `needs_full_rescan`，由 `FileSystemManager` 全量重扫。
- 公共目录必须写 `.nomedia`（`PathHelper.ensure_nomedia_guard()`），否则相册会被谱面封面灌满。

**验证判据**：切换存储根 → 重启 → 主题/收藏/谱面全部还在；旧根不残留可迁移文件。

---

## 8. GDScript 全局类缓存与 autoload 加载顺序

**根因**：`PlaybackTypes` 曾因 `.godot/global_script_class_cache.cfg` 缺项，
在**解析期**就报 "Identifier not declared"，整个 autoload 加载失败 = 游戏起不来。

**正确做法**：

- 被 autoload 依赖的类型，优先在文件里用
  `const PlaybackTypesLib := preload("res://Game/PlaybackTypes.gd")` 显式 preload，
  不依赖全局类表（`Game/PlaybackDisplay.gd` 就是这么做的，注释里有完整复盘）。
- 新增 `class_name` 后先 `--import` 再运行。
- 删/改类名后若出现「幽灵报错」，删 `.godot/global_script_class_cache.cfg` 让它重建。

**验证判据**：冷启动（删 `.godot` 后首次 import + 启动）无 "Identifier not declared"。

---

## 9. 后端全局信号必须由「活跃页」订阅

**根因**：`MeltySynth.midi_finished` / `vocal_finished` / `audio_device_*` 由播放后端发出，
**不区分是谁在放**。若消费方在 `_ready()` 里常驻订阅，就会跨页误触发。

**事故实例**：PlayView 常驻订阅 `midi_finished` → 播放器页一首放完 → PlayView 的
`_on_game_finished()` 被触发 → 内部把后端停掉 → 播放器页不再自动切下一首。

**正确做法**：这类信号在 `state == 本页对应状态` 时建立订阅、离开时解除；
handler 内部再判一次「当前播放是否归本页驱动」（双保险，防状态切换时序窗口）。

**验证判据**：播放器页播放中切到各视图再切回，曲目不被中断、列表能自动推进。

---

## 10. Godot 布局：Minimum Size 会反向撑破父容器（2026-10-11 实测，4.7.x）

**机制**：锚点布局的 Control 算出的宽度只是**下限**，实际宽度会被
`get_combined_minimum_size()` 顶高；`VBox → HBox → 若干按钮` 这条链上，
容器的最小宽度会把子项的最小宽度**累加**上来，超过可用宽度就溢出父节点，
溢出方向由 `grow_horizontal` 决定（`BOTH=2` 会左右各溢出一半）。

**实测无效的手段**（别重复踩）：`SIZE_SHRINK_BEGIN/CENTER/END`（对 BoxContainer 非主轴无效、
且改不了 `custom_minimum_size`）、`layout_mode = 3`（Uncontrolled）、
`clip_contents`（只裁绘制，rect 照旧溢出）。`HFlowContainer` 能把「累加」降成「取最宽单项」，
单项超宽时仍溢出。

**唯一可靠做法**：在中间插一层**纯 Control**（非 Container，`mouse_filter=2`、
`clip_contents=true`、必要时给 `custom_minimum_size.y`），把会变宽的那一行装进去。
纯 Control 不累加子节点最小尺寸（`VirtualList` 的 `PlList` 是同款：20 个行子节点，minsize 仍为 0）。
已用于 `MusicPlayerView.tscn` 的 `PlColumn/PlCtrlRow`。

**排查口诀**：怀疑某个 Column/Container 越界时，顺着子节点打印
`get_combined_minimum_size()` 与父容器可用宽度比对；复现就把某个子节点的
`custom_minimum_size.x` 临时调到 1200。

---

## 11. 粒子精灵表常驻 VRAM（已修）

**根因**：`FlowArea.prewarm_spark_packs()` 在开局前把整张精灵表 `load()` 进
`ParticleManager` 的纹理缓存，离开打歌页后从不释放；此前唯一清理路径是
`MemoryGC` 的后台内存压力回收。实测一局打歌后常驻 **56 MiB**
（`Diamond-Rainbow` / `Diamond-Orange` / `BoxBurst`，占进程视频内存 43%）。

**现状**：已在 `PlayView._on_state_changed` 离开 `PLAY_VIEW` 的统一清理分支里补
`ParticleMGR.clear_texture_cache()`（去 `SCORE_VIEW` 也释放）。
代价是重试时多约 0.2s 预热，收益是结算页省 56 MiB。

**教训**：新增「开局预热」类资源加载时，必须同时想清楚**谁在什么时候释放它**。

---

## 12. miniaudio 低延迟约束（改音频输出前必读）

**根因**：音频不走 Godot 总线，而是经 `addons/miniaudio` 原生库直连设备；
period / 缓冲 / 采样率的任何改动都会直接体现在手感上，且部分组合会让 Godot 与 miniaudio
争抢同一设备。

**硬约束**：手动触发（`trigger_note_on`）到出声的延迟须 **< 10ms**。

**平台差异**（`CSharp/MeltySynthPlayer.cs`）：

| 平台 | 后端 | period | 说明 |
|---|---|---|---|
| Windows 共享模式（默认） | WASAPI | 480 帧（≈10ms） | 设备延迟 ~15ms；可与 Godot AudioServer 共存 |
| Windows 独占模式 | WASAPI | 128 帧（≈2.7ms） | 设备延迟 ~4ms；**与 Godot AudioServer 冲突** |
| Android | AAudio | `_desiredBufferFrames` | `SetAAudioExclusive(true)` |
| 其他 | — | `min(_desiredBufferFrames, 256)` | |

**环境变量**（仅调试用，不要写进发布配置）：

- `MINIAUDIO_SAMPLE_RATE`：覆盖默认采样率（默认 96000，独占模式 48000）
- `MINIAUDIO_EXCLUSIVE=1`：启用 WASAPI 独占模式

**独占模式的坑**：启用后必须同时设 `audio/driver/driver="Dummy"`，否则会刷
"Device was unplugged" 警告；且独占模式虽然 period=128 能成功，但可能**没声音**
（设备端点被 invalidate）。

**设备原生率**：桥建好后要把 `maBridge.ActualSampleRate` 记进 `_detectedDeviceSampleRate`，
下次重建直接沿用 —— 不要再退回用 `AudioServer.GetMixRate()` 判断，否则每次整桥重建
都会误判「采样率变了」并重置 sequencer。

**验证判据**：改音频参数后，进打歌页手动打几拍确认无明显延迟；Windows 上切输出端点
（插拔耳机）后声音仍正常；Android 上切前后台后声音仍正常。

---

## 13. 沙箱内跑 Godot 会崩

**根因**：Godot 在受限沙箱里启动会崩溃，尤其是 `--headless --script` 配合管道/重定向
捕获输出的形式（如 `2>&1 | Select-Object -Last 40`）。

**正确做法**：所有 Godot 启动/验证命令都在沙箱外执行。DSH 下调用 shell 工具时设
`sandbox_permissions="danger-full-access"` 并附 `justification`，等批准再跑。
**不要**为了规避沙箱而改写、拆分命令或在沙箱内重试。
（注意：`require_escalated` 是 Codex 的参数名，DSH 没有这个值。）

**验证判据**：命令一次跑通且能拿到 stdout；出现 `[sandbox: file access denied]` 说明是策略拒绝，不是命令问题。

---

## 14. 人声「装配 ≠ 起播」：准备动画期间人声先唱（2026-12-13）

**症状**：带人声音频的谱面，进打歌页 → 歌曲信息面板 / 准备动画阶段人声就已经唱起来，
动画结束 MIDI 开始播放的瞬间人声"对上了"（听感上是跳了一下）。

**根因**：`LoadAndPlayCore`（Performance 只装配不起播）→ `apply_chart_audio_config` →
`ApplyChartVocal` 末尾**无条件** `if (offsetMs >= 0) ma.PlayVocal()`。
而设备在更早的 `PlayView._prepare_game` 里已被 `prewarm_audio_device()` 开流
（C# 只调 `_audioOutput.Play()`，_Process 照跑但 sequencer 未起播 → MIDI 静音）。
native 的 `vocal_mix` 在 C# `dataCallback` **之后**执行，只看 `vocalPlaying` 标志，
于是人声立刻出声；而没有任何人把它按回去：

- `PlayView.is_pause = true` 只在 `playback_mgr.is_playing` 时才 `pause()`，装配阶段是 false；
- `play()` / `pause()` / `resume()` 本身都不碰人声；
- `prepare_vocal_playback()` 是空实现 `pass`；
- `begin_preroll()` 只 `prewarm_audio_device()`；
- `_renderMuted`（换曲静默门）拦不住：门在 C# 回调里，人声在它之后混。

offset<0（人声落后）本来没事：偏移门控 `TickVocalOffsetGateInCallback` 会把它按回去。

**正确做法**（`CSharp/MeltySynthPlayer.cs`）：

- `ApplyChartVocal` 只负责"就位"（装载 + 定位 + 音量 + 偏移门控），起播条件带上会话状态：
  `bool startVocalNow = offsetMs >= 0.0 && (_currentSongMode != (int)SongMode.Performance || playing);`
- 真正起播收敛到 **`play()` 的同一调用栈**：`play()` 末尾调 `StartVocalWithPlayback()`
  （判据与 `TickVocalSync` 的「没在播就 Resume」一致：已装载 / 未被用户关闭 /
  未 seek 挂起 / 未自然唱完 / 落后时未到 |offset|）。
  不能只靠下一帧的 `TickVocalSync`：预卷提前量只有 150ms 量级。
- **不要**在 GDScript 侧补 `pause_vocal` 补丁 —— 装配与起播的边界必须由 C# 会话状态判定，
  否则换曲 / 音源重载 / 后台推进每条路径都要各自补一次。

**判据**：`PlayView` 打开 `play_ready_animation=1`，带人声谱面在面板与准备动画期间应完全无声；
进度归零的瞬间人声与 MIDI 同时进入。同时回归：TrackView 试听、播放器页背景自动换曲、
音源重载后继续播、曲终原地重启、暂停/恢复。

**回归护栏**：`tests/integration/ui/test_vocal_start_state_guard.gd` 用源码断言锁住这三根线
（起播条件带会话状态 / `play()` 同栈拉起 / 不得复活已唱完的人声）。GUT 跑不到 C# 音频线程，
行为测试覆盖不到这条不变式，只能靠它防回退。

## 15. 客户端 HTTP 连接复用：HTTPRequest 不能 keep-alive（2026-12-24）

**症状**：客户端到服务器延迟高（游戏内显示上千毫秒）、间歇性连接失败，手动重连又常常能连上；
健康检查、接口调用、封面加载每个请求都慢一截。

**根因**：Godot 4.8 `HTTPRequest` 完成一次请求就走 `_request_done()` → `cancel_request()` →
`client->close()`，不能跨请求复用连接。旧代码每个请求 `HTTPRequest.new()`，每次重做 DNS +
TCP + TLS；`HttpImageLoader` 里「Slot 复用连接」的注释是错误假设。

**做法**：高频小请求统一走 `Core/NetworkPool.gd` → `CSharp/HttpConnectionPool.cs`
（`SocketsHttpHandler` 连接池，优先 HTTP/2 多路复用）。`NetManager._request`、
`VersionManager.check_for_updates`、`HttpImageLoader` 已接入；池不可用时自动回退原
`HTTPRequest` 路径。大文件流式下载与 multipart 草稿上传保留 `HTTPRequest`。

**不要**：

- 不要在 `load().new()` 出来的 C# 节点上依赖 `[Signal]`（本项目实测不注册）；C# 侧只写
  `ConcurrentDictionary`，GDScript 每帧 `take_result` 轮询。
- 不要在后台线程碰 Godot 对象 / `CallDeferred` 闭包（见第 4 节）。
- 不要用 `JSON.parse_string()` 解析可能无效的响应体（引擎会 push 一条 ERR_FAIL，GUT 记为
  Unexpected Errors）；用 `JSON.new().parse()` 判错误码。
- 不要给 `HttpClient.Timeout` 设短值；每个请求用独立 CTS（`CancelAfter(timeoutMs)`）。

**细节**：`Doc/features/client_network_pool.md`；**回归护栏**：
`tests/integration/core/test_network_pool.gd`（本机 TCPServer 实测两次连续请求只建 1 条连接）。

---

## 相关文档

- `Doc/quickref/developer_cheatsheet.md` — 常用 API 速查
- `tests/README.md` — 测试放置规则（权威）
- `Doc/architecture/player_intent_api.md` — 播放器分层设计（**设计稿，未实施**，勿当现状）
