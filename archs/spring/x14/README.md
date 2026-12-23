# X14 上下文契约：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X14-context-contract.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一段代码只能在特定前提下调用（在事务里、持有某把锁、在特定线程上、已登录、有租户上下文）：怎样不靠口口相传？

**一句话**：把调用前提写成机器看得懂的声明（注解、断言、类型），由编译器、静态检查或运行期断言去查。违反前提的调用在开发阶段就被拦下，不用等到线上出怪问题。

**选之前先问自己**：违反了前提的那次调用，查的是什么：当前有没有事务、这个插件本身能不能用在这种场合、外层有没有把上下文放好，还是这个对象现在处于什么状态？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **声明「必须在事务里 / 不许在事务里」**<br>属于 S31 上下文契约（Context Contract） | 「扣库存必须和订单在同一个事务里」「调支付不许放在事务里」「单独调用这一步就是错的」。<br>前提是事务（或类似的可声明场合），进方法时统一检查，业务方法体里不写判断。 | 方法自己开事务就行的，不用声明前提；违反时是业务上拒绝（余额不足、没审批），不是写错代码，用钩子或状态判断。 | [声明「必须在事务里」（`Propagation.MANDATORY` / `NEVER`）](S31-transaction-required.md) | [1 处](S31.md#声明必须在事务里--不许在事务里) |
| **用类型标出哪些插件能用在受限场合**<br>属于 S31 上下文契约（Context Contract） | 「有的校验要查远程，有的当场就有结果；提交前那一步只能用当场返回的」「这个回调里不能等」。<br>一组插件有两种能力，某些场合只能收其中一种，想让编译器和装配时就挡住。 | 所有实现本来都一样；能不能用要看运行时参数。 | [用类型声明「可在同步场合用」（`SyncHandlerMethodArgumentResolver`）](S31-sync-only-type.md) | [1 处](S31.md#用类型标出哪些插件能用在受限场合) |
| **进门绑好上下文，用时取不到就报错**<br>属于 S31 上下文契约（Context Contract） | 「所有查询必须带租户」「日志和审计要知道当前是谁，但中间几层不想传参」「这个组件只能放在某个外层里用」「异步线程里拿不到当前用户、租户」。<br>前提是外层已经放好某个东西（租户、当前用户、当前请求、当前代理），深处要用。 | 能改方法签名、层数不多：直接当参数传。 | [进门绑好上下文，取不到就报错（RequestContextHolder）](S31-bound-context.md) | [5 处](S31.md#进门绑好上下文用时取不到就报错) |
| **对象状态不对就拒绝调用**<br>属于 S31 上下文契约（Context Contract） | 「发出去以后不能再改」「同一个请求只能提交一次」「服务没启动好或已关闭不许用」「返回内容只能读一次」。<br>前提是这个对象自己走到了哪一步，错了当场抛异常。 | 状态多、有流转图、转换由业务事件驱动，或是订单、审批单这类落库单据按状态决定业务上能不能做（如已发货不能取消）：用状态机。 | [对象状态不对就拒绝调用（AbstractClientHttpRequest）](S31-state-guard.md) | [3 处](S31.md#对象状态不对就拒绝调用) |

## 需求里还带着别的事

- 违反时是业务上说不行（没审批、超限额），要返回放行或拒绝 → [X12 钩子：在 Spring Framework 里怎么写](../x12/README.md)
- 对外操作很多，权限和前置条件要列成一张表 → [X03 表驱动：在 Spring Framework 里怎么写](../x3/README.md)
- 进门放好的东西退出时要成对收掉 → [X05 步骤链与撤销：在 Spring Framework 里怎么写](../x5/README.md)
- 对象有上线、下线两段，下线要等在途的做完 → [X10 发布与下线：在 Spring Framework 里怎么写](../x10/README.md)
- 事务提交以后才能发消息、发通知 → [X11 异步与延后：在 Spring Framework 里怎么写](../x11/README.md)

## 别和这些混

- 和 X03 的操作表（S24）：操作表声明的是对外操作的权限和前置；上下文契约声明的是内部函数的调用场合。
- 和 X12 的钩子（S22）：钩子检查的是业务规则，上下文契约检查的是代码有没有被放在对的地方调用。
- 和参数检查：「参数不能为空」「金额大于零」管的是传进来的值，不算上下文契约；上下文契约只管在什么场合调用（事务、锁、线程、租户、阶段）。

## 证据：这个框架里的全部实例

共 10 处，2 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S31 上下文契约（Context Contract）](S31.md)：贴合 2，部分 8

## 主要归在别处，但也用到它

- [销毁登记与按依赖顺序关停（registerDisposableBean / destroySingletons）](../x5/cases/Z01-18.md) `Z01-18` → X05/S09
- [单例预实例化与后台并行初始化（preInstantiateSingletons）](../x11/cases/Z01-20.md) `Z01-20` → X11/S18
- [Quartz 组件的配置期线程局部传递](../x5/cases/Z06-19.md) `Z06-19` → X05/S09
- [数据绑定固定步骤（DataBinder.bind / doBind）](../x5/cases/Z07-12.md) `Z07-12` → X05/P01
- [必备属性启动校验：setRequiredProperties / validateRequiredProperties](../x3/cases/Z11-04.md) `Z11-04` → X03/S28
- [调用记录发布与断言 RecordedInvocationsPublisher](../x12/cases/Z13-11.md) `Z13-11` → X12/S20
- [编译一次、之后复用的操作对象 RdbmsOperation / AbstractJdbcInsert / AbstractJdbcCall](../x10/cases/Z15-18.md) `Z15-18` → X10/S15
- [事务绑定的事件监听（@TransactionalEventListener / TransactionalApplicationListener）](../x11/cases/Z16-12.md) `Z16-12` → X11/S19
- [事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext）](../x5/cases/Z17-08.md) `Z17-08` → X05/S09
- [共享 EntityManager / Session 代理（SharedEntityManagerCreator、SharedSessionCreator）](../x12/cases/Z17-09.md) `Z17-09` → X12/S41
- [监听容器生命周期模板 AbstractJmsListeningContainer](../x10/cases/Z18-01.md) `Z18-01` → X10/S15
- [单连接共享代理 SingleConnectionFactory](../x12/cases/Z18-10.md) `Z18-10` → X12/S41
- [ConnectionFactory 套层：Delegating / UserCredentials / TransactionAware](../x12/cases/Z18-11.md) `Z18-11` → X12/S41
- [消息头先可变后冻结 MessageHeaders / MessageHeaderAccessor / MessageBuilder](../x10/cases/Z19-01.md) `Z19-01` → X10/S15
- [会话级属性与销毁回调（SimpAttributes / websocket 作用域）](../x5/cases/Z20-19.md) `Z20-19` → X05/S09
- [阻塞式异步请求控制（ServerHttpAsyncRequestControl）](../x11/cases/Z23-20.md) `Z23-20` → X11/S18
- [异步响应可用性守卫（LifecycleHttpServletResponse）](../x10/cases/Z25-12.md) `Z25-12` → X10/S15
- [请求级上下文的绑定与归还（FrameworkServlet.processRequest、DispatcherServlet.doService、RequestContextUtils）](../x5/cases/Z28-08.md) `Z28-08` → X05/S09
- [测试托管事务（TransactionalTestExecutionListener / TestTransaction）](../x5/cases/Z30-25.md) `Z30-25` → X05/S09
