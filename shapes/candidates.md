# 二级候选构形

这里记录勘探中看到、但暂时没有进入目录的构形。下文的「一级」指已经有规格卡的变体（`S01`–`S57`，现在归在 17 个构形下面，见 `shapes/README.md`），「二级」指本页的候选。2026-12-16 有四个候选离开了这一页：C01 升格为 X15 恢复与对账，C05 升格为 X16 期限与心跳，C11 成为 X12 钩子下的变体 S41，C14 并入 S01 规格卡；它们的小节保留在下面作为记录，开头各加了一行「去向」。2026-12-25 又有两个离开：C13 成为 X12 钩子下的变体 S43，C24 成为 X13 限额下的变体 S47。进入一级的条件见 `survey/README.md` 第 2 节：五条判定标准全部满足，其中复现性要求至少 3 个互相独立的子系统。2026-12-28 侦察 16 个开源项目后新记了 C27 到 C37 十一个候选。同一天目录新增的五个变体（S53 进度位点续做、S54 幂等受理、S55 协作式停止、S56 代次隔离、S57 按时刻表触发）都不是从本页升上去的。

## 阅读约定

- 「没进一级的原因」从四类里选：复现不足（少于 3 个独立子系统）、可迁移性待定、行级惯用法、已并入某张一级卡。可以组合。
- 证据标记：**[已核]** 表示本次在 `../linux-7.0` 用 Grep 或 Read 确认过 `路径:行号`；**[笔记引用，未复核]** 表示取自 `survey/` 笔记，行号和计数都没有回源。2026-12-14 的独立核对已把正文里这类标注全部回源处理：对的补了 `路径:行号`，不对的已按源码改写（见文末核对记录），正文不再有该标注。
- 「已核」只表示该位置存在、内容与描述相符，不表示整个构形的论断已经被验证。
- 「升级优先级」是本次复核后的结果，与任务给定的初始优先级不同的地方在小节里注明。

## 总表

| 编号 | 候选 | 一句话 | 没进一级的原因 | 升级优先级 |
|---|---|---|---|---|
| C01 | 意图日志与可重放的延迟操作 | 先持久化「我要做 X」，做完记「X 已做」，崩溃后按类型表重放 | 复现性已满足（走完同一套六步的有 10 家）；可强制性弱（幂等只能靠崩溃注入测试查）；可迁移性待定 | 已升格（2026-12-16）：[X15 恢复与对账](X15-recovery-and-reconcile.md) |
| C02 | 读入即校验 | 校验器绑定在数据类型上，读入路径必经，没过校验不能用 | 同构的只有 XFS、btrfs 两个子系统（cfg80211、ext4 是松散同类）；各实例编码不同 | 中 |
| C03 | 按角色切分的接口面 | 提供者、消费者、machine 各一个头文件，消费者不引用提供者 | 与 S01、S02 邻接，尚未写成可检查的规则 | 高 |
| C04 | 注册即验收 | 实现注册后先过引擎自带测试，通过才对外可见 | 复现不足（只在 crypto 确认，补勘未找到第二个） | 中 |
| C05 | 看门狗与期限 | 每个长时间义务都有引擎监控的期限和超时处置 | 复现性已满足（到期调实现者回调的有 6 家，其中回调能要求重新计时的只有 blk-mq、drm_sched）；「超时与完成只认一个」各家自己写，没有公共辅助 | 已升格（2026-12-16）：[X16 期限与心跳](X16-deadlines-and-heartbeats.md) |
| C06 | 惰性物化 | 先建壳，第一次访问才真正填充，填充函数返回结果码 | 复现集中在 mm 与文件系统的同一个 `vm_ops` 接口；「建壳加首次填充」只是惯用的懒加载；与 S18、05.17 邻接 | 中 |
| C07 | 协作式回收 | 缓存所有者登记「有多少、能放多少」，引擎决定向谁回收多少 | 复现已够（41 个文件、drm、md、virtio、xen、net、fs 都用同一份契约）；与 S27 相邻，边界待划 | 高 |
| C08 | 影子代际快照 | 对象带代际位，提交只翻一个全局位，读者永远看到完整版本 | 已并入 S11 的设计旋钮（第 2 节第 1 条）；复现不足 | 低 |
| C09 | 路径由 core 规划 | 实现者只写相邻状态的弧，多跳路径由 core 查表规划 | 复现不足；与 statemachine 的差别待定 | 中 |
| C10 | 阶段-准入矩阵 | 阶段单调推进，每阶段声明哪些新加入者必须等 | 复现不足（btrfs 单实例） | 中 |
| C11 | 堆叠委托 | 上层对大多数操作原样转发给下层，只拦截需要拦截的 | 复现有了，同构只到骨架（没有一家六步全有）；内核里没有任何一家检查转发是否齐全；就是设计模式里的装饰器 | 已并入（2026-12-16）：X12 钩子下的 [S41 同接口套层](S41-wrapper-stack.md) |
| C12 | 把处理委托给进程外的实现 | 内核不决定时打包成请求交给用户态，等回写后继续 | fs、net、block 三个子系统，骨架三件同构，等待与超时不同构 | 高（上调） |
| C13 | 分层覆盖的参数来源 | 参数来源由低到高固定顺序覆盖，每层只改自己知道的字段 | 复现不足（spi-nor 为主）；2026-12-25 补勘到 SCSI、ATA、网络设备、ASoC 四家，够数了，但它们大多只有一层回调 | 已并入（2026-12-25）：X12 钩子下的 [S43 先缺省后定制](S43-defaults-then-customize.md) |
| C14 | 框架持循环加回调裁决码 | 遍历由框架持有，回调只返回枚举裁决 | mm 之外有 5 处满足（3 个维护域），复现够；可强制性只有 BPF 做返回值范围检查；返回值规则已是 S01 的 R7 | 已并入（2026-12-16）：[S01 接口表](S01-ops-table.md) 的「遍历回调」用法 |
| C15 | 查找结果携带下一步动作 | 查找返回的对象里直接带处理函数，调用方不再分支 | 与策略模式接近，新意有限 | 中 |
| C16 | 模板实例化与依赖级联失效 | 名字表达式解析为模板加参数，下层被取代时上层实例级联失效 | 复现不足（crypto 一处） | 中 |
| C17 | 稳定句柄 | 用不可复用的句柄代替会被复用的编号 | 部分已并入 S15 | 中 |
| C18 | 压力度量加阈值触发器 | 引擎累计停滞时间，使用者注册阈值与窗口 | 复现不足（PSI 一处） | 中 |
| C19 | 一致性收敛式版本切换 | 每个执行者在自己的安全点切换，全体确认后才算完成 | 复现不足（livepatch 一处） | 中 |
| C20 | 零开销开关 | 开关很少变、判断点极频繁，把判断改写进指令流 | 可迁移性待定（偏性能技巧） | 低 |
| C21 | 保证前进的预留池 | 预先留够最小份额，过载时关键路径仍能前进 | S26 没有讲 mempool；机制偏底层 | 低 |
| C22 | 每 CPU 增量与阈值折叠 | 热路径只写本地小增量，超阈值才合并到共享状态 | 已在 S26 第 2 节提到；偏性能技巧 | 低 |
| C23 | 描述符自描述设备 | 设备自带描述，core 解析成表，驱动只在差异处挂钩 | 复现不足；同类实例在别的分区 | 低 |
| C24 | 令牌桶 | 同一算法在三处各自实现，没有统一扩展点 | 没有统一框架；2026-12-25 对照 Spring Cloud 时业务一侧归出同一种写法，回内核按「按键限速」重新找证据，够 4 家 | 已并入（2026-12-25）：X13 限额下的 [S47 按键限速](S47-rate-limit.md) |
| C25 | 晚到成员兼容性矩阵 | 声明晚加入者与已锁定状态冲突时允许、拒绝还是停机 | 复现不足（arm64 一处） | 低 |
| C26 | errseq_t 与调用点静态描述符 | 每观察者游标只报一次错；每个埋点一条可枚举元数据 | 复现弱；偏底层 | 低 |
| C27 | 攒批：量或时间先到就一起做 | 条数到线、时间到线或要关闭，哪个先到就发，结果按件分回 | 框架实例还没回源；和 S19 的「固定边界点」没划清 | 高（可能归 X11） |
| C28 | 在途的按开工时的版本走 | 规则改了，改之前开工的单子仍按旧版办，要挪就显式迁移 | 回了源的框架只有 Flowable 一家；第二家还没对 | 高（可能归 X10） |
| C29 | 按位置跟进：整份加增量，跟丢了重来 | 整份拉取记位置，再接增量，位置太旧就明说并重来 | 本批带不出一手证据，等 Kafka 或 RocketMQ | 高（副本归 X17，订阅是 S20 的加厚） |
| C30 | 流水为准，状态可重放 | 只追加记录，状态由唯一的落账函数推出，定期快照 | 和 S33 的边界没划清 | 中（可能归 X15） |
| C31 | 处理权移交 | 分工变了，原主结清并放手，新主才接 | 大半可由 S53 加 S56 拼出 | 中 |
| C32 | 没人用了才删 | 找出没人引用的再删，正在生成的先保护住 | 本批带不出一手证据 | 中（偏高，可能归 X10） |
| C33 | 事后撤销 | 做成很久以后作废，按记下的清单撤，现场对不上就停 | 本批带不出一手证据；内核对应物没找 | 中（可能归 X05） |
| C34 | 关账线 | 数据会迟到，推一条只进不退的线，线以前认定到齐 | 和 C10 的边界没划清 | 中 |
| C35 | 号段发号 | 从有限号段里发不重复的号，用完归还 | 框架实例两家：一家只有报告，一家只对上发号这一半 | 低 |
| C36 | 告警闩锁 | 发现危险后全体进受限模式，人工解除 | 框架实例只有一个项目 | 中（S45 的邻居） |
| C37 | 定点比对 | 两份都不是权威，定一个截止点比，只发现不修 | 框架实例只有一个项目 | 中（可能归 X15） |
| C38 | 到点做一次，可改期 | 定好时刻做一次，之前可以改期或撤销，停机错过了要有办法 | S57 和 S36 都不接；框架证据只有 Flowable 一家，错过了怎么办它没有可选的办法；内核没取 | 低（证据不够不立卡） |
| C39 | 对方点名的往返环 | 对方每一轮点名要办的几件事，逐件办、逐件回话，再交回去，直到对方不再点名或到了轮数上限 | 只在 agent 框架里见到；业务里的例子弱；内核对应物没找 | 低 |
| C40 | 不合格带错退回重做 | 交来的东西不合格，附上错因退给原来那一方重做，限次，用完按不合格处理 | 三处都在 agent 框架里；和 S44、S13 的边界要写清；内核对应物没找 | 中 |

## 候选小节

### C01 意图日志与可重放的延迟操作（优先级：高）

- **去向（2026-12-16）**：已升格为 [X15 恢复与对账](X15-recovery-and-reconcile.md)，分三个变体：[S33 意图日志与重放](S33-intent-log-replay.md)、[S34 待办标记与重做](S34-dirty-mark-redo.md)、[S35 期望状态对账](S35-desired-state-reconcile.md)。下面是升格前的记录，没有再改；以三张卡为准。

- **定义**：跨多个事务才能完成的更新，先在日志里记一条「意图」，做一部分，再记一条「完成」；崩溃后读日志，凡有意图没完成的按类型重放。每种可延迟操作是一行 ops 表。
- **内核实例**：XFS 的 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49`）、`xfs_defer_add`（`fs/xfs/libxfs/xfs_defer.c:840`）、恢复侧按日志项类型查表的 `xlog_recover_item_ops[]`（`fs/xfs/xfs_log_recover.c:1803`）**[已核]**。回调有 8 个：`create_intent`、`abort_intent`、`create_done`、`finish_item`、`finish_cleanup`、`cancel_item`、`recover_work`、`relog_intent`（`fs/xfs/libxfs/xfs_defer.h:52-66`；2026-12-16 补勘重数，原先写「五个扩展点」不全）；声明了 10 个对外的 `xfs_defer_op_type` 实例（`fs/xfs/libxfs/xfs_defer.h:69-78`，含 rt 变体）加 1 个 static 的 `xfs_barrier_defer_type`（`fs/xfs/libxfs/xfs_defer.c:231`），「约 11 个」属实 **[已核]**。
- **同族线索**：btrfs 回放入口 `replay_one_buffer`（`fs/btrfs/tree-log.c:2769`）、jbd2 恢复 `do_one_pass`（`fs/jbd2/recovery.c:588`）、dm-integrity 日志 `write_journal`（`drivers/md/dm-integrity.c:1106`）**[已核：只确认位置存在，没有读结构，不能据此说同构]**。jbd2 句柄开始时按 `h_total_credits` 向事务预留额度（`fs/jbd2/transaction.c:460`、`:316`）**[已核]**。
- **补勘到的第二个实例（2026-12-14）**：dm 的脏区日志。`struct dm_dirty_log_type` 有 `mark_region`、`clear_region` 两个扩展点（`include/linux/dm-dirty-log.h:29`、`:86-87`），`rh_inc` 在写之前调 `mark_region`（`drivers/md/dm-region-hash.c:506-521`），写完后 `clear_region` 并 `flush`（`drivers/md/dm-region-hash.c:487-502`），崩溃后只重做仍标脏的区域（`dm_rh_recovery_start`，`drivers/md/dm-region-hash.c:648`）。这是「意图先记、完成再清」的配对，在 md/dm 与 XFS 两个独立子系统里都有；但恢复动作是统一的重新同步，不是按类型分派的 `finish_item`，也没有幂等重放的契约，所以只能说前半（意图与完成配对）复现，后半（按类型重放）仍只有 XFS。md 的 write-intent 位图与 `raid5-ppl.c` 当时未读，2026-12-16 已补勘（见下条「补勘」）：位图与 dm 脏区日志同属第（丙）种。
- **补勘（2026-12-16）**：回源把意图日志一类的做法读了一遍，共同点是「动手前先写到持久介质，做完留一个完成标志，崩溃后先于正常服务扫描记录」，按「记什么」分三种。
  - （甲）记下要做的操作，崩溃后按类型重放，5 家。XFS：恢复时按日志项类型查 `xlog_recover_item_ops[]`（`fs/xfs/xfs_log_recover.c:1803`），剩下的意图项由 `xlog_recover_process_intents`（`fs/xfs/xfs_log_recover.c:2589`）逐个交给 `recover_work`。ext4 fast commit：按标签 switch，如 `ext4_fc_replay_link`（`fs/ext4/fast_commit.c:2247-2275`）。ntfs3：在 `do_action` 里按操作码 `switch (op)`（`fs/ntfs3/fslog.c:3093`），每条记录同时带 `redo_op` 与 `undo_op`（`fs/ntfs3/fslog.c:72-73`）。dm-vdo：`vdo_repair`（`drivers/md/dm-vdo/repair.c:1693`）。nvdimm BTT 的 flog，只有一种记录，写入函数 `btt_flog_write`（`drivers/nvdimm/btt.c:384`）。其中真正「每种类型一个处理函数」的只有 XFS，其余用 switch 或只有一种。
  - （乙）把改过的数据块先写进日志，崩溃后原样写回。严格的块日志 4 家：jbd2 的 `jbd2_journal_recover`（`fs/jbd2/recovery.c:282`）、gfs2 的 `gfs2_log_ops`（`fs/gfs2/lops.c:1111`）、md raid5-cache 的 `r5l_recovery_log`（`drivers/md/raid5-cache.c:2443`）、dm-integrity 的 `replay_journal`（`drivers/md/dm-integrity.c:3549`）。逻辑日志 3 家，记的是改后的条目，没有逐条的完成记录：btrfs tree-log 的 `btrfs_recover_log_trees`（`fs/btrfs/tree-log.c:7684`）、f2fs 前滚的 `f2fs_recover_fsync_data`（`fs/f2fs/recovery.c:873`）、ubifs 的 `ubifs_replay_journal`（`fs/ubifs/replay.c:1179`）。
  - （丙）只记「哪里可能不一致」，回来统一重做，7 处，不分类型：ext4 孤儿 `ext4_orphan_cleanup`（`fs/ext4/orphan.c:378`）、btrfs 孤儿项 `btrfs_orphan_cleanup`（`fs/btrfs/inode.c:3712`）、f2fs 孤儿 `f2fs_recover_orphan_inodes`（`fs/f2fs/checkpoint.c:931`）、ubifs 孤儿 `ubifs_mount_orphans`（`fs/ubifs/orphan.c:707`）、XFS unlinked 链 `xlog_recover_process_iunlinks`（`fs/xfs/xfs_log_recover.c:2850`）、md write-intent 位图 `md_bitmap_start`（`drivers/md/md.c:9193`）、dm 脏区日志 `rh_inc`（`drivers/md/dm-region-hash.c:506`）。
  - 是否走完同一套步骤：六步是「先写记录、留完成标志、记录里带新旧依据、崩溃后先于服务扫描、对未完成的走统一入口、记录区有回收规则」。走完六步的有 10 家（xfs、ext4/jbd2、gfs2、ntfs3、md、dm、BTT，加上 btrfs、f2fs、ubifs 各自的孤儿清单）。btrfs、f2fs、ubifs 的日志本身和 raid5-ppl 缺「逐条完成记录」那一步，只算部分。md 与 dm 按维护者分开算两家，合并则少一家。
  - 幂等：「重放必须幂等」只有 ext4 fast commit 写成了注释，原则是「存结果、不存过程」，注释里写的是 `idempotent`（`fs/ext4/fast_commit.c:108-152`）；XFS 没有这条注释。其余家是行为上可重复，没有检查。
  - 不算的：nfsd 的客户端记录（记的是「客户端存在」）、nfs 客户端状态恢复、ceph 的请求重发、SMB 的重放标志、liveupdate，都不是「本机先记后做」。
- **现状（2026-12-16）**：复现性已满足，不再是「只有 XFS 一家」：做完补勘，走完同一套六步的有 10 家（见上面「补勘」）。还弱的一条是可强制性：重放是否幂等，只能靠崩溃注入测试去查，源码里没有机器检查；可迁移性仍待定（业务要自带持久化日志与幂等重放，代价大）。
- **还剩什么没做**：给「重放必须幂等」找一个能自动检查的写法（目前只有 ext4 fast commit 写成了注释）；决定构形的粒度，是只收「记操作、按类型重放」一种，还是把下面三种都收进来当变体（见「建议」）。原先要补勘的 md、dm、btrfs tree-log 已读完。
- **盲测命中（2026-12-16）**：在 PostgreSQL 与 Kubernetes 的覆盖分析里，PostgreSQL 命中 5 条（WAL 记录写入的固定流程、各 rmgr 的 redo 函数、SLRU 的清零与截断记录、redo 函数模板、复制源进度），Kubernetes 命中 2 条（Job 用 finalizer 做不丢不重的计数、DRA 的 Prepare/Unprepare 加检查点）。另有 14 条落在目录外的「对账与重启恢复」「先记后做与断点接续」两个主题里，回答的是同一个问题。详见 [覆盖分析](coverage/README.md)。
- **建议（待仓库作者定）**：升格为新构形，回答「一件事做到一半进程没了，回来怎样接着做完或撤干净」。变体按「事先记多少」分三种：记操作并按类型重放；只记可疑位置，回来统一重做；不记过程，只存期望状态，回来重新对账（Kubernetes 的做法。写这条建议时以为内核里没有对应物，后来回源核对是有的：网络设备的特性协商、蓝牙的扫描模式、NVMe 的命名空间扫描，见 S35 规格卡）。
- **与一级卡的边界（2026-12-14 核对）**：`shapes/S19-settle-at-boundary.md` 第 3 节规则 S19-R12 引用了同一个 `struct xfs_defer_op_type`，并记下「在该结构附近未找到 `finish_item` 要求幂等的注释」，所以「`finish_item` 必须幂等」这一条在源码里没有证据，本候选不能把它当作已核事实。S08 不含持久化与崩溃重放。
- **业务用途**：发件箱与 Saga 日志。每种业务步骤一行：创建意图、完成、重放、取消。是 S08「可逆步骤梯」的持久化版本，补的是进程崩溃后的补偿。

### C02 读入即校验（优先级：中，复现性核对后由高下调）

- **定义**：把「这类数据长什么样才算合法」的校验器绑定到数据类型上；所有读入和写出路径必经校验，其余代码可以假设拿到的是合法的。
- **内核实例（已核；2026-12-14 逐个读过调用路径，见复现性判断）**：XFS 的 `struct xfs_buf_ops`（`fs/xfs/xfs_buf.h:139`），读完成处调用 `verify_read`（`fs/xfs/xfs_buf.c:1174`），写发出前 `xfs_buf_verify_write` 调 `verify_write`（`fs/xfs/xfs_buf.c:1391-1395`），写前校验失败即 `xfs_force_shutdown(..., SHUTDOWN_CORRUPT_INCORE)`（`fs/xfs/xfs_buf.c:1459-1460`）；btrfs 按 key 类型分派的 `check_leaf_item`（`fs/btrfs/tree-checker.c:1951`），由 `btrfs_check_leaf` 在读路径（`fs/btrfs/disk-io.c:444-447`）和写前算校验和处（`fs/btrfs/disk-io.c:289-293`）调用；cfg80211 的 `valid_regdb`（`net/wireless/reg.c:814`），只在加载 `regulatory.db` 固件时调用（`net/wireless/reg.c:1011`、`:1082`）。另有用户态边界的 `copy_struct_from_user`（`include/linux/uaccess.h:395`）**[已核]**。
- **复现性判断（亲自核对后下调）**：XFS 与 btrfs 是同一种结构：校验在块 I/O 的读写两个方向上由存储层自己调用，调用方不需要记得。cfg80211 不是这种结构：它是对一整块外部固件的一次性入口校验，没有绑定到数据类型，也没有「读写必经」的接口，只是该数据只有固件加载一条入口。XFS 一侧也不是绝对必经：`bp->b_ops` 为空时跳过校验（`fs/xfs/xfs_buf.c:1173`、`:1394`）。ext4 是第四处：`ext4_validate_block_bitmap`（`fs/ext4/balloc.c:399`）、`ext4_validate_inode_bitmap`（`fs/ext4/ialloc.c:79`）、`__ext4_ext_check`（`fs/ext4/extents.c:455`）靠各读取点自己调用，用 `set_buffer_verified` 记已校验，属于「约定」而非「类型绑定」。因此按同构标准只有 XFS 与 btrfs 两个子系统，其余是松散的同类，原先的「三个独立子系统，均已核」不成立。
- **已核实的计数**：XFS 在行首定义的 `const struct xfs_buf_ops` 共 31 个（另有 5 个 `static`）；`check_leaf_item` 的 `switch` 里有 20 个 `case` 标签（`fs/btrfs/tree-checker.c:1951-2008`，原笔记写 14 个，有误）；Rust 的 `UserSlice` 经 `reader`、`writer` 消费自身，一次只能拆成一读一写（`rust/kernel/uaccess.rs:80`、`:177-195`）。
- **没进一级**：同构的子系统只有 2 个，加上 ext4 的松散同类也不到 3 个；缺的是可迁移性的收口。XFS 是「类型决定校验器」，btrfs 是「switch 加 case」，后者漏加 case 就放行（`fs/btrfs/tree-checker.c:2008-2015` 的 `switch` 在 `BTRFS_RAID_STRIPE_KEY` 之后直接结束、没有 `default` 分支，未列出的 key 类型 `ret` 保持 0 而返回 `BTRFS_TREE_BLOCK_CLEAN`，已核），两种编码强度不同。
- **升级要补什么**：先定下一种推荐编码（类型绑定 ops）；确认「读接口签名必须带校验器」这条能在构建期检查；ext4 已补勘（见上），但它是调用方自己调用的松散形态，不能算类型绑定；还需要找第三个「存储层在读写路径上自己调校验器」的子系统（候选：f2fs、ocfs2 的 `ocfs2_validate_*`）。
- **业务用途**：入库校验。外部系统、消息、第三方回包的每种数据类型绑定一个校验器，数据访问层强制调用，业务代码不再重复判空判范围。

### C03 按角色切分的接口面（优先级：高）

- **定义**：同一种资源拆成几面：提供者填 ops 注册，消费者按名字取不透明句柄，无注册中心的板级场景再加一份静态 machine 表。引用方向是单向的：消费者头文件不引用提供者头文件，提供者与 machine 头文件可以引用消费者头文件（核对结果见下）。
- **内核实例**：`struct clk_ops`（`include/linux/clk-provider.h:234`）与消费侧 `clk_get`（`include/linux/clk.h:411`）；`struct regulator_ops`（`include/linux/regulator/driver.h:159`）、machine 侧 `struct regulator_init_data`（`include/linux/regulator/machine.h:280`）；`struct gpiod_lookup_table`（`include/linux/gpio/machine.h:43`）；另核对到 nvmem（`include/linux/nvmem-consumer.h`、`include/linux/nvmem-provider.h`）、reset（`include/linux/reset.h`、`include/linux/reset-controller.h`）、interconnect（`include/linux/interconnect.h`、`include/linux/interconnect-provider.h`）、pinctrl（`include/linux/pinctrl/consumer.h`、`include/linux/pinctrl/pinctrl.h`）、iio（`include/linux/iio/consumer.h`、`include/linux/iio/driver.h`）都有 provider 与 consumer 两面的头文件 **[已核]**，加上 clk、regulator、gpio 共 8 个子系统，笔记 z10 10.3 的 8 个属实。
- **复现性判断（亲自核对 include 关系后修正）**：8 个子系统的消费者头文件都没有 `#include` 对应的提供者头文件，这一点成立；但「互不引用」不成立：`include/linux/regulator/driver.h` 与 `include/linux/regulator/machine.h` 都 `#include <linux/regulator/consumer.h>`，`include/linux/interconnect-provider.h` 引用 `include/linux/interconnect.h`。所以规则应写成「消费者不依赖提供者」。machine 面只有 regulator、gpio、pinctrl 三家有独立头文件，clk、nvmem、reset、interconnect、iio 没有，所以「三面」只是可选的第三面。此外 phy 把 `struct phy_ops`（`include/linux/phy/phy.h:99`）和 `phy_get`（`include/linux/phy/phy.h:278`）放在同一个头文件里，核实了笔记的说法。
- **相关**：符号命名空间 `EXPORT_SYMBOL_NS`（`include/linux/export.h:91`）与 modpost 构建期检查（`scripts/mod/modpost.c:1771` 的 `but does not import it` 报错，即使用了符号却没有导入其命名空间）**[已核]**；Rust 三层隔离的文档规则「驱动不得直接用 C 绑定」（`Documentation/rust/general-information.rst:81`）**[已核]**；该规则靠约定，binder 是例外：`drivers/android/binder/` 下的 Rust 文件里有 68 处 `bindings::`，已核。
- **没进一级**：复现已够（8 个子系统都有消费者与提供者分头的头文件），但与 S01、S02 邻接，且还没有写成能机器检查的规则。phy 只有一个头文件（见上），说明分头不是硬规则。
- **升级要补什么**：把它写成依赖方向规则：消费者包不得 import 提供者包，业务包不得 import 底层 SDK 包；给出构建期检查的写法（依赖检查工具）。再选一个内核里确实被机器强制的实例（modpost 命名空间）作为强制侧证据。
- **业务用途**：模块依赖方向的静态检查。支付渠道的「注册方」「调用方」「静态配置」三个包分开，调用方只持有句柄。
- **2026-12-28 侦察补记**：Spring Modulith 有「模块之间谁可以依赖谁」的机器检查，正好补本候选缺的「可检查的规则」。做法是声明允许依赖的名单，扫描编译产物建图，查环并逐条查依赖，见 `ApplicationModules.detectViolations`、`ApplicationModule` 注解和 `VerificationOptions`。要在测试里调 `verify()` 才拦得住。把握中偏高，只有这一个实现。可能归 X14。

### C04 注册即验收（优先级：中，证据偏薄，补勘未找到第二个实例）

- **定义**：实现者注册时，引擎先挂一个占位对象并跑引擎自带的已知答案测试，通过后才对外可见；查找者遇到占位对象就等待。
- **内核实例**：crypto 的查找侧对未测试算法返回 `-EAGAIN`（`crypto/api.c:236-240`），默认给查找加 `CRYPTO_ALG_TESTED` 要求（`crypto/api.c:260-261`），测试线程 `cryptomgr_test`（`crypto/algboss.c:173`），等待带超时 `wait_for_completion_killable_timeout`（`crypto/api.c:213`），测试向量表 `alg_test_descs[]`（`crypto/testmgr.c:4061`）**[已核]**。
- **旁证（不同构形）**：`DEBUG_TEST_DRIVER_REMOVE` 在 probe 成功后立刻 remove 再 probe（`drivers/base/dd.c:669` 的 `test_remove` 受 `CONFIG_DEBUG_TEST_DRIVER_REMOVE` 控制，`drivers/base/dd.c:754-763` 在 probe 成功后 `device_remove` 再 `goto re_probe`）**[已核]**。这是「放大错误」，不是「验收门槛」，不算同一实例。
- **补勘（2026-12-14）**：没有找到第二个实例，两个近似项都不算：TPM 的 `tpm_chip_register` 先调 `tpm_chip_bootstrap`，失败就不注册（`drivers/char/tpm/tpm-chip.c:587-593`），但那是启动设备，不是引擎自带的已知答案用例；`tcp_register_congestion_control` 先调 `tcp_validate_congestion_control`（`net/ipv4/tcp_cong.c:93-99`），只检查必填扩展点是否齐全，不跑测试。
- **没进一级**：复现不足。只有 crypto 一个子系统有「过测试才可见」；regmap 的 KUnit 是 core 自测、没有强制路径的说法没有回源，这里不再作为依据。
- **升级要补什么**：再找两个子系统，要求「实现者注册后，引擎自己跑一遍它带的用例，未通过则不可被选中」。可搜 `selftest`、`self_test`、`register.*test` 的注册路径，例如 drm、media、clocksource 的启动自检。找不到就保持二级。
- **业务用途**：插件式扩展点（风控规则、支付渠道适配器）注册时置为「未验证」，自测通过后才可被调度；FIPS 式分级后果（失败停机、不在白名单则禁用）可对应合规模式。

### C05 看门狗与期限（优先级：高，证据已比预期多）

- **去向（2026-12-16）**：已升格为 [X16 期限与心跳](X16-deadlines-and-heartbeats.md)，分两个变体：[S36 请求期限与超时处置](S36-request-deadline.md)、[S37 心跳与租约](S37-heartbeat-lease.md)（下面「建议」里说的后两种，续约和停滞探测，合成了 S37 一张卡）。下面是升格前的记录，没有再改；以两张卡为准。

- **定义**：每个长时间的义务（一次请求、一个任务、一个等待）都有引擎持有的期限，到期由引擎执行统一的超时处置（上报、摘下、重试、降级），而不是靠义务方自己记得超时。
- **内核实例（均已核；九处的处置方式已于 2026-12-14 逐个读过，见下表）**：clocksource 的 `clocksource_watchdog`（`kernel/time/clocksource.c:424`）；块层请求超时 `blk_mq_check_expired`（`block/blk-mq.c:1708`），nvme 的超时处置 `nvme_timeout`（`drivers/nvme/host/pci.c:1844`）；RCU 停滞检测 `check_cpu_stall`（`kernel/rcu/tree_stall.h:772`）；软锁检测 `is_softlockup`（`kernel/watchdog.c:719`）；挂起任务 `check_hung_task`（`kernel/hung_task.c:226`）；工作队列 `wq_watchdog_timer_fn`（`kernel/workqueue.c:7675`）；sched_ext 的 `scx_watchdog_workfn`（`kernel/sched/ext.c:2828`）；drm_sched 的 `timedout_job` 扩展点（`include/drm/gpu_scheduler.h:461`）。
- **已核实的补充**：`.timedout_job =` 在 14 个文件里出现，其中 13 个是驱动、1 个是测试桩 `drivers/gpu/drm/scheduler/tests/mock_scheduler.c`（原笔记 z11 11.9 的 14 个文件，计数属实）；sched_ext 超时后调 `scx_exit(sch, SCX_EXIT_ERROR_STALL, ...)`（`kernel/sched/ext.c:2816`），由 `scx_disable_workfn`（`kernel/sched/ext.c:4358`）卸掉 BPF 调度器；clocksource 判不稳后 `clocksource_change_rating(cs, 0)` 降级并重选（`kernel/time/clocksource.c:701-704`）。
- **逐点对照（喂、阈值、处置）**：

| 监控点 | 谁来喂 | 阈值来源 | 超时后做什么 |
|---|---|---|---|
| blk-mq | 请求完成即撤销；发出时 `blk_add_timer`（`block/blk-mq.c:1384`） | `q->rq_timeout`，缺省 30 秒（`block/blk-mq.c:4656` 的 `blk_queue_rq_timeout`），可按请求覆盖（`block/blk-timeout.c:138`） | 调驱动扩展点 `mq_ops->timeout`，返回 `BLK_EH_DONE` 或 `BLK_EH_RESET_TIMER` 重新计时（`block/blk-mq.c:1657-1669`） |
| nvme | 同上，请求完成 | `nvme_io_timeout` 30 秒、`admin_timeout` 60 秒（`drivers/nvme/host/core.c:51`、`:56`） | `nvme_timeout` 先发 abort 命令，受 `abort_limit` 限制，不行就 `nvme_dev_disable` 加复位（`drivers/nvme/host/pci.c:1913`、`:1978`） |
| clocksource | 自己的定时器每 `WATCHDOG_INTERVAL` 重挂，拿另一时钟源作参照（`kernel/time/clocksource.c:113`、`:593`） | 编译期常量 `WATCHDOG_THRESHOLD`、`WATCHDOG_MAX_SKEW`（`:119`、`:150`） | 置 `CLOCK_SOURCE_UNSTABLE`，内核线程把评分降到 0 并重选（`:202-219`、`:701-704`） |
| RCU 停滞 | 宽限期推进时重设 `jiffies_stall`（`kernel/rcu/tree_stall.h:207-210`） | `rcu_cpu_stall_timeout`，Kconfig 缺省 21 秒，夹在 3 到 300（`:111-125`） | 打印栈；`scx_rcu_cpu_stall` 先踢 BPF 调度器，`sysctl_panic_on_rcu_stall` 才 panic（`:162-176`） |
| 软锁 | 每 CPU 的 hrtimer 排一个停机线程 `softlockup_fn` 更新时间戳（`kernel/watchdog.c:763-767`，`kernel/watchdog.c:804` 的 `hrtimer_forward_now` 按采样周期重排） | `watchdog_thresh * 2`（`kernel/watchdog.c:630-633`） | 打印、`add_taint`，仅 `softlockup_panic` 时 panic（`kernel/watchdog.c:862-886`） |
| 挂起任务 | 任务自己的上下文切换计数变化即视为活着（`kernel/hung_task.c:105` 的 `t->nvcsw`、`kernel/hung_task.c:125` 的 `last_switch_count`） | `sysctl_hung_task_timeout_secs`，缺省取 Kconfig（`kernel/hung_task.c:53`） | 打印并限次；`sysctl_hung_task_panic` 才 panic（`kernel/hung_task.c:243-268`） |
| 工作队列 | 池的 `last_progress_ts` 与 `wq_watchdog_touched`（`kernel/workqueue.c:7675-7720`） | `wq_watchdog_thresh`，缺省 30 秒，0 关闭（`:7583`、`:7677`） | `BUG: workqueue lockup` 加 `show_all_workqueues`，可选 panic（`:7745-7760` 一带） |
| sched_ext | 任务每次被运行重置 `runnable_at`，外加每半个超时周期的 `scx_watchdog_workfn`（`kernel/sched/ext.c:2810`，`kernel/sched/ext.c:2841` 的 `scx_watchdog_timeout` 除二重排） | BPF 调度器声明 `timeout_ms`，缺省上限 30 秒（`kernel/sched/ext.c:5160-5163`；上限常量 `SCX_WATCHDOG_MAX_TIMEOUT` 在 `kernel/sched/ext_internal.h:13`） | `scx_exit(SCX_EXIT_ERROR_STALL)`，卸载 BPF 调度器、回到内置调度（`kernel/sched/ext.c:2816` 的 `scx_exit(sch, SCX_EXIT_ERROR_STALL`，`kernel/sched/ext.c:4358` 的 `scx_disable_workfn`） |
| drm_sched | 作业入队时 `drm_sched_start_timeout`，每个作业完成再重挂（`drivers/gpu/drm/scheduler/sched_main.c:403-409`、`:507`） | 驱动初始化时给 `sched->timeout`（`drivers/gpu/drm/scheduler/sched_main.c:1324`） | 调驱动扩展点 `timedout_job`，按返回的 `RESET`、`NO_HANG`、`ENODEV` 决定是否重新计时（`drivers/gpu/drm/scheduler/sched_main.c:537-578`） |

- **对照得出的结论**：（2026-12-16 补勘后收窄：下面「只在两个子系统里成立」只对「处置回调能要求重新计时」成立；按「到期调实现者回调」是 6 家，见补勘。）三件套「声明期限、引擎监控、超时扩展点」在 blk-mq（含 nvme）、drm_sched 两个子系统里成立，处置由驱动在扩展点里决定；sched_ext 由实现者声明期限，但处置是引擎固定的卸载；其余五处是引擎内置的检测器，处置固定为打印，panic 只是可选项。喂的方式也分三种：请求完成即喂（blk-mq、drm_sched）、被监控者自己产生进度（RCU、软锁、挂起任务、工作队列、sched_ext）、与参照物比较（clocksource）。
- **补勘（2026-12-16）**：回源再读一遍，按「谁带期限、到期怎么处置」分三种。
  - （甲）在途请求带期限，到期由框架调实现者给的处置回调，6 家。blk-mq（`block/blk-mq.c:1735` 的 `blk_mq_timeout_work`）、drm_sched（`drivers/gpu/drm/scheduler/sched_main.c:537` 的 `drm_sched_job_timedout`）、网络（发送看门狗 `dev_watchdog`，`net/sched/sch_generic.c:500`，回调 `ndo_tx_timeout`，`include/linux/netdevice.h:1462`；分片重组同属 net 不另算，`fqdir->timeout`，`net/ipv4/inet_fragment.c:395`）、SUNRPC（`__rpc_queue_timer_fn`，`net/sunrpc/sched.c:767`，重发由框架的 `xprt_adjust_timeout` 决定，`net/sunrpc/xprt.c:700`）、infiniband MAD（`timeout_sends`，`drivers/infiniband/core/mad.c:2875`）、SCSI 传输类（fc、iscsi、srp 合成一家：`fc_timeout_deleted_rport`，`drivers/scsi/scsi_transport_fc.c:3603`；`session_recovery_timedout`，`drivers/scsi/scsi_transport_iscsi.c:1871`；`rport_dev_loss_timedout`，`drivers/scsi/scsi_transport_srp.c:443`）。这 6 家里，处置回调的返回值能表达「再等等」的只有 blk-mq 和 drm_sched；网络、SUNRPC、SCSI 传输类的回调返回 void，是否重挂由框架决定。蓝牙 HCI、SPI 只算半家（期限由框架定，回调只是事后钩子）。
  - （乙）续约才算活着，到期没有处置回调，框架直接回收，5 家：nfsd 租约（`nfs4_laundromat`，`fs/nfsd/nfs4state.c:6922`）、conntrack（`gc_worker`，`net/netfilter/nf_conntrack_core.c:1513`）、邻居表（`neigh_timer_handler`，`net/core/neighbour.c:1104`）、网桥 FDB 老化（`br_fdb_cleanup`，`net/bridge/br_fdb.c:539`）、内核密钥（`key_garbage_collector`，`security/keys/gc.c:178`）。
  - （丙）停滞探测，被盯者前进时写进度，框架周期检查，超过阈值固定处置，6 家：clocksource 的 `clocksource_watchdog`（`kernel/time/clocksource.c:424`）、RCU 停滞的 `check_cpu_stall`（`kernel/rcu/tree_stall.h:772`）、软锁、挂起任务、工作队列、sched_ext，细节见上面的对照表。另有 2 家只算半个：硬件看门狗框架（到期在硬件里，框架只替喂，`watchdog_next_keepalive`，`drivers/watchdog/watchdog_dev.c:99`）、mac80211 连接监视（`ieee80211_sta_conn_mon_timer`，`net/mac80211/mlme.c:8780`）。
  - 处置固定、没有回调的请求期限也有：FUSE（`fuse_check_timeout`，`fs/fuse/dev.c:73`）、io_uring 关联超时（`io_link_timeout_fn`，`io_uring/timeout.c:350`）、ceph OSD、KUnit，不算（甲）。
  - 是否走完同一套步骤：最小流程是「期限由框架保存、有进展记号、框架持有计时者、到期先判断是否已完成、处置、再决定是否重新计时」。「超时和完成同时发生只认一个」没有公共的辅助函数，各家自己保证：blk-mq 用状态位加引用计数（`req_ref_put_and_test`，`block/blk-mq.c:1703`），scsi 在其上再叠 `SCMD_STATE_COMPLETE`（`drivers/scsi/scsi_error.c:371`），其余有的在锁下摘链表、有的先撤定时器、有的用 `refcount_inc_not_zero`。
- **现状（2026-12-16）**：复现性已满足。原先页面说「带超时扩展点的只有 blk-mq、drm_sched 两家」，这句话只在「处置回调能要求重新计时」这个更严的读法下成立；按「到期由框架调用实现者给的处置回调」数，是 6 家。还弱的是可强制性：各家的互斥写法互不通用，也没有机器检查。
- **还剩什么没做**：决定构形的口径，是只收（甲）一种，还是三种都收当变体（见「建议」）；给「超时与完成只认一个」选一种推荐写法。原先要找的第三家（mmc 是 blk-mq 的使用者，usb 没有框架持有的期限）已查明不成立，但 SUNRPC、infiniband、SCSI 传输类已经补足了家数。
- **盲测命中（2026-12-16）**：在 PostgreSQL 与 Kubernetes 的覆盖分析里，Kubernetes 命中 8 条（选主租约、节点健康宽限期、Deployment 进度期限、调度器 Permit 等待超时、慢 watcher 的时间预算、对等 apiserver 的端点租约、DRA 驱动连接监控、kube-proxy 健康检查），PostgreSQL 命中 2 条（walsender 超时与保活、walreceiver 的唤醒时刻表）。另有 3 条落在目录外的「期限、租约与心跳」主题里。详见 [覆盖分析](coverage/README.md)。
- **建议（待仓库作者定）**：升格为新构形，回答「一件事迟迟不结束，或者对方迟迟没动静，谁来发现、到点怎么处置」。上面三种各作一个变体：在途请求带期限并调处置回调；续约才算活着；停滞探测。
- **与一级卡的边界（2026-12-14 核对）**：`shapes/S01-ops-table.md` 第 3 节规则 R7 引用了 `BLK_EH_DONE/RESET_TIMER` 作为裁决码，只覆盖「超时扩展点的返回值」，没有覆盖期限声明与引擎监控。其余一级卡里没有看门狗或期限监控的实例（对 `watchdog`、`hung_task`、`BLK_EH` 搜索 S12、S13、S16 均无命中）。
- **业务用途**：异步任务执行器、对账、审批超时：每个在途义务带截止时间，由引擎统一扫描并调用超时处置扩展点，与 S16、S27 配合。

### C06 惰性物化（优先级：中，按正文证据由高下调）

- **相关（2026-12-16）**：新增的 [X17 缓存与失效](X17-cache-and-invalidation.md) 里，[S38 未命中填充](S38-fill-on-miss.md) 接住了本候选里「用到才填、同一份只填一次」这一部分；「先建壳」这一半没有并进去，本候选保留。

- **定义**：先建立「壳」（区间与规则），第一次被访问时才由回调真正填充；回调返回按位组合的结果码，引擎据此决定重试、失败或继续。
- **内核实例**：缺页入口 `handle_mm_fault`（`mm/memory.c:6589`）**[已核]**；`vm_operations_struct` 的 `fault`、`page_mkwrite` 扩展点（`include/linux/mm.h:766`、`:774`），结果码 `enum vm_fault_reason`（`include/linux/mm_types.h:1618`），`.fault =` 在 .c 与 .h 文件里共 224 处，其中 `drivers/gpu/drm` 占 105 处 **[已核]**。userfaultfd、DAX、drm 的 fault 回调属同一接口，未单独核对。
- **没进一级**：复现集中在 mm 与文件系统的同一个 `vm_ops` 接口，换到别的机制（例如 `anon_inode`）才算独立；同时它的结果码部分与 C14 重叠，而「建壳加首次访问填充」本身只是惯用的懒加载。
- **升级要补什么**：找至少两个不经 `vm_ops` 的懒加载实例，例如 firmware 请求、EROFS 或 overlayfs 的延迟创建；并确认「结果码由引擎解释」这一点能与 C14 合并成一张卡。
- **业务用途**：聚合根先建壳、首次访问时由处理器装载，处理器返回结构化结果码（已完成、需重试、失败需补偿）。

### C07 协作式回收（优先级：高）

- **定义**：缓存所有者不自己决定何时释放，只登记两个回调：「现有多少可释放」和「请释放 N 个」；引擎按压力、对象数和代价系数决定向谁回收多少，按批调用。
- **内核实例**：`do_shrink_slab`（`mm/shrinker.c:371`），`count_objects` 的契约注释（`include/linux/shrinker.h:63`）**[已核]**。`shrinker_alloc` 与 `shrinker_register` 两段式：`fs/super.c:380` 先 `shrinker_alloc`，`fs/super.c:791`、`:867` 再 `shrinker_register` **[已核]**。list_lru 的 `enum lru_status`（`include/linux/list_lru.h:19`）**[已核]**，是回调裁决码（见 C14）。
- **补勘（2026-12-14）找到了大量独立使用者**：`shrinker_alloc(` 在 41 个 `.c` 文件里调用，分布在 drm（`drivers/gpu/drm/ttm/ttm_pool.c:1346`、`drivers/gpu/drm/i915/gem/i915_gem_shrinker.c:432`、`drivers/gpu/drm/msm/msm_gem_shrinker.c:284` 等 6 个驱动）、md/dm（`drivers/md/raid5.c:7681`、`drivers/md/dm-bufio.c:2590`、`drivers/md/bcache/btree.c:829`）、virtio（`drivers/virtio/virtio_balloon.c:906`，并设置 `scan_objects`、`count_objects`，`:910-911`）、xen（`drivers/xen/xenbus/xenbus_probe_backend.c:304`）、net/sunrpc（`net/sunrpc/auth.c:875-882`），以及 xfs、nfsd、nfs、gfs2、ext4、btrfs、f2fs 等十余个文件系统。这些都按 `include/linux/shrinker.h:58-76` 的同一份契约填 `count_objects` 与 `scan_objects`，返回值含 `SHRINK_EMPTY`、`SHRINK_STOP`。
- **没进一级**：原先写的「复现不足」不成立，复现已够（至少 drm、md、virtio、xen、net、fs 六类互相独立的使用者）；这些使用者共用 mm 里这一个引擎，与 S01 的结构相同，实例数不是障碍。剩下的理由是与 S27「双水位背压」相邻，生命周期两段式已在 S15，以及「引擎决定回收量」的公式是否可抽成扩展点还没核对。
- **升级要补什么**：核对 `do_shrink_slab` 里回收量的公式（`mm/shrinker.c:371` 起）能否抽象成一个扩展点，并划清与 S27、S15 的边界；子系统数已不是缺口，可考虑升级。
- **业务用途**：多个缓存和连接池共享内存预算时，各自只登记「持有量、可释放量」，由统一调度者决定收缩谁。
- **2026-12-28 侦察补记**：有了业务一侧的对照。Spark 的执行内存不够时向存储内存要回空间，再不够就让占用者落盘腾出，见 `UnifiedMemoryManager.acquireExecutionMemory`、`TaskMemoryManager` 和扩展点 `MemoryConsumer.spill`（把握高，位置未逐条回源）。可以考虑升成 X13 下的变体。Spark 是 Scala，要手工读。

### C08 影子代际快照（优先级：低）

- **定义**：每个控制面对象带代际位，全局一个当前代位；提交时只翻转全局位，数据面一次读取就看到整批变更，失败时丢弃新一代。
- **内核实例**：nf_tables 的 `nft_genmask_cur` 与 `nft_genmask_next`（`include/net/netfilter/nf_tables.h:1569`、`:1574`）**[已核]**。`struct nft_chain` 同时带 `genmask` 位（`include/net/netfilter/nf_tables.h:1153`）和当前代、未来代两份规则 blob 指针 `blob_gen_0`、`blob_gen_1`（`include/net/netfilter/nf_tables.h:1143-1144`），可见它是代际位加副本指针并用，不是只用代际位 **[已核]**。
- **没进一级**：已并入 S11「校验后原子提交」的设计旋钮；单独成卡只有 nf_tables 一个子系统的证据，复现不足。
- **与一级卡的边界（2026-12-14 核对）**：已被覆盖。`shapes/S11-validate-then-commit.md` 第 2 节「设计旋钮」第 1 条「副本的粒度」已写 nf_tables 用 `nft_genmask_next` 给新对象打标，并说明放弃时是逆序回退而非丢弃副本。本候选只多了「全局只翻一位、读者一次看到整批」这一点。
- **升级要补什么**：除 nf_tables 外再找一个用代际位而非副本指针做原子切换的子系统（候选：RCU 保护的配置替换、dm 换表 `dm_swap_table` 在 `drivers/md/dm.c:2857` 的 `dm_swap_table` 已核存在但机制是挂起换表，不同）。找不到就保持为 S11 的旋钮。
- **业务用途**：定价表、配置中心的「待生效版本」：写入生成 N+1 版，提交原子切换，读路径永远读到一个完整版本。

### C09 路径由 core 规划，实现者只写相邻的弧（优先级：中）

- **定义**：状态机的「地图」由 core 持有，实现者只实现「从状态 A 单步迁移到相邻状态 B」；请求从 A 到 Z 时 core 查二维表求下一跳，循环调用。
- **内核实例**：VFIO 迁移的 `vfio_mig_get_next_state`（`drivers/vfio/vfio_main.c:664`）**[已核]**；调用 `vfio_mig_get_next_state` 的驱动有 6 个：`drivers/vfio/pci/qat/main.c`、`drivers/vfio/pci/mlx5/main.c`、`drivers/vfio/pci/hisilicon/hisi_acc_vfio_pci.c`、`drivers/vfio/pci/xe/main.c`、`drivers/vfio/pci/virtio/migrate.c`、`drivers/vfio/pci/pds/vfio_dev.c`，笔记的 6 个属实 **[已核]**。mac80211 不是规划：`_sta_info_move_state`（`net/mac80211/sta_info.c:1351-1375`）只检查新旧状态是否相邻，不相邻返回 `-EINVAL`，路径由调用方一步步写出（`net/mac80211/cfg.c:1953-1996` 里连续的 `sta_info_move_state` 调用） **[已核]**；FPGA 只有状态枚举 `enum fpga_mgr_states`（`include/linux/fpga/fpga-mgr.h:35`），未读其迁移，不作实例。
- **没进一级**：复现不足（实质只有 VFIO，其它两处是有序阶段而非规划）；与仓库里已有的 statemachine 构形的边界还没划清，statemachine 要求画出每条边，这里只画相邻边。
- **升级要补什么**：mac80211 已核实不由 core 规划（见上），只能算 VFIO 单实例（6 个驱动共用同一个规划函数，仍是一个子系统）。需要一个能说清「何时用规划器而不是 statemachine」的判据。
- **与一级卡的边界（2026-12-14 核对）**：部分被覆盖。`shapes/S23-rule-table.md` 第 2 节「设计旋钮」的「决策表即状态转移表」变体已引用 VFIO 的 `vfio_from_fsm_table`（`drivers/vfio/vfio_main.c:737`），即本候选规划函数所查的那张表；S23 没有讲「core 沿表多跳规划」这一点。
- **业务用途**：长事务的状态迁移：订单从已支付直接到已关闭，引擎规划出冻结、释放库存、退款的中间步骤，业务只写相邻状态对的动作。

### C10 「阶段-准入」矩阵（优先级：中）

- **定义**：对象生命周期用单调递增的阶段表示，等待写成「等到阶段不低于某值」；另有一张以阶段为下标的表，声明每个阶段哪几类新加入者必须等待。
- **内核实例**：btrfs 事务有一张按阶段索引的被阻塞类型表，定义在 `fs/btrfs/transaction.c:116`（`btrfs_blocked_trans_types`） **[已核]**。
- **使用点**：加入事务时按当前阶段查这张表决定是否阻塞，见 `fs/btrfs/transaction.c:290`（`btrfs_blocked_trans_types[cur_trans->state] & type`） **[已核]**。
- **旁证**：FPGA、RDMA CM、Xen 各有有序状态枚举，但没有准入表 **[已核：三个枚举存在，即 `fpga_mgr_states`（`include/linux/fpga/fpga-mgr.h:35`）、`ib_cm_state`（`include/rdma/ib_cm.h:17`）、`xenbus_state`（`include/xen/interface/io/xenbus.h:17`）；「没有准入表」未逐个读]**。
- **没进一级**：复现不足。准入矩阵只有 btrfs 一处，其余只是有序阶段。
- **与一级卡的边界（2026-12-14 核对）**：部分被覆盖。`shapes/S23-rule-table.md` 第 2 节「设计旋钮」的「决策表即状态转移表」变体已引用 `btrfs_blocked_trans_types`，把它当成一种按状态索引的决策表；本候选独有的是「阶段单调推进加等待某阶段」。
- **升级要补什么**：找第二个按阶段声明准入的子系统（候选：jbd2、XFS 日志）；或把「有序阶段加等待某阶段」单独成卡，矩阵当旋钮。
- **业务用途**：结算批次的阶段控制：每个阶段声明新入账是否允许、是否并入下一批，其他任务等待批次到达某阶段。
- **2026-12-28 侦察补记**：和 C34 关账线一起看。本候选管哪个阶段谁能加入，C34 管怎么判定一个时段到齐了。

### C11 堆叠委托（优先级：中）

- **去向（2026-12-16）**：已成为 X12 钩子下的变体 [S41 同接口套层](S41-wrapper-stack.md)。内核证据偏薄这一点没有变，写在卡头和卡的第 8 节。下面是并入前的记录，没有再改。

- **定义**：上层对象对大多数操作原样转发给下层，只在需要的操作上自己处理；转发做成可复用的函数。
- **内核实例**：中断控制器的向父级转发族，其中一个在 `kernel/irq/chip.c:1332`（`irq_chip_mask_parent`） **[已核]**。
- **内核实例**：overlayfs 在写之前先保证下层对象已复制到上层，入口在 `fs/overlayfs/copy_up.c:1201`（`ovl_copy_up_flags`） **[已核]**。
- **补充核对（2026-12-14，只确认入口存在与方向）**：backing-file 把读、写、mmap 转给底层文件，入口 `fs/backing-file.c:187`（`backing_file_read_iter`）、`:250`（`backing_file_write_iter`）、`:325`（`backing_file_mmap`）；ecryptfs 目录遍历转给底层文件 `iterate_dir(lower_file, ...)`（`fs/ecryptfs/file.c:135`）；dm 的线性映射构造函数 `linear_ctr`（`drivers/md/dm-linear.c:30`）。这三处的语义没有逐个读，同构性仍未成立。
- **补勘（2026-12-16）**：回源读了块设备、网络设备、qdisc、中断域、文件系统、i2c 复用器、加密模板、clk，抽出一套六步骨架：（1）由框架登记上下级关系；（2）把下层的限制合并进上层；（3）没拦下的操作按默认转发，转发做成一组框架函数；（4）限制层数、防止成环；（5）下层变化或消失时通知上层；（6）拆除按逆序，锁按层级区分。
  - 各家做到哪一步：没有任何一家六步全有。网络设备走到五步，缺第 3 步，每个上层手写转发：登记 `netdev_upper_dev_link`（`net/core/dev.c:8944`），合并限制 `netdev_increment_features`（`net/core/dev.c:12778`），层数上限 `MAX_NEST_DEV`（`include/linux/netdevice.h:99`）。加密模板也有五步，但只能叠一层（用 `crypto_grab_lskcipher` 取下层，`crypto/lskcipher.c:503`）。中断域有转发函数族，共 18 个，mask 版是 `irq_chip_mask_parent`（`kernel/irq/chip.c:1332`）。向父域申请用 `irq_domain_alloc_irqs_parent`（`kernel/irq/irqdomain.c:1933`），逆序释放用 `irq_domain_free_irqs_parent`（`kernel/irq/irqdomain.c:1951`）。i2c 复用器的转发由框架代做，转发是 `__i2c_mux_master_xfer`（`drivers/i2c/i2c-mux.c:39`），登记是 `i2c_mux_add_adapter`（`drivers/i2c/i2c-mux.c:267`）。qdisc 有防环和深度上限（`check_loop`，`net/sched/sch_api.c:1421`），也有沿父链上报队长的 `qdisc_tree_reduce_backlog`（`net/sched/sch_api.c:776`）。块设备的 dm/md 合并限制 `blk_stack_limits`（`block/blk-settings.c:793`），但转发各 target 手写。clk 靠 `CLK_SET_RATE_PARENT` 标志让框架代转发（`drivers/clk/clk.c:1703`）。
  - 「同一个接口、可以多层叠」的有 6 家：块设备、网络设备、qdisc、中断域、i2c 复用器、clk。文件系统只算半家，层数上限只有 2（`FILESYSTEM_MAX_STACK_DEPTH`，`include/linux/fs.h:299`）。转发函数 `backing_file_open`（`fs/backing-file.c:32`）一族只有 overlayfs 和 fuse 用。
  - 同构只到骨架层面：层数上限各家互不相通（8、7、2、1、无），防环的错误码有 `-EBUSY`、`-ELOOP` 两种，转发有 4 种写法。dm 的返回值有机器检查（`DM_MAPIO_SUBMITTED` 一族，非法值 `BUG()`，`include/linux/device-mapper.h:710`）。网络设备改上下级关系要持 RTNL，用 `ASSERT_RTNL` 检查（`net/core/dev.c:8880`）。没有任何一家检查「上层是否把全部扩展点都转发了」。
  - 原先说的三处（overlayfs、backing-file、dm 线性映射）语义各不相同，这个判断仍然成立；补勘里 overlayfs 的层数和锁分类见 `ovl_lockdep_annotate_inode_mutex_key`（`fs/overlayfs/inode.c:805`）。
- **现状（2026-12-16）**：复现有了，同构性和可强制性在内核里不成立：骨架相近，每一步的具体写法各家不同，也没有检查「转发是否齐全」的机器手段。
- **还剩什么没做**：内核里找不到可机器检查的统一规则，这一条补不出来；只能在业务侧另立规则（例如要求每个包装层覆盖接口的全部方法，由测试或接口生成工具保证）。
- **盲测命中（2026-12-16）**：在 PostgreSQL 与 Kubernetes 的覆盖分析里，Kubernetes 命中 12 条（RoundTripper 包装、`storage.Interface` 的缓存委托、`admission.Decorator`、ResponseWriter 装饰、带缓存的 discovery 客户端、给插件套一层打点等），PostgreSQL 命中 1 条（基础备份的 bbsink 链）。归类者和裁决者给这批条目写下的近邻里，X12 有 14 次、X01 有 14 次。详见 [覆盖分析](coverage/README.md)。
- **建议（待仓库作者定）**：不单独升格。它就是设计模式里的装饰器，Servlet 的 Filter、Go 的 http 中间件是同一种写法。作为 X12 钩子下面的一个变体「同接口套层」，在 X01 插件的页面上加一行交叉引用。来历以 Kubernetes 为主，内核的证据偏薄，要在页面里写明。
- **业务用途**：分层配置或租户覆盖：读穿透到基线，首次写入前复制到租户层，多级代理默认转发。

### C12 把处理委托给进程外的实现（优先级：高，由中上调）

- **定义**：内核（引擎）遇到自己无法决定的事，把它打包成带标识的请求放进队列，由用户态进程读出、处理、回写；引擎持有等待、超时、中断和清理。
- **内核实例（四处，分属三个子系统）**：FUSE 的 `__fuse_request_send` 与 `__fuse_simple_request`（`fs/fuse/dev.c:588`、`:663`）；nfqueue 的 `__nfqnl_enqueue_packet`（`net/netfilter/nfnetlink_queue.c:904`）；块层的 ublk，每个请求对应 `struct ublk_io`（`drivers/block/ublk_drv.c:198`），经 io_uring 命令往返（`drivers/block/ublk_drv.c:3254` 的 `ublk_ch_uring_cmd_local`，按 `UBLK_IO_FETCH_REQ`、`UBLK_IO_COMMIT_AND_FETCH_REQ` 分派）**[已核]**。OVS 的 `ovs_dp_upcall`（`net/openvswitch/datapath.c:329`）同属 net，已确认入口存在，未读其回写和清理，不计入独立子系统 **[已核：仅入口]**。
- **没进一级**：任务给定的初始判断是复现不足（只有 nfqueue 与 OVS，同在 net）。加上 FUSE 与 ublk 后，已有 fs、net、block 三个独立子系统。2026-12-14 逐家读了请求标识、回写、超时、用户态消失四项，结论是骨架部分同构，等待与超时部分不同构：

| 项 | FUSE | nfqueue | ublk |
|---|---|---|---|
| 请求标识 | `req->in.h.unique`（`fs/fuse/dev.c:377`），回写时按它查哈希（`:1515`） | `entry->id = ++queue->id_sequence`（`net/netfilter/nfnetlink_queue.c:922`），回写按 id 查（`:1497`） | 复用块层 `req->tag`，每个 tag 一个 `ublk_io`（`drivers/block/ublk_drv.c:1694`） |
| 等待方式 | 同步请求阻塞等答复 `request_wait_answer`（`fs/fuse/dev.c:588-600`） | 不阻塞，报文挂起，回写后 `nfqnl_reinject`（`net/netfilter/nfnetlink_queue.c:1536`） | 不阻塞，块层请求挂起，经 io_uring 命令提交结果 |
| 超时 | 可选，`fc->timeout.req_timeout` 到期 `fuse_abort_conn`（`fs/fuse/dev.c:100-127`） | 没有每请求超时，队列满时按 `NFQA_CFG_F_FAIL_OPEN` 放行（`net/netfilter/nfnetlink_queue.c:936-949`） | 借块层超时，`ublk_timeout` 只对非特权设备杀服务进程，其余重新计时（`drivers/block/ublk_drv.c:2032-2051`） |
| 用户态消失 | `fuse_abort_conn` 统一以错误结束全部在途请求（`fs/fuse/dev.c:2451-2512`） | 监听到 `NETLINK_URELEASE` 销毁实例，`nfqnl_flush` 以 `NF_DROP` 回注（`net/netfilter/nfnetlink_queue.c:1279-1290`、`net/netfilter/nfnetlink_queue.c:486`） | 进入 nosrv 状态，按 `UBLK_F_USER_RECOVERY` 等标志停设备或排队等恢复（`drivers/block/ublk_drv.c:2492-2506` 的 `ublk_nosrv_should_stop_dev` 分支） |

- **结论**：共同骨架是「带唯一标识的请求入队、用户态按标识回写、引擎在用户态消失时统一处置在途请求」三件；「引擎持有等待与超时」不是共同点，只有 FUSE 满足。升一级时骨架应只写前三件，超时和等待做旋钮。
- **升级要补什么**：核对用户态消失后三家的处置能否归成一个旋钮（统一失败、丢弃、排队等恢复）；OVS 若要作为第四个实例，需读它的回写与清理。
- **业务用途**：规则引擎不能决定时转人工或外部系统，待决队列加回写接口加超时策略；或把某个领域接口翻译成消息对接外部实现（传输可换）。

### C13 分层覆盖的参数来源（优先级：中）

- **去向（2026-12-25）**：已成为 X12 钩子下的变体 [S43 先缺省后定制](S43-defaults-then-customize.md)。补勘找到的另外四家（SCSI、ATA、网络设备、ASoC）多是「缺省先设、一层回调后改」，不是多层覆盖链，所以卡名没有沿用「分层覆盖」，多层只是卡里「回调怎么排」这个旋钮的一种取值。同一天稍后又在 X03 表驱动下加了 [S50 分层取值](S50-layered-settings.md)：各层交的是「项和值」这样的数据而不是回调，这个候选原来的名字「分层覆盖的参数来源」说的更接近它。「升级要补什么」里提的 MTD NAND、PHY 没有读。下面是并入前的记录，没有再改。

- **定义**：设备或租户参数由一条固定的由低到高的来源链依次覆盖：默认值、型号初始化、自描述、修正钩子、收尾补全；每层只写自己知道的字段。
- **内核实例**：spi-nor 的 `spi_nor_init_params`（`drivers/mtd/spi-nor/core.c:3117`）**[已核]**；钩子结构 `struct spi_nor_fixups`（`drivers/mtd/spi-nor/core.h:428`）有 6 个钩子，`drivers/mtd/spi-nor` 下有 29 个该类型的实例，计数属实；厂商级与型号级两层钩子依次调用，例如 `default_init`（`drivers/mtd/spi-nor/core.c:2797-2801`）、`late_init`（`drivers/mtd/spi-nor/core.c:2950-2960`）**[已核]**；devlink 的参数按生效时机分类（`include/net/devlink.h:490` 的 `struct devlink_param` **[已核]**，分类是 `enum devlink_param_cmode` 的运行期、驱动初始化、永久三种，`include/uapi/linux/devlink.h:235-238`，`struct devlink_param` 的 `supported_cmodes` 位图声明支持哪些，`include/net/devlink.h:495`，已核）。
- **没进一级**：复现不足。严格的「固定来源链」只有 spi-nor；devlink 参数是另一种（生效时机分类），不是覆盖链。
- **升级要补什么**：找第二个有显式覆盖顺序的子系统，例如 MTD NAND、PHY 的 quirk 加自描述；确认钩子顺序有无机器检查。
- **业务用途**：配置优先级：平台默认、租户模板、实例自描述、修正钩子、运行期补全。

### C14 框架持循环的遍历加回调裁决码（优先级：中）

- **去向（2026-12-16）**：已并入 [S01 接口表](S01-ops-table.md) 第 2 节，作为一种用法「遍历回调」，没有另立变体。下面是并入前的记录，没有再改。

- **定义**：遍历由框架持有，回调不控制流程，只返回枚举裁决，框架据此继续、跳过、重试或停止。
- **内核实例**：`struct mm_walk_ops`（`include/linux/pagewalk.h:70`）、`walk_page_range`（`mm/pagewalk.c:598`）、`enum lru_status`（`include/linux/list_lru.h:19`）、`struct seq_operations`（`include/linux/seq_file.h:31`）**[已核]**。shrinker 的 `SHRINK_STOP`（`include/linux/shrinker.h:58`，`mm/shmem.c:738` 返回它）、`vm_fault_t`（`mm/memory.c:6589`）、`mmu_notifier` 在不可阻塞时返回 `-EAGAIN`（`mm/mmu_notifier.c:444-457`）**[已核]**。
- **补勘（2026-12-16）**：在 mm 之外找「循环归框架、回调返回三个以上裁决值」的遍历，读到 5 处，分属 3 个维护域（fs、ACPI、net）：
  - VFS dcache 的 `d_walk`（`fs/dcache.c:1322`），回调返回 `D_WALK_CONTINUE/QUIT/NORETRY/SKIP` 四个值（`enum d_walk_ret`，`fs/dcache.c:1307`），框架管锁，遇到 rename 就整棵重走。
  - ACPI 命名空间遍历 `acpi_ns_walk_namespace`（`drivers/acpi/acpica/nswalk.c:150`），回调返回 `AE_OK`、`AE_CTRL_DEPTH`（不再往下）、`AE_CTRL_TERMINATE`（`drivers/acpi/acpica/nswalk.c:259`、`drivers/acpi/acpica/nswalk.c:264`），框架按标志在调回调前后放锁、拿锁。
  - IPv6 FIB 的 `fib6_walk`（`net/ipv6/ip6_fib.c:2224`）与 `fib6_clean_all`：遍历回调返回 0 继续、正数挂起、负数终止；清理回调返回 0 保留、`-1` 删当前路由、`-2` 跳过整条多路径路由，框架真的替回调执行删除，并在删节点时用 `FOR_WALKERS` 改写所有登记在册的游标（`net/ipv6/ip6_fib.c:1939-1960`）。
  - seq_file：`struct seq_operations`（`include/linux/seq_file.h:31`）的 `show` 可以返回 `SEQ_SKIP`，意思是「丢掉这一项，继续」（`include/linux/seq_file.h:38`，例如 `seq_path_root` 在路径不可达时返回它，`fs/seq_file.c:520`），所以原先说它「没有裁决码，只算相邻」不对。不过多数使用者从不返回 `SEQ_SKIP`。
  - netlink dump：`netlink_dump`（`net/netlink/af_netlink.c:2253`）反复调回调 `cb->dump`（`include/linux/netlink.h:284`），返回正数是「还有」，0 是「完」，负数是错误；框架存游标、分批。
  - 另有大约 15 处回调只返回「继续/停」两个值（含「停并报错」「非零就删当前项」）：`bus_for_each_dev`（`drivers/base/bus.c:369`）、`pci_walk_bus`（`drivers/pci/bus.c:462`）、`xfs_iwalk`（`fs/xfs/xfs_iwalk.c:572`）、`nf_ct_iterate_cleanup_net`（`net/netfilter/nf_conntrack_core.c:2381`）、`iterate_dir`（`fs/readdir.c:85`）等。BPF 的 `bpf_loop`（`kernel/bpf/bpf_iter.c:727`）也是 0/1，但 BPF 是唯一对回调返回值的范围做机器检查的：verifier 退出时用 `retval_range_within` 判断，不在范围内就拒绝加载（`kernel/bpf/verifier.c:11272`）。
  - 是否走完同一套步骤：共同流程是「框架先取锁或引用并定位起点；框架自己写循环；回调只返回裁决码；框架按裁决继续、跳过、停、挂起或删；框架收尾」。5 处都走完。能同时由框架存游标、又在遍历中被改后修复一致性的，只有 IPv6 FIB；netlink 只做标记，seq_file 只存位置。
- **现状（2026-12-16）**：原先说「实例几乎都在 mm」不成立。mm 之外有 5 处、3 个维护域满足「循环归框架、回调返回三个以上裁决值」，复现性够。弱的是可强制性：回调返回值只有 BPF 做范围检查，其余是普通整数或枚举，只有 FIB 有一条运行期 `WARN_ON`。与 S18、S22 的裁决返回值也有重叠。
- **还剩什么没做**：「返回值只能是框架定义的裁决码」这一半已经是 S01 的规则 R7，不用再补；剩下「循环归框架」这一半，要决定写进哪张卡（见「建议」）。
- **与一级卡的边界（2026-12-14 核对）**：部分被覆盖。`shapes/S01-ops-table.md` 第 3 节规则 R7「扩展点返回值只能是引擎定义的裁决码」已引用 `enum lru_status`、`SHRINK_STOP` 和 `BLK_EH_DONE/RESET_TIMER`；本候选独有的是「遍历由框架持有」这一半。
- **盲测命中（2026-12-16）**：在 PostgreSQL 与 Kubernetes 的覆盖分析里，PostgreSQL 命中 4 条（`expression_tree_walker`/`mutator`、`JsonSemAction`、流式接收 WAL 的 `stream_stop` 回调、返回集合的函数 SRF），Kubernetes 命中 3 条（`VisitContainers`、调度插件的 Skip 状态、kubectl 的 PatchFn）。归类者和裁决者给这批条目写下的近邻里，X01 有 15 次、X12 有 6 次。详见 [覆盖分析](coverage/README.md)。
- **建议（待仓库作者定）**：不单独升格。「返回值只能是框架定义的裁决码」已经是 S01 的规则 R7；剩下「循环归框架」这一半，作为 X01 插件（S01 接口表）下的一种用法写进卡里。Java 的 `Files.walkFileTree` 配 `FileVisitResult` 是现成的参照。
- **业务用途**：管道节点的返回值不是「下一步」而是裁决枚举，由引擎推进；可作为已有构形的返回值规范。

### C15 查找结果携带下一步动作（优先级：中）

- **定义**：查找返回的对象里直接存着处理函数，调用方不再按类型分支，直接调用。
- **内核实例**：路由结果 `struct dst_entry`（`include/net/dst.h:26`）的 `input`、`output`，构造时赋值 `rt->dst.input = ip_local_deliver`（`net/ipv4/route.c:1668`）**[已核]**。`net/` 下 `struct dst_ops` 的实例 10 个、`struct neigh_ops` 的实例 7 个（例如 `net/ipv4/route.c:154`、`net/ipv4/arp.c:131-147`），计数属实 **[已核]**。
- **没进一级**：复现集中在 net，且与策略模式接近，新意有限；强制手段弱（没有检查必须设置 `input`）。
- **升级要补什么**：在 net 之外找一例（如 VFS 的 `inode->i_op` 在 lookup 时按类型设置，或 irq 的 `handle_irq` 流处理器），确认它们的扩展点也是「由查找或创建一方决定」。
- **与一级卡的边界（2026-12-14 核对）**：`shapes/S07-neutral-ir.md` 第 8 节只把 `dst` 带下一步函数当作「数据加动作」旋钮的对照，并注明未回源，没有一张一级卡把它作为构形覆盖。
- **业务用途**：规则或路由决策的结果直接带处理器，调用方 `result.handle(ctx)`，避免下游再次 switch。

### C16 模板实例化与依赖级联失效（优先级：中）

- **相关（2026-12-16）**：「下层变了，上层的实例跟着作废」这一半，现在由 [X17 缓存与失效](X17-cache-and-invalidation.md) 的 [S39 改时通知失效](S39-invalidate-on-change.md) 回答；「名字表达式解析成模板加参数」这一半没有并进去，本候选保留。

- **定义**：名字表达式（如 `cbc(aes)`）被解析为「模板名加参数」，模板的 `create` 回调抓取下层并组装实例；下层被更优实现取代时，依赖它的实例级联移除、下次按新最优重建。
- **内核实例**：`crypto_alg_finish_registration`（`crypto/algapi.c:245`）**[已核]**；名字解析入口 `cryptomgr_schedule_probe`（`crypto/algboss.c:75`）、级联移除 `crypto_remove_spawns`（`crypto/algapi.c:165`），`crypto/` 下 `.create =` 共 42 处，计数属实 **[已核：入口存在，「深度优先遍历」未读函数体]**。
- **没进一级**：复现不足，只有 crypto 一处；与 C04 共用同一套注册查找，不算独立。
- **升级要补什么**：找 crypto 之外「按表达式实例化加依赖级联」的子系统（候选：dm 的 target 串联、BPF 的 struct_ops 链接）；或把它并入 C04 成为一张「注册表三件套」。
- **业务用途**：由配置字符串组合装饰器链（限流、重试、渠道 A），底层策略被替换时，缓存的组合对象自动失效。

### C17 稳定句柄（优先级：中）

- **定义**：外部引用用不会被复用的句柄（文件描述符、带代际的索引）代替会被复用的数字编号，避免拿到别人的对象。
- **内核实例**：`pidfd_open`（`kernel/pid.c:688`）、`xa_store`（`lib/xarray.c:1729`）、匿名 inode 的 `anon_inode_getfile`（`fs/anon_inodes.c:200`）**[已核]**。pidfd 的 3 个入口：`pidfd_open`、`pidfd_getfd`（`kernel/pid.c:688`、`:947`）和 `pidfd_send_signal`（`kernel/signal.c:4063`）**[已核]**。笔记说「xarray 取代 idr」与源码不符：`struct idr` 底层只是改建在 xarray 上（`include/linux/idr.h:20-24` 仍是 `idr_rt`，`lib/idr.c:8` 引用 `xarray.h`），源码里仍有 396 行引用 `idr_alloc` 或 `DEFINE_IDR`，所以只能说 idr 与 xarray 并存。笔记说 anon_inode 有 103 处使用：重新数，`anon_inode_getfile`、`anon_inode_getfd`、`anon_inode_create_getfile`、`anon_inode_create_getfd` 的调用在 `fs/anon_inodes.c` 之外有 85 处，口径对不上，以 85 为准。
- **没进一级**：部分已并入 S15（两段式生命周期里的「发布」）；
- **与一级卡的边界（2026-12-14 核对）**：`shapes/S15-two-phase-lifecycle.md` 第 2 节「设计旋钮」第 4 条已讲 fd 号在 `fd_install` 前扩展点为空、不能被抢占，第 8 节「遗留问题」说明 pidfd 证据弱、不计入独立子系统。本候选的「防编号复用」一侧没有被任何一级卡覆盖。三个实例各讲不同侧面（防复用、编号分配、对象即 fd），拆开看每个都偏弱。
- **升级要补什么**：说清它与 S15 的边界：S15 管「何时可见」，本候选管「用什么引用」。需要一条可检查的规则，例如「对外 API 不得暴露裸自增编号」。
- **业务用途**：订单、任务对外引用用不可复用的令牌，防止编号复用导致误操作。
- **2026-12-28 侦察补记**：「带代次的号」那一面已由 S56 代次隔离立卡。本候选剩下「对外不暴露会被复用的编号」这一面。和 C35 号段发号相邻。

### C18 压力度量加阈值触发器（优先级：中）

- **定义**：引擎持续累计「任务因资源而停滞」的时间，使用者以「阈值加窗口」注册触发器并等待。
- **内核实例**：`psi_trigger_create`（`kernel/sched/psi.c:1295`）**[已核]**。只有两个调用点：`kernel/cgroup/cgroup.c:4017` 与 `kernel/sched/psi.c:1568` **[已核]**。另见 `vmpressure_register_event`（`mm/vmpressure.c:374`）是内存压力的事件注册，属于 mm 与 cgroup 内部，不算第二个子系统。
- **没进一级**：复现不足（实质一个子系统）。
- **升级要补什么**：找第二个子系统的「指标加阈值通知」，例如 devlink health、thermal 的 trip point、`vmpressure`。
- **业务用途**：容量与积压的压力指标加阈值告警，配合 S27 背压。
- **2026-12-28 侦察补记**：Spark 和 Spring AMQP 有「按积压加减人手」，见 `ExecutorAllocationManager.schedule`（把握高）和 `SimpleMessageListenerContainer.checkAdjust`（中低）。两处量的是积压或忙闲，不是停滞时间。

### C19 一致性收敛式版本切换（优先级：中）

- **定义**：新版本生效不是全局瞬间切换，每个执行者在自己的安全点逐个切换，全体确认后才算完成，中途可回退。
- **内核实例**：livepatch 的 `klp_try_switch_task`（`kernel/livepatch/transition.c:305`）**[已核]**；三态常量 `KLP_TRANSITION_IDLE`、`KLP_TRANSITION_UNPATCHED`、`KLP_TRANSITION_PATCHED`（`include/linux/livepatch.h:22-24`），每任务的 `patch_state` 字段（`include/linux/sched.h:1573`），在 `kernel/livepatch/` 的 `patch.c`、`transition.c`、`core.c` 三个文件里使用 **[已核]**。
- **没进一级**：复现不足，只有 livepatch。
- **与一级卡的边界（2026-12-14 核对）**：livepatch 已作为实例出现在 `shapes/S16-gate-and-drain.md` 第 4 节「内核实例」表（每任务 `patch_state`，安全点收敛），第 8 节也核对了 `klp_try_switch_task`；另在 `shapes/S10-three-phase-negotiation.md` 第 4 节表里作为半例。S16 管的是「排空」，本候选强调的「逐执行者确认后才算完成」是否已被 S16 的该行覆盖，需要对照后再定。
- **升级要补什么**：找第二个「逐执行者确认」的机制（RCU 宽限期、dm 的挂起换表在 `drivers/md/dm.c:2857` 的 `dm_swap_table` 已核存在，但是全局挂起，不属同类）。
- **业务用途**：配置热更新、滚动升级：每个工作进程在处理完当前请求后拉取并确认，全体确认才视为生效。
- **2026-12-28 侦察补记**：方向相反的做法见 C28：在途的按旧版走完。

### C20 零开销开关（优先级：低）

- **定义**：开关很少变、判断点极其频繁时，把判断改写进指令流，热路径里没有分支。
- **内核实例**：`DEFINE_STATIC_KEY_FALSE`（`include/linux/jump_label.h:385`）、x86 的 `apply_alternatives`（`arch/x86/kernel/alternative.c:680`）**[已核]**。z07 7.5 自己标注证据不足、建议降级（`survey/z07-async-orchestration.md:310`，已对照笔记原文）；`include/linux/static_call.h:187` 的 `DEFINE_STATIC_CALL` 另有 static call，未读 **[已核]**。
- **没进一级**：可迁移性待定。业务系统做不到指令级改写，最接近的是预编译好的路由表，价值偏性能技巧。
- **升级要补什么**：先判断是否降级为「不算构形」；业务侧需要一个不依赖指令改写的等价物。
- **业务用途**：灰度开关在发布时一次性改写路由表，而不是每次请求查配置中心。

### C21 保证前进的预留池（优先级：低）

- **定义**：预先留够最小份额，过载时关键路径仍能前进，在允许睡眠时不会返回失败。
- **内核实例**：`mempool_alloc_noprof`（`mm/mempool.c:552`）**[已核]**；含 `mempool_create` 或 `mempool_init` 的 `.c` 文件分布：drivers 59、fs 17、block 6、net 4、mm 3，笔记的前三项属实 **[已核]**。
- **没进一级**：机制偏底层，业务版本就是「为关键路径保留配额」。**S26 并没有讲到 mempool**：`shapes/S26-hierarchical-charge.md` 第 2 节「设计旋钮」的「预留与实际使用是否分开」讲的是 jbd2 日志额度的预留，与本候选的「保证前进的最小池」相关但不同，原先「已在 S26 提到」的说法不准确。
- **升级要补什么**：业务侧的预留配额与 S26 的软限硬限区别说清后再决定是否独立。
- **业务用途**：支付落账、回滚补偿预留连接和线程份额。

### C22 每 CPU 增量与阈值折叠（优先级：低）

- **定义**：热路径只写本地小增量，超阈值或批满才合并到共享状态，读精确值要付额外代价。
- **内核实例**：`__mod_zone_page_state`（`mm/vmstat.c:345`）**[已核]**；同类结构存在：`struct per_cpu_pages`（`include/linux/mmzone.h:744`）、`struct folio_batch`（`include/linux/pagevec.h:28`）、`struct mmu_gather`（`include/asm-generic/tlb.h:321`），只确认定义，未读阈值折叠逻辑 **[已核：仅定义]**。
- **没进一级**：偏性能技巧，业务价值只在「读精确值要付代价」这条约定。与一级卡的关系：`shapes/S26-hierarchical-charge.md` 第 2 节「固定的流程」第 1 步和「设计旋钮」的「快路径的批量与误差」已覆盖每 CPU 预取加折回的做法；`shapes/S19-settle-at-boundary.md` 第 1 节只在业务信号里提到「本地累加、批量落库」，没有内核实例。
- **升级要补什么**：无明显缺口，除非业务系统有高并发计数场景，否则保持低。
- **业务用途**：高并发计数、日志、指标的本地累积和批量合并。
- **2026-12-28 侦察补记**：它只是计数版。通用的做法（量或时间先到就一起做）见 C27 攒批。

### C23 描述符自描述设备（优先级：低）

- **定义**：设备自带描述，core 解析成通用的表，之后按表把原始数据转成通用事件，驱动只在差异处挂钩。
- **内核实例**：HID 的 `hid_parse_report`（`drivers/hid/hid-core.c:1004`）**[已核]**；`struct hid_driver` 在 140 个 `.c`、`.h` 文件里出现，扣除定义它的头文件即 139 个使用方，其中 137 个文件定义了该类型的变量，笔记属实 **[已核]**。USB 描述符、virtio 配置空间、设备树属同类，在别的分区，未核对。
- **没进一级**：复现不足（核实的只有 HID），同类实例未核对。
- **升级要补什么**：核对 USB 描述符、virtio 配置空间的解析是否同样是「解析成表，驱动只挂差异」。
- **业务用途**：由外部系统的数据字典驱动通用解析，业务只在字段映射处挂钩。

### C24 令牌桶（优先级：低）

- **去向（2026-12-25）**：已成为 X13 限额与流控下的变体 [S47 按键限速](S47-rate-limit.md)。当时没进一级的理由是「没有统一框架，只有算法重复」；这次换了问法，不找共享的令牌桶库，而是找「对一个键限制单位时间里的次数，额度随时间自己回来」这件事各家怎么做，证据是 netfilter 和流量整形（算一家）、块设备限速、`lib/ratelimit.c`、审计日志限频。下面「升级要补什么」里说的「业务侧的限流应并入 S26 与 S27」不再成立：S26 记占用、要归还，S27 看积压量，都不管额度随时间回来。下面是并入前的记录，没有再改；以卡为准。
- **定义**：同一算法（令牌随时间补充，够则扣减）作为限速单元。
- **内核实例**：`tbf_dequeue`（`net/sched/sch_tbf.c:276`）、`nft_limit_eval`（`net/netfilter/nft_limit.c:32`）**[已核]**；htb 的三态 `HTB_CANT_SEND`、`HTB_MAY_BORROW`、`HTB_CAN_SEND`（`net/sched/sch_htb.c:71-73`）；sparx5 的 police 里有令牌相关计算（`drivers/net/ethernet/microchip/sparx5/sparx5_police.c:13-24` 的 `pup_tokens`）；mlxsw 的 `drivers/net/ethernet/mellanox/mlxsw/spectrum_policer.c` 存在，未读 **[已核：仅位置]**。
- **没进一级**：没有统一框架，三处各自实现，内核没有给出「限额扩展点」，只有算法重复。
- **升级要补什么**：这不是可补的缺口，业务侧的限流应并入 S26 与 S27；除非找到共享的令牌桶库。
- **业务用途**：接口限流与配额，业务应直接用现成限流库。

### C25 晚到成员兼容性矩阵（优先级：低）

- **定义**：已锁定的系统能力与晚加入成员冲突时，用独立标志声明每项能力允许哪种冲突，以及冲突时拒绝成员还是停机。
- **内核实例**：arm64 的 `ARM64_CPUCAP_PERMITTED_FOR_LATE_CPU`（`arch/arm64/include/asm/cpufeature.h:273`）**[已核]**；`ARM64_CPUCAP_PANIC_ON_CONFLICT`（`arch/arm64/include/asm/cpufeature.h:277`）在 `arch/arm64/kernel/cpufeature.c:2488` 被读出，冲突时 `cpu_die_early`（`arch/arm64/kernel/cpufeature.c:3669`）**[已核]**。
- **没进一级**：复现不足，只有 arm64；与 S06 的能力协商相邻。
- **升级要补什么**：找 x86 或 KVM 的同类（CPUID 一致性检查），确认是否同一骨架。
- **业务用途**：已发布的合约版本与后加入的租户或节点不兼容时的策略声明。

### C26 errseq_t 与调用点静态描述符（优先级：低）

- **定义**：前者是错误码加计数器，每个观察者保存自己的游标，同一错误对每个订阅者只报一次；后者是每个调试调用点编译出一条放进专用 section 的元数据，运行期按条开关。
- **内核实例**：`errseq_set`（`lib/errseq.c:62`）、`_ddebug` 的 section 边界 `__start___dyndbg`（`lib/dynamic_debug.c:42`）**[已核]**。z14 自己标注复现弱（`survey/z14-lib-idioms.md:215` 与 `survey/z14-lib-idioms.md:225` 两个小节标题，已对照笔记原文）。
- **没进一级**：复现弱，偏底层，两个互不相关的东西并在一起也说明它们各自都不成构形。
- **升级要补什么**：分别找第二个子系统；业务侧对应「事件序号加消费者游标」与「埋点清单」。
- **业务用途**：同一错误对多个消费者各报一次；审计埋点一条可枚举元数据。

### C27 攒批：量或时间先到就一起做（优先级：高）

- **定义**：一条条做太贵。回答的是攒多少、最多等多久一起做，结果怎么分回每一条，停机时没发的怎么办。
- **固定流程**：进批，然后条数到线、时间到线、要关闭三者哪个先到就发，整批结果按件分回，停机时把剩下的冲干净。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Kafka 的 `RecordAccumulator.batchReady`（中高）；Spring AMQP 的 `BatchingRabbitTemplate.send`、`releaseBatches` 与扩展点 `BatchingStrategy`，实现 `SimpleBatchingStrategy`（中高）；Spring GraphQL 的 `BatchLoaderRegistry.registerBatchLoader`，它是先攒键、一次取回、按键分发（高）；Spring Integration 的 `FileWritingMessageHandler`（低）。
- **内核对应物**：网卡中断合并的参数是时间和条数两条线，见 `include/uapi/linux/ethtool.h:472` 的 `rx_coalesce_usecs` 和 `include/uapi/linux/ethtool.h:473` 的 `rx_max_coalesced_frames` **[已核]**（只核了参数定义，执行在各网卡驱动里）。jbd2 按时间提交，开事务时在 `fs/jbd2/transaction.c:87` 用 `j_commit_interval` 定到期时刻，`fs/jbd2/transaction.c:1938` 过了 `t_expires` 就催提交 **[已核]**。块层 plug 攒够个数就下发，见 `block/blk-mq.c:1414` 的 `blk_plug_max_rq_count` **[已核]**（这一处只有量，没有时间线）。
- **2026-12-29 侦察补（LangGraph 1.3.6，位置未逐条回源）**：长期存储的异步外壳 `AsyncBatchedBaseStore` 把同一拍里到的读写攒成一批交给 `batch`，结果按件分回。它的触发只有「这一拍」，没有条数线和时间线，只算半个实例。
- **没进一级**：框架实例只读了侦察报告。和 S19 的关系还要定：是补半节，还是另立一张。
- **与一级卡的边界**：S19 接住一半。它的适用场景有「每处理满一批就统一提交一次」，设计旋钮里有积压上限。缺的是边界：S19 要求边界是流程里现成的固定点，没有「量或时间先到」这种合出来的边界，也没有「结果按件分回、同序同数」。S21 合并的是「有事了」这个信号，不是数据本身。C22 是它的计数版。
- **升级要补什么**：对 Spring AMQP 和 Kafka 回源，核对停机冲刷和失败时怎么分回。想清楚进程崩溃时内存里的批丢了归谁管。
- **业务用途**：批量写库；批量发通知；订单列表逐行查客户名改成一次查回。

### C28 在途的按开工时的版本走（优先级：高）

- **定义**：规则或流程改了，改之前开始、还没办完的单子按哪一版办。非要挪到新版又怎么挪。
- **固定流程**：新单第一次走到改动点时取最新版本记在单子上，以后一直读这个记号，旧版留到在途的清完才删；要迁移就另走一条路：给映射、先干跑校验、逐实例挪。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Flowable 的 `BpmnDeployer.setProcessDefinitionVersionsAndIds`，迁移走 `ProcessInstanceMigrationManagerImpl.doValidateActivityMappings` 和 `doMigrateProcessInstance`（高）；Temporal Java SDK 的 `SyncWorkflowContext.getVersion` 和 `VersionStateMachine`（高），服务端按比例放量（中）；Spark 的 `OffsetSeq` 里的白名单 `relevantSQLConfs` 和历史缺省表 `relevantSQLConfDefaultValues`（高）；Flink 的 `TypeSerializerSnapshot.resolveSchemaCompatibility`，这是存盘数据的兼容裁决与迁移（高）。
- **内核对应物**：TCP 拥塞算法按连接钉住：`net/ipv4/tcp_cong.c:226` 把当时的缺省值写进 `icsk_ca_ops`，改缺省值只在 `net/ipv4/tcp_cong.c:298` 换 `tcp_congestion_control` 这个指针 **[已核]**。打开文件时定下操作表和凭据：`fs/open.c:920` 给 `f_op` 赋值，`fs/file_table.c:158` 给 `f_cred` 赋值 **[已核]**。livepatch 的每任务 `patch_state` 对不上：它是让在途的任务切到新版，方向相反（见 C19）。盘上格式的兼容位没核。
- **Flowable 8.0.0 回源（2026-12-29，[archs/flowable](../archs/flowable/README.md) 那一批，三位先后看过源码）**：两半都在。钉版本：新部署按 key 加租户查出最新版本号加一，插入新行，旧行不动；在跑的实例一直指着开工时那一版，新发起的才用新版（`BpmnDeployer`，条目 Z10-06）。显式迁移：先查映射覆盖全不全，不全就报错；再改根执行指向的版本、挪节点、改历史里的引用，前后各留一个位置给使用者改数据（`ProcessInstanceMigrationManagerImpl.doMigrateProcessInstance`，条目 Z18-03）；能原样沿用的执行、任务、作业原地改引用，不能的删掉重建（条目 Z18-02）；成批迁移是一个实例一份、逐份记结果（条目 Z03-03，归在 S18）。钉版本那一半，三位都没能归进现有变体：S15 的摘入口、等用完、释放它一样都没有。Z10-06、Z18-02 记在那一批的[对不上的清单](../archs/flowable/out.md)里。
- **没进一级**：回了源的框架只有 Flowable 一家。Temporal 是另一种做法（版本记在单子自己的历史里，代码里按版本分支），还没回源；两家都有了再定是一个变体还是两个。
- **与一级卡的边界**：目录里没有。最接近的是 S52 规则 S52-R13：在途请求用进来时取到的那一行办完，或者明确拒绝，但它只管参数表。S29 靠只增不改避开问题，S03 是全局切换，S11 管一次切换本身。S56 是反方向：旧的一方发来的直接拒。
- **升级要补什么**：对 Flowable 和 Temporal 回源。说清钉版本和迁移是一个变体还是两个。覆盖分析里 T12「新旧并存与多形态」还有目录外条目，要对一遍。
- **业务用途**：订单按下单时的计价规则结算；审批单按提交时的流程版本走完；分期按签约时费率。

### C29 按位置跟进：整份加增量，跟丢了重来（优先级：高）

- **定义**：下游要跟上游的变化。回答的是从哪条起给，落后太多、断线、要的历史已经清掉了各怎么办。
- **固定流程**：整份拉取并记位置，从下一条订阅增量，按位置递增校验后应用，跟丢了或太旧了就明说并退回整份重来，追平之前不标就绪。读之前还可以先等本地追到某个位置。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：etcd 的 `watchableStore.syncWatchers` 分追赶组补历史（高），本地副本 `Cache.getWatchLoop` 配 `demux.Register`（高），读前等位置 `Read.LinearizableReadLoop` 和 `Cache.waitTillRevision`（高）；RocketMQ 的 `DefaultMessageStore.doDispatch` 与扩展点 `CommitLogDispatcher`，一份流水喂多份派生账、各记进度（高）；Spark 的 `ExecuteResponseObserver`，断线后按最后收到的号续接（中高）；Spring Statemachine 的 `ZookeeperStateMachineEnsemble.handleDataChange`，掉队超过日志长度只报错（中偏低）。Spring Data Redis 的 `IndexWriter` 是另一条路：写的时候同步改派生索引（中）。
- **内核对应物**：netlink 转储途中内容变了要告诉对方，见 `include/net/netlink.h:1237` 的 `NLM_F_DUMP_INTR` **[已核]**。inotify 队列满了不静默丢，`fs/notify/notification.c:108` 换成 `overflow_event` 入队 **[已核]**。`/dev/kmsg` 读者要的记录被覆盖时返回错误，见 `kernel/printk/printk.c:841` 的 `EPIPE` **[已核]**。md 有位图时旧盘可以只补增量，太旧则不认：`drivers/md/md.c:1559` 比 `md_bitmap_events_cleared`，`drivers/md/md.c:1562` 置 `Bitmap_sync` **[已核]**。
- **没进一级**：Spring Batch 这一批带不出一手证据，等 Kafka 或 RocketMQ 那一批。
- **试写补记（2026-12-28）**：Spring Batch 那一批的试写里有一道「大表迁到新库，旧表还在写」，要的正是这个候选。目录里没有卡，例子页是照 S53 加 S34 拼出来的（[按键续页](../archs/spring-batch/x15/S53-resume-by-sort-key.md)的第二块骨架，在内存替身上跑过），拼的过程里补出来的要求已经分别写回两张卡：两路同时写目标时谁先谁后（S53 的 R21）、范围开跑前定死（S53 的 R22）、清标记只清取到的那一次（S34 的 R10）、标记由谁打和删除怎么传（S34 的 R11）。还没有着落、要等立卡的：位置太旧或历史已清掉时怎么发现、怎么明说并退回整份重来；追平之前不标就绪；读之前先等本地追到某个位置。内核里另有两处对得上「整份拷贝期间拦住或记下新写入」，立卡时可以取证：dm 重同步一块区域时把来的写先挂起、拷完放行（`dm_rh_delay`，`drivers/md/dm-region-hash.c:693`）**[已核]**；md 的位图给每块计数，写开始加一、写完减一（`drivers/md/md-bitmap.c:1719`、`:1765`）**[已核]**。
- **与一级卡的边界**：目录里没有。S20 只广播现在发生的事，没有位置。S38 按键未命中才取。S39 只作废、不重建。S53 有进度位置和续做，但做的是一批有限的活，没有「历史已清掉、整份重来」这个结局。
- **升级要补什么**：对 etcd 回源（Go，工具现在不支持，要手工读）或换 Kafka。覆盖分析第二轮把 Kubernetes 的 informer 记进了 X17（T01），挂得是否勉强要回头看。
- **业务用途**：网关本地的配置副本；下游按游标拉订单变更；给合作方的库存变动订阅。

### C30 流水为准，状态可重放（优先级：中）

- **定义**：怎样做到决定过程可以失败重来，一旦记下就必然生效，换一台机器重放出一样的状态。流水越来越长又怎么办。
- **固定流程**：处理函数只读状态、只产出回包加记录，记录落稳，唯一的落账函数改状态，定期做快照，读等于最近快照加之后的记录。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Kafka 的 `CoordinatorRuntime` 与扩展点 `CoordinatorShard.replay`（中高）；RocketMQ 的 `ReplicasInfoManager.alterSyncStateSet`（决定）和 `applyEvent`（落账）（中高）；Temporal 的 `WorkflowStateMachines`，照记录重跑来恢复（高）；Spark 的 `CompactibleFileStreamLog.compact` 与 `FileStreamSinkLog`，定期压成快照（高）；etcd raft 的 `RawNode`，决策核心只交出待办清单（中高）；Spring AI 的 `DefaultSessionService`，只追加、用边界记录换视图（中）。
- **内核对应物**：没找到。汇总没给估计。看了 jbd2：事务写回原位置以后日志尾就前移，见 `fs/jbd2/checkpoint.c:352` 的 `__jbd2_update_log_tail`，日志做完即丢，不是长期的唯一事实，对不上。别的子系统没有查。
- **2026-12-29 侦察补（LangGraph 1.3.6，位置未逐条回源）**：两处。一是增量通道加定期快照：`DeltaChannel` 平时只存增量，隔若干步由 `delta_channels_to_snapshot` 挑出该存全量的通道，恢复时用最近的全量加之后的增量重放（`replay_writes`）。二是函数式写法（`entrypoint` 配 `task`）：中断以后整段函数从头重跑，每个子步按调用的先后次序认领上次记下的结果，不再真做。后一种多出两条规矩：子步之外不许有副作用；调用次序必须每次相同。两条都靠使用者自觉，没有人查。同一个框架里还能「回到旧档另走一支」，只见这一家，记在这里备查。LangChain 的会话摘要是拿摘要顶替原文，原记录不留，和本候选不是一回事。
- **没进一级**：和 S33 的边界没划清。业务里多见简化版：每步结果落库，重跑时有结果就跳过。要等 Kafka、RocketMQ、Temporal 对照后再定是新变体还是 S33 的一种站位。
- **与一级卡的边界**：S33 是近亲。X15 页把预写日志也算作它的别名。但 S33 记的是没做完的意图，做完就可以回收；这里的记录长期保留，是状态的唯一来源。S35 只存现状、不记过程。
- **升级要补什么**：对 Kafka 回源，核对写失败时内存回滚。补一个内核里长期以记录为准的实例，找不到就在卡上写明没有内核对应物。
- **业务用途**：账户流水推余额；库存出入库流水推现存量；订单事件流推订单视图。

### C31 处理权移交（优先级：中）

- **定义**：一堆活分给一群人。人有进出时怎么重分，既不停全员，也不让两个人同时干同一份。
- **固定流程**：算目标分工，逐人求差，要交出的先结清进度、清掉本地状态，原主确认放手新主才接，新主从上一任的进度接着做，来不及交的走单独入口。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Spring Kafka 的 `KafkaMessageListenerContainer` 里的 `onPartitionsRevoked`、`onPartitionsAssigned`，扩展点 `ConsumerAwareRebalanceListener`（高）；Kafka 的 `CurrentAssignmentBuilder.build`（高）；Flink 的 `SplitAssignmentTracker` 和 `StateAssignmentOperation`（中高）；RocketMQ 的 `BrokerController.changeScheduleServiceStatus`（中低）；XXL-JOB 的 `JobTrigger` 分片（中低）。
- **内核对应物**：x86 中断换 CPU 时旧向量不马上释放：`arch/x86/kernel/apic/vector.c:179` 记 `move_in_progress`，`arch/x86/kernel/apic/vector.c:1151` 确认中断已在新 CPU 上到达（比 `smp_processor_id`）才安排清理，`arch/x86/kernel/apic/vector.c:914` 用 `apic_free_vector` 释放旧向量 **[已核]**。只对得上「确认新路通了才拆旧的」，没有结清进度这一步。汇总没给估计，别处没查。
- **没进一级**：业务系统多半直接用消息队列或调度平台现成的再均衡。它大半可以由 S53 加 S56 拼出来，要看还剩多少。
- **与一级卡的边界**：S53 管进度记到哪、从哪接着做。S56 管旧主的写进不来。S16、S17、S35、S37 各沾一角。缺的是「原主确认放手，才能交给别人」这一步。
- **升级要补什么**：先试着用 S53 加 S56 写一个分片换人的例子，看哪条规矩落不下。落不下的部分够多再立。
- **业务用途**：按商户号分片的结算任务扩容；客服工单重分配；导入任务分片在节点间调整。

### C32 没人用了才删（优先级：中，偏高）

- **定义**：东西被多方共用、互相引用。怎么判断真的没人要了，正在生成、还没挂上引用的又怎么保护。
- **固定流程**：办长活的一方先开保护租约，列出根，沿引用标记可达的，没标到的删掉登记，再清实体。按引用计数的变种是：人数从 0 到 1 才开，从 1 到 0 才关。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：containerd 的标记清扫，`gcContext.scanRoots` 和扩展点 `Collector`，带在办租约（高）；moby 删镜像前查引用（低），同键长活合并、最后一个人走了才取消（中）；Flink 的 `SharedStateRegistryImpl.registerReference` 与 `CheckpointSubsumeHelper.subsume`（中）；Spring Data Redis 的 `ReactiveRedisMessageListenerContainer`，按人数开合订阅（中）。
- **内核对应物**：unix 套接字回收按强连通分量找没有外部引用的环，`net/unix/garbage.c:532` 用 `unix_scc_dead` 判定 **[已核]**。模块引用计数：取引用时模块正在卸载就失败，见 `kernel/module/main.c:914` 的 `atomic_inc_not_zero`；卸载前 `kernel/module/main.c:747` 调 `try_release_module_ref` 查还有没有人用 **[已核]**。device link 对不上：`drivers/base/core.c:1607` 的 `device_release_driver_internal` 是供应方要走时先把使用方解绑，方向相反。
- **2026-12-29 侦察补（LangGraph 1.3.6，位置未逐条回源）**：检查点存储的 `prune`：一份存档由几块数据拼成，几份存档会共用同一块；清旧存档时只删再没有存档引用的块。只有「查引用再删」这一步，没有在办保护。
- **没进一级**：本批带不出一手证据。
- **与一级卡的边界**：S15 是一个对象靠进程内引用计数等人用完。S35 拿期望和现状比。S37 到期收回，不管引用。都缺「根加可达性」和「在办保护」两步。覆盖分析的 T08「归属、依赖与级联」两轮都说值得记，第二轮还有目录外条目。
- **升级要补什么**：对 containerd 回源（Go，手工读）。说清引用写漏了会被误删这条怎么检查。
- **业务用途**：素材库的孤儿文件清理；删有订单的商品；导出中间文件的回收。

### C33 事后撤销（优先级：中）

- **定义**：几天前已经做成的事，现在要作废。撤哪些、按什么顺序、用当时的什么数据撤，现场被别人动过了怎么办。
- **固定流程**：做的时候登记撤销项并存下当时的数据，有人发起撤销时按登记倒序取出，撤之前先看现场是不是自己当时改成的样子，对不上就停下等人，撤完删掉登记。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Flowable 的 `AbstractBpmnActivityBehavior.createCompensateEventSubscription` 和 `ScopeUtil.throwCompensationEvent`（中高）；Seata 的 `AbstractUndoExecutor.dataValidationAndGoOn`，撤前核对现场（中），全局锁挡别人接着改（中低）；Temporal 的 `workflowResetterImpl.ResetWorkflow`，倒回某步重来但不撤外部效果（中低）；Flink 的撤回与更正流 `SinkUpsertMaterializer`（中）。
- **内核对应物**：没找。汇总没给估计。
- **没进一级**：本批带不出一手证据。
- **与一级卡的边界**：S08 是失败时当场倒着撤。它不管做成以后的撤销，也没有「撤之前先核对现场」。S09 离开作用域必撤。S33 只重放没做完的。
- **升级要补什么**：对 Flowable 和 Seata 回源。Seata 那条核对现场的规矩可以先写进 S08，作为一条迁移新增。
- **业务用途**：整单撤销要返库存、退券、冲积分；批量调价撤回时有商品又被人改过；红冲蓝补。

### C34 关账线（优先级：中）

- **定义**：数据陆续到，还会迟到。什么时候能认定某个时段到齐了，可以出结果。
- **固定流程**：每路记见过的最大业务时间减去容忍延迟，多路取最小得一条只进不退的线，长时间没数据的路暂时不算，越线的时段出结果并清中间账，越线后到的按迟到处理。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：Spark 的 `WatermarkTracker.updateWatermark` 和 `Dataset.withWatermark`（高）；Flink 的 `StatusWatermarkValve.inputWatermark`、闲置处理 `WatermarksWithIdleness`、窗口 `WindowOperator.isWindowLate`（高）；etcd 的 `corruptionChecker` 按同一截止点比摘要（中高）。
- **内核对应物**：只找到一半。jbd2 提交时先关门再等在途的：`fs/jbd2/commit.c:440` 置 `T_LOCKED`，`fs/jbd2/commit.c:454` 调 `jbd2_journal_wait_updates` **[已核]**。这能对上「关账后不再并入本期」，对不上按业务时间推线和处理迟到数据。
- **没进一级**：和 C10 阶段-准入矩阵的边界没划清。
- **与一级卡的边界**：C10 的业务用途写的就是结算批次的阶段控制，但它管「哪个阶段谁能加入」，不管怎么判定到齐。S27 的水位是积压量，S37 看对方还活着没有，都不是业务时间线。
- **升级要补什么**：和 C10 放一起看。对 Flink 回源。覆盖分析目前没有命中。
- **业务用途**：日切对账容忍渠道流水迟到两天；多仓回传齐了才出日库存；活动统计截止后迟到单另行处理。

### C35 号段发号（优先级：低）

- **定义**：号是具体的、不能重复、总数有限。给谁哪一个，指定的号被占了怎么办，还回来的号多久能再发。
- **固定流程**：要号时可指定或限定区间，指定的查占用，没指定的从上次发出处往后找，查和占在一把锁里做完，用完归还，发完了明说。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：moby 的 `PortAllocator.RequestPortsInRange`、位图 `Bitmap.SetAnyInRange`，扩展点 `Ipam`，实现 `Allocator.RequestAddress`（高）。
- **内核对应物**：通用发号器见 `lib/idr.c:382` 的 `ida_alloc_range`，归还是 `lib/idr.c:556` 的 `ida_free` **[已核]**。PID 从上次位置往后找，见 `kernel/pid.c:265` 的 `idr_alloc_cyclic` **[已核]**。本地端口在区间里找空闲的，入口是 `net/ipv4/inet_connection_sock.c:316` 的 `inet_csk_find_open_port` **[已核]**。
- **Flowable 8.0.0 回源（2026-12-29）**：`DbIdGenerator` 一次从库里的属性行领一段号，放在内存里逐个发，用完在独立的新事务里再领一段；属性行带版本号，两个节点同时领时后提交的那个失败；进程停了没发完的号作废（条目 Z11-11，记在[对不上的清单](../archs/flowable/out.md)里）。它只对上「分段领、不重复」：号不能指定、不限区间、不归还。算发号这一半的实例。
- **没进一级**：框架实例一家只有侦察报告，一家只对上一半，扩展点偏弱。
- **与一级卡的边界**：S48 只数同时几个，名额之间没区别。S26 记的是量。S42 是一次性的，不归还。都没有挑哪一个号、指定号冲突、回收后别马上再发。和 C17 相邻：C17 管对外用什么引用。
- **升级要补什么**：数据库号段发号器已经有了（上面 Flowable 那条），还缺一个「挑号、指定号冲突、归还后隔一阵再发」都在的框架实例回源。
- **业务用途**：座位和储物柜分配；虚拟收款账号池；取餐号和券码池。

### C36 告警闩锁：发现危险后全体进受限模式，人工解除（优先级：中）

- **定义**：空间满、数据不一致这类事，一处发现了要让所有节点一起收紧，而且不能自己悄悄好了。
- **固定流程**：任一节点检出，把告警当指令写进复制流，各节点执行到它时套上限制层，告警落盘、重启后照样套，收到解除指令才拆。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：etcd 的 `uberApplier.restoreAlarms`，限制层 `applierV3Capped` 和 `applierV3Corrupt`（中）。
- **内核对应物**：ext4 出错转只读，见 `fs/ext4/super.c:742` 的 `EXT4_FLAGS_EMERGENCY_RO` **[已核]**。btrfs 在 `fs/btrfs/messages.c:175` 调 `btrfs_set_sb_rdonly` **[已核]**。XFS 强制停机，见 `fs/xfs/xfs_fsops.c:497` 的 `xfs_set_shutdown` **[已核]**。三处都是单机内锁住，没有跨节点同步；怎么解除没有核。
- **没进一级**：框架实例只有 etcd 一个项目。
- **与一级卡的边界**：S45 到点自己放试探，看的是下游失败数。S41 只管套层，不管谁装谁拆、怎么落盘。S03 是配置切换。缺的是「锁住、只许收缩、人工解除」。
- **升级要补什么**：找第二个框架实例。说清它是不是 S41 加一个落盘开关就够。
- **业务用途**：账务不平冻结出款只许入账；风控命中后商户只许退款；账实不符停售只许取消。

### C37 定点比对：两份都不是权威，定一个截止点比对，只发现不修（优先级：中）

- **定义**：几份本应相同的数据，怎么发现谁悄悄错了。各方进度不一时怎么比才公平。
- **固定流程**：约定同一截止点，各自算摘要，收齐后剔除截止点不一致或没回应的，全一致才推进已核对到的水位，有分歧就告警，没到齐就退到更早的截止点再比。
- **框架里的实例（2026-12-28 侦察，位置未逐条回源）**：etcd 的 `corruptionChecker.checkPeerHashes` 与扩展点 `Hasher`（中高）。
- **内核对应物**：md 的 check 动作只比不按比对结果改写：`drivers/md/md.c:5111` 返回 `ACTION_CHECK`，`drivers/md/raid1.c:2315` 把不一致的扇区数累加到 `resync_mismatches`，`drivers/md/raid1.c:2316` 在 `MD_RECOVERY_CHECK` 下不写盘 **[已核]**。两点对不上：读失败的盘仍会重写；它不按约定的截止点比。
- **没进一级**：框架实例只有 etcd 一个项目。
- **与一级卡的边界**：S35 有一份期望，发现差就改过去。S33、S34 是崩溃后的恢复。这里没有权威方，只发现、不修。按多数判坏只适用于对等副本，两方对账要另定裁决规则。可以和 C34 一起看。
- **升级要补什么**：找第二个框架实例。渠道对账的两方场景要单独写裁决规则。
- **业务用途**：与支付渠道按日切点比笔数和金额；主从库分段校验和；仓库与系统库存按盘点时点比对。

### C38 到点做一次，可改期（优先级：低）

- **定义**：事先定好一个时刻做一次（定时上架、预约发布、到期自动确认收货），到点之前可以改期或撤销，停机错过了要有办法（补做、放弃并记下）。
- **怎么来的（2026-12-28）**：给五张新卡查重时发现的空档。S57 管的是做完还有下一次的时刻表，卡上明说没有下一次的不归它；S36 管的是跟着一个请求走的期限，到点说明事情没办成，没有「错过了怎么补」。两张都不接。
- **Flowable 8.0.0 回源（2026-12-29）**：这是第一份框架证据，只算部分对得上。一次性的定时器和周期的存在同一张表里，区别只是没有重复规则。改期走 `RescheduleTimerJobCmd`：按原定义重新生成一条、删旧插新，编号会变，调用方要用返回的新编号；旧的已经被取走准备执行时改不了，返回空。撤销：宿主节点结束时连带删掉；已被认领的不许删（`DeleteTimerJobCmd`）。停机错过了：起来以后只要到期时刻已过就取出来跑一次，不管晚了多久，也不告诉处理的一方它晚了；没有可选的办法。跑过以后再改期，行已经没了，找不到，不会再跑一次。失败了按作业的重试走，用完进死信。缺的正是这条候选最在意的两样：错过了怎么办可以选；这一次的身份（按原定时刻认，防重做）。条目见 [archs/flowable](../archs/flowable/README.md) 里 S57 那几条。
- **内核证据**：没有。内核里的一次性定时器没有为这个候选取过证。查重时有人建议直接让 S57 把它收进去，考虑过，没有收：S57 的内核证据本来就是目录里最薄的，再扩大范围没有依据；而且收进去以后「已经跑过的一次性动作再改期」会按新的计划时刻再跑一次，卡上没有规则管它。
- **没进一级**：框架证据只有一家，而且只是部分；内核证据没有。
- **与一级卡的边界**：S57（周期）、S36（请求的期限）之外，S44 的「隔一会儿再试」是失败以后的延后，S19 是等到边界再做，都不是定好一个日历时刻。
- **升级要补什么**：Flowable 已经看过（上面）。Quartz、XXL-JOB 那一批看一次性触发器怎么处理改期和错过；回内核看一次性定时器的改期和撤销（`mod_timer`、`hrtimer_cancel` 一类）对不对得上。两样都有了再谈是立卡还是并进 S57。
- **业务用途**：商品定时上下架；预约群发；到期自动确认收货、自动好评。眼下遇到这类需求：单机、错过无所谓的直接用平台的延时任务；要落库、多机只做一次的，到点的那次动作按业务键幂等（S54），「错过了怎么办」在需求里写明。

### C39 对方点名的往返环（优先级：低）

- **定义**：事情由对方主导。对方每一轮回来，要么给出最后的答复，要么点名让我方办几件事；我方逐件办、逐件回话，再把全部往来交回去让它接着想。一轮最多办几件、最多转几轮、到顶了怎么收场，要事先定。
- **固定流程**：把往来记录交给对方，拿回答复；答复里没有点名就结束；有点名就逐件办，每件不论办成、办坏、被拒、没办，都写一条回话，和那次点名用同一个编号对上；回话并进记录，回到第一步。到了轮数上限，给还没办的补上「没办」的回话再结束。
- **怎么来的（2026-12-29）**：侦察 agent 框架时见到的。Spring AI 2.1.1 的 `ToolCallingAdvisor`（循环本体：调模型、判是不是点名、执行、超限或要人批准就跳出），LangChain 1.7.1 的 `agents/factory.py` 里从模型到工具的那条边（没有点名就结束，有没回话的点名就各派一路，否则回模型），LangGraph 1.3.6 预置的 agent 执行器。前两处的循环我打开核过，和侦察报告一致；其余位置未逐条回源。
- **留给使用者填的**：能被点名的事的清单（名字、入参规格、实现）；轮数上限；每一件办之前要不要先问人。
- **规矩（三家都有，或有一家专门去补）**：每次点名有且只有一条回话，裁剪往来记录时点名和回话要成对留、成对去；上限必须有；到顶时没办的也要补回话，不然下一轮对方看到的是对不上的记录。
- **内核对应物**：没找。
- **没进一级**：只在 agent 框架里见到，三家解决的是同一个产品问题，算不上三个独立来源。业务里像它的例子（对方系统分几轮向我方要材料）不多，也讲得牵强。
- **与一级卡的边界**：P02 状态机能画出「等答复、办事、交回」三个状态，但不管「每次点名一条回话」和记录的成对裁剪。S49 管次数上限，不管到顶怎么收场。C12 是把处理交给进程外的实现，方向相反：这里是外面的一方反过来指挥我方。
- **升级要补什么**：找一个不是大模型的实例（协议协商、分轮补件的对接）；回内核找「对方驱动、我方逐件应答」的对应物。两样都没有就留在这里。
- **业务用途**：给大模型接工具的业务代码。眼下遇到：轮数上限必设；每件事的回话带上点名的编号；到顶和出错时也要回话。

### C40 不合格带错退回重做（优先级：中）

- **定义**：交来的东西不合格，光说「不行」对方改不对。回答的是把什么退回去、最多退几次、哪些情况不再退、次数用完以后手里那份不合格的怎么处理。
- **固定流程**：收件，校验；合格就收下；不合格，把这一次的错因附在原来的要求后面退给同一方重做，再校验；限次。
- **怎么来的（2026-12-29）**：侦察 agent 框架时见到的。Spring AI 2.1.1 的 `StructuredOutputValidationAdvisor`（产出按规格校验，不合格就把错因接在原请求后面再要，限次；对方拒答、内容被过滤、对方转去做别的，都不再要），LangChain 1.7.1 `agents/factory.py` 里结构化产出的校验（交了多份或解析失败，由处理策略决定退不退，退就把错因写成一条回话），LangGraph 1.3.6 的 `ToolNode`（入参不对时把错误回给出题的一方，这一处没有次数上限）。前两处我打开核过，和侦察报告一致；第三处位置未逐条回源。
- **留给使用者填的**：校验规则；退回次数；哪几类错值得退、哪几类直接算失败；错因怎么写给对方看。
- **规矩**：带回去的是这一次的错因，不把历次的错越攒越长；对方明说办不了的不再退；限次；次数用完以后不能把最后那份不合格的当成品往下传，这一步框架不一定替你拦，要自己判。
- **内核对应物**：没找。
- **没进一级**：三处都在 agent 框架里。重做的一方必须能看懂错因并改，这在大模型以外主要是人，证据还没取。
- **与一级卡的边界**：S44 是同一件事原样再试，等一会儿可能就好；这里原样再试没用，要带着错因换一份输入。S13 是自己读到的旧了、重读重算，错在时机不在内容。S12 是换一种更贵的办法，不退给原来那一方。S46 的坏件是记下来跳过，不退回。
- **升级要补什么**：找不是大模型的实例回源（表单校验退回补正、导入文件逐行报错后整份重传、审批驳回带意见）；说清它是 X07 下的新变体，还是给 S44 加一个「再试之前换输入」的扩展点就够。
- **业务用途**：导入文件不合格退回重传；资料审核驳回补件；让大模型按规格出结果。眼下遇到：错因只带本次的；限次；用完以后明确算失败。

## 不算构形的两类东西

### 一、行级惯用法

它们是「一行只有一种写法」的规则，靠宏、类型和 checkpatch 之类的工具强制，归 `shapes/enforcement.md` 讲，这里只指路。笔记条目编号已对照 `survey/z14-lib-idioms.md` 与 `survey/z17-rust.md` 的标题；其中宏在源码里确认存在：`container_of`（`include/linux/container_of.h:19`）、`ERR_PTR`（`include/linux/err.h:39`）、`kmalloc_obj`（`include/linux/slab.h:1008`）、`static_assert`（`include/linux/build_bug.h:79`）、`GENMASK`（`include/linux/bits.h:51`）、`read_poll_timeout`（`include/linux/iopoll.h:143`）、`DO_ONCE`（`include/linux/once.h:46`） **[已核：仅确认存在，各条描述未逐字核]**。

| 惯用法 | 一句话 | 笔记条目 |
|---|---|---|
| 侵入式容器 | 链表节点嵌在业务对象里，用成员名回算对象 | z14 14.1 |
| 错误通道 | 返回 0 或负 errno，指针返回把错误编进地址 | z14 14.2；Rust 版见 z17 17.9 |
| goto 集中出口 | 多出口要清理时 goto 到按获取顺序倒排的标签链 | z14 14.3 |
| 类型化分配 | 分配宏接收类型而非字节数，乘法和上限检查在宏内 | z14 14.8；Rust 版见 z17 17.10 |
| 编译期断言 | 不变式写成编译期失败，比较要求类型严格 | z14 14.9 |
| 声明掩码 | 用 `GENMASK`、`BIT` 声明字段，统一存取 | z14 14.10 |
| 轮询加超时 | 「重复到条件成立或超时」只有一种写法 | z14 14.11 |
| 只做一次与限速 | 「只做一次」「每窗口至多 N 次」由宏持有状态 | z14 14.14 |

### 二、反例：什么时候不该套构形

- **库化趋势（z20 20.14）**：固定算法（哈希、AES）作为库函数直接调用，体系结构优化经头文件加静态分支内联进去（核对：`lib/crypto/sha256.c:146` 的 `sha256_blocks_generic` 通用实现，`lib/crypto/sha256.c:162` 的 `#define sha256_blocks` 在没有架构实现时回落到它）**[已核]**。内核没有用注册表，因为大多数调用者只需要 `sha256()`，没有按名字动态选择的需求，走名字查找和请求对象是纯开销。注册表只作为库之上的薄封装，留给确实要动态选择的调用者。业务上同理：渠道固定时不必为它做注册中心。
- **TCP 状态机不是表驱动（z03 种子假设核对）**：`tcp_set_state`（`net/ipv4/tcp.c:2997`）只做记账和钩子，收包处理是 `switch (sk->sk_state)`（`net/ipv4/tcp_input.c:7170` 的 `tcp_rcv_state_process` 内，`:7179`、`:7268` 两处 `switch (sk->sk_state)`）**[已核]**；只有「关闭」一条迁移是表（`net/ipv4/tcp.c:3075` 的 `new_state[]`，已核）。内核没有用表，因为每个状态下的处理夹着大量与报文内容相关的分支，无法压成「状态加事件到动作」的一格。业务状态机若每格都要写大段条件逻辑，也别硬套 statemachine。
- **令牌桶（z04 04.19）**：同一算法在 tbf、htb、nft_limit 各自实现（见 C24），内核没有提取统一的限额扩展点，因为各处挂接点和时间源不同，共享的只是一行算术。这里的教训是：算法相同不等于构形相同，没有共享骨架就不要强行抽扩展点。

## 独立核对记录

**独立核对（2026-12-14）**：引用共 242 条（核对前 82 条，其余为核实笔记引用与补勘时新增）；行号修正 3 条（C04 旁证的 dd.c 单行引用扩成测试移除的完整区间；C02 的 tree-checker 的 switch 区间起点后移一行；C 小节反例里 TCP 的两处 `switch (sk->sk_state)` 并非收包处理，换成 `tcp_rcv_state_process` 内的三处）；说法按源码改写 10 条（btrfs `check_leaf_item` 的 `case` 数 14 改 20；C02 「三个独立子系统」改为两个；C03 「互不引用」改为单向；C07 「复现不足」改为复现已够；idr「被 xarray 取代」改为并存；anon_inode「103 处」改 85 处；C21 「已在 S26 提到」更正；C22 对 S19 的说法收窄；C08 补上 nft_chain 同时用副本指针；C12 的「复现条件成立」改为骨架同构、等待与超时不同构）；删除证据 1 条（C04 的 regmap KUnit 说法，没有回源）；另有 4 处绝对路径改成从源码根开始的路径；「笔记引用，未复核」原有 29 条（不含图例），核实 29 条，剩余 0 条，其中文末「行级惯用法」表的 8 个条目只核到笔记标题和宏存在，描述未逐字核；复现性判断修改 6 个（C01、C02、C03、C05、C07、C12），优先级按正文证据调整 4 个（C02、C04、C06 由高改中，C08 由中改低）。未能核实：OVS upcall 的回写与清理；md write-intent 位图与 `raid5-ppl.c` 是否同构；C10 旁证里 FPGA、RDMA CM、Xen「没有准入表」；C11 三处的同构性；C16 `crypto_remove_spawns` 是否深度优先；C23 之外各候选「同类实例在别的分区」的说法；C05 里 wq 与 RCU 的「喂」只读到时间戳更新点，未读全部更新路径。

**补勘（2026-12-16）**：对 C01、C05、C11、C14 四个候选回源重勘（笔记里的 `路径:行号` 都用脚本核过）。改了的说法：C01 的 `xfs_defer_op_type`「五个扩展点」改为 8 个回调，「确认……只有 XFS 一家」改为 10 家走完同一套六步，md write-intent 位图与 `raid5-ppl.c`「未读」改为已读；C05 的「带超时扩展点的只有 blk-mq、drm_sched 两家」收窄为只在「回调能要求重新计时」的读法下成立，按「到期调实现者回调」数是 6 家；C11 的「同构性没成立」补上依据（没有一家六步全有、没有任何一家检查转发是否齐全）；C14 的「实例几乎都在 mm」改为 mm 之外有 5 处、3 个维护域，seq_file 的「没有裁决码，只算相邻」改为它有 `SEQ_SKIP`。四个小节都加了「补勘」「现状」「盲测命中」「建议」，「升级要补什么」改为「还剩什么没做」，总表四行同步。新增引用 82 条（C01 22 条、C05 23 条、C11 18 条、C14 19 条），逐条要求带在对应函数名后。cite_check 结果行：`cites ok=324 nofile=0 range=0 unresolved=0 | match=321 weak=3 suspect=0 noid=0`。仍未核实：笔记里标「未读到」的部分（ocfs2 与 dm-clone、dm-era、dm-thin 的元数据日志、gfs2 的完成标志、SUNRPC 的 `call_timeout`、qdisc 的销毁顺序、clk 与 regulator 的拆除顺序、`rhashtable_walk_next` 的归类）。

**侦察补记（2026-12-28）**：新增 11 个候选（C27 到 C37），另给 C03、C07、C10、C17、C18、C19、C22 各补一句。框架实例取自当天 16 个开源项目的侦察报告，类名和方法名对过侦察时克隆的源码或报告原文，位置和行为没有逐条回源，把握沿用报告里的判断。内核对应物在 `linux-7.0` 回源，逐处读了上下文。C27、C28、C29、C31、C32、C34、C35、C36、C37 找到了全部或部分对应物；C30 查了 jbd2，对不上；C33 没有查。部分对上的和对不上的都在各小节里写了原因。
