using NUnit.Framework;
using Thmix.Core.Scoring;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class ScoreCoreTests
{
    private const double FloatTolerance = 1e-10;

    [TestCase(0.0, 0)]
    [TestCase(0.0001, 0)]
    [TestCase(0.009999, 0)]
    [TestCase(0.010, 1)]
    [TestCase(0.049999, 4)]
    [TestCase(0.050, 4)]
    [TestCase(-0.001, 0)]
    public void PerfectTimingBinsUseFloorAndClampToTheLastBin(
        double timingSeconds,
        int expected)
    {
        Assert.That(
            ScoreCore.GetPerfectBinIndex(timingSeconds),
            Is.EqualTo(expected));
    }

    [TestCase(0.0, 6)]
    [TestCase(0.0001, 0)]
    [TestCase(-0.0001, 6)]
    [TestCase(0.010, 1)]
    [TestCase(0.050, 5)]
    [TestCase(-0.050, 11)]
    public void TimingHistogramSeparatesEarlyAndLateAtTenMilliseconds(
        double signedOffsetSeconds,
        int expected)
    {
        Assert.That(
            ScoreCore.GetTimingHistogramBin(signedOffsetSeconds),
            Is.EqualTo(expected));
    }

    [Test]
    public void SlidesDecayUntilTheNextBlockResetsTheMultiplier()
    {
        var score = new ScoreCore();

        var block = score.RecordJudgment(
            Judgment.Perfect, BlockType.Block, 0.0);
        var firstSlide = score.RecordJudgment(
            Judgment.Perfect, BlockType.Slide, 0.0);
        var secondSlide = score.RecordJudgment(
            Judgment.Perfect, BlockType.Slide, 0.0);
        var resetBlock = score.RecordJudgment(
            Judgment.Perfect, BlockType.Block, 0.0);

        Assert.Multiple(() =>
        {
            Assert.That(block, Is.EqualTo(106.0).Within(FloatTolerance));
            Assert.That(firstSlide, Is.EqualTo(11.5983233133657).Within(FloatTolerance));
            Assert.That(secondSlide, Is.EqualTo(9.52485828514953).Within(FloatTolerance));
            Assert.That(resetBlock, Is.EqualTo(37.817893253463).Within(FloatTolerance));
        });
    }

    [Test]
    public void LongNoteScoresHeadIncrementalHoldAndTailWithFixedGoldenValues()
    {
        var score = new ScoreCore();

        var head = score.RecordJudgment(
            Judgment.Perfect,
            BlockType.Long,
            0.010,
            0.010,
            longInstanceId: 77,
            longDurationSeconds: 2.0);
        var afterHead = score.TotalScore;
        Assert.That(score.RecordLongHoldProgress(77, 0.25), Is.True);
        var firstHoldAdd = score.TotalScore - afterHead;
        var afterFirstHold = score.TotalScore;
        Assert.That(score.RecordLongHoldProgress(77, 0.25), Is.False);
        Assert.That(score.RecordLongHoldProgress(77, 0.10), Is.False);
        Assert.That(score.TotalScore, Is.EqualTo(afterFirstHold));
        Assert.That(score.RecordLongHoldProgress(77, 1.0), Is.True);
        var remainingHoldAdd = score.TotalScore - afterFirstHold;
        var tail = score.RecordJudgment(
            Judgment.Perfect,
            BlockType.Long,
            0.005,
            0.005,
            longInstanceId: 77,
            longDurationSeconds: 2.0);

        Assert.Multiple(() =>
        {
            Assert.That(head, Is.EqualTo(98.6757373579244).Within(FloatTolerance));
            Assert.That(firstHoldAdd, Is.EqualTo(23.449411584).Within(FloatTolerance));
            Assert.That(remainingHoldAdd, Is.EqualTo(70.348234752).Within(FloatTolerance));
            Assert.That(tail, Is.EqualTo(4.47617914827895).Within(FloatTolerance));
            Assert.That(score.TotalScore, Is.EqualTo(196.94956284220335).Within(FloatTolerance));
            Assert.That(score.Combo, Is.EqualTo(2));
            Assert.That(score.JudgeCounts[(int)Judgment.Perfect], Is.EqualTo(2));
        });
    }

    [Test]
    public void ResetClearsJudgmentsLongStateAndSlideDecay()
    {
        var score = new ScoreCore();
        score.RecordJudgment(
            Judgment.Perfect,
            BlockType.Long,
            0.0,
            longInstanceId: 3,
            longDurationSeconds: 1.0);
        score.RecordLongHoldProgress(3, 0.5);
        score.RecordJudgment(Judgment.Perfect, BlockType.Slide, 0.0);

        score.Reset();

        Assert.Multiple(() =>
        {
            Assert.That(score.TotalScore, Is.Zero);
            Assert.That(score.Combo, Is.Zero);
            Assert.That(score.MaxCombo, Is.Zero);
            Assert.That(score.JudgeCounts, Is.All.Zero);
            Assert.That(score.AccuracyFactor, Is.Zero);
            Assert.That(score.GetAccuracy(), Is.EqualTo(1.0));
            Assert.That(score.GetPp(), Is.Zero);
            Assert.That(score.GetRank(), Is.EqualTo("Ω"));
            Assert.That(score.RecordLongHoldProgress(3, 1.0), Is.False);
        });

        Assert.That(
            score.RecordJudgment(Judgment.Perfect, BlockType.Slide, 0.0),
            Is.EqualTo(53.0).Within(FloatTolerance));
    }

    [Test]
    public void MixedRunLocksComboAccuracyTimingPpAndRank()
    {
        var score = new ScoreCore();
        score.RecordJudgment(Judgment.Perfect, BlockType.Block, 0.005, 0.005);
        score.RecordJudgment(Judgment.Perfect, BlockType.Slide, 0.020, -0.020);
        score.RecordJudgment(Judgment.Great, BlockType.Slide, 0.100, 0.100);
        score.RecordJudgment(Judgment.Good, BlockType.Block, 0.180, 0.0);
        score.RecordJudgment(Judgment.Bad, BlockType.Block, 0.400, -0.400);
        score.RecordJudgment(Judgment.Miss, BlockType.Block, 1.0);
        score.RecordJudgment(
            Judgment.Perfect,
            BlockType.Long,
            0.010,
            0.010,
            longInstanceId: 77,
            longDurationSeconds: 2.0);
        score.RecordLongHoldProgress(77, 0.25);
        score.RecordLongHoldProgress(77, 0.75);
        score.RecordJudgment(
            Judgment.Perfect,
            BlockType.Long,
            0.005,
            0.005,
            longInstanceId: 77,
            longDurationSeconds: 2.0);
        score.RecordJudgment(Judgment.Perfect, BlockType.Block, 0.0, 0.0);

        Assert.Multiple(() =>
        {
            Assert.That(score.TotalScore, Is.EqualTo(338.696630248278).Within(FloatTolerance));
            Assert.That(score.GetTotalScoreInt(), Is.EqualTo(338));
            Assert.That(score.MaxCombo, Is.EqualTo(4));
            Assert.That(score.GetAccuracy(), Is.EqualTo(1850.0 / 2700.0).Within(FloatTolerance));
            Assert.That(score.GetPp(), Is.EqualTo(2.73614694644956).Within(FloatTolerance));
            Assert.That(score.GetRank(), Is.EqualTo("D+"));
            Assert.That(score.JudgeCounts, Is.EqualTo(new[] { 5, 1, 1, 1, 1 }));
            Assert.That(score.PerfectTimingCounts, Is.EqualTo(new[] { 3, 1, 1, 0, 0 }));
            Assert.That(score.EarlyCount, Is.EqualTo(4));
            Assert.That(score.LateCount, Is.EqualTo(2));
            Assert.That(score.GetTimingMeanMs(), Is.EqualTo(-37.5).Within(FloatTolerance));
            Assert.That(score.GetTimingVarianceMs2(), Is.EqualTo(19912.5).Within(FloatTolerance));
            Assert.That(score.GetTimingStddevMs(), Is.EqualTo(141.112).Within(1e-3));
            Assert.That(score.TimingHistogram, Is.EqualTo(new[]
            {
                2, 1, 0, 0, 0, 1,
                0, 0, 1, 0, 0, 1,
            }));
        });
    }

    [Test]
    public void RankGloballyUsesAccuracyThresholds()
    {
        var perfectOnly = CreateAccuracyScore(perfect: 1000, great: 0);
        var sss = CreateAccuracyScore(perfect: 999, great: 1);
        var ss = CreateAccuracyScore(perfect: 996, great: 4);
        var s = CreateAccuracyScore(perfect: 990, great: 10);
        var badOnly = CreateAccuracyScore(perfect: 0, bad: 1);

        Assert.Multiple(() =>
        {
            Assert.That(perfectOnly.GetRank(), Is.EqualTo("Ω"));
            Assert.That(sss.GetRank(), Is.EqualTo("SSS"));
            Assert.That(ss.GetRank(), Is.EqualTo("SS"));
            Assert.That(s.GetRank(), Is.EqualTo("S"));
            Assert.That(badOnly.GetRank(), Is.EqualTo("F"));
        });
    }

    private static ScoreCore CreateAccuracyScore(int perfect, int great = 0, int bad = 0)
    {
        var score = new ScoreCore();
        for (var index = 0; index < perfect; index++)
        {
            score.RecordJudgment(Judgment.Perfect, BlockType.Block, 0.0);
        }
        for (var index = 0; index < great; index++)
        {
            score.RecordJudgment(Judgment.Great, BlockType.Block, 0.1);
        }
        for (var index = 0; index < bad; index++)
        {
            score.RecordJudgment(Judgment.Bad, BlockType.Block, 0.4);
        }
        return score;
    }
}
