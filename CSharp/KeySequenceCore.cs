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

    public void SetNearNoteSlideWindow(float seconds)
        => _gen.SetNearNoteSlideWindow(seconds);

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

    /// <summary>
    /// 诊断用：把当前谱面音符数组按与桌面复算工具相同的二进制格式落盘
    /// （int32 laneCount、uint32 count、逐音符 start/dur/lane/pitch/type、uint32 judgmentCount）。
    /// 只在显式开启本地诊断时调用，不参与正常流程。
    /// </summary>
    public bool DumpChartArray(string path, int laneCount)
    {
        if (string.IsNullOrEmpty(path) || _gen.GameSeqCount <= 0)
        {
            return false;
        }
        try
        {
            var starts = _gen.SnapshotStartMs();
            var durations = _gen.SnapshotDurMs();
            var lanes = _gen.SnapshotLane();
            var pitches = _gen.SnapshotPitch();
            var types = _gen.SnapshotType();
            using var stream = new System.IO.FileStream(
                path,
                System.IO.FileMode.Create,
                System.IO.FileAccess.Write);
            using var writer = new System.IO.BinaryWriter(stream);
            writer.Write(laneCount);
            writer.Write((uint)starts.Length);
            for (var index = 0; index < starts.Length; index++)
            {
                writer.Write(starts[index]);
                writer.Write(durations[index]);
                writer.Write(lanes[index]);
                writer.Write(pitches[index]);
                writer.Write(types[index]);
            }
            writer.Write((uint)_gen.JudgmentCount);
            return true;
        }
        catch (System.Exception ex)
        {
            ThreadSafeLog.PrintErr($"[KeySequenceCore] 导出谱面数组失败: {path}: {ex.Message}");
            return false;
        }
    }

    public string GetRuntimeDiagnosticJson()
    {
        var assembly = typeof(KeySequenceGenerator).Assembly;
        var location = assembly.Location ?? string.Empty;
        var fileBytes = 0L;
        var fileSha256 = string.Empty;
        try
        {
            if (!string.IsNullOrEmpty(location) && System.IO.File.Exists(location))
            {
                var bytes = System.IO.File.ReadAllBytes(location);
                fileBytes = bytes.LongLength;
                fileSha256 = System.Convert.ToHexString(
                    System.Security.Cryptography.SHA256.HashData(bytes)).ToLowerInvariant();
            }
        }
        catch (System.Exception ex)
        {
            // Assembly.Location 在移动端可能位于不可读文件系统，诊断字段留空
            ThreadSafeLog.Print($"[KeySequenceCore] 读取程序集诊断信息失败: {ex.Message}");
        }

        var loadedAssemblies = new List<Dictionary<string, object?>>();
        foreach (var loaded in System.AppDomain.CurrentDomain.GetAssemblies())
        {
            if (!string.Equals(loaded.GetName().Name, "Thmix.Core",
                    System.StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            loadedAssemblies.Add(new Dictionary<string, object?>
            {
                ["fullName"] = loaded.FullName,
                ["moduleVersionId"] = loaded.ManifestModule.ModuleVersionId.ToString("D"),
                ["imageRuntimeVersion"] = loaded.ImageRuntimeVersion,
                ["location"] = loaded.Location ?? string.Empty,
            });
        }

        var runtime = new Dictionary<string, object?>
        {
            ["framework"] = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
            ["os"] = System.Runtime.InteropServices.RuntimeInformation.OSDescription,
            ["processArchitecture"] = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture.ToString(),
            ["osArchitecture"] = System.Runtime.InteropServices.RuntimeInformation.OSArchitecture.ToString(),
            ["environmentVersion"] = System.Environment.Version.ToString(),
            ["runtimeDirectory"] = System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory(),
            ["dynamicCodeSupported"] = System.Runtime.CompilerServices.RuntimeFeature.IsDynamicCodeSupported,
            ["dynamicCodeCompiled"] = System.Runtime.CompilerServices.RuntimeFeature.IsDynamicCodeCompiled,
            ["assemblyFullName"] = assembly.FullName,
            ["assemblyVersion"] = assembly.GetName().Version?.ToString() ?? string.Empty,
            ["assemblyInformationalVersion"] = System.Reflection.CustomAttributeExtensions
                .GetCustomAttribute<System.Reflection.AssemblyInformationalVersionAttribute>(assembly)
                ?.InformationalVersion ?? string.Empty,
            ["moduleVersionId"] = assembly.ManifestModule.ModuleVersionId.ToString("D"),
            ["location"] = location,
            ["fileBytes"] = fileBytes,
            ["fileSha256"] = fileSha256,
            ["loadedAssemblies"] = loadedAssemblies,
        };
        return System.Text.Json.JsonSerializer.Serialize(runtime);
    }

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
