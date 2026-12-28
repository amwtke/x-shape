# 块里逐项重试，试完再决定跳过还是失败（RetryTemplate）

[← 返回](README.md) · [规格卡](../../../shapes/S44-backoff-retry.md) · 实例 [`Z07-06`](cases/Z07-06.md)，贴合 · [直接看「照着写」](#照着写)

属于 S44 退避重试：读、处理、写各自原地重做。和 [单次调用的退避重试](../../spring/x7/S44-retry-with-backoff.md) 的不同：这里重试和等待都在块事务里面，用完以后交给 [跳过额度](S46-skip-quota.md)。

## 什么时候照它写

批量任务里偶尔撞上死锁、连接瞬断，原地再做一次就好；做不成的数据问题则跳过记下（记几条该停见 [坏件容忍额度](S46-skip-quota.md)）。业务例子：批量代发逐笔算金额、整块写入，写库偶尔死锁。
什么时候别用：要等几分钟以上；处理器里调付款一类不能重做的接口（改用 [单次调用的退避重试](../../spring/x7/S44-retry-with-backoff.md)，一笔一记账）。

## 框架固定的流程

开了容错，每次读、每条处理、整块写各交给 `RetryTemplate` 执行。用完抛 `RetryException`，原因是最后一次异常。读和处理拿这个原因去问跳过策略：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:933-942 -->
```java
private void doSkipInRead(RetryException retryException, StepContribution contribution) {
	Throwable cause = retryException.getCause();
	if (this.skipPolicy.shouldSkip(cause, contribution.getStepSkipCount())) {
		this.compositeSkipListener.onSkipInRead(cause);
		contribution.incrementReadSkipCount();
	}
	else {
		throw new NonSkippableReadException("Skip policy rejected skipping item", cause);
	}
}
```

写的重试在同一个事务里做。重试后虽然没抛错，但事务已被标成只能回滚时，按「重试用完」处理，可跳过的接着进 [逐条重做](../x15/S53-scan-for-bad-item.md)：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1065-1078 -->
```java
if (status.isRollbackOnly()) {
	if (retriedFailure != null) {
		// a write attempt failed and the retry went on in the same, now
		// doomed, transaction: further attempts cannot commit. The retry is
		// handled as exhausted, with the exception of the failed attempt as
		// its cause, so that the skip policy and the scan of the chunk in
		// new transactions can recover it
		throw new RetryException(
				"The retried chunk write completed without an exception, but the transaction is rollback-only",
				retriedFailure);
	}
	throw new SilentlyRolledBackException(
			"The chunk write completed without an exception, but the transaction is rollback-only");
}
```

## 实现者写什么

给 `retryPolicy`，或者给 `retry(异常类)` 加 `retryLimit(次数)`。装配器这样拼：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/builder/ChunkOrientedStepBuilder.java:460-472 -->
```java
if (this.retryPolicy == null) {
	if (!this.retryableExceptions.isEmpty() || this.retryLimit > 0) {
		// Default to Exception.class when retryLimit is set without explicit
		// retry() configuration. This prevents retrying fatal JVM errors like
		// OutOfMemoryError and StackOverflowError.
		Set<Class<? extends Throwable>> exceptions = this.retryableExceptions.isEmpty()
				? Set.of(Exception.class) : this.retryableExceptions;
		this.retryPolicy = RetryPolicy.builder().maxRetries(this.retryLimit).includes(exceptions).build();
	}
	else {
		this.retryPolicy = throwable -> false;
	}
}
```

`retryLimit` 是首次之外再试几次，缺省 0。这样拼出来的策略固定隔 1 秒，没有抖动和总时限；要别的自己建 `retryPolicy`，这时 `retry()`、`retryLimit()` 不起作用。

步骤一级另有 `startLimit`：同一个任务实例里这个步骤最多启动几次，超过抛 `StartLimitExceededException`。缺省等于不限。它不隔时间、不看异常，只拦反复重跑。

老写法 `FaultTolerantStepBuilder` 已标记废弃，新代码不照它。它会自动把一些内部异常排除在重试、跳过之外；新装配器只认你给的名单。

## 写错了谁来拦

几乎没有：

- 没调 `faultTolerant()`，重试配置不起作用也不提示。
- 只写 `retry(X.class)` 不写 `retryLimit`，重试 0 次。
- 只写 `retryLimit` 不写 `retry`，所有 `Exception` 都重试。
- 读的重试是再调一次 `read()`。以 `FlatFileItemReader` 为例，解析失败时这一行已经走过去，再调读到的是下一行；下一次读成了就不问跳过策略，坏行不进跳过记录（按 `doRead` 和读取器源码读出，没有跑过）。

## 照着写

### 规则

1. 重试名单只放暂时性异常（死锁、锁超时、连接瞬断），跳过名单只放数据问题，两者不相交，启动时校验。检查：配重叠名单启动失败。
2. 次数、首次间隔、间隔上限、整块的等待总预算都显式给；间隔递增加抖动。总预算加执行时间要小于事务超时。检查：配零或负数启动失败。
3. 读不重试解析类错误；只有读指针确定没动的连接错误才重试。检查：坏行出现在跳过记录里。（不在骨架里）
4. 写按业务键 upsert，同一事务里再写一次不多出行。检查：让第一次写到一半抛错，结果行数正确。
5. 处理器只计算和查询，不发有副作用的请求。检查：处理两次，外部没有多出动作。
6. 重试名单里的暂时性异常试完了还不成，多半是库或下游整个出了事：让整步失败，等恢复后重跑，不当坏数据跳过，也不占坏件额度。只有数据问题跳过记下，条数只从记录表数（同 [坏件容忍额度](S46-skip-quota.md)），不另设内存计数器。两张名单都不在的错，本页骨架原样抛出、整步失败；要「试够次数再记下、占额度」的，照坏件容忍额度那页的规则 1。检查：一直死锁时步骤失败、跳过记录为空；失败后原样重跑，在同一条再次超额。
7. 等待能被中断打断，中断后不再试。检查：置中断后立即退出。
8. 用本框架时：`faultTolerant()`、`retry`、`retryLimit` 一起写，或整个用 `retryPolicy`。（不在骨架里）

### 骨架

示意，已编译；另写 `main` 用内存实现跑过：暂时故障后成功、试完仍失败、数据问题跳过、额度恰好用完、超额、超额后原样重跑、修好后重跑、中断、名单重叠（Java 21）。没有接真的数据库。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.ThreadLocalRandom;

class Deadlock extends RuntimeException {}          // 暂时性：适配层把数据库的相应错误转成它
class BadRecord extends RuntimeException {}         // 数据问题

record FaultRules(Set<Class<? extends RuntimeException>> retryOn, Set<Class<? extends RuntimeException>> skipOn,
        int maxRetries, Duration firstDelay, Duration maxDelay, Duration waitBudget, int skipLimit) {
    FaultRules {
        for (Class<?> r : retryOn)                  // 规则 1：两张名单不许有包含关系
            for (Class<?> s : skipOn)
                if (r.isAssignableFrom(s) || s.isAssignableFrom(r))
                    throw new IllegalArgumentException("重试名单和跳过名单重叠");
        if (maxRetries < 1 || firstDelay.toMillis() < 2 || maxDelay.compareTo(firstDelay) < 0
                || !waitBudget.isPositive() || skipLimit < 0)    // 规则 2
            throw new IllegalArgumentException("重试配置不合法");
    }
    static boolean matches(Set<Class<? extends RuntimeException>> set, Throwable t) {
        return set.stream().anyMatch(c -> c.isInstance(t));
    }
}

interface Step<T> { T run(); }

final class Retrier {
    private final FaultRules rules;
    private long waitedMillis;                      // 规则 2：一个块共用一份等待预算
    Retrier(FaultRules rules) { this.rules = rules; }

    <T> T call(Step<T> step) {
        long delay = rules.firstDelay().toMillis();
        for (int retry = 0; ; retry++) {
            try {
                return step.run();
            } catch (RuntimeException e) {
                long sleep = delay + ThreadLocalRandom.current().nextLong(delay / 2); // 封顶后也要抖
                if (!FaultRules.matches(rules.retryOn(), e) || retry >= rules.maxRetries()
                        || waitedMillis + sleep > rules.waitBudget().toMillis())
                    throw e;                        // 规则 6：原样抛出，由外面决定能不能跳
                try {
                    Thread.sleep(sleep);            // 规则 7
                } catch (InterruptedException stop) {
                    Thread.currentThread().interrupt();
                    throw e;
                }
                waitedMillis += sleep;
                delay = Math.min(delay * 2, rules.maxDelay().toMillis());
            }
        }
    }
}

record Payee(String id, long baseCents) {}
record Payout(String key, long cents) {}

/** work 正常返回就提交，抛异常就回滚。 */
interface Tx { void run(Runnable work); }
interface Rates { long bonusCents(String payeeId); }          // 规则 5：只查询
interface PayoutTable { void upsert(List<Payout> rows); }     // 规则 4：按 key 覆盖
interface SkipLog {                                            // 两个方法都自己开事务提交
    /** 按 (batch,id) 覆盖记一条；返回本批里 id 不大于它、还没解决的全部 id。 */
    Set<String> saveAndOpen(String batch, String id, String errorType);
    void resolve(String batch, String id);                     // 没有记录时什么也不做
}

final class PayoutChunk {
    private final Tx tx;
    private final Rates rates;
    private final PayoutTable table;
    private final SkipLog skips;
    private final FaultRules rules;

    PayoutChunk(Tx tx, Rates rates, PayoutTable table, SkipLog skips, FaultRules rules) {
        this.tx = tx;
        this.rates = rates;
        this.table = table;
        this.skips = skips;
        this.rules = rules;
    }

    /** chunk 由调用方按收款人 id 升序读出。读的重试放在读取适配器里，只管连接错误。 */
    void run(String month, List<Payee> chunk) {
        Retrier retrier = new Retrier(rules);
        Set<String> ok = new HashSet<>();           // 本块里这次做成了的 id
        tx.run(() -> {
            List<Payout> rows = new ArrayList<>();
            for (Payee p : chunk) {
                try {
                    long cents = retrier.call(() -> p.baseCents() + rates.bonusCents(p.id()));
                    rows.add(new Payout(month + ":" + p.id(), cents));
                    ok.add(p.id());
                } catch (RuntimeException e) {
                    if (!FaultRules.matches(rules.skipOn(), e)) throw e;    // 规则 6
                    // 规则 6：条数从记录表数，重跑不清零；存不下就带着原异常往外抛
                    Set<String> open;
                    try {
                        open = new HashSet<>(skips.saveAndOpen(month, p.id(), e.getClass().getSimpleName()));
                    } catch (RuntimeException saveFailed) {
                        saveFailed.addSuppressed(e);
                        throw saveFailed;
                    }
                    open.removeAll(ok);             // 本块里已经做成、还没来得及标解决的不算
                    if (open.size() > rules.skipLimit()) throw new IllegalStateException("坏数据超过额度", e);
                }
            }
            retrier.call(() -> {                    // 规则 4：同一事务里可能写第二遍
                table.upsert(rows);
                return null;
            });
        });
        ok.forEach(id -> skips.resolve(month, id)); // 提交之后才标已解决
    }
}

/** 装配。 */
final class PayoutWiring {
    static PayoutChunk build(Tx tx, Rates rates, PayoutTable table, SkipLog skips) {
        FaultRules rules = new FaultRules(Set.of(Deadlock.class), Set.of(BadRecord.class),
                3, Duration.ofMillis(100), Duration.ofSeconds(2), Duration.ofSeconds(5), 10);
        return new PayoutChunk(tx, rates, table, skips, rules);
    }
}
```

有的数据库在死锁等错误之后，当前事务已经不能提交，或者已被整个回滚，同一事务里重试没有用。是不是这样看你用的库（本页没有实测）。是的话把重试提到事务外面：回滚后整块重做（骨架没有处理）。

### 边界情况

- 空输入或 null：空块开一个空事务；null 抛空指针。
- 重复或重入：键是月份加收款人，重跑覆盖。跳过记录按同一个键覆盖。原来跳过、这次做成的标已解决。
- 并发：同一个月份只让一个线程跑。记一条和数条数不是一把锁里的两步，几个线程共用一个月份会漏判超额（骨架没有处理）。
- 失败或超时后结果不明：提交结果不明时异常往外抛，重跑靠 upsert。
- 额度：恰好 10 条照常做完，第 11 条先记下再失败，本块回滚。读出来就坏的收款人不在本骨架里记。
- 写失败且是数据问题：骨架整步失败，不知道是哪一条。要找出来照 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md)。
- 数量或时间上限：次数和等待预算有上限。单次调用超时靠各接口实现，骨架没有处理。
- 长时间运行：等待时占着事务和锁，预算要小。

### 和规格卡不一样的地方

- 规格卡硬规则 6 说不在事务里调用和等待；本页按框架做法在块事务里等。这里照本页，前提是只做本库读写和查询、预算很小。对外有副作用的调用听规格卡。
- 框架缺省固定 1 秒、不抖动、无总时限；规格卡硬规则 5、4 要求递增、封顶、抖动和上限。听规格卡，自己建 `retryPolicy`。
- 规格卡硬规则 1 把认不出的错归为结果不明、硬规则 4 要单次超时和总时限；骨架认不出的直接让整步失败，只有等待预算、没有总时限。失败归类这里照本页（更保守），超时和总时限听规格卡。规格卡要求结果不明时先查，本页的写在本库事务里，靠回滚和 upsert，不需要查。调外部接口时听规格卡。
