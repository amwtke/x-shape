<!-- 由 tools/build_skill.py 从 shapes/S47-rate-limit.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S47-rate-limit.md -->

# S47 按键限速（Rate Limit）

> **一句话**：同一个键（用户、合作方、接口、来源地址）单位时间里最多放过多少次：每个键一份额度，随时间自己补回来；「够不够」和「扣掉」是一步，不够就拒或让它等，用了不用归还。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：S26 记占用、要归还，S27 看积压量，都不管「额度随时间自己回来」｜**证据**：内核 4 家（网络里的 netfilter、ICMP、流量整形算一家，块设备限速，`lib/ratelimit.c`，审计日志限频）。「扣减和判断不被插队」「补满有封顶」「限额装载时校验」多家一致；但「按键各建一份、闲了回收」只有网络一家做全，内核也没有一个统一的限额框架。置信度 中
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring-cloud/x13/S47-rate-limit-by-key.md`，前几批借用的 `archs/own/x13/S47-rate-limit.md`），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「同一手机号每分钟最多发 1 条验证码」。
- 写「开放平台对每个合作方、每个接口限每秒 50 次，超了回 429」。
- 写「同一来源地址每小时最多试 20 次登录」。
- 写「同一类告警一分钟内最多发 5 条，多的合并成一句『又压掉了多少条』」。
- 写「批量导出每个租户每秒最多读 10 兆，超了排队慢慢导」。

**不适用的情况，以及容易混淆的构形**

- 占了要还：余额、库存、部门额度、连接数，用 **S26 层级配额记账**。本卡的次数做完也不回来，业务失败也不退，只能等。
- 限「同时在做几个」，做完归还：用 **S48 并发名额**。「最多同时 20 个在途请求」归 S48，「每秒最多 50 个请求」归本卡，两样都要就两道都过。
- 看队列积压了多少，让上游停一停：用 **S27 双水位背压**。本卡看的是次数和时间。
- 上限要由几方一起定，取最严的：用 **S25 约束聚合**。本卡的上限是限额表里的一个数。
- 限单次请求有多大、多深：用 **S49 硬上限**。
- 说的是自然日、自然月的总配额（每天 1000 次，零点清零）：键里带上日期当计数器用即可，本卡的固定窗口旋钮能表达；要对账、要能退的，用 S26。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 从请求里取键。取不到按事先定的办，缺省拒绝，不让所有取不到的请求共用一个空键。
2. 找到这个键的额度记录；没有就按限额表建一份满的。
3. 按过去的时间补额度，不超过容量。补完把「上次时间」按补出去的整数个往前推，补满了才记成现在：每次都记成现在会丢掉不满一个的零头、越补越少，补满了还留着零头又会多放。
4. 够就扣掉并放行；不够就拒（告诉对方还要等多久），或者让它等到够；等到点的要重新判一次、够了再扣（或者排队时就先扣掉），不能到点直接放。第 3、4 步对同一个键是一步，不能被别的请求插进来。一次要扣的比容量还多的，直接拒，不让它去等。被挡掉的记一个数。
5. 很久没用的记录自己消失，而且只在回满以后才消失。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 取键 | 限谁：认证过的身份、接口、来源地址，或它们的组合 | 是 | 无缺省 | 第 1 步；只读请求，不做事 |
| 限额表 | 每类每秒补多少、最多攒多少 | 是 | 无缺省；缺一项就启动失败 | 装配时读入并校验，第 2、3 步用 |
| 超了怎么回 | 拒绝，还是延后放行 | 否 | 拒绝，带还要等多久 | 第 4 步不够时 |
| 存储故障时走哪条 | 放行还是拒绝 | 状态在共享存储时必填 | 无缺省 | 第 2 到 4 步访问存储失败时 |

### 设计旋钮

- **怎么算额度**：令牌桶，攒着的余量随时间涨、封顶、扣减（netfilter 的 `credit` 与 `credit_cap`，`net/netfilter/xt_limit.c:81-85`；整形器的 `toks`，`net/sched/sch_tbf.c:298-301`）；固定窗口计数，过了一段时间把余量整个重置（`___ratelimit` 的 `interval` 与 `burst`，`lib/ratelimit.c:73-81`）；按时间片累计，看这一片里已经放出去多少（块限速的 `io_disp`，`block/blk-throttle.c:771`）；只记上次时间、隔够了才放（TCP 的 `__tcp_oow_rate_limited` 读写 `last_oow_ack_time`，`net/ipv4/tcp_input.c:3995-4008`）。固定窗口最省事，但窗口边界两侧能放过两份。
- **超了是拒还是延后**：netfilter 和 `___ratelimit` 当场回「不行」。整形器把包留在队里，用 `qdisc_watchdog_schedule_ns` 定个到时再取（`net/sched/sch_tbf.c:317-318`）。块限速把请求挂进队列（`throtl_add_bio_tg`，`block/blk-throttle.c:1801`）。延后的前提是排队处有上限、对方等得起。
- **一层还是两层**：ICMP 先过整个网络命名空间的 `icmp_global_allow`（`net/ipv4/icmp.c:300`），再过每个对端一份的 `inet_peer_xrlim_allow`（`net/ipv4/icmp.c:337`），两道都过才发。块限速过完本组再爬到父组（`sq->parent_sq`，`block/blk-throttle.c:1784`）。
- **键取多细**：hashlimit 按配置从源地址、目的地址、两边端口里选，地址还可按掩码归并（`hashlimit_init_dst`，`net/netfilter/xt_hashlimit.c:639`）。
- **建不出记录时**：hashlimit 条数到 `max` 后新键的包直接丢掉（`goto hotdrop`，`net/netfilter/xt_hashlimit.c:746`）；inetpeer 拿到空指针时放行（`if (!peer)`，`net/ipv4/inetpeer.c:252-253`），那一路前面还有全局一层。
- **豁免谁**：ICMP 对「需要分片」这类报文不限（`ICMP_FRAG_NEEDED`，`net/ipv4/icmp.c:284`），回环口不做按对端限（`IFF_LOOPBACK`，`net/ipv4/icmp.c:332`）。

### 落地时要定的事

内核的额度记录都在本机内存里，重启清零，多数靠锁或原子操作做成「一步」（例外见第 3 节 R1）。业务系统落地时逐项定下面几件事。

| 要定的事 | 选项和后果 |
|---|---|
| 容量和补充速度怎么配 | 两个数管的不是一件事：补充速度是长期平均，容量是瞬时能冲多少。任意长为 T 的一段时间里最多放过约 `容量 + T ÷ 补充间隔 − 1` 次，所以容量和每秒补的个数都写 50，第一秒就可能放过约 100 次。需求说「每秒最多 50 次」要先问清是哪一种：允许短时冲一下的，容量按能接受的突发量写，并在对外承诺里说明；一秒也不许超的，容量压到 1 到 2、补充间隔按长期速率算，代价是正常的抖动也会被挡。换算的例子见第 5 节 |
| 状态放内存还是落盘（或共享存储） | 放内存：快，重启后额度全部回满，限「每天 10 条短信」这种长周期的会被重启绕过。放共享存储：重启不清零，每次判断多一次网络往返，要管超时和故障 |
| 进程中途没了，回来怎么办 | 扣了额度、事没做成：次数就是丢了，不补（本卡不归还）。硬要退，只退确定没发出去、没花钱的，还得扣掉已经自己回来的部分，否则多放 |
| 和数据库事务什么关系 | 扣额度单独提交，放在业务事务之外：业务回滚不退次数。并进业务事务：失败请求等于没扣，对方可以无限重试失败的请求，热点键那一行还会被长事务占住 |
| 多个实例同时跑 | 各记各的：总上限是单机上限乘实例数，实例数一变上限就变。共用一份：扣减用存储自己的原子操作（带旧值条件的更新，或存储端脚本），时间取存储端的 |
| 存储出错时 | 放行：限流悄悄失效，要记错误日志并接告警。拒绝：限流存储一坏，接口跟着不可用。按接口分别定：登录、发短信偏拒绝，普通查询偏放行 |
| 改限额时已有的记录怎么办 | 整个回满：改一次配置就白送一次突发（整形器改参数时把 `tokens` 设成 `buffer`，`net/sched/sch_tbf.c:470`）。把已用的量折算过去：块限速改配置前先 `tg_update_carryover`（`block/blk-throttle.c:1553`），队里还有请求时把已经放出和还欠的量带到新限额下算 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 同一个键的「补、判、扣」是一步，不许先读余量、过一会儿再写回 | hashlimit 查到记录即拿 `ent->lock`（`net/netfilter/xt_hashlimit.c:207`），补和扣之后才放（`dh->rateinfo.credit -= cost`，`net/netfilter/xt_hashlimit.c:782`）；`nft_limit_eval` 整段在 `spin_lock_bh` 里（`net/netfilter/nft_limit.c:37`）；`limit_mt` 用 `cmpxchg` 写回，输了重算（`net/netfilter/xt_limit.c:89`）；块限速整段拿着 `queue_lock`（`block/blk-throttle.c:1742`）；`___ratelimit` 拿不到锁时也只用 `atomic_dec_return` 扣（`lib/ratelimit.c:62`） | 仅约定。内核自己有求近似的地方：ICMP 全局桶的 `icmp_global_allow` 和 `icmp_global_consume` 是两步，注释写明「acceptable race」（`net/ipv4/icmp.c:242`）；`inet_peer_xrlim_allow` 读写 `rate_tokens` 不加锁（`net/ipv4/inetpeer.c:255-269`） |
| R2 | 额度按过去的时间补，封顶在容量上；新记录是满的 | hashlimit 的 `rateinfo_recalc` 超过 `cap` 就截到 `cap`（`net/netfilter/xt_hashlimit.c:571`），`rateinfo_init` 设成 `credit_cap` 等于初始余量（`net/netfilter/xt_hashlimit.c:604`）；`tokens_max` 封顶（`net/netfilter/nft_limit.c:40-41`）；inetpeer 把新记录的 `rate_last` 写成 60 秒前，第一次就是满的（`net/ipv4/inetpeer.c:208`），上限是 `XRLIM_BURST_FACTOR` 倍（`net/ipv4/inetpeer.c:261`） | 仅约定 |
| R3 | 被拒的请求不扣额度；放行的次数不归还，业务失败也不退 | hashlimit 按包计数时只在 `credit >= cost` 分支里减（`net/netfilter/xt_hashlimit.c:780-782`）；`nft_limit_eval` 不够时原样存回 `tokens`（`net/netfilter/nft_limit.c:50`）；`___ratelimit` 余量大于 0 才减（`atomic_read`，`lib/ratelimit.c:93`）。这几家都没有归还接口 | 仅约定。hashlimit 的「测当前速率」模式另算：先累加再判断，超限的也记进去（`current_rate += cost`，`net/netfilter/xt_hashlimit.c:763`） |
| R4 | 取不到键按事先定的办（缺省拒绝） | hashlimit 从包里取端口失败时 `goto hotdrop`（`net/netfilter/xt_hashlimit.c:737-738`）。反过来，配置一个取键项都不选时，键是 `memset` 出来的全零（`net/netfilter/xt_hashlimit.c:647`），所有流量共用一个桶：那是配置出来的全局限，不是取不到键的退路 | 运行时检查（置 `hotdrop` 丢包） |
| R5 | 限额数值在装载时校验，零、溢出、读不出的当场拒 | `limit_mt_check` 对 `r->burst == 0` 返回 `-ERANGE`（`net/netfilter/xt_limit.c:111-115`）；hashlimit 要求 `cfg->expire`、`gc_interval` 非零（`net/netfilter/xt_hashlimit.c:848`）；nft 对 `priv->rate == 0` 返回 `-EINVAL`（`net/netfilter/nft_limit.c:69`）；整形器 `max_size` 为 0 时拒（`net/sched/sch_tbf.c:433-434`）；块限速写 0 返回 `-ERANGE`（`block/blk-throttle.c:1578-1579`） | 装规则时返回错误。`___ratelimit` 不同：负数只在运行时 `WARN_ONCE`（`lib/ratelimit.c:43`） |
| R6 | 一次要扣的超过容量，当场给结论，不许排进队里永远等 | 整形器入队时比 `q->max_size`，超了 `qdisc_drop`（`net/sched/sch_tbf.c:253-257`，能切分的先切）。hashlimit 按字节限时另一种做法：把 `tmp` 截到一个整桶（`CREDITS_PER_JIFFY_BYTES`，`net/netfilter/xt_hashlimit.c:717-718`） | 运行时检查 |
| R7 | 记录数有上限，闲置的回收；回收时限不短于回满所需时间 | hashlimit 每次访问刷新 `dh->expires`（`net/netfilter/xt_hashlimit.c:757`），定时任务删过期的（`htable_selective_cleanup`，`net/netfilter/xt_hashlimit.c:373-374`），`ht->count` 到了 `ht->cfg.max` 就不再新建（`net/netfilter/xt_hashlimit.c:240`）；inetpeer 没有写死的条数上限，只在查不到、加锁重查时顺手回收这次路过的旧记录，闲置不到 `ttl` 的留下（`net/ipv4/inetpeer.c:157`），条目到了阈值时 `ttl = 0`（`net/ipv4/inetpeer.c:148`） | 仅约定。「不短于回满时间」两家都不检查：hashlimit 只查非零，inetpeer 内存优先 |
| R8 | 挡掉的次数要记下来，别让限流悄悄生效 | `___ratelimit` 累加 `missed`（`ratelimit_state_inc_miss`，`lib/ratelimit.c:101`），下一个窗口打一句 `callbacks suppressed`（`lib/ratelimit.c:84-87`）；ICMP 分两个计数 `ICMP_MIB_RATELIMITGLOBAL`、`ICMP_MIB_RATELIMITHOST`（`net/ipv4/icmp.c:304`、`net/ipv4/icmp.c:343`）；整形器 `qdisc_qstats_overlimit`（`net/sched/sch_tbf.c:331`）；审计丢的记进 `audit_lost`（`kernel/audit.c:400`） | 统计项 |
| R9 | 多个实例共用记录时，扣减用存储端的原子操作，时间用存储端的 | 内核里没有对应物：都是单机 | **迁移新增**（`archs/spring-cloud/x13/S47-rate-limit-by-key.md` 规则 1）。检查：两个实例抢容量 10 的同一个键，恰好 10 个成功 |
| R10 | 存储出错时放行还是拒绝按接口写明，没有缺省；访问存储有总时限 | 内核里没有对应物（inetpeer 分配失败放行是固定写死的） | **迁移新增**（同页规则 5、6）。检查：停掉存储、让存储不返回，各走各的 |
| R11 | 键只由认证过的身份和登记过的名字拼成，带限额名；不用调用方自报的值 | 内核里没有对应物：包里的地址本身就是自报的，hashlimit 靠 `max` 兜住条数 | **迁移新增**（同页规则 3、8）。检查：换着填请求里的标识，绕不过限额 |
| R12 | 启动时按接口清单对照限额表，缺项、错项一次报全 | 内核里没有对应物：限额写在各条规则里 | **迁移新增**（同页规则 4）。检查：新加接口不配限额，起不来 |
| R13 | 拒绝的应答带还要等几秒，和「限流服务坏了」分开；不带键、余量和别人的信息 | 内核里没有对应物：netfilter、ICMP 超限时只是不放、不发，不告诉对方等多久 | **迁移新增**（同页规则 7）。检查：两种拒绝状态码不同 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S47-rate-limit.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S47-rate-limit.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| netfilter（按键） | `hashlimit_mt_common`（`net/netfilter/xt_hashlimit.c:727`） | 规则参数：取哪些字段当键、`avg`、`burst`、过期时间 | 一处 | 第 1 到 5 步都有；超了只返回匹配结果，不计数（本文件里没有专门的超限计数） |
| netfilter（单桶） | `limit_mt`（`net/netfilter/xt_limit.c:63`）、`nft_limit_eval`（`net/netfilter/nft_limit.c:32`） | 规则参数：速率、突发量 | 两处 | 有第 3、4 步；缺第 1、2 步的按键查表（一条规则一个桶）和第 5 步（随规则删除） |
| ICMP 发送 | `icmpv4_xrlim_allow`（`net/ipv4/icmp.c:312`） | 可调参数 `icmp_msgs_per_sec`、`icmp_msgs_burst`、`icmp_ratelimit` | 一处 | 第 1 到 5 步都有（键是对端地址）；第 4 步不是严格的一步 |
| 流量整形 TBF | `tbf_dequeue`（`net/sched/sch_tbf.c:276`） | 配置参数 `rate`、`burst`、`limit` | 一处 | 第 3、4 步，超了延后；缺第 1、2 步的按键查表和第 5 步 |
| 块设备限速 | `__blk_throtl_bio`（`block/blk-throttle.c:1730`） | 每个控制组每个设备的 `bps`、`iops` 上限 | 一处 | 第 1 步（键是控制组加设备）、第 2 步（缺省不限，`tg->iops` 设成最大值，`block/blk-throttle.c:287`）、第 3、4 步，超了延后；第 5 步是随控制组销毁，不按闲置时间 |
| 通用限频 | `___ratelimit`（`lib/ratelimit.c:27`） | 调用方自己定义一个 `ratelimit_state` | `rg 'DEFINE_RATELIMIT_STATE\(' -g '*.c' -g '!lib/tests/*'` 得 58 处，分在 51 个文件 | 第 3、4 步和计数（固定窗口）；缺第 1、2 步的查表（一个调用点一份状态）和第 5 步 |
| 审计日志 | `audit_rate_check`（`kernel/audit.c:356`） | 一个速率参数 `audit_rate_limit` | 一处 | 第 3、4 步的最简版，全局一份；缺第 1、2、5 步，0 表示不限（`kernel/audit.c:365-366`） |

**怎么数独立子系统**：netfilter、ICMP、整形都在网络里，按本仓库「同一代码库只算一家」合成一家；加块层、`lib/`、审计，共 4 家。

### 最小真实示例

`nft_limit_eval`（`net/netfilter/nft_limit.c:32`），锁在前两行拿（`spin_lock_bh`，`net/netfilter/nft_limit.c:37`），两条返回路径各自放锁。

```c
tokens = priv->limit->tokens + now - priv->limit->last;
if (tokens > priv->tokens_max)
	tokens = priv->tokens_max;

priv->limit->last = now;
delta = tokens - cost;
if (delta >= 0) {
	priv->limit->tokens = delta;
	spin_unlock_bh(&priv->limit->lock);
	return priv->invert;
}
priv->limit->tokens = tokens;
```

由构形决定的：余量就是攒下的时间，过多久补多少（第一行）；封顶（第二、三行）；够了才写扣减后的值，不够写回补过的值（`delta >= 0` 两个分支）。返回值的正反由 `invert` 决定，是这条规则自己的选项。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「每个手机号」「每个合作方每个接口」 | 取键函数：认证过的身份加接口名 |
| 「每秒 50 次，可以短时冲一下」 | 限额表里一行两个数：容量、多久补一个 |
| 「超了回 429，稍后再试」 | 超了怎么回：拒绝，带还要等的秒数 |
| 「超了排队慢慢做」 | 超了怎么回：延后，排队处另设上限 |
| 「同时还要限整个平台的总量」 | 第二个键（全局），两层都过才放行 |
| Spring Cloud Gateway 的 `RequestRateLimiter` | 业界里的同一种做法 |

**参数不能照抄需求里的数字**：容量 `burst`、每过 `interval` 补一个，任意长为 T 的一段时间里最多放过约 `burst + T ÷ interval − 1` 次。「任意一秒绝不超过 40、长期 20」要写容量 21、50 毫秒补一个，不是容量 40。

### 落地草图

示意，不是定稿 API。

```java
RateLimit<ApiCall> limit = RateLimit.<ApiCall>builder("开放平台")
    .key(c -> c.partnerId() == null ? Optional.empty()      // 取认证结果，不取请求里自报的值
            : Optional.of(c.api() + ":" + c.partnerId()))
    .limits(Api.class, table)                               // 每个接口一行：容量、补一个的间隔、故障时放不放行
    .onMissingKey(MissingKey.REJECT)
    .onExceeded((ctx, retryAfter) -> ctx.reject(429, retryAfter))
    .store(sharedStore)                                     // 原子扣减；时间取存储端
    .storeBudget(Duration.ofMillis(100))
    .onRejected(metrics::countLimited)
    .build();                              // 缺某个接口的限额、数值非法、存储不支持原子扣减，在此抛异常

limit.guard(call, () -> payments.create(call.body()));      // 进业务之前一定过这一道；没有归还动作
```

### 定义构建期应检查的规则

- 接口清单里每一项都有限额，限额表里没有多出来的项（R12）。
- 容量至少 1，补充间隔大于 0 且换算不溢出（R5）。
- 存储必须提供原子扣减；只给「读」和「写」两个方法的不接受（R1、R9）。
- 每个接口写明故障时放行还是拒绝；总时限必填（R10）。
- 记录的过期时间由引擎按「回满所需时间」算，不让业务填（R7）。

### 典型场景

- 开放平台：每个合作方、每个接口一份额度，超了回 429 和等待秒数。
- 短信验证码：手机号每分钟 1 条，另加来源地址一条、全局一条，三条都过才发。
- 告警合并：同一类告警一分钟最多发几条，下一分钟补一句压掉了多少条。

## 6. 与其它构形的关系

- **S26 层级配额记账**：都是「超过就不许」。S26 记的是占用，逐层记账，释放时还回去；本卡记的是速率，没有归还，靠时间补。
- **S48 并发名额**：S48 限同时在场几个，出口一定要还；本卡限单位时间几次，放行之后和它没关系了。
- **S27 双水位背压**：本卡选「延后」时像背压，区别是依据：本卡按时间算什么时候能走，S27 按积压量决定停和放。延后要配排队上限，排队处可以直接用 S27。
- **S25 约束聚合**：限额由多方提要求时，先用 S25 算出生效值，再填进本卡的限额表。
- **S49 硬上限**：S49 管单次多大，本卡管多久几次。
- **S44 退避重试**：被本卡拒绝的调用方按应答里的等待时间重试，重试那一侧按 S44 写。
- MyLuncher、statemachine、pipeliner 里没有现成的对应；本卡适合做成管道里业务步骤之前的一步。

## 7. 给 coding agent 的约束

**选型判据**：需求说的是「一段时间内最多几次（或多少量）」，过了这段时间自动恢复，不需要谁来归还。

**硬规则**

1. 进业务之前过限流，一个入口；被拒时业务代码和下游一次都没被调用。
2. 判断和扣减一步完成：内存版用一次原子的读改写，共享版用带条件的更新或存储端脚本。禁止「先查余量，再记一笔」。
3. 补额度按经过的时间算并封顶；时间必须是不会回拨的（只往前走的时钟，或存储端的时间），从注入的时钟取。会回拨的墙上时间不能用：只把负的时间差当成 0 不够，回拨期间建的记录带着偏早的时间，照样会多放。
4. 取不到键就拒，空字符串算取不到。
5. 键带限额名，身份取认证结果。
6. 限额表启动时对照接口清单校验，缺项和错值一次报全。
7. 放行后不归还次数。确需退的，只退能确定没发出去的。
8. 记录设过期且不短于回满时间；内存版另有条数上限，满了拒新键、只清回满的。
9. 存储出错走哪条按接口写明，访问存储有总时限。
10. 被挡的次数有指标；对外应答带等待秒数，故障拒绝和超限拒绝状态码不同。

**验收办法**

- 时钟停住，多线程抢容量 10 的同一个键，恰好 10 个成功；两个实例抢同一个键，结果一样。
- 拨时钟：补充间隔前一毫秒拒，到点放一个；闲置很久后最多连放容量个。
- 随机间隔打一批请求，数任意一段时间里放过的次数，不超过第 2 节「落地时要定的事」里那个公式算出来的数。对外承诺了「每秒最多 N 次」的，这一条要按一秒的窗口单独验一遍。
- 不带身份的请求被拒，存储里没有空键。
- 记录过期后消失；刚扣过、还没回满的记录不会被清掉。
- 让存储抛错、让存储不返回，按接口配置放行或拒绝，请求在时限内结束。
- 接口清单里加一个没配限额的接口，启动失败。
- 超限的应答带等待秒数，状态码和存储故障的拒绝不同；被挡次数的指标加一。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **没有一家走全，且没有统一框架**：五步在 hashlimit 和 ICMP 上齐全，两者同属网络；块限速按控制组加设备分记录，但不按闲置回收；其余各家是单桶或单窗口，缺取键和回收。内核里没有一个供别人填「限额表、取键」的公共限速引擎，候选表 C24 当时据此记为「只有算法重复」。本卡固定流程里第 1、2、5 步的证据明显弱于第 3、4 步。置信度 中。
- **和候选表的关系**：C24「令牌桶」当时判没进一级，建议业务侧限流并入 S26 与 S27。对照 Spring 时发现「靠时间补、不归还」这两张卡都装不下，所以单列。
- **块限速不是令牌桶**：它按时间片累计已经放出的字节数和次数（`tg_within_bps_limit`，`block/blk-throttle.c:782`），和另几家算法不同，只取它的固定流程第 3、4 步。
- **业务一侧的依据**：R9 到 R13 内核里没有，来自 `archs/spring-cloud/x13/S47-rate-limit-by-key.md`。扩展点里的「存储故障时走哪条」也来自那一页。
- **R1 不是各家都严格**：ICMP 全局桶的注释写明接受并发下的少量超放；按对端的桶和 TCP 的按间隔限不加锁。业务侧要准数的不能照抄。
- **R7 的后半句是推出来的**：新建的记录按满桶算，所以回收时限要不短于回满时间，额度才和配置一致。内核两处按键回收都不做这个比较，这半句只靠约定。
- **没读的**：`net/sched` 里其它带速率的调度器（htb 等）、网卡的硬件限速、`net/ipv6/icmp.c`、`___ratelimit` 的压力测试。TCP 只读了 `__tcp_oow_rate_limited` 和 `tcp_send_challenge_ack`，前者同属网络，不另算一家。
- 业务侧 `RateLimit` 是示意，未编译。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 16 处，其中 2 处是错（第 8 节把按键分记录的块限速也说成缺取键；走读页把表示间隔的 `avg` 说成速率），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X13](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md) 为本卡加了 26 条检查，查出的 3 处已回写：补额度后「上次时间」怎么推（固定流程第 3 步）；延后放行到点要重新判扣（第 4 步）；硬规则 3 原来只说「会回拨的时间不直接相减」，不够，改成必须用不会回拨的时间。没有建模的：存储出错和超时的过程、固定窗口等别的算法、两层限额、改限额时已用量怎么折算。
