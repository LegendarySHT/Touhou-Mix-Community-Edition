using Godot;
using System;
using System.Collections.Generic;
using System.Threading;

/// <summary>
/// MeltySynthPlayer 的「传输 / 媒体 / 播放列表编排」部分（partial class）—— 播放真值唯一归属。
///
/// 设计：GDScript 只查询与绘制，不再持有任何播放状态。播放列表 keys/索引/模式/落盘由
/// MidiCore（另一个 C# autoload）权威持有；本文件负责「传输状态 + 换曲编排 + 自动切歌 +
/// 媒体通知推送」。
///
/// 【线程约束】只有主线程能碰 Godot Object / 场景树 / EmitSignal。后台推进线程
/// （见 BackgroundAdvance.cs）只写 volatile 标量，回主线程后由 _Process 统一发信号。
/// </summary>
public partial class MeltySynthPlayer
{
	// ===== 传输真值 =====
	/// <summary>是否处于暂停态（C# 权威；GDScript 不再有 is_paused）。
	/// 【跨线程】主线程（pause/resume/handle_media_command）与后台换曲线程（据此决定换曲后
	/// 是否重新拉起设备）都会读写，故 volatile。</summary>
	private volatile bool _paused = false;
	/// <summary>当前曲目的 chart_key（C# 权威）。【跨线程】后台换曲线程经
	/// NotifySongChangedFromBackground 写入，主线程 get_current_key / PushMediaState 读取。</summary>
	private volatile string _currentKey = "";
	/// <summary>当前会话的换曲模式（SongMode）。决定音量读哪份配置：Playlist=播放器页自己的
	/// [Playback] 音量，Preview/Performance=谱面自己的 midi_volume/vocal_volume。
	/// 音源重载（reload_soundfont）重放配置时没有 mode 参数，靠这个字段保持同一来源。</summary>
	private volatile int _currentSongMode = (int)SongMode.Playlist;
	/// <summary>UI 状态暂停策略的注册标志</summary>
	private bool _uiPolicyConnected = false;
	/// <summary>媒体命令轮询节流累计（秒）</summary>
	private double _mediaPollAccum = 0.0;
	private const double MediaPollIntervalSec = 0.05;
	/// <summary>曲终切歌失败日志去重（主线程）：保留标志重试期间只在首次失败时输出，成功后清除</summary>
	private bool _songEndAdvanceFailLogged = false;
	private string _songEndAdvanceFailKey = "";
	/// <summary>Windows SMTC 后端节点（按需创建）</summary>
	private Node _smtcBackend = null;
	/// <summary>封面 PNG 缓存（按路径）</summary>
	private readonly Dictionary<string, byte[]> _coverPngCache = new();
	/// <summary>上次推送的封面字节（避免每次位置刷新都重编码）</summary>
	private byte[] _lastPushedCover = Array.Empty<byte>();
	private string _lastPushedCoverPath = "";
	/// <summary>媒体后端已清除标志</summary>
	private bool _mediaCleared = true;
	/// <summary>
	/// 是否已有页面注册媒体会话（播放器页 / TrackView）——等价于旧 SystemMediaSession 的 `has_view()`。
	///
	/// 【为什么必须有】旧实现的 push_state 第一道门就是 `if not has_view(): return`：
	/// 没有页面注册时既不推送、也不重建通知。会话桥下沉 C# 后这道门丢了，而 PushMediaState
	/// 每帧都在跑（0.5s 节流）——于是 unregister_view 撤下通知之后，**下一次周期推送
	/// 立刻把通知以 STOPPED 状态又建回来**（前台服务也不退），即"离开播放页通知不撤下"。
	/// 只主线程读写。
	/// </summary>
	private bool _mediaViewRegistered = false;
	/// <summary>上次推送时的播放态（"只在播放态变化时推送"用）</summary>
	private bool _lastPushedPlaying = false;
	/// <summary>[诊断/回归] 通过媒体门控的次数（未注册视图时必须不增长）</summary>
	/// <summary>待主线程补发的「换曲」信号（后台线程换曲后置位）</summary>
	/// <summary>
	/// 后台换曲留下的"待收敛索引 key"：后台线程**不写**权威播放列表（写它要拿 _playlistLock，
	/// Save 还在锁内做 LiteDB 落盘 —— 主线程被系统挂起时会把后台线程钉死，真机日志里卡过 192 秒）。
	/// 只置位这里，由主线程在 TickTransport 里补 SetIndex + Save 一次。
	/// </summary>
	/// <summary>
	/// 后台换曲的**私有序标**（只由后台线程读写，主线程不碰）。
	/// 后台可能一口气连播几十上百首，而主线程冻结期间快照是静态的（index 不变），
	/// 必须让后台自己沿 key 顺序往下走；主线程在前台换过曲（currentKey 与游标不符）时重新对齐。
	/// </summary>
	/// <summary>
	/// 曲终处理的门闩（0=空闲 1=处理中）：前台 _Process 与后台推进线程共用。
	/// 两者都可能看到同一个 EndOfSequence 标志（前台刚恢复、后台的停摆判定还停留在 1.5s 前），
	/// 不串起来就会各换一次曲 = 连跳两首。
	/// </summary>
	private int _endHandling = 0;

	/// <summary>
	/// 传输停止代次：每次 stop() 自增。
	/// 用于识别"曲终信号广播期间被监听方停掉"——finished 是同步广播的，PlayView 会在回调里
	/// 调 stop()；若之后还按"原地重播"把播放拉起来，结算界面里就会从头再放一遍歌。
	/// </summary>
	/// <summary>显式停止代次。【跨线程】主线程 stop() 自增、后台换曲线程在 HandleSongEnded
	/// 里比对（判断"曲终广播期间被监听方停掉了"）。必须 Interlocked/Volatile：
	/// 陈旧读会让后台以为没被停过，于是曲终后又把歌起播 —— 正是该守卫要防的事。</summary>
	private int _stopGeneration = 0;
	/// <summary>主线程已发出的当前 key 快照（用于判断是否需要补发 current_song_changed）</summary>
	private string _emittedSongKey = "";

	// ===== 信号（UI 直接连） =====
	[Signal] public delegate void current_song_changedEventHandler(string chart_key);
	[Signal] public delegate void playback_state_changedEventHandler();
	[Signal] public delegate void transport_changedEventHandler();
	[Signal] public delegate void playlist_changedEventHandler();
	[Signal] public delegate void playlist_index_changedEventHandler(int index);
	[Signal] public delegate void repeat_mode_changedEventHandler(int mode);
	[Signal] public delegate void playlist_user_editedEventHandler();
	[Signal] public delegate void deferred_play_resumedEventHandler();
	[Signal] public delegate void soundfont_reload_completedEventHandler();
	[Signal] public delegate void midi_finishedEventHandler();
	[Signal] public delegate void navigate_to_player_requestedEventHandler();
	/// <summary>音频焦点变化（来自 Java AudioManager）。取值：0=GAIN / 1=LOSS_TRANSIENT /
	/// 2=DUCK / 3=LOSS。上层据此暂停与恢复 —— 焦点归还的时刻才是恢复音频设备唯一可能成功的时刻。</summary>
	[Signal] public delegate void audio_focus_changedEventHandler(int state);
	/// <summary>音频设备被判定为已失效（ma_bridge_start 失败 / 音频钟停摆且未到曲终）。
	/// **由播放器自己判定**，上层只需据此表现"声音断了"（如暂停并提示），不要自己尝试恢复设备。</summary>
	[Signal] public delegate void audio_device_lostEventHandler(int reason);
	/// <summary>设备已恢复（就地重启成功，或整桥重建完成且位置已还原）。</summary>
	[Signal] public delegate void audio_device_recoveredEventHandler(bool rebuilt);

	/// <summary>由 _Ready 调用：初始化传输层（注册 UI 状态策略 + 媒体后端 + 恢复播放模式）。</summary>
	/// <summary>平台标志：后台线程不能调 OS.GetName()（引擎调用），主线程缓存一次。</summary>
	/// <summary>平台判定（主线程 _Ready 时取一次）。【跨线程】后台换曲线程据此决定是否写
	/// media_state.json —— 陈旧 false 会让熄屏切歌后的通知栏/封面永不更新，故 volatile。</summary>
	private volatile bool _isAndroid = false;
	/// <summary>OS.GetName() 结果缓存（_Ready → InitTransport 主线程写入），避免每帧引擎调用。</summary>
	private string _osName = "";
	/// <summary>当前平台是否支持媒体会话推送（Android / Windows / Linux）；随 _osName 一并在 InitTransport 写入。</summary>
	private bool _mediaStateSupported = false;

	private void InitTransport()
	{
		_osName = OS.GetName();
		_isAndroid = _osName == "Android";
		_mediaStateSupported = _isAndroid || _osName == "Windows" || _osName == "Linux";
		_currentKey = "";
		ConnectUiStatePolicy();
		InitMediaBackend();
		// 后台线程要用的 ChartDb 引用：节点/场景树只应主线程访问，故在主线程缓存一次
		Volatile.Write(ref _chartDbCached, GetNodeOrNull<ChartDb>("/root/ChartDB"));
		// 播放模式不在这里读配置：唯一持久化位置是 MidiCore 的播放列表 meta，
		// 由 MidiCore.EnsureLoaded() 在读回列表时一并恢复（见下方"播放模式持久化"说明）。
	}

	/// <summary>由 _Process 调用：主线程侧的传输心跳（媒体轮询 / 补发信号 / 人声同步）。</summary>
	private void TickTransport(double delta)
	{
		// 把后台线程攒下的日志打出去（后台线程不能直接 GD.Print，会被冻结的主线程卡住）
		ThreadSafeLog.Flush();
		ConnectUiStatePolicy();

		// 内置谱面 MIDI 在 PCK 内无法由后台线程直接读盘，主线程提前把下一首的字节预取到托管缓存
		PrefetchNextResMidiIfNeeded();

		TickEndOfSequenceOnMainThread();

		// 收敛后台线程攒下的换曲结果：补发信号 / 把权威播放列表索引对齐到后台实际播的那首
		ConvergeBackgroundAdvance();

		// 人声漂移同步（原 GDScript _sync_vocal_with_midi）
		TickVocalSync();

		// 媒体后端就绪 + 命令收取，挂在低频节拍上（Android 插件异步注册，直到注册为止
		// 每 0.5s 探一次；就绪后 EnsureMediaBackend 立即返回，不再有任何轮询开销）。
		_mediaPollAccum += delta;
		if (_mediaPollAccum >= MediaPollIntervalSec)
		{
			_mediaPollAccum = 0.0;
			EnsureMediaBackend();
			PollMediaCommands();
		}
		PushMediaState(false);
	}

	// ===================== 传输 API（GDScript 直调） =====================

	public bool is_paused() => _paused;

	/// <summary>
	/// 统一解析 MIDI 主音量：per-midi 显式值优先，未配置（&lt;0）回退全局默认，clamp 到 [0,1]。
	/// 全局默认由播放侧自己从 ConfigManager 缓存（_cachedDefaultMidiVolume），GDScript 不再读。
	/// </summary>
	public double get_effective_midi_volume(double midiVolume)
	{
		double vol = midiVolume < 0.0 ? _cachedDefaultMidiVolume : midiVolume;
		return Math.Clamp(vol, 0.0, 1.0);
	}

	public string get_current_key() => _currentKey;

	public int get_repeat_mode()
	{
		return MidiCore.Instance != null ? MidiCore.Instance.GetRepeatMode() : 0;
	}

	/// <summary>一次取回全部传输状态，供 UI 每帧读一次。</summary>
	public Godot.Collections.Dictionary get_state()
	{
		var core = MidiCore.Instance;
		return new Godot.Collections.Dictionary
		{
			["playing"] = playing,
			["paused"] = _paused,
			["position_ms"] = get_position_ms(),
			["duration_ms"] = get_duration_ms(),
			["current_key"] = _currentKey,
			["index"] = core != null ? core.GetIndex() : -1,
			["repeat_mode"] = core != null ? core.GetRepeatMode() : 0,
		};
	}

	/// <summary>播放下标（列表换曲必经点）。</summary>
	public void play_index(int index)
	{
		var core = MidiCore.Instance;
		if (core == null || core.GetCount() == 0)
		{
			return;
		}
		core.SetIndex(index);
		int i = core.GetIndex();
		EmitSignal(SignalName.playlist_index_changed, i);
		string key = core.GetKeyAt(i);
		if (string.IsNullOrEmpty(key))
		{
			return;
		}
		LoadAndPlayKey(key, true);
	}

	/// <summary>下一首。user_initiated=true 时不受单曲循环限制。</summary>
	public bool play_next(bool userInitiated = true)
	{
		var core = MidiCore.Instance;
		if (core == null || core.GetCount() == 0)
		{
			return false;
		}
		if (!userInitiated && core.GetRepeatMode() == MidiCore.REPEAT_ONE)
		{
			seek_ms(0.0);
			play();
			return true;
		}
		// 当前曲不在（空）歌单里时——冷启动什么都没加载过、或从 TrackView 试听一首不在
		// 用户歌单里的歌——"下一首"没有可推进的基准：从当前索引（ensure_user_playlist 已
		// 按模式归位：随机模式下即打乱后的队首）起播，而不是跳过队首。否则外部按一次
		// "下一首"进播放器页，会直接落在打乱后的第二首，且看不出为什么。
		// 判据用 _currentKey 而非 playing：自动推进（userInitiated=false）必然已有曲目
		// 在放，不受影响。
		if (string.IsNullOrEmpty(_currentKey) || core.IndexOf(_currentKey) < 0)
		{
			play_index(core.GetIndex());
			return true;
		}
		var nk = core.NextKey();
		int i = core.IndexOf(nk);
		if (i < 0)
		{
			return false;
		}
		play_index(i);
		return true;
	}

	/// <summary>上一首（首项回绕到末尾）。</summary>
	public bool play_previous()
	{
		var core = MidiCore.Instance;
		if (core == null || core.GetCount() == 0)
		{
			return false;
		}
		// 同 play_next：没有可推进的基准（冷启动 / 当前曲不在歌单）时从当前索引起播，
		// 不回绕到末尾——经"上一首"进播放器页的入口语义同样是"从歌单开头放"。
		if (string.IsNullOrEmpty(_currentKey) || core.IndexOf(_currentKey) < 0)
		{
			play_index(core.GetIndex());
			return true;
		}
		int i = core.IndexOf(core.PrevKey());
		if (i < 0)
		{
			return false;
		}
		play_index(i);
		return true;
	}

	/// <summary>切换播放/暂停。</summary>
	public void toggle()
	{
		if (playing)
		{
			pause();
		}
		else
		{
			resume();
		}
	}

	/// <summary>统一处理系统媒体控件与页面按钮下发的播放命令。返回是否被消费。</summary>
	public bool handle_media_command(string action, double posMs = -1.0)
	{
		// 注意：**页面自己发起的命令不过门控**（旧实现同样如此 —— 那道门在
		// SystemMediaSession._on_backend_command 里，只管系统/外部命令）。
		// 门控见 HandleMediaCommandExternal。
		bool consumed;
		switch (action)
		{
			case "play":
				// 播放键语义 = "确保在播放"：暂停中恢复；若状态是"在播"但设备已被停掉
				// （系统打断 / 页面切换），也把设备拉起来，避免"按继续没反应"。
				if (_paused || !playing)
				{
					resume();
					consumed = true;
				}
				else if (_audioOutput is MiniaudioAudioOutputBridge maPlay && !maPlay.IsPlaying)
				{
					maPlay.Play();
					consumed = true;
				}
				else
				{
					return false;
				}
				break;
			case "toggle":
				toggle();
				consumed = true;
				break;
			case "pause":
				if (!playing)
				{
					return false;
				}
				pause();
				consumed = true;
				break;
			case "stop":
				stop();
				consumed = true;
				break;
			case "seek":
				if (posMs < 0.0)
				{
					return false;
				}
				seek_ms(posMs);
				EmitSignal(SignalName.playback_state_changed);
				return true;
			case "next":
				ensure_user_playlist();
				{
					var core = MidiCore.Instance;
					if (core == null || core.GetCount() == 0)
					{
						return false;
					}
					return play_next(true);
				}
			case "prev":
				ensure_user_playlist();
				{
					var core = MidiCore.Instance;
					if (core == null || core.GetCount() == 0)
					{
						return false;
					}
					return play_previous();
				}
			default:
				return false;
		}
		if (consumed)
		{
			EmitSignal(SignalName.transport_changed);
			EmitSignal(SignalName.playback_state_changed);
		}
		return consumed;
	}

	// ===================== 换曲编排 =====================

	/// <summary>载入并起播某 key（主线程壳；前台/页面换歌入口）。
	/// <param name="mode">会话模式：Playlist 沿用调用方已装配的列表会话；
	/// Preview/Performance 由本入口代为装配单曲槽会话（替代原 GDScript
	/// start_preview/start_performance 编排）。</param>
	/// <param name="resumePosMs">>= 0 时起播前先把位置落到该点（保持进度）。
	/// 必须排在 Play 之前：设备停着时 seek_ms 会直落 sequencer 并挂 pending</param>
	/// <remarks>
	/// 主体在 <see cref="LoadAndPlayCore"/>，本方法只负责主线程侧的三件事：
	/// 路径解析（GetNode 查 ChartDB）、非 Playlist 模式的会话装配、失败日志
	/// （transport: 前缀）、信号顺序（current_song_changed → playback_state_changed
	/// → PushMediaState，顺序是既有契约）。
	/// </remarks>
	private bool LoadAndPlayKey(string key, bool requireDisplaySignal,
		SongMode mode = SongMode.Playlist, double resumePosMs = -1.0)
	{
		var db = GetNodeOrNull<ChartDb>("/root/ChartDB");
		string path = ResolveMidiPath(db, key);
		if (string.IsNullOrEmpty(path))
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 找不到 MIDI 路径: key={key}");
			return false;
		}
		// 非 Playlist 模式：本入口代为装配单曲槽会话（原 GDScript start_preview /
		// start_performance 的两步编排收拢到这里）。Playlist 不装：调用方
		// （ensure_user_playlist / begin_user_session）已装配，重复装配会打断
		// MusicPlayerView 的列表会话。
		if (mode != SongMode.Playlist)
		{
			var core = MidiCore.Instance;
			core?.SetPersistEnabled(false);
			core?.SetSessionSingle(true);
			core?.SetSessionKey(key);
			_sessionLoopFile = (mode == SongMode.Preview);  // 试听文件级循环；打歌不循环
		}
		// Performance 只装配不起播（DeferToCaller）：PlayView 的起播时机由预卷
		// 倒计时决定（到期显式调 play()），不由本入口决定。
		if (!LoadAndPlayCore(key, db, path, preferSystemIo: false, mode: mode,
				startPlayback: mode != SongMode.Performance, resumePosMs: resumePosMs))
		{
			// 失败原因已在 LoadMidiFile 内记录（音源仍在加载/加载失败/MIDI 解析失败），此处只标明调用结果
			ThreadSafeLog.Print($"[MeltySynthPlayer] 前台换曲未完成，MIDI 未载入: key={key}");
			return false;
		}
		if (requireDisplaySignal)
		{
			_emittedSongKey = key;
			EmitSignal(SignalName.current_song_changed, key);
		}
		EmitSignal(SignalName.playback_state_changed);
		PushMediaState(true);
		return true;
	}

	/// <summary>
	/// 页面侧统一换曲入口（TrackView / PlayView 的前台载入+起播都走这里）。
	/// 载入 + 应用谱面配置 + 按模式装配会话 + 起播/只装配，一步完成；
	/// 显示侧对齐（set_current）仍由调用方负责（那是 UI 数据源，不过信号水合）。
	/// </summary>
	/// <param name="chartKey">规范 chart_key（folder_name）</param>
	/// <param name="mode">SongMode：0=Playlist 1=Preview 2=Performance</param>
	/// <param name="resumePosMs">>= 0 = 起播前定位到该位置（保持进度）</param>
	public bool play_song(string chartKey, int mode, double resumePosMs = -1.0)
	{
		return LoadAndPlayKey(chartKey, true, (SongMode)mode, resumePosMs);
	}

	/// <summary>
	/// 仅装配单曲试听会话（不载入、不起播）：设置返回等"声音还在续播、只需重建
	/// 会话语义"的场景。起播型换曲请用 <see cref="play_song"/>（SongMode.Preview）。
	/// 【历史】原 GDScript start_preview 转发 + C# start_session(persist:false) 的
	/// 非 persist 分支；编排统一后只保留这个纯装配入口。
	/// </summary>
	public void begin_preview_session(string chartKey)
	{
		MidiCore.Instance?.SetPersistEnabled(false);
		MidiCore.Instance?.SetSessionSingle(true);
		MidiCore.Instance?.SetSessionKey(chartKey);
		_sessionLoopFile = true;
	}

	/// <summary>
	/// 换曲的「载入并起播」唯一实现：前台 <see cref="LoadAndPlayKey"/> 与后台
	/// <see cref="BackgroundLoadAndPlay"/>（BackgroundAdvance.cs）共用同一主体。
	/// </summary>
	private bool LoadAndPlayCore(string key, ChartDb db, string path, bool preferSystemIo,
		SongMode mode, bool startPlayback, double resumePosMs = -1.0)
	{
		// path 由壳解析并判空（前台 ResolveMidiPath / 后台 ResolveMidiPathBg，各自日志前缀不同）

		// 本次是否真的开了音频流：软停（换曲不关流）时设备一直在跑，起播对齐没有意义。
		bool deviceWasRunning = _audioOutput != null && _audioOutput.IsPlaying;

		// 换曲先清场（不广播暂停态，避免通知闪烁/封面硬切）。用软停：挂渲染静默门
		// 而不是关音频流 —— 关流/开流在真机上是 100ms 量级，而换曲只需要一段
		// 「回调不碰 sequencer/合成器」的静默窗。
		StopForSongSwap();
		_file = path;
		LoadMidiFile(path, preferSystemIo);
		if (_midiFile == null)
		{
			// 音源未就绪（soundfont 仍在加载）：core 不碰 playing——恢复语义由壳决定
			// （后台壳要置回 playing 以便下次轮询重试，前台壳按原语义直接失败返回）。
			// 静默门必须撤掉，否则设备会一直空转出静音。
			EndSongSwapSilence();
			return false;
		}
		// 音量按换曲路径选来源，不做优先级链：
		//   - 播放器页会话（Playlist，含后台自动换曲）读页面自己的 [Playback] 音量；
		//   - 试听（TrackView/MidiView）与打歌（PlayView）读谱面自己的 midi_volume /
		//     vocal_volume，与 TrackView 滑块显示同源（否则会出现"显示 0、试听却有声音"）。
		// 两侧各自"没有配置"时才回退全局默认。
		// 【不传打歌门控】"音轨启用"只管音符生成，不管发声（见 ApplyTrackMuteConfig 的注释）。
		_currentSongMode = (int)mode;
		apply_chart_audio_config(key, db,
				usePlayerVolumeConfig: mode == SongMode.Playlist);
		// 恢复位置必须先于起播排队（理由见 LoadAndPlayKey 的 resumePosMs 注释：
		// 先播再 seek 会先渲染一份曲首音频）。设备停着时 seek_ms 直落 + 挂 pending，
		// 起播后回调在第一次 Render 之前消费 pending。
		if (resumePosMs >= 0.0)
		{
			seek_ms(resumePosMs);
		}
		// Performance 模式只装配不起播（DeferToCaller）：下面整段起播步骤跳过，
		// playing/_paused/sequencer 状态保持"已装配未起播"，由 UI 在正确时机显式 play()。
		if (startPlayback)
		{
			if (_sequencer != null)
			{
				WithSynthLock(() =>
				{
					_sequencer.Play(_midiFile, false);
					_sequencerStarted = true;
					_hasEnteredTimeline = true;  // 起播 = 进入时间轴
					ApplyInstrumentOverridesToSynth();
					// 静默门在同一把锁内撤掉：下一个回调直接渲染新曲，中间不留一帧空白
					EndSongSwapSilence();
				});
			}
			InvalidateJudgeClock();
			if (_audioOutput is MiniaudioAudioOutputBridge maWrap)
			{
				maWrap.ResetEndOfSequence();
			}
			playing = true;
			_paused = false;
			// 设备一直在跑（软停没关流），这里是空操作；设备此前确实停着时才会真正拉起
			RequestAudioOutputPlay();
			// 起播对齐只为"刚开流"服务（补偿设备启动延迟）。软切换下设备一直在跑、
			// sequencer 也从 0 正常推进，再对齐一次就是对着已经播过去的位置做原地 seek。
			if (!deviceWasRunning)
			{
				request_startup_align();
			}
		}
		else
		{
			// 只装配不起播（Performance）：sequencer 已换好，静默门同样要撤，
			// 否则后续由调用方补的 play() 起跑时还是没有声音
			EndSongSwapSilence();
		}
		// 兜底：任何分支都不允许把静默门留在置位状态（置位 = 永久无声）
		EndSongSwapSilence();
		_currentKey = key;
		return true;
	}

	/// <summary>
	/// 曲终（EndOfSequence）的统一决策：列表模式前进下一首，否则原地从头重启当前曲。
	/// 返回 true 表示处理完毕（调用方可消费已播完标志）；false 表示前提未就绪（保留标志重试）。
	/// </summary>
	/// <summary>
	/// 曲终检查（**只在主线程**）。前台两个调用来源：
	///   1) 帧回调 `_Process` → TickTransport（前台，每帧）；
	///   2) Java ticker 的 `bg_tick`（熄屏但主线程仍派发信号时，由 Java 每秒叫醒一次）。
	///
	/// 深后台主循环停摆时，本方法不再被调用——改由 BackgroundAdvance.cs 的
	/// 独立 .NET 线程（TryBackgroundSongEndAdvance）接管「曲终→下一首」，彻底解耦
	/// 于 Godot 主线程存活。两条路径通过 _endHandling 闩锁互斥，不会双换。
	///
	/// 只窥视不先消费：换曲失败时把标志留着重试（否则表现为曲终后原地循环、再无输出）。
	/// </summary>
	/// <summary>[测试/诊断直调] 等价于 Java ticker 发出的 bg_tick（桌面 harness 用）。</summary>
	public void bg_tick() => TickEndOfSequenceOnMainThread();

	private void TickEndOfSequenceOnMainThread()
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge maEnd) || !maEnd.HasEndOfSequence)
		{
			return;
		}
		// 设备失效时保留曲终标志：音频栈停摆会让渲染钟停在曲尾附近，
		// 此时结算会让玩家在无声状态下被打分。
		if (maEnd.AudioStartFailed)
		{
			return;
		}
		if (Interlocked.CompareExchange(ref _endHandling, 1, 0) != 0)
		{
			return;
		}
		try
		{
			if (HandleSongEnded())
			{
				maEnd.ConsumeEndOfSequence();
			}
		}
		finally
		{
			Interlocked.Exchange(ref _endHandling, 0);
		}
	}

	/// <summary>
	/// 收敛后台线程攒下的换曲结果：补发信号（current_song_changed / playlist_index_changed /
	/// playback_state_changed）并把权威播放列表索引对齐到后台实际播的那首。
	/// 本方法只在主线程（TickTransport）调用——信号与 Godot 节点只能主线程碰。
	/// </summary>
	private void ConvergeBackgroundAdvance()
	{
		if (!_bgAdvancePending) return;
		string key = _bgAdvancePendingKey;
		bool isRestart = _bgAdvanceIsRestart;
		_bgAdvancePending = false;
		if (string.IsNullOrEmpty(key)) return;

		_currentKey = key;
		_emittedSongKey = key;
		var core = MidiCore.Instance;
		if (!isRestart && core != null)
		{
			int idx = core.IndexOf(key);
			if (idx >= 0)
			{
				core.SetIndex(idx);
				EmitSignal(SignalName.playlist_index_changed, idx);
			}
		}
		// 原地循环 / 单曲：前台 HandleSongEnded 也只发 playback_state_changed，保持一致
		if (!isRestart)
		{
			EmitSignal(SignalName.current_song_changed, key);
		}
		EmitSignal(SignalName.playback_state_changed);
		PushMediaState(true);
		ThreadSafeLog.Print($"[MeltySynthPlayer] 后台换曲已收敛: key={key} restart={isRestart}");
	}

	private bool HandleSongEnded()
	{
		var core = MidiCore.Instance;
		// 防御：没有加载 MIDI 却收到"曲终"（延迟校准/演奏直连模式误触发）时，直接消费标志，
		// 不要走 FinishPlayback + play() 重播，否则会报 "Cannot play: no MIDI file loaded"。
		if (_midiFile == null)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] 曲终处理跳过: 未载入 MIDI（可能为直连模式误触发）");
			return true;
		}
		ThreadSafeLog.Print($"[MeltySynthPlayer] 曲终: count={core?.GetCount()} idx={core?.GetIndex()} "
			+ $"repeat={core?.GetRepeatMode()} single={core?.IsSessionSingle()} loopFile={_sessionLoopFile}");

		// finished 是**同步**广播的：监听方（PlayView._on_game_finished 经 PlaybackDisplay.midi_finished）
		// 会在回调里调 stop()。记下代次，广播期间若被停掉就不再起播/换曲。
		int stopGenBefore = Volatile.Read(ref _stopGeneration);
		// 停设备/sequencer（幂等）+ 发 finished
		FinishPlayback();
		if (Volatile.Read(ref _stopGeneration) != stopGenBefore)
		{
			ThreadSafeLog.Print("[MeltySynthPlayer] 曲终: 播放被监听方在 finished 广播中停止，不再重启或切歌");
			return true;   // 判定已完成（刻意不起播），标志可消费
		}

		string key = core != null ? core.ResolveAdvanceKey() : "";
		if (string.IsNullOrEmpty(key))
		{
			// 非循环会话（打歌页 PlayView）：曲终就是曲终，交给结算流程 ——
			// 旧实现用 start_session(..., loop_file=false) 的"关闭文件级循环"表达这件事。
			// 这里若照样原地重播，就会在结算界面里从头再放一遍歌。
			if (!_sessionLoopFile)
			{
				ThreadSafeLog.Print("[MeltySynthPlayer] 曲终: 非循环会话，保持停止");
				EmitSignal(SignalName.playback_state_changed);
				return true;
			}
			// 单曲槽 / 列表只一首 / 单曲循环：显式从头重启（loop=false 下不会再自动回绕）
			ThreadSafeLog.Print("[MeltySynthPlayer] 曲终: 原地重启当前曲");
			seek_ms(0.0);
			playing = true;
			pause_resume_vocal_for_restart();
			play();
			EmitSignal(SignalName.playback_state_changed);
			return true;
		}
		int idx = core.IndexOf(key);
		if (idx >= 0)
		{
			core.SetIndex(idx);
			EmitSignal(SignalName.playlist_index_changed, idx);
		}
		if (!LoadAndPlayKey(key, true))
		{
			// 保留 EndOfSequence 标志重试：本方法每帧都会再进来，只在首次失败打一条，避免刷屏
			if (!_songEndAdvanceFailLogged || _songEndAdvanceFailKey != key)
			{
				_songEndAdvanceFailLogged = true;
				_songEndAdvanceFailKey = key;
				ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 曲终切歌失败，保留标志重试: {key}");
			}
			return false;
		}
		_songEndAdvanceFailLogged = false;
		ThreadSafeLog.Print($"[MeltySynthPlayer] 已切到下一首: {key}");
		return true;
	}

	/// <summary>原地重启：把已播完的人声也拉回起点并起播（ApplyChartVocal 的门控会随 MIDI 位置放行）。</summary>
	private void pause_resume_vocal_for_restart()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded)
		{
			SeekVocalToMidi(0.0);
		}
	}

	/// <summary>
	/// 按 ChartDb 元数据解析谱面 MIDI 文件路径。
	///
	/// ChartDb 里存的 `path` 是**引擎风格路径**（桌面端为 `user://files/Charts/&lt;folder&gt;`，
	/// 只有 Android 自定义存储根下才是绝对路径）。用 System.IO 直接判存在性在桌面端必然失败，
	/// 于是"下一首 / 后台换曲"统统找不到谱面。这里先经主线程缓存的前缀换算成原生路径
	/// （任意线程安全，不碰引擎），再走 FileExistsSafe。
	/// </summary>
	private string ResolveMidiPath(ChartDb db, string key)
	{
		if (db == null || string.IsNullOrEmpty(key))
		{
			return "";
		}
		var folder = db.GetFolderPath(key);
		var resFolder = "";
		if (!string.IsNullOrEmpty(folder) && folder.StartsWith("res://"))
		{
			resFolder = folder;
		}
		else if (string.IsNullOrEmpty(folder))
		{
			resFolder = "res://Resources/Charts/" + key;
		}
		var candidates = new List<string> { "song.mid", key + ".mid" };
		int sep = key.IndexOf('_');
		if (sep > 0)
		{
			candidates.Add(key.Substring(0, sep) + ".mid");
		}
		foreach (var field in new[] { "_id", "file_hash", "hash" })
		{
			var s = db.GetChartFieldPlain(key, field);
			if (!string.IsNullOrEmpty(s))
			{
				candidates.Add(s + ".mid");
			}
		}
		if (!string.IsNullOrEmpty(resFolder))
		{
			// 内置谱面位于 PCK 内，保留 res:// 前缀交给 Godot FileAccess 判定，不能 globalize 成磁盘路径
			var trimmed = resFolder.TrimEnd('/');
			foreach (var name in candidates)
			{
				var p = trimmed + "/" + name;
				if (FileExistsSafe(p))
				{
					return p;
				}
			}
			return "";
		}
		folder = GlobalizeNativePath(folder);
		foreach (var name in candidates)
		{
			var p = folder.PathJoin(name);
			if (FileExistsSafe(p))
			{
				return p;
			}
		}
		return "";
	}

	/// <summary>
	/// 主线程预取下一首内置谱面 MIDI 字节到托管缓存：后台换曲线程不能调用 Godot FileAccess
	/// （引擎全局锁，主线程冻结时会永久阻塞），只能读这份主线程预先加载好的字节。
	/// 命中缓存后零开销返回；仅当下一首确为内置 res:// 谱面且尚未缓存时才读盘。
	/// </summary>
	private void PrefetchNextResMidiIfNeeded()
	{
		var core = MidiCore.Instance;
		var db = GetNodeOrNull<ChartDb>("/root/ChartDB");
		var snap = core?.GetSnapshot();
		if (db == null || snap == null || snap.Keys == null || snap.Keys.Length <= 1
				|| snap.SessionSingle || snap.RepeatMode == MidiCore.REPEAT_ONE)
		{
			return;
		}
		var cur = _currentKey;
		if (string.IsNullOrEmpty(cur))
		{
			return;
		}
		int curIdx = Array.IndexOf(snap.Keys, cur);
		if (curIdx < 0)
		{
			curIdx = snap.Index;
		}
		if (curIdx < 0 || curIdx >= snap.Keys.Length)
		{
			return;
		}
		string nextKey = snap.Keys[(curIdx + 1) % snap.Keys.Length];
		if (string.IsNullOrEmpty(nextKey))
		{
			return;
		}
		var folder = db.GetFolderPath(nextKey);
		if (string.IsNullOrEmpty(folder) || !folder.StartsWith("res://"))
		{
			return;
		}
		string resPath = ResolveMidiPath(db, nextKey);
		if (string.IsNullOrEmpty(resPath) || !resPath.StartsWith("res://"))
		{
			return;
		}
		if (TryGetCachedResMidiBytes(resPath, out _))
		{
			return;
		}
		if (!Godot.FileAccess.FileExists(resPath))
		{
			return;
		}
		using var file = Godot.FileAccess.Open(resPath, Godot.FileAccess.ModeFlags.Read);
		if (file == null)
		{
			return;
		}
		long len = (long)file.GetLength();
		if (len <= 0 || len > 64L * 1024 * 1024)
		{
			return;
		}
		var bytes = file.GetBuffer(len);
		file.Close();
		StoreResMidiBytes(resPath, bytes);
	}

	// ===================== 播放列表投影（转发 MidiCore） =====================

	public int playlist_count() => MidiCore.Instance != null ? MidiCore.Instance.GetCount() : 0;

	public Godot.Collections.Array playlist_keys()
	{
		return MidiCore.Instance != null ? (Godot.Collections.Array)MidiCore.Instance.GetKeys() : new Godot.Collections.Array();
	}

	public int get_playlist_index() => MidiCore.Instance != null ? MidiCore.Instance.GetIndex() : -1;

	public bool has_playlist() => playlist_count() > 0;

	public bool playlist_has_key(string key) => MidiCore.Instance != null && MidiCore.Instance.Has(key);

	public void clear_playlist()
	{
		var core = MidiCore.Instance;
		if (core != null)
		{
			// 清空是用户显式编辑：启用持久化，ClearAll 同时解除收藏夹来源关联
			core.SetPersistEnabled(true);
			core.ClearAll();
			EmitSignal(SignalName.playlist_user_edited);
		}
		EmitSignal(SignalName.playlist_changed);
	}

	public bool ensure_user_playlist()	{
		var core = MidiCore.Instance;
		if (core == null)
		{
			return false;
		}
		core.EnsureLoaded();
		if (core.GetCount() == 0)
		{
			// A 为空：借用单曲槽那首当起点（不落盘，用户编辑后再转正式）
			adopt_single_into_playlist();
		}
		// 模式广播**无条件**：懒加载视图的 _ready 早于 MidiCore 读盘，那时读到的
		// 是内存默认值（顺序）——不补广播，按钮/面板就打乱按钮就一直停在默认态。
		// 空列表也广播：模式本身独立于列表存在（MidiCore 的 playlist meta）。
		EmitSignal(SignalName.repeat_mode_changed, core.GetRepeatMode());
		if (core.GetCount() > 0)
		{
			core.SetPersistEnabled(true);
			core.SetSessionSingle(false);
			// 排列也要跟上模式：随机模式下盘里若还是顺序排列，这里真正打乱一次
			ApplyRepeatModeArrangement();
		}
		EmitSignal(SignalName.playlist_changed);
		return core.GetCount() > 0;
	}

	public void restore_playlist()
	{
		var core = MidiCore.Instance;
		if (core == null)
		{
			return;
		}
		core.EnsureLoaded();
		core.Prune();
		// 同 ensure_user_playlist：读盘后把模式广播给 UI，并让排列与模式一致
		EmitSignal(SignalName.repeat_mode_changed, core.GetRepeatMode());
		ApplyRepeatModeArrangement();
		EmitSignal(SignalName.playlist_changed);
	}

	public void cycle_repeat_mode()
	{
		int cur = get_repeat_mode();
		int next = cur switch
		{
			MidiCore.REPEAT_SEQUENTIAL => MidiCore.REPEAT_ALL,
			MidiCore.REPEAT_ALL => MidiCore.REPEAT_ONE,
			MidiCore.REPEAT_ONE => MidiCore.REPEAT_SHUFFLE,
			_ => MidiCore.REPEAT_SEQUENTIAL,
		};
		set_repeat_mode(next);
	}

	// ===================== 播放控制的包装（补人声处理 + 广播） =====================

	/// <summary>暂停：C# pause() 落一次真实位置；人声一并暂停；广播状态。</summary>
	public void pause_with_vocal()
	{
		pause();
		if (_audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded)
		{
			ma.PauseVocal();
		}
		_paused = true;
		EmitSignal(SignalName.playback_state_changed);
		PushMediaState(true);
	}

	/// <summary>恢复：C# resume()；人声一并恢复；广播状态。</summary>
	public void resume_with_vocal()
	{
		// 人声恢复已收敛到 resume()，两条恢复路径共用同一套偏移门控。
		resume();
		_paused = false;
		EmitSignal(SignalName.playback_state_changed);
		PushMediaState(true);
	}

	public void stop_transport()
	{
		stop();
		_paused = false;
		EmitSignal(SignalName.playback_state_changed);
		PushMediaState(true);
	}

	// ===================== 人声漂移同步（原 GDScript _sync_vocal_with_midi） =====================

	private float _vocalSyncThresholdMs = 200.0f;
	private const int VocalSyncOffenseNeeded = 2;
	private const long VocalSyncCooldownMs = 1500;
	private double _lastVocalSyncCheckMs = -1000.0;
	private int _vocalSyncOffense = 0;
	private double _lastVocalSyncAtMs = 0.0;

	/// <summary>
	/// realign 连续"补不齐"（环内可用内容不足）多少轮后，才回落一次绝对 seek。
	/// 每轮间隔 = VocalSyncCooldownMs(1.5s)，故最坏 ≈4.5s 才发生一次昂贵 seek。
	/// 环容量：96kHz ≈1365ms、48kHz ≈682ms —— 观察到的漂移量（60~600ms）都落在环容量内，
	/// 故实际极少走到这条回落路径。
	/// </summary>
	private const int VocalRealignPartialStreakLimit = 3;
	/// <summary>realign 一次最多接受多少毫秒的滞后（防御性上限 ≈41s @96kHz），避免异常巨大的
	/// 滞后把 uint 撑爆；更大的 gap 由 CatchUpVocalAfterStall 的 5s 上限负责。</summary>
	private const double VocalRealignMaxLagMs = 40000.0;
	/// <summary>人声"超前"（lag&lt;0）时绝对 seek 的最短间隔。realign 只能前推，超前必须回退，
	/// 而回退没有廉价手段 → 用限流把它压成低频事件，避免退化成每 1.5s 一次的昂贵循环。</summary>
	private const double VocalBackwardSeekMinIntervalMs = 10000.0;
	private int _vocalRealignPartialStreak = 0;
	private double _lastVocalBackwardSeekAtMs = 0.0;

	public void reset_vocal_sync()
	{
		_lastVocalSyncCheckMs = -1000.0;
		_vocalSyncOffense = 0;
		_lastVocalSyncAtMs = 0.0;
		// realign 的连续失败计数与"超前 seek 限流"也归零：play/resume/换曲都是新起点
		_vocalRealignPartialStreak = 0;
		_lastVocalBackwardSeekAtMs = 0.0;
	}

	private void TickVocalSync()
	{
		if (!(_audioOutput is MiniaudioAudioOutputBridge ma))
		{
			return;
		}
		if (!ma.IsVocalLoaded)
		{
			return;
		}
		// 用户显式关掉了人声：只保证它不响，不做任何"恢复"动作
		if (_vocalDisabledByUser)
		{
			if (ma.IsVocalPlaying())
			{
				ma.PauseVocal();
			}
			return;
		}
		// 人声已自然结束：不再尝试恢复。
		// 【必须判这一条】native 的 ma_bridge_vocal_play 在 vocalEndReached 时会先把解码器
		// seek 回 0 再置 vocalPlaying；而结束瞬间 native 会把 vocalPlaying 清 0、
		// 于是 IsVocalPlaying() 为 false —— 若只按"没人声在播就 Resume"，已唱完的人声会被
		// 从头再放一遍（长伴奏尾巴的曲子上就是"曲尾又唱一遍"）。
		// 旧实现用 `_vocal_initialized and audio_manager.is_vocal_finished()` 挡住了这一点。
		// 反向 seek / 重新装载会清掉 native 的 vocalEndReached，故这里不是永久闸门。
		if (ma.IsVocalFinished())
		{
			return;
		}
		// 【目标不可达闩锁】seek 连续失败（典型：目标越过了人声文件末尾）期间不要再来一次：
		// ogg 走 stb_vorbis push 模式，越界 seek 得把剩余文件解码到 EOF 才发现失败，
		// 而这里是每 1.5s 触发一次的漂移同步 —— 旧实现就在这上面反复付代价（真机日志里
		// 217863 → 219474 → 221074 → 222658ms 那串递增的失败），后台听歌时表现为持续卡顿。
		// 闩锁由一次成功 seek / 重载人声 / 换曲清除，所以用户把人声拖回范围内会自然恢复。
		if (_vocalSeekSuspended)
		{
			// 闩锁期间不做漂移重对齐（每次尝试都注定失败且代价高），但要把人声按住：
			// 音频回调里的偏移门控（TickVocalOffsetGateInCallback）在人声落后、
			// MIDI 走到 |vocal_offset_ms| 时会放行一次 PlayVocal，这里兜住它，避免错位内容出声。
			if (ma.IsVocalPlaying())
			{
				ma.PauseVocal();
			}
			return;
		}
		double rawMs = get_raw_position_ms();
		double offsetMs = get_vocal_offset_ms();
		// 【比较基准 = MIDI **可听内容**位置，不是渲染帧钟】rawMs（= RenderedPosition）在系统时钟
		// 模式下与"实际听到的 MIDI 内容"会在一次设备停顿后差出整个停顿长度（详见 GetMidiContentClockMs）：
		// 那时人声位置与 RenderedPosition 看着一致、实际内容却错开，按它比较永远不会触发纠正。
		// 用可听内容位置做基准，停顿才会被判成"人声落后"并自动追平（与音频回调内的
		// CatchUpVocalAfterStall 同一套判据，两者不会互相打架）。
		// 新语义：正 offset = 人声领先 → 期望人声位置 = midi + offset（旧版 midi - offset）。
		double expected = GetMidiContentClockMs() + offsetMs;

		if (!ma.IsVocalPlaying())
		{
			// 只在 MIDI 已跨过人声起点后恢复
			if (expected >= 0.0 && playing)
			{
				ma.ResumeVocal();
				_lastVocalSyncCheckMs = rawMs;
			}
			return;
		}
		if (expected < 0.0)
		{
			ma.PauseVocal();
			ma.SeekVocal(0.0);
			return;
		}
		if (Math.Abs(rawMs - _lastVocalSyncCheckMs) < 100.0)
		{
			return;
		}
		double vocalPos = ma.GetVocalPositionMs();
		double diff = Math.Abs(vocalPos - expected);
		if (diff > _vocalSyncThresholdMs)
		{
			_vocalSyncOffense++;
		}
		else
		{
			_vocalSyncOffense = 0;
		}
		double nowMs = Time.GetTicksMsec();
		if (_vocalSyncOffense >= VocalSyncOffenseNeeded && nowMs - _lastVocalSyncAtMs >= VocalSyncCooldownMs)
		{
			_lastVocalSyncAtMs = nowMs;
			_vocalSyncOffense = 0;

			// 【纠正动词】lag > 0（人声落后）走 O(1) 一次性时齐；lag <= 0（人声超前）只能限流绝对 seek。
			// 旧的"一律 ma.SeekVocal(expected)"之所以会自持：绝对重定位把 seek 自身耗时变成一个新的
			// 滞后（实测 19~593ms，且 ∝ 目标位置），于是 diff 永远超阈值、每 1.5s 必然再来一次。
			double lagMs = expected - vocalPos;
			if (lagMs > 0.0)
			{
				int sr = ma.VocalSampleRate;
				uint want = sr > 0
					? (uint)Math.Min(lagMs, VocalRealignMaxLagMs) * (uint)sr / 1000u
					: 0u;
				uint applied = want > 0 ? ma.RealignVocalFrames(want) : 0u;

				if (want == 0)
				{
					// 滞后不足 1ms（不足一帧）：无需任何动作
					_vocalRealignPartialStreak = 0;
				}
				else if (applied == want)
				{
					_vocalRealignPartialStreak = 0;      // 完全闭合：本轮结束，闭环被打破
				}
				else if (++_vocalRealignPartialStreak >= VocalRealignPartialStreakLimit)
				{
					// 环内可用内容不足以一次闭合（大滞后，通常来自一次长停顿）：连续多轮补不齐
					// 才回落一次绝对 seek。它的自身耗时会在下一轮被 realign 收掉，故不会自持。
					_vocalRealignPartialStreak = 0;
					if (!ma.SeekVocal(expected) && ma.VocalSeekFailStreak >= VocalSeekFailStreakLimit)
					{
						SuspendVocalPositioning("drift seek failed", expected, get_vocal_length_ms());
					}
				}
			}
			else
			{
				// 人声超前：realign 只能前推，帮不上；限流绝对 seek（最短间隔 10s）
				if (nowMs - _lastVocalBackwardSeekAtMs >= VocalBackwardSeekMinIntervalMs)
				{
					_lastVocalBackwardSeekAtMs = nowMs;
					if (!ma.SeekVocal(expected) && ma.VocalSeekFailStreak >= VocalSeekFailStreakLimit)
					{
						SuspendVocalPositioning("drift seek failed", expected, get_vocal_length_ms());
					}
				}
			}
		}
		_lastVocalSyncCheckMs = rawMs;
	}

	// ===================== 播放模式持久化 =====================
	//
	// 播放模式（repeat_mode）的**唯一持久化位置是 MidiCore 的播放列表 meta**（_id="playlist"）：
	// MidiCore.SetRepeatMode → Save() 落盘、EnsureLoaded() 读回，与列表本体同生共死。
	//
	// 重构期间这里曾有一对从 ConfigManager 读写 [Playback] repeat_mode 的辅助方法，实际是死代码：
	// ConfigManager 是懒创建单例、不入场景树，`GetNodeOrNull("/root/ConfigManager")` 恒为 null，
	// 于是"读"永远早退、"写"永远落空（_systemClockRequested 那套同类问题见 set_global_playback_config）。
	// 已删除，避免留下"看起来会落盘、其实不会"的假象。

	// ===================== UI 状态暂停策略 =====================

	/// <summary>切到非播放页面（设置页、曲库浏览等）一律暂停。</summary>
	private void ConnectUiStatePolicy()
	{
		if (_uiPolicyConnected)
		{
			return;
		}
		var ui = GetNodeOrNull("/root/UiStatMGR");
		if (ui == null || !ui.HasSignal("state_changed"))
		{
			return;
		}
		_uiPolicyConnected = true;
		ui.Connect("state_changed", Callable.From<int, int>(OnUiStateChanged));
	}

	// UIStateManager.UIState（见 Core/UIStateManager.gd）：允许出声的三个页面
	private const int UiStatePlayView = 6;
	private const int UiStateTrackView = 21;
	private const int UiStateMusicPlayerView = 9;

	private void OnUiStateChanged(int oldState, int newState)
	{
		if (newState == UiStatePlayView || newState == UiStateTrackView || newState == UiStateMusicPlayerView)
		{
			return;
		}
		if (playing)
		{
			pause_with_vocal();
		}
	}

	// ===================== 媒体通知后端 =====================

	private void InitMediaBackend()
	{
		EnsureMediaBackend();
	}

	/// <summary>
	/// 确保媒体后端就绪。**每帧调用**：Android 的 Java 插件由 Godot 在渲染线程上异步注册，
	/// _Ready 时 `Engine.GetSingleton("AndroidBridge")` 往往还是 null；只连一次会永远连不上，
	/// 表现为"媒体键/通知栏上下首完全没反应"。
	/// </summary>
	private void EnsureMediaBackend()
	{
		string os = _osName;
		if (os == "Android")
		{
			var backend = AndroidBackend();
			if (backend == null)
			{
				return;   // 插件尚未注册，下帧再试
			}
			// 媒体状态文件的绝对路径由 Java 侧给出（getExternalFilesDir），
			// 在 C# 里硬编码 "/storage/emulated/0/Android/data/<pkg>/files" 在工作资料
			// 等场景下会与 Java 实际读取的目录不一致 → 后台换曲后通知栏/封面静默不更新。
			// 只在主线程解析一次并缓存（后台线程不能碰 Java/Engine 调用）。
			//
			// 【不要用 HasMethod 判断 Java 插件能力】Godot 的 JNISingleton 只重写了 callp
			// （自带 @UsedByGodot 方法表），没有重写 has_method —— 见
			// platform/android/api/jni_singleton.{h,cpp}，故对 Java 插件对象 has_method 恒为 false，
			// 而 Call 是通的。用 HasMethod 守卫 = 这段代码永远不执行（静默失效）。
			if (!_mediaStatePathResolved)
			{
				var pv = backend.Call("get_media_state_path");
				if (pv.VariantType == Variant.Type.String && !string.IsNullOrEmpty(pv.AsString()))
				{
					_mediaStatePath = pv.AsString();
					_mediaStatePathResolved = true;
					ThreadSafeLog.Print($"[MeltySynthPlayer] 媒体状态文件路径: {_mediaStatePath}");
					// 后台日志也落到同一个权威目录（MarkMainThread 里的硬编码路径在工作资料/
					// 副用户下不可写，那样熄屏期间的后台日志只剩排队，看不到实时进度）。
				}
			}
			if (_mediaBackendReady)
			{
				return;
			}
			_mediaBackendReady = true;
			RegisterCommandSignalIfAny();
			ThreadSafeLog.Print("[MeltySynthPlayer] 媒体后端已就绪（AndroidBridge）");
			// 同上：直接调用，不能用 HasMethod 守卫（否则请求永远不会发出）。
			// Android 13+ 的 POST_NOTIFICATIONS 是运行时权限，不请求就没有媒体通知。
			backend.Call("ensure_notification_permission");
		}
		else if (os == "Windows" && _smtcBackend == null)
		{
			// Windows：非 autoload，按需实例化 C# SMTC 节点（Android 目标不编译该文件）
			var script = GD.Load<Script>("res://CSharp/MediaSessionControlCs.cs");
			if (script != null)
			{
				var node = script.Call("new").AsGodotObject();
				if (node is Node n)
				{
					AddChild(n);
					_smtcBackend = n;
				}
			}
		}
		else if (os == "Linux" && _smtcBackend == null)
		{
			// Linux：非 autoload，按需实例化 C# MPRIS 节点（非 linuxbsd 构建不编译该文件）。
			// 通过 MPRIS2 (D-Bus) 暴露系统媒体控件，GNOME/KDE/Xfce 等桌面环境原生支持，
			// 无需按桌面环境分别适配。
			var script = GD.Load<Script>("res://CSharp/MediaSessionControlLinux.cs");
			if (script != null)
			{
				var node = script.Call("new").AsGodotObject();
				if (node is Node n)
				{
					AddChild(n);
					_smtcBackend = n;
					ThreadSafeLog.Print("[MeltySynthPlayer] 媒体后端已就绪（MediaSessionControlLinux）");
				}
			}
		}
	}

	private bool _mediaBackendReady = false;
	/// <summary>media_state.json 的绝对路径：优先由 Java 侧 getExternalFilesDir 给出（主线程解析一次）。
	/// 为空时回退到硬编码路径，保证行为不退化。</summary>
	private volatile string _mediaStatePath = "";
	private volatile bool _mediaStatePathResolved = false;


	private GodotObject AndroidBackend()
	{
		return Engine.HasSingleton("AndroidBridge") ? Engine.GetSingleton("AndroidBridge") : null;
	}

	private void RegisterCommandSignalIfAny()
	{
		var backend = AndroidBackend();
		if (backend == null)
		{
			return;
		}
		if (!backend.HasSignal("command_received"))
		{
			ThreadSafeLog.PrintErr("[MeltySynthPlayer] AndroidBridge 缺少 command_received 信号");
			return;
		}
		var callable = Callable.From<string, double>(OnMediaCommandSignal);
		if (!backend.IsConnected("command_received", callable))
		{
			var err = backend.Connect("command_received", callable);
			ThreadSafeLog.Print($"[MeltySynthPlayer] 已连接 AndroidBridge.command_received err={err}");
		}
		// 音频焦点：Java 侧 OnAudioFocusChangeListener → audio_focus_changed(state)，
		// 这里转成同名 C# 信号供 GDScript（PlaybackDisplay → PlayView）消费。
		if (backend.HasSignal("audio_focus_changed"))
		{
			var focusCallable = Callable.From<int>(OnAudioFocusChangedSignal);
			if (!backend.IsConnected("audio_focus_changed", focusCallable))
			{
				var ferr = backend.Connect("audio_focus_changed", focusCallable);
				ThreadSafeLog.Print($"[MeltySynthPlayer] 已连接 AndroidBridge.audio_focus_changed err={ferr}");
			}
		}
	}

	/// <summary>音频焦点变化：只做转发，不在这里决定暂停/恢复策略
	/// （策略归显示层：打歌页要弹暂停菜单，播放器页只需停播）。</summary>
	private void OnAudioFocusChangedSignal(int state)
	{
		ThreadSafeLog.Print($"[MeltySynthPlayer] 音频焦点变化: state={state}");
		EmitSignal(SignalName.audio_focus_changed, state);
	}

	/// <summary>
	/// 主动触发一次托管堆回收，供 GDScript（MemoryGC / 后台内存压力）调用。
	///
	/// 为什么值得主动做：`dumpsys meminfo` 里我们的 Native Heap 常驻约 100MB，
	/// 其中一大块是 CoreCLR 的 GC 堆已提交页 —— 而 CoreCLR 默认**不主动把已提交页还给 OS**，
	/// 要等下一次分配压力或 GC 才可能收缩，空闲进程可能长期占着。
	/// 大块临时分配之后（SoundFont 30MB 解析、MIDI 解析的成批临时数组）主动收一次，
	/// 能把已经变成垃圾的那批还回去。
	///
	/// 代价：gen2 全回收 + LOH 压缩会停顿几十毫秒级，**绝不能放在对局中或切曲关键路径上**；
	/// 调用点是后台内存回收，那个时机没有实时性要求。
	///
	/// 【但"后台"不等于"没有实时性要求"】后台正在听歌时（熄屏/挂留），播放是活的、
	/// 实时性要求与前台完全相同。阻塞式 gen2 + WaitForPendingFinalizers 是**全托管线程 STW**：
	/// 音频回调线程（native→managed 反向 P/Invoke）会在进入 managed 的安全点上被一起挂住，
	/// 设备缓冲（256×2 ≈ 5.3ms）立刻耗尽 → 听感上"突然卡一下"。而卡顿期间墙钟仍在走，
	/// 系统时钟模式下 sequencer 会把这段时间的事件一次性补发（MIDI 内容抢跑到墙钟位置），
	/// 人声却停在原地 —— 这正是后台播放"卡一下之后 MIDI 与人声不同步"的来源。
	/// 因此**播放期间只请求后台非阻塞回收**（只有极短的 gen0/gen1 停顿），
	/// 真正阻塞式的全回收留给"设备停着"的时机（内存回收在暂停/停止后仍会再来）。
	/// </summary>
	public void collect_managed_garbage()
	{
		bool audioLive = playing && !_paused
			&& _audioOutput is MiniaudioAudioOutputBridge { IsPlaying: true };
		var before = System.GC.GetTotalMemory(false);
		if (audioLive)
		{
			// blocking:false = 后台 GC（标记阶段与用户线程并发，只有极短的 gen0/gen1 停顿）；
			// compacting:false 是后台回收的硬性要求（非阻塞就不能搬 LOH）。
			System.GC.Collect(2, System.GCCollectionMode.Optimized, blocking: false, compacting: false);
		}
		else
		{
			System.GC.Collect();
			System.GC.WaitForPendingFinalizers();
			// 再收一次：第一次回收触发的 finalizer 可能又释放了新的可回收对象
			System.GC.Collect();
		}
		var after = System.GC.GetTotalMemory(false);
		ThreadSafeLog.Print($"[MeltySynthPlayer] 托管堆 GC: {before / 1048576.0:F1}MB -> {after / 1048576.0:F1}MB" +
			(audioLive ? "（非阻塞：音频正在播放）" : ""));
	}

	private void OnMediaCommandSignal(string action, double posMs)
	{
		if (action != "bg_tick")   // 每秒一次的唤醒不该刷屏（真正的换曲会自己打日志）
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] 媒体命令: {action} ({posMs:F0}ms)");
		}
		HandleMediaCommandExternal(action, posMs);
	}

	private void PollMediaCommands()
	{
		if (_smtcBackend != null && _smtcBackend.HasMethod("poll_command"))
		{
			var res = _smtcBackend.Call("poll_command").AsGodotArray();
			if (res.Count > 0)
			{
				string action = res[0].AsString();
				double pos = res.Count > 1 ? res[1].AsDouble() : -1.0;
				HandleMediaCommandExternal(action, pos);
			}
		}
	}

	/// <summary>外部命令统一入口：处理 + 回推权威状态。</summary>
	private void HandleMediaCommandExternal(string action, double posMs)
	{
		// 【Java ticker 的"喂"】熄屏/后台时帧回调不跑，但主线程仍在派发信号（媒体按钮就是这么生效的）。
		// 这里做的检查与前台 _Process 完全相同 —— 自动切歌因此不需要独立线程，也不需要回调换手。
		if (action == "bg_tick")
		{
			// 深后台 _Process 停跑时只有 bg_tick 在主线程派发：借机把后台线程入队的日志打出去
			ThreadSafeLog.Flush();
			TickEndOfSequenceOnMainThread();
			// 收敛后台线程攒下的换曲结果：bg_tick 在主线程派发，正好借此补发信号 /
			// 更新媒体通知（深后台 _Process 不跑时则等回前台由 TickTransport 收敛）。
			ConvergeBackgroundAdvance();
			// 后台每秒一次的"人声漂移自检"：熄屏/后台时 _Process 不跑，前台那套
			// TickVocalSync 也就不会执行 —— 而设备停顿（阻塞式 GC、音频焦点被别的 App 抢走、
			// 路由切换）恰恰最容易发生在后台。这里借 Java ticker 每秒叫醒主线程的机会补一次，
			// 让后台也能自愈（前台照旧每帧跑，两条路径同一份实现，不会互相干扰）。
			TickVocalSync();
			return;
		}
		// 【媒体门控：未注册媒体会话就丢弃 —— 等价旧 `SystemMediaSession` 的
		// `if not has_view(): return`】判据是**注册状态**而不是页面状态，理由见
		// is_media_command_allowed_here 的说明。PlayView 刻意不注册，于是
		// "打歌中按耳机键无效果"由注册状态天然保证，不会被打断、也不会误重开歌单。
		if (!is_media_command_allowed_here())
		{
			ThreadSafeLog.Print($"[MeltySynthPlayer] 忽略外部媒体命令（未注册媒体视图）: {action}");
			return;
		}

		// MPRIS 的 Shuffle / LoopStatus 写操作：换算成播放列表的 repeat_mode 后交给
		// set_repeat_mode，与页面自己的循环按钮走同一条持久化/信号链路。
		if (action == "set_repeat_mode")
		{
			int mode = (int)Math.Round(posMs);
			if (mode < MidiCore.REPEAT_SEQUENTIAL || mode > MidiCore.REPEAT_SHUFFLE)
			{
				return;
			}
			set_repeat_mode(mode);
			PushMediaState(true);
			return;
		}

		// 上下首：切歌/起播是**播放器行为**，无条件交给中心执行器（与旧 `_on_backend_command`
		// 一致 —— handle_media_command 内部自己 ensure_user_playlist + play_next/play_previous，
		// 冷启动/从 TrackView 试听切入时由它负责切到用户歌单）。后台/熄屏时这条纯播放器
		// 链路本就工作正常：媒体按钮生效不依赖 UI 在跑。
		// 页面切换不在此处直接做：只发一个导航信号，由 UI 侧（Main）决定何时切页面——
		// 免得视图实例化/入场动画这些按帧推进的活堵在媒体命令处理里（后台时尤其）。
		//
		// 【信号必须在切歌之前发】Main 侧是 call_deferred 切页，而切歌引发的
		// TrackView"下方换曲"重载同样是 call_deferred（_current_song_changed 处理器排队）——
		// 两者进同一个 deferred 队列，按发出顺序 FIFO 执行。若先切歌再发信号，重载会排在
		// 切页前面跑完：彼时会话所有者还是 TrackView（播放器页尚未 claim），重载尾部的
		// start_preview + claim_session 把会话打回单曲槽试听（session_single=true），
		// 之后切页的 claim 也于事无补 —— 播放器页的列表会话被抢走，曲终不推进、
		// 文件级单曲循环（23:16 实测： Escape 播完原地重播）。
		// 先发信号则队列变为「切页（register_view→claim 播放器页）→ 重载（_owns_session
		// 守卫见所有者已易主，直接返回）」，试听会话不会再被重新抢占。
		if (action == "next" || action == "prev")
		{
			EmitSignal(SignalName.navigate_to_player_requested);
			handle_media_command(action, posMs);
			PushMediaState(true);
			return;
		}
		handle_media_command(action, posMs);
		PushMediaState(true);
	}

	/// <summary>
	/// 当前是否接受系统媒体命令。**等价于旧实现 `SystemMediaSession.has_view()`** ——
	/// 只要有页面注册了媒体会话（播放器页 / TrackView）就接受，与"此刻停在哪个页面"无关。
	///
	/// 【为什么不能用 UI 状态代替（曾经就是这么写的，会丢命令）】
	/// 旧的门是**注册状态**：`if not has_view(): return`。改成"current_state ∈ {播放器页, TrackView}"
	/// 之后，凡是"已注册但 current_state 不是这两个值"的窗口 —— 视图切换过渡期间、叠层子页推栈、
	/// 回前台后的状态对账、TrackView 内的次级状态 —— 都会把合法的系统命令直接丢掉，
	/// 表现为**后台拖通知栏进度条没反应/像卡住**（55b11058 及以前没有这个问题）。
	/// 深后台/熄屏时 UI 状态根本不变，注册状态才是权威；PlayView 刻意不注册，
	/// 于是"打歌中按耳机键无效果"这条语义由注册状态天然保证，无需页面判断。
	/// </summary>
	public bool is_media_command_allowed_here() => _mediaViewRegistered;


	private ulong _lastMediaPushTicks = 0;
	private const ulong MediaPushIntervalMs = 500;

	// ===== 媒体元数据缓存 =====
	// 推送节流到 0.5s 一次，但"歌名/专辑/封面"在一次播放里是不变的：每次重算会走
	// ResolveChartTitle（两次 LiteDB 查字段）、GetChartFieldPlain、GetCoverPath ——
	// 之前更是整份 GetChartJson（组装完整 MidiData 字典，含 search_* 副本）只为读一个
	// album_name。纯后台听歌时这是白烧的 CPU，故只在**换曲**时重算一次。
	private string _mediaMetaKey = null;
	private string _mediaMetaTitle = "";
	private string _mediaMetaAlbum = "";
	private byte[] _mediaMetaCover = Array.Empty<byte>();

	/// <summary>按需重建媒体元数据缓存（key 未变则零开销）。</summary>
	private void EnsureMediaMetadata(ChartDb db)
	{
		if (_mediaMetaKey == _currentKey)
		{
			return;
		}
		_mediaMetaKey = _currentKey;
		_mediaMetaTitle = ResolveChartTitle(db, _currentKey);
		// 纯字段读取：不组装 Godot 字典（原实现为取 album_name 调了整份 GetChartJson）
		_mediaMetaAlbum = db != null ? db.GetChartFieldPlain(_currentKey, "album_name") : "";
		_mediaMetaCover = ResolveCoverPng(db, _currentKey);
	}

	/// <summary>
	/// 撤下系统媒体通知并清空媒体侧状态（离开播放器页 / 音轨页 = 退出播放时调用）。
	///
	/// 旧 SystemMediaSession.unregister_view 在 stop() 之后还会 `_backend.clear()`：
	/// 页面注销 = 没人听了，通知与前台服务一并撤掉。重构后只调了 stop()，
	/// 于是通知会以 STOPPED 状态一直挂在通知栏里（前台服务也不退）。
	/// 只动媒体状态，不影响播放器的当前曲/播放列表（TrackView 还要复用当前曲）。
	/// </summary>
	public void clear_media_notification()
	{
		_mediaViewRegistered = false;   // 注销视图：后续周期推送不得再重建通知
		_mediaCleared = true;
		_mediaMetaKey = null;
		AndroidBackend()?.Call("clear");
		_smtcBackend?.Call("clear");
	}

	/// <summary>页面注册媒体会话（播放器页 / TrackView）＝ 旧 SystemMediaSession.register_view。</summary>
	public void register_media_view()
	{
		_mediaViewRegistered = true;
		PushMediaState(true);   // 立刻推一次，避免等下一个节拍
	}

	/// <summary>[诊断/回归] 当前是否有页面注册了媒体会话。</summary>
	public bool is_media_view_registered() => _mediaViewRegistered;


	/// <summary>立刻推一次媒体状态（页面注册时调用，避免等下一个 0.5s 节拍）</summary>
	public void refresh_media_state() => PushMediaState(true);

	/// <summary>向系统推送播放状态与元数据。force=true 无视节流。</summary>
	private void PushMediaState(bool force)
	{
		if (!_mediaStateSupported)
		{
			return;
		}
		// 【旧 has_view() 门】没有页面注册时不推送，且保证通知处于已撤下状态。
		// 少了这道门，周期推送会把刚撤下的通知又建回来（见 _mediaViewRegistered 的说明）。
		if (!_mediaViewRegistered)
		{
			if (!_mediaCleared)
			{
				clear_media_notification();
			}
			return;
		}

		// 【Android 不再周期推送位置】系统按 PlaybackState(position, speed, updated) 自行外推，
		// 周期性推送纯属 JNI / 系统服务开销。事件点（play/pause/seek/换歌/恢复）走 force=true；
		// 非 force 的调用只在"播放态发生变化"时才真推。
		if (_isAndroid && !force && playing == _lastPushedPlaying)
		{
			return;
		}
		// 位置推送节流：系统侧按 playback_rate 自行外推，无需每帧刷新（JNI/COM 调用很贵）
		ulong now = Time.GetTicksMsec();
		if (!force && now - _lastMediaPushTicks < MediaPushIntervalMs)
		{
			return;
		}
		_lastMediaPushTicks = now;
		_lastPushedPlaying = playing;
		if (_isAndroid && AndroidBackend() == null)
		{
			return;
		}
		if (string.IsNullOrEmpty(_currentKey))
		{
			if (!_mediaCleared)
			{
				clear_media_notification();
			}
			return;
		}
		_mediaCleared = false;

		var db = GetNodeOrNull<ChartDb>("/root/ChartDB");
		EnsureMediaMetadata(db);
		double durationMs = get_duration_ms();
		double positionMs = Math.Max(0.0, get_position_ms());

		if (_isAndroid)
		{
			AndroidBackend()?.Call("update_state", playing, positionMs, durationMs,
				_mediaMetaTitle, _mediaMetaAlbum, _mediaMetaCover);
		}
		else if (_smtcBackend != null)
		{
			_smtcBackend.Call("update_state", playing, positionMs, durationMs,
				_mediaMetaTitle, _mediaMetaAlbum, _mediaMetaCover);
			// Linux MPRIS 额外暴露循环/随机；属性变化由后端自己发 PropertiesChanged
			if (_smtcBackend.HasMethod("update_repeat_mode"))
			{
				_smtcBackend.Call("update_repeat_mode", get_repeat_mode());
			}
		}
	}

	/// <summary>
	/// 读封面位图。res:// 下的封面是**已导入**资源（导出包里没有原始 jpg），
	/// 统一走 ResourceLoader 取纹理再拿图：编辑器与导出包都成立。
	/// 取不到图（未导入的裸文件等）才退回按文件读；user:// 与绝对路径直接读文件。
	///
	/// 不能对 res:// 调 GlobalizePath：它会把 res:// 拼成磁盘路径，
	/// 导出包里那条路径根本不存在，Image 直接打不开。
	/// </summary>
	private static Image LoadCoverImage(string path)
	{
		if (path.StartsWith("res://"))
		{
			var img = ResourceLoader.Load<Texture2D>(path)?.GetImage();
			if (img != null)
			{
				return img;
			}
		}
		return Image.LoadFromFile(path);
	}

	private byte[] ResolveCoverPng(ChartDb db, string key)
	{
		string path = db != null ? db.GetCoverPath(key) : "";
		if (string.IsNullOrEmpty(path))
		{
			return Array.Empty<byte>();
		}
		if (_lastPushedCoverPath == path && _lastPushedCover.Length > 0)
		{
			return _lastPushedCover;
		}
		if (_coverPngCache.TryGetValue(path, out var cached))
		{
			_lastPushedCoverPath = path;
			_lastPushedCover = cached;
			return cached;
		}
		try
		{
			var img = LoadCoverImage(path);
			if (img == null)
			{
				return Array.Empty<byte>();
			}
			if (img.IsCompressed())
			{
				img.Decompress();
			}
			var png = img.SavePngToBuffer();
			_coverPngCache[path] = png;
			_lastPushedCoverPath = path;
			_lastPushedCover = png;
			return png;
		}
		catch (Exception e)
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 封面编码失败: {path} ({e.Message})");
			return Array.Empty<byte>();
		}
	}


	// ===================== 后端能力门面（UI 直调） =====================

	/// <summary>播放（含置位暂停态 + 广播）。UI 用。</summary>
	public void play_transport()
	{
		_paused = false;
		if (!play())
		{
			return;
		}
		EmitSignal(SignalName.playback_state_changed);
	}

	// ===== 视觉校准延迟（Gameplay/audio_playback_delay）=====
	private double _audioDelayMs = 0.0;

	/// <summary>下发视觉校准延迟（GDScript 按输出是否蓝牙算好），范围与校准弹窗一致为 ±1000ms。</summary>
	public void set_audio_delay_ms(double ms) => _audioDelayMs = Math.Clamp(ms, -1000.0, 1000.0);


	/// <summary>
	/// 供显示用的位置：扣除视觉校准延迟（与旧 GDScript _process 口径一致）。
	///
	/// 【负值透出是防御，不是机制】开局预卷原走 C# 负时间轴（seek 负值 + offset 越零），
	/// 当时这里必须把负值原样透出，否则 Math.Max(0.0, ...) 会把预卷钳成 0 —— 真机表现：
	/// 准备动画结束后 current_time 从 0 起跳，第一批音符生成即过线 → 开局全部 Miss，
	/// 判定钟要几十秒才校准回来。预卷去负化（2026-10）后负时间轴不再存在（预卷改为
	/// PlayView 主线程倒计时，显示值自己算，不经本方法），本分支保留仅为兜底：
	/// 真出现负值说明有路径漏迁，透出好过静默钳错。
	/// 校准延迟只对"已经超过 0 的播放位置"有意义。
	/// </summary>
	public double get_visual_position_ms()
	{
		double pos = get_position_ms();
		if (pos < 0.0)
		{
			return pos;
		}
		return Math.Max(0.0, pos - _audioDelayMs);
	}

	// ===== 人声门面（原 GDScript MidiPlaybackManager 的转发）=====

	public bool play_vocal_file(string path, double offsetMs)
	{
		if (string.IsNullOrEmpty(path) || !(_audioOutput is MiniaudioAudioOutputBridge ma))
		{
			return false;
		}
		if (path.StartsWith("res://"))
		{
			// miniaudio 只能解码原生文件系统路径；内置 res:// 人声在 PCK 内无法直接读取
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 内置 res:// 人声不受支持: {path}");
			return false;
		}
		string native = GlobalizeNativePath(path);
		if (_loadedVocalFilePath != native)
		{
			if (!FileExistsSafe(native))
			{
				return false;
			}
			if (!ma.LoadVocalFile(native))
			{
				return false;
			}
			_loadedVocalFilePath = native;
		}
		bool positioned = ma.SeekVocal(Math.Max(0.0, offsetMs));
		if (_vocalDisabledByUser || _vocalMutedBySpeed || _vocalSeekSuspended)
		{
			ma.PauseVocal();
		}
		else
		{
			ma.ResumeVocal();
		}
		if (positioned)
		{
			// 起播前定位成功 = 新会话：清掉"目标不可达"闩锁（失败则保留，由上层判断）
			ClearVocalSeekSuspension();
		}
		return true;
	}

	public void stop_vocal_file()
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			ma.StopVocal();
		}
	}

	/// <summary>
	/// 显示侧显式指定人声文件，并立刻对齐到给定 MIDI 位置起播。
	///
	/// 与 <see cref="apply_chart_audio_config"/> 的分工：那条路从 chart_runtime 读权威配置，
	/// 而 TrackView 中途「导入人声 / 切回启用人声」时新路径可能还只在显示侧的 MidiData 里
	/// （尚未落盘到 chart_runtime），所以这里由调用方把路径与偏移直接传进来——
	/// 也就是"Godot 只在真的需要时才把数据交过来"。
	/// </summary>
	public bool start_vocal_at(string path, double offsetMs, double midiPositionMs)
	{
		if (string.IsNullOrEmpty(path) || !(_audioOutput is MiniaudioAudioOutputBridge ma))
		{
			return false;
		}
		if (path.StartsWith("res://"))
		{
			// miniaudio 只能解码原生文件系统路径；内置 res:// 人声在 PCK 内无法直接读取
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 内置 res:// 人声不受支持: {path}");
			return false;
		}
		string native = GlobalizeNativePath(path);
		// 绝对路径用 System.IO（后台/主线程都安全）；res:// 走主线程引擎回退
		if (!FileExistsSafe(native))
		{
			ThreadSafeLog.PrintErr($"[MeltySynthPlayer] 人声文件不存在: {native}");
			return false;
		}
		if (_loadedVocalFilePath != native)
		{
			if (!ma.LoadVocalFile(native))
			{
				return false;
			}
			_loadedVocalFilePath = native;
		}
		_vocalFinishedSignaled = false;
		ma.SetVocalVolume(_vocalVolumeLinear);
		// 偏移门控先就位，再按 MIDI 位置对齐（SeekVocalToMidi 现在是 midi + offset）。
		// 负值（人声落后）合法，不再 clamp。
		ma.SetVocalOffsetMs(offsetMs);
		ma.ResetVocalOffsetGate();
		// 起播/暂停由 SeekVocalToMidi 按 playing 与人声抑制状态决定
		SeekVocalToMidi(midiPositionMs);
		ThreadSafeLog.Print($"[MeltySynthPlayer] 人声起播定位: {native} midi={midiPositionMs:F0}ms offset={offsetMs:F0}ms");
		return true;
	}

	/// <summary>当前曲是否装载了可用人声（UI 判断"人声轨道是否可播"用）。</summary>
	public bool has_vocal() => _audioOutput is MiniaudioAudioOutputBridge ma && ma.IsVocalLoaded;

	public void stop_vocal_playback() => stop_vocal_file();

	/// <summary>
	/// 由显示侧告知"用户在本曲里显式开关了人声"（TrackView 的人声启用按钮）。
	///
	/// 关闭时不只是停播：还要**抑制自动同步把人声又拉起来**，并按关闭处理让后续
	/// apply_chart_audio_config 不再重新装载它。旧实现把这件事记在 MidiData.vocal_enabled 上、
	/// 由 _sync_vocal_with_midi 每次检查；播放侧读不到显示侧数据，故改为显式告知。
	/// 换曲/stop 会复位回"由配置决定"。
	/// </summary>
	public void set_vocal_enabled_runtime(bool enabled)
	{
		_vocalDisabledByUser = !enabled;
		if (!enabled)
		{
			stop_vocal_file();
		}
	}

	/// <summary>音源未就绪而推迟起播中（UI 读取用）</summary>
	public bool get_deferred_play_pending() => _pendingPlayAfterLoad;


	public void set_vocal_playing(bool on)
	{
		if (_audioOutput is MiniaudioAudioOutputBridge ma)
		{
			if (on) { ma.ResumeVocal(); } else { ma.PauseVocal(); }
		}
	}

	public double get_vocal_position() =>
		_audioOutput is MiniaudioAudioOutputBridge ma ? ma.GetVocalPositionMs() : 0.0;

	public void set_vocal_volume_db(double db) => set_vocal_volume(Mathf.DbToLinear((float)db));

	public double get_vocal_volume_db() =>
		_vocalVolumeLinear <= 0.0001f ? -80.0 : Mathf.LinearToDb(_vocalVolumeLinear);

	/// <summary>
	/// 偏移设置变化而播放继续时，把人声重新对齐到当前位置。
	///
	/// 必须走 SeekVocalToMidi（新语义下按 `midi + offset` 定位，并处理"人声落后、
	/// MIDI 还没到人声起点"的情形），而不是直接 SeekVocal(raw)：直接 seek 漏掉
	/// 偏移会让刚改完偏移的人声整整偏一个 offset。
	/// </summary>
	public void apply_vocal_offset()
	{
		SeekVocalToMidi(get_raw_position_ms());
	}

	public void set_sync_threshold(double ms) => _vocalSyncThresholdMs = (float)Math.Clamp(ms, 1.0, 100000.0);

	/// <summary>当前生效的人声漂移同步阈值（毫秒）。供设置页/诊断显示与回归验证读取。</summary>
	public int get_sync_threshold_ms() => (int)Math.Round(_vocalSyncThresholdMs);


	/// <summary>播放器页 MIDI 音量（线性）。未设置过（哨兵 -1）时**回退全局默认** ——
	/// 绝不能把哨兵交给 UI：滑块 min=0 会把它钳成 0，页面随即把 0 存回配置（音量"回退"的根因）。</summary>
	public double get_player_midi_linear() =>
		_playerMidiVolumeLinear >= 0.0f ? _playerMidiVolumeLinear : _cachedDefaultMidiVolume;

	/// <summary>播放器页人声音量（dB）；未设置过返回 0dB，静音返回 -80dB</summary>
	public double get_player_vocal_db() =>
		_playerVocalVolumeLinear < 0.0f
			? (_cachedDefaultVocalLinear <= 0.0001f ? -80.0 : Mathf.LinearToDb(_cachedDefaultVocalLinear))
			: (_playerVocalVolumeLinear <= 0.0001f ? -80.0 : Mathf.LinearToDb(_playerVocalVolumeLinear));

	/// <summary>音源是否仍在加载/切换（TrackView 挂在 soundfont_reload_completed 前的等待判据）</summary>
	public bool is_soundfont_reload_pending() => IsSoundfontLoadPending;

	// ===== 音源 =====

	private bool _soundfontPreloaded = false;

	/// <summary>确保音源已下发到后端（幂等）。</summary>
	public void ensure_soundfont_loaded(string soundfontPath)
	{
		if (_soundfontPreloaded || string.IsNullOrEmpty(soundfontPath))
		{
			return;
		}
		_soundfontPreloaded = true;
		set_soundfont(soundfontPath);
	}
}
