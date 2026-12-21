# FileSystemManager 快速指南

> 与代码核对：2026-12-06（Godot 4.7.2）；引擎版本同步至 4.8：2026-12-22

## 职责

`Core/FileSystemManager.gd` 负责：

1. 初始化**存储根**下的目录结构（存储根由 `PathHelper.get_storage_root()` 决定，可迁移）
2. 扫描资源（Charts / Soundfont / Skins / BackgroundImage）
3. 维护资源索引（`charts_index` / `soundfonts_index` / `backgrounds_index` / `audio_files_index`）

## 初始化入口

由 `ServiceHub` 依赖图启动，**不是** `Main` 手写 `new()`：

```gdscript
var fs_def := ServiceDef.gd("FileSystemManager", "res://Core/FileSystemManager.gd")
fs_def.phase = "core"
fs_def.ready_by = func(inst: Node) -> bool: return (inst as FileSystemManager).resources_scanned
fs_def.on_started = func(_inst: Node) -> void:
    ServiceHub.fs.force_full_rescan = bool(_storage_resolve.get("needs_full_rescan", false))
hub.register(fs_def)
```

目录初始化管线由 `ImportManager.on_started` 触发（`initialize_directory_structure()`），
顺序是「建目录 → 复制默认资源 → 导入外部文件 → 扫描」，
保证外部文件导入先于资源扫描。

## 关键状态

- `is_initialized`
- `resources_scanned`（就绪门；`await ServiceHub.service_ready("FileSystemManager")` 等它）
- `charts_index: Dictionary`
- `is_busy()` / `await_busy_done()`

## 常用接口

```gdscript
ServiceHub.fs.get_charts_index()
ServiceHub.fs.get_soundfonts_index()
ServiceHub.fs.get_soundfont_path(name)
ServiceHub.fs.get_backgrounds_index()
ServiceHub.fs.get_audio_files_index()
ServiceHub.fs.lookup_chart(chart_id)
ServiceHub.fs.chart_exists_on_disk(chart_id)
ServiceHub.fs.get_chart_folder_path(chart_id)
ServiceHub.fs.refresh_after_import(imported_chart_folders, imported_assets)
```

## 路径来源（重要）

**不要自己拼 `user://files/...`。** 一切路径从 `Utilities/PathHelper.gd` 取：

```gdscript
PathHelper.get_storage_root()      # 可迁移的用户数据根
PathHelper.get_charts_dir()
PathHelper.get_soundfont_dir()
PathHelper.get_background_dir()
PathHelper.get_skins_dir()
PathHelper.get_particles_dir()
PathHelper.get_charas_dir()
PathHelper.get_logs_dir()
PathHelper.get_settings_dir()
PathHelper.get_user_config_path()  # <存储根>/settings.ini
```

公共目录必须写 `.nomedia`（`PathHelper.ensure_nomedia_guard()`），否则相册会被封面灌满。

## 关联文档

- `../architecture/initialization_sequence.md`
- `../quickref/pitfalls.md` §7「存储根可迁移」
