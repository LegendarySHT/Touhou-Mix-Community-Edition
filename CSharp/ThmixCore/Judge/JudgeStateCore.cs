using System;
using System.Collections.Generic;

namespace Thmix.Core.Judge;

/// <summary>
/// 音符运行态与位置计算核心：持有整份谱面的静态序列（时间/时长/类型/轨道）
/// 和每个音符的运行态（坐标/标志/长条状态/颜色），每帧一次跨语言调用完成生成、位置计算
/// 与过线/漏击等状态事件产出。GDScript 侧只做输入判定、特效/信号与绘制。
/// </summary>
public sealed class JudgeStateCore
{
    // 运行态标志位（与 GDScript FlowArea.F_* 一致）
    public const int F_REMOVED = 1;
    public const int F_JUDGED = 2;
    public const int F_CAN_JUDGE = 4;
    public const int F_HELD = 8;
    public const int F_PASSED = 16;
    public const int F_TAIL_JUDGED = 32;

    // 帧事件类型（与 GDScript 侧约定一致）
    private const int EV_PASS = 1;
    private const int EV_MISS_BLOCK = 2;
    private const int EV_AUTO_LONG = 3;
    private const int EV_LONG_TAIL_MISS = 4;

    // 绘制快照字段布局
    public const int SNAP_HEADER = 5;
    public const int REC_STRIDE = 18;
    public const int EDGE_STRIDE = 12;
    public const int REC_IDX = 0;
    public const int REC_TYPE = 1;
    public const int REC_COLOR = 2;       // r,g,b,a（+2..+5）
    public const int REC_X = 6;
    public const int REC_CX = 7;
    public const int REC_CY = 8;
    public const int REC_HALF = 9;
    public const int REC_HEAD_CY = 10;
    public const int REC_HEAD_HALF = 11;
    public const int REC_TAIL_CY = 12;
    public const int REC_TAIL_HALF = 13;
    public const int REC_BODY_TOP = 14;
    public const int REC_BODY_H = 15;
    public const int REC_BODY_REF_LEN = 16;
    public const int REC_START = 17;

    private const float ConnectTimeToleranceMs = 12.0f;

    // ===== 静态序列 =====
    private int _count;
    private byte[] _type = Array.Empty<byte>();
    private float[] _start = Array.Empty<float>();
    private float[] _dur = Array.Empty<float>();
    private int[] _lane = Array.Empty<int>();
    private int[] _connectNext = Array.Empty<int>();
    private bool _connectLinesEnabled;

    // ===== 缓动查表 =====
    private float[] _lutBefore = Array.Empty<float>();
    private float[] _lutAfter = Array.Empty<float>();

    // ===== 运行态 =====
    private byte[] _flags = Array.Empty<byte>();
    private float[] _x = Array.Empty<float>();
    private float[] _cx = Array.Empty<float>();
    private float[] _cy = Array.Empty<float>();
    private float[] _half = Array.Empty<float>();
    private float[] _col = Array.Empty<float>();        // RGBA 步长 4
    private float[] _xBase = Array.Empty<float>();
    private float[] _headCy = Array.Empty<float>();
    private float[] _tailCy = Array.Empty<float>();
    private float[] _headHalf = Array.Empty<float>();
    private float[] _tailHalf = Array.Empty<float>();
    private float[] _bodyTop = Array.Empty<float>();
    private float[] _bodyH = Array.Empty<float>();
    private float[] _bodyRefLen = Array.Empty<float>();
    private float[] _holdPressX = Array.Empty<float>();
    private int[] _longId = Array.Empty<int>();
    private int[] _claimed = Array.Empty<int>();
    private int[] _heldBy = Array.Empty<int>();

    private int _noteIdx;
    private int _activeCount;
    private int _nextLongId;
    private bool _needsSweep;
    private readonly List<int>[] _activeByType =
    {
        new List<int>(), new List<int>(), new List<int>(),
    };
    private List<int>[] _laneNotes = { new List<int>() };
    // 帧事件缓冲：复用数组，避免每帧 ToArray 分配；有效长度由 _eventCount 给出
    private int[] _eventBuf = Array.Empty<int>();
    private int _eventCount;
    private float[] _snapshotBuf = Array.Empty<float>();
    // 快照单趟收集缓冲：分别记录各类型可见记录的起始下标与连接边起点，避免多次遍历 _activeByType
    private int[] _snapEdgeIdx = Array.Empty<int>();

    // ===== 生成配置（由 GDScript 在布局/皮肤/颜色变化时下发） =====
    private const int MAX_LANE_COUNT = 24;
    private int _cfgLaneCount = 1;
    private float[] _cfgLaneCenters = Array.Empty<float>();
    private float _cfgNoteVisualWidth = 100f;
    private float[] _cfgTypeColors = new float[12];
    private float[] _cfgLaneColors = Array.Empty<float>();
    private byte[] _cfgLaneHasColor = Array.Empty<byte>();
    private float _cfgBlockHalf = 50f;
    private float _cfgSlideHalf = 50f;
    private float _cfgLongHeadHalf = 50f;
    private float _cfgLongTailHalf = 50f;

    /// <summary>从 KeySequenceCore 构建整份谱面的静态序列（含并排连接边）并重置运行态。</summary>
    public void BuildSequences(float[] starts, float[] durs, int[] lanes, int[] pitches,
        int[] types, int laneCount, bool connectLines)
    {
        int count = starts != null ? starts.Length : 0;
        _count = count;
        _laneCountSanitize(laneCount);
        _start = starts ?? Array.Empty<float>();
        _dur = durs ?? Array.Empty<float>();
        _type = new byte[count];
        _lane = new int[count];
        int lc = _cfgLaneCount;
        for (int i = 0; i < count; i++)
        {
            int t = types != null && i < types.Length ? types[i] : 2;
            _type[i] = (byte)(t == 0 ? 0 : (t == 1 ? 1 : 2));
            int lane = lanes != null && i < lanes.Length ? lanes[i] : -1;
            int pitch = pitches != null && i < pitches.Length ? pitches[i] : 0;
            if (lane < 0)
            {
                lane = ((pitch % lc) + lc) % lc;
            }
            else
            {
                lane %= lc;
            }
            _lane[i] = lane;
        }

        _flags = new byte[count];
        _x = new float[count];
        _cx = new float[count];
        _cy = new float[count];
        _half = new float[count];
        _col = new float[count * 4];
        _xBase = new float[count];
        _headCy = new float[count];
        _tailCy = new float[count];
        _headHalf = new float[count];
        _tailHalf = new float[count];
        _bodyTop = new float[count];
        _bodyH = new float[count];
        _bodyRefLen = new float[count];
        _holdPressX = new float[count];
        _longId = new int[count];
        _claimed = new int[count];
        _heldBy = new int[count];
        for (int i = 0; i < count; i++)
        {
            _holdPressX[i] = float.NaN;
            _longId[i] = -1;
            _claimed[i] = -1;
            _heldBy[i] = -1;
        }

        _noteIdx = 0;
        _activeCount = 0;
        _nextLongId = 0;
        _needsSweep = false;
        foreach (var list in _activeByType)
        {
            list.Clear();
        }
        RebuildLaneNotes();
        _connectLinesEnabled = connectLines;
        BuildConnectEdges();
    }

    private void _laneCountSanitize(int laneCount)
    {
        _cfgLaneCount = Math.Clamp(laneCount, 1, MAX_LANE_COUNT);
    }

    private void RebuildLaneNotes()
    {
        int lc = Math.Max(1, _cfgLaneCount);
        _laneNotes = new List<int>[lc];
        for (int i = 0; i < lc; i++)
        {
            _laneNotes[i] = new List<int>();
        }
        for (int type = 0; type < 3; type++)
        {
            foreach (int idx in _activeByType[type])
            {
                int lane = _lane[idx];
                if (lane >= 0 && lane < lc)
                {
                    _laneNotes[lane].Add(idx);
                }
            }
        }
    }

    private void BuildConnectEdges()
    {
        _connectNext = Array.Empty<int>();
        if (!_connectLinesEnabled || _count < 2)
        {
            return;
        }
        _connectNext = new int[_count];
        Array.Fill(_connectNext, -1);
        int[] indices = new int[_count];
        for (int i = 0; i < _count; i++)
        {
            indices[i] = i;
        }
        Array.Sort(indices, (a, b) =>
        {
            float sa = _start[a];
            float sb = _start[b];
            if (MathF.Abs(sa - sb) <= 0.0001f)
            {
                return _lane[a].CompareTo(_lane[b]);
            }
            return sa.CompareTo(sb);
        });
        List<int> group = new List<int>();
        float groupTime = 0f;
        foreach (int idx in indices)
        {
            float start = _start[idx];
            if (group.Count > 0 && start - groupTime > ConnectTimeToleranceMs)
            {
                LinkGroup(group);
                group.Clear();
            }
            if (group.Count == 0)
            {
                groupTime = start;
            }
            group.Add(idx);
        }
        LinkGroup(group);
    }

    private void LinkGroup(List<int> group)
    {
        for (int j = 0; j + 1 < group.Count; j++)
        {
            _connectNext[group[j]] = group[j + 1];
        }
    }

    /// <summary>同步并排连接线开关；开启时重建边表。</summary>
    public void SetConnectLinesEnabled(bool enabled)
    {
        _connectLinesEnabled = enabled;
        BuildConnectEdges();
    }

    /// <summary>同步判定线前/后缓动曲线查表（配置变化重建 LUT 时调用）。</summary>
    public void SetCurveLuts(float[] before, float[] after)
    {
        _lutBefore = before ?? Array.Empty<float>();
        _lutAfter = after ?? Array.Empty<float>();
    }

    /// <summary>下发生成音符所需的布局、尺寸与颜色配置。</summary>
    public void ConfigureSpawn(int laneCount, float[] laneCenters, float noteVisualWidth,
        float[] typeColorsRgba, float[] laneColorsRgba, byte[] laneHasColor,
        float blockHalf, float slideHalf, float longHeadHalf, float longTailHalf)
    {
        ConfigureGeometry(laneCount, laneCenters, noteVisualWidth,
            blockHalf, slideHalf, longHeadHalf, longTailHalf);
        _cfgTypeColors = new float[12];
        if (typeColorsRgba != null)
        {
            Array.Copy(typeColorsRgba, _cfgTypeColors, Math.Min(12, typeColorsRgba.Length));
        }
        _cfgLaneColors = laneColorsRgba ?? Array.Empty<float>();
        _cfgLaneHasColor = laneHasColor ?? Array.Empty<byte>();
    }

    /// <summary>仅更新生成布局与尺寸，保留已下发的颜色配置。</summary>
    public void ConfigureGeometry(int laneCount, float[] laneCenters, float noteVisualWidth,
        float blockHalf, float slideHalf, float longHeadHalf, float longTailHalf)
    {
        int lc = Math.Max(1, laneCount);
        bool laneCountChanged = lc != _cfgLaneCount;
        _cfgLaneCount = lc;
        _cfgLaneCenters = laneCenters ?? Array.Empty<float>();
        _cfgNoteVisualWidth = noteVisualWidth > 0f ? noteVisualWidth : 1f;
        _cfgBlockHalf = blockHalf;
        _cfgSlideHalf = slideHalf;
        _cfgLongHeadHalf = longHeadHalf;
        _cfgLongTailHalf = longTailHalf;
        if (laneCountChanged)
        {
            RebuildLaneNotes();
        }
    }

    public int GetSequenceCount() => _count;

    public int GetJudgmentCount()
    {
        int total = 0;
        for (int i = 0; i < _count; i++)
        {
            total += _type[i] == 2 ? 2 : 1;
        }
        return total;
    }

    public int GetActiveCount() => _activeCount;

    /// <summary>清空静态序列与运行态（保留缓动 LUT 与生成配置）。</summary>
    public void ClearSequences()
    {
        _count = 0;
        _start = Array.Empty<float>();
        _dur = Array.Empty<float>();
        _type = Array.Empty<byte>();
        _lane = Array.Empty<int>();
        _connectNext = Array.Empty<int>();
        _flags = Array.Empty<byte>();
        _x = Array.Empty<float>();
        _cx = Array.Empty<float>();
        _cy = Array.Empty<float>();
        _half = Array.Empty<float>();
        _col = Array.Empty<float>();
        _xBase = Array.Empty<float>();
        _headCy = Array.Empty<float>();
        _tailCy = Array.Empty<float>();
        _headHalf = Array.Empty<float>();
        _tailHalf = Array.Empty<float>();
        _bodyTop = Array.Empty<float>();
        _bodyH = Array.Empty<float>();
        _bodyRefLen = Array.Empty<float>();
        _holdPressX = Array.Empty<float>();
        _longId = Array.Empty<int>();
        _claimed = Array.Empty<int>();
        _heldBy = Array.Empty<int>();
        _noteIdx = 0;
        _activeCount = 0;
        _nextLongId = 0;
        _needsSweep = false;
        foreach (var list in _activeByType)
        {
            list.Clear();
        }
        RebuildLaneNotes();
    }

    // ===== 生成 =====

    private void SpawnNote(int idx)
    {
        int tp = _type[idx];
        int lane = _lane[idx];
        float centerX = lane >= 0 && lane < _cfgLaneCenters.Length ? _cfgLaneCenters[lane] : 0f;
        float noteW = _cfgNoteVisualWidth;
        float startX = centerX - noteW * 0.5f;
        _x[idx] = startX;
        _cx[idx] = centerX;
        WriteColorFromConfig(idx, tp, lane);

        if (tp == 2)
        {
            _xBase[idx] = startX;
            _headHalf[idx] = _cfgLongHeadHalf;
            _tailHalf[idx] = _cfgLongTailHalf;
            _heldBy[idx] = -1;
            if (_longId[idx] < 0)
            {
                _longId[idx] = ++_nextLongId;
            }
        }
        else
        {
            _half[idx] = tp == 1 ? _cfgSlideHalf : _cfgBlockHalf;
            _claimed[idx] = -1;
        }
        _flags[idx] = 0;
        _holdPressX[idx] = float.NaN;

        var order = _activeByType[tp];
        float startMs = _start[idx];
        int pos = order.Count;
        while (pos > 0 && _start[order[pos - 1]] > startMs)
        {
            pos--;
        }
        order.Insert(pos, idx);
        if (lane >= 0 && lane < _laneNotes.Length)
        {
            _laneNotes[lane].Add(idx);
        }
        _activeCount++;
    }

    private void WriteColorFromConfig(int idx, int tp, int lane)
    {
        int o = idx * 4;
        if (lane >= 0 && lane < _cfgLaneHasColor.Length && _cfgLaneHasColor[lane] != 0
            && lane * 4 + 3 < _cfgLaneColors.Length)
        {
            int lo = lane * 4;
            _col[o] = _cfgLaneColors[lo];
            _col[o + 1] = _cfgLaneColors[lo + 1];
            _col[o + 2] = _cfgLaneColors[lo + 2];
            _col[o + 3] = _cfgLaneColors[lo + 3];
            return;
        }
        int to = tp * 4;
        if (to + 3 < _cfgTypeColors.Length)
        {
            _col[o] = _cfgTypeColors[to];
            _col[o + 1] = _cfgTypeColors[to + 1];
            _col[o + 2] = _cfgTypeColors[to + 2];
            _col[o + 3] = _cfgTypeColors[to + 3];
        }
        else
        {
            _col[o] = 1f;
            _col[o + 1] = 1f;
            _col[o + 2] = 1f;
            _col[o + 3] = 1f;
        }
    }

    /// <summary>按当前颜色配置刷新全部活跃音符的颜色。</summary>
    public void RefreshActiveColors()
    {
        for (int type = 0; type < 3; type++)
        {
            foreach (int idx in _activeByType[type])
            {
                if ((_flags[idx] & F_REMOVED) != 0)
                {
                    continue;
                }
                WriteColorFromConfig(idx, type, _lane[idx]);
            }
        }
    }

    // ===== 每帧更新 =====

    /// <summary>
    /// 单帧更新：生成到点的音符、计算全部活跃音符位置、产出过线/漏击/自动长条事件。
    /// 返回扁平事件数组 [kind, noteIndex, ...]；事件由 GDScript 侧按顺序处理并回写状态。
    /// </summary>
    public int[] UpdateFrame(float currentTimeMs, float leadTimeMs, bool autoMode,
        float fallPreMs, float fallSpeed, float afterSpeedInv, float judgeLineY,
        float fallDistance, float viewportH, bool longConnectCenter, float invalidWindowMs)
    {
        UpdateFrameInto(currentTimeMs, leadTimeMs, autoMode, fallPreMs, fallSpeed, afterSpeedInv,
            judgeLineY, fallDistance, viewportH, longConnectCenter, invalidWindowMs);
        if (_eventCount == 0)
        {
            return Array.Empty<int>();
        }
        var result = new int[_eventCount];
        Array.Copy(_eventBuf, result, _eventCount);
        return result;
    }

    /// <summary>同 UpdateFrame，但把事件写入内部复用缓冲并返回事件个数（热路径零分配）。</summary>
    internal int UpdateFrameInto(float currentTimeMs, float leadTimeMs, bool autoMode,
        float fallPreMs, float fallSpeed, float afterSpeedInv, float judgeLineY,
        float fallDistance, float viewportH, bool longConnectCenter, float invalidWindowMs)
    {
        SweepRemoved();
        _eventCount = 0;
        if (_count == 0)
        {
            return 0;
        }
        if (fallPreMs <= 0f)
        {
            fallPreMs = 1f;
        }
        float spawnLimit = currentTimeMs + leadTimeMs;
        while (_noteIdx < _count && _start[_noteIdx] < spawnLimit)
        {
            SpawnNote(_noteIdx);
            _noteIdx++;
        }

        // Block / Slide（先 Block 再 Slide，与绘制层序无关，保持原有判定顺序）
        for (int type = 0; type < 2; type++)
        {
            var order = _activeByType[type];
            for (int i = 0; i < order.Count; i++)
            {
                int idx = order[i];
                if ((_flags[idx] & F_REMOVED) != 0)
                {
                    continue;
                }
                float centerY = ComputeCenterY(_start[idx], currentTimeMs, _half[idx], judgeLineY,
                    fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
                _cy[idx] = centerY;
                if ((_flags[idx] & F_PASSED) == 0 && currentTimeMs >= _start[idx])
                {
                    _flags[idx] |= F_PASSED;
                    AppendEvent(EV_PASS, idx);
                }
                if ((_flags[idx] & (F_JUDGED | F_REMOVED)) == 0 && centerY >= viewportH
                    && (invalidWindowMs < 0f || currentTimeMs - _start[idx] > invalidWindowMs))
                {
                    AppendEvent(EV_MISS_BLOCK, idx);
                }
            }
        }

        // Long
        var longOrder = _activeByType[2];
        for (int i = 0; i < longOrder.Count; i++)
        {
            int idx = longOrder[i];
            if ((_flags[idx] & F_REMOVED) != 0)
            {
                continue;
            }
            bool held = (_flags[idx] & F_HELD) != 0;
            bool autoNow = autoMode && !held && currentTimeMs + 5f >= _start[idx];
            if (autoNow)
            {
                AppendEvent(EV_AUTO_LONG, idx);
            }
            float headCenter = (held || autoNow)
                ? judgeLineY
                : ComputeCenterY(_start[idx], currentTimeMs, _headHalf[idx], judgeLineY,
                    fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            float duration = MathF.Max(0f, _dur[idx]);
            float tailCenter = ComputeCenterY(_start[idx] + duration, currentTimeMs, _tailHalf[idx],
                judgeLineY, fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            float bodyTop;
            float bodyH;
            if (longConnectCenter)
            {
                bodyTop = tailCenter;
                bodyH = MathF.Max(0f, headCenter - tailCenter);
            }
            else
            {
                bodyTop = tailCenter + _tailHalf[idx];
                bodyH = MathF.Max(0f, (headCenter - _headHalf[idx]) - (tailCenter + _tailHalf[idx]));
            }
            float refLen = _dur[idx] * fallSpeed;
            if (!longConnectCenter)
            {
                refLen -= _headHalf[idx] + _tailHalf[idx];
            }
            if (refLen < 1f)
            {
                refLen = 1f;
            }
            _headCy[idx] = headCenter;
            _tailCy[idx] = tailCenter;
            _cy[idx] = headCenter;
            _bodyTop[idx] = bodyTop;
            _bodyH[idx] = bodyH;
            _bodyRefLen[idx] = refLen;

            if ((_flags[idx] & F_TAIL_JUDGED) == 0 && !held && !autoNow && _heldBy[idx] < 0
                && tailCenter >= viewportH
                && (invalidWindowMs < 0f || currentTimeMs - _start[idx] > invalidWindowMs))
            {
                AppendEvent(EV_LONG_TAIL_MISS, idx);
            }
        }
        _needsSweep = true;
        return _eventCount;
    }

    internal int[] EventBuffer => _eventBuf;
    internal int EventCount => _eventCount;

    private void AppendEvent(int kind, int idx)
    {
        if (_eventCount + 2 > _eventBuf.Length)
        {
            Array.Resize(ref _eventBuf, Math.Max(8, _eventBuf.Length * 2));
        }
        _eventBuf[_eventCount++] = kind;
        _eventBuf[_eventCount++] = idx;
    }

    /// <summary>游玩限制失败演出：只按模拟时间推进位置，不做生成/判定/漏击。</summary>
    public void UpdateLimitPositions(float animTimeMs, float fallPreMs, float fallSpeed,
        float afterSpeedInv, float judgeLineY, float fallDistance, float viewportH,
        bool longConnectCenter)
    {
        if (_count == 0)
        {
            return;
        }
        SweepRemoved();
        if (fallPreMs <= 0f)
        {
            fallPreMs = 1f;
        }
        for (int type = 0; type < 2; type++)
        {
            foreach (int idx in _activeByType[type])
            {
                if ((_flags[idx] & F_REMOVED) != 0)
                {
                    continue;
                }
                _cy[idx] = ComputeCenterY(_start[idx], animTimeMs, _half[idx], judgeLineY,
                    fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            }
        }
        foreach (int idx in _activeByType[2])
        {
            if ((_flags[idx] & F_REMOVED) != 0)
            {
                continue;
            }
            bool held = (_flags[idx] & F_HELD) != 0;
            float headCenter = held
                ? judgeLineY
                : ComputeCenterY(_start[idx], animTimeMs, _headHalf[idx], judgeLineY,
                    fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            float duration = MathF.Max(0f, _dur[idx]);
            float tailCenter = ComputeCenterY(_start[idx] + duration, animTimeMs, _tailHalf[idx],
                judgeLineY, fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            float bodyTop;
            float bodyH;
            if (longConnectCenter)
            {
                bodyTop = tailCenter;
                bodyH = MathF.Max(0f, headCenter - tailCenter);
            }
            else
            {
                bodyTop = tailCenter + _tailHalf[idx];
                bodyH = MathF.Max(0f, (headCenter - _headHalf[idx]) - (tailCenter + _tailHalf[idx]));
            }
            float refLen = _dur[idx] * fallSpeed;
            if (!longConnectCenter)
            {
                refLen -= _headHalf[idx] + _tailHalf[idx];
            }
            if (refLen < 1f)
            {
                refLen = 1f;
            }
            _headCy[idx] = headCenter;
            _tailCy[idx] = tailCenter;
            _cy[idx] = headCenter;
            _bodyTop[idx] = bodyTop;
            _bodyH[idx] = bodyH;
            _bodyRefLen[idx] = refLen;
        }
        _needsSweep = true;
    }

    private void SweepRemoved()
    {
        if (!_needsSweep)
        {
            return;
        }
        for (int type = 0; type < 3; type++)
        {
            Compact(_activeByType[type]);
        }
        for (int l = 0; l < _laneNotes.Length; l++)
        {
            Compact(_laneNotes[l]);
        }
        _needsSweep = false;
    }

    private void Compact(List<int> list)
    {
        int write = 0;
        for (int read = 0; read < list.Count; read++)
        {
            int idx = list[read];
            if ((_flags[idx] & F_REMOVED) == 0)
            {
                list[write++] = idx;
            }
        }
        if (write < list.Count)
        {
            list.RemoveRange(write, list.Count - write);
        }
    }

    private float ComputeCenterY(float judgeTimeMs, float renderTimeMs, float halfHeight,
        float judgeLineY, float fallDistance, float fallSpeed, float fallPreMs,
        float afterSpeedInv, float viewportH)
    {
        float spawnTimeMs = judgeTimeMs - fallPreMs;
        if (renderTimeMs <= judgeTimeMs)
        {
            if (renderTimeMs < spawnTimeMs)
            {
                return judgeLineY - fallDistance - (spawnTimeMs - renderTimeMs) * fallSpeed;
            }
            float progress = Math.Clamp((renderTimeMs - spawnTimeMs) / fallPreMs, 0f, 1f);
            float eased = EvaluateLut(_lutBefore, progress);
            return judgeLineY - fallDistance + eased * fallDistance;
        }
        float afterDistance = MathF.Max(viewportH - judgeLineY + halfHeight, 1f);
        float afterTimeMs = MathF.Max(afterDistance * afterSpeedInv, 1f);
        float afterProgress = Math.Clamp((renderTimeMs - judgeTimeMs) / afterTimeMs, 0f, 1f);
        float easedAfter = EvaluateLut(_lutAfter, afterProgress);
        return judgeLineY + easedAfter * afterDistance;
    }

    private static float EvaluateLut(float[] lut, float progress)
    {
        if (lut.Length < 2)
        {
            return Math.Clamp(progress, 0f, 1f);
        }
        int lutM1 = lut.Length - 1;
        float scaled = progress * lutM1;
        int idx = (int)scaled;
        if (idx >= lutM1)
        {
            return lut[lutM1];
        }
        if (idx < 0)
        {
            return lut[0];
        }
        return lut[idx] + (lut[idx + 1] - lut[idx]) * (scaled - idx);
    }

    // ===== 状态读写（供 GDScript 判定/交互路径调用） =====

    public int GetFlags(int idx) => idx >= 0 && idx < _count ? _flags[idx] : 0;

    public bool MarkJudged(int idx)
    {
        if (idx < 0 || idx >= _count || (_flags[idx] & F_JUDGED) != 0)
        {
            return false;
        }
        _flags[idx] |= F_JUDGED;
        return true;
    }

    public bool MarkTailJudged(int idx)
    {
        if (idx < 0 || idx >= _count || (_flags[idx] & F_TAIL_JUDGED) != 0)
        {
            return false;
        }
        _flags[idx] |= F_TAIL_JUDGED;
        return true;
    }

    public bool RemoveNote(int idx)
    {
        if (idx < 0 || idx >= _count || (_flags[idx] & F_REMOVED) != 0)
        {
            return false;
        }
        _flags[idx] |= F_REMOVED;
        if (_activeCount > 0)
        {
            _activeCount--;
        }
        _needsSweep = true;
        return true;
    }

    public void HoldLong(int idx, int touchId, float pressX)
    {
        if (idx < 0 || idx >= _count)
        {
            return;
        }
        _flags[idx] |= F_JUDGED | F_HELD;
        _heldBy[idx] = touchId;
        _holdPressX[idx] = pressX;
        if (_longId[idx] < 0)
        {
            _longId[idx] = ++_nextLongId;
        }
    }

    public void ClearHeld(int idx)
    {
        if (idx < 0 || idx >= _count)
        {
            return;
        }
        _flags[idx] &= (byte)(~F_HELD & 0xFF);
    }

    public bool DragHeldLong(int idx, int touchId, float posX)
    {
        if (idx < 0 || idx >= _count)
        {
            return false;
        }
        if ((_flags[idx] & F_HELD) == 0 || _heldBy[idx] != touchId)
        {
            return false;
        }
        if (float.IsNaN(_holdPressX[idx]))
        {
            return false;
        }
        _x[idx] = _xBase[idx] + (posX - _holdPressX[idx]);
        _cx[idx] = _x[idx] + _cfgNoteVisualWidth * 0.5f;
        return true;
    }

    public int GetType(int idx) => _type[idx];
    public int GetLane(int idx) => _lane[idx];
    public float GetStartMs(int idx) => _start[idx];
    public float GetDurMs(int idx) => _dur[idx];
    public int GetLongId(int idx) => _longId[idx];
    public int GetHeldBy(int idx) => _heldBy[idx];
    public float GetCenterX(int idx) => _cx[idx];
    public float GetCenterY(int idx) => _cy[idx];
    public float GetTailCenterY(int idx) => _tailCy[idx];
    public float GetColorR(int idx)
    {
        int o = idx * 4;
        if (o + 3 >= _col.Length)
        {
            return 1f;
        }
        return _col[o];
    }

    public float GetColorG(int idx)
    {
        int o = idx * 4;
        return o + 3 < _col.Length ? _col[o + 1] : 1f;
    }

    public float GetColorB(int idx)
    {
        int o = idx * 4;
        return o + 3 < _col.Length ? _col[o + 2] : 1f;
    }

    public float GetColorA(int idx)
    {
        int o = idx * 4;
        return o + 3 < _col.Length ? _col[o + 3] : 1f;
    }

    public int[] CollectPressCandidates(int laneLo, int laneHi)
    {
        List<int> result = new List<int>();
        int lc = Math.Max(1, _cfgLaneCount);
        int lo = Math.Clamp(laneLo, 0, lc - 1);
        int hi = Math.Clamp(laneHi, 0, lc - 1);
        if (lo > hi)
        {
            return Array.Empty<int>();
        }
        for (int lane = lo; lane <= hi; lane++)
        {
            if (lane < 0 || lane >= _laneNotes.Length)
            {
                continue;
            }
            foreach (int idx in _laneNotes[lane])
            {
                int f = _flags[idx];
                if ((f & (F_JUDGED | F_REMOVED | F_HELD)) == 0 && _claimed[idx] < 0)
                {
                    result.Add(idx);
                }
            }
        }
        return result.ToArray();
    }

    public int FindBestNote(float clickX, float clickY, int[] activeIndices,
        float judgeWidth, int mode, float judgeWindowMs, float currentTime)
    {
        if (activeIndices == null || activeIndices.Length == 0)
        {
            return -1;
        }
        float halfWidth = judgeWidth * 0.5f;
        if (mode == 0)
        {
            int bestIndex = -1;
            float bestDist = float.PositiveInfinity;
            foreach (int i in activeIndices)
            {
                if (i < 0 || i >= _count)
                {
                    continue;
                }
                int f = _flags[i];
                if ((f & (F_HELD | F_JUDGED | F_REMOVED)) != 0)
                {
                    continue;
                }
                if (MathF.Abs(_cx[i] - clickX) > halfWidth)
                {
                    continue;
                }
                if (judgeWindowMs > 0f && (_start[i] - currentTime) > judgeWindowMs)
                {
                    continue;
                }
                float dx = _cx[i] - clickX;
                float dy = _cy[i] - clickY;
                float dist = MathF.Sqrt(dx * dx + dy * dy);
                if (dist < bestDist)
                {
                    bestDist = dist;
                    bestIndex = i;
                }
            }
            return bestIndex;
        }
        int bestIdx = -1;
        float bestY = float.NegativeInfinity;
        float bestClickDistX = float.PositiveInfinity;
        foreach (int i in activeIndices)
        {
            if (i < 0 || i >= _count)
            {
                continue;
            }
            int f = _flags[i];
            if ((f & (F_HELD | F_JUDGED | F_REMOVED)) != 0)
            {
                continue;
            }
            if (MathF.Abs(_cx[i] - clickX) > halfWidth)
            {
                continue;
            }
            if (judgeWindowMs > 0f && (_start[i] - currentTime) > judgeWindowMs)
            {
                continue;
            }
            float centerY = _cy[i];
            if (bestIdx < 0)
            {
                bestIdx = i;
                bestY = centerY;
                bestClickDistX = MathF.Abs(_cx[i] - clickX);
                continue;
            }
            if (centerY - bestY > 1.0f)
            {
                bestIdx = i;
                bestY = centerY;
                bestClickDistX = MathF.Abs(_cx[i] - clickX);
            }
            else if (bestY - centerY <= 1.0f)
            {
                float clickDist = MathF.Abs(_cx[i] - clickX);
                if (clickDist < bestClickDistX)
                {
                    bestIdx = i;
                    bestY = centerY;
                    bestClickDistX = clickDist;
                }
            }
        }
        return bestIdx;
    }

    /// <summary>键盘模式在轨道范围内选择最合适的音符（返回索引，-1=无）。</summary>
    public int FindBestLaneNote(int laneL, int laneR, int judgeMode, float judgeLineY)
    {
        int bestNote = -1;
        float bestScore = float.PositiveInfinity;
        int lc = Math.Max(1, _cfgLaneCount);
        int lo = Math.Clamp(laneL, 0, lc - 1);
        int hi = Math.Clamp(laneR, 0, lc - 1);
        if (lo > hi)
        {
            return -1;
        }
        for (int lane = lo; lane <= hi; lane++)
        {
            if (lane >= _laneNotes.Length)
            {
                continue;
            }
            foreach (int i in _laneNotes[lane])
            {
                int f = _flags[i];
                if ((f & (F_HELD | F_JUDGED | F_REMOVED | F_CAN_JUDGE)) != 0)
                {
                    continue;
                }
                float score = judgeMode == 0 ? MathF.Abs(judgeLineY - _cy[i]) : -_cy[i];
                if (score < bestScore)
                {
                    bestScore = score;
                    bestNote = i;
                }
            }
        }
        return bestNote;
    }

    /// <summary>查找轨道内满足时间窗与水平覆盖条件的可接滑块索引。</summary>
    public int[] FindSlidesInStartRange(int lane, float posX, float halfWidth,
        float startMin, float startMax, bool minInclusive, bool maxInclusive)
    {
        List<int> result = new List<int>();
        if (lane < 0 || lane >= _laneNotes.Length)
        {
            return Array.Empty<int>();
        }
        foreach (int i in _laneNotes[lane])
        {
            if (_type[i] != 1)
            {
                continue;
            }
            int f = _flags[i];
            if ((f & (F_JUDGED | F_REMOVED | F_HELD)) != 0)
            {
                continue;
            }
            if (MathF.Abs(posX - _cx[i]) > halfWidth)
            {
                continue;
            }
            float start = _start[i];
            bool minOk = minInclusive ? start >= startMin : start > startMin;
            bool maxOk = maxInclusive ? start <= startMax : start < startMax;
            if (minOk && maxOk)
            {
                result.Add(i);
            }
        }
        return result.ToArray();
    }

    /// <summary>
    /// 生成供 GDScript 绘制的活跃音符快照。
    /// 头部 5 项：[记录数, Block 数, Slide 数, Long 数, 连接线边数]；
    /// 随后按 Block/Slide/Long 分组、各组内按 start 升序排列记录（步长 REC_STRIDE），
    /// 最后为连接线边（步长 EDGE_STRIDE：ax,ay,argba,bx,by,brgba）。
    /// </summary>
    public float[] GetDrawSnapshot()
    {
        bool connect = _connectLinesEnabled && _connectNext.Length > 0;
        int recCount = 0;
        int edgeCount = 0;
        for (int type = 0; type < 3; type++)
        {
            foreach (int idx in _activeByType[type])
            {
                if ((_flags[idx] & F_REMOVED) != 0)
                {
                    continue;
                }
                recCount++;
                if (connect)
                {
                    int b = _connectNext[idx];
                    if (b >= 0 && b < _noteIdx && b < _count && (_flags[b] & F_REMOVED) == 0)
                    {
                        if (edgeCount >= _snapEdgeIdx.Length)
                        {
                            Array.Resize(ref _snapEdgeIdx, _snapEdgeIdx.Length == 0 ? 32 : _snapEdgeIdx.Length * 2);
                        }
                        _snapEdgeIdx[edgeCount++] = idx;
                    }
                }
            }
        }

        int need = SNAP_HEADER + recCount * REC_STRIDE + edgeCount * EDGE_STRIDE;
        if (_snapshotBuf.Length < need)
        {
            _snapshotBuf = new float[need];
        }
        float[] snap = _snapshotBuf;
        snap[0] = recCount;
        snap[4] = edgeCount;
        int p = SNAP_HEADER;
        for (int type = 0; type < 3; type++)
        {
            int c = 0;
            foreach (int idx in _activeByType[type])
            {
                if ((_flags[idx] & F_REMOVED) != 0)
                {
                    continue;
                }
                int co = idx * 4;
                snap[p + REC_IDX] = idx;
                snap[p + REC_TYPE] = type;
                snap[p + REC_COLOR] = _col[co];
                snap[p + REC_COLOR + 1] = _col[co + 1];
                snap[p + REC_COLOR + 2] = _col[co + 2];
                snap[p + REC_COLOR + 3] = _col[co + 3];
                snap[p + REC_X] = _x[idx];
                snap[p + REC_CX] = _cx[idx];
                snap[p + REC_CY] = _cy[idx];
                snap[p + REC_HALF] = _half[idx];
                snap[p + REC_HEAD_CY] = _headCy[idx];
                snap[p + REC_HEAD_HALF] = _headHalf[idx];
                snap[p + REC_TAIL_CY] = _tailCy[idx];
                snap[p + REC_TAIL_HALF] = _tailHalf[idx];
                snap[p + REC_BODY_TOP] = _bodyTop[idx];
                snap[p + REC_BODY_H] = _bodyH[idx];
                snap[p + REC_BODY_REF_LEN] = _bodyRefLen[idx];
                snap[p + REC_START] = _start[idx];
                p += REC_STRIDE;
                c++;
            }
            snap[type + 1] = c;
        }
        if (edgeCount > 0)
        {
            for (int e = 0; e < edgeCount; e++)
            {
                int a = _snapEdgeIdx[e];
                int b = _connectNext[a];
                int ao = a * 4;
                int bo = b * 4;
                snap[p] = _cx[a];
                snap[p + 1] = _cy[a];
                snap[p + 2] = _col[ao];
                snap[p + 3] = _col[ao + 1];
                snap[p + 4] = _col[ao + 2];
                snap[p + 5] = _col[ao + 3];
                snap[p + 6] = _cx[b];
                snap[p + 7] = _cy[b];
                snap[p + 8] = _col[bo];
                snap[p + 9] = _col[bo + 1];
                snap[p + 10] = _col[bo + 2];
                snap[p + 11] = _col[bo + 3];
                p += EDGE_STRIDE;
            }
        }
        return snap;
    }
}
