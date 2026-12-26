#!/usr/bin/env python3
"""CI 配置的静态检查：在烧 runner 之前，把「一眼能看出来」的错挡掉。

为什么需要这个（每条都对应一次真实事故）：
  1. **`${{ env.X }}` 引用了顶层没声明的变量，表达式求值成空串**，不报错。
     2026-12-08：`export.yml` 的单元测试 job 引用 `env.GODOT_VERSION`，而本文件的顶层
     `env:` 块早在 `cfc5452` 就被删了 ⇒ 下载 `Godot_v-stable_mono_linux_x86_64.zip`
     ⇒ `curl (22) 404`，job 8 秒红，后面所有步骤 skipped。本地怎么点都发现不了。
  2. **本地 composite action 路径写错**（`./.github/actions/xxx`）同样不会在推送前报错。
  3. **`run:` 里调 `tools/xxx.py`，脚本被改名/移动**，要跑到那一步才炸。
  4. **csproj 的 `Godot.NET.Sdk` 版本与 workflow 的 `GODOT_VERSION` 不一致**，
     导出必失败，而且报错信息（模板找不到）跟版本号毫无关联。
  5. **YAML 本身就是坏的**（缩进 / 冒号 / 中文全角）——GitHub 只会给一句
     "Invalid workflow file"，不给行号语义。

用法：
  python tools/check_workflows.py            # 检查 .github/workflows 与 .github/actions
  python tools/check_workflows.py --verbose  # 打印每个文件的体检结论

退出码：0 = 全部通过；1 = 有问题（问题逐条打印到 stderr）。
只依赖标准库 + PyYAML（runner 自带，本机 `pip install pyyaml`）。
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
WORKFLOW_DIR = REPO_ROOT / ".github" / "workflows"
ACTION_DIR = REPO_ROOT / ".github" / "actions"

## `${{ env.FOO }}`；也覆盖 `env.FOO` 出现在 run 字符串里的情形
ENV_REF_RE = re.compile(r"\benv\.([A-Za-z_][A-Za-z0-9_]*)")
## `python3 tools/release.py ...`
TOOL_SCRIPT_RE = re.compile(r"\btools/([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\.py)\b")
## 本地 action 引用 `./.github/actions/setup-godot`
LOCAL_ACTION_RE = re.compile(r"(?<![\w.-])\./\.github/actions/([A-Za-z0-9_.-]+)")
## 本地 reusable workflow 引用 `./.github/workflows/_export-platforms.yml`
LOCAL_WORKFLOW_RE = re.compile(r"(?<![\w.-])\./\.github/workflows/([A-Za-z0-9_.-]+\.ya?ml)")
## csproj 里的 `Godot.NET.Sdk/4.8.0`
SDK_RE = re.compile(r"Godot\.NET\.Sdk/([0-9][0-9.]*)")
## 是不是一个表达式（`${{ ... }}`）
EXPR_RE = re.compile(r"\$\{\{.*\}\}", re.DOTALL)

## 表达式里允许出现、但不是 env 上下文的键；目前没用到，留作显式说明
NON_ENV_CONTEXTS = ("secrets", "inputs", "steps", "needs", "github", "matrix", "vars", "runner", "job", "strategy")

TEXT_KW = {"encoding": "utf-8"}


class Report:
    def __init__(self) -> None:
        self.problems: list[str] = []
        self.checked = 0

    def fail(self, where: str, message: str) -> None:
        self.problems.append(f"{where}: {message}")

    def ok(self, verbose: bool, where: str, note: str) -> None:
        if verbose:
            print(f"[OK]   {where}  {note}")


def load_yaml(path: Path, report: Report) -> dict | None:
    try:
        import yaml
    except ImportError:  # pragma: no cover - runner 与本机都有
        report.fail(str(path.relative_to(REPO_ROOT)), "缺少 PyYAML，无法做结构检查（pip install pyyaml）")
        return None

    text = path.read_text(**TEXT_KW)
    try:
        data = yaml.safe_load(text)
    except Exception as exc:  # noqa: BLE001 - 任何解析错误都要原样报出来
        report.fail(str(path.relative_to(REPO_ROOT)), f"YAML 解析失败：{exc}")
        return None
    if not isinstance(data, dict):
        report.fail(str(path.relative_to(REPO_ROOT)), f"顶层不是映射（解析成 {type(data).__name__}）")
        return None
    return data


def yaml_on_key(data: dict) -> object:
    """取触发器。

    YAML 1.1 会把裸 `on` 解析成布尔 True，这是历史包袱不是错误——
    这里两种都认，避免脚本自己误报。
    """
    if "on" in data:
        return data["on"]
    return data.get(True)


def collect_env_keys(node: object) -> set[str]:
    """递归收集所有声明过的 env 键名（顶层 / job / step 都算）。

    口径故意宽松一点：宁可能漏报，也不要因为「job 级 env 声明在别的 job 上」这种
    合法写法把 CI 卡红。真正要抓的是「整个文件里根本没人声明」。
    """
    keys: set[str] = set()
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "env" and isinstance(value, dict):
                keys.update(str(k) for k in value)
            else:
                keys |= collect_env_keys(value)
    elif isinstance(node, list):
        for item in node:
            keys |= collect_env_keys(item)
    return keys


def check_env_refs(path: Path, data: dict, report: Report) -> None:
    rel = path.relative_to(REPO_ROOT)
    declared = collect_env_keys(data)
    text = path.read_text(**TEXT_KW)
    for name in sorted(set(ENV_REF_RE.findall(text))):
        if name not in declared:
            report.fail(
                f"{rel}",
                f"引用了 env.{name}，但整个文件没有任何 env 块声明它"
                f"（表达式会静默变成空串；已声明：{', '.join(sorted(declared)) or '无'}）",
            )


def check_local_actions(path: Path, text: str, report: Report) -> None:
    rel = path.relative_to(REPO_ROOT)
    for name in sorted(set(LOCAL_ACTION_RE.findall(text))):
        target = ACTION_DIR / name
        if not (target / "action.yml").is_file() and not (target / "action.yaml").is_file():
            report.fail(f"{rel}", f"引用了本地 action ./.github/actions/{name}，但该目录下没有 action.yml")


def check_tool_scripts(path: Path, text: str, report: Report) -> None:
    rel = path.relative_to(REPO_ROOT)
    for name in sorted(set(TOOL_SCRIPT_RE.findall(text))):
        if not (REPO_ROOT / "tools" / name).is_file():
            report.fail(f"{rel}", f"run 里调用了 tools/{name}，但该文件不存在")


def check_triggers(path: Path, data: dict, report: Report) -> None:
    rel = path.relative_to(REPO_ROOT)
    runs = data.get("runs")
    if isinstance(runs, dict) and "using" in runs:
        # composite action：没有 on: / jobs:，只有 runs.using + runs.steps
        return
    on = yaml_on_key(data)
    if on is None:
        report.fail(f"{rel}", "缺少触发器 on:（工作流永远不会被调度）")
        return
    if not isinstance(on, (dict, str, list)):
        report.fail(f"{rel}", f"on: 类型异常（{type(on).__name__}）")


def check_jobs(path: Path, data: dict, report: Report) -> None:
    rel = path.relative_to(REPO_ROOT)
    jobs = data.get("jobs")
    if jobs is None:
        # composite action 没有 jobs，合法
        return
    if not isinstance(jobs, dict) or not jobs:
        report.fail(f"{rel}", "jobs: 为空或不是映射（没有任何 job 会跑）")
        return
    for job_id, job in jobs.items():
        if not isinstance(job, dict):
            report.fail(f"{rel}", f"jobs.{job_id} 不是映射")
            continue
        # reusable workflow 调用（uses:）没有 runs-on / steps
        if "uses" in job and "steps" not in job:
            continue
        if "runs-on" not in job:
            report.fail(f"{rel}", f"jobs.{job_id} 缺少 runs-on")
        steps = job.get("steps")
        if not isinstance(steps, list) or not steps:
            report.fail(f"{rel}", f"jobs.{job_id} 没有 steps")
            continue
        for index, step in enumerate(steps):
            if not isinstance(step, dict):
                report.fail(f"{rel}", f"jobs.{job_id}.steps[{index}] 不是映射")
                continue
            if "uses" not in step and "run" not in step:
                report.fail(f"{rel}", f"jobs.{job_id}.steps[{index}] 既没有 uses 也没有 run")


def collect_workflow_call_inputs(data: dict) -> dict[str, dict]:
    """取本文件 `on.workflow_call.inputs` 的声明（不是的话返回空）。"""
    on = yaml_on_key(data)
    if not isinstance(on, dict):
        return {}
    call = on.get("workflow_call")
    if not isinstance(call, dict):
        return {}
    inputs = call.get("inputs")
    return inputs if isinstance(inputs, dict) else {}


def check_reusable_workflow_calls(path: Path, data: dict, report: Report) -> None:
    """校验「调用可复用 workflow」时 with: 传值与被调用方 inputs 声明是否相容。

    为什么需要这条（2026-12-09 事故）：`_export-platforms.yml` 把 keep_days 声明成
    `type: number`，`export.yml` 用表达式传值
    （`${{ github.event_name == 'pull_request' && 3 || inputs.keep_days }}`）。
    表达式结果**恒为字符串**，于是 GitHub 在建图阶段就拒绝，报
        evaluate reusable workflow inputs: (Line: 133, Col: 18): Unexpected value '7'
    这个错**不在 job 日志里**（日志、REST /logs、check-runs 都拿不到），
    只出现在运行页面的 Annotations，表现是 export job 整个消失（连 skipped 都不生成）。
    危险点：PR 触发时表达式走字面量分支、恰好是 number，能过；只有手动触发才炸 ——
    所以「上次是绿的」完全不说明这次没问题。
    """
    rel = path.relative_to(REPO_ROOT)
    jobs = data.get("jobs")
    if not isinstance(jobs, dict):
        return

    for job_id, job in jobs.items():
        if not isinstance(job, dict):
            continue
        uses = job.get("uses")
        if not isinstance(uses, str):
            continue
        match = LOCAL_WORKFLOW_RE.search(uses)
        if not match:
            continue  # 远程 reusable workflow，无法本地校验

        target = WORKFLOW_DIR / match.group(1)
        if not target.is_file():
            report.fail(f"{rel}", f"jobs.{job_id} 调用了 {uses}，但文件不存在")
            continue

        try:
            import yaml

            target_data = yaml.safe_load(target.read_text(**TEXT_KW))
        except Exception:  # noqa: BLE001 - 被调用方的解析错误由它自己那轮检查报
            continue
        if not isinstance(target_data, dict):
            continue

        declared = collect_workflow_call_inputs(target_data)
        if not declared:
            continue

        with_block = job.get("with")
        if not isinstance(with_block, dict):
            continue

        for name, raw in with_block.items():
            spec = declared.get(name)
            if not isinstance(spec, dict):
                report.fail(
                    f"{rel}",
                    f"jobs.{job_id} 向 {uses} 传了未声明的输入 `{name}`"
                    f"（已声明：{', '.join(sorted(declared))}）",
                )
                continue
            input_type = str(spec.get("type", "")).strip()
            value = raw if isinstance(raw, str) else str(raw)
            is_expr = bool(EXPR_RE.search(value))
            if is_expr:
                # 表达式结果恒为字符串。实测：boolean 输入能正常接收（"true"/"false"
                # 会被正确转换，之前的 include_apple 一直是这么传的且从未报错），
                # **number 不行** —— 这正是 2026-12-09 那次事故。
                if input_type == "number":
                    report.fail(
                        f"{rel}",
                        f"jobs.{job_id}.with.{name} 用表达式传值，但被调用方把它声明成 "
                        f"`type: number`。表达式结果恒为字符串，建图阶段会被拒"
                        f"（Unexpected value），错误只在运行页 Annotations 里、日志看不到，"
                        f"而且只有某些触发方式才炸。请把 {match.group(1)} 里该输入改成 "
                        f"`type: string`",
                    )
            elif input_type == "number" and not re.fullmatch(r"-?\d+(\.\d+)?", value.strip()):
                report.fail(
                    f"{rel}",
                    f"jobs.{job_id}.with.{name} 不是合法数字字面量（{value!r}），"
                    f"被调用方声明为 number。建议统一改成 string",
                )
            elif input_type == "boolean" and value.strip().lower() not in ("true", "false"):
                report.fail(
                    f"{rel}",
                    f"jobs.{job_id}.with.{name} 不是 true/false（{value!r}），被调用方声明为 boolean",
                )


def godot_versions(has_yaml: bool = True) -> dict[str, str]:
    """收集每个 workflow 顶层 env.GODOT_VERSION（以及 csproj 的 SDK 版本）。

    没有 PyYAML 时退回文本匹配：只认「顶层」env 块里的 GODOT_VERSION
    （缩进 2 与 `env:` 同级），不做完整 YAML 语义，够用来比对版本号。
    """
    found: dict[str, str] = {}
    for path in sorted(WORKFLOW_DIR.glob("*.yml")):
        text = path.read_text(**TEXT_KW)
        if has_yaml:
            try:
                import yaml

                data = yaml.safe_load(text)
            except Exception:  # noqa: BLE001 - 解析错误由 load_yaml 单独报
                continue
            if not isinstance(data, dict):
                continue
            env = data.get("env")
            if isinstance(env, dict) and "GODOT_VERSION" in env:
                found[path.name] = str(env["GODOT_VERSION"])
        else:
            match = re.search(r"^ {2}GODOT_VERSION\s*:\s*[\"']?([^\"'\n#]*)[\"']?\s*$", text, re.MULTILINE)
            if match:
                found[path.name] = match.group(1).strip()
    
    for csproj in sorted(REPO_ROOT.glob("*.csproj")):
        match = SDK_RE.search(csproj.read_text(**TEXT_KW))
        if match:
            found[csproj.name] = match.group(1)
    return found


def normalize_version(version: str) -> str:
    """把 4.8 / 4.8.0 这类写法归一成同一比较键（数字段补零到三段）。"""
    parts = [int(p) for p in version.strip().split(".") if p]
    while len(parts) < 3:
        parts.append(0)
    return ".".join(str(p) for p in parts)


def check_godot_version_consistency(report: Report, has_yaml: bool = True) -> None:
    found = godot_versions(has_yaml=has_yaml)
    if not found:
        report.fail(".github/workflows", "没有任何 workflow 声明 env.GODOT_VERSION")
        return
    distinct = sorted({normalize_version(version) for version in found.values()})
    if len(distinct) > 1:
        detail = "，".join(f"{name}={version}" for name, version in sorted(found.items()))
        report.fail(
            ".github/workflows",
            f"GODOT_VERSION / Godot.NET.Sdk 版本不一致：{detail}"
            "（必须完全相同，否则导出时找不到对应模板）",
        )
    if any(not version.strip() for version in found.values()):
        report.fail(".github/workflows", f"存在空的 GODOT_VERSION：{found}")


def declared_env_keys_text(text: str) -> set[str]:
    """不依赖 PyYAML 的 env 键收集：扫 `env:` 之后缩进更深的 `KEY:` 行。

    这是**兜底路径**：即使 runner 上缺 PyYAML，最关键的「env 空引用」检查也要能跑
    （2026-12-08 那次事故就是这一类，不能因为依赖缺失而静默放过）。
    口径与 collect_env_keys 一致：只看有没有人声明过这个键，不区分哪一级。
    """
    keys: set[str] = set()
    env_indent: int | None = None
    for raw in text.splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        stripped = raw.strip()
        if env_indent is not None:
            # env: 块结束：退到同级或更浅，且又不是 env 的键值行
            if indent <= env_indent:
                env_indent = None
            else:
                match = re.match(r"([A-Za-z_][A-Za-z0-9_]*)\s*:(.*)$", stripped)
                if match:
                    keys.add(match.group(1))
                continue
        if stripped == "env:" or stripped.startswith("env:"):
            env_indent = indent
    return keys


def check_env_refs_text(path: Path, text: str, report: Report) -> None:
    """PyYAML 缺失时的 env 检查降级路径。"""
    rel = path.relative_to(REPO_ROOT)
    declared = declared_env_keys_text(text)
    for name in sorted(set(ENV_REF_RE.findall(text))):
        if name not in declared:
            report.fail(
                f"{rel}",
                f"引用了 env.{name}，但整个文件没有任何 env 块声明它"
                f"（表达式会静默变成空串；已声明：{', '.join(sorted(declared)) or '无'}）",
            )


def main() -> int:
    parser = argparse.ArgumentParser(description="检查 GitHub Actions 配置里的静态错误")
    parser.add_argument("--verbose", action="store_true", help="打印每个文件的检查结论")
    args = parser.parse_args()

    if not WORKFLOW_DIR.is_dir():
        print(f"[CI] 找不到 {WORKFLOW_DIR}", file=sys.stderr)
        return 1

    try:
        import yaml  # noqa: F401

        has_yaml = True
    except ImportError:
        has_yaml = False
        # 不直接失败：核心的 env 检查有文本兜底。但必须显式告警，
        # 否则「结构检查被静默降级」本身就是下一个坑。
        print(
            "::warning::缺少 PyYAML，已降级为纯文本检查（env 引用仍会检查，"
            "YAML 结构 / 触发器 / jobs 不检查）。装法：pip install pyyaml",
            file=sys.stderr,
        )

    report = Report()
    files = sorted(WORKFLOW_DIR.glob("*.yml")) + sorted(ACTION_DIR.glob("*/action.yml"))

    for path in files:
        report.checked += 1
        rel = path.relative_to(REPO_ROOT)
        text = path.read_text(**TEXT_KW)

        if not has_yaml:
            check_env_refs_text(path, text, report)
            check_local_actions(path, text, report)
            check_tool_scripts(path, text, report)
            report.ok(args.verbose, str(rel), "纯文本检查（env / action / 脚本引用）")
            continue

        data = load_yaml(path, report)
        if data is None:
            continue
        check_triggers(path, data, report)
        check_jobs(path, data, report)
        check_env_refs(path, data, report)
        check_local_actions(path, text, report)
        check_tool_scripts(path, text, report)
        check_reusable_workflow_calls(path, data, report)
        report.ok(args.verbose, str(rel), "解析 / 触发器 / jobs / env / action / 脚本 / 可复用调用")

    check_godot_version_consistency(report, has_yaml=has_yaml)

    if report.problems:
        print(f"\n[CI] 检查了 {report.checked} 个文件，发现 {len(report.problems)} 个问题：", file=sys.stderr)
        for item in report.problems:
            print(f"  - {item}", file=sys.stderr)
        return 1

    suffix = "" if has_yaml else "（已降级：无 PyYAML）"
    print(f"[CI] 通过（{report.checked} 个文件）{suffix}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
