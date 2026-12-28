# S21 事件位与单消费者（Event Bits + Single Consumer）

> **一句话**：所有生产者（中断、回调、定时器、用户请求）只在对象上登记一个事件（置位或入队），然后唤醒唯一的消费者；每个对象同一时刻只有一个串行的消费者，它一次取走全部待处理事件，重新读取真实状态后逐项处理，所以对象的状态不会被并发改写，也不会重入。
> **属于**：[X11 异步与延后](X11-async-and-deferred.md)｜**填补的空白**：无（回答「谁来驱动状态机」，与 statemachine 搭配）｜**证据**：3 个独立子系统以事件位加单消费者的形式独立出现（USB hub、Type-C TCPM、PCI 热插拔），另有 NFS 客户端状态管理器、SCSI 错误处理线程、蓝牙命令队列、phylink 归并三类同构或近邻实例，置信度 高（骨架），中（「状态周围无需加锁」不成立，见第 8 节）
> **来源笔记**：z12 12.5、12.6、12.7、12.11、12.13、12.15、z12 问题 2；z21 21.2、21.4；z08 08.7；z11 11.9；z05 05.2

<!-- figure:begin -->
<img src="figures/S21-event-bits-single-consumer.svg" alt="S21 事件位与单消费者" width="440">

**读图**：左边的生产者谁都可以随时置位，同一位被置多少次都只算一次（两条线进同一格）。中间那一列是待处理的事件位。右边橙色的唯一消费者一次把它们全部取走清零，再挨个处理；因为只有它一个在处理，处理逻辑里不需要再加锁。
<!-- figure:end -->

## 1. 什么时候用
- 业务文档写「同一订单的支付回调、退款、取消必须按顺序处理」，并且这些事件来自不同入口（消息队列、HTTP 回调、定时任务、运营后台）。
- 业务文档写「同一个对象（订单、账户、工单）任何时候只能有一个人在改它的状态」，但并不要求全局串行。
- 业务文档承认同一通知会重复到达（「支付成功通知可能收到三次」），只要求最后的状态正确，不要求每次通知各处理一遍。
- 业务文档里有定时事件（「15 分钟未支付自动取消」「5 秒内可撤销」），并且它要和外部事件竞争同一个对象。
- 业务文档要求「下线某个对象时，先不再接收新事件，把已收到的处理完」。
- **不适用**：关心一次调用从提交到完成的一生（回调恰好一次、取消、超时），用 S18；事件要广播给互不认识的多个模块，用 S20；同一执行流里先记账、走到边界再统一兑现，用 S19；多步操作失败要逆序回滚，用 S08；事件之间没有顺序和互斥要求的独立任务，用普通任务队列，不需要这个构形。
- **与 S18 的区别（最易混淆）**：S21 的主语是**一个对象**，上面陆续来许多种不同的事件，由谁、按什么顺序处理；S18 的主语是**一个请求**，从提交到完成的一生。判别问题：「要保证的是同一个实体上的事件不并发、不乱序，还是一次调用的结果恰好回来一次？」前者 S21，后者 S18。两者常叠用：发起支付是 S18 请求，支付网关的回调被引擎翻译成一个事件，登记进订单的 S21 消费者。
- **与 statemachine 的区别**：S21 不规定状态有哪些、转移合法不合法，只规定「谁来驱动」；状态和转移由 statemachine 定义（见第 6 节）。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 对象上内嵌三样东西：事件区（位图或队列）、唤醒句柄（工作项或线程）、状态字段。状态字段只有消费者可以写。
2. 生产者入口只做两件事：在原子操作或短锁内登记事件；唤醒消费者。已经排队就不重复排队。生产者可以运行在不能睡眠的上下文，登记完立即返回。
3. 执行器保证同一对象的消费者同一时刻至多一个在运行：专属线程，或有序工作队列，或「一个工作项不会自己并发执行」的语义。
4. 消费者循环：原子取走全部待处理事件；按固定优先级逐类处理；处理每类事件前先重新读取真实状态（硬件寄存器、数据库行），再决定做什么；处理期间新到的事件再次唤醒或在循环里被发现；直到没有待处理事件才退出。
5. 状态转移只经一个入口，参数含目标状态和延时。延时为零且已在消费者内，直接改并继续循环，不重新排队；延时非零，登记一个延时事件，定时器到期只做「排队」，不改状态。
6. 停机顺序固定：先置停止标志拦住生产者，再取消定时器，再排空消费者，最后释放对象。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 事件种类 | 位或枚举，每种事件一个名字 | 是 | 无 | 生产者登记时使用 |
| 事件处理函数 | 每类事件一个，决定怎么推动状态 | 是 | 未登记的事件种类，引擎记日志并忽略 | 消费者上下文，可睡眠，可持锁 |
| 状态读取函数 | 重新读取真实状态 | 是（没有它事件只能当真） | 无 | 消费者里，处理每类事件前 |
| 优先级顺序 | 多类事件同时待处理时的处理次序 | 否 | 按种类声明顺序 | 引擎在一轮循环里遵守 |
| 延时登记 | 多久后登记哪个事件 | 否 | 无延时 | 消费者内或生产者入口 |
| 排空钩子 | 停机时丢弃或处理剩余事件 | 否 | 引擎丢弃并记日志 | 停机阶段 |

### 设计旋钮
- **事件是位还是队列**：位会合并，丢掉次数，保留「有事」，适合「去看一眼真实状态」的场景（hub、TCPM、pciehp 都是位）；队列保序保数，适合每个事件携带不同参数、不能合并的场景（蓝牙命令队列 `net/bluetooth/hci_sync.c:702-733`，SCSI 错误命令队列 `drivers/scsi/scsi_error.c:317-331`）。中间形态是按种类合并参数，如 kswapd 把多个唤醒请求的阶数和区域上限取最大值（`mm/vmscan.c:7374-7380`）。
- **消费者是专属线程还是有序工作队列**：TCPM 用一个专属内核线程 worker（`drivers/usb/typec/tcpm/tcpm.c:7839`）；SCSI 每个 host 一个错误处理线程（`drivers/scsi/scsi_error.c:2342`）；NFS 的状态管理器在第一次需要时才创建线程，做完就退出（`fs/nfs/nfs4state.c:1142-1180`）；drm_sched 用有序工作队列，而不是线程（`drivers/gpu/drm/scheduler/sched_main.c:1290-1305`）；hub 用一个全局工作队列，序列化靠「每个 hub 只有一个工作项」。
- **延时事件怎么表达**：TCPM 在 `tcpm_set_state` 里记下 `port->delayed_state`（`drivers/usb/typec/tcpm/tcpm.c:1411-1418`），`mod_tcpm_delayed_work` 用 `hrtimer_start` 启动高精度定时器（`drivers/usb/typec/tcpm/tcpm.c:1370-1378`），到期的 `state_machine_timer_handler` 只把工作项排进队列（`drivers/usb/typec/tcpm/tcpm.c:7782-7788`）；pciehp 的按钮延时工作项到期后只登记 `DISABLE_SLOT` 位（`drivers/pci/hotplug/pciehp_ctrl.c:150-162`）；phylib 用 `mod_delayed_work` 把整个状态机延后（`drivers/net/phy/phy.c:514-519`）。
- **消费者处理期间到来的事件**：pciehp 每轮 `atomic_xchg` 取走整个位图（`drivers/pci/hotplug/pciehp_hpc.c:747`）；TCPM 在自旋锁下取走并清零，循环到位图为空（`drivers/usb/typec/tcpm/tcpm.c:6440-6446,6509-6511`）；NFS 管理器清掉「运行中」标志后再检查一次「需要再跑」位，有就重新进入（`fs/nfs/nfs4state.c:2630-2638`）。
- **一个消费者管一个对象还是一组**：hub 一个 hub 一个、TCPM 一个端口一个、SCSI 一个 host 一个、kswapd 一个内存节点一个；drm_sched 一个调度器串行处理它下面许多个队列的任务。粒度要与「必须串行」的范围一致，不能比它大太多。
- **清除时机**：NFS 管理器里，需要重试的恢复类位在成功之后才清，其它类在开始处理时清（`fs/nfs/nfs4state.c:2551,2618-2626`），不能混用。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 生产者只登记事件并唤醒消费者，不改状态，也不直接调处理函数 | TCPM 的 `tcpm_cc_change` 只在锁内置位再排队（`drivers/usb/typec/tcpm/tcpm.c:6515-6521`）；hub 的完成回调 `hub_irq` 只写位图再 `kick_hub_wq`（`drivers/usb/core/hub.c:773-810`）；sunrpc 的 `rpc_task_set_rpc_status` 用 `cmpxchg` 把错误写进任务（`net/sunrpc/sched.c:70`），由循环里 `READ_ONCE(task->tk_rpc_status)` 读到后自己转到 `rpc_exit_task`（`:928-934`） | 仅约定。树里有违例：`tcpm_dr_set` 在用户请求线程里直接调 `tcpm_set_state(port, PORT_RESET, 0)`（`drivers/usb/typec/tcpm/tcpm.c:6645,6686`，持 `port->lock`）；phylib 的 `phy_stop`/`phy_start` 直接赋 `phydev->state = PHY_HALTED`、`phydev->state = PHY_UP`（`drivers/net/phy/phy.c:1663,1705`，持 `phydev->lock`）；`phydev->state = ` 在 `phy.c` 共 13 行（本次复核） |
| R2 | 事件位只表示「需要看一眼」，消费者重新读取真实状态，不依赖事件的次数 | TCPM 收到 `TCPM_VBUS_EVENT` 后调 `get_vbus()` 读真实电平，收到 CC 事件后调 `get_cc()`（`drivers/usb/typec/tcpm/tcpm.c:6445-6469`）；hub 的完成回调直接覆盖写 `event_bits[0] = bits`，丢中间次数也无妨（`drivers/usb/core/hub.c:800`），`port_event` 再读端口真实状态（`drivers/usb/core/hub.c:5746-5760`） | 仅约定 |
| R3 | 取走与清除是一个原子动作（或在同一把锁内），并循环到没有待处理事件 | pciehp 用 `atomic_xchg(&ctrl->pending_events, 0)`（`drivers/pci/hotplug/pciehp_hpc.c:747`）；TCPM 在 `pd_event_lock` 内读并清零，`while (port->pd_events)` 循环（`drivers/usb/typec/tcpm/tcpm.c:6440-6446`）。例外：hub 逐端口 `test_bit` 再 `clear_bit`（`drivers/usb/core/hub.c:5938,5758-5759`），kswapd 先 `READ_ONCE` 读、再 `WRITE_ONCE` 清零（`mm/vmscan.c:7317-7321`），两者都靠「真实状态可以重新读到」兜底 | 靠原子操作与锁，无机器检查；业务系统没有硬件重报，不得照抄例外 |
| R4 | 每个对象同一时刻只有一个消费者在运行 | `alloc_ordered_workqueue` 的注释写明有序工作队列「at most one work item at any given time」（`include/linux/workqueue.h:556-564`），drm_sched 默认用 `alloc_ordered_workqueue` 建有序队列（`drivers/gpu/drm/scheduler/sched_main.c:1303-1305`）；NFS 用 `test_and_set_bit(NFS4CLNT_MANAGER_RUNNING)` 保证单实例（`fs/nfs/nfs4state.c:1163`）；sunrpc 进入循环时断言任务不在队列里（`net/sunrpc/sched.c:916`）；hub 事件处理 `usb_lock_device` 持设备锁，并检查 `hub->disconnected`（`drivers/usb/core/hub.c:5899-5900`） | 原子位、执行器语义，另有 `WARN_ON_ONCE` |
| R5 | 定时器到期只登记事件，不改状态 | TCPM 的定时器回调只 `kthread_queue_work`，且先看 `port->registered`（`drivers/usb/typec/tcpm/tcpm.c:7782-7788`）；pciehp 的按钮延时工作项只调 `pciehp_request`（`drivers/pci/hotplug/pciehp_ctrl.c:150-162`） | 仅约定 |
| R6 | 状态转移只经一个入口；在消费者内的立即转移不重新排队 | `tcpm_set_state(port, state, delay_ms)` 是转移入口，`state_machine_running` 为真时不再排队（`drivers/usb/typec/tcpm/tcpm.c:1411-1438`，共 233 处调用，独立核对复跑 `rg -c "tcpm_set_state\(" tcpm.c` 为 233）；条件版本只在状态仍是进入时状态才生效（`drivers/usb/typec/tcpm/tcpm.c:1440-1452`） | 仅约定；非法状态 `WARN`（`drivers/usb/typec/tcpm/tcpm.c:5901-5902`），没有转移合法性表 |
| R7 | 停机时先拦住生产者，再取消定时器，再排空消费者 | `hub_disconnect` 先置 `disconnected`，再 `hub_quiesce`（先置 `quiescing`，再 `timer_delete_sync` 停定时器、`usb_kill_urb` 杀完成回调、`cancel_delayed_work_sync` 取消延时工作，`drivers/usb/core/hub.c:1807-1811,1390-1417`）；`kick_hub_wq` 看 `disconnected` 与 `work_pending`（`drivers/usb/core/hub.c:712`），`hub_resubmit_irq_urb` 看 `quiescing`（`drivers/usb/core/hub.c:685`）；phylink 先置禁用位再排队并 `flush_work`（`drivers/net/phy/phylink.c:1733-1741`）；TCPM 先清 `registered`，销毁 worker，再取消定时器（`drivers/usb/typec/tcpm/tcpm.c:7943-7955`） | 仅约定 |
| R8 | 多类事件同时待处理时，优先级就是代码顺序，只有一处定义 | NFS 管理器按固定顺序检查各类位，做完一类就 `continue` 回到最高优先级（`fs/nfs/nfs4state.c:2530-2626`）；pciehp 规定「禁用请求优先于在位变化」，先判 `DISABLE_SLOT`（`drivers/pci/hotplug/pciehp_hpc.c:782-790`） | 仅约定 |
| R9 | 唤醒必须幂等：已经排队就不重复排队 | `queue_work` 的注释写明工作项已在队列时返回 `%false`（`include/linux/workqueue.h:644-648`）；`kick_hub_wq` 先查 `work_pending`（`drivers/usb/core/hub.c:712`） | 执行器语义 |
| R10（迁移新增） | 事件处理必须幂等：重复事件到达时，消费者读到真实状态后发现无事可做，直接返回 | 内核由 R2 间接保证 | 迁移新增 |
| R11（迁移新增） | 同一个聚合根的所有事件必须路由到同一个消费者，路由键只有一个来源 | 内核里消费者就内嵌在对象上，天然成立；业务系统里对象和消费者是分开的 | 迁移新增 |
| R12（迁移新增） | 消费者里要发起外部调用，用 S18 请求，结果作为新事件回来，不在消费者里同步等待 | 内核里 hub 的完成回调就是这样把 URB 结果变成事件位（`drivers/usb/core/hub.c:773-810`） | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S21-event-bits-single-consumer.md](examples/S21-event-bits-single-consumer.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| USB hub（位） | `drivers/usb/core/hub.c` | `event_bits`/`change_bits` 位图；`hub_event` 消费，`port_event` 逐端口处理 | 每个 hub 一个工作项；位图声明在 `drivers/usb/core/hub.h:37-38`（`event_bits`、`change_bits`） | 生产 `drivers/usb/core/hub.c:773-810,708-727`，消费 `:5874-5975`，停机 `:1390-1417,1797-1811` |
| Type-C TCPM（位加延时） | `drivers/usb/typec/tcpm/tcpm.c` | `pd_events` 的四个事件位；`tcpm_set_state` 转移入口；一个专属 worker | 每个端口一个 worker；`tcpm_set_state(` 233 处调用（独立核对复跑 `rg -c` 为 233） | `drivers/usb/typec/tcpm/tcpm.c:256-259,1411-1438,5907-5942,6432-6471,6515-6521,7839` |
| PCI 热插拔（位） | `drivers/pci/hotplug/pciehp_hpc.c` | `pending_events` 原子位图，硬件事件与用户请求（`DISABLE_SLOT`）同一个位图 | 每个控制器一个中断线程 | `drivers/pci/hotplug/pciehp_hpc.c:723-724,739-747`，`drivers/pci/hotplug/pciehp_ctrl.c:141-146`，`drivers/pci/hotplug/pciehp.h:140-154` |
| NFS 客户端（位加按需线程） | `fs/nfs/nfs4state.c` | `NFS4CLNT_*` 共 20 个位（`fs/nfs/nfs4_fs.h:35-54`，从 `NFS4CLNT_MANAGER_RUNNING` 起，本次复核）；每位对应一个恢复函数 | 每个客户端一个管理器线程，按需创建 | 生产 `fs/nfs/nfs4state.c:1142-1180`，消费 `:2516-2677` |
| SCSI 错误处理（队列） | `drivers/scsi/scsi_error.c` | `eh_cmd_q` 失败命令队列加 `host_failed` 计数；唤醒条件是失败数等于在途数 | 每个 host 一个线程 | `drivers/scsi/scsi_error.c:62-72,281-332,2342-2400`，`drivers/scsi/hosts.c:529` |
| 蓝牙命令（队列） | `net/bluetooth/hci_sync.c` | `cmd_sync_work_list` 命令队列；`hci_cmd_sync_work` 取空队列才退出 | 每个设备一个队列；`hci_cmd_sync_queue(_once)(` 出现在 7 个 `.c` 文件（本次复核） | `net/bluetooth/hci_sync.c:300-340,702-733` |
| sunrpc（函数指针状态机） | `net/sunrpc/sched.c` | `tk_action` 当前步骤；生产者只写 `tk_rpc_status` 并唤醒 | 每个任务一个；运行在 `rpciod` 无绑定队列 | `net/sunrpc/sched.c:70,909-975,1281` |
| phylink（近邻） | `drivers/net/phy/phylink.c` | 各来源只触发 `resolve` 工作项，由它重算总状态 | 近邻：状态在三把锁下被多处读写，不是单写者 | `drivers/net/phy/phylink.c:1608-1722,1727-1741` |
| drm_sched、kswapd（弱同构） | `sched_main.c`、`mm/vmscan.c` | 有序工作队列；每节点一个线程，唤醒参数取最大值合并 | 弱，不计入复现门槛 | 见第 2 节旋钮 |

### 最小真实示例
生产者与消费者（`drivers/usb/typec/tcpm/tcpm.c:6515-6521` 与 `:6438-6446`）：
```c
void tcpm_cc_change(struct tcpm_port *port)
{
	spin_lock(&port->pd_event_lock);
	port->pd_events |= TCPM_CC_EVENT;
	spin_unlock(&port->pd_event_lock);
	kthread_queue_work(port->wq, &port->event_work);
}
	mutex_lock(&port->lock);
	spin_lock(&port->pd_event_lock);
	while (port->pd_events) {
		events = port->pd_events;
		port->pd_events = 0;
		spin_unlock(&port->pd_event_lock);
		if (events & TCPM_RESET_EVENT)
			_tcpm_pd_hard_reset(port);
```
由构形决定的行：生产者只有「置位、排队」两步，不碰 `port->state`；消费者在锁内取走并清零整个位图，释放登记锁后才处理，这时新事件可以继续登记；处理 CC 事件时调 `get_cc()` 读真实状态（`drivers/usb/typec/tcpm/tcpm.c:6465-6469`），而不是相信事件本身。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一个聚合根（订单、账户、工单） | 一个串行消费者，由路由键（业务单号）确定 |
| 支付回调、退款申请、取消、超时 | 事件种类（枚举常量），每种声明是合并型还是保序型 |
| 「以数据库里的订单为准」 | 状态读取函数，每轮处理前重新加载聚合根 |
| 「退款优先于取消」之类的先后规则 | 优先级顺序，在定义里只写一处 |
| 「15 分钟未支付自动取消」 | 延时登记：到期只登记一个「超时」事件，不直接改状态 |
| 订单状态与状态流转 | 由 statemachine 定义，在事件处理函数里触发 |
| 订单关闭、归档 | 停机序列：拦新事件、取消定时器、排空 |

### 落地草图
以下是示意，不是定稿 API。
```java
AggregateLoop<Order, OrderEvent> ORDER_LOOP = AggregateLoop.<Order, OrderEvent>builder(Loops.ORDER)
    .routeBy(OrderEvent::orderNo)                                  // 一个聚合根一个串行执行者
    .event(OrderEvents.PAY_CALLBACK,   Merge.KEEP_LATEST)           // 位式：合并，只留「有事」
    .event(OrderEvents.REFUND_REQUEST, Merge.KEEP_ALL)              // 队列式：保序保数
    .event(OrderEvents.PAY_TIMEOUT,    Merge.KEEP_LATEST)
    .priority(OrderEvents.REFUND_REQUEST, OrderEvents.PAY_CALLBACK, OrderEvents.PAY_TIMEOUT)
    .reload(ctx -> orderRepo.load(ctx.key()))                       // 扩展点：重新读取真实状态
    .on(OrderEvents.PAY_CALLBACK, (ctx, order) -> machine.fire(order, Phase.PAID))   // 交给 statemachine
    .on(OrderEvents.PAY_TIMEOUT,  (ctx, order) -> machine.fire(order, Phase.CLOSED))
    .build();                                                       // 缺 reload、优先级不全，在此抛出

ORDER_LOOP.post(OrderEvents.PAY_CALLBACK, orderNo);                 // 生产者：只登记并唤醒
ORDER_LOOP.postDelayed(OrderEvents.PAY_TIMEOUT, orderNo, Duration.ofMinutes(15)); // 到期只登记
ORDER_LOOP.shutdown();                                              // 先拦生产者，再排空
```
### 定义构建期应检查的规则
- 每个事件种类必须声明合并方式（R3、位或队列），缺则 `build()` 抛出。
- 必须提供状态读取函数，没有就拒绝构建（R2）。
- 优先级必须覆盖全部事件种类，且无重复（R8）。
- 必须声明路由键，且路由键函数不得返回空（R11）。
- 延时事件必须是已声明的事件种类，不允许延时直接指向「改状态」的函数（R5）。
- 事件处理函数的 Context 里只放读取接口与「登记事件」接口，不放可直接写聚合根状态的写入口（R1，靠类型限制）。

### 典型场景
- **订单的支付、退款、取消**：每个订单一个串行消费者；三类事件都只登记，消费者每轮重新加载订单，再交给状态机决定能不能转移；重复的支付回调合并成一个「需要看一眼」。
- **工单的多渠道更新**：客户回复、坐席操作、SLA 超时三类事件进同一个工单的消费者，超时事件只登记。
- **账户冻结与解冻**：风控通知、人工解冻、到期自动解冻按序处理，处理前先读账户当前状态，晚到的旧通知读到真实状态后无事可做。

## 6. 与其它构形的关系
- **与 S18 的区别**：S21 管一个对象上许多事件由谁、按什么顺序处理，对象的状态只在消费者里改；S18 管一个请求从提交到完成的一生，完成回调恰好一次。S18 的完成回调通常只做一件事：把结果变成一个事件登记进 S21 的消费者（内核里 hub 的 URB 完成回调正是如此，`drivers/usb/core/hub.c:773-810`）。反过来，消费者要调外部系统时，调用本身是一个 S18 请求（R12）。
- **与 statemachine**：搭配使用，分工明确。statemachine 回答「状态有哪些、哪些转移合法、守卫与动作是什么」，在 `build()` 时静态校验；S21 回答「谁来驱动它、事件按什么顺序一个个进去」。内核的状态机普查（z12 问题 2）显示一个共同缺口：转移集中在一个入口或一个 switch，由单线程或单锁串行，但没有一处有静态转移表，非法转移靠 `WARN`、日志或忽略。业务侧两个构形合用，正好补上这个缺口：S21 保证串行，statemachine 保证合法。内核里值得借鉴的一点：`tcpm_set_state_cond` 只有当状态仍是进入时的状态才转移（`drivers/usb/typec/tcpm/tcpm.c:1440-1452`），对应 statemachine 里「仅当仍在原状态才触发」的乐观校验。
- **与 S57 按时刻表触发**：由时间触发、每个计划时刻都要有去处（跑、并掉并记数、丢掉并记数）的是 S57；由事件触发、重复的合并成一次的是 S21。事件来自时刻表时看 [S57 按时刻表触发](S57-schedule-trigger.md)；它的「只留一个」和 S21 同形，多次到点合并成一次待跑。
- **与 pipeliner**：pipeliner 处理的是记录流，关心数据怎样流过各节点、怎样幂等写出；S21 处理的是单个实体上的事件序列，关心同一实体的事件不并发、不乱序。如果流里同一个键的记录必须按序处理，路由键的规则与 R11 相同，但这是借用同一条规则，不是同一个构形。
- **与 MyLuncher**：责任链是一次同步执行的多步骤；消费者取到一个事件后，在消费者里用一条责任链来处理这个事件是合理的组合，链本身不负责排队和串行。
- **常一起用的构形**：S18（完成变事件）；S16 关闸排空（R7 的停机序列就是它的实例）；S12 升级阶梯（NFS 管理器的优先级顺序看起来像阶梯，但它按依赖关系排序，不按代价递增，两者不同）。
- **容易混淆的构形**：S19 边界兑现是在同一个执行流里先记账、走到边界再统一处理，不涉及跨上下文的消费者；S20 事件通知链是产生方广播、不关心谁接收，多个接收者各自处理，没有「每个对象唯一消费者」的约束；S27 双水位背压里的后台回收线程（kswapd）与本构形只是弱同构，它的核心是水位，不是事件序列。

## 7. 给 coding agent 的约束
### 选型判据
- 业务文档要求「同一对象上的事件必须按顺序处理、不得并发」，选 S21。
- 只要求一次调用的结果恰好回来一次，选 S18；两者都要求，S18 管调用，S21 管对象。
- 对象状态由 BA 的状态图定义时，S21 与 statemachine 一起用，不要在 S21 里自己再写一套转移规则。

### 生成代码时的硬规则
1. 生产者代码只能调用 `post`/`postDelayed`，不得读取或修改聚合根状态，不得直接调用事件处理函数。
2. 事件处理函数的第一步必须是使用 `reload` 得到的最新聚合根，不得使用事件里携带的状态快照做判断。
3. 事件处理函数必须幂等：同一事件处理两次，结果与处理一次相同。
4. 定时器回调只能调用 `post`，不得改状态。
5. 每个事件种类必须声明合并方式；声明为合并型的事件，处理函数不得依赖「收到了几次」。
6. 同一个聚合根的所有事件必须使用同一个路由键，路由键的计算只有一处。
7. 消费者内不得同步等待外部调用的结果；需要调用时发起 S18 请求，结果作为新事件回来。
8. 停机只能通过 `shutdown`：它先拒绝新事件，再取消延时事件，再排空；不得在业务代码里自己丢弃队列。

### 验收办法
- 并发测试：对同一订单从多个线程同时投递支付、退款、取消，断言处理函数任何时刻只有一个在运行，且最终状态与某个合法顺序一致。
- 重复投递：同一支付回调投递三次，断言业务副作用只发生一次。
- 乱序与迟到：先投递取消再投递旧的支付通知，断言消费者读取真实状态后不回退状态。
- 超时竞争：支付回调与超时事件同时到达，断言结果由优先级决定且确定。
- 停机：在大量事件在途时调用 `shutdown`，断言之后的 `post` 被拒绝，且已登记的事件全部处理完或按声明丢弃。
- 静态检查：生产者所在的包不得依赖聚合根的写接口。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **与笔记或要点不符之处（以源码为准）**：
  - 「状态只在消费者里改，所以状态机周围不需要锁」不成立。TCPM 里 `port->lock` 是互斥锁，在 `tcpm.c` 中有 20 处加锁（本次复核），因为用户请求、PD 收包等入口也要读写状态；pciehp 用 `state_lock`（`pciehp_ctrl.c` 多处）；phylink 的 `phylink_resolve` 一次要拿三把锁（三处 `mutex_lock`，`drivers/net/phy/phylink.c:1617-1621`）。准确的说法是：事件的登记与取走用原子位或短锁，状态机本体在单消费者下运行，但仍按「所有写状态者都经队列」才可免锁来要求。
  - 「生产者不改状态」在树里有违例：`tcpm_dr_set` 在调用者线程直接调 `tcpm_set_state`（`drivers/usb/typec/tcpm/tcpm.c:6645,6686`），然后等 `swap_complete` 完成信号，这是 S18 同步外观套在 S21 上的做法；phylib 的 `phy_stop`、`phy_start` 同理，直接赋 `phydev->state`（`drivers/net/phy/phy.c:1663,1705`）。phylib 实际上是「带锁的共享状态机加延时工作项轮询」，不是单消费者，不应计入本构形的复现证据（12.6 在笔记里列为线索，这里归为近邻）。
  - 「取走与清除是一个原子动作」不是普遍事实：hub 的回调直接覆盖写位图 `event_bits[0] = bits`（`drivers/usb/core/hub.c:800`），消费者逐位 `test_bit` 再 `clear_bit`（`:5938,5758-5759`）；它靠硬件会重报端口状态、消费者重新读取来兜底。因此 R3 在业务侧比内核更严，是有意收紧。
  - z11 11.9 的「drm_sched 每个调度器一个线程」与 7.0 源码不符：它用有序工作队列，包含 `work_run_job` 与 `work_free_job` 两个工作项（`drivers/gpu/drm/scheduler/sched_main.c:345-358,1373-1374`），默认每个调度器自建有序队列，驱动也可以通过 `args->submit_wq` 传入共享队列（`:1345-1353`）；超时看门狗 `work_tdr` 在另一个队列 `timeout_wq` 上（`:409,1372`），不受这个串行保证约束，靠 `drm_sched_wqueue_stop` 先停再处理（`:1549-1554`）。
  - z21 21.4 说 NFS 状态管理器是「唯一的一个内核线程」：源码里它在第一次需要时用 `kthread_run` 创建，做完且无待处理位就退出，只有交换场景才常驻（创建见 `fs/nfs/nfs4state.c:1142-1180`，退出见 `:2683-2712` 的 `module_put_and_kthread_exit`）。z21 21.4 说本区只有一个实例，现在可以与 hub、TCPM、pciehp 对照，但 NFS 用的是「标志位加按需线程」，与前三者的「位图加工作项」略有差别。
  - 「TCPM 的转移只有一个入口」基本成立，但同一个 worker 上还有三条并行的延时通路（`vdm_state_machine`、`enable_frs`、`send_discover`，`drivers/usb/typec/tcpm/tcpm.c:1380-1409`），各有自己的定时器，只是共用同一个串行 worker。
  - z05 05.2 的后台回收守护线程主题是水位与背压，与本构形只是弱同构：每个节点一个 kswapd，唤醒参数按最大值合并，读后清零不是原子的（`mm/vmscan.c:7317-7321,7374-7380`）；不计入复现证据。
- **证据偏弱**：蓝牙命令队列、SCSI 错误处理线程只读了入队、唤醒与主循环，没有逐一核对停机路径；pciehp 的状态写入点没有全部列出，不能断定 `ctrl->state` 只在中断线程里改；NFS 位的清除时机只核对了两处。
- **业务侧**：R10、R11、R12 是迁移新增；第 5 节 Java 示意是推测，没有对照作者 statemachine 与 pipeliner 仓库的具体 API，「statemachine 在 `build()` 时静态校验」引自 `survey/z00-existing-shapes.md` 6.1 第 5 条。
- **独立核对（2026-12-14）**：引用共 109 条；改写为完整路径 2 条（`hub.h` 补全为 `drivers/usb/core/hub.h`，`nfs4_fs.h` 补全为 `fs/nfs/nfs4_fs.h`）；行号修正 4 条（`tcpm_dr_set` 的调用行由 6684 改为 6686；`hub_quiesce` 范围由 1390-1411 扩为 1390-1417，因为 `usb_kill_urb` 在第 1412 行；`hub_disconnect` 范围扩为 1797-1811；`workqueue.h` 两处范围扩到函数名所在行）；说法按源码改写 1 条（hub 停机序列里「杀完成回调、取消延时工作」按源码写成 `usb_kill_urb`、`cancel_delayed_work_sync`，并分开写 `kick_hub_wq` 与 `hub_resubmit_irq_urb` 各自检查的标志）；删除证据 0 条；补标识符 17 条；计数抽查 6 个、修正 0 个（`mutex_lock(&port->lock)` 在 `tcpm.c` 20、`tcpm_set_state(` 233、`hci_cmd_sync_queue(_once)(` 7 个 `.c`、`phydev->state = ` 在 `phy.c` 13 行、`NFS4CLNT_` 位 20 个、`mutex_lock(&ctrl->state_lock)` 在 `pciehp_ctrl.c` 9 处均吻合；其中 `tcpm_set_state(` 的「笔记计数，未复核」已改为已复跑）。未能核实：第 8 节「证据偏弱」所列各项未重读。
- **2026-12-28 查重回写**：第 6 节 S57 那条补了分界：由时间触发、每个计划时刻都要有去处的是 S57，由事件触发、重复的合并成一次的是 S21。
