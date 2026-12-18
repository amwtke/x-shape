# X08 状态机：对象在有限个状态之间按规定的路线流转

<!-- gen:head:begin -->
<img src="figures/X08-state-machine.svg" alt="X08 状态机：对象在有限个状态之间按规定的路线流转" width="620">

> **回答的问题**：一个业务对象有明确的几个状态：什么状态下允许什么操作？谁能把它推到下一个状态？
> **变体**：[P02 状态机](examples/P02-statemachine.md)
> **对应的设计模式**：状态（直接）
> **也叫**：有限状态机（FSM）、工作流引擎（BPMN）、审批流
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把状态、事件、允许的转移、转移的条件和动作声明成一张图，交给框架执行。图上没有的走法一律被拒绝，业务代码里不再到处写「如果当前状态是……」。

**生活里的例子**

- 快递：已揽收→运输中→派送中→已签收。
- 红绿灯。
- 请假单：提交→主管审批→人事备案，驳回就退给申请人。

**业务里的例子**

- 审批流。
- 订单、支付单、退款单的状态。
- 工单流转。
- 合同和账户的生命周期。

**业务文档里出现这些说法，就该想到它**：「状态」「流转」「审批」「驳回」「只有……状态才能」「生命周期」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X08-state-machine.md](../formal/X08-state-machine.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形先来自作者自己的仓库 statemachine：一个把审批流程图声明成状态、事件和转移，交给引擎执行的小框架。有了它之后，才回到 Linux 内核里找对应物，结果是内核里状态机很多，但几乎没有状态机引擎，常见写法是一个状态变量加一个修改它的函数。所以下表里的内核行只是同类做法的对照，不是这个变体的来源。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 作者的仓库 statemachine | 采购、请假这类审批流程，要保证只走图上画过的路，写错的定义在构建时就报错 | P02 状态机 |
| USB Type-C 的 TCPM（端口协商），`drivers/usb/typec/tcpm/tcpm.c:1411` | 步骤多、分支多，约 138 个状态，几乎所有转移都从 `tcpm_set_state` 一处进出 | P02 状态机（对照） |
| SCSI 设备（内核里的存储设备层），`drivers/scsi/scsi_lib.c:2509` | 设备状态只许按白名单改，不在白名单就拒绝 | P02 状态机（对照） |
| USB 设备，`drivers/usb/core/hub.c:2194` | 设备插上、枚举、拔掉，状态集中在一个函数里改，到了终态就不再变 | P02 状态机（对照） |
| conntrack 的 TCP（连接跟踪，内核防火墙用来记录每条连接走到哪一步），`net/netfilter/nf_conntrack_proto_tcp.c:134` | 根据收到的包判断连接下一步该到哪个状态，非法的包要标出来 | P02 状态机（对照） |

这个变体没有规格卡，内核一侧的依据是普查：`existing-shapes-in-kernel.md` 第 2 章查了 14 个内核状态机，多数是枚举加 `switch` 或一张白名单，只有 conntrack 的 TCP 是一张真正的转移表，连它也没有构建期检查，所以这里不说「内核里反复出现状态机引擎」。更早的源头是协议状态机：TCP 的连接状态在 1981 年的 RFC 793 里就已定义，见 [compare/linux-and-industry.md](compare/linux-and-industry.md)。逐个内核实例的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「只有处于某某状态才能做某某」「做完某步就变成某某状态」，或者附了一张带分支的流程图，就该想到它。下面每个场景用的都是 P02。

- **订单状态流转（P02）**。需求写「已发货的订单不能再改收货地址，已签收七天内才能申请售后」。不用它时，每个接口开头都有一串 `if (status == ...)`，加一个状态要翻遍所有接口。用了之后，框架定下「当前状态加事件只能去唯一的下一个状态」，业务只写状态枚举、事件枚举和每条边。以后加一个「部分发货」状态，改转移表，漏掉的走法在构建时报错。

- **退款单的流转（P02）**。需求写「退款申请先审核，通过后打款，打款失败可以重试，已到账的不能再改」。不用它时，打款回调、人工审核、定时补偿各自改状态字段，同一张单偶尔被两路同时改成矛盾的状态。用了之后，所有改状态都走 `fire`，图上没有的走法抛 `NoTransitionException`，终态上不许挂出边，业务只写条件和动作。以后加「部分退款」，多画几条边。

- **风控审核申请（P02）**。需求写「申请额度先机审，金额超过阈值转人工，人工可以驳回，申请人审核期间可以撤回」。不用它时，金额分流和驳回藏在 service 里的嵌套判断，评审时看不出有哪些走法。用了之后，分流写成一个活动加两条条件互补的边，撤回和驳回一眼可见。以后调整金额门槛，只改常量。

- **会员账户的生命周期（P02）**。需求写「账户冻结后不能下单，可以解冻，注销后不可恢复」。不用它时，「是否冻结」「是否注销」是几个布尔字段，组合出本不该存在的状态，比如既冻结又已注销。用了之后，状态是一个枚举，注销是终态，没有出边，业务只写每条边上的条件，例如「欠款为零才能注销」。以后加「休眠」状态，加一个枚举值和几条边。

- **优惠券的使用状态（P02）**。需求写「券领取后才能使用，使用后不能再用，过期的不能使用也不能退回」。不用它时，核销、过期、退回三处代码各判一遍状态，漏判就出现一张券用两次。用了之后，核销是「已领取」上的一个事件，过期由定时任务发事件，终态拒绝一切后续事件。以后加「已转赠」，只加边。

- **发布单的流转（P02）**。需求写「发布单先审批，灰度没问题才能全量，出问题可以回滚」。不用它时，发布平台里每种动作按钮各有一套状态判断，按钮该不该亮靠前端猜。用了之后，当前状态下允许哪些事件就是转移表里的查询结果，页面和接口共用同一张表。以后加一个「预发验证」环节，改转移表即可。

- **设备的在线状态（P02）**。需求写「设备激活后才能下发指令，离线时指令排队，报废后不再接收任何消息」。不用它时，消息处理函数里先判一堆设备状态，每加一种消息就要再判一遍。用了之后，消息进来先作为事件交给状态机，不允许的直接拒绝，业务只写动作，例如「上线时下发排队的指令」。以后加一种设备状态，只加枚举值和边。

- **客户工单的流转（P02）**。需求写「工单由一线受理，需要时转专家，客户确认解决后才能关闭，关闭后可以重开一次」。不用它时，转派、关闭、重开各写一份状态判断，「重开一次」这类条件散在三个类里。用了之后，每条边带条件和动作，「重开一次」写成一个 guard；框架本身不保存当前状态，由业务存进自己的工单表（Spring 的 Statemachine 也是把流程声明成一张图）。以后加一个「待客户补充材料」状态，在图上加边，其余不动。

**不适合的场景**

- 每次都走同一条直线，没有分支也没有回头路：用 X05 步骤链，不必画状态图。
- 所有对象都要经历的固定四步（建好、发布、摘牌、释放）：这是 X10 发布与下线，状态机留给业务自己的状态。
- 状态只有两个、没有分支的开关，例如启用与停用：一个布尔字段加一处判断就够，用状态机反而多出两个枚举和一张表。
- 需要「三天没处理就自动催办」这类超时：状态机本身不内建，要用定时任务去触发事件。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：TCP 连接状态、USB Type-C 的 TCPM、SCSI 设备状态。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | Statemachine：`withExternal().source().target().event()` | 状态、事件、转移、条件、动作都声明成一张图交给框架执行。 | P02 |
| [Kafka](compare/kafka.md) | `KafkaStreams.State` 的 `isValidTransition()` | 每个状态在枚举里写明能转到哪些状态，不合法的转移会被拒绝。 | P02 |
| [Node.js 生态](compare/nodejs.md) | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | P02 |
| [Node.js 生态](compare/nodejs.md) | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | P02 |
| [MySQL](compare/mysql.md) | XA 状态 `ACTIVE`、`IDLE`、`PREPARED`、`ER_XAER_RMFAIL` | 状态有固定的推进路线，在不允许的状态下发命令会返回 XAER_RMFAIL。 | P02 |
| [Elasticsearch](compare/elasticsearch.md) | `ShardRoutingState`（`UNASSIGNED`、`INITIALIZING`、`STARTED`、`RELOCATING`） | 分片状态是集群状态的一部分，源码注释写明每个状态能转到哪些状态。 | P02 |

<details>
<summary>全部 18 处对照：Spring 2、Spring Boot 1、Redis 1、Kafka 4、MySQL 1、Node.js 2、Python 2、Spark 2、Elasticsearch 3（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | Statemachine：`withExternal().source().target().event()` | 状态、事件、转移、条件、动作都声明成一张图交给框架执行。 | P02 |
| [Spring](compare/spring.md) | Spring Batch：`BatchStatus`、`upgradeTo()` | 部分对应：作业状态是固定枚举，只能按顺序向上升级，`ABANDONED` 的不能重启；没有用户声明的转移图。 | P02 |
| [Spring Boot](compare/spring-boot.md) | `LivenessState`、`ReadinessState`、`AvailabilityChangeEvent` | 部分对应：可用性是显式的枚举状态，靠事件切换；但没有转移图，任何状态都能被直接发布。 | P02 |
| [Redis](compare/redis.md) | `REPL_STATE_NONE` 到 `REPL_STATE_CONNECTED`（`server.repl_state`） | 部分对应：副本复制过程有一组显式状态，转移写在 `syncWithMaster()` 里，没有集中的转移图。 | P02 |
| [Kafka](compare/kafka.md) | `KafkaStreams.State` 的 `isValidTransition()` | 每个状态在枚举里写明能转到哪些状态，不合法的转移会被拒绝。 | P02 |
| [Kafka](compare/kafka.md) | `ClassicGroupState`：Empty、PreparingRebalance、CompletingRebalance、Stable、Dead | 每个状态注明合法的前一状态，以及在该状态下怎样回应加入、同步、心跳、离开请求。 | P02 |
| [Kafka](compare/kafka.md) | `ConsumerGroupState`：Empty、Assigning、Reconciling、Stable、Dead | 新消费者组协议的状态集合与旧协议不同，同样是协调器按状态流转。 | P02 |
| [Kafka](compare/kafka.md) | 事务协调器的 `TransactionState` | 每个状态登记合法的前置状态集合，协调器只允许表里写明的转移。 | P02 |
| [MySQL](compare/mysql.md) | XA 状态 `ACTIVE`、`IDLE`、`PREPARED`、`ER_XAER_RMFAIL` | 状态有固定的推进路线，在不允许的状态下发命令会返回 XAER_RMFAIL。 | P02 |
| [Node.js 生态](compare/nodejs.md) | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | P02 |
| [Node.js 生态](compare/nodejs.md) | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | P02 |
| [Python 生态](compare/python.md) | 标准库 `asyncio.Future` | 部分对应：状态只有未完成、已完成（结果或异常）、已取消，已完成后再 `set_result()` 抛 `InvalidStateError`。 | P02 |
| [Python 生态](compare/python.md) | `transitions` 的 `Machine`；django-fsm-2 的 `django_fsm.transition` | 状态和允许的转移声明出来，图上没有的走法被拒绝，抛 `MachineError` 或 `TransitionNotAllowed`。 | P02 |
| [Spark](compare/spark.md) | `SparkAppHandle.State`、`isFinal()` | 应用状态是显式枚举，FINISHED、FAILED、KILLED、LOST 标为终态，其余不是。 | P02 |
| [Spark](compare/spark.md) | `TaskState`、`isFinished()` | 任务状态集合（LAUNCHING、RUNNING 等）和哪些算结束，都写在这一处。 | P02 |
| [Elasticsearch](compare/elasticsearch.md) | `ShardRoutingState`（`UNASSIGNED`、`INITIALIZING`、`STARTED`、`RELOCATING`） | 分片状态是集群状态的一部分，源码注释写明每个状态能转到哪些状态。 | P02 |
| [Elasticsearch](compare/elasticsearch.md) | `Lifecycle.State`（`INITIALIZED`、`STARTED`、`STOPPED`、`CLOSED`）、`canMoveToStarted()` | 组件生命周期只许 INITIALIZED→STARTED→STOPPED→CLOSED，非法转移会抛异常。 | P02 |
| [Elasticsearch](compare/elasticsearch.md) | ILM 的 phase、action、step | 部分对应：索引按阶段里的动作和步骤逐步前进，阶段定义缓存在索引元数据里。 | P02 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 转移表一经构建就不可变：每个（状态，事件）只对应唯一的一个目标状态，运行中没有人能偷偷加一条边。
- 一次转移的顺序固定：先查表，再判条件，条件通过才依次执行动作，最后通知监听者，返回新状态。条件不满足时状态不变，抛出明确的异常。
- 图上没有的走法一律拒绝。调用方发一个当前状态下不该出现的事件，不会被悄悄吞掉。
- 构建时整体检查定义：起点和终点、有没有状态走不到、终态有没有出边、同一个（状态，事件）有没有声明两次。所有问题汇总成一条错误一次抛出。
- 状态上可以挂一个「活动」，活动读业务数据后替业务自动发下一个事件，由框架循环推进，直到该等人了才停下。循环有步数上限，防止图画成了死循环。
- 框架本身不保存「当前状态」，调用方把当前状态和 Context 交进来，拿回新状态。状态存在哪张表里由业务自己决定。

### 你写什么

- 两个枚举：状态枚举和事件枚举，业务名字都落在这里，比如 `DRAFT`、`SUBMIT`。每个枚举十行以内。
- 转移表里的几行：「从哪个状态，收到哪个事件，去哪个状态」，一条边一行。同一个事件要从多个状态出发时，用一行声明多个来源。
- 条件（guard）：某条边在什么业务条件下才允许走，例如「请假天数大于零」。一个返回布尔值的回调，写在这条边的后面。
- 动作（action）：转移成功时顺带做的事，例如「清掉会签签字」。一个回调，同样挂在这条边上。
- 活动：需要按数据自动分流的状态，写一个回调，返回要发的事件，或者返回「等人」。按金额、天数分叉的逻辑就写在这里。
- 一个 Context 类：把业务单号、金额、天数这些数据放进去，让条件、动作、活动从里面取。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 同一个（状态，事件）声明了两次，或者指向了两个不同的目标 | `启动时校验` | 内核里也只靠约定：就算有转移表，也没有唯一性检查，`tcp_conntracks` 这张三维表的表项是否填全无人核对，见 `net/netfilter/nf_conntrack_proto_tcp.c:134` |
| 收到当前状态下图上没有的事件 | `运行时检查` | `scsi_device_set_state` 在白名单之外跳到 `illegal`，返回 `-EINVAL`，见 `drivers/scsi/scsi_lib.c:2617` |
| 业务条件不满足，转移被拒绝 | `运行时检查` | `nvme_change_ctrl_state` 只返回 `bool`，调用方自己决定怎么处理，如 `nvme_reset_ctrl` 返回 `-EBUSY`，见 `drivers/nvme/host/core.c:217` |
| 对象已经到了终态，还有人想改它 | `运行时检查` | 内核对 `USB_STATE_NOTATTACHED` 这个终态只是忽略后续转移，见 `drivers/usb/core/hub.c:2201` |
| 同一状态的几条出边，条件互相不互补，或者金额门槛写错 | `只能靠评审` | 内核里也只靠约定：`tcpm_set_state` 的调用散在整个文件里，状态能去哪些地方只能读代码，见 `drivers/usb/typec/tcpm/tcpm.c:1411` |
| 新增了一个状态，处理的地方漏掉了它 | `只能靠评审` | `_phy_state_machine` 里的 `switch` 没有 `default`，漏了也没有告警，见 `drivers/net/phy/phy.c:1515` |

表里「谁来拦」是编译器、启动时校验、运行时检查的行，落地成业务框架时应当做成 `build()` 时的检查或者测试；标「只能靠评审」的两行，最好至少补一个把每条出边走一遍的单元测试。

## 变体：怎么选

<!-- gen:variants:begin -->
| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/P02-statemachine.svg" alt="P02 状态机" width="120"> | **P02 状态机** | 状态与转移都能事先画成图的，用它。 | 业务对象有有限个状态。状态之间能怎么走、由什么事件触发、要满足什么条件，全部声明成一张图，框架拒绝图上没有的走法。 | [源码走读](examples/P02-statemachine.md) |
<!-- gen:variants:end -->

## Linux 内核里

内核里到处都是状态机，但几乎没有「状态机引擎」，常见的写法是一个状态变量加一个修改它的函数。`existing-shapes-in-kernel.md` 第 2 章普查了 14 个实例，结论是：多数是枚举加 `switch`，或者函数里的一张白名单；只有 conntrack 的 TCP 是一张真正的转移表，而且连它也没有构建期检查。非法转移是拒绝、忽略还是只记日志，各处强弱不一，作者的 statemachine 在这一点上比内核严格。下表挑其中八个。

| 内核里的状态机 | 内核里的哪一块 | 状态和转移怎么写 | 非法转移怎么处理 |
|---|---|---|---|
| USB Type-C 的 TCPM | 端口协商，约 138 个状态 | `tcpm_set_state` 是几乎唯一的改状态入口，可带延时，见 `drivers/usb/typec/tcpm/tcpm.c:1411` | 未知状态只 `WARN`，没有合法性表；状态能去哪里散在大量调用里 |
| 网络 PHY | 网卡物理层 | `enum phy_state` 共 8 个值，见 `include/linux/phy.h:506`，由延时工作驱动 | `_phy_state_machine` 的 `switch` 没有 `default`，出错进 ERROR 状态，见 `drivers/net/phy/phy.c:1515` |
| SCSI 设备 | 存储设备状态 | `scsi_device_set_state` 外层按新状态、内层按旧状态做白名单，见 `drivers/scsi/scsi_lib.c:2509` | 不在白名单就返回 `-EINVAL`，日志受日志级别控制 |
| NVMe 控制器 | 存储控制器状态 | `nvme_change_ctrl_state` 同样是双层 `switch`，见 `drivers/nvme/host/core.c:557` | 返回 `bool`，不记日志，由调用方自己处置 |
| USB 设备 | 设备枚举与断开 | `usb_set_device_state` 集中改状态，见 `drivers/usb/core/hub.c:2194` | 终态 `NOTATTACHED` 之后的转移一律被忽略 |
| 网络设备注册 | 网卡注册与注销 | 各阶段函数直接写 `reg_state`，见 `net/core/dev.c:11340` | 部分转移点上 `BUG_ON` |
| conntrack 的 TCP | 连接跟踪（旁观者） | 三维转移表 `tcp_conntracks`，见 `net/netfilter/nf_conntrack_proto_tcp.c:134` | 表项 `sIV` 表示非法，`sIG` 表示忽略 |
| 套接字的 TCP | 协议栈本体 | 收包时 `switch (sk->sk_state)`，见 `net/ipv4/tcp_input.c:7179`，`tcp_set_state` 只做记账 | 不是表驱动，只有「关闭」这一条迁移有表 |

最后两行是同一个协议的两种写法：旁观的 conntrack 用表，协议栈本体用 `switch`，所以「TCP 状态机是表驱动」这个说法对内核并不成立。作者仓库里对应的做法写在 `statemachine/…/StateMachineBuilder.java:186-238` 的 `build()` 里：唯一性、终态、可达性一次汇总报错，内核没有对应物。statemachine 的代码走读见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 状态 State | 直接 | 同一个对象在不同状态下行为不同。这里更进一步，把转移关系也声明出来交给框架检查。 | [Spring](compare/spring.md)：Statemachine：`withExternal().source().target().event()`<br>[Node.js](compare/nodejs.md)：XState `createMachine()`<br>[Kafka](compare/kafka.md)：`KafkaStreams.State` 的 `isValidTransition()` |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链：每次都走同一条直线，用步骤链；有分支、有回头路、靠外部事件推进，用状态机。
- 和 X10 发布与下线：X10 是所有对象通用的固定四步（建好、发布、摘牌、释放）；业务自己的状态用 X08。
<!-- gen:confuse:end -->

## 最小示意

场景是请假审批：草稿提交后由主管审批；主管同意时，请假不超过 3 天直接通过，否则转人事备案；主管和人事都可以驳回，申请人在审批期间可以撤回。以下按仓库现有 API 写的示意。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum LeavePhase implements PhaseEnum {
    DRAFT, SUPERVISOR_REVIEW, DAYS_ROUTING, HR_FILING, APPROVED, REJECTED }
enum LeaveEvent implements EventEnum {
    SUBMIT, APPROVE, REJECT, WITHDRAW, ROUTE_SHORT, ROUTE_LONG }   // 后两个由活动自动发出

record LeaveCtx(String leaveId, int days) {}   // 请假单数据放在 Context 里
static final int SHORT_LEAVE_DAYS = 3;

StateMachine<LeavePhase, LeaveEvent, LeaveCtx> leave =
    StateMachineBuilder.<LeavePhase, LeaveEvent, LeaveCtx>create("leave-approval")
        .name("请假审批")
        .initState(DRAFT)
        .terminalState(APPROVED, REJECTED)
        .transition(DRAFT, SUBMIT, SUPERVISOR_REVIEW, ctx -> ctx.context().days() > 0)
        .transition(SUPERVISOR_REVIEW, APPROVE, DAYS_ROUTING)
        // 主管同意后按天数分流：活动发事件，两条出边带互补的条件
        .activity(DAYS_ROUTING, ctx -> ActivityResult.fire(
            ctx.context().days() <= SHORT_LEAVE_DAYS ? ROUTE_SHORT : ROUTE_LONG))
        .transition(DAYS_ROUTING, ROUTE_SHORT, APPROVED,
            ctx -> ctx.context().days() <= SHORT_LEAVE_DAYS)
        .transition(DAYS_ROUTING, ROUTE_LONG, HR_FILING,
            ctx -> ctx.context().days() > SHORT_LEAVE_DAYS)
        .transition(HR_FILING, APPROVE, APPROVED)
        .transitionFrom(anyOf(SUPERVISOR_REVIEW, HR_FILING), REJECT, REJECTED)
        .transitionFrom(anyOf(SUPERVISOR_REVIEW, HR_FILING), WITHDRAW, DRAFT)
        .build();   // 定义有错在这里一次性抛出

// 用法：主管点「同意」，引擎先走 APPROVE，再让活动自动走完分流
leave.fireAndRun(SUPERVISOR_REVIEW, APPROVE, new LeaveCtx("L-1001", 2));
```

- **框架规定死的**：一次转移先判条件、再执行动作、再通知监听者；条件为假状态不变并抛 `TransitionRejectedException`；图上没有的（状态，事件）抛 `NoTransitionException`；活动自动推进有步数上限。
- **业务自由填的**：状态和事件的名字，每条边的条件，天数门槛 `SHORT_LEAVE_DAYS`，`LeaveCtx` 里放什么数据，以及当前状态存在哪里。
- **build() 会拒绝的**：同一个（状态，事件）声明两次或目标不唯一，例如想把 `APPROVE` 在 `SUPERVISOR_REVIEW` 上直接写成两条分别去 `APPROVED` 和 `HR_FILING` 的边；终态 `APPROVED` 或 `REJECTED` 上挂了出边；某个状态从 `DRAFT` 出发永远走不到。
- 为什么多了一个 `DAYS_ROUTING`：同一个（状态，事件）只能有一个目标，所以「同意后一分为二」要用一个中转状态加活动来写，这和仓库采购流程里的 `AMOUNT_ROUTING` 是同一种写法。两条出边的条件是否真的互补，`build()` 查不出来，要靠测试。
