# S01 接口表：源码走读

> 规格卡：[S01 接口表](../S01-ops-table.md)｜源码：Linux 7.0｜实例：watchdog 核心与 softdog 驱动
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

框架规定一组方法：哪些必须实现、哪些可以不实现、不实现时默认怎么办。每个实现者交一张填好的表，框架只通过这张表调用它。

- **生活里**：岗位说明书：公司写明这个岗位要会哪几件事，谁来应聘都按同一张单子对照。
- **业务里**：支付渠道接口：下单、查询、退款必须实现；分账可以不实现，不实现就表示不支持。
- **属于**：[X01 插件](../X01-plugin.md)，一个接口，多家实现，按规则选一家。同一个构形下的其它变体：[S02 注册与匹配表](../S02-registry-match-table.md)、[S03 可切换策略](../S03-switchable-policy.md)、[S04 认领链](../S04-claim-chain.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 watchdog 子系统。引擎是 `drivers/watchdog/watchdog_core.c` 与 `drivers/watchdog/watchdog_dev.c`，接口表是 `struct watchdog_ops`；实现者是最小的纯软件驱动 `drivers/watchdog/softdog.c`，它只填了 `start` 和 `stop` 两个扩展点。读完能看到：引擎在登记时检查必填扩展点，运行时由包装函数调用扩展点并处理空扩展点，实现者自己不决定任何流程。

## 1. 框架这边：固定的流程
<!-- src: drivers/watchdog/watchdog_dev.c:254-277 -->
```c
if (watchdog_active(wdd))
	return 0;

set_bit(_WDOG_KEEPALIVE, &wd_data->status);

started_at = ktime_get();
if (watchdog_hw_running(wdd) && wdd->ops->ping) {
	err = __watchdog_ping(wdd);
	if (err == 0) {
		set_bit(WDOG_ACTIVE, &wdd->status);
		watchdog_hrtimer_pretimeout_start(wdd);
	}
} else {
	err = wdd->ops->start(wdd);
	trace_watchdog_start(wdd, err);
	if (err == 0) {
		set_bit(WDOG_ACTIVE, &wdd->status);
		set_bit(WDOG_HW_RUNNING, &wdd->status);
		wd_data->last_keepalive = started_at;
		wd_data->last_hw_keepalive = started_at;
		watchdog_update_worker(wdd);
		watchdog_hrtimer_pretimeout_start(wdd);
	}
}
```
<!-- src: drivers/watchdog/watchdog_dev.c:299-311 -->
```c
if (test_bit(WDOG_NO_WAY_OUT, &wdd->status)) {
	pr_info("watchdog%d: nowayout prevents watchdog being stopped!\n",
		wdd->id);
	return -EBUSY;
}

if (wdd->ops->stop) {
	clear_bit(WDOG_HW_RUNNING, &wdd->status);
	err = wdd->ops->stop(wdd);
	trace_watchdog_stop(wdd, err);
} else {
	set_bit(WDOG_HW_RUNNING, &wdd->status);
}
```
读法：
- 两段分别是 `watchdog_start` 与 `watchdog_stop` 的函数体：驱动的 `start`、`stop` 只在这两个包装函数里被调用，调用点和顺序都由引擎持有（固定流程第 5 步）。
- `wdd->ops->start(wdd)` 前面没有判空，后面紧跟 `trace_watchdog_start` 打点和状态位更新；扩展点只返回错误码，状态由引擎写（R6、R7）。
- `wdd->ops->stop` 是选填扩展点，空扩展点的含义写在 `else` 分支里：只置 `WDOG_HW_RUNNING`，表示硬件停不下来（R2，空语义在包装里写一处）。
- `WDOG_NO_WAY_OUT` 的判断在调用 `stop` 之前，驱动的 `stop` 不知道 `nowayout` 的存在，这是引擎替所有实现者统一加的策略。
- 第一段里 `wdd->ops->ping` 为空时，已在运行的设备走 `else` 分支重新 `start`，这也是引擎对空扩展点的处理，选填的 `ping` 不影响驱动能否工作。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/watchdog/softdog.c:133-138 -->
```c
static int softdog_ping(struct watchdog_device *w)
{
	if (!hrtimer_active(&softdog_ticktock))
		__module_get(THIS_MODULE);
	hrtimer_start(&softdog_ticktock, ktime_set(w->timeout, 0),
		      HRTIMER_MODE_REL);
```
<!-- src: drivers/watchdog/softdog.c:152-155 -->
```c
static int softdog_stop(struct watchdog_device *w)
{
	if (hrtimer_cancel(&softdog_ticktock))
		module_put(THIS_MODULE);
```
<!-- src: drivers/watchdog/softdog.c:168-180 -->
```c
static const struct watchdog_ops softdog_ops = {
	.owner = THIS_MODULE,
	.start = softdog_ping,
	.stop = softdog_stop,
};

static struct watchdog_device softdog_dev = {
	.info = &softdog_info,
	.ops = &softdog_ops,
	.min_timeout = 1,
	.max_timeout = 65535,
	.timeout = TIMER_MARGIN,
};
```
<!-- src: drivers/watchdog/softdog.c:201-203 -->
```c
ret = watchdog_register_device(&softdog_dev);
if (ret)
	return ret;
```
读法：
- `softdog_ops` 是 `static const`，只填 `.owner`、`.start`、`.stop` 三项，其余扩展点保持为空，由引擎按空语义处理（R1）。
- `.start = softdog_ping`：同一个函数同时当作 `start` 的实现，函数体只管启动定时器，不改状态位，也不记日志。
- 函数体里没有对 `watchdog_device` 以外的流程做决定：什么时候调用 `softdog_ping`、`nowayout` 怎么处理都在第 1 节的包装函数里。
- `softdog_dev` 把表挂到 `.ops`，并带上 `.min_timeout`、`.max_timeout`、`.timeout` 这些数据；`watchdog_register_device(&softdog_dev)` 是实现者对引擎的唯一登记动作。
- 登记失败时 `softdog_init` 直接 `return ret`，把引擎的错误码原样交回，自己不判断失败原因。

## 3. 检查：写错了谁来拦
<!-- src: drivers/watchdog/watchdog_core.c:245-250 -->
```c
if (wdd == NULL || wdd->info == NULL || wdd->ops == NULL)
	return -EINVAL;

/* Mandatory operations need to be supported */
if (!wdd->ops->start || (!wdd->ops->stop && !wdd->max_hw_heartbeat_ms))
	return -EINVAL;
```
<!-- src: drivers/watchdog/watchdog_dev.c:373-387 -->
```c
if (!(wdd->info->options & WDIOF_SETTIMEOUT))
	return -EOPNOTSUPP;

if (watchdog_timeout_invalid(wdd, timeout))
	return -EINVAL;

if (wdd->ops->set_timeout) {
	err = wdd->ops->set_timeout(wdd, timeout);
	trace_watchdog_set_timeout(wdd, timeout, err);
} else {
	wdd->timeout = timeout;
	/* Disable pretimeout if it doesn't fit the new timeout */
	if (wdd->pretimeout >= wdd->timeout)
		wdd->pretimeout = 0;
}
```
读法：
- 第一段在登记时拒绝缺必填扩展点的驱动：`ops->start` 为空，或者 `stop` 与 `max_hw_heartbeat_ms` 都没有，直接返回 `-EINVAL`（R3）。这里的条件是 `stop` 可以缺，但缺了就必须声明硬件自己的最长心跳，是扩展点与数据字段之间的蕴含关系。
- `drivers/watchdog/watchdog_core.c:255-257` 的注释写明，数据校验通过后其他函数不再检查，数据被破坏就指望内核崩溃；所以第 1 节的包装里没有判空 `start`。
- 第二段是选填扩展点 `set_timeout` 的空语义：为空时引擎自己改 `wdd->timeout`，并在必要时清 `pretimeout`（R2）。能不能设超时先看 `WDIOF_SETTIMEOUT` 能力位，该位由驱动在 `softdog_info.options` 里声明（`drivers/watchdog/softdog.c:165`）。
- R1 只靠 checkpatch 提醒：`scripts/checkpatch.pl:7509` 的 `WARN("CONST_STRUCT"` 对类型清单里的结构发警告，`scripts/const_structs.checkpatch:111` 的 `watchdog_ops` 在清单里；这是警告，不拒绝提交。
- 「驱动之间不互相调用扩展点」（R9）、「所有调用都走包装」（R6）在这个例子里没有机器检查，这两条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 2：const 表加登记 | `drivers/watchdog/softdog.c:168-172` 的 `softdog_ops`，`:201` 的 `watchdog_register_device` |
| 固定流程 3：登记时校验必填 | `drivers/watchdog/watchdog_core.c:249` 的 `!wdd->ops->start` |
| 固定流程 4：空扩展点补默认 | `drivers/watchdog/watchdog_dev.c:379` 的 `ops->set_timeout` 与 `:383` 的 `wdd->timeout`；`:305` 的 `ops->stop` 与 `:310` 的 `WDOG_HW_RUNNING` |
| 固定流程 5：包装函数调扩展点 | `drivers/watchdog/watchdog_dev.c:267` 的 `ops->start`，`:307` 的 `ops->stop` |
| 扩展点：必填回调 | `drivers/watchdog/softdog.c:170` 的 `.start = softdog_ping` |
| 扩展点：选填回调 | `drivers/watchdog/softdog.c:171` 的 `.stop`，未填的 `ping`、`set_timeout` 由引擎处理 |
| R1 表为 const | `drivers/watchdog/softdog.c:168`；检查只有 `scripts/checkpatch.pl:7509` 的警告 |
| R2 空语义写一处 | `drivers/watchdog/watchdog_dev.c:382` 的 `else` 分支，`:309` 的 `else` 分支 |
| R3 登记时校验 | `drivers/watchdog/watchdog_core.c:250` 的 `-EINVAL` |
| R7 返回码由引擎解释 | `drivers/watchdog/watchdog_dev.c:269` 的 `err == 0` 才更新状态 |
