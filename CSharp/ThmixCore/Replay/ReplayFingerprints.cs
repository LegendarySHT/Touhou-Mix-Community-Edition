using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Thmix.Core.Replay;

public static class ReplayFingerprints
{
    private static readonly byte[] ChartPrefix = Encoding.ASCII.GetBytes("THMCHART1");
    private static readonly byte[] ConfigPrefix = Encoding.ASCII.GetBytes("THMCFG1");

    public static string Chart(
        int laneCount,
        float[] startsMs,
        float[] durationsMs,
        int[] lanes,
        int[] pitches,
        int[] types)
    {
        ArgumentNullException.ThrowIfNull(startsMs);
        ArgumentNullException.ThrowIfNull(durationsMs);
        ArgumentNullException.ThrowIfNull(lanes);
        ArgumentNullException.ThrowIfNull(pitches);
        ArgumentNullException.ThrowIfNull(types);
        if (durationsMs.Length != startsMs.Length
            || lanes.Length != startsMs.Length
            || pitches.Length != startsMs.Length
            || types.Length != startsMs.Length)
        {
            throw new ArgumentException("chart arrays must have the same length");
        }

        using var stream = new MemoryStream();
        using (var writer = new BinaryWriter(stream, Encoding.UTF8, leaveOpen: true))
        {
            writer.Write(ChartPrefix);
            writer.Write((uint)laneCount);
            writer.Write((uint)startsMs.Length);
            for (var index = 0; index < startsMs.Length; index++)
            {
                writer.Write(startsMs[index]);
                writer.Write(durationsMs[index]);
                writer.Write(lanes[index]);
                writer.Write(pitches[index]);
                writer.Write(types[index]);
            }
        }
        return Convert.ToHexStringLower(SHA256.HashData(stream.ToArray()));
    }

    public static string Config(ReplayGenerationConfig config)
    {
        ArgumentNullException.ThrowIfNull(config);
        var canonical = ReplayJson.WriteGenerationCanonical(config);
        var input = new byte[ConfigPrefix.Length + canonical.Length];
        ConfigPrefix.CopyTo(input, 0);
        canonical.CopyTo(input, ConfigPrefix.Length);
        return Convert.ToHexStringLower(SHA256.HashData(input));
    }
}
