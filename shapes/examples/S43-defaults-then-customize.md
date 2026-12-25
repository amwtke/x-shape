# S43 先缺省后定制：源码走读

> 规格卡：[S43 先缺省后定制](../S43-defaults-then-customize.md)｜源码：Linux 7.0｜实例：SCSI 设备的配置：中间层先填缺省值，再让主机驱动的 `sdev_configure` 改，改完由块层校验后才登记设备
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

框架先把对象建好并填上缺省值，再在对象交出去之前按固定次序调用各方登记的回调：各方只改自己关心的几项，后跑的盖住先跑的；全部跑完由框架统一补齐、校验，通过了才启用。

- **生活里**：装修套餐：公司先出标准方案，设计师按户型改几处，业主最后再改几处；开工前监理按规范整体审一遍。
- **业务里**：HTTP 客户端、连接池、序列化器这类公共组件：平台给缺省配置，各团队和各应用只写差异；租户配置按平台缺省、租户模板、实例覆盖一层层盖。
- **属于**：[X12 钩子](../X12-hooks.md)，主流程在固定的点上调用别人登记的回调：通知，或者拦截。同一个构形下的其它变体：[S20 事件通知链](../S20-notifier-chain.md)、[S22 钩子点与裁决栈](../S22-hook-verdict-stack.md)、[S41 同接口套层](../S41-wrapper-stack.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 SCSI 扫描到一个新设备时的配置过程。中间层的 `scsi_alloc_sdev` 先把设备对象建出来、填上缺省值；`scsi_add_lun` 在设备还没登记、别人还看不到的时候，取出一份队列限制的草稿，先按例外表的标志改几项，再交给主机驱动的 `sdev_configure` 改；驱动出错就丢掉草稿、设备不启用；没出错就由块层校验草稿并一次写回，然后才登记设备。实现者选的是 usb-storage，它的 `sdev_configure` 前半段在草稿上改传输长度的上限等几项，后半段还直接设了设备对象上的一批标志，那些不走草稿，也不经块层的校验。这是内核五家里流程最全的一家；别家少哪几步，第 5 节看 spi-nor。

## 1. 框架这边：固定的流程
<!-- src: drivers/scsi/scsi_scan.c:320-322 -->
```c
/* if the device needs this changing, it may do so in the
 * sdev_configure function */
sdev->max_device_blocked = SCSI_DEFAULT_DEVICE_BLOCKED;
```
<!-- src: drivers/scsi/scsi_scan.c:1076-1086 -->
```c
/*
 * No need to freeze the queue as it isn't reachable to anyone else yet.
 */
lim = queue_limits_start_update(sdev->request_queue);
if (*bflags & BLIST_MAX_512)
	lim.max_hw_sectors = 512;
else if (*bflags & BLIST_MAX_1024)
	lim.max_hw_sectors = 1024;

if (hostt->sdev_configure)
	ret = hostt->sdev_configure(sdev, &lim);
```
<!-- src: drivers/scsi/scsi_scan.c:1087-1103 -->
```c
if (ret) {
	queue_limits_cancel_update(sdev->request_queue);
	/*
	 * If the LLDD reports device not present, don't clutter the
	 * console with failure messages.
	 */
	if (ret != -ENXIO)
		sdev_printk(KERN_ERR, sdev,
			"failed to configure device\n");
	return SCSI_SCAN_NO_RESPONSE;
}

ret = queue_limits_commit_update(sdev->request_queue, &lim);
if (ret) {
	sdev_printk(KERN_ERR, sdev, "failed to apply queue limits.\n");
	return SCSI_SCAN_NO_RESPONSE;
}
```
<!-- src: drivers/scsi/scsi_scan.c:1122-1128 -->
```c
/*
 * Ok, the device is now all set up, we can
 * register it and tell the rest of the kernel
 * about it.
 */
if (!async && scsi_sysfs_add_sdev(sdev) != 0)
	return SCSI_SCAN_NO_RESPONSE;
```
读法：
- 第一块在 `scsi_alloc_sdev` 里，是固定流程第 1 步：先设缺省值。`max_device_blocked` 的缺省值旁边的注释写着：设备要改这一项，就在 `sdev_configure` 里改（R1）。同一个函数里还设了缺省的队列深度（`drivers/scsi/scsi_scan.c:355-366`）。
- 第二块在 `scsi_add_lun` 里，是第 2、3 步。`queue_limits_start_update` 取出一份草稿 `lim`，里面已经是缺省值。注释说明这时别人还够不到这个队列（R2）。接着按固定次序改：先是例外表的标志（`BLIST_MAX_512`），再是驱动的 `sdev_configure`，后者能盖住前者（R3）。回调前先判空：驱动不写这个回调，流程照样走完（R1）。回调拿到的是草稿的地址，不是生效的那份（R4）。
- 第三块是出错和收口。回调返回非零：`queue_limits_cancel_update` 丢掉草稿，返回 `SCSI_SCAN_NO_RESPONSE`，这个设备不启用（R5）。没出错：`queue_limits_commit_update` 校验并写回，校验不过同样不启用（R6）。
- 第四块是第 5 步：全部配好之后才 `scsi_sysfs_add_sdev`，把设备登记出去（带 `!async` 条件：异步扫描时登记还要更晚）。
- 第三、四块之间（没有摘录）还有一处：回调之后按改过的队列深度重建预算表（`drivers/scsi/scsi_scan.c:1111-1112`），由可改项推出来的东西放在回调之后算（R7）。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/scsi/scsi_host.h:215-223 -->
```c
 * 6.  Return 0 on success, non-0 on error.  The device will be marked
 *     as offline on error so that no access will occur.  If you return
 *     non-0, your sdev_destroy routine will never get called for this
 *     device, so don't leave any loose memory hanging around, clean
 *     up after yourself before returning non-0
 *
 * Status: OPTIONAL
 */
int (* sdev_configure)(struct scsi_device *, struct queue_limits *lim);
```
<!-- src: drivers/usb/storage/scsiglue.c:91-106 -->
```c
static int sdev_configure(struct scsi_device *sdev, struct queue_limits *lim)
{
	struct us_data *us = host_to_us(sdev->host);
	struct device *dev = us->pusb_dev->bus->sysdev;

	/*
	 * Many devices have trouble transferring more than 32KB at a time,
	 * while others have trouble with more than 64K. At this time we
	 * are limiting both to 32K (64 sectores).
	 */
	if (us->fflags & (US_FL_MAX_SECTORS_64 | US_FL_MAX_SECTORS_MIN)) {
		unsigned int max_sectors = 64;

		if (us->fflags & US_FL_MAX_SECTORS_MIN)
			max_sectors = PAGE_SIZE >> 9;
		lim->max_hw_sectors = min(lim->max_hw_sectors, max_sectors);
```
<!-- src: drivers/usb/storage/scsiglue.c:122-127 -->
```c
/*
 * The max_hw_sectors should be up to maximum size of a mapping for
 * the device. Otherwise, a DMA API might fail on swiotlb environment.
 */
lim->max_hw_sectors = min_t(size_t,
	lim->max_hw_sectors, dma_max_mapping_size(dev) >> SECTOR_SHIFT);
```
读法：
- 第一块是扩展点的声明和它上面注释的后半段：返回 0 表示成功，非 0 表示出错，注释说出错的设备会被标成离线（现在的代码里，调用方拿到 `SCSI_SCAN_NO_RESPONSE` 之后是 `__scsi_remove_device` 把设备移除，`drivers/scsi/scsi_scan.c:1319`）；状态是可选。
- 第二块是 usb-storage 的实现的开头。它没有新建任何东西，只在传进来的草稿上改一项：有些 U 盘一次传不了太多，就把 `lim->max_hw_sectors` 压到 64 个扇区。这个分支的写法是 `min(原值, 新值)`：只往小里收，不会把前面例外表设的更小的值放大。紧接着没摘的两个分支（磁带、USB3）是直接赋值，会盖掉前面设的（`drivers/usb/storage/scsiglue.c:107-119`）：后跑的算数。
- 第三块同理：上限不能超过这块设备一次映射得了的大小。
- 整个函数只写差异。缺省值、草稿从哪来、出错怎么办、什么时候生效，都不在驱动里。这里摘的是前半段；后半段直接设设备对象上的标志（例如 `sdev->use_10_for_ms`，`drivers/usb/storage/scsiglue.c:161`），这些不走草稿，也不经块层的校验。
- 按 `grep -rlE "[.>]sdev_configure[[:space:]]*=" --include='*.c' .` 数，填了这个回调的有 58 个文件。

## 3. 检查：写错了谁来拦
<!-- src: block/blk-settings.c:400-403 -->
```c
if (!lim->max_hw_sectors)
	lim->max_hw_sectors = BLK_SAFE_MAX_SECTORS;
if (WARN_ON_ONCE(lim->max_hw_sectors < PAGE_SECTORS))
	return -EINVAL;
```
<!-- src: block/blk-settings.c:563-567 -->
```c
lockdep_assert_held(&q->limits_lock);

error = blk_validate_limits(lim);
if (error)
	goto out_unlock;
```
<!-- src: block/blk-settings.c:577-582 -->
```c
	q->limits = *lim;
	if (q->disk)
		blk_apply_bdi_limits(q->disk->bdi, lim);
out_unlock:
	mutex_unlock(&q->limits_lock);
	return error;
```
读法：
- 第一块在 `blk_validate_limits` 里，收口的两件事都在：没人填的补缺省（`max_hw_sectors` 是 0 就给 `BLK_SAFE_MAX_SECTORS`）；不合法的拒绝（比一页还小就返回 `-EINVAL`）。
- 第二、三块在 `queue_limits_commit_update` 里：先校验，不过就不写；通过了才 `q->limits = *lim` 一次写回。创建之后的修改都从这里写回（R4、R6）。`lockdep_assert_held` 检查提交时 `limits_lock` 在手里，这把锁是 `queue_limits_start_update` 取草稿时拿的。
- 有机器拦的：回调返回错误（设备不启用）、草稿不合法（校验函数）、没拿锁就提交（lockdep）。
- 没有机器拦的：回调改了不该它改的项。校验只看取值合不合法，不看是谁改的，也没有「锁定项」的说法；每一项最后是谁设的也没有记录。卡里的 R9、R10 因此标了迁移新增。
- 同一层两方改同一项的问题在这里不存在：一个主机模板只有一个 `sdev_configure`。卡里的 R8 是给开放清单用的。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：建对象、填缺省 | `drivers/scsi/scsi_scan.c:280` 的 `scsi_alloc_sdev`；`drivers/scsi/scsi_scan.c:322` 的 `SCSI_DEFAULT_DEVICE_BLOCKED` |
| 固定流程第 2 步：公开前按固定次序调回调 | `drivers/scsi/scsi_scan.c:1080` 的 `BLIST_MAX_512`，然后 `drivers/scsi/scsi_scan.c:1086` 的 `sdev_configure` |
| 固定流程第 3 步：改同一份草稿，出错整体作废 | `drivers/scsi/scsi_scan.c:1079` 的 `queue_limits_start_update`、`drivers/scsi/scsi_scan.c:1088` 的 `queue_limits_cancel_update` |
| 固定流程第 4 步：收口 | `drivers/scsi/scsi_scan.c:1099` 的 `queue_limits_commit_update`，里面调 `block/blk-settings.c:353` 的 `blk_validate_limits` |
| 固定流程第 5 步：校验通过才启用 | `drivers/scsi/scsi_scan.c:1127` 的 `scsi_sysfs_add_sdev` |
| 扩展点：定制回调 | `include/scsi/scsi_host.h:223` 的 `sdev_configure`；usb-storage 的实现在 `drivers/usb/storage/scsiglue.c:91` |
| 扩展点：回调所在的层 | 结构上固定：例外表的标志在前，主机模板的回调在后，没有登记这回事 |
| 扩展点：能看到的信息 | 回调拿到 `sdev`，这时探测已经做完；更早的 `sdev_init`（`include/scsi/scsi_host.h:192`）还不知道设备类型 |
| R5 出错不启用 | `drivers/scsi/scsi_scan.c:1096` 的 `SCSI_SCAN_NO_RESPONSE` |
| R7 推出来的值在回调之后算 | `drivers/scsi/scsi_scan.c:1112` 的 `scsi_realloc_sdev_budget_map` |
| R8 到 R11 | 内核里没有，迁移新增 |

## 5. 再看一处
<!-- src: drivers/mtd/spi-nor/core.c:3125-3144 -->
```c
spi_nor_init_default_params(nor);

if (spi_nor_needs_sfdp(nor)) {
	ret = spi_nor_parse_sfdp(nor);
	if (ret) {
		dev_err(nor->dev, "BFPT parsing failed. Please consider using SPI_NOR_SKIP_SFDP when declaring the flash\n");
		return ret;
	}
} else if (nor->info->no_sfdp_flags & SPI_NOR_SKIP_SFDP) {
	spi_nor_no_sfdp_init_params(nor);
} else {
	spi_nor_init_params_deprecated(nor);
}

ret = spi_nor_late_init_params(nor);
if (ret)
	return ret;

if (WARN_ON(!is_power_of_2(nor->params->page_size)))
	return -EINVAL;
```
<!-- src: drivers/mtd/spi-nor/core.c:2949-2970 -->
```c
if (nor->manufacturer && nor->manufacturer->fixups &&
    nor->manufacturer->fixups->late_init) {
	ret = nor->manufacturer->fixups->late_init(nor);
	if (ret)
		return ret;
}

/* Needed by some flashes late_init hooks. */
spi_nor_init_flags(nor);

if (nor->info->fixups && nor->info->fixups->late_init) {
	ret = nor->info->fixups->late_init(nor);
	if (ret)
		return ret;
}

if (!nor->params->die_erase_opcode)
	nor->params->die_erase_opcode = SPINOR_OP_CHIP_ERASE;

/* Default method kept for backward compatibility. */
if (!params->set_4byte_addr_mode)
	params->set_4byte_addr_mode = spi_nor_set_4byte_addr_mode_brwr;
```
这是 spi-nor 闪存的参数初始化，候选 C13 最早看到的那一家。第一块是 `spi_nor_init_params` 的主体：先 `spi_nor_init_default_params` 填缺省；再按型号的声明三选一：解析芯片自己报的参数表（SFDP，解析失败直接返回错误），或者不读 SFDP 的新路，或者旧的初始化路径；最后 `spi_nor_late_init_params` 收尾，并检查页大小是不是 2 的幂。函数上面的注释（`drivers/mtd/spi-nor/core.c:3084-3113`）把四层列了出来，层与层之间写的是 `which can be overwritten by`：后面的盖住前面的（R3；代码里第二层的 `default_init` 钩子只在旧路径上跑）。第二块是收尾那一层：先调厂商级的 `late_init`，再调型号级的，哪个出错都直接返回（R5）；然后把没人填的补上缺省（R6）。和 SCSI 比，这里层次更多（钩子结构 `struct spi_nor_fixups` 有 6 个钩子，厂商和型号各挂一份，`drivers/mtd/spi-nor/core.h:428`），但没有草稿，钩子直接改 `nor->params`；收口只有补缺省和一项检查，没有整体校验。
