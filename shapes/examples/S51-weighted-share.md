# S51 按权重分配：源码走读

> 规格卡：[S51 按权重分配](../S51-weighted-share.md)｜源码：Linux 7.0｜实例：IPVS 的加权轮转：核心管后端的增删改和每个连接的分派，调度器只写怎么按权重挑
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

几方各带一个权重，框架按比例把请求或资源分给它们。

- **生活里**：合伙开店按出资比例分红：投得多的多拿，比例写在合伙协议上，改比例就改协议。
- **业务里**：灰度发布按比例放量、多家供应商按合同比例分单、AB 实验分桶、多个支付渠道按权重分流、几类任务按比例分处理能力。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S27 双水位背压](../S27-watermark-backpressure.md)、[S47 按键限速](../S47-rate-limit.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S49 硬上限](../S49-hard-cap.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
IPVS 是内核里的四层负载均衡：一个虚拟服务后面挂几台真实服务器，每台配一个权重。新连接来了，核心叫当前绑定的调度器挑一台。这里看的是加权轮转（`wrr`）。比例只写在各台的权重里，谁来分、什么时候重算由核心定，调度器的作者只写「怎么按权重挑」这一小块。这个例子分的是请求个数（连接数），不管每个连接用多少资源；分资源量的写法在规格卡第 2 节。

## 1. 框架这边：固定的流程
权重在登记处校验，负数直接拒：

<!-- src: net/netfilter/ipvs/ip_vs_ctl.c:1133-1136 -->
```c
if (udest->weight < 0) {
	pr_err("%s(): server weight less than zero\n", __func__);
	return -ERANGE;
}
```

后端挂进服务或参数改动之后，核心通知调度器重算：

<!-- src: net/netfilter/ipvs/ip_vs_ctl.c:1039-1049 -->
```c
if (add) {
	list_add_rcu(&dest->n_list, &svc->destinations);
	svc->num_dests++;
	sched = rcu_dereference_protected(svc->scheduler, 1);
	if (sched && sched->add_dest)
		sched->add_dest(svc, dest);
} else {
	sched = rcu_dereference_protected(svc->scheduler, 1);
	if (sched && sched->upd_dest)
		sched->upd_dest(svc, dest);
}
```

没开会话保持的服务，新连接走到这里，由核心调调度器挑一台：

<!-- src: net/netfilter/ipvs/ip_vs_core.c:523-534 -->
```c
sched = rcu_dereference(svc->scheduler);
if (sched) {
	/* read svc->sched_data after svc->scheduler */
	smp_rmb();
	dest = sched->schedule(svc, skb, iph);
} else {
	dest = NULL;
}
if (dest == NULL) {
	IP_VS_DBG(1, "Schedule: no dest found.\n");
	return NULL;
}
```

读法：
- 第一块是固定流程第 1 步。`udest` 是用户态传进来的后端参数。权重 0 是允许的，意思是「不接新连接」。同样的判断在改后端的入口还有一份（`net/netfilter/ipvs/ip_vs_ctl.c:1203`）。
- 第二块是第 2 步：新增走 `add_dest`，修改走 `upd_dest`，删除走 `del_dest`（`net/netfilter/ipvs/ip_vs_ctl.c:1294`）。调度器不用自己盯着权重变没变。
- 第三块是第 3 步：核心只认 `sched->schedule` 返回的那一台。返回空就记一句 `no dest found`，这个连接分不出去，没有默认后端（R6）。调用方传进去的是服务和报文，指定不了目标（R1）。开了会话保持的服务走另一条路：先找这个客户的连接模板，没有可用的模板才调同一个 `schedule`（`net/netfilter/ipvs/ip_vs_core.c:352`）。

## 2. 业务这边：一个实现者写了什么
调度器要填的表：

<!-- src: include/net/ip_vs.h:766-780 -->
```c
/* scheduler initializing service */
int (*init_service)(struct ip_vs_service *svc);
/* scheduling service finish */
void (*done_service)(struct ip_vs_service *svc);
/* dest is linked */
int (*add_dest)(struct ip_vs_service *svc, struct ip_vs_dest *dest);
/* dest is unlinked */
int (*del_dest)(struct ip_vs_service *svc, struct ip_vs_dest *dest);
/* dest is updated */
int (*upd_dest)(struct ip_vs_service *svc, struct ip_vs_dest *dest);

/* selecting a server from the given service */
struct ip_vs_dest* (*schedule)(struct ip_vs_service *svc,
			       const struct sk_buff *skb,
			       struct ip_vs_iphdr *iph);
```

`wrr` 实际填了这些：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:240-249 -->
```c
	.refcnt =		ATOMIC_INIT(0),
	.module =		THIS_MODULE,
	.n_list =		LIST_HEAD_INIT(ip_vs_wrr_scheduler.n_list),
	.init_service =		ip_vs_wrr_init_svc,
	.done_service =		ip_vs_wrr_done_svc,
	.add_dest =		ip_vs_wrr_dest_changed,
	.del_dest =		ip_vs_wrr_dest_changed,
	.upd_dest =		ip_vs_wrr_dest_changed,
	.schedule =		ip_vs_wrr_schedule,
};
```

权重一变就重算步长和最大权重：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:142-149 -->
```c
spin_lock_bh(&svc->sched_lock);
mark->cl = list_entry(&svc->destinations, struct ip_vs_dest, n_list);
mark->di = ip_vs_wrr_gcd_weight(svc);
mark->mw = ip_vs_wrr_max_weight(svc) - (mark->di - 1);
if (mark->cw > mark->mw || !mark->cw)
	mark->cw = mark->mw;
else if (mark->di > 1)
	mark->cw = (mark->cw / mark->di) * mark->di + 1;
```

挑的时候从上次停的位置往后找权重够大的：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:176-185 -->
```c
list_for_each_entry_continue_rcu(dest,
				 &svc->destinations,
				 n_list) {
	if (!(dest->flags & IP_VS_DEST_F_OVERLOAD) &&
	    atomic_read(&dest->weight) >= mark->cw)
		goto found;
	if (dest == stop)
		goto err_over;
}
mark->cw -= mark->di;
```

一圈走完还没找到，门槛降一档再来：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:186-188 -->
```c
if (mark->cw <= 0) {
	mark->cw = mark->mw;
	/* Stop if we tried last pass from first dest:
```

读法：
- 增、删、改三个回调指向同一个函数 `ip_vs_wrr_dest_changed`：不做增量修补，每次从全部后端重新算。
- `di` 是所有正权重的最大公约数，`mw` 由最大权重减 `di - 1` 得到。`cw` 是当前门槛，从 `mw` 起每圈减 `di`。权重越大，够得着门槛的圈数越多，被选的次数就越多。
- 挑选那段同时做了第 4 步：带 `IP_VS_DEST_F_OVERLOAD` 标志的跳过。它那一份自然由其余几台按各自的权重接着分。
- 权重为 0 的永远够不着门槛：`cw` 减到 0 或以下就回到 `mw`，比较时它总是正数。
- 重算和挑选都在 `sched_lock` 里（`net/netfilter/ipvs/ip_vs_wrr.c:142`、`net/netfilter/ipvs/ip_vs_wrr.c:168`），挑的一方看不到算了一半的步长（R4）。后端的权重本身是单独的原子量，在锁外就改了（`net/netfilter/ipvs/ip_vs_ctl.c:985`），所以改动的那一瞬间按旧步长挑新权重是可能的，源文件开头的注释为此让最后一圈的门槛落到 1。

## 3. 检查：写错了谁来拦
全部权重为 0、或没有后端时：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:170-172 -->
```c
/* No available dests? */
if (mark->mw == 0)
	goto err_noavail;
```

两种「分不出去」分开记：

<!-- src: net/netfilter/ipvs/ip_vs_wrr.c:223-234 -->
```c
err_noavail:
	mark->cl = dest;
	dest = NULL;
	ip_vs_scheduler_err(svc, "no destination available");
	goto out;

err_over:
	mark->cl = dest;
	dest = NULL;
	ip_vs_scheduler_err(svc, "no destination available: "
			    "all destinations are overloaded");
	goto out;
```

读法：
- `mw` 等于 0 直接跳到 `err_noavail`。算公约数时一个正权重都没有则返回 1（`net/netfilter/ipvs/ip_vs_wrr.c:83`），所以不会除零。
- 「没有可用」和「全部过载」是两条不同的日志。返回值都是空，核心照第 1 节第三块处理。
- 有机器拦的：负权重返回 `-ERANGE`。调度器注册时查的是 `name` 非空、没有重复挂、不重名（`net/netfilter/ipvs/ip_vs_sched.c:175`），`schedule` 填没填不查。
- 没有机器拦的：某个调度器写得不成比例。内核里没有对 `wrr` 实际份额的检查；规格卡第 7 节要求业务实现自己测。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：登记并校验 | `net/netfilter/ipvs/ip_vs_ctl.c:1133` 的 `udest->weight < 0` |
| 固定流程第 2 步：变了就重算 | `net/netfilter/ipvs/ip_vs_ctl.c:1044` 的 `sched->add_dest`，落到 `net/netfilter/ipvs/ip_vs_wrr.c:137` 的 `ip_vs_wrr_dest_changed` |
| 固定流程第 3 步：选一方 | `net/netfilter/ipvs/ip_vs_core.c:527` 调 `sched->schedule` |
| 固定流程第 4 步：不可用 | `net/netfilter/ipvs/ip_vs_wrr.c:179` 跳过 `IP_VS_DEST_F_OVERLOAD` |
| 固定流程第 5 步：份额成比例 | 由轮转算法保证，没有检查 |
| 扩展点：各方及权重 | 每个后端的 `weight`，写入处是 `net/netfilter/ipvs/ip_vs_ctl.c:985` 的 `atomic_set` |
| 扩展点：按什么选 | 换调度器；`struct ip_vs_scheduler`（`include/net/ip_vs.h:760`） |
| R3 变了必须重算、和为 0 不除 | `net/netfilter/ipvs/ip_vs_wrr.c:171` 的 `mark->mw == 0` |
| R7 按键稳定 | 轮转不按键，这个例子没有 |
| R8、R9 | 内核里没有，迁移新增 |

## 5. 再看一处
多路径路由用另一种算法：先把权重换成区间，再看报文的哈希落在哪一段。

<!-- src: net/ipv4/fib_semantics.c:845-860 -->
```c
w = 0;
change_nexthops(fi) {
	int upper_bound;

	if (nexthop_nh->fib_nh_flags & RTNH_F_DEAD) {
		upper_bound = -1;
	} else if (ip_ignore_linkdown(nexthop_nh->fib_nh_dev) &&
		   nexthop_nh->fib_nh_flags & RTNH_F_LINKDOWN) {
		upper_bound = -1;
	} else {
		w += nexthop_nh->fib_nh_weight;
		upper_bound = DIV_ROUND_CLOSEST_ULL((u64)w << 31,
						    total) - 1;
	}

	atomic_set(&nexthop_nh->fib_nh_upper_bound, upper_bound);
```

`fib_rebalance` 在建路由和网卡状态变化时算：死掉的下一跳（以及设了忽略断链时断链的）上沿记成 -1，其余按累加权重划分 31 位的哈希值域。选的时候 `fib_select_multipath` 一般取第一个 `hash <= nh_upper_bound` 的（`net/ipv4/fib_semantics.c:2194`）；如果流已经定了源地址，源地址对得上的下一跳优先（`net/ipv4/fib_semantics.c:2192`）。和 `wrr` 比：同一个连接的报文哈希相同，只要权重和链路状态没变就落到同一条路，不用记任何轮转进度；代价是份额靠哈希分布，权重一改区间整体移动。
