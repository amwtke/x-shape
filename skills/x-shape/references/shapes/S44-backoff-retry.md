<!-- 由 tools/build_skill.py 从 shapes/S44-backoff-retry.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S44-backoff-retry.md -->

# S44 退避重试（Backoff Retry）

> **一句话**：对方暂时不行（忙、超时、断了），隔一会儿把同一件事原样再做一遍：间隔越来越长，次数和总时限有上限，只重试「再做一遍可能成」的失败，用完了有明确结局。
> **属于**：[X07 重试与升级](X07-retry-and-escalate.md)｜**填补的空白**：—（S13 是撞车后立刻重算，S12 是换更重的手段；「等一会儿、原样再做」此前没有卡）｜**证据**：内核 6 家独立子系统（NFS 客户端与 sunrpc 算一家，网络里的 TCP 与 Ceph 通信层算一家，SCSI，NVMe，USB HID，SCSI target 的 SBP）。间隔递增的只有前两家、USB HID 和 SBP；间隔加抖动在内核里只零星见到，「结果不明先查」没有内核对应物。置信度 高（归类、上限、递增、收场这条主干），其余见第 3 节「迁移新增」
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring/x7/S44-retry-with-backoff.md`、`archs/spring/x7/S44-reconnect-loop.md`、`archs/spring-cloud/x7/S44-forward-retry.md`），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「调物流系统失败了，隔一会儿再试，最多三次」。
- 写「对方限流或繁忙时稍后重发，间隔越来越长」。
- 写「订阅连接断了要一直连回来，连回来后补查断线期间的数据」。
- 写「中转服务对下游的瞬时故障自动重发，对上游尽量不可见」。
- 写「通知推送失败后按 1 分钟、5 分钟、30 分钟重发，超过一天放弃并记下来」。
- 写「对方返回『请 30 秒后再来』，照它说的办」。

**不适用的情况，以及容易混淆的构形**

- 后提交的人发现版本变了，重读最新数据、重新算、再提交：用 **S13 乐观重试环**。S13 是被别人改了，马上重算，不等；本卡发出去的内容不变，要等一会儿。
- 原地试不通就换备用通道、转人工：那是 **S12 升级阶梯**。本卡每次做的是同一件事；两者常串起来用（原地重试几次，再升级）。
- 一个下游连着失败，之后一段时间干脆不调它：用 **S45 熔断与回退**。重试管一次请求，熔断管一个下游。
- 试到头还是不成，要把原件和原因存到专门的地方、后面的继续走：**S46 死信转存**，它是本卡「用完了」的一种结局。
- 依赖还没准备好，等的是别人登记进来这个事件，不是时间：**S14 依赖就绪与聚合装配**。
- 单次调用等多久算超时、超时怎么处置：**S36 请求期限**。本卡管超时之后还来不来第二次。
- 失败原因是确定的（参数不对、余额不足）：不重试，直接失败。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 做一次，把结果归类：成了；确定做不成（不再试）；可以再试（确定没做成，或结果不明）。认不出来的按结果不明。
2. 可以再试的，看次数和总时限还剩不剩。
3. 算下一次的间隔：递增、有上限、加抖动；对方指定了间隔就听对方的。睡完会超过总时限就不睡。等待要能被取消（停机、调用方放弃）。
4. 原样再做：同一个请求、同一个标识。结果不明的，先查对方做没做，再决定发不发。
5. 次数或时间用完：给出明确结局（报错上抛、转下一级、转死信、标成放弃等人工）。
6. 有了真实进展，或者稳住一段时间，才把失败次数清零；刚连上不清。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 做一次 | 发请求、连一次 | 是 | 无缺省 | 第 1、4 步；会被调多次，带同一个幂等键 |
| 失败归类 | 哪些可再试，哪些确定做不成 | 是 | 认不出的按结果不明；没有幂等键又查不了结果的，不重发 | 第 1 步 |
| 查结果 | 问对方那件事到底做没做 | 否 | 当作查不了 | 第 4 步，结果不明时 |
| 间隔参数 | 起步、倍数、上限、抖动幅度 | 否 | 由引擎给缺省值，起步必须大于零 | 第 3 步 |
| 上限 | 次数、总时限、单次超时 | 是 | 无缺省；不限次数要显式声明 | 第 2、3 步 |
| 用完后的处置 | 次数或时间用完做什么 | 是 | 无缺省 | 第 5 步。至少调一次，处置要能重复做：先调、调成了再记「已处置」（先记后调的话，记完就停掉等于一次没调） |

### 设计旋钮

- **总时限长短**：有人等结果的要短；驱动内部的例子是 USB HID，出错后原地重试的期限 `stop_retry` 是 1000 毫秒（`drivers/hid/usbhid/hid-core.c:164`）。后台一直连的可以不设上限（Ceph 的连接故障处理只把间隔封顶在 `MAX_DELAY_INTERVAL`，`net/ceph/messenger.c:1650`，没有次数）。
- **次数、时间还是永不放弃**：限次数（NVMe 命令的 `nvme_max_retries` 缺省 5，`drivers/nvme/host/core.c:65`）；限时间（TCP 用 `tcp_retries2` 折算成时长再比，`retransmits_timed_out`，`net/ipv4/tcp_timer.c:283`）；两个都限（SCSI 的 `allowed` 加 `scsi_cmd_runtime_exceeced`，`drivers/scsi/scsi_lib.c:776-777`）；不放弃（NFS 硬挂载下 `nfs_delay_retrans` 不起作用，`fs/nfs/nfs4proc.c:630`）。
- **间隔怎么长**：翻倍封顶（NFSv4 把 `timeout` 左移一位，`fs/nfs/nfs4proc.c:446-447`；Ceph，`net/ceph/messenger.c:1651-1653`）；线性加一段（NFS 走 TCP 时回应超时按 `to_increment` 加，`fs/nfs/client.c:493`，走 UDP 时 `to_exponential` 置 1、改成指数，`fs/nfs/client.c:509`）；固定不变（NVMe 重连按 `reconnect_delay` 秒，`drivers/nvme/host/tcp.c:2336`）。
- **间隔自己算还是听对方的**：NVMe 设备在状态里带 `NVME_STATUS_CRD`，内核照设备事先给的 `crdt` 表延后（`drivers/nvme/host/core.c:328-330`）；没带就立刻重发。其余各家自己算。
- **谁决定能不能重试**：框架读对方的指示位（`NVME_STATUS_DNR`，`drivers/nvme/host/core.c:405`）；框架内置一张错误码对照（`scsi_noretry_cmd`，`drivers/scsi/scsi_error.c:1881`）；调用方交一张「哪些失败重试几次」的表（`struct scsi_failure`，`include/scsi/scsi_device.h:526`）。
- **用完以后**：报错上抛、下线设备、换更重的手段。USB HID 原地重试超过时间就改做端口复位（`schedule_work`，`drivers/hid/usbhid/hid-core.c:174`），这就是和 S12 串起来。

### 落地时要定的事

内核证据里的次数和间隔都记在内存里，做一次的代码多数在自己机器上可以放心重发。业务系统落地时要逐项定下面几件事。

| 要定的事 | 选项和后果 |
|---|---|
| 哪些失败算哪一类 | 依据是这次失败发生在对方开始处理之前、之后，还是说不准，不是状态码本身。本地就失败、请求压根没发出去的（报文拼不出来、参数在本地校验不过）是确定做不成：再发一百次也一样，而且这一次没碰到对方，工单和日志里不能写「对方可能已经做了」。卡在网络层、还没到对方业务代码的（连接被拒、域名解析不了、连接还没建立就超时）是确定没做，重发安全。发出去了没等到回应的（读超时、连接中途断开）是结果不明。对方明说这件事本身不行（参数错、没权限、找不到）是确定做不成。中间隔着网关或负载均衡时，同一个码可能来自中间层、也可能来自对方，503 最典型：分不清谁返的就按结果不明，只有能确认请求没到业务代码的（限流返回的 429）才算确定没做 |
| 次数和下次执行时间放内存还是落盘 | 放内存：简单，占着线程或定时器，进程一停就丢，只适合几秒内有人等结果的场景。落盘（记下次执行时间，定时任务来捞）：能等几小时、重启不丢，代价是多一张表和一个扫描任务，间隔精度受扫描周期限制。落盘时次数在发出去之前记（回应回来才记，中途停掉的那次就不算数，发出去的会超过上限）；总时限的起点（第一次开始的时刻）和次数一起落盘，否则重启后时限从头算 |
| 进程中途没了，回来怎么办 | 留下的「进行中」记录超过总时限加单次超时后扫成「结果不明」。直接放回可重发：对方可能已经做过，会做两遍。什么也不扫：记录永远停在进行中 |
| 和数据库事务的关系 | 占位（记下要做）和写结果各自独立提交，调对方和等待都在事务外。放在事务里：连接和行锁被睡眠占住；事务回滚时对方已经做了，记录却没了 |
| 多个实例同时跑 | 靠唯一键或带旧值条件的更新决定谁执行，只有抢到的重试。各跑各的：同一件事被几台机器同时重试，次数上限按实例翻倍；下游故障时一起撞上去 |
| 等待用什么 | 阻塞当前线程：线程数有限，间隔要短。交给定时器或消息延迟投递：不占线程，但「做一次」要能从记录里重建请求 |
| 整条链路谁来重试 | 只在一层重试。每层都试三次，三层就是二十七次 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 只重试「再做一遍可能成」的失败；确定做不成立刻结束 | SCSI 的 `scsi_noretry_cmd`（`drivers/scsi/scsi_error.c:1881`）；NVMe 见 `NVME_STATUS_DNR` 直接收场（`drivers/nvme/host/core.c:405`），重连遇到 `-EKEYREJECTED` 不再连（`drivers/nvme/host/fabrics.c:595`）；NFSv4 只有 `NFS4ERR_DELAY` 一类置 `exception->delay`（`fs/nfs/nfs4proc.c:588-596`） | 仅约定：靠 `switch` 列全 |
| R2 | 次数或总时限至少有一个上限；不设上限要由调用方显式选 | `scsi_cmd_retry_allowed` 先自增再比 `allowed`（`drivers/scsi/scsi_error.c:122`），不限要写 `SCSI_CMD_RETRIES_NO_LIMIT`；NFS 的次数上限只在 `NFS_MOUNT_SOFTERR` 下生效（`fs/nfs/nfs4proc.c:630`）；Ceph 没有上限（反例，`net/ceph/messenger.c:1650`） | 代码里比较；没有机器检查「有没有设」 |
| R3 | 间隔递增并封顶 | TCP 一般每次 `icsk_rto << 1`（少量数据的流和建连开头有一段不翻倍），封顶 `tcp_rto_max`（`net/ipv4/tcp_timer.c:681`）；重连 `reestablish_timeout <<= 1` 再压到 `max_reconnect_timeout`（`net/sunrpc/xprt.c:982-984`）；HID 从 13 毫秒翻到 104 毫秒为止（`drivers/hid/usbhid/hid-core.c:165-166`） | 仅约定。SCSI、NVMe 重连不递增 |
| R4 | 间隔加抖动，免得许多发起方同时回来 | 只零星见到：IPv6 路由器请求重发的间隔翻倍时用 `get_random_u32_inclusive` 加约一成抖动（`net/ipv6/addrconf.c:115`、`:119`）；WireGuard 握手重发在 `REKEY_TIMEOUT` 之外加一个 `get_random_u32_below`（`drivers/net/wireguard/timers.c:188-189`） | 仅约定；第 4 节各家在所引的代码里都没有加 |
| R5 | 重发的是同一件事、同一个标识，让对方能认出是重发 | sunrpc 的 `rq_xid` 在请求初始化时分一次（`net/sunrpc/xprt.c:1892`），重发沿用；Ceph 把没确认的消息从 `out_sent` 挪回 `out_queue`（`net/ceph/messenger.c:1636`） | 仅约定 |
| R6 | 对方给了「别再试」或「过多久再来」，听它的 | `NVME_STATUS_DNR` 和 `NVME_STATUS_CRD`（`drivers/nvme/host/core.c:328-330`、`:405`） | 仅约定 |
| R7 | 等待能被取消 | NFSv4 等待时收到致命信号返回 `-EINTR`（`fs/nfs/nfs4proc.c:459-461`）；HID 发现 `HID_DISCONNECTED` 就不再排下一次（`drivers/hid/usbhid/hid-core.c:153`） | 返回值；没有统一检查 |
| R8 | 用完了有明确结局，不悄悄消失 | TCP 超限调 `tcp_write_err`（`net/ipv4/tcp_timer.c:295`）；NFSv4 返回 `-EAGAIN`（`fs/nfs/nfs4proc.c:632`）；NVMe 重连用完调 `nvme_delete_ctrl`（`drivers/nvme/host/tcp.c:2340`） | 返回值和日志 |
| R9 | 有了真实进展才清零 | TCP 重传的 `icsk_backoff` 在确认带来有效往返时间样本时归零（`net/ipv4/tcp_input.c:3496`）；sunrpc 重连间隔在收到数据时清（`net/sunrpc/xprtsock.c:1492-1493`），本端主动关连接时也清 `reestablish_timeout`（`:1337`）；Ceph 在握手成功后清 `con->delay`（`net/ceph/messenger_v1.c:907`） | 仅约定 |
| R10 | 结果不明的，先查对方做没做；查不出、对方又不按标识去重的，停下记「结果不明」等人处理。查到「没做过」不等于没发到：原来那次可能还在路上，对方不去重的照样停下 | 内核里没有对应物：各家靠 R5 让对方认出重发 | **迁移新增**，依据 `archs/spring/x7/S44-retry-with-backoff.md`。检查：对方不去重时超时，只发过一次 |
| R11 | 占位和写结果独立提交；调对方和等待不在事务里、不持锁 | 内核里没有对应物 | **迁移新增**，依据同上。检查：调用方法上没有事务注解 |
| R12 | 进程没了留下的「进行中」超时扫成「结果不明」，不直接放回可重发 | 内核里没有对应物 | **迁移新增**，依据同上。检查：让进程在调用中途退出，重启后记录不会被自动重发 |
| R13 | 整条链路只在一层重试；代别人转发时写请求只有带幂等键且下游去重才重发 | 内核里没有对应物 | **迁移新增**，依据 `archs/spring-cloud/x7/S44-forward-retry.md`。检查：不带键的写请求超时后只发一次 |
| R14 | 重发前丢掉上一次的响应，半截内容不混进下一次 | 内核里没有对应物 | **迁移新增**，依据同上。检查：第二次成功时返回里没有第一次的东西 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S44-backoff-retry.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S44-backoff-retry.md)
<!-- example:end -->


步骤号指第 2 节固定流程的 6 步。

| 子系统 | 引擎在哪 | 扩展点是什么 | 有哪几步、缺哪几步 | 证据 |
|---|---|---|---|---|
| NFSv4 客户端 | `nfs4_handle_exception`（`fs/nfs/nfs4proc.c:640`） | 调用方交 `struct nfs4_exception` 和一个 `do … while` 循环体 | 1、3、4、5、6 有；第 2 步只在用 `softerr` 挂载选项（不是 `soft`）且模块参数打开时限次数（另有 `NFS4ERR_FILE_OPEN` 间隔超过 1 秒就放弃）；无抖动 | `nfs4_update_delay`（`fs/nfs/nfs4proc.c:437`） |
| sunrpc（和 NFS 算一家） | `rpc_check_timeout`（`net/sunrpc/clnt.c:2519`）、`xprt_adjust_timeout`（`net/sunrpc/xprt.c:700`） | 每种传输给一份超时参数，如 `xs_udp_default_timeout`（`net/sunrpc/xprtsock.c:3289`） | 1、2、4、5 有；第 3 步请求超时按传输参数加长（TCP 缺省起步等于上限，不加长），重连间隔翻倍封顶、收到数据清零（`net/sunrpc/xprtsock.c:3367-3371`） | 软任务到总时限报错，硬任务打印「still trying」继续（`net/sunrpc/clnt.c:2564`）；NFSv4 那种不重传的软任务，连接还在就不按超时报错 |
| TCP 重传（网络一家） | `tcp_retransmit_timer`（`net/ipv4/tcp_timer.c:534`） | 没有，参数是 sysctl 和套接字选项 | 2 到 6 有；第 1 步只有「没等到确认」一种 | `net/ipv4/tcp_timer.c:270`、`:681` |
| Ceph 通信层（和 TCP 算一家） | `con_fault`（`net/ceph/messenger.c:1615`） | `ops->fault` 回调（`net/ceph/messenger.c:1534-1535`） | 3、4、6 有；不按失败原因归类、不限次数、没有收场；标了有损的通道 `CEPH_CON_F_LOSSYTX` 直接关、不重连（`net/ceph/messenger.c:1629`）；队列空时转待命（`:1642`） | `net/ceph/messenger.c:1646-1656` |
| SCSI 命令 | `scsi_decide_disposition`（`drivers/scsi/scsi_error.c:1934`） | 驱动的 `eh_should_retry_cmd`（`drivers/scsi/scsi_error.c:130`）、调用方的 `struct scsi_failure` 表 | 1、2、4、5 有；间隔不递增 | `drivers/scsi/scsi_lib.c:1561-1571` |
| NVMe | 命令：`nvme_decide_disposition`（`drivers/nvme/host/core.c:399`）；重连：`nvmf_should_reconnect`（`drivers/nvme/host/fabrics.c:590`） | 传输驱动各写重连任务，如 `nvme_tcp_reconnect_ctrl_work`（`drivers/nvme/host/tcp.c:2448`） | 1、2、4、5、6 有（重连成功清 `nr_reconnects`，`drivers/nvme/host/tcp.c:2464`）；第 3 步只有固定间隔或照设备给的时间，不递增 | `drivers/nvme/host/core.c:322-335` |
| USB HID | `hid_io_error`（`drivers/hid/usbhid/hid-core.c:145`） | 没有，一个驱动内部 | 1 到 6 都有；无抖动；只限时间不限次数，且超时后要是带宽不够就继续原地重发 | `drivers/hid/usbhid/hid-core.c:279-318` |
| SCSI target 的 SBP | `sbp_run_transaction`（`drivers/target/sbp/sbp_target.c:1054`） | 没有 | 1、2（5 次）、3、4、5 有；无总时限；间隔按次数平方长 | `drivers/target/sbp/sbp_target.c:1060-1073` |

**怎么数独立子系统**：NFS 客户端用的就是 sunrpc，合成一家；TCP 和 Ceph 通信层都在 `net/` 下，按「同一代码库只算一家」合成一家；SCSI、NVMe、USB HID、SBP 各一家，共 6 家。sunrpc 的代码也在 `net/` 下，这里按它服务的 NFS 归组；要是严格按顶层目录并进网络那一家，是 5 家。SBP 和 SCSI 都沾 SCSI 协议，但一个是发起端中间层、一个是目标端驱动，代码不共用；把它们并起来是 5 家。

**走得最全的**是 USB HID（6 步齐，缺抖动）和 NFSv4（次数上限缺省不开）。**没有一家**有「结果不明先查」：它们靠同一个请求标识让对方去重，或者操作本来就能重做。

### 最小真实示例

`nfs4_update_delay`（`fs/nfs/nfs4proc.c:437`）的主体：NFSv4 服务端回「稍后再来」时，下一次等多久。

```c
if (!timeout)
	return NFS4_POLL_RETRY_MAX;
if (*timeout <= 0)
	*timeout = NFS4_POLL_RETRY_MIN;
if (*timeout > NFS4_POLL_RETRY_MAX)
	*timeout = NFS4_POLL_RETRY_MAX;
ret = *timeout;
*timeout <<= 1;
return ret;
```

由构形决定的：起步值（`NFS4_POLL_RETRY_MIN`）、封顶（`NFS4_POLL_RETRY_MAX`）、翻倍、状态放在调用方给的一个变量里，换一次新调用就从头算。没有抖动，也没有次数。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「调物流系统建运单」 | 做一次的函数，入参带幂等键（如 `ship-订单号`） |
| 「参数错就别试了」「对方说繁忙就等等」 | 失败归类：确定没做、确定做不成、结果不明三类 |
| 「超时了不知道对方建没建」 | 查结果的函数 |
| 「隔一会儿，越来越久」 | 间隔参数：起步、倍数、上限、抖动 |
| 「最多 3 次、一共不超过 10 秒」 | 次数和总时限；单次超时另给 |
| 「三次都不行转人工」 | 用完后的处置 |
| Spring 的 `RetryTemplate`、监听容器的连接恢复环、网关的 Retry 过滤器 | 业界里的同一种做法 |

### 落地草图

示意，不是定稿 API。

```java
RetryPlan<ShipRequest, ShipNo> ship = RetryPlan.<ShipRequest, ShipNo>builder("建运单")
    .key(r -> "ship-" + r.orderNo())                      // 幂等键，循环外算一次
    .call((r, ctx) -> logistics.create(r, ctx.key()))     // 做一次
    .classify(e -> switch (e) {                           // 认不出的按结果不明
        case NotDone x -> Kind.NOT_DONE;
        case Rejected x -> Kind.REJECTED;
        default -> Kind.UNKNOWN;
    })
    .query(ctx -> logistics.find(ctx.key()))              // 结果不明时先查
    .dedupByKey(true)                                     // 对方按键去重，查不出才敢重发
    .backoff(Backoff.exponential(ofMillis(200), 2.0, ofSeconds(5)).jitter(0.2))
    .maxAttempts(3).deadline(ofSeconds(10)).callTimeout(ofSeconds(2))
    .onExhausted(ctx -> tickets.open(ctx.key(), ctx.lastError()))
    .store(jdbcStore)                                     // 占位和写结果各自独立提交
    .build();                                             // 缺上限、缺处置、起步为零，在此抛异常

Result<ShipNo> result = ship.run(new ShipRequest(orderNo));
```

### 定义构建期应检查的规则

- 次数、总时限至少给一个；两个都不给必须显式调「不限」（R2）。
- 起步间隔大于零，上限不小于起步值（R3）。
- 必须给用完后的处置；声明了「不限」的，必须给失败记录和告警的办法（R8）。
- 必须给幂等键的算法；没有查结果函数、又没声明对方按键去重的，结果不明时不重发（R5、R10）。
- 单次超时必填；扫「进行中」的时限大于总时限加单次超时（R12）。

### 典型场景

- 支付成功后建运单：有人等，三次、总时限几秒，用完开人工工单。
- 订阅支付渠道的到账推送：没人等，不限次数、间隔封顶，连回来先补查断线期间的到账，按业务单号幂等处理。
- 开放平台中转合作方请求：读请求遇 503 隔一会儿再发，写请求只有带幂等键才重发，最后一次的响应原样还给上游。

## 6. 与其它构形的关系

- **S13 乐观重试环（同在 X07）**：S13 冲突了立刻重读重算，内容会变，靠版本之类的凭据发现；本卡内容不变，等一会儿再发，靠异常或返回码归类。一个请求里两种失败都可能有：版本冲突走 S13，对方超时走本卡，分开归类。
- **S12 升级阶梯（同在 X07）**：S12 每一级换一种手段。阶梯里某一级常自带本卡的重试预算；本卡用完后也可以把「升级」作为处置。
- **S45 熔断与回退**：熔断开着时不该再进本卡的重试。顺序上熔断在外、重试在内，或者重试时每一次都先过熔断，两种都要写明。
- **S46 死信转存**：本卡的一种结局；存成了才算处理掉。
- **S36 请求期限**：单次超时归 S36；超时之后要不要再来归本卡。
- **S14 依赖就绪**：等事件，不等时间。
- **S47 按键限速**：重试会放大流量，对下游另有限速时，重试也要占额度。
- **S33 意图日志与重放**：次数和下次执行时间落盘时，那张表就是一种意图记录。

## 7. 给 coding agent 的约束

**选型判据**：失败很可能是暂时的，过一会儿发同样的东西就好；同一件事做两遍没有害处，或者有办法让它没有害处（幂等键、能查结果）。两样都没有就不要自动重试。

**硬规则**

1. 每个失败归到三类之一：确定没做、确定做不成、结果不明。认不出的按结果不明。归类依据见第 2 节「落地时要定的事」第一行：看请求走到哪一步了，不是看状态码。检查：参数错误只调一次；本地就失败、请求没发出去的，次数不增加，给出的结局里不说对方可能已经做了。
2. 结果不明时先查；查不出、或查到「没做过」而对方不按键去重（原来那次可能还在路上），停下记「结果不明」。检查：不去重的对方超时后，只收到一次请求。
3. 幂等键在循环外生成，每次重发带同一个。检查：连续几次请求的键相同。
4. 次数和总时限至少给一个，两个都不限要显式声明；单次超时必给；睡完会超过总时限就不睡。检查：配零或负数启动失败；下游一直挂住时整体按时返回。
5. 间隔递增、封顶、带抖动。检查：到上限之前相邻间隔越来越长，之后不超过上限加抖动；多次运行的间隔不完全相同。
6. 不在数据库事务里、不持锁地调用和等待。检查：调用方法上没有事务注解。
7. 每条退出路径都把记录改成非「进行中」。检查：让每种异常各抛一次，没有记录停在进行中。
8. 停机能打断等待，之后不再发。检查：停机后下游收不到新请求。
9. 长连接：真正收到数据或稳住一段时间才清零。检查：连上就断，间隔仍越来越长。
10. 整条链路只有一层重试。检查：下游一直失败时，下游收到的次数等于这一层配的次数。

**验收办法**：用可控的假下游和注入的时钟。让它分别返回繁忙、参数错、超时、连接拒绝，数它收到几次请求、间隔多少；让它超时但其实做成了，看有没有做两遍；让进程在调用中途退出再启动。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 抖动在内核里只零星见到，这两处都没有列进第 4 节：IPv6 路由器请求（`net/ipv6/addrconf.c:4047` 的 `rfc3315_s14_backoff_update`）翻倍、带上限、带抖动，和 TCP 同在 `net/` 下，不增加家数；WireGuard 每次重发的是新生成的握手消息（`drivers/net/wireguard/send.c:34` 的 `wg_noise_handshake_create_initiation`），不是原样重发。另外启动时自动配置地址的 `net/ipv4/ipconfig.c:1248` 把起步 `timeout` 随机化，之后按比例加长。没有做过穷尽搜索。
- TCP、Ceph 缺归类步骤；SCSI、NVMe 缺间隔递增。
- `i2c` 的 `__i2c_transfer`（按 `adap->retries` 和 `adap->timeout`，`drivers/i2c/i2c-core-base.c:2257`、`:2265`）和 MMC 的 `mmc_wait_for_req_done`（`drivers/mmc/core/core.c:419` 的 `cmd->retries--`）有次数上限但不等待就重发（i2c 只重发返回 `-EAGAIN` 的，MMC 有错就重发），缺第 3 步，没有作为证据。
- NFSv4 每次重试是重新构造一次调用，不是同一个 RPC 报文重发；这一层靠协议语义（服务端回「稍后再来」表示还没做）保证安全。
- 结果不明先查、进程中途退出、多实例、事务这几条内核里都没有对应物，依据只有三页 Spring 例子，那些骨架「已编译，未运行」。
- 第 5 节 Java 示意没有编译过。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 20 处，其中 7 处是错（抖动并非只有 WireGuard 一处；限次数要的是 `softerr` 挂载不是 `soft`；NVMe 漏记第 6 步；i2c 其实有失败归类；USB HID 清零不止两处；间隔参数表里「必填」和「有缺省值」矛盾；硬规则 4 要求次数和总时限都给、与 R2 矛盾），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X07](https://github.com/amwtke/x-shape/blob/master/formal/X07-retry-and-escalate.md) 为本卡加了 46 条检查，查出的 4 处已回写，都在迁移新增的那一半：「用完后的处置只调一次」做不到，改成至少一次、处置可重复；落盘时次数在发出前记；总时限的起点和次数一起落盘；查到「没做过」时原请求可能还在路上。没有建模的：抖动、间隔递增的公式、长连接的清零。
