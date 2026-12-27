using System;
using System.Collections.Generic;

namespace Thmix.Core.Scoring;

public enum Judgment
{
    Perfect = 0,
    Great = 1,
    Good = 2,
    Bad = 3,
    Miss = 4,
}

public enum BlockType
{
    Block = 0,
    Slide = 1,
    Long = 2,
}

/// <summary>
/// 判定到总分/连击/准度/PP/评级的唯一计分实现。迁移自 Game/ScoreCalculator.gd，
/// 全程使用 double，保持原公式、更新顺序与边界行为。
/// </summary>
public sealed class ScoreCore
{
    public const double JudgePerfectSeconds = 0.05;
    public const double JudgeGreatSeconds = 0.15;
    public const double JudgeGoodSeconds = 0.20;
    public const double JudgeBadSeconds = 0.50;
    public const double PerfectBinMs = 10.0;
    public const int PerfectBinCount = 5;
    public const double TimingHistogramBinMs = 10.0;
    public const int TimingHistogramBinPerSide = 6;
    public const int TimingHistogramBinCount = TimingHistogramBinPerSide * 2;
    public const double ScoreBase = 100.0;
    public const double SlideInitialMultiplier = 0.5;
    public const double SlideDecayFactor = 0.6;
    public const double LongFirstMultiplier = 1.0;
    public const double LongTailMinMultiplier = 0.2;
    public const double LongTailMaxMultiplier = 0.5;
    public const double LongHoldScoreScale = 3.0;
    public const double LongTailDecayFactor = 0.6;
    public const double LongTailBeatsPerSecond = 4.0;

    private static readonly int[] AccuracyWeights = { 300, 200, 100, 50, 0 };
    private static readonly (double Threshold, string Rank)[] RankThresholds =
    {
        (1.0000, "Ω"),
        (0.9990, "SSS"),
        (0.9970, "SS"),
        (0.9900, "S"),
        (0.9700, "A+"),
        (0.9300, "A"),
        (0.9000, "A-"),
        (0.8700, "B+"),
        (0.8300, "B"),
        (0.8000, "B-"),
        (0.7700, "C+"),
        (0.7300, "C"),
        (0.7000, "C-"),
        (0.6700, "D+"),
        (0.6300, "D"),
        (0.6000, "D-"),
    };

    private readonly Dictionary<int, double> _longHeads = new();
    private readonly Dictionary<int, double> _longHoldProgress = new();
    // 长条按住倍率只取决于长条时长，在头判定登记时预先算好，避免按住期间每帧重复计算
    private readonly Dictionary<int, double> _longHoldMultipliers = new();
    private double _slideCurrentMultiplier = SlideInitialMultiplier;
    private bool _comboMultiplierDirty = true;
    private double _comboMultiplier = 1.0;

    public double TotalScore { get; private set; }
    public int Combo { get; private set; }
    public int MaxCombo { get; private set; }
    public int[] JudgeCounts { get; } = new int[5];
    public int[] PerfectTimingCounts { get; } = new int[PerfectBinCount];
    public double AccuracyFactor { get; private set; }
    public double PerfectAccuracyFactor { get; private set; }
    public int EarlyCount { get; private set; }
    public int LateCount { get; private set; }
    public double TimingOffsetSum { get; private set; }
    public double TimingOffsetSqSum { get; private set; }
    public int TimingOffsetCount { get; private set; }
    public int[] TimingHistogram { get; } = new int[TimingHistogramBinCount];
    public int TotalNotes { get; set; }

    public static int GetPerfectBinIndex(double absTimingSeconds)
    {
        if (absTimingSeconds <= 0.0)
        {
            return 0;
        }
        var bin = (int)Math.Floor(Math.Abs(absTimingSeconds) * 1000.0 / PerfectBinMs);
        return Math.Clamp(bin, 0, PerfectBinCount - 1);
    }

    public static int GetTimingHistogramBin(double signedOffsetSeconds)
    {
        var side = signedOffsetSeconds > 0.0 ? 0 : 1;
        var ms = Math.Abs(signedOffsetSeconds) * 1000.0;
        var index = Math.Clamp(
            (int)Math.Floor(ms / TimingHistogramBinMs),
            0,
            TimingHistogramBinPerSide - 1);
        return side * TimingHistogramBinPerSide + index;
    }

    public double RecordJudgment(
        Judgment judgment,
        BlockType blockType,
        double timingSeconds,
        double signedOffsetSeconds = 0.0,
        int longInstanceId = -1,
        double longDurationSeconds = 0.0)
    {
        // 判定可能改变连击，失效连击倍率缓存
        _comboMultiplierDirty = true;
        JudgeCounts[(int)judgment]++;
        if (judgment == Judgment.Perfect)
        {
            PerfectTimingCounts[GetPerfectBinIndex(timingSeconds)]++;
        }

        if (judgment == Judgment.Bad || judgment == Judgment.Miss)
        {
            if (Combo > MaxCombo)
            {
                MaxCombo = Combo;
            }
            Combo = 0;
        }
        else
        {
            Combo++;
            if (Combo > MaxCombo)
            {
                MaxCombo = Combo;
            }
        }

        if (judgment != Judgment.Miss)
        {
            if (signedOffsetSeconds > 0.0)
            {
                EarlyCount++;
            }
            else if (signedOffsetSeconds < 0.0)
            {
                LateCount++;
            }
            TimingOffsetSum += signedOffsetSeconds;
            TimingOffsetSqSum += signedOffsetSeconds * signedOffsetSeconds;
            TimingOffsetCount++;
            if (signedOffsetSeconds != 0.0)
            {
                TimingHistogram[GetTimingHistogramBin(signedOffsetSeconds)]++;
            }
        }

        AccuracyFactor += AccuracyWeights[(int)judgment];
        PerfectAccuracyFactor += AccuracyWeights[(int)Judgment.Perfect];

        var noteScore = CalculateNoteScore(
            judgment,
            blockType,
            timingSeconds,
            longInstanceId,
            longDurationSeconds);
        TotalScore += noteScore;
        return noteScore;
    }

    public double RecordMiss()
        => RecordJudgment(Judgment.Miss, BlockType.Block, 1.0);

    public double GetAccuracy()
        => PerfectAccuracyFactor <= 0.0 ? 1.0 : AccuracyFactor / PerfectAccuracyFactor;

    public double GetPp()
    {
        var accuracy = GetAccuracy();
        return Math.Log(1.0 + TotalScore) * Math.Pow(accuracy, 2);
    }

    public string GetRank()
    {
        var accuracy = GetAccuracy();
        foreach (var (threshold, rank) in RankThresholds)
        {
            if (accuracy >= threshold)
            {
                return rank;
            }
        }
        return "F";
    }

    public double GetTimingMeanMs()
        => TimingOffsetCount <= 0
            ? 0.0
            : (TimingOffsetSum / TimingOffsetCount) * 1000.0;

    public double GetTimingVarianceMs2()
    {
        if (TimingOffsetCount <= 0)
        {
            return 0.0;
        }
        var mean = TimingOffsetSum / TimingOffsetCount;
        var varianceSeconds2 = TimingOffsetSqSum / TimingOffsetCount - mean * mean;
        return Math.Max(varianceSeconds2, 0.0) * 1_000_000.0;
    }

    public double GetTimingStddevMs() => Math.Sqrt(GetTimingVarianceMs2());

    public int GetTotalScoreInt() => (int)TotalScore;

    public void Reset()
    {
        TotalScore = 0.0;
        Combo = 0;
        MaxCombo = 0;
        Array.Clear(JudgeCounts);
        Array.Clear(PerfectTimingCounts);
        AccuracyFactor = 0.0;
        PerfectAccuracyFactor = 0.0;
        EarlyCount = 0;
        LateCount = 0;
        TimingOffsetSum = 0.0;
        TimingOffsetSqSum = 0.0;
        TimingOffsetCount = 0;
        Array.Clear(TimingHistogram);
        TotalNotes = 0;
        _slideCurrentMultiplier = SlideInitialMultiplier;
        _longHeads.Clear();
        _longHoldProgress.Clear();
        _longHoldMultipliers.Clear();
        _comboMultiplierDirty = true;
    }

    public bool RecordLongHoldProgress(int longInstanceId, double progress)
    {
        if (!_longHeads.ContainsKey(longInstanceId))
        {
            return false;
        }
        var clampedProgress = Math.Clamp(progress, 0.0, 1.0);
        var previousProgress = _longHoldProgress.GetValueOrDefault(longInstanceId, 0.0);
        if (clampedProgress <= previousProgress)
        {
            return false;
        }
        _longHoldProgress[longInstanceId] = clampedProgress;
        var holdMultiplier = _longHoldMultipliers.GetValueOrDefault(longInstanceId);
        if (holdMultiplier <= 0.0)
        {
            return false;
        }
        var deltaProgress = clampedProgress - previousProgress;
        var scoreAdd = ScoreBase * holdMultiplier * deltaProgress
            * GetTimingMultiplier(0.0) * GetComboMultiplier();
        TotalScore += scoreAdd;
        return true;
    }

    public void ClearLongInstance(int longInstanceId)
    {
        _longHeads.Remove(longInstanceId);
        _longHoldProgress.Remove(longInstanceId);
        _longHoldMultipliers.Remove(longInstanceId);
    }

    private double CalculateNoteScore(
        Judgment judgment,
        BlockType blockType,
        double timingSeconds,
        int longInstanceId,
        double longDurationSeconds)
    {
        var blockMultiplier = 0.0;
        if (blockType == BlockType.Long)
        {
            blockMultiplier = GetLongMultiplier(
                longInstanceId,
                longDurationSeconds,
                judgment);
        }
        if (judgment == Judgment.Miss)
        {
            return 0.0;
        }
        if (blockType != BlockType.Long)
        {
            blockMultiplier = GetBlockTypeMultiplier(blockType);
        }
        var timingMultiplier = GetTimingMultiplier(timingSeconds);
        var comboMultiplier = GetComboMultiplier();
        return Math.Max(1.0, ScoreBase * blockMultiplier * timingMultiplier * comboMultiplier);
    }

    private double GetLongMultiplier(
        int longInstanceId,
        double longDurationSeconds,
        Judgment judgment)
    {
        if (longInstanceId < 0)
        {
            return LongFirstMultiplier;
        }
        if (!_longHeads.ContainsKey(longInstanceId))
        {
            if (judgment != Judgment.Miss)
            {
                _longHeads[longInstanceId] = longDurationSeconds;
                _longHoldProgress[longInstanceId] = 0.0;
                _longHoldMultipliers[longInstanceId] = CalculateLongHoldMultiplier(longDurationSeconds);
            }
            return LongFirstMultiplier;
        }
        _longHeads.Remove(longInstanceId);
        _longHoldProgress.Remove(longInstanceId);
        _longHoldMultipliers.Remove(longInstanceId);
        return LongTailMinMultiplier;
    }

    private double GetBlockTypeMultiplier(BlockType blockType)
    {
        switch (blockType)
        {
            case BlockType.Block:
                _slideCurrentMultiplier = SlideInitialMultiplier;
                return 1.0;
            case BlockType.Slide:
                {
                    var multiplier = _slideCurrentMultiplier;
                    _slideCurrentMultiplier *= SlideDecayFactor;
                    return multiplier;
                }
            default:
                return 1.0;
        }
    }

    private static double GetTimingMultiplier(double timingSeconds)
        => 1.06 * Math.Exp(-7.16 * timingSeconds);

    // 长条按住奖励倍率只取决于长条时长
    private static double CalculateLongHoldMultiplier(double durationSeconds)
    {
        var beats = Math.Max(durationSeconds, 0.0) * LongTailBeatsPerSecond;
        var maxTotalMultiplier = LongTailMaxMultiplier
            - (LongTailMaxMultiplier - LongTailMinMultiplier)
            * Math.Pow(LongTailDecayFactor, beats);
        return Math.Max(maxTotalMultiplier - LongTailMinMultiplier, 0.0) * LongHoldScoreScale;
    }

    private double GetComboMultiplier()
    {
        if (Combo <= 1)
        {
            return 1.0;
        }
        if (_comboMultiplierDirty)
        {
            _comboMultiplier = 0.0809 + 0.199 * Math.Log(Combo);
            _comboMultiplierDirty = false;
        }
        return _comboMultiplier;
    }
}
