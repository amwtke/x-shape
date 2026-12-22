# 一种连不上就换下一种（SockJsClient）

[← 返回](README.md) · [规格卡](../../../shapes/S12-escalation-ladder.md) · 实例 `Z20-34`，部分

部分在哪：每级超时默认没有、末级一定没有、没有总时限；每级只试一次；轻重顺序由使用者传的列表决定。

## 什么时候照它写

有几种办法做同一件事，好坏有别，前一种失败才换下一种。业务例子：发审批提醒，先推送，不行发短信，再不行打电话。
什么时候别用：事先就知道对方不支持（直接过滤掉）；失败的那次可能其实已经成功，而重复会造成损失。

## 框架固定的流程

按传输顺序展开成请求列表；服务端声明不支持 WebSocket 时去掉它。一个都没有就抛错。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/client/SockJsClient.java:297-309 -->
```java
List<DefaultTransportRequest> requests = new ArrayList<>(this.transports.size());
for (Transport transport : this.transports) {
	for (TransportType type : transport.getTransportTypes()) {
		if (serverInfo.isWebSocketEnabled() || !TransportType.WEBSOCKET.equals(type)) {
			requests.add(new DefaultTransportRequest(urlInfo, headers, getHttpRequestHeaders(headers),
					transport, type, getMessageCodec()));
		}
	}
}
if (CollectionUtils.isEmpty(requests)) {
	throw new IllegalStateException(
			"No transports: " + urlInfo + ", webSocketEnabled=" + serverInfo.isWebSocketEnabled());
}
```

然后串成链。注意循环只到倒数第二个：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/client/SockJsClient.java:310-322 -->
```java
for (int i = 0; i < requests.size() - 1; i++) {
	DefaultTransportRequest request = requests.get(i);
	Principal user = getUser();
	if (user != null) {
		request.setUser(user);
	}
	if (this.connectTimeoutScheduler != null) {
		request.setTimeoutValue(serverInfo.getRetransmissionTimeout());
		request.setTimeoutScheduler(this.connectTimeoutScheduler);
	}
	request.setFallbackRequest(requests.get(i + 1));
}
return requests.get(0);
```

超时值由取服务端信息的耗时推算，只有配了 `connectTimeoutScheduler` 才启用。最后一级既没有超时，也没有设置 `user`（从代码看，只有一种传输时 `getUser()` 不会生效）。

失败和超时进同一个函数，`compareAndSet` 保证每一级只处理一次：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/client/DefaultTransportRequest.java:204-220 -->
```java
private void handleFailure(@Nullable Throwable ex, boolean isTimeoutFailure) {
	if (this.handled.compareAndSet(false, true)) {
		if (isTimeoutFailure) {
			String message = "Connect timed out for " + DefaultTransportRequest.this;
			logger.error(message);
			ex = new SockJsTransportFailureException(message, getSockJsUrlInfo().getSessionId(), ex);
		}
		if (fallbackRequest != null) {
			logger.error(DefaultTransportRequest.this + " failed. Falling back on next transport.", ex);
			fallbackRequest.connect(this.handler, this.future);
		}
		else {
			logger.error("No more fallback transports after " + DefaultTransportRequest.this, ex);
			if (ex != null) {
				this.future.completeExceptionally(ex);
			}
		}
```

## 实现者写什么

实现 `Transport`：报出支持的类型，实现 `connectAsync`，返回一个最终成败分明的 future。框架自带的 XHR 传输还登记了一个「超时后关掉我」的动作：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/client/AbstractXhrTransport.java:83-86 -->
```java
public CompletableFuture<WebSocketSession> connectAsync(TransportRequest request, WebSocketHandler handler) {
	CompletableFuture<WebSocketSession> connectFuture = new CompletableFuture<>();
	XhrClientSockJsSession session = new XhrClientSockJsSession(request, handler, this, connectFuture);
	request.addTimeoutTask(session.getTimeoutTask());
```

超时后框架**先启动下一级**，再执行这些清理动作（`DefaultTransportRequest.java:211-230`）。

## 写错了谁来拦

运行时只拦两件事：没有可用传输（`IllegalStateException`），以及链走完以最后的异常结束 future。下面没人拦：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/client/DefaultTransportRequest.java:186-195 -->
```java
if (session != null) {
	if (this.handled.compareAndSet(false, true)) {
		this.future.complete(session);
	}
	else if (logger.isErrorEnabled()) {
		logger.error("Connect success/failure already handled for " + DefaultTransportRequest.this);
	}
}
else if (throwable != null) {
	handleFailure(throwable, false);
```

- 超时后旧传输又连上了：这里只记错误日志，不关那个会话。关不关靠它自己登记的超时动作。
- 连上以后定时任务没有取消。到点仍会执行，打一条「已经处理过」的错误日志。
- 传输不登记超时动作，也不报错。
- `connectAsync` 返回的 future 永远不结束、又没有超时，整个连接就一直挂着。
- 下一级的 `connectAsync` 直接抛异常（而不是返回失败的 future），没人接：不再往下试，总 future 可能永远不结束（从代码看）。
- 服务端信息按 URL 缓存，不自动过期（`:281-291`），要手动 `clearServerInfoCache()`。

## 照着写

1. 阶梯是一张按轻到重排好的固定列表，只在一处定义。
2. 每一级都有超时，包括最后一级；另有总时限。检查：让每级都挂住，整体按时失败。
3. 每级的结果只认第一次。检查：超时后迟到的成功不改变结论。
4. 迟到的成功要处理掉（撤回、关闭或记账），不能只打日志。
5. 成功后取消定时器。
6. 每级动作带同一个业务键，避免重复通知。

示意，已编译，未运行（Java）：

<!-- stub: record Notice(String text) {} -->

```text
interface Channel {
    CompletableFuture<Void> send(String key, Notice n);
    void cancel(String key);                              // 超时后清理
    Duration timeout();                                   // 每级必填
}
final class Escalation {
    private final List<Channel> ladder;                   // 轻到重
    Escalation(List<Channel> ladder) {
        if (ladder.isEmpty()) throw new IllegalArgumentException("没有通道");
        this.ladder = List.copyOf(ladder);
    }
    CompletableFuture<Void> send(String key, Notice n, Duration total) {
        return from(0, key, n, System.nanoTime() + total.toNanos());
    }
    private CompletableFuture<Void> from(int i, String key, Notice n, long end) {
        long left = end - System.nanoTime();              // 总时限
        if (left <= 0) return CompletableFuture.failedFuture(new TimeoutException());
        Channel c = ladder.get(i);
        CompletableFuture<Void> f;
        try { f = c.send(key, n); }                       // 直接抛错也要换下一级
        catch (RuntimeException e) { f = CompletableFuture.failedFuture(e); }
        return f.orTimeout(Math.min(c.timeout().toNanos(), left), TimeUnit.NANOSECONDS)
                .exceptionallyCompose(e -> {
                    try { c.cancel(key); }                // 清理失败也要换下一级
                    catch (RuntimeException x) { e.addSuppressed(x); }
                    return i + 1 < ladder.size()
                            ? from(i + 1, key, n, end)
                            : CompletableFuture.failedFuture(e);
                });
    }
}
```

和规格卡不一样的地方：

- 不按错误种类决定从哪一级起步，永远从头试。
- 每级一次，没有本级重试和次数上限。
- 没有「升级中又出事就重来」和全局预算。
