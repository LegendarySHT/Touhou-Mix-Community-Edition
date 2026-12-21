# SoundFont 选择功能

> 与代码核对：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22

## 功能范围

该功能覆盖：扫描可用音源、设置界面选择、配置持久化、播放端应用。

## 关键模块

- `UI/Views/SettingView/SettingView.gd`：扫描与保存选择值
- `UI/Views/SettingView/SettingList.gd`：动态下拉选项
- `Game/PlaybackDisplay.gd`：接收并应用音源
  —— `set_soundfont(name)` / `load_soundfont_from_config()` / `reload_soundfont_preserving_position()`
- `CSharp/MeltySynthPlayer.cs`：真正的音源加载与合成器绑定
- `Utilities/ConfigManager.gd`：读取/写入配置（键 `soundfont_file`，无 section 参数）
- `Core/FileSystemManager.gd`：`scan_soundfonts()` / `get_soundfont_path(name)`

## 工作流

1. SettingView 扫描音源文件（用户目录优先，内置目录补充）
2. 用户在设置页选择 SoundFont
3. 退出设置页时写入配置（`soundfont_file`）
4. 触发 `EvtBus.config_changed`
5. `PlaybackDisplay` 重新加载并应用音源（保留播放位置用 `reload_soundfont_preserving_position()`）

## 规则

- 用户目录优先于内置目录（同名覆盖）
- 找不到目标音源时自动回退默认值（`config.ini` 的 `soundfont_file`）
- UI 显示名与真实文件名分离，保存时使用可解析的文件名
- 音源解析约 30MB，`Main` 在 UI 初始化后异步预载（`load_soundfont_from_config()` +
  `preload_soundfont()`），不阻塞主线程

## 验证清单

- [ ] 设置页能列出全部 `.sf2` 文件
- [ ] 切换后写入配置文件
- [ ] 切换后新播放会使用新音源
- [ ] 切换时正在播放的曲目位置不跳变
- [ ] 删除已选音源后可自动回退默认音源

## 关联文档

- `midi_playback_implementation.md`（**当前播放链路**，含 SoundFont 章节）
- `../architecture/player_intent_api.md`（播放器分层设计稿，未实施）
