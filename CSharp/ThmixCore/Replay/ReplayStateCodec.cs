using System;

namespace Thmix.Core.Replay;

/// <summary>STATE 事件使用的完整 judge 快照编解码。</summary>
public static class ReplayStateCodec
{
    public static string Serialize(ReplayJudgeConfig judge)
        => ReplayJson.SerializeJudgeState(judge);

    public static ReplayJudgeConfig Deserialize(string json)
        => ReplayJson.ParseJudgeState(json);
}
