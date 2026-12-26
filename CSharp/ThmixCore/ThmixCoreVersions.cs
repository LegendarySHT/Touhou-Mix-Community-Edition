namespace Thmix.Core;

/// <summary>
/// 回放校验协议与共享算法版本。任何会改变生成、判定或计分结果的提交都必须递增对应版本，
/// 并在回放头和服务端支持表中登记；未登记的版本只能判为 unsupported，不能判为 mismatch。
/// </summary>
public static class ThmixCoreVersions
{
    public const int ReplaySchema = 1;
    public const int Generator = 1;
    public const int Judge = 1;
    public const int Score = 1;
}
