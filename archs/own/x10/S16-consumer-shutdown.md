# 消费者停机：先停取，做完再确认（自己写的例子）

[← 返回](../README.md) · [规格卡](../../../shapes/S16-gate-and-drain.md) · [构形说明](../../../shapes/X10-publish-and-retire.md) · [直接看「照着写」](#照着写)

这一页不是从框架里摘的，是自己写的。

## 什么时候照它写

程序从消息队列里取消息处理，发版、缩容时手里正做着几条，不能做一半就没了。
业务例子：订单服务一边接下单请求，一边消费「支付成功」消息去发货。
别用：任务丢了也没关系、或下一轮定时扫表会捡回来的，停了直接走。只有网络请求和定时任务的看 [发布时老请求别断](../../spring-boot/x10/S15-graceful-shutdown.md)。
**有要确认的消息消费者就以本页骨架为主体**（下单接口加消费者也用它），不要和那一页的 `Gate` 拼两套；两页的期限算法一致，停机结果只差一个字段名（没退出的：本页 `stuckThreads`，那页 `stuckIntakes`）。

前提：队列会重发没确认的消息，这样**不做停机也不丢**。做停机是为了少做半截、少重发。
**处理必须可重复**：停机做得再好，下面几种情况也可能让同一条消息处理两遍。

| 情况 | 丢不丢 | 重不重复 |
|---|---|---|
| 叫停之后才取到 | 不丢：退回；退回也失败就不确认，等重发 | 不会，没处理 |
| 处理到一半到期 | 不丢：没确认或已退回 | 会：已做的那一半再做一遍 |
| 做完了，确认时连接已断 | 不丢 | 会：整条再做一遍 |

## 固定的流程

```mermaid
flowchart LR
    A["收到退出信号"] --> B["停取，叫醒阻塞的取"]
    B --> R["撤就绪<br/>（端口还在接）"]
    R --> C["等负载均衡摘掉，<br/>端口停收"]
    C --> D{"一起等在途<br/>同一个期限"}
    D -->|"全做完，线程都退了"| E["关队列，再关库"]
    D -->|"到期"| H["先记下还剩哪几个"]
    H --> F["打断，在收尾时间里再等"]
    F -->|"还有剩"| G["什么都不关，进程结束"]
    F -->|"排空了"| E
```

一条消息的次序：取到 → 进门计数 → 处理 → 成功确认、失败退回 → 出门。确认在出门之前，关连接在所有线程退出之后。

## 你要填什么

骨架里的 `Queue` 是自己声明的接口，接真实客户端时要对上这几件事。下面是通用做法，具体客户端支持哪种要查它的文档。

**阻塞的取怎么叫醒**，从上到下优先用：

1. 客户端有专门的唤醒或取消方法：`wakeup` 里调它。
2. 取消息能带超时：不用叫醒，`take` 里短超时循环，每轮看一个 `volatile` 标志，置上了抛 `Woken`。
3. 只能中断线程：让 `wakeup` 中断消费线程。处理中途也可能被打断，要分清线程是在取还是在处理。
4. 只能关连接：关了就确认不了在途的。只在取和确认走不同连接时能用。

`wakeup` 要**记住**自己叫过：它可能在两次 `take` 之间到，只叫醒正在阻塞的那次会漏。

**叫醒后才返回的消息**：叫停和消息到达撞在一起时，`take` 仍可能交回一条。退回（`nack`），不处理。队列没有退回操作的，不确认就行，到它的超时后重发。

**多个消费线程**：一个线程一个连接（或通道）。很多客户端的消费对象不能跨线程用，能从别的线程调的通常只有唤醒。客户端要求单线程取、线程池处理的是另一种结构，本页没有覆盖。

**预取**：客户端会提前拉一批到本地的，没开始处理的那些不要确认，让它们重发。

## 写错了谁来拦

- 取到就确认（或开了自动确认）：停机或崩溃时这条就没了，没人报错。
- 先关连接再等在途：确认发不出去，做完的又做一遍。
- 只停端口不停消费者：停机中一直进新活，等到期限也排不空。
- 用守护线程消费又不等它：进程退出时做到一半，没有任何记录。
- 处理不能重做：重发一次就多扣一次款。队列一般只保证至少投递一次。

## 照着写

### 规则

1. 收到退出信号只做一次停机（停两次只做一次），先停取；停取之后才拿到的消息退回，不处理。检查：让 `take` 在叫醒时返回一条，它被 `nack`；并发停两次，库只关一次。
2. 阻塞的取消息调用要能叫醒，叫过之后的调用也立刻返回。检查：队列没消息时停机只花摘除等待那几秒。
3. 网络端口先撤就绪（让负载均衡看不到），端口照常接；等一段再停收。这段等待算在总期限里。检查：撤就绪后、停收前到的请求被接下。
4. 处理完才确认，处理失败退回；确认或退回完才算这条做完。没做完的不确认。处理被打断要抛错，不能正常返回（否则半截也被确认）。检查：卡住的那条没有 `ack`。
5. 消费线程全退出、在途为零，才关队列，库最后关；否则都不关，直接结束进程。某个资源关超时，后面的（更早打开的）跳过。检查：卡住一条，库没被关。
6. 需求说「最多等 30 秒」，指的是停收之后**等在途**的时间。总期限 = 撤就绪后的等待 5 + 等在途 30 + 强停后收尾 5 = 40 秒，从收到信号起算；平台宽限设 45 秒（必须大于总期限）。HTTP 和消费者共用它。检查：宽限不大于总期限时启动失败；总用时不超过总期限。
7. 到点时先记下还没做完的是哪几个（个数和业务编号），再打断。日志和返回值的「剩余」都是这一刻的；打断后又做完的、仍没做完的分开报。检查：一个能响应中断的请求到点后，也被数进剩余。
8. 处理按业务编号可重做：没确认的靠队列重发。记「办过了」要和业务改动在同一个事务里，照 [对方的通知：重发只办一次](../x8/S54-callback-inbox.md)。检查：同一条投两次，业务只改一次。

### 骨架

已编译（Java 21）。队列用内存里的假实现测过，并对真实子进程发过 `SIGTERM`。

<!-- skel -->
```java
import java.time.Duration; import java.util.*; import java.util.concurrent.*;

record Msg(String orderId) { }  final class Woken extends Exception { }
/** 一个消费线程用一个。wakeup 可从别的线程调；close 只在那个线程退出后调。 */
interface Queue {
    Msg take() throws Woken, InterruptedException;  // 阻塞；wakeup 过后（含正阻塞的）抛 Woken
    void ack(Msg m); void nack(Msg m); void wakeup(); void close();   // nack 退回，让队列重发
}
/** withdrawReady：让就绪检查开始失败（或到注册中心注销），端口照常接；stopAccepting：才停收。 */
interface Front { void withdrawReady() throws Exception; void stopAccepting() throws Exception; }
interface Orders { void place(String orderId) throws Exception; }   // 规则 8：同一订单号可重做
/** leftAtDeadline：到点那一刻的剩余（个数就是它的大小）；它分成打断后仍做完的 doneLate 和仍没做完的 cut（中断了或还在跑）。 */
record Report(List<String> leftAtDeadline, List<String> doneLate, List<String> cut,
        List<String> stuckThreads, boolean resourcesClosed) { }
final class Job { final String name; volatile boolean done; Job(String name) { this.name = name; } }

final class OrderService {
    // 规则 6：「最多等 30 秒」填在 DRAIN_WAIT；总期限 = 5 + 30 + 5 = 40 秒，平台宽限要更大
    static final Duration BALANCER_WAIT = Duration.ofSeconds(5), DRAIN_WAIT = Duration.ofSeconds(30),
            AFTER_FORCE = Duration.ofSeconds(5), PLATFORM_GRACE = Duration.ofSeconds(45);
    private final List<Queue> queues; private final List<Thread> consumers = new ArrayList<>();
    private final Front front; private final Orders orders; private final AutoCloseable db;
    private final Duration balancerWait, afterForce, total;
    private final Map<Thread, Job> running = new HashMap<>();   // 在途；也是锁
    private final CountDownLatch stopping = new CountDownLatch(1);
    private boolean httpClosed; private Report report;

    OrderService(List<Queue> queues, Front front, Orders orders, AutoCloseable db, Duration balancerWait,
            Duration drainWait, Duration afterForce, Duration platformGrace) {   // 生产装配传上面四个常量
        this.total = balancerWait.plus(drainWait).plus(afterForce);
        if (queues.isEmpty() || balancerWait.isNegative() || !drainWait.isPositive() || !afterForce.isPositive()
                || total.compareTo(platformGrace) >= 0)
            throw new IllegalArgumentException("队列或期限不对：总期限 " + total + "，平台宽限 " + platformGrace);
        this.queues = List.copyOf(queues); this.front = front; this.orders = orders; this.db = db;
        this.balancerWait = balancerWait; this.afterForce = afterForce;
    }
    synchronized void start() {   // 装配处调一次：先挂钩子，再起消费线程
        if (!consumers.isEmpty() || stopping.getCount() == 0) throw new IllegalStateException("只能起一次");
        for (Queue q : queues) consumers.add(new Thread(() -> consume(q), "consumer-" + consumers.size()));
        Runtime.getRuntime().addShutdownHook(new Thread(this::stop, "app-shutdown"));
        consumers.forEach(Thread::start);
    }
    private Job enter(String kind, String orderId) {   // 进门和登记是一步；null 表示已停收
        synchronized (running) {
            if (kind.equals("mq") ? stopping.getCount() == 0 : httpClosed) return null;
            Job job = new Job(kind + ":" + orderId); running.put(Thread.currentThread(), job);
            return job;
        }
    }
    private void leave() { synchronized (running) { running.remove(Thread.currentThread()); running.notifyAll(); } }
    int place(String orderId) throws Exception {   // HTTP 入口（调用方）
        Job job = enter("http", orderId);
        if (job == null) return 503;
        try { orders.place(orderId); job.done = true; return 200; } finally { leave(); }
    }
    private void consume(Queue queue) {
        while (stopping.getCount() > 0) {
            try {
                Msg m = queue.take();
                Job job = enter("mq", m.orderId());
                // 规则 1：叫停之后才拿到的，退回，不处理（退回抛错也不丢：没确认）
                if (job == null) { queue.nack(m); return; }
                try {
                    try { orders.place(m.orderId()); }
                    catch (Throwable t) { log("处理失败 " + m.orderId() + ": " + t); queue.nack(m); continue; } // 规则 4
                    // 确认抛错：业务做了、没确认，会重发，靠规则 8
                    try { queue.ack(m); job.done = true; }
                    catch (Throwable t) { log("确认失败，会重发 " + m.orderId() + ": " + t); }
                } finally { leave(); }                    // 规则 4：确认完才算做完
            } catch (Woken e) { return;
            } catch (InterruptedException e) { if (stopping.getCount() == 0) return;
                log("消费线程被意外打断，接着取");     // 不停机时不能让它悄悄退出
            } catch (Throwable t) {
                log("取消息出错: " + t);
                try { stopping.await(200, TimeUnit.MILLISECONDS); } catch (InterruptedException e) { return; }
            }
        }
    }
    /** 在退出钩子里直接调，做完才返回。规则 1：停两次只做一次。 */
    synchronized Report stop() { if (report != null) return report;
        long end = System.nanoTime() + total.toNanos();           // 规则 6：HTTP 和消费者共用这一个期限
        synchronized (running) { stopping.countDown(); }          // 规则 1：先停取
        queues.forEach(q -> bounded("叫醒", q::wakeup, step(end)));   // 规则 2
        boolean interrupted = false, drained = false;
        bounded("撤就绪", front::withdrawReady, step(end));        // 规则 3：先让负载均衡看不到
        try { TimeUnit.NANOSECONDS.sleep(Math.min(balancerWait.toNanos(), end - System.nanoTime())); }
        catch (InterruptedException e) { interrupted = true; }        // 端口还在接，算进总期限
        synchronized (running) { httpClosed = true; }
        bounded("停收", front::stopAccepting, step(end));          // 规则 3：摘掉之后才停收
        interrupted |= Thread.interrupted();
        try { drained = !interrupted && await(end - afterForce.toNanos()); }
        catch (InterruptedException e) { interrupted = true; }
        List<Job> late = new ArrayList<>();
        if (!drained) {
            synchronized (running) {
                late.addAll(running.values());                    // 规则 7：先记下，再打断
                log("到点没做完 " + late.size() + " 个: " + late.stream().map(j -> j.name).toList());
                running.keySet().forEach(Thread::interrupt);
                consumers.stream().filter(t -> !running.containsKey(t)).forEach(Thread::interrupt);
            }
            try { if (!interrupted) await(end); } catch (InterruptedException e) { interrupted = true; } // 只在余量里等
        }
        List<String> left = new ArrayList<>(), doneLate = new ArrayList<>(), cut = new ArrayList<>();
        for (Job j : late) { left.add(j.name); (j.done ? doneLate : cut).add(j.name); }
        List<String> stuck = consumers.stream().filter(Thread::isAlive).map(Thread::getName).toList();
        boolean closed;                                           // 规则 5：全退出了才关队列，库最后关
        synchronized (running) { closed = running.isEmpty() && stuck.isEmpty(); }
        if (closed) {
            List<AutoCloseable> order = new ArrayList<>(); for (Queue q : queues) order.add(q::close);
            order.add(db);
            for (AutoCloseable c : order) {
                Done done = bounded("关资源", c, end); closed &= done == Done.OK;
                if (done == Done.STUCK) break;       // 超时的可能还在用库：后面的跳过
            }
        }
        log("停机结束，到点剩 " + left.size() + " 个：之后做完 " + doneLate + "，仍没做完 " + cut + "，没退出的线程 " + stuck
                + "，资源" + (closed ? "已关" : "没关全"));
        if (interrupted) Thread.currentThread().interrupt();
        return report = new Report(left, doneLate, cut, stuck, closed);
    }
    private long step(long end) { return Math.min(end, System.nanoTime() + afterForce.toNanos()); } // 前几步卡住不许吃光期限
    private boolean await(long until) throws InterruptedException {
        synchronized (running) {
            for (long n; !running.isEmpty() && (n = until - System.nanoTime()) > 0; )
                TimeUnit.NANOSECONDS.timedWait(running, n);
        }
        for (Thread t : consumers) t.join(Duration.ofNanos(Math.max(0, until - System.nanoTime())));
        synchronized (running) { return running.isEmpty() && consumers.stream().noneMatch(Thread::isAlive); }
    }
    private enum Done { OK, FAILED, STUCK }
    private static Done bounded(String what, AutoCloseable action, long end) {
        FutureTask<Void> task = new FutureTask<>(() -> { action.close(); return null; });
        Thread.ofPlatform().daemon().start(task);
        try { task.get(Math.max(0, end - System.nanoTime()), TimeUnit.NANOSECONDS); return Done.OK; }
        catch (ExecutionException e) { log(what + "失败: " + e.getCause()); return Done.FAILED; }
        catch (TimeoutException e) { log(what + "超时"); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        return Done.STUCK;
    }
    static void log(String line) { System.err.println("[停机] " + line); System.err.flush(); } // 不用会在退出时自关的日志
}
```

### 测过什么

一次性的测试程序，没有放进仓库；队列、端口、库都是假的。

下面用缩短的期限测（摘除 0.3 秒、等在途 1.5 秒、收尾 0.5 秒），带「子进程」的是起进程发 `SIGTERM`。

| 测什么 | 结果 |
|---|---|
| 子进程：一条消息、一个请求 0.6 秒能做完 | 都做完，先确认再关队列，库最后；剩余为空 |
| 子进程：能响应中断的慢处理 | 到点剩 2 个（`http:H-1, mq:O-1`），都在 `cut` 里；消息退回，之后照常关 |
| 子进程：被打断后仍把活做完 | 到点剩 2 个，都在「之后做完」里 |
| 子进程：不理中断 | 约 2.4 秒退出，剩 2 个，另报没退出的消费线程，什么都没关 |
| 子进程：连发两次 `SIGTERM` 再发 `SIGINT` | 结果同能响应中断那行，收尾没被打断 |
| 进程内：并发停两次，停后下单 | 拿到同一份结果，后来的请求回 503 |
| 进程内：停到一半中断停机线程 | 立刻打断在途、不再等，保留中断标记 |
| 进程内：`ack` 抛错 | 记下会重发，照常停 |

另跑过：`take` 永不返回、`ack` 卡住、关队列卡住，都在总期限退出，库没关；实际常量下不理中断约 40 秒退出。

没测：任何真实的消息队列客户端和 HTTP 服务器。

### 边界情况

- 空输入或 null：没有队列或期限不合理，构造时抛异常。
- 重复：`start` 第二次抛异常；`stop` 第二次拿同一份结果。消息重发见规则 8。
- 并发：进门和停取在同一把锁里，不会漏掉刚进来的。
- 失败：处理抛异常或错误都退回。一直失败的消息会反复重发，要在队列上配重试上限和死信；骨架没有处理。
- 结果不明：`ack` 抛错时业务已经做了，这条会重发。处理调外部系统的，重做前要能查对方的结果。
- 上限：总期限 40 秒要小于平台的强杀时限（45 秒），构造时查；很多平台默认正好 30 秒（常识，查你的平台），要调大。调不了就缩「等在途」，并告诉提需求的人实际只等多久。平台在发信号前另有钩子的，那段时间通常也算在宽限里（推断）。处理一条的时间要远小于「等在途」，否则每次发版都重发。
- 撤就绪：`withdrawReady` 抛错或超时只记日志，照样往下停；叫醒、撤就绪、停收每步最多等一个「收尾」时间（5 秒）。5 秒要大于负载均衡发现并摘掉实例的时间（按它的探测周期算）。消费者在收到信号时就停取，它的在途实际能等 35 秒。
- `take` 一直不返回：停机照样在总期限内结束，报没退出的线程（另列，不算进剩余个数），资源不关。
- 进程结束：钩子里返回就行。别的库自带的退出钩子会并发跑，会关连接的要关掉它。
- 长时间运行：消费线程遇到异常、错误或意外的中断标记都不退出（取消息出错时歇 0.2 秒再取）。

### 和规格卡不一样的地方

- 规格卡里永久关闭的闸本来就不开（R7、R8）。这里是进程退出，只关不开，一致。
- 规格卡要求有人握着就不拆。一致：没排空不关任何资源。
