# 一种连不上就换下一种（SockJsClient）

[← 返回](README.md) · [规格卡](../../../shapes/S12-escalation-ladder.md) · 实例 `Z20-34`，部分 · [直接看「照着写」](#照着写)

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
- 下一级的 `connectAsync` 直接抛异常（而不是返回失败的 future），没人接。下一级若排了超时（超时任务先于连接排好，`DefaultTransportRequest.java:138-140`），要等到点才继续往下；它是末级或没开超时，总 future 就永远不结束（从代码看）。
- 服务端信息按 URL 缓存，不自动过期（`:281-291`），要手动 `clearServerInfoCache()`。

## 照着写

### 规则

1. 阶梯是一张按轻到重排好的固定列表，只在装配处定义；启动时检查非空、每级超时大于零、有收尾动作。
2. 每一级都有超时，包括最后一级；另有总时限，单级超时不超过剩下的总时间。检查：让每级都挂住，整体按时结束。
3. 每级的失败分三类：**确定没发出**就升下一级；**确定做不成**（收件人不存在）直接走收尾；**不知道发没发**（超时等）只有调用方声明「重复可以接受」才升级，否则停下记待核对。检查：扣款类调用超时后没有第二级。
4. 每级之前先查目标是否已达成（审批已处理就不再提醒）。检查：处理后不再有下一级。
5. 超时后调这一级的清理动作；清理抛错不挡升级。
6. 超时后迟到的成功要记账或撤回，不能悄悄丢掉。检查：超时后让旧通道成功，记录里能看到。
7. 本方先按业务键占位，再走阶梯；占不到返回「重复」，不再走。检查：同一单调两次只走一遍。
8. 阶梯走完、超时或放弃，都进同一个收尾动作（转人工）。检查：没有静默结束的路径。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.TimeUnit;
import java.util.function.Predicate;

class NotSent extends RuntimeException {}          // 确定没发出
class Hopeless extends RuntimeException {}         // 换哪一级都做不成
enum Result { SENT, ALREADY_HANDLED, FAILED, UNKNOWN, DUPLICATE }
enum OnUnknown { ESCALATE, STOP }                  // 提醒类宁可重复；扣款类停下

interface Channel {
    CompletableFuture<Void> send(String key, String text);
    default void cancel(String key) {}
    Duration timeout();
}

interface Ledger {                                 // 落库：key 唯一，每个方法独立提交
    boolean claim(String key);
    void finish(String key, Result result);
    void late(String key, int rung);
}

interface Terminal { void handOff(String key, Result why); }

final class Escalation {
    private final List<Channel> ladder;
    private final Predicate<String> handled;
    private final Ledger ledger;
    private final Terminal terminal;

    Escalation(List<Channel> ladder, Predicate<String> handled, Ledger ledger, Terminal terminal) {
        // 规则 1：启动时检查
        if (ladder.isEmpty() || ladder.stream().anyMatch(c -> !c.timeout().isPositive()))
            throw new IllegalArgumentException("阶梯为空或有级别没有超时");
        this.ladder = List.copyOf(ladder);
        this.handled = handled;
        this.ledger = ledger;
        this.terminal = java.util.Objects.requireNonNull(terminal);
    }

    CompletableFuture<Result> remind(String approvalId, String text, OnUnknown onUnknown, Duration total) {
        String key = "remind-" + approvalId;
        // 规则 7：先占位
        if (!ledger.claim(key)) return CompletableFuture.completedFuture(Result.DUPLICATE);
        long end = System.nanoTime() + total.toNanos();
        // 第一级也放进链里：查目标抛错同样走下面的收尾，不会只占位不结束
        return CompletableFuture.completedFuture(null)
                .thenCompose(x -> from(0, false, approvalId, key, text, onUnknown, end))
                .exceptionally(e -> Result.UNKNOWN)
                .thenApply(r -> {
                    // 规则 8：没办成的都交给收尾
                    if (r == Result.FAILED || r == Result.UNKNOWN) terminal.handOff(key, r);
                    ledger.finish(key, r);
                    return r;
                });
    }

    private CompletableFuture<Result> from(int i, boolean unsure, String id, String key, String text,
                                           OnUnknown onUnknown, long end) {
        // 规则 4：先看目标达成没有
        if (handled.test(id)) return CompletableFuture.completedFuture(Result.ALREADY_HANDLED);
        long left = end - System.nanoTime();
        if (i == ladder.size() || left <= 0)
            return CompletableFuture.completedFuture(unsure ? Result.UNKNOWN : Result.FAILED);
        Channel c = ladder.get(i);
        CompletableFuture<Void> sent;
        try {
            sent = c.send(key, text);
        } catch (RuntimeException e) {             // 直接抛错和返回失败的结果同样处理
            sent = CompletableFuture.failedFuture(e);
        }
        CompletableFuture<Void> source = sent;
        // 规则 2：在副本上设超时，原来那个还能收到迟到的结果
        return source.copy()
                .orTimeout(Math.min(c.timeout().toNanos(), left), TimeUnit.NANOSECONDS)
                .handleAsync((ok, error) -> {              // 不在超时线程上查库、发下一级
                    if (error == null) return CompletableFuture.completedFuture(Result.SENT);
                    Throwable e = error instanceof CompletionException && error.getCause() != null
                            ? error.getCause() : error;
                    // 规则 3：分三类
                    if (e instanceof Hopeless)
                        return CompletableFuture.completedFuture(unsure ? Result.UNKNOWN : Result.FAILED);
                    boolean unknown = !(e instanceof NotSent);
                    if (unknown) {
                        // 规则 6：迟到的成功记账
                        source.thenRun(() -> ledger.late(key, i));
                        // 规则 5：清理失败不挡路
                        try { c.cancel(key); } catch (RuntimeException ignored) {}
                        if (onUnknown == OnUnknown.STOP)
                            return CompletableFuture.completedFuture(Result.UNKNOWN);
                    }
                    return from(i + 1, unsure || unknown, id, key, text, onUnknown, end);
                })
                .thenCompose(next -> next);
    }
}

final class Wiring {
    // 规则 1：顺序只写在这一处
    static Escalation reminders(Channel push, Channel sms, Channel phone,
                                Predicate<String> handled, Ledger ledger, Terminal ticket) {
        return new Escalation(List.of(push, sms, phone), handled, ledger, ticket);
    }
}

final class ApprovalJob {
    static void overdue(Escalation reminders, String approvalId) {
        reminders.remind(approvalId, "有一张审批单超时未处理", OnUnknown.ESCALATE, Duration.ofSeconds(30));
    }
}
```

`remind` 只管「发到没有」。要「发到了但十分钟没人处理再升级」，级与级之间隔的是业务时间，要把当前级别落库，由定时任务推进，不能用内存里的超时。

### 边界情况

- 空输入或 null：骨架没有处理，入口要校验单号和内容。
- 重复或重入：占位失败返回 `DUPLICATE`。
- 并发：靠记录表唯一键。
- 失败或超时后结果不明：按 `OnUnknown` 决定升级还是停下；迟到的成功记到 `late`。
- 数量或时间上限：级数固定，每级一次，单级超时加总时限。
- 长时间运行：进度只在内存里，进程中途退出会留下占位记录。业务里要有定时任务把超时的占位转人工。
- 线程：下一级在公共线程池上发起；查目标、记账慢的话给 `handleAsync` 传自己的线程池。`send` 本身不能阻塞，否则超时管不到它。
- 收尾或记账本身抛错：返回的结果以异常结束，占位记录留着，同样靠上一条的定时任务（骨架没有另行处理）。

### 和规格卡不一样的地方

- 框架不在级与级之间检查目标，也没有总预算和收尾动作。听规格卡，骨架已经补上。
- 框架不分错误种类，什么失败都换下一级。听本页规则 3：结果不明时重复有损失就停。
- 规格卡按错误种类决定从哪一级起步、每级可重试多次；这里从头试、每级一次。需要的话听规格卡补上。
- 规格卡 R6 和构建期规则要求总时限装得下各级单次时限之和，装不下的写明。本页只查每级超时大于零，总时限调用时才传，不比大小。听规格卡。
- 规格卡 R11、硬规则 9：结果不明后没查清，不得执行不可逆的级。本页在调用方声明重复可以接受时照样升级（规则 3）。照本页：只限提醒这类多发一条损失很小的事，扣款类用 `STOP`。
- 规格卡硬规则 8 要求级号和总时限起点落盘。本页进度只在内存里。照本页：中途退出的占位转人工，不接着走阶梯，不会从头再发；要接着走就听规格卡。
