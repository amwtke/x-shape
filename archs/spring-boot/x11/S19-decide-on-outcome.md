# 明细先攒着，结局出来再决定发不发（DeferredLinesWriter）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z21-15`](cases/Z21-15.md)，部分

## 什么时候照它写

过程里的明细平时太吵，只有失败时才需要。业务例子：一笔支付要走风控、扣款、记账几步，每步的请求摘要先攒着；支付失败整份打到日志，成功就丢掉。

别用的时候：明细无论成败都要留（审计、对账），直接落库。要在提交成功后发消息，看[事务提交后才发消息](../../spring/x11/S19-transactional-event-listener.md)。

## 框架固定的流程

测试里每个请求结束都会产出一份打印内容。开了「只在失败时打印」后，写出器换成一个只往本线程缓冲里加行的包装：

<!-- src: module/spring-boot-webmvc-test/src/main/java/org/springframework/boot/webmvc/test/autoconfigure/SpringBootMockMvcBuilderCustomizer.java:229-251 -->
```java
static class DeferredLinesWriter implements LinesWriter {

	private static final String BEAN_NAME = DeferredLinesWriter.class.getName();

	private final LinesWriter delegate;

	private final ThreadLocal<List<String>> lines = ThreadLocal.withInitial(ArrayList::new);

	DeferredLinesWriter(WebApplicationContext context, LinesWriter delegate) {
		Assert.state(context instanceof ConfigurableApplicationContext,
				"A ConfigurableApplicationContext is required for printOnlyOnFailure");
		((ConfigurableApplicationContext) context).getBeanFactory().registerSingleton(BEAN_NAME, this);
		this.delegate = delegate;
	}

	@Override
	public void write(List<String> lines) {
		this.lines.get().addAll(lines);
	}

	void writeDeferredResult() {
		this.delegate.write(this.lines.get());
	}
```

测试方法结束时，监听器按有没有异常决定写不写，然后清掉：

<!-- src: module/spring-boot-webmvc-test/src/main/java/org/springframework/boot/webmvc/test/autoconfigure/MockMvcPrintOnlyOnFailureTestExecutionListener.java:26-36 -->
```java
@Override
public void afterTestMethod(TestContext testContext) throws Exception {
	DeferredLinesWriter writer = DeferredLinesWriter.get(testContext.getApplicationContext());
	if (writer != null) {
		if (testContext.getTestException() != null) {
			writer.writeDeferredResult();
		}
		writer.clear();
	}

}
```

清就是把本线程的缓冲整个拿掉：

<!-- src: module/spring-boot-webmvc-test/src/main/java/org/springframework/boot/webmvc/test/autoconfigure/SpringBootMockMvcBuilderCustomizer.java:262-264 -->
```java
void clear() {
	this.lines.remove();
}
```

自己写时要多做三件事：

- **清空放在 `finally` 里**，写出失败也要清。
- 缓冲设条数和长度上限。
- 缓冲跟着操作对象走，当参数传。按线程分的缓冲，别的线程记的行在结束时看不到。

## 实现者写什么

只给「往哪写」（标准输出或日志）和开关。打开开关时，包装层在这里套上：

<!-- src: module/spring-boot-webmvc-test/src/main/java/org/springframework/boot/webmvc/test/autoconfigure/SpringBootMockMvcBuilderCustomizer.java:92-101 -->
```java
private @Nullable ResultHandler getPrintHandler() {
	LinesWriter writer = getLinesWriter();
	if (writer == null) {
		return null;
	}
	if (this.printOnlyOnFailure) {
		writer = new DeferredLinesWriter(this.context, writer);
	}
	return new LinesWritingResultHandler(writer);
}
```

## 写错了谁来拦

应用上下文类型不对时构造就失败（`Assert.state`，见上面第一段代码）。监听器找不到写出器时什么都不做，不报错。

## 照着写

### 规则

1. 过程里只追加到本次操作自己的缓冲，不往外发。检查：成功路径上日志里没有明细。
2. 缓冲有条数和单条长度上限，超了丢最早的并计数，发出时写明丢了几条。检查：记超量的行，输出首行有丢弃数。
3. 结局在一个固定的地方判：正常返回算成功，抛任何东西算失败。检查：业务代码里没有自己调「发出」。
4. 不管成败、不管发出时有没有抛错，缓冲都作废（在 `finally` 里）。检查：让发出抛错，下一次操作看不到上一次的行。
5. 缓冲跟着操作对象走，当参数传，不放线程变量；结束后再写就报错。检查：代码里没有 `ThreadLocal`。
6. 发出明细失败不能盖掉原来的业务异常。检查：让日志端抛错，调用方拿到的仍是原异常。
7. 秘密值进缓冲前就遮掉。检查：缓冲里查不到卡号全文。

### 骨架

示意，已编译；主路径和一条失败路径跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

/** 一次操作的明细缓冲。 */
final class Trail {
    private static final int MAX_CHARS = 500;
    private final int maxLines;
    private final ArrayDeque<String> lines = new ArrayDeque<>();
    private long dropped;
    private boolean closed;

    Trail(int maxLines) { this.maxLines = maxLines; }

    synchronized void add(String line) {                  // 规则 1：只追加
        if (closed) throw new IllegalStateException("这次操作已经结束，不能再记");   // 规则 5
        String s = String.valueOf(line);
        if (s.length() > MAX_CHARS) s = s.substring(0, MAX_CHARS) + "…";   // 规则 2
        if (lines.size() == maxLines) { lines.removeFirst(); dropped++; }  // 规则 2
        lines.addLast(s);
    }
    synchronized List<String> close() {
        closed = true;
        List<String> out = new ArrayList<>(lines.size() + 1);
        if (dropped > 0) out.add("（更早的 " + dropped + " 条已丢弃）");   // 规则 2
        out.addAll(lines);
        lines.clear();                                    // 规则 4
        return out;
    }
}

/** 装配：发到哪儿、上限多少，启动时定。 */
final class FailureTrails {
    private final int maxLines;
    private final BiConsumer<String, List<String>> sink;
    FailureTrails(int maxLines, BiConsumer<String, List<String>> sink) {
        if (maxLines < 1) throw new IllegalArgumentException("maxLines 必须大于 0");
        this.maxLines = maxLines;
        this.sink = Objects.requireNonNull(sink);
    }
    /** 规则 3：成败只在这里判。 */
    <T> T run(String operationId, Function<Trail, T> work) {
        Trail trail = new Trail(maxLines);                // 规则 5：一次一个
        boolean ok = false;
        Throwable failure = null;
        try {
            T result = work.apply(trail);
            ok = true;
            return result;
        } catch (RuntimeException | Error e) {
            failure = e;
            throw e;
        } finally {
            List<String> lines = trail.close();           // 规则 4：成败都作废
            if (!ok) emit(operationId, lines, failure);
        }
    }
    private void emit(String id, List<String> lines, Throwable failure) {
        try {
            sink.accept(id, lines);
        } catch (Throwable e) {                           // 规则 6：不盖掉原异常
            if (failure != null && failure != e) failure.addSuppressed(e);
            System.getLogger("trail").log(System.Logger.Level.ERROR, "明细发不出去 " + id, e);
        }
    }
}

interface PayGateway { String charge(String cardNo, long cents); }

/** 装配。 */
final class Assembly {
    static PaymentService payments(PayGateway gateway) {
        System.Logger log = System.getLogger("trail");
        FailureTrails trails = new FailureTrails(100, (id, lines) ->
                log.log(System.Logger.Level.ERROR, id + " 失败前的明细\n" + String.join("\n", lines)));
        return new PaymentService(trails, gateway);
    }
}

/** 调用方。 */
final class PaymentService {
    private final FailureTrails trails;
    private final PayGateway gateway;
    PaymentService(FailureTrails trails, PayGateway gateway) { this.trails = trails; this.gateway = gateway; }

    String pay(String orderId, String cardNo, long cents) {
        Objects.requireNonNull(orderId, "orderId");
        return trails.run(orderId, trail -> {
            trail.add("扣款请求 card=" + mask(cardNo) + " cents=" + cents);   // 规则 7
            String receipt = gateway.charge(cardNo, cents);
            trail.add("扣款返回 " + receipt);
            return receipt;
        });
    }
    private static String mask(String cardNo) {           // 规则 7
        return cardNo == null || cardNo.length() < 8 ? "****" : "****" + cardNo.substring(cardNo.length() - 4);
    }
}
```

### 边界情况

- 空输入：订单号为 null 直接抛；卡号为 null 遮成 `****`。
- 重复或重入：每次 `run` 一个新缓冲，嵌套调用互不影响，内层失败各发各的。
- 并发：缓冲的方法加锁，同一操作分给几个线程记也可以；要在它们结束后才算结局。
- 失败或结果不明：超时抛异常按失败处理，明细发出；钱扣没扣要另查单，这里不管。
- 上限：条数和单条长度有限。并发操作很多时总内存是两者乘上在途数。
- 长时间运行和重启：缓冲在内存里，进程崩了明细就没了。
- 正常返回但业务上算失败（返回「拒绝」）：骨架按成功处理。要发就在业务里抛异常或让 `run` 再收一个判断函数。

### 和规格卡不一样的地方

- 规格卡要求记录失败不丢、可重试。这里记的是排错明细，发不出去就算了，只告警。这里照本页。
- 规格卡要求边界在定义里声明。本页只有一个边界「操作结束」，写死在 `run` 里。效果一样，照本页。
- 规格卡现在要求积压超了同步兑现或落盘（第 2 节、R7）。这里超了丢最早的并计数，明细只为排错，照本页。
