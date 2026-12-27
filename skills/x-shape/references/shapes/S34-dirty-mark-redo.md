<!-- 由 tools/build_skill.py 从 shapes/S34-dirty-mark-redo.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S34-dirty-mark-redo.md -->

# S34 待办标记与重做（Dirty Mark and Redo）

> **一句话**：不记每一步做了什么，只在动手前登记一个标记：「这个对象（或这块区域）可能没做完」，做完再划掉；重启后把还留着的标记统一重做一遍，不管当时做到了哪一步。
> **属于**：[X15 恢复与对账](X15-recovery-and-reconcile.md)｜**填补的空白**：—（与 S33 相邻：S33 记下每个操作、回来按类型重放；这里只记「哪里可能不一致」，回来用同一种办法重做）｜**证据**：7 个独立子系统（ext4、btrfs、f2fs、ubifs、XFS、md、dm），置信度 高
> **来源笔记**：2026-12-16 补勘：C01 补勘笔记第（丙）种（只记哪里可能不一致）；候选 C01 小节的补勘摘要

## 1. 什么时候用

- 业务文档写「订单或支付单先置成『处理中』，定时任务把卡在处理中太久的单子扫出来，统一去对方系统查证，补做或关闭」。
- 写「文件上传到一半，进程重启了，要把没传完的临时文件清掉」，并且清理只看文件现在的样子，不关心上传到了第几块。
- 写「改动前先打上『待同步』标记，同步完成再取消；出了问题就把所有带标记的全量重推一遍」。
- 写「服务发布或宕机之后，要有一个启动自检：把上次没收尾的东西收干净，再对外服务」。
- 写「收尾动作可以重复做多次，做到一半再挂也没关系」。
- 写「不需要知道上次做了什么，只需要知道哪些东西上次可能没做完」。

**不适用的情况，以及容易混淆的构形**

- 每一步做了什么都要留底，回来要按步骤类型分别接着做或分别撤销：用 **S33 意图日志与重放**。区别在记多少：S33 记操作本身，回来按类型分派；S34 只记地点，回来做同一件事。
- 连标记都不想记，只保存「应该是什么样」，回来拿期望和现状比较、差多少补多少：用 **S35 期望状态对账**。S34 仍然要在动手前先写下一个标记，没有标记就不知道该重做哪里。
- 只是进程还活着时，给一个事件打个位、让另一个线程统一处理：用 **S21 事件位与单消费者**。S34 的标记必须落在重启后还在的地方。
- 进程活着时，一个资源申请了就要成对释放：用 **S09 作用域资源**。S34 管的是进程没了、没人来释放之后的善后。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 动手前先把标记落盘：一个对象挂进清单，或一块区域在位图里置位。标记不带「做到哪一步」。
2. 做事。
3. 做完清标记。可以攒一批再清，可以延后，只要保证「清」发生在「做完」之后。
4. 重启时，先于正常服务，扫描剩下的标记。
5. 对每个标记做同一种重做：清理掉，或者把那一块重新同步。重做只看对象现在的样子，不看当时做到了哪一步。
6. 重做可以重复执行；重做途中再崩，下次启动重新来一遍。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 标记粒度 | 标记指向一个对象，还是一块区域 | 是 | 无缺省 | 定义阶段决定，影响第 1、4 步 |
| 标记存放处 | 标记落在哪里（清单、位图、日志） | 是 | 无缺省 | 固定流程第 1、3、4 步 |
| 重做函数 | 对一个标记做清理，或重新同步 | 是 | 无缺省 | 固定流程第 5 步；必须可重复执行 |
| 清标记时机 | 做完立刻清，还是攒一批、延后清 | 否 | 做完立刻清 | 固定流程第 3 步 |
| 重做失败的处理 | 某个标记重做失败：停下，还是跳过留给下次 | 否 | 保留标记，下次再来 | 固定流程第 5 步 |

### 设计旋钮

- **标记粒度**：一个 inode（ext4、btrfs、f2fs、ubifs 的孤儿清单），一条 inode 链上的节点（XFS 的 unlinked 链），一块数据区域（md 的位图、dm 的脏区日志）。区域越大，标记越省，重做越贵。
- **标记存在哪里**：ext4 把孤儿链在超级块上并在日志句柄内登记（`ext4_orphan_add`，`fs/ext4/orphan.c:101`）；btrfs 在事务里插一条孤儿项（`btrfs_orphan_add`，`fs/btrfs/inode.c:3684`）；f2fs 先放内存表，检查点时才落盘（`f2fs_add_orphan_inode`，`fs/f2fs/checkpoint.c:873`；落盘函数 `write_orphan_inodes`，`fs/f2fs/checkpoint.c:982`）；md 与 dm 写在位图或脏区日志里。
- **什么时候清**：ext4、btrfs 做完就在事务里删（`ext4_orphan_del`，`fs/ext4/orphan.c:225`；`btrfs_orphan_del`，`fs/btrfs/inode.c:3702`）；md 由后台任务延后清位（`bitmap_ops->daemon_work`，`drivers/md/md.c:10192`）；dm 的脏区先挂到「干净」链表，再由 `dm_rh_update_states` 成批 `clear_region` 并 `flush`（`drivers/md/dm-region-hash.c:498`、`:502`）。
- **重做是什么**：清理（删文件、释放 inode，ext4、btrfs、f2fs、ubifs、XFS），或重新同步（md、dm 把脏区重新拷一遍）。
- **重做怎么判断**：f2fs 清 `nlink` 后直接 `iput`（`recover_orphan_inode`，`fs/f2fs/checkpoint.c:886`）；ext4 看 `i_nlink` 还在不在，在就截断，不在就删除（`ext4_process_orphan`，`fs/ext4/orphan.c:321`）。后一种仍然只看对象现状，不看当时做到哪步。
- **谁来重做**：数据的所有者在下次挂载或启动时自己做。没有外面的调度器。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X15-recovery-and-reconcile.md](https://github.com/amwtke/x-shape/blob/master/formal/X15-recovery-and-reconcile.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 重做（发外部请求）函数必须能被重复调用 | 写扩展点的人要守 |
| 恢复时查证优先于直接重发，或渠道自己去重，两者占一条即可 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 标记在动手之前落盘；登记不上，动作就不开始 | ubifs 创建孤儿时 `ubifs_add_orphan` 失败就 `goto out_iput`（`fs/ubifs/dir.c:173-175`）；f2fs 先 `f2fs_acquire_orphan_inode` 预留名额，满了返回 `-ENOSPC`（`fs/f2fs/checkpoint.c:842`、`:855`） | 返回值；f2fs 的 `f2fs_bug_on(sbi, im->ino_num == 0)`（`fs/f2fs/checkpoint.c:868`）拦退还多了；先登记后动手的次序「仅约定」 |
| R2 | 清标记晚于做完；拿不准是否做完就当没做完 | `dm_rh_dec` 在写失败过的区域上不挂「干净」链表（`reg->state = DM_RH_NOSYNC`，`drivers/md/dm-region-hash.c:571`）；`rh->flush_failure` 置位后一律按未完成处理 | 状态字段与链表；ext4、btrfs 的「做完再删」「仅约定」 |
| R3 | 重启时，在正常服务之前扫描标记 | ext4 挂载时调 `ext4_orphan_cleanup`（`fs/ext4/super.c:5693`）；f2fs 在前滚恢复之前调 `f2fs_recover_orphan_inodes`（`fs/f2fs/super.c:5224`）；XFS 日志恢复结束时调 `xlog_recover_process_iunlinks`（`fs/xfs/xfs_log_recover.c:3541`）；md 启动时 `bitmap_ops->load`（`drivers/md/md.c:6703`） | 仅约定（调用点的位置） |
| R4 | 对每个标记做同一种重做，不按标记类型分派 | md 所有脏区都交给 `pers->sync_request`（`drivers/md/md.c:9699`）；ubifs 孤儿一律 `kill_orphans`（`fs/ubifs/orphan.c:645`）；XFS 按「AG、桶、inode」逐个走同一个函数（`xlog_recover_iunlink_ag`，`fs/xfs/xfs_log_recover.c:2803`） | 仅约定；没有类型表，所以也没有「漏一种类型」的问题 |
| R5 | 重做可重复；只有全部重做完，才清掉标记的总开关 | f2fs 循环处理完所有孤儿后才 `clear_ckpt_flags(sbi, CP_ORPHAN_PRESENT_FLAG)`（`fs/f2fs/checkpoint.c:975`）；`xlog_recover_process_iunlinks`（`fs/xfs/xfs_log_recover.c:2850`）前的注释要求释放与摘链原子；`ext4_orphan_cleanup`（`fs/ext4/orphan.c:378`）前的注释说，重做时把每个 inode 重新链上，防重做途中再崩 | 仅约定；崩溃注入测试才能查出来 |
| R6 | 重做只看对象现在的样子，不读标记里「当时做到了哪」 | ext4 看 `i_nlink` 决定截断还是删除（`fs/ext4/orphan.c:329`）；XFS 重做前断言 `i_nlink == 0`（`fs/xfs/xfs_log_recover.c:2739`） | XFS 的 `ASSERT`；其余「仅约定」 |
| R7 | 标记的范围必须盖住所有可能不一致的地方（迁移新增） | md 在登记前先用 `bitmap_sector` 把写的范围调整成位图的粒度（`mddev->pers->bitmap_sector`，`drivers/md/md.c:9200`） | 迁移新增：内核里是各家实现的细节，业务里要在定义里写明标记覆盖什么 |
| R8 | 标记里不放业务数据，只放能找到对象的键（迁移新增） | ext4 的孤儿链只放 inode 号，f2fs 的孤儿块只放 `orphan_blk->ino[j]`（`fs/f2fs/checkpoint.c:964`） | 迁移新增：业务系统里标记常被偷偷加字段，加了就滑向 S33 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S34-dirty-mark-redo.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S34-dirty-mark-redo.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| ext4 孤儿链 | `fs/ext4/orphan.c` | 登记 `ext4_orphan_add`，摘除 `ext4_orphan_del`，重做 `ext4_process_orphan` | 笔记未给计数 | `ext4_orphan_add`（`fs/ext4/orphan.c:101`）、`ext4_orphan_del`（`:225`）、`ext4_orphan_cleanup`（`:378`） |
| btrfs 孤儿项 | `fs/btrfs/inode.c:3684-3712` | `btrfs_orphan_add`、`btrfs_orphan_del`，挂载时对每个子卷 `btrfs_orphan_cleanup` | 挂载入口 `fs/btrfs/disk-io.c:3033` 与 `:3119` 等多处调用，未逐个核对 | `fs/btrfs/inode.c:3684`、`:3712` |
| f2fs 孤儿 | `fs/f2fs/checkpoint.c:842-975` | 内存表 `f2fs_add_orphan_inode`，检查点时落盘，挂载时 `f2fs_recover_orphan_inodes` | 笔记未给计数 | `fs/f2fs/checkpoint.c:873`、`:931` |
| ubifs 孤儿 | `fs/ubifs/orphan.c` | `ubifs_add_orphan`、`ubifs_delete_orphan`，挂载时 `ubifs_mount_orphans` 里非干净卸载才 `kill_orphans` | `ubifs_add_orphan` 在 `fs/ubifs/dir.c`、`fs/ubifs/journal.c` 共 3 个调用点（本次只读到这几处，未跑全量 `rg`） | `fs/ubifs/orphan.c:53`、`:707-720` |
| XFS 未链接链 | `fs/xfs/xfs_log_recover.c:2721-2860` | AGI 里的链表，日志恢复后 `xlog_recover_process_iunlinks` 逐桶重做 | 笔记未给计数；加入链表的一侧只看到调用 `xfs_iunlink`（`fs/xfs/xfs_inode.c:843`），未读函数体 | `fs/xfs/xfs_log_recover.c:2850`、`:3541` |
| md 写意图位图 | `md_bitmap_start`（`drivers/md/md.c:9193`）、`struct bitmap_operations`（`drivers/md/md-bitmap.h:83`） | `bitmap_ops` 的 `start_write`、`end_write`、`load`、`skip_sync_blocks`；各 RAID 级别写 `sync_request` | 位图有两套实现，细节未逐行核对 | `drivers/md/md.c:9193`（`md_bitmap_start`）、`:9699`（`sync_request`） |
| dm 脏区日志 | `drivers/md/dm-region-hash.c`、`struct dm_dirty_log_type`（`include/linux/dm-dirty-log.h:29`） | 日志后端的 `mark_region`、`clear_region`、`get_resync_work` | 后端 core、disk、userspace 三种，未读各自实现 | `drivers/md/dm-region-hash.c:521`、`:498` |

md 与 dm 按维护者分开算两家；四个文件系统的孤儿清单各算一家，XFS 另算一家。独立子系统一共 7 个。每家都先登记、后清除、重启后统一扫描，七家都走完固定流程的第 1、3、4、5 步；第 6 步（重做可重复）只有 f2fs、ext4、XFS、md、dm 在源码里能直接看到依据，btrfs 与 ubifs 本次没读到。

### 最小真实示例

`drivers/md/dm-region-hash.c:516-521`（`mark_region` 在 `:521`），写入下发之前，把还「干净」的区域改成「脏」并通知日志后端落标记：

```c
	if (reg->state == DM_RH_CLEAN) {
		reg->state = DM_RH_DIRTY;
		list_del_init(&reg->list);	/* take off the clean list */
		spin_unlock_irq(&rh->region_lock);

		rh->log->type->mark_region(rh->log, reg->key);
	} else
```

由构形决定的：只有第一次变脏才登记（已经脏的区域不再写日志）、登记走后端的 `mark_region` 扩展点。业务只实现后端怎么存标记。清标记在别处，且是成批的（`dm_rh_update_states`）。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「处理中」状态、「待同步」标记、上传临时文件清单 | 标记存放处：一张表或一个清单，每行只有对象键和登记时间 |
| 「开始处理前先置成处理中」 | 框架在动手前调用 `mark(key)`，业务不直接写标记 |
| 「处理完成，状态改成已完成」 | 框架调用 `clear(key)`，可以批量、可以延后 |
| 「定时任务扫出卡住的单子」「服务启动自检」 | 框架的扫描入口 `recoverAll()`，在对外服务之前跑一次，也可定时跑 |
| 「查证、补做或关闭」「清理临时文件」「全量重推」 | 重做函数 `Redo.run(key)`，只看对象当前状态，必须可重复 |
| 「超过多久算卡住」 | 标记的最短年龄常量，避免把正在处理的当成卡住的 |

### 落地草图

示意，不是定稿 API。

```java
DirtyMarkRedo<PayCtx> payRecovery = DirtyMarkRedo.<PayCtx>builder("支付单补偿")
    .granularity(Granularity.OBJECT)                          // 标记粒度：一个对象
    .store(MarkStore.table("pay_pending"))                    // 标记存放处，与业务数据同库
    .minAge(Duration.ofMinutes(10))                           // 太新的标记不碰
    .redo((ctx, key) -> {                                     // 重做函数：只看现状
        PayOrder o = ctx.repo().load(key);
        return switch (ctx.gateway().query(o.channelNo())) {  // 向对方查证
            case PAID   -> ctx.repo().markPaid(o);            // 可重复
            case UNPAID -> ctx.repo().close(o);               // 可重复
            case UNKNOWN -> Redo.LATER;                       // 保留标记，下次再来
        };
    })
    .onRedoFailure(RedoFailure.KEEP_MARK)                     // 失败就留着
    .build();                                                 // 缺 store 或 redo 则抛异常
payRecovery.guard(new PayCtx(orderNo), () -> pay(orderNo));   // 先 mark，再做，再 clear
payRecovery.recoverAll();                                     // 启动时、定时都可调
```

### 定义构建期应检查的规则

- 必须同时给出标记粒度、标记存放处、重做函数；缺一抛异常（R1、R4）。
- 标记存放处必须声明为持久的；声明为纯内存的，`build()` 失败（R3）。
- 重做函数的返回值必须是「完成」「保留标记」「放弃并告警」三选一，别的结果不认（R5）。
- 标记结构只允许对象键和登记时间两个字段；多出字段抛异常（R8）。
- 必须声明标记的最短年龄或「启动时才扫」，二选一（R2：避免和还在做的动作抢）。
- 声明了「批量清除」时，必须同时给出清除前的确认步骤（R2）。

### 典型场景

- 支付单、订单的「处理中」状态加定时补偿：每次扫出卡住的单子，统一向对方查证，已付补成已付，未付关闭，查不到留着下次。
- 大文件分片上传：开始上传时登记临时目录，合并完成后划掉；重启后清单里剩下的目录统一删掉，不管传到了第几片。
- 数据同步：改一行就给该行打「待同步」，同步成功清掉；出问题时把所有带标记的整批重推，目标端按键覆盖，推多少遍都一样。

## 6. 与其它构形的关系

- **S33 意图日志与重放**：S33 记下每个操作，回来按类型分别接着做；S34 只记哪里可能没做完，回来用同一种办法重做。判别办法：回来以后需要知道「当时要做什么」，用 S33；只需要知道「哪个对象要看一眼」，用 S34。内核里的做法常常两种并存，XFS 既有按类型重放的意图日志，也有这里的 unlinked 链。如果标记里开始有操作类型、旧值新值，就已经滑向 S33。
- **S35 期望状态对账**：S35 连标记都不记，永远拿期望和现状比；S34 先要有标记，才知道重做哪里。标记的好处是不用全量扫描，代价是动手前多一次写。
- **S21 事件位与单消费者**：也是「置位，之后统一处理」，但位在内存里，只为同一进程里的另一个线程；进程没了位就没了。S34 的标记必须在重启后还在。
- **S09 作用域资源**：进程还活着时，一个资源取了就成对释放。S34 管进程没了、没人来释放之后的善后。常见组合：S09 管正常路径，S34 管崩溃路径，二者的「释放」和「重做」可以是同一个函数。
- **S08 可逆步骤梯**：S08 在进程活着时逐步撤销；S34 不撤销，整体清理或重新同步。
- **S19 边界兑现**：S19 把外部效果推迟到边界；S34 常与它一起，标记就是「边界之前尚未兑现」的凭据。
- **MyLuncher**：责任链一路走完，不回头；崩溃后从头重走整条链并不安全，S34 的重做函数可以作为链外的收尾。
- **statemachine**：状态机里的「处理中」状态本身可以当标记，定时补偿是扫描「处理中」且超龄的实例，再统一重做。
- **pipeliner**：流水线的 sink 若是幂等的，就满足重做可重复。

## 7. 给 coding agent 的约束

**选型判据**：一件事做到一半进程可能没了；回来以后不需要知道当时做到了哪一步，只要把「可能没做完」的对象清理掉或重新同步一遍，结果就对；重做可以安全地重复。

**硬规则**

1. 标记必须在动手前落到重启后还在的地方，禁止只放内存。检查：`build()` 时校验存放处声明为持久。
2. 动手前登记失败，动作不得开始。检查：`guard` 里登记失败直接抛出，单元测试覆盖。
3. 清标记只能发生在做完之后；拿不准是否做完时保留标记。检查：测试在「做完」和「清标记」之间注入崩溃，断言重启后重做会运行。
4. 重做函数只读对象当前状态，不读标记里的其它内容；标记里只有对象键和登记时间。
5. 重做函数必须可重复；对同一个标记连续调用两次，结果一样。检查：验收测试。
6. 启动自检必须先于正常服务运行；定时扫描时只处理超过最短年龄的标记，避免误伤正在做的动作。
7. 不得按标记类型分派不同的重做逻辑；需要分派就改用 S33。

**验收办法**

- 在动手前、做事中、清标记前三个点分别注入崩溃，重启后断言对象的最终状态一致。
- 在重做途中注入崩溃，再重启一次，断言结果与只重做一次相同。
- 手工塞入一个其实已经做完的标记，断言重做不改变结果（标记是保守的，多登记不应出错）。
- 对重做函数重复调用两次，断言结果一致。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不一致或只部分成立**：笔记（候选 C01 的补勘摘要）把「重做」概括为「同一种动作，不区分当时做到哪一步」。源码里 ext4 和 btrfs 的重做仍要看对象现状再选截断或删除（`ext4_process_orphan`，`fs/ext4/orphan.c:321`，按 `i_nlink` 分两个分支），所以准确的说法是「不看当时做到哪步，只看对象现在是什么样」，已按此写第 2 节第 5 步和 R6。
- 第 1 步「标记落盘」也不是处处即时：f2fs 的孤儿先进内存表，到检查点才写盘（`write_orphan_inodes`，`fs/f2fs/checkpoint.c:982`）；两次检查点之间崩溃，该标记和同期的改动一起丢掉，由前滚恢复接手。这说明标记的落盘时机必须与「动作本身何时落盘」对齐，已写进设计旋钮，但没有细读 f2fs 前滚路径。
- 第 6 步「重做可重复」：ext4 的注释把重做途中再崩写进了设计，f2fs 靠最后一步清总标志；btrfs 与 ubifs 本次没有读到重放两次的行为，ubifs 只读了入口 `ubifs_mount_orphans`。XFS 的 unlinked 链加入处（`xfs_iunlink`，`fs/xfs/xfs_inode.c:843`）只看到调用点，没读函数体。
- 没读 md 的两套位图后端（`md-bitmap.c`、`md-llbitmap.c`）的细节，也没读 dm 的 core、disk、userspace 三种日志后端；md 的「延后清位」只看到 `daemon_work` 的调用点（`drivers/md/md.c:10192`）。
- 「重做必须可重复」没有机器检查，只能靠崩溃注入测试；内核里只有 XFS 的 `ASSERT(VFS_I(ip)->i_nlink == 0)`（`fs/xfs/xfs_log_recover.c:2739`）和 ext4 的 `WARN_ON_ONCE`（`fs/ext4/orphan.c:112`）拦登记一侧的错用。
- 业务侧的 `DirtyMarkRedo` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
