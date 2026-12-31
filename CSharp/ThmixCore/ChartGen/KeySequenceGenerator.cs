using System.Collections.Generic;

namespace Thmix.Core.ChartGen;

/// <summary>
/// KeySequenceManager 的 C# 核心：完整键序列生成算法 + C# 端 SOA 输出存储。
/// 由 GDScript 薄封装（Game/KeySequenceManager.gd）在 worker 线程调用，纯计算不碰场景树。
/// 输出（game_sequences / 背景 / 手动 / 自动 分类）全部以紧凑平行数组保存于 C#，
/// 消除 GDScript 数万 GameSequence 对象 + 每序列一个 Array 的开销。
/// 块类型：0=Block 1=Slide 2=Long（与 GDScript BlockType 一致）。
/// </summary>
public sealed class KeySequenceGenerator
{
    // ===== 配置 =====
    private int _laneCount;
    private int _densityCapPerSec;
    private float _instantThr;
    private float _shortThr;
    private float _minTapInterval;
    private float _cooldownSec;
    private float _maxTouchVelocity;
    private int _maxTouchCount;
    private bool _genInstantConnect;
    private bool _genShortConnect;
    private float _maxInstantConnectSec;
    private int _minBlockSpacing;
    private bool _handModelEnabled;
    private float _keyWidth;
    private float _screenWidth;
    // 长条时长调整策略（仅对分类为 Long 的音符生效；分类按原始时长完成，调整不改变类型）：
    // _longMaxSec > 0 时超过该时长（秒）的长条强制压缩到该时长；_longScale != 1 时先按倍率缩放，
    // 缩放后仍超上限才钳到上限（顺序：先缩放、后上限）。
    private float _longMaxSec;
    private float _longScale = 1.0f;
    private float _nearNoteSlideWindowSeconds;

    private const float HOME_BIAS_COEFF = 0.4f;
    private const float CROSS_HAND_PENALTY_MULT = 2.0f;
    private const float CHORD_TOLERANCE_MS = 10.0f;
    // 最终间距复检的滑动时间窗（毫秒）。与 CHORD_TOLERANCE_MS 的「相对批首音」切批彻底解耦：
    // 覆盖 10ms 批容差之外的人性化/分解和弦散开（典型 15~40ms），也覆盖钳位改轨后的近同刻冲突。
    // 取值只表达「视觉上算同刻」的时间尺度，不参与任何像素/判定宽度的几何换算。
    private const float FINAL_SPACING_WINDOW_MS = 50.0f;
    private const float DEFAULT_BPM = 120.0f;
    private const int TYPE_LONG = 2;   // 块类型：0=Block 1=Slide 2=Long（与 GDScript BlockType 一致）

    // ===== 时间线 =====
    private int _timebase;
    private readonly List<double> _bpmTick = new();   // BPM 段起点 tick
    private readonly List<double> _bpmValue = new();  // 每段 BPM
    private readonly List<double> _bpmCum = new();    // 每段起点累计毫秒

    // ===== 跨窗口状态 =====
    private readonly List<Touch> _touches = new();
    private float[] _laneLongEnd = System.Array.Empty<float>();  // 长条占用（结束时刻+冷却，供同轨抑制）
    private int _batchCounter;

    // ===== 输入音符（enabled 子集，SOA）=====
    private int[] _inStartTick;
    private int[] _inDurTick;
    private int[] _inPitch;
    private int[] _inVelocity;
    private int[] _inTrack;
    private int[] _inChannel;

    // ===== 输出（game sequences，SOA）=====
    private readonly List<int> _seqKeyId = new();
    private readonly List<int> _seqPitch = new();
    private readonly List<float> _seqStart = new();
    private readonly List<float> _seqDur = new();
    private readonly List<int> _seqType = new();
    private readonly List<int> _seqLane = new();

    // ===== 输出（背景 / 分类）=====
    private readonly List<int> _bgNoteIdx = new();
    private readonly List<int> _manualIdx = new();
    private readonly List<int> _autoIdx = new();
    private int _nextKeyId;

    // ========== 配置 ==========
    public void Configure(int laneCount, int densityCap, float instantThr, float shortThr,
        float minTapInterval, float cooldownSec, float maxTouchVelocity, int maxTouchCount,
        bool genInstantConnect, bool genShortConnect, float maxInstantConnectSec,
        int minBlockSpacing, bool handModelEnabled, float keyWidth, float screenWidth)
    {
        _laneCount = System.Math.Max(1, laneCount);
        _densityCapPerSec = densityCap;
        _instantThr = instantThr;
        _shortThr = shortThr;
        _minTapInterval = minTapInterval;
        _cooldownSec = cooldownSec;
        _maxTouchVelocity = maxTouchVelocity;
        // 每批和弦最多 laneCount 块，长条占用也按轨道计，超过两倍轨道的触点数没有实际收益
        int naturalTouchCap = System.Math.Max(2, _laneCount * 2);
        // 0 或负数表示不限制触点数，取自然上限即可满足所有同刻块分配
        _maxTouchCount = maxTouchCount <= 0 ? naturalTouchCap : System.Math.Min(maxTouchCount, naturalTouchCap);
        _genInstantConnect = genInstantConnect;
        _genShortConnect = genShortConnect;
        _maxInstantConnectSec = maxInstantConnectSec;
        _minBlockSpacing = ValidateMinSpacing(minBlockSpacing);
        _handModelEnabled = handModelEnabled;
        _keyWidth = keyWidth;
        _screenWidth = screenWidth;
        _nearNoteSlideWindowSeconds = 0.0f;
    }

    private int ValidateMinSpacing(int v) => v < 0 || v >= _laneCount ? 1 : v;

    /// <summary>
    /// 设置长条时长调整策略（生成设置项"长条时间上限 / 长条长度缩放"）。
    /// longMaxSec &lt;= 0 = 不限制；longScale &lt;= 0 视为不缩放（防御，正常配置经 UI 校验为 [10, 100]%）。
    /// 每次生成前由 KeySequenceManager._configure_core 应用（worker 线程，纯字段写入无竞争）。
    /// </summary>
    public void SetLongDurationPolicy(float longMaxSec, float longScale)
    {
        _longMaxSec = longMaxSec > 0.0f ? longMaxSec : 0.0f;
        _longScale = longScale > 0.0f ? longScale : 1.0f;
    }

    /// <summary>
    /// 邻轨近音转滑块窗口（秒）。0 或非有限值关闭；每次 Configure 后默认关闭，
    /// 由调用方显式应用本局生成快照中的值。
    /// </summary>
    public void SetNearNoteSlideWindow(float seconds)
        => _nearNoteSlideWindowSeconds = float.IsFinite(seconds) && seconds > 0.0f ? seconds : 0.0f;

    /// <summary>
    /// 长条时长调整：先按倍率缩放，缩放后仍超上限再钳到上限。
    /// 仅对已按原始时长分类为 Long 的音符调用（缩放/上限不把长条变成点块，也不把点块变成长条）。
    /// </summary>
    private float ApplyLongDurationAdjust(float durMs)
    {
        if (_longScale != 1.0f)
            durMs *= _longScale;
        if (_longMaxSec > 0.0f && durMs > _longMaxSec * 1000.0f)
            durMs = _longMaxSec * 1000.0f;
        return durMs;
    }

    // ========== 时间参数 ==========
    public void SetMidiTimeParameters(int timebase, int[] bpmTicks, float[] bpmValues)
    {
        _timebase = timebase > 0 ? timebase : 480;
        _bpmTick.Clear(); _bpmValue.Clear(); _bpmCum.Clear();
        int n = bpmValues.Length;
        double cum = 0.0;
        for (int i = 0; i < n; i++)
        {
            double tk = bpmTicks[i];
            double bpm = bpmValues[i];
            _bpmTick.Add(tk); _bpmValue.Add(bpm); _bpmCum.Add(cum);
            if (i + 1 < n)
            {
                double nt = bpmTicks[i + 1];
                double mspt = (60000.0 / bpm) / _timebase;
                cum += (nt - tk) * mspt;
            }
        }
    }

    private float TickToMs(double tick)
    {
        int n = _bpmTick.Count;
        if (n == 0)
            return (float)((tick / _timebase) * (60000.0 / DEFAULT_BPM));
        // 首段前
        if (tick <= _bpmTick[0])
        {
            var mspt = (60000.0 / _bpmValue[0]) / _timebase;
            return (float)(_bpmCum[0] + (tick - _bpmTick[0]) * mspt);
        }
        // 末段后
        double lastT = _bpmTick[n - 1];
        if (tick >= lastT)
        {
            var mspt = (60000.0 / _bpmValue[n - 1]) / _timebase;
            return (float)(_bpmCum[n - 1] + (tick - lastT) * mspt);
        }
        // 二分找所在段
        int lo = 0, hi = n - 1;
        while (lo < hi)
        {
            int mid = (lo + hi + 1) >> 1;
            if (_bpmTick[mid] <= tick) lo = mid; else hi = mid - 1;
        }
        var mspt2 = (60000.0 / _bpmValue[lo]) / _timebase;
        return (float)(_bpmCum[lo] + (tick - _bpmTick[lo]) * mspt2);
    }

    private float TickDurToMs(double startTick, double durTick)
    {
        if (durTick <= 0.0) return 0.0f;
        float s = TickToMs(startTick), e = TickToMs(startTick + durTick);
        return System.Math.Max(0.0f, e - s);
    }

    private float CalcLaneX(int lane)
    {
        if (_laneCount <= 1) return _screenWidth * 0.5f;
        float ls = _keyWidth * 0.5f;
        float sp = (_screenWidth - _keyWidth) / (_laneCount - 1);
        return ls + lane * sp;
    }

    private int CalcLaneFromX(float x)
    {
        if (_laneCount <= 1) return 0;
        float ls = _keyWidth * 0.5f;
        float sp = (_screenWidth - _keyWidth) / (_laneCount - 1);
        if (sp <= 0.0f) return 0;
        int lane = (int)System.Math.Round((x - ls) / sp);
        return System.Math.Clamp(lane, 0, _laneCount - 1);
    }

    // ========== 一次性全量生成（worker 线程调用）==========
    public void RunGenerate(int[] startTick, int[] durTick,
        int[] pitch, int[] velocity,
        int[] track, int[] channel)
    {
        SetInput(startTick, durTick, pitch, velocity, track, channel);
        GenerateAll();
    }

    /// <summary>从全量 SOA + 启用索引一次性生成（worker 线程调用）。</summary>
    public void RunGenerateGather(int[] soaStartTick,
        int[] soaDurTick, int[] soaPitch,
        int[] soaVelocity, int[] soaTrack,
        int[] soaChannel, int[] enabledIdx)
    {
        SetInputGather(soaStartTick, soaDurTick, soaPitch, soaVelocity,
            soaTrack, soaChannel, enabledIdx);
        GenerateAll();
    }

    // ========== 流式生成（worker 线程逐窗口调用）==========
    public void SetInput(int[] startTick, int[] durTick,
        int[] pitch, int[] velocity,
        int[] track, int[] channel)
    {
        _inStartTick = startTick; _inDurTick = durTick; _inPitch = pitch;
        _inVelocity = velocity; _inTrack = track; _inChannel = channel;
    }

    /// <summary>从全量 SOA 并行数组 + 启用索引装配输入（启用子集按 SOA 顺序=start_tick 升序）。</summary>
    public void SetInputGather(int[] soaStartTick,
        int[] soaDurTick, int[] soaPitch,
        int[] soaVelocity, int[] soaTrack,
        int[] soaChannel, int[] enabledIdx)
    {
        int n = enabledIdx.Length;
        var st = new int[n];
        var du = new int[n];
        var pt = new int[n];
        var ve = new int[n];
        var tr = new int[n];
        var ch = new int[n];
        for (int i = 0; i < n; i++)
        {
            int si = enabledIdx[i];
            st[i] = soaStartTick[si]; du[i] = soaDurTick[si]; pt[i] = soaPitch[si];
            ve[i] = soaVelocity[si]; tr[i] = soaTrack[si]; ch[i] = soaChannel[si];
        }
        _inStartTick = st; _inDurTick = du; _inPitch = pt;
        _inVelocity = ve; _inTrack = tr; _inChannel = ch;
    }

    /// <summary>一次性全量生成：清输出 → 建块/时长分类/密度削减/触点判定/钳位/最终间距复检/输出 → 背景收尾。</summary>
    private void GenerateAll()
    {
        ResetGenerate();
        var allBlocks = new List<BlockInfo>();
        BuildChords(0, _inStartTick.Length, allBlocks); // 丢弃音符直接写 _bgNoteIdx
        // 先分配触点 + 降级（得最终 Type），密度削减读已降级 Type 计成本（Slide=0.33，不再误删准 Slide）
        AssignTouchAndDegrade(allBlocks);
        ReduceDensity(allBlocks);
        // 削减后再对幸存音符推导手指移动并钳位，避免在会删掉的音符上浪费几何计算
        RepositionSurvivors(allBlocks);
        // 钳位会用 CalcLaneFromX 覆写 Lane，且 10ms 批容差漏掉分解和弦：
        // 在「最终 Lane」上补一次与 batch 无关的全局间距复检。
        // 必须早于 ConvertToSequences（每块恰 1 个原音符，manual_at(seq_index) 依赖一一对应）。
        ApplyFinalSpacing(allBlocks);
        ApplyNearNoteSlideWindow(allBlocks);
        ConvertToSequences(allBlocks);
        FinalizeBackgroundAndClassify();
    }

    private void ResetGenerate()
    {
        _laneLongEnd = new float[_laneCount];
        for (int k = 0; k < _laneCount; k++) _laneLongEnd[k] = -1.0f;
        _batchCounter = 0;
        _touches.Clear();
        InitTouches();
        // 清输出
        _seqKeyId.Clear(); _seqPitch.Clear(); _seqStart.Clear(); _seqDur.Clear();
        _seqType.Clear(); _seqLane.Clear(); _bgNoteIdx.Clear(); _manualIdx.Clear(); _autoIdx.Clear();
        _nextKeyId = 0;
    }

    private void InitTouches()
    {
        var caps = _maxTouchCount;
        // 单轨时没有左右手划分，走无手模型分支，避免左/右手轨道列表为空后越界
        if (!_handModelEnabled || caps <= 0 || _laneCount <= 1)
        {
            for (int i = 0; i < caps; i++) { var t = NewTouch(i); t.Hand = -1; _touches.Add(t); }
            return;
        }
        int homePerHand = (int)System.Math.Ceiling(caps / 2.0);
        int halfLane = _laneCount / 2;
        var leftLanes = DistributeHomeLanes(0, halfLane - 1, homePerHand);
        var rightLanes = DistributeHomeLanes(halfLane, _laneCount - 1, homePerHand);
        var leftXs = new List<float>(); foreach (int l in leftLanes) leftXs.Add(CalcLaneX(l));
        var rightXs = new List<float>(); foreach (int l in rightLanes) rightXs.Add(CalcLaneX(l));
        var leftHomes = leftXs.ToArray();
        var rightHomes = rightXs.ToArray();

        if (caps == 1)
        {
            var t = NewTouch(0); t.Hand = -1; t.HomeX = CalcLaneX(_laneCount / 2);
            var all = new List<float>(); all.AddRange(leftXs); all.AddRange(rightXs);
            t.HandHomes = all.ToArray(); t.LastPressX = t.HomeX; _touches.Add(t);
            return;
        }
        int leftCount = (int)System.Math.Ceiling(caps / 2.0);
        int rightCount = caps - leftCount;
        for (int i = 0; i < leftCount; i++)
        {
            var t = NewTouch(_touches.Count); t.Hand = 0; t.HandHomes = leftHomes;
            t.HomeX = leftXs[System.Math.Min(i, leftXs.Count - 1)]; t.LastPressX = t.HomeX; _touches.Add(t);
        }
        for (int i = 0; i < rightCount; i++)
        {
            var t = NewTouch(_touches.Count); t.Hand = 1; t.HandHomes = rightHomes;
            t.HomeX = rightXs[System.Math.Min(i, rightXs.Count - 1)]; t.LastPressX = t.HomeX; _touches.Add(t);
        }
    }

    private static List<int> DistributeHomeLanes(int start, int end, int count)
    {
        var lanes = new List<int>();
        if (count <= 0 || end < start) return lanes;
        if (count == 1) { lanes.Add((start + end) / 2); return lanes; }
        int span = end - start;
        for (int i = 0; i < count; i++)
        {
            int lane = start + (int)System.Math.Round(i * (double)span / (count - 1));
            lanes.Add(System.Math.Clamp(lane, start, end));
        }
        return lanes;
    }

    private static Touch NewTouch(int idx)
    {
        var t = new Touch();
        t.Index = idx; t.IsFree = true; t.LastPressTimeMs = float.NegativeInfinity; t.Hand = -1;
        return t;
    }

    // ========== 滑动触点位置 ==========
    private float TouchCurrentX(int touchIdx, float atMs)
    {
        var t = _touches[touchIdx];
        if (float.IsNegativeInfinity(t.LastPressTimeMs)) return t.HomeX;
        if (!t.IsFree) return t.LastPressX;
        if (!_handModelEnabled || t.HandHomes.Length == 0) return t.LastPressX;
        float nearest = NearestHomeX(t, t.LastPressX);
        float elapsed = (atMs - t.LastPressTimeMs) / 1000.0f;
        if (elapsed <= 0.0f) return t.LastPressX;
        float maxOff = _maxTouchVelocity * elapsed;
        float dist = System.Math.Abs(nearest - t.LastPressX);
        if (dist <= maxOff) return nearest;
        return nearest > t.LastPressX ? t.LastPressX + maxOff : t.LastPressX - maxOff;
    }

    private static float NearestHomeX(Touch t, float fromX)
    {
        float nearest = t.HandHomes[0];
        float minD = System.Math.Abs(nearest - fromX);
        foreach (float hx in t.HandHomes)
        {
            float d = System.Math.Abs(hx - fromX);
            if (d < minD) { minD = d; nearest = hx; }
        }
        return nearest;
    }

    private int BlockHand(float x) => x < _screenWidth * 0.5f ? 0 : 1;

    // 指定手（0 左 / 1 右）的全部手指是否都在该时刻握长条（该侧手已被长条占满）
    private bool HandFullyHoldingLong(int hand, float atMs)
    {
        bool any = false;
        foreach (var f in _touches)
        {
            if (f.Hand != hand) continue;
            any = true;
            if (!f.HoldingLongAt(atMs)) return false;
        }
        return any;
    }

    // 指定手当前握持的长条总数是否已达该手全部手指数（无空闲手指可再握新长条）
    private bool HandHoldingCapacityFull(int hand)
    {
        int count = 0;
        foreach (var f in _touches)
        {
            if (f.Hand != hand) continue;
            count++;
            if (f.HoldingLongCount <= 0) return false;   // 有手指空闲（当前未握任何长条）
        }
        return count > 0;
    }

    // 音符是否明显远离中心 reachable 区（另一只手跨不过来到这个位置）
    private bool FarFromCenter(float x, int nh)
    {
        float center = _screenWidth * 0.5f;
        float reach = _keyWidth * 0.5f;
        return nh == 0 ? x < center - reach : x > center + reach;
    }

    // ========== Step A 建块（仅建块 + 同刻过载保护，不含 Long 状态写入）==========
    private void BuildChords(int from, int to, List<BlockInfo> allBlocks)
    {
        int n = to;
        int i = from;
        while (i < n)
        {
            float chordStart = TickToMs(_inStartTick[i]);

            // 同刻合并 + 同 lane 去重（保高音）
            var laneMap = new Dictionary<int, int>(); // lane -> note idx
            int j = i;
            while (j < n)
            {
                if (TickToMs(_inStartTick[j]) - chordStart > CHORD_TOLERANCE_MS) break;
                int lane = _inPitch[j] % _laneCount;
                if (laneMap.TryGetValue(lane, out int existing))
                {
                    if (_inPitch[j] > _inPitch[existing]) { _bgNoteIdx.Add(existing); laneMap[lane] = j; }
                    else _bgNoteIdx.Add(j);
                }
                else laneMap[lane] = j;
                j++;
            }
            i = j;
            if (laneMap.Count == 0) continue;

            var chordBlocks = new List<BlockInfo>();
            foreach (var kv in laneMap)
            {
                int lane = kv.Key, note = kv.Value;
                float startMs = TickToMs(_inStartTick[note]);
                float durMs = TickDurToMs(_inStartTick[note], _inDurTick[note]);
                // 基线类型按原始时长分类（长条长度缩放/时间上限不改变类型，只调整已判定为 Long 的音符实际时长）
                int baseType = durMs / 1000.0f <= _instantThr ? 1 : (durMs / 1000.0f <= _shortThr ? 0 : 2);
                if (baseType == 2) durMs = ApplyLongDurationAdjust(durMs);
                var b = GetBlock();
                b.Batch = _batchCounter; b.Lane = lane; b.StartMs = startMs; b.EndMs = startMs + durMs;
                b.DurMs = durMs; b.MainPitch = _inPitch[note]; b.X = CalcLaneX(lane);
                b.Type = baseType;
                b.Notes.Clear(); b.Notes.Add(note);
                chordBlocks.Add(b);
            }
            chordBlocks = EnforceMinSpacing(chordBlocks);
            if (_maxTouchCount > 0 && chordBlocks.Count > _maxTouchCount)
                RemoveOverload(chordBlocks);
            if (chordBlocks.Count == 0) continue;
            foreach (var bb in chordBlocks) allBlocks.Add(bb);
            _batchCounter++;
        }
    }

    // 同刻过载保护：手指不够时按类型删除，普通 Block 优先删，珍贵 Slide/Long 后删；同类低音优先
    private void RemoveOverload(List<BlockInfo> chordBlocks)
    {
        int needRemove = chordBlocks.Count - _maxTouchCount;
        for (int pass = 0; pass < 3 && needRemove > 0; pass++)
        {
            var cand = new List<BlockInfo>();
            foreach (var bb in chordBlocks)
            {
                bool isOrdinary = bb.DurMs / 1000.0f > _instantThr && bb.DurMs / 1000.0f <= _shortThr;
                bool isSlide = bb.DurMs / 1000.0f <= _instantThr;
                if (pass == 0 && isOrdinary) cand.Add(bb);      // 普通 Block
                else if (pass == 1 && isSlide) cand.Add(bb);    // Slide
                else if (pass == 2) cand.Add(bb);               // 剩余 Long
            }
            cand.Sort((a, b) => a.MainPitch.CompareTo(b.MainPitch));
            foreach (var eb in cand)
            {
                if (needRemove <= 0) break;
                if (eb.Notes.Count > 0) _bgNoteIdx.Add(eb.Notes[0]);
                chordBlocks.Remove(eb); needRemove--;
            }
        }
    }

    private BlockInfo GetBlock()
    {
        // 池化：多数窗口块在窗口结束会被 Clear，这里只在新 window 内新建
        var b = new BlockInfo();
        return b;
    }

    private List<BlockInfo> EnforceMinSpacing(List<BlockInfo> blocks)
    {
        if (blocks.Count <= 1 || _minBlockSpacing <= 0) return blocks;
        var sorted = new List<BlockInfo>(blocks);
        sorted.Sort((a, b) => b.MainPitch.CompareTo(a.MainPitch));
        var kept = new List<BlockInfo>();
        foreach (var block in sorted)
        {
            bool conflict = false;
            foreach (var kb in kept)
                if (System.Math.Abs(block.Lane - kb.Lane) <= _minBlockSpacing) { conflict = true; break; }
            if (conflict) { if (block.Notes.Count > 0) _bgNoteIdx.Add(block.Notes[0]); }
            else kept.Add(block);
        }
        return kept;
    }

    // ========== Step C 触点匹配与降级 ==========
    // Phase A：分配触点 + 降级（最终 Type）+ 推进时序/握持状态；不移动位置（钳位推迟到 Phase B）
    private void AssignTouchAndDegrade(List<BlockInfo> blocks)
    {
        if (blocks.Count == 0) return;
        // 无触点的防御分支：正常配置下 Configure 会把触点数归一化为至少 2
        if (_touches.Count == 0) return;
        var byBatch = new Dictionary<int, List<BlockInfo>>();
        foreach (var b in blocks)
        {
            if (!byBatch.TryGetValue(b.Batch, out var list)) { list = new List<BlockInfo>(); byBatch[b.Batch] = list; }
            list.Add(b);
        }
        var batchIds = new List<int>(byBatch.Keys); batchIds.Sort();
        foreach (int bid in batchIds)
        {
            var batch = byBatch[bid];
            MatchBlocksToTouches(batch);
            foreach (var b in batch) DegradeBlockType(b);
        }
    }

    // Phase A 逐个降级：只判类型 + 推进时序/握持状态，不移动位置
    private void DegradeBlockType(BlockInfo b)
    {
        if (b.TouchIndex < 0 || b.TouchIndex >= _touches.Count) return;
        var t = _touches[b.TouchIndex];

        // 长条已到的块释放其握持状态（长条结束前其触点不再空闲）
        if (t.HoldingLongEnd >= 0 && b.StartMs >= t.HoldingLongEnd)
        {
            t.HoldingLongEnd = float.NegativeInfinity;
            t.HoldingLongCount = 0;   // 该触点握持的长条已全部结束，握持数清零
        }

        // 最终降级判定（按 StartMs 升序处理，天然有序；用原始 lane，不受钳位漂移影响）
        // 规则 A：同轨 Long 压制；规则 B：连点过密压制；规则 C：触点正在握长条（手指占用，无法再按）→ Slide
        if (_laneLongEnd[b.Lane] > b.StartMs) b.Type = 1;
        else if (t.HoldingLongAt(b.StartMs)) b.Type = 1;
        else if (t.LastPressTimeMs >= 0)
        {
            float gap = (b.StartMs - t.LastPressTimeMs) / 1000.0f;
            if (gap < _minTapInterval) b.Type = 1;
        }
        // 规则 D：所属那只手的全部手指都被长条占满（如左手两指都按住长条、左边又来 block），
        // 且音符远离中心、另一只手指跨不过来 → 该侧无法点到的 Block → Slide（仅普通 Block）
        if (b.Type == 0)
        {
            int nh = BlockHand(b.X);
            if (HandFullyHoldingLong(nh, b.StartMs) && FarFromCenter(b.X, nh)) b.Type = 1;
        }

        // 规则 E：音符是长条时，若所属那只手的握持长条数已达该手全部手指数（无指可握新长条），
        // 则新长条退化为 Block——两边手指都被长条占满时，中间无法再握更多长条
        if (b.Type == 2 && HandHoldingCapacityFull(BlockHand(b.X)))
            b.Type = 0;

        // 独占写入 Long 状态：仅最终 Type == 2 才写（被降级绝不写）
        if (b.Type == 2)
        {
            // 同轨长条压制：结束时间额外延长一个连点最小时间，让长条后紧接的同轨 block 也被当作被按住而降级
            _laneLongEnd[b.Lane] = b.EndMs + (_cooldownSec + _minTapInterval) * 1000.0f;
            t.HoldingLongEnd = b.EndMs;   // 该触点握持长条直到 EndMs
            t.HoldingLongCount++;         // 该触点握持的长条数 +1
        }

        // 更新手指状态（位置用原始 X，仅供后续触点匹配启发式，Phase B 会重推）
        if (!t.IsFree)
        {
            float occupyEnd = t.LastPressTimeMs + _cooldownSec * 1000.0f;
            if (b.StartMs > occupyEnd) t.IsFree = true;
        }
        t.IsFree = false;
        t.LastPressTimeMs = b.StartMs;
        t.LastPressX = b.X;
    }

    // ========== Step C-B 密度削减后：仅对幸存音符推导手指移动并钳位 ==========
    private void RepositionSurvivors(List<BlockInfo> blocks)
    {
        if (blocks.Count == 0) return;
        // 重置每个触点手指链到初始态，幸存音符按时间序构成链条，无需贯穿被删音符
        foreach (var t in _touches)
        {
            t.LastPressTimeMs = float.NegativeInfinity;
            t.LastPressX = t.HomeX;
            t.IsFree = true;
            t.HoldingLongEnd = float.NegativeInfinity;   // 清握持状态，避免 Phase B 后残留
            t.HoldingLongCount = 0;
        }
        var byTouch = new Dictionary<int, List<BlockInfo>>();
        foreach (var b in blocks)
        {
            if (b.TouchIndex < 0 || b.TouchIndex >= _touches.Count) continue;
            if (!byTouch.TryGetValue(b.TouchIndex, out var list)) { list = new List<BlockInfo>(); byTouch[b.TouchIndex] = list; }
            list.Add(b);
        }
        foreach (var kv in byTouch)
        {
            var list = kv.Value;
            var t = _touches[kv.Key];
            foreach (var b in list)
            {
                float tx = TouchCurrentX(t.Index, b.StartMs);
                float dt = (b.StartMs - t.LastPressTimeMs) / 1000.0f;
                float maxOff = _maxTouchVelocity * dt;
                float dist = System.Math.Abs(b.X - tx);
                if (dist > maxOff)
                {
                    b.X = b.X > tx ? tx + maxOff : tx - maxOff;
                    b.Lane = CalcLaneFromX(b.X);
                    b.X = CalcLaneX(b.Lane);
                    // 移动后 lane 已变，仅 Block 被钳进正在长条的轨道时降级 Slide（Long 保持原类型）
                    if (b.Type == 0 && _laneLongEnd[b.Lane] > b.StartMs) b.Type = 1;
                }
                t.LastPressTimeMs = b.StartMs;
                t.LastPressX = b.X;
            }
        }
        // 轨道重排后再按轨道复检连点间隔：音符被移/钳到新轨道后，
        // 需与"新轨道上其前一个音符"的时间差 >= 连点最小时间，否则降级 Slide。
        // 规则 B 只查同一手指的上一按，音符换轨后参照已失真，这里用轨道修正。
        var laneLast = new float[_laneCount];
        for (int k = 0; k < _laneCount; k++) laneLast[k] = float.NegativeInfinity;
        foreach (var b in blocks)   // blocks 至此已按 StartMs 有序（BuildChords 建成即有序，中间步骤不打乱）
        {
            // Long 换轨后若与同轨前一音符连点过密也降级 Slide，避免 BLock/Long 同轨紧接被跳过
            if (b.Type != 1 && b.StartMs - laneLast[b.Lane] < _minTapInterval * 1000.0f)
                b.Type = 1;
            laneLast[b.Lane] = b.StartMs;
        }
    }

    private void MatchBlocksToTouches(List<BlockInfo> group)
    {
        int nb = group.Count;
        var sorted = new List<BlockInfo>(group);
        sorted.Sort((a, b) => a.X.CompareTo(b.X));
        // nb <= nt 由 BuildChords 过载保护保证；触点为空的防御分支已在分配入口提前返回
        var best = new int[nb];
        for (int i = 0; i < nb; i++) best[i] = -1;
        bool found = AssignTouches(sorted, best, true);
        if (!found)
        {
            for (int i = 0; i < nb; i++) best[i] = -1;
            AssignTouches(sorted, best, false);
        }
        for (int i = 0; i < nb; i++) sorted[i].TouchIndex = best[i];
    }

    private float PairCost(BlockInfo blk, Touch t)
    {
        float cost = 0.0f;
        float tx = TouchCurrentX(t.Index, blk.StartMs);
        float dist = System.Math.Abs(tx - blk.X);
        cost += dist;
        if (t.LastPressTimeMs >= 0)
        {
            float dt = (blk.StartMs - t.LastPressTimeMs) / 1000.0f;
            if (dt > 0)
            {
                float maxFeas = _maxTouchVelocity * dt;
                if (dist > maxFeas) cost += (dist - maxFeas) * 10.0f;
            }
        }
        if (_handModelEnabled && t.Hand >= 0 && _maxTouchCount >= 2)
        {
            if (BlockHand(blk.X) != t.Hand) cost += _screenWidth * CROSS_HAND_PENALTY_MULT;
            cost += System.Math.Abs(t.HomeX - blk.X) * HOME_BIAS_COEFF;
        }
        return cost;
    }

    private bool PairHardOk(BlockInfo blk, Touch t)
    {
        // 触点正在握长条：该手指已被长条占用，不可再分配给其他块（被握到长条结束，非仅冷却）
        if (t.HoldingLongAt(blk.StartMs)) return false;
        if (t.LastPressTimeMs >= 0)
        {
            float occupyEnd = t.LastPressTimeMs + _cooldownSec * 1000.0f;
            if (blk.StartMs < occupyEnd) return false;
            float dt = (blk.StartMs - t.LastPressTimeMs) / 1000.0f;
            if (dt > 0)
            {
                float tx = TouchCurrentX(t.Index, blk.StartMs);
                float req = System.Math.Abs(blk.X - tx) / dt;
                if (req > _maxTouchVelocity) return false;
            }
        }
        return true;
    }

    /// <summary>最小权二分匹配（匈牙利算法）：为每块的每个候选触点求全局最低代价分配。
    /// 逐组合穷举是 C(触点数, 同刻块数) 级复杂度，大触点数下无法完成；
    /// 代价与硬约束都只取决于 (块, 触点) 对，可直接求指派问题，复杂度 O(k^2 * nt)。</summary>
    private bool AssignTouches(List<BlockInfo> sorted, int[] outMatch, bool hard)
    {
        int n = sorted.Count, m = _touches.Count;
        if (n == 0) return true;
        if (m < n) return false;
        const double INFEASIBLE_COST = 1e12;
        var cost = new double[n, m];
        for (int i = 0; i < n; i++)
        {
            for (int j = 0; j < m; j++)
            {
                bool feasible = !hard || PairHardOk(sorted[i], _touches[j]);
                cost[i, j] = feasible ? PairCost(sorted[i], _touches[j]) : INFEASIBLE_COST;
            }
        }
        // 1 索引：u/v 为行/列势，p[j] 为列 j 当前匹配的行，way 记录增广路径
        var u = new double[n + 1];
        var v = new double[m + 1];
        var p = new int[m + 1];
        var way = new int[m + 1];
        for (int i = 1; i <= n; i++)
        {
            p[0] = i;
            int j0 = 0;
            var minv = new double[m + 1];
            var used = new bool[m + 1];
            for (int j = 0; j <= m; j++) minv[j] = double.PositiveInfinity;
            while (true)
            {
                used[j0] = true;
                int i0 = p[j0], j1 = -1;
                double delta = double.PositiveInfinity;
                for (int j = 1; j <= m; j++)
                {
                    if (used[j]) continue;
                    double cur = cost[i0 - 1, j - 1] - u[i0] - v[j];
                    if (cur < minv[j]) { minv[j] = cur; way[j] = j0; }
                    if (minv[j] < delta) { delta = minv[j]; j1 = j; }
                }
                if (j1 < 0) return false;
                for (int j = 0; j <= m; j++)
                {
                    if (used[j]) { u[p[j]] += delta; v[j] -= delta; }
                    else minv[j] -= delta;
                }
                j0 = j1;
                if (p[j0] == 0) break;
            }
            while (j0 != 0)
            {
                int j1 = way[j0];
                p[j0] = p[j1];
                j0 = j1;
            }
        }
        for (int j = 1; j <= m; j++)
        {
            if (p[j] == 0) continue;
            int row = p[j] - 1;
            // 硬约束轮次若只能靠不可行配对凑满指派，则视为本轮无可行方案，交由软约束重试
            if (cost[row, j - 1] >= INFEASIBLE_COST * 0.5) return false;
            outMatch[row] = j - 1;
        }
        return true;
    }

    // ========== Step 5.5 密度削减 ==========
    private void ReduceDensity(List<BlockInfo> allBlocks)
    {
        if (_densityCapPerSec <= 0 || allBlocks.Count == 0) return;
        float budget = _densityCapPerSec;
        var groupsByBatch = new Dictionary<int, (List<BlockInfo> blocks, float time, double cost, double prio, bool slideOnly)>();
        foreach (var b in allBlocks)
        {
            if (!groupsByBatch.TryGetValue(b.Batch, out var g)) g = (new List<BlockInfo>(), b.StartMs, 0, 0, false);
            g.blocks.Add(b);
            groupsByBatch[b.Batch] = g;
        }
        var secondGroups = new Dictionary<int, List<int>>(); // sec -> batch ids
        foreach (var kv in groupsByBatch)
        {
            var g = kv.Value;
            var m = ComputeMetrics(g.blocks);
            g.cost = m.cost; g.prio = m.prio; g.slideOnly = m.slideOnly;
            groupsByBatch[kv.Key] = g;
            int sec = (int)System.Math.Floor(g.time / 1000.0);
            if (!secondGroups.TryGetValue(sec, out var list)) { list = new List<int>(); secondGroups[sec] = list; }
            list.Add(kv.Key);
        }
        var keptBatches = new HashSet<int>();
        foreach (var kv in secondGroups)
        {
            int sec = kv.Key;
            var batchIds = kv.Value;
            float slotW = 1000.0f / budget;
            int nSlots = _densityCapPerSec;
            var skeleton = new Dictionary<int, int>(); // slot -> batch
            for (int idx = 0; idx < batchIds.Count; idx++)
            {
                int bid = batchIds[idx];
                var g = groupsByBatch[bid];
                float tInSec = g.time - sec * 1000.0f;
                int slot = (int)System.Math.Min(System.Math.Floor(tInSec / slotW), nSlots - 1);
                if (!skeleton.TryGetValue(slot, out int cur) || g.prio > groupsByBatch[cur].prio)
                    skeleton[slot] = bid;
            }
            var keptIdx = new HashSet<int>();
            double totalCost = 0;
            foreach (int bid in skeleton.Values) { keptIdx.Add(bid); totalCost += groupsByBatch[bid].cost; }
            if (totalCost > budget)
            {
                var slideEject = new List<int>(); var nonSlideEject = new List<int>();
                foreach (int bid in keptIdx)
                { if (groupsByBatch[bid].slideOnly) slideEject.Add(bid); else nonSlideEject.Add(bid); }
                slideEject.Sort((a, b) => groupsByBatch[a].prio.CompareTo(groupsByBatch[b].prio));
                foreach (int bid in slideEject)
                {
                    if (totalCost <= budget) break;
                    if (!keptIdx.Contains(bid)) continue;
                    keptIdx.Remove(bid); totalCost -= groupsByBatch[bid].cost;
                }
                if (totalCost > budget)
                {
                    nonSlideEject.Sort((a, b) => groupsByBatch[a].prio.CompareTo(groupsByBatch[b].prio));
                    foreach (int bid in nonSlideEject)
                    {
                        if (totalCost <= budget) break;
                        if (!keptIdx.Contains(bid)) continue;
                        keptIdx.Remove(bid); totalCost -= groupsByBatch[bid].cost;
                    }
                }
            }
            if (totalCost < budget)
            {
                double remainder = budget - totalCost;
                var candidates = new List<int>();
                foreach (int bid in batchIds)
                    if (!keptIdx.Contains(bid) && groupsByBatch[bid].cost <= remainder) candidates.Add(bid);
                candidates.Sort((a, b) => groupsByBatch[b].prio.CompareTo(groupsByBatch[a].prio));
                foreach (int bid in candidates)
                    if (groupsByBatch[bid].cost <= remainder) { keptIdx.Add(bid); remainder -= groupsByBatch[bid].cost; }
            }
            foreach (int bid in keptIdx)
                foreach (var b in groupsByBatch[bid].blocks) keptBatches.Add(b.Batch);
        }
        int w = 0;
        for (int i = 0; i < allBlocks.Count; i++)
        {
            var b = allBlocks[i];
            if (keptBatches.Contains(b.Batch)) allBlocks[w++] = b;
            else foreach (int note in b.Notes) _bgNoteIdx.Add(note);
        }
        allBlocks.RemoveRange(w, allBlocks.Count - w);
    }

    private (double cost, double prio, bool slideOnly) ComputeMetrics(List<BlockInfo> blocks)
    {
        int count = blocks.Count;
        if (count == 0) return (0, 0, false);
        double cost = 0; int velSum = 0, maxPitch = 0, nonSlide = 0;
        foreach (var b in blocks)
        {
            bool isSlide = b.Type == 1;
            cost += isSlide ? 0.33 : 1.0;
            if (!isSlide) nonSlide++;
            if (b.Notes.Count > 0) velSum += _inVelocity[b.Notes[0]];
            if (b.MainPitch > maxPitch) maxPitch = b.MainPitch;
        }
        double avgVel = velSum / (double)count;
        double prio = 1.5 * avgVel / 127.0 + 1.5 * maxPitch / 127.0;
        prio -= 0.3 * System.Math.Max(0, nonSlide - 1);
        return (cost, prio, nonSlide == 0);
    }

    // ========== Step 6.5 最终间距复检（钳位之后 / 转序列之前）==========
    /// <summary>
    /// 在「最终 Lane」上做一次与 batch 无关的滑动时间窗间距复检，保证：
    /// 任意两个保留块只要 |ΔStartMs| &lt;= FINAL_SPACING_WINDOW_MS，就有 |ΔLane| &gt; _minBlockSpacing。
    ///
    /// 为什么不能只靠 BuildChords 里的 EnforceMinSpacing：
    ///  (a) 它只在「相对批首音 <= CHORD_TOLERANCE_MS(10ms)」的同一批内生效，15ms 级的
    ///      分解和弦/人性化演奏被切成多个单块批，每批 Count<=1 直接 return，约束完全落空；
    ///  (b) RepositionSurvivors 会用 CalcLaneFromX 覆写 Lane，批内检查的结论在钳位后失效。
    /// batch 仍只负责和弦合并 / 过载保护 / 密度削减，不再承担间距职责。
    ///
    /// 判据沿用配置语义：|ΔLane| &lt;= _minBlockSpacing 视为冲突（配置 1 = 至少空一轨）。
    /// 不做 note_visual_width / note_judge_width 的几何换算，也不改钳位与轨道分配。
    /// _minBlockSpacing &lt;= 0 时整段跳过（配置上的「关闭间距保护」保持原样，不改校验器）。
    ///
    /// 冲突消解：按 StartMs 升序扫描，先到的保留块占位，后到的冲突块整块转背景。
    /// 这样不会撤销已保留块（无震荡），且比「高优先级抢位」保留更多可玩音符；
    /// 落败块的原音符写回 _bgNoteIdx，由合成器照常自动播放，不会丢声。
    /// 无需重跑钳位：删掉手指链中间一环后 v·(Δt1+Δt2) &gt;= dist1+dist2 &gt;= 直达距离，
    /// 可达性只会更宽松，不会引入新违规。
    /// </summary>
    private void ApplyFinalSpacing(List<BlockInfo> blocks)
    {
        if (blocks.Count <= 1 || _minBlockSpacing <= 0) return;

        // 稳定排序仅用于确定扫描顺序；输出仍按 blocks 原顺序压缩（下游依赖 StartMs 有序）。
        var order = new List<int>(blocks.Count);
        for (int i = 0; i < blocks.Count; i++) order.Add(i);
        order.Sort((a, b) =>
        {
            int c = blocks[a].StartMs.CompareTo(blocks[b].StartMs);
            return c != 0 ? c : a.CompareTo(b);
        });

        var keep = new bool[blocks.Count];
        // recent = 已保留块（按扫描序即 StartMs 升序）；head 是窗口内最早元素的逻辑下标，
        // 用单调前移代替 RemoveAt(0)，避免稠密段反复搬移。
        var recent = new List<int>();
        int head = 0;
        foreach (int bi in order)
        {
            var b = blocks[bi];
            while (head < recent.Count
                   && b.StartMs - blocks[recent[head]].StartMs > FINAL_SPACING_WINDOW_MS)
                head++;
            bool conflict = false;
            for (int k = head; k < recent.Count; k++)
            {
                if (System.Math.Abs(b.Lane - blocks[recent[k]].Lane) <= _minBlockSpacing)
                {
                    conflict = true;
                    break;
                }
            }
            if (conflict) continue;
            keep[bi] = true;
            recent.Add(bi);
        }

        // 就地保序压缩；落败块的音符写回背景（与 ReduceDensity 淘汰的块互不重叠，不会重复添加）。
        int w = 0;
        for (int i = 0; i < blocks.Count; i++)
        {
            var b = blocks[i];
            if (keep[i]) blocks[w++] = b;
            else foreach (int note in b.Notes) _bgNoteIdx.Add(note);
        }
        blocks.RemoveRange(w, blocks.Count - w);
    }

    /// <summary>
    /// 对最终保留的音符做一次类型投影：若某个音符的自身或邻轨中存在更早开始的音符，
    /// 且两者开始时刻之差不超过配置窗口，则只把较晚音符转为 Slide。
    /// 同刻和弦不触发；长条只比较开始时刻；不改变数量、轨道、时刻或时长。
    /// 窗口为 0 时在分配/扫描任何临时数据前直接返回，保持旧生成路径完全不变。
    /// </summary>
    private void ApplyNearNoteSlideWindow(List<BlockInfo> blocks)
    {
        if (_nearNoteSlideWindowSeconds <= 0.0f || blocks.Count <= 1) return;

        var order = new List<int>(blocks.Count);
        for (int i = 0; i < blocks.Count; i++) order.Add(i);
        order.Sort((a, b) =>
        {
            int c = blocks[a].StartMs.CompareTo(blocks[b].StartMs);
            return c != 0 ? c : a.CompareTo(b);
        });

        double windowMs = _nearNoteSlideWindowSeconds * 1000.0;
        var laneLatestMs = new float[_laneCount];
        for (int lane = 0; lane < _laneCount; lane++) laneLatestMs[lane] = float.NegativeInfinity;

        int groupStart = 0;
        while (groupStart < order.Count)
        {
            float startMs = blocks[order[groupStart]].StartMs;
            int groupEnd = groupStart + 1;
            while (groupEnd < order.Count && blocks[order[groupEnd]].StartMs == startMs) groupEnd++;

            // 同刻组先统一判定，再写入各轨道的最近时刻，因此同刻音符永远不互为“上方音符”。
            for (int k = groupStart; k < groupEnd; k++)
            {
                var b = blocks[order[k]];
                if (b.Type == 1) continue;
                int fromLane = System.Math.Max(0, b.Lane - _minBlockSpacing);
                int toLane = System.Math.Min(_laneCount - 1, b.Lane + _minBlockSpacing);
                for (int lane = fromLane; lane <= toLane; lane++)
                {
                    float previousMs = laneLatestMs[lane];
                    if (float.IsNegativeInfinity(previousMs)) continue;
                    if ((double)startMs - previousMs <= windowMs)
                    {
                        b.Type = 1;
                        break;
                    }
                }
            }

            for (int k = groupStart; k < groupEnd; k++)
            {
                var b = blocks[order[k]];
                laneLatestMs[b.Lane] = startMs;
            }
            groupStart = groupEnd;
        }
    }

    // ========== Step 7 转 GameSequence（SOA 输出）+ 填充手动索引 ==========
    // 手动 = 全部 game 原音符；每 seq 恰 1 个音符（BuildChords 按 lane 去重），故 manual_at(seq_index) 即该 seq 原音符
    private void ConvertToSequences(List<BlockInfo> blocks)
    {
        foreach (var b in blocks)
        {
            if (b.Notes.Count == 0) continue;
            int main = b.Notes[0];
            int key = _nextKeyId++;
            _seqKeyId.Add(key);
            _seqPitch.Add(_inPitch[main]);
            _seqStart.Add(b.StartMs);
            _seqDur.Add(b.DurMs);
            _seqType.Add(b.Type);
            _seqLane.Add(b.Lane);
            foreach (int note in b.Notes) _manualIdx.Add(note);
        }
    }

    // ========== Step 8 背景排序 + 分类 ==========
    private void FinalizeBackgroundAndClassify()
    {
        // 背景单音符块（BuildChords/EnforceMinSpacing/RemoveOverload/ReduceDensity/
        // ApplyFinalSpacing 已直写 _bgNoteIdx，各阶段淘汰的块互不重叠），按 (时间, 音高) 排序
        var idx = new List<int>(_bgNoteIdx.Count);
        for (int i = 0; i < _bgNoteIdx.Count; i++) idx.Add(i);
        idx.Sort((a, b) =>
        {
            float ta = TickToMs(_inStartTick[_bgNoteIdx[a]]), tb = TickToMs(_inStartTick[_bgNoteIdx[b]]);
            if (ta == tb) return _inPitch[_bgNoteIdx[a]].CompareTo(_inPitch[_bgNoteIdx[b]]);
            return ta.CompareTo(tb);
        });
        var sorted = new List<int>(_bgNoteIdx.Count);
        foreach (int i in idx) sorted.Add(_bgNoteIdx[i]);
        _bgNoteIdx.Clear();
        _bgNoteIdx.AddRange(sorted);

        // 自动 = 背景（手动已在 ConvertToSequences 填充）
        _autoIdx.Clear();
        _autoIdx.AddRange(_bgNoteIdx);
    }

    // ========== 输出访问器 ==========
    public int GameSeqCount => _seqKeyId.Count;

    /// <summary>
    /// 判定总数（结算总音符数）：长条计 2（头/尾各一次判定），点块/滑块计 1。
    /// 与 FlowArea.get_note_judgment_count / ScoreCalculator.total_notes 同口径，
    /// 供 MidiView 音符量统计使用。
    /// </summary>
    public int JudgmentCount
    {
        get
        {
            int total = 0;
            for (int i = 0; i < _seqType.Count; i++)
                total += _seqType[i] == TYPE_LONG ? 2 : 1;
            return total;
        }
    }

    public int SeqKeyId(int i) => _seqKeyId[i];
    public int SeqPitch(int i) => _seqPitch[i];
    public float SeqStartMs(int i) => _seqStart[i];
    public float SeqDurMs(int i) => _seqDur[i];
    public int SeqType(int i) => _seqType[i];
    public int SeqLane(int i) => _seqLane[i];

    /// <summary>
    /// 批量快照（SOA 整条数组）
    /// 返回顺序与 seq 索引严格一致，调用方按同一 index 对齐。
    /// </summary>
    public float[] SnapshotStartMs() => _seqStart.ToArray();
    public float[] SnapshotDurMs() => _seqDur.ToArray();
    public int[] SnapshotLane() => _seqLane.ToArray();
    public int[] SnapshotPitch() => _seqPitch.ToArray();
    public int[] SnapshotType() => _seqType.ToArray();

    public int BgNoteCount => _bgNoteIdx.Count;
    public int BgNoteAt(int j) => _bgNoteIdx[j];
    public int ManualCount => _manualIdx.Count;
    public int ManualAt(int i) => _manualIdx[i];
    public int AutoCount => _autoIdx.Count;
    public int AutoAt(int i) => _autoIdx[i];

    // ========== 输入音符访问器（manual/auto 索引指向 enabled 输入数组）==========
    public int InputCount => _inStartTick.Length;
    public int InputStartTickAt(int i) => _inStartTick[i];
    public int InputPitchAt(int i) => _inPitch[i];
    public int InputVelocityAt(int i) => _inVelocity[i];
    public int InputTrackAt(int i) => _inTrack[i];
    public int InputChannelAt(int i) => _inChannel[i];

    /// <summary>清空输出（PlayView 退出时释放，避免单槽缓存常驻）</summary>
    public void ClearOutput()
    {
        _seqKeyId.Clear(); _seqPitch.Clear(); _seqStart.Clear(); _seqDur.Clear();
        _seqType.Clear(); _seqLane.Clear(); _bgNoteIdx.Clear(); _manualIdx.Clear(); _autoIdx.Clear();
    }

    private class Touch
    {
        public int Index;
        public bool IsFree = true;
        public float LastPressX;
        public float LastPressTimeMs = float.NegativeInfinity;
        public int Hand = -1;
        public float HomeX;
        public float[] HandHomes = System.Array.Empty<float>();

        // 该触点当前正在握持的长条绝对结束时刻（-inf 表示未握长条），用于"手指占用"判定
        public float HoldingLongEnd = float.NegativeInfinity;
        public bool HoldingLongAt(float t) => HoldingLongEnd >= t;
        // 该触点当前正握的长条数（跨批累计，规则 E 用：长条无指可握时退化为 Block）
        public int HoldingLongCount;
    }

    private class BlockInfo
    {
        public readonly List<int> Notes = new();
        public int Batch;
        public int Lane;
        public float X;
        public float StartMs;
        public float EndMs;
        public float DurMs;
        public int Type;        // 0 Block 1 Slide 2 Long（基线由 BuildChords 按时长赋，最终由降级判定覆盖）
        public int TouchIndex = -1;
        public int MainPitch;
    }
}
