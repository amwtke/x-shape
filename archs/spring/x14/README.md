# X14 上下文契约：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X14-context-contract.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一段代码只能在特定前提下调用（在事务里、持有某把锁、在特定线程上、已登录、有租户上下文）：怎样不靠口口相传？

共 10 处，其中 2 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S31 上下文契约（Context Contract）](../../../shapes/S31-context-contract.md) | 代码有调用前提、而且违反了不会立刻出错的，用它。 | [用类型声明「可在同步场合用」（`SyncHandlerMethodArgumentResolver`）](S31-sync-only-type.md)<br>[声明「必须在事务里」（`Propagation.MANDATORY` / `NEVER`）](S31-transaction-required.md) | [贴合 2，部分 8](S31.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S31 | **声明在外、框架或工具据此检查** | 不读方法体，能不能从注解、类型或声明清单看出调用前提，并有框架/工具照它查？ | `Z16-18` 事务上下文前提检查、`Z26-18` 同步场合只准用同步解析器 SyncHandlerMethodArgumentResolver、`Z10-22` 非阻塞线程上允许阻塞的白名单声明 |
| S31 | **入口手写状态或嵌套断言** | 前提是否只写在被调方法里的一句 if/Assert 上？ | `Z04-03` 上下文状态前提检查 assertBeanFactoryActive 与一次性刷新、`Z22-15` 阻塞请求只能执行一次的模板、`Z22-17` 响应体只能消费一次、取消后要排掉、`Z25-41` 请求查找路径预解析并缓存到请求属性、`Z29-23` 子标签向祖先标签登记或取用 |
| S31 | **绑定上下文取不到就抛** | 前提是否是「当前线程上已有人绑好某个上下文」，在取用处查？ | `Z09-19` 调用上下文暴露、`Z25-05` 请求上下文线程绑定 |

## 主要归在别处，但也用到它

- `Z01-20` 单例预实例化与后台并行初始化（preInstantiateSingletons） → X11/S18
- `Z06-19` Quartz 组件的配置期线程局部传递 → X05/S09
- `Z11-04` 必备属性启动校验：setRequiredProperties / validateRequiredProperties → X03/S28
- `Z13-11` 调用记录发布与断言 RecordedInvocationsPublisher → X12/S20
- `Z15-18` 编译一次、之后复用的操作对象 RdbmsOperation / AbstractJdbcInsert / AbstractJdbcCall → X10/S15
- `Z17-08` 事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext） → X05/S09
- `Z17-09` 共享 EntityManager / Session 代理（SharedEntityManagerCreator、SharedSessionCreator） → OUT
- `Z18-01` 监听容器生命周期模板 AbstractJmsListeningContainer → X10/S15
- `Z18-10` 单连接共享代理 SingleConnectionFactory → X12/S41
- `Z18-11` ConnectionFactory 套层：Delegating / UserCredentials / TransactionAware → X12/S41
- `Z19-01` 消息头先可变后冻结 MessageHeaders / MessageHeaderAccessor / MessageBuilder → X10/S15
- `Z20-19` 会话级属性与销毁回调（SimpAttributes / websocket 作用域） → X05/S09
- `Z23-20` 阻塞式异步请求控制（ServerHttpAsyncRequestControl） → X11/S18
- `Z25-12` 异步响应可用性守卫（LifecycleHttpServletResponse） → X10/S16
- `Z28-08` 请求级上下文的绑定与归还（FrameworkServlet.processRequest、DispatcherServlet.doService、RequestContextUtils） → X05/S09
- `Z30-25` 测试托管事务（TransactionalTestExecutionListener / TestTransaction） → X05/S09
