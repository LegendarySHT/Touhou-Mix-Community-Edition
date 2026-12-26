# tests/ —— 测试目录与放置规范

> 本文件是**测试放哪儿**的权威约定。新增测试前先读这里，不要另起炉灶。
> 引擎 Godot 4.8 Mono（.NET 10）｜ 框架 GUT 9.7.1（`addons/gut/`）

## 一句话规则

**镜像源码树放置**：被测文件在 `Core/X.gd`，测试就放 `tests/unit/core/test_x.gd`。
目录名用小写，与源码目录同名；`tests/unit/` 与 `tests/integration/` 是唯一两个根。

## 目录结构

```
tests/
├── README.md                  本文件（放置规范，权威）
├── unit/                      单元测试：单个类/函数，不依赖场景树、不碰网络与磁盘
│   ├── core/                  → Core/          （数据模型、索引、URL 构造、缓存键…）
│   ├── game/                  → Game/          （下落计算、计分、按键序列、时间单位换算…）
│   ├── utilities/             → Utilities/     （INI 解析、路径、缓动映射、JSON 取值…）
│   ├── ui/                    → UI/            （组件纯逻辑；能脱离场景树的那部分）
│   ├── services/              → Services/
│   └── csharp/                → CSharp/ 的 GDScript 侧封装（C# 本体见下文「C# 测试」）
├── integration/               集成测试：多模块协同、真实场景树、临时文件、本地 HTTP
│   ├── core/                  Manager 之间的协同（DataManager + EventBus 等）
│   ├── ui/                    场景 instantiate() 后的行为（列表项、弹窗、HUD 组件）
│   └── services/              ServiceHub 启动编排、依赖图
├── helpers/                   共享测试基类与工具（**不放测试**，文件名不带 test_ 前缀）
│   ├── base_test.gd           extends GutTest 的公共基类
│   ├── fake_*.gd              手写假实现（比 GUT double 更可控的场合）
│   └── fixtures/              测试用静态数据（.json / .ini / .mid 小样本）
└── csharp/                    独立的 C# 测试工程（见「C# 测试」）
```

### 归属判据（拿不准时按顺序问）

1. **被测对象需要场景树吗？** 需要（`add_child`、`_ready`、`%Name`、Tween、信号跨节点）→ `integration/`；不需要 → `unit/`。
2. **需要真实磁盘 / 网络 / 音频设备吗？** 需要 → `integration/`；可用临时目录替代 → 仍可留 `unit/`，但必须 `autoqfree` 清理。
3. **被测文件在哪个顶层目录？** `Core/` → `core/`，`Game/` → `game/`，依此类推。
4. **跨多个顶层目录协同？** → `integration/<主要被测方>/`。

> ⚠️ 不要新建第三个根目录。`unit/` 与 `integration/` 的二分是刻意的最小集：它能回答「这条测试能不能在 CI 的 headless 里稳定跑」这个唯一重要的问题。

## 命名约定

| 对象 | 规则 | 示例 |
|---|---|---|
| 测试文件 | `test_<被测文件名小写>.gd` | `Core/CoverUrl.gd` → `tests/unit/core/test_cover_url.gd` |
| 测试方法 | `test_<行为描述>()`，中文描述也可以 | `test_空_hash_返回空串()` |
| 测试类 | 不写 `class_name`（避免污染全局类缓存） | `extends GutTest` |
| 辅助文件 | `helpers/` 下，**不带** `test_` 前缀 | `tests/helpers/fake_net_manager.gd` |

GUT 默认只收集**文件名**以 `test_` 开头、`.gd` 结尾的脚本，所以 `helpers/` 里的东西不会被误跑。

## 写法基线

```gdscript
extends GutTest

## 每个测试一个明确的「失败时能一眼看懂」的断言消息。
func test_from_cover_url_拼绝对地址() -> void:
	assert_eq(
		CoverUrl.from_cover_url("https://thmixce.org", "/media/covers/ab.jpg"),
		"https://thmixce.org/media/covers/ab.jpg"
	)
```

必须遵守的几条：

- **禁止 `print()` 调试**：用 `gut.p()`，它只在 GUT 面板/输出里出现，不会污染游戏日志。
- **创建的节点必须登记回收**：`add_child_autofree(node)` / `autoqfree(obj)`，否则跑完会报 Orphans。
- **不要依赖 autoload 的完整初始化**：GUT 里 `ServiceHub.started` 恒为 `false`，`ServiceHub.service("X")` 返回 `null`。要测 Manager 请自己 `new()` 后手动 `add_child`，或在 `integration/` 里显式走启动流程。
- **不要写死绝对路径**：用 `user://` 下的临时目录，并在 `after_each()` 删除。
- **一个测试只验证一个行为**：断言失败时应该能直接指出坏在哪。

## 运行方式

### 本机一键跑（推荐）

```powershell
python tools/run_tests.py                # C# + GUT 全部
python tools/run_tests.py --csharp-only  # 只跑 C#
python tools/run_tests.py --skip-csharp  # 只跑 GUT
python tools/run_tests.py --unit         # 只跑 unit
python tools/run_tests.py --integration  # 只跑 integration
python tools/run_tests.py --select cover_url   # 只跑文件名含该串的脚本
```

脚本会自己找 Godot（`--godot` 或 `GODOT_BIN`，默认与 `tools/release.py` 相同的路径）。

### 编辑器里跑

Godot 打开项目 → 底部 **GUT** 面板 → Settings 里把 `res://tests/unit`、`res://tests/integration` 勾上 → Run。
编辑器面板读的是 `user://gut_temp_directory/gut_editor_config.json`，与命令行用的 `.gutconfig.json` 是两份文件；两边目录都配好了才会一致。

### CI

`.github/workflows/export.yml` 的 `单元测试（GUT）` job 跑 `tools/run_tests.py --junit test-results.xml`，
测试失败即挡下后续的 `export` job（`needs: unit-tests`）。该 job 的第一步是
`tools/check_workflows.py`（几秒钟的 workflow 静态检查），把 `env` 空引用这类
「8 秒红且看不出原因」的配置错误提前拦住。

## 已知陷阱（踩过，别再踩）

1. **GUT 找不到目录时退出码仍是 0**。`-gdir=res://tests/nope` 会打印 `GUT ERROR: Nothing was run.`，但进程返回 0。`tools/run_tests.py` 已按「输出里必须出现 `Run Summary` 且 `Tests > 0`」二次校验，别绕过它直接调 GUT。
2. **`Tests` 数为 0 不等于通过**。同理，空目录、全被前缀过滤掉、脚本没 `extends GutTest`（GUT 只会打一行 `Ignoring script ... does not extend GutTest` 警告），都会产出「0 失败」的假绿灯。
3. **GUT 退出码 1 不一定是测试失败**。Godot 在 headless 退出时会打 `ObjectDB instances were leaked` / `resources still in use`，实测这些**不影响**退出码；真正决定退出码的是 GUT 的 `get_fail_count()`。判断失败请看输出里的 `Failing Tests` 计数，不要只看退出码。
4. **`pending()` 的用例既不算通过也不算失败，但它会进 `Tests` 计数、不进 `Passing Tests`**：GUT 的 `Tests` = `get_ran_test_count()`（跑过就算），`Passing Tests` = `is_passing()`（要求 `pending_texts` 为空）。所以判据是 **`Passing + Risky/Pending == Tests` 且 `Passing > 0`**，`tools/run_tests.py` 已按这个口径实现（2026-12-08 修正：旧口径 `Passing == Tests` 会把任何 pending 误判成失败，一旦 CI 冷环境下资源/autoload 不到位就整条流水线红）。写测试时 `pending()` 只用于「环境确实不具备」，**不要**拿它绕过会失败的断言。
5. **`--headless --editor` 在本工程会卡死**，只能用 `--headless --path . -s addons/gut/gut_cmdln.gd`。
6. **新增 `class_name` 的脚本后**，先跑一次 `--headless --path . --import` 重建全局类缓存，否则测试里引用会报 `Identifier not declared`。
7. **`temp/` 不是测试目录**。历史上的一次性回归脚本堆在 `temp/`（已 gitignore），它们没有断言框架、跑完就删。新测试一律进 `tests/`；从 `temp/` 迁移旧脚本时记得补断言与回收。

## C# 测试

GUT 只跑 GDScript。C# 侧的测试**必须**放在 `tests/csharp/`，因为：

- 主工程 `Touhou Mix Community Edition.csproj` 会用默认 glob 把任意位置的 `.cs` 编进**游戏程序集**。`tests/` 下的 `.cs` 已在 csproj 里显式 `<Compile Remove="tests/**/*.cs" />` 排除，放在其他目录（如 `CSharp/Tests/`）则会被编进发布包。
- `tests/csharp/` 是独立工程，引用纯 .NET 的 `CSharp/ThmixCore/Thmix.Core.csproj`，不参与游戏导出。

约定：测试工程文件名 `THMIX.CE.Tests.csproj`，测试类 `<被测类名>Tests.cs`，用 NUnit 4.4。
测试夹具放 `tests/csharp/fixtures/`，由 csproj 复制到测试输出目录。

本机可直接运行：

```powershell
dotnet test tests\csharp\THMIX.CE.Tests.csproj --nologo
```

`python tools/run_tests.py` 默认会先跑 C#、再跑全部 GUT；使用 `--unit` / `--integration` /
`--select` / `--test-name` 筛选 GUT 时不会再重复跑全部 C#。

## 与后端测试的关系

后端 `thmix-backend/tests/ThmixBackend.Tests/` 用 NUnit 4.4，按被测服务命名（`ChartDraftServiceTests.cs`），一个文件对应一个服务。客户端 GDScript 侧沿用「一个文件对应一个被测文件」的镜像思路，但不强求一一对应——客户端很多 `.gd` 是纯 UI 编排，测的是行为不是文件。
