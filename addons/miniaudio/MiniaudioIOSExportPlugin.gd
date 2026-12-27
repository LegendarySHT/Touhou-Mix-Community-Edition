@tool
class_name MiniaudioIOSExportPlugin extends EditorExportPlugin

## miniaudio iOS 导出插件
## 把静态库 libminiaudio_bridge.a 挂进 Godot 生成的 Xcode 工程，并补上 iOS 需要的系统框架。
##
## 机制：
## - add_apple_embedded_platform_project_static_lib()：Godot 把 .a 复制进 app 目录并加进 pbxproj 链接
## - add_apple_embedded_platform_linker_flags()：写进 OTHER_LDFLAGS
##
## 【必须判平台】_export_begin 对所有平台都会触发（引擎的 ExportNotifier 不按 _supports_platform 过滤），
## 不判的话 Android / 桌面导出也会带上 iOS 的静态库和 -framework 参数。
##
## 静态库不入库，由 CI 现编（或本机 macOS 执行 addons/miniaudio/native/build_unix.sh ios）。

const STATIC_LIB_PATH: String = "res://addons/miniaudio/libs/ios/libminiaudio_bridge.a"
## miniaudio 在 iOS 上（-DMA_NO_RUNTIME_LINKING）直接链接这些框架
const LINKER_FLAGS: String = "-framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework CoreFoundation"
## 静态库文件名（Godot 会把它复制到导出目录，与 .xcodeproj 同级）
const STATIC_LIB_FILE: String = "libminiaudio_bridge.a"

func _supports_platform(platform) -> bool:
	return platform is EditorExportPlatformIOS

func _get_name() -> String:
	return "miniaudio_ios"

func _export_begin(_features: PackedStringArray, _is_debug: bool, export_path: String, _flags: int) -> void:
	if not (get_export_platform() is EditorExportPlatformIOS):
		return
	if not FileAccess.file_exists(STATIC_LIB_PATH):
		push_error("[miniaudio] 找不到 iOS 静态库 %s：请先在 macOS 上运行 addons/miniaudio/native/build_unix.sh ios（CI 会自动编译）" % STATIC_LIB_PATH)
		return
	add_apple_embedded_platform_project_static_lib(STATIC_LIB_PATH)
	# 必须 -force_load：C# 程序集打成内嵌的 .NET AOT framework（dylib），bridge 符号只由它在运行时
	# 动态查找；主程序自身对 ma_bridge_* 没有任何引用，光靠 Godot 加的 `-lminiaudio_bridge` 归档成员
	# 不会被拉进主程序（Release 还有 -dead_strip），最终主程序里没有 bridge 符号、运行时解析失败。
	# Godot 把 .a 复制到导出目录（与 .xcodeproj 同级），用导出路径的目录拼绝对路径最稳。
	var copied_lib := export_path.get_base_dir().path_join(STATIC_LIB_FILE)
	add_apple_embedded_platform_linker_flags("%s -Wl,-force_load,%s" % [LINKER_FLAGS, copied_lib])
