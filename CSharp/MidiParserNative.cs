using Godot;
using Thmix.Core.Midi;

/// <summary>
/// 面向 GDScript 的 SMF 解析适配壳。解析算法位于 Thmix.Core.Midi.MidiParser；
/// 本类只负责把纯托管结果包装成 Godot 容器，因此必须在主线程调用。
/// </summary>
[GlobalClass]
public partial class MidiParserNative : RefCounted
{
    public Godot.Collections.Dictionary Parse(byte[] bytes)
    {
        var result = new MidiParser().ParsePlain(bytes);
        if (!result.Success)
        {
            return new Godot.Collections.Dictionary
            {
                { "success", false },
                { "error_msg", result.Error },
            };
        }

        var godotInstruments = new Godot.Collections.Dictionary();
        foreach (var trackPair in result.TrackInstruments)
        {
            var trackDict = new Godot.Collections.Dictionary();
            foreach (var channelPair in trackPair.Value)
            {
                trackDict[channelPair.Key] = new Godot.Collections.Dictionary
                {
                    { "bank", channelPair.Value.bank },
                    { "program", channelPair.Value.program },
                };
            }
            godotInstruments[trackPair.Key] = trackDict;
        }

        return new Godot.Collections.Dictionary
        {
            { "success", true },
            { "pitches", result.Pitches },
            { "velocities", result.Velocities },
            { "start_ticks", result.StartTicks },
            { "durations", result.Durations },
            { "track_indices", result.TrackIndices },
            { "channels", result.Channels },
            { "bpm", result.Bpm },
            { "duration_ms", result.DurationMs },
            { "timebase", result.Timebase },
            { "bpm_timeline_ticks", result.BpmTicks },
            { "bpm_timeline_bpms", result.BpmBpms },
            { "bpm_timeline_times_ms", result.BpmTimesMs },
            { "track_channel_groups_keys", result.GroupKeys },
            { "track_channel_groups_offsets", result.GroupOffsets },
            { "track_channel_groups_indices", result.GroupIndices },
            { "track_channel_groups_time_ms", result.GroupTimeMs },
            { "max_end_tick", result.MaxEndTick },
            { "track_count", result.TrackCount },
            { "track_instruments", godotInstruments },
            { "parse_time_ms", result.ParseTimeMs },
        };
    }
}
