# 重试用完的消息转存死信，存成了才算处理掉（DlqSender）

[← 返回](README.md) · [规格卡](../../../shapes/S46-dead-letter.md) · 实例 [`Z25-06`](cases/Z25-06.md)，部分 · [直接看「照着写」](#照着写)

属于 S46 死信转存：这一步不再尝试完成原来的事（不是 S12 的一级），只是把做不成的东西连同出处和原因存到别处，让后面的消息继续走。

## 什么时候照它写

消费消息（或处理队列里的任务），有些记录怎么重试都过不去，又不能丢。业务例子：收到「订单已支付」事件后记账，科目没配好的那几单重试 3 次仍失败，连同原报文和原因存进死信表，人查清后重投。

**先选写法**，看后面的消息能不能和这一条乱序：

- 要保顺序（记账、状态流转）：照本页。代价是重试期间、死信写不进去期间，同一分区（同一队列）后面的消息都等着；「不能堵住后面的」在这里只能做到一条坏消息最多堵一段有限时间（按 Kafka 说；RabbitMQ 要加条件，见边界情况）。
- 和顺序无关（加积分、发通知）且不能堵的：照 [延时重试队列](../../own/x7/S46-delayed-retry-queue.md)。要重试的消息挪到延时队列，写成功才确认原消息；代价是同一订单的先后顺序没了，本页骨架不做这种。

什么时候别用：有调用者在等结果，直接把错误还给调用者；依赖整个挂了（数据库连不上），应该停下来等恢复，不然所有消息都进了死信，见 [断线重连](../../spring/x7/S44-reconnect-loop.md)。

## 框架固定的流程

下面是 Spring Cloud Stream 的 Kafka 绑定器。头模式是缺省值时，记录头里写上原主题、分区、位点和异常信息（这是开头几项，后面还有堆栈）：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1384-1400 -->
```java
if (headerMode == null || HeaderMode.headers.equals(headerMode)) {

	kafkaHeaders.add(new RecordHeader(X_ORIGINAL_TOPIC,
			record.topic().getBytes(StandardCharsets.UTF_8)));
	kafkaHeaders.add(new RecordHeader(X_ORIGINAL_PARTITION,
			ByteBuffer.allocate(Integer.BYTES)
					.putInt(record.partition()).array()));
	kafkaHeaders.add(new RecordHeader(X_ORIGINAL_OFFSET, ByteBuffer
			.allocate(Long.BYTES).putLong(record.offset()).array()));
	kafkaHeaders.add(new RecordHeader(X_ORIGINAL_TIMESTAMP,
			ByteBuffer.allocate(Long.BYTES)
					.putLong(record.timestamp()).array()));
	kafkaHeaders.add(new RecordHeader(X_ORIGINAL_TIMESTAMP_TYPE,
			record.timestampType().toString()
					.getBytes(StandardCharsets.UTF_8)));
	kafkaHeaders.add(new RecordHeader(X_EXCEPTION_FQCN, throwable
			.getClass().getName().getBytes(StandardCharsets.UTF_8)));
```

死信去哪：自定义解析器优先，其次配置的名字，最后是「error.原主题.消费组」。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1455-1458 -->
```java
String dlqName = this.dlqDestinationResolver != null ?
		this.dlqDestinationResolver.apply(recordToSend.get(), new Exception(throwable)) : StringUtils.hasText(kafkaConsumerProperties.getDlqName())
		? kafkaConsumerProperties.getDlqName()
		: "error." + record.topic() + "." + group;
```

发送要限时等到结果，失败或超时就抛异常：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1809-1823 -->
```java
try {
	CompletableFuture<SendResult<K, V>> sentDlq = this.kafkaTemplate.send(producerRecord);
	SendResult<K, V> sendResult = sentDlq.get(this.sendTimeout, TimeUnit.MILLISECONDS);
	if (KafkaMessageChannelBinder.this.logger.isDebugEnabled()) {
		KafkaMessageChannelBinder.this.logger.debug("Sent to DLQ " + sb + ": " + sendResult.getRecordMetadata());
	}
}
catch (InterruptedException ex) {
	Thread.currentThread().interrupt();
	throw new IllegalStateException("Interrupted while sending record to DLQ " + sb, ex);
}
catch (Exception ex) {
	KafkaMessageChannelBinder.this.logger.error("Error sending to DLQ " + sb, ex);
	throw new IllegalStateException("Failed to send record to DLQ " + sb, ex);
}
```

上面没抛异常才走到确认，而且只在手工确认模式下由这里确认：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1825-1831 -->
```java
if (ackMode == ContainerProperties.AckMode.MANUAL
		|| ackMode == ContainerProperties.AckMode.MANUAL_IMMEDIATE) {
	Acknowledgment acknowledgment = messageHeaders.get(KafkaHeaders.ACKNOWLEDGMENT, Acknowledgment.class);
	if (acknowledgment != null) {
		acknowledgment.acknowledge();
	}
	else {
```

批量消费时逐条发，中途一条失败就抛出；不用事务时，前面已经发出去的不会收回：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1295-1299 -->
```java
if (!CollectionUtils.isEmpty(records)) {
	records.forEach(record ->
		handleRecordForDlq(record, destination, group, properties, kafkaConsumerProperties,
			dlqProducerProperties, transMan, dlqSender, message));
}
```

## 实现者写什么

打开 `enableDlq`；需要改去处或分区时给 `DlqDestinationResolver`、`DlqPartitionFunction` 两个 Bean，或配 `dlqName`、`dlqPartitions`。重试本身是另外一段，用完了才到这里。

## 写错了谁来拦

没有消费组（匿名订阅）却开死信，绑定时就报错：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1114-1117 -->
```java
boolean anonymous = !StringUtils.hasText(group);
final KafkaConsumerProperties extension = extendedConsumerProperties.getExtension();
Assert.isTrue(!anonymous || !extension.isEnableDlq(),
		"DLQ support is not available for anonymous subscriptions");
```

下面这些没人拦：

- 死信没人消费、没人告警，消息等于安静地丢了。
- 异常消息和堆栈原样进记录头，里面可能带用户数据。
- 分区数大于 1 又没给分区函数时，只记一条错误日志，仍按原分区发。

## 照着写

### 规则

1. 死信写成功（确认已存下）之后，才确认原消息。检查：让写死信抛错，原消息没被确认。
2. 死信写不成或确认失败，分区停在这条：退回、告警、不处理它后面的，隔一会儿再来。位点是按分区向前推的，跳过它去确认后面的，它就丢了。检查：写死信抛错时，同分区后一条没被处理。
3. 停机或抛出 `Error` 中途退出时，没处理的消息同样要退回：拉取位置已经走过它们，接着拉、接着确认就丢了。检查：处理中中断，本批剩下的分区都被退回。
4. 次数参数是 `totalAttempts`，指总共处理几次，含第一次；需求说「重试 3 次」填 4。次数和间隔有上限，一条（以及一批）的总耗时小于消费端被判失联的时间（按消费端配置自己算）。次数记在内存里，重启或重新投递后从头数。检查：一直失败的消息正好处理 4 次；配零或负数启动失败。
5. 确定做不成的错（报文格式不对、必填缺失）在解析处抛 `Permanent`，不重试直接进死信；认不出的错按可重试处理。检查：坏报文只处理一次。
6. 正常消费和重投调同一个处理方法，业务按订单号幂等（唯一键和记账在同一个事务里，先查后写不算）。检查：让记账做成了却报错、进了死信，再点重投，只记一笔账。
7. 死信编号由出处（主题、分区、位点）组成；同一编号再写不新增，也不改已有的状态；编号相同而原文不同就报错。检查：同一位点写两次只有一条，已重投的仍是已重投。
8. 异常说明只留自己写的固定话（`BizError`）并截断，认不出的异常只留类名；说明和日志里不放账号、密钥、报文。检查：抛一个带账号的 `RuntimeException`，死信里只有类名。
9. 原始报文原样存（没有它没法重投，规则 8 的禁令不管这个字段），但列表不带报文，只有有权限的人能按编号看和重投；含个人或支付信息的要加密存；处理完的过了保留期删掉，待处理的不自动删。检查：列表结果里没有报文字段（权限、加密、保留期不在骨架里，要在存储和后台接口上做）。
10. 重投在后台直接调处理方法，不发回原主题：发回去，订阅它的其他消费组也会再收一遍，结果当场拿不到，还可能一直打转。检查：重投后原主题没有新消息。
11. 重投开做前按版本号占位，同一条两人同时点只有一个能做；占位有期限（长过一次处理的超时），过期可接手。检查：两人同时重投，业务只被调一次。
12. 重投、放弃记下谁、什么时候、做了什么。检查：重投一次，历史里多出带操作人的「开始」和「结果」两条。
13. 死信必须有人管：进死信、重投失败都告警，待处理堆积也告警（堆积告警不在骨架里）。一条是待处理、重投中、已重投、已放弃之一；重投失败回到待处理、次数加一，不自动再投。检查：让重投抛错，状态回到待处理，业务没有被自动再调。

### 骨架

示意，已编译（Java 21）。用内存里的假实现跑过：成功、重试后成功、4 次后进死信、坏报文、配置为零、死信写不进去、确认和退回都失败、停机中断（睡着时和处理中）、处理抛 `Error`、重投失败、两人同时重投、占位过期接手、迟到的原消息、改状态失败后再投、放弃。没接真的消息中间件和数据库。死信存储用数据库表：要能按编号取、按状态列出、按版本号更新，只有一个死信主题做不到。

骨架分几块，哪些能省（省掉时，对应的规则一起不做）：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 解析和确定性错误（`BookPaidOrder`、`BizError`、`Permanent`） | 5、6、8 | 解析和 `BizError` 不能。`Permanent`：坏报文很少、让它白试几次也堵得起时省，改抛 `BizError` |
| 原地重试（`PaidOrderConsumer.handle` 的循环） | 4 | 外层已经重试过、或需求就是失败一次即进死信时省；`pause` 留着（写死信、确认失败后还要等），`catch` 里「被中断就退回、不进死信」也要留 |
| 转死信（`handle` 后半、`commit`、`Poller`、`create`） | 1–3、7、13 的告警 | 不能 |
| 重投（`DeadLetterDesk.replay`、`get`、`replace`） | 10–12、13 的重投部分 | 死信只留档、补做走已有的业务流程时省 `replay`；后台也不做放弃时，整个 `DeadLetterDesk` 省 |
| 列表（`list`、`Summary`） | 9 的「列表不带报文」 | 后台只按告警里的编号查单条时省 |
| 放弃（`discard`、`DISCARDED`） | 13 的「已放弃」 | 每条都必须补做成功、没有「不处理了」这种结论时省 |
| 操作历史（`Action`、`history`） | 12 | 操作人和时间已由后台统一的审计日志记下时省 |

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.util.*;

record Message(String topic, int partition, long offset, byte[] body) {
    String id() { return topic + "/" + partition + "/" + offset; }          // 规则 7：出处即编号
}
class BizError extends RuntimeException {        // 说明是自己写的固定话，可以落库
    BizError(String m) { super(m); }
}
class Permanent extends BizError {               // 规则 5：确定做不成，不重试
    Permanent(String m) { super(m); }
}
enum State { PENDING, REPLAYING, REPLAYED, DISCARDED }
record Action(String operator, Instant at, String what) {}
/** 规则 9：body 原样在 origin 里。attempts 是累计处理次数；version 每改一次加一。 */
record Entry(Message origin, String errorType, String reason, Instant failedAt, State state,
        int attempts, Instant claimedUntil, List<Action> history, long version) {
    Entry next(State s, int n, Instant until, String who, String what) {
        var h = new ArrayList<>(history);
        h.add(new Action(who, Instant.now(), what));                        // 规则 12：谁、何时、做了什么
        return new Entry(origin, errorType, reason, failedAt, s, n, until, List.copyOf(h), version + 1);
    }
}
record Summary(String id, State state, String errorType, String reason, int attempts, Instant failedAt,
        Instant claimedUntil) {}                 // claimedUntil 给后台认出过期的「重投中」

interface DeadLetterStore {
    /** 新建；返回即已持久化，失败或超时抛异常。规则 7：编号已在且原文相同，什么都不改；
        编号已在但原文不同（主题删了重建，位点从头数），抛异常。 */
    void create(Entry e);
    /** 按编号取，含原始报文；没有返回 null。 */
    Entry get(String id);
    /** 按状态列出，早失败的在前，最多 limit 条。规则 9：不带报文。 */
    List<Summary> list(State state, int limit);
    /** 库里版本还是 expected 才整条换成 next，返回是否换成（update … where id=? and version=?）。 */
    boolean replace(String id, long expected, Entry next);
}
interface Source {
    /** 确认到 m 为止（Kafka：提交 m.offset()+1）。失败抛异常。 */
    void commit(Message m);
    /** 让这个分区下次从 m 重新给（Kafka：seek 到 m.offset()，只是不提交不会重给）。
        分区已经不归自己时什么都不做，不抛异常。 */
    void rewind(Message m);
}
interface Alarm { void raise(String what); }     // 通知值班的人；自己不抛异常，内容不带报文
interface Ledger {
    /** 规则 6：按订单号幂等记账，记过的直接返回。调用要带超时。 */
    void book(String orderId, long cents);
}

/** 规则 6：正常消费和重投都走这里。报文：订单号,金额（分） */
final class BookPaidOrder {
    private final Ledger ledger;
    BookPaidOrder(Ledger ledger) { this.ledger = ledger; }
    void handle(Message m) {
        if (m.body() == null) throw new Permanent("报文为空");              // 规则 5：解析处判定
        String[] f = new String(m.body(), StandardCharsets.UTF_8).split(",", -1);
        if (f.length != 2 || f[0].isBlank() || !f[1].matches("[1-9][0-9]{0,11}"))
            throw new Permanent("报文格式不对或缺字段");                    // 规则 8：不带报文内容
        ledger.book(f[0], Long.parseLong(f[1]));
    }
}

final class PaidOrderConsumer {
    private final BookPaidOrder handler;
    private final DeadLetterStore dead;
    private final Alarm alarm;
    private final int totalAttempts;             // 规则 4：总次数，含第一次
    private final Duration delay;

    PaidOrderConsumer(BookPaidOrder handler, DeadLetterStore dead, Alarm alarm, int totalAttempts, Duration delay) {
        if (totalAttempts < 1 || totalAttempts > 10 || delay.isNegative() || delay.isZero()
                || delay.compareTo(Duration.ofSeconds(10)) > 0)             // 规则 4：启动时校验
            throw new IllegalArgumentException("消费配置不合法");
        this.handler = handler; this.dead = dead; this.alarm = alarm;
        this.totalAttempts = totalAttempts; this.delay = delay;
    }

    /** 返回 false 表示这个分区本批不要再往下处理。 */
    boolean handle(Message m, Source source) {
        RuntimeException last = null;
        int n = 0;
        while (true) {
            n++;
            try {
                handler.handle(m);
                last = null;
                break;
            } catch (Permanent e) {
                last = e;                                                   // 规则 5
                break;
            } catch (RuntimeException e) {
                last = e;
                if (n >= totalAttempts && !Thread.currentThread().isInterrupted()) break;
                if (!pause(n)) { source.rewind(m); return false; }          // 停机：不确认、不进死信
            } catch (Error e) {                                             // 不重试、不进死信、不确认
                alarm.raise("处理抛 Error " + m.id() + " " + e.getClass().getName());
                throw e;
            }
        }
        if (last == null) return commit(m, source);  // 确认放在 try 外：它出错不能算处理失败
        var first = new Action("consumer", Instant.now(), "进死信");
        try {
            dead.create(new Entry(m, last.getClass().getName(), reason(last), first.at(),
                    State.PENDING, n, null, List.of(first), 0));
        } catch (RuntimeException e) {
            alarm.raise("写死信失败，分区停在 " + m.id() + " " + e.getClass().getName());
            pause(totalAttempts);                                           // 存储坏着时别空转
            source.rewind(m);                                               // 规则 2：不确认，停在这条
            return false;
        }
        alarm.raise("消息进死信 " + m.id());                                 // 规则 13
        return commit(m, source);                                           // 规则 1：写成了才确认
    }

    private boolean commit(Message m, Source source) {
        try {
            source.commit(m);
            return true;
        } catch (RuntimeException e) {           // 规则 2：确认没成，等重新投递
            alarm.raise("确认失败 " + m.id() + " " + e.getClass().getName());
            pause(1);                            // 确认一直失败时别空转
            source.rewind(m);
            return false;
        }
    }

    private boolean pause(int n) {               // 规则 4：递增但有上限
        try {
            Thread.sleep(delay.multipliedBy(Math.min(n, 5)));
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }

    static String reason(Throwable e) {          // 规则 8：只留固定话，截到 200 字
        if (!(e instanceof BizError) || e.getMessage() == null) return "";
        return e.getMessage().substring(0, Math.min(200, e.getMessage().length()));
    }
}

/** 后台的人工处理。调用前由后台接口查权限（规则 9）。 */
final class DeadLetterDesk {
    enum Outcome { DONE, FAILED, BUSY, CLOSED, NOT_FOUND, TAKEN_OVER }
    private final BookPaidOrder handler;
    private final DeadLetterStore dead;
    private final Alarm alarm;
    private final Duration claim;

    DeadLetterDesk(BookPaidOrder handler, DeadLetterStore dead, Alarm alarm, Duration claim) {
        if (claim.isNegative() || claim.isZero())                           // 规则 11：没有期限等于谁都能抢
            throw new IllegalArgumentException("占位期限不合法");
        this.handler = handler; this.dead = dead; this.alarm = alarm; this.claim = claim;
    }

    Outcome replay(String id, String operator) {
        Entry e = dead.get(id);
        Outcome no = refuse(e);
        if (no != null) return no;
        Entry mine = e.next(State.REPLAYING, e.attempts() + 1, Instant.now().plus(claim), operator, "开始重投");
        if (!dead.replace(id, e.version(), mine)) return Outcome.BUSY;      // 规则 11：只有一个抢到
        Entry done;
        try {
            handler.handle(mine.origin());                                  // 规则 6、10：同一个处理方法
            done = mine.next(State.REPLAYED, mine.attempts(), null, operator, "重投成功");
        } catch (RuntimeException | Error x) {                              // 规则 13：回待处理，不自动再投
            done = mine.next(State.PENDING, mine.attempts(), null, operator,
                    "重投失败 " + x.getClass().getName() + " " + PaidOrderConsumer.reason(x));
            alarm.raise("重投失败 " + id);
            if (x instanceof Error fatal) {                                 // 记下状态后照样往外抛
                dead.replace(id, mine.version(), done);
                throw fatal;
            }
        }
        if (!dead.replace(id, mine.version(), done)) return Outcome.TAKEN_OVER; // 占位过期被接手
        return done.state() == State.REPLAYED ? Outcome.DONE : Outcome.FAILED;
    }

    Outcome discard(String id, String operator, String why) {
        Entry e = dead.get(id);
        Outcome no = refuse(e);
        if (no != null) return no;
        Entry gone = e.next(State.DISCARDED, e.attempts(), null, operator, "放弃：" + why);
        return dead.replace(id, e.version(), gone) ? Outcome.DONE : Outcome.BUSY;
    }

    private static Outcome refuse(Entry e) {
        if (e == null) return Outcome.NOT_FOUND;
        if (e.state() == State.REPLAYED || e.state() == State.DISCARDED) return Outcome.CLOSED;
        if (e.state() == State.REPLAYING && Instant.now().isBefore(e.claimedUntil())) return Outcome.BUSY;
        return null;                             // 待处理，或占位已过期
    }
}

final class Wiring {
    static PaidOrderConsumer consumer(Ledger ledger, DeadLetterStore dead, Alarm alarm) {
        return new PaidOrderConsumer(new BookPaidOrder(ledger), dead, alarm, 4, Duration.ofSeconds(1)); // 首次 + 重试 3 次
    }
    static DeadLetterDesk desk(Ledger ledger, DeadLetterStore dead, Alarm alarm) {
        return new DeadLetterDesk(new BookPaidOrder(ledger), dead, alarm, Duration.ofMinutes(5));
    }
}

/** 调用方：轮询循环。某个分区停下后，本批里它后面的消息都跳过。 */
final class Poller {
    static void onBatch(List<Message> batch, PaidOrderConsumer c, Source source) {
        var stopped = new HashSet<String>();     // 已经退回过的分区
        var rest = new ArrayDeque<>(batch);
        try {
            while (!rest.isEmpty() && !Thread.currentThread().isInterrupted()) {
                Message m = rest.peek();
                if (!stopped.contains(partition(m)) && !c.handle(m, source)) stopped.add(partition(m));
                rest.poll();
            }
        } finally {                              // 规则 3：停机或抛 Error，没处理的分区退回到第一条
            for (Message m : rest) if (stopped.add(partition(m))) source.rewind(m);
        }
    }

    private static String partition(Message m) { return m.topic() + "/" + m.partition(); }
}
```

### 边界情况

- 处理抛 `Error`（内存不够、栈溢出、缺类）：不重试、不进死信、不确认，告警后往外抛，消费线程怎么重启由外层决定。同一条每次都抛时，这个分区会一直停着，要人处理。重投时抛 `Error`，先记回待处理再抛。
- 停机：中断能打断两次重试之间和写死信、确认失败后的等待；正在跑的那次处理要靠它自己的超时。本批剩下的不再处理，逐分区退回。
- 重复或重入：记账成功但没确认成，会重新投递，靠幂等。写了死信但没确认成，重投递时可能这次成功了，死信还挂着待处理；人点重投也只记一笔。
- 并发：一个分区只由一个线程顺序处理。重投和正常消费可能同时处理同一单，靠记账的唯一键。两人同时点靠版本号。
- 失败或超时后结果不明：写死信超时按失败处理，重来时按编号合并。重投做完但改状态失败，停在「重投中」，占位过期后再投一次（幂等）。业务调用一直挂着不返回，别人过期后能接手；挂住的消费线程本页没办法，要靠 `Ledger` 自己的超时。几台机器时钟差得多，占位可能被提前接手，同一条同时做两次，靠幂等。占位过期被接手后，先前那次照样可能记成账，而接手的人点了放弃：放弃前先查账。重投也不保顺序（后面的消息早处理过了），有先后依赖的业务要在记账里校验订单状态。
- 数量或时间上限：自动处理有次数上限，重投一次只做一遍。死信写不进去会一直重来，每轮告警。退避是让整个消费线程睡着，同一线程上别的分区也跟着等。
- 换成 RabbitMQ：确认对应 `basicAck`，退回对应 `basicNack`（重新入队）。下面几条查自它的文档，没有实测。退回的消息尽量放回原位，但已经推给消费者的后续消息照样会先处理：要保顺序，预取设 1，队列只留一个活跃消费者。投递标签重投后会变，死信编号改用发送方给的消息号。仲裁队列从 4.0 起投递上限缺省 20，超了丢弃或转死信交换机；4.3 以前 `basicNack` 退回也计数，死信库一直坏着会把消息耗掉，要给队列配死信交换机（文档：[确认](https://www.rabbitmq.com/docs/confirms)、[仲裁队列](https://www.rabbitmq.com/docs/quorum-queues)）。
- 长时间运行：后台要同时列「待处理」和过期的「重投中」。死信突然暴涨多半是依赖挂了，骨架没有处理，业务里要按比例暂停消费。
- 死信只能先发主题时（框架的做法）：主题名不能等于原主题，启动时比较；另起一个消费者落到表里，原始主题、分区、位点从记录头取。

### 和规格卡不一样的地方

- 规格卡硬规则 3 要求次数跨重启算数；本页规则 4 记在内存里，重启后从头数。听规格卡：次数随消息带着或落库。
- 规格卡硬规则 7 要求原件再来先按编号查死信、已有就只确认，放弃只对待处理的做；本页会再处理一遍，占位过期的「重投中」也能放弃。听规格卡。
- 规格卡 R5 要求存放处有上限、到顶怎么办事先写死，总占用过线要告警；本页没定。听规格卡。
- 框架把异常消息和堆栈原样写进记录头。规格卡硬规则 9 要求原因只留自己写的固定话，认不出的异常只留类名。听规格卡（本页规则 8 同此）。
- 规格卡 R14：下游整体故障造成的失败不计次，退回并暂停分区。本页认不出这一类，照样数次数、进死信。听规格卡。
- 规格卡硬规则 11：单次处理超时、写死信和确认超时等都要给，几个数在启动时算拢。本页只校验次数和间隔，占位的 5 分钟也没和超时比。听规格卡。
- 规格卡 R2、R9：分区停住的时间要短于来源保留期，按消费滞后告警；已处理条目的编号和状态要比来源留得久。本页规则 2 没管停多久，规则 9 删处理完的没说编号和状态留下。听规格卡：原文可以先删。
- 规格卡 R15 到 R17（坏件额度，2026-12-28 补）管的是有明确批次的活：一批里坏几条就整批停。本页是常驻消费，没有批次，不涉及；批量导入、代发这类要用的，看 [Spring Batch 的坏件额度页](../../spring-batch/x7/S46-skip-quota.md)。
