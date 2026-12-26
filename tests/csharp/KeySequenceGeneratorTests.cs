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
}
