using Godot;
using System;

/// <summary>
/// 音符贴图烘焙工具：把 base 与 core（按音符颜色着色）合成为单层 RGBA8 贴图。
/// 运行时会话开始时按皮肤与颜色生成，供绘制器以单个 quad 绘制音符本体。
/// </summary>
[GlobalClass]
public partial class NoteBake : RefCounted
{
    /// <summary>
    /// 按运行时的绘制顺序（先 base 后 core，core 用 color 调制）合成一张直通 RGBA8 贴图。
    /// base/core 缺失时按另一张的尺寸处理；两者都没有时返回 null。
    /// </summary>
    public Image ComposeColored(Texture2D baseTex, Texture2D coreTex, Color color)
    {
        Image baseImg = ToRgba(baseTex);
        Image coreImg = ToRgba(coreTex);
        if (baseImg == null && coreImg == null)
        {
            return null;
        }

        int w = baseImg != null ? baseImg.GetWidth() : coreImg.GetWidth();
        int h = baseImg != null ? baseImg.GetHeight() : coreImg.GetHeight();
        byte[] b = ResampleRgba(baseImg, w, h);
        byte[] c = ResampleRgba(coreImg, w, h);
        byte[] outBytes = new byte[w * h * 4];

        for (int i = 0; i < w * h; i++)
        {
            int p = i * 4;
            float ba = b != null ? b[p + 3] / 255f : 0f;
            float br = b != null ? b[p] / 255f : 0f;
            float bg = b != null ? b[p + 1] / 255f : 0f;
            float bb = b != null ? b[p + 2] / 255f : 0f;

            float ca = c != null ? (c[p + 3] / 255f) * color.A : 0f;
            float cr = c != null ? (c[p] / 255f) * color.R : 0f;
            float cg = c != null ? (c[p + 1] / 255f) * color.G : 0f;
            float cb = c != null ? (c[p + 2] / 255f) * color.B : 0f;

            // core 覆盖在 base 上：与先画 base 再画 core（core 乘颜色）的直通 alpha 合成结果一致
            float outA = ca + ba * (1f - ca);
            float pr = cr * ca + br * ba * (1f - ca);
            float pg = cg * ca + bg * ba * (1f - ca);
            float pb = cb * ca + bb * ba * (1f - ca);
            float inv = outA > 1e-6f ? 1f / outA : 0f;
            outBytes[p] = ToByte(pr * inv);
            outBytes[p + 1] = ToByte(pg * inv);
            outBytes[p + 2] = ToByte(pb * inv);
            outBytes[p + 3] = ToByte(outA);
        }

        return Image.CreateFromData(w, h, false, Image.Format.Rgba8, outBytes);
    }


    /// <summary>
    /// 按预乘 alpha 缩放 RGBA8 贴图，避免直通 alpha 双线性采样把透明像素的黑色 RGB 渗入边缘形成暗边。
    /// </summary>
    public Image ResizePremultiplied(Image src, int targetW, int targetH)
    {
        if (src == null || src.IsEmpty() || targetW <= 0 || targetH <= 0)
        {
            return null;
        }
        Image img = (Image)src.Duplicate();
        if (img.IsCompressed() && img.Decompress() != Error.Ok)
        {
            return null;
        }
        if (img.GetFormat() != Image.Format.Rgba8)
        {
            img.Convert(Image.Format.Rgba8);
        }
        if (img.GetFormat() != Image.Format.Rgba8)
        {
            return null;
        }
        int srcW = img.GetWidth();
        int srcH = img.GetHeight();
        byte[] data = img.GetData();
        for (int i = 0; i < data.Length; i += 4)
        {
            int a = data[i + 3];
            if (a == 0)
            {
                data[i] = 0;
                data[i + 1] = 0;
                data[i + 2] = 0;
            }
            else if (a < 255)
            {
                data[i] = (byte)((data[i] * a + 127) / 255);
                data[i + 1] = (byte)((data[i + 1] * a + 127) / 255);
                data[i + 2] = (byte)((data[i + 2] * a + 127) / 255);
            }
        }
        Image premul = Image.CreateFromData(srcW, srcH, false, Image.Format.Rgba8, data);
        premul.Resize(targetW, targetH, Image.Interpolation.Bilinear);
        byte[] resized = premul.GetData();
        for (int i = 0; i < resized.Length; i += 4)
        {
            int a = resized[i + 3];
            if (a == 0)
            {
                resized[i] = 0;
                resized[i + 1] = 0;
                resized[i + 2] = 0;
            }
            else if (a < 255)
            {
                resized[i] = (byte)Math.Min(255, (resized[i] * 255 + a / 2) / a);
                resized[i + 1] = (byte)Math.Min(255, (resized[i + 1] * 255 + a / 2) / a);
                resized[i + 2] = (byte)Math.Min(255, (resized[i + 2] * 255 + a / 2) / a);
            }
        }
        return Image.CreateFromData(targetW, targetH, false, Image.Format.Rgba8, resized);
    }

    private static byte ToByte(float v)
    {
        return (byte)Mathf.RoundToInt(Mathf.Clamp(v, 0f, 1f) * 255f);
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

    private static byte[] ResampleRgba(Image img, int w, int h)
    {
        if (img == null)
        {
            return null;
        }
        if (img.GetWidth() != w || img.GetHeight() != h)
        {
            img = (Image)img.Duplicate();
            img.Resize(w, h, Image.Interpolation.Bilinear);
            if (img.GetFormat() != Image.Format.Rgba8)
            {
                img.Convert(Image.Format.Rgba8);
            }
        }
        return img.GetData();
    }
}
