# 先在原实例重试，不行换一个实例（RetryLoadBalancerInterceptor）

[← 返回](README.md) · [规格卡](../../../shapes/S12-escalation-ladder.md) · 实例 [`Z02-10`](cases/Z02-10.md)，部分 · [直接看「照着写」](#照着写)

贴合是部分：级写死为两级（原实例、换实例），不能登记新手段，每级只有次数没有时限。

## 什么时候照它写

同一个服务部署了多个实例，某一个出问题时换一个通常就好。业务例子：下单时向库存服务查可用量、预占库存，这台超时了换另一台。
地址是配置里写死的几个（主备接入点、几个网关地址）、不在原地址重试的，也照本页写：原地重试次数设 0，换的次数缺省取地址数减 1、业务另有上限时取较小的，仍要有总时限和「全都不通」的结论。不通的地址要先摘掉、后台探通了再放回，接上 [定时探活](../x16/S37-active-probe.md)，两页怎么拼看那一页的「一起用时」。

什么时候别用：只有一个地址，改用 [瞬时故障退避重试](../../spring/x7/S44-retry-with-backoff.md)；换的是不同办法（换通道、转人工），改用 [换下一种](../../spring/x7/S12-transport-fallback.md)；下游整体不健康，先 [熔断](S45-circuit-breaker-fallback.md)。

## 框架固定的流程

拦截器用重试模板包住「挑实例、发请求」。上下文里有实例就沿用；被清空了才重新挑，并把上一个告诉挑选器。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/loadbalancer/RetryLoadBalancerInterceptor.java:92-104 -->
```java
if (serviceInstance == null) {
	if (LOG.isDebugEnabled()) {
		LOG.debug("Service instance retrieved from LoadBalancedRetryContext: was null. "
				+ "Reattempting service instance selection");
	}
	ServiceInstance previousServiceInstance = null;
	if (context instanceof LoadBalancedRetryContext lbContext) {
		previousServiceInstance = lbContext.getPreviousServiceInstance();
	}
	DefaultRequest<RetryableRequestContext> lbRequest = new DefaultRequest<>(
			new RetryableRequestContext(previousServiceInstance, new RequestData(request), hint));
	supportedLifecycleProcessors.forEach(lifecycle -> lifecycle.onStart(lbRequest));
	serviceInstance = loadBalancer.choose(serviceName, lbRequest);
```

返回的状态码在可重试清单里，就读出响应体、关掉响应，抛异常进下一轮：

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/loadbalancer/RetryLoadBalancerInterceptor.java:124-134 -->
```java
ClientHttpResponse response = loadBalancer.execute(serviceName, finalServiceInstance, lbRequest);
int statusCode = response.getStatusCode().value();
if (retryPolicy != null && retryPolicy.retryableStatusCode(statusCode)) {
	if (LOG.isDebugEnabled()) {
		LOG.debug(String.format("Retrying on status code: %d", statusCode));
	}
	byte[] bodyCopy = StreamUtils.copyToByteArray(response.getBody());
	response.close();
	throw new ClientHttpResponseStatusCodeException(serviceName, response, bodyCopy);
}
return response;
```

记一次失败时决定档位：原实例次数用完就清零、换实例次数加一、把实例置空；换实例也超了就标记耗尽。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/blocking/retry/BlockingLoadBalancedRetryPolicy.java:68-87 -->
```java
@Override
public void registerThrowable(LoadBalancedRetryContext context, Throwable throwable) {
	if (!canRetrySameServer(context) && canRetry(context)) {
		// Reset same server since we are moving to a new ServiceInstance
		sameServerCount = 0;
		nextServerCount++;
		if (!canRetryNextServer(context)) {
			context.setExhaustedOnly();
		}
		else {
			// We want the service instance to be set by
			// `RetryLoadBalancerInterceptor`
			// in order to get the entire data of the request
			context.setServiceInstance(null);
		}
	}
	else {
		sameServerCount++;
	}
}
```

所以最多发 `(原实例重试数+1) × (换实例数+1)` 次。缺省是原实例 0、换实例 1，也就是两次。默认不等待；服务发现场景下默认会避开上一个实例，只剩它一个时照样选它。

## 实现者写什么

多数情况只改配置：两个次数、可重试状态码（缺省为空）、可重试异常（缺省是读写异常和超时）。要退避、监听就自己给 `LoadBalancedRetryFactory`。模板这样装：

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/loadbalancer/RetryLoadBalancerInterceptor.java:146-161 -->
```java
private RetryTemplate createRetryTemplate(String serviceName, HttpRequest request,
		@Nullable LoadBalancedRetryPolicy retryPolicy) {
	RetryTemplate template = new RetryTemplate();
	BackOffPolicy backOffPolicy = lbRetryFactory.createBackOffPolicy(serviceName);
	template.setBackOffPolicy(backOffPolicy == null ? new NoBackOffPolicy() : backOffPolicy);
	template.setThrowLastExceptionOnExhausted(true);
	RetryListener[] retryListeners = lbRetryFactory.createRetryListeners(serviceName);
	if (retryListeners != null && retryListeners.length != 0) {
		template.setListeners(retryListeners);
	}
	LoadBalancerProperties properties = loadBalancerFactory.getProperties(serviceName);
	boolean retryEnabled = properties == null || properties.getRetry().isEnabled();
	template.setRetryPolicy(!retryEnabled || retryPolicy == null ? new NeverRetryPolicy()
			: new InterceptorRetryPolicy(request, retryPolicy, loadBalancer, serviceName));
	return template;
}
```

## 写错了谁来拦

这条阻塞式路径上，缺省只有读请求会重试；写请求要显式打开「所有操作都重试」，打开后框架不检查能不能重做：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/blocking/retry/BlockingLoadBalancedRetryPolicy.java:46-55 -->
```java
public boolean canRetry(LoadBalancedRetryContext context) {
	HttpMethod method = context.getRequest().getMethod();
	return HttpMethod.GET.equals(method) || HttpMethod.QUERY.equals(method)
			|| properties.getRetry().isRetryOnAllOperations();
}

@Override
public boolean canRetrySameServer(LoadBalancedRetryContext context) {
	return sameServerCount < properties.getRetry().getMaxRetriesOnSameServiceInstance() && canRetry(context);
}
```

下面这些没人拦：

- 没有总时限。总耗时约等于次数乘单次超时，单次超时要在 HTTP 客户端上配。
- 不配退避就是立刻重发。
- 只有一个实例时，「换实例」还是打到它。
- 外层再套重试或网关也在重试，次数是相乘的。

## 照着写

### 规则

1. 只有两类请求能重发：读，或者带业务幂等键且对方按键去重的写。**写请求换地址之前，各地址必须共用同一份去重记录（或者对方按请求号全局去重）**；做不到的，结果不明后不换地址，最多查到没这笔单以后用原请求号重发给同一个地址。检查：不共用时超时后只发给过一个地址。
2. 错分三种。**换下一个**：确定没做（连不上、对方明说忙没受理）。**直接报**：对方明确回绝（参数错、库存不足、余额不足），换地址也是同样结果。**结果不明**：发出去了没等到回话、连接中途断、认不出的异常；「忙」的返回如果对方不保证没受理，也算这一种。检查：库存不足只调一次，连接被拒换下一个。
3. 写请求先记单再发：发之前按请求号落库记一笔「未结」，每次发之前记下发给哪个地址。记单时一起记下请求内容的指纹（决定是不是同一笔的字段：这里是商品和数量，扣款是金额和账户）。同一请求号、指纹相同再进来按记录回答，不另发一轮；指纹不同直接报错，不回上一次的结果，原单不动。检查：发到一半杀进程，重启后查得到这笔单和发给了谁；同单号改数量再提交得到错误。
4. 结果不明后不直接换地址重发，先查单。向谁查：刚发给的那个地址；各地址共用记录时，它不通可以问别的；被摘掉的地址也照样能查。查到办成或回绝，就记这个结论。查到没有这笔单、且共用去重记录，用**原请求号**重发（查不到之后原请求仍可能迟到，靠同一个号挡住）。不共用记录时查无此单，只能用原请求号重发给**同一个**地址，之后这笔请求不再换。查到处理中、查单也不通：保持未结、告警，由定时任务接着查，**不当失败也不当成功**。定时任务动手前先原子认领这笔单。检查：超时后查到已办成，只发过一次；两台同时补查，只有一台动手。
5. 换地址时排除本次已经试过的；没有别的可换就结束，不原地硬打。有主备（配置里的先后就是优先级）按顺序试；只是几个对等地址时打乱或轮转，免得流量全压第一个。对方回「忙」且保证没受理的地址，不占换地址的名额：它什么都没做，占了名额，前面几个一直忙时后面好的地址永远轮不到；总调用仍受地址个数和总时限限制。检查：三个地址时，换两次打到三个不同的；上限换一次、前两个一直忙时，第三个照样试到。
6. 原地次数、换的次数、总时限、单次超时都显式给值并校验。换的次数缺省取地址数减 1，业务另有上限（比如最多再试 1 个）时取两者较小的；剩余时间不够就不发；两次之间退避加抖动。检查：地址全挂住，整体按时结束。
7. 结论只有四种：成了、做不成、没做成（含「全都不通」和没有可用地址）、不知道。「不知道」过一次，后面连不上也不能改回「没做」。检查：清单为空返回「没做成」；超时后拒绝连接仍是「不知道」。
8. 整条链路只在一层重试。检查：网关和客户端不同时开（不在骨架里）。

### 骨架

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `StockClient` 的 `reserve`、`send`、`timeout`、`pause` | 1、2、5、6、7 | 不能 |
| `Journal`、`lookUp`、`recheck`、`Found`、`State`、`KeyReused` | 3、4 | 只有读请求时省：`reserve` 直接走 `send`，`send` 里记发送那行删掉，结果不明那支不查单、直接换下一个 |
| `sharedDedup`、`resendTargets` | 1、4 | 对方承诺共用去重记录时省（固定当 `true`） |
| `Busy` 和 `onlyBusy` | 2、5 | 对方没有「忙且保证没受理」的回话时省 |
| `Registry` | 5（名单从哪来） | 地址写死时省：`StockClient` 直接拿 `List<Instance>` |
| `Ladder` | 6 | 能省：参数做成 `StockClient` 的字段，校验搬进它的构造器 |
| `Alarm` | 4、7 | 不能（可换成自己的告警） |
| `Wiring`、`PlaceOrder` | 6 给值；示范调用 | 能省：换成自己的装配和调用方；有写请求时定时调 `recheck` 不能丢 |

示意，已编译（Java 21）。用内存记单和假对方跑过：办成、回绝、连不上换下一个、全都不通、超时后查到已办成、超时后查无此单重发（共用记录换地址，不共用只发同一个）、记单后和发出后中断的补查收尾、同号两个线程同时进来、同号改数量报错、前两个地址忙时第三个仍试到、地址全挂住按总时限结束。真实网络、落库、多台机器没有跑。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;

enum Outcome { DONE, REJECTED, NOT_DONE, UNKNOWN }
enum State { OPEN, DONE, REJECTED, NOT_DONE }              // 单子的状态，OPEN 是未结
enum Found { DONE, REJECTED, PROCESSING, NOT_FOUND }       // 查单的回答

class NotDone extends Exception {}       // 规则 2：连不上，确定没做，换下一个
class Busy extends NotDone {}            // 规则 2：对方明说忙、没受理，换下一个
class Rejected extends Exception {}      // 规则 2：明确回绝，直接报
class Unsure extends Exception {}        // 规则 2：结果不明
class KeyReused extends IllegalStateException {          // 规则 3：同号不同内容
    KeyReused(String key) { super("请求号 " + key + " 已用于内容不同的请求"); }
}

record Instance(String id, String url) {}
record Request(String key, String sku, int count) {
    String fingerprint() { return sku + "|" + count; }   // 规则 3：决定是不是同一笔的字段
}

interface Registry {
    List<Instance> instances(String service);   // 现在可以接新请求的
    List<Instance> known(String service);       // 全部地址（含摘掉的），查单用
}

interface Stock {   // 都按 timeout 结束
    void reserve(Instance at, Request r, Duration timeout) throws NotDone, Rejected, Unsure;
    Found query(Instance at, String key, Duration timeout) throws NotDone, Unsure;
}

interface Journal {     // 规则 3：落库，进程重启后还在
    /**
     * 原子。规则 3：记过且指纹和 r.fingerprint() 不同（不论状态）：抛 KeyReused，什么都不改。
     * 没记过、或上次是 NOT_DONE：记成 OPEN、记下指纹和当前时间、清掉发送记录，返回空（归本次处理）。否则返回现状。
     */
    Optional<State> open(Request r);
    void sending(String key, String instanceId);
    List<String> sentTo(String key);            // 按发送先后
    void settle(String key, State result);      // 只从 OPEN 改
    List<Request> openOlderThan(Duration age);
    /** 原子。仍是 OPEN 且超过 age 没人认领过：时间记成现在，返回 true。 */
    boolean claim(String key, Duration age);
}

interface Alarm { void raise(String key, String why); }

record Ladder(int sameRetries, int nextInstances, boolean inOrder,
              Duration budget, Duration callTimeout, Duration pause) {
    Ladder {                                      // 规则 6：启动时校验
        if (sameRetries < 0 || nextInstances < 0 || !budget.isPositive()
                || !callTimeout.isPositive() || pause.toMillis() < 2)
            throw new IllegalArgumentException("重试阶梯配置不合法");
    }
}

/** sharedDedup：各地址共用去重记录，对方书面承诺才填 true。 */
record StockClient(Registry registry, Stock stock, Journal journal, Alarm alarm,
                   Ladder ladder, boolean sharedDedup) {

    Outcome reserve(String orderId, String sku, int count) {
        if (orderId == null || orderId.isBlank() || sku == null || sku.isBlank() || count <= 0)
            throw new IllegalArgumentException("预占参数不对");
        Request r = new Request("reserve-" + orderId + "-" + sku, sku, count);  // 规则 1：换地址不换号
        Optional<State> before = journal.open(r);                              // 规则 3
        if (before.isPresent()) return switch (before.get()) {
            case DONE -> Outcome.DONE;
            case REJECTED -> Outcome.REJECTED;
            case NOT_DONE -> Outcome.NOT_DONE;
            case OPEN -> Outcome.UNKNOWN;          // 别人正在办或还没查清
        };
        return finish(r, send(r, candidates(), deadline(), false));
    }

    /** 定时调。只捡早就该结束的未结单。 */
    void recheck() {
        Duration stale = ladder.budget().multipliedBy(2);
        for (Request r : journal.openOlderThan(stale)) {
            try {
                if (!journal.claim(r.key(), stale)) continue;  // 规则 4：名单可能过时，别台也在扫
                if (journal.sentTo(r.key()).isEmpty()) {       // 记了单还没发进程就没了
                    journal.settle(r.key(), State.NOT_DONE);
                    continue;
                }
                long deadline = deadline();
                Found found = lookUp(r.key(), deadline);       // 规则 4
                finish(r, found == Found.DONE ? Outcome.DONE
                        : found == Found.REJECTED ? Outcome.REJECTED
                        : found == Found.NOT_FOUND ? send(r, resendTargets(r.key()), deadline, true)
                        : Outcome.UNKNOWN);
            } catch (Throwable e) {                             // Error 抛出去，后面的单就没人查了
                alarm.raise(r.key(), "补查出错 " + e);
            }
        }
    }

    private List<Instance> candidates() {
        List<Instance> list = new ArrayList<>(registry.instances("stock"));  // 快照
        if (!ladder.inOrder()) Collections.shuffle(list);                    // 规则 5
        return list;
    }

    private List<Instance> resendTargets(String key) {     // 规则 1、4：不共用记录只能发回原地址
        if (sharedDedup) return candidates();
        String last = journal.sentTo(key).getLast();
        return new ArrayList<>(registry.known("stock").stream().filter(i -> i.id().equals(last)).toList());
    }

    private Outcome send(Request r, List<Instance> left, long deadline, boolean unsure) {
        if (left.isEmpty()) alarm.raise(r.key(), "没有可用地址");            // 规则 7：空了往下落
        int used = 0;                                          // 占掉的地址名额
        while (used <= ladder.nextInstances() && !left.isEmpty()) {
            Instance at = left.removeFirst();                  // 规则 5：试过的不再选
            boolean onlyBusy = true;
            for (int again = 0; again <= ladder.sameRetries(); again++) {
                Duration timeout = timeout(deadline);          // 规则 6
                if (timeout == null) return gaveUp(unsure);
                journal.sending(r.key(), at.id());             // 规则 3：发之前记
                try {
                    stock.reserve(at, r, timeout);
                    return Outcome.DONE;
                } catch (Rejected e) {                         // 规则 2：直接报
                    return unsure ? Outcome.UNKNOWN : Outcome.REJECTED;
                } catch (Busy e) {
                    // 规则 2、5：忙、没受理，不占名额
                } catch (NotDone e) {
                    onlyBusy = false;                          // 规则 2：没做，往下走
                } catch (Unsure | RuntimeException e) {
                    onlyBusy = false;
                    Found found = lookUp(r.key(), deadline);   // 规则 4：先查单
                    if (found == Found.DONE) return Outcome.DONE;
                    if (found == Found.REJECTED) return Outcome.REJECTED;
                    if (found != Found.NOT_FOUND) return Outcome.UNKNOWN;    // 规则 4
                    if (!sharedDedup) left.clear();            // 规则 1：只能原地再发，不换地址
                    unsure = true;                             // 规则 7：记住，不再改回
                }
                boolean more = again < ladder.sameRetries()
                        || (!left.isEmpty() && (onlyBusy || used < ladder.nextInstances()));
                if (more && !pause(deadline)) return gaveUp(unsure);
            }
            if (!onlyBusy) used++;                             // 规则 5
        }
        return gaveUp(unsure);
    }

    private Found lookUp(String key, long deadline) {      // 规则 4：null 表示问不出来
        List<String> sent = journal.sentTo(key);
        if (sent.isEmpty()) return null;
        String last = sent.getLast();
        List<Instance> ask = new ArrayList<>(registry.known("stock"));
        if (!sharedDedup) ask.removeIf(i -> !i.id().equals(last));
        ask.sort(Comparator.comparing((Instance i) -> !i.id().equals(last)));
        for (Instance at : ask) {
            Duration timeout = timeout(deadline);
            if (timeout == null) break;
            try {
                return stock.query(at, key, timeout);
            } catch (NotDone | Unsure | RuntimeException e) {
                // 问下一个
            }
        }
        return null;
    }

    private Outcome finish(Request r, Outcome result) {
        switch (result) {
            case DONE -> journal.settle(r.key(), State.DONE);
            case REJECTED -> journal.settle(r.key(), State.REJECTED);
            case NOT_DONE -> journal.settle(r.key(), State.NOT_DONE);
            case UNKNOWN -> alarm.raise(r.key(), "结果不明，挂起待查");   // 规则 4：保持未结
        }
        return result;
    }

    private static Outcome gaveUp(boolean unsure) {      // 规则 7
        return unsure ? Outcome.UNKNOWN : Outcome.NOT_DONE;
    }

    private long deadline() { return System.nanoTime() + ladder.budget().toNanos(); }

    private Duration timeout(long deadline) {            // 规则 6：剩多少用多少，没了返回 null
        Duration remain = Duration.ofNanos(deadline - System.nanoTime());
        if (!remain.isPositive()) return null;
        return remain.compareTo(ladder.callTimeout()) < 0 ? remain : ladder.callTimeout();
    }

    private boolean pause(long deadline) {               // 规则 6：退避加抖动
        long base = ladder.pause().toMillis();
        long sleep = base + ThreadLocalRandom.current().nextLong(base / 2);
        if (sleep * 1_000_000 >= deadline - System.nanoTime()) return false;
        try {
            Thread.sleep(sleep);
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }
}

final class Wiring {
    static StockClient stockClient(Registry registry, Stock stock, Journal journal, Alarm alarm,
                                   ScheduledExecutorService timer) {
        Ladder ladder = new Ladder(1, 1, false,       // 规则 5：实例对等，打乱
                Duration.ofSeconds(3), Duration.ofSeconds(1), Duration.ofMillis(100));
        StockClient client = new StockClient(registry, stock, journal, alarm, ladder, true);
        timer.scheduleWithFixedDelay(() -> {
            try { client.recheck(); }
            catch (Throwable e) { alarm.raise("recheck", e.toString()); }  // 抛出去定时任务会停
        }, 30, 30, TimeUnit.SECONDS);
        return client;
    }
}

/** 调用方：下单。没有明确成功就不让订单往下走。 */
final class PlaceOrder {
    static String place(StockClient client, String orderId, String sku, int count) {
        return switch (client.reserve(orderId, sku, count)) {
            case DONE -> "已下单";
            case REJECTED -> "库存不足";
            case NOT_DONE -> "系统繁忙，请稍后再试";
            case UNKNOWN -> "处理中，稍后核对";       // 订单停在这，等补查的结论
        };
    }
}
```

### 边界情况

- 空输入或 null：单号、商品为空或数量不大于零直接抛参数错。
- 读请求：不用记单查单，超时直接换下一个。骨架只写了写请求。
- 重复或重入：同一请求号再进来按记录回答；上次是「没做成」可以重新办。两个同时进来，只有一个去发，另一个得到「不知道」。请求号不含数量，同单号改数量会抛 `KeyReused`：这是调用方的错，不当「处理中」；确实要改就换请求号。
- 并发：`StockClient` 自己没有可变状态；`Journal` 的 `open`、`claim`、`settle` 要靠数据库唯一键和条件更新做成原子的。多台机器同时补查靠 `claim` 分开；认领过期后仍可能重叠，靠对方按号去重。
- 失败或超时后结果不明：按规则 4 查单；查不清的留在未结并告警。告警多次没结论要有人处理，骨架没有做升级。结果不明后重发又被回绝，仍记「不知道」。
- 进程中途被杀：记单后还没发，补查记「没做成」；发出后没记结果，补查先查单。`Journal` 或 `Alarm` 自己出错时 `reserve` 会抛异常，调用方按「不知道」处理。
- 补查重发可能离下单很久：订单已取消的不该再占，业务里要在取消时一并处理（骨架没有处理）。
- 查单之后：订单怎么从「处理中」走到成功或取消，要业务按单子的结论回写（骨架没有处理）。
- 数量或时间上限：两级次数加总时限；单次超时靠 `Stock` 实现遵守。未结单很多时补查要分批（骨架没有处理）。
- 长时间运行：进程中途退出靠未结单找回；预占应带过期时间（骨架没有处理）。
- 只有一个地址：原地次数用完就结束。
- 地址一直忙：不占名额，每笔仍会先碰它；忙的回话很慢时会吃掉总时限，后面的地址可能来不及试。

### 和规格卡不一样的地方

- 规格卡要求有总时限、单次时限和收尾动作，框架只有次数。听规格卡，骨架用总时限、单次超时和 `Outcome` 补上。
- 框架对写请求要么全不重试、要么全重试。这里照本页规则 1、4：按接口能不能去重来定，结果不明先查单。
- 规格卡的级可以任意登记，框架固定两级。只要换实例就照本页；还有第三种手段时听规格卡，写成阶梯列表。
- 规格卡要求总时限装得下各级的次数、单次时限和间隔，装不下的要写明哪几级可能走不到。`Wiring` 里最多 4 次各 1 秒加间隔约 4.45 秒（还没算查单），总时限只有 3 秒，原地址一挂住，换地址那一级可能轮不到。听规格卡：调大总时限，或写明。
- 规格卡 R6、硬规则 8：已试次数和总时限起点要落盘，重启不清零。本页补查重发时两样都从头算。听规格卡：跟记单一起落库。
- 规格卡 R11：结果不明后，只答「查无此单」不算没办成。本页各地址共用去重记录时，查无此单就换地址重发。照本页：请求号没换，记录是共用的，原请求晚到也只办一次。
