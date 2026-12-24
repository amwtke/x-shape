# 规格卡以外的新写法：Spring Security 里的全部实例

[← X13 限额与流控](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `7.2.1 @ b21fb6d69a13`。

共 3 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 同一账号最多几个同时在线

「同一个账号只能在两台设备上登录」「同一台设备重新登录不能多占」「超了不让登」「新登录把最早没操作的踢下线」「登出后名额要还回来」。 别用的时候：限的是请求次数这类不随会话结束归还的量：用「一段时间内最多几次」那行。

照着写：[同一账号最多几个同时在线（ConcurrentSessionControlAuthenticationStrategy）](NEW-concurrent-session-limit.md)

**部分（2）**

| 实例 | 解决什么 | 和标准写法差在哪 |
|---|---|---|
| [并发会话上限（ConcurrentSessionControlAuthenticationStrategy + SessionLimit）](cases/Z13-09.md) `Z13-09` | 限制同一账号同时在线的会话数：超了要么拒绝新登录，要么让最久没动的旧会话失效。 | 现有变体里没有「限同时存在的个数」；计数和登记分在两个策略里，中间没有锁，并发登录可能超限。 |
| [并发会话上限 ConcurrentSessionControlServerAuthenticationSuccessHandler / ServerMaximumSessionsExceededHandler](cases/Z15-26.md) `Z15-26` | 同一用户同时在线的会话数要有上限，超了按策略处理。 | 限的是同时存在的个数，满了拒新登录或踢最久没用的：S26 要逐层记账、S27 要双水位、S25 要多方约束取最严，都不是。计数和登记分两步且无锁，并发登录可超限。 |


## 用过即记的记录表限总条数

「授权码、链接用过就记下来」「这些记录不能无限涨」「满了宁可拒绝也不能放过重复使用」。 别用的时候：能用数据库唯一键防重、不担心撑爆内存的；限在线会话数的用上一行。

照着写：[一次性记录表限总数和单个来源（DPoPProofReplayValidator）](S26-replay-record-quota.md)

**部分（1）**

| 实例 | 解决什么 | 和标准写法差在哪 |
|---|---|---|
| [单次使用登记缓存的容量上限（OAuth2TokenSingleUseRegistry.InMemoryCache）](cases/R18+1.md) `R18+1` | 授权码、刷新令牌等的占用记录放在内存里，数量不能无限增长。 | 单层在册数量上限，满了拒新的，过期才腾出：现有 S25/S26/S27 都不是。size() 查与写入不原子；扩展处只有一个数值；调用方分不出「满了」和「用过了」。 |

