using System.Buffers.Binary;
using Thmix.Core.Replay;

namespace THMIX.CE.Tests;

internal static class ReplayTestData
{
    public static byte[] BuildTwoSecondNoteMidi()
    {
        var track = new List<byte>();
        WriteMeta(track, 0, 0x51, new byte[] { 0x07, 0xA1, 0x20 });
        WriteMeta(track, 0, 0x03, "replay-test"u8.ToArray());
        WriteChannel(track, 0, 0x90, 60, 100);
        WriteChannel(track, 1920, 0x80, 60, 0);
        WriteMeta(track, 0, 0x2F, Array.Empty<byte>());

        var output = new List<byte>();
        output.AddRange("MThd"u8);
        WriteBigEndian32(output, 6);
        WriteBigEndian16(output, 1);
        WriteBigEndian16(output, 1);
        WriteBigEndian16(output, 480);
        output.AddRange("MTrk"u8);
        WriteBigEndian32(output, track.Count);
        output.AddRange(track);
        return output.ToArray();
    }

    public static byte[] BuildTwoBlockMidi()
    {
        var track = new List<byte>();
        WriteMeta(track, 0, 0x51, new byte[] { 0x07, 0xA1, 0x20 });
        WriteChannel(track, 0, 0x90, 48, 100);
        WriteChannel(track, 240, 0x80, 48, 0);
        WriteChannel(track, 240, 0x90, 73, 100);
        WriteChannel(track, 240, 0x80, 73, 0);
        WriteMeta(track, 0, 0x2F, Array.Empty<byte>());

        var output = new List<byte>();
        output.AddRange("MThd"u8);
        WriteBigEndian32(output, 6);
        WriteBigEndian16(output, 1);
        WriteBigEndian16(output, 1);
        WriteBigEndian16(output, 480);
        output.AddRange("MTrk"u8);
        WriteBigEndian32(output, track.Count);
        output.AddRange(track);
        return output.ToArray();
    }

    public static ReplayGenerationConfig CreateGenerationConfig()
        => new()
        {
            LaneCount = 1,
            DensityCapPerSec = 0,
            InstantBlockThreshold = 0.2f,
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
            ScreenWidth = 1000.0f,
            LongMaxTime = 0.0f,
            LongLengthScaling = 1.0f,
            EnabledIndices = new[] { 0 },
        };

    public static ReplayJudgeConfig CreateJudgeConfig(bool autoMode)
        => new()
        {
            AutoMode = autoMode,
            LaneCount = 1,
            LaneCenters = new[] { 500.0f },
            ViewportWidth = 1000.0f,
            ViewportHeight = 1000.0f,
            JudgeLineY = 800.0f,
            FallDistance = 1000.0f,
            FallPreMs = 1000.0f,
            LeadTimeMs = 1000.0f,
            FallSpeed = 1.0f,
            AfterSpeedInv = 1.0f,
            NoteJudgeWidth = 100.0f,
            NoteVisualWidth = 100.0f,
            BlockHalfHeight = 20.0f,
            SlideHalfHeight = 20.0f,
            LongHeadHalfHeight = 20.0f,
            LongTailHalfHeight = 20.0f,
            BeforeCurveLut = new[] { 0.0f, 1.0f },
            AfterCurveLut = new[] { 0.0f, 1.0f },
        };

    public static ReplayHeader CreateHeader(bool autoMode)
        => new()
        {
            ClientVersion = "replay-test",
            Platform = new ReplayPlatformInfo
            {
                Os = "windows",
                Arch = "x64",
                Engine = "4.8",
            },
            MidiHash = "replay-test-midi",
            Generation = CreateGenerationConfig(),
            Judge = CreateJudgeConfig(autoMode),
            EndReason = "finished",
        };

    private static void WriteChannel(
        List<byte> output,
        int delta,
        byte status,
        params byte[] data)
    {
        WriteVariableLength(output, delta);
        output.Add(status);
        output.AddRange(data);
    }

    private static void WriteMeta(List<byte> output, int delta, byte type, byte[] data)
    {
        WriteVariableLength(output, delta);
        output.Add(0xFF);
        output.Add(type);
        WriteVariableLength(output, data.Length);
        output.AddRange(data);
    }

    private static void WriteVariableLength(List<byte> output, int value)
    {
        Span<byte> bytes = stackalloc byte[4];
        var count = 0;
        bytes[count++] = (byte)(value & 0x7F);
        value >>= 7;
        while (value > 0)
        {
            bytes[count++] = (byte)((value & 0x7F) | 0x80);
            value >>= 7;
        }
        for (var index = count - 1; index >= 0; index--)
        {
            output.Add(bytes[index]);
        }
    }

    private static void WriteBigEndian16(List<byte> output, int value)
    {
        output.Add((byte)(value >> 8));
        output.Add((byte)value);
    }

    private static void WriteBigEndian32(List<byte> output, int value)
    {
        Span<byte> bytes = stackalloc byte[4];
        BinaryPrimitives.WriteInt32BigEndian(bytes, value);
        output.AddRange(bytes.ToArray());
    }
}
