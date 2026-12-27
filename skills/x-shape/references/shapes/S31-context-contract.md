<!-- 由 tools/build_skill.py 从 shapes/S31-context-contract.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S31-context-contract.md -->

# S31 上下文契约（Context Contract）

> **一句话**：扩展点在什么上下文被调用、在那里能做什么（持什么锁、能不能阻塞、处于哪个事务或阶段、调用方必须先具备什么），是接口的一部分；上下文由引擎建立，扩展点不自己建立，并且这份声明要能分层地被机器检查。
> **属于**：[X14 上下文契约](X14-context-contract.md)｜**填补的空白**：权限钩子（前置条件一类）｜**证据**：6 个独立子系统（VFS、网络设备与无线、内存分配、锁与 RCU、通知链、Rust 抽象），置信度 高（构形成立；但全树没有一处把四层表达同时用满，第 3 节逐层说明规模）
> **来源笔记**：z02 02.15、z02「3. locking.rst 的回调上下文契约表」；z03 03.9；z05 05.3、z05「3. memory-allocation.rst 的决策规则」；z16 16.1、16.2、16.11；z15 15.2、15.10、z15「文档即契约（kernel-doc）」；z06 06.5、z06 特别问题 1、2；z07 7.4；z21 21.5、21.6；z17 17.3、17.5、17.12、z17「Q1 对照表」

## 1. 什么时候用
- 业务文档写「这一步必须在事务内执行」「必须在同一个数据库事务里」，而且写这一步的人是插件或各模块的作者，不是引擎作者。
- 业务文档写「审批通过后才能调用」「已确认的订单才能发货」，这是对扩展点的调用前提，不是对某次事件的放行判断。
- 业务文档写「必须先持有订单锁」「同一订单同一时刻只有一个处理者」，并要求不能阻塞的步骤（如在锁内、在回调里）不许调用慢操作。
- 业务文档写「必须已确定租户」「所有数据访问必须带租户」，缺了租户上下文的调用应当在开发期就被发现。
- 业务文档写「在回调里不要做远程调用」「这个钩子在批处理线程里执行，别碰页面会话」这类「你在哪里被调用、可以做什么」的限制。
- 不适用：「参数不能为空」「金额必须大于零」这类管**传进来的值**的约定不算 S31，S31 只管**在什么场合调用**（事务、锁、线程、租户、阶段）；管值的由方法自己检查参数，成批的字段用 S28。对一次事件做放行或拒绝（风控、合规），用 S22；每个对外操作的权限与前置列在一张操作表里，用 S24（S24 的前置条件列是本构形的一种落点，本卡讲前置条件如何被声明、传递与检查）；只是资源成对释放，用 S09；对象的上下线阶段，用 S15。
- **与 S22 的区别（最易混淆）**：S22 回答「这一次事件放不放行」，是运行期的裁决，裁决结果是数据（放行、拒绝、改写）。S31 回答「调用这个扩展点之前什么必须已经成立」，是调用的前提，不满足就是调用方的错误，不是业务上的拒绝。判别问题：违反时是「业务上说不行」还是「代码写错了」。前者是 S22，后者是 S31。详见第 6 节。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎在调用扩展点之前建立上下文：取锁、开事务、进入某阶段、加载租户或订单。扩展点拿到的永远是已满足前置的对象（`net/wireless/nl80211.c:18046` `nl80211_pre_doit` 按标志位统一取对象和加锁；`:19172-19173` 的 `.pre_doit`、`.post_doit` 挂到 family 上）。
2. 引擎或包装层在调用扩展点前，对上下文做运行期断言（`net/mac80211/driver-ops.c:134-167` `drv_sta_state`：`:142-143` 的 `might_sleep()`、`lockdep_assert_wiphy`，`:146` 的 `check_sdata_in_driver`，然后 `:151` 才调驱动回调 `local->ops->sta_state`）。
3. 引擎调用扩展点。扩展点只在声明的上下文里运行，不得升级上下文（不得自己取更大的锁、不得自己开事务）。
4. 引擎收尾：统一释放前置阶段建立的上下文（`nl80211_post_doit`，`net/wireless/nl80211.c:18148`，挂接见 `:19173`）。
5. 契约本身有一份机器可读的声明，随扩展点一起维护：契约表、注解或类型参数。引擎、构建和测试按这份声明检查。

### 业务这边：要填的扩展点
本构形的扩展点是「契约声明」，附在其它构形的扩展点上，不是独立的回调。
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 上下文种类 | 扩展点在哪种上下文被调用（事务内、事务外、批处理线程等） | 是 | 不可缺；缺则 build 期失败 | 登记期声明，调用前由引擎建立 |
| 可否阻塞 | 扩展点里能不能做慢操作、远程调用 | 是 | 缺省按「不可阻塞」收紧 | 调用期由包装层断言 |
| 前置条件 | 调用前必须已成立的事实（已审批、已定租户、已持订单锁） | 否 | 无前置 | 引擎在调用前满足或检查 |
| 持有的资源 | 调用时引擎已替扩展点持有什么（锁、事务、租户） | 否 | 无 | 引擎建立，扩展点只读 |
| 例外声明 | 扩展点自己取锁、自己开事务时必须显式写明 | 否 | 不允许 | 登记期声明（对应 `NL80211_FLAG_NO_WIPHY_MTX`，`net/wireless/nl80211.c:17958-17971` 的标志定义，选择子见 `:17974-18032`） |

### 设计旋钮
1. **契约放在哪一层**：文档表（`Documentation/filesystems/locking.rst`）、运行期断言（`might_sleep`、`lockdep_assert_held`）、静态注解（sparse、Clang 的上下文分析）、类型（Rust 的 `Device<Core>`）。层越靠后越强、越难绕过，成本也越高（第 3 节）。
2. **上下文怎么传**：隐含在作用域里（内存分配的 `memalloc_nofs_save` 与 `memalloc_nofs_restore` 把上下文下沉到任务状态，`include/linux/sched/mm.h:387,400`），还是作为凭证显式传参（Rust 的 `&Device<Bound>`，`rust/kernel/irq/request.rs:39`）。显式传参能在编译期拒绝；隐含的省参数，但靠成对调用保证。
3. **全表统一还是逐扩展点不同**：网络设备默认一个上下文（RTNL），驱动用一个布尔值换成实例锁（`include/linux/netdevice.h:2526` 的 `request_ops_lock`，`drivers/net/dummy.c:108` 的 `dev->request_ops_lock = true`）；VFS 则每个扩展点一行、各不相同（`Documentation/filesystems/locking.rst` 的表）。业务版：扩展点多、上下文种类少时全表统一，每个扩展点单独声明留给少数例外。
4. **前置由引擎满足还是由包装层断言**：nl80211 在入口统一满足，`rdev_*` 包装里没有任何 `lockdep_assert`（`rg -c lockdep_assert net/wireless/rdev-ops.h` 为 0）；mac80211 在每个 `drv_*` 里自己断言。本构形优先取前者，后者作为纵深防御。
5. **新检查全量启用还是按目录逐步启用**：Clang 上下文分析是 opt-in，按目录或按文件启用（第 4 节）；`PROVE_RCU_LIST` 默认关闭，等所有使用者迁移完才去掉（`kernel/rcu/Kconfig.debug:11-19`）。业务版：新检查对新模块强制，对旧模块按名单豁免并逐步缩小。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X14-context-contract.md](https://github.com/amwtke/x-shape/blob/master/formal/X14-context-contract.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 加了运行期检查不等于「场合维护」本身是对的，两件事要分开验收 | 补充说明 |
| 拿锁顺序是否一致，也该有一张启动时就能静态核对的表 | 补充说明 |

## 3. 唯一写法规则
按四层表达组织。每层先列「能查什么、查不了什么」，再列规则。

**层 1：文档（契约表与 `Context:` 段）。** 能查：让人一眼看到契约。查不了：不被任何工具与代码核对。规模：`locking.rst` 给了约 8 类 ops 表的契约表（笔记计数，未复核）；全树含 `Context:` 子串的 .c/.h 文件 360 个（本卡复跑 `rg -c`）；kernel-doc 解析器只把 Context 当命名段落，没有「缺 Context 就告警」的代码（笔记结论，未复核）。

**层 2：运行期断言。** 能查：当前是否真处在声明的上下文。查不了：没有跑到的路径；只在调试内核上开启（`CONFIG_PROVE_LOCKING`、`CONFIG_DEBUG_ATOMIC_SLEEP`），生产内核不查。

**层 3：静态标注。** 能查：编译期发现未持锁访问字段、调用方未满足前置。查不了：控制流复杂的条件获取；需要 Clang 22.1 以上，GCC 构建下全部退化为空。

**层 4：类型凭证。** 能查：缺凭证的调用根本写不出来。查不了：凭证被保存后过期（保存就丢掉上下文证明）；只有 Rust 抽象里有，C 里没有。

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| C1 | 每个扩展点在契约表里有一行，列出被持有的锁、能否阻塞等 | `Documentation/filesystems/locking.rst` 的 `inode_operations` 表（行 59-135 一带：`lookup: shared`、`create: exclusive`，表头「all may block」）；`dentry_operations` 表有 `may block`、`rcu-walk` 列（行 15-57 一带） | 仅约定。已漂移：见第 8 节与本卡核实的不一致处 |
| C2 | 包装层在调用扩展点前断言上下文，扩展点自己不断言 | `drv_sta_state` 先 `might_sleep()`、`lockdep_assert_wiphy` 再调驱动（`net/mac80211/driver-ops.c:134-167`）；`driver-ops.c` 里 `might_sleep` 20 处（本卡复跑 `grep -c`） | 运行期（lockdep、`CONFIG_DEBUG_ATOMIC_SLEEP`）；「所有调用必须走包装」无机器检查，仅约定 |
| C3 | 上下文由引擎建立，扩展点不自己建立 | `nl80211_pre_doit` 取对象加锁，`nl80211_post_doit` 释放（`net/wireless/nl80211.c:18046`、`:18148`）；ethtool 在核心里 `rtnl_lock(); netdev_lock_ops(dev)`（`net/ethtool/netlink.c:527-533`，在 `ethnl_default_doit`，本次已复核） | 结构上：扩展点拿不到未满足前置的对象；「扩展点不得自己加锁」仅约定。例外必须显式声明（`NO_WIPHY_MTX`） |
| C4 | 扩展点不得升级上下文：在不可阻塞的上下文里不得调用可阻塞的操作 | `might_sleep()` 放在每个可睡眠原语入口（`include/linux/kernel.h:90-91`）；检测读 `preempt_count()` 等，违例报 `BUG: sleeping function called from invalid context`（`kernel/sched/core.c:8842` 起的 `__might_resched`，报错在 `:8865`） | 运行期，仅调试内核；`CONFIG_DEBUG_ATOMIC_SLEEP` 关闭时 `might_sleep()` 退化为 `might_resched()`（`include/linux/kernel.h:133`） |
| C5 | 作用域式修饰成对出现，`save` 的返回值必须交给 `restore` | `memalloc_nofs_save`、`memalloc_nofs_restore`（`include/linux/sched/mm.h:387,400`）、`memalloc_noio_save`、`memalloc_noio_restore`（`include/linux/sched/mm.h:357,370`）、`memalloc_noreclaim_save`（`include/linux/sched/mm.h:428`）；分配器入口统一折叠：`current_gfp_context`（`include/linux/sched/mm.h:249-267`，被 `mm/page_alloc.c:4358` 调用） | 仅约定（没有 `DEFINE_CLASS` 封装的配对检查，本卡未找到）。文档要求新代码用作用域接口而不是 `GFP_NOFS`（`Documentation/core-api/memory-allocation.rst:74-79`） |
| C6 | 调用方上下文用一个位掩码显式声明，被调用方只读掩码；选择有决策表 | `GFP_ATOMIC`、`GFP_KERNEL`、`GFP_NOWAIT`、`GFP_NOIO`、`GFP_NOFS`（`include/linux/gfp_types.h:376-381`）；决策规则见 `memory-allocation.rst` | 无掩码则编译失败（参数必填）；选错上下文只在运行期由 `might_sleep` 抓。Rust 的 `KBox::new(x, flags)` 也不在类型层区分（z17 Q1，笔记结论，未复核） |
| C7 | 「调用方必须持有 X」写成断言而不是注释 | tip 树文档要求用 `lockdep_assert_held()` 代替「Caller must hold」注释（`Documentation/process/maintainer-tip.rst:616-620`，`lockdep_assert_held()`）；`lockdep_assert_held(l)` 在启用上下文分析时同时告诉编译器「此后视为持有」（`include/linux/lockdep.h:284` 定义，`:392` 在启用上下文分析时展开为 `__assume_ctx_lock(l)`） | 运行期 + 编译期（Clang 22.1+） |
| C8 | 字段只能在持锁时访问，写成类型属性 | `__guarded_by(...)`（`include/linux/compiler-context-analysis.h:56`）、`__must_hold`（`:269`）、`__must_not_hold`（`:277`）、`__acquires`（`:285`）、`__releases`（`:321`）、`__must_hold_shared`（`:345`）、`__acquires_shared`（`:353`）、`__acquire_ret`（`:402`）、`token_context_lock`（`:242`）、`context_lock_struct`（`:98`）；逃生口 `context_unsafe`（`:201`）、`__context_unsafe`（`:215`） | 编译期（Clang 22.1+，`lib/Kconfig.debug:631-633` 的 `WARN_CONTEXT_ANALYSIS` 依赖 `CLANG_VERSION >= 220100`），默认 y；全树模式 `WARN_CONTEXT_ANALYSIS_ALL` 需 EXPERT 且非 COMPILE_TEST（`:651-654`） |
| C9 | 新检查按目录或文件逐步启用，不是全量 | 4 个整目录 `crypto`、`security/tomoyo`、`mm/kfence`、`kernel/kcsan`（`CONTEXT_ANALYSIS := y`）；6 个文件 `kernel/sched/{core,fair}.o`、`kernel/kcov.o`、`lib/{rhashtable,stackdepot,test_context-analysis}.o`；`scripts/Makefile.lib:110-115` | 构建系统：变量 `CONTEXT_ANALYSIS_<目标>.o` 或 `CONTEXT_ANALYSIS`。`kernel/locking/`、`kernel/rcu/` 未启用 |
| C10 | 通知链按调用上下文分成四种类型，注册与调用只能用同类函数 | `atomic_notifier_call_chain`（`kernel/notifier.c:217`）、`blocking_notifier_call_chain`（`kernel/notifier.c:368`）、`raw_notifier_call_chain`（`kernel/notifier.c:450`）、`srcu_notifier_call_chain`（`kernel/notifier.c:539`）；各有独立的 `atomic_notifier_head` 等链头类型与 `ATOMIC_NOTIFIER_HEAD`、`BLOCKING_NOTIFIER_HEAD`、`SRCU_NOTIFIER_HEAD_STATIC` 宏（`include/linux/notifier.h:115-142`） | 类型（链头类型不同，传错是编译警告或错误）；「选哪种链」没有设计指南，仅约定 |
| C11 | 前置条件在命令表里声明，由框架统一满足，处理函数不得自己满足 | `NL80211_FLAG_*` 经 `INTERNAL_FLAG_SELECTORS` 映射到选择子（`net/wireless/nl80211.c:17958-18035`）；命令行 `.internal_flags = IFLAGS(NL80211_FLAG_NEED_NETDEV \| ...)`（`:18329` 起；`IFLAGS` 定义在 `:18295`） | 选择子之外的组合在链接期失败（`:18294-18295` 的 `__missing_selector()` 只有声明、没有定义，不是编译期）；「处理函数不得自己加锁」仅约定。与 S24 共用 |
| C12 | 类型凭证只有引擎能构造；凭证只能降级，不能提升 | `trait DeviceContext: private::Sealed`（`rust/kernel/device.rs:541`），`Normal/Core/CoreInternal/Bound`（`:550/559/570/588`）；`Core` 只出现在总线回调参数里（`:555-558` 文档）；`Handler::handle(&self, device: &Device<Bound>)`（`rust/kernel/irq/request.rs:39`） | 类型（rustc）；`Sealed` 阻止驱动自造新上下文。`CoreInternal` 驱动拿不到 |
| C13 | 数据放进锁里，借出数据的唯一方式是拿到守卫 | `Lock<T,B>`（`rust/kernel/sync/lock.rs:106`）、`Guard`（`rust/kernel/sync/lock.rs:201`，`#[must_use]`，字段 `_not_send: NotThreadSafe` 在 `:204`）、`LockedBy`（`rust/kernel/sync/locked_by.rs`） | 类型；`LockedBy` 拿错锁实例在运行期 `panic!("mismatched owners")`（`rust/kernel/sync/locked_by.rs:134`） |
| C14 | 状态转换消费旧状态、返回新类型 | `Regulator<Enabled/Disabled>`（`rust/kernel/regulator.rs:48,53`）、`try_into_enabled`（`:304`）、`try_into_disabled`（`:333`）；`VmaNew` 只在 mmap 回调期间存在（`rust/kernel/mm/virt.rs:213`） | 类型；失败时旧状态放进 `Error<State>` 还给调用者 |
| C15 | 契约是声明文档，就必须被检查或从标注生成，否则会漂移 | `Documentation/filesystems/locking.rst` 与 `include/linux/fs.h` 已漂移（第 8 节）；kernel-doc 的 `Context:` 不被检查 | **迁移新增**：业务版契约表是数据，`build()` 时与扩展点签名比对 |
| C16 | 被断言的上下文由引擎提供证明，而不是由扩展点自称 | Rust 的 `Devres::access(&self, dev: &Device<Bound>)`（`rust/kernel/devres.rs:226`）要求出示凭证 | 类型；C 里同类约束只有运行期断言 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S31-context-contract.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S31-context-contract.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| VFS 契约表 | `Documentation/filesystems/locking.rst` | 各 ops 表的扩展点，列：锁、能否阻塞、rcu-walk | `inode_operations` 表 25 行（本卡数，本次复数一致）；文档头要求改接口者必须同步更新（`Documentation/filesystems/locking.rst:3-9`，`update this file`） | `Documentation/filesystems/locking.rst:59-135` |
| 网络设备与无线 | `include/net/netdev_lock.h:28-49`；`net/wireless/nl80211.c:18046` | ops 回调；驱动的 `request_ops_lock` 布尔值 | `request_ops_lock` 命中 5 个 .c 文件（本卡复跑，含 dummy、mlx5 的 3 个、bnge）；`netdev_ops_assert_locked` 与 `netdev_assert_locked` 出现在 18 个文件（原写 17，本次 `rg -l` 在源码根复跑为 18） | `drivers/net/dummy.c:108` |
| 内存分配 | `include/linux/sched/mm.h:249-267`、`mm/page_alloc.c:4358` | 每个分配调用的 gfp 参数；作用域 save/restore | 预置组合 5 个（`include/linux/gfp_types.h:376-381`，另有 `GFP_KERNEL_ACCOUNT`）；作用域接口 4 对（noio、nofs、noreclaim、pin，`include/linux/sched/mm.h:357-471`） | `include/linux/sched/mm.h:387,400` |
| 锁与 RCU | `kernel/sched/core.c:8842`、`include/linux/lockdep.h:284`、`include/linux/rcupdate.h:377,397` | 每个可睡眠原语里的 `might_sleep()`；`lockdep_assert_held`；`RCU_LOCKDEP_WARN` | `RCU_LOCKDEP_WARN(c, s)` 与 `rcu_sleep_check()` 都有关闭时的空实现（`include/linux/rcupdate.h:465-466`）；`PROVE_RCU` 是 `def_bool PROVE_LOCKING`（`kernel/rcu/Kconfig.debug:8-9`） | `kernel/rcu/Kconfig.debug:8-19` |
| 编译器上下文分析 | `include/linux/compiler-context-analysis.h`（436 行） | `__guarded_by`、`__must_hold`、`__acquires`、`__releases` | `__guarded_by(` 38 处、15 个文件（原写 14，本次 `rg -l` 在源码根复跑为 15）；`__must_hold(` 326 处；`__acquires(` 576；`__releases(` 667（本卡复跑 `rg -o`）；4 整目录 + 6 文件启用 | `kernel/kcov.c:58-64` |
| 通知链 | `kernel/notifier.c` | `notifier_block` 与四种链 | 四种链各一个入口，加 robust 变体；6 个调用文件（笔记计数，未复核） | `kernel/notifier.c:217,368,450,539` |
| Rust 抽象 | `rust/kernel/device.rs`、`sync/lock.rs`、`regulator.rs` | `Device<Core/Bound>`、`Guard`、`Regulator<State>` | `Device<Core>`、`Device<Bound>` 出现 104 行、31 个文件（笔记计数，未复核） | `rust/kernel/device.rs:541-588` |

### 最小真实示例
`drv_sta_state` 是包装层断言的真实写法：断言在前，驱动回调在后（`net/mac80211/driver-ops.c:140-153`：`might_sleep()` 在 `:142`，回调 `sta_state` 在 `:151`）。`kernel/kcov.c:58-60` 是字段级标注。

```c
	might_sleep();                                  /* 可否阻塞：层 2 */
	lockdep_assert_wiphy(local->hw.wiphy);          /* 调用方必须已持锁：层 2 */

	sdata = get_bss_sdata(sdata);
	if (!check_sdata_in_driver(sdata))              /* 前置：对象已加入驱动 */
		return -EIO;
	...
	ret = local->ops->sta_state(&local->hw, &sdata->vif, &sta->sta,
				    old_state, new_state);  /* 扩展点：唯一调用点 */
```
```c
	enum kcov_mode		mode __guarded_by(&lock);   /* 字段必须在持 lock 时访问：层 3 */
	unsigned int		size __guarded_by(&lock);
```
前一段前四行由构形决定（断言与前置检查）；回调名由业务决定。后一段整个 `__guarded_by(&lock)` 后缀由构形决定。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「必须在事务内执行」 | 扩展点签名里带 `InTransaction` 凭证参数，只有事务模板能构造它 |
| 「审批通过后才能调用」 | 凭证类型 `ApprovedOrder`，只有审批服务的方法返回它 |
| 「必须先持有订单锁」 | 凭证类型 `OrderLocked`，由引擎加锁后构造，扩展点里不暴露加锁方法 |
| 「必须已确定租户」 | 凭证类型 `TenantScope`，由请求入口构造，数据访问接口以它为必填参数 |
| 「这个钩子里不能做远程调用」 | 扩展点声明里的 `blocking = false`，包装层在测试中打开检测 |
| 「这些步骤的前提清单」 | 一张契约表，每个扩展点一行，`build()` 时与扩展点签名比对 |

### 落地草图
示意，不是定稿 API。凭证类只有引擎所在包能构造；扩展点函数以凭证作参数，所以缺凭证的调用编译不过。与仓库作者的 Context 对象约定衔接：凭证从 Context 里取出，而不是由业务自己拼。

```java
// 凭证：构造器包内可见，业务代码拿不到 new 的入口
public final class InTransaction { InTransaction(TxHandle h) { ... } public TxHandle handle() {...} }
public final class ApprovedOrder { ApprovedOrder(Order o, ApprovalId id) { ... } public Order order() {...} }

public enum ShipPoint { RESERVE_STOCK, CREATE_SHIPMENT }

ContextContract<ShipContext> contract = ContextContract.<ShipContext>builder()
    .point(ShipPoint.RESERVE_STOCK)
        .requires(InTransaction.class)
        .mayBlock(false)                       // 事务内不允许远程调用
    .point(ShipPoint.CREATE_SHIPMENT)
        .requires(InTransaction.class, ApprovedOrder.class)
        .mayBlock(true)
    .build();                                  // 契约表与扩展点签名不符，此处抛出

// 扩展点函数：引擎在调用前建立凭证，并从 ShipContext 里交给扩展点
StockReserver reserver = (ShipContext ctx, InTransaction tx, ApprovedOrder ao) ->
        stock.reserve(tx.handle(), ao.order().lines());
```

### 定义构建期应检查的规则
- 每个扩展点在契约表里有且只有一行；多或缺都在 `build()` 抛出（C1）。
- 扩展点函数签名里的凭证参数集合，等于契约表里该行的 `requires`（C12、C15）。
- 凭证类型的构造器不是公开的：用反射在测试里断言，不进运行时（C12，迁移新增）。
- `mayBlock(false)` 的扩展点不得再声明要求「远程调用」类凭证（C4）。
- 作用域式修饰（如「进入只读模式」）有开必有关：以回调包住作用域，而不是提供两个独立方法（C5）。
- 契约表的扩展点集合与引擎里实际调用点的集合一致（C15，迁移新增）。

### 典型场景
- 发货步骤：「已审批的订单才能创建运单，且必须在库存事务内」。`CREATE_SHIPMENT` 的签名要求 `InTransaction` 与 `ApprovedOrder` 两个凭证，缺任一个编译不过。
- 多租户报表：「所有查询必须带租户」。仓储接口的每个方法以 `TenantScope` 为首个参数，没有该凭证的调用路径无法写出。
- 订单锁内回调：「订单锁内的钩子不许调用外部系统」。契约表对这类扩展点写 `mayBlock(false)`，包装层在测试环境对线程做标记，外部调用客户端检查标记并抛出。

## 6. 与其它构形的关系
- **与 S22（钩子点与裁决栈）**：S22 是对一次事件的裁决，裁决结果（放行、拒绝、改写）是业务数据，被拒绝是正常结果。S31 是调用扩展点的前提，不满足是调用方的缺陷，应当在开发期或构建期暴露，而不是产生一个「拒绝」。两者常一起用：S22 的每个钩子本身有一份 S31 的契约（在哪个事务里、能否阻塞），裁决栈不处理上下文，只处理判断。
- **与 S24（操作定义表）**：S24 的「前置条件」列是 S31 的一种落点：由分发器按行统一满足。S24 说明一行里有哪些列；S31 说明这些前置如何被声明、传递（隐含还是凭证）与检查（四层）。
- **与 S01（接口表）**：S01 规定扩展点有哪些；S31 规定每个扩展点在什么上下文被调用。S01 的包装层（`drv_*`）是 S31 层 2 的落点。
- **与 S09（作用域资源）**：作用域修饰接口（`save/restore`）与 S09 的获取即登记释放同构；区别是 S09 管资源，S31 管上下文标志。
- **与 S20（事件通知链）**：通知链按上下文分四种（C10），是 S31 在链上的应用。
- **与 MyLuncher、statemachine、pipeliner**：MyLuncher 的 `ProcessorContext`、statemachine 的泛型 C、pipeliner 的四种 Context 对象本来就是「引擎建立、扩展点只读」的载体；S31 要求把「扩展点依赖 Context 里的哪些字段已就绪」也写进声明，而不是靠约定。
- **容易混淆**：把 S31 当成「写更多文档」。契约表只是层 1，第 3 节说明靠文档本身一定会漂移；没有层 2 以上的检查，就不算落地。

## 7. 给 coding agent 的约束
- **选型判据**：业务文档里出现「调用前必须已经……」「在……里才能……」「……里不许……」，且违反的后果是代码错误而不是业务拒绝，选 S31。若是对单次请求的放行或拒绝，选 S22。
- **硬规则**（每条可写成检查）：
  1. 每个扩展点在契约表里恰有一行，缺或多则 `build()` 失败。
  2. 扩展点函数的凭证参数与契约行一致；凭证类的构造器非公开。
  3. 扩展点函数里不得自己开事务、取锁、加载租户（grep 检查扩展点实现里对事务模板与锁服务的调用）。
  4. 引擎的包装层是调用扩展点的唯一入口；全仓库对扩展点接口的直接调用只能出现在包装层（grep 检查）。
  5. `mayBlock(false)` 的扩展点里不得出现对远程客户端的调用（测试里用线程标记检测）。
  6. 作用域式修饰以回调形式提供，不提供成对的两个公开方法。
  7. 契约表是数据文件或枚举常量，不写进注释。
- **验收办法**：(a) 构造一个缺契约行的扩展点，`build()` 抛出；(b) 去掉某扩展点的凭证参数，编译失败或契约比对失败；(c) 在 `mayBlock(false)` 扩展点里调用远程客户端，测试失败；(d) 用 ArchUnit 之类的规则测试检查「谁能 new 凭证」（仅限测试，不进运行时）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **本卡核实的文档与代码不一致**：`Documentation/filesystems/locking.rst:76-77` 的 `inode_operations` 原型里仍列 `void (*truncate)(struct inode *)` 和 4 个参数的 `permission(struct mnt_idmap *, struct inode *, int, unsigned int)`；`include/linux/fs.h:2001-2045` 的 `struct inode_operations` 里没有 `truncate`，`permission` 只有 3 个参数（`include/linux/fs.h:2004`）。另有同类漂移：`Documentation/filesystems/locking.rst:474` 的 `iopoll(kiocb, bool spin)` 对 `include/linux/fs.h:1934` 的 `iopoll(kiocb, io_comp_batch *, ...)`；`Documentation/filesystems/locking.rst:481` 的 `flush(struct file *)` 对 `include/linux/fs.h:1942` 的 `flush(struct file *, fl_owner_t)`；`include/linux/fs.h:2038` 有 `set_acl`，`locking.rst` 里 `set_acl` 零命中（缺扩展点）。这四处在独立核对中逐一对照两个文件，全部成立（`truncate` 仅在 `Documentation/filesystems/locking.rst:76`；`permission` 在 `Documentation/filesystems/locking.rst:77` 为 4 个参数、`include/linux/fs.h:2004` 为 3 个；`iopoll` 在 `Documentation/filesystems/locking.rst:474` 为 `(kiocb, bool spin)`、`include/linux/fs.h:1934` 为 `(kiocb, io_comp_batch *, unsigned int flags)`；`flush` 在 `Documentation/filesystems/locking.rst:481` 为 1 个参数、`include/linux/fs.h:1942` 为 2 个；`set_acl` 在 `locking.rst` 里零命中，`include/linux/fs.h:2038` 有定义）。核对中还发现第五处同类漂移：`update_time` 在 `Documentation/filesystems/locking.rst:83` 返回 `void`、末参 `int flags`，在 `include/linux/fs.h:2028` 返回 `int`、末参 `unsigned int flags`。
- 纠正笔记：z15 与 z06 说「8 个 Makefile 共 10 行」。本卡复跑 `rg CONTEXT_ANALYSIS` 得 4 个整目录、6 个文件（含自测文件），分布在 `crypto`、`security/tomoyo`、`mm/kfence`、`kernel/kcsan`、`kernel`、`kernel/sched`、`lib` 共 7 个 Makefile。z06 说 5 个文件加 1 个自测，与此一致，z15 的表述有出入。
- 对笔记的核对：z15 写「8 个 Makefile 共 10 行」。本卡复跑 `rg CONTEXT_ANALYSIS` 得 10 行启用（4 个整目录、6 个文件），分布在 7 个 Makefile（crypto、tomoyo、kfence、kcsan、`kernel/Makefile`、`kernel/sched`、`lib`），Makefile 数应为 7 而非 8。z03 的 `request_ops_lock` 5 文件（限 .c）复跑一致；z15 的 `Context:` 360 文件复跑一致。
- 证据偏弱：RCU 检查清单的分类（约 4 条机器可查、约 6 条部分可查、约 8 条靠评审）是笔记归纳，本卡只复核了条数为 18，分类未复核，笔记自己也说条 3、4、8 未逐行读。
- 证据偏弱：层 4（类型凭证）只有 Rust 一个子系统，C 里没有同类物；Java 一侧的凭证类做法是迁移新增，没有内核对应的「违例在哪个阶段被拒」的直接测试证据，z17 Q1 表中多处标「推断」。
- 证据偏弱：Clang 上下文分析本卡没有跑过，不知道实际告警数量；`__guarded_by` 仅 38 处，说明字段级标注刚起步，不能据此断言效果。
- 未核实：通知链 6 个调用文件、Rust 的 104 行计数沿用笔记（`ethnl_default_doit` 的行号已在本次核对中复核）。
- 复现门槛：构形有 6 个子系统，但层 2 到 4 在各子系统的覆盖不均：网络、内存、锁、通知链是 C，类型凭证只在 Rust，所以「同一子系统里四层俱全」没有实例。
- **独立核对（2026-12-14）**：引用共 121 条（核对完成时的 `--summary` 计数）；改写为完整路径约 45 条；行号修正 1 条（`kernel/sched/core.c` 的报错语句实际在 `:8865`，原只引 `:8842`）；说法按源码改写 3 条（C11「选择子之外的组合编译失败」改为链接期失败，`__missing_selector()` 只有声明；C13 `LockedBy` 的 panic 补行号；C3 的 ethtool 行号由「未复核」改为已复核）；删除证据 0 条；补标识符约 25 条；计数抽查 8 个、修正 2 个（`netdev_ops_assert_locked|netdev_assert_locked` 文件数 17 改 18，`__guarded_by(` 文件数 14 改 15，口径：源码根下 `rg -l`，不限扩展名与限 `*.[ch]` 结果相同；其余 `request_ops_lock` 5 个 .c、`Context:` 360、`might_sleep` 20、`__guarded_by(` 38 处、`__releases(` 667 与卡一致，`__must_hold(` 327 对 326、`__acquires(` 577 对 576 在 5% 内未改）。`locking.rst` 与 `fs.h` 四处不一致全部成立（见上）。未能核实：Rust `Device<Core/Bound>` 104 行 31 文件、通知链 6 个调用文件、RCU 检查清单分类、`KBox::new` 不区分上下文（z17 Q1）。
