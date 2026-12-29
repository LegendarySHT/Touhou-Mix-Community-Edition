using Godot;
using MeltySynth;
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using TouhouMix.Midi;

/// <summary>
/// Meltysynth MIDI 播放器后端
/// 提供与 GDScript 后端一致的 API
/// </summary>
public partial class MeltySynthPlayer : Node
{
	// 可见性: internal 以便 partial 文件 (MeltySynthPlayer.MiniaudioBridge.cs) 中的
	// MiniaudioAudioOutputBridge 实现此接口
	internal interface IAudioOutputBridge
	{
		bool Initialize(Node owner, StringName bus, int sampleRate);
		void SetBus(StringName bus);
		void Play();
		void Stop();
		void Update();
		bool IsPlaying { get; }
		/// <summary>最近一次 Play() 是否因 ma_bridge_start 失败（设备/流已失效，需整桥重建）</summary>
		bool AudioStartFailed { get; }
		void MarkCallbackStalled();
		/// <summary>探测设备是否可起播；探测后立即关流，不改变播放状态。</summary>
		bool ProbeDeviceStart();
		object SyncRoot { get; }
		void SetSynthesizers(MidiFileSequencer sequencer, Synthesizer autoSynth, Synthesizer manualSynth, bool useSeparateSynth);
		void SetVolume(float volumeLinear);
		void EnqueueNoteOn(int virtualId, int pitch, int velocity);
		void EnqueueNoteOff(int virtualId, int pitch);
		void Dispose();
		/// <summary>设置 post-seek 后需要静音渲染丢弃的帧数 (用于消耗 seek 瞬态).</summary>
		int PostSeekSilenceFrames { get; set; }
		/// <summary>获取当前音频输出延迟(毫秒), 包含设备内部延迟 + RingBuffer 延迟.</summary>
		float GetLatencyMs();
		bool LoadVocalFile(string path);
		void UnloadVocal();
		void PlayVocal();
		void PauseVocal();
		void ResumeVocal();
		void StopVocal();
		bool SeekVocal(double positionMs);
		void SetVocalVolume(float volumeLinear);
		double GetVocalPositionMs();
		double GetVocalLengthMs();
		bool IsVocalPlaying();
		bool IsVocalFinished();
		uint GetVocalUnderrunCount();
	}
	[Signal]
	public delegate void finishedEventHandler();

	[Signal]
	public delegate void vocal_finishedEventHandler();

	[Signal]
	public delegate void soundfont_changedEventHandler(string soundfont_path);

	public int max_polyphony = 96;
	private float _volume_db = -20.0f;
	private string _soundfont = "";
	// 【跨线程】_file 由主线程（set_file / 前台换曲）与后台换曲线程（LoadMidiFile 前赋值）写入，
	// 且 get_file / apply_chart_audio_config 会从两侧读。字符串引用写入本身是原子的，
	// volatile 只是补齐可见性（否则后台写的新值可能长时间不被主线程观察到）。
	private volatile string _file = "";
	// 【跨线程】playing 是传输真值，主线程（play/pause/stop）与后台换曲线程都会写，UI 与
	// 曲终判定会读。非 volatile 时 JIT 可能把读结果留在寄存器里，导致"后台换曲后前台仍以为没在播"。
	public volatile bool playing = false;
	private StringName _bus = new StringName("Master");

	// 用户为 (track, channel) 指定的乐器覆盖（TrackView 改音色）。
	// 【线程模型】存**托管**容器而非 Godot.Collections.Dictionary：熄屏后台的换曲线程会在
	// 非主线程走 LoadMidiFile → 清空这份表，而 Godot 容器跨线程写会与冻结的主线程抢引擎锁。
	// 面向 GDScript 的读取（get_track_channel_instrument）在主线程按需包装成 Godot 字典。
	private readonly ConcurrentDictionary<int, ConcurrentDictionary<int, (int bank, int program)>> _trackChannelInstruments = new();

	// 【跨线程】主线程创建/重建（含 _ExitTree 置 null），后台换曲线程读它以重置回绕基准
	// （LoadMidiFile 里的 ResetEndOfSequence —— 少了它新曲起点会被回调误判为"又回绕一次"，
	// 表现是连续切歌）。引用写入原子，volatile 补可见性：陈旧 null 会静默跳过那次重置。
	private volatile IAudioOutputBridge _audioOutput;

	private Synthesizer _synth;
	private MidiFileSequencer _sequencer;
	// 【跨线程】_midiFile 由后台换曲线程在 LoadMidiFile 里替换，主线程 get_duration_ms /
	// get_position_ms / PushMediaState 会读。引用写入原子，volatile 补可见性。
	private volatile MidiFile _midiFile;
	private string _midiFilePath = "";
	// 保护 _midiFile 与 _midiFilePath 成对修改，避免并发加载时路径与解析结果串错
	private readonly object _midiCacheLock = new();
	// 内置 res:// MIDI 字节的主线程预取缓存（key = res:// 路径）；后台换曲线程只能读这份托管字节
	private readonly object _resMidiBytesLock = new();
	private readonly Dictionary<string, byte[]> _resMidiBytesCache = new();
	private const int ResMidiBytesCacheMax = 4;
	private SoundFont _soundFont;

	private bool TryGetCachedResMidiBytes(string path, out byte[] bytes)
	{
		lock (_resMidiBytesLock)
		{
			return _resMidiBytesCache.TryGetValue(path, out bytes);
		}
	}

	private void StoreResMidiBytes(string path, byte[] bytes)
	{
		lock (_resMidiBytesLock)
		{
			if (_resMidiBytesCache.Count >= ResMidiBytesCacheMax)
			{
				_resMidiBytesCache.Clear();
			}
			_resMidiBytesCache[path] = bytes;
		}
	}

	private int _sampleRate;
	/// <summary>设备原生率模式下探测到的设备实际采样率（0 = 尚未探测）。
	/// 一旦探测到就沿用，避免每次重建都退回 AudioServer mix rate 而误判采样率变化。</summary>
	private int _detectedDeviceSampleRate;
	// 线程模型说明（TMX-005）：
	// - 下列标量字段（_volumeLinear/_sequencerStarted/_pendingSeekMs/_lastPositionMs/
	//   _hasEnteredTimeline/_judgeAnchorMs/_judgeAnchorTicks/_judgeAnchorValid/_lastRenderedRefMs 等）
	//   均仅由主线程读写；音频线程在 MiniaudioBridge 内有自己的
	//   _volumeLinear/_playing 副本并通过 _synthLock 保护合成器引用交换，不直接访问本类标量字段，
	//   因此无需 volatile（double 也无法标记 volatile）。
	// - 真正跨线程共享的是下方字典：音频回调 handler 链（OnSendMessage）读写 vs 主线程
	//   set_track_channel_* 写入，全部改为 ConcurrentDictionary；
	//   _manualFilterRegistry 采用"不可变快照 + volatile 引用交换"（播放中禁止重建）。
	private float _volumeLinear = 1.0f;
	private bool _sequencerStarted = false;  // 追踪 sequencer 是否已启动
	/// <summary>audio_device_lost 的 reason 取值：音频钟停摆且未到曲终 → 设备失效。
	/// 与设计方案里的 PlaybackInterruptReason.DeviceLost 对应（暂用常量，待该 enum 正式引入后替换）。</summary>
	public const int DEVICE_LOST_REASON_DEVICE_LOST = 2;

	/// <summary>预卷在"音符下落时长"之外额外留的余量（毫秒）。</summary>
	public const double PrerollMarginMs = 1000.0;

	/// <summary>消费方（FlowArea）解析音符配置后推来的"音符生成提前量"（= 下落窗口时长）。
	/// 见 get_pre_roll_duration_ms 的说明。</summary>
	private double _noteGenerationLeadMs = 0.0;

	/// <summary>
	/// 开局预卷时长（毫秒，正值表示"提前量"）。
	///
	/// 【为什么计算收在这里】预卷时长是**播放时序知识**，原先有两条独立读数：
	/// PlayView 用 `ConfigManager.get_float("note_fall_time")` 算
	/// `-(1000 + fall*1000)`；FlowArea 又把同一个配置读一遍、按
	/// `max(1.0, fall*1000)` 算出音符生成提前量。两条规则并不等价（前者恒加 1s 余量、
	/// 后者有 1s 下限），默认配置（0.7s）下恰好都不显形，一旦 note_fall_time > 1.0
	/// 就会分叉 —— 生成窗口与预卷不一致时，第一批音符会"生成即过线"。
	///
	/// 现在以**消费方实际使用的生成窗口**为准（`set_note_generation_lead_ms` 推入），
	/// 预卷 = 生成窗口 + 余量，两者错配在结构上不可能发生。
	/// 消费方尚未推送时退回 1.5s 下落时长（与历史默认一致）。
	/// </summary>
	public double get_pre_roll_duration_ms()
	{
		double fallMs = _noteGenerationLeadMs > 0.0 ? _noteGenerationLeadMs : 1500.0;
		return PrerollMarginMs + fallMs;
	}

	/// <summary>消费方（FlowArea）解析完音符配置后，把实际使用的"生成提前量"（= 下落窗口时长，
	/// 毫秒）推来。传 &lt;= 0 表示清除。见 get_pre_roll_duration_ms。</summary>
	public void set_note_generation_lead_ms(double ms) => _noteGenerationLeadMs = ms;

	private double _pendingSeekMs = double.NaN;  // 待处理的 seek 位置（NaN 表示无待处理的 seek）
	// 起播对齐时人声与 MIDI 位置的容许偏差。两者由同一次起播驱动、共享同一个输出缓冲，
	// 正常差值在缓冲时长量级；超过它才说明人声真的没跟上。
	private const double StartupAlignToleranceMs = 60.0;
	private double _lastPositionMs = 0.0;  // 最后已知播放位置（暂停/seek 后保持，供 get_position_ms 读取）
	// 暂停时判定钟锚点的原始位置（未扣设备延迟）与对应净位置；resume() 按原始位置重锚，
	// 避免把 get_position_ms() 已扣过输出延迟的净位置再扣一次导致恢复瞬间回跳。
	private double _pausedRawPositionMs = 0.0;
	private double _pausedNetPositionMs = 0.0;
	// 暂停时缓存的设备输出延迟（毫秒）：设备停掉后 IsPlaying 为 false，暂停中变速/seek/桥重建仍按它补偿
	private double _pausedLatencyMs = 0.0;
	// 播放中变速时输出延迟补偿的过渡区间：旧倍速补偿 → 新倍速补偿，时长约一个设备延迟
	private double _speedLatencyCompFromMs = 0.0;
	private double _speedLatencyCompToMs = 0.0;
	private long _speedLatencyCompTicks = 0;
	private double _speedLatencyCompDurationMs = 0.0;
	private int _seekPositionHoldFrames = 0;  // seek 后短暂保持目标位置，避免渲染钟未更新瞬回 0
	// 本会话是否已进入时间轴：起播成功、正数 seek、整桥重建按正数位置恢复均置位；
	// stop/曲终/换曲/soundfont 重载复位。供快照区分 Preparing（未起播）与 Stopped。
	// 【历史】预卷去负化（2026-10）前本字段名为 _hasSkippedPreroolEvents，置位点是
	// "预卷越零"；现在预卷倒计时移到 UI 侧（PlayView 主线程 delta 累加），C# 不再有
	// 负时间轴，置位点随之搬到起播路径。
	private bool _hasEnteredTimeline = false;

	// ============ 判定钟：墙钟锚点推进 + 音频参考慢速校准 ============
	// 判定位置 = 锚点位置 + 墙钟流逝 × Speed − 设备延迟；锚点在 play/seek/pause/resume/
	// stop/loop 回绕等边界重设。与音频回调解耦后，回调被延迟调度时判定位置仍连续推进，
	// 消除"点了没判定 / 判定滞后"（旧实现的外推上限一旦封顶就会冻结判定）。
	// 注意：人声同步走 get_raw_position_ms()（音频回调钟），不使用本钟。
	private double _judgeAnchorMs = 0.0;      // 锚点位置（毫秒，未扣设备延迟）
	private long _judgeAnchorTicks = 0;       // 锚点对应的墙钟时间戳
	private bool _judgeAnchorValid = false;   // 锚点是否有效（play/seek/暂停/停止后失效，下次读取重建）
	private double _lastRenderedRefMs = 0.0;  // 上次读到的音频渲染钟，用于识别 loop 回绕
	// seek 目标位置：重锚判定钟时优先用它，而不是等音频渲染钟追上。
	// 否则拖动进度条后渲染钟仍是旧位置，墙钟从旧值起算导致进度条复位到错误位置。
	private double _seekAnchorMs = double.NaN;
	private const double JudgeCalibrationDeadbandMs = 25.0;  // 音频参考误差超过此值视为真实欠载，不做校准
	private const double JudgeSlewGain = 0.02;               // 每次读取吸收的误差比例（慢速校准，避免跳变）
	private const double JudgeWrapBackwardEpsilonMs = 1.0;   // 渲染钟回跳超过此值视为 loop 回绕
	private readonly ConcurrentDictionary<int, float> _virtualChannelVolumes = new ConcurrentDictionary<int, float>();
	private readonly ConcurrentDictionary<int, (int bank, int program)> _virtualChannelInstruments = new ConcurrentDictionary<int, (int bank, int program)>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelCurrentBank = new ConcurrentDictionary<int, int>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelCurrentProgram = new ConcurrentDictionary<int, int>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelCc7 = new ConcurrentDictionary<int, int>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelCc11 = new ConcurrentDictionary<int, int>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelCc10 = new ConcurrentDictionary<int, int>();
	private readonly ConcurrentDictionary<int, int> _virtualChannelPitchBend = new ConcurrentDictionary<int, int>();

	private readonly ManualNoteFilterRegistry _manualFilterRegistry = new ManualNoteFilterRegistry();
	private readonly ConcurrentDictionary<int, byte> _mutedVirtualChannels = new ConcurrentDictionary<int, byte>();
	private bool _vocalFinishedSignaled = false;
	/// <summary>
	/// 用户在本曲里显式关掉了人声（TrackView 的人声开关）。
	/// 旧实现把这件事记在 `MidiData.vocal_enabled` 上，`_sync_vocal_with_midi` 顶部每次都会检查
	/// `current_midi_data.vocal_enabled`，因此"关掉之后不会被自动同步又拉起来"。
	/// 播放侧现在读不到显示侧的 MidiData，改由调用方显式告知（set_vocal_enabled_runtime），
	/// 并在换曲/stop 时复位（人声开关是 per-MIDI 的，不该跨曲沿用）。
	/// volatile：主线程写（UI），音频回调侧的显示读取在主线程同步循环里。
	/// </summary>
	private bool _vocalDisabledByUserStorage = false;
	// 用户显式人声开关；外部 set_vocal_enabled_runtime 写入时同步记录，供倍速结束还原。
	private bool _vocalDisabledByUser
	{
		get => Volatile.Read(ref _vocalDisabledByUserStorage);
		set
		{
			if (_vocalMutedBySpeed)
			{
				// 倍速静音期间记录外部开关，仍保持人声关闭
				_vocalDisabledBeforeSpeed = value;
				Volatile.Write(ref _vocalDisabledByUserStorage, true);
			}
			else
			{
				Volatile.Write(ref _vocalDisabledByUserStorage, value);
			}
			UpdateVocalPlaybackSuppressed();
		}
	}
	// 播放倍速（1.0 为原速）；set_playback_speed 钳制后写入 _sequencer.Speed。
	private double _playbackSpeed = 1.0;
	private const double MinPlaybackSpeed = 0.25;
	private const double MaxPlaybackSpeed = 4.0;
	// 倍速期间暂存的人声开关状态与静音标记，恢复原速后还原。
	private volatile bool _vocalMutedBySpeed = false;
	private volatile bool _vocalDisabledBeforeSpeed = false;
	private string _loadedVocalFilePath = "";
	private float _vocalVolumeLinear = 1.0f;

	// ============ 选项 A：独立合成器用于低延迟手动音符 ============
	private Synthesizer _manualSynth;      // 专用于手动触发的音符
	private Synthesizer _autoSynth;        // 原有：用于MIDI自动播放（就是 _synth）
	private bool _useSeparateSynthForManual = true;  // 启用独立合成器

	// 音频 period 固定为低延迟档（256×2），不随页面切换。
	private const int GameplayPeriodFrames = 256;
	private const int GameplayPeriodCount = 2;
	// Android 蓝牙输出使用更宽的缓冲：蓝牙链路回调调度抖动大，低延迟档 256×2 容易欠载，
	// 在系统时钟模式下会表现为听感卡顿或内容突然前跳
	private const int BluetoothPeriodFrames = 1024;
	private const int BluetoothPeriodCount = 4;
	private bool _androidBluetoothOutput = false;
	private bool _preferNativeSequencerSeek = true;

	// 系统时钟模式请求状态（配置来源 Playback/use_system_stopwatch）。
	// sequencer 在 soundfont / 采样率重建时会重新创建，创建点按本字段恢复模式，避免被静默重置为关闭。
	private bool _systemClockRequested = false;

	// 当前请求与已创建设备使用的 period 帧数
	private int _desiredBufferFrames = GameplayPeriodFrames;
	private int _desiredPeriodCount = GameplayPeriodCount;
	private int _activeAudioPeriodFrames = 0;

	// 跟踪已应用通道状态到手动合成器的虚拟通道，避免每次触发音符重复设置
	private readonly ConcurrentDictionary<int, byte> _channelStateAppliedToManual = new ConcurrentDictionary<int, byte>();

	// ============ OnSendMessage 拦截器管道 ============
	private MessageHandlerContext _messageContext;
	// 管道只构建一次，但用 volatile 引用交换保证音频线程迭代的是一致快照
	private volatile IReadOnlyList<IMidiMessageHandler> _handlers = Array.Empty<IMidiMessageHandler>();

	// ============ 后台线程加载 SoundFont（避免启动期 3-5s 解析阻塞主线程）============
	// 解析与合成器/序列器创建在 worker 线程完成（纯 C#，不碰 Godot/音频桥），
	// 主线程在 _Process 里 FinalizeSoundfontLoad 完成合成器引用与音频桥绑定（必须主线程）。
	private Thread _sfLoadThread = null;
	private readonly object _sfLock = new object();
	private volatile bool _sfParseDone = false;
	private bool _sfFinalized = false;
	// 最近一次后台加载是否失败（仅主线程读写）：失败后停止 _Process 空转，并允许同一音源重新下发触发重试
	private bool _sfLoadFailed = false;
	private SoundFont _sfPendingSoundFont;
	private Synthesizer _sfPendingAuto;
	private Synthesizer _sfPendingManual;
	private MidiFileSequencer _sfPendingSeq;
	private MessageHandlerContext _sfPendingMsgCtx;
	private List<IMidiMessageHandler> _sfPendingHandlers;
	// 音源后台加载完成前若已调用 play()/load_midi，记录意图待 FinalizeSoundfontLoad 补启动
	private bool _pendingPlayAfterLoad = false;

	// 当前在响音符集合（自动音符，经序列器管道产生）：暂停时记录、续播时重发以延续长音。
	// 键为 (virtualChannel, key)，值为 velocity。手动音符走 _manualSynth 不经过管道，不纳入。
	private readonly object _activeNotesLock = new object();
	private readonly Dictionary<(int, int), int> _activeNotes = new Dictionary<(int, int), int>();
	// 暂停时记录：是否需要在续播时重发在响音符，以及当时的音源代际
	private bool _restoreHeldNotes = false;
	private int _pausedSoundfontGen = 0;
	// 每次音源重建(finalize)自增；用于判断续播时音源是否与暂停时同一实例
	private int _soundfontGeneration = 0;

	private void RequestAudioOutputPlay()
	{
		if (_audioOutput == null) return;
		if (!_audioOutput.IsPlaying)
			_audioOutput.Play();
	}

	private void PrepareAudioOutputForPlaybackStart()
	{
		EnsureAudioInitialized();
	}

	// 【并发修复】MidiFileSequencer/Synthesizer 非线程安全：音频回调在 _synthLock 内执行
	// _sequencer.Render()（遍历 voices），主线程的 seek/play/stop 会调用 synthesizer.Reset()/
	// ProcessMidiMessage() 修改同一集合，无锁并发导致数组越界并持续报错。
	// 所有对 sequencer/synthesizer 的写操作必须在此锁内执行，与回调渲染互斥。
	// 注意：ma_bridge_stop（等待回调完成）与 ma_bridge_start 都必须在锁外调用，避免死锁。
	private void WithSynthLock(Action action)
	{
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			lock (maBridge.SyncRoot)
			{
				action();
			}
		}
		else
		{
			// 无音频桥（无回调线程）时无需加锁
			action();
		}
	}


	private void EnsureAudioInitialized()
	{
		if (_audioOutput != null)
			return;

		// 【线程约束】音频桥必须在主线程创建：这里会调用 AudioServer.GetMixRate()/OS.GetName()
		// 等引擎 API，并绑定 Godot 节点。后台换曲线程理论上走不到（它要求 _audioOutput 已就绪），
		// 但 set_file()/resume() 都会顺路调用本方法，故显式挡一道：
		// 非主线程直接放弃创建，交由回前台后的主线程补上，绝不在后台碰引擎。
		if (!ThreadSafeLog.IsMainThread)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] EnsureAudioInitialized skipped on non-main thread (bridge stays null)");
			return;
		}

		// WASAPI 采样率策略 (借鉴 TouhouMix Unity 项目技巧, 仅 Windows 适用):
		// Realtek 驱动限制 WASAPI 共享模式 min period=480 帧.
		// - 480 帧 @ 48000Hz = 10ms (不达标)
		// - 480 帧 @ 96000Hz = 5ms  (达标 <10ms)
		// 提高采样率让同样帧数对应更短时间, 突破 Realtek 的 period 限制.
		// 如果设备原生支持 96000Hz, IAudioClient3 会用 96000Hz, period 降为 5ms.
		// 如果设备只支持 48000Hz, miniaudio 用内部重采样器做 96k→48k SRC.
		//
		// 【注意】96000Hz 技巧仅 Windows/WASAPI 需要. Android/iOS 的 AAudio/OpenSL
		// 后端本身就支持低延迟 (AAUDIO_CONTENT_TYPE_MEDIA, framesPerBurst 通常 192-240),
		// 无需高采样率技巧. 强制 96000Hz 会导致:
		//   - Android: AAudio 后端初始化失败 (noAutoConvertSRC 是 WASAPI 专用)
		//   - iOS: 类似不兼容
		// 【方向 1】Android 改为请求设备原生采样率 (cfg.SampleRate=0, 见下方 useDeviceNativeRate)，
		// 不再跟随 AudioServer.GetMixRate()；iOS 仍使用系统 mix rate。
		//
		// 环境变量 MINIAUDIO_SAMPLE_RATE 可覆盖默认采样率 (方便测试).
		// 独占模式必须用设备原生采样率 (通常 48000Hz), 不能强制 96000Hz.
		int oldSampleRate = _sampleRate;
		_sampleRate = (int)AudioServer.GetMixRate();  // 重新读取 (可能 44100)
		int targetRate = _sampleRate;  // 默认使用系统采样率		// 仅 Windows 需要高采样率技巧突破 WASAPI period 限制
		var envRate = System.Environment.GetEnvironmentVariable("MINIAUDIO_SAMPLE_RATE");
		int envRateVal = 0;
		if (!string.IsNullOrEmpty(envRate) && int.TryParse(envRate, out envRateVal) && envRateVal > 0)
		{
			targetRate = envRateVal;
		}

		// 【方向 1】Android 默认用设备原生采样率初始化 miniaudio：
		// 显式请求 AudioServer.GetMixRate()（默认 44100）会让 AAudio 走系统 SRC/非原生路径，
		// sampleRate=0 由系统选择原生采样率；设置 MINIAUDIO_NATIVE_SAMPLE_RATE=1 可在其他平台强制开启。
		bool useDeviceNativeRate = envRateVal <= 0 &&
			(OS.GetName() == "Android" ||
			 System.Environment.GetEnvironmentVariable("MINIAUDIO_NATIVE_SAMPLE_RATE") == "1");

		// 设备原生率模式下，_sampleRate 是"合成器当前实际采样率"，不是 AudioServer 的 mix rate。
		// 上面那行 `_sampleRate = AudioServer.GetMixRate()` 会把它重置回 44100，于是每次
		// EnsureAudioInitialized（含来电打断后的整桥重建）都会在下面误判"设备 48000 ≠ 合成器 44100"
		// 而重建合成器 + 重置 sequencer —— 这正是"挂断电话回来 MIDI 从头重播"的放大器。
		// 认得的设备率一旦探测到就不再变，直接沿用即可。
		if (useDeviceNativeRate && _detectedDeviceSampleRate > 0)
		{
			_sampleRate = _detectedDeviceSampleRate;
		}

		if (OS.GetName() == "Windows" && !useDeviceNativeRate)
		{
			// 独占模式必须用设备原生采样率 (通常 48000Hz), 共享模式用 96000Hz 突破 period 限制
			targetRate = (System.Environment.GetEnvironmentVariable("MINIAUDIO_EXCLUSIVE") == "1") ? 48000 : 96000;
		}
		if (_sampleRate != targetRate)
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] miniaudio: adjusting sample rate {_sampleRate} → {targetRate} " +
				$"({(OS.GetName() == "Windows" ? "high sample rate for lower latency" : "env override")})");
			_sampleRate = targetRate;
		}

		// 【关键修复】采样率变化时必须重建合成器, 否则合成器仍用旧采样率渲染.
		// 例: 合成器 44100Hz + 设备 96000Hz → 音高偏高 2.18x (尖锐声) + 序列器加速
		//     → 音符触发频率翻倍 → CPU 过载 → 大量 underrun.
		// _midiFile 对象独立于合成器, 重建后 play() 会用新 sequencer 重新加载它.
		// 原生采样率模式下跳过此处的提前重建：设备实际率在 Initialize 之后才可知，
		// 统一由"设备初始化后同步"块重建，避免先用旧率重建一次。
		if (_sampleRate != oldSampleRate && !useDeviceNativeRate && _autoSynth != null && !string.IsNullOrEmpty(_soundfont))
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] Sample rate changed {oldSampleRate}→{_sampleRate}, rebuilding synthesizers");
			LoadSoundfont(_soundfont);
		}

		var bridge = CreateAudioOutputBridge(useDeviceNativeRate);

		// 【关键】在 Initialize() 创建音频流之前先设置合成器引用
		// 否则 Initialize() 一触发 PCM 回调，合成器还来不及设置就会报 null 错误
		if (_sequencer != null && _autoSynth != null)
		{
			bridge.SetSynthesizers(_sequencer, _autoSynth, _manualSynth, _useSeparateSynthForManual);
			bridge.SetVolume(_volumeLinear);
		}

		if (!bridge.Initialize(this, _bus, _sampleRate))
		{
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] Failed to initialize audio bridge. MIDI playback will be silent.");
			return;
		}

		// 【方向 1】设备已按原生采样率初始化：回读实际率，并与合成器/序列器对齐。
		if (useDeviceNativeRate && bridge is MiniaudioAudioOutputBridge maBridge && maBridge.ActualSampleRate > 0)
		{
			// 记住设备实际率：下次重建直接沿用，不再退回 mix rate 误判（见函数开头的说明）
			_detectedDeviceSampleRate = (int)maBridge.ActualSampleRate;
			if (maBridge.ActualSampleRate != (uint)_sampleRate)
			{
				ThreadSafeLog.Print($"[MeltySynthPlayer] Device native sample rate: {maBridge.ActualSampleRate}Hz (synth was {_sampleRate}Hz), rebuilding synthesizers");
				_sampleRate = (int)maBridge.ActualSampleRate;
				if (_autoSynth != null && !string.IsNullOrEmpty(_soundfont))
				{
					LoadSoundfont(_soundfont);
				}
				// LoadSoundfont 内部绑定合成器时 _audioOutput 尚未赋值，这里须显式重新绑定到新桥
				maBridge.SetSynthesizers(_sequencer, _autoSynth, _manualSynth, _useSeparateSynthForManual);
				maBridge.SetVolume(_volumeLinear);
			}
		}

		_audioOutput = bridge;
		_activeAudioPeriodFrames = ResolveAudioPeriodFrames(OS.GetName());
		UpdateVocalPlaybackSuppressed();
		ThreadSafeLog.Print("[MeltySynthPlayer] Audio bridge initialized with synthesizers preset");
	}

	private int ResolveAudioPeriodFrames(string osName)
	{
		if (osName == "Windows")
		{
			return System.Environment.GetEnvironmentVariable("MINIAUDIO_EXCLUSIVE") == "1" ? 128 : 256;
		}
		if (osName == "Android")
		{
			return _desiredBufferFrames;
		}
		return Math.Min(_desiredBufferFrames, 256);
	}

	private IAudioOutputBridge CreateAudioOutputBridge(bool useDeviceNativeRate)
	{
		// 使用 miniaudio 后端: 优先低延迟, RingBuffer 容量 ×3
		var maBridge = new MiniaudioAudioOutputBridge(0);

		var osName = OS.GetName();

		if (osName == "Windows")
		{
			// WASAPI 共享模式 (默认): period 被强制为 480 (≈10ms), 设备延迟 ~15ms.
			// 可与 Godot AudioServer 共存, 无冲突.
			//
			// WASAPI 独占模式: period 可设到 128 (≈2.7ms), 设备延迟 ~4ms.
			// 但独占模式与 Godot AudioServer 冲突, 会导致:
			//   1. "Device was unplugged" 警告刷屏
			//   2. 独占模式虽然 period=128 成功, 但可能无声音 (设备端点被 invalidate)
			// 要启用独占模式, 必须设 Godot audio/driver/driver="Dummy".
			// 通过环境变量 MINIAUDIO_EXCLUSIVE=1 启用独占模式.
			maBridge.SetBackend(MiniaudioNative.Backend.Wasapi);
			bool useExclusive = System.Environment.GetEnvironmentVariable("MINIAUDIO_EXCLUSIVE") == "1";
			maBridge.SetWASAPIExclusive(useExclusive);
		}
		else if (osName == "Android")
		{
			maBridge.SetBackend(MiniaudioNative.Backend.Aaudio);
			maBridge.SetAAudioExclusive(true);
		}

		var maPeriod = (uint)ResolveAudioPeriodFrames(osName);

		if (useDeviceNativeRate)
		{
			maBridge.UseDeviceNativeSampleRate(true);
		}

		// _decodeFrames 初始设为 period, Initialize 后会根据 actualPeriod 上调
		maBridge.SetDecodeFrames((int)maPeriod);
		maBridge.SetPeriodSize(maPeriod, (uint)_desiredPeriodCount);

		ThreadSafeLog.Print($"[MeltySynthPlayer] Creating miniaudio bridge: decode={maPeriod}f, period=({maPeriod},{_desiredPeriodCount}), os={osName}, exclusive={(osName == "Windows" ? (System.Environment.GetEnvironmentVariable("MINIAUDIO_EXCLUSIVE") == "1" ? "yes" : "no") : "n/a")}");
		return maBridge;
	}

	private void RecreateAudioOutputBridge(bool resumeOutput = true)
	{
		if (_audioOutput == null)
		{
			EnsureAudioInitialized();
			return;
		}

		var wasPlaying = _audioOutput.IsPlaying;
		var wasVocalPlaying = _audioOutput.IsVocalPlaying();
		var vocalPositionMs = _audioOutput.GetVocalPositionMs();
		// MIDI 位置必须在 Dispose 之前取：重建会连带重建 sequencer（位置归 0），
		// 旧桥销毁后无法再读取位置。
		// 【必须用原始时间轴口径（get_raw_position_ms），不能用判定钟（get_position_ms）】
		// sequencer 活在"原始时间轴"上，而 get_position_ms() 已经扣掉了设备延迟
		// （- latencyMs）。拿判定钟去 seek sequencer = 位置恒定偏早一个设备延迟，
		// 每恢复一次就叠加一次，表现为"恢复后声音比画面前一点"这类极难查的同步偏差。
		// get_raw_position_ms() 才是 sequencer 的时间域，且同样处理了预卷负值与 pending seek。
		// 注意不要 Math.Max(0,...)：预卷是负值，钳掉会毁掉开局预卷。
		double preInterruptPositionMs;
		if (wasPlaying)
		{
			preInterruptPositionMs = get_raw_position_ms();
		}
		else if (_paused && _lastPositionMs == _pausedNetPositionMs)
		{
			// 暂停中重建：sequencer 需要的是原始位置，避免把净位置当原始位置导致恢复后偏移
			preInterruptPositionMs = _pausedRawPositionMs;
		}
		else if (playing && _judgeAnchorValid)
		{
			// 续播起播失败后重建：暂停态已清除，按刚建立的判定钟原始锚点恢复
			preInterruptPositionMs = _judgeAnchorMs;
		}
		else
		{
			preInterruptPositionMs = _lastPositionMs;
		}

		_audioOutput.Dispose();
		_audioOutput = null;
		_activeAudioPeriodFrames = 0;
		EnsureAudioInitialized();
		if (_audioOutput == null)
		{
			return;
		}
		UpdateVocalPlaybackSuppressed();

		if (_sequencer != null && _autoSynth != null)
		{
		// 【先恢复 MIDI 位置，再 SetSynthesizers】不能两件事反过来：
		// 打断恢复走的是"重建合成器"分支，那条路径自己会把 _sequencerStarted
		// 清掉。顺序错了的话刚 seek 好的位置会立刻被清成 0。
			RestoreSequencerPositionAfterBridgeRecreate(preInterruptPositionMs, playing || _paused || wasPlaying);
			_audioOutput.SetSynthesizers(_sequencer, _autoSynth, _manualSynth, _useSeparateSynthForManual);
			_audioOutput.SetVolume(_volumeLinear);
			// 重建 = 新的播放会话：清掉旧桥留下的回绕基准，避免渲染钟相对旧基准回跳
			// 被音频回调误判成"又回绕了一次"而触发非预期切歌
			if (_audioOutput is MiniaudioAudioOutputBridge maReset)
			{
				maReset.ResetEndOfSequence();
			}
		}

		var vocalRestored = false;
		if (!string.IsNullOrEmpty(_loadedVocalFilePath))
		{
			_audioOutput.SetVocalVolume(_vocalVolumeLinear);
			vocalRestored = _audioOutput.LoadVocalFile(_loadedVocalFilePath);
			if (vocalRestored)
			{
				if (_audioOutput.SeekVocal(Math.Max(0.0, vocalPositionMs)))
				{
					// 新桥上重新定位成功：清掉旧桥留下的"目标不可达"闩锁
					ClearVocalSeekSuspension();
				}
				_vocalFinishedSignaled = false;
				ThreadSafeLog.Print($"[MeltySynthPlayer] Vocal restored after audio bridge recreation: {vocalPositionMs:F1}ms");
			}
			else
			{
				ThreadSafeLog.PrintErr($"[MeltySynthPlayer] Failed to restore vocal after audio bridge recreation: {_loadedVocalFilePath}");
			}
		}

		if (resumeOutput && wasPlaying)
		{
			_audioOutput.Play();
		}
		if (resumeOutput && wasVocalPlaying && vocalRestored)
		{
			_audioOutput.PlayVocal();
		}
	}

	/// <summary>
	/// 整桥重建后把 sequencer 拉回打断前的位置（含预卷负值）。
	/// 新建的 sequencer 位置恒为 0，不恢复就等于"从头重播"。
	/// </summary>
	private void RestoreSequencerPositionAfterBridgeRecreate(double positionMs, bool activateSequencer = true)
	{
		if (_sequencer == null || _midiFile == null)
		{
			return;
		}
		WithSynthLock(() =>
		{
			if (activateSequencer)
			{
				if (!_sequencerStarted)
				{
					_sequencer.Play(_midiFile, false);
					_sequencerStarted = true;
					ApplySequencerSpeedLocked();
				}
				// Seek 内部会把负值/超长都钳进 [0, Length]；恢复位置由调用方保证非负
				if (positionMs > 0.0)
				{
					_sequencer.Seek(TimeSpan.FromMilliseconds(positionMs));
					_hasEnteredTimeline = true;
				}
			}
			ApplyInstrumentOverridesToSynth();
		});

		if (positionMs > 0.0)
		{
			if (_paused)
			{
				// 暂停中整桥重建：sequencer 原始位置已改为 positionMs，缓存净位置按设备延迟回算
				double pausedSpeed = _sequencer != null ? (double)_sequencer.Speed : 1.0;
				_pausedRawPositionMs = positionMs;
				_pausedNetPositionMs = Math.Max(0.0, positionMs - _pausedLatencyMs * pausedSpeed);
				_lastPositionMs = _pausedNetPositionMs;
			}
			else
			{
				_lastPositionMs = positionMs;
			}
			_speedLatencyCompDurationMs = 0.0;
			// 打断恢复后墙钟必须从新位置起算，否则锚点还停在打断前
			_seekAnchorMs = positionMs;
		}
		// 位置已被外部改动：作废锚点且不要留下会返回陈旧值的 hold 帧
		_seekPositionHoldFrames = 0;
		InvalidateJudgeClock();
		ThreadSafeLog.Print($"[MeltySynthPlayer] MIDI position restored after audio bridge recreation: {positionMs:F1}ms");
	}

	/// <summary>
	/// 【设备健康评估与恢复的唯一决策点】
	///
	/// 设计意图：**"要不要恢复音频设备、怎么恢复"只在这里判断**，上层（GDScript）不再参与。
	/// 唯一能看见设备状态的就是这里，所以判断也留在这里。
	///
	/// 恢复顺序刻意是"先便宜后昂贵"：
	///   1. 就地 Play() —— miniaudio 标准暂停/恢复（ma_device_start），大多数打断后设备仍然可用；
	///   2. 仅当确认流已失效（AudioStartFailed）才整桥重建（会重建合成器/sequencer，位置靠
	///      RestoreSequencerPositionAfterBridgeRecreate 还原）。
	///
	/// 【预卷期间必须让位】预卷时设备是"故意停着"的，由 _Process 跨零点统一起播。
	/// 此时启动设备会让回调在 sequencer 未运行时渲染全 0 帧 → 被判成 end-of-sequence → 假曲终。
	/// </summary>
	/// <param name="trigger">诊断用：谁触发的（focus_gain / app_resume / stall / endpoint_change）</param>
	/// <param name="notifyOnLost">检测到失效时是否补发 audio_device_lost</param>
	/// <param name="allowRecreate">是否允许整桥重建（重建较重，仅在主线程安全时机传 true）</param>
	/// <returns>true = 设备当前可用（本来就好，或已恢复）</returns>
	///
	public bool evaluate_audio_device_health(string trigger, bool notifyOnLost = true, bool allowRecreate = true)
	{
		if (_audioOutput == null)
		{
			// 桥都没建：这里不主动建（调用方语境各异），交给 EnsureAudioInitialized 的常规路径
			return false;
		}
		// 暂停期间只修设备，不恢复传输播放：pause() 会把 playing 置为 false，
		// 所以本分支必须早于 !playing 与 !_sequencerStarted 判定。
		// 设备重建后保持暂停态，修好发 audio_device_recovered 供上层决定何时继续。
		if (_paused)
		{
			return repair_audio_output_while_paused();
		}
		// 会话已装配但 sequencer 未起播（打歌预卷等待期 / 起播失败待重试）：
		// 设备与 sequencer 的起播由 UI 侧倒计时到期显式调 play() 负责，这里 hands off。
		// 预卷期启动设备会让回调渲染全 0 帧而被误判为曲终，故此处直接让位。
		if (!_sequencerStarted)
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] device health ({trigger}): sequencer not started yet, hands off");
			return false;
		}
		// 设备已在跑且上次启动没失败 → 健康
		if (_audioOutput.IsPlaying && !_audioOutput.AudioStartFailed)
		{
			return true;
		}
		// 传输没在播（曲终/停止）：设备该停着，不试着恢复
		if (!playing)
		{
			return _audioOutput.IsPlaying;
		}

		if (notifyOnLost)
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] device health ({trigger}): device not running while transport playing -> recovering");
			EmitSignal(SignalName.audio_device_lost, DEVICE_LOST_REASON_DEVICE_LOST);
			// 监听方可能已同步暂停本局；此时只修设备、不就地起播，否则两者状态打架
			if (_paused)
			{
				return repair_audio_output_while_paused();
			}
		}

		_audioOutput.Play();
		if (!_audioOutput.AudioStartFailed)
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] device health ({trigger}): resumed in place (no rebuild)");
			InvalidateJudgeClock();
			EmitSignal(SignalName.audio_device_recovered, false);
			return true;
		}

		if (!allowRecreate)
		{
			// 后台线程等不安全语境：只报告，重建留给主线程
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] device health ({trigger}): lost and cannot rebuild here");
			return false;
		}

		ThreadSafeLog.Print($"[MeltySynthPlayer] device health ({trigger}): in-place failed, rebuilding bridge");
		RecreateAudioOutputBridge();
		// 起播失败时旧桥 IsPlaying 为 false，RecreateAudioOutputBridge 据此不会拉起新桥；
		// 传输仍在播时必须补一次 Play，否则重建完成却依然无声。
		if (_audioOutput != null && playing && !_paused && !_audioOutput.IsPlaying)
		{
			_audioOutput.Play();
		}
		var ok = _audioOutput != null && _audioOutput.IsPlaying;
		if (ok)
		{
			InvalidateJudgeClock();
			EmitSignal(SignalName.audio_device_recovered, true);
		}
		else
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] device health ({trigger}): rebuild did not bring audio back");
		}
		return ok;
	}

	/// <summary>
	/// 中断后恢复音频输出（保留旧名供过渡期调用）：等价于设备健康评估。
	/// 【新代码请直接调 evaluate_audio_device_health】上层的焦点/回前台/停滞三条路径最终都应走它。
	/// </summary>
	public void resume_audio_output_in_place_or_recreate()
	{
		evaluate_audio_device_health("legacy_resume_call", notifyOnLost: false);
	}

	/// <summary>
	/// 通知播放器 Android 当前是否路由到蓝牙输出。蓝牙输出改用更宽缓冲（1024×4 ≈ 85ms），
	/// 避免小缓冲在蓝牙链路抖动时欠载；非安卓平台忽略。
	/// </summary>
	public void set_audio_output_bluetooth(bool bluetooth)
	{
		if (OS.GetName() != "Android")
		{
			return;
		}
		if (_androidBluetoothOutput == bluetooth)
		{
			return;
		}
		_androidBluetoothOutput = bluetooth;
		int targetFrames = bluetooth ? BluetoothPeriodFrames : GameplayPeriodFrames;
		int targetCount = bluetooth ? BluetoothPeriodCount : GameplayPeriodCount;
		if (_desiredBufferFrames == targetFrames && _desiredPeriodCount == targetCount)
		{
			return;
		}
		_desiredBufferFrames = targetFrames;
		_desiredPeriodCount = targetCount;
		ThreadSafeLog.Print($"[MeltySynthPlayer] Android Bluetooth output {(bluetooth ? "enabled" : "disabled")}: " +
			$"audio period set to {targetFrames}×{targetCount}");
		if (_audioOutput != null)
		{
			RecreateAudioOutputBridge();
		}
	}

	/// <summary>
	/// 设置音频缓冲区大小（帧）
	/// 注意：此设置需要重新初始化音频后端才能生效
	/// </summary>
	public void set_audio_buffer_frames(int frames)
	{
		// 对齐到 2 的幂，避免内部 DSP 块不对齐
		var aligned = 256;
		if (frames <= 256) aligned = 256;
		else if (frames <= 512) aligned = 512;
		else if (frames <= 1024) aligned = 1024;
		else aligned = 2048;
		
		// 检查缓冲区大小是否真的改变了
		if (_desiredBufferFrames == aligned &&
			(_audioOutput == null || _activeAudioPeriodFrames == ResolveAudioPeriodFrames(OS.GetName())))
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] Audio buffer frames already set to {aligned}, skipping reinitialization");
			return;
		}
		
		_desiredBufferFrames = aligned;
		ThreadSafeLog.Print($"[MeltySynthPlayer] Audio buffer frames: requested={frames}, aligned={aligned}");

		if (_audioOutput != null)
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] Recreating audio bridge with new buffer size: {aligned} frames");
			RecreateAudioOutputBridge();
		}
		else
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] Audio bridge not yet created, new buffer size will be applied on next initialization");
		}
	}

	/// <summary>
	/// 强制重建音频输出设备（跟随当前系统默认输出端点）。
	/// 用于输出设备切换（如用户连接/断开蓝牙耳机）后重新路由音频：
	/// WASAPI/AAudio 流绑定打开设备时的端点，需销毁重建才会跟随新的系统默认设备。
	/// 复用 set_audio_buffer_frames 已验证的重建流程（销毁旧桥→重新初始化→恢复播放）。
	/// </summary>
	public void recreate_audio_output()
	{
		// 独占模式绑定固定设备端点，重建后目标端点可能不可用（如蓝牙），跳过并告警
		if (System.Environment.GetEnvironmentVariable("MINIAUDIO_EXCLUSIVE") == "1")
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] recreate_audio_output skipped: WASAPI exclusive mode enabled");
			return;
		}
		// 尚未初始化则无需重建：下次初始化自然使用新的默认设备
		if (_audioOutput == null)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] recreate_audio_output: no audio output yet, nothing to rebuild");
			return;
		}

		ThreadSafeLog.Print("[MeltySynthPlayer] Recreating audio output device to follow system default endpoint");
		RecreateAudioOutputBridge();
	}

	/// <summary>
	/// 中断恢复：音频被系统打断（如来电/切后台）后，安卓 AAudio 被系统夺走音频焦点，
	/// 仅 ma_device_stop/start 无法重新申请到会话，必须整桥销毁重建才能恢复声音。
	/// </summary>
	public void recover_audio_output()
	{
		ThreadSafeLog.Print("[MeltySynthPlayer] Recreating audio output bridge for interruption recovery");
		recreate_audio_output();
	}

	/// <summary>
	/// 获取当前音频延迟 (毫秒).
	/// miniaudio 后端: 设备内部延迟 (ma_device_get_latency) + RingBuffer 延迟
	/// </summary>
	public float GetAudioLatencyMs()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			return maBridge.GetLatencyMs();
		}
		return 0f;
	}

	/// <summary>
	/// 获取音频延迟分解 (设备延迟 ms, RingBuffer 延迟 ms).
	/// 用于诊断延迟来源
	/// </summary>
	public Godot.Collections.Dictionary GetAudioLatencyBreakdown()
	{
		var result = new Godot.Collections.Dictionary();
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			var (deviceMs, ringMs) = maBridge.GetLatencyBreakdown();
			result["device_ms"] = deviceMs;
			result["ring_ms"] = ringMs;
			result["total_ms"] = deviceMs + ringMs;
			result["actual_period"] = (int)maBridge.ActualPeriod;
			result["actual_period_count"] = (int)maBridge.ActualPeriodCount;
			result["sample_rate"] = _sampleRate;
			result["actual_sample_rate"] = (int)maBridge.ActualSampleRate;
		}
		else
		{
			result["device_ms"] = 0f;
			result["ring_ms"] = 0f;
			result["total_ms"] = 0f;
			result["actual_period"] = 0;
			result["actual_period_count"] = 0;
			result["sample_rate"] = _sampleRate;
			result["actual_sample_rate"] = 0;
		}
		return result;
	}

	/// <summary>
	/// 获取音频调试诊断信息（慢回调统计 / 人声欠载 / 外推量），用于验证统一时钟架构。
	/// </summary>
	public Godot.Collections.Dictionary get_audio_debug_info()
	{
		var result = GetAudioLatencyBreakdown();
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			result["perf_total_callbacks"] = maBridge.PerfTotalCallbacks;
			result["perf_slow_callbacks"] = maBridge.PerfSlowCallbacks;
			result["perf_slow_ratio"] = maBridge.PerfSlowRatio;
			result["vocal_underrun_count"] = (int)maBridge.GetVocalUnderrunCount();
			result["vocal_underrun_frames"] = (long)maBridge.GetVocalUnderrunFrames();
			result["vocal_catchup_frames"] = (int)maBridge.GetVocalCatchupFrames();
			// 设备停顿（阻塞式 GC / 被系统抢占 / 路由切换）统计：人声弃帧追平按它触发
			result["device_stall_count"] = maBridge.StallCount;
			result["device_stall_last_ms"] = maBridge.LastStallMs;
			// 人声定位是否被挂起（目标越过人声末尾 / 解码器 seek 连续失败）
			result["vocal_seek_suspended"] = _vocalSeekSuspended;
			result["vocal_seek_fail_streak"] = maBridge.VocalSeekFailStreak;
			result["extrapolation_ms"] = maBridge.GetExtrapolationMs();
		}
		return result;
	}

	public override void _Ready()
	{
		// 登记主线程：之后非主线程的日志只入队，由 _Process 打出去（见 ThreadSafeLog）
		ThreadSafeLog.MarkMainThread();
		ThreadSafeLog.Print("[MeltySynthPlayer] _Ready() called");
		// 缓存 user:// / res:// 的原生前缀（引擎调用，只能主线程）：后台换曲线程据此
		// 自行换算绝对路径，全程不碰引擎 API。
		_userDataPathPrefix = ProjectSettings.GlobalizePath("user://");
		_projectPathPrefix = ProjectSettings.GlobalizePath("res://");
		EnsureAudioInitialized();
		ThreadSafeLog.Print($"[MeltySynthPlayer] _Ready() complete: _audioOutput={( _audioOutput != null ? _audioOutput.GetType().Name : "null" )}");

		SetProcess(true);
		// 帧回调心跳时间戳 + 设备看门狗线程。注意：熄屏/后台时**只有帧回调（_Process/Timer）停跑**，
		// Godot 主线程仍在派发信号（Java ticker 的 bg_tick 就是这么被处理的）——曲终推进仍走主线程。
		StartBackgroundAdvanceThread();
		// 传输/媒体/播放列表编排层（播放真值唯一归属）
		InitTransport();
	}

	public override void _Process(double delta)
	{
		// 刷新主循环活性时间戳：后台独立线程据此判定"主循环是否已停摆"（深后台自动切歌）。
		System.Threading.Volatile.Write(ref _lastProcessTicks, System.Diagnostics.Stopwatch.GetTimestamp());
		if (System.Threading.Volatile.Read(ref _chartDbCached) == null)
		{
			System.Threading.Volatile.Write(ref _chartDbCached, GetNodeOrNull<ChartDb>("/root/ChartDB"));
		}

		// 缓存后台线程要用的主线程侧依赖（节点引用不能从后台线程取）
		// 后台 SoundFont 解析完成后，在主线程完成合成器/音频桥绑定（音频相关 API 必须主线程）
		// _sfLoadFailed 后停止空转，等待重新下发同一音源触发重试
		if (_sfParseDone && !_sfFinalized && !_sfLoadFailed && (_sfLoadThread == null || !_sfLoadThread.IsAlive))
		{
			_sfLoadThread = null;
			FinalizeSoundfontLoad();
		}

		_audioOutput?.Update();

		if (_audioOutput is MiniaudioAudioOutputBridge maBridge && maBridge.IsVocalFinished())
		{
			if (!_vocalFinishedSignaled)
			{
				_vocalFinishedSignaled = true;
				// 人声自然唱完时位置记账停在总长上；native 对 ogg 恒报 -1，
				// 记下这个长度即可提前跳过越界 seek，无需把文件解码到 EOF。
				if (_audioOutput is MiniaudioAudioOutputBridge maEnd)
				{
					double endPosMs = maEnd.GetVocalPositionMs();
					if (endPosMs > _vocalLengthLearnedMs)
					{
						_vocalLengthLearnedMs = endPosMs;
						ThreadSafeLog.Print($"[MeltySynthPlayer] vocal length learned at natural end: {endPosMs:F0}ms");
					}
				}
				EmitSignal(SignalName.vocal_finished);
			}
		}

		EnforceVocalMuteForPlaybackSpeed();
		// 传输/媒体/自动切歌心跳：取走回绕标志并推进播放列表、补发换曲信号、推媒体状态。
		// （回绕检测在音频回调；这里在主线程消费 —— 前台每帧，后台由 Java ticker 的 bg_tick 叫醒。）
		TickTransport(delta);

		// 【关键】处理待处理的 seek 操作优先级最高，即使不在播放中也要处理
		if (!double.IsNaN(_pendingSeekMs))
		{
			// ThreadSafeLog.Print($"[MeltySynthPlayer] Processing seek to {_pendingSeekMs} ms (playing={playing})");
			
			if (_sequencer == null || _midiFile == null)
			{
				ThreadSafeLog.PrintErr("[MeltySynthPlayer] Cannot seek: sequencer or midiFile is null");
				_pendingSeekMs = double.NaN;
				return;
			}

		// 负数 seek：预卷去负化（2026-10）后不再支持。开局预卷改为 UI 侧主线程倒计时
		// （PlayView._pre_roll_remaining_ms），到期显式调 play() 从 0 起播，C# 无负时间轴。
		// 直接拒绝并清待处理标志：夹到 0 会走正值路径把设备提前拉起来（预载入后 playing
		// 已是 true），那是把"没迁完的调用方"升级成"提前起播"，比原行为更糟。
		if (_pendingSeekMs < 0.0)
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] negative seek {_pendingSeekMs:F1}ms rejected (pre-roll moved to UI-side countdown)");
			_pendingSeekMs = double.NaN;
			return;
		}

		// 正数 seek：正常处理
			// 1. 如果正在播放，停止 AudioStreamPlayer 清空缓冲区
			// 注意：ma_bridge_stop 会等待回调完成，必须在锁外调用
			_audioOutput?.Stop();

			// 2. 确保 sequencer 已启动，再使用原生 Seek
			// 整个 sequencer 状态重建（Play/Seek/Reset/状态消息重放）与回调渲染互斥，
			// 避免 synthesizer.Reset()/ProcessMidiMessage() 与回调 voices 遍历并发导致数组越界。
			WithSynthLock(() =>
			{
				if (!_sequencerStarted)
				{
			_sequencer.Play(_midiFile, false);
			_sequencerStarted = true;
			ApplySequencerSpeedLocked();
			_hasEnteredTimeline = true;  // 起播 = 进入时间轴（打歌预卷到期即走这里）
			ApplyInstrumentOverridesToSynth();
				}

				if (_preferNativeSequencerSeek)
				{
					try
					{
						_sequencer.Seek(TimeSpan.FromMilliseconds(_pendingSeekMs));
					}
					catch (Exception ex)
					{
						ThreadSafeLog.PrintErr($"[MeltySynthPlayer] Native sequencer seek failed, fallback to legacy seek: {ex.Message}");
						LegacySeekByFastForward(_pendingSeekMs);
					}
					// 原生 Seek 内部会调用 synthesizer.Reset()，把 Play 时应用的乐器覆盖清掉；
					// 这里幂等地重新应用（通道状态消息已在重建过程中按序生效，重复应用无害）。
					ApplyInstrumentOverridesToSynth();
					// Schedule post-seek silence to consume transient note attacks.
					// Rendered audio will be silently discarded for ~50ms instead of
					// doing a synchronous flush that can crash the renderer.
					// 通过接口访问音频后端
					if (_audioOutput != null)
						_audioOutput.PostSeekSilenceFrames = (int)(_sampleRate * 0.05);
				}
				else
				{
					LegacySeekByFastForward(_pendingSeekMs);
				}
			});
			_hasEnteredTimeline = true;  // 正数 seek = 已进入时间轴
			ResetRenderTimestamp();
			InvalidateJudgeClock();  // 按 seek 后的音频参考重建锚点
			_lastPositionMs = _pendingSeekMs;  // 记录 seek 目标，供非播放状态读取
			_seekPositionHoldFrames = 10;  // 保持目标位置约 10 帧，待渲染钟追上
			_seekAnchorMs = _lastPositionMs;  // 同上：重锚优先用目标位置而非滞后的渲染钟

			// 3. 如果之前在播放，重新启动 AudioStreamPlayer（锁外，ma_bridge_start 不等待回调）
			if (playing)
			{
				RequestAudioOutputPlay();
			}
			
			// 5. 清除待处理标志
			_pendingSeekMs = double.NaN;
			
			// ThreadSafeLog.Print("[MeltySynthPlayer] Seek completed");
			
			// 【关键】返回，跳过本帧渲染，让缓冲区在下一帧重新开始
			return;
		}

		// 起播对齐：音频线程到点后只置标志，真正的人声定位在主线程做（解码器 seek 会停/重启
		// 生产线程）。这里不动 MIDI 时钟 —— 对 MIDI 而言目标位置就是当前位置，走一次 seek
		// 只会让合成器 Reset 后补发跨过该时刻的长音，听感是开头那段又响一下。
		if (_audioOutput is MiniaudioAudioOutputBridge maAlign && maAlign.ConsumeStartupAlignReady())
		{
			// 新语义：正 offset = 人声领先，人声应对齐到 midi + offset（旧版 midi - offset）。
			// AlignVocalTo 内部直接 seek 到传入位置，不带偏移，必须在这里补上。
			maAlign.AlignVocalTo(get_position_ms() + get_vocal_offset_ms(), StartupAlignToleranceMs);
		}

	// 【预卷去负化】原 _Process 预卷分支（offset 累加 + 越零自启 sequencer/设备）已删除：
	// 开局预卷改为 UI 侧主线程倒计时（PlayView._pre_roll_remaining_ms，delta 累加），
	// 到期由 UI 显式调 play() 从 0 起播。C# 不再有负时间轴，seek 负值直接拒绝。
	// 曲终由 TickTransport 统一处理（非循环模式 EndOfSequence，显式）。

		if (_paused)
		{
			// 暂停期间只修设备：失败后按秒重试，修好后发 audio_device_recovered 由上层继续。
			_retryPausedAudioRepair();
			return;
		}
		if (!playing || _sequencer == null || _audioOutput == null)
		{
			return;
		}

		// 设备存活检测：音频栈彻底停摆时回调不再进来，只能由主线程看门狗兜底判定，
		// 发 audio_device_lost 让打歌页强制暂停并等待恢复。
		_tickAudioWatchdog();

		// [诊断] 人声欠载/追平观测：计数变化时打一条，观察漂移是否被即时修正。
		_tickVocalDriftDiag();

		// 直接在回调中合成，主循环只需要确保播放已启动
		RequestAudioOutputPlay();
	}

	// [诊断] 人声欠载/追平观测
	private ulong _lastVocalUnderrunFrames = 0;

	private void _tickVocalDriftDiag()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			ulong underrunFrames = ma.GetVocalUnderrunFrames();
			if (underrunFrames != _lastVocalUnderrunFrames)
			{
				_lastVocalUnderrunFrames = underrunFrames;
				ThreadSafeLog.Print($"[MeltySynthPlayer][DIAG] VOCAL underrun_frames={underrunFrames} " +
					$"catchup_frames={ma.GetVocalCatchupFrames()} underruns={ma.GetVocalUnderrunCount()}");
			}
		}
	}

	// 音频推进看门狗：主线程兜底发现回调停摆
	private double _watchdogLastPositionMs = -1.0;
	private int _watchdogStallFrames = 0;
	private bool _watchdogStallReported = false;
	private bool _pausedRepairPending = false;
	private double _nextPausedRepairMs = 0.0;

	private void _resetAudioWatchdog()
	{
		_watchdogLastPositionMs = -1.0;
		_watchdogStallFrames = 0;
		_watchdogStallReported = false;
	}

	private void _retryPausedAudioRepair()
	{
		if (!_pausedRepairPending)
		{
			return;
		}
		double nowMs = Godot.Time.GetTicksMsec();
		if (nowMs < _nextPausedRepairMs)
		{
			return;
		}
		_nextPausedRepairMs = nowMs + 1000.0;
		if (_audioOutput != null && _audioOutput.AudioStartFailed)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] retrying paused audio output repair");
			RecreateAudioOutputBridge(resumeOutput: false);
		}
		if (_audioOutput == null || _audioOutput.ProbeDeviceStart())
		{
			_pausedRepairPending = false;
			EmitSignal(SignalName.audio_device_recovered, true);
		}
	}

	private void _tickAudioWatchdog()
	{
		double pos = _sequencer.RenderedPosition.TotalMilliseconds;
		if (_watchdogLastPositionMs >= 0.0 && pos <= _watchdogLastPositionMs + 0.5)
		{
			_watchdogStallFrames++;
			// 主循环约 60fps，连续 1 秒不动即视为音频栈失效
			if (_watchdogStallFrames >= 60 && !_watchdogStallReported)
			{
				_watchdogStallReported = true;
				ThreadSafeLog.Print($"[MeltySynthPlayer][DIAG] AUDIO STALLED pos={pos:F1}ms " +
					$"playing={playing} started={_sequencerStarted} endOfSeq={_sequencer.EndOfSequence}");
				if (_audioOutput != null)
				{
					_audioOutput.MarkCallbackStalled();
				}
				EmitSignal(SignalName.audio_device_lost, DEVICE_LOST_REASON_DEVICE_LOST);
			}
		}
		else
		{
			if (_watchdogStallReported)
			{
				_watchdogStallReported = false;
				ThreadSafeLog.Print($"[MeltySynthPlayer][DIAG] AUDIO RESUMED pos={pos:F1}ms " +
					$"(stalled {_watchdogStallFrames} frames)");
				// 设备停顿时 MIDI 渲染位置与人声内容/记账错位，按位置判定的漂移同步看不见它，
				// 这里主动补一次重对齐。
				RealignVocalToMidiPosition();
			}
			_watchdogStallFrames = 0;
		}
		_watchdogLastPositionMs = pos;
	}

	public override void _ExitTree()
	{
		ThreadSafeLog.Print("[MeltySynthPlayer] _ExitTree() called, disposing audio resources");
		// 【顺序是承重的，别调换】StopBackgroundAdvanceThread() 会 join 后台换曲线程；
		// 下面把 _sequencer/_synth/_autoSynth/_manualSynth/_soundFont/_midiFile 直接置 null，
		// 而后台线程对这些字段是**无同步裸读**的（LoadMidiFile / AdvanceToNextInBackground 里
		// 的 _sequencer.Seek、_midiFile.Length 等）。join 之后才置 null，这些裸读才成立；
		// 若把 join 去掉或挪到后面，后台线程就会读到 null → NRE（表现为退出期崩溃/换曲中断）。
		bool bgStopped = StopBackgroundAdvanceThread();
		if (_audioOutput != null)
		{
			_audioOutput.Dispose();
			_audioOutput = null;
		}
		if (bgStopped)
		{
			_sequencer = null;
			_synth = null;
			_autoSynth = null;
			_manualSynth = null;
			_soundFont = null;
			_midiFile = null;
			_midiFilePath = "";
		}
		else
		{
			// 后台线程可能仍在跑：**不能**置 null（它对上面这些字段是无同步裸读的）。
			// 宁可留着引用让进程回收，也不要制造 NRE。
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] _ExitTree: background thread still alive, keeping object refs");
		}
	}

	/// <summary>
	/// 预启输出设备：只把声卡拉起来（AAudio/后端开流 + 首个回调），不动 sequencer、不置 playing。
	///
	/// 幂等：设备已在跑直接返回。
	/// </summary>
	public void prewarm_audio_device()
	{
		if (_audioOutput == null)
		{
			EnsureAudioInitialized();
		}
		if (_audioOutput == null || _audioOutput.IsPlaying)
		{
			return;
		}
		_audioOutput.Play();
	}

	/// <summary>开始播放。返回 true 表示已真正启动，false 表示音源未就绪、已推迟到加载完成后续播。</summary>
	public bool play()
	{
		_paused = false;
		// 人声漂移同步的节流基准归零：与旧实现 play() 末尾的 reset_sync_state() 等价。
		// 不归零时下一帧的漂移检查会被 `|rawMs - _lastVocalSyncCheckMs| < 100` 挡掉，
		// 于是"刚开始播的这 100ms 内人声偏了也不纠正"。0 值不是合法哨兵（哨兵是 -1000），
		// 故 reset_vocal_sync() 用 -1000/0 重置三件套。
		reset_vocal_sync();
		PrepareAudioOutputForPlaybackStart();
		ThreadSafeLog.Print($"[MeltySynthPlayer] play() called - _midiFile={_midiFile != null}, _sequencerStarted={_sequencerStarted}, _audioOutput={( _audioOutput != null ? "OK" : "NULL" )}, _synth={(_synth != null ? "OK" : "NULL")}, _autoSynth={(_autoSynth != null ? "OK" : "NULL")}");
		if (_sequencer == null)
		{
			// 音源仍在后台异步加载中：记录播放意图，待 FinalizeSoundfontLoad 完成后再自动启动，
			// 避免主线程阻塞等待（原同步加载会卡 3-5s）。若无任何加载在飞，才是真正的失败。
			if (!_sfFinalized && (_sfLoadThread != null || _sfParseDone))
			{
				ThreadSafeLog.Print("[MeltySynthPlayer] SoundFont still loading, deferring play() until finalized");
				_pendingPlayAfterLoad = true;
				playing = true;
								return false;
			}
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] Cannot play: sequencer is null");
						return false;
		}

		// 判定钟锚点作废：下次读取按当前音频参考重建
		InvalidateJudgeClock();

		// ThreadSafeLog.Print($"[MeltySynthPlayer] play() called - _midiFile: {_midiFile != null}, _sequencerStarted: {_sequencerStarted}, _audioOutput.IsPlaying: {_audioOutput?.IsPlaying}");

		// 如果 MIDI 已加载但还未启动 sequencer，则启动它（与回调渲染互斥）
		if (_midiFile != null && !_sequencerStarted)
		{
			// ThreadSafeLog.Print($"[MeltySynthPlayer] Starting sequencer with MIDI file,");
			WithSynthLock(() =>
			{
				_sequencer.Play(_midiFile, false);
				// 设备停止期间已 seek 的目标位置：Play 会把渲染钟归零，需立即补一次 Seek，
				// 避免从曲首渲染出瞬态音频后再由音频线程处理 seek。
				if (!double.IsNaN(_seekAnchorMs))
				{
					_sequencer.Seek(TimeSpan.FromMilliseconds(Math.Max(0.0, _seekAnchorMs)));
				}
				_sequencerStarted = true;
				_hasEnteredTimeline = true;
				ApplySequencerSpeedLocked();
				ApplyInstrumentOverridesToSynth();
			});
		}
		else if (_midiFile == null)
		{
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] Cannot play: no MIDI file loaded");
						return false;
		}
		else if (_sequencerStarted)
		{
			// ThreadSafeLog.Print("[MeltySynthPlayer] Sequencer already started, resuming playback");
		}
		
		playing = true;
		// 兜底撤门：换曲软停若因载入失败残留静默门，起播前必须复位，否则只有画面没有声音
		EndSongSwapSilence();
		RequestAudioOutputPlay();
		// 装配阶段人声是被按住的（见 ApplyChartVocal 的会话门控）：真正起播的这一刻把它拉起来。
		// 必须同栈完成，不能等下一帧的 TickVocalSync —— 预卷提前量只有 150ms 量级，
		// 少混的那一帧直接落在"倒计时归零时听到的位置为 0"的窗口里。
		StartVocalWithPlayback();
		return true;
	}

	/// <summary>
	/// 起播的同一调用栈里把人声拉起来。
	///
	/// 【为什么需要】<see cref="ApplyChartVocal"/> 在 Performance（打歌）装配阶段不再起播人声
	/// （那时 sequencer 没起播、设备却已被 prewarm 开流，起播就是"准备动画期间人声先唱"）。
	/// 人声的起播点因此收敛到"真正 play() 的那一刻"，即本方法。
	///
	/// 判据与 TickVocalSync 的「没在播就 Resume」完全一致，只是提前执行，两者不会互相打架：
	/// 这里不满足条件就什么都不做，之后每帧的心跳会按同一套判据继续补。
	/// 人声落后（offset&lt;0）时仍然不在这里起播，交给音频回调的偏移门控
	/// （TickVocalOffsetGateInCallback）在 MIDI 走到 |offset| 时放行。
	/// </summary>
	private void StartVocalWithPlayback()
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma) || !ma.IsVocalLoaded)
		{
			return;
		}
		if (_vocalDisabledByUser || _vocalMutedBySpeed || _vocalSeekSuspended)
		{
			return;
		}
		// 已自然唱完的人声不得被重新拉起：native 的 vocal_play 在 vocalEndReached 时
		// 会先把解码器 seek 回 0，长伴奏尾巴的曲子上就是"曲尾又唱一遍"。
		if (ma.IsVocalPlaying() || ma.IsVocalFinished())
		{
			return;
		}
		double off = get_vocal_offset_ms();
		if (off < 0.0 && GetMidiContentClockMs() < -off)
		{
			return;
		}
		ma.ResumeVocal();
	}

	/// <summary>停止播放并关掉音频流（离开播放页、曲终、显式停止）。</summary>
	public void stop() => StopCore(stopDevice: true);

	/// <summary>换曲专用软停：语义与 stop() 完全一致，但不关音频流。
	/// 关流再开流（ma_bridge_stop → ma_bridge_start）有固定开销，
	/// 换曲只是要一段「回调不碰 sequencer」的静默窗，用渲染静默门就能拿到同样的保证。</summary>
	private void StopForSongSwap() => StopCore(stopDevice: false);

	private void StopCore(bool stopDevice)
	{
		// 记为一次显式停止：曲终信号的同步广播期间被调到时，HandleSongEnded 会据此不再起播
		Interlocked.Increment(ref _stopGeneration);
		_pausedRepairPending = false;
		_resetAudioWatchdog();
		playing = false;
		_pendingPlayAfterLoad = false;
		_restoreHeldNotes = false;
		lock (_activeNotesLock)
		{
			_activeNotes.Clear();
		}
		// 丢弃尚未被回调消费的手动音符：设备停着的时候它们不会被出队，
		// 等到下次起跑会一次性补发（开局幽灵音）。
		if (_audioOutput is MiniaudioAudioOutputBridge maClear)
		{
			maClear.ClearPendingNotes();
		}
		ResetManualVoices();
		if (stopDevice)
		{
			// ma_bridge_stop 会等待回调完成，必须在锁外调用
			_audioOutput?.Stop();
			// 关设备路径顺手撤门：软停若曾因载入失败/异常残留，这里一并复位
			EndSongSwapSilence();
		}
		else if (_audioOutput is MiniaudioAudioOutputBridge maMute)
		{
			// 不关设备：换成渲染静默门。必须在下面的 _sequencer.Stop() 之前置位，
			// 否则回调可能正好渲染到一半、拿到的 sequencer 状态是半停的。
			maMute.SetRenderMuted(true);
			// 人声混音由原生回调独立执行，不受渲染静默门控制
			if (maMute.IsVocalLoaded)
			{
				maMute.PauseVocal();
			}
		}
		// 软停（换曲/重试）只暂停人声混音、保留已装载的人声解码器：ApplyChartVocal 随后会对同一人声做
		// SeekVocalToMidi(0) 回零并重新起播，无需在这里停生产线程再重启。显式 stop 才停掉生产线程。
		if (stopDevice && _audioOutput is MiniaudioAudioOutputBridge maStop && maStop.IsVocalLoaded)
		{
			maStop.StopVocal();
		}
		// 停止/换曲 = 新会话起点：清掉"人声目标不可达"闩锁（下次 seek 重新尝试定位）
		ClearVocalSeekSuspension();
		_vocalFinishedSignaled = false;
		// 换曲/显式停止：人声的"用户显式关闭"状态回到由配置决定
		// （在某首歌里关掉人声不该影响下一首）
		ResetPlaybackSpeedState(true);
		// 与回调渲染互斥
		WithSynthLock(() =>
		{
			_sequencer?.Stop();
			ApplySequencerSpeedLocked();
		});
		_sequencerStarted = false;  // 重置标志，下次 play() 会重新启动
		_lastPositionMs = 0.0;  // 重置最后已知位置（stop 语义为回到开头）
		_pausedRawPositionMs = 0.0;
		_pausedNetPositionMs = 0.0;
		_pausedLatencyMs = 0.0;
		_speedLatencyCompDurationMs = 0.0;
		// 未落盘的 seek 与位置保持计数一并作废
		_pendingSeekMs = double.NaN;
		_seekPositionHoldFrames = 0;
		_seekAnchorMs = double.NaN;
		InvalidateJudgeClock();
	}

	/// <summary>撤掉换曲静默门。必须在 sequencer 装好之后调用（否则先放行的回调渲染的是空）。
	/// 重复调用无害。</summary>
	private void EndSongSwapSilence()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge maMute)
		{
			maMute.SetRenderMuted(false);
		}
	}

	private void FinishPlayback()
	{
		if (!playing)
		{
			return;
		}

		playing = false;
		// 丢弃尚未被回调消费的手动音符：设备停着的时候它们不会被出队，
		// 等到下次起跑会一次性补发（开局幽灵音）。
		if (_audioOutput is MiniaudioAudioOutputBridge maClear)
		{
			maClear.ClearPendingNotes();
		}
		ResetManualVoices();
		// ma_bridge_stop 会等待回调完成，必须在锁外调用
		_audioOutput?.Stop();
		ResetPlaybackSpeedState(false);
		// 与回调渲染互斥
		WithSynthLock(() =>
		{
			_sequencer?.Stop();
			ApplySequencerSpeedLocked();
		});
		_sequencerStarted = false;
		_hasEnteredTimeline = false;
		_lastPositionMs = _midiFile != null ? _midiFile.Length.TotalMilliseconds : 0.0;
		_pausedLatencyMs = 0.0;
		_speedLatencyCompDurationMs = 0.0;
		// 同上：曲终后残留的待处理 seek 属于上一首，落到下一首起播的头几帧上就是位置错乱
		_pendingSeekMs = double.NaN;
		_seekPositionHoldFrames = 0;
		_seekAnchorMs = double.NaN;
		InvalidateJudgeClock();

		// 通知 GDScript 侧。**两个信号名都要发**：
		//   - midi_finished：Transport 层新声明的 UI 面向信号，PlaybackDisplay 转发的就是它
		//     （PlayView 靠它"播放自然结束时立即触发结算"）；
		//   - finished：节点级历史信号名，保留给直接接节点的旧消费方。
		// 【教训】重构时这里只发了 finished，而 PlaybackDisplay 转发的是 midi_finished：
		//   _forward() 里 has_signal 为真、connect 也成功，但信号永远不发射 → 整条兜底路径
		//   静默失效（表现为"只有进度条走到头才结算"）。
		EmitSignal(SignalName.finished);
		EmitSignal(SignalName.midi_finished);
	}

	public void seek_ms(double positionMs)
	{
		// 超出曲长的 seek 会让 sequencer 停在末尾之外，既不发声也不触发曲终；
		// 钳到"结束前 100ms"让正常曲终/换曲逻辑照常发生。
		double seekDurationMs = _midiFile != null ? _midiFile.Length.TotalMilliseconds : 0.0;
		if (positionMs > 0.0 && seekDurationMs > 0.0 && positionMs > seekDurationMs - 100.0)
		{
			positionMs = Math.Max(0.0, seekDurationMs - 100.0);
			ThreadSafeLog.Print($"[MeltySynthPlayer] seek clamped to {positionMs:F0}ms (duration={seekDurationMs:F0}ms)");
		}
		if (_midiFile == null || _sequencer == null)
		{
			return;
		}

	// 钳制上界：上层量程可能与实际曲目不一致（后台换曲后 UI 量程未刷新，
	// 或拖动时按旧曲长度取值）。把位置甩到曲尾之外会让下一个音频回调的
	// RestartVocalOnLoopWrap 看到"位置大幅回退"而误判为回绕，进而触发一次
	// 非预期的换曲。越界 seek 本来也没有语义。
	// 负 seek 在下面的待处理分支里直接拒绝（预卷去负化，见 _pendingSeekMs 分支注释）。
	if (positionMs < 0.0)
	{
		ThreadSafeLog.PrintErr($"[MeltySynthPlayer] negative seek {positionMs:F1}ms rejected (pre-roll moved to UI-side countdown)");
		return;
	}

		// seek_ms 的入参是净位置（判定钟/可听位置口径），sequencer 需要原始位置（净位置 + 输出延迟补偿）
		double speed = (double)_sequencer.Speed;
		double latencyMs = 0.0;
		if (_audioOutput != null)
		{
			if (_paused)
			{
				latencyMs = _pausedLatencyMs;
				if (latencyMs <= 0.0)
				{
					latencyMs = _audioOutput.GetLatencyMs();
				}
				_pausedLatencyMs = latencyMs;
			}
			else
			{
				// 播放中或自然曲终后（输出已停但设备仍在）都按设备配置延迟换算
				latencyMs = _audioOutput.GetLatencyMs();
			}
		}
		double sequencerTargetMs = positionMs + latencyMs * speed;
		if (!double.IsNaN(seekDurationMs) && seekDurationMs > 0.0)
		{
			sequencerTargetMs = Math.Min(sequencerTargetMs, Math.Max(0.0, seekDurationMs - 100.0));
		}
		double netTargetMs = Math.Max(0.0, sequencerTargetMs - latencyMs * speed);

		// 暂停时设备已停，音频线程不再跑，交给它的 seek 不会被消费，主线程必须自己落一次。
		// 下面仍照常排队：device 再次启动后回调会再落一次同目标（幂等），
		// 覆盖"先 seek 再 play()"——Play() 会把位置清回 0，只靠本次直落会丢失目标。
		if (_audioOutput is MiniaudioAudioOutputBridge maStopped && !maStopped.IsPlaying)
		{
			WithSynthLock(() => _sequencer.Seek(TimeSpan.FromMilliseconds(sequencerTargetMs)));
			// 主线程直落的 seek 也要清回绕基准：否则渲染钟从大值回跳会被下一帧的
			// RestartVocalOnLoopWrap 误判成"回绕了一次"，导致 spurious 切歌。
			maStopped.ResetEndOfSequence();
		}

		// 非负 seek 下沉到音频线程：后台时 _Process 停摆，只有音频线程仍在跑。
		// 前台也走同一路径，保证两条路径行为一致（不会重复 seek）。
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			// 同步上层缓存，使 get_position_ms 立即反映目标位置；
			// hold 若干帧避免 sequencer 渲染钟尚未反映新位置时瞬回 0
			_lastPositionMs = netTargetMs;
			if (_paused)
			{
				// 暂停期间 seek 后按新的净位置重锚，原始位置与 sequencer 一致
				_pausedNetPositionMs = netTargetMs;
				_pausedRawPositionMs = sequencerTargetMs;
			}
			_speedLatencyCompDurationMs = 0.0;
			_seekPositionHoldFrames = 10;
			_seekAnchorMs = sequencerTargetMs;
			InvalidateJudgeClock();
			ma.RequestSeek(sequencerTargetMs);
			// 人声跟随 seek：人声走原生解码器、不与 sequencer 共用时钟，必须显式重定位，
			// 否则拖动进度条只有 MIDI 跟着走、人声留在原处（原 GDScript _seek_vocal_to_midi_position）。
			SeekVocalToMidi(sequencerTargetMs);
			return;
		}
		_pendingSeekMs = sequencerTargetMs;
		if (_paused)
		{
			_lastPositionMs = netTargetMs;
			_pausedNetPositionMs = netTargetMs;
			_pausedRawPositionMs = sequencerTargetMs;
		}
	}

	/// <summary>
	/// 人声 seek 位置的唯一公式（供单测直接调用）：人声位置 = midi + offset。
	/// 约定（2026-12-10 起与原版 thmix 一致）：offset 正 = 人声领先 MIDI，负 = 人声落后。
	/// 抽取为纯函数是为了让符号约定可单测，避免再出现「公式写反」而测试覆盖不到。
	/// </summary>
	internal static double ComputeVocalSeekPos(double midiPositionMs, double offsetMs)
	{
		return midiPositionMs + offsetMs;
	}

	/// <summary>
	/// 把原生人声解码器定位到与 MIDI 目标位置对齐处。
	/// 【偏移约定（2026-12-10 起与原版 thmix 一致）】offset 正 = 人声领先 MIDI，
	/// 负 = 人声落后。故人声位置 = midi + offset（旧版是 midi - offset，语义相反）。
	/// 所有显式重定位（拖进度条 / start_vocal_at / 回绕 / 漂移重对齐 / 改偏移）都经本函数。
	/// </summary>
	private void SeekVocalToMidi(double midiPositionMs)
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma))
		{
			return;
		}
		// 判据用"是否装载过人声"，而不是原生 GetVocalLengthMs()（未装载时返回 -1，
		// 一旦被别处改动/时序不巧就会把 seek 静默吞掉）。
		if (string.IsNullOrEmpty(_loadedVocalFilePath))
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] vocal seek skipped: no vocal loaded (midi={midiPositionMs:F0}ms)");
			return;
		}
		_vocalFinishedSignaled = false;
		// 显式重定位 = 新起点（拖动进度条 / start_vocal_at / 回绕 / watchdog 重对齐都经本函数）：
		// 清掉 realign 的连续失败计数与"超前 seek 限流"，使下一次漂移评估重新开始
		//（否则拖动后会带着旧的限流状态，恢复变慢）。
		_vocalRealignPartialStreak = 0;
		_lastVocalBackwardSeekAtMs = 0.0;
		// 新语义：正 offset = 人声领先 → 人声位置 = midi + offset。
		double vocalPos = ComputeVocalSeekPos(midiPositionMs, get_vocal_offset_ms());
		ThreadSafeLog.Print($"[MeltySynthPlayer] vocal seek: midi={midiPositionMs:F0}ms offset={get_vocal_offset_ms():F0}ms -> vocal={vocalPos:F0}ms playing={playing}");
		// 负 offset（人声落后）且 MIDI 还没走到人声起点：人声停在 0 等门控放行。
		if (vocalPos < 0.0)
		{
			ma.PauseVocal();
			ma.SeekVocal(0.0);
			return;
		}

		// 【已知长度就先判越界】mp3/wav 能拿到真实长度（native 已换算到设备采样率）；
		// ogg 走 GetVocalLengthForClampMs（native 报 -1，但"自然唱完时学到"的长度能补上）。
		// 越界意味着该位置之后人声没有内容（伴奏尾奏更长 / 人声只覆盖前半段），
		// 跳过这次注定失败的 seek：push 模式下越界判定需先把剩余文件解码到 EOF。
		double vocalLengthMs = GetVocalLengthForClampMs();
		if (vocalLengthMs > 0.0 && vocalPos > vocalLengthMs)
		{
			SuspendVocalPositioning("target beyond vocal length", vocalPos, vocalLengthMs);
			return;
		}

		if (!ma.SeekVocal(vocalPos))
		{
			// 连续失败说明目标无法定位，暂停后续定位尝试，避免重复解码到 EOF。
			if (ma.VocalSeekFailStreak >= VocalSeekFailStreakLimit)
			{
				SuspendVocalPositioning("decoder seek failed", vocalPos, vocalLengthMs);
			}
			return;
		}
		_vocalSeekSuspended = false;
		UpdateVocalPlaybackSuppressed();
		if (playing && !_vocalDisabledByUser && !_vocalMutedBySpeed)
		{
			ma.ResumeVocal();
		}
		else
		{
			ma.PauseVocal();
		}
	}

	/// <summary>人声 seek 连续失败到几次就认定"这个目标定位不了"（见 SuspendVocalPositioning）</summary>
	private const int VocalSeekFailStreakLimit = 3;

	/// <summary>
	/// 学到的人声总长（毫秒；-1 = 未知）。native 只对 mp3/wav 报得出长度，ogg 一律 -1；
	/// 这里在"人声自然唱完"时用它自己的位置记账补上（见 _Process 的人声结束分支）。
	/// 换人声文件时重置。
	/// </summary>
	private double _vocalLengthLearnedMs = -1.0;

	/// <summary>用于"目标是否越过人声末尾"判断的长度：native 精确长度与学到的长度取大者（&lt;0 = 未知）。</summary>
	private double GetVocalLengthForClampMs()
	{
		return Math.Max(get_vocal_length_ms(), _vocalLengthLearnedMs);
	}

	/// <summary>
	/// "人声目标不可达"闩锁：seek 连续失败（越界 / 解码器异常）后置位。
	///
	/// 【为什么需要】置位前每次尝试的代价都不小：ogg 是 stb_vorbis push 模式，越界 seek 只能靠
	/// "从游标一路解码到 EOF"才发现；而判定到"位置错开"的是每 1.5s 一次的漂移同步
	/// （TickVocalSync），于是变成"每 1.5s 干一次注定失败的解码"—— 后台听歌时表现为持续卡顿，
	/// 日志里那串 217863 → 219474 → 221074 → 222658ms 就是这么来的。
	///
	/// 处置：**静音人声 + 挂起重试**（不当作设备故障，也不重建音频桥）。
	/// 一次成功的 seek（用户拖动 / 回绕 / 换曲 / 从设置页返回）或重载人声即清除，
	/// 所以把人声拖回内容范围内会自然恢复。
	/// </summary>
	private bool _vocalSeekSuspended = false;

	/// <summary>上一次挂起时的原因（诊断与去重用）</summary>
	private string _vocalSeekSuspendReason = "";

	/// <summary>
	/// 把"这个目标定位不了"的后果收到自洽状态：静音人声（暂停而非回卷）+ 停止后续重试 + 记一条日志。
	/// 人声比伴奏短是正常情形（纯 instrumental 尾奏），静音才是正确行为。
	/// </summary>
	private void SuspendVocalPositioning(string reason, double targetMs, double vocalLengthMs)
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			if (!_vocalSeekSuspended || _vocalSeekSuspendReason != reason)
			{
				ThreadSafeLog.Print($"[MeltySynthPlayer] vocal seek suspended ({reason}): target={targetMs:F0}ms, " +
					$"vocalLength={(vocalLengthMs > 0.0 ? vocalLengthMs.ToString("F0") + "ms" : "unknown")} " +
					"— keep silent & stop retrying until a successful seek / new song");
			}
			ma.ResetVocalSeekFailStreak();
			ma.PauseVocal();   // 暂停（保留解码器位置）：不让错位内容继续出声
		}
		_vocalSeekSuspended = true;
		_vocalSeekSuspendReason = reason;
		UpdateVocalPlaybackSuppressed();
	}

	/// <summary>清除人声目标不可达闩锁（成功 seek / 重载人声 / 停止播放时调用）。</summary>
	private void ClearVocalSeekSuspension()
	{
		_vocalSeekSuspended = false;
		_vocalSeekSuspendReason = "";
		UpdateVocalPlaybackSuppressed();
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			ma.ResetVocalSeekFailStreak();
		}
	}

	public void set_soundfont(string soundfontPath)
	{
		EnsureAudioInitialized();
		if (playing)
		{
			// 播放中切换音源：保持原有同步行为（无法在播放时后台替换合成器）
			_soundfont = soundfontPath;
			LoadSoundfont(soundfontPath);
			return;
		}
		// 同一音源重复下发：后台加载在飞或已就绪时直接返回，由 _Process 自然 finalize。
		// 启动期会连续下发同一路径，短路后主线程不再等待后台解析。
		// 加载失败时放行，让同一路径可以重新下发以触发重试。
		if (_soundfont == soundfontPath && !_sfLoadFailed && (_sfLoadThread != null || _sfFinalized))
		{
			return;
		}
		// 切换音源时若旧加载仍在飞，先等它收尾再起新加载，避免两个线程竞争 _sfPending*。
		if (_sfLoadThread != null && _sfLoadThread.IsAlive)
		{
			_sfLoadThread.Join();
			_sfLoadThread = null;
			if (!_sfFinalized)
			{
				FinalizeSoundfontLoad();
			}
		}
		// 在后台线程解析 SoundFont（30MB / 3-5s），主线程继续渲染不阻塞
		_soundfont = soundfontPath;
		_sfLoadFailed = false;
		StartSoundfontLoadAsync(soundfontPath);
	}

	/// <summary>打印音源与当前生效音量，供启动/切换后对照音量差异。</summary>
	private void LogSoundfontState(string stage)
	{
		ThreadSafeLog.Print($"[MeltySynthPlayer] {stage}: soundfont={_soundfont}, " +
			$"volume_db={_volume_db:F2}, volume_linear={_volumeLinear:F4}, " +
			$"default_midi={_cachedDefaultMidiVolume:F3}, player_midi={_playerMidiVolumeLinear:F3}");
	}

	/// <summary>等待后台音源解析完成并绑定到合成器（供校准等需要立即发声的入口使用）。</summary>
	public void wait_for_soundfont_ready()
	{
		if (_sfFinalized) return;
		if (_sfLoadThread != null && _sfLoadThread.IsAlive)
		{
			_sfLoadThread.Join();
			_sfLoadThread = null;
		}
		if (!_sfFinalized && _sfParseDone)
		{
			FinalizeSoundfontLoad();
		}
	}

	public void set_file(string midiPath)
	{
		EnsureAudioInitialized();
		_file = midiPath;
		LoadMidiFile(midiPath);
	}

	public void set_volume_db(float volumeDb)
	{
		_volume_db = volumeDb;
		_volumeLinear = Mathf.DbToLinear(volumeDb);
		
		_audioOutput?.SetVolume(_volumeLinear);
	}

	// ============ Vocal control (miniaudio unified output chain) ============
	public bool load_vocal_file(string path)
	{
		EnsureAudioInitialized();
		if (_audioOutput == null) return false;
		_vocalFinishedSignaled = false;
		var loaded = _audioOutput.LoadVocalFile(path);
		_loadedVocalFilePath = loaded ? path : "";
		if (loaded)
		{
			// 新装载的人声 = 新会话：清掉"目标不可达"闩锁与失败计数，并丢弃上一份人声学到的长度
			ClearVocalSeekSuspension();
			_vocalLengthLearnedMs = -1.0;
			_audioOutput.SetVocalVolume(_vocalVolumeLinear);
		}
		return loaded;
	}

	public void unload_vocal()
	{
		_vocalFinishedSignaled = false;
		_loadedVocalFilePath = "";
		_vocalLengthLearnedMs = -1.0;
		_audioOutput?.UnloadVocal();
	}

	public void play_vocal()
	{
		_vocalFinishedSignaled = false;
		if (_audioOutput != null && !_audioOutput.IsPlaying)
		{
			_audioOutput.Play();
		}
		_audioOutput?.PlayVocal();
	}

	public void pause_vocal()
	{
		_audioOutput?.PauseVocal();
	}

	public void resume_vocal()
	{
		_vocalFinishedSignaled = false;
		if (_audioOutput != null && !_audioOutput.IsPlaying)
		{
			_audioOutput.Play();
		}
		_audioOutput?.ResumeVocal();
	}

	/// <summary>
	/// 起播前重置人声预填内容（PlayView 预卷路径专用；播放器页 / TrackView 的
	/// "载入即起播"路径 ring 不会被预填，无需调用）。
	///
	/// 【为什么需要】PlayView 的起播时序是"装配（人声装载但**不**起播，见 ApplyChartVocal
	/// 的会话状态门控）→ is_pause=true + prewarm_audio_device（设备开流、渲染静默）
	/// → 预卷倒计时 1.7s+ → play()"。native 的 vocal_pause 只置 vocalPlaying=0，
	/// producer 线程照跑，且非播放态策略是"尽快填满"（环满也只 sleep 4ms）——
	/// 预卷结束前 ring 已被 1.7s 的人声内容填满。起播第一帧人声被拉起
	/// （TickVocalSync / 偏移门控）后，native 的 vocal_mix 当帧就从 ring 头部混入：
	/// 人声音频开头非静音的曲目，这就是一记满音量瞬入，听感为"呲的一声"。
	/// 播放器页 / TrackView 试听不存在此问题：那里 apply_chart_audio_config（含 PlayVocal）
	/// 与 sequencer.Play + 设备 start 在同一调用栈内完成，首帧回调时 ring 尚未填上，
	/// 人声随解码平滑进入。
	///
	/// seek(0) 内部停 producer、清空 ring、解码器归位、重启 producer：起播时 ring
	/// 回到空栈，首帧 avail≈0（启动期 vocalMixStarted=0 保护不计欠载），人声与
	/// 播放器页路径同样平滑进入。playing 状态由 seek 内部按 wasPlaying 恢复
	/// （预卷期间为 0，起播后仍由偏移门控放行，语义不变）。
	/// </summary>
	public void reset_vocal_prefill()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded)
		{
			// 新语义：正 offset = 人声领先。预卷清空 ring 时人声要停在 +offset 处，
			// 否则起播第一帧人声从 0 开始，提前量被抹掉（负 offset = 落后仍停在 0）。
			ma.SeekVocal(Math.Max(0.0, get_vocal_offset_ms()));
			ma.ResetVocalOffsetGate();
			ma.PauseVocal();
		}
	}

	public void stop_vocal()
	{
		_vocalFinishedSignaled = false;
		_audioOutput?.StopVocal();
	}

	public void seek_vocal(double positionMs)
	{
		_vocalFinishedSignaled = false;
		// 外部显式指定的人声位置（GDScript 直调）：成功即清掉"目标不可达"闩锁
		if (_audioOutput != null && _audioOutput.SeekVocal(positionMs))
		{
			ClearVocalSeekSuspension();
		}
	}

	public void set_vocal_volume(double volumeLinear)
	{
		_vocalVolumeLinear = (float)volumeLinear;
		_audioOutput?.SetVocalVolume(_vocalVolumeLinear);
	}

	// ============ 播放器页面的全局音量（只属于播放器页会话）============
	// 两条换曲路径的音量来源互不干涉：
	//   - 播放器页会话（SongMode.Playlist，含熄屏/深后台自动换曲）读这里的页面音量；
	//   - TrackView 试听 / PlayView 打歌（Preview/Performance）读谱面自己的 midi_volume /
	//     vocal_volume，不碰这里的值。
	// 每一边"没有配置"时才回退全局默认（default_midi_volume / default_vocal_volume）。
	// 熄屏/深后台换曲由后台线程完成，GDScript 早已停摆、读不到页面状态，
	// 故由主线程在页面调整音量时缓存到这里。负值 = 页面没设置过 → 回退全局默认。
	private volatile float _playerMidiVolumeLinear = -1.0f;
	private volatile float _playerVocalVolumeLinear = -1.0f;

	/// <summary>缓存播放器页面的全局音量（线性值；负值 = 未设置，播放器页会话回退全局默认）</summary>
	public void set_player_volumes(float midiLinear, float vocalLinear)
	{
		_playerMidiVolumeLinear = midiLinear;
		_playerVocalVolumeLinear = vocalLinear;
	}

	// ============ 谱面运行时配置（音频侧唯一实现）============
	// 前台 load_midi 与熄屏/深后台的自动换曲都调 apply_chart_audio_config。
	// 后台时 GDScript 停摆，过去只能应用这份配置的子集（漏启用通道门控 / solo / 乐器覆盖），
	// 回前台再由 reconcile 补齐 —— 表现为"后台换的那首听起来不对、回前台又变一次"。
	// 现在两份拷贝合一。调用前设备必须已停止（前台 stop()、后台换曲都会先停）。

	/// <summary>缓存：Playback/use_system_stopwatch（主线程每帧读一次）</summary>
	private bool _cachedUseSystemStopwatch = false;

	/// <summary>音源未就绪而推迟载入 MIDI 时记下的谱面 key：finalize 后补应用一次配置</summary>
	private string _pendingConfigChartKey = "";
	/// <summary>推迟应用时要保留的"读播放器页音量配置"语义（播放器页为 true，试听/打歌为 false）</summary>
	private bool _pendingConfigUsePlayerVolume = false;

	/// <summary>主线程入口：应用某谱面的全部音频侧运行时配置（不启动设备）</summary>
	/// <param name="usePlayerVolumeConfig">
	/// 音量来自哪一份配置（按换曲路径区分，不是优先级）：
	/// 播放器页会话（SongMode.Playlist，含后台自动换曲）为 true，直接读页面自己的
	/// [Playback] 音量；TrackView 试听 / PlayView 打歌为 false，读谱面自己的
	/// midi_volume / vocal_volume。任一侧没有配置时才回退全局默认。
	/// 因此播放器页与谱面配置互不覆盖（谱面 0 不会再被页面音量盖成有声）。
	/// </param>
	public void apply_chart_audio_config(string chartKey, bool usePlayerVolumeConfig = false)
	{
		apply_chart_audio_config(chartKey, GetNodeOrNull<ChartDb>("/root/ChartDB"), usePlayerVolumeConfig);
	}

	/// <summary>后台换曲线程入口：db 由调用方传入（后台线程不做节点查找）</summary>
	public void apply_chart_audio_config(string chartKey, ChartDb db, bool usePlayerVolumeConfig = false)
	{
		if (string.IsNullOrEmpty(chartKey))
		{
			return;
		}
		var core = MidiCore.Instance;
		var cfgs = System.Diagnostics.Stopwatch.StartNew();
		ThreadSafeLog.Print("[MeltySynthPlayer] cfg: begin");
		// 纯 C# 形态配置：后台换曲线程靠它避免接触 Godot 容器（首次构建须在主线程）
		var cfg = core?.GetConfigPlain(chartKey);
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: got config ({cfgs.ElapsedMilliseconds}ms)");
		// (track, channel) 全集：与前台 soa_pairs_of 同源（解析缓存），缺缓存时由 C# 自己补齐。
		int[] pairs = System.Array.Empty<int>();
		if (core != null && !string.IsNullOrEmpty(_file))
		{
			// 缺解析缓存就自己按需补（System.IO 读盘，不经引擎）：后台线程调 Godot 文件 API
			// 会与可能被冻结的主线程抢引擎全局锁而永久阻塞（"不切歌且彻底静音"）。
			// 是否命中/需要解析由 C# EnsureParsedSystemIo 判定。
			// 绝对路径之外的 res:// / user:// 仍要走 Godot FileAccess（PCK 内资源），
			// 那一步不能离开主线程，故后台线程只补绝对路径的谱面。
			if (ThreadSafeLog.IsMainThread || IsPlainFilePath(_file))
			{
				// 解析本身已改为纯托管（MidiParserNative.ParsePlain），任意线程安全。
				core.EnsureParsedSystemIo(_file, _file);
			}
			else if (!core.HasParsed(_file))
			{
				ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: parse skipped on bg thread (engine-path, not pre-parsed): {_file}");
			}
			ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: parsed ({cfgs.ElapsedMilliseconds}ms)");
			pairs = core.GetPairs(_file);
		}
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: pairs={pairs.Length} ({cfgs.ElapsedMilliseconds}ms)");

		ApplyTrackVolumeConfig(cfg, pairs);
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: volume ({cfgs.ElapsedMilliseconds}ms)");
		ApplyTrackMuteConfig(cfg, pairs);
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: mute ({cfgs.ElapsedMilliseconds}ms)");
		ApplyInstrumentOverrides(cfg);
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: instr ({cfgs.ElapsedMilliseconds}ms)");
		ApplyChartMidiVolume(cfg, usePlayerVolumeConfig);
		ApplyChartVocal(cfg, chartKey, db, usePlayerVolumeConfig);
		ThreadSafeLog.Print($"[MeltySynthPlayer] cfg: vocal ({cfgs.ElapsedMilliseconds}ms)");
		set_use_system_stopwatch(_cachedUseSystemStopwatch);
		// 当前曲 key（媒体通知/状态查询用）：谱面配置是"换曲"的唯一信息点，在此记录
		_currentKey = chartKey;

		// MIDI 还没载入（音源仍在异步加载，LoadMidiFile 早退）：配置会在 finalize 的
		// LoadMidiFile 之后被清空，故记下 key 待那时补应用
		_pendingConfigChartKey = _midiFile == null ? chartKey : "";
		_pendingConfigUsePlayerVolume = _midiFile == null && usePlayerVolumeConfig;
	}

	/// <summary>
	/// 音源 finalize（主线程）后补应用推迟的谱面配置：LoadMidiFile 会清空轨道音量/静音/
	/// 乐器覆盖，若换曲时 MIDI 尚未载入，这些配置会在载入瞬间被清掉（表现为静音、音量全丢）。
	/// </summary>
	private void ApplyPendingChartConfigIfAny()
	{
		if (string.IsNullOrEmpty(_pendingConfigChartKey) || _midiFile == null)
		{
			return;
		}
		string key = _pendingConfigChartKey;
		bool usePlayerVolumeConfig = _pendingConfigUsePlayerVolume;
		_pendingConfigChartKey = "";
		_pendingConfigUsePlayerVolume = false;
		ThreadSafeLog.Print($"[MeltySynthPlayer] applying deferred chart config: {key} (playerVol={usePlayerVolumeConfig})");
		apply_chart_audio_config(key, usePlayerVolumeConfig);
	}

	/// <summary>路径是否为原生文件系统路径（非 res:// / user://）。
	/// 只有这类路径的读取与存在性判断可以完全绕开引擎，在后台线程安全执行。</summary>
	private static bool IsPlainFilePath(string path)
	{
		return !string.IsNullOrEmpty(path)
			&& !path.StartsWith("res://")
			&& !path.StartsWith("user://");
	}

	/// <summary>
	/// user:// / res:// 的原生前缀，由 _Ready() 在主线程缓存一次。
	/// 后台换曲线程靠它自己换算绝对路径，避免调用 ProjectSettings.GlobalizePath（引擎调用，
	/// 主线程冻结时会永久阻塞）。
	/// </summary>
	private string _userDataPathPrefix = "";
	private string _projectPathPrefix = "";

	/// <summary>
	/// user:// / res:// 转原生路径。任意线程可用：只用主线程缓存的前缀 + 字符串拼接，
	/// 不调用任何引擎 API。前缀未就绪时原样返回（调用方再决定是否回退引擎）。
	/// （复刻 GDScript 侧 _globalize_vocal_path 的语义。）
	///
	/// 消费方：人声路径、谱面文件夹路径（ChartDb 存的 path 在桌面端就是 `user://files/Charts/...`，
	/// 直接丢给 System.IO 会永远判不存在 —— 这正是"下一首/后台换曲找不到谱面"的成因）。
	/// </summary>
	private string GlobalizeNativePath(string path)
	{
		if (string.IsNullOrEmpty(path))
		{
			return path;
		}
		string prefix = null;
		string rest = null;
		if (path.StartsWith("user://")) { prefix = _userDataPathPrefix; rest = path.Substring(7); }
		else if (path.StartsWith("res://")) { prefix = _projectPathPrefix; rest = path.Substring(6); }
		else return path;
		if (string.IsNullOrEmpty(prefix)) return path;
		var sep = System.IO.Path.DirectorySeparatorChar;
		return prefix.TrimEnd('/', '\\') + sep + rest.Replace('/', sep);
	}

	// ── 纯 C# 配置访问：后台换曲线程安全，全程不碰 Godot 容器 ──
	private static Dictionary<string, object> PlainDict(Dictionary<string, object> d, string key)
	{
		if (d != null && d.TryGetValue(key, out var o) && o is Dictionary<string, object> sub) return sub;
		return null;
	}

	private static bool PlainBool(Dictionary<string, object> d, string key, out bool v)
	{
		v = false;
		if (d != null && d.TryGetValue(key, out var o))
		{
			if (o is bool b) { v = b; return true; }
			if (o is long l) { v = l != 0; return true; }
		}
		return false;
	}

	private static bool PlainDouble(Dictionary<string, object> d, string key, out double v)
	{
		v = 0.0;
		if (d != null && d.TryGetValue(key, out var o))
		{
			if (o is double dd) { v = dd; return true; }
			if (o is long l) { v = l; return true; }
		}
		return false;
	}

	private static bool PlainStr(Dictionary<string, object> d, string key, out string v)
	{
		v = null;
		if (d != null && d.TryGetValue(key, out var o) && o is string s) { v = s; return true; }
		return false;
	}

	/// <summary>轨道-通道音量：有配置按配置；无配置统一 0.5（与 TrackView 新谱面默认一致）</summary>
	private void ApplyTrackVolumeConfig(Dictionary<string, object> cfg, int[] pairs)
	{
		// 配置里只保存用户改过的音量（覆盖式导出，见 MidiData.export_runtime_config），
		// 因此这里对"配置未覆盖的 (track, channel)"一律补默认 50% —— 与 GDScript 侧
		// MidiData.get_track_channel_volume 的读取默认值一致，显示与听感才不会分歧。
		var configured = new HashSet<(int, int)>();
		var vol = PlainDict(cfg, "track_channel_volume_config");
		if (vol != null)
		{
			foreach (var trackEntry in vol)
			{
				if (!int.TryParse(trackEntry.Key, out int trackIdx)
						|| !(trackEntry.Value is Dictionary<string, object> chMap))
				{
					continue;
				}
				foreach (var chanEntry in chMap)
				{
					if (int.TryParse(chanEntry.Key, out int chan) && PlainDouble(chMap, chanEntry.Key, out double cv))
					{
						set_track_channel_volume(trackIdx, chan, (float)cv);
						configured.Add((trackIdx, chan));
					}
				}
			}
		}
		foreach (int pair in pairs)
		{
			var key = (pair >> 8, pair & 0xFF);
			if (!configured.Contains(key))
			{
				set_track_channel_volume(key.Item1, key.Item2, 0.5f);
			}
		}
	}

	/// <summary>
	/// 静音：先按持久化状态下发，再叠加 solo 的运行时静音（顺序不可颠倒：
	/// 持久化状态里 muted=false 会解除静音，运行时静音必须最后压上）。LoadMidiFile 已清空
	/// 静音集合，故配置里没提到的通道天然不静音。
	///
	/// 【不要在这里按「音轨启用」门控发声】启用/禁用（selected_track_configs）只决定该轨音符
	/// 是否参与打歌生成与显示，是否发声由静音 / 独奏按钮负责（见 TrackView._on_track_enable_toggled）。
	/// 历史教训：曾两次（cf109c2 / 6cc5f51）把启用状态同步成运行时静音，导致「取消启用 = 直接静音」；
	/// 39a5f1e 移除过一次，6cc5f51 又加回来并只在 Performance 生效，于是
	/// 「MidiView 直开 PlayView → 回 TrackView」整首只剩启用轨发声（门控写进
	/// _mutedVirtualChannels，而 TrackView 的静音按钮显示读的是 MidiData，两者分叉，
	/// 表现成「按钮没静音却没声音」）。护栏：
	/// tests/unit/core/test_track_enable_semantics.gd +
	/// tests/integration/ui/test_track_mute_leak_guard.gd。
	/// </summary>
	private void ApplyTrackMuteConfig(Dictionary<string, object> cfg, int[] pairs)
	{
		var mute = PlainDict(cfg, "track_channel_mute_state");
		if (mute != null)
		{
			foreach (var trackEntry in mute)
			{
				if (!int.TryParse(trackEntry.Key, out int trackIdx)
						|| !(trackEntry.Value is Dictionary<string, object> chMap))
				{
					continue;
				}
				foreach (var chanEntry in chMap)
				{
					if (int.TryParse(chanEntry.Key, out int chan) && PlainBool(chMap, chanEntry.Key, out bool muted))
					{
						set_track_channel_mute(trackIdx, chan, muted);
					}
				}
			}
		}

		// solo：非独奏轨运行时静音（与 TrackView._apply_solo_state 一致）
		var solo = PlainDict(cfg, "solo_pairs");
		if (solo != null && solo.Count > 0)
		{
			foreach (int pair in pairs)
			{
				int t = pair >> 8, c = pair & 0xFF;
				if (!solo.ContainsKey($"{t}:{c}"))
				{
					set_track_channel_mute(t, c, true);
				}
			}
		}
	}

	/// <summary>
	/// 清空运行时静音集（不换曲、不动音量/乐器/人声）。
	///
	/// 用途：TrackView 的「同曲续播」快路径（reuse_playback / reuse_paused，见
	/// TrackView._load_midi）。那条路不经过 play_song → LoadMidiFile，而
	/// `_mutedVirtualChannels` **只在 LoadMidiFile 里清空**，于是任何运行时静音残留
	/// 都会跨页泄漏：页面显示"未静音"却听不到声音。清空后由调用方按显示侧
	/// （MidiData）的权威状态重放一遍，后端与 UI 才同源。
	/// </summary>
	public void clear_track_channel_mutes()
	{
		if (_mutedVirtualChannels.IsEmpty)
		{
			return;
		}
		_mutedVirtualChannels.Clear();
		ThreadSafeLog.Print("[MeltySynthPlayer] runtime track mutes cleared (fast-path reuse)");
	}

	/// <summary>
	/// 文件存在性判断。绝对路径走 System.IO。
	///
	/// 【线程模型】后台换曲线程不能碰 Godot 文件 API（引擎全局锁：主线程若正持锁被冻结，
	/// 后台线程再调就永久阻塞）。故 user:// / res:// 先用**主线程缓存的原生前缀**换算成绝对路径
	/// 再走 System.IO；只有前缀未知或资源落在 PCK 内时才回退到引擎 API，且仅限主线程。
	/// </summary>
	private bool FileExistsSafe(string path)
	{
		if (string.IsNullOrEmpty(path))
		{
			return false;
		}
		if (IsPlainFilePath(path))
		{
			return System.IO.File.Exists(path);
		}
		var native = GlobalizeNativePath(path);
		if (IsPlainFilePath(native) && System.IO.File.Exists(native))
		{
			return true;
		}
		// 前缀未就绪（启动极早期）或 res:// 落在 PCK 内：只有主线程能问引擎
		return ThreadSafeLog.IsMainThread && Godot.FileAccess.FileExists(path);
	}

	/// <summary>用户自定义的轨道-通道乐器覆盖（TrackView 改过音色的通道）</summary>
	private void ApplyInstrumentOverrides(Dictionary<string, object> cfg)
	{
		var ov = PlainDict(cfg, "track_channel_instrument_overrides");
		if (ov == null)
		{
			return;
		}
		foreach (var trackEntry in ov)
		{
			if (!int.TryParse(trackEntry.Key, out int trackIdx)
					|| !(trackEntry.Value is Dictionary<string, object> chMap))
			{
				continue;
			}
			foreach (var chanEntry in chMap)
			{
				if (!int.TryParse(chanEntry.Key, out int chan)
						|| !(chanEntry.Value is Dictionary<string, object> info))
				{
					continue;
				}
				PlainDouble(info, "bank", out double bankD);
				PlainDouble(info, "program", out double progD);
				set_track_channel_instrument(trackIdx, chan, (int)bankD, (int)progD);
			}
		}
		// 覆盖表已写入 _virtualChannelInstruments；起播（sequencer.Play）后还会再刷一遍
		ApplyInstrumentOverridesToSynth();
	}

	/// <summary>
	/// MIDI 主音量：按换曲路径选来源，两条路径互不覆盖。
	///   - 播放器页（usePlayerVolumeConfig=true）：读页面自己的 [Playback] 音量，
	///     没设置过（&lt;0）回退全局 default_midi_volume；
	///   - 试听/打歌（false）：读谱面自己的 midi_volume（0=静音也算显式值），
	///     没配置（&lt;0）回退全局 default_midi_volume —— 与显示侧
	///     get_effective_midi_volume 同规则，保证"看到的就是听到的"。
	/// 不能把两者做成优先级链：任何一方不该去读另一方的配置（谱面 0 会被页面音量盖成有声）。
	/// UI 线性值 × 8 增益后转 dB，下限 -80（与 apply_ui_midi_volume 同规则）。
	/// </summary>
	private void ApplyChartMidiVolume(Dictionary<string, object> cfg, bool usePlayerVolumeConfig)
	{
		const double gain = 8.0;
		const double minDb = -80.0;
		double vol;
		if (usePlayerVolumeConfig)
		{
			vol = _playerMidiVolumeLinear >= 0.0f ? _playerMidiVolumeLinear : _cachedDefaultMidiVolume;
		}
		else if (PlainDouble(cfg, "midi_volume", out double cfgVol) && !double.IsNaN(cfgVol) && cfgVol >= 0.0)
		{
			vol = cfgVol;
		}
		else
		{
			vol = _cachedDefaultMidiVolume;
		}
		if (double.IsNaN(vol))
		{
			vol = 1.0;
		}
		vol = Math.Clamp(vol, 0.0, 1.0);
		set_volume_db((float)Math.Max(Mathf.LinearToDb(vol * gain), minDb));
	}

	/// <summary>
	/// 人声：读该谱面的启用/路径/音量/偏移，装载解码器并就位到 0（偏移 &gt; 0 时由音频回调的
	/// 门控放行）。音量同样按换曲路径选来源，互不覆盖：
	///   - 播放器页：页面自己的 [Playback] 人声音量，没设置过回退全局默认；
	///   - 试听/打歌：谱面显式 vocal_volume（0=静音也算显式值），没配置回退全局默认。
	/// 存的人声路径失效时回退到谱面元数据的 audio_path。
	///
	/// 【装配 ≠ 起播】本函数只保证人声"就位"（装载 + 定位 + 音量 + 偏移门控），是否此刻出声
	/// 取决于会话状态：Performance（打歌）装配阶段 sequencer 还没起播、设备却可能已被
	/// prewarm_audio_device 开流，无条件 PlayVocal 会让 native 的 vocal_mix 立刻出声，
	/// 表现为"准备动画期间人声先唱起来，动画结束 MIDI 起播才对齐"。故起播条件里带
	/// `_currentSongMode != Performance || playing`；打歌的真正起播点是
	/// <see cref="StartVocalWithPlayback"/>（在 play() 的同一调用栈内），TickVocalSync
	/// 的"没在播就 Resume"只作每帧兜底，两者判据相同、不会抢着起播。
	/// </summary>
	private void ApplyChartVocal(Dictionary<string, object> cfg, string chartKey, ChartDb db,
		bool usePlayerVolumeConfig)
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma))
		{
			return;
		}
		// 用户在本曲里显式关掉了人声：保持关闭，不让配置把它重新拉起来
		// （旧实现靠 _sync_vocal_with_midi 顶部检查 current_midi_data.vocal_enabled 达到同一效果）
		if (_vocalDisabledByUser && (!_vocalMutedBySpeed || _vocalDisabledBeforeSpeed))
		{
			ma.UnloadVocal();
			_loadedVocalFilePath = "";
			return;
		}
		bool enabled = true;   // 未配置过 vocal_enabled 时默认跟随"是否有音频"（与 DataManager 一致）
		string path = "";
		float vol;
		if (usePlayerVolumeConfig)
		{
			vol = _playerVocalVolumeLinear >= 0.0f ? _playerVocalVolumeLinear : _cachedDefaultVocalLinear;
		}
		else if (PlainDouble(cfg, "vocal_volume", out double cfgVol) && !double.IsNaN(cfgVol) && cfgVol >= 0.0)
		{
			vol = (float)Math.Clamp(cfgVol, 0.0, 1.0);
		}
		else
		{
			vol = _cachedDefaultVocalLinear;
		}
		double offsetMs = 0.0;
		if (PlainBool(cfg, "vocal_enabled", out bool ev))
		{
			enabled = ev;
		}
		if (PlainStr(cfg, "vocal_file_path", out string pv))
		{
			path = pv;
		}
		if (PlainDouble(cfg, "vocal_offset_ms", out double ov))
		{
			offsetMs = ov;
		}
		vol = Math.Clamp(vol, 0f, 1f);
		// 与前台 VocalTrackController.resolve_vocal_path 同语义：路径失效则回退到谱面 audio_path
		if (!enabled || string.IsNullOrEmpty(path) || !FileExistsSafe(path))
		{
			path = db != null ? db.GetAudioPath(chartKey) : "";
			enabled = !string.IsNullOrEmpty(path) && FileExistsSafe(path);
		}
		if (!enabled)
		{
			ma.UnloadVocal();
			_loadedVocalFilePath = "";
			return;
		}
		if (path.StartsWith("res://"))
		{
			// miniaudio 的 C 解码器只认原生文件系统路径；内置 res:// 人声在 PCK 内无法直接解码
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] vocal skipped: builtin res:// audio not supported by miniaudio decoder: {path}");
			ma.UnloadVocal();
			_loadedVocalFilePath = "";
			return;
		}
		// miniaudio 的 C 解码器只认原生文件系统路径
		path = GlobalizeNativePath(path);
		// 同一人声文件（同一首曲重载，如 TrackView 刷新）不必重建解码器：
		// 与旧行为一致（旧 _preload_vocal_native 只在路径变化时装载），只重定位/重排门控。
		bool sameVocal = !string.IsNullOrEmpty(_loadedVocalFilePath) && _loadedVocalFilePath == path;
		if (!sameVocal)
		{
			if (!ma.LoadVocalFile(path))
			{
				ThreadSafeLog.PrintErr($"[MeltySynthPlayer] vocal load failed: {path}");
				return;
			}
			_loadedVocalFilePath = path;
			// 换了人声文件：上一份学到的长度作废
			_vocalLengthLearnedMs = -1.0;
		}
		_vocalVolumeLinear = vol;
		ma.SetVocalVolume(vol);
		// 这是"新起一次人声播放"的入口：清掉上一首/上一次留下的"目标不可达"闩锁
		ClearVocalSeekSuspension();
		// 偏移门控：只有人声落后（offset<0）时才需要按住，等 MIDI 走到 |offset| 再放行。
		// 必须在 PlayVocal 之前设置——门控未放行时它会自行起播。
		ma.SetVocalOffsetMs(offsetMs);
		ma.ResetVocalOffsetGate();
		// 新语义（正=人声领先）：起播即按 offset 定位人声。
		//   offset>0 → seek 到 +offset（人声领先，立即起播）；
		//   offset<0 → SeekVocalToMidi(0) 得负值 → 人声停 0 等门控（落后）。
		// 旧版只做门控不做 seek，翻转后若不补这一步，提前场景会变成从 0 起播、方向反。
		SeekVocalToMidi(0.0);
		// 【装配 ≠ 起播：人声是否此刻出声必须看会话状态，不能无条件 PlayVocal】
		// Performance（打歌）的装配阶段只把谱面/人声"就位"，不启动 sequencer，且设备很可能
		// 已被 prewarm_audio_device 提前开流 —— 此时若 PlayVocal，native 的 vocal_mix 立刻出声，
		// 而 MIDI 一动没动，表现就是"准备动画期间人声先唱起来，动画结束 MIDI 起播才对齐"。
		// 非 Performance（播放器页 Playlist / TrackView 试听 Preview）本函数与 sequencer.Play
		// + 设备 start 在同一调用栈内完成，起播即出声、ring 尚未预填（人声随解码平滑进入），
		// 保持原样不动。
		// 打歌的真正起播点在 play() 的同一调用栈里（StartVocalWithPlayback）：预卷到期
		// IssuePrerollPlayback → play() → 人声与 sequencer 同时起步，倒计时归零时听到的位置
		// 正好是 0。TickVocalSync 的「没在播就 Resume」只作每帧兜底（暂停恢复 / 漂移自愈），
		// 两处判据一致，不会出现两处抢着起播。
		bool startVocalNow = offsetMs >= 0.0 &&
			(_currentSongMode != (int)SongMode.Performance || playing) &&
			!_vocalDisabledByUser && !_vocalMutedBySpeed;
		if (startVocalNow)
		{
			ma.PlayVocal();
		}
		ThreadSafeLog.Print($"[MeltySynthPlayer] vocal ready: {path} (offset={offsetMs:F0}ms, started={startVocalNow})");
	}

	/// <summary>
	/// 人声相对 MIDI 的起点偏移（毫秒）。下发到 bridge，由音频回调执行门控
	/// （后台主循环停摆时 GDScript 的 _sync_vocal_with_midi 不运行，只有回调可靠）。
	/// </summary>
	public void set_vocal_offset_ms(double offsetMs)
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			ma.SetVocalOffsetMs(offsetMs);
		}
	}

	public double get_vocal_offset_ms()
	{
		return _audioOutput is MiniaudioAudioOutputBridge ma ? ma.GetVocalOffsetMs() : 0.0;
	}

	public double get_vocal_position_ms()
	{
		return _audioOutput?.GetVocalPositionMs() ?? 0.0;
	}

	public double get_vocal_length_ms()
	{
		return _audioOutput?.GetVocalLengthMs() ?? -1.0;
	}

	public bool is_vocal_playing()
	{
		return _audioOutput?.IsVocalPlaying() ?? false;
	}

	public bool is_vocal_finished()
	{
		return _audioOutput?.IsVocalFinished() ?? false;
	}

	public uint get_vocal_underrun_count()
	{
		return _audioOutput?.GetVocalUnderrunCount() ?? 0u;
	}



	public void set_bus(StringName targetBus)
	{
		_bus = targetBus;
		if (_audioOutput != null)
		{
			_audioOutput.SetBus(targetBus);
		}
	}

	public void set_max_polyphony(int value)
	{
		max_polyphony = Math.Max(16, Math.Min(256, value));
		ThreadSafeLog.Print($"[MeltySynthPlayer] Max polyphony set to: {max_polyphony}");
		
		// 注意：Synthesizer.MaximumPolyphony 是只读属性，只能在创建时设置
		// 新设置将在下一次加载 SoundFont 时生效
	}

	/// <summary>听歌降耗档已移除（见 GameplayPeriod 处的说明）</summary>

	// Getter methods for compatibility
	public string get_soundfont() => _soundfont;
	public string get_file() => _file;
	public float get_volume_db() => _volume_db;
	public StringName get_bus() => _bus;

	/// <summary>重置音频渲染时间戳（位置重启时调用，避免首帧误外推）</summary>
	private void ResetRenderTimestamp()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			maBridge.ResetLastRenderTimestamp();
		}
	}

	/// <summary>
	/// 音频侧原始参考位置（已渲染帧 + 短外推，未扣设备延迟），仅用于校准判定钟。
	/// 人声同步请使用 get_raw_position_ms()。
	/// </summary>
	private double GetAudioRawReferenceMs(double renderedMs)
	{
		if (_audioOutput != null && _audioOutput.IsPlaying && _audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			// 尚未产出渲染帧时不做外推，避免起播首帧按倍速放大小偏差
			if (renderedMs <= 0.0)
			{
				return renderedMs;
			}
			// 回调间隔外推量按当前倍速折算到 MIDI 时间轴
			double speed = _sequencer != null ? _sequencer.Speed : 1.0;
			return renderedMs + maBridge.GetExtrapolationMs() * speed;
		}
		return renderedMs;
	}

	/// <summary>作废判定钟锚点：下次 get_position_ms() 按当前音频参考重建锚点。</summary>
	private void InvalidateJudgeClock()
	{
		_judgeAnchorValid = false;
	}

	/// <summary>上次排队的 seek 是否已被音频线程落盘（无桥/无请求按未落盘处理）。</summary>
	private bool IsBridgeSeekApplied()
	{
		return _audioOutput is MiniaudioAudioOutputBridge ma && ma.IsSeekApplied;
	}

	/// <summary>以给定位置建立判定钟墙钟锚点（位置未扣设备延迟，读取时统一扣除）。</summary>
	private void ReanchorJudgeClock(double positionMs)
	{
		_judgeAnchorMs = positionMs;
		_judgeAnchorTicks = Stopwatch.GetTimestamp();
		_judgeAnchorValid = true;
	}

	/// <summary>
	/// 当前输出链路的可听延迟（毫秒）= 设备延迟 + ring 缓冲延迟。设备未起时返回 0。
	///
	/// 只在预卷调度内部使用（见 MeltySynthPlayer.Preroll.cs）：它和视觉校准延迟一起
	/// 决定"起播后位置被钳在 0 多久"，上层不需要自己读这个值。
	/// </summary>
	public double get_output_latency_ms()
	{
		if (_audioOutput == null || !_audioOutput.IsPlaying)
		{
			return 0.0;
		}
		return _audioOutput.GetLatencyMs();
	}

	public double get_position_ms()
	{
		// 【修复】seek 待处理期间返回目标位置，避免 NoteDisplayer 看到不连贯的位置跳跃
		// 支持负数位置（pre-roll）
		if (!double.IsNaN(_pendingSeekMs))
		{
			_lastPositionMs = _pendingSeekMs;
			return _pendingSeekMs;
		}

	// 【seek-hold】预卷去负化后不存在负 offset 分支；seek 完成后若干帧内
	// （原生 Seek 后 sequencer 渲染钟尚未反映新位置，会瞬回 ~0），直接返回 seek 目标位置，
	// 避免上层 NoteDisplayer 误判位置回退而触发音符左缩、各音轨已通过计数清零。
	// 仅在"seek 还没被音频线程落盘"时成立：已落盘说明渲染钟已到目标，再返回旧值
	// 反而会跨后台挂起残留（回前台头几帧显示 seek 目标而不是真实位置）。
		if (_seekPositionHoldFrames > 0 && !IsBridgeSeekApplied())
		{
			_seekPositionHoldFrames--;
			return _lastPositionMs;
		}

		// 【修复D-4】非播放状态（暂停 / seek 后 / 自然结束）返回最后已知位置，不再归零，
		// 避免暂停或 seek 后位置丢失（TrackView / NoteDisplayer / 判定链路读取位置时依赖稳定值）
		if (!playing)
		{
			return _lastPositionMs;
		}

		if (_sequencer == null || !_sequencerStarted)
		{
			return _lastPositionMs;
		}

		// 【判定钟 = 墙钟锚点推进 + 音频参考慢速校准】
		// 旧实现为"已渲染帧 + 上限 2 周期的外推"：音频回调被延迟调度时外推封顶、
		// 判定位置冻结，玩家看到音符到线却判定不到（漏判 / 滞后）。
		// 改为墙钟锚点后判定位置与回调调度无关，始终连续推进。
		double renderedMs = _sequencer.RenderedPosition.TotalMilliseconds;

		// 音频渲染钟大幅回跳只可能是 loop 回绕（或未显式处理的 seek）：
		// 判定钟必须跟随回绕，否则会停滞在回绕点。
		if (_judgeAnchorValid && renderedMs < _lastRenderedRefMs - JudgeWrapBackwardEpsilonMs)
		{
			InvalidateJudgeClock();
		}
		_lastRenderedRefMs = renderedMs;

		double audioRefMs = GetAudioRawReferenceMs(renderedMs);

		// 音频尚未产出任何渲染帧（play() 后设备启动 / 跨零点重启窗口）：锚点必须持续钉在
		// 音频参考上。否则墙钟会在设备真正出声前抢先推进，造成开局判定超前（音符到线早于发声）。
		// 设备一旦开始渲染 renderedMs 立即大于 0，此后恢复正常锚点推进。
		if (!_judgeAnchorValid || renderedMs <= 0.0)
		{
			// seek 后优先按目标位置重建：音频渲染钟要等音频线程消费请求后才更新，
			// 用它重锚会让进度条从 seek 前的位置起算（表现为复位到错误位置）。
			// 但目标位置只在「seek 尚未被音频线程落盘」时可信：主循环挂起（后台）期间
			// 音频可能早已落盘并播走甚至回绕，此时陈旧目标会让判定钟与音频长期分叉
			// （进度条停在 seek 处自走到满，而实际音频在别处）。
			double reanchorMs = audioRefMs;
			if (!double.IsNaN(_seekAnchorMs) && !IsBridgeSeekApplied())
			{
				reanchorMs = _seekAnchorMs;
			}
			ReanchorJudgeClock(reanchorMs);
			_seekAnchorMs = double.NaN;
		}

		double latencyMs = (_audioOutput != null && _audioOutput.IsPlaying) ? _audioOutput.GetLatencyMs() : 0.0;
		double speed = _sequencer.Speed;
		double elapsedMs = (Stopwatch.GetTimestamp() - _judgeAnchorTicks) / (double)Stopwatch.Frequency * 1000.0;
		double wallRawMs = _judgeAnchorMs + elapsedMs * speed;

		// 慢速校准：健康区间内把墙钟稳稳拉向音频参考（只吸收一小部分，不产生位置跳变）；
		// 误差超出去噪带说明音频确实被卡住/落后，此时保持墙钟推进（判定不冻结），
		// 音频侧的补偿交由上层重同步策略处理。
		double errorMs = audioRefMs - wallRawMs;
		if (Math.Abs(errorMs) <= JudgeCalibrationDeadbandMs)
		{
			_judgeAnchorMs += errorMs * JudgeSlewGain;
			wallRawMs += errorMs * JudgeSlewGain;
		}

		double compMs = ComputeSpeedLatencyCompMs(latencyMs, speed, Stopwatch.GetTimestamp());
		double resultMs = Math.Max(0.0, wallRawMs - compMs);
		_lastPositionMs = resultMs;
		return resultMs;
	}

	/// <summary>
	/// 获取音频回调已渲染的 MIDI 原始位置（毫秒）。
	/// 不做设备延迟补偿，也不使用系统墙钟；该位置与 miniaudio 回调中
	/// 人声消费帧使用相同的音频回调时钟，仅用于人声同步比较。
	/// </summary>
	public double get_raw_position_ms()
	{
		if (!double.IsNaN(_pendingSeekMs))
		{
			return _pendingSeekMs;
		}

		if (!playing || _sequencer == null || !_sequencerStarted)
		{
			return _lastPositionMs;
		}

		return _sequencer.RenderedPosition.TotalMilliseconds;
	}

	/// <summary>
	/// 人声是否已就绪（解码生产端已跟上，可以起播/对齐）。
	/// 人声由原生解码线程异步填环形缓冲，起播瞬间往往还没填好，直接出声会落后伴奏一截。
	/// 判定：无配置人声 → 立即就绪；已加载 → 需已在播放，且连续若干帧没有新增欠载
	/// （欠载计数稳定说明缓冲不再断供）。调用方据此替代固定等待，慢设备自然多等一会。
	/// </summary>
	public bool is_vocal_ready()
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma) || !ma.IsVocalLoaded)
		{
			return true;
		}
		if (!ma.IsVocalPlaying() || ma.GetVocalPositionMs() < 0.0)
		{
			return false;
		}
		uint underruns = ma.GetVocalUnderrunCount();
		if (underruns != _vocalReadyProbeUnderruns)
		{
			// 仍在欠载（缓冲没填上）：重置稳定计数，等下一帧再看
			_vocalReadyProbeUnderruns = underruns;
			_vocalReadyStableFrames = 0;
			return false;
		}
		_vocalReadyStableFrames++;
		return _vocalReadyStableFrames >= VocalReadyStableFrames;
	}

	/// <summary>人声就绪探测：欠载计数的上次采样值与连续稳定帧数</summary>
	private uint _vocalReadyProbeUnderruns;
	private int _vocalReadyStableFrames;
	private const int VocalReadyStableFrames = 6;

	/// <summary>起播后补一次与拖动等价的原地 seek（由音频回调按帧数计时，后台也生效）</summary>
	public void request_startup_align()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge maBridge)
		{
			maBridge.RequestStartupAlign();
		}
	}

	public void set_track_channel_volume(int trackIndex, int channel, float volumeLinear)
	{
		var virtualId = trackIndex * 16 + channel;
		_virtualChannelVolumes[virtualId] = Mathf.Clamp(volumeLinear, 0.0f, 1.0f);
	}

	public float get_track_channel_volume(int trackIndex, int channel)
	{
		var virtualId = trackIndex * 16 + channel;
		return _virtualChannelVolumes.TryGetValue(virtualId, out var volume) ? volume : 1.0f;
	}

	public double get_playback_speed() => _playbackSpeed;

	/// <summary>设置播放倍速（钳制到 0.25~4.0）；非有限值拒绝并保持原速。</summary>
	public void set_playback_speed(double speed)
	{
		if (double.IsNaN(speed) || double.IsInfinity(speed))
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] set_playback_speed rejected non-finite value: {speed}");
			return;
		}
		speed = Math.Clamp(speed, MinPlaybackSpeed, MaxPlaybackSpeed);
		if (Math.Abs(speed - _playbackSpeed) < 1e-9)
		{
			EnforceVocalMuteForPlaybackSpeed();
			return;
		}
		double oldSpeed = _sequencer != null ? (double)_sequencer.Speed : _playbackSpeed;
		bool pausedAnchorValid = _paused && _sequencer != null && _sequencerStarted && _lastPositionMs == _pausedNetPositionMs;
		bool playingTransition = !_paused && _sequencer != null && _sequencerStarted && _judgeAnchorValid
			&& _audioOutput != null && _audioOutput.IsPlaying;
		if (playingTransition)
		{
			// 播放中变速：保持净位置连续，输出缓冲里残留的旧倍速内容在约一个设备延迟内过渡
			double latencyMs = _audioOutput.GetLatencyMs();
			long nowTicks = Stopwatch.GetTimestamp();
			double currentCompMs = ComputeSpeedLatencyCompMs(latencyMs, oldSpeed, nowTicks);
			double elapsedMs = (nowTicks - _judgeAnchorTicks) / (double)Stopwatch.Frequency * 1000.0;
			double wallRawNow = _judgeAnchorMs + elapsedMs * oldSpeed;
			_speedLatencyCompFromMs = currentCompMs;
			_speedLatencyCompToMs = latencyMs * speed;
			_speedLatencyCompTicks = nowTicks;
			_speedLatencyCompDurationMs = latencyMs;
			ReanchorJudgeClock(wallRawNow);
		}
		else
		{
			_speedLatencyCompDurationMs = 0.0;
		}
		_playbackSpeed = speed;
		if (pausedAnchorValid)
		{
			// 暂停期间变速：保持净位置不变，按缓存的设备延迟与新倍速更新暂停锚点的原始位置
			_pausedRawPositionMs = _pausedNetPositionMs + _pausedLatencyMs * speed;
			_seekAnchorMs = _pausedRawPositionMs;
		}
		WithSynthLock(() =>
		{
			ApplySequencerSpeedLocked();
			if (pausedAnchorValid && _sequencer != null)
			{
				// sequencer 的暂停位置按旧倍速缓存，需同步到新倍速对应的原始位置
				_sequencer.Seek(TimeSpan.FromMilliseconds(Math.Max(0.0, _pausedRawPositionMs)));
			}
		});
		if (!playingTransition)
		{
			InvalidateJudgeClock();
		}
		UpdateVocalForPlaybackSpeed(speed);
		ThreadSafeLog.Print($"[MeltySynthPlayer] Playback speed: {speed:F2}x");
	}

	/// <summary>当前输出延迟补偿（毫秒）：播放中变速后按设备延迟时长线性过渡到新倍速补偿。</summary>
	private double ComputeSpeedLatencyCompMs(double latencyMs, double speed, long nowTicks)
	{
		if (_speedLatencyCompDurationMs > 0.0)
		{
			double sinceMs = (nowTicks - _speedLatencyCompTicks) / (double)Stopwatch.Frequency * 1000.0;
			if (sinceMs < _speedLatencyCompDurationMs)
			{
				double t = Math.Max(0.0, sinceMs / _speedLatencyCompDurationMs);
				return _speedLatencyCompFromMs + (_speedLatencyCompToMs - _speedLatencyCompFromMs) * t;
			}
			_speedLatencyCompDurationMs = 0.0;
		}
		return latencyMs * speed;
	}

	/// <summary>在合成器锁内把当前倍速写入 sequencer（sequencer 未创建时跳过）。</summary>
	private void ApplySequencerSpeedLocked()
	{
		if (_sequencer != null)
		{
			_sequencer.Speed = (float)_playbackSpeed;
		}
	}

	/// <summary>把当前倍速写入 sequencer，供 Play/创建/加载后补齐。</summary>
	private void ApplyPlaybackSpeedToSequencer()
	{
		WithSynthLock(ApplySequencerSpeedLocked);
	}

	/// <summary>内部写入人声关闭标记（不视为外部开关改动）。</summary>
	private void SetVocalDisabledInternal(bool disabled)
	{
		Volatile.Write(ref _vocalDisabledByUserStorage, disabled);
		UpdateVocalPlaybackSuppressed();
	}

	/// <summary>把当前人声抑制状态同步到音频桥，回调与各起播入口据此阻止人声出声。</summary>
	private void UpdateVocalPlaybackSuppressed()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			ma.SetVocalPlaybackSuppressed(_vocalDisabledByUser || _vocalMutedBySpeed || _vocalSeekSuspended);
		}
	}

	/// <summary>复位倍速状态并解除倍速静音；clearVocalDisabled 为 true 时清空人声关闭标记。</summary>
	private void ResetPlaybackSpeedState(bool clearVocalDisabled)
	{
		bool wasMuted = _vocalMutedBySpeed;
		bool restoreDisabled = _vocalDisabledBeforeSpeed;
		_vocalMutedBySpeed = false;
		_vocalDisabledBeforeSpeed = false;
		if (clearVocalDisabled)
		{
			Volatile.Write(ref _vocalDisabledByUserStorage, false);
		}
		else if (wasMuted)
		{
			// 曲终复位时还原倍速前的用户开关，而不是清空
			Volatile.Write(ref _vocalDisabledByUserStorage, restoreDisabled);
		}
		_playbackSpeed = 1.0;
		_speedLatencyCompDurationMs = 0.0;
		UpdateVocalPlaybackSuppressed();
	}

	/// <summary>倍速期间静音人声，恢复原速时还原开关并把人声对齐到当前 MIDI 位置。</summary>
	private void UpdateVocalForPlaybackSpeed(double newSpeed)
	{
		bool atNormalSpeed = Math.Abs(newSpeed - 1.0) < 1e-9;
		if (atNormalSpeed)
		{
			if (!_vocalMutedBySpeed)
			{
				return;
			}
			_vocalMutedBySpeed = false;
			SetVocalDisabledInternal(_vocalDisabledBeforeSpeed);
			if (_vocalDisabledBeforeSpeed)
			{
				_vocalDisabledBeforeSpeed = false;
				return;
			}
			_vocalDisabledBeforeSpeed = false;
			if (_vocalDisabledByUser || _vocalSeekSuspended)
			{
				return;
			}
			double midiPositionMs = (_sequencer != null && _sequencerStarted) ? GetMidiContentClockMs() : _lastPositionMs;
			if (_audioOutput is MiniaudioAudioOutputBridge maRestore && maRestore.IsVocalLoaded)
			{
				double vocalLengthMs = GetVocalLengthForClampMs();
				double vocalTargetMs = ComputeVocalSeekPos(midiPositionMs, get_vocal_offset_ms());
				if (maRestore.IsVocalFinished()
					|| (vocalLengthMs > 0.0 && vocalTargetMs > vocalLengthMs))
				{
					// 已自然唱完或目标越界：保持静音，不做无意义的解码器定位
					maRestore.PauseVocal();
					return;
				}
			}
			SeekVocalToMidi(midiPositionMs);
			return;
		}
		if (!_vocalMutedBySpeed)
		{
			_vocalDisabledBeforeSpeed = _vocalDisabledByUser;
			_vocalMutedBySpeed = true;
		}
		SetVocalDisabledInternal(true);
		if (_audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded)
		{
			ma.PauseVocal();
		}
	}

	/// <summary>倍速期间维持人声静音；外部重新启用人声后仍按倍速静音处理。</summary>
	private void EnforceVocalMuteForPlaybackSpeed()
	{
		if (!_vocalMutedBySpeed || Math.Abs(_playbackSpeed - 1.0) < 1e-9)
		{
			return;
		}
		SetVocalDisabledInternal(true);
		if (_audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded && ma.IsVocalPlaying())
		{
			ma.PauseVocal();
		}
	}

	// 【系统时钟模式】事件派发时机改由系统墙钟驱动：sequencer 在每个 block 边界取一次
	// 墙钟位置，并 flush 该位置之前的全部事件。启用后事件派发钟与判定钟（同为墙钟锚点）
	// 同源，低性能设备上音频回调被延迟调度时，二者不再沿不同时间轴分离。
	// 关闭时回退为按音频渲染帧派发（旧行为）。
	// 线程模型：SetSystemClockMode 会重写 clockBasePosition/clockBaseTimestamp，而音频线程
	// 在 Render→GetSystemClockPosition 中读取这两个字段，故必须在 _synthLock 内调用，
	// 与其它 sequencer 状态变更保持同一互斥域。
	public void set_use_system_stopwatch(bool enabled)
	{
		_systemClockRequested = enabled;

		if (_sequencer == null)
		{
			return;  // sequencer 尚未创建，创建时按 _systemClockRequested 应用
		}

		if (_sequencer.UseSystemClock == enabled)
		{
			return;  // 状态未变化，避免重复作废判定钟锚点
		}

		WithSynthLock(() =>
		{
			_sequencer.SetSystemClockMode(enabled);
		});

		// 模式切换会把 RenderedPosition 基准重置到当前位置，判定钟锚点与渲染时间戳须一并作废
		ResetRenderTimestamp();
		InvalidateJudgeClock();
		ThreadSafeLog.Print($"[MeltySynthPlayer] System clock mode: {(enabled ? "ON" : "OFF")}");
	}

	public bool get_use_system_stopwatch()
	{
		return _sequencer != null && _sequencer.UseSystemClock;
	}

	public void set_track_channel_instrument(int trackIndex, int channel, int bank, int program)
	{
		var trackMap = _trackChannelInstruments.GetOrAdd(trackIndex, _ => new ConcurrentDictionary<int, (int, int)>());
		trackMap[channel] = (bank, program);

		var virtualId = trackIndex * 16 + channel;
		_virtualChannelInstruments[virtualId] = (bank, program);
		_virtualChannelCurrentBank[virtualId] = bank;
		_virtualChannelCurrentProgram[virtualId] = program;

		// 【修复】立即写入合成器，使用两种方式确保改变立即生效：
		// 1. 直接通过 ProcessMidiMessage（标准 MIDI 方式）
		// 2. 如果通道已存在，直接修改通道对象（确保对正在播放的音符也有效）
		//
		// 【必须 WithSynthLock】ProcessMidiMessage 会改通道的 bank/program/patch（并可能触发
		// NoteOffAll 与 voices 数组变动），而音频回调正在同一合成器上 Process/Render voices。
		// 这两者并发就是"数组越界"那类崩溃；TrackView 改音色时歌曲通常正在播放，属常见操作。
		WithSynthLock(() =>
		{
			if (_synth != null)
			{
				_synth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
				_synth.ProcessMidiMessage(virtualId, 0xC0, program, 0);

				// 检查通道是否已存在，如果存在则直接修改其 Bank 和 Patch
				if (_synth.HasVirtualChannel(virtualId))
				{
					try
					{
						var (_, physicalChannel) = _synth.ParseVirtualChannelId(virtualId);
						// 通过反射获取通道对象并直接修改（备选方案）
						// 如果 MeltySynth 将来提供直接访问通道的 API，可以改用那个
						// ThreadSafeLog.Print($"[MeltySynthPlayer] [RUNTIME] Set instrument for virtual channel {virtualId} (Track {trackIndex}, Channel {physicalChannel}): Bank {bank}, Program {program}");
					}
					catch (Exception ex)
					{
						ThreadSafeLog.PrintErr($"[MeltySynthPlayer] Error accessing channel info: {ex.Message}");
					}
				}
			}

			if (_manualSynth != null)
			{
				_manualSynth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
				_manualSynth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
			}
		});

		// 通道状态变化，清除缓存以强制下次触发时重新应用
		_channelStateAppliedToManual.TryRemove(virtualId, out _);
	}

	/// <summary>
	/// 清空所有运行时乐器覆盖并撤销合成器上残留的覆盖音色（同曲续播快路径不经过 LoadMidiFile）。
	/// 调用方清空后按持久化配置重新下发需要的覆盖。
	/// </summary>
	public void clear_track_channel_instruments()
	{
		var previousVirtualIds = new List<int>(_virtualChannelInstruments.Keys);
		_trackChannelInstruments.Clear();
		_virtualChannelInstruments.Clear();
		if (previousVirtualIds.Count == 0)
		{
			return;
		}
		WithSynthLock(() =>
		{
			foreach (var virtualId in previousVirtualIds)
			{
				int bank = _virtualChannelCurrentBank.TryGetValue(virtualId, out var b) ? b : 0;
				int program = _virtualChannelCurrentProgram.TryGetValue(virtualId, out var p) ? p : 0;
				if (_synth != null)
				{
					_synth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
					_synth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
				}
				if (_manualSynth != null)
				{
					_manualSynth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
					_manualSynth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
				}
			}
		});
		foreach (var virtualId in previousVirtualIds)
		{
			_channelStateAppliedToManual.TryRemove(virtualId, out _);
		}
	}

	/// <summary>
	/// 移除单个 (track, channel) 的运行时覆盖，并把合成器通道恢复为指定的原始乐器。
	/// 与 set_track_channel_instrument 的区别是不会把原始值重新登记为覆盖，
	/// 否则之后 MIDI 自身的 Program Change 会被覆盖表拦截。
	/// </summary>
	public void reset_track_channel_instrument(int trackIndex, int channel, int bank, int program)
	{
		if (_trackChannelInstruments.TryGetValue(trackIndex, out var trackMap))
		{
			trackMap.TryRemove(channel, out _);
			if (trackMap.IsEmpty)
			{
				_trackChannelInstruments.TryRemove(trackIndex, out _);
			}
		}
		var virtualId = trackIndex * 16 + channel;
		_virtualChannelInstruments.TryRemove(virtualId, out _);
		_virtualChannelCurrentBank[virtualId] = bank;
		_virtualChannelCurrentProgram[virtualId] = program;
		WithSynthLock(() =>
		{
			if (_synth != null)
			{
				_synth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
				_synth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
			}
			if (_manualSynth != null)
			{
				_manualSynth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
				_manualSynth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
			}
		});
		_channelStateAppliedToManual.TryRemove(virtualId, out _);
	}

	/// <summary>
	/// 读取用户为 (track, channel) 指定的乐器覆盖。
	/// 返回**空字典**表示"没有覆盖记录"——调用方（如 TrackView 的乐器显示）应回落到
	/// MIDI 解析出的原始乐器；{bank:0, program:0} 表示用户显式覆盖成了钢琴，两者必须可区分。
	/// （历史上这里对缺失项返回 {0,0}，与"显式设成钢琴"无法区分，显示侧于是把所有
	/// 未覆盖轨道都显示成钢琴。）
	/// </summary>
	public Godot.Collections.Dictionary get_track_channel_instrument(int trackIndex, int channel)
	{
		if (_trackChannelInstruments.TryGetValue(trackIndex, out var trackMap)
				&& trackMap.TryGetValue(channel, out var info))
		{
			return new Godot.Collections.Dictionary
			{
				{ "bank", info.bank },
				{ "program", info.program }
			};
		}

		return new Godot.Collections.Dictionary();
	}

	public Godot.Collections.Array get_presets_list()
	{
		var presets = new Godot.Collections.Array();
		if (_soundFont == null)
		{
			return presets;
		}

		foreach (var preset in _soundFont.PresetArray)
		{
			var entry = new Godot.Collections.Dictionary
			{
				{ "bank", preset.BankNumber },
				{ "program", preset.PatchNumber },
				{ "name", preset.Name }
			};
			presets.Add(entry);
		}

		return presets;
	}

	public string get_preset_name(int program, int bank = 0)
	{
		if (_soundFont == null)
		{
			return "";
		}

		foreach (var preset in _soundFont.PresetArray)
		{
			if (preset.BankNumber == bank && preset.PatchNumber == program)
			{
				return preset.Name;
			}
		}

		return "";
	}

	public void set_manually_controlled_notes(Godot.Collections.Dictionary manuallyControlled)
	{
		// 【TMX-005】快照重建契约：播放中禁止重建。
		// 音频线程在播放中持有旧快照并修改内部计数，重建只能在非播放状态进行。
		if (playing)
		{
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] set_manually_controlled_notes ignored while playing (snapshot rebuild not allowed)");
			return;
		}

		// 新格式：{track_index: {channel: {pitch: {start_tick: true}}}}
		// 旧格式：{channel: {pitch: true}}
		var newFilters = new Dictionary<long, ManualFilterState>();
		foreach (var key in manuallyControlled.Keys)
		{
			var level1Variant = (Variant)manuallyControlled[key];
			if (level1Variant.VariantType != Variant.Type.Dictionary)
			{
				continue;
			}
			var level1Dict = level1Variant.AsGodotDictionary();

			if (!TryConvertToInt(key, out var outerKey))
			{
				continue;
			}
			var isNewFormat = false;

			// 探测新格式：level1 的 value 仍是 Dictionary（channel -> pitchMap）
			foreach (var level1Key in level1Dict.Keys)
			{
				var level2Variant = (Variant)level1Dict[level1Key];
				if (level2Variant.VariantType == Variant.Type.Dictionary)
				{
					isNewFormat = true;
				}
				break;
			}

			if (isNewFormat)
			{
				var trackIndex = outerKey;
				foreach (var channelKey in level1Dict.Keys)
				{
					var pitchMapVariant = (Variant)level1Dict[channelKey];
					if (pitchMapVariant.VariantType != Variant.Type.Dictionary)
					{
						continue;
					}
					var pitchMap = pitchMapVariant.AsGodotDictionary();

					if (!TryConvertToInt(channelKey, out var channel))
					{
						continue;
					}
					var virtualChannel = trackIndex * 16 + channel;

					foreach (var pitchKey in pitchMap.Keys)
					{
						if (TryConvertToInt(pitchKey, out var pitch))
						{
							var startTickMapVariant = (Variant)pitchMap[pitchKey];
							AddManualFilterCountsByTick(newFilters, virtualChannel, pitch, startTickMapVariant);
						}
					}
				}
			}
			else
			{
				// 旧格式兼容：outerKey 即 channel，默认 track=0
				var channel = outerKey;
				var virtualChannel = channel;

				foreach (var pitchKey in level1Dict.Keys)
				{
					if (TryConvertToInt(pitchKey, out var pitch))
					{
						// 旧格式只有 bool，保持"全局屏蔽该音高"语义
						AddManualFilterCount(newFilters, virtualChannel, pitch, MessageHandlerContext.ManualWildcardTick, int.MaxValue / 4);
					}
				}
			}
		}

		// 【TMX-005】不可变快照：构建完成后一次性交换引用（volatile 写）。
		// 音频线程在每条消息里只捕获一次引用、只读字典结构（内部计数仅音频线程改）。
		_manualFilterRegistry.Filters = newFilters;
	}

	private void AddManualFilterCount(Dictionary<long, ManualFilterState> filters, int virtualChannel, int pitch, int tick, int count)
	{
		if (count <= 0)
		{
			return;
		}

		var key = MessageHandlerContext.MakeManualFilterKey(virtualChannel, pitch);
		if (!filters.TryGetValue(key, out var state))
		{
			state = new ManualFilterState();
			filters[key] = state;
		}

		var current = state.PendingManualOnsByTick.ContainsKey(tick) ? state.PendingManualOnsByTick[tick] : 0;
		if (current > int.MaxValue - count)
		{
			state.PendingManualOnsByTick[tick] = int.MaxValue;
		}
		else
		{
			state.PendingManualOnsByTick[tick] = current + count;
		}
	}

	private void AddManualFilterCountsByTick(Dictionary<long, ManualFilterState> filters, int virtualChannel, int pitch, Variant startTickMapVariant)
	{
		if (startTickMapVariant.VariantType == Variant.Type.Dictionary)
		{
			var tickDict = startTickMapVariant.AsGodotDictionary();
			foreach (var tickKey in tickDict.Keys)
			{
				if (!TryConvertToInt(tickKey, out var tick))
				{
					continue;
				}

				var entry = (Variant)tickDict[tickKey];
				var count = 0;
				switch (entry.VariantType)
				{
					case Variant.Type.Bool:
						count = entry.AsBool() ? 1 : 0;
						break;
					case Variant.Type.Int:
						count = Math.Max(0, (int)entry.AsInt64());
						break;
					case Variant.Type.Float:
						count = Math.Max(0, (int)Math.Round(entry.AsDouble()));
						break;
					default:
						count = 1;
						break;
				}

				AddManualFilterCount(filters, virtualChannel, pitch, tick, count);
			}
			return;
		}

		if (startTickMapVariant.VariantType == Variant.Type.Bool)
		{
			if (startTickMapVariant.AsBool())
			{
				AddManualFilterCount(filters, virtualChannel, pitch, MessageHandlerContext.ManualWildcardTick, 1);
			}
			return;
		}

		if (startTickMapVariant.VariantType == Variant.Type.Int)
		{
			AddManualFilterCount(filters, virtualChannel, pitch, MessageHandlerContext.ManualWildcardTick, Math.Max(0, (int)startTickMapVariant.AsInt64()));
			return;
		}

		if (startTickMapVariant.VariantType == Variant.Type.Float)
		{
			AddManualFilterCount(filters, virtualChannel, pitch, MessageHandlerContext.ManualWildcardTick, Math.Max(0, (int)Math.Round(startTickMapVariant.AsDouble())));
			return;
		}

		AddManualFilterCount(filters, virtualChannel, pitch, MessageHandlerContext.ManualWildcardTick, 1);
	}

	private static bool TryConvertToInt(object value, out int result)
	{
		result = 0;

		if (value == null)
		{
			return false;
		}

		if (value is int intValue)
		{
			result = intValue;
			return true;
		}

		if (value is long longValue)
		{
			result = (int)longValue;
			return true;
		}

		if (value is float floatValue)
		{
			result = (int)floatValue;
			return true;
		}

		if (value is double doubleValue)
		{
			result = (int)doubleValue;
			return true;
		}

		if (value is string stringValue)
		{
			return int.TryParse(stringValue, out result);
		}

		if (value is Variant variantValue)
		{
			switch (variantValue.VariantType)
			{
				case Variant.Type.Int:
					result = (int)variantValue.AsInt64();
					return true;
				case Variant.Type.Float:
					result = (int)variantValue.AsDouble();
					return true;
				case Variant.Type.String:
					return int.TryParse(variantValue.AsString(), out result);
				default:
					return false;
			}
		}

		return false;
	}

	public void trigger_note_on(int pitch, int velocity, int channel)
	{
		trigger_note_on(pitch, velocity, channel, 0);
	}

	// 【TEMP DIAG】首触卡顿定位：前 5 次 trigger_note_on 耗时（验证后移除）
	private int _diag_trigger_count = 0;

	public void trigger_note_on(int pitch, int velocity, int channel, int trackIndex)
	{
		// 【TEMP DIAG】首触卡顿定位（验证后移除）
		var diagSw = System.Diagnostics.Stopwatch.StartNew();
		var virtualId = trackIndex * 16 + channel;
		var volume = _virtualChannelVolumes.TryGetValue(virtualId, out var vol) ? vol : 1.0f;
		var scaledVelocity = Math.Clamp((int)Math.Round(velocity * volume), 0, 127);

		if (_mutedVirtualChannels.ContainsKey(virtualId) || scaledVelocity == 0)
		{
			diagSw.Stop();
			return;
		}

		// 应用通道状态（Bank/Program/CC等），缓存确保仅首次触发时生效
		ApplyChannelStateToManualSynth(virtualId);

		if (_audioOutput != null)
		{
			// 正常路径：无锁入队，音频线程在 FillPcmDataDirect 中处理
			_audioOutput.EnqueueNoteOn(virtualId, pitch, scaledVelocity);
			// 确保 audio device 已启动：非播放状态（如 DelayAdjust 校准）下 _Process 不渲染，
			// audio device 可能处于停止状态，入队的音符不会被消费。此处强制启动。
			RequestAudioOutputPlay();
		}
		else
		{
			// 回退路径：音频输出未就绪，直接调用合成器
			var synth = (_useSeparateSynthForManual && _manualSynth != null) ? _manualSynth : _synth;
			synth?.NoteOn(virtualId, pitch, scaledVelocity);
		}

		diagSw.Stop();
		if (_diag_trigger_count < 5)
		{
			_diag_trigger_count++;
			ThreadSafeLog.Print($"[TapDiag] trigger_note_on#{_diag_trigger_count} pitch={pitch} vel={scaledVelocity} ch={virtualId} elapsed={diagSw.Elapsed.TotalMilliseconds:F3}ms");
		}
	}

	/// <summary>
	/// 批量触发手动音符（演奏模式一次判定只做一次跨语言调用，避免逐 original note 的 GDScript→C# 开销）。
	/// events: Array[Dictionary]，每项 {pitch:int, velocity:int, channel:int, track_index:int}。
	/// 语义与 trigger_note_on 完全一致（音量/静音过滤、通道状态应用、无锁入队）。
	/// </summary>
	public void trigger_notes_on(Godot.Collections.Array events)
	{
		foreach (var ev in events)
		{
			if (ev.VariantType != Variant.Type.Dictionary)
			{
				continue;
			}
			var dict = ev.AsGodotDictionary();
			var pitch = dict.TryGetValue("pitch", out var p) && p.VariantType == Variant.Type.Int ? (int)p.AsInt64() : 0;
			var velocity = dict.TryGetValue("velocity", out var v) && v.VariantType == Variant.Type.Int ? (int)v.AsInt64() : 0;
			var channel = dict.TryGetValue("channel", out var c) && c.VariantType == Variant.Type.Int ? (int)c.AsInt64() : 0;
			var track = dict.TryGetValue("track_index", out var t) && t.VariantType == Variant.Type.Int ? (int)t.AsInt64() : 0;
			trigger_note_on(pitch, velocity, channel, track);
		}
	}

	/// <summary>
	/// 预热手动音符触发路径（无声音、无副作用）。
	/// 对每个 (track, channel) 在独立手动合成器上预建通道并走一遍 ProcessMidiMessage + NoteOn(velocity=1)+NoteOff：
	/// - 预热 JIT：Synthesizer.NoteOn/NoteOff、Voice.Start、preset 查找、通道分配
	/// - 不写任何共享状态（_virtualChannelInstruments/镜像字典等），不触碰音频输出，
	///   手动合成器仅在 _manualActiveVoiceCount > 0（经 EnqueueNoteOn 入队）时才被音频回调渲染，直接调用必然静音。
	/// 由 PlayView 在歌曲信息面板展示期（主线程本就可阻塞）调用，把首次点击的一次性成本移到开局前。
	/// trackChannelInstruments: {track_index: {channel: {bank:int, program:int}}}（可选，用于预建歌曲实际用到的通道）
	/// </summary>
	public void warmup_manual_path(Godot.Collections.Dictionary trackChannelInstruments)
	{
		// 单独合成器模式才预热：若手动与自动共用同一合成器，直接 NoteOn 会在自动合成器上
		// 产生会被音频回调渲染的残余 voice（即使立即 NoteOff 也可能留下短暂声音）
		if (_manualSynth == null || _synth == null || _manualSynth == _synth)
		{
			return;
		}

		if (trackChannelInstruments.Count == 0)
		{
			// 无乐器表：预热默认钢琴通道（JIT + 通道分配，兜底）
			_manualSynth.NoteOn(0, 60, 1);
			_manualSynth.NoteOff(0, 60);
			return;
		}

		foreach (var trackKey in trackChannelInstruments.Keys)
		{
			if (!TryConvertToInt(trackKey, out var track))
			{
				continue;
			}
			var channelsVariant = (Variant)trackChannelInstruments[trackKey];
			if (channelsVariant.VariantType != Variant.Type.Dictionary)
			{
				continue;
			}
			var channels = channelsVariant.AsGodotDictionary();
			foreach (var chKey in channels.Keys)
			{
				if (!TryConvertToInt(chKey, out var channel))
				{
					continue;
				}
				var infoVariant = (Variant)channels[chKey];
				if (infoVariant.VariantType != Variant.Type.Dictionary)
				{
					continue;
				}
				var info = infoVariant.AsGodotDictionary();
				var bank = info.TryGetValue("bank", out var b) && b.VariantType == Variant.Type.Int ? (int)b.AsInt64() : 0;
				var program = info.TryGetValue("program", out var pr) && pr.VariantType == Variant.Type.Int ? (int)pr.AsInt64() : 0;
				var virtualId = track * 16 + channel;
				// NoteOn/NoteOff 直接动 voices 数组，而音频回调正在同一手动合成器上 Render：
				// 与回调互斥后再写（本方法在打歌预卷期由主线程调用，那时设备已在跑）。
				WithSynthLock(() =>
				{
					_manualSynth.ProcessMidiMessage(virtualId, 0xB0, 0x00, bank);
					_manualSynth.ProcessMidiMessage(virtualId, 0xC0, program, 0);
					_manualSynth.NoteOn(virtualId, 60, 1);
					_manualSynth.NoteOff(virtualId, 60);
				});
			}
		}
	}

	public void trigger_note_off(int pitch, int _velocity, int channel)
	{
		trigger_note_off(pitch, _velocity, channel, 0);
	}

	public void trigger_note_off(int pitch, int _velocity, int channel, int trackIndex)
	{
		var virtualId = trackIndex * 16 + channel;

		if (_audioOutput != null)
		{
			// 正常路径：无锁入队
			_audioOutput.EnqueueNoteOff(virtualId, pitch);
		}
		else
		{
			// 回退路径：直接调用合成器
			var synth = (_useSeparateSynthForManual && _manualSynth != null) ? _manualSynth : _synth;
			synth?.NoteOff(virtualId, pitch);
		}
	}

	public void stop_channel_notes(int channel)
	{
		// 归零控制器（CC123 All Notes Off）会改合成器 voices → 必须与音频回调互斥
		WithSynthLock(() => _synth?.ProcessMidiMessage(channel, 0xB0, 0x7B, 0));
	}

	private void stop_channel_notes_manual(int channel)
	{
		WithSynthLock(() => _manualSynth?.ProcessMidiMessage(channel, 0xB0, 0x7B, 0));
	}

	// Note: set_track_channel_mute with three parameters
	public void set_track_channel_mute(int trackIndex, int channel, bool muted)
	{
		var virtualId = trackIndex * 16 + channel;
		if (muted)
		{
			_mutedVirtualChannels.TryAdd(virtualId, 0);
			stop_channel_notes(virtualId);
			stop_channel_notes_manual(virtualId);
		}
		else
		{
			_mutedVirtualChannels.TryRemove(virtualId, out _);
		}
	}

	/// <summary>该 (track, channel) 当前是否处于运行时静音（持久化静音 + solo + 手动静音的并集）</summary>
	public bool is_track_channel_muted(int trackIndex, int channel)
	{
		return _mutedVirtualChannels.ContainsKey(trackIndex * 16 + channel);
	}

	// Legacy overload for backward compatibility (assumes track 0)
	public void set_track_channel_mute(int channel, bool muted)
	{
		set_track_channel_mute(0, channel, muted);
	}

	// ===================== 接口实现：兼容性包装方法 =====================
	
	// 【已删除 load_midi(string filePath)】原"stop + set_file"半吊子入口（不应用配置、
	// 不起播，配置与起播全靠调用方补）随前台路径统一删除：TrackView / PlayView 的
	// "载入 + 应用配置 + 起播"收敛到统一入口 play_song(SongMode)（Transport.cs），
	// 经 LoadAndPlayCore 完成 stop → _file → LoadMidiFile → apply_chart_audio_config
	// → 起播。原注释记载的纪律（必须先 stop、用底层 stop 不广播）由 core 首句兑现。
	/// <summary>暂停播放 (接口方法)</summary>
	public void pause()
	{
		// 暂停态必须只在这里翻转（单一来源）：媒体键 "play"、UI 状态策略都靠它判断
		// "是不是被暂停了、该不该恢复"。只在 pause_with_vocal 里设会漏掉内部调用（如
		// 切到非播放页），表现为"暂停后按继续没反应"。
		// 暂停位置取当前判定钟（与画面显示一致）。若改用渲染钟重算，恢复时判定钟按
		// audioRef 重锚会多出外推量，音符会在继续瞬间往前跳一段。
		bool wasPaused = _paused;
		_paused = true;
		if (!wasPaused)
		{
			_pausedLatencyMs = 0.0;
		}
		if (_sequencer != null && _sequencerStarted)
		{
			if (!wasPaused)
			{
				double deviceLatencyMs = (_audioOutput != null && _audioOutput.IsPlaying)
					? _audioOutput.GetLatencyMs() : 0.0;
				_lastPositionMs = get_position_ms();
				_pausedNetPositionMs = _lastPositionMs;
				if (_lastPositionMs > 0.0)
				{
					// 净位置 + 输出延迟补偿 = 暂停前判定钟读取时的原始位置。
					// 补偿统一按稳定态计算（不取变速过渡中的插值），与 resume/seek 的补偿口径一致。
					_pausedLatencyMs = deviceLatencyMs;
					_pausedRawPositionMs = _lastPositionMs + deviceLatencyMs * (double)_sequencer.Speed;
				}
				else
				{
					// 位置被钳在 0（开局/预卷提前起播）时净位置丢失了原始信息，取渲染位置
					double rawMs = get_raw_position_ms();
					_pausedLatencyMs = (_audioOutput != null && _audioOutput.IsPlaying)
						? _audioOutput.GetLatencyMs() : 0.0;
					_pausedRawPositionMs = Math.Max(0.0, rawMs);
				}
			}
		}
		else if (!wasPaused)
		{
			_pausedNetPositionMs = _lastPositionMs;
			_pausedRawPositionMs = Math.Max(0.0, _lastPositionMs);
		}
		_speedLatencyCompDurationMs = 0.0;
		InvalidateJudgeClock();  // 恢复时按暂停后的音频参考重建锚点
		playing = false;
		_resetAudioWatchdog();
		if (_sequencer != null)
		{
			// 线程模型：系统时钟模式下音频线程在 GetSystemClockPosition 中读取
			// isPaused/clockBasePosition/clockBaseTimestamp，Pause 写这些字段必须与回调渲染互斥。
			WithSynthLock(() =>
			{
				_sequencer.Pause();
				// 释放正在响的声部（发 NoteOff，走 release 包络自然衰减），避免暂停时
				// 已进入延音阶段的音符（长音/管风琴）因永远收不到 NoteOff 而持续鸣响。
				_synth?.NoteOffAll(false);
				if (_useSeparateSynthForManual && _manualSynth != null)
					_manualSynth.NoteOffAll(false);
			});
		}
		// 暂停时停掉设备：否则回调仍以约 187 次/秒渲染静音，后台停留时是纯发热。
		// ma_bridge_stop 会等待回调完成，必须在 _synthLock 之外调用（同 stop()）。
		_audioOutput?.Stop();
		// ThreadSafeLog.Print($"[MeltySynthPlayer] pause() called - _sequencerStarted: {_sequencerStarted}");
		// 保持 sequencer 状态，不重置位置

		// 记录暂停时的音源代际与在响音符，供 resume() 决定是否重发以延续长音
		_pausedSoundfontGen = _soundfontGeneration;
		lock (_activeNotesLock)
		{
			_restoreHeldNotes = _activeNotes.Count > 0;
		}
	}

	/// <summary>恢复播放 (接口方法)。返回 true 表示已真正续播，false 表示音源未就绪、已推迟到加载完成后续播。</summary>
	public bool resume()
	{
		bool wasPaused = _paused;
		_paused = false;
		_pausedRepairPending = false;
		_resetAudioWatchdog();
		// 以暂停位置直接重建判定钟：首次读取时 renderedMs 仍是暂停时的旧值，
		// 若让音频参考重锚会多出外推量，恢复瞬间音符前跳。
		// 重锚值必须是未扣设备延迟的原始位置；暂停位置经 get_position_ms() 已扣过延迟，
		// 直接用会再扣一次导致恢复瞬间音符回跳。暂停期间若发生过 seek/换曲则不沿用旧原始值。
		double resumeAnchorMs = _lastPositionMs;
		if (wasPaused && _lastPositionMs == _pausedNetPositionMs)
		{
			resumeAnchorMs = _pausedRawPositionMs;
		}
		// 音源后台加载/切换尚未完成（_sequencer 可能仍是旧合成器）：不在旧合成器上续播，
		// 改为记录意图，待 FinalizeSoundfontLoad 用新合成器续播，避免切换瞬间静音。
		// 延后期间判定钟保持作废，位置冻结在音频参考上，避免延迟项为 0 时向前跳。
		if (!_sfFinalized && (_sfLoadThread != null || _sfParseDone))
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] SoundFont still loading/switching, deferring resume() until finalized");
			_pendingPlayAfterLoad = true;
			playing = true;
			return false;
		}
		_speedLatencyCompDurationMs = 0.0;
		ReanchorJudgeClock(resumeAnchorMs);
		PrepareAudioOutputForPlaybackStart();
		if (_midiFile != null && _sequencer != null)
		{
			// 线程模型：同 pause()，Resume 重设墙钟锚点，必须与回调渲染互斥
			WithSynthLock(() =>
			{
				if (!_sequencerStarted)
				{
					// 音源重载后新 sequencer 从未 Play 过：Resume() 是空操作，
					// 位置/渲染钟全部静止（进度条冻结、MIDI 静音），必须先启动
					_sequencer.Play(_midiFile, false);
					_sequencerStarted = true;
					_hasEnteredTimeline = true;
					ApplySequencerSpeedLocked();
					ApplyInstrumentOverridesToSynth();
				}
				else
				{
					_sequencer.Resume();
					ApplySequencerSpeedLocked();
				}
			});

			playing = true;
			// 同 play()：兜底撤掉可能残留的换曲静默门
			EndSongSwapSilence();
			_audioOutput?.Play();
			// 暂停期间音频栈/端点可能已失效，旧流 ma_bridge_start 会直接失败；
			// 此时就地整桥重建并拉起新流，避免恢复后一直静音。
			if (_audioOutput != null && _audioOutput.AudioStartFailed)
			{
				ThreadSafeLog.Print("[MeltySynthPlayer] resume(): audio start failed, rebuilding bridge");
				RecreateAudioOutputBridge();
				if (_audioOutput != null && !_audioOutput.IsPlaying)
				{
					_audioOutput.Play();
				}
			}

			// 续播人声：暂停会停掉人声解码，重建桥后旧桥的播放状态也不再保留，
			// 这里按人声偏移门控显式恢复，避免只有伴奏出声。
			if (_audioOutput is MiniaudioAudioOutputBridge maResume && maResume.IsVocalLoaded)
			{
				double off = get_vocal_offset_ms();
				if (_vocalDisabledByUser || _vocalMutedBySpeed || _vocalSeekSuspended)
				{
					maResume.PauseVocal();
				}
				else if (off >= 0.0 || get_raw_position_ms() >= -off)
				{
					maResume.ResumeVocal();
				}
				else
				{
					maResume.PauseVocal();
					maResume.ResetVocalOffsetGate();
				}
			}

			// 续播：把暂停瞬间仍在响的音符重新触发（经管道，乐器覆盖等仍生效），
			// 其后续 NoteOff 会由原序列器按时发出自然收尾。音源已切换（代际不符）则不重发。
			if (_restoreHeldNotes && _soundfontGeneration == _pausedSoundfontGen)
			{
			List<(int ch, int key, int vel)> toRestore = new List<(int, int, int)>();
			lock (_activeNotesLock)
			{
				foreach (var kv in _activeNotes)
					toRestore.Add((kv.Key.Item1, kv.Key.Item2, kv.Value));
			}
				foreach (var n in toRestore)
				{
					OnSendMessage(_synth, n.ch, 0x90, n.key, n.vel, 0);
				}
				_restoreHeldNotes = false;
			}
			return true;
		}
				return false;
	}

	/// <summary>跳转到指定位置 (接口别名)</summary>
	public void seek(float positionMs)
	{
		seek_ms((double)positionMs);
	}

	/// <summary>按视觉位置跳转（接口别名）。</summary>
	public void seek_visual(float visualPositionMs)
	{
		seek_visual_ms((double)visualPositionMs);
	}

	/// <summary>
	/// 按视觉位置跳转（已扣视觉校准延迟、未扣设备输出延迟）。
	/// 回放等按显示时钟定位的路径使用；换算成净位置后交给 seek_ms 统一定位。
	/// </summary>
	public void seek_visual_ms(double visualPositionMs)
	{
		if (double.IsNaN(visualPositionMs) || double.IsInfinity(visualPositionMs))
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] seek_visual rejected non-finite value: {visualPositionMs}");
			return;
		}
		if (_midiFile == null || _sequencer == null)
		{
			return;
		}
		double netTarget = Math.Max(0.0, visualPositionMs + _audioDelayMs);
		seek_ms(netTarget);
	}

	/// <summary>获取总时长 (接口方法)</summary>
	public float get_duration_ms()
	{
		if (_midiFile == null)
		{
			return 0.0f;
		}
		// MeltySynth 的 MidiFile.Length 是 TimeSpan 类型
		return (float)(_midiFile.Length.TotalMilliseconds);
	}

	/// <summary>检查是否正在播放 (接口方法)</summary>
	public bool is_playing()
	{
		return playing;
	}

	/// <summary>音频输出设备是否可用（设备已启动且未发生起播失败）。</summary>
	public bool get_audio_output_healthy()
	{
		return _audioOutput != null && _audioOutput.IsPlaying && !_audioOutput.AudioStartFailed;
	}

	/// <summary>音频设备是否已失效。设备正常停止时返回 false，仅供结算健康门使用。</summary>
	public bool is_audio_output_failed()
	{
		return _audioOutput != null && _audioOutput.AudioStartFailed;
	}

	/// <summary>暂停期间只修复音频设备而不恢复传输播放。失败时保留待修复标记，
	/// 由 _Process 周期重试；成功后发 audio_device_recovered 供上层决定何时继续。</summary>
	public bool repair_audio_output_while_paused()
	{
		if (_audioOutput != null && !_audioOutput.AudioStartFailed)
		{
			return true;
		}
		_pausedRepairPending = true;
		_nextPausedRepairMs = Godot.Time.GetTicksMsec() + 1000.0;
		if (_audioOutput == null)
		{
			EnsureAudioInitialized();
		}
		else if (_audioOutput.AudioStartFailed)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] repairing paused audio output");
			RecreateAudioOutputBridge(resumeOutput: false);
		}
		var ok = _audioOutput != null && _audioOutput.ProbeDeviceStart();
		if (ok)
		{
			_pausedRepairPending = false;
			EmitSignal(SignalName.audio_device_recovered, true);
		}
		return ok;
	}

	// ===================== 私有辅助方法 =====================

	/// <summary>
	/// 使用 Godot FileAccess 读取文件为 MemoryStream
	/// 解决 Android 上 res:// 路径无法通过 System.IO 访问的问题
	/// </summary>
	private MemoryStream OpenFileAsStream(string path, bool preferSystemIo = false)
	{
		// preferSystemIo：后台换曲线程专用。Godot 文件 API 有全局锁，而熄屏时主线程可能正
		// 持锁被冻结，后台线程再调就永久阻塞 —— 表现为"设备已停、不切歌、彻底静音"。
		//
		// 【user:// 也必须走 System.IO】桌面端 ChartDb 存的谱面路径就是 `user://files/Charts/...`，
		// 若只对"绝对路径"用 System.IO，后台换曲在桌面上依旧会落到 Godot FileAccess ——
		// 正是要避免的那种死锁。GlobalizeNativePath 只用主线程 _Ready 缓存的前缀做字符串拼接
		// （任意线程可用），故这里先把 user:// 转成原生路径再读。
		// res:// 例外：Android 上它在 APK/PCK 内，只能由引擎读。
		if (path.StartsWith("res://"))
		{
			// 内置谱面 MIDI：优先使用主线程预取的托管字节（后台换曲线程也能安全读取）
			if (TryGetCachedResMidiBytes(path, out var cachedResBytes))
			{
				return new MemoryStream(cachedResBytes);
			}
			if (preferSystemIo)
			{
				// 后台换曲线程不得调用 Godot FileAccess（引擎全局锁）；未预取时安全失败，不阻塞
				throw new FileNotFoundException($"Builtin res:// file not prefetched on main thread: {path}");
			}
		}
		if (preferSystemIo && !path.StartsWith("res://"))
		{
			string nativePath = GlobalizeNativePath(path);
			if (!string.IsNullOrEmpty(nativePath) && !nativePath.StartsWith("res://") && !nativePath.StartsWith("user://"))
			{
				try
				{
					return new MemoryStream(System.IO.File.ReadAllBytes(nativePath));
				}
				catch (Exception e)
				{
					ThreadSafeLog.PrintErr($"[MeltySynthPlayer] System.IO read failed, falling back to Godot: {nativePath} ({e.Message})");
				}
			}
		}
		// res:// 路径在 Android 上嵌入 APK/PCK 中，必须通过 Godot FileAccess 读取
		// user:// 和绝对路径可以通过 System.IO 访问，但为统一起见全部用 Godot API
		var file = Godot.FileAccess.Open(path, Godot.FileAccess.ModeFlags.Read);
		if (file == null)
		{
			var error = Godot.FileAccess.GetOpenError();
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] Failed to open file via Godot FileAccess: {path} (error: {error})");
			
			// 回退：尝试 System.IO（仅对非 res:// 路径有效）
			if (!path.StartsWith("res://") && !path.StartsWith("user://"))
			{
				// ThreadSafeLog.Print($"[MeltySynthPlayer] Falling back to System.IO for path: {path}");
				return new MemoryStream(System.IO.File.ReadAllBytes(path));
			}
			throw new FileNotFoundException($"Cannot open file: {path} (Godot error: {error})");
		}
		
		var length = (long)file.GetLength();
		var bytes = file.GetBuffer(length);
		file.Close();
		// ThreadSafeLog.Print($"[MeltySynthPlayer] Loaded {length} bytes from: {path}");
		return new MemoryStream(bytes);
	}


	/// <summary>诊断：合成器锁当前是否被探针持住（供回归探针的等待线程自旋判断）。</summary>
	private volatile bool _diagSynthLockHeld = false;




	// 启动后台线程解析 SoundFont（纯 CPU：读文件 + 建合成器/序列器），解析完成置 _sfParseDone，	// 由主线程 _Process → FinalizeSoundfontLoad 完成合成器引用与音频桥绑定（必须主线程）。
	private void StartSoundfontLoadAsync(string path)
	{
		_sfParseDone = false;
		_sfFinalized = false;
		_sfLoadThread = new Thread(() => ParseSoundfontIntoPending(path));
		_sfLoadThread.IsBackground = true;
		_sfLoadThread.Start();
	}

	// worker 线程执行：只做纯 C# 解析，绝不碰 _audioOutput / EmitSignal（那些必须主线程）。
	private void ParseSoundfontIntoPending(string path)
	{
		try
		{
			using var stream = OpenFileAsStream(path);
			var soundFont = new SoundFont(stream);
			var settings = new SynthesizerSettings(_sampleRate)
			{
				MaximumPolyphony = max_polyphony,
				BlockSize = 256,
				EnableReverbAndChorus = false
			};
			var autoSynth = new Synthesizer(soundFont, settings);

			MessageHandlerContext msgCtx = _messageContext;
			List<IMidiMessageHandler> handlers;
			if (msgCtx == null)
			{
				msgCtx = new MessageHandlerContext(
					_virtualChannelCurrentBank, _virtualChannelCurrentProgram,
					_virtualChannelCc7, _virtualChannelCc11, _virtualChannelCc10,
					_virtualChannelPitchBend, _virtualChannelInstruments,
					_virtualChannelVolumes, _manualFilterRegistry,
					_mutedVirtualChannels, _channelStateAppliedToManual);
				handlers = new List<IMidiMessageHandler>
				{
					new ChannelStateMirrorHandler(msgCtx),
					new ManualNoteFilterHandler(msgCtx),
					new MuteFilterHandler(msgCtx),
					new InstrumentOverrideHandler(msgCtx),
					new VolumeScaleHandler(msgCtx),
					new SynthForwarderHandler()
				};
			}
			else
			{
				// 管道只构建一次：复用已有的 handler 快照
				handlers = new List<IMidiMessageHandler>(_handlers);
			}

			var sequencer = new MidiFileSequencer(autoSynth) { OnSendMessage = OnSendMessage };
			sequencer.SetSystemClockMode(_systemClockRequested);
			sequencer.SetDiagnosticsEnabled(false);

			Synthesizer manualSynth;
			if (_useSeparateSynthForManual)
			{
				var manualSettings = new SynthesizerSettings(_sampleRate)
				{
					MaximumPolyphony = Math.Max(16, max_polyphony / 4),
					BlockSize = 256,
					EnableReverbAndChorus = false
				};
				manualSynth = new Synthesizer(soundFont, manualSettings);
			}
			else
			{
				manualSynth = autoSynth;
			}

			lock (_sfLock)
			{
				_sfPendingSoundFont = soundFont;
				_sfPendingAuto = autoSynth;
				_sfPendingManual = manualSynth;
				_sfPendingSeq = sequencer;
				_sfPendingMsgCtx = msgCtx;
				_sfPendingHandlers = handlers;
			}
			_sfParseDone = true;
		}
		catch (Exception e)
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] background SoundFont parse failed: {e.Message}");
			_sfParseDone = true; // 标记完成（即便失败），由主线程 finalize 判定失败并输出
		}
	}

	// 主线程：把后台解析结果绑定到合成器与音频桥（音频相关 API 必须主线程）。
	private void FinalizeSoundfontLoad()
	{
		SoundFont soundFont;
		Synthesizer autoSynth, manualSynth;
		MidiFileSequencer sequencer;
		MessageHandlerContext msgCtx;
		List<IMidiMessageHandler> handlers;
		lock (_sfLock)
		{
			soundFont = _sfPendingSoundFont;
			autoSynth = _sfPendingAuto;
			manualSynth = _sfPendingManual;
			sequencer = _sfPendingSeq;
			msgCtx = _sfPendingMsgCtx;
			handlers = _sfPendingHandlers;
			_sfPendingSoundFont = null; _sfPendingAuto = null; _sfPendingManual = null;
			_sfPendingSeq = null; _sfPendingMsgCtx = null; _sfPendingHandlers = null;
		}
		if (soundFont == null)
		{
			// 后台解析失败（或产物不完整）：输出一次明确日志，并标记失败以停止 _Process 反复重试，
			// 后续重新下发同一音源仍可触发重试。
			if (!_sfLoadFailed)
			{
				_sfLoadFailed = true;
				ThreadSafeLog.PrintErr($"[MeltySynthPlayer] SoundFont load failed or produced no synthesizer: {_soundfont}");
			}
			return;
		}

		// 音源已重建：代际自增并使旧在响集合作废，避免把暂停时记录的旧音符注入新合成器
		// （设置→TrackView 切换音源后走 defer→play() 从头续播，不应残留旧音）。
		_soundfontGeneration++;
		_restoreHeldNotes = false;
		lock (_activeNotesLock)
		{
			_activeNotes.Clear();
		}

		_soundFont = soundFont;
		_autoSynth = autoSynth;
		_synth = autoSynth;
		_manualSynth = manualSynth;
		_sequencer = sequencer;
		ApplyPlaybackSpeedToSequencer();
		_messageContext = msgCtx;
		_handlers = handlers;

		// 【TMX-005】合成器重建后清理手动通道状态缓存
		_channelStateAppliedToManual.Clear();

	_sequencerStarted = false;
	_hasEnteredTimeline = false;

	// 纯 soundfont 重载（未重新 load_midi）时重新加载 MIDI 文件
		if (!string.IsNullOrEmpty(_file))
		{
			LoadMidiFile(_file, preservePlaybackSpeed: true);
		}

		// LoadMidiFile 清掉了轨道音量/静音/乐器覆盖；按当前谱面运行时配置完整重放一次
		// （与换曲、reload_soundfont_preserving_position 同一份实现），保证切音源后
		// 后端音色/音量与 UI 显示一致。pending 分支专供"换曲时 MIDI 未载入"的补应用，
		// 与这里的重放互斥：重放已覆盖时清掉 pending，避免同轮双跑。
		if (_midiFile != null && !string.IsNullOrEmpty(_currentKey))
		{
			apply_chart_audio_config(_currentKey,
				usePlayerVolumeConfig: _currentSongMode == (int)SongMode.Playlist);
			_pendingConfigChartKey = "";
		}
		else
		{
			ApplyPendingChartConfigIfAny();
		}

		_audioOutput?.SetSynthesizers(_sequencer, _autoSynth, _manualSynth, _useSeparateSynthForManual);
		_audioOutput?.SetVolume(_volumeLinear);
		_sfFinalized = true;
		LogSoundfontState("async finalize");
		EmitSignal(SignalName.soundfont_changed, _soundfont);
		EmitSignal(SignalName.soundfont_reload_completed);

		// 异步加载完成前若已请求播放，现在后端已就绪，自动续播
		if (_pendingPlayAfterLoad && _midiFile != null)
		{
			_pendingPlayAfterLoad = false;
			ThreadSafeLog.Print("[MeltySynthPlayer] Resuming deferred play() after soundfont finalize");
			play();
			// 广播"推迟的续播已真正开始"。
			// 【必须有】旧实现在 _on_backend_soundfont_changed 里发这个信号，消费方是 TrackView：
			// 音源重载期间 play()/resume() 会被推迟，TrackView 据此把"音符显示"一起延后，
			// 等本信号再打开。重构后信号只声明未发射 → TrackView 的等待永远不返回，
			// 表现为"从设置页返回 TrackView 后音符静止不动"。
			EmitSignal(SignalName.deferred_play_resumed);
		}
	}

	/// <summary>
	/// 按当前音源重建合成器，并**保住播放位置与播放态**。
	///
	/// 用途：`max_polyphony` 这类参数是合成器**创建期**参数（SynthesizerSettings），
	/// 改完必须重建音源才生效。旧的 GDScript 管理器是"置新值 → 重新加载音源"，
	/// 结果播放位置被清零、还要靠 TrackView 的续播逻辑补救（注释里抱怨过"先回到原位置又从头重播"）。
	/// 这里把"停设备 → 重建 → 重载谱面 → 重放配置 → 回到原位 → 恢复播放"一次做完，
	/// 不留"从头重播 / 静音停在原地"的窗口。
	/// </summary>
	public void reload_soundfont_preserving_position()
	{
		if (string.IsNullOrEmpty(_soundfont))
		{
			return;
		}
		// 已有一次音源加载在飞：不要去和后台解析线程抢合成器。
		// 它 finalize 时会按当时已更新的 max_polyphony 重建，并自行重载 MIDI + 补应用配置。
		if (!_sfFinalized && (_sfLoadThread != null || _sfParseDone))
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] reload_soundfont: async load in flight, deferring to finalize");
			return;
		}

		bool wasPlaying = playing;
		bool wasPaused = _paused;
		double pos = Math.Max(0.0, wasPlaying ? get_position_ms() : _lastPositionMs);
		ThreadSafeLog.Print($"[MeltySynthPlayer] reload_soundfont: preserving playing={wasPlaying} pos={pos:F0}ms");

		// 与音频回调互斥：先停设备（会等回调退出，故在锁外），再停 sequencer
		_audioOutput?.Stop();
		WithSynthLock(() =>
		{
			_sequencer?.Stop();
		});

		LoadSoundfont(_soundfont);

		if (!string.IsNullOrEmpty(_file))
		{
			LoadMidiFile(_file, preservePlaybackSpeed: true);
		}
		if (_midiFile != null && _sequencer != null)
		{
			WithSynthLock(() =>
			{
				_sequencer.Play(_midiFile, false);
				_sequencerStarted = true;
				ApplySequencerSpeedLocked();
				ApplyInstrumentOverridesToSynth();
			});
			// 谱面运行时配置：LoadMidiFile 已清空轨道状态，必须重放（与换曲走同一份实现）。
			// 音量来源沿用当前会话模式：播放器页读页面音量，试听/打歌读谱面配置。
			if (!string.IsNullOrEmpty(_currentKey))
			{
				apply_chart_audio_config(_currentKey,
					usePlayerVolumeConfig: _currentSongMode == (int)SongMode.Playlist);
			}
			// 位置恢复放在配置之后：此时人声解码器已按配置重新装载/归零，
			// seek_ms 会一并把人声重定位到同一位置。
			if (pos > 0.0)
			{
				seek_ms(pos);
			}
		}

		playing = wasPlaying;
		_paused = wasPaused;
		InvalidateJudgeClock();
		if (wasPlaying && !wasPaused)
		{
			RequestAudioOutputPlay();
		}
	}

	private void LoadSoundfont(string path)
	{
		if (string.IsNullOrEmpty(path))
		{
			return;
		}

		using var stream = OpenFileAsStream(path);
		_soundFont = new SoundFont(stream);
		// BlockSize=256 与回调周期对齐（Android 256帧@48k≈5.33ms/回调）。
		// 256 帧与回调周期对齐，把渲染量均摊到每次回调，降低设备缓冲欠载风险。
		var settings = new SynthesizerSettings(_sampleRate)
		{
			MaximumPolyphony = max_polyphony,
			BlockSize = 256,
			EnableReverbAndChorus = false
		};

		// ========== 创建两个独立的合成器 ==========
		// 自动播放合成器（用于 MIDI 序列器）
		_autoSynth = new Synthesizer(_soundFont, settings);
		_synth = _autoSynth;  // 兼容性：保持 _synth 指向自动合成器
		ThreadSafeLog.Print($"[MeltySynthPlayer] Created autoSynth: sampleRate={settings.SampleRate}, polyphony={settings.MaximumPolyphony}");

		// 初始化 OnSendMessage 拦截器管道（仅一次，字典引用持久有效）
		if (_messageContext == null)
		{
			_messageContext = new MessageHandlerContext(
				_virtualChannelCurrentBank, _virtualChannelCurrentProgram,
				_virtualChannelCc7, _virtualChannelCc11, _virtualChannelCc10,
				_virtualChannelPitchBend, _virtualChannelInstruments,
				_virtualChannelVolumes, _manualFilterRegistry,
				_mutedVirtualChannels, _channelStateAppliedToManual);
			var handlerList = new List<IMidiMessageHandler>
			{
				new ChannelStateMirrorHandler(_messageContext),
				new ManualNoteFilterHandler(_messageContext),
				new MuteFilterHandler(_messageContext),
				new InstrumentOverrideHandler(_messageContext),
				new VolumeScaleHandler(_messageContext),
				new SynthForwarderHandler()
			};
			// volatile 引用交换：音频线程只读一致快照，不会在迭代中被 Clear/Add 破坏
			_handlers = handlerList;
		}

		_sequencer = new MidiFileSequencer(_autoSynth)
		{
			OnSendMessage = OnSendMessage
		};
		// 创建时按请求状态恢复系统时钟模式（音源 / 采样率重建后不能静默回落到关闭）
		_sequencer.SetSystemClockMode(_systemClockRequested);
		_sequencer.SetDiagnosticsEnabled(false);
		ApplyPlaybackSpeedToSequencer();
		ThreadSafeLog.Print($"[MeltySynthPlayer] Created sequencer with autoSynth (system clock: {(_systemClockRequested ? "ON" : "OFF")})");

		// 手动音符合成器（独立，用于低延迟响应）
		if (_useSeparateSynthForManual)
		{
			// 手动音符合成器用较少的复音数（通常不需要太多并发音符）
			var manualSettings = new SynthesizerSettings(_sampleRate)
			{
				MaximumPolyphony = Math.Max(16, max_polyphony / 4),  // 至少 16 个复音
				BlockSize = 256,
				EnableReverbAndChorus = false
			};
			_manualSynth = new Synthesizer(_soundFont, manualSettings);
			// ThreadSafeLog.Print($"[MeltySynthPlayer] Created separate synthesizers: " +
			// 		$"auto={max_polyphony} voices, manual={manualSettings.MaximumPolyphony} voices");
		}
		else
		{
			_manualSynth = _autoSynth;  // 回退：使用同一个合成器
			// ThreadSafeLog.Print("[MeltySynthPlayer] Using single synthesizer for both auto and manual notes");
		}

		// 【TMX-005】合成器重建后清理手动通道状态缓存，并重新应用乐器覆盖：
		// 纯 soundfont 重载（未重新 load_midi）时，手动音符不再退回默认音色。
		_channelStateAppliedToManual.Clear();
		ApplyInstrumentOverridesToSynth();

	// 重置状态
	_sequencerStarted = false;
	_hasEnteredTimeline = false;

		// ========== 新架构：将合成器引用传递给音频桥接器 ==========
		_audioOutput?.SetSynthesizers(_sequencer, _autoSynth, _manualSynth, _useSeparateSynthForManual);
		_audioOutput?.SetVolume(_volumeLinear);
		LogSoundfontState("sync load");
		ThreadSafeLog.Print("[MeltySynthPlayer] Synthesizers passed to audio bridge");

		EmitSignal(SignalName.soundfont_changed, path);
		EmitSignal(SignalName.soundfont_reload_completed);
	}

	/// <summary>
	/// 装载一首 MIDI（换曲的唯一实现，前台与后台共用）。
	///
	/// 【每曲状态复位契约 —— 改这里之前先读这段】
	/// 任何"本曲"语义的状态都必须**在这里**复位，而不能只放在 <see cref="stop"/> 里。
	/// 原因：后台换曲（熄屏自动切歌）走的是 `AdvanceToNextInBackground → bridge.Stop() +
	/// LoadMidiFile(...)`，**根本不经过 stop()**。历史上这条差异连续造成过 4 个跨曲残留 bug：
	///   1. 待处理手动音符事件（设备停着不入队、下次起跑一次性补发 → 开局幽灵音）
	///   2. 独立手动合成器的 voices（不随 sequencer 重置 → 跨曲卡住的音）
	///   3. `_vocalDisabledByUser`（ApplyChartVocal 一进门就据它 UnloadVocal + return
	///      → 后台切歌后新歌**永远没有人声**）
	///   4. `_activeNotes` / `_restoreHeldNotes`（resume 只比对音源代际，而换曲不改代际
	///      → 后台切歌后暂停再续播会把旧曲的 NoteOn 重发到新曲 = 幽灵音）
	/// 故：新增"本曲"状态时，在这里加复位；只在 stop() 里加等于漏掉后台换曲。
	/// </summary>
	private void LoadMidiFile(string path, bool preferSystemIo = false, bool preservePlaybackSpeed = false)
	{
		if (string.IsNullOrEmpty(path))
		{
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] LoadMidiFile: path is null or empty");
			return;
		}

		// ThreadSafeLog.Print($"[MeltySynthPlayer] LoadMidiFile: {path}");

		if (_synth == null)
		{
			// 后台异步加载进行中：不要同步阻塞主线程（会卡 3-5s 且与后台线程竞争合成器），
			// 等待 FinalizeSoundfontLoad 完成后由它/load_midi 续接载入 MIDI。
			if (!_sfFinalized && (_sfLoadThread != null || _sfParseDone))
			{
				ThreadSafeLog.Print("[MeltySynthPlayer] SoundFont async loading; deferring MIDI load to finalize");
				return;
			}
			// 如果没有设置 soundfont，使用默认的
			if (string.IsNullOrEmpty(_soundfont))
			{
				_soundfont = "res://Resources/Soundfont/GeneralUser-GS.sf2";
			}
			// 后台换曲线程也会走到这里（_synth 为 null 意味着音源从未就绪）：
			// LoadSoundfont 内部走 Godot FileAccess（引擎调用），在冻结的主线程锁上会永久阻塞，
			// 故非主线程直接放弃，交给主线程下次 load_midi/重启流程处理。
			if (!ThreadSafeLog.IsMainThread)
			{
				ThreadSafeLog.PrintErr("[MeltySynthPlayer] LoadMidiFile on worker thread but synth is null; deferring to main thread");
				return;
			}
			LoadSoundfont(_soundfont);
		}

		// 再次检查，如果还是 null 说明 soundfont 加载失败
		if (_sequencer == null)
		{
			// LoadMidiFile 也会被后台换曲线程调用（AdvanceToNextInBackground），
			// 故此处不能走 GD.PushError（引擎调用，主线程冻结时会把后台线程卡住）
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] Failed to initialize synthesizer with soundfont: {_soundfont}");
			return;
		}

		// 同曲重载（如暂停菜单重试）复用已解析的不可变 MidiFile，省掉整份 .mid 读盘与解析
		MidiFile cachedMidi;
		string cachedPath;
		lock (_midiCacheLock)
		{
			cachedMidi = _midiFile;
			cachedPath = _midiFilePath;
		}
		bool reuseMidi = cachedMidi != null && cachedPath == path;
		if (!reuseMidi)
		{
			try
			{
				using var stream = OpenFileAsStream(path, preferSystemIo);
				var parsed = new MidiFile(stream);
				lock (_midiCacheLock)
				{
					_midiFile = parsed;
					_midiFilePath = path;
				}
			}
			catch (Exception ex)
			{
				// 解析失败时清空缓存，避免调用方把上一首的 _midiFile 当成本曲继续播放
				lock (_midiCacheLock)
				{
					_midiFile = null;
					_midiFilePath = "";
				}
				ThreadSafeLog.PrintErr($"[MeltySynthPlayer] LoadMidiFile failed: {path}: {ex.Message}");
				return;
			}
		}
		// 换曲同样丢弃遗留的手动音符事件（后台换曲路径不经过 stop()，故这里也要清）
		if (_audioOutput is MiniaudioAudioOutputBridge maClearNotes)
		{
			maClearNotes.ClearPendingNotes();
		}
		ResetManualVoices();
		// 【每曲状态：必须在这里清，不能只在 stop() 里清】
		// _vocalDisabledByUser 表示"用户在本曲里显式关掉了人声"，而 ApplyChartVocal 一进门就
		// 据它 UnloadVocal + return —— 若它跨曲残留，新歌的人声永远加载不出来。
		// stop() 里确实清了，但**后台换曲路径不经过 stop()**（它直接停设备 + LoadMidiFile），
		// 于是"熄屏自动切歌后新歌没人声"。LoadMidiFile 是两条路径的公共必经点。
		if (preservePlaybackSpeed)
		{
			// 音源重载同一首曲：保留倍速与倍速静音状态
			ApplyPlaybackSpeedToSequencer();
			UpdateVocalPlaybackSuppressed();
		}
		else
		{
			ResetPlaybackSpeedState(true);
			ApplyPlaybackSpeedToSequencer();
		}
		// 同理：曲终/换曲时旧曲的"在响音符"簿记也必须清。
		_activeNotesClearedOnLoad++;   // 每曲复位发生点（主线程装载路径）pause() 会据它决定续播是否重发
		// NoteOn（_restoreHeldNotes = _activeNotes.Count > 0），而 resume() 只比对**音源代际**
		// （换曲不会改变代际）→ 后台换曲后暂停再续播，会把旧曲的 NoteOn 重发到新曲的合成器上
		// = 新歌里冒出幽灵音。stop() 与 FinalizeSoundfontLoad 都清了，唯独换曲路径漏了。
		_restoreHeldNotes = false;
		lock (_activeNotesLock)
		{
			_activeNotes.Clear();
		}
		_activeNotesClearedOnLoad++;
		ThreadSafeLog.Print("[MeltySynthPlayer] per-song state reset on load (active notes cleared)");
	_sequencerStarted = false;  // 重置标志，等待 play() 调用
	_hasEnteredTimeline = false;  // 重置进入时间轴标志
	_lastPositionMs = 0.0;  // 清除上一首 MIDI 的位置残留
	_pausedRawPositionMs = 0.0;
	_pausedNetPositionMs = 0.0;
	_pausedLatencyMs = 0.0;
	_speedLatencyCompDurationMs = 0.0;
	_seekAnchorMs = double.NaN;
		// 换曲重置回绕基准：否则新曲起始位置相对旧曲回绕点大幅后退，
		// 会被音频回调误判为"又回绕了一次"，导致连续切歌
		if (_audioOutput is MiniaudioAudioOutputBridge maNewSong)
		{
			maNewSong.ResetEndOfSequence();
		}
		
		// 清理旧的乐器覆盖配置，防止状态在不同 MIDI 之间错误延续
		_trackChannelInstruments.Clear();
		_virtualChannelInstruments.Clear();
		// 清理虚拟通道的音量/CC/音色等状态，防止旧歌配置残留到新歌
		_virtualChannelVolumes.Clear();
		_virtualChannelCurrentBank.Clear();
		_virtualChannelCurrentProgram.Clear();
		_virtualChannelCc7.Clear();
		_virtualChannelCc11.Clear();
		_virtualChannelCc10.Clear();
		_virtualChannelPitchBend.Clear();
		_mutedVirtualChannels.Clear();
		_channelStateAppliedToManual.Clear();
		// 清理手动控制音符过滤器，防止上一首歌的 manual control 标记残留到新歌
		// PlayView._finish_generate_game_sequences 会根据 play_mode 重新下发
		_manualFilterRegistry.Filters = new Dictionary<long, ManualFilterState>();
		// ThreadSafeLog.Print($"[MeltySynthPlayer] MIDI file loaded, cleared instrument overrides, _sequencerStarted reset to false");
		// 注意：不在这里调用 Play()，而是等待明确的 play() 调用
		// 这样可以与 MidiPlayer (Addon) 的行为保持一致
		// _sequencer.Play(_midiFile, false);  // 移除自动播放

		// 音源就绪前已请求播放：MIDI 现已载入，补启动。
		// 仅当 finalize 已完成（音频桥已在 FinalizeSoundfontLoad 绑定合成器）后才触发，
		// 否则（同在 finalize 内、SetSynthesizers 之前）交由 finalize 末尾统一续播。
		if (_pendingPlayAfterLoad && _sequencer != null && _sfFinalized)
		{
			_pendingPlayAfterLoad = false;
			play();
			// 见 FinalizeSoundfontLoad 里的说明：推迟的续播真正开始时必须广播，
			// 否则等待方（TrackView 的音符显示）永远等不到。
			EmitSignal(SignalName.deferred_play_resumed);
		}
	}

	private void LegacySeekByFastForward(double targetMs)
	{
		if (_sequencer == null || _midiFile == null || _synth == null)
		{
			return;
		}

		if (targetMs < 0.0)
		{
			targetMs = 0.0;
		}

		var targetSeconds = targetMs / 1000.0;
		double speed = _playbackSpeed > 0.0 ? _playbackSpeed : 1.0;
		var targetFrames = (long)(_sampleRate * targetSeconds / speed);
		// 系统时钟模式下每块 Render 都会把事件钟拉回墙钟基准，快速推进期间先切到渲染帧模式
		bool restoreSystemClock = _sequencer.UseSystemClock;
		if (restoreSystemClock)
		{
			_sequencer.SetSystemClockMode(false);
		}

		_sequencer.Play(_midiFile, false);
		_sequencerStarted = true;
		ApplySequencerSpeedLocked();
		ApplyInstrumentOverridesToSynth();

		var scratchLeft = new float[_synth.BlockSize];
		var scratchRight = new float[_synth.BlockSize];
		long remaining = targetFrames;

		while (remaining > 0)
		{
			var block = (int)Math.Min(remaining, _synth.BlockSize);
			_sequencer.Render(scratchLeft.AsSpan(0, block), scratchRight.AsSpan(0, block));
			remaining -= block;
		}
		if (restoreSystemClock)
		{
			_sequencer.SetSystemClockMode(true);
		}
	}

	/// <summary>
	/// 将 _virtualChannelInstruments 中所有存储的乐器覆盖刷入 _synth。
	/// 必须在每次 _sequencer.Play() 之后调用，确保没有 Program Change 事件的通道也能正确更换音色。
	///
	/// 【自带锁】本方法写的是与音频回调共享的合成器通道状态，而它的调用点分散（前台 play/seek、
	/// 后台换曲、音源重载 finalize……），逐个核对调用点是否在锁内太脆弱 —— 这里自己加，
	/// 锁可重入，故已被外层 WithSynthLock 包住的调用点不受影响。
	/// </summary>
	/// <summary>
	/// 清掉**独立手动合成器**上残留的 voices。
	///
	/// 为什么需要：换曲/停止时 `_sequencer.Play/Reset` 只重置**自动**合成器，独立手动合成器
	/// （`_useSeparateSynthForManual` 默认开启）不会被它碰到。玩家按着长音时曲终、或在曲终后
	/// 的等待期里点过屏幕，那个 voice 就一直留在手动合成器里，下一首起跑时被渲染出来 ——
	/// 表现为跨曲"卡住的音"。
	///
	/// 只在确实是独立合成器时动它：共用 `_synth` 时 `Reset`/`NoteOffAll` 会连自动播放一起打断。
	/// </summary>



	/// <summary>
	/// 把已加载的人声按**当前 MIDI 渲染位置**重新定位（丢弃待播帧）。
	/// 用于音频设备停顿 / 路由切换之后：那时 MIDI 位置停了、人声的位置记账却追平了，
	/// 于是『位置一致但内容落后』，按位置判定的漂移同步发现不了，只能靠一次重定位对齐。
	/// </summary>
	public void RealignVocalToMidiPosition()
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma) || !ma.IsVocalLoaded)
		{
			return;
		}
		double posMs = GetMidiContentClockMs();
		SeekVocalToMidi(posMs);
	}

	/// <summary>
	/// MIDI 当前**可听内容**的位置（毫秒）—— 人声对齐/漂移判定必须用它，而不是
	/// <see cref="get_raw_position_ms"/>（后者恒为渲染帧钟 RenderedPosition）。
	///
	/// 【为什么两者不等价】系统时钟模式（默认开启）下 sequencer 的**事件派发按墙钟**进行
	/// （MidiFileSequencer.GetSystemClockPosition），而 RenderedPosition 只是"已渲染帧数"。
	/// 平时两者同速推进、差不了几毫秒；但一次设备停顿（阻塞式 GC / 系统抢占 / 路由切换）
	/// 之后，墙钟已经走过停顿长度，回调恢复时会把停顿期间到点的事件一次性补发 ——
	/// 于是**可听内容跳到了墙钟位置，而渲染帧钟还停在停顿前**。人声的环形缓冲内容与位置
	/// 记账同样停在停顿前，所以"人声位置 vs RenderedPosition"看着是一致的，
	/// 按它判定的漂移同步（TickVocalSync，阈值 200ms）永远不会触发，错位只能靠手动 seek 纠正。
	/// 用可听内容位置作基准，这类停顿才会被判成"人声落后"并自动追平。
	/// 渲染帧驱动的模式（use_system_stopwatch 关闭）下事件随渲染帧派发，两者本就同源。
	/// </summary>
	private double GetMidiContentClockMs()
	{
		if (_sequencer == null)
		{
			return _lastPositionMs;
		}
		return _sequencer.UseSystemClock
			? _sequencer.Position.TotalMilliseconds
			: _sequencer.RenderedPosition.TotalMilliseconds;
	}
	private void ResetManualVoices()
	{
		if (!_useSeparateSynthForManual || _manualSynth == null || _manualSynth == _synth)
		{
			return;
		}
		WithSynthLock(() => _manualSynth.NoteOffAll(true));
	}

	/// <summary>[诊断/回归] 独立手动合成器当前活跃 voice 数（0 表示没有残留）。</summary>

	/// <summary>[诊断/回归] LoadMidiFile 里清空"在响音符"簿记的次数（换曲路径必须走到）。</summary>
	private long _activeNotesClearedOnLoad = 0;



	private void ApplyInstrumentOverridesToSynth()
	{
		if (_synth == null) return;
		WithSynthLock(() =>
		{
			foreach (var kvp in _virtualChannelInstruments)
			{
				_synth.ProcessMidiMessage(kvp.Key, 0xB0, 0x00, kvp.Value.bank);
				_synth.ProcessMidiMessage(kvp.Key, 0xC0, kvp.Value.program, 0);
				// 独立手动合成器同样应用覆盖，保证纯 soundfont 重载后手动音符音色正确
				if (_manualSynth != null && _manualSynth != _synth)
				{
					_manualSynth.ProcessMidiMessage(kvp.Key, 0xB0, 0x00, kvp.Value.bank);
					_manualSynth.ProcessMidiMessage(kvp.Key, 0xC0, kvp.Value.program, 0);
				}
			}
		});
	}

	private void OnSendMessage(Synthesizer synthesizer, int virtualChannel, int command, int data1, int data2, int tick)
	{
		// 维护当前在响音符集合（供暂停记录 / 续播重发）。音频线程写入，主线程 pause/resume 读取，需加锁。
		if (command == 0x90 && data2 > 0)
		{
			lock (_activeNotesLock)
			{
				_activeNotes[(virtualChannel, data1)] = data2;
			}
		}
		else if (command == 0x80 || (command == 0x90 && data2 == 0))
		{
			lock (_activeNotesLock)
			{
				_activeNotes.Remove((virtualChannel, data1));
			}
		}

		var handlers = _handlers;  // volatile 快照：与主线程重建管道互不干扰
		foreach (var handler in handlers)
		{
			if (!handler.Process(synthesizer, virtualChannel, ref command, ref data1, ref data2, tick))
				return;
		}
	}

	private void ApplyChannelStateToManualSynth(int virtualChannel)
	{
		if (_manualSynth == null)
		{
			return;
		}

		// 如果该通道状态已经应用过，跳过（大幅减少每次触发音符的MIDI消息开销）
		if (_channelStateAppliedToManual.ContainsKey(virtualChannel))
		{
			return;
		}

		// 本方法从 trigger_note_on（主线程、打歌输入路径）调用，而音频回调正在同一手动合成器上
		// Render voices：ProcessMidiMessage 会改通道状态，必须与回调互斥，否则是"数组越界"那类崩溃。
		// 缓存命中时上面已提前返回，故这里的锁只在"某通道首次触发"时付出，不进热路径。
		WithSynthLock(() =>
		{
			// TrackView 的显式覆盖必须优先于 MIDI 事件镜像状态。
			// 自动序列器收到原始 Bank/Program 事件时，ChannelStateMirrorHandler
			// 会先更新 current 状态，再由 InstrumentOverrideHandler 修改实际输出；
			// 若这里优先读取 current，演奏模式的独立手动合成器就会恢复为原始音色。
			if (_virtualChannelInstruments.TryGetValue(virtualChannel, out var overrideInstrument))
			{
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xB0, 0x00, overrideInstrument.bank);
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xC0, overrideInstrument.program, 0);
			}
			else
			{
				if (_virtualChannelCurrentBank.TryGetValue(virtualChannel, out var bank))
				{
					_manualSynth.ProcessMidiMessage(virtualChannel, 0xB0, 0x00, bank);
				}

				if (_virtualChannelCurrentProgram.TryGetValue(virtualChannel, out var program))
				{
					_manualSynth.ProcessMidiMessage(virtualChannel, 0xC0, program, 0);
				}
			}

			if (_virtualChannelCc7.TryGetValue(virtualChannel, out var cc7))
			{
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xB0, 0x07, cc7);
			}
			if (_virtualChannelCc11.TryGetValue(virtualChannel, out var cc11))
			{
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xB0, 0x0B, cc11);
			}
			if (_virtualChannelCc10.TryGetValue(virtualChannel, out var cc10))
			{
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xB0, 0x0A, cc10);
			}
			if (_virtualChannelPitchBend.TryGetValue(virtualChannel, out var pitchBend14))
			{
				var lsb = pitchBend14 & 0x7F;
				var msb = (pitchBend14 >> 7) & 0x7F;
				_manualSynth.ProcessMidiMessage(virtualChannel, 0xE0, lsb, msb);
			}
		});

		// 标记通道状态已应用
		_channelStateAppliedToManual.TryAdd(virtualChannel, 0);
	}
}
