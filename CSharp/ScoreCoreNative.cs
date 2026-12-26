using Godot;
using Thmix.Core.Scoring;

/// <summary>GDScript 到纯 .NET ScoreCore 的薄适配，不包含任何计分公式。</summary>
[GlobalClass]
public partial class ScoreCoreNative : RefCounted
{
    private readonly ScoreCore _core = new();

    public void Reset() => _core.Reset();

    public double RecordJudgment(
        int judgment,
        int blockType,
        double timingSec,
        double signedOffsetSec,
        int longInstanceId,
        double longDurationSec)
        => _core.RecordJudgment(
            (Judgment)judgment,
            (BlockType)blockType,
            timingSec,
            signedOffsetSec,
            longInstanceId,
            longDurationSec);

    public bool RecordLongHoldProgress(int longInstanceId, double progress)
        => _core.RecordLongHoldProgress(longInstanceId, progress);

    public void ClearLongInstance(int longInstanceId)
        => _core.ClearLongInstance(longInstanceId);

    public double TotalScore => _core.TotalScore;
    public int Combo => _core.Combo;
    public int MaxCombo => _core.MaxCombo;
    public double Accuracy => _core.GetAccuracy();
    public double Pp => _core.GetPp();
    public string Rank => _core.GetRank();
    public double AccuracyFactor => _core.AccuracyFactor;
    public double PerfectAccuracyFactor => _core.PerfectAccuracyFactor;
    public int EarlyCount => _core.EarlyCount;
    public int LateCount => _core.LateCount;
    public double TimingOffsetSum => _core.TimingOffsetSum;
    public double TimingOffsetSqSum => _core.TimingOffsetSqSum;
    public int TimingOffsetCount => _core.TimingOffsetCount;
    public int[] GetJudgeCounts() => (int[])_core.JudgeCounts.Clone();
    public int[] GetPerfectTimingCounts() => (int[])_core.PerfectTimingCounts.Clone();
    public int[] GetTimingHistogram() => (int[])_core.TimingHistogram.Clone();
    public double TimingMeanMs => _core.GetTimingMeanMs();
    public double TimingVarianceMs2 => _core.GetTimingVarianceMs2();
    public double TimingStddevMs => _core.GetTimingStddevMs();
    public int GetPerfectBinIndex(double absTimingSec) => ScoreCore.GetPerfectBinIndex(absTimingSec);
    public int GetTimingHistogramBin(double signedOffsetSec) => ScoreCore.GetTimingHistogramBin(signedOffsetSec);
    public int JudgeFromTiming(double absTimingSec)
    {
        if (absTimingSec <= ScoreCore.JudgePerfectSeconds) return (int)Judgment.Perfect;
        if (absTimingSec <= ScoreCore.JudgeGreatSeconds) return (int)Judgment.Great;
        if (absTimingSec <= ScoreCore.JudgeGoodSeconds) return (int)Judgment.Good;
        if (absTimingSec <= ScoreCore.JudgeBadSeconds) return (int)Judgment.Bad;
        return (int)Judgment.Miss;
    }
}
