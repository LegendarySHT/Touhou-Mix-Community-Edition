@tool
class_name MiniaudioPlugin extends EditorPlugin

## miniaudio 插件入口
## 注册 Android 导出插件（把 libminiaudio_bridge.so 打包到 APK）
## 与 iOS 导出插件（把 libminiaudio_bridge.a 与系统框架挂进 Xcode 工程）

var android_export_plugin: MiniaudioAndroidExportPlugin = MiniaudioAndroidExportPlugin.new()
var ios_export_plugin: MiniaudioIOSExportPlugin = MiniaudioIOSExportPlugin.new()

func _enter_tree() -> void:
	add_export_plugin(android_export_plugin)
	add_export_plugin(ios_export_plugin)

func _exit_tree() -> void:
	remove_export_plugin(android_export_plugin)
	remove_export_plugin(ios_export_plugin)
