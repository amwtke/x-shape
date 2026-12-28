# S19 边界兑现：源码走读

> 规格卡：[S19 边界兑现](../S19-settle-at-boundary.md)｜源码：Linux 7.0｜实例：`task_work` 与返回用户态的边界（`fput` 作为登记者）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

当下不方便做的事只记一笔，等流程走到一个固定的安全点（事务提交后、请求返回前），由框架统一去做。

- **生活里**：报销：平时只攒票据，月底统一提交。
- **业务里**：事务提交成功后再发短信、发消息、清缓存；一次请求里多次修改同一对象，最后统一落库一次。
- **属于**：[X11 异步与延后](../X11-async-and-deferred.md)，现在不做完，记下来，由固定的地方在固定的时机做。同一个构形下的其它变体：[S18 请求对象与完成回调](../S18-request-completion.md)、[S21 事件位与单消费者](../S21-event-bits-single-consumer.md)、[S57 按时刻表触发](../S57-schedule-trigger.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
发生点是任何不适合当场做事的内核路径，边界是线程返回用户态的那一刻，记录载体是 `struct callback_head`。引擎是 `kernel/task_work.c` 的 `task_work_add` 与 `task_work_run`，加上 `kernel/entry/common.c` 的返回用户态循环；这一页用 `fs/file_table.c` 的 `fput` 做登记者，它把最后一次释放文件推迟到边界。读完能看到只记一笔的登记、置位让目标流走到边界、循环到清空、放宽上下文，以及登记失败时的回退。

## 1. 框架这边：固定的流程
记一笔，然后给目标流打标志：
<!-- src: kernel/task_work.c:73-78 -->
```c
head = READ_ONCE(task->task_works);
do {
	if (unlikely(head == &work_exited))
		return -ESRCH;
	work->next = head;
} while (!try_cmpxchg(&task->task_works, &head, work));
```
<!-- src: kernel/task_work.c:80-85 -->
```c
switch (notify) {
case TWA_NONE:
	break;
case TWA_RESUME:
	set_notify_resume(task);
	break;
```
<!-- src: include/linux/resume_user_mode.h:21-25 -->
```c
static inline void set_notify_resume(struct task_struct *task)
{
	if (!test_and_set_tsk_thread_flag(task, TIF_NOTIFY_RESUME))
		kick_process(task);
}
```
边界点：返回用户态的循环，以及循环里调用的兑现入口：
<!-- src: kernel/entry/common.c:48-50 -->
```c
while (ti_work & EXIT_TO_USER_MODE_WORK_LOOP) {

	local_irq_enable_exit_to_user(ti_work);
```
<!-- src: kernel/entry/common.c:66-67 -->
```c
if (ti_work & _TIF_NOTIFY_RESUME)
	resume_user_mode_work(regs);
```
<!-- src: kernel/entry/common.c:82-83 -->
```c
	ti_work = read_thread_flags();
}
```
<!-- src: include/linux/resume_user_mode.h:43-50 -->
```c
clear_thread_flag(TIF_NOTIFY_RESUME);
/*
 * This barrier pairs with task_work_add()->set_notify_resume() after
 * hlist_add_head(task->task_works);
 */
smp_mb__after_atomic();
if (unlikely(task_work_pending(current)))
	task_work_run();
```
兑现入口 `task_work_run` 的循环：
<!-- src: kernel/task_work.c:205-222 -->
```c
for (;;) {
	/*
	 * work->func() can do task_work_add(), do not set
	 * work_exited unless the list is empty.
	 */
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

	if (!work)
		break;
```
<!-- src: kernel/task_work.c:231-236 -->
```c
do {
	next = work->next;
	work->func(work);
	work = next;
	cond_resched();
} while (work);
```
读法：
- `task_work_add` 里登记只有一个 `try_cmpxchg` 头插，不分配内存、不睡眠、不调业务函数（S19-R1）；目标已退出时 `head == &work_exited` 返回 `-ESRCH`，调用方必须有回退（S19-R2）。
- `switch (notify)` 的 `TWA_RESUME` 分支调 `set_notify_resume`，后者用 `test_and_set_tsk_thread_flag` 置 `TIF_NOTIFY_RESUME`，已置位就不重复打断，同一标志位的重复置位合并（S19-R8，固定流程第 1 步）。
- 边界在 `__exit_to_user_mode_loop`：`while (ti_work & EXIT_TO_USER_MODE_WORK_LOOP)` 先 `local_irq_enable_exit_to_user`（放宽上下文，S19-R5），看到 `_TIF_NOTIFY_RESUME` 就调 `resume_user_mode_work`；末尾 `ti_work = read_thread_flags()` 重读标志，处理期间新置的位会让循环再走一圈（S19-R4，固定流程第 3 步）。
- `resume_user_mode_work` 先清 `TIF_NOTIFY_RESUME`，注释写明 barrier 与 `task_work_add()` 配对，之后才 `task_work_run`。
- `task_work_run` 的 `for (;;)` 里注释写明 `work->func()` 可以再 `task_work_add()`，所以只有链为空才 `break`；任务在退出（`PF_EXITING`）时用 `&work_exited` 哨兵换掉链头，之后的登记返回 `-ESRCH`。
- 摘下整条链后逐项调 `work->func(work)`，每项之后 `cond_resched()`，这一层没有个数预算，处理到空为止。

## 2. 业务这边：一个实现者写了什么
最后一次 `fput` 不当场释放文件，而是登记一项到边界：
<!-- src: fs/file_table.c:495-498 -->
```c
static void ____fput(struct callback_head *work)
{
	__fput(container_of(work, struct file, f_task_work));
}
```
<!-- src: fs/file_table.c:528-540 -->
```c
if (likely(!in_interrupt() && !(task->flags & PF_KTHREAD))) {
	init_task_work(&file->f_task_work, ____fput);
	if (!task_work_add(task, &file->f_task_work, TWA_RESUME))
		return;
	/*
	 * After this task has run exit_task_work(),
	 * task_work_add() will fail.  Fall through to delayed
	 * fput to avoid leaking *file.
	 */
}

if (llist_add(&file->f_llist, &delayed_fput_list))
	schedule_delayed_work(&delayed_fput_work, 1);
```
读法：
- 记录的载体是嵌在宿主对象里的 `file->f_task_work`，登记时不需要分配内存（扩展点「记录的载体」）。
- 边界处理函数是 `____fput`，签名固定为只收一个 `struct callback_head *`，靠 `container_of` 找回 `struct file`（扩展点「边界处理函数」）。
- 通知方式写成 `TWA_RESUME`，即下次返回用户态时处理（扩展点「通知方式」）。
- 目标流已退出时 `task_work_add` 返回非零，注释写明这时落到 `delayed_fput`，用 `llist_add` 加延迟工作兜底，这就是扩展点「目标流已退出时的回退」（S19-R2）。
- 在中断里或内核线程里不登记到任务边界（`in_interrupt()`、`PF_KTHREAD` 的判断），直接走 `llist_add` 加延迟工作的路径。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/irq-entry-common.h:219-219 -->
```c
lockdep_assert_irqs_disabled();
```
<!-- src: include/linux/irq-entry-common.h:224-226 -->
```c
ti_work = read_thread_flags();
if (unlikely(ti_work & EXIT_TO_USER_MODE_WORK))
	ti_work = exit_to_user_mode_loop(regs, ti_work);
```
<!-- src: mm/memcontrol.c:2530-2531 -->
```c
current->memcg_nr_pages_over_high += batch;
set_notify_resume(current);
```
<!-- src: mm/memcontrol.c:2543-2546 -->
```c
if (current->memcg_nr_pages_over_high > MEMCG_CHARGE_BATCH &&
    !(current->flags & PF_MEMALLOC) &&
    gfpflags_allow_blocking(gfp_mask))
	__mem_cgroup_handle_over_high(gfp_mask);
```
读法：
- 边界的集合是封闭的：`EXIT_TO_USER_MODE_WORK` 在 `include/linux/irq-entry-common.h:30-34` 集中定义成一组 `_TIF_*` 位，登记方只能置已有的位，新增一类待办要改这个掩码（S19-R3）。入口处的 `lockdep_assert_irqs_disabled()` 由 lockdep 检查进入边界判断时中断是关的。
- `mm/memcontrol.c` 的 `memcg_nr_pages_over_high` 累加加 `set_notify_resume(current)` 是登记，只记一笔；紧接着的第二段是兜底：欠账超过 `MEMCG_CHARGE_BATCH` 且 `gfpflags_allow_blocking` 时，当场同步偿还一部分（S19-R7）。这个阈值是常量，没有检查，这一条只靠约定。
- 登记点「不得睡眠、不得调业务逻辑」（S19-R1）这个要求在摘录里没有静态检查，这一条只靠约定；`____fput` 这类处理函数的签名只给记录自身。
- 引擎没有给 `task_work_run` 设个数预算，预算（S19-R6）在网络收包和 RCU 里才有，见 `net/core/dev.c` 和 `kernel/rcu/tree.c`，本页不摘。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：记一笔 | `kernel/task_work.c:59` 的 `task_work_add`，头插在 `:73-78` 的 `try_cmpxchg` |
| 固定流程：打「有活待做」标志 | `include/linux/resume_user_mode.h:21` 的 `set_notify_resume` |
| 固定流程：边界点由引擎拥有 | `kernel/entry/common.c:41` 的 `__exit_to_user_mode_loop` |
| 固定流程：循环到清空 | `kernel/task_work.c:205` 的 `for (;;)`；`kernel/entry/common.c:82` 的 `read_thread_flags` |
| 固定流程：宽松上下文 | `kernel/entry/common.c:50` 的 `local_irq_enable_exit_to_user` |
| 固定流程：欠账兜底 | `mm/memcontrol.c:2543-2546` 的 `MEMCG_CHARGE_BATCH` 判断 |
| 扩展点：记录载体、处理函数、通知方式 | `fs/file_table.c:529-530` 的 `init_task_work`、`task_work_add` |
| S19-R2 登记失败有回退 | `kernel/task_work.c:75-76` 的 `-ESRCH`；`fs/file_table.c:539` 的 `llist_add` |
| S19-R3 封闭的待办集合 | `include/linux/irq-entry-common.h:30` 的 `EXIT_TO_USER_MODE_WORK` |
| S19-R8 重复登记合并 | `include/linux/resume_user_mode.h:23` 的 `test_and_set_tsk_thread_flag` |
