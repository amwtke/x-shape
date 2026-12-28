# 失败的消息挪到延时重试队列，不堵后面的（自己写的例子）

[← 返回](../README.md) · [规格卡](../../../shapes/S46-dead-letter.md) · [原地重试的死信页](../../spring-cloud/x7/S46-dead-letter.md) · [直接看「照着写」](#照着写)

这一页不是从框架里摘的，是自己写的。属于 S46 死信转存里「第一次失败就挪走、后面的不等」的那一种：重试的间隔靠延时队列，次数用完才进死信。

## 什么时候照它写

消息处理失败要隔一会儿再试，但**后面的消息不能等**，这条也不能丢。业务例子：收到「订单已支付」事件给用户加积分，积分服务偶尔超时；同类的还有发通知、刷缓存。前提是处理和先后顺序无关。

**什么时候不能用**：同一个键的消息必须按先后处理（记账、订单或审批的状态流转）。这时照[死信页](../../spring-cloud/x7/S46-dead-letter.md)原地重试，让后面的等着。

丢掉的保证要跟提需求的人讲明：**同一分区（同一队列）内的先后没了**，重试的那条会晚于它后面的消息被处理。后到的「退积分」可能先于还在重试的「加积分」执行，业务要是在意，就不属于「和顺序无关」。

别用的还有：有调用者在当场等结果，直接把错误还给它。

## 固定的流程

```mermaid
flowchart LR
    M["主队列取一条"] --> H{"处理"}
    R["重试队列取队头<br/>睡到它的时刻"] --> H
    H -->|"成功"| A["确认"]
    H -->|"暂时性错误，还有次数"| W["写进重试队列<br/>次数、时刻、出处、原因"]
    H -->|"确定性错误，或次数用完"| D["写死信"]
    W -->|"写成了"| A
    D -->|"写成了"| A
    W -->|"写不进去"| S["不确认、退回、告警"]
    D -->|"写不进去"| S
```

主队列和重试队列走同一个处理方法，失败后走同一段「转走再确认」。区别只有两点：重试队列要先等到时刻，次数从信封里接着数。

## 你要填什么

骨架里的 `Source`、`RetryQueue`、`DeadLetterStore` 是自己声明的接口。「退回」指让这条下次再给一次（按位点的队列要把读取位置拨回去：只是不确认，运行中的消费者照样往下读）。重试队列和死信**按消费方各建一套**，不要发回原主题：订阅它的别的消费者会再收一遍。

**怎么等到时刻**，看中间件有什么：

| 中间件能力 | 做法 | 坑 |
|---|---|---|
| 没有延时投递（骨架做的） | 按延时档位各建一个队列，一个档位一个消费线程，取队头、睡到它的时刻 | 睡着时手里拿着未确认的消息，客户端可能因太久不拉取被判失联：分小段睡，每段保活（暂停分区后照常拉取） |
| 发送时可指定投递时刻或延时 | 仍写一条信封，带上时刻；到了才投给重试消费者，收到就处理 | 常有最大延时、精度有限；排队中的条数和最老时间未必查得到，要另外记 |
| 消息过期后转投别的队列 | 一个档位一个「只进不取」的队列，过期转到处理队列 | 有的实现只在队头检查过期：同一队列混用长短时长，短的被长的压住。转投目标没配或写满可能直接丢，要查清是否有确认 |

- 一个档位内时长固定，队头就基本是最早到期的。抖动会让后面的某条比队头早到一点，最多晚处理一个抖动幅度。不要用一个队列混装各种时长再睡队头。
- 时刻由写入方的时钟算、读取方的时钟比，几台机器时钟差多少，就早晚多少。

## 写错了谁来拦

- 先确认再写重试队列：中间崩溃，消息没了，没人报错。
- 写重试队列只管发出去不等结果：同上。
- 业务没按业务号去重：确认一失败，积分加两次。
- 次数从主队列的消息头里读：发送方带个 `attempts=99` 就直接进死信，带一个很大的负数就几乎试不完。
- 下游整个挂了还在照常取：全部消息灌进重试队列，几轮后全进死信。
- 重试队列和死信没人看：消息安静地躺着。

## 照着写

### 规则

1. 只用在处理和顺序无关的消息上；同一个键要按先后处理的照死信页原地重试（不在骨架里）。检查：任意打乱两条消息的处理次序，结果一样。
2. 重试队列或死信**写成功了才确认**手里这条；写不进去（含超时）就不确认、退回、告警、歇一会儿再来。检查：让写入抛错，原消息没被确认。
3. `totalAttempts` 指总共处理几次，含第一次（「重试 3 次」填 4），和死信页一致。次数、最早可再试时刻、出处放在信封里，只由消费方写、消费方读；主队列消息带着同名头也不认。信封带最近一次错误的类名和固定说明（截断，不带报文）。检查：带伪造头的消息仍处理满 4 次。
4. 确定做不成的错（报文格式不对、必填缺失）抛 `Permanent`，直接进死信；认不出的错按暂时性处理。检查：坏报文只处理一次，重试队列是空的。
5. 业务按**消息里的业务号**去重，去重记录和加积分在同一个事务里（先查后写不算）。不能按位点去重：重试队列里的是另一条消息。检查：让确认原消息失败，积分只加一次。
6. 没到时刻不处理；分小段睡、能被打断；停机时手里没做完的不确认、不算次数。间隔逐档加长并加抖动。检查：睡着时中断线程，马上退出，这条还在队列里。
7. 下游整个不行时停下等恢复：`downstreamOk` 回答「现在发请求会不会放行」（打开的时间到了也算会），不会就两边都不取；被熔断拒掉、没发出去的抛 `NotSent`，不算次数；重试队列积压到上限时主队列不取。见 [熔断](../../spring-cloud/x7/S45-circuit-breaker-fallback.md)。检查：熔断打开时两个队列一条没动；打开时间过了能自己恢复；被拒的调用不让次数增加。
8. 重试队列长度、最老一条从首次失败起等了多久、待处理死信数要能取出来（最老时间按各档队头取，是近似值）；进死信、写不进去要告警（按阈值告警在监控系统里配）。检查：快照的条数、待处理数和队列、死信库实际一致，最老时间不为空。

### 骨架

示意，已编译（Java 21）。用内存替身和假时钟跑过（见下面「跑过什么」），没接真的消息中间件和数据库。

死信的记录、状态和写入约定与[死信页](../../spring-cloud/x7/S46-dead-letter.md)相同。这里只声明本页用到的写入和计数。按编号取、列出、改状态和人工重投从那页抄：`Entry.next`、`Summary`、`DeadLetterStore` 的 `get` / `list` / `replace`、整个 `DeadLetterDesk`、`Wiring.desk`。抄来只改两个名字：`BookPaidOrder` 换成 `AddPoints`（`Ledger` 换成 `Points`），`PaidOrderConsumer.reason` 换成 `Failures.reason`。重投抛 `NotSent` 按重投失败记，条目回到待处理。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.util.*;
import java.util.function.BooleanSupplier;
import java.util.function.DoubleSupplier;

record Message(String topic, int partition, long offset, byte[] body) {
    String id() { return topic + "/" + partition + "/" + offset; }
}
/** 主队列取到的东西。headers 是发送方写的，本页从头到尾不读。 */
record Incoming(Message message, Map<String, String> headers) {}
/** 规则 3：信封。只有 Failures 会新建它。attempts 是已经处理过几次。 */
record Retry(Message origin, int attempts, Instant notBefore, Instant firstFailedAt,
        String errorType, String reason) {
    Retry {
        if (attempts < 1) throw new IllegalArgumentException("信封次数不合法");
    }
}
record Parked(int partition, long offset, Retry retry) {}   // 重试队列里的一条

class BizError extends RuntimeException { BizError(String m) { super(m); } }   // 说明是固定话，可以落库
class Permanent extends BizError { Permanent(String m) { super(m); } }         // 规则 4
class NotSent extends RuntimeException {}       // 规则 7：熔断拒掉、请求没发出去

enum State { PENDING, REPLAYING, REPLAYED, DISCARDED }
record Action(String operator, Instant at, String what) {}
record Entry(Message origin, String errorType, String reason, Instant failedAt, State state,
        int attempts, Instant claimedUntil, List<Action> history, long version) {}
interface DeadLetterStore {
    /** 返回即已持久化，失败或超时抛异常。编号已在且原文相同：什么都不改；原文不同：抛异常。 */
    void create(Entry e);
    long pendingCount();
}
interface Source {
    Incoming take() throws InterruptedException;    // 没有就返回 null
    void commit(Message m);                         // 失败抛异常
    void rewind(Message m);                         // 下次从 m 重新给
}
/** 一个延时档位一个。 */
interface RetryQueue {
    void append(Retry r);                           // 返回即已持久化，失败或超时抛异常；多个线程会同时调
    Parked take() throws InterruptedException;      // 队头；没有就返回 null
    void commit(Parked p);
    void rewind(Parked p);
    void keepAlive();                               // 睡着时调，让客户端不被判失联
    long depth();                                   // 规则 8：还没确认的条数。这两个方法别的线程会调，
    Instant oldestFirstFailure();                   // 队头的 firstFailedAt，空则 null；客户端非线程安全就另查
}
interface Time {
    Instant now();
    void sleep(Duration d) throws InterruptedException;
}
interface Alarm { void raise(String what); }        // 自己不抛异常，内容不带报文
interface Points {
    /** 规则 5：eventId 唯一键和加积分在同一事务；加过的直接返回。要带超时。熔断拒掉时抛 NotSent。 */
    void addOnce(String eventId, String userId, long points);
}

/** 报文：业务号,用户,积分。主队列、重试队列、死信重投都走这里。 */
final class AddPoints {
    private final Points points;
    AddPoints(Points points) { this.points = points; }
    void handle(Message m) {
        if (m.body() == null) throw new Permanent("报文为空");                    // 规则 4
        String[] f = new String(m.body(), StandardCharsets.UTF_8).split(",", -1);
        if (f.length != 3 || f[0].isBlank() || f[1].isBlank() || !f[2].matches("[1-9][0-9]{0,8}"))
            throw new Permanent("报文格式不对或缺字段");
        points.addOnce(f[0], f[1], Long.parseLong(f[2]));                         // 规则 5
    }
}

record Policy(int totalAttempts, List<Duration> tiers, double jitter, long backlogLimit) {
    Policy {
        tiers = List.copyOf(tiers);
        if (totalAttempts < 1 || totalAttempts > 20 || tiers.isEmpty() || !(jitter >= 0 && jitter <= 0.5)
                || backlogLimit < 1 || tiers.stream().anyMatch(d -> !d.isPositive()))
            throw new IllegalArgumentException("重试配置不合法");
    }
    int tier(int attempts) { return Math.min(attempts, tiers.size()) - 1; }
}

/** 处理失败以后转去哪。返回 true 表示已经存稳，可以确认手里这条。 */
final class Failures {
    private final Policy policy; private final List<RetryQueue> queues; private final DeadLetterStore dead;
    private final Alarm alarm; private final Time time; private final DoubleSupplier random;
    Failures(Policy policy, List<RetryQueue> queues, DeadLetterStore dead, Alarm alarm, Time time,
            DoubleSupplier random) {
        if (queues.size() != policy.tiers().size()) throw new IllegalArgumentException("每个档位要有一个队列");
        this.policy = policy; this.queues = List.copyOf(queues); this.dead = dead;
        this.alarm = alarm; this.time = time; this.random = random;
    }
    boolean move(Message origin, int attempts, Instant firstFailedAt, RuntimeException error) {
        String type = error.getClass().getName(), reason = reason(error);
        Instant now = time.now();
        boolean give = error instanceof Permanent || attempts >= policy.totalAttempts();   // 规则 3、4
        try {
            if (give) {
                var first = new Action("consumer", now, "进死信");
                dead.create(new Entry(origin, type, reason, now, State.PENDING, attempts, null, List.of(first), 0));
                alarm.raise("消息进死信 " + origin.id());                                  // 规则 8
            } else {
                int tier = policy.tier(attempts);
                long base = policy.tiers().get(tier).toMillis();
                long extra = (long) (base * policy.jitter() * random.getAsDouble());       // 规则 6：抖动
                queues.get(tier).append(new Retry(origin, attempts, now.plusMillis(base + extra),
                        firstFailedAt, type, reason));
            }
            return true;
        } catch (RuntimeException e) {                                                     // 规则 2
            alarm.raise((give ? "写死信失败 " : "写重试队列失败 ") + origin.id() + " " + e.getClass().getName());
            return false;
        }
    }
    static String reason(Throwable e) {          // 规则 3：只留固定话，截到 200 字
        if (!(e instanceof BizError) || e.getMessage() == null) return "";
        return e.getMessage().substring(0, Math.min(200, e.getMessage().length()));
    }
}

/** 主队列消费者和每个档位的重试消费者共用的部分。一个实例一个线程。 */
abstract class Worker implements Runnable {
    static final Duration IDLE = Duration.ofSeconds(1);
    final AddPoints handler; final Failures failures; final Alarm alarm; final Time time;
    final BooleanSupplier downstreamOk;          // 规则 7：现在发请求会放行。不能只看「没打开」
    Worker(AddPoints handler, Failures failures, Alarm alarm, Time time, BooleanSupplier downstreamOk) {
        this.handler = handler; this.failures = failures; this.alarm = alarm; this.time = time;
        this.downstreamOk = downstreamOk;
    }
    /** 做一条。返回 false 表示这次没有进展，调用方歇一下。 */
    abstract boolean step() throws InterruptedException;

    public final void run() {                    // 规则 6：停机就是中断这个线程
        while (!Thread.currentThread().isInterrupted()) {
            try {
                if (!step()) time.sleep(IDLE);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            } catch (RuntimeException e) {       // 取消息出错：歇一下再来，线程不退
                alarm.raise("消费出错 " + e.getClass().getName());
                try { time.sleep(IDLE); } catch (InterruptedException i) { Thread.currentThread().interrupt(); }
            }
        }
    }
    /** 处理一次，决定能不能确认。false：不确认，要退回。 */
    final boolean attempt(Message m, int done, Instant firstFailedAt) {
        try {
            handler.handle(m);
            return true;
        } catch (NotSent e) {
            return false;                                                       // 规则 7：没发出去不算一次
        } catch (RuntimeException e) {
            if (Thread.currentThread().isInterrupted()) return false;           // 规则 6：停机打断不算一次
            Instant first = firstFailedAt != null ? firstFailedAt : time.now();
            return failures.move(m, done + 1, first, e);                        // 规则 2：转走成功才 true
        } catch (Error e) {                      // 不进重试和死信：告警，调用方退回后继续往外抛
            alarm.raise("处理抛 Error " + m.id() + " " + e.getClass().getName());
            throw e;
        }
    }
}

final class MainConsumer extends Worker {
    private final Source source; private final List<RetryQueue> queues; private final long limit;
    MainConsumer(Source source, List<RetryQueue> queues, long limit, AddPoints handler, Failures failures,
            Alarm alarm, Time time, BooleanSupplier downstreamOk) {
        super(handler, failures, alarm, time, downstreamOk);
        this.source = source; this.queues = queues; this.limit = limit;
    }
    boolean step() throws InterruptedException {
        if (!downstreamOk.getAsBoolean() || queues.stream().mapToLong(RetryQueue::depth).sum() >= limit)
            return false;                                                        // 规则 7：不取
        Incoming in = source.take();
        if (in == null) return false;
        Message m = in.message();                                                // 规则 3：不读 headers
        boolean ok = false;
        try {
            if (attempt(m, 0, null)) {                                           // 规则 3：次数从 0 数
                source.commit(m);                                                // 规则 2
                ok = true;
            }
        } catch (RuntimeException e) {           // 确认失败：原消息会再来，靠规则 5
            alarm.raise("确认失败 " + m.id() + " " + e.getClass().getName());
        } finally {
            if (!ok) source.rewind(m);           // 规则 2、6：没确认的都退回
        }
        return ok;
    }
}

final class RetryWorker extends Worker {
    private static final Duration SLICE = Duration.ofSeconds(1);
    private final RetryQueue queue;
    RetryWorker(RetryQueue queue, AddPoints handler, Failures failures, Alarm alarm, Time time,
            BooleanSupplier downstreamOk) {
        super(handler, failures, alarm, time, downstreamOk);
        this.queue = queue;
    }
    boolean step() throws InterruptedException {
        if (!downstreamOk.getAsBoolean()) return false;                          // 规则 7
        Parked p = queue.take();
        if (p == null) return false;
        Retry r = p.retry();
        boolean ok = false;
        try {
            for (Duration left; (left = Duration.between(time.now(), r.notBefore())).isPositive(); ) {
                time.sleep(left.compareTo(SLICE) < 0 ? left : SLICE);            // 规则 6
                queue.keepAlive();
            }
            if (downstreamOk.getAsBoolean() && attempt(r.origin(), r.attempts(), r.firstFailedAt())) {
                queue.commit(p);                 // 新信封或死信已存稳，或处理成功
                ok = true;
            }
        } catch (RuntimeException e) {
            alarm.raise("重试队列出错 " + r.origin().id() + " " + e.getClass().getName());
        } finally {
            if (!ok) queue.rewind(p);            // 规则 2、6：含停机打断
        }
        return ok;
    }
}

record Snapshot(long retryDepth, Duration oldestWait, long deadPending) {        // 规则 8
    static Snapshot of(List<RetryQueue> queues, DeadLetterStore dead, Time time) {
        Instant oldest = queues.stream().map(RetryQueue::oldestFirstFailure).filter(Objects::nonNull)
                .min(Comparator.naturalOrder()).orElse(null);
        return new Snapshot(queues.stream().mapToLong(RetryQueue::depth).sum(),
                oldest == null ? Duration.ZERO : Duration.between(oldest, time.now()), dead.pendingCount());
    }
}

/** 装配：首次 + 重试 3 次，三个档位三个队列；返回的每个 Worker 起一个线程，停机时全部中断再 join。 */
final class Wiring {
    static final Policy POLICY = new Policy(4,
            List.of(Duration.ofSeconds(5), Duration.ofSeconds(30), Duration.ofMinutes(5)), 0.2, 10_000);
    static List<Worker> workers(Policy policy, Source source, List<RetryQueue> queues, DeadLetterStore dead,
            Points points, Alarm alarm, Time time, DoubleSupplier random, BooleanSupplier downstreamOk) {
        var failures = new Failures(policy, queues, dead, alarm, time, random);
        var handler = new AddPoints(points);
        List<Worker> all = new ArrayList<>();
        all.add(new MainConsumer(source, queues, policy.backlogLimit(), handler, failures, alarm, time, downstreamOk));
        for (RetryQueue q : queues) all.add(new RetryWorker(q, handler, failures, alarm, time, downstreamOk));
        return all;
    }
}
```

### 跑过什么

一次性的测试程序，没有放进仓库。队列、死信、积分库是内存替身，时钟是假的（睡眠直接拨表），停机那两项用真线程和真睡眠。

跑过：处理成功即确认；超时一次后到时刻重试成功，期间后面的消息照常处理；一直失败处理满 4 次进死信、间隔逐档加长；伪造的次数头不起作用；坏报文一次进死信；主队列、重试队列两侧写重试队列失败和写死信失败时不确认；写进重试队列后确认失败、处理成功后确认失败，积分只加一次；在写进重试队列和确认之间、处理成功和确认之间、重试队列确认处模拟被杀（抛 `Error` 后按已确认位置重建消费者）；睡着时、处理中被中断，不确认、次数不变；熔断打开时两队列不取，`NotSent` 不计次数；积压超限时主队列不取；处理抛 `Error` 时告警、退回；两条重复链只加一次；快照三个数；配置不合法启动失败。

另外：按上面的说明把死信页的 `DeadLetterDesk` 等拼进本页骨架，编译通过，重投失败回到待处理、再投成功；`wouldTry` 加进熔断页的 `Breaker`，跑过打开、到时间、半开、关闭。

没跑：任何真的消息中间件和数据库；真的强杀进程；多实例分区再均衡；熔断器和本页消费者接在一起跑；延时投递、过期转投两种做法（只写了做法）。

### 边界情况

- 空输入或 null：报文为空、缺字段抛 `Permanent`，进死信。
- 重复：写重试队列成功、确认原消息失败（或两步之间进程被杀），原消息再来一次，于是可能有两条链同时在试；确认一直失败时，每来一次多一条。重试队列这边确认失败也一样。积分靠业务号只加一次；两条链都走到头时死信按出处合并成一条。其中一条成功、另一条进了死信时，人工重投也只记一次。
- 结果不明：写重试队列超时按失败处理，实际可能已写进去，结果同上。
- 并发：主队列和各档位是不同线程，可能同时处理同一业务号，靠唯一键。一个队列分区只给一个线程。
- 次数上限：写重试队列或死信一直失败时，这一条会反复处理，处理次数超过 `totalAttempts`，每轮告警；它所在的那个队列（主队列分区或某一档）停在这条上。处理中进程被杀的那次不记数，一处理就把进程弄死的消息会一直重来。
- 大小上限：信封比原报文大，中间件的单条上限要留出余量，否则贴着上限的消息永远写不进重试队列。
- 处理抛 `Error`：告警、退回、往外抛，`run` 不接，这个线程结束；谁重启它由外层决定。同一条每次都抛会一直卡在队头，要人处理。
- 停机：中断能打断睡眠。处理中的调用不理中断时靠它自己的超时；客户端库吞掉中断标记的，另加一个停机标志。等所有线程退出再关连接，见 [消费者怎么停](../x10/S16-consumer-shutdown.md)。
- 批量拉取：骨架一次一条。成批取时，某条退回后同分区后面的不要再确认，照死信页的 `Poller`。
- 长时间运行：下游长时间不行时，没有熔断器、只靠积压上限的话，已在重试队列里的仍会耗尽次数进死信。`downstreamOk` 要接真的熔断器，熔断器套在 `Points` 调用上记成败。积压上限按条数估，几个线程之间不是精确值。停着不取的时候也不拉取，按位点的客户端可能因此退出消费组、恢复后重新加入（推断）。
- 接熔断页的 `Breaker`：它在 `acquire()` 里才从打开转半开，本页打开时根本不取消息，按状态判断就永远停着。给它补 `synchronized boolean wouldTry() { return state != State.OPEN || clock.getAsLong() - openedAt >= cfg.open().toNanos(); }` 当 `downstreamOk`；`acquire()` 返回 null 时抛 `NotSent`。
- 改配置：减少档位时先只调小 `totalAttempts`（新的失败不再进靠后的档），等多出来的队列空了再删档。把某档时长改短时，队里旧的长时长条目会压住后面的。信封格式要向后兼容，发版时队列里还有旧格式的。
- 安全：重试队列和死信里是原始报文，写权限只给本消费方，含个人信息按死信页规则 9 处理。

这是自己写的例子，不是从框架里认出来的证据。

### 和规格卡不一样的地方

- 规格卡 R5 要求存放处有上限、到顶怎么办事先写死，总占用过线要告警。本页只给重试队列设了积压上限，死信库没定。听规格卡。
- 规格卡要求死信能按编号取、按状态列出、改状态；本页骨架的死信库只能写和数待处理，没带重投和放弃。听规格卡：要补做就把死信页的 `DeadLetterDesk` 那一套拼进来，放弃改成只对待处理的做（硬规则 7）。
- 规格卡硬规则 3、7 要求次数跨重启算数、原件再来先按编号查死信；本页处理中进程被杀的那次不记数，原消息再来也直接处理。听规格卡。
- 规格卡 R14：下游整体故障造成的失败（含熔断半开的试探）不计次。本页只有熔断拒掉、没发出去的不计，发出去连不上的和试探照样计。听规格卡：认得出是下游整体不可用的，和 `NotSent` 一样退回。
- 规格卡硬规则 2、11：单次处理超时、写超时、容量、来源保留期这些数都要给，启动时算拢，停住要短于来源保留期。本页 `Policy` 只管次数、档位、抖动和积压上限。听规格卡。
- 规格卡 R15 到 R17（坏件额度，2026-12-28 补）管的是有明确批次的活：一批里坏几条就整批停。本页是常驻消费，没有批次，不涉及；批量导入、代发这类要用的，看 [Spring Batch 的坏件额度页](../../spring-batch/x7/S46-skip-quota.md)。
