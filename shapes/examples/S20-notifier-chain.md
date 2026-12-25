# S20 事件通知链：源码走读

> 规格卡：[S20 事件通知链](../S20-notifier-chain.md)｜源码：Linux 7.0｜实例：通用通知链 `kernel/notifier.c`，生产者是模块加载，订阅者是 `jump_label` 的模块回调
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一方只管宣布「发生了什么」，不知道谁在听；想知道的各自订阅，框架按登记的次序挨个通知。

- **生活里**：公告栏：贴公告的人不用知道谁会来看。
- **业务里**：订单支付成功后，积分、短信、数据统计各自订阅这个事件，下单的代码不用改。
- **属于**：[X12 钩子](../X12-hooks.md)，主流程在固定的点上调用别人登记的回调：通知，或者拦截。同一个构形下的其它变体：[S22 钩子点与裁决栈](../S22-hook-verdict-stack.md)、[S41 同接口套层](../S41-wrapper-stack.md)、[S43 先缺省后定制](../S43-defaults-then-customize.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
引擎是 `kernel/notifier.c`：登记、按优先级插入、顺次调用、带回滚的 robust 调用。生产者是模块加载路径 `kernel/module/main.c`，它用 `MODULE_STATE_COMING` 和 `MODULE_STATE_GOING` 成对调用；订阅者是 `kernel/jump_label.c` 里的 `jump_label_module_notify`。读完能看到登记时的判重与优先级、返回值协议、否决后只对成功的前缀发回滚事件，以及哪些约束是类型或运行期强制的、哪些只靠约定。

## 1. 框架这边：固定的流程
登记：判重，按优先级降序找位置。
<!-- src: kernel/notifier.c:21-36 -->
```c
while ((*nl) != NULL) {
	if (unlikely((*nl) == n)) {
		WARN(1, "notifier callback %ps already registered",
		     n->notifier_call);
		return -EEXIST;
	}
	if (n->priority > (*nl)->priority)
		break;
	if (n->priority == (*nl)->priority && unique_priority)
		return -EBUSY;
	nl = &((*nl)->next);
}
n->next = *nl;
rcu_assign_pointer(*nl, n);
trace_notifier_register((void *)n->notifier_call);
return 0;
```
调用：顺次调每个回调，带停止位就退出并把该值交回。
<!-- src: kernel/notifier.c:84-95 -->
```c
	trace_notifier_run((void *)nb->notifier_call);
	ret = nb->notifier_call(nb, val, v);

	if (nr_calls)
		(*nr_calls)++;

	if (ret & NOTIFY_STOP_MASK)
		break;
	nb = next_nb;
	nr_to_call--;
}
return ret;
```
带回滚的调用：
<!-- src: kernel/notifier.c:114-125 -->
```c
static int notifier_call_chain_robust(struct notifier_block **nl,
				     unsigned long val_up, unsigned long val_down,
				     void *v)
{
	int ret, nr = 0;

	ret = notifier_call_chain(nl, val_up, v, -1, &nr);
	if (ret & NOTIFY_STOP_MASK)
		notifier_call_chain(nl, val_down, v, nr-1, NULL);

	return ret;
}
```
返回值协议与错误码的包装：
<!-- src: include/linux/notifier.h:185-188 -->
```c
#define NOTIFY_DONE		0x0000		/* Don't care */
#define NOTIFY_OK		0x0001		/* Suits me */
#define NOTIFY_STOP_MASK	0x8000		/* Don't call further */
#define NOTIFY_BAD		(NOTIFY_STOP_MASK|0x0002)
```
<!-- src: include/linux/notifier.h:196-202 -->
```c
static inline int notifier_from_errno(int err)
{
	if (err)
		return NOTIFY_STOP_MASK | (NOTIFY_OK - err);

	return NOTIFY_OK;
}
```
生产者的调用点：
<!-- src: kernel/module/main.c:3293-3295 -->
```c
err = blocking_notifier_call_chain_robust(&module_notify_list,
		MODULE_STATE_COMING, MODULE_STATE_GOING, mod);
err = notifier_to_errno(err);
```
读法：
- 登记里 `(*nl) == n` 时 `WARN` 并返回 `-EEXIST`，同一节点重复登记被拒绝；`n->priority > (*nl)->priority` 才 `break`，所以优先级降序，同级按先登记在前；`unique_priority` 为真且同级时返回 `-EBUSY`（固定流程第 2 步）。
- 调用循环里 `ret & NOTIFY_STOP_MASK` 为真就 `break`，把当前返回值交回生产者；`nr_calls` 在回调返回之后才加一（固定流程第 3 步）。
- `notifier_call_chain_robust` 先用 `val_up` 调整条链，带停止位时再用 `val_down` 调 `nr-1` 个，`nr` 含否决者，所以回滚只发给成功的前缀，不含否决者本身（R4，固定流程第 5 步）。
- 返回值只有 `NOTIFY_DONE`、`NOTIFY_OK`、停止位和 `NOTIFY_BAD` 几种；`notifier_from_errno` 把错误码包进返回值，生产者用 `notifier_to_errno` 取回（R2，固定流程第 4 步）。
- 模块加载的生产者把 `MODULE_STATE_COMING` 与 `MODULE_STATE_GOING` 作为一对传入，`MODULE_STATE_GOING` 就是 `COMING` 被否决时的回滚事件（R4）。

## 2. 业务这边：一个实现者写了什么
`jump_label` 对模块的 `COMING` 和 `GOING` 各做一件事：
<!-- src: kernel/jump_label.c:826-846 -->
```c
jump_label_module_notify(struct notifier_block *self, unsigned long val,
			 void *data)
{
	struct module *mod = data;
	int ret = 0;

	cpus_read_lock();
	jump_label_lock();

	switch (val) {
	case MODULE_STATE_COMING:
		ret = jump_label_add_module(mod);
		if (ret) {
			WARN(1, "Failed to allocate memory: jump_label may not work properly.\n");
			jump_label_del_module(mod);
		}
		break;
	case MODULE_STATE_GOING:
		jump_label_del_module(mod);
		break;
	}
```
<!-- src: kernel/jump_label.c:851-851 -->
```c
return notifier_from_errno(ret);
```
<!-- src: kernel/jump_label.c:854-863 -->
```c
static struct notifier_block jump_label_module_nb = {
	.notifier_call = jump_label_module_notify,
	.priority = 1, /* higher than tracepoints */
};

static __init int jump_label_init_module(void)
{
	return register_module_notifier(&jump_label_module_nb);
}
early_initcall(jump_label_init_module);
```
读法：
- `struct notifier_block` 里实现者只填两项：`.notifier_call` 是回调扩展点，`.priority = 1` 是优先级扩展点，注释写明要排在 tracepoint 之前。
- 回调的参数是 `(self, val, data)`，`val` 是事件，`data` 在这里是 `struct module *`，由事件集合约定载荷类型。
- 回调里 `switch (val)` 自己按事件分支，引擎不替它过滤；两个 `case` 分别处理 `MODULE_STATE_COMING` 和 `MODULE_STATE_GOING`。
- `COMING` 里 `jump_label_add_module` 失败时，回调自己 `jump_label_del_module(mod)` 清理自己的中途状态，再用 `notifier_from_errno(ret)` 把错误码交给引擎，这样生产者收到停止位，会对前缀发 `GOING`。
- 登记在 `jump_label_init_module` 里由订阅者自己做，生产者不认识它。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/notifier.h:60-72 -->
```c
struct atomic_notifier_head {
	spinlock_t lock;
	struct notifier_block __rcu *head;
};

struct blocking_notifier_head {
	struct rw_semaphore rwsem;
	struct notifier_block __rcu *head;
};

struct raw_notifier_head {
	struct notifier_block __rcu *head;
};
```
<!-- src: include/linux/notifier.h:178-181 -->
```c
extern int blocking_notifier_call_chain_robust(struct blocking_notifier_head *nh,
		unsigned long val_up, unsigned long val_down, void *v);
extern int raw_notifier_call_chain_robust(struct raw_notifier_head *nh,
		unsigned long val_up, unsigned long val_down, void *v);
```
<!-- src: kernel/cpu_pm.c:17-20 -->
```c
 * atomic_notifiers use a spinlock_t, which can block under PREEMPT_RT.
 * Notifications for cpu_pm will be issued by the idle task itself, which can
 * never block, IOW it requires using a raw_spinlock_t.
 */
```
读法：
- 链头是四种互不相同的结构（这里摘了三种），登记和调用函数的参数类型绑定链头类型，把 `struct raw_notifier_head` 传给 `blocking_notifier_*` 函数无法编译（R8）。
- robust 调用只声明了 `blocking` 和 `raw` 两个版本，原子链和 SRCU 链没有，由 API 缺失保证两次调用之间链不变（R5，`kernel/notifier.c:108-110` 的 `NOTE` 注释说明回滚需要「exact same notifier callbacks」）。
- `kernel/cpu_pm.c` 的注释说明为什么选 raw 链：idle 任务不能阻塞，所以不能用在 PREEMPT_RT 下会睡眠的自旋锁（R8）；选型是否正确没有机器检查。
- 登记重复由第 1 节的 `WARN` 加 `-EEXIST` 挡住，同优先级冲突只有 `_unique_prio` 变体用 `-EBUSY` 挡住（R7）。
- 「不认识的事件返回 `NOTIFY_DONE`」这一条只靠约定（R3）：本页的 `jump_label_module_notify` 对其他事件走完 `switch` 后，`ret` 还是 0，`notifier_from_errno(0)` 返回 `NOTIFY_OK`，引擎不会拦。
- 回调返回 `int`，类型上不限制取值，返回值要用协议值这一条也只靠约定（R2）。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：有类型的链 | `include/linux/notifier.h:60` 的 `struct atomic_notifier_head` 等链头 |
| 固定流程：登记 | `kernel/notifier.c:17` 的 `notifier_chain_register`，`-EEXIST` 在 `:25` |
| 固定流程：调用整条链 | `kernel/notifier.c:65` 的 `notifier_call_chain`，`:90` 的 `NOTIFY_STOP_MASK` 判断 |
| 固定流程：robust 回滚 | `kernel/notifier.c:114` 的 `notifier_call_chain_robust`，回滚调用带 `nr-1` |
| 固定流程：协议返回值 | `include/linux/notifier.h:185` 的 `NOTIFY_DONE` 等宏，`:196` 的 `notifier_from_errno` |
| 扩展点：回调与优先级 | `kernel/jump_label.c:854-857` 的 `jump_label_module_nb` |
| 扩展点：事前事件与回滚事件 | `kernel/module/main.c:3293-3294` 的 `MODULE_STATE_COMING`、`MODULE_STATE_GOING` |
| R3 不认识的事件返回不关心 | 只靠约定，本例 `kernel/jump_label.c:851` 的 `notifier_from_errno(ret)` 对其他事件返回 `NOTIFY_OK` |
| R5 两次调用之间链不变 | `kernel/notifier.c:108-110` 的 `NOTE`；`include/linux/notifier.h:178` 只给 blocking、raw 提供 robust |
| R8 链的类型按上下文选 | `kernel/cpu_pm.c:21` 的 `cpu_pm_notifier` 用 raw 链头 |

## 5. 再看一处
`mm/mmu_notifier.c` 的 start 失败后补发 end，是「成对事件加回滚」的另一种写法，没有走通用通知链：
<!-- src: mm/mmu_notifier.c:501-515 -->
```c
if (ret) {
	/*
	 * Must be non-blocking to get here.  If there are multiple
	 * notifiers and one or more failed start, any that succeeded
	 * start are expecting their end to be called.  Do so now.
	 */
	hlist_for_each_entry_rcu(subscription, &subscriptions->list,
				 hlist, srcu_read_lock_held(&srcu)) {
		if (!subscription->ops->invalidate_range_end)
			continue;

		subscription->ops->invalidate_range_end(subscription,
							range);
	}
}
```
相同处：start 被否决后，已经收到事前事件的订阅者会收到配对的收尾事件。不同处：这里对所有实现了 `invalidate_range_end` 的订阅者补发，不像 `notifier_call_chain_robust` 那样排除否决者；`mm/mmu_notifier.c:495` 的 `WARN_ON(ops->invalidate_range_end)` 在运行期禁止会让 start 失败的订阅者同时实现 end。
