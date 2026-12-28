# S55 协作式停止：源码走读

> 规格卡：[S55 协作式停止](../S55-cooperative-stop.md)｜源码：Linux 7.0｜实例：md 阵列的重同步，一件要跑几小时的盘间同步，中途被叫停，记下做到哪，以后接着做
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

要停下一件正在做的长事：停止方只留一个「请停」的记号，干活的在安全点自己看，看到就收尾、记下停在哪、报告已停；到时限还没停再升级。

- **生活里**：体育老师吹哨叫停：跑着的人跑完这一圈回到起点线才停，记下跑了几圈；吹了哨还不停的再点名。
- **业务里**：运营叫停正在跑的批量代发；取消进行中的大表导出；发布前让后台任务在批次之间停下；撤单时停掉在途的预占，但退款照做。
- **属于**：[X10 发布与下线](../X10-publish-and-retire.md)，建好了才露面；下线先摘牌、等用完、再拆。同一个构形下的其它变体：[S15 两段式生命周期](../S15-two-phase-lifecycle.md)、[S16 关闸排空](../S16-gate-and-drain.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
md 是内核里的软件 RAID。阵列异常关机后，要把几块盘上的数据重新对齐，这叫重同步。它由一个专门的同步线程一段一段地做，主函数是 `md_do_sync`。管理员让它停、或者阵列要下线时，没有人去强杀这个线程：停止方置一个 `MD_RECOVERY_INTR` 位，线程自己在循环里看到，收尾，记下位置，退出。下面按卡上的流程顺着看一遍。

## 1. 框架这边：固定的流程

先是登记。守护逻辑决定要开一轮同步时，先置「在跑」位，再清掉上一轮留下的「请停」和「做完」两个位。清位发生在新一轮开头，所以本轮之内没有人撤记号。
<!-- src: drivers/md/md.c:10289-10295 -->
```c
set_bit(MD_RECOVERY_RUNNING, &mddev->recovery);
spin_unlock(&mddev->lock);
/* Clear some bits that don't mean anything, but
 * might be left set
 */
clear_bit(MD_RECOVERY_INTR, &mddev->recovery);
clear_bit(MD_RECOVERY_DONE, &mddev->recovery);
```
停止方是 `stop_sync_thread`。它只做两件事：置位，叫醒。同步进度它一个字都不改。叫醒用的是直接唤醒同步线程，注释说线程可能正卡在一次再也等不到的元数据更新上。
<!-- src: drivers/md/md.c:5168-5175 -->
```c
set_bit(MD_RECOVERY_INTR, &mddev->recovery);
/*
 * Thread might be blocked waiting for metadata update which will now
 * never happen
 */
md_wakeup_thread_directly(&mddev->sync_thread);
if (work_pending(&mddev->sync_work))
	flush_work(&mddev->sync_work);
```
线程一进 `md_do_sync` 先看记号。开跑前就被叫停的，直接跳到收尾标签，一个扇区都不做。
<!-- src: drivers/md/md.c:9511-9512 -->
```c
if (test_bit(MD_RECOVERY_INTR, &mddev->recovery))
	goto skip;
```
主循环里，每做一段之前查一次。用户可以用 `resync_max` 让同步停在某个位置上等，这个等可能无限长，所以唤醒条件里带着记号（R2）。
<!-- src: drivers/md/md.c:9677-9691 -->
```c
while (j >= mddev->resync_max &&
       !test_bit(MD_RECOVERY_INTR, &mddev->recovery)) {
	/* As this condition is controlled by user-space,
	 * we can block indefinitely, so use '_interruptible'
	 * to avoid triggering warnings.
	 */
	flush_signals(current); /* just in case */
	wait_event_interruptible(mddev->recovery_wait,
				 mddev->resync_max > j
				 || test_bit(MD_RECOVERY_INTR,
					     &mddev->recovery));
}

if (test_bit(MD_RECOVERY_INTR, &mddev->recovery))
	break;
```
发出一段读写之后、统计速度之后，还各有一处同样的检查（`drivers/md/md.c:9711`、`:9744`）。限速用的是定长的 `msleep(500)`（`:9763`），记号叫不短它，靠它本身够短。

跳出循环以后是收尾。先等已经发出去的读写全部回来，再把「做到哪」定下来，然后最后调一次 `sync_request` 告诉阵列级别这一轮结束了。这几行不看记号，停了也照走。
<!-- src: drivers/md/md.c:9784-9795 -->
```c
wait_event(mddev->recovery_wait, !atomic_read(&mddev->recovery_active));

if (!test_bit(MD_RECOVERY_RESHAPE, &mddev->recovery) &&
    mddev->curr_resync >= MD_RESYNC_ACTIVE) {
	/* All sync IO completes after recovery_active becomes 0 */
	mddev->curr_resync_completed = mddev->curr_resync;
	sysfs_notify_dirent_safe(mddev->sysfs_completed);
}
mddev->pers->sync_request(mddev, max_sectors, max_sectors, &skipped);

if (mddev->curr_resync > MD_RESYNC_ACTIVE)
	md_finish_sync(mddev, action);
```
记进度在 `md_finish_sync`。没被打断，位置推到「全部做完」；被打断，保留当前位置。停和做完同时到时，只要记号置着就按停算（R13）。
<!-- src: drivers/md/md.c:9448-9452 -->
```c
case ACTION_RESYNC:
case ACTION_REPAIR:
	if (!test_bit(MD_RECOVERY_INTR, &mddev->recovery))
		mddev->curr_resync = MaxSector;
	mddev->resync_offset = mddev->curr_resync;
```
最后停止方等退出。它等的是「在跑」位被清掉。清这个位的是 `md_reap_sync_thread`，它先对同步线程调 `kthread_stop` 等线程真正退出（`md_unregister_thread`，`drivers/md/md.c:8577`），写超级块，然后才清位。
<!-- src: drivers/md/md.c:5177-5180 -->
```c
wait_event(resync_wait,
	   !test_bit(MD_RECOVERY_RUNNING, &mddev->recovery) ||
	   (!test_bit(MD_RECOVERY_FROZEN, &mddev->recovery) &&
	    sync_seq != atomic_read(&mddev->sync_seq)));
```
读法：
- 第二个条件是轮次号。没有冻结时，旧的一轮退出后可能马上起了新的一轮，`sync_seq` 变了就说明要停的那一轮已经结束。
- 这个 `wait_event` 没有时限，也列不出谁没停。卡上第 8 步的时限和升级，这里没有。

下一轮从哪接：没有位图的重同步，起点就是记下的 `resync_offset`。
<!-- src: drivers/md/md.c:9382-9385 -->
```c
case ACTION_RESYNC:
	if (!mddev->bitmap)
		return mddev->resync_offset;
	return 0;
```
有位图时从 0 开始走，靠位图跳过不用做的段（`skip_sync_blocks`，`drivers/md/md.c:9693`）。跨重启能不能接上，还要看超级块：只有阵列处于 `in_sync` 时才写实际位置，否则写 0（带日志盘的写 `MaxSector`，`drivers/md/md.c:2201-2206`）。

## 2. 业务这边：一个实现者写了什么
循环、记号、进度都在 md 核心里。阵列级别要填的是「这一段怎么做」，也就是 `sync_request`。RAID1 的实现开头要先抢一道屏障，好和正常读写错开。这里可能等很久，所以它的等待条件里也带着记号。
<!-- src: drivers/md/raid1.c:999-1010 -->
```c
wait_event_lock_irq(conf->wait_barrier,
		    (!conf->array_frozen &&
		     !atomic_read(&conf->nr_pending[idx]) &&
		     atomic_read(&conf->barrier[idx]) < RESYNC_DEPTH) ||
			test_bit(MD_RECOVERY_INTR, &conf->mddev->recovery),
		    conf->resync_lock);

if (test_bit(MD_RECOVERY_INTR, &conf->mddev->recovery)) {
	atomic_dec(&conf->barrier[idx]);
	spin_unlock_irq(&conf->resync_lock);
	wake_up(&conf->wait_barrier);
	return -EINTR;
```
读法：
- 被叫停时先把刚占的屏障计数还回去，再返回。单元还没开始就整块放弃。
- `raid1_sync_request` 见到这个返回值就返回 0（`drivers/md/raid1.c:2841`），核心看到 0 个扇区便跳出循环（`drivers/md/md.c:9701`）。
- 每段读写做完，实现者调 `md_done_sync` 报账，在途计数减下来（`drivers/md/md.c:9079`）。收尾时等的就是它归零。

## 3. 检查：写错了谁来拦
基本没有机器来拦。新写一个阵列级别，`sync_request` 里睡下去不看记号，编译和运行都不会报错，停止方就一直等着。
- 看记号（R3）：只靠约定。核心的几处检查夹在两次 `sync_request` 之间，管不到它内部。
- 叫醒（R2）：停止方代做一次直接唤醒。唤醒以后条件里没写记号的等待会接着睡，这一点只靠约定。
- 进度不超过实际完成（R10）：周期性推进 `curr_resync_completed` 前先等在途归零（`drivers/md/md.c:9667`），也只是代码顺序，没有断言。
- 「停下」和「别再起」分开（R12）：这个倒是有专门的位。`md_frozen_sync_thread` 先置 `MD_RECOVERY_FROZEN` 再停（`drivers/md/md.c:5199`），置着就不起新一轮（`:10298`）；`md_idle_sync_thread` 只停这一轮（`:5190`）。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 第 1 步：登记、开工前看记号 | `drivers/md/md.c:10289` 置在跑位，`:9511` 开跑前查 |
| 第 2 步：写记号、给回答 | `drivers/md/md.c:5168` 置位；不带原因和发起人，不落库；没在跑的直接返回（`:5160`） |
| 第 3 步：叫醒 | `drivers/md/md.c:5173` |
| 第 4 步：安全点自查 | `drivers/md/md.c:9690`、`:9711`、`:9744`；两次之间的时间上限这里没有 |
| 第 5 步：只做收尾，不开新单元 | `break` 之后只走 `drivers/md/md.c:9784` 起的几行 |
| 第 6 步：清理不被打断 | 收尾几行不看记号；没有注释明写，也没有时限 |
| 第 7 步：终态和进度 | 日志分 `interrupted` 和 `done`（`drivers/md/md.c:9777-9779`）；不单列「结果不明」 |
| 第 8 步：停止方等退出 | `drivers/md/md.c:5177`，无时限，不升级 |
| 扩展点：单元函数 | `raid1_sync_request`（`drivers/md/raid1.c:2763`） |
| 扩展点：进度位置 | `resync_offset`，由核心记（`drivers/md/md.c:9452`） |
| 扩展点：打断阻塞 | `drivers/md/raid1.c:1003` 的等待条件 |
| 扩展点：子动作取法 | 只有一种：在途读写一律等完（`drivers/md/md.c:9784`） |
| R1 停止方只递记号 | `stop_sync_thread` 不碰进度 |
| R4 本轮内只进不退 | 到下一轮开头才清（`drivers/md/md.c:10294`） |
| R13 同时到认谁 | 认停（`drivers/md/md.c:9450`） |
| R14、R15 | 重复置位无害；读记号失败这种事内核里没有 |

## 5. 再看一处
内核线程的停止是最短的一对。停止方：置位、叫醒、等线程退出、取返回值。
<!-- src: kernel/kthread.c:756-761 -->
```c
set_bit(KTHREAD_SHOULD_STOP, &kthread->flags);
kthread_unpark(k);
set_tsk_thread_flag(k, TIF_NOTIFY_SIGNAL);
wake_up_process(k);
wait_for_completion(&kthread->exited);
ret = kthread->result;
```
干活的一方以 `khugepaged`（在后台把小页合成大页的线程）为例：循环条件就是查记号，跳出以后把手上占着的东西还掉再返回。
<!-- src: mm/khugepaged.c:2619-2629 -->
```c
while (!kthread_should_stop()) {
	khugepaged_do_scan(&khugepaged_collapse_control);
	khugepaged_wait_work();
}

spin_lock(&khugepaged_mm_lock);
slot = khugepaged_scan.mm_slot;
khugepaged_scan.mm_slot = NULL;
if (slot)
	collect_mm_slot(slot);
spin_unlock(&khugepaged_mm_lock);
```
长单元内部也有查看点：`khugepaged_do_scan` 的循环每一圈都问一次 `kthread_should_stop`（`mm/khugepaged.c:2556`）。和 md 相比，它同样无限等；它停下时不记进度，没有续做这一步。
