# S17 每租户实例：源码走读

> 规格卡：[S17 每租户实例](../S17-per-tenant-instance.md)｜源码：Linux 7.0｜实例：网络命名空间的 `pernet_operations`（GRE 隧道模块）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

每个租户各有一份独立的状态。模块只登记「建租户时做什么、销租户时做什么」，框架在租户出现和消失时挨个调用，模块里没有全局变量。

- **生活里**：连锁酒店：每开一家分店，按同一份清单配齐前台、客房、餐厅；关店时按清单撤。
- **业务里**：SaaS 多租户：每个商户一份配置、缓存、限额；每个会话一份购物车。
- **属于**：[X02 自注册与装配](../X02-self-registration.md)，就地声明，集中收集，按序拉起。同一个构形下的其它变体：[S32 自注册](../S32-self-registration.md)、[S14 依赖就绪与聚合装配](../S14-deferred-readiness.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
租户是网络命名空间 `struct net`，引擎在 `net/core/net_namespace.c`，实现者是 `net/ipv4/ip_gre.c` 里的 GRE 隧道模块。引擎持有按登记顺序排列的 `pernet_list`，替每个模块分配每租户私有状态；模块只填一张四项的 `pernet_operations`。读完能看到新建租户的顺序调用、失败时的逆序撤销、模块晚登记时对现存租户的补调，以及登记时对「编号与大小成对」的校验。

## 1. 框架这边：固定的流程
<!-- src: net/core/net_namespace.c:120-152 -->
```c
static int ops_init(const struct pernet_operations *ops, struct net *net)
{
	struct net_generic *ng;
	int err = -ENOMEM;
	void *data = NULL;

	if (ops->id) {
		data = kzalloc(ops->size, GFP_KERNEL);
		if (!data)
			goto out;

		err = net_assign_generic(net, *ops->id, data);
		if (err)
			goto cleanup;
	}
	err = 0;
	if (ops->init)
		err = ops->init(net);
	if (!err)
		return 0;

	if (ops->id) {
		ng = rcu_dereference_protected(net->gen,
					       lockdep_is_held(&pernet_ops_rwsem));
		ng->ptr[*ops->id] = NULL;
	}

cleanup:
	kfree(data);

out:
	return err;
}
```
读法：
- `kzalloc(ops->size, GFP_KERNEL)` 是引擎按模块声明的大小分配并清零私有状态，`net_assign_generic(net, *ops->id, data)` 把它挂到租户句柄的编号位置（固定流程第 3 步）。
- `if (ops->init)` 说明 `init` 可以不填，缺省视为成功。
- `init` 失败后，`ng->ptr[*ops->id] = NULL` 和 `kfree(data)` 由引擎清掉扩展点和状态，整个函数里没有 `exit` 的调用（R6）。
- 置空扩展点前的 `lockdep_is_held(&pernet_ops_rwsem)` 声明这里要持登记表的锁。

新建租户时按登记顺序遍历，失败则逆序撤销：
<!-- src: net/core/net_namespace.c:445-449 -->
```c
list_for_each_entry(ops, &pernet_list, list) {
	error = ops_init(ops, net);
	if (error < 0)
		goto out_undo;
}
```
<!-- src: net/core/net_namespace.c:457-462 -->
```c
out_undo:
	/* Walk through the list backwards calling the exit functions
	 * for the pernet modules whose init functions did not fail.
	 */
	list_add(&net->exit_list, &net_exit_list);
	ops_undo_list(&pernet_list, ops, &net_exit_list, false);
```
<!-- src: net/core/net_namespace.c:232-235 -->
```c
list_for_each_entry_continue_reverse(ops, ops_list, list) {
	hold_rtnl |= !!ops->exit_rtnl;
	ops_pre_exit_list(ops, net_exit_list);
}
```
<!-- src: net/core/net_namespace.c:242-245 -->
```c
if (expedite_rcu)
	synchronize_rcu_expedited();
else
	synchronize_rcu();
```
<!-- src: net/core/net_namespace.c:250-256 -->
```c
ops = saved_ops;
list_for_each_entry_continue_reverse(ops, ops_list, list)
	ops_exit_list(ops, net_exit_list);

ops = saved_ops;
list_for_each_entry_continue_reverse(ops, ops_list, list)
	ops_free_list(ops, net_exit_list);
```
读法：
- `list_for_each_entry(ops, &pernet_list, list)` 按登记顺序对每个模块调 `ops_init`，这是固定流程第 3 步（R5）。
- 失败后 `goto out_undo`，`ops_undo_list` 收到的 `ops` 是失败的那一项，`list_for_each_entry_continue_reverse` 从它之前逆序走，所以失败模块自己不会被调 `exit`（R5、R6）。
- 销毁分三段：先对每个模块 `ops_pre_exit_list`，再 `synchronize_rcu` 等在途读者，再逆序 `ops_exit_list`，最后 `ops_free_list` 释放引擎分配的状态（R8，固定流程第 5 步）。

模块在已有租户之后才登记，引擎补调：
<!-- src: net/core/net_namespace.c:1312-1330 -->
```c
	list_add_tail(&ops->list, list);
	if (ops->init || ops->id) {
		/* We held write locked pernet_ops_rwsem, and parallel
		 * setup_net() and cleanup_net() are not possible.
		 */
		for_each_net(net) {
			error = ops_init(ops, net);
			if (error)
				goto out_undo;
			list_add_tail(&net->exit_list, &net_exit_list);
		}
	}
	return 0;

out_undo:
	/* If I have an error cleanup all namespaces I initialized */
	list_del(&ops->list);
	ops_undo_single(ops, &net_exit_list);
	return error;
```
读法：
- `for_each_net(net)` 对每个现存租户调 `ops_init`，模块自己不遍历租户（R9，固定流程第 6 步）。
- 只有成功的租户才被 `list_add_tail(&net->exit_list, ...)` 记下，`out_undo` 里 `ops_undo_single` 只撤销这些，同时 `list_del(&ops->list)` 把模块从登记表摘掉，登记失败。
- 注释写明这里持有 `pernet_ops_rwsem` 的写锁，所以并行的 `setup_net` 和 `cleanup_net` 不会出现（R10）。

## 2. 业务这边：一个实现者写了什么
GRE 模块只有一个编号变量、两个回调、一张登记表和一处登记调用。
<!-- src: net/ipv4/ip_gre.c:118-118 -->
```c
static unsigned int ipgre_net_id __read_mostly;
```
<!-- src: net/ipv4/ip_gre.c:1074-1090 -->
```c
static int __net_init ipgre_init_net(struct net *net)
{
	return ip_tunnel_init_net(net, ipgre_net_id, &ipgre_link_ops, NULL);
}

static void __net_exit ipgre_exit_rtnl(struct net *net,
				       struct list_head *dev_to_kill)
{
	ip_tunnel_delete_net(net, ipgre_net_id, &ipgre_link_ops, dev_to_kill);
}

static struct pernet_operations ipgre_net_ops = {
	.init = ipgre_init_net,
	.exit_rtnl = ipgre_exit_rtnl,
	.id   = &ipgre_net_id,
	.size = sizeof(struct ip_tunnel_net),
};
```
<!-- src: net/ipv4/ip_gre.c:1802-1804 -->
```c
err = register_pernet_device(&ipgre_net_ops);
if (err < 0)
	return err;
```
<!-- src: include/net/netns/generic.h:40-50 -->
```c
static inline void *net_generic(const struct net *net, unsigned int id)
{
	struct net_generic *ng;
	void *ptr;

	rcu_read_lock();
	ng = rcu_dereference(net->gen);
	ptr = ng->ptr[id];
	rcu_read_unlock();

	return ptr;
```
读法：
- `ipgre_net_id` 是模块里唯一的全局状态，只存编号，数据在 `struct ip_tunnel_net` 里（R1）。
- `.id` 和 `.size` 是状态的声明，引擎按 `.size` 分配、回填 `*ops->id`，对应扩展点表里的「状态大小与编号」。
- `ipgre_init_net` 和 `ipgre_exit_rtnl` 的第一个参数都是 `struct net *net`，模块拿到的只是租户句柄（R3）。
- `.exit_rtnl` 的回调多带一个 `dev_to_kill` 链表，引擎在持 RTNL 的批量阶段调它（`include/net/net_namespace.h:488`，`exit_rtnl` 成员）。
- 取状态走 `net_generic(net, id)`，见 `net/ipv4/ip_gre.c:152` 的 `net_generic(net, ipgre_net_id)`；模块不自己保存这个指针（R2）。

## 3. 检查：写错了谁来拦
<!-- src: net/core/net_namespace.c:1375-1388 -->
```c
static int register_pernet_operations(struct list_head *list,
				      struct pernet_operations *ops)
{
	int error;

	if (WARN_ON(!!ops->id ^ !!ops->size))
		return -EINVAL;

	if (ops->id) {
		error = ida_alloc_min(&net_generic_ids, MIN_PERNET_OPS_ID,
				GFP_KERNEL);
		if (error < 0)
			return error;
		*ops->id = error;
```
<!-- src: include/net/netns/generic.h:18-23 -->
```c
 * 1. set pernet_operations->id.  After register_pernet_device you
 *    will have the id of your private pointer.
 * 2. set pernet_operations->size to have the code allocate and free
 *    a private structure pointed to from struct net.
 * 3. do not change this pointer while the net is alive;
 * 4. do not try to have any private reference on the net_generic object.
```
读法：
- `WARN_ON(!!ops->id ^ !!ops->size)` 在登记时挡住「只填编号不填大小」或相反的声明，打告警并返回 `-EINVAL`（R4）；`include/net/net_namespace.h:490-491` 里 `id` 和 `size` 是 `const` 成员，登记之后模块不能改声明。
- 编号由引擎的 `ida_alloc_min` 分配并写回 `*ops->id`，模块不自己选编号。
- 「状态不放全局变量」和「不长期持有指针」这两条只靠 `include/net/netns/generic.h` 注释里的规则 1 到 4 约定，这一页的摘录里没有编译期或运行期检查，R1、R2 都是只靠约定。
- 租户内模块之间的并发，由 `include/net/net_namespace.h:461-470` 的 `pernet_operations` 注释交给模块自己加锁；引擎只在登记和注销时持写锁。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：登记表加写锁 | `net/core/net_namespace.c:445` 的 `pernet_list`；`net/core/net_namespace.c:1481` 的 `register_pernet_device` 里 `down_write(&pernet_ops_rwsem)` |
| 固定流程：新建时分配加 init | `net/core/net_namespace.c:120-152` 的 `ops_init` |
| 固定流程：失败逆序撤销 | `net/core/net_namespace.c:457-462` 的 `out_undo`，`ops_undo_list` |
| 固定流程：销毁分阶段 | `net/core/net_namespace.c:232-256` 的 `ops_undo_list` |
| 固定流程：晚登记补调 | `net/core/net_namespace.c:1305` 的 `__register_pernet_operations` |
| 扩展点：大小与编号、init、exit | `net/ipv4/ip_gre.c:1085-1090` 的 `ipgre_net_ops` |
| R3 句柄显式传递 | `net/ipv4/ip_gre.c:1074` 的 `ipgre_init_net(struct net *net)` |
| R4 编号与大小成对 | `net/core/net_namespace.c:1380` 的 `WARN_ON` |
| R6 init 失败不调 exit | `net/core/net_namespace.c:120` 的 `ops_init` |
