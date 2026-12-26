using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace Thmix.Core.Replay;

/// <summary>
/// Replay v1 容器编解码：gzip(magic | u32 headerLength | UTF-8 header JSON | binary events)。
/// 解码器对所有长度字段设上限，供服务端直接处理不可信输入。
/// </summary>
public static class ReplayCodec
{
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("THMRPLY1");
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    public const int MaxCompressedBytes = 16 * 1024 * 1024;
    public const int MaxExpandedBytes = 64 * 1024 * 1024;
    public const int MaxHeaderBytes = 1024 * 1024;
    public const int MaxStateBytes = 1024 * 1024;

    public static byte[] Encode(ReplayRecording recording)
    {
        ArgumentNullException.ThrowIfNull(recording);
        var headerBytes = ReplayJson.WriteHeader(recording.Header);
        if (headerBytes.Length > MaxHeaderBytes)
        {
            throw new InvalidDataException("replay header exceeds size limit");
        }

        using var payload = new MemoryStream();
        payload.Write(Magic);
        Span<byte> lengthBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(lengthBytes, (uint)headerBytes.Length);
        payload.Write(lengthBytes);
        payload.Write(headerBytes);

        ulong eventCount = 0;
        using (var writer = new BinaryWriter(payload, StrictUtf8, leaveOpen: true))
        {
            foreach (var replayEvent in recording.Events)
            {
                if (replayEvent.Kind == ReplayEventKind.End)
                {
                    throw new InvalidDataException("END marker is written by ReplayCodec.Encode");
                }
                WriteEvent(writer, replayEvent);
                eventCount++;
            }
            WriteEvent(writer, ReplayEvent.EndMarker(eventCount));
        }

        if (payload.Length > MaxExpandedBytes)
        {
            throw new InvalidDataException("replay expanded payload exceeds size limit");
        }

        payload.Position = 0;
        using var compressed = new MemoryStream();
        using (var gzip = new GZipStream(compressed, CompressionLevel.SmallestSize, leaveOpen: true))
        {
            payload.CopyTo(gzip);
        }
        if (compressed.Length > MaxCompressedBytes)
        {
            throw new InvalidDataException("replay compressed payload exceeds size limit");
        }
        return compressed.ToArray();
    }

    public static ReplayRecording Decode(byte[] compressed)
    {
        ArgumentNullException.ThrowIfNull(compressed);
        if (compressed.Length == 0 || compressed.Length > MaxCompressedBytes)
        {
            throw new InvalidDataException("replay compressed payload has an invalid size");
        }

        byte[] payload;
        using (var input = new MemoryStream(compressed, writable: false))
        using (var gzip = new GZipStream(input, CompressionMode.Decompress))
        using (var output = new MemoryStream())
        {
            var buffer = new byte[16 * 1024];
            while (true)
            {
                var read = gzip.Read(buffer, 0, buffer.Length);
                if (read == 0)
                {
                    break;
                }
                if (output.Length + read > MaxExpandedBytes)
                {
                    throw new InvalidDataException("replay expanded payload exceeds size limit");
                }
                output.Write(buffer, 0, read);
            }
            payload = output.ToArray();
        }

        if (payload.Length < Magic.Length + 4
            || !payload.AsSpan(0, Magic.Length).SequenceEqual(Magic))
        {
            throw new InvalidDataException("invalid replay magic");
        }

        var headerLength = BinaryPrimitives.ReadUInt32LittleEndian(
            payload.AsSpan(Magic.Length, 4));
        if (headerLength == 0 || headerLength > MaxHeaderBytes)
        {
            throw new InvalidDataException("invalid replay header length");
        }
        var headerStart = Magic.Length + 4;
        if (headerLength > payload.Length - headerStart)
        {
            throw new InvalidDataException("replay header is truncated");
        }

        var header = ReplayJson.ReadHeader(
            payload.AsMemory(headerStart, checked((int)headerLength)));
        var events = new List<ReplayEvent>();
        using var stream = new MemoryStream(
            payload, headerStart + checked((int)headerLength),
            payload.Length - headerStart - checked((int)headerLength), writable: false);
        using var reader = new BinaryReader(stream, StrictUtf8, leaveOpen: false);
        while (stream.Position < stream.Length)
        {
            var kind = (ReplayEventKind)reader.ReadByte();
            if (kind == ReplayEventKind.End)
            {
                var declaredCount = reader.ReadUInt64();
                if (declaredCount != (ulong)events.Count)
                {
                    throw new InvalidDataException("replay END event count does not match");
                }
                if (stream.Position != stream.Length)
                {
                    throw new InvalidDataException("data follows the replay END marker");
                }
                return new ReplayRecording { Header = header, Events = events };
            }
            events.Add(ReadEvent(reader, kind));
        }

        throw new InvalidDataException("replay END marker is missing");
    }

    private static void WriteEvent(BinaryWriter writer, ReplayEvent replayEvent)
    {
        writer.Write((byte)replayEvent.Kind);
        switch (replayEvent.Kind)
        {
            case ReplayEventKind.Tick:
                writer.Write(replayEvent.TimeMs);
                break;
            case ReplayEventKind.Key:
                writer.Write(replayEvent.TokenId);
                writer.Write(replayEvent.Lane);
                writer.Write((byte)(replayEvent.Down ? 1 : 0));
                break;
            case ReplayEventKind.Touch:
                writer.Write(replayEvent.TouchId);
                writer.Write(replayEvent.X);
                writer.Write(replayEvent.Y);
                writer.Write((byte)replayEvent.TouchPhase);
                break;
            case ReplayEventKind.State:
                {
                    var bytes = StrictUtf8.GetBytes(replayEvent.StateJson);
                    if (bytes.Length > MaxStateBytes)
                    {
                        throw new InvalidDataException("replay STATE payload exceeds size limit");
                    }
                    writer.Write((uint)bytes.Length);
                    writer.Write(bytes);
                    break;
                }
            case ReplayEventKind.End:
                writer.Write(replayEvent.EventCount);
                break;
            default:
                throw new InvalidDataException($"unknown replay event kind: {replayEvent.Kind}");
        }
    }

    private static ReplayEvent ReadEvent(BinaryReader reader, ReplayEventKind kind)
    {
        switch (kind)
        {
            case ReplayEventKind.Tick:
                return ReplayEvent.Tick(reader.ReadDouble());
            case ReplayEventKind.Key:
                {
                    var tokenId = reader.ReadInt32();
                    var lane = reader.ReadInt16();
                    var down = reader.ReadByte();
                    if (down > 1)
                    {
                        throw new InvalidDataException("invalid replay key state");
                    }
                    return ReplayEvent.Key(tokenId, lane, down == 1);
                }
            case ReplayEventKind.Touch:
                {
                    var touchId = reader.ReadInt32();
                    var x = reader.ReadSingle();
                    var y = reader.ReadSingle();
                    var phase = reader.ReadByte();
                    if (phase > (byte)ReplayTouchPhase.Up)
                    {
                        throw new InvalidDataException("invalid replay touch phase");
                    }
                    return ReplayEvent.TouchInput(touchId, x, y, (ReplayTouchPhase)phase);
                }
            case ReplayEventKind.State:
                {
                    var length = reader.ReadUInt32();
                    if (length == 0 || length > MaxStateBytes)
                    {
                        throw new InvalidDataException("invalid replay STATE length");
                    }
                    var bytes = reader.ReadBytes(checked((int)length));
                    if (bytes.Length != length)
                    {
                        throw new InvalidDataException("replay STATE payload is truncated");
                    }
                    string json;
                    try
                    {
                        json = StrictUtf8.GetString(bytes);
                    }
                    catch (DecoderFallbackException exception)
                    {
                        throw new InvalidDataException("replay STATE is not valid UTF-8", exception);
                    }
                    return ReplayEvent.State(json);
                }
            default:
                throw new InvalidDataException($"unknown replay event kind: {(byte)kind}");
        }
    }
}
