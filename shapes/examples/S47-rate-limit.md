# S47 按键限速：源码走读

> 规格卡：[S47 按键限速](../S47-rate-limit.md)｜源码：Linux 7.0｜实例：netfilter 的 hashlimit 匹配：每个来源（或目的、端口）各一个令牌桶，闲置的定时回收
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

同一个键（用户、合作方、接口、来源地址）单位时间里最多放过多少次：每个键一份额度，随时间自己补回来；「够不够」和「扣掉」是一步，不够就拒或让它等，用了不用归还。

- **生活里**：景区每个入口每分钟只放这么多人，过一分钟名额自己又有了。
- **业务里**：短信验证码每号每分钟一条、开放平台按合作方限每秒请求数、登录尝试限频、告警合并。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S27 双水位背压](../S27-watermark-backpressure.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S49 硬上限](../S49-hard-cap.md)、[S51 按权重分配](../S51-weighted-share.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是防火墙里的 `hashlimit`。管理员写一条规则：「同一个来源地址每秒最多放过这么多个包，可以攒这么多」。引擎给每个来源各开一个桶，包来了找到自己的桶，按过去的时间补，够就扣掉、算匹配，不够就算超限；一阵子没动静的桶删掉。取哪些字段当键、速率和突发量是规则里填的，找桶、补、扣、回收都在引擎里。

## 1. 框架这边：固定的流程

第 1、2 步，取键、找桶、没有就建：

<!-- src: net/netfilter/xt_hashlimit.c:737-747 -->
```c
if (hashlimit_init_dst(hinfo, &dst, skb, par->thoff) < 0)
	goto hotdrop;

local_bh_disable();
dh = dsthash_find(hinfo, &dst);
if (dh == NULL) {
	dh = dsthash_alloc_init(hinfo, &dst, &race);
	if (dh == NULL) {
		local_bh_enable();
		goto hotdrop;
	} else if (race) {
```

第 3 步之前先分清是刚建的还是老的：

<!-- src: net/netfilter/xt_hashlimit.c:748-759 -->
```c
		/* Already got an entry, update expiration timeout */
		dh->expires = now + msecs_to_jiffies(hinfo->cfg.expire);
		rateinfo_recalc(dh, now, hinfo->cfg.mode, revision);
	} else {
		dh->expires = jiffies + msecs_to_jiffies(hinfo->cfg.expire);
		rateinfo_init(dh, hinfo, revision);
	}
} else {
	/* update expiration timeout */
	dh->expires = now + msecs_to_jiffies(hinfo->cfg.expire);
	rateinfo_recalc(dh, now, hinfo->cfg.mode, revision);
}
```

补额度按经过的时间乘每单位时间的额度，末尾封顶（按包计数的分支）：

<!-- src: net/netfilter/xt_hashlimit.c:564-572 -->
```c
	}
} else {
	cpj = (revision == 1) ?
		CREDITS_PER_JIFFY_v1 : CREDITS_PER_JIFFY;
	dh->rateinfo.credit += delta * cpj;
	cap = dh->rateinfo.credit_cap;
}
if (dh->rateinfo.credit > cap)
	dh->rateinfo.credit = cap;
```

第 4 步，判和扣：

<!-- src: net/netfilter/xt_hashlimit.c:780-785 -->
```c
if (dh->rateinfo.credit >= cost) {
	/* below the limit */
	dh->rateinfo.credit -= cost;
	spin_unlock(&dh->lock);
	local_bh_enable();
	return !(cfg->mode & XT_HASHLIMIT_INVERT);
```

第 5 步，定时任务删过期的桶，条件里只看 `expires`，不看回满没有：

<!-- src: net/netfilter/xt_hashlimit.c:372-375 -->
```c
hlist_for_each_entry_safe(dh, n, head, node) {
	if (time_after_eq(jiffies, dh->expires) || select_all)
		dsthash_free(ht, dh);
}
```

读法：
- 第一块：`hashlimit_init_dst` 按规则从包里拼出键，拼不出来走 `hotdrop` 把包丢掉（R4）。`dsthash_find` 找到桶时顺手把这个桶的锁拿上（`spin_lock`，`net/netfilter/xt_hashlimit.c:207`）；找不到就 `dsthash_alloc_init` 建一个，返回时同样锁着。
- 第二块：两个包同时发现没有桶时，建桶函数在表锁里再查一遍，输的那个拿到现成的（`race`），走「补」；赢的走 `rateinfo_init`，桶是满的（R2）。每次访问都刷新 `dh->expires`，被拒的访问也算。
- 第四块：够就减掉 `cost`、放锁、返回匹配；按包计数时，不够就什么都不减，落到 `overlimit`（R3）。从拿锁到放锁之间是同一个临界区（R1）。没有任何「用完归还」的入口。

## 2. 业务这边：一个实现者写了什么

这里的「实现者」是写规则的人，填的是参数：

<!-- src: include/uapi/linux/netfilter/xt_hashlimit.h:84-97 -->
```c
struct hashlimit_cfg3 {
	__u64 avg;		/* Average secs between packets * scale */
	__u64 burst;		/* Period multiplier for upper limit. */
	__u32 mode;		/* bitmask of XT_HASHLIMIT_HASH_* */

	/* user specified */
	__u32 size;		/* how many buckets */
	__u32 max;		/* max number of entries */
	__u32 gc_interval;	/* gc interval */
	__u32 expire;		/* when do entries expire? */

	__u32 interval;
	__u8 srcmask, dstmask;
};
```

引擎按这些参数给新桶赋初值：

<!-- src: net/netfilter/xt_hashlimit.c:600-605 -->
```c
} else {
	dh->rateinfo.credit = user2credits(hinfo->cfg.avg *
					   hinfo->cfg.burst, revision);
	dh->rateinfo.cost = user2credits(hinfo->cfg.avg, revision);
	dh->rateinfo.credit_cap = dh->rateinfo.credit;
}
```

键怎么拼也由参数决定：

<!-- src: net/netfilter/xt_hashlimit.c:647-658 -->
```c
memset(dst, 0, sizeof(*dst));

switch (hinfo->family) {
case NFPROTO_IPV4:
	if (hinfo->cfg.mode & XT_HASHLIMIT_HASH_DIP)
		dst->ip.dst = maskl(ip_hdr(skb)->daddr,
		              hinfo->cfg.dstmask);
	if (hinfo->cfg.mode & XT_HASHLIMIT_HASH_SIP)
		dst->ip.src = maskl(ip_hdr(skb)->saddr,
		              hinfo->cfg.srcmask);

	if (!(hinfo->cfg.mode &
```

读法：
- `avg` 是两个包之间的平均间隔（乘了放大倍数），`burst` 是能攒几份，`mode` 说拿哪些字段当键，`max` 是桶的条数上限，`expire` 是闲多久删。
- 按包计数时，初始余量是 `avg * burst` 换算出的额度，`cost` 是过一次扣多少，`credit_cap` 就等于初始余量：新桶是满的，也最多这么满。按字节计和「测当前速率」两种模式另有算法，本页不展开。
- `mode` 选了目的地址或源地址才填进 `dst`，可带掩码归并；一项都不选时 `dst` 全零，大家落在同一个桶里。

## 3. 检查：写错了谁来拦

装规则时校验参数：

<!-- src: net/netfilter/xt_hashlimit.c:848-849 -->
```c
if (cfg->gc_interval == 0 || cfg->expire == 0)
	return -EINVAL;
```

<!-- src: net/netfilter/xt_hashlimit.c:889-895 -->
```c
} else if (cfg->burst == 0 ||
	   user2credits(cfg->avg * cfg->burst, revision) <
	   user2credits(cfg->avg, revision)) {
	pr_info_ratelimited("overflow, try lower: %llu/%llu\n",
			    cfg->avg, cfg->burst);
	return -ERANGE;
}
```

运行时的条数上限：

<!-- src: net/netfilter/xt_hashlimit.c:240-245 -->
```c
if (ht->cfg.max && ht->count >= ht->cfg.max) {
	/* FIXME: do something. question is what.. */
	net_err_ratelimited("max count of %u reached\n", ht->cfg.max);
	ent = NULL;
} else
	ent = kmem_cache_alloc(hashlimit_cachep, GFP_ATOMIC);
```

读法：
- 过期时间、回收间隔为零直接 `-EINVAL`；按包计数时 `burst` 为零或者乘出来溢出返回 `-ERANGE`（R5），规则装不上。桶数到了 `max` 就不再建，新来源拿到空指针，上层 `goto hotdrop` 丢包。老来源不受影响。
- 不查的两处：`expire` 只查非零，不和回满时间比（R7 这一半只靠约定，由写规则的人算）；超限次数本文件没有单独计数，要统计得在规则集里另外安排。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：取键 | `net/netfilter/xt_hashlimit.c:737` 的 `hashlimit_init_dst` |
| 固定流程第 2 步：找记录，没有就建满的 | `net/netfilter/xt_hashlimit.c:741` 的 `dsthash_find`、`net/netfilter/xt_hashlimit.c:753` 的 `rateinfo_init` |
| 固定流程第 3 步：按时间补、封顶 | `net/netfilter/xt_hashlimit.c:758` 的 `rateinfo_recalc`，`net/netfilter/xt_hashlimit.c:571` 的 `credit` |
| 固定流程第 4 步：够就扣，不够就拒 | `net/netfilter/xt_hashlimit.c:780-792`，超限按 `XT_HASHLIMIT_INVERT` 返回 |
| 固定流程第 5 步：闲置回收 | `net/netfilter/xt_hashlimit.c:373` 的 `time_after_eq`、`net/netfilter/xt_hashlimit.c:374` 的 `dsthash_free` |
| 扩展点：取键 | 规则的 `mode`、`srcmask`、`dstmask`，`include/uapi/linux/netfilter/xt_hashlimit.h:87` |
| 扩展点：限额表 | 一条规则一组 `avg`、`burst`，`include/uapi/linux/netfilter/xt_hashlimit.h:85-86` |
| 扩展点：超了怎么回 | 只返回不匹配，丢还是放由规则的动作定 |
| R1 判和扣一步 | `net/netfilter/xt_hashlimit.c:207` 拿锁，`net/netfilter/xt_hashlimit.c:783` 放锁 |
| R3 被拒不扣、不归还 | 按包计数时只有 `net/netfilter/xt_hashlimit.c:782` 一处在扣 |
| R9 到 R13 | 内核里没有，迁移新增 |

## 5. 再看一处

ICMP 的回包限速是两层。先过整个网络命名空间的全局桶 `icmp_global_allow`（`net/ipv4/icmp.c:300`），再过按对端地址各一份的 `inet_peer_xrlim_allow`（`net/ipv4/icmp.c:337`），后者整个算法就这几行：攒时间、封顶在 `XRLIM_BURST_FACTOR` 倍、够一个 `timeout` 就扣掉。和 hashlimit 不同，它不拿锁，只用 `READ_ONCE`、`WRITE_ONCE` 读写（把 `rate_tokens` 写回的两行在 `net/ipv4/inetpeer.c:268-269`，下面没贴）。

<!-- src: net/ipv4/inetpeer.c:255-267 -->
```c
token = otoken = READ_ONCE(peer->rate_tokens);
now = jiffies;
delta = now - READ_ONCE(peer->rate_last);
if (delta) {
	WRITE_ONCE(peer->rate_last, now);
	token += delta;
	if (token > XRLIM_BURST_FACTOR * timeout)
		token = XRLIM_BURST_FACTOR * timeout;
}
if (token >= timeout) {
	token -= timeout;
	rc = true;
}
```
