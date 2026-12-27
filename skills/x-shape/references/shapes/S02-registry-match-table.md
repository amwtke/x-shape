<!-- 由 tools/build_skill.py 从 shapes/S02-registry-match-table.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S02-registry-match-table.md -->

# S02 注册与匹配表（Registry + Match Table）

> **一句话**：实现者带着一张声明式匹配表（键的列表，每个键可带变体数据）向引擎注册；引擎负责匹配、绑定、调用实现者的入口函数；实现者不自己查找对象、不自己实例化，新增一个实现只动它自己的文件。
> **属于**：[X01 插件](X01-plugin.md)｜**填补的空白**：按 key 选实现｜**证据**：9 个独立子系统（驱动模型、USB/PCI、qdisc 与 rtnetlink、IPVS、KVM、crypto、input、链接段表、Rust 抽象），置信度 高
> **来源笔记**：z01 01.1；z01 01.2；z01 01.3；z01 01.14；z01 01.E2；z01 特别问题；z12 12.2；z12 12.10；z13 13.2；z13 13.4；z04 04.11；z04 04.17；z04 04.18；z03 03.1；z20 20.8；z20 20.10；z20 20.14；z08 08.4；z17 17.2；z17 17.4

## 1. 什么时候用
- 业务文档按类别列出处理方式：「采购单这样处理，退货单那样处理，调拨单再另一样」，各类别之间的处理逻辑没有共同的算法骨架，只是各干各的。
- 文档写着「以后会不断接入新的渠道 / 新的单据 / 新的消息类型，新增时不要改旧代码」。
- 每个类别除了处理逻辑，还带一小撮参数（费率、限额、字段映射、超时），同一份处理逻辑可以服务好几个相近类别，只是参数不同。
- 文档里有一张「类型 / 渠道编码 / 消息码 → 处理方」的对照表，并且要求「编码重复要报错」「上线前能列出所有已支持的类型」。
- 同一个编码可能要在运行中追加（运营在后台把新编码挂到已有处理方上）。
- **不适用**：
  - 只有一种实现、没有按 key 选择的需求，直接写成普通函数库，需要时再外包一层注册表（内核里固定算法已改为库函数优先，注册表只是外面的薄封装）。
  - 各实现满足同一份契约、可以互相替换，由配置或评分决定用哪个，并且要在线切换：用 S03 可切换策略。判别办法：把一个实现换成另一个，调用方的结果语义是否仍然成立。S02 里换不了，采购单处理方不能去处理退货单，键本身决定谁来；S03 里换得了，两个定价算法对同一笔订单都给得出价格。
  - 键不明确、要逐个问「是不是你的」：用 S04 认领链。
  - 键到「动作或标志位」的一张表，没有独立的实现函数：用 S05 例外表或 S23 规则表。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎持有注册表容器和它的锁；实现者看不到容器。
2. 注册入口先校验：必填字段齐全、键合法、键不与已注册的重复；任何一项不过就返回错误，注册表保持原样。
3. 注册成功后，引擎拿这个新实现去匹配所有已经存在的对象（晚到的实现也能接上）。内核里是 `drivers/base/bus.c:756` 的 `driver_attach`。
4. 对象出现时，引擎拿它去匹配所有已注册的实现（先到的对象也能接上）。内核里是 `drivers/base/dd.c:984` 的 `__device_attach_driver`，其中 `:991` 调 `driver_match_device`。
5. 匹配只在引擎里做，优先级由引擎固定：`drivers/base/platform.c:1346-1371` 的 `platform_match` 依次是显式指定、设备树、ACPI、ID 表、名字相等。
6. 匹配成功后由引擎调实现者的入口函数 `probe`（`drivers/base/dd.c:667` `really_probe`，`:721` 调 `call_driver_probe`）。返回值由引擎分类：0 成功；稍后再试静默；`-ENODEV/-ENXIO` 表示「匹配到了但其实不归我」只记 debug；其余才报错（`drivers/base/dd.c:640-662`）。
7. 入口函数失败时，引擎按固定标签逆序回收已做的步骤（`drivers/base/dd.c:776-790` 的 `probe_failed` 标签链，其中 `device_remove`），不留残留；进入入口函数前引擎检查资源列表必须为空（`drivers/base/dd.c:688-692`，否则 `-EBUSY`）。
8. 注销与注册成对，由引擎统一撤销绑定。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 匹配表 | 键的列表，每行可带一个指向常量的变体数据 | 是 | 空表等于永不匹配，注册可被拒 | 注册时被引擎读取；匹配时只读 |
| 变体数据 | 该键对应的常量参数 | 否 | 入口函数取到空指针自行拒绝 | 入口函数里一次取出 |
| probe（入口函数） | 绑定对象、申请资源、对外发布 | 是 | 无，缺则注册被拒 | 匹配成功之后、由引擎调；发布必须是最后一步 |
| remove（出口函数） | 释放设备特有资源 | 否 | 引擎只回收自己持有的资源 | 解绑时由引擎调，无返回值 |
| 名字与归属 | 实现的名字、所属模块 | 是 | 无 | 用于重名检查和引用计数 |

### 设计旋钮
- **键的类型**：整数 ID（KVM 设备类型号 `virt/kvm/kvm_main.c:4793` 的 `kvm_register_device_ops`）、字符串（qdisc 的 `id`、rtnetlink 的 `kind`）、字符串前缀（auxiliary 总线按 `模块名.设备名` 匹配，`drivers/base/auxiliary.c:171` 的 `auxiliary_match_id`）、多字段加通配位（USB 的 `USB_DEVICE` 宏族，z12 12.2）、地址区间（KVM IO 总线，`virt/kvm/kvm_main.c:5977` 的 `kvm_io_bus_register_dev`）。
- **注册时机**：链接期（链接段表，`include/asm-generic/vmlinux.lds.h:214` 的 `BOUNDED_SECTION_PRE_LABEL`，各子系统用 `OF_TABLE` 展开，`:338-339`）、初始化期（模块的 init 里调注册函数）、运行期可增删（USB `usb_store_new_id`，`drivers/usb/core/driver.c:42-112`）。
- **重名处理**：返回码并不统一，见第 3 节 R4；业务落地时统一成一种，并写进 build() 检查。
- **是否懒加载**：按名字第一次被引用时才去加载实现（qdisc `net/sched/sch_api.c:233`、rtnetlink `net/core/rtnetlink.c:4040`、IPVS `net/netfilter/ipvs/ip_vs_sched.c:125` 都是在查不到时调 `request_module`）。
- **注册是否先过测试**：crypto 注册后先放一个占位，已知答案测试通过才对外可见（`crypto/algapi.c:274-300` 的 `crypto_alloc_test_larval`、`:359-405` 的 `crypto_alg_tested`）。
- **变体数据放哪**：表行里的数据指针（设备树表），或表行下标对应的并行数组（Rust 的 `IdArray`，`rust/kernel/device_id.rs:71`，下标由宏生成）。
- **绑定方向**：单向（对象出现去找实现）或双向晚绑定（input 的注册设备、注册处理器两个方向都会遍历对方，`drivers/input/input.c:2378`、`:2467` 都是循环里调 `input_attach_handler`）。
- **标准项加私有项**：引擎持有标准键，实现者只能加编号高于标准上界、名字不与标准重名的私有键（devlink，z04 04.18，只来自同一子系统，置信度中）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X01-plugin.md](https://github.com/amwtke/x-shape/blob/master/formal/X01-plugin.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 渠道下线时，正在处理中的请求必须能做完 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 匹配表是 const 数据，以哨兵行结尾 | `drivers/reset/reset-tps380x.c:109-112`；Rust 侧由宏补哨兵，`rust/kernel/device_id.rs:59` 的 `sentinel` 字段、`:123` 的 `MaybeUninit::zeroed()` | C 侧仅约定（本次未找到检查哨兵的工具）；Rust 侧类型加 const 求值 |
| R2 | 变体数据是静态常量，入口函数里一行取出，不出现按型号的分支 | `drivers/reset/reset-tps380x.c:77-79` 的 `device_get_match_data`、`:90` 的 `devdata->max_reset_ms` | 仅约定；Rust 侧驱动的 `IdInfo` 关联类型与匹配表 `IdTable<Self::IdInfo>` 绑定，不一致则编译失败（`rust/kernel/driver.rs:21`，`rust/kernel/device_id.rs:165` 的 `IdTable<T, U>` 带变体类型参数 `U`） |
| R3 | 匹配只在引擎里做，实现者不能改匹配顺序或自己查对象 | `drivers/base/platform.c:1346-1371` 的 `platform_match`；`drivers/base/dd.c:991` 的 `driver_match_device` | 结构上强制：实现者只有表，没有匹配回调的位置（匹配回调属于总线类型） |
| R4 | 键重复在注册时被拒 | `drivers/base/driver.c:242-246`（`driver_find` 命中则 `-EBUSY`）；`net/sched/sch_api.c:136-141`（`rc` 初值 `-EEXIST`，`qops->id` 重名则 `goto out`）；`net/core/rtnetlink.c:623`；`net/netfilter/ipvs/ip_vs_sched.c:199-204`（`-EINVAL`）；`virt/kvm/kvm_main.c:4798-4799`；`drivers/md/md.c:8986-8989` 用 `xa_insert` | 注册函数的运行时返回值，返回码各子系统不同，见第 8 节 |
| R5 | 实现者之间互不引用，共享的东西放到引擎或公共头 | 各 qdisc、各 rtnetlink 设备种类的文件只引用引擎头 | 仅约定 |
| R6 | 入口函数失败不得留下副作用 | `drivers/base/dd.c:776-790` 的 `probe_failed` 标签链逆序回收；`drivers/base/dd.c:688-692` 入口前 `devres_head` 非空则 `-EBUSY`；Rust 侧由 `Registration` 的 `Drop` 注销（`rust/kernel/driver.rs:238`） | 引擎回收加检查；调试配置 `DEBUG_TEST_DRIVER_REMOVE` 强制「入口、出口、再入口」（`drivers/base/Kconfig:153`；`drivers/base/dd.c:669-670` 的 `test_remove`、`:754-765` 的 `device_remove` 后再探测），仅调试配置开启时生效 |
| R7 | 注册与注销成对，且只用样板宏生成，不手写启动与退出函数 | `include/linux/device/driver.h:266-276` 的 `module_driver`；`include/linux/platform_device.h:289` 的 `module_platform_driver`；宏注释「不要单独使用」`include/linux/device/driver.h:264` | 宏是唯一生成路径；是否有人手写：仅约定 |
| R8 | 「不归我」用专门的返回码表达，与失败区分 | `drivers/base/dd.c:652-654`；`drivers/input/input.c:995`（`-ENODEV` 不报错） | 引擎按返回码分类 |
| R9 | 动态追加的键和静态表走同一个匹配入口 | `drivers/usb/core/driver.c:343-345` 先调 `usb_match_dynamic_id`、没有再调 `usb_match_id` | 结构上强制：同一个调用点先后查动态 ID 与静态表 |
| R10 | 注册即验收（只在需要时用）：未通过验收的实现对外不可见 | `crypto/algapi.c:343`（清除 `CRYPTO_ALG_TESTED`）、`:395`（通过才置位） | 引擎持有标志位；注册表查找默认只认通过者（笔记 z20 20.10，未复核查找侧） |
| R11 | 键未命中时必须有显式处理（报错或默认处理方） | 内核里未命中是静默的：设备没有驱动就不绑定，不是错误 | 迁移新增 |
| R12 | 变体数据对象不可变，不在入口函数里被改写 | 内核里表是 const | 迁移新增（Java 里用不可变对象） |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S02-registry-match-table.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S02-registry-match-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 驱动模型（platform 等） | `drivers/base/driver.c:225` 的 `driver_register`，`drivers/base/bus.c:725` 的 `bus_add_driver`，`drivers/base/dd.c:667` 的 `really_probe` | `of_device_id[]` 加 probe（`include/linux/platform_device.h:234` 的 `struct platform_driver`） | `module_platform_driver(` 3761 行/3758 文件（本次 rg） | 已读 |
| USB / PCI | `drivers/usb/core/driver.c:42` 动态 ID（`usb_store_new_id`），`:343` 的 `usb_match_dynamic_id` 匹配；PCI 的 `pci_add_dynid` 在 `drivers/pci/pci-driver.c:53` | `usb_device_id[]` 加 probe/disconnect | USB `USB_DEVICE(` 约 7235 次（笔记计数，未复核） | 引擎已读，规模未复核 |
| 网络 qdisc | `net/sched/sch_api.c:133` `register_qdisc`，按名字懒加载 `:233`（`request_module`） | `Qdisc_ops` 加 `MODULE_ALIAS_NET_SCH`（`include/net/pkt_sched.h:98`） | `register_qdisc(` 出现在 34 个文件（本次 rg，含引擎自身） | 已读 |
| rtnetlink 设备种类 | `net/core/rtnetlink.c:597` `rtnl_link_register`，懒加载 `:4040`（`request_module`） | `rtnl_link_ops`（kind 加四件套） | 52 个对象（笔记计数，未复核） | 已读 |
| IPVS 调度器 | `net/netfilter/ipvs/ip_vs_sched.c:166` 的 `register_ip_vs_scheduler`，懒加载 `:125`（`request_module`） | `ip_vs_scheduler` | 14 个（笔记计数，未复核） | 已读 |
| KVM | `virt/kvm/kvm_main.c:4793` 按类型号；`virt/kvm/kvm_main.c:5977` 的 `kvm_io_bus_register_dev` 按地址区间，写时复制发布 | `kvm_device_ops`；`kvm_io_device_ops` | 笔记未给计数 | 已读 |
| crypto | `crypto/algapi.c:431` 注册，`:274` 占位，`:359` 验收；`crypto/api.c:58` 同名按优先级择优 | `crypto_alg` 加测试向量 | 笔记计数（testmgr 约 232 项），未复核 | 已读 |
| input | `drivers/input/input.c:2312` 设备侧、`:2452` 处理器侧，`:985` 绑定 | `input_handler` 的 `id_table` | 笔记计数，未复核 | 已读 |
| 链接段表 | `include/asm-generic/vmlinux.lds.h:214` 的 `BOUNDED_SECTION_PRE_LABEL`、`:338-339` 的 `OF_TABLE` | 声明处登记，链接器汇总 | 笔记称至少 10 张表，未复核 | 宏已读 |

### 最小真实示例
`drivers/reset/reset-tps380x.c`（共 126 行）里，由构形决定的只有下面两段，其余是硬件逻辑。第一段（`:109-113`，`tps380x_reset_dt_ids` 与 `MODULE_DEVICE_TABLE`）是匹配表加变体数据，第二段（`:115-122`，`tps380x_reset_driver` 与 `module_platform_driver`）是注册：
```c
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
- `drivers/reset/reset-tps380x.c:110` 一行就是一个键加变体数据（`.compatible`、`.data`），`:111` 哨兵，`:113` 的 `MODULE_DEVICE_TABLE` 把表导出给用户态按别名自动加载（`include/linux/module.h:255-257`）。
- `drivers/reset/reset-tps380x.c:77-79` probe 开头用 `device_get_match_data` 取变体数据，空则拒绝；`:81` 的 `devm_kzalloc` 私有状态分配、`:85` 的 `devm_gpiod_get` 资源获取都走自动回收版本；`:100` 的 `devm_reset_controller_register` 对外发布是 probe 的最后一个动作。
- `drivers/reset/reset-tps380x.c:116` 的 `.probe`、`:119` 的 `.of_match_table` 把入口函数和匹配表交给引擎；`:122` 一行 `module_platform_driver` 宏生成启动与退出，注册与注销成对。
- 整个文件没有一处自己查设备、自己 new 对象或写绑定失败的回滚。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 单据类型 / 渠道编码 / 消息码 | 键。取值由我们的代码定死的，落在枚举或常量上；从外部来、或要在运行中追加的（渠道编码），用字符串，在登记处校验 |
| 「某类型的处理方」 | 一个处理方定义对象，自带匹配表和处理函数，一个文件 |
| 某类型的参数（费率、限额、字段映射） | 匹配表里每个键带的不可变变体数据 |
| 「编码重复要报错」 | 注册表 build() 时的重复检查 |
| 「查不到编码怎么办」 | 未命中策略（报错或指定默认处理方），必须显式声明 |
| 「运营后台追加编码」 | 运行期追加键的入口，与静态键走同一个匹配函数 |
| 「新处理方上线前要先过验收」 | 可选的注册前验收钩子，通过才对外可见 |

### 落地草图
以下为示意，不是定稿 API：
```java
enum DocType { PURCHASE, RETURN, TRANSFER }

Handler<OrderCtx> purchase = Handler.<OrderCtx>builder("purchase")
    .key(DocType.PURCHASE, Variant.of(Limits.of(500_000, 2)))   // 键加不可变变体数据
    .key(DocType.TRANSFER, Variant.of(Limits.of(100_000, 1)))   // 相近类型共用同一份处理逻辑
    .handle(ctx -> {                                            // 扩展点函数：只做业务
        Limits lim = ctx.variant(Limits.class);                 // 一行取出变体数据
        return ctx.amount() > lim.max() ? Outcome.reject("over limit") : Outcome.accept();
    })
    .onRemove(ctx -> ctx.releaseHolds())                        // 可选：下线时清理
    .build();

Registry<DocType, OrderCtx> registry = Registry.<DocType, OrderCtx>builder()
    .onDuplicateKey(Duplicate.REJECT)                           // 重复键：拒绝
    .onMiss(Miss.FAIL)                                          // 未命中：报错
    .register(purchase)
    .register(returnHandler)
    .build();                                                   // 检查在这里抛出

Outcome out = registry.dispatch(DocType.PURCHASE, orderCtx);    // 匹配与调用都在引擎里
```
### 定义构建期应检查的规则
- 注册表 build()：键重复（R4）、键不属于声明的枚举（键是枚举时）、键的格式不合法（键是字符串时）、某个处理方一个键也没有、处理函数缺失、变体数据为空或可变（R12）、未命中策略未声明（R11）、每个枚举值是否都有处理方（可选的「全覆盖」开关）。
- 处理方 build()：名字为空或与已注册的同名、处理方引用了另一个处理方（R5，靠包结构或依赖检查）。
- 运行期：处理函数失败时引擎回收已做的步骤并返回失败；追加键时重复同样被拒。

### 典型场景
- **按单据类型分派**：采购、退货、调拨各一个处理方文件，各带审批层级和金额上限；新增「换货单」只新增一个文件加一行枚举。
- **按渠道编码对接**：每个渠道一个处理方，匹配表列出它负责的渠道编码和各渠道的签名方式、超时参数；后台追加一个同类渠道编码不用发版，所以这里的键是字符串，不是枚举。
- **按消息类型处理**：消息类型编码到处理方，未知类型走显式声明的「丢弃并告警」，而不是悄悄吞掉。

## 6. 与其它构形的关系
- **与 S03 可切换策略的区别（最容易混）**：S02 里是数据（匹配键）决定用哪个实现，各实现互不可替换，采购单处理方接不了退货单；键加不上去就是没有处理方。S03 里各实现满足同一份契约、可以互换，由名字、评分或配置来选，并且能在运行中切换，选择权在配置而不在输入数据。判别问句：同一份输入，是否存在两个合法的实现都能处理？有，用 S03；没有，输入的某个字段唯一决定处理方，用 S02。两者可以叠加：S02 先按键选出「定价方」，这个定价方内部的算法再用 S03 切换。
- **与 MyLuncher 责任链**：责任链回答「一个处理方内部按什么顺序做几步」，S02 回答「谁来做」。每个注册的处理方内部可以是一条责任链。
- **与 statemachine**：状态机描述单个对象的流转；S02 常用来按类型挑选「该用哪一台状态机定义」。
- **与 pipeliner**：数据流管道的每个节点类型可以用 S02 注册。
- **常一起用**：S01 接口表（每个处理方填同一组扩展点函数）、S09 作用域资源（入口函数失败自动回收）、S15 两段式生命周期（发布放最后）、S06 能力协商（各渠道能力不同时的降级）。
- **容易混淆的其它构形**：S04 认领链按顺序问「是不是你的」，没有键；S05 例外表和 S23 规则表的行只带标志位或动作，没有独立的实现；S24 操作定义表的键是对外接口，行里是处理函数加声明式属性，更偏接口清单。
- **和 S04 认领链的分界（2026-12-25 补）**：看「归不归我」这个判断写在谁那里。钥匙是数据（名字、类型、编码、请求里的一段），实现登记时把它声明出来，引擎拿请求里的值去查表：用本卡。每个实现自己写一段代码回答「这单归不归我」，引擎只能按次序挨个问：用 S04，哪怕多数实现的那段代码只是比一下类型。差别落在三件事上：本卡能在登记时查出两家抢同一个钥匙、能在启动时列出支持哪些钥匙、选谁和登记的先后无关；S04 这三样都做不到，两家都说「是我的」时只能靠次序定，所以次序必须是声明出来的。一个实现既声明了钥匙、又带一段判断的，按两段写：外层用本卡按钥匙筛，筛出来的几家之间用 S04。

## 7. 给 coding agent 的约束
### 选型判据
- 业务文档出现「按 X 分别处理」且各类别之间没有共同的算法契约，选 S02；如果文档说的是「同一件事有几种算法可选」，选 S03。
- 只有一个类别、且没有新增预期，不要建注册表。
### 生成代码时的硬规则（每条可写成检查）
1. 一个处理方一个文件，新增类别只新增文件和一个枚举值（键是字符串时，改的是登记处和「应支持的清单」），不修改任何已有处理方（检查：diff 里除新文件外只有枚举与注册点）。
2. 匹配表是不可变数据。键用什么类型，问一句：除了查表，别处代码认不认得这个键（按它分支、按它建字段）？
   - 认得，取值由自己的代码定死（动作、单据类型）：用枚举或常量，不出现魔法字符串。
   - 不认得，只拿它查表，值从订单、回调里带进来，或者要在后台追加（渠道编码）：用字符串。登记的入口校验格式和重复，启动时核对「应支持的清单」，查不到就报错；运行中追加的键走同一个登记入口。业务代码里仍然不许写死某个编码去比较。
3. 处理方之间不互相 import（检查：依赖分析）。
4. 业务代码里不出现 `if (type == X)` 或 `switch (type)` 去选处理方，选择只在注册表的 dispatch 里（检查：grep 枚举键出现的位置）。
5. 变体数据在处理函数里只读，且处理函数里不按具体类别分支。
6. 重复键、未命中策略、全覆盖开关必须在 build() 声明并检查。
7. 处理函数失败不得留下半成品：要么没有副作用，要么由引擎回收（S09）。
8. 每个 register 必须有对应的 unregister 路径（如果支持运行期增删）。
### 验收办法
- 重复注册同一个键，build() 或注册必须抛错。
- 对枚举全集（键是字符串时，对应支持清单）逐个 dispatch，每个键要么命中要么按声明的未命中策略处理。
- 对每个处理方注入失败，断言注册表和业务状态与调用前一致（对应内核的「入口、出口、再入口」自检，可在测试环境对每个处理方自动做一遍「处理、撤销、再处理」）。
- 新增一个处理方的提交，只触及它自己的文件，加上枚举（键是字符串时是登记处和应支持的清单）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **重名返回码并不统一**：`-EBUSY`（`drivers/base/driver.c:246`、`drivers/cpufreq/cpufreq.c:2532`）、`-EEXIST`（`net/sched/sch_api.c:136-141`、`net/core/rtnetlink.c:623`、`virt/kvm/kvm_main.c:4799`）、`-EINVAL`（`net/netfilter/ipvs/ip_vs_sched.c:204`）都有。z04 04.17 说「约 7 个子系统同一写法、重名返回 `-EEXIST`」只对网络一族成立。落地时统一一种。
- **md 的注册键是数字 ID 而不是名字**：`drivers/md/md.c:8986-8989` 用 `xa_insert` 按 `md_submodule_head.id` 注册，重复由 xarray 返回错误；z08 08.4 把它归为「按名字选」不准，按数字 ID 选的部分更接近 S02。
- **KVM 的 IO 总线不检查区间重叠或键重复**，只检查容量（`virt/kvm/kvm_main.c:5991` 的 `-ENOSPC`）；「重复即失败」只对设备 ops 表（`virt/kvm/kvm_main.c:4798`）成立，对区间总线不成立。
- 笔记里几处行号偏移，卡里已按源码改正：`MODULE_DEVICE_TABLE` 在 `include/linux/module.h:255-257`（笔记写 242-257，且宏文本是转述）；`BOUNDED_SECTION_PRE_LABEL` 在 `include/asm-generic/vmlinux.lds.h:214`（笔记写 230-243）；`rtnl_link_register` 的 `-EEXIST` 在 `net/core/rtnetlink.c:623`（笔记写 620-626）。
- 证据偏弱：双向晚绑定只在 input 里见到（z12 12.10）；标准项加私有项只在 devlink 同一子系统（z04 04.18）；带「笔记计数」的规模数字未复核；`DEBUG_TEST_DRIVER_REMOVE` 在 Kconfig 里标注为 UNSTABLE 且依赖 `DEBUG_KERNEL`，不能当作生产环境的保证；crypto 查找侧只认已验收实现这一点（api.c）本次没有逐行复核；没有找到检查匹配表哨兵、或 `of_match_table` 与 `MODULE_DEVICE_TABLE` 成对的机器检查。
- **独立核对（2026-12-14）**：引用共 102 条；改写为完整路径 11 条（含 driver.c 的 `-EBUSY` 引用原被解析成 USB 的同名文件、第 4 节示例说明里的裸行号原本挂在 `module.h` 之后、第 8 节 rtnetlink 的行号原本挂在 `vmlinux.lds.h` 之后）；行号修正 2 条（qdisc 重名返回 `-EEXIST` 的位置改为 `rc` 初值到 `goto out` 一段；Rust 哨兵字段改为 `sentinel` 字段与 `MaybeUninit::zeroed()` 两处）；说法按源码改写 2 条（R2 的 Rust `IdInfo` 约束实际由 `driver.rs` 里 `IdTable<Self::IdInfo>` 绑定，`device_id.rs` 的 `IdTable` 只是带类型参数的 trait；R9 的 USB 路径是同一调用点先后调 `usb_match_dynamic_id` 与 `usb_match_id`，不是「只有一个匹配函数」）；删除证据 0 条；补标识符 24 条；计数抽查 3 个（`module_platform_driver(` 在源码根下 `rg -n --glob '*.c'` 为 3781 行、3778 个文件，卡写 3761 与 3758，差 0.5%；`register_qdisc(` 在源码根下 `rg -l` 为 35 个文件，卡写 34，含引擎自身；`reset-tps380x.c` 共 126 行，一致）、修正 0 个。未能核实：R10 注册表查找侧是否只认已验收实现（`crypto/api.c`）、KVM IO 总线不查重叠的全部路径、USB、rtnetlink、IPVS、testmgr 的笔记计数。
- **2026-12-25 补了和 S04 的分界**（第 6 节）：起因是对照 Spring 四个项目时，带 `supports(...)` 这类方法的实现该归哪张卡反复拿不准，当时按「钥匙是登记时声明的数据，还是实现自己写的一段判断」来分。这一条是归类口径，没有新增内核证据；「本卡能查重、能列清单」对应的是 R 表里已有的规则。
