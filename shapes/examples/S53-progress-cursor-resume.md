# S53 进度位点续做：源码走读

> 规格卡：[S53 进度位点续做](../S53-progress-cursor-resume.md)｜源码：Linux 7.0｜实例：btrfs 换盘，把旧盘的数据一个块组一个块组搬到新盘，搬到哪了随事务提交落盘，重新挂载后从那里接着搬
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一长串同类的活分小批做，进度只记一个位置；每批做完按约定把位置和结果落下，停了从记下的位置接着做，不漏不重。

- **生活里**：看长篇小说夹书签：看完一章挪一次，下次从书签处接着看，不用从头翻。
- **业务里**：对账文件几十万行逐批入账，跑到一半重启后接着入；大表分批导出；并发消费消息后提交位点；批量代发发到一半停下再续。
- **属于**：[X15 恢复与对账](../X15-recovery-and-reconcile.md)，做到一半进程没了，回来能接着做完或撤干净。同一个构形下的其它变体：[S33 意图日志与重放](../S33-intent-log-replay.md)、[S34 待办标记与重做](../S34-dirty-mark-redo.md)、[S35 期望状态对账](../S35-desired-state-reconcile.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
换一块盘要搬几个小时。中途卸载或者掉电，从头再搬太浪费。btrfs 的做法是只记一个数：旧盘上搬到了哪个字节偏移。它前面的都搬完了，重新挂载后跳过这一段。
先说清楚它比卡简单在哪。块组是一个接一个串行搬的，不用跟踪并发完成。没有坏件跳过，写新盘出错就整个换盘取消。

## 1. 框架这边：固定的流程

第一步是占住任务。启动换盘的命令先抢「排他操作」这个名额，抢不到直接返回错误，做完归还。挂载后续做的那条路也要抢同一个名额。
<!-- src: fs/btrfs/ioctl.c:3143-3148 -->
```c
if (!btrfs_exclop_start(fs_info, BTRFS_EXCLOP_DEV_REPLACE)) {
	ret = BTRFS_ERROR_DEV_EXCL_RUN_IN_PROGRESS;
} else {
	ret = btrfs_dev_replace_by_ioctl(fs_info, p);
	btrfs_exclop_finish(fs_info);
}
```
第二步是读出上次的位置。挂载时从盘上的进度项读出来，内存里三个游标一起设成它。没有进度项就全部清零，等于从头。
<!-- src: fs/btrfs/dev-replace.c:146-149 -->
```c
dev_replace->cursor_left = btrfs_dev_replace_cursor_left(eb, ptr);
dev_replace->committed_cursor_left = dev_replace->cursor_left;
dev_replace->cursor_left_last_write_of_item = dev_replace->cursor_left;
dev_replace->cursor_right = btrfs_dev_replace_cursor_right(eb, ptr);
```
状态还是「进行中」或「挂起」的，挂载末尾由 `btrfs_resume_dev_replace_async`（`fs/btrfs/disk-io.c:3155`）起一个内核线程续做。起点传的是 `committed_cursor_left`。全新启动走同一个函数，起点传 0（`fs/btrfs/dev-replace.c:698`）。
<!-- src: fs/btrfs/dev-replace.c:1255-1258 -->
```c
ret = btrfs_scrub_dev(fs_info, dev_replace->srcdev->devid,
		      dev_replace->committed_cursor_left,
		      btrfs_device_get_total_bytes(dev_replace->srcdev),
		      &dev_replace->scrub_progress, 0, 1);
```
第三步是从位置起按固定顺序领下一批。引擎按旧盘上的物理偏移从小到大遍历设备区段。整段落在起点之前的直接跳过。注意条件是区段的末尾不超过起点，跨在起点上的那一段会整段重搬。
<!-- src: fs/btrfs/scrub.c:2729-2730 -->
```c
if (found_key.offset + dev_extent_len <= start)
	goto skip;
```
第四、五步是做这一批，再把位置往前推。看两次赋值的先后：搬之前 `cursor_left` 停在这个块组的开头，搬完才挪到末尾。所以任何时刻它前面的都已经搬完。
<!-- src: fs/btrfs/scrub.c:2890-2906 -->
```c
down_write(&dev_replace->rwsem);
dev_replace->cursor_right = found_key.offset + dev_extent_len;
dev_replace->cursor_left = found_key.offset;
dev_replace->item_needs_writeback = 1;
up_write(&dev_replace->rwsem);

ret = scrub_chunk(sctx, cache, scrub_dev, found_key.offset,
		  dev_extent_len);
if (sctx->is_dev_replace &&
    !btrfs_finish_block_group_to_copy(dev_replace->srcdev,
				      cache, found_key.offset))
	ro_set = 0;

down_write(&dev_replace->rwsem);
dev_replace->cursor_left = dev_replace->cursor_right;
dev_replace->item_needs_writeback = 1;
up_write(&dev_replace->rwsem);
```
已经搬过的地方后来又被改写，位置不用回头。换盘一开始，对旧盘的写就同时写一份到新盘（`fs/btrfs/dev-replace.c:655` 的注释）。

第六步是落盘。内存游标变了只置一个「需要回写」的标记。事务提交时 `btrfs_run_dev_replace`（`fs/btrfs/transaction.c:1362`）把位置写进本事务的进度项。
<!-- src: fs/btrfs/dev-replace.c:426-429 -->
```c
dev_replace->cursor_left_last_write_of_item =
	dev_replace->cursor_left;
btrfs_set_dev_replace_cursor_left(eb, ptr,
	dev_replace->cursor_left_last_write_of_item);
```
提交走到后段，把刚写进进度项的值记成续做起点。这时超级块还没写。
<!-- src: fs/btrfs/transaction.c:1412-1414 -->
```c
/* Update dev-replace pointer once everything is committed */
fs_info->dev_replace.committed_cursor_left =
	fs_info->dev_replace.cursor_left_last_write_of_item;
```
超级块最后写，写成了这次提交才算数。掉电时盘上看到的是上一次提交的位置。
<!-- src: fs/btrfs/transaction.c:2569-2576 -->
```c
ret = btrfs_write_and_wait_transaction(trans);
if (unlikely(ret)) {
	btrfs_err(fs_info, "error while writing out transaction: %d", ret);
	mutex_unlock(&fs_info->tree_log_mutex);
	goto scrub_continue;
}

ret = write_all_supers(fs_info, 0);
```
读法：
- 绑法是「先结果后位置」。搬数据不经过事务，事务里只有这个位置。位置可能偏旧，重搬一段是把同样的内容再写到新盘的同一处，无害。
- 游标有三层：内存里正在做的、写进进度项的、续做起点。续做只用第三层。挂载时三层都来自盘上，是同一个值。
- 位置不是搬完一批立刻落盘，跟着事务提交走。

最后一步是终态。只有遍历函数返回以后，才写「完成」或「取消」。卸载打断走另一条路：状态先改成「挂起」，收尾函数看到不是「进行中」就直接返回，不写终态。
<!-- src: fs/btrfs/dev-replace.c:922-925 -->
```c
down_write(&dev_replace->rwsem);
dev_replace->replace_state =
	scrub_ret ? BTRFS_IOCTL_DEV_REPLACE_STATE_CANCELED
		  : BTRFS_IOCTL_DEV_REPLACE_STATE_FINISHED;
```

## 2. 业务这边：一个实现者写了什么
这里没有回调表。换盘复用了巡检（scrub）的遍历引擎，自己只提供几样东西：
- 位置与定位办法：旧盘上的字节偏移，从 `start` 起遍历设备区段。
- 处理一批：`scrub_chunk` 加最后一个参数 `is_dev_replace`，读出数据写到新盘。
- 位置存哪：一个单独的进度项，带状态、源盘号、两个游标、写错误计数。
- 从哪续：调用时传 0 还是传 `committed_cursor_left`。

出错怎么办写在引擎里。新盘有写错误就返回 `-EIO` 停下（`fs/btrfs/scrub.c:2935-2938`），收尾时状态记成取消，新盘丢弃。没有「跳过这个块组接着搬」，也没有重启后接着搬失败任务。

## 3. 检查：写错了谁来拦
挂载时查一条：有新盘，却读不到有效的进度项，说明记录丢了，直接拒绝挂载。
<!-- src: fs/btrfs/dev-replace.c:101-104 -->
```c
if (unlikely(btrfs_find_device(fs_info->fs_devices, &args))) {
	btrfs_err(fs_info,
	"found replace target device without a valid replace item");
	return -EUCLEAN;
```
读法：
- 运行时能拦的：上面这条；已经在跑时再启动会被拒（`fs/btrfs/dev-replace.c:638`）；续做时新盘不在就保持挂起，不硬做。
- 位置的值本身没有专门校验，读出来就用。
- 「先搬完再前移」和「超级块最后写」只靠代码里的先后顺序，没有断言。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：占住任务 | `fs/btrfs/ioctl.c:3143` 的 `btrfs_exclop_start`；没有「结果不明拒启动」 |
| 固定流程第 2 步：读位置并校验 | `fs/btrfs/dev-replace.c:146`；位置合法性这里没有专门校验 |
| 固定流程第 3 步：按固定顺序领一批 | `fs/btrfs/scrub.c:2729`，按物理偏移遍历；串行，不用登记在途 |
| 固定流程第 4 步：做这一批 | `fs/btrfs/scrub.c:2896` 的 `scrub_chunk` |
| 固定流程第 5 步：只推到连续前缀 | 串行，搬完一个推一个（`fs/btrfs/scrub.c:2904`） |
| 固定流程第 6 步：提交结果和位置 | `fs/btrfs/transaction.c:1362` 写进度项，`:2576` 写超级块 |
| 固定流程第 7 步：回滚、找坏件 | 这里没有；出错整个换盘取消 |
| 固定流程第 8 步：结果不明就钉住 | 这里没有 |
| 固定流程第 9 步：单独写终态 | `fs/btrfs/dev-replace.c:923`；卸载打断不写 |
| R1 落稳才前进 | `fs/btrfs/scrub.c:2904`，只靠代码顺序 |
| R4 绑不住时重做无害 | 重搬就是覆盖写 |
| R7 只增不减 | 靠遍历顺序，没有显式检查 |
| R8 只认已提交的位置 | `fs/btrfs/dev-replace.c:1256`；失败时不退内存游标，任务直接取消 |
| R14 单执行者 | `fs/btrfs/ioctl.c:3143`；只管本机这次挂载，没有代次 |
| R2、R12、R13、R15、R17 | 这里没有 |

## 5. 再看一处
位置要停在「前面全做完」的地方，并发时就要多做一步。md 重建一边发读写一边往前走，推检查点之前先等在途的全部归零，整批等齐再推。
<!-- src: drivers/md/md.c:9665-9671 -->
```c
/* time to update curr_resync_completed */
wait_event(mddev->recovery_wait,
	   atomic_read(&mddev->recovery_active) == 0);
mddev->curr_resync_completed = j;
if (test_bit(MD_RECOVERY_SYNC, &mddev->recovery) &&
    j > mddev->resync_offset)
	mddev->resync_offset = j;
```
`j > mddev->resync_offset` 顺带挡住了位置回退。
TCP 是另一种办法：不等齐，后面先到的排在乱序队列里，从头往后接，遇到缺口就停。
<!-- src: net/ipv4/tcp_input.c:5337-5338 -->
```c
if (after(TCP_SKB_CB(skb)->seq, tp->rcv_nxt))
	break;
```
接上的每一段才把 `rcv_nxt` 前移（`net/ipv4/tcp_input.c:5357`）。TCP 的位置只在内存里，只能说明「推到哪」这一步，续做不能照它写。
