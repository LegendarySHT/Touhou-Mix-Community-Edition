extends "res://tests/helpers/base_test.gd"

## 内置谱面不再复制到用户 Charts 后，迁移校验在 Charts 为空时也必须正常工作。

const ROOT := "user://test_storage_migration_builtin/"


func before_each() -> void:
	_remove_dir_recursive(ROOT)
	DirAccess.make_dir_recursive_absolute(ROOT + "Charts")


func after_each() -> void:
	_remove_dir_recursive(ROOT)


func _remove_dir_recursive(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		_remove_dir_recursive(path.path_join(d))
	DirAccess.remove_absolute(path)


func test_Charts为空但配置数据库存在_视为含迁移数据() -> void:
	assert_false(StorageManager._has_migration_data(ROOT), "只有空 Charts 目录时不应视为有迁移数据")
	var collisions := StorageManager._detect_collisions(StorageManager.normalize(ROOT))
	assert_false((collisions["merge_dirs"] as Array).has("Charts"), "空 Charts 不应列为需要合并的非空目录")

	var db := FileAccess.open(ROOT + "charts.ldb", FileAccess.WRITE)
	assert_not_null(db)
	if db != null:
		db.store_string("dummy")
		db.close()
	DirAccess.make_dir_recursive_absolute(ROOT + "Settings")
	var settings := FileAccess.open(ROOT + "Settings/settings.ini", FileAccess.WRITE)
	assert_not_null(settings)
	if settings != null:
		settings.store_string("[General]\n")
		settings.close()

	assert_true(StorageManager._has_migration_data(ROOT), "Charts 为空但数据库/配置存在时应视为有迁移数据")
