# S14 依赖就绪与聚合装配：源码走读

> 规格卡：[S14 依赖就绪与聚合装配](../S14-deferred-readiness.md)｜源码：Linux 7.0｜实例：驱动模型的延迟探测（`-EPROBE_DEFER`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

部件启动时发现依赖还没好，就告诉框架「稍后再叫我」，框架等依赖就绪后重试；由多个部件拼成的整体，等全部到齐才一起启动。

- **生活里**：装修：水电没做完，木工先不进场，等通知；乐队排练要等所有人到齐才开始。
- **业务里**：服务启动依赖数据库和配置中心就绪；一个功能要等三个子系统都上线才对外开放。
- **属于**：[X02 自注册与装配](../X02-self-registration.md)，就地声明，集中收集，按序拉起。同一个构形下的其它变体：[S32 自注册](../S32-self-registration.md)、[S17 每租户实例](../S17-per-tenant-instance.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是驱动核心 `drivers/base/dd.c` 里的延迟探测：驱动的 `probe` 发现依赖没就绪，就返回 `-EPROBE_DEFER`，引擎把设备挂进名单，等别的设备绑定成功后整单重来。实现者选了 `drivers/rtc/rtc-cv1800.c`，一个只有两百行的 RTC 驱动。读完能看到引擎入名单与整单重试的代码、驱动一侧拿依赖的几行，以及原因记录与超时出口。

## 1. 框架这边：固定的流程
<!-- src: drivers/base/dd.c:887-907 -->
```c
static int driver_probe_device(const struct device_driver *drv, struct device *dev)
{
	int trigger_count = atomic_read(&deferred_trigger_count);
	int ret;

	atomic_inc(&probe_count);
	ret = __driver_probe_device(drv, dev);
	if (ret == -EPROBE_DEFER || ret == EPROBE_DEFER) {
		driver_deferred_probe_add(dev);

		/*
		 * Did a trigger occur while probing? Need to re-trigger if yes
		 */
		if (trigger_count != atomic_read(&deferred_trigger_count) &&
		    !defer_all_probes)
			driver_deferred_probe_trigger();
	}
	atomic_dec(&probe_count);
	wake_up_all(&probe_waitqueue);
	return ret;
}
```
<!-- src: drivers/base/dd.c:181-189 -->
```c
/*
 * A successful probe means that all the devices in the pending list
 * should be triggered to be reprobed.  Move all the deferred devices
 * into the active list so they can be retried by the workqueue
 */
mutex_lock(&deferred_probe_mutex);
atomic_inc(&deferred_trigger_count);
list_splice_tail_init(&deferred_probe_pending_list,
		      &deferred_probe_active_list);
```
读法：
- `ret == -EPROBE_DEFER` 是引擎识别「稍后再试」的唯一一处判断（R1：缺依赖就返回专用值，引擎只负责识别）；命中后 `driver_deferred_probe_add` 把设备挂上名单。
- 887 行一进来先读 `deferred_trigger_count`，探测结束后比较：探测期间若有别的设备绑定成功，计数就变了，引擎立刻再触发一次，避免错过唤醒。
- `list_splice_tail_init` 把 `deferred_probe_pending_list` 整个并入活动名单，不挑选该唤醒谁，这对应 R7（整单重新驱动）。
- 并入之后由 `drivers/base/dd.c:196` 的 `queue_work` 启动工作队列，工作函数对每个设备调 `drivers/base/dd.c:124` 的 `bus_probe_device`，也就是重新走一遍探测，不是在原地续跑。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/rtc/rtc-cv1800.c:167-179 -->
```c
rtc->rtc_map = device_node_to_regmap(pdev->dev.parent->of_node);
if (IS_ERR(rtc->rtc_map))
	return dev_err_probe(&pdev->dev, PTR_ERR(rtc->rtc_map),
			     "cannot get parent regmap\n");

rtc->irq = platform_get_irq(pdev, 0);
if (rtc->irq < 0)
	return rtc->irq;

rtc->clk = devm_clk_get_enabled(pdev->dev.parent, "rtc");
if (IS_ERR(rtc->clk))
	return dev_err_probe(&pdev->dev, PTR_ERR(rtc->clk),
			     "rtc clk not found\n");
```
<!-- src: drivers/rtc/rtc-cv1800.c:207-213 -->
```c
static struct platform_driver cv1800_rtc_driver = {
	.driver = {
		.name = "sophgo-cv1800-rtc",
	},
	.probe = cv1800_rtc_probe,
	.id_table = cv1800_rtc_id,
};
```
读法：
- `.probe = cv1800_rtc_probe` 是登记扩展点的那一行；驱动不调用任何「等待」函数，也不轮询。
- 三个依赖（父节点的 regmap、中断、时钟）都排在函数前部，在 `devm_rtc_allocate_device` 之类创建对象的步骤之前取得，对应 R2 的「越早返回越好」。
- 驱动里没有出现 `-EPROBE_DEFER` 这个字面值：`PTR_ERR(rtc->clk)` 是什么就返回什么，依赖没就绪时返回什么错误码由获取函数决定，驱动只把错误原样向上传，这是 R5 里必需型依赖「缺失即传播错误」的写法。
- 摘录里 `rtc->irq < 0` 直接 `return rtc->irq`，没有经过 `dev_err_probe`，所以这一路若是延迟也不会留下原因文字（R3 只靠调用点自觉）。

## 3. 检查：写错了谁来拦
<!-- src: drivers/base/core.c:5008-5012 -->
```c
switch (err) {
case -EPROBE_DEFER:
	device_set_deferred_probe_reason(dev, &vaf);
	dev_dbg(dev, "error %pe: %pV", ERR_PTR(err), &vaf);
	break;
```
<!-- src: drivers/base/dd.c:296-301 -->
```c
if (!driver_deferred_probe_timeout && initcalls_done) {
	dev_warn(dev, "deferred probe timeout, ignoring dependency\n");
	return -ETIMEDOUT;
}

return -EPROBE_DEFER;
```
<!-- src: drivers/base/dd.c:316-317 -->
```c
list_for_each_entry(p, &deferred_probe_pending_list, deferred_probe)
	dev_warn(p->device, "deferred probe pending: %s", p->deferred_probe_reason ?: "(reason unknown)\n");
```
读法：
- `dev_err_probe` 经 `__dev_probe_failed` 走到 `case -EPROBE_DEFER`：这一类错误只记下原因（`device_set_deferred_probe_reason`）并打调试信息，不当作错误刷屏（R3）。
- 超时之后，同一个 `driver_deferred_probe_check_state` 改返回 `-ETIMEDOUT` 并告警；超时前一律返回 `-EPROBE_DEFER`（R6：不无限等）。
- 超时工作函数遍历 `deferred_probe_pending_list`，把每个仍挂着的设备连同 `deferred_probe_reason` 逐个告警，原因缺失时打印 `(reason unknown)`。
- R1 与 R2 这两条只靠约定：`Documentation/driver-api/driver-model/driver.rst:179-184` 的警告写明已注册子设备后再返回 `-EPROBE_DEFER` 可能造成 `.probe()` 无限循环，摘录范围内没有对应的机器检查。

`dev_err_probe` 本身的实现也在这个文件里，摘出它如何把「记原因不刷错误」这件事统一起来：
<!-- src: drivers/base/core.c:5063-5075 -->
```c
int dev_err_probe(const struct device *dev, int err, const char *fmt, ...)
{
	va_list vargs;

	va_start(vargs, fmt);

	/* Use dev_err() for logging when err doesn't equal -EPROBE_DEFER */
	__dev_probe_failed(dev, err, true, fmt, vargs);

	va_end(vargs);

	return err;
}
```
读法（续）：
- `dev_err_probe` 把判断和记录都收进 `__dev_probe_failed` 一个函数，调用者只传 `err` 和格式串，不用自己写 `if (err != -EPROBE_DEFER)` 的分支；RTC 驱动里 `dev_err_probe(&pdev->dev, PTR_ERR(rtc->clk), ...)` 用的就是这里。
- 函数最后仍然 `return err`，调用者可以直接 `return dev_err_probe(...)`，这就是 R3 落到第 2 节 RTC 驱动里的具体写法。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：单元返回「稍后再试」，引擎挂名单 | `drivers/base/dd.c:895` 的 `driver_deferred_probe_add`，在 `driver_probe_device` 里 |
| 固定流程：某设备绑定成功后整单重试 | `drivers/base/dd.c:479` 的 `driver_deferred_probe_trigger`，定义在 `:176-197` |
| 扩展点：单元的 `probe` | `drivers/rtc/rtc-cv1800.c:211` 的 `.probe = cv1800_rtc_probe` |
| R1 缺依赖返回专用值 | `drivers/rtc/rtc-cv1800.c:178` 的 `dev_err_probe`，错误原样返回；引擎只在 `drivers/base/dd.c:894` 的 `EPROBE_DEFER` 比较处识别 |
| R2 越早返回越好 | `drivers/rtc/rtc-cv1800.c:167` 的 `device_node_to_regmap` 起，依赖排在前部；规则本身只靠 `driver.rst` 的文字 |
| R3 原因可查 | `drivers/base/core.c:5010` 的 `device_set_deferred_probe_reason`；`drivers/base/dd.c:317` 的 `deferred_probe_reason` 逐个告警 |
| R6 超时转失败 | `drivers/base/dd.c:296-299` 的 `-ETIMEDOUT` |
| R7 整单重新驱动 | `drivers/base/dd.c:188` 的 `list_splice_tail_init` |
| R10 移除时摘名单 | `drivers/base/dd.c:478` 的 `driver_deferred_probe_del`（绑定路径） |

## 5. 再看一处：component 聚合装配
<!-- src: drivers/base/component.c:227-255 -->
```c
static int try_to_bring_up_aggregate_device(struct aggregate_device *adev,
	struct component *component)
{
	int ret;

	dev_dbg(adev->parent, "trying to bring up adev\n");

	if (find_components(adev)) {
		dev_dbg(adev->parent, "master has incomplete components\n");
		return 0;
	}

	if (component && component->adev != adev) {
		dev_dbg(adev->parent, "master is not for this component (%s)\n",
			dev_name(component->dev));
		return 0;
	}

	if (!devres_open_group(adev->parent, adev, GFP_KERNEL))
		return -ENOMEM;

	/* Found all components */
	ret = adev->ops->bind(adev->parent);
	if (ret < 0) {
		devres_release_group(adev->parent, NULL);
		if (ret != -EPROBE_DEFER)
			dev_info(adev->parent, "adev bind failed: %d\n", ret);
		return ret;
	}
```
<!-- src: drivers/base/component.c:262-276 -->
```c
static int try_to_bring_up_masters(struct component *component)
{
	struct aggregate_device *adev;
	int ret = 0;

	list_for_each_entry(adev, &aggregate_devices, node) {
		if (!adev->bound) {
			ret = try_to_bring_up_aggregate_device(adev, component);
			if (ret != 0)
				break;
		}
	}

	return ret;
}
```
<!-- src: drivers/gpu/drm/vc4/vc4_drv.c:419-422 -->
```c
static const struct component_master_ops vc4_drm_ops = {
	.bind = vc4_drm_bind,
	.unbind = vc4_drm_unbind,
};
```
<!-- src: drivers/gpu/drm/vc4/vc4_drv.c:444-453 -->
```c
static int vc4_platform_drm_probe(struct platform_device *pdev)
{
	struct component_match *match = NULL;
	struct device *dev = &pdev->dev;

	vc4_match_add_drivers(dev, &match,
			      component_drivers, ARRAY_SIZE(component_drivers));

	return component_master_add_with_match(dev, &vc4_drm_ops, match);
}
```
读法：
- `try_to_bring_up_aggregate_device` 是「到齐才装配」的判定段：`find_components(adev)` 非零就说明还缺部件，直接 `return 0`——不是错误，什么也不做，这对应 S14 的 R4/到齐判定（骨架：部件没到齐不是失败）。
- 到齐之后才调 `adev->ops->bind(adev->parent)`，也就是聚合装配扩展点里真正的「装配」动作；`ret != -EPROBE_DEFER` 时才打印失败日志，说明聚合装配自己也可能收到延迟探测的错误并转发，不当普通失败处理。
- `try_to_bring_up_masters` 是每次新部件加入时触发的入口：遍历所有尚未绑定的聚合设备，逐个尝试，任何一个返回非零（成功装配或出错）就停下。它不维护挂起名单，只是让新部件到达时重新判定一次「到齐了吗」。
- `vc4_drm_ops` 是实现者登记扩展点：`.bind`、`.unbind` 这一对回调就是 `component_master_ops` 的扩展点。
- `vc4_platform_drm_probe` 是登记入口：先用 `vc4_match_add_drivers` 把一串平台驱动加入匹配列表 `match`，再调 `component_master_add_with_match` 把这个聚合设备连同匹配列表一起注册，返回值直接作为 `probe` 的返回值——如果底层组件还没绑定完，这个返回值可能是 0（已注册，等待后续到齐）或者在 `component_master_add_with_match` 内部走到 `-EPROBE_DEFER` 之类的错误而向上传播。

和驱动模型相同的是「没就绪不是失败」；不同的是这里没有挂起名单和定时重试，靠每次有新部件调用 `component_add` 时触发 `try_to_bring_up_masters` 重新判定到齐与否。
