# 实时日志面板与引擎级错误捕获

> 状态：**面板已实施** + **引擎级错误捕获已实施**（`Utilities/EngineLogBridge.gd`）。
> 核对时间：2026-12-11（Godot 4.7.2 Mono）；引擎版本同步至 4.8：2026-12-22。

本文记录两件事：
1. 实时日志面板当前链路（已上线代码）。
2. 如何覆盖**引擎级错误**（`SCRIPT ERROR` / `ERR_FAIL_*` / 资源加载失败等，即不经 `GLogger` 的那些）——含实测结论与落地建议。

---

## 1. 面板当前链路（已实施）

```
GLogger.info/warning/error(...)
   └─ _log()：加锁 → _ring_append() → 内存环形缓冲（600 条）
                     └─ 同一把 _mutex 内写入，面板只读
LogConsole（F12 / 顶部双指下滑）
   └─ 每 0.25s 调 LogConsoleModel.sync() 按 seq 增量拉取快照
```

要点：

- **不读写日志文件**。磁盘日志仍由 writer 线程攒批落盘，面板完全不碰文件，避免抢句柄。
- **线程安全**：`_log()` 可能被任意线程调用，环形缓冲的读写都在 `_mutex` 内；`get_ring_snapshot()` 返回深拷贝。
- **相邻同源同文合并计数**：同一告警刷屏时合并成 `×N`，避免挤掉有用信息。
- **调用栈在入队现场采集**：`get_stack()` 只能反映主线程，所以只对 WARNING/ERROR 采，且**按文件名剔除 `Logger.gd` 自身的帧**（否则位置永远指向 Logger 自己）。
- 时间戳在列表里压成 `HH:MM:SS`（`GLogger` 的原始值带完整日期，塞进窄列会被省略号吃掉）。

覆盖范围：**所有经 `GLogger` 打出的日志**，以及引擎级错误（见第 3 节）。

### 1.0 入口与开关

| 平台 | 入口 |
|---|---|
| 桌面 | `F12` 开关；面板内 `Esc` 收起、`Ctrl+F` 聚焦搜索 |
| 移动端 | **屏幕上方 24% 区域内双指下滑** |

**为什么是双指不是三指**：部分设备的系统三指手势是截屏，会抢先消费事件导致面板永远打不开。

**面板位置与尺寸**：拖动标题栏可移动面板，拖动右下角 `◢` 手柄可调整尺寸（下限 480×400，且不小于面板内容最小尺寸）；拖出屏幕时至少保留一段可抓回区域。移动/缩放过后面板会记住位置与尺寸，关闭再打开不再重置；未手动调整时随视口自适应居中。

**设置项**：常规设置 → `实时日志面板`（`enable_log_console`，高级项，默认开启）。关闭后：

- F12 / 双指下滑都不再响应，已打开的面板立即收起；
- 引擎级错误桥接被卸载，不再往内存缓冲采集（`EngineLogBridge` 见第 3 节）。

设置页改动**即时生效**（`apply_mode: immediate`），无需重启。配置键在旧用户 `settings.ini` 里不存在时按默认（开启）处理，不会打印告警。

### 1.1 文件与职责（场景化结构）

界面**全部在场景里**，脚本只负责逻辑——改布局/字号/间距/配色直接在编辑器里拖，不用碰代码。

| 文件 | 职责 |
|---|---|
| `UI/Components/LogConsole/LogConsole.tscn` | 面板整棵树：`Panel → Layout → Header / Toolbar / BodyPanel / Footer` |
| `UI/Components/LogConsole/LogEntryRow.tscn` | 单行日志：`Root → Row`（各列）+ `Detail`（展开区） |
| `LogConsole.gd` | 数据同步、筛选/搜索、展开态、复制/清空、开关动画、面板拖动/缩放、双指手势 |
| `LogConsoleVirtualList.gd` | 可变行高池化虚拟列表：只绑定视窗附近的行，按行高（含展开行）维护滚动偏移 |
| `LogEntryRow.gd` | 绑定/池化换绑一条日志到控件、应用等级色、维护展开态、行高变化通知 |
| `LogConsoleModel.gd` | 增量同步 + 过滤 + 导出（纯逻辑，可单测） |
| `LogConsoleColumns.gd` | 列宽常量（表头与行共用的唯一来源） |
| `LogConsoleIcon.gd` | 用 `_draw()` 画的小图标（箭头、状态点等） |
| `LogConsoleIcons.gd` | 按钮图标纹理（运行时由 SVG 字符串生成，见下） |

**列宽改动约定**：列宽是场景里各 `Cell` 的 `custom_minimum_size`。表头（`HC_*`）与行（`*Cell`）必须逐列对齐，改一边就要同步改另一边。

**图标为什么不用 .svg 文件**：Godot 的 SVG 需要编辑器导入生成 `.import` 才能被 `ResourceLoader` 识别，导出链路也多一层依赖。这里沿用项目其它部位的思路——运行时由 SVG 字符串生成 `ImageTexture`（`LogConsoleIcons.gd`），零导入产物、颜色可随主题染色。



---

## 2. 引擎级错误为什么进不来

`GLogger` 是项目自建的日志门面，只有当代码主动调它时才记录。而下列错误由**引擎自己**打印，不经过 `GLogger`：

| 类型 | 典型来源 | 是否进当前面板 |
|---|---|---|
| `SCRIPT ERROR` | 脚本运行时错误（空引用、方法不存在、类型错误） | ❌ |
| `ERROR`（`ERR_FAIL_*`） | 引擎 API 参数非法、资源加载失败、解析失败 | ❌ |
| `WARNING` | 引擎内部警告 | ❌ |
| `push_error()` | 脚本显式调用，但走引擎通道 | ❌ |
| 未捕获异常 / 段错误 | 进程级崩溃 | ❌（无法在进程内记录） |

> 之前判断「`EngineDebugger.register_message_capture` 在导出包不可用、所以无法覆盖」——**这个结论不准确**。
> `EngineDebugger` 确实只在调试器挂载时激活（`EngineDebugger::initialize` 里 `p_uri` 为空就直接 return），
> 但**它不是唯一通路**，下面的 `OS.add_logger` 才是正确做法。

---

## 3. 可行方案：`OS.add_logger()`（已实测可行）

### 3.1 机制（源码依据）

引擎的错误输出统一汇聚到 `_err_print_error`，它无条件调用 `OS::print_error`：

```cpp
// core/error/error_macros.cpp:125
if (OS::get_singleton()) {
    OS::get_singleton()->print_error(p_function, p_file, p_line, p_error, p_message,
        p_editor_notify, (Logger::ErrorType)p_type, ScriptServer::capture_script_backtraces(false));
}
```

`OS::print_error` 转发给内部的 `CompositeLogger`（`core/os/os.cpp:103`），而 `CompositeLogger` 支持**追加**脚本层 logger：

```cpp
// core/os/os.cpp:84
void OS::add_logger(Logger *p_logger) { ... _logger->add_logger(p_logger); }
```

且 **`OS.add_logger` 已绑定到脚本层**（`core/core_bind.cpp:860`）：

```cpp
ClassDB::bind_method(D_METHOD("add_logger", "logger"), &OS::add_logger);
```

脚本层基类 `Logger` 是 `RefCounted` + GDVIRTUAL，可被 GDScript 继承：

```cpp
// core/core_bind.h:137
GDVIRTUAL2(_log_message, String, bool);
GDVIRTUAL8(_log_error, String, String, int, String, String, bool, int, TypedArray<ScriptBacktrace>);
```

### 3.2 关键：发布版本同样有效

- `_err_print_error` → `OS::print_error` **没有任何 `#ifdef DEBUG_ENABLED` 包裹**（`core/error/error_macros.cpp:125`）。
- `OS::add_logger` / `CompositeLogger` 在 `core/os/os.h`、`core_bind.cpp` 中同样无条件编译。
- `export_presets.cfg` 没有剥离 print/error 的开关；`script_export_mode=2`（二进制 token）不影响 GDVIRTUAL 分发。
- 已用真实导出包（`dist/THMIX-CE-1.0.0.795-win64.zip`）解包运行确认：导出环境日志通道正常。

> **不是**依赖 `EngineDebugger`，因此**不需要** `--remote-debug` / 编辑器，玩家正常启动即生效。

### 3.3 实测结果（本机 Godot 4.7.2；升级 4.8 后此表为当时实测记录，未重测）

写一个最小探针继承 `Logger` 并 `OS.add_logger(probe)`，然后故意触发各类错误，实测捕获到：

| 触发 | 捕获 | 位置 | 调用栈 |
|---|---|---|---|
| `push_error("...")` | ✅ `type=0` | `variant_utility.cpp:1023` | ✅ |
| 空对象赋属性（脚本运行时错误） | ✅ `type=2` | `res://....gd:42` | ✅ **完整 GDScript 栈** |
| 空对象调方法 | ✅ `type=2` | `res://....gd:46` | ✅ |
| `ResourceLoader.load` 文件不存在 | ✅ `type=0` ×2 | `resource_loader.cpp:325` | ✅ |
| `Image.create(-1, 5)` 参数非法 | ✅ `type=0` | `image.cpp:2403` | ✅ |

调用栈实测输出（`script_backtraces` 直接给格式化的 GDScript 栈）：

```
GDScript backtrace (most recent call first):
    [0] _layer_one (res://....gd:57)
    [1] _layer_two (res://....gd:53)
    [2] _deep_call (res://....gd:50)
    [3] _process (res://....gd:35)
```

这正是 debug 与玩家反馈最需要的信息：**哪个脚本、哪一行、怎么调用过来的**。

### 3.4 落地方式（建议）

新增 `Utilities/EngineLogBridge.gd`：一个 `Logger` 子类，把 `_log_error` / `_log_message`
转投到 `GLogger` 的环形缓冲（新增一个「引擎」来源，或复用 `entry["source"] = "Engine"`）。

注意点：

1. **`_log_error` 会拿到 `p_file`/`p_line` 已解析好的位置**，优先用它；`script_backtraces` 用来补调用链。
2. **`_log_message` 是全量 stdout 抓取**，包含所有 `print`（项目里 C# 的 `[MeltySynthPlayer] xxx` 也走这里）。
   若全量灌进面板会瞬间刷屏，**建议只收 `error=true` 的**，或做采样/过滤。
3. **务必处理自激循环**（已实测，见 3.6）：`GLogger` 落盘时会 `print` 整行，`print` 同步回流到 `_log_message`。
   若在 `_log_message` 里再写 `GLogger` 就会无限嵌套。
4. 挂载时机要**尽量早**（`Main._ready()` 最前面），否则启动早期的引擎错误会漏。
5. `Logger` 是 `RefCounted`，`OS.add_logger` 内部持有引用；不需要时用 `OS.remove_logger()` 解除。

### 3.6 自激循环：已实测的细节（接入时按此实现）

**结论一：回调是同步的。** 实测探针在 `print()` 前后打标记，`_log_message` 的回调发生在两者之间：

```
--before print--
msg:PROBE5 sync check      ← 回调同步发生在 print 内部
--after print--
```

所以「在 `_log_message` 里调 `print`」会立刻重入自己（实测输出里能看到 `msg:PROBE5 order:` 这类嵌套行）。

**结论二：`GLogger` 的输出确实会回流。** 调一次 `GLogger.info()` 后，`_log_message` 收到的内容是
**已格式化的整行**（含时间戳与 `[INFO] [来源]` 前缀），不是裸消息：

```
2026-12-11T01:22:40 [INFO] [Probe] PROBE4 这是一条 GLogger 日志
```

**结论三：仅靠 bool 标志不够可靠**，因为嵌套来自不同调用点。建议三重防护：

1. **只收 `error=true`**：`_log_message` 里 `if not error: return`。正常 `print` 一律不进面板，
   这从源头去掉了「GLogger → print → 回流」的回路（`GLogger` 走的是 `false`）。
2. **按前缀过滤**：`GLogger` 的输出行形如 `YYYY-MM-DDTHH:MM:SS [LEVEL] [source] ...`，
   用正则或前缀判断跳过，避免与 1 同时失效时重复计入。
3. **重入标志兜底**：`_log_message` 首行 `if _in_log: return`，`_in_log = true/false` 包住函数体。

三者叠加后，`_log_message` 实际只承担「引擎自己的 stdout 告警」这一窄职责，
而 `_log_error`（真正有价值的 `SCRIPT ERROR` / `ERR_FAIL_*`）走独立回调，不受这条限制。


### 3.5 仍然无法覆盖的情况

- **进程崩溃**（段错误 `SIGSEGV`、Native 层崩溃）：进程内无法记录，需要崩溃转储（crashpad / minidump）或下次启动读残留标记。
- **`OS.kill` / 强杀 / OOM**：同上。
- **iOS/Android 系统级 ANR**：属系统层面，客户端只能记录到 ANR 之前的日志。

这几种在面板里表现为「日志戛然而止」，可作为判断依据。

---

## 4. 结论

- 引擎级错误**已可覆盖**：`OS.add_logger()` + 继承 `Logger`（`Utilities/EngineLogBridge.gd`），
  **不需要调试器、导出包有效**。
- 已实测：脚本运行时错误能拿到**完整 GDScript 调用栈**，引擎 `ERR_FAIL_*` 能拿到文件行号。
- 面板里引擎来源的条目带 `engine: true` 标记，`source` 为脚本文件名（脚本错误）或 `Engine`（引擎内部错误），
  便于一眼区分「我的代码报错」还是「引擎在抱怨」。

## 5. 实装记录（2026-12-11）

### 5.1 落地结构

| 文件 | 作用 |
|---|---|
| `Utilities/EngineLogBridge.gd` | `Logger` 子类，实现 `_log_error` / `_log_message`，转投 `GLogger.record_engine()` |
| `Utilities/Logger.gd` | 新增 `record_engine()`：**只写环形缓冲**，不 print、不落盘 |
| `Main.gd` | `_install_engine_log_bridge()`，在 `_initialize_core_systems()` 里**紧跟日志初始化**挂载 |
| `tests/unit/utilities/test_engine_log_bridge.gd` | 13 例，锁住等级映射 / 来源判定 / 防自激 / 重入 |

### 5.2 ⚠️ 实装中发现的死锁（踩过，别再踩）

**症状**：挂上 bridge 后，某次 `GLogger.xxx()` 会让**整个进程卡死**（不是崩溃、无报错，就是不动了）。

**根因**：`GLogger._log()` 原本在**持有 `_mutex`** 时调用 `_emit_sync()`，而 `_emit_sync` 内部要 `print`。
print 会**同步**回调 `EngineLogBridge._log_message` → `GLogger.record_engine()` → 再次 `_mutex.lock()`。
`Mutex` 非递归 ⇒ 自锁。

**修复**：`_log()` 先 `unlock()` 再 `_emit_sync()`；`_emit_sync()` 内部只在写文件时加锁，`print` 前后都不持锁。
另外 `get_ring_snapshot()` 改为**锁内只浅拷贝引用、锁外再深拷贝**，避免锁内做重活时撞上同一条回调链。

**判据（可复现）**：挂 bridge 后调一次 `GLogger.info()`，进程应正常返回；若卡住即为该 bug。
`tools/run_tests.py` 跑不出来（headless 下不触发这条路径），只能靠实机探针。

**通用教训**：**任何「会 print」的函数都不得在持有日志锁时调用。** 引擎 logger 是同步分发，
「日志 → print → 引擎 logger → 日志」这条环只要有一环持锁就是死锁。

### 5.3 实测效果

面板中引擎错误的表现（真实截图验证）：

- 来源为 `Engine` 的 `JSON 解析失败` 错误，展开后可见完整调用链：

  ```
  GDScript backtrace (most recent call first):
      [0] _load_chart_from_json (res://Core/FileSystemManager.gd:1986)
      [1] _load_chart_metadata (res://Core/FileSystemManager.gd:1944)
      [2] _scan_charts_chunk_worker (res://Core/FileSystemManager.gd:1649)
      [3] <anonymous lambda> (res://Core/FileSystemManager.gd:1625)
  ```

- 脚本运行时错误（如空引用）来源显示为脚本文件名，位置精确到行。

### 5.4 有意为之的取舍

- **`_log_message` 只收 `error=true`**：正常 `print` 全部丢弃（启动就有上百条），
  既防刷屏也从源头断开「GLogger → print → 回流」回路。实测启动期丢弃约 90 条。
- 引擎内部错误（`core/io/json.cpp` 这类）的 `source` 统一标 `Engine`，不与项目脚本混在一起。
