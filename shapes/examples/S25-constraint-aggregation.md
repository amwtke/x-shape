# S25 约束聚合：源码走读

> 规格卡：[S25 约束聚合](../S25-constraint-aggregation.md)｜源码：Linux 7.0｜实例：PM QoS 的 CPU 延迟约束
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

多方对同一个参数各提要求，框架取最严的作为生效值。谁提的要求谁负责撤，撤了框架自动重算。

- **生活里**：合租房的空调温度：每人报一个能接受的范围，取大家都能接受的那一段。
- **业务里**：同一接口的限流值同时受平台、商户、活动三方约束，取最小；订单被风控、客服、仓库任何一方挂起，就不能发货。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S27 双水位背压](../S27-watermark-backpressure.md)、[S47 按键限速](../S47-rate-limit.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S49 硬上限](../S49-hard-cap.md)、[S51 按权重分配](../S51-weighted-share.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是电源管理的 PM QoS：多个驱动各持一个 `struct pm_qos_request`，对「系统允许的 CPU 唤醒延迟」这一个共享的量提出上限，引擎取最小值作为生效值，只在值变化时才通知。扩展点的实现者取 `drivers/spi/spi-fsl-qspi.c` 里一个很短的 SPI 控制器驱动。读完能看到：聚合函数、唯一的更新入口、驱动如何登记和撤销请求，以及写错时的 `WARN`。

## 1. 框架这边：固定的流程
<!-- src: kernel/power/qos.c:58-74 -->
```c
static int pm_qos_get_value(struct pm_qos_constraints *c)
{
	if (plist_head_empty(&c->list))
		return c->no_constraint_value;

	switch (c->type) {
	case PM_QOS_MIN:
		return plist_first(&c->list)->prio;

	case PM_QOS_MAX:
		return plist_last(&c->list)->prio;

	default:
		WARN(1, "Unknown PM QoS type in %s\n", __func__);
		return PM_QOS_DEFAULT_VALUE;
	}
}
```
<!-- src: kernel/power/qos.c:104-110 -->
```c
spin_lock_irqsave(&pm_qos_lock, flags);

prev_value = pm_qos_get_value(c);
if (value == PM_QOS_DEFAULT_VALUE)
	new_value = c->default_value;
else
	new_value = value;
```
<!-- src: kernel/power/qos.c:112-126 -->
```c
switch (action) {
case PM_QOS_REMOVE_REQ:
	plist_del(node, &c->list);
	break;
case PM_QOS_UPDATE_REQ:
	/*
	 * To change the list, atomically remove, reinit with new value
	 * and add, then see if the aggregate has changed.
	 */
	plist_del(node, &c->list);
	fallthrough;
case PM_QOS_ADD_REQ:
	plist_node_init(node, new_value);
	plist_add(node, &c->list);
	break;
```
<!-- src: kernel/power/qos.c:132-145 -->
```c
curr_value = pm_qos_get_value(c);
pm_qos_set_value(c, curr_value);

spin_unlock_irqrestore(&pm_qos_lock, flags);

trace_pm_qos_update_target(action, prev_value, curr_value);

if (prev_value == curr_value)
	return 0;

if (c->notifiers)
	blocking_notifier_call_chain(c->notifiers, curr_value, NULL);

return 1;
```
读法：
- 后三块都在 `pm_qos_update_target` 函数体内（定义在 `kernel/power/qos.c:98`），增、改、撤共用这一个入口，对应固定流程第 3 步；加锁和解锁在同一个函数里，`prev_value` 和 `curr_value` 都在这段临界区前后算出。
- `pm_qos_get_value` 的第一个 `if` 返回 `c->no_constraint_value`，是 R8 的无约束值；`case PM_QOS_MIN` 取 `plist_first`，`case PM_QOS_MAX` 取 `plist_last`，容器按值有序，所以结果与登记顺序无关（R2）。
- `default:` 分支的 `WARN` 是 R2 的运行期强制：类型字段不是这两种就报警并返回缺省值。
- `value == PM_QOS_DEFAULT_VALUE` 时用 `c->default_value`，这是「请求值」扩展点里传入缺省标记的处理。
- `PM_QOS_UPDATE_REQ` 先 `plist_del` 再落入 `PM_QOS_ADD_REQ` 重新插入，改请求等于撤掉旧值再登记新值，之后统一重算。
- `if (prev_value == curr_value) return 0;` 是 R7：值没变就不通知；`c->notifiers` 是可选的变化响应扩展点，返回 1 表示生效值变了。

## 2. 业务这边：一个实现者写了什么
先看约束对象怎么定义，再看 SPI 控制器驱动怎么登记和撤销请求。
<!-- src: kernel/power/qos.c:215-221 -->
```c
static struct pm_qos_constraints cpu_latency_constraints = {
	.list = PLIST_HEAD_INIT(cpu_latency_constraints.list),
	.target_value = PM_QOS_CPU_LATENCY_DEFAULT_VALUE,
	.default_value = PM_QOS_CPU_LATENCY_DEFAULT_VALUE,
	.no_constraint_value = PM_QOS_CPU_LATENCY_DEFAULT_VALUE,
	.type = PM_QOS_MIN,
};
```
<!-- src: drivers/spi/spi-fsl-qspi.c:494-521 -->
```c
static int fsl_qspi_clk_prep_enable(struct fsl_qspi *q)
{
	int ret;

	ret = clk_prepare_enable(q->clk_en);
	if (ret)
		return ret;

	ret = clk_prepare_enable(q->clk);
	if (ret) {
		clk_disable_unprepare(q->clk_en);
		return ret;
	}

	if (needs_wakeup_wait_mode(q))
		cpu_latency_qos_add_request(&q->pm_qos_req, 0);

	return 0;
}

static void fsl_qspi_clk_disable_unprep(struct fsl_qspi *q)
{
	if (needs_wakeup_wait_mode(q))
		cpu_latency_qos_remove_request(&q->pm_qos_req);

	clk_disable_unprepare(q->clk);
	clk_disable_unprepare(q->clk_en);
}
```
读法：
- 约束类型、缺省值和无约束值都在这一个初始化表里声明一次：`.type = PM_QOS_MIN` 表示延迟是上限、取最小；`.no_constraint_value` 对应 R8。
- 请求句柄 `q->pm_qos_req` 放在驱动自己的 `struct fsl_qspi` 里（`drivers/spi/spi-fsl-qspi.c:289` 的 `struct pm_qos_request pm_qos_req;`），每个请求方各持一份，对应 R1。
- `cpu_latency_qos_add_request(&q->pm_qos_req, 0)` 提出的请求值是 0，即不允许进入有唤醒延迟的空闲状态；驱动没有读也没有写生效值。
- 添加放在时钟使能函数里、撤销放在时钟关闭函数里，两处都以 `needs_wakeup_wait_mode(q)` 为条件，请求的生命周期与时钟的开关绑在一起。
- 驱动不接触 `cpu_latency_constraints`，也不接触 `pm_qos_update_target`，R3 说的「资源只由引擎设置」在这里表现为驱动只持有句柄。

## 3. 检查：写错了谁来拦
<!-- src: kernel/power/qos.c:269-283 -->
```c
void cpu_latency_qos_add_request(struct pm_qos_request *req, s32 value)
{
	if (!req || cpu_latency_qos_value_invalid(value))
		return;

	if (cpu_latency_qos_request_active(req)) {
		WARN(1, KERN_ERR "%s called for already added request\n", __func__);
		return;
	}

	trace_pm_qos_add_request(value);

	req->qos = &cpu_latency_constraints;
	cpu_latency_qos_apply(req, PM_QOS_ADD_REQ, value);
}
```
<!-- src: kernel/power/qos.c:300-303 -->
```c
if (!cpu_latency_qos_request_active(req)) {
	WARN(1, KERN_ERR "%s called for unknown object\n", __func__);
	return;
}
```
<!-- src: include/linux/pm_qos.h:41-45 -->
```c
enum pm_qos_type {
	PM_QOS_UNITIALIZED,
	PM_QOS_MAX,		/* return the largest value */
	PM_QOS_MIN,		/* return the smallest value */
};
```
读法：
- 第一块的 `cpu_latency_qos_request_active(req)` 为真时 `WARN` 并返回，挡住同一个句柄被重复登记；第二块是 `cpu_latency_qos_update_request`（`kernel/power/qos.c:295`）里的同类检查，挡住对未登记句柄的修改，都属 R1。这类检查只是运行期告警，不阻止编译。
- `req->qos = &cpu_latency_constraints;` 把句柄指向约束对象，`cpu_latency_qos_request_active` 正是用 `req->qos == &cpu_latency_constraints`（`kernel/power/qos.c:245`）判断句柄是否登记过。
- 枚举里除 `PM_QOS_MAX`、`PM_QOS_MIN` 外只有未初始化占位 `PM_QOS_UNITIALIZED`，所以第 1 节 `pm_qos_get_value` 的 `default:` 分支只会被没有初始化类型的约束对象触发（R2）。
- 登记函数写入 `cpu_latency_constraints` 之后才调用 `cpu_latency_qos_apply`，真正的写入口仍是 `pm_qos_update_target`（`kernel/power/qos.c:252` 的 `pm_qos_update_target(req->qos, ...)`）。
- R3「请求方不直接写资源」这一条只靠约定：`pm_qos_update_target` 是外部可见的函数（`kernel/power/qos.c:98`），没有机制阻止别的代码直接调用。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：约束对象 | `kernel/power/qos.c:215-221` 的 `cpu_latency_constraints`，类型为 `struct pm_qos_constraints` |
| 固定流程：请求句柄 | `drivers/spi/spi-fsl-qspi.c:509` 的 `cpu_latency_qos_add_request(&q->pm_qos_req, 0)` |
| 固定流程：唯一的更新入口 | `kernel/power/qos.c:98` 的 `pm_qos_update_target`，增、改、撤共用 |
| 固定流程：聚合 | `kernel/power/qos.c:58-74` 的 `pm_qos_get_value` |
| 固定流程：变化检测 | `kernel/power/qos.c:139-140` 的 `prev_value == curr_value` |
| 扩展点：约束类型与无约束值 | `kernel/power/qos.c:219-220` 的 `.no_constraint_value`、`.type = PM_QOS_MIN` |
| R1 请求方只动自己的请求 | `kernel/power/qos.c:274-277` 与 `:300-303` 的 `WARN` |
| R2 聚合与顺序无关 | `pm_qos_get_value` 的首尾取值与 `default:` 的 `WARN` |
| R7 变化才通知 | `kernel/power/qos.c:139-143` 的 `return 0` 与 `blocking_notifier_call_chain` |
| R8 无约束值 | `kernel/power/qos.c:60-61` 的 `no_constraint_value` |

