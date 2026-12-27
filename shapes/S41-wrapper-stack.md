# S41 同接口套层（Same-Interface Wrapper Stack）

> **一句话**：一层实现包着同一个接口的下一层：大多数调用原样往下传，只拦自己关心的那几个（加缓存、打点、鉴权、限速、演练）。每层自己决定要不要往里传；层的先后顺序只在一个地方定。
> **属于**：[X12 钩子](X12-hooks.md)｜**填补的空白**：—（和 S22 相邻，但这里每一层自己决定调不调下一层，不是由框架按裁决决定）｜**证据**：内核里 6 家「同一个接口可以叠多层」（块设备、网络设备、qdisc、中断域、i2c 复用器、clk），但没有一家六步全有，写法也不统一，所以内核证据是「复现够、写法不统一」，置信度 中；来历以 Kubernetes 为主
> **来源笔记**：2026-12-16 补勘，C11 堆叠委托（补勘笔记与 `candidates.md` 的 C11 小节）；Kubernetes 与 PostgreSQL 覆盖分析里归到 C11 的条目

<!-- figure:begin -->
<img src="figures/S41-wrapper-stack.svg" alt="S41 同接口套层" width="440">

**读图**：三层方框一层套一层，外层只看得见里面的一层。左边实心点是调用方，一条实线从外往里穿过各层，到最里面的实心点（真正干活的实现）。大多数调用原样穿过去；橙色那个点是中间那层自己拦下的调用（比如缓存命中），它不再往里传，直接答复（虚线回到左下的空心环）。
<!-- figure:end -->

## 1. 什么时候用

- 业务文档写「在仓储前面加一层缓存，读不到再查库，写了要让缓存失效」，而调用方不应该察觉有缓存。
- 写「调用支付渠道要打点、重试、限流」，三件事彼此独立，还要能按渠道分别开关。
- 写「演练模式：走完整个流程，但所有写操作只记录、不真正执行」。
- 写「每个请求先过鉴权，再过限速，再过审计日志，最后才到业务」，各层各管一件事。
- 写「给第三方客户端加一层统一的超时和错误转换，其余方法保持原样」。
- 写「某些方法要加权限检查，其余方法照旧」，并且这些检查想用同一套写法接到不同的服务上。

**不适用的情况，以及容易混淆的构形**

- 框架手里拿着一串钩子，挨个调用，按每个钩子返回的裁决决定往不往下走：用 **S22 钩子点与裁决栈**。区别在**谁决定往不往下走**：S22 的层只返回裁决，由框架决定；S41 的层自己调下一步，也可以不调、调几次。整串由谁保管不是判据：Servlet 和 Spring 的过滤器链整串都存在框架里，但每层自己调 `chain`，仍是 S41。
- 挨个通知，听的人不能拦：用 **S20 事件通知链**。
- 多个候选各自判断「这件事归不归我」，第一个认领的处理：用 **S04 认领链**。S04 是挑一个，不是层层包裹。
- 只是想给某个接口登记多个可替换的实现：用 **S01 接口表**。S41 的每一层本身就是这个接口的一个实现，两者常一起用。
- 对某几种特殊情况打补丁：用 **S05 例外表**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

下面六步是补勘时从内核各家归纳出来的。没有任何一家内核子系统六步全有（见第 8 节），所以这是「框架该做什么」的完整清单，不是哪一家的现状。

1. 上下层的关系在一个地方登记，层的顺序在这里定；其他地方不能自己偷偷挂一层。
2. 下层的限制和能力合并到上层，上层对外不能超出下层。
3. 没拦的操作默认原样转发，最好由框架代做，而不是每层手抄一遍。
4. 限制层数，防止套成环。
5. 下层变了或者没了，要通知上层。
6. 拆的时候按相反顺序：先拆最外层。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 被拦的操作 | 这一层自己处理的那几个方法 | 是 | 无缺省；至少一个，否则这层没有存在的理由 | 调用到达这一层时；这一层手里有「下一层」 |
| 层的登记项 | 名字、放在哪一层之上 | 是 | 无缺省 | 固定流程第 1 步，只在一个地方写 |
| 限制声明 | 这一层对外收窄了什么（比如只读、限速值） | 否 | 原样继承下层 | 固定流程第 2 步 |
| 下层变化的响应 | 下层不可用或被换掉时这一层做什么 | 否 | 引擎把变化原样上报给更外层 | 固定流程第 5 步 |

其余方法不用写：框架代做原样转发。

### 设计旋钮

- **转发由谁写**：框架代做（i2c 复用器的核心函数 `__i2c_mux_master_xfer`，`drivers/i2c/i2c-mux.c:39`，上层只写选通和释放；clk 靠标志 `CLK_SET_RATE_PARENT` 让框架往父级传，`drivers/clk/clk.c:1703`）；提供一族现成的转发函数，层按需挑着填（中断域的 `irq_chip_mask_parent`，`kernel/irq/chip.c:1332`）；每层全部手写（网络设备的 `vlan_netdev_ops`，`net/8021q/vlan_dev.c:1010`）。越靠前越不容易漏。
- **层数上限**：各家自己拍：网络设备 `MAX_NEST_DEV` 是 8（`include/linux/netdevice.h:99`），qdisc 的 `check_loop` 深度超过 7 就拒绝（`net/sched/sch_api.c:1445`），文件系统 `FILESYSTEM_MAX_STACK_DEPTH` 是 2（`include/linux/fs.h:299`）。常量互不相通。业务侧要选一个数，写在登记处。
- **谁在登记处定顺序**：一个函数登记并返回错误码（网络设备的 `netdev_upper_dev_link`，`net/core/dev.c:8944`）；创建时指定父级（i2c 的 `i2c_mux_add_adapter`，`drivers/i2c/i2c-mux.c:267`）。
- **拦下的操作怎么返回**：返回框架定义的结果码，不自造。dm 的 `DM_MAPIO_SUBMITTED` 一族（`include/linux/device-mapper.h:710`）；qdisc 的内层调用返回 `qdisc_enqueue` 的结果，上层拿 `NET_XMIT_SUCCESS` 比较（`net/sched/sch_tbf.c:259`）。
- **下层变了怎么告诉上层**：广播通知（网络设备）；沿父链上报计数（qdisc 的 `qdisc_tree_reduce_backlog`，`net/sched/sch_api.c:776`）；没有通道（块设备的 `blk_holder_ops`，`include/linux/blkdev.h:1738`，dm 打开下层时传的是 NULL，见 `drivers/md/dm.c:738` 的 `bdev_file_open_by_dev`）。
- **能不能多个下层**：一个上层背后有多个下层（镜像、选路）是另一回事，不归本卡，见第 8 节。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X12-hooks.md](../formal/X12-hooks.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 每一层往里传必须恰好一次 | 写扩展点的人要守 |
| 某层抛异常时，外层已做完的部分仍要执行收尾 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 上下层的关系只在一个入口登记，顺序在这里定 | 网络设备的 `netdev_upper_dev_link`（`net/core/dev.c:8944`）；i2c 复用器的 `i2c_mux_add_adapter`（`drivers/i2c/i2c-mux.c:267`） | 网络设备改关系要持统一的锁，`ASSERT_RTNL`（`net/core/dev.c:8880`）；i2c 仅约定 |
| R2 | 上层对外不能超出下层：下层不支持的能力，上层不能声明支持 | 块设备的 `blk_stack_limits`（`block/blk-settings.c:793`）逐个下层合并；网络设备的 `netdev_increment_features`（`net/core/dev.c:12778`）；i2c 的功能位直接取父的（`drivers/i2c/i2c-mux.c:127` 的 `functionality`） | 合并函数代做；网络设备要上层自己记得调，仅约定 |
| R3 | 没拦的操作由框架默认转发，层不手抄 | `irq_chip_mask_parent`（`kernel/irq/chip.c:1332`）一族；`__i2c_mux_master_xfer`（`drivers/i2c/i2c-mux.c:39`）；overlayfs 和 fuse 共用 `backing_file_read_iter`（`fs/backing-file.c:187`）。反例：vlan 手写整张 `vlan_netdev_ops` 表（`net/8021q/vlan_dev.c:1010`）；ecryptfs 自己 `iterate_dir`（`fs/ecryptfs/file.c:135`） | 仅约定；各家都没有检查「该转发的是否都转发了」 |
| R4 | 限制层数，不许自己叠自己，不许成环 | 网络设备返回 `-EBUSY`（`net/core/dev.c:8883`、`:8887`）和 `-EMLINK`（`net/core/dev.c:8890`）；qdisc 的 `check_loop`（`net/sched/sch_api.c:1421`）；文件系统在 `fs/overlayfs/super.c:1207` 对 `s_stack_depth` 自增后与上限比较 | 返回错误码；常量比较；i2c 只有 `WARN_ONCE`（`drivers/i2c/i2c-core-base.c:1246`）；块设备的 `__submit_bio_noacct` 把递归改成循环，没有上限（笔记，未复核） |
| R5 | 下层变了或没了，要有通道通知上层 | 网络设备发 `NETDEV_PRECHANGEUPPER`（`net/core/dev.c:8901`），vlan 在 `NETDEV_UNREGISTER` 里处理（`net/8021q/vlan.c:500`）；qdisc 用 `qdisc_tree_reduce_backlog` 沿父链上报（`net/sched/sch_api.c:776`） | 靠通知链和约定；块设备没有这条通道（`drivers/md/dm.c:738` 的 `bdev_file_open_by_dev` 传 NULL），文件系统靠上层持有下层，没读到显式通知 |
| R6 | 拆除按相反顺序，先拆外层 | i2c 的 `i2c_mux_del_adapters`（`drivers/i2c/i2c-mux.c:416`）；网络设备的 `netdev_upper_dev_unlink`（`net/core/dev.c:9027`） | 仅约定；网络设备按层级给锁分类，`spin_lock_nested`（`include/linux/netdevice.h:4906`） |
| R7 | 拦下的操作返回框架定义的结果码，不自造 | dm 的 `__map_bio`（`drivers/md/dm.c:1397`）对 `DM_MAPIO_*` 之外的值先打 `DMCRIT` 再 `BUG`（`drivers/md/dm.c:1449`）；qdisc 内层返回值拿 `NET_XMIT_SUCCESS` 比较（`net/sched/sch_tbf.c:259`） | dm 靠 `BUG`；其余靠类型和约定 |
| R8 | 每一层必须把接口的全部方法都转发或处理（含后加的可选方法） | 内核里没有对应物 | **迁移新增**。业务侧检查办法：Java 的接口实现由编译器保证，新增方法要么有默认转发要么编译不过；Go 用接口内嵌，没拦的方法自动落到内嵌的下一层；再用测试断言每层都实现了每个可选接口 |
| R9 | 层的顺序和层数在构建时检查，不在运行时发现 | 内核里的检查发生在登记那一刻（`netdev_upper_dev_link` 返回错误码），不是编译期 | **迁移新增**：业务定义里同名层重复、层数超限、层声明的前置层不存在，都在 `build()` 抛出 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S41-wrapper-stack.md](examples/S41-wrapper-stack.md)
<!-- example:end -->


内核里没有一家六步全有，补勘按「上下是同一个接口、可以多层叠」归出下面几家。网络设备走到五步，缺第 3 步：转发要每个上层手写。

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络设备（vlan、macvlan、bond） | `net/core/dev.c` 的 `netdev_upper_dev_link`（`net/core/dev.c:8944`） | 整张 `net_device_ops`，每个上层手写 | `grep -rln "netdev_upper_dev_link\|netdev_master_upper_dev_link" --include='*.c' drivers net` 笔记得 21 个文件，未复核 | `vlan_netdev_ops`（`net/8021q/vlan_dev.c:1010`）、`-EMLINK`（`net/core/dev.c:8890`） |
| qdisc 树 | `net/sched/sch_api.c` 的 `check_loop`（`net/sched/sch_api.c:1421`） | `enqueue` 与 `dequeue`，内层调用 `qdisc_enqueue` | 笔记：`qdisc_enqueue(` 在 `net/sched` 16 个文件，未复核 | `qdisc_enqueue`（`net/sched/sch_tbf.c:259`）、`qdisc_tree_reduce_backlog`（`net/sched/sch_api.c:776`） |
| 块设备（dm、md） | `block/blk-settings.c` 的 `blk_stack_limits`（`block/blk-settings.c:793`） | 每个 target 的 `map` 与返回码 | 笔记：`dm_get_device` 在 `drivers/md` 29 个文件，未复核 | `__map_bio`（`drivers/md/dm.c:1397`）、`dm_calculate_queue_limits`（`drivers/md/dm-table.c:1762`） |
| 中断域层级 | `kernel/irq/irqdomain.c` 的 `irq_domain_alloc_irqs_parent`（`kernel/irq/irqdomain.c:1933`） | 自己的 `irq_chip`，不拦的项填转发函数 | 笔记：`irq_chip_*_parent` 82 个文件，未复核 | `irq_chip_mask_parent`（`kernel/irq/chip.c:1332`） |
| i2c 复用器 | `drivers/i2c/i2c-mux.c`（`__i2c_mux_master_xfer`，`:39`） | 只写选通与释放 | 笔记：`i2c_mux_add_adapter` 在 `drivers` 26 个文件，未复核 | `drivers/i2c/i2c-mux.c:267` |
| clk 父子 | `drivers/clk/clk.c` | 自己的分频；是否往父传由标志决定 | 笔记：标志在 `drivers/clk` 435 个文件，未复核 | `CLK_SET_RATE_PARENT`（`drivers/clk/clk.c:1703`） |
| 文件系统（半家，上限 2 层） | `fs/backing-file.c`（`backing_file_read_iter`，`:187`） | 整张 `file_operations`；overlayfs 与 fuse 共用转发族，ecryptfs 手写 | 层数上限 `FILESYSTEM_MAX_STACK_DEPTH`（`include/linux/fs.h:299`） | `s_stack_depth`（`fs/overlayfs/super.c:1207`）、`iterate_dir`（`fs/ecryptfs/file.c:135`） |

**怎么数独立子系统**：补勘笔记把网络设备和 qdisc 分开数，共 6 家。按本仓库「同一代码库只算一家」的口径，网络设备和 qdisc 同属网络，合起来是 5 家，外加文件系统半家。两种数法都够 3 家。

**这张卡的来历以 Kubernetes 为主**：覆盖分析里归到这一类的有 12 条（覆盖分析 K5-08、K2-55、K3-06、K2-06、K2-29、K5-31、K7-25、K4-30、K10-08、K10-24、K1-28，以及 K2-01 的请求处理链），PostgreSQL 有 1 条（覆盖分析 PG1-24，基础备份的输出接收器链）。它们都是「实现同一个接口、持有下一个实现」的写法，Go 里用接口内嵌，只写要拦的方法。

### 最小真实示例

`irq_chip_mask_parent`（`kernel/irq/chip.c:1332`）：中断控制器的向父级转发，不拦的操作就是这几行；拦的操作才需要自己写函数。

```c
void irq_chip_mask_parent(struct irq_data *data)
{
	data = data->parent_data;
	data->chip->irq_mask(data);
}
```

由构形决定的：「下一层」是 `data->parent_data`；转发就是换成下一层再调同一个操作。这一族现成的函数让每层不必手抄，但是否把全部操作都填上，没有任何检查。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「在仓储前面加一层缓存」「给渠道客户端加打点、重试、限流」 | 每层一个类，实现同一个接口，只覆盖要拦的方法；其余方法由转发基类代做 |
| 「先鉴权，再限速，最后才到业务」 | 层的顺序，只在一个 `build()` 里写，由外到内 |
| 「演练模式：只记录不执行」 | 一层演练层：写方法只记录，读方法转发 |
| 「缓存层只缓存读」 | 这一层声明的被拦操作清单 |
| 「最多套几层」 | 定义里的层数上限常量 |
| Spring 的 AOP 环绕拦截、Servlet `Filter`、`WebFilter`，MyBatis 的插件链 | 业界里的同一种做法：每层拿着「下一步」，自己决定调不调。整串可以由框架保管。`HandlerInterceptor.preHandle()` 不算：它只返回放不放行，由框架决定往下走，是 S22 |

### 落地草图

示意，不是定稿 API。转发基类 `ForwardingGateway` 把每个方法原样交给下一层；业务层继承它，只覆盖要拦的方法。

```java
class MeteredGateway extends ForwardingGateway {            // 打点层，只拦 charge
    MeteredGateway(PayGateway next) { super(next); }
    @Override public Receipt charge(Order o) { return timed("charge", () -> next().charge(o)); }
}
PayGateway gateway = WrapperStack.<PayGateway>builder("支付渠道")
    .base(new ChannelAGateway())                                  // 最里面一层
    .layer("限流", next -> new RateLimitedGateway(next, 200))      // 先登记的在里面
    .layer("重试", next -> new RetryingGateway(next, 3))
    .layer("打点", MeteredGateway::new)                            // 最后登记的在最外面
    .maxDepth(5)                                                   // 层数上限
    .onLowerChange((layer, change) -> layer.refresh())             // 下层变了怎么办，缺省原样上报
    .build();                                                      // 重名、超限、缺 base 在此抛异常
gateway.charge(order);                                             // 调用方只认 PayGateway
```

### 定义构建期应检查的规则

- 层的名字不重复；层数不超过 `maxDepth`；必须有 `base`（R1、R4、R9）。
- 每一层的类型必须继承转发基类，不允许直接实现接口而漏掉方法（R3、R8）。
- 每层声明了自己拦哪些方法，空清单抛异常（R8）。
- 对外暴露的能力不得多于最里层（例如最里层是只读，外层不能提供写）（R2）。
- 只有 `build()` 能组装层；其他地方拿到的接口是已经套好的整体，不能再塞一层（R1）。

### 典型场景

- 仓储接口套缓存层：读先看缓存，未命中才转发，写转发后让缓存失效；其余方法原样往下。
- 支付渠道客户端套三层：限流在里，重试居中，打点在外；调用方不知道有三层，换渠道只换最里层。
- 演练模式：整条处理链上，每个会改外部状态的接口套一层「只记录」，同一份业务代码可以演练也可以真跑。

## 6. 与其它构形的关系

- **S22 钩子点与裁决栈（最易混淆）**：S22 是框架拿着一串钩子，挨个调，按每个钩子返回的裁决决定往不往下走，钩子本身不能调下一个。S41 的每层手里有「下一步」（下一层对象，或框架给的 `chain`），往不往里传由这一层自己调，也可以传两次（重试）或者不传（缓存命中）。判别办法：这一层能不能自己决定「调几次下一层」。能，是 S41；只能返回放行或拒绝让框架决定，是 S22。内核里 qdisc 的 `qdisc_enqueue`（`net/sched/sch_tbf.c:259`）是 S41，层自己调内层；netfilter 的钩子是 S22。Kubernetes 的请求处理链（覆盖分析 K2-01）也是 S41：每个 `http.Handler` 自己决定调不调下一个。
- **S01 接口表**：S01 登记一个接口的多个实现并按条件挑一个。S41 的每一层本身就是这个接口的一个实现，两者常一起用：S01 挑最里层的渠道，S41 在外面套层。
- **S04 认领链**：S04 挨个问「归不归你」，第一个认领的处理，其余不参与；S41 是层层包裹，每层都参与。
- **S05 例外表**：S05 是对少数特殊情况的补丁；S41 的被拦操作是整个接口的一部分，每次调用都经过。
- **S20 事件通知链**：S20 挨个通知，听的人不能拦；S41 的每一层能拦，也能改结果。
- **S25 约束聚合**：套层时「下层的限制并到上层」（R2）与 S25 的合并思路相近，但 S25 合并的是同级的多方请求，S41 合并的是上下层。

## 7. 给 coding agent 的约束

**选型判据**：同一个接口，需要在不改调用方和被包装方的前提下，加一件横切的事（缓存、打点、鉴权、限速、演练）；这件事只涉及接口里的少数几个方法；并且这一层要自己决定调不调、调几次下一层。

**硬规则**

1. 每一层只覆盖自己要拦的方法，其余方法必须来自转发基类，禁止手抄转发。检查：层类里出现的方法必须都在它声明的被拦清单里。
2. 层的组装只能出现在一个 `build()` 里，顺序在这里定；禁止在其他地方包一层。检查：搜索层类的构造器，只允许 builder 调用。
3. 每次新增接口方法，转发基类要同步加默认转发；每个层类必须有一条测试断言它实现了全部可选接口（R8）。
4. 定义必须声明层数上限；同名层、超限、缺最里层在 `build()` 抛异常（R4、R9）。
5. 外层暴露的能力不得多于最里层（R2）。
6. 下层不可用时，层要么响应，要么原样上报，不得吞掉（R5）。
7. 拆除按相反顺序：先关外层，再关内层（R6）。
8. 拦下的操作返回接口约定的结果类型，不自造结果值（R7）。

**验收办法**

- 在最里层放一个记录调用的假实现，对每个接口方法各调一次，断言没拦的方法都原样到达，参数和返回值不变。
- 给接口加一个新方法，断言所有层要么编译不过，要么自动转发。
- 把层数配成上限加一，断言 `build()` 抛异常；重复登记同名层，同样抛异常。
- 让最里层抛异常，断言每一层都能看到，且外层不吞掉。
- 关闭整个栈，断言关闭顺序是由外到内。
- 打乱层的顺序，断言行为改变正如定义所写（例如限流在重试外面还是里面，计数不同）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **内核证据的真实状态（补勘结论，如实写）**：
  - 没有任何一家六步全有。网络设备走到五步，缺第 3 步：转发要每个上层手写（vlan 的 `vlan_netdev_ops` 一张表，`net/8021q/vlan_dev.c:1010`）。加密模板也有五步，但只能叠一层，不计入。中断域、i2c 复用器、qdisc、clk 四步上下，块设备、文件系统三步左右。这些是补勘笔记的逐家判断，本卡只回源核对了第 3 节与第 4 节引的那些行。
  - 「同一个接口可以叠多层」的有 6 家：块设备、网络设备、qdisc、中断域、i2c 复用器、clk。文件系统只算半家，层数上限只有 2。
  - 各家的叠层规则互不相通：层数上限 8、7、2 各拍各的（`MAX_NEST_DEV` 在 `include/linux/netdevice.h:99`；qdisc 的 `depth` 在 `net/sched/sch_api.c:1445`；`FILESYSTEM_MAX_STACK_DEPTH` 在 `include/linux/fs.h:299`）；防环有的返回 `-EBUSY`，有的返回 `-ELOOP`，转发有 4 种写法（框架代做、转发函数族、标志、全部手写）。
  - **没有一家检查「上层是否把全部扩展点都转发了」**。所以 R8 标「迁移新增」，业务侧靠编译器、接口内嵌和测试来补。
  - 结论：内核证据是「复现够、写法不统一」，置信度 中。来历以 Kubernetes 为主，内核的作用是说明这种写法在系统软件里到处都有，但没有一家把它做成统一的框架。
- **共同流程的六步是写卡前根据补勘笔记归纳的**。回源看了各家以后，第 3 步（默认转发）在内核里的实际情形是四种写法并存，不是一个「框架代做」的统一步骤；第 5 步（通知）只有网络设备和 qdisc 有明确通道。六步作为业务侧清单仍然成立，但不能说内核「就是这样做」的。
- **不归本卡的相近做法**：一个上层背后有多个下层的（dm 和 md 的镜像与条带、nvme 多路径、网络设备的 bond）是「选路或拆分」，关键在多个下层的管理，本卡只管一层包一层。tls 与 bpf 的「改写操作表」（`tls_build_proto`）、debugfs 的转发宏、mtd 分区、drm bridge 链、xfrm 子链、gpio-aggregator 都是固定一层或平级链，不是可叠的委托，补勘笔记里逐条列过，本卡未重读。
- 块设备防止「叠自己」靠什么、各家下层消失时上层怎么办、clk 与 regulator 的层数上限、拆除顺序，补勘笔记里写了「没读到」，本卡不补。
- 业务侧 `WrapperStack` 是示意，未编译。
- 第 4 节的规模数字都是补勘笔记里的计数，没有重新跑 `rg`，已逐个标明。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
