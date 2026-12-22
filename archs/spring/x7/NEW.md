# 现有变体都不合适：Spring Framework 里的全部实例

[← X07 重试与升级](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

## 贴合（4）

| 实例 | 解决什么 | 固定的流程 | 你填什么 | 写错了谁来拦 | 位置 |
|---|---|---|---|---|---|
| **方法级重试 @Retryable / AbstractRetryInterceptor** `Z05-18` | 声明式地给方法加失败重试，循环、退避和超时归框架。 | 取到 MethodRetrySpec 后：命令式方法建 RetryPolicy 交 RetryTemplate，每次用克隆的调用链重做；响应式返回值改用 Reactor 的 retryWhen。每次失败和最终放弃经应用事件发 MethodRetryEvent，放弃时命令式路径抛原异常，响应式路径抛 Reactor 的重试耗尽异常、原异常在 cause 里。 | 写 @Retryable（次数、延迟、抖动、倍数、超时、异常包含排除），可给 MethodRetryPredicate；或子类实现 getRetrySpec（SimpleRetryInterceptor）。用 @EnableResilientMethods 接入（proxyTargetClass、order）。 | 运行时（首次调用）：字符串值解析失败、判断器实例化失败抛异常。被重试的方法是否可重复执行无人查。 | `AbstractRetryInterceptor.java:122`、`AbstractRetryInterceptor.java:156`、`MethodRetryPredicate.java:27` |
| **重试循环 RetryTemplate** `Z06-13` | 失败后要不要再试、隔多久、试到什么时候为止，由框架持有循环，业务只给「做一次」。 | 执行一次→失败则记异常→循环：策略判定可重试→查总超时（含即将睡眠的时间）→问 BackOff 间隔→睡眠→重试；成功返回，耗尽、超时、被中断各抛带全部异常的 RetryException。 | 传 Retryable（或 invoke 传 Supplier、Runnable）；配 RetryPolicy、RetryListener；RetryTask 把任务包成可重试的 Callable 或 Runnable。 | 编译器：execute 抛受检异常 RetryException，必须处理。运行时：超时只在两次尝试之间检查，不打断正在跑的一次。「操作可重复执行」无检查，仅约定。 | `RetryTemplate.java:115`、`RetryTemplate.java:138`、`Retryable.java:30` |
| **监听连接恢复与退避 recoverAfterListenerSetupFailure** `Z18-08` | 连接或消费者坏掉后自动重建，避免多个消费任务同时重复恢复，恢复不了就停。 | 任务出错先清自己的资源；首次立即走恢复，连续失败按 BackOff 等待；只有记号与当前一致的那个任务做恢复（清目的地缓存、刷新连接并试建消费者验证），完成后换记号；退避给出 STOP 则任务退出或容器 stop。SimpleMessageListenerContainer 在 onException 里刷新连接重建消费者一次。 | 使用者给 BackOff 或 recoveryInterval、ExceptionListener；子类可覆盖 handleListenerSetupFailure、recoverAfterListenerSetupFailure、refreshConnectionUntilSuccessful、applyBackOffTime。 | 运行时：退避耗尽记 error 并停容器；所有任务挂起时记 error，要求人工 start()。 | `DefaultMessageListenerContainer.java:1142`、`DefaultMessageListenerContainer.java:1386`、`DefaultMessageListenerContainer.java:279` |
| **断线重连循环与间隔策略 ReconnectStrategy** `Z19-32` | 连接失败或断开后由客户端反复重连，间隔由策略决定。 | 失败走 retryWhen、正常断开走 repeatWhen，都按第几次尝试问策略要等多久；返回 null 停止。 | 实现 getTimeToNextAttempt(attemptCount)（自带 FixedIntervalReconnectStrategy）。 | 启动时：策略为 null 断言失败。运行时：无；返回 0 会紧密重连，无人查。 | `ReactorNettyTcpClient.java:210`、`ReactorNettyTcpClient.java:227`、`ReconnectStrategy.java:24` |

## 部分（1）

| 实例 | 解决什么 | 和标准写法差在哪 | 位置 |
|---|---|---|---|
| **加载失败次数阈值（failureThreshold）** `Z30-17` | 同一配置加载必然失败时，不让每个测试类都重启一次上下文再失败。 | 只管“还能不能再试”：框架不持循环、无间隔、无升级；与“瞬时故障退避重试”不是一种写法。ContextCache 默认方法不计数。 | `DefaultCacheAwareContextLoaderDelegate.java:142`、`DefaultCacheAwareContextLoaderDelegate.java:168`、`ContextCache.java:195` |

## 完整位置

- `Z05-18` 方法级重试 @Retryable / AbstractRetryInterceptor
  - `spring-context/src/main/java/org/springframework/resilience/retry/AbstractRetryInterceptor.java:122` `execute`
  - `spring-context/src/main/java/org/springframework/resilience/retry/AbstractRetryInterceptor.java:156` `getRetrySpec`
  - `spring-context/src/main/java/org/springframework/resilience/retry/MethodRetryPredicate.java:27` `shouldRetry`
  - `spring-context/src/main/java/org/springframework/resilience/retry/SimpleRetryInterceptor.java:30` `getRetrySpec`
  - `spring-context/src/main/java/org/springframework/resilience/annotation/Retryable.java:117` `maxRetries`

- `Z06-13` 重试循环 RetryTemplate
  - `spring-core/src/main/java/org/springframework/core/retry/RetryTemplate.java:115` `execute`
  - `spring-core/src/main/java/org/springframework/core/retry/RetryTemplate.java:138` `shouldRetry`
  - `spring-core/src/main/java/org/springframework/core/retry/Retryable.java:30` `execute`
  - `spring-core/src/main/java/org/springframework/core/retry/RetryTemplate.java:189` `retryException`
  - `spring-core/src/main/java/org/springframework/core/retry/support/RetryTask.java:93` `execute`

- `Z18-08` 监听连接恢复与退避 recoverAfterListenerSetupFailure
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1142` `refreshConnectionUntilSuccessful`
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1386` `currentRecoveryMarker`
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:279` `setBackOff`
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1259` `applyBackOffTime`
  - `spring-jms/src/main/java/org/springframework/jms/listener/SimpleMessageListenerContainer.java:247` `onException`

- `Z19-32` 断线重连循环与间隔策略 ReconnectStrategy
  - `spring-messaging/src/main/java/org/springframework/messaging/tcp/reactor/ReactorNettyTcpClient.java:210` `retryWhen`
  - `spring-messaging/src/main/java/org/springframework/messaging/tcp/reactor/ReactorNettyTcpClient.java:227` `getTimeToNextAttempt`
  - `spring-messaging/src/main/java/org/springframework/messaging/tcp/ReconnectStrategy.java:24` `getTimeToNextAttempt`
  - `spring-messaging/src/main/java/org/springframework/messaging/tcp/FixedIntervalReconnectStrategy.java:29` `getTimeToNextAttempt`

- `Z30-17` 加载失败次数阈值（failureThreshold）
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultCacheAwareContextLoaderDelegate.java:142` `failureThreshold`
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultCacheAwareContextLoaderDelegate.java:168` `incrementFailureCount`
  - `spring-test/src/main/java/org/springframework/test/context/cache/ContextCache.java:195` `getFailureCount`
