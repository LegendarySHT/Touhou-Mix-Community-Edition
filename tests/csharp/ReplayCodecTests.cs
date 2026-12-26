using NUnit.Framework;
using Thmix.Core.Replay;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class ReplayCodecTests
{
    [Test]
    public void EncodeDecodePreservesFloatBitsAndOrderedEvents()
    {
        var recording = CreateRecording();

        var encoded = ReplayCodec.Encode(recording);
        var decoded = ReplayCodec.Decode(encoded);

        Assert.Multiple(() =>
        {
            Assert.That(encoded.Take(2), Is.EqualTo(new byte[] { 0x1F, 0x8B }));
            Assert.That(decoded.Header.SchemaVersion, Is.EqualTo(1));
            Assert.That(decoded.Header.MidiHash, Is.EqualTo("0123456789abcdef0123456789abcdef"));
            Assert.That(decoded.Header.Generation.InstantBlockThreshold,
                Is.EqualTo(recording.Header.Generation.InstantBlockThreshold));
            Assert.That(decoded.Header.ConfigFingerprint, Is.EqualTo(recording.Header.ConfigFingerprint));
            Assert.That(decoded.Header.ChartFingerprint, Is.EqualTo(recording.Header.ChartFingerprint));
            Assert.That(decoded.Header.Judge.LaneCenters,
                Is.EqualTo(recording.Header.Judge.LaneCenters));
            Assert.That(decoded.Header.Judge.Windows.PerfectMs,
                Is.EqualTo(recording.Header.Judge.Windows.PerfectMs));
            Assert.That(decoded.Header.Claim.Accuracy,
                Is.EqualTo(recording.Header.Claim.Accuracy));
            Assert.That(decoded.Events.Count, Is.EqualTo(4));
            Assert.That(decoded.Events.Select(item => item.Kind), Is.EqualTo(new[]
            {
                ReplayEventKind.Tick,
                ReplayEventKind.Key,
                ReplayEventKind.Touch,
                ReplayEventKind.State,
            }));
            Assert.That(decoded.Events[0].TimeMs, Is.EqualTo(-1000.125));
            Assert.That(decoded.Events[1].TokenId, Is.EqualTo(42));
            Assert.That(decoded.Events[1].Lane, Is.EqualTo((short)7));
            Assert.That(decoded.Events[1].Down, Is.True);
            Assert.That(decoded.Events[2].TouchPhase, Is.EqualTo(ReplayTouchPhase.Move));
            Assert.That(ReplayStateCodec.Deserialize(decoded.Events[3].StateJson).JudgeMode,
                Is.EqualTo(0));
        });
    }

    [Test]
    public void DecodeRejectsNonReplayBytes()
    {
        Assert.That(
            () => ReplayCodec.Decode("not a gzip replay"u8.ToArray()),
            Throws.TypeOf<InvalidDataException>());
    }

    [Test]
    public void FingerprintsUseExactBitsAndCanonicalConfigOrdering()
    {
        var config = CreateRecording().Header.Generation;
        var baseline = ReplayFingerprints.Config(config);
        var changedBits = CreateRecording().Header.Generation;
        changedBits.InstantBlockThreshold =
            BitConverter.Int32BitsToSingle(BitConverter.SingleToInt32Bits(changedBits.InstantBlockThreshold) + 1);

        var chart = ReplayFingerprints.Chart(
            4,
            new[] { 0.0f, 1000.25f },
            new[] { 250.5f, 0.0f },
            new[] { 0, 3 },
            new[] { 60, 72 },
            new[] { 0, 2 });

        Assert.Multiple(() =>
        {
            Assert.That(baseline, Has.Length.EqualTo(64));
            Assert.That(ReplayFingerprints.Config(changedBits), Is.Not.EqualTo(baseline));
            Assert.That(chart, Has.Length.EqualTo(64));
            Assert.That(chart, Is.Not.EqualTo(ReplayFingerprints.Chart(
                4,
                new[] { 0.0f, 1000.25f },
                new[] { 250.5f, 0.0f },
                new[] { 0, 2 },
                new[] { 60, 72 },
                new[] { 0, 2 })));
        });
    }

    private static ReplayRecording CreateRecording()
    {
        var config = new ReplayGenerationConfig
        {
            LaneCount = 4,
            DensityCapPerSec = 8,
            InstantBlockThreshold = BitConverter.Int32BitsToSingle(0x3e4ccccd),
            ShortBlockThreshold = 1.0f,
            MinTapInterval = 1.0f,
            CooldownSeconds = 2.0f,
            MaxTouchMoveVelocity = 300.0f,
            MaxTouchCount = 2,
            GenerateInstantConnect = true,
            GenerateShortConnect = true,
            MaxInstantConnectSeconds = 1.0f,
            MinBlockSpacing = 1,
            HandModelEnabled = true,
            KeyWidth = 40.0f,
            ScreenWidth = 1920.0f,
            LongMaxTime = 0.0f,
            LongLengthScaling = 1.0f,
            EnabledIndices = new[] { 0, 2, 5 },
        };
        var judge = new ReplayJudgeConfig
        {
            JudgeMode = 0,
            LaneCount = 4,
            LaneCenters = new[]
            {
                BitConverter.Int32BitsToSingle(0x43160000),
                BitConverter.Int32BitsToSingle(0x43c80000),
                BitConverter.Int32BitsToSingle(0x44160000),
                BitConverter.Int32BitsToSingle(0x447a0000),
            },
        };
        var header = new ReplayHeader
        {
            ClientVersion = "0.0.0-test",
            Platform = new ReplayPlatformInfo { Os = "windows", Arch = "x64", Engine = "4.8" },
            MidiHash = "0123456789abcdef0123456789abcdef",
            ChartFingerprint = new string('a', 64),
            ConfigFingerprint = ReplayFingerprints.Config(config),
            Generation = config,
            Judge = judge,
            Claim = new ReplayClaim
            {
                TotalScore = 123456,
                MaxCombo = 42,
                Accuracy = 0.987654321,
                Pp = 12.25,
                Rank = "SS",
                Perfect = 40,
                Great = 2,
                TotalNotes = 45,
                Cleared = true,
                PlayDurationMs = 90000.125,
            },
            ClientSelfCheck = new ReplayClientSelfCheck { Ok = true },
        };
        return new ReplayRecording
        {
            Header = header,
            Events =
            {
                ReplayEvent.Tick(-1000.125),
                ReplayEvent.Key(42, 7, true),
                ReplayEvent.TouchInput(3, 123.5f, 456.25f, ReplayTouchPhase.Move),
                ReplayEvent.State(ReplayStateCodec.Serialize(judge)),
            },
        };
    }
}
