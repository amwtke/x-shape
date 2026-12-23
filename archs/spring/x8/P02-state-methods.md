# 每个状态只写它允许的动作（AbstractListenerReadPublisher）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 `Z23-16`，部分（没有声明出来的转移图） · [直接看「照着写」](#照着写)

## 什么时候照它写

状态不多，但每个状态对同一个动作反应不同，而且有并发：回调线程和调用线程会同时推它。
业务例子：支付单「待支付、支付中、已完成」，对「发起支付」「渠道回调」「取消」各有各的反应。
别用：业务审批流这类要给人看图、要校验可达性的，用规格卡的声明式状态机。

## 框架固定的流程

事件进来，一律转给当前状态对象。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:265-265 -->
```java
state.get().request(AbstractListenerReadPublisher.this, n);
```

默认实现写在枚举上：订阅和要数据直接抛错。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:461-467 -->
```java
<T> void subscribe(AbstractListenerReadPublisher<T> publisher, Subscriber<? super T> subscriber) {
	throw new IllegalStateException(toString());
}

<T> void request(AbstractListenerReadPublisher<T> publisher, long n) {
	throw new IllegalStateException(toString());
}
```

默认实现里，取消、完成、出错这类终结事件用 CAS 推到终态；抢输了就交给新状态重新处理。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:469-480 -->
```java
<T> void cancel(AbstractListenerReadPublisher<T> publisher) {
	if (publisher.changeState(this, COMPLETED)) {
		publisher.discardData();
	}
	else {
		publisher.state.get().cancel(publisher);
	}
}

<T> void onDataAvailable(AbstractListenerReadPublisher<T> publisher) {
	// ignore
}
```

## 实现者写什么

每个状态只覆盖和默认不同的动作。`NO_DEMAND` 只改写 `request`，取消、完成、出错走默认实现：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:362-370 -->
```java
NO_DEMAND {
	@Override
	<T> void request(AbstractListenerReadPublisher<T> publisher, long n) {
		if (Operators.validate(n)) {
			Operators.addCap(DEMAND_FIELD_UPDATER, publisher, n);
			publisher.changeToDemandState(this);
		}
	}
},
```

`DEMAND` 收到「有数据」时先 CAS 占住 `READING`，占不到就什么都不做。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:383-391 -->
```java
<T> void onDataAvailable(AbstractListenerReadPublisher<T> publisher) {
	if (publisher.changeState(this, READING)) {
		try {
			boolean demandAvailable = publisher.readAndPublish();
			if (demandAvailable) {
				publisher.changeToDemandState(READING);
				publisher.handlePendingCompletionOrError();
			}
			else {
```

读的过程中到的完成和错误不当场处理，先记下，回到稳定状态再补。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:422-432 -->
```java
@Override
<T> void onAllDataRead(AbstractListenerReadPublisher<T> publisher) {
	publisher.completionPending = true;
	publisher.handlePendingCompletionOrError();
}

@Override
<T> void onError(AbstractListenerReadPublisher<T> publisher, Throwable ex) {
	publisher.errorPending = ex;
	publisher.handlePendingCompletionOrError();
}
```

## 写错了谁来拦

I/O 子类漏实现 `read` 等抽象方法，编译不过。非法的 `subscribe`、`request` 抛 `IllegalStateException`。

框架的坑：

- 默认实现并不一律拒绝：`onDataAvailable` 默认静默忽略；`COMPLETED` 对后来的要数据、取消、完成、出错也都忽略（442-459 行），只有再次订阅仍抛错。
- 转移写在各方法体里，没有地方能列出全部走法，漏一条边没有检查。
- `DEMAND` 里只捕获 `IOException`（404 行）。读或下游抛运行时异常时，状态停在 `READING`：这个状态里的完成、出错、取消都只是记下，要回到 `DEMAND` / `NO_DEMAND` 才处理（异常被谁接住取决于容器，这一步是推断）。

## 照着写

### 规则

1. 默认实现全部抛异常；允许忽略的动作逐个显式写出，并记日志。检查：基类方法里只有抛异常。
2. 换状态只走一个带旧值比较的方法，库里就是 `update … where id = ? and status = ? and req_no = ?`，看影响行数。检查：状态的写入点只有这一处。
3. 比较失败必须有下文：重读状态再分派，或明确返回「未生效」。检查：每个调用换状态的地方都看了返回值。
4. 进处理中状态后，确定没做成的退回；超时这类结果不确定的留在处理中。检查：只有「没发出」和渠道明确失败能退回。
5. 回调带请求号，和单上当前的对不上就不许推进；处理不了的终结事件不能吞掉，记下来或抛错让对方重发。检查：旧请求的失败回调改不动新一次支付。
6. 处理中状态必须有定时任务收拾：按请求号问渠道，把答复当回调喂进状态方法；超过上限仍问不清就告警。检查：回调丢了，单子仍能离开处理中。

### 骨架

示意，已编译，未运行（Java 21）。`PayStore` 代替数据库。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

/** 只在确定渠道没收到时抛 */
class NotSentException extends RuntimeException { }
enum Answer { PAID, FAILED, UNKNOWN }
record Order(String id, Status status, String reqNo, Instant since) { }  // reqNo 初值 ""

interface PayStore {
    Order load(String id);
    /** update o set status=:to, req_no=:newReq, since=:now where id=:id and status=:from and req_no=:oldReq */
    int move(String id, Status from, String oldReq, Status to, String newReq, Instant now);
    List<Order> stuck(Status status, Instant before, int limit);
}

interface Channel {
    void charge(String reqNo);      // 实现要设超时，且远小于 sweep 的 5 分钟
    Answer query(String reqNo);     // 渠道查无此单也返回 UNKNOWN
}

enum Status {
    UNPAID {
        @Override void pay(PayFlow f, Order o) {
            String reqNo = UUID.randomUUID().toString();
            // 规则 3：没抢到就按最新状态重新分派
            if (!f.move(o, PAYING, reqNo)) { f.pay(o.id()); return; }
            try {
                f.channel.charge(reqNo);
            } catch (NotSentException e) {
                // 规则 4：只有确定没发出才退回；其他异常往外抛，单子留在 PAYING
                if (!f.move(new Order(o.id(), PAYING, reqNo, null), UNPAID, reqNo))
                    f.ignore(o, "退回时单子已被别处推走");
                throw e;
            }
        }
        @Override void cancel(PayFlow f, Order o) {
            if (!f.move(o, CANCELLED, o.reqNo())) f.cancel(o.id());
        }
        @Override void failed(PayFlow f, Order o, String reqNo) {
            f.ignore(o, "重复的失败回调");  // 规则 1：忽略要显式写
        }
    },
    PAYING {
        @Override void paid(PayFlow f, Order o, String reqNo) {
            // 规则 5：请求号对不上的成功回调说明多扣了钱，抛出去让人处理
            if (!reqNo.equals(o.reqNo())) super.paid(f, o, reqNo);
            else if (!f.move(o, PAID, reqNo)) f.paid(o.id(), reqNo);
        }
        @Override void failed(PayFlow f, Order o, String reqNo) {
            // 规则 5：旧请求的失败回调不能动当前这次
            if (!reqNo.equals(o.reqNo())) f.ignore(o, "过期的失败回调");
            else if (!f.move(o, UNPAID, reqNo)) f.failed(o.id(), reqNo);
        }
    },
    PAID {
        @Override void paid(PayFlow f, Order o, String reqNo) {
            if (reqNo.equals(o.reqNo())) f.ignore(o, "重复的成功回调");
            else super.paid(f, o, reqNo);
        }
        @Override void failed(PayFlow f, Order o, String reqNo) {
            if (!reqNo.equals(o.reqNo())) f.ignore(o, "过期的失败回调");
            else super.failed(f, o, reqNo);  // 同一请求又成功又失败，让人看
        }
    },
    CANCELLED {
        @Override void failed(PayFlow f, Order o, String reqNo) { f.ignore(o, "取消后到的失败回调"); }
    };

    // 规则 1：默认一律拒绝
    void pay(PayFlow f, Order o) { throw new IllegalStateException(this + " 不能支付"); }
    void cancel(PayFlow f, Order o) { throw new IllegalStateException(this + " 不能取消"); }
    void paid(PayFlow f, Order o, String reqNo) { throw new IllegalStateException(this + " 不能记账 " + reqNo); }
    void failed(PayFlow f, Order o, String reqNo) { throw new IllegalStateException(this + " 不能记失败 " + reqNo); }
}

final class PayFlow {
    final PayStore store;
    final Channel channel;
    private final Clock clock;

    // 装配：依赖从外面传进来
    PayFlow(PayStore store, Channel channel, Clock clock) {
        this.store = Objects.requireNonNull(store);
        this.channel = Objects.requireNonNull(channel);
        this.clock = Objects.requireNonNull(clock);
    }

    // 调用方入口：读当前状态，交给它处理。不要放在事务里
    void pay(String id) { Order o = store.load(id); o.status().pay(this, o); }
    void cancel(String id) { Order o = store.load(id); o.status().cancel(this, o); }
    void paid(String id, String reqNo) { Order o = store.load(id); o.status().paid(this, o, reqNo); }
    void failed(String id, String reqNo) { Order o = store.load(id); o.status().failed(this, o, reqNo); }

    // 规则 2：全类唯一改状态的地方
    boolean move(Order from, Status to, String newReq) {
        return store.move(from.id(), from.status(), from.reqNo(), to, newReq, clock.instant()) == 1;
    }

    void ignore(Order o, String why) {
        System.getLogger("pay").log(System.Logger.Level.INFO, o.id() + " " + o.status() + " 忽略：" + why);
    }

    // 规则 6：由定时任务调用
    void sweep() {
        Instant now = clock.instant();
        for (Order o : store.stuck(Status.PAYING, now.minus(Duration.ofMinutes(5)), 100)) {
            try {
                switch (channel.query(o.reqNo())) {
                    case PAID -> paid(o.id(), o.reqNo());
                    case FAILED -> failed(o.id(), o.reqNo());
                    case UNKNOWN -> {
                        if (o.since().isBefore(now.minus(Duration.ofHours(24))))
                            System.getLogger("pay").log(System.Logger.Level.ERROR, o.id() + " 长时间问不清");
                    }
                }
            } catch (RuntimeException e) {
                System.getLogger("pay").log(System.Logger.Level.WARNING, o.id() + " 收拾失败", e);
            }
        }
    }
}

final class Wiring {  // 启动时调一次；页面按钮调 pay / cancel，渠道回调调 paid / failed
    static PayFlow payFlow(PayStore store, Channel channel) {
        PayFlow flow = new PayFlow(store, channel, Clock.systemUTC());
        Executors.newSingleThreadScheduledExecutor().scheduleWithFixedDelay(() -> {
            try {
                flow.sweep();
            } catch (RuntimeException e) {       // 不接住，定时任务会从此停掉
                System.getLogger("pay").log(System.Logger.Level.ERROR, "收拾任务失败", e);
            }
        }, 0, 1, TimeUnit.MINUTES);
        return flow;
    }
}
```

### 边界情况

- 空输入或 null：依赖在构造时查非空；订单不存在由 `load` 抛错，业务实现里要保证不返回 null。
- 重复或重入、并发：同时点两次支付，一个抢到，另一个重读到 `PAYING` 后被拒。重复回调在 `PAID`、`UNPAID` 上显式忽略。
- 失败或超时后结果不明：留在 `PAYING`，等回调或 `sweep`。进程死在 `PAYING` 也走这条路。渠道查无此单按 `UNKNOWN` 处理，不退回。
- 数量或时间上限：每轮最多 100 条。长期问不清的单只告警、仍占名额，多了会挤掉后面的；业务里要加一个「转人工」状态。
- 长时间运行：`Wiring` 把 `sweep` 挂在定时器上；要建 `(status, since)` 索引。停机时关定时器，骨架没有处理。
- 旧请求的成功回调：抛异常。业务里要接住并记下来走退款，骨架没有处理。

### 和规格卡不一样的地方

- 框架没有转移表和 `build()` 时的检查，走法散在各状态里。要画图、要查可达性的审批流，听规格卡。
- 框架没有守卫、动作、监听者这些分开的位置。业务里通知、审计这类每次转移都做的事，听规格卡，放监听者，不要抄进每个状态方法。
- 框架的状态在内存里。落库时照本页：带旧状态和请求号条件的更新，处理中状态配收拾任务。
