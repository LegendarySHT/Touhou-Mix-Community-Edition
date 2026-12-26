using NUnit.Framework;
using Thmix.Core.Midi;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class MidiParserTests
{
    [Test]
    public void ParsePlainPairsNotesAndMergesTempoAcrossTracks()
    {
        var bytes = BuildTwoTrackMidi();

        var result = new MidiParser().ParsePlain(bytes);

        Assert.Multiple(() =>
        {
            Assert.That(result.Success, Is.True, result.Error);
            Assert.That(result.Timebase, Is.EqualTo(480));
            Assert.That(result.TrackCount, Is.EqualTo(2));
            Assert.That(result.Pitches, Is.EqualTo(new[] { 60, 64 }));
            Assert.That(result.Velocities, Is.EqualTo(new[] { 100, 110 }));
            Assert.That(result.StartTicks, Is.EqualTo(new[] { 0, 480 }));
            Assert.That(result.Durations, Is.EqualTo(new[] { 480, 480 }));
            Assert.That(result.BpmTicks, Is.EqualTo(new[] { 0, 480 }));
            Assert.That(result.BpmBpms, Is.EqualTo(new[] { 120.0f, 240.0f }));
            Assert.That(result.BpmTimesMs, Is.EqualTo(new[] { 0.0f, 500.0f }));
            Assert.That(result.DurationMs, Is.EqualTo(750.0).Within(1e-9));
            Assert.That(result.MaxEndTick, Is.EqualTo(960));
            Assert.That(result.GroupKeys, Is.EqualTo(new[] { 0x100 }));
            Assert.That(result.GroupIndices, Is.EqualTo(new[] { 0, 1 }));
            Assert.That(result.TrackInstruments[1][0], Is.EqualTo((256, 5)));
        });
    }

    [Test]
    public void ParsePlainRejectsInvalidHeaderWithoutThrowing()
    {
        var result = new MidiParser().ParsePlain("not-a-midi"u8.ToArray());

        Assert.That(result.Success, Is.False);
        Assert.That(result.Error, Does.Contain("Invalid MThd header"));
    }

    private static byte[] BuildTwoTrackMidi()
    {
        var conductor = new List<byte>();
        WriteMeta(conductor, 0, 0x51, new byte[] { 0x07, 0xA1, 0x20 });
        WriteMeta(conductor, 480, 0x51, new byte[] { 0x03, 0xD0, 0x90 });
        WriteMeta(conductor, 0, 0x2F, Array.Empty<byte>());

        var notes = new List<byte>();
        WriteChannel(notes, 0, 0xB0, 0, 2);
        WriteChannel(notes, 0, 0xC0, 5);
        WriteChannel(notes, 0, 0x90, 60, 100);
        WriteChannel(notes, 480, 0x80, 60, 0);
        WriteChannel(notes, 0, 0x90, 64, 110);
        WriteChannel(notes, 480, 0x80, 64, 0);
        WriteMeta(notes, 0, 0x2F, Array.Empty<byte>());

        var output = new List<byte>();
        output.AddRange("MThd"u8);
        output.AddRange(BigEndian32(6));
        output.AddRange(BigEndian16(1));
        output.AddRange(BigEndian16(2));
        output.AddRange(BigEndian16(480));
        AddTrack(output, conductor);
        AddTrack(output, notes);
        return output.ToArray();
    }

    private static void AddTrack(List<byte> output, List<byte> events)
    {
        output.AddRange("MTrk"u8);
        output.AddRange(BigEndian32(events.Count));
        output.AddRange(events);
    }

    private static void WriteChannel(List<byte> output, int delta, byte status,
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
        Span<byte> buffer = stackalloc byte[4];
        var count = 0;
        buffer[count++] = (byte)(value & 0x7F);
        value >>= 7;
        while (value > 0)
        {
            buffer[count++] = (byte)((value & 0x7F) | 0x80);
            value >>= 7;
        }
        for (var index = count - 1; index >= 0; index--)
        {
            output.Add(buffer[index]);
        }
    }

    private static byte[] BigEndian16(int value)
        => new[] { (byte)(value >> 8), (byte)value };

    private static byte[] BigEndian32(int value)
        => new[]
        {
            (byte)(value >> 24),
            (byte)(value >> 16),
            (byte)(value >> 8),
            (byte)value,
        };
}
