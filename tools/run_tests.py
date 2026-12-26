#!/usr/bin/env python3
"""跑 C# 与 GUT 测试，并把测试框架的几种「假绿灯」变成真失败。

默认依次跑 `tests/csharp` 与全部 GUT；按 GUT 目录/名称筛选时只跑 GUT。
为什么 GUT 需要包装（每条都实测过，见 tests/README.md「已知陷阱」）：

  1. `-gdir` 指向不存在的目录时，GUT 只打印 `GUT ERROR: Nothing was run.`，
     进程**退出码仍是 0**。
  2. 测试脚本解析失败（Parse Error）时，GUT 跳过该脚本，仍然报告
     `All tests passed!` 且退出码 0 —— 只有 `Scripts` 计数比预期少，日志里一行
     `Failed to load script` 很容易被刷过去。
  3. 目录里一个测试都没有（或全被前缀过滤掉）同样产出「0 失败」。

所以判据不能只看退出码，必须同时满足：
  - 输出里有 `Run Summary` 段；
  - `Tests` 计数 > 0 且等于 `Passing Tests` + `Risky/Pending`
    （pending 是「有意跳过」，GUT 的 is_passing() 不把它算通过，见 evaluate() 注释）；
  - 没有 `Failed to load script` / `SCRIPT ERROR: Parse Error`；
  - 退出码为 0。

用法：
  python tools/run_tests.py                          # C# + GUT 全跑
  python tools/run_tests.py --csharp-only            # 只跑 C#
  python tools/run_tests.py --skip-csharp            # 只跑 GUT
  python tools/run_tests.py --unit                   # 只跑 unit
  python tools/run_tests.py --integration            # 只跑 integration
  python tools/run_tests.py --select cover_url       # 只跑文件名含该串的脚本
  python tools/run_tests.py --test-name 空_hash      # 只跑方法名含该串的用例
  python tools/run_tests.py --list                   # 只列出会被收集的脚本
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

## 与 tools/release.py 保持一致：本机默认的 Godot 控制台版。
## 必须用 *_console.exe —— GUI 版的 stdout 不接管道，失败时什么都拿不到。
DEFAULT_GODOT = Path(
    r"D:\Software\Godot_v4.8-stable_mono_win64\Godot_v4.8-stable_mono_win64_console.exe"
)

GUT_ENTRY = "addons/gut/gut_cmdln.gd"
UNIT_DIR = "res://tests/unit"
INTEGRATION_DIR = "res://tests/integration"
CSHARP_TEST_PROJECT = REPO_ROOT / "tests/csharp/THMIX.CE.Tests.csproj"

TEXT_KW = {"text": True, "encoding": "utf-8", "errors": "replace"}

## Windows 上 Python 默认按 locale（cp936）编码写管道，而调用方（PowerShell / CI）
## 按 UTF-8 解码，中文诊断信息会变成乱码。强制 UTF-8 输出，与 GUT 日志的编码一致。
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, ValueError):
        pass

## Run Summary 里的计数行，形如 `Tests                40`
## 注意 `Risky/Pending` 只有 >0 时才打印（GUT 的 _log_non_zero_total 会省掉 0 行），
## 所以缺失要按 0 处理，不能当成「没跑到」。
SUMMARY_RE = re.compile(
    r"^\s*(Scripts|Tests|Passing Tests|Failing Tests|Risky/Pending|Asserts|Orphans)\s+(\d+)\s*$",
    re.MULTILINE,
)
## 脚本解析失败（GUT 会跳过它但照样报全绿）
LOAD_FAIL_RE = re.compile(r'Failed to load script "([^"]+)"')
PARSE_ERROR_RE = re.compile(r"SCRIPT ERROR: Parse Error")


def resolve_godot(arg: str | None) -> Path:
    candidate = Path(arg or os.environ.get("GODOT_BIN") or DEFAULT_GODOT)
    if not candidate.is_file():
        raise SystemExit(f"找不到 Godot 可执行文件: {candidate}（可用 --godot 或 GODOT_BIN 指定）")
    return candidate


def build_dirs(unit_only: bool, integration_only: bool) -> list[str]:
    if unit_only:
        return [UNIT_DIR]
    if integration_only:
        return [INTEGRATION_DIR]
    return [UNIT_DIR, INTEGRATION_DIR]


def collect_scripts(dirs: list[str]) -> list[Path]:
    """按 GUT 的收集规则（文件名 test_ 前缀 + .gd，含子目录）列出脚本。

    只用于 --list 和「零测试」的提前报错，不参与真正的运行判定。
    """
    found: list[Path] = []
    for res_dir in dirs:
        base = REPO_ROOT / res_dir.replace("res://", "")
        if not base.is_dir():
            continue
        found.extend(sorted(p for p in base.rglob("test_*.gd") if p.is_file()))
    return found


def run(godot: Path, dirs: list[str], args: argparse.Namespace) -> tuple[int, str]:
    cmd = [
        str(godot),
        "--headless",
        "--path",
        str(REPO_ROOT),
        "-s",
        GUT_ENTRY,
        f"-gdir={','.join(dirs)}",
        "-ginclude_subdirs",
        "-gexit",
    ]
    if args.select:
        cmd.append(f"-gselect={args.select}")
    if args.test_name:
        cmd.append(f"-gunit_test_name={args.test_name}")
    if args.junit:
        cmd.append(f"-gjunit_xml_file={args.junit}")

    print("[TESTS] " + " ".join(cmd), flush=True)
    proc = subprocess.run(cmd, cwd=REPO_ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **TEXT_KW)
    return proc.returncode, proc.stdout


def evaluate(exit_code: int, output: str, expected_scripts: int) -> list[str]:
    """返回失败原因列表；空列表表示真的全绿。"""
    problems: list[str] = []

    counts = {name: int(value) for name, value in SUMMARY_RE.findall(output)}
    if not counts:
        problems.append("输出里没有 Run Summary 段（GUT 可能根本没跑起来）")
        return problems

    tests = counts.get("Tests", 0)
    passing = counts.get("Passing Tests", 0)
    failing = counts.get("Failing Tests", 0)
    scripts = counts.get("Scripts", 0)
    risky_pending = counts.get("Risky/Pending", 0)

    if tests == 0:
        problems.append("Tests 计数为 0：没有收集到任何用例（目录错 / 前缀错 / 脚本没 extends GutTest）")
    if failing:
        problems.append(f"有 {failing} 个用例失败")

    # 为什么是 passing + pending == tests 而不是 passing == tests：
    # GUT 的 `Tests` 取 get_ran_test_count()（跑过就算），`Passing Tests` 取 is_passing()，
    # 而 is_passing() 明确要求 pending_texts 为空 —— 于是任何一个走 pending(...) 的用例
    # 都会被算进 Tests 却不算进 Passing，用它当判据会把「有意跳过的用例」误判成失败。
    # 例：test_chartdb_cover_memo / test_track_mute_runtime / test_track_view_mute_reapply
    # 在资源或 autoload 不可用时会 pending（本机 resources 齐全时不触发，CI 冷环境可能触发）。
    # GUT 自己在 totals.failing_tests == 0 时就打 All tests passed，这里与它保持同一口径。
    # 只在「没有失败」时才拿它当判据：有失败时差出来的就是失败那几个，再报一遍纯噪音；
    # 而且 pending 也要显式回显，避免「统统跳过」被当成全绿。
    if tests and not failing and passing + risky_pending != tests:
        problems.append(
            f"通过数 {passing} + 跳过数 {risky_pending} != 用例数 {tests}"
            "（有用例既没通过也没被声明为 pending，通常是脚本中途报错）"
        )

    # 「统统跳过」也能凑出 0 失败，这是 pending 放宽后的新假绿灯口子，单独堵住。
    # 一个用例都没真跑通常意味着运行环境坏了（资源没导进来、autoload 全起不来）。
    if tests and passing == 0 and not failing:
        problems.append(
            f"{tests} 个用例一个都没通过（其中 {risky_pending} 个 pending）："
            "环境大概率没就绪，不能算通过"
        )

    # 脚本被跳过是静默的：GUT 照样打印 All tests passed。
    failed_loads = LOAD_FAIL_RE.findall(output)
    if failed_loads:
        for path in failed_loads:
            problems.append(f"脚本加载失败（被跳过，未计入失败）：{path}")
    if PARSE_ERROR_RE.search(output) and not failed_loads:
        problems.append("输出里有 SCRIPT ERROR: Parse Error")

    # 期望脚本数只在没有 --select/--test-name 过滤时可比
    if expected_scripts and scripts < expected_scripts:
        problems.append(f"只跑了 {scripts} 个脚本，目录里有 {expected_scripts} 个（可能有脚本被静默跳过）")

    if exit_code != 0 and not failing:
        problems.append(f"退出码 {exit_code}，但摘要里没有失败用例（可能是引擎侧错误）")

    return problems


def run_csharp_tests() -> list[str]:
    """跑 tests/csharp，并用 TRX 计数堵住「0 个用例也算成功」。"""
    if not CSHARP_TEST_PROJECT.is_file():
        return [f"找不到 C# 测试工程: {CSHARP_TEST_PROJECT}"]

    with tempfile.TemporaryDirectory(prefix="thmix-csharp-tests-") as result_dir:
        cmd = [
            "dotnet",
            "test",
            str(CSHARP_TEST_PROJECT),
            "--nologo",
            "--logger",
            "trx;LogFileName=results.trx",
            "--results-directory",
            result_dir,
        ]
        print("[TESTS] " + " ".join(cmd), flush=True)
        try:
            proc = subprocess.run(
                cmd,
                cwd=REPO_ROOT,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                **TEXT_KW,
            )
        except FileNotFoundError:
            return ["找不到 dotnet：请安装 .NET SDK 10.0.x 并确保它位于 PATH"]

        print(proc.stdout.rstrip(), flush=True)
        trx_files = list(Path(result_dir).glob("*.trx"))
        if not trx_files:
            return [f"dotnet test 未生成 TRX（退出码 {proc.returncode}）"]

        try:
            root = ET.parse(trx_files[0]).getroot()
        except ET.ParseError as exc:
            return [f"无法解析 C# 测试 TRX: {exc}"]

        counters = root.find(
            ".//{http://microsoft.com/schemas/VisualStudio/TeamTest/2010}Counters")
        if counters is None:
            return ["C# 测试 TRX 缺少 Counters"]

        total = int(counters.attrib.get("total", "0"))
        passed = int(counters.attrib.get("passed", "0"))
        failed = int(counters.attrib.get("failed", "0"))
        skipped = int(counters.attrib.get("notExecuted", "0"))
        problems: list[str] = []
        if total == 0:
            problems.append("C# 测试计数为 0：没有运行任何用例")
        if failed:
            problems.append(f"C# 有 {failed} 个用例失败")
        if total and passed == 0:
            problems.append(f"C# 测试一个都没通过（跳过 {skipped}）")
        if total and passed + failed + skipped != total:
            problems.append(
                f"C# 通过 {passed} + 失败 {failed} + 跳过 {skipped} != 总数 {total}")
        if proc.returncode != 0 and not failed:
            problems.append(f"dotnet test 退出码 {proc.returncode}，但 TRX 没有失败计数")
        return problems


def main() -> int:
    parser = argparse.ArgumentParser(description="跑 GUT 与 C# 测试（带假绿灯检测）")
    parser.add_argument("--godot", help="Godot 可执行文件路径（默认 GODOT_BIN 或本机 4.8 控制台版）")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--unit", action="store_true", help="只跑 tests/unit")
    group.add_argument("--integration", action="store_true", help="只跑 tests/integration")
    csharp_group = parser.add_mutually_exclusive_group()
    csharp_group.add_argument("--skip-csharp", action="store_true", help="只跑 GUT")
    csharp_group.add_argument("--csharp-only", action="store_true", help="只跑 tests/csharp")
    parser.add_argument("--select", help="只跑文件名包含该串的脚本（GUT -gselect）")
    parser.add_argument("--test-name", dest="test_name", help="只跑方法名包含该串的用例（GUT -gunit_test_name）")
    parser.add_argument("--junit", help="导出 JUnit XML 到该路径")
    parser.add_argument("--list", action="store_true", help="只列出会被收集的脚本，不运行")
    parser.add_argument("--verbose", action="store_true", help="打印 GUT 完整输出")
    args = parser.parse_args()

    if args.csharp_only and (
        args.list or args.unit or args.integration or args.select or args.test_name
    ):
        parser.error("--csharp-only 不能与 GUT 的筛选/列表参数同时使用")

    dirs = build_dirs(args.unit, args.integration)
    scripts = collect_scripts(dirs)

    if args.list:
        print(f"[TESTS] 目录: {', '.join(dirs)}")
        for path in scripts:
            print(f"  {path.relative_to(REPO_ROOT).as_posix()}")
        print(f"[TESTS] 共 {len(scripts)} 个脚本")
        return 0

    if args.csharp_only:
        problems = run_csharp_tests()
        if problems:
            print("\n[TESTS] C# 失败：", file=sys.stderr)
            for item in problems:
                print(f"  - {item}", file=sys.stderr)
            return 1
        print("[TESTS] C# 通过")
        return 0

    gut_filtered = bool(
        args.unit or args.integration or args.select or args.test_name)
    if not args.skip_csharp and not gut_filtered:
        problems = run_csharp_tests()
        if problems:
            print("\n[TESTS] C# 失败：", file=sys.stderr)
            for item in problems:
                print(f"  - {item}", file=sys.stderr)
            return 1

    if not scripts:
        print(f"[TESTS] {', '.join(dirs)} 下没有任何 test_*.gd", file=sys.stderr)
        return 1

    godot = resolve_godot(args.godot)
    exit_code, output = run(godot, dirs, args)

    if args.verbose:
        print(output)
    else:
        # 只回显 GUT 的结果区，避免几百行引擎日志淹没失败原因
        for line in output.splitlines():
            if any(
                key in line
                for key in (
                    "passed",
                    "Failed",
                    "Failing",
                    "Run Summary",
                    "Totals",
                    "Scripts",
                    "Tests",
                    "Asserts",
                    "Orphans",
                    "GUT ERROR",
                    "Parse Error",
                    "Failed to load",
                    "does not extend",
                    "Nothing was run",
                    "All tests passed",
                )
            ):
                print(line)

    # 有 --select/--test-name 时脚本数天然会少，不做数量比对
    expected = 0 if (args.select or args.test_name) else len(scripts)
    problems = evaluate(exit_code, output, expected)

    if problems:
        print("\n[TESTS] 失败：", file=sys.stderr)
        for item in problems:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print("[TESTS] 通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
