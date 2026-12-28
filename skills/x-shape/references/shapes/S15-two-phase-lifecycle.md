<!-- 由 tools/build_skill.py 从 shapes/S15-two-phase-lifecycle.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S15-two-phase-lifecycle.md -->

# S15 两段式生命周期（Two-phase Lifecycle）

> **一句话**：创建分两段，先初始化（别人找不到它），最后一步才发布；销毁也分两段，先撤销发布，等引用归零后由唯一的 release 出口释放。查找只能「尝试取引用」，取不到就当它不存在。
> **属于**：[X10 发布与下线](X10-publish-and-retire.md)｜**填补的空白**：生命周期｜**证据**：7 个独立子系统（驱动模型 device/kobject、文件描述符表、iommufd、RDMA uverbs、cgroup css、网络设备注册、Rust 内核抽象），置信度 高
> **来源笔记**：z01 01.4、01.5；z14 14.5、14.6；z16 16.3、16.4、故意放大错误的调试选项；z06 06.4、06.8；z02 02.3、02.4；z18 18.3、18.14；z03 03.8；z21 21.8；z17 17.2、17.7、种子之外的发现

## 1. 什么时候用

- 业务文档写「商品要先存草稿，审核通过后才上架」「用户不能看到半成品」。
- 写「下架后不能再被搜到，但已经在下单的人要能走完」「归档后确认没有未结订单才真正清理」。
- 写「API 密钥创建后才生效，吊销后立即不可用，历史调用记录保留到清理」。
- 写「租户开通分很多步，全部完成才对外可见；注销时先停止对外服务，再逐步回收」。
- 对象会被多方同时持有（搜索、订单、缓存、异步任务），没人能说「现在可以直接删」。
- 写「编号一旦发出去，对方可能马上拿它来查」，所以必须先占号、后发布。

**不适用的情况，以及容易混淆的构形**

- 要对一个正在被使用的东西做「改一下再放回去」（换配置、迁移数据、维护窗口），用 **S16 关闸排空**。区别：S15 管一个对象从出生到消亡的全过程，只在对象身上发生一次；S16 管「正在被使用时做改动」的那一小段，同一个对象可以反复关闸、开闸。S15 的下线第一步常常就是一次 S16（先拦新使用者、等在途走完，才算「撤销发布」完成）。
- 只是多步申请资源、失败要退回：用 **S09 作用域资源** 或 **S08 可逆步骤梯**。S15 只规定「发布放最后」和「释放只有一个出口」，不管中间步骤怎么撤销。
- 各部件到齐才统一装配：用 **S14 依赖就绪与聚合装配**。
- 只有「启用/停用」两个状态、可以反复切换、没有引用方：普通状态机即可，不需要 S15。

**两半可以单独用（2026-12-25 补）**：这张卡把「建好了才露面」和「先撤入口、等用完、从一个出口释放」写成一个对象的一生。实际要做的常常只有一半：

- 只要上线这一半（服务准备好了才去登记、对象建完才放进查找表）：照固定流程第 1 到 4 步，守 R1、R2、R6。
- 只要下线这一半（先注销或摘掉入口，再等在途的走完，再释放）：照第 6 到 8 步，守 R3、R5；有人可能在撤入口的同时进来，再加第 5 步和 R4。
- 只写一半时，要写明另一半归谁：只管登记的，进程被杀时没人注销，要靠对方那边过期（S37）；只管下线的，要保证对象露面之前确实已经建好。

对照 Spring 四个项目时，归到本卡的 35 条里 33 条只算「部分」。常见的是两种：只做了其中一半；两半都有，但下线不等在途的使用者，使用者也不用「尝试取引用」。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. **分配并初始化**：对象带着引用计数（初值 1）和 release 回调出生，此时没有任何查找入口指向它（`drivers/base/core.c:3156` 的 `device_initialize`，`drivers/iommu/iommufd/main.c:34-63` 的 `_iommufd_object_alloc`）。
2. **预留身份（可选）**：先占一个编号或名字，但扩展点里放的是占位值，查找命中不了（`xa_alloc(..., XA_ZERO_ENTRY, ...)`，`drivers/iommu/iommufd/main.c:56`；`get_unused_fd_flags()`，`include/linux/file.h:92`）。
3. **做所有可能失败的初始化**。失败路径分两条：发布之前，调 abort，直接释放（`iommufd_object_abort`，`drivers/iommu/iommufd/main.c:116-131`；`put_unused_fd`）；初始化已经做完、有人可能拿到引用时，只许 put，不许直接释放内存（`device_add` 注释，`drivers/base/core.c:3563-3570`）。
4. **发布**：一个不会失败的动作，让对象对查找可见（`fd_install`，`fs/file.c:680-702`，无返回值；`iommufd_object_finalize`，`drivers/iommu/iommufd/main.c:102-113`，无返回值；`css->flags |= CSS_ONLINE` 加 `rcu_assign_pointer`，`kernel/cgroup/cgroup.c:5741-5742`）。发布之后引擎不再允许回滚。
5. **使用**：所有使用者通过「尝试取引用」进入，取到才能用，取不到当作不存在（`refcount_inc_not_zero`，`include/linux/refcount.h:333`，`__must_check`）。
6. **撤销发布**：先让新的查找命中不了，状态改成「正在注销」（`NETREG_UNREGISTERING`，`net/core/dev.c:12407`；`kill_css`，`kernel/cgroup/cgroup.c:6090`）。这一步之后不再有新引用产生。
7. **等引用归零**：由最后一个 put 触发，或由引擎主动等待（`netdev_wait_allrefs_any`，`net/core/dev.c:11729`）。有的系统在这里还要再等一个宽限期，确认没有读者还在看旧指针（`css_free_rwork_fn`，`kernel/cgroup/cgroup.c:5579`）。
8. **release**：唯一释放出口。按「回调自己的资源、再放父对象引用」顺序执行（`kobject_cleanup`，`lib/kobject.c:663-698`；`device_release`，`drivers/base/core.c:2542-2570`）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 初始化 | 填字段、做所有可失败的准备 | 是 | 无 | 发布前；对象还没人看得见 |
| 发布 | 把对象放进查找入口的那一个动作 | 是（通常由引擎提供） | 无；不允许业务自己写第二处 | 创建流程的最后一步；不可失败 |
| 撤销发布 | 摘掉查找入口、改状态 | 是 | 无 | 下线的第一步；可与关闸排空（S16）合用 |
| release | 释放对象自身资源 | 是 | 缺失则告警：`device_release` 里 `WARN`（`drivers/base/core.c:2568`）；`kobject_cleanup` 只打 `pr_debug`（`lib/kobject.c:672-675`） | 最后一个引用放掉时；上下文可能受限，见旋钮 |
| 尝试取引用 | 查找函数里的「取不到就返回空」 | 是 | 无 | 查找路径；通常在读侧保护之内 |

### 设计旋钮

1. **发布的手段**：装入句柄表（`fd_install`，`iommufd_object_finalize`）；挂进链表并发出事件（`device_add`，`kobject_uevent(KOBJ_ADD)` 在 `drivers/base/core.c:3671`，探测放在 `bus_probe_device`，`drivers/base/core.c:3690`）；置标志位并发布指针（css 的 `CSS_ONLINE`，`kernel/cgroup/cgroup.c:5741`）；状态字改写（`reg_state` 置 `NETREG_REGISTERED`，`net/core/dev.c:11444`）。
2. **release 在什么上下文执行**：最后一个 put 所在的任何上下文（kobject）；或推迟到工作队列再经一个宽限期（css：`css_release` 用 `queue_work` 排一个工作项，`kernel/cgroup/cgroup.c:5697`；该工作项末尾用 `queue_rcu_work` 排 `css_free_rwork_fn`，`kernel/cgroup/cgroup.c:5693-5694`；四阶段注释 `kernel/cgroup/cgroup.c:5557-5578`）；网络设备把析构放进 todo 队列统一做（`netdev_run_todo` 定义在 `net/core/dev.c:11687`，`reg_state` 改为 `NETREG_UNREGISTERED` 及后续释放在 `net/core/dev.c:11722-11743`）。
3. **撤销发布后是否等待在途使用者**：不等，只等引用归零（kobject）；主动等并反复告警（网络设备，`netdev_wait_allrefs_any` 里 `msleep` 退避、超时后 `pr_emerg` 打印，`net/core/dev.c:11626-11656`）；先 kill 再确认所有 CPU 都看到（css，用 `percpu_ref_kill_and_confirm`，`kernel/cgroup/cgroup.c:6110-6125` 附近）。
4. **编号是否允许立即复用**：fd 号在 `fd_install` 之前扩展点为 NULL，别人想占同一个号会得到 `-EBUSY`（注释说明「成功分配的 fd 在 fd_install 之前扩展点为 NULL」这一不变式，`fs/file.c:1308-1316`；返回 `-EBUSY` 的是 `Ebusy:` 标号，`fs/file.c:1344`）；稳定句柄（pidfd）用文件引用延长对象寿命，使数字 id 的复用不再产生误指（`kernel/pid.c:667` 调 `pidfd_prepare`，笔记 z18 18.14 未展开读，证据弱）。
5. **引用计数是否带饱和与下溢检测**：`refcount_t` 溢出或下溢时把计数钉死在 `REFCOUNT_SATURATED`（`include/linux/refcount.h:115`），宁可泄漏也不误释放。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X10-publish-and-retire.md](https://github.com/amwtke/x-shape/blob/master/formal/X10-publish-and-retire.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 查找和占用引用必须是同一步，不能拆成「看一眼」和「真的拿」 | 补充说明 |
| 「谁还握着引用」这类状态要不要落盘，进程可能重启就必须落盘 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 发布是创建流程里最后一个动作，发布之后不再有可失败的步骤 | `iommufd_object_finalize` 注释「Once another thread can see the object pointer ... only call finalize once object creation cannot fail」（`drivers/iommu/iommufd/main.c:95-100`）；`fd_install` 无返回值（`fs/file.c:680`） | 类型（发布函数无返回值）；`WARN_ON(old != XA_ZERO_ENTRY)`（`drivers/iommu/iommufd/main.c:112`）；`VFS_BUG_ON`（`fs/file.c:697`） |
| R2 | 发布前失败直接释放；初始化之后失败只能 put，不得直接释放内存 | `device_add` 注释（`drivers/base/core.c:3563-3570`）；`kobject_add` 失败也必须 `kobject_put`（`lib/kobject.c:397-406`） | 仅约定（文档与注释）。坏写法「add 失败后直接 kfree」没有找到机器检查，见第 8 节 |
| R3 | 只有 release 回调能释放对象；release 不得为空，不得是 kfree | `kref_put` 注释「caller may not pass NULL or kfree() as the release function」（`kref_put` 的注释与声明，`include/linux/kref.h:54-62`）；`Documentation/core-api/kobject.rst:279-284` 禁用空 release | 运行时告警：`device_release` 的 `WARN`（`drivers/base/core.c:2568`）；`kobject_cleanup` 只有 `pr_debug`（`lib/kobject.c:672-675`），弱 |
| R4 | 查找返回时要么带着引用，要么失败；失败分支不得再碰对象 | `refcount_inc_not_zero` 为 `__must_check`（`include/linux/refcount.h:332-333`） | 编译期（`__must_check`）；失败后不碰对象仅约定 |
| R5 | 先撤销发布，再拆除，不能反过来 | `unregister` 先置 `NETREG_UNREGISTERING`（`net/core/dev.c:12407`）再调 `ndo_uninit`（`net/core/dev.c:12451`）；css 先 `kill_css` 再 `offline_css`（`kernel/cgroup/cgroup.c:6090`、`:5755`） | 状态断言：`BUG_ON(dev->reg_state != NETREG_REGISTERED)`（`net/core/dev.c:12382`）；`lockdep_assert_held(&cgroup_mutex)`（笔记 z18 18.3，未复核） |
| R6 | 每个对象只发布一次，不得「复活」 | `device_add` 注释「not designed to work with devices that get unregistered and then spring back to life」（`device_add` 之上的注释，同时提到 `device_register()`，`drivers/base/core.c:3555-3561`） | `BUG_ON(dev->reg_state != NETREG_UNINITIALIZED)`（`net/core/dev.c:11340`）；`VFS_BUG_ON` 目标扩展点必须为 NULL（`fs/file.c:697`） |
| R7 | 带引用计数的对象必须动态分配，不能放在静态区或栈上 | `Documentation/core-api/kobject.rst:205-208` | 仅约定：文档写的是「以后版本会加运行时检查」（未来时），本次没有找到现成检查 |
| R8 | 计数异常时宁可泄漏也不释放：溢出、下溢、从 0 加回都要报警并钉死 | `include/linux/refcount.h:115`；`lib/refcount.c:13-36`（`refcount_warn_saturate` 先 `refcount_set(r, REFCOUNT_SATURATED)`，再按类型 `REFCOUNT_WARN`，即 `WARN_ONCE`） | 类型（`refcount_t` 不是 `atomic_t`）；运行时 `WARN_ONCE` |
| R9 | （迁移新增）对外可见的状态字只能在「发布」「撤销发布」两处改写，业务代码不得直接改 | 内核对应物：`reg_state` 在 `register_netdevice`（`net/core/dev.c:11444`）、`unregister_netdevice_many_notify`（`net/core/dev.c:12407`）、`netdev_run_todo`（`net/core/dev.c:11722`）、`free_netdev`（`net/core/dev.c:12234`）里改写；另有 `init_dummy_netdev` 直接赋 `NETREG_DUMMY`（`net/core/dev.c:11524`），不走注册流程 | 迁移后在 `build()` 里检查：状态字不暴露 setter |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S15-two-phase-lifecycle.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S15-two-phase-lifecycle.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 驱动模型 | `drivers/base/core.c` 的 `device_initialize`、`device_add`、`device_release` | `dev->release`（或 type、class 的 release） | 所有设备 | `drivers/base/core.c:3156、3572、2542` |
| 文件描述符表 | `fs/file.c`、`include/linux/file.h` 的 `get_unused_fd_flags`、`fd_install`、`FD_PREPARE` | 「造出 `struct file` 的那个表达式」 | 7.0 新增 `FD_PREPARE`、`FD_ADD`，`fs/open.c:1366` 一行用法 | `include/linux/file.h:142-253` |
| iommufd | `drivers/iommu/iommufd/main.c` 的 alloc、finalize、abort | `struct iommufd_object_ops`（`destroy`、`abort` 等） | 每种对象类型一行（笔记计数，未复核） | `drivers/iommu/iommufd/main.c:34-131` |
| RDMA uverbs | `drivers/infiniband/core/rdma_core.c` 的 `alloc_begin`、`alloc_commit`、`alloc_abort` | `uverbs_obj_type_class` | 头文件列出全部合法序列 | `include/rdma/uverbs_types.h:26-48` |
| cgroup css | `kernel/cgroup/cgroup.c` 四阶段销毁 | `css_online`、`css_offline`、`css_released`、`css_free` | 所有控制器共用（笔记：15 个） | `kernel/cgroup/cgroup.c:5557-5578` |
| 网络设备 | `net/core/dev.c` 的 `register_netdevice`、`netdev_run_todo`、`free_netdev` | `ndo_init`、`ndo_uninit`、`priv_destructor` | 所有网卡驱动 | `net/core/dev.c:11340、11722-11743、12233` |
| Rust 抽象 | `rust/kernel/driver.rs` 的 `Registration<T>`，`sync/aref.rs` 的 `ARef<T>` | `RegistrationOps::unregister`、`AlwaysRefCounted::dec_ref` | 注册即 RAII，drop 即注销或减计数 | `rust/kernel/driver.rs:170-171`、`rust/kernel/sync/aref.rs:40、68` |

### 最小真实示例

三处真实代码拼在一起看（每行前注明来源）：

```c
/* fs/open.c:1366 */          return FD_ADD(how->flags, do_file_open(dfd, name, &op));
/* include/linux/file.h:164-167 出错时统一收尾 */
	if (unlikely(fdf->__fd >= 0))              put_unused_fd(fdf->__fd);
	if (unlikely(!IS_ERR_OR_NULL(fdf->__file))) fput(fdf->__file);
/* include/linux/file.h:230-232 发布，之后所有权交出 */
	fd_install(fdp->__fd, fdp->__file);
	retain_and_null_ptr(fdp->__file);
	take_fd(fdp->__fd);
```

业务只写「造对象」这一个表达式（第 1 行）；预留编号、失败放回、发布、交出所有权全由宏决定。发布之前的任何失败只会走第二段的析构；一旦走到 `fd_install`，析构就变成空操作。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「草稿」「半成品」 | 初始化阶段的对象：查询入口里没有它，一个枚举值 `DRAFT` 只存在于创建流程内部 |
| 「上架」「生效」「开通完成」 | 唯一的发布扩展点，一个函数，不可失败（只写入「对外可见」的那一处） |
| 「下架」「吊销」「注销」 | 撤销发布扩展点；之后新的查询命中不了 |
| 「已经在下单的人要能走完」 | 引用计数：在途使用者各持一份引用，查询返回的是「带引用的句柄」 |
| 「归档」「彻底清理」 | release 回调；业务代码只能在这里删除底层数据 |
| 「编号」「密钥 id」 | 预留阶段的编号，占位后别人查不到 |
| 业务状态名 | 枚举常量，仅在发布、撤销发布两处被改写 |

### 落地草图

示意，不是定稿 API：

```java
public enum Product implements LifecycleKind { PRODUCT }

static final Lifecycle<ProductDraft, Sku, ProductCtx> PRODUCT_LIFECYCLE =
    Lifecycle.<ProductDraft, Sku, ProductCtx>builder(Product.PRODUCT)
        .initialize(ProductSteps::buildDraft)       // 可失败；失败只会走 discard
        .discard(ProductSteps::dropDraft)           // 发布前失败的唯一出口
        .publish(ProductSteps::putIntoCatalog)      // 最后一步，不返回错误
        .unpublish(ProductSteps::removeFromCatalog) // 下线第一步
        .release(ProductSteps::eraseStorage)        // 引用归零后的唯一释放点
        .build();                                   // 缺任何一个扩展点在此抛异常

// 使用方只能这样拿：取不到就是「不存在」
try (Handle<Sku> h = catalog.tryAcquire(skuId).orElseThrow(NotFound::new)) {
    orderService.place(h.get(), ctx);               // close() 即放引用
}
```

### 定义构建期应检查的规则

- 五个扩展点（初始化、discard、发布、撤销发布、release）缺一不可（对应 R3）。
- 发布扩展点的签名没有受检异常、没有错误返回值（R1）。
- 对外暴露的查找方法只返回 `Optional<Handle>`，不返回裸对象；业务代码拿不到绕过引用的读取入口（R4）。
- 状态字没有公开 setter，只有引擎在发布与撤销发布两处改写（R9、R5）。
- 没有任何业务类直接调用底层删除；删除只出现在 release 扩展点里（R3，可用结构测试检查）。

### 典型场景

- **商品上架**：草稿阶段运营随便改，发布扩展点才写进搜索与目录；下架先摘掉入口，在途订单各自持引用，最后一单结束后才归档清理。
- **API 密钥**：先生成并预留 id，写完权限与审计记录，最后才让网关能查到它；吊销立即让新请求查不到，仍在处理的请求走完。
- **租户开通**：库、队列、域名全部建好再发布；注销时先对外下线，等所有在途任务放手，再按反序回收。

## 6. 与其它构形的关系

- **MyLuncher、statemachine、pipeliner**：状态机管「状态之间怎么流转」，S15 管「哪一个状态变化对外可见、谁有权释放」。商品的审批流（草稿、待审、通过）可用状态机，但「通过后上架」这一步必须落进 S15 的发布扩展点。责任链和数据流管道没有对象寿命的概念，S15 补的就是这个空白。
- **S16 关闸排空**：最容易混淆。S15 是对象的一生，一次性、单向、以引用归零结束；S16 是对「正在被使用的东西」做改动的一小段，可以反复开关，对象在关闸前后还是同一个。S15 下线的第一步（撤销发布并等在途使用者走完）就是一次 S16，S16 的「永久关闭」旋钮就是 S15 的下线。判别办法：问「做完之后这个对象还在吗」，不在了就是 S15，还在就是 S16。
- **S09 作用域资源**：S09 负责失败时逆序退回已拿到的资源，常放在 S15 的初始化扩展点里面。
- **S14 依赖就绪与聚合装配**：发布前要等各部件到齐时使用，S14 决定「何时可以发布」，S15 决定「发布后怎样」。
- **S17 每租户实例**：每个租户的私有状态各自有一套 S15 生命周期。
- **S55 协作式停止**：对象自带后台任务时，撤销发布之后、释放之前，用 [S55 协作式停止](S55-cooperative-stop.md) 把任务停稳。

## 7. 给 coding agent 的约束

### 选型判据

- 业务文档出现「不能让用户看到半成品」「下线后不能再被查到」「在途的要处理完」「对象被多处持有」中的两条以上，选 S15。
- 对象一生只上线一次、下线后不再回来；如果要反复停用再启用同一个对象，改用 S16 的开闸/关闸。
- 只涉及一个对象的一次改动（换配置、迁移），不选 S15，选 S16。

### 生成代码时的硬规则

1. 创建流程只有一个发布调用，且是流程的最后一条语句；发布调用之后不得出现可抛异常或返回错误的语句（R1）。
2. 发布前的失败走 discard，发布后的失败只能走「放引用」，不得直接删除底层数据（R2）。
3. 删除底层数据只能出现在 release 扩展点里，其它位置出现删除调用视为违规（R3）。
4. 所有查找方法返回 `Optional<Handle>`，调用方必须处理空值；禁止缓存裸对象引用跨请求使用（R4）。
5. 下线顺序固定：先撤销发布，再等引用归零，最后 release（R5）。
6. 状态字只在发布与撤销发布两处写入（R9）。
7. 同一个 id 不得二次发布；需要「重新上架」时创建新对象（R6）。
8. 不得为了消除「缺 release」的报错而写空实现（R3，`Documentation/core-api/kobject.rst:283-284` 同款禁令）。

### 验收办法

- 单测：在发布扩展点之前注入失败，断言查询入口里始终查不到对象、底层数据被清理；在发布之后注入失败，断言走的是放引用而不是删除。
- 单测：撤销发布后，已持有句柄的使用者仍可完成工作，新的 `tryAcquire` 返回空；最后一个句柄关闭后 release 恰好执行一次。
- 并发测试：反复交替「查找并使用」与「下线」，断言没有使用已释放对象的情况。
- 仿内核的放大手段：测试环境里让 release 随机延迟 1 到 4 秒（对应 `DEBUG_KOBJECT_RELEASE`，`kobject_release` 里 `CONFIG_DEBUG_KOBJECT_RELEASE` 分支算延迟 `HZ + HZ * get_random_u32_below(4)`，`lib/kobject.c:709-720`；选项定义 `lib/Kconfig.debug:1777`），把「放引用后立刻假设已释放」的错误逼出来；另可让每次发布后立刻撤销再重来（对应 `DEBUG_TEST_DRIVER_REMOVE`，`drivers/base/Kconfig:152-161` 附近，笔记引用，未复核）。
- 状态流转检查器：对象类型注册一份描述，非法转移（如对已销毁对象再 init）打印并触发修复回调，对应 `debugobjects`（`struct debug_obj_descr` 的回调表在 `include/linux/debugobjects.h:59-67`；状态枚举 `:9-15`）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 「add 失败后直接 kfree」没有找到机器检查（笔记 z01 01.4 同样记作未找到），R2 只能写「仅约定」。
- `Documentation/core-api/kobject.rst:205-208` 说静态声明的运行期检查是「以后版本」，笔记 z01 01.5 把它列成已有不变式，按源码改写为「仅约定」（R7）。
- 笔记 z01 01.5 称 kobject 无 release 时告警；源码里 `kobject_cleanup` 只有 `pr_debug`（`lib/kobject.c:672-675`），真正的 `WARN` 在 `device_release`（`drivers/base/core.c:2568`）。文档说「内核会警告」，对 kobject 本体并不严格成立。
- 笔记 z03 03.8 把 `reg_state = REGISTERED` 写成无条件；源码是 `ret ? NETREG_UNREGISTERED : NETREG_REGISTERED`（`net/core/dev.c:11444`），`netdev_register_kobject` 失败时直接进「已注销」。
- pidfd（z18 18.14）笔记自称未展开读校验细节，本卡只引用了 `kernel/pid.c:667` 的调用点，证据弱，不计入独立子系统。
- RCU 的发布与回收（z06 06.4）、`xarray` 句柄表（z14 14.6）、匿名 inode（z02 02.4）、Rust `Registration`/`ARef`（z17）本卡只引用类型与声明位置，没有逐条核对其内部实现。
- 复现计数：`refcount_inc_not_zero` 笔记写 184 个文件；独立核对用 `rg -l "refcount_inc_not_zero" -g '*.[ch]'` 在源码根下实测为 218 个文件（偏差超 5%，以实测为准）。其余计数（css「15 个」、iommufd 每类型一行）未复核。
- 「编号是否允许立即复用」旋钮：除 fd 号窗口外，没有核到其它子系统的复用策略。
- 本卡的 Java 草图为示意，`Lifecycle` API 未经任何仓库验证。
- **独立核对（2026-12-14）**：引用共 80 条；改写为完整路径 0 条；行号修正 1 条（kref.h 区间扩到含 `kref_put` 声明）；说法按源码改写 4 条（css_release 并非直接调度 RCU 回调而是先排工作项；R9「reg_state 全部在三处改写」实际还有 `netdev_run_todo` 与 `init_dummy_netdev`；fd `-EBUSY` 返回点在 `fs/file.c:1344`，所引注释只说明不变式；`refcount_inc_not_zero` 文件数 184 改实测 218）；删除证据 0 条；补标识符 9 条；计数抽查 1 个（卡内无标「已复核」的计数，只能抽 `refcount_inc_not_zero`）、修正 1 个。未能核实：`lockdep_assert_held`（z18 18.3）在 R5 的说法未回源；RDMA `rdma_core.c` 只确认函数名存在；css「15 个」、iommufd 每类型一行未复跑。
- **2026-12-25 补了「两半可以单独用」**（第 1 节末尾）：依据是 `archs/` 里四个 Spring 项目的归类结果（35 条里 33 条「部分」），不是新的内核证据；每一半该守哪几条规则是从第 2、3 节原有内容里挑出来的，没有新增规则。
