# Zone 12：外设总线与设备框架（请求对象、显式状态机、quirk 表、错误恢复）

> 范围：`drivers/usb/{core,gadget,typec/tcpm,storage}`、`drivers/input`、`drivers/hid`、`drivers/tty`（含 serial_core）、`drivers/virtio`、`drivers/pci`、`drivers/net/phy`、`drivers/i2c/i2c-core-base.c`、`drivers/spi/spi.c`、`drivers/mmc/core`、`net/bluetooth/hci_sync.c` 及对应文档。
> 实际读过的核心文件（片段读取，路径相对源码树根）：`include/linux/usb.h`、`drivers/usb/core/{urb,hub,quirks,driver,message}.c`、`include/linux/usb/{composite,tcpm}.h`、`drivers/usb/gadget/{composite,configfs,functions}.c`、`drivers/usb/typec/tcpm/tcpm.c`、`drivers/usb/storage/{unusual_devs.h,usb.c,usual-tables.c}`、`drivers/input/input.c`、`drivers/hid/{hid-core,hid-quirks}.c`、`drivers/tty/{tty_ldisc,tty_buffer,n_tty}.c`、`drivers/tty/serial/serial_core.c`、`drivers/virtio/{virtio,virtio_ring}.c`、`drivers/pci/{quirks.c,pci.h,pcie/err.c,hotplug/pciehp*}`、`include/linux/pci.h`、`drivers/net/phy/{phy,phy_device,phylink}.c`、`drivers/i2c/i2c-core-base.c`、`drivers/spi/spi.c`、`drivers/mmc/core/{core.c,card.h,quirks.h}`、`net/bluetooth/hci_sync.c`、`Documentation/PCI/pci-error-recovery.rst`、`Documentation/driver-api/usb/{URB,anchors}.rst`。
> 未读或只做计数：`udc/core.c` 内部、`pcie/aer.c`、`phy_device.c` probe、virtio 与 phy 文档。
> 所有计数是本次会话用 `rg -c` / `rg -l` 得到的数字，口径写在各节。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 12.1 | 异步请求对象 + 完成回调 + 同步外观（URB） | 填请求对象，提交即返回，完成时回调；同步版是 core 加的 completion | `drivers/usb/core/urb.c:367-381` | usb_submit_urb 804 处/221 文件 | 高 |
| 12.2 | ID 表绑定 + 动态 ID | 驱动只声明 id_table 与 probe/disconnect，匹配绑定归 bus core | `include/linux/usb.h:1244-1262` | usb 驱动 324 文件；hid 139；virtio 28 | 高 |
| 12.3 | quirk 表族 | 把「某设备有毛病」写成键加动作的表项 | `drivers/mmc/core/quirks.h:228-267` | 7 种载体 | 高 |
| 12.4 | 阶段化钩子注册表（PCI fixup） | 宏把键加回调放进按阶段命名的链接段 | `drivers/pci/quirks.c:211-261` | 约 1112 处/68 文件 | 高 |
| 12.5 | X-macro 状态机 + 延时转移（TCPM） | 单一转移入口，hrtimer 延时，单线程 worker | `drivers/usb/typec/tcpm/tcpm.c:1411-1438` | 138 状态，233 次转移调用 | 高（单实例） |
| 12.6 | 轮询状态机 + 槽位默认回落（phylib） | 8 状态，delayed work；空槽走 genphy_* | `drivers/net/phy/phy.c:1515-1633` | phy_driver 64 文件 | 高 |
| 12.7 | 槽位状态机 + 事件位（pciehp） | 6 状态 + 状态锁 + pending_events | `drivers/pci/hotplug/pciehp.h:120-154` | 单实例 | 中高 |
| 12.8 | 错误恢复阶梯 + 投票合并（PCI ERS） | core 持阶梯，驱动返回投票码 | `drivers/pci/pcie/err.c:24-46,210-299` | 91 文件 | 高 |
| 12.9 | 状态握手 + 特性协商（virtio） | core 按序置状态位，特性取交集 | `drivers/virtio/virtio.c:270-365` | virtio 驱动 28 文件 | 高 |
| 12.10 | 双向晚绑定（input） | handler 与 device 互相找，handle 连接 | `drivers/input/input.c:2378,2452-2470` | 单实例 | 中高 |
| 12.11 | 阶段表 + 串行命令队列（hci_sync） | NULL 结尾函数表，首错即停 | `net/bluetooth/hci_sync.c:3620-3658` | 54 步/10 张表 | 高 |
| 12.12 | function 注册表 + configfs 组合（gadget） | 名字到 alloc 的注册表，mkdir 实例化，symlink 组合 | `drivers/usb/gadget/functions.c:12-109` | 19 个 .c 使用宏 | 中高 |
| 12.13 | 多来源状态归并（phylink_resolve） | 分状态由各源更新，resolve 重算总状态 | `drivers/net/phy/phylink.c:1608-1720` | 单函数 | 中 |
| 12.14 | 三层 ops + 中间层吸收（tty/serial_core） | 驱动填 uart_ops，serial_core 实现 tty 层 | `drivers/tty/serial/serial_core.c:2653-2711` | uart_ops 77 文件 | 高 |
| 12.15 | 事件位聚合 + 单线程消费（种子外） | 回调只置位，worker 一次取走位图 | `tcpm.c:6432-6445` 等 | 3 个子系统 | 中高 |
| 12.16 | 控制器限制声明 + core 前置校验（种子外） | 驱动声明限制，core 统一拒绝 | `drivers/i2c/i2c-core-base.c:2155-2239` | 52 文件 | 中高 |
| 12.17 | 重试阶梯（种子外） | 次数、半程断电、换方案写成常量阶梯 | `drivers/usb/core/hub.c:2884-2931` | 仅 USB | 低中 |

## 形状实例

### 12.1 异步请求对象 + 完成回调 + 同步外观（URB Request Object）

- **本质**：请求是可填充的数据对象，提交立即返回，结果经对象里的 `complete` 回调送达；同步调用是 core 在同一对象上加 completion；在途请求可挂 anchor 成组取消。
- **内核里解决的问题**：设备 IO 慢且可能随时被拔掉，需要驱动写「发起加回调」，由 core 掌握取消、拔出、重复提交、状态码的不变式。
- **骨架**：
  - `usb_submit_urb` 入口：`complete` 为空返回 `-EINVAL`（`drivers/usb/core/urb.c:376-377`）；在途重复提交 `WARN_ONCE` 并返回 `-EBUSY`（`:378-381`）；设备已拔出返回 `-ENODEV`（`:383-385`）；端点、方向、长度、maxpacket 检查，注释「so HCDs can rely on clean data」（`:399-444`）。
  - `usb_kill_urb`：`atomic_inc(&urb->reject)` 后 unlink，再 `wait_event` 等 `use_count` 归零（`:703-720`）。
  - anchor：`usb_anchor_urb`（`:126-140`）、`usb_kill_anchored_urbs`（`:812`）、`usb_wait_anchor_empty_timeout`（`:941`）、`usb_scuttle_anchored_urbs`（`:987`）。
  - 同步外观：`usb_start_wait_urb`（`drivers/usb/core/message.c:51`），`usb_control_msg`（`:150`）、`usb_bulk_msg`（`:373`）基于它。
- **槽位**：`usb_fill_bulk_urb` 等填 dev、pipe、buffer、`complete_fn`、`context`（`include/linux/usb.h:1731-1745`，另 `:1696`、`:1771`）；回调类型 `usb_complete_t`（`:1440`）。
  ```c
  static inline void usb_fill_bulk_urb(struct urb *urb, struct usb_device *dev,
  				     unsigned int pipe, void *transfer_buffer,
  				     int buffer_length, usb_complete_t complete_fn,
  				     void *context)
  {
  	urb->dev = dev;
  	urb->pipe = pipe;
  	urb->transfer_buffer = transfer_buffer;
  	urb->transfer_buffer_length = buffer_length;
  	urb->complete = complete_fn;
  	urb->context = context;
  }
  ```
- **不变式**：(1) 在途期间不得重复提交；(2) `complete` 必须非空；(3) `usb_kill_urb` 返回时回调已结束，且不得在 disconnect 返回后调用（`urb.c:700-701`）；(4) 不得在中断上下文或持自旋锁时调用 kill（`:696-698`）；(5) poison 后重提交返回 `-EPERM`（`:735-737`）。
- **强制手段**：入口错误码、`WARN_ONCE`（`:379`）、`might_sleep()`（`:705`）、文档 `Documentation/driver-api/usb/URB.rst:23` 与 `anchors.rst`。无编译期检查。回调上下文限制的逐字文档未核实。
- **典型实现者**：hub 自身用 `usb_fill_int_urb(hub->urb, ..., hub_irq, ...)`（`drivers/usb/core/hub.c:1725`），回调只置位唤醒 worker（见 12.15）。
- **复现计数**：`rg -c "usb_submit_urb\(" --glob '*.c' drivers` 求和 804、221 文件；`usb_fill_(bulk|int|control)_urb` 200 文件；`usb_kill_urb|usb_kill_anchored_urbs` 216 文件；`usb_anchor_urb` 50 文件。同构：`spi_message` 的 `complete`/`status`（`include/linux/spi/spi.h:1190,1216-1218`）、`mmc_request` 的 `done`（`include/linux/mmc/core.h:149-157`）、virtqueue 的 `callback`（`include/linux/virtio.h:34-36`）；同步外观同构 `__spi_sync` 用 `DECLARE_COMPLETION_ONSTACK`（`drivers/spi/spi.c:4644-4647`）。
- **7.0 现状**：新增 `usb_bulk_msg_killable`（`message.c:422`），同步外观仍在增加变体。
- **业务类比**（猜想）：异步任务请求对象，调用方填带回调的请求，引擎负责重复提交检测、可取消、按组取消、同步外观。错误码分层可当背压语义。
- **与其它形状的关系**：anchor 是按组取消的在途集合；与 12.11 命令队列、12.15 事件位是不同粒度的在途管理。
- **置信度**：高。

### 12.2 ID 表绑定 + 动态 ID（ID-Table Binding）

- **本质**：驱动声明能处理哪些设备的数据表和 probe/disconnect；匹配、绑定、解绑由 bus core 做；sysfs 可运行时追加 ID 并重探测。
- **骨架**：USB 的 `usb_register`/`module_usb_driver`（`include/linux/usb.h:1353,1366`）；core 把驱动回调换成 `usb_probe_interface`/`usb_unbind_interface`（`drivers/usb/core/driver.c:1070-1071`，实现 `:318,428`）；匹配 `usb_match_one_id_intf`（`:687`）、`usb_device_match_id`（`:837`）、bus `.match = usb_device_match`（`:2078`）。动态 ID：`usb_store_new_id`（`:42-112`）；PCI 同构 `pci_add_dynid`，注释「add a new PCI device ID to this driver and re-probe devices」（`drivers/pci/pci-driver.c:33,53-79`）。HID 的 `hid_match_device`（`drivers/hid/hid-core.c:2652-2675`），virtio 的 `virtio_dev_match`（`drivers/virtio/virtio.c:85`）。
- **槽位**：`struct usb_driver` 的 `probe(intf, id)`、`disconnect(intf)`、`suspend/resume/reset_resume/pre_reset/post_reset`（`include/linux/usb.h:1244-1262`）；id 行宏族 `USB_DEVICE`（`:1014`）、`USB_DEVICE_INTERFACE_CLASS`（`:1044`）、`USB_INTERFACE_INFO`（`:1107`）、`USB_DEVICE_AND_INTERFACE_INFO`（`:1127`）。
  ```c
  #define USB_DEVICE(vend, prod) \
  	.match_flags = USB_DEVICE_ID_MATCH_DEVICE, \
  	.idVendor = (vend), \
  	.idProduct = (prod)
  ```
- **不变式**：(1) 表以 `MODULE_DEVICE_TABLE(usb, ...)` 导出以支持自动加载（364 文件）；(2) 匹配键是数据，probe 只在匹配后调用；(3) disconnect 返回前驱动须停掉 IO（见 12.1）；(4) 动态项与静态项走同一匹配函数。
- **强制手段**：类型 `struct usb_device_id`、宏、modpost 别名（未读）。
- **典型实现者**：`drivers/usb/storage/usb.c:1253`（`.id_table = usb_storage_usb_ids`）。
- **复现计数**：`rg -l "module_usb_driver|usb_register\(" --glob '*.c'` 324 文件；`USB_DEVICE\(` 全树 7235 次（含 quirk 表）；`struct hid_driver` 139 文件，`module_hid_driver` 114 文件；virtio 28 文件。抽查 `usb.c:1253` 确为 usb_driver 初始化。
- **7.0 现状**：HID、virtio bus 均沿用。
- **业务类比**：按 key 选择实现的注册表（z00 空白之一）。实现方声明键表加回调，框架匹配，键表可运行时追加。
- **与其它形状的关系**：与 12.3 同为键表驱动；12.10 是其双向晚绑定版。
- **置信度**：高。

### 12.3 quirk 表族（Quirk Table）

- **本质**：「设备 X 有毛病」写成一行表项（键加标志位或回调），core 在固定时机查表应用。
- **骨架**：各子系统自己的查表函数（见表）。**槽位**：表项。
- **不变式**：(1) 表按键排序，头注释要求按 VendorID 再 ProductID（`drivers/usb/storage/unusual_devs.h:19-22`），提交需附 `/sys/kernel/debug/usb/devices`（`:23-30`）；(2) 表项旁注释设备与症状（`drivers/mmc/core/quirks.h:19-23`）；(3) 动作为位标志（由别处 `if (quirks & X)` 读）或匹配点即时执行的回调；(4) 允许运行时覆盖。
- **强制手段**：类型化表项；USB 的 `quirks_param`（`drivers/usb/core/quirks.c:26-28,163`）与 `udev->quirks ^= usb_detect_dynamic_quirks(udev)`（`:762`）；HID 的 `hid_modify_dquirk`/`hid_quirks_init`（`hid-quirks.c:1160,1239`）。表是否有序无机器检查（未找到）。

| 载体 | 定义 | 匹配键 | 动作 | 应用时机 | 条目数 |
|---|---|---|---|---|---|
| USB 设备 | `usb_quirk_list[]`（`quirks.c:193`），另 `usb_interface_quirk_list`（`:613`） | `USB_DEVICE(vid,pid)` | `driver_info = USB_QUIRK_*` 位（19 个） | `usb_detect_quirks`（`hub.c:5204`，`quirks.c:753-775`） | 140 |
| USB 存储 | `UNUSUAL_DEV(...)`，同一头文件 include 两次（`usual-tables.c:24-33`、`usb.c:188-208`） | vid、pid、bcdDevice 区间 | 名称、协议、传输、`init_function`、`US_FL_*` | probe 按索引取并行数组（`usb.c:1218-1232`） | 321，另 14 个 unusual_*.h |
| PCI | `DECLARE_PCI_FIXUP_*`（12.4） | vendor、device、class | 回调 | 8 阶段 | 约 1112 |
| HID | `hid_quirks[]`（`hid-quirks.c:27`），另 `hid_have_special_driver`（`:236`）、`hid_ignore_list`（`:767`） | `HID_USB_DEVICE` | `HID_QUIRK_*` 位 | `hid_lookup_quirk`（`:1327`），`hid-core.c:2772,2914` | 约 190 / 约 450（粗计） |
| MMC | `mmc_fixup`（`card.h:49`），5 张表（`quirks.h:18,56,159,177,202`） | CID manfid/oemid/name、rev 区间、年月、cis、ext_csd_rev、of_compatible | 回调 `vendor_fixup(card,data)`，多为 `add_quirk` | `mmc_fixup_device`（`quirks.h:228-267`），5 处调用 | 36 |
| DMI | `struct dmi_system_id`（`include/linux/mod_devicetable.h:587-592`） | `matches[4]` 字符串 | `callback` 加 `driver_data` | 驱动 init 时 `dmi_check_system` | 254 文件定义；`DMI_MATCH(` 4105；`dmi_check_system(` 215 处 |
| hci | 设备对象上的位，驱动 setup 时置位 | 无表 | `HCI_QUIRK_*`（hci.h 约 34 行） | `hci_test_quirk`（`hci_sync.c:3689,3702`） | 62 处/9 文件 |

- **共同模式**：键是出厂标识；动作是位标志或带 data 的回调；core 只在 1 到 5 个固定时机查表；标志位由别处代码读取，形成「表项、标志、行为分支」间接层。
- **7.0 现状**：mmc 表已有 `of_compatible` 与年月字段（`card.h:55-70`）；`unusual_devs.h` 声明「In-kernel mode switching is deprecated」（`:36-43`）。
- **业务类比**：规则表（z00 空白之一）。外部系统缺陷或客户特例写成表项，主干读标志位，不写 `if (customer == X)`；rev 区间、年月可对应版本区间与生效期。
- **与其它形状的关系**：12.4 是其阶段化变体；12.2 是兄弟（动作是选驱动）。
- **置信度**：高。hid 两个数字为粗计。

### 12.4 阶段化钩子注册表（PCI Fixup Section）

- **本质**：一行宏把（键加回调）放进以阶段命名的链接段，core 在生命周期固定节点遍历对应段。
- **骨架**：`enum pci_fixup_pass` 8 阶段：early、header、final、enable、resume、suspend、resume_early、suspend_late（`include/linux/pci.h:2341-2349`）；`pci_fixup_device` 的 switch 把阶段映射到 `__start_pci_fixups_*`（`drivers/pci/quirks.c:211-261`）；遍历 `pci_do_fixups`（`:168-190`）；调用点 `probe.c:2084`（early）、`probe.c:2747`（header）、`pci.c:2003`（enable）、`pci-driver.c:583,680,694,704`、`quirks.c:277`（final）。final 有闸门 `pci_apply_fixup_final_quirks`（`quirks.c:209,226-228`）。
- **槽位**：`DECLARE_PCI_FIXUP_HEADER(vendor, device, hook)` 等（`pci.h:2431-2449`）和带 class 的 `DECLARE_PCI_FIXUP_CLASS_*`（`:2398-2428`）；表项结构 `struct pci_fixup`（`:2329-2338`）。
  ```c
  #define DECLARE_PCI_FIXUP_SECTION(section, name, vendor, device, class,	\
  				  class_shift, hook)			\
  	static const struct pci_fixup __PASTE(__pci_fixup_##name,__LINE__) __used	\
  	__attribute__((__section__(#section), aligned((sizeof(void *)))))    \
  		= { vendor, device, class, class_shift, hook };
  ```
- **不变式**：(1) 同阶段内顺序由链接顺序决定，未找到顺序保证条款；(2) 钩子语义取决于阶段，early 在读 BAR 之前，header 在读配置头之后（`pci.h:2342-2344`）；(3) 慢钩子被计时，超过 10000 微秒打印（`quirks.c:160-164`）。
- **强制手段**：宏与类型、运行时计时告警；未找到「写错阶段」的静态检查。
- **典型实现者**：`drivers/pci/quirks.c`（`^DECLARE_PCI_FIXUP_` 697 处）。全树各阶段（`rg -c "DECLARE_PCI_FIXUP_(CLASS_)?<PASS>\("` 求和）：EARLY 205、HEADER 436、FINAL 332、ENABLE 13、RESUME 50、RESUME_EARLY 42、SUSPEND 7、SUSPEND_LATE 3。
- **复现计数**：`rg -c "DECLARE_PCI_FIXUP_[A-Z_]+\(" --glob '*.[ch]' .` 求和 1112、68 文件（含 pci.h 宏定义行）。其它子系统的同类机制未核对，复现性主要靠 PCI 一家，需标注。
- **7.0 现状**：仍为主机制。
- **业务类比**（猜想）：生命周期固定阶段加一行声明注册钩子，引擎在阶段点按键匹配执行；可部分填「槽位上的权限钩子」空白。
- **与其它形状的关系**：12.3 的阶段化变体。
- **置信度**：中高（复现性仅一个子系统）。

### 12.5 X-macro 状态机 + 延时转移（TCPM）

- **本质**：状态枚举与名字表由同一宏生成；`tcpm_set_state(port, state, delay_ms)` 是唯一转移入口；单线程 worker 串行运行。
- **骨架**：`FOREACH_STATE(S)`（`drivers/usb/typec/tcpm/tcpm.c:37`，约 138 个状态）；`GENERATE_ENUM/GENERATE_STRING`（`:193-202`）；转移 `tcpm_set_state`（`:1411-1438`），有延时则记 `delayed_state` 并启 hrtimer（`mod_tcpm_delayed_work`，`:1370-1378`），无延时直接改 `state`；条件转移 `tcpm_set_state_cond`（`:1440-1452`）用 `enter_state` 防止过期上下文覆盖；worker `tcpm_state_machine_work`（`:5907-5942`）持 `port->lock`，循环到状态不再变化或进入延时；worker 由 `kthread_run_worker` 创建（`:7839`），timer 由 `hrtimer_setup` 建立（`:7849`）。
- **槽位**：`run_state_machine` 的大 switch 里每个 case 是该状态的进入动作，并在内部调用 `tcpm_set_state` 指定下一状态（`:4775` 起）；底层硬件是 `struct tcpc_dev` 的回调（`include/linux/usb/tcpm.h:134-146`）；事件由 `tcpm_cc_change`（`:6515`）等置位。
  ```c
  #define GENERATE_ENUM(e)	e
  #define GENERATE_STRING(s)	#s
  enum tcpm_state {
  	FOREACH_STATE(GENERATE_ENUM)
  };
  static const char * const tcpm_states[] = {
  	FOREACH_STATE(GENERATE_STRING)
  };
  ```
- **不变式**：(1) 只经 `tcpm_set_state` 转移；(2) 状态机内立即转移不重新入队（`state_machine_running`，`:1429-1436`）；(3) 非法状态 `WARN(1, "Unexpected port state %d\n")`（`:5901-5902`）；(4) 转移表不集中，是分散在 233 处 `tcpm_set_state(` 调用里的隐式图（`rg -c`），没有转移合法性表。
- **强制手段**：X-macro 保证枚举与名字同步；日志打印每次转移（`:1415-1425`）；WARN。无静态转移图检查。
- **典型实现者**：`tcpm_register_port` 的调用方：tcpci.c、fusb302.c、wcove.c、qcom_pmic_typec.c（底层实现者只填 `tcpc_dev`）。
- **复现计数**：X-macro 双生成在本分区只有此文件；跨分区未查。因此作为「X-macro 状态机」形状复现不足，作为「单入口转移 + 延时」已见于 phylib 的 `phy_queue_state_machine`（12.6）与 pciehp 的 `schedule_delayed_work`（12.7）。
- **业务类比**（猜想）：审批流状态机，状态名一次声明；延时转移对应超时自动流转；`set_state_cond` 对应「仅当仍在原状态才转移」的乐观校验，这是 statemachine 现有形状可借鉴的点。
- **置信度**：高（对 TCPM），中（作为通用形状）。

### 12.6 轮询状态机 + 槽位默认回落（phylib）

- **本质**：8 状态枚举由 delayed work 驱动；`phy_driver` 槽位为空时 core 回落到 `genphy_*` 通用实现。
- **骨架**：`enum phy_state`：DOWN、READY、HALTED、ERROR、UP、RUNNING、NOLINK、CABLETEST（`include/linux/phy.h:506-515`）；`_phy_state_machine`（`drivers/net/phy/phy.c:1515-1608`）；`phy_state_machine` 持 `phydev->lock` 调用（`:1621-1633`）；调度 `mod_delayed_work`（`:514-519`），`phy_trigger_machine` 立即触发（`:526`），轮询模式下按 `phy_get_next_update_time` 重排（`:1594-1604`）；work 初始化 `INIT_DELAYED_WORK`（`phy_device.c:804`）。
- **槽位**：`struct phy_driver`（`phy.h:1127`）的 `config_aneg`、`read_status` 等；匹配宏 `PHY_ID_MATCH_EXACT/MODEL`（`:1570-1574`），注册 `module_phy_driver`（`:2475`）。默认回落：
  ```c
  int phy_config_aneg(struct phy_device *phydev)
  {
  	if (phydev->drv->config_aneg)
  		return phydev->drv->config_aneg(phydev);
  	...
  	return genphy_config_aneg(phydev);
  }
  ```
  （`phy.c:984-996`）；`phy_read_status` 同样「有槽用槽，否则 `genphy_read_status`」（`phy.h:2342-2350`）。
- **不变式**：(1) 状态赋值集中在 phy.c，`rg -c "phydev->state = "` 为 13 处；(2) 出错经 `phy_error_precise` 先 `WARN` 再进 ERROR（`phy.c:1349-1354`）；(3) 状态机 switch 没有 default 分支，无非法状态处理；(4) 状态变化统一经 `phy_process_state_change` 通知 `link_change_notify`（`:64-72`）；(5) HALTED/ERROR 下不重排，因为会挂起 PHY（`:1594-1604` 注释）。
- **强制手段**：`lockdep_assert_held(&phydev->lock)`（`:1010`），WARN，无静态检查。
- **典型实现者**：`drivers/net/phy/` 下 64 个文件含 `struct phy_driver`，`module_phy_driver|phy_drivers_register` 63 文件。
- **复现计数**：`genphy_read_status|genphy_config_aneg|genphy_soft_reset|genphy_suspend` 在 drivers/net/phy 求和 238、38 文件。「槽位为空走默认」也见于 hid（`report_fixup` 等可选槽）与 input（`handler->match` 可选），但这是通用 ops 惯例，非独立形状。
- **业务类比**（猜想）：策略接口有默认实现，业务方只覆写与默认不同的槽位。
- **置信度**：高。

### 12.7 槽位状态机 + 事件位（pciehp）

- **本质**：6 个 `#define` 状态 + `state_lock` + 原子 `pending_events`，IRQ 线程串行消费。
- **骨架**：状态 OFF、BLINKINGON、BLINKINGOFF、POWERON、POWEROFF、ON（`drivers/pci/hotplug/pciehp.h:120-138`）；请求标志 `DISABLE_SLOT`、`RERUN_ISR`，注释说明它们与 16 位 Slot Status 事件放在同一个字里，所以必须大于 16 位（`:140-154`）；IRQ 线程 `pciehp_ist`（`pciehp_hpc.c:728`）：先处理 `RERUN_ISR`（`:739`），再 `atomic_xchg(&ctrl->pending_events, 0)` 取走整个位图（`:747`），按位调用 `pciehp_handle_button_press`（`:755`）、`pciehp_handle_disable_request`（`:787`）等。
- **槽位**：各 `pciehp_handle_*` 函数内部持 `ctrl->state_lock`，对 `ctrl->state` 做 switch（`pciehp_ctrl.c:167-214`）。按键：ON 变 BLINKINGOFF 并 `schedule_delayed_work(&ctrl->button_work, 5 * HZ)`；再按一次在 5 秒内取消并回原状态；其它状态 `ctrl_err("ignoring invalid state")`（`:210` default 分支）。
- **不变式**：(1) 状态只在持 `state_lock` 时改；(2) 延时转移由 delayed work 实现，取消靠 `cancel_delayed_work`；(3) 非法状态记录并忽略，不 WARN；(4) 事件位一次取走，避免丢事件与重复处理。
- **强制手段**：mutex、日志；未找到静态检查。
- **复现计数**：单实例。其事件位手法在 12.15 与 hub、tcpm 并列。
- **业务类比**（猜想）：带「确认窗口」的状态流转，如 5 秒内可撤销的下架或关停请求，天然对应延时转移。
- **置信度**：中高。

### 12.8 错误恢复阶梯 + 投票合并（PCI ERS）

- **本质**：core 持有恢复阶梯与合并规则，驱动只实现各级回调并返回投票码。
- **骨架**：`pcie_do_recovery`（`drivers/pci/pcie/err.c:210-299`）：先在 `bridge` 子树广播 `error_detected`（`:238-242`，frozen 与 normal 两个入口 `:101-109`）；全体 `CAN_RECOVER` 则广播 `mmio_enabled`（`:244-248`）；`NEED_RESET` 或 frozen 则先复位下游（`:250-256`），再广播 `slot_reset`（`:258-267`）；最终必须是 `RECOVERED` 才广播 `resume`（`:269-273`）；否则 `failed:` 标签对子树调 `report_perm_failure_detected`，传 `pci_channel_io_perm_failure`（`:291-296`，`:111-127`）。
- **槽位**：`struct pci_error_handlers`：`error_detected`、`mmio_enabled`、`slot_reset`、`reset_prepare/done`、`resume`、`cor_error_detected`（`include/linux/pci.h:939-959`）；返回码 `enum pci_ers_result` NONE、CAN_RECOVER、NEED_RESET、DISCONNECT、RECOVERED、NO_AER_DRIVER（`:918-936`）。
- **投票合并规则**（`err.c:24-46`，我读到的实际代码，不是简单取最严）：
  1. `new == NO_AER_DRIVER` 时无条件返回 `NO_AER_DRIVER`（吸收态）。
  2. `new == NONE` 时保持 `orig`（中性）。
  3. `orig` 为 `CAN_RECOVER` 或 `RECOVERED` 时取 `new`。
  4. `orig` 为 `DISCONNECT` 时，仅当 `new == NEED_RESET` 才升级为 `NEED_RESET`，其它保持 `DISCONNECT`。
  5. 其它（如 `orig == NEED_RESET`）保持不变。
  因此严重度偏序是：NEED_RESET 优先于 DISCONNECT（因为 core 还能尝试复位），结果与投票顺序有关。
- **文档原话**（`Documentation/PCI/pci-error-recovery.rst`）：「If all drivers on the segment/slot return PCI_ERS_RESULT_CAN_RECOVER, then the platform should re-enable IOs ... and recovery proceeds to STEP 2 (MMIO Enable).」（`:165-168`）；「If any driver requested a slot reset (by returning PCI_ERS_RESULT_NEED_RESET), then recovery proceeds to STEP 4 (Slot Reset).」（`:170-171`）；resume 条件「if all drivers on the segment have returned PCI_ERS_RESULT_RECOVERED from one of the 3 previous callbacks」（`:378-380`）；STEP 6「The device driver should ... assume the worst. It should cancel all pending I/O, refuse all new I/O」（`:388-395`）。
- **不变式**：(1) 阶梯顺序固定；(2) 回调在 `device_lock` 下调用（`err.c:58,129-142`）；(3) 缺回调的驱动不参与投票，但非桥设备缺 `error_detected` 会投 `NO_AER_DRIVER` 使整棵子树放弃恢复（`:66-77`）；(4) 通道状态转移受守卫：`pci_dev_set_io_state` 用 cmpxchg，从 perm_failure 不能回退，非法转移返回 false，core 记「can't recover (state transition ... invalid)」并投 `NONE`（`drivers/pci/pci.h:742-762`，`err.c:60-65`）。
- **强制手段**：枚举类型、core 合并逻辑、文档；驱动是否遵守「mmio_enabled 不得重启 IO」无机器检查（文档 `:195-209`）。
- **复现计数**：`rg -l "pci_error_handlers" --glob '*.c' drivers` 91 文件；`.slot_reset|.mmio_enabled` 80 文件。
- **7.0 现状**：新增 `cor_error_detected`、`NO_AER_DRIVER` 与 `reset_prepare/done`；pcie_do_recovery 接收 `reset_subordinates` 函数参数，说明复位策略被注入（`:210-212`）。
- **业务类比**（猜想）：「跨步骤的补偿回滚」空白的候选：多参与方各自投票，引擎合并，阶梯逐级升级，最终失败走统一的永久失败通知。
- **置信度**：高。

### 12.9 状态握手 + 特性协商（virtio）

- **本质**：core 在调用驱动 probe 前后按固定顺序置设备状态位；特性取驱动 `feature_table` 与设备特性的交集；任一步失败置 `FAILED`。
- **骨架**：`virtio_add_status`（`drivers/virtio/virtio.c:196-201`，读状态再 OR 写回）；`register_virtio_device` 置 `ACKNOWLEDGE`（`:551`），失败置 `FAILED`（`:570`）；`virtio_dev_probe`（`:270`）置 `DRIVER`（`:280`），读设备特性（`:283`），交集 `driver_features[i] & device_features[i]`（`:305-312`），`virtio_features_ok` 置 `FEATURES_OK` 并回读确认（`:204-229`，调用 `:343`），再调驱动 `probe`（`:347`），驱动没置 `DRIVER_OK` 则 core 代置（`:351-353`），失败 `goto err` 置 `FAILED`（`:362-364`）。
- **槽位**：`struct virtio_driver`：`id_table`、`feature_table`、`feature_table_legacy`、`validate`、`probe`、`scan`、`remove`、`config_changed`、`freeze/restore`、`reset_prepare/done`、`shutdown`（`include/linux/virtio.h:247-264`）；传输抽象 `struct virtio_config_ops`（`include/linux/virtio_config.h:112` 起，含 `get/set/get_status/...`），实现者 virtio_pci_modern、virtio_pci_legacy、virtio_mmio、virtio_ccw、virtio_vdpa、virtio_uml、remoteproc_virtio、mlxbf-tmfifo。
- **不变式**：(1) 驱动 probe 时状态与特性已握手完成，不得自己改状态序；(2) 驱动只能使用交集后的特性；(3) 设备拒绝 `FEATURES_OK` 时 probe 不被调用；(4) `FAILED` 是粘性位。
- **强制手段**：`might_sleep()`（`:198`）、返回码、`virtio_check_driver_offered_feature`（`:106`，核对驱动使用的特性是否在其表内，我只读了函数名与位置）。
- **复现计数**：驱动 28 文件（`module_virtio_driver|register_virtio_driver`）；状态位常量 `VIRTIO_CONFIG_S_` 在 uapi 头 6 处。
- **virtqueue 子形状**：`virtqueue_add_sgs`（`virtio_ring.c:2819`，data 指针作为完成时取回的 token）→ `virtqueue_kick`（`:3056`，由 `kick_prepare`/`notify` 组成 `:3012,3028`）→ 回调 → `virtqueue_get_buf`（`:3081-3093`）；中断入口 `vring_interrupt`（`:3229`，`broken` 时丢弃）。属于 12.1 的变体，请求对象是 sg 列表加 token。
- **业务类比**（猜想）：能力协商：引擎与插件先交集声明能力再启动，失败置不可用并保留粘性标记。
- **置信度**：高。

### 12.10 双向晚绑定（input handler/device/handle）

- **本质**：handler 与 device 多对多，用 `input_handle` 连接；新设备去找已有 handler，新 handler 也去找已有设备。
- **骨架**：`input_match_device`（`drivers/input/input.c:970-983`，遍历 `id_table`，再问可选 `match`）；`input_attach_handler`（`:985-998`，匹配后调 `connect`，`-ENODEV` 不报错）；注册设备时遍历全部 handler（`:2378`）；注册 handler 时遍历全部设备（`:2452-2470`，`:2466-2467`）；`input_register_handle` 同时挂到 `dev->h_list` 与 `handler->h_list`（`:2609-2636`）；事件经 `input_event`（`:391`）分派：处置位 `INPUT_IGNORE_EVENT`、`INPUT_PASS_TO_HANDLERS`、`INPUT_PASS_TO_DEVICE`、`INPUT_FLUSH`（`:149-154`）。
- **槽位**：`struct input_handler`：`event`、`events`、`filter`、`match`、`connect`、`disconnect`、`start`、`id_table`（`include/linux/input.h:315-337`）；设备能力用位图 `evbit`、`keybit`（`:145-146`）声明；`input_sync` 就是发 `EV_SYN/SYN_REPORT`（`:462-465`）。示例 `evdev_handler`（`drivers/input/evdev.c:1421-1429`）。
- **不变式**：(1) 绑定顺序不影响结果；(2) 注册时对 handler 做方法合法性检查（`input_handler_check_methods`，`input.c:2457`）；(3) 注册表受 `input_mutex` 保护（`:45` 注释）；(4) 一帧事件以 SYN_REPORT 结束。
- **复现计数**：`input_register_handler` 14 文件；设备侧 `input_register_device|input_allocate_device` 419 文件；`input_sync(` 770 处/406 文件。双向晚绑定只在 input 里见到；USB/PCI 驱动注册同样会对已有设备重探测，属于 driver core（Zone 01 范围，我未核对）。
- **业务类比**（猜想）：事件总线上生产者与消费者的订阅关系，先到先后到都能接上。
- **置信度**：中高。

### 12.11 阶段表 + 串行命令队列（hci_sync）

- **本质**：初始化被拆成若干 NULL 结尾的函数指针表，按序执行、首错即停；另有一条单 worker 的串行命令队列。
- **骨架**：
  - 表执行器：`struct hci_init_stage { int (*func)(struct hci_dev *); }` 与 `hci_init_stage_sync`，循环到 `func` 为空，遇非零返回立即返回（`net/bluetooth/hci_sync.c:3620-3639`）。
  - 阶段总编排 `hci_init_sync`：init1、init2、init3、init4 顺序调用，任一 `< 0` 即返回（`:4923-4944`）。阶段内部按控制器能力选表：`hci_init2_sync` 先跑通用表，`lmp_bredr_capable` 才跑 `br_init2`，`lmp_le_capable` 才跑 `le_init2`（`:4057-4085`）。
  - 失败处理：`hci_dev_open_sync` 里 `hci_dev_init_sync` 失败走固定清理（flush 三个 work、清队列、关设备，`:5197,5214-5248`）。
  - 命令队列：`hci_cmd_sync_submit` 分配 entry 挂入 `cmd_sync_work_list` 并 `queue_work(hdev->req_workqueue, ...)`，注销中返回 `-ENODEV`（`:702-733`）；`hci_cmd_sync_queue` 要求 `HCI_RUNNING`，否则 `-ENETDOWN`（`:739-750`）；`hci_cmd_sync_queue_once` 去重返回 `-EEXIST`（`:779-786`）；`hci_cmd_sync_run` 在 worker 内直接执行、否则入队（`:794-816`）；worker 逐项取出，持 `hci_req_sync_lock` 调 `entry->func`，随后 `destroy(hdev, data, err)`（`:305-340`）。
- **槽位**：表项用宏 `HCI_INIT(_func)`（`:3655-3658`），表尾 `{}`：
  ```c
  static const struct hci_init_stage hci_init0[] = {
  	/* HCI_OP_READ_LOCAL_VERSION */
  	HCI_INIT(hci_read_local_version_sync),
  	/* HCI_OP_READ_BD_ADDR */
  	HCI_INIT(hci_read_bd_addr_sync),
  	{}
  };
  ```
  每个步骤函数签名 `int (*)(struct hci_dev *)`，内部调 `__hci_cmd_sync_status(hdev, opcode, ..., HCI_CMD_TIMEOUT)`（`:3642-3646`）。命令队列槽位是 `hci_cmd_sync_work_func_t(hdev, data)` 加 `destroy`（`include/net/bluetooth/hci_sync.h:28`）。
- **不变式**：(1) 表内顺序即数组顺序，注释标明每步对应的 opcode；(2) 步骤返回非零则整个阶段中止；(3) 步骤自己决定是否跳过：`hci_read_local_cmds_sync` 在 quirk `HCI_QUIRK_BROKEN_LOCAL_COMMANDS` 或版本过低时直接返回 0（`:3734-3746`），`hci_set_le_support_sync` 在不需要写时返回 0（`:4561-4580`）；(4) 命令队列严格串行，销毁回调带 err。
- **强制手段**：函数指针类型；表尾 `{}` 约定；`hci_cmd_sync_submit` 对注销态的检查；无「表内重复/漏步」的静态检查（未找到）。
- **典型实现者**：`hci_sync.c` 自身 10 张表、`HCI_INIT(` 54 步（`rg -c` 命中 55 行含一行宏定义）；队列使用方 `mgmt.c` 40 处、`hci_sync.c` 21 处、`hci_conn.c` 7 处、`btnxpuart.c` 5 处（`rg -c "hci_cmd_sync_queue(_once)?\("`）。
- **与 MyLuncher（责任链）的对比**（本分区特别问题 4，MyLuncher 事实引自 `survey/z00-existing-shapes.md:65-90`）：

| 维度 | hci_sync 阶段表 | MyLuncher |
|---|---|---|
| 步骤声明 | 静态 const 数组，`HCI_INIT(fn)` 一行一步，`{}` 结尾 | 一个类一个步骤，实现 marker 接口，`@SortOrder` 标注 |
| 顺序确定 | 数组下标，作者手写；阶段间顺序写在 `hci_init_sync` 的代码里 | 优先级整数升序，由常量类集中声明，运行时排序 |
| 步骤发现 | 手工列入表，无扫描 | 按 marker 接口包扫描自动发现 |
| 共享上下文 | 无；全部状态在 `hci_dev` 上，步骤签名只有 `hdev` | 有；Context 对象在步骤间传递数据 |
| 失败 | 返回非零即中止，错误码上抛，由调用方统一清理 | 异常记入 ctx 后中止，同步入口吞异常置失败 |
| 提前成功退出 | 无（没有 finished 标志） | 有，`ctx.isFinished()` |
| 条件跳过 | 两层：表级（编排函数里 `if (lmp_le_capable)` 选表）；步骤级（函数体内 `return 0`） | 步骤级（`return`）与 ctx 的 ignore 列表（框架跳过） |
| 构建期校验 | 无，C 数组不检查 | 门面 build 要求至少一个 processor |
| 分阶段 | 有，多张表套在一个编排函数里 | 单条链，无阶段 |
| 异步 | 另配串行命令队列，单 worker | 有同步与 CompletableFuture 两种入口 |

  结论：二者同属「顺序执行的多步骤」，hci 的独特点是「阶段加条件选表」（同一个设备按能力走不同子表）和「步骤返回 0 表示不适用」的约定；缺点是没有上下文对象、没有提前成功退出、跳过逻辑写在步骤内部而不是声明里。MyLuncher 的优势是跳过可声明（ignore 列表）与有 ctx。可借鉴点：把「按能力选表」做成声明式条件，把「步骤内 `return 0` 的跳过」提升为表项上的谓词。
- **7.0 现状**：`hci_cmd_sync_queue_once/run_once` 与 `dequeue_once` 是较新的去重变体（`:779-832,867-887`），说明队列侧还在演进，阶段表本身稳定。
- **业务类比**（猜想）：初始化或开通流程（开户、租户开通）的分阶段步骤表。
- **置信度**：高（hci 内部），中（跨子系统：别处未见同形的 NULL 结尾阶段表）。

### 12.12 function 注册表 + configfs 组合（USB gadget）

- **本质**：名字到 `alloc_inst/alloc_func` 的注册表；用户在 configfs 里 mkdir 实例化 function，再用符号链接把 function 挂进某个 config，对象图就是目录树。
- **骨架**：
  - 注册表：`usb_function_register` 查重后挂入 `func_list`（`drivers/usb/gadget/functions.c:91-109`）；`try_get_usb_function_instance` 按名字找、`try_module_get`、调 `alloc_inst`（`:12-37`）；找不到时 `request_module("usbfunc:%s")`（`:39-55`）。
  - 组合：`usb_add_function` 要求 `set_alt` 与 `disable` 两个槽位非空（`drivers/usb/gadget/composite.c:319`），然后调 `bind`；`usb_add_config`（`:1105`）调 config 的 `bind`，失败则逐个 `unbind` 并回滚列表（`:1122-1141`）。
  - configfs：`function_make` 解析 `FUNC.INSTANCE` 目录名，取实例并挂入 `gi->available_func`（`drivers/usb/gadget/configfs.c:600-648`）；`config_usb_cfg_link` 校验 function 属于本 gadget、未重复链接、gadget 未绑定 UDC，再 `usb_get_function` 暂存（`:426-476`）。
- **槽位**：`struct usb_function`：`bind/unbind/set_alt/get_alt/disable/setup/suspend/resume` 等（`include/linux/usb/composite.h:189-240`）；`struct usb_function_driver` 与 `struct usb_function_instance`（`:571-586`）；注册宏：
  ```c
  #define DECLARE_USB_FUNCTION(_name, _inst_alloc, _func_alloc)		\
  	static struct usb_function_driver _name ## usb_func = {		\
  		.name = __stringify(_name),				\
  		.mod  = THIS_MODULE,					\
  		.alloc_inst = _inst_alloc,				\
  		.alloc_func = _func_alloc,				\
  	};								\
  	MODULE_ALIAS("usbfunc:"__stringify(_name));
  ```
  （`:601-609`，`DECLARE_USB_FUNCTION_INIT` 在 `:610`）。configfs 侧用 `config_item_type` 与 `configfs_group_operations` 声明：`functions_ops.make_group = function_make`（`configfs.c:665-668`）、`gadget_config_item_ops.allow_link/drop_link`（`:517-521`）、`gadget_config_type`、`gadget_root_type`（`:582,588`）。
- **不变式**：(1) function 名全局唯一（注册查重 `-EEXIST`）；(2) 一个 function 实例只能链接一次（`-EEXIST`，`:462-467`）；(3) 绑定到 UDC 之后不得再改链接（`:446-449`）；(4) 目录名格式 `FUNC.INSTANCE`；(5) 绑定失败整体回滚。
- **强制手段**：`allow_link` 回调做业务校验；模块别名；类型。
- **典型实现者**：`f_acm.c:900`、`f_ecm.c:978`、`f_mass_storage.c:3586`（均 `DECLARE_USB_FUNCTION_INIT`）。
- **复现计数**：`rg -c "DECLARE_USB_FUNCTION_INIT" --glob '*.c' drivers` 求和 19、19 文件；`drivers/usb/gadget/function` 目录 68 个文件。用 configfs 做对象图组合的模式在本分区只见 gadget（configfs 本身属别的分区）。
- **业务类比**（猜想）：按名字注册的能力模块（插件）+ 声明式装配：用目录或配置描述「哪个租户装了哪些能力」，装配时校验唯一与引用合法，失败整体回滚，可填「对象生命周期」与「按 key 选择实现」两个空白。
- **置信度**：中高。

### 12.13 多来源状态归并（phylink_resolve）

- **本质**：MAC、PCS、PHY、fixed-link 各自只更新自己的分状态，`phylink_resolve` 一个函数按优先级重算总链路状态，并只对差量执行 link up/down 与重配置。
- **骨架**：`phylink_resolve`（`drivers/net/phy/phylink.c:1608`）：加三把锁（`:1617,1620,1621`）；按 `phylink_disable_state`、`link_failed`、`MLO_AN_FIXED`、`MLO_AN_PHY`、否则 PCS 的顺序选来源（`:1624-1655`）；有 PHY 时取「PHY 与 MAC 的并集」（`:1655`）；接口变化则先 down 再 `phylink_major_config`（`:1696-1700`）；配置失败强制 link down（`:1707-1708`）；总状态与当前不同才调 `phylink_link_down/up`（`:1712-1716`）；需要时自我重新入队（`:1718-1720`）。
- **槽位**：`struct phylink_mac_ops`：`mac_get_caps`、`mac_select_pcs`、`mac_prepare`、`mac_config`、`mac_finish`、`mac_link_down`、`mac_link_up`、`mac_disable_tx_lpi`、`mac_enable_tx_lpi`、`mac_wol_set`（`include/linux/phylink.h:205-225`）。
- **不变式**：所有事件源只置位并 `queue_work(... &pl->resolve)`，状态变更集中在 resolve；多处引用 `pl->phy_state` 作为 PHY 分状态（`:73,1454,1634`）。
- **复现计数**：`rg -l "phylink_mac_ops" --glob '*.c' drivers` 53 文件（实现者数量）；「分状态加归并函数」只在 phylink 内见到，其它子系统未找到同形，故不算已复现。
- **业务类比**（猜想）：订单总状态由支付、库存、物流多源分状态归并计算，而不是各源直接改总状态。
- **置信度**：中。

### 12.14 三层 ops + 中间层吸收 + 可换线路规程（tty / serial_core）

- **本质**：tty 有三层回调表；serial_core 作为中间层自己实现 `tty_operations` 与 `tty_port_operations`，把公共逻辑吸收掉，具体串口驱动只填 `uart_ops`；线路规程可运行时替换，失败有回退链。
- **骨架**：`struct tty_operations`（`include/linux/tty_driver.h:442`）、`struct tty_ldisc_ops`（`include/linux/tty_ldisc.h:237-262`）、`struct tty_port_operations`（`include/linux/tty_port.h:33-39`：`carrier_raised`、`dtr_rts`、`shutdown`、`activate`、`destruct`）；serial_core 的 `uart_ops` 表（实为 tty_operations，`drivers/tty/serial/serial_core.c:2653`）与 `uart_port_ops`（`:2689-2692`）；`uart_register_driver`（`:2711`）、`serial_core_register_port`（`:3272`）。ldisc：`tty_register_ldisc` 按编号入表（`drivers/tty/tty_ldisc.c:58-71`），`tty_set_ldisc` 关旧、开新，新规程 open 失败则 `tty_ldisc_restore`（`:519-575`），回退链依次尝试旧规程、`N_TTY`、`N_NULL`（`:484-505`）；`TIOCSETD` 在 `tty_io.c:2889` 分派。输入侧：`tty_flip_buffer_push` 入 work（`drivers/tty/tty_buffer.c:528-533`），`flush_to_ldisc` 推给规程（`:462`），内存上限 `TTYB_DEFAULT_MEM_LIMIT`（`:31,587`）；n_tty 水位 `TTY_THRESHOLD_THROTTLE/UNTHROTTLE = 128`（`drivers/tty/n_tty.c:66-67`），`n_tty_check_throttle` 循环到 `tty_throttle_safe` 成功（`:234-250`）。
- **槽位**：驱动填 `struct uart_ops`（`include/linux/serial_core.h:375` 起，约 27 个回调：`tx_empty`、`set_mctrl`、`get_mctrl` ...），再填 `uart_driver`（`:888-903`，`dev_name`、`major`、`minor`、`nr`、`cons`）；规程填 `tty_ldisc_ops`，内置示例 `n_tty_ops`（`n_tty.c:2500`，`:2534` 注册）。
- **不变式**：(1) 规程编号必须在 `[N_TTY, NR_LDISCS)`（`drivers/tty/tty_ldisc.c:62`）；(2) 换规程要持 ldisc 锁且处理与 hangup 的竞态（`:519-545`）；(3) 新规程失败必须回退到能用的规程；(4) 串口驱动不碰 tty 层 API，只暴露硬件操作。
- **强制手段**：类型；回退链；`tty_set_ldisc` 内的 `ldisc_ok` 钩子（`:519-575` 范围内）。
- **复现计数**：`struct uart_ops` 77 文件；`uart_add_one_port` 76 文件；`tty_register_driver` 42 文件；`tty_port_operations` 26 文件；`tty_register_ldisc(` 20 文件。「中间层吸收」同构见 phylib（12.6）与 hid（core 解析、驱动 `raw_event/input_mapping` 槽位）。
- **业务类比**（猜想）：框架中间层实现通用生命周期，业务方只填窄接口；可替换策略带回退链。
- **置信度**：高。

### 12.15 事件位聚合 + 单线程消费（种子之外）

- **本质**：产生事件的上下文（中断、完成回调）只置位并唤醒；一个 worker 一次取走整个位图再处理，多次事件自然合并。
- **实例一，USB hub**：`unsigned long event_bits[1]`、`change_bits[1]`（`drivers/usb/core/hub.h:37-38`）；完成回调 `hub_irq`（`hub.c:773`）置位后 `kick_hub_wq`（`:708-727`，`queue_work(hub_wq, &hub->events)`）；`hub_event`（`:5874`）遍历端口位调用 `port_event`（`:5746`，`:5935-5953`）。
- **实例二，TCPM**：`TCPM_CC_EVENT/VBUS_EVENT/RESET_EVENT/FRS_EVENT = BIT(0..3)`（`tcpm.c:256-259`）；`tcpm_cc_change` 等在 `pd_event_lock` 下置位（`:6515-6545`）；`tcpm_pd_event_handler` 循环取走 `pd_events` 后按位处理（`:6432-6471`）。
- **实例三，pciehp**：`atomic_xchg(&ctrl->pending_events, 0)`（`pciehp_hpc.c:747`），`RERUN_ISR` 位让线程重跑 ISR（`:739`，定义 `pciehp.h:140-154`）。
- **不变式**：置位端不做慢操作；消费端先取走再处理；新事件在处理期间到达会再次唤醒。
- **强制手段**：原子操作与锁；无静态检查。
- **复现计数**：3 个独立子系统，满足复现性；但各自位图宽度、锁方式不同（hub 用 `set_bit`，tcpm 用自旋锁加位或，pciehp 用 `atomic_or`，`pciehp_ctrl.c:143`）。
- **业务类比**（猜想）：多个来源的变更通知合并成位图，由单消费者按位处理，对应「合并去抖」与单线程保证；可填「配额与背压」的一部分（合并即丢弃重复）。
- **置信度**：中高。

### 12.16 控制器限制声明 + core 前置校验（种子之外）

- **本质**：驱动用数据声明自己的限制，core 在派发前统一检查并拒绝，驱动里不再写边界检查。
- **实例**：`struct i2c_adapter_quirks`：`flags`、`max_num_msgs`、`max_write_len`、`max_read_len`、`max_comb_1st_msg_len`、`max_comb_2nd_msg_len`（`include/linux/i2c.h:700-707`），标志 `I2C_AQ_COMB`、`I2C_AQ_COMB_WRITE_FIRST`、`I2C_AQ_COMB_READ_SECOND`（`:710-714`）；`__i2c_transfer` 在派发前 `if (adap->quirks && i2c_check_for_quirks(...)) return -EOPNOTSUPP`（`drivers/i2c/i2c-core-base.c:2238-2239`，检查函数 `:2155-2206`）。USB 的 `usb_submit_urb` 注释明说统一检查是为了「HCDs can rely on clean data」（`urb.c:399-444`）；SPI 的 `__spi_validate` 对空 transfer 列表返回 `-EINVAL`（`drivers/spi/spi.c:4169-4176`）。
- **不变式**：限制必须是声明式字段；核心检查失败返回统一错误码；驱动的 `master_xfer` 可假设输入已合规。
- **复现计数**：`rg -l "i2c_adapter_quirks" --glob '*.c' drivers` 52 文件；`i2c_add_adapter` 族 208 文件；`I2C_FUNC_` 在 drivers/i2c 127 文件（功能位声明是同类机制，另一种载体）。
- **业务类比**（猜想）：下游系统声明配额、批大小、单次限额，由网关统一前置校验，对应「配额与背压」空白。
- **置信度**：中高。

### 12.17 重试阶梯（种子之外）

- **本质**：把「失败后下一步换什么办法」写成常量化阶梯。
- **证据**：`PORT_RESET_TRIES`、`SET_ADDRESS_TRIES`、`GET_DESCRIPTOR_TRIES`、`GET_MAXPACKET0_TRIES`、`PORT_INIT_TRIES`，并有 `CONFIG_USB_FEW_INIT_RETRIES` 两套取值（`drivers/usb/core/hub.c:2884-2896`）；`use_new_scheme` 在重试的前半后半切换两种枚举方案（`:2907-2931`）；`hub_port_connect` 在 `PORT_INIT_TRIES` 次循环里每次重新分配设备（`:5458-5470`），到一半次数时给端口断电重上电（`:5605-5611`），`-ENOTCONN/-ENOTSUPP` 立即放弃（`:5601`）。
- **复现计数**：仅 USB 枚举可见，virtio 与 phylib 无同类，复现性不足，置信度低中。
- **业务类比**（猜想）：对外部依赖的降级阶梯（重试、切换通道、重置连接），可作为补偿回滚的一种。

### 12.18 描述符自描述设备 + 通用解析（HID）

- **本质**：设备提供报告描述符，core 解析成 report/field 表，之后收到原始字节就按表转成通用事件，驱动只在差异处挂钩。
- **骨架**：`hid_open_report`（`drivers/hid/hid-core.c:1259`）用函数指针数组按 item 类型分派：main、global、local、reserved（`:1269-1274`）；各解析函数 `hid_parser_main`（`:638`）、`hid_parser_global`（`:401`）、`hid_parser_local`（`:507`）、`hid_add_field`（`:287`）；已解析的重复调用 `WARN_ON`（`:1277`）；运行时 `hid_report_raw_event`（`:2029-2086`）查 report、检查长度、分发 hiddev/hidraw/驱动 `report`/input。
- **槽位**：`struct hid_driver`：`match`、`probe`、`remove`、`raw_event`、`event`、`report`、`report_fixup`、`input_mapping`、`input_mapped`、`input_configured`、`feature_mapping` 等（`include/linux/hid.h:863-894`）。`report_fixup` 允许驱动修正有错的描述符（`hid-core.c:1285` 起的注释说明作用在副本上）。
- **不变式**：描述符先 fixup 再解析；解析一次；数据长度不足拒绝（`:2059-2062`）；quirk 在 probe 前由 `hid_lookup_quirk` 写入（见 12.3）。
- **复现计数**：`struct hid_driver` 139 文件。自描述加通用解析的同类（USB 描述符、virtio 配置空间、设备树）在别的分区，本分区未核对。
- **业务类比**（猜想）：由外部系统的「数据字典」驱动通用解析，业务只在字段映射处挂钩，对应「对外接口的版本演进」空白。
- **置信度**：中。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 URB 请求对象 | 证实 | `include/linux/usb.h:1440,1731`；`drivers/usb/core/urb.c:367,703,126` | `usb_fill_bulk_urb`、`usb_submit_urb`、`urb->complete`、`usb_kill_urb`、`usb_anchor` 均存在 |
| 2 usb_driver 与 USB_DEVICE | 证实 | `include/linux/usb.h:1014,1244` | 另有 `USB_DEVICE_INTERFACE_CLASS` 等宏族 |
| 3 hub 端口状态机与重试阶梯 | 部分证实 | `drivers/usb/core/hub.c:2884-2896,5746,5874` | 重试阶梯存在；但没有显式端口状态枚举，靠 `event_bits` 加设备状态 `enum usb_device_state`（`include/uapi/linux/usb/ch9.h:1211`）及 `usb_set_device_state`（`hub.c:2194`） |
| 4 gadget function 注册表与 configfs | 证实 | `include/linux/usb/composite.h:601,610`；`configfs.c:600-672` | `DECLARE_USB_FUNCTION_INIT` 在；`make_group`、`config_item_type` 在 |
| 5 TCPM X-macro 与 set_state | 证实 | `tcpm.c:37,193-202,1411` | 单线程 worker 是 kthread worker（`:7839`）加 hrtimer；事件位 `:256-259` |
| 6 quirk 表载体 | 证实 | 见 12.3 载体表 | 6 种载体均存在，另有 hci 的设备标志位一种 |
| 7 input 多对多与双向晚绑定 | 证实 | `input.c:2378,2452-2470`；`input.h:315,356` | `input_handler` 另有 `events`、`start` 槽位，filter 在列 |
| 8 tty 可换规程、三层 ops、flip buffer、水位 | 证实 | `tty_ldisc.c:58,519`；`tty_buffer.c:528`；`n_tty.c:66-67` | flip buffer 推送用 `system_dfl_wq`（`tty_buffer.c:533`），不是旧版的专用工作队列名 |
| 9 serial_core 中间层 | 证实 | `serial_core.c:2653,2689,2711` | `uart_ops` 表在 serial_core.c 里指的是 tty_operations，硬件回调表是头文件中的 `struct uart_ops`（`serial_core.h:375`），名字易混 |
| 10 virtio 握手、特性、virtqueue、config_ops | 证实 | `virtio.c:196-365`；`virtio_ring.c:2819,3056,3090` | 特性数组已是多个 u64（`VIRTIO_FEATURES_U64S`，`virtio.c:275-276`），不是单个 64 位 |
| 11 PCI 错误恢复阶梯与 merge_result | 部分证实 | `err.c:24-46,210-299` | 阶梯证实；`merge_result` 不是「取最严」：`NEED_RESET` 高于 `DISCONNECT`，`NO_AER_DRIVER` 吸收，`NONE` 中性，且与顺序有关 |
| 12 pciehp 状态机 | 证实 | `pciehp.h:133-138,153-154` | 状态用 `#define` 不是 enum；事件用 `pending_events` |
| 13 phylib 状态机与 phylink | 证实 | `phy.h:506`；`phy.c:1515,984`；`phylink.c:1608` | 8 状态；槽位空走 `genphy_*` 证实 |
| 14 i2c/spi 消息对象与 quirks | 证实 | `i2c.h:700`；`i2c-core-base.c:2238`；`spi.h:1190`；`spi.c:1835` | spi 消息泵用 kthread worker（`spi.c:1866,1903`）；i2c 无完成回调，是同步事务 |
| 15 mmc 请求、探测链、fixup | 证实 | `core.h:149`；`core.c:2131-2142`；`card.h:49` | 探测链注释「Order's important: probe SDIO, then SD, then MMC」（`core.c:2131`）；7.0 另有 SD express 与 UHS2 前置分支（`:2127,2291`，UHS2 分支 `:2303` 未再核对） |
| 16 hci_sync 阶段表与命令队列 | 证实 | `hci_sync.c:3620-3658,702-750` | 无变化 |
| 17 HID 报告描述符 | 证实 | `hid-core.c:1259,2029` | 见 12.18 |

## 种子之外的发现

1. **事件位聚合加单线程消费**（12.15）：hub、tcpm、pciehp 三个子系统独立实现同一手法。
2. **控制器限制声明加 core 前置校验**（12.16）：`i2c_adapter_quirks` 是纯数据，core 统一拒绝；URB 与 SPI 有同类前置校验。
3. **阶段化钩子注册表**（12.4）：PCI fixup 的 8 阶段链接段是「键加回调加阶段」的三元组，比单纯 quirk 表多了一个生命周期维度。
4. **同步外观套异步请求**（12.1）：`usb_start_wait_urb`、`__spi_sync`、`hci_cmd_sync`（`hci_sync.c:295-303`）、`mmc_wait_for_req`（未读）都是 core 在请求对象上加 completion。
5. **运行时可覆盖的静态表**：USB `quirks_param`、HID `hid_modify_dquirk`、USB/PCI 动态 ID 三处都让静态表在运行时可追加或覆盖。
6. **失败回退链**：`tty_ldisc_restore`（旧规程、N_TTY、N_NULL）、`usb_add_config` 失败回滚、virtio 置 `FAILED`、hci 初始化失败统一清理。

## 本分区特别问题的回答

### 问题 1：quirk 表普查

见 12.3 的载体表。要点：
- 载体 7 种：`usb_device_id` 表、`UNUSUAL_DEV` 宏表、PCI 链接段 fixup、`hid_device_id` 表、`mmc_fixup` 表、`dmi_system_id` 表、设备对象上的 hci 标志位。另有结构体声明式的 `i2c_adapter_quirks`（12.16）。
- 匹配键：vid/pid（USB、HID、存储）；vendor/device/class（PCI）；CID 字段区间加年月加 cis 加 of_compatible（MMC）；DMI 字符串（DMI）；无表（hci）。
- 动作：位标志为主（USB、HID、存储的 `US_FL_*`、MMC 的 `add_quirk` 带标志）；回调为主（PCI、DMI、存储的 `init_function`）；MMC 是「回调包装位标志」。
- 条目数：usb_quirk_list 140、UNUSUAL_DEV 321、hid_quirks 约 190、mmc 36、PCI fixup 约 1112 次宏出现、DMI_MATCH 4105 处。
- 应用时机都是少量固定点：枚举时、probe 时、阶段点、`mmc_fixup_device` 的 5 个调用点。

### 问题 2：显式状态机普查

| 状态机 | 状态声明 | 转移函数 | 驱动方式 | 延时转移 | 非法转移处理 |
|---|---|---|---|---|---|
| TCPM | X-macro 生成 enum 与名字表，约 138 状态（`tcpm.c:37,193-202`） | `tcpm_set_state(port, state, delay_ms)`（`:1411`），另有 `_cond` 版 | 单 kthread worker 加 `port->lock`，事件位另有 `event_work`（`:5907,6432`） | 有，hrtimer（`:1370-1378`） | 未知状态 `WARN`（`:5901-5902`）；无转移合法性表 |
| phylib | `enum phy_state` 8 值（`phy.h:506`） | 直接赋 `phydev->state = X`，13 处（`phy.c`） | delayed work 加 `phydev->lock`（`:1621-1633`） | 有，`mod_delayed_work`（`:514-519`），轮询周期 `PHY_STATE_TIME = HZ`（`:42`） | switch 无 default；出错 `phy_error_precise` 先 WARN 后进 ERROR（`:1349`） |
| pciehp | `#define` 6 值（`pciehp.h:133-138`） | 直接赋 `ctrl->state`，持 `state_lock`（`pciehp_ctrl.c:167`） | IRQ 线程 `pciehp_ist`，事件位 `pending_events`（`pciehp_hpc.c:728-747`） | 有，`schedule_delayed_work(..., 5 * HZ)` | default 打印 `ignoring invalid state` 并忽略（`pciehp_ctrl.c:210`） |
| USB 设备状态与 hub | `enum usb_device_state` 9 值（`ch9.h:1211`）；hub 无枚举，用 `event_bits` | 集中函数 `usb_set_device_state`（`hub.c:2194`），自旋锁保护 | `hub_wq` 工作队列，单 hub 事件串行（`:5874`） | 无定时器，用 `msleep` 同步等待与重试阶梯 | `NOTATTACHED` 为终态，之后任何转移被忽略（`:2201-2202`） |
| virtio status | 位掩码，非枚举（`VIRTIO_CONFIG_S_*`，uapi 6 处） | `virtio_add_status`（`virtio.c:196`） | 在 probe 的同步上下文，由 core 顺序执行 | 无 | core 不校验顺序；失败置 `FAILED`（`:362-364`），设备回读 `FEATURES_OK` 判拒绝（`:229`） |
| hci | 无状态枚举，用标志位 `HCI_INIT/HCI_UP/HCI_RUNNING`（`hci_sync.c:5139`） | 线性函数链加阶段表（12.11） | 同步执行；命令经单 worker 队列串行 | 无定时转移，每条命令有 `HCI_CMD_TIMEOUT` | 首错中止加统一清理（`:5214-5248`） |
| PCI 通道状态 | `pci_channel_state_t`（normal、frozen、perm_failure） | `pci_dev_set_io_state`，cmpxchg 守卫（`pci.h:742-762`） | 由 `pcie_do_recovery` 同步驱动 | 无 | 非法转移返回 false，记日志，投 `NONE`（`err.c:60-65`） |

共同点：转移集中在一个入口或一个 switch；多数由单工作线程或单锁串行；只有 TCPM 有「当前状态是否仍是进入时状态」的条件转移；全部缺少「静态转移表」，非法转移靠 WARN、日志或忽略，不会在编译期或启动期报错。这与作者的 statemachine 形状（建图期校验）相比是明显缺口。

### 问题 3：PCI 错误恢复阶梯、投票合并规则、文档原话

阶梯与合并规则见 12.8。图示：

```
error_detected（全体）
   ├─ 全体 CAN_RECOVER ──> mmio_enabled ──> 全体 RECOVERED ──> resume
   ├─ 任一 NEED_RESET 或 frozen ──> reset_subordinates ──> slot_reset ──> resume
   └─ 否则或任一步失败 ──> perm_failure 通知（error_detected 带 perm_failure）
```
（对应 `err.c:238-298`。）文档引用见 12.8，核心是「all drivers on the segment」才前进、「any driver」要求复位即升级。

### 问题 4：hci_sync 阶段表与责任链（MyLuncher）的异同

对比表见 12.11。简要：相同点是静态声明的有序步骤列表、框架持循环、首错中止；差异在于 hci 没有上下文对象和提前成功退出，顺序靠数组下标而非优先级整数，没有自动发现，条件跳过靠「选表加步骤内 return 0」而非声明；hci 独有的是分阶段与按能力选子表，以及另一条串行命令队列。可迁移建议是：给 MyLuncher 增加「按条件选子链」和「步骤谓词声明式跳过」。

## 本分区最值得产品化的 3 个形状及理由

1. **quirk 表族加阶段化钩子（12.3 加 12.4）**：载体 7 种、条目过千、键加动作的结构在多个子系统独立出现；对应 z00 列出的「规则表」空白；业务落地为「键（客户、渠道、版本区间）加标志位或回调」的声明表，主干只读标志。可强制性：表项类型化，启动期可校验重复键与排序（内核本身缺这一步，是增量价值）。
2. **异步请求对象加完成回调加同步外观加分组取消（12.1）**：USB、SPI、MMC、virtio、hci 五处同构，入口不变式清晰（重复提交、空回调、拔出、取消），错误码分层可直接当背压与取消语义；业务落地为外部调用请求对象。
3. **错误恢复阶梯加投票合并（12.8）**：core 持有阶梯与合并规则，参与方只返回投票码；对应「跨步骤补偿回滚」空白；注意内核合并规则有顺序依赖，产品化时应改成显式偏序表并在启动期校验。

备选：hci 阶段表加按能力选子表（12.11）可作为 MyLuncher 的增强，而非独立新形状。

