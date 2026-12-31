using System;

namespace Thmix.Core.Replay;

/// <summary>
/// 一局谱面生成实际使用的 18 项配置与启用音符索引。
/// 所有小数都按 IEEE-754 单精度位模式参与指纹，避免 JSON 十进制往返引入差异。
/// </summary>
public sealed class ReplayGenerationConfig
{
    public int LaneCount;
    public int DensityCapPerSec;
    public float InstantBlockThreshold;
    public float ShortBlockThreshold;
    public float MinTapInterval;
    public float NearNoteSlideWindowSeconds;
    public float CooldownSeconds;
    public float MaxTouchMoveVelocity;
    public int MaxTouchCount;
    public bool GenerateInstantConnect;
    public bool GenerateShortConnect;
    public float MaxInstantConnectSeconds;
    public int MinBlockSpacing;
    public bool HandModelEnabled;
    public float KeyWidth;
    public float ScreenWidth;
    public float LongMaxTime;
    public float LongLengthScaling;
    public int[] EnabledIndices = Array.Empty<int>();
}

public sealed class ReplayPlatformInfo
{
    public string Os = string.Empty;
    public string Arch = string.Empty;
    public string Engine = string.Empty;
}

public readonly struct ReplayJudgeWindows
{
    public ReplayJudgeWindows(double perfectMs, double greatMs, double goodMs, double badMs)
    {
        PerfectMs = perfectMs;
        GreatMs = greatMs;
        GoodMs = goodMs;
        BadMs = badMs;
    }

    public double PerfectMs { get; }
    public double GreatMs { get; }
    public double GoodMs { get; }
    public double BadMs { get; }
}

/// <summary>
/// 判定与选音所需的开局有效参数、几何快照。除窗口和时钟外，与运行时 C# 内核保持 float 精度。
/// 运行中变更参数时通过 STATE 事件发送一份新的完整快照。
/// </summary>
public sealed class ReplayJudgeConfig
{
    public ReplayJudgeWindows Windows = new(50.0, 150.0, 200.0, 500.0);
    public int JudgeMode = 1;
    public int JudgeWindowMs;
    public int JudgeInvalidTiming = 1;
    public double InvalidWindowMs = 50.0;
    public bool CheckSlideWhenFingerUp;
    public bool OnlyPerfectSlides;
    public bool AutoMode;
    public int LimitMode;
    public bool IsFinishingGame;

    public float NoteJudgeWidth = 100.0f;
    public float NoteVisualWidth = 200.0f;
    public int LaneCount = 12;
    public bool KeyboardMode;
    public float ViewportWidth = 1920.0f;
    public float ViewportHeight = 1080.0f;
    public float JudgeLineY = 880.0f;

    public float BlockHalfHeight = 50.0f;
    public float SlideHalfHeight = 50.0f;
    public float LongHeadHalfHeight = 50.0f;
    public float LongTailHalfHeight = 50.0f;

    public float LeadTimeMs = 1000.0f;
    public float FallPreMs = 1000.0f;
    public float FallSpeed = 1.0f;
    public float AfterSpeedInv = 1.0f;
    public float FallDistance = 1000.0f;
    public bool LongConnectCenter;
    public float[] LaneCenters = Array.Empty<float>();
    public float[] BeforeCurveLut = Array.Empty<float>();
    public float[] AfterCurveLut = Array.Empty<float>();
}

public sealed class ReplayClaim
{
    public int TotalScore;
    public int MaxCombo;
    public double Accuracy;
    public double Pp;
    public string Rank = string.Empty;
    public int Perfect;
    public int Great;
    public int Good;
    public int Bad;
    public int Miss;
    public int Early;
    public int Late;
    public int TotalNotes;
    public bool Cleared;
    public double PlayDurationMs;
}

public sealed class ReplayClientSelfCheck
{
    public bool Ok;
    public string[] Diffs = Array.Empty<string>();
}

public sealed class ReplayHeader
{
    public int SchemaVersion = ThmixCoreVersions.ReplaySchema;
    public string ClientVersion = string.Empty;
    public ReplayPlatformInfo Platform = new();
    public int GeneratorVersion = ThmixCoreVersions.Generator;
    public int JudgeVersion = ThmixCoreVersions.Judge;
    public int ScoreVersion = ThmixCoreVersions.Score;
    public string MidiHash = string.Empty;
    public string ChartFingerprint = string.Empty;
    public string ConfigFingerprint = string.Empty;
    public ReplayGenerationConfig Generation = new();
    public ReplayJudgeConfig Judge = new();
    public ReplayClaim Claim = new();
    public ReplayClientSelfCheck ClientSelfCheck = new();
    public string EndReason = "finished";
}

public enum ReplayEventKind : byte
{
    Tick = 0x01,
    Key = 0x02,
    Touch = 0x03,
    State = 0x04,
    End = 0x05,
}

public enum ReplayTouchPhase : byte
{
    Down = 0,
    Move = 1,
    Up = 2,
}

public sealed class ReplayEvent
{
    public ReplayEventKind Kind;
    public double TimeMs;
    public int TokenId;
    public short Lane;
    public bool Down;
    public int TouchId;
    public float X;
    public float Y;
    public ReplayTouchPhase TouchPhase;
    public string StateJson = string.Empty;
    public ulong EventCount;

    public static ReplayEvent Tick(double timeMs)
        => new() { Kind = ReplayEventKind.Tick, TimeMs = timeMs };

    public static ReplayEvent Key(int tokenId, short lane, bool down)
        => new() { Kind = ReplayEventKind.Key, TokenId = tokenId, Lane = lane, Down = down };

    public static ReplayEvent TouchInput(int touchId, float x, float y, ReplayTouchPhase phase)
        => new() { Kind = ReplayEventKind.Touch, TouchId = touchId, X = x, Y = y, TouchPhase = phase };

    public static ReplayEvent State(string json)
        => new() { Kind = ReplayEventKind.State, StateJson = json };

    public static ReplayEvent EndMarker(ulong eventCount)
        => new() { Kind = ReplayEventKind.End, EventCount = eventCount };
}

public sealed class ReplayRecording
{
    public ReplayHeader Header = new();
    public System.Collections.Generic.List<ReplayEvent> Events = new();
}
