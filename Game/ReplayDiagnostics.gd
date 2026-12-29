extends RefCounted

## 本地回放诊断文件。总开关 save_replay_diagnostics 默认开启；开启时完成局
## 自校验失败默认保存，设置 THMIX_REPLAY_DIAGNOSTICS=all 可在保真度人工测试时
## 连同成功局一起保存。关闭后不保存任何诊断文件。诊断文件绝不自动上传。

const ENV_VAR := "THMIX_REPLAY_DIAGNOSTICS"
const CONFIG_KEY := "save_replay_diagnostics"
const DIR_NAME := "ReplayDiagnostics"


static func is_enabled(config_value: int) -> bool:
	return config_value != 0


## 当前存储根下的回放诊断文件目录（保留尾部斜杠）
static func get_dir_path() -> String:
	return PathHelper.get_storage_root() + DIR_NAME + "/"


static func should_dump(self_check_ok: bool, env_value: String,
		enabled: bool = true) -> bool:
	if not enabled:
		return false
	if not self_check_ok:
		return true
	var normalized := env_value.strip_edges().to_lower()
	return normalized == "1" or normalized == "true" or normalized == "all"


static func build_chart_file_name(midi_hash: String, chart_fingerprint: String,
		nonce: int) -> String:
	var short_hash := midi_hash.strip_edges().left(8)
	if short_hash.is_empty():
		short_hash = "unknown"
	var short_fingerprint := chart_fingerprint.strip_edges().left(12)
	if short_fingerprint.is_empty():
		short_fingerprint = "unknown"
	return "chart_%s_%s_%d.bin" % [short_hash, short_fingerprint, nonce]


static func build_file_name(midi_hash: String, self_check_ok: bool,
		timestamp: String, nonce: int) -> String:
	var status := "ok" if self_check_ok else "failed"
	var short_hash := midi_hash.strip_edges().left(8)
	if short_hash.is_empty():
		short_hash = "unknown"
	var safe_timestamp := timestamp.strip_edges() \
		.replace(":", "-").replace("/", "-").replace("\\", "-").replace(" ", "_")
	if safe_timestamp.is_empty():
		safe_timestamp = "unknown-time"
	return "replay_%s_%s_%s_%d.thmreplay" % [
		status, short_hash, safe_timestamp, nonce]


static func maybe_dump(base_dir: String, midi_hash: String, blob: PackedByteArray,
		self_check_ok: bool, env_value: String, timestamp: String, nonce: int,
		enabled: bool = true) -> String:
	if blob.is_empty() or not should_dump(self_check_ok, env_value, enabled):
		return ""
	if not PathHelper.ensure_dir_exists(base_dir):
		return ""
	var file_name := build_file_name(midi_hash, self_check_ok, timestamp, nonce)
	var path := base_dir.path_join(file_name)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_buffer(blob)
	file.close()
	return path


## 中途退出（W）局的本地回放诊断文件路径（服务器作用域 + 成绩 Id）
static func local_replay_file_path(score_id: int) -> String:
	if score_id <= 0:
		return ""
	return get_dir_path() + "replay_local_%s_%d.thmreplay" % [_local_server_key(), score_id]


static func _local_server_key() -> String:
	var server := ""
	if ServiceHub.net != null:
		server = str(ServiceHub.net.server_url)
	if server.is_empty() and ServiceHub.config != null:
		server = str(ServiceHub.config.get_string("server_address", ""))
	server = server.strip_edges()
	if server.is_empty():
		return "local"
	return server.sha256_text().left(8)


## 写入本地回放诊断文件（开启保存回放诊断时由中途退出流程调用）
static func write_local_replay(score_id: int, blob: PackedByteArray) -> String:
	if blob.is_empty() or score_id <= 0:
		return ""
	if not PathHelper.ensure_dir_exists(get_dir_path()):
		return ""
	var path := local_replay_file_path(score_id)
	if path.is_empty():
		return ""
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_buffer(blob)
	file.close()
	return path


static func has_local_replay(score_id: int) -> bool:
	var path := local_replay_file_path(score_id)
	return not path.is_empty() and FileAccess.file_exists(path)


static func read_local_replay(score_id: int) -> PackedByteArray:
	var path := local_replay_file_path(score_id)
	if path.is_empty() or not FileAccess.file_exists(path):
		return PackedByteArray()
	return FileAccess.get_file_as_bytes(path)
