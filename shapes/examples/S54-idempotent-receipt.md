# S54 幂等受理：源码走读

> 规格卡：[S54 幂等受理](../S54-idempotent-receipt.md)｜源码：Linux 7.0｜实例：NFS 服务端的重复应答缓存，客户端没收到应答会把同一个请求再发一次，服务端靠它避免删两次、改两次
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

同一件事又来了一遍，受理的一方按键认出来：没办过的登记并办理；在办的、办完的、办坏的、结局不明的，各按事先定好的处置回话，不办两遍。

- **生活里**：快递柜取件：同一个包裹的取件通知发了三遍，柜门只开一次，再扫就告诉你已经取走。
- **业务里**：支付请求超时后商户按原订单号重发；运营把结算任务点了两次；第三方回调重复推送；昨天失败的批量任务今天重新提交。
- **属于**：[X08 状态机](../X08-state-machine.md)，对象在有限个状态之间按规定的路线流转。同一个构形下的其它变体：[P02 状态机](../examples/P02-statemachine.md)、[S42 一次性凭据](../S42-one-time-credential.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
NFS 客户端发出请求后等不到应答，就带着同一个编号重发。服务端分不清是请求丢了还是应答丢了。读文件重做一遍没事，创建、删除、改属性重做一遍就会出错或改坏。nfsd 的做法是：办之前先按请求的身份占一条记录；同一个请求再来，还在办的丢掉，办完的把存下的应答原样发回去。
它走全了卡上「认重复、回话、清记录」这几步。记录只在内存里，所以「记录和业务一起提交」这一步这里没有。

## 1. 框架这边：固定的流程

总的分派写在 `nfsd_dispatch` 里。查记录的函数只给三种结论，业务过程 `pc_func` 只在 `RC_DOIT` 时被调。
<!-- src: fs/nfsd/nfssvc.c:1002-1014 -->
```c
switch (nfsd_cache_lookup(rqstp, start, len, &rp)) {
case RC_DOIT:
	break;
case RC_REPLY:
	goto out_cached_reply;
case RC_DROPIT:
	goto out_dropit;
}

nfs_reply = xdr_inline_decode(&rqstp->rq_res_stream, 0);
*statp = proc->pc_func(rqstp);
if (test_bit(RQ_DROPME, &rqstp->rq_flags))
	goto out_update_drop;
```
读的时候看三个分支：照常办、回缓存、丢掉。过程函数自己看不到缓存，没法绕过它决定办不办。

**第 1 步，取身份键。** 键由请求编号、过程号、来源地址和端口、协议、版本、参数长度、参数校验和拼成。
<!-- src: fs/nfsd/nfscache.c:101-108 -->
```c
rp->c_key.k_xid = rqstp->rq_xid;
rp->c_key.k_proc = rqstp->rq_proc;
rpc_copy_addr((struct sockaddr *)&rp->c_key.k_addr, svc_addr(rqstp));
rpc_set_port((struct sockaddr *)&rp->c_key.k_addr, rpc_get_port(svc_addr(rqstp)));
rp->c_key.k_prot = rqstp->rq_prot;
rp->c_key.k_vers = rqstp->rq_vers;
rp->c_key.k_len = rqstp->rq_arg.len;
rp->c_key.k_csum = csum;
```
`rq_xid` 是对方给的编号，客户端在请求初始化时分一次，重发沿用（`net/sunrpc/xprt.c:1892`）。地址进键，就是「加上调用方范围」。校验和也进了键，这一点和卡不一样，第 3 节再看。

**第 2 步，挡过期的老请求。** 这里没有。记录清掉以后，同一个请求再来就当新的办。

**第 3 步，一步占位。** 查找和插入是同一个动作，在同一把桶锁里做完。插进去的随即标成在办。
<!-- src: fs/nfsd/nfscache.c:493-499 -->
```c
spin_lock(&b->cache_lock);
found = nfsd_cache_insert(b, rp, nn);
if (found != rp)
	goto found_entry;
*cacherep = rp;
rp->c_state = RC_INPROG;
nfsd_prune_bucket_locked(nn, b, 3, &dispose);
```
`nfsd_cache_insert` 找到同键的就返回旧记录，找不到才把新记录挂上树。没有「先查一遍，回头再插」的空当。

**第 4、5 步，撞上了按状态回话。** 缺省结论先定成丢掉。还在办的到这里就结束，客户端以后还会重发。
<!-- src: fs/nfsd/nfscache.c:509-518 -->
```c
found_entry:
	/* We found a matching entry which is either in progress or done. */
	nfsd_reply_cache_free_locked(NULL, rp, nn);
	nfsd_stats_rc_hits_inc(nn);
	rtn = RC_DROPIT;
	rp = found;

	/* Request being processed */
	if (rp->c_state == RC_INPROG)
		goto out_trace;
```
往下是办完的记录。中间先查来源端口（`c_secure`，`fs/nfsd/nfscache.c:523`）：记录是特权端口发来的请求留下的，这次却从普通端口来，就不给缓存。查过了才按当初存的类型回话。
<!-- src: fs/nfsd/nfscache.c:526-541 -->
```c
/* Compose RPC reply header */
switch (rp->c_type) {
case RC_NOCACHE:
	break;
case RC_REPLSTAT:
	xdr_stream_encode_be32(&rqstp->rq_res_stream, rp->c_replstat);
	rtn = RC_REPLY;
	break;
case RC_REPLBUFF:
	if (!nfsd_cache_append(rqstp, &rp->c_replvec))
		goto out_unlock; /* should not happen */
	rtn = RC_REPLY;
	break;
default:
	WARN_ONCE(1, "nfsd: bad repcache type %d\n", rp->c_type);
}
```
有两种存法：只存一个状态码，或者存整段应答体。两种都是当时存下的那份，不重新查、不重新办。

**第 6、7 步，办完记结论。** `pc_func` 返回、应答编码好以后，调 `nfsd_cache_update`。它先把应答内容拷进记录，最后在锁里改状态。
<!-- src: fs/nfsd/nfscache.c:616-622 -->
```c
spin_lock(&b->cache_lock);
nfsd_stats_drc_mem_usage_add(nn, bufsize);
lru_put_end(b, rp);
rp->c_secure = test_bit(RQ_SECURE, &rqstp->rq_flags);
rp->c_type = cachetype;
rp->c_state = RC_DONE;
spin_unlock(&b->cache_lock);
```
`RC_DONE` 是最后一个写的字段。别的线程在同一把锁里看到它时，内容已经齐了。记结论和过程函数改文件系统是两件事，中间没有事务把它们绑在一起。
没做出应答的（`RQ_DROPME` 或编码失败），传 `RC_NOCACHE` 把记录删掉（`fs/nfsd/nfssvc.c:1035`、`fs/nfsd/nfssvc.c:1041`），下次重发照新的办。编码失败时 `pc_func` 已经执行过了，重发会再做一遍。

**第 8 步，清记录。** 只有办完的记录会挂进淘汰链（`lru_put_end`，`fs/nfsd/nfscache.c:618`），在办的清不到。
<!-- src: fs/nfsd/nfscache.c:269-280 -->
```c
/* The bucket LRU is ordered oldest-first. */
list_for_each_entry_safe(rp, tmp, &b->lru_head, c_lru) {
	if (atomic_read(&nn->num_drc_entries) <= nn->max_drc_entries &&
	    time_before(expiry, rp->c_timestamp))
		break;

	nfsd_cacherep_unlink_locked(nn, b, rp);
	list_add(&rp->c_lru, dispose);

	if (max && ++freed > max)
		break;
}
```
链表最老的在前。条数没超上限、又没到期（`RC_EXPIRE`，120 秒，`fs/nfsd/cache.h:76`）就停。反过来读：超了上限，没到期的也会被挤掉。

## 2. 业务这边：一个实现者写了什么
在这套机制里，每个 NFS 过程的作者要填的只有过程表里的一行声明：缓不缓，缓哪一种。下面是 NFSv3 的改属性。
<!-- src: fs/nfsd/nfs3proc.c:810-822 -->
```c
},
[NFS3PROC_SETATTR] = {
	.pc_func = nfsd3_proc_setattr,
	.pc_decode = nfs3svc_decode_sattrargs,
	.pc_encode = nfs3svc_encode_wccstatres,
	.pc_release = nfs3svc_release_fhandle,
	.pc_argsize = sizeof(struct nfsd3_sattrargs),
	.pc_argzero = sizeof(struct nfsd3_sattrargs),
	.pc_ressize = sizeof(struct nfsd3_wccstatres),
	.pc_cachetype = RC_REPLBUFF,
	.pc_xdrressize = ST+WC,
	.pc_name = "SETATTR",
},
```
- `.pc_func` 是办理函数。它照常改属性，一行缓存代码都不用写。
- `.pc_cachetype = RC_REPLBUFF` 表示要存整段应答。读类过程写 `RC_NOCACHE`，例如 `GETATTR`（`fs/nfsd/nfs3proc.c:795`），重做一遍无害。
- 身份键、占位、在办怎么回、存多久，过程作者都改不了。
- 卡上的处置表在这里是写死的：在办丢掉，办完回缓存。没有「失败过」和「结局不明」两格。

## 3. 检查：写错了谁来拦

同一个编号、内容却变了，算什么？nfsd 把校验和放进键，比出来不同就是两个请求，只记一笔数。
<!-- src: fs/nfsd/nfscache.c:393-399 -->
```c
if (key->c_key.k_xid == rp->c_key.k_xid &&
    key->c_key.k_csum != rp->c_key.k_csum) {
	nfsd_stats_payload_misses_inc(nn);
	trace_nfsd_drc_mismatch(nn, key, rp);
}

return memcmp(&key->c_key, &rp->c_key, sizeof(key->c_key));
```
卡要求同键内容不同就拒绝并报出来（R5）。这里新请求照办，只有统计计数和跟踪点能看出来。校验和也只算请求前 256 字节（`RC_CSUMLEN`，`fs/nfsd/cache.h:79`）。

应答超过 256 字节的，记录直接删掉（`len > (256 >> 2)`，`fs/nfsd/nfscache.c:590`），重发会再办一次。过程作者声明了要缓存，实际没缓存，没有任何报错。

- 运行时能拦的：查和插在桶锁里（清理函数另有锁断言，`fs/nfsd/nfscache.c:267`）；缓存类型不认识时 `WARN_ONCE`（`fs/nfsd/nfscache.c:540`）。
- 没有机器拦的：过程本该缓存却写成 `RC_NOCACHE`。表项漏写这一项时，值是 0，正好就是 `RC_NOCACHE`，缺省是不防重。
- 记录分配不到时直接办（`if (!rp)`，`fs/nfsd/nfscache.c:489-490`）。卡的 R14 要回「稍后再来」，方向相反。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：取身份键 | `fs/nfsd/nfscache.c:101-108`，键里还带校验和 |
| 固定流程第 2 步：挡过期老请求 | 这里没有 |
| 固定流程第 3 步：一步占位 | `fs/nfsd/nfscache.c:493-498` 的桶锁加 `RC_INPROG` |
| 固定流程第 4 步：核对调用方和指纹 | 地址在键里，另查 `fs/nfsd/nfscache.c:523` 的 `c_secure`；指纹不同不拒绝 |
| 固定流程第 5 步：按状态回话 | 在办 `RC_DROPIT`，办完 `RC_REPLY`，见 `fs/nfsd/nfscache.c:509-541` |
| 固定流程第 6 步：占到了才办 | `fs/nfsd/nfssvc.c:1002-1012` |
| 固定流程第 7 步：结论和改动一起落 | 这里没有；结论单独写进内存（`fs/nfsd/nfscache.c:616-621`） |
| 固定流程第 8 步：过了保留期才清 | `fs/nfsd/nfscache.c:263-279`；超上限时不等到期 |
| 扩展点 | 身份键、处置表、过期判法由框架写死；过程作者只填 `.pc_func` 和缓存类型 |
| R1 查和插一步，R2 在办不再办，R4 结论写全才可见 | 满足（`RC_DONE` 最后置） |
| R3 有结论的不再办 | 存下的照回；没存下、记录删掉的会重做 |
| R5 内容不同要拒绝 | 不满足，当新请求办 |
| R6 按调用方分范围 | 地址进键；`c_secure` 不过关时照新请求办，卡要求拒绝 |
| R10 只清有结论的 | 满足；上限最多 `256*1024` 条（`fs/nfsd/nfscache.c:74`） |
| R11 过期的拒绝，R14 记不下就不办 | 不满足，内核照办 |
| R7、R9、R12、R15 | 这里没有 |

## 5. 再看一处
SCTP 的地址重配是另一个子系统。对端丢了确认会重发同一条配置。键是关联内递增的序号，所以不用按任意键存记录，只要记下「下一个该来几号」和还可能被问到的旧应答。
<!-- src: net/sctp/sm_statefuns.c:3949-3964 -->
```c
	 */
	asconf_ack = sctp_assoc_lookup_asconf_ack(asoc, hdr->serial);
	if (!asconf_ack)
		return SCTP_DISPOSITION_DISCARD;

	/* Reset the transport so that we select the correct one
	 * this time around.  This is to make sure that we don't
	 * accidentally use a stale transport that's been removed.
	 */
	asconf_ack->transport = NULL;
} else {
	/* ADDIP 5.2 E5) Otherwise, the ASCONF Chunk is discarded since
	 * it must be either a stale packet or from an attacker.
	 */
	return SCTP_DISPOSITION_DISCARD;
}
```
上面跳过的分支是期望号：办它，并把应答存起来。这一段是另外两种：旧号查缓存，查到就把当时的应答再发一次，查不到静静丢掉；超前的号也丢。查缓存时，还在发送队列里的应答会被跳过（`sctp_chunk_pending`，`net/sctp/associola.c:1689`）。
和 nfsd 比，有两点不同。旧号查不到时它丢掉，不会重做，这正好是卡上第 2 步要的方向。它不比内容，序号对上就认。
