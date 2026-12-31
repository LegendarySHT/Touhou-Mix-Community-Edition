using Godot;
using System;
using Thmix.Core.Replay;

/// <summary>
/// GDScript 到纯 .NET ReplayRecorder / ReplaySimulator 的薄适配。
/// 只负责容器转换与错误边界；事件排序、编码、复算都留在 Thmix.Core。
/// </summary>
[GlobalClass]
public partial class ReplayRecorderNative : RefCounted
{
    private readonly ReplayRecorder _recorder = new();
    private string _lastError = string.Empty;
    // 相同状态写入错误首次输出后按固定次数汇总，避免高频状态同步刷屏
    private string _stateErrorSignature = string.Empty;
    private int _stateErrorRepeats;
    private const int StateErrorLogInterval = 100;

    public string GetLastError() => _lastError;

    public bool Begin(
        string midiHash,
        string runtimeChartFingerprint,
        string clientVersion,
        string os,
        string arch,
        string engine,
        Godot.Collections.Dictionary generationSnapshot,
        string judgeStateJson)
    {
        try
        {
            _lastError = string.Empty;
            _stateErrorSignature = string.Empty;
            _stateErrorRepeats = 0;
            if (string.IsNullOrEmpty(runtimeChartFingerprint))
            {
                throw new ArgumentException("runtime chart fingerprint is empty");
            }
            var generation = ReadGeneration(generationSnapshot);
            var header = new ReplayHeader
            {
                ClientVersion = clientVersion,
                Platform = new ReplayPlatformInfo
                {
                    Os = os,
                    Arch = arch,
                    Engine = engine,
                },
                MidiHash = midiHash,
                ChartFingerprint = runtimeChartFingerprint,
                ConfigFingerprint = ReplayFingerprints.Config(generation),
                Generation = generation,
                Judge = ReplayStateCodec.Deserialize(judgeStateJson),
            };
            _recorder.Begin(header);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 开始录制失败: {_lastError}");
            return false;
        }
    }

    public bool Tick(double timeMs)
    {
        try
        {
            _recorder.Tick(timeMs);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 录制 Tick 失败: {_lastError}");
            return false;
        }
    }

    public bool Key(int tokenId, int lane, bool down)
    {
        try
        {
            _recorder.Key(tokenId, checked((short)lane), down);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 录制按键失败: {_lastError}");
            return false;
        }
    }

    public bool Touch(int touchId, float x, float y, int phase)
    {
        try
        {
            _recorder.Touch(touchId, x, y, (ReplayTouchPhase)phase);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 录制触摸失败: {_lastError}");
            return false;
        }
    }

    public bool State(string stateJson)
    {
        try
        {
            _recorder.State(stateJson);
            _stateErrorSignature = string.Empty;
            _stateErrorRepeats = 0;
            return true;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            LogStateError();
            return false;
        }
    }

    private void LogStateError()
    {
        if (_lastError != _stateErrorSignature)
        {
            _stateErrorSignature = _lastError;
            _stateErrorRepeats = 1;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 录制状态写入失败: {_lastError}");
            return;
        }
        _stateErrorRepeats++;
        if (_stateErrorRepeats % StateErrorLogInterval == 0)
        {
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 录制状态写入失败（相同错误已重复 {_stateErrorRepeats} 次）: {_lastError}");
        }
    }

    public void Abort() => _recorder.Abort();

    public Godot.Collections.Dictionary Finalize(
        byte[] midiBytes,
        Godot.Collections.Dictionary scoreSnapshot)
    {
        var result = new Godot.Collections.Dictionary
        {
            { "ok", false },
            { "selfCheckOk", false },
            { "compressedBytes", 0 },
            { "eventCount", _recorder.Recording.Events.Count },
        };
        try
        {
            _lastError = string.Empty;
            var claim = ReadClaim(scoreSnapshot);
            _recorder.SetClaim(claim);

            var simulation = ReplaySimulator.Run(
                midiBytes,
                _recorder.Recording.Header,
                _recorder.Recording.Events);
            var header = _recorder.Recording.Header;
            var diffs = ReplaySimulator.Verify(header, simulation);

            var selfCheck = new ReplayClientSelfCheck
            {
                Ok = diffs.Length == 0,
                Diffs = diffs,
            };
            _recorder.SetSelfCheck(selfCheck);
            var blob = _recorder.Finish();

            result["ok"] = true;
            result["selfCheckOk"] = selfCheck.Ok;
            result["compressedBytes"] = blob.Length;
            result["eventCount"] = _recorder.Recording.Events.Count;
            result["replay"] = blob;
            result["diffs"] = ToGodotArray(selfCheck.Diffs);
            result["chartFingerprint"] = header.ChartFingerprint;
            result["configFingerprint"] = header.ConfigFingerprint;
            return result;
        }
        catch (Exception exception)
        {
            _lastError = exception.GetType().Name + ": " + exception.Message;
            ThreadSafeLog.PrintErr($"[ReplayRecorderNative] 收尾录制失败: {_lastError}");
            result["error"] = _lastError;
            result["diffs"] = ToGodotArray(new[] { _lastError });
            return result;
        }
    }

    private static ReplayClaim ReadClaim(Godot.Collections.Dictionary snapshot)
    {
        var counts = Require(snapshot, "judge_counts").AsGodotDictionary();
        var rank = Require(snapshot, "rank").AsString();
        return new ReplayClaim
        {
            TotalScore = Require(snapshot, "total_score").AsInt32(),
            MaxCombo = Require(snapshot, "max_combo").AsInt32(),
            Accuracy = Require(snapshot, "accuracy").AsDouble(),
            Pp = Require(snapshot, "pp").AsDouble(),
            Rank = rank,
            Perfect = ReadCount(counts, 0),
            Great = ReadCount(counts, 1),
            Good = ReadCount(counts, 2),
            Bad = ReadCount(counts, 3),
            Miss = ReadCount(counts, 4),
            Early = Require(snapshot, "early_count").AsInt32(),
            Late = Require(snapshot, "late_count").AsInt32(),
            TotalNotes = Require(snapshot, "total_notes").AsInt32(),
            Cleared = rank != "F" && rank != "W",
            PlayDurationMs = snapshot.TryGetValue("play_duration_ms", out var duration)
                ? duration.AsDouble()
                : 0.0,
        };
    }

    private static ReplayGenerationConfig ReadGeneration(
        Godot.Collections.Dictionary snapshot)
    {
        var config = Require(snapshot, "config").AsGodotDictionary();
        return new ReplayGenerationConfig
        {
            LaneCount = Require(config, "lane_count").AsInt32(),
            DensityCapPerSec = Require(config, "density_cap_per_sec").AsInt32(),
            InstantBlockThreshold = Require(config, "instant_block_threshold").AsSingle(),
            ShortBlockThreshold = Require(config, "short_block_threshold").AsSingle(),
            MinTapInterval = Require(config, "min_tap_interval").AsSingle(),
            NearNoteSlideWindowSeconds = config.TryGetValue(
                "near_note_slide_window_seconds", out var nearWindow) ? nearWindow.AsSingle() : 0.0f,
            CooldownSeconds = Require(config, "cooldown_seconds").AsSingle(),
            MaxTouchMoveVelocity = Require(config, "max_touch_move_velocity").AsSingle(),
            MaxTouchCount = Require(config, "max_touch_count").AsInt32(),
            GenerateInstantConnect = Require(config, "generate_instant_connect").AsBool(),
            GenerateShortConnect = Require(config, "generate_short_connect").AsBool(),
            MaxInstantConnectSeconds = Require(config, "max_instant_connect_seconds").AsSingle(),
            MinBlockSpacing = Require(config, "min_block_spacing").AsInt32(),
            HandModelEnabled = Require(config, "hand_model_enabled").AsBool(),
            KeyWidth = Require(config, "key_width").AsSingle(),
            ScreenWidth = Require(config, "screen_width").AsSingle(),
            LongMaxTime = Require(config, "long_max_time").AsSingle(),
            LongLengthScaling = Require(config, "long_length_scaling").AsSingle(),
            EnabledIndices = Require(snapshot, "enabledIndices").AsInt32Array(),
        };
    }

    private static int ReadCount(Godot.Collections.Dictionary counts, int judgment)
    {
        if (!counts.TryGetValue(judgment, out var value))
        {
            throw new ArgumentException($"missing judge_counts[{judgment}]");
        }
        return value.AsInt32();
    }

    private static Godot.Variant Require(
        Godot.Collections.Dictionary dictionary,
        string key)
    {
        if (!dictionary.TryGetValue(key, out var value))
        {
            throw new ArgumentException($"missing required field: {key}");
        }
        return value;
    }

    private static Godot.Collections.Array<string> ToGodotArray(string[] values)
        => new(values);
}
