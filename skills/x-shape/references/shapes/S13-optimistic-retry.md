<!-- 由 tools/build_skill.py 从 shapes/S13-optimistic-retry.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S13-optimistic-retry.md -->

# S13 乐观重试环（Optimistic Retry Loop）

> **一句话**：不加重锁先做，结束时用一个凭据（序号、代际、特定错误码）检测冲突；冲突时由引擎丢掉本轮全部中间结果，把同一个单元立刻整体重做。业务只写可重入的循环体。
> **属于**：[X07 重试与升级](X07-retry-and-escalate.md)｜**填补的空白**：—（与补偿回滚相邻，但这里是「回到开头重来」，不是逐步撤销）｜**证据**：6 个独立子系统（锁与序号、DRM 加锁协议、netfilter 批处理、NFS 客户端、路径查找、缺页处理），置信度 高
> **来源笔记**：z06 06.2、06.7、06.11；z11 11.3；z04 04.5；z21 21.3；z02 02.9；z14 14.11；z05 05.10

## 1. 什么时候用

- 业务文档写「更新时若版本号变了就重新读、重新算、再提交」（乐观锁冲突后重试）。
- 写「消息可能重复投递，处理逻辑要保证重复执行结果一样」（幂等消费者，循环体必须可重入）。只为挡重复投递、没有版本冲突的，用 [S54 幂等受理](S54-idempotent-receipt.md)。
- 写「一次要同时占用多个资源，顺序由请求决定；发现互相等待就全部放掉重来」。
- 写「先走不加锁的快速路径，发现数据在中途被改了就退回慢路径重做」。
- 写「重试有上限，超过后降级或报错」，且重试本身不需要换手段。

**不适用的情况，以及容易混淆的构形**

- **对方系统暂时不可用或超时，过一会儿再发同一个请求**：不是 S13。S13 靠凭据发现「被别人改了」，而且循环体没有外部副作用；这里既没有凭据，发出去的请求对方又可能已经做了。用 **S44 退避重试**（2026-12-25 加的卡），靠幂等键、结果查询和退避上限来保证；现成的写法看例子页：有人等结果的看 [退避重试](https://github.com/amwtke/x-shape/blob/master/archs/spring/x7/S44-retry-with-backoff.md)，没人等结果的看 [断线重连](https://github.com/amwtke/x-shape/blob/master/archs/spring/x7/S44-reconnect-loop.md)。
- 当前单元发现依赖还没准备好，要挂起、等别的东西就绪后由引擎重新驱动：用 **S14 依赖就绪与聚合装配**。区别在谁来触发下一次：S13 的重做立刻发生，由冲突检测点直接跳回循环开头，单元不让出、不被挂起；S14 的单元先撤干净并挂到名单上，重新执行要等外部事件。
- 每次重试换一种更贵的手段（先重试，再切备用，再转人工）：用 **S12 升级阶梯**。S13 每一轮做的是同一件事、同一种做法。
- 已经产生外部可见的副作用，失败后要逐步撤销：用 **S08 可逆步骤梯**。S13 要求副作用在校验点之后才发生，所以不需要撤销。
- 多方先表态再统一生效：用 **S10 三段式协商**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 记下凭据的初始值（读序号、取得锁上下文、记下代际号）。
2. 执行循环体。循环体只做读取、计算、在私有副本上准备结果，不产生外部可见效果。
3. 到校验点，检查凭据：序号被改过、代际不符、加锁时被判定为死锁、收到「请重试」专用错误码，都算冲突。
4. 冲突时引擎先放掉本轮取得的全部东西（锁、中间状态、已缓存的错误），必要时执行恢复动作（如先等冲突方放手、先加载依赖），再回到第 1 步。
5. 无冲突则提交，循环结束；其它错误码直接作为失败返回，不进入重试。
6. 达到次数或时间上限，或保证最终前进的机制起效时，转入降级路径或返回超时。时间上限只在两轮之间查，一轮里挂住的读要另设超时，见 [S36 请求期限](S36-request-deadline.md)。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 循环体 | 可重入的一轮工作 | 是 | 无缺省 | 每轮开头到校验点之间；不得有外部可见副作用 |
| 凭据来源 | 序号、代际或加锁上下文 | 是 | 无缺省 | 固定流程第 1、3 步 |
| 冲突判定 | 什么结果算「请重试」 | 否 | 只认引擎保留的那个错误码 | 校验点 |
| 恢复动作 | 重试前要先做的事 | 否 | 只放掉本轮所取得的东西 | 固定流程第 4 步 |
| 降级路径 | 上限耗尽后的处理 | 否 | 返回超时或失败 | 固定流程第 6 步 |

### 设计旋钮

- **冲突检测手段**：序号（`read_seqretry`，`include/linux/seqlock.h:852` 一带）；加锁死锁探测（DRM 的 `-EDEADLK`）；代际或模块加载未完成（netfilter 的 `-EAGAIN`）；专用「降级」错误码（路径查找的 `-ECHILD`）；结果位（缺页的 `VM_FAULT_RETRY`，`include/linux/mm_types.h:1627`）；条件值（轮询宏）。
- **谁承担循环**：宏（DRM 的 BEGIN/END 一对宏、`wait_event`、`poll_timeout_us`）；包装函数加调用方的 do-while（NFS 的 `nfs4_handle_exception`）；调用方手写三级重试（`do_filp_open`）；引擎内部整批重放（netfilter）。越靠前越不容易写错。
- **上限与退避**：seqlock 读者不设上限，写者持续活跃时可饿死，所以另有带降级的 `read_seqbegin_or_lock`；NFS 只在 `softerr` 挂载选项下有次数上限（`fs/nfs/nfs4proc.c:626-633` 的 `nfs4_exception_should_retrans`，超限返回 `-EAGAIN`）并且退避睡眠；`poll_timeout_us` 有超时；缺页重试时置 `FAULT_FLAG_TRIED`（`arch/x86/mm/fault.c:1409`）标明已试过，该标志的文档只说「已经试过」（`include/linux/mm_types.h:1700` 的 `FAULT_FLAG_TRIED`），同一段注释的合法组合里有「允许重试且已经试过至少一次」，源码里没有找到「只重试一次」的保证，不能这样写。
- **重试前的恢复动作**：DRM 先放掉全部锁，再单独拿冲突的那把（`drm_modeset_backoff`）；netfilter 先 `abort`，再加载模块；NFS 先登记恢复任务并等管理器完成。
- **多次失败后降级到哪里**：加锁读（`read_seqbegin_or_lock` 第二轮改成持锁）；引用计数模式（路径查找 RCU 退到 ref-walk，再退到强制重新校验）；向调用方返回错误（NFS 的 `-EAGAIN`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X07-retry-and-escalate.md](https://github.com/amwtke/x-shape/blob/master/formal/X07-retry-and-escalate.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 重试次数计数要落盘，不能只在内存里；设了总时限的，起点也一起落盘（起点这一半是迁移新增，上面说的检查器反例不包括它）。不然只给总时限 30 秒、进程每 20 秒重启一次，起点次次重算，永远到不了上限 | 落地时要定 |
| 并发下提交要比对版本号，不能直接覆盖 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 重试的判定与循环由引擎提供，业务不手写 | DRM 把 `retry:` 与 `fail:` 标签封进宏（`include/drm/drm_modeset_lock.h:179` 的 `modeset_lock_retry:`、`:204` 的 `modeset_lock_fail:`）；`poll_timeout_us`（`include/linux/iopoll.h:34`） | 宏封装；没有检查「漏写 backoff」，所以才要封成宏。NFS 的循环由调用方手写，「仅约定」 |
| R2 | 循环体在校验点之前不做不可逆动作；条件表达式会被多次求值 | `___wait_event` 先后两次求值 `condition`（`include/linux/wait.h:302-327`）；seqlock 读侧拷贝数据后才校验（`fs/d_path.c:243-246`） | 读侧副作用「仅约定」；睡眠宏入口有 `might_sleep()` |
| R3 | 表示「请重试」的错误码是保留的，别的原因不得返回 | `atomic_commit` 不得返回 `-EDEADLK`（`include/drm/drm_mode_config.h:265`）；路径查找里只有 `-ECHILD` 才降级，其它负值是硬错误（`fs/namei.c:1970`）；netfilter 回调返回 `-EAGAIN` 才整批重放（`net/netfilter/nfnetlink.c:532`） | 缺页结果是 `__bitwise` 类型，sparse 拒绝与 errno 混用（笔记 05.10，未复核）；其余「仅约定」。树里的违例见第 8 节 |
| R4 | 重试前必须放掉本轮取得的全部东西 | `drm_modeset_backoff` 先 `drm_modeset_drop_locks`（`drivers/gpu/drm/drm_modeset_lock.c:358`）；atomic ioctl 重试前先 `drm_atomic_state_clear`（`drivers/gpu/drm/drm_atomic_uapi.c:1724-1726`）；netfilter 重放前 `abort` 并清空错误表（`net/netfilter/nfnetlink.c:568-574`） | `WARN_ON(ctx->contended)`（`drivers/gpu/drm/drm_modeset_lock.c:298`）和 `WARN_ON(!contended)`（`:355`）；lockdep |
| R5 | 要有上限，或能保证最终前进 | 退避时用 slow 加锁专等冲突那把（`drivers/gpu/drm/drm_modeset_lock.c:348-360`）；`read_seqbegin_or_lock` 第二轮持锁（`include/linux/seqlock.h:1146-1152`）；`poll_timeout_us` 超时后仍求值一次条件再返回 `-ETIMEDOUT`（`include/linux/iopoll.h:44-56`） | 宏与函数内建；NFS 的上限只在软挂载下生效，「仅约定」 |
| R6 | 同一错误的各种等待方式共用同一个映射函数 | `nfs4_handle_exception` 与 `nfs4_async_handle_exception` 都调 `nfs4_do_handle_exception`（`fs/nfs/nfs4proc.c:645`、`:687`） | 仅约定 |
| R7 | 循环的输入在重做时必须还在（迁移新增） | netfilter 重放用保留的原始报文重新克隆（`net/netfilter/nfnetlink.c:386-390`），不是用已被消费的副本 | 迁移新增：内核里是实现细节，业务系统里要求请求对象不可变 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S13-optimistic-retry.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S13-optimistic-retry.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 锁与序号 | `include/linux/seqlock.h` | 读循环体；`read_seqbegin` 与 `read_seqretry` 之间的拷贝 | `read_seqbegin(` 48 个文件，`read_seqcount_begin(` 42 个文件（本次 `rg -l` 复核） | `fs/d_path.c:243-246` |
| DRM 加锁协议 | `drivers/gpu/drm/drm_modeset_lock.c`、`include/drm/drm_modeset_lock.h` | 一对宏之间的业务代码；`atomic_check` 里额外加锁时原样上抛 `-EDEADLK` | `drm_modeset_backoff` 在 `drivers/gpu/drm` 与 `include` 共 40 个文件、137 处（本次复核，含测试） | `drivers/gpu/drm/drm_crtc.c:749`、`drivers/gpu/drm/drm_client_modeset.c:1249` |
| netfilter 批处理 | `net/netfilter/nfnetlink.c:371` 起的 `nfnetlink_rcv_batch` | 子系统的 `commit`、`abort`、`valid_genid` 三件套 | 批事务只有 nf_tables 在用（笔记计数，未复核） | `net/netfilter/nfnetlink.c:386`、`:574` |
| NFS 客户端 | `fs/nfs/nfs4proc.c:503-719` | 每个 RPC 的 do-while 与 `struct nfs4_exception` | `while (exception.retry)` 39 处，`nfs4_handle_exception(` 42 处（`rg` 在 `fs/nfs/nfs4proc.c` 单文件内复核；整个 `fs/nfs` 目录下分别为 47 处、55 处） | `fs/nfs/nfs4proc.c:2266` |
| 路径查找 | `fs/namei.c:4864-4869` | `d_revalidate` 在 RCU 模式下要阻塞时返回 `-ECHILD` | 笔记未给计数 | `fs/namei.c:1867-1869`（`status == -ECHILD` 时重做）、`:1970`（`err != -ECHILD` 才算硬错误） |
| 缺页处理 | `arch/x86/mm/fault.c:1408` | `->fault` 返回 `VM_FAULT_RETRY` | 笔记未复核 | `arch/x86/mm/fault.c:1408-1410` |

### 最小真实示例

`include/drm/drm_modeset_lock.h:203-210`，业务代码夹在 BEGIN 与 END 之间，只有这几行由构形决定：

```c
#define DRM_MODESET_LOCK_ALL_END(dev, ctx, ret)				\
modeset_lock_fail:							\
	if (ret == -EDEADLK) {						\
		ret = drm_modeset_backoff(&ctx);			\
		if (!ret)						\
			goto modeset_lock_retry;			\
	}								\
	drm_modeset_drop_locks(&ctx);					\
	drm_modeset_acquire_fini(&ctx);					\
```

由构形决定的：冲突判定（`ret == -EDEADLK`）、恢复动作（`drm_modeset_backoff`）、跳回开头（`goto`）、非冲突错误直接落到放锁收尾。业务只写 BEGIN 与 END 之间的内容，且 BEGIN 与 END 必须共用同一个 `ret`。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「版本冲突就重试」 | 一个 `ConflictDetector`：返回本轮是否冲突；冲突码在枚举里只有一个 |
| 「重新读、重新算」的那段逻辑 | 循环体函数，签名 `Outcome attempt(Context ctx)`，只读与算 |
| 「最多重试 N 次」「间隔 X 毫秒」 | `RetryPolicy` 常量：上限、退避、总时限 |
| 「重试之前要先做 Y」 | 恢复动作扩展点 |
| 「重试耗尽后转 Z」 | 降级路径扩展点 |
| 「提交」 | 循环体之外、由引擎在无冲突时调用的 commit 函数 |

### 落地草图

示意，不是定稿 API。

```java
OptimisticLoop<StockCtx> deduct = OptimisticLoop.<StockCtx>builder("扣减库存")
    .credential(ctx -> ctx.repo().versionOf(ctx.sku()))          // 凭据来源
    .body(ctx -> ctx.plan(ctx.repo().load(ctx.sku()).minus(ctx.qty()))) // 只读只算，写到 ctx 私有副本
    .commit((ctx, version) -> ctx.repo().saveIfVersion(ctx.plan(), version)) // 比较并写，失败即冲突
    .onConflict(ctx -> ctx.discardPlan())                         // 放掉本轮所得
    .policy(RetryPolicy.of(5).backoffMillis(20, 200))
    .fallback(ctx -> Outcome.failed(Reason.STOCK_BUSY))           // 上限耗尽
    .build();                                                     // 缺少 commit 或 policy 则抛异常
Outcome out = deduct.run(new StockCtx(sku, qty));
```

### 定义构建期应检查的规则

- 必须同时给出凭据来源、循环体、commit、重试策略；缺一抛异常（R5）。
- 重试策略必须有上限或总时限，不允许「无限」（R5）。
- 冲突只由 commit 返回的专用结果表示；循环体返回该结果视为定义错误（R3）。
- 循环体拿到的 Context 是只读视图，写操作只能写到私有副本；对外部系统的调用句柄不在视图里（R2）。
- 必须声明 `onConflict`，或显式声明「无需放弃任何东西」（R4）。

### 典型场景

- 库存或额度按版本号乐观更新：版本冲突时整段「读、算、写」重做，重试耗尽返回「繁忙」。
- 幂等消费者：同一条消息重复到达时，循环体重做不改变结果，去重键放在 commit 里。只为挡重复投递、没有版本冲突的，用 [S54 幂等受理](S54-idempotent-receipt.md)。

## 6. 与其它构形的关系

- **MyLuncher**：责任链是顺序走完每一步，不回头。S13 可以把链上一段包成一个可重做的单元，冲突时回到这一段开头。
- **statemachine**：状态机的迁移动作若失败后原地重做，就是 S13；若失败后进入「等待」状态、由事件唤醒，是 S14。
- **pipeliner**：数据流里的 sink 要求幂等，正好满足循环体可重入。
- **S14（依赖就绪与聚合装配）**：S13 是同一个单元被引擎立刻整体重做，凭据由冲突检测点给出，单元全程占着执行权；S14 是单元撤干净后被挂起，等别的东西就绪由引擎重新驱动，没有「立刻」。判别办法：重做的触发点是自己的校验失败，用 S13；触发点是别的对象的状态变化，用 S14。内核里 `-EAGAIN` 两边都出现，不能用错误码名字区分。
- **S12 升级阶梯**：S13 降级到下一档时，往往接 S12。
- **S08 可逆步骤梯**：S13 要求副作用在校验之后，所以不需要它；一旦循环体里有了副作用，就应改用 S08。
- **S19 边界兑现**：循环体里「只记一笔」，提交成功后再兑现，是让循环体可重入的常用办法。
- **S56 代次隔离**：冲突了还该再试一次是本卡；这个执行者根本不该再做，用 [S56 代次隔离](S56-generation-fencing.md)。

## 7. 给 coding agent 的约束

**选型判据**：同一个单元，失败原因是「被别人抢先改了」，有凭据（版本号、代际、专用的冲突错误码）能证明这一点，并且立刻再做一遍就可能成功（为错开冲突方先睡几十到几百毫秒仍算立刻，要等对方恢复的长间隔不算）；重做时不需要换手段、也不需要等别的事件。失败原因是「对方暂时忙、超时、不可用」的不选 S13，见第 1 节的「不适用」。

**硬规则**

1. 重试的循环和冲突判定只能通过引擎提供的入口，禁止在业务代码里写 `while`、`for` 加 `catch` 的手写重试。检查：搜索循环体外的重试关键字。
2. 循环体内禁止出现外部写调用（发消息、写库、扣款）；这类调用只能出现在 commit 之后。检查：循环体的 Context 不提供写句柄。
3. 表示「请重试」的结果值只由引擎或 commit 产生；其它位置返回该值，build 或单元测试失败。
4. 每个重试定义必须有上限或总时限，并写明耗尽后的去向。
5. 重试前放掉本轮所得，不得把上一轮的中间结果带进下一轮。
6. 冲突与真实失败必须是不同的结果类型，真实失败不重试。

**验收办法**

- 在 commit 前注入一次冲突，断言循环体被调用两次且外部只有一次写入。
- 注入连续冲突直到上限，断言进入降级路径且没有残留资源。
- 注入非冲突错误，断言不重试。
- 对循环体重复调用两次，断言结果一致。
- 只给总时限 30 秒、不给次数，让每轮都冲突，每 20 秒杀一次进程再重投；断言从第一次开始累计过了 30 秒就进降级路径，不重新计时。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不符，已按源码写**：（1）线索说 nfnetlink 在「代际变化时返回 `-EAGAIN` 整批重做」。源码里代际不符走 `valid_genid`，返回 `-ERESTART` 给用户态应答，不在内核里重放（`net/netfilter/nfnetlink.c:423-427`）；整批重放由回调返回 `-EAGAIN` 触发，来源是模块自动加载尚未完成（`net/netfilter/nf_tables_api.c:1107-1119`）以及提交时校验失败（`net/netfilter/nf_tables_api.c:10829`、`:11174`）。所以 nfnetlink 的凭据是「错误码」，不是代际。（2）笔记 11.3 的行号有偏差：`WARN_ON(!contended)` 实为 `drivers/gpu/drm/drm_modeset_lock.c:355`（笔记写 366），`drm_modeset_drop_locks` 在 `:358`（笔记写 359-363）。（3）笔记 11.3 的计数 38 个文件、133 处，本次重跑为 40 个文件、137 处（范围为 `drivers/gpu/drm` 与 `include`），差异可能来自统计范围，已按复核值写。
- 「其它原因不得返回 `-EDEADLK`」的明文依据只找到 `atomic_commit` 的文档（`include/drm/drm_mode_config.h:265`）和 `drm_atomic_check_only` 的注释（`drivers/gpu/drm/drm_atomic.c:1640`），没有机器检查。
- 违例位置：NFS 在 `softerr` 挂载超限时把 `-EAGAIN` 作为「放弃」返回给调用方（`fs/nfs/nfs4proc.c:631-632`），而同一个错误码在 netfilter 里表示「请重放」，说明该码是否保留因子系统而异。
- 06.11 futex 只有 `kernel/futex/` 一处，不计入独立子系统，本卡未将其列入第 4 节；14.11 的轮询宏是「重试到条件成立」，没有冲突凭据，只作为上限与超时的旁证。
- 06.2 的条件等待只有「循环加条件复查」的结构，没有冲突后丢弃中间结果的语义，同样只作旁证。
- 缺页、路径查找两行的计数笔记未给出，本次也未重跑。
- 业务侧的 `OptimisticLoop` 是示意，未编译。
- **2026-12-28 补了参数之间的约束**：原来只要求次数落盘，没提总时限的起点；只给总时限 30 秒、进程每 20 秒重启一次，起点次次重算，永远到不了上限。第 2 节落地表那一行补上起点落盘，验收办法加一条重启用例，两处都是迁移新增，内核进程不会中途消失，没有对应做法，S13 的模型也没穷举过起点这一半（同一份核对里只有 S44 的模型查过）。另外两处半句话：固定流程第 6 步写明时间上限只在两轮之间查，单轮超时归 S36；第 7 节选型判据写明短退避仍算「立刻」，原来「立刻重做」和草图的退避 20、200 毫秒对不上。扫描报告里「次数、退避和并发数、单轮耗时之间没有关系」查过没改：耗尽返回繁忙是本卡允许的出口，没有破坏本卡的承诺。独立核对（另一位重算了式子和反例）：查出 2 处，其中 1 处是错，已改。
- **2026-12-28 查重回写**：第 1 节「消息可能重复投递」和第 5 节「幂等消费者」两处加一句：没有版本冲突、只挡重复投递的用 S54。

**独立核对（2026-12-14）**：引用共 47 条；改写为完整路径 17 条；行号修正 2 条（`drm_modeset_lock.h` 的宏标签行 175/203 改为 179/204；路径查找 `-ECHILD` 的证据行 930 改为 1867-1869）；说法按源码改写 2 条（NFS 次数上限只在 `softerr` 挂载选项下生效，不是所有软挂载，出处 `nfs4_exception_should_retrans`；缺页重试「靠 `FAULT_FLAG_TRIED` 保证只重试一次」在源码里找不到依据，改为「标明已试过，无只一次的保证」）；删除证据 0 条；补标识符 6 条；计数抽查 6 个、修正 2 个（`while (exception.retry)` 与 `nfs4_handle_exception(` 原数字只在 `fs/nfs/nfs4proc.c` 单文件内成立，整个 `fs/nfs` 为 47、55，已写明口径；`read_seqbegin(` 49 个文件、`read_seqcount_begin(` 44 个文件、`drm_modeset_backoff` 40 个文件 137 处均在 5% 内）。未能核实：缺页与路径查找两行的规模计数；R6 里异步一侧的第二个调用点只核对了行内容；NFS 退避睡眠一句未逐行核对。
