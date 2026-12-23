using Godot;
using System;

/// <summary>
/// FlowArea 下落位置计算核心：把每帧遍历活跃音符时的缓动曲线查表、过线前后分段与
/// Long 长条几何计算集中到 C# 托管代码，每帧一次跨语言调用完成整批位置计算。
/// 静态序列（start/dur）与缓动 LUT 在初始化/配置变化时一次性传入；本类不持有场景节点，
/// 判定回调与状态标记仍由 GDScript 侧的 FlowArea 处理（保持原有事件顺序与信号语义）。
/// </summary>
[GlobalClass]
public partial class FlowAreaCore : RefCounted
{
    private float[] _start = Array.Empty<float>();
    private float[] _dur = Array.Empty<float>();
    private float[] _lutBefore = Array.Empty<float>();
    private float[] _lutAfter = Array.Empty<float>();
    private float[] _result = Array.Empty<float>();

    /// <summary>同步整份谱面的静态时间数据（build_seq_data 后调用一次）。</summary>
    public void SetSequences(float[] starts, float[] durs)
    {
        _start = starts ?? Array.Empty<float>();
        _dur = durs ?? Array.Empty<float>();
    }

    /// <summary>同步判定线前/后缓动曲线查表（配置变化重建 LUT 时调用）。</summary>
    public void SetCurveLuts(float[] before, float[] after)
    {
        _lutBefore = before ?? Array.Empty<float>();
        _lutAfter = after ?? Array.Empty<float>();
    }

    /// <summary>
    /// 计算本帧所有活跃音符的位置。
    /// bsIndices/bsHalfs：Block/Slide 输入缓冲与半高（前 bsCount 项有效）；
    /// longIndices/longHalfs/longHeld：Long 输入缓冲、每项 [head_half, tail_half]、是否按住（前 longCount 项有效）。
    /// 返回扁平数组（长度不小于 bsCount + longCount * 5）：前 bsCount 个为 Block/Slide 中心 y，
    /// 随后每个 Long 依次为 head_cy, tail_cy, body_top, body_h, body_ref_len；失败返回空数组。
    /// </summary>
    public float[] UpdatePositions(int[] bsIndices, float[] bsHalfs, int bsCount,
        int[] longIndices, float[] longHalfs, byte[] longHeld, int longCount,
        float renderTimeMs, float judgeLineY, float fallDistance, float fallSpeed,
        float fallPreMs, float afterSpeedInv, float viewportH, bool connectCenter)
    {
        // 输入或状态不完整时返回空数组，由 GDScript 侧识别并回退逐音符计算
        if (_lutBefore.Length < 2 || _lutAfter.Length < 2 || _start.Length == 0 || _dur.Length < _start.Length
            || bsCount < 0 || longCount < 0)
        {
            return Array.Empty<float>();
        }
        if (bsCount > 0 && (bsIndices == null || bsIndices.Length < bsCount
            || bsHalfs == null || bsHalfs.Length < bsCount))
        {
            return Array.Empty<float>();
        }
        if (longCount > 0 && (longIndices == null || longIndices.Length < longCount
            || longHalfs == null || longHalfs.Length < longCount * 2
            || longHeld == null || longHeld.Length < longCount))
        {
            return Array.Empty<float>();
        }
        for (int k = 0; k < bsCount; k++)
        {
            int idx = bsIndices[k];
            if (idx < 0 || idx >= _start.Length)
            {
                return Array.Empty<float>();
            }
        }
        for (int k = 0; k < longCount; k++)
        {
            int idx = longIndices[k];
            if (idx < 0 || idx >= _start.Length)
            {
                return Array.Empty<float>();
            }
        }
        if (fallPreMs <= 0f)
        {
            fallPreMs = 1f;
        }

        int need = bsCount + longCount * 5;
        if (_result.Length < need)
        {
            _result = new float[need];
        }
        float[] result = _result;
        for (int k = 0; k < bsCount; k++)
        {
            int idx = bsIndices[k];
            float half = bsHalfs[k];
            result[k] = ComputeCenterY(_start[idx], renderTimeMs, half, judgeLineY,
                fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
        }

        for (int k = 0; k < longCount; k++)
        {
            int idx = longIndices[k];
            int halfBase = k * 2;
            float headHalf = longHalfs[halfBase];
            float tailHalf = longHalfs[halfBase + 1];
            bool held = longHeld[k] != 0;

            float start = _start[idx];
            float headCenter = held
                ? judgeLineY
                : ComputeCenterY(start, renderTimeMs, headHalf, judgeLineY,
                    fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);
            float duration = _dur[idx];
            if (duration < 0f)
            {
                duration = 0f;
            }
            float tailCenter = ComputeCenterY(start + duration, renderTimeMs, tailHalf, judgeLineY,
                fallDistance, fallSpeed, fallPreMs, afterSpeedInv, viewportH);

            float bodyTop;
            float bodyH;
            if (connectCenter)
            {
                bodyTop = tailCenter;
                bodyH = MathF.Max(0f, headCenter - tailCenter);
            }
            else
            {
                bodyTop = tailCenter + tailHalf;
                bodyH = MathF.Max(0f, (headCenter - headHalf) - (tailCenter + tailHalf));
            }
            float refLen = duration * fallSpeed;
            if (!connectCenter)
            {
                refLen -= headHalf + tailHalf;
            }
            if (refLen < 1f)
            {
                refLen = 1f;
            }

            int o = bsCount + k * 5;
            result[o] = headCenter;
            result[o + 1] = tailCenter;
            result[o + 2] = bodyTop;
            result[o + 3] = bodyH;
            result[o + 4] = refLen;
        }
        return result;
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
}
