# S44 退避重试：源码走读

> 规格卡：[S44 退避重试](../S44-backoff-retry.md)｜源码：Linux 7.0｜实例：NFSv4 客户端遇到服务端回「稍后再来」：错误处理函数归类、等待、置重试标志，调用方只写一个 `do … while`
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

对方暂时不行（忙、超时、断了），隔一会儿把同一件事原样再做一遍：间隔越来越长，次数和总时限有上限，只重试「再做一遍可能成」的失败，用完了有明确结局。

- **生活里**：打电话占线，过一分钟再打，还占线就隔五分钟，打了三次不通改天再说。
- **业务里**：调物流建运单的瞬时故障重试、第三方通知推送的重发、消息订阅断线重连、网关对下游 503 的重发。
- **属于**：[X07 重试与升级](../X07-retry-and-escalate.md)，失败或冲突之后，由框架决定再试几次、换什么手段。同一个构形下的其它变体：[S13 乐观重试环](../S13-optimistic-retry.md)、[S12 升级阶梯](../S12-escalation-ladder.md)、[S45 熔断与回退](../S45-circuit-breaker.md)、[S46 死信转存](../S46-dead-letter.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
NFS 客户端向服务端发一个操作，服务端可能回「我现在忙，过会儿再来」（`NFS4ERR_DELAY` 这一类）。这时操作没有做成，隔一会儿原样再做一遍多半就好。内核把「该不该再来、等多久、什么时候不等了」收在 `nfs4_handle_exception` 这一个函数里，每个操作自己只写「做一次」和一个循环。重试的状态放在调用方栈上的一个小结构里，一次调用一份。

先说清楚两件事。这里的「原样再做」是重新调一次同一个操作函数，不是把上一次的报文重发一遍。另外，次数上限缺省是不开的。

## 1. 框架这边：固定的流程
先看哪些失败算「过会儿再来」：

<!-- src: fs/nfs/nfs4proc.c:588-596 -->
```c
case -NFS4ERR_DELAY:
	nfs_inc_server_stats(server, NFSIOS_DELAY);
	fallthrough;
case -NFS4ERR_GRACE:
case -NFS4ERR_LAYOUTTRYLATER:
case -NFS4ERR_RECALLCONFLICT:
case -NFS4ERR_RETURNCONFLICT:
	exception->delay = 1;
	return 0;
```
外层函数拿到归类结果后，先问次数，再等：

<!-- src: fs/nfs/nfs4proc.c:645-655 -->
```c
ret = nfs4_do_handle_exception(server, errorcode, exception);
if (exception->delay) {
	int ret2 = nfs4_exception_should_retrans(server, exception);
	if (ret2 < 0) {
		exception->retry = 0;
		return ret2;
	}
	ret = nfs4_delay(&exception->timeout,
			exception->interruptible);
	goto out_retry;
}
```
等多久由这个小函数算：起步 `NFS4_POLL_RETRY_MIN`，每次翻倍，封顶 `NFS4_POLL_RETRY_MAX`。

<!-- src: fs/nfs/nfs4proc.c:437-449 -->
```c
static long nfs4_update_delay(long *timeout)
{
	long ret;
	if (!timeout)
		return NFS4_POLL_RETRY_MAX;
	if (*timeout <= 0)
		*timeout = NFS4_POLL_RETRY_MIN;
	if (*timeout > NFS4_POLL_RETRY_MAX)
		*timeout = NFS4_POLL_RETRY_MAX;
	ret = *timeout;
	*timeout <<= 1;
	return ret;
}
```
等待可以被打断：

<!-- src: fs/nfs/nfs4proc.c:451-462 -->
```c
static int nfs4_delay_killable(long *timeout)
{
	might_sleep();

	if (unlikely(nfs_current_task_exiting()))
		return -EINTR;
	__set_current_state(TASK_KILLABLE|TASK_FREEZABLE_UNSAFE);
	schedule_timeout(nfs4_update_delay(timeout));
	if (!__fatal_signal_pending(current))
		return 0;
	return -EINTR;
}
```
等完没出错，才置重试标志：

<!-- src: fs/nfs/nfs4proc.c:665-669 -->
```c
out_retry:
	if (ret == 0)
		exception->retry = 1;
	return ret;
}
```
读法：
- 第一块是固定流程第 1 步。错误码在一个 `switch` 里分流：这几个 `case` 只置 `exception->delay`，函数开头已经把 `delay` 和 `retry` 清成 0（`fs/nfs/nfs4proc.c:512-514`）。要别的处理的（会话坏了、状态号过期）走另外的分支去做恢复，认不出的把错误交还给调用方。
- 第二块把第 2、3 步串起来：`nfs4_exception_should_retrans` 返回负数就不再试，否则调 `nfs4_delay`。
- 第三块是间隔。两个常量是 `HZ/10` 和 `15*HZ`（`fs/nfs/nfs4proc.c:79-80`），也就是 0.1 秒起、15 秒封顶。没有抖动。
- 第四块：睡眠时进程标成可被致命信号打断，被打断返回 `-EINTR`。可被普通信号打断的版本是 `nfs4_delay_interruptible`（`fs/nfs/nfs4proc.c:464`）；下面第 2 节那个例子置了 `interruptible`，走的是这一版，普通信号打断时返回 `-ERESTARTSYS`。
- 第五块：只有等待返回 0 才置 `exception->retry`，被取消的调用不会再发。

次数上限在另一个小函数里：

<!-- src: fs/nfs/nfs4proc.c:627-635 -->
```c
static int nfs4_exception_should_retrans(const struct nfs_server *server,
					 struct nfs4_exception *exception)
{
	if (server->flags & NFS_MOUNT_SOFTERR && nfs_delay_retrans >= 0) {
		if (exception->retrans++ >= (unsigned short)nfs_delay_retrans)
			return -EAGAIN;
	}
	return 0;
}
```
只有挂载带软错误标志、并且模块参数 `nfs_delay_retrans` 不小于 0 时才数次数。这个参数缺省是 -1（`fs/nfs/super.c:1384`）。

## 2. 业务这边：一个实现者写了什么
实现者交两样东西。一个是记状态的结构：

<!-- src: fs/nfs/nfs4_fs.h:211-222 -->
```c
struct nfs4_exception {
	struct nfs4_state *state;
	struct inode *inode;
	nfs4_stateid *stateid;
	long timeout;
	unsigned short retrans;
	unsigned char task_is_privileged : 1;
	unsigned char delay : 1,
		      recovering : 1,
		      retry : 1;
	bool interruptible;
};
```
另一个是循环。以查访问权限为例：

<!-- src: fs/nfs/nfs4proc.c:4779-4789 -->
```c
struct nfs4_exception exception = {
	.interruptible = true,
};
int err;
do {
	err = _nfs4_proc_access(inode, entry, cred);
	trace_nfs4_access(inode, err);
	err = nfs4_handle_exception(NFS_SERVER(inode), err,
			&exception);
} while (exception.retry);
return err;
```
读法：
- 结构里 `timeout` 是下一次要等多久，`retrans` 是次数上限打开时已经按「稍后再来」重试过几次（没打开就不数），`retry` 是给循环看的结论。调用方用花括号初始化，没写到的成员是 0，所以第一次等的是起步值。
- 循环体只有三件事：`_nfs4_proc_access` 做一次，记一条跟踪点，把结果交给 `nfs4_handle_exception`。归类、等待、次数都不在这里。
- 成功时 `err` 是 0，`retry` 是 0，循环结束；下一次系统调用拿到的是全新的结构，间隔和次数从头算。这就是固定流程第 6 步，靠状态的生命周期做到，没有专门的清零代码。
- 第 4 步「原样再做」就是再调一次 `_nfs4_proc_access`，入参不变。
- 按 `rg -c 'while \(exception\.retry\)' fs/nfs`，这种循环有 47 处（`nfs4proc.c` 39 处，`nfs42proc.c` 8 处）。

## 3. 检查：写错了谁来拦
放弃等待的一种情况写在归类里：

<!-- src: fs/nfs/nfs4proc.c:579-587 -->
```c
case -NFS4ERR_FILE_OPEN:
	if (exception->timeout > HZ) {
		/* We have retried a decent amount, time to
		 * fail
		 */
		ret = -EBUSY;
		break;
	}
	fallthrough;
```
读法：
- `NFS4ERR_FILE_OPEN`（文件还开着，做不了）也按「过会儿再来」处理，但下一次间隔已经超过 1 秒（`HZ`）就放弃，返回 `-EBUSY`。这是用间隔的大小当「试够了没有」的尺子。
- 有机器拦的：很少。`nfs4_delay_killable` 里的 `might_sleep()` 能在不允许睡眠的地方调用时报警。
- 没有机器拦的：忘了写 `do … while`：等完以后 `nfs4_handle_exception` 返回的是 0，只靠 `retry` 表示「还得再做」，没人看这个标志，没做成的操作就被当成功了；在循环里每轮重新清零这个结构，间隔和次数永远停在起步值；循环体里做了不能做两遍的事。这三样都只能靠评审。
- 传 `timeout` 为空时不翻倍，固定等最大值（`fs/nfs/nfs4proc.c:440-441`）。
- 没用 `softerr` 挂载（硬挂载、`soft` 挂载都算）时，服务端一直回 `NFS4ERR_DELAY`，这个循环不会自己停，只能靠信号打断。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：归类 | `fs/nfs/nfs4proc.c:595` 的 `exception->delay = 1` |
| 固定流程第 2 步：次数还剩不剩 | `fs/nfs/nfs4proc.c:647` 的 `nfs4_exception_should_retrans` |
| 固定流程第 3 步：算间隔、等 | `fs/nfs/nfs4proc.c:652` 的 `nfs4_delay`，`fs/nfs/nfs4proc.c:447` 的 `*timeout <<= 1`；没有抖动 |
| 固定流程第 4 步：原样再做 | `fs/nfs/nfs4proc.c:4788` 的 `while (exception.retry)` |
| 固定流程第 5 步：用完的结局 | `fs/nfs/nfs4proc.c:632` 返回 `-EAGAIN`；`fs/nfs/nfs4proc.c:584` 返回 `-EBUSY` |
| 固定流程第 6 步：清零 | 状态是栈上的 `exception`，`fs/nfs/nfs4proc.c:4779` |
| 扩展点：做一次 | `_nfs4_proc_access` |
| 扩展点：失败归类 | 框架内置，`fs/nfs/nfs4proc.c:520` 的 `switch(errorcode)` |
| R2 上限要显式选 | 反过来：缺省不限，`softerr` 挂载加模块参数才限 |
| R3 递增封顶 | `fs/nfs/nfs4proc.c:444-447` |
| R7 等待可取消 | `fs/nfs/nfs4proc.c:459-461` |
| R4、R10 到 R14 | 这个例子里没有 |

## 5. 再看一处
USB 键盘鼠标这类设备的驱动，中断传输出错后自己退避重发，一个函数里把时间上限和换手段都写全了：

<!-- src: drivers/hid/usbhid/hid-core.c:161-175 -->
```c
/* When an error occurs, retry at increasing intervals */
if (usbhid->retry_delay == 0) {
	usbhid->retry_delay = 13;	/* Then 26, 52, 104, 104, ... */
	usbhid->stop_retry = jiffies + msecs_to_jiffies(1000);
} else if (usbhid->retry_delay < 100)
	usbhid->retry_delay *= 2;

if (time_after(jiffies, usbhid->stop_retry)) {

	/* Retries failed, so do a port reset unless we lack bandwidth*/
	if (!test_bit(HID_NO_BANDWIDTH, &usbhid->iofl)
	     && !test_and_set_bit(HID_RESET_PENDING, &usbhid->iofl)) {

		schedule_work(&usbhid->reset_work);
		goto done;
```
间隔从 13 毫秒翻倍到 104 毫秒为止；从第一次出错起超过 1000 毫秒（`stop_retry`）就不再原地重发，改排一个端口复位任务（和 S12 升级阶梯串起来）；带宽不够（`HID_NO_BANDWIDTH`）或复位已经排着时不再排复位，继续重发。清零有三处：一次传输成功时 `usbhid->retry_delay = 0`（`drivers/hid/usbhid/hid-core.c:281`），离上一轮的截止时间又过了半秒才出新错（`drivers/hid/usbhid/hid-core.c:158-159`），或者 `hid_restart_io` 恢复收发时（`drivers/hid/usbhid/hid-core.c:1507`）。完成回调按错误码归类：`-EPROTO`、`-ETIME` 这几个调 `hid_io_error`（`drivers/hid/usbhid/hid-core.c:311-317`），设备拔掉（`-ESHUTDOWN`）直接返回不再发（`drivers/hid/usbhid/hid-core.c:308-310`）。
