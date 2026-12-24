# 用 CAS 推进提交状态（AbstractServerHttpResponse）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 `Z23-15`，部分（手写流转，没有声明的转移图） · [直接看「照着写」](#照着写)

## 什么时候照它写

有一个「过了就回不了头」的点：只许一个人做，过点之后数据只读，做砸了还能再试。
业务例子：订单结算单提交，并发点两次只能提交一次；提交后金额不可改；提交前校验失败可以重交。兑换码、优惠券核销也是这种：先占住，调外部发券，成了记完成，确定没成才放开。状态要落库（业务里多数如此）就照「照着写」的第二块骨架。
别用：状态超过五六个、分支多时，手写 CAS 会看不清，用规格卡的状态机。

## 框架固定的流程

四个状态，一个原子引用。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:47-47 -->
```java
private enum State {NEW, COMMITTING, COMMIT_ACTION_FAILED, COMMITTED}
```

提交时先抢状态。`NEW` 抢到才跑提交前动作；动作失败退到 `COMMIT_ACTION_FAILED`。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:218-235 -->
```java
protected Mono<Void> doCommit(@Nullable Supplier<? extends Mono<Void>> writeAction) {
	Flux<Void> allActions = Flux.empty();
	if (this.state.compareAndSet(State.NEW, State.COMMITTING)) {
		if (!this.commitActions.isEmpty()) {
			allActions = Flux.concat(Flux.fromIterable(this.commitActions).map(Supplier::get))
					.doOnError(ex -> {
						if (this.state.compareAndSet(State.COMMITTING, State.COMMIT_ACTION_FAILED)) {
							getHeaders().clearContentHeaders();
						}
					});
		}
	}
	else if (this.state.compareAndSet(State.COMMIT_ACTION_FAILED, State.COMMITTING)) {
		// Skip commit actions
	}
	else {
		return Mono.empty();
	}
```

抢到之后写状态码、头、Cookie，最后置 `COMMITTED`，再写正文。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:237-248 -->
```java
allActions = allActions.concatWith(Mono.fromRunnable(() -> {
	applyStatusCode();
	applyHeaders();
	applyCookies();
	this.state.set(State.COMMITTED);
}));

if (writeAction != null) {
	allActions = allActions.concatWith(writeAction.get());
}

return allActions.then();
```

## 实现者写什么

服务器适配类只实现 `applyStatusCode`、`applyHeaders`、`writeWithInternal` 这几个「写到底层」的方法（251-285 行），不碰状态。

## 写错了谁来拦

提交后改状态码返回 `false`，加 Cookie 抛异常（128-131 行），头变成只读。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:84-91 -->
```java
public boolean setStatusCode(@Nullable HttpStatusCode status) {
	if (this.state.get() == State.COMMITTED) {
		return false;
	}
	else {
		this.statusCode = status;
		return true;
	}
```

框架的坑：

- 抢输的调用返回 `Mono.empty()`，看起来成功了，传进来的正文没有被写。
- `setStatusCode` 返回的 `false` 很容易没人看。
- CAS 发生在调用 `doCommit` 时，不是订阅时。`setComplete()` 拿到返回值不订阅，状态就停在 `COMMITTING`（从代码可直接看出：改成 `COMMITTED` 的那一步要订阅才跑）。
- `apply*` 抛错时没有回退分支（回退的 `doOnError` 只挂在提交前动作上），状态同样停在 `COMMITTING`。
- 框架里没有收拾停在 `COMMITTING` 的东西。响应跟着请求一起消亡，所以问题不大；业务单据存在库里，会一直卡着。
- `COMMITTING` 期间状态码和头仍可改（这是有意的，给提交前动作用）。

## 照着写

### 规则

1. 改状态必须带旧值比较：内存用 `compareAndSet`，库里用一条 `update … where id = ? and status = ?` 并看影响行数。禁止先查后改。检查：没有不带旧状态条件的改状态语句。
2. 没抢到要返回明确结果（`ALREADY`），不能和做成了一样。检查：返回值能区分两者。
3. 过了提交点，改数据的写入口一律抛异常，不要只返回 `false`。落库时写语句带状态条件，影响 0 行就抛。检查：提交中和提交后改金额都报错。
4. 确定没做成的退回可重试状态；结果说不准的不许退回（记「待核对」或留在提交中）。检查：只有「没发出」和对方明确拒绝两类情况能退回。
5. 进提交中的同一条更新里写下本次请求号和开始时间；收尾更新带「状态 = 提交中 且 请求号 = 本次」，影响 0 行就以库里为准；库里的请求号已经不是本次的，本次按没做成回，不能把别人的结果报给他；本次明明做成了却落不下去（对方没守住规则 7），记错误日志去对账，回「待确认」。检查：收尾语句有这两个条件，收尾落空后比过请求号。
6. 状态落库时必须有定时任务收拾超时停在提交中的单：按请求号问对方，有明确答复才推进；对方说查无此单（请求可能根本没到）就用原请求号补发，前提是对方按号去重且记录保留得比补发期限久（过期后再发会成两笔）；补发期限要远早于转人工的期限；问不清、又不能补发的留着，超过上限转人工。检查：停掉进程再启动，单子最终离开提交中。
7. 外部调用带请求号，用落过库的那个；对方要能按它去重（含还在处理中的）、能查；「明确拒绝」必须是这个请求号的终局，以后同号也不会成功，做不到就不能据此放开，按结果不明处理。检查：接口有查询方法；对方文档写明拒绝后同号不再成交。
8. 进提交中的更新先单独提交，再调外部；整个过程不包在一个事务里。检查：调外部时别的连接已经读得到「提交中」。

### 骨架

状态只在内存里（进程没了，对象也没了）时用这一块。

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.concurrent.atomic.AtomicReference;
enum State { NEW, COMMITTING, FAILED, COMMITTED, UNCERTAIN }
enum Outcome { DONE, ALREADY, FAILED, UNCERTAIN }
/** 只在确定账务没收到请求时抛 */
class NotSentException extends RuntimeException { }
interface Ledger {
    void post(String settlementId, long amount);
}

final class Settlement {
    private final String id;
    private final Ledger ledger;
    private final AtomicReference<State> state = new AtomicReference<>(State.NEW);
    private long amount;
    // 装配：账务实现从外面传进来
    Settlement(String id, Ledger ledger) { this.id = id; this.ledger = ledger; }
    // 规则 3：只有没提交时能改，其余一律抛异常
    synchronized void changeAmount(long value) {
        State s = state.get();
        if (s != State.NEW && s != State.FAILED) {
            throw new IllegalStateException(id + " 处于 " + s + "，金额不可改");
        }
        amount = value;
    }
    Outcome commit() {
        long frozen;
        synchronized (this) {
            // 规则 1：比较旧值再改，只有一个调用者能抢到
            if (!state.compareAndSet(State.NEW, State.COMMITTING)
                    && !state.compareAndSet(State.FAILED, State.COMMITTING)) {
                // 规则 2：没抢到，明确告诉调用方
                return Outcome.ALREADY;
            }
            frozen = amount;
        }
        // 规则 4：默认按结果不明处理，只有确定没做成才退回
        State next = State.UNCERTAIN;
        try {
            if (frozen <= 0) throw new NotSentException();
            ledger.post(id, frozen);
            next = State.COMMITTED;
            return Outcome.DONE;
        } catch (NotSentException e) {
            next = State.FAILED;
            return Outcome.FAILED;
        } catch (RuntimeException e) {
            return Outcome.UNCERTAIN;
        } finally {
            state.set(next);
        }
    }
}

final class SettlementController {
    String onSubmitClicked(Settlement settlement, long amount) {
        settlement.changeAmount(amount);
        return switch (settlement.commit()) {
            case DONE -> "已提交";
            case ALREADY -> "正在提交或已提交";
            case FAILED -> "提交失败，可以重交";
            case UNCERTAIN -> "结果待核对，请勿重复提交";
        };
    }
}
```

状态存在库里时用这一块。`Store` 代替数据库，每个方法对应一条自动提交的语句。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
enum Status { NEW, COMMITTING, FAILED, COMMITTED, MANUAL }
enum Result { DONE, ALREADY, FAILED, PENDING }
enum Answer { PAID, REJECTED, NOT_FOUND, UNKNOWN }  // REJECTED 是该请求号的终局；NOT_FOUND 是查无此单
class NotSentException extends RuntimeException { }  // 只在确定对方没收到时抛
record Row(String id, long amount, Status status, String reqNo, Instant since) { }
interface Store {
    Row find(String id);
    /** update s set status='COMMITTING', req_no=?, since=? where id=? and status in ('NEW','FAILED') */
    int claim(String id, String reqNo, Instant now);
    /** update s set status=? where id=? and status='COMMITTING' and req_no=? */
    int finish(String id, String reqNo, Status to);
    /** update s set amount=? where id=? and status in ('NEW','FAILED') */
    int changeAmount(String id, long amount);
    /** select * from s where status='COMMITTING' and since<? order by since limit ? */
    List<Row> stuck(Instant before, int limit);
}
interface Bank {  // 规则 7：按请求号去重（含在途的），也按请求号查
    Answer pay(String reqNo, long amount);
    Answer query(String reqNo);
}

final class Settlements {
    static final Duration STALE = Duration.ofMinutes(2);    // 要比调银行的超时长得多，否则原请求没结束就补发了
    static final Duration GIVE_UP = Duration.ofHours(24);
    static final Duration RESEND_UNTIL = Duration.ofHours(12);  // 远早于 GIVE_UP：转人工后不会还有补发在路上
    private final Store store;
    private final Bank bank;
    private final Clock clock;
    // 装配：数据库、银行、时钟从外面传进来
    Settlements(Store store, Bank bank, Clock clock) {
        this.store = Objects.requireNonNull(store);
        this.bank = Objects.requireNonNull(bank);
        this.clock = Objects.requireNonNull(clock);
    }
    void changeAmount(String id, long amount) {
        // 规则 3：语句带状态条件，改不到就抛
        if (store.changeAmount(id, amount) == 0) throw new IllegalStateException(id + " 现在不能改金额");
    }
    /** 不要在事务里调用 */
    Result submit(String id) {
        String reqNo = UUID.randomUUID().toString();
        // 规则 1、5、8：一条带旧状态的更新，同时记请求号和时间，立即提交
        // 规则 2：影响 0 行就是没抢到
        if (store.claim(id, reqNo, clock.instant()) == 0) return Result.ALREADY;
        Row row = store.find(id);  // 抢到之后再读，金额已经冻结
        if (row.amount() <= 0) return finish(id, reqNo, Status.FAILED);
        Answer answer = Answer.UNKNOWN;
        try {
            answer = bank.pay(reqNo, row.amount());
        } catch (NotSentException e) {
            return finish(id, reqNo, Status.FAILED);
        } catch (RuntimeException e) {
            System.getLogger("settle").log(System.Logger.Level.WARNING, "结果不明 " + id, e);
        }
        return settle(id, reqNo, answer);
    }
    private Result settle(String id, String reqNo, Answer answer) {
        return switch (answer) {
            case PAID -> finish(id, reqNo, Status.COMMITTED);
            case REJECTED -> finish(id, reqNo, Status.FAILED);
            case NOT_FOUND, UNKNOWN -> Result.PENDING;  // 规则 4：说不准就留在提交中
        };
    }
    private Result finish(String id, String reqNo, Status to) {
        // 规则 5：带「提交中 + 本次请求号」；0 行说明别人已经处理过，以库里为准
        Status now = to;
        if (store.finish(id, reqNo, to) == 0) {
            Row row = store.find(id);
            boolean mine = reqNo.equals(row.reqNo());
            // 对方说本次成了，库里却没把本次记成：钱可能已经出去，不能回「可以重交」
            if (to == Status.COMMITTED && !(mine && row.status() == Status.COMMITTED)) {
                System.getLogger("settle").log(System.Logger.Level.ERROR, "要对账 " + id + " 请求号 " + reqNo);
                return Result.PENDING;
            }
            // 请求号换了：本次已被判成没做成、又被重新抢走。库里现在的结果是别人的，不能当成自己的
            if (!mine) return Result.FAILED;
            now = row.status();
        }
        return switch (now) {
            case COMMITTED -> Result.DONE;
            case FAILED -> Result.FAILED;
            default -> Result.PENDING;
        };
    }
    // 规则 6：收拾超时停在提交中的单；多实例同时跑也只有一个更新成功
    void sweep() {
        Instant now = clock.instant();
        for (Row r : store.stuck(now.minus(STALE), 100)) {
            try {                                    // 一张单出错不能挡住后面的
                Answer answer = Answer.UNKNOWN;
                try {
                    answer = bank.query(r.reqNo());
                    // 规则 6：对方没见过这个号，用原号补发；对方不按号去重就删掉这段
                    // 时间现取：一批处理很久，批次开头的 now 可能早就过时
                    if (answer == Answer.NOT_FOUND && r.amount() > 0
                            && r.since().isAfter(clock.instant().minus(RESEND_UNTIL))) {
                        answer = bank.pay(r.reqNo(), r.amount());  // 补发抛什么都不退回：上一次可能还在路上
                    }
                } catch (RuntimeException e) {
                    System.getLogger("settle").log(System.Logger.Level.WARNING, "查询失败 " + r.id(), e);
                }
                if (answer == Answer.PAID || answer == Answer.REJECTED) {
                    settle(r.id(), r.reqNo(), answer);
                } else if (r.since().isBefore(now.minus(GIVE_UP))) {
                    store.finish(r.id(), r.reqNo(), Status.MANUAL);
                }
            } catch (RuntimeException e) {
                System.getLogger("settle").log(System.Logger.Level.WARNING, "收拾失败 " + r.id(), e);
            }
        }
    }
    // 启动时挂上收拾任务；异常不接住的话，定时任务会从此停掉
    void start(ScheduledExecutorService timer) {
        timer.scheduleWithFixedDelay(() -> {
            try {
                sweep();
            } catch (RuntimeException e) {
                System.getLogger("settle").log(System.Logger.Level.ERROR, "收拾任务失败", e);
            }
        }, 0, 30, TimeUnit.SECONDS);
    }
}

final class Wiring {  // 启动时调一次：建对象，挂上收拾任务
    static Settlements settlements(Store store, Bank bank) {
        Settlements s = new Settlements(store, bank, Clock.systemUTC());
        s.start(Executors.newSingleThreadScheduledExecutor());
        return s;
    }
}

final class SubmitController {
    String onSubmit(Settlements settlements, String id) {
        return switch (settlements.submit(id)) {
            case DONE -> "已提交";
            case ALREADY -> "正在处理或已提交";
            case FAILED -> "提交失败，可以重交";
            case PENDING -> "结果待确认，请勿重复提交";
        };
    }
}
```

### 边界情况

- 空输入或 null：装配时查依赖非空；金额不大于 0 记 `FAILED`。单号不存在时抢占影响 0 行，返回 `ALREADY`，业务里要先校验单号存在。
- 重复或重入、并发：只有抢到的人往下走，其余得到 `ALREADY`。两个收拾任务同时跑，第二个更新影响 0 行。
- 谁都能来抢的（兑换码）：抢占时多记一列是谁抢的。没抢到时，是本人就回「已兑换」或「正在兑换」，是别人就回「无效」，不要都回同一句「已提交」。骨架没有处理。
- 失败或超时后结果不明：内存版记 `UNCERTAIN`，不能再提交，业务里要有人工核对入口。落库版留在提交中，由 `sweep` 问清楚，查无此单就在 12 小时内用原号补发。人工只处理 `MANUAL` 的单，动手前先按原请求号再查一次。抢到之后任何一步意外抛错或进程死掉，也停在提交中，走同一条路。
- 原请求很慢、收拾任务先有了结论：原请求收尾影响 0 行，以库里为准，不覆盖。
- 数量或时间上限：每轮最多 100 条，查不清超过 24 小时转 `MANUAL`。积压超过 100 条且都查不清时，后面的单要等前面的转走；业务里量大就记上次查询时间，按它排序。
- 长时间运行：要给 `(status, since)` 建索引；`MANUAL` 要有告警和处理入口，骨架没有处理。

### 和规格卡不一样的地方

- 框架把转移写在 `compareAndSet` 分支里，没有可枚举的表，也没有定义期检查。状态有分支、超过五六个时，听规格卡：用声明出来的状态机算下一状态。
- 规格卡的状态机不保存当前状态。状态怎么落库，这里照本页第二块：带旧状态条件的更新，否则两个请求会各走一步。
- 框架里重试会跳过提交前动作（230-231 行）。业务代码不要学：每次提交都重新校验。
- 框架的非法操作有的返回 `false`、有的抛异常、有的返回空。业务代码听规格卡：一律明确拒绝。
