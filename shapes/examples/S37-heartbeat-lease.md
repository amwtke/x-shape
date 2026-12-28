# S37 心跳与租约：源码走读

> 规格卡：[S37 心跳与租约](../S37-heartbeat-lease.md)｜源码：Linux 7.0｜实例：nfsd 的 NFSv4 客户端租约（续约、`nfs4_laundromat` 周期检查、过期收回）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

长期存在的一方要定期续约，或者留下「我还在往前走」的记号；框架周期检查，过了期限没动静的统一处置：收回它占的东西、把它摘下，或者报警。被盯的一方自己定时去续（续不上就停手、被告知不认识就重新登记），盯着的一方不等报到、主动去探（连着几次不通才摘、探通了放回），也照这张卡。

- **生活里**：图书馆占座：离开超过半小时没回来，管理员把东西收走，座位让给别人。
- **业务里**：服务实例定期向注册中心报到，连续几次没报到就摘掉；分布式锁带过期时间，持锁的服务挂了锁自动放开；登录会话过期。
- **属于**：[X16 期限与心跳](../X16-deadlines-and-heartbeats.md)，迟迟不结束、迟迟没动静，由框架发现并处置。同一个构形下的其它变体：[S36 请求期限与超时处置](../S36-request-deadline.md)、[S56 代次隔离](../S56-generation-fencing.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 NFS 服务端（nfsd）对 NFSv4 客户端的租约管理。客户端每次发请求或专门的续约操作，服务端就刷新它的时间戳；服务端有一个自己的后台任务 `laundromat_main`，周期性地巡视，把超过租期没动静的客户端收走。续约的一方是客户端，判断过期和回收的一方是服务端，客户端不用来报告自己「到期了」。读完能看到：检查者怎么判断过期、怎么先给宽限、摘下前怎么复查、下一次巡视怎么排；最后在「再看一处」里换成工作队列看门狗，对比「有进展就算」的取法。

## 1. 框架这边：固定的流程
<!-- src: fs/nfsd/nfs4state.c:6689-6697 -->
```c
static bool state_expired(struct laundry_time *lt, time64_t last_refresh)
{
	time64_t time_remaining;

	if (last_refresh < lt->cutoff)
		return true;
	time_remaining = last_refresh - lt->cutoff;
	lt->new_timeo = min(lt->new_timeo, time_remaining);
	return false;
```

<!-- src: fs/nfsd/nfs4state.c:6819-6829 -->
```c
list_for_each_safe(pos, next, &nn->client_lru) {
	clp = list_entry(pos, struct nfs4_client, cl_lru);
	if (clp->cl_state == NFSD4_EXPIRABLE)
		goto exp_client;
	if (!state_expired(lt, clp->cl_time))
		break;
	if (!atomic_read(&clp->cl_rpc_users)) {
		if (clp->cl_state == NFSD4_ACTIVE)
			atomic_inc(&nn->nfsd_courtesy_clients);
		clp->cl_state = NFSD4_COURTESY;
	}
```

<!-- src: fs/nfsd/nfs4state.c:7031-7040 -->
```c
laundromat_main(struct work_struct *laundry)
{
	time64_t t;
	struct delayed_work *dwork = to_delayed_work(laundry);
	struct nfsd_net *nn = container_of(dwork, struct nfsd_net,
					   laundromat_work);

	t = nfs4_laundromat(nn);
	queue_delayed_work(laundry_wq, &nn->laundromat_work, t*HZ);
}
```

读法：
- `state_expired` 是第 4 步：只比较「最后一次刷新的时间」和 `lt->cutoff`，两个量都是服务端自己记的，不看客户端自报的任何时间（R4）。没过期时它还把 `lt->new_timeo` 缩小到最近一个到期点，供下一次排期用。
- `nfs4_get_client_reaplist` 的循环是第 3、4、5 步：`client_lru` 链表按续约先后排列，所以碰到第一个没过期的就 `break`，后面的更新，不用再看。
- `cl_rpc_users` 为零才把状态改成 `NFSD4_COURTESY`，即先给宽限、不立刻回收；有人在用的客户端不进宽限（豁免，R6）。
- `exp_client:` 之后的 `mark_client_expired_locked` 是第 6 步的复查，放在第 3 节细看。
- `laundromat_main` 是第 3 步的检查者：它归框架（nfsd 自己的后台工作项）持有，跑完一轮用 `nfs4_laundromat` 返回的 `t` 排下一轮自己，不靠客户端自觉（R3）。
- 过期线在 `nfs4_laundromat` 里这样算出：
<!-- src: fs/nfsd/nfs4state.c:6929-6932 -->
```c
struct laundry_time lt = {
	.cutoff = ktime_get_boottime_seconds() - nn->nfsd4_lease,
	.new_timeo = nn->nfsd4_lease
};
```

- 过期线是服务端当前时间减租期。租期本身是服务端的配置，不是客户端传来的（R1）。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/nfsd/nfs4state.c:204-207 -->
```c
list_move_tail(&clp->cl_lru, &nn->client_lru);
clp->cl_time = ktime_get_boottime_seconds();
nfsd4_dec_courtesy_client_count(nn, clp);
clp->cl_state = NFSD4_ACTIVE;
```

读法：
- nfsd 里没有「到期回调」可填。实现者只填两个量：租期（缺省 90 秒，`fs/nfsd/nfs4state.c:4902` 的 `nn->nfsd4_lease`，可在运行时改）和续约时刷新什么（`renew_client_locked`，`fs/nfsd/nfs4state.c:191`）。对应卡里「有效期或阈值」「续约方式」两个扩展点。
- 续约的动作很小：把客户端挪到 `client_lru` 的队尾，写 `cl_time`，状态改回 `NFSD4_ACTIVE`（固定流程第 2 步，R2）。因为每次续约都挪到队尾，检查者才能靠「第一个没过期就停」省掉后面的扫描。
- 过期后做什么没有留给实现者：固定是收回（`expire_client`，见 `fs/nfsd/nfs4state.c:6880`）。这是取法一的特点：只有取值，没有到期回调。
- 豁免判定（`cl_rpc_users`）和宽限（`NFSD4_COURTESY`）也写在检查者里，不是业务可插的函数。

## 3. 检查：写错了谁来拦
<!-- src: fs/nfsd/nfs4state.c:195-202 -->
```c
if (is_client_expired(clp)) {
	WARN_ON(1);
	printk("%s: client (clientid %08x/%08x) already expired\n",
		__func__,
		clp->cl_clientid.cl_boot,
		clp->cl_clientid.cl_id);
	return;
}
```

<!-- src: fs/nfsd/nfs4state.c:2486-2495 -->
```c
static __be32 mark_client_expired_locked(struct nfs4_client *clp)
{
	int users = atomic_read(&clp->cl_rpc_users);

	trace_nfsd_mark_client_expired(clp, users);

	if (users)
		return nfserr_jukebox;
	unhash_client_locked(clp);
	return nfs_ok;
```

读法：
- 对已经过期的客户端再续约，会撞上 `WARN_ON(1)`（`fs/nfsd/nfs4state.c:196`）并直接返回：这条检查拦的是「过期之后又被续上」，即固定流程第 6 步的另一半。但它只是告警加拒绝，不是类型检查。
- `mark_client_expired_locked` 是摘下前的复查：只要有请求在用这个客户端（`cl_rpc_users` 非零），返回 `nfserr_jukebox`，调用方不会回收它（R5）。这个函数名带 `_locked`，要求调用者持 `client_lock`，但「持锁」只写在注释里：
<!-- src: fs/nfsd/nfs4state.c:189-190 -->
```c
/* must be called under the client_lock */
static inline void
```
- 所以 R2「刷新要在锁下做」只靠约定（注释，没有 `lockdep_assert_held`，这里没读到）；R5 的互斥靠锁和计数，没有人检查别的子系统是不是也这样写；R3、R4、R6 同样只靠约定。机器检查只有上面那个 `WARN_ON`。
- 过期线用服务端自己的时钟（`ktime_get_boottime_seconds`）算，客户端没有办法影响，这是 R4 的做法；但没有类型或宏拦着别的子系统改成采信对方的时间。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：登记并带有效期 | `fs/nfsd/nfs4state.c:4902` 的 `nn->nfsd4_lease`；每个客户端的 `cl_time` |
| 固定流程第 2 步：续约刷新时间戳 | `fs/nfsd/nfs4state.c:204` 的 `list_move_tail` 与 `:205` 的 `cl_time` |
| 固定流程第 3 步：检查者归框架持有 | `fs/nfsd/nfs4state.c:7031` 的 `laundromat_main` 与 `:7039` 的 `queue_delayed_work` |
| 固定流程第 4 步：框架自己的时钟判断 | `fs/nfsd/nfs4state.c:6689` 的 `state_expired`、`:6930` 的 `.cutoff` |
| 固定流程第 5 步：统一处置 | `fs/nfsd/nfs4state.c:6880` 的 `expire_client` |
| 固定流程第 6 步：与续约只认一个 | `fs/nfsd/nfs4state.c:2492` 的 `if (users)`、`:2493` 的 `nfserr_jukebox` |
| 扩展点：有效期、续约方式 | `nfsd4_lease`；`renew_client_locked` |
| 扩展点：宽限期 | `fs/nfsd/nfs4state.c:6828` 的 `NFSD4_COURTESY` |
| R4 用框架自己的时钟 | `fs/nfsd/nfs4state.c:6930` 的 `ktime_get_boottime_seconds` |
| R5 摘下前复查 | `fs/nfsd/nfs4state.c:2486` 的 `mark_client_expired_locked` |
| 机器检查 | `fs/nfsd/nfs4state.c:196` 的 `WARN_ON(1)`；其余只靠约定 |
| R9 续约间隔从有效期推出 | `fs/nfs/nfs4renewd.c:119` 的 `cl_lease_time` |
| R10 起点按发出时刻记、只往前 | `fs/nfs/nfs40proc.c:131` 的 `data->timestamp = jiffies`、`fs/nfs/nfs4proc.c:756` 的 `time_before` |
| R11 回答分开处理 | `fs/nfs/nfs4state.c:1811` 的 `NFS4ERR_STALE_CLIENTID`、`:1815` 的 `NFS4ERR_EXPIRED`、`:1916` 的 `ETIMEDOUT` |
| R12 先重新建立身份 | `fs/nfs/nfs4state.c:2544` 的 `nfs4_reclaim_lease` |
| R14 一次探测最迟到下一轮判 | `net/ipv4/tcp_timer.c:844` 的 `keepalive_intvl_when` |
| R15 连着几次不通才摘、通一次清零 | `net/ipv4/tcp_timer.c:836` 的 `keepalive_probes`、`net/ipv4/tcp_input.c:4360` 的 `icsk_probes_out` |
| R16 摘后接着探、通了放回（只给位置） | `net/sctp/sm_statefuns.c:1082` 的 `SCTP_CMD_HB_TIMER_UPDATE`、`net/sctp/sm_sideeffect.c:798` 的 `SCTP_TRANSPORT_UP` |
| R17 别的往来已证明活着就不另发 | `net/ipv4/tcp_timer.c:821` 的 `packets_out` |

## 5. 再看一处
这一处是工作队列看门狗，取法二：被盯的一方不「续约」，只要在往前走就顺手留下记号，检查者读记号。
<!-- src: kernel/workqueue.c:3366-3368 -->
```c
				struct work_struct, entry))) {
if (first) {
	worker->pool->last_progress_ts = jiffies;
```

每个工作池的 `last_progress_ts` 在工作者开始处理一批工作时被刷新（`kernel/workqueue.c:3368`）；被盯的代码只多写这一行，不知道有人在盯它。检查者每隔 `thresh` 巡视一次：
<!-- src: kernel/workqueue.c:7703-7712 -->
```c
if (pool->cpu >= 0)
	touched = READ_ONCE(per_cpu(wq_watchdog_touched_cpu, pool->cpu));
else
	touched = READ_ONCE(wq_watchdog_touched);
pool_ts = READ_ONCE(pool->last_progress_ts);

if (time_after(pool_ts, touched))
	ts = pool_ts;
else
	ts = touched;
```

它取池里的进展时间和全局的 `wq_watchdog_touched` 里较新的那个，再和阈值比（`wq_watchdog_thresh` 缺省 30 秒，`kernel/workqueue.c:7583`）。判停滞之后，处置是打印和可选的 panic，不回收任何东西（`show_all_workqueues`，`kernel/workqueue.c:7751`）。

两家的差别就是卡里的两种取法：nfsd 是对方主动续约、过期就回收，所以过期之后要先复查有没有刚续上；工作队列是有进展就算、只报警，所以不存在「迟到的续约」，也就没有第 6 步。

## 6. 再看一处：自己去续
这次 NFS 客户端是被盯的一方，定时任务 `nfs4_renew_state`（`fs/nfs/nfs4renewd.c:55`）自己去续。下一次什么时候跑，从服务端给的有效期推出（`fsinfo->lease_time`，`fs/nfs/nfs4proc.c:5490`）：
<!-- src: fs/nfs/nfs4renewd.c:119-122 -->
```c
timeout = (2 * clp->cl_lease_time) / 3 + (long)clp->cl_last_renewal
	- (long)jiffies;
if (timeout < 5 * HZ)
	timeout = 5 * HZ;
```
排在上次续成之后三分之二个 `cl_lease_time`（`fs/nfs/nfs4renewd.c:119`），最少隔 `5 * HZ`（`fs/nfs/nfs4renewd.c:122`，R9）。续成后记时刻：
<!-- src: fs/nfs/nfs4proc.c:756-757 -->
```c
if (time_before(clp->cl_last_renewal,timestamp))
	clp->cl_last_renewal = timestamp;
```
`timestamp` 是发请求前记的（`data->timestamp = jiffies`，`fs/nfs/nfs40proc.c:131`），不是收到回答的时刻；`time_before` 让它只往前走（`fs/nfs/nfs4proc.c:756`，R10）。`nfs40proc.c` 是 NFSv4.0 的走法；有会话的小版本改发 SEQUENCE（`nfs41_proc_async_sequence`，`fs/nfs/nfs4proc.c:10441`），起点同样在发之前记（`res->sr_timestamp = jiffies`，`fs/nfs/nfs4proc.c:1021`），成功后也走 `do_renew_lease`（`fs/nfs/nfs4proc.c:878`）。4.0 的异步续约出错时，回调一般会让状态管理线程再查一次（`nfs4_schedule_lease_recovery`，`fs/nfs/nfs40proc.c:99`），查到的错误分类处理：
<!-- src: fs/nfs/nfs4state.c:1811-1818 -->
```c
case -NFS4ERR_STALE_CLIENTID:
	set_bit(NFS4CLNT_LEASE_EXPIRED, &clp->cl_state);
	nfs4_state_start_reclaim_reboot(clp);
	break;
case -NFS4ERR_EXPIRED:
	set_bit(NFS4CLNT_LEASE_EXPIRED, &clp->cl_state);
	nfs4_state_start_reclaim_nograce(clp);
	break;
```
`NFS4ERR_STALE_CLIENTID` 和 `NFS4ERR_EXPIRED` 都置 `NFS4CLNT_LEASE_EXPIRED`，回收方式不同（`fs/nfs/nfs4state.c:1811-1817`）；只是超时（`ETIMEDOUT`）不算身份没了，只再置 `NFS4CLNT_CHECK_LEASE`，留给状态管理循环后面再查（`fs/nfs/nfs4state.c:1916-1917`，R11）。身份没了先办这件事：
<!-- src: fs/nfs/nfs4state.c:2541-2548 -->
```c
if (test_bit(NFS4CLNT_LEASE_EXPIRED, &clp->cl_state)) {
	section = "lease expired";
	/* We're going to have to re-establish a clientid */
	status = nfs4_reclaim_lease(clp);
	if (status < 0)
		goto out_error;
	continue;
}
```
`nfs4_reclaim_lease` 返回值不小于 0 就 `continue`，从头再过一遍循环；遇到可以重试的错它也返回 0，但过期标记还在，下一圈还是先办它（`fs/nfs/nfs4state.c:2544-2547`），会话和状态的回收排在后面（R12）。

和 nfsd 那一家比：nfsd 不用自己发什么，拿对方最后来的时间判过期，过期后按宽限和复查的规矩处置；这一侧要自己排定时器、按发出时刻记账、看懂回答、不被认识时重新登记。按时限自己停手，这里没读到。

## 7. 再看一处：主动去探
TCP 保活是盯的一方不等报到。开了 `SOCK_KEEPOPEN` 的连接由 `tcp_keepalive_timer` 定时处理（`net/ipv4/tcp_timer.c:779`）。先看用不用探：
<!-- src: net/ipv4/tcp_timer.c:820-822 -->
```c
/* It is alive without keepalive 8) */
if (tp->packets_out || !tcp_write_queue_empty(sk))
	goto resched;
```
还有没确认的数据（`packets_out`）或发送队列不空就只重新排期（`net/ipv4/tcp_timer.c:821-822`，R17）；空闲时间没满 `keepalive_time_when` 也不探（`net/ipv4/tcp_timer.c:826`）。空闲够久了，先看是不是该断：
<!-- src: net/ipv4/tcp_timer.c:832-840 -->
```c
if ((user_timeout != 0 &&
    elapsed >= msecs_to_jiffies(user_timeout) &&
    icsk->icsk_probes_out > 0) ||
    (user_timeout == 0 &&
    icsk->icsk_probes_out >= keepalive_probes(tp))) {
	tcp_send_active_reset(sk, GFP_ATOMIC,
			      SK_RST_REASON_TCP_KEEPALIVE_TIMEOUT);
	tcp_write_err(sk);
	goto out;
```
没设 `user_timeout` 时，`icsk_probes_out` 到 `keepalive_probes` 次才断（`net/ipv4/tcp_timer.c:835-836`）；设了就按空闲时长算，且至少探过一次（`net/ipv4/tcp_timer.c:832-834`）。断开即 `tcp_write_err`，没有放回（`net/ipv4/tcp_timer.c:839`）。没到就发一个并记数：
<!-- src: net/ipv4/tcp_timer.c:842-844 -->
```c
if (tcp_write_wakeup(sk, LINUX_MIB_TCPKEEPALIVE) <= 0) {
	WRITE_ONCE(icsk->icsk_probes_out, icsk->icsk_probes_out + 1);
	elapsed = keepalive_intvl_when(tp);
```
`tcp_write_wakeup` 返回值不大于 0 就加一：发出去了算，建包失败这类返回负数的出错也算（比如探测包的 `alloc_skb` 失败就 `return -1`，`net/ipv4/tcp_output.c:4532`）。然后隔 `keepalive_intvl_when` 再看（`net/ipv4/tcp_timer.c:842-844`），这期间没收到确认、计数没清零，这一次就算没回音（R14）。返回值大于 0 是本机这一层没发出去，不记数，过 `TCP_RESOURCE_PROBE_INTERVAL` 再试（`net/ipv4/tcp_timer.c:849`）。对方的确认一到就清零：
<!-- src: net/ipv4/tcp_input.c:4360-4361 -->
```c
WRITE_ONCE(icsk->icsk_probes_out, 0);
tp->rcv_tstamp = tcp_jiffies32;
```
`icsk_probes_out` 归零（`net/ipv4/tcp_input.c:4360`），所以没设 `user_timeout` 时要连着几次没回音才断（R15）。

和 nfsd 那一家比：nfsd 只比一个时间戳；这里要自己发、自己数。想看摘掉后还能放回的，看 SCTP：路径摘了照样排 `SCTP_CMD_HB_TIMER_UPDATE`（`net/sctp/sm_statefuns.c:1082`，整条连接的错误数到了 `max_retrans` 时是整条拆掉，不在此列），收到回应置回 `SCTP_TRANSPORT_UP`（`net/sctp/sm_sideeffect.c:796-798`，R16）。
