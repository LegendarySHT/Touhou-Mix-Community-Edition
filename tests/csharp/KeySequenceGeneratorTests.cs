using NUnit.Framework;
using Thmix.Core.ChartGen;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class KeySequenceGeneratorTests
{
    [Test]
    public void GeneratedOutputIsDeterministicAndStructurallyConsistent()
    {
        var first = Generate();
        var second = Generate();

        Assert.Multiple(() =>
        {
            Assert.That(second.SnapshotStartMs(), Is.EqualTo(first.SnapshotStartMs()));
            Assert.That(second.SnapshotDurMs(), Is.EqualTo(first.SnapshotDurMs()));
            Assert.That(second.SnapshotLane(), Is.EqualTo(first.SnapshotLane()));
            Assert.That(second.SnapshotPitch(), Is.EqualTo(first.SnapshotPitch()));
            Assert.That(second.SnapshotType(), Is.EqualTo(first.SnapshotType()));
            Assert.That(first.GameSeqCount, Is.EqualTo(first.ManualCount));
            Assert.That(first.GameSeqCount + first.BgNoteCount, Is.EqualTo(6));
        });
    }

    [Test]
    public void GatherUsesAscendingIndicesAsTheOnlyInputSubset()
    {
        var generator = ConfiguredGenerator();
        generator.RunGenerateGather(
            new[] { 0, 480, 960, 1440, 1920, 2400 },
            new[] { 1920, 240, 96, 240, 480, 240 },
            new[] { 60, 62, 64, 65, 67, 69 },
            new[] { 100, 100, 100, 100, 100, 100 },
            new[] { 0, 0, 0, 0, 0, 0 },
            new[] { 0, 0, 0, 0, 0, 0 },
            new[] { 1, 3, 5 });

        Assert.Multiple(() =>
        {
            Assert.That(generator.InputCount, Is.EqualTo(3));
            Assert.That(generator.InputStartTickAt(0), Is.EqualTo(480));
            Assert.That(generator.InputStartTickAt(1), Is.EqualTo(1440));
            Assert.That(generator.InputStartTickAt(2), Is.EqualTo(2400));
            Assert.That(generator.GameSeqCount + generator.BgNoteCount, Is.EqualTo(3));
        });
    }

    [Test]
    public void ZeroAndInvalidNearNoteSlideWindowsMatchLegacyOutput()
    {
        var legacy = GenerateRich();
        var zero = GenerateRich(0.0f);
        var negative = GenerateRich(-0.5f);
        var nonFinite = GenerateRich(float.NaN);

        Assert.Multiple(() =>
        {
            AssertSameChart(zero, legacy);
            AssertSameChart(negative, legacy);
            AssertSameChart(nonFinite, legacy);
        });
    }

    [Test]
    public void NearNoteSlideWindowConvertsOnlyLaterFinalNotesInLaneWindow()
    {
        const float windowSeconds = 0.2f;
        const int minBlockSpacing = 1;
        var baseline = GenerateRich(0.0f, minBlockSpacing);
        var actual = GenerateRich(windowSeconds, minBlockSpacing);
        var baselineStarts = baseline.SnapshotStartMs();
        var baselineLanes = baseline.SnapshotLane();
        var baselineTypes = baseline.SnapshotType();
        var expectedTypes = (int[])baselineTypes.Clone();

        for (int current = 0; current < baselineStarts.Length; current++)
        {
            if (expectedTypes[current] == 1) continue;
            for (int earlier = 0; earlier < baselineStarts.Length; earlier++)
            {
                float gapMs = baselineStarts[current] - baselineStarts[earlier];
                if (gapMs <= 0.0f || gapMs > windowSeconds * 1000.0f) continue;
                if (System.Math.Abs(baselineLanes[current] - baselineLanes[earlier]) > minBlockSpacing)
                    continue;
                expectedTypes[current] = 1;
                break;
            }
        }

        Assert.Multiple(() =>
        {
            Assert.That(expectedTypes, Is.Not.EqualTo(baselineTypes));
            Assert.That(actual.SnapshotType(), Is.EqualTo(expectedTypes));
            Assert.That(actual.SnapshotStartMs(), Is.EqualTo(baselineStarts));
            Assert.That(actual.SnapshotDurMs(), Is.EqualTo(baseline.SnapshotDurMs()));
            Assert.That(actual.SnapshotLane(), Is.EqualTo(baselineLanes));
            Assert.That(actual.SnapshotPitch(), Is.EqualTo(baseline.SnapshotPitch()));
            Assert.That(actual.GameSeqCount, Is.EqualTo(baseline.GameSeqCount));
            Assert.That(actual.BgNoteCount, Is.EqualTo(baseline.BgNoteCount));
        });
    }

    [Test]
    public void NearNoteSlideWindowUsesInclusivePositiveStartTimeBoundary()
    {
        var baseline = GenerateTwoToneNotes(0.0f);
        var atBoundary = GenerateTwoToneNotes(0.5f);
        var belowBoundary = GenerateTwoToneNotes(0.499f);
        var sameTimeOnly = GenerateSameTimeChord(5.0f);

        Assert.Multiple(() =>
        {
            Assert.That(baseline.SnapshotStartMs(), Has.Length.EqualTo(2));
            Assert.That(baseline.SnapshotType(), Is.EqualTo(new[] { 0, 0 }));
            Assert.That(atBoundary.SnapshotType(), Is.EqualTo(new[] { 0, 1 }));
            Assert.That(belowBoundary.SnapshotType(), Is.EqualTo(new[] { 0, 0 }));
            Assert.That(sameTimeOnly.SnapshotStartMs(), Has.Length.EqualTo(2));
            Assert.That(sameTimeOnly.SnapshotType(), Is.EqualTo(new[] { 0, 0 }));
        });
    }

    [Test]
    public void NearNoteSlideWindowConvertsLongToSlideWithoutChangingItsDuration()
    {
        var baseline = GenerateTwoLongNotes(0.0f);
        var actual = GenerateTwoLongNotes(0.5f);

        Assert.Multiple(() =>
        {
            Assert.That(baseline.SnapshotType(), Is.EqualTo(new[] { 2, 2 }));
            Assert.That(actual.SnapshotType(), Is.EqualTo(new[] { 2, 1 }));
            Assert.That(actual.SnapshotStartMs(), Is.EqualTo(baseline.SnapshotStartMs()));
            Assert.That(actual.SnapshotDurMs(), Is.EqualTo(baseline.SnapshotDurMs()));
            Assert.That(actual.SnapshotLane(), Is.EqualTo(baseline.SnapshotLane()));
        });
    }

    [Test]
    public void NearNoteSlideWindowLaneRadiusComesFromMinBlockSpacing()
    {
        var ownLaneOnly = GenerateAdjacentLaneNotes(0.5f, 0);
        var oneAdjacentLane = GenerateAdjacentLaneNotes(0.5f, 1);

        Assert.Multiple(() =>
        {
            Assert.That(ownLaneOnly.SnapshotLane(), Is.EqualTo(new[] { 0, 1 }));
            Assert.That(ownLaneOnly.SnapshotType(), Is.EqualTo(new[] { 0, 0 }));
            Assert.That(oneAdjacentLane.SnapshotType(), Is.EqualTo(new[] { 0, 1 }));
        });
    }

    private static KeySequenceGenerator Generate()
    {
        var generator = ConfiguredGenerator();
        generator.RunGenerate(
            new[] { 0, 480, 960, 1440, 1920, 2400 },
            new[] { 1920, 240, 96, 240, 480, 240 },
            new[] { 60, 62, 64, 65, 67, 69 },
            new[] { 100, 100, 100, 100, 100, 100 },
            new[] { 0, 0, 0, 0, 0, 0 },
            new[] { 0, 0, 0, 0, 0, 0 });
        return generator;
    }

    private static KeySequenceGenerator ConfiguredGenerator()
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 4,
            densityCap: 0,
            instantThr: 0.2f,
            shortThr: 1.0f,
            minTapInterval: 1.0f,
            cooldownSec: 2.0f,
            maxTouchVelocity: 300.0f,
            maxTouchCount: 2,
            genInstantConnect: true,
            genShortConnect: true,
            maxInstantConnectSec: 1.0f,
            minBlockSpacing: 1,
            handModelEnabled: true,
            keyWidth: 40.0f,
            screenWidth: 1000.0f);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        return generator;
    }

    private static KeySequenceGenerator GenerateRich(float windowSeconds = 0.0f,
        int minBlockSpacing = 1)
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 8,
            densityCap: 0,
            instantThr: 0.2f,
            shortThr: 0.5f,
            minTapInterval: 0.0f,
            cooldownSec: 0.0f,
            maxTouchVelocity: 100000.0f,
            maxTouchCount: 8,
            genInstantConnect: false,
            genShortConnect: false,
            maxInstantConnectSec: 0.0f,
            minBlockSpacing: minBlockSpacing,
            handModelEnabled: false,
            keyWidth: 80.0f,
            screenWidth: 1000.0f);
        generator.SetNearNoteSlideWindow(windowSeconds);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        generator.RunGenerate(
            new[] { 0, 0, 120, 240, 360, 480, 600, 720, 840 },
            new[] { 240, 960, 240, 960, 240, 960, 240, 960, 240 },
            new[] { 48, 60, 64, 67, 72, 76, 79, 84, 88 },
            new[] { 100, 100, 100, 100, 100, 100, 100, 100, 100 },
            new[] { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
            new[] { 0, 0, 0, 0, 0, 0, 0, 0, 0 });
        return generator;
    }

    private static KeySequenceGenerator GenerateTwoToneNotes(float windowSeconds)
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 8, densityCap: 0, instantThr: 0.2f, shortThr: 1.0f,
            minTapInterval: 0.0f, cooldownSec: 0.0f, maxTouchVelocity: 100000.0f,
            maxTouchCount: 8, genInstantConnect: false, genShortConnect: false,
            maxInstantConnectSec: 0.0f, minBlockSpacing: 0, handModelEnabled: false,
            keyWidth: 80.0f, screenWidth: 1000.0f);
        generator.SetNearNoteSlideWindow(windowSeconds);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        generator.RunGenerate(
            new[] { 0, 480 }, new[] { 240, 240 }, new[] { 48, 72 },
            new[] { 100, 100 }, new[] { 0, 0 }, new[] { 0, 0 });
        return generator;
    }

    private static KeySequenceGenerator GenerateSameTimeChord(float windowSeconds)
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 8, densityCap: 0, instantThr: 0.2f, shortThr: 1.0f,
            minTapInterval: 0.0f, cooldownSec: 0.0f, maxTouchVelocity: 100000.0f,
            maxTouchCount: 8, genInstantConnect: false, genShortConnect: false,
            maxInstantConnectSec: 0.0f, minBlockSpacing: 0, handModelEnabled: false,
            keyWidth: 80.0f, screenWidth: 1000.0f);
        generator.SetNearNoteSlideWindow(windowSeconds);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        generator.RunGenerate(
            new[] { 0, 0 }, new[] { 240, 240 }, new[] { 48, 73 },
            new[] { 100, 100 }, new[] { 0, 0 }, new[] { 0, 0 });
        return generator;
    }

    private static KeySequenceGenerator GenerateTwoLongNotes(float windowSeconds)
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 8, densityCap: 0, instantThr: 0.2f, shortThr: 0.5f,
            minTapInterval: 0.0f, cooldownSec: 0.0f, maxTouchVelocity: 100000.0f,
            maxTouchCount: 8, genInstantConnect: false, genShortConnect: false,
            maxInstantConnectSec: 0.0f, minBlockSpacing: 1, handModelEnabled: false,
            keyWidth: 80.0f, screenWidth: 1000.0f);
        generator.SetNearNoteSlideWindow(windowSeconds);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        generator.RunGenerate(
            new[] { 0, 480 }, new[] { 1200, 1200 }, new[] { 51, 52 },
            new[] { 100, 100 }, new[] { 0, 0 }, new[] { 0, 0 });
        return generator;
    }

    private static KeySequenceGenerator GenerateAdjacentLaneNotes(
        float windowSeconds, int minBlockSpacing)
    {
        var generator = new KeySequenceGenerator();
        generator.Configure(
            laneCount: 8, densityCap: 0, instantThr: 0.2f, shortThr: 1.0f,
            minTapInterval: 0.0f, cooldownSec: 0.0f, maxTouchVelocity: 100000.0f,
            maxTouchCount: 8, genInstantConnect: false, genShortConnect: false,
            maxInstantConnectSec: 0.0f, minBlockSpacing: minBlockSpacing,
            handModelEnabled: false, keyWidth: 80.0f, screenWidth: 1000.0f);
        generator.SetNearNoteSlideWindow(windowSeconds);
        generator.SetMidiTimeParameters(480, new[] { 0 }, new[] { 120.0f });
        generator.RunGenerate(
            new[] { 0, 480 }, new[] { 240, 240 }, new[] { 48, 73 },
            new[] { 100, 100 }, new[] { 0, 0 }, new[] { 0, 0 });
        return generator;
    }

    private static void AssertSameChart(KeySequenceGenerator actual, KeySequenceGenerator expected)
    {
        Assert.That(actual.SnapshotStartMs(), Is.EqualTo(expected.SnapshotStartMs()));
        Assert.That(actual.SnapshotDurMs(), Is.EqualTo(expected.SnapshotDurMs()));
        Assert.That(actual.SnapshotLane(), Is.EqualTo(expected.SnapshotLane()));
        Assert.That(actual.SnapshotPitch(), Is.EqualTo(expected.SnapshotPitch()));
        Assert.That(actual.SnapshotType(), Is.EqualTo(expected.SnapshotType()));
        Assert.That(actual.GameSeqCount, Is.EqualTo(expected.GameSeqCount));
        Assert.That(actual.BgNoteCount, Is.EqualTo(expected.BgNoteCount));
    }
}
