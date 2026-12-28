# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v6.1.1 @ 20bdbb8cbccf`。

共 5 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **退出码按严重度合并（ExitStatus.and）** `Z01-07` | 监听器、分块贡献、子流程、各分区各给一个退出结论，合成一个给流程跳转用。 | 问题是「几方各给一个结论，合成哪一个」。X13/S25 合的是长期挂着的资源上限，提的人撤了要重算，这里两两合并完就结束；X12/S22 是固定几种裁决、由主流程据此放行或拒绝，这里是开放的字符串码，按前缀排档，不放行也不拒绝（监听链本身归监听器那条）；X03/S23 是条件到动作的规则行，这里的档位写死在 if 里、不是数据；X08 管状态怎么走，这里不限制走法。X01、X02、X04 至 X07、X09 至 X11、X14 至 X17 的问题与合并结论无关。 | `ExitStatus.java:151`、`ExitStatus.java:189`、`CompositeStepExecutionListener.java:55` |
| **XML 作业/步骤声明的启动期校验（解析器 + StepParserStepFactoryBean.validateFaultTolerantSettings）** `Z02-02` | 在建出对象之前拦住自相矛盾或缺项的声明：几选一、必填、两项必须成对出现；abstract 或带 parent 的半成品声明豁免必填。 | StepParserStepFactoryBean.java:519-528 是三次 validateDependency 加一个 if，542-553 校验的是两个属性之间的成对关系；没有字段行，也没有解释行的引擎。S28 卡第 1 节明说跨字段约束不塞进字段行，S23 的运行时按序求值也对不上。解析器里的几选一是一次性 if。 | `StepParserStepFactoryBean.java:519`、`StepParserStepFactoryBean.java:542`、`ChunkElementParser.java:108` |
| **多线程步骤的提交互斥（TaskletStep 的单名额信号量）** `Z06-06` | 多个线程同时做同一步时，执行记录和上下文的更新一次只许一个线程做，直到事务结束。 | TaskletStep.java:259、430、385 是一名额信号量，只为让多线程下执行记录和上下文的更新互斥到事务结束，业务代码在闸外。S48 卡第 1 节明说「进程内两个线程互斥改一份数据的普通锁不用套这张卡」；也没有「满了怎么办」。createSemaphore 只是可覆盖的工厂。 | `TaskletStep.java:304`、`TaskletStep.java:430`、`TaskletStep.java:385` |
| **按名字查步骤（StepLocator / ListableStepLocator / StepHolder）** `Z06-08` | 停止、装载配置、远程分区工作端要凭步骤名拿到步骤对象，嵌套的作业和流程也要能往里找。 | StepLocator 是“按步骤名要步骤对象”的查询接口：SimpleJob、FlowJob 在自己的组合结构里递归找实例，远程分区工作端的缺省实现到 Bean 工厂里按名取。没有登记多家实现、按钥匙挑一家做事，X01 的问题对不上；工作端调用它的那段流程记在远程分区那条。 | `StepLocator.java:18`、`ListableStepLocator.java:18`、`StepHolder.java:16` |
| **状态键按部件名加前缀（ItemStreamSupport / ExecutionContextUserSupport）** `Z09-06` | 多个部件共用一份持久化状态，键不能互相覆盖。 | 问题是「几个部件共用一份持久化状态，键怎样不撞」。X02 管部件怎么收集和按序拉起、S17 是每租户一份实例，这里不分实例只分键名；X01/S02 查重的是分发钥匙，这里的名字不用来选谁；X14 查调用场合；X15/S53 管停了以后从记下的位置接着做，键前缀只是它读写位点的前提（见 Z07-02），单独拿出来没有恢复流程。其余构形的问题不涉及键的命名空间。 | `ExecutionContextUserSupport.java:53`、`ExecutionContextUserSupport.java:54`、`ItemStreamSupport.java:55` |

## 完整位置

- `Z01-07` 退出码按严重度合并（ExitStatus.and）
  - `spring-batch-core/src/main/java/org/springframework/batch/core/ExitStatus.java:151` `and`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/ExitStatus.java:189` `severity`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/listener/CompositeStepExecutionListener.java:55` `and`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/StepExecution.java:321` `and`

- `Z02-02` XML 作业/步骤声明的启动期校验（解析器 + StepParserStepFactoryBean.validateFaultTolerantSettings）
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/StepParserStepFactoryBean.java:519` `validateFaultTolerantSettings`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/StepParserStepFactoryBean.java:542` `validateDependency`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/ChunkElementParser.java:108` `propertyValues.contains`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/TaskletParser.java:159` `must have exactly`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/AbstractListenerParser.java:87` `verifyListenerAttributesAndSubelements`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/configuration/xml/CoreNamespaceUtils.java:192` `isUnderspecified`

- `Z06-06` 多线程步骤的提交互斥（TaskletStep 的单名额信号量）
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/tasklet/TaskletStep.java:304` `createSemaphore`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/tasklet/TaskletStep.java:430` `acquire`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/tasklet/TaskletStep.java:385` `release`

- `Z06-08` 按名字查步骤（StepLocator / ListableStepLocator / StepHolder）
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/StepLocator.java:18` `getStep`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/ListableStepLocator.java:18` `getStepNames`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/step/StepHolder.java:16` `getStep`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/SimpleJobOperator.java:350` `StepLocator`
  - `spring-batch-core/src/main/java/org/springframework/batch/core/job/SimpleJob.java:97` `getStep`

- `Z09-06` 状态键按部件名加前缀（ItemStreamSupport / ExecutionContextUserSupport）
  - `spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/util/ExecutionContextUserSupport.java:53` `hasText`
  - `spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/util/ExecutionContextUserSupport.java:54` `suffix`
  - `spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/ItemStreamSupport.java:55` `defaultName`
  - `spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/CompositeItemStream.java:86` `warn`
