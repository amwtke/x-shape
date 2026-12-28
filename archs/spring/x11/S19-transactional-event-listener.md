# 事务提交后才发消息（`@TransactionalEventListener`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z16-12`](cases/Z16-12.md)，贴合 · [直接看「照着写」](#照着写)

导读：消息丢了能从别处补回，看「照着写」的第一块骨架。一条都不许丢（发件箱），直接看第二块骨架，前面讲框架的几节可以不读。

## 什么时候照它写

订单改成「已支付」并**提交后**才发消息，回滚就一条不发。「已支付」这类不许丢的消息，照第二块骨架（发件箱）；丢了能从别处补回的（刷新缓存、站内提醒），照第一块。

什么时候别用：「这一步失败就不许下单」的动作不要延后，直接写在事务里。
## 框架固定的流程

收到事件时，当前有实际事务才登记到事务上。到点执行，注意 `AFTER_COMMIT` 挂在 `afterCompletion` 上，不是 `afterCommit`：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/event/TransactionalApplicationListenerSynchronization.java:103-115 -->
```java
@Override
public void afterCompletion(int status) {
	TransactionPhase phase = getTransactionPhase();
	if (phase == TransactionPhase.AFTER_COMMIT && status == STATUS_COMMITTED) {
		processEventWithCallbacks();
	}
	else if (phase == TransactionPhase.AFTER_ROLLBACK && status == STATUS_ROLLED_BACK) {
		processEventWithCallbacks();
	}
	else if (phase == TransactionPhase.AFTER_COMPLETION) {
		processEventWithCallbacks();
	}
}
```

`afterCompletion` 逐个包了 `try`，异常只记日志：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/TransactionSynchronizationUtils.java:188-197 -->
```java
if (synchronizations != null) {
	for (TransactionSynchronization synchronization : synchronizations) {
		try {
			synchronization.afterCompletion(completionStatus);
		}
		catch (Throwable ex) {
			logger.error("TransactionSynchronization.afterCompletion threw exception", ex);
		}
	}
}
```

接口方法 `afterCommit` 不一样。提交流程直接调它，异常会传给调用方：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:813-831 -->
```java
catch (RuntimeException | Error ex) {
	if (!beforeCompletionInvoked) {
		triggerBeforeCompletion(status);
	}
	doRollbackOnCommitException(status, ex);
	throw ex;
}

// Trigger afterCommit callbacks, with an exception thrown there
// propagated to callers but the transaction still considered as committed.
try {
	triggerAfterCommit(status);
}
finally {
	triggerAfterCompletion(status, TransactionSynchronization.STATUS_COMMITTED);
	if (commitListenerInvoked) {
		this.transactionExecutionListeners.forEach(listener -> listener.afterCommit(status, null));
	}
}
```

两种「提交后」写法，抛异常时完全不同：

| 写法 | 抛异常后 | 调用方看到 |
|---|---|---|
| 注解 `AFTER_COMMIT`（默认） | 同阶段其余监听者照做 | **看不到**，只有 error 日志 |
| 实现 `TransactionSynchronization.afterCommit()` | 后面的 `afterCommit` **全跳过**（`invokeAfterCommit` 的循环没有 `try`）；`afterCompletion` 和注解 `AFTER_COMMIT` 仍执行 | **收到异常**，但事务已提交，重试整个请求会重复下单 |

另外，`BEFORE_COMMIT` 监听者抛错会让事务回滚，同阶段后面的不再执行。
## 实现者写什么

在方法上标阶段即可。响应式事务要用 `TransactionalEventPublisher` 发事件。当前没有事务时，默认**丢弃事件**，只打 debug 日志；标了 `fallbackExecution = true` 则当场执行，异常直接抛给发布方。

## 写错了谁来拦

- 启动时只查一项：非 `BEFORE_COMMIT` 的监听者又标了 `@Transactional`（传播不是 `REQUIRES_NEW` / `NOT_SUPPORTED`）。只有注解方式开启事务管理时才查。
- 提交后直接写库，会「加入」已结束的事务，写了也不提交。要用 `REQUIRES_NEW`。
- 提交后、监听者执行前进程崩溃，事件就没了。Spring Framework 自己**没有发件箱**，下面第二块骨架是照规格卡和通行做法写的，不是框架源码。

## 照着写

### 规则

1. 丢了会出事的消息（已支付、扣款、发货）用可靠版。内存登记在「提交后、发送前」崩溃会丢，且不留任何记录。检查：逐种消息写明丢了怎么办，答不出就用可靠版。
2. 业务事务里只登记或只写表，不调消息队列；回滚就什么都不发。检查：事务方法里没有发送调用。
3. 提交抛异常时结果不明：不发，也不当成一定回滚。检查：基本版记 `COMMIT_UNKNOWN`，核对时先查订单；可靠版把异常原样抛给调用方，不另外发或补，发不发只看表里有没有这一行。
4. 提交后的发送自己捕获异常，不抛给业务调用方，一条失败不影响别的。检查：两版都是每条单独 `try`，`RuntimeException` 和 `Error` 都接。用 Spring 时也一样，别让异常从 `afterCommit()` 出去。
5. 补偿记录用独立事务写；它写失败时打带完整内容的 ERROR 日志，不吞不抛。检查：日志里能照着人工补发。
6. 可靠版：发件箱行和订单状态在同一个事务里写入。检查：两个写操作用同一个 `tx`。
7. 至少一次：收到队列确认才标已发；`messageId` 由订单号算出；消费方把去重记录和业务写入放同一事务。检查：同一消息投两次，积分只加一次。
8. 投递有每轮上限、租约、领取次数上限。一次只领一条，领取时就记次数；超限转 `DEAD` 并告警，不删。检查：队列一直不通、`markSent` 一直失败、进程一发这条就崩溃，三种情况都能看到告警和 `DEAD` 行。

### 骨架

示意，已编译，未运行（Java 21）。基本版：内存登记、提交后发、失败记补偿。只用于丢得起的消息。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;

record OrderPaid(String messageId, String orderId) {}
enum Reason { PUBLISH_FAILED, COMMIT_UNKNOWN }
record Failed(OrderPaid message, Reason reason) {}
// commit、rollback 无论成败都要归还连接
interface Tx { boolean markPaid(String orderId); void commit(); void rollback(); }
interface Database { Tx begin(); boolean isPaid(String orderId); }
interface Publisher { void publish(OrderPaid message); }
/** 补偿表。每个方法用自己的连接和事务，不能复用业务事务。 */
interface CompensationStore {
    void save(Failed failed, String error);    // 同一 messageId 再存就覆盖，不报主键冲突
    List<Failed> due(int limit);      // 只取几分钟前的行，最久没试过的排前面
    void remove(String messageId);
    void later(String messageId);
}

final class Work {                    // 一个事务一本账
    final Tx tx;
    private final Map<String, OrderPaid> pending = new LinkedHashMap<>();
    private boolean open = true;
    Work(Tx tx) { this.tx = tx; }
    void markPaid(String orderId) {
        if (!open) throw new IllegalStateException("事务已结束");
        // 规则 2：只登记不发送；订单真的从未支付变成已支付才记
        if (tx.markPaid(orderId)) pending.put(orderId, new OrderPaid("order-paid:" + orderId, orderId));
    }
    List<OrderPaid> seal() { open = false; return List.copyOf(pending.values()); }
}

final class AfterCommit {
    private static final System.Logger LOG = System.getLogger("after-commit");
    private final Database db;
    private final Publisher publisher;
    private final CompensationStore store;
    AfterCommit(Database db, Publisher publisher, CompensationStore store) {
        this.db = Objects.requireNonNull(db); this.publisher = Objects.requireNonNull(publisher); this.store = Objects.requireNonNull(store);
    }
    void inTransaction(Consumer<Work> business) {
        Work work = new Work(db.begin());
        try { business.accept(work); }
        catch (RuntimeException | Error ex) {
            try { work.tx.rollback(); } catch (RuntimeException r) { ex.addSuppressed(r); }   // 规则 2：账本随 work 丢弃
            throw ex;
        }
        List<OrderPaid> messages = work.seal();
        try { work.tx.commit(); }
        catch (RuntimeException | Error ex) {
            messages.forEach(m -> keep(new Failed(m, Reason.COMMIT_UNKNOWN), ex));   // 规则 3：结果不明，不发，留给核对
            throw ex;
        }
        for (OrderPaid m : messages) {
            try { publisher.publish(m); }          // 规则 4：已提交，逐条捕获
            catch (RuntimeException | Error ex) { keep(new Failed(m, Reason.PUBLISH_FAILED), ex); }   // Error 也接住，后面的照发
        }
    }
    private void keep(Failed failed, Throwable cause) {
        try { store.save(failed, String.valueOf(cause)); } catch (RuntimeException | Error ex) {               // 规则 5
            ex.addSuppressed(cause);
            LOG.log(System.Logger.Level.ERROR, "补偿记录写入失败，需人工处理: " + failed, ex);
        }
    }
    void reconcile() {                             // 定时任务调用
        for (Failed f : store.due(100)) {
            String id = f.message().messageId();
            try {
                // 规则 3：提交结果不明的，订单确实已支付才补发
                if (f.reason() == Reason.PUBLISH_FAILED || db.isPaid(f.message().orderId())) publisher.publish(f.message());
                store.remove(id);
            } catch (RuntimeException | Error ex) {    // 规则 4
                LOG.log(System.Logger.Level.WARNING, "补发失败 " + id, ex);
                try { store.later(id); }           // 这一步再抛错会中断整批、停掉定时任务
                catch (RuntimeException | Error again) { LOG.log(System.Logger.Level.ERROR, "改补偿记录失败 " + id, again); }
            }
        }
    }
}
final class PaymentCallback {          // 调用方；装配时 new AfterCommit(db, publisher, store)
    private final AfterCommit engine;
    PaymentCallback(AfterCommit engine) { this.engine = engine; }
    void onPaid(List<String> orderIds) {           // 一个事务可以改多张订单
        engine.inTransaction(work -> orderIds.forEach(id -> work.markPaid(Objects.requireNonNull(id))));
    }
}
```

可靠版（发件箱）：消息不许丢时用。发件箱表至少这几列：

- `message_id`（唯一索引）、`order_id`、`last_error`；`status`：`PENDING` 待发、`SENT` 已发、`DEAD` 放弃。
- `claims` 领取次数，插入时 0；`next_at` 下次到期时间，插入时为当前时间。
- 领取是一个事务：挑一行 `PENDING` 且 `next_at <= now`（如 `for update skip locked`），`claims` 加 1，`next_at` 推到 `now + lease`。

想提交后马上投，可在 `commit` 返回后给投递线程发个信号（别在业务线程里投），定时轮询照留；不做的话，空闲时最多多等约 1 秒。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

record OutboxRow(String messageId, String orderId, int claims) {}   // claims 含本次领取
// commit、rollback 无论成败都要归还连接
interface Tx { boolean markPaid(String orderId); void insertOutbox(String messageId, String orderId); void commit(); void rollback(); }
interface Database { Tx begin(); }
interface Outbox {                                 // 每个方法自成一个事务
    /** 原子地取走一行到期的待发行：领取次数加 1，下次到期时间推后 lease。 */
    Optional<OutboxRow> claimOne(Instant now, Duration lease);
    void markSent(String messageId);
    // 下面两个只改还没发出的行：租约过期后慢的那个实例不能把已发的行改回待发
    void markRetry(String messageId, Instant nextAt, String error);
    void markDead(String messageId, String error);
}
/** 收到队列确认才返回；超时或拒绝抛异常。 */
interface Broker { void publishAndAwaitAck(String messageId, String orderId, Duration timeout); }
interface Alarm { void raise(String what); }

final class PaymentService {                       // 调用方
    private final Database db;
    PaymentService(Database db) { this.db = db; }
    void onPaid(List<String> orderIds) {
        Tx tx = db.begin();
        try {
            for (String id : orderIds.stream().sorted().toList()) {   // 固定加锁顺序，防死锁
                // 规则 1、2、6：不许丢的消息只写表，和订单状态同一个事务
                if (tx.markPaid(id)) tx.insertOutbox("order-paid:" + id, id);
            }
        } catch (RuntimeException | Error ex) {
            try { tx.rollback(); } catch (RuntimeException r) { ex.addSuppressed(r); }
            throw ex;
        }
        tx.commit();   // 规则 3：抛错就抛给调用方；行和订单同生共死，不用另外补
    }
}

final class Relay {
    private static final System.Logger LOG = System.getLogger("relay");
    private static final int BATCH = 50, MAX_CLAIMS = 10;
    private final Outbox outbox;
    private final Broker broker;
    private final Alarm alarm;
    private final Duration timeout, lease;
    Relay(Outbox outbox, Broker broker, Alarm alarm, Duration timeout, Duration lease) {
        // 规则 8：一次领一条，租约长于一条的发送超时，留一倍余量给记账
        if (lease.compareTo(timeout.multipliedBy(2)) <= 0) throw new IllegalStateException("租约太短");
        this.outbox = outbox; this.broker = broker; this.alarm = alarm; this.timeout = timeout; this.lease = lease;
    }
    void start(ScheduledExecutorService timer) {   // 装配：启动时挂一次
        timer.scheduleWithFixedDelay(() -> {
            // 任务抛出异常会让定时器永久停掉，必须接住
            try { runOnce(); } catch (RuntimeException | Error ex) { LOG.log(System.Logger.Level.ERROR, "投递轮次失败", ex); }
        }, 1, 1, TimeUnit.SECONDS);
    }
    void runOnce() {
        for (int i = 0; i < BATCH; i++) {          // 规则 8：每轮上限
            // 一次领一条：整批领走时进程崩溃，没轮到的行也会白记次数
            Optional<OutboxRow> claimed = outbox.claimOne(Instant.now(), lease);
            if (claimed.isEmpty()) return;
            OutboxRow row = claimed.get();
            try { deliver(row); } catch (RuntimeException | Error ex) { LOG.log(System.Logger.Level.ERROR, "处理失败 " + row, ex); }   // 规则 4：只影响这一条
        }
    }
    private void deliver(OutboxRow row) {
        // 规则 8：前几次没记下结果（标记失败、进程崩溃），不再发
        if (row.claims() > MAX_CLAIMS) { dead(row, "领取次数超限"); return; }
        try { broker.publishAndAwaitAck(row.messageId(), row.orderId(), timeout); }
        catch (RuntimeException | Error ex) {
            if (row.claims() < MAX_CLAIMS) outbox.markRetry(row.messageId(), Instant.now().plusSeconds(1L << row.claims()), ex.toString());
            else dead(row, ex.toString());
            return;
        }
        outbox.markSent(row.messageId());          // 规则 7：确认后才标；此前崩溃会重发
    }
    private void dead(OutboxRow row, String why) {  // 规则 8：先告警再改状态，改状态失败下次还会再告
        alarm.raise("消息进入 DEAD: " + row.messageId() + " " + why);
        outbox.markDead(row.messageId(), why);
    }
}
interface ConsumerTx { boolean insertIfAbsent(String messageId); void addPoints(String orderId); void commit(); void rollback(); }
interface ConsumerDb { ConsumerTx begin(); }
final class PointsConsumer {
    private final ConsumerDb db;
    PointsConsumer(ConsumerDb db) { this.db = db; }
    void onMessage(String messageId, String orderId) {
        ConsumerTx tx = db.begin();
        try {
            if (tx.insertIfAbsent(messageId)) tx.addPoints(orderId);   // 规则 7：去重和写入同一事务
            tx.commit();
        } catch (RuntimeException | Error ex) {
            try { tx.rollback(); } catch (RuntimeException r) { ex.addSuppressed(r); }
            throw ex;                              // 让队列重投
        }
    }
}
```

### 边界情况

- 空订单号：基本版调用方拒绝 `null`；可靠版由 `markPaid` 返回 `false`。
- 重复回调、并发回调：`markPaid` 必须是条件更新（未支付才改），只有一次返回 `true`；`messageId` 列加唯一索引。
- 超时或结果不明：见规则 3、7。两版发送超时都可能已经送达，补发会重复，消费方一律要按 `messageId` 去重。基本版的 `publish` 在业务线程里调，实现要自带超时。
- 数量上限：基本版按一个事务几条算，不设上限；可靠版每轮 50 条，逐条领取（每条多一次查询，换来次数记得准）。积压量要监控。
- 队列长时间不通：可靠版领取 10 次（退避合计约 17 分钟）后转 `DEAD`，不会自己再发。业务里要有把 `DEAD` 行改回待发、`claims` 清零的入口。
- `markSent` 一直失败、毒消息让进程反复崩溃：领取次数照涨，超限进 `DEAD`。前一种其实已经送到过，所以 `DEAD` 不等于没送到。
- 长时间运行：已发的行和去重记录要定期清理；`DEAD` 行要有人处理。
- 顺序：两版都不保证消息顺序。要顺序时消费方按订单状态判断，不要假设先发先到。
- 嵌套事务、保存点：骨架没有处理，业务里要保证只有最外层提交后才发。

### 和规格卡不一样的地方

- 发件箱两边一致：不许丢的消息都要求和业务数据同事务落表，规格卡的骨架就指到本页的可靠版。规格卡第 5 节的草图记在内存里，进程崩了会丢，只对应本页的基本版。
- 规格卡要求条数可能无限多的种类有预算，并处理到空。基本版一个事务里只有几条，条数有上限，按规格卡可以不写预算；记录可能很多时要加上。
- 框架在没有事务时默认静默丢弃。骨架只提供事务内登记的入口，听骨架。
- 规格卡现在要求请求线程上的收尾写明条数上限和单条超时，算出来装得进时限（R13）。基本版在业务线程里发，骨架没有限条数，也没有这项检查，听规格卡。
- 规格卡现在要求重试有次数上限和间隔，用完转死信（R12）。基本版的补偿任务会一直重试下去，听规格卡；可靠版有上限。
