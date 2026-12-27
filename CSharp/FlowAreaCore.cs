using Godot;
using System;
using Thmix.Core.Judge;
using Thmix.Core.Replay;

/// <summary>
/// GDScript 到 Thmix.Core.Judge.JudgeStateCore 的兼容适配壳。
/// 所有音符运行态、位置计算、候选选择与判定状态均在共享纯 .NET 内核中。
/// </summary>
[GlobalClass]
public partial class FlowAreaCore : RefCounted
{
    public const int F_REMOVED = JudgeStateCore.F_REMOVED;
    public const int F_JUDGED = JudgeStateCore.F_JUDGED;
    public const int F_CAN_JUDGE = JudgeStateCore.F_CAN_JUDGE;
    public const int F_HELD = JudgeStateCore.F_HELD;
    public const int F_PASSED = JudgeStateCore.F_PASSED;
    public const int F_TAIL_JUDGED = JudgeStateCore.F_TAIL_JUDGED;

    public const int SNAP_HEADER = JudgeStateCore.SNAP_HEADER;
    public const int REC_STRIDE = JudgeStateCore.REC_STRIDE;
    public const int EDGE_STRIDE = JudgeStateCore.EDGE_STRIDE;
    public const int REC_IDX = JudgeStateCore.REC_IDX;
    public const int REC_TYPE = JudgeStateCore.REC_TYPE;
    public const int REC_COLOR = JudgeStateCore.REC_COLOR;
    public const int REC_X = JudgeStateCore.REC_X;
    public const int REC_CX = JudgeStateCore.REC_CX;
    public const int REC_CY = JudgeStateCore.REC_CY;
    public const int REC_HALF = JudgeStateCore.REC_HALF;
    public const int REC_HEAD_CY = JudgeStateCore.REC_HEAD_CY;
    public const int REC_HEAD_HALF = JudgeStateCore.REC_HEAD_HALF;
    public const int REC_TAIL_CY = JudgeStateCore.REC_TAIL_CY;
    public const int REC_TAIL_HALF = JudgeStateCore.REC_TAIL_HALF;
    public const int REC_BODY_TOP = JudgeStateCore.REC_BODY_TOP;
    public const int REC_BODY_H = JudgeStateCore.REC_BODY_H;
    public const int REC_BODY_REF_LEN = JudgeStateCore.REC_BODY_REF_LEN;
    public const int REC_START = JudgeStateCore.REC_START;

    private readonly JudgeCore _judge = new();
    private JudgeStateCore _core => _judge.State;

    public void ConfigureJudge(Godot.Collections.Dictionary config, bool reset)
    {
        var parsed = ReadJudgeConfig(config);
        if (reset)
        {
            _judge.Configure(parsed);
        }
        else
        {
            _judge.ApplyState(parsed);
        }
    }

    public void SetJudgeClock(double timeMs) => _judge.SetClock(timeMs);

    // 判定输出以扁平数值数组跨桥：每条输出占 JUDGE_OUT_STRIDE 个 double，空输出返回空数组
    public const int JUDGE_OUT_STRIDE = 14;
    public const int OUT_KIND = 0;
    public const int OUT_NOTE_INDEX = 1;
    public const int OUT_RESULT = 2;
    public const int OUT_BLOCK_TYPE = 3;
    public const int OUT_TIMING_SECONDS = 4;
    public const int OUT_SIGNED_OFFSET_SECONDS = 5;
    public const int OUT_LONG_INSTANCE_ID = 6;
    public const int OUT_LONG_DURATION_SECONDS = 7;
    public const int OUT_PROGRESS = 8;
    public const int OUT_NOTE_TYPE = 9;
    public const int OUT_TRIGGER_VIBRATION = 10;
    public const int OUT_IS_TAIL_JUDGMENT = 11;
    public const int OUT_LIGHT_LANE = 12;
    public const int OUT_PLAY_TAIL_EFFECT = 13;

    public double[] TickJudge(double timeMs)
        => ConvertOutputs(_judge.Tick(timeMs));

    public double[] KeyJudge(int tokenId, int lane, bool down)
        => ConvertOutputs(_judge.Key(tokenId, checked((short)lane), down));

    public double[] TouchJudge(int touchId, float x, float y, int phase)
        => ConvertOutputs(_judge.Touch(touchId, x, y, (ReplayTouchPhase)phase));

    public string GetJudgeStateJson()
        => ReplayStateCodec.Serialize(_judge.Config);

    public void BuildSequences(float[] starts, float[] durs, int[] lanes, int[] pitches,
        int[] types, int laneCount, bool connectLines)
        => _core.BuildSequences(starts, durs, lanes, pitches, types, laneCount, connectLines);

    public void SetConnectLinesEnabled(bool enabled) => _core.SetConnectLinesEnabled(enabled);
    public void SetCurveLuts(float[] before, float[] after) => _core.SetCurveLuts(before, after);

    public void ConfigureSpawn(int laneCount, float[] laneCenters, float noteVisualWidth,
        float[] typeColors, float[] laneColors, byte[] laneHasColor,
        float blockHalf, float slideHalf, float longHeadHalf, float longTailHalf)
        => _core.ConfigureSpawn(laneCount, laneCenters, noteVisualWidth, typeColors,
            laneColors, laneHasColor, blockHalf, slideHalf, longHeadHalf, longTailHalf);

    public int GetSequenceCount() => _core.GetSequenceCount();
    public int GetJudgmentCount() => _core.GetJudgmentCount();
    public int GetActiveCount() => _core.GetActiveCount();
    public void ClearSequences() => _core.ClearSequences();
    public void RefreshActiveColors() => _core.RefreshActiveColors();

    public int[] UpdateFrame(float currentTimeMs, float leadTimeMs, bool autoMode,
        float fallPreMs, float fallSpeed, float afterSpeedInv, float judgeLineY,
        float fallDistance, float viewportH, bool longConnectCenter, float invalidWindowMs)
        => _core.UpdateFrame(currentTimeMs, leadTimeMs, autoMode, fallPreMs, fallSpeed,
            afterSpeedInv, judgeLineY, fallDistance, viewportH, longConnectCenter, invalidWindowMs);

    public void UpdateLimitPositions(float animTimeMs, float fallPreMs, float fallSpeed,
        float afterSpeedInv, float judgeLineY, float fallDistance, float viewportH,
        bool longConnectCenter)
        => _core.UpdateLimitPositions(animTimeMs, fallPreMs, fallSpeed, afterSpeedInv,
            judgeLineY, fallDistance, viewportH, longConnectCenter);

    public int GetFlags(int idx) => _core.GetFlags(idx);
    public bool MarkJudged(int idx) => _core.MarkJudged(idx);
    public bool MarkTailJudged(int idx) => _core.MarkTailJudged(idx);
    public bool RemoveNote(int idx) => _core.RemoveNote(idx);
    public void HoldLong(int idx, int touchId, float pressX) => _core.HoldLong(idx, touchId, pressX);
    public void ClearHeld(int idx) => _core.ClearHeld(idx);
    public bool DragHeldLong(int idx, int touchId, float posX) => _core.DragHeldLong(idx, touchId, posX);

    public int GetType(int idx) => _core.GetType(idx);
    public int GetLane(int idx) => _core.GetLane(idx);
    public float GetStartMs(int idx) => _core.GetStartMs(idx);
    public float GetDurMs(int idx) => _core.GetDurMs(idx);
    public int GetLongId(int idx) => _core.GetLongId(idx);
    public int GetHeldBy(int idx) => _core.GetHeldBy(idx);
    public float GetCenterX(int idx) => _core.GetCenterX(idx);
    public float GetCenterY(int idx) => _core.GetCenterY(idx);
    public float GetTailCenterY(int idx) => _core.GetTailCenterY(idx);
    public Color GetColor(int idx)
        => new(_core.GetColorR(idx), _core.GetColorG(idx), _core.GetColorB(idx), _core.GetColorA(idx));

    public int[] CollectPressCandidates(int laneLo, int laneHi)
        => _core.CollectPressCandidates(laneLo, laneHi);

    public int FindBestNote(float clickX, float clickY, int[] activeIndices,
        float judgeWidth, int mode, float judgeWindowMs, float currentTime)
        => _core.FindBestNote(clickX, clickY, activeIndices, judgeWidth, mode,
            judgeWindowMs, currentTime);

    public int FindBestLaneNote(int laneL, int laneR, int judgeMode, float judgeLineY)
        => _core.FindBestLaneNote(laneL, laneR, judgeMode, judgeLineY);

    public int[] FindSlidesInStartRange(int lane, float posX, float halfWidth,
        float startMin, float startMax, bool minInclusive, bool maxInclusive)
        => _core.FindSlidesInStartRange(lane, posX, halfWidth, startMin, startMax,
            minInclusive, maxInclusive);

    public float[] GetDrawSnapshot() => _core.GetDrawSnapshot();

    private static double[] ConvertOutputs(JudgeOutput[] outputs)
    {
        if (outputs.Length == 0)
        {
            return Array.Empty<double>();
        }
        var flat = new double[outputs.Length * JUDGE_OUT_STRIDE];
        for (var i = 0; i < outputs.Length; i++)
        {
            var output = outputs[i];
            var b = i * JUDGE_OUT_STRIDE;
            flat[b + OUT_KIND] = (int)output.Kind;
            flat[b + OUT_NOTE_INDEX] = output.NoteIndex;
            flat[b + OUT_RESULT] = (int)output.Result;
            flat[b + OUT_BLOCK_TYPE] = output.BlockType;
            flat[b + OUT_TIMING_SECONDS] = output.TimingSeconds;
            flat[b + OUT_SIGNED_OFFSET_SECONDS] = output.SignedOffsetSeconds;
            flat[b + OUT_LONG_INSTANCE_ID] = output.LongInstanceId;
            flat[b + OUT_LONG_DURATION_SECONDS] = output.LongDurationSeconds;
            flat[b + OUT_PROGRESS] = output.Progress;
            flat[b + OUT_NOTE_TYPE] = output.NoteType;
            flat[b + OUT_TRIGGER_VIBRATION] = output.TriggerVibration ? 1.0 : 0.0;
            flat[b + OUT_IS_TAIL_JUDGMENT] = output.IsTailJudgment ? 1.0 : 0.0;
            flat[b + OUT_LIGHT_LANE] = output.LightLane ? 1.0 : 0.0;
            flat[b + OUT_PLAY_TAIL_EFFECT] = output.PlayTailEffect ? 1.0 : 0.0;
        }
        return flat;
    }

    private static ReplayJudgeConfig ReadJudgeConfig(Godot.Collections.Dictionary source)
    {
        var windows = source["windows"].AsGodotDictionary();
        return new ReplayJudgeConfig
        {
            Windows = new ReplayJudgeWindows(
                windows["perfect"].AsDouble(),
                windows["great"].AsDouble(),
                windows["good"].AsDouble(),
                windows["bad"].AsDouble()),
            JudgeMode = source["judgeMode"].AsInt32(),
            JudgeWindowMs = source["judgeWindowMs"].AsInt32(),
            JudgeInvalidTiming = source["judgeInvalidTiming"].AsInt32(),
            InvalidWindowMs = source["invalidWindowMs"].AsDouble(),
            CheckSlideWhenFingerUp = source["checkSlideWhenFingerUp"].AsBool(),
            OnlyPerfectSlides = source["onlyPerfectSlides"].AsBool(),
            AutoMode = source["autoMode"].AsBool(),
            LimitMode = source["limitMode"].AsInt32(),
            IsFinishingGame = source["isFinishingGame"].AsBool(),
            NoteJudgeWidth = source["noteJudgeWidth"].AsSingle(),
            NoteVisualWidth = source["noteVisualWidth"].AsSingle(),
            LaneCount = source["laneCount"].AsInt32(),
            KeyboardMode = source["keyboardMode"].AsBool(),
            ViewportWidth = source["viewportWidth"].AsSingle(),
            ViewportHeight = source["viewportHeight"].AsSingle(),
            JudgeLineY = source["judgeLineY"].AsSingle(),
            BlockHalfHeight = source["blockHalfHeight"].AsSingle(),
            SlideHalfHeight = source["slideHalfHeight"].AsSingle(),
            LongHeadHalfHeight = source["longHeadHalfHeight"].AsSingle(),
            LongTailHalfHeight = source["longTailHalfHeight"].AsSingle(),
            LeadTimeMs = source["leadTimeMs"].AsSingle(),
            FallPreMs = source["fallPreMs"].AsSingle(),
            FallSpeed = source["fallSpeed"].AsSingle(),
            AfterSpeedInv = source["afterSpeedInv"].AsSingle(),
            FallDistance = source["fallDistance"].AsSingle(),
            LongConnectCenter = source["longConnectCenter"].AsBool(),
            LaneCenters = source["laneCenters"].AsFloat32Array(),
            BeforeCurveLut = source["beforeCurveLut"].AsFloat32Array(),
            AfterCurveLut = source["afterCurveLut"].AsFloat32Array(),
        };
    }
}
