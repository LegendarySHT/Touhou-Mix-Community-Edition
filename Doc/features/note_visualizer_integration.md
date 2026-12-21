# 音符可视化集成说明

> 与代码核对：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22。**全链路毫秒。**

## 当前实现边界

打歌输入序列由 `KeySequenceManager` 生成，渲染由 `PlayView` + `FlowArea` 承担；
历史文档中提及的 `Game/NotesRenderer.gd` 不属于当前代码基线。

## 相关模块

- `Game/KeySequenceManager.gd` —— 序列生成与查询（C# 实现见 `CSharp/KeySequenceCore.cs`）
  - `generate_keys_async(chart_path, enabled_indices)` / `await_generate_keys(task_id)`
  - `seq_count()` / `seq_start_ms(i)` / `seq_dur_ms(i)` / `seq_lane(i)` / `seq_pitch(i)` / `seq_type(i)`
  - `seq_snapshot()`、`input_pitch_at(i)` / `input_velocity_at(i)` / `input_track_at(i)`
- `Game/NoteFallCalculator.gd`：音符下落位置计算
- `Game/PlaybackDisplay.gd`：播放位置与 tick↔ms 换算（`tick_to_ms()`）
- `UI/Views/PlayView/`：`PlayView.gd`（每帧驱动）、`FlowArea.gd`（渲染 + 判定入口）、
  `FlowNote.gd`、`NoteJudger.gd`
- `Game/ScoreCalculator.gd`：判定与计分

## 时间同步（关键）

- **全链路毫秒**。`PlayView._process()` 每帧读一次播放位置，再一次性下发：
  `flow_area.set_current_time(time_ms, render_time_ms, judge_time_ms)`。
- 每帧只读一次是硬约束：C# `get_position_ms()` 内部会递减 seek 保持帧计数，
  同帧读多次会把保持帧提前用光，且同帧各判定入口会拿到略微不同的时间。
- 三个口径的区别：
  - `time_ms`：判定/显示主钟（`PlaybackDisplay.get_position_ms()`）
  - `render_ms`：帧间平滑后的视觉钟（`PlayView._visual_time_ms`）
  - `judge_time_ms`：判定入口专用（`PlaybackDisplay.get_realtime_position_ms()`，多扣一次校准延迟）
- 停滞检测用 `get_raw_position_ms()`（音频回调钟）——判定钟已改为墙钟锚点，卡顿时不会停滞。
- **不要**混用 tick 与秒。tick 只在 `PlaybackDisplay.tick_to_ms()` 处出现。

## 预卷（开局倒计时）

倒计时在 **`PlayView._pre_roll_remaining_ms`** 主线程 `delta` 累加，显示为负时间轴；
设备与 sequencer 在预卷期间都停着。起播时机由播放器判定：
`PlaybackDisplay.begin_preroll()` / `tick_preroll()` / `end_preroll()`。
C# 侧不存在「负时间轴」机制（`PlaybackPhase.PreRolling` 已删除）。

## 集成建议

1. 数据准备：MIDI 载入后调用 `generate_keys_async()` 生成序列，`await_generate_keys()` 等完成。
2. 时间同步：渲染层统一使用毫秒时间轴，每帧一次 `set_current_time()`。
3. 判定输入：按键事件映射到当前窗口内的目标音符。
4. 结算反馈：调用 `ScoreCalculator.record_judgment()`。

## 迁移说明

若后续新增专用渲染器（例如 `NotesRenderer`），应将其作为 UI/渲染层组件，
保持 `KeySequenceManager` 负责序列数据，避免把渲染细节回写到 Core 数据模型。

## 关联文档

- `../architecture/architecture_overview.md`
- `../quickref/developer_cheatsheet.md`
- `../quickref/pitfalls.md`
