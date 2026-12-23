# 数据分批流过几道工序（pipeliner 的 LocalRunExecutor）

[← 返回](../README.md) · [构形说明](../../../shapes/X09-dataflow-graph.md) · [源码走读](../../../shapes/examples/P03-pipeliner.md) · P03 数据流图 · [直接看「照着写」](#照着写)

取材：[amwtke/pipeliner](https://github.com/amwtke/pipeliner)，commit `daaaac5`。全貌见它首页的[架构手绘图](https://github.com/amwtke/pipeliner/blob/main/docs/assets/architecture-sketch.png)。

## 什么时候照它写

数据多到要分批，要过几道工序，工序有快有慢，中间要排队、要并行，下游慢了上游得等。业务例子：每月 1 号给商户出上个月的结算单。按商户分片读出已支付订单，算手续费，写结算表，大额商户另写一张复核名单，全部写完后出一份总额。

什么时候别用：

- 一次只处理一个请求，几步顺序做完：用 [顺序步骤](../../spring/x5/P01-plain-sequence.md)。
- 只是限制同时跑几个：用 [名额闸](../../spring/x13/NEW-concurrency-throttle.md)。
- 一个进程跑不完，或者重跑整轮太贵、必须断点到批：直接用 pipeliner 这类框架。本页骨架是单进程的，不要把它扩成分布式。

## 框架固定的流程

pipeliner 把一条 pipeline 固定成三段，pipeline 之间用通道相连：

```mermaid
flowchart LR
    subgraph A["pipeline：gd-fix"]
        direction LR
        A1["输入<br/>按分片读库"] --> A2["runner<br/>一批进，一批出"] --> A3["输出口 big"]
        A2 --> A4["输出口 fine<br/>Sink 写库"]
    end
    subgraph B["pipeline：big-net"]
        direction LR
        B1["输入<br/>读上游通道"] --> B2["runner"] --> B3["Sink 写库<br/>输出口 out"]
    end
    A3 -- "通道：有界，满了上游等" --> B1
```

它有三种执行模式。数据量大的走 `CLUSTER`：通道是 Redis 流，多个进程一起消费，断点到批。本页照的是 `LOCAL`：全在一个进程里，通道是内存里的有界队列。流程是固定的：

1. 给每条流边建一条有界队列，容量来自配置（默认 64）。

<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/local/LocalRunExecutor.java:188-191 -->
```java
Map<String, BlockingQueue<Object>> queues = new HashMap<>();
for (String pid : run.getPipelineIds())
    for (io.github.amwtke.pipeliner.core.plan.PlanChannel c : plan.outputsOf(pid))
        queues.put(c.getEdgeId(), new ArrayBlockingQueue<>(Math.max(1, cfg.getLocalQueueCapacity())));
```

2. 每个 pipeline 一个线程。头上的 pipeline 把分片挨个读出来处理；其余的从输入队列里取批。每条输入各等一个结束标记，全到齐了才往自己的下游发结束标记。

<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/local/LocalRunExecutor.java:219-240 -->
```java
private void pipelineLoop(String pid, Map<String, BlockingQueue<Object>> queues) {
    try {
        PlanPipeline pp = plan.pipeline(pid);
        if (pp.isSource()) {
            for (Split split : SplitIds.assign(enumerate(pid))) emitAll(processChunk(pid, split, null), queues);
        } else {
            List<BlockingQueue<Object>> in = new ArrayList<>();
            for (String e : pp.getInputEdgeIds()) in.add(queues.get(e));
            int open = in.size();
            boolean[] closed = new boolean[in.size()];
            while (open > 0) {
                if (stopping()) throw new StopSignal();
                for (int i = 0; i < in.size(); i++) {
                    if (closed[i]) continue;
                    Object o = in.get(i).poll(20, TimeUnit.MILLISECONDS);
                    if (o == null) continue;
                    if (o == EOS) { closed[i] = true; open--; continue; }
                    emitAll(processChunk(pid, null, (Chunk) o), queues);
                }
            }
        }
        for (io.github.amwtke.pipeliner.core.plan.PlanChannel c : plan.outputsOf(pid)) put(queues.get(c.getEdgeId()), EOS);
```

3. 往下游放批时，队列满了就等，每 100 毫秒看一眼要不要停。这就是背压：下游慢，上游的线程停在这里，不再读库。

<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/local/LocalRunExecutor.java:255-257 -->
```java
private void put(BlockingQueue<Object> q, Object o) throws InterruptedException {
    while (!q.offer(o, 100, TimeUnit.MILLISECONDS)) if (stopping()) throw new StopSignal();
}
```

4. 每一批都套同一个重试环：失败了隔一会儿整批重做，默认最多 3 次，每次拿一份新的输入副本（`LocalRunExecutor.java:273`）。

<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/process/ChunkRetryLoop.java:38-56 -->
```java
for (int attempt = 1; attempt <= max; attempt++) {
    try {
        return new Outcome<>(body.run(), null, false);
    } catch (InterruptedException ie) {
        throw ie;
    } catch (OutOfMemoryError oom) {
        throw oom;
    } catch (Throwable e) {
        if (stopping.getAsBoolean()) throw new InterruptedException("stopping");
        if (abandon.test(e)) return new Outcome<>(null, null, true);
        last = e;
        log.warn("chunk {} attempt {}/{} failed in {}: {}", what, attempt, max, pipelineId, Events.describe(e));
        if (attempt < max) {
            metrics.chunkRetried(roundId, pipelineId);
            Thread.sleep(cfg.getRetryBackoffMillis() * attempt);
        }
    }
}
return new Outcome<>(null, last, false);
```

5. 任何一个线程最终失败，记下第一个错，打断其余线程，整个 run 算失败（`LocalRunExecutor.java:242-244`）。

框架自己的坑：

- **`LOCAL` 模式的断点是整个 run。** 进程挂了，内存队列里的批全丢，只能整段重跑。所以写库必须幂等。
- **runner 默认一个实例被多个线程共用**（声明了 `runnerPerThread()` 的除外），必须没有状态。框架不检查，只在注释和文档里写着。
- **内存不足不重试**，直接往外抛（上面第 43 到 44 行）。
- **一批用完重试次数以后**：`LOCAL` 模式整个 run 失败。`CLUSTER` 模式这一批进死信，所属 pipeline 失败。两种情况下，后面的闸门都不会开（闸门只在它前面的 pipeline 全部成功后才开始判断，`GateEvaluator.java:30`），所以汇总不会拿着缺了一批的数据去算。要跳过坏批继续，得有人手工执行 `skipDeadLetters`（只有 `CLUSTER` 能用，跳过后这一轮记为不完整）。
- **闸门的条件抛了异常，只记一行日志，当成「再等等」**（`GateEvaluator.java:66-69`）。没配超时就一直等下去。

## 实现者写什么

三样东西：每个 pipeline 的三段（从哪读、怎么算、写到哪），pipeline 之间的边，什么时候放行的闸门。下面是示例应用里的边和闸门：

<!-- src: pipeliner/pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/NetDemandGraphConfig.java:87-94 -->
```java
.edge("gd-fix.big", "big-net")
.edge("big-net", "core-grade")
.gate("algo-callback", Gates.externalCountOf("algo-submit"),
        g -> g.after("algo-submit").before("gd-fix").timeout(algoCallbackTimeout, TimeoutPolicy.FAIL))
.gate("refurb-ready", Gates.barrier(), g -> g.after("cap-alloc").before("big-final", "fine-net"))
.gate("conserve-check", Gates.condition(new ConserveCheckGate()), g -> g.after("big-final", "fine-net").before("publish"))
.gate("approve", Gates.manual(), g -> g.after("big-final", "fine-net").before("publish"))
.build();
```

整张图是这样的。粗线是流边，上下游同时跑；虚线表示上游全部写完、闸门放行以后，下游才开始重新读库：

```mermaid
flowchart LR
    A["algo-submit"] -. "闸门：外部回调收齐" .-> B["gd-fix"]
    B == "流边 big" ==> C["big-net"]
    C == "流边" ==> D["core-grade"]
    B -. "落表 fine_gd" .-> G["fine-net"]
    C -. "落表 nd1_big" .-> F["big-final"]
    D -. "落表 grade_result" .-> E["cap-alloc"]
    E -. "闸门：翻新计划就绪" .-> F
    E -. "闸门：翻新计划就绪" .-> G
    F -. "闸门：校验通过，再加人工审批" .-> H["publish"]
    G -. "闸门：校验通过，再加人工审批" .-> H
```

最后的 `publish` 要对全量结果分组求和。它没有接在流边上，而是等前面全部落表、闸门放行后，用一条分组查询重新读（`NetDemandGraphConfig.java:81-83`）。**要全量数据才能算的步骤，都这么做。**

## 写错了谁来拦

| 写错了什么 | 谁拦 | 什么时候 |
| --- | --- | --- |
| pipeline 重名，边或闸门指向不存在的 pipeline | `PipelineGraph.build()` 抛错（`PipelineGraph.java:90`、`105-106`、`114-115`） | 建图时 |
| 一个输出口接了两个下游，自己连自己，读库的 pipeline 又接上游 | `Planner.validate()` 抛错，见下 | 登记图时 |
| 闸门两头的 pipeline 被流边连在一起（下游不开工就不消费，上游被堵死） | `Planner` 抛错，并提示把哪条流边改成落表（`Planner.java:128-136`） | 登记图时 |
| runner 里存了跨批的状态 | 没人拦 | 上线后偶发算错 |
| 写库不幂等 | 没人拦，只有 `Sink` 的注释 | 重试或重跑后数据重复 |

<!-- src: pipeliner/pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/plan/Planner.java:250-254 -->
```java
if (e.getFromPipeline().equals(e.getToPipeline())) throw new PlanException("edge " + e.getFromPipeline() + " -> itself: self loop");
if (!usedPorts.add(e.getFromPipeline() + "." + e.getFromPort()))
    throw new PlanException("port " + e.getFromPipeline() + "." + e.getFromPort() + " has more than one outgoing stream edge");
if (to.getSource() != null)
    throw new PlanException("pipeline " + e.getToPipeline() + " has a source and cannot have an incoming stream edge (from " + e.getFromPipeline() + ")");
```

## 照着写

### 规则

1. 读第一批数据之前把图查完：节点重名、边指向不存在的节点、一个输出口接两个下游、读库的节点又接上游、既不读库也没有上游、成环，任何一条都拒绝启动。检查：故意连一个环，`run()` 在读库之前抛错。
2. 节点只回答「这一批进来，出去什么」，不在字段里攒跨批的数据。多个线程共用同一个实例。检查：`Step` 的实现没有可变字段。
3. 节点之间的队列必须有界，容量是构造参数。放不进去就等，等的时候定时看停止标志。检查：让下游变慢，上游读库的次数最多领先「队列容量 + 两头的工人数」批。
4. 批的编号从来源推出来（分片号，再接上经过的输出口），重试和重跑都不变。写库按业务主键覆盖写，同一批写两遍结果一样。检查：同一批写三遍，表里行数不变。
5. 一批失败就整批重做，每次重新取一份输入，隔的时间逐次加长，最多试 N 次。次数用完整张图停下并抛错，不许悄悄跳过这一批；别处已经失败，就不再读下一片、不再重试。检查：让某一批一直失败，`run()` 抛出的异常以原始错误为 cause，所有工人线程都退出。
6. 结束信号从上游往下游传。一个节点的工人全干完才算它结束；一个节点的上游全结束，才给它的每个工人发一个结束信号。检查：两个上游一快一慢，下游写出的批数等于两个上游送出的批数之和。
7. 要全量数据才能算的步骤（总额、排名、全局额度）不放进节点。等整张图成功、数据全部落表以后，用一条查询算。图失败就不算。检查：`run()` 抛错时，汇总方法没有被调用。
8. 同一期只算成功一次，成功标记最后才写。中途挂了，下次整轮重跑，靠规则 4 保证不重复。检查：跑完再调一次直接返回；跑到一半杀进程再跑，结果和一次跑完相同。

### 骨架

已编译，并且跑过下面这些情况（Java 21）：两个上游合流、某批一直失败、失败两次后成功、成环、悬空节点、下游慢、输出口没人接、调用方被打断、来源为空、失败后别的来源停读、下游工人多于批数。没有接真实的数据库。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

/** 一批数据。id 从来源推出来（分片号、上游批号加输出口），同一份输入重放时不变。 */
record Batch<R>(String id, List<R> rows) {}

interface Source<R> {
    List<String> splits() throws Exception;              // 同一份快照，每次切出来的分片相同
    List<R> read(String split) throws Exception;
}
// 规则 2：只回答这一批进来、出去什么。多个线程共用一个实例，不许有可变字段
interface Step<R> { void apply(List<R> rows, Out<R> out) throws Exception; }
interface Out<R> { void emit(String port, R row); }
// 规则 4：同一个 batch.id 写两遍，库里结果一样
interface Sink<R> { void write(Batch<R> batch) throws Exception; }

final class Node<R> {
    final String id; final int workers; final Step<R> step;
    Source<R> source; final Map<String, Sink<R>> sinks = new LinkedHashMap<>();
    Node(String id, int workers, Step<R> step) { this.id = id; this.workers = workers; this.step = step; }
    Node<R> source(Source<R> s) { source = s; return this; }
    Node<R> sink(String port, Sink<R> s) { if (sinks.put(port, s) != null) throw new IllegalStateException("输出口挂了两个 sink：" + port); return this; }
}

/** 一张图跑一轮；一个对象只用一次。 */
final class Flow<R> {
    private record Edge(String from, String port, String to) {}
    private static final Object EOS = new Object();
    private final Map<String, Node<R>> nodes = new LinkedHashMap<>();
    private final List<Edge> edges = new ArrayList<>();
    private final Map<String, BlockingQueue<Object>> inbox = new HashMap<>();
    private final Map<String, AtomicInteger> openUpstreams = new HashMap<>();
    private final AtomicReference<Throwable> failure = new AtomicReference<>();
    private final int queueCap, maxAttempts; private final long backoffMs;

    Flow(int queueCap, int maxAttempts, long backoffMs) { this.queueCap = queueCap; this.maxAttempts = maxAttempts; this.backoffMs = backoffMs; }

    Flow<R> node(Node<R> n) {
        if (n.workers < 1 || n.step == null || nodes.put(n.id, n) != null) throw new IllegalStateException("节点重名或没配全：" + n.id);
        return this;
    }
    Flow<R> edge(String from, String port, String to) {
        for (Edge e : edges) if (e.from.equals(from) && e.port.equals(port)) throw new IllegalStateException(from + "." + port + " 已经接了下游");
        edges.add(new Edge(from, port, to));
        return this;
    }

    // 规则 1：读第一批数据之前把图查完
    private void validate() {
        Map<String, Integer> indeg = new HashMap<>();
        for (Edge e : edges) {
            if (!nodes.containsKey(e.from) || !nodes.containsKey(e.to)) throw new IllegalStateException("边指向不存在的节点：" + e);
            if (nodes.get(e.to).source != null) throw new IllegalStateException(e.to + " 自己读库，不能再接上游");
            indeg.merge(e.to, 1, Integer::sum);
        }
        Deque<String> ready = new ArrayDeque<>();
        for (Node<R> n : nodes.values()) {
            if (n.source == null && !indeg.containsKey(n.id)) throw new IllegalStateException(n.id + " 没有来源也没有上游");
            if (n.source != null) ready.add(n.id);
        }
        int seen = 0;                                    // 成环：反复摘掉上游已摘完的节点，摘不完就是有环
        for (String id; (id = ready.poll()) != null; seen++)
            for (Edge e : edges) if (e.from.equals(id) && indeg.merge(e.to, -1, Integer::sum) == 0) ready.add(e.to);
        if (seen != nodes.size()) throw new IllegalStateException("图里有环");
    }

    void run() throws Exception {
        validate();
        for (Edge e : edges) {
            inbox.computeIfAbsent(e.to, k -> new ArrayBlockingQueue<>(queueCap));      // 规则 3：队列有界
            openUpstreams.computeIfAbsent(e.to, k -> new AtomicInteger()).incrementAndGet();
        }
        List<Thread> threads = new ArrayList<>();
        for (Node<R> n : nodes.values()) {
            Queue<String> splits = n.source == null ? null : new ConcurrentLinkedQueue<>(n.source.splits());
            AtomicInteger alive = new AtomicInteger(n.workers);
            for (int w = 0; w < n.workers; w++)
                threads.add(Thread.ofPlatform().name("flow-" + n.id + "-" + w).unstarted(() -> work(n, splits, alive)));
        }
        try { threads.forEach(Thread::start); } catch (Throwable t) { failure.compareAndSet(null, t); }  // 线程起到一半失败，已起的要能退出
        boolean interrupted = false;                     // 调用方被打断也要等工人都退出，不留线程在后台跑
        for (Thread t : threads)
            while (t.isAlive()) try { t.join(); } catch (InterruptedException ie) { interrupted = true; failure.compareAndSet(null, ie); }
        if (interrupted) Thread.currentThread().interrupt();
        if (failure.get() != null) throw new Exception("图没跑完，已写的批留在库里，整轮重跑会覆盖", failure.get());
    }

    private void work(Node<R> n, Queue<String> splits, AtomicInteger alive) {
        try {
            if (n.source != null) {
                for (String s; (s = splits.poll()) != null; ) { String split = s; process(n, n.id + ":" + split, () -> n.source.read(split)); }
            } else {
                for (Object o; (o = take(inbox.get(n.id))) != EOS; ) {
                    @SuppressWarnings("unchecked") Batch<R> b = (Batch<R>) o;
                    process(n, b.id(), () -> new ArrayList<>(b.rows()));
                }
            }
            // 规则 6：这个节点的工人都干完了，才算它结束；下游的上游全结束，才给下游每个工人发一个结束信号
            if (alive.decrementAndGet() == 0)
                for (Edge e : edges)
                    if (e.from.equals(n.id) && openUpstreams.get(e.to).decrementAndGet() == 0)
                        for (int i = 0; i < nodes.get(e.to).workers; i++) put(inbox.get(e.to), EOS);
        } catch (Throwable t) {
            failure.compareAndSet(null, t);              // 规则 5：第一处失败让全图停；别的工人在 take/put 里看到后退出
        }
    }

    private void process(Node<R> n, String batchId, Callable<List<R>> input) throws Exception {
        Map<String, List<R>> outs = null;
        for (int attempt = 1; outs == null; attempt++) {
            if (failure.get() != null) throw new CancellationException("别处已失败");   // 规则 5：不再读下一片，不再重试
            try {
                Map<String, List<R>> o = new LinkedHashMap<>();
                // 规则 5：每次重试重新取一份输入，上一次改到一半的东西不带进来
                n.step.apply(input.call(), (port, row) -> o.computeIfAbsent(port, k -> new ArrayList<>()).add(row));
                for (Map.Entry<String, List<R>> e : o.entrySet()) {
                    Sink<R> sink = n.sinks.get(e.getKey());
                    // 规则 4：批号只由输入批号和输出口决定，重试、重跑都是同一个
                    if (sink != null) sink.write(new Batch<>(batchId + "#" + e.getKey(), new ArrayList<>(e.getValue())));  // 给副本，下游还要用原列表
                    else if (edges.stream().noneMatch(x -> x.from.equals(n.id) && x.port.equals(e.getKey())))
                        throw new IllegalStateException(n.id + "." + e.getKey() + " 没有接下游也没有写库，数据会丢");
                }
                outs = o;
            } catch (InterruptedException | CancellationException stop) {
                throw stop;
            } catch (Exception ex) {
                if (failure.get() != null || attempt >= maxAttempts) throw ex;          // 规则 5：次数用完就抛，不跳过
                Thread.sleep(backoffMs * attempt);
            }
        }
        for (Edge e : edges)                             // 写库成功以后才往下游送，只送一次
            if (e.from.equals(n.id) && outs.containsKey(e.port)) put(inbox.get(e.to), new Batch<>(batchId + ">" + e.port, outs.get(e.port)));
    }

    // 规则 3：满了就等，空了也等；每 100 毫秒醒一次只为了看别处有没有失败
    private void put(BlockingQueue<Object> q, Object o) throws InterruptedException {
        while (!q.offer(o, 100, TimeUnit.MILLISECONDS)) if (failure.get() != null) throw new CancellationException("别处已失败");
    }
    private Object take(BlockingQueue<Object> q) throws InterruptedException {
        for (Object o; ; ) {
            if (failure.get() != null) throw new CancellationException("别处已失败");
            if ((o = q.poll(100, TimeUnit.MILLISECONDS)) != null) return o;
        }
    }
}

/** 调用方：每月 1 号凌晨给商户出上个月的结算单。 */
final class MonthlySettlement {
    record Line(String merchant, long cents) {}          // 图里流动的行，不可变

    interface OrderDb { List<String> shards(String month) throws Exception; List<Line> paid(String month, String shard) throws Exception; }
    interface SettleDb {
        void upsert(String table, String month, String batchId, List<Line> rows) throws Exception;   // 主键（月份，商户）
        void publishTotal(String month) throws Exception;                                           // 一条分组求和，主键（月份）
    }
    interface Ledger { boolean done(String month); void markDone(String month); }

    private final OrderDb orders; private final SettleDb db; private final Ledger ledger;
    MonthlySettlement(OrderDb orders, SettleDb db, Ledger ledger) { this.orders = orders; this.db = db; this.ledger = ledger; }

    void run(String month) throws Exception {
        if (ledger.done(month)) return;                  // 规则 8：这个月已经跑成功过
        Source<Line> src = new Source<>() {              // 按商户哈希分片：同一个商户的订单都在同一批里
            public List<String> splits() throws Exception { return orders.shards(month); }
            public List<Line> read(String shard) throws Exception { return orders.paid(month, shard); }
        };
        new Flow<Line>(64, 3, 1000)
                .node(new Node<Line>("load", 2, (rows, out) -> rows.forEach(r -> out.emit("out", r))).source(src))
                .node(new Node<Line>("fee", 4, MonthlySettlement::fee)
                        .sink("out", b -> db.upsert("settlement", month, b.id(), b.rows()))
                        .sink("big", b -> db.upsert("review_list", month, b.id(), b.rows())))
                .edge("load", "out", "fee")
                .run();                                  // 抛错就到不了下面两行
        db.publishTotal(month);                          // 规则 7：要全量才能算的，等全部落表后用一条查询算
        ledger.markDone(month);                          // 规则 8：最后才记成功；中途挂了下次整轮重跑
    }

    // 规则 2：静态方法，不碰任何字段
    static void fee(List<Line> rows, Out<Line> out) {
        Map<String, Long> sum = new TreeMap<>();
        for (Line r : rows) sum.merge(r.merchant(), r.cents(), Long::sum);
        sum.forEach((m, c) -> {
            out.emit("out", new Line(m, c - c * 6 / 1000));             // 扣千分之六手续费
            if (c >= 100_000_00L) out.emit("big", new Line(m, c));      // 分叉：大额商户另写一张复核名单
        });
    }
}
```

### 边界情况

- 来源没有数据：工人立刻结束，结束信号照常往下传，`run()` 正常返回，汇总照做（得到 0 还是没有行，看那条 SQL 怎么写）。
- 重复启动同一期：成功过的直接返回。**两个进程同时启动同一期，骨架没有处理**，两边会各跑一遍，结果相同但白跑一轮。业务里要先抢一把带期限的锁，见 [超时与租约](../../spring/x16/README.md)。
- 并发：一个节点多个工人，同一个输入队列谁空谁取，批的先后顺序不保证。要求有先后的数据必须切在同一批里，例子里按商户分片就是为了这个。
- 失败后结果不明：写库超时算失败，整批重做，靠覆盖写保证结果相同。**重跑前源数据变了**，上一轮写下的行不会被删。来源要读固定的快照（例子里是已经结束的上个月）；做不到的，写库时带上轮次号，汇总只认最新一轮。
- 进程中途挂掉：内存里的批全丢，已写的行留在库里，成功标记没写。下次整轮重跑。断点到批需要把批和进度存到进程外面，那是 pipeliner 的 `CLUSTER` 模式，骨架没有做。
- 坏批：骨架遇到坏批整轮失败，不汇总。业务允许跳过时，把这一批的编号和错误记进一张死信表再放行，但成功标记要改成「有缺口」，由人确认后才能对外发布总额。
- 数量上限：队列里最多压着「容量 × 每批行数」这么多行，另加每个工人手里的那一批。节点输出的行数比输入多很多时，把分片切小。
- 卡住的节点：节点里的查库和网络调用要自己带超时。一个工人卡死在业务代码里，别的工人会停，但 `run()` 等不到它退出，不会返回。
- 输出口名字写错：没有下游也没有写库的输出口，骨架当成失败处理，不会悄悄丢数据。它也会白白重试几次。
- 行是可变对象时：骨架重试时只复制了列表，没有复制行。行用 `record` 这类不可变类型；用可变对象就得在重试前深拷贝。

### 和规格卡不一样的地方

P03 没有规格卡，对照 [X09 构形说明](../../../shapes/X09-dataflow-graph.md) 和节点之间的背压 [S27 双水位](../../../shapes/S27-watermark-backpressure.md)：

- 通道的背压对应 S27 里「两条线」的那一种：按积压计，没有后台工作者。S27 让停和恢复用不同的水位线；被停的生产者默认由消费者唤醒，非要轮询得写明原因和间隔。**单进程里照本页**：一条有界的阻塞队列就够了，满了等、有空位就被唤醒，等于停和恢复用同一条线。每 100 毫秒醒一次只是为了看停止标志，不是在轮询余量。等的人是图里自己的工人，没有请求在等，所以不设等待上限，S27 允许这样。跨进程的通道（消息队列、Redis 流）没有阻塞队列可用，那时听 S27。
- 构形说明讲的是 pipeliner 的全貌：多进程、断点到批、五种闸门、死信。本页骨架只有单进程、整轮重跑、一道「全部成功才汇总」的闸门。**需求在骨架范围内的照本页**；超出的（等外部回调、等人工审批、断点到批），用 pipeliner 本身，不要自己往骨架上加。
- pipeliner 里坏批可以进死信、由人跳过。**骨架默认整轮失败，照本页**，除非需求明确写了可以跳过，做法见上面「坏批」一条。
