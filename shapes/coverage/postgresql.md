# PostgreSQL 机制清单

<!-- 本页由 tools/coverage_build.py 从 data/postgresql.json 生成，不要手改。 -->

源码版本：`REL_19_0`（提交 `5c839a2a08b9`）。怎么读这张表、数字怎么来的，见 [覆盖分析](README.md)。

- **判定**：两位归类者标签相同就用它，不同就交给裁决者。「目录外」后面跟的是它落在哪个主题。
- **贴合**：这个构形的固定流程、留给实现者写的东西、规则，它都有才算贴合；只沾到问题或只有一半流程算勉强。两位都说贴合才记贴合。
- **第二轮判定、第二轮贴合**：2026-12-25 目录增补到 17 个构形以后，另外两位归类者按新目录重新归的结果，规则同上；前面三列是第一轮（14 个构形）的，没有动。两轮差在哪、能不能直接比，见 [覆盖分析](README.md#2026-12-25-按-17-个构形重新归类)。原始判定在 `data/r2/postgresql.json` 里。
- **第三轮改挂**：2026-12-27 目录又加了 9 个变体（S44 到 S52）以后，没有整份重归，只查了哪些条目该改挂到这几个变体。这一列写的是改挂到哪个变体、贴合还是勉强；「—」表示没有改，仍是第二轮的判定。做法见 [覆盖分析](README.md#2026-12-27-按-9-个新变体补归)。原始判定在 `data/r3/postgresql.json` 里。
- **源码位置**：只列第一个。每条机制的全部位置、两位归类者各自的判定和理由在 `data/postgresql.json` 里。
- 机制的名字和描述是模型读源码后写的，抽查发现细节（数量、函数名、调用位置）常有出入，用之前请回到源码核对。

<a id="pg1"></a>

## PG1 事务、日志与恢复

清点到 42 条，计入 39 条，其中归进 14 个构形 32（82.1%），归进候选 4 条，目录外 3 条。

第二轮（17 个构形）：计入 27 条，其中归进构形 26（96.3%），归进候选 0 条，目录外 1 条。

第三轮（55 个变体）：筛查者点到 1 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG1-01 | WAL 资源管理器表（RmgrData / rmgrlist.h） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/xlog_internal.h:344` |
| PG1-02 | 自定义 WAL 资源管理器注册（RegisterCustomRmgr） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `src/backend/access/transam/rmgr.c:107` |
| PG1-03 | WAL 记录描述函数 rm_desc / rm_identify（rmgrdesc） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/access/rmgrdesc/xactdesc.c:439` |
| PG1-04 | WAL 记录写入的固定流程（XLogBeginInsert / XLogRegister* / XLogInsert） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/backend/access/transam/xloginsert.c:153` |
| PG1-05 | 重放函数的写法（rm_redo，XLogReadBufferForRedo） | 候选 C01 意图日志与可重放的延迟操作 | 贴合 | 裁决 | X15 恢复与对账 · S33 | 勉强 | — | `src/include/access/xlogutils.h:74` |
| PG1-06 | WAL 一致性检查（wal_consistency_checking，rm_mask） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/backend/access/transam/xloginsert.c:654` |
| PG1-07 | 读 WAL 的回调表（XLogReaderRoutine / XL_ROUTINE） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/xlogreader.h:72` |
| PG1-08 | 通用 WAL（GenericXLogStart / RegisterBuffer / Finish） | X06 先验后提交 · S11 | 贴合 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/backend/access/transam/generic_xlog.c:269` |
| PG1-09 | 共享内存子系统回调（ShmemCallbacks / subsystemlist.h） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/include/storage/shmem.h:122` |
| PG1-10 | SLRU：简单 LRU 页缓存（SlruOpts / SimpleLruRequest） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/access/slru.h:115` |
| PG1-11 | 各子系统的生命周期函数，由 xlog.c 逐个硬编码调用（BootStrapXxx / StartupXxx / TrimXxx / CheckPointXxx） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | X02 自注册与装配 · 要新变体 | 勉强 | — | `src/backend/access/transam/xlog.c:7680` |
| PG1-12 | 两阶段提交的资源管理器回调表（twophase_rmgr） | X01 插件 · S02 | 贴合 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/include/access/twophase_rmgr.h:33` |
| PG1-13 | 事务与子事务事件回调（RegisterXactCallback / RegisterSubXactCallback） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 贴合 | — | `src/backend/access/transam/xact.c:3902` |
| PG1-14 | 事务状态栈与 TBLOCK 状态机（TransactionState / TBlockState） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/backend/access/transam/xact.c:160` |
| PG1-15 | 事务结束时各子系统的清理钩子序列（AtEOXact_* / AtCommit_* / AtAbort_*） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | X12 钩子 · S20 | 勉强 | — | `src/backend/access/transam/xact.c:2476` |
| PG1-16 | 并行工作进程的入口与共享内存目录（ParallelContext / InternalParallelWorkers / shm_toc） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `src/backend/access/transam/parallel.c:142` |
| PG1-17 | 并行模式的限制与事务整合（EnterParallelMode / IsInParallelMode / TBLOCK_PARALLEL_INPROGRESS） | X14 上下文契约 · S31 | 贴合 | 一致 | X14 上下文契约 · S31 | 贴合 | — | `src/backend/access/transam/xact.c:1082` |
| PG1-18 | 辅助进程的主函数骨架（xxxMain：信号、sigsetjmp 出错恢复、主循环） | 目录外 · 照抄的样板骨架 | — | 一致 | 目录外 | — | — | `src/backend/postmaster/walwriter.c:90` |
| PG1-19 | 检查点请求队列（RequestCheckpoint / CheckpointerRequest / ForwardSyncRequest） | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `src/backend/postmaster/checkpointer.c:1069` |
| PG1-20 | 异步提交与 WAL 写进程的接力（synchronous_commit / XLogSetAsyncXactLSN / XLogBackgroundFlush） | X11 异步与延后 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/transam/xlog.c:2639` |
| PG1-21 | 恢复读 WAL 的来源切换（XLogSource：ARCHIVE / PG_WAL / STREAM） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/transam/xlogrecovery.c:216` |
| PG1-22 | 归档状态文件交接（archive_status 的 .ready / .done） | X11 异步与延后 · S21 | 勉强 | 一致 | X15 恢复与对账 · S34 | 勉强 | — | `src/backend/access/transam/xlogarchive.c:445` |
| PG1-23 | 归档模块回调表（ArchiveModuleCallbacks / _PG_archive_module_init） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/archive/archive_module.h:43` |
| PG1-24 | 基础备份的输出接收器链（bbsink / bbsink_ops） | 候选 C11 堆叠委托 | 贴合 | 一致 | X12 钩子 · S41 | 贴合 | — | `src/include/backup/basebackup_sink.h:120` |
| PG1-25 | 基础备份目标类型（BaseBackupAddTarget / BaseBackupTargetType） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `src/backend/backup/basebackup_target.c:61` |
| PG1-26 | 在线备份的起止协议（do_pg_backup_start / do_pg_backup_stop / BackupState） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/transam/xlog.c:9020` |
| PG1-27 | WAL 汇总文件与增量备份（walsummarizer / BlockRefTable / basebackup_incremental） | X04 对接 · S07 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/postmaster/walsummarizer.c:1351` |
| PG1-28 | 按 LSN 等待（WaitLSNType / WaitForLSN / WaitLSNWakeup） | X11 异步与延后 | 勉强 | 一致 | 不计入 | — | — | `src/include/access/xlogwait.h:36` |
| PG1-29 | wal_level=minimal 下跳过新关系文件的 WAL（RelationNeedsWAL / 提交时同步） | X11 异步与延后 · S19 | 勉强 | 一致 | X11 异步与延后 · S19 | 勉强 | — | `src/backend/access/transam/README:750` |
| PG1-30 | 检查点延迟标志（PGPROC.delayChkptFlags：DELAY_CHKPT_START / COMPLETE / IN_COMMIT） | X10 发布与下线 · S16 | 勉强 | 裁决 | X10 发布与下线 · S16 | 勉强 | — | `src/include/storage/proc.h:145` |
| PG1-31 | 提交、快照与 XID 发布的互锁规矩（ProcArrayEndTransaction / XidGenLock / latestCompletedXid） | 目录外 · 并发与等待的规矩 | — | 一致 | 不计入 | — | — | `src/backend/access/transam/README:224` |
| PG1-32 | 事务号分配流程与回卷保护（GetNewTransactionId / SetTransactionIdLimit） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/access/transam/varsup.c:68` |
| PG1-33 | SLRU 子系统的『清零页』与『截断』WAL 记录（ZEROPAGE / TRUNCATE） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/include/access/clog.h:53` |
| PG1-34 | 只改『提示位』不写 WAL 的规矩（MarkBufferDirtyHint / XLogSaveBufferForHint） | X14 上下文契约 · S31 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/access/transam/README:634` |
| PG1-35 | 文件系统动作的 WAL 规则（先做后记 / 先记后做，README「Write-Ahead Logging for Filesystem Actions」） | X11 异步与延后 · S19 | 勉强 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/backend/access/transam/README:671` |
| PG1-36 | 两阶段事务的状态数据生命周期（GlobalTransaction / TwoPhaseState / pg_twophase） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/access/transam/twophase.c:1843` |
| PG1-37 | 恢复目标与停止点（recovery_target_*，recoveryStopsBefore / recoveryStopsAfter） | X01 插件 · S03 | 勉强 | 一致 | 不计入 | — | — | `src/include/access/xlogrecovery.h:28` |
| PG1-38 | 恢复的暂停与提升触发（recoveryPausesHere / promote / 信号文件） | X11 异步与延后 · S21 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/access/transam/xlogrecovery.c:2917` |
| PG1-39 | 重放时对缺页的容忍表（invalid_page_tab / log_invalid_page / XLogCheckInvalidPages） | X11 异步与延后 · S19 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/transam/xlogutils.c:101` |
| PG1-40 | 启动阶段的进度日志（begin_startup_progress_phase / ereport_startup_progress） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/postmaster/startup.h:18` |
| PG1-41 | 时间线历史文件与时间线切换（timeline.c / TimeLineHistoryEntry） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/access/transam/timeline.c:77` |
| PG1-42 | 恢复期间对事务的模拟（KnownAssignedXids / RecordKnownAssignedTransactionIds） | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/access/transam/README:892` |

<a id="pg2"></a>

## PG2 表与索引的存取方法

清点到 61 条，计入 53 条，其中归进 14 个构形 41（77.4%），归进候选 3 条，目录外 9 条。

第二轮（17 个构形）：计入 45 条，其中归进构形 42（93.3%），归进候选 1 条，目录外 2 条。

第三轮（55 个变体）：筛查者点到 2 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG2-01 | 索引存取方法的函数表（IndexAmRoutine 与 amhandler） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/amapi.h:233` |
| PG2-02 | 表存取方法的函数表（TableAmRoutine 与 table_ 包装函数） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/tableam.h:321` |
| PG2-03 | 抽样方法的函数表（TsmRoutine 与 TABLESAMPLE handler） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/tsmapi.h:56` |
| PG2-04 | 操作符类的策略号与支持函数号（amstrategies / amsupport / *_PROC） | X01 插件 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/nbtree.h:717` |
| PG2-05 | 操作符类检查函数（amvalidate / xxxvalidate） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/access/index/amapi.c:187` |
| PG2-06 | 索引 AM 能力标志与属性接口（amcanorder 等 / IndexAMProperty） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/include/access/amapi.h:38` |
| PG2-07 | 索引扫描的生命周期与 IndexScanDesc 约定（ambeginscan/amrescan/amgettuple/amgetbitmap/amendscan） | X01 插件 · S01 | 贴合 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/include/access/relscan.h:160` |
| PG2-08 | 并行扫描三件套（estimate / initialize / reinitialize 共享描述符） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/relscan.h:85` |
| PG2-09 | 建索引：ambuild 与 table_index_build_scan 的回调配合（IndexBuildCallback） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/include/access/tableam.h:303` |
| PG2-10 | 插入索引条目与唯一性检查（aminsert / IndexUniqueCheck / TU_UpdateIndexes） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/access/genam.h:126` |
| PG2-11 | VACUUM 清索引的回调接口（ambulkdelete / amvacuumcleanup / IndexBulkDeleteCallback） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/include/access/genam.h:96` |
| PG2-12 | VACUUM 主流程（vacuum → vacuum_rel → table_relation_vacuum → heap_vacuum_rel 的分阶段循环） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/commands/vacuum.c:494` |
| PG2-13 | 并行 vacuum 清索引（amparallelvacuumoptions / VACUUM_OPTION_PARALLEL_* / vacuumparallel.c） | X04 对接 · S06 | 贴合 | 裁决 | X04 对接 · S06 | 勉强 | — | `src/include/commands/vacuum.h:47` |
| PG2-14 | 并行建索引（CreateParallelContext + PARALLEL_KEY_* + *_parallel_build_main） | X01 插件 · S02 | 勉强 | 一致 | 目录外 | — | — | `src/backend/access/nbtree/nbtsort.c:65` |
| PG2-15 | 页面修改的 WAL 写入与重放（rmgr 表 + 临界区写日志 + xxx_redo + xxx_mask） | X01 插件 | 勉强 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/include/access/rmgrlist.h:39` |
| PG2-16 | 可见性映射表 VM 位的维护规矩（VISIBILITYMAP_ALL_VISIBLE / ALL_FROZEN） | 目录外 · 缓存与失效 | — | 裁决 | X17 缓存与失效 · S39 | 勉强 | — | `src/include/access/visibilitymapdefs.h:20` |
| PG2-17 | HOT 更新与页内剪枝（README.HOT：HEAP_ONLY_TUPLE / heap_page_prune_and_freeze） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/access/htup_details.h:328` |
| PG2-18 | 行级锁的两层机制（README.tuplock：xmax 加 infomask 加 MultiXact 加 LockTuple） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/access/heap/heapam.c:134` |
| PG2-19 | 按快照种类分派的堆行可见性判断（HeapTupleSatisfiesVisibility 与 HeapTupleSatisfies*） | X01 插件 · S02 | 勉强 | 一致 | 不计入 | — | — | `src/include/utils/snapshot.h:46` |
| PG2-20 | 索引删条目前向表 AM 问死活（table_index_delete_tuples / TM_IndexDeleteOp） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/access/tableam.h:266` |
| PG2-21 | 存储参数（reloptions）的分类登记与解析（relopt_kind / add_reloption_kind / build_reloptions / amoptions） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 贴合 | — | `src/include/access/reloptions.h:39` |
| PG2-22 | 操作符类自己的选项（amoptsprocnum / index_opclass_options / local_relopts） | X03 表驱动 · S28 | 勉强 | 一致 | X03 表驱动 · S28 | 贴合 | — | `src/backend/access/index/indexam.c:1016` |
| PG2-23 | 策略号与比较类型的互译（amtranslatestrategy / amtranslatecmptype） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `src/include/access/amapi.h:107` |
| PG2-24 | 表 AM 复用的 TOAST 写入助手（toast_helper.c 的 toast_tuple_* 流程） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/table/toast_helper.c:41` |
| PG2-25 | TOAST 压缩方法的编号与分派（attcompression 字符、ToastCompressionId、toast_compress_datum） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/access/toast_compression.h:39` |
| PG2-26 | 变长字段的外部形态分派（VARTAG_ONDISK / INDIRECT / EXPANDED 与 detoast 流程） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/varatt.h:90` |
| PG2-27 | ANALYZE 按类型取统计（pg_type.typanalyze / VacAttrStats.compute_stats） | X01 插件 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/commands/vacuum.h:135` |
| PG2-28 | ANALYZE 取样行的来源函数（AcquireSampleRowsFunc 与 scan_analyze_next_block/tuple） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `src/backend/commands/analyze.c:116` |
| PG2-29 | 重写整张表（REPACK/CLUSTER：make_new_heap → table_relation_copy_for_cluster → finish_heap_swap） | X06 先验后提交 · S11 | 贴合 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/commands/repack.c:510` |
| PG2-30 | 系统目录的统一扫描入口（systable_beginscan / getnext / endscan） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/access/index/genam.c:388` |
| PG2-31 | 按锁级别打开和关闭关系（relation_open / table_open / index_open 与 NoLock 惯例） | X14 上下文契约 · S31 | 勉强 | 裁决 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/access/common/relation.c:48` |
| PG2-32 | GIN 通用树的回调表（GinBtreeData：条目树与数据树共用同一套插入下降与分裂流程） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/gin_private.h:147` |
| PG2-33 | 长命令的进度汇报（pgstat_progress_* 与 ambuildphasename） | 目录外 · 进度、指标与旁路信息 | — | 一致 | 目录外 | — | — | `src/include/access/amapi.h:175` |
| PG2-34 | 用 ReadStream 异步预读（read_stream_begin_relation + 回调决定下一块） | X09 数据流图 · P03 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/access/nbtree/nbtree.c:1355` |
| PG2-35 | 可串行化隔离的谓词锁配合（ampredlocks / PredicateLock* / CheckForSerializableConflictIn） | X04 对接 · S06 | 勉强 | 裁决 | X04 对接 · S06 | 勉强 | — | `src/backend/access/nbtree/nbtree.c:144` |
| PG2-36 | 索引的空闲页管理（RecordFreeIndexPage / GetFreeIndexPage 与 indexfsm） | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/backend/access/nbtree/nbtpage.c:908` |
| PG2-37 | 索引页的统一布局约定（页尾 special 空间的 XxxPageOpaqueData 加元页 magic 加 checkpage） | 候选 C02 读入即校验 | 勉强 | 一致 | 候选 C02 读入即校验 | 勉强 | — | `src/backend/access/nbtree/nbtpage.c:1159` |
| PG2-38 | 扫描与 VACUUM 之间的清理锁互锁（cleanup lock / 持 pin 到访问堆结束） | X10 发布与下线 · S16 | 勉强 | 一致 | X10 发布与下线 · S16 | 勉强 | — | `src/backend/access/nbtree/nbtpage.c:1147` |
| PG2-39 | 测试用的注入点（INJECTION_POINT 宏，用于卡住并发窗口） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/backend/access/nbtree/nbtinsert.c:1258` |
| PG2-40 | 结果元组接收器（DestReceiver 的 printtup / printsimple 实现） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/tcop/dest.h:115` |
| PG2-41 | 跨多次插入复用的索引私有缓存（IndexInfo.ii_AmCache 与 aminsertcleanup） | 候选 C06 惰性物化 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/access/index/indexam.c:242` |
| PG2-42 | 系统目录行的原地更新协议（heap_inplace_lock / heap_inplace_update_and_unlock / heap_inplace_unlock） | 不计入 | — | 裁决 | X06 先验后提交 · S11 | 勉强 | — | `src/backend/access/heap/heapam.c:6548` |
| PG2-43 | 堆行增删改的固定步骤（先钉 VM 页、再锁堆页、临界区内改页写日志） | 目录外 · 并发与等待的规矩 | — | 裁决 | X06 先验后提交 · S11 | 勉强 | — | `src/backend/access/heap/heapam.c:2007` |
| PG2-44 | 推测插入的三步（HEAP_INSERT_SPECULATIVE → heap_finish_speculative / heap_abort_speculative） | X06 先验后提交 · S10 | 贴合 | 一致 | X06 先验后提交 · S10 | 勉强 | — | `src/include/access/tableam.h:1477` |
| PG2-45 | 为新行找页和扩表（RelationGetBufferForTuple、BulkInsertState、HEAP_INSERT_SKIP_FSM） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/access/heap/hio.c:503` |
| PG2-46 | 堆页空闲空间图（FSM）的更新时机 | 目录外 · 缓存与失效 | — | 裁决 | 不计入 | — | — | `src/backend/access/heap/hio.c:739` |
| PG2-47 | 重写整张堆时保持更新链的三步接口（begin_heap_rewrite / rewrite_heap_tuple / end_heap_rewrite） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/access/heap/rewriteheap.c:235` |
| PG2-48 | VACUUM 防回卷的 failsafe 模式（lazy_check_wraparound_failsafe / VacuumFailsafeActive） | X07 重试与升级 · S12 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/heap/vacuumlazy.c:193` |
| PG2-49 | VACUUM 截断表尾时的锁让步（ConditionalLockRelation 与 count_nondeletable_pages 的让路检查） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/access/heap/vacuumlazy.c:179` |
| PG2-50 | 按成本限速并检查中断的 vacuum_delay_point（VACUUM/ANALYZE 各 AM 的长循环里都要调） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S47 按键限速 · 勉强 | `src/backend/commands/vacuum.c:2458` |
| PG2-51 | 并发重写表时追上期间的改动（REPACK CONCURRENTLY：解码 worker + 分两轮追赶 + 加排他锁后补最后一批） | X06 先验后提交 · S11 | 勉强 | 一致 | 不计入 | — | — | `src/backend/commands/repack.c:3161` |
| PG2-52 | 页分裂分两步并留未完成标记，下次进来补完（INCOMPLETE_SPLIT / F_FOLLOW_RIGHT / BEING_SPLIT） | 目录外 · 先记后做与断点接续 | — | 一致 | X15 恢复与对账 · S34 | 勉强 | — | `src/backend/access/nbtree/nbtinsert.c:2272` |
| PG2-53 | 扫描与分裂、vacuum 并发时靠右链追赶（right-link、high key、NSN、vacuum cycle ID） | 目录外 · 并发与等待的规矩 | — | 裁决 | 不计入 | — | — | `src/backend/access/nbtree/nbtsearch.c:242` |
| PG2-54 | 被删页的回收时机：留墓碑直到旧快照全部消失（deleted XID / safexid / REDIRECT 元组） | X10 发布与下线 · S15 | 贴合 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `src/backend/access/nbtree/nbtpage.c:2692` |
| PG2-55 | 索引条目的 LP_DEAD 提示位（kill_prior_tuple → killedItems → xxx_killitems，且页 LSN 变了就不标） | 目录外 · 缓存与失效 | — | 裁决 | X11 异步与延后 · S19 | 勉强 | — | `src/include/access/relscan.h:160` |
| PG2-56 | 先攒后并的缓冲（GIN fastupdate 待处理列表 pending list 与 ginInsertCleanup） | X11 异步与延后 | 勉强 | 一致 | 不计入 | — | — | `src/backend/access/gin/ginfast.c:219` |
| PG2-57 | BRIN 未概要化页范围的三种补做触发（vacuum、用户函数、autovacuum 工作队列 AVW_BRINSummarizeRange） | X11 异步与延后 · S21 | 勉强 | 一致 | X11 异步与延后 | 勉强 | — | `src/backend/access/brin/brin.c:413` |
| PG2-58 | redo 函数的固定模板（xxx_redo 的 switch、opCtx 内存上下文、XLogReadBufferForRedo 返回值分派、记录结构配 SizeOfXxx） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 裁决 | X15 恢复与对账 · S33 | 勉强 | — | `src/backend/access/nbtree/nbtxlog.c:1004` |
| PG2-59 | 并行表扫描的分块领取（table_block_parallelscan_nextpage：按 chunk 分配并在尾部缩小） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/access/table/tableam.c:42` |
| PG2-60 | TupleDesc 的使用规矩（tdrefcount 引用计数、populate_compact_attribute、TupleDescFinalize） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/access/tupdesc.h:243` |
| PG2-61 | 无 WAL 索引页的假 LSN（RelationNeedsWAL 分支与 XLogGetFakeLSN / GistBuildLSN） | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/backend/access/nbtree/nbtinsert.c:1333` |

<a id="pg3"></a>

## PG3 存储、锁与进程间协作

清点到 51 条，计入 41 条，其中归进 14 个构形 34（82.9%），归进候选 1 条，目录外 6 条。

第二轮（17 个构形）：计入 31 条，其中归进构形 29（93.5%），归进候选 0 条，目录外 2 条。

第三轮（55 个变体）：筛查者点到 1 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG3-01 | 共享内存子系统回调表（ShmemCallbacks / subsystemlist.h） | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/include/storage/shmem.h:122` |
| PG3-02 | AIO 方法表（IoMethodOps / io_method） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 | 勉强 | — | `src/include/storage/aio_internal.h:262` |
| PG3-03 | AIO 完成回调（PgAioHandleCallbacks / PGAIO_HCB_*） | X11 异步与延后 · S18 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `src/include/storage/aio.h:213` |
| PG3-04 | AIO 目标（PgAioTargetInfo / PGAIO_TID_*） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/storage/aio.h:158` |
| PG3-05 | 存储管理器开关（f_smgr / smgrsw） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/storage/smgr/smgr.c:88` |
| PG3-06 | 缓冲区访问规矩：pin 与内容锁（buffer README） | X14 上下文契约 · S31 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/storage/buffer/bufmgr.c:881` |
| PG3-07 | 缓冲区头部状态与内部锁分层（BufferDesc / BM_LOCKED / 映射锁） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/storage/buf_internals.h:326` |
| PG3-08 | 缓冲区环形策略（BufferAccessStrategy / BAS_*） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `src/include/storage/bufmgr.h:34` |
| PG3-09 | 读流（ReadStream / ReadStreamBlockNumberCB） | X09 数据流图 · P03 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/storage/read_stream.h:78` |
| PG3-10 | 批量写关系（BulkWriteState / smgr_bulk_*） | 不计入 | — | 裁决 | 不计入 | — | — | `src/include/storage/bulk_write.h:33` |
| PG3-11 | 标准页布局与页特殊区（PageHeaderData / PageInit / special space） | 目录外 · 公共外形与私有区 | — | 一致 | 不计入 | — | — | `src/include/storage/bufpage.h:520` |
| PG3-12 | 同步请求处理器表（SyncOps / syncsw / SyncRequestHandler） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/storage/sync/sync.c:85` |
| PG3-13 | 资源所有者资源类型（ResourceOwnerDesc） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 贴合 | — | `src/include/utils/resowner.h:91` |
| PG3-14 | LWLock 命名清单与生成（lwlocklist.h / generate-lwlocknames.pl） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/storage/lwlocklist.h:36` |
| PG3-15 | 四种锁的分工与使用规矩（Spinlock / LWLock / 常规锁 / SIReadLock） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/storage/lmgr/README:3` |
| PG3-16 | 常规锁的锁方法与冲突表（LockMethodData / LockMethods） | X03 表驱动 · 要新变体 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `src/include/storage/lock.h:111` |
| PG3-17 | 可加锁对象类型（LockTagType / SET_LOCKTAG_* / DescribeLockTag） | X01 插件 · S02 | 勉强 | 一致 | 目录外 | — | — | `src/include/storage/locktag.h:35` |
| PG3-18 | SIGUSR1 复用：ProcSignalReason 与 procsignal 屏障（ProcSignalBarrierType） | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 贴合 | — | `src/include/storage/procsignal.h:32` |
| PG3-19 | 共享失效消息种类（SharedInvalidationMessage / sinval） | X12 钩子 · S20 | 勉强 | 一致 | X17 缓存与失效 · S39 | 勉强 | — | `src/include/storage/sinval.h:134` |
| PG3-20 | 向 postmaster 发信号的原因表（PMSignalReason） | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 贴合 | — | `src/include/storage/pmsignal.h:35` |
| PG3-21 | Latch 等待循环（SetLatch / ResetLatch / WaitLatch） | 目录外 · 并发与等待的规矩 | — | 裁决 | X11 异步与延后 · S21 | 勉强 | — | `src/include/storage/latch.h:48` |
| PG3-22 | 条件变量等待循环（ConditionVariable） | 目录外 · 并发与等待的规矩 | — | 裁决 | 不计入 | — | — | `src/include/storage/condition_variable.h:56` |
| PG3-23 | 退出与出错清理回调（on_shmem_exit / before_shmem_exit / PG_ENSURE_ERROR_CLEANUP） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/storage/ipc.h:47` |
| PG3-24 | 动态共享内存后端实现（dsm_impl_op / dynamic_shared_memory_type） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 | 勉强 | — | `src/backend/storage/ipc/dsm_impl.c:160` |
| PG3-25 | 共享内存目录（shm_toc：estimate / insert / lookup 三段式） | X02 自注册与装配 · 要新变体 | 勉强 | 裁决 | 不计入 | — | — | `src/include/storage/shm_toc.h:34` |
| PG3-26 | 动态共享内存上的哈希表参数（dshash_parameters） | X01 插件 · S01 | 勉强 | 一致 | 不计入 | — | — | `src/include/lib/dshash.h:54` |
| PG3-27 | dynahash 建表标志（HASHCTL / hash_create 的 HASH_* 标志） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/utils/hsearch.h:64` |
| PG3-28 | 信号量平台实现（pg_sema.h 接口 / sysv_sema / posix_sema / win32_sema） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/storage/pg_sema.h:53` |
| PG3-29 | 主共享内存段平台实现（pg_shmem.h / PGSharedMemoryCreate） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/storage/pg_shmem.h:88` |
| PG3-30 | 自旋锁的平台实现（s_lock.h 的 TAS / HAS_TEST_AND_SET 分平台块） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 | 勉强 | — | `src/include/storage/s_lock.h:127` |
| PG3-31 | 索引访问方法的谓词锁与串行化冲突检查钩子（SSI hooks） | 目录外 · 某个领域特有的设计 | — | 一致 | 目录外 | — | — | `src/include/storage/predicate.h:67` |
| PG3-32 | AIO 发起方使用流程（pgaio_io_acquire → 注册回调 → 下发 → 等待 PgAioWaitRef） | X11 异步与延后 · S18 | 贴合 | 一致 | X11 异步与延后 · S18 | 贴合 | — | `src/backend/storage/aio/aio.c:162` |
| PG3-33 | 常规锁获取与等待主流程（LockAcquire → WaitOnLock → ProcSleep → DeadLockCheck） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/storage/lmgr/lock.c:838` |
| PG3-34 | 恢复冲突原因（RecoveryConflictReason） | X11 异步与延后 · S21 | 贴合 | 裁决 | X11 异步与延后 · S21 | 勉强 | — | `src/include/storage/standby.h:34` |
| PG3-35 | 事务结束收尾钩子（AtEOXact_Buffers / _Files / _SMgr / _Aio / _LocalBuffers） | X12 钩子 · S20 | 勉强 | 裁决 | X12 钩子 · S20 | 勉强 | — | `src/backend/access/transam/xact.c:2476` |
| PG3-36 | 等待事件上报（pgstat_report_wait_start / WAIT_EVENT_*） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/storage/file/fd.c:2087` |
| PG3-37 | 命名动态共享内存注册表（GetNamedDSMSegment / GetNamedDSA / GetNamedDSHash） | 候选 C06 惰性物化 | 勉强 | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `src/backend/storage/ipc/dsm_registry.c:190` |
| PG3-38 | 索引空闲页登记（indexfsm：GetFreeIndexPage / RecordFreeIndexPage / IndexFreeSpaceMapVacuum） | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/include/storage/indexfsm.h:20` |
| PG3-39 | 虚拟文件描述符（fd.c 的 VFD / File） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/storage/file/fd.c:200` |
| PG3-40 | 事务内登记的临时文件句柄（AllocateFile / AllocateDir / OpenTransientFile / OpenPipeStream） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 贴合 | — | `src/backend/storage/file/fd.c:2631` |
| PG3-41 | 临时文件三层（OpenTemporaryFile / BufFile / FileSet 与 SharedFileSet） | 不计入 | — | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/storage/file/buffile.c:194` |
| PG3-42 | 持久化文件操作（durable_rename / durable_unlink / fsync_fname） | X06 先验后提交 · S11 | 勉强 | 一致 | 不计入 | — | — | `src/backend/storage/file/fd.c:786` |
| PG3-43 | 检查点延迟标志（PGPROC.delayChkptFlags：DELAY_CHKPT_START / COMPLETE / IN_COMMIT） | X10 发布与下线 · S16 | 勉强 | 一致 | X10 发布与下线 · S16 | 勉强 | — | `src/include/storage/proc.h:145` |
| PG3-44 | PGPROC 池与进程分类（ProcGlobal 的各条 freeProcs / NUM_AUXILIARY_PROCS） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `src/include/storage/proc.h:533` |
| PG3-45 | 屏障分阶段同步（Barrier / BarrierArriveAndWait） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/storage/barrier.h:38` |
| PG3-46 | 共享内存消息队列（shm_mq 单发单收协议） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/storage/shm_mq.h:52` |
| PG3-47 | WaitEventSet 平台实现（epoll / kqueue / poll / win32 四套 WaitEventSetWaitBlock） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/backend/storage/ipc/waiteventset.c:1184` |
| PG3-48 | 空闲空间图作为提示（FSM：GetPageWithFreeSpace / RecordPageWithFreeSpace / FreeSpaceMapVacuum） | 目录外 · 缓存与失效 | — | 一致 | 不计入 | — | — | `src/include/storage/freespace.h:23` |
| PG3-49 | 共享缓冲区与本地缓冲区双路径（BufferIsLocal / localbuf.c） | X01 插件 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `src/backend/storage/buffer/localbuf.c:119` |
| PG3-50 | 侵入式容器：节点嵌在使用者结构里（dlist_node / slist_node / pairingheap_node / RBTNode） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/lib/ilist.h:136` |
| PG3-51 | 页校验和的多 CPU 变体（checksum_block_internal.h 被多次 #include + 运行期选择） | X04 对接 · S06 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/storage/page/checksum.c:33` |

<a id="pg4"></a>

## PG4 进程模型、连接协议、配置与错误处理

清点到 69 条，计入 60 条，其中归进 14 个构形 54（90.0%），归进候选 1 条，目录外 5 条。

第二轮（17 个构形）：计入 50 条，其中归进构形 45（90.0%），归进候选 0 条，目录外 5 条。

第三轮（55 个变体）：筛查者点到 8 条，改挂到新变体 4 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG4-01 | 进程类型清单（proctypelist.h 的 PG_PROCTYPE） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/postmaster/proctypelist.h:39` |
| PG4-02 | postmaster 启动子进程（postmaster_child_launch 与 EXEC_BACKEND 参数传递） | X04 对接 · 要新变体 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/backend/postmaster/launch_backend.c:205` |
| PG4-03 | 子进程槽位池（PMChild / pmchild_pools） | 候选 C21 保证前进的预留池 | 贴合 | 裁决 | 不计入 | — | — | `src/backend/postmaster/pmchild.c:46` |
| PG4-04 | postmaster 状态机与主循环（PMState / ServerLoop / PMSIGNAL） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/backend/postmaster/postmaster.c:353` |
| PG4-05 | 后台工作进程接口（BackgroundWorker / RegisterBackgroundWorker） | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/include/postmaster/bgworker.h:96` |
| PG4-06 | 辅助进程公共开头与主循环中断处理（AuxiliaryProcessMainCommon / interrupt.c） | 目录外 · 照抄的样板骨架 | — | 裁决 | 目录外 | — | — | `src/backend/postmaster/auxprocess.c:41` |
| PG4-07 | 中断处理（CHECK_FOR_INTERRUPTS / HOLD_INTERRUPTS / 临界区） | X11 异步与延后 · S19 | 勉强 | 一致 | X11 异步与延后 · S19 | 勉强 | — | `src/include/miscadmin.h:125` |
| PG4-08 | 连接建立流程（BackendMain / BackendInitialize / ProcessStartupPacket / InitPostgres） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `src/backend/tcop/backend_startup.c:89` |
| PG4-09 | 客户端命令循环（PostgresMain 与前端/后端协议消息分派） | 不计入 | — | 裁决 | X03 表驱动 · S24 | 勉强 | — | `src/backend/tcop/postgres.c:4278` |
| PG4-10 | 通信方法表（PQcommMethods / PqCommMethods） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/libpq/libpq.h:44` |
| PG4-11 | 协议消息装配（pq_beginmessage / pq_send* / pq_endmessage 与 PqMsg_ 常量） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/libpq/pqformat.c:88` |
| PG4-12 | 结果去向表（DestReceiver 与 CommandDest） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/tcop/dest.h:113` |
| PG4-13 | Portal 执行策略（PortalStrategy / ChoosePortalStrategy） | X01 插件 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `src/backend/tcop/pquery.c:206` |
| PG4-14 | 命令标签清单（cmdtaglist.h 的 PG_CMDTAG） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/tcop/cmdtaglist.h:207` |
| PG4-15 | 工具语句分派（ProcessUtility / standard_ProcessUtility / ProcessUtility_hook） | X12 钩子 · S22 | 勉强 | 裁决 | X12 钩子 · S41 | 勉强 | — | `src/backend/tcop/utility.c:501` |
| PG4-16 | 认证方法（UserAuth 与 ClientAuthentication 分派） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/libpq/hba.h:25` |
| PG4-17 | SASL 认证机制表（pg_be_sasl_mech 与 CheckSASLAuth） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/libpq/sasl.h:46` |
| PG4-18 | OAuth 验证器模块（OAuthValidatorCallbacks / _PG_oauth_validator_module_init） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/libpq/oauth.h:90` |
| PG4-19 | 配置参数定义表（guc_parameters.dat 与 gen_guc_tables.pl） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 贴合 | — | `src/backend/utils/misc/guc_parameters.dat:61` |
| PG4-20 | GUC 钩子（check_hook / assign_hook / show_hook） | X01 插件 · S01 | 勉强 | 裁决 | X03 表驱动 · S28 | 勉强 | — | `src/include/utils/guc.h:183` |
| PG4-21 | 扩展自定义配置参数（DefineCustom*Variable / MarkGUCPrefixReserved） | X02 自注册与装配 · S32 | 勉强 | 一致 | X03 表驱动 · S28 | 贴合 | — | `src/include/utils/guc.h:358` |
| PG4-22 | 配置值的取值来源与回滚栈（GucContext / GucSource / GUC nest level） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | S50 分层取值 · 贴合 | `src/include/utils/guc.h:73` |
| PG4-23 | 配置文件读取与重载（guc-file.l 与 ProcessConfigFile） | 不计入 | — | 裁决 | X06 先验后提交 · S11 | 勉强 | — | `src/backend/utils/misc/guc.c:285` |
| PG4-24 | 错误报告与非局部返回（ereport / errstart / errfinish 与 PG_TRY） | 不计入 | — | 裁决 | 目录外 | — | — | `src/include/utils/elog.h:166` |
| PG4-25 | 错误上下文回调栈（error_context_stack / ErrorContextCallback / errcontext） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/include/utils/elog.h:311` |
| PG4-26 | 日志去向与 syslogger 管道协议（Log_destination / write_csvlog / PipeProtoHeader） | X04 对接 · S07 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/utils/error/elog.c:3697` |
| PG4-27 | 超时登记与分派（TimeoutId / RegisterTimeout / enable_timeout_after） | X01 插件 · S02 | 勉强 | 裁决 | X16 期限与心跳 · S36 | 勉强 | — | `src/include/utils/timeout.h:23` |
| PG4-28 | 注入点（INJECTION_POINT / InjectionPointAttach） | X12 钩子 | 勉强 | 一致 | X12 钩子 | 勉强 | — | `src/include/utils/injection_point.h:32` |
| PG4-29 | 等待事件清单（wait_event_names.txt 生成与 pgstat_report_wait_start） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/backend/utils/activity/wait_event_names.txt:71` |
| PG4-30 | 累积统计的种类表（PgStat_KindInfo / pgstat_kind_builtin_infos / pgstat_register_kind） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/pgstat_internal.h:231` |
| PG4-31 | 统计条目的事务性创建与删除（pgstat_create_transactional / pgstat_drop_transactional） | X11 异步与延后 · S19 | 贴合 | 一致 | X11 异步与延后 · S19 | 贴合 | — | `src/backend/utils/activity/pgstat_xact.c:361` |
| PG4-32 | 后端状态槽的无锁读写协议（PgBackendStatus / st_changecount） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/utils/backend_status.h:98` |
| PG4-33 | 命令进度上报（pgstat_progress_* 与 ProgressCommandType） | 目录外 · 进度、指标与旁路信息 | — | 裁决 | 目录外 | — | — | `src/include/utils/backend_progress.h:22` |
| PG4-34 | 编码转换过程模块（conversion_procs 与 pg_conversion.dat、Unicode 映射表生成） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `src/backend/utils/mb/conversion_procs/utf8_and_sjis/utf8_and_sjis.c:25` |
| PG4-35 | bootstrap 模式的 BKI 命令（bootparse.y / bootscanner.l / BootstrapModeMain） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/bootstrap/bootparse.y:126` |
| PG4-36 | 程序入口按首个选项分派运行模式（main.c 的 DispatchOption） | X01 插件 · S02 | 勉强 | 一致 | 不计入 | — | — | `src/backend/main/main.c:48` |
| PG4-37 | 扩展钩子（全局 xxx_hook 函数指针） | X12 钩子 | 贴合 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/include/libpq/auth.h:45` |
| PG4-38 | 预加载共享库（shared_preload_libraries / session_preload_libraries 与 _PG_init） | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/backend/utils/init/miscinit.c:1852` |
| PG4-39 | 递归函数必须检查栈深度（check_stack_depth） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | 不计入 | — | S49 硬上限 · 贴合 | `src/include/miscadmin.h:306` |
| PG4-40 | 传输层加密实现（be_tls_* 与 be_gssapi_* 经 secure_read / secure_write 分派） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/libpq/libpq-be.h:287` |
| PG4-41 | 认证类配置文件的读取与重载（pg_hba.conf / pg_ident.conf / pg_hosts.conf） | X06 先验后提交 · S11 | 贴合 | 一致 | X06 先验后提交 · S11 | 贴合 | — | `src/backend/libpq/hba.c:2452` |
| PG4-42 | 切换到不受信任用户上下文（SwitchToUntrustedUser / RestoreUserContext） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/utils/init/usercontext.c:33` |
| PG4-43 | 数据目录锁文件的固定行位置（postmaster.pid 的 LOCK_FILE_LINE_*） | X04 对接 · S29 | 贴合 | 一致 | 不计入 | — | — | `src/include/utils/pidfile.h:44` |
| PG4-44 | 子进程异常退出后的全体重启（HandleChildCrash / HandleFatalError / SIGQUIT 快速退出） | X07 重试与升级 | 勉强 | 一致 | 目录外 | — | — | `src/backend/postmaster/postmaster.c:2831` |
| PG4-45 | autovacuum launcher 与 worker 的派发握手（AutoVacuumShmem / av_startingWorker / AutoVacForkFailed） | X11 异步与延后 · S21 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/postmaster/autovacuum.c:311` |
| PG4-46 | launcher 选库与防回卷强制启动（do_start_worker / DatabaseList / PMSIGNAL_START_AUTOVAC_LAUNCHER） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/postmaster/autovacuum.c:1138` |
| PG4-47 | autovacuum 工作项（AutoVacuumWorkItem / AutoVacuumRequestWork / perform_work_item） | X11 异步与延后 | 勉强 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `src/include/postmaster/autovacuum.h:25` |
| PG4-48 | autovacuum worker 之间的 cost 限额分摊（av_nworkersForBalance / AutoVacRebalance） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `src/backend/postmaster/autovacuum.c:1797` |
| PG4-49 | 日志文件轮转的四种触发（syslogger 的 rotation_requested） | X11 异步与延后 · S21 | 勉强 | 一致 | 不计入 | — | — | `src/backend/postmaster/syslogger.c:1382` |
| PG4-50 | syslogger 分块重组与崩溃后重拉（save_buffer / process_pipe_input / SysLoggerPMChild） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/postmaster/syslogger.c:117` |
| PG4-51 | 关机的三种方式与分阶段推进（SmartShutdown / FastShutdown / ImmediateShutdown） | X08 状态机 · P02 | 勉强 | 一致 | X10 发布与下线 | 勉强 | — | `src/backend/postmaster/postmaster.c:284` |
| PG4-52 | 连接数限制与保留槽位（MaxConnections / reserved_connections / canAcceptConnections / dead-end 子进程） | X13 限额与流控 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S48 并发名额 · 贴合 | `src/backend/postmaster/postmaster.c:1836` |
| PG4-53 | 子进程退出的处置表（process_pm_child_exit 的逐类分支） | X01 插件 · S04 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/postmaster/postmaster.c:2260` |
| PG4-54 | 辅助进程主循环样板（信号表、sigsetjmp 恢复块、ResetLatch / 工作 / WaitLatch） | 目录外 · 照抄的样板骨架 | — | 一致 | 目录外 | — | — | `src/backend/postmaster/bgwriter.c:154` |
| PG4-55 | 叫醒其它辅助进程的请求传递（xxxWakeup 与共享内存里的 latch 位置 / checkpoint 请求标志） | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `src/backend/postmaster/pgarch.c:283` |
| PG4-56 | 后台工作进程的重启策略与通知（bgw_restart_time / bgw_start_time / bgw_notify_pid / SanityCheckBackgroundWorker） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `src/backend/postmaster/bgworker.c:649` |
| PG4-57 | 取消请求与 cancel key（CancelRequestPacket / SendCancelRequest / MyCancelKey） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/tcop/backend_startup.c:946` |
| PG4-58 | 扩展查询协议各步的固定写法（exec_parse_message / exec_bind_message / exec_execute_message 与 Sync） | 目录外 · 错误的表达与分类 | — | 一致 | X03 表驱动 · S24 | 勉强 | — | `src/backend/tcop/postgres.c:1406` |
| PG4-59 | 会话级超时的两段式处理（timeout handler 置 Pending 标志、ProcessInterrupts 里执行） | X11 异步与延后 · S19 | 贴合 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `src/backend/utils/init/postinit.c:772` |
| PG4-60 | 认证方法函数的共同约定（STATUS_* 返回值、set_authn_id 只调一次、check_usermap、sendAuthRequest） | X01 插件 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/backend/libpq/auth.c:338` |
| PG4-61 | 固定数量统计种类的四个回调（flush_static_cb / init_shmem_cb / reset_all_cb / snapshot_cb） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/utils/activity/pgstat.c:435` |
| PG4-62 | 统计数据的落盘、恢复与崩溃后丢弃（pgstat_write_statsfile / pgstat_read_statsfile / pgstat_discard_stats） | X01 插件 · S01 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/utils/activity/pgstat.c:1618` |
| PG4-63 | 进程退出回调链（before_shmem_exit / on_shmem_exit / on_proc_exit 与 proc_exit） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 贴合 | — | `src/backend/storage/ipc/ipc.c:166` |
| PG4-64 | 事务内有效的大对象描述符（be-fsstubs.c 的 cookies 与 AtEOXact_LargeObject） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/libpq/be-fsstubs.c:71` |
| PG4-65 | 进程信号屏蔽集（BlockSig / UnBlockSig / StartupBlockSig 与 pqinitmask） | 目录外 · 并发与等待的规矩 | — | 裁决 | 不计入 | — | — | `src/backend/libpq/pqsignal.c:22` |
| PG4-66 | 按平台选择实现的接口（ps_status 的 PS_USE_* 与 ifaddr 的 pg_foreach_ifaddr） | X01 插件 · 要新变体 | 勉强 | 一致 | X01 插件 · 要新变体 | 勉强 | — | `src/backend/utils/misc/ps_status.c:52` |
| PG4-67 | InitPostgres 的固定步骤顺序（把本进程接入共享状态与目录） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/utils/init/postinit.c:753` |
| PG4-68 | pg_hba.conf 的自上而下首个匹配规则（check_hba） | X03 表驱动 · S23 | 贴合 | 一致 | X03 表驱动 · S23 | 贴合 | — | `src/backend/libpq/hba.c:2338` |
| PG4-69 | Unicode 映射表由脚本生成（Unicode/Makefile 的 map_rule 与 UCS_to_*.pl） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/utils/mb/Unicode/Makefile:31` |

<a id="pg5"></a>

## PG5 解析、重写与优化

清点到 49 条，计入 48 条，其中归进 14 个构形 32（66.7%），归进候选 1 条，目录外 15 条。

第二轮（17 个构形）：计入 34 条，其中归进构形 33（97.1%），归进候选 0 条，目录外 1 条。

第三轮（55 个变体）：筛查者点到 0 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG5-01 | 节点类型与自动生成的支持函数（NodeTag、gen_node_support.pl、pg_node_attr） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/nodes/nodes.h:124` |
| PG5-02 | 新节点要在 nodeFuncs.c 等处补 case（exprType / exprCollation / exprLocation / fix_opfuncids） | 目录外 · 一族固定种类的多点分派 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/nodes/nodeFuncs.c:42` |
| PG5-03 | 表达式树遍历：expression_tree_walker / expression_tree_mutator 与自写 *_walker | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/nodes/nodeFuncs.c:2103` |
| PG5-04 | 可扩展节点与 CustomScan（ExtensibleNodeMethods、CustomPathMethods、CustomScanMethods） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/nodes/extensible.c:76` |
| PG5-05 | 规划器支持函数（prosupport、SupportRequest* 节点） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/nodes/supportnodes.h:15` |
| PG5-06 | 两阶段解析：raw_parser 出原始语法树，transformStmt 出 Query；工具类语句原样挂起 | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/parser/parser.c:42` |
| PG5-07 | 关键字表 kwlist.h 与 gram.y 的分类列表（PG_KEYWORD、check_keywords.pl） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/parser/kwlist.h:408` |
| PG5-08 | 表达式出现的上下文：ParseExprKind 与逐上下文的 switch（无 default） | 目录外 · 一族固定种类的多点分派 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/include/parser/parse_node.h:38` |
| PG5-09 | ParseState 上的钩子回调与报错定位（p_pre_columnref_hook、p_paramref_hook、parser_errposition） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `src/include/parser/parse_node.h:233` |
| PG5-10 | 规划主干：planner → subquery_planner → grouping_planner → query_planner → make_one_rel → create_plan → set_plan_references | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/optimizer/plan/planner.c:357` |
| PG5-11 | 规划前的查询树预处理序列（pull_up_sublinks、pull_up_subqueries、preprocess_expression、EXPRKIND_*） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/optimizer/plan/planner.c:887` |
| PG5-12 | RelOptInfo / Path 与 add_path 的优胜劣汰 | 目录外 · 某个领域特有的设计 | — | 一致 | X01 插件 | 勉强 | — | `src/backend/optimizer/util/pathnode.c:459` |
| PG5-13 | 每种扫描/连接/上层节点四件套：create_xxx_path、cost_xxx、create_xxx_plan、set_xxx_references 与 finalize_plan | 目录外 · 一族固定种类的多点分派 | — | 一致 | X01 插件 | 勉强 | — | `src/backend/optimizer/util/pathnode.c:1026` |
| PG5-14 | 按 RTEKind 分派的基表路径生成（set_rel_size / set_rel_pathlist） | 目录外 · 一族固定种类的多点分派 | — | 一致 | X01 插件 | 勉强 | — | `src/backend/optimizer/path/allpaths.c:411` |
| PG5-15 | 上层关系 UpperRelationKind 与分阶段生成上层路径（create_upper_paths_hook） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X12 钩子 · S43 | 勉强 | — | `src/include/nodes/pathnodes.h:144` |
| PG5-16 | EquivalenceClass 与 PathKeys：排序顺序的统一表示 | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/optimizer/path/equivclass.c:180` |
| PG5-17 | 参数化路径（required_outer、ParamPathInfo、reparameterize_path） | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/optimizer/util/pathnode.c:3919` |
| PG5-18 | 外连接排序约束：SpecialJoinInfo、varnullingrels、PlaceHolderVar、ojrelid | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/optimizer/path/joinrels.c:355` |
| PG5-19 | AppendRelInfo：继承表、分区表、UNION ALL 的父子关系与表达式换算 | X04 对接 · S07 | 勉强 | 一致 | 不计入 | — | — | `src/include/nodes/pathnodes.h:3312` |
| PG5-20 | 连接顺序搜索三选一：standard_join_search、GEQO、join_search_hook，与按连接方法生成路径 | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `src/backend/optimizer/path/allpaths.c:3923` |
| PG5-21 | 规划器与解析器的钩子（planner_hook、set_rel_pathlist_hook 等一组全局函数指针） | X12 钩子 | 贴合 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/include/optimizer/planner.h:33` |
| PG5-22 | 规划器扩展私有状态（GetPlannerExtensionId、Set*ExtensionState） | 目录外 · 公共外形与私有区 | — | 一致 | 目录外 | — | — | `src/backend/optimizer/util/extendplan.c:41` |
| PG5-23 | 路径生成策略位 pgs_mask（PGS_* 与 enable_* 开关、disabled_nodes） | 目录外 · 某个领域特有的设计 | — | 一致 | X12 钩子 · S43 | 勉强 | — | `src/include/nodes/pathnodes.h:66` |
| PG5-24 | 子查询与外层变量：PlannerParamItem、PARAM_EXEC、SubPlan 与 InitPlan | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/optimizer/util/paramassign.c:66` |
| PG5-25 | 选择率估计的分派：oprrest / oprjoin 估计函数、clauselist_selectivity 与扩展统计接入 | X01 插件 · S02 | 贴合 | 一致 | X01 插件 | 勉强 | — | `src/backend/optimizer/util/plancat.c:2228` |
| PG5-26 | 重写器两步流程：RewriteQuery（规则）→ fireRIRrules（视图、行级安全、SEARCH/CYCLE） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/rewrite/rewriteHandler.c:4683` |
| PG5-27 | 规则与视图：规则动作以 Query 树存入 pg_rewrite，ON SELECT 规则 _RETURN 即视图 | X03 表驱动 · S23 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `src/backend/rewrite/rewriteDefine.c:226` |
| PG5-28 | 行级安全：get_row_security_policies 往查询里注入策略条件（含 row_security_policy_hook） | X12 钩子 · S22 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `src/backend/rewrite/rowsecurity.c:98` |
| PG5-29 | 改写时调整变量编号的工具集：rewriteManip.c 的 OffsetVarNodes / ChangeVarNodes / IncrementVarSublevelsUp | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/rewrite/rewriteManip.c:478` |
| PG5-30 | 扩展统计的种类：ndistinct、dependencies、mcv、expressions（每种 build / serialize / deserialize / load / 估算） | X01 插件 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/catalog/pg_statistic_ext.h:88` |
| PG5-31 | 统计信息导入/清除函数的参数表（StatsArgInfo、pg_restore_*_stats / pg_clear_*_stats） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 勉强 | — | `src/include/statistics/stat_utils.h:25` |
| PG5-32 | 分区策略三选一：PARTITION_STRATEGY_HASH / LIST / RANGE 的逐处 switch（partbounds.c） | X01 插件 · 要新变体 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/include/nodes/parsenodes.h:900` |
| PG5-33 | 分区剪枝步骤：PartitionPruneStepOp / Combine 与按策略的 get_matching_*_bounds | X03 表驱动 · S23 | 勉强 | 一致 | 不计入 | — | — | `src/include/nodes/plannodes.h:1740` |
| PG5-34 | PartitionDesc 与 PartitionDirectory：规划期内对分区列表保持一致的快照 | 目录外 · 某个领域特有的设计 | — | 一致 | 不计入 | — | — | `src/backend/partitioning/partdesc.c:71` |
| PG5-35 | 索引访问方法能力位抄进 IndexOptInfo，规划器据此生成索引路径 | X01 插件 · S01 | 贴合 | 裁决 | X04 对接 · S06 | 勉强 | — | `src/backend/optimizer/util/plancat.c:309` |
| PG5-36 | 新增语法要同时改的几处：gram.y 产生式、语句节点、关键字、scan.l 与 psqlscan.l / pgc.l 同步 | X03 表驱动 · S30 | 勉强 | 裁决 | X03 表驱动 · S30 | 勉强 | — | `src/backend/parser/gram.y:1000` |
| PG5-37 | 排序规则（collation）后处理：assign_query_collations / assign_expr_collations | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/backend/parser/parse_collate.c:101` |
| PG5-38 | 范围表项与可见名字空间：addRangeTableEntryFor* 与 ParseNamespaceItem | X01 插件 · 要新变体 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `src/backend/parser/parse_relation.c:1511` |
| PG5-39 | 类型强制转换的三种语境 COERCION_IMPLICIT / ASSIGNMENT / EXPLICIT 与 pg_cast 查找 | X03 表驱动 · 要新变体 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/nodes/primnodes.h:741` |
| PG5-40 | 函数与运算符的重载决议：func_get_detail / FuncDetailCode 与共用的候选筛选 | X01 插件 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/parser/parse_func.h:31` |
| PG5-41 | 工具类语句在执行期才做语义分析：transformCreateStmt 等返回“按顺序执行的语句列表” | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/parser/parse_utilcmd.c:170` |
| PG5-42 | RestrictInfo 包装与条件分配：distribute_qual_to_rels、baserestrictinfo / joininfo | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/include/nodes/pathnodes.h:2915` |
| PG5-43 | query_planner 的“连接简化后整体重来”：remove_useless_outer_joins / reduce_unique_semijoins / remove_useless_self_joins | X07 重试与升级 · S13 | 勉强 | 一致 | 不计入 | — | — | `src/backend/optimizer/plan/planmain.c:78` |
| PG5-44 | 函数性质检查与常量折叠：contain_*_walker 与 simplify_function（evaluate → prosupport → inline） | X01 插件 · S04 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/optimizer/util/clauses.c:2791` |
| PG5-45 | 计划依赖记录：relationOids、PlanInvalItem 与 record_plan_function_dependency / extract_query_dependencies | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S39 | 勉强 | — | `src/include/nodes/plannodes.h:1815` |
| PG5-46 | 手写与生成函数的分工：custom_copy_equal / custom_read_write 与 WRITE_* / READ_* 宏 | X03 表驱动 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/nodes/gen_node_support.pl:308` |
| PG5-47 | PartitionBoundInfo 的统一布局与分区连接的边界合并（partition_bounds_merge） | X04 对接 · S07 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/partitioning/partbounds.c:1111` |
| PG5-48 | GEQO 的可替换交叉算子（geqo.h 里的编译期选择 ERX/PMX/CX/PX/OX1/OX2） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `src/include/optimizer/geqo.h:46` |
| PG5-49 | 递归 CTE 合法性检查：RecursionContext 枚举与 recursion_errormsgs 表 | X03 表驱动 | 勉强 | 一致 | 不计入 | — | — | `src/backend/parser/parse_cte.c:33` |

<a id="pg6"></a>

## PG6 执行器、函数调用与过程语言

清点到 71 条，计入 62 条，其中归进 14 个构形 49（79.0%），归进候选 1 条，目录外 12 条。

第二轮（17 个构形）：计入 61 条，其中归进构形 60（98.4%），归进候选 0 条，目录外 1 条。

第三轮（55 个变体）：筛查者点到 1 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG6-01 | 计划节点与状态节点配对，生命周期靠几个中央 switch 分发（ExecInitNode / ExecEndNode / ExecReScan） | X01 插件 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/backend/executor/execProcnode.c:142` |
| PG6-02 | ExecProcNode 逐元组拉取，节点自填函数指针（ExecProcNodeMtd） | X09 数据流图 · P03 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/nodes/execnodes.h:1186` |
| PG6-03 | MultiExecProcNode：一次产出整个结果的节点（Hash / 位图） | X09 数据流图 · P03 | 勉强 | 裁决 | X01 插件 | 勉强 | — | `src/backend/executor/execProcnode.c:488` |
| PG6-04 | ExecScan 骨架：扫描节点只填 accessMtd 与 recheckMtd | 目录外 · 照抄的样板骨架 | — | 裁决 | X01 插件 · S01 | 勉强 | — | `src/include/executor/executor.h:588` |
| PG6-05 | 表达式编译成平铺的 ExprEvalStep 数组（ExecInitExpr / ExprEvalOp） | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/backend/executor/execExpr.c:72` |
| PG6-06 | JIT 提供者：按 jit_provider 加载共享库，经 JitProviderCallbacks 接入（_PG_jit_provider_init） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/jit/jit.h:74` |
| PG6-07 | JIT 与解释器的类型与偏移同步（llvmjit_types.c、FIELDNO_ 宏、referenced_functions） | 目录外 · 新旧并存与多形态 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/jit/llvm/llvmjit_types.c:147` |
| PG6-08 | 执行器四个入口 ExecutorStart/Run/Finish/End，各带 _hook 与 standard_ 版本 | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/include/executor/executor.h:77` |
| PG6-09 | 元组槽实现表 TupleTableSlotOps（Virtual / HeapTuple / MinimalTuple / BufferHeapTuple） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/executor/tuptable.h:147` |
| PG6-10 | 并行感知节点的四个回调：Estimate / InitializeDSM / ReInitializeDSM / InitializeWorker（加 RetrieveInstrumentation） | X01 插件 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/backend/executor/execParallel.c:134` |
| PG6-11 | EvalPlanQual（EPQ）：READ COMMITTED 下用测试元组重跑计划 | X07 重试与升级 · S13 | 勉强 | 一致 | X07 重试与升级 · S13 | 勉强 | — | `src/backend/executor/execMain.c:2686` |
| PG6-12 | 异步执行：Append 请求、异步感知节点回调（ExecAsyncRequest / ConfigureWait / Notify / Response） | X11 异步与延后 · S18 | 贴合 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `src/backend/executor/execAsync.c:27` |
| PG6-13 | DestReceiver：结果接收器（rStartup / receiveSlot / rShutdown / rDestroy） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/tcop/dest.h:118` |
| PG6-14 | FdwRoutine：外部数据包装器的函数表，由 handler 函数返回 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/foreign/fdwapi.h:208` |
| PG6-15 | CustomScan：扩展提供的扫描节点（CustomScanMethods / CustomExecMethods） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/nodes/extensible.h:112` |
| PG6-16 | per-query 与 per-tuple 内存上下文（EState / ExprContext / ResetExprContext / 上下文回调） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/executor/execUtils.c:90` |
| PG6-17 | SPI：过程语言和内部代码在函数里运行 SQL 的入口（SPI_connect … SPI_finish） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/executor/spi.c:97` |
| PG6-18 | fmgr V1 调用约定：FmgrInfo 查找 + FunctionCallInfo 调用 + PG_FUNCTION_ARGS | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/fmgr.h:56` |
| PG6-19 | 内置函数表由 pg_proc.dat 生成（Gen_fmgrtab.pl → fmgrtab.c / fmgroids.h / fmgrprotos.h） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/backend/utils/Gen_fmgrtab.pl:5` |
| PG6-20 | 动态加载 C 库：PG_MODULE_MAGIC 魔术块与 _PG_init（dfmgr） | X04 对接 · S29 | 勉强 | 一致 | X04 对接 · 要新变体 | 勉强 | — | `src/include/fmgr.h:511` |
| PG6-21 | fcinfo->context：调用环境用 Node 子类型传给函数（TriggerData / AggState / WindowObject / CallContext） | X14 上下文契约 · S31 | 勉强 | 一致 | X14 上下文契约 · S31 | 勉强 | — | `src/include/commands/trigger.h:26` |
| PG6-22 | 软错误：errsave / ereturn 配合 ErrorSaveContext（不抛异常的输入错误） | 目录外 · 错误的表达与分类 | — | 一致 | 目录外 | — | — | `src/include/nodes/miscnodes.h:44` |
| PG6-23 | 过程语言三件套：call handler / inline handler / validator（pg_language） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/utils/fmgr/fmgr.c:420` |
| PG6-24 | 返回集合的函数：ReturnSetInfo 两种模式（value-per-call 与 Materialize）和 funcapi.h 的 SRF_* 宏 | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/include/nodes/execnodes.h:365` |
| PG6-25 | fn_extra 缓存约定：每个调用点缓存查找结果，放在 fn_mcxt 里 | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `src/include/fmgr.h:53` |
| PG6-26 | 可 TOAST 数据类型的参数约定（PG_GETARG_*_PP / _P_COPY / PG_FREE_IF_COPY） | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/include/fmgr.h:248` |
| PG6-27 | 聚合的支持函数：转移函数 / 终结函数 / 合并函数（AggCheckCallContext 与聚合内存上下文） | X14 上下文契约 · S31 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `src/backend/executor/nodeAgg.c:4641` |
| PG6-28 | 窗口函数接口 windowapi.h（WindowObject、WinGet* 系列） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/windowapi.h:41` |
| PG6-29 | 按 PLPGSQL_STMT_* 类型号分派的语句节点（解析、执行、遍历、释放、打印） | 目录外 · 一族固定种类的多点分派 | — | 一致 | X01 插件 | 勉强 | — | `src/pl/plpgsql/src/plpgsql.h:103` |
| PG6-30 | PL/pgSQL 插件钩子 PLpgSQL_plugin（rendezvous 变量 PLpgSQL_plugin） | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/pl/plpgsql/src/plpgsql.h:1124` |
| PG6-31 | CachedFunction：函数编译结果缓存（cached_function_compile + compile/delete 回调） | 候选 C06 惰性物化 | 勉强 | 一致 | X17 缓存与失效 · S40 | 贴合 | — | `src/include/utils/funccache.h:120` |
| PG6-32 | PL/pgSQL 的两份生成代码：关键字表（gen_keywordlist.pl）与错误码表（generate-plerrcodes.pl） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/pl/plpgsql/src/pl_reserved_kwlist.h:39` |
| PG6-33 | 文本搜索词典模板：tmplinit / tmpllexize（pg_ts_template） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/tsearch/ts_parse.c:208` |
| PG6-34 | 文本搜索解析器：prsstart / prstoken / prsend / prsheadline / prslextype（pg_ts_parser） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/tsearch/ts_parse.c:369` |
| PG6-35 | 数据类型的输入输出函数组（typinput / typoutput / typreceive / typsend，pg_type.dat） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/catalog/pg_type.dat:75` |
| PG6-36 | 索引运算符类的支持函数由数据类型文件提供，经 pg_amproc.dat 登记（btcmp / sortsupport / skipsupport / hash 等） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/nbtree.h:718` |
| PG6-37 | SortSupport：排序加速的回调结构（comparator / abbrev_converter） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/sortsupport.h:60` |
| PG6-38 | Tuplesort 变体：tuplesort_begin_xxx 填 comparetup / writetup / readtup 回调（TuplesortPublic） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/tuplesort.h:142` |
| PG6-39 | 选择率估算函数：oprrest / oprjoin（selfuncs.c 及各类型的 *_selfuncs.c） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 | 勉强 | — | `src/backend/utils/adt/selfuncs.c:300` |
| PG6-40 | 类型的 typanalyze 函数：设置 compute_stats 回调（VacAttrStats） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/commands/vacuum.h:77` |
| PG6-41 | 规划器支持函数 prosupport：SupportRequestXxx 请求节点（supportnodes.h） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/nodes/supportnodes.h:146` |
| PG6-42 | 下标处理器：SubscriptRoutines（typsubscript） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/nodes/subscripting.h:158` |
| PG6-43 | 展开对象 ExpandedObjectMethods（get_flat_size / flatten_into） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/expandeddatum.h:74` |
| PG6-44 | TableFuncRoutine：XMLTABLE / JSON_TABLE 的表构造器接口 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/executor/tablefunc.h:52` |
| PG6-45 | 排序规则提供者方法表：collate_methods / ctype_methods（pg_locale_t） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/pg_locale.h:65` |
| PG6-46 | 以 #include 做模板：先定义宏，再包含同一个 .c / .h 生成多份代码（like_match.c、levenshtein.c、sort_template.h） | 目录外 · 照抄的样板骨架 | — | 一致 | 不计入 | — | — | `src/backend/utils/adt/like.c:109` |
| PG6-47 | 反向解析 ruleutils.c：新增表达式节点要同步加 get_rule_expr 的分支 | 目录外 · 一族固定种类的多点分派 | — | 一致 | X01 插件 | 勉强 | — | `src/backend/utils/adt/ruleutils.c:9320` |
| PG6-48 | JIT 内联：运算符实现的 LLVM 位码随库安装（bitcode/ 与 index.bc） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/jit/llvm/llvmjit_inline.cpp:156` |
| PG6-49 | 重扫描与参数变化传播：ExecReScan、chgParam、UpdateChangedParamSet | 目录外 · 缓存与失效 | — | 裁决 | X17 缓存与失效 · S39 | 勉强 | — | `src/backend/executor/execAmi.c:78` |
| PG6-50 | 标记/恢复与向后扫描的能力声明（ExecMarkPos / ExecRestrPos / ExecSupportsMarkRestore / ExecSupportsBackwardScan） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/backend/executor/execAmi.c:335` |
| PG6-51 | 提前结束时的 ExecShutdownNode：释放异步/并行资源 | X10 发布与下线 · S15 | 勉强 | 裁决 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/executor/execProcnode.c:753` |
| PG6-52 | EXPLAIN ANALYZE 的节点级 Instrumentation 登记（es_instrument / InstrAllocNode / ExecProcNodeInstr） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/backend/executor/execProcnode.c:416` |
| PG6-53 | work_mem 预算与落盘：tuplestore / tuplesort / hash 各按预算自己溢出 | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | — | `src/backend/executor/nodeMaterial.c:65` |
| PG6-54 | ModifyTable 的固定步骤：触发器、生成列、约束、WCO、索引、RETURNING（Prologue / Act / Epilogue） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/executor/nodeModifyTable.c:861` |
| PG6-55 | INSERT ... ON CONFLICT：推测插入与 vlock 重试循环（ExecCheckIndexConstraints / table_tuple_complete_speculative） | X06 先验后提交 · S10 | 勉强 | 一致 | X07 重试与升级 · S13 | 勉强 | — | `src/backend/executor/nodeModifyTable.c:1148` |
| PG6-56 | 分区元组路由 PartitionTupleRouting（ExecSetupPartitionTupleRouting / ExecFindPartition / ExecCleanupTupleRouting） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/executor/execPartition.c:94` |
| PG6-57 | 分区剪枝的两段：启动期 initial pruning 与运行期 exec pruning（PartitionPruneState） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/executor/execPartition.c:1932` |
| PG6-58 | 行锁标记 ExecRowMark / ROW_MARK_*：LockRows 与 ModifyTable 共用的行加锁与重取 | 不计入 | — | 裁决 | 不计入 | — | — | `src/include/nodes/plannodes.h:1555` |
| PG6-59 | Gather / GatherMerge 启动 worker 失败时退回 leader 本地执行（need_to_scan_locally） | X04 对接 · S06 | 勉强 | 一致 | 不计入 | — | — | `src/backend/executor/nodeGather.c:72` |
| PG6-60 | WHERE CURRENT OF：search_plan_tree 要求扫描节点按类型登记（execCurrentOf） | 目录外 · 一族固定种类的多点分派 | — | 一致 | X01 插件 · 要新变体 | 勉强 | — | `src/backend/executor/execCurrent.c:27` |
| PG6-61 | fmgr_security_definer 包装与 fmgr_hook / needs_fmgr_hook | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/include/fmgr.h:849` |
| PG6-62 | PL/pgSQL 异常块：带 EXCEPTION 的 BEGIN 块用内部子事务实现 | 不计入 | — | 裁决 | X06 先验后提交 · S11 | 勉强 | — | `src/pl/plpgsql/src/pl_exec.c:1702` |
| PG6-63 | PL/pgSQL 简单表达式快路径与计划缓存失效（expr_simple_* / shared_simple_eval_estate） | 不计入 | — | 一致 | X17 缓存与失效 · S40 | 勉强 | — | `src/pl/plpgsql/src/pl_exec.c:91` |
| PG6-64 | PL/pgSQL 变量种类表 PLPGSQL_DTYPE_*（VAR / ROW / REC / RECFIELD / PROMISE） | 不计入 | — | 裁决 | X01 插件 | 勉强 | — | `src/pl/plpgsql/src/plpgsql.h:62` |
| PG6-65 | PL/pgSQL 游标经 SPI 的 Portal 接口（SPI_cursor_open_with_paramlist / find / fetch / close） | 不计入 | — | 一致 | 不计入 | — | — | `src/pl/plpgsql/src/pl_exec.c:2995` |
| PG6-66 | JSON 解析的语义动作回调表 JsonSemAction（pg_parse_json） | X01 插件 · S01 | 贴合 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/include/common/jsonapi.h:151` |
| PG6-67 | 日期时间关键字表 datetktbl / deltatktbl：必须按字母序排列的二分查找表 | X03 表驱动 · 要新变体 | 贴合 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/utils/adt/datetime.c:106` |
| PG6-68 | to_char / to_timestamp 的格式关键字表 KeyWord（DCH_keywords / NUM_keywords + 首字母索引） | X03 表驱动 · 要新变体 | 勉强 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/utils/adt/formatting.c:806` |
| PG6-69 | 权限名表 priv_map 与 has_*_privilege 系列函数（acl.c） | X03 表驱动 · 要新变体 | 贴合 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/utils/adt/acl.c:60` |
| PG6-70 | 多态类型函数的约定：get_fn_expr_argtype 取实际类型 + lookup_type_cache + fn_extra 缓存（数组、范围、多范围） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `src/backend/utils/adt/array_userfuncs.c:1421` |
| PG6-71 | 文本搜索词典配置文件的读取约定：tsearch_readline_begin / readline / end（带行号错误上下文） | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/tsearch/ts_locale.c:70` |

<a id="pg7"></a>

## PG7 系统目录、命令、缓存与内存

清点到 74 条，计入 66 条，其中归进 14 个构形 53（80.3%），归进候选 2 条，目录外 11 条。

第二轮（17 个构形）：计入 67 条，其中归进构形 59（88.1%），归进候选 0 条，目录外 8 条。

第三轮（55 个变体）：筛查者点到 3 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG7-01 | 内存上下文的方法表（MemoryContextMethods） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/nodes/memnodes.h:58` |
| PG7-02 | 内存上下文树与 CurrentMemoryContext（按寿命分层的内存管理） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/utils/palloc.h:138` |
| PG7-03 | 资源所有者与资源种类描述（ResourceOwner / ResourceOwnerDesc） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 贴合 | — | `src/include/utils/resowner.h:91` |
| PG7-04 | 事务结束清理链（AtEOXact_* / AtEOSubXact_*） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/backend/access/transam/xact.c:2479` |
| PG7-05 | Portal 的状态机与寿命管理（PortalStatus） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/include/utils/portal.h:105` |
| PG7-06 | 动态共享内存分配器 dsa_area 与 dsa_pointer | 不计入 | — | 一致 | 不计入 | — | — | `src/backend/utils/mmgr/dsa.c:957` |
| PG7-07 | 系统目录头文件与 .dat 数据生成引导文件（CATALOG / genbki.pl） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/catalog/genbki.h:42` |
| PG7-08 | 系统缓存声明与自动生成的 cacheinfo 表（MAKE_SYSCACHE / SysCacheIdentifier） | X02 自注册与装配 · S32 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/catalog/genbki.h:146` |
| PG7-09 | 手工分配 OID 与 catversion 升级约定 | 目录外 · 其他 | — | 裁决 | 目录外 | — | — | `src/include/catalog/catversion.h:60` |
| PG7-10 | 目录缓存条目的引用计数与成对释放（SearchSysCache / ReleaseSysCache） | X05 步骤链与撤销 · S09 | 勉强 | 裁决 | X05 步骤链与撤销 · S09 | 贴合 | — | `src/backend/utils/cache/syscache.c:209` |
| PG7-11 | 改系统目录一律经 CatalogTupleInsert/Update/Delete（目录索引同步） | 不计入 | — | 裁决 | 目录外 | — | — | `src/backend/catalog/indexing.c:233` |
| PG7-12 | 缓存失效管线（CacheInvalidateHeapTuple → 命令边界 → 提交时广播 → LocalExecuteInvalidationMessage） | X11 异步与延后 · S19 | 勉强 | 一致 | X17 缓存与失效 · S39 | 贴合 | — | `src/backend/utils/cache/inval.c:1568` |
| PG7-13 | 高层缓存挂失效回调（CacheRegisterSyscacheCallback / CacheRegisterRelcacheCallback） | X12 钩子 · S20 | 贴合 | 一致 | X17 缓存与失效 · S39 | 贴合 | — | `src/backend/utils/cache/inval.c:1813` |
| PG7-14 | 关系缓存条目与引用计数（relcache：RelationIdGetRelation / RelationClose） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S39 | 勉强 | — | `src/backend/utils/cache/relcache.c:2146` |
| PG7-15 | 映射目录与 relmapper（pg_filenode.map） | X06 先验后提交 · S11 | 勉强 | 一致 | 不计入 | — | — | `src/backend/utils/cache/relmapper.c:166` |
| PG7-16 | 类型缓存按位请求（lookup_type_cache + TYPECACHE_* 标志） | 目录外 · 缓存与失效 | — | 裁决 | X17 缓存与失效 · S38 | 勉强 | — | `src/backend/utils/cache/typcache.c:385` |
| PG7-17 | 计划缓存（CachedPlanSource / CachedPlan：GetCachedPlan 与 ReleaseCachedPlan） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S39 | 贴合 | — | `src/backend/utils/cache/plancache.c:1306` |
| PG7-18 | 函数缓存的编译回调（cached_function_compile / CachedFunction） | X01 插件 · S01 | 勉强 | 一致 | X17 缓存与失效 | 贴合 | — | `src/backend/utils/cache/funccache.c:504` |
| PG7-19 | 快照的登记与活动栈（snapmgr：RegisterSnapshot / PushActiveSnapshot） | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/backend/utils/time/snapmgr.c:272` |
| PG7-20 | 对象类的属性表与按类分派（ObjectProperty / ObjectAddress 的 classId switch） | X03 表驱动 · 要新变体 | 勉强 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/catalog/objectaddress.c:119` |
| PG7-21 | 对象依赖登记与级联删除（pg_depend：recordDependencyOn / performDeletion） | 目录外 · 归属、依赖与级联 | — | 一致 | 目录外 | — | — | `src/include/catalog/dependency.h:31` |
| PG7-22 | 对象访问钩子（object_access_hook：OAT_POST_CREATE / OAT_DROP / OAT_POST_ALTER 等） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/include/catalog/objectaccess.h:173` |
| PG7-23 | GRANT 按对象类分派（ExecGrantStmt_oids → ExecGrant_*） | X03 表驱动 · S24 | 勉强 | 裁决 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/catalog/aclchk.c:587` |
| PG7-24 | 按名字查关系并加锁的重试循环（RangeVarGetRelidExtended 与回调） | X07 重试与升级 · S13 | 贴合 | 一致 | X07 重试与升级 · S13 | 贴合 | — | `src/backend/catalog/namespace.c:442` |
| PG7-25 | 事务性文件创建与删除的待办链（storage.c：RelationCreateStorage / pendingDeletes） | X11 异步与延后 · S19 | 贴合 | 一致 | X11 异步与延后 · S19 | 贴合 | — | `src/backend/catalog/storage.c:62` |
| PG7-26 | 扩展成员登记开关（creating_extension / recordDependencyOnCurrentExtension） | 目录外 · 归属、依赖与级联 | — | 一致 | 目录外 | — | — | `src/include/commands/extension.h:32` |
| PG7-27 | DDL 命令函数返回 ObjectAddress 并向事件触发器收集 | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/backend/commands/schemacmds.c:334` |
| PG7-28 | 事件触发器的事件类型与缓存（EventTriggerEvent / evtcache） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/include/utils/evtcache.h:22` |
| PG7-29 | ALTER TABLE 的三阶段与分步 pass（ATController / AlterTablePass） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/commands/tablecmds.c:4916` |
| PG7-30 | 触发器的调用约定与触发点（TriggerData / ExecBR*Triggers / AFTER 事件队列） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 勉强 | — | `src/include/commands/trigger.h:31` |
| PG7-31 | COPY 格式的方法表（CopyFromRoutine / CopyToRoutine） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/commands/copyapi.h:61` |
| PG7-32 | EXPLAIN 的扩展选项与钩子（RegisterExtensionExplainOption / explain_per_node_hook） | X12 钩子 · S20 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/backend/commands/explain_state.c:332` |
| PG7-33 | DDL 选项列表的解析写法（DefElem 循环 + defGetXxx + errorConflictingDefElem） | X03 表驱动 · S28 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `src/backend/commands/define.c:370` |
| PG7-34 | GUC 的 check / assign / show 钩子函数（variable.c） | X01 插件 · S01 | 贴合 | 裁决 | X03 表驱动 · S28 | 贴合 | — | `src/backend/commands/variable.c:52` |
| PG7-35 | 目录与存储类命令的 WAL 记录与恢复重做（RM_*_ID / xxx_redo） | X01 插件 | 贴合 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `src/include/access/rmgrlist.h:30` |
| PG7-36 | 表重写三步（make_new_heap → copy_table_data → finish_heap_swap） | X06 先验后提交 · S11 | 贴合 | 一致 | X06 先验后提交 · S11 | 勉强 | — | `src/backend/commands/repack.c:1273` |
| PG7-37 | 访问方法注册（CREATE ACCESS METHOD / pg_am 行 + 处理函数） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/commands/amcmds.c:43` |
| PG7-38 | 并发建索引的多事务协议（CREATE/REINDEX CONCURRENTLY 的 indisready / indisvalid 分阶段） | X10 发布与下线 · S15 | 贴合 | 裁决 | X10 发布与下线 · S15 | 勉强 | — | `src/backend/commands/indexcmds.c:548` |
| PG7-39 | 内置函数登记：pg_proc.dat 行 + C 函数 + 生成的函数表（及 system_functions.sql 补丁） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/catalog/pg_proc.dat:519` |
| PG7-40 | 安全标签提供者注册（register_label_provider / SECURITY LABEL） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `src/backend/commands/seclabel.c:581` |
| PG7-41 | initdb 读入的 SQL 脚本定义内置视图（system_views.sql / information_schema.sql） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/catalog/system_views.sql:11` |
| PG7-42 | 结果接收器 DestReceiver 的四个回调 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/tcop/dest.h:115` |
| PG7-43 | 数据类型由一组函数定义（pg_type 的 typinput/typoutput/typreceive/typsend 等） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/catalog/pg_type.h:135` |
| PG7-44 | 聚合函数由一组函数定义（pg_aggregate 的 aggtransfn / aggfinalfn / aggcombinefn 等） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/catalog/pg_aggregate.h:46` |
| PG7-45 | 过程语言由处理函数、inline 函数、验证函数三件组定义（pg_language） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/catalog/pg_language.h:54` |
| PG7-46 | DISCARD ALL 的会话状态重置清单（DiscardAll） | 不计入 | — | 裁决 | X12 钩子 · S20 | 勉强 | — | `src/backend/commands/discard.c:58` |
| PG7-47 | 建表与删表的固定步骤（heap_create_with_catalog / heap_drop_with_catalog） | X05 步骤链与撤销 | 勉强 | 一致 | 不计入 | — | — | `src/backend/catalog/heap.c:1433` |
| PG7-48 | 索引的创建步骤与 INDEX_CREATE_* 标志（index_create / index_build） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `src/backend/catalog/index.c:736` |
| PG7-49 | 新 OID 的分配与撞号重试（GetNewOidWithIndex） | 不计入 | — | 一致 | X07 重试与升级 · S13 | 勉强 | — | `src/backend/catalog/catalog.c:489` |
| PG7-50 | 按名字查对象与可见性判断成对（namespace.c 的 XxxGetXxxid / XxxIsVisible） | 目录外 · 某个领域特有的设计 | — | 一致 | 目录外 | — | — | `src/backend/catalog/namespace.c:886` |
| PG7-51 | 共享依赖的三种消费者（pg_shdepend：DROP ROLE 检查 / DROP OWNED / REASSIGN OWNED） | 目录外 · 归属、依赖与级联 | — | 裁决 | 目录外 | — | — | `src/include/catalog/dependency.h:80` |
| PG7-52 | 多步操作的失败清理（PG_ENSURE_ERROR_CLEANUP + 失败回调） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/storage/ipc.h:47` |
| PG7-53 | 命令内自行分多个事务（VACUUM 逐表事务、PreventInTransactionBlock） | 目录外 · 某个领域特有的设计 | — | 一致 | X14 上下文契约 · S31 | 勉强 | — | `src/backend/commands/vacuum.c:494` |
| PG7-54 | NOTIFY 队列：提交前写入、提交后发信号、空闲时递送 | X11 异步与延后 · S19 | 贴合 | 一致 | X11 异步与延后 · S19 | 勉强 | — | `src/backend/commands/async.c:1171` |
| PG7-55 | AFTER 触发器事件队列（AfterTriggersData：按查询层级栈 + 延迟列表 + 子事务栈） | X11 异步与延后 · S19 | 贴合 | 一致 | X11 异步与延后 · S19 | 贴合 | — | `src/backend/commands/trigger.c:3895` |
| PG7-56 | 外部数据对象的 OPTIONS 与验证函数（transformGenericOptions + fdwvalidator） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/backend/commands/foreigncmds.c:121` |
| PG7-57 | 全文搜索解析器与模板由函数名定义（DefineTSParser / DefineTSTemplate） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/commands/tsearchcmds.c:74` |
| PG7-58 | 未提交的枚举值不许使用（uncommitted_enum_types / check_safe_enum_use） | 候选 C02 读入即校验 | 勉强 | 裁决 | X10 发布与下线 · S15 | 勉强 | — | `src/backend/catalog/pg_enum.c:62` |
| PG7-59 | 对象类型名字符串在两处同步（ObjectTypeMap 与 getObjectTypeDescription） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/backend/catalog/objectaddress.c:650` |
| PG7-60 | 关系缓存初始化文件（pg_internal.init：落盘的缓存与失效） | 不计入 | — | 裁决 | X17 缓存与失效 · S39 | 勉强 | — | `src/backend/utils/cache/relcache.c:97` |
| PG7-61 | catcache 的负条目、dead 标记与读取期间被失效则重读 | 不计入 | — | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `src/backend/utils/cache/catcache.c:1599` |
| PG7-62 | 排序元组种类的回调表（TuplesortPublic 与 tuplesort_begin_xxx 变体） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/tuplesort.h:220` |
| PG7-63 | 排序支持函数（SortSupport / BTSORTSUPPORT_PROC） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/sortsupport.h:60` |
| PG7-64 | 动态库的魔数与初始化（PG_MODULE_MAGIC / _PG_init / PG_FUNCTION_INFO_V1） | X04 对接 · S29 | 勉强 | 一致 | X04 对接 · S29 | 勉强 | — | `src/include/fmgr.h:530` |
| PG7-65 | 返回集合函数的两种写法（SRF_FIRSTCALL_INIT 多次调用 / InitMaterializedSRF 物化） | 目录外 · 照抄的样板骨架 | — | 裁决 | 目录外 | — | — | `src/include/funcapi.h:57` |
| PG7-66 | 软错误返回（ErrorSaveContext / errsave / ereturn） | 目录外 · 错误的表达与分类 | — | 一致 | 目录外 | — | — | `src/include/nodes/miscnodes.h:44` |
| PG7-67 | 变长类型的取参与脱 TOAST 约定（PG_GETARG_*_PP / PG_DETOAST_DATUM_PACKED / PG_FREE_IF_COPY） | 不计入 | — | 裁决 | 不计入 | — | — | `src/include/fmgr.h:248` |
| PG7-68 | 展开对象（ExpandedObjectMethods / ExpandedObjectHeader） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/expandeddatum.h:74` |
| PG7-69 | 规划器支持函数（prosupport / SupportRequest* 节点） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/nodes/supportnodes.h:146` |
| PG7-70 | JSON 解析的语义动作回调表（JsonSemAction） | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/common/jsonapi.h:151` |
| PG7-71 | 区域设置提供者的分派与方法表（pg_locale：builtin / icu / libc） | X01 插件 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/utils/pg_locale.h:65` |
| PG7-72 | 哈希函数与扩展哈希函数成对（hashXXX / hashXXXextended，HASHSTANDARD_PROC / HASHEXTENDED_PROC） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/hash.h:355` |
| PG7-73 | 关键字表加二分或首字符索引的词法写法（datetime 的 datetktbl / formatting 的 DCH_keywords） | X03 表驱动 | 勉强 | 一致 | 不计入 | — | — | `src/backend/utils/adt/datetime.c:106` |
| PG7-74 | 权限名字符串映射表与 has_xxx_privilege 多变体（acl.c 的 priv_map） | X03 表驱动 | 勉强 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/backend/utils/adt/acl.c:2088` |

<a id="pg8"></a>

## PG8 复制

清点到 44 条，计入 41 条，其中归进 14 个构形 33（80.5%），归进候选 4 条，目录外 4 条。

第二轮（17 个构形）：计入 33 条，其中归进构形 32（97.0%），归进候选 1 条，目录外 0 条。

第三轮（55 个变体）：筛查者点到 5 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG8-01 | 输出插件回调表（OutputPluginCallbacks / _PG_output_plugin_init） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/replication/output_plugin.h:216` |
| PG8-02 | WAL 接收的传输函数表（WalReceiverFunctionsType） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/replication/walreceiver.h:416` |
| PG8-03 | 资源管理器的解码入口（rm_decode / xxx_decode） | X01 插件 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/xlog_internal.h:353` |
| PG8-04 | 逻辑解码主干流水线（WAL → decode → ReorderBuffer → 输出插件） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X09 数据流图 · P03 | 勉强 | — | `src/backend/replication/logical/logical.c:181` |
| PG8-05 | ReorderBuffer 回调与 *_cb_wrapper 包装层 | X12 钩子 · 要新变体 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/replication/logical/logical.c:324` |
| PG8-06 | 复制命令语法与分派（repl_gram.y / exec_replication_command） | X03 表驱动 · S24 | 勉强 | 一致 | X03 表驱动 · S24 | 勉强 | — | `src/backend/replication/repl_gram.y:114` |
| PG8-07 | walsender 主循环与 send_data 回调（WalSndLoop / WalSndSendDataCallback） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `src/backend/replication/walsender.c:285` |
| PG8-08 | 复制槽的创建、获取、释放生命周期（ReplicationSlot） | X05 步骤链与撤销 · S09 | 勉强 | 裁决 | X10 发布与下线 · S15 | 勉强 | — | `src/backend/replication/slot.c:378` |
| PG8-09 | 复制槽落盘、检查点与失效原因表（SaveSlotToPath / SlotInvalidationCauses） | X04 对接 · S29 | 勉强 | 一致 | 不计入 | — | — | `src/backend/replication/slot.c:68` |
| PG8-10 | 同步复制等待队列（SyncRepWaitForLSN / SyncRepReleaseWaiters） | X11 异步与延后 · S18 | 勉强 | 一致 | 不计入 | — | — | `src/backend/replication/syncrep.c:149` |
| PG8-11 | 共享内存子系统注册（ShmemCallbacks / PG_SHMEM_SUBSYSTEM） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 | 勉强 | — | `src/include/storage/shmem.h:122` |
| PG8-12 | walsender-walreceiver 流复制消息协议（PqReplMsg_*） | X04 对接 · S29 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/libpq/protocol.h:80` |
| PG8-13 | 逻辑复制消息：LogicalRepMsgType 的写端、读端与 apply 分派 | X04 对接 · S29 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `src/include/replication/logicalproto.h:59` |
| PG8-14 | 逻辑复制 worker 类型与启动入口（LogicalRepWorkerType / logicalrep_worker_launch） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/replication/worker_internal.h:28` |
| PG8-15 | 表与序列初始同步状态机（SUBREL_STATE_* / pg_subscription_rel） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/include/catalog/pg_subscription_rel.h:66` |
| PG8-16 | 流式大事务的应用方式（TransApplyAction） | 目录外 · 某个领域特有的设计 | — | 裁决 | 不计入 | — | — | `src/backend/replication/logical/worker.c:378` |
| PG8-17 | 并行应用 worker 池与 leader 协议（ParallelApplyWorkerInfo / pa_* 锁） | 目录外 · 并发与等待的规矩 | — | 一致 | 不计入 | — | — | `src/include/replication/worker_internal.h:204` |
| PG8-18 | 应用冲突类型与报告（ConflictType / ReportApplyConflict） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/include/replication/conflict.h:64` |
| PG8-19 | 保留死元组的推进阶段（RetainDeadTuplesPhase / process_rdt_phase_transition） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/backend/replication/logical/worker.c:399` |
| PG8-20 | 按失效回调维护的本地缓存（CacheRegisterRelcacheCallback / SyscacheCallback） | X12 钩子 · S20 | 贴合 | 一致 | X17 缓存与失效 · S39 | 贴合 | — | `src/backend/replication/logical/relation.c:125` |
| PG8-21 | 复制源与进度记录（replication origin / RM_REPLORIGIN_ID） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 一致 | X15 恢复与对账 | 勉强 | — | `src/backend/replication/logical/origin.c:867` |
| PG8-22 | 逻辑解码消息的 WAL 记录（LogLogicalMessage / RM_LOGICALMSG_ID） | X01 插件 · S01 | 勉强 | 裁决 | 不计入 | — | — | `src/backend/replication/logical/message.c:43` |
| PG8-23 | 历史目录快照构建状态机与落盘（SnapBuildState / SnapBuildOnDisk） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `src/include/replication/snapbuild.h:58` |
| PG8-24 | 大事务内存限额、溢写磁盘与提前流式输出（logical_decoding_work_mem） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | — | `src/backend/replication/logical/reorderbuffer.c:226` |
| PG8-25 | 备库槽同步（slotsync worker 与 pg_sync_replication_slots） | 不计入 | — | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `src/backend/replication/logical/slotsync.c:1106` |
| PG8-26 | 动态开关逻辑解码与 effective_wal_level（logicalctl） | 候选 C19 一致性收敛式版本切换 | 贴合 | 一致 | 候选 C19 一致性收敛式版本切换 | 勉强 | — | `src/backend/replication/logical/logicalctl.c:402` |
| PG8-27 | WalRcvData 状态机与 startup 进程的协作（WalRcvState） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/include/replication/walreceiver.h:47` |
| PG8-28 | WalSnd 槽位与状态（WalSndCtl->walsnds / WalSndState） | 不计入 | — | 裁决 | 不计入 | — | — | `src/include/replication/walsender_private.h:24` |
| PG8-29 | SQL 可调用的复制管理函数（PG_FUNCTION_ARGS + pg_proc.dat） | X03 表驱动 · S24 | 贴合 | 一致 | X03 表驱动 · S24 | 勉强 | — | `src/backend/replication/slotfuncs.c:77` |
| PG8-30 | apply_handle_* 处理函数的固定骨架（begin_replication_step / handle_streamed_transaction） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/backend/replication/logical/worker.c:733` |
| PG8-31 | apply 出错处理：disable_on_error 与 skiplsn 跳过事务 | X07 重试与升级 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | — | `src/backend/replication/logical/worker.c:5689` |
| PG8-32 | 重启接续位置与向发布端汇报进度（lsn_mapping / send_feedback / origin 进度） | 目录外 · 先记后做与断点接续 | — | 一致 | X15 恢复与对账 · 要新变体 | 勉强 | — | `src/backend/replication/logical/worker.c:3950` |
| PG8-33 | launcher 保证每订阅一个 worker 与重拉节流（last_start_times / wal_retrieve_retry_interval） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `src/backend/replication/logical/launcher.c:1207` |
| PG8-34 | 订阅配置变化时 worker 自行退出重启（maybe_reread_subscription / apply_worker_exit） | X11 异步与延后 · S19 | 贴合 | 一致 | X17 缓存与失效 · S39 | 勉强 | — | `src/backend/replication/logical/worker.c:5094` |
| PG8-35 | apply/同步 worker 的入口骨架与订阅对象命名（SetupApplyOrSyncWorker / FinishSyncWorker / ReplicationOriginNameForLogicalRep） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `src/backend/replication/logical/worker.c:6034` |
| PG8-36 | pgoutput 选项解析与协议版本协商（parse_output_parameters / proto_version） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/backend/replication/pgoutput/pgoutput.c:290` |
| PG8-37 | pgoutput 的 RelationSyncEntry：schema 只发一次、行过滤与列过滤 | 目录外 · 缓存与失效 | — | 裁决 | X17 缓存与失效 · S38 | 勉强 | — | `src/backend/replication/pgoutput/pgoutput.c:126` |
| PG8-38 | walsender 的超时、保活与复制延迟跟踪（wal_sender_timeout / LagTracker） | 候选 C05 看门狗与期限 | 贴合 | 一致 | X16 期限与心跳 · S37 | 勉强 | — | `src/backend/replication/walsender.c:2999` |
| PG8-39 | walsender 停机排空流程（INIT_STOPPING / SIGUSR2 / WalSndDone / wal_sender_shutdown_timeout） | X10 发布与下线 · S16 | 贴合 | 一致 | X10 发布与下线 · S16 | 勉强 | — | `src/backend/replication/walsender.c:3827` |
| PG8-40 | walreceiver 的唤醒时刻表（WalRcvWakeupReason / WalRcvComputeNextWakeup） | 候选 C05 看门狗与期限 | 勉强 | 一致 | 不计入 | — | — | `src/backend/replication/walreceiver.c:121` |
| PG8-41 | ReorderBuffer 的 TOAST 分块重组（ReorderBufferToastAppendChunk / ReorderBufferToastReplace） | 不计入 | — | 裁决 | 不计入 | — | — | `src/backend/replication/logical/reorderbuffer.c:5115` |
| PG8-42 | 复制槽失效的触发与执行流程（InvalidateObsoleteReplicationSlots） | X10 发布与下线 · S16 | 勉强 | 裁决 | X10 发布与下线 · 要新变体 | 勉强 | — | `src/backend/replication/slot.c:2226` |
| PG8-43 | 槽使用前的前置检查（CheckSlotPermissions / CheckSlotRequirements / CheckLogicalDecodingRequirements） | X14 上下文契约 · S31 | 勉强 | 一致 | X14 上下文契约 · S31 | 勉强 | — | `src/backend/replication/slot.c:1671` |
| PG8-44 | SQL 槽函数的共享实现与薄包装（pg_logical_slot_get_changes_guts / copy_replication_slot） | X03 表驱动 · S24 | 勉强 | 一致 | 不计入 | — | — | `src/backend/replication/logical/logicalfuncs.c:99` |

<a id="pg9"></a>

## PG9 命令行工具与测试设施

清点到 61 条，计入 52 条，其中归进 14 个构形 44（84.6%），归进候选 1 条，目录外 7 条。

第二轮（17 个构形）：计入 49 条，其中归进构形 44（89.8%），归进候选 0 条，目录外 5 条。

第三轮（55 个变体）：筛查者点到 3 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG9-01 | 归档格式函数表（ArchiveHandle 里的 *Ptr 字段） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/bin/pg_dump/pg_backup_archiver.h:251` |
| PG9-02 | 压缩后端函数表（CompressorState / CompressFileHandle） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/bin/pg_dump/compress_io.h:56` |
| PG9-03 | 可转储对象类型表（DumpableObjectType 与 get/dump 配对） | X03 表驱动 · S24 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `src/bin/pg_dump/pg_dump.h:41` |
| PG9-04 | UpgradeTask：逐库并行查询任务（pg_upgrade task.c） | X11 异步与延后 · S18 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/bin/pg_upgrade/pg_upgrade.h:530` |
| PG9-05 | 数据类型使用检查表（DataTypesUsageChecks / data_types_usage_checks[]） | X03 表驱动 | 贴合 | 一致 | X03 表驱动 · S23 | 勉强 | — | `src/bin/pg_upgrade/check.c:106` |
| PG9-06 | psql 反斜杠命令分派（exec_command_xxx） | X03 表驱动 · S24 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `src/bin/psql/command.h:24` |
| PG9-07 | psql 变量钩子（VariableSpace 与 SetVariableHooks） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `src/bin/psql/variables.h:66` |
| PG9-08 | tab 补全规则链与 gen_tabcomplete.pl 生成 switch | X03 表驱动 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `src/bin/psql/tab-complete.in.c:1411` |
| PG9-09 | psql 的 SQL 词法器作为共享前端库（PsqlScanState / PsqlScanCallbacks） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/fe_utils/psqlscan.l:20` |
| PG9-10 | astreamer：归档流水线（astreamer_ops） | X09 数据流图 · P03 | 勉强 | 一致 | X09 数据流图 · P03 | 勉强 | — | `src/include/fe_utils/astreamer.h:140` |
| PG9-11 | pg_rewind 数据源接口（rewind_source） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/bin/pg_rewind/rewind_source.h:23` |
| PG9-12 | WAL 写入方式函数表（WalWriteMethodOps） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/bin/pg_basebackup/walmethods.h:41` |
| PG9-13 | 前端程序固定开头（pg_logging_init、set_pglocale_pgservice、getopt_long、handle_help_version_opts） | 目录外 · 照抄的样板骨架 | — | 裁决 | 目录外 | — | — | `src/bin/initdb/initdb.c:3226` |
| PG9-14 | 翻译目录配置（每个程序一个 nls.mk） | 目录外 · 照抄的样板骨架 | — | 裁决 | X02 自注册与装配 · S32 | 勉强 | — | `src/bin/pg_dump/nls.mk:2` |
| PG9-15 | ParallelSlot：多连接并行跑命令（fe_utils/parallel_slot） | X11 异步与延后 · S18 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | S48 并发名额 · 勉强 | `src/include/fe_utils/parallel_slot.h:18` |
| PG9-16 | 表格输出格式分派（printTable 与 enum printFormat） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `src/include/fe_utils/print.h:28` |
| PG9-17 | 备份清单解析回调（JsonManifestParseContext） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `src/include/common/parse_manifest.h:39` |
| PG9-18 | pg_waldump 的 rmgr 描述表（PG_RMGR X 宏） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/bin/pg_waldump/rmgrdesc.c:35` |
| PG9-19 | ArchiveEntry 与 ARCHIVE_OPTS：把对象写成 TOC 条目（含 dumpFn/defnFn 回调） | X04 对接 · S07 | 勉强 | 裁决 | X04 对接 · S07 | 勉强 | — | `src/bin/pg_dump/pg_backup_archiver.h:421` |
| PG9-20 | initdb 的固定初始化序列（initialize_data_directory） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/bin/initdb/initdb.c:3048` |
| PG9-21 | pgbench 表达式函数表（PgBenchFunction、PGBENCH_FUNCTIONS、evalStandardFunc） | X03 表驱动 · S24 | 勉强 | 一致 | X03 表驱动 · S24 | 勉强 | — | `src/bin/pgbench/pgbench.h:65` |
| PG9-22 | pgbench 脚本命令与内置脚本（MetaCommand、builtin_script） | X03 表驱动 · S24 | 勉强 | 一致 | X03 表驱动 · S24 | 勉强 | — | `src/bin/pgbench/pgbench.c:696` |
| PG9-23 | pgbench 客户端状态机（CSTATE_* 与 advanceConnectionState） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `src/bin/pgbench/pgbench.c:502` |
| PG9-24 | pg_upgrade 主流程（IMPLEMENTATION 里的固定步骤） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/bin/pg_upgrade/pg_upgrade.c:90` |
| PG9-25 | pg_dump 按服务器版本分支的查询（remoteVersion） | X04 对接 | 勉强 | 一致 | X04 对接 | 勉强 | — | `src/bin/pg_dump/pg_backup.h:237` |
| PG9-26 | 文件传输方式选择（TRANSFER_MODE_* 与 COPY_METHOD_*） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `src/bin/pg_upgrade/pg_upgrade.h:268` |
| PG9-27 | pg_regress 的三回调入口（regression_main） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/test/regress/pg_regress.h:33` |
| PG9-28 | 回归测试的调度文件、期望输出与平台变体（schedule / expected / resultmap） | X03 表驱动 · S05 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `src/test/regress/pg_regress.c:1758` |
| PG9-29 | isolation 测试规格语言（specs/*.spec 与 isolationtester） | X03 表驱动 · 要新变体 | 勉强 | 一致 | X03 表驱动 · 要新变体 | 勉强 | — | `src/test/isolation/specparse.y:62` |
| PG9-30 | pg_dump/pg_dumpall/pg_restore 过滤文件（filter.c 与 FilterObjectType） | X04 对接 · S07 | 勉强 | 一致 | 不计入 | — | — | `src/bin/pg_dump/filter.h:49` |
| PG9-31 | TAP 测试框架（PostgreSQL::Test::Cluster / Utils 与 t/NNN_*.pl） | 目录外 · 测试与守门手段 | — | 裁决 | 不计入 | — | — | `src/test/perl/PostgreSQL/Test/Cluster.pm:628` |
| PG9-32 | 每个目录的测试登记：meson.build 里的 tests += {...} 与 Makefile 的 prove_check | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/bin/pg_rewind/meson.build:31` |
| PG9-33 | src/test/modules 测试扩展（一个模块一个小扩展） | 目录外 · 测试与守门手段 | — | 裁决 | 目录外 | — | — | `src/test/modules/README:1` |
| PG9-34 | 注入点（INJECTION_POINT 与 injection_points 测试模块） | X12 钩子 | 勉强 | 一致 | X12 钩子 | 勉强 | — | `src/include/utils/injection_point.h:32` |
| PG9-35 | 高风险测试用 PG_TEST_EXTRA 门控 | 目录外 · 测试与守门手段 | — | 一致 | 目录外 | — | — | `src/test/ssl/t/001_ssltests.pl:20` |
| PG9-36 | 从数据文件生成代码：gen_keywordlist.pl 与 PerfectHash.pm | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/tools/gen_keywordlist.pl:4` |
| PG9-37 | psql 帮助文本从 SGML 文档生成（create_help.pl 生成 sql_help.c） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/bin/psql/create_help.pl:17` |
| PG9-38 | 代码风格工具链约定（pgindent、typedefs.list、headerscheck） | 不计入 | — | 一致 | 不计入 | — | — | `src/tools/pgindent/README:48` |
| PG9-39 | pg_dump 并行 worker 协议（DispatchJobForTocEntry 与 WorkerJobDumpPtr/WorkerJobRestorePtr） | X01 插件 · S01 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `src/bin/pg_dump/parallel.c:1209` |
| PG9-40 | 并行恢复的依赖调度（depCount / revDeps / lockDeps 与就绪堆） | 不计入 | — | 裁决 | 不计入 | — | — | `src/bin/pg_dump/pg_backup_archiver.c:4503` |
| PG9-41 | TOC 条目恢复分段（REQ_SCHEMA/REQ_DATA/REQ_STATS 与 RestorePass） | X03 表驱动 · S05 | 勉强 | 裁决 | 不计入 | — | — | `src/bin/pg_dump/pg_backup_archiver.h:203` |
| PG9-42 | 依赖环修复（repairDependencyLoop 与 repairXxxLoop） | X01 插件 · S04 | 勉强 | 一致 | X01 插件 · S04 | 勉强 | — | `src/bin/pg_dump/pg_dump_sort.c:1172` |
| PG9-43 | pg_upgrade 状态输出协议（prep_status / check_ok / report_status）与日志目录 | 目录外 · 进度、指标与旁路信息 | — | 裁决 | 不计入 | — | — | `src/bin/pg_upgrade/util.c:129` |
| PG9-44 | pg_upgrade --jobs 并行执行（parallel_exec_prog 与 parallel_transfer_all_new_dbs） | 不计入 | — | 一致 | 不计入 | — | — | `src/bin/pg_upgrade/parallel.c:63` |
| PG9-45 | pg_ctl 命令分派与启动/停机等待（CtlCommand、WaitPMResult、ShutdownMode） | 不计入 | — | 一致 | 不计入 | — | — | `src/bin/pg_ctl/pg_ctl.c:68` |
| PG9-46 | 控制文件读写协议（get_controlfile / update_controlfile） | 不计入 | — | 裁决 | 不计入 | — | — | `src/include/common/controldata_utils.h:15` |
| PG9-47 | 出错清理：atexit 回调加 success 标志 | X05 步骤链与撤销 · S09 | 勉强 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/bin/initdb/initdb.c:755` |
| PG9-48 | pg_createsubscriber 的固定步骤（物理备库转逻辑订阅端） | X05 步骤链与撤销 · S08 | 勉强 | 一致 | X05 步骤链与撤销 | 勉强 | — | `src/bin/pg_basebackup/pg_createsubscriber.c:2235` |
| PG9-49 | pg_rewind 文件动作决定表（file_action_t 与 decide_file_action） | X03 表驱动 · S23 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `src/bin/pg_rewind/filemap.h:19` |
| PG9-50 | pg_combinebackup 的文件重建（INCREMENTAL. 文件与 rfile 链） | 不计入 | — | 一致 | 不计入 | — | — | `src/bin/pg_combinebackup/reconstruct.c:37` |
| PG9-51 | pg_verifybackup 校验流水线与错误累积（report_backup_error） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `src/bin/pg_verifybackup/pg_verifybackup.c:342` |
| PG9-52 | 流式接收 WAL：StreamCtl、stream_stop 回调与重连循环 | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/bin/pg_basebackup/receivelog.h:23` |
| PG9-53 | psql \d 系列描述命令（describe.c 每个命令一个函数） | 目录外 · 照抄的样板骨架 | — | 裁决 | 目录外 | — | — | `src/bin/psql/describe.c:78` |
| PG9-54 | psql 发送模式（pset.send_mode 与 PSQL_SEND_*） | X11 异步与延后 · S19 | 勉强 | 裁决 | X11 异步与延后 · S19 | 勉强 | — | `src/bin/psql/settings.h:73` |
| PG9-55 | psql 连接状态同步（do_connect / CheckConnection 与 SyncVariables / UnsyncVariables） | 不计入 | — | 裁决 | X17 缓存与失效 · S39 | 勉强 | — | `src/bin/psql/common.c:359` |
| PG9-56 | pgbench 事务失败与重试（EStatus、canRetryError、doRetry） | X07 重试与升级 · S13 | 勉强 | 一致 | X07 重试与升级 · S13 | 勉强 | — | `src/bin/pgbench/pgbench.c:462` |
| PG9-57 | 前端共用连接参数与建连（ConnParams、connectDatabase、connectMaintenanceDatabase） | 不计入 | — | 一致 | 不计入 | — | — | `src/include/fe_utils/connect_utils.h:25` |
| PG9-58 | exports.txt 加 gen_export.pl：从符号清单生成导出文件 | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `meson.build:3461` |
| PG9-59 | 测试套件私有 Perl 辅助模块（RewindTest、SSL::Server、LdapServer、TestAio、OAuth::Server） | 不计入 | — | 一致 | 不计入 | — | — | `src/bin/pg_rewind/t/RewindTest.pm:114` |
| PG9-60 | 跨版本升级测试的修补规则（PostgreSQL::Test::AdjustUpgrade） | X04 对接 | 勉强 | 一致 | X04 对接 | 勉强 | — | `src/test/perl/PostgreSQL/Test/AdjustUpgrade.pm:74` |
| PG9-61 | 需要专用配置的测试模块：--temp-config、NO_INSTALLCHECK 与 runningcheck:false | X14 上下文契约 · S31 | 勉强 | 一致 | 目录外 | — | — | `src/test/modules/commit_ts/Makefile:4` |

<a id="pg10"></a>

## PG10 客户端库、公共库、扩展与构建

清点到 69 条，计入 67 条，其中归进 14 个构形 57（85.1%），归进候选 3 条，目录外 7 条。

第二轮（17 个构形）：计入 57 条，其中归进构形 52（91.2%），归进候选 1 条，目录外 4 条。

第三轮（55 个变体）：筛查者点到 3 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| PG10-01 | 可加载模块的魔数块与 _PG_init（PG_MODULE_MAGIC / _PG_init） | X04 对接 · S29 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/include/fmgr.h:530` |
| PG10-02 | C 函数的 V1 调用约定（PG_FUNCTION_INFO_V1 / PG_FUNCTION_ARGS） | X01 插件 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/fmgr.h:425` |
| PG10-03 | 扩展包：.control 文件 + 版本化 SQL 脚本（CREATE EXTENSION） | 候选 C09 路径由 core 规划，实现者只写相邻的弧 | 勉强 | 一致 | 候选 C09 路径由 core 规划，实现者只写相邻的弧 | 勉强 | — | `src/backend/commands/extension.c:695` |
| PG10-04 | 全局钩子变量与「记住前一个再串起来」写法（*_hook） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `src/include/executor/executor.h:77` |
| PG10-05 | 扩展自定义配置项（DefineCustom*Variable / MarkGUCPrefixReserved） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 贴合 | — | `src/include/utils/guc.h:369` |
| PG10-06 | 扩展向 postmaster 申请共享资源：shmem_request_hook / shmem_startup_hook / 命名 LWLock / DSM 注册表 | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 | 勉强 | — | `src/include/miscadmin.h:540` |
| PG10-07 | 扩展自带后台进程（BackgroundWorker / RegisterBackgroundWorker） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/include/postmaster/bgworker.h:122` |
| PG10-08 | 索引访问方法的 handler 函数返回 IndexAmRoutine（CREATE ACCESS METHOD ... TYPE INDEX） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/amapi.h:326` |
| PG10-09 | 操作符类的编号支持函数（GiST / GIN 等的 support procedure） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/gist.h:32` |
| PG10-10 | 外部数据包装器 handler 返回 FdwRoutine（CREATE FOREIGN DATA WRAPPER ... HANDLER） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/foreign/fdwapi.h:208` |
| PG10-11 | TABLESAMPLE 方法 handler 返回 TsmRoutine | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/access/tsmapi.h:56` |
| PG10-12 | 文本搜索字典模板的 init / lexize 函数对（CREATE TEXT SEARCH TEMPLATE） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/tsearch/ts_parse.c:208` |
| PG10-13 | 逻辑解码输出插件（_PG_output_plugin_init / OutputPluginCallbacks） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/replication/output_plugin.h:38` |
| PG10-14 | WAL 归档模块（_PG_archive_module_init / ArchiveModuleCallbacks） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/archive/archive_module.h:45` |
| PG10-15 | 基础备份目标（BaseBackupAddTarget） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/backup/basebackup_target.h:43` |
| PG10-16 | EXPLAIN 的扩展选项与扩展私有状态（RegisterExtensionExplainOption / GetExplainExtensionId） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/commands/explain_state.h:100` |
| PG10-17 | pg_plan_advice 的建议提供者（pg_plan_advice_add_advisor） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `contrib/pg_plan_advice/pg_plan_advice.h:70` |
| PG10-18 | 事务与资源清理回调（RegisterXactCallback / ResourceOwnerDesc） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/access/xact.h:495` |
| PG10-19 | C 写的触发器函数（TriggerData / CALLED_AS_TRIGGER） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 勉强 | — | `src/include/commands/trigger.h:26` |
| PG10-20 | 在 C 函数里通过 SPI 执行 SQL（SPI_connect / SPI_finish） | 不计入 | — | 裁决 | X05 步骤链与撤销 · S09 | 勉强 | — | `src/include/executor/spi.h:108` |
| PG10-21 | 返回多行的 C 函数（SRF_FIRSTCALL_INIT 多次调用 / InitMaterializedSRF 物化） | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `src/include/funcapi.h:299` |
| PG10-22 | 用 C 实现的新数据类型：输入输出函数 + CREATE TYPE | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/include/catalog/pg_type.h:135` |
| PG10-23 | 过程语言：call_handler + inline_handler + validator（CREATE LANGUAGE） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/backend/utils/fmgr/fmgr.c:438` |
| PG10-24 | 过程语言类型转换器（CREATE TRANSFORM / get_transform_fromsql） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `src/backend/utils/cache/lsyscache.c:2432` |
| PG10-25 | libpq 连接建立状态机（PQconnectPoll / ConnStatusType） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/libpq-fe.h:341` |
| PG10-26 | libpq 查询进行状态与协议消息解析（PGAsyncStatusType / pqParseInput3） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/libpq-int.h:216` |
| PG10-27 | libpq 连接参数表 PQconninfoOptions | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 勉强 | — | `src/interfaces/libpq/fe-connect.c:200` |
| PG10-28 | libpq 事件回调（PGEventProc / PQregisterEventProc） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 贴合 | — | `src/interfaces/libpq/libpq-events.h:69` |
| PG10-29 | 客户端 SASL 认证机制表（pg_fe_sasl_mech） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `src/interfaces/libpq/fe-auth-sasl.h:43` |
| PG10-30 | libpq 对外的认证数据钩子（PQsetAuthDataHook / PGauthData）与 libpq-oauth 插件接口 | X01 插件 · S01 | 勉强 | 裁决 | X12 钩子 · S41 | 勉强 | — | `src/interfaces/libpq/fe-auth.c:1588` |
| PG10-31 | libpq 的安全传输分流（pqsecure_read / pqsecure_write 与 SSL、GSSAPI 实现） | X01 插件 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/fe-secure.c:167` |
| PG10-32 | libpq 的导出符号表与禁用函数检查（exports.txt / libpq_check.pl） | X03 表驱动 · S30 | 贴合 | 裁决 | X03 表驱动 · S30 | 勉强 | — | `src/interfaces/libpq/exports.txt:3` |
| PG10-33 | 前后端同源共用的公共库（src/common，FRONTEND 宏，libpgcommon 的 _shlib/_srv/静态三种构建） | 目录外 · 新旧并存与多形态 | — | 裁决 | 目录外 | — | — | `src/common/psprintf.c:17` |
| PG10-34 | libpgport 的平台替换函数（configure 探测 + 缺失才编译） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/port/meson.build:76` |
| PG10-35 | 运行期按 CPU 能力选择实现（函数指针先指向 choose 函数再改写） | X01 插件 · 要新变体 | 勉强 | 裁决 | X01 插件 · 要新变体 | 勉强 | — | `src/include/port/pg_bitutils.h:287` |
| PG10-36 | 关键字清单头文件与 PG_KEYWORD 宏（kwlist.h / gen_keywordlist.pl） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/parser/kwlist.h:7` |
| PG10-37 | 从数据文件生成代码和头文件（.dat / .txt + Perl 生成脚本） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/backend/catalog/genbki.pl:4` |
| PG10-38 | 安全标签提供者（register_label_provider / SECURITY LABEL） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `src/include/commands/seclabel.h:31` |
| PG10-39 | 两套并行的构建系统：每个目录同时有 Makefile 和 meson.build | 目录外 · 新旧并存与多形态 | — | 一致 | 不计入 | — | — | `meson.build:3706` |
| PG10-40 | PGXS：扩展的外置构建规则（pgxs.mk / contrib-global.mk） | X03 表驱动 · 要新变体 | 勉强 | 一致 | 目录外 | — | — | `src/makefiles/pgxs.mk:21` |
| PG10-41 | 测试登记：REGRESS / TAP_TESTS / ISOLATION 与 meson 的 tests += {...} | X02 自注册与装配 · S32 | 贴合 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `src/makefiles/pgxs.mk:47` |
| PG10-42 | ecpg：预处理器把嵌入式 SQL 改写成 ECPGdo 调用，运行库执行 | X03 表驱动 · S30 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/ecpg/preproc/meson.build:40` |
| PG10-43 | 取消请求复用连接状态机（PQcancelCreate / PQcancelStart / PQcancelPoll） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/fe-cancel.c:68` |
| PG10-44 | 管道模式的命令队列（PGcmdQueueEntry / pipelineStatus） | X11 异步与延后 · S18 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/libpq-int.h:345` |
| PG10-45 | 多主机尝试与目标服务器选择（try_next_host / try_next_addr / target_session_attrs / load_balance_hosts） | X01 插件 · S04 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/libpq/libpq-int.h:535` |
| PG10-46 | 连接参数取值优先级：连接串 > 服务文件 > 环境变量 > 编译默认值，密码另走 passfile | 候选 C13 分层覆盖的参数来源 | 贴合 | 一致 | X12 钩子 · S43 | 勉强 | S50 分层取值 · 勉强 | `src/interfaces/libpq/fe-connect.c:6655` |
| PG10-47 | libpq 线程安全约定（pg_g_threadlock / pglock_thread / PGconn 不共享） | X14 上下文契约 · S31 | 勉强 | 一致 | X14 上下文契约 · S31 | 勉强 | — | `src/interfaces/libpq/libpq-int.h:746` |
| PG10-48 | 服务端错误/通知消息的字段化（PG_DIAG_* 字段码与 PQresultErrorField） | X04 对接 · S29 | 贴合 | 一致 | X04 对接 · S29 | 勉强 | — | `src/include/postgres_ext.h:55` |
| PG10-49 | PL/pgSQL 语句节点：cmd_type 枚举 + 每种语句在几处 switch 里各有一个分支（PLPGSQL_STMT_*） | 目录外 · 一族固定种类的多点分派 | — | 一致 | 目录外 | — | — | `src/pl/plpgsql/src/plpgsql.h:105` |
| PG10-50 | PL/pgSQL 插桩接口（PLpgSQL_plugin / rendezvous variable "PLpgSQL_plugin"） | X12 钩子 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `src/pl/plpgsql/src/plpgsql.h:1124` |
| PG10-51 | 过程语言函数的编译缓存与失效（按 pg_proc 行的 xmin + tid 判断是否过期，funccache.c） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S40 | 贴合 | — | `src/include/utils/funccache.h:120` |
| PG10-52 | PL 里的异常块与子事务：BeginInternalSubTransaction + PG_TRY + 回滚后把错误转成语言异常 | X05 步骤链与撤销 · S09 | 勉强 | 裁决 | X06 先验后提交 · S11 | 勉强 | — | `src/pl/plpgsql/src/pl_exec.c:1828` |
| PG10-53 | PL 里 SQL 值与语言值的转换：每个类型缓存一套转换信息（PLyDatumToOb / plperl_sv_to_datum / arg_out_func） | X04 对接 · S07 | 勉强 | 一致 | 不计入 | — | — | `src/pl/plpython/plpy_typeio.h:28` |
| PG10-54 | ecpg 预处理器语法合成：gram.y + ecpg.addons（block / addon / rule）+ parse.pl | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/interfaces/ecpg/preproc/parse.pl:203` |
| PG10-55 | ecpg 宿主变量的类型码序列（ECPGt_* 与 ECPGt_EOIT / ECPGt_EORT 结尾的变参） | X04 对接 | 勉强 | 一致 | 不计入 | — | — | `src/interfaces/ecpg/include/ecpgtype.h:43` |
| PG10-56 | ecpglib 的线程私有状态（pthread_key + pthread_once：当前连接、sqlca、描述符表） | 不计入 | — | 一致 | 不计入 | — | — | `src/interfaces/ecpg/ecpglib/connect.c:18` |
| PG10-57 | 前端程序的公共约定：pg_malloc 系列 + pg_log_* 日志 + pg_fatal 退出（fe_memutils / logging） | X04 对接 | 勉强 | 一致 | 不计入 | — | — | `src/include/common/logging.h:108` |
| PG10-58 | 加密后端二选一：同一套 pg_cryptohash / pg_hmac 接口的 OpenSSL 实现与内置实现 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 | 勉强 | — | `src/include/common/cryptohash.h:32` |
| PG10-59 | Unicode 数据表：生成后的头文件入库，按需用 update-unicode 重新生成 | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `src/common/unicode/Makefile:24` |
| PG10-60 | 原子操作与自旋锁的平台分层（port/atomics.h → arch-*.h → generic-*.h → fallback.h → generic.h；s_lock.h 的 TAS） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `src/include/port/atomics.h:69` |
| PG10-61 | Windows 兼容层：win32_port.h 宏重定向 + src/port/win32*.c 提供 pg 版本的系统函数 | X04 对接 | 勉强 | 一致 | X04 对接 | 勉强 | — | `src/include/port.h:24` |
| PG10-62 | contrib 的多版本 C 入口（函数名带 _1_N 后缀，旧 SQL 脚本继续指向旧入口） | X04 对接 · S29 | 贴合 | 一致 | X04 对接 · S29 | 勉强 | — | `contrib/pg_stat_statements/pg_stat_statements.c:106` |
| PG10-63 | 扩展状态落盘与重载：on_shmem_exit 写文件，启动时读文件并校验头部 | 目录外 · 对账与重启恢复 | — | 一致 | 目录外 | — | — | `contrib/pg_stat_statements/pg_stat_statements.c:88` |
| PG10-64 | 按服务器/用户映射缓存的哈希表 + 系统缓存失效回调（CacheRegisterSyscacheCallback） | X12 钩子 · S20 | 贴合 | 裁决 | X17 缓存与失效 · S39 | 贴合 | — | `contrib/postgres_fdw/connection.c:259` |
| PG10-65 | btree_gist 的类型描述表（gbtree_ninfo / gbtree_vinfo）：一套通用 GiST 支持函数加每类型一张表 | X03 表驱动 · S24 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `contrib/btree_gist/btree_utils_num.h:52` |
| PG10-66 | pgcrypto 的算法按名字查表（px_find_digest / px_find_cipher + 别名表 + 名字到实现的数组） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `contrib/pgcrypto/px.h:107` |
| PG10-67 | contrib 检查类函数的样板：按索引类型取锁并回调检查（amcheck_lock_relation_and_check） | 目录外 · 照抄的样板骨架 | — | 裁决 | X14 上下文契约 · S31 | 勉强 | — | `contrib/amcheck/verify_common.h:25` |
| PG10-68 | contrib 暴露内部信息的权限设置：C 里 superuser() 检查，或脚本里 REVOKE ALL + GRANT 给预定义角色 | 目录外 · 身份、凭据与权限 | — | 一致 | X03 表驱动 · S24 | 勉强 | — | `contrib/pageinspect/rawpage.c:153` |
| PG10-69 | 系统目录定义规则：catalog 头文件（CATALOG / BKI_* 标注）+ .dat 数据文件，由 Catalog.pm 解析、genbki.pl 生成 | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `src/include/catalog/genbki.h:65` |
