# 定时巡检会话，没动静就断开（SimpleBrokerMessageHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 `Z20-09`，部分

缺什么：过期处置写死为断开，没有专门的业务回调。对方发任何消息都算续约。

## 什么时候照它写

盯一批长期在线的对方。每个对方有最后活动时间，一个定时任务统一扫，过期就收回它占的东西。

业务例子：审批单被某人「认领」后锁定。认领人的页面每 30 秒报到一次，90 秒没动静就释放认领。

别用的时候：盯的是一次请求会不会超时。那是请求期限（S36）。

## 框架固定的流程

间隔在建立会话时按双方声明算好。读期限放宽 3 倍。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:446-456 -->
```java
if (clientHeartbeat != null && serverHeartbeat != null) {
	this.readInterval = (clientHeartbeat[0] > 0 && serverHeartbeat[1] > 0 ?
			Math.max(clientHeartbeat[0], serverHeartbeat[1]) * HEARTBEAT_MULTIPLIER : 0);
	this.writeInterval = (clientHeartbeat[1] > 0 && serverHeartbeat[0] > 0 ?
			Math.max(clientHeartbeat[1], serverHeartbeat[0]) : 0);
}
else {
	this.readInterval = 0;
	this.writeInterval = 0;
}
this.lastReadTime = this.lastWriteTime = System.currentTimeMillis();
```

任何一条来自该会话的消息都刷新读时间（287 行的 `updateSessionReadTime`）。

定时任务遍历全部会话：读超时就断开；写闲置就发一个心跳。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:500-506 -->
```java
public void run() {
	long now = System.currentTimeMillis();
	for (SessionInfo info : sessions.values()) {
		if (info.getReadInterval() > 0 && (now - info.getLastReadTime()) > info.getReadInterval()) {
			handleDisconnect(info.getSessionId(), info.getUser(), null);
		}
		if (info.getWriteInterval() > 0 && (now - info.getLastWriteTime()) > info.getWriteInterval()) {
```

断开时收回它占的东西：会话记录、订阅，并通知下游：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:364-367 -->
```java
private void handleDisconnect(String sessionId, @Nullable Principal user, @Nullable Message<?> origMessage) {
	this.sessions.remove(sessionId);
	this.subscriptionRegistry.unregisterAllSubscriptions(sessionId);
	SimpMessageHeaderAccessor accessor = SimpMessageHeaderAccessor.create(SimpMessageType.DISCONNECT_ACK);
```

## 实现者写什么

只能给两样：心跳间隔和 `TaskScheduler`。断开后想做事，只能另外监听会话断开事件 `SessionDisconnectEvent`（正常断开也发）。给了调度器没给间隔，默认 10 秒和 10 秒：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:187-192 -->
```java
public void setTaskScheduler(@Nullable TaskScheduler taskScheduler) {
	this.taskScheduler = taskScheduler;
	if (taskScheduler != null && this.heartbeatValue == null) {
		this.heartbeatValue = new long[] {10000, 10000};
	}
}
```

检查周期取服务端两个间隔里较小的非零值：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:248-253 -->
```java
if (this.taskScheduler != null) {
	Duration interval = initHeartbeatTaskDelay();
	if (interval.toMillis() > 0) {
		this.heartbeatFuture = this.taskScheduler.scheduleWithFixedDelay(new HeartbeatTask(), interval);
	}
}
```

## 写错了谁来拦

启动时：配了非零心跳却没给调度器，断言失败。间隔数组不是两个非负数也抛错。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:254-258 -->
```java
else {
	Assert.isTrue(getHeartbeatValue() == null ||
			(getHeartbeatValue()[0] == 0 && getHeartbeatValue()[1] == 0),
			"Heartbeat values configured but no TaskScheduler provided");
}
```

要当心的几处：

- **服务端设 `0,0`，巡检任务根本不建**，死会话不会被这里清掉。
- 客户端声明 0，对它就不做读超时。
- 断开后同一轮没有 `continue`，写闲置条件也成立时仍会给它发心跳。
- 循环里没有 `try`。一个会话处理时抛错，本轮后面的都跳过（下一轮是否继续取决于调度器，推断）。
- 判过期和收到新消息之间没有互斥。刚发来消息的会话仍可能被断开（推断）。

## 照着写

规则：

1. 最后活动时间由服务端用自己的时钟记。
2. 过期阈值是报到间隔的几倍，留出抖动余量。
3. 每个对象单独 `try`，一个失败不影响其余。
4. 断开前在同一把锁（或同一条条件更新）里复查时间。
5. 处置完立刻处理下一个，不再对它做别的动作。

示意，已编译，未运行（Java）：

<!-- stub: interface ClaimStore { void touch(String id, Instant at); List<String> idleSince(Instant t); void releaseIfIdleSince(String id, Instant t); } -->

```text
final class ClaimSweeper implements Runnable {
    private final ClaimStore store;
    private final Clock clock;

    ClaimSweeper(ClaimStore store, Clock clock) {
        this.store = store;
        this.clock = clock;
    }

    void heartbeat(String claimId) {
        store.touch(claimId, clock.instant());
    }

    public void run() {
        Instant deadline = clock.instant().minusSeconds(90);
        try {                                   // 抛出去会让定时任务从此停掉
            for (String id : store.idleSince(deadline)) {
                try {
                    // 条件更新：仍然早于 deadline 才释放
                    store.releaseIfIdleSince(id, deadline);
                } catch (RuntimeException e) {
                    log(id, e);
                }
            }
        } catch (RuntimeException e) {
            log("sweep", e);
        }
    }

    private void log(String id, Exception e) { /* 记日志 */ }
}
```

和规格卡不一样的地方：

- 过期处置固定，不能换。
- 摘下之前不复查是否刚又活动过。
- 阈值固定为间隔的 3 倍，不能单独配。
