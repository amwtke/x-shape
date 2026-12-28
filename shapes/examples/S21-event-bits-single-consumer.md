# S21 事件位与单消费者：源码走读

> 规格卡：[S21 事件位与单消费者](../S21-event-bits-single-consumer.md)｜源码：Linux 7.0｜实例：PCIe 热插拔控制器（pciehp）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

各处发现有事要处理时，只在一个公共的标志上置位并叫醒工人；唯一的工人一次取走全部标志挨个处理，同一件事被报多次也只处理一次。

- **生活里**：值班日志：谁发现问题都在本子上打个勾，值班员来一次看完全部处理；同一个问题被勾十次也只修一次。
- **业务里**：库存或价格变动后先标脏，由一个同步任务统一推送；配置多次变更合并成一次重载。
- **属于**：[X11 异步与延后](../X11-async-and-deferred.md)，现在不做完，记下来，由固定的地方在固定的时机做。同一个构形下的其它变体：[S18 请求对象与完成回调](../S18-request-completion.md)、[S19 边界兑现](../S19-settle-at-boundary.md)、[S57 按时刻表触发](../S57-schedule-trigger.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 `drivers/pci/hotplug/` 里的 PCIe 热插拔驱动。每个控制器（`struct controller`）有一个原子整数 `pending_events` 当事件位图；硬件中断处理函数 `pciehp_isr` 和用户经 sysfs 发出的请求都只往里置位，唯一的消费者是同一个中断的线程函数 `pciehp_ist`。读完能看到登记、取走、按优先级处理、请求方等待这四步各在哪一行。

## 1. 框架这边：固定的流程
先看生产者一侧的末尾（中断上半部），再看消费者开头、处理次序和收尾。
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:723-725 -->
```c
/* Save pending events for consumption by IRQ thread. */
atomic_or(events, &ctrl->pending_events);
return IRQ_WAKE_THREAD;
```
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:746-751 -->
```c
synchronize_hardirq(irq);
events = atomic_xchg(&ctrl->pending_events, 0);
if (!events) {
	ret = IRQ_NONE;
	goto out;
}
```
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:781-790 -->
```c
/*
 * Disable requests have higher priority than Presence Detect Changed
 * or Data Link Layer State Changed events.
 */
down_read_nested(&ctrl->reset_lock, ctrl->depth);
if (events & DISABLE_SLOT)
	pciehp_handle_disable_request(ctrl);
else if (events & (PCI_EXP_SLTSTA_PDC | PCI_EXP_SLTSTA_DLLSC))
	pciehp_handle_presence_or_link_change(ctrl, events);
up_read(&ctrl->reset_lock);
```
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:795-797 -->
```c
ctrl->ist_running = false;
wake_up(&ctrl->requester);
return ret;
```
读法：
- `atomic_or(events, &ctrl->pending_events)` 是登记，`return IRQ_WAKE_THREAD` 是唤醒；上半部到此结束，没有碰 `ctrl->state`（卡固定流程第 2 步，R1）。
- `atomic_xchg(&ctrl->pending_events, 0)` 一步取走并清零整个位图，之后到来的事件落进已清空的位图，再次触发线程（R3）。
- `if (!events)` 说明线程被唤醒但位图已空时直接退出，重复唤醒不会重复处理（R9 的消费者一侧）。
- 注释和 `if / else if` 的顺序规定了 `DISABLE_SLOT` 先于在位变化和链路变化，优先级只在这一处写出（R8）。
- 处理前面还有 `PCI_EXP_SLTSTA_ABP` 等位的判断，本页没有贴出；处理函数 `pciehp_handle_presence_or_link_change` 拿到 `events` 后，在 `drivers/pci/hotplug/pciehp_ctrl.c:271-272` 用 `pciehp_card_present` 和 `pciehp_check_link_active` 重新读真实的在位与链路状态，不以事件为准（R2）。
- 收尾处 `ctrl->ist_running = false` 加 `wake_up(&ctrl->requester)`，是通知等在 sysfs 请求里的人，下一节会看到谁在等。

## 2. 业务这边：一个实现者写了什么
这里的「实现者」是驱动自己：它声明事件种类（位的名字）、写生产者入口、写每类事件的处理函数。
<!-- src: drivers/pci/hotplug/pciehp.h:153-154 -->
```c
#define DISABLE_SLOT		(1 << 16)
#define RERUN_ISR		(1 << 17)
```
<!-- src: drivers/pci/hotplug/pciehp_ctrl.c:141-146 -->
```c
void pciehp_request(struct controller *ctrl, int action)
{
	atomic_or(action, &ctrl->pending_events);
	if (!pciehp_poll_mode)
		irq_wake_thread(ctrl->pcie->irq, ctrl);
}
```
<!-- src: drivers/pci/hotplug/pciehp_ctrl.c:217-230 -->
```c
void pciehp_handle_disable_request(struct controller *ctrl)
{
	mutex_lock(&ctrl->state_lock);
	switch (ctrl->state) {
	case BLINKINGON_STATE:
	case BLINKINGOFF_STATE:
		cancel_delayed_work(&ctrl->button_work);
		break;
	}
	ctrl->state = POWEROFF_STATE;
	mutex_unlock(&ctrl->state_lock);

	ctrl->request_result = pciehp_disable_slot(ctrl, SAFE_REMOVAL);
}
```
<!-- src: drivers/pci/hotplug/pciehp_ctrl.c:441-445 -->
```c
pciehp_request(ctrl, DISABLE_SLOT);
wait_event(ctrl->requester,
	   !atomic_read(&ctrl->pending_events) &&
	   !ctrl->ist_running);
return ctrl->request_result;
```
读法：
- `DISABLE_SLOT` 和 `RERUN_ISR` 是驱动加的两个事件种类，位号 16、17 放在 16 位的 Slot Status 寄存器位之上，所以硬件事件和软件请求共用同一个 `pending_events`（扩展点「事件种类」）。
- `pciehp_request` 是用户请求走的生产者入口：只做 `atomic_or` 和 `irq_wake_thread`，与上半部登记硬件事件是同一种动作（R1）。
- `pciehp_handle_disable_request` 是「事件处理函数」扩展点的一个实现：改 `ctrl->state` 要在 `state_lock` 内，转移到 `POWEROFF_STATE` 后才调 `pciehp_disable_slot`，结果存进 `ctrl->request_result`。
- 第四块出自 `pciehp_sysfs_disable_slot`：请求方登记 `DISABLE_SLOT` 后在 `ctrl->requester` 上 `wait_event`，条件是位图为空且 `ist_running` 为假，也就是消费者已经处理完，再读 `request_result`。这是第 1 节 `wake_up(&ctrl->requester)` 的另一端。

## 3. 检查：写错了谁来拦
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:70-71 -->
```c
retval = request_threaded_irq(irq, pciehp_isr, pciehp_ist,
			      IRQF_SHARED, "pciehp", ctrl);
```
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:806-810 -->
```c
while (!kthread_should_stop()) {
	/* poll for interrupt events or user requests */
	while (pciehp_isr(IRQ_NOTCONNECTED, ctrl) == IRQ_WAKE_THREAD ||
	       atomic_read(&ctrl->pending_events))
		pciehp_ist(IRQ_NOTCONNECTED, ctrl);
```
<!-- src: drivers/pci/hotplug/pciehp_hpc.c:78-84 -->
```c
static inline void pciehp_free_irq(struct controller *ctrl)
{
	if (pciehp_poll_mode)
		kthread_stop(ctrl->poll_thread);
	else
		free_irq(ctrl->pcie->irq, ctrl);
}
```
读法：
- 「同一时刻只有一个消费者」在这里不是驱动自己写的锁，而是靠注册方式：`request_threaded_irq` 把 `pciehp_ist` 登记成这个中断的线程函数，上半部 `pciehp_isr` 返回 `IRQ_WAKE_THREAD` 才唤醒它（R4，执行器保证）。
- 轮询模式下没有中断，`pciehp_poll` 是唯一的内核线程，在循环里自己调 `pciehp_ist`，条件含 `atomic_read(&ctrl->pending_events)`，用户请求也会被它取走。同一个消费者函数在两种驱动方式下都是单个调用者。
- `pciehp_free_irq` 在轮询模式 `kthread_stop`、中断模式 `free_irq`，停机时把消费者这一端撤掉；这段里没有「先拦生产者再取消定时器」的三步顺序，这一点（R7）在 pciehp 里本页没有摘到，只能说停止消费者有这一个入口。
- R1（生产者不改状态）、R2（重新读状态）在这个驱动里没有编译期或运行期的检查，写错了只会表现为状态错乱，这两条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：对象内嵌事件区、唤醒句柄、状态 | `drivers/pci/hotplug/pciehp_hpc.c:724` 的 `pending_events`；状态是 `ctrl->state`（`pciehp_ctrl.c:219-227`） |
| 固定流程 2：生产者登记并唤醒 | `pciehp_hpc.c:723-725` 的 `atomic_or`（`pciehp_isr` 末尾）；`pciehp_ctrl.c:141-146` 的 `pciehp_request` |
| 固定流程 3：执行器保证单消费者 | `pciehp_hpc.c:70-71` 的 `request_threaded_irq`；轮询模式 `:806-810` 的 `kthread_should_stop` 循环（`pciehp_poll` 里） |
| 固定流程 4：整体取走、固定优先级、重读状态 | `pciehp_hpc.c:747` 的 `atomic_xchg`；`:786-789` 的分支；`pciehp_ctrl.c:271-272` 重读 |
| 扩展点：事件种类 | `pciehp.h:153-154` 的 `DISABLE_SLOT`、`RERUN_ISR` |
| 扩展点：事件处理函数 | `pciehp_ctrl.c:217-230` 的 `pciehp_handle_disable_request` |
| R3 取走与清除原子 | `pciehp_hpc.c:747` |
| R8 优先级只在一处 | `pciehp_hpc.c:781-790` |
| R1、R2 | 只靠约定，本页未见检查 |
| 固定流程 6：停机 | `pciehp_hpc.c:78-84` 的 `pciehp_free_irq`，只摘到撤掉消费者一步 |

## 5. 再看一处：USB Type-C 的 TCPM
<!-- src: drivers/usb/typec/tcpm/tcpm.c:6515-6521 -->
```c
void tcpm_cc_change(struct tcpm_port *port)
{
	spin_lock(&port->pd_event_lock);
	port->pd_events |= TCPM_CC_EVENT;
	spin_unlock(&port->pd_event_lock);
	kthread_queue_work(port->wq, &port->event_work);
}
```
<!-- src: drivers/usb/typec/tcpm/tcpm.c:6440-6446 -->
```c
spin_lock(&port->pd_event_lock);
while (port->pd_events) {
	events = port->pd_events;
	port->pd_events = 0;
	spin_unlock(&port->pd_event_lock);
	if (events & TCPM_RESET_EVENT)
		_tcpm_pd_hard_reset(port);
```
和 pciehp 相同的地方：生产者置位再排队，消费者整体取走并清零，处理时重新读硬件（`drivers/usb/typec/tcpm/tcpm.c:6468` 的 `get_cc`）。不同的地方：位图由自旋锁 `pd_event_lock` 保护而不是原子整数，消费者是专属的 `kthread_queue_work` 工作线程，不是中断线程。
