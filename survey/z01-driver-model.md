# Zone 01：驱动模型与对象生命周期

> 范围：`drivers/base/`（core/bus/dd/driver/class/platform/devres/component/auxiliary/faux/property/swnode）、`lib/kobject*.c`、`include/linux/{device.h,device/,kobject.h,kref.h,platform_device.h,fwnode.h,property.h}`、`Documentation/driver-api/driver-model/`、`Documentation/core-api/kobject.rst`
> 实际读过的核心文件（均为片段读取，路径相对源码树根）：`drivers/base/dd.c`（deferred probe、really_probe、release_driver）、`drivers/base/core.c`（device_initialize/add/del、device_release、device_link_add、device_links_check_suppliers、dev_err_probe）、`drivers/base/driver.c`（driver_register）、`drivers/base/bus.c`（bus_add_driver）、`drivers/base/platform.c`（match/probe/remove/register）、`drivers/base/devres.c`、`drivers/base/component.c`、`drivers/base/auxiliary.c`、`drivers/base/faux.c`、`drivers/base/class.c`（class_interface_register）、`drivers/base/swnode.c`、`drivers/base/property.c`、`lib/kobject.c`、`lib/kobject_uevent.c`、`include/linux/device/{driver,bus,class,devres}.h`、`include/linux/{platform_device,auxiliary_bus,fwnode,kref,kobject,component}.h`、`drivers/reset/reset-tps380x.c`（全文）、`Documentation/driver-api/driver-model/{driver,device,platform,porting}.rst`、`Documentation/core-api/kobject.rst`。
> 计数说明：所有计数均为整个源码树（`.c`/`.h`）的 `rg -c` 行数，不限本分区；命令形如 `rg -c -e '<pattern>' --glob '*.c' --glob '*.h' .`。`drivers/base/` 里未读 `property.c` 的大部分、`swnode.c` 的内部实现、`class.c` 的大部分、`power/`。没有 `.git`，因此**无法**从历史确认「演进」，只能断言 7.0 的现状。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 01.1 | 总线-驱动-设备三元绑定（Bus/Driver/Device Binding） | core 持有「匹配→探测→发布/回滚」全流程，贡献者只填 match/probe/remove | `drivers/base/dd.c:667`（really_probe）、`include/linux/device/bus.h:90-95` | `module_platform_driver(` 3781；`module_i2c_driver(` 1346；`module_pci_driver(` 474；`module_spi_driver(` 408；`module_usb_driver(` 293 | 高 |
| 01.2 | 声明式 ID 匹配表 + 变体数据（Match Table） | 一行表项 = 一个硬件变体，`.data` 携带该变体的参数，probe 里一次取出 | `drivers/reset/reset-tps380x.c:109-113`、`drivers/base/platform.c:1346-1371` | `MODULE_DEVICE_TABLE(` 9711；`struct of_device_id x[]` 5943；`pci_device_id` 1013；`platform_device_id` 352；`device_get_match_data(` 1509 | 高 |
| 01.3 | 注册样板消除宏（Registration Macro） | 一个宏生成 init/exit，贡献者不允许手写 module_init | `include/linux/device/driver.h:266-276`、`include/linux/platform_device.h:289-300` | 见 01.1，另 `module_auxiliary_driver(` 67、`builtin_platform_driver(` 307 | 高 |
| 01.4 | 两阶段构造，发布放最后（Init/Add + Put-on-Error） | `initialize` 之后对象已有引用计数，`add` 之后才对外可见；任何 add 失败只能 `put` | `drivers/base/core.c:3563-3570`、`drivers/base/core.c:3156-3160` | `device_initialize(` 见下；`put_device(` 2399 行/997 文件；`kobject_init_and_add(` 176 | 高 |
| 01.5 | 引用计数 + release 回调（Refcount + Release） | 谁最后一个放手谁触发 release，release 是唯一释放点，空 release 被禁止 | `lib/kobject.c:663-697`、`drivers/base/core.c:2542-2570`、`include/linux/kref.h` | `kref_put(` 1380 行/591 文件；`struct kref ` 1208 行/757 文件 | 高 |
| 01.6 | 作用域化资源（devres） | 资源挂在 device 上，unbind 时逆序整体释放，probe 失败也走同一路径 | `drivers/base/devres.c:496-537`、`drivers/base/dd.c:608-611` | `devm_kzalloc(` 7307；`devm_platform_ioremap_resource(` 1727；`devm_request_irq(` 1266；`devm_add_action_or_reset(` 972 | 高 |
| 01.7 | 延迟探测（Deferred Probe） | 依赖未就绪时返回一个约定错误码，core 入队并在「任何新绑定成功」时全量重试 | `drivers/base/dd.c:82-125,176-200,887-902`、`drivers/base/core.c:5063` | `EPROBE_DEFER` 1833 行/1031 文件；`dev_err_probe(` 7989 行/2311 文件 | 高 |
| 01.8 | 依赖图（Device Links / fw_devlink） | supplier/consumer 显式成边；边决定 probe 顺序、挂起/关机顺序、sync_state 时机 | `drivers/base/core.c:727`（device_link_add）、`:1050`（check_suppliers）、`include/linux/device.h:303-310,325-334` | `device_link_add(` 121 行/93 文件（显式使用较少，大量由 fw_devlink 自动生成） | 高 |
| 01.9 | 聚合装配（Component / Aggregate） | N 个独立设备各自 probe，全部到齐后由聚合者统一 bind，解绑时逆序 | `include/linux/component.h:16-34,52`、`drivers/base/component.c:695-720` | `component_add(` 191/150 文件；`component_master_add_with_match(` 45/40 文件 | 高 |
| 01.10 | 属性组作为统一自省面（Attribute Group） | 属性在 `device_add` 前以 group 声明，core 在 uevent 之前统一创建 | `include/linux/sysfs.h:290`、`drivers/base/core.c:2893-2911`、`Documentation/driver-api/driver-model/device.rst:56-57` | `DEVICE_ATTR_{RW,RO,WO}(` 4924 行/816 文件；`ATTRIBUTE_GROUPS(` 662/513 | 高 |
| 01.11 | 只通告事实的事件（uevent） | 内核发「发生了 ADD/REMOVE/BIND」这一事实，策略全在用户态 | `include/linux/kobject.h:53-62`、`lib/kobject_uevent.c:476-516` | `kobject_uevent(` 见 core.c:3671 等；表项仅 8 种 action | 中高 |
| 01.12 | 订阅某类对象的出现与消失（class_interface / bus notifier） | 订阅者填 add_dev/remove_dev，core 在 add 时回放已存在者并在之后推送增量 | `include/linux/device/class.h:215-221`、`drivers/base/core.c:3705-3715`、`drivers/base/class.c:482` | `class_interface_register(` 14/12 文件；`bus_register_notifier(` 57/51 文件 | 中 |
| 01.13 | 异构描述的适配层（fwnode_operations） | 一张 ops 表把 OF/ACPI/软件节点统一成同一套属性读取接口 | `include/linux/fwnode.h:139-185`、`drivers/of/property.c:1640`、`drivers/base/swnode.c:694` | 实现者 3 个（of、acpi、swnode）；`device_get_match_data` 在 `drivers/base/property.c:1337` 一行转发 | 高 |
| 01.14 | 轻量总线：auxiliary 与 faux | 用「把一个对象拆给多个驱动」和「无资源的虚拟设备」两个极窄契约替代自建总线 | `drivers/base/auxiliary.c:281-345`、`drivers/base/faux.c:34-90,204` | `module_auxiliary_driver(` 67 文件；`auxiliary_device_init(` 57 行/46 文件；`faux_device_create*` 26 行/17 文件 | 高（aux）/中（faux，新） |
| 01.E1 | 绑定失败的反向标签回滚阶梯（Goto-Unwind Ladder） | 每一步成功都对应一个标签，失败时跳到对应标签，按反序撤销 | `drivers/base/dd.c:776-790`、`drivers/base/core.c:3720-3745` | 内核通行写法；本分区只统计了 2 处 core 实现 | 中 |
| 01.E2 | 强制自检：绑定后立刻 remove 再 probe（DEBUG_TEST_DRIVER_REMOVE） | core 在调试配置下对每个驱动强制走一遍 probe→remove→probe，暴露不成对的资源 | `drivers/base/dd.c:669-670`、`:753-766` | 对所有 driver 生效 | 中 |
| 01.E3 | 「所有消费者就绪后」才收尾（sync_state） | supplier 不得提前收回启动态配置，直到所有 consumer 绑定完 | `include/linux/device/driver.h:110`、`Documentation/driver-api/driver-model/driver.rst`（sync_state 一节）、`drivers/base/dd.c:744-750` | 未单独计数 | 中 |

## 形状实例

### 01.1 总线-驱动-设备三元绑定（Bus/Driver/Device Binding）

- **本质**：「设备」和「驱动」各自独立注册，由「总线」的 match 回调决定谁配谁，core 持有 attach→probe→publish→（失败）回滚的全部控制流，驱动作者只写 probe 与 remove 两个槽位。
- **内核里解决的问题**：数千个驱动与数千种设备组合，热插拔、模块加载顺序、异步探测、延迟探测，没有一个驱动需要自己写「查找设备、绑定、出错回滚」的代码。
- **骨架**：
  - `driver_register()`：检查总线已注册、同名驱动不得重复、把驱动加到总线、挂 groups、发 `KOBJ_ADD` uevent。证据 `drivers/base/driver.c:225-258`。
  - 同一函数在 `drivers/base/driver.c:236-240` 对「总线已经提供 probe/remove/shutdown 方法、驱动又提供了」打印 `needs updating - please use bus_type methods`。即总线方法优先于驱动方法。
  - `bus_add_driver()`：`drivers/base/bus.c:725`。
  - `really_probe()`：`drivers/base/dd.c:667-793`。顺序为：全局 defer 开关 → `device_links_check_suppliers()`（683）→ 检查 devres 列表必须为空（`dd.c:689-693`，否则 `-EBUSY`）→ `pinctrl_bind_pins` → `dma_configure` → `driver_sysfs_add` → `call_driver_probe` → `device_add_groups(dev, drv->dev_groups)`（740）→ `driver_bound`（771）。
  - `call_driver_probe()`：`drivers/base/dd.c:636-662`，对 `bus->probe` 优先于 `drv->probe`；按返回值分类：`0` 成功，`-EPROBE_DEFER` 静默，`-ENODEV/-ENXIO` 视为「这个设备不归我」只记 debug，其余才 `dev_err`。
  - 解绑 `__device_release_driver()`：`drivers/base/dd.c:1313-1356`，顺序为 sysfs 移除 → `BUS_NOTIFY_UNBIND_DRIVER` → `device_remove()` → `dma_cleanup` → `device_unbind_cleanup()`（含 `devres_release_all`，`dd.c:610`）→ `device_links_driver_cleanup` → uevent `KOBJ_UNBIND`。
- **槽位**：
  - `struct bus_type`：`match/uevent/probe/remove/shutdown`，`include/linux/device/bus.h:90-95`。
  - `struct device_driver`：`probe/sync_state/remove/shutdown`，`include/linux/device/driver.h:111-114`。
  - 子总线再包一层强类型：`struct platform_driver { probe(struct platform_device*); void remove(struct platform_device*); shutdown; id_table; ... }`，`include/linux/platform_device.h:234-242`；`platform_probe`/`platform_remove` 在 `drivers/base/platform.c:1392`、`:1429-1436` 做 `to_platform_driver` 转型后转调，并在 `platform_bus_type` 里填 `.probe/.remove`（`platform.c:1494-1495`）。
  ```c
  // drivers/base/platform.c:1429-1436
  static void platform_remove(struct device *_dev)
  {
  	struct platform_driver *drv = to_platform_driver(_dev->driver);
  	struct platform_device *dev = to_platform_device(_dev);

  	if (drv->remove)
  		drv->remove(dev);
  }
  ```
- **不变式 / 唯一写法规则**：
  1. probe 只在 match 成功之后调用，且核心要求进入 probe 前 devres 列表必为空（`dd.c:689-693`）。
  2. probe 返回负值表示未绑定，驱动必须自己释放已申请资源：`Documentation/driver-api/driver-model/driver.rst`（「should have released all resources it allocated」，约 168 行）。若全部用 devres 则这条由 core 代劳（见 01.6）。
  3. 如果必须推迟就「尽可能早」返回 `-EPROBE_DEFER`（`driver.rst` 约 175 行）；且在已创建子设备后不得返回它，否则可能无限循环（`driver.rst` 约 180-185 行警告块）。
  4. remove 负责释放设备特有资源，并让仍在位的设备进入低功耗（`driver.rst` 约 239-243 行）。
  5. probe 失败路径（`dd.c:776-790`）与 remove 路径共用 `device_unbind_cleanup`，保证「绑定前后状态一致」。
- **强制手段**：类型（强类型子总线转型）；`driver_register` 的运行时检查与 `pr_warn`；`really_probe` 的 `-EBUSY` 检查；`DEBUG_TEST_DRIVER_REMOVE`（01.E2）；`suppress_bind_attrs`（`driver.h:105`）；文档。
- **典型实现者**：`drivers/reset/reset-tps380x.c:71-122`（platform）；`include/linux/auxiliary_bus.h:189-193`（auxiliary）；`include/linux/pci.h:1023`、`include/linux/i2c.h:275`、`include/linux/spi/spi.h:363`（均为 `void (*remove)`）。
- **复现计数**：见概览表；`rg -c 'static int \w+_probe\(struct platform_device' --glob '*.c' .` 合计 5078 行。抽查：`reset-tps380x.c:71`、`platform.c:1392`、`auxiliary_bus.h:190`，均为真实 probe 定义，非误匹配。
- **7.0 现状**：`remove` 一律为 `void`（见「特别问题」）。`device_driver.remove` 仍留着 `int`（`driver.h:113`），但 `bus_type.remove` 是 `void`（`bus.h:94`），`device_remove()` 对二者都不使用返回值（`dd.c:625-634`）。Rust 回调钩子 `post_unbind_rust` 已在 `device_unbind_cleanup` 里出现（`dd.c:611`）。
- **业务类比**（猜想）：「渠道/租户/插件」三元：渠道适配器（driver）与渠道实例（device）独立注册，由「渠道类型」的 match 规则配对，框架持有开通→校验→上线→失败回滚的状态流转，适配器作者只写 `open()` 与 `close()`。这填补了仓库作者三个形状的「对象生命周期」「按 key 选择实现的注册表」两个空白。
- **与其它形状的关系**：01.2 提供 match 的数据，01.4/01.5 是 device 对象本身的生命周期，01.6 是 probe 内资源的作用域，01.7 处理 probe 的「尚未就绪」出口。
- **置信度**：高。遗留：`device_driver.remove` 保留 `int` 的原因未在文档里找到说明。

### 01.2 声明式 ID 匹配表 + 变体数据（Match Table + Match Data）

- **本质**：驱动用一个以哨兵结尾的静态表声明「我能驱动哪些设备」，每行可带 `.data`/`driver_data` 指向该变体的常量参数，probe 里一行取出。
- **内核里解决的问题**：同一驱动适配几十种仅参数不同的芯片，不用 `if (chip == X)` 散落；设备表还同时被导出为 modalias，供用户态自动加载模块。
- **骨架**：
  - `platform_match()` 的固定优先级：driver_override → OF → ACPI → `id_table` → 名字相等，`drivers/base/platform.c:1346-1371`。
  - `device_get_match_data()` 只做一次 fwnode 转发：`drivers/base/property.c:1337-1340`。
  - `MODULE_DEVICE_TABLE`（`include/linux/mod_devicetable.h` 定义各总线的 ID 结构；本次只确认了使用面，未读宏本身）。
- **槽位**：
  ```c
  // drivers/reset/reset-tps380x.c:103-113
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
  ```
  probe 中 `devdata = device_get_match_data(dev); if (!devdata) return -EINVAL;`（`reset-tps380x.c:77-79`）。
- **不变式 / 唯一写法规则**：
  1. 表必须 `const` 且以空项结尾（`/* sentinel */`，`reset-tps380x.c:111`）。
  2. 变体数据必须是静态常量，以 `.data` 引用；probe 里不再出现芯片型号分支。
  3. 同一个驱动结构里 `.of_match_table = <表名>`（`reset-tps380x.c:119`）与 `MODULE_DEVICE_TABLE` 必须成对（我未找到机器检查两者成对的工具，见强制手段）。
  4. 匹配优先级由总线固定，驱动不能改（`platform.c:1352-1370`）。
- **强制手段**：类型（`of_device_id` 等结构）；modpost 通过 `MODULE_DEVICE_TABLE` 生成 modalias（未读源码，不确定）；评审。
- **典型实现者**：`drivers/reset/reset-tps380x.c:109`；`drivers/base/platform.c:1366`（`platform_device_id`）；`include/linux/auxiliary_bus.h:171-182` 注释里的 `auxiliary_device_id`（按名字匹配）。
- **复现计数**：见概览表。抽查 3 条：`reset-tps380x.c:113`、`auxiliary_bus.h` 注释里的 `MODULE_DEVICE_TABLE(auxiliary, ...)`、`property.c:1337`。
- **7.0 现状**：`device_get_match_data()`（1509）比 `of_device_get_match_data()`（927）更多，趋势是固件无关（OF/ACPI/软件节点通用），见 01.13。
- **业务类比**（猜想）：一张「规则/变体表」：每行是一个渠道/商品类型/地区，`.data` 是该类型的费率、限额、字段映射；业务代码只读 `devdata->max_reset_ms` 这样的字段。直接填补「规则表」「按 key 选择实现的注册表」空白。
- **与其它形状的关系**：是 01.1 的 match 输入；01.13 保证表可以来自不同固件描述。
- **置信度**：高。

### 01.3 注册样板消除宏（Registration Macro）

- **本质**：用一个泛型宏 `module_driver(driver, register, unregister)` 生成 `__init`/`__exit` 函数，每个总线只写一行包装。
- **骨架**：`include/linux/device/driver.h:266-276`；`builtin_driver` 在 `:293`；平台版 `module_platform_driver` 在 `include/linux/platform_device.h:289-291`，`builtin_platform_driver` 在 `:299-300`；变体 `module_platform_driver_probe` 在 `:307`。
- **槽位**：整个驱动文件末尾一行，例如 `module_platform_driver(tps380x_reset_driver);`（`reset-tps380x.c:122`）。
- **不变式**：
  1. 不允许手写 `module_init/exit` 来注册普通驱动，宏的注释明确「do not use it on its own」（`driver.h:263-265`，只供构造总线宏）。
  2. `builtin_*` 变体不生成 exit，用于不可卸载的驱动。
  3. `platform_driver_probe` 版与延迟探测不兼容（`platform.c:948`），文档化的互斥约束。
- **强制手段**：宏本身（唯一生成路径）；评审；未发现 checkpatch 规则（未查）。
- **典型实现者**：`module_platform_driver(` 3781；`module_i2c_driver(` 1346；`module_pci_driver(` 474；`module_spi_driver(` 408；`module_usb_driver(` 293；`module_auxiliary_driver(` 67。`rg -c 'module_driver\(' --glob '*.c' .` 为 32，含宏定义本身与直接使用。
- **7.0 现状**：稳定。
- **业务类比**（猜想）：每个业务类一行注册声明，扫描器或枚举注册，不允许手写启动代码。仓库作者三个形状已经是这个思路，价值在于「并发出现的重复」被消除。
- **与其它形状的关系**：01.1 的注册端。
- **置信度**：高。但这更接近「实现技巧」，单独成形状价值有限，宜并入 01.1。

### 01.4 两阶段构造，发布放最后（Init/Add + Put-on-Error）

- **本质**：`device_initialize()` 让对象获得引用计数和 devres 容器但尚不可见；`device_add()` 把它挂入层级、创建 sysfs、发 uevent、触发探测，是发布动作。add 之后任何失败，只许 `put_device()`，不得直接释放内存。
- **骨架**：
  - `device_initialize()`：`drivers/base/core.c:3156`，注释「Use put_device() to give up your reference instead of freeing @dev directly once you have called this function」。
  - `device_add()`：`core.c:3572`。关键顺序：`kobject_add`→ 创建 `uevent` 文件 → class 符号链接 → `device_add_attrs`（属性组）→ `bus_add_device` → `device_pm_add` → `BUS_NOTIFY_ADD_DEVICE` + `kobject_uevent(KOBJ_ADD)`（`core.c:3671`）→ fwnode 关联与 fw_devlink（3687）→ **最后** `bus_probe_device`（3690）→ class_interface 回调（见 01.12）。
  - `device_add()` 失败路径是一串反向标签：`SysEntryError/DevAttrError/DPMError/BusError/AttrsError/SymlinkError/attrError/Error/parent_error/name_error`（`core.c:3720-3745`），最后 `done: put_device(dev)`。
  - `device_del()`：`core.c:3833`，注释：「this should be called manually _iff_ device_add() was also called manually」。
- **槽位**：贡献者的代码骨架：`kzalloc → 填字段(含 .release) → device_initialize → dev_set_name → device_add；失败 put_device`。`auxiliary_device_init()` 把 `device_initialize` 包装进去（`auxiliary.c:281-298`），要求调用者在 add 失败后调 `auxiliary_device_uninit()`（`auxiliary.c:318-345` 注释）。
- **不变式 / 唯一写法规则**：
  1. 「NOTE: _Never_ directly free @dev after calling this function, even if it returned an error! Always use put_device()」，`core.c:3563-3565`；`device_register` 同款 `core.c:3765`。
  2. 「if device_add() succeeds, you should call device_del()... If device_add() has *not* succeeded, use *only* put_device()」，`core.c:3567-3570`。
  3. 不得对同一 struct 重复 add：「The driver model core is not designed to work with devices that get unregistered and then spring back to life」，`core.c:3555-3561` 区段。
  4. 属性必须在 add 之前以 groups 声明，因为 `KOBJ_ADD` 之后用户态已经开始读（`Documentation/driver-api/driver-model/device.rst:56-57,113-120`）；`device_add_attrs` 在 `core.c:2911` 对 `dev->groups` 处理，且 `uevent` 事件发在 3671，晚于 2893-2911。
  5. 「发布放最后」的具体表现：`bus_probe_device(dev)`（`core.c:3690`）在 uevent 与 fwnode 链接之后；注释（`core.c:3675-3686`）解释 device_link 必须在 probe 之前建好。
- **强制手段**：运行时：`device_release` 找不到 release 函数时 `WARN`（`core.c:2568`）；文档；coccinelle 有 `scripts/coccinelle/free/put_device.cocci`（针对 `of_find_device_by_node` 之后漏 `put_device`，与本形状相关但不是「add 失败直接 kfree」检查，见遗留）；`kobject_add` 的 `__must_check`（`include/linux/kobject.h:93`）。
- **典型实现者**：`drivers/base/auxiliary.c:434-448`（`auxiliary_device_init` 失败/`add` 失败分别处理，注释「It may look odd but auxdev should not be freed here」）；`drivers/base/faux.c:126-179`（faux_device_create_with_groups）；`lib/kobject.c:448-462`（`kobject_init_and_add`）。
- **复现计数**：`rg -c 'device_initialize\(' --glob '*.c' --glob '*.h' .` 的结果在本次会话里被 120 秒超时截断，未取得，标「未统计」；`put_device(` 2399 行/997 文件；`kobject_init_and_add(` 176 行/84 文件。抽查 `auxiliary.c:434`、`faux.c:154`、`core.c:3156` 均为真实调用/定义。
- **7.0 现状**：新增的 aux/faux 都把两阶段包进自己的 init/add 对，说明这条规则已被固化成每个子总线的 API。
- **业务类比**（猜想）：「先创建草稿（可持有引用、可挂载 devres/清理回调），最后一步才对外发布（写库、发事件、进路由表）；发布失败只能走回收通道，不得直接丢弃」。填补「不可回滚的副作用放到提交之后」的结构化版本，并且给出「失败也走统一释放路径」。
- **与其它形状的关系**：依赖 01.5（release）；01.10、01.11 受「发布放最后」约束。
- **置信度**：高。遗留：checkpatch 或 cocci 里是否有「device_add 之后 kfree」的专门检查，本次**未找到**。

### 01.5 引用计数 + release 回调（Refcount + Release）

- **本质**：对象内嵌 `kref/kobject`，所有持有者 get/put，计数归零时由唯一的 `release` 回调释放，调用者不得直接 `kfree`。
- **骨架**：
  - `struct kref { refcount_t refcount; }` 与 `kref_init/get/put`，`include/linux/kref.h`；`kref_put` 的注释「The caller may not pass NULL or kfree() as the release function」。
  - `kobject_cleanup()`：`lib/kobject.c:663-697`，顺序为 `__kobject_del`（若仍在 sysfs）→ `t->release(kobj)` → 释放名字 → 释放父引用。`t->release` 缺失时 `pr_debug` 提示「it is broken and must be fixed」（`kobject.c:672-675`）。
  - `device_release()`：`drivers/base/core.c:2542-2570`，先 `devres_release_all`（2556），再按 `dev->release` → `dev->type->release` → `dev->class->dev_release` 三级回落，全无则 `WARN(1, "... does not have a release() function, it is broken and must be fixed")`（2568）。
- **槽位**：一个 `release(struct kobject*)` / `release(struct device*)`，通常就是 `container_of` + `kfree`。
- **不变式**：
  1. 「every kobject must have a release() method... Do not try to get rid of this warning by providing an "empty" release function」，`Documentation/core-api/kobject.rst:279-284`。
  2. release 里只做 `container_of` + `kfree`（`kobject.rst:286-288`）。
  3. kobject 不能静态/栈上声明（`kobject.rst:205`）。
  4. `kobject_add` 失败也必须 `kobject_put`（`lib/kobject.c:397-406`）。
  5. 用户态可见的父子引用：`kobject_cleanup` 在没进 sysfs 时不放父引用（`kobject.c:681-683` 的 else 分支），因此「add 前失败」与「add 后失败」的释放对称。
- **强制手段**：`refcount_t`（溢出/下溢饱和并告警）；`WARN`；类型限制（release 签名固定）；文档。
- **典型实现者**：`lib/kobject.c:663`；`drivers/base/core.c:2542`；`device_link` 自己也用 `struct kref kref`（`include/linux/device.h:703`）。
- **复现计数**：见概览表。抽查 3：`device.h:703`、`core.c:3346`（`WARN_ON_ONCE(kref_read(&kobj->kref) == 0)`）、`kobject.c:663`。
- **7.0 现状**：`kref` 底层是 `refcount_t`，已非 `atomic_t`；`device_initialize` 里 `kobject_init(&dev->kobj, &device_ktype)`（`core.c:3158-3159`）。
- **业务类比**（猜想）：「会被多处异步持有的业务对象（会话、订单快照、租户上下文）」统一为 `retain/release`，销毁钩子由类型声明，禁止业务代码直接回收。填补「对象生命周期」空白。
- **与其它形状的关系**：01.4 的基础；01.6 devres 挂在 `device_release` 的最后保障上。
- **置信度**：高。

### 01.6 作用域化资源（devres）

- **本质**：每个 device 持有一条资源链，`devm_*` 申请的资源注册其释放动作，unbind（或 probe 失败）时 core 按**注册的逆序**统一释放。
- **骨架**：
  - `devres_release_all()`：`drivers/base/devres.c:517-537`；真正的逆序循环在 `release_nodes()`：`list_for_each_entry_safe_reverse`，`devres.c:496-508`。
  - 调用点：`device_unbind_cleanup()`（`dd.c:610`，probe 失败与 remove 共用）和 `device_release()`（`core.c:2556`，作为兜底）。
  - 分组：`devres_open_group/close_group/release_group`，`devres.c:552/613/672`。
  - 通用动作注册：`__devm_add_action`（`devres.c:745`）；`devm_add_action_or_reset`：`include/linux/device/devres.h:169-181`。
  ```c
  // include/linux/device/devres.h:169-181
  static inline int __devm_add_action_or_reset(struct device *dev, void (*action)(void *),
  					     void *data, const char *name)
  {
  	int ret;

  	ret = __devm_add_action(dev, action, data, name);
  	if (ret)
  		action(data);

  	return ret;
  }
  ```
- **槽位**：驱动调 `devm_kzalloc/devm_gpiod_get/devm_request_irq/devm_platform_ioremap_resource`；自定义资源调用 `devm_add_action_or_reset(dev, fn, data)`，`fn` 是槽位。
- **不变式**：
  1. 释放**逆序**于获取（`devres.c:503`，`_reverse`）；`Documentation/driver-api/driver-model/devres.rst:149` 附近描述 group 嵌套的释放。
  2. 进入 probe 前 devres 链必须为空（`dd.c:689-693`）。
  3. 「`add_action` 失败时立即执行 action」即 `_or_reset`，保证「注册失败不泄漏」；这是单一正确写法，原始 `devm_add_action` 因此在新代码里不被推荐（评审层面，未找到工具检查）。
  4. 对已 devm 管理的资源不得再手动释放，coccinelle 有 `scripts/coccinelle/free/devm_free.cocci`（文件存在，**内容未读**，用途为猜测）。
  5. 设备被删除但引用仍存活时，`device_release` 里兜底释放（`core.c:2548-2556` 注释）。
- **强制手段**：类型（每个 `devm_*` 内部固定其 release）；`devres_release_all` 里 `WARN_ON(dev->devres_head.next == NULL)`（`devres.c:524`）；cocci；评审。
- **典型实现者**：`drivers/reset/reset-tps380x.c:81,85,100`（三个资源，没有写任何 remove）；`devm_kmalloc` `devres.c:856`。
- **复现计数**：见概览表；`devm_add_action_or_reset(` 972 行/718 文件。抽查 3：`devres.h:180`、`reset-tps380x.c:100`（`devm_reset_controller_register`）、`devres.c:745`。
- **7.0 现状**：新代码趋势是「probe 无失败标签、无 remove」。tps380x 驱动完全没有 `.remove`（`reset-tps380x.c:115-121`）。
- **业务类比**（猜想）：一个「请求/任务/租户上下文」持有 cleanup 栈，业务步骤里每申请一个资源就压栈一个释放动作，失败与结束都由引擎逆序弹栈。直接填补「跨步骤的补偿回滚」空白，这是本分区最有价值的一条。
- **与其它形状的关系**：01.1 的 probe 失败回滚依赖它；01.E1 的 goto 阶梯是它的手写前身。
- **置信度**：高。

### 01.7 延迟探测（Deferred Probe）

- **本质**：「我依赖的东西还没好」是一个一等公民的返回码，由 core 排队，并在「任何一次绑定成功」后整体重试，驱动无需写轮询或顺序。
- **骨架**：
  - 失败入队：`driver_probe_device` 在 `-EPROBE_DEFER` 时调用 `driver_deferred_probe_add`（`dd.c:895`，异步路径 `dd.c:998`）；`driver_deferred_probe_add` 在 `dd.c:133`。
  - 触发重试：`driver_deferred_probe_trigger()`：把 pending 列表 splice 到 active 并 `queue_work`（`dd.c:176-200`）；每次成功绑定（`driver_bound`，`dd.c:479` 处）会触发。
  - 重试：`deferred_probe_work_func`（`dd.c:82-125`）：先 `get_device`，再 `device_pm_move_to_tail`（因为 PM 假设添加顺序即合理的挂起顺序，而延迟探测会破坏它，见 `dd.c:112-118` 注释），然后 `bus_probe_device`。
  - 超时：`driver_deferred_probe_check_state()`（`dd.c:289-302`）：`ENODEV`/`ETIMEDOUT`/`EPROBE_DEFER` 三种结局。
  - 日志与诊断：`dev_err_probe()`（`core.c:5063`），对 `-EPROBE_DEFER` 降级为 debug 并记录原因，供 debugfs `devices_deferred` 查看（`dd.c:228,244`）。
- **槽位**：驱动在 probe 里 `return dev_err_probe(dev, PTR_ERR(x), "Failed to get GPIO\n");`（`reset-tps380x.c:86-88`）。
- **不变式**：
  1. 尽早返回（`driver.rst` 约 175-178 行）。
  2. 已创建子设备后不得返回（`driver.rst` 约 180-185 行警告块）。
  3. 不能和 `platform_driver_probe()` 并用（`platform.c:948`）。
  4. 失败要用 `dev_err_probe` 而不是 `dev_err`：同一调用同时完成「打日志、降噪、记录原因、透传错误码」。
- **强制手段**：约定错误码 + core 排队；`dev_err_probe` 提供统一格式；文档警告；超时有 `deferred_probe_timeout`。**未找到** 对「在 `-EPROBE_DEFER` 之前已创建子设备」的机器检查。
- **典型实现者**：`reset-tps380x.c:86`；`drivers/base/core.c:1050-1073`（core 自己在 `device_links_check_suppliers` 里 `return dev_err_probe(dev, -EPROBE_DEFER, "wait for supplier %pfwf\n", sup_fw)`）；`dd.c:82`。
- **复现计数**：`EPROBE_DEFER` 1833 行/1031 文件；`dev_err_probe(` 7989 行/2311 文件。抽查 `reset-tps380x.c:87`、`core.c:1071`（见上）、`dd.c:301`，均真实使用。
- **7.0 现状**：`dev_err_probe` 已成为事实上的标准写法；同时已有 `dev_warn_probe`（`core.c:5063` 之后的注释块）。
- **业务类比**（猜想）：「前置条件未满足」不是失败，而是返回 `RETRY_LATER`，引擎入队并在任何相关状态变更时重放；业务代码不得 sleep 轮询。填补「配额与背压」与「事件驱动重试」空白。
- **与其它形状的关系**：01.8 使 supplier 未就绪这件事被 core 自动判断；01.1 里 `call_driver_probe` 负责分类。
- **置信度**：高。

### 01.8 依赖图（Device Links 与 fw_devlink）

- **本质**：supplier→consumer 是显式边对象；边决定 probe 先后、挂起/恢复/关机顺序、runtime PM、`sync_state`。固件（DT/ACPI）可以自动生成这些边（fw_devlink）。
- **骨架**：
  - `device_link_add(consumer, supplier, flags)`：`core.c:727`；注释说明：副作用是重排 `dpm_list` 与 `devices_kset`，把 consumer 及其依赖者移到尾部（`core.c:716-720` 区段）；supplier 必须已注册，consumer 可以未注册（`core.c:722-725` 区段）。
  - 状态机：`DL_STATE_NONE/DORMANT/AVAILABLE/CONSUMER_PROBE/ACTIVE/SUPPLIER_UNBIND`，`include/linux/device.h:303-310`；标志位 `DL_FLAG_STATELESS…DL_FLAG_CYCLE`，`device.h:325-334`。
  - probe 前置检查：`device_links_check_suppliers()`，`core.c:1050`，被 `really_probe` 在 `dd.c:683` 调用。
  - 解绑：supplier 解绑前先解绑 consumer，`device_links_busy` + `device_links_unbind_consumers`（`dd.c:1318-1334`）。
  - 固件到链路：`fw_devlink_link_device(dev)`（`core.c:3687`，定义 `core.c:2316`）；模式开关 `fw_devlink=` 早期参数，`core.c:1655-1672`。
  - 文档：`Documentation/driver-api/device_link.rst`：suspend/resume/shutdown 顺序与「consumer 在 supplier probe 之前不会被探测」（文件头部 9-35 行）。
- **槽位**：驱动很少直接调用（`device_link_add(` 121 行/93 文件）；主要「槽位」是 DT 里的 phandle（clocks、resets、gpios 属性）。
- **不变式**：
  1. 受管链路（`DL_FLAG_MANAGED`）由 core 在绑定时更新状态；`DL_FLAG_STATELESS` 与 `AUTOREMOVE_*`/`AUTOPROBE_CONSUMER` 不得同时使用，否则返回 NULL（`core.c:707-711` 区段注释）。
  2. 不允许 `consumer == supplier`（`WARN_ON`，`core.c:979`）。
  3. 状态不变式用 `WARN_ON(link->status != DL_STATE_...)` 守护（`core.c:1344,1383,1504,1635,1640`）。
  4. 在挂起过程中不得添加链路（`device_link.rst` 约 53-57 行）。
- **强制手段**：运行时 WARN；状态机；文档。
- **典型实现者**：`core.c:727`；`dd.c:683`；`core.c:2104`（`fw_devlink_create_devlink`）。
- **复现计数**：见概览表。抽查：`core.c:979`、`dd.c:683`、`device.h:700`（`struct device_link` 含 `status`、`kref`）。
- **7.0 现状**：默认 `FW_DEVLINK_FLAGS_RPM`（`core.c:1655`）；有环检测标志 `DL_FLAG_CYCLE`；`FWNODE_FLAG_BEST_EFFORT`（`fwnode.h:41`）允许缺 supplier 时也先探测。
- **业务类比**（猜想）：服务/模块之间的显式依赖边，决定启动顺序、停机逆序、健康检查就绪门槛；边可以从声明（配置）自动推导，而不是业务代码手写。
- **与其它形状的关系**：给 01.7 提供「是否该 defer」的判断；与 01.9 component 同属「多个对象协同到位」但粒度不同。
- **置信度**：高（概念），中（fw_devlink 内部细节只读了入口）。

### 01.9 聚合装配（Component / Aggregate）

- **本质**：N 个独立 probe 的兄弟设备，在「全部到齐」之后由聚合者一次性 bind，解绑时反向。
- **骨架**：`component_master_add_with_match()`（`component.c:512`）注册聚合者与匹配列表；各组件 `component_add(dev, ops)`（`component.c:805`）；`try_to_bring_up_aggregate_device`（`component.c:227`）判定齐全后调 master `bind`；`component_bind_all()`（`component.c:695-720`）按匹配列表顺序 bind，中途失败则对已成功者**逆序**调 `unbind`（`component.c:712-720`）。
- **槽位**：`struct component_ops { bind; unbind }`（`include/linux/component.h:16-34`）；`struct component_master_ops { bind; unbind }`（`component.h:52`）。
- **不变式**：
  1. `component_bind_all` 需持有 `component_mutex`，`WARN_ON(!mutex_is_locked(...))`（`component.c:702`）。
  2. 绑定顺序 = 匹配列表顺序；失败回滚 = 逆序（`component.c:706-720`）。
  3. master.bind 的三步惯例（分配聚合体、`component_bind_all`、注册聚合体）在 `component.h:60-62` 起的注释里。
- **强制手段**：运行时 WARN；回调类型；注释。
- **典型实现者**：`drivers/misc/mei/mei_lb.c`、`drivers/misc/mei/pxp/mei_pxp.c`、`drivers/power/supply/ab8500_charger.c`（`rg -l` 命中的前几个文件）。
- **复现计数**：`component_add(` 191 行/150 文件；`component_master_add_with_match(` 45 行/40 文件。抽查前三个命中文件均含 `component_master_add_with_match`，真实用法。
- **7.0 现状**：已引入 `struct aggregate_device`（`component.h:44`）与 `component_match_add_typed`（`component.h:104`）；本次没有读 DRM 里的主要使用者。
- **业务类比**（猜想）：一个复合业务能力（如「结算」由风控、账务、通知三个独立模块组成）：只有全部模块就位才对外开放，撤销时逆序。
- **与其它形状的关系**：用 01.8 的「到位」概念，但是应用层的 all-or-nothing。
- **置信度**：中（只在内核图形/媒体类里密集，独立子系统数不确定，约 40 个文件，复现性足够）。

### 01.10 属性组作为统一自省面（Attribute Group）

- **本质**：设备对外的可读写状态以 `attribute_group` 声明，由 core 在发布前统一创建、在删除时统一移除；用户态读到的 sysfs 与 uevent 严格同步。
- **骨架**：
  - `device_add_attrs()`：`core.c:2893`，其中 `device_add_groups(dev, dev->groups)` 在 `core.c:2911`；class/type/bus 级 groups 也在此，bus 级在 `bus.c:566`。
  - 驱动级 `dev_groups` 在 probe 成功后追加：`dd.c:740`；失败回滚 `dev_groups_failed`（`dd.c:781-783`）。
  - `ATTRIBUTE_GROUPS(name)` 宏：`include/linux/sysfs.h:290-299`，用 `_Generic` 同时接受 `struct attribute **` 与 `const struct attribute *const *`。
  - `DEVICE_ATTR_RW/RO/WO` 宏（定义文件本次未读）；`device_create_with_groups`：`core.c:4442`。
- **槽位**：`show/store` 函数 + `DEVICE_ATTR_RW(name)`。
- **不变式**：
  1. 属性必须在 `KOBJ_ADD` uevent 之前创建，「The only way to realize that is by defining an attribute group」（`device.rst:56-57`）；晚加属性用户态不会收到通知（`device.rst:113-120`）。
  2. 本规则对应 `core.c:2893-2911` 早于 `core.c:3671`。
  3. 属性命名约定 `DEVICE_ATTR_RW(foo)` 要求函数名为 `foo_show/foo_store`（宏展开细节未读，凭 checkpatch 规则推断）。
- **强制手段**：宏；checkpatch 对 `DEVICE_ATTR` 使用的检查：`scripts/checkpatch.pl:7620-7625`（提示「could be DEVICE_ATTR_<FOO>」）及全局可写权限检查 `:7615`；文档。
- **典型实现者**：`drivers/base/dd.c:747`（`dev_attr_state_synced`）；本次未深读具体驱动。
- **复现计数**：`DEVICE_ATTR_(RW|RO|WO)\(` 4924 行/816 文件；`ATTRIBUTE_GROUPS(` 662 行/513 文件。
- **7.0 现状**：趋势是 `DEVICE_ATTR_*` 取代裸 `DEVICE_ATTR`；`dev_groups` 在 driver/bus/class 三层都存在（`device/driver.h:79`、`device/bus.h:86-88`、`device/class.h:54`）。
- **业务类比**（猜想）：每个业务对象带一张「可观测/可配置字段表」，管理接口、审计、导出全部从这张表生成，不允许另写读写入口。填补「对外接口的版本演进」与「槽位上的权限钩子」（权限即 `mode`）。
- **与其它形状的关系**：被 01.4 的发布顺序约束；其事件通告见 01.11。
- **置信度**：高。

### 01.11 只通告事实的事件（uevent）

- **本质**：内核只发「某对象发生了某动作」（ADD/REMOVE/CHANGE/MOVE/ONLINE/OFFLINE/BIND/UNBIND）加一组环境变量，用户态 udev 决定设备节点权限、模块加载等所有策略。
- **骨架**：`enum kobject_action`（8 个枚举，`include/linux/kobject.h:53-62`）；`kobject_uevent_env()`：`lib/kobject_uevent.c:476`，`uevent_suppress` 时跳过（`:514-516`）；发送通道为 netlink 广播（`:331,373,735`）与（仅早期引导的）`uevent_helper` 用户态程序（`:263,615-635`）；总线/类通过 `uevent` 回调补充环境变量（`platform_uevent`，`platform.c:1373`）。
- **槽位**：总线的 `.uevent = platform_uevent`（`platform.c:1493`）添加 `MODALIAS` 等变量。
- **不变式**：
  1. `KOBJ_ADD` 必须在属性创建之后（01.10）。
  2. 内核不得等待用户态响应（`call_usermodehelper_exec(..., UMH_NO_WAIT)`，`kobject_uevent.c:635`）。
  3. modalias 与 `MODULE_DEVICE_TABLE` 对应，才能自动加载模块（01.2）。
- **强制手段**：枚举只有 8 项（接口窄）；文档（`kobject.rst`）。
- **典型实现者**：`core.c:3671`（add）、`dd.c:1356`（UNBIND，见 `__device_release_driver` 末尾）、`driver.c:254`。
- **复现计数**：本次未统计全树 `kobject_uevent(` 次数，标「未统计」。
- **7.0 现状**：无变化迹象。
- **业务类比**（猜想）：核心系统只发出「订单已创建/已支付」这类事实事件，所有定价、通知、风控策略都订阅；事件种类被一个小枚举限定。
- **与其它形状的关系**：01.12 是同一思想的进程内版本。
- **置信度**：中高；可迁移性高，但内核特有部分（netlink、helper）不迁移。

### 01.12 订阅某类对象的出现与消失（class_interface / bus notifier）

- **本质**：订阅者注册一个 `{add_dev, remove_dev}`，core 在注册时对现存设备回放，之后每次增删推送。
- **骨架**：`struct class_interface { node; class; add_dev; remove_dev }`（`include/linux/device/class.h:215-221`）；`class_interface_register()`（`drivers/base/class.c:482`）；`device_add()` 末尾遍历 `sp->interfaces` 调用 `add_dev`（`core.c:3705-3715`，持 `sp->mutex`）。`bus_register_notifier`：`drivers/base/bus.c:1045`，事件如 `BUS_NOTIFY_ADD_DEVICE`（`core.c:3670`）、`BUS_NOTIFY_UNBIND_DRIVER`（`dd.c:1340`）。
- **槽位**：`add_dev(struct device*)`、`remove_dev(struct device*)`。
- **不变式**：回调在持有 class 锁的上下文中调用（`core.c:3705-3715`），回调内不得再次操作同一 class 的订阅表（由锁隐含，文档未明说，推断）。
- **强制手段**：`__must_check`（`class.h:223`）；锁。
- **典型实现者**：`kernel/time/alarmtimer.c`、`drivers/scsi/sg.c`、`drivers/scsi/ses.c`、`drivers/hwmon/drivetemp.c`（`rg -l 'struct class_interface'` 命中前几项）。
- **复现计数**：`class_interface_register(` 14 行/12 文件；`bus_register_notifier(` 57 行/51 文件。抽查前者：`sg.c`、`ses.c`、`alarmtimer.c` 均为真实订阅。
- **7.0 现状**：`class_interface` 使用面很窄（12 个文件），趋势是不再扩张；notifier 更广。
- **业务类比**（猜想）：「订阅某类实体的创建与销毁，并对注册之前已存在的实体补发」，避免漏事件的竞态。
- **与其它形状的关系**：01.11 的进程内版本。
- **置信度**：中（复现数小，但同构性好）。

### 01.13 异构描述的适配层（fwnode_operations）

- **本质**：用一张函数指针表把 DT、ACPI、软件节点三种描述统一成同一个属性/引用/图读取接口，驱动只写一次。
- **骨架**：`struct fwnode_operations`（`include/linux/fwnode.h:139-185`，含 `property_read_int_array/string_array`、`get_reference_args`、`graph_*`、`iomap`、`irq_get`、`add_links` 等）；调用宏 `fwnode_call_int_op/bool_op/ptr_op`（`fwnode.h:187-200`），对缺失的 op 给出统一默认值（`-ENXIO`/`false`/`NULL`）；统一入口如 `device_get_match_data`（`property.c:1337-1340`）。
- **槽位**：三个实现：`of_fwnode_ops`（`drivers/of/property.c:1640`）、ACPI（`drivers/acpi/property.c:1739` 的宏生成）、`software_node_ops`（`drivers/base/swnode.c:694`，只填了属性/子节点/引用/图，没有 `device_get_match_data`）。
- **不变式**：缺失 op 时必须有定义的失败值（宏里固定）；`fwnode_handle` 内嵌 `ops` 指针（`fwnode.h:54`）。
- **强制手段**：类型；宏默认值。
- **典型实现者**：上述三个。
- **复现计数**：`rg -c fwnode_operations` 命中文件 9 个，其中真正的实现者为 3 个独立来源（of、acpi、swnode），另有 irqdomain、sysfb_efi 做特殊用途；抽查 `swnode.c:694`、`of/property.c:1640`、`acpi/property.c:1739` 真实。
- **7.0 现状**：`device_get_match_data`（1509）取代 `of_device_get_match_data`（927）的趋势。
- **业务类比**（猜想）：同一业务能力的多种外部描述（不同供应商的报文格式）被一张适配 ops 表归一，业务代码只读归一后的接口。
- **与其它形状的关系**：01.2 的 match data 依赖它；01.8 的 fw_devlink 通过 `add_links` op（`fwnode.h:184`）拿到依赖。
- **置信度**：高（可迁移性中，更像「适配器」这一经典模式，在内核里与「ops 表」合用）。

### 01.14 轻量总线：auxiliary 与 faux

- **本质**：auxiliary 解决「一个物理设备被拆成多个功能由不同驱动绑定」；faux 解决「没有任何资源也想有个 device 来挂东西，不想写总线/驱动」。两者都是把完整的三元绑定（01.1）收缩成一个窄契约。
- **骨架**：
  - auxiliary：`auxiliary_bus_type`（`auxiliary.c:254-262`，`.match = auxiliary_match`）；设备名 `"%s.%s.%d" = modname.name.id`（`auxiliary.c:321-340`）；`auxiliary_device_init()` 校验 parent 非空、name 非空（`auxiliary.c:281-298`）。
  - faux：`faux_bus_type` 的 match 永远返回 1，「Match always succeeds, we only have one driver」（`faux.c:34-37`）；单一内部驱动 `faux_driver`，`PROBE_FORCE_SYNCHRONOUS` 且 `suppress_bind_attrs`（`faux.c:76-88`）；`faux_device_create()`（`faux.c:204`）在 probe 没成功时让创建失败（`faux.c:166-171` 注释）。
- **槽位**：auxiliary：`struct auxiliary_driver { probe(auxdev, id); void remove; shutdown; id_table }`（`include/linux/auxiliary_bus.h:189-196`）；faux：`struct faux_device_ops { probe; void remove }`（`include/linux/device/faux.h:45-48`）。
- **不变式**：
  1. auxiliary：父设备必须提供 `release`，通过 `container_of` 回收整个包含者；`dev.parent` 与 `name` 必填（上面两处 `pr_err` + `-EINVAL`）。
  2. auxiliary：匹配用的 ID 是 `modname.devname` 字符串，所以驱动的 `id_table` 条目要与父模块名一致（`auxiliary_bus.h:171-182` 注释示例 `"foo_mod.foo_dev"`）。
  3. faux：必须走 `faux_device_create` / `faux_device_destroy`，没有 match 表可填。
- **强制手段**：入口函数里的运行时参数检查；类型；文档注释里的完整示例（`auxiliary_bus.h:150-188`）。
- **典型实现者**：`module_auxiliary_driver(` 在 67 个文件；`auxiliary_device_init(` 57 行/46 文件；`faux_device_create*` 26 行/17 文件，含 `drivers/char/tlclk.c`、`drivers/misc/lis3lv02d/lis3lv02d.c`、`net/wireless/reg.c`（输出里的前几项，其中 `lis3lv02d`、`tlclk` 的真实用法未打开确认）。
- **7.0 现状**：faux 是 2025 年新增（`faux.c:3-4` 版权年份 2025），用于取代「为了有个 device 而注册的假 platform_device」。
- **业务类比**（猜想）：「一个主模块把能力拆给多个可插拔扩展」用窄契约（名字 + 回调）；「无资源的内部组件也需要一个可观测实体」时用无匹配的固定通道。
- **与其它形状的关系**：01.1 的收缩版；01.4 被包装进各自的 init/add。
- **置信度**：高（aux，独立子系统 ≥ 10 个：网卡/RDMA/SOF 等；我只确认计数，未逐个打开）；中（faux，新且使用面小）。

### 01.E1 绑定失败的反向标签回滚阶梯

- **本质**：多步骤构造时每一步成功后都有对应清理标签，失败时 `goto` 到最近标签，按反序撤销。
- **证据**：`really_probe` 的 `dev_sysfs_state_synced_failed → dev_groups_failed → probe_failed → sysfs_failed → pinctrl_bind_failed → done`（`dd.c:776-790`）；`device_add` 的十余个错误标签（`core.c:3720-3745`）。
- **与 devres 的关系**：devres 把驱动内的手写阶梯换成自动逆序；core 自己因为步骤是固定的，所以保留手写阶梯。
- **置信度**：中。通行写法，更适合并入 01.6 的「作用域化补偿」。

### 01.E2 强制自检：probe→remove→probe（DEBUG_TEST_DRIVER_REMOVE）

- **本质**：core 在调试配置下，对每个可 unbind 的驱动，在首次 probe 成功后立刻 remove 再 probe 一遍，把「probe 与 remove 不成对」变成必然暴露的运行时错误。
- **证据**：`dd.c:669-670`（`test_remove = IS_ENABLED(CONFIG_DEBUG_TEST_DRIVER_REMOVE) && !drv->suppress_bind_attrs`），自检块 `dd.c:753-764`，通过 `goto re_probe` 重来。
- **可迁移性**：高：任何「创建/销毁」配对的业务引擎，都可以在测试环境里自动做「创建→销毁→再创建」，强制对称。
- **置信度**：中（本次只读了这段，未看 Kconfig 说明）。

### 01.E3 「所有消费者就绪后」才收尾（sync_state）

- **本质**：supplier 不得提前关闭启动期留下的状态（如时钟、电源域），直到 device link 图上所有 consumer 都已绑定；core 提供一次性回调。
- **证据**：`driver.h:110`（`sync_state` 槽位）；`dd.c:744-750`（`dev_has_sync_state` 时创建 `state_synced` 属性）；`Documentation/driver-api/driver-model/driver.rst`「sync_state is called only once for a device…」一节（约 225-235 行）；`core.c:1180-1187`（`device_links_supplier_sync_state_pause/resume`）。
- **置信度**：中。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 总线/驱动/设备三元注册与匹配 | 证实 | `include/linux/device/bus.h:90-95`；`device/driver.h:111-114`；`driver.c:225`；`dd.c:667`；`core.c:3572` | 名字与记忆一致。补充：总线方法优先于驱动方法（`driver.c:236-240`、`dd.c:636-645`）。 |
| 2 声明式 ID 表 + `device_get_match_data` | 证实 | `reset-tps380x.c:109-113`；`property.c:1337` | `device_get_match_data` 现在是 fwnode ops 的一行转发，不再绑定 OF。 |
| 3 `module_platform_driver` 等宏 | 证实 | `driver.h:266`；`platform_device.h:289,299` | 另有 `module_platform_driver_probe`（`platform_device.h:307`），它与延迟探测不兼容。 |
| 4 两阶段构造，add 失败必须 put | 证实 | `core.c:3563-3570,3156-3160` | 文字明确。 |
| 5 kref + release | 部分证实 | `kref.h`；`kobject.c:663`；`core.c:2542-2570` | 概念正确，但 `kobj_type.release` 在 `struct device` 上有三级回落（`dev->release` → `type->release` → `class->dev_release`），没有 release 则 WARN（`core.c:2568`）。`struct kobj_type` 的具体定义本次只在 `kobject.h:69` 看到字段指针，未读全。 |
| 6 devres 逆序释放 | 证实 | `devres.c:496-508`；`dd.c:610` | `devm_add_action_or_reset` 在 `devres.h:169-181`。 |
| 7 `-EPROBE_DEFER`、队列、`dev_err_probe` | 证实 | `dd.c:82-125,176-200,889-902`；`core.c:5063` | 队列分 pending/active 两个列表（`dd.c:176-200`）。 |
| 8 device links 与 fw_devlink | 证实 | `core.c:727,1050,1655-1672`；`device.h:303-334` | 状态机与标志位比记忆里丰富。 |
| 9 component 框架 | 证实 | `component.h:16-52`；`component.c:512,695,805` | 新增 `aggregate_device` 类型（`component.h:44`）。 |
| 10 `DEVICE_ATTR_RW`、`attribute_group`、`ATTRIBUTE_GROUPS`、`dev_groups` | 证实 | `sysfs.h:290-299`；`dd.c:740`；`device/driver.h:79` | `dev_groups` 存在于 driver、bus、class 三层。`DEVICE_ATTR_RW` 宏定义本次未读，仅确认使用 4924 行。 |
| 11 uevent | 证实 | `kobject.h:53-62`；`kobject_uevent.c:476` | 8 种动作。 |
| 12 `class_interface`、`bus_register_notifier` | 证实（但使用面窄） | `class.h:215-221`；`bus.c:1045` | `class_interface` 只在 12 个文件使用，复现性在 3 个以上但边缘。 |
| 13 `fwnode_operations` 统一 OF/ACPI/swnode | 证实 | `fwnode.h:139`；`of/property.c:1640`；`swnode.c:694`；`acpi/property.c:1739` | 无不符。 |
| 14 auxiliary 与 faux | 证实 | `auxiliary.c:254,281`；`faux.c:76-90,204` | faux 是 2025 年新增（`faux.c:3-4`），我记忆里没有它，核实存在。 |

## 种子之外的发现

1. **01.E2 `DEBUG_TEST_DRIVER_REMOVE`**：core 自己做「创建→销毁→再创建」对称性测试（`dd.c:668,753-766`）。这是少见的「框架把不变式变成可执行检查」的例子，迁移价值很高。
2. **01.E1/01.6 反向补偿阶梯与 devres 的分工**：core 自己的固定步骤用手写标签阶梯，驱动的可变资源用 devres 栈。业务系统里对应「固定阶段用显式回滚，业务资源用栈式补偿」。
3. **01.E3 `sync_state`**：supplier 在所有 consumer 绑定完毕后才允许「收回启动态」，是「依赖图 + 一次性收尾回调」的结合。
4. **驱动方法与总线方法的二级槽位**：总线若提供 `probe/remove`，驱动层同名槽位被 `pr_warn` 要求弃用（`driver.c:236-240`），子总线再用强类型 `platform_driver` 把 `struct device*` 换成 `struct platform_device*`（`platform.c:1392-1436`）。这是「ops 表二次类型化」的稳定套路。
5. **match 的 `-ENODEV/-ENXIO` 约定**：probe 返回这两个值表示「匹配到了但其实不归我」，core 只记 debug 不报错（`dd.c:648-653`），是「软拒绝」的语义。

## 本分区特别问题的回答

**1. 150 行以内的真实 platform driver：`drivers/reset/reset-tps380x.c`（126 行）逐段标注。**

| 行 | 内容 | 谁决定 |
|---|---|---|
| 1-10 | SPDX、版权 | 规则决定（SPDX 必需，checkpatch），文字自由 |
| 12-18 | include | 由所用 API 决定，几乎唯一 |
| 20-30 | `struct tps380x_reset`、`tps380x_reset_devdata` | **业务自由**（私有状态 + 变体数据结构） |
| 32-36 | `to_tps380x_reset` (container_of) | 形状决定（嵌入 rcdev，反向取外层） |
| 38-57 | assert/deassert 具体实现 | **业务自由**（硬件行为，GPIO + 延时） |
| 59-62 | `reset_control_ops` 表 | 形状决定结构（reset 子系统的 ops 表），内容业务 |
| 64-69 | `of_xlate` | 子系统槽位，业务极少 |
| 71-79 | probe 头：`dev = &pdev->dev`，`device_get_match_data`，空则 `-EINVAL` | **形状决定**（取变体数据的唯一写法） |
| 81-83 | `devm_kzalloc` | **形状决定**（私有状态分配，用 devres） |
| 85-88 | `devm_gpiod_get` + `dev_err_probe` | 资源获取由形状决定，**使用哪个资源**业务自由 |
| 90 | 取变体参数 | 业务（用哪个字段，这里取 `max_reset_ms`） |
| 92-98 | 填 `rcdev` | 子系统槽位；字段值业务 |
| 100 | `devm_reset_controller_register` | 形状决定（发布放最后且自动回收；是 probe 的最后一个动作，也是唯一的「对外发布」） |
| 103-107 | 变体数据 | **业务自由** |
| 109-113 | `of_device_id` 表 + `MODULE_DEVICE_TABLE` | 形状决定结构，行内容（compatible、.data）业务 |
| 115-121 | `platform_driver`（只有 `.probe`，没有 `.remove`） | 形状决定；不写 `.remove` 本身是形状允许的（全部 devm） |
| 122 | `module_platform_driver(...)` | **完全由形状决定** |
| 124-126 | MODULE_* | 由规则决定 |

统计：126 行中，形状完全决定的约 40 行（include、probe 头、分配、发布、表结构、platform_driver、注册宏、MODULE 声明），业务自由约 45 行（私有结构、硬件操作、变体数据、字段值），其余是两者混合（ops 表、填充 rcdev）。注意这个例子里存在**两层嵌套形状**：外层 platform driver，内层 reset controller ops。

**2. `Documentation/driver-api/driver-model/` 明文规定的顺序规则**（均为本次读到的原文位置，部分行号为「约」，因为我读取时只取了片段）：

- probe 失败返回负值时，驱动必须已释放所有它申请的资源（`driver.rst` 约 168-170）。
- 若要 defer，必须「尽早」返回 `-EPROBE_DEFER`，且在已创建子设备后不得返回，否则可能无限循环（`driver.rst` 约 175-185）。
- 设备属性必须在 `KOBJ_ADD` uevent 之前创建，唯一办法是属性组；事后 `device_create_file` 用户态不会得到通知（`device.rst:56-57,113-120`）。
- `device_unregister` 之后不得立刻释放：必须等 core 调 release 方法再释放总线特有对象（`porting.rst:177-182`）。
- PM 列表顺序必须保证设备先于其物理父设备关闭，顺序由 parent 决定，所以 `dev->parent` 必须正确设置（`porting.rst:138-143`）。
- `platform_register_drivers`：中途注册失败则对已注册者**逆序**注销（`platform.rst:77-78`）。
- sync_state 只调用一次，且在所有 consumer 成功探测之后；首次尝试在 `late_initcall_sync()`（`driver.rst` sync_state 一节）。
- 关于 kobject（`Documentation/core-api/kobject.rst`）：先 `kobject_init` 再 `kobject_add`（118-125）；`kset` 须在 add 前赋值（132）；每个 kobject 必须有 release（279-284）；kobject add 之后禁止直接使用对象名而应 put（263-265）。

**3. `platform_driver.remove` 在 7.0 的签名**：`void (*remove)(struct platform_device *)`，`include/linux/platform_device.h:236`。包装 `platform_remove` 返回 `void` 且无返回值可传播（`platform.c:1429-1436`）。`bus_type.remove` 也是 `void`（`device/bus.h:94`）；`auxiliary_driver.remove`、`faux_device_ops.remove`、`pci_driver.remove`、`i2c_driver.remove`、`spi_driver.remove` 均为 `void`（见 01.1 典型实现者的行号）。只有 `struct device_driver.remove` 仍为 `int (*remove)(struct device *)`（`device/driver.h:113`），但 core 调用时并不使用返回值（`dd.c:625-634`）。全树里签名为 `static int *_remove(struct platform_device *` 的只有 2 处，且都在注释里（`drivers/video/aperture.c:105`、`drivers/gpu/drm/drm_drv.c:356`）；`static void *_remove(struct platform_device *` 为 2476 处；过渡期的 `.remove_new` 在 7.0 已无痕迹（`rg remove_new` 仅命中无关的 goto 标签 `fib_trie.c:1373`、`pata_parport.c:798`）。

演进说明了什么（注：无 `.git`，历史过程是我的记忆，**本树内无法验证**；以下只依据 7.0 现状推断）：
- 销毁不可失败：core 从不使用 remove 的返回值，返回 `int` 是一个骗人的承诺，把它改成 `void` 把「错误被忽略」这个事实写进了类型。
- 做法是**把不变式迁移进类型签名**，而不是靠文档或评审：类型一改，所有写 `return 0;` 的 remove 就被编译器拒绝，修正是机械的。
- 全树 2476 个 void remove 加零个遗留 int 说明迁移已完成；旧槽位 `device_driver.remove` 仍留着 `int` 说明迁移是自上而下按总线进行的，核心结构最后改（或没必要改）。
- 对 harness 的启示：当发现某个槽位的返回值被框架忽略，就应当改为 `void`，让不可表达的错误路径无法被写出。

## 本分区最值得产品化的 3 个形状及理由

1. **01.6 作用域化资源（devres）**：对业务系统最直接地填补「跨步骤的补偿回滚」空白。每步申请资源即压入释放动作，成功/失败/重试都走同一出口，逆序是唯一正确顺序；`_or_reset` 变体消除了「注册失败的半拉状态」。reset-tps380x 全文没有一条错误处理标签或 remove，是极佳的演示。强制点明确（类型、WARN、cocci）。
2. **01.4 + 01.5 两阶段构造 / 引用计数 + release**：填补「对象生命周期」空白。规则可以机器检查：add 之后禁止直接回收，release 必须存在且不得为空，发布步骤必须是最后一步。内核有运行时 WARN，业务侧可以在构建期（builder 校验）报错。
3. **01.1 + 01.2 + 01.7 三元绑定 + 匹配表 + 延迟探测的组合**：这是「按 key 选择实现的注册表」与「依赖未就绪时的重试」的合并形状。骨架（match→probe→publish→回滚）由引擎持有，槽位是 probe/remove 与一张声明式表，`.data` 携带变体参数，`RETRY_LATER` 是一等返回码，并配有 01.E2 的对称性自检。同构对象是「渠道/供应商/规则表」这类业务数据字典，机器检查（表必须 const、必须有哨兵、必须成对声明）容易写出。

次选：01.8 依赖图（启动/停机顺序，适合多服务编排）与 01.E2 对称性自检（可作为 harness 的测试钩子）。

## 未完成或没把握之处

- `device_initialize(` 的全树计数被超时截断，未取得。
- `DEVICE_ATTR_RW` 宏本体、`MODULE_DEVICE_TABLE` 宏本体、`struct kobj_type` 完整定义、`mod_devicetable.h` 没有读。
- 没有逐个打开 aux、faux、component 的外部实现者确认其行为，只确认了使用计数和命中文件名。
- checkpatch/cocci 对「add 之后直接 kfree」「EPROBE_DEFER 之前已建子设备」的专门检查**未找到**；`devm_free.cocci` 只确认文件存在。
- `Documentation` 引用中标「约」的行号是读取片段时的估计，核查时请以原文为准。
- 无 `.git`，演进史（如 `.remove_new`）无法在本树内验证。
