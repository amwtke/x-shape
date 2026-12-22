# 现有变体都不合适：Spring Framework 里的全部实例

[← X10 发布与下线](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

## 部分（1）

| 实例 | 解决什么 | 和标准写法差在哪 | 位置 |
|---|---|---|---|
| **闲置上下文的暂停与恢复（ContextCache 使用登记 / PauseMode）** `Z30-20` | 缓存里没人用的上下文仍在跑定时任务和监听，需要停下，复用时再启动。 | 现有两个变体是生死和「关闸改完再开」，这里是按使用登记挂起与恢复。持有引用的人没有进不来的检查；参与者靠 Z04-12 的生命周期接口；只用于测试缓存。 | `DefaultContextCache.java:256`、`DefaultContextCache.java:180`、`DefaultTestContext.java:128` |

## 完整位置

- `Z30-20` 闲置上下文的暂停与恢复（ContextCache 使用登记 / PauseMode）
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultContextCache.java:256` `pauseMode`
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultContextCache.java:180` `restart`
  - `spring-test/src/main/java/org/springframework/test/context/support/DefaultTestContext.java:128` `registerContextUsage`
  - `spring-test/src/main/java/org/springframework/test/context/TestContextManager.java:548` `markApplicationContextUnused`
  - `spring-test/src/main/java/org/springframework/test/context/cache/ContextCacheUtils.java:69` `IllegalArgumentException`
