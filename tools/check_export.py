#!/usr/bin/env python3
"""校验导出产物的结构完整性。

只读产物、不启动游戏，专门拦住那些「能打出来、能上传、玩家一打开就废」的问题：

  - Windows/Linux 缺 `data_<项目名>_<平台>_<架构>/` 程序集目录 → 报 .NET assemblies not found
  - pck 里没有谱面 / 音色库 / 主题配置 → include_filter 漏配，游戏能起但没内容
  - miniaudio 原生库没随包 → 不崩，但 MIDI 全程静音
  - Linux 主程序或 .so 丢了可执行位 → 解包后跑不起来

用法：
  python tools/check_export.py --platform linux --version 1.0.0.770
  python tools/check_export.py --platform windows --version 1.0.0.770 --artifacts-dir dist
"""

from __future__ import annotations

import argparse
import plistlib
import struct
import sys
import tarfile
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DIST_DIR = REPO_ROOT / "dist"

ARTIFACT_SUFFIX = {
    "windows": "win64.zip",
    "android": "arm64.apk",
    "linux": "linux-x86_64.tar.gz",
    "ios": "ios-unsigned.ipa",
}
## iOS 包名（与 export_presets.cfg 的 application/bundle_identifier 一致）
IOS_BUNDLE_ID = "com.touhoumix.ce"
## pck 里必须出现的资源（任意一条缺失都说明导出过滤条件漏了）
PCK_MARKERS = [
    (b"song.mid", "谱面 MIDI"),
    (b".sf2", "音色库"),
    (b"theme.ini", "主题配置"),
]
## 程序集目录里必须存在的文件（缺了运行时就起不来）
ASSEMBLY_MARKERS = {
    "windows": ["GodotSharp.dll", "hostfxr.dll"],
    "linux": ["GodotSharp.dll", "libcoreclr.so"],
}
NATIVE_LIB = {
    "windows": "addons/miniaudio/libs/windows/miniaudio_bridge.dll",
    "linux": "addons/miniaudio/libs/linux/libminiaudio_bridge.so",
}


def _check_pck(errors: list[str], platform: str, data: bytes) -> None:
    for marker, label in PCK_MARKERS:
        if marker not in data:
            errors.append(f"{platform}: pck 内缺少{label}（{marker.decode()}），导出过滤条件可能漏配")


def _assembly_dir(names: list[str], platform: str) -> str | None:
    suffix = "_windows_x86_64" if platform == "windows" else "_linuxbsd_x86_64"
    for name in names:
        head = name.split("/", 1)[0]
        if head.startswith("data_") and head.endswith(suffix):
            return head
    return None


def check_windows(path: Path, version: str, errors: list[str]) -> list[str]:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        exe = f"THMIX-CE-{version}-win64.exe"
        if exe not in names:
            errors.append(f"windows: 缺少主程序 {exe}")

        pcks = [n for n in names if n.endswith(".pck") and "/" not in n]
        if len(pcks) != 1:
            errors.append(f"windows: 顶层应恰有一个 .pck，实际 {len(pcks)} 个")
        else:
            _check_pck(errors, "windows", archive.read(pcks[0]))

        directory = _assembly_dir(names, "windows")
        if directory is None:
            errors.append(
                "windows: 缺少 .NET 程序集目录 data_*_windows_x86_64/"
                "（运行时必然报 .NET assemblies not found）"
            )
        else:
            inner = {n.rsplit("/", 1)[-1] for n in names if n.startswith(directory + "/")}
            for marker in ASSEMBLY_MARKERS["windows"]:
                if marker not in inner:
                    errors.append(f"windows: {directory}/ 里缺 {marker}")

        if NATIVE_LIB["windows"] not in names:
            errors.append(f"windows: 缺少原生库 {NATIVE_LIB['windows']}（MIDI 会静音）")
    return names


def check_linux(path: Path, version: str, errors: list[str]) -> list[str]:
    with tarfile.open(path) as archive:
        members = {m.name: m for m in archive.getmembers()}
        names = list(members)

        binary = f"THMIX-CE-{version}-linux-x86_64"
        member = members.get(binary)
        if member is None:
            errors.append(f"linux: 缺少主程序 {binary}")
        elif not member.mode & 0o111:
            errors.append(f"linux: 主程序没有可执行位（mode={oct(member.mode)}）")

        pcks = [n for n in names if n.endswith(".pck") and "/" not in n]
        if len(pcks) != 1:
            errors.append(f"linux: 顶层应恰有一个 .pck，实际 {len(pcks)} 个")
        else:
            handle = archive.extractfile(pcks[0])
            _check_pck(errors, "linux", handle.read() if handle else b"")

        directory = _assembly_dir(names, "linux")
        if directory is None:
            errors.append(
                "linux: 缺少 .NET 程序集目录 data_*_linuxbsd_x86_64/"
                "（mono 导出不内嵌程序集，缺了跑不起来）"
            )
        else:
            inner = {n.rsplit("/", 1)[-1] for n in names if n.startswith(directory + "/")}
            for marker in ASSEMBLY_MARKERS["linux"]:
                if marker not in inner:
                    errors.append(f"linux: {directory}/ 里缺 {marker}")

        native = members.get(NATIVE_LIB["linux"])
        if native is None:
            errors.append(f"linux: 缺少原生库 {NATIVE_LIB['linux']}（MIDI 会静音）")
        elif not native.mode & 0o111:
            errors.append(f"linux: {NATIVE_LIB['linux']} 没有可执行位（dlopen 会失败）")
    return names


def check_android(path: Path, version: str, errors: list[str]) -> list[str]:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if "AndroidManifest.xml" not in names:
            errors.append("android: 缺少 AndroidManifest.xml")

        for lib in ("lib/arm64-v8a/libgodot_android.so", "lib/arm64-v8a/libminiaudio_bridge.so"):
            if lib not in names:
                errors.append(f"android: 缺少 {lib}" + ("（MIDI 会静音）" if "miniaudio" in lib else ""))

        # 程序集在 assets/.godot/mono/publish/<abi>/ 下
        if not any(
            n.startswith("assets/.godot/mono/publish/") and n.endswith("GodotSharp.dll")
            for n in names
        ):
            errors.append("android: assets/.godot/mono/publish/ 下找不到 GodotSharp.dll")

        # Gradle 构建（预设 use_gradle_build=true）把 res:// 直接铺进 assets/，没有 pck；
        # 非 Gradle 模板导出才有 pck。两种布局都要能校验。
        pcks = [n for n in names if n.endswith(".pck")]
        if pcks:
            _check_pck(errors, "android", archive.read(pcks[0]))
        else:
            if "assets/Resources/Config/theme.ini" not in names:
                errors.append("android: assets/Resources/Config/theme.ini 缺失（主题配置没导出）")
            if not any(n.startswith("assets/Resources/Soundfont/") and n.endswith(".sf2") for n in names):
                errors.append("android: assets/Resources/Soundfont/ 下没有 .sf2（音色库没导出）")
            if not any(n.startswith("assets/Resources/Charts/") and n.endswith("song.mid") for n in names):
                errors.append("android: assets/Resources/Charts/ 下没有 song.mid（谱面没导出）")
    return names


def _macho_is_arm64(head: bytes) -> bool:
    """按 Mach-O 头部判断是否为 64 位 ARM64（不依赖 macOS 的 lipo/file 命令）。"""
    if len(head) < 8:
        return False
    # 磁盘上小端 64 位 Mach-O：CF FA ED FE → 按 <I 读出 0xFEEDFACF
    if struct.unpack("<I", head[:4])[0] == 0xFEEDFACF:
        cpu = struct.unpack("<I", head[4:8])[0]
    elif struct.unpack(">I", head[:4])[0] == 0xFEEDFACF:
        cpu = struct.unpack(">I", head[4:8])[0]
    else:
        return False
    return cpu == 0x0100000C  # CPU_TYPE_ARM64


def check_ios(path: Path, version: str, errors: list[str]) -> list[str]:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        apps = sorted({
            n.split("/")[1]
            for n in names
            if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")
        })
        if len(apps) != 1:
            errors.append(f"ios: Payload/ 下应恰有一个 .app，实际 {apps or '无'}")
            return names
        app = apps[0]
        prefix = f"Payload/{app}/"

        if f"{prefix}_CodeSignature/CodeResources" in names:
            errors.append("ios: 产物带签名（存在 _CodeSignature），本产物应为未签名 IPA")

        info: dict = {}
        plist_name = prefix + "Info.plist"
        if plist_name not in names:
            errors.append(f"ios: 缺少 {plist_name}")
        else:
            try:
                info = plistlib.loads(archive.read(plist_name))
            except Exception as exc:  # noqa: BLE001 - 任何解析失败都要报出来
                errors.append(f"ios: Info.plist 无法解析: {exc}")

        if info:
            bundle_id = str(info.get("CFBundleIdentifier") or "")
            if bundle_id != IOS_BUNDLE_ID:
                errors.append(f"ios: CFBundleIdentifier 应为 {IOS_BUNDLE_ID}，实际 {bundle_id!r}")
            short_version = str(info.get("CFBundleShortVersionString") or "")
            if short_version != version:
                errors.append(f"ios: CFBundleShortVersionString 应为 {version}，实际 {short_version!r}")
            exec_name = str(info.get("CFBundleExecutable") or app[:-4])
        else:
            exec_name = app[:-4]

        binary_name = prefix + exec_name
        if binary_name not in names:
            errors.append(f"ios: 缺少主程序 {binary_name}")
        else:
            blob = archive.read(binary_name)
            if not _macho_is_arm64(blob[:8]):
                errors.append(f"ios: 主程序 {exec_name} 不是 arm64 Mach-O")
            # miniaudio 静态库是「链接进主程序」的（-lminiaudio_bridge），不会作为独立文件出现在
            # IPA 里；只能查主程序是否带 bridge 的符号名/日志字符串，缺失说明导出插件没把 .a 挂进工程
            elif b"ma_bridge_init" not in blob and b"[miniaudio_bridge]" not in blob:
                errors.append("ios: 主程序缺少 miniaudio bridge（未链接 libminiaudio_bridge.a，MIDI 会静音）")
                # 诊断：bridge 标记到底落在哪个条目里（内嵌 framework dylib 里是未定义符号名）
                hits = []
                for entry in names:
                    if entry == binary_name or entry.endswith("/"):
                        continue
                    try:
                        data = archive.read(entry)
                    except Exception:  # noqa: BLE001 - 诊断信息尽力而为
                        continue
                    if b"ma_bridge_" in data:
                        hits.append(entry)
                print(f"[DEBUG] ios: 主程序 {len(blob)} 字节；含 ma_bridge_ 标记的其它条目: {hits or '无'}", file=sys.stderr)

        pcks = [n for n in names if n.startswith(prefix) and n.endswith(".pck") and "/" not in n[len(prefix):]]
        if len(pcks) != 1:
            errors.append(f"ios: app 内应恰有一个 .pck，实际 {len(pcks)} 个")
        else:
            _check_pck(errors, "ios", archive.read(pcks[0]))

        # C# 程序集在 iOS 上以 NativeAOT framework 形式内嵌。
        # Godot 生成的 `*_aot.xcframework` 由 Xcode 的 Embed Frameworks 阶段解析成
        # `Payload/<App>.app/Frameworks/<程序集名>.framework` 放进包；若 Xcode 原样拷贝
        # xcframework 则按 *_aot.xcframework 识别（两种布局都接受）。
        frameworks = sorted({
            n.split("/")[3]
            for n in names
            if n.startswith(prefix + "Frameworks/") and n.count("/") >= 4 and n.split("/")[3].endswith(".framework")
        })
        if frameworks:
            for fw in frameworks:
                binary = fw[: -len(".framework")]
                if f"{prefix}Frameworks/{fw}/{binary}" not in names:
                    errors.append(f"ios: 内嵌 framework {fw} 缺少二进制 {binary}")
        elif not any("_aot.xcframework/" in n or n.endswith("_aot.xcframework") for n in names):
            errors.append("ios: 缺少 .NET AOT framework（Frameworks/*.framework 或 *_aot.xcframework），C# 代码未打进包")
    return names


CHECKERS = {
    "windows": check_windows,
    "linux": check_linux,
    "android": check_android,
    "ios": check_ios,
}


def main() -> int:
    parser = argparse.ArgumentParser(description="校验导出产物结构")
    parser.add_argument("--platform", required=True, choices=sorted(CHECKERS))
    parser.add_argument("--version", required=True, help="完整版本号，如 1.0.0.770")
    parser.add_argument("--artifacts-dir", default=str(DIST_DIR), help="产物所在目录（默认 dist/）")
    args = parser.parse_args()

    artifact = Path(args.artifacts_dir) / f"THMIX-CE-{args.version}-{ARTIFACT_SUFFIX[args.platform]}"
    if not artifact.is_file():
        print(f"[FAIL] {args.platform}: 产物不存在 {artifact}", file=sys.stderr)
        return 1

    errors: list[str] = []
    try:
        names = CHECKERS[args.platform](artifact, args.version, errors)
    except (OSError, zipfile.BadZipFile, tarfile.TarError) as exc:
        print(f"[FAIL] {args.platform}: 无法读取 {artifact.name}: {exc}", file=sys.stderr)
        return 1

    if errors:
        for message in errors:
            print(f"[FAIL] {message}", file=sys.stderr)
        return 1

    print(f"[OK] {args.platform}: {artifact.name}（{artifact.stat().st_size:,} 字节，{len(names)} 个条目）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
