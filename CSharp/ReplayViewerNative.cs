using Godot;
using System;
using System.Collections.Generic;
using System.IO;
using Thmix.Core.Judge;
using Thmix.Core.Replay;
using Thmix.Core.Scoring;

/// <summary>
/// 回放观看用的薄适配壳：解码回放、按 header 重生成谱面、逐事件重放并输出
/// 判定时间线、分数快照与校验差异。解码、生成与指纹算法在 Thmix.Core，
/// 判定与计分复用 JudgeCore / ScoreCore。
/// </summary>
[GlobalClass]
public partial class ReplayViewerNative : RefCounted
{
    private sealed class JudgmentTimelineEntry
    {
        public double TimeMs;
        public int NoteIndex;
        public int Result;
        public string ResultName = string.Empty;
        public int BlockType;
        public int NoteType;
        public double TimingSeconds;
        public double SignedOffsetSeconds;
        public int LongInstanceId;
        public double LongDurationSeconds;
        public bool IsTail;
        public int Lane;
        public float StartMs;
        public float DurationMs;
        public bool TriggerVibration;
        public bool LightLane;
        public bool PlayTailEffect;
    }

    private sealed class ScoreUpdateEntry
    {
        public double TimeMs;
        public int TotalScore;
        public int Combo;
        public double Accuracy;
        public double Pp;
        public int Perfect;
        public int Great;
        public int Good;
        public int Bad;
        public int Miss;
        public int Early;
        public int Late;
        public int JudgmentStart;
        public int JudgmentEnd;
    }

    private sealed class TouchEventEntry
    {
        public double TimeMs;
        public int TouchId;
        public float X;
        public float Y;
        public int Phase;
    }

    private sealed class KeyEventEntry
    {
        public double TimeMs;
        public int TokenId;
        public int Lane;
        public bool Down;
    }

    private ReplayHeader? _header;
    private List<ReplayEvent> _events = new();
    private ReplayChart? _chart;
    private ReplayClaim? _resultClaim;
    private readonly List<JudgmentTimelineEntry> _judgments = new();
    private readonly List<ScoreUpdateEntry> _scoreUpdates = new();
    // 统计模式下的准度样本：时间与准度平行存储，避免构建播放用的完整快照列表
    private readonly List<double> _statAccuracyTimes = new();
    private readonly List<double> _statAccuracyValues = new();
    private readonly List<TouchEventEntry> _touchEvents = new();
    private readonly List<KeyEventEntry> _keyEvents = new();
    private readonly List<string> _fingerprintDiffs = new();
    private readonly List<string> _verifyDiffs = new();
    private bool _hasSimulated;
    private bool _hasReplayStats;
    private double _timingMeanMs;
    private double _timingStddevMs;
    private int _timingOffsetCount;
    private int _earlyCount;
    private int _lateCount;
    private int[] _timingHistogram = Array.Empty<int>();
    private int[] _perfectTimingCounts = Array.Empty<int>();
    private double _endTimeMs;
    private string _lastError = string.Empty;

    public string GetLastError() => _lastError;

    /// <summary>回放事件流中最后一个 Tick 的时间（毫秒），用于限制中途结束回放的播放长度。</summary>
    public double GetEndTimeMs()
    {
        _lastError = string.Empty;
        return _endTimeMs;
    }

    public bool Load(byte[] compressed)
    {
        try
        {
            _lastError = string.Empty;
            ResetLoadedState();
            var recording = ReplayCodec.Decode(compressed);
            _header = recording.Header;
            _events = recording.Events;
            return true;
        }
        catch (Exception exception)
        {
            _lastError = DescribeError(exception);
            ThreadSafeLog.PrintErr($"[ReplayViewerNative] 加载回放失败: {_lastError}");
            ResetLoadedState();
            return false;
        }
    }

    public Godot.Collections.Dictionary GetHeader()
    {
        if (_header == null)
        {
            _lastError = "replay has not been loaded";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        var header = _header;
        return new Godot.Collections.Dictionary
        {
            { "schemaVersion", header.SchemaVersion },
            { "clientVersion", header.ClientVersion },
            {
                "platform",
                new Godot.Collections.Dictionary
                {
                    { "os", header.Platform.Os },
                    { "arch", header.Platform.Arch },
                    { "engine", header.Platform.Engine },
                }
            },
            { "generatorVersion", header.GeneratorVersion },
            { "judgeVersion", header.JudgeVersion },
            { "scoreVersion", header.ScoreVersion },
            { "midiHash", header.MidiHash },
            { "chartFingerprint", header.ChartFingerprint },
            { "configFingerprint", header.ConfigFingerprint },
            { "generation", BuildGenerationDictionary(header.Generation) },
            { "judge", BuildJudgeStateDictionary(header.Judge) },
            { "claim", BuildClaimDictionary(header.Claim) },
            {
                "clientSelfCheck",
                new Godot.Collections.Dictionary
                {
                    { "ok", header.ClientSelfCheck.Ok },
                    { "diffs", ToGodotArray(header.ClientSelfCheck.Diffs) },
                }
            },
            { "endReason", header.EndReason },
        };
    }

    /// <summary>开局判定状态快照（header.Judge），与 FlowAreaCore.ReadJudgeConfig 键名一致。</summary>
    public Godot.Collections.Dictionary GetJudgeStateDictionary()
    {
        if (_header == null)
        {
            _lastError = "replay has not been loaded";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        return BuildJudgeStateDictionary(_header.Judge);
    }

    public bool GenerateChart(byte[] midiBytes)
    {
        _lastError = string.Empty;
        ResetChartState();
        try
        {
            if (_header == null)
            {
                throw new InvalidOperationException("replay has not been loaded");
            }
            if (midiBytes == null)
            {
                throw new ArgumentNullException(nameof(midiBytes));
            }
            var header = _header;
            var chart = ReplaySimulator.GenerateChart(midiBytes, header);
            _chart = chart;
            if (string.IsNullOrEmpty(header.ChartFingerprint))
            {
                _fingerprintDiffs.Add("chartFingerprint is missing");
            }
            else if (!string.Equals(
                         header.ChartFingerprint,
                         chart.ChartFingerprint,
                         StringComparison.Ordinal))
            {
                _fingerprintDiffs.Add("chartFingerprint does not match the regenerated chart");
            }
            if (string.IsNullOrEmpty(header.ConfigFingerprint))
            {
                _fingerprintDiffs.Add("configFingerprint is missing");
            }
            else if (!string.Equals(
                         header.ConfigFingerprint,
                         chart.ConfigFingerprint,
                         StringComparison.Ordinal))
            {
                _fingerprintDiffs.Add("configFingerprint does not match the replay generation config");
            }
            _verifyDiffs.AddRange(_fingerprintDiffs);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = DescribeError(exception);
            ThreadSafeLog.PrintErr($"[ReplayViewerNative] 生成回放谱面失败: {_lastError}");
            ResetChartState();
            return false;
        }
    }

    public int GetLaneCount()
    {
        if (_chart != null)
        {
            _lastError = string.Empty;
            return _chart.LaneCount;
        }
        if (_header != null)
        {
            _lastError = string.Empty;
            return _header.Generation.LaneCount;
        }
        _lastError = "replay has not been loaded";
        return 0;
    }

    public int GetJudgmentCount()
    {
        if (_chart == null)
        {
            _lastError = "chart has not been generated";
            return 0;
        }
        _lastError = string.Empty;
        return _chart.JudgmentCount;
    }

    public string GetChartFingerprint()
    {
        if (_chart == null)
        {
            _lastError = "chart has not been generated";
            return string.Empty;
        }
        _lastError = string.Empty;
        return _chart.ChartFingerprint;
    }

    public string GetConfigFingerprint()
    {
        if (_chart == null)
        {
            _lastError = "chart has not been generated";
            return string.Empty;
        }
        _lastError = string.Empty;
        return _chart.ConfigFingerprint;
    }

    public Godot.Collections.Dictionary GetChartArrays()
    {
        if (_chart == null)
        {
            _lastError = "chart has not been generated";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        // C# 侧 float[] / int[] 进入 Godot Dictionary 时自动转为 PackedFloat32Array / PackedInt32Array
        return new Godot.Collections.Dictionary
        {
            { "starts", _chart.StartsMs },
            { "durations", _chart.DurationsMs },
            { "lanes", _chart.Lanes },
            { "pitches", _chart.Pitches },
            { "types", _chart.Types },
        };
    }

    public bool Simulate()
    {
        _lastError = string.Empty;
        ResetSimulationState();
        try
        {
            if (_header == null)
            {
                throw new InvalidOperationException("replay has not been loaded");
            }
            if (_chart == null)
            {
                throw new InvalidOperationException("chart has not been generated");
            }
            var header = _header;
            var chart = _chart;

            var judge = new JudgeCore();
            judge.Configure(header.Judge);
            judge.LoadSequences(
                chart.StartsMs,
                chart.DurationsMs,
                chart.Lanes,
                chart.Pitches,
                chart.Types);
            var score = new ScoreCore();

            var currentClockMs = 0.0;
            var prevTotalScore = score.TotalScore;
            var prevCombo = score.Combo;
            var prevAccuracy = score.GetAccuracy();
            var prevPp = score.GetPp();
            var prevPerfect = score.JudgeCounts[(int)Judgment.Perfect];
            var prevGreat = score.JudgeCounts[(int)Judgment.Great];
            var prevGood = score.JudgeCounts[(int)Judgment.Good];
            var prevBad = score.JudgeCounts[(int)Judgment.Bad];
            var prevMiss = score.JudgeCounts[(int)Judgment.Miss];
            var prevEarly = score.EarlyCount;
            var prevLate = score.LateCount;

            foreach (var replayEvent in _events)
            {
                var eventJudgmentStart = _judgments.Count;
                switch (replayEvent.Kind)
                {
                    case ReplayEventKind.Tick:
                        currentClockMs = replayEvent.TimeMs;
                        if (replayEvent.TimeMs > _endTimeMs)
                        {
                            _endTimeMs = replayEvent.TimeMs;
                        }
                        ProcessOutputs(
                            judge.Tick(replayEvent.TimeMs),
                            score,
                            currentClockMs,
                            chart);
                        break;
                    case ReplayEventKind.Key:
                        _keyEvents.Add(new KeyEventEntry
                        {
                            TimeMs = currentClockMs,
                            TokenId = replayEvent.TokenId,
                            Lane = replayEvent.Lane,
                            Down = replayEvent.Down,
                        });
                        ProcessOutputs(
                            judge.Key(replayEvent.TokenId, replayEvent.Lane, replayEvent.Down),
                            score,
                            currentClockMs,
                            chart);
                        break;
                    case ReplayEventKind.Touch:
                        _touchEvents.Add(new TouchEventEntry
                        {
                            TimeMs = currentClockMs,
                            TouchId = replayEvent.TouchId,
                            X = replayEvent.X,
                            Y = replayEvent.Y,
                            Phase = (int)replayEvent.TouchPhase,
                        });
                        ProcessOutputs(
                            judge.Touch(
                                replayEvent.TouchId,
                                replayEvent.X,
                                replayEvent.Y,
                                replayEvent.TouchPhase),
                            score,
                            currentClockMs,
                            chart);
                        break;
                    case ReplayEventKind.State:
                        judge.ApplyState(ReplayStateCodec.Deserialize(replayEvent.StateJson));
                        break;
                    case ReplayEventKind.End:
                        break;
                    default:
                        throw new InvalidDataException(
                            $"unsupported replay event kind: {replayEvent.Kind}");
                }

                var totalScore = score.TotalScore;
                var combo = score.Combo;
                var accuracy = score.GetAccuracy();
                var pp = score.GetPp();
                var perfect = score.JudgeCounts[(int)Judgment.Perfect];
                var great = score.JudgeCounts[(int)Judgment.Great];
                var good = score.JudgeCounts[(int)Judgment.Good];
                var bad = score.JudgeCounts[(int)Judgment.Bad];
                var miss = score.JudgeCounts[(int)Judgment.Miss];
                var early = score.EarlyCount;
                var late = score.LateCount;
                if (totalScore != prevTotalScore
                    || combo != prevCombo
                    || accuracy != prevAccuracy
                    || pp != prevPp
                    || perfect != prevPerfect
                    || great != prevGreat
                    || good != prevGood
                    || bad != prevBad
                    || miss != prevMiss
                    || early != prevEarly
                    || late != prevLate)
                {
                    _scoreUpdates.Add(new ScoreUpdateEntry
                    {
                        TimeMs = currentClockMs,
                        TotalScore = score.GetTotalScoreInt(),
                        Combo = combo,
                        Accuracy = accuracy,
                        Pp = pp,
                        Perfect = perfect,
                        Great = great,
                        Good = good,
                        Bad = bad,
                        Miss = miss,
                        Early = early,
                        Late = late,
                        JudgmentStart = eventJudgmentStart,
                        JudgmentEnd = _judgments.Count,
                    });
                    prevTotalScore = totalScore;
                    prevCombo = combo;
                    prevAccuracy = accuracy;
                    prevPp = pp;
                    prevPerfect = perfect;
                    prevGreat = great;
                    prevGood = good;
                    prevBad = bad;
                    prevMiss = miss;
                    prevEarly = early;
                    prevLate = late;
                }
            }

            FinalizeSimulation(score, header, chart);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = DescribeError(exception);
            ThreadSafeLog.PrintErr($"[ReplayViewerNative] 模拟回放失败: {_lastError}");
            ResetSimulationState();
            return false;
        }
    }

    /// <summary>
    /// 只计算成绩统计与结果声明：与 <see cref="Simulate"/> 使用同一套判定和计分，
    /// 但不构建判定时间线、分数快照、触摸与按键列表，也不逐事件比对 11 项计分状态。
    /// </summary>
    public bool SimulateForStats()
    {
        _lastError = string.Empty;
        ResetSimulationState();
        try
        {
            if (_header == null)
            {
                throw new InvalidOperationException("replay has not been loaded");
            }
            if (_chart == null)
            {
                throw new InvalidOperationException("chart has not been generated");
            }
            var header = _header;
            var chart = _chart;

            var judge = new JudgeCore();
            judge.Configure(header.Judge);
            judge.LoadSequences(
                chart.StartsMs,
                chart.DurationsMs,
                chart.Lanes,
                chart.Pitches,
                chart.Types);
            var score = new ScoreCore();

            var currentClockMs = 0.0;
            foreach (var replayEvent in _events)
            {
                bool hadJudgment;
                switch (replayEvent.Kind)
                {
                    case ReplayEventKind.Tick:
                        currentClockMs = replayEvent.TimeMs;
                        if (replayEvent.TimeMs > _endTimeMs)
                        {
                            _endTimeMs = replayEvent.TimeMs;
                        }
                        hadJudgment = ProcessOutputsForStats(judge.Tick(replayEvent.TimeMs), score);
                        break;
                    case ReplayEventKind.Key:
                        hadJudgment = ProcessOutputsForStats(
                            judge.Key(replayEvent.TokenId, replayEvent.Lane, replayEvent.Down),
                            score);
                        break;
                    case ReplayEventKind.Touch:
                        hadJudgment = ProcessOutputsForStats(
                            judge.Touch(
                                replayEvent.TouchId,
                                replayEvent.X,
                                replayEvent.Y,
                                replayEvent.TouchPhase),
                            score);
                        break;
                    case ReplayEventKind.State:
                        judge.ApplyState(ReplayStateCodec.Deserialize(replayEvent.StateJson));
                        hadJudgment = false;
                        break;
                    case ReplayEventKind.End:
                        hadJudgment = false;
                        break;
                    default:
                        throw new InvalidDataException(
                            $"unsupported replay event kind: {replayEvent.Kind}");
                }

                if (hadJudgment)
                {
                    _statAccuracyTimes.Add(currentClockMs);
                    _statAccuracyValues.Add(score.GetAccuracy());
                }
            }

            FinalizeSimulation(score, header, chart);
            return true;
        }
        catch (Exception exception)
        {
            _lastError = DescribeError(exception);
            ThreadSafeLog.PrintErr($"[ReplayViewerNative] 统计模拟失败: {_lastError}");
            ResetSimulationState();
            return false;
        }
    }

    /// <summary>汇总模拟结果并保存统计字段（完整模拟与仅统计模式共用）。</summary>
    private void FinalizeSimulation(ScoreCore score, ReplayHeader header, ReplayChart chart)
    {
        var rank = score.GetRank();
        _resultClaim = new ReplayClaim
        {
            TotalScore = score.GetTotalScoreInt(),
            MaxCombo = score.MaxCombo,
            Accuracy = score.GetAccuracy(),
            Pp = score.GetPp(),
            Rank = rank,
            Perfect = score.JudgeCounts[(int)Judgment.Perfect],
            Great = score.JudgeCounts[(int)Judgment.Great],
            Good = score.JudgeCounts[(int)Judgment.Good],
            Bad = score.JudgeCounts[(int)Judgment.Bad],
            Miss = score.JudgeCounts[(int)Judgment.Miss],
            Early = score.EarlyCount,
            Late = score.LateCount,
            TotalNotes = chart.JudgmentCount,
            Cleared = rank != "F" && rank != "W",
            PlayDurationMs = header.Claim.PlayDurationMs,
        };
        var claimDiffs = ReplaySimulator.CompareClaim(header.Claim, _resultClaim);
        _timingMeanMs = score.GetTimingMeanMs();
        _timingStddevMs = score.GetTimingStddevMs();
        _timingOffsetCount = score.TimingOffsetCount;
        _earlyCount = score.EarlyCount;
        _lateCount = score.LateCount;
        _timingHistogram = (int[])score.TimingHistogram.Clone();
        _perfectTimingCounts = (int[])score.PerfectTimingCounts.Clone();
        _hasReplayStats = true;
        _verifyDiffs.Clear();
        _verifyDiffs.AddRange(_fingerprintDiffs);
        _verifyDiffs.AddRange(claimDiffs);
        _hasSimulated = true;
    }

    public Godot.Collections.Array GetJudgments()
    {
        if (!_hasSimulated)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Array();
        }
        _lastError = string.Empty;
        var result = new Godot.Collections.Array();
        foreach (var entry in _judgments)
        {
            result.Add(new Godot.Collections.Dictionary
            {
                { "timeMs", entry.TimeMs },
                { "noteIndex", entry.NoteIndex },
                { "result", entry.Result },
                { "resultName", entry.ResultName },
                { "blockType", entry.BlockType },
                { "noteType", entry.NoteType },
                { "timingSeconds", entry.TimingSeconds },
                { "signedOffsetSeconds", entry.SignedOffsetSeconds },
                { "longInstanceId", entry.LongInstanceId },
                { "longDurationSeconds", entry.LongDurationSeconds },
                { "isTail", entry.IsTail },
                { "lane", entry.Lane },
                { "startMs", entry.StartMs },
                { "durationMs", entry.DurationMs },
                { "triggerVibration", entry.TriggerVibration },
                { "lightLane", entry.LightLane },
                { "playTailEffect", entry.PlayTailEffect },
            });
        }
        return result;
    }

    public Godot.Collections.Array GetScoreUpdates()
    {
        if (!_hasSimulated)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Array();
        }
        _lastError = string.Empty;
        var result = new Godot.Collections.Array();
        foreach (var entry in _scoreUpdates)
        {
            result.Add(new Godot.Collections.Dictionary
            {
                { "timeMs", entry.TimeMs },
                { "totalScore", entry.TotalScore },
                { "combo", entry.Combo },
                { "accuracy", entry.Accuracy },
                { "pp", entry.Pp },
                { "perfect", entry.Perfect },
                { "great", entry.Great },
                { "good", entry.Good },
                { "bad", entry.Bad },
                { "miss", entry.Miss },
                { "early", entry.Early },
                { "late", entry.Late },
                { "judgmentStart", entry.JudgmentStart },
                { "judgmentEnd", entry.JudgmentEnd },
            });
        }
        return result;
    }

    public Godot.Collections.Dictionary GetTouchEvents()
    {
        if (!_hasSimulated)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        var count = _touchEvents.Count;
        var timeMs = new float[count];
        var touchId = new int[count];
        var x = new float[count];
        var y = new float[count];
        var phase = new int[count];
        for (var i = 0; i < count; i++)
        {
            var entry = _touchEvents[i];
            timeMs[i] = (float)entry.TimeMs;
            touchId[i] = entry.TouchId;
            x[i] = entry.X;
            y[i] = entry.Y;
            phase[i] = entry.Phase;
        }
        return new Godot.Collections.Dictionary
        {
            { "timeMs", timeMs },
            { "touchId", touchId },
            { "x", x },
            { "y", y },
            { "phase", phase },
        };
    }

    public Godot.Collections.Dictionary GetKeyEvents()
    {
        if (!_hasSimulated)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        var count = _keyEvents.Count;
        var timeMs = new float[count];
        var tokenId = new int[count];
        var lane = new int[count];
        var down = new int[count];
        for (var i = 0; i < count; i++)
        {
            var entry = _keyEvents[i];
            timeMs[i] = (float)entry.TimeMs;
            tokenId[i] = entry.TokenId;
            lane[i] = entry.Lane;
            down[i] = entry.Down ? 1 : 0;
        }
        return new Godot.Collections.Dictionary
        {
            { "timeMs", timeMs },
            { "tokenId", tokenId },
            { "lane", lane },
            { "down", down },
        };
    }

    /// <summary>回放模拟得到的时间偏移统计与准度曲线点，供成绩详情页展示。</summary>
    public Godot.Collections.Dictionary GetReplayStats()
    {
        if (!_hasSimulated || !_hasReplayStats)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        return new Godot.Collections.Dictionary
        {
            { "timingMeanMs", _timingMeanMs },
            { "timingStddevMs", _timingStddevMs },
            { "timingOffsetCount", _timingOffsetCount },
            { "earlyCount", _earlyCount },
            { "lateCount", _lateCount },
            { "timingHistogram", _timingHistogram },
            { "perfectTimingCounts", _perfectTimingCounts },
            { "accuracyHistory", BuildAccuracyHistory() },
        };
    }

    private Godot.Collections.Array BuildAccuracyHistory()
    {
        const int maxPoints = 240;
        if (_statAccuracyTimes.Count > 0)
        {
            return BuildAccuracyHistoryFromStatSamples(maxPoints);
        }
        var changed = new List<ScoreUpdateEntry>();
        var lastAccuracy = double.NaN;
        foreach (var entry in _scoreUpdates)
        {
            if (!double.IsNaN(lastAccuracy) && Math.Abs(entry.Accuracy - lastAccuracy) < 1e-12)
            {
                continue;
            }
            changed.Add(entry);
            lastAccuracy = entry.Accuracy;
        }
        // 全连 Perfect 等情况准度恒定，去重后只剩起点；补末点让曲线显示为水平线
        if (changed.Count == 1 && _scoreUpdates.Count > 1)
        {
            var lastEntry = _scoreUpdates[_scoreUpdates.Count - 1];
            if (lastEntry.TimeMs > changed[0].TimeMs + 1e-6)
            {
                changed.Add(lastEntry);
            }
        }
        var result = new Godot.Collections.Array();
        if (changed.Count == 0)
        {
            return result;
        }
        if (changed.Count <= maxPoints)
        {
            foreach (var entry in changed)
            {
                result.Add(new Godot.Collections.Dictionary
                {
                    { "timeMs", entry.TimeMs },
                    { "accuracy", entry.Accuracy },
                });
            }
            return result;
        }
        for (var i = 0; i < maxPoints; i++)
        {
            var index = (int)Math.Round(i * (changed.Count - 1) / (double)(maxPoints - 1));
            var entry = changed[index];
            result.Add(new Godot.Collections.Dictionary
            {
                { "timeMs", entry.TimeMs },
                { "accuracy", entry.Accuracy },
            });
        }
        return result;
    }

    /// <summary>由统计模式的紧凑样本生成准度曲线，过滤与采样规则与完整快照路径一致。</summary>
    private Godot.Collections.Array BuildAccuracyHistoryFromStatSamples(int maxPoints)
    {
        var changedTimes = new List<double>();
        var changedAccuracies = new List<double>();
        var lastAccuracy = double.NaN;
        for (var i = 0; i < _statAccuracyTimes.Count; i++)
        {
            var accuracy = _statAccuracyValues[i];
            if (!double.IsNaN(lastAccuracy) && Math.Abs(accuracy - lastAccuracy) < 1e-12)
            {
                continue;
            }
            changedTimes.Add(_statAccuracyTimes[i]);
            changedAccuracies.Add(accuracy);
            lastAccuracy = accuracy;
        }
        // 全连 Perfect 等情况准度恒定，去重后只剩起点；补末点让曲线显示为水平线
        if (changedTimes.Count == 1 && _statAccuracyTimes.Count > 1)
        {
            var lastIndex = _statAccuracyTimes.Count - 1;
            if (_statAccuracyTimes[lastIndex] > changedTimes[0] + 1e-6)
            {
                changedTimes.Add(_statAccuracyTimes[lastIndex]);
                changedAccuracies.Add(_statAccuracyValues[lastIndex]);
            }
        }
        var result = new Godot.Collections.Array();
        if (changedTimes.Count == 0)
        {
            return result;
        }
        if (changedTimes.Count <= maxPoints)
        {
            for (var i = 0; i < changedTimes.Count; i++)
            {
                result.Add(new Godot.Collections.Dictionary
                {
                    { "timeMs", changedTimes[i] },
                    { "accuracy", changedAccuracies[i] },
                });
            }
            return result;
        }
        for (var i = 0; i < maxPoints; i++)
        {
            var index = (int)Math.Round(i * (changedTimes.Count - 1) / (double)(maxPoints - 1));
            result.Add(new Godot.Collections.Dictionary
            {
                { "timeMs", changedTimes[index] },
                { "accuracy", changedAccuracies[index] },
            });
        }
        return result;
    }

    public Godot.Collections.Array<string> GetVerifyDiffs()
    {
        if (_header == null)
        {
            _lastError = "replay has not been loaded";
            return new Godot.Collections.Array<string>();
        }
        if (_chart == null)
        {
            _lastError = "chart has not been generated";
            return new Godot.Collections.Array<string>();
        }
        if (!_hasSimulated)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Array<string>();
        }
        _lastError = string.Empty;
        return ToGodotArray(_verifyDiffs.ToArray());
    }

    public Godot.Collections.Dictionary GetResultClaim()
    {
        if (_resultClaim == null)
        {
            _lastError = "simulation has not run";
            return new Godot.Collections.Dictionary();
        }
        _lastError = string.Empty;
        return BuildClaimDictionary(_resultClaim);
    }

    private void ProcessOutputs(
        JudgeOutput[] outputs,
        ScoreCore score,
        double currentClockMs,
        ReplayChart chart)
    {
        foreach (var output in outputs)
        {
            switch (output.Kind)
            {
                case JudgeOutputKind.Judgment:
                    score.RecordJudgment(
                        (Judgment)output.Result,
                        (BlockType)output.BlockType,
                        output.TimingSeconds,
                        output.SignedOffsetSeconds,
                        output.LongInstanceId,
                        output.LongDurationSeconds);
                    AppendJudgment(output, currentClockMs, chart);
                    break;
                case JudgeOutputKind.LongHoldProgress:
                    score.RecordLongHoldProgress(output.LongInstanceId, output.Progress);
                    break;
                case JudgeOutputKind.LimitFailed:
                case JudgeOutputKind.ManualNoteOn:
                case JudgeOutputKind.ManualNoteOff:
                    break;
                default:
                    throw new InvalidOperationException(
                        $"unsupported judge output kind: {output.Kind}");
            }
        }
    }

    /// <summary>处理判定输出并返回本次事件是否产生了至少一次判定。</summary>
    private static bool ProcessOutputsForStats(JudgeOutput[] outputs, ScoreCore score)
    {
        var hadJudgment = false;
        foreach (var output in outputs)
        {
            switch (output.Kind)
            {
                case JudgeOutputKind.Judgment:
                    score.RecordJudgment(
                        (Judgment)output.Result,
                        (BlockType)output.BlockType,
                        output.TimingSeconds,
                        output.SignedOffsetSeconds,
                        output.LongInstanceId,
                        output.LongDurationSeconds);
                    hadJudgment = true;
                    break;
                case JudgeOutputKind.LongHoldProgress:
                    score.RecordLongHoldProgress(output.LongInstanceId, output.Progress);
                    break;
                case JudgeOutputKind.LimitFailed:
                case JudgeOutputKind.ManualNoteOn:
                case JudgeOutputKind.ManualNoteOff:
                    break;
                default:
                    throw new InvalidOperationException(
                        $"unsupported judge output kind: {output.Kind}");
            }
        }
        return hadJudgment;
    }

    private void AppendJudgment(JudgeOutput output, double currentClockMs, ReplayChart chart)
    {
        var noteIndex = output.NoteIndex;
        if (noteIndex < 0
            || noteIndex >= chart.StartsMs.Length
            || noteIndex >= chart.DurationsMs.Length
            || noteIndex >= chart.Lanes.Length)
        {
            throw new InvalidOperationException(
                $"judgment note index is out of range: {noteIndex}");
        }
        var startMs = chart.StartsMs[noteIndex];
        var durationMs = chart.DurationsMs[noteIndex];
        // JudgeCore 的判定时刻就是当前时钟（Tick 的 TimeMs 或上一次 Tick 的时钟）：
        // 零偏移的自然判定（长条按满尾判、滑键自动判定）名义时刻与实际判定不在同一帧，
        // 统一用时钟保证时间线与 ScoreUpdate 一致且单调。
        var timeMs = currentClockMs;
        _judgments.Add(new JudgmentTimelineEntry
        {
            TimeMs = timeMs,
            NoteIndex = noteIndex,
            Result = (int)output.Result,
            ResultName = JudgeResultName(output.Result),
            BlockType = output.BlockType,
            NoteType = output.NoteType,
            TimingSeconds = output.TimingSeconds,
            SignedOffsetSeconds = output.SignedOffsetSeconds,
            LongInstanceId = output.LongInstanceId,
            LongDurationSeconds = output.LongDurationSeconds,
            IsTail = output.IsTailJudgment,
            Lane = chart.Lanes[noteIndex],
            StartMs = startMs,
            DurationMs = durationMs,
            TriggerVibration = output.TriggerVibration,
            LightLane = output.LightLane,
            PlayTailEffect = output.PlayTailEffect,
        });
    }

    private static string JudgeResultName(JudgeResult result)
    {
        switch (result)
        {
            case JudgeResult.Perfect:
                return "Perfect";
            case JudgeResult.Great:
                return "Great";
            case JudgeResult.Good:
                return "Good";
            case JudgeResult.Bad:
                return "Bad";
            case JudgeResult.Miss:
                return "Miss";
            default:
                throw new ArgumentOutOfRangeException(nameof(result));
        }
    }

    private static Godot.Collections.Dictionary BuildGenerationDictionary(
        ReplayGenerationConfig config)
    {
        return new Godot.Collections.Dictionary
        {
            { "cooldown_seconds", config.CooldownSeconds },
            { "density_cap_per_sec", config.DensityCapPerSec },
            { "enabledIndices", config.EnabledIndices },
            { "generate_instant_connect", config.GenerateInstantConnect },
            { "generate_short_connect", config.GenerateShortConnect },
            { "hand_model_enabled", config.HandModelEnabled },
            { "instant_block_threshold", config.InstantBlockThreshold },
            { "key_width", config.KeyWidth },
            { "lane_count", config.LaneCount },
            { "long_length_scaling", config.LongLengthScaling },
            { "long_max_time", config.LongMaxTime },
            { "max_instant_connect_seconds", config.MaxInstantConnectSeconds },
            { "max_touch_count", config.MaxTouchCount },
            { "max_touch_move_velocity", config.MaxTouchMoveVelocity },
            { "min_block_spacing", config.MinBlockSpacing },
            { "min_tap_interval", config.MinTapInterval },
            { "near_note_slide_window_seconds", config.NearNoteSlideWindowSeconds },
            { "screen_width", config.ScreenWidth },
            { "short_block_threshold", config.ShortBlockThreshold },
        };
    }

    private static Godot.Collections.Dictionary BuildJudgeStateDictionary(ReplayJudgeConfig judge)
    {
        var windows = judge.Windows;
        return new Godot.Collections.Dictionary
        {
            {
                "windows",
                new Godot.Collections.Dictionary
                {
                    { "perfect", windows.PerfectMs },
                    { "great", windows.GreatMs },
                    { "good", windows.GoodMs },
                    { "bad", windows.BadMs },
                }
            },
            { "judgeMode", judge.JudgeMode },
            { "judgeWindowMs", judge.JudgeWindowMs },
            { "judgeInvalidTiming", judge.JudgeInvalidTiming },
            { "invalidWindowMs", judge.InvalidWindowMs },
            { "checkSlideWhenFingerUp", judge.CheckSlideWhenFingerUp },
            { "onlyPerfectSlides", judge.OnlyPerfectSlides },
            { "autoMode", judge.AutoMode },
            { "limitMode", judge.LimitMode },
            { "isFinishingGame", judge.IsFinishingGame },
            { "noteJudgeWidth", judge.NoteJudgeWidth },
            { "noteVisualWidth", judge.NoteVisualWidth },
            { "laneCount", judge.LaneCount },
            { "keyboardMode", judge.KeyboardMode },
            { "viewportWidth", judge.ViewportWidth },
            { "viewportHeight", judge.ViewportHeight },
            { "judgeLineY", judge.JudgeLineY },
            { "blockHalfHeight", judge.BlockHalfHeight },
            { "slideHalfHeight", judge.SlideHalfHeight },
            { "longHeadHalfHeight", judge.LongHeadHalfHeight },
            { "longTailHalfHeight", judge.LongTailHalfHeight },
            { "leadTimeMs", judge.LeadTimeMs },
            { "fallPreMs", judge.FallPreMs },
            { "fallSpeed", judge.FallSpeed },
            { "afterSpeedInv", judge.AfterSpeedInv },
            { "fallDistance", judge.FallDistance },
            { "longConnectCenter", judge.LongConnectCenter },
            { "laneCenters", judge.LaneCenters },
            { "beforeCurveLut", judge.BeforeCurveLut },
            { "afterCurveLut", judge.AfterCurveLut },
        };
    }

    private static Godot.Collections.Dictionary BuildClaimDictionary(ReplayClaim claim)
    {
        return new Godot.Collections.Dictionary
        {
            { "totalScore", claim.TotalScore },
            { "maxCombo", claim.MaxCombo },
            { "accuracy", claim.Accuracy },
            { "pp", claim.Pp },
            { "rank", claim.Rank },
            { "perfect", claim.Perfect },
            { "great", claim.Great },
            { "good", claim.Good },
            { "bad", claim.Bad },
            { "miss", claim.Miss },
            { "early", claim.Early },
            { "late", claim.Late },
            { "totalNotes", claim.TotalNotes },
            { "cleared", claim.Cleared },
            { "playDurationMs", claim.PlayDurationMs },
        };
    }

    private void ResetLoadedState()
    {
        _header = null;
        _events = new List<ReplayEvent>();
        ResetChartState();
    }

    private void ResetChartState()
    {
        _chart = null;
        _fingerprintDiffs.Clear();
        ResetSimulationState();
    }

    private void ResetSimulationState()
    {
        _hasSimulated = false;
        _resultClaim = null;
        _endTimeMs = 0.0;
        _judgments.Clear();
        _scoreUpdates.Clear();
        _statAccuracyTimes.Clear();
        _statAccuracyValues.Clear();
        _touchEvents.Clear();
        _keyEvents.Clear();
        _hasReplayStats = false;
        _timingMeanMs = 0.0;
        _timingStddevMs = 0.0;
        _timingOffsetCount = 0;
        _earlyCount = 0;
        _lateCount = 0;
        _timingHistogram = Array.Empty<int>();
        _perfectTimingCounts = Array.Empty<int>();
        _verifyDiffs.Clear();
        _verifyDiffs.AddRange(_fingerprintDiffs);
    }

    private static Godot.Collections.Array<string> ToGodotArray(string[] values)
        => new(values);

    private static string DescribeError(Exception exception)
        => exception.GetType().Name + ": " + exception.Message;
}
