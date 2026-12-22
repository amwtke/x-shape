# X08 状态机：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X08-state-machine.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一个业务对象有明确的几个状态：什么状态下允许什么操作？谁能把它推到下一个状态？

共 12 处，其中 0 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [P02 statemachine 审批流状态机](../../../shapes/examples/P02-statemachine.md) | 状态与转移都能事先画成图的，用它。 | [用 CAS 推进提交状态（AbstractServerHttpResponse）](P02-cas-advance.md)<br>[每个状态只写它允许的动作（AbstractListenerReadPublisher）](P02-state-methods.md) | [贴合 0，部分 12](P02.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| P02 | **状态即对象或枚举常量** | 允许的动作写在各状态自己的类或枚举常量里（换状态走统一的 changeState） | `Z23-16` 监听式读转发布者的状态机、`Z23-17` 监听式写处理器状态机、`Z23-18` 分段冲刷处理器状态机、`Z22-09` multipart 分帧状态机、`Z22-10` multipart 部分生成状态机、`Z21-12` MultipartParser / PartGenerator 的状态对象 |
| P02 | **一个状态变量、各方法自查** | 状态只是字段（枚举、AtomicReference 或布尔量），允许与否写在每个方法的 if、断言或 CAS 里 | `Z20-31` SockJS 会话状态、`Z23-15` 响应提交状态：提交后状态码和头不可改、`Z23-27` 会话状态 NEW / STARTED / EXPIRED、`Z29-12` ResponseBodyEmitter / SseEmitter 发射器生命周期、`Z20-37` 中继每会话代理连接的状态 |

## 主要归在别处，但也用到它

- `Z22-16` 响应式请求的提交点与提交前动作（reactive.AbstractClientHttpRequest.doCommit/beforeCommit） → X11/S19
- `Z23-20` 阻塞式异步请求控制（ServerHttpAsyncRequestControl） → X11/S18
- `Z25-08` 异步请求处理与结果状态（WebAsyncManager） → X11/S18
- `Z25-12` 异步响应可用性守卫（LifecycleHttpServletResponse） → X10/S16
