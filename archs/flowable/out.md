# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `flowable-8.0.0 @ 0779d68e5a33`。

共 23 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|
| **模型图上的汇合** | 要等的几份是提交时切出来的名单，还是由静态图决定（入线数、可达性、同父剩余分支）？后者归这一种。 | `Z08-03`、`Z07-06`、`Z06-08` |

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **查询的 or() / endOr() 条件分组** `Z05-02` | 链式查询默认条件之间是“并且”，需要把几个条件改成“或者”时用 or() 开一组、endOr() 收组。 |  | `ExecutionQueryImpl.java:983`、`ExecutionQueryImpl.java:996`、`ExecutionQueryImpl.java:145` |
| **终止结束事件 TerminateEndEventActivityBehavior（按范围强制结束）** `Z08-07` | 走到终止结束事件时，把一个范围内还在跑的分支、子实例全部强制结束。 |  | `TerminateEndEventActivityBehavior.java:61`、`TerminateEndEventActivityBehavior.java:70`、`TerminateEndEventActivityBehavior.java:209` |
| **节点跳过表达式与开启闸（SkipExpressionUtil）** `Z09-06` | 个别节点可按条件跳过，而且必须显式开启才生效。 | SkipExpressionUtil.java:30-101 是单个节点上的一个条件表达式加一道开启闸，没有按键查的表、没有一批同类行，也不是在几层里取同一项设置；覆盖跳过表达式那部分已归 Z04-02。 | `SkipExpressionUtil.java:30`、`SkipExpressionUtil.java:78`、`SkipExpressionUtil.java:74` |
| **Web 服务调用的数据结构与数据关联（StructureDefinition、AbstractDataAssociation）** `Z09-10` | 流程变量和外部消息的参数表之间靠一套中间结构对接。 | 只对接 Web 服务一种外部协议：WebServiceActivityBehavior.java:134-147 固定填消息、发送、装回，没有多种来源各写翻译器；关联由 305-331 行的 if 选四个内部类，使用者插不进去。S07 规格卡写明只有一种来源或去向不适用，问题对不上，各家服务的字段差别只是声明出来的数据结构。 | `StructureInstance.java:27`、`FieldBaseStructureInstance.java:95`、`AbstractDataAssociation.java:45` |
| **流程定义按版本追加，旧版本保留（版本号与定义 ID 的分配）** `Z10-06` | 改流程时已经在跑的实例不能被换掉定义，新发起的要用新版本。 | BpmnDeployer.java:212 只是版本号取上一版加一，插入新行、旧行不动；看得见看不见靠部署事务提交。没有暗处建好再发布的专门步骤，也没有摘入口、等用完、释放，S15 的固定流程和扩展点都对不上。 | `BpmnDeployer.java:212`、`BpmnDeployer.java:328`、`BpmnDeploymentHelper.java:106` |
| **按号段发 ID（DbIdGenerator）** `Z11-11` | 每插一行都要主键，一次从库里领一段号放内存里发，减少访问库的次数。 |  | `DbIdGenerator.java:37`、`DbIdGenerator.java:44`、`ProcessEngineConfigurationImpl.java:2145` |
| **运行中给多实例活动加减分支，同步改汇合计数（AddMultiInstanceExecutionCmd、DeleteMultiInstanceExecutionCmd）** `Z12-11` | 会签进行中临时加人、减人，汇合条件不能因此算错。 |  | `AddMultiInstanceExecutionCmd.java:73`、`AddMultiInstanceExecutionCmd.java:84`、`DeleteMultiInstanceExecutionCmd.java:86` |
| **单个执行的关联数据固定次序清理（deleteRelatedDataForExecution）** `Z15-02` | 一个执行结束时，它名下的身份链接、实体链接、变量、用户任务、各类作业、事件订阅、活动实例、子案例都要一起清掉。 | ExecutionEntityManagerImpl.java:831 起按写死次序清八类关联数据，没有回调、抽象方法或清单给别人填步骤；只有「挂新数据要自己加一步」的约定。是清理级联，不是步骤链。 | `ExecutionEntityManagerImpl.java:847`、`ExecutionEntityManagerImpl.java:851`、`ExecutionEntityManagerImpl.java:854` |
| **执行行上的关联实体计数（CountingExecutionEntity）** `Z15-07` | 在执行行上记着名下任务、作业、变量、订阅各有几个，删除时为零就不用查那张表。 |  | `CountingExecutionEntity.java:22`、`ExecutionEntityManagerImpl.java:248`、`ExecutionEntityManagerImpl.java:933` |
| **活动实例记录按执行加节点去重（ActivityInstanceEntityManagerImpl）** `Z15-08` | 同一执行走到同一节点，开始和结束可能被多处记录；要保证只有一条未结束的运行期记录，并和历史表同步写。 | ActivityInstanceEntityManagerImpl.java:253-280、319-346 是一个事务内先查会话缓存和库、没有未结束记录才建；来重复调用的是引擎自己的节点代码，不是对方照约定重发，没有身份键占位、结果回话或处置表，S54 第 1 节的判别问句答不上。它解决的是运行期记录与历史记录的同步写，17 个构形都对不上。 | `ActivityInstanceEntityManagerImpl.java:256`、`ActivityInstanceEntityManagerImpl.java:271`、`ActivityInstanceEntityManagerImpl.java:297` |
| **删除部署的级联撤除（removeDeployment / deleteDeployment）** `Z15-12` | 删一个部署要连带撤掉它产生的一切，并让上一版定义的启动订阅和定时器重新生效。 | DeploymentEntityManagerImpl.java:52 起是写死的级联删除；里面可换的两处已各有条目（部署器 undeploy 归 Z21-05，逐定义清理归 Z17-04），剩下的固定清理没有步骤可填。和 Z15-02、Z20-11 同样处理。 | `DeploymentEntityManagerImpl.java:58`、`DeploymentEntityManagerImpl.java:64`、`DeploymentEntityManagerImpl.java:69` |
| **大字段放字节表、随主记录级联删除（ByteArrayRef 的使用方）** `Z16-04` | 模型编辑器源文件、节点级配置 JSON、历史变量的二进制值放在单独的字节表里，主记录只存编号；删主记录时要一起删掉字节。 |  | `ModelEntityManagerImpl.java:68`、`ModelEntityManagerImpl.java:60`、`HistoricDetailEntityManagerImpl.java:97` |
| **换模型时执行与挂件原地保留还是重建（migrateExecutionEntity）** `Z18-02` | 迁移到新定义时，能原样沿用的执行、任务、作业、边界事件订阅就改引用留下，不能沿用的才删掉重建，免得丢掉已经在等的东西。 |  | `ProcessInstanceMigrationManagerImpl.java:513`、`AbstractDynamicStateManager.java:1153`、`AbstractDynamicStateManager.java:1256` |
| **查询条件落库再还原（populateQueryNode 与 populateQuery）** `Z18-10` | 批量作业在别的时间别的机器上跑，提交时把查询对象写成 JSON，执行时照着重建查询。 |  | `DeleteHistoricProcessInstancesUsingBatchesCmd.java:176`、`BatchDeleteProcessConfig.java:141`、`BatchDeleteProcessConfig.java:318` |
| **历史流程实例级联删除 DefaultHistoryManager** `Z19-07` | 删一个历史实例要把它的明细、变量、活动、任务、身份关联、实体关联、评论和子实例一起删掉。 |  | `DefaultHistoryManager.java:136`、`DefaultHistoryManager.java:160`、`DefaultHistoryManager.java:197` |
| **任务的级联删除 TaskHelper.internalDeleteTask** `Z20-11` | 删任务时把子任务、身份链接、变量、大字段和历史一起清干净。 | TaskHelper.java:433 起按写死次序删子任务、身份链接、变量、历史，方法里唯一能填代码的是 445 行的 delete 监听器，只有一个钩子。和 Z15-02、Z15-12 同属清理级联。 | `TaskHelper.java:436`、`TaskHelper.java:481`、`TaskHelper.java:572` |
| **实体层级链接的传递登记 EntityLinkUtil** `Z20-16` | 让根流程能直接查到所有层级的下级任务和子实例，不用逐层递归。 |  | `EntityLinkUtil.java:42`、`EntityLinkUtil.java:63`、`TaskHelper.java:339` |
| **脏检查：装载时留快照，刷新时比对出要更新的对象（getPersistentState）** `Z23-02` | 业务只改对象的字段，不用自己调更新；框架在刷新时找出哪些变了。 |  | `DbSqlSession.java:412`、`CachedEntity.java:61`、`Entity.java:43` |
| **库里结果叠加未落库改动（CachedEntityMatcher）** `Z23-05` | 写操作延后落库，条件查询会漏掉本命令新增的行、带出已删的行；用匹配器在内存里重算一遍条件。 |  | `AbstractDataManager.java:159`、`AbstractDataManager.java:181`、`AbstractDataManager.java:211` |
| **查询对象即命令（AbstractQuery / AbstractNativeQuery）** `Z23-10` | 链式拼条件，终结方法一调就自己作为命令执行，事务和会话由命令执行器管。 |  | `AbstractQuery.java:166`、`AbstractQuery.java:184`、`AbstractQuery.java:99` |
| **按数据库产品名认数据库类型（DbUtil 映射表）** `Z25-13` | 启动时从连接元数据认出用哪种数据库方言。 | DbUtil.java:109-111 只是数据库产品名到类型名字符串的一张映射，启动时查一次；没有实现者登记，也不按它分派到某个实现，是单个查找。 | `DbUtil.java:109`、`DbUtil.java:45`、`DbUtil.java:111` |
| **按执行批量删作业时补做单删善后（JobServiceImpl.deleteJobsByExecutionId 等）** `Z26-08` | 批量删表行会跳过单条删除自带的记账、大字段清理和取消事件，要先逐条补上。 |  | `JobServiceImpl.java:215`、`JobServiceImpl.java:229`、`TimerJobServiceImpl.java:96` |
| **按作业类别分工（enabledJobCategories）** `Z27-21` | 让某些节点只执行某些类别的作业。 | enabledJobCategories 是取作业查询的过滤条件（AcquireJobsCmd.java:51 等），各节点自己拉取；没有按键登记的实现，也没有分派和无人认领处理。 | `DefaultJobManager.java:118`、`FindExpiredJobsCmd.java:43`、`AcquireJobsCmd.java:51` |

## 完整位置

- `Z05-02` 查询的 or() / endOr() 条件分组
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/ExecutionQueryImpl.java:983` `inOrStatement`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/ExecutionQueryImpl.java:996` `FlowableException`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/ExecutionQueryImpl.java:145` `inOrStatement`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/ProcessInstanceQueryImpl.java:816` `orQueryObjects`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/HistoricProcessInstanceQueryImpl.java:1095` `orQueryObjects`

- `Z08-07` 终止结束事件 TerminateEndEventActivityBehavior（按范围强制结束）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/TerminateEndEventActivityBehavior.java:61` `execute`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/TerminateEndEventActivityBehavior.java:70` `terminateAll`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/TerminateEndEventActivityBehavior.java:209` `deleteExecutionEntities`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/TerminateEndEventActivityBehavior.java:221` `deleteChildExecutions`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/TerminateEndEventActivityBehavior.java:229` `executeExecutionListeners`

- `Z09-06` 节点跳过表达式与开启闸（SkipExpressionUtil）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/SkipExpressionUtil.java:30` `isSkipExpressionEnabled`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/SkipExpressionUtil.java:78` `shouldSkipFlowElement`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/SkipExpressionUtil.java:74` `throw`

- `Z09-10` Web 服务调用的数据结构与数据关联（StructureDefinition、AbstractDataAssociation）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/data/StructureInstance.java:27` `toArray`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/data/FieldBaseStructureInstance.java:95` `loadFrom`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/data/AbstractDataAssociation.java:45` `evaluate`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/data/TransformationDataOutputAssociation.java:61` `convertValue`

- `Z10-06` 流程定义按版本追加，旧版本保留（版本号与定义 ID 的分配）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/BpmnDeployer.java:212` `getVersion() + 1`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/BpmnDeployer.java:328` `getVersion()`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/BpmnDeploymentHelper.java:106` `getMostRecentVersionOfProcessDefinition`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/BpmnDeployer.java:246` `getDerivedVersion() + 1`

- `Z11-11` 按号段发 ID（DbIdGenerator）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/db/DbIdGenerator.java:37` `getNewBlock`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/db/DbIdGenerator.java:44` `GetNextIdBlockCmd`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cfg/ProcessEngineConfigurationImpl.java:2145` `transactionRequiresNew`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cfg/multitenant/MultiSchemaMultiTenantProcessEngineConfiguration.java:74` `StrongUuidGenerator`

- `Z12-11` 运行中给多实例活动加减分支，同步改汇合计数（AddMultiInstanceExecutionCmd、DeleteMultiInstanceExecutionCmd）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/AddMultiInstanceExecutionCmd.java:73` `setVariableLocal`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/AddMultiInstanceExecutionCmd.java:84` `planContinueMultiInstanceOperation`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/DeleteMultiInstanceExecutionCmd.java:86` `setVariableLocal`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/DeleteMultiInstanceExecutionCmd.java:100` `continueSequentialMultiInstance`

- `Z15-02` 单个执行的关联数据固定次序清理（deleteRelatedDataForExecution）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:847` `deleteIdentityLinks`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:851` `deleteJobs`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:854` `deleteSubCases`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:1007` `deleteJobs`

- `Z15-07` 执行行上的关联实体计数（CountingExecutionEntity）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/CountingExecutionEntity.java:22` `isCountEnabled`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:248` `setCountEnabled`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:933` `getVariableCount`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/CountingEntityUtil.java:144` `isCountEnabled`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/CountingEntityUtil.java:57` `handleInsertVariableInstanceEntityCount`

- `Z15-08` 活动实例记录按执行加节点去重（ActivityInstanceEntityManagerImpl）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ActivityInstanceEntityManagerImpl.java:256` `findUnfinishedActivityInstance`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ActivityInstanceEntityManagerImpl.java:271` `getActivityInstanceFromCache`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ActivityInstanceEntityManagerImpl.java:297` `getEndTime`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ActivityInstanceEntityImpl.java:74` `endTime`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ActivityInstanceEntityManagerImpl.java:107` `recordActivityStart`

- `Z15-12` 删除部署的级联撤除（removeDeployment / deleteDeployment）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/DeploymentEntityManagerImpl.java:58` `deleteProcessInstancesForProcessDefinitions`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/DeploymentEntityManagerImpl.java:64` `deleteDefinitionForDeployment`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/DeploymentEntityManagerImpl.java:69` `delete`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/deploy/DeploymentManager.java:193` `undeploy`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/deploy/DeploymentManager.java:211` `deleteDeployment`

- `Z16-04` 大字段放字节表、随主记录级联删除（ByteArrayRef 的使用方）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ModelEntityManagerImpl.java:68` `ByteArrayRef`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ModelEntityManagerImpl.java:60` `deleteEditorSource`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/HistoricDetailEntityManagerImpl.java:97` `delete`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ProcessDefinitionInfoEntityManagerImpl.java:48` `deleteInfoJson`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/data/impl/MybatisHistoricDetailDataManager.java:125` `bulkDeleteBytesForHistoricDetailForProcessInstanceIds`

- `Z18-02` 换模型时执行与挂件原地保留还是重建（migrateExecutionEntity）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/migration/ProcessInstanceMigrationManagerImpl.java:513` `isDirectFlowElementExecutionMigration`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/dynamic/AbstractDynamicStateManager.java:1153` `migrateExecutionEntity`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/dynamic/AbstractDynamicStateManager.java:1256` `sameBoundaryEventDefinition`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/dynamic/AbstractDynamicStateManager.java:1300` `handleServiceTaskJobUpdate`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/dynamic/DefaultDynamicStateManager.java:74` `isDirectFlowElementExecutionMigration`

- `Z18-10` 查询条件落库再还原（populateQueryNode 与 populateQuery）
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/delete/DeleteHistoricProcessInstancesUsingBatchesCmd.java:176` `populateQueryNode`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/delete/BatchDeleteProcessConfig.java:141` `populateQuery`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/delete/BatchDeleteProcessConfig.java:318` `property`

- `Z19-07` 历史流程实例级联删除 DefaultHistoryManager
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/history/DefaultHistoryManager.java:136` `deleteHistoricDetailsByProcessInstanceId`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/history/DefaultHistoryManager.java:160` `recordProcessInstanceDeleted`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/history/DefaultHistoryManager.java:197` `partition`

- `Z20-11` 任务的级联删除 TaskHelper.internalDeleteTask
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:436` `isDeleted`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:481` `internalDeleteTask`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:572` `cannot be deleted`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:705` `bulkDeleteHistoricTaskInstances`

- `Z20-16` 实体层级链接的传递登记 EntityLinkUtil
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/EntityLinkUtil.java:42` `findEntityLinksByReferenceScopeIdAndType`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/EntityLinkUtil.java:63` `copyAndCreateEntityLink`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:339` `createEntityLinks`

- `Z23-02` 脏检查：装载时留快照，刷新时比对出要更新的对象（getPersistentState）
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/DbSqlSession.java:412` `determineUpdatedObjects`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/persistence/cache/CachedEntity.java:61` `hasChanged`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/persistence/entity/Entity.java:43` `getPersistentState`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/persistence/entity/ByteArrayEntityImpl.java:48` `getPersistentState`
  - `modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ProcessDefinitionEntityImpl.java:63` `getPersistentState`

- `Z23-05` 库里结果叠加未落库改动（CachedEntityMatcher）
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/AbstractDataManager.java:159` `getList`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/AbstractDataManager.java:181` `isRetained`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/AbstractDataManager.java:211` `isEntityToBeDeleted`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/persistence/cache/CachedEntityMatcher.java:33` `isRetained`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/persistence/entity/data/impl/cachematcher/SuspendedJobsByExecutionIdMatcher.java:21` `CachedEntityMatcherAdapter`

- `Z23-10` 查询对象即命令（AbstractQuery / AbstractNativeQuery）
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/query/AbstractQuery.java:166` `execute`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/query/AbstractQuery.java:184` `executeList`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/query/AbstractQuery.java:99` `FlowableIllegalArgumentException`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/query/AbstractNativeQuery.java:126` `executeList`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/ListQueryParameterObject.java:154` `buildOrderBy`

- `Z25-13` 按数据库产品名认数据库类型（DbUtil 映射表）
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/util/DbUtil.java:109` `databaseTypeMappings`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/util/DbUtil.java:45` `getDefaultDatabaseTypeMappings`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/util/DbUtil.java:111` `FlowableException`
  - `modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/AbstractEngineConfiguration.java:475` `determineDatabaseType`

- `Z26-08` 按执行批量删作业时补做单删善后（JobServiceImpl.deleteJobsByExecutionId 等）
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/JobServiceImpl.java:215` `handleJobDelete`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/JobServiceImpl.java:229` `deleteJobsByExecutionId`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/TimerJobServiceImpl.java:96` `delete`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/JobService.java:93` `deleteJobsByExecutionId`

- `Z27-21` 按作业类别分工（enabledJobCategories）
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:118` `enabledJobCategories`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/FindExpiredJobsCmd.java:43` `getEnabledJobCategories`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireJobsCmd.java:51` `getEnabledJobCategories`
  - `modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireTimerJobsCmd.java:41` `getEnabledJobCategories`
