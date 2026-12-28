# 发响应头之前统一补做（`beforeCommit`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z23-14`](cases/Z23-14.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

多处代码都想在结果「定稿发出」前最后改一次。先各自登记，由唯一的提交点按登记顺序做完，再发出。

例子：审批单提交的响应发出前，盖流水号、写操作痕迹、保存会话。

什么时候别用：动作必须无论成败都执行（释放资源、停表），这里前一个失败后面全跳过。要等数据库提交的，看[事务提交后才发消息](S19-transactional-event-listener.md)。

## 框架固定的流程

登记只是入列：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:145-148 -->
```java
@Override
public void beforeCommit(Supplier<? extends Mono<Void>> action) {
	this.commitActions.add(action);
}
```

提交点：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:218-249 -->
```java
protected Mono<Void> doCommit(@Nullable Supplier<? extends Mono<Void>> writeAction) {
	Flux<Void> allActions = Flux.empty();
	if (this.state.compareAndSet(State.NEW, State.COMMITTING)) {
		if (!this.commitActions.isEmpty()) {
			allActions = Flux.concat(Flux.fromIterable(this.commitActions).map(Supplier::get))
					.doOnError(ex -> {
						if (this.state.compareAndSet(State.COMMITTING, State.COMMIT_ACTION_FAILED)) {
							getHeaders().clearContentHeaders();
						}
					});
		}
	}
	else if (this.state.compareAndSet(State.COMMIT_ACTION_FAILED, State.COMMITTING)) {
		// Skip commit actions
	}
	else {
		return Mono.empty();
	}

	allActions = allActions.concatWith(Mono.fromRunnable(() -> {
		applyStatusCode();
		applyHeaders();
		applyCookies();
		this.state.set(State.COMMITTED);
	}));

	if (writeAction != null) {
		allActions = allActions.concatWith(writeAction.get());
	}

	return allActions.then();
}
```

读法：

- 状态机 `NEW → COMMITTING → COMMITTED`，用 CAS 保证只提交一次。
- 动作用 `concat` 串行。全部成功才写状态码、响应头、Cookie，再写正文。
- **任一动作出错，后面的动作全部跳过**，状态记 `COMMIT_ACTION_FAILED`。
- 重新提交（例如写错误页）时**所有动作都不再执行**。排在后面、从没跑过的也不会跑。

## 实现者写什么

登记一个返回 `Mono` 的动作。会话管理器是这样用的：

<!-- src: spring-web/src/main/java/org/springframework/web/server/session/DefaultWebSessionManager.java:74-78 -->
```java
public Mono<WebSession> getSession(ServerWebExchange exchange) {
	return Mono.defer(() -> retrieveSession(exchange)
			.switchIfEmpty(createWebSession())
			.doOnNext(session -> exchange.getResponse().beforeCommit(() -> save(exchange, session))));
}
```

## 写错了谁来拦

没有检查，只有约定。

| 写错 | 结果 |
|---|---|
| 提交后才登记 | 照样入列，永远不执行，不报错 |
| 某个动作抛错 | 后面的（可能包括会话保存）跳过；清掉内容头 |
| 动作返回永不结束的 `Mono` | 响应一直发不出去 |
| 调 `setComplete()` 却不订阅返回值 | 调用时状态已变为 `COMMITTING`，之后的提交返回空（按代码推断） |
| 动作执行中途被取消 | 状态停在 `COMMITTING`，不能再提交（按代码推断） |

加 Cookie 是少数会拦的：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:128-131 -->
```java
if (this.state.get() == State.COMMITTED) {
	throw new IllegalStateException("Can't add the cookie " + cookie +
			"because the HTTP response has already been committed");
}
```

## 照着写

### 规则

1. 只能在发送开始前登记；之后登记直接报错。检查：迟到的登记抛异常。
2. 一个响应只发一次。检查：第二次 `send` 返回失败，动作不重跑。
3. 每个动作声明必需或可选。必需的失败就不发正文；可选的失败只记日志。检查：可选动作抛错时响应照发。
4. 有先后依赖的步骤合成一个动作，不靠登记顺序。检查：打乱装配顺序结果不变。
5. 每个动作有超时。检查：动作永不结束时响应在超时后失败。
6. 失败后发错误响应不重跑动作，也不能当排在后面的已经做过。检查：错误路径里没有依赖动作结果的代码。
7. 必须执行的清理挂在发送结果上，不做成提交前动作。检查：发送失败时锁照样释放。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

enum Need { REQUIRED, OPTIONAL }
record Hook(String name, Need need, java.util.function.Supplier<CompletionStage<Void>> action) {}
interface Contributor { Hook hookFor(String approvalId); }
interface Transport { void send(String body); }

final class Outgoing {
    private static final System.Logger LOG = System.getLogger("outgoing");
    private enum State { OPEN, COMMITTING, FAILED, SENT }
    private final List<Hook> hooks = new ArrayList<>();
    private final Transport transport;
    private State state = State.OPEN;
    Outgoing(Transport transport) { this.transport = transport; }

    synchronized void beforeSend(Hook hook) {
        if (state != State.OPEN) throw new IllegalStateException("已开始发送: " + hook.name()); // 规则 1
        hooks.add(hook);
    }
    synchronized CompletionStage<Void> send(String body) {
        if (state != State.OPEN) return CompletableFuture.failedFuture(new IllegalStateException("重复发送")); // 规则 2
        state = State.COMMITTING;
        CompletionStage<Void> chain = CompletableFuture.completedFuture(null);
        for (Hook hook : hooks) chain = chain.thenCompose(x -> run(hook));
        return chain.thenRun(() -> transport.send(body))
                .whenComplete((x, ex) -> finish(ex == null ? State.SENT : State.FAILED));
    }
    synchronized void sendError(String body) {
        if (state != State.FAILED) throw new IllegalStateException("当前不能发错误响应: " + state);
        state = State.SENT;
        transport.send(body);                         // 规则 6：不重跑任何动作
    }
    private synchronized void finish(State next) { state = next; }
    private CompletionStage<Void> run(Hook hook) {
        CompletableFuture<Void> f;
        try { f = hook.action().get().toCompletableFuture().copy(); }
        catch (RuntimeException ex) { f = CompletableFuture.failedFuture(ex); }
        // 规则 5：只是不再等，底层任务没有取消。超时发生在 JDK 全局唯一的定时线程上，要换线程再往下走
        f = f.orTimeout(3, TimeUnit.SECONDS).whenCompleteAsync((x, e) -> {});
        if (hook.need() == Need.REQUIRED) return f;   // 规则 3
        return f.exceptionally(ex -> {                // 规则 3
            LOG.log(System.Logger.Level.WARNING, "可选动作失败 " + hook.name(), ex);
            return null;
        });
    }
}

final class Pipeline {                                // 装配：动作来源在启动时定下
    private final List<Contributor> contributors;
    Pipeline(List<Contributor> contributors) {
        if (contributors.isEmpty()) throw new IllegalStateException("动作清单不完整");
        this.contributors = List.copyOf(contributors);
    }
    Outgoing open(String approvalId, Transport transport) {
        Outgoing out = new Outgoing(transport);
        contributors.forEach(c -> out.beforeSend(c.hookFor(approvalId)));
        return out;
    }
}

interface Audit { String nextSerial(String approvalId); void write(String approvalId, String serial); }
final class SerialAndAudit implements Contributor {
    private final Audit audit;
    SerialAndAudit(Audit audit) { this.audit = audit; }
    public Hook hookFor(String id) {
        // 规则 4：痕迹要用流水号，两步合成一个动作
        return new Hook("serial-audit", Need.REQUIRED,
                () -> CompletableFuture.runAsync(() -> audit.write(id, audit.nextSerial(id))));
    }
}

interface Locks { AutoCloseable lock(String approvalId) throws Exception; }
final class SubmitEndpoint {                          // 调用方
    private final Pipeline pipeline;
    private final Locks locks;
    SubmitEndpoint(Pipeline pipeline, Locks locks) { this.pipeline = pipeline; this.locks = locks; }
    CompletionStage<Void> submit(String approvalId, Transport transport) throws Exception {
        Objects.requireNonNull(approvalId);
        Outgoing out = pipeline.open(approvalId, transport);
        AutoCloseable lock = locks.lock(approvalId);   // 从这里到 send 之间不要插可能抛错的代码，否则锁漏掉
        return out.send("{\"status\":\"SUBMITTED\"}")
                .whenComplete((x, ex) -> {
                    try { if (ex != null) out.sendError("{\"status\":\"FAILED\"}"); }
                    finally { release(lock); }        // 规则 7
                });
    }
    private void release(AutoCloseable lock) {
        try { lock.close(); }
        catch (Exception ex) { throw new IllegalStateException("释放失败", ex); }
    }
}
```

### 边界情况

- 空的审批单号：调用方拒绝。没有任何动作：装配时报错。
- 重复发送：规则 2。并发登记和发送：方法加锁，发送开始后登记报错。
- 超时或结果不明：超时的动作可能仍在后台跑完，动作要能重复执行。
- 数量上限：动作数由装配清单固定。
- 请求被取消：骨架没有处理，状态会停在 `COMMITTING`，业务里要在取消回调里释放资源。
- 正文写到一半失败：骨架仍会尝试发错误响应，真实传输层要能识别「已经写过」。

### 和规格卡不一样的地方

- 规格卡要求处理函数抛错时记录保留、可重试。框架失败后剩下的动作直接丢。**这里照本页**：响应是一次性的，过了这次没有下一个边界。必须做到的事改用发件箱。
- 规格卡要求提交后再登记要么拒绝要么处理。框架静默收下；骨架拒绝，听规格卡。
- 框架不分必需和可选。骨架加了这一项，是本页的做法，不是框架行为。
- 规格卡现在要求请求线程上的收尾装得进请求留给它的时间，装配时就查（R13、硬规则 8）。骨架只给每个动作 3 秒超时，动作串着跑，总时间随个数翻倍，没有求和检查。听规格卡。
