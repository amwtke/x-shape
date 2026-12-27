<!-- 由 tools/build_skill.py 从 shapes/S45-circuit-breaker.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S45-circuit-breaker.md -->

# S45 熔断与回退（Circuit Breaker）

> **一句话**：对同一个下游连着失败到一定程度，就先不调它了，直接给调用方备用结果或专门的错误；隔一阵放少量试探，成了才恢复。
> **属于**：[X07 重试与升级](X07-retry-and-escalate.md)｜**填补的空白**：—（X07 原来只有「冲突了重做」和「换更重的手段」，没有「一段时间内干脆不试」）｜**证据**：内核 5 家（网络里的 TCP Fast Open 与 SCTP 路径算一家，内存管理的整理推迟，NFS 的并行数据通路，dm 多路径，x86 机器检查的中断风暴），另有 NVMe 多路径只算半个。「失败后跳过、走另一条路」各家一致；「不靠人、过一阵自己试着恢复」有 4 家（dm 靠用户态发指令恢复）；「半开时只放固定个数的真实请求」这几家没有一家做到。置信度 中
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring-cloud/x7/S45-circuit-breaker-fallback.md`、`archs/spring-cloud/x8/P02-timed-breaker.md`），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「第三方接口连续失败超过 N 次，暂停调用一段时间」。
- 写「下游不可用时显示默认值（估算运费、上次的价格），恢复后自动切回」。
- 写「熔断」「降级」「兜底」「快速失败」「不要让慢的下游拖垮我们」。
- 写「主通道故障时走备用通道，每隔几分钟试一下主通道好了没有」。
- 写「推荐、评价这类附属内容取不到就不显示，页面照常打开」。

**不适用的情况，以及容易混淆的构形**

- 偶尔抖一下，对这一笔请求隔一会儿再发就好：用 **S44 退避重试**。本卡管的是一个下游，开着的时候一次都不发。
- 失败后换一种更重的手段，每次请求都从头试起：用 **S12 升级阶梯**。本卡只有「调」和「不调，走备用」两条路，还会自己恢复。
- 要发现对方还在不在（定时报到、超时摘除）：用 **S37 心跳与租约**。本卡管调用方决定调不调；恢复靠专门探测时两者接在一起。
- 下游没坏，只是忙不过来、队列积压：用 **S27 双水位背压**。本卡按失败数停，S27 按积压量停。
- 状态和走法由业务画（审批、订单）：用 **P02 状态机**。本卡的三态图是固定的。
- 备用结果等于替下游说「办成了、通过了」，错了追不回（扣款、发货、权限判断）：不能给备用结果，只能报「暂不可用」。熔断照用，回退不用。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 问闸：每次调用前先问。关着（放行）；开着（不调，直接走备用）；半开（只放固定个数的试探）。
2. 回报：放行的调用做完，恰好回报一次结果：成、败、不算。闸换过状态以后才回来的旧结果丢掉。
3. 打开：失败累计到阈值（连续几次，或一段时间里的比例），闸打开，记下时刻。
4. 回退：打开期间不调下游，给备用结果或专门的错误。
5. 半开：打开满一段时间，放试探。
6. 定案：试探成了，关上并清零；试探败了，重新打开（间隔可以加长，有上限）。试探数大于 1 时要定怎么合议，不能谁先回来听谁的：先回来的成功定了案，后到的失败就丢了。一种定法是全成才关、一败就开。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 被保护的调用 | 对下游做的那件事 | 是 | 无缺省 | 闸放行后；时限由框架掐 |
| 结果归类 | 什么算成、什么算败、什么不算 | 是 | 超时、连不上、服务端出错算败；业务拒绝不算 | 第 2 步 |
| 备用结果 | 不调时给什么 | 否 | 返回专门的「暂不可用」错误 | 第 4 步；本地就能给出 |
| 阈值与时长 | 失败到多少打开、打开多久、放几个试探 | 是 | 无缺省 | 第 1、3、5、6 步 |
| 试探方式 | 放真实请求，还是发专门的探测 | 否 | 放真实请求 | 第 5 步 |

### 设计旋钮

- **失败怎么数**：一次就开（NFS 数据服务器连接出错即标不可用，`nfs4_mark_deviceid_unavailable`，`fs/nfs/filelayout/filelayout.c:188`）；连续几次（TCP Fast Open 在同一条连接第三次连续超时时关停，`timeouts == 2`，`net/ipv4/tcp_fastopen.c:685`；收到乱序的 FIN 这类迹象则一次就关，`tcp_fastopen_active_disable`，`net/ipv4/tcp_fastopen.c:659`）；滑动窗口里的个数（中断风暴看最近 64 位历史里可纠正错误的个数，`STORM_BEGIN_THRESHOLD`，`arch/x86/kernel/cpu/mce/threshold.c:157`）。
- **打开多久**：固定时长（`PNFS_DEVICE_RETRY_TIMEOUT` 是 120 秒，`fs/nfs/pnfs.h:97`）；按次数翻倍（`multiplier = 1 << min(tfo_da_times - 1, 6)`，`net/ipv4/tcp_fastopen.c:624`）；不按时间、按调用次数（内存整理数到第 `1 << compact_defer_shift` 次调用才放行，前面的都跳过，`mm/compaction.c:143-151`），这样没人调用时它也不会白白到点。
- **怎么试探**：到点放真实请求（上面三种）；另发探测（SCTP 用心跳，收到应答清零，`t->error_count = 0`，`net/sctp/sm_sideeffect.c:775`）；改成低频轮询，连续安静了再切回（`STORM_END_POLL_THRESHOLD`，`arch/x86/kernel/cpu/mce/threshold.c:151`）；框架不试，等外部指令（dm 多路径的 `reinstate_path` 消息，`drivers/md/dm-mpath.c:2006`）。
- **要不要中间状态**：SCTP 在标死之前有「可能失效」，选路时排在正常路径后面，心跳发得更勤（`SCTP_TRANSPORT_PF`，`net/sctp/sm_sideeffect.c:592-597`）。网卡链路监控则两个方向都要连续观察一段才认（`downdelay`，`drivers/net/bonding/bond_main.c:2680`；`updelay`，`drivers/net/bonding/bond_main.c:2718`），防止来回抖。
- **粒度**：按一台数据服务器（`timestamp_unavailable`，`fs/nfs/pnfs.h:372`）；按内存区且按请求大小分档，小于失败过的档位照常做（`compact_order_failed`，`mm/compaction.c:145`）；按整个网络命名空间，一个目的地触发、所有目的地一起停（`net->ipv4.tfo_active_disable_times`，`net/ipv4/tcp_fastopen.c:596`）。
- **开着时给什么**：走备用通路（`pnfs_read_through_mds`，`fs/nfs/pnfs.c:3223`）；换成较朴素的办法（不带 Fast Open 的普通握手）；排队等恢复，或直接报错（dm 按 `MPATHF_QUEUE_IF_NO_PATH` 二选一，`drivers/md/dm-mpath.c:1713`）。
- **全都打开了怎么办**：SCTP 没有可用路径时仍挑一条最不坏的发（`sctp_trans_elect_best`，`net/sctp/associola.c:1353`）；dm 排队可以另设超时（`enable_nopath_timeout`，`drivers/md/dm-mpath.c:798`）。

### 落地时要定的事

1. **状态放内存还是落盘**。放内存：快，重启后全部从「关」开始，下游还坏着的话要重新攒一轮失败。落盘或放共享缓存：重启不失忆，但每次调用多一次读写，而且存状态的地方自己也可能挂，要定它挂了按关还是按开。内核各家都在内存里。
2. **进程中途没了怎么办**。试探名额只在内存里：重启即归零，无事。名额在共享存储里：拿了名额的进程死了名额收不回，闸永远停在半开，名额必须带过期时间，而且要长于调用时限（短了的话，试探还没回来名额已经放给下一个）。「下游结果未知」的写操作要先记下业务单号，回来后对账。
3. **和数据库事务什么关系**。闸的计数不进业务事务：事务回滚了，下游的失败依然发生过。调下游不要夹在事务里（下游一慢，连接和锁一起被占住）；备用结果要是落库，降级标记和业务数据在同一个事务里写。
4. **多个实例同时跑**。各记各的：实现简单、没有额外依赖，但 N 个实例要各自攒够失败才打开，半开时下游收到的试探是 N 倍，备用放行的总额也是 N 倍。共用一份：判断一致，代价是一个新的依赖和每次调用的开销，计数和发名额要用存储的原子操作。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 闸的状态按被调对象存一份，所有调用方共用，不能每次调用新建 | 推迟级数在内存区上（`compact_defer_shift`，`include/linux/mmzone.h:1045`）；不可用时刻在设备节点上（`timestamp_unavailable`，`fs/nfs/pnfs.h:372`） | 仅约定 |
| R2 | 调用之前问闸；开着就不发，问和跳过写在发起调用的地方 | `compaction_deferred` 为真就 `continue`（`mm/compaction.c:2837-2840`）；`tcp_fastopen_active_should_disable` 为真就返回不用（`net/ipv4/tcp_fastopen.c:513-515`） | 仅约定。要绕过闸得写明条件：整理的最高优先级不看闸（`prio > MIN_COMPACT_PRIORITY`，`mm/compaction.c:2837`） |
| R3 | 开着时走备用或给明确的错误，备用不依赖同一个下游 | 数据服务器不可用返回 `PNFS_NOT_ATTEMPTED`（`fs/nfs/filelayout/filelayout.c:468`），框架改经元数据服务器读（`fs/nfs/pnfs.c:3222-3224`）；dm 全断且不排队时回 `BLK_STS_IOERR`（`drivers/md/dm-mpath.c:1718`） | 仅约定；返回值是枚举 `pnfs_try_status`（`fs/nfs/pnfs.h:81`） |
| R4 | 不是下游的错不算失败，归类写在一处 | `blk_path_error` 把介质错、空间不足等排除（`include/linux/blk_types.h:185-198`）；异步整理没做成不记推迟（`prio != COMPACT_PRIO_ASYNC`，`mm/compaction.c:2860`）；`NFS4ERR_DELAY` 只是等一下再发（`fs/nfs/filelayout/filelayout.c:150-152`） | 仅约定 |
| R5 | 只有真正办成才清零 | 整理自称成功时 `compaction_defer_reset` 传 `false`（`mm/compaction.c:2855`）：推迟级数不清，但把这一档及以下先放开（`compact_order_failed = order + 1`，`mm/compaction.c:172`）；真分到页才传 `true` 清零（`mm/page_alloc.c:4207`） | 仅约定 |
| R6 | 打开一定有出口：到点、探测或外部指令 | `nfs4_test_deviceid_unavailable` 超时后清 `NFS_DEVICEID_UNAVAILABLE`（`fs/nfs/pnfs_dev.c:319-320`）；整理数够次数后放行（`compact_considered >= defer_limit`，`mm/compaction.c:149-151`） | 仅约定 |
| R7 | 试探又败就立刻重开，间隔可以加长，但有上限 | `defer_compaction` 清计数、移位加一，封顶 `COMPACT_MAX_DEFER_SHIFT`（`mm/compaction.c:128-135`）；Fast Open 再次关停时次数加一，`multiplier` 封顶 2 的 6 次方（`net/ipv4/tcp_fastopen.c:623-624`） | 仅约定 |
| R8 | 能区分的话，只让试探的结果关闸，打开前发出的旧结果不算 | `tcp_fastopen_active_should_disable` 到点放行时打上 `syn_fastopen_ch`（`net/ipv4/tcp_fastopen.c:635`），靠连接结果清零时只认带 `syn_fastopen_ch` 标记的连接（`net/ipv4/tcp_fastopen.c:663-669`） | 仅约定。第 4 节这几家里只有它做了类似的区分 |
| R9 | 打开和恢复要留痕（日志或计数） | `DMWARN` 记停用和恢复路径（`drivers/md/dm-mpath.c:1342`、`drivers/md/dm-mpath.c:1382`）；关停加 `LINUX_MIB_TCPFASTOPENBLACKHOLE`（`net/ipv4/tcp_fastopen.c:598`） | 仅约定 |
| R10 | 半开时只放固定个数的试探，看还有没有名额和占上名额是一步（单机多线程也一样）；试探记「不算」的，名额还回去 | 内核里没有找到对应物：放真实请求的几家（pNFS、内存整理、Fast Open）到点后来多少放多少，直到有结果；SCTP 的心跳、中断风暴的轮询是按定时器另发探测，不给真实请求发名额 | **迁移新增**（`archs/spring-cloud/x7/S45-circuit-breaker-fallback.md` 规则 2、4） |
| R11 | 时限由调用方强制，到点记一次失败，迟到的结果丢掉；写操作到点记「结果未知」待对账 | 内核里超时由各家自己的通信层给出，闸不掐时间 | **迁移新增**（同上页规则 5） |
| R12 | 备用结果带「降级」标记；备用是放行时要限总量、事后补查；撤不回的操作不许放行 | 内核里没有对应物：备用通路做的是同一件真事 | **迁移新增**（同上页规则 6、9） |
| R13 | 阈值、时长、试探数、时限在启动时一起校验，缺了或不大于 0 就起不来 | 内核里多是常量或有缺省值；个别参数 0 表示整个关掉（`sysctl_tcp_fastopen_blackhole_timeout`，`net/ipv4/tcp_fastopen.c:586`） | **迁移新增**（同上页规则 8） |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S45-circuit-breaker.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S45-circuit-breaker.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 固定流程有哪几步 |
|---|---|---|---|---|
| NFS 并行数据通路（pNFS） | `pnfs_do_read`（`fs/nfs/pnfs.c:3214`）、`nfs4_test_deviceid_unavailable`（`fs/nfs/pnfs_dev.c:311`） | 布局驱动的 `read_pagelist`、`write_pagelist`（`fs/nfs/pnfs.h:166-167`），驱动里归类错误 | `rg -c "pnfs_register_layoutdriver\(&" fs/nfs` 合计 4 处登记，分在 3 个驱动 | 1、2、3（一次就开）、4、5、6（再败重开，时长固定）。半开不限个数 |
| 内存管理：整理推迟 | `compaction_deferred`（`mm/compaction.c:141`） | 没有，只有一种被调的事 | 两个调用处（`mm/compaction.c:2838`、`mm/compaction.c:3085`） | 1 到 6 都有，间隔翻倍。「打开多久」按次数；半开不限个数；备用是这次跳过、让调用方走别的回收办法 |
| 网络：TCP Fast Open | `tcp_fastopen_active_should_disable`（`net/ipv4/tcp_fastopen.c:605`） | 没有 | 一处 | 1 到 6 都有，间隔翻倍，半开不限个数。成功在连接关闭或销毁时才回报，走 `tcp_fastopen_active_disable_ofo_check`（`net/ipv4/tcp.c:3437`） |
| 网络：SCTP 路径（与上一行算一家） | `sctp_do_8_2_transport_strike`（`net/sctp/sm_sideeffect.c:556`） | 没有 | 一处 | 2、3、5（心跳）、6；1 和 4 表现为选路时避开。没有「打开多久」，探测一直在发 |
| dm 多路径 | `fail_path`（`drivers/md/dm-mpath.c:1332`） | 选路器的 `fail_path`、`reinstate_path`（`drivers/md/dm-path-selector.h:75-80`） | `rg -c "dm_register_path_selector\(&" drivers/md` 合计 5 个选路器 | 1、2、3（一次就开）、4。没有 5、6：内核里不自动恢复，等用户态发消息 |
| x86 机器检查中断风暴 | `mce_track_storm`（`arch/x86/kernel/cpu/mce/threshold.c:114`） | 按厂商分派的开关阈值函数（`mce_handle_storm`，`arch/x86/kernel/cpu/mce/threshold.c:73`） | 两家厂商分支 | 2、3、4（改轮询）、5、6（连续安静才关）。停掉的是一路中断，不是一次调用 |
| NVMe 多路径（只算半个） | `nvme_failover_req`（`drivers/nvme/host/multipath.c:137`） | 没有 | 一处 | 出错的请求改走别的路；只有控制器报路径状态错时才把这条路标成待定（`NVME_NS_ANA_PENDING`，`drivers/nvme/host/multipath.c:151-153`），重读状态后解除。不数失败次数 |

**怎么数独立子系统**：TCP Fast Open 和 SCTP 同属网络算一家；加上内存管理、NFS、dm、x86，共 5 家。同一个内存管理里还有后台回收线程的停摆（连续失败够 `MAX_RECLAIM_RETRIES` 次就不再唤醒，`mm/vmscan.c:7429`，回收有进展且 `pgdat_balanced` 为真时清零，`mm/vmscan.c:7422`，另有地方不看水位直接调 `kswapd_clear_hopeless`，`mm/page_alloc.c:2956`），不另算。

**最缺的一步**：「半开时只放固定个数」上面没有一家做。内核里这些试探便宜，或者失败了本来就有备用通路；业务里的试探会占住线程、可能有副作用，所以要自己补（R10）。

### 最小真实示例

内存整理的闸 `compaction_deferred`（`mm/compaction.c:141`）。规整内存失败过以后，接下来的若干次请求直接跳过：

```c
static bool compaction_deferred(struct zone *zone, int order)
{
	unsigned long defer_limit = 1UL << zone->compact_defer_shift;

	if (order < zone->compact_order_failed)
		return false;

	/* Avoid possible overflow */
	if (++zone->compact_considered >= defer_limit) {
		zone->compact_considered = defer_limit;
		return false;
	}
```

由构形决定的：`defer_limit` 是这次要跳过多少次（`mm/compaction.c:143`）；每问一次记一次，数够了返回「不跳过」，这就是放试探；返回「跳过」时调用方不做事。比失败档位小的请求根本不受闸管。上面贴的是 `mm/compaction.c:141-152`，后面只剩记一条跟踪事件和返回「跳过」（`return true`，`mm/compaction.c:156`）。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「运费服务」「支付渠道 A」 | 一个下游一个熔断器实例，按固定的名字建，不按订单号建 |
| 「连续失败 5 次就先停 30 秒」 | 阈值、打开时长、试探数，写在定义里 |
| 「超过 800 毫秒没返回算失败」 | 时限，由引擎在调用方这边掐 |
| 「地址不支持配送」这类业务拒绝 | 归类为「不算」，原样报给调用方 |
| 「显示默认运费并标注估算」 | 备用结果，带降级标记 |
| 「扣款失败不能当成功」 | 不配备用结果，开着时报「暂不可用」 |
| Resilience4j、Spring Cloud CircuitBreaker | 业界里的同一种做法 |

### 落地草图

示意，不是定稿 API；Java 只是举例，构形本身不依赖语言。

```java
Breaker<Address, Quote> freight = Breaker.<Address, Quote>builder("运费")
    .call(ctx -> freightApi.quote(ctx.input()))           // 被保护的调用
    .timeout(Duration.ofMillis(800))                      // 引擎掐时间
    .classify(e -> e instanceof Rejected ? Outcome.NEUTRAL : Outcome.FAIL)
    .openAfter(consecutiveFailures(5))                    // 阈值
    .openFor(Duration.ofSeconds(30))                      // 打开多久
    .probes(1)                                            // 半开放几个
    .fallback(ctx -> Quote.estimated(1200))               // 只用本地值；结果带降级标记
    .clock(clock)
    .build();                                             // 缺时限、阈值、时长、试探数，在此抛异常

Quote q = freight.run(address);                           // 问闸、调、回报、回退都在里面
```

### 定义构建期应检查的规则

- 时限、阈值、打开时长、试探数必填且大于 0（R13、R10）。
- 打开间隔递增的，必须给上限（R7）。
- 备用结果是「放行」的，必须同时给限额和补查任务（R12）。
- 同一个下游名字只能建一次（R1）。
- 被保护的调用只能经 `run` 进入，客户端对象不另外暴露（R2）。

### 典型场景

- 下单页调运费报价：超时连续发生就显示默认运费并标「估算」，下单后补查。
- 支付渠道连续超时：暂停 30 秒，之后放一笔试探；不配备用结果，页面提示换一种支付方式。
- 商品页调推荐服务：打开时不显示推荐区块，页面照常。

## 6. 与其它构形的关系

- **S44 退避重试**：常套在一起用，熔断在外、重试在内：一次调用连同它的重试全部失败，记一次失败。开着时重试也不发。
- **S12 升级阶梯**：S12 每次请求从最轻的一级试起，不记上一次请求的结果；S45 记住最近的失败。备用通道本身也可以是阶梯里的一级。
- **S13 乐观重试环**：S13 失败是被别人改了，重读重做；S45 失败是下游不行，干脆不做。
- **S37 心跳与租约**：靠专门探测恢复时，探测按 S37 写，结果喂给本卡的闸。
- **S27 双水位背压**：都是「停了再放」。S27 按积压量，上游等着；S45 按失败数，调用方立刻拿到备用结果。
- **S06 能力协商与回退**：对方不支持某功能就换朴素做法，结论长期有效；S45 的结论到点作废。
- **P02 状态机**：三态图可以用状态机写出来，但图是固定的，业务不用画。
- **statemachine、pipeliner、MyLuncher**：熔断器包在某一步调外部系统的地方，步骤本身不知道它的存在。

## 7. 给 coding agent 的约束

**选型判据**：有一个会坏的下游；它坏的时候继续调只会拖住自己；业务能接受一个备用结果或一个立刻返回的错误。三条都满足才用。

**硬规则**

1. 熔断器按下游建一份，所有请求共用；不许在请求处理里新建。
2. 调用前问闸；拿不到放行就不发请求。下游客户端只能在熔断器里面被调用。
3. 每次放行在所有出口上恰好回报一次（写在 `finally` 里）；过期的结果丢掉。
4. 业务拒绝记「不算」：不清零、不关闸，原样抛给调用方，不走备用。
5. 只有真正办成才记成功。
6. 时限由调用方强制，不靠下游接口上的约定。
7. 半开时试探数有上限，查名额和占名额一步做完；试探记「不算」要还名额；试探数大于 1 时写明怎么合议（缺省：全成才关、一败就开）。
8. 备用结果本地就能给出，带降级标记。扣款、放款、发货、权限和风控判断、审批通过，不许用「当作成功」兜底。
9. 时限、阈值、时长、试探数启动时校验。
10. 打开、半开、关闭的每次变化都记日志。

**验收办法**

- 阈值设 3：让下游连续失败 3 次，第 4 次断言下游没收到请求，调用方拿到备用结果。
- 阈值设 3，顺序给败、败、拒、败：熔断打开。
- 用可拨的时钟：打开时长差一点时仍不发；到点后并发 100 个、下游不回话，下游收到的个数等于试探数。
- 试探成功后失败计数从 0 起；试探失败后重新打开，时长符合定义。
- 下游永不返回：调用方按时拿到结果；试探挂住到点回到打开。
- 打开前发出、打开后才返回的成功结果，不能把闸关上。
- 任一配置缺失或为 0：启动失败。
- 下游全断时，备用路径不发任何网络请求。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **半开限个数（R10）内核没有证据**，只有 archs 例子页的依据；该页骨架经过临时测试，本卡的 Java 示意没有编译。
- **「按比例打开」**：内核里最接近的是中断风暴的位历史（个数，不是比例）。业界库常用最近一批调用的失败率，本卡没有内核依据。
- **SCTP 不是完整的闸**：标死的路径是在选路时被避开，没有调用处的「问一下」；全部标死时仍会发。
- **x86 中断风暴停掉的是事件来源**，不是对下游的调用，归进来靠的是流程相同。
- **时限（R11）、降级标记与限额（R12）、启动校验（R13）** 来自 archs 例子页，内核没有对应物。
- **半开限个数没有搜遍全内核**：上面的结论只对读过的几处负责。SCSI 中间层在设备报忙后有相近的做法（手上还有别的命令时不放，空下来后靠 `device_blocked` 倒数，`drivers/scsi/scsi_lib.c:1387-1388`），倒数完同样不限个数；它处理的是「忙」不是「坏」，没有列。
- **没有读全**：pNFS 只读了文件布局驱动，弹性文件和块布局只看了标记可达、不可达的调用处；dm 的路径选择器和用户态探测守护进程没有读；MPTCP 里另有一份类似 TCP Fast Open 的关停逻辑，和它同属网络，没有列。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 16 处，其中 4 处是错（内存整理的跳过次数差一；「内核各家到点后来多少放多少」把另发探测的几家也算进去了；代码摘录超过 12 行且漏了一个空行；走读页把排队中的请求写成「已经发出去」、把 RPC 层的回调说成框架做的），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X07](https://github.com/amwtke/x-shape/blob/master/formal/X07-retry-and-escalate.md) 为本卡加了 41 条检查，查出的 3 处已回写，都在迁移新增的那一半：多个试探要定合议办法（「全成才关、一败就开」是本卡给的一种定法，可以另选，但要写明）；共享存储里的试探名额过期时间要长于调用时限；查名额和占名额要一步。没有建模的：间隔加长、按比例打开、降级标记和备用放行的限额。
