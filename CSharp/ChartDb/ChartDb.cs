using Godot;
using LiteDB;
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

/// <summary>
/// ChartDb — 谱面数据唯一数据源（LiteDB）
///
/// 替代原 .charts_scan_cache.json 缓存文件，作为所有谱面/专辑/歌曲数据的存储与查询层。
/// 所有读写经 _lock 串行（LiteDB 单写多读，但项目为简单起见统一加锁）。
///
/// 规范键 = folder_name（真正唯一，= _id）。folder_hash（folder_name.split("_")[0]）作查找别名。
/// 三套别名（json _id / file_hash / hash）经索引统一解析到 folder_name。
///
/// v3：chart 文档全字段拆平，不再存整块 data JSON —— 可搜索/排序字段直接顶层、可索引；
/// song/album 子文档保留在 chart（RebuildAlbumsSongs 重建 songdata/albumdata 聚合的唯一源）；
/// chart_runtime 独立集合权威保存用户运行时配置（_runtime 不再进 chart 文档，消除冗余）。
///
/// 直接使用 BsonDocument（不用 POCO BsonMapper），规避安卓 Mono 反射/AOT 风险。
/// LiteDB 5 约定：BsonDocument 是 Dictionary&lt;string,BsonValue&gt;，读缺失键会抛异常，统一用 TryGetValue。
/// </summary>
[GlobalClass]
public partial class ChartDb : Node
{
    public const int SchemaVersion = 4;
    private const string NameGroupDedupMigrationKey = "name_group_dedup_v2";
    private const string RuntimeKeyMigrationKey = "runtime_key_migration_v1";
    private const string RepairEmptyGroupIdsMigrationKey = "repair_empty_group_ids_v1";

    private LiteDatabase _db;
    private ILiteCollection<BsonDocument> _charts;
    private ILiteCollection<BsonDocument> _albums;
    private ILiteCollection<BsonDocument> _songs;
    private ILiteCollection<BsonDocument> _runtime;
    private ILiteCollection<BsonDocument> _meta;
    private ILiteCollection<BsonDocument> _localScores;
    private ILiteCollection<BsonDocument> _communityCounts;
    private ILiteCollection<BsonDocument> _audioFiles;

    private readonly object _lock = new();
    private bool _isOpen;
    private string _oldCachePath = "";
    private string _dbLogPath = "";

    // ========== 简繁日搜索规范化（OpenccNetLib） ==========
    // 链式 jp2t→t2s：日文新字体 → 传统 → 简体，让 简/繁/日 三种写法互搜。
    // 全部 7 个可搜索字段（谱面名/原曲名/专辑名/歌手/原曲作者/上传者/简介）都可能含日文。
    //
    // 关键约束：Opencc 静态构造函数强制从 {AppContext.BaseDirectory}/dicts/dictionary_maxlength.zstd
    // 加载默认词典（DictionaryLib.DefaultLib → FromZstd）。该文件缺失时类型初始化抛异常，
    // 且 .NET 类型初始化失败后永久不可用。因此必须先让 zstd 就位到 BaseDirectory/dicts/ 再触碰 Opencc 类型。
    // 桌面：NuGet contentFiles 已拷贝到 .NET 输出目录；安卓：需从 res:// 抽取（须主线程 FileAccess）。

    private static readonly object _normLock = new();
    private static OpenccNetLib.Opencc _normT2S;
    private static OpenccNetLib.Opencc _normJp2T;
    private static bool _normPrimaryTried;   // 规范化器初始化已尝试（幂等）
    private static string _resZstdPath = ""; // 主线程 OpenDb 解析的 res:// 编译词典绝对路径（诊断用）
    private static int _mainThreadId;        // 主线程 ManagedThreadId（安卓 FileAccess 抽取须主线程）

    /// <summary>OpenccNetLib jp2t→t2s 链漏掉的常用字修正（郷 误转 鄕 而非 乡）。</summary>
    private static readonly Dictionary<char, char> _normFix = new Dictionary<char, char>
    {
        ['郷'] = '乡',
        ['鄕'] = '乡',
        ['兎'] = '兔',
    };

    /// <summary>规范化搜索副本缓存（folder_name → [song, author]）。
    /// 启动时后台线程预热全量填充 + 首次使用时惰性补缺。</summary>
    private static readonly ConcurrentDictionary<string, string[]> _normCache = new ConcurrentDictionary<string, string[]>();

    /// <summary>规范化缓存世代号：RebuildAlbumsSongs 清缓存时递增，后台预热据此自取消。</summary>
    private static int _normCacheGen;

    /// <summary>搜索诊断日志只打一次（真机排查）。</summary>
    private static bool _searchDiagLogged;

    /// <summary>规范化器诊断累积（GD.Print 不进安卓 logcat，经 GDScript 通道输出）。</summary>
    private static string _normDiag = "";

    /// <summary>诊断累积 + 控制台打印（供 GetNormalizerDiag 输出到 logcat）。</summary>
    private static void NormLog(string s)
    {
        _normDiag += s + "\n";
        ThreadSafeLog.Print("[ChartDb][Norm] " + s);
    }

    /// <summary>返回规范化器诊断文本（暴露给 GDScript，真机排查用）。</summary>
    public string GetNormalizerDiag() => _normDiag;

    /// <summary>
    /// 打开数据库并执行 schema 迁移（一次）。
    /// dbPath / oldCachePath 均为经 ProjectSettings.globalize_path 的真实 OS 路径。
    /// </summary>
    public bool OpenDb(string dbPath, string oldCachePath)
    {
        lock (_lock)
        {
            _oldCachePath = oldCachePath ?? "";
            // 最多重试 2 次：首次打开失败若是损坏（非占用），备份主库+清理残留日志后，
            // 立即用干净库再开一次，避免「文件缺失/损坏 → 本次会话无库」导致后续空数据、无法入场
            for (int attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    var dir = System.IO.Path.GetDirectoryName(dbPath);
                    if (!string.IsNullOrEmpty(dir))
                        System.IO.Directory.CreateDirectory(dir);
                    _db = new LiteDatabase(dbPath);
                    BindCollections();
                    EnsureIndexes();

                    // schema 迁移：版本不符 → 重建 charts/albums/songs（chart_runtime 结构未变，保留避免丢配置）
                    var schemaDoc = _meta.FindById("schema");
                    int schema = schemaDoc != null ? (int)schemaDoc["version"].AsInt32 : 0;
                    if (schema != SchemaVersion)
                    {
                        ThreadSafeLog.Print($"[ChartDb] Schema v{schema} != v{SchemaVersion}, 重建集合...");
                        _db.DropCollection("charts");
                        _db.DropCollection("albums");
                        _db.DropCollection("songs");
                        BindCollections();
                        EnsureIndexes();
                        MigrateFromOldCache();
                        _meta.Delete(RuntimeKeyMigrationKey);
                        _meta.Delete(RepairEmptyGroupIdsMigrationKey);
                        _meta.Upsert(new BsonDocument { ["_id"] = "schema", ["version"] = SchemaVersion });
                    }
                    // 一次性：把旧键（file_hash/midi_id）的 chart_runtime 文档重键为 folder_name
                    if (_meta.FindById(RuntimeKeyMigrationKey) == null)
                    {
                        MigrateRuntimeKeys();
                        _meta.Upsert(new BsonDocument
                        {
                            ["_id"] = RuntimeKeyMigrationKey,
                            ["version"] = 1,
                        });
                    }
                    // 一次性：修复旧版元数据刷新写入空 album/song ID 后落入 __unknown 分组的记录
                    if (_meta.FindById(RepairEmptyGroupIdsMigrationKey) == null)
                    {
                        RepairEmptyGroupIds();
                        _meta.Upsert(new BsonDocument
                        {
                            ["_id"] = RepairEmptyGroupIdsMigrationKey,
                            ["version"] = 1,
                        });
                    }
                    // 一次性迁移：同名专辑（如旧版按名称合成 ID 与服务端真实 ID）合并到同一 album_id
                    if (_meta.FindById(NameGroupDedupMigrationKey) == null)
                    {
                        RebuildAlbumsSongs(false);
                        _meta.Upsert(new BsonDocument
                        {
                            ["_id"] = NameGroupDedupMigrationKey,
                            ["version"] = 1,
                        });
                    }
                    _isOpen = true;
                    ThreadSafeLog.Print($"[ChartDb] 已打开, charts={CountCharts()} albums={CountAlbums()} songs={CountSongs()}");
                    // 主线程解析 res:// zstd 路径；Opencc 静态构造强制从 BaseDirectory/dicts/ 加载默认词典，
                    // 因此必须在主线程先把 zstd 就位（安卓从 res:// 抽取）再触碰 Opencc 类型。
                    // 用 CallDeferred 延迟到下一帧初始化，避开启动主路径卡顿（~0.5s 一次）。
                    _mainThreadId = System.Environment.CurrentManagedThreadId;
                    try
                    {
                        _resZstdPath = ProjectSettings.GlobalizePath("res://CSharp/ChartDb/dicts/dictionary_maxlength.zstd");
                    }
                    catch (Exception ex)
                    {
                        ThreadSafeLog.PrintErr($"[ChartDb][Norm] 解析 zstd 路径失败: {ex.Message}");
                    }
                    CallDeferred(nameof(_DeferredInitNormalizer));
                    _dbLogPath = dbPath.EndsWith(".ldb", StringComparison.OrdinalIgnoreCase)
                        ? dbPath.Substring(0, dbPath.Length - 4) + "-log.ldb"
                        : dbPath + "-log.ldb";
                    return true;
                }
                catch (Exception e)
                {
                    ThreadSafeLog.PrintErr($"[ChartDb] 打开失败 (第 {attempt + 1} 次尝试): {e.Message}");
                    try
                    {
                        _db?.Dispose();
                    }
                    catch (Exception ex)
                    {
                        ThreadSafeLog.PrintErr($"[ChartDb] 关闭旧数据库连接失败: {ex.Message}");
                    }
                    _db = null;
                    // 区分「占用」与「损坏」，避免误删用户数据（chart_runtime/收藏）：
                    // - 文件被占用（另一实例/杀软，Win32 ERROR_SHARING_VIOLATION = 32）→ 保留文件，
                    //   占用是暂时的，下次启动重试即可。
                    // - 确认为损坏 → 备份后移除，尝试用干净库重开。
                    if (IsSharingViolation(e))
                    {
                        _isOpen = false;
                        return false;
                    }
                    RemoveCorruptDb(dbPath);
                    // 清理完毕后继续下一次循环重开干净库
                }
            }
            _isOpen = false;
            return false;
        }
    }

    /// <summary>
    /// 损坏库清理：备份主库，并删除伴生的 LiteDB 日志(<name>-log.ldb)。
    /// 仅删除主库会导致下次打开仍报 "page type must be collection page"（新库遇旧日志回放，页面类型不匹配）。
    /// </summary>
    private void RemoveCorruptDb(string dbPath)
    {
        try
        {
            if (System.IO.File.Exists(dbPath))
            {
                var bakPath = dbPath + ".corrupt.bak";
                if (!System.IO.File.Exists(bakPath))
                    System.IO.File.Move(dbPath, bakPath);
                else
                    System.IO.File.Delete(dbPath);
            }
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 备份损坏数据库失败: {ex.Message}");
        }
        try
        {
            var logPath = System.IO.Path.ChangeExtension(dbPath, null) + "-log.ldb";
            if (System.IO.File.Exists(logPath))
                System.IO.File.Delete(logPath);
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 删除残留日志文件失败: {ex.Message}");
        }
    }

    /// <summary>判断异常是否为「文件被占用」（Win32 ERROR_SHARING_VIOLATION = 32）。
    /// 用 HResult 0x80070020 判断，与系统语言无关（中文 Windows 上异常消息是本地化的）。
    /// LiteDB 可能抛自己的异常，故遍历 InnerException 链。</summary>
    private static bool IsSharingViolation(Exception e)
    {
        for (Exception cur = e; cur != null; cur = cur.InnerException)
        {
            if (cur.HResult == unchecked((int)0x80070020))
                return true;
        }
        return false;
    }

    public void CloseDb()
    {
        lock (_lock)
        {
            if (_db == null)
            {
                _isOpen = false;
                return;
            }
            long before = GetFileSize(_dbLogPath);
            try
            {
                _db.Checkpoint();
            }
            catch (Exception e)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 关闭时 checkpoint 失败: {e.Message}");
            }
            try
            {
                _db.Dispose();
            }
            finally
            {
                _db = null;
                _isOpen = false;
            }
            long after = GetFileSize(_dbLogPath);
            ThreadSafeLog.Print($"[ChartDb] 关闭时 checkpoint 完成, log {before} -> {after} bytes");
        }
    }

    public override void _ExitTree()
    {
        CloseDb();
    }

    /// <summary>
    /// 立即执行一次 LiteDB checkpoint：把尚未合并的事务日志写回主库。
    /// 供应用切后台时同步调用（后台主循环停摆，不能用 deferred）。
    /// </summary>
    public void Checkpoint()
    {
        lock (_lock)
        {
            if (_db == null || !_isOpen)
                return;
            long before = GetFileSize(_dbLogPath);
            try
            {
                _db.Checkpoint();
            }
            catch (Exception e)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] checkpoint 失败: {e.Message}");
                return;
            }
            long after = GetFileSize(_dbLogPath);
            if (before > 0 || after > 0)
                ThreadSafeLog.Print($"[ChartDb] checkpoint 完成, log {before} -> {after} bytes");
        }
    }

    private static long GetFileSize(string path)
    {
        try
        {
            var info = new System.IO.FileInfo(path);
            return info.Exists ? info.Length : 0;
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 读取日志文件大小失败: {path}: {ex.Message}");
            return 0;
        }
    }

    public bool IsOpen() => _isOpen && _db != null;

    // ========== 存储位置迁移：两库合并 ==========

    /// <summary>
    /// 迁移合并只处理用户数据集合。charts/albums/songs 是磁盘扫描的投影、audio_files 的 _id
    /// 是文件绝对路径，迁移后的全量扫描会整体重建它们 —— 合并进来只会得到幽灵条目与
    /// 指向旧根的失效路径。meta 也不合并：schema 等键必须由目标库自己说了算。
    /// </summary>
    private static readonly string[] MergeCollections = { "chart_runtime", "local_scores", "community_counts" };

    /// <summary>
    /// 存储位置迁移：把 sourceDbPath 里「目标库没有的记录」补进 targetDbPath。
    /// 目标侧优先 —— 同一 _id 已存在于目标库时保持目标记录不变（成绩/播放次数/单曲配置）。
    /// 两个库都必须处于关闭状态（迁移流程中已 CloseDb）；源库以读写方式打开，
    /// 以便回放它自己的 -log.ldb 日志，避免读到未提交的旧页面。
    /// 返回 { ok: bool, added: {集合名: 补入条数}, error: String }
    /// </summary>
    public Godot.Collections.Dictionary MergeStorageDatabases(string targetDbPath, string sourceDbPath)
    {
        var result = new Godot.Collections.Dictionary
        {
            ["ok"] = false,
            ["added"] = new Godot.Collections.Dictionary(),
            ["error"] = "",
        };
        lock (_lock)
        {
            if (IsOpen())
            {
                result["error"] = "目标数据库仍处于打开状态";
                return result;
            }
            if (!System.IO.File.Exists(targetDbPath))
            {
                result["error"] = "目标数据库不存在";
                return result;
            }
            if (!System.IO.File.Exists(sourceDbPath))
            {
                result["ok"] = true; // 当前根没有库，无需合并
                return result;
            }

            LiteDatabase target = null, source = null;
            try
            {
                // 目标库打不开 = 致命：目标就是玩家要保留的那一侧
                try
                {
                    target = new LiteDatabase(targetDbPath);
                }
                catch (Exception e)
                {
                    result["error"] = e.Message;
                    ThreadSafeLog.PrintErr($"[ChartDb] 合并中止，无法打开目标数据库: {e.Message}");
                    return result;
                }
                // 源库打不开（损坏/被占用）= 放弃合并但继续迁移：目标侧记录仍完整，
                // 少搬一部分旧记录好过整次迁移失败
                try
                {
                    source = new LiteDatabase(sourceDbPath);
                }
                catch (Exception e)
                {
                    ThreadSafeLog.PrintErr($"[ChartDb] 跳过合并，无法打开源数据库: {e.Message}");
                    result["ok"] = true;
                    return result;
                }

                var added = (Godot.Collections.Dictionary)result["added"];
                target.BeginTrans();
                try
                {
                    foreach (var name in MergeCollections)
                    {
                        var src = source.GetCollection<BsonDocument>(name);
                        var dst = target.GetCollection<BsonDocument>(name);
                        int n = 0;
                        foreach (var doc in src.FindAll())
                        {
                            if (!doc.TryGetValue("_id", out var id) || id.IsNull) continue;
                            if (dst.FindById(id) != null) continue;
                            dst.Insert(doc);
                            n++;
                        }
                        added[name] = n;
                    }
                    target.Commit();
                }
                catch (Exception transactionException)
                {
                    try
                    {
                        target.Rollback();
                    }
                    catch (Exception rollbackException)
                    {
                        ThreadSafeLog.PrintErr($"[ChartDb] 回滚合并事务失败: {rollbackException.Message} (原异常: {transactionException.Message})");
                    }
                    throw;
                }
                result["ok"] = true;
                ThreadSafeLog.Print($"[ChartDb] 已合并存储数据库: {sourceDbPath}");
            }
            catch (Exception e)
            {
                result["error"] = e.Message;
                ThreadSafeLog.PrintErr($"[ChartDb] 合并存储数据库失败: {e.Message}");
            }
            finally
            {
                try
                {
                    source?.Dispose();
                }
                catch (Exception ex)
                {
                    ThreadSafeLog.PrintErr($"[ChartDb] 释放源数据库对象失败: {ex.Message}");
                }
                try
                {
                    target?.Dispose();
                }
                catch (Exception ex)
                {
                    ThreadSafeLog.PrintErr($"[ChartDb] 释放目标数据库对象失败: {ex.Message}");
                }
            }
        }
        return result;
    }

    public long CountCharts() => _charts.Count();
    public long CountByStatus(string status) => _charts.Count(Query.EQ("status", status));
    public long CountAlbums() => _albums.Count();
    public long CountSongs() => _songs.Count();

    // ========== 缓存层（替代 .charts_scan_cache.json 读写） ==========

    /// <summary>
    /// 返回 { folder_name: metadata_dict }，形状与旧缓存一致。
    /// v3 起为轻量投影：不含 data 大块（只含路径/mtime/扁平化 id 字段），
    /// 使 _build_charts_index_from_data / _validate_charts_cache_worker 无需改动且不再物化整块 JSON。
    /// </summary>
    public Godot.Collections.Dictionary LoadChartsCache()
    {
        var result = new Godot.Collections.Dictionary();
        if (!IsOpen()) return result;
        lock (_lock)
        {
            foreach (var d in _charts.FindAll().ToList())
            {
                var md = DocToMetadataDict(d);
                if (md != null && md.Count > 0)
                    result[BsonConvert.GetStr(d, "folder_name")] = md;
            }
        }
        return result;
    }

    /// <summary>
    /// 批量 upsert（全量扫描 / 后台校验合并结果）。
    /// chartsData: { folder_name: metadata_dict }。
    /// 只处理带 _is_full 标记的条目（扫描结果）；轻量投影条目（无标记）跳过，避免覆盖 DB 已拆平数据。
    /// 顺带从 _seed_runtime 为从未配置的 chart 播种 chart_runtime（磁盘 JSON 仅兜底，DB 权威）。
    /// </summary>
    public void SaveChartsCache(Godot.Collections.Dictionary chartsData)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            // 记录本次写入里「原本不存在」的谱面：只有全部是新增时才走增量聚合维护，
            // 覆盖写 / 孤儿归组 / 大批量（全量扫描）仍然整表重建
            var added = new List<BsonDocument>();
            var overwritten = 0;
            // 批量写入前取一次 chart_runtime 现有主键集合，避免事务内逐条 Exists 做 N+1 查询
            var runtimeKeys = new HashSet<string>();
            foreach (var rtDoc in _runtime.Find(Query.All("_id")))
            {
                if (rtDoc.TryGetValue("_id", out var idVal) && idVal.IsString)
                    runtimeKeys.Add(idVal.AsString);
            }
            _db.BeginTrans();
            try
            {
                foreach (var key in chartsData.Keys)
                {
                    var md = chartsData[key];
                    if (md.VariantType != Godot.Variant.Type.Dictionary) continue;
                    var mdDict = md.AsGodotDictionary();
                    if (!mdDict.ContainsKey("_is_full")) continue; // 轻量投影跳过
                    var doc = MetadataDictToDoc(mdDict);
                    if (doc == null) continue;

                    // 播种 chart_runtime（仅当该 chart 从未有配置；键 = folder_name）
                    var chartKey = ComputeChartKey(doc);
                    if (!string.IsNullOrEmpty(chartKey) && !runtimeKeys.Contains(chartKey))
                    {
                        if (doc.TryGetValue("_seed_runtime", out var rtV) && rtV.IsDocument)
                        {
                            var rt = rtV.AsDocument;
                            rt["_id"] = chartKey;
                            _runtime.Upsert(rt);
                            runtimeKeys.Add(chartKey);
                            _runtimeRevision++;
                        }
                    }
                    // 防御：清残留旧 data 大块（迁移期旧缓存）与临时标记/播种字段
                    doc.Remove("data");
                    doc.Remove("_seed_runtime");
                    doc.Remove("_is_full");
                    var folderId = doc["_id"].AsString;
                    if (_charts.FindById(folderId) != null) overwritten++;
                    else added.Add(doc);
                    _charts.Upsert(doc);
                }
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 批量写入谱面事务失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
            if (added.Count > 0 && added.Count <= 4 && overwritten == 0 && CanAppendAggregates(added))
                AppendAggregates(added);
            else
                RebuildAlbumsSongs(added.Count + overwritten > 32);
        }
        // 写入路径可能带进新的 coverHash→封面路径对应关系（下载落盘 / 导入），
        // 作废一次中央封面记忆，避免与旧解析结果错配
        InvalidateCentralCoverMemo();
    }

    /// <summary>
    /// 批量更新封面路径（切换「封面保存位置」时使用，不触发聚合重算）。
    /// fields: { folder_name: new_cover_path }
    /// </summary>
    public void UpdateChartCoverPathsBatch(Godot.Collections.Dictionary paths)
    {
        if (!IsOpen() || paths == null || paths.Count == 0) return;
        lock (_lock)
        {
            _db.BeginTrans();
            try
            {
                foreach (var keyVariant in paths.Keys)
                {
                    var key = keyVariant.AsString();
                    var folderName = LookupChartKey(key);
                    if (string.IsNullOrEmpty(folderName)) continue;
                    var doc = _charts.FindById(folderName);
                    if (doc == null) continue;
                    var value = paths[keyVariant].AsString();
                    if (BsonConvert.GetStr(doc, "cover_path") == value) continue;
                    doc["cover_path"] = value;
                    _charts.Update(doc);
                }
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 批量更新封面路径失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
        }
        InvalidateCentralCoverMemo();
    }

    /// <summary>
    /// 在线刷新后写回本地谱面统计（下载数 / 游玩数 / 赞数 / 踩数 / 平均准度）。
    /// 只更新统计字段，不重算 albums/songs 聚合；返回 true 表示有字段变化。
    /// </summary>
    public bool UpdateChartStats(string key, long downloadCount, long playCount, long likeCount,
        long dislikeCount, double avgAccuracy, long jsonMtime = 0)
    {
        if (!IsOpen() || string.IsNullOrEmpty(key)) return false;
        lock (_lock)
        {
            var folderName = LookupChartKey(key);
            if (string.IsNullOrEmpty(folderName)) return false;
            var doc = _charts.FindById(folderName);
            if (doc == null) return false;

            bool changed = false;
            long download = Math.Max(0, downloadCount);
            if (BsonConvert.GetLong(doc, "download_count") != download)
            {
                doc["download_count"] = download;
                changed = true;
            }
            long plays = Math.Max(0, playCount);
            if (BsonConvert.GetLong(doc, "trial_count") != plays)
            {
                doc["trial_count"] = plays;
                changed = true;
            }
            long likes = Math.Max(0, likeCount);
            if (BsonConvert.GetLong(doc, "up_count") != likes)
            {
                doc["up_count"] = likes;
                changed = true;
            }
            long dislikes = Math.Max(0, dislikeCount);
            if (BsonConvert.GetLong(doc, "down_count") != dislikes)
            {
                doc["down_count"] = dislikes;
                changed = true;
            }
            double accuracy = Math.Clamp(avgAccuracy, 0.0, 1.0);
            if (Math.Abs(BsonConvert.GetDouble(doc, "avg_accuracy") - accuracy) > 1e-9)
            {
                doc["avg_accuracy"] = accuracy;
                changed = true;
            }
            if (!changed) return false;
            if (jsonMtime > 0) doc["_json_mtime"] = jsonMtime;
            _charts.Update(doc);
            return true;
        }
    }

    /// <summary>
    /// 在线刷新后写回本地谱面的元数据与统计字段（名称/简介/作者/上传者/歌曲/专辑/封面哈希/日期/统计等）。
    /// 只更新 fields 中实际出现的键，字段无变化时不写库；分组相关字段变化时才重建 albums/songs 聚合。
    /// 返回 {changed, aggregates_changed}。
    /// </summary>
    public Godot.Collections.Dictionary UpdateChartInfo(string key, Godot.Collections.Dictionary fields, long jsonMtime = 0)
    {
        var result = new Godot.Collections.Dictionary
        {
            { "changed", false },
            { "aggregates_changed", false },
        };
        if (!IsOpen() || string.IsNullOrEmpty(key) || fields == null || fields.Count == 0) return result;
        lock (_lock)
        {
            var folderName = LookupChartKey(key);
            if (string.IsNullOrEmpty(folderName)) return result;
            var doc = _charts.FindById(folderName);
            if (doc == null) return result;

            bool changed = false;
            bool aggregatesChanged = false;
            bool aggregateFieldsChanged = false;
            var prevSongId = BsonConvert.GetStr(doc, "song_id");
            var prevSongName = BsonConvert.GetStr(doc, "song_name");
            var prevAlbumId = BsonConvert.GetStr(doc, "album_id");
            var prevAlbumName = BsonConvert.GetStr(doc, "album_name");

            foreach (var field in new[]
            {
                "name", "description", "status", "artist_name", "artist_url",
                "uploader_name", "uploader_id", "uploader_avatar_url", "author_name",
                "coverHash", "coverUrl", "uploaded_date", "approved_date",
                "path", "json_path", "audio_path", "cover_path",
            })
            {
                if (!fields.ContainsKey(field)) continue;
                var variant = fields[field];
                if (variant.VariantType == Variant.Type.Nil) continue;
                var newValue = variant.AsString();
                if (BsonConvert.GetStr(doc, field) == newValue) continue;
                doc[field] = newValue;
                changed = true;
                if (field == "uploaded_date" || field == "coverHash") aggregatesChanged = true;
            }

            foreach (var field in new[] { "trial_count", "download_count", "up_count", "down_count" })
            {
                if (!fields.ContainsKey(field)) continue;
                var variant = fields[field];
                if (variant.VariantType == Variant.Type.Nil) continue;
                long newValue;
                if (variant.VariantType == Variant.Type.Int) newValue = variant.AsInt64();
                else if (variant.VariantType == Variant.Type.Float) newValue = (long)Math.Round(variant.AsDouble());
                else continue;
                newValue = Math.Max(0, newValue);
                if (BsonConvert.GetLong(doc, field) == newValue) continue;
                doc[field] = newValue;
                changed = true;
            }

            if (fields.ContainsKey("avg_accuracy") && fields["avg_accuracy"].VariantType != Variant.Type.Nil)
            {
                var accuracy = Math.Clamp(fields["avg_accuracy"].AsDouble(), 0.0, 1.0);
                if (Math.Abs(BsonConvert.GetDouble(doc, "avg_accuracy") - accuracy) > 1e-9)
                {
                    doc["avg_accuracy"] = accuracy;
                    changed = true;
                }
            }

            if (fields.ContainsKey("song") && fields["song"].VariantType == Variant.Type.Dictionary)
            {
                var newSong = BsonConvert.VariantToBson(fields["song"]) as BsonDocument;
                if (newSong != null)
                {
                    BsonDocument oldSong = doc.TryGetValue("song", out var sv) && sv.IsDocument ? sv.AsDocument : null;
                    if (SongDocDiffers(oldSong, newSong))
                    {
                        doc["song"] = newSong;
                        changed = true;
                        if (SongAggregateDiffers(oldSong, newSong))
                            aggregateFieldsChanged = true;
                    }
                }
            }

            if (fields.ContainsKey("album") && fields["album"].VariantType == Variant.Type.Dictionary)
            {
                var newAlbum = BsonConvert.VariantToBson(fields["album"]) as BsonDocument;
                if (newAlbum != null)
                {
                    BsonDocument oldAlbum = doc.TryGetValue("album", out var av) && av.IsDocument ? av.AsDocument : null;
                    if (AlbumDocDiffers(oldAlbum, newAlbum))
                    {
                        doc["album"] = newAlbum;
                        changed = true;
                        aggregateFieldsChanged = true;
                    }
                }
            }

            if (fields.ContainsKey("track_presets") && fields["track_presets"].VariantType == Variant.Type.Array)
            {
                var newPresets = BsonConvert.VariantToBson(fields["track_presets"]);
                if (!doc.TryGetValue("track_presets", out var oldPresets) || !BsonDeepEquals(oldPresets, newPresets))
                {
                    doc["track_presets"] = newPresets;
                    changed = true;
                }
            }

            if (!changed) return result;

            FlattenDoc(doc);
            var newSongId = BsonConvert.GetStr(doc, "song_id");
            var newSongName = BsonConvert.GetStr(doc, "song_name");
            var newAlbumId = BsonConvert.GetStr(doc, "album_id");
            var newAlbumName = BsonConvert.GetStr(doc, "album_name");
            var groupingChanged = newSongId != prevSongId || newAlbumId != prevAlbumId;
            var orphanChanged = IsOrphanChart(prevAlbumId, prevSongId) || IsOrphanChart(newAlbumId, newSongId);
            var nameChanged = newSongName != prevSongName || newAlbumName != prevAlbumName;
            if (jsonMtime > 0) doc["_json_mtime"] = jsonMtime;
            _charts.Update(doc);
            _normCache.TryRemove(folderName, out _);
            if (groupingChanged || orphanChanged)
            {
                RebuildAlbumsSongs();
                aggregatesChanged = true;
            }
            else if (aggregateFieldsChanged || nameChanged)
            {
                if (TryUpdateAggregateDocs(doc, out var aggregateDocsChanged))
                    aggregatesChanged = aggregateDocsChanged;
                else
                {
                    RebuildAlbumsSongs();
                    aggregatesChanged = true;
                }
            }
            result["aggregates_changed"] = aggregatesChanged;
            result["changed"] = true;
            return result;
        }
    }

    private static bool SongDocDiffers(BsonDocument oldSong, BsonDocument newSong)
    {
        foreach (var key in new[] { "_id", "name", "nameEn", "description", "author" })
        {
            if (BsonConvert.GetStr(oldSong, key) != BsonConvert.GetStr(newSong, key)) return true;
        }
        return BsonConvert.GetLong(oldSong, "track") != BsonConvert.GetLong(newSong, "track");
    }

    private static bool BsonDeepEquals(BsonValue a, BsonValue b)
    {
        if (a == null || b == null) return a == null && b == null;
        if (a.IsArray && b.IsArray)
        {
            var arrA = a.AsArray;
            var arrB = b.AsArray;
            if (arrA.Count != arrB.Count) return false;
            for (var i = 0; i < arrA.Count; i++)
                if (!BsonDeepEquals(arrA[i], arrB[i])) return false;
            return true;
        }
        if (a.IsDocument && b.IsDocument)
        {
            var docA = a.AsDocument;
            var docB = b.AsDocument;
            if (docA.Count != docB.Count) return false;
            foreach (var kv in docA)
            {
                if (!docB.TryGetValue(kv.Key, out var other)) return false;
                if (!BsonDeepEquals(kv.Value, other)) return false;
            }
            return true;
        }
        var numA = a.IsInt32 || a.IsInt64 || a.IsDouble || a.IsDecimal;
        var numB = b.IsInt32 || b.IsInt64 || b.IsDouble || b.IsDecimal;
        if (numA && numB) return Convert.ToDouble(a.RawValue) == Convert.ToDouble(b.RawValue);
        if (a.IsString && b.IsString) return a.AsString == b.AsString;
        if (a.IsBoolean && b.IsBoolean) return a.AsBoolean == b.AsBoolean;
        if (a.IsNull && b.IsNull) return true;
        return false;
    }

    /// <summary>
    /// song 聚合文档只保存元数据字段（不保存 author）；author 变更只需更新谱面本身，不触发聚合刷新。
    /// </summary>
    private static bool SongAggregateDiffers(BsonDocument oldSong, BsonDocument newSong)
    {
        foreach (var key in new[] { "_id", "name", "nameEn", "description" })
        {
            if (BsonConvert.GetStr(oldSong, key) != BsonConvert.GetStr(newSong, key)) return true;
        }
        return BsonConvert.GetLong(oldSong, "track") != BsonConvert.GetLong(newSong, "track");
    }

    /// <summary>
    /// 单条谱面元数据变化且分组键未变时，只更新受影响 album/song 聚合文档的字段，避免全库重建。
    /// 返回 false 表示聚合文档缺失，需要调用方回退整表重建。
    /// </summary>
    private bool TryUpdateAggregateDocs(BsonDocument doc, out bool changed)
    {
        changed = false;
        var albumId = BsonConvert.GetStr(doc, "album_id");
        if (!string.IsNullOrEmpty(albumId))
        {
            var album = _albums.FindById(albumId);
            if (album == null) return false;
            if (doc.TryGetValue("album", out var adV) && adV.IsDocument)
            {
                var ab = adV.AsDocument;
                var albumChanged = false;
                foreach (var key in new[] { "name", "abbr", "date", "description", "coverHash" })
                {
                    var value = BsonConvert.GetStr(ab, key);
                    if (BsonConvert.GetStr(album, key) == value) continue;
                    album[key] = value;
                    albumChanged = true;
                }
                if (albumChanged)
                {
                    _albums.Update(album);
                    changed = true;
                }
            }
        }
        var songId = BsonConvert.GetStr(doc, "song_id");
        if (!string.IsNullOrEmpty(songId))
        {
            var song = _songs.FindById(songId);
            if (song == null) return false;
            if (doc.TryGetValue("song", out var sdV) && sdV.IsDocument)
            {
                var sb = sdV.AsDocument;
                var songChanged = false;
                var name = BsonConvert.GetStr(sb, "name");
                if (BsonConvert.GetStr(song, "name") != name) { song["name"] = name; songChanged = true; }
                var nameEn = BsonConvert.GetStr(sb, "nameEn");
                if (BsonConvert.GetStr(song, "nameEn") != nameEn) { song["nameEn"] = nameEn; songChanged = true; }
                var description = BsonConvert.GetStr(sb, "description");
                if (BsonConvert.GetStr(song, "description") != description) { song["description"] = description; songChanged = true; }
                var track = BsonConvert.GetLong(sb, "track");
                if (BsonConvert.GetLong(song, "track") != track) { song["track"] = track; songChanged = true; }
                if (songChanged)
                {
                    _songs.Update(song);
                    changed = true;
                }
            }
        }
        return true;
    }

    private static bool AlbumDocDiffers(BsonDocument oldAlbum, BsonDocument newAlbum)
    {
        foreach (var key in new[] { "_id", "name", "abbr", "date", "description", "coverHash" })
        {
            if (BsonConvert.GetStr(oldAlbum, key) != BsonConvert.GetStr(newAlbum, key)) return true;
        }
        return false;
    }

    /// <summary>
    /// 增量维护 albums/songs 聚合（只更新受影响的那一两个文档）。
    /// 场景：下载落盘 / 单文件导入——每次新增都整表重建是 O(全库)，批量下载时逐首累积成卡顿。
    /// 前提由调用方保证：全部是新谱面、且都不是孤儿（孤儿要走整表重建来归组）。
    /// </summary>
    private bool CanAppendAggregates(List<BsonDocument> docs)
    {
        var batchAlbumIdsByName = new Dictionary<string, string>(StringComparer.Ordinal);
        var batchSongIdsByKey = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var doc in docs)
        {
            var albumId = BsonConvert.GetStr(doc, "album_id");
            var songId = BsonConvert.GetStr(doc, "song_id");
            if (IsOrphanChart(albumId, songId)) return false;
            if (!doc.ContainsKey("_id")) return false;
            var albumName = GetAlbumName(doc);
            if (!string.IsNullOrEmpty(albumName))
            {
                if (batchAlbumIdsByName.TryGetValue(albumName, out var batchAlbumId) && batchAlbumId != albumId)
                    return false;
                batchAlbumIdsByName[albumName] = albumId;
                // 已存在同名但不同 ID 的专辑 → 需要整表重建以合并
                if (_charts.FindOne(Query.And(
                        Query.EQ("album_name", albumName), Query.Not("album_id", albumId))) != null)
                    return false;
            }
            var songName = GetSongName(doc);
            if (!string.IsNullOrEmpty(songName))
            {
                var key = AlbumSongKey(albumId, songName);
                if (batchSongIdsByKey.TryGetValue(key, out var batchSongId) && batchSongId != songId)
                    return false;
                batchSongIdsByKey[key] = songId;
                // 同一专辑内同名歌曲不同 ID → 需要整表重建以合并（不同专辑的同名曲各自保留）
                if (_charts.FindOne(Query.And(
                        Query.EQ("album_id", albumId),
                        Query.EQ("song_name", songName),
                        Query.Not("song_id", songId))) != null)
                    return false;
            }
        }
        return true;
    }

    private void AppendAggregates(List<BsonDocument> docs)
    {
        _db.BeginTrans();
        try
        {
            foreach (var doc in docs)
            {
                var albumId = BsonConvert.GetStr(doc, "album_id");
                var songId = BsonConvert.GetStr(doc, "song_id");
                var folderId = doc["_id"].AsString;

                // ── album：计数 +1、补 song_ids、刷新最早上传时间（字段口径与整表重建一致）
                var album = _albums.FindById(albumId);
                if (album == null)
                {
                    album = new BsonDocument
                    {
                        ["_id"] = albumId, ["song_ids"] = new BsonArray(),
                        ["total_midi_count"] = (long)0, ["earliest_uploaded_date"] = ""
                    };
                    if (doc.TryGetValue("album", out var albumV) && albumV.IsDocument)
                    {
                        var ab = albumV.AsDocument;
                        album["name"] = BsonConvert.GetStr(ab, "name");
                        album["abbr"] = BsonConvert.GetStr(ab, "abbr");
                        album["date"] = BsonConvert.GetStr(ab, "date");
                        album["description"] = BsonConvert.GetStr(ab, "description");
                        album["coverHash"] = BsonConvert.GetStr(ab, "coverHash");
                    }
                }
                var albumSongs = album.TryGetValue("song_ids", out var sv) && sv.IsArray ? sv.AsArray : new BsonArray();
                album["song_ids"] = albumSongs;
                album["total_midi_count"] = BsonConvert.GetLong(album, "total_midi_count") + 1;
                bool hasSong = false;
                foreach (var x in albumSongs)
                    if (x.IsString && x.AsString == songId) { hasSong = true; break; }
                if (!hasSong) albumSongs.Add(songId);
                var uploadedDate = BsonConvert.GetStr(doc, "uploaded_date");
                if (!string.IsNullOrEmpty(uploadedDate))
                {
                    var earliest = BsonConvert.GetStr(album, "earliest_uploaded_date");
                    if (string.IsNullOrEmpty(earliest) || string.CompareOrdinal(uploadedDate, earliest) < 0)
                        album["earliest_uploaded_date"] = uploadedDate;
                }
                _albums.Upsert(album);

                // ── song：补 midi_ids
                var song = _songs.FindById(songId);
                if (song == null)
                {
                    song = new BsonDocument
                    {
                        ["_id"] = songId, ["album_id"] = albumId, ["albumId"] = albumId,
                        ["midi_ids"] = new BsonArray(), ["name"] = "", ["nameEn"] = "",
                        ["track"] = (long)0, ["description"] = ""
                    };
                    if (doc.TryGetValue("song", out var songV) && songV.IsDocument)
                    {
                        var sb = songV.AsDocument;
                        song["name"] = BsonConvert.GetStr(sb, "name");
                        song["nameEn"] = BsonConvert.GetStr(sb, "nameEn");
                        song["track"] = BsonConvert.GetLong(sb, "track");
                        song["description"] = BsonConvert.GetStr(sb, "description");
                    }
                }
                var midiIds = song.TryGetValue("midi_ids", out var mv) && mv.IsArray ? mv.AsArray : new BsonArray();
                song["midi_ids"] = midiIds;
                bool hasMidi = false;
                foreach (var x in midiIds)
                    if (x.IsString && x.AsString == folderId) { hasMidi = true; break; }
                if (!hasMidi) midiIds.Add(folderId);
                _songs.Upsert(song);
            }
            _db.Commit();
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 增量写入聚合事务失败: {ex.Message}");
            _db.Rollback();
            throw;
        }
        // 规范化缓存是惰性补缺的：整体作废即可，不必在这里全量重算
        _normCache.Clear();
        System.Threading.Interlocked.Increment(ref _normCacheGen);
    }

    /// <summary>
    /// 删除单张谱面（chart + runtime + 重算聚合）。
    /// key: 任意别名（folder_name / folder_hash / json _id / file_hash / hash）。
    /// </summary>
    public void RemoveChart(string key)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            var folderName = LookupChartKey(key);
            if (string.IsNullOrEmpty(folderName)) return;
            var doc = _charts.FindById(folderName);
            if (doc != null)
            {
                var chartKey = ComputeChartKey(doc);
                if (!string.IsNullOrEmpty(chartKey))
                {
                    _runtime.Delete(chartKey);
                    _runtimeRevision++;
                }
            }
            _charts.Delete(folderName);
            RebuildAlbumsSongs();
        }
        // 谱面目录已由调用方删掉，中央封面记忆理论上只含 res:// 内容寻址路径（不受影响），
        // 但删除后重下可能换掉 coverHash→路径的对应关系，作废一次最省心
        InvalidateCentralCoverMemo();
    }

    public void RemoveCharts(Godot.Collections.Array keys)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            // 逐条 Delete 各自刷一次盘（LiteDB 完全持久化），几百首就是几百次 fsync；
            // 包进一个事务只提交一次。聚合表重建必须放在事务外（里面会 Drop/Create 集合）
            _db.BeginTrans();
            try
            {
                foreach (var k in keys)
                {
                    var key = k.AsString();
                    if (string.IsNullOrEmpty(key)) continue;
                    var folderName = LookupChartKey(key);
                    if (string.IsNullOrEmpty(folderName)) continue;
                    var doc = _charts.FindById(folderName);
                    if (doc != null)
                    {
                        var chartKey = ComputeChartKey(doc);
                        if (!string.IsNullOrEmpty(chartKey))
                        {
                            _runtime.Delete(chartKey);
                            _runtimeRevision++;
                        }
                    }
                    _charts.Delete(folderName);
                }
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 批量删除谱面事务失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
            RebuildAlbumsSongs();
        }
        InvalidateCentralCoverMemo();
    }

    // ========== 查询（返回规范 folder_name） ==========

    public Godot.Collections.Array<string> GetAllChartKeys()
    {
        if (!IsOpen()) return new Godot.Collections.Array<string>();
        lock (_lock)
        {
            return new Godot.Collections.Array<string>(_charts.FindAll().Select(d => d["_id"].AsString).ToArray());
        }
    }

    /// <summary>
    /// 全部谱面主键（纯托管数组，**不产生任何 Godot 对象**），任意线程可调用。
    /// 供 MidiCore.Prune 在后台/主线程都能走同一条纯托管路径。
    /// </summary>
    internal string[] GetAllChartKeysPlain()
    {
        if (!IsOpen()) return System.Array.Empty<string>();
        lock (_lock)
        {
            return _charts.FindAll().Select(d => d["_id"].AsString).ToArray();
        }
    }

    /// <summary>
    /// 返回所有谱面的 (folder_name -> "album_id|song_id") 结构快照，
    /// 用于扫描前后对比 album / song 归属是否变化。
    /// 返回 Dictionary：key=folder_name, value="album_id|song_id"（空值字段占位 ""）。
    /// </summary>
    public Godot.Collections.Dictionary GetStructureSnapshot()
    {
        var dict = new Godot.Collections.Dictionary();
        if (!IsOpen()) return dict;
        lock (_lock)
        {
            foreach (var d in _charts.FindAll())
            {
                var fn = BsonConvert.GetStr(d, "_id");
                if (fn.Length == 0) continue;
                var aid = BsonConvert.GetStr(d, "album_id");
                var sid = BsonConvert.GetStr(d, "song_id");
                dict[fn] = string.Concat(aid, "|", sid);
            }
        }
        return dict;
    }

    public Godot.Collections.Array<string> GetChartsByStatus(string status)
    {
        if (!IsOpen()) return new Godot.Collections.Array<string>();
        lock (_lock)
        {
            return new Godot.Collections.Array<string>(_charts.Find(Query.EQ("status", status)).Select(d => d["_id"].AsString).ToArray());
        }
    }

    /// <summary>
    /// 统一别名解析漏斗：依序探测 _id(folder_name) → folder_hash → midi_id → file_hash → hash。
    /// 返回规范主键（folder_name），未命中返回 ""。
    /// </summary>
    public string LookupChartKey(string key)
    {
        if (!IsOpen() || string.IsNullOrEmpty(key)) return "";
        lock (_lock)
        {
            var doc = _charts.FindOne(Query.EQ("_id", key));
            if (doc != null) return doc["_id"].AsString;
            doc = _charts.FindOne(Query.EQ("folder_hash", key));
            if (doc != null) return doc["_id"].AsString;
            doc = _charts.FindOne(Query.EQ("midi_id", key));
            if (doc != null) return doc["_id"].AsString;
            doc = _charts.FindOne(Query.EQ("file_hash", key));
            if (doc != null) return doc["_id"].AsString;
            doc = _charts.FindOne(Query.EQ("hash", key));
            if (doc != null) return doc["_id"].AsString;
            return "";
        }
    }

    public bool ChartExists(string key) => !string.IsNullOrEmpty(LookupChartKey(key));

    // ========== 路径/封面 ==========

    public string GetFolderPath(string key)
    {
        var doc = FindDoc(key);
        return doc == null ? "" : BsonConvert.GetStr(doc, "path");
    }

    public string GetJsonPath(string key)
    {
        var doc = FindDoc(key);
        return doc == null ? "" : BsonConvert.GetStr(doc, "json_path");
    }

    public string GetAudioPath(string key)
    {
        var doc = FindDoc(key);
        return doc == null ? "" : BsonConvert.GetStr(doc, "audio_path");
    }

    /// <summary>中央封面目录：封面按 {coverHash}.{ext} 存于 res://，导入后为压缩纹理。</summary>
    private const string CentralCoverDir = "res://Resources/Covers/";
    /// <summary>中央封面的扩展名候选（coverHash 本身不带扩展名）。</summary>
    private static readonly string[] CentralCoverExts = { "jpg", "jpeg", "png", "webp" };
    /// <summary>
    /// coverHash → **中央封面**路径（res://Resources/Covers/{hash}.{ext}），避免滚动时反复做存在性检查。
    /// ⚠️ 只记忆中央命中，**不记忆 fallback**（谱面自带的 user:// 曲包内 cover_path）：
    /// fallback 是「磁盘上这一份谱面目录」的路径，删除后重下 / 重新索引到新目录时会变，
    /// 而这份记忆没有任何可靠的失效点（删除走 LiteDB 的 _charts.Delete，不经过任何会碰它的路径）。
    /// 记忆 fallback 的后果（2026-12-07 实测）：同一 coverHash 换目录后，GetCoverPath 在整个
    /// 会话里一直返回已删除的旧路径，卡片恒显示默认封面，重启游戏才恢复。
    /// 中央封面是内容寻址的 res:// 只读资源，路径由 coverHash 唯一确定，记忆它才是安全的。
    /// </summary>
    private readonly ConcurrentDictionary<string, string> _centralCoverMemo = new();

    public string GetCoverPath(string key)
    {
        var doc = FindDoc(key);
        return doc == null ? "" : PreferCentralCover(doc, BsonConvert.GetStr(doc, "cover_path"));
    }

    /// <summary>
    /// 优先返回中央封面目录里的已导入压缩纹理（res://Resources/Covers/{coverHash}.{ext}）：
    /// 免运行时解码、显存更小；中央不存在时回退谱面自带的 cover_path（user:// 曲包内 cover.jpg）。
    /// </summary>
    private string PreferCentralCover(BsonDocument chart, string fallback)
    {
        var hash = BsonConvert.GetStr(chart, "coverHash");
        if (string.IsNullOrEmpty(hash)) return fallback;
        if (_centralCoverMemo.TryGetValue(hash, out var cached)) return cached;
        string found = null;
        foreach (var ext in CentralCoverExts)
        {
            var p = CentralCoverDir + hash + "." + ext;
            if (ResourceLoader.Exists(p)) { found = p; break; }
        }
        // 只有中央命中才写记忆；未命中直接返回 fallback，下次照样重新判断
        // （未命中时 fallback 可能是 user:// 曲包内路径，会随删除/重下改变，不可记忆）
        if (found == null) return fallback;
        _centralCoverMemo[hash] = found;
        return found;
    }

    /// <summary>
    /// 作废中央封面记忆。当前实现只记忆内容寻址的 res:// 路径（见 _centralCoverMemo），
    /// 正常路径下无需失效；此方法供「中央封面目录被重建 / 换存储根 / 手动改动」等
    /// 外部场景显式调用，避免以后有人把 fallback 记忆加回来时又变成永久陈旧路径。
    /// </summary>
    public void InvalidateCentralCoverMemo()
    {
        _centralCoverMemo.Clear();
    }

    /// <summary>
    /// 标记"当前线程是后台换曲线程"（由后台线程自己在启动时置位）。
    /// 目的：该线程的**只读**查询不取 <c>_lock</c> —— LiteDB 自身线程安全，而这把锁的持有者
    /// 可能正是被系统挂起的主线程，取锁会让后台陪冻（真机熄屏深后台实测到 192 秒级停摆）。
    /// </summary>

    // [已退场] 后台换曲线程不再存在，此标记恒为 false（保留仅为兼容既有分支，无行为影响）


    /// <summary>
    /// 读谱面元数据的单个字符串字段（纯 C#，不产生任何 Godot 对象）。
    /// 供后台换曲线程取 _id / file_hash / hash / song_name / album_name 等，
    /// 避免走 GetChartJson 构建 Godot Dictionary 而阻塞在冻结的主线程锁上。
    /// </summary>
    public string GetChartFieldPlain(string key, string field)
    {
        // 后台换曲线程：不取 _lock。理由是"主线程可能被系统整段挂起并正持着这把锁"——
        // 后台要连播几十上百首，绝不能因为一次挂起就停摆。LiteDB 读写本身线程安全，
        // 且这里是纯读，失败/缺失也只会退化成空串（调用方都有兜底）。
        lock (_lock)
        {
            var doc = FindDoc(key);
            return doc == null ? "" : BsonConvert.GetStr(doc, field);
        }
    }

    // ========== 分组（专辑 → 歌曲 → 谱面） ==========

    public Godot.Collections.Array GetAlbums()
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            foreach (var d in _albums.FindAll().ToList())
                arr.Add(BsonConvert.BsonToGodotDict(d));
        }
        return arr;
    }

    public Godot.Collections.Dictionary GetAlbum(string albumId)
    {
        if (!IsOpen()) return new Godot.Collections.Dictionary();
        lock (_lock)
        {
            var d = _albums.FindById(albumId);
            return d == null ? new Godot.Collections.Dictionary() : BsonConvert.BsonToGodotDict(d);
        }
    }

    public bool AlbumExists(string albumId)
    {
        if (!IsOpen()) return false;
        lock (_lock)
        {
            return _albums.Exists(Query.EQ("_id", albumId));
        }
    }

    public Godot.Collections.Dictionary GetSong(string songId)
    {
        if (!IsOpen()) return new Godot.Collections.Dictionary();
        lock (_lock)
        {
            var d = _songs.FindById(songId);
            return d == null ? new Godot.Collections.Dictionary() : BsonConvert.BsonToGodotDict(d);
        }
    }

    public bool SongExists(string songId)
    {
        if (!IsOpen()) return false;
        lock (_lock)
        {
            return _songs.Exists(Query.EQ("_id", songId));
        }
    }

    public Godot.Collections.Array GetSongsByAlbum(string albumId)
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            foreach (var d in _songs.Find(Query.EQ("album_id", albumId)).ToList())
                arr.Add(BsonConvert.BsonToGodotDict(d));
        }
        return arr;
    }

    public Godot.Collections.Array<string> GetMidiKeysBySong(string songId)
    {
        if (!IsOpen()) return new Godot.Collections.Array<string>();
        lock (_lock)
        {
            var d = _songs.FindById(songId);
            if (d == null) return new Godot.Collections.Array<string>();
            var arr = d.TryGetValue("midi_ids", out var mv) && mv.IsArray ? mv.AsArray : new BsonArray();
            return new Godot.Collections.Array<string>(arr.Select(x => x.AsString).ToArray());
        }
    }

    // ========== 专辑 / 歌曲轻量投影（AlbumView/SongView/DelView 直接消费，替代 AlbumData/SongData 水合） ==========

    /// <summary>
    /// 返回排序专辑投影（Array[Dictionary]）：{id, name, song_count, total_midi_count, date, earliest_uploaded_date}。
    /// method 三态：creation_time（date 主、earliest_uploaded_date 兜底、空值排最下）、
    /// download_time（earliest_uploaded_date、空值排最上）、name（专辑名升序，DelView 用）。
    /// Unknown 专辑（_id 前缀 __unknown）永远最后。direction: 0=ASC 1=DESC。
    /// 排序语义与旧 SortEngine.sort_albums / DelView._sort_albums_for_delview 一致。
    /// </summary>
    public Godot.Collections.Array GetSortedAlbumItems(string method, int direction)
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            var unknown = new List<BsonDocument>();
            var normal = new List<BsonDocument>();
            foreach (var d in _albums.FindAll().ToList())
            {
                if (d.TryGetValue("_id", out var idV) && idV.IsString && idV.AsString.StartsWith("__unknown"))
                    unknown.Add(d);
                else
                    normal.Add(d);
            }
            bool asc = direction == 0;
            if (method == "name")
            {
                normal.Sort((a, b) => asc
                    ? string.CompareOrdinal(BsonConvert.GetStr(a, "name"), BsonConvert.GetStr(b, "name"))
                    : string.CompareOrdinal(BsonConvert.GetStr(b, "name"), BsonConvert.GetStr(a, "name")));
            }
            else
            {
                normal.Sort((a, b) => CompareAlbumDates(a, b, method, asc));
            }
            foreach (var d in normal) arr.Add(AlbumItemDict(d));
            foreach (var d in unknown) arr.Add(AlbumItemDict(d));
            return arr;
        }
    }

    /// <summary>
    /// 返回专辑下所有歌曲的轻量投影（Array[Dictionary]）：{id, name, midi_count, track}。
    /// 替代 DataMGR.get_songs_by_album 的 SongData 水合，SongView/DelView 直接消费。
    /// 注意：从 charts 集合直接推导（权威源），不依赖派生 songs 集合的 album_id——
    /// 同一 song_id 可能分属多个专辑（源数据里同名歌在不同专辑各有一条谱面），派生集合
    /// 的 album_id 取首见谱面覆盖，会导致专辑 song_ids 引用的歌曲 album_id 不一致，
    /// 按 album_id 查 songs 返回空。此处按「该专辑全部谱面 → song_id 去重」推导。
    /// </summary>
    public Godot.Collections.Array GetSongItemsByAlbum(string albumId)
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen() || string.IsNullOrEmpty(albumId)) return arr;
        lock (_lock)
        {
            var items = new Dictionary<string, Godot.Collections.Dictionary>();
            var tracks = new Dictionary<string, long>();
            var dates = new Dictionary<string, string>();
            var usableCoverSongs = new HashSet<string>(StringComparer.Ordinal);
            foreach (var d in _charts.Find(Query.EQ("album_id", albumId)).ToList())
            {
                var sid = BsonConvert.GetStr(d, "song_id");
                if (sid.Length == 0) continue;

                var resolvedCover = PreferCentralCover(d, BsonConvert.GetStr(d, "cover_path"));
                var coverUsable = IsUsableCoverPath(resolvedCover);
                var chartTrack = GetSongTrack(d);
                if (!items.ContainsKey(sid))
                {
                    tracks[sid] = chartTrack;

                    var name = BsonConvert.GetStr(d, "song_name");
                    if (d.TryGetValue("song", out var sv2) && sv2.IsDocument)
                        name = BsonConvert.GetStr(sv2.AsDocument, "name");
                    var item = new Godot.Collections.Dictionary();
                    item["id"] = sid;
                    item["name"] = name;
                    item["midi_count"] = (long)0;
                    item["track"] = chartTrack;
                    item["coverHash"] = BsonConvert.GetStr(d, "coverHash");
                    item["cover_path"] = resolvedCover;
                    items[sid] = item;
                    dates[sid] = BsonConvert.GetStr(d, "uploaded_date");
                    if (coverUsable) usableCoverSongs.Add(sid);
                }
                else
                {
                    // 该 song 下属谱面的最早上传日期（track=0 组按从旧到新排序用）
                    var cd = BsonConvert.GetStr(d, "uploaded_date");
                    if (string.CompareOrdinal(cd, dates[sid]) < 0)
                        dates[sid] = cd;
                    // 首个谱面的 song.track 缺失时继续向后找，优先采用同一歌曲中非 0 的编号
                    if (tracks[sid] == 0 && chartTrack != 0)
                    {
                        tracks[sid] = chartTrack;
                        items[sid]["track"] = chartTrack;
                    }
                    // 首个谱面没有可用封面时继续向后找，选同一歌曲中真正有封面的谱面
                    if (!usableCoverSongs.Contains(sid) && !string.IsNullOrEmpty(resolvedCover))
                    {
                        var prevCover = items[sid]["cover_path"].AsString();
                        if (coverUsable || string.IsNullOrEmpty(prevCover))
                        {
                            items[sid]["cover_path"] = resolvedCover;
                            items[sid]["coverHash"] = BsonConvert.GetStr(d, "coverHash");
                            if (coverUsable) usableCoverSongs.Add(sid);
                        }
                    }
                }

                items[sid]["midi_count"] = (long)items[sid]["midi_count"] + 1;
            }

            // 排序：非 0 轨道按 track 升序在前；track=0（未分轨序号）按最早 uploaded_date 从旧到新排最后
            var list = new List<string>(items.Keys);
            list.Sort((a, b) =>
            {
                var ta = tracks[a];
                var tb = tracks[b];
                int zeroA = ta == 0 ? 1 : 0;
                int zeroB = tb == 0 ? 1 : 0;
                int c = zeroA.CompareTo(zeroB);
                if (c != 0) return c;
                if (zeroA == 0)
                {
                    c = ta.CompareTo(tb);
                    if (c != 0) return c;
                }
                return string.CompareOrdinal(dates[a], dates[b]);
            });
            foreach (var sid in list)
                arr.Add(items[sid]);
            return arr;
        }
    }

    /// <summary>读取谱面内嵌 song.track 编号；缺失返回 0</summary>
    private static long GetSongTrack(BsonDocument chart)
    {
        if (!chart.TryGetValue("song", out var sv) || !sv.IsDocument) return 0;
        var sb = sv.AsDocument;
        if (!sb.TryGetValue("track", out var tv)) return 0;
        if (tv.IsInt64) return tv.AsInt64;
        if (tv.IsInt32) return tv.AsInt32;
        if (tv.IsDouble) return (long)Math.Round(tv.AsDouble);
        return 0;
    }

    /// <summary>
    /// 封面路径是否真实可用（中央封面已由 PreferCentralCover 校验过；用户封面需存在文件）
    /// </summary>
    private static bool IsUsableCoverPath(string path)
    {
        if (string.IsNullOrEmpty(path)) return false;
        if (path.StartsWith("res://")) return ResourceLoader.Exists(path) || Godot.FileAccess.FileExists(path);
        return Godot.FileAccess.FileExists(path);
    }

    /// <summary>
    /// 从一组谱面中优先挑出第一个真实可用的封面路径；没有可用封面时退回第一个非空路径
    /// </summary>
    private string PickCoverPath(List<BsonDocument> charts)
    {
        string fallback = "";
        foreach (var chart in charts)
        {
            var path = PreferCentralCover(chart, BsonConvert.GetStr(chart, "cover_path"));
            if (string.IsNullOrEmpty(path)) continue;
            if (IsUsableCoverPath(path)) return path;
            if (fallback.Length == 0) fallback = path;
        }
        return fallback;
    }

    /// <summary>
    /// 专辑封面路径（DB 内直查）：按专辑内谱面顺序找第一个有可用封面的谱面，
    /// 避免首曲首谱面缺封面时整张专辑都没有封面。
    /// </summary>
    public string GetAlbumCoverPath(string albumId)
    {
        if (!IsOpen() || string.IsNullOrEmpty(albumId)) return "";
        lock (_lock)
        {
            var album = _albums.FindById(albumId);
            if (album == null || !album.TryGetValue("song_ids", out var sv) || !sv.IsArray || sv.AsArray.Count == 0)
                return "";
            // 同名歌曲在不同专辑可能共用 song_id，派生 songs 集合的 midi_ids 混有多专辑谱面，
            // 必须按 album_id 直接查谱面才能拿到当前专辑的封面
            var charts = _charts.Find(Query.EQ("album_id", albumId)).ToList();
            return PickCoverPath(charts);
        }
    }

    /// <summary>
    /// 歌曲封面路径（DB 内直查）：歌曲下按谱面顺序找第一个有可用封面的谱面。
    /// </summary>
    public string GetSongCoverPath(string songId)
    {
        if (!IsOpen() || string.IsNullOrEmpty(songId)) return "";
        lock (_lock)
        {
            var song = _songs.FindById(songId);
            if (song == null || !song.TryGetValue("midi_ids", out var mv) || !mv.IsArray || mv.AsArray.Count == 0)
                return "";
            var charts = new List<BsonDocument>();
            foreach (var idV in mv.AsArray)
            {
                var chart = _charts.FindById(idV.AsString);
                if (chart != null) charts.Add(chart);
            }
            return PickCoverPath(charts);
        }
    }

    /// <summary>专辑日期比较：语义移植自 SortEngine._compare_dates + _compare_albums（倒序 = 结果取反）。</summary>
    private static int CompareAlbumDates(BsonDocument a, BsonDocument b, string method, bool asc)
    {
        int cmp;
        if (method == "download_time")
        {
            cmp = CompareDates(
                BsonConvert.GetStr(a, "earliest_uploaded_date"),
                BsonConvert.GetStr(b, "earliest_uploaded_date"),
                "", "", true);
        }
        else
        {
            cmp = CompareDates(
                BsonConvert.GetStr(a, "date"),
                BsonConvert.GetStr(b, "date"),
                BsonConvert.GetStr(a, "earliest_uploaded_date"),
                BsonConvert.GetStr(b, "earliest_uploaded_date"),
                false);
        }
        return asc ? cmp : -cmp;
    }

    /// <summary>日期比较：primary 优先，primary 为空用 fallback；empty_to_top 控制空值排最上/最下。</summary>
    private static int CompareDates(string aPrimary, string bPrimary, string aFallback, string bFallback, bool emptyToTop)
    {
        var aDate = string.IsNullOrEmpty(aPrimary) ? aFallback : aPrimary;
        var bDate = string.IsNullOrEmpty(bPrimary) ? bFallback : bPrimary;
        if (string.IsNullOrEmpty(aDate) && string.IsNullOrEmpty(bDate)) return 0;
        if (string.IsNullOrEmpty(aDate)) return emptyToTop ? -1 : 1;
        if (string.IsNullOrEmpty(bDate)) return emptyToTop ? 1 : -1;
        return string.CompareOrdinal(aDate, bDate);
    }

    /// <summary>album 文档 → 列表项轻量投影字典（AlbumView/DelView 直接消费）。</summary>
    private static Godot.Collections.Dictionary AlbumItemDict(BsonDocument d)
    {
        var item = new Godot.Collections.Dictionary();
        item["id"] = d.TryGetValue("_id", out var idV) && idV.IsString ? idV.AsString : "";
        item["name"] = BsonConvert.GetStr(d, "name");
        item["abbr"] = BsonConvert.GetStr(d, "abbr");
        item["song_count"] = d.TryGetValue("song_ids", out var sv) && sv.IsArray ? sv.AsArray.Count : 0;
        item["total_midi_count"] = BsonConvert.GetLong(d, "total_midi_count");
        item["date"] = BsonConvert.GetStr(d, "date");
        item["earliest_uploaded_date"] = BsonConvert.GetStr(d, "earliest_uploaded_date");
        return item;
    }

    /// <summary>song 文档 → 歌曲列表项轻量投影字典。</summary>
    private static Godot.Collections.Dictionary SongItemDict(BsonDocument d)
    {
        var item = new Godot.Collections.Dictionary();
        item["id"] = d.TryGetValue("_id", out var idV) && idV.IsString ? idV.AsString : "";
        item["name"] = BsonConvert.GetStr(d, "name");
        item["midi_count"] = d.TryGetValue("midi_ids", out var mv) && mv.IsArray ? mv.AsArray.Count : 0;
        return item;
    }

    // ========== 排序 / 搜索 ==========

    /// <summary>
    /// 按状态过滤 + 字段排序 +（可选）关键词搜索，返回规范 folder_name 数组（已有序）。
    /// sortField: 0=DEFAULT(sort_name) 1=download_count 2=up_count 3=trial_count 4=uploaded_date
    /// direction: 0=ASC 1=DESC
    /// </summary>
    public Godot.Collections.Array<string> GetSortedMidiKeys(string status, int sortField, int direction, string searchQuery)
    {
        if (!IsOpen()) return new Godot.Collections.Array<string>();
        lock (_lock)
        {
            return new Godot.Collections.Array<string>(SortedDocs(status, sortField, direction, searchQuery)
                .Select(d => d["_id"].AsString).ToArray());
        }
    }

    /// <summary>
    /// 按状态过滤 + 字段排序 +（可选）关键词搜索，返回有序轻量列表投影（Array[Dictionary]）。
    /// 列表视图（SortedMidiView）直接消费，替代全量水合 MidiData ——
    /// 每项仅含列表显示 + 封面查询所需的字段，见 ListItemDict。
    /// </summary>
    public Godot.Collections.Array GetSortedMidiListItems(string status, int sortField, int direction, string searchQuery)
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            foreach (var d in SortedDocs(status, sortField, direction, searchQuery))
                arr.Add(ListItemDict(d));
            return arr;
        }
    }

    /// <summary>
    /// GetSortedMidiListItems 的线程池版本：整个查询（LiteDB 读全表 + 投影成 Godot 字典）
    /// 实测 ~230ms，压在主线程就是一次肉眼可见的卡顿（转场/打开曲库时尤其明显）。
    ///
    /// 回调签名固定为 func(items: Array)，通过 CallDeferred 回主线程执行。
    /// 【不要用 Callable.bind / lambda 闭包传参】——实测经 CallDeferred 从 C# 线程回来
    /// 只有「方法引用」型 Callable 能触发，绑定参数与闭包的都不会被调用。
    /// 因此过期判定放在这里：连点筛选时只有最新一次请求的结果会回调，旧任务直接丢弃。
    /// </summary>
    public void RequestSortedMidiListItemsAsync(string status, int sortField, int direction, string searchQuery, Callable onDone)
    {
        int seq = ++_sortSeq;
        _latestSortSeq = seq;
        if (!IsOpen())
        {
            onDone.CallDeferred(new Godot.Collections.Array());
            return;
        }
        System.Threading.Tasks.Task.Run(() =>
        {
            Godot.Collections.Array result;
            try
            {
                result = GetSortedMidiListItems(status, sortField, direction, searchQuery);
            }
            catch (System.Exception e)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 异步排序失败: {e.Message}");
                result = new Godot.Collections.Array();
            }
            // 期间又发了新请求 → 这份结果已过期，丢掉，免得旧列表盖掉新列表
            if (seq != System.Threading.Volatile.Read(ref _latestSortSeq)) return;
            onDone.CallDeferred(result);
        });
    }

    /// <summary>异步排序请求序号（主线程自增；worker 只放行最新一次）</summary>
    private int _sortSeq;
    private int _latestSortSeq;

    /// <summary>
    /// 按任意别名键（folder_name / folder_hash / midi_id / file_hash / hash）批量取轻量列表投影。
    /// 收藏夹浏览用：保持传入顺序，跳过失效引用；searchQuery 非空时在收集集内过滤（含简繁日规范化）。
    /// </summary>
    public Godot.Collections.Array GetMidiListItemsByKeys(Godot.Collections.Array keys, string searchQuery = "")
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            var docs = new List<BsonDocument>();
            foreach (var kv in keys)
            {
                var key = kv.AsString();
                if (string.IsNullOrEmpty(key)) continue;
                var folderName = LookupChartKey(key);
                if (string.IsNullOrEmpty(folderName)) continue;
                var d = _charts.FindById(folderName);
                if (d != null) docs.Add(d);
            }
            if (!string.IsNullOrEmpty(searchQuery))
                docs = FilterSearch(docs, searchQuery);
            foreach (var d in docs)
                arr.Add(ListItemDict(d));
            return arr;
        }
    }

    /// <summary>
    /// 返回 query 命中的专辑 id 集合（任一谱面全文命中含简介即算命中，简繁日规范化）。
    /// 就地过滤 AlbumView：命中集与当前专辑列表取交集，保留原有排序。
    /// </summary>
    public Godot.Collections.Array<string> GetMatchingAlbumIds(string query)
    {
        var arr = new Godot.Collections.Array<string>();
        if (!IsOpen() || string.IsNullOrEmpty(query)) return arr;
        lock (_lock)
        {
            var set = new HashSet<string>();
            foreach (var d in FilterSearch(_charts.FindAll().ToList(), query))
            {
                var aid = BsonConvert.GetStr(d, "album_id");
                if (aid.Length > 0) set.Add(aid);
            }
            foreach (var id in set) arr.Add(id);
            return arr;
        }
    }

    /// <summary>
    /// 返回 query 命中的歌曲 id 集合（任一谱面全文命中含简介即算命中，简繁日规范化）。
    /// 就地过滤 SongView：命中集与当前歌曲列表取交集，保留原有顺序。
    /// </summary>
    public Godot.Collections.Array<string> GetMatchingSongIds(string query)
    {
        var arr = new Godot.Collections.Array<string>();
        if (!IsOpen() || string.IsNullOrEmpty(query)) return arr;
        lock (_lock)
        {
            var set = new HashSet<string>();
            foreach (var d in FilterSearch(_charts.FindAll().ToList(), query))
            {
                var sid = BsonConvert.GetStr(d, "song_id");
                if (sid.Length > 0) set.Add(sid);
            }
            foreach (var id in set) arr.Add(id);
            return arr;
        }
    }

    /// <summary>
    /// chart 文档 → 列表项轻量投影字典（SortedMidiView 直接消费）。
    /// id = midi_id（点击水合用，可经 LookupChartKey 解析回 folder_name）。
    /// </summary>
    private static Godot.Collections.Dictionary ListItemDict(BsonDocument d)
    {
        var item = new Godot.Collections.Dictionary();
        item["id"] = BsonConvert.GetStr(d, "midi_id");
        item["key"] = d["_id"].AsString;
        item["name"] = BsonConvert.GetStr(d, "name");
        item["artist_name"] = BsonConvert.GetStr(d, "artist_name");
        item["author_name"] = BsonConvert.GetStr(d, "author_name");
        item["song_name"] = BsonConvert.GetStr(d, "song_name");
        item["album_name"] = BsonConvert.GetStr(d, "album_name");
        item["status"] = BsonConvert.GetStr(d, "status", "PENDING");
        item["download_count"] = BsonConvert.GetLong(d, "download_count");
        item["trial_count"] = BsonConvert.GetLong(d, "trial_count");
        item["up_count"] = BsonConvert.GetLong(d, "up_count");
        item["down_count"] = BsonConvert.GetLong(d, "down_count");
        item["file_hash"] = BsonConvert.GetStr(d, "file_hash");
        item["coverHash"] = BsonConvert.GetStr(d, "coverHash");
        // 内置谱面 path 为 res://；列表/批量删除据此区分只读内置项
        item["is_builtin"] = BsonConvert.GetStr(d, "path").StartsWith("res://");
        return item;
    }

    /// <summary>
    /// 状态过滤 + 字段排序 +（可选）关键词搜索，返回有序 BsonDocument 列表。
    /// 与 GetSortedMidiKeys 语义完全一致（FindAll/Find + FilterSearch + LINQ OrderBy，
    /// 字符串 StringComparer.Ordinal），供键数组与轻量投影两种出口复用。
    /// </summary>
    private List<BsonDocument> SortedDocs(string status, int sortField, int direction, string searchQuery)
    {
        var docs = string.IsNullOrEmpty(status) || status == "ALL"
            ? _charts.FindAll().ToList()
            : _charts.Find(Query.EQ("status", status)).ToList();

        if (!string.IsNullOrEmpty(searchQuery))
            docs = FilterSearch(docs, searchQuery);

        bool asc = direction == 0;
        IEnumerable<BsonDocument> sorted;
        switch (sortField)
        {
            case 1:
                sorted = asc ? docs.OrderBy(d => BsonConvert.GetLong(d, "download_count")) : docs.OrderByDescending(d => BsonConvert.GetLong(d, "download_count"));
                break;
            case 2:
                sorted = asc ? docs.OrderBy(d => BsonConvert.GetLong(d, "up_count")) : docs.OrderByDescending(d => BsonConvert.GetLong(d, "up_count"));
                break;
            case 3:
                sorted = asc ? docs.OrderBy(d => BsonConvert.GetLong(d, "trial_count")) : docs.OrderByDescending(d => BsonConvert.GetLong(d, "trial_count"));
                break;
            case 4:
                sorted = asc ? docs.OrderBy(d => BsonConvert.GetStr(d, "uploaded_date"), StringComparer.Ordinal) : docs.OrderByDescending(d => BsonConvert.GetStr(d, "uploaded_date"), StringComparer.Ordinal);
                break;
            default:
                sorted = asc ? docs.OrderBy(d => BsonConvert.GetStr(d, "sort_name"), StringComparer.Ordinal) : docs.OrderByDescending(d => BsonConvert.GetStr(d, "sort_name"), StringComparer.Ordinal);
                break;
        }
        return sorted.ToList();
    }

    /// <summary>
    /// 多关键词 AND 匹配（原名/专辑名/谱面名/歌手/原曲作者/上传者/简介，大小写不敏感）。
    /// </summary>
    public Godot.Collections.Array<string> SearchMidiKeys(string query)
    {
        if (!IsOpen() || string.IsNullOrEmpty(query)) return new Godot.Collections.Array<string>();
        lock (_lock)
        {
            var docs = _charts.FindAll().ToList();
            return new Godot.Collections.Array<string>(FilterSearch(docs, query).Select(d => d["_id"].AsString).ToArray());
        }
    }

    // ========== 运行时配置（chart_runtime，权威） ==========

    /// <summary>
    /// chart_runtime 的修订号：任何 _runtime 的写入/删除都必须调用 BumpRuntimeRevision()。
    /// 供 MidiCore 的配置缓存判失效——本类的写入点分散在播种、删谱面、迁移、键重整多处，
    /// 逐处通知不现实，改由缓存方比对修订号。
    /// </summary>
    private int _runtimeRevision = 0;

    public int RuntimeRevision => _runtimeRevision;

    public void BumpRuntimeRevision()
    {
        lock (_lock) { _runtimeRevision++; }
    }

    public Godot.Collections.Dictionary GetRuntime(string chartKey)
    {
        if (!IsOpen()) return null;
        lock (_lock)
        {
            var d = _runtime.FindById(ResolveRuntimeKey(chartKey));
            if (d == null) return null;
            var gd = BsonConvert.BsonToGodotDict(d);
            gd.Remove("_id");
            return gd;
        }
    }

    /// <summary>
    /// 纯 C# 形态的运行时配置（BSON 直接转托管对象，**不产生任何 Godot 对象**）。
    /// 供后台换曲线程读取：Godot 容器跨线程读写会与冻结的主线程抢锁而阻塞，甚至 UB。
    /// 任何线程可调用（内部走 LiteDB 自身的锁）。
    /// </summary>
    internal System.Collections.Generic.Dictionary<string, object> GetRuntimePlain(string chartKey)
    {
        if (!IsOpen()) return null;
        lock (_lock)
        {
            var d = _runtime.FindById(ResolveRuntimeKey(chartKey));
            if (d == null) return null;
            var plain = BsonConvert.BsonDocToPlain(d);
            plain.Remove("_id");
            return plain;
        }
    }

    public void SaveRuntime(string chartKey, Godot.Collections.Dictionary dict)
    {
        if (!IsOpen() || string.IsNullOrEmpty(chartKey)) return;
        lock (_lock)
        {
            var bd = (BsonDocument)BsonConvert.VariantToBson(dict);
            bd["_id"] = ResolveRuntimeKey(chartKey);
            _runtime.Upsert(bd);
            _runtimeRevision++;
            // v3 起运行时配置只存 DB，不再写回 chart.json，无需同步 _json_mtime
            // （保留刷新反而会掩盖外部 chart.json 内容更新，使增量校验永不触发）
        }
    }

    public void ClearRuntime(string chartKey)
    {
        if (!IsOpen() || string.IsNullOrEmpty(chartKey)) return;
        lock (_lock)
        {
            _runtime.Delete(ResolveRuntimeKey(chartKey));
            _runtimeRevision++;
        }
    }

    // ============ 导航位置记录（meta 集合，随 DB 读取，与谱面数据同源同生命周期） ============
    private const string NavMetaId = "navigation";
    private const string PlaylistMetaId = "playlist";

    /// 保存导航位置记录（全量写 {album_id, song_id, midi_id}；空串 = 未设置）
    /// 记录不参与 schema 迁移（meta 集合不被 drop），专辑/歌曲被删后由恢复方校验并清除
    public void SaveNavigation(Godot.Collections.Dictionary nav)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            var bd = new BsonDocument
            {
                ["_id"] = NavMetaId,
                ["album_id"] = nav.TryGetValue("album_id", out var a) ? a.AsString() : "",
                ["song_id"] = nav.TryGetValue("song_id", out var s) ? s.AsString() : "",
                ["midi_id"] = nav.TryGetValue("midi_id", out var m) ? m.AsString() : "",
            };
            _meta.Upsert(bd);
        }
    }

    /// 读取导航位置记录；无记录时返回 {album_id:"", song_id:"", midi_id:""}
    public Godot.Collections.Dictionary GetNavigation()
    {
        var result = new Godot.Collections.Dictionary
        {
            ["album_id"] = "",
            ["song_id"] = "",
            ["midi_id"] = "",
        };
        if (!IsOpen()) return result;
        lock (_lock)
        {
            var d = _meta.FindById(NavMetaId);
            if (d == null) return result;
            result["album_id"] = d.TryGetValue("album_id", out var a) && a.IsString ? a.AsString : "";
            result["song_id"] = d.TryGetValue("song_id", out var s) && s.IsString ? s.AsString : "";
            result["midi_id"] = d.TryGetValue("midi_id", out var m) && m.IsString ? m.AsString : "";
            return result;
        }
    }

    /// <summary>
    /// 读取持久化的播放列表。只存 chart_key（不存 MidiData 全量），启动时由
    /// PlaylistManager 水合为 MidiData。
    ///
    /// ⚠ 依赖 meta 集合不被重建清除：本文件在 schema 版本不匹配时会重建数据库，
    /// 当时的 DropCollection 只针对 charts / albums / songs，meta 不在其中。
    /// 若将来有人在此处新增 _db.DropCollection("meta")，播放列表会被静默清空。
    /// </summary>
    public Godot.Collections.Dictionary GetPlaylist()
    {
        var result = new Godot.Collections.Dictionary
        {
            ["keys"] = new Godot.Collections.Array(),
            ["index"] = 0,
            ["repeat_mode"] = 0,
            ["source_fav_id"] = "",
        };
        if (!IsOpen()) return result;
        lock (_lock)
        {
            var d = _meta.FindById(PlaylistMetaId);
            if (d == null) return result;
            if (d.TryGetValue("keys", out var k) && k.IsArray)
            {
                var arr = new Godot.Collections.Array();
                foreach (var item in k.AsArray)
                {
                    if (item.IsString) arr.Add(item.AsString);
                }
                result["keys"] = arr;
            }
            result["index"] = d.TryGetValue("index", out var i) && i.IsNumber ? i.AsInt32 : 0;
            result["repeat_mode"] = d.TryGetValue("repeat_mode", out var r) && r.IsNumber ? r.AsInt32 : 0;
            result["source_fav_id"] =
                d.TryGetValue("source_fav_id", out var f) && f.IsString ? f.AsString : "";
            return result;
        }
    }

    /// <summary>保存播放列表到 meta 集合（覆盖式写入）。</summary>
    public void SavePlaylist(Godot.Collections.Array keys, int index, int repeatMode, string sourceFavId)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            var arr = new BsonArray();
            foreach (var item in keys)
            {
                if (item.VariantType == Variant.Type.String || item.VariantType == Variant.Type.StringName)
                {
                    arr.Add(item.AsString());
                }
            }
            WritePlaylistLocked(arr, index, repeatMode, sourceFavId);
        }
    }

    /// <summary>
    /// 纯托管入口：保存播放列表（**不产生任何 Godot 对象**）。
    /// 供 MidiCore 在熄屏后台的 C# 换曲线程里落盘——那条路径不能建 Godot 容器，
    /// 否则会与冻结的主线程抢引擎全局锁。
    /// </summary>
    internal void SavePlaylistPlain(System.Collections.Generic.IReadOnlyList<string> keys, int index, int repeatMode, string sourceFavId)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            var arr = new BsonArray();
            if (keys != null)
            {
                for (int i = 0; i < keys.Count; i++)
                {
                    var s = keys[i];
                    if (!string.IsNullOrEmpty(s)) arr.Add(s);
                }
            }
            WritePlaylistLocked(arr, index, repeatMode, sourceFavId);
        }
    }

    private void WritePlaylistLocked(BsonArray arr, int index, int repeatMode, string sourceFavId)
    {
        var bd = new BsonDocument
        {
            ["_id"] = PlaylistMetaId,
            ["keys"] = arr,
            ["index"] = index,
            ["repeat_mode"] = repeatMode,
            ["source_fav_id"] = sourceFavId ?? "",
        };
        _meta.Upsert(bd);
    }

    /// <summary>
    /// 纯托管读取播放列表：返回 (keys, index, repeat_mode, source_fav_id)。
    /// **不产生任何 Godot 对象**，任意线程可调用。
    /// </summary>
    internal (System.Collections.Generic.List<string> keys, int index, int repeatMode, string sourceFavId)
        GetPlaylistPlain()
    {
        var keys = new System.Collections.Generic.List<string>();
        if (!IsOpen()) return (keys, 0, 0, "");
        lock (_lock)
        {
            var d = _meta.FindById(PlaylistMetaId);
            if (d == null) return (keys, 0, 0, "");
            if (d.TryGetValue("keys", out var k) && k.IsArray)
            {
                foreach (var item in k.AsArray)
                {
                    if (item.IsString) keys.Add(item.AsString);
                }
            }
            int index = d.TryGetValue("index", out var i) && i.IsNumber ? i.AsInt32 : 0;
            int mode = d.TryGetValue("repeat_mode", out var r) && r.IsNumber ? r.AsInt32 : 0;
            string fav = d.TryGetValue("source_fav_id", out var f) && f.IsString ? f.AsString : "";
            return (keys, index, mode, fav);
        }
    }

    // ========== 音频 / 人声文件速查（audio_files 集合） ==========
    // 谱面文件夹内的音频文件（标准命名 vocal.<ext>，旧命名 {hash}.<ext>）在扫描时就地收集，
    // 独立成表供 DelView 音频页与人声解析按 folder_name O(1) 查询 —— 免去每次遍历 Charts/ 全盘。
    // _id = 文件绝对路径（唯一）；is_vocal 标记是否标准人声命名（人声解析优先取它）。
    // 该集合不参与谱面 schema 重建（charts/albums/songs drop 时保留），随扫描结果增量校正。

    /// <summary>全量覆盖写入（全量扫描后调用）：DeleteAll + 逐条 Upsert，单事务。</summary>
    public void ReplaceAudioFiles(Godot.Collections.Array entries)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            _db.BeginTrans();
            try
            {
                _audioFiles.DeleteAll();
                InsertAudioEntries(entries);
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 替换音频文件事务失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
        }
    }

    /// <summary>
    /// 增量校正（后台缓存校验后调用）：先删掉这些谱面的旧条目，再插入新扫描到的条目。
    /// entries 为空即等价于「删除这些谱面的全部音频条目」。
    /// </summary>
    public void UpsertAudioFiles(Godot.Collections.Array folderNames, Godot.Collections.Array entries)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            _db.BeginTrans();
            try
            {
                DeleteAudioFilesLocked(folderNames);
                InsertAudioEntries(entries);
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 增量写入音频文件事务失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
        }
    }

    /// <summary>删除若干谱面的全部音频条目（谱面/音频删除后同步）。</summary>
    public void RemoveAudioFiles(Godot.Collections.Array folderNames)
    {
        if (!IsOpen()) return;
        lock (_lock)
        {
            _db.BeginTrans();
            try
            {
                DeleteAudioFilesLocked(folderNames);
                _db.Commit();
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 删除音频文件事务失败: {ex.Message}");
                _db.Rollback();
                throw;
            }
        }
    }

    /// <summary>按绝对路径删除单条音频条目（DelView 删除单个音频文件后同步）。</summary>
    public void RemoveAudioFileByPath(string path)
    {
        if (!IsOpen() || string.IsNullOrEmpty(path)) return;
        lock (_lock)
        {
            _audioFiles.Delete(path);
        }
    }

    /// <summary>全部音频文件条目（DelView 音频页速查，替代全盘扫描）。
    /// 每项：{path, folder_name, chart_id, file_name, format, song_name, size, mtime, is_vocal}。</summary>
    public Godot.Collections.Array GetAllAudioFiles()
    {
        var arr = new Godot.Collections.Array();
        if (!IsOpen()) return arr;
        lock (_lock)
        {
            foreach (var d in _audioFiles.FindAll().ToList())
                arr.Add(AudioFileDict(d));
            return arr;
        }
    }

    /// <summary>
    /// 按任意别名（folder_name / folder_hash / midi_id / file_hash / hash）查谱面的人声文件路径。
    /// 优先返回标准 vocal.* 命名条目，没有则回退该谱面首个音频文件；无音频返回 ""。
    /// </summary>
    public string GetVocalPath(string key)
    {
        if (!IsOpen() || string.IsNullOrEmpty(key)) return "";
        lock (_lock)
        {
            var folderName = LookupChartKey(key);
            if (string.IsNullOrEmpty(folderName)) folderName = key;
            var list = _audioFiles.Find(Query.EQ("folder_name", folderName)).ToList();
            foreach (var d in list)
            {
                if (d.TryGetValue("is_vocal", out var vb) && vb.IsBoolean && vb.AsBoolean)
                    return BsonConvert.GetStr(d, "path");
            }
            return list.Count > 0 ? BsonConvert.GetStr(list[0], "path") : "";
        }
    }

    private void InsertAudioEntries(Godot.Collections.Array entries)
    {
        if (entries == null) return;
        foreach (var e in entries)
        {
            if (e.VariantType != Godot.Variant.Type.Dictionary) continue;
            var doc = AudioEntryToDoc(e.AsGodotDictionary());
            if (doc != null) _audioFiles.Upsert(doc);
        }
    }

    private void DeleteAudioFilesLocked(Godot.Collections.Array folderNames)
    {
        if (folderNames == null) return;
        foreach (var f in folderNames)
        {
            var fn = f.VariantType == Godot.Variant.Type.String || f.VariantType == Godot.Variant.Type.StringName
                ? f.AsString() : "";
            if (string.IsNullOrEmpty(fn)) continue;
            _audioFiles.DeleteMany(Query.EQ("folder_name", fn));
        }
    }

    private static BsonDocument AudioEntryToDoc(Godot.Collections.Dictionary d)
    {
        var path = d.TryGetValue("path", out var pv) ? pv.AsString() : "";
        if (string.IsNullOrEmpty(path)) return null;
        return new BsonDocument
        {
            ["_id"] = path,
            ["path"] = path,
            ["folder_name"] = d.TryGetValue("folder_name", out var f) ? f.AsString() : "",
            ["chart_id"] = d.TryGetValue("chart_id", out var c) ? c.AsString() : "",
            ["file_name"] = d.TryGetValue("file_name", out var n) ? n.AsString() : "",
            ["format"] = d.TryGetValue("format", out var fm) ? fm.AsString() : "",
            ["song_name"] = d.TryGetValue("song_name", out var s) ? s.AsString() : "",
            ["size"] = d.TryGetValue("size", out var sz) && sz.VariantType == Godot.Variant.Type.Int ? sz.AsInt64() : (long)0,
            ["mtime"] = d.TryGetValue("mtime", out var mt) && mt.VariantType == Godot.Variant.Type.Int ? mt.AsInt64() : (long)0,
            ["is_vocal"] = d.TryGetValue("is_vocal", out var iv) && iv.VariantType == Godot.Variant.Type.Bool && iv.AsBool(),
        };
    }

    private static Godot.Collections.Dictionary AudioFileDict(BsonDocument d)
    {
        var item = new Godot.Collections.Dictionary();
        item["path"] = BsonConvert.GetStr(d, "path");
        item["folder_name"] = BsonConvert.GetStr(d, "folder_name");
        item["chart_id"] = BsonConvert.GetStr(d, "chart_id");
        item["file_name"] = BsonConvert.GetStr(d, "file_name");
        item["format"] = BsonConvert.GetStr(d, "format");
        item["song_name"] = BsonConvert.GetStr(d, "song_name");
        item["size"] = BsonConvert.GetLong(d, "size");
        item["mtime"] = BsonConvert.GetLong(d, "mtime");
        item["is_vocal"] = d.TryGetValue("is_vocal", out var vb) && vb.IsBoolean && vb.AsBoolean;
        return item;
    }

    // ========== 本地最佳成绩（local_scores 集合） ==========
    // 每首 MIDI（_id = midi_hash）只保留一条 pp 最高的记录，供离线排行榜使用。
    // 该集合不参与 schema 迁移（不随 charts/albums/songs 一起 drop），跨版本保留。

    /// 保存本地最佳成绩（全量覆盖该 midi 的记录）
    public void SaveLocalScore(string midiHash, Godot.Collections.Dictionary record)
    {
        if (!IsOpen() || string.IsNullOrEmpty(midiHash)) return;
        lock (_lock)
        {
            var bd = (BsonDocument)BsonConvert.VariantToBson(record);
            bd["_id"] = midiHash;
            _localScores.Upsert(bd);
        }
    }

    /// 读取某 MIDI 的本地最佳成绩；无记录返回空字典
    public Godot.Collections.Dictionary GetLocalBest(string midiHash)
    {
        var result = new Godot.Collections.Dictionary();
        if (!IsOpen() || string.IsNullOrEmpty(midiHash)) return result;
        lock (_lock)
        {
            var d = _localScores.FindById(midiHash);
            if (d == null) return result;
            result = BsonConvert.BsonToGodotDict(d);
            result.Remove("_id");
            return result;
        }
    }

    // ========== 社区赞踩计数缓存（community_counts 集合） ==========
    // 仅保存公开计数，不缓存资格、用户评价或评论。该集合不参与谱面 schema 重建。

    /// 保存某 MIDI 最近一次成功在线获取的赞踩计数。
    public void SaveCommunityCounts(string midiHash, long likeCount, long dislikeCount, long fetchedAt)
    {
        if (!IsOpen() || string.IsNullOrEmpty(midiHash)) return;
        lock (_lock)
        {
            _communityCounts.Upsert(new BsonDocument
            {
                ["_id"] = midiHash,
                ["like_count"] = Math.Max(0, likeCount),
                ["dislike_count"] = Math.Max(0, dislikeCount),
                ["fetched_at"] = fetchedAt,
            });
        }
    }

    /// 读取某 MIDI 的社区计数缓存；无记录返回空字典。
    public Godot.Collections.Dictionary GetCommunityCounts(string midiHash)
    {
        var result = new Godot.Collections.Dictionary();
        if (!IsOpen() || string.IsNullOrEmpty(midiHash)) return result;
        lock (_lock)
        {
            var d = _communityCounts.FindById(midiHash);
            if (d == null) return result;
            result["like_count"] = BsonConvert.GetLong(d, "like_count");
            result["dislike_count"] = BsonConvert.GetLong(d, "dislike_count");
            result["fetched_at"] = BsonConvert.GetLong(d, "fetched_at");
            return result;
        }
    }

    /// 服务端明确返回 MIDI 不存在时删除已失效的社区计数缓存。
    public void DeleteCommunityCounts(string midiHash)
    {
        if (!IsOpen() || string.IsNullOrEmpty(midiHash)) return;
        lock (_lock)
        {
            _communityCounts.Delete(midiHash);
        }
    }

    /// <summary>
    /// 把任意别名（folder_name / folder_hash / json _id / file_hash / hash）解析为
    /// chart_runtime 的规范主键 folder_name（真正唯一，避免 hash 撞车互相覆盖配置）。
    /// 无法解析时回退用传入键（防御）。
    /// </summary>
    private string ResolveRuntimeKey(string chartKey)
    {
        var folderName = LookupChartKey(chartKey);
        return string.IsNullOrEmpty(folderName) ? chartKey : folderName;
    }

    // ========== 水合（MidiData.from_json 所需的 chart JSON 形状） ==========

    /// <summary>
    /// 组装 chart JSON 形状的字典（键名与 MidiData.from_json 一致），
    /// 供 DataManager 惰性水合 MidiData。含注入的 _runtime（chart_runtime 权威）。
    /// key 可为任意别名。
    /// </summary>
    public Godot.Collections.Dictionary GetChartJson(string key)
    {
        lock (_lock)
        {
            if (!IsOpen() || string.IsNullOrEmpty(key)) return new Godot.Collections.Dictionary();
            var folderName = LookupChartKey(key);
            if (string.IsNullOrEmpty(folderName)) return new Godot.Collections.Dictionary();
            var doc = _charts.FindById(folderName);
            if (doc == null) return new Godot.Collections.Dictionary();

            var gd = new Godot.Collections.Dictionary();
            // midi_id 为谱面唯一标识：规范化/导入 JSON 只保留 hash（无 _id），故既有空 midi_id 兜底回退
            // 到 hash / folder_hash，保证水合出的 MidiData.id 非空（否则 DataManager._ensure_midi 判空返回 null）
            var midiId = BsonConvert.GetStr(doc, "midi_id");
            if (string.IsNullOrEmpty(midiId)) midiId = BsonConvert.GetStr(doc, "hash");
            if (string.IsNullOrEmpty(midiId)) midiId = BsonConvert.GetStr(doc, "folder_hash");
            gd["_id"] = midiId;
            gd["name"] = BsonConvert.GetStr(doc, "name");
            gd["desc"] = BsonConvert.GetStr(doc, "description");
            gd["status"] = BsonConvert.GetStr(doc, "status", "PENDING");
            gd["artistName"] = BsonConvert.GetStr(doc, "artist_name");
            gd["uploaderName"] = BsonConvert.GetStr(doc, "uploader_name");
            gd["author"] = BsonConvert.GetStr(doc, "author_name");
            gd["uploadedDate"] = BsonConvert.GetStr(doc, "uploaded_date");
            gd["trialCount"] = BsonConvert.GetLong(doc, "trial_count");
            gd["downloadCount"] = BsonConvert.GetLong(doc, "download_count");
            gd["upCount"] = BsonConvert.GetLong(doc, "up_count");
            gd["downCount"] = BsonConvert.GetLong(doc, "down_count");
            gd["avgAccuracy"] = BsonConvert.GetDouble(doc, "avg_accuracy");
            gd["passCount"] = BsonConvert.GetLong(doc, "pass_count");
            gd["failCount"] = BsonConvert.GetLong(doc, "fail_count");
            gd["hash"] = BsonConvert.GetStr(doc, "hash");
            gd["file_hash"] = BsonConvert.GetStr(doc, "file_hash");
            gd["sCount"] = BsonConvert.GetLong(doc, "s_count");
            gd["aCount"] = BsonConvert.GetLong(doc, "a_count");
            gd["bCount"] = BsonConvert.GetLong(doc, "b_count");
            gd["cCount"] = BsonConvert.GetLong(doc, "c_count");
            gd["dCount"] = BsonConvert.GetLong(doc, "d_count");
            gd["fCount"] = BsonConvert.GetLong(doc, "f_count");

	// song/album 子文档（from_json 不读，但保留完整性 + 供 _ensure_midi 关联）
            if (doc.TryGetValue("song", out var sv) && sv.IsDocument)
                gd["song"] = BsonConvert.BsonToVariant(sv);
            if (doc.TryGetValue("album", out var av) && av.IsDocument)
                gd["album"] = BsonConvert.BsonToVariant(av);

            // 规范化搜索副本（全部可搜索字段简繁日互搜用）；MidiData.from_json 读取
            // 走 GetNormField 读 _normCache（启动后台预热 + 惰性补缺），主线程水合不再逐张转换
            gd["_search_song_name"] = GetNormField(doc, 0);
            gd["_search_author_name"] = GetNormField(doc, 1);
            gd["_search_album_name"] = GetNormField(doc, 2);
            gd["_search_artist_name"] = GetNormField(doc, 3);
            gd["_search_name"] = GetNormField(doc, 4);
            gd["_search_uploader_name"] = GetNormField(doc, 5);

            // 不再注入 chart_runtime 到 gd["_runtime"]：配置读取的唯一权威是
            // MidiCore.GetConfig / ChartDb.GetRuntime。保留注入会形成第二条水合路径，
            // 两条一旦不一致（MidiCore 有缓存、注入没有）就会读到陈旧配置，
            // 表现为"改了设置不生效"。需要配置请显式走 GetRuntime。

            // 派生关联键（供 MidiData 直接持有扁平 song/album 字段，不再水合 SongData/AlbumData）
            gd["song_id"] = BsonConvert.GetStr(doc, "song_id");
            gd["album_id"] = BsonConvert.GetStr(doc, "album_id");
            gd["song_name"] = BsonConvert.GetStr(doc, "song_name");
            gd["album_name"] = BsonConvert.GetStr(doc, "album_name");
            gd["trackPresets"] = doc.TryGetValue("track_presets", out var tpV)
                ? BsonConvert.BsonToVariant(tpV)
                : new Godot.Collections.Array();
            return gd;
        }
    }

    // ========== 内部 ==========

    private BsonDocument FindDoc(string key)
    {
        if (!IsOpen() || string.IsNullOrEmpty(key)) return null;
        // 后台换曲线程：只等 50ms，等不到就退化成"没找到"（标题/封面取不到，但绝不陪冻
        // 被系统挂起的主线程 —— 真机熄屏深后台实测过 192 秒级停摆）。
        lock (_lock)
        {
            // 常见路径是直接传规范主键（folder_name）：一次主键查询即可命中，省去别名漏斗
            var direct = _charts.FindById(key);
            if (direct != null) return direct;
            var folderName = LookupChartKey(key);
            return string.IsNullOrEmpty(folderName) ? null : _charts.FindById(folderName);
        }
    }

    private void BindCollections()
    {
        _charts = _db.GetCollection("charts");
        _albums = _db.GetCollection("albums");
        _songs = _db.GetCollection("songs");
        _runtime = _db.GetCollection("chart_runtime");
        _meta = _db.GetCollection("meta");
        _localScores = _db.GetCollection("local_scores");
        _communityCounts = _db.GetCollection("community_counts");
        _audioFiles = _db.GetCollection("audio_files");
    }

    private void EnsureIndexes()
    {
        _charts.EnsureIndex("folder_hash", "$.folder_hash");
        _charts.EnsureIndex("midi_id", "$.midi_id");
        _charts.EnsureIndex("file_hash", "$.file_hash");
        _charts.EnsureIndex("hash", "$.hash");
        _charts.EnsureIndex("status", "$.status");
        _charts.EnsureIndex("uploaded_date", "$.uploaded_date");
        _charts.EnsureIndex("download_count", "$.download_count");
        _charts.EnsureIndex("up_count", "$.up_count");
        _charts.EnsureIndex("trial_count", "$.trial_count");
        _charts.EnsureIndex("song_id", "$.song_id");
        _charts.EnsureIndex("album_id", "$.album_id");
        _charts.EnsureIndex("sort_name", "$.sort_name");
        _songs.EnsureIndex("album_id", "$.album_id");
        _audioFiles.EnsureIndex("folder_name", "$.folder_name");
    }

    /// <summary>
    /// 一次性迁移：schema 重建后从旧 .charts_scan_cache.json 导入（若存在）。
    /// 逐条拆平 + 播种 chart_runtime + 剥离 data 大块。
    /// </summary>
    private void MigrateFromOldCache()
    {
        if (string.IsNullOrEmpty(_oldCachePath) || !System.IO.File.Exists(_oldCachePath))
            return;
        try
        {
            var json = System.IO.File.ReadAllText(_oldCachePath);
            var root = JsonNode.Parse(json)?.AsObject();
            if (root == null) return;
            var chartsNode = root["charts"]?.AsObject();
            if (chartsNode == null) return;
            int count = 0;
            foreach (var kv in chartsNode)
            {
                var obj = kv.Value?.AsObject();
                if (obj == null) continue;
                var bd = JsonNodeToBson(obj).AsDocument;
                if (!bd.ContainsKey("folder_name")) continue;
                bd["_id"] = bd["folder_name"];
                FlattenDoc(bd);

                var chartKey = ComputeChartKey(bd);
                if (!string.IsNullOrEmpty(chartKey) && !_runtime.Exists(Query.EQ("_id", chartKey)))
                {
                    if (bd.TryGetValue("data", out var dataV) && dataV.IsDocument)
                    {
                        var data = dataV.AsDocument;
                        if (data.TryGetValue("_runtime", out var rtV) && rtV.IsDocument)
                        {
                            var rt = rtV.AsDocument;
                            rt["_id"] = chartKey;
                            _runtime.Upsert(rt);
                            _runtimeRevision++;
                        }
                    }
                }
                bd.Remove("data");
                _charts.Upsert(bd);
                count++;
            }
            RebuildAlbumsSongs();
            // 备份旧缓存并删除
            try
            {
                if (!System.IO.File.Exists(_oldCachePath + ".bak"))
                    System.IO.File.Copy(_oldCachePath, _oldCachePath + ".bak");
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 备份旧缓存失败: {ex.Message}");
            }
            try
            {
                System.IO.File.Delete(_oldCachePath);
            }
            catch (Exception ex)
            {
                ThreadSafeLog.PrintErr($"[ChartDb] 删除旧缓存失败: {ex.Message}");
            }
            ThreadSafeLog.Print($"[ChartDb] 已从旧缓存迁移 {count} 张谱面");
        }
        catch (Exception e)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 旧缓存迁移失败: {e.Message}");
        }
    }

    /// <summary>
    /// 修复 albums/songs 子文档 _id 为空（或被归入 __unknown 分组）的谱面记录：
    /// 按 ChartNormalizer 同款规则由名称生成稳定 ID，并重新拆平/重建分组。
    /// 幂等；无异常记录时零写入。
    /// </summary>
    private void RepairEmptyGroupIds()
    {
        lock (_lock)
        {
            int fixedCount = 0;
            foreach (var doc in _charts.FindAll().ToList())
            {
                bool nestedChanged = false;
                foreach (var spec in new[] { ("song", "song_"), ("album", "album_") })
                {
                    if (!doc.TryGetValue(spec.Item1, out var v) || !v.IsDocument) continue;
                    var sub = v.AsDocument;
                    var id = BsonConvert.GetStr(sub, "_id");
                    var name = BsonConvert.GetStr(sub, "name");
                    if (!string.IsNullOrEmpty(name) && (string.IsNullOrEmpty(id) || id.StartsWith("__unknown")))
                    {
                        var synth = spec.Item2 + Sha256Hex16(name);
                        if (id != synth)
                        {
                            sub["_id"] = synth;
                            nestedChanged = true;
                        }
                    }
                }
                var prevSongId = BsonConvert.GetStr(doc, "song_id");
                var prevSongName = BsonConvert.GetStr(doc, "song_name");
                var prevAlbumId = BsonConvert.GetStr(doc, "album_id");
                var prevAlbumName = BsonConvert.GetStr(doc, "album_name");
                var prevSortName = BsonConvert.GetStr(doc, "sort_name");
                var topUnknown = prevAlbumId.StartsWith("__unknown") || prevSongId.StartsWith("__unknown");
                if (!nestedChanged && !topUnknown) continue;
                FlattenDoc(doc);
                var newSongId = BsonConvert.GetStr(doc, "song_id");
                var newAlbumId = BsonConvert.GetStr(doc, "album_id");
                // 仍无法得到有效分组（真正缺 song/album 数据的孤儿）时不写库，避免每次启动重复全量重建
                if (string.IsNullOrEmpty(newSongId) || newSongId.StartsWith("__unknown")
                    || string.IsNullOrEmpty(newAlbumId) || newAlbumId.StartsWith("__unknown"))
                    continue;
                if (BsonConvert.GetStr(doc, "song_name") == prevSongName
                    && BsonConvert.GetStr(doc, "album_name") == prevAlbumName
                    && BsonConvert.GetStr(doc, "sort_name") == prevSortName
                    && newSongId == prevSongId && newAlbumId == prevAlbumId
                    && !nestedChanged)
                    continue;
                _charts.Update(doc);
                fixedCount++;
            }
            if (fixedCount > 0)
            {
                RebuildAlbumsSongs();
                ThreadSafeLog.Print($"[ChartDb] 已修复 {fixedCount} 条谱面分组 id");
            }
        }
    }

    private static string Sha256Hex16(string text)
    {
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(text));
        return Convert.ToHexString(hash).ToLowerInvariant().Substring(0, 16);
    }

    /// <summary>
    /// 一次性迁移：把旧键（file_hash/midi_id）的 chart_runtime 文档重键为 folder_name。
    /// 幂等：已是 folder_name 主键（能直接命中 charts._id）的跳过；无法解析的保留原键（孤儿，无害）。
    /// </summary>
    private void MigrateRuntimeKeys()
    {
        lock (_lock)
        {
            var runtimeDocs = _runtime.FindAll().ToList();
            if (runtimeDocs.Count == 0) return;
            // 一次取全主键集合，集合内判断 O(1)，避免每条 runtime 文档一次索引查询
            var chartKeys = new HashSet<string>();
            foreach (var chartDoc in _charts.Find(Query.All("_id")))
            {
                if (chartDoc.TryGetValue("_id", out var chartIdVal) && chartIdVal.IsString)
                    chartKeys.Add(chartIdVal.AsString);
            }
            var toFix = new List<(string oldKey, string newKey)>();
            foreach (var rt in runtimeDocs)
            {
                var id = rt.TryGetValue("_id", out var idV) && idV.IsString ? idV.AsString : "";
                if (string.IsNullOrEmpty(id)) continue;
                if (chartKeys.Contains(id)) continue; // 已是 folder_name
                var folderName = LookupChartKey(id);
                if (!string.IsNullOrEmpty(folderName) && folderName != id)
                    toFix.Add((id, folderName));
            }
            foreach (var fix in toFix)
            {
                var rt = _runtime.FindById(fix.oldKey);
                if (rt != null)
                {
                    rt["_id"] = fix.newKey;
                    _runtime.Delete(fix.oldKey);
                    _runtime.Upsert(rt);
                }
            }
            if (toFix.Count > 0)
            {
                _runtimeRevision++;
                ThreadSafeLog.Print($"[ChartDb] 已将 {toFix.Count} 条 chart_runtime 文档重键为 folder_name");
            }
        }
    }

    private static BsonValue JsonNodeToBson(JsonNode node)
    {
        if (node == null) return BsonValue.Null;
        if (node is JsonObject obj)
        {
            var d = new BsonDocument();
            foreach (var kv in obj)
                d[kv.Key] = JsonNodeToBson(kv.Value);
            return d;
        }
        if (node is JsonArray arr)
        {
            var a = new BsonArray();
            foreach (var item in arr)
                a.Add(JsonNodeToBson(item));
            return a;
        }
        if (node is JsonValue val)
        {
            if (val.TryGetValue<string>(out var s)) return s;
            if (val.TryGetValue<long>(out var l)) return l;
            if (val.TryGetValue<double>(out var d)) return d;
            if (val.TryGetValue<bool>(out var b)) return b;
            return BsonValue.Null;
        }
        return BsonValue.Null;
    }

    /// <summary>
    /// 从 metadata dict（GDScript 扫描形状）构建 chart BsonDocument 并拆平。
    /// 主键用 folder_name（真正唯一；folder_hash 可能因用户数据命名不规整而撞车）。
    /// </summary>
    private static BsonDocument MetadataDictToDoc(Godot.Collections.Dictionary md)
    {
        var bd = (BsonDocument)BsonConvert.VariantToBson(md);
        if (!bd.ContainsKey("folder_name")) return null;
        bd["_id"] = bd["folder_name"];
        FlattenDoc(bd);
        return bd;
    }

    /// <summary>
    /// 补齐 chart 文档顶层的拆平字段（扫描 dict 已白名单拆平，此处仅补缺省，不覆盖现有值）。
    /// song/album 子文档原样保留（RebuildAlbumsSongs 与 GetChartJson 复用）。
    /// </summary>
    private static void FlattenDoc(BsonDocument doc)
    {
        var fn = BsonConvert.GetStr(doc, "folder_name");
        var idx = fn.IndexOf('_');
        doc["folder_hash"] = idx >= 0 ? fn.Substring(0, idx) : fn;

        // 已拆平文档：补齐缺省字段（不覆盖现有值）
        if (!doc.ContainsKey("midi_id")) doc["midi_id"] = "";
        if (!doc.ContainsKey("file_hash")) doc["file_hash"] = "";
        if (!doc.ContainsKey("hash")) doc["hash"] = "";
        if (!doc.ContainsKey("name")) doc["name"] = "";
        if (!doc.ContainsKey("description")) doc["description"] = "";
        if (!doc.ContainsKey("status")) doc["status"] = "PENDING";
        if (!doc.ContainsKey("artist_name")) doc["artist_name"] = "";
        if (!doc.ContainsKey("artist_url")) doc["artist_url"] = "";
        if (!doc.ContainsKey("uploader_name")) doc["uploader_name"] = "";
        if (!doc.ContainsKey("uploader_id")) doc["uploader_id"] = "";
        if (!doc.ContainsKey("uploader_avatar_url")) doc["uploader_avatar_url"] = "";
        if (!doc.ContainsKey("author_name")) doc["author_name"] = "";
        if (!doc.ContainsKey("coverHash")) doc["coverHash"] = "";
        if (!doc.ContainsKey("uploaded_date")) doc["uploaded_date"] = "";
        if (!doc.ContainsKey("approved_date")) doc["approved_date"] = "";
        if (!doc.ContainsKey("trial_count")) doc["trial_count"] = (long)0;
        if (!doc.ContainsKey("download_count")) doc["download_count"] = (long)0;
        if (!doc.ContainsKey("up_count")) doc["up_count"] = (long)0;
        if (!doc.ContainsKey("down_count")) doc["down_count"] = (long)0;
        if (!doc.ContainsKey("avg_accuracy")) doc["avg_accuracy"] = 0.0;
        if (!doc.ContainsKey("track_presets")) doc["track_presets"] = new BsonArray();

        // 派生分组键：优先子文档，缺省保留现有值（孤儿由 RebuildAlbumsSongs 改写为 __unknown）
        string songId = BsonConvert.GetStr(doc, "song_id");
        string songName = BsonConvert.GetStr(doc, "song_name");
        if (doc.TryGetValue("song", out var sdV) && sdV.IsDocument)
        {
            var s = sdV.AsDocument;
            songId = BsonConvert.GetStr(s, "_id");
            songName = BsonConvert.GetStr(s, "name");
            // song.track：强制为 long（int64），避免 JSON 写入 1.0 这种 float 导致类型不一致。
            // GetSongItemsByAlbum 处也同步支持双类型读取，这里统一落盘为 long 即可保证一致。
            if (s.TryGetValue("track", out var tv))
            {
                long trackVal = 0;
                if (tv.IsInt64) trackVal = tv.AsInt64;
                else if (tv.IsInt32) trackVal = tv.AsInt32;
                else if (tv.IsDouble) trackVal = (long)Math.Round(tv.AsDouble);
                s["track"] = trackVal;
            }
            else
            {
                s["track"] = (long)0;
            }
        }
        string albumId = BsonConvert.GetStr(doc, "album_id");
        string albumName = BsonConvert.GetStr(doc, "album_name");
        if (doc.TryGetValue("album", out var adV) && adV.IsDocument)
        {
            var a = adV.AsDocument;
            albumId = BsonConvert.GetStr(a, "_id");
            albumName = BsonConvert.GetStr(a, "name");
        }
        doc["song_id"] = songId;
        doc["song_name"] = songName;
        doc["album_id"] = albumId;
        doc["album_name"] = albumName;
        doc["sort_name"] = albumName + "\u0001" + songName + "\u0001" + BsonConvert.GetStr(doc, "name");
    }

    /// <summary>
    /// chart 文档 → 轻量 metadata dict（ChartMetadata.from_dict 兼容，不含 data 大块）。
    /// </summary>
    private static Godot.Collections.Dictionary DocToMetadataDict(BsonDocument doc)
    {
        var md = new Godot.Collections.Dictionary();
        md["id"] = BsonConvert.GetStr(doc, "folder_hash");
        foreach (var key in new[] { "folder_name", "path", "json_path", "audio_path", "cover_path", "coverHash", "coverUrl", "is_complete", "audio_entries", "_json_mtime", "_mid_mtime", "_folder_mtime", "midi_id", "file_hash", "hash" })
        {
            if (doc.TryGetValue(key, out var v))
                md[key] = BsonConvert.BsonToVariant(v);
        }
        return md;
    }

    /// <summary>
    /// chart_runtime 的规范主键 = folder_name（doc._id，真正唯一）。
    /// 旧版曾用 file_hash/midi_id（可能撞车互相覆盖配置），已统一为 folder_name。
    /// </summary>
    private static string ComputeChartKey(BsonDocument doc)
    {
        return doc["_id"].AsString;
    }

    private static List<BsonDocument> FilterSearch(List<BsonDocument> docs, string query)
    {
        var kws = query.ToLowerInvariant().Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
        if (kws.Length == 0) return docs;
        // 规范化查询词（全部字段简繁日互搜用）
        var normQuery = NormalizeCore(query);
        var normKws = normQuery.ToLowerInvariant()
            .Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
        var result = docs.Where(d =>
        {
            var name = BsonConvert.GetStr(d, "name").ToLowerInvariant();
            var song = BsonConvert.GetStr(d, "song_name").ToLowerInvariant();
            var album = BsonConvert.GetStr(d, "album_name").ToLowerInvariant();
            var artist = BsonConvert.GetStr(d, "artist_name").ToLowerInvariant();
            var author = BsonConvert.GetStr(d, "author_name").ToLowerInvariant();
            var uploader = BsonConvert.GetStr(d, "uploader_name").ToLowerInvariant();
            var desc = BsonConvert.GetStr(d, "description").ToLowerInvariant();
            // 6 个字段走规范化副本（简繁日互搜）+ 原文匹配兜底；简介保持原文匹配
            var normSong = GetNormField(d, 0);
            var normAuthor = GetNormField(d, 1);
            var normAlbum = GetNormField(d, 2);
            var normArtist = GetNormField(d, 3);
            var normName = GetNormField(d, 4);
            var normUploader = GetNormField(d, 5);
            for (int i = 0; i < kws.Length; i++)
            {
                var kw = kws[i];
                var nkw = i < normKws.Length ? normKws[i] : kw;
                if (!(name.Contains(kw) || normName.Contains(nkw) ||
                      song.Contains(kw) || normSong.Contains(nkw) ||
                      album.Contains(kw) || normAlbum.Contains(nkw) ||
                      artist.Contains(kw) || normArtist.Contains(nkw) ||
                      author.Contains(kw) || normAuthor.Contains(nkw) ||
                      uploader.Contains(kw) || normUploader.Contains(nkw) ||
                      desc.Contains(kw)))
                    return false;
            }
            return true;
        }).ToList();
        if (!_searchDiagLogged)
        {
            _searchDiagLogged = true;
            ThreadSafeLog.Print($"[ChartDb][Norm] 搜索过滤: query='{query}' normQuery='{normQuery}' 命中 {result.Count}/{docs.Count}");
        }
        return result;
    }

    // ========== 简繁日规范化实现 ==========

    /// <summary>
    /// 搜索文本规范化（暴露给 GDScript）：把 简/繁/日 写法归一到简体。
    /// 链式 jp2t→t2s + 常用缺口字修正。词典加载失败时退化原文（搜索=普通匹配，不崩溃）。
    /// </summary>
    public string NormalizeForSearch(string text) => NormalizeCore(text);

    private static string NormalizeCore(string text)
    {
        if (string.IsNullOrEmpty(text)) return text;
        EnsureNormalizer();
        if (_normT2S == null || _normJp2T == null) return text;
        var s = _normT2S.Convert(_normJp2T.Convert(text));
        if (_normFix.Count > 0)
        {
            var sb = new System.Text.StringBuilder(s.Length);
            foreach (var ch in s)
                sb.Append(_normFix.TryGetValue(ch, out var r) ? r : ch);
            s = sb.ToString();
        }
        return s;
    }

    /// <summary>
    /// 懒加载规范化器（须主线程：安卓需 FileAccess 抽取 zstd 到 BaseDirectory/dicts/）。
    /// 触碰 Opencc 类型前必须先确保默认词典就位（见 EnsureDefaultDictInPlace），
    /// 否则其静态构造函数抛异常后类型永久不可用。
    /// </summary>
    private static void EnsureNormalizer()
    {
        if (_normT2S != null) return;
        lock (_normLock)
        {
            if (_normT2S != null) return;
            if (!_normPrimaryTried)
            {
                _normPrimaryTried = true;
                NormLog($"BaseDir={AppContext.BaseDirectory}");
                NormLog($"BaseDir/dicts zstd 已存在={System.IO.File.Exists(System.IO.Path.Combine(AppContext.BaseDirectory, "dicts", "dictionary_maxlength.zstd"))}");
                NormLog($"res:// zstd File.Exists={_resZstdPath.Length > 0 && System.IO.File.Exists(_resZstdPath)}");
                EnsureDefaultDictInPlace();
                if (TryCreateNormalizer()) { return; }
                NormLog("所有加载路径失败，搜索退化为普通匹配");
            }
        }
    }

    /// <summary>
    /// 确保 OpenccNetLib 能加载默认词典 zstd。
    /// 桌面：NuGet contentFiles 已把 zstd 拷到 BaseDirectory/dicts/，直接可用。
    /// 安卓：AppContext.BaseDirectory 为空（程序集从 APK 内存加载），OpenccNetLib 用相对路径
    /// "dicts/..." 解析到进程 CWD（安卓根目录只读）。因此把 zstd 写到可写的 user://files/dicts/，
    /// 并 Directory.SetCurrentDirectory 指到 user://files/，使相对路径命中。
    /// 核心约束：Opencc 静态构造强制加载默认词典，缺失则类型初始化抛异常且永久不可用。
    /// </summary>
    private static void EnsureDefaultDictInPlace()
    {
        var baseTarget = System.IO.Path.Combine(AppContext.BaseDirectory, "dicts", "dictionary_maxlength.zstd");
        if (System.IO.File.Exists(baseTarget)) return;
        if (System.Environment.CurrentManagedThreadId != _mainThreadId)
        {
            NormLog("默认 zstd 缺失且不在主线程，跳过抽取");
            return;
        }
        try
        {
            var resExists = Godot.FileAccess.FileExists("res://CSharp/ChartDb/dicts/dictionary_maxlength.zstd");
            NormLog($"res:// FileExists={resExists}");
            if (!resExists)
            {
                NormLog("res:// zstd 不存在（未导出？Android 导出过滤需含 *.zstd）");
                return;
            }
            using var src = Godot.FileAccess.Open("res://CSharp/ChartDb/dicts/dictionary_maxlength.zstd", Godot.FileAccess.ModeFlags.Read);
            if (src == null) { NormLog("打开 res:// zstd 失败"); return; }
            var buf = src.GetBuffer((long)src.GetLength());
            NormLog($"读入 {buf.Length} 字节");

            // 安卓：BaseDirectory 为空 → 目标目录用可写的 user://，并把 CWD 指过去
            string targetDir;
            if (string.IsNullOrEmpty(AppContext.BaseDirectory))
            {
                var userBase = ProjectSettings.GlobalizePath("user://files/");
                System.IO.Directory.CreateDirectory(userBase);
                targetDir = System.IO.Path.Combine(userBase, "dicts");
                System.IO.Directory.CreateDirectory(targetDir);
                try
                {
                    System.IO.Directory.SetCurrentDirectory(userBase);
                    NormLog($"已设置 CWD={userBase}");
                }
                catch (Exception e) { NormLog($"设置 CWD 失败: {e.Message}"); }
            }
            else
            {
                targetDir = System.IO.Path.Combine(AppContext.BaseDirectory, "dicts");
                System.IO.Directory.CreateDirectory(targetDir);
            }
            var target = System.IO.Path.Combine(targetDir, "dictionary_maxlength.zstd");
            System.IO.File.WriteAllBytes(target, buf);
            NormLog($"已就位 zstd 到 {target} ({buf.Length} 字节)");
        }
        catch (Exception e)
        {
            NormLog($"就位 zstd 失败: {e.Message}");
        }
    }

    /// <summary>主线程延迟帧初始化规范化器（OpenDb 后一帧执行，避开启动主路径卡顿）。</summary>
    private void _DeferredInitNormalizer()
    {
        try { EnsureNormalizer(); }
        catch (Exception e) { ThreadSafeLog.PrintErr($"[ChartDb][Norm] 延迟初始化异常: {e.Message}"); }
        // 词典就绪 → 后台预热全库规范化缓存（缓存被 RebuildAlbumsSongs 清空时按世代号自取消）
        if (_normT2S == null) return;
        try
        {
            lock (_lock)
            {
                if (_charts != null)
                    PrewarmNormCache(_charts.FindAll().ToList());
            }
        }
        catch (Exception e) { ThreadSafeLog.PrintErr($"[ChartDb][Norm] 预热启动失败: {e.Message}"); }
    }

    private static bool TryCreateNormalizer()
    {
        try
        {
            _normT2S = new OpenccNetLib.Opencc("t2s");
            _normJp2T = new OpenccNetLib.Opencc("jp2t");
            return true;
        }
        catch (Exception e)
        {
            NormLog($"new Opencc 失败: {e.Message}");
            _normT2S = null;
            _normJp2T = null;
            return false;
        }
    }

    /// <summary>取某 chart 文档的规范化搜索副本（缓存命中优先，惰性转换）。
    /// 6 个字段转换（简介除外）：谱面名/原曲名/专辑名/歌手/原曲作者/上传者
    /// 都可能含日文（忠于原始的标题、声优名、幻乐团等），统一归一消除「简体搜不到繁体」。
    /// 简介文本太长且无规范化必要，保持原文匹配。</summary>
    private static string GetNormField(BsonDocument doc, int idx)
    {
        var key = doc["_id"].AsString;
        if (_normCache.TryGetValue(key, out var arr)) return arr[idx];
        var fresh = new[]
        {
            NormalizeCore(BsonConvert.GetStr(doc, "song_name")),
            NormalizeCore(BsonConvert.GetStr(doc, "author_name")),
            NormalizeCore(BsonConvert.GetStr(doc, "album_name")),
            NormalizeCore(BsonConvert.GetStr(doc, "artist_name")),
            NormalizeCore(BsonConvert.GetStr(doc, "name")),
            NormalizeCore(BsonConvert.GetStr(doc, "uploader_name")),
        };
        _normCache.TryAdd(key, fresh);
        return fresh[idx];
    }

    /// <summary>后台线程填充全库规范化搜索副本缓存（纯字符串转换：无锁、无场景树/DB 访问）。
    /// 词典须已就绪（_normT2S != null）。世代号变化（RebuildAlbumsSongs 清缓存）时自取消，
    /// 避免旧快照覆盖重建后的新值；转换失败/被打断的缺口由 GetNormField 惰性补上。</summary>
    private static void PrewarmNormCache(List<BsonDocument> docs)
    {
        if (_normT2S == null) return;
        var gen = System.Threading.Volatile.Read(ref _normCacheGen);
        System.Threading.Tasks.Task.Run(() =>
        {
            try
            {
                foreach (var doc in docs)
                {
                    if (System.Threading.Volatile.Read(ref _normCacheGen) != gen) return;
                    var key = doc.TryGetValue("_id", out var idV) ? idV.AsString : "";
                    if (string.IsNullOrEmpty(key) || _normCache.ContainsKey(key)) continue;
                    var fresh = new[]
                    {
                        NormalizeCore(BsonConvert.GetStr(doc, "song_name")),
                        NormalizeCore(BsonConvert.GetStr(doc, "author_name")),
                        NormalizeCore(BsonConvert.GetStr(doc, "album_name")),
                        NormalizeCore(BsonConvert.GetStr(doc, "artist_name")),
                        NormalizeCore(BsonConvert.GetStr(doc, "name")),
                        NormalizeCore(BsonConvert.GetStr(doc, "uploader_name")),
                    };
                    _normCache.TryAdd(key, fresh);
                }
            }
            catch (Exception ex)
            {
                // 后台预热失败不致命，缺口由惰性补上
                ThreadSafeLog.Print($"[ChartDb][Norm] 预热规范化缓存失败: {ex.Message}");
            }
        });
    }

    /// <summary>安卓 APK 内 res:// 词典无法被 .NET File.IO 直读，用 Godot FileAccess 抽取到 user://files/dicts/。</summary>
    private static void TryExtractDictsToUser()
    {
        try
        {
            const string resDir = "res://CSharp/ChartDb/dicts/";
            const string userDir = "user://files/dicts/";
            var userReal = ProjectSettings.GlobalizePath(userDir);
            Godot.DirAccess.MakeDirRecursiveAbsolute(userReal);
            using var da = Godot.DirAccess.Open(resDir);
            if (da == null) return;
            foreach (var f in da.GetFiles())
            {
                if (f.EndsWith(".import")) continue;
                using var src = Godot.FileAccess.Open(resDir + f, Godot.FileAccess.ModeFlags.Read);
                if (src == null) continue;
                var buf = src.GetBuffer((long)src.GetLength());
                using var dst = Godot.FileAccess.Open(userDir + f, Godot.FileAccess.ModeFlags.Write);
                if (dst == null) continue;
                dst.StoreBuffer(buf);
            }
            if (System.IO.Directory.Exists(userReal))
            {
                OpenccNetLib.Opencc.UseDictionaryFromPath(userReal);
                TryCreateNormalizer();
            }
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb][Norm] 抽取词典到 user:// 失败: {ex.Message}");
        }
    }

    /// <summary>
    /// 判断是否孤儿谱面（缺 song/album，或已被归入 __unknown 分组）。
    /// 关键：__unknown 前缀也算孤儿——否则首次归组后文档带非空 __unknown id，
    /// 后续重建会被误当正常文档，用其真实 album/song 子文档覆盖 Unknown 分组名。
    /// </summary>
    private static bool IsOrphanChart(string albumId, string songId)
    {
        if (string.IsNullOrEmpty(albumId) || string.IsNullOrEmpty(songId)) return true;
        if (albumId.StartsWith("__unknown") || songId.StartsWith("__unknown")) return true;
        return false;
    }

    /// <summary>
    /// 从全部 chart 文档重建 albums/songs 派生集合（幂等）。
    /// albums/songs 字段用 JSON 键名（AlbumData/SongData.from_json 直接消费），
    /// 另附聚合字段（song_ids/midi_ids/total_midi_count/earliest_uploaded_date）。
    /// 孤儿（缺 album 或 song）归入 __unknown_album__ / __unknown_song__。
    /// </summary>
    private static string GetAlbumName(BsonDocument doc)
    {
        if (doc.TryGetValue("album", out var albumV) && albumV.IsDocument)
        {
            var name = BsonConvert.GetStr(albumV.AsDocument, "name");
            if (!string.IsNullOrEmpty(name)) return name;
        }
        return BsonConvert.GetStr(doc, "album_name");
    }

    private static string GetSongName(BsonDocument doc)
    {
        if (doc.TryGetValue("song", out var songV) && songV.IsDocument)
        {
            var name = BsonConvert.GetStr(songV.AsDocument, "name");
            if (!string.IsNullOrEmpty(name)) return name;
        }
        return BsonConvert.GetStr(doc, "song_name");
    }

    private static string AlbumSongKey(string albumId, string songName)
        => albumId + "\u0001" + songName;

    private static bool IsSyntheticGroupId(string id, string prefix)
        => id.StartsWith(prefix, StringComparison.Ordinal);

    /// <summary>同组同名选主 ID：真实服务端 ID 优先于本地合成 ID，其次出现谱面数多者，最后按字典序保证稳定。</summary>
    private static string PickCanonicalGroupId(Dictionary<string, int> counts, string syntheticPrefix)
    {
        string best = null;
        int bestCount = -1;
        bool bestSynthetic = true;
        foreach (var id in counts.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            bool synthetic = IsSyntheticGroupId(id, syntheticPrefix);
            int count = counts[id];
            if (best == null
                || (bestSynthetic && !synthetic)
                || (bestSynthetic == synthetic && count > bestCount))
            {
                best = id;
                bestCount = count;
                bestSynthetic = synthetic;
            }
        }
        return best;
    }

    /// <summary>按专辑名分组，对同名多 ID 的专辑给出规范 album_id；仅包含需要合并的名称。</summary>
    private static Dictionary<string, string> BuildAlbumCanonicalMap(List<BsonDocument> docs)
    {
        var idsByName = new Dictionary<string, Dictionary<string, int>>(StringComparer.Ordinal);
        foreach (var doc in docs)
        {
            var albumId = BsonConvert.GetStr(doc, "album_id");
            var songId = BsonConvert.GetStr(doc, "song_id");
            if (IsOrphanChart(albumId, songId)) continue;
            var albumName = GetAlbumName(doc);
            if (string.IsNullOrEmpty(albumName)) continue;
            if (!idsByName.TryGetValue(albumName, out var counts))
            {
                counts = new Dictionary<string, int>(StringComparer.Ordinal);
                idsByName[albumName] = counts;
            }
            counts[albumId] = counts.TryGetValue(albumId, out var c) ? c + 1 : 1;
        }
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var kv in idsByName)
        {
            if (kv.Value.Count <= 1) continue;
            var canonical = PickCanonicalGroupId(kv.Value, "album_");
            if (!string.IsNullOrEmpty(canonical))
                result[kv.Key] = canonical;
        }
        return result;
    }

    /// <summary>按 (album_id, 歌曲名) 分组，对同一专辑内同名多 ID 的歌曲给出规范 song_id；仅包含需要合并的键。</summary>
    private static Dictionary<string, string> BuildSongCanonicalMap(List<BsonDocument> docs)
    {
        var idsByKey = new Dictionary<string, Dictionary<string, int>>(StringComparer.Ordinal);
        foreach (var doc in docs)
        {
            var albumId = BsonConvert.GetStr(doc, "album_id");
            var songId = BsonConvert.GetStr(doc, "song_id");
            if (IsOrphanChart(albumId, songId)) continue;
            var songName = GetSongName(doc);
            if (string.IsNullOrEmpty(songName)) continue;
            var key = AlbumSongKey(albumId, songName);
            if (!idsByKey.TryGetValue(key, out var counts))
            {
                counts = new Dictionary<string, int>(StringComparer.Ordinal);
                idsByKey[key] = counts;
            }
            counts[songId] = counts.TryGetValue(songId, out var c) ? c + 1 : 1;
        }
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var kv in idsByKey)
        {
            if (kv.Value.Count <= 1) continue;
            var canonical = PickCanonicalGroupId(kv.Value, "song_");
            if (!string.IsNullOrEmpty(canonical))
                result[kv.Key] = canonical;
        }
        return result;
    }

    private void RebuildAlbumsSongs(bool prewarm = true)
    {
        // 图表变更 → 规范化搜索副本缓存失效（song_name/author_name 可能被孤儿归组改写）
        _normCache.Clear();
        System.Threading.Interlocked.Increment(ref _normCacheGen); // 后台预热自取消世代号
        var albums = new Dictionary<string, BsonDocument>();
        var songs = new Dictionary<string, BsonDocument>();
        // 两趟遍历共用一份快照：FindAll 每次都把全库反序列化成 BsonDocument，多扫一次就是成百毫秒
        var allDocs = _charts.FindAll().ToList();

        // 同名专辑统一到同一个 album_id（真实服务端 ID 优先于本地合成 ID），改写谱面的 album_id
        var canonicalAlbumIds = BuildAlbumCanonicalMap(allDocs);
        var rewrittenChartDocs = new List<BsonDocument>();
        if (canonicalAlbumIds.Count > 0)
        {
            foreach (var doc in allDocs)
            {
                var albumId = BsonConvert.GetStr(doc, "album_id");
                var songId = BsonConvert.GetStr(doc, "song_id");
                if (IsOrphanChart(albumId, songId)) continue;
                var albumName = GetAlbumName(doc);
                if (string.IsNullOrEmpty(albumName)) continue;
                if (!canonicalAlbumIds.TryGetValue(albumName, out var canonicalId)) continue;
                if (string.IsNullOrEmpty(canonicalId) || canonicalId == albumId) continue;
                doc["album_id"] = canonicalId;
                if (doc.TryGetValue("album", out var albumV) && albumV.IsDocument)
                    albumV.AsDocument["_id"] = canonicalId;
                rewrittenChartDocs.Add(doc);
            }
        }
        // 同一专辑内同名歌曲统一到同一个 song_id（真实服务端 ID 优先于本地合成 ID）
        var canonicalSongIds = BuildSongCanonicalMap(allDocs);
        if (canonicalSongIds.Count > 0)
        {
            foreach (var doc in allDocs)
            {
                var albumId = BsonConvert.GetStr(doc, "album_id");
                var songId = BsonConvert.GetStr(doc, "song_id");
                if (IsOrphanChart(albumId, songId)) continue;
                var songName = GetSongName(doc);
                if (string.IsNullOrEmpty(songName)) continue;
                if (!canonicalSongIds.TryGetValue(AlbumSongKey(albumId, songName), out var canonicalSongId))
                    continue;
                if (string.IsNullOrEmpty(canonicalSongId) || canonicalSongId == songId) continue;
                doc["song_id"] = canonicalSongId;
                if (doc.TryGetValue("song", out var songV) && songV.IsDocument)
                    songV.AsDocument["_id"] = canonicalSongId;
                if (!rewrittenChartDocs.Contains(doc))
                    rewrittenChartDocs.Add(doc);
            }
        }

        foreach (var doc in allDocs)
        {
            var albumId = BsonConvert.GetStr(doc, "album_id");
            var songId = BsonConvert.GetStr(doc, "song_id");
            if (IsOrphanChart(albumId, songId)) continue; // 孤儿单独处理

            if (!albums.ContainsKey(albumId))
            {
                var a = new BsonDocument { ["_id"] = albumId, ["song_ids"] = new BsonArray(), ["total_midi_count"] = (long)0, ["earliest_uploaded_date"] = "" };
                if (doc.TryGetValue("album", out var albumV) && albumV.IsDocument)
                {
                    var ab = albumV.AsDocument;
                    a["name"] = BsonConvert.GetStr(ab, "name");
                    a["abbr"] = BsonConvert.GetStr(ab, "abbr");
                    a["date"] = BsonConvert.GetStr(ab, "date");
                    a["description"] = BsonConvert.GetStr(ab, "description");
                    a["coverHash"] = BsonConvert.GetStr(ab, "coverHash");
                }
                albums[albumId] = a;
            }
            else if (doc.TryGetValue("album", out var albumV2) && albumV2.IsDocument)
            {
                // 合并后的专辑补齐先遇到的谱面缺少的元数据
                var ab = albumV2.AsDocument;
                var existing = albums[albumId];
                foreach (var key in new[] { "name", "abbr", "date", "description", "coverHash" })
                {
                    if (!string.IsNullOrEmpty(BsonConvert.GetStr(existing, key))) continue;
                    var value = BsonConvert.GetStr(ab, key);
                    if (!string.IsNullOrEmpty(value)) existing[key] = value;
                }
            }
            if (!songs.ContainsKey(songId))
            {
                var s = new BsonDocument { ["_id"] = songId, ["album_id"] = albumId, ["albumId"] = albumId, ["midi_ids"] = new BsonArray(), ["name"] = "", ["nameEn"] = "", ["track"] = (long)0, ["description"] = "" };
                if (doc.TryGetValue("song", out var songV) && songV.IsDocument)
                {
                    var sb = songV.AsDocument;
                    s["name"] = BsonConvert.GetStr(sb, "name");
                    s["nameEn"] = BsonConvert.GetStr(sb, "nameEn");
                    s["track"] = BsonConvert.GetLong(sb, "track");
                    s["description"] = BsonConvert.GetStr(sb, "description");
                }
                songs[songId] = s;
            }
            else if (doc.TryGetValue("song", out var songV2) && songV2.IsDocument)
            {
                // 合并后的歌曲补齐先遇到的谱面缺少的元数据
                var sb = songV2.AsDocument;
                var existingSong = songs[songId];
                foreach (var key in new[] { "name", "nameEn", "description" })
                {
                    if (!string.IsNullOrEmpty(BsonConvert.GetStr(existingSong, key))) continue;
                    var value = BsonConvert.GetStr(sb, key);
                    if (!string.IsNullOrEmpty(value)) existingSong[key] = value;
                }
                if (BsonConvert.GetLong(existingSong, "track") == 0)
                {
                    var track = BsonConvert.GetLong(sb, "track");
                    if (track != 0) existingSong["track"] = track;
                }
            }

            var albumDoc = albums[albumId];
            albumDoc["total_midi_count"] = albumDoc["total_midi_count"].AsInt64 + 1;
            var albumSongs = albumDoc["song_ids"].AsArray;
            bool hasSong = false;
            foreach (var x in albumSongs)
                if (x.IsString && x.AsString == songId) { hasSong = true; break; }
            if (!hasSong)
                albumSongs.Add(songId);
            var ud = BsonConvert.GetStr(doc, "uploaded_date");
            if (!string.IsNullOrEmpty(ud))
            {
                var cur = BsonConvert.GetStr(albumDoc, "earliest_uploaded_date");
                if (string.IsNullOrEmpty(cur) || string.CompareOrdinal(ud, cur) < 0)
                    albumDoc["earliest_uploaded_date"] = ud;
            }
            songs[songId]["midi_ids"].AsArray.Add(doc["_id"].AsString);
        }

        // 孤儿 → __unknown 分组（替代 DataManager._ensure_unknown_grouping）
        var unknownAlbum = new BsonDocument
        {
            ["_id"] = "__unknown_album__", ["name"] = "Unknown", ["abbr"] = "",
            ["date"] = "", ["description"] = "", ["coverHash"] = "",
            ["song_ids"] = new BsonArray(), ["total_midi_count"] = (long)0, ["earliest_uploaded_date"] = ""
        };
        var unknownSong = new BsonDocument
        {
            ["_id"] = "__unknown_song__", ["name"] = "Unknown", ["nameEn"] = "",
            ["track"] = (long)0, ["album_id"] = "__unknown_album__", ["albumId"] = "__unknown_album__", ["description"] = "",
            ["midi_ids"] = new BsonArray()
        };
        var anyOrphan = false;
        foreach (var doc in allDocs)
        {
            var albumId = BsonConvert.GetStr(doc, "album_id");
            var songId = BsonConvert.GetStr(doc, "song_id");
            if (!IsOrphanChart(albumId, songId)) continue;
            anyOrphan = true;
            doc["album_id"] = "__unknown_album__";
            doc["album_name"] = "Unknown";
            doc["song_id"] = "__unknown_song__";
            doc["song_name"] = "Unknown";
            doc["sort_name"] = "Unknown\u0001Unknown\u0001" + BsonConvert.GetStr(doc, "name");
            _charts.Upsert(doc);
            unknownAlbum["total_midi_count"] = unknownAlbum["total_midi_count"].AsInt64 + 1;
            var us = unknownAlbum["song_ids"].AsArray;
            bool hasUnknownSong = false;
            foreach (var x in us)
                if (x.IsString && x.AsString == "__unknown_song__") { hasUnknownSong = true; break; }
            if (!hasUnknownSong)
                us.Add("__unknown_song__");
            unknownSong["midi_ids"].AsArray.Add(doc["_id"].AsString);
            var ud = BsonConvert.GetStr(doc, "uploaded_date");
            if (!string.IsNullOrEmpty(ud))
            {
                var cur = BsonConvert.GetStr(unknownAlbum, "earliest_uploaded_date");
                if (string.IsNullOrEmpty(cur) || string.CompareOrdinal(ud, cur) < 0)
                    unknownAlbum["earliest_uploaded_date"] = ud;
            }
        }
        if (anyOrphan)
        {
            albums["__unknown_album__"] = unknownAlbum;
            songs["__unknown_song__"] = unknownSong;
        }

        _db.DropCollection("albums");
        _db.DropCollection("songs");
        BindCollections();
        // 集合重建后是全新文档，逐条 Upsert 会各刷一次盘；包进一个事务只提交一次
        _db.BeginTrans();
        try
        {
            foreach (var doc in rewrittenChartDocs)
                _charts.Update(doc);
            foreach (var kv in albums)
                _albums.Upsert(kv.Value);
            foreach (var kv in songs)
                _songs.Upsert(kv.Value);
            _db.Commit();
        }
        catch (Exception ex)
        {
            ThreadSafeLog.PrintErr($"[ChartDb] 重建 albums/songs 事务失败: {ex.Message}");
            _db.Rollback();
            throw;
        }

        // 规范化缓存已清空 → 后台线程重填（词典就绪时；纯转换，不占主线程）。
        // 增量写入（下载落盘）时没必要为这一次变更把全库重算一遍：缓存是惰性补缺的
        if (prewarm && _normT2S != null)
            PrewarmNormCache(allDocs);
    }
}
