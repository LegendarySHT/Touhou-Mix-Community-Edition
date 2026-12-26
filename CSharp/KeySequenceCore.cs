using Godot;
using System.Collections.Generic;
using Thmix.Core.ChartGen;
using Thmix.Core.Replay;

/// <summary>
/// Godot 侧薄壳：完整算法在 Thmix.Core.ChartGen.KeySequenceGenerator（纯 .NET，服务端可复用）。
/// 本类只保留三件事：Godot 对象基类（GDScript 绑定）、MidiCore 解析缓存直读桥接、
/// 把输出序列构建进 FlowAreaCore。
/// </summary>
[GlobalClass]
public partial class KeySequenceCore : RefCounted
{
    private readonly KeySequenceGenerator _gen = new();

    public void Configure(int laneCount, int densityCap, float instantThr, float shortThr,
        float minTapInterval, float cooldownSec, float maxTouchVelocity, int maxTouchCount,
        bool genInstantConnect, bool genShortConnect, float maxInstantConnectSec,
        int minBlockSpacing, bool handModelEnabled, float keyWidth, float screenWidth)
        => _gen.Configure(laneCount, densityCap, instantThr, shortThr, minTapInterval, cooldownSec,
            maxTouchVelocity, maxTouchCount, genInstantConnect, genShortConnect, maxInstantConnectSec,
            minBlockSpacing, handModelEnabled, keyWidth, screenWidth);

    public void SetLongDurationPolicy(float longMaxSec, float longScale)
        => _gen.SetLongDurationPolicy(longMaxSec, longScale);

    public void SetMidiTimeParameters(int timebase, int[] bpmTicks, float[] bpmValues)
        => _gen.SetMidiTimeParameters(timebase, bpmTicks, bpmValues);

    public void RunGenerate(int[] startTick, int[] durTick,
        int[] pitch, int[] velocity,
        int[] track, int[] channel)
        => _gen.RunGenerate(startTick, durTick, pitch, velocity, track, channel);

    public void RunGenerateGather(int[] soaStartTick,
        int[] soaDurTick, int[] soaPitch,
        int[] soaVelocity, int[] soaTrack,
        int[] soaChannel, int[] enabledIdx)
        => _gen.RunGenerateGather(soaStartTick, soaDurTick, soaPitch, soaVelocity,
            soaTrack, soaChannel, enabledIdx);

    /// <summary>
    /// 从 MidiCore 的解析缓存直读 SOA 生成（worker 线程调用）。
    /// 免去把 6 条 PackedInt32Array 从 GDScript 拷进来再拷回去。返回 false 表示缓存缺失。
    /// </summary>
    public bool RunGenerateGatherFromPath(string path, int[] enabledIdx)
    {
        var core = MidiCore.Instance;
        if (core == null || string.IsNullOrEmpty(path))
        {
            return false;
        }
        // 本方法跑在 worker 上：从"主线程排队"到这里之间，2 槽解析缓存可能已被主线程
        // 解析的别的谱面挤掉。EnsureParsedForWorker 会在纯原生路径上就地补解析，
        // 避免静默产出 0 条序列（打歌没有音符）。
        if (!core.EnsureParsedForWorker(path))
        {
            return false;
        }
        if (!core.TryGetSoa(path, out var st, out var du, out var pt, out var ve, out var tr, out var ch))
        {
            return false;
        }
        _gen.RunGenerateGather(st, du, pt, ve, tr, ch, enabledIdx);
        return true;
    }

    public void SetInput(int[] startTick, int[] durTick,
        int[] pitch, int[] velocity,
        int[] track, int[] channel)
        => _gen.SetInput(startTick, durTick, pitch, velocity, track, channel);

    public void SetInputGather(int[] soaStartTick,
        int[] soaDurTick, int[] soaPitch,
        int[] soaVelocity, int[] soaTrack,
        int[] soaChannel, int[] enabledIdx)
        => _gen.SetInputGather(soaStartTick, soaDurTick, soaPitch, soaVelocity,
            soaTrack, soaChannel, enabledIdx);

    public int GameSeqCount => _gen.GameSeqCount;

    public int JudgmentCount => _gen.JudgmentCount;

    public int SeqKeyId(int i) => _gen.SeqKeyId(i);
    public int SeqPitch(int i) => _gen.SeqPitch(i);
    public float SeqStartMs(int i) => _gen.SeqStartMs(i);
    public float SeqDurMs(int i) => _gen.SeqDurMs(i);
    public int SeqType(int i) => _gen.SeqType(i);
    public int SeqLane(int i) => _gen.SeqLane(i);

    public float[] SnapshotStartMs() => _gen.SnapshotStartMs();
    public float[] SnapshotDurMs() => _gen.SnapshotDurMs();
    public int[] SnapshotLane() => _gen.SnapshotLane();
    public int[] SnapshotPitch() => _gen.SnapshotPitch();
    public int[] SnapshotType() => _gen.SnapshotType();
    public string GetChartFingerprint(int laneCount)
        => ReplayFingerprints.Chart(
            laneCount,
            _gen.SnapshotStartMs(),
            _gen.SnapshotDurMs(),
            _gen.SnapshotLane(),
            _gen.SnapshotPitch(),
            _gen.SnapshotType());

    /// <summary>把当前输出序列直接构建到 FlowAreaCore，静态序列不再在 GDScript 侧保存副本。</summary>
    public void BuildFlowAreaCore(FlowAreaCore target, int laneCount, bool connectLines)
    {
        if (target == null) return;
        target.BuildSequences(_gen.SnapshotStartMs(), _gen.SnapshotDurMs(), _gen.SnapshotLane(),
            _gen.SnapshotPitch(), _gen.SnapshotType(), laneCount, connectLines);
    }

    public int BgNoteCount => _gen.BgNoteCount;
    public int BgNoteAt(int j) => _gen.BgNoteAt(j);
    public int ManualCount => _gen.ManualCount;
    public int ManualAt(int i) => _gen.ManualAt(i);
    public int AutoCount => _gen.AutoCount;
    public int AutoAt(int i) => _gen.AutoAt(i);

    public int InputCount => _gen.InputCount;
    public int InputStartTickAt(int i) => _gen.InputStartTickAt(i);
    public int InputPitchAt(int i) => _gen.InputPitchAt(i);
    public int InputVelocityAt(int i) => _gen.InputVelocityAt(i);
    public int InputTrackAt(int i) => _gen.InputTrackAt(i);
    public int InputChannelAt(int i) => _gen.InputChannelAt(i);

    public void ClearOutput() => _gen.ClearOutput();
}
