# S46 死信转存：源码走读

> 规格卡：[S46 死信转存](../S46-dead-letter.md)｜源码：Linux 7.0｜实例：RAID1 写失败时，把坏扇区记进坏块表，记录落盘后才向上层交差
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一件事试到头还是做不成，就把它连同原样内容和失败原因挪到一个专门的地方，存成了才算从主流程里处理掉，让后面的继续走；挪过去的有人管：能查、能重投、能放弃。

- **生活里**：投不出去的信退到专门的处理处，信封上写明原因，有人查清后再投或销毁。
- **业务里**：消费失败的消息进死信表、批量导入的坏行单独列出补录、处理不了的回调挂起后重新发起。
- **属于**：[X07 重试与升级](../X07-retry-and-escalate.md)，失败或冲突之后，由框架决定再试几次、换什么手段。同一个构形下的其它变体：[S13 乐观重试环](../S13-optimistic-retry.md)、[S44 退避重试](../S44-backoff-retry.md)、[S12 升级阶梯](../S12-escalation-ladder.md)、[S45 熔断与回退](../S45-circuit-breaker.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
RAID1 把同一份数据写到几块盘上。某一块写失败时，阵列不会让整批请求一直卡着：它缩小范围重写，仍写不进的扇区记进这块盘的坏块表，表随元数据写到盘上以后，才告诉上层「这次写完了」。表记不下，就把整块盘判失效（阵列只剩最后一块好盘时除外，见第 2 节）。
要先说清楚差别：它记下的是「哪里坏了」，不是「哪件事没做成」。还有别的好盘时，没做成的那份数据由它们承担，也没有「重投」这一步。能对得上卡的是中间那段：分清、记下、记稳了才放行、记不下就停用这块盘。

## 1. 框架这边：固定的流程

先是发现失败。每块镜像盘写完回来走同一个结束函数，失败的在这里打标记（`R1BIO_WriteError`，`drivers/md/raid1.c:480`），不当场重写；盘已经判失效的连标记也不打。请求随后交给阵列的后台线程，由它进 `handle_write_finished`：对每块出错的盘做一遍缩小范围的重写，然后把请求挂到一个等待链表上，不在这里向上层完成。
<!-- src: drivers/md/raid1.c:2583-2598 -->
```c
	} else if (r1_bio->bios[m] != NULL) {
		/* This drive got a write error.  We need to
		 * narrow down and record precise write
		 * errors.
		 */
		fail = true;
		narrow_write_error(r1_bio, m);
		rdev_dec_pending(conf->mirrors[m].rdev,
				 conf->mddev);
	}
if (fail) {
	spin_lock_irq(&conf->device_lock);
	list_add(&r1_bio->retry_list, &conf->bio_end_io_list);
	idx = sector_to_idx(r1_bio->sector);
	atomic_inc(&conf->nr_queued[idx]);
	spin_unlock_irq(&conf->device_lock);
```
缩小范围的重写在 `narrow_write_error` 里：按坏块表的粒度把请求切成小段，一段一段同步地写，只有仍然失败的那一段才记。记不下就跳出，后面的段不必再试。
<!-- src: drivers/md/raid1.c:2534-2546 -->
```c
if (submit_bio_wait(wbio) &&
    !rdev_set_badblocks(rdev, sector, sectors, 0)) {
	/*
	 * Badblocks set failed, disk marked Faulty.
	 * No further operations needed.
	 */
	bio_put(wbio);
	break;
}

bio_put(wbio);
sect_to_write -= sectors;
sector += sectors;
```
记录动作是 `rdev_set_badblocks`：
<!-- src: drivers/md/md.c:10420-10436 -->
```c
if (!badblocks_set(&rdev->badblocks, s, sectors, 0)) {
	/*
	 * Mark the disk as Faulty when setting badblocks fails,
	 * otherwise, bad sectors may be read.
	 */
	md_error(mddev, rdev);
	return false;
}

/* Make sure they get written out promptly */
if (test_bit(ExternalBbl, &rdev->flags))
	sysfs_notify_dirent_safe(rdev->sysfs_unack_badblocks);
sysfs_notify_dirent_safe(rdev->sysfs_state);
set_mask_bits(&mddev->sb_flags, 0,
	      BIT(MD_SB_CHANGE_CLEAN) | BIT(MD_SB_CHANGE_PENDING));
md_wakeup_thread(rdev->mddev->thread);
return true;
```
最后是放行。后台线程每次被唤醒时看一眼：`MD_SB_CHANGE_PENDING` 清掉了（写元数据这一轮结束了），才把链表上的请求向上层完成。
<!-- src: drivers/md/raid1.c:2667-2673 -->
```c
if (!list_empty_careful(&conf->bio_end_io_list) &&
    !test_bit(MD_SB_CHANGE_PENDING, &mddev->sb_flags)) {
	LIST_HEAD(tmp);
	spin_lock_irqsave(&conf->device_lock, flags);
	if (!test_bit(MD_SB_CHANGE_PENDING, &mddev->sb_flags))
		list_splice_init(&conf->bio_end_io_list, &tmp);
	spin_unlock_irqrestore(&conf->device_lock, flags);
```
<!-- src: drivers/md/raid1.c:2680-2682 -->
```c
if (test_bit(R1BIO_WriteError, &r1_bio->state))
	close_write(r1_bio);
raid_end_bio_io(r1_bio);
```

读法：
- 第一块把后续都收在一个函数里：切小重写（第 1、2 步），挂起（第 3 步）。挂起只是进链表，函数随即返回，这一条不挡别人（第 4 步）；没出错的请求走代码块后面没贴的 `else` 分支，当场完成。
- 第三块两条路：记下了就设 `MD_SB_CHANGE_PENDING` 并唤醒写元数据的线程；`badblocks_set` 返回假就 `md_error`。停掉的是这块盘；请求照样挂在链表上，等「这块盘已失效」写进超级块后走完。
- 第四、五块是「存成了才算处理掉」。标记清掉发生在 `md_update_sb` 写完超级块之后，坏块表在同一次更新里写出（`md_write_metadata`，`drivers/md/md.c:2929`）。某块盘这次写失败时，对它调 `md_error`（`super_written`，`drivers/md/md.c:1093`），标记照样会清：放行的前提是「记下了，或者这块盘已经不算数了」。

## 2. 业务这边：一个实现者写了什么
这套流程里，阵列级别（RAID1、RAID10、RAID5）要填的和「记不下怎么办」有关的，是一个错误处理回调：
<!-- src: drivers/md/md.h:759-763 -->
```c
void (*status)(struct seq_file *seq, struct mddev *mddev);
/* error_handler must set ->faulty and clear ->in_sync
 * if appropriate, and should abort recovery if needed
 */
void (*error_handler)(struct mddev *mddev, struct md_rdev *rdev);
```
RAID1 的实现：
<!-- src: drivers/md/raid1.c:1766-1776 -->
```c
set_bit(Blocked, &rdev->flags);
if (test_and_clear_bit(In_sync, &rdev->flags))
	mddev->degraded++;
set_bit(Faulty, &rdev->flags);
spin_unlock_irqrestore(&conf->device_lock, flags);
/*
 * if recovery is running, make sure it aborts.
 */
set_bit(MD_RECOVERY_INTR, &mddev->recovery);
set_mask_bits(&mddev->sb_flags, 0,
	      BIT(MD_SB_CHANGE_DEVS) | BIT(MD_SB_CHANGE_PENDING));
```

读法：
- 回调回答的是：这块盘判不判失效，判了以后阵列的状态怎么改。上面这段是判失效的部分：置 `Faulty`、降级计数加一、要求把超级块再写一遍。
- 要不要调它、什么时候调，是核心的事：`md_error` 先判断盘是不是已经失效、阵列级别有没有填回调，再调 `error_handler`（`drivers/md/md.c:8589`）。
- RAID1 在回调开头还有一条例外：只剩最后一块好盘时，把阵列标成 `MD_BROKEN`；没有设 `MD_FAILLAST_DEV` 就直接返回，不踢这最后一块（`drivers/md/raid1.c:1757-1764`）。阵列标坏以后，新的写直接报错（`MD_BROKEN`，`drivers/md/md.c:441-443`）。
- RAID10 有自己的一份 `narrow_write_error`（`drivers/md/raid10.c:2768`），写法相同：这一段流程是各级别各抄一份，不是核心代管。核心代管的是记录和落盘。

## 3. 检查：写错了谁来拦
已经记了坏块、但记录还没落盘确认的区域，新来的写要等着，不能当没事一样写上去：
<!-- src: drivers/md/raid1.c:1429-1433 -->
```c
/* don't write here until the bad block is acknowledged */
if (test_bit(WriteErrorSeen, &rdev->flags) &&
    rdev_has_badblock(rdev, bio->bi_iter.bi_sector,
		      bio_sectors(bio)) < 0)
	set_bit(BlockedBadBlocks, &rdev->flags);
```
没有地方可落盘的阵列（内核不存超级块，也没有用户态代管的外部元数据），核心不假装记住了，直接判失效：
<!-- src: drivers/md/md.c:2837-2841 -->
```c
if (rdev->badblocks.changed) {
	rdev->badblocks.changed = 0;
	ack_all_badblocks(&rdev->badblocks);
	md_error(mddev, rdev);
}
```
表本身有上限，满了返回失败，这是走到上面 `md_error` 那条路的一种情况（另一种是坏块表没启用，`shift` 小于 0，`block/badblocks.c:848-850`）：
<!-- src: block/badblocks.c:875-876 -->
```c
if (badblocks_full(bb))
	goto out;
```

读法：
- 运行时能拦的：记不下（返回值）、记了没落盘（`BlockedBadBlocks` 挡写）、无处可落（直接判失效）。
- 没有机器拦的：`rdev_set_badblocks` 的返回值可以被忽略，同一个文件里就有只调不看的写法（`handle_sync_write_finished`，`drivers/md/raid1.c:2565`）；这种写法靠的是函数内部已经 `md_error` 过。
- 「先落盘再完成」只靠 `raid1d` 里这一个判断，没有断言。自己另写一条完成路径，没人拦。
- 管理员能看能加：每块盘有 `bad_blocks` 文件（`drivers/md/md.c:3607`）。撤记录不走这个文件，要靠在同一处重写成功（`rdev_clear_badblocks`，`drivers/md/raid1.c:2579`）。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：分清、重试 | `drivers/md/raid1.c:2589` 的 `narrow_write_error`，切小段重写 |
| 固定流程第 2 步：记下原件和原因 | `drivers/md/md.c:10420` 的 `badblocks_set`；只有扇区区间，没有原件和原因 |
| 固定流程第 3 步：存成了才算处理掉 | `list_add` 挂起（`drivers/md/raid1.c:2595`），`raid_end_bio_io` 完成（`drivers/md/raid1.c:2682`） |
| 固定流程第 3 步：存不成就停 | `drivers/md/md.c:10425` 的 `md_error`；停用的是盘，不是停在这条请求 |
| 固定流程第 4 步：后面的继续走 | 没出错的请求当场完成（`drivers/md/raid1.c:2608` 的 `raid_end_bio_io`） |
| 固定流程第 5 步：状态、告警、容量 | 有容量（`MAX_BADBLOCKS`，`include/linux/badblocks.h:26`）和查看入口，没有状态 |
| 固定流程第 6 步：重投与放弃 | 没有 |
| 扩展点：存放处 | 坏块表，加超级块指向的那块落盘区 |
| 扩展点：错误归类 | 写死在流程里：切小后仍失败才算 |
| R1 存稳了才放行 | 第 1 节第四、五块 |
| R2 记不下就停 | 第 1 节第三块、第 3 节第二块 |
| R9 到 R14 | 内核里没有，迁移新增 |

## 5. 再看一处
套接字的错误队列是另一种做法：发出去的包招来 ICMP 差错时，内核把差错报文引回来的那段原内容连同错误号放进单独的队列，应用自己来取。它比坏块表更像「带原件带原因」，但第 3 步正好相反：
<!-- src: net/core/skbuff.c:5470-5472 -->
```c
if (atomic_read(&sk->sk_rmem_alloc) + skb->truesize >=
    (unsigned int)READ_ONCE(sk->sk_rcvbuf))
	return -ENOMEM;
```
<!-- src: net/ipv4/ip_sockglue.c:437-441 -->
```c
	skb_reset_transport_header(skb);
	if (sock_queue_err_skb(sk, skb) == 0)
		return;
}
kfree_skb(skb);
```
这个队列和收包共用一份内存账，加上这一条到了接收缓冲上限（`sk_rcvbuf`）就返回 `-ENOMEM`，调用方直接 `kfree_skb`，这一条就没了。没开 `IP_RECVERR`（代码里查 `RECVERR` 这一位）的 UDP 套接字，这类差错根本不进队列（`net/ipv4/udp.c:1013-1017`）。这是尽力而为的错误通知，不是死信；照它写业务代码，会在最忙的时候丢掉失败记录。
