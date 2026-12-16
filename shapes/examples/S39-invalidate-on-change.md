# S39 改时通知失效：源码走读

> 规格卡：[S39 改时通知失效](../S39-invalidate-on-change.md)｜源码：Linux 7.0｜实例：mm 的页表通知（`mmu_notifier`），KVM 是登记回调的使用者
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

缓存的持有者事先登记自己依赖什么；改源头只能走统一入口，入口按登记逐个调失效回调。回调里只作废，不重建，下次用到再填。

- **生活里**：同事换了手机号，在群里说一声：大家把旧号码删掉，下次要找他再问。
- **业务里**：后台改商品价格只能走统一的更新接口，接口负责把各处缓存的这件商品清掉；权限变更后通知各服务清掉这个用户的权限缓存。
- **属于**：[X17 缓存与失效](../X17-cache-and-invalidation.md)，留一份下次直接用；源头变了，这一份按规矩作废。同一个构形下的其它变体：[S38 未命中填充](../S38-fill-on-miss.md)、[S40 用时校验](../S40-validate-on-use.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是内存管理里的页表通知。KVM 这样的使用者事先向一个地址空间登记自己的回调；改页表的一方（这里看 `madvise` 的一条路径）不直接动手，先调统一的入口 `mmu_notifier_invalidate_range_start`，入口逐个调登记者的回调，改完再调 `invalidate_range_end`。回调里只把自己那份副本丢掉，不在里面重建。读完能看到入口、遍历登记表的循环、改页表一方的两句调用、KVM 写的回调，以及注销时怎样保证没有回调在跑。

## 1. 框架这边：固定的流程
<!-- src: include/linux/mmu_notifier.h:433-443 -->
```c
mmu_notifier_invalidate_range_start(struct mmu_notifier_range *range)
{
	might_sleep();

	lock_map_acquire(&__mmu_notifier_invalidate_range_start_map);
	if (mm_has_notifiers(range->mm)) {
		range->flags |= MMU_NOTIFIER_RANGE_BLOCKABLE;
		__mmu_notifier_invalidate_range_start(range);
	}
	lock_map_release(&__mmu_notifier_invalidate_range_start_map);
}
```

<!-- src: mm/mmu_notifier.c:468-480 -->
```c
id = srcu_read_lock(&srcu);
hlist_for_each_entry_rcu(subscription, &subscriptions->list, hlist,
			 srcu_read_lock_held(&srcu)) {
	const struct mmu_notifier_ops *ops = subscription->ops;

	if (ops->invalidate_range_start) {
		int _ret;

		if (!mmu_notifier_range_blockable(range))
			non_block_start();
		_ret = ops->invalidate_range_start(subscription, range);
		if (!mmu_notifier_range_blockable(range))
			non_block_end();
```

读法：
- `mmu_notifier_invalidate_range_start` 是统一入口（固定流程第 2 步）；`mm_has_notifiers` 为假时什么都不做，没人登记就没有开销。
- `hlist_for_each_entry_rcu` 遍历这个地址空间的登记表，逐个调 `ops->invalidate_range_start`（固定流程第 3 步，在改页表之前）。表由框架持有，使用者只管登记（第 1 步）。
- 不允许阻塞的调用里，回调被 `non_block_start` 与 `non_block_end` 夹住（R5）。
- 遍历在 `srcu_read_lock` 里，这是第 6 步「注销时没有回调在跑」的另一半，见第 3 节。

改页表的一方只写这两句调用。`madvise` 的一条路径：
<!-- src: mm/madvise.c:826-832 -->
```c
mmu_notifier_invalidate_range_start(&range);
tlb_start_vma(tlb, vma);
walk_ops.walk_lock = get_walk_lock(madv_behavior->lock_mode);
walk_page_range_vma(vma, range.start, range.end,
		&walk_ops, tlb);
tlb_end_vma(tlb, vma);
mmu_notifier_invalidate_range_end(&range);
```

读法：
- `mmu_notifier_invalidate_range_start(&range)` 在遍历页表之前，`mmu_notifier_invalidate_range_end(&range)` 在之后，次序由这一对调用固定（R3）。
- 夹在中间的 `walk_page_range_vma` 才是真正改源头的动作；这个函数不知道有谁登记了、回调做什么。
- 这个入口分布在 `mm/` 的多处调用点上，不是一个只此一处的函数，「只走入口」靠各处都记得调（R2，只靠约定）。

## 2. 业务这边：一个实现者写了什么
KVM 要登记的回调表，和登记那一句：
<!-- src: virt/kvm/kvm_main.c:888-901 -->
```c
static const struct mmu_notifier_ops kvm_mmu_notifier_ops = {
	.invalidate_range_start	= kvm_mmu_notifier_invalidate_range_start,
	.invalidate_range_end	= kvm_mmu_notifier_invalidate_range_end,
	.clear_flush_young	= kvm_mmu_notifier_clear_flush_young,
	.clear_young		= kvm_mmu_notifier_clear_young,
	.test_young		= kvm_mmu_notifier_test_young,
	.release		= kvm_mmu_notifier_release,
};

static int kvm_init_mmu_notifier(struct kvm *kvm)
{
	kvm->mmu_notifier.ops = &kvm_mmu_notifier_ops;
	return mmu_notifier_register(&kvm->mmu_notifier, current->mm);
}
```

回调本身，开头这一段声明「怎样作废」：
<!-- src: virt/kvm/kvm_main.c:726-737 -->
```c
static int kvm_mmu_notifier_invalidate_range_start(struct mmu_notifier *mn,
					const struct mmu_notifier_range *range)
{
	struct kvm *kvm = mmu_notifier_to_kvm(mn);
	const struct kvm_mmu_notifier_range hva_range = {
		.start		= range->start,
		.end		= range->end,
		.handler	= kvm_mmu_unmap_gfn_range,
		.on_lock	= kvm_mmu_invalidate_begin,
		.flush_on_ret	= true,
		.may_block	= mmu_notifier_range_blockable(range),
	};
```

读法：
- `.invalidate_range_start` 与 `.invalidate_range_end` 是两个扩展点：失效回调与收尾回调；`mmu_notifier_register(&kvm->mmu_notifier, current->mm)` 把它们登记到这个地址空间上，依赖范围是整个地址空间（固定流程第 1 步）。
- `hva_range` 里 `.handler = kvm_mmu_unmap_gfn_range` 是真正的作废动作：把这一段地址对应的二级映射拆掉。没有任何一行去重新建映射（R4）；KVM 下次缺页时才再建（第 5 步，S38 那一半）。
- `.on_lock = kvm_mmu_invalidate_begin` 登记「正在作废」的计数，让并发的重建者看见（R7 的内核对应物，卡第 2 节「回调与重建抢跑」）。
- `.may_block = mmu_notifier_range_blockable(range)` 把入口告诉回调的「能不能睡眠」原样带进去（R5）。
- 收尾回调 `kvm_mmu_notifier_invalidate_range_end` 只做配平：把开头加的计数减回去，不再动映射。

## 3. 检查：写错了谁来拦
<!-- src: mm/mmu_notifier.c:487-496 -->
```c
WARN_ON(mmu_notifier_range_blockable(range) ||
	_ret != -EAGAIN);
/*
 * We call all the notifiers on any EAGAIN,
 * there is no way for a notifier to know if
 * its start method failed, thus a start that
 * does EAGAIN can't also do end.
 */
WARN_ON(ops->invalidate_range_end);
ret = _ret;
```

<!-- src: mm/mmu_notifier.c:826-830 -->
```c
/*
 * Wait for any running method to finish, of course including
 * ->release if it was run by mmu_notifier_release instead of us.
 */
synchronize_srcu(&srcu);
```

<!-- src: include/linux/mmu_notifier.h:136-138 -->
```c
 * establishment of sptes is forbidden in the range passed to
 * invalidate_range_begin/end for the whole duration of the
 * invalidate_range_begin/end critical section.
```

读法：
- 开头回调返回失败时，入口检查两件事：不允许阻塞的调用里才能失败、而且只能返回 `-EAGAIN`，否则 `WARN_ON`；并且开头会失败的回调不许同时有 `invalidate_range_end`，否则第二个 `WARN_ON(ops->invalidate_range_end)`。这是 R3「成对要配平」的机器检查。
- `mmu_notifier_unregister` 摘链之后调 `synchronize_srcu`，等遍历登记表的读者全部退出；这样注销返回之后不会再有回调在跑（R6）。这是 SRCU 结构本身保证的，不是靠注释。
- 「开头到收尾之间不许在这段范围里建新映射」这条只写在头文件注释里，入口不检查：R4 只靠约定。
- 漏调入口（R2）也没有机器检查，只靠各个调用点自觉。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：登记依赖与回调 | `virt/kvm/kvm_main.c:900` 的 `mmu_notifier_register` |
| 固定流程第 2 步：统一入口 | `include/linux/mmu_notifier.h:433` 的 `mmu_notifier_invalidate_range_start` |
| 固定流程第 3 步：入口逐个调回调 | `mm/mmu_notifier.c:469` 的 `hlist_for_each_entry_rcu` 与 `:478` 的 `ops->invalidate_range_start` |
| 固定流程第 4 步：回调只作废 | `virt/kvm/kvm_main.c:733` 的 `kvm_mmu_unmap_gfn_range` |
| 固定流程第 5 步：下次用再填 | 不在这个例子里：KVM 缺页时再建，属于 S38 |
| 固定流程第 6 步：注销保证没有回调在跑 | `mm/mmu_notifier.c:830` 的 `synchronize_srcu` |
| 扩展点：失效回调、收尾回调 | `virt/kvm/kvm_main.c:889` 的 `invalidate_range_start` 与 `:890` 的 `invalidate_range_end` |
| 扩展点：依赖范围 | `virt/kvm/kvm_main.c:900` 的 `mmu_notifier_register` 登记在整个地址空间上；区间版见 `include/linux/mmu_notifier.h:300` 的 `mmu_interval_notifier_insert` |
| R3 成对配平 | `mm/mmu_notifier.c:495` 的 `WARN_ON(ops->invalidate_range_end)` |
| R5 能否阻塞 | `mm/mmu_notifier.c:477` 的 `non_block_start` |
| R6 注销无在跑回调 | `mm/mmu_notifier.c:830` 的 `synchronize_srcu` |
| R2、R4 | 只靠约定：调用点 `mm/madvise.c:826` 的 `mmu_notifier_invalidate_range_start`，和 `include/linux/mmu_notifier.h:136` 的 `sptes` 注释 |

## 5. 再看一处
SELinux 的访问向量缓存。使用者在启动时登记复位回调：
<!-- src: security/selinux/avc.c:797-806 -->
```c
c = kmalloc_obj(*c);
if (!c) {
	rc = -ENOMEM;
	goto out;
}

c->callback = callback;
c->events = events;
c->next = avc_callbacks;
avc_callbacks = c;
```

通知方的入口 `avc_ss_reset`，策略换完之后调：
<!-- src: security/selinux/avc.c:959-969 -->
```c
avc_flush();

for (c = avc_callbacks; c; c = c->next) {
	if (c->events & AVC_CALLBACK_RESET) {
		tmprc = c->callback(AVC_CALLBACK_RESET);
		/* save the first error encountered for the return
		   value and continue processing the callbacks */
		if (!rc)
			rc = tmprc;
	}
}
```

一个登记者的回调，只冲自己的缓存：
<!-- src: security/selinux/hooks.c:189-198 -->
```c
static int selinux_netcache_avc_callback(u32 event)
{
	if (event == AVC_CALLBACK_RESET) {
		sel_netif_flush();
		sel_netnode_flush();
		sel_netport_flush();
		synchronize_net();
	}
	return 0;
}
```

读法：
- 和页表通知相同的是：登记、统一入口、逐个调回调、回调只作废。`avc_flush` 先冲自己那份，再按事件掩码 `c->events & AVC_CALLBACK_RESET` 逐个调。
- 不同的是：通知放在改动之后（卡里设计旋钮第一条），登记表在启动时一次建好，没有注销，所以固定流程第 6 步在这里是空的。
- 回调只调 `sel_netif_flush` 一类函数把表清空；重建在下次查不到时由访问向量缓存自己走 S38 的路。
