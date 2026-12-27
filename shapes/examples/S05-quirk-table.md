# S05 例外表：源码走读

> 规格卡：[S05 例外表](../S05-quirk-table.md)｜源码：Linux 7.0｜实例：USB 核心设备例外表
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

标准流程不变，个别对象的特殊之处记在一张「钥匙→标志」的表里，流程在固定的几个点查标志做微调。

- **生活里**：餐厅的忌口备注：菜谱不变，订单上标一句「不要香菜」。
- **业务里**：个别大客户的特殊结算规则；某型号设备有固件缺陷要绕开；某渠道不支持某个字段。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S28 声明式字段表](../S28-declarative-field-table.md)、[S23 规则表](../S23-rule-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 USB 核心里的设备例外表 `usb_quirk_list`。引擎是 `drivers/usb/core/quirks.c` 里的 `usb_detect_quirks`，它在设备建档时查一次表，把命中行的标志位累加到 `udev->quirks`。表行和读这个字段的主流程代码是实现者填的部分。读完能看到三件事：表怎么被遍历和合并，一行例外长什么样、主流程怎么只测标志，以及哪些规则内核只靠约定。

## 1. 框架这边：固定的流程
<!-- src: drivers/usb/core/quirks.c:711-728 -->
```c
static u32 usb_detect_static_quirks(struct usb_device *udev,
				    const struct usb_device_id *id)
{
	u32 quirks = 0;

	for (; id->match_flags; id++) {
		if (!usb_match_device(udev, id))
			continue;

		if ((id->match_flags & USB_DEVICE_ID_MATCH_INT_INFO) &&
		    !usb_match_any_interface(udev, id))
			continue;

		quirks |= (u32)(id->driver_info);
	}

	return quirks;
}
```
<!-- src: drivers/usb/core/quirks.c:753-755 -->
```c
void usb_detect_quirks(struct usb_device *udev)
{
	udev->quirks = usb_detect_static_quirks(udev, usb_quirk_list);
```
<!-- src: drivers/usb/core/quirks.c:757-769 -->
```c
/*
 * Pixart-based mice would trigger remote wakeup issue on AMD
 * Yangtze chipset, so set them as RESET_RESUME flag.
 */
if (usb_amd_resume_quirk(udev))
	udev->quirks |= usb_detect_static_quirks(udev,
			usb_amd_resume_quirk_list);

udev->quirks ^= usb_detect_dynamic_quirks(udev);

if (udev->quirks)
	dev_dbg(&udev->dev, "USB quirks for this device: 0x%x\n",
		udev->quirks);
```
<!-- src: drivers/usb/core/hub.c:5204-5204 -->
```c
usb_detect_quirks(udev);
```
读法：
- `for (; id->match_flags; id++)` 以 `match_flags` 为 0 的行作哨兵，表尾由此终止（卡的固定流程第 2 步）。
- `usb_match_device(udev, id)` 是键的比较，不命中就 `continue`，对象保持默认行为。
- `quirks |= (u32)(id->driver_info)` 是合并规则：多行命中按位或累加，这是 R6 说的由查表函数规定一次的地方。
- `usb_detect_quirks` 把结果写进 `udev->quirks`，此后主流程读这个字段（固定流程第 5 步）。
- 第 762 行起 `usb_amd_resume_quirk_list` 是第二张表，命中同一个 `usb_detect_static_quirks` 并以 `|=` 并入，所以合并规则仍只在一处。
- 绑定点是 `drivers/usb/core/hub.c:5204` 的 `usb_detect_quirks(udev)` 这一次调用（固定流程第 3 步）。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/usb/core/quirks.c:193-195 -->
```c
static const struct usb_device_id usb_quirk_list[] = {
	/* CBM - Flash disk */
	{ USB_DEVICE(0x0204, 0x6025), .driver_info = USB_QUIRK_RESET_RESUME },
```
<!-- src: drivers/usb/core/quirks.c:209-210 -->
```c
	/* HP v222w 16GB Mini USB Drive */
	{ USB_DEVICE(0x03f0, 0x3f40), .driver_info = USB_QUIRK_DELAY_INIT },
```
<!-- src: include/linux/usb/quirks.h:30-32 -->
```c
/* device needs a pause during initialization, after we read the device
   descriptor */
#define USB_QUIRK_DELAY_INIT			BIT(6)
```
<!-- src: drivers/usb/core/hub.c:5504-5505 -->
```c
if (udev->quirks & USB_QUIRK_DELAY_INIT)
	msleep(2000);
```
<!-- src: drivers/usb/core/config.c:983-984 -->
```c
if (dev->quirks & USB_QUIRK_DELAY_INIT)
	msleep(200);
```
读法：
- `USB_DEVICE(0x03f0, 0x3f40)` 是表行的键，`.driver_info = USB_QUIRK_DELAY_INIT` 是动作；这两样加上上方的设备名注释就是一行例外。
- `USB_QUIRK_DELAY_INIT` 按行为命名（延迟初始化），不是按厂商命名，对应 R1，起名只靠约定。
- 标志定义上方的注释写明这个位表示什么行为，这是标志定义扩展点的说明。
- `drivers/usb/core/hub.c:5504` 和 `drivers/usb/core/config.c:983` 两处都只测 `quirks & USB_QUIRK_DELAY_INIT`，不比较厂商或型号，对应 R2；这一条同样只靠约定。
- 表行上方的 `/* HP v222w 16GB Mini USB Drive */` 是来源说明扩展点，对应 R4，靠评审把关。

## 3. 检查：写错了谁来拦
<!-- src: drivers/usb/core/quirks.c:193-193 -->
```c
static const struct usb_device_id usb_quirk_list[] = {
```
<!-- src: drivers/usb/core/quirks.c:736-745 -->
```c
mutex_lock(&quirk_mutex);

for (i = 0; i < quirk_count; i++) {
	if (vid == quirk_list[i].vid && pid == quirk_list[i].pid) {
		flags = quirk_list[i].flags;
		break;
	}
}

mutex_unlock(&quirk_mutex);
```
<!-- src: drivers/usb/core/quirks.c:765-765 -->
```c
udev->quirks ^= usb_detect_dynamic_quirks(udev);
```
读法：
- `static const struct usb_device_id usb_quirk_list[]` 的 `const` 由编译器检查，运行中给静态表行赋值会编译不过，对应 R3。
- 运行时覆盖放在另一份可变的 `quirk_list` 里，读它时要拿 `quirk_mutex`，这把锁防的是覆盖入口和查表同时改读。
- `quirks_param_set` 是覆盖的唯一写入口（`drivers/usb/core/quirks.c:28` 的 `quirks_param_set`），对应 R8，只靠约定保证没有第二个入口。
- 第 765 行用 `^=` 合并动态结果：动态表里写了与静态表相同的位，会把该位翻转关掉。这是卡里 R12 点名的反例。
- 表按键排序、键不重复（R5）、行带来源说明（R4）、标志按行为命名（R1）这几条，源码里没有机器检查，这几条只靠约定；表头注释 `drivers/usb/core/quirks.c:188-191` 写着 `Vendor ID` 的排序要求。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：标志集 | `include/linux/usb/quirks.h:32` 的 `USB_QUIRK_DELAY_INIT` 等 |
| 固定流程：例外表与哨兵 | `drivers/usb/core/quirks.c:193` 的 `usb_quirk_list`，`:716` 的 `id->match_flags` 终止 |
| 固定流程：绑定点 | `drivers/usb/core/hub.c:5204` 的 `usb_detect_quirks` 调用 |
| 固定流程：查表与合并 | `drivers/usb/core/quirks.c:711` 的 `usb_detect_static_quirks` |
| 固定流程：结果写进对象 | `drivers/usb/core/quirks.c:755` 的 `udev->quirks` |
| 扩展点：表行的键与动作 | `drivers/usb/core/quirks.c:210` 的 `USB_DEVICE` 与 `.driver_info` |
| R2 主流程只测标志 | `drivers/usb/core/hub.c:5504` 的 `udev->quirks & USB_QUIRK_DELAY_INIT` |
| R3 表是 const | `drivers/usb/core/quirks.c:193` 的 `const` |
| R6 合并规则一处 | `drivers/usb/core/quirks.c:724` 的 `quirks |=` |
| R12 覆盖不应异或 | `drivers/usb/core/quirks.c:765` 的 `^=` |

## 5. 再看一处
MMC 的 `mmc_fixup_device` 是同构的另一个子系统，表行的动作是回调而不是标志位。
<!-- src: drivers/mmc/core/quirks.h:228-237 -->
```c
static inline void mmc_fixup_device(struct mmc_card *card,
				    const struct mmc_fixup *table)
{
	const struct mmc_fixup *f;
	u64 rev = cid_rev_card(card);

	for (f = table; f->vendor_fixup; f++) {
		if (f->manfid != CID_MANFID_ANY &&
		    f->manfid != card->cid.manfid)
			continue;
```
<!-- src: drivers/mmc/core/quirks.h:264-267 -->
```c
		dev_dbg(&card->dev, "calling %ps\n", f->vendor_fixup);
		f->vendor_fixup(card, f->data);
	}
}
```
相同处：const 表、哨兵（这里是 `f->vendor_fixup` 为空）、键逐字段比较、不命中就 `continue`。不同处：命中的行不累加位，而是立即调用 `f->vendor_fixup(card, f->data)`。
