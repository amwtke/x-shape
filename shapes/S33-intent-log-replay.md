# S33 意图日志与重放（Intent Log and Replay）

> **一句话**：动手之前先把「要做什么」写到持久的地方，做完再记一条「做完了」；重启后先读日志，把有意图、没完成的按类型交给对应的重放函数做完（或撤掉）。
> **属于**：[X15 恢复与对账](X15-recovery-and-reconcile.md)｜**填补的空白**：进程中途消失后的接续（S08 管进程还活着时的撤销，这里管进程没了）｜**证据**：5 个独立子系统有「记操作、按类型重放」的实例（XFS、ext4 快速提交、ntfs3、dm-vdo、nvdimm BTT），其中 3 家走完全部六步（XFS、ext4 快速提交、ntfs3）；真正「每种类型一个处理函数」的只有 XFS，置信度 中
> **来源笔记**：2026-12-16 补勘 C01（意图日志与可重放的延迟操作）第（甲）类与第（乙）类

<!-- figure:begin -->
<img src="figures/S33-intent-log-replay.svg" alt="S33 意图日志与重放" width="440">

**读图**：左边框里是持久的日志：每一行左边是动手前先记下的意图（实心点），右边是做完后配上的完成记录。前两行都配上了。橙色那一行只有意图，完成记录的位置还是空环，说明动手后进程没了。中间的粗线是重启：重启后先扫日志，只把橙色那一条挑出来，沿下面的线交给重放去做完。
<!-- figure:end -->

## 1. 什么时候用

- 业务文档写「一个操作要分好几步、跨几个库或几个系统，中间机器可能挂；重启后要自动接着做完，或者撤干净」。
- 写「先记一条流水，再改余额；流水在，余额没改，启动时要补上」（转账流水、本地消息表、发件箱）。
- 写「流程每走一步都要落一条步骤日志，进程重启后从日志里找出没走完的流程继续」（Saga 的步骤日志）。
- 写「每种操作有自己的补做办法：扣库存的补扣库存，发通知的补发通知」，也就是不同类型的操作恢复办法不一样。
- 写「服务启动时，先把上次没处理完的任务清掉，再开始接新请求」。
- 写「跨库操作要有事务日志表，对账时按日志重放」。

**不适用的情况，以及容易混淆的构形**

- 进程还活着，某一步失败了，要按相反顺序撤销已经做完的步骤：用 **S08 可逆步骤梯**。S33 面对的是进程没了，靠的是持久的日志，不是内存里记着「走到第几步」。
- 只想登记「这里可能没做完」，回来以后不管做到哪一步，都把这件事统一重做一遍：用 **S34 待办标记与重做**。S33 要记「做什么」，并且每种操作各有各的重放办法。
- 什么过程都不记，只存「期望是什么样」，回来后拿现状去比对、补差：用 **S35 期望状态对账**。
- 事情先攒着，到固定的边界点才兑现，不涉及崩溃恢复：用 **S19 边界兑现**。
- 改动先做在副本上，校验通过后一步切换，放弃只需丢副本：用 **S11 校验后原子提交**。副本不需要日志，崩了就丢。
- 一长串同类的活、排得出固定顺序，只需要记做到第几个：用 [S53 进度位点续做](S53-progress-cursor-resume.md)。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 动手前把意图写到持久介质，确认落盘之后才动手。XFS 在 `xfs_defer_create_intent`（`fs/xfs/libxfs/xfs_defer.c:276`）里为每批待办先建意图项，ext4 快速提交把带标签的记录写进快速提交区。
2. 执行，可以分多步、跨多个事务。XFS 在 `xfs_defer_finish_one`（`fs/xfs/libxfs/xfs_defer.c:579`）里逐项做。
3. 做完写一条「完成」记录，和意图配对。XFS 的 `xfs_defer_create_done`（`fs/xfs/libxfs/xfs_defer.c:242`）生成 done 项，与实际改动在同一个事务里；ext4 快速提交用 `EXT4_FC_TAG_TAIL`（`fs/ext4/fast_commit.c:86` 的注释）标明整批已完成；ntfs3 用 `CommitTransaction` 记录把事务状态改成 `TransactionCommitted`（`fs/ntfs3/fslog.c:4658-4660`）。
4. 重启时，在对外服务之前先扫描日志。XFS 在挂载时调 `xlog_recover_finish`（`fs/xfs/xfs_log.c:696`），ntfs3 在挂载时调 `log_replay`（`fs/ntfs3/fsntfs.c:324`），ext4 随日志加载时经 `j_fc_replay_callback`（`fs/jbd2/recovery.c:254`）进入回放。
5. 有意图没完成的，按操作类型找到重放函数。XFS 先用 `xlog_find_item_ops`（`fs/xfs/xfs_log_recover.c:1830`）按类型码查 `xlog_recover_item_ops[]`，再由 `xlog_recover_process_intents`（`fs/xfs/xfs_log_recover.c:2589`）对剩下的意图逐个调 `recover_work`；ext4 在 `ext4_fc_replay`（`fs/ext4/fast_commit.c:2197`）里按标签 switch；ntfs3 在 `do_action`（`fs/ntfs3/fslog.c:3057`）里按操作码 switch。重放必须可以重复执行。
6. 已完成的记录按规定回收日志空间。XFS 靠 done 项抵消意图项（`xlog_recover_release_intent`，`fs/xfs/xfs_log_recover.c:1721`）。ntfs3 的 `log_replay` 注释写明「重放日志并清空它」（`fs/ntfs3/fslog.c:3732`）。
7. 恢复中途失败要能收尾：XFS 的 `xlog_recover_cancel_intents`（`fs/xfs/xfs_log_recover.c:2645`）把没处理的意图放掉，免得钉住日志；ntfs3 另有撤销阶段（`do_undo_action`，见第 4 节）。

前六步是各家共有的。第 7 步是对照源码后补的：XFS 和 ntfs3 都有「恢复失败或需要撤掉」的路径，因此规格里要有取消或撤销的扩展点。

### 业务这边：要填的扩展点

每种操作一行，下面是每行要回答的问题。

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 建意图记录 | 把这种操作的参数整理成可落盘的一条记录 | 是 | 无缺省 | 固定流程第 1 步，对应 XFS 的 `create_intent` |
| 执行一步 | 真正做一小步，可以跨多个事务 | 是 | 无缺省 | 第 2 步，对应 `finish_item` |
| 建完成记录 | 说明这条意图已经做完，与改动同事务写入 | 是 | 无缺省 | 第 3 步，对应 `create_done` |
| 重放 | 恢复时拿到一条没完成的意图，把它做完 | 是 | 无缺省，缺了就拒绝启动 | 第 5 步，对应 `recover_work`；必须可以重复执行 |
| 取消或撤销 | 恢复失败、中止，或要撤掉时的收拾 | 是（可显式写「无需」） | 只丢掉意图，不动数据 | 第 7 步，对应 `cancel_item`、`abort_intent` |
| 长期未完成的续写 | 意图太久没完成时，重写到新位置，让旧日志能回收 | 否 | 不续写 | 第 6 步，对应 `relog_intent` |
| 对方去重保留期 | 每个外部调用的接收方把幂等键记多久；一直记着的写「永久」。对方是按 [S54 幂等受理](S54-idempotent-receipt.md) 受理的，填它实际认得出来的时长，填法见 S54 第 6 节 | 有外部调用时必填 | 无缺省 | 配置期 `build()` 校验；第 5 步每次重放前比 |
| 一次调用时限 | 这个外部调用最多等多久 | 保留期不是「永久」时必填 | 无缺省 | 同上 |
| 查证对方结果 | 意图太老、不能直接重发时，问对方到底做没做；对方查不了就显式写「转人工」 | 保留期不是「永久」时必填 | 无缺省 | 第 5 步，代替重放 |
| 告警时限 | 意图写下多久还没完成就告警 | 否 | 不告警（这时必须配续写） | 配置期；运行中定时扫未完成的意图 |

### 设计旋钮

- **记操作还是记结果**：XFS 记「要做的操作」，重放时重新执行；ext4 快速提交记「操作的结果」，注释里直说这样才能让重放变成幂等（`fs/ext4/fast_commit.c:108-123` 一带的 `idempotence`）。记结果更不容易写错重放，记操作更省空间。
- **怎么分派类型**：XFS 用手写的指针表（`fs/xfs/xfs_log_recover.c:1803` 的 `xlog_recover_item_ops`）；ext4 与 ntfs3 用 switch；nvdimm BTT 只有一种记录，无需分派。表比 switch 容易在新增类型时发现漏项，但内核里表也是手写的，漏项没有编译期检查。
- **完成记录怎么配对**：XFS 的 done 项按编号抵消意图项；ext4 用一个 tail 标记整批；BTT 没有显式完成记录，靠「映射已等于新值」判断做完了（`log_newmap != map_entry` 才补写，`drivers/nvdimm/btt.c:590`）。
- **怎么防重放两次**：序号或 LSN（ntfs3 的 `rec_lsn < oldest_lsn` 就跳过，`fs/ntfs3/fslog.c:4921`）、事务号（ext4 的 tail 里的 tid）、旧值比较（BTT）、「设成日志里的值」（dm-vdo 的 `apply_journal_entries_to_page`，`drivers/md/dm-vdo/repair.c:993`）。
- **要不要撤销**：XFS 意图项只有重做，放弃用 `cancel_item`；ntfs3 每条记录同时带重做与撤销两个操作码（`redo_op`、`undo_op`，`fs/ntfs3/fslog.c:72-73`），恢复分分析、重做、撤销三段。
- **写日志之前要不要先预留空间**：XFS 要求事务带永久日志预留（`fs/xfs/libxfs/xfs_defer.c:847` 的 `XFS_TRANS_PERM_LOG_RES`）；其余几家没读到。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X15-recovery-and-reconcile.md](../formal/X15-recovery-and-reconcile.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 重放函数必须能被重复调用，不能假设只执行一次 | 写扩展点的人要守 |

**几个数之间要算得拢**。带幂等键重发只在对方还记得这个键时有用，而意图可以在日志里放任意久。

- 重放前先比年龄：`意图年龄 + 一次调用时限 < 对方去重保留期`，意图年龄 = 此刻 − 意图第一次落盘的时刻（续写到新位置时编号和这个时刻都照抄，不重置）。一个操作里有几个外部调用的，保留期取最短的，时限取它们加起来。反例：渠道的键只记 24 小时，周五 20:00 落盘，扣款成功、完成记录没写进程就被杀，周一 09:00 才重启。意图已经 61 小时，带原来的键重发，渠道当成新请求，再扣一次。
- 过不了这个式子的意图，不自动重放，也不自动撤销（钱可能已经扣了）：先查证对方结果。做过就补完成记录；对方明确答「没做过」才可以重发；查不了、查不清（包括「查不到这条记录」，对方也可能忘了）就转人工。转人工要先把「待人工」写进这条意图并落盘，再发告警，两步都成功才算恢复处理过了，才不挡整个服务。这张单子本身仍然挡着：同一业务编号的新请求不受理（换个意图就换了键，会再扣一次）。意图留着，不按已完成清理。
- 告警要赶在键过期之前：`告警时限 + 一次调用时限 < 对方去重保留期`，并且给人留出处理的时间（告警要等下一次定时扫才响，扫的间隔也从这段时间里扣）。反例：键记 30 分钟、告警时限 1 小时，两个数各自都像样，但告警响时键已经忘了。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 先写意图，落盘后才动手；意图和改动不能颠倒 | XFS 在 `xfs_defer_add`（`fs/xfs/libxfs/xfs_defer.c:840`）登记，`xfs_defer_create_intent`（`fs/xfs/libxfs/xfs_defer.c:276`）先写意图项，之后 `xfs_defer_finish_one`（`fs/xfs/libxfs/xfs_defer.c:579`）才做 | 引擎固定顺序；`xfs_defer_add` 入口 `ASSERT(tp->t_flags & XFS_TRANS_PERM_LOG_RES)`（`fs/xfs/libxfs/xfs_defer.c:847`）。ASSERT 只在调试构建生效。ext4、ntfs3 仅约定 |
| R2 | 完成记录与实际改动在同一个事务里写入，二者要么都在要么都不在 | `xfs_defer_finish_one` 里先 `xfs_defer_create_done` 再逐项 `finish_item`（`fs/xfs/libxfs/xfs_defer.c:579`；`xfs_defer_create_done` 在 `:242`，其注释说明事务出错时 done 项被丢弃） | 引擎固定；没有单独检查「done 漏写」。ntfs3 的 `CommitTransaction` 由日志写入方保证，仅约定 |
| R3 | 重启时先扫日志，处理完才对外服务（超龄意图落了「待人工」并告了警也算处理过，这一条是迁移新增，见第 2 节） | `xlog_recover_finish`（`fs/xfs/xfs_log.c:696`）在挂载流程里调用；ntfs3 的 `log_replay` 在挂载取日志文件时调用（`fs/ntfs3/fsntfs.c:324`） | 调用顺序由挂载流程决定，没有断言「还没恢复就不能服务」。仅约定 |
| R4 | 每种类型的操作都要登记自己的重放函数；找不到类型的记录不能静默跳过 | XFS 的 `xlog_find_item_ops` 查不到时返回 `NULL`（`fs/xfs/xfs_log_recover.c:1830`），类型表是手写数组 `xlog_recover_item_ops`（`fs/xfs/xfs_log_recover.c:1803`）；ext4 的 switch 有 `default` 分支返回 `-ECANCELED`（`fs/ext4/fast_commit.c:2279`）；ntfs3 的 `default` 只 `WARN_ON(1)`（`fs/ntfs3/fslog.c:3221`） | ntfs3 靠 `WARN_ON`；ext4 靠返回错误码；XFS 的类型表是手写数组，漏登记没有编译期检查。三家力度不同 |
| R5 | 重放必须可以重复执行（重放到一半又崩，下次还能再重放） | ext4 快速提交的注释把它写成原则：记结果、不记过程（`fs/ext4/fast_commit.c:108` 的 `idempotent`、`:123` 的 `idempotence`） | 只有 ext4 写了注释，没有机器检查。XFS 的 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49`）里没有读到「`finish_item` 或 `recover_work` 必须幂等」的契约，S19-R12 同样没找到；ntfs3 靠 LSN 过滤，BTT 靠旧值比较，都是行为上可重复，没有注释或检查 |
| R6 | 恢复中重放又产生了新的延迟操作，要挂到引擎给的捕获列表，不能自己直接做 | 注释 `NOTE`（`fs/xfs/xfs_log_recover.c:2612`）写明：否则后续意图会按错误顺序重放；`recover_work` 成功时必须自己处置 `dfp`（`fs/xfs/libxfs/xfs_defer.c:924` 的注释） | 仅约定 |
| R7 | 恢复入口先验证记录再动手，坏记录拒绝而不是硬做 | `xfs_bmap_recover_work` 先 `xfs_bui_validate`，不过则 `XFS_CORRUPTION_ERROR`（`fs/xfs/xfs_bmap_item.c:509`）；ext4 先走 `ext4_fc_replay_scan`（`fs/ext4/fast_commit.c:2210`）验 tail 的 tid 和校验和，通过才设可回放条数 | 校验函数与错误宏（XFS）；校验和（ext4） |
| R8 | 日志要有回收办法，不能只增不减；太久没完成的意图要续写 | `xfs_defer_relog_intent`（`fs/xfs/libxfs/xfs_defer.c:508`）把久未完成的意图重写到新位置；done 项抵消意图项（`xlog_recover_release_intent`，`fs/xfs/xfs_log_recover.c:1721`） | 引擎内建，没有机器检查「回收是否及时」。其余几家的回收未逐行读到 |
| R9 | 写意图和写完成记录之间，业务代码不能自己对外产生不可重做的效果（迁移新增） | 内核里重放函数本身就是那件「做事」的函数 | 迁移新增：业务系统里外部调用（发消息、扣款）若不带幂等键，重放会重复生效，所以每个外部调用必须带由意图编号派生的去重键。键只在对方的保留期内管用：重放前比意图年龄，超了先查证或转人工。检查办法：`build()` 要求声明保留期，测试里放一条超龄意图看有没有外部调用（见第 2 节「几个数之间要算得拢」） |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S33-intent-log-replay.md](examples/S33-intent-log-replay.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| XFS（延迟操作与日志恢复） | `fs/xfs/libxfs/xfs_defer.c`、`fs/xfs/xfs_log_recover.c` | `struct xfs_defer_op_type` 的回调（含 `recover_work`，`fs/xfs/libxfs/xfs_defer.h:49`）；恢复侧的 `struct xlog_recover_item_ops`（`fs/xfs/libxfs/xfs_log_recover.h:24`，含 `reorder`、`commit_pass2`） | `rg -n "\.recover_work\s*=" fs/xfs` 得 10 处，分布在 6 个文件（bmap、refcount、extfree、exchmaps、attr、rmap） | `xlog_recover_process_intents`（`fs/xfs/xfs_log_recover.c:2589`）、`xfs_defer_finish_recovery`（`fs/xfs/libxfs/xfs_defer.c:916`） |
| ext4 快速提交 | `fs/ext4/fast_commit.c` | 每个标签一个重放函数，如 `ext4_fc_replay_link`（`fs/ext4/fast_commit.c:1503`）、`ext4_fc_replay_unlink`（`fs/ext4/fast_commit.c:1405`） | 只有 ext4 一家注册回调（`journal->j_fc_replay_callback = ext4_fc_replay`，`fs/ext4/fast_commit.c:2296`） | `fs/ext4/fast_commit.c:2247-2279`（switch 与 `default`） |
| ntfs3 | `fs/ntfs3/fslog.c` | 一个大 switch：`do_action`（`fs/ntfs3/fslog.c:3057`）里 `switch (op)`，`default` 只 `WARN_ON(1)`（`fs/ntfs3/fslog.c:3221`）；每条记录带 `redo_op` 与 `undo_op`（`fs/ntfs3/fslog.c:72-73`） | 一家 | 重做 `do_action`（`fs/ntfs3/fslog.c:5003`）、撤销 `do_undo_action`（`fs/ntfs3/fslog.c:5109` 处再调 `do_action`） |
| dm-vdo | `drivers/md/dm-vdo/repair.c` | 日志记录 `struct recovery_journal_entry`（`drivers/md/dm-vdo/encodings.h:218`）里的操作码（`VDO_JOURNAL_DATA_INCREMENT`、`VDO_JOURNAL_BLOCK_MAP_DECREMENT` 等，`drivers/md/dm-vdo/encodings.h:302-305`） | 一家 | 非干净关机后由 `vdo_repair`（`drivers/md/dm-vdo/repair.c:1693`，调用点 `drivers/md/dm-vdo/dm-vdo-target.c:2213`）进入；块映射重放是「槽设成日志里的值」（`apply_journal_entries_to_page`，`drivers/md/dm-vdo/repair.c:993`） |
| nvdimm BTT | `drivers/nvdimm/btt.c` | 只有一种记录（lba、旧映射、新映射、序号），无分派 | 一家 | 先 `btt_flog_write`（`drivers/nvdimm/btt.c:1385` 的调用）再写映射；恢复在 `btt_freelist_init`（`drivers/nvdimm/btt.c:536`）里，仅当映射等于旧值才补写新值（`log_newmap`、`map_entry` 比较，`drivers/nvdimm/btt.c:590`） |

**六步对照**：XFS、ext4 快速提交、ntfs3 三家六步都有。dm-vdo 的完成靠各 slab 日志与块映射页落盘体现，回收函数是 `reap_recovery_journal`（`drivers/md/dm-vdo/recovery-journal.c:1506`），第 2、3 步没有逐条配对记录，算部分满足。BTT 没有显式的完成记录，是「映射已等于新值」的隐含判断，也算部分满足。所以严格意义上「走完六步」的是 3 家，「记操作、重启后据此补做」的是 5 家。

### 最小真实示例

`fs/xfs/xfs_log_recover.c:1829-1840`，按日志项类型查处理表。表里每个条目是一个 `struct xlog_recover_item_ops`，实现者写的是表里的内容，查找由引擎做：

```c
static const struct xlog_recover_item_ops *
xlog_find_item_ops(
	struct xlog_recover_item		*item)
{
	unsigned int				i;

	for (i = 0; i < ARRAY_SIZE(xlog_recover_item_ops); i++)
		if (ITEM_TYPE(item) == xlog_recover_item_ops[i]->item_type)
			return xlog_recover_item_ops[i];

	return NULL;
}
```

由构形决定的：按类型码查表（`ITEM_TYPE(item) == ...->item_type`）、查不到返回 `NULL` 由调用方处理。实现者填的是表里每一项的 `reorder`、`commit_pass2` 等回调。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「先记流水，再改余额」「先写发件箱，再发消息」 | 意图记录：一张持久表里的一行，带操作类型、参数、唯一编号、状态、第一次落盘时刻 |
| 「做完了要标记」 | 完成记录：与业务改动在同一个本地事务里写入，按编号和意图配对 |
| 「启动时把上次没处理完的接着处理」 | 启动恢复器：服务对外之前，扫描「有意图、无完成」的行 |
| 「每种操作各有补做办法」 | 操作类型枚举加一张重放函数表，表里每项一个扩展点集合 |
| 「补做失败或要撤销时怎么收拾」 | 取消函数：显式写，或显式声明「无需」 |
| 「已处理的流水保留 N 天」 | 日志回收策略：按完成记录清理，长期未完成的告警或续写 |
| 「外部系统收到重复请求要认得出来」 | 由意图编号派生的幂等键，随每个外部调用发出 |

### 落地草图

示意，不是定稿 API。

```java
IntentLog<Ctx> log = IntentLog.<Ctx>builder("转账")
    .store(JdbcIntentStore.of(dataSource, "intent_log"))        // 持久介质，意图与完成同库
    .operation(Op.DEBIT, OpHandler.<DebitArgs>of()
        .intent(args -> Intent.of(args.transferId(), args))      // 建意图记录
        .step((ctx, a) -> ctx.accounts().debit(a.from(), a.amount(), a.idemKey())) // 执行一步
        .done((ctx, a) -> Done.of(a.transferId()))               // 完成记录，与改动同事务
        .replay((ctx, a) -> ctx.accounts().debitIfAbsent(a.from(), a.amount(), a.idemKey())) // 必须可重复
        .cancel((ctx, a) -> ctx.accounts().releaseHold(a.transferId()))
        .dedupKeptForever())                                     // 账本按编号判重，记录不清
    .operation(Op.NOTIFY, OpHandler.<NotifyArgs>of()
        .intent(a -> Intent.of(a.messageId(), a))
        .step((ctx, a) -> ctx.mq().send(a.topic(), a.body(), a.idemKey()))
        .done((ctx, a) -> Done.of(a.messageId()))
        .replay((ctx, a) -> ctx.mq().send(a.topic(), a.body(), a.idemKey()))
        .cancelNothing()                                         // 显式声明无需撤销
        .dedupKeptFor(Duration.ofHours(24))                      // 对方记键多久
        .callTimeout(Duration.ofSeconds(10))
        .probe((ctx, a) -> ctx.mq().lookup(a.messageId())))      // 超龄时查证，代替重发
    .retention(Retention.keepDone(Duration.ofDays(7)).alertStale(Duration.ofHours(1)))  // 1 小时 + 10 秒 < 24 小时
    .build();                       // 缺重放函数、缺取消声明、未知操作类型：抛异常
log.recoverBeforeServing(ctx);      // 启动时，先扫日志、重放，再开放入口
log.run(Op.DEBIT, new DebitArgs(...), ctx);
```

### 定义构建期应检查的规则

- 每个操作类型必须同时给出建意图、执行、建完成、重放四个函数；缺一抛异常（R4）。
- 取消函数必须给出，或显式写「无需」（R4、第 2 节第 7 步）。
- 存储必须是持久的；意图表和完成记录必须和业务改动在同一个本地事务里，否则抛异常（R1、R2）。
- 每个会产生外部效果的执行函数必须声明用了幂等键，不声明视为定义错误（R5、R9）。
- 日志里读到未登记的操作类型：启动失败并报出类型名，不静默跳过（R4）。
- 必须声明回收策略和「长期未完成」的处理方式（R8）。
- 声明了用幂等键的操作（见上面「会产生外部效果」那条），必须同时声明对方去重保留期；不是「永久」的，还要给一次调用时限和查证办法（或显式写「转人工」），配了告警时限时要满足 `告警时限 + 一次调用时限 < 对方去重保留期`，否则抛异常（R9）。

### 典型场景

- 转账：先写一条流水意图，再改两个账户余额，做完记完成；机器在中间挂了，重启后恢复器把没有完成记录的流水按类型补做。
- 订单与发件箱：下单事务里同时写订单和一条「待发消息」；发完记完成。进程重启后把没发完的补发，消息带幂等键，对方重复收到也认得出。
- 跨库操作：A 库、B 库各改一部分，中间有一张步骤日志表；恢复时按日志里的操作类型，调用各自的补做或撤销函数。

## 6. 与其它构形的关系

- **MyLuncher**：责任链是一口气顺序走完。S33 可以把链上某一段的操作登记成意图，重启后只补这一段。
- **statemachine**：状态机的当前状态若要在重启后还在，需要持久化；S33 是把「迁移动作」本身记成日志，重启后重放没完成的动作。
- **pipeliner**：数据流里的 sink 若要保证重启后不丢，可以前面挂一层 S33，sink 的重放函数就是写出动作。
- **S08 可逆步骤梯**：S08 管进程还活着时中途失败，按相反顺序撤已做完的步骤，进度记在内存里。S33 管进程没了，进度来自持久日志。二者常一起用：S33 的取消函数可以直接调用 S08 的撤销链。判别办法：失败时调用方还在不在，在用 S08，不在用 S33。
- **S19 边界兑现**：S19 的规则 S19-R12 也引用了 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49`），那里讲的是「攒到边界再做」，是同一个结构在运行时的用法，不是崩溃恢复。S33 用的是这个结构里的 `recover_work`（`fs/xfs/libxfs/xfs_defer.h:62`），在重启后才被调用。S19 的「记一笔」若要在崩溃后保住，就要把这一笔写成 S33 的意图。
- **S11 校验后原子提交**：S11 靠「副本加一步切换」，崩了就丢副本，不需要日志。S33 适用于没法做成一步切换、必须分多步的情形。若能做成 S11，就别用 S33。
- **S34 待办标记与重做**：只登记「这里可能没做完」，重启后不分类型统一重做。S33 记得更细，每种操作各有重放办法。内核里孤儿清单属 S34 一类。
- **S35 期望状态对账**：S35 不记过程，S33 记过程。S33 的日志坏了没法恢复，S35 只要期望还在就能对回来。
- **S53 进度位点续做**：S33 每件事记一条，整串同类的活只记一个位置的用 [S53 进度位点续做](S53-progress-cursor-resume.md)。
- **S54 幂等受理**：S33 作为发起方带的幂等键，配的是对方的 [S54 幂等受理](S54-idempotent-receipt.md)。

## 7. 给 coding agent 的约束

**选型判据**：操作分多步、跨事务或跨系统，进程在中途消失后必须能接着做完或撤干净，并且不同类型的操作恢复办法不同；而且能在动手之前就把「要做什么」整理成一条可落盘的记录。

**硬规则**

1. 意图必须先于改动落盘，并且确认落盘（返回成功）之后才执行。检查：执行函数的入口只接收「已持久化的意图」对象。
2. 完成记录与业务改动写在同一个本地事务里；跨系统的改动用幂等键兜底。检查：构建时要求存储与业务数据同库，或声明幂等键。
3. 每个操作类型必须登记建意图、执行、建完成、重放、取消五个函数，缺一在 `build()` 抛异常；取消可以显式写「无需」。
4. 重放函数必须可重复执行；内核里没有机器检查，业务系统里必须补测试（见验收办法）。
5. 启动时恢复器必须在对外服务之前完成；恢复未完成时入口返回「未就绪」。超龄意图按硬规则 9 记了「待人工」的，算处理过了。
6. 日志里出现未登记的类型，启动失败，不静默跳过。
7. 恢复中重放产生的新操作，要登记到引擎的捕获队列，不得在重放函数里直接递归执行（R6）。
8. 日志要有回收策略；长期未完成的意图要告警或续写。
9. 每次调重放函数之前，引擎先判 `意图年龄 + 一次调用时限 < 对方去重保留期`；不成立就不直接重放、不撤销，先查证或转人工；「待人工」没落盘或告警没发出去，仍算恢复未完成；人处理完之前，同一业务编号的新请求不受理（R9）。

**验收办法**

- 在「意图已写、改动未做」「改动已做、完成未写」「完成已写」三个点分别杀进程，重启后各验证一次：前两种最终只生效一次，第三种不再重放。
- 对同一条意图连续调用两次重放函数，断言结果与外部调用次数与一次相同。
- 在重放中途再杀进程，重启后断言能继续并只生效一次。
- 往日志里放一条未登记类型的记录，断言启动失败并报出类型名。
- 用空日志启动，断言直接对外服务。
- 保留期 24 小时、调用时限 10 秒：放一条 25 小时前落盘的意图后启动，断言没有调重放和取消、走了查证或转人工、服务照常就绪；换成 23 小时前的，断言正常重放。
- 让 25 小时前那条查证不清、告警通道报错，启动后断言仍是「未就绪」；通道恢复后再启动，断言就绪、同一业务编号的新请求被拒。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **「每种类型一个处理函数」只有 XFS 一家**：XFS 的 `xlog_recover_item_ops[]`（`fs/xfs/xfs_log_recover.c:1803`）和 `struct xfs_defer_op_type` 是真正的按类型分派表。ext4 快速提交与 ntfs3 用 switch，dm-vdo 按操作码，BTT 只有一种记录。笔记里还有 gfs2 也有类型表（`gfs2_log_ops`），但那是「改后的块」一类（第（乙）类），本卡只写第（甲）类，没有把它算进第 4 节。
- **「重放必须幂等」只有 ext4 快速提交写成了注释**（`idempotent`，`fs/ext4/fast_commit.c:108`）。XFS 在 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49`）附近没有读到这样的契约，与 S19-R12 的核对一致。所以 R5 在内核里是行为上成立、文字上缺失；业务系统里这条要靠测试兜底。
- **第（乙）类「改过的数据块先写进日志」**（jbd2、gfs2、md raid5-cache、dm-integrity；逻辑日志 btrfs tree-log、f2fs、ubifs）记的是改后的内容，恢复动作只有「原样写回」，没有「每种记录一个重放函数」。本卡只把它们当作对比，没有放进第 4 节。其中 jbd2 的 commit 块（`fs/jbd2/recovery.c:758` 的 `JBD2_COMMIT_BLOCK`）是完成记录的另一种写法。
- **笔记与源码对照**：ext4 `default` 分支返回 `-ECANCELED` 在 `fs/ext4/fast_commit.c:2279`，笔记未给行号，已回源补上；笔记里 XFS 的 `xlog_recover_item_ops[]` 共 23 项没有重新数，本卡不写这个数。
- **ntfs3 的「完成」配对**：`CommitTransaction` 把事务状态置为 `TransactionCommitted`（`fs/ntfs3/fslog.c:4658-4660`），恢复结束后是否写检查点没有读到。
- **dm-vdo、BTT 只算部分满足**：见第 4 节「六步对照」。没有读 dm-vdo 的 slab 日志细节。
- **gfs2 的恢复由幸存节点代做**（笔记 7）。这是内核里唯一一家「别人替我恢复」，本卡没有展开。
- **S34 的内核实例**（ext4、btrfs、f2fs、ubifs 的孤儿清单，XFS 未链接 inode 链）不在本卡。
- 业务侧的 `IntentLog` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
- **2026-12-28 补了参数之间的约束**：原来只要求外部调用带幂等键，没提对方把键记多久，也没限制意图多老还能自动重放：键记 24 小时、周五 20:00 落盘并扣款成功、周一 09:00 重启（61 小时），重放会再扣一次，告警时限（1 小时）就算响了也没有规则拦住重放。加了 `意图年龄 + 一次调用时限 < 对方去重保留期`（不成立就查证或转人工）和 `告警时限 + 一次调用时限 < 对方去重保留期`（`build()` 查）。同步改了扩展点表（加四行）、第 2 节、R9、第 5 节构建期规则与草图、新增硬规则 9、验收办法。全部是迁移新增：内核的重放对象是自己盘上的数据，没有「对方忘了键」这回事。扫描报告建议一并改的 R5、硬规则 4 和 8 没动，约束集中写在 R9 和硬规则 9。独立核对（另一位重算了式子和反例）：查出 7 处，其中 4 处是错，已改。
- **2026-12-28 查重回写**：扩展点表「对方去重保留期」加一句，对方按 S54 受理的，填法照 S54 第 6 节。
