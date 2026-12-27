<!-- 由 tools/build_skill.py 从 shapes/examples/P03-pipeliner.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/examples/P03-pipeliner.md -->

# pipeliner 流式数据流图：源码走读

> 仓库：https://github.com/amwtke/pipeliner｜实例：仓库自带的净需求示例（`pipeliner-example` 里的 `NetDemandGraphConfig`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

> **要照着写代码**：看 [数据分批流过几道工序](https://github.com/amwtke/x-shape/blob/master/archs/pipeliner/x9/P03-batch-graph.md)，那一页有规则、能运行的单进程骨架和边界情况。本页是源码走读，讲框架内部怎么做。需要多进程、断点续跑到批、等人工审批的，直接用 pipeliner，不要自己写。

## 这个构形是什么

把 BA 画的数据流图还原成由 pipeline 组成的有向图：节点只回答「一批行进来，出去什么行」，框架负责缓冲、并行、重试和背压。

<!-- gen:what:begin -->
- **生活里**：工厂流水线：每个工位只做一道工序，传送带负责运送和排队。
- **业务里**：对账、ETL、净需求计算、日志加工、风控特征计算。
- **属于**：[X09 数据流图](X09-dataflow-graph.md)，数据一批批流过由节点连成的图。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

什么时候用，业务文档里出现下面的信号：

- 业务文档配了一张数据流图：方框是「某某计算」，箭头标着数据从哪来、到哪去，有些箭头要等上一块全部落表后才能走。
- 数据量大到一次装不进内存，需要分批处理，并且要多个实例并行。
- 上下游处理速度不同，需要有人管「下游慢了上游怎么办」。

框架这边（固定的流程）：

- 图的构建与校验：pipeline、stream 边、闸门（gate）的结构检查，再由 `Planner` 做语义检查并切成 run；
- 工作循环：读一个 chunk、交给 runner 处理、提交输出，失败重试，超过次数进死信；
- 缓冲与背压：各 pipeline 之间用有长度限制的通道，下游满了上游提交被拒并等待。

业务这边（要填的扩展点）：

- 一个 runner 类：`RowRunner` 一次一行，或 `BatchRunner` 一次一个 chunk，从 `Collector` 往下游发行；
- 图的声明：用 builder 写出有哪些 pipeline、怎么连、哪里设闸门；
- 数据源与落点的描述（示例里用 `JdbcSources`、`JdbcSinks`）。

## 1. 框架这边：固定的流程

每个 pipeline 在每个 pod 上有若干个工作线程，每个线程跑一个 `ClusterPipelineWorker`。一次处理一个 chunk：读入、交给 runner、提交输出。

<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/worker/ClusterPipelineWorker.java:176-181 -->
```java
() -> {
    Chunk in = load(entry);
    ChunkResult res = processor.process(in);
    commit(entry, inputEdge, in, res);
    return null;
});
```
<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/worker/ClusterPipelineWorker.java:202-213 -->
```java
while (true) {
    CommitResult r = s.plane.commit(req);
    if (r == CommitResult.OK) {
        s.metrics.chunkProcessed(roundId, pp.getRunId(), pp.getPipelineId(), res.rowsIn, res.rowsOutTotal, res.costMillis);
        return;
    }
    if (r == CommitResult.CONFLICT) {
        log.debug("commit conflict for {} {} (already handled elsewhere); dropping", entry.getStreamKey(), entry.getEntryId());
        return;
    }
    waitForRoom(outKeys);
}
```
<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/worker/ClusterPipelineWorker.java:217-227 -->
```java
private void waitForRoom(List<String> outKeys) throws InterruptedException {
    long t0 = System.currentTimeMillis();
    while (true) {
        if (killed || stopRequested) throw new InterruptedException("worker stopping");
        boolean room = true;
        for (String k : outKeys) if (s.plane.streamLength(k) >= cfg.getLowWatermark()) { room = false; break; }
        if (room) break;
        Thread.sleep(200);
    }
    s.metrics.busyWait(roundId, pp.getPipelineId(), System.currentTimeMillis() - t0);
}
```
<!-- src: pipeliner/pipeliner-dataplane-redis/src/main/resources/lua/commit.lua:9-16 -->
```lua
local hw = tonumber(ARGV[3])
if hw > 0 then
  for i = 3, #KEYS do
    if redis.call('XLEN', KEYS[i]) >= hw then return -1 end
  end
end
if redis.call('XACK', KEYS[1], ARGV[1], ARGV[2]) == 0 then return 0 end
redis.call('XDEL', KEYS[1], ARGV[2])
```
读法：

- 三步写在引擎里：`load`、`processor.process`、`commit`。runner 的调用包在 `processor.process(in)` 里，摘录里看不到；通道读写和确认也不在节点代码里，而在 `load` 和 `commit`。
- 失败的 chunk 由外层处理：`handle` 里重试用完仍失败就 `deadLetter`（`pipeliner/.../ClusterPipelineWorker.java:183` 的 `deadLetter`）。
- 提交有三种结果：`OK` 返回；`CONFLICT` 表示别处已处理，丢弃；其余（被拒）调 `waitForRoom` 后回到 `while (true)` 重试提交，已算好的结果 `res` 不重算。
- 背压的高水位在 Lua 脚本里判断：任一下游通道 `XLEN` 达到高水位就返回 `-1`，在 `XACK` 之前返回，输入条目保持未确认。
- 背压的低水位在 `waitForRoom` 里判断：所有输出通道长度都低于 `getLowWatermark()` 才继续，否则睡 200 毫秒再查。
- 默认水位在 `pipeliner/.../RuntimeConfig.java:37-38` 的 `highWatermark = 64`、`lowWatermark = 32`。

## 2. 业务这边：仓库里的例子写了什么

净需求示例声明了八个 pipeline、两条 stream 边、四个闸门。下面只摘其中 `big-net` 到 `core-grade` 这一段，加上两个 runner。

<!-- src: pipeliner/pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/NetDemandGraphConfig.java:36-37 -->
```java
public PipelineGraph netDemandGraph(FakeAlgoSink algoSink) {
    return PipelineGraph.builder(Demo.GRAPH)
```
<!-- src: pipeliner/pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/NetDemandGraphConfig.java:48-56 -->
```java
.pipeline("big-net", p -> p
        .batch(BigNetRunner.class)
        .sink(JdbcSinks.mysql("mysql").table("ex_nd1_big").upsertKeys("plan_version", "material_id", "node", "month").versionColumn("pg_version")
                .dataset("nd1_big").build())
        .chunkKey("material_id").chunkRows(rows(5000)))
.pipeline("core-grade", p -> p
        .row(CoreGradeRunner.class)
        .sink(JdbcSinks.clickhouse("ch").table(CH + "ex_grade_result").versionColumn("pg_version").dataset("grade_result").build())
        .chunkRows(rows(5000)))
```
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
<!-- src: pipeliner/pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/runner/BigNetRunner.java:15-19 -->
```java
public final class BigNetRunner implements BatchRunner {
    @Override
    public void process(List<Row> rows, Collector out, RunContext ctx) {
        if (rows.isEmpty()) return;
        Fault.check(ctx);
```
<!-- src: pipeliner/pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/runner/CoreGradeRunner.java:20-29 -->
```java
@Override
public void process(Row row, Collector out, RunContext ctx) throws Exception {
    if (delayMs > 0) Thread.sleep(delayMs);
    String node = row.getString("node");
    BigDecimal gd = row.getDecimal("gd");
    BigDecimal core = q(RHO.multiply(gd));
    out.emit(Row.of("plan_version", row.getString("plan_version"), "material_id", row.getString("material_id"),
            "site", siteOf(node), "node", node, "month", row.getInt("month"), "gd", q(gd), "nd1", q(row.getDecimal("nd1")),
            "core", core, "refurbishable", q(G.multiply(core)), "scrap", q(C.multiply(core))));
}
```
读法：

- 图是 builder 一次写完：`PipelineGraph.builder(Demo.GRAPH)` 开头，`.build()` 收尾，中间每个 `.pipeline(id, ...)` 是一个节点。
- 扩展点一：每个 pipeline 指定一个 runner 类。`big-net` 用 `.batch(BigNetRunner.class)`，一次拿一个 chunk 的行列表；`core-grade` 用 `.row(CoreGradeRunner.class)`，一次一行。
- 扩展点二：runner 只做「进来的行，算出什么行，`out.emit`」。`CoreGradeRunner` 读 `gd`，算出 `core`、`refurbishable`、`scrap` 后发出一行；落库、分批、重试都不出现在这个方法里。
- 数据流图的边：`.edge("big-net", "core-grade")` 是一条 stream 边，上游 chunk 直接送进下游；`gd-fix.big` 表示 `gd-fix` 的 `big` 端口。
- 闸门是另一类边：`.gate(..., g -> g.after(...).before(...))` 在 `after` 列出的 pipeline 和 `before` 列出的 pipeline 之间放一道闸；示例里的四道分别用 `externalCountOf`、`barrier`、`condition`、`manual` 四种类型。
- 分批粒度也在声明里：`.chunkRows(rows(5000))` 是每个 chunk 的行数，`.chunkKey("material_id")` 也写在同一处。

## 3. 检查：写错了谁来拦

校验分两层：`build()` 查结构，`Planner` 查语义；图一登记就立刻 plan。

<!-- src: pipeliner/pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/graph/PipelineGraph.java:86-92 -->
```java
for (PipelineSpec s : specs) {
    if (s.getId() == null || s.getId().isEmpty()) throw new PipelinerException("pipeline id must not be empty");
    if (s.getId().length() > ControlPlaneStore.MAX_PIPELINE_ID_LENGTH)
        throw new PipelinerException("pipeline id must be at most " + ControlPlaneStore.MAX_PIPELINE_ID_LENGTH + " characters: " + s.getId());
    if (map.put(s.getId(), s) != null) throw new PipelinerException("duplicate pipeline id: " + s.getId());
    // ':' separates the parts of a batch id / signal key (ChunkIds.batchId); chunk ids embed port names
    if (s.getId().indexOf(':') >= 0) throw new PipelinerException("pipeline id must not contain ':': " + s.getId());
```
<!-- src: pipeliner/pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/plan/Planner.java:247-254 -->
```java
if (!from.getPorts().contains(e.getFromPort()))
    throw new PlanException("edge " + e.getFromPipeline() + "." + e.getFromPort() + " -> " + e.getToPipeline()
            + ": port '" + e.getFromPort() + "' is not declared on pipeline " + e.getFromPipeline() + " " + from.getPorts());
if (e.getFromPipeline().equals(e.getToPipeline())) throw new PlanException("edge " + e.getFromPipeline() + " -> itself: self loop");
if (!usedPorts.add(e.getFromPipeline() + "." + e.getFromPort()))
    throw new PlanException("port " + e.getFromPipeline() + "." + e.getFromPort() + " has more than one outgoing stream edge");
if (to.getSource() != null)
    throw new PlanException("pipeline " + e.getToPipeline() + " has a source and cannot have an incoming stream edge (from " + e.getFromPipeline() + ")");
```
<!-- src: pipeliner/pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/plan/Planner.java:128-137 -->
```java
for (G x : gates) {
    for (String a : x.after)
        for (String b : x.before)
            if (runOf[idx.get(a)] == runOf[idx.get(b)]) {
                boolean direct = false;
                for (EdgeSpec e : edges) if (e.getFromPipeline().equals(a) && e.getToPipeline().equals(b)) direct = true;
                throw new PlanException("gate " + x.id + ": after (" + a + ") and before (" + b + ") are in the same run; change the stream edge "
                        + a + "->" + b + (direct ? "" : " (or the stream path connecting them)") + " into a materialized dataset");
            }
}
```
<!-- src: pipeliner/pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/GraphRegistry.java:19-22 -->
```java
public ExecutionPlan register(PipelineGraph graph) {
    ExecutionPlan plan = new Planner(options).plan(graph);
    plans.put(graph.getName(), plan);
    return plan;
```
<!-- src: pipeliner/pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/engine/RuntimeConfig.java:72-73 -->
```java
if (lowWatermark <= 0) bad.add("lowWatermark must be > 0, got " + lowWatermark);
if (highWatermark < lowWatermark) bad.add("highWatermark (" + highWatermark + ") must be >= lowWatermark (" + lowWatermark + ")");
```
读法：

- 结构层：`build()` 里 pipeline id 为空、过长、重复、含冒号，都抛 `PipelinerException`；边或闸门引用不存在的 pipeline 也在这里挡住（`pipeliner/.../PipelineGraph.java:105` 的 `unknown pipeline`）。
- 语义层：`Planner` 的 `validate` 查端口没声明、自环、一个端口多条 stream 边、有 source 的 pipeline 又有入边，违规抛 `PlanException`。
- 图的形状：stream 边成环在 `topo` 里报 `cycle through stream edges`（`pipeliner/.../Planner.java:360` 的 `PlanException`）。
- 闸门死锁：闸门前后两端落在同一个 run（由 stream 边连通），抛 `PlanException` 并提示把那条 stream 边改成落表的数据集。
- 登记即校验：`GraphRegistry.register` 里 `new Planner(options).plan(graph)`，图不合格时 `register` 抛异常，不会等到有数据时。
- 运行参数也有校验：`highWatermark` 小于 `lowWatermark` 会进入 `bad` 列表。
- 只靠约定的一条：runner 不保留跨 chunk 的状态。`RowRunner` 的注释写「Instances are shared across threads: must be stateless/thread-safe」（`pipeliner/.../RowRunner.java:3-4` 的 `RowRunner`），框架不检查。

## 4. 元素对照

| 构形的元素 | 仓库里的位置 |
|---|---|
| 固定流程：工作循环（读、处理、提交） | `pipeliner/.../ClusterPipelineWorker.java:176-181` 的 `processor.process`、`commit` |
| 固定流程：提交被拒后等待再重试 | `pipeliner/.../ClusterPipelineWorker.java:202-213` 的 `waitForRoom`；`:217-227` 的 `getLowWatermark` |
| 固定流程：高水位拒绝提交 | `pipeliner/.../commit.lua:12` 的 `XLEN`、`return -1` |
| 扩展点：行级、批级 runner | `pipeliner/.../RowRunner.java:5` 的 `RowRunner.process`；`pipeliner/.../BatchRunner.java:7` 的 `BatchRunner.process` |
| 扩展点：图的声明 | `pipeliner/.../NetDemandGraphConfig.java:37` 的 `PipelineGraph.builder`；`:48-56` 的 `.pipeline` |
| 扩展点：stream 边、闸门 | `pipeliner/.../NetDemandGraphConfig.java:87-88` 的 `.edge`；`:89-93` 的 `.gate` |
| 规则：结构校验 | `pipeliner/.../PipelineGraph.java:81-118` 的 `build` |
| 规则：语义校验、成环、闸门死锁 | `pipeliner/.../Planner.java:240-264` 的 `validate`；`:360` 的 `cycle through stream edges`；`:131` 的 `runOf` |
| 规则：登记即 plan | `pipeliner/.../GraphRegistry.java:20` 的 `new Planner(options).plan(graph)` |
| 规则：水位参数的相对大小 | `pipeliner/.../RuntimeConfig.java:73` 的 `highWatermark` |
| 规则：runner 无状态 | 只靠约定，见 `pipeliner/.../RowRunner.java:3-4` 的 `RowRunner` 注释 |

## 5. 与内核构形的关系

- 内核里没有与它整体对应的东西，只有零散的片段，分「图」和「引擎持有循环与流控」两类，见 [existing-shapes-in-kernel.md 第 3 章](https://github.com/amwtke/x-shape/blob/master/shapes/existing-shapes-in-kernel.md)。
- 图一侧：media controller 的 entity、pad、link 在 `media_pipeline_start` 时才逐 pad 校验；DAPM 的 route 用字符串声明，名字在运行时才查；该文档 3.1 节列了这些。这里是在定义时用 `build()` 加 `plan()` 校验。
- 流控一侧：发送队列的停与醒、页回收的三水位，都是「高水位停、低水位醒」一类的做法（该文档 3.2 节）；对应规格卡 [S27 双水位背压](S27-watermark-backpressure.md) 里「两条线」的那一种：按积压计，没有后台工作者。
- 引擎持有循环、节点只回答局部问题，在内核里是 iomap、seq_file、页表遍历一类（该文档 3.2 节）。
- 该文档写明，pipeliner 的主体是分布式运行时，构形只是最上面一层。
