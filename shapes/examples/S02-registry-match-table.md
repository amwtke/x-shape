# S02 注册与匹配表：源码走读

> 规格卡：[S02 注册与匹配表](../S02-registry-match-table.md)｜源码：Linux 7.0｜实例：驱动模型里的 platform 驱动
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

每个实现者登记「我能处理哪些钥匙」，框架拿到请求后按钥匙查表，查到谁就交给谁。

- **生活里**：医院分诊台：按症状查科室表，把病人分到对应的科室。
- **业务里**：按渠道编码找支付实现，按文件后缀找解析器，按消息类型找处理器。
- **属于**：[X01 插件](../X01-plugin.md)，一个接口，多家实现，按规则选一家。同一个构形下的其它变体：[S01 接口表](../S01-ops-table.md)、[S03 可切换策略](../S03-switchable-policy.md)、[S04 认领链](../S04-claim-chain.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是驱动模型的 platform 总线。引擎是 `drivers/base/driver.c`、`drivers/base/dd.c` 和 `drivers/base/platform.c`；实现者是 `drivers/reset/reset-tps380x.c`，一个只有 126 行的复位控制器驱动，它只交出一张匹配表和一个 `probe` 入口。读完能看到：驱动怎样用表登记自己，引擎怎样拿设备去匹配表，匹配成功后怎样调用入口并分类返回值。

## 1. 框架这边：固定的流程
<!-- src: drivers/base/platform.c:1352-1370 -->
```c
/* When driver_override is set, only bind to the matching driver */
ret = device_match_driver_override(dev, drv);
if (ret >= 0)
	return ret;

/* Attempt an OF style match first */
if (of_driver_match_device(dev, drv))
	return 1;

/* Then try ACPI style match */
if (acpi_driver_match_device(dev, drv))
	return 1;

/* Then try to match against the id table */
if (pdrv->id_table)
	return platform_match_id(pdrv->id_table, pdev) != NULL;

/* fall-back to driver name match */
return (strcmp(pdev->name, drv->name) == 0);
```
<!-- src: drivers/base/dd.c:640-662 -->
```c
if (dev->bus->probe)
	ret = dev->bus->probe(dev);
else if (drv->probe)
	ret = drv->probe(dev);

switch (ret) {
case 0:
	break;
case -EPROBE_DEFER:
	/* Driver requested deferred probing */
	dev_dbg(dev, "Driver %s requests probe deferral\n", drv->name);
	break;
case -ENODEV:
case -ENXIO:
	dev_dbg(dev, "probe with driver %s rejects match %d\n",
		drv->name, ret);
	break;
default:
	/* driver matched but the probe failed */
	dev_err(dev, "probe with driver %s failed with error %d\n",
		drv->name, ret);
	break;
}
```
<!-- src: drivers/base/dd.c:1243-1247 -->
```c
ret = driver_match_device(drv, dev);
if (ret == 0) {
	/* no match */
	return 0;
} else if (ret == -EPROBE_DEFER) {
```
读法：
- 第一段是 `platform_match` 的函数体：匹配顺序是显式指定、设备树、ACPI、`id_table`、名字相等，写死在引擎里，实现者无法改顺序（R3）。
- 第三段 `drivers/base/dd.c:1243` 的 `driver_match_device` 是总线调用匹配回调的位置；匹配回调属于总线类型，驱动结构里没有对应扩展点（R3）。
- 第二段是 `call_driver_probe`：`drv->probe(dev)` 由引擎在匹配成功之后调用，返回值由引擎分类。
- `-ENODEV` 与 `-ENXIO` 只记 `dev_dbg`，表示匹配到了但其实不归这个驱动；`default` 分支才用 `dev_err` 报错（R8，「不归我」与失败用不同的返回码）。
- `-EPROBE_DEFER` 也只记 `dev_dbg`，表示稍后再试，不算错误。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/reset/reset-tps380x.c:103-122 -->
```c
static const struct tps380x_reset_devdata tps3801_reset_data = {
	.min_reset_ms = 120,
	.typ_reset_ms = 200,
	.max_reset_ms = 280,
};

static const struct of_device_id tps380x_reset_dt_ids[] = {
	{ .compatible = "ti,tps3801", .data = &tps3801_reset_data },
	{ /* sentinel */ },
};
MODULE_DEVICE_TABLE(of, tps380x_reset_dt_ids);

static struct platform_driver tps380x_reset_driver = {
	.probe	= tps380x_reset_probe,
	.driver = {
		.name		= "tps380x-reset",
		.of_match_table	= tps380x_reset_dt_ids,
	},
};
module_platform_driver(tps380x_reset_driver);
```
<!-- src: drivers/reset/reset-tps380x.c:77-90 -->
```c
devdata = device_get_match_data(dev);
if (!devdata)
	return -EINVAL;

tps380x = devm_kzalloc(dev, sizeof(*tps380x), GFP_KERNEL);
if (!tps380x)
	return -ENOMEM;

tps380x->reset_gpio = devm_gpiod_get(dev, "reset", GPIOD_OUT_HIGH);
if (IS_ERR(tps380x->reset_gpio))
	return dev_err_probe(dev, PTR_ERR(tps380x->reset_gpio),
			     "Failed to get GPIO\n");

tps380x->reset_ms = devdata->max_reset_ms;
```
读法：
- `tps380x_reset_dt_ids` 是 `const` 数组，每行一个键加变体数据：`.compatible` 是键，`.data` 指向 `tps3801_reset_data`；`{ /* sentinel */ }` 一行结尾（R1）。
- `MODULE_DEVICE_TABLE(of, ...)` 把这张表导出，供用户态按别名自动加载模块。
- `tps380x_reset_driver` 只给了 `.probe`、`.driver.name` 和 `.driver.of_match_table`：入口函数和匹配表交给引擎，匹配回调不在驱动里。
- `module_platform_driver` 一行生成启动与退出函数，注册与注销成对（R7）；宏本体在第 3 节。
- 入口函数开头用 `device_get_match_data` 一行取出变体数据，之后只读 `devdata->max_reset_ms`，没有按型号的分支（R2）。
- 私有状态用 `devm_kzalloc`，GPIO 用 `devm_gpiod_get`，都是 `devm_` 版本；两处失败路径都直接 `return`，没有手写回滚，回收由引擎在第 3 节的 `probe_failed` 一类标签里做（R6）。

## 3. 检查：写错了谁来拦
<!-- src: drivers/base/driver.c:242-247 -->
```c
other = driver_find(drv->name, drv->bus);
if (other) {
	pr_err("Error: Driver '%s' is already registered, "
		"aborting...\n", drv->name);
	return -EBUSY;
}
```
<!-- src: drivers/base/dd.c:689-693 -->
```c
if (!list_empty(&dev->devres_head)) {
	dev_crit(dev, "Resources present before probing\n");
	ret = -EBUSY;
	goto done;
}
```
<!-- src: drivers/base/dd.c:786-787 -->
```c
device_links_no_driver(dev);
device_unbind_cleanup(dev);
```
<!-- src: include/linux/device/driver.h:266-276 -->
```c
#define module_driver(__driver, __register, __unregister, ...) \
static int __init __driver##_init(void) \
{ \
	return __register(&(__driver) , ##__VA_ARGS__); \
} \
module_init(__driver##_init); \
static void __exit __driver##_exit(void) \
{ \
	__unregister(&(__driver) , ##__VA_ARGS__); \
} \
module_exit(__driver##_exit);
```
读法：
- 第一段：`driver_register` 先用 `driver_find` 按名字查，已存在就返回 `-EBUSY`，注册表保持原样（R4，键重复在注册时被拒）。
- 第二段：进入 `probe` 之前，引擎检查 `dev->devres_head` 必须为空，否则 `-EBUSY`。这挡住的是上一个入口失败后残留资源的情形。
- 第三段是 `really_probe` 失败路径的最后两步：`drivers/base/dd.c:778` 的 `device_remove`、`:779` 的 `probe_failed`、`:781` 的 `sysfs_failed`、`:785` 的 `pinctrl_bind_failed` 这几个标签自上而下排成一条链，入口失败时引擎从对应标签落下去依次回收，实现者不写这些代码（R6）。
- 第四段：`module_driver` 同时生成 `module_init` 与 `module_exit` 两个函数，注册与注销成对（R7）；`include/linux/platform_device.h:289` 的 `module_platform_driver` 就是用它定义的。
- 匹配表末尾必须有哨兵这一条（R1）在 C 侧只靠约定，我没有在摘录范围内找到检查它的代码。
- 变体数据不可变（R12）在这里只靠写法：`drivers/reset/reset-tps380x.c:103` 的 `tps3801_reset_data` 与 `:109` 的 `of_device_id` 数组都声明为 `static const`，我没有找到引擎侧的检查。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 2：注册时拒绝重复键 | `drivers/base/driver.c:242-246` 的 `driver_find` 与 `-EBUSY` |
| 固定流程 3：新实现去匹配已有对象 | `drivers/base/bus.c:756` 的 `driver_attach` |
| 固定流程 4：新对象去匹配已有实现 | `drivers/base/dd.c:984` 的 `__device_attach_driver` |
| 固定流程 5：匹配只在引擎里做 | `drivers/base/platform.c:1358` 的 `of_driver_match_device`，`:1362` 的 `acpi_driver_match_device` |
| 固定流程 6：入口函数与返回值分类 | `drivers/base/dd.c:643` 的 `drv->probe`，`:652-656` 的 `-ENODEV` 与 `-ENXIO` |
| 固定流程 7：入口失败逆序回收 | `drivers/base/dd.c:779` 的 `probe_failed` 标签链 |
| 扩展点：匹配表与变体数据 | `drivers/reset/reset-tps380x.c:109-112` 的 `tps380x_reset_dt_ids` |
| 扩展点：入口函数 | `drivers/reset/reset-tps380x.c:116` 的 `.probe` |
| R1 哨兵 | `drivers/reset/reset-tps380x.c:111`，C 侧只靠约定 |
| R7 注册注销成对 | `drivers/reset/reset-tps380x.c:122` 的 `module_platform_driver`，宏 `module_driver` 在 `include/linux/device/driver.h:266` |
