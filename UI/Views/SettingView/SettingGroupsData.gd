## 设置项分组静态数据
## 从 SettingList.gd 外移，纯数据无逻辑
##
## ⚠ 本表**不声明默认值**，也**不关心 ini 的 section**：
##   默认值统一由 Resources/Config/config.ini 提供（唯一来源）；
##   键名与类型由 Utilities/SettingsMapper.gd 声明（也只记 key，不记 section）。
##   三个地方各管一件事：本表 = 显示名/控件类型/分组，SettingsMapper = key + 类型，
##   config.ini = key + 默认值。section 只存在于 config.ini 里，纯粹是文件排版，
##   与这里的分组没有强绑定关系 —— 想把某项挪到另一个 section，只改 ini 就行。
##   启动时 ConfigManager.validate_defaults() 会校验映射表的每个 key 都在默认配置里、
##   且 key 全局唯一，缺项直接报错——所以不会出现"改漏"。
##
## ── 分组原则（新增设置项时按此裁决，按顺序取第一个命中项）──
##   1. 改变「哪些音符存在 / 是什么类型 / 打中之后怎么算」	→ 生成设置
##   2. 改变「音符摆在哪 / 怎么下落 / 你按哪 / 触感反馈」	→ 演奏设置
##   3. 以上都不变，只影响渲染								→ 外观设置
##   4. 影响声音本身										→ 音频设置
##   5. 与游玩无关（主题、背景图、语言、存储、网络）		→ 界面设置 / 常规设置
##
## 设置项可选标记：
## - "not_implemented": true  → 该项暂未实装，load_settings 时跳过创建 UI（不显示、不保存）
##                              实装后改为 false 或删除该行即可恢复显示
## - "advanced": true         → 该项为高级设置，由 "show_advanced_settings" 开关控制可见性
##                              默认隐藏，开启"显示高级设置项"后显示
class_name SettingGroupsData
extends RefCounted

static func get_setting_groups() -> Array:
	return [
	{
		"name": "常规设置",
		"settings": [
			{
				"id": "language",
				"name_en": "Language",
				"name_zh": "语言",
				"description": "选择界面语言 / Select interface language / 選擇介面語言 / インターフェース言語を選択",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"options": [
					{"text_en": "English", "text_zh": "English"},
					{"text_en": "简体中文", "text_zh": "简体中文"},
					{"text_en": "繁體中文", "text_zh": "繁體中文"},
					{"text_en": "日本語", "text_zh": "日本語"}
				]
			},
			{
				"id": "show_advanced_settings",
				"name_en": "Show Advanced Settings",
				"name_zh": "显示高级选项",
				"description": "显示通常无需调整的高级设置项",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"applier": "advanced_visibility",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "enable_log_console",
				"name_en": "Realtime Log Console",
				"name_zh": "实时日志面板",
				"description": "按 F12 或双指下滑查看运行日志",
				"type": "TYPE_OPTION",
				"advanced": true,
				"apply_mode": "immediate",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "save_log_file",
				"name_en": "Save Log Files",
				"name_zh": "保存日志文件",
				"description": "将运行日志写入存储目录的 Logs 文件夹",
				"type": "TYPE_OPTION",
				"advanced": true,
				"apply_mode": "immediate",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "save_replay_diagnostics",
				"name_en": "Save Replay Diagnostics",
				"name_zh": "保存回放诊断",
				"description": "开启后在 ReplayDiagnostics 目录保存本地回放与谱面诊断文件（中途退出局的回放可在最近游玩记录查看）；诊断文件不会上传",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "album_sort_method",
				"advanced": true,
				"apply_mode": "immediate",
				"name_en": "Album Sort Method",
				"name_zh": "专辑排序方式",
				"description": "选择专辑默认排序方式",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "By Creation Time", "text_zh": "按创建时间"},
					{"text_en": "By Download Time", "text_zh": "按下载时间"}
				],
				"option_values": ["creation_time", "download_time"]
			},
			{
				"id": "album_sort_direction",
				"advanced": true,
				"apply_mode": "immediate",
				"name_en": "Album Sort Direction",
				"name_zh": "专辑排序方向",
				"description": "选择专辑排序方向",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Oldest First", "text_zh": "从旧到新"},
					{"text_en": "Newest First", "text_zh": "从新到旧"}
				],
				"option_values": ["asc", "desc"]
			},
			{
				"id": "online_mode",
				"name_en": "Online Mode",
				"name_zh": "线上模式",
				"description": "启用登录与谱面下载等联网功能",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "retry_connection",
				"name_en": "Network Connection",
				"name_zh": "网络连接",
				"description": "查看连接状态，失败时可点击重试",
				"type": "TYPE_BUTTON",
				"advanced": true,
				"on_click": "_retry_connection"
			},
			{
				"id": "cache_online_content",
				"name_en": "Online Content Cache",
				"name_zh": "在线内容缓存",
				"description": "缓存排行榜、评论、商店与个人资料",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "cache_show_when_offline",
				"name_en": "Show Cache When Offline",
				"name_zh": "离线显示缓存内容",
				"description": "离线时显示已缓存的在线内容",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "cover_save_location",
				"name_en": "Cover Storage Location",
				"name_zh": "封面保存位置",
				"description": "控制封面文件的保存位置，并清除其它位置的封面文件",
				"type": "TYPE_OPTION",
				"advanced": true,
				"apply_mode": "immediate",
				"applier": "cover_save_location",
				"options": [
					{"text_en": "Songs & Online Cache Folder", "text_zh": "歌曲与在线缓存文件夹"},
					{"text_en": "Online Cache Folder Only", "text_zh": "在线缓存文件夹"}
				],
				"option_values": [0, 1]
			},
			{
				"id": "clear_online_cache",
				"name_en": "Clear Online Cache",
				"name_zh": "清除在线内容缓存",
				"description": "删除本地在线内容缓存",
				"type": "TYPE_BUTTON",
				"on_click": "_clear_online_cache"
			},
			{
				"id": "clear_log_files",
				"name_en": "Clear Log Files",
				"name_zh": "清除所有日志文件",
				"description": "删除本地日志文件与回放诊断文件",
				"type": "TYPE_BUTTON",
				"advanced": true,
				"on_click": "_clear_log_files"
			},
			{
				"id": "refresh_all_chart_info",
				"name_en": "Refresh All Song Info",
				"name_zh": "刷新所有歌曲信息",
				"description": "联网刷新所有本地谱面的歌曲、专辑与统计信息",
				"type": "TYPE_BUTTON",
				"advanced": true,
				"on_click": "_refresh_all_chart_info"
			},
			{
			"id": "auto_upload_score",
			"name_en": "Auto Upload Score",
				"name_zh": "自动上传成绩",
				"description": "结算后自动上传成绩",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "show_upload_button",
				"name_en": "Show Upload Button",
				"name_zh": "显示上传按钮",
				"description": "为服务器缺失的歌曲显示上传按钮",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "server_address",
				"name_en": "Server Address",
				"name_zh": "服务器地址",
				"description": "设置服务器地址",
				"type": "TYPE_LINE_EDIT",
				"advanced": true,
			},
			{
				"id": "storage_location",
				"name_en": "Storage Location",
				"name_zh": "资源存储位置",
				"description": "设置资源与配置保存路径，重启后生效",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_storage_location_adjust"
			},
			{
				"id": "reload_builtin_resources",
				"name_en": "Reload Built-in Resources",
				"name_zh": "重置内置资源",
				"description": "重新加载内置资源",
				"type": "TYPE_BUTTON",
				"advanced": true,
				"on_click": "_reload_builtin_resources"
			},
			{
				"id": "restore_default_config",
				"name_en": "Restore Default Settings",
				"name_zh": "恢复默认配置",
				"description": "将配置项恢复为默认值（不影响资源存储位置）",
				"type": "TYPE_BUTTON",
				"advanced": true,
				"on_click": "_restore_default_config"
			},
		]
	},
	{
		"name": "音频设置",
		"settings": [
			{
				"id": "soundfont_select",
				"name_en": "Sound Font",
				"name_zh": "音源选择",
				"description": "选择 MIDI 播放使用的音源文件",
				"type": "TYPE_OPTION",
				"options": [],
				"dynamic_options": true,
				"options_provider": "_provide_soundfont_options"
			},
			{
				"id": "playback_speed_scaling",
				"name_en": "Playback Speed Scaling",
				"name_zh": "播放速度设定",
				"description": "调整音乐播放倍率，范围 0.01-3",
				"type": "TYPE_LINE_EDIT",
				"not_implemented": true,
				"unit": "x"
			},
			{
				"id": "max_polyphony",
				"name_en": "Max Polyphony",
				"name_zh": "最大复音数",
				"description": "同时发声的最大音符数，范围 16-256",
				"type": "TYPE_LINE_EDIT",
				"advanced": true,
				"unit": "音符"
			},
			{
				"id": "default_midi_volume",
				"name_en": "Default MIDI Volume",
				"name_zh": "默认MIDI音量",
				"description": "默认 MIDI 音量，范围 0-100",
				"type": "TYPE_LINE_EDIT",
				"unit": "%"
			},
			{
				"id": "default_vocal_volume",
				"name_en": "Default Vocal Volume",
				"name_zh": "默认人声音量",
				"description": "默认人声音量，范围 0-100",
				"type": "TYPE_LINE_EDIT",
				"unit": "%"
			},
			{
				"id": "audio_playback_delay",
				"name_en": "Audio Playback Delay",
				"name_zh": "音频延迟校准",
				"description": "校准音频输出延迟，范围 -1000 到 1000ms",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_delay_adjust"
			},
			{
				"id": "audio_sync_threshold",
				"name_en": "Audio Sync Threshold",
				"name_zh": "音频不同步阈值",
				"description": "MIDI 与人声进度差自动对齐阈值，范围 1-100000",
				"type": "TYPE_LINE_EDIT",
				"unit": "ms"
			},
		]
	},
	{
		"name": "生成设置",
		"settings": [
			{
				"id": "difficulty_preset",
				"name_en": "Difficulty Preset",
				"name_zh": "难度预设",
				"description": "切换难度预设；点击编辑后可修改生成设置并保存到当前预设",
				"type": "TYPE_PRESET"
			},
			{
				"id": "default_track_preset",
				"name_en": "Default Track Preset",
				"name_zh": "默认音轨预设",
				"description": "新谱面尚无已保存轨道配置时，按档位对应的音轨预设选择默认启用音轨（不覆盖已有配置）",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Easy", "text_zh": "简单"},
					{"text_en": "Normal", "text_zh": "中等"},
					{"text_en": "Hard", "text_zh": "困难"}
				]
			},
			{
				"id": "lane_count",
				"name_en": "Lane Count",
				"name_zh": "下落轨道数量",
				"description": "音符下落轨道数，范围 1-24",
				"type": "TYPE_LINE_EDIT",
				"unit": "lanes"
			},
			{
				"id": "min_block_spacing",
				"name_en": "Min Block Spacing",
				"name_zh": "最小横向音符间距",
				"description": "并排音符的最小轨道间隔，范围 0-64",
				"type": "TYPE_LINE_EDIT",
				"unit": "轨道"
			},
			{
				"id": "near_note_slide_window_seconds",
				"name_en": "Nearby Note Slide Window",
				"name_zh": "邻轨近音转滑块时间",
				"description": "自身及“最小横向音符间距”邻轨内的较晚音符，若与更早音符开始时刻相差不超过此值则转为滑块；0 为关闭，同刻和弦不触发",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "perfect_time",
				"name_en": "Perfect Time",
				"name_zh": "Perfect判定范围",
				"description": "Perfect 判定时间范围",
				"type": "TYPE_LINE_EDIT",
				"not_implemented": true,
				"unit": "ms"
			},
			{
				"id": "great_time",
				"name_en": "Great Time",
				"name_zh": "Great判定范围",
				"description": "Great 判定时间范围",
				"type": "TYPE_LINE_EDIT",
				"not_implemented": true,
				"unit": "ms"
			},
			{
				"id": "good_time",
				"name_en": "Good Time",
				"name_zh": "Good判定范围",
				"description": "Good 判定时间范围",
				"type": "TYPE_LINE_EDIT",
				"not_implemented": true,
				"unit": "ms"
			},
			{
				"id": "bad_time",
				"name_en": "Bad Time",
				"name_zh": "Bad判定范围",
				"description": "Bad 判定时间范围",
				"type": "TYPE_LINE_EDIT",
				"not_implemented": true,
				"unit": "ms"
			},
			{
				"id": "instant_block_max_time",
				"name_en": "Instant Block Max Time",
				"name_zh": "生成滑块最大时间",
				"description": "生成滑块的最大时长，范围 0-60",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "short_block_max_time",
				"name_en": "Short Block Max Time",
				"name_zh": "生成短块最大时间",
				"description": "生成点块的最大时长，范围 0-60",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "long_block_max_time",
				"name_en": "Long Block Max Time",
				"name_zh": "长条持续时间上限",
				"description": "长条时长上限，范围 0-3600（0 为不限制）",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "long_block_length_scaling",
				"advanced": true,
				"name_en": "Long Block Length Scaling",
				"name_zh": "长条时间长度缩放",
				"description": "长条时长缩放比例，范围 10-100",
				"type": "TYPE_LINE_EDIT",
				"unit": "%"
			},
			{
				"id": "max_simultaneous_blocks",
				"name_en": "Max Simultaneous Blocks",
				"name_zh": "最大并排下落音符",
				"description": "并排下落音符数上限，范围 0-64（0 为不限制）",
				"type": "TYPE_LINE_EDIT",
			},
			{
				"id": "min_tap_interval",
				"name_en": "Min Tap Interval",
				"name_zh": "连点最小时间间隔",
				"description": "点块连点最小间隔，范围 0-60",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "min_touch_cooldown_time",
				"name_en": "Min Touch Cooldown Time",
				"name_zh": "最小点击冷却时间",
				"description": "手指点击最短冷却时间，范围 0-60",
				"type": "TYPE_LINE_EDIT",
				"unit": "s"
			},
			{
				"id": "max_touch_move_speed",
				"name_en": "Max Touch Move Speed",
				"name_zh": "手指最大移动速度",
				"description": "相邻音符水平移动速度上限，范围 1-100000",
				"type": "TYPE_LINE_EDIT",
				"unit": "px/s"
			},
			{
				"id": "max_block_coalesce_time",
				"name_en": "Note Density Cap",
				"name_zh": "音符生成密度上限",
				"description": "每秒按压时刻组数上限，范围 0-1000（0 为不限制）",
				"type": "TYPE_LINE_EDIT",
				"unit": "组/秒"
			},
		]
	},
	{
		"name": "演奏设置",
		"settings": [
			{
				"id": "performing_mode",
				"name_en": "Performing Mode",
				"name_zh": "弹奏模式",
				"description": "关闭后未点击的音符仍会发声",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "play_ready_animation",
				"advanced": true,
				"name_en": "Play Ready Animation",
				"name_zh": "播放准备动画",
				"description": "播放音乐前的准备动画",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "keyboard_mode_keys",
				"name_en": "Keyboard Mode Settings",
				"name_zh": "键盘模式设置",
				"description": "设置键盘模式、键位与交替颜色",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_kb_mode_adjust"
			},
			{
				"id": "use_system_stopwatch",
				"name_en": "Use System Stopwatch",
				"name_zh": "使用系统时钟",
				"description": "使用系统时钟派发 MIDI 事件与判定",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "note_fall_adjust",
				"name_en": "Note Fall Adjust",
				"name_zh": "音符下落设置",
				"description": "调整音符下落模式、时间与缓动",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_falling_adjust"
			},
			{
				"id": "block_size",
				"name_en": "Block Size",
				"name_zh": "音符尺寸大小",
				"description": "可游玩区域容纳的音符数，范围 0.1-100",
				"type": "TYPE_LINE_EDIT",
				"unit": "个音符"
			},
			{
				"id": "judge_criteria",
				"name_en": "Touch Judging Criteria",
				"name_zh": "判定方式",
				"description": "选择音符判定方式",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Nearest", "text_zh": "最临近"},
					{"text_en": "Best Timing (First In, First Out)", "text_zh": "最佳时机(先现先判)"}
				]
			},
			{
				"id": "block_judging_width",
				"advanced": true,
				"name_en": "Block Judging Width",
				"name_zh": "音符判定宽度",
				"description": "判定宽度占音符宽度的倍数，范围 0.05-10",
				"type": "TYPE_LINE_EDIT",
				"unit": "倍宽度"
			},
			{
				"id": "judge_window_ms",
				"advanced": true,
				"name_en": "Judge Valid Zone",
				"name_zh": "判定有效区域",
				"description": "可判定音符的时间范围",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Full Vertical", "text_zh": "垂直全幅"},
					{"text_en": "1s", "text_zh": "1s"},
					{"text_en": "500ms", "text_zh": "500ms"},
					{"text_en": "250ms", "text_zh": "250ms"}
				]
			},
			{
				"id": "judge_invalid_timing",
				"advanced": true,
				"name_en": "Note Invalid Timing",
				"name_zh": "音符无效时机",
				"description": "音符出屏后的失效时机",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Immediate", "text_zh": "立即"},
					{"text_en": "After Perfect", "text_zh": "Perfect后"},
					{"text_en": "After Great", "text_zh": "Great后"},
					{"text_en": "After Good", "text_zh": "Good后"}
				]
			},
			{
				"id": "check_instant_blocks_when_finger_up",
				"advanced": true,
				"name_en": "Check Instant Blocks When Finger Up",
				"name_zh": "抬手时判定滑块",
				"description": "抬手时判定范围内的滑块",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "only_perfect_instant_blocks_before_judge",
				"advanced": true,
				"name_en": "Only Perfect Instant Blocks Before Judge",
				"name_zh": "仅判定完美滑块",
				"description": "滑块进入 Perfect 区间前无法判定",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "canvas_horizontal_padding",
				"advanced": true,
				"name_en": "Canvas Horizontal Padding",
				"name_zh": "安全区域宽度",
				"description": "屏幕左右留白宽度，范围 0-10000",
				"type": "TYPE_LINE_EDIT",
				"unit": "px"
			},
			{
				"id": "judge_line_position",
				"name_en": "Judge Line Position",
				"name_zh": "判定线高度",
				"description": "判定线距底部的高度，范围 0-10000",
				"type": "TYPE_LINE_EDIT",
				"unit": "px"
			},
			{
				"id": "judge_line_thickness",
				"name_en": "Judge Line Thickness",
				"name_zh": "判定线厚度",
				"description": "判定线外观厚度，范围 1-32",
				"type": "TYPE_LINE_EDIT",
				"unit": "px"
			},
			{
				"id": "vibrate_on_touch",
				"name_en": "Vibrate on Touch",
				"name_zh": "触摸震动反馈",
				"description": "点击音符时震动",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "vibration_duration",
				"name_en": "Vibration Duration",
				"name_zh": "震动持续时间",
				"description": "点击音符的震动时长，范围 0-5000",
				"type": "TYPE_LINE_EDIT",
				"unit": "ms"
			},
		]
	},
	{
		"name": "外观设置",
		"settings": [
			{
				"id": "block_skin_preset",
				"name_en": "Note Skin",
				"name_zh": "音符外观设定",
				"description": "选择音符皮肤",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_note_skin_adjust"
			},
			{
				"id": "note_draw_order",
				"advanced": true,
				"name_en": "Note Drawing Order",
				"name_zh": "音符绘制顺序",
				"description": "长条与其他音符重叠时的绘制层级",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Long Bars at Bottom", "text_zh": "长条置底"},
					{"text_en": "Long Bars at Top", "text_zh": "长条置顶"}
				]
			},
			{
				"id": "connect_parallel_notes",
				"name_en": "Connect Parallel Notes",
				"name_zh": "连接并排音符",
				"description": "连接同时出现的并排音符",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "connect_line_thickness",
				"name_en": "Connect Line Thickness",
				"name_zh": "连接线粗细",
				"description": "并排音符连接线粗细，范围 1-32",
				"type": "TYPE_LINE_EDIT",
				"range": [1.0, 32.0, 1.0],
				"unit": "px"
			},
			{
				"id": "custom_block_skin_texture_filter_mode",
				"advanced": true,
				"name_en": "Custom Block Skin Texture Filter Mode",
				"name_zh": "皮肤纹理过滤",
				"description": "音符皮肤的纹理过滤方式",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Nearest", "text_zh": "Nearest"},
					{"text_en": "Bilinear", "text_zh": "Bilinear"}
				]
			},
			{
				"id": "randomize_block_color",
				"name_en": "Randomize Block Color",
				"name_zh": "随机音符顏色",
				"description": "每局随机音符颜色，仅非键盘模式有效",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "sync_color_across_block_type",
				"name_en": "Sync Color Across Block Type",
				"name_zh": "统一音符颜色",
				"description": "随机颜色同时应用于各类音符与光柱",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "instant_block_color",
				"name_en": "Instant Block Color",
				"name_zh": "更改滑块颜色",
				"description": "非随机、非键盘模式下滑块颜色",
				"type": "TYPE_COLOR",
			},
			{
				"id": "short_block_color",
				"name_en": "Short Block Color",
				"name_zh": "更改点块颜色",
				"description": "非随机、非键盘模式下点块颜色",
				"type": "TYPE_COLOR",
			},
			{
				"id": "long_block_color",
				"name_en": "Long Block Color",
				"name_zh": "更改长条颜色",
				"description": "非随机、非键盘模式下长条颜色",
				"type": "TYPE_COLOR",
			},
			{
				"id": "note_glow_intensity",
				"name_en": "Note Glow Intensity",
				"name_zh": "音符发光强度",
				"description": "音符发光强度，范围 0-2",
				"type": "TYPE_LINE_EDIT",
				"range": [0.0, 2.0, 0.1]
			},
			{
				"id": "note_glow_mode",
				"name_en": "Note Glow Area",
				"name_zh": "音符发光范围",
				"description": "发光区域：中心、上色区域或整个音符",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Center Point", "text_zh": "中心点"},
					{"text_en": "Colored Area", "text_zh": "上色区域"},
					{"text_en": "Whole Note", "text_zh": "整个音符"}
				]
			},
			{
				"id": "note_glow_size",
				"name_en": "Note Glow Size",
				"name_zh": "音符发光尺寸",
				"description": "音符发光范围大小，范围 1-30",
				"type": "TYPE_LINE_EDIT",
				"range": [1.0, 30.0, 1.0]
			},
			{
				"id": "note_glow_layer",
				"name_en": "Glow Layer",
				"name_zh": "光效绘制层级",
				"description": "光效在音符下方或上方绘制",
				"type": "TYPE_OPTION",
				"advanced": true,
				"options": [
					{"text_en": "Below Notes", "text_zh": "音符下"},
					{"text_en": "Above Notes", "text_zh": "音符上"}
				]
			},
			{
				"id": "spark_adjust",
				"name_en": "Judgment Spark Effects",
				"name_zh": "判定特效设定",
				"description": "调整四种判定的粒子与缩放特效",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_spark_adjust"
			},
			{
				"id": "flash_alpha",
				"name_en": "Flash Alpha",
				"name_zh": "光柱不透明度",
				"description": "光柱不透明度，范围 0-1",
				"type": "TYPE_LINE_EDIT",
			},
			{
				"id": "beam_width_mode",
				"name_en": "Beam Width Mode",
				"name_zh": "轨道光效宽度",
				"description": "光效宽度跟随音符或轨道宽度",
				"type": "TYPE_OPTION",
				"options": [
					{"text_en": "Note Width", "text_zh": "跟随音符宽度"},
					{"text_en": "Lane Width", "text_zh": "跟随轨道宽度"}
				]
			},
			{
				"id": "custom_hud",
				"name_en": "Custom HUD",
				"name_zh": "自定义 HUD",
				"description": "进入打歌界面编辑 HUD 布局与样式",
				"type": "TYPE_BUTTON",
				"on_click": "_open_hud_customize"
			},
			{
				"id": "play_background",
				"name_en": "Play Background",
				"name_zh": "游玩界面背景",
				"description": "修改游玩界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_play_background_adjust"
			},
			{
				"id": "background_image_flash_color",
				"name_en": "Background Image Flash Color",
				"name_zh": "背景闪光颜色",
				"description": "打击音符时的背景闪光颜色",
				"type": "TYPE_COLOR",
				"edit_alpha": true,
			},
			{
				"id": "background_dim_color",
				"name_en": "Background Dim Color",
				"name_zh": "背景遮罩颜色",
				"description": "降低背景亮度的遮罩颜色",
				"type": "TYPE_COLOR",
				"edit_alpha": true,
			},
		]
	},
	{
		"name": "界面设置",
		"settings": [
			{
				"id": "theme_preset",
				"name_en": "Theme Preset",
				"name_zh": "主题色配置",
				"description": "选择界面主题配色",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"applier": "theme_preset",
				"dynamic_options": true,
				"options_provider": "_provide_theme_preset_options"
			},
			{
				"id": "appearance",
				"name_en": "Appearance Mode",
				"name_zh": "深浅色模式",
				"description": "切换深色或浅色界面",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"applier": "appearance",
				"options_provider": "_provide_appearance_options"
			},
			{
				"id": "ui_scale_mode",
				"name_en": "UI Scale",
				"name_zh": "界面缩放",
				"description": "调整界面整体缩放",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"options": [
					{"text_en": "0.75x (1440p)", "text_zh": "0.75x（1440p）"},
					{"text_en": "1.0x (1080p)", "text_zh": "1.0x（1080p）"},
					{"text_en": "1.25x (864p)", "text_zh": "1.25x（864p）"},
					{"text_en": "1.5x (720p)", "text_zh": "1.5x（720p）"}
				],
				"option_values": [1, 0, 4, 3]
			},
			{
				"id": "split_song_list",
				"advanced": true,
				"name_en": "Split Song List",
				"name_zh": "独立歌曲列表",
				"description": "空间充足时并排显示歌曲列表",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "reset_midi_return_path",
				"advanced": true,
				"name_en": "Reset Return Path",
				"name_zh": "重置返回路径",
				"description": "开启后从谱面详情界面返回时固定回到歌曲列表",
				"type": "TYPE_OPTION",
				"apply_mode": "immediate",
				"options": [
					{"text_en": "Off", "text_zh": "关闭"},
					{"text_en": "On", "text_zh": "开启"}
				]
			},
			{
				"id": "main_background",
				"advanced": true,
				"name_en": "Main Background",
				"name_zh": "主界面背景",
				"description": "修改主界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_main_background_adjust"
			},
			{
				"id": "store_background",
				"advanced": true,
				"name_en": "Store Background",
				"name_zh": "商店界面背景",
				"description": "修改商店界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_store_background_adjust"
			},
			{
				"id": "score_background",
				"advanced": true,
				"name_en": "Score Background",
				"name_zh": "结算界面背景",
				"description": "修改结算界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_score_background_adjust"
			},
			{
				"id": "track_background",
				"advanced": true,
				"name_en": "Track Background",
				"name_zh": "音轨界面背景",
				"description": "修改音轨界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_track_background_adjust"
			},
			{
				"id": "midi_background",
				"advanced": true,
				"name_en": "Midi Background",
				"name_zh": "谱面详情界面背景",
				"description": "修改谱面详情界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_midi_background_adjust"
			},
			{
				"id": "profile_background",
				"advanced": true,
				"name_en": "Profile Background",
				"name_zh": "个人详情界面背景",
				"description": "修改个人资料与排行榜界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_profile_background_adjust"
			},
			{
				"id": "setting_background",
				"advanced": true,
				"name_en": "Setting Background",
				"name_zh": "设置界面背景",
				"description": "修改设置界面背景",
				"type": "TYPE_BUTTON",
				"on_click": "_popup_setting_background_adjust"
			},
		]
	}
]
