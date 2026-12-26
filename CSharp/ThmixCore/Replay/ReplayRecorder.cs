using System;

namespace Thmix.Core.Replay;

/// <summary>
/// 内存中的 Replay v1 录制会话。只接收已经发生的帧时钟、输入与完整状态快照，
/// 不读取 Godot 状态；Abort 后不能继续追加或编码。
/// </summary>
public sealed class ReplayRecorder
{
    private bool _active;
    private bool _aborted;
    private bool _finished;

    public ReplayRecording Recording { get; private set; } = new();
    public bool IsActive => _active;
    public bool IsAborted => _aborted;
    public bool IsFinished => _finished;

    public void Begin(ReplayHeader header)
    {
        ArgumentNullException.ThrowIfNull(header);
        Recording = new ReplayRecording { Header = header };
        _active = true;
        _aborted = false;
        _finished = false;
    }

    public void Tick(double timeMs)
    {
        EnsureActive();
        Recording.Events.Add(ReplayEvent.Tick(timeMs));
    }

    public void Key(int tokenId, short lane, bool down)
    {
        EnsureActive();
        Recording.Events.Add(ReplayEvent.Key(tokenId, lane, down));
    }

    public void Touch(int touchId, float x, float y, ReplayTouchPhase phase)
    {
        EnsureActive();
        Recording.Events.Add(ReplayEvent.TouchInput(touchId, x, y, phase));
    }

    public void State(string stateJson)
    {
        EnsureActive();
        ArgumentException.ThrowIfNullOrEmpty(stateJson);
        _ = ReplayStateCodec.Deserialize(stateJson);
        Recording.Events.Add(ReplayEvent.State(stateJson));
    }

    public void SetClaim(ReplayClaim claim)
    {
        EnsureActive();
        ArgumentNullException.ThrowIfNull(claim);
        Recording.Header.Claim = claim;
    }

    public void SetFingerprints(string chartFingerprint, string configFingerprint)
    {
        EnsureActive();
        Recording.Header.ChartFingerprint = chartFingerprint;
        Recording.Header.ConfigFingerprint = configFingerprint;
    }

    public void SetSelfCheck(ReplayClientSelfCheck selfCheck)
    {
        EnsureActive();
        ArgumentNullException.ThrowIfNull(selfCheck);
        Recording.Header.ClientSelfCheck = selfCheck;
    }

    public byte[] Finish()
    {
        EnsureActive();
        _active = false;
        _finished = true;
        return ReplayCodec.Encode(Recording);
    }

    public void Abort()
    {
        _active = false;
        _aborted = true;
        Recording = new ReplayRecording();
    }

    private void EnsureActive()
    {
        if (_aborted)
        {
            throw new InvalidOperationException("replay recording was aborted");
        }
        if (_finished)
        {
            throw new InvalidOperationException("replay recording is already finished");
        }
        if (!_active)
        {
            throw new InvalidOperationException("replay recording has not started");
        }
    }
}
