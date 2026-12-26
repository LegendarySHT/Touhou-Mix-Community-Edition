#!/usr/bin/env python3
"""同步客户端权威 Thmix.Core 到后端，并生成逐文件 SHA-256 manifest。

用法：
  python tools/sync_thmix_core.py                    # 写入相邻后端仓库
  python tools/sync_thmix_core.py --check            # 只校验，不写文件
  python tools/sync_thmix_core.py --target PATH      # 指定后端 Thmix.Core 目录
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parent.parent
SOURCE_ROOT = REPO_ROOT / "CSharp" / "ThmixCore"
DEFAULT_TARGET = REPO_ROOT.parent / "thmix-backend" / "src" / "Thmix.Core"
MANIFEST_NAME = "ThmixCore.manifest.json"
COMBINED_PREFIX = b"THMIXCORE1\n"
SOURCE_SUFFIXES = {".cs", ".csproj"}


def iter_source_files(root: Path):
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix not in SOURCE_SUFFIXES:
            continue
        relative = path.relative_to(root)
        if any(part in {"bin", "obj"} for part in relative.parts):
            continue
        yield path, relative.as_posix()


def collect_source_files(root: Path) -> dict[str, bytes]:
    files: dict[str, bytes] = {}
    for path, relative in iter_source_files(root):
        files[relative] = path.read_bytes()
    return files


def build_manifest(files: dict[str, bytes]) -> dict[str, object]:
    hashes = {
        relative: hashlib.sha256(content).hexdigest()
        for relative, content in sorted(files.items())
    }
    combined = hashlib.sha256()
    combined.update(COMBINED_PREFIX)
    for relative, digest in sorted(hashes.items()):
        combined.update(relative.encode("utf-8"))
        combined.update(b"\0")
        combined.update(bytes.fromhex(digest))
        combined.update(b"\n")
    return {
        "schemaVersion": 1,
        "combinedSha256": combined.hexdigest(),
        "files": hashes,
    }


def encode_manifest(manifest: dict[str, object]) -> bytes:
    text = json.dumps(
        manifest,
        ensure_ascii=False,
        indent=2,
        sort_keys=True,
    )
    return (text + "\n").encode("utf-8")


def write_synced(target: Path, files: dict[str, bytes], manifest_bytes: bytes) -> None:
    target.mkdir(parents=True, exist_ok=True)
    expected = set(files)
    for relative, content in files.items():
        destination = target / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(content)

    for path, relative in iter_source_files(target):
        if relative not in expected:
            path.unlink()

    (target / MANIFEST_NAME).write_bytes(manifest_bytes)


def check_synced(
    target: Path,
    source_manifest_path: Path,
    files: dict[str, bytes],
    manifest_bytes: bytes,
) -> list[str]:
    problems: list[str] = []
    if not source_manifest_path.is_file():
        problems.append(f"客户端 manifest 不存在: {source_manifest_path}")
    elif source_manifest_path.read_bytes() != manifest_bytes:
        problems.append("客户端 manifest 与当前源码不一致")

    if not target.is_dir():
        problems.append(f"后端目标目录不存在: {target}")
        return problems

    target_manifest = target / MANIFEST_NAME
    if not target_manifest.is_file():
        problems.append(f"后端 manifest 不存在: {target_manifest}")
    elif target_manifest.read_bytes() != manifest_bytes:
        problems.append("后端 manifest 与客户端不一致")

    for relative, content in files.items():
        destination = target / relative
        if not destination.is_file():
            problems.append(f"后端缺少: {relative}")
        elif destination.read_bytes() != content:
            problems.append(f"后端内容不一致: {relative}")

    for _, relative in iter_source_files(target):
        if relative not in files:
            problems.append(f"后端存在多余源文件: {relative}")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description="同步 Thmix.Core 并校验 manifest")
    parser.add_argument(
        "--target",
        type=Path,
        default=DEFAULT_TARGET,
        help=f"后端 Thmix.Core 目录（默认 {DEFAULT_TARGET}）",
    )
    parser.add_argument("--check", action="store_true", help="只校验，不写文件")
    args = parser.parse_args()

    source = SOURCE_ROOT.resolve()
    target = args.target.resolve()
    if source == target:
        print("目标目录不能等于客户端权威源码目录", file=sys.stderr)
        return 2

    files = collect_source_files(source)
    if not files:
        print(f"没有找到 Thmix.Core 源文件: {source}", file=sys.stderr)
        return 2
    manifest = build_manifest(files)
    manifest_bytes = encode_manifest(manifest)
    source_manifest_path = source / MANIFEST_NAME

    if args.check:
        problems = check_synced(
            target, source_manifest_path, files, manifest_bytes)
        if problems:
            print("[THMIX CORE] 校验失败：", file=sys.stderr)
            for item in problems:
                print(f"  - {item}", file=sys.stderr)
            return 1
        print(
            "[THMIX CORE] 通过 "
            f"files={len(files)} digest={manifest['combinedSha256']}")
        return 0

    source_manifest_path.write_bytes(manifest_bytes)
    write_synced(target, files, manifest_bytes)
    print(
        "[THMIX CORE] 已同步 "
        f"files={len(files)} digest={manifest['combinedSha256']} target={target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
