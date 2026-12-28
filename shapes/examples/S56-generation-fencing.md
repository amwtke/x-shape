# S56 代次隔离：源码走读

> 规格卡：[S56 代次隔离](../S56-generation-fencing.md)｜源码：Linux 7.0｜实例：NFS 服务端 nfsd 给客户端发带号的凭据，客户端拿来读写时比号，对不上就拒
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

负责人换了或单子改了，就发一个只增不减的新号；之后每次写入都带号，落账的那一步比号，旧号的操作当场被拒。

- **生活里**：酒店重新制了房卡：前一位客人的旧卡还在手里，但门锁只认最新那一张。
- **业务里**：定时任务主备切换后旧实例还在写；工单转派后原处理人又点了提交；订单改期后旧的超时关单任务到点；审批撤回重提后旧审批人点了通过。
- **属于**：[X16 期限与心跳](../X16-deadlines-and-heartbeats.md)，迟迟不结束、迟迟没动静，由框架发现并处置。同一个构形下的其它变体：[S36 请求期限与超时处置](../S36-request-deadline.md)、[S37 心跳与租约](../S37-heartbeat-lease.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
NFS 客户端打开文件、加锁，服务端发给它一张凭据，叫 `stateid`。以后读写都要带上。凭据里有两个号：一个写着服务器这次是几点启动的，一个写着这份状态改过几次。服务器重启了，或者状态又变了，客户端手里的旧号就对不上，请求当场被拒。

卡上说得清楚，内核里没有一家把五步走全。nfsd 走得到的是发号、带号、比号、拒绝这几段。它是少数在入口处拒掉别人发来的旧写的内核实例（另一家是第 5 节的持久预留）。它缺两样：号不落盘；比号和写数据不在一把锁里。这里的「旧」也主要是「上次启动时发的」和「状态改之前发的」，和业务里「换了负责人」只在手法上相同。

## 1. 框架这边：固定的流程

先看发号。服务器启动时记下墙钟秒数（`nn->boot_time`，`fs/nfsd/nfs4state.c:8981`）。登记客户端时，客户端号由这个启动时刻加一个递增序号拼成。
<!-- src: fs/nfsd/nfs4state.c:2723-2728 -->
```c
static void gen_clid(struct nfs4_client *clp, struct nfsd_net *nn)
{
	clp->cl_clientid.cl_boot = (u32)nn->boot_time;
	clp->cl_clientid.cl_id = nn->clientid_counter++;
	gen_confirm(clp, nn);
}
```
状态号另有一个。打开、加锁、关闭这类改状态的操作做完，把 `si_generation` 加一，再把新值抄给回应。加和抄在同一把锁里，绕回时跳过 0。
<!-- src: fs/nfsd/nfs4state.c:1200-1204 -->
```c
spin_lock(&stid->sc_lock);
if (unlikely(++src->si_generation == 0))
	src->si_generation = 1;
memcpy(dst, src, sizeof(*dst));
spin_unlock(&stid->sc_lock);
```
读法：
- 第一块是「纪元」：换一次启动，之前发的客户端号整批作废。
- 第二块是单份状态上的只增号（固定流程第 1 步）。它每改一次状态就加，不只在换人时加。
- 固定流程第 2 步要求号先写稳再交出去。这里号只在内存里，改完直接放进回应。

再看比号。客户端拿旧凭据来，第一关是启动时刻。对不上就记一条跟踪事件，返回「过期」。
<!-- src: fs/nfsd/nfs4state.c:2338-2341 -->
```c
if (clid->cl_boot == (u32)nn->boot_time)
	return 0;
trace_nfsd_clid_stale(clid);
return 1;
```
`RENEW`、`SETCLIENTID_CONFIRM` 这类直接带客户端号的操作，回的是 `nfserr_stale_clientid`（`fs/nfsd/nfs4state.c:4715-4716`、`:5621-5622`）。带 `stateid` 来的操作，这个错误会换一个名字再交出去。
<!-- src: fs/nfsd/nfs4state.c:7253-7258 -->
```c
status = set_client(&stateid->si_opaque.so_clid, cstate, nn);
if (status == nfserr_stale_clientid) {
	if (cstate->session)
		return nfserr_bad_stateid;
	return nfserr_stale_stateid;
}
```
读法：
- 重启后旧号拿来做读写，看到的是 `nfserr_stale_stateid`；走会话的客户端看到 `nfserr_bad_stateid`。两种都是拒。
- 启动时刻对得上、服务端却没有这个客户端，返回 `nfserr_expired`（`fs/nfsd/nfs4state.c:5629`）。查不到就拒，不放行。

第二关是状态号。相等放行；比服务端新，判客户端写错了；比服务端旧，回 `nfserr_old_stateid`。
<!-- src: fs/nfsd/nfs4state.c:7143-7162 -->
```c
if (has_session && in->si_generation == 0)
	return nfs_ok;

if (in->si_generation == ref->si_generation)
	return nfs_ok;

/* If the client sends us a stateid from the future, it's buggy: */
if (nfsd4_stateid_generation_after(in, ref))
	return nfserr_bad_stateid;
/*
 * However, we could see a stateid from the past, even from a
 * non-buggy client.  For example, if the client sends a lock
 * while some IO is outstanding, the lock may bump si_generation
 * while the IO is still in flight.  The client could avoid that
 * situation by waiting for responses on all the IO requests,
 * but better performance may result in retrying IO that
 * receives an old_stateid error if requests are rarely
 * reordered in flight:
 */
return nfserr_old_stateid;
```
比号时拿的是这份状态自己的锁，比完就放开。
<!-- src: fs/nfsd/nfs4state.c:7169-7173 -->
```c
spin_lock(&s->sc_lock);
ret = nfsd4_verify_open_stid(s);
if (ret == nfs_ok)
	ret = check_stateid_generation(in, &s->sc_stateid, has_session);
spin_unlock(&s->sc_lock);
```
读法：
- 发号的是服务端，所以超前的号只能是对方错了（固定流程跟着走的第二条）。这里没有「跟上去、自己退位」。
- 开头那两行是放宽：走会话的客户端把状态号填 0，就不比这个号。
- 第一块后半的注释说得很直白：旧号不一定是坏客户端，读写还在路上、同一个客户端又去加锁，就会撞上。

## 2. 业务这边：一个实现者写了什么
接进这套流程的是每一种操作。写操作的做法是：先过公共入口 `nfs4_preprocess_stateid_op`，它查客户端、查状态、比号；过了才去写文件。
<!-- src: fs/nfsd/nfs4proc.c:1338-1353 -->
```c
status = nfs4_preprocess_stateid_op(rqstp, cstate, &cstate->current_fh,
					stateid, WR_STATE, &nf, &stid);
if (status)
	return status;

if (stid) {
	nfsd4_file_mark_deleg_written(stid->sc_file);
	nfs4_put_stid(stid);
}

write->wr_how_written = write->wr_stable_how;
status = nfsd_vfs_write(rqstp, &cstate->current_fh, nf,
			write->wr_offset, &write->wr_payload,
			&cnt, write->wr_how_written,
			(__be32 *)write->wr_verifier.data);
nfsd_file_put(nf);
```
读法：
- 带号（固定流程第 3 步）靠协议：`stateid` 是写请求的一个字段。
- 比号（第 4 步）在第一行的调用里。失败直接返回，文件没有被碰过。
- 真正落账的是 `nfsd_vfs_write`，它在比号的锁之外。比过之后、写完之前，号还可能再变。卡上「比号和落账是同一步」这条，这里做不到。

被拒以后怎么办，写在对面的 NFS 客户端里。服务端重启那一类，客户端先去做状态恢复，恢复完再发原请求。
<!-- src: fs/nfs/nfs4proc.c:558-561 -->
```c
case -NFS4ERR_STALE_STATEID:
case -NFS4ERR_STALE_CLIENTID:
	nfs4_schedule_lease_recovery(clp);
	goto wait_on_recovery;
```
号旧了那一类，直接重试。
<!-- src: fs/nfs/nfs4proc.c:599-600 -->
```c
case -NFS4ERR_OLD_STATEID:
	exception->retry = 1;
```
读法：
- 第一种对应「重新领号」（第 5 步的后半）。
- 第二种只适合同一个负责人自己并发造成的旧号。卡上 R8 写的是被换掉的人不许原样重试，这两段不能照抄到业务里。

## 3. 检查：写错了谁来拦
比号靠每个操作自己去调。走公共入口的自动就比了；加锁、解锁、关闭这类按序号走的操作另有一处调用（`nfs4_seqid_op_checks`，`fs/nfsd/nfs4state.c:7616`）。新写一种操作忘了调，编译器不会说话。

还有一条不带号的路。协议规定了全 0、全 1 两种特殊 `stateid`，公共入口见到它们就转去下面这段，里面没有号可比。
<!-- src: fs/nfsd/nfs4state.c:7123-7131 -->
```c
if (ONE_STATEID(stateid) && (flags & RD_STATE))
	return nfs_ok;
else if (opens_in_grace(net)) {
	/* Answer in remaining cases depends on existence of
	 * conflicting state; so we must wait out the grace period. */
	return nfserr_grace;
} else if (flags & WR_STATE)
	return nfs4_share_conflict(current_fh,
			NFS4_SHARE_DENY_WRITE);
```
读法：
- 带特殊 `stateid` 的写只查两件事：是不是在宽限期里，有没有别人打开时声明了「不许写」。服务器重启过、客户端还不知道，这条路上没有号能认出它。这是协议本身的规定。
- 照这个样子做业务，等于留了一个不带号的写入口，和卡上 R4 相反。
- 运行时拦得住的：纪元对不上、状态号对不上。拦不住的：比完号之后才发生的变化，以及不带号的请求。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：发号 | `gen_clid`（`fs/nfsd/nfs4state.c:2723`）、`nfs4_inc_and_copy_stateid`（`:1196`） |
| 固定流程第 2 步：写成了才生效 | 这里没有，号不落盘 |
| 固定流程第 3 步：带号 | 协议字段 `stateid`，见 `fs/nfsd/nfs4proc.c:1325` |
| 固定流程第 4 步：落账时比号 | 入口处比（`fs/nfsd/nfs4proc.c:1338`），和写数据不是同一步 |
| 固定流程第 5 步：处置 | 服务端只回错误；客户端做恢复或重试（`fs/nfs/nfs4proc.c:558-561`、`:599-600`） |
| 延后动作带号、过时就丢 | 这里没有 |
| 见到更新的号 | 发号方判非法（`fs/nfsd/nfs4state.c:7150-7151`） |
| 号恢复不出来，旧号作废 | 启动时刻对不上一律拒（`fs/nfsd/nfs4state.c:2338`） |
| R1 只增、不用墙钟 | 状态号只增，32 位会绕回；纪元取的正是墙钟秒数，和卡相反 |
| R2、R3 同一次提交、写成才生效 | 这里没有 |
| R4 不留不带号的入口 | 这里没做到：特殊 `stateid` 和会话下的 0 号 |
| R5 比号和落账一步 | 这里没做到，`sc_lock` 只罩住比号 |
| R6 专门的错误 | `nfserr_old_stateid`、`nfserr_stale_stateid`、`nfserr_stale_clientid` |
| R7 查不到就拒 | `nfserr_expired`（`fs/nfsd/nfs4state.c:5629`）、`nfserr_bad_stateid`（`:7263`） |
| R8、R9 停手、重读现状 | 服务端管不着客户端；「重读现状」这里没有 |
| R10 延后动作 | 这里没有 |
| R11 超前号按定好的办 | `fs/nfsd/nfs4state.c:7150-7151` |
| R12 到 R15 | 内核里没有，迁移新增 |

卡头和第 8 节说的话，在这一家上看得很清楚：拒旧号这一段是实的，其余几步要靠业务框架自己补。

## 5. 再看一处
持久预留是另一种拦法。多台主机共用一块盘，接手的一方在盘上抢走预留，盘端在命令执行前按主机身份认人。下面是 NVMe 盘端（`nvmet_pr_check_cmd_access`），认出持有者本人直接放行，别人按预留类型判。
<!-- src: drivers/nvme/target/pr.c:953-957 -->
```c
switch (holder->rtype) {
case NVME_PR_WRITE_EXCLUSIVE:
	if (nvmet_is_req_write_cmd_group(req))
		status = NVME_SC_RESERVATION_CONFLICT | NVME_STATUS_DNR;
	break;
```
读法：
- 这里没有号。换人靠改「谁持有、谁登记过」的名单，旧主机不在名单上就写不进。
- 返回值里带 `NVME_STATUS_DNR`，意思是别重试。被拒的处置直接写在回应里。
- 检查在公共的命令解析路径上调（`drivers/nvme/target/core.c:1142-1143`，命名空间开了预留才查），主机端漏不掉。

检查通过和数据写完之间还有时间。抢占并中止这一种做法，会先停收旧主机的新命令，再等在途的做完，然后才给接手方回成功。
<!-- src: drivers/nvme/target/pr.c:601-606 -->
```c
xa_for_each(&ns->pr_per_ctrl_refs, idx, pc_ref) {
	if (percpu_ref_is_dying(&pc_ref->ref)) {
		wait_for_completion(&pc_ref->free_done);
		reinit_completion(&pc_ref->confirm_done);
		reinit_completion(&pc_ref->free_done);
		percpu_ref_resurrect(&pc_ref->ref);
```
这一段补的正是 nfsd 缺的那个缝：比和写做不成一步，就在换人时排空。业务系统里旧请求没有办法数清的时候，要按卡第 2 节另选兜底。
