<!-- 由 tools/build_skill.py 从 shapes/S43-defaults-then-customize.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S43-defaults-then-customize.md -->

# S43 先缺省后定制（Defaults Then Customizers）

> **一句话**：框架先把对象建好并填上缺省值，再在对象交出去之前按固定次序调用各方登记的回调：各方只改自己关心的几项，后跑的盖住先跑的；全部跑完由框架统一补齐、校验，通过了才启用。
> **属于**：[X12 钩子](X12-hooks.md)｜**填补的空白**：—（S20 的回调只听，S22 的回调表决，S41 把整个调用包起来；这里的回调改的是框架备好的同一个对象，不表决，也不包裹）｜**证据**：内核 5 家（SCSI、MTD 的 spi-nor、ATA、网络设备、ASoC）。「缺省先设、回调后改」各家都有；「回调只在对象公开之前跑」是 SCSI、spi-nor、网络设备三家，libata 重新识别设备时会再跑一遍，ASoC 每次设参数都跑、改的是这一次的副本；「改完统一校验」只有 SCSI 做全，借的是块层的限制校验。内核都是固定的几层、每层一个槽位，槽位上来了第二方是直接顶掉先来的，没有冲突检查；「开放的有序清单」「两方改同一项怎么办」来自 Spring。置信度 中
> **来源笔记**：候选 C13「分层覆盖的参数来源」（`candidates.md`，当时只确认了 spi-nor 一家）；2026-12-25 对照 Spring Boot 4.2.1 时这种写法反复出现，回 Linux 7.0 补勘到另外四家后升格

## 1. 什么时候用

- 业务文档写「平台给 HTTP 客户端配好超时、连接池和公共拦截器，各业务线只改自己不一样的几项」。
- 写「序列化器全公司一套缺省配置，个别应用要加一个模块、改一下日期格式」。
- 写「设备（或租户）的参数先用通用缺省值，再按厂商、型号改，最后才是使用者自己的配置」。
- 写「启动时先备好运行环境，各组件可以往里加配置来源，应用自己的配置最后说了算」。
- 写「每个出站请求先带上公共请求头，再让业务补自己的」。
- 写「建线程池、连接工厂、缓存管理器时留一个口子让使用者改，但不许整个换掉」。

**不适用的情况，以及容易混淆的构形**

- 回调要说「行不行」：用 **S22 钩子点与裁决栈**。S43 的回调不表决；它返回错误的意思是「我配不了」，结果是整个对象作废，不是「否决这一次操作」。
- 回调只想知道对象建好了，不改它：用 **S20 事件通知链**。
- 想在每次调用的前后都插手：用 **S41 同接口套层**。S43 只在对象启用之前跑一遍。
- 差异能写成一行数据（按型号查表得到几个标志）：用 **S05 例外表**。两者常一起用：SCSI 先按例外表的标志设几项，再调回调（见第 4 节）。
- 各方的要求要长期挂着、随时来去，框架持续维护一个生效值：用 **S25 约束聚合**。
- 各层交的不是代码，而是「项和值」这样的数据（内置缺省、配置文件、环境变量、启动参数），同一项几层都能给、按固定次序定听谁的，还要查得出是哪层定的：用 **S50 分层取值**。上面「各组件往里加配置来源」那一条属于本卡的是「先备好环境、再让各方按次序往里加」这段过程；加进去的几个来源之间谁盖谁，归 S50。
- 使用者要的是整个换掉，不是改几项：那是换实现，用 **S01 接口表** 或 **S03 可切换策略**。
- 没有缺省值，每一步都把上一步的结果加工成新的结果，缺了哪一步都不行：那是加工链，不归本卡。本卡的判据是「一个回调都不登记，对象照样能用」。
- 对象启用之后还要改：本卡只管启用之前。之后的修改用 **S11 校验后原子提交**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 框架建好对象，填上缺省值。一个回调都不登记，这个对象也能用。
2. 对象还没交给任何使用者的时候，按固定次序调用登记的回调：先是通用的，再是更具体的（厂商、型号、模块），最后是使用者的。次序只在一个地方定。
3. 每个回调拿到的是同一个对象（或者同一份草稿），只改自己关心的几项。回调返回错误，整个对象作废，不带着改了一半的结果往下走。
4. 全部跑完，框架收口：没人填的项补上缺省值，由可改项推出来的值在这时候算，整体校验一遍，不合法就拒绝。
5. 校验通过才启用（登记、公开、交给使用者）。启用之后这批回调不再跑。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 定制回调 | 改对象的几项 | 否 | 一个都不登记：对象带着缺省值启用 | 第 2 步；拿到对象或草稿，这时别人还看不到它 |
| 回调所在的层 | 平台、模块、应用等，决定谁先谁后 | 是 | 无缺省；不声明层的回调不接受 | 登记时 |
| 能看到的信息 | 回调除了对象还能读什么（设备型号、环境、请求） | 否 | 只给对象本身 | 第 2 步；固定点越晚，能看到的越多 |
| 出错 | 回调返回错误或抛异常 | 否 | 整个对象不启用 | 第 3 步 |

### 设计旋钮

- **回调怎么排**：固定的几层，每层一个槽位（spi-nor 的厂商级和型号级，`nor->manufacturer->fixups` 先于 `nor->info->fixups`，`drivers/mtd/spi-nor/core.c:2949-2962`）；一个槽位，由实现者自己先调上一层再改（vlan 的 `vlan_setup` 开头先调 `ether_setup`，`net/8021q/vlan_dev.c:1057-1059`）；或者开放的有序清单（Spring 的做法：任意多个，按各自声明的次序值排）。固定几层时一个槽位只挂一方，来了第二方就是直接顶掉（声明要接管这块板子的 ASoC 组件驱动（`ignore_machine`，`sound/soc/soc-core.c:1997`）会把机器驱动填的 `be_hw_params_fixup` 换成自己的，`sound/soc/soc-core.c:2034-2040`），不会两方都跑；开放清单必须定好同序怎么办（R8）。
- **改对象本身，还是改一份草稿**：直接改对象（libata 的 `dev_config`，`include/linux/libata.h:980`）；改草稿，框架校验后一次写回（SCSI 用 `queue_limits_start_update` 取出草稿交给回调，`drivers/scsi/scsi_scan.c:1079-1099`）；改副本，框架存改过的那份（ASoC 的 `hw_params`，`sound/soc/soc-pcm.c:2091-2100`）。草稿的好处是出错时丢掉就行。
- **回调能不能失败**：能，失败则对象不启用（SCSI 的 `sdev_configure` 返回非零，`drivers/scsi/scsi_scan.c:1087-1096`；spi-nor 的 `late_init`，`drivers/mtd/spi-nor/core.c:2951-2953`）；不能，返回类型是 `void`（libata 的 `dev_config`；spi-nor 的 `default_init`，`drivers/mtd/spi-nor/core.h:429`）。
- **收口做多少**：补缺省并校验（块层的 `blk_validate_limits`，`block/blk-settings.c:353`）；只补缺省（spi-nor 的 `die_erase_opcode` 等，`drivers/mtd/spi-nor/core.c:2965-2970`）；没有专门的补缺省和整体校验（libata、ASoC；ASoC 改过的参数后面还要过通用的对称性检查 `soc_pcm_params_symmetry`，`sound/soc/soc-pcm.c:1081`）。
- **一个固定点还是几个**：spi-nor 的参数初始化分四个阶段，缺省值之后的三个阶段都留了钩子（`struct spi_nor_fixups`，`drivers/mtd/spi-nor/core.h:428`）；SCSI 留了两个，探测前的 `sdev_init`（`include/scsi/scsi_host.h:192`）和探测后的 `sdev_configure`（`include/scsi/scsi_host.h:223`）。越晚的点能看到的信息越多：usb-storage 的注释说有些设置不能放进 `sdev_init`，因为那时还不知道设备类型（`drivers/usb/storage/scsiglue.c:130-131`）。
- **对象不可变怎么办**：每个回调返回改过的新对象，框架接着传给下一个。只要有缺省、不登记也能用，仍然归本卡。

### 落地时要定的事
这张卡的内核证据里，每一层只有一个槽位，回调不会并发，也没有人事后去改已经启用的对象。业务系统用开放清单时要逐项定下面几件事。每一条都有检查器穷举给出的反例，见 [formal/X12-hooks.md](https://github.com/amwtke/x-shape/blob/master/formal/X12-hooks.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 同一层的两个回调改了同一项：报错，还是按声明的次序值定先后 | 落地时要定 |
| 回调抛异常时对象已经改了一半：整个丢弃，不带着已改的部分启用 | 落地时要定 |
| 回调不能把对象的引用存下来，启用之后再改 | 写扩展点的人要守 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 对象先有缺省值，一个回调都不登记也能用；回调只写差异 | `scsi_alloc_sdev` 设 `max_device_blocked` 的缺省值时，注释写明设备要改这一项就在 `sdev_configure` 里改（`drivers/scsi/scsi_scan.c:320-322`），这个回调标的是可选（`include/scsi/scsi_host.h:221-223`）；spi-nor 第一步是 `spi_nor_init_default_params`（`drivers/mtd/spi-nor/core.c:3125`）；网络设备在调 `setup` 之前已经填了缺省（`net/core/dev.c:12102-12103`） | 调用前判空：`hostt->sdev_configure`（`drivers/scsi/scsi_scan.c:1085`）、`ap->ops->dev_config`（`drivers/ata/libata-core.c:3187`） |
| R2 | 回调在对象公开之前跑；公开之后这批回调不再跑 | SCSI 在 `queue_limits_start_update` 上面的注释：这时别人还够不到这个队列，所以不用冻结（`drivers/scsi/scsi_scan.c:1077-1079`）；配好了才 `scsi_sysfs_add_sdev`（`drivers/scsi/scsi_scan.c:1127`；异步扫描时登记还要更晚）；网络设备的 `setup` 在分配函数 `alloc_netdev_mqs` 里就调了（`net/core/dev.c:12103`），登记是之后的事 | 调用点的位置，仅约定。不是家家守这条：libata 在错误恢复重新识别设备时会再走一遍 `ata_dev_configure`（`drivers/ata/libata-core.c:3956`），`dev_config` 跟着重跑；ASoC 每次设参数都调一遍，改的是这一次的副本（`sound/soc/soc-pcm.c:2091-2095`） |
| R3 | 次序固定，只在一个地方定：从通用到具体，越具体越靠后 | spi-nor 的注释列出四层，层与层之间写着 `which can be overwritten by`（`drivers/mtd/spi-nor/core.c:3091`）；带钩子的地方都是厂商级先、型号级后（`default_init`，`drivers/mtd/spi-nor/core.c:2796-2801`；这个钩子只在旧的初始化路径 `spi_nor_init_params_deprecated` 上跑，`drivers/mtd/spi-nor/core.c:3016-3020`，和注释列的四层不完全一致）；SCSI 是缺省值、例外表的标志（`BLIST_MAX_512`，`drivers/scsi/scsi_scan.c:1080`）、`sdev_configure`（`drivers/scsi/scsi_scan.c:1086`）；网络设备是核心的缺省、`setup`（`net/core/dev.c:12103`），设备建好之后才写使用者给的属性，例如 `IFLA_MTU`（`net/core/rtnetlink.c:3688-3696`） | 顺序写死在一个函数里 |
| R4 | 回调只改传进来的对象或草稿，不另建一个，也不绕过它去写已经生效的那份 | SCSI 的回调拿到的是草稿 `&lim`（`drivers/scsi/scsi_scan.c:1086`），usb-storage 的实现改队列限制时只写草稿里的 `lim->max_hw_sectors`（`drivers/usb/storage/scsiglue.c:106`），别的项直接设在传进来的设备对象上（例如 `sdev->use_10_for_ms`，`drivers/usb/storage/scsiglue.c:161`），这些不经块层的校验；ASoC 的回调改的是副本 `hw_params`（`sound/soc/soc-pcm.c:2095`） | 仅约定。有草稿的：创建之后的修改都走提交函数写回（`q->limits = *lim`，`block/blk-settings.c:577`），但没有机制拦住别处直接写 |
| R5 | 回调失败，整个对象不启用，草稿丢掉 | SCSI 先 `queue_limits_cancel_update`（`drivers/scsi/scsi_scan.c:1088`）再返回 `SCSI_SCAN_NO_RESPONSE`（`drivers/scsi/scsi_scan.c:1096`）；spi-nor 的 `late_init` 出错直接返回（`drivers/mtd/spi-nor/core.c:2951-2953`）；ASoC 走 `unwind`（`sound/soc/soc-pcm.c:2096-2097`） | 返回值 |
| R6 | 全部回调跑完由框架收口：没人填的补缺省，整体校验一次，不过就拒绝 | SCSI 调 `queue_limits_commit_update`（`drivers/scsi/scsi_scan.c:1099`），里面的 `blk_validate_limits`（`block/blk-settings.c:565`）把没填的补上（`block/blk-settings.c:364-365`、`block/blk-settings.c:400-401`），不合法返回 `-EINVAL`（`block/blk-settings.c:402-403`）；spi-nor 补 `die_erase_opcode` 等缺省（`drivers/mtd/spi-nor/core.c:2965-2970`），再检查 `page_size`（`drivers/mtd/spi-nor/core.c:3143`）；网络设备补 `tx_queue_len`（`net/core/dev.c:12105-12107`）。使用者给的 MTU 写进去之前过 `dev_validate_mtu`（`net/core/rtnetlink.c:3691`），那是写单项时的检查，不算整体收口 | 校验函数；libata 和 ASoC 没有专门的收口 |
| R7 | 由可改项推出来的值，等回调全部跑完再算 | libata 的注释：诊断失败的告警要放在 `dev_config` 之后，因为回调可能把这个标志清掉（`drivers/ata/libata-core.c:3190-3195`；清掉 `ATA_QUIRK_DIAGNOSTIC` 的例子在 `drivers/ata/pata_it821x.c:523`）；SCSI 在回调之后按改过的队列深度重建预算表（`scsi_realloc_sdev_budget_map`，`drivers/scsi/scsi_scan.c:1111-1112`） | 仅靠代码顺序 |
| R8 | 同一层的两个回调改同一项：要么报错，要么按声明的次序值定先后，不许靠登记顺序、类路径顺序碰运气 | 内核里没有对应物：每层只有一个槽位，来了第二方是直接顶掉（见「回调怎么排」） | **迁移新增**。业务侧检查办法：收口时发现同一项被同一层的两方写过，抛异常；或者要求同层的回调必须声明互不相同的次序值 |
| R9 | 框架声明哪些项是锁定的，回调不许改；收口时核对 | 内核里没有对应物：SCSI 的收口只查取值合不合法，不查是谁改的 | **迁移新增**。检查办法：草稿对锁定项的修改方法直接抛异常。只在收口时和缺省值比较不够：回调把锁定项写回同一个值，比不出来，这一项的来源却记成了它 |
| R10 | 记下每一项最后是谁设的 | 内核里没有对应物 | **迁移新增**。检查办法：改了一项之后能查到「层 / 回调名」 |
| R11 | 回调不保存对象的引用；启用的是一份不可变的结果 | 内核里没有对应物：靠驱动自觉 | **迁移新增**。检查办法：启用之后再调草稿的修改方法，抛异常，已经启用的对象不变 |

**R6 在现成的框架里常常是缺的（2026-12-25 补）**：对照 Spring 四个项目时归到本卡的 51 条里，有 18 条的定制链改完就直接建对象：没人填的不补，整体不再验一遍，校验要么在被建的那个库里，要么没有。归类时这种仍算本卡（先缺省后改、次序固定都在），只把「收口」记成缺的一环。自己写的时候这一步不能省：回调全部跑完，由框架补缺省、算推出来的值、整体校验一次，不过就不启用（第 7 节硬规则 6）。

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S43-defaults-then-customize.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S43-defaults-then-customize.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| SCSI | `scsi_add_lun`（`drivers/scsi/scsi_scan.c:875`） | 主机模板的 `sdev_configure`（`include/scsi/scsi_host.h:223`） | `grep -rlE "[.>]sdev_configure[[:space:]]*=" --include='*.c' .` 得 58 个文件（56 个写在主机模板的初始化里，2 个是运行时用 `->` 赋值） | usb-storage 的实现（`drivers/usb/storage/scsiglue.c:91`） |
| MTD 的 spi-nor | `spi_nor_init_params`（`drivers/mtd/spi-nor/core.c:3117`） | `struct spi_nor_fixups` 的 6 个钩子（`drivers/mtd/spi-nor/core.h:428`），厂商和型号各挂一份 | `grep -rE "struct spi_nor_fixups [a-z0-9_]+ =" --include='*.c' drivers/mtd/spi-nor` 得 29 个实例 | `spi_nor_late_init_params`（`drivers/mtd/spi-nor/core.c:2944`） |
| ATA（libata） | `ata_dev_configure`（`drivers/ata/libata-core.c:2938`） | 端口操作表的 `dev_config`（`include/linux/libata.h:980`） | `grep -rlE "\.dev_config[[:space:]]*=" --include='*.c' drivers/ata` 得 8 个文件 | `drivers/ata/libata-core.c:3187-3188` |
| 网络设备 | `alloc_netdev_mqs`（`net/core/dev.c:12024`） | 创建者传进来的 `setup` 函数 | 没数 | `vlan_setup`（`net/8021q/vlan_dev.c:1057`）、`ether_setup`（`net/ethernet/eth.c:342`） |
| ASoC | 后端参数那一段（`sound/soc/soc-pcm.c:2091-2100`） | 音频链路的 `be_hw_params_fixup`（`include/sound/soc.h:760`） | `grep -rlE "[.>]be_hw_params_fixup[[:space:]]*=" --include='*.c' sound` 得 55 个文件 | `snd_soc_link_be_hw_params_fixup`（`sound/soc/soc-link.c:43`） |

**怎么数独立子系统**：SCSI、MTD、ATA、网络、声音五个子系统各有各的维护者。libata 架在 SCSI 中间层之上，把这两家并成一家也还有 4 家。

**内核和 Spring 的差别**：内核里的回调槽位是结构上固定的（主机模板里一个 `sdev_configure`，厂商和型号各一份 `fixups`），谁先谁后由调用它们的那个函数写死；一个槽位只挂一方，来了第二方是直接顶掉，不会两方都跑。Spring 是开放的清单：任何模块都能登记一个定制器，框架按次序值排，同序的两方改了同一项，后跑的悄悄盖住先跑的。所以 R8 到 R11 在内核里找不到对应，全部标了迁移新增。

**业界里的同一种做法**：对照 Spring Framework 7.1.1、Spring Security 7.2.1、Spring Boot 4.2.1 时归到这一类的共 33 条（25 条贴合、8 条部分；Spring 14 条、Security 4 条、Boot 15 条）。例子页两页：[装配时让各家依次改同一个对象](https://github.com/amwtke/x-shape/blob/master/archs/spring/x12/S43-mutate-in-place.md)（Spring）、[平台默认能盖，各方撞了就报错](https://github.com/amwtke/x-shape/blob/master/archs/spring-boot/x12/S43-defaults-first-user-last.md)（Boot）。这 33 条里，回调跑完后框架还有收口动作的 15 条（其中 11 条带检查，4 条只是补齐或调整），其余 18 条改完直接拿去用（改完直接 build 出最终对象、不另做检查的也算在这 18 条里）。所以第 4 步「收口」在 Spring 里也不是家家都做，照着写的时候按本卡的规则补上，不要照框架省掉。

### 最小真实示例

`scsi_add_lun`（`drivers/scsi/scsi_scan.c:875`）的后半段，五步里的第 2 步到第 4 步（第 5 步的登记在更后面的 `scsi_sysfs_add_sdev`，`drivers/scsi/scsi_scan.c:1127`）：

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

由构形决定的：`lim` 是从当前限制抄出来的草稿，已经带着缺省值；先按例外表的标志改，再交给驱动的 `sdev_configure` 改；回调出错就丢掉草稿，设备不启用；最后 `queue_limits_commit_update` 校验并一次写回。驱动不写 `sdev_configure`，这一段照样走完。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「平台给缺省配置」 | 定义里的缺省值函数，第 1 步调用；不依赖任何回调 |
| 「各业务线只改不一样的几项」 | 定制回调：入参是草稿，没有返回值，只调几个 set 方法 |
| 「应用的配置最后说了算」 | 层的次序：平台、模块、应用，只在定义里写一次 |
| 「这一项谁也不许改」 | 锁定项清单，收口时核对 |
| 「配错了启动就要报出来」 | 收口的校验函数，不过就抛异常，对象不启用 |
| 「线上这个超时是谁改成 15 秒的」 | 每一项的来源记录 |
| Spring Boot 的各种 `Customizer`、`EnvironmentPostProcessor`，Spring 的 `BeanFactoryPostProcessor` 式的就地修改 | 业界里的同一种做法 |

### 落地草图

示意，不是定稿 API。

```java
Customizable<HttpSettings.Draft, HttpSettings> http = Customizable
    .<HttpSettings.Draft, HttpSettings>builder("出站 HTTP 客户端")
    .defaults(d -> d.connectTimeout(ofSeconds(2)).readTimeout(ofSeconds(5)).maxConnections(50))  // 第 1 步
    .layers("平台", "模块", "应用")                      // 次序只在这里定，越靠后越优先
    .locked("tlsMinVersion")                             // 回调不许改的项
    .finish(d -> { d.fillMissing(); d.validate(); })     // 第 4 步：补齐并校验
    .freeze(HttpSettings.Draft::toImmutable)             // 第 5 步：启用的是不可变对象
    .build();

http.register("模块", "支付", d -> d.readTimeout(ofSeconds(15)));    // 只写差异
http.register("应用", "对账任务", d -> d.maxConnections(8));

HttpSettings settings = http.create();   // 同层两方改同一项、写了锁定项、校验不过，都在这里抛异常
settings.origin("readTimeout");          // 返回「模块/支付」：这一项最后是谁设的
```

### 定义构建期应检查的规则

- 必须有缺省值函数，并且只跑缺省值函数得到的对象能通过校验（R1、R6）。
- 必须声明层的次序；登记回调时给的层不在清单里，抛异常（R3）。
- 同一层的两个回调写了同一项，抛异常，除非两者声明了不同的次序值（R8）。
- 回调写锁定项（哪怕写的是原值），当场抛异常（R9）。
- 任何一个回调抛异常，`create()` 抛异常，不返回对象（R5）。
- 启用之后再调草稿的修改方法，抛异常（R11）。

### 典型场景

- 出站 HTTP 客户端：平台定超时和连接池的缺省值，模块按下游改读超时，应用最后改连接数；TLS 最低版本锁定。
- 租户配置：平台缺省、行业模板、租户自己的覆盖，三层依次盖；启用前整体校验，校验不过的租户不上线。
- 启动环境：框架先放好命令行参数和缺省属性，各组件往里加配置来源，应用的配置文件最后加载；全部加载完才开始建组件。

## 6. 与其它构形的关系

- **S22 钩子点与裁决栈（最易混淆）**：都是主流程在固定点上挨个调登记的回调。S22 的回调交一个结论，框架按结论决定往不往下走，回调不改主流程手里的对象；S43 的回调改对象，不给结论。判别办法：把回调的返回值扔掉，事情还对不对。对，是 S43；不对，是 S22。
- **S20 事件通知链**：S20 的听者不能改发布方的东西；S43 的回调就是来改的。
- **S41 同接口套层**：S41 每次调用都经过每一层；S43 只在对象启用前跑一遍，之后调用不经过回调。
- **S05 例外表**：S05 把差异写成数据，按钥匙查表；S43 把差异写成代码。内核里常是先 S05 后 S43：SCSI 先按例外表的标志改草稿，再调驱动的回调。
- **S11 校验后原子提交**：S43 的收口用的就是 S11：草稿改完，校验通过，一次写回。S43 管的是「谁、按什么次序来改」，S11 管的是「改完怎么生效」。
- **S25 约束聚合**：S25 的各方把要求长期挂着，谁来谁走都要重算生效值；S43 是一次性的，启用之后不再问。合并规则也不同：S25 取最严的，S43 是后跑的盖住先跑的。
- **S01 接口表、S03 可切换策略**：使用者想整个换掉，用它们；只想改几项，用 S43。同一个组件常常两条路都留：给一个自己的实现就整个顶掉缺省的，否则在缺省的上面跑定制回调。
- **S06 能力协商与回退**：S06 是两边各报能力取交集；S43 是一边备好、另一边单方面改。

## 7. 给 coding agent 的约束

**选型判据**：框架能备出一个不用任何人插手就能用的对象；别的模块只想改其中几项；改动发生在对象启用之前；回调不需要说「行不行」。

**硬规则**

1. 先建对象、填缺省值，再调回调。只跑缺省值得到的对象必须能通过校验。
2. 回调在对象交给任何使用者之前跑完；启用之后不再跑，也不许再改。
3. 层的次序只在定义里写一次：从通用到具体，使用者最后。回调自己不能决定先后。
4. 回调的入参是草稿，没有返回值（对象不可变时返回新对象）；回调里不新建对象，不保存草稿的引用。
5. 任何一个回调出错，整个对象不启用；不许捕获异常后带着改了一半的草稿继续。
6. 全部回调跑完由框架收口：补缺省，算推出来的值，整体校验；校验不过就抛异常。
7. 同一层的两个回调改同一项，在收口时报错，或者要求它们声明不同的次序值。
8. 锁定项在定义里声明，草稿上对它的修改方法直接抛异常；不要只在收口时比较取值。
9. 每一项记下最后是哪一层的哪个回调设的。

**验收办法**

- 一个回调都不登记，断言得到的对象能用、通过校验。
- 平台层和应用层都改同一项，断言结果是应用层的；把登记的先后倒过来，结果不变。
- 同一层登记两个回调改同一项，断言抛异常。
- 让一个回调抛异常，断言拿不到对象，后面的回调没有被调用。
- 让回调写锁定项，写新值和写原值各试一次，断言都抛异常。
- 让回调设一个不合法的值，断言收口时抛异常，对象没有启用。
- 启用之后再调草稿的修改方法，断言抛异常，已启用的对象不变。
- 查某一项的来源，断言返回的是最后改它的那一层和回调名。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **内核证据的真实状态（如实写）**：
  - 五步流程 SCSI 最全：缺省值、公开前调回调、草稿、出错丢弃、校验后写回、然后才登记。校验用的是块层现成的函数，不是 SCSI 自己的。
  - spi-nor 层次最清楚，注释把四层和覆盖方向都写了出来（代码里第二层的 `default_init` 只在旧路径上跑，和注释不完全一致）；收口只补缺省，参数收尾处的校验只有一项（页大小是不是 2 的幂）。
  - libata 和 ASoC 只有前三步：缺省、回调、接着用，没有专门的收口；它们的回调也不只在公开之前跑（libata 重新识别设备时再跑，ASoC 每次设参数都跑，见 R2）。网络设备的 `setup` 之后只补一项缺省，校验发生在更晚的登记阶段，本卡没有读登记那一段。
  - 没有一家是开放清单，没有一家检查「两方改同一项」（ASoC 的槽位上来了第二方是直接顶掉），没有一家记来源。R8 到 R11 标了迁移新增。
  - 结论：内核能证明的是「缺省先设、公开前按固定层次改、出错整体放弃、改完收口」这条主线，但不是每家都走全：「缺省先设、回调后改」5 家都有；「只在公开前改」是 SCSI、spi-nor、网络设备 3 家；回调能报错并整体放弃的是 SCSI、spi-nor、ASoC 3 家，libata 和网络设备的回调没有返回值；有收口动作的是 SCSI、spi-nor、网络设备（见 R6），整体校验做全的只有 SCSI。开放清单下的冲突处理来自 Spring，而 Spring 自己多数也只是按次序值排、后者胜，没有冲突检查。置信度 中。
- **候选 C13 当时没升格的原因是复现不足**（只确认了 spi-nor）。这次补勘找到的另外四家，和 spi-nor 的差别是：它们大多只有一层回调，不是多层覆盖链。所以本卡的名字没有沿用「分层覆盖」，把多层当成「回调怎么排」这个旋钮的一种取值。
- **没有读的**：MMC 的 `init_card`、PHY 的 `config_init`、regulator 的约束应用看起来是同类，没有读；网络设备登记阶段（`register_netdevice`）的校验没读；SCSI 的 `sdev_init` 只看了声明和调用点。
- **规模数字**：第 4 节的四个计数是写卡当天在 Linux 7.0 上跑出来的，命令写在表里（`[.>]` 同时匹配 `.x =` 和 `->x =` 两种写法）。
- **形式检查查出并已回写的一处（2026-12-25）**：R9 原来的检查办法是收口时把锁定项和缺省值比较，查不出「写了但值没变」，已改成在草稿的修改方法上拦。反例在 [formal/X12-hooks.md](https://github.com/amwtke/x-shape/blob/master/formal/X12-hooks.md)。
- 业务侧 `Customizable` 是示意，未编译。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`。写完后做了一遍独立的第二遍核对（换一个模型逐条回源，包括不带行号的句子）：查出 17 处，其中 7 处是错（例如把 spi-nor 说成四个阶段都有钩子、把「公开之后不再跑」说成各家都守、漏数了用 `->` 赋值的两个 SCSI 驱动），其余是说得比源码强，已全部回源确认并改正。同一天独立复核 X12 构形页时又连带查出本卡 3 处：R4 说 usb-storage 的实现只写草稿里的一项是错的（它还直接设设备对象上的一批标志）；ASoC 顶掉槽位漏了前提（组件驱动要声明接管这块板子）；第 8 节的结论没写明各条主线分别是几家。都已回源确认并改正。见 `shapes/README.md` 的增补记录。
- **2026-12-25 补了一段「R6 在现成的框架里常常是缺的」**（第 3 节表后）：18 条这个数取自 `archs/` 四个项目的流程数据里「改完框架怎么收口」这一环标成没有的条目。这一段是提醒，不改规则本身。
