<!-- 由 tools/build_skill.py 从 shapes/S39-invalidate-on-change.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S39-invalidate-on-change.md -->

# S39 改时通知失效（Invalidate on Change）

> **一句话**：谁改了源头，谁就得通知。缓存的持有者事先登记自己依赖什么；改源头只能走框架的统一入口，入口按登记逐个调它们的失效回调。回调里只作废，不重建，下次用到再填。
> **属于**：[X17 缓存与失效](X17-cache-and-invalidation.md)｜**填补的空白**：—（S38 管缓存怎么填，S40 管用的时候怎么比对；本卡是「推」：改的人负责通知）｜**证据**：4 个独立子系统（页表通知、SELinux 访问向量缓存、VFIO 与 iommufd 的解映射通知、VFS 租约与委托），页表通知、VFIO 与 iommufd 两家六步齐全，SELinux 只缺注销那一步（登记表启动后不再变），租约多一道握手，置信度 中
> **来源笔记**：2026-12-16 补勘：mmu_notifier、SELinux 访问向量缓存、VFIO 与 iommufd 解映射通知、VFS 租约与委托的门槛对照表；候选 C16「依赖级联失效」小节

## 1. 什么时候用

- 业务文档写「改了商品信息，就把商品详情的缓存删掉」「改了权限，就清掉各处的权限缓存」。
- 写「配置中心有变更时，推送给所有节点，各节点清掉本地缓存」。
- 写「用消息告诉各个服务：这条数据变了」，而且收到消息的服务只管把自己手里的副本作废，下次再取。
- 写「有好几处各自留了一份结果，源头只有一个，改源头的代码不想知道都有谁留了副本」。
- 写「用的人没法自己判断数据新不新（没有版本号，也不好比对），只能由改的人说一声」。
- 写「一份结果依赖好几个对象，其中任何一个变了，这份结果就要作废」，而且依赖关系是事先能登记的。

**不适用的情况，以及容易混淆的构形**

- 源头只改版本号，不通知任何人，用的人每次用之前自己去比版本：用 **S40 用时校验**。区别在谁负责发现：S39 是改的人推，S40 是用的人拉。
- 问题是缓存怎么填、几个人同时发现没有时谁来填：用 **S38 未命中填充**。S39 只管作废，不管填。
- 只是想把「发生了某件事」广播出去，收的人各做各的，没有「依赖」「作废」这层含义：用 **S20 事件通知链**。
- 改之前要先让所有在途的使用者退场，再动手：用 **S16 关闸排空**。S39 的回调是被通知，不是被拦在门外。
- 想靠过期时间让缓存自己失效、能容忍一段时间读到旧值：这不是本卡的做法，源头不通知，也没有登记。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 缓存的持有者向源头登记：依赖哪个对象或哪一段范围，失效回调是谁。登记表由框架持有。
2. 修改源头只能经过框架的统一入口，业务代码不直接动源头。
3. 入口在改动生效之前或之后（每个定义里次序固定，不能临时换）逐个调登记者的失效回调。有些定义是「改之前通知一次、改之后收尾一次」成对调用。
4. 回调里只做作废：丢掉副本、解除占用、标记无效。不在回调里重建。
5. 下次使用时，按 S38 重新填。
6. 注销登记时，框架保证没有正在执行的回调，注销返回之后也不会再有。

对照源码，这六步在 mmu_notifier、VFIO 与 iommufd 里都成立。SELinux 的登记表在启动时一次建好，之后不再注销，第 6 步在那里是空的（见第 3 节 R6）。租约与委托不满足第 4 步的字面意思：回调只发信号，由持有者自己交还，改的人要等（见设计旋钮）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 失效回调 | 收到「依赖变了」之后怎样作废自己的副本 | 是 | 无缺省 | 固定流程第 3 步；拿到变更范围；不得重建，不得改源头 |
| 依赖范围 | 登记时声明依赖整个对象、一段范围，还是某类事件 | 是 | 无缺省 | 固定流程第 1 步；决定入口通知谁 |
| 收尾回调 | 改动生效之后的第二次通知（成对定义才有） | 否 | 不调用 | 固定流程第 3 步，改动之后 |
| 不能等时的答复 | 入口不允许回调阻塞时，回调怎样说「现在做不了」 | 否 | 视为作废失败，入口整体返回忙 | 入口在非阻塞模式下调回调时 |

### 设计旋钮

- **通知放在改动之前还是之后**：mmu_notifier 成对，改前调 `invalidate_range_start`、改后调 `invalidate_range_end`（`include/linux/mmu_notifier.h:175`、`:177`）；VFIO 解映射在动手之前通知，等持有者放掉再继续（`drivers/vfio/vfio_iommu_type1.c:1529` 的 `vfio_notify_dma_unmap`）；SELinux 先换上新策略，再冲缓存、调回调（`security/selinux/ss/services.c:2231` 的 `avc_ss_reset`）。放前面，使用者在改动期间看不到半新半旧；放后面，改动和通知之间有一小段窗口，窗口里别人读到的可能是旧值，只有使用者本来就带版本复核时才安全。
- **依赖范围的粒度**：整个对象（`mmu_notifier_register`，`include/linux/mmu_notifier.h:291`，对一个地址空间登记）；一段区间（`mmu_interval_notifier_insert`，`:300`）；一个事件掩码（SELinux 的 `avc_add_callback(callback, events)`，`security/selinux/include/avc.h:161`）。粒度越细，入口越要去查表，通知越少。
- **回调能不能睡眠、能不能说不**：mmu_notifier 在不允许阻塞的模式下，回调要么当场做完，要么返回 `-EAGAIN`，而且「开头可能失败的回调不许再写收尾回调」，否则入口 `WARN_ON(ops->invalidate_range_end)`（`mm/mmu_notifier.c:495`）。
- **回调与重建抢跑**：回调作废之后，别人可能马上又填了旧值。mmu_notifier 头文件明说：开头到收尾之间不许在该范围里建新映射（`include/linux/mmu_notifier.h:136` 的 `establishment of sptes is forbidden`）；区间那一支还给使用者一个序号，重建前后要比（`mm/mmu_notifier.c:188` 的 `mmu_interval_read_begin`）。这是 S39 与 S40 混用的地方。
- **回调是自己作废，还是只发信号**：mmu_notifier、SELinux、VFIO 的回调都在回调里直接作废。租约的默认回调只发一个信号（`fs/locks.c:575` 的 `lease_break_callback` 调 `kill_fasync`），由持有者之后自己交还，改的人在 `__break_lease` 里用 `wait_event_interruptible_timeout` 等到超时或交还（`fs/locks.c:1683`）。后者是「请求交还」，不是「通知作废」，业务里对应「改之前要先征得持有者同意」，别和纯推混用。
- **登记表能不能变**：mmu_notifier 和 VFIO 随时登记、注销；SELinux 的登记表标了 `__ro_after_init`（`security/selinux/avc.c:120`），启动时一次建好。表固定的好处是入口不用管注销与回调的竞争。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X17-cache-and-invalidation.md](https://github.com/amwtke/x-shape/blob/master/formal/X17-cache-and-invalidation.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 没有过期时间兜底时，缓存落后源头的时间没有上限 | 补充说明 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 要收通知，必须先登记，并且带上失效回调；没带回调的登记被拒绝 | 租约没有 `lm_break` 就拒绝登记，`WARN_ON_ONCE` 后返回 `-ENOLCK`（`fs/locks.c:1979-1981`）；VFIO 的设备没有 `dma_unmap` 就不进通知名单（`drivers/vfio/vfio_iommu_type1.c:3108` 的 `vdev->ops->dma_unmap` 判断）；iommufd 要 pin 页，却没有 `ops->unmap`，在测试配置下 `WARN_ON`（`drivers/iommu/iommufd/device.c:1422`） | 租约是运行时 `WARN_ON_ONCE`；iommufd 只在 `CONFIG_IOMMUFD_TEST` 下才报；其余「仅约定」 |
| R2 | 改源头只走统一入口，入口之外不得直接改 | `mmu_notifier_invalidate_range_start` 是页表修改前必须调的入口（`include/linux/mmu_notifier.h:433`），`mm/` 下有 13 个文件在调（本次 `rg -l 'mmu_notifier_invalidate_range_start\(' mm` 复核）；SELinux 只有两处调 `avc_ss_reset`（`security/selinux/ss/services.c:2231`、`security/selinux/selinuxfs.c:176`）；VFS 的改动路径分散调 `break_lease`（`fs/open.c:112`） | 漏调入口没有机器检查，「仅约定」；入口里的 `might_sleep()`（`include/linux/mmu_notifier.h:435`）只在调了入口、却在不能睡眠的上下文里时报警 |
| R3 | 通知的次序固定；成对通知必须配平，开头会失败的定义不许再有收尾 | 成对要求写在头文件注释里（`include/linux/mmu_notifier.h:126` 的 `must be paired`）；入口发现违例 `WARN_ON(ops->invalidate_range_end)`（`mm/mmu_notifier.c:495`）；KVM 自己的计数不配平就 `WARN_ON_ONCE`（`virt/kvm/kvm_main.c:820`） | `WARN_ON`；其余「仅约定」 |
| R4 | 回调里只作废，不重建；动手之前要保证在这段时间里没人能重建 | 开头到收尾之间不许建新映射（`include/linux/mmu_notifier.h:136` 的 `sptes`）；VFIO 的驱动「必须在回调里 unpin」（`drivers/vfio/vfio_iommu_type1.c:1365` 的 `Drivers MUST unpin`）；iommufd 先 `prevent_access = true` 挡住新的使用，再通知（`drivers/iommu/iommufd/io_pagetable.c:792`），通知一百轮还没放掉就 `WARN_ON(tries > 100)`（`:799`） | iommufd 的 `WARN_ON` 兜底；回调里到底做没做重建，「仅约定」 |
| R5 | 通知方必须告诉回调能不能阻塞；不能阻塞时，回调做不完要明说，不许偷偷睡眠 | `non_block_start()` 与 `non_block_end()` 夹住不可阻塞模式下的回调（`mm/mmu_notifier.c:477`、`:480`）；回调返回的不是 `-EAGAIN` 就 `WARN_ON`（`mm/mmu_notifier.c:487`）；VFIO 通知前先放掉自己的锁，因为回调里的 unpin 要拿它（`drivers/vfio/vfio_iommu_type1.c:1383` 的 `mutex_unlock(&iommu->lock)`） | `non_block_start` 之内睡眠由内核的原子上下文检查报警；锁顺序靠 lockdep；其余「仅约定」 |
| R6 | 注销登记时，保证没有回调在跑，返回之后也不会再有 | `mmu_notifier_unregister` 摘链之后 `synchronize_srcu`（`mm/mmu_notifier.c:830`），入口遍历在 `srcu_read_lock` 里（`mm/mmu_notifier.c:468`）；VFIO 摘链时持 `device_list_lock`，通知也持它（`drivers/vfio/vfio_iommu_type1.c:3134` 的 `list_del(&vdev->iommu_entry)`）；SELinux 的表是 `__ro_after_init`，不注销（`security/selinux/avc.c:120`） | SRCU 结构本身；注销前 `BUG_ON(atomic_read(&mm->mm_count) <= 0)`（`mm/mmu_notifier.c:799`）；VFIO 靠同一把锁 |
| R7 | 作废之后重建，不得用作废之前读到的旧值（迁移新增） | 内核里只有区间那一支带序号：`mmu_interval_read_begin`（`mm/mmu_notifier.c:188`）取序号，重建后用序号复核；其余几家靠范围内禁止重建或持锁 | 迁移新增：业务里作废消息和重建可能交错到达，必须带版本或在重建时复核 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S39-invalidate-on-change.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S39-invalidate-on-change.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 页表通知（mm，使用者如 KVM） | `mm/mmu_notifier.c`、`include/linux/mmu_notifier.h` | `struct mmu_notifier_ops` 里的 `invalidate_range_start`、`invalidate_range_end`；区间版 `struct mmu_interval_notifier_ops` 的 `invalidate`（`include/linux/mmu_notifier.h:242`） | 登记方分布在 20 个 `.c` 文件（本次 `rg -l 'mmu_notifier_register\(\|mmu_interval_notifier_insert\(\|mmu_notifier_get\(' --glob '*.c' .`，含 mm 自己和 lib 里的测试） | KVM 的 `kvm_mmu_notifier_invalidate_range_start`（`virt/kvm/kvm_main.c:726`）、登记 `mmu_notifier_register`（`virt/kvm/kvm_main.c:900`） |
| SELinux 访问向量缓存 | `security/selinux/avc.c` | `avc_add_callback` 登记的复位回调（`security/selinux/avc.c:792`） | 启动时登记 3 个：网络缓存、LSM 通知、审计规则（`security/selinux/hooks.c:7747`、`:7750`、`:7753`） | `avc_ss_reset`（`security/selinux/avc.c:954`）；回调只冲缓存，如 `selinux_netcache_avc_callback` 调 `sel_netif_flush`（`security/selinux/hooks.c:189-198`） |
| VFIO 与 iommufd 的解映射通知 | `drivers/vfio/vfio_iommu_type1.c`、`drivers/iommu/iommufd/device.c` | `struct vfio_device_ops` 的 `dma_unmap`（`include/linux/vfio.h:143`）；iommufd 的 `struct iommufd_access_ops` 的 `unmap` | `.dma_unmap =` 在 4 个 `.c` 文件里赋值（`rg -l '\.dma_unmap\s*=' --glob '*.c' .`），其中 vfio_ccw、vfio_ap、i915 gvt 三个读过；vdpa_sim 一个没读，不计 | `vfio_notify_dma_unmap`（`drivers/vfio/vfio_iommu_type1.c:1368`）；`iommufd_access_notify_unmap`（`drivers/iommu/iommufd/device.c:1300`）；gvt 的 `intel_vgpu_dma_unmap` 删自己的缓存条目（`drivers/gpu/drm/i915/gvt/kvmgt.c:621`） |
| VFS 租约与委托（带握手，算半个） | `fs/locks.c` 的 `__break_lease`（`fs/locks.c:1598`） | `struct lease_manager_operations` 的 `lm_break`（`include/linux/filelock.h:48`） | `.lm_break =` 在 3 处赋值：`fs/locks.c:638`、`fs/nfsd/nfs4state.c:5583`、`fs/nfsd/nfs4layouts.c:786`（`rg -n '\.lm_break\s*=' --glob '*.c' .`）；都是同一个框架的使用者，只算一家 | 登记 `generic_add_lease`（`fs/locks.c:1808`）；`nfsd_break_deleg_cb`（`fs/nfsd/nfs4state.c:5499`）只标记已召回，交还要等客户端 |

这四家里，页表通知、VFIO 与 iommufd 两家六步都齐全；SELinux 前五步齐全，第 6 步空缺（登记表启动后不再变，见 R6）。第四家回调不作废，由持有者自己交还，所以不放进「每一步都满足」的名单。

### 最小真实示例

SELinux 的入口 `avc_ss_reset` 从 `security/selinux/avc.c:954` 起，下面摘的是它函数体的 959 到 969 行，通知方这一半的全部内容：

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

由构形决定的：先冲自己的缓存（`avc_flush`），再按登记的事件掩码逐个调回调（`c->events & AVC_CALLBACK_RESET`），某个回调出错也不中断后面的（只记下第一个错误）。业务只写回调本身，回调里只作废。重建不在这里：下次查询未命中时走 `avc_compute_av`（`security/selinux/avc.c:984`），那是 S38 的活。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「改了商品就删商品缓存」里的商品 | 一个源头：只能通过 `ChangeGate` 修改的对象类别，名字落在枚举上 |
| 「谁的缓存依赖谁」 | 登记：`subscribe(依赖范围, 失效回调)`，依赖范围是「某个 id」「一批 id」或「某类变更」 |
| 「改了就通知」 | 统一入口 `gate.change(key, 修改函数)`：先改，再按登记逐个通知（或先通知再改，由定义写死） |
| 「清掉缓存」 | 失效回调：只删副本、标记无效，不查库、不预热 |
| 「配置中心推送变更」 | 入口的一种实现：变更到达时由入口按登记通知本节点各缓存；跨节点的广播是另一层，见第 6 节 |
| 「用消息通知各个服务这条数据变了」 | 回调里只做一件事：把消息带来的范围转成对本地副本的作废 |
| 「计划依赖的对象改了，计划要重新生成」 | 覆盖分析 PG7-17（计划缓存）、PG5-45（计划依赖记录）、PG7-14（关系缓存）：按覆盖分析的说法，计划登记它依赖的对象，目录变化时由失效回调标无效，下次使用再重新生成。本次没有读 PostgreSQL 源码，以覆盖分析为准 |

### 落地草图

示意，不是定稿 API。

```java
InvalidationGate<ProductKey> gate = InvalidationGate.<ProductKey>builder("商品")
    .timing(Timing.AFTER_CHANGE)                                   // 改完再通知，次序写死
    .subscribe(Sub.of("商品详情缓存")
        .dependsOn(Scope.key())                                    // 依赖范围：单个 id
        .onInvalidate((ctx, key) -> detailCache.evict(key)))       // 只作废
    .subscribe(Sub.of("价格试算缓存")
        .dependsOn(Scope.prefix(ProductKey::category))             // 依赖范围：同一类目
        .onInvalidate((ctx, range) -> quoteCache.evictRange(range)))
    .onCallbackError(Policy.CONTINUE_AND_REPORT)                   // 一个回调失败，别的照调
    .build();                       // 回调为空、依赖范围为空、回调里持有写句柄，则抛异常

gate.change(new ProductKey("A1"), ctx -> store.update(ctx.key(), newPrice));  // 唯一入口
```

### 定义构建期应检查的规则

- 每个登记必须同时有依赖范围和失效回调，缺一抛异常（R1）。
- 失效回调拿到的 Context 只有作废用的句柄，没有源头的写句柄，也没有缓存的「填」方法，编译期就不给（R2、R4）。
- 通知时机在定义里必须二选一写明，不允许运行时传（R3）。
- 回调要声明是否可能阻塞；入口在不许阻塞的调用里只调声明过「不阻塞」的回调（R5）。
- 注销接口必须返回「已确认没有回调在跑」，不能返回「已提交注销」（R6）。
- 如果缓存的填充与作废可能交错到达，定义里必须声明带版本复核，或填充时持同一把锁（R7）。

### 典型场景

- 商品与价格：商品、价格、库存各有一份详情缓存；改商品只能走 `gate.change`，三份缓存按各自登记的范围作废。下次查详情时才重新取。
- 权限变更：改角色权限时，网关、各业务服务内存里的权限缓存都登记了「依赖这个角色」；入口一次通知全部，回调只清缓存，不在回调里重新拉权限。
- 配置发布：每个节点登记自己依赖的配置项；发布入口改完配置后通知本节点的各个使用者，使用者下次读取时拿到新值。跨节点的推送由配置中心负责，节点内这一层仍是本卡。

## 6. 与其它构形的关系

- **S20 事件通知链**：通知怎么传递，用的就是它那一套：登记名单、逐个调回调。S39 多出来的是三条规矩：登记时要声明依赖范围；改源头只能走统一入口，不能谁想改谁自己去广播；回调只作废，不重建，也不许借机再改源头。S20 的回调可以做任何事，S39 的回调被框架限死。所以 clk 的频率变化通知（`drivers/clk/clk.c:1834` 的 `__clk_notify`）不算本卡：订阅者可以否决、可以重新配置，它是 S20 的用法，不是缓存作废。
- **S40 用时校验**：S40 的源头只改版本号，不通知任何人，用的人每次自己比。判别办法：改源头的代码知不知道有哪些缓存。知道、并且负责通知，用 S39；不知道，用的人自己比，用 S40。两者可以混用：先推一个作废，推丢了或者来得晚，再靠版本复核兜底（见第 2 节「回调与重建抢跑」，mmu_notifier 的区间一支就是这样用的）。
- **S38 未命中填充**：S39 作废之后，下一次用到时的重新填，就是 S38。两者合起来才是一个完整的缓存：S38 管进，S39 管出。
- **S16 关闸排空**：S16 是改之前把在途的使用者挡在门外、等它们退场；S39 是不挡人，只是告诉持有者「你手里的副本不能再信了」。租约那一家比较接近 S16：改的人被挡在 `__break_lease` 里等持有者交还。区别在有没有「挡」：S39 的回调返回就算通知完成，不等使用者做了什么。
- **X10 发布与下线**：持有者自己下线时要注销登记，注销要保证没有回调在跑，那一半用的是 X10 里「先摘牌、等用完、再拆」的做法。
- **不要和过期时间混为一谈**：设一个存活时间让缓存自己失效，没有登记，也没有通知，不属于本构形。

**看起来像但不算**

- 直写之后让页缓存作废：写的人自己调 `kiocb_invalidate_pages`（`mm/filemap.c:2924`）和 `invalidate_inode_pages2_range`（`mm/truncate.c:672`），没有别人登记，是改的人顺手清自己这份，不是「登记加回调」。
- FUSE 的 `fuse_notify_inval_inode`（`fs/fuse/dev.c:1655`）：是用户态的服务端主动告诉内核「这个 inode 的缓存作废」，推的方向是外部来源，内核这边没有按依赖登记、再逐个调回调的这层结构。
- crypto 的 `crypto_remove_spawns`（`crypto/algapi.c:165`）：实现被取代时，框架自己杀掉依赖它的实例，没有使用者提供的失效回调，是框架内部的级联清理，只有 crypto 一家，候选 C16 里已记。
- TLB 刷新 `mmu_gather`（`include/asm-generic/tlb.h:321`）：改页表后必须刷，但是同一个 mm 子系统的内部动作，没有登记，也不通知别的缓存持有者；让别的持有者知道的，是上面的 mmu_notifier。

## 7. 给 coding agent 的约束

**选型判据**：同一份源头被多处各留了副本；改源头的代码路径是可以收拢成一个入口的；持有副本的一方能事先说出自己依赖什么；作废只需要丢掉副本，不需要当场补一份新的。

**硬规则**

1. 每个缓存持有者必须在定义里登记依赖范围和失效回调；缺一，`build()` 抛异常。检查：构建期校验。
2. 改源头只能调 `gate.change(...)`。业务代码里不得直接调源头的写方法。检查：源头的写句柄只由入口持有，业务拿不到；静态搜索源头写方法的调用点只出现在入口里。
3. 通知时机（改前、改后、成对）在定义里写明，运行时不可改；成对定义里，开头与收尾的调用次数必须相等。检查：入口在出口处断言配平。
4. 失效回调里禁止出现填充缓存的调用、对源头的写调用和阻塞的远程调用（除非定义里声明了「可阻塞」）。检查：回调的 Context 不提供这些句柄。
5. 一个回调失败，不得中断对后面登记者的通知；失败要上报，不得吞掉。
6. 注销登记的接口返回时，保证该登记者的回调已经不在执行，之后也不会再被调。检查：并发测试。
7. 作废与重建可能交错时，重建必须带版本复核，或者与作废持同一把锁。检查：并发测试（迁移新增）。

**验收办法**

- 登记两个缓存，改一次源头，断言两个回调各被调用一次，且回调返回时缓存里没有新值。
- 回调里故意抛异常，断言后面的登记者仍被通知，异常被上报。
- 在回调执行期间并发注销，断言注销阻塞到回调结束，注销之后再改源头，不再调该回调。
- 作废与重建并发：改源头的同时有一个读者在重建，断言最终缓存里不会留下改动之前的值。
- 绕过入口直接改源头，断言构建期或测试期失败（没有写句柄可拿）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不符，已按源码写**：（1）线索里的「mmu_notifier 页表一变就通知」成立，但「改源头只能走统一入口」在内核里只是约定：`mm/` 下有 13 个文件各自调入口，没有机器检查漏调，只有 lockdep 假锁和 `might_sleep()` 管调了之后的次序。（2）线索把租约与委托（`break_lease`）当作同类。源码里默认回调只发信号，改的人要等持有者交还，所以只算「带握手的半个」，不放进六步齐全的名单。（3）线索里的 SELinux 访问向量缓存成立，但登记表是 `__ro_after_init`，启动之后不注销，第 6 步在那里没有对应物；审计规则那条回调（`security/selinux/ss/services.c:3573` 的 `selinux_audit_rule_avc_callback`）调的是 `audit_update_lsm_rules`，名字上是「更新」，本次没读它的函数体，不确定它算作废还是重建。
- clk 的频率通知、直写后页缓存作废、FUSE 主动作废、crypto 的 `crypto_remove_spawns`、TLB 的 `mmu_gather`，都按第 6 节的理由不算本卡。FUSE 一家只读了入口函数头，没读 `fuse_reverse_inval_inode` 的函数体。
- VFIO 与 iommufd 这一家，我把它们当作一个子系统：两边在 `drivers/vfio` 和 `drivers/iommu/iommufd` 两个目录，但通知接口是同一个 `dma_unmap`（`drivers/vfio/iommufd.c:235` 的 `vfio_emulated_unmap` 把 iommufd 的通知转给驱动的 `dma_unmap`）。严格按维护者分可算两家，这里保守只算一家。iommufd 的注销保证来自 `iommufd_access_notify_unmap` 的文档注释，本次没有读 `iommufd_object_destroy_user` 的实现去核实它真的等回调。
- mmu_notifier 登记方 20 个文件的计数含 mm 自己和 lib 的测试，没有逐个区分哪些是真实使用者。
- 租约一家的「改之前通知」是对的，但 `fl->fl_break_time` 的超时强收是否等同于「注销保证」，本次没有细读。
- 覆盖分析 PG7-17、PG5-45、PG7-14 只对到覆盖分析里的描述，没有读 PostgreSQL 源码。
- 业务侧的 `InvalidationGate` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
