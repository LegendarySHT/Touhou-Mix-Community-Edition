using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Thmix.Core.Replay;
using Thmix.Core.Scoring;

namespace Thmix.Core.Judge;

public enum JudgeResult
{
    Perfect = 0,
    Great = 1,
    Good = 2,
    Bad = 3,
    Miss = 4,
}

public enum JudgeOutputKind
{
    Judgment = 1,
    LongHoldProgress = 2,
    LimitFailed = 3,
    ManualNoteOn = 4,
    ManualNoteOff = 5,
}

public struct JudgeOutput
{
    public JudgeOutputKind Kind;
    public int NoteIndex;
    public JudgeResult Result;
    public int BlockType;
    public double TimingSeconds;
    public double SignedOffsetSeconds;
    public int LongInstanceId;
    public double LongDurationSeconds;
    public double Progress;
    public int NoteType;
    public bool TriggerVibration;
    public bool IsTailJudgment;
    public bool LightLane;
    public bool PlayTailEffect;

    public JudgeOutput()
    {
        NoteIndex = -1;
        LongInstanceId = -1;
        NoteType = -1;
    }
}

/// <summary>
/// 完整判定状态机：输入去重、按键/触摸手势、音符选择、头尾判定、滑块四规则、
/// 长条进度、AUTO/受限模式与逐帧漏击。客户端和回放模拟器调用同一入口。
/// 所有会改变时间或状态的方法都返回本次产生的有序输出，宿主只负责信号、特效和音频调度。
/// </summary>
public sealed class JudgeCore
{
    private sealed class Gesture
    {
        public float PressX;
        public float PressY;
        public double PressTimeMs;
        public float LastX;
        public float LastY;
        public double LastTimeMs;
        public int[] Lanes = Array.Empty<int>();
    }

    private readonly JudgeStateCore _state = new();
    private readonly List<JudgeOutput> _outputs = new();
    private readonly Dictionary<int, int> _pressedKeys = new();
    private readonly Dictionary<int, Vector2Value> _touchPositions = new();
    private readonly Dictionary<int, Gesture> _gestures = new();
    // 触摸位置命中轨道缓冲：复用列表避免每次移动/抬指分配数组
    private readonly List<int> _fingerLaneBuf = new();
    private readonly Dictionary<int, int> _activeHolds = new();
    private readonly List<int> _activeHoldOrder = new();
    private int[] _holdOrderBuffer = Array.Empty<int>();

    private ReplayJudgeConfig _config = new();
    private double _clockMs;
    private double _lastPressTimeMs = -1_000_000.0;
    private float _lastPressX = -1_000_000.0f;
    private float _lastPressY = -1_000_000.0f;
    private bool _lastPressWasMouse;
    private bool _limitFailActive;
    private int _autoHoldIndex;
    private bool _configured;

    public JudgeStateCore State => _state;
    public bool IsLimitFailActive => _limitFailActive;
    public double ClockMs => _clockMs;
    public ReplayJudgeConfig Config => CloneConfig(_config);

    public void SetClock(double timeMs) => _clockMs = timeMs;

    public void Configure(ReplayJudgeConfig config)
    {
        _config = CloneConfig(config);
        _configured = true;
        _clockMs = 0.0;
        _lastPressTimeMs = -1_000_000.0;
        _lastPressX = -1_000_000.0f;
        _lastPressY = -1_000_000.0f;
        _lastPressWasMouse = false;
        _limitFailActive = false;
        _autoHoldIndex = 0;
        _pressedKeys.Clear();
        _touchPositions.Clear();
        _gestures.Clear();
        _activeHolds.Clear();
        _activeHoldOrder.Clear();
        _outputs.Clear();
        ApplyGeometry(_config);
    }

    public void ApplyState(ReplayJudgeConfig config)
    {
        _config = CloneConfig(config);
        _configured = true;
        ApplyGeometry(_config);
    }

    public void LoadSequences(float[] startsMs, float[] durationsMs, int[] lanes,
        int[] pitches, int[] types)
        => _state.BuildSequences(
            startsMs,
            durationsMs,
            lanes,
            pitches,
            types,
            Math.Max(1, _config.LaneCount),
            connectLines: true);

    public JudgeOutput[] Tick(double timeMs)
    {
        BeginOutput();
        _clockMs = timeMs;
        if (!_configured || _limitFailActive)
        {
            return FinishOutput();
        }

        var eventCount = _state.UpdateFrameInto(
            (float)timeMs,
            _config.LeadTimeMs,
            _config.AutoMode,
            _config.FallPreMs,
            _config.FallSpeed,
            _config.AfterSpeedInv,
            _config.JudgeLineY,
            _config.FallDistance,
            _config.ViewportHeight,
            _config.LongConnectCenter,
            (float)_config.InvalidWindowMs);
        var events = _state.EventBuffer;
        for (var index = 0; index + 1 < eventCount; index += 2)
        {
            var kind = events[index];
            var noteIndex = events[index + 1];
            switch (kind)
            {
                case 1:
                    HandlePass(noteIndex);
                    break;
                case 2:
                    HandleMissBlock(noteIndex);
                    break;
                case 3:
                    HandleAutoLong(noteIndex);
                    break;
                case 4:
                    HandleLongTailMiss(noteIndex);
                    break;
                default:
                    throw new InvalidOperationException($"unknown judge state event: {kind}");
            }
        }

        if (_limitFailActive)
        {
            return FinishOutput();
        }

        // 复用成员缓冲拷贝一份遍历，避免每帧 ToArray 分配，同时保持插入顺序语义
        var holdCount = _activeHoldOrder.Count;
        if (_holdOrderBuffer.Length < holdCount)
        {
            _holdOrderBuffer = new int[holdCount];
        }
        _activeHoldOrder.CopyTo(_holdOrderBuffer, 0);
        for (var i = 0; i < holdCount; i++)
        {
            var tokenId = _holdOrderBuffer[i];
            if (!_activeHolds.TryGetValue(tokenId, out var noteIndex))
            {
                continue;
            }
            if ((_state.GetFlags(noteIndex) & JudgeStateCore.F_HELD) == 0)
            {
                continue;
            }
            var longEndMs = GetLongEndMs(noteIndex);
            if (_clockMs >= longEndMs)
            {
                EmitLongHoldProgress(noteIndex, longEndMs);
                JudgeLongTail(noteIndex, JudgeResult.Perfect, playTailEffect: true);
                _state.RemoveNote(noteIndex);
                RemoveActiveHold(tokenId);
            }
            else
            {
                EmitLongHoldProgress(noteIndex, _clockMs);
            }
        }
        return FinishOutput();
    }

    public JudgeOutput[] Key(int tokenId, short lane, bool down)
    {
        BeginOutput();
        if (!_configured || _limitFailActive)
        {
            return FinishOutput();
        }
        if (down)
        {
            _pressedKeys[tokenId] = lane;
            var noteIndex = JudgeNoteAtLane(lane, lane, double.NaN);
            if (noteIndex >= 0 && _state.GetType(noteIndex) == (int)BlockType.Long)
            {
                HoldLong(tokenId, noteIndex, float.NaN);
            }
        }
        else
        {
            _pressedKeys.Remove(tokenId);
            HandleRelease(tokenId, double.NaN, lane);
        }
        return FinishOutput();
    }

    public JudgeOutput[] Touch(int touchId, float x, float y, ReplayTouchPhase phase)
    {
        BeginOutput();
        if (!_configured || _limitFailActive)
        {
            return FinishOutput();
        }
        var position = new Vector2Value(x, y);
        switch (phase)
        {
            case ReplayTouchPhase.Down:
                _touchPositions[touchId] = position;
                HandlePress(touchId, position, double.NaN);
                break;
            case ReplayTouchPhase.Move:
                _touchPositions[touchId] = position;
                HandleTouchDrag(touchId, position);
                HandleSlideDrag(touchId, position, double.NaN);
                break;
            case ReplayTouchPhase.Up:
                if (_touchPositions.Remove(touchId))
                {
                    HandleRelease(touchId, double.NaN, -1);
                }
                break;
            default:
                throw new ArgumentOutOfRangeException(nameof(phase));
        }
        return FinishOutput();
    }

    private void ApplyGeometry(ReplayJudgeConfig config)
    {
        _state.ConfigureGeometry(
            Math.Max(1, config.LaneCount),
            config.LaneCenters,
            config.NoteVisualWidth,
            config.BlockHalfHeight,
            config.SlideHalfHeight,
            config.LongHeadHalfHeight,
            config.LongTailHalfHeight);
        _state.SetCurveLuts(config.BeforeCurveLut, config.AfterCurveLut);
    }

    private void HandlePass(int noteIndex)
    {
        if (_limitFailActive
            || (_state.GetFlags(noteIndex) & (JudgeStateCore.F_JUDGED | JudgeStateCore.F_REMOVED)) != 0)
        {
            return;
        }
        if (_state.GetType(noteIndex) == (int)BlockType.Slide && CheckSlideAtLine(noteIndex))
        {
            return;
        }
        if (_config.AutoMode)
        {
            AutoClick(noteIndex);
        }
    }

    private void HandleMissBlock(int noteIndex)
    {
        if (_limitFailActive
            || (_state.GetFlags(noteIndex) & (JudgeStateCore.F_JUDGED | JudgeStateCore.F_REMOVED)) != 0)
        {
            return;
        }
        var noteType = _state.GetType(noteIndex);
        if (ShouldLimitFail(JudgeResult.Miss))
        {
            BeginLimitFail(noteIndex);
        }
        _state.RemoveNote(noteIndex);
        EmitJudgment(noteIndex, JudgeResult.Miss, noteType, 1.0, 0.0, -1, false, false, false);
    }

    private void HandleAutoLong(int noteIndex)
    {
        if (!_limitFailActive)
        {
            AutoClick(noteIndex);
        }
    }

    private void HandleLongTailMiss(int noteIndex)
    {
        if (_limitFailActive
            || (_state.GetFlags(noteIndex) & JudgeStateCore.F_TAIL_JUDGED) != 0)
        {
            return;
        }
        JudgeLongTail(noteIndex, JudgeResult.Miss);
        _state.RemoveNote(noteIndex);
    }

    private void AutoClick(int noteIndex)
    {
        EmitManualNoteOn(noteIndex);
        var noteType = _state.GetType(noteIndex);
        if (noteType == (int)BlockType.Long)
        {
            JudgeNote(noteIndex, false, _clockMs, -1, JudgeResult.Perfect);
            HoldLong(_autoHoldIndex + 666, noteIndex, float.NaN);
            _autoHoldIndex++;
        }
        else if (noteType == (int)BlockType.Slide && !_config.OnlyPerfectSlides)
        {
            JudgeNote(noteIndex, false, _clockMs, (int)BlockType.Block, JudgeResult.Perfect);
        }
        else
        {
            JudgeNote(noteIndex, false, _clockMs, -1, JudgeResult.Perfect);
        }
    }

    private void HandlePress(int touchId, Vector2Value position, double inputTimeMs)
    {
        var judgeTimeMs = ResolveJudgeTime(inputTimeMs);
        bool shouldDedup;
        if (touchId == -1)
        {
            shouldDedup = Math.Abs(judgeTimeMs - _lastPressTimeMs) <= 5.0
                && position.DistanceTo(_lastPressX, _lastPressY) <= 6.0;
        }
        else
        {
            shouldDedup = _lastPressWasMouse
                && Math.Abs(judgeTimeMs - _lastPressTimeMs) <= 5.0
                && position.DistanceTo(_lastPressX, _lastPressY) <= 6.0;
        }
        _lastPressWasMouse = touchId == -1;
        _lastPressTimeMs = judgeTimeMs;
        _lastPressX = position.X;
        _lastPressY = position.Y;
        if (shouldDedup)
        {
            return;
        }

        FillFingerLanes(position.X, _fingerLaneBuf);
        _gestures[touchId] = new Gesture
        {
            PressX = position.X,
            PressY = position.Y,
            PressTimeMs = judgeTimeMs,
            LastX = position.X,
            LastY = position.Y,
            LastTimeMs = judgeTimeMs,
            Lanes = _fingerLaneBuf.ToArray(),
        };

        var halfJudge = _config.NoteJudgeWidth * 0.5f;
        var laneLo = EstimateLaneFromX(position.X - halfJudge);
        var laneHi = EstimateLaneFromX(position.X + halfJudge);
        if (laneLo > laneHi)
        {
            (laneLo, laneHi) = (laneHi, laneLo);
        }
        var candidates = _state.CollectPressCandidates(laneLo, laneHi);
        if (candidates.Length == 0)
        {
            return;
        }
        var noteIndex = _state.FindBestNote(
            position.X,
            position.Y,
            candidates,
            _config.NoteJudgeWidth,
            _config.JudgeMode,
            _config.JudgeWindowMs,
            (float)_clockMs);
        if (noteIndex < 0)
        {
            return;
        }

        var noteType = _state.GetType(noteIndex);
        if (_config.OnlyPerfectSlides && noteType == (int)BlockType.Slide)
        {
            if (Math.Abs(_state.GetStartMs(noteIndex) - judgeTimeMs) > _config.Windows.PerfectMs)
            {
                return;
            }
            EmitManualNoteOn(noteIndex);
            JudgeNote(noteIndex, true, judgeTimeMs, -1, JudgeResult.Perfect);
            return;
        }

        EmitManualNoteOn(noteIndex);
        if (noteType == (int)BlockType.Slide)
        {
            JudgeNote(noteIndex, true, judgeTimeMs, (int)BlockType.Block, null);
        }
        else
        {
            JudgeNote(noteIndex, true, judgeTimeMs, -1, null);
        }
        if (noteType == (int)BlockType.Long)
        {
            HoldLong(touchId, noteIndex, position.X);
        }
        if (_limitFailActive)
        {
            return;
        }
        if (!_config.OnlyPerfectSlides)
        {
            foreach (var lane in _fingerLaneBuf)
            {
                JudgeSlidesEnteringLane(lane, position, judgeTimeMs);
            }
        }
    }

    private void HandleRelease(int tokenId, double inputTimeMs, int releasedLane)
    {
        var judgeTimeMs = ResolveJudgeTime(inputTimeMs);
        if (releasedLane < 0 && _config.CheckSlideWhenFingerUp)
        {
            JudgeSlidesOnLift(tokenId, judgeTimeMs);
        }
        _gestures.Remove(tokenId);

        if (!_activeHolds.TryGetValue(tokenId, out var noteIndex))
        {
            return;
        }
        _state.ClearHeld(noteIndex);
        EmitLongHoldProgress(noteIndex, judgeTimeMs);

        var longEndMs = GetLongEndMs(noteIndex);
        if ((_state.GetFlags(noteIndex) & JudgeStateCore.F_TAIL_JUDGED) == 0)
        {
            if (_clockMs < longEndMs)
            {
                var remainingMs = longEndMs - judgeTimeMs;
                if (remainingMs <= _config.Windows.GoodMs)
                {
                    var tailResult = JudgeResult.Good;
                    if (remainingMs <= _config.Windows.PerfectMs)
                    {
                        tailResult = JudgeResult.Perfect;
                    }
                    else if (remainingMs <= _config.Windows.GreatMs)
                    {
                        tailResult = JudgeResult.Great;
                    }
                    JudgeLongTail(
                        noteIndex,
                        tailResult,
                        Math.Abs(remainingMs) / 1000.0,
                        remainingMs / 1000.0);
                }
                else
                {
                    JudgeLongTail(noteIndex, JudgeResult.Miss);
                    EmitManualNoteOff(noteIndex);
                }
            }
            else
            {
                EmitLongHoldProgress(noteIndex, longEndMs);
                JudgeLongTail(noteIndex, JudgeResult.Perfect);
            }
        }
        _state.RemoveNote(noteIndex);
        RemoveActiveHold(tokenId);
    }

    private void HandleTouchDrag(int touchId, Vector2Value position)
    {
        if (!_activeHolds.TryGetValue(touchId, out var noteIndex))
        {
            return;
        }
        _state.DragHeldLong(noteIndex, touchId, position.X);
    }

    private void HoldLong(int tokenId, int noteIndex, float pressX)
    {
        if (_limitFailActive)
        {
            return;
        }
        _state.HoldLong(noteIndex, tokenId, pressX);
        if (!_activeHolds.ContainsKey(tokenId))
        {
            _activeHoldOrder.Add(tokenId);
        }
        _activeHolds[tokenId] = noteIndex;
    }

    private void HandleSlideDrag(int touchId, Vector2Value position, double inputTimeMs)
    {
        if (!_gestures.TryGetValue(touchId, out var gesture))
        {
            return;
        }
        var judgeTimeMs = ResolveJudgeTime(inputTimeMs);
        var previousPosition = new Vector2Value(gesture.LastX, gesture.LastY);
        gesture.LastX = position.X;
        gesture.LastY = position.Y;
        gesture.LastTimeMs = judgeTimeMs;

        FillFingerLanes(position.X, _fingerLaneBuf);
        if (CollectionsMarshal.AsSpan(_fingerLaneBuf).SequenceEqual(gesture.Lanes))
        {
            return;
        }
        foreach (var lane in _fingerLaneBuf)
        {
            if (Array.IndexOf(gesture.Lanes, lane) < 0)
            {
                JudgeSlidesEnteringLane(lane, position, judgeTimeMs);
            }
        }
        foreach (var lane in gesture.Lanes)
        {
            if (!_fingerLaneBuf.Contains(lane))
            {
                JudgeSlidesExitingLane(lane, previousPosition, judgeTimeMs);
            }
        }
        gesture.Lanes = _fingerLaneBuf.ToArray();
    }

    private void JudgeSlidesEnteringLane(int lane, Vector2Value position, double judgeTimeMs)
    {
        var slides = _state.FindSlidesInStartRange(
            lane,
            position.X,
            _config.NoteJudgeWidth * 0.5f,
            (float)(judgeTimeMs - _config.Windows.GreatMs),
            (float)judgeTimeMs,
            true,
            true);
        foreach (var noteIndex in slides)
        {
            JudgeSlideAsSlide(noteIndex, judgeTimeMs);
        }
    }

    private void JudgeSlidesExitingLane(int lane, Vector2Value position, double judgeTimeMs)
    {
        var slides = _state.FindSlidesInStartRange(
            lane,
            position.X,
            _config.NoteJudgeWidth * 0.5f,
            (float)judgeTimeMs,
            (float)(judgeTimeMs + _config.Windows.PerfectMs),
            false,
            true);
        foreach (var noteIndex in slides)
        {
            JudgeSlideAsSlide(noteIndex, judgeTimeMs);
        }
    }

    private void JudgeSlidesOnLift(int touchId, double judgeTimeMs)
    {
        if (!_gestures.TryGetValue(touchId, out var gesture))
        {
            return;
        }
        var position = new Vector2Value(gesture.LastX, gesture.LastY);
        FillFingerLanes(position.X, _fingerLaneBuf);
        foreach (var lane in _fingerLaneBuf)
        {
            JudgeSlidesExitingLane(lane, position, judgeTimeMs);
        }
    }

    private void JudgeSlideAsSlide(int noteIndex, double judgeTimeMs)
    {
        if ((_state.GetFlags(noteIndex)
            & (JudgeStateCore.F_JUDGED | JudgeStateCore.F_REMOVED | JudgeStateCore.F_HELD)) != 0)
        {
            return;
        }
        EmitManualNoteOn(noteIndex);
        JudgeNote(noteIndex, false, judgeTimeMs, -1, null);
    }

    private bool CheckSlideAtLine(int noteIndex)
    {
        var lane = _state.GetLane(noteIndex);
        foreach (var laneValue in _pressedKeys.Values)
        {
            if (laneValue == lane)
            {
                EmitManualNoteOn(noteIndex);
                if (_config.OnlyPerfectSlides)
                {
                    JudgeNote(
                        noteIndex,
                        false,
                        _state.GetStartMs(noteIndex),
                        -1,
                        JudgeResult.Perfect);
                }
                else
                {
                    JudgeNote(noteIndex, false, double.NaN, -1, null);
                }
                return true;
            }
        }

        foreach (var touchId in _touchPositions.Keys)
        {
            if (!_gestures.ContainsKey(touchId))
            {
                continue;
            }
            var packet = _touchPositions[touchId];
            FillFingerLanes(packet.X, _fingerLaneBuf);
            if (!_fingerLaneBuf.Contains(lane))
            {
                continue;
            }
            JudgeSlideAsSlide(noteIndex, _clockMs);
            return true;
        }
        return false;
    }

    private int JudgeNoteAtLane(int laneLeft, int laneRight, double inputTimeMs)
    {
        var bestNote = _state.FindBestLaneNote(
            laneLeft,
            laneRight,
            _config.JudgeMode,
            _config.JudgeLineY);
        if (bestNote < 0)
        {
            return bestNote;
        }
        EmitManualNoteOn(bestNote);
        var noteType = _state.GetType(bestNote);
        if (_config.OnlyPerfectSlides && noteType == (int)BlockType.Slide)
        {
            var effectiveTime = ResolveJudgeTime(inputTimeMs);
            if (Math.Abs(_state.GetStartMs(bestNote) - effectiveTime) > _config.Windows.PerfectMs)
            {
                return -1;
            }
            JudgeNote(bestNote, true, inputTimeMs, -1, JudgeResult.Perfect);
        }
        else if (noteType == (int)BlockType.Slide)
        {
            JudgeNote(bestNote, true, inputTimeMs, (int)BlockType.Block, null);
        }
        else
        {
            JudgeNote(bestNote, true, inputTimeMs, -1, null);
        }
        return bestNote;
    }

    private void JudgeNote(
        int noteIndex,
        bool triggerVibration,
        double inputTimeMs,
        int blockTypeOverride,
        JudgeResult? resultOverride)
    {
        if (_limitFailActive || !_state.MarkJudged(noteIndex))
        {
            return;
        }
        var judgeTimeMs = ResolveJudgeTime(inputTimeMs);
        var timeDifferenceMs = _state.GetStartMs(noteIndex) - judgeTimeMs;
        var absoluteDifferenceMs = Math.Abs(timeDifferenceMs);
        var result = resultOverride ?? ClassifyResult(absoluteDifferenceMs);
        var timingSeconds = absoluteDifferenceMs / 1000.0;
        var signedOffsetSeconds = timeDifferenceMs / 1000.0;
        var noteType = _state.GetType(noteIndex);
        var blockType = blockTypeOverride >= 0 ? blockTypeOverride : noteType;

        if (ShouldLimitFail(result))
        {
            BeginLimitFail(noteIndex);
        }
        EmitJudgment(
            noteIndex,
            result,
            blockType,
            timingSeconds,
            signedOffsetSeconds,
            noteType == (int)BlockType.Long ? _state.GetLongId(noteIndex) : -1,
            triggerVibration,
            false,
            true);
        if (noteType != (int)BlockType.Long)
        {
            _state.RemoveNote(noteIndex);
        }
    }

    private void JudgeLongTail(
        int noteIndex,
        JudgeResult result,
        double timingSeconds = -1.0,
        double signedOffsetSeconds = 0.0,
        bool playTailEffect = false)
    {
        if (!_state.MarkTailJudged(noteIndex))
        {
            return;
        }
        if (timingSeconds < 0.0)
        {
            timingSeconds = result == JudgeResult.Miss ? 1.0 : 0.0;
        }
        EmitJudgment(
            noteIndex,
            result,
            (int)BlockType.Long,
            timingSeconds,
            signedOffsetSeconds,
            _state.GetLongId(noteIndex),
            false,
            true,
            false,
            playTailEffect);
        if (ShouldLimitFail(result))
        {
            BeginLimitFail(noteIndex);
        }
    }

    private JudgeResult ClassifyResult(double absoluteDifferenceMs)
    {
        if (absoluteDifferenceMs <= _config.Windows.PerfectMs)
        {
            return JudgeResult.Perfect;
        }
        if (absoluteDifferenceMs <= _config.Windows.GreatMs)
        {
            return JudgeResult.Great;
        }
        if (absoluteDifferenceMs <= _config.Windows.GoodMs)
        {
            return JudgeResult.Good;
        }
        return JudgeResult.Bad;
    }

    private bool ShouldLimitFail(JudgeResult result)
    {
        if (_limitFailActive || _config.AutoMode || _config.IsFinishingGame)
        {
            return false;
        }
        return _config.LimitMode switch
        {
            1 => result == JudgeResult.Bad || result == JudgeResult.Miss,
            2 => result != JudgeResult.Perfect,
            _ => false,
        };
    }

    private void BeginLimitFail(int noteIndex)
    {
        if (_limitFailActive)
        {
            return;
        }
        _limitFailActive = true;
        _outputs.Add(new JudgeOutput
        {
            Kind = JudgeOutputKind.LimitFailed,
            NoteIndex = noteIndex,
        });
    }

    private void EmitJudgment(
        int noteIndex,
        JudgeResult result,
        int blockType,
        double timingSeconds,
        double signedOffsetSeconds,
        int longInstanceId,
        bool triggerVibration,
        bool isTailJudgment,
        bool lightLane,
        bool playTailEffect = false)
    {
        _outputs.Add(new JudgeOutput
        {
            Kind = JudgeOutputKind.Judgment,
            NoteIndex = noteIndex,
            Result = result,
            BlockType = blockType,
            TimingSeconds = timingSeconds,
            SignedOffsetSeconds = signedOffsetSeconds,
            LongInstanceId = longInstanceId,
            LongDurationSeconds = longInstanceId >= 0
                ? Math.Max(0.0, _state.GetDurMs(noteIndex)) / 1000.0
                : 0.0,
            NoteType = _state.GetType(noteIndex),
            TriggerVibration = triggerVibration,
            IsTailJudgment = isTailJudgment,
            LightLane = lightLane,
            PlayTailEffect = playTailEffect,
        });
    }

    private void EmitManualNoteOn(int noteIndex)
    {
        _outputs.Add(new JudgeOutput
        {
            Kind = JudgeOutputKind.ManualNoteOn,
            NoteIndex = noteIndex,
        });
    }

    private void EmitManualNoteOff(int noteIndex)
    {
        _outputs.Add(new JudgeOutput
        {
            Kind = JudgeOutputKind.ManualNoteOff,
            NoteIndex = noteIndex,
        });
    }

    private void EmitLongHoldProgress(int noteIndex, double timeMs)
    {
        var startMs = _state.GetStartMs(noteIndex);
        var durationMs = Math.Max(0.0, _state.GetDurMs(noteIndex));
        var progress = 1.0;
        if (durationMs > 0.0)
        {
            progress = Math.Clamp((timeMs - startMs) / durationMs, 0.0, 1.0);
        }
        _outputs.Add(new JudgeOutput
        {
            Kind = JudgeOutputKind.LongHoldProgress,
            NoteIndex = noteIndex,
            LongInstanceId = _state.GetLongId(noteIndex),
            Progress = progress,
        });
    }

    private double GetLongEndMs(int noteIndex)
        => _state.GetStartMs(noteIndex) + Math.Max(0.0, _state.GetDurMs(noteIndex));

    private double ResolveJudgeTime(double inputTimeMs)
        => double.IsNaN(inputTimeMs) ? _clockMs : inputTimeMs;

    private int EstimateLaneFromX(float x)
    {
        var laneCount = Math.Max(1, _config.LaneCount);
        if (laneCount <= 1 || _config.LaneCenters.Length == 0)
        {
            return 0;
        }
        var lane = 0;
        var bestDistance = float.PositiveInfinity;
        var count = Math.Min(laneCount, _config.LaneCenters.Length);
        for (var index = 0; index < count; index++)
        {
            var distance = MathF.Abs(_config.LaneCenters[index] - x);
            if (distance < bestDistance)
            {
                bestDistance = distance;
                lane = index;
            }
        }
        return lane;
    }

    /// <summary>把横坐标 x 落点命中的轨道写入 dest（清空后填充）。</summary>
    private void FillFingerLanes(float x, List<int> dest)
    {
        dest.Clear();
        var laneCount = Math.Max(1, _config.LaneCount);
        if (laneCount <= 1 || _config.LaneCenters.Length == 0)
        {
            dest.Add(0);
            return;
        }
        var halfJudge = _config.NoteJudgeWidth * 0.5f;
        var count = Math.Min(laneCount, _config.LaneCenters.Length);
        for (var lane = 0; lane < count; lane++)
        {
            if (MathF.Abs(_config.LaneCenters[lane] - x) <= halfJudge)
            {
                dest.Add(lane);
            }
        }
    }

    private void RemoveActiveHold(int tokenId)
    {
        _activeHolds.Remove(tokenId);
        _activeHoldOrder.Remove(tokenId);
    }

    private void BeginOutput() => _outputs.Clear();

    private JudgeOutput[] FinishOutput()
        => _outputs.Count == 0 ? Array.Empty<JudgeOutput>() : _outputs.ToArray();

    private static ReplayJudgeConfig CloneConfig(ReplayJudgeConfig source)
    {
        ArgumentNullException.ThrowIfNull(source);
        return new ReplayJudgeConfig
        {
            Windows = source.Windows,
            JudgeMode = source.JudgeMode,
            JudgeWindowMs = source.JudgeWindowMs,
            JudgeInvalidTiming = source.JudgeInvalidTiming,
            InvalidWindowMs = source.InvalidWindowMs,
            CheckSlideWhenFingerUp = source.CheckSlideWhenFingerUp,
            OnlyPerfectSlides = source.OnlyPerfectSlides,
            AutoMode = source.AutoMode,
            LimitMode = source.LimitMode,
            IsFinishingGame = source.IsFinishingGame,
            NoteJudgeWidth = source.NoteJudgeWidth,
            NoteVisualWidth = source.NoteVisualWidth,
            LaneCount = source.LaneCount,
            KeyboardMode = source.KeyboardMode,
            ViewportWidth = source.ViewportWidth,
            ViewportHeight = source.ViewportHeight,
            JudgeLineY = source.JudgeLineY,
            BlockHalfHeight = source.BlockHalfHeight,
            SlideHalfHeight = source.SlideHalfHeight,
            LongHeadHalfHeight = source.LongHeadHalfHeight,
            LongTailHalfHeight = source.LongTailHalfHeight,
            LeadTimeMs = source.LeadTimeMs,
            FallPreMs = source.FallPreMs,
            FallSpeed = source.FallSpeed,
            AfterSpeedInv = source.AfterSpeedInv,
            FallDistance = source.FallDistance,
            LongConnectCenter = source.LongConnectCenter,
            LaneCenters = (float[])source.LaneCenters.Clone(),
            BeforeCurveLut = (float[])source.BeforeCurveLut.Clone(),
            AfterCurveLut = (float[])source.AfterCurveLut.Clone(),
        };
    }

    private readonly struct Vector2Value
    {
        public Vector2Value(float x, float y)
        {
            X = x;
            Y = y;
        }

        public float X { get; }
        public float Y { get; }

        public float DistanceTo(float x, float y)
        {
            var dx = X - x;
            var dy = Y - y;
            return MathF.Sqrt(dx * dx + dy * dy);
        }
    }
}
