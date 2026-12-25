# S22 钩子点与裁决栈：源码走读

> 规格卡：[S22 钩子点与裁决栈](../S22-hook-verdict-stack.md)｜源码：Linux 7.0｜实例：netfilter 的钩子遍历与 IPv4 分片重组钩子
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

主流程在几个固定的检查点上依次询问所有登记的检查者，每个给出裁决（放行、拒绝、接管），任何一个拒绝就拒绝。

- **生活里**：机场登机：值机、安检、边检、登机口，一关不过就上不了飞机。
- **业务里**：下单前依次过黑名单、风控、限购、合规检查，任一不过即拒单；接口调用前的鉴权链。
- **属于**：[X12 钩子](../X12-hooks.md)，主流程在固定的点上调用别人登记的回调：通知，或者拦截。同一个构形下的其它变体：[S20 事件通知链](../S20-notifier-chain.md)、[S41 同接口套层](../S41-wrapper-stack.md)、[S43 先缺省后定制](../S43-defaults-then-customize.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 netfilter。引擎是 `net/netfilter/core.c` 的 `nf_hook_slow`：它按顺序调用挂在某个钩子点上的每个模块，把各自返回的裁决码翻译成「继续、丢弃、接管、入队」。实现者选的是 `net/ipv4/netfilter/nf_defrag_ipv4.c`，一个只有一个回调函数加一张两行表的小模块。读完能看到裁决码在哪里定义、模块怎样登记自己、引擎在哪里挡住未知裁决码和乱序的优先级。

## 1. 框架这边：固定的流程
<!-- src: include/uapi/linux/netfilter.h:11-15 -->
```c
#define NF_DROP 0
#define NF_ACCEPT 1
#define NF_STOLEN 2
#define NF_QUEUE 3
#define NF_REPEAT 4
```
<!-- src: net/netfilter/core.c:616-648 -->
```c
int nf_hook_slow(struct sk_buff *skb, struct nf_hook_state *state,
		 const struct nf_hook_entries *e, unsigned int s)
{
	unsigned int verdict;
	int ret;

	for (; s < e->num_hook_entries; s++) {
		verdict = nf_hook_entry_hookfn(&e->hooks[s], skb, state);
		switch (verdict & NF_VERDICT_MASK) {
		case NF_ACCEPT:
			break;
		case NF_DROP:
			kfree_skb_reason(skb,
					 SKB_DROP_REASON_NETFILTER_DROP);
			ret = NF_DROP_GETERR(verdict);
			if (ret == 0)
				ret = -EPERM;
			return ret;
		case NF_QUEUE:
			ret = nf_queue(skb, state, s, verdict);
			if (ret == 1)
				continue;
			return ret;
		case NF_STOLEN:
			return NF_DROP_GETERR(verdict);
		default:
			WARN_ON_ONCE(1);
			return 0;
		}
	}

	return 1;
}
```
读法：
- `for (; s < e->num_hook_entries; s++)` 是引擎持有的遍历：按数组顺序逐个调用 `nf_hook_entry_hookfn`，模块不决定下一个轮到谁（骨架的遍历步骤，R6 的顺序在登记时已排好）。
- `NF_ACCEPT` 分支只是 `break`，循环进入下一个模块；整个循环走完才 `return 1`，表示「没人否决」，空钩子点的结果也是 1（R4 的缺省值）。
- `NF_DROP` 分支里 `kfree_skb_reason` 由引擎调用，模块只返回裁决码，不负责释放（R8）。
- `NF_QUEUE` 调 `nf_queue` 把后续处理交出去，返回 1 时 `continue` 接着遍历；`NF_STOLEN` 直接返回，包的所有权已被模块拿走，这是接管类裁决的出口。
- 裁决码是 `uapi` 里的具名宏（R1），`default` 分支对不认识的码 `WARN_ON_ONCE` 并返回 0，把未知值挡在引擎里。
- 第一块里的 `NF_DROP` 为 0、`NF_ACCEPT` 为 1：裁决码的数值本身不参与合并，合并规则写在上面这个 `switch` 里（R2）。

## 2. 业务这边：一个实现者写了什么
`nf_defrag_ipv4.c` 只做一件事：在 IPv4 包进入连接跟踪之前把分片重组起来。
<!-- src: net/ipv4/netfilter/nf_defrag_ipv4.c:62-70 -->
```c
static unsigned int ipv4_conntrack_defrag(void *priv,
					  struct sk_buff *skb,
					  const struct nf_hook_state *state)
{
	struct sock *sk = skb->sk;

	if (sk && sk_fullsock(sk) && (sk->sk_family == PF_INET) &&
	    inet_test_bit(NODEFRAG, sk))
		return NF_ACCEPT;
```
<!-- src: net/ipv4/netfilter/nf_defrag_ipv4.c:82-90 -->
```c
/* Gather fragments. */
if (ip_is_fragment(ip_hdr(skb))) {
	enum ip_defrag_users user =
		nf_ct_defrag_user(state->hook, skb);

	if (nf_ct_ipv4_gather_frags(state->net, skb, user))
		return NF_STOLEN;
}
return NF_ACCEPT;
```
<!-- src: net/ipv4/netfilter/nf_defrag_ipv4.c:93-106 -->
```c
static const struct nf_hook_ops ipv4_defrag_ops[] = {
	{
		.hook		= ipv4_conntrack_defrag,
		.pf		= NFPROTO_IPV4,
		.hooknum	= NF_INET_PRE_ROUTING,
		.priority	= NF_IP_PRI_CONNTRACK_DEFRAG,
	},
	{
		.hook           = ipv4_conntrack_defrag,
		.pf             = NFPROTO_IPV4,
		.hooknum        = NF_INET_LOCAL_OUT,
		.priority       = NF_IP_PRI_CONNTRACK_DEFRAG,
	},
};
```
<!-- src: net/ipv4/netfilter/nf_defrag_ipv4.c:160-163 -->
```c
err = nf_register_net_hooks(net, ipv4_defrag_ops,
			    ARRAY_SIZE(ipv4_defrag_ops));
if (err == 0)
	net->nf.defrag_ipv4_users = 1;
```
读法：
- `ipv4_conntrack_defrag` 的签名是 `nf_hookfn` 的形状，返回值就是裁决码：套接字设了 `NODEFRAG` 时返回 `NF_ACCEPT`，表示「与我无关」，放行给下一个模块。
- 重组成功交给连接跟踪时模块返回 `NF_STOLEN`：包已经被分片队列拿走，引擎在 `nf_hook_slow` 的 `NF_STOLEN` 分支直接返回。其余情况返回 `NF_ACCEPT`。
- 模块里没有任何遍历、合并或释放丢包的代码，只有「这个包我怎么看」。
- `ipv4_defrag_ops` 里每一行填了钩子函数 `.hook`、协议族 `.pf`、钩子点 `.hooknum` 和顺序 `.priority`；同一个函数登记在 `NF_INET_PRE_ROUTING` 和 `NF_INET_LOCAL_OUT` 两个钩子点上，优先级用具名常量 `NF_IP_PRI_CONNTRACK_DEFRAG`，而不是裸数字（R6）。
- `nf_register_net_hooks` 把整张表交给引擎，模块不自己把函数插进链表。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/netfilter.h:102-110 -->
```c
/* User fills in from here down. */
nf_hookfn		*hook;
struct net_device	*dev;
void			*priv;
u8			pf;
enum nf_hook_ops_type	hook_ops_type:8;
unsigned int		hooknum;
/* Hooks are ordered in ascending priority. */
int			priority;
```
<!-- src: net/netfilter/core.c:410-413 -->
```c
if ((reg->hooknum != NF_NETDEV_INGRESS &&
     reg->hooknum != NF_NETDEV_EGRESS) ||
    !reg->dev || dev_net(reg->dev) != net)
	return -EINVAL;
```
<!-- src: net/netfilter/core.c:425-427 -->
```c
pp = nf_hook_entry_head(net, pf, reg->hooknum, reg->dev);
if (!pp)
	return -EINVAL;
```
<!-- src: net/netfilter/core.c:173-192 -->
```c
static void hooks_validate(const struct nf_hook_entries *hooks)
{
#ifdef CONFIG_DEBUG_MISC
	struct nf_hook_ops **orig_ops;
	int prio = INT_MIN;
	size_t i = 0;

	orig_ops = nf_hook_entries_get_hook_ops(hooks);

	for (i = 0; i < hooks->num_hook_entries; i++) {
		if (orig_ops[i] == &dummy_ops)
			continue;

		WARN_ON(orig_ops[i]->priority < prio);

		if (orig_ops[i]->priority > prio)
			prio = orig_ops[i]->priority;
	}
#endif
}
```
读法：
- `struct nf_hook_ops` 的注释把填写范围划在 `hook` 到 `priority`，并写明钩子按升序优先级排列：优先级是实现者必须自己写出来的数据（R6）。
- `net/netfilter/core.c:410-413`（`NFPROTO_NETDEV` 分支，位于 `__nf_register_net_hook` 内）在登记时检查钩子点和设备，不合格返回 `-EINVAL`；`net/netfilter/core.c:425-427` 在 `nf_hook_entry_head` 找不到对应钩子点时同样返回 `-EINVAL`。这挡住的是把钩子挂到不存在的钩子点上。
- 裁决码写错（返回不认识的值）由第 1 节的 `default: WARN_ON_ONCE(1)` 在运行期发现，包不丢弃，`nf_hook_slow` 返回 0。
- `hooks_validate` 检查已排好的数组里优先级没有下降，用 `WARN_ON` 报告；整个函数体包在 `#ifdef CONFIG_DEBUG_MISC` 里，没开这个配置时是空函数，所以排序错误只在调试内核上暴露（R6）。
- 同优先级的相对顺序不在这里检查：`hooks_validate` 只拒绝「更小」，不拒绝「相等」，这一点只靠约定。
- 「模块不得在内部再合并别人的结果」（R2）和「同一钩子上的模块互不依赖」没有对应的检查，这两条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：钩子点上持有有序的模块数组 | `net/netfilter/core.c:622` 的 `e->num_hook_entries` 循环 |
| 固定流程：逐个调用并按裁决码分派 | `net/netfilter/core.c:623-624` 的 `nf_hook_entry_hookfn` 与 `switch` |
| 固定流程：空栈的缺省结果 | `net/netfilter/core.c:647` 的 `return 1` |
| 扩展点：钩子函数、钩子点、协议族、优先级 | `net/ipv4/netfilter/nf_defrag_ipv4.c:93-106` 的 `ipv4_defrag_ops` |
| 扩展点：登记入口 | `net/ipv4/netfilter/nf_defrag_ipv4.c:160` 的 `nf_register_net_hooks` |
| R1 裁决是具名枚举 | `include/uapi/linux/netfilter.h:11-15`；未知值走 `net/netfilter/core.c:641-643` 的 `WARN_ON_ONCE` |
| R2 合并规则由引擎定义 | `net/netfilter/core.c:624-644` 的 `switch`；不让模块自己合并只靠约定 |
| R6 顺序显式声明 | `include/linux/netfilter.h:110` 的 `priority`；`net/netfilter/core.c:186` 的 `WARN_ON` 只在 `CONFIG_DEBUG_MISC` 下 |
| R8 拒绝后的善后由引擎做 | `net/netfilter/core.c:628` 的 `kfree_skb_reason`；`NF_STOLEN` 是接管的例外出口（`:639-640`） |

## 5. 再看一处：LSM 的整型钩子
<!-- src: security/security.c:454-461 -->
```c
#define __CALL_STATIC_INT(NUM, R, HOOK, LABEL, ...)			     \
do {									     \
	if (static_branch_unlikely(&SECURITY_HOOK_ACTIVE_KEY(HOOK, NUM))) {  \
		R = static_call(LSM_STATIC_CALL(HOOK, NUM))(__VA_ARGS__);    \
		if (R != LSM_RET_DEFAULT(HOOK))				     \
			goto LABEL;					     \
	}								     \
} while (0);
```
<!-- src: security/security.c:463-471 -->
```c
#define call_int_hook(HOOK, ...)					\
({									\
	__label__ OUT;							\
	int RC = LSM_RET_DEFAULT(HOOK);					\
									\
	LSM_LOOP_UNROLL(__CALL_STATIC_INT, RC, HOOK, OUT, __VA_ARGS__);	\
OUT:									\
	RC;								\
})
```
与 netfilter 相同：引擎持有遍历（宏展开成对每个模块的调用），空栈的结果是 `LSM_RET_DEFAULT(HOOK)`。不同：停止条件不是裁决码分派，而是 `R != LSM_RET_DEFAULT(HOOK)` 就 `goto LABEL`，第一个给出非缺省值的模块决定结果；摘录里没有 netfilter 那样的整数优先级字段，模块的次序由 `LSM_LOOP_UNROLL` 的展开决定，具体怎样排这里没有摘。
