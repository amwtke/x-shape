<!-- 由 tools/build_skill.py 从 shapes/S19-settle-at-boundary.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S19-settle-at-boundary.md -->

# S19 边界兑现（Settle at the Boundary）

> **一句话**：事情发生的位置不适合处理它（热路径、不能阻塞、调用栈很深、事务还没提交）时，只记一笔（置一个标志，或往上下文里挂一项）；引擎在少数几个固定的边界点（返回用户态、请求结束、事务提交、一批处理结束）循环处理挂起的记录，直到清空为止。
> **属于**：[X11 异步与延后](X11-async-and-deferred.md)｜**填补的空白**：无（补的是「不可回滚的副作用放到提交之后」这条作者既有偏好的引擎化形态）｜**证据**：6 个以上独立子系统（通用入口与 task_work、内存控制组、网络收包、io_uring、xfs 日志事务、nf_tables 事务、RCU），置信度 高（骨架），中（「记一笔不失败」在内核里并非处处成立，见第 3、8 节）
> **来源笔记**：z07 概览表（7.1、7.9、7.10）、z07「本分区特别问题的回答」；z18 18.10；z05 05.9、05.18；z03 03.4；z21 21.13；z04 04.3；z06 06.4（回源后降为背景，未作为实例）

## 1. 什么时候用
- 业务文档写「订单提交成功后再发通知、发消息」「事务没提交就不能让外部看到」，并且要求事务回滚时这些通知一条都不能发出去。
- 业务文档写「每个请求结束时统一写一条审计」，而处理过程中有很多位置都会产生审计事实，不希望每处自己落库。
- 业务文档写「高并发下计数只在本地累加，定期批量落库」「每处理满一批就统一提交一次」。
- 业务文档写「超额了先放行，但要在这次请求返回前补做限流或清理」，即欠账当场只记录，在固定的收尾点偿还。
- 业务文档写「回调线程里只登记，真正处理回到发起人所在的会话/队列里做」。
- **不适用**：要把事件通知给事先登记的其他模块，产生方不认识消费方，用 S20（见下面的区别）；要把「做」和「撤销」逐步登记、失败时逆序撤销，用 S08；批量在副本上改、校验后一次切换，用 S11；只是把工作丢给另一个线程池异步做，没有「等到某个边界」的要求，用 S18 的请求对象。
- **与 S20 的区别（最易混淆）**：S19 是**同一个执行流**把事情记下，稍后在**自己的**边界处理；记录的写者和兑现者是同一条流（或它的归属方），记录是欠账，不是广播。S20 是把事件广播给**事先登记的其他模块**，生产者不认识消费者，消费者自带回调。判别问题：「处理这件事的是不是『本来就要走到那个边界的同一条流』？」是，S19；处理者是一群事先登记、彼此不认识的模块，S20。两者常叠用：S19 的边界处理函数里调用 S20 的链来广播，例如提交边界之后统一发出「订单已支付」。
- **与 S08 的区别**：S08 的步骤在当场按序执行，失败当场撤销；S19 的记录当场不执行，推迟到边界执行，并且一般不撤销（事务回滚时整批丢弃）。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **记一笔**：发生点调用引擎的登记入口。登记只做无锁的链表头插入或置位，不睡眠、不做 I/O、不调用业务逻辑；登记成功后，引擎再给目标流打上「有活待做」的标志，让它走到边界时一定会看。
2. **边界点由引擎拥有**：内核只有返回用户态、软中断一轮、事务提交、RCU 宽限期结束这样几个固定点，每个点由引擎在固定位置调用，业务代码不能自己再开一个。
3. **循环到清空**：边界处理先摘下整条记录链，逐项调用处理函数；处理函数可能又登记新记录，引擎重新读取标志与队列，直到真的为空才离开边界（通用入口的 `while`、`task_work_run` 的 `for (;;)`）。
4. **宽松上下文**：引擎先把上下文放宽（开中断、允许睡眠、不持业务锁），再调用处理函数，处理函数可以做登记点做不了的事。
5. **预算**：对「可能无限多」的记录（收包、RCU 回调），每轮边界处理有个数或时间预算，用完就停，并保证剩余部分仍处于「已调度」状态，下一轮继续。
6. **欠账上限的兜底**：个别实现里欠账超过阈值时，登记点之外的上层路径会同步偿还一部分，避免欠账无限增长（内存控制组，见规则 S19-R7）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 记录的载体 | 嵌在宿主对象里的一个回调节点，或一个标志位 | 是 | 无 | 发生点的上下文，只准登记 |
| 边界处理函数 | 兑现一条记录 | 是 | 无（没有回调的记录无法入队） | 边界点，宽松上下文，由引擎循环调用 |
| 通知方式（`TWA_*` 一类） | 登记后用什么方式让目标流尽快走到边界：仅下次返回时、立即打断、仅当前流 | 是 | 无 | 登记点 |
| 预算（个数/时间） | 每轮边界最多处理多少 | 对无限流必填 | 对有限记录不需要 | 边界点，引擎检查 |
| 目标流已退出时的回退 | 登记失败（目标已退出）时谁来兜底 | 视情况 | 登记返回错误，调用方自己处理 | 登记点 |

### 设计旋钮
- **记录是标志位还是队列项**：标志位会合并（同一位重复置位只算一次，如返回前的各类待办标志、`set_notify_resume` 用 `test_and_set` 判重），适合「有没有事」；队列项不合并（每项一个处理），适合「每件事都要处理」。多数实现是两层：标志位表示「队列非空」，队列装具体项。
- **边界点有哪些**：返回用户态（线程标志循环）、软中断一轮（网络）、事务提交（xfs、nf_tables）、宽限期结束（RCU）。选边界的原则是「该边界天然满足处理所需的上下文」。
- **每次边界处理的预算**：不设预算（`task_work_run` 处理到空）、个数预算加时间预算（网络收包：个数 `netdev_budget`，时间 `netdev_budget_usecs`）、按积压量放大的预算（RCU 的 `blimit`，积压多则放宽）。
- **边界处理中产生的新记录怎么办**：同一轮继续处理（`task_work_run` 注释写明处理函数可以再登记）、留到下一轮并重新调度（网络收包的 `repoll` 链表）。
- **记录能否失败**：多数登记不失败；`task_work_add` 在目标任务已退出时返回 `-ESRCH`（`kernel/task_work.c:75-76`），调用方必须有回退（io_uring 退到 `io_fallback_tw`，`io_uring/tw.c:261-264`）。要保证不失败就要预留（把节点嵌在宿主对象里，登记时不分配内存）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X11-async-and-deferred.md](https://github.com/amwtke/x-shape/blob/master/formal/X11-async-and-deferred.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 新事务必须用自己的登记簿，不能复用上一个事务的引用 | 补充说明 |
| 待发记录要不要落盘，决定进程重启后通知会不会丢 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| S19-R1 | 记一笔必须便宜、不阻塞：只做无锁入队或置位，不分配内存、不睡眠、不调业务逻辑 | `kernel/task_work.c:73-78`（`try_cmpxchg` 头插）；`kernel/irq_work.c:57-67`（`irq_work_claim` 里 `IRQ_WORK_PENDING` 已置位则不重复入队） | 仅约定。登记点所在的上下文（中断、持锁）本身限制了能做什么，没有对登记函数的静态检查 |
| S19-R2 | 登记可以失败，失败必须有回退：目标流已退出时返回错误，调用方不能丢记录 | `kernel/task_work.c:75-76` 返回 `-ESRCH`；`io_uring/tw.c:261-264` 回退到 `io_fallback_tw` | 返回值错误码；回退路径仅约定 |
| S19-R3 | 边界点是少数、固定、由引擎拥有；待办种类是封闭集合，登记方只能置已有的位 | `include/linux/irq-entry-common.h:30-34`（`EXIT_TO_USER_MODE_WORK` 掩码）；`:215-229`（`__exit_to_user_mode_prepare` 只读掩码决定是否进循环） | 位集合在头文件里集中定义；入口处 `lockdep_assert_irqs_disabled()`（`:219`）；新增一类待办要改掩码，评审可见 |
| S19-R4 | 边界处理是循环到清空，不是只跑一遍；处理函数产生的新记录在同一边界内被处理 | `kernel/entry/common.c:48,82`（`while (ti_work & …)` 末尾重读标志）；`kernel/task_work.c:205-221`（`for (;;)` 内注释写明 `work->func()` 可再 `task_work_add`，链空了才退出） | 结构保证（循环写在引擎里）；无外部检查 |
| S19-R5 | 处理函数运行在引擎放宽过的上下文，业务不用自己判断「现在能不能睡」 | `kernel/entry/common.c:50`（先 `local_irq_enable_exit_to_user`）；`include/linux/resume_user_mode.h:38-40`（`resume_user_mode_work` 的注释「Called without locks」）；`kernel/task_work.c:235`（每项之后 `cond_resched`） | 运行时 lockdep（睡眠与锁检查）；处理函数签名固定，只拿记录自身 |
| S19-R6 | 有预算，且预算用完后必须仍处于「已调度」状态，保证下一轮继续，不能静默丢 | `net/core/dev.c:7935-7949`（预算或时间用完就 break，剩余链表并回 `poll_list` 并重新触发软中断）；`net/core/dev.c:7757`（满额的实例由引擎置 `repoll`）；`kernel/rcu/tree.c:2581`（`bl = max(blimit, pending >> div)`，积压越多预算越大） | 运行时告警：处理超出预算 `netdev_err_once`（`net/core/dev.c:7715-7717`）、预算耗尽后又被驱动调度 `pr_warn_once`（`net/core/dev.c:7751-7752`）；文档 `Documentation/networking/napi.rst` |
| S19-R7 | 欠账要有上限或同步兜底，否则登记比兑现快时会无限堆积 | `mm/memcontrol.c:2543-2546`（欠账超过 `MEMCG_CHARGE_BATCH` 且上下文允许阻塞，立即同步偿还一部分）；`:2530-2531` 是登记（`memcg_nr_pages_over_high` 累加加 `set_notify_resume`） | 仅约定（常量阈值） |
| S19-R8 | 相同的记录要能合并；不能合并的要有判重，重复登记不会重复兑现 | `include/linux/resume_user_mode.h:21-24`（`test_and_set_tsk_thread_flag`）；`io_uring/tw.c:244-246`（`llist_add` 返回非首项则直接返回）；`kernel/irq_work.c:67`（`IRQ_WORK_PENDING` 判重） | 原子位操作与 `llist_add` 返回值，结构保证 |
| S19-R9 | 不可逆的对外动作（发通知、发消息）放在提交边界之后；提交之前只入列，不发送 | `net/netfilter/nf_tables_api.c:1223-1228`（通知只 `list_add_tail` 入列）；`net/netfilter/nf_tables_api.c:10880`（`gencursor` 代际切换在先）、`net/netfilter/nf_tables_api.c:11082`（提交末尾 `nft_commit_notify` 统一发出）；xfs 的延迟项在 `xfs_defer_finish_noroll` 循环里逐项完成（`fs/xfs/libxfs/xfs_defer.c:667`，`while (!list_empty(&dop_pending)…)`） | 运行时 `WARN_ON_ONCE(!list_empty(&nft_net->notify_list))`（`net/netfilter/nf_tables_api.c:10670`，发完必须清空）；xfs 登记时缺 `finish_item` 直接 `xfs_force_shutdown`（`fs/xfs/libxfs/xfs_defer.c:849-852`，其中 `ASSERT` 只在调试构建生效） |
| S19-R10 | **迁移新增**：边界点要登记在定义里（枚举），一条记录只能挂在已声明的边界上，未声明就在 `build()` 时抛错 | 内核里边界由代码位置固定，没有「声明」这一步 | 迁移新增，build() 检查 |
| S19-R11 | **迁移新增**：事务回滚时，挂在「提交后」边界的记录整批丢弃；挂在「请求结束」边界的记录照常兑现 | nf_tables 的失败路径不走通知发送：`nft_commit_notify` 只在 `nf_tables_commit` 里调用一次（`net/netfilter/nf_tables_api.c:11082`）。入列点也在提交函数里：`nf_tables_table_notify`（`net/netfilter/nf_tables_api.c:10902`、`net/netfilter/nf_tables_api.c:10908`）。全文件遍历 `notify_list` 的只有 `nft_commit_notify`（`net/netfilter/nf_tables_api.c:10644`），`__nf_tables_abort`（`net/netfilter/nf_tables_api.c:11161`）不引用它。abort 路径的其余细节未逐行读 | 迁移新增，引擎代码保证 |
| S19-R12 | **迁移新增**：处理函数必须幂等，且失败不得丢记录（保留并重试，或转入死信） | 内核处理函数多数无返回值，失败处理各自为政；xfs 的回调表是 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49-67`，含 `finish_item`）；笔记称 `finish_item` 要求幂等或可续做（z21 21.13），在该结构附近未找到这样的注释（`fs/xfs/libxfs/xfs_defer.h:106-114` 是 `xfs_defer_capture` 的注释，只说明延迟链可被摘出后续做），未核实 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S19-settle-at-boundary.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S19-settle-at-boundary.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 通用入口 + task_work | `kernel/entry/common.c:41-86`（`__exit_to_user_mode_loop`）；`kernel/task_work.c:59,200`（`task_work_add`、`task_work_run`） | `struct callback_head` 节点 + 回调函数 + `TWA_*` 通知方式 | `task_work_add(` 出现在 30 个 `.c` 文件，`set_notify_resume(` 4 个文件（本卡 `rg -l` 重新统计） | 已回源 |
| 内存控制组 | `mm/memcontrol.c:2530`（登记，`memcg_nr_pages_over_high += batch`）、`:2265`（兑现 `__mem_cgroup_handle_over_high`）；`include/linux/resume_user_mode.h:50,59`（边界调用 `task_work_run`、`mem_cgroup_handle_over_high`） | 进程里的欠账计数 `memcg_nr_pages_over_high` + 通知标志 | 仅 memcg 一处明显；同一边界里还挂着 `blkcg_maybe_throttle_current`（`include/linux/resume_user_mode.h:60`，只确认同边界，未读实现） | 已回源 |
| 网络收包 | `net/core/dev.c:7890`（`net_rx_action`）、`:7695`（`__napi_poll`）、`:4942`（`____napi_schedule` 只入链并触发软中断） | `poll(napi, budget)` | `netif_napi_add` 出现在 241 个 `drivers/net` 文件，`napi_complete_done` 213 个（本卡重新统计） | 已回源 |
| io_uring | `io_uring/tw.c:239-265`（`io_req_normal_work_add`） | 完成项节点 + 提交者任务 | 与 task_work 同一条边界 | 已回源 |
| xfs 日志事务 | `fs/xfs/libxfs/xfs_defer.c:840`（`xfs_defer_add` 登记）、`:654`（`xfs_defer_finish_noroll` 循环兑现） | `struct xfs_defer_op_type` 回调表 | `xfs_defer_add(` 出现在 8 个文件（含头文件，本卡重新统计） | 已回源；ops 表各扩展点未逐项复核 |
| nf_tables 事务 | `net/netfilter/nf_tables_api.c:1223`（`nft_notify_enqueue` 入列）、`:10637`（`nft_commit_notify` 统一发）；`nft_notify_enqueue` 的定义在 `:1223` | 序列化好的通知包 | 通知入列点 7 处以上 | 已回源 |
| RCU 回调 | `kernel/rcu/tree.c:2540`（`rcu_do_batch`） | `struct rcu_head` + 回调 | 只回源了批预算部分，宽限期与回调入队未逐行读 | 部分回源 |

### 最小真实示例
`kernel/task_work.c:210-219`，边界处理 `task_work_run` 的取队与退出判定（`try_cmpxchg`、`PF_EXITING`，引擎持有）。处理函数里仍可登记新项，所以只有链为空才会退出；任务正在退出时同时关闭登记入口：
```c
		work = READ_ONCE(task->task_works);
		do {
			head = NULL;
			if (!work) {
				if (task->flags & PF_EXITING)
					head = &work_exited;
				else
					break;
			}
		} while (!try_cmpxchg(&task->task_works, &work, head));
```
由构形决定的行：整条链一次摘下（`head = NULL` 的 `cmpxchg`）、空了才退出（`break`）、退出时用 `work_exited` 哨兵让之后的登记返回 `-ESRCH`（对应 R2）。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「提交后再做的事」「请求结束时统一做的事」「每批结束时做的事」 | 一个边界枚举值（`Boundary.AFTER_COMMIT / REQUEST_END / BATCH_END`），每个值对应引擎里一个固定的调用位置 |
| 「要记下来、稍后兑现的一件事」（发通知、写审计、累加计数、补扣费） | 一个记录种类常量（`Debt.ORDER_PAID_NOTICE`），带载荷类型和合并方式（每条都处理 / 同类合并） |
| 「到了那个时点怎么处理」 | 一个边界处理函数，签名固定：拿上下文和这一条记录 |
| 「一次最多处理多少、超出怎么办」 | 该边界的预算（条数、毫秒），超出的部分保持待处理 |
| 「事务回滚就不发」 | 挂在 `AFTER_COMMIT` 上的记录，由引擎在回滚时整批丢弃 |

### 落地草图
示意，不是定稿 API。定义不可变，业务只写处理函数，边界由引擎调用。
```java
SettleSpec<OrderCtx> spec = SettleSpec.<OrderCtx>builder("order-settle")
    .boundary(Boundary.AFTER_COMMIT)                                   // 引擎在事务提交成功后调用
    .boundary(Boundary.REQUEST_END)
    .kind(Debt.PAID_NOTICE, Boundary.AFTER_COMMIT, Merge.EACH)         // 每条各发一次
        .handler((ctx, rec) -> ctx.notifier().publish(rec.payload()))  // 在事务之外，可阻塞
        .budget(200).onFailure(Retry.KEEP_RECORD)                      // 发失败保留记录；进程崩了仍会丢，不许丢的用发件箱表
    .kind(Debt.AUDIT, Boundary.REQUEST_END, Merge.EACH)
        .handler((ctx, rec) -> ctx.auditStore().append(rec.payload()))  // 不写预算：一个请求登记几条由代码写死，有上限
    .kind(Debt.HIT_COUNT, Boundary.REQUEST_END, Merge.SUM)             // 同类合并求和，再批量落库
        .handler((ctx, rec) -> ctx.counterStore().add(rec.key(), rec.sum()))
        .budget(500)                                                   // 键的个数没有上限，必须有预算
    .build();            // 未声明的边界、缺处理函数、预算小于 1 都在这里抛错

// 业务代码里只"记一笔"：不阻塞、不抛业务异常
ctx.settle().record(Debt.PAID_NOTICE, new PaidNotice(orderId));
// 引擎：事务提交成功后 -> 循环 drain(AFTER_COMMIT) 直到空或预算用完（剩余保持待处理）
```
### 定义构建期应检查的规则
- 每个记录种类挂在一个已声明的边界上；未声明的边界在 `build()` 抛错（S19-R10）。
- 每个种类都有处理函数。条数可能无限多的种类必须声明预算；声明了的预算必须大于 0（S19-R6）。
- 「失败保留记录」的种类，其载荷类型必须可序列化（保证重试或转入持久化的发件箱，S19-R12）。
- 合并方式与载荷类型匹配（`SUM` 只能配数值，`EACH` 不合并）（S19-R8）。
- 同一边界里种类之间不得互相登记成环（A 的处理函数登记 B，B 的又登记 A）；`build()` 能做的是静态声明「产生哪些种类」，不声明的登记在运行期拒绝（S19-R4，迁移新增）。
### 典型场景
- **提交后通知（记在内存里）**：支付状态改成「已支付」的同一个事务里，只登记一条「已支付通知」；事务提交后由引擎统一发出，发失败则保留记录重试；事务回滚则整批丢弃，外部从未看到。**进程在提交之后、发出之前崩了，这一条就没了**，所以只用在丢了能补回来、或者可以不发的通知上。
- **事务性发件箱（记在表里，一条都不许丢）**：把待发的消息写进发件箱表，和改支付状态在**同一个数据库事务**里：提交了就一定有这一行，回滚了这一行也跟着没了。提交之后由后台扫表发出，发成功再标记已发；进程崩了，重启接着扫。这一半其实是 [S33 意图日志](S33-intent-log-replay.md) 的做法。发成功、还没来得及标记就崩了会再发一次，所以消息要带编号，由收的一方去重。能照抄的骨架见 [提交后再发消息](https://github.com/amwtke/x-shape/blob/master/archs/spring/x11/S19-transactional-event-listener.md) 的可靠版。
- **请求结束统一审计**：处理过程中各处只登记审计事实，请求结束时一次写入，审计库慢也不拖慢中间的业务步骤。
- **热路径计数批量落库**：接口热路径只累加本地计数，每批结束或到阈值时合并落库；读精确值时要先合并（内核里读精确值要付出额外代价，业务上要写进约定）。

## 6. 与其它构形的关系
- **与 S20 的区别（反向复述）**：S19 的记录由「同一个执行流」登记并在自己的边界兑现；S20 是把事件广播给事先登记的、彼此不认识的其他模块。S19 的处理函数通常是「调用一次 S20 的链」这样的动作：先记一笔，提交之后再广播。判别：处理者是「本来就要走到这个边界的那条流自己」用 S19；是「一群事先登记的订阅者」用 S20。
- **衔接作者既有风格「不可逆副作用放在提交之后」**：MyLuncher、statemachine、pipeliner 里是靠约定与步骤顺序做到的；S19 把它变成引擎保证：副作用不能当场执行，只能登记为 `AFTER_COMMIT` 种类，由引擎在提交成功后才调用（规则 S19-R9、R11）。statemachine 的 activity 和 pipeliner 的 sink 之类的外部副作用，可以由扩展点函数登记而不是直接执行。
- **与 S08（可逆步骤梯）**：S08 当场执行当场撤销；S19 推迟到边界且回滚时丢弃。需要「已经对外做了的事要撤销」用 S08；「还没对外做，等提交」用 S19。两者可以叠用：S08 的最后一步之后才是 S19 的边界。
- **与 S11（校验后原子提交）**：S11 的提交点正是 S19 最常用的边界；nf_tables 的两阶段事务同时是两者的实例（通知入列属 S19，提交属 S11）。
- **与 S18（请求对象）**：S18 的完成回调有「必须回到提交者上下文」的约束时（io_uring 的完成），用的就是 S19 的记一笔加边界兑现。
- **与 S27（双水位背压）**：S19 的预算、「用完保持已调度」与 S27 的水位是不同层次，前者限制单轮工作量，后者限制累计积压。
- **与 pipeliner**：数据流管道的 sink 批量写出是「一批处理结束」边界的实例。

## 7. 给 coding agent 的约束
### 选型判据
满足任一条就选 S19：（1）某个动作在当前位置做不安全（事务内、持锁、热路径、回调线程），但必须做；（2）要求「事务提交之后」「请求结束时」「每批之后」才执行；（3）要把多次零散登记合并成一次处理。需求里说「一条都不许丢」的，用第 5 节的事务性发件箱，不用内存登记。若处理者是一群事先登记的模块，选 S20；若需要失败逆序撤销，选 S08。
### 生成代码时的硬规则
1. 发生点只能调用 `record(kind, payload)`，不得在其中做网络调用、数据库写入或抛业务异常（可用静态检查：`record` 的调用点所在方法内不出现 I/O 客户端类型）。发件箱是唯一的例外：发生点不调 `record`，改成在当前事务里往发件箱表插一行；仍然不许在这里调网络。
2. 外部副作用（通知、消息、扣费、审计写入）只能写在边界处理函数里，不得写在事务内的业务步骤里。检查办法：搜索事务方法里对通知/消息客户端的直接调用，应为零。
3. 不得自己新建「提交后回调」或「请求结束钩子」，只能用定义里声明的边界。
4. 边界处理函数必须幂等（同一记录重复处理结果相同），记录必须带幂等键。
5. 条数可能无限多的种类（收到的消息、累积的计数）必须声明预算，超预算的部分保持待处理，不得丢弃。条数有上限的种类（一个事务里登记的几条通知）可以不写预算，但要在定义里注明上限从哪儿来。
6. 边界处理是循环到空，不得写成「只处理当前快照一次」。
7. 处理函数里新登记的记录要在同一边界内被处理，或明确推迟到下一轮，二选一写进定义。
### 验收办法
- 测试 1：事务回滚，断言 `AFTER_COMMIT` 种类的处理函数一次都没有被调用。
- 测试 2：事务提交，断言处理函数恰好在提交之后被调用，且调用时事务已不在进行中。
- 测试 3：处理函数里再登记一条，断言同一边界内被处理（循环到空）。
- 测试 4（声明了预算的种类）：登记数超过预算，断言本轮只处理预算内的部分，剩余保持待处理，下一轮被处理完。
- 测试 5：处理函数抛异常，断言记录仍在（`KEEP_RECORD`）。
- 测试 6：并发登记同一合并种类，断言合并结果等于逐条之和。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **与主 agent 归纳要点的出入（以源码为准）**：（1）要点说 memcg「欠的回收工作在返回用户态的安全点偿还」，源码里还有同步兜底：欠账超过 `MEMCG_CHARGE_BATCH` 且允许阻塞时当场偿还一部分（`mm/memcontrol.c:2543-2546`），所以「只记账不偿还」不精确，已写成规则 S19-R7；非任务上下文（中断里）不走标志而是 `schedule_work`（`:2514`），即边界选择随上下文变。（2）要点说 NAPI「预算用完就保持调度状态」基本成立，但精确地说是由引擎（`net_rx_action`）把剩余实例并回待处理链表并重新触发软中断（`net/core/dev.c:7945-7949`，`net_rx_action` 末尾的 `list_splice` 与 `__raise_softirq_irqoff`），驱动在满预算时不得自己改状态（`net/core/dev.c:7723-7726`，`__napi_poll` 里「Drivers must not modify the NAPI state」的注释，`napi_disable_pending` 判断之前）。（3）「nf_tables 的通知在提交之后才发」：通知在 `nf_tables_commit` 遍历事务条目时入列（`nf_tables_table_notify`，`net/netfilter/nf_tables_api.c:10902`、`net/netfilter/nf_tables_api.c:10908`），在提交末尾 `nft_commit_notify` 统一发送（`net/netfilter/nf_tables_api.c:11082`），说法需精确为「入列在先，发送在提交边界」。
- **证据偏弱**：RCU 回调（z06 06.4）只回源了 `rcu_do_batch` 的预算部分，没有读 `call_rcu` 入队和宽限期推进，未作为核心实例；xfs 的 `xfs_defer_op_type` 各扩展点与「幂等或可续做」的注释未逐项复核；nf_tables 失败路径是否确实不发通知没有逐行读 abort 路径（R11 的内核证据是间接的）；每 CPU 增量加阈值折叠（z05 05.9）本卡只用来说明「合并与阈值」旋钮，没有作为实例展开，它与 S19 的边界不同（阈值触发而非固定边界），算相邻模式。
- **规模数字**：本卡的 `rg -l` 计数是本次重新统计的；「`set_notify_resume` 4 个文件」包含头文件，口径是 `*.[ch]`。
**独立核对（2026-12-14）**：引用共 66 条；改写为完整路径 10 条；行号修正 1 条（原先挂在 dev.c 名下的 11082 行，实为 `net/netfilter/nf_tables_api.c:11082` 的 `nft_commit_notify` 调用）；说法按源码改写 3 条（R11 abort 路径证据、R12 xfs 幂等注释、第 8 节 nf_tables 入列时机）；删除证据 0 条；补标识符 12 条；计数抽查 5 个（`task_work_add(` 30 个 .c、`set_notify_resume(` 4 个 `*.[ch]`、`netif_napi_add` 241、`napi_complete_done` 213、`xfs_defer_add(` 8）、修正 0 个。未能核实：RCU 回调入队与宽限期、xfs 回调幂等要求的出处、abort 路径除 `notify_list` 之外的细节。
