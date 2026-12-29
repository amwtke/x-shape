# 撞车了就整件事重读重做，限次（RetryInterceptor）

[← 返回](README.md) · [规格卡](../../../shapes/S13-optimistic-retry.md) · 实例 [`Z22-08`](cases/Z22-08.md)，贴合；[`Z15-05`](cases/Z15-05.md)，部分；另见 [`Z23-03`](cases/Z23-03.md)、[`Z26-06`](cases/Z26-06.md)，部分

属于 S13 乐观重试环：不加锁先做，提交时发现版本变了，丢掉本轮结果，从头读起再做一遍。对方超时、繁忙没有版本可比，那是 S44。

## 什么时候照它写

两个人同时审批同一张单子：会签的最后两票同时到，或者一个点同意、一个点驳回。后提交的人读到的已经过时，要重读再判断一次。别的「读、算、带版本条件写」（扣库存、扣余额）用同一个重试环，只换传进去的那段函数。
什么时候别用：重做的那段里已经打了款、发了短信（这些要挪到提交之后）；对方暂时不可用，改用 [退避重试](../../spring/x7/S44-retry-with-backoff.md)；失败要记次数、隔几分钟再来，改用 [死信与挪回](S46-dead-letter-and-move-back.md)。

## 框架固定的流程

每条引擎命令走一条拦截器链。装上重试层以后（缺省没装，见下一节），它套在外面，只接乐观锁异常，缺省重试 3 次（一共执行 4 次），等 50、250、1250 毫秒，用完抛「放弃」。

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/interceptor/RetryInterceptor.java:38-55 -->
```java
        do {
            if (failedAttempts > 0) {
                LOGGER.info("Waiting for {}ms before retrying the command.", waitTime);
                waitBeforeRetry(waitTime);
                waitTime *= waitIncreaseFactor;
            }

            try {

                // try to execute the command
                return next.execute(config, command, commandExecutor);

            } catch (FlowableOptimisticLockingException e) {
                LOGGER.info("Caught optimistic locking exception: {}", e.getMessage(), e);
            }

            failedAttempts++;
        } while (failedAttempts <= numOfRetries);
```

冲突是落库时发现的：带版本号的更新改到 0 行。

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/DbSqlSession.java:621-623 -->
```java
        if (updatedRecords == 0) {
            throw new FlowableOptimisticLockingException(updatedObject + " was updated by another transaction concurrently");
        }
```

并发分支各写各的子执行行，本来撞不上。并行汇合等处对父作用域调 `forceUpdate`，让大家都去改同一行，冲突才会出现。这一步靠写节点行为的代码记得调。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityImpl.java:288-290 -->
```java
        if (forcedUpdate) {
            persistentState.put("forcedUpdate", Boolean.TRUE);
        }
```

异步作业里撞车，走的是失败作业那条路：扣重试次数、隔一会儿再跑（见 [死信与挪回](S46-dead-letter-and-move-back.md)）。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:148-153 -->
```java
        } catch (final FlowableOptimisticLockingException e) {

            try {
                handleFailedJob(e);
            } catch (Exception fe) {
                // no additional handling is needed
```

## 实现者写什么

命令要能整个重做。重试层缺省不在链里（数据库是 CockroachDB 时另有一个 CrDb 版自动装上），要登记到最前面的 `customPreCommandInterceptors`，这样它在事务外面：

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/AbstractEngineConfiguration.java:549-555 -->
```java
    public void initCommandInterceptors() {
        if (commandInterceptors == null) {
            commandInterceptors = new ArrayList<>();
            if (customPreCommandInterceptors != null) {
                commandInterceptors.addAll(customPreCommandInterceptors);
            }
            commandInterceptors.addAll(getDefaultCommandInterceptors());
```

用 JTA 时换 `JtaRetryInterceptor`：发现已经在外层事务里，就直接执行一次、不重试。外部工作者抢作业撞车也是同一思路（`Z26-06`）：只能填次数，两次之间不等。

## 写错了谁来拦

运行时只认异常类型。下面这些没人检查：重试层放进了事务里面；命令对象带着上一轮的字段；命令里直接调了外部接口；新写的汇合逻辑忘了 `forceUpdate`；自己的映射语句漏写版本条件。

## 照着写

### 规则

1. 重试循环全系统只有一处，重做的那段（读、算、写什么）由调用方当函数传进去；业务方法不手写 `while` 加 `catch`。检查：业务类里搜不到重试循环。
2. 传进去的函数只读和算，返回「直接回什么」或「要写什么」。通知、付款这类动作写成待发记录，和单子同一事务提交，提交后另发。检查：注入一次冲突，对外只发一次。
3. 只有带版本条件的写改到 0 行算冲突。业务上的拒绝（余额、库存不够，状态不对，不是你审，已经办过）直接返回，不写库、不重试。提交时超时、断连是结果不明，也不算冲突：异常原样抛出。检查：拒绝和提交抛异常这两种，函数都只跑一次。
4. 每轮重新读、重新判断前提。用户看过的内容（金额、明细）变了，不替他自动重做，返回「请刷新」。检查：改金额和点同意同时发生，单子没被通过。
5. 各写各的子行、却要合起来决定一件事（会签、汇合），每次提交都要改父单的版本；先读父单版本，再读子行。检查：最后两票同时投，单子一定通过。
6. 次数参数只有一种意思：`maxRetries` 是最多重来几次，不含第一次（「最多重来 3 次」就填 3，最多做 4 次；0 是不重来）。次数、总时限、间隔启动时校验；间隔递增、有上限、加抖动；等待被打断就退出并保留中断标志；用完返回「繁忙」并告警。检查：让它一直冲突，函数正好跑 `maxRetries + 1` 次；打断后立即退出。
7. 重试在事务外面，每轮一个新事务；已经在事务里或已经在循环里时直接报错。检查：在事务里调用，抛异常。
8. 后台任务撞车不扣失败次数，另记冲突次数在任务行上，有上限，到了转人工。检查：连续撞车后失败次数不变。

### 骨架

`OptimisticLoop` 不认识审批单，`ApprovalService` 是它的一个用法。换别的业务，只写传给 `run` 的三样：

| 传什么 | 审批（骨架里） | 扣库存这类增减操作 |
|---|---|---|
| 函数里读什么 | 先读单子，再读投票 | 先读库存行和版本，再查这个请求号办过没有 |
| `Answer`：不写库直接回 | 已办过、不是审批人、请刷新 | 已办过、商品不存在、库存不足 |
| `Write`：带版本条件写一次 | 单子、投票、待发事件同一事务 | 按版本扣减、插请求号（唯一键）同一事务 |

投票可以靠「这人投过没有」认出重发。增减操作没有这种现成标记，要调用方带请求号，和改动同一事务落库，否则结果不明后重发会扣两次。读的次序不能反：先查请求号的话，同一请求并发重发时，后一个会读成库存不足，而前一个其实扣成了。记请求号的写法看 [收件记录与业务同事务](../../own/x8/S54-callback-inbox.md)。两页相同的是：请求号是唯一键，和业务改动同一个事务，同号内容不同回错误。次序不同：那一页先插记录、撞主键算重复；本页环里的函数只读只算，所以先查后写，插入放在提交那一步，和版本条件同一个事务，并发重发由唯一键和版本挡住。

示意，Java 21。复核时这一块和下面那块放在一起编译，用内存存储重跑了主路径：最后两票同时投 300 次、同一人点两次、改内容、一直冲突时正好做 4 次。其余几项（非法配置、总时限、提交抛异常、打断、事务里和嵌套调用、代投任务）这次没重跑。接真数据库的读写、事务没有跑；规则 1 只能靠看代码。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.ThreadLocalRandom;
import java.util.function.*;

sealed interface Step<R> {}                                     // 重做的那段每轮返回其中一种
record Answer<R>(R result) implements Step<R> {}                // 规则 3：业务结论，不写库、不重试
record Write<R>(BooleanSupplier commit, R result) implements Step<R> {} // commit：改到 0 行才返回 false
record Policy(int maxRetries, Duration total, Duration firstWait, Duration maxWait) {
    Policy {   // 规则 6：maxRetries 是最多重来几次，不含第一次；连第一次最多做 maxRetries + 1 次
        if (maxRetries < 0 || maxRetries > 10 || total.isNegative() || total.isZero()
                || firstWait.toMillis() < 1 || maxWait.compareTo(firstWait) < 0)
            throw new IllegalArgumentException("重试配置不合法");
    }
}
final class OptimisticLoop {                                    // 规则 1：唯一的重试循环，不认识业务类型
    private static final ThreadLocal<Boolean> ACTIVE = ThreadLocal.withInitial(() -> false);
    private final Policy policy;
    private final BooleanSupplier inTransaction;
    private final Consumer<String> alarm;
    OptimisticLoop(Policy policy, BooleanSupplier inTransaction, Consumer<String> alarm) {
        this.policy = policy; this.inTransaction = inTransaction; this.alarm = alarm;
    }
    <R> R run(String what, Supplier<Step<R>> body, R busy) {
        if (ACTIVE.get() || inTransaction.getAsBoolean())       // 规则 7
            throw new IllegalStateException("不能在事务或另一个重试环里调用");
        ACTIVE.set(true);
        try {
            long deadline = System.nanoTime() + policy.total().toNanos();
            long wait = policy.firstWait().toMillis();
            for (int retried = 0; ; retried++) {
                switch (body.get()) {                           // 规则 4：每轮重读，上一轮的东西不带过来
                    case Answer<R> a -> {
                        if (busy.equals(a.result())) throw new IllegalStateException("「繁忙」只由本环给出");
                        return a.result();
                    }
                    case Write<R> w -> {                        // 规则 3：超时、断连的异常原样抛出
                        if (w.commit().getAsBoolean()) return w.result();
                    }
                }
                long sleep = wait / 2 + ThreadLocalRandom.current().nextLong(wait / 2 + 1);
                if (retried >= policy.maxRetries() || deadline - System.nanoTime() <= sleep * 1_000_000) {
                    alarm.accept("撞车超限 " + what + " 已重来 " + retried + " 次");
                    return busy;                                // 规则 6
                }
                try { Thread.sleep(sleep); }
                catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    throw new IllegalStateException("等待重试时被打断", e);
                }
                wait = Math.min(wait * 2, policy.maxWait().toMillis());
            }
        } finally { ACTIVE.set(false); }
    }
}

enum Status { PENDING, APPROVED, REJECTED }
enum Result { APPROVED, REJECTED, RECORDED, ALREADY_DONE, NOT_APPROVER, PLEASE_REFRESH, BUSY }
record Sheet(String id, int version, int contentVersion, Status status, Set<String> approvers) {}
record Vote(String approver, boolean agree, int seenContentVersion) {}
interface SheetStore {
    Sheet load(String id);                                      // 读已提交的最新值
    Set<String> voted(String id);
    /** 单子版本还是 expected 才写，单子、投票、待发事件同一事务。版本变了返回 false，别的失败抛异常。 */
    boolean commit(int expected, Sheet next, Vote vote, String event);
}
final class ApprovalService {                                   // 用法示例：接口层直接调 vote
    private final OptimisticLoop loop;
    private final SheetStore store;
    ApprovalService(OptimisticLoop loop, SheetStore store) { this.loop = loop; this.store = store; }
    Result vote(String id, Vote v) {
        return loop.run("审批 " + id, () -> {                   // 规则 2：这里只读只算
            Sheet s = store.load(id);                           // 规则 5：先读单子版本，再读投票
            Set<String> voted = store.voted(id);
            if (s.status() != Status.PENDING || voted.contains(v.approver())) return new Answer<>(Result.ALREADY_DONE);
            if (!s.approvers().contains(v.approver())) return new Answer<>(Result.NOT_APPROVER);   // 规则 3
            if (s.contentVersion() != v.seenContentVersion()) return new Answer<>(Result.PLEASE_REFRESH); // 规则 4
            boolean last = voted.size() + 1 == s.approvers().size();
            Status next = !v.agree() ? Status.REJECTED : last ? Status.APPROVED : Status.PENDING;
            Sheet changed = new Sheet(id, s.version() + 1, s.contentVersion(), next, s.approvers()); // 规则 5
            String event = next == Status.PENDING ? null : id + ":" + next;   // 规则 2：待发记录，提交后另发
            Result r = next == Status.PENDING ? Result.RECORDED : Result.valueOf(next.name());
            return new Write<>(() -> store.commit(s.version(), changed, v, event), r);
        }, Result.BUSY);
    }
}
record Job(String sheetId, Vote vote, int retries, int conflicts, Instant due) {}
final class AutoVoteJob {                                       // 超时自动代投；返回值写回任务行，空表示删行
    private final ApprovalService service;
    private final Consumer<Job> manual;
    AutoVoteJob(ApprovalService service, Consumer<Job> manual) { this.service = service; this.manual = manual; }
    Optional<Job> run(Job job, Instant now) {
        Result r = service.vote(job.sheetId(), job.vote());
        if (r == Result.PLEASE_REFRESH || r == Result.NOT_APPROVER) manual.accept(job); // 规则 4：没投成，不能悄悄删行
        if (r != Result.BUSY) return Optional.empty();
        Job next = new Job(job.sheetId(), job.vote(), job.retries(), job.conflicts() + 1, now.plusSeconds(10)); // 规则 8
        if (next.conflicts() < 20) return Optional.of(next);
        manual.accept(next);
        return Optional.empty();
    }
}
final class Wiring {                                            // 「最多重来 3 次」就填 3
    static ApprovalService approvals(SheetStore store, BooleanSupplier inTx, Consumer<String> alarm) {
        var policy = new Policy(3, Duration.ofSeconds(3), Duration.ofMillis(20), Duration.ofMillis(200));
        return new ApprovalService(new OptimisticLoop(policy, inTx, alarm), store);
    }
    static AutoVoteJob autoVotes(ApprovalService s, Consumer<Job> manual) { return new AutoVoteJob(s, manual); }
}
```

扣库存是同一个环的另一个用法。下面是接着上一块的另一个文件，放在同一个包里：它加了结果枚举、库存和请求的记录、存储接口 `StockStore` 和 `StockService`，用的还是上面的 `Step`、`Answer`、`Write` 和 `OptimisticLoop`。两块一起编译过，用内存存储跑过：同一请求号并发重发 300 轮只扣一次、两次都拿到 `DONE`，同号改数量得到 `ID_REUSED`，撞请求号唯一键后重读，最后一件两个请求同时扣一个成、另一个得到 `OUT_OF_STOCK`，商品不存在。

<!-- skel+ -->
```java
enum Taken { DONE, NO_SKU, OUT_OF_STOCK, ID_REUSED, BUSY }
record Stock(long quantity, int version) {}
record Deduct(String requestId, String sku, long quantity) {}   // 请求号由调用方给，重发不换
interface StockStore {
    Stock load(String sku);             // 读已提交的最新值；没有返回 null
    Deduct done(String requestId);      // 扣成过的请求原文；没有返回 null
    /** update … set qty = qty - ?, version = version + 1 where sku = ? and version = ? and qty >= ?
     *  并在同一事务插请求记录（请求号唯一键）。改到 0 行返回 false；撞请求号唯一键时整个事务回滚，
     *  也返回 false；别的失败抛异常。 */
    boolean commit(int expected, Deduct d);
}
final class StockService {
    private final OptimisticLoop loop; private final StockStore store;
    StockService(OptimisticLoop loop, StockStore store) { this.loop = loop; this.store = store; }
    Taken take(Deduct d) {
        if (d.quantity() <= 0) throw new IllegalArgumentException("数量要大于 0");
        return loop.run("扣库存 " + d.sku(), () -> {
            Stock s = store.load(d.sku());                  // 先读库存和版本，再查请求号
            Deduct old = store.done(d.requestId());
            if (old != null) return new Answer<>(old.equals(d) ? Taken.DONE : Taken.ID_REUSED);
            if (s == null) return new Answer<>(Taken.NO_SKU);
            if (s.quantity() < d.quantity()) return new Answer<>(Taken.OUT_OF_STOCK);
            return new Write<>(() -> store.commit(s.version(), d), Taken.DONE);
        }, Taken.BUSY);
    }
}
```

同一个请求号再来：内容一样，回上一次的结果（`DONE`，只有扣成的才记），不重扣；内容不一样，回 `ID_REUSED`。撞唯一键不抛给调用方：环重读一轮就查到那条记录，按这两条回。没扣成（库存不足）没有记录，再来会重新判断。

### 边界情况

- 单子不存在：`load` 要抛异常（存储实现里写），不重试。
- 同一人点两次：第二次读到已投过，返回 `ALREADY_DONE`。
- 一人同意、一人驳回同时到：先提交的算数，另一人重读后得到 `ALREADY_DONE`。
- 提交时超时、断连，结果不明：异常直接抛出，环里不重做。调用者重发时靠「已投过」认出来；扣减类靠请求号（见骨架前的说明）。提交之后还调了别人的接口、不知道对方做没做，看 [退避重试](../../spring/x7/S44-retry-with-backoff.md) 的规则 3。
- 不扣成负数：写语句除了版本条件还带 `qty >= 要扣的数`。版本条件要管用，所有改这一行的入口（补货、后台改数）都得让版本加一。
- 上限：重来 3 次（共做 4 次）、总时限 3 秒。总时限只在两轮之间查，单次读写要自带超时。
- 自动代投时内容变了或人不对：转人工，不静默删任务。
- 改单子内容的入口、待发记录的发送器：骨架没有写。改内容时要在同一事务里把版本号和内容版本一起加一，并清掉已投的票，不然旧票算到新内容上。
- 进程中途死掉：有人等的请求直接报错，不会自动重来；后台任务的冲突次数在任务行上。任务的认领和过期接手骨架没有处理，见 [死信与挪回](S46-dead-letter-and-move-back.md)。

### 和规格卡不一样的地方

- 规格卡要求重试次数落盘。有人当场等结果的请求，本页只记在内存里：进程死了没有谁接着重做。**这里照本页**。会被队列或任务重投的，听规格卡，记在行上。
- 框架缺省不装重试层，异步作业撞车记成一次失败。框架的重试层等待没有抖动和总时限，等待被打断后接着重试。业务代码听规格卡和本页规则 6、8：撞车和失败分开记，被打断就退出。
- 框架用完次数抛「放弃」异常。本页返回 `BUSY`，让接口能告诉用户稍后再点；两种都符合规格卡，听本页。
