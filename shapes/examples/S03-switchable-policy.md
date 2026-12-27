# S03 可切换策略：源码走读

> 规格卡：[S03 可切换策略](../S03-switchable-policy.md)｜源码：Linux 7.0｜实例：TCP 拥塞控制
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

同一个决策有多套算法；同一时刻只有一套生效，由配置指定：可以运行中换，也可以启动时挑定一次。

- **生活里**：导航软件的路线偏好：「最快」「最短」「少收费」，随时可以换一种。
- **业务里**：定价策略、派单策略、缓存淘汰策略、负载均衡算法。
- **属于**：[X01 插件](../X01-plugin.md)，一个接口，多家实现，按规则选一家。同一个构形下的其它变体：[S01 接口表](../S01-ops-table.md)、[S02 注册与匹配表](../S02-registry-match-table.md)、[S04 认领链](../S04-claim-chain.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 TCP 拥塞控制。引擎是 `net/ipv4/tcp_cong.c` 里的注册、选择与切换函数，契约是 `struct tcp_congestion_ops`；实现者是同一个文件里的 `tcp_reno`，它也是取不到选定策略时的退路。读完能看到：切换顺序由引擎固定，策略只填几个决策回调，注册时校验必填回调与重名，策略私有区的大小在编译期检查。

## 1. 框架这边：固定的流程
<!-- src: net/ipv4/tcp_cong.c:434-441 -->
```c
if (!ca)
	err = -ENOENT;
else if (!((ca->flags & TCP_CONG_NON_RESTRICTED) || cap_net_admin))
	err = -EPERM;
else if (!bpf_try_module_get(ca, ca->owner))
	err = -EBUSY;
else
	tcp_reinit_congestion_control(sk, ca);
```
<!-- src: net/ipv4/tcp_cong.c:255-266 -->
```c
tcp_cleanup_congestion_control(sk);
icsk->icsk_ca_ops = ca;
icsk->icsk_ca_setsockopt = 1;
memset(icsk->icsk_ca_priv, 0, sizeof(icsk->icsk_ca_priv));

if (ca->flags & TCP_CONG_NEEDS_ECN)
	INET_ECN_xmit_ect_1_negotiation(sk);
else
	INET_ECN_dontxmit(sk);

if (!((1 << sk->sk_state) & (TCPF_CLOSE | TCPF_LISTEN)))
	tcp_init_congestion_control(sk);
```
<!-- src: net/ipv4/tcp_cong.c:274-277 -->
```c
if (icsk->icsk_ca_initialized && icsk->icsk_ca_ops->release)
	icsk->icsk_ca_ops->release(sk);
icsk->icsk_ca_initialized = 0;
bpf_module_put(icsk->icsk_ca_ops, icsk->icsk_ca_ops->owner);
```
读法：
- 第一段是 `tcp_set_congestion_control` 的选择部分，四种结局都在引擎里：找不到名字是 `-ENOENT`，没有权限是 `-EPERM`，拿不到模块引用是 `-EBUSY`，全部通过才进入切换（固定流程第 5 步）。
- `ca->flags & TCP_CONG_NON_RESTRICTED` 是策略自带的属性，检查在引擎的选择函数里，不在调用点（R10）。
- 第二段 `tcp_reinit_congestion_control` 的顺序是固定的：先清理旧策略，再换 `icsk_ca_ops`，再清零私有区 `icsk_ca_priv`，最后在连接已建立时调新策略的初始化（R6、R12）。
- 第三段是清理旧策略：只有已初始化且填了 `release` 才调用，然后 `bpf_module_put` 放回引用；`release` 是选填回调，空则跳过。
- `net/ipv4/tcp_cong.c:250` 的 `tcp_reinit_congestion_control` 返回 `void`，这一路上没有恢复旧策略的分支；卡里 R6 说的失败后恢复旧策略，在 TCP 这个实例里看不到，只在 cpufreq 等实例里有。

## 2. 业务这边：一个实现者写了什么
<!-- src: net/ipv4/tcp_cong.c:515-520 -->
```c
__bpf_kfunc u32 tcp_reno_ssthresh(struct sock *sk)
{
	const struct tcp_sock *tp = tcp_sk(sk);

	return max(tcp_snd_cwnd(tp) >> 1U, 2U);
}
```
<!-- src: net/ipv4/tcp_cong.c:523-528 -->
```c
__bpf_kfunc u32 tcp_reno_undo_cwnd(struct sock *sk)
{
	const struct tcp_sock *tp = tcp_sk(sk);

	return max(tcp_snd_cwnd(tp), tp->prior_cwnd);
}
```
<!-- src: net/ipv4/tcp_cong.c:531-538 -->
```c
struct tcp_congestion_ops tcp_reno = {
	.flags		= TCP_CONG_NON_RESTRICTED,
	.name		= "reno",
	.owner		= THIS_MODULE,
	.ssthresh	= tcp_reno_ssthresh,
	.cong_avoid	= tcp_reno_cong_avoid,
	.undo_cwnd	= tcp_reno_undo_cwnd,
};
```
<!-- src: net/ipv4/tcp.c:5360 -->
```c
BUG_ON(tcp_register_congestion_control(&tcp_reno) != 0);
```
读法：
- `tcp_reno` 填了三个回调 `.ssthresh`、`.cong_avoid`、`.undo_cwnd`，加上 `.name`、`.owner` 和 `.flags`；没有填 `.init`、`.release`，对应第 1 节里「空则跳过」的选填回调。
- 两个回调的函数体只读 `tcp_sock`，返回一个数：`tcp_reno_ssthresh` 返回新的慢启动阈值，`tcp_reno_undo_cwnd` 返回撤销后的窗口。它们不改连接状态，改的动作由引擎做（R1）。
- `.flags = TCP_CONG_NON_RESTRICTED` 表示普通用户也可以选它，对应第 1 节的权限判断（R10）。
- 最后一行是启动时的登记：`tcp_register_congestion_control(&tcp_reno)` 返回非零就 `BUG_ON`，所以引擎始终有一个内置的默认策略（R7）。
- 第 1 节没有列出的 `tcp_reno_cong_avoid` 在 `net/ipv4/tcp_cong.c:496`，函数体用的是引擎提供的 `tcp_slow_start` 和 `tcp_cong_avoid_ai`（`net/ipv4/tcp_cong.c:505`、`:510`），策略对窗口的修改走引擎函数（R1）。

## 3. 检查：写错了谁来拦
<!-- src: net/ipv4/tcp_cong.c:80-85 -->
```c
/* all algorithms must implement these */
if (!ca->ssthresh || !ca->undo_cwnd ||
    !(ca->cong_avoid || ca->cong_control)) {
	pr_err("%s does not implement required ops\n", ca->name);
	return -EINVAL;
}
```
<!-- src: net/ipv4/tcp_cong.c:104-111 -->
```c
if (ca->key == TCP_CA_UNSPEC || tcp_ca_find_key(ca->key)) {
	pr_notice("%s already registered or non-unique key\n",
		  ca->name);
	ret = -EEXIST;
} else {
	list_add_tail_rcu(&ca->list, &tcp_cong_list);
	pr_debug("%s registered\n", ca->name);
}
```
<!-- src: net/ipv4/tcp_cubic.c:508 -->
```c
BUILD_BUG_ON(sizeof(struct bictcp) > ICSK_CA_PRIV_SIZE);
```
读法：
- 第一段是 `tcp_validate_congestion_control` 的校验：`ssthresh`、`undo_cwnd` 必须有，`cong_avoid` 与 `cong_control` 至少有一个，缺了就 `-EINVAL`（R3）。挡住的是漏填必填回调。
- 第二段在 `tcp_register_congestion_control` 里：名字算出来的 `key` 重复就返回 `-EEXIST`，重名的策略进不了链表（R4）。
- 第三段是 `tcp_cubic.c` 里的编译期断言，私有结构 `struct bictcp` 超过 `ICSK_CA_PRIV_SIZE` 就编不过（R9）。
- 注销时靠模块引用计数：`net/ipv4/tcp_cong.c:137` 的 `synchronize_rcu` 与前面注释写明，使用中的策略所在模块不能被卸载（R5）。
- 每个回调的调用上下文（R2）在 TCP 里只靠约定，`include/net/tcp.h:1296` 的注释对 `ssthresh` 标了 `(required)`，没有运行期检查；本页没有摘录这些注释。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 2：注册时校验必填、拒绝重名 | `net/ipv4/tcp_cong.c:81` 的 `ssthresh`，`:107` 的 `-EEXIST` |
| 固定流程 3：不可卸载的默认策略 | `net/ipv4/tcp.c:5360` 的 `tcp_reno` 与 `BUG_ON`，`net/ipv4/tcp_cong.c:225` 的 `ca = &tcp_reno` |
| 固定流程 5：切换由引擎完成，顺序固定 | `net/ipv4/tcp_cong.c:255` 的 `tcp_cleanup_congestion_control`，`:256` 换 `icsk_ca_ops`，`:266` 的 `tcp_init_congestion_control` |
| 固定流程 7：引用计数防卸载 | `net/ipv4/tcp_cong.c:438` 的 `bpf_try_module_get`，`:277` 的 `bpf_module_put` |
| 扩展点：决策回调 | `net/ipv4/tcp_cong.c:535-537` 的 `.ssthresh`、`.cong_avoid`、`.undo_cwnd` |
| R3 必填校验 | `net/ipv4/tcp_cong.c:81` 的 `ca->ssthresh` |
| R4 重名拒绝 | `net/ipv4/tcp_cong.c:107` 的 `-EEXIST` |
| R9 私有区大小 | `net/ipv4/tcp_cubic.c:508` 的 `BUILD_BUG_ON` |
| R10 用户可选属性 | `net/ipv4/tcp_cong.c:532` 的 `TCP_CONG_NON_RESTRICTED`，`:436` 的检查 |
| R12 切换清零私有区 | `net/ipv4/tcp_cong.c:258` 的 `memset` |

## 5. 再看一处
<!-- src: drivers/cpufreq/cpufreq.c:2700-2710 -->
```c
/* start new governor */
policy->governor = new_gov;
ret = cpufreq_init_governor(policy);
if (!ret) {
	ret = cpufreq_start_governor(policy);
	if (!ret) {
		pr_debug("governor change\n");
		return 0;
	}
	cpufreq_exit_governor(policy);
}
```
<!-- src: drivers/cpufreq/cpufreq.c:2712-2722 -->
```c
/* new governor failed, so re-start old one */
pr_debug("starting governor %s failed\n", policy->governor->name);
if (old_gov) {
	policy->governor = old_gov;
	if (cpufreq_init_governor(policy)) {
		policy->governor = NULL;
	} else if (cpufreq_start_governor(policy)) {
		cpufreq_exit_governor(policy);
		policy->governor = NULL;
	}
}
```
cpufreq 的 `cpufreq_set_policy` 同样由引擎持有切换顺序，新策略先 `cpufreq_init_governor` 再 `cpufreq_start_governor`。与 TCP 不同的是它有失败回退：新策略起不来时，用 `old_gov` 把旧策略重新初始化并启动（R6），TCP 的切换函数没有这一段。
