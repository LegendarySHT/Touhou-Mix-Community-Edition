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
	# 链接参数缺一不可（C# 打成内嵌的 .NET AOT framework dylib，bridge 符号只由它运行时动态查找）：
	# 1) `-force_load`：静态归档只在有未定义符号引用时才拉成员；主程序自身不引用 ma_bridge_*，
	#    光靠 Godot 加的 `-lminiaudio_bridge` 整个 .a 都不会进主程序。
	# 2) `-export_dynamic`：Xcode Release 默认带 `-dead_strip`，而 ld64 对主可执行文件只有在
	#    -export_dynamic（或 -exported_symbols_list / -u）时才会把全局符号当作 dead-strip 根
	#    （ld64 Options::allGlobalsAreDeadStripRoots：kDynamicExecutable 返回 fExportDynamic），
	#    否则 force_load 进来的 bridge 函数仍会被当未引用代码剥掉；同时 AOT framework 是
	#    `-undefined dynamic_lookup`，运行时要从主程序导出表里查 _ma_bridge_* 符号。
	# Godot 把 .a 复制到导出目录（与 .xcodeproj 同级），用导出路径的目录拼绝对路径最稳。
	var copied_lib := export_path.get_base_dir().path_join(STATIC_LIB_FILE)
	add_apple_embedded_platform_linker_flags("%s -Wl,-force_load,%s -Wl,-export_dynamic" % [LINKER_FLAGS, copied_lib])
