<!-- 由 tools/build_skill.py 从 shapes/S11-validate-then-commit.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S11-validate-then-commit.md -->

# S11 校验后原子提交（Validate-then-Commit）

> **一句话**：改动先做在副本或影子上，不碰生效中的状态；对整个新状态做无副作用的校验，可以只校验不提交；提交在一个点上把副本切成生效，提交不得失败（或只允许返回封闭的几种错误）；旧状态等读者离开后再释放。放弃时只需丢弃副本。
> **属于**：[X06 先验后提交](X06-prepare-then-commit.md)｜**填补的空白**：补偿回滚（轻量版：没有可补偿的东西）、版本演进（代际与版本令牌）｜**证据**：7 个独立子系统（DRM atomic、块设备队列限制、进程凭证、nf_tables、ethtool 配置、setns、dm 换表），置信度 高（骨架），中（「副本」的粒度各异，nf_tables 并非真正的副本）
> **来源笔记**：z11 11.1、11.4、种子之外的发现；z08 08.5、08.8；z09 09.4、09.5、09.10；z04 04.3、04.4、04.5；z03 03.16；z18 18.7；z21 21.8；z05 05.11；z06 06.4

## 1. 什么时候用
- 业务文档写「这一批价格 / 配置要一起生效，不能出现一部分新一部分旧」。
- 业务文档写「先预览影响，确认后再提交」「先试算，不真正落库」。
- 业务文档写「订单改单：改完要整体重新校验（库存、优惠、额度），通过了才替换原单；不通过，原单原样保留」。
- 业务文档写「校验不通过时不需要释放任何东西，直接丢弃草稿」。
- 业务文档要求「读的人要么看到全部旧值，要么看到全部新值」「变更通知必须在生效之后发」。

**不适用**：
- 牵涉多个独立系统，每个系统各自占着一份预留，拒绝时要通知已同意的系统释放：用 S10 三段式协商。判别办法：失败时有没有别人手里的东西要还。S11 失败只丢副本，没有「取消」扩展点；S10 有。
- 一步步真的做了事（开通、扣款、发货），失败要倒着撤销：用 S08 可逆步骤梯。S11 的校验阶段不做任何真事。
- 新建一个对象，先建好再发布：用 S15 两段式生命周期。S11 针对「改已经生效的状态」。
- 只是逐字段校验入参（类型、范围、必填）：用 S28 声明式字段表。S11 的校验是对整个新状态的整体检查，两者常组合：先字段级，再整体。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **开始**：取得写权，拿到一份副本，之后业务只在副本上改，生效中的状态不被碰。DRM 在第一次触及某个对象时才复制它，复制前自动加锁（`drivers/gpu/drm/drm_atomic.c:382` 的 `atomic_duplicate_state`，之前 `:378` 先 `drm_modeset_lock`；并要求持有加锁上下文且校验尚未完成，`:371-372` 的 `drm_WARN_ON`）。块设备队列限制拿锁后按值返回一份快照（`include/linux/blkdev.h:1075-1086` 的 `queue_limits_start_update`）。凭证、setns、ethtool 同理（`kernel/cred.c:179` 的 `prepare_creds`、`kernel/nsproxy.c:348` 的 `prepare_nsset`、`net/ethtool/netlink.c:910` 的 `kmemdup`）。
2. **整体校验**：对整个新状态做无副作用的检查，失败就返回错误并丢弃副本（`drivers/gpu/drm/drm_atomic.c:1647-1740` 的 `drm_atomic_check_only`；`block/blk-settings.c:565` 的 `blk_validate_limits`；`net/netfilter/nf_tables_api.c:10827` 的 `nf_tables_validate`，失败返回 `-EAGAIN`）。
3. **只校验模式**：用户只要结果时，流程到第 2 步就返回（`drivers/gpu/drm/drm_atomic_uapi.c:1713-1714`，`DRM_MODE_ATOMIC_TEST_ONLY` 分支只调 `drm_atomic_check_only`）。
4. **提交预备**：最后一批仍可失败、可回头的准备工作，例如分配内存、固定资源。DRM 在 `drivers/gpu/drm/drm_atomic_helper.c:2262-2276`（`drm_atomic_helper_setup_commit`、`drm_atomic_helper_prepare_planes`、`drm_atomic_helper_wait_for_fences`，各自失败即返回或跳 `err`），nf_tables 失败时调 `nf_tables_commit_chain_prepare_cancel`（`net/netfilter/nf_tables_api.c:10838-10857`）。
5. **提交点**：此后不得失败。DRM 注释「这是不可回头的点」（`drivers/gpu/drm/drm_atomic_helper.c:2279-2282`，原文 `point of no return`，其后紧接的 `drm_atomic_helper_swap_state` 返回值仍被检查，见第 8 节）；nf_tables 注释「此后不得失败」（`net/netfilter/nf_tables_api.c:10868`，原文 `Cannot fail after this point`）。
6. **切换**：在一个点上把副本变成生效（`kernel/cred.c:415-416` 的指针发布；`net/netfilter/nf_tables_api.c:10880` 的代际位翻转（`gencursor = nft_gencursor_next(net)`）；`net/ethtool/netlink.c:925` 的 `swap`）。
7. **提交后**：通知、审计只在这里发（`net/netfilter/nf_tables_api.c:11082-11084` 的 `nft_commit_notify`、`nf_tables_commit_audit_log`；`net/ethtool/netlink.c:928` 的 `ethnl_notify`；`kernel/cred.c:427-433` 的 `proc_id_connector`）。旧状态等读者离开后才释放（`drivers/md/dm-ioctl.c:1233-1238` 的 `dm_table_destroy(old_map)`；`net/netfilter/nf_tables_api.c:10603-10611` 的 `nf_tables_commit_release`）。
8. **放弃**：只丢弃副本，不需要任何「取消」调用（`kernel/cred.c:448` 的 `abort_creds`；`kernel/nsproxy.c:332` 的 `put_nsset`；`include/linux/blkdev.h:1106` 的 `queue_limits_cancel_update`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 复制 | 给定当前状态，返回一份可改的副本 | 是 | 无缺省 | 开始时，持写权。DRM 里是 `atomic_duplicate_state`，不子类化时填 helper 默认实现（笔记 11.1 引 `drivers/gpu/drm/tiny/appletbdrm.c:600-607`，未复核） |
| 修改 | 业务代码在副本上写入新值 | 是 | — | 开始之后、校验之前；只能碰副本 |
| 校验 | 对整个新状态检查，返回通过或错误 | 是 | 无缺省 | 校验阶段；不得有外部可见的效果；可被只校验模式单独调用 |
| 提交后通知 | 变更已生效后的通知与审计 | 否 | 不通知 | 提交点之后；不得失败，也不得影响已生效的结果 |
| 销毁 | 释放副本或旧状态 | 是 | helper 默认（DRM） | 放弃时，或旧状态可回收时 |

### 设计旋钮
1. **副本的粒度**：整体复制（凭证整份复制；ethtool 的 `cfg` 整份 `kmemdup`，`net/ethtool/netlink.c:910`）；只复制被改到的对象（DRM 按需复制，`drivers/gpu/drm/drm_atomic.c:382,568,1006,1309`）；不复制、原地改但给新对象打「下一代才可见」的标记（nf_tables 用 `nft_genmask_next` 给新对象打标，`net/netfilter/nf_tables_api.c:843`；放弃时 `__nf_tables_abort` 靠 `list_for_each_entry_safe_reverse` 逆序处理、用 `nft_use_dec_restore` 回退计数，不是丢弃副本，`net/netfilter/nf_tables_api.c:11176,11225`）；一组临时的命名空间集合（setns，`kernel/nsproxy.c:348-380`）。
2. **有没有只校验模式**：DRM 有（`TEST_ONLY`）。块设备队列限制没有独立入口，校验在提交函数内部，失败时也会放锁（`block/blk-settings.c:558-584`）；校验函数 `blk_validate_limits` 另外导出（`:528`）。
3. **提交能否失败、允许什么错误**：DRM 的 commit 只允许 `-EBUSY/-ENOMEM/-ENOSPC/-EIO/-EINTR/-EAGAIN/-ERESTARTSYS`，明确不许 `-EINVAL` 与 `-EDEADLK`（`include/drm/drm_mode_config.h:240-266`）；凭证提交永远返回 0（`kernel/cred.c:368-437` 的 `commit_creds`，唯一的 `return 0` 在 `:437`；前提用 `BUG_ON` 检查，`:376-377`）；块设备队列限制的提交会因校验失败而返回错误（`block/blk-settings.c:565-567` 的 `blk_validate_limits`、`goto out_unlock`）。
4. **读者怎样看到切换**：指针发布（凭证，`rcu_assign_pointer`）；代际位翻转，数据面每次读一次代际位（nf_tables，`net/netfilter/nf_tables_core.c:259` 的 `genbit`）；先让设备静默再换表（dm，`drivers/md/dm.c:2867` 的 `dm_suspended_md`，未挂起则不换表）；靠锁把读者挡在外面（ethtool 持 rtnl 与设备锁）。
5. **旧状态何时释放**：等读者离开后异步释放（nf_tables 走工作队列，`net/netfilter/nf_tables_api.c:10603-10611` 的 `nf_tables_commit_release`，其中 `schedule_work` 在 `:10632`；dm 在 RCU 同步之后销毁旧表，`drivers/md/dm-ioctl.c:1233-1238` 的 `dm_table_destroy`）；引用计数归零后释放（凭证，`kernel/cred.c:436` 的 `put_cred_many`）；立即释放（ethtool，持 rtnl 与设备锁，`net/ethtool/netlink.c:934` 的 `kfree`）。
6. **并发冲突怎么处理**：提交时比对基线版本，不一致就整批重放（nf_tables 的 `valid_genid` 必填，`net/netfilter/nfnetlink.c:411,423`；`-EAGAIN` 重放，`net/netfilter/nfnetlink.c:576-579`）；或回退锁后整体重来（DRM 的 `-EDEADLK`，`drivers/gpu/drm/drm_atomic_uapi.c:1724-1728`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X06-prepare-then-commit.md](https://github.com/amwtke/x-shape/blob/master/formal/X06-prepare-then-commit.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 草稿在校验通过前不能被外部读到 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 校验阶段不得产生外部可见的效果 | 文档：「会失败的提交里不允许有硬件改动」（`Documentation/gpu/drm-kms.rst:239-241`）；`atomic_check` 不许改动状态跟踪结构之外的东西（`include/drm/drm_modeset_helper_vtables.h:1277,1301-1302`，`@atomic_check` 的文档：只许改 `&drm_atomic_state` 跟踪结构） | 仅约定 |
| R2 | 只校验模式与真实提交走同一段校验代码 | `drm_atomic_commit` 先调 `drm_atomic_check_only`（`drivers/gpu/drm/drm_atomic.c:1769`），`TEST_ONLY` 也调它（`drivers/gpu/drm/drm_atomic_uapi.c:1714`） | 结构（同一个函数） |
| R3 | 提交点之后不得失败；提交允许的错误是封闭集合 | `include/drm/drm_mode_config.h:240-266`「此列表是穷尽的」；`net/netfilter/nf_tables_api.c:10868` | kerneldoc 与注释，仅约定。凭证提交的函数体里没有任何失败返回（`kernel/cred.c:368-437`） |
| R4 | 对读者是一步切换：要么全旧，要么全新 | 数据面读一次代际位（`net/netfilter/nf_tables_core.c:259` 的 `genbit`）；凭证用 `rcu_assign_pointer`（`kernel/cred.c:415-416`） | 凭证：类型标注 `__rcu`（`include/linux/sched.h:1149,1152` 的 `real_cred`、`cred`，sparse 检查）；nf_tables：仅约定 |
| R5 | 通知等不可逆副作用只在提交之后发 | `net/netfilter/nf_tables_api.c:11082-11084`；`net/ethtool/netlink.c:926-928`：没有变化时不通知 | 仅约定 |
| R6 | 放弃只丢弃副本；成功路径与放弃路径都必须到达销毁点 | `abort_creds`（`kernel/cred.c:448`）；`DEFINE_CLASS(prepare_creds, ...)` 离开作用域自动 `put_cred`（`include/linux/cred.h:282-285`）；`WARN_ON(dev->cfg != dev->cfg_pending)`（`net/core/dev.c:12197`） | 编译期（作用域守卫）加运行期 `WARN_ON` |
| R7 | 校验完成后不得再往事务里加对象 | `drm_WARN_ON(state->dev, state->checked)`（`drivers/gpu/drm/drm_atomic.c:371-372`） | 运行期 `WARN` |
| R8 | 旧状态等读者离开后才释放 | `drivers/md/dm-ioctl.c:1233-1238`；`net/netfilter/nf_tables_api.c:10603-10611` | RCU 与引用计数 |
| R9 | 提交前再校验一遍，不信任之前的预览结果 | `drm_atomic_commit`（`drivers/gpu/drm/drm_atomic.c:1760`）在 `atomic_commit` 之前重新调 `drm_atomic_check_only`（`drivers/gpu/drm/drm_atomic.c:1769`）；nf_tables 提交时先 `nf_tables_validate`（`net/netfilter/nf_tables_api.c:10827`） | 结构 |
| R10 | 提交时带基线版本，版本变了就拒绝或整批重放 | `ss->valid_genid` 必填，缺则以 `-EOPNOTSUPP` 拒绝整个批处理（`net/netfilter/nfnetlink.c:411`），不匹配就以 `-ERESTART` 丢弃（`:423`） | 引擎控制流 |
| R11 | 校验函数拿不到写接口：校验只读 | 内核里没有，DRM 的 `atomic_check` 拿到的是可写的 state | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S11-validate-then-commit.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S11-validate-then-commit.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| DRM atomic | `drivers/gpu/drm/drm_atomic.c:1647`（`drm_atomic_check_only`）、`:1760`（`drm_atomic_commit`）；`drivers/gpu/drm/drm_atomic_helper.c:2245`（默认 commit）、`:1983-2000`（提交尾部阶段） | 各对象的 `atomic_duplicate_state`、`atomic_destroy_state`、`atomic_check`、`atomic_commit_tail` | `.atomic_duplicate_state =` 共 263 个文件 345 处（`rg` 复核，笔记为 265/349） | 有只校验模式；提交错误集封闭；私有对象也能进同一事务（`drivers/gpu/drm/drm_atomic.c:931,1006`） |
| 块设备队列限制 | `block/blk-settings.c:558`（commit）、`include/linux/blkdev.h:1075`（start） | 调用方在快照上改字段 | `rg -l` 在内核源码根下，`*.c` 中出现 `queue_limits_commit_update` 精确名的文件 14 个（含 `_frozen` 变体共 19 个），出现 `queue_limits_start_update` 的 .c 文件 19 个（含头文件 20 个） | 校验在提交内部，无只校验入口 |
| 进程凭证 | `kernel/cred.c:179,368,448` | 调用方在 `prepare_creds` 返回的副本上改字段 | `commit_creds` 20 个文件，`prepare_creds` 25 个，`abort_creds` 15 个（`rg` 复核） | 提交永不失败；指针发布后才通知 |
| nf_tables | `net/netfilter/nf_tables_api.c:10779`（commit）、`:11161`（abort）；`net/netfilter/nfnetlink.c:562-604` | 各消息的 `.call`、表达式的 `activate/deactivate` | 完整实现仅此一处 | 原地改加代际位，不是真副本；提交前整体校验，失败整批重放 |
| ethtool 配置 | `net/ethtool/netlink.c:910-936` | 各配置项的 `ops->set` | 笔记计数 16 个文件，未复核 | 副本只覆盖 `netdev_config` 的少数字段（笔记） |
| setns | `kernel/nsproxy.c:563-600`（`SYSCALL_DEFINE2(setns)`） | 各命名空间的 `install` 回调 | 单一调用点 | 准备、校验、提交三步；放弃只 `put_nsset` |
| dm 换表 | `drivers/md/dm.c:2857`（`dm_swap_table`）、`drivers/md/dm-ioctl.c:1206` | 目标类型的 `ctr`/`dtr` 等 | 单一实现 | 先静默再换表（`drivers/md/dm.c:2867` 的 `dm_suspended_md`）；换表返回错误则销毁新表（`drivers/md/dm-ioctl.c:1206-1210` 的 `IS_ERR(old_map)`、`dm_table_destroy(new_map)`） |

边界：环形缓冲的 reserve、submit、discard（`kernel/bpf/ringbuf.c:559-585,587,600`）是在共享环上占坑，discard 只是置标志位让消费者跳过，不是丢弃副本；对象创建的 alloc、commit、abort（`drivers/iommu/iommufd/main.c:102-131`、`drivers/infiniband/core/rdma_core.c:651,705`）归 S15；`mmap_prepare`（`mm/vma.c:2638` 的 `call_mmap_prepare`）的描述符是副本，但 `__mmap_complete`（`:2768`）之后 `call_action_complete` 仍可能返回错误（`:2771`）；RCU 的复制、更新、发布（`include/linux/rcupdate.h:570`）是读者侧机制，被凭证和 dm 用来实现切换，不单独计数。

### 最小真实示例
`drivers/gpu/drm/drm_atomic_uapi.c:1713-1719`：
```c
	if (arg->flags & DRM_MODE_ATOMIC_TEST_ONLY) {
		ret = drm_atomic_check_only(state);
	} else if (arg->flags & DRM_MODE_ATOMIC_NONBLOCK) {
		ret = drm_atomic_nonblocking_commit(state);
	} else {
		ret = drm_atomic_commit(state);
	}
```
第 1713 行的标志位决定只校验；另两个分支内部都会先调同一个 `drm_atomic_check_only`（R2、R9）。业务代码在这里没有任何分支可写。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一份会整体变更的状态（价格表、订单、配置集） | 一个不可变的 `ChangeSetDef` 加一个可复制的状态类型 |
| 「草稿」 | 引擎复制出来的副本，业务只在副本上改 |
| 一条业务校验规则（毛利不得低于底价、总额不得超限） | 一个 `Validator` 函数，一条规则一个，名字落在枚举上 |
| 「预览影响」 | 引擎的 `preview()`，只跑校验，返回违规清单和差异 |
| 「提交 / 发布 / 生效」 | 引擎的 `commit()`，内部再校验、比对版本、一步切换 |
| 「生效后通知下游」 | `onCommitted` 扩展点，只在切换之后调用 |
| 「基于第几版修改」 | 状态上的版本号，开始时记下，提交时比对 |

### 落地草图
示意，不是定稿 API。
```java
enum PriceRule { NO_NEGATIVE, MARGIN_ABOVE_FLOOR, DISCOUNT_WITHIN_CAP }

ChangeSetDef<PriceBook> def = ChangeSetDef.<PriceBook>builder("price-batch")
    .copier(PriceBook::copy)                                   // 复制扩展点
    .rule(PriceRule.NO_NEGATIVE,        (book, v) -> checkNonNegative(book, v))
    .rule(PriceRule.MARGIN_ABOVE_FLOOR, (book, v) -> checkMargin(book, v))   // 只读、无副作用
    .rule(PriceRule.DISCOUNT_WITHIN_CAP,(book, v) -> checkDiscount(book, v))
    .onCommitted(ctx -> events.publish(new PricesChanged(ctx.diff())))      // 切换之后才调
    .build();          // 无 copier、无规则、规则名重复，在这里抛 DefinitionException

ChangeSet<PriceBook> cs = engine.begin(def, store);   // 记下基线版本，拿到副本
cs.draft().set(sku, newPrice);                        // 只改副本
Preview p = cs.preview();                             // 只校验，用同一组规则
CommitResult r = cs.commit();                         // 再校验、比对版本、一步切换；失败只丢副本
// r.status(): COMMITTED / REJECTED(违规清单) / STALE(基线版本已变，需基于新版本重来)
```

### 定义构建期应检查的规则
- 必须有复制函数和至少一条校验规则（R1 的前提）。
- 规则函数的类型只读：参数是状态的只读视图，不带写方法（R11）。
- 状态类型必须带版本字段，没有就不能 `build()`（R10）。
- `preview()` 与 `commit()` 必须由同一份规则集合驱动，定义里不允许给两者分别配规则（R2）。

### 典型场景
- 批量调价：几百个商品的新价格作为一个变更集，预览能看到毛利违规清单，提交后统一生效，下游价格缓存在提交之后才收到通知。
- 订单改单：原单复制成草稿，改商品或数量，整体重新校验库存、优惠、额度；通过才替换原单，不通过原单不动。
- 配置发布：先预览影响面，发布时基线版本已被改过就返回过期，不覆盖。

## 6. 与其它构形的关系
**与三个已有仓库**：仓库作者的原则「不可回滚的副作用放到提交之后」就是 R5 的一般形式。statemachine 的 Guard 是单点校验，没有副本与切换；pipeliner 的版本化写与 R10 同源（笔记 z00 6.1，未复核）。MyLuncher 的责任链可以把「校验」排成一串，但没有副本与切换。

**与 S10 的区别（最容易混淆）**：
| | S11 校验后原子提交 | S10 三段式协商 |
|---|---|---|
| 面对谁 | 一个所有者的一份状态 | 多个互相独立的参与方 |
| 失败后要做什么 | 丢弃副本，没有任何东西要还 | 对已同意的各方调「取消」 |
| 有没有「取消」扩展点 | 没有 | 有 |
| 提交形态 | 一个点上整体切换 | 逐个调「做」 |
| 判别问题 | 拒绝时是否只丢一个副本？是就是 S11 | 拒绝时别人手里有没有东西要还？有就是 S10 |
DRM 的文档明确写了为什么不采用「先试着提交、失败再回滚」：回滚散落各处的数据结构很难做对（`Documentation/gpu/drm-kms.rst:245-248`）。如果业务里的「预览」需要真的占住别的系统的资源，它就已经不是 S11 了，应改用 S10。两者可以串用：每个参与方内部用 S11，对外再协商。

**其它构形**：
- S13 乐观重试环：`STALE` 与 nf_tables 的 `-EAGAIN` 整批重放配合，引擎把整个单元重做。
- S16 关闸排空：dm 换表前必须先挂起设备（`drivers/md/dm.c:2867`），挂起是 S16，换表是 S11。提交后通知由 S19 承接。
- S08 可逆步骤梯：nf_tables 的放弃是逆序撤销，更接近 S08，不是严格的 S11；见第 8 节。
- [S56 代次隔离](S56-generation-fencing.md)：R10 的「按基线版本提交，对不上就拒」管的是没换负责人、这一轮也没作废，只是手里的版本旧了；换了负责人，或者撤回重提、改期让上一轮整个作废的，用 S56。

## 7. 给 coding agent 的约束
**选型判据**
- 业务文档出现「一批一起生效」「先预览再提交」「改单整体校验」，且状态属于单一所有者：选 S11。

**硬规则**（每条可写成检查）
1. 业务代码只能改引擎给的副本，不得直接改生效中的状态（R1、R6）。
2. 校验规则不得写库、发消息、调外部接口，参数是只读视图（R1、R11）。
3. `preview()` 与 `commit()` 用同一组规则；`commit()` 必须再校验一遍，不得采信预览结果（R2、R9）。
4. 通知、审计、缓存失效只能写在 `onCommitted` 里，不得写在校验或修改里（R5）。
5. 提交点之后不得抛出业务异常；提交阶段的错误只允许基础设施级的封闭几种（R3）。
6. 提交必须带基线版本，版本变了返回 `STALE`，不得覆盖（R10）。
7. 放弃路径不得调用任何补偿函数；需要补偿说明选错了构形，改用 S10 或 S08（R6）。

**验收办法**
- 校验失败的用例：断言生效状态逐字段与变更前相同，没有任何通知发出，没有调用任何外部接口。
- `preview()` 之后调用 `commit()`：断言规则被重新执行；在两者之间改动基线，断言 `commit()` 返回 `STALE`。
- 提交时让 `onCommitted` 抛异常：断言新状态已生效、异常被登记而不是回滚。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
**与主 agent 归纳不一致，以源码为准**：
1. 「提交不得失败」不够准确：DRM 的 `drm_atomic_helper_commit` 在「不可回头的点」之前还有 `setup_commit`、`prepare_planes`、`wait_for_fences`，之后的 `swap_state` 返回值也被检查（`drivers/gpu/drm/drm_atomic_helper.c:2268-2286`：`drm_atomic_helper_prepare_planes` 在 `:2268`，`drm_atomic_helper_swap_state` 的返回值在 `:2284-2286` 被检查；它失败的来源是 `stall` 时的 `wait_for_completion_interruptible`，`drivers/gpu/drm/drm_atomic_helper.c:3285-3287`，发生在任何状态交换之前）。准确说法是：提交点之后不失败，整个提交函数只能返回封闭的错误集（`include/drm/drm_mode_config.h:240-266`）。
2. nf_tables 不是「在副本上改」：它原地改并给新对象打「下一代才可见」的标记，放弃时逆序摘除、回退计数（`net/netfilter/nf_tables_api.c:11161` 的 `__nf_tables_abort`，逆序遍历 `list_for_each_entry_safe_reverse` 在 `:11176`，计数回退 `nft_use_dec_restore` 在 `:11225`），所以放弃并非只丢副本。只有规则的数据面块是真正的下一代副本。本卡把它列为旋钮 1 的一个取值，不作为 S11 的典型。
3. 块设备队列限制没有只校验入口，校验与提交在同一函数内，失败时也放锁（`block/blk-settings.c:558-584` 的 `queue_limits_commit_update`，`:565-567` 校验失败 `goto out_unlock`）。
4. 凭证的切换是两次分开的指针发布（`kernel/cred.c:415-416`），「全旧或全新」只对单个指针成立，未核实读者同时读两者时的行为。
5. 21.8、09.10、05.11、06.4 按第 4 节「边界」处理，没有计入独立子系统；09.5（BPF 校验器）是「验证后才挂载」，没有副本与切换，没有引用。

**证据偏弱**：
- 7 个子系统里真正「副本 + 只校验 + 切换」三者齐全的只有 DRM；其余各缺一部分，所以证据按「各取一半」拼出，固定流程第 4 步（提交预备）只在 DRM 与 nf_tables 里有。
- 「只校验模式」只有 DRM 一个实例；业务里的「预览」是迁移新增的推广。
- R11（校验只读）、R10 的业务版本令牌没有内核对应物或只有 nf_tables 一例。

**独立核对（2026-12-14）**：引用共 127 条（含本记录自身引用）；改写为完整路径 62 条；行号修正 2 条（`nf_tables_core.c` 258 改 259；`mm/vma.c` 的 `__mmap_complete` 改 2768）；说法按源码改写 4 条（nf_tables 放弃路径不再说 `genmask` 在 abort 里而是 `nft_genmask_next` 加 `list_for_each_entry_safe_reverse` 与 `nft_use_dec_restore`；`mmap_prepare` 只保留 `call_action_complete` 的后置失败；R4「类型标注」限定为凭证的 `__rcu`、nf_tables 为仅约定；DRM 提交点说明补上 `swap_state` 仍可经 `wait_for_completion_interruptible` 失败）；删除证据 1 条（原引 `mmap_prepare` 一节的第 2759 行，它在 `__mmap_complete` 之前，不支持「提交之后仍可能失败」）；补标识符约 25 条；计数抽查 6 个、修正 1 个（`queue_limits_commit_update` 精确名 14 个 .c 文件，含 `_frozen` 变体 19 个；其余 `.atomic_duplicate_state =` 266 文件 350 处、`queue_limits_start_update` 19/20、`commit_creds` 20、`prepare_creds` 25、`abort_creds` 15 均在 5% 内）。DRM 两点已亲自核实：只校验模式在 `drivers/gpu/drm/drm_atomic_uapi.c:1713-1714`；「提交点之后不失败」只是 `drivers/gpu/drm/drm_atomic_helper.c:2279-2282` 的注释（`point of no return`）；其后的 `drm_atomic_helper_swap_state` 在 `stall` 时经 `wait_for_completion_interruptible` 仍可返回错误（`drivers/gpu/drm/drm_atomic_helper.c:3285-3287`）；函数级保证是 `atomic_commit` 钩子文档里的封闭错误集（`include/drm/drm_mode_config.h:240-266`，`This list is exhaustive`）。未能核实：`appletbdrm.c` 的笔记引用只核对了行内容；ethtool「16 个文件」计数未重跑。
- **2026-12-28 查重回写**：第 6 节加一条指向 [S56 代次隔离](S56-generation-fencing.md)，写明两张卡的分界。别的没有动。
