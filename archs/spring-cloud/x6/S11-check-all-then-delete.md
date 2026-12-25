# 批量删外部资源：全部查过才动手（RabbitBindingCleaner）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 [`Z27-07`](cases/Z27-07.md)，部分

部分在哪：检查能全做完再动手，但落地是一次次独立的删除请求，没有一个切换点。

## 什么时候照它写

要对一批外部资源做删除、停用、下线，这些动作在别人的系统里，不能放进一个事务；其中任何一个还在用，就一个都别动。业务例子：注销商户，要删掉它在支付渠道的回调订阅和子账户，只要有一个子账户还有余额，就整单拒绝。
什么时候别用：改的是自己库里的数据、能一次提交，用[副本上改、校验后换](../../spring/x6/S11-stage-then-commit.md)。动作能撤销、失败要倒着退回，看 [X05](../x5/README.md)。

## 框架固定的流程

它清理某个消息流在 RabbitMQ 上留下的队列和交换机。先只收名单，不删：

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/admin/RabbitBindingCleaner.java:86-88 -->
```java
LinkedList<String> removedQueues = isJob ? null
		: findStreamQueues(client, uri, vhost, binderPrefix, entity);
List<String> removedExchanges = findExchanges(client, uri, vhost, binderPrefix, entity);
```

队列按名字前缀筛，筛出来的当场查：

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/admin/RabbitBindingCleaner.java:142-147 -->
```java
String queueNamePrefix = adjustPrefix(AbstractBinder.applyPrefix(binderPrefix, stream));
List<Map<String, Object>> queues = getQueues(client, uri, vhost);
return queues.stream()
	.filter(q -> ((String) q.get("name")).startsWith(queueNamePrefix))
	.map(q -> checkNoConsumers(q))
	.collect(Collectors.toCollection(LinkedList::new));
```

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/admin/RabbitBindingCleaner.java:170-175 -->
```java
private String checkNoConsumers(Map<String, Object> queue) {
	if ((Integer) queue.get("consumers") != 0) {
		throw new RabbitAdminException("Queue " + queue.get("name") + " is in use");
	}
	return (String) queue.get("name");
}
```

交换机查两件事：它指向的只能是同一前缀的队列；它自己不能是别处绑定的目的地。任何一项不过就抛异常，此时一个都还没删。

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/admin/RabbitBindingCleaner.java:180-196 -->
```java
List<String> exchangesToRemove = exchanges.stream()
		.filter(e -> ((String) e.get("name")).startsWith(exchangeNamePrefix))
		.map(e -> {
			List<Map<String, Object>> bindingsBySource =
					getBindingsBySource(client, uri, vhost, (String) e.get("name"));
			return Collections.singletonMap((String) e.get("name"), bindingsBySource);
		})
		.map(bindingsMap -> hasNoForeignBindings(bindingsMap, exchangeNamePrefix))
		.collect(Collectors.toList());
exchangesToRemove.stream()
		.map(exchange -> getExchangeBindingsByDestination(client, uri, vhost, exchange))
		.forEach(bindings -> {
			if (bindings.size() > 0) {
				throw new RabbitAdminException("Cannot delete exchange "
						+ bindings.get(0).get("destination") + "; it is a destination: " + bindings);
			}
		});
```

全过了才删，一个请求删一个。队列倒着删，注释说是为了部分成功后能重跑；交换机随后删。

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/admin/RabbitBindingCleaner.java:89-99 -->
```java
// Delete the queues in reverse order to enable re-running after a partial
// success.
// The queue search above starts with 0 and terminates on a not found.
if (removedQueues != null) {
	removedQueues.descendingIterator().forEachRemaining(q -> {
		deleteQueue(client, uri, vhost, q);
		if (logger.isDebugEnabled()) {
			logger.debug("deleted queue: " + q);
		}
	});
}
```

框架的取舍，自己写时都要补上：

- 第一个不合格的就抛异常，报错只说得出一处，改完一处再跑才看到下一处。
- 查和删是分开的请求，删的时候不再查一遍；查完之后的变化要自己防。
- 删到一半某个请求失败，异常直接上抛；要知道删到哪了得自己记。
- 匹配用的是「binder 前缀 + 实体名」，末尾自动补分隔符；实体名以 `*` 结尾时去掉星号、按裸前缀匹配，范围会大得多。

## 实现者写什么

不用写检查，两类检查写死在类里，调用方只管调 `clean`。接口 `BindingCleaner.clean(实体名, 是否作业)` 固定连本机管理端口和默认账号；要传管理地址、账号、vhost、binder 前缀，用这个类的重载。仓库里除测试外没有调用方。

## 写错了谁来拦

只有运行时的两类检查（消费者数、外来绑定），抛 `RabbitAdminException`。漏掉一种「还在用」的情形，没有任何东西提醒。自己写时把检查做成一个清单，启动时查清单不为空。

## 照着写

### 规则

1. 名单只按精确归属收（归属字段相等），商户号为空直接拒绝；只能按名字认时用「前缀加分隔符」。检查：商户 `M1` 的名单里没有 `M10` 的东西。
2. 全部查完才动第一个；检查只读；问题收齐一次报出；预览和执行走同一段代码。检查：第三项不合格时，删除接口一次都没被调用，报错列出全部问题。
3. 读不到、检查抛错，一律按不能删处理。检查：让查余额超时，结果是拒绝。
4. 收名单之前先把商户标成「注销中」，挡住新增资源和新交易；只有本次标的、且一个都没删，才退回原状态。检查：删过一部分的商户不会被改回正常。
5. 删每一个之前重查一次；对方有「无余额才删」这类条件删除接口就用它。检查：预览后进了一笔钱，停在那一项。（重查到删除之间仍有窗口，靠规则 4 和对方的条件删除收口）
6. 删除顺序固定，依赖别人的先删（回调订阅先于子账户），不取决于接口返回顺序。检查：打乱列表顺序，删除顺序不变。
7. 中途出错就停，返回已删和没删的清单；对方说「已经没有了」算删成；再调同一个入口续上，不做反向补偿。检查：第二个删除超时，再跑一次能删完。
8. 删完再列一次，空了才记「已注销」。检查：删除接口回了成功但东西还在，商户仍是「注销中」。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
enum Kind { SUBSCRIPTION, SUB_ACCOUNT }        // 规则 6：声明顺序就是删除顺序
record Item(Kind kind, String id, String owner) { }
class GoneException extends RuntimeException { }
interface Channel {
    List<Item> list(String merchantId);        // 要翻完所有页
    long balance(Item item);
    boolean hasPending(Item item);
    void delete(Item item);                    // 已经不存在时抛 GoneException
}
interface Merchants {
    /** 正常改成注销中返回 true；本来就是注销中返回 false；其他状态抛异常 */
    boolean beginClosing(String merchantId);
    void reopen(String merchantId);
    void markClosed(String merchantId);
}
interface Check { Optional<String> blocker(Item item); }   // 只读；返回不能删的原因
record Outcome(boolean closed, List<Item> deleted, List<Item> left, List<String> problems) { }
final class MerchantCloser {
    private final Channel channel;
    private final Merchants merchants;
    private final List<Check> checks;
    private final Set<String> running = ConcurrentHashMap.newKeySet();
    MerchantCloser(Channel channel, Merchants merchants, List<Check> checks) {
        if (checks.isEmpty()) throw new IllegalArgumentException("没有任何检查");
        this.channel = channel;
        this.merchants = merchants;
        this.checks = List.copyOf(checks);
    }
    private List<Item> collect(String merchantId) {
        // 规则 1：归属字段精确相等
        // 规则 6：按种类、再按 id 排
        return channel.list(merchantId).stream().filter(i -> merchantId.equals(i.owner()))
                .sorted(Comparator.comparing(Item::kind).thenComparing(Item::id)).toList();
    }
    private List<String> problems(Item item) {
        List<String> found = new ArrayList<>();
        for (Check c : checks) {
            try {
                c.blocker(item).ifPresent(why -> found.add(item.id() + "：" + why));
            } catch (RuntimeException e) {     // 规则 3：查不了就当不能删
                found.add(item.id() + "：检查失败 " + e.getClass().getSimpleName());
            }
        }
        return found;
    }
    /** 规则 2：预览和执行共用，只读 */
    List<String> preview(List<Item> items) {
        return items.stream().flatMap(i -> problems(i).stream()).toList();
    }
    /** 规则 2：只预览，不改任何状态；和执行用同一段检查 */
    List<String> dryRun(String merchantId) {
        if (merchantId == null || merchantId.isBlank()) throw new IllegalArgumentException("商户号为空");
        return preview(collect(merchantId));
    }
    Outcome close(String merchantId) {
        if (merchantId == null || merchantId.isBlank()) throw new IllegalArgumentException("商户号为空");
        if (!running.add(merchantId)) return new Outcome(false, List.of(), List.of(), List.of("正在处理"));
        try {
            // 规则 4：先挡住新增
            boolean fresh = merchants.beginClosing(merchantId);
            List<Item> items = List.of();
            List<String> found;
            try {
                items = collect(merchantId);
                found = preview(items);        // 规则 2：全部查完
            } catch (RuntimeException e) {     // 规则 3：名单都拿不到
                found = List.of("取名单失败 " + e.getClass().getSimpleName());
            }
            if (!found.isEmpty()) {
                if (fresh) merchants.reopen(merchantId);   // 规则 4：一个都没删才退回
                return new Outcome(false, List.of(), items, found);
            }
            return delete(merchantId, items);
        } finally {
            running.remove(merchantId);
        }
    }
    private Outcome delete(String merchantId, List<Item> items) {
        List<Item> done = new ArrayList<>();
        for (Item item : items) {
            List<String> now = problems(item); // 规则 5：删前重查
            if (!now.isEmpty()) return stopped(items, done, now);
            try {
                channel.delete(item);
            } catch (GoneException e) {
                // 规则 7：已经没有了，算删成
            } catch (RuntimeException e) {     // 规则 7：停下并交代清楚
                return stopped(items, done, List.of(item.id() + "：结果不明 " + e.getClass().getSimpleName()));
            }
            done.add(item);
        }
        List<Item> remain;
        try {
            remain = collect(merchantId);      // 规则 8：删完再列一次
        } catch (RuntimeException e) {
            return new Outcome(false, done, List.of(), List.of("复核失败，请重跑"));
        }
        if (!remain.isEmpty()) return new Outcome(false, done, remain, List.of("仍有资源，请重跑"));
        merchants.markClosed(merchantId);
        return new Outcome(true, done, List.of(), List.of());
    }
    private Outcome stopped(List<Item> all, List<Item> done, List<String> why) {
        return new Outcome(false, List.copyOf(done), all.subList(done.size(), all.size()), why);
    }
}
final class Wiring {   // 装配：检查清单在这里给全
    static MerchantCloser closer(Channel channel, Merchants merchants) {
        Check balance = i -> i.kind() == Kind.SUB_ACCOUNT && channel.balance(i) != 0
                ? Optional.of("还有余额") : Optional.empty();
        Check pending = i -> channel.hasPending(i) ? Optional.of("有在途交易") : Optional.empty();
        return new MerchantCloser(channel, merchants, List.of(balance, pending));
    }
}
final class CloseMerchantController {
    List<String> onPreview(MerchantCloser closer, String merchantId) {
        return closer.dryRun(merchantId);      // 空表表示现在可以注销
    }
    String onClose(MerchantCloser closer, String merchantId) {
        Outcome o = closer.close(merchantId);
        if (o.closed()) return "已注销";
        return "未完成，已删 " + o.deleted().size() + " 项：" + String.join("；", o.problems());
    }
}
```

### 边界情况

- 空输入：商户号为空抛错。名单为空算查过，直接记已注销；所以取名单失败必须抛异常，不能返回空表。
- 重复或重入：本进程内同一商户只跑一个；多实例要换成库里的认领，骨架没有处理。
- 并发：查后新增由「注销中」挡住；渠道那边自己变化（到账）靠删前重查，仍有窗口。
- 结果不明：停下不猜，重跑时重新取名单，删掉了的自然不在里面。
- 数量、时间：`Channel` 的实现要给每个请求设超时并翻页；资源成千上万时要放后台任务并记进度，骨架没有处理。
- 长时间停在「注销中」：业务里要有告警和续跑入口；进程中途退出后重调 `close` 即可，此时不会自动退回正常。

### 和规格卡不一样的地方

- 规格卡要求提交在一个点上切换、提交点之后不失败。外部删除做不到。业务代码**这里照本页**：全部查完再动手，失败停下、可续跑。能做到一次提交的数据仍听规格卡。
- 规格卡说放弃只丢副本。删除开始后没有放弃可言，只能往前续；需要能反悔的，先做「停用」，过观察期再删。
