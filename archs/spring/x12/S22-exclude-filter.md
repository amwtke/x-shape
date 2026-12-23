# 任一检查说不就停，带回原因（BeanRegistrationExcludeFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 `Z02-27`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

对每一个对象问一圈「要不要跳过」，各模块各管自己那部分，只要一个说跳过就跳过。没有前后处理，只要结论。
例子：下单前过黑名单、风控、限购几道检查，由不同团队开发，任一拒绝就不下单，并告诉用户为什么。批量结算前逐笔剔除是同一个形状。
别什么时候用：需要收尾（见 [带收尾的否决](S22-handler-interceptor.md)）；要把所有不通过原因一次列全（见 [全部问完](S22-collect-all.md)）；要改对象或自己调下一步。

分界：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。

## 框架固定的流程

先过框架内置的隐含规则，再挨个问过滤器：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactory.java:105-120 -->
```java
	private boolean isExcluded(RegisteredBean registeredBean) {
		if (isImplicitlyExcluded(registeredBean)) {
			return true;
		}
		for (BeanRegistrationExcludeFilter excludeFilter : this.excludeFilters) {
			if (excludeFilter.isExcludedFromAotProcessing(registeredBean)) {
				logger.trace(LogMessage.format(
						"Excluding registered bean '%s' from bean factory %s due to %s",
						registeredBean.getBeanName(),
						ObjectUtils.identityToString(registeredBean.getBeanFactory()),
						excludeFilter.getClass().getName()));
				return true;
			}
		}
		return false;
	}
```

读法：

- 第一个返回 `true` 就结束，后面的过滤器不再被问。
- 全部返回 `false`，或者一个过滤器都没有：不排除。
- 没有 `try`。过滤器抛错，这次 AOT 处理直接失败，不会当成「不排除」。
- 过滤器之间看不到彼此的结论，只能让结果更严，不能把别人排除掉的拉回来。

## 实现者写什么

接口一个方法：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanRegistrationExcludeFilter.java:18-29 -->
```java
@FunctionalInterface
public interface BeanRegistrationExcludeFilter {

	/**
	 * Return if the registered bean should be excluded from AOT processing and
	 * registration.
	 * @param registeredBean the registered bean
	 * @return if the registered bean should be excluded
	 */
	boolean isExcludedFromAotProcessing(RegisteredBean registeredBean);

}
```

框架主代码里没有自带实现。下面是框架测试里的实现（它同时实现了处理器接口和 `Ordered`）：

<!-- src: spring-beans/src/test/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactoryTests.java:209-213 -->
```java
		@Override
		public boolean isExcludedFromAotProcessing(RegisteredBean registeredBean) {
			this.registeredBean = registeredBean;
			return this.excluded;
		}
```

## 写错了谁来拦

有一条启动时检查：以 Bean 方式提供的过滤器，必须同时实现某个 AOT 处理器接口，否则构造时抛错。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactory.java:57-66 -->
```java
		this.aotProcessors = loader.load(BeanRegistrationAotProcessor.class);
		this.excludeFilters = loader.load(BeanRegistrationExcludeFilter.class);
		for (BeanRegistrationExcludeFilter excludeFilter : this.excludeFilters) {
			if (this.excludeFilters.getSource(excludeFilter) == Source.BEAN_FACTORY) {
				Assert.state(excludeFilter instanceof BeanRegistrationAotProcessor ||
						excludeFilter instanceof BeanFactoryInitializationAotProcessor,
						() -> "BeanRegistrationExcludeFilter bean of type %s must also implement an AOT processor interface"
								.formatted(excludeFilter.getClass().getName()));
			}
		}
```

其余没人拦：判断条件写得太宽，一批 Bean 静默不生成代码，只在 trace 日志里留名字。过滤器里做副作用（计数、写库）会不准，因为后面的不一定被问到。

## 照着写

查和占要分开：这一页的检查只读。库存可以做成一道只读检查，早点拒绝；它查过之后别人可能插进来，最后算数的还是后面的原子扣减。扣减处的拒绝用同一个名字 `stock`，同样记日志。要在检查时就把资源占住，改照 [带收尾的否决](S22-handler-interceptor.md)。

别的团队怎么加一道检查：

- 登记处和必需清单归拥有这个动作的团队（这里是下单团队）。
- 别的团队实现 `CheckModule`，给出名字、顺序号、检查器；装配处把模块收进列表。主流程不动。
- 清单就是装配处传入的模块列表。有依赖容器、想「声明一个就自动进链」，收集方式照 [按类型收集](../x2/S32-collect-by-type.md)。
- 和那一页拼着用时**听本页的裁决类型**：不用它的 `Optional<String>` 和 `SYSTEM_ERROR`，只借它的收集、排序、必需清单。

### 规则

1. 裁决是封闭类型：`Pass`，或带两栏的 `Reject`（给用户看的话术、内部原因）。不用布尔值、裸字符串、`null`。检查：检查器接口的返回类型是这个密封接口。
2. 合并规则只在钩子点写一次：首个拒绝即停。检查：主流程里没有任何检查器的类名，检查器之间不互读结论。
3. 检查器抛错或返回 `null` 按拒绝处理，给用户固定的话，日志带检查名和异常。检查：让一个检查器抛错，订单没建。
4. 每次拒绝（扣减处的也算）带回检查名和话术，内部原因只进 info 日志。检查：返回类型里没有内部原因；日志里有。检查名能不能原样给用户看由业务定，黑名单、风控一般只给话术。
5. 名字和顺序号在登记处给，启动时两样都查重。检查：顺序号填重，启动失败。
6. 必需清单和没人挂时的裁决都是钩子点的必填参数，没有隐含默认。必需的检查漏挂，启动失败。检查：拿掉风控模块，启动抛错。
7. 检查器只读：传进去的是不可变对象，不占资源、不写库。检查：检查器没有写接口可调。
8. 钩子放在不可逆动作之前，扣减用「条件更新」，不信任先前查到的值。检查：`reserve` 返回 `false` 时不建单，日志里有这次拒绝。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

// 规则 7：不可变
record Order(String id, String userId, String sku, int quantity) {}

// 规则 1：封闭类型；userMessage 给用户看，internalReason 只进日志
sealed interface Verdict {
    record Pass() implements Verdict {}
    record Reject(String userMessage, String internalReason) implements Verdict {
        public Reject {
            if (userMessage == null || userMessage.isBlank() || internalReason == null || internalReason.isBlank())
                throw new IllegalArgumentException("拒绝必须带话术和内部原因");
        }
    }
}

interface OrderCheck {
    Verdict check(Order order);
}

// 规则 5：名字和顺序号写在登记处
record Registration(String name, int order, OrderCheck check) {}

// 规则 4：返回值里没有内部原因
record Refusal(String checkName, String userMessage) {}

interface Log {
    void info(String message);

    void error(String message, Throwable cause);
}
final class CheckPoint {
    private final List<Registration> entries;
    private final Verdict onEmpty;
    private final Log log;
    CheckPoint(List<Registration> registrations, Set<String> required, Verdict onEmpty, Log log) {
        // 规则 6：缺省值必填
        this.onEmpty = Objects.requireNonNull(onEmpty);
        this.log = Objects.requireNonNull(log);
        Set<String> names = new HashSet<>();
        Set<Integer> orders = new HashSet<>();
        for (Registration r : registrations) {
            // 规则 5：查重
            if (!names.add(r.name())) throw new IllegalStateException("检查重名：" + r.name());
            if (!orders.add(r.order())) throw new IllegalStateException("顺序号重复：" + r.name());
        }
        // 规则 6：必需的检查漏挂，启动就失败
        Set<String> missing = new HashSet<>(required);
        missing.removeAll(names);
        if (!missing.isEmpty()) throw new IllegalStateException("缺少必需检查：" + missing);
        this.entries = registrations.stream()
                .sorted(Comparator.comparingInt(Registration::order))
                .toList();
        log.info("检查顺序：" + entries.stream().map(Registration::name).toList());
    }
    Optional<Refusal> firstRefusal(Order order) {
        if (entries.isEmpty()) {
            // 规则 6：空清单用声明的缺省值
            return onEmpty instanceof Verdict.Reject r
                    ? Optional.of(refuse(order, "(无检查)", r))
                    : Optional.empty();
        }
        for (Registration r : entries) {
            Verdict v;
            try {
                // 规则 3：null 当异常
                v = Objects.requireNonNull(r.check().check(order), "检查返回了 null");
            } catch (RuntimeException ex) {
                // 规则 3：出错按拒绝
                log.error("检查 " + r.name() + " 出错，订单 " + order.id(), ex);
                v = new Verdict.Reject("暂时无法完成校验，请稍后再试", "检查出错：" + ex);
            }
            // 规则 2：首个拒绝即停
            if (v instanceof Verdict.Reject reject) {
                return Optional.of(refuse(order, r.name(), reject));
            }
        }
        return Optional.empty();
    }
    Refusal refuse(Order order, String name, Verdict.Reject reject) {
        // 规则 4：内部原因只写在这里
        log.info("订单 " + order.id() + " 被 " + name + " 拒绝：" + reject.internalReason());
        return new Refusal(name, reject.userMessage());
    }
}
// 规则 7：检查器只拿得到查询接口，扣减在另一个接口上
interface StockQuery {
    int available(String sku);
}
interface Inventory {
    boolean reserve(String orderId, String sku, int quantity);
}
interface OrderStore {
    void save(Order order);
}
// work 里抛异常，整个事务回滚
interface Tx {
    <T> T inTransaction(Supplier<T> work);
}
final class PlaceOrderService {
    private final CheckPoint checks;
    private final Inventory inventory;
    private final OrderStore store;
    private final Tx tx;
    PlaceOrderService(CheckPoint checks, Inventory inventory, OrderStore store, Tx tx) {
        this.checks = checks;
        this.inventory = inventory;
        this.store = store;
        this.tx = tx;
    }
    Optional<Refusal> place(Order order) {
        Optional<Refusal> refusal = checks.firstRefusal(order);
        if (refusal.isPresent()) return refusal;
        // 规则 8：检查过了不等于扣得到，原子扣减；和落单同一个事务，落单失败库存跟着回滚
        return tx.inTransaction(() -> {
            if (!inventory.reserve(order.id(), order.sku(), order.quantity())) {
                // 规则 4、8：扣减处的拒绝走同一个记日志的出口
                return Optional.of(checks.refuse(order, "stock",
                        new Verdict.Reject("库存不足", "原子扣减失败 sku=" + order.sku())));
            }
            store.save(order);
            return Optional.empty();
        });
    }
}
// 别的团队的登记入口
interface CheckModule {
    List<Registration> registrations();
}
// 库存团队交来的模块；黑名单、风控团队各写一个同样的
record StockModule(StockQuery stock) implements CheckModule {
    public List<Registration> registrations() {
        OrderCheck check = o -> stock.available(o.sku()) >= o.quantity()
                ? new Verdict.Pass()
                : new Verdict.Reject("库存不足", "预查库存不足 sku=" + o.sku());
        // 规则 5：名字和顺序号
        return List.of(new Registration("stock", 30, check));
    }
}
final class Wiring {
    // 规则 6：必需清单归下单团队
    static final Set<String> REQUIRED = Set.of("blacklist", "stock", "risk");

    static CheckPoint orderChecks(List<CheckModule> modules, Log log) {
        return new CheckPoint(
                modules.stream().flatMap(m -> m.registrations().stream()).toList(),
                REQUIRED, new Verdict.Reject("下单校验未就绪", "没有挂任何检查"), log);
    }
}
```

### 边界情况

- 空清单：必需清单非空时启动就失败；必需清单为空的钩子点按声明的缺省值。订单为 `null`、数量不是正数：骨架没有处理，入口要先校验。
- 重复提交：检查可重跑（只读）；`reserve` 要按订单号幂等，骨架没有实现。第一次下单把库存扣完后，重发同一单会被 `stock` 预查挡住；要让重发拿到原结果，入口先按订单号查已有订单，骨架没有处理。
- 并发：清单不可变；超卖靠 `reserve` 的原子性挡住。
- 检查器很慢：骨架没有超时。调外部的检查器自己设超时，超时抛错即按拒绝。
- 抛 `Error`：不捕，整个请求失败。
- `save` 失败：和扣减在同一个事务里，一起回滚。库存在别的服务时事务管不到，要另加释放和核对，骨架没有处理。
- 被拒后要转人工：本页只有过与不过；加一个 `Review` 裁决时，同时写谁接手处置。

### 和规格卡不一样的地方

- 规格卡要求具名裁决枚举，Spring 用布尔值。**听规格卡**，不用布尔值。要带「这一次为什么」时规格卡用封闭类型，本页的密封接口就是这种写法。
- 空清单：规格卡让每个钩子点声明缺省值。**听规格卡**。Spring 这里「没有过滤器就是不排除」不要照搬；缺省该放行还是拒绝看业务，下单、开户这类写拒绝。另有必需的检查时，本页在缺省值之外加必需清单，漏挂启动失败：只挂了一部分时缺省值挡不住。
- 顺序号：规格卡要求显式且唯一、写在登记处。**听规格卡**，不学框架靠 `Ordered`、允许并列。
