# z00 作者已有的三个「形状」调研

调研对象（全部只读，未修改、未 fetch、未运行构建或测试；所有行号来自实际打开的文件，路径相对各仓库根目录）：

- MyLuncher：`../MyLuncher`
- statemachine：`../statemachine`
- pipeliner：`../pipeliner`

注意：任务说明把 pipeliner 描述为「轻量级流式数据处理形状」，但它的 README 自称「嵌入 Spring Boot 的分布式流式批量计算框架」（`README.md:10`），依赖 Redis Streams、MySQL、ClickHouse，体量远大于另外两个（约 13,000 行）。其「形状」只是最上面一层（图 + runner/sink/gate 槽位），下面是一整套分布式运行时。

---

## 1. 基本面

| 项 | MyLuncher | statemachine | pipeliner |
|---|---|---|---|
| 语言 | Java，编译目标 25（`pom.xml:12-13`） | Java 8 源码（`pom.xml:26`），可在 Spring Boot 2.7.18 / 3.5.9 上跑（`pom.xml:29,111`） | Java 8 字节码（`pom.xml:24` `maven.compiler.release=8`），构建用 JDK 21（`README.md:228`） |
| 构建 | Maven 单模块，`maven-assembly-plugin` 打 fat jar | Maven 多模块（core / spring-boot-starter / sample-procurement / example，`pom.xml:17-20`） | Maven 多模块，9 个模块（api / core / runtime / dataplane-redis / store-redis / store-mysql / connectors / spring-boot-starter / example） |
| 主要依赖 | Lombok 1.18.38、slf4j、JUnit 5.13.4（`pom.xml:14-47`）；运行时不依赖 Spring | core 运行时零依赖（`README.md:7`）；starter 依赖 spring-boot-autoconfigure / spring-tx / spring-jdbc；不用 Lombok | Spring Boot 2.7.18、Lombok 1.18.30、clickhouse-jdbc 0.7.2、Redis（Streams，Lua 脚本）、MySQL、Micrometer |
| 主代码规模（不含测试） | 32 个 java，1068 行（含 example/password） | 92 个 java，5183 行（core 22 文件/1365 行；starter 33/2152；sample 10/495；example 27/1171） | 约 163 个 java，约 13,035 行（runtime 4042、core 2957、store-redis 1239、starter 1306、example 1261、store-mysql 788、dataplane-redis 596、api 447、connectors 399） |
| 测试规模 | 7 个测试文件 | 约 29 个测试相关文件 | 53 个测试 java 文件；README 称 504 个测试（`README.md:316`），未验证 |
| 最近 3 次提交 | 2026-08-18 09:44 `Step 3: Upgrade Java compiler target to 25 - Compile: SUCCESS, Tests: 25/25 passed`；2026-08-17 20:21 `add 添加密码校验任务示例`；2026-08-17 17:50 `refactor 去除 Spring 装配绑定` | 2026-11-29 23:54 `新增 example：README 订单流程例子的完整工程`；23:16 `接入 Entire：启用 Claude Code 会话检查点`；09:50 `实现流程状态机引擎：纯 Java 内核 + Spring Boot 接入层 + 采购审批示例` | 2026-11-14 20:56 `Support Redis 6.0 (drop XAUTOCLAIM, XTRIM MINID and exclusive XRANGE) (#1)`；19:06 `Rewrite README as a landing page; move reference and internals into docs/`；17:17 `Load-test harness and demo knobs (cap-alloc mode/parallelism, algo-callback timeout)` |
| `git remote -v` | `origin git@github.com:amwtke/MyLuncher.git` | `github git@github.com:amwtke/statemachine.git`；另有 `origin entire://aws-ap-southeast-1.entire.io/et/amwtke/statemachine`（fetch），push 到 GitHub | `origin git@github.com:amwtke/pipeliner.git` |
| 工作区 | 干净（`git status --short` 无输出） | 干净 | 干净 |

补充：

- MyLuncher 的 `AGENTS.md:10` 写「Target Java 17」，但 `pom.xml:12-13` 已是 25，文档与构建不一致。
- 提交历史总长度未统计，只看了最近 3 条。statemachine 最近 3 条都在 2026-11-29 一天内。

---

## 2. 定位（README 原话）

### MyLuncher

- `README.md:3-6`：「MyLuncher is a small, container-independent task processing engine. A large task is represented by a context and split into ordered processors. The runtime does not depend on Spring: processors are ordinary Java objects and are registered explicitly.」
- `README.md:54-55`：「`forProcessorType(MyProcessor.class)` makes collection an internal framework step; the client never handles a processor list.」
- `README.md:68-71`：「Processors run in ascending `@SortOrder`. ... When a processor fails, the context records the exception under that processor's name, making the failing subtask easy to locate.」
- `README.md:73-83`：password 示例把「密码校验」拆成独立 processor；「`PasswordValidationConstant` lists all eight processing stages and their order in one place; use an IDE's reference navigation on a stage constant to jump to its processor.」
- README 没有「它解决什么问题」这类动机段，只有用法。

### statemachine

- `README.md:3`：「一个事件驱动的流程状态机引擎，分两层」：无状态内核（「阶段（节点）+ 事件（边）构成的不可变的图，带 guard / action / activity 和自动推进」，`:7`）+ Spring Boot 接入层（事务、锁、幂等、流水、故障恢复，`:8`）。
- `README.md:9`：示例「把『企业采购审批流程』流程图翻译成状态机」。
- `README.md:14`：「状态机不存状态。给它当前阶段和一个事件，它告诉你下一个阶段。」
- `README.md:15`：「一个阶段 + 一个事件 → 唯一目标。不唯一在 `build()` 时就报错。条件分支不靠『同一事件多个目标』，而是由阶段上的活动根据业务数据决定发哪个事件。」
- `README.md:55`：`StateMachineDiagram.mermaid(sm)` / `plantUml(sm)`「把图导出来，和需求文档里的流程图逐条对照」。
- 源码注释 `StateMachineBuilder.java:19`：「照着流程图把节点和边逐条翻译过来即可」；`ProcurementStateMachine.java:38`：「读法和流程图一样，从上往下」。
- 没有单独的「定位」章节。

### pipeliner

- `README.md:10-13`：「嵌入 Spring Boot 的分布式流式批量计算框架。把一次大批量计算描述成一张 pipeline 图，框架把它切成可以断点续跑的小段，在多个 pod 上并行执行，自带背压、闸门和管理界面。只需要一个 Redis。」
- `README.md:44`：「有一类计算既不是实时流，也不是一条 SQL 能做完的：每月或每天跑一次，输入是几百万到上千万行的快照数据，要经过几十个步骤，中间还要等外部算法回调、等人审批。」
- `README.md:56-57`：「你只写业务：数据从哪读（source）、怎么算（runner）、写到哪（sink），再用一张图把它们连起来。框架负责其余的事：切分数据、多 pod 并行、限速、失败重试、断点续跑、等待外部条件、展示进度。」
- `docs/pipelinegraph-design.md:5`：对应《售后预测计划净需求计算模型（参考版）》的 7 个阶段、52 个步骤。
- 「还原 BA 的数据流图」「弥补 MyLuncher 只能单步处理」这两个意图在三个仓库的文档中均未找到明文，只能视为作者口头说明，仓库里无法证实。

---

## 3. 形状解剖

### 3.1 MyLuncher（责任链）

#### a. 骨架

框架掌握的控制流：把一组 Processor 按优先级升序排列，依次调用 `process(ctx)`；每步后检查 `ctx.isFinished()`，为真则提前结束；任一步抛异常则记录到 ctx 并中止。

| 元素 | 位置 |
|---|---|
| 步骤接口 `Processor<T extends ProcessorContext>`：`void process(T) throws ProcessorException`、`int getPriority()`、`getProcessorName()` | `src/main/java/runtime/processor/baseprocessor/Processor.java:3-12` |
| 上下文基类（`isFinished`、`exceptions` Map、`ignoreProcessorList`、`sessionId`、`logError`） | `.../baseprocessor/ProcessorContext.java:10-29` |
| `@SortOrder(int)`，TYPE 级、运行时保留，默认 `Integer.MIN_VALUE` | `.../annotation/SortOrder.java:9-14` |
| `DefaultProcessor<R, T extends DefaultProcessorContext<R>>`：`getPriority()` 默认读 `@SortOrder`，无注解为 0 | `.../defaultprocessor/DefaultProcessor.java:6-15` |
| `DefaultProcessorContext<R>`：内含 `DefaultProcessorResult<R>`；`successfullyFinishedAndSetResult(R)` 设置结果并置 finished | `.../defaultprocessor/DefaultProcessorContext.java:11-26` |
| **主循环** `AbstractService.innerRun`：排序（`:28`）→ 过滤 ignore 列表（`:29,52-60`）→ 跳过 `PROCESSOR_IGNORED(-1)`（`:30`）→ 调用 `process`（`:34`）→ finished 则 break（`:36-38`）→ 异常记入 ctx 后重抛（`:39-45`）→ 循环结束 `setFinished(true)`（`:49`） | `.../baseservice/AbstractService.java:22-50` |
| 同步/异步入口 `DefaultProcessorService.runProcessors`（吞掉异常，置 `successful=false`，`:19-25`）、`runProcessorsAsync`（CompletableFuture + Executor，`:30-46`） | `.../defaultprocessor/DefaultProcessorService.java:10-47` |
| 门面 `ProcessorPipeline<R,C>`：`builder().addProcessor(..).build()`，或 `forProcessorType(Class)` 自动发现；至少一个 processor（`:23-25`） | `.../defaultprocessor/ProcessorPipeline.java:18-84` |
| 自动发现 `ProcessorCollector.collectProcessor`：按 marker 接口所在包扫描 class 目录和 JAR（`:42-67`），跳过接口/抽象类，要求顶层或 static 类 + 无参构造（`:183-232`），按 `(priority, 类全名)` 排序（`:64-66`） | `.../collector/ProcessorCollector.java` |
| 附带的队列批消费基类 `AbstractServiceQueueAsync<T>`：单线程 + BlockingQueue + `consumer(List<T>)`，与 pipeline 无关，README 未提及 | `.../defaultprocessor/AbstractServiceQueueAsync.java:12-93` |

#### b. 槽位

业务开发者要写四类东西（见 `src/main/java/example/password/`）：

1. 一个 **marker 接口**：`interface XxxProcessor extends DefaultProcessor<R, XxxContext> {}`（`PasswordValidationProcessor.java:8-10`，注释写明是「used by the framework to discover ... steps」）。
2. 一个 **Context 子类**：继承 `DefaultProcessorContext<R>`，装输入与累积中间状态（`PasswordValidationContext.java:9-37`，带 `reject(code,msg)` 去重累积违规）。
3. 若干 **Processor 实现**：`@SortOrder(常量)` + `public final class ... implements XxxProcessor`，实现 `void process(XxxContext)`；无参构造；顶层或 static 类。
4. 一个**常量类**集中声明顺序（`PasswordValidationConstant.java:8-17`：`PROCESS_REQUIRED=10 ... PROCESS_RESULT=80`）和一个**门面**（`PasswordValidator.java:7-14`：静态 `ProcessorPipeline.forProcessorType(PasswordValidationProcessor.class)`）。

最小真实示例（`src/main/java/example/password/processor/PasswordLengthProcessor.java:11-27`）：

```java
@SortOrder(PROCESS_LENGTH)
public final class PasswordLengthProcessor implements PasswordValidationProcessor {
    @Override
    public void process(PasswordValidationContext context) {
        if (!context.hasPasswordInput()) {
            return;
        }
        int length = context.getPassword().length();
        if (length < PasswordPolicy.MIN_LENGTH || length > PasswordPolicy.MAX_LENGTH) {
            context.reject(
                    PasswordViolationCode.INVALID_LENGTH,
                    "Password length must be between " + PasswordPolicy.MIN_LENGTH
                            + " and " + PasswordPolicy.MAX_LENGTH);
        }
    }
}
```

终结步（`PasswordValidationResultProcessor.java:10-17`）调用 `context.successfullyFinishedAndSetResult(new PasswordValidationResult(...))` 收尾。

#### c. 映射表：业务文档 → 代码

| 业务文档元素 | 代码元素 |
|---|---|
| 一个业务任务（一份多步骤流程说明） | 一个 marker 接口 `XxxProcessor` + 一个门面类 `Xxx` 持有静态 pipeline + 一个 Context 类 + 一个 Result 类型 |
| 流程里的一个步骤 / 一条校验规则 | 一个 `final class XxxStepProcessor implements XxxProcessor`，一个文件 |
| 步骤的先后顺序 | `XxxConstant` 里一个 `PROCESS_*` 整数常量（10、20、30，留空隙）+ 该步骤类上的 `@SortOrder(常量)` |
| 任务的输入 | Context 的构造参数 / final 字段 |
| 步骤间累积的中间结果 | Context 的字段与方法（如 `violations` + `reject`） |
| 任务的最终输出 | `DefaultProcessorResult<R>` 的 R；由最后一个 processor 调 `successfullyFinishedAndSetResult` |
| 「满足条件就提前结束」 | 在 `process` 内调 `ctx.setFinished(true)` / `successfullyFinishedAndSetResult` |
| 「某步骤失败则整体失败」 | `process` 抛 `ProcessorException`（框架记入 `ctx.exceptions` 并中止） |

#### d. 不变式与「唯一写法」规则

| 规则 | 强制方式 |
|---|---|
| 步骤必须实现 `process(ctx)` 且 ctx 类型与泛型一致 | 机器强制（编译期）：Java 泛型 `Processor<T extends ProcessorContext>`（`Processor.java:3-4`） |
| 步骤顺序由 `@SortOrder` 决定 | 机器强制执行排序（`AbstractService.java:28`）；但注解本身可选，缺省为 0（`DefaultProcessor.java:13-14`） |
| 自动发现：必须是具体类、顶层或 static、无参构造 | 机器强制，**运行时**（首次触发 `forProcessorType` 时）抛 `ProcessorCollectionException`（`ProcessorCollector.java:207-231`），不是编译期 |
| 至少一个 processor | 机器强制，构造 pipeline 时抛 `IllegalArgumentException`（`ProcessorPipeline.java:23-25`） |
| 不依赖 Spring、显式注册 | 约定 + 设计（`README.md:5-6`） |
| 一个步骤一个类、步骤常量集中、命名 `XxxProcessor` | 仅约定（示例是榜样，无校验） |
| `@SortOrder` 值唯一 | **未强制**：同值时 builder 路径保持注册顺序（`sorted` 稳定），自动发现路径按类全名（`ProcessorCollector.java:64-66`）；没有重复值检测 |

#### e. 上下文、错误、并发等

- **上下文传递**：同一个 Context 对象可变地穿过所有步骤；`ProcessorContext` 自带 `sessionId`（UUID，`:13`）、`exceptions`（ConcurrentHashMap，`:21`）。步骤间交换数据靠 Context 字段，无类型化的「步骤输出」。
- **错误**：processor 抛 `ProcessorException | RuntimeException` 时 `ctx.logError(processorName, ex)`（`putIfAbsent`）并重抛（`AbstractService.java:39-45`）；`runProcessors` 吞掉异常并把 `result.successful=false`、打印全部异常（`DefaultProcessorService.java:19-26`）。调用方要自己判断结果是否为空：`PasswordValidator.validate` 直接 `getResult()`（`:13`），中途抛异常时会得到 null，示例没有处理。
- **回滚/补偿**：无。
- **重试**：无（`AbstractServiceQueueAsync` 异常时 sleep 10s 后继续循环，`:68-75`，不重试该批数据）。
- **并发/异步**：`runAsync` 把整条链丢给调用方提供的 `Executor`（`ProcessorPipeline.java:56-60`）；链内步骤仍串行；Context 的 `exceptions` 是线程安全 Map，其余字段不是。
- **事务**：无。

---

### 3.2 statemachine（状态机）

#### a. 骨架

框架掌握的控制流：给定 (当前阶段, 事件, 业务上下文)，在不可变转移表里查唯一的一条边 → 执行 guard → 按序执行 action → 返回目标阶段；到达阶段后可选地执行该阶段唯一的 activity，activity 返回「发某事件」或「等待」，引擎据此自动推进，上限 `maxAutoSteps`。Spring 层在其上包了「加锁 → 事务 → 幂等 → 读阶段(FOR UPDATE) → fire → CAS 写回 → 记流水」（`README.md:99`）。

| 元素 | 位置 |
|---|---|
| `PhaseEnum`（`name()`、`code()`、`label()`），`EventEnum` 同构；「用枚举即可」 | `statemachine-core/src/main/java/io/github/amwtke/statemachine/PhaseEnum.java:12-26` |
| `StateMachineBuilder`：`create(code)`（`:68`）、`name`、`initState`（`:82`）、`terminalState`（`:96`）、`transition`（`:104,115`）、`transitionFrom`（`:123,129`）、`activity`（`:140`）、`autoFire`（`:154`）、`listener`、`maxAutoSteps`、`skipReachabilityCheck`、`build()`（`:186-238`） | `.../StateMachineBuilder.java` |
| 函数式接口 `Guard`（`boolean test(TransitionContext)`，`Guard.java:12-14`）、`Action`（`void execute(TransitionContext)`，`Action.java:12-14`）、`Activity`（`ActivityResult execute(ActivityContext)`，`Activity.java:18-21`，辅助工厂 `fire/decide/perform` `:24-47`） | 同目录 |
| 不可变状态机 `DefaultStateMachine`：`fire`（`:167`，guard→actions→listeners→返回目标）、`step`（`:186`，执行 activity，若发事件则 `fire`）、`fireAndRun`（`:211`）、`runFrom`（`:218-230`，`for i<maxAutoSteps`，超限抛 `MaxStepsExceededException`）、`requireTransition`（`:231`，无边抛 `NoTransitionException`） | `.../DefaultStateMachine.java` |
| `StateMachineRegistry`（按 code 登记查找，保证 code 唯一） | `.../StateMachineRegistry.java` |
| `StateMachineDiagram.mermaid/plantUml`（导出图以便与需求图对照） | `.../support/StateMachineDiagram.java` |
| Spring 层 `DefaultFlowEngine implements FlowEngine<P,E>`：`fire(FireRequest)`（`:106`）、`doFire`（`:124-142`）、`commitTransition`（`:144-157`，CAS 写阶段 + 记流水 + 更新执行记录 + 提交后发布）、`drive`（`:222-251`，每步一个事务的自动推进）、`autoStep`（`:253-274`）、`recordFailure`（`:284`）、`locked`（`:329`） | `statemachine-spring-boot-starter/src/main/java/io/github/amwtke/statemachine/flow/DefaultFlowEngine.java` |
| 持久化与扩展点：`PhaseStore`（`load/loadForUpdate/compareAndSet`）、`FlowLock`、`TransitionJournal`、`FlowExecutionStore`、`FlowListener`、`FlowContext`（固定 `bizId/actor/comment/idempotencyKey/attributes`） | 同模块 `flow/*.java`、`flow/lock`、`flow/store` |

#### b. 槽位

业务开发者要写：

1. **阶段枚举** `enum XxxPhase implements PhaseEnum`、**事件枚举** `enum XxxEvent implements EventEnum`（无需写方法）。
2. **一个 `XxxStateMachine.build()` 静态方法**，用 builder 声明全部转移，其中三种 lambda 槽位：
   - `Guard<P,E,C>`：`ctx -> boolean`，应无副作用，要给原因就抛业务异常（`Guard.java:6-10` 注释）。
   - `Action<P,E,C>`：guard 通过后执行，可多个，抛异常即整次跳转失败、事务回滚（`Action.java:6-9`）。
   - `Activity<P,E,C>`：到达阶段后自动执行，每阶段至多一个，**必须幂等**，返回非 null 的 `ActivityResult.fire(事件)` 或 `waitForEvent()`（`Activity.java:7-16,20`）。
3. 业务上下文类型 C（core 里任意类；Spring 层固定为 `FlowContext`）。
4. Spring 层：每台状态机声明两个 Bean（`StateMachine` 与 `FlowEngine`），并提供 `PhaseStore`（通常 `JdbcPhaseStore.of(jdbc, table, idCol, statusCol, machine)`，`README.md:60-72`）。

最小真实示例（`example/order-core/src/main/java/io/github/amwtke/statemachine/example/order/core/OrderStateMachine.java:35-57`）：

```java
public static StateMachine<OrderPhase, OrderEvent, OrderCtx> build() {
    Guard<OrderPhase, OrderEvent, OrderCtx> validationGuard = Guard.on(OrderCtx::isValid);
    Action<OrderPhase, OrderEvent, OrderCtx> createdAction = ctx ->
            ctx.context().record("订单 " + ctx.context().orderNo() + " 已创建："
                    + ctx.from().code() + " → " + ctx.to().code());
    Activity<OrderPhase, OrderEvent, OrderCtx> auditActivity = Activity.fire(AUDIT);

    return StateMachineBuilder.<OrderPhase, OrderEvent, OrderCtx>create(CODE)
            .name("订单流程")
            .initState(INIT)
            .terminalState(APPROVED, REJECTED)
            .transition(INIT, CREATE, CREATED, validationGuard, createdAction)
            .transition(CREATED, AUDIT, AUDITING)
            .transition(AUDITING, PASS, APPROVED)
            .transition(AUDITING, REJECT, REJECTED)
            .activity(CREATED, auditActivity)
            .build();
}
```

更复杂的真实例子：`statemachine-sample-procurement/src/main/java/io/github/amwtke/statemachine/sample/procurement/ProcurementStateMachine.java:72-129`，含条件分支（`:90-96`）、并行会签自环（`:123-127`）、`transitionFrom(anyOf(...), REJECT, DRAFT, guard, clearSignOffs)`（`:119-120`）。

#### c. 映射表：业务文档（流程图）→ 代码

| 流程图元素 | 代码元素 |
|---|---|
| 流程图里的一个节点（状态 / 审批环节） | `XxxPhase` 枚举里一个常量 |
| 一条带标签的连线（事件名） | `XxxEvent` 一个常量 + builder 里一行 `.transition(from, EVENT, to)` |
| 开始圆 / 结束圆 | `.initState(P)` / `.terminalState(P...)` |
| 连线上的条件（「金额 ≥ 5 万」「理由必填」） | 该 `.transition(...)` 的 `Guard` 参数 |
| 跳转时要做的业务动作（记签字、清签字） | 该 `.transition(...)` 的 `Action` 参数（可多个，按序） |
| 菱形判断 / 按条件分流 | 一个普通阶段 + `.activity(阶段, ...)` 按业务数据 `fire` 不同事件；每个分支是一个事件 + 一条 transition（图上每事件仍唯一目标，`README.md:15,197`） |
| 自动经过的节点（无需人工） | `.autoFire(阶段, 事件)` 或 `Activity.fire(事件)` |
| 多个节点都能驳回到同一节点 | `.transitionFrom(anyOf(A,B,C), REJECT, DRAFT)`（`ProcurementStateMachine.java:119`） |
| 并行会签（三方都通过才继续） | 每方一个自环事件 + action 记签字 + activity 每次重检，齐了 `fire(会签通过)`（`README.md:198`）；扁平机，无真并行区 |
| 超时 / 催办 / 加签 | 未提供（`README.md:227`），建议用定时任务调 `run` |
| 需求文档里的流程图 | `StateMachineDiagram.mermaid(sm)` 导出，与原图对照（`README.md:55,159-191`） |
| 业务对象当前所处节点 | 业务表的一个状态列，经 `PhaseStore` 读写（`README.md:14,95`） |
| 审批动作的操作人、附言、幂等键 | `FlowContext.actor/comment/idempotencyKey` 与 `FireRequest`（`README.md:81,126`） |

#### d. 不变式与「唯一写法」规则

`build()` 一次性校验并列出所有问题（`StateMachineBuilder.java:186-238`，聚合报错 `:229-233`）：

| 规则 | 强制方式 / 位置 |
|---|---|
| 一个 (阶段,事件) 只能有一个目标；重复定义也报错 | 机器强制，建图期（`addTransition :240-258` 记入 `problems`） |
| 阶段码、事件码唯一 | 机器强制，建图期（`checkUniqueCodes :284-299`） |
| 必须设初始阶段；初始阶段不可设两次 | 机器强制（`:82-89,188-190`） |
| 终态不能有出边；声明了终态后其余无出边阶段报「漏画了边」 | 机器强制（`:195-210`） |
| 所有阶段从初始阶段可达 | 机器强制，可 `skipReachabilityCheck()` 关闭（`:220-226,175-179`） |
| `autoFire` 的事件必须有对应的边 | 机器强制（`:212-218`） |
| 每阶段只能一个 activity | 机器强制（`:143-145`） |
| activity 不得返回 null | 运行时检查（`DefaultStateMachine.java:193-196`，抛 `StateMachineException`） |
| 自动推进步数上限（防死循环） | 运行时强制（`maxAutoSteps`，默认 100；`runFrom :220-229`） |
| 阶段 / 事件类型实现 `PhaseEnum / EventEnum` | 机器强制（编译期泛型界 `P extends PhaseEnum, E extends EventEnum`） |
| 状态机不可变、线程安全 | 设计（`build()` 返回 `DefaultStateMachine`，构造期用 `unmodifiable*` 包装） |
| activity 要幂等、数据去库里查、不可回滚的副作用放 `FlowListener.afterTransition`、action 里不要再 `fire` 同一对象 | **仅约定**（README「写 guard / action / activity 时要注意」`:130-136`） |
| 业务主键 long、上下文固定 `FlowContext` | 类型强制（`PhaseStore` 的 `long bizId`，starter 的 `StateMachine<P,E,FlowContext>`） |
| Spring 层：CAS 失败整体回滚；幂等键唯一约束兜底 | 机器强制（`DefaultFlowEngine.java:144-157`，README `:121,126`） |

#### e. 上下文、错误、并发、事务

- **上下文**：core 中 C 原样传给 guard/action/activity（`README.md:44`）；`TransitionContext` 额外带 from/event/to。Spring 层 C 固定为 `FlowContext`，除 `attributes` Map 外不可变（`FlowContext.java`）；`attributes` 仅在同次 fire 内可用，activity 在恢复场景下拿不到请求，所以规定要查库（`README.md:132-133`）。
- **错误**：`NoTransitionException`、`TransitionRejectedException`（guard 返回 false）、`MaxStepsExceededException`、`StateMachineDefinitionException`（建图期）；Spring 层 `ConcurrentTransitionException`、`PhaseMismatchException`、`FlowLockTimeoutException`、`FlowNotFoundException`。
- **回滚**：单次 `fire` 全在一个事务里，任何一步失败，阶段不变、action 写的数据一并回滚（`README.md:99`）。自动推进每一步各占一个事务，失败后前面步骤已提交，流程停在出问题的阶段标为 `FAILED`（`drive/recordFailure`，`DefaultFlowEngine.java:222-312`），`resume` 从断点继续。外层已有事务则全部同成败并抛异常（`:223,245-248`）。**无跨步骤的补偿（saga）机制**。
- **重试**：`resume` / `resumeStuck(idleFor, limit)`；同一阶段连续失败超过 `max-resume-attempts`（默认 10）后不再自动重试（`README.md:111,143`）。
- **并发**：三层——`FlowLock`（默认 JVM 内）、`SELECT ... FOR UPDATE`、CAS 写回（`README.md:115-121`）。
- **幂等**：靠图本身（阶段变后同事件不再被接受）或 `idempotencyKey`（自环必须用）；`expectedPhase` 防过期页面（`README.md:123-128`）。
- **异步**：未提供；不可回滚的副作用走 `FlowListener.afterTransition`（提交后回调，监听器异常只记日志，`FlowListener.java`）。
- **监听**：core 有 `StateMachineListener`（`onTransition/onGuardRejected`，在 `DefaultStateMachine.fire` 中调用）。

---

### 3.3 pipeliner（数据流图）

#### a. 骨架

框架掌握的控制流：用户声明 `PipelineGraph`（pipeline + stream 边 + gate）→ `plan()` 把图沿「闸门」和「落表（dataset 物化依赖）」切成若干 run、排阶段、为 run 选 INLINE/LOCAL/CLUSTER 模式 → 提交 round → master 在 tick 里推进（选主、gate 评估、run 启动、journal 归并、完成检查、背压监测）→ worker 拉 split/chunk → runner → sink/下游通道 → Lua 原子提交。chunk 是唯一工作单位。

| 元素 | 位置 |
|---|---|
| 用户实现的接口（api 模块，20 个文件/447 行）：`SplitSource`（`enumerate/read/datasetName`）、`RowRunner`、`BatchRunner`、`Sink`（`write` 必须幂等）、`GateCondition`（`evaluate → OPEN/WAIT/REJECT`）、`Lifecycle`（`open/close`）、`ComponentFactory`、`Collector`（`emit(row)` / `emit(port,row)`）、`Row`、`RunContext/SinkContext/GateContext` | `pipeliner-api/src/main/java/io/github/amwtke/pipeliner/api/` |
| 图的声明模型：`PipelineGraph.builder(name)`（`.pipeline(id, p -> ...)`、`.edge(from,to)`、`.gate(id, GateDef, g -> ...)`、`.build()`） | `pipeliner-core/src/main/java/io/github/amwtke/pipeliner/core/graph/PipelineGraph.java:25-199`（builder `:51-119`，`PipelineBuilder :122-180`，`GateBuilder :183-198`） |
| 声明式 pipeline 描述 `PipelineSpec`；闸门工厂 `Gates.barrier/condition/external/externalCountOf/externalCount/manual/timerAt/delay` | `.../core/graph/PipelineSpec.java:15-62`；`.../core/graph/Gates.java:10-38` |
| YAML 等价入口 `GraphYaml.load(InputStream, ComponentResolver)` | `.../core/yaml/GraphYaml.java`；`docs/user-guide.md:145-198` |
| 规划器 `Planner.plan(g)`（`:46`），语义校验抛 `PlanException`（`:89-316`） | `.../core/plan/Planner.java`（509 行） |
| 引擎公共 API：`registerGraph`（立即 plan，fail fast）、`submit(graph, bizKey, params)`（按 bizKey 幂等）、`pause/resume/cancel/retryRun/rerunFrom/skipDeadLetters/signalGate/openGate/view/...` | `.../core/engine/PipelinerEngine.java:13-61` |
| **master 主循环** `MasterLoop.tick()`：选主续约（`renew`）→ `tickAll()`；LOCAL 模式由私有线程 `pg-master` 每 tickMillis 调，EXTERNAL 模式由外部调度器（如 xxl-job）调用 | `pipeliner-runtime/src/main/java/io/github/amwtke/pipeliner/runtime/master/MasterLoop.java:18-19,98-124` |
| master 子组件：`GateEvaluator`、`RunStarter`、`CompletionChecker`、`JournalDrainer`、`BackpressureMonitor`、`StalledChunkMonitor`、`RoundMaster` | `.../runtime/master/*.java` |
| **worker 主循环** `WorkerAgent.run()`：`while(!stopped){ tick(); sleep }`（`:82-95`）；CLUSTER 流 worker `ClusterPipelineWorker`（循环 `:104`，`commit` `:191`，Lua 原子提交 `plane.commit(req)` `:203`）；LOCAL/INLINE `LocalRunExecutor` | `.../runtime/worker/`、`.../runtime/local/` |
| Spring 自动配置 `PipelinerAutoConfiguration`（`@ConditionalOnMissingBean` 可替换 DataSource 注册表、ControlPlaneStore、DataPlane、Metrics 等） | `pipeliner-spring-boot-starter/src/main/java/io/github/amwtke/pipeliner/spring/PipelinerAutoConfiguration.java:35-71` |

#### b. 槽位

业务开发者要写：

1. **Runner 类**：`RowRunner.process(Row, Collector, RunContext)` 或 `BatchRunner.process(List<Row>, Collector, RunContext)`，不保留跨 chunk 状态；推荐「类型形式」`.batch(MyRunner.class)`，由 `ComponentFactory` 创建（`docs/user-guide.md:270-278`）。
2. **Source / Sink**：多数情况用内置 `JdbcSources.mysql/clickhouse(...)`、`JdbcSinks.mysql/clickhouse(...)`（`.table / .dataset / .hashSplit / .upsertKeys / .versionColumn`），调外部接口需自己实现 `Sink`（`README.md:363`）。`Sink.write` 必须对同一 chunk 幂等（`Sink.java` 注释）。
3. **Gate 条件**：用 `Gates.manual()/barrier()/external*()/timer*()`，或自写 `GateCondition`。
4. **一个 `@Bean PipelineGraph`**，用 builder 把以上连成图（`README.md:140-171`；真实文件 `pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/NetDemandGraphConfig.java`）。
5. 类型形式 runner 若读取别的 dataset，须提供 `public static Collection<String> readDatasets()`（不得实现 `ReadsDatasets` 接口），否则规划失败（`docs/user-guide.md:312-326`）。

最小真实示例（`pipeliner-example/src/main/java/io/github/amwtke/pipeliner/example/runner/AlgoSubmitRunner.java:10-15`）：

```java
public final class AlgoSubmitRunner implements BatchRunner {
    @Override
    public void process(List<Row> rows, Collector out, RunContext ctx) {
        for (Row r : rows) out.emit(r);
    }
}
```

图节选（`README.md:141-170`，已缩减）：

```java
@Bean
public PipelineGraph netDemandGraph(FakeAlgoSink algoSink) {
    return PipelineGraph.builder("net-demand")
        .pipeline("gd-fix", p -> p
            .source(JdbcSources.clickhouse("ch").table("pipeliner_demo.ex_algo_gd").dataset("algo_gd").useFinal()
                    .where("plan_version = :planVersion").hashSplit("group_id", 16).build())
            .batch(GdFixRunner.class).ports("big", "fine")
            .sink("fine", JdbcSinks.clickhouse("ch").table("pipeliner_demo.ex_fine_gd")
                    .versionColumn("pg_version").dataset("fine_gd").build())
            .mode(ExecMode.CLUSTER).parallelism(3).chunkKey("material_id"))
        .pipeline("big-net", p -> p
            .batch(BigNetRunner.class)
            .sink(JdbcSinks.mysql("mysql").table("ex_nd1_big")
                    .upsertKeys("plan_version", "material_id", "node", "month")
                    .versionColumn("pg_version").dataset("nd1_big").build())
            .chunkKey("material_id"))
        .edge("gd-fix.big", "big-net")
        .gate("algo-callback", Gates.externalCountOf("algo-submit"),
              g -> g.after("algo-submit").before("gd-fix").timeout(Duration.ofMinutes(10), TimeoutPolicy.FAIL))
        .gate("approve", Gates.manual(), g -> g.after("big-final", "fine-net").before("publish"))
        .build();
}
```

提交：`engine.submit("net-demand", "PLAN-2026-11", params)`，同一业务键重复提交返回已有 round（`README.md:189`）。

#### c. 映射表：业务文档（数据流图 / 计算模型）→ 代码

| 数据流图元素 | 代码元素 |
|---|---|
| 一整张数据流图 / 一个计算模型 | 一个 `@Bean PipelineGraph`（`PipelineGraph.builder(name)...build()`） |
| 一个处理阶段（框） | `.pipeline(id, p -> ...)` + 一个 `RowRunner` / `BatchRunner` 类（类型形式） |
| 数据来源（库表） | `.source(JdbcSources.xxx(...))` 或自定义 `SplitSource`；读的 dataset 用 `.dataset(name)` |
| 数据去处（落表 / 下游系统） | `.sink(JdbcSinks.xxx(...))`；外部系统用自定义 `Sink` |
| 框与框之间的实线箭头（流式传递） | `.edge("a", "b")`；框的多个输出口 `.ports("big","fine")` + `out.emit("big", row)`，`.edge("a.big","b")` |
| 一个框落表、下一个框重新读该表（需要全量数据） | 双方的 `datasetName()` 相同，规划器自动生成 `barrier:<dataset>` 闸门并切 run（`user-guide.md:35`；闸门表 `:372`） |
| 流程上的「等待点」：等上游落表 / 等校验通过 / 等外部回调 / 等人审批 / 等到点 | `.gate(id, Gates.barrier/condition/external*/manual/timer, g -> g.after(..).before(..).timeout(..))` |
| 超时处理（失败 / 兜底放行 / 告警继续等） | `TimeoutPolicy.FAIL / OPEN_WITH_FALLBACK / ALERT_AND_WAIT`；runner 里 `ctx.gateFallback(gateId)` |
| 一次业务计算（如某个计划版本） | 一个 round：`engine.submit(graph, bizKey, params)`，`bizKey` 唯一 |
| 业务参数（planVersion） | round `params`，runner 里 `ctx.param("planVersion")`、SQL 里 `:planVersion` |
| 按某业务键成组处理（同一料号不拆开） | `.chunkKey("material_id")` |
| 执行方式（单线程 / 单 pod / 多 pod） | `.mode(ExecMode.INLINE/LOCAL/CLUSTER)`、`.parallelism(n)`；未设则规划器按 `estimatedRows` 选 |
| 同一张图的文本版 | YAML：`pipelines[]/edges[]/gates[]`，组件按 bean 名或类名引用（`user-guide.md:145-198`） |

#### d. 不变式与「唯一写法」规则

| 规则 | 强制方式 / 位置 |
|---|---|
| pipeline id 唯一、非空、≤128、不含 `:`；端口名不含 `:` | 机器强制，`build()` 抛 `PipelinerException`（`PipelineGraph.java:85-95`） |
| 边引用的 pipeline 必须存在；闸门 id 唯一、≤128；after/before 引用必须存在 | 机器强制（`:97-116`） |
| graph 名 1..64 字符 | 机器强制（`:83-84`） |
| 一个 pipeline 只能一个 runner（row/batch，实例/类型互斥）；`runnerPerThread()` 必须配类型形式 | 机器强制，规划期 `PlanException`（`Planner.java:261-263`） |
| 有 source 的 pipeline 不能有入边；无 source 的必须有入边；不允许自环；一个端口至多一条 stream 边；stream 边不得成环 | 机器强制，规划期（`Planner.java:246-259,360`） |
| 闸门 `after`/`before` 不为空且不在同一 run；run 之间不得循环依赖 | 机器强制，规划期（`Planner.java:134,168,266-267`） |
| 类型形式 runner 若读别的 dataset，必须有静态 `readDatasets()` 且不得实现 `ReadsDatasets` | 机器强制，规划期（`Planner.java:293-316`） |
| `registerGraph` 立即 plan，失败即应用启动失败 | 机器强制（`PipelinerEngine.java:15`；`user-guide.md:484`） |
| Row 值类型必须是规范类型，其他类型抛 `IllegalArgumentException` | 机器强制（`RowValues.normalize`，`pipeliner-api/.../RowValues.java`） |
| 发往未声明的输出口抛异常 | 运行时强制（`user-guide.md:265`） |
| Runner 与 `enumerate` 必须确定性；source 的 `orderBy` 必须全序；runner 输出必须按 chunkKey 分组；sink key 唯一；ClickHouse 读要 `FINAL`；外部系统对批次号幂等；所有 pod 部署同一份图 | **仅约定**（`user-guide.md:487-497`「使用方必须遵守的约束」），框架无法验证 |
| 滚动发布期间不同 plan hash 的 round 只被一致 pod 推进 | 机器强制（`operations.md:89`） |
| 管理接口权限：ADMIN 才能变更，VIEWER 只读 | 机器强制（`operations.md:131-138`） |

#### e. 上下文、错误、并发等

- **数据传递**：`Row`（有序 Map，值被规范化，`RowValues`）→ `Chunk`（不可变，行 + headers）→ `Collector.emit(port,row)`。步骤间的唯一载体就是行流；跨 chunk 状态被明确禁止（`user-guide.md:35`）；跨 run 的数据只能经「落表 + 闸门」。运行信息通过 `RunContext`（roundId、runId、pipelineId、chunkId、params、`lookup(datasource, sql, named)`、`gateFallback`、`attempt`、`writeVersion`）、`SinkContext.batchId(chunk)`、`PipelineContext`（open 时）注入。
- **错误/重试**：chunk 抛异常则同一 chunk 重试，次数用完进死信（DEAD）；run 失败；`retryRun` 把死信放回通道，`skipDeadLetters` 标 SKIPPED 并给 round 打 `incomplete`，`rerunFrom` 重置 run 及下游并 attempt+1（`consistency.md:181-202`、`operations.md:91-99`）。
- **回滚/补偿**：没有对已写入外部系统的回滚；靠「至少一次投递 + 幂等写入」（带 `writeVersion = roundSeq*1000+attempt` 的版本化写，`consistency.md:24`、`SinkContext.java`）。`rerunFrom` 是重算而非反向补偿。
- **并发**：多 pod 在同一消费组竞争拉取；runner 实例形式须线程安全，类型形式可 `runnerPerThread()`；master 选主 + 任期号（epoch）fencing 防僵尸（`README.md:287`）。
- **异步/外部回调**：`external` 闸门 + `engine.signalGate(round, gate, signalKey, payload)`，过期 attempt 的回调被拒绝（`PipelinerEngine.java:30-34`）。
- **背压**：逐跳——下游通道到高水位则上游提交被拒；另有全局 Redis 内存限流（`BackpressureMonitor.java:64-75`；`docs/backpressure.md`）。
- **事务**：无通用事务；唯一的原子点是 Lua 脚本「确认输入 + 写出 + 记事件」（`README.md:283`）。
- **对象生命周期**：`Lifecycle.open/close`、`ComponentFactory.create/destroy`，按 (round, pipeline, attempt) 在 pod 上按需创建与释放（`user-guide.md:282-308`）。
- **权限**：管理 API 的 ADMIN/VIEWER token 与审计日志（`operations.md:131-138`）。业务槽位内部没有权限钩子。

---

## 4. 面向 AI coding agent 的 harness 痕迹

| 仓库 | 发现 | 判断 |
|---|---|---|
| MyLuncher | `AGENTS.md`（16 行）：仓库结构、构建命令、编码风格（Java 17、四空格、PascalCase、Lombok 使用准则）、测试指南（JUnit 5、`*Test`、镜像包路径）、提交与 PR 规范（`:3-16`）。另有 `.github/modernize/java-upgrade/20260818014004/`（`plan.md`、`progress.md`、`hooks/scripts/recordToolUse.sh`、`logs`）——看内容是 Java 升级工具生成的计划和工具调用记录，不是作者写的 harness | `AGENTS.md` 是**通用工程规范**，没有任何关于「如何写一个新 processor / 如何映射业务文档」的约束；无 `CLAUDE.md`、`.cursor*`、`.claude/` |
| statemachine | `.claude/settings.json`：仅 Entire CLI 的 hooks（SessionStart/Stop/PreToolUse/PostToolUse 等，用于会话检查点记录）；`.entire/`（settings、metadata、logs）。提交信息 `接入 Entire：启用 Claude Code 会话检查点` | 是**会话录制**而非写码约束。无 `CLAUDE.md`、`AGENTS.md`、skills、prompts |
| pipeliner | 无 `CLAUDE.md`、`AGENTS.md`、`.claude/`、`.cursor*`。`docs/` 有 11 个 md（共 3388 行），面向人类 | 未找到 AI 约束文件 |

三个仓库**都没有**用文档/提示词去约束大模型「只有唯一写法」。它们的唯一性约束都来自代码本身：类型签名（泛型界、枚举接口）、建图期校验（statemachine `build()`、pipeliner `build()` + `plan()`）、marker 接口 + 自动发现（MyLuncher）。我对三个仓库的 md/json/yml 做过 AI 相关关键词检索（claude/agent/LLM/cursor/prompt 等），除上述文件外没有「给 AI 看」的内容。接近 harness 思路的设计元素只有两处：statemachine 的 `StateMachineDiagram` 导出图用于与需求图对照（`README.md:55`），以及 `ProcurementStateMachine.java:40-45` 的 Javadoc 里用 ASCII 画出流程图，便于人和 AI 核对。

---

## 5. 局限与空白

### 5.1 各形状自己声明的局限

- MyLuncher：未声明任何局限（README 无该节）。
- statemachine（`README.md:222-228`）：默认锁仅 JVM 内；MySQL/PostgreSQL 脚本未在真实库验证；业务主键仅 long；无超时催办、委托、加签；扁平状态机，无子状态机和真正的并行区域。
- pipeliner（`README.md:352-374`、`operations.md:365-372`）：仅单机 Redis；LOCAL/INLINE run 只在一个 pod；一个 split 整个读入内存；内置 source/sink 只有 MySQL 与 ClickHouse；不适合无界实时流、流与流 join、窗口、乱序；只保证至少一次 + 幂等；Redis 数据面丢失不自动恢复。

### 5.2 我观察到的空白

| 空白 | MyLuncher | statemachine | pipeliner |
|---|---|---|---|
| 回滚/补偿 | 无 | 单步事务回滚有；跨步骤补偿（saga）无 | 无补偿，只有「幂等重写 / 重跑」 |
| 规则表/决策表 | 无（阈值在 `PasswordPolicy` 类里以常量形式出现，`PasswordLengthProcessor.java:20` 引用 `MIN_LENGTH/MAX_LENGTH`） | 无（阈值是 `ProcurementStateMachine.java:63-67` 的常量） | 无 |
| 多实现注册（同槽位多个可选实现，按条件选一个） | 仅「同接口全部实现按序执行」，无「按 key 选一个」 | `StateMachineRegistry` 按 code 选机器，不是策略选择 | `ComponentFactory` / bean 名解析，无策略选择 |
| 对象生命周期 | 无（processor 无参构造、反射实例化一次后复用；pipeline 静态单例） | 无（状态机不可变单例；Spring Bean） | 有 `Lifecycle` + `ComponentFactory` + 按需创建释放，是三者中唯一显式处理者 |
| 背压/限流 | 无 | 无（`maxAutoSteps` 只防死循环） | 有，三层 |
| 权限钩子 | 无 | 无；操作人仅作记录（`FlowContext.actor`），「只允许系统发的事件靠业务条件 guard」是约定（`README.md:136`） | 管理 API 有 token 角色，业务槽位无权限钩子 |
| 注册表/装配 | 反射扫描包（无注册表） | `StateMachineRegistry`（编码唯一） | `GraphRegistry`、`ComponentResolver`（YAML） |
| 事务边界 | 无 | 有，且设计得最完整 | 无通用事务，只有 Lua 原子提交 |
| 异步 | `runAsync(Executor)`；队列批消费基类 | 无（提交后监听器除外） | 全异步分布式 |
| 启动期校验强度 | 弱（仅集合非空、反射构造检查，且在首次使用时） | 强（建图期聚合报告） | 强（`build()` 结构 + `plan()` 语义） |
| 机器可核对的「业务文档映射」 | 无（靠 IDE 引用跳转，`README.md:81-83`） | 有（Mermaid/PlantUML 导出） | 有（`plan()` 文本计划 + 管理界面拓扑图） |
| 本调研未覆盖点 | 未追查 `TOTAL_PROCESS_COUNT` 的使用方；未读 `PasswordPolicy` 全文 | 未读 starter 自动配置细节与 JDBC 流水 SQL | 未读 Lua 脚本与 store 实现细节；504 个测试的说法未验证 |

---

## 6. 横向总结

### 6.1 三个形状共同的元结构

（A=MyLuncher，B=statemachine，C=pipeliner）

1. **Context 对象**：A 的 `ProcessorContext`；B 的泛型 C（Spring 层 `FlowContext`）；C 的 `RunContext/SinkContext/GateContext/PipelineContext`。业务代码只通过 Context 触达框架与外界。
2. **声明式定义 + 一个引擎**：A 的 `ProcessorPipeline.builder()/forProcessorType`；B 的 `StateMachineBuilder` 与 `DefaultStateMachine`；C 的 `PipelineGraph.builder` 与 Planner/Master。流程是「声明（builder 或注解）→ 校验 → 不可变对象 → 引擎驱动」。
3. **框架持有控制流，业务只写「槽位函数」**：A 的 `process(ctx)`；B 的 Guard/Action/Activity lambda；C 的 `Runner.process`、`Sink.write`、`GateCondition.evaluate`。槽位签名基本都是「一个方法 + 一个 ctx」。
4. **枚举/常量/ID 作为业务词汇的锚点**：A 的 `PROCESS_*` 常量 + `@SortOrder`；B 的 Phase/Event 枚举；C 的 pipeline id、port、gate id、dataset 名字符串。业务文档里的名字在代码里有且只有一个落点。
5. **建图/建链期聚合校验**：B 的 `build()` 一次报告所有问题；C 的 `build()` + `plan()`；A 较弱。
6. **可替换的基础设施扩展点**：B 的 `PhaseStore/FlowLock/TransitionJournal/FlowExecutionStore`；C 的 `ControlPlaneStore/DataPlane/ComponentFactory/DataSourceRegistry`，starter 里用 `@ConditionalOnMissingBean` 允许替换（C 已核实，`PipelinerAutoConfiguration.java:35-71`；B 的 README 写明每个自动配置 Bean 都可被同类型 Bean 替换，`:153`）。A 的提交「去除 Spring 装配绑定」说明作者倾向把核心与 Spring 解耦，B 的 core/starter 分层同理。
7. **图的可视化输出**：B 的 Mermaid/PlantUML；C 的 plan 文本与 UI 拓扑图。
8. **幂等与「重复执行安全」作为一等约束**：B 的 activity 必须幂等、幂等键；C 的 sink 必须幂等、确定性的 chunk id、版本化写。A 无。
9. **两层结构：形状层 + 运行时层**：B 的 core（形状）/ starter（运行时保障）；C 的 api+core（形状）/ runtime+store+dataplane（运行时）。A 只有形状层。
10. **示例即规范**：每个仓库都带一个把「真实业务」翻译成形状的完整示例（A 的 password；B 的 procurement 与 order；C 的 net-demand），README 的主体就是这个翻译。

### 6.2 统一规格卡栏目（由三个仓库归纳）

1. **名称与一句话**：解决哪类业务结构（顺序多步骤 / 审批流转 / 数据流）。
2. **业务文档输入形态**：BA 会给什么图/表（步骤清单、流程图、数据流图）。
3. **业务文档元素 → 代码元素映射表**（本报告 3c 的格式；一行一个元素，说明「一个元素对应几个类/行」）。
4. **骨架（框架持有的控制流）**：主循环位置、调度顺序、终止条件。
5. **槽位清单**：每槽位的接口签名、输入 Context、返回约定、副作用与幂等约束，加最小示例。
6. **词汇锚点**：业务名字在代码里落在哪（枚举 / 常量 / 类名 / 字符串 id）及命名规则。
7. **Context 与数据流**：什么数据在步骤间传，谁拥有，是否可变，跨边界怎么传。
8. **不变式与强制手段表**：每条规则标注「编译期 / 启动期 / 运行时 / 仅约定」。
9. **错误、重试、回滚/补偿、事务、并发、异步、背压、生命周期、权限**：逐项标「有 / 无 / 约定」，有则指向实现。
10. **可观测与对照**：图导出、计划输出、日志中的步骤名，用于与业务文档对账。
11. **参考示例**：一个完整业务翻译示例的位置。
12. **已知局限与适用/不适用边界**。
13. **AI harness 层**（三个仓库均缺失，需新增）：给 agent 的指令文件、禁止写法清单、生成后自检命令。

### 6.3 技术栈与代码风格

- **语言与构建**：三个全是 Java + Maven。目标版本不一：MyLuncher 25，statemachine 8（兼容 Boot 2.7 与 3.5），pipeliner 8 字节码（JDK 21 构建）。内核形状若沿用作者风格，应翻译成 Java（Maven 多模块，core 与 Spring starter 分层）。
- **框架**：Spring Boot 仅作接入层（starter + 自动配置），核心无 Spring；持久化用 `JdbcTemplate`（statemachine）、原生 JDBC / Redis Lua（pipeliner）；MyLuncher 用 JUnit 5，另两个的测试框架未逐个确认。
- **API 风格**：
  - fluent builder + 泛型（`StateMachineBuilder.<P,E,C>create(...)`、`PipelineGraph.builder(...)`），`build()` 后返回不可变对象。
  - 槽位：statemachine 用函数式接口 + lambda；MyLuncher 与 pipeliner 用接口 + 类。
  - 枚举实现 marker 接口承载业务词汇（statemachine）。
  - 注解极少：仅 `@SortOrder`（MyLuncher）；Lombok 偏克制（MyLuncher 是 `provided` 范围，statemachine 完全不用，pipeliner 用于 `PipelineSpec` 等）。
  - 自定义异常，层次清晰（statemachine `exception/` 包；pipeliner `PipelinerException/PlanException`）。
- **语言与文档**：README 与注释以中文为主；pipeliner 的 api 接口 Javadoc 为英文；提交信息中英混用（`MyLuncher/AGENTS.md:16` 明确这样做）。
- **代码组织**：`io.github.amwtke.<project>`（statemachine、pipeliner）；MyLuncher 用顶层包 `runtime.processor.*`（无域名前缀）。示例作为独立 module 或 `src/main/java/example/...`。
- **作者倾向**（用于判断内核形状要写成什么样）：偏爱「建图期失败而不是运行期失败」、「一个业务元素一个类/一行声明」、「把不可回滚的副作用放到提交后」、「约定写在 README 的『注意事项』里」；不偏爱注解驱动或代码生成。
