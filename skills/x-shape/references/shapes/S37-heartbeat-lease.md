<!-- 由 tools/build_skill.py 从 shapes/S37-heartbeat-lease.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S37-heartbeat-lease.md -->

# S37 心跳与租约（Heartbeat and Lease）

> **一句话**：长期存在的一方（客户端、节点、连接、持锁者、后台任务）要定期续约，或者留下「我还在往前走」的记号；框架自己周期检查，过了期限没动静的统一处置：收回它占的东西、把它摘下，或者报警。同一件事还有另外两种站位：被盯的一方自己定时去续，发现对方不认它了就重新登记，续不上就停手；盯着的一方不等报到，自己定时去探，连着几次探不通才摘，探通了再放回。
> **属于**：[X16 期限与心跳](X16-deadlines-and-heartbeats.md)｜**填补的空白**：—（同一构形下的另一个变体 S36 盯的是一次请求，本卡盯的是一个长期存在的对象）｜**证据**：等对方来续 7 个独立子系统（nfsd 租约、内核密钥、网络的三张老化表、时钟源看门狗、RCU 停滞检测、工作队列看门狗、sched_ext 看门狗）；自己去续 3 家（NFS 客户端、NVMe 主机端、看门狗设备框架）；主动去探 3 家（网络协议栈的 TCP、SCTP、邻居表合算一家，网卡绑定，CIFS），置信度 高
> **来源笔记**：2026-12-16 补勘：C05 补勘笔记第 2.7 节、第 4 节（乙）（丙）两类；候选 C05 小节的九处监控点对照表

## 1. 什么时候用

- 业务文档写「服务实例每隔几秒报一次心跳，超过一定时间没收到就从注册表里摘掉」。
- 写「拿到分布式锁的一方要定期续租，租期到了没续就自动释放，别人可以接着拿」。
- 写「登录会话一段时间没有操作就失效」，并且失效后要清掉会话占的东西。
- 写「批处理任务长时间没有进度就报警，或者自动重启」。
- 写「节点失联超过多少秒，就把它上面的工作迁走」，而且不能完全信节点自己报的时间。
- 写「长连接空闲太久就关掉」。
- 写「本服务启动后向中心登记，每隔几秒续一次；中心说不认识了就重新登记，一直续不上就别再接活」（站在被盯的一侧）。
- 写「定时挨个探渠道节点，连着几次探不通就不往那边发，探通了再用起来」（对方不会来报到，只能去问）。

**不适用的情况，以及容易混淆的构形**

- 盯的是**一次请求**：发出去了，多久没回就算超时，到点由实现者决定重发还是放弃：用 **S36 请求期限与超时处置**。区别在被盯的对象：S36 的对象随请求出生、随完成消失；S37 的对象长期在，靠续约或进展一直活着。
- 到期以后怎样把对象「摘下」才不伤到正在用它的人（先停止接新活，再等在途的做完）：看 **S15 两段式生命周期** 与 **S16 关闸排空**。S37 只管「发现过期」和「触发处置」，不管摘下的细节。
- 缓存里的一项数据到了有效期，下次用到时发现过期再重新加载：用 **S40 用时校验**。区别在谁发现：S40 是使用者用到时才查，没人用就不查；S37 是框架的检查者周期性地主动去找。
- 只是一个定时任务，到点做一件固定的事，不涉及「有没有动静」：不属于本构形。按时刻表一次次触发的看 [S57 按时刻表触发](S57-schedule-trigger.md)。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 被盯的一方登记进来，带一个有效期；或者不逐个登记，由框架给一个统一的阈值，对所有被盯者一视同仁。
2. 被盯的一方每次续约，或者每次有进展，框架保存的时间戳或计数就被刷新。
3. 检查者（定时器或后台线程）归框架持有，周期运行，不靠被盯的一方自觉来报告。
4. 是否过期，用框架自己的时钟、自己读到的记号和统一的阈值来判断；不采信被盯者自己报的时间。
5. 过期后的处置是统一的：回收它占的东西、把它摘下、降级，或者报警。
6. 处置和迟到的续约同时发生时，只认一个：摘下之前要复查「它是不是刚刚又被用上了」。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 有效期或阈值 | 多久没动静算过期；每个对象各一个，或者全局一个 | 是 | 无缺省 | 固定流程第 1、4 步 |
| 续约方式 | 主动续约，还是有进展就算；进展记号怎么读 | 是 | 无缺省 | 固定流程第 2 步 |
| 过期处置 | 回收什么、摘下什么、还是只报警 | 是 | 无缺省，必须显式选 | 固定流程第 5 步，已通过复查之后 |
| 豁免判定 | 哪些对象不参加老化（常驻的、正在被使用的） | 否 | 全部参加 | 固定流程第 4、6 步 |
| 宽限期 | 判定过期后到真正回收之间留多久 | 否 | 无宽限，立即处置 | 固定流程第 5 步之前 |
| 检查间隔 | 检查者多久巡一遍；按下一个到期点自己排下一次的不用给（见下面「检查节奏」） | 否 | 按阈值排一轮（nfsd、工作队列看门狗都是这样） | 固定流程第 3 步 |
| 续约应答处置（自己去续） | 续上、不认识、连不上各做什么 | 是 | 无缺省 | 每次续约返回时，框架按应答分派 |
| 探测函数与时限（主动去探） | 怎么问一次、多久算没回 | 是 | 时限无缺省 | 每个探测间隔 |
| 摘除门槛（主动去探） | 连续几次不通才摘 | 是 | 显式配置（内核各有缺省值） | 探测失败计数之后 |

### 设计旋钮

同一个构形在不同子系统里有两种取法，落地时先选这一个：

- **取法一，续约才算活着**（nfsd、内核密钥、网络的三张老化表）：对象带一个「最后一次用到」的时间戳或绝对到期时间，使用方每次用到就刷新（nfsd 的 `renew_client_locked`，`fs/nfsd/nfs4state.c:191`；conntrack 的 `__nf_ct_refresh_acct`，`net/netfilter/nf_conntrack_core.c:2097`）。过期后框架直接回收，没有留给实现者的「到期回调」，实现者只提供取值表和探测函数。
- **取法二，有进展就算**（时钟源、RCU、软锁、挂起任务、工作队列、sched_ext）：被盯者什么也不用「续」，只要在往前走就会顺手写一个进度戳或计数（工作队列池的 `last_progress_ts`，`kernel/workqueue.c:193`；挂起任务看上下文切换计数 `t->nvcsw`，`kernel/hung_task.c:105`）。检查者发现长时间没变就判停滞，处置多半是打印和可选的 panic。

两种取法之间还有四个具体的选择：

- **谁来喂**：对方主动做（续约）；被盯者顺带留下进度（进展）；框架拿另一个参照物去比（时钟源看门狗，`clocksource_watchdog`，`kernel/time/clocksource.c:424`）。
- **阈值从哪来**：全局统一（nfsd 的租期 `nn->nfsd4_lease = 90`，`fs/nfsd/nfs4state.c:4902`；工作队列 `wq_watchdog_thresh = 30`，`kernel/workqueue.c:7583`；软锁取 `watchdog_thresh * 2`，`get_softlockup_thresh`，`kernel/watchdog.c:630`）；每个对象各自带（conntrack 的 `__nf_ct_refresh_acct` 改写 `ct->timeout`，`net/netfilter/nf_conntrack_core.c:2097`；密钥的 `key->expiry`，`security/keys/gc.c:74`）；被盯者声明（sched_ext 的 `ops->timeout_ms`，缺省上限 `SCX_WATCHDOG_MAX_TIMEOUT`，`kernel/sched/ext.c:5160`、`kernel/sched/ext_internal.h:13`）。
- **过期后做什么**：回收（nfsd 的 `nfs4_laundromat`，`fs/nfsd/nfs4state.c:6922`；`gc_worker`，`net/netfilter/nf_conntrack_core.c:1513`；`br_fdb_cleanup`，`net/bridge/br_fdb.c:539`；`key_garbage_collector`，`security/keys/gc.c:178`）；降级或卸下（时钟源 `clocksource_change_rating(cs, 0)`，`kernel/time/clocksource.c:703`；sched_ext 的 `scx_exit(sch, SCX_EXIT_ERROR_STALL`，`kernel/sched/ext.c:2816`）；只报警（挂起任务打印并限次，`kernel/hung_task.c:243`，`sysctl_hung_task_panic` 才 panic）。
- **要不要先宽限**：nfsd 判定租约过期后，没有在用的客户端先标成 `NFSD4_COURTESY`（礼遇状态），不立刻清（`fs/nfsd/nfs4state.c:6828`）；其余多数立即处置。
- **检查节奏**：固定周期（工作队列看门狗每个 `thresh` 重挂一次，`mod_timer(&wq_watchdog_timer`，`kernel/workqueue.c:7760`）；按下一个到期点自己排下一次（`laundromat_main` 用 `nfs4_laundromat` 返回的 `t` 排自己，`fs/nfsd/nfs4state.c:7038`；sched_ext 每半个超时周期一次，`scx_watchdog_workfn`，`kernel/sched/ext.c:2828`）。

**站在哪一侧、谁先开口**（上面两种取法和四个选择都属于第一种）：

| 哪一种 | 谁先开口 | 固定流程六步对应什么 | 多出什么（框架持有） |
|---|---|---|---|
| 等对方来续 | 被盯者 | 就是上面六步 | 无 |
| 自己去续 | 自己（被盯者） | 1 向对方登记，拿到或报上有效期；2 定时发续约，成功才记下；3 续约定时器归框架；4 用本地时钟算离上次续成多久；5 重建身份、重置连接或自己停手；6 旧身份下的活不能接着算数：自己停手挡不住已经开工的那一步，靠身份做的写入要在写入处核对身份或代次（后半句迁移新增；完整做法见 [S56 代次隔离](S56-generation-fencing.md)） | 续约间隔明显短于有效期（R9、R10）；回答分开处理（R11）；被告知不认识了先重新登记（R12）；一直续不上自己停手（R13） |
| 主动去探 | 盯的一方 | 1 拿到名单，定间隔、时限、次数；2 收到回应就清零失败计数；3 探测定时器归框架；4 以自己发出、自己收到为准；5 摘下；6 探测结果和真实流量的结果改同一份状态，按发出先后分新旧，发得早、结论相反的作废（后半句迁移新增） | 每次探测到点就判、不无限等（R14）；连着几次不通才摘（R15）；摘下后接着探、通了放回（R16） |

有效期两边要用同一个数：NFS 客户端用服务端给的（`nfs4_set_lease_period` 收 `fsinfo->lease_time`，`fs/nfs/nfs4proc.c:5490`）；NVMe 由主机定，连接时把 `kato` 告诉对端（`drivers/nvme/host/fabrics.c:426`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X16-deadlines-and-heartbeats.md](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 纪元号校验和「同一次过期只处置一次」互相依赖，必须同时做对。纪元号怎么发、怎么比见 [S56 代次隔离](S56-generation-fencing.md) | 补充说明 |
| 检查者自己崩溃时要能认出「收回做了一半」并接着做完 | 落地时要定 |

**几个数之间要算得拢**。三种站位各有三四个时间参数，每个单看都合规，配在一起照样出事。

**等对方来续**（阈值、续约间隔、检查间隔、宽限期。阈值是框架定的，续约间隔是被盯的一方定的，两边得按同一对数来谈，不能各写各的）：

- 阈值要容得下连丢几次上报：`阈值 ≥ （容得下丢的次数 + 1） × 续约间隔 + 一次上报在路上可能多花的时间`。容得下几次要显式定，写 0 就是一个包都不许丢，公网或跨机房做不到。「有效期 15 秒、每 10 秒上报一次」看着还留了 5 秒，其实一次上报没到，下一次就是第 20 秒，健康的实例被摘掉，重新登记，再被摘，一直抖。要容得下丢一次，阈值得过 20 秒，还要再给上报路上的时间留一点；容得下丢两次就是 30 秒往上。
- 真摘掉的时刻不是阈值到点：按固定周期巡视的，从最后一次上报到真被处置，最坏是 `阈值 + 宽限期 + 检查间隔`（检查间隔就是检查者多久巡一遍，见上面「检查节奏」）。对外承诺「失联多少秒内摘掉」要按这个和算，不是按阈值算。按下一个到期点自己排下一次的那种没有最后这一项。
- 两头夹住：下限由第一条给，上限是业务能容忍的「失联多久必须摘掉」。夹不住说明上报太稀，先把续约间隔缩小，别去压阈值：压阈值换来的是把健康的实例摘下来。

**自己去续**（有效期、续约间隔、单次调用时限、余量。有效期是对方说了算的，自己只能照它推别的数）：

- 一样要扛得住丢几次：`（容得下丢的次数 + 1） × 续约间隔 + 余量 ≤ 有效期`。扛一次，就是 R9 那句「间隔小于有效期的一半」再往下留出余量。
- 单次时限不能把下一次挤掉：时限长过间隔时，挂住的那一次会把后面的续约堵在它后面，最坏不是两个间隔而是 `单次时限 + 续约间隔`，上面那条就不成立了。时限要短于间隔（硬规则 9）。
- 余量要盖住两边的钟走得不一样快的那点差，加上从判定停手到真的停手要花的时间。已经开工的那一步余量挡不住，那一段靠写入的地方核对身份或代次（硬规则 10）。
- 还有一条路是失败就快速再试，不等下一个间隔。内核的 NFS 客户端走的是这条：租期 90 秒，正常每 60 秒续一次，单看扛不住丢一次；下一次的时刻是拿 `cl_last_renewal`（上次续成的时刻）加三分之二租期算出来的（`fs/nfs/nfs4renewd.c:119`），续约没成功时它不往前走，算出来是负数，被 `5 * HZ` 的下限兜住（`:122`），于是失败后每 5 秒再试一次。走这条路就把重试的间隔算进上面的式子。

**主动去探**（探测间隔、单次时限、摘除门槛）：

- 从对方不应答到被摘下，最坏是 `摘除门槛 × 探测间隔 + 单次时限`（探测按固定间隔发出；改成等上一次回来再排下一次的，每一轮要按 `间隔 + 时限` 算），这段时间里发到它的请求都在白费。间隔 10 秒、门槛 3 次、时限 5 秒就是 35 秒。
- 想缩短只能减门槛或减间隔，代价是正常的抖动也会把好的摘掉：门槛就是为这个存在的（R15）。摘错了会被放回，但放回要等到下一次探通，至少还要一个间隔。

这几条式子，自己去续那两条在 [formal/X16](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md) 有穷举出的反例（`S37R_interval_two_thirds` 间隔取三分之二丢一次、`S37R_long_timeout` 时限长过间隔）；等对方来续和主动去探两侧只建模了定性的结论（有没有时限、门槛是不是一次），上面这几个时间上界没有建模，是照同一个道理推过来的，都算迁移新增。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 期限和阈值由框架保存，不由被盯的一方保存 | nfsd 的租期是服务端自己的 `nn->nfsd4_lease`（`fs/nfsd/nfs4state.c:4902`），过期线 `cutoff` 用服务端自己的 `ktime_get_boottime_seconds()` 算出（`fs/nfsd/nfs4state.c:6930`）；密钥的 `key_set_expiry` 把到期时刻存在对象上，由垃圾回收者读（`security/keys/gc.c:72`） | 仅约定 |
| R2 | 每次续约或有进展，必须刷新框架读得到的记号 | nfsd 的 `renew_client_locked` 把客户端挪到队尾并写 `cl_time`（`fs/nfsd/nfs4state.c:204-205`）；网桥学到同一地址时写 `fdb->updated`（`net/bridge/br_fdb.c:1016`）；工作者开始处理一批工作时写 `last_progress_ts`（`kernel/workqueue.c:3368`） | 没有类型或宏把「刷新」和「到期」配对，仅约定；`renew_client_locked` 上方注释写明要在 `client_lock` 下调用（`fs/nfsd/nfs4state.c:189`），注释本身不检查 |
| R3 | 检查者归框架持有，且自己排下一次 | `laundromat_main` 跑完后用返回值重排自己，`queue_delayed_work(laundry_wq, &nn->laundromat_work`（`fs/nfsd/nfs4state.c:7039`）；`gc_worker` 末尾 `queue_delayed_work`（`net/netfilter/nf_conntrack_core.c:1648`）；`wq_watchdog_timer_fn` 末尾 `mod_timer`（`kernel/workqueue.c:7760`） | 仅约定 |
| R4 | 是否过期用框架自己读到的记号判断，不采信被盯者自报的时间 | 挂起任务看的是内核自己维护的上下文切换计数，计数变了才刷新 `last_switch_time`（`switch_count != t->last_switch_count`，`kernel/hung_task.c:125`）；时钟源看门狗拿另一个时钟做参照（`clocksource_watchdog`，`kernel/time/clocksource.c:424`） | 仅约定 |
| R5 | 摘下之前必须复查「它是不是刚又被用上」，复查与续约互斥 | nfsd：有在用的 rpc 就返回 `nfserr_jukebox`，不摘（`mark_client_expired_locked`，`fs/nfsd/nfs4state.c:2486`，`:2493`）；conntrack：先 `refcount_inc_not_zero` 再 `nf_ct_should_gc`（`net/netfilter/nf_conntrack_core.c:717`、`:723`）；网桥：持 `hash_lock` 再看 `hlist_unhashed`（`net/bridge/br_fdb.c:573`）；邻居表：持 `write_lock` 并复查 `NUD_IN_TIMER`（`net/core/neighbour.c:1112`、`:1118`） | 靠锁和引用计数这些原语，哪一家漏了没有人拦；仅约定 |
| R6 | 豁免类要在检查者里显式写出来 | 网桥静态项不老化（`test_bit(BR_FDB_STATIC`，`net/bridge/br_fdb.c:556`）；邻居表跳过 `NUD_PERMANENT`（`net/core/neighbour.c:1011`）；nfsd 有活跃用户的客户端不摘（见 R5）；挂起任务只看不可中断睡眠的任务（`task_is_hung`，`kernel/hung_task.c:105` 起的判断） | 仅约定 |
| R7 | 处置是固定的，不由被盯者临场决定；只报警的处置也要有开关 | RCU 停滞只打印，`sysctl_panic_on_rcu_stall` 才 panic（`kernel/rcu/tree_stall.h:162` 的 `panic_on_rcu_stall`）；软锁 `softlockup_panic`（`kernel/watchdog.c:365`）；挂起任务 `sysctl_hung_task_panic`（`kernel/hung_task.c:243`） | 仅约定 |
| R8 | 阈值要容得下连丢几次上报，不是只大过一个续约间隔加余量：`阈值 ≥ （容得下丢的次数 + 1） × 续约间隔 + 一次上报在路上可能多花的时间`，容得下几次要显式定；对外承诺「失联多少秒内摘掉」按 `阈值 + 宽限期 + 检查间隔` 算（迁移新增，式子和例子见第 2 节「几个数之间要算得拢」） | 内核里是各子系统各自选的常数：nfsd 租期 90 秒、检查者按租期的整数倍排期（`nn->nfsd4_lease`，`fs/nfsd/nfs4state.c:4902`；`new_timeo = nn->nfsd4_lease`，`:6931`）；sched_ext 每半个 `scx_watchdog_timeout` 周期查一次（`kernel/sched/ext.c:2841`） | 迁移新增：内核里没有统一检查，业务里要在 `build()` 时按这个式子检查。nfsd 的 90 秒配 NFS 客户端的 60 秒，按式子只够丢 0 次，这一对数靠的是客户端失败后每 5 秒快速再试（见 R9），不是靠阈值留出的余量 |
| R9 | 自己续的一侧，续约间隔从有效期推出，明显短于有效期；连不上只等下一轮的写法，间隔要小于有效期的一半（后半句迁移新增，形式检查得出：取三分之二时丢一次就过期） | NFS 按 `(2 * clp->cl_lease_time) / 3` 排下一次（`fs/nfs/nfs4renewd.c:119`），算出来不足 5 秒按 `5 * HZ` 排（`fs/nfs/nfs4renewd.c:122`），所以有效期很短时间隔不一定明显短于它；这个下限还有个更常用到的作用：那一行算的是「上次续成的时刻加三分之二租期」减去现在，而续约没成功时「上次续成的时刻」不往前走（失败走 `nfs4_schedule_lease_recovery` 提前返回，不调 `do_renew_lease`，`fs/nfs/nfs40proc.c:99`），算出来是负数，被下限兜成 5 秒，于是失败后每 5 秒再试一次，90 秒租期配 60 秒间隔靠的是这个，不是靠间隔留出的余量；NVMe 取 `ctrl->kato * HZ / 2`（`drivers/nvme/host/core.c:1308`，开了 TBKAS 再减半），对端按整个 `ctrl->kato * HZ` 计时（`drivers/nvme/target/core.c:424`）；看门狗框架取 `hw_heartbeat_ms / 2`（`drivers/watchdog/watchdog_dev.c:115`） | 仅约定 |
| R10 | 续约生效的起点按发出时刻记，只往前不往后 | NFS 发请求前记 `data->timestamp = jiffies`（`fs/nfs/nfs40proc.c:131`），成功后交给 `do_renew_lease`（`:104`），后者只在 `time_before` 成立时更新（`fs/nfs/nfs4proc.c:756`）。这是 4.0 的续约路径；有会话的版本改走 `nfs41_proc_async_sequence`（`fs/nfs/nfs4proc.c:9420`），本卡没有跟；NVMe 排下一次时从 `delay` 里减掉往返时间 `rtt`（`drivers/nvme/host/core.c:1349`） | 仅约定 |
| R11 | 续约的回答分开处理：续上、身份没了、暂时连不上 | NFS 对 `NFS4ERR_STALE_CLIENTID` 和 `NFS4ERR_EXPIRED` 走两种回收（`fs/nfs/nfs4state.c:1811`、`:1815`）；`ETIMEDOUT` 只再置 `NFS4CLNT_CHECK_LEASE`，留给状态管理线程再查一遍，不走回收（`fs/nfs/nfs4state.c:1916-1917`） | 仅约定 |
| R12 | 被告知不认识了，先重新建立身份，再做别的 | NFS 状态管理线程见 `NFS4CLNT_LEASE_EXPIRED` 就调 `nfs4_reclaim_lease` 然后 `continue`（`fs/nfs/nfs4state.c:2541`、`:2544`、`:2547`），后面的会话与状态回收要等它过去 | 运行时：由这一个循环的判断顺序保证 |
| R13 | 续不上不能当没事：重置或停手；替别人续的，别人不动了也要停 | NVMe 保活请求发不出就 `nvme_reset_ctrl`（`drivers/nvme/host/core.c:1394`），超时未回由传输层超时处理，TCP 传输在控制器处于 `NVME_CTRL_LIVE` 时（`drivers/nvme/host/tcp.c:2653`）调 `nvme_tcp_error_recovery`（`drivers/nvme/host/tcp.c:2675`）；看门狗框架在用户态没启动它且过了 `watchdog_past_open_deadline` 后不再代喂（`drivers/watchdog/watchdog_dev.c:214`；没配 `open_timeout` 就没有这个期限，`:72-73`），已启动、超时长过硬件上限（`max_hw_heartbeat_ms`，`:79`）而用户态不再喂时，算出的下次时刻不大于零就不再排定时器（`watchdog_update_worker` 里的 `hrtimer_start` 只在 `t > 0` 时调，`drivers/watchdog/watchdog_dev.c:136`） | 仅约定。「离上次续成超过有效期减余量就自己停手」是迁移新增（例子页 [选一台当主](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-hold-leadership.md) 规则 4） |
| R14 | 一次探测不无限等：最迟到下一轮，上一次还没回音就记一次不通 | TCP 发出后按 `keepalive_intvl_when` 等下一轮（`net/ipv4/tcp_timer.c:844`）；邻居表按 `RETRANS_TIME` 排下一次（`net/core/neighbour.c:1162`）；SCTP 按 `sctp_transport_timeout` 排下一次（`net/sctp/transport.c:781`），到点时上一个仍带 `hb_sent` 就记一次错（`net/sctp/sm_sideeffect.c:575`） | 仅约定。内核这三家的「时限」就是到下一轮为止，网卡绑定和 CIFS 连单次的判定也没有、只看累计多久没收到（见第 4 节的表）；「每次探测另有短于间隔的时限、启动时校验」是迁移新增（[定时探活](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-active-probe.md) 规则 2） |
| R15 | 连着几次不通才摘，通一次清零 | TCP 缺省到 `keepalive_probes` 次才断（`net/ipv4/tcp_timer.c:836`；设了 `icsk_user_timeout` 就改按时间，`:827`、`:832`），收到确认把 `icsk_probes_out` 清零（`net/ipv4/tcp_input.c:4360`）；SCTP 超过 `pathmaxrxt` 才置 DOWN（`net/sctp/sm_sideeffect.c:601`），收到心跳回应清 `error_count`（`:775`）；邻居表 `probes` 到 `neigh_max_probes` 才失败（`net/core/neighbour.c:1166`）；网卡绑定容忍 `missed_max` 个周期（`drivers/net/bonding/bond_main.c:3641`） | 仅约定 |
| R16 | 摘下若是暂时的，摘下后照样探，通了放回 | SCTP 只要整条连接的错误数还没到 `max_retrans`（`net/sctp/sm_statefuns.c:1050`，到了就整条拆掉），不管路径摘没摘都排 `SCTP_CMD_HB_TIMER_UPDATE`（`:1082`），`SCTP_INACTIVE` 的路径收到回应置回 `SCTP_TRANSPORT_UP`（`net/sctp/sm_sideeffect.c:796-798`）；网卡绑定对非 UP 的口一收到包就提议 `BOND_LINK_UP`（`drivers/net/bonding/bond_main.c:3599`）；主备模式有当前主口时，探测只从主口发（`bond_send_validate`，`:3763`） | 仅约定。反面：TCP 超限直接 `tcp_write_err` 关连接（`net/ipv4/tcp_timer.c:839`），没有放回 |
| R17 | 已有别的往来证明活着，就不必另发；前提是这些往来的成败也记进同一份状态，或只在近期成功过时才省（前提是迁移新增，形式检查得出） | CIFS 近期收过回应就跳过回声（`server->lstrp + server->echo_interval`，`fs/smb/client/connect.c:629`）；TCP 有在途数据（`packets_out`）不探（`net/ipv4/tcp_timer.c:821`）；NVMe 开了 TBKAS 且见过完成（`comp_seen`）就只重排（`drivers/nvme/host/core.c:1381`） | 仅约定 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S37-heartbeat-lease.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S37-heartbeat-lease.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| nfsd 租约（取法一） | `nfs4_laundromat`（`fs/nfsd/nfs4state.c:6922`），由 `laundromat_main` 周期调用（`:7031`） | 租期长度 `nfsd4_lease`；没有到期回调 | 笔记未计数 | `state_expired(lt, clp->cl_time)`（`fs/nfsd/nfs4state.c:6823`） |
| 内核密钥（取法一） | `key_garbage_collector`（`security/keys/gc.c:178`） | 每个密钥的到期时刻，由 `key_set_expiry` 写入 | 笔记未计数 | `security/keys/gc.c:72` |
| 网络的三张老化表（取法一） | conntrack 的 `gc_worker`（`net/netfilter/nf_conntrack_core.c:1513`）；邻居表的 `neigh_timer_handler`（`net/core/neighbour.c:1104`）；网桥的 `br_fdb_cleanup`（`net/bridge/br_fdb.c:539`） | 每协议的超时取值、邻居的探测函数；到期处置固定 | 三处同属 net，合起来只算一家 | `__nf_ct_refresh_acct`（`net/netfilter/nf_conntrack_core.c:2097`）、`f->updated`（`net/bridge/br_fdb.c:554`） |
| 时钟源看门狗（取法二） | `clocksource_watchdog`（`kernel/time/clocksource.c:424`） | 无；被盯的时钟源只提供读数 | 笔记未计数 | `kernel/time/clocksource.c:205`（`cs->flags \|= CLOCK_SOURCE_UNSTABLE`）、`:703` |
| RCU 停滞检测（取法二） | `check_cpu_stall`（`kernel/rcu/tree_stall.h:772`） | 无；阈值是内核参数 | 笔记未计数 | `kernel/rcu/tree_stall.h:210`（`jiffies_stall`） |
| 工作队列看门狗（取法二） | `wq_watchdog_timer_fn`（`kernel/workqueue.c:7675`） | 无；工作池带进度戳 | 笔记未计数 | `kernel/workqueue.c:193`（`last_progress_ts`） |
| sched_ext 看门狗（取法二） | `scx_watchdog_workfn`（`kernel/sched/ext.c:2828`） | BPF 调度器声明的 `timeout_ms`；处置固定为卸载 | 笔记未计数 | `scx_exit` 的 `SCX_EXIT_ERROR_STALL`（`kernel/sched/ext.c:2816`）、`scx_disable_workfn`（`kernel/sched/ext.c:4358`） |

另有软锁（`is_softlockup`，`kernel/watchdog.c:719`）和挂起任务（`check_hung_task`，`kernel/hung_task.c:226`）也是取法二，与上面的 RCU 同属内核核心，没有单独列行。

**自己去续**和**主动去探**的实例：

| 子系统 | 引擎在哪 | 扩展点是什么 | 证据 |
|---|---|---|---|
| NFS 客户端（续） | `nfs4_renew_state`（`fs/nfs/nfs4renewd.c:55`） | 按协议小版本填的 `sched_state_renewal`（`fs/nfs/nfs4proc.c:10441`、`fs/nfs/nfs40proc.c:367`） | 离上次续约超过 `lease/3` 才带超时标记（`time_after`，`fs/nfs/nfs4renewd.c:75`） |
| NVMe 主机端（续） | `nvme_keep_alive_work`（`drivers/nvme/host/core.c:1372`） | 传输层的请求超时处理（如 `nvme_tcp_timeout`，`drivers/nvme/host/tcp.c:2640`） | 主机在连接时把 `kato` 告诉对端（`drivers/nvme/host/fabrics.c:426`）；对端过期调 `nvmet_ctrl_fatal_error`（`drivers/nvme/target/core.c:413`） |
| 看门狗设备框架（续） | `watchdog_ping_work`（`drivers/watchdog/watchdog_dev.c:217`） | 驱动的 `ping`，没有就用 `start`（`:163`、`:167`） | 硬件是盯的一方；用户态还没打开、或要的超时长过硬件上限时框架替喂（`watchdog_need_worker`，`drivers/watchdog/watchdog_dev.c:76`） |
| TCP 保活（探） | `tcp_keepalive_timer`（`net/ipv4/tcp_timer.c:779`） | 空闲多久、间隔、次数三个值，次数缺省 `TCP_KEEPALIVE_PROBES`（`include/net/tcp.h:181`） | 空闲满 `keepalive_time_when` 才开始探（`net/ipv4/tcp_timer.c:826`） |
| SCTP 心跳（探） | `sctp_generate_heartbeat_event`（`net/sctp/sm_sideeffect.c:366`） | 每条路径的 `pathmaxrxt`，缺省 `max_retrans_path = 5`（`net/sctp/protocol.c:1326`） | 上一个心跳未确认（`hb_sent`）才记一次错（`net/sctp/sm_sideeffect.c:575`） |
| 邻居表（探） | `neigh_timer_handler`（`net/core/neighbour.c:1104`） | 协议的 `solicit`（`:1097`） | 有流量用到才探；进入 `NUD_PROBE` 时计数归零（`net/core/neighbour.c:1153`、`:1155`） |
| 网卡绑定 ARP 监控（探） | `bond_activebackup_arp_mon`（`drivers/net/bonding/bond_main.c:3829`） | `arp_interval` 和 `missed_max`（缺省 `params->missed_max = 2`，`:6422`） | 先查 `bond_ab_arp_inspect`，再发 `bond_ab_arp_probe`（`:3841`、`:3856`） |
| CIFS 回声（探） | `cifs_echo_request`（`fs/smb/client/connect.c:614`） | 各协议版本的 `echo`（`:632`） | 超过 `3 * server->echo_interval` 没回应就重连（`fs/smb/client/connect.c:705`、`:709`） |

| 自己去续 | 间隔短于有效期 | 回答分类处理 | 不认识了重新登记 | 续不上自己停或重置 |
|---|---|---|---|---|
| NFS 客户端 | 是 | 是 | 是 | 未读到按时限自停的机制 |
| NVMe 主机端 | 是 | 否：`nvme_keep_alive_end_io` 不按应答种类分支 | 重置控制器时重连，本卡没跟完 | 是（超时、发不出） |
| 看门狗框架 | 是 | 不适用：`ping` 只回错误码 | 不适用 | 是（停止代喂） |

| 主动去探 | 单次到点就判 | 连续几次才摘 | 摘后接着探 | 通了放回 |
|---|---|---|---|---|
| TCP | 是（到下一轮） | 是 | 否（关连接） | 否 |
| SCTP | 是（到下一轮） | 是 | 是 | 是 |
| 邻居表 | 是（到下一轮） | 是 | 一般否：下次有流量才重新解析（`__neigh_event_send`）；`NTF_MANAGED` 项由 `neigh_managed_work` 定时再探 | 重新解析成功后 |
| 网卡绑定 | 没有单次的，按周期看累计 | 是 | 部分：有当前主口时不往摘掉的备口单独发，靠它还能收到包 | 是 |
| CIFS | 没有单次的，只看累计 | 是（三个间隔） | 否：转去重连（`cifs_reconnect`） | 重连成功后 |

**每家是否走完共同流程**（这张表只看「等对方来续」的 7 家；取法二没有「登记」和「回收」，所以第 1、5、6 步是另一种读法，见第 8 节）：

| 子系统 | 1 期限 | 2 刷新 | 3 框架检查者 | 4 框架时钟判断 | 5 统一处置 | 6 与续约互斥 |
|---|---|---|---|---|---|---|
| nfsd | 是（租期） | 是 | 是 | 是 | 是（回收） | 是 |
| 内核密钥 | 是（`expiry`） | 部分：到期时刻由持有者重设，不是每次使用都刷新 | 是 | 是 | 是（回收） | 未读到 |
| 网络老化表 | 是 | 是 | 是 | 是 | 是（回收） | 是 |
| 时钟源 | 阈值常量 | 不适用：用参照物比 | 是 | 是 | 是（降级） | 不适用 |
| RCU | 阈值参数 | 是 | 是 | 是 | 只报警 | 不适用 |
| 工作队列 | 阈值 30 秒 | 是 | 是 | 是 | 只报警 | 不适用 |
| sched_ext | 声明的 `timeout_ms` | 是 | 是 | 是 | 是（卸载） | 不适用 |

取法一的三家六步全满足（密钥第 2 步、第 6 步例外，写在第 8 节）；取法二的四家满足第 2 到第 5 步，第 1 步以阈值代替登记，第 6 步不出现。

### 最小真实示例

`fs/nfsd/nfs4state.c:6821-6829`（`state_expired`、`NFSD4_COURTESY`），检查者扫过每个客户端，只有这几行由构形决定：

```c
		if (clp->cl_state == NFSD4_EXPIRABLE)
			goto exp_client;
		if (!state_expired(lt, clp->cl_time))
			break;
		if (!atomic_read(&clp->cl_rpc_users)) {
			if (clp->cl_state == NFSD4_ACTIVE)
				atomic_inc(&nn->nfsd_courtesy_clients);
			clp->cl_state = NFSD4_COURTESY;
		}
```

由构形决定的：过期判断（`state_expired`，用框架自己的 `lt` 和客户端的 `cl_time`）、按续约顺序排队所以第一个没过期就可以 `break`、对没有在用的客户端先给宽限（`NFSD4_COURTESY`）。后面的 `mark_client_expired_locked` 才做最终复查。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「实例每 N 秒上报心跳」「锁要定期续租」 | 一个 `renew(id)` 入口，由框架暴露；只刷新时间戳，不做别的 |
| 「超过 M 秒没动静算失联」「租期 M 秒」 | `Lease` 常量：有效期、宽限期；或者全局阈值 |
| 「会话有操作就算活着」「任务有进度就算活着」 | 进展记号函数 `Instant lastProgress(Subject s)`，由框架定期读 |
| 「失联就摘下」「租期到了自动释放」「长时间没进度就报警」 | 过期处置：枚举 `RECLAIM`、`DETACH`、`ALERT`，再加一个处置函数 |
| 「正在执行的不能被摘」「常驻的不老化」 | 豁免判定扩展点 |
| 「摘下之前再给一段缓冲」 | 宽限期，单独一个常量 |

### 落地草图

示意，不是定稿 API。

```java
LeaseWatch<Session> sessions = LeaseWatch.<Session>builder("登录会话")
    .ttl(Duration.ofMinutes(30))                       // 有效期，框架保存
    .renewBy(Renewal.ON_ACTIVITY)                      // 有操作就算续约
    .checkEvery(Duration.ofSeconds(30))                // 检查者归框架持有
    .exempt(s -> s.hasRunningRequest())                // 在用的不摘
    .grace(Duration.ofSeconds(60))                     // 先宽限，再处置
    .onExpire(Disposal.RECLAIM, s -> s.releaseResources())
    .build();            // 缺 ttl、缺处置、ttl 不大于检查间隔都抛异常；按固定间隔续约的还要给「容得下丢几次」，并照它核对 ttl
sessions.register(session);
sessions.renew(session.id());        // 业务只在这里喂；过期判断不在业务里
```

### 定义构建期应检查的规则

- 必须给出有效期（或全局阈值）、续约方式、过期处置，缺一抛异常（R1、R7）。
- 过期阈值必须大于检查间隔，也必须按「容得下连丢几次上报」算：`阈值 ≥ （容得下丢的次数 + 1） × 续约间隔 + 一次上报在路上可能多花的时间`；容得下几次由定义给出，不给就不让 build（R8，迁移新增）。
- 处置只能从枚举里选一种；选 `RECLAIM` 时必须提供释放函数，选 `ALERT` 时必须说明报到哪里（R7）。
- 过期判断读的是框架自己的时钟和自己记下的时间戳；定义里不接受「被盯者自报的时间」作为输入（R4）。
- 摘下前的复查（有没有刚刚续约、有没有正在被使用）由引擎内置，业务只能补充豁免判定，不能关掉（R5、R6）。
- 检查者由引擎创建和启停，定义里没有「自己起线程检查」的入口（R3）。

### 典型场景

- 服务注册中心：实例按固定间隔续约，注册中心的检查者超过「阈值 + 宽限」没收到就摘下，阈值用注册中心自己的收到时间算，不用实例报上来的时间（覆盖分析 K6-44）。
- 选主或分布式锁：持有者在租期内续约，续不上就视为丢失，必须先自己停手，别人才能接手；续约失败的处置要和「迟到的续约」只认一个（覆盖分析 K5-44）。
- 批处理的进度期限：任务每处理一批就更新进度戳，检查者发现超过期限没动，就把任务标成卡住并报警（覆盖分析 K6-41）。

## 6. 与其它构形的关系

- **MyLuncher**：责任链是一次请求从头走到尾，不盯长期对象。心跳的检查者可以做成一条链，每个环节管一类对象，但各环节的处置仍是统一的。
- **statemachine**：被盯对象的「活跃、宽限、已过期、已回收」是一台状态机；S37 的过期事件是驱动它的一个事件。nfsd 的 `NFSD4_ACTIVE`、`NFSD4_COURTESY`、`NFSD4_EXPIRABLE` 就是这样（`fs/nfsd/nfs4state.c:6821-6828`）。
- **pipeliner**：数据流里「很久没有数据到达」可以当作进展记号，用取法二。
- **S36 请求期限与超时处置**：S36 盯一次请求，请求完成就撤销期限；S37 盯一个长期的对象，靠续约一直活着。判别办法：被盯的东西有没有「完成」这个终点。有，用 S36；没有，只有「还在不在」，用 S37。网卡发送看门狗是两者的桥（`dev_watchdog`，`net/sched/sch_generic.c:500`，用进度戳判停滞，再调实现者的函数），本卡不收。
- **S15 两段式生命周期、S16 关闸排空**：S37 发现过期之后，对象怎样安全地摘下（先停接新活、再等在途的做完）归它们管。nfsd 的做法是先标 `NFSD4_COURTESY`，再 `mark_client_expired_locked`（`fs/nfsd/nfs4state.c:2486`），这两步对应了排空前的宽限。
- **S40 用时校验**：S40 是使用者用到缓存项时才发现过期，没人用就一直留着；S37 有框架的检查者主动找。两者常一起用：有检查者定期清，使用时再校验一遍。
- **S12 升级阶梯**：只报警的处置不够时，可以接 S12，从报警升到降级再到摘下。
- **[S45 熔断与回退](S45-circuit-breaker.md)**：熔断看真实调用连着失败后先不调；主动去探是另发探测。两张卡在「探通了放回」这一段接在一起，同一个对象只留一份健康状态。
- **S48 并发名额**：多台只许一台跑时，占位要带期限；持有者一侧照本卡「自己去续」续租、续不上停手，名额本身的发放和归还归 S48。
- **S56 代次隔离**：写入处核对代次时，号怎么发、怎么比、被拒后怎么办见 [S56 代次隔离](S56-generation-fencing.md)。
- **S57 按时刻表触发**：只是到点做事的定时任务看 [S57 按时刻表触发](S57-schedule-trigger.md)。

## 7. 给 coding agent 的约束

**选型判据**：被盯的是一个长期存在的对象，没有「完成」这个终点；它要么定期续约，要么在往前走时留下记号；框架要自己周期检查，过了期限统一处置。你是被盯的那个、要靠定时续约保住身份，选「自己去续」；对方不会来报到、只能去问，选「主动去探」。

**硬规则**

1. 期限、阈值和过期判断只放在引擎里，禁止业务代码自己写「定时器加比较时间」。检查：搜索业务代码里的 `schedule`、`Timer`、`Instant.now()` 与过期比较同时出现。
2. 过期判断只读引擎自己记下的时间戳和引擎的时钟，禁止采信被盯者自报的时间。检查：续约入口的参数里没有时间。
3. 续约入口只刷新记号，不做业务动作；业务动作放在过期处置函数里。
4. 过期处置必须显式选一种（回收、摘下、报警），没有缺省。
5. 摘下或回收之前，引擎必须复查续约和使用情况，且复查与续约互斥（同一把锁或引用计数）。检查：并发测试，见下。
6. 阈值按「容得下连丢几次上报」算，不是只大过一个续约间隔加余量：`阈值 ≥ （容得下丢的次数 + 1） × 续约间隔 + 一次上报在路上可能多花的时间`，容得下几次要显式定，build 时检查。对外承诺「失联多少秒内摘掉」用的是 `阈值 + 宽限期 + 检查间隔` 这个和，不是阈值。两头夹不住就缩小续约间隔，不要压阈值（迁移新增，式子和例子见第 2 节「几个数之间要算得拢」）。
7. 豁免对象由豁免判定扩展点声明，禁止在处置函数里用 `if` 跳过。
8. 只报警的处置，必须写明报给谁、报多少次；重复报警要限次。
9. 自己去续：间隔由有效期推出（连不上只等下一轮的，间隔小于有效期的一半），单次调用时限短于间隔（这条时限是迁移新增，[登记后定时续约](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-register-and-renew.md) 规则 1），build 时检查；起算用发出时刻和单调时钟。四个数要一起算得拢：`（容得下丢的次数 + 1） × 间隔 + 余量 ≤ 有效期`（前面「小于有效期的一半」是容得下丢一次、不留余量时的说法）；时限长过间隔时，挂住的那一次会把后面的续约堵在它后面，最坏变成 `单次时限 + 间隔`，这条就不成立了。改成失败不等下一个间隔、马上再试的，把重试间隔代进式子（迁移新增，见第 2 节「几个数之间要算得拢」）。
10. 自己去续：回答用枚举（续上、不认识、连不上；对方能把你停用的，再加一种「被停用」：不重新登记，只照常续约，等解除；得知被停用当下就停靠身份才能做的活，不等超时），连不上不当成已被摘；超过「有效期减余量」没续上，靠身份才能做的活停手，这个判断按自己的钟独立走，不能只写在续约的回调里：挂住的那一次既不回成功也不回失败，回调根本不会被叫到（这半句迁移新增）；停手挡不住已经开工的那一步，靠身份做的写入在写入处核对身份或代次（迁移新增）。号怎么发、怎么比、被拒后怎么办见 [S56 代次隔离](S56-generation-fencing.md)。
11. 主动去探：时限短于间隔、摘除门槛必须显式给；摘掉的对象照样探，全部摘光时明确报错，不偷偷退回全名单（后一句迁移新增，[定时探活](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-active-probe.md) 规则 7）；探测和真实请求改同一份状态时按发出先后分新旧，发得早、结论相反的结果作废；拿别的往来代替探测，前提是它的成败也记进这份状态（这两句迁移新增）。三个数定下来就能算出「对方真不应答了，最晚多久被摘下」：`门槛 × 间隔 + 单次时限`，这个数要和业务能容忍的时间对得上；想缩短只能减门槛或减间隔，代价是正常的抖动也会把好的摘掉（迁移新增，见第 2 节「几个数之间要算得拢」）。

**验收办法**

- 注册一个对象，不续约，断言在「阈值加宽限期」之后、「阈值加宽限期加检查间隔」之内被处置，且只被处置一次。对外承诺过「失联多少秒内摘掉」的，用承诺的那个数再验一遍上界。
- 按配置的「容得下丢的次数」连丢那么多次上报，断言对象没被摘；再多丢一次，断言被摘。
- 在阈值附近让续约和检查者并发执行一千次，断言每次要么被保住，要么被处置，不会出现「已处置却又被续上」。
- 注册一个有豁免的对象，断言过期后不被处置，豁免解除后下一轮被处置。
- 把检查者的时钟拨快，断言不采信被盯者自报的时间。
- 取法二：让被盯者持续有进展，断言不会报警；停止进展，断言在阈值后报警一次并限次。
- 自己去续：让续约挂住，断言有效期到之前本地已停手（这条要在没有任何回调被叫到的情况下成立）；让对方回「不认识」，断言先重新登记；让续约抛一次错，断言下一次照常发；让续约连着失败「容得下的次数」次，断言身份还在、活照常做。
- 主动去探：门槛为 2 时单次抖动不摘、连着两次才摘；恢复后自动放回；让一个探测挂住，断言到时限返回且不拖住别的对象；从对方停止应答算起，断言摘下的时刻不晚于「门槛乘间隔加单次时限」。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不符，已按源码写**：（1）补勘笔记把网桥静态项的豁免放在 `net/bridge/br_fdb.c:556`，源码核对属实；但笔记写的网桥「刷新」位置是 `:410`，实际是新建项时初始化 `fdb->updated`（`net/bridge/br_fdb.c:410`），每次学到地址时的刷新在 `:1016`，本卡用后者。（2）线索说密钥「续约才算活着」。源码里 `key_set_expiry` 只设置到期时刻（`security/keys/gc.c:72`），不是每次使用都刷新，所以密钥只算部分满足第 2 步；它归取法一是因为检查者是框架、处置是固定回收。
- **取法二与共同流程的出入**：第 2 节的六步里，第 1 步（登记并带有效期）和第 6 步（处置与迟到的续约只认一个）对取法二不成立或不出现：时钟源、RCU、软锁、挂起任务、工作队列、sched_ext 没有逐个登记，只有全局阈值；处置是打印或卸载，没有「迟到的续约」要对抗。这不是写错了，是两种取法的差别，已在第 2 节「设计旋钮」讲明。
- 密钥垃圾回收里「摘下前复查」没读到专门的机制，第 4 节第 6 步写「未读到」。
- 邻居表的 `neigh_timer_handler`（`net/core/neighbour.c:1104`）是每项一个定时器，网桥和 conntrack 是整表扫描，只读了入口和复查位置，没有逐行跟完处置。
- 规模计数一律没有重跑，第 4 节写「笔记未计数」。
- mac80211 的连接监视只算半家，没有列入第 4 节。硬件看门狗框架、NFS 客户端续租与 NVMe 保活是「续约的一方」，列在第 4 节「自己去续」里，不计入「等对方来续」的 7 家。
- 业务侧的 `LeaseWatch` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
- **2026-12-25 补了两种角色**（自己去续、主动去探）。有内核证据的是 R9 到 R17 表里点到源码的部分；迁移新增的是：按「有效期减余量」自己停手（R13 后半）、探测时限短于间隔并启动时校验（R14 后半）、续约单次时限短于间隔（硬规则 9；内核里 NVMe 给保活请求的时限是整个 `kato`，`drivers/nvme/host/core.c:1399`）、第 7 节硬规则 9 到 11 里的 build 检查与全部摘光时的做法、第 5 节没有为这两种写新草图（看两张例子页）。偏弱处：NVMe 保活回错误（非超时）之后的处理本卡没有跟完；SCTP 的路径摘下不等于连接断开，整条连接另有 `max_retrans` 门槛。本轮引用写作时回源并过脚本，独立核对见下。
  独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 11 处，其中 3 处是错（网卡绑定主备模式下摘掉的备口并不照样单独探；SCTP 的退避加倍被当成单次探测时限；续约单次时限漏标迁移新增），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。 之后构形页复核和走读页核对又指出 5 处说得不够准的（R9 漏了 NFS 的 5 秒下限；R10 只有 4.0 路径的证据；R11「下次再查」的说法；R14 和第 4 节实例表不一致，已改成「不无限等，最迟到下一轮」；R16 的「没超过」应为「没到」），已回源改正。走读页同日补了第 6、7 两节（NFS 客户端续约、TCP 保活），另一位独立核对查出 7 处，其中 1 处是错，已改。
  形式检查（[formal/X16](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md)）为这两种站位加了 26 条，查出的 5 处已回写，都标了迁移新增：R9 的「明显短于」给了数（连不上只等下一轮的，间隔小于有效期一半）；自己停手挡不住已经开工的那一步，写入处要核对身份或代次；被停用要当下停手；探测和真实请求的结果要按发出先后分新旧（先后怎么算是本卡定的约定：发得早、回得晚的成功回应，实际可能反映更新的状况）；拿别的往来代替探测要有前提（R17）。没有建模的：两边时钟快慢不同、续约方进程重启、替别人续、多实例，见那一页末尾。
- **2026-12-28 补了参数之间的约束**：原来三种站位的时间参数各管各的，几个数单看都合规、配在一起出事的情形卡上没写。第 2 节表后加了「几个数之间要算得拢」，给出四个式子：阈值要容得下连丢几次上报（R8 原来只写「大于续约间隔再加抖动余量」，挡不住「有效期 15 秒、每 10 秒上报一次」这种配法，丢一个包就摘掉健康的实例）；真摘掉的时刻是阈值加宽限期加检查间隔，不是阈值到点；自己去续的四个数要满足 `（容得下丢的次数 + 1） × 间隔 + 余量 ≤ 有效期`，时限长过间隔时最坏变成时限加间隔；主动去探从不应答到被摘最晚是门槛乘间隔加单次时限。R8、第 5 节构建期规则和落地草图、第 7 节硬规则 6、9、10、11 与验收办法同步改了。四个式子都是迁移新增：自己去续那两条在 [formal/X16](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md) 有穷举出的反例（`S37R_interval_two_thirds`、`S37R_long_timeout`），等对方来续和主动去探两侧那一页只建模了定性的结论（有没有时限、门槛是不是一次），时间上界没有建模，那一页也写明 R8 没有纳入。同时改的还有两处：R9 对 NFS「5 秒下限」的说法原来只提「有效期很短时」，补上它更常起作用的地方，即续约失败后每 5 秒快速再试，已回源确认（下一次按 `cl_last_renewal` 加三分之二租期算，`fs/nfs/nfs4renewd.c:119`；算出来不足就按 `5 * HZ` 排，`:122`；失败路径走 `nfs4_schedule_lease_recovery` 提前返回，不更新那个时刻，`fs/nfs/nfs40proc.c:99`）；硬规则 10 补了半句，「超过有效期减余量就停手」这个判断要按自己的钟独立走，不能只写在续约的回调里，挂住的那次回调不会被叫到。
- **2026-12-28 查重回写**：第 2 节「落地时要定的事」纪元号那一行补指向 [S56 代次隔离](S56-generation-fencing.md)，号怎么发、怎么比以那张卡为准。
