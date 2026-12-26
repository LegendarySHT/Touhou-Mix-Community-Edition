using System;
using System.Collections.Generic;
using System.IO;
using Thmix.Core.ChartGen;
using Thmix.Core.Judge;
using Thmix.Core.Midi;
using Thmix.Core.Scoring;

namespace Thmix.Core.Replay;

public sealed class ReplayJudgmentRecord
{
    public int NoteIndex;
    public JudgeResult Result;
    public int BlockType;
    public double TimingSeconds;
    public double SignedOffsetSeconds;
    public int LongInstanceId;
    public double LongDurationSeconds;
    public bool IsTailJudgment;
}

public sealed class ReplaySimulationResult
{
    public string ChartFingerprint = string.Empty;
    public string ConfigFingerprint = string.Empty;
    public ReplayClaim Claim = new();
    public List<ReplayJudgmentRecord> Judgments = new();
}

/// <summary>
/// Replay v1 的统一复算入口：MIDI 解析 → 谱面生成 → 指纹 → 有序事件重放 → 计分。
/// 不依赖 Godot，客户端自校验与服务端验证必须调用这里。
/// </summary>
public static class ReplaySimulator
{
    public const double AccuracyTolerance = 1e-9;
    public const double PpTolerance = 1e-6;

    public static ReplaySimulationResult Run(
        byte[] midiBytes,
        ReplayHeader header,
        IReadOnlyList<ReplayEvent> events)
    {
        ArgumentNullException.ThrowIfNull(midiBytes);
        ArgumentNullException.ThrowIfNull(header);
        ArgumentNullException.ThrowIfNull(events);

        var midi = new MidiParser().ParsePlain(midiBytes);
        if (!midi.Success)
        {
            throw new InvalidDataException($"cannot parse replay MIDI: {midi.Error}");
        }

        var config = header.Generation;
        var enabledIndices = config.EnabledIndices
            ?? throw new InvalidDataException("replay enabledIndices is missing");
        if (enabledIndices.Length == 0)
        {
            throw new InvalidDataException("replay enabledIndices is empty");
        }
        for (var index = 0; index < enabledIndices.Length; index++)
        {
            if (enabledIndices[index] < 0 || enabledIndices[index] >= midi.StartTicks.Length)
            {
                throw new InvalidDataException(
                    $"replay enabledIndices[{index}] is outside the MIDI note range");
            }
        }

        var generator = new KeySequenceGenerator();
        generator.Configure(
            config.LaneCount,
            config.DensityCapPerSec,
            config.InstantBlockThreshold,
            config.ShortBlockThreshold,
            config.MinTapInterval,
            config.CooldownSeconds,
            config.MaxTouchMoveVelocity,
            config.MaxTouchCount,
            config.GenerateInstantConnect,
            config.GenerateShortConnect,
            config.MaxInstantConnectSeconds,
            config.MinBlockSpacing,
            config.HandModelEnabled,
            config.KeyWidth,
            config.ScreenWidth);
        generator.SetLongDurationPolicy(config.LongMaxTime, config.LongLengthScaling);
        generator.SetMidiTimeParameters(midi.Timebase, midi.BpmTicks, midi.BpmBpms);
        generator.RunGenerateGather(
            midi.StartTicks,
            midi.Durations,
            midi.Pitches,
            midi.Velocities,
            midi.TrackIndices,
            midi.Channels,
            enabledIndices);

        var starts = generator.SnapshotStartMs();
        var durations = generator.SnapshotDurMs();
        var lanes = generator.SnapshotLane();
        var pitches = generator.SnapshotPitch();
        var types = generator.SnapshotType();

        var judge = new JudgeCore();
        judge.Configure(header.Judge);
        judge.LoadSequences(starts, durations, lanes, pitches, types);
        var score = new ScoreCore();

        var judgments = new List<ReplayJudgmentRecord>();
        foreach (var replayEvent in events)
        {
            switch (replayEvent.Kind)
            {
                case ReplayEventKind.Tick:
                    ProcessOutputs(judge.Tick(replayEvent.TimeMs), score, judgments);
                    break;
                case ReplayEventKind.Key:
                    ProcessOutputs(
                        judge.Key(replayEvent.TokenId, replayEvent.Lane, replayEvent.Down),
                        score,
                        judgments);
                    break;
                case ReplayEventKind.Touch:
                    ProcessOutputs(
                        judge.Touch(
                            replayEvent.TouchId,
                            replayEvent.X,
                            replayEvent.Y,
                            replayEvent.TouchPhase),
                        score,
                        judgments);
                    break;
                case ReplayEventKind.State:
                    judge.ApplyState(ReplayStateCodec.Deserialize(replayEvent.StateJson));
                    break;
                case ReplayEventKind.End:
                    break;
                default:
                    throw new InvalidDataException(
                        $"unsupported replay event kind: {replayEvent.Kind}");
            }
        }

        var rank = score.GetRank();
        var result = new ReplaySimulationResult
        {
            ChartFingerprint = ReplayFingerprints.Chart(
                config.LaneCount,
                starts,
                durations,
                lanes,
                pitches,
                types),
            ConfigFingerprint = ReplayFingerprints.Config(config),
            Claim = new ReplayClaim
            {
                TotalScore = score.GetTotalScoreInt(),
                MaxCombo = score.MaxCombo,
                Accuracy = score.GetAccuracy(),
                Pp = score.GetPp(),
                Rank = rank,
                Perfect = score.JudgeCounts[(int)Judgment.Perfect],
                Great = score.JudgeCounts[(int)Judgment.Great],
                Good = score.JudgeCounts[(int)Judgment.Good],
                Bad = score.JudgeCounts[(int)Judgment.Bad],
                Miss = score.JudgeCounts[(int)Judgment.Miss],
                Early = score.EarlyCount,
                Late = score.LateCount,
                TotalNotes = generator.JudgmentCount,
                Cleared = rank != "F" && rank != "W",
                PlayDurationMs = header.Claim.PlayDurationMs,
            },
            Judgments = judgments,
        };
        return result;
    }

    public static string[] CompareClaim(ReplayClaim expected, ReplayClaim actual)
    {
        ArgumentNullException.ThrowIfNull(expected);
        ArgumentNullException.ThrowIfNull(actual);
        var diffs = new List<string>();
        AddIntDiff(diffs, "totalScore", expected.TotalScore, actual.TotalScore);
        AddIntDiff(diffs, "maxCombo", expected.MaxCombo, actual.MaxCombo);
        AddDoubleDiff(diffs, "accuracy", expected.Accuracy, actual.Accuracy, AccuracyTolerance);
        AddDoubleDiff(diffs, "pp", expected.Pp, actual.Pp, PpTolerance);
        AddStringDiff(diffs, "rank", expected.Rank, actual.Rank);
        AddIntDiff(diffs, "perfect", expected.Perfect, actual.Perfect);
        AddIntDiff(diffs, "great", expected.Great, actual.Great);
        AddIntDiff(diffs, "good", expected.Good, actual.Good);
        AddIntDiff(diffs, "bad", expected.Bad, actual.Bad);
        AddIntDiff(diffs, "miss", expected.Miss, actual.Miss);
        AddIntDiff(diffs, "early", expected.Early, actual.Early);
        AddIntDiff(diffs, "late", expected.Late, actual.Late);
        AddIntDiff(diffs, "totalNotes", expected.TotalNotes, actual.TotalNotes);
        if (expected.Cleared != actual.Cleared)
        {
            diffs.Add($"cleared expected={expected.Cleared} actual={actual.Cleared}");
        }
        return diffs.ToArray();
    }

    public static string[] Verify(
        ReplayHeader claimedHeader,
        ReplaySimulationResult recomputed)
    {
        ArgumentNullException.ThrowIfNull(claimedHeader);
        ArgumentNullException.ThrowIfNull(recomputed);
        var diffs = new List<string>();
        if (string.IsNullOrEmpty(claimedHeader.ChartFingerprint))
        {
            diffs.Add("chartFingerprint is missing");
        }
        else if (!string.Equals(
                     claimedHeader.ChartFingerprint,
                     recomputed.ChartFingerprint,
                     StringComparison.Ordinal))
        {
            diffs.Add("chartFingerprint does not match the regenerated chart");
        }
        if (string.IsNullOrEmpty(claimedHeader.ConfigFingerprint))
        {
            diffs.Add("configFingerprint is missing");
        }
        else if (!string.Equals(
                     claimedHeader.ConfigFingerprint,
                     recomputed.ConfigFingerprint,
                     StringComparison.Ordinal))
        {
            diffs.Add("configFingerprint does not match the replay generation config");
        }
        diffs.AddRange(CompareClaim(claimedHeader.Claim, recomputed.Claim));
        return diffs.ToArray();
    }

    private static void ProcessOutputs(
        JudgeOutput[] outputs,
        ScoreCore score,
        List<ReplayJudgmentRecord> judgments)
    {
        foreach (var output in outputs)
        {
            switch (output.Kind)
            {
                case JudgeOutputKind.Judgment:
                    score.RecordJudgment(
                        (Judgment)output.Result,
                        (BlockType)output.BlockType,
                        output.TimingSeconds,
                        output.SignedOffsetSeconds,
                        output.LongInstanceId,
                        output.LongDurationSeconds);
                    judgments.Add(new ReplayJudgmentRecord
                    {
                        NoteIndex = output.NoteIndex,
                        Result = output.Result,
                        BlockType = output.BlockType,
                        TimingSeconds = output.TimingSeconds,
                        SignedOffsetSeconds = output.SignedOffsetSeconds,
                        LongInstanceId = output.LongInstanceId,
                        LongDurationSeconds = output.LongDurationSeconds,
                        IsTailJudgment = output.IsTailJudgment,
                    });
                    break;
                case JudgeOutputKind.LongHoldProgress:
                    score.RecordLongHoldProgress(output.LongInstanceId, output.Progress);
                    break;
                case JudgeOutputKind.LimitFailed:
                case JudgeOutputKind.ManualNoteOn:
                case JudgeOutputKind.ManualNoteOff:
                    break;
                default:
                    throw new InvalidOperationException(
                        $"unsupported judge output kind: {output.Kind}");
            }
        }
    }

    private static void AddIntDiff(List<string> diffs, string name, int expected, int actual)
    {
        if (expected != actual)
        {
            diffs.Add($"{name} expected={expected} actual={actual}");
        }
    }

    private static void AddStringDiff(
        List<string> diffs,
        string name,
        string expected,
        string actual)
    {
        if (!string.Equals(expected, actual, StringComparison.Ordinal))
        {
            diffs.Add($"{name} expected={expected} actual={actual}");
        }
    }

    private static void AddDoubleDiff(
        List<string> diffs,
        string name,
        double expected,
        double actual,
        double tolerance)
    {
        if (!double.IsFinite(expected)
            || !double.IsFinite(actual)
            || Math.Abs(expected - actual) > tolerance)
        {
            diffs.Add(
                $"{name} expected={expected:R} actual={actual:R} tolerance={tolerance:R}");
        }
    }
}
