# S45 熔断与回退：源码走读

> 规格卡：[S45 熔断与回退](../S45-circuit-breaker.md)｜源码：Linux 7.0｜实例：NFS 并行读写：数据服务器连不上，就改经元数据服务器读写，过 120 秒再试
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

对同一个下游连着失败到一定程度，就先不调它了，直接给调用方备用结果或专门的错误；隔一阵放少量试探，成了才恢复。

- **生活里**：家里跳闸：短路了先断电，隔一会儿合上试一下，还跳就先用蜡烛。
- **业务里**：运费报价降级为默认值、支付渠道暂停再试探、推荐服务不可用时不显示、短信主通道切备用。
- **属于**：[X07 重试与升级](../X07-retry-and-escalate.md)，失败或冲突之后，由框架决定再试几次、换什么手段。同一个构形下的其它变体：[S13 乐观重试环](../S13-optimistic-retry.md)、[S44 退避重试](../S44-backoff-retry.md)、[S12 升级阶梯](../S12-escalation-ladder.md)、[S46 死信转存](../S46-dead-letter.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
pNFS 是 NFS 的一种用法：文件的数据放在若干台「数据服务器」上，客户端直接去那里读写；另有一台「元数据服务器」管目录和布局，它自己也能代读代写，只是慢。数据服务器就是本卡说的下游，经元数据服务器读写就是备用通路。框架在 `fs/nfs/pnfs.c`：问布局驱动「这次走不走得成」，走不成就改道。文件布局驱动 `filelayout` 是一个实现者：它判断哪些错算下游坏了，记下不可用，下次先问再连。这个闸很小：一次连接错就打开，打开 120 秒，到点直接放行，没有限制个数的半开。

## 1. 框架这边：固定的流程
<!-- src: fs/nfs/pnfs.c:3220-3224 -->
```c
trypnfs = pnfs_try_to_read_data(hdr, call_ops, lseg);
switch (trypnfs) {
case PNFS_NOT_ATTEMPTED:
	pnfs_read_through_mds(desc, hdr);
	break;
```
<!-- src: fs/nfs/pnfs.c:3162-3168 -->
```c
	if (!test_and_set_bit(NFS_IOHDR_REDO, &hdr->flags)) {
		list_splice_tail_init(&hdr->pages, &mirror->pg_list);
		nfs_pageio_reset_read_mds(desc);
		mirror->pg_recoalesce = 1;
	}
	hdr->completion_ops->completion(hdr);
}
```
<!-- src: fs/nfs/pnfs_dev.c:313-322 -->
```c
if (test_bit(NFS_DEVICEID_UNAVAILABLE, &node->flags)) {
	unsigned long start, end;

	end = jiffies;
	start = end - PNFS_DEVICE_RETRY_TIMEOUT;
	if (time_in_range(node->timestamp_unavailable, start, end))
		return true;
	clear_bit(NFS_DEVICEID_UNAVAILABLE, &node->flags);
	smp_mb__after_atomic();
}
```
读法：
- 第一块在 `pnfs_do_read`：框架调驱动的读，驱动回 `PNFS_NOT_ATTEMPTED` 就是「这次不去下游」，框架调 `pnfs_read_through_mds` 改道（R3）。请求发出去以后才出错的不走这里，要驱动自己调框架的重发函数 `pnfs_read_done_resend_to_mds`（`fs/nfs/filelayout/filelayout.c:119`）。
- 第二块是备用通路：把这批页挪回队列，`nfs_pageio_reset_read_mds` 换成经元数据服务器的读法。备用做的是同一件真事，数据是真的，所以不需要「降级」标记。
- 第三块是闸本身 `nfs4_test_deviceid_unavailable`：标志没立，放行；立了而且还在 `PNFS_DEVICE_RETRY_TIMEOUT` 之内，返回真（开着）；过了时限就清掉标志返回假（固定流程第 5 步，R6）。它只有两个状态，「半开」就是清掉标志之后、下一次出错之前。
- 布局还有一个同样写法的闸：`pnfs_layout_io_test_failed`，拿 `plh_retry_timestamp` 比 120 秒（`fs/nfs/pnfs.c:543-548`），开着时连布局都不去要（`pnfs_layout_io_test_failed` 的调用在 `fs/nfs/pnfs.c:2190`）。

打开闸的函数也在框架里：
<!-- src: fs/nfs/pnfs_dev.c:303-306 -->
```c
node->timestamp_unavailable = jiffies;
smp_mb__before_atomic();
set_bit(NFS_DEVICEID_UNAVAILABLE, &node->flags);
smp_mb__after_atomic();
```
`nfs4_mark_deviceid_unavailable` 记下时刻、立标志。没有计数：阈值就是一次。状态挂在设备节点上，走到同一个节点的读写共用它（R1）。

## 2. 业务这边：一个实现者写了什么
驱动把自己的读写函数登记进表里：
<!-- src: fs/nfs/filelayout/filelayout.c:1129-1130 -->
```c
.read_pagelist		= filelayout_read_pagelist,
.write_pagelist		= filelayout_write_pagelist,
```
发请求前先问闸，问不过就回「没做」：
<!-- src: fs/nfs/filelayout/filelayout.c:466-468 -->
```c
ds = nfs4_fl_prepare_ds(lseg, idx);
if (!ds)
	return PNFS_NOT_ATTEMPTED;
```
<!-- src: fs/nfs/filelayout/filelayoutdev.c:281-293 -->
```c
	status = nfs4_pnfs_ds_connect(s, ds, devid, dataserver_timeo,
			     dataserver_retrans, 4,
			     s->nfs_client->cl_minorversion);
	if (status) {
		nfs4_mark_deviceid_unavailable(devid);
		ret = NULL;
		goto out;
	}

out_test_devid:
	if (ret->ds_clp == NULL ||
	    filelayout_test_devid_unavailable(devid))
		ret = NULL;
```
请求回来以后归类。连接类的错才打开闸：
<!-- src: fs/nfs/filelayout/filelayout.c:176-190 -->
```c
/* RPC connection errors */
case -ECONNREFUSED:
case -EHOSTDOWN:
case -EHOSTUNREACH:
case -ENETUNREACH:
case -EIO:
case -ETIMEDOUT:
case -EPIPE:
case -EPROTO:
case -ENODEV:
	dprintk("%s DS connection error %d\n", __func__,
		task->tk_status);
	nfs4_mark_deviceid_unavailable(devid);
	pnfs_error_mark_layout_for_return(inode, lseg);
	pnfs_set_lo_fail(lseg);
```
别的错另有处置，这里贴「忙，等一下」这一种：
<!-- src: fs/nfs/filelayout/filelayout.c:150-153 -->
```c
case -NFS4ERR_DELAY:
case -NFS4ERR_GRACE:
	rpc_delay(task, FILELAYOUT_POLL_RETRY_MAX);
	break;
```
读法：
- `nfs4_fl_prepare_ds` 返回空有几种来路：建连接失败（当场打开闸）、这台设备本来就标着不可用。调用方只看「有没有可用的下游」。
- `filelayout_async_handle_error` 的归类就是本卡的扩展点「结果归类」：`-ECONNREFUSED`、`-ETIMEDOUT` 这一组算下游坏了，调 `nfs4_mark_deviceid_unavailable` 和 `pnfs_set_lo_fail`，两个闸一起打开，然后返回改道。
- `-NFS4ERR_DELAY` 只等一会儿原地再发，不碰闸（R4）。
- 有一类「布局本身不对」的错（同一个函数里 `pnfs_destroy_layout` 那一支，`fs/nfs/filelayout/filelayout.c:173`）作废布局、改道，但不标设备不可用：错不在下游是不是活着。
- 这个驱动里没有「成功了清零」：时限一到标志自己清掉。弹性文件驱动会在成功时主动清，调 `ff_layout_mark_ds_reachable`（`fs/nfs/flexfilelayout/flexfilelayout.c:1475`）。

## 3. 检查：写错了谁来拦
已经排上队的请求，在真正发出之前，RPC 层会回调驱动的准备函数，驱动在里面再问一次：
<!-- src: fs/nfs/filelayout/filelayout.c:276-281 -->
```c
if (filelayout_reset_to_mds(hdr->lseg)) {
	dprintk("%s task %u reset io to MDS\n", __func__, task->tk_pid);
	filelayout_reset_read(hdr);
	rpc_exit(task, 0);
	return;
}
```
读法：
- 这是 `filelayout_read_prepare`：请求排队期间别人可能已经把闸打开了，发之前再看一次，开着就改道，不往坏掉的服务器上发（R2）。
- 有机器拦的很少：读写函数的返回值是枚举 `pnfs_try_status`（`fs/nfs/pnfs.h:81`），框架按它分派；连接函数没报错、可用的连接却没建成，而闸又没打开（或留下了半成品连接对象）时，有一条 `WARN_ON_ONCE`（`fs/nfs/pnfs_nfs.c:1045-1047`）。
- 没有机器拦的：新驱动忘了问闸，编译照过；归类漏了一个错误码，会落到 `default`，照样改道但不打开闸，以后的读写还会先撞一次坏服务器。靠评审。
- 这里没有的：连续失败计数、试探个数上限、打开时长递增。到点之后来多少请求放多少。业务里照抄会让一批线程同时挂在坏掉的下游上，要按卡里的 R10 补。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：问闸 | `fs/nfs/pnfs_dev.c:311` 的 `nfs4_test_deviceid_unavailable`；布局的在 `fs/nfs/pnfs.c:2190` 调 `pnfs_layout_io_test_failed` |
| 固定流程第 2 步：回报结果 | `fs/nfs/filelayout/filelayout.c:211` 调 `filelayout_async_handle_error` |
| 固定流程第 3 步：打开 | `fs/nfs/pnfs_dev.c:301` 的 `nfs4_mark_deviceid_unavailable`，一次就开 |
| 固定流程第 4 步：回退 | `fs/nfs/pnfs.c:3223` 的 `pnfs_read_through_mds` |
| 固定流程第 5 步：半开 | `fs/nfs/pnfs_dev.c:318-320`，到点走 `clear_bit`；不限个数 |
| 固定流程第 6 步：定案 | 试探又败，`fs/nfs/pnfs_dev.c:303` 重记 `timestamp_unavailable`；时长不加长 |
| 扩展点：被保护的调用 | `fs/nfs/pnfs.h:166` 的 `read_pagelist` |
| 扩展点：结果归类 | `fs/nfs/filelayout/filelayout.c:136` 的 `switch` |
| 扩展点：备用结果 | 框架自带：发出前驱动回 `PNFS_NOT_ATTEMPTED`，发出后出错调 `pnfs_read_done_resend_to_mds` |
| R1 状态按下游共用 | `fs/nfs/pnfs.h:372` 的 `timestamp_unavailable` 在设备节点上 |
| R7 间隔加长、有上限 | 没有，固定 120 秒 |
| R10 到 R13 | 内核里没有，迁移新增 |

## 5. 再看一处
内存整理的推迟是同一个闸的另一种写法：不看钟，数次数，而且会翻倍。
<!-- src: mm/compaction.c:128-135 -->
```c
zone->compact_considered = 0;
zone->compact_defer_shift++;

if (order < zone->compact_order_failed)
	zone->compact_order_failed = order;

if (zone->compact_defer_shift > COMPACT_MAX_DEFER_SHIFT)
	zone->compact_defer_shift = COMPACT_MAX_DEFER_SHIFT;
```
<!-- src: mm/compaction.c:2860-2867 -->
```c
if (prio != COMPACT_PRIO_ASYNC && (status == COMPACT_COMPLETE ||
			status == COMPACT_PARTIAL_SKIPPED))
	/*
	 * We think that allocation won't succeed in this zone
	 * so we defer compaction there. If it ends up
	 * succeeding after all, it will be reset.
	 */
	defer_compaction(zone, order);
```
`compaction_deferred` 在整理前问（`mm/compaction.c:2838`，最高优先级不问），每问一次记一次，数到第 `1 << compact_defer_shift` 次放行。直接整理这条路上，`defer_compaction` 只在扫完整个内存区（或除跳过的页块外都扫完）仍没成时调用，异步模式的结果不记：这是「不算」那一类。失败一次，要数的次数翻一倍，封顶 64（也就是最多连续跳过 63 次）；推迟级数要真分到页才由 `compaction_defer_reset` 清零（`mm/page_alloc.c:4207`）。它没有接口表，也没有备用结果可给，跳过以后由调用方走别的回收办法。
