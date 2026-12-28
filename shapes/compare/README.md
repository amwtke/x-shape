# 和业界软件、设计模式的对照

构形是从 Linux 内核里提炼的，但它们不是内核独有的。这个目录把 17 个构形放到常见的业务支撑软件和 23 个设计模式里去对，看哪些能直接对上。

- [23 个设计模式与构形的对照](design-patterns.md)
- [Linux 与业界：这些做法是从哪儿来的](linux-and-industry.md)
- 各软件一页，逐行给出处：[Spring](spring.md)、[Spring Boot](spring-boot.md)、[Redis](redis.md)、[Kafka](kafka.md)、[MySQL](mysql.md)、[Node.js 生态](nodejs.md)、[Python 生态](python.md)、[Spark](spark.md)、[Elasticsearch](elasticsearch.md)

## 总览

格子里的数字是这个软件里核对过的对应物有几处，空着表示没有找到明显的对应物。具体是什么，点软件名看，或者看各个构形的页面里「你早就见过它」一节。

| 构形 | [Spring](spring.md) | [Spring Boot](spring-boot.md) | [Redis](redis.md) | [Kafka](kafka.md) | [MySQL](mysql.md) | [Node.js](nodejs.md) | [Python](python.md) | [Spark](spark.md) | [Elasticsearch](elasticsearch.md) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| [X01 插件](../X01-plugin.md) | 6 | 3 | 4 | 3 | 5 | 3 | 7 | 5 | 3 |
| [X02 自注册与装配](../X02-self-registration.md) | 4 | 5 | 1 | 1 | 2 | 1 | 4 | 2 | 2 |
| [X03 表驱动](../X03-table-driven.md) | 8 | 7 | 6 | 7 | 8 | 7 | 9 | 5 | 7 |
| [X04 对接](../X04-integration.md) | 3 | 3 | 3 | 3 | 3 | 5 | 4 | 3 | 4 |
| [X05 步骤链与撤销](../X05-steps-and-undo.md) | 5 | 2 | 1 | 2 | 4 | 5 | 5 | 3 | 3 |
| [X06 先验后提交](../X06-prepare-then-commit.md) | 2 |  | 3 | 2 | 4 | 3 | 4 | 2 | 2 |
| [X07 重试与升级](../X07-retry-and-escalate.md) | 10 | 5 | 5 | 6 | 6 | 7 | 5 | 5 | 7 |
| [X08 状态机](../X08-state-machine.md) | 5 | 1 | 2 | 5 | 3 | 7 | 7 | 3 | 4 |
| [X09 数据流图](../X09-dataflow-graph.md) | 3 |  |  | 1 | 2 | 1 | 2 | 1 | 1 |
| [X10 发布与下线](../X10-publish-and-retire.md) | 3 | 3 | 5 | 4 | 5 | 6 | 7 | 4 | 5 |
| [X11 异步与延后](../X11-async-and-deferred.md) | 3 | 1 | 4 | 6 | 4 | 7 | 8 | 7 | 8 |
| [X12 钩子](../X12-hooks.md) | 8 | 3 | 3 | 6 | 7 | 9 | 10 | 4 | 6 |
| [X13 限额与流控](../X13-limits-and-backpressure.md) | 10 | 6 | 8 | 11 | 13 | 8 | 9 | 10 | 10 |
| [X14 上下文契约](../X14-context-contract.md) | 3 |  | 3 | 1 | 3 | 3 | 4 | 2 | 2 |
| [X15 恢复与对账](../X15-recovery-and-reconcile.md) | 2 | 1 | 4 | 5 | 4 | 2 | 3 | 2 | 4 |
| [X16 期限与心跳](../X16-deadlines-and-heartbeats.md) | 3 | 1 | 5 | 6 | 3 | 2 | 3 | 3 | 4 |
| [X17 缓存与失效](../X17-cache-and-invalidation.md) | 4 | 1 | 2 | 2 | 2 | 1 | 4 | 4 | 1 |
| 合计 | 82 | 42 | 59 | 71 | 78 | 77 | 95 | 65 | 73 |

对照表由 `tools/build_shapes.py` 从各软件页里的表汇总，本页不要手改。
