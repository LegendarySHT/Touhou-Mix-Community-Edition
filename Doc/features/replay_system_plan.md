# 回放与成绩复算系统实施计划

> 状态：**Phase 0 与 Phase 1 实现并上线（2026-12-26）** — 2026-12-25 制定；2026-12-26 Windows 与 Android 真实完整局自校验通过；Phase 1 两步上传、服务端存储、影子校验与保真度汇总工具已落地并通过两端全量测试；后端已发布（含 413 回放上限与 `cooldown_seconds` 修复；迁移 `AddScoreReplays` 已应用）；21:24 已确认并修复 `cooldown_seconds` 漏写回放头导致的跨端谱面复算分叉（见 §9.3.1）；21:53 Android 真机新样本 Score 639 首次得到服务端 `verified / scoreDelta=0`；**D-4 暂缓，回放校验继续仅作影子记录，不影响成绩/榜单/PP，等待线上自然样本积累后再研究异常与处置。**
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
| D-4 | **暂缓决策（2026-12-26）**：继续只做影子校验与数据收集，回放校验暂不起任何成绩处置作用（不拒绝、不降级、不改分、不影响榜单/PP/上传结果）。先让服务端收集一段时间的线上自然样本，之后依据 `verifyStatus / VerifySummaryJson` 着重排查异常数据，再决定是否需要处置以及采用何种策略。 |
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
- 增量生成参数 `near_note_slide_window_seconds` 默认 `0`。解码时缺失字段按 `0`，规范化输出在值为 `0` 时省略该键，因此旧回放仍得到原有字节和指纹；非零值按 f32 位模式写入并参与指纹。现有 `THMCFG1` 前缀保持不变，不重写历史回放。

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
| `Payload`（BLOB） | gzip 回放字节（v1 默认放表内；单条上限设 2 MiB 压缩后 / 16 MiB 解压后，超限直接 413） |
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

- 请求体：`application/octet-stream`（gzip 回放）；`Content-Length` 上限 2 MiB（解压后 16 MiB 上限，防 zip bomb）。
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
  1. 只 `await` 第 1 步（查谱面 / 鉴权 / POST /api/scores），成功后记 `scoreId = data.id` 并**立即返回**；返回的 `ok` 只代表成绩已入库。
  2. 若 `replay_blob` 非空 → 在 `ScoreManager` 节点上启动独立后台协程 `POST {server}/api/scores/{scoreId}/replay`（`Content-Type: application/octet-stream`，加 `X-Device-Id` 或匿名 `deviceId` 查询参数用于归属校验）；协程不 `await`，离开结算页后仍继续。
  3. 回放后台失败只记日志，不改变成绩成功结果，也不计入 `is_upload_in_flight()`；`_replay_session` 仍保留，同一 `(midiHash, 成绩字段, replay_blob)` 再次上传时只补传回放（服务端按 sha256 幂等）。
- `ScoreView._do_upload_score()`（`:730`）：
  - 保存 `_upload_replay`（与 `_upload_midi/_upload_snapshot` 同生命周期；离开结算页清掉）；
  - 成功判定 = 成绩第 1 步成功。成绩 POST 完成后立刻更新“成绩上传成功”、刷新排名并弹出等级面板；回放继续后台上传，不再让结算页等待或提示回放失败；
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
- **产出**：一份保真度报告（按平台/帧率/设置分组的通过率与差异明细），作为 D-4 暂缓期间异常排查与未来处置决策的依据。

### 9.3.1 P1-6 Android 样本差异调查记录（2026-12-26）

> 结论更新（21:24）：根因已确认是回放编码漏写第 17 项生成配置 `cooldown_seconds`，不是 Android/JIT/浮点差异。以下按时间保留历史排查记录，其中“不是配置序列化”等阶段性判断已被本节末尾的根因结论推翻。

- 生产库首批 4 条 Android/arm64 回放（ScoreId 625–628）均为 `mismatch / chart_fingerprint`，录制头里的 `clientSelfCheck.ok` 均为 `true`；其中 3 条同时出现判定/分数差异，627 只有谱面指纹差异。
- 已排除生成器算法内的常见跨运行时来源：4 首 MIDI 无重复排序键/悬空配对/同 tick Tempo 冲突；FMA、多种舍入、flush-to-zero、CoreCLR、桌面 ARM64 Mono 8、APK 自带 .NET 10 Mono（JIT 与解释器）、QEMU `-cpu max` 以及 Android 16 + ARM64 翻译环境均不能改变 4 条原始谱面数组。APK 自带 `Thmix.Core.dll` 与当前源码 Release 构建在这 4 条输入上的输出也逐字节一致。
- **2026-12-26 17:2x 的新 APK 样本（ScoreId 631/632）推翻了“旧包”结论**：两局头部 `clientSelfCheck.ok=true`，`configFingerprint` 与服务端一致，但服务端重算 `chartFingerprint` 仍不同（631 服务端 `adbcc6a9…` vs 头部 `c9b12d37…`；632 `f58b6c32…` vs `e9e62f3f…`）。631 判定总数 925→925，但 perfect 916→911、good 0→2、miss 0→3；632 判定总数 1871→1865，perfect 1773→1663、miss 7→68、maxCombo 838→265。
- 已排除的输入差异：632 本机 `song.mid` 与线上 `GET /api/charts/{hash}/file` 逐字节相同（MD5 `465153ec…`，27718 B）；回放 JSON 浮点位模式往返不改变配置（`configFingerprint` 两端一致）；对 `TickToMs` / `CalcLaneX` 做显式 FMA 变体在 631/632 上不改变结果。桌面 CoreCLR 加 APK 自带 `Thmix.Core.dll` 可稳定复现服务端的两个指纹。
- 当前判断：同一份程序集在真机 Android/arm64 .NET 10 Mono 上运行（运行时生成与自校验彼此一致）与在桌面/QEMU 宿主上运行会生成不同谱面；分叉发生在生成器的浮点/结构化决策（排序匹配、密度淘汰），不是录制漏事件或配置序列化。已把本地谱面数组诊断设为正常对局常开（临时代码，不依赖环境变量或标记文件）：录制成功启动后，把本局实际谱面音符数组（与桌面 harness 同二进制格式）和 `timebase`/`bpmTimeline` 写入**当前设备存储根**下的 `ReplayDiagnostics/chart_<短MIDI>_<短指纹>_<nonce>.bin/.json`（自定义存储位置也遵循设置）。下次真机样本可直接与桌面 `raw_harness` 输出逐字节 diff，定位是 JIT 层级差异还是 FP 语义差异；之后决定在生成器内做位级确定化并升 `generatorVersion`。诊断文件只留本地、绝不上传；影子模式与既有 6 条样本保持不变。
- **ScoreId 634 真机样本（18:05 落盘）进一步缩小范围**：手机谱面指纹 `d547e7ff749f…`，桌面/QEMU 重算为 `f07d1626bef3…`；两端均有 866 个音符/判定，只有 33 个音符槽位的 `lane` 不同，`startMs` / `durationMs` / `pitch` / `type` 全部一致。首个最终谱面差异是 `note[64]`（`t=12871.249023 ms`、pitch 71、原轨 11）：手机 lane 6，桌面 lane 11。这个时刻只是首次“最终轨道”差异，不能当作首次触点分配分歧。33 个槽位中，手机保持原轨 7 个、桌面保持原轨 15 个、两边都移动 11 个。
- 634 已排除：历史 Debug/Release 与多个旧 APK 的 `Thmix.Core.dll`、APK 内 Android Mono 运行时程序集/本地库、`monovm_execute_assembly` 与 Godot 实际使用的 `coreclr_initialize + coreclr_create_delegate` 入口差异、QEMU 下多种 ARM CPU 型号、RN/FZ/DN/FZ+DN 浮点模式，以及 `max_touch_count=1`（单触点会得到 705 个音符与另一指纹，不匹配手机的 866 个音符）。13.2 s 轨迹里能形成硬可行分配的 4 个批次，最优/次优代价差最低仍为 3770.418；这些明确胜出的匹配不可能被普通末位舍入翻转。其余批次是硬约束无解后回退软约束，现有轨迹尚未完整记录软代价边际。
- **仍未证明的关键点**：尚未取得手机当时实际加载的 `Thmix.Core.dll` 身份，因此不能把剩余原因直接断言为 CPU/JIT；仍需区分“手机安装包/程序集与本地 APK 不同”和“同程序集在真机运行时走了不同的边界状态/结构化决策”。诊断 JSON 现已增加：`Thmix.Core` 的程序集全名/版本、MVID、可读时的文件 SHA-256、已加载同名程序集清单、.NET/OS/架构、动态代码能力、生成配置、引擎版本、CPU 名/核数。诊断二进制生成后会用该 JSON 与 APK 内程序集对照；这一步仍只写设备本地存储根，不参与谱面生成、上传或校验。本次取证 APK SHA-256 为 `4e0d65bbd5179364282a319ce29fbe1170ab7aca418c0626a3e4149046b00de6`，包内 `Thmix.Core.dll` MVID 为 `d4728c44-40a2-4060-b039-661af309d6ce`，可据此直接判断手机报告的 MVID 是否来自该包。
- **20:43/20:44 两条新样本关闭“装错内核”这一大分支**：手机 JSON 报告 `Thmix.Core` MVID = `d4728c44-40a2-4060-b039-661af309d6ce`，与取证 APK 完全一致；.NET 10.0.2 / Android API 34 / Arm64 / SM8250，17 项生成配置也一致。两条实际谱面分别为 1265 和 695 个音符，看似矛盾；但该曲简介明确写“普通版开启 Track1、困难版开启 Track1,2”。把同一 APK 内 `Thmix.Core.dll` 放到 Windows 复算：全部（Track1+2）得到 `132706b7a20c…`，仅 Track1 得到 `43c29128046f…`，与手机两个指纹逐字一致。因此这两局是主动切换生成输入后的合法差异，不是跨平台分叉，也证明该内核在真机与 Windows 上至少对这两条输入完全一致。
- 下一步做单变量定点复测：手机继续使用当前取证 APK，重新游玩 Score 634 对应 MIDI `bd5d4297…`，保持与 18:05 样本相同的生成配置，并且只启用 **Track1 / Channel 0**（634 回放头的 920 个启用索引全部属于 `1:0`），不再切 Track。确认新谱面是否仍为 `d547e7ff749f…`，还是恢复为 Windows/QEMU 的 `f07d1626bef3…`。若仍分叉，再按阶段轨迹定位；若恢复一致，则原样本更可能来自当时的旧安装包/旧进程，而不是一个可稳定复现的运行时问题。客户端诊断代码现已补记完整 `enabledIndices`，将在下一次导出 APK 时生效；后续不再需要从音符数量推断启用了哪些轨道。
- **20:58 定点复测已确认可稳定复现**：仍用同一取证安装包、MVID `d4728c44-…`、.NET 10.0.2 / Android API 34 / SM8250、相同 17 项配置，只开 Track1 后连续两局都生成 `d547e7ff749f…`；四份 634 诊断 `.bin` 的 SHA-256 同为 `018730b520c266aa856f4d37cba3a31bce867b6263571485c76c63fe0d1866ba`。所以这不是旧包/旧进程偶发现象，当前 APK 已具备稳定复现条件。整曲桌面代价轨迹还发现 81.800 s 的一个软约束最优/次优差仅 `0.000244`，但它晚于最早最终轨道差异（12.871 s），不能单独解释全部现象；更早的触点状态/可行性边界仍需轨迹确认。
- 下一取证包在生成器内临时记录 `BUILD`（块序列）、每次 `COST`（hard/soft 双代价逐位模式）、`ASSIGN/TOUCH`（分配、降级类型、触点状态）、`DENSITY/REPOS/FINAL` 阶段数组，并从 `KeySequenceCore` 写到同目录 `.trace.txt`。桌面同一 634 输入在开启插桩时仍为 `f07d1626bef3…`，轨迹约 209 KB；手机若仍为 `d547…`，可直接找第一条不同的代价/分配/状态，若反而变成 `f07d…`，则说明插桩改变了 JIT 代码生成、问题属于代码生成敏感型。取证 APK 为 `dist/THMIX-CE-replay-trace-20261226-210754-debug.apk`，SHA-256 `eb63a1889b20b9bad06b9d25548229fbede64650aeba6a1ed2afe7321e0e2afa`，包内插桩核心 MVID `79df17bb-5b63-4d7d-8d4e-ab68e690b3c6`。该插桩只为 APK 取证，生成后已从工作区撤回，共享内核 `sync_thmix_core --check` 继续通过。
- **21:24 根因确认（修正前述“不是配置序列化”的阶段性结论）**：`ReplayJson.WriteGeneration/ReadGeneration` 漏写了第 17 项生成配置 `cooldown_seconds`。真机实时生成使用配置 `0.2 s`（`0x3e4ccccd`），但旧回放头序列化时省略该字段；桌面/服务端解码后该字段回到默认值 `0`，于是相同 MIDI、相同输入和其余 16 项配置也重算出不同谱面。这不是 Android/JIT/CPU/浮点差异，生成器在这份输入上是跨平台一致的。直接证据：① 634 回放头 `generation` 只有 16 项，没有 `cooldown_seconds`，而手机诊断 JSON 明确记录 `0.2`；② 原回放头解码得到 `cooldown=0`，重算为桌面指纹 `f07d1626bef3…`，只补回 `0.2` 后重算逐字节得到手机指纹 `d547e7ff749f…`；③ 两端轨迹的首处原始差异在 `t=1085.562866 ms`，该批块与 touch1 距上次按下的间隔为 `178.570984 ms`：手机按 `0.2 s` 冷却判不可行，桌面因解码为 `0` 判可行，时间与逻辑完全吻合；④ 旧 `configFingerprint` 也未包含 `cooldown_seconds`，因此 `0` 与 `0.2` 得到同一个 `3c3030c1…`，配置指纹没有发现这个漏项。
- **修复与回归（21:24）**：共享内核 `ReplayJson` 已把 `cooldown_seconds` 纳入回放头写出、读入和 `ConfigFingerprint`；634 补写 `0x3e4ccccd` 后经新编解码端到端重生成得到 `d547e7ff749f…`，新配置指纹为 `c4d4576c17288f2122beac949275d21d674b69d5437df8b791c73ea8a3b5f488`。C# 回归新增“缺字段拒绝”及“cooldown 影响配置指纹”断言，客户端 C# 53/53 通过。旧版客户端写出的缺字段 v1 回放现在会因 `missing required property: cooldown_seconds` 被拒绝，不能再用作跨平台保真度证据；需要安装修复后的客户端重新游玩并上传。此前基于这些旧样本得到的 `mismatch / chart_fingerprint`（包括 ScoreId 625–634）都受该漏项影响，D-4 判定前必须重新采集。
- **21:39 修复包与后端已就绪**：新 Android 调试包为 `dist/THMIX-CE-replay-cooldown-fix-20261226-213607-debug.apk`（185,353,485 字节，SHA-256 `64d3687991435980a457ddcccb8df6dda6c29b254b71abe15089f32eb6502e55`，versionCode 645）；`check_export.py --platform android`、APK v2 签名校验均通过，包内 `assets/.godot/mono/publish/arm64/Thmix.Core.dll` 已含 `cooldown_seconds` 字符串。后端已用当前工作区源码薄发布为 `thmix-backend:83455c9-dirty-12262139`（同时含此前的 413 回放上限修复与本次 `cooldown` 修复），21:39 切换后 healthy，备份 `/vol2/thmix-backup/thmix-20261226-213919`，`cloudflared` 未重启；容器内 `Thmix.Core.dll` SHA-256 `e6ac9e1e6d4ce74ffcba4c1f40a0541735dc10a8c23fa974dcf9a57166f23317`，且包含 `cooldown_seconds`，公网 `/api/health`、谱面接口均 200。用 634 的真实输入在补回 `cooldown=0.2` 后跑完整 `ReplaySimulator.Run + Verify`，`verifyDiffs` 为空。下一步：在 Android 安装该新包，完整游玩并上传一局，确认服务端产生新的 `verified` 样本后再继续 D-4。
- **21:53 首个修复后真机有效样本（Score 639）**：Android 新包完成一局 MIDI `bd5d4297…`，客户端回放头为 `clientVersion=1.0.0.645`、`cooldown_seconds=0x3e4ccccd (0.2)`、`chartFingerprint=d547e7ff749f…`、`configFingerprint=c4d4576c17288f2122beac949275d21d674b69d5437df8b791c73ea8a3b5f488`，`clientSelfCheck.ok=true`，payload 140,874 字节、866 最大连击、总分 102,229；设备诊断 `chart_bd5d4297_d547e7ff749f_60803171.json`（21:50:39）报告 `MVID=cb763232-420e-484c-825f-48b4ca491fe1`、.NET 10.0.2 / Android / SM8250、920 个启用索引且 `cooldown=0.2`。线上 `POST /api/scores/639/replay` 返回 200，影子校验日志为 `status=verified note=ok scoreDelta=0`（耗时 95 ms）；回放元数据确认 `verifyStatus=verified`、`payloadSha256=08f298dc…`、生成配置含 `cooldown_seconds: 0.2`。这证明修复后 Android 真机与 Linux 服务端重新生成、判定和计分逐项一致，旧样本（625–638）的 miss/mismatch 不再用于保真度统计，后续继续覆盖不同机型/帧率/卡顿等矩阵。

### 9.3.2 回放 413 记录（2026-12-26）

- 新 APK 第 633 局（MIDI `e812954f…`，时长 316990 ms，SS）第 2 步上传返回 `413 replay_too_large`。当时上限为 256 KiB 压缩 / 4 MiB 解压；相邻 632（244.5 s）已 246129 B、631（193.7 s）180443 B，633 正常增长必然超过 256 KiB。
- 处置：服务端 `ReplayLimits` 与客户端共享 `ReplayCodec` 统一上调为 **2 MiB 压缩 / 16 MiB 解压**（`[RequestSizeLimit]`、`Content-Length` 预检、流式读取与解码共用同一上限），新增控制器回归测试 `Upload_BodyAboveOld256KiBLimit_IsNotRejectedAsTooLarge`（300 KiB 请求不再返回 413）。后端回放相关测试 34/34、客户端 C# 52/52 通过；改动后 `ThmixCore` 组合摘要 `fd956d2973cdfcb88dcd987b18319cdd49a273afdc8b138528e68be886341620`。
- 633 的回放字节仍在客户端结算页会话中：新后端发布后，在结算页点“重试”可只补第 2 步回放上传（未重启游戏时）；否则需重打一局。成绩本身已入库，不受影响。

### 9.4 快速自测（开发期）

- 本机：用固定 MIDI + 固定配置跑 `Thmix.Core` 黄金用例（Windows/Linux 两平台各跑一遍：本机 Windows，WSL 或后端容器 Linux）。
- 进游戏实测：正常一局；手动 `--quit-after` 不适用（需真实打完）；可用短谱面 + 自动脚本（gates 输入）加快覆盖。
- Android：至少 2 台真机（高/低帧率各一）+ 切后台/来电/蓝牙中断各一次。

---

## 10. 验证结果状态机与处置（D-4 暂缓）

- 状态：`pending` →（Verifier）→ `verified` | `mismatch` | `unsupported` | `error`。
- **影子期（当前默认）**：任何状态都不影响成绩入库/上榜/PP/显示。`verified` 只表示“与记录一致”，**不是“人类打的”**。
- **D-4 暂缓（2026-12-26 决定）**：保持上述影子模式继续采集线上自然样本；当前不设置自动拒绝、降级、隐藏、扣分或通知。后续定期用保真度报告查看 `verified / mismatch / error / unsupported` 分布与异常样本，再围绕异常单独研究根因和处置。修复前缺 `cooldown_seconds` 的旧样本（625–638）不纳入新阶段正常样本统计。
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
- 自校验诊断落盘：`Game/ReplayDiagnostics.gd` 在完整局自校验失败时自动把 `.thmreplay` 写入本地 `<存储根>/ReplayDiagnostics/`（成功局仅在 `THMIX_REPLAY_DIAGNOSTICS=1/true/all` 时保存）；文件只留本地，绝不自动上传，AUTO / 限制失败 / W 退出路径不会生成。另有临时谱面数组诊断（常开，不依赖环境变量或标记文件）：正常对局录制成功启动后，把本局实际谱面音符数组与 `timebase`/`bpmTimeline` 导出到**当前设备存储根**的 `ReplayDiagnostics/`（见 §9.3.1）；同样只留本地。`tests/unit/game/test_replay_diagnostics.gd` 5 项。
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
- [x] P1-6 保真度汇总报告工具（`tools/replay_fidelity_report.py` + 5 项单测）；部署与生产库空样本基线已完成；真实样本持续影子收集中，D-4 按 2026-12-26 决定暂缓
- **退出标准**：端到端跑通（成绩 → 回放 → 影子校验状态）；W 无回放；旧成绩/旧客户端一切照旧；单测覆盖上传/幂等/越权/超限/W。

**Phase 1 实施记录（2026-12-26）**

- 后端落库与接口：`AddScoreReplays` 迁移新增 `ScoreReplays`（`ScoreId` PK、`VerifyStatus` 索引、FK 级联删除）；`ScoreReplaysController` 提供 `POST /api/scores/{id}/replay`（`Write` 限流、2 MiB 请求上限与 16 MiB 解压上限，见 §9.3.2）、公开 `GET .../replay`（ETag=`PayloadSha256`、immutable、If-None-Match 304）与 `GET .../replay/meta`。上传校验覆盖登录/匿名设备归属、W 拒绝、schema/大小/解码、`endReason=finished`、`judge.autoMode=true` 拒绝（`replay_invalid`，防止伪造 AUTO 输入流）、`midiHash`，以及头部 `claim` 与 `Scores` 行的比对（整数/rank/cleared 全等，accuracy ≤1e-9、pp ≤1e-6、playDurationMs ≤0.5 ms）；同 `ScoreId` 同 SHA-256 幂等（200），不同内容 409 `replay_already_uploaded`。
- 影子校验：`ReplayVerifierBackgroundService` 每 2 s 轮询 `pending`，进程内单并发；`ReplayVerificationService` 校验 payload/版本/谱面文件 MD5，调用共享内核重生成、重放并与 `Scores` 行比对，写 `VerifyStatus/VerifySummaryJson/VerifiedAt/VerifierVersion`，任何结果都不改 `Scores`、榜单或 PP。生成结果缓存按 §7.3 实现：`ReplayChartCache`（容量 64 LRU，键 `midiHash|configFingerprint|generatorVersion`，只缓存音符表）；共享内核 `ReplaySimulator` 拆出 `GenerateChart()` / `RunWithChart()`，原 `Run()` 入口保持不变。
- 客户端两步上传：`NetManager._request_binary()`（优先 `NetPool`，回退 `HTTPRequest.request_raw`）发送 gzip 回放；`ScoreManager.upload_score(midi, snapshot, replay_blob)` 第 1 步拿到 `data.id` 后 POST `{server}/api/scores/{id}/replay`（`Content-Type: application/octet-stream` + `X-Device-Id`，登录带 Bearer）；单槽会话按 `(midiHash, 成绩字段键, replay_blob)` 复用，第 2 步失败后重试只补传第 2 步。`ScoreView.request_upload` 传递回放字节并新增 `classify_upload_result()`；第 2 步失败时成绩仍按成功处理（发 `score_uploaded`、查排名、弹等级面板），文案「成绩已上传，回放上传失败：…」+ 重试按钮。`ScoreView._cleanup()` 递增 `_upload_generation` 并清空成绩/回放缓存；`PlayView` 仅完整非 AUTO 局传入 `_pending_replay_blob`，W 路径继续丢弃录制且不传回放。
- 保真度报告工具：`thmix-backend/tools/replay_fidelity_report.py`（标准库只读 sqlite3；`--db`、`--format markdown|json`）按平台（os/arch）、平台/版本、状态与 note 汇总通过率（overall 与 decided）、失败原因、p50/p95/max 校验耗时及 mismatch/error/unsupported 明细；5 项 Python 单测通过。部署后持续采集真实样本，定期运行本工具生成报告排查异常；D-4 暂缓。
- 验证（2026-12-26）：后端全量 `dotnet test` **745/745**（含迁移、manifest、控制器、上传/校验/缓存测试）；客户端 `python tools/run_tests.py` **C# 52/52 + GUT 266/266**（新增回放会话/分类测试 9 项）；Python 5/5；Godot 控制台启动检查退出码 0，无 `WARNING:/ERROR:/SCRIPT ERROR/Exception`；`python tools/sync_thmix_core.py --check` 通过（15 文件，摘要当时为 `728c52782f194d12d4b8e92bd3b7e23c455370b65a2ad001e78792cc0a100c98`；上限调整后为 `fd956d2973cdfcb88dcd987b18319cdd49a273afdc8b138528e68be886341620`，见 §9.3.2）；两端 `git diff --check` 干净。
- 部署（2026-12-26）：后端 `feature/replay-phase0` `884bc5b` 薄发布（`--ship-image --skip-sync`，备份 `thmix-20261226-153359`，回退点 `fcbc84c`）。`thmix-backend:884bc5b` healthy、cloudflared 未重启；`__EFMigrationsHistory` 已含 `20261226070117_AddScoreReplays` 且 `ScoreReplays` 表存在；线上 `/api/health` 200，`GET /api/scores/999999999/replay` 与 `.../replay/meta` 404 `replay_not_found`，空 body `POST .../replay` 400 `replay_invalid`；只读报告工具对生产库空样本输出正常。发布前修 Dockerfile：build 阶段 restore 前补拷 `src/Thmix.Core/Thmix.Core.csproj`（含回归测试 `tools/deploy/tests/test_dockerfile_project_refs.py`），Docker build 验证通过。
- 设计落点与待办：`enabledPairs` 显示字段未进入 Replay v1（v1 头部与 `ConfigFingerprint` 只含 17 项配置 + `enabledIndices`，足以无歧义重生成与校验；Phase 2 以增量可选字段补充显示，不改 `schemaVersion` 与指纹）；待办：继续用 Phase 1 客户端在 Windows/Android 及不同帧率、卡顿条件下自然游玩上传，持续运行保真度报告排查异常；D-4 暂缓（§10/§15）。

### Phase 2 — 回放观看 + 配置查看

- [ ] P2-1 榜单/成绩行入口：“回放”“配置”（不改排行榜响应与排序）
- [ ] P2-2 配置展示（`meta.generation` 摘要）+ “套用此配置”
- [ ] P2-3 `KeySequenceManager` 按快照生成 + 回放视图（播放/暂停/拖动/逐判定显示，只读）
- [ ] P2-4 自回放（本地录制文件）
- **退出标准**：任意公开回放可正确观看，回放判定/分数与成绩一致；配置展示与 meta 一致。

### Phase 3 — 处置策略（D-4 暂缓）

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
| 存储增长 | 每局回放几十至几百 KiB | v1 BLOB 上限 2 MiB（压缩后）；后续按数据量再定 GC（如只留 PB/榜单/90 天） |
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
- [x] 第 2 步失败时的结算页文案与“成功”判定：成绩成功按“成绩已上传”处理（照常刷新排名/等级面板）；结算页只等待成绩 POST，回放改为 `ScoreManager` 后台续传，回放失败只记日志、不阻塞/不吓阻玩家退出（2026-12-26 合回前调整，见 §16）。
- [ ] 自回放本地存档是否 v1 就做（建议 Phase 2）。
- [ ] 是否把“已验证/未验证”展示到榜单（D-4 之后再说；当前不做）。
- [ ] 实测复核：平均回放体积、单次验证耗时、SQLite BLOB 增长。

---

## 16. 合回 main 前体验调整与性能实测（2026-12-26）

### 16.1 上传顺序：成绩优先、回放后台

- `ScoreManager.upload_score()` 现在在成绩 `POST /api/scores` 成功并取得 `data.id` 后立即返回；`ScoreView` 按原逻辑更新描述文本、刷新排名、弹出等级/经验面板。
- 回放字节交给 `ScoreManager` 的独立后台协程继续 `POST /api/scores/{scoreId}/replay`，不阻塞 UI，也不计入成绩上传中的 `_uploading_hashes`；玩家离开结算页或继续操作不会影响已入库成绩，回放协程仍留在 `ScoreManager` 上继续发送。
- 回放失败不再覆盖“成绩上传成功”状态，只在 `ScoreMGR` 日志记录；旧 `replay_failed` 归类与提示分支保留兼容但正常流程不会触发。W（中途退出）仍丢弃回放、只传 W 成绩。
- 回归测试 `tests/integration/core/test_score_upload_order.gd` 用挂起的假回放请求锁定时序：`upload_score()` 返回时回放尚未完成，放行后后台协程才完成。

### 16.2 诊断数据总开关

- 新增配置 `save_replay_diagnostics`（`[General]`，默认 `1` 开启；设置页「常规 → 保存回放诊断数据」可关闭）。
- 开启时保持现有行为：每局谱面诊断照常落盘；完成局自校验失败回放默认落盘，成功局仍仅在 `THMIX_REPLAY_DIAGNOSTICS=1/true/all` 时落盘。
- 关闭后 `PlayView` 不写谱面数组/元数据诊断，`ReplayDiagnostics.maybe_dump()` 也不写回放诊断（包括失败局）；不影响回放录制与上传。

### 16.3 回放记录性能实测（桌面基准，真实 Android 样本 634）

测试对象：MIDI `bd5d4297…`、866 个判定、时长约 6 分钟的真实回放，事件 23,593 个（TICK 21,862 / TOUCH 1,729 / STATE 2），回放压缩后约 143.6 KiB（旧样本 634，仅在基准内存中补写 `cooldown_seconds=0.2` 以适配新内核，事件流与音符数不变）。环境：Windows 桌面、Godot 4.8 Mono 控制台 headless、.NET 10.0.102（不是 Android 真机绝对耗时）。

| 项目 | 实测 | 说明 |
|---|---|---|
| 录制追加（C# `ReplayRecorder`） | 全曲中位约 4.0–4.2 ms（100 次） | 23,593 事件整局合计；不是每帧 |
| GDScript→C# 录制桥接 | 23,593 事件中位约 12.7–21.4 ms/整曲；单次 `Tick` 中位约 0.38–0.45 µs | 同环境空循环基线约 0.024 µs/次 |
| 每帧录制增量（60 FPS） | 约 0.4 µs / 帧，占 16.67 ms 帧预算约 0.002% | 连续游玩过程的可感知卡顿很难由这里造成 |
| 开局谱面诊断落盘 | 中位约 2.7–3.8 ms / 局（23 KiB 文件） | 每局开始一次；受新开关控制；Android 存储可能更慢 |
| 结算 Finalize（重生成 + 回放 + 校验 + gzip） | 中位约 35–70 ms / 局（不同预热状态），偶发 100 ms+ | 每局结束一次；与回放体积/判定数相关，不在游玩中持续发生 |

结论：连续游玩期间录制本身每帧仅增加约 0.4 µs（另有输入/状态事件时才追加），不足以解释持续掉帧；若体感卡顿发生在开局或曲终，更可能对应一次性诊断落盘（约 3–4 ms 桌面）与结算 Finalize（约 35–70 ms 桌面），可在真机上用 0/1 帧时间对比继续复核。基准脚本为临时工具（`temp/`，不入库）。
