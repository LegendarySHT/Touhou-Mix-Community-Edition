# THMIX Community Edition 文档中心

> 更新时间：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22

本目录用于维护项目**当前有效**的技术文档，重点覆盖架构、关键功能和开发速查。

## 文档结构

### 1) 架构文档（`architecture/`）
- `architecture_overview.md`：分层结构、服务获取方式、数据主链路、UI 状态枚举
- `singleton_pattern_guide.md`：autoload 锚点 / ServiceHub 服务 / lazy 服务的访问规范
- `initialization_sequence.md`：`ServiceHub` 依赖图与 `Main._initialize_core_systems()` 的分阶段启动
- `player_intent_api.md`：播放器分层设计 —— **设计稿，未实施**，勿当作现状

### 2) 功能文档（`features/`）
- `midi_playback_implementation.md`：**当前播放链路**（C# MeltySynth + PlaybackDisplay 门面、预卷、位置钟、人声、配置联动、排障）
- `soundfont_selection_feature.md`：SoundFont 扫描、选择与应用
- `note_visualizer_integration.md`：打歌可视化、毫秒时间轴与预卷机制
- `realtime_log_console.md`：实时日志面板链路 + **引擎级错误能否覆盖**（`OS.add_logger` 实测结论）
- `client_network_pool.md`：客户端共享 HTTP 连接池（`HttpConnectionPool.cs` + `NetworkPool.gd`，第二批网络优化）
- `replay_system_plan.md`：回放与成绩复算系统实施计划（回放格式 / 共享内核 / 两步上传 / 保真度验证 / 分阶段清单）—— **Phase 0 实施中**

### 3) 快速参考（`quickref/`）
- `quick_start.md`：新开发者上手路径
- `developer_cheatsheet.md`：常用接口与排障速查（**API 签名以此为准**）
- `pitfalls.md`：踩坑与长期规范长文（`AGENTS.md` 的细节分册）
- `MIDI_PERSISTENCE_QUICK_REFERENCE.md`：`MidiData._runtime` 持久化
- `FILESYSTEM_MANAGER_GUIDE.md`：资源目录与文件系统初始化
- `logging_conventions.md`：日志入口、context 标签、中英文风格、级别语义与不可删除标记串

### 4) 发布与 CI
- `release_workflow.md`：**怎么发版**（GitHub Actions 一键发布 / 本机应急）、发布说明格式、出事回退
- `ci_export_workflow.md`：工作流内部细节、secrets 配置、iOS/macOS 占位、本地复现自检

### 5) 测试
- `../tests/README.md`：**测试放哪儿**（目录结构、归属判据、命名约定、运行方式、已知陷阱）

## 文档维护规则

1. 文档描述必须以当前代码为准（优先核对 `Services/`、`Main.gd`、`Core/`、`Game/`、`Utilities/`）。
2. 禁止再引用已废弃内容：`MidiPlaybackManager`、`MidiPlaybackInterfaces`、`AudioManager`、
   `MeltySynthPlayerWrapper`、`GameplayManager`、`NotesRenderer.gd`、`ConfigLoader`、
   `AlbumData` / `SongData`、`/root/Main/...` 硬编码路径、`DataManager.instance`。
3. 功能类文档只保留「当前可运行实现」，历史修复过程请转移到提交记录。
4. 新增模块时，至少同步更新：
   - 本文件索引
   - 对应架构或功能文档
   - `quickref/developer_cheatsheet.md`
5. 文档若只是「设计稿 / 未实施」，必须在标题下第一行显式标注状态，避免被后续会话当成现状。

## 推荐阅读顺序

1. `quickref/quick_start.md`
2. `architecture/architecture_overview.md`
3. `architecture/initialization_sequence.md`
4. `quickref/developer_cheatsheet.md`
5. 对应功能文档（按开发任务选择）
