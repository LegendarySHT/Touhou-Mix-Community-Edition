using Godot;
using System;

/// <summary>
/// 音符轮廓光效预烘器：皮肤加载时把各部件 base/core 的 alpha 轮廓重采样到归一化方形，
/// 之后按发光范围/光效尺寸生成整张光效 mask 图集（RGBA8，RGB 恒白、alpha 为光效强度分布）。
/// mask 内的 quad 倍率随发光尺寸放大，保证光晕完整落在纹理内。
/// 只保留 128×128 归一化轮廓，不持有原始贴图引用。
/// </summary>
[GlobalClass]
public partial class NoteGlowBaker : RefCounted
{
    public const int PartCount = 5;
    public const int ShapeSize = 128;
    public const int GridCols = 3;
    public const int GridRows = 2;
    public const int Padding = 1;
    // 基准 quad 相对音符尺寸的倍数（屏幕空间 σ 由该倍率换算）
    private const float RefQuadScale = 1.6f;
    private const float Peak = 0.45f;

    private readonly byte[] _baseShape = new byte[PartCount * ShapeSize * ShapeSize];
    private readonly byte[] _coreShape = new byte[PartCount * ShapeSize * ShapeSize];
    private readonly bool[] _hasBase = new bool[PartCount];
    private readonly bool[] _hasCore = new bool[PartCount];
    private readonly Rect2[] _regions = new Rect2[PartCount];

    /// <summary>清空所有部件轮廓（换肤时调用）。</summary>
    public void ResetSources()
    {
        Array.Clear(_baseShape, 0, _baseShape.Length);
        Array.Clear(_coreShape, 0, _coreShape.Length);
        Array.Clear(_hasBase, 0, _hasBase.Length);
        Array.Clear(_hasCore, 0, _hasCore.Length);
        for (int i = 0; i < PartCount; i++)
        {
            _regions[i] = new Rect2();
        }
    }

    /// <summary>
    /// 写入一个部件的 base/core 贴图轮廓。部件索引：0 点块、1 滑块、2 长条头、3 长条身、4 长条尾。
    /// 轮廓按运行时音符矩形宽高比等比映射到基准方形内（长边填满，短边按比例），
    /// 与光效 quad 的实际倍率解耦，生成 mask 时再按当前发光尺寸缩放。
    /// </summary>
    public void AddPartSource(int part, Texture2D baseTex, Texture2D coreTex)
    {
        if (part < 0 || part >= PartCount)
        {
            return;
        }
        Image baseImg = ToRgba(baseTex);
        Image coreImg = ToRgba(coreTex);
        _hasBase[part] = baseImg != null;
        _hasCore[part] = coreImg != null;
        // 运行时音符高度按 base 贴图宽高比计算；缺 base 时回退为正方形（半高 = note_width / 2）
        float ratio = 1f;
        if (baseImg != null && baseImg.GetWidth() > 0)
        {
            ratio = (float)baseImg.GetHeight() / baseImg.GetWidth();
        }
        FillNormalized(baseImg, ratio, part, _baseShape);
        FillNormalized(coreImg, ratio, part, _coreShape, baseImg == null);
    }

    /// <summary>
    /// 生成光效 mask 图集：mode=1 上色区域（core 轮廓模糊，缺 core 用 base），
    /// mode=2 整个音符（base+core 并集轮廓模糊，半透明区域与本体叠加提亮）。
    /// quad 随 glowSize 放大，保证 3σ 光晕完整落在纹理内不被裁边；
    /// 返回 RGB 全白、alpha 为光效强度的 Image。
    /// </summary>
    public Image BuildGlowAtlas(int mode, float glowSize, float peak = Peak)
    {
        int cell = ShapeSize + Padding * 2;
        int atlasW = GridCols * cell;
        int atlasH = GridRows * cell;
        byte[] outBytes = new byte[atlasW * atlasH * 4];
        for (int i = 0; i < outBytes.Length; i += 4)
        {
            outBytes[i] = 255;
            outBytes[i + 1] = 255;
            outBytes[i + 2] = 255;
            outBytes[i + 3] = 0;
        }

        float sigmaNote = 0.6f + glowSize * (1.5f - 0.6f) / 30f;
        // quad 边长 = 基准倍率 * σ 覆盖音符本体的边缘外扩量：形状半宽 + 3σ
        float quadScale = 1f + RefQuadScale * sigmaNote;
        // 屏幕空间 σ 保持 σNote * 1.6 * max(W,H) / 6；中心点径向纹理使用 exp(-d²/σ²)，
        // 等价于标准差 σ/√2 的高斯，mask 模糊核按同一标准差换算
        float sigmaPx = sigmaNote * RefQuadScale / 6f * ShapeSize / quadScale;
        float[] kernel = BuildKernel(sigmaPx / MathF.Sqrt(2f));
        float[] resBase = new float[ShapeSize * ShapeSize];
        float[] resCore = new float[ShapeSize * ShapeSize];
        float[] src = new float[ShapeSize * ShapeSize];
        float[] tmp = new float[ShapeSize * ShapeSize];
        float[] glow = new float[ShapeSize * ShapeSize];

        bool anyValid = false;
        for (int part = 0; part < PartCount; part++)
        {
            int col = part % GridCols;
            int row = part / GridCols;
            int px = col * cell + Padding;
            int py = row * cell + Padding;
            _regions[part] = new Rect2(px, py, ShapeSize, ShapeSize);
            // 长条身体不单独绘制光效（仅头尾），跳过以节省构建开销
            if (part == 3)
            {
                _regions[part] = new Rect2();
                continue;
            }
            int offset = part * ShapeSize * ShapeSize;
            bool hasBase = _hasBase[part];
            ResampleShape(_baseShape, offset, hasBase, quadScale, resBase);
            ResampleShape(_coreShape, offset, _hasCore[part], quadScale, resCore);
            bool coreValid = NormalizeCoreCoverage(resCore) > 1e-4f;
            bool useCore = coreValid;
            if (mode == 1)
            {
                float[] source = useCore ? resCore : (hasBase ? resBase : null);
                for (int i = 0; i < src.Length; i++)
                {
                    src[i] = source != null ? source[i] : 0f;
                }
            }
            else
            {
                for (int i = 0; i < src.Length; i++)
                {
                    src[i] = Math.Max(resBase[i], resCore[i]);
                }
            }

            BlurSeparable(src, tmp, glow, kernel);
            float maxVal = 0f;
            for (int i = 0; i < glow.Length; i++)
            {
                float v = glow[i];
                glow[i] = v;
                if (v > maxVal)
                {
                    maxVal = v;
                }
            }
            if (maxVal <= 1e-5f)
            {
                continue;
            }
            anyValid = true;
            float scale = peak / maxVal;

            for (int y = 0; y < ShapeSize; y++)
            {
                for (int x = 0; x < ShapeSize; x++)
                {
                    float a = Mathf.Clamp(glow[y * ShapeSize + x] * scale, 0f, 1f);
                    int idx = ((py + y) * atlasW + (px + x)) * 4;
                    outBytes[idx + 3] = (byte)Mathf.RoundToInt(a * 255f);
                }
            }
        }

        if (!anyValid)
        {
            return null;
        }
        return Image.CreateFromData(atlasW, atlasH, false, Image.Format.Rgba8, outBytes);
    }

    /// <summary>获取最近一次 BuildGlowAtlas 生成的部件子区域。</summary>
    public Rect2 GetPartRegion(int part)
    {
        if (part < 0 || part >= PartCount)
        {
            return new Rect2();
        }
        return _regions[part];
    }

    private static void FillNormalized(Image img, float ratio, int part, byte[] dest, bool forceSquare = false)
    {
        if (img == null)
        {
            return;
        }
        int srcW = img.GetWidth();
        int srcH = img.GetHeight();
        if (srcW <= 0 || srcH <= 0)
        {
            return;
        }
        if (forceSquare)
        {
            ratio = 1f;
        }
        // 基准轮廓：长边填满 ShapeSize，短边按宽高比缩放；与光效 quad 倍率无关
        float major = Math.Max(1f, ratio);
        float wf = 1f / major;
        float hf = ratio / major;
        float rectW = wf * ShapeSize;
        float rectH = hf * ShapeSize;
        float rectX = (ShapeSize - rectW) * 0.5f;
        float rectY = (ShapeSize - rectH) * 0.5f;
        byte[] src = img.GetData();
        int dstOffset = part * ShapeSize * ShapeSize;

        for (int y = 0; y < ShapeSize; y++)
        {
            float fy = (y + 0.5f - rectY) / rectH;
            if (fy < 0f || fy > 1f)
            {
                continue;
            }
            float sy = fy * srcH - 0.5f;
            for (int x = 0; x < ShapeSize; x++)
            {
                float fx = (x + 0.5f - rectX) / rectW;
                if (fx < 0f || fx > 1f)
                {
                    continue;
                }
                float sx = fx * srcW - 0.5f;
                dest[dstOffset + y * ShapeSize + x] = SampleAlphaBilinear(src, 0, srcW, srcH, sx, sy);
            }
        }
    }

    /// 把基准轮廓按 quadScale 缩小居中到当前 mask cell（反向映射采样，
    /// 保证形状与光晕边距之和正好落在 cell 内）。
    private static void ResampleShape(byte[] stored, int offset, bool valid, float quadScale, float[] dest)
    {
        int count = ShapeSize * ShapeSize;
        if (!valid)
        {
            Array.Clear(dest, 0, count);
            return;
        }
        float center = ShapeSize * 0.5f;
        for (int y = 0; y < ShapeSize; y++)
        {
            float sy = center - 0.5f + (y + 0.5f - center) * quadScale;
            for (int x = 0; x < ShapeSize; x++)
            {
                float sx = center - 0.5f + (x + 0.5f - center) * quadScale;
                dest[y * ShapeSize + x] = SampleStoredAlpha(stored, offset, sx, sy) / 255f;
            }
        }
    }


    /// core 贴图本身带明暗渐变（同一形状内 alpha 可从亮部到暗部差数倍），
    /// 直接用 alpha 当轮廓会让光效偏向亮部；按该部件峰值归一后做平滑阈值，只保留形状覆盖范围。
    private static float NormalizeCoreCoverage(float[] core)
    {
        float maxVal = 0f;
        for (int i = 0; i < core.Length; i++)
        {
            if (core[i] > maxVal)
            {
                maxVal = core[i];
            }
        }
        if (maxVal <= 1e-4f)
        {
            Array.Clear(core, 0, core.Length);
            return 0f;
        }
        float low = maxVal * 0.06f;
        float high = maxVal * 0.18f;
        float inv = 1f / Math.Max(high - low, 1e-5f);
        for (int i = 0; i < core.Length; i++)
        {
            float t = Mathf.Clamp((core[i] - low) * inv, 0f, 1f);
            core[i] = t * t * (3f - 2f * t);
        }
        return maxVal;
    }

    private static byte SampleStoredAlpha(byte[] stored, int offset, float x, float y)
    {
        if (x < -0.5f || y < -0.5f || x > ShapeSize - 0.5f || y > ShapeSize - 0.5f)
        {
            return 0;
        }
        int x0 = Mathf.Clamp((int)Math.Floor(x), 0, ShapeSize - 1);
        int y0 = Mathf.Clamp((int)Math.Floor(y), 0, ShapeSize - 1);
        int x1 = Mathf.Min(x0 + 1, ShapeSize - 1);
        int y1 = Mathf.Min(y0 + 1, ShapeSize - 1);
        float tx = Mathf.Clamp(x - x0, 0f, 1f);
        float ty = Mathf.Clamp(y - y0, 0f, 1f);
        float a00 = stored[offset + y0 * ShapeSize + x0];
        float a10 = stored[offset + y0 * ShapeSize + x1];
        float a01 = stored[offset + y1 * ShapeSize + x0];
        float a11 = stored[offset + y1 * ShapeSize + x1];
        float a0 = a00 + (a10 - a00) * tx;
        float a1 = a01 + (a11 - a01) * tx;
        return (byte)Mathf.RoundToInt(Mathf.Clamp(a0 + (a1 - a0) * ty, 0f, 255f));
    }

    private static byte SampleAlphaBilinear(byte[] data, int offset, int w, int h, float x, float y)
    {
        if (x < -0.5f || y < -0.5f || x > w - 0.5f || y > h - 0.5f)
        {
            return 0;
        }
        int x0 = Mathf.Clamp((int)Math.Floor(x), 0, w - 1);
        int y0 = Mathf.Clamp((int)Math.Floor(y), 0, h - 1);
        int x1 = Mathf.Min(x0 + 1, w - 1);
        int y1 = Mathf.Min(y0 + 1, h - 1);
        float tx = Mathf.Clamp(x - x0, 0f, 1f);
        float ty = Mathf.Clamp(y - y0, 0f, 1f);
        float a00 = data[offset + (y0 * w + x0) * 4 + 3];
        float a10 = data[offset + (y0 * w + x1) * 4 + 3];
        float a01 = data[offset + (y1 * w + x0) * 4 + 3];
        float a11 = data[offset + (y1 * w + x1) * 4 + 3];
        float a0 = a00 + (a10 - a00) * tx;
        float a1 = a01 + (a11 - a01) * tx;
        return (byte)Mathf.RoundToInt(Mathf.Clamp(a0 + (a1 - a0) * ty, 0f, 255f));
    }

    private static float[] BuildKernel(float sigma)
    {
        int radius = Math.Max(1, (int)Math.Ceiling(sigma * 3f));
        float[] k = new float[radius * 2 + 1];
        float sum = 0f;
        for (int i = -radius; i <= radius; i++)
        {
            float v = MathF.Exp(-(i * i) / (2f * sigma * sigma));
            k[i + radius] = v;
            sum += v;
        }
        if (sum > 0f)
        {
            for (int i = 0; i < k.Length; i++)
            {
                k[i] /= sum;
            }
        }
        return k;
    }

    private static void BlurSeparable(float[] src, float[] tmp, float[] dst, float[] kernel)
    {
        int n = ShapeSize;
        int radius = kernel.Length / 2;
        // 水平
        for (int y = 0; y < n; y++)
        {
            int row = y * n;
            for (int x = 0; x < n; x++)
            {
                float sum = 0f;
                for (int k = -radius; k <= radius; k++)
                {
                    int sx = x + k;
                    if (sx < 0 || sx >= n)
                    {
                        continue;
                    }
                    sum += src[row + sx] * kernel[k + radius];
                }
                tmp[row + x] = sum;
            }
        }
        // 垂直
        for (int y = 0; y < n; y++)
        {
            for (int x = 0; x < n; x++)
            {
                float sum = 0f;
                for (int k = -radius; k <= radius; k++)
                {
                    int sy = y + k;
                    if (sy < 0 || sy >= n)
                    {
                        continue;
                    }
                    sum += tmp[sy * n + x] * kernel[k + radius];
                }
                dst[y * n + x] = sum;
            }
        }
    }

    private static Image ToRgba(Texture2D tex)
    {
        if (tex == null)
        {
            return null;
        }
        Image img = tex.GetImage();
        if (img == null || img.IsEmpty())
        {
            return null;
        }
        img = (Image)img.Duplicate();
        if (img.IsCompressed() && img.Decompress() != Error.Ok)
        {
            return null;
        }
        if (img.GetFormat() != Image.Format.Rgba8)
        {
            img.Convert(Image.Format.Rgba8);
        }
        if (img.GetFormat() != Image.Format.Rgba8 || img.GetWidth() <= 0 || img.GetHeight() <= 0)
        {
            return null;
        }
        return img;
    }
}
