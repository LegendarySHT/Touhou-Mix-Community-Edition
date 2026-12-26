# 回放与成绩复算系统实施计划

> 状态：**Phase 0 与 Phase 1 实现并上线（2026-12-26）** — 2026-12-25 制定；2026-12-26 Windows 与 Android 真实完整局自校验通过；Phase 1 两步上传、服务端存储、影子校验与保真度汇总工具已落地并通过两端全量测试；后端 `884bc5b` 已薄发布（迁移 `AddScoreReplays` 已应用、线上冒烟通过）；待用 Phase 1 客户端采集 P1-6 真实样本后做 D-4 决策。
> 范围：客户端（本仓库）+ 服务端（`thmix-backend`）。实现时以本文件为计划唯一来源；有变更先改本文件。
> 术语：**谱面生成配置** = 一局开始时客户端实际用于生成音符序列的完整有效参数集 + 启用的 (track, channel) 集合（不是 ini 原文）。

---

## 0. 一页摘要

**目的**：玩家完成一局后，客户端在成绩上传之外再上传一份**回放**（有序的帧时钟 / 输入 / 判定参数状态流 + 本局谱面生成配置快照）；服务端用与客户端同源的确定性 C# 内核重新生成谱面、逐事件重放、重算判定与分数，并校验上报成绩。该记录同时支撑：① 回放观看；② 查看他人使用的生成配置；③ 后续的输入行为检测（反作弊）。

**已核对的关键事实（2026-12-25 读当前 main）**：

- 谱面由客户端按用户配置从 MIDI 生成（`CSharp/KeySequenceCore.cs`，无随机数），同一 MIDI 下不同玩家可以打不同谱面 —— 必须保留这种自由度。
- 判定不是 `(谱面, 输入时间戳) → 判定` 的纯函数：输入时间戳取自每帧刷新的 `_game_clock_ms`；Miss 时点、滑键接住、长条按住奖励依赖逐帧状态与屏幕几何参数。
- 服务端已持有权威 MIDI（`wwwroot/charts/{md5}.mid`），**不需要客户端再上传 MIDI**。
- 规则在最近提交里仍多次变动（如 `b3c9631` 改长条计分）→ 必须有版本号 + 共享代码，不能让服务端独立维护第二套规则。

**方案一句话**：采用 **方案 A** —— 原样记录「每帧时钟 + 输入/状态事件」的有序流，服务端逐帧重放**同一份共享 C# 内核**；不改现有手感与判定规则。

---

## 1. 已确认决策（不要再问 / 不要擅自改）

| 编号 | 决策 |
|---|---|
| D-1 | 判定复现采用 **A 方案**：记录帧时钟轨迹 + 运行时判定参数/几何快照；不做“时间线纯化”重构，不改现有手感。 |
| D-2 | 排行榜保持现状：同一 MIDI 的所有生成配置混排；**不做**“同配置榜”、不做筛选/分组/改排序口径。 |
| D-3 | 上传分两步：① `POST /api/scores` 拿 `id`；② `POST /api/scores/{id}/replay` 上传回放。 |
| D-4 | 验证结果处理节奏**待定**：先看各种干扰条件（不同机型、平台、帧率、卡顿等）下分数重算能否完整还原，再决定是否拒绝/降级。在此之前只做影子校验（只算、只记、不影响成绩）。 |
| D-5 | 回放**公开**（任何玩家可下载观看）。 |
| D-6 | **W（中途退出）不保存回放**；服务端同样拒绝给 W 成绩挂回放。 |
| D-7 | **保留谱面生成自由度**：不强制统一/标准配置；服务端按每局记录的生成配置还原该局谱面。 |

---

## 2. 目标与非目标

**目标（按落地顺序）**

1. 客户端记录 Replay v1，两步上传；服务端存储并可公开下载。
2. 服务端用共享内核还原谱面、重放输入、重算判定与分数，写入 `verifyStatus`（影子期只记录）。
3. 能力落地：查看他人生成配置（回放元数据）；自回放 → 榜单回放。
4. 数据积累后做行为检测（独立研究项，不阻塞前三步）。

**非目标（本计划不做）**

- 不改排行榜排序 / 去重 / 分组，不改 `ScoreValidator` 现有校验口径（复算与其并存，不替代）。
- 不引入统一或官方生成配置，不收窄玩家可调生成参数。
- 不做自动封禁；不把模型分当处罚依据。
- 不改音频播放链路；回放不记录音频（MIDI 可重合成，人声随谱面资源单独获取）。
- 不做帧率无关的判定重构（那是方案 B，另立项目）。

---

## 3. 代码事实与陷阱（实现前必读）

| # | 事实 | 证据（当前 main） | 对设计的影响 |
|---|---|---|---|
| 1 | 现在上传只有汇总数字：`midiHash / deviceId / totalScore / maxCombo / accuracy / pp / rank / 判定计数 / early·late / totalNotes / cleared / playDurationMs` | `Core/ScoreManager.gd:106`（`_extract_payload`）、`:164`（`_upload_score_inner`） | 回放走独立第二步，不加进原 payload；旧客户端不受影响。 |
| 2 | 服务端只做“物理上可能”的校验；`totalNotes` 等仍是客户端自报，`deviceId` 客户端自生成 | `thmix-backend/src/ThmixBackend/Services/ScoreValidator.cs:78`；`ScoreService.cs:26` 用 `chart.DurationSec` 调校验后落库 | 复算校验是新增层；不要动现有 `ScoreValidator`。 |
| 3 | 服务端持有权威 MIDI 文件 | `ChartService.cs:314` `FilePath: /charts/{hash}.mid`；`Chart.Hash` = MIDI MD5 | 回放只带 `midiHash`；校验时读自己盘上的文件并重算 MD5。 |
| 4 | 谱面生成是纯算术（无 `Random`、无超越函数），输入 = MIDI 解析结果 + 启用 (track, channel) 集合 + 17 项生成配置（`lane_count`、密度上限、各时长阈值、触键/冷却、连点与滑块连接、长条上限/缩放、手型模型、键宽/屏宽） | `CSharp/KeySequenceCore.cs:80`（`Configure`）；`Game/KeySequenceManager.gd:71`（`_capture_config`，17 项）、`:159`（缓存键含配置指纹） | 可以抽共享内核复现；仍需跨平台黄金用例确认。 |
| 5 | 配置在生成入口内部捕获，外部拿不到“本局实际使用的快照” | `Game/KeySequenceManager.gd:184-213`（`generate_keys_async` 内 `_capture_config`） | 需把本局使用的快照外露/固定，供回放头使用；不能事后再读全局配置。 |
| 6 | 判定窗口硬编码 50 / 150 / 200 / 500 ms；`config.ini` 的 `perfect_time / great_time / good_time / bad_time` **没有被判定代码读取**（只在设置页与缓存失效白名单出现） | `UI/Views/PlayView/FlowArea.gd:91`；`Game/ScoreCalculator.gd:23`；`Resources/Config/config.ini:132-141`；`UI/Views/MidiView/MidiListItem.gd:542` | 快照必须存**运行时有效值**，不能原样存档 ini；窗口常量属于规则版本。 |
| 7 | 用户设置影响选音与 Miss：`judge_criteria`、`judge_window_ms`、`judge_invalid_timing`、`check_instant_blocks_when_finger_up`、`only_perfect_instant_blocks_before_judge`、下落时间、判定线位置、`block_size`、`block_judging_width`、轨道数/键盘模式 | `FlowArea.gd:248-262`、`:337-339`、`:457`；`NoteJudger.gd:14-21`；`FlowAreaCore.cs:833` / `:926` | 这些必须进快照；且**局中可被 `EvtBus.config_changed` 改动**（`FlowArea.gd:397`）→ 事件流里要能记状态变化。 |
| 8 | 输入时间戳 = 每帧 `PlayView._process` 里 `set_current_time(_game_clock_ms)` 刷新的时钟；`_handle_press / _press_lane` 等都读 `_get_realtime_position_ms()` | `PlayView.gd:306`、`:335`；`FlowArea.gd:1668`（`set_current_time`）、`:1672`（`_get_realtime_position_ms`）、`:1166`（`_handle_press`）；`PlayView.gd:391`（`_update_game_clock_from_audio`） | **必须记录每帧时钟**才能复现输入时间戳；时钟由墙钟推进 + 音频校准，本身就受帧率/卡顿影响（记录后才能重放）。 |
| 9 | Miss 条件带 `centerY >= viewportH` 与 `invalidWindowMs`；长条尾判同理 | `CSharp/FlowAreaCore.cs:444`（`UpdateFrame`）、`:485` 一带、`:545` 一带 | Miss 时点依赖屏幕几何与下落参数 → 一并打包进判定快照。 |
| 10 | 长条按住奖励**每帧**发 `long_hold_progress`，`record_long_hold_progress` 用“进度增量 × 当前 combo 倍率”加分；长条尾判在 `_game_clock_ms >= long_end_time` 判 Perfect | `FlowArea.gd:1717-1733`、`:1239-1245`；`ScoreCalculator.gd:376` | 分数与帧采样/卡顿相关 → 逐帧重放是必要的；同一局记录必须能重算出同一分数。 |
| 11 | 局末 `_is_finishing_game` 阶段用 `delta` 继续推进时钟（等剩余音符落完 → 自然 Miss） | `PlayView.gd:301-306`；`_on_game_finished()` 在 `:1411` | 收尾阶段的 tick 也要录，否则末尾 Miss 会丢。 |
| 12 | W 会走上传；`_upload_score_on_quit` 强制 `rank = "W"` 后调用 `_upload_score_async` | `PlayView.gd:1523`、`:1538-1555` | W 不录/不传回放；服务端拒绝 W 挂回放；自动模式（`_is_auto_mode_play`）本来就不上传。 |
| 13 | `ScoreCalculator` 最近 12 个提交里计分改了多次（如 `b3c9631` 长条计分改为与持续时间绑定）；`FlowAreaCore` 判定候选也改过 | `git log -- Game/ScoreCalculator.gd` | 必须用共享内核 + 版本号 + 黄金用例，禁止服务端独立实现。 |
| 14 | 客户端与服务端的 csproj 都是 `net10.0`；`KeySequenceCore` 仅 `[GlobalClass]`/`RefCounted` 是 Godot 依赖，算法本体是纯 C#；`MidiParserNative.ParsePlain` 纯 .NET | `Touhou Mix Community Edition.csproj`、`ThmixBackend.csproj`；`CSharp/KeySequenceCore.cs:12`；`CSharp/MidiParserNative.cs:72` | 共享内核抽成 Godot-free 的 `net10.0` 类库可行。 |
| 15 | 客户端回放上传的重试语义：`ScoreView._do_upload_score()` 每次重试会重新 `upload_score`（重新 POST 成绩） | `UI/Views/ScoreView/ScoreView.gd:730-800` | 两步上传需要在上传会话状态里记住第 1 步的 `scoreId`，重试只补第 2 步，避免重复插入成绩。 |

---

## 4. 总体架构

```
客户端（Godot / GDScript + C#）
  ReplayRecorder（新增，PlayView 会话内）
      ├─ 监听 FlowArea：帧时钟（TICK）、判定入口输入（KEY/TOUCH）、判定参数/几何变化（STATE）
      └─ 开局快照：KeySequenceManager 的本局生成配置 + 启用集合；FlowArea 的有效判定参数
  ReplayEncoder → gzip 字节流
      │ ① POST /api/scores                    → scoreId
      │ ② POST /api/scores/{id}/replay        → 回放字节（二次幂等）
      ▼
服务端（ASP.NET / net10.0）
  ReplaysController → ScoreReplays 表（BLOB + 元数据）
  ReplayVerifier（BackgroundService，单并发）
      ├─ 读回放 + 读 wwwroot/charts/{md5}.mid（重算 MD5 自检）
      ├─ 共享内核 Thmix.Core：MidiParse → ChartGen（配置来自回放头）→ 比对 chartFingerprint
      └─ 共享内核：JudgeCore 逐事件重放 → ScoreCore → 与 Scores 行比对 → verifyStatus/summary
```

**共享内核 `Thmix.Core`（新，`net10.0`，零 Godot 依赖）**

| 模块 | 内容 | 来源 |
|---|---|---|
| `MidiParse` | SMF 解析为 SOA（音高/起止 tick/轨道/通道/BPM 时间线） | `CSharp/MidiParserNative.cs` 的 `ParsePlain` 部分 |
| `ChartGen` | KeySequence 生成算法 | `CSharp/KeySequenceCore.cs`（去掉 `RefCounted`/`[GlobalClass]`） |
| `JudgeCore` | 判定状态机：候选选择、命中/长条/滑键/漏击、逐帧推进 | `CSharp/FlowAreaCore.cs` 的判定部分 + `UI/Views/PlayView/FlowArea.gd` 的判定编排 + `NoteJudger` 的 C# 选择逻辑 |
| `ScoreCore` | 判定 → 连击/准度/PP/评级/总分 | `Game/ScoreCalculator.gd` |
| `ReplayV1` | 头/事件流编解码、`ChartFingerprint`、`ConfigFingerprint` | 新增 |
| `ReplaySimulator` | 把 (MIDI, 回放) 变成 判定序列 + 分数 的统一入口（客户端自校验与服务端共用） | 新增 |

**两个仓库怎么共享（默认方案，可改）**

- 权威源码放客户端仓库 `CSharp/ThmixCore/Thmix.Core.csproj`；客户端 `ProjectReference`。
- 用脚本（如 `tools/sync_thmix_core.py`）把源码同步到 `thmix-backend/src/Thmix.Core/`，并在两边写同一份 `ThmixCore.manifest.json`（逐文件 SHA-256 + 组合摘要）。后端加一条单元测试：本地 `Thmix.Core` 源码摘要必须等于 manifest；manifest 不一致即失败。
- 不用 NuGet 私服（现阶段没有基础设施）；以后稳定了再考虑打 NuGet 包。
- 版本常量放在内核：`GeneratorVersion`、`JudgeVersion`、`ScoreVersion`；**任何会改变生成结果 / 判定 / 计分的提交必须 +1**，并在回放头与服务端识别表中登记。服务端不认识的版本 → `unsupported`（不是 mismatch）。

**数值类型纪律（迁移时不许改）**

- 时钟、时间差、计分：`double`（与 GDScript 的 64 位 float 现状一致）。
- 音符时间/时长、几何、位置：保持现有 `float`（32 位，`FlowAreaCore` / `KeySequenceCore` 现状）。
- 迁移前后用黄金数据逐字段比对；只做搬运与去 Godot 化，不改公式、不改顺序、不改舍入。

---

## 5. Replay v1 数据规范（草案）

### 5.1 容器

- 文件后缀 `.thmreplay`；容器 = `gzip( magic "THMRPLY1" (8B) | u32 headerLen (LE) | UTF-8 JSON header | binary events )`。
- 全小端；客户端用 C# 侧（Thmix.Core）编码，服务端用同一套解码。
- **浮点精确性**：判定相关的 `f32` / `f64` 数字在 header JSON 里用 **IEEE-754 位模式 hex** 表示（如 `"0x3e4ccccd"` / `"0x3ff0000000000000"`），避免 JSON 十进制往返丢精度；整数字段直接用整数。
- 回放内容**不含** `deviceId`、用户名等身份信息；`token`（输入身份）在录制时重映射为局内小整数（映射表只存在客户端内存，不写回放）。

### 5.2 头部（JSON）

| 字段 | 说明 |
|---|---|
| `schemaVersion` | 1 |
| `clientVersion` | 客户端版本号（`VersionManager`，仅诊断用） |
| `platform` | `os` / `arch` / 引擎版本（诊断用） |
| `generatorVersion` / `judgeVersion` / `scoreVersion` | 共享内核版本常量 |
| `midiHash` | 与成绩一致 |
| `chartFingerprint` | 生成后音符表的 SHA-256（定义见 5.4） |
| `configFingerprint` | 生成配置 + 启用集合的 SHA-256（定义见 5.4） |
| `generation` | 生成配置（17 项，按位精确） + `enabledIndices`（权威重生成用）；`enabledPairs`（`[[track,channel],...]`，用于显示）留作 Phase 2 的增量可选字段（不改 `schemaVersion` 与 `ConfigFingerprint`） |
| `judge` | 判定有效参数与几何（字段清单见本节下方说明） |
| `claim` | 与上传成绩相同的汇总字段（不含 `deviceId`）：`totalScore / maxCombo / accuracy / pp / rank / perfect..miss / early / late / totalNotes / cleared / playDurationMs` |
| `clientSelfCheck` | 客户端本地重算结果 `{ok, diffs:[...]}`（影子期诊断用，服务端不信任它） |
| `endReason` | `finished`（W 不生成回放，不参与第 2 步上传） |

**`judge` 快照 = 开局时 FlowArea 实际传给判定内核的全部有效参数**（以迁移后 `JudgeCore` 的 `JudgeConfig` 字段清单为准），至少包含：

- 判定窗口（完美/Great/Good/Bad，ms）、`judge_mode`（NEAREST / BEST_TIMING_FIFO）、`judge_window_ms`、`judge_invalid_timing` 对应的有效窗口、`check_slide_when_finger_up`、`only_perfect_slides`；
- 选音/触摸所需：`note_judge_width`、`note_visual_width`、`lane_count`、`keyboard_mode`、视口宽高、`judge_line_y`；
- `UpdateFrame` 所需：`leadTimeMs / fallPreMs / fallSpeed / afterSpeedInv / judgeLineY / fallDistance / viewportH / longConnectCenter / invalidWindowMs`（**直接存 FlowArea 实际传入的值**，不存公式重算的派生值）。

### 5.3 事件流（二进制，按发生顺序）

| kind | 名字 | 载荷 | 语义 |
|---|---|---|---|
| `0x01` | `TICK` | `f64 timeMs` | 对应一次 `FlowArea.set_current_time(t)`；模拟端执行一帧（与 `FlowArea._process` 同序：`UpdateFrame` → 处理 core 事件（过线/漏击/自动长条/长条尾 Miss）→ 按住进度推进并结算长条尾）。**暂停期间不产生 TICK**（现状也不调用 `set_current_time`）。 |
| `0x02` | `KEY` | `i32 tokenId`、`i16 lane`、`u8 down` | 对应 `_press_lane` / `_release_lane` 的入口（键盘、鼠标键、手柄键、手柄轴边沿、MIDI 输入都汇到这里）。模拟端调用同一入口。 |
| `0x03` | `TOUCH` | `i32 touchId`、`f32 x`、`f32 y`、`u8 phase`（0 down / 1 move / 2 up） | 对应 `_gui_input` 的 `InputEventScreenTouch` / `InputEventScreenDrag` 分支：`down` 调 `_handle_press`，`up` 调 `_handle_release`，`move` 按现状连续调 `_handle_touch_drag` 与 `_handle_slide_drag`。 |
| `0x04` | `STATE` | `u32 len` + UTF-8 JSON（完整 `judge` 快照） | 开局一次全量；之后每当 `_on_config_changed` / 视口尺寸变化 / 其它会改动判定参数的操作发生后记一次新的全量快照。 |
| `0x05` | `END` | `u64 eventCount`（诊断） | 结束标记。 |

要点：

- 事件时间不单独存：`KEY` / `TOUCH` 的处理函数内部都从当前时钟取值（`_get_realtime_position_ms()`），所以模拟端按序回放 `TICK` 后时钟自然一致。
- 事件流是**唯一真源**、按全局顺序排列（不拆成“时钟数组 + 输入数组”再合并）。
- 录制起点：`_prepare_game` 完成 `build_flow_core` 之后、首次 `set_current_time` 之前；预卷的负时钟 tick 也照录（模拟端照常处理）。
- 录制终点：`_on_game_finished` 等完剩余音符、`get_snapshot()` 取值之后；收尾阶段 delta 推进的 tick（`PlayView.gd:301-306`）照录。
- 进程内被丢弃/重开（限制失败自动重试、中途退出 W、auto 模式）→ 整段丢弃。
- 事件流自洽检查（客户端）：模拟端重放后必须逐判定一致，否则写 `clientSelfCheck.ok=false` 并记日志（见 §9）。

### 5.4 指纹定义（放 Thmix.Core，客户端与服务端必须同一实现）

- `ChartFingerprint`：`SHA-256( "THMCHART1" | u32 laneCount | u32 count | 对每个音符按 seq 索引顺序：f32 start bits | f32 dur bits | i32 lane | i32 pitch | i32 type )`。
- `ConfigFingerprint`：`SHA-256( "THMCFG1" | 规范化 JSON（键按字典序；17 项配置按位精确；enabledIndices 数组）)`。
- 规范化 JSON 的序列化函数也在 Thmix.Core，避免两边 JSON 库差异。

### 5.5 比对口径（初始值；最终容差在 §9 数据出来后定）

- `claim` 与 `Scores` 行：整数字段与 `rank / cleared` **完全相等**；`accuracy`、`pp` 允许极小浮点差（第 1 步由服务端直接与库中值比对，见 §7.2）。
- 复算结果与 `Scores` 行：判定计数、`maxCombo`、`totalScore(int)`、`cleared`、`rank` 全等；`accuracy` 绝对差 ≤ `1e-9`；`pp` 绝对差 ≤ `1e-6`（初值，可调）；`playDurationMs` 是墙钟元数据，**不参与复算**。
- 逐判定（诊断用）：同一 note 的结果、类型、signed offset（ms）在 `1e-6` 内。

---

## 6. Thmix.Core 抽取（Phase 0）

**目标**：`Thmix.Core` 成为生成 / 判定 / 计分的唯一实现；客户端只留 Godot 适配壳；服务端引用同一源码。

### 6.1 文件级拆分（客户端侧）

- `CSharp/MidiParserNative.cs` → 解析核心进 `Thmix.Core.Midi`（`ParsePlain` + `MidiParseResult`）；原类保留为 Godot 适配（只负责转 Dictionary / Packed 数组与 `MidiCore` 的缓存）。
- `CSharp/KeySequenceCore.cs` → 算法与输出进 `Thmix.Core.ChartGen`；原类变薄壳（继承 `RefCounted`，转发调用；`BuildFlowAreaCore` 这种碰 Godot 的方法留壳里）。
- `CSharp/FlowAreaCore.cs` → 判定相关方法进 `Thmix.Core.Judge`（`FindBestNote`、`FindBestLaneNote`、`CollectPressCandidates`、`FindSlidesInStartRange`、`MarkJudged`、`HoldLong` / `ClearHeld` / `DragHeldLong`、`UpdateFrame` 的逐帧推进与漏击事件、连击/位置计算等）；**绘制快照相关**（`BuildSequences` / `AppendVisibleSnapshot` / 颜色）留客户端。
- `UI/Views/PlayView/FlowArea.gd` → 判定编排（`_press_lane` / `_release_lane` / `_handle_press` / `_handle_release` / `_handle_touch_drag` / `_handle_slide_drag` / `_judge_slides_*` / `_judge_note` / `_judge_long_tail` / `_check_slide_stat` / `_handle_core_events` / `_on_core_*` / 长条进度发放等）进 `JudgeCore`；FlowArea 变成“收集参数 → 调 JudgeCore → 消费结果”。
- `UI/Views/PlayView/NoteJudger.gd` → 选择逻辑以 `FlowAreaCore.FindBestNote` 为准（迁入 JudgeCore）；GDScript 仅留测试/兼容转发（如无必要直接删）。
- `Game/ScoreCalculator.gd` → `Thmix.Core.Scoring.ScoreCore`；客户端 `ScoreCalculator` 变薄壳（或 PlayView 直接调 C#）。
- 新增：`CSharp/ThmixCore/` 工程（`Thmix.Core.csproj`）、`CSharp/ThmixCore/Replay/`（ReplayV1 + Simulator）、`tests/csharp/` 测试工程（当前 `tests/csharp/` 只有 `.gitkeep`，需要建起来）。

### 6.2 迁移顺序（低风险做法）

1. 先建 `Thmix.Core` + 测试工程，把**纯函数**（MIDI 解析 → SOA、`KeySequenceCore` 生成、`ScoreCalculator`）搬进去，客户端接回；全量测试通过后再动判定。
2. 搬迁判定前，用**现有实现**录一批黄金数据（见 6.3）。
3. 判定迁入 JudgeCore；FlowArea 改为调用；逐字段对照黄金数据。
4. 全部通过后，服务端接入同一源码。

### 6.3 黄金数据（迁移前必须录）

- 来源：真实游玩（至少覆盖：纯键盘、触摸、键鼠混合；含长条/滑块/密集；`judge_criteria` 两种；`only_perfect_slides` 开/关；`check_slide_when_finger_up` 开/关；`judge_invalid_timing` 0/1/2/3 各一；不同帧率；暂停/恢复；局末收尾）。
- 内容：MIDI（或 hash + 档案）、生成配置、判定参数、事件流、逐判定序列、最终 snapshot。
- 用途：① 迁移前后结果必须逐字段全等（先以现有 GDScript/C# 实现为准）；② 之后作为 `Thmix.Core` 的回归夹具，客户端/服务端 CI 都跑。
- 存放：`tests/replay_fixtures/`（小体积的放仓库；大体积二进制放测试资源目录并记 hash）。

---

## 7. 服务端设计

### 7.1 数据模型（新表 `ScoreReplays`，只加表不改旧表）

| 列 | 说明 |
|---|---|
| `ScoreId`（PK，FK → Scores.Id，ON DELETE CASCADE） | 与成绩 1:1 |
| `SchemaVersion` / `PayloadFormat` | 回放格式版本 |
| `GeneratorVersion` / `JudgeVersion` / `ScoreVersion` / `VerifierVersion` | 内核与校验器版本（VerifierVersion 独立自增，改校验逻辑就 +1） |
| `ChartFingerprint` / `ConfigFingerprint` | 头部抄一份，便于查询/展示 |
| `PayloadSha256` / `PayloadBytes` | 内容寻址与幂等判断 |
| `Payload`（BLOB） | gzip 回放字节（v1 默认放表内；单条上限设 256 KiB 压缩后，超限直接 413） |
| `EndReason` | `finished` |
| `VerifyStatus` | `pending / verified / mismatch / unsupported / error` |
| `VerifySummaryJson` | 差异字段、计数、最大偏差、复算版本、耗时等 |
| `CreatedAt` / `VerifiedAt` | 时间 |

说明：

- 迁移只新增表 + 索引（`ScoreId` 唯一、`VerifyStatus` 索引），不动 `Scores`。
- 旧成绩没有行 → 视为“无回放/未验证”，所有旧接口行为不变。
- `DeleteOrphanedScoresAsync` 等删除成绩路径由外键级联带走回放（SQLite 需确认 `foreign_keys` 开启口径与现有迁移一致）。
- 以后体积变大再迁到文件存储（数据目录），不在 v1 做（`nas_backup.py` 只备份 db + `wwwroot/`，放表里最省事）。

### 7.2 API（新增，全部公开读）

**① 成绩上传：不变**

- `POST /api/scores` 行为、payload、响应不动；`ScoreResponse` 已带 `Id`（`ScoreDtos.cs`）。

**② 上传回放：`POST /api/scores/{id}/replay`（两步之第 2 步）**

- 请求体：`application/octet-stream`（gzip 回放）；`Content-Length` 上限 256 KiB（解压后 4 MiB 上限，防 zip bomb）。
- 身份校验：与第 1 步同一身份 —— 登录用户 `Scores.UserId == 当前用户`；匿名则请求头/查询带 `deviceId` 且等于 `Scores.DeviceId`（与现有匿名上传同一信任级别）。不一致 → 403 `replay_forbidden`。
- 校验：
  - `Scores` 行存在（404 `score_not_found`）；
  - `rank == "W"` → 400 `replay_not_allowed_for_withdrawn`（D-6）；
  - 头部 `schemaVersion` 支持（否则 400 `replay_schema_unsupported`）；
  - 头部 `midiHash == score.MidiHash`；头部 `claim` 与 `Scores` 行的对应字段一致（不一致 → 400 `replay_claim_mismatch`）；
  - `endReason == "finished"` 且 `judge.autoMode == false`（AUTO 事件流不允许作为可验证成绩上传，否则 400 `replay_invalid`）；
  - 大小限制；
  - 幂等：同 `ScoreId` 已有回放且 `PayloadSha256` 相同 → 200（重复上传成功）；不同 → 409 `replay_already_uploaded`（回放封存后不可改）。
- 成功：落库（`VerifyStatus = pending`），返回 `{ "verifyStatus": "pending" }`。
- 限流：沿用 `RateLimitPolicies.Write`（或新增 `ReplayWrite` 同额度）；与成绩上传共享 IP 额度。

**③ 下载回放：`GET /api/scores/{id}/replay`（公开）**

- 返回回放字节（`application/octet-stream`）；`ETag = PayloadSha256`，`Cache-Control: public, max-age=31536000, immutable`（封存不可变）。
- 无回放 → 404 `replay_not_found`。

**④ 回放元数据：`GET /api/scores/{id}/replay/meta`（公开，JSON）**

- 返回：`scoreId / schemaVersion / generator·judge·score·verifier 版本 / midiHash / chartFingerprint / configFingerprint / generation（17 项生成配置 + enabledIndices；enabledPairs 显示字段按上文留待 Phase 2 增量扩展）/ payloadSha256 / payloadBytes / verifyStatus / verifiedAt`。
- 这是“查看他人生成配置”的数据源；排行榜响应保持不动（D-2），客户端在用户点开某条成绩时再拉 meta。

### 7.3 复算服务 `ReplayVerifier`

形态：`BackgroundService` + 单并发信号量（SQLite 单写者；计算放后台，不阻塞上传）。队列 v1 用“轮询 `pending` 行”即可（简单、重启自愈）。

步骤：

1. 取 `pending` 回放 + 对应 `Scores` 行（W 行直接标 `error` / 跳过）。
2. 读 `wwwroot/charts/{hash}.mid`，重算 MD5 必须等于 `hash`（文件完整性自检）。
3. `Thmix.Core.MidiParse` 解析 → 按 `enabledIndices` 取子集（`enabledPairs` 映射核对待 Phase 2 补入显示字段后启用）。
4. `ChartGen.Generate(config)` → 音符表 → `ChartFingerprint` 与头部比对（不符 → `mismatch`，归因 `chart_fingerprint`）。
5. `ReplaySimulator.Run(midi, header, events)` → 逐判定序列 + 汇总；与 `Scores` 行比对（口径见 §5.5）。
6. 写 `VerifyStatus / VerifySummaryJson / VerifiedAt / VerifierVersion`。

其他：

- 生成结果缓存：`(midiHash, configFingerprint, generatorVersion)` → 音符表（进程内 LRU，容量先 64）。同一玩家反复上传相同配置直接命中。
- 版本不识别（`generatorVersion/judgeVersion/scoreVersion` 超出服务端表）→ `unsupported`，不判 mismatch；留待升级服务端或回放方升级客户端。
- 影子期（D-4 前）：**任何 verify 结果都不影响** `Scores` 的入库、排行榜可见性、PP 汇总。只在日志与 meta 里可见。
- `VerifySummaryJson` 至少含：`scoreDelta`（int）、`accuracyDiff`、`ppDiff`、`countsMismatch`、`firstJudgmentDiff`、`elapsedMs`、`note`（差异归类）。

---

## 8. 客户端设计

### 8.1 ReplayRecorder（新增）

- 归属：`PlayView` 会话内对象（随 `_prepare_game` 重新创建；不需要成为 ServiceHub 服务）。也可做成 `Core/ReplayRecorder.gd`（class_name）或 C# 辅助。
- 接口：`begin(header_inputs)` / `on_tick(time_ms)` / `on_key(token, lane, down)` / `on_touch(kind, touch_id, pos)` / `on_state(judge_snapshot)` / `finalize(claim)` → `PackedByteArray`（gzip）。
- 接入点（必须全覆盖，漏一个就会在自校验暴露）：
  - `FlowArea.set_current_time`（`:1668`）→ `on_tick`（唯一时钟入口；`PlayView.gd:306/335` 两处调用都覆盖）。
  - `FlowArea._press_lane` / `_release_lane` → `on_key`（在改状态**之前**记）。
  - `FlowArea._gui_input` 的 `InputEventScreenTouch` 分支（`:1045-1055`）与 `InputEventScreenDrag` 分支（`:1060-1066`）→ `on_touch`（drag 记一条，模拟端连续调 `_handle_touch_drag` + `_handle_slide_drag`，与现状顺序一致）。
  - `FlowArea._on_config_changed`（`:397`）里影响判定的键 / 视口尺寸变化 → `on_state`（全量快照）。
  - `init_flow_area` 结束 → `on_state`（开局全量快照）。
- 开局生成快照：`PlayView._start_generate_game_sequences`（`:1062`）调用 `KeySequenceManager.generate_keys_async` 后，把**本次实际使用的** `config`、`enabled_indices`、`timebase`、`bpm_timeline` 固定下来（新增 `KeySequenceManager.get_session_generation_snapshot()`；实现为在 `generate_keys_async` 里保存 `_session_snapshot`，随配置变化/重新生成更新）。回放头用这份快照，不再二次读取全局配置。
- 录音开关：`auto_mode` 局不录（本来也不上传）；`_limit_fail_active` 触发重试 → 丢弃当前录制；W（`_on_quit_pressed`）→ 丢弃。
- 结束：`_on_game_finished`（`:1411`）等完剩余音符、`get_snapshot()` 之后 `finalize(claim)`，把 `PackedByteArray` 与 `snapshot` 一起交给 `ScoreView.request_upload`。
- 内存：10.8k 帧 × 8B ≈ 86 KiB；输入事件约几十 KiB；可接受。录制器只追加数组，`finalize` 时才编码。
- `clientSelfCheck`：`finalize` 时用客户端侧 `ReplaySimulator` 重算并和 `snapshot` 比对，写入 `clientSelfCheck` 与日志（`GLogger.info/warning("Replay", ...)`）。

### 8.2 两步上传（`ScoreManager` + `ScoreView`）

- 新增上传会话状态（`ScoreManager` 内按 `midiHash` 或单槽）：
  `{ midiHash, snapshot, replay_blob, scoreId: 0, replay_uploaded: false }`。
- `upload_score(midi, snapshot, replay_blob = PackedByteArray())`：
  1. 现有第 1 步（查谱面 / 鉴权 / POST /api/scores）→ 成功后记 `scoreId = data.id`。
  2. 若 `replay_blob` 非空 → `POST {server}/api/scores/{scoreId}/replay`（`Content-Type: application/octet-stream`，加 `X-Device-Id` 或匿名 `deviceId` 查询参数用于归属校验）。
  3. 第 2 步失败 → 返回 `ok=false, stage="replay", scoreId=...`；重试时**跳过第 1 步**、只重发第 2 步（用同一个 `replay_blob`；服务端按 sha256 幂等）。
- `ScoreView._do_upload_score()`（`:730`）：
  - 保存 `_upload_replay`（与 `_upload_midi/_upload_snapshot` 同生命周期；离开结算页清掉）；
  - 成功判定 = 两步都成功（影子期第 2 步失败是否算“成绩上传失败”？**默认**：第 1 步成功即“成绩已上传”，第 2 步失败单独提示“回放上传失败，可重试”，不阻塞成绩展示。实现时二选一并在代码注释里对齐本行）；
  - 自动上传（`auto_upload_score=1`）与手动模式都走同一流程；离线/草稿/跳过分支保持现状（不上传回放）。
- `ServiceHub.net` 现有 `_request` 只发 JSON；回放用 `PackedByteArray` body → 走 `HTTPRequest.request_raw` 风格的新方法（参考 `_request_multipart` 的 `request_raw` 用法，`Core/NetManager.gd:414`）。

### 8.3 回放观看与配置查看（Phase 2）

- **按快照生成**：`KeySequenceManager` 新增 `generate_with_snapshot(config, enabled_indices, midi_id, ...)`（不读全局配置、不覆盖 `_session_snapshot`）；生成结果用 `build_flow_core` 或独立渲染数据喂给回放视图。缓存键复用现有 `_config_fingerprint`。
- **回放数据流**：点榜单项“回放” → `GET .../replay/meta` → `GET .../replay` → 若无本地 MIDI 先按 hash 下载（现有谱面下载链路）→ `ReplaySimulator` 离线得到逐判定时间线 → 用 `PlaybackDisplay` 正常播放音频（不走上传/不结算/不记录）、按歌曲时间驱动音符显示与判定特效；支持暂停/拖动/倍速可选。
- **只读**：回放视图不接输入判定、不写本地成绩、不触发上传。
- **自回放**（可选先行）：`finalize` 时把回放字节写本地用户数据目录（`user://` 下按 `midiHash + 时间` 命名），结算页提供“观看本局回放”，不依赖网络。
- **配置查看**：榜单项“配置” → `GET .../replay/meta` 展示 `generation` 摘要（轨道数、密度上限、时长阈值、长条上限/缩放、手型模型、连击/滑块连接、启用轨道数）；按钮“套用此配置” → 仅把 17 项生成参数写回本地配置（逐 key `ConfigManager.set_value_and_notify`，需用户确认；**不**改排行榜、不影响历史成绩）。启用 (track,channel) 是否套用另作按钮。

---

## 9. 保真度验证（D-4 的前置，先做这个再谈处置）

### 9.1 两层校验

1. **客户端自校验**（每次结算即跑，同平台）：`ReplaySimulator` 重放刚录的流 → 与内存 `snapshot` 逐字段比对 → 写 `clientSelfCheck` 与日志。失败 = 录制器漏钩子/状态没进快照（或本地实现漂移），**必须在任何上传前修掉**。
2. **服务端影子校验**（跨平台：客户端 Windows/Linux/Android vs 服务端 Linux x64）：`verifyStatus + VerifySummaryJson`。这是 D-4 的数据来源。

### 9.2 干扰矩阵（上线前要覆盖采样）

| 维度 | 取值 |
|---|---|
| 平台/架构 | Windows x64（10/11）、Linux x64、Android arm64、服务端 Linux x64 |
| 帧率 | 垂直同步开/关；上限 30 / 60 / 120 / 144 / 240 / 不限 |
| 卡顿与中断 | 后台切出/切回；CPU/GPU 高负载；长帧卡顿；音频中断恢复；暂停/恢复多次；蓝牙/音频设备切换；局中窗口缩放 |
| 设置 | `judge_criteria` 两值；`judge_window_ms` 四个选项；`judge_invalid_timing` 四个选项；两个滑键开关；`block_size` / `block_judging_width`；`note_fall_time`；`judge_line_position`；键盘 / 触摸 / MIDI / 手柄 |
| 输入与谱面 | 纯键盘、纯触摸、混合；长条密集 / 滑块密集 / 高密度 / 短曲 / 末尾长空白；自定义生成配置（含极端值，如轨道 1、密度上限 0、长条上限 0） |
| 会话边界 | 预卷；暂停跨多帧；`_is_finishing_game` 收尾 Miss；触发限制失败重试（**应无上传**）；W（**应无回放**）；auto 模式（**应无上传**） |

### 9.3 通过标准（初始目标，待实测确认）

- **正常条件**：逐判定序列完全一致（note、结果、signed offset 差 ≤ `1e-6` ms）；计数 / `maxCombo` / `totalScore(int)` / `cleared` / `rank` 全等；`accuracy` 差 ≤ `1e-9`；`pp` 差 ≤ `1e-6`；`clientSelfCheck.ok` 100%。
- **干扰条件**：不得出现系统性偏差；任何 mismatch 必须归因到四类之一并在修复后复测：① 录制遗漏（漏钩子/漏状态）② 快照缺少判定参数 ③ 跨平台浮点差异（记录具体字段与差值）④ 实现 bug。
- **明确不要求**：换一个帧率重算“同一局”等于原帧率的分数（帧率本来就会改变实际判定）；要求的是**重放该局记录 = 该局发生的判定与分数**。
- **产出**：一份保真度报告（按平台/帧率/设置分组的通过率与差异明细）+ 基于它的 D-4 决策（是否拒绝/降级/仅展示）。

### 9.4 快速自测（开发期）

- 本机：用固定 MIDI + 固定配置跑 `Thmix.Core` 黄金用例（Windows/Linux 两平台各跑一遍：本机 Windows，WSL 或后端容器 Linux）。
- 进游戏实测：正常一局；手动 `--quit-after` 不适用（需真实打完）；可用短谱面 + 自动脚本（gates 输入）加快覆盖。
- Android：至少 2 台真机（高/低帧率各一）+ 切后台/来电/蓝牙中断各一次。

---

## 10. 验证结果状态机与处置（D-4 待定）

- 状态：`pending` →（Verifier）→ `verified` | `mismatch` | `unsupported` | `error`。
- **影子期（当前默认）**：任何状态都不影响成绩入库/上榜/PP/显示。`verified` 只表示“与记录一致”，**不是“人类打的”**。
- 处置可选（D-4 决策后写回本文件并实现其中一种/组合）：
  - A. 仅记录/展示（meta 可见）；
  - B. 客户端标记（成绩/榜单项显示“已验证/未验证”，不改排序）；
  - C. 仅 `verified` 可上榜 / 或进入独立过滤（会改现有榜单口径，需明确批准）；
  - D. 上传时直接拒绝 `mismatch`（可能误伤真实成绩，需先有容差与复测数据）。
- 不选项：自动封号；凭模型分处罚。

---

## 11. 后续：输入行为检测（Phase 4 研究项，不阻塞前面）

- 定性：这是“人类输入 vs 合成/脚本输入”的分类或异常检测，**不要先把问题定义成 RL**；RL 可用作红队自博弈生成对抗样本。
- 数据前提：先积累 `verified` 的真实玩家回放（按生成配置/谱面特征分层）；早期规则启发式 + 人工复核。
- 特征草案（都需按生成配置、谱面密度与难度条件化）：
  - 时间偏差：均值、σ、偏态、自相关、是否贴合帧量化粒度（输入时间戳只取帧时钟值）；
  - 长条松手时机、滑键手势/触摸轨迹速度分布；
  - 同曲重复游玩分布、难度-表现曲线、非满分局比例、连击断裂位置分布；
  - 输入与音频时间的绝对关系（完美到 0 ms 且方差极小的序列）。
- 风险：自由生成配置让“简单谱面”天然接近完美；顶尖玩家 σ 也可以很小 → 误判成本高 → 只做风控分 + 人工复核 + 申诉，不做自动处罚；脚本会加抖动 → 持续对抗、模型需迭代。

---

## 12. 分阶段实施清单

> 粗估（非承诺）：Phase 0 2–4 人周；Phase 1 1–2 人周；Phase 2 1–3 人周；Phase 3 0.5–1 人周；Phase 4 研究项不排期。

### Phase 0 — 共享内核 + 录制器（不改上传 / 服务端）

- [x] P0-1 建 `CSharp/ThmixCore/Thmix.Core.csproj`（net10.0，无 Godot 引用）+ `tests/csharp/` 测试工程
- [x] P0-2 抽取 `MidiParse` 与 `ChartGen`（`KeySequenceCore` 纯化 + Godot 薄壳）；`KeySequenceManager` 暴露本局生成快照
- [x] P0-3 录黄金数据（现实现行为基线；已固定迁移前计分公式黄金值 + 合成 Replay v1 夹具 + Windows/Android 真实完整局自校验样本；迁移前真机逐判定基线未留存，以公式黄金值与迁移后真实对局自校验替代）
- [x] P0-4 抽取 `JudgeCore`（FlowAreaCore 判定部分 + FlowArea 判定编排 + NoteJudger）+ FlowArea 改为调用
- [x] P0-5 抽取 `ScoreCore`（ScoreCalculator）+ 客户端切到共享实现
- [x] P0-6 `ReplayV1` 编解码 + `ChartFingerprint` / `ConfigFingerprint` + `ReplaySimulator` + 单测
- [x] P0-7 客户端 `ReplayRecorder`（TICK / KEY / TOUCH / STATE 钩子 + header + gzip + claim）
- [x] P0-8 客户端自校验（finalize 时重放并比对 snapshot，写日志 + `clientSelfCheck`）
- [x] P0-9 迁移后回归：黄金数据全等 + 现有 GUT / 后端测试全绿 + 两次启动无新警告 + Windows/Android 真实完整局自校验通过（2026-12-26）
- **退出标准**：现有玩法零变化（判定/计分逐字段一致）；本机正常游玩自校验 100% 一致；`Thmix.Core` 两端源码一致（manifest 校验通过）。

**Phase 0 实施记录（2026-12-25 ~ 2026-12-26）**

- 共享内核、Godot 薄壳、`JudgeCore` / `ScoreCore` 迁移、Replay v1 编解码与录制/复算已落地；源文件与职责见 §6。
- `KeySequenceManager` 保存与当前 C# 输出严格对应的生成快照，并可直接计算实际游玩谱面的 `chartFingerprint`；录制器开局锁定该指纹，finalize 时用 `ReplaySimulator.Verify()` 同时校验谱面、配置与 claim，避免“先覆盖指纹再自检”的假通过。
- `FlowArea` 已记录 `TICK / KEY / TOUCH / STATE`；配置、窗口/轨道布局、换肤/音符宽度导致的判定几何变化都会追加完整 `STATE`。`PlayView` 在 AUTO、限制失败重试、W 退出时不保留回放。
- 自动化覆盖：`tests/csharp` 51 项（判定 19、计分 18、回放/录制/编解码/指纹、MIDI 与谱面生成）；`tests/csharp/fixtures/replay_phase0_golden.json` 固定一份合成长条局的 Replay v1 复算结果。计分黄金值按迁移前 `ScoreCalculator.gd` 公式核对；该夹具本身是迁移后生成，不能冒充迁移前真机基线。
- 自校验诊断落盘：`Game/ReplayDiagnostics.gd` 在完整局自校验失败时自动把 `.thmreplay` 写入本地 `<存储根>/ReplayDiagnostics/`（成功局仅在 `THMIX_REPLAY_DIAGNOSTICS=1/true/all` 时保存）；文件只留本地，绝不自动上传，AUTO / 限制失败 / W 退出路径不会生成。新增 `tests/unit/game/test_replay_diagnostics.gd` 4 项。
- 跨平台共享内核：同一份 `Thmix.Core` 源码分别在 Windows 与 WSL Ubuntu 24.04（.NET SDK 10.0.405）上跑 `tests/csharp`，均 51/51 通过；2026-12-26 Windows 与 Android 真机完整局均观察到 `Replay self-check passed`（见下）。
- 后端共享源：`tools/sync_thmix_core.py` 将 15 个 `.cs/.csproj` 同步到 `thmix-backend/src/Thmix.Core/` 并生成 `ThmixCore.manifest.json`（逐文件 SHA-256 + `THMIXCORE1` 组合摘要，Phase 0 时为 `70123873d103ad2755bee5ec03c742a8eb4feaaff12d261f0d328d589f07fe64`；Phase 1 拆分 `GenerateChart`/`RunWithChart` 后更新为 `728c52782f194d12d4b8e92bd3b7e23c455370b65a2ad001e78792cc0a100c98`）；`--check` 通过。后端 `ThmixBackend.sln` 已纳入 `Thmix.Core`，新增 `ThmixCoreManifestTests`（文件集合、逐文件摘要、组合摘要、`ReplaySchema == 1`），后端全量测试 713/713 通过。
- 本机验证通过：`dotnet build CSharp/ThmixCore/Thmix.Core.csproj --nologo`（0 warning / 0 error）、`python tools/run_tests.py`（C# 51/51 + GUT 257/257）、主工程编译（仅原有 56 个 MediaSession CA1416 warning）与指定 Godot 控制台启动检查（退出码 0，无 `WARNING:/ERROR:/SCRIPT ERROR/Exception`）；`python tools/sync_thmix_core.py --check` 通过（15 个文件，摘要一致）。
- **真实完整局验收证据（2026-12-26）**：
  - Windows 本机日志 `D:\Touhou Mix Dev\ThmixData\Logs\game_2026-12-26.log` L2504-L2505：`Game finished!` 后紧接 `Replay self-check passed: midi=4dd13b17fd808ac90b35e3568248278e events=5023 bytes=42024 chart=ed890e518a9042b392c3aef6e8c823eafd325d71b8221ef2dd822acc8ed18a2d config=9d89d05016df2d1a270d03b8399ce0dea1ca6fc774d2767de9dd31754a9ef2a8`。
  - Android 日志 `D:\Touhou Mix Dev\temp\game_2026-12-26.log` L884：`Replay self-check passed: midi=0c378812763cfc3badeb8beb3430c47c events=10082 bytes=71457 chart=0d5df6ac2fa0aab5e0573d31901bd80e2c24a9adc8319ccd19188395c18b54f9 config=8b3ca9ea476e4022647b1a998e44a6e1e6f901509464149d777ea0d5842a6e86`。
  - 两端日志均满足：`Replay self-check passed` 1 次、`failed` 0 次、`SCRIPT ERROR` / `Exception` / `[ERROR]` 0 次；本机存储根下无 `ReplayDiagnostics/` 失败导出，与全部通过一致。
- **Phase 0 退出标准已满足**；尚未覆盖的不同帧率/卡顿/暂停恢复及其他机型样本转入 Phase 1 的 P1-6 保真度数据采集，不阻塞进入 Phase 1。

### Phase 1 — 两步上传 + 服务端存储 + 影子校验

- [x] P1-1 迁移 `ScoreReplays` 表（§7.1）
- [x] P1-2 `POST /api/scores/{id}/replay`（鉴权/幂等/大小/W 拒绝/claim 校验）+ 测试
- [x] P1-3 `GET /api/scores/{id}/replay`、`GET .../replay/meta`（公开）+ 测试
- [x] P1-4 客户端两步上传（`ScoreManager` 会话状态 + `ScoreView` 重试语义）
- [x] P1-5 `ReplayVerifier`（BackgroundService，单并发，缓存）+ `verifyStatus / summary`
- [x] P1-6 保真度汇总报告工具（`tools/replay_fidelity_report.py` + 5 项单测）；部署与生产库空样本基线已完成；真实样本采集与 D-4 决策待进行
- **退出标准**：端到端跑通（成绩 → 回放 → 影子校验状态）；W 无回放；旧成绩/旧客户端一切照旧；单测覆盖上传/幂等/越权/超限/W。

**Phase 1 实施记录（2026-12-26）**

- 后端落库与接口：`AddScoreReplays` 迁移新增 `ScoreReplays`（`ScoreId` PK、`VerifyStatus` 索引、FK 级联删除）；`ScoreReplaysController` 提供 `POST /api/scores/{id}/replay`（`Write` 限流、256 KiB 请求上限与 4 MiB 解压上限）、公开 `GET .../replay`（ETag=`PayloadSha256`、immutable、If-None-Match 304）与 `GET .../replay/meta`。上传校验覆盖登录/匿名设备归属、W 拒绝、schema/大小/解码、`endReason=finished`、`judge.autoMode=true` 拒绝（`replay_invalid`，防止伪造 AUTO 输入流）、`midiHash`，以及头部 `claim` 与 `Scores` 行的比对（整数/rank/cleared 全等，accuracy ≤1e-9、pp ≤1e-6、playDurationMs ≤0.5 ms）；同 `ScoreId` 同 SHA-256 幂等（200），不同内容 409 `replay_already_uploaded`。
- 影子校验：`ReplayVerifierBackgroundService` 每 2 s 轮询 `pending`，进程内单并发；`ReplayVerificationService` 校验 payload/版本/谱面文件 MD5，调用共享内核重生成、重放并与 `Scores` 行比对，写 `VerifyStatus/VerifySummaryJson/VerifiedAt/VerifierVersion`，任何结果都不改 `Scores`、榜单或 PP。生成结果缓存按 §7.3 实现：`ReplayChartCache`（容量 64 LRU，键 `midiHash|configFingerprint|generatorVersion`，只缓存音符表）；共享内核 `ReplaySimulator` 拆出 `GenerateChart()` / `RunWithChart()`，原 `Run()` 入口保持不变。
- 客户端两步上传：`NetManager._request_binary()`（优先 `NetPool`，回退 `HTTPRequest.request_raw`）发送 gzip 回放；`ScoreManager.upload_score(midi, snapshot, replay_blob)` 第 1 步拿到 `data.id` 后 POST `{server}/api/scores/{id}/replay`（`Content-Type: application/octet-stream` + `X-Device-Id`，登录带 Bearer）；单槽会话按 `(midiHash, 成绩字段键, replay_blob)` 复用，第 2 步失败后重试只补传第 2 步。`ScoreView.request_upload` 传递回放字节并新增 `classify_upload_result()`；第 2 步失败时成绩仍按成功处理（发 `score_uploaded`、查排名、弹等级面板），文案「成绩已上传，回放上传失败：…」+ 重试按钮。`ScoreView._cleanup()` 递增 `_upload_generation` 并清空成绩/回放缓存；`PlayView` 仅完整非 AUTO 局传入 `_pending_replay_blob`，W 路径继续丢弃录制且不传回放。
- 保真度报告工具：`thmix-backend/tools/replay_fidelity_report.py`（标准库只读 sqlite3；`--db`、`--format markdown|json`）按平台（os/arch）、平台/版本、状态与 note 汇总通过率（overall 与 decided）、失败原因、p50/p95/max 校验耗时及 mismatch/error/unsupported 明细；5 项 Python 单测通过。部署后采集真实样本，运行本工具生成报告并做 D-4 决策。
- 验证（2026-12-26）：后端全量 `dotnet test` **745/745**（含迁移、manifest、控制器、上传/校验/缓存测试）；客户端 `python tools/run_tests.py` **C# 52/52 + GUT 266/266**（新增回放会话/分类测试 9 项）；Python 5/5；Godot 控制台启动检查退出码 0，无 `WARNING:/ERROR:/SCRIPT ERROR/Exception`；`python tools/sync_thmix_core.py --check` 通过（15 文件，摘要 `728c52782f194d12d4b8e92bd3b7e23c455370b65a2ad001e78792cc0a100c98`）；两端 `git diff --check` 干净。
- 部署（2026-12-26）：后端 `feature/replay-phase0` `884bc5b` 薄发布（`--ship-image --skip-sync`，备份 `thmix-20261226-153359`，回退点 `fcbc84c`）。`thmix-backend:884bc5b` healthy、cloudflared 未重启；`__EFMigrationsHistory` 已含 `20261226070117_AddScoreReplays` 且 `ScoreReplays` 表存在；线上 `/api/health` 200，`GET /api/scores/999999999/replay` 与 `.../replay/meta` 404 `replay_not_found`，空 body `POST .../replay` 400 `replay_invalid`；只读报告工具对生产库空样本输出正常。发布前修 Dockerfile：build 阶段 restore 前补拷 `src/Thmix.Core/Thmix.Core.csproj`（含回归测试 `tools/deploy/tests/test_dockerfile_project_refs.py`），Docker build 验证通过。
- 设计落点与待办：`enabledPairs` 显示字段未进入 Replay v1（v1 头部与 `ConfigFingerprint` 只含 17 项配置 + `enabledIndices`，足以无歧义重生成与校验；Phase 2 以增量可选字段补充显示，不改 `schemaVersion` 与指纹）；待办：用包含 Phase 1 两步上传的客户端在 Windows/Android 及不同帧率、卡顿条件下完整游玩上传，运行保真度报告，完成 D-4（§10/§15）。

### Phase 2 — 回放观看 + 配置查看

- [ ] P2-1 榜单/成绩行入口：“回放”“配置”（不改排行榜响应与排序）
- [ ] P2-2 配置展示（`meta.generation` 摘要）+ “套用此配置”
- [ ] P2-3 `KeySequenceManager` 按快照生成 + 回放视图（播放/暂停/拖动/逐判定显示，只读）
- [ ] P2-4 自回放（本地录制文件）
- **退出标准**：任意公开回放可正确观看，回放判定/分数与成绩一致；配置展示与 meta 一致。

### Phase 3 — 处置策略（待 D-4）

- [ ] 按 §10 拍板后写入本节 + 实现；回归测试与客户端展示同步

### Phase 4 — 行为检测研究

- [ ] 数据导出、特征、离线评估、影子打分、人工复核队列

---

## 13. 风险与对策

| 风险 | 说明 | 对策 |
|---|---|---|
| 录制漏路径 | 鼠标/触摸/手柄轴/MIDI/拖拽任一入口漏掉即失配 | 入口清单化（§8.1）；自校验一次一局必跑；黄金覆盖矩阵 |
| 规则迁移回归 | 判定/计分搬迁易改手感 | 先录基线、逐字段对照、迁移分步、只搬不改；黄金用例进两端 CI |
| 跨平台浮点 | `exp/log/pow` 等库函数可能有末位差异 | 判定阈值比较不含超越函数（输入时钟是记录值）；分数比较用容差；实测记录差值 |
| 规则漂移 | 客户端继续改计分/判定 | 版本常量 + 服务端版本表；不识别 → `unsupported`；同一提交必须同步内核版本 |
| 服务端成本 | 每次上传都要重生成 + 模拟 | 单并发后台队列；`(midiHash, configFingerprint)` 生成缓存；单局模拟规模小（万级 tick） |
| 存储增长 | 每局回放几十 KiB | v1 BLOB 上限 256 KiB；后续按数据量再定 GC（如只留 PB/榜单/90 天） |
| 隐私 | 回放公开 + 输入节奏可暴露习惯 | 不含 deviceId/用户名；token 局内重映射；匿名成绩回放同样匿名展示 |
| 误伤/模型 | 高端玩家时间偏差极小；自由配置下容易谱面“过于完美” | 影子期 → 人工复核 → 只做风控分，不自动处罚 |
| 上传重试重复 | 现有重试会重新 POST 成绩 | 两步上传会话状态记住 `scoreId`，只补第 2 步 |
| 兼容 | 旧客户端无回放 | 只加表加接口；旧成绩/旧客户端行为不变 |

---

## 14. 代码定位（当前 main，2026-12-25）

| 关注点 | 位置 |
|---|---|
| 上传载荷 / 上传流程 | `Core/ScoreManager.gd:106`、`:164`、`:143` |
| 结算页上传与重试 | `UI/Views/ScoreView/ScoreView.gd:676`、`:730` |
| 统一游玩钟（帧时钟） | `UI/Views/PlayView/PlayView.gd:391`（`_update_game_clock_from_audio`）、`:306`、`:335`（`set_current_time` 调用） |
| 结算 / 收尾 | `UI/Views/PlayView/PlayView.gd:1411`（`_on_game_finished`）、`:1523`（`_on_quit_pressed`） |
| 判定窗口与设置读取 | `UI/Views/PlayView/FlowArea.gd:91`、`:248-262`、`:337-339` |
| 输入入口 | `FlowArea.gd:1036-1066`（`_gui_input`）、`:1166`（`_handle_press`）、`:1248`（`_handle_release`）、`:1346`（`_handle_slide_drag`）、`:1576`（`_judge_note`）、`:1668`（`set_current_time`）、`:1672`（`_get_realtime_position_ms`） |
| 逐帧判定推进 / 漏击 | `CSharp/FlowAreaCore.cs:444`（`UpdateFrame`）、`:485` 一带、`:833`、`:926`、`:962` |
| 长条按住进度 | `FlowArea.gd:1239`、`:1717-1733`；`Game/ScoreCalculator.gd:376` |
| 计分真源 | `Game/ScoreCalculator.gd:23`、`:192`、`:249`、`:341` |
| 谱面生成配置 | `Game/KeySequenceManager.gd:27-44`、`:71`、`:159`、`:184-213` |
| 生成算法 | `CSharp/KeySequenceCore.cs:80` |
| MIDI 解析（纯 .NET 部分） | `CSharp/MidiParserNative.cs:72`（`ParsePlain`） |
| 服务端校验 | `thmix-backend/src/ThmixBackend/Services/ScoreValidator.cs:78` |
| 服务端成绩落库 | `thmix-backend/src/ThmixBackend/Services/ScoreService.cs:26` |
| 服务端上传接口 | `thmix-backend/src/ThmixBackend/Controllers/ScoresController.cs:43` |
| 服务端 MIDI 文件 | `thmix-backend/src/ThmixBackend/Services/ChartService.cs:314`（`/charts/{hash}.mid`） |
| 服务端 DTO | `thmix-backend/src/ThmixBackend/Models/ScoreDtos.cs:4`（`UploadScoreDto`）、`ScoreResponse`（含 `Id`） |

---

## 15. 开放问题（实现时逐条消掉）

- [ ] D-4：保真度数据出来后，选 §10 的哪种处置（A/B/C/D）与阈值。
- [ ] 最终容差：`accuracy` / `pp` 容差与逐判定 offset 容差的最终值（先按 §5.5 初值）。
- [ ] 回放保留策略 / GC：全量保留多久；是否只保留每玩家最佳/榜单前列。
- [x] 第 2 步失败时的结算页文案与“成功”判定：成绩成功按“成绩已上传”处理（照常刷新排名/等级面板），回放失败单独提示「成绩已上传，回放上传失败：…」并提供只补传第 2 步的重试按钮（Phase 1 已实现）。
- [ ] 自回放本地存档是否 v1 就做（建议 Phase 2）。
- [ ] 是否把“已验证/未验证”展示到榜单（D-4 之后再说；当前不做）。
- [ ] 实测复核：平均回放体积、单次验证耗时、SQLite BLOB 增长。
