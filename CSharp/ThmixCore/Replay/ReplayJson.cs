using System;
using System.Buffers;
using System.Globalization;
using System.IO;
using System.Text.Json;

namespace Thmix.Core.Replay;

internal static class ReplayJson
{
    public static byte[] WriteGenerationCanonical(ReplayGenerationConfig config)
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            WriteGeneration(writer, config);
        }
        return buffer.WrittenSpan.ToArray();
    }

    public static byte[] WriteHeader(ReplayHeader header)
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            writer.WriteStartObject();
            writer.WriteNumber("schemaVersion", header.SchemaVersion);
            writer.WriteString("clientVersion", header.ClientVersion);
            writer.WritePropertyName("platform");
            writer.WriteStartObject();
            writer.WriteString("os", header.Platform.Os);
            writer.WriteString("arch", header.Platform.Arch);
            writer.WriteString("engine", header.Platform.Engine);
            writer.WriteEndObject();
            writer.WriteNumber("generatorVersion", header.GeneratorVersion);
            writer.WriteNumber("judgeVersion", header.JudgeVersion);
            writer.WriteNumber("scoreVersion", header.ScoreVersion);
            writer.WriteString("midiHash", header.MidiHash);
            writer.WriteString("chartFingerprint", header.ChartFingerprint);
            writer.WriteString("configFingerprint", header.ConfigFingerprint);
            writer.WritePropertyName("generation");
            WriteGeneration(writer, header.Generation);
            writer.WritePropertyName("judge");
            WriteJudge(writer, header.Judge);
            writer.WritePropertyName("claim");
            WriteClaim(writer, header.Claim);
            writer.WritePropertyName("clientSelfCheck");
            writer.WriteStartObject();
            writer.WriteBoolean("ok", header.ClientSelfCheck.Ok);
            writer.WritePropertyName("diffs");
            writer.WriteStartArray();
            foreach (var diff in header.ClientSelfCheck.Diffs)
            {
                writer.WriteStringValue(diff);
            }
            writer.WriteEndArray();
            writer.WriteEndObject();
            writer.WriteString("endReason", header.EndReason);
            writer.WriteEndObject();
        }
        return buffer.WrittenSpan.ToArray();
    }

    public static ReplayHeader ReadHeader(ReadOnlyMemory<byte> json)
    {
        using var document = JsonDocument.Parse(json);
        var root = RequireKind(document.RootElement, JsonValueKind.Object, "header");
        var header = new ReplayHeader
        {
            SchemaVersion = ReadInt(root, "schemaVersion"),
            ClientVersion = ReadString(root, "clientVersion"),
            Platform = ReadPlatform(RequireProperty(root, "platform")),
            GeneratorVersion = ReadInt(root, "generatorVersion"),
            JudgeVersion = ReadInt(root, "judgeVersion"),
            ScoreVersion = ReadInt(root, "scoreVersion"),
            MidiHash = ReadString(root, "midiHash"),
            ChartFingerprint = ReadString(root, "chartFingerprint"),
            ConfigFingerprint = ReadString(root, "configFingerprint"),
            Generation = ReadGeneration(RequireProperty(root, "generation")),
            Judge = ReadJudge(RequireProperty(root, "judge")),
            Claim = ReadClaim(RequireProperty(root, "claim")),
            ClientSelfCheck = ReadSelfCheck(RequireProperty(root, "clientSelfCheck")),
            EndReason = ReadString(root, "endReason"),
        };
        return header;
    }

    public static string SerializeJudgeState(ReplayJudgeConfig judge)
    {
        ArgumentNullException.ThrowIfNull(judge);
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            WriteJudge(writer, judge);
        }
        return System.Text.Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    public static ReplayJudgeConfig ParseJudgeState(string json)
    {
        ArgumentException.ThrowIfNullOrEmpty(json);
        using var document = JsonDocument.Parse(json);
        return ReadJudge(document.RootElement);
    }

    private static void WriteGeneration(Utf8JsonWriter writer, ReplayGenerationConfig config)
    {
        writer.WriteStartObject();
        WriteF32(writer, "cooldown_seconds", config.CooldownSeconds);
        writer.WriteNumber("density_cap_per_sec", config.DensityCapPerSec);
        writer.WritePropertyName("enabledIndices");
        writer.WriteStartArray();
        foreach (var index in config.EnabledIndices)
        {
            writer.WriteNumberValue(index);
        }
        writer.WriteEndArray();
        writer.WriteBoolean("generate_instant_connect", config.GenerateInstantConnect);
        writer.WriteBoolean("generate_short_connect", config.GenerateShortConnect);
        writer.WriteBoolean("hand_model_enabled", config.HandModelEnabled);
        WriteF32(writer, "instant_block_threshold", config.InstantBlockThreshold);
        WriteF32(writer, "key_width", config.KeyWidth);
        writer.WriteNumber("lane_count", config.LaneCount);
        WriteF32(writer, "long_length_scaling", config.LongLengthScaling);
        WriteF32(writer, "long_max_time", config.LongMaxTime);
        WriteF32(writer, "max_instant_connect_seconds", config.MaxInstantConnectSeconds);
        writer.WriteNumber("max_touch_count", config.MaxTouchCount);
        WriteF32(writer, "max_touch_move_velocity", config.MaxTouchMoveVelocity);
        writer.WriteNumber("min_block_spacing", config.MinBlockSpacing);
        WriteF32(writer, "min_tap_interval", config.MinTapInterval);
        if (config.NearNoteSlideWindowSeconds != 0.0f)
            WriteF32(writer, "near_note_slide_window_seconds", config.NearNoteSlideWindowSeconds);
        WriteF32(writer, "screen_width", config.ScreenWidth);
        WriteF32(writer, "short_block_threshold", config.ShortBlockThreshold);
        writer.WriteEndObject();
    }

    private static ReplayGenerationConfig ReadGeneration(JsonElement element)
    {
        RequireKind(element, JsonValueKind.Object, "generation");
        return new ReplayGenerationConfig
        {
            CooldownSeconds = ReadF32(element, "cooldown_seconds"),
            DensityCapPerSec = ReadInt(element, "density_cap_per_sec"),
            EnabledIndices = ReadIntArray(element, "enabledIndices"),
            GenerateInstantConnect = ReadBool(element, "generate_instant_connect"),
            GenerateShortConnect = ReadBool(element, "generate_short_connect"),
            HandModelEnabled = ReadBool(element, "hand_model_enabled"),
            InstantBlockThreshold = ReadF32(element, "instant_block_threshold"),
            KeyWidth = ReadF32(element, "key_width"),
            LaneCount = ReadInt(element, "lane_count"),
            LongLengthScaling = ReadF32(element, "long_length_scaling"),
            LongMaxTime = ReadF32(element, "long_max_time"),
            MaxInstantConnectSeconds = ReadF32(element, "max_instant_connect_seconds"),
            MaxTouchCount = ReadInt(element, "max_touch_count"),
            MaxTouchMoveVelocity = ReadF32(element, "max_touch_move_velocity"),
            MinBlockSpacing = ReadInt(element, "min_block_spacing"),
            MinTapInterval = ReadF32(element, "min_tap_interval"),
            NearNoteSlideWindowSeconds = ReadOptionalF32(element, "near_note_slide_window_seconds", 0.0f),
            ScreenWidth = ReadF32(element, "screen_width"),
            ShortBlockThreshold = ReadF32(element, "short_block_threshold"),
        };
    }

    private static void WriteJudge(Utf8JsonWriter writer, ReplayJudgeConfig judge)
    {
        writer.WriteStartObject();
        writer.WritePropertyName("windows");
        writer.WriteStartObject();
        WriteF64(writer, "perfect", judge.Windows.PerfectMs);
        WriteF64(writer, "great", judge.Windows.GreatMs);
        WriteF64(writer, "good", judge.Windows.GoodMs);
        WriteF64(writer, "bad", judge.Windows.BadMs);
        writer.WriteEndObject();
        writer.WriteNumber("judgeMode", judge.JudgeMode);
        writer.WriteNumber("judgeWindowMs", judge.JudgeWindowMs);
        writer.WriteNumber("judgeInvalidTiming", judge.JudgeInvalidTiming);
        WriteF64(writer, "invalidWindowMs", judge.InvalidWindowMs);
        writer.WriteBoolean("checkSlideWhenFingerUp", judge.CheckSlideWhenFingerUp);
        writer.WriteBoolean("onlyPerfectSlides", judge.OnlyPerfectSlides);
        writer.WriteBoolean("autoMode", judge.AutoMode);
        writer.WriteNumber("limitMode", judge.LimitMode);
        writer.WriteBoolean("isFinishingGame", judge.IsFinishingGame);
        WriteF32(writer, "noteJudgeWidth", judge.NoteJudgeWidth);
        WriteF32(writer, "noteVisualWidth", judge.NoteVisualWidth);
        writer.WriteNumber("laneCount", judge.LaneCount);
        writer.WriteBoolean("keyboardMode", judge.KeyboardMode);
        WriteF32(writer, "viewportWidth", judge.ViewportWidth);
        WriteF32(writer, "viewportHeight", judge.ViewportHeight);
        WriteF32(writer, "judgeLineY", judge.JudgeLineY);
        WriteF32(writer, "blockHalfHeight", judge.BlockHalfHeight);
        WriteF32(writer, "slideHalfHeight", judge.SlideHalfHeight);
        WriteF32(writer, "longHeadHalfHeight", judge.LongHeadHalfHeight);
        WriteF32(writer, "longTailHalfHeight", judge.LongTailHalfHeight);
        WriteF32(writer, "leadTimeMs", judge.LeadTimeMs);
        WriteF32(writer, "fallPreMs", judge.FallPreMs);
        WriteF32(writer, "fallSpeed", judge.FallSpeed);
        WriteF32(writer, "afterSpeedInv", judge.AfterSpeedInv);
        WriteF32(writer, "fallDistance", judge.FallDistance);
        writer.WriteBoolean("longConnectCenter", judge.LongConnectCenter);
        writer.WritePropertyName("laneCenters");
        writer.WriteStartArray();
        foreach (var center in judge.LaneCenters)
        {
            writer.WriteStringValue(F32Hex(center));
        }
        writer.WriteEndArray();
        WriteF32Array(writer, "beforeCurveLut", judge.BeforeCurveLut);
        WriteF32Array(writer, "afterCurveLut", judge.AfterCurveLut);
        writer.WriteEndObject();
    }

    private static ReplayJudgeConfig ReadJudge(JsonElement element)
    {
        RequireKind(element, JsonValueKind.Object, "judge");
        var windows = RequireProperty(element, "windows");
        return new ReplayJudgeConfig
        {
            Windows = new ReplayJudgeWindows(
                ReadF64(windows, "perfect"),
                ReadF64(windows, "great"),
                ReadF64(windows, "good"),
                ReadF64(windows, "bad")),
            JudgeMode = ReadInt(element, "judgeMode"),
            JudgeWindowMs = ReadInt(element, "judgeWindowMs"),
            JudgeInvalidTiming = ReadInt(element, "judgeInvalidTiming"),
            InvalidWindowMs = ReadF64(element, "invalidWindowMs"),
            CheckSlideWhenFingerUp = ReadBool(element, "checkSlideWhenFingerUp"),
            OnlyPerfectSlides = ReadBool(element, "onlyPerfectSlides"),
            AutoMode = ReadBool(element, "autoMode"),
            LimitMode = ReadInt(element, "limitMode"),
            IsFinishingGame = ReadBool(element, "isFinishingGame"),
            NoteJudgeWidth = ReadF32(element, "noteJudgeWidth"),
            NoteVisualWidth = ReadF32(element, "noteVisualWidth"),
            LaneCount = ReadInt(element, "laneCount"),
            KeyboardMode = ReadBool(element, "keyboardMode"),
            ViewportWidth = ReadF32(element, "viewportWidth"),
            ViewportHeight = ReadF32(element, "viewportHeight"),
            JudgeLineY = ReadF32(element, "judgeLineY"),
            BlockHalfHeight = ReadF32(element, "blockHalfHeight"),
            SlideHalfHeight = ReadF32(element, "slideHalfHeight"),
            LongHeadHalfHeight = ReadF32(element, "longHeadHalfHeight"),
            LongTailHalfHeight = ReadF32(element, "longTailHalfHeight"),
            LeadTimeMs = ReadF32(element, "leadTimeMs"),
            FallPreMs = ReadF32(element, "fallPreMs"),
            FallSpeed = ReadF32(element, "fallSpeed"),
            AfterSpeedInv = ReadF32(element, "afterSpeedInv"),
            FallDistance = ReadF32(element, "fallDistance"),
            LongConnectCenter = ReadBool(element, "longConnectCenter"),
            LaneCenters = ReadF32Array(element, "laneCenters"),
            BeforeCurveLut = ReadF32Array(element, "beforeCurveLut"),
            AfterCurveLut = ReadF32Array(element, "afterCurveLut"),
        };
    }

    private static void WriteClaim(Utf8JsonWriter writer, ReplayClaim claim)
    {
        writer.WriteStartObject();
        writer.WriteNumber("totalScore", claim.TotalScore);
        writer.WriteNumber("maxCombo", claim.MaxCombo);
        WriteF64(writer, "accuracy", claim.Accuracy);
        WriteF64(writer, "pp", claim.Pp);
        writer.WriteString("rank", claim.Rank);
        writer.WriteNumber("perfect", claim.Perfect);
        writer.WriteNumber("great", claim.Great);
        writer.WriteNumber("good", claim.Good);
        writer.WriteNumber("bad", claim.Bad);
        writer.WriteNumber("miss", claim.Miss);
        writer.WriteNumber("early", claim.Early);
        writer.WriteNumber("late", claim.Late);
        writer.WriteNumber("totalNotes", claim.TotalNotes);
        writer.WriteBoolean("cleared", claim.Cleared);
        WriteF64(writer, "playDurationMs", claim.PlayDurationMs);
        writer.WriteEndObject();
    }

    private static ReplayClaim ReadClaim(JsonElement element)
    {
        RequireKind(element, JsonValueKind.Object, "claim");
        return new ReplayClaim
        {
            TotalScore = ReadInt(element, "totalScore"),
            MaxCombo = ReadInt(element, "maxCombo"),
            Accuracy = ReadF64(element, "accuracy"),
            Pp = ReadF64(element, "pp"),
            Rank = ReadString(element, "rank"),
            Perfect = ReadInt(element, "perfect"),
            Great = ReadInt(element, "great"),
            Good = ReadInt(element, "good"),
            Bad = ReadInt(element, "bad"),
            Miss = ReadInt(element, "miss"),
            Early = ReadInt(element, "early"),
            Late = ReadInt(element, "late"),
            TotalNotes = ReadInt(element, "totalNotes"),
            Cleared = ReadBool(element, "cleared"),
            PlayDurationMs = ReadF64(element, "playDurationMs"),
        };
    }

    private static ReplayPlatformInfo ReadPlatform(JsonElement element)
    {
        RequireKind(element, JsonValueKind.Object, "platform");
        return new ReplayPlatformInfo
        {
            Os = ReadString(element, "os"),
            Arch = ReadString(element, "arch"),
            Engine = ReadString(element, "engine"),
        };
    }

    private static ReplayClientSelfCheck ReadSelfCheck(JsonElement element)
    {
        RequireKind(element, JsonValueKind.Object, "clientSelfCheck");
        var diffs = RequireProperty(element, "diffs");
        RequireKind(diffs, JsonValueKind.Array, "clientSelfCheck.diffs");
        var values = new string[diffs.GetArrayLength()];
        var index = 0;
        foreach (var item in diffs.EnumerateArray())
        {
            RequireKind(item, JsonValueKind.String, "clientSelfCheck.diffs[]");
            values[index++] = item.GetString() ?? string.Empty;
        }
        return new ReplayClientSelfCheck
        {
            Ok = ReadBool(element, "ok"),
            Diffs = values,
        };
    }

    private static void WriteF32(Utf8JsonWriter writer, string name, float value)
        => writer.WriteString(name, F32Hex(value));

    private static void WriteF64(Utf8JsonWriter writer, string name, double value)
        => writer.WriteString(name, F64Hex(value));

    private static void WriteF32Array(Utf8JsonWriter writer, string name, float[] values)
    {
        writer.WritePropertyName(name);
        writer.WriteStartArray();
        foreach (var value in values)
        {
            writer.WriteStringValue(F32Hex(value));
        }
        writer.WriteEndArray();
    }

    private static string F32Hex(float value)
        => "0x" + BitConverter.SingleToUInt32Bits(value).ToString("x8", CultureInfo.InvariantCulture);

    private static string F64Hex(double value)
        => "0x" + BitConverter.DoubleToUInt64Bits(value).ToString("x16", CultureInfo.InvariantCulture);

    private static float ReadF32(JsonElement parent, string name)
        => ParseF32(ReadString(parent, name), name);

    private static float ReadOptionalF32(JsonElement parent, string name, float fallback)
    {
        if (!parent.TryGetProperty(name, out var property)) return fallback;
        if (property.ValueKind != JsonValueKind.String)
            throw new InvalidDataException($"{name} must be a 32-bit hex bit pattern");
        return ParseF32(property.GetString() ?? string.Empty, name);
    }

    private static float ParseF32(string raw, string name)
    {
        if (raw.Length != 10 || !raw.StartsWith("0x", StringComparison.Ordinal))
        {
            throw new InvalidDataException($"{name} must be a 32-bit hex bit pattern");
        }
        var bits = uint.Parse(raw.AsSpan(2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
        return BitConverter.UInt32BitsToSingle(bits);
    }

    private static double ReadF64(JsonElement parent, string name)
    {
        var raw = ReadString(parent, name);
        if (raw.Length != 18 || !raw.StartsWith("0x", StringComparison.Ordinal))
        {
            throw new InvalidDataException($"{name} must be a 64-bit hex bit pattern");
        }
        var bits = ulong.Parse(raw.AsSpan(2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
        return BitConverter.UInt64BitsToDouble(bits);
    }

    private static float[] ReadF32Array(JsonElement parent, string name)
    {
        var array = RequireProperty(parent, name);
        RequireKind(array, JsonValueKind.Array, name);
        var result = new float[array.GetArrayLength()];
        var index = 0;
        foreach (var item in array.EnumerateArray())
        {
            RequireKind(item, JsonValueKind.String, name + "[]");
            var raw = item.GetString() ?? string.Empty;
            if (raw.Length != 10 || !raw.StartsWith("0x", StringComparison.Ordinal))
            {
                throw new InvalidDataException($"{name}[] must contain 32-bit hex bit patterns");
            }
            var bits = uint.Parse(raw.AsSpan(2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
            result[index++] = BitConverter.UInt32BitsToSingle(bits);
        }
        return result;
    }

    private static int[] ReadIntArray(JsonElement parent, string name)
    {
        var array = RequireProperty(parent, name);
        RequireKind(array, JsonValueKind.Array, name);
        var result = new int[array.GetArrayLength()];
        var index = 0;
        foreach (var item in array.EnumerateArray())
        {
            RequireKind(item, JsonValueKind.Number, name + "[]");
            result[index++] = item.GetInt32();
        }
        return result;
    }

    private static JsonElement RequireProperty(JsonElement parent, string name)
    {
        RequireKind(parent, JsonValueKind.Object, "object");
        if (!parent.TryGetProperty(name, out var value))
        {
            throw new InvalidDataException($"missing required property: {name}");
        }
        return value;
    }

    private static int ReadInt(JsonElement parent, string name)
    {
        var value = RequireProperty(parent, name);
        RequireKind(value, JsonValueKind.Number, name);
        if (!value.TryGetInt32(out var result))
        {
            throw new InvalidDataException($"{name} is outside Int32 range");
        }
        return result;
    }

    private static bool ReadBool(JsonElement parent, string name)
    {
        var value = RequireProperty(parent, name);
        if (value.ValueKind != JsonValueKind.True && value.ValueKind != JsonValueKind.False)
        {
            throw new InvalidDataException($"{name} must be a boolean");
        }
        return value.GetBoolean();
    }

    private static string ReadString(JsonElement parent, string name)
    {
        var value = RequireProperty(parent, name);
        RequireKind(value, JsonValueKind.String, name);
        return value.GetString() ?? string.Empty;
    }

    private static JsonElement RequireKind(JsonElement element, JsonValueKind kind, string description)
    {
        if (element.ValueKind != kind)
        {
            throw new InvalidDataException($"{description} must be {kind}");
        }
        return element;
    }
}
