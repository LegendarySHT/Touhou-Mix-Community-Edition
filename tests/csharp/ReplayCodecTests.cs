using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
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
            Assert.That(decoded.Header.Generation.LaneCount,
                Is.EqualTo(recording.Header.Generation.LaneCount));
            Assert.That(decoded.Header.Generation.DensityCapPerSec,
                Is.EqualTo(recording.Header.Generation.DensityCapPerSec));
            Assert.That(decoded.Header.Generation.InstantBlockThreshold,
                Is.EqualTo(recording.Header.Generation.InstantBlockThreshold));
            Assert.That(decoded.Header.Generation.ShortBlockThreshold,
                Is.EqualTo(recording.Header.Generation.ShortBlockThreshold));
            Assert.That(decoded.Header.Generation.MinTapInterval,
                Is.EqualTo(recording.Header.Generation.MinTapInterval));
            Assert.That(decoded.Header.Generation.NearNoteSlideWindowSeconds,
                Is.EqualTo(recording.Header.Generation.NearNoteSlideWindowSeconds));
            Assert.That(decoded.Header.Generation.CooldownSeconds,
                Is.EqualTo(recording.Header.Generation.CooldownSeconds));
            Assert.That(decoded.Header.Generation.MaxTouchMoveVelocity,
                Is.EqualTo(recording.Header.Generation.MaxTouchMoveVelocity));
            Assert.That(decoded.Header.Generation.MaxTouchCount,
                Is.EqualTo(recording.Header.Generation.MaxTouchCount));
            Assert.That(decoded.Header.Generation.GenerateInstantConnect,
                Is.EqualTo(recording.Header.Generation.GenerateInstantConnect));
            Assert.That(decoded.Header.Generation.GenerateShortConnect,
                Is.EqualTo(recording.Header.Generation.GenerateShortConnect));
            Assert.That(decoded.Header.Generation.MaxInstantConnectSeconds,
                Is.EqualTo(recording.Header.Generation.MaxInstantConnectSeconds));
            Assert.That(decoded.Header.Generation.MinBlockSpacing,
                Is.EqualTo(recording.Header.Generation.MinBlockSpacing));
            Assert.That(decoded.Header.Generation.HandModelEnabled,
                Is.EqualTo(recording.Header.Generation.HandModelEnabled));
            Assert.That(decoded.Header.Generation.KeyWidth,
                Is.EqualTo(recording.Header.Generation.KeyWidth));
            Assert.That(decoded.Header.Generation.ScreenWidth,
                Is.EqualTo(recording.Header.Generation.ScreenWidth));
            Assert.That(decoded.Header.Generation.LongMaxTime,
                Is.EqualTo(recording.Header.Generation.LongMaxTime));
            Assert.That(decoded.Header.Generation.LongLengthScaling,
                Is.EqualTo(recording.Header.Generation.LongLengthScaling));
            Assert.That(decoded.Header.Generation.EnabledIndices,
                Is.EqualTo(recording.Header.Generation.EnabledIndices));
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
    public void DecodeRejectsGenerationWithoutCooldown()
    {
        var expanded = Decompress(ReplayCodec.Encode(CreateRecording()));
        var headerLength = BinaryPrimitives.ReadUInt32LittleEndian(expanded.AsSpan(8, 4));
        var header = Encoding.UTF8.GetString(expanded, 12, checked((int)headerLength));
        var withoutCooldown = header.Replace(
            "\"cooldown_seconds\":\"0x40000000\",",
            string.Empty,
            StringComparison.Ordinal);
        Assert.That(withoutCooldown, Is.Not.EqualTo(header));

        var headerBytes = Encoding.UTF8.GetBytes(withoutCooldown);
        using var payload = new MemoryStream();
        payload.Write(expanded, 0, 8);
        Span<byte> lengthBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(lengthBytes, (uint)headerBytes.Length);
        payload.Write(lengthBytes);
        payload.Write(headerBytes);
        payload.Write(expanded, 12 + checked((int)headerLength), expanded.Length - 12 - checked((int)headerLength));

        Assert.That(
            () => ReplayCodec.Decode(Compress(payload.ToArray())),
            Throws.TypeOf<InvalidDataException>()
                .With.Message.EqualTo("missing required property: cooldown_seconds"));
    }

    [Test]
    public void FingerprintsUseExactBitsAndCanonicalConfigOrdering()
    {
        var config = CreateRecording().Header.Generation;
        var baseline = ReplayFingerprints.Config(config);
        var changedBits = CreateRecording().Header.Generation;
        changedBits.InstantBlockThreshold =
            BitConverter.Int32BitsToSingle(BitConverter.SingleToInt32Bits(changedBits.InstantBlockThreshold) + 1);
        var changedCooldown = CreateRecording().Header.Generation;
        changedCooldown.CooldownSeconds =
            BitConverter.Int32BitsToSingle(BitConverter.SingleToInt32Bits(changedCooldown.CooldownSeconds) + 1);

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
            Assert.That(ReplayFingerprints.Config(changedCooldown), Is.Not.EqualTo(baseline));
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

    [Test]
    public void ZeroNearNoteSlideWindowKeepsLegacyConfigFingerprint()
    {
        var legacy = new ReplayGenerationConfig();
        var nonZero = new ReplayGenerationConfig { NearNoteSlideWindowSeconds = 0.125f };

        Assert.Multiple(() =>
        {
            Assert.That(ReplayFingerprints.Config(legacy),
                Is.EqualTo("da660d945dcf4c010f84a6735f8c3b519156cafd8ecf665b5a2ca2c6fc6dd2a5"));
            Assert.That(ReplayFingerprints.Config(nonZero),
                Is.Not.EqualTo(ReplayFingerprints.Config(legacy)));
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
            NearNoteSlideWindowSeconds = 0.125f,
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

    private static byte[] Decompress(byte[] compressed)
    {
        using var input = new MemoryStream(compressed);
        using var gzip = new GZipStream(input, CompressionMode.Decompress);
        using var output = new MemoryStream();
        gzip.CopyTo(output);
        return output.ToArray();
    }

    private static byte[] Compress(byte[] payload)
    {
        using var output = new MemoryStream();
        using (var gzip = new GZipStream(output, CompressionLevel.SmallestSize, leaveOpen: true))
        {
            gzip.Write(payload, 0, payload.Length);
        }
        return output.ToArray();
    }
}
