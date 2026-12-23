# 整体匹配成功才写请求属性（RequestModifyingPredicate）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 `Z27-03`，部分 · [直接看「照着写」](#照着写)

部分在哪：只管内存里的一张请求属性表；做成这件事的基类是框架内部类，使用者自己写的条件得不到保护。

## 什么时候照它写

一串条件要边判边记东西，任何一条不过，记下的都得作废。业务例子：匹配优惠规则时顺手记下「用哪张券、减多少」，组合条件整体成立才写到订单上。
什么时候别用：判断本身不产生数据时用普通布尔组合。改动已经落到外部系统时丢弃副本没用，改用 [X05 步骤链与撤销](../x5/README.md)。

## 框架固定的流程

`test()` 是 `final` 的：子类只返回「真假 + 待执行的修改」，只有为真才执行修改。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RequestPredicates.java:496-506 -->
```java
@Override
public final boolean test(ServerRequest request) {
	Result result = testInternal(request);
	boolean value = result.value();
	if (value) {
		result.modifyAttributes(request.attributes());
	}
	return value;
}

protected abstract Result testInternal(ServerRequest request);
```

`and` 组合时，右边要能看到左边的结果，但左边还不能落地。做法是给右边一个请求副本；两边都过，才把两份修改合起来交出去。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RequestPredicates.java:1043-1064 -->
```java
Result leftResult = this.leftModifying.testInternal(request);
if (!leftResult.value()) {
	return leftResult;
}
// ensure that attributes (and uri variables) set in left and available in right
ServerRequest rightRequest;
if (leftResult.modifiesAttributes()) {
	Map<String, Object> leftAttributes = new LinkedHashMap<>(2);
	leftResult.modifyAttributes(leftAttributes);
	rightRequest = new ExtendedAttributesServerRequestWrapper(request, leftAttributes);
}
else {
	rightRequest = request;
}
Result rightResult = this.rightModifying.testInternal(rightRequest);
if (!rightResult.value()) {
	return rightResult;
}
return Result.of(true, attributes -> {
	leftResult.modifyAttributes(attributes);
	rightResult.modifyAttributes(attributes);
});
```

副本的 `put`、`putAll` 只进新的那张表，原表不动（`remove`、`clear` 仍会删到原表）：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RequestPredicates.java:1404-1411 -->
```java
public ExtendedAttributesServerRequestWrapper(ServerRequest delegate, Map<String, Object> newAttributes) {
	super(delegate);
	Assert.notNull(newAttributes, "NewAttributes must not be null");
	Map<String, Object> oldAttributes = delegate.attributes();
	this.attributes = CollectionUtils.compositeMap(newAttributes, oldAttributes, newAttributes::put,
			newAttributes::putAll);
}

```

嵌套路由再用一次同样的手法：按路径嵌套时，子树在副本上匹配，匹配到了才写回原请求。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RouterFunctions.java:1327-1338 -->
```java
return this.routerFunction.route(nestedRequest).doOnNext(match -> {
	if (nestedRequest != serverRequest) {
		// new attributes map from nestedRequest.attributes() can be composed of
		// the old attributes, which means clearing the old attributes will
		// remove those values from new attributes as well
		// so let's make a copy
		Map<String, Object> newAttributes = new LinkedHashMap<>(nestedRequest.attributes());
		Map<String, Object> oldAttributes = serverRequest.attributes();
		oldAttributes.clear();
		oldAttributes.putAll(newAttributes);
	}
});
```

## 实现者写什么

框架自带的路径条件：匹配时什么都不写，把写入装进一个闭包带回去。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RequestPredicates.java:644-649 -->
```java
if (info != null) {
	return Result.of(true, attributes -> modifyAttributes(attributes, request, info.getUriVariables()));
}
else {
	return Result.of(false);
}
```

## 写错了谁来拦

编译器只管类型。使用者写的普通条件和别的条件组合时会被包成下面这样，它在 `test()` 里干了什么，框架看不见：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/server/RequestPredicates.java:486-491 -->
```java
return new RequestModifyingPredicate() {
	@Override
	protected Result testInternal(ServerRequest request) {
		return Result.of(requestPredicate.test(request));
	}
};
```

所以（从代码看）：

- 自定义条件直接改 `request.attributes()`，写入发生在判断当时；写到原请求上的，后面失败也不回退。
- 同一个条件放在 `and` 右边且左边有修改时，它写进副本，成功了也会丢。左边没有修改时，它又直接写原请求。行为随位置变，没有任何提示。
- `or` 左边失败后直接试右边（`RequestPredicates.java:1169-1177`），左边直接写的脏数据右边看得到。

MVC 版结构相同（`webmvc` 的 `RequestPredicates.java:476` 起），基类是私有的。

## 照着写

### 规则

1. 条件只拿只读视图，返回「结论 + 待写内容」，不改任何东西，也不调写库、发消息的接口。检查：条件的入参改不动；不存在「返回布尔、顺手改订单」的第二种条件接口。（不调外部写接口靠评审）
2. 组合时，后面的条件只从副本上看前面的待写内容；没通过的那一支，待写内容整个丢掉。检查：组合代码里不出现对订单的写入。
3. 提交前对整个新状态再做一次整体校验。检查：每条条件各自通过、合起来超限的用例被拒绝。
4. 预览和提交走同一段计算代码，提交时重新算，不收预览结果；上次算出来的键先清掉再算。检查：提交方法的参数里没有待写内容；条件不再成立后提交，旧优惠被删掉。
5. 提交带基线版本，版本变了返回 `STALE`，不覆盖。检查：预览后别人改过订单，提交得到 `STALE`。
6. 写订单只有一个出口，是一次整体替换；替换成功后不再抛业务异常。检查：全库只有一处写订单。
7. 通知只在替换成功后发，发失败只记录。检查：被拒绝的用例零通知；通知抛异常时新订单仍生效。
8. 条件清单在启动时查：不为空、名字不重复。检查：违反时启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

// 不可变订单。attrs 不许有 null 键和 null 值；Map.copyOf 是浅拷贝，值也要用不可变类型
record Order(String id, long version, long totalCents, Map<String, Object> attrs) {
    Order { attrs = Map.copyOf(attrs); }
    Order with(Map<String, Object> writes) {
        Map<String, Object> m = new HashMap<>(attrs);
        m.putAll(writes);
        return new Order(id, version, totalCents, m);
    }
    Order without(Set<String> keys) {
        Map<String, Object> m = new HashMap<>(attrs);
        m.keySet().removeAll(keys);
        return new Order(id, version, totalCents, m);
    }
}
record Outcome(boolean ok, Map<String, Object> writes) {
    Outcome { writes = Map.copyOf(writes); }
    static Outcome fail() { return new Outcome(false, Map.of()); }
    static Outcome pass(Map<String, Object> writes) { return new Outcome(true, writes); }
}
// 规则 1：只有这一种条件接口，入参是不可变的订单
interface Rule {
    String name();
    Outcome check(Order view);

    default Rule and(Rule next) {
        return named(name() + "&" + next.name(), view -> {
            Outcome a = check(view);
            if (!a.ok()) return Outcome.fail();
            // 规则 2：右边看的是副本，原订单没动
            Outcome b = next.check(view.with(a.writes()));
            if (!b.ok()) return Outcome.fail();
            Map<String, Object> all = new HashMap<>(a.writes());
            all.putAll(b.writes());
            return Outcome.pass(all);
        });
    }
    default Rule or(Rule other) {
        return named(name() + "|" + other.name(), view -> {
            Outcome a = check(view);
            return a.ok() ? a : other.check(view);   // 规则 2：失败一支的写入随返回值丢掉
        });
    }
    static Rule named(String name, Function<Order, Outcome> body) {
        return new Rule() {
            public String name() { return name; }
            public Outcome check(Order view) { return body.apply(view); }
        };
    }
}
enum Status { APPLIED, UNCHANGED, REJECTED, STALE, NOT_FOUND }
record Result(Status status, long version) {}

final class PromotionService {
    private final ConcurrentMap<String, Order> orders;
    private final List<Rule> rules;
    private final Set<String> computedKeys;       // 由条件算出来的键，每次从头算
    private final Predicate<Order> wholeCheck;
    private final Consumer<Order> notifier;

    PromotionService(ConcurrentMap<String, Order> orders, List<Rule> rules, Set<String> computedKeys,
                     Predicate<Order> wholeCheck, Consumer<Order> notifier) {
        if (rules.isEmpty()) throw new IllegalStateException("没有任何优惠条件");  // 规则 8：启动时查清单
        Set<String> names = new HashSet<>();
        for (Rule r : rules) if (!names.add(r.name())) throw new IllegalStateException("条件重名: " + r.name());
        this.orders = orders;
        this.rules = List.copyOf(rules);
        this.computedKeys = Set.copyOf(computedKeys);
        this.wholeCheck = Objects.requireNonNull(wholeCheck);
        this.notifier = Objects.requireNonNull(notifier);
    }

    private Optional<Order> draft(Order base) {      // 规则 4：预览和提交都只走这里
        Order next = base.without(computedKeys);     // 规则 4：不再成立的旧优惠不能留下
        for (Rule r : rules) {                       // 清单里每条是一个独立优惠，不成立就跳过
            Outcome o = r.check(next);
            if (!o.ok()) continue;
            if (!computedKeys.containsAll(o.writes().keySet()))
                throw new IllegalStateException("条件写了没登记的键: " + r.name());
            next = next.with(o.writes());
        }
        // 规则 3：对整个新状态校验
        return wholeCheck.test(next) ? Optional.of(next) : Optional.empty();
    }

    Optional<Order> preview(String orderId) {
        return Optional.ofNullable(orders.get(orderId)).flatMap(this::draft);
    }

    Result commit(String orderId, long baseVersion) {   // 规则 4：只收订单号和基线版本，重新计算
        Order base = orders.get(orderId);
        if (base == null) return new Result(Status.NOT_FOUND, -1);
        if (base.version() != baseVersion) return new Result(Status.STALE, base.version());  // 规则 5
        Optional<Order> draft = draft(base);
        if (draft.isEmpty()) return new Result(Status.REJECTED, base.version());
        if (draft.get().attrs().equals(base.attrs())) return new Result(Status.UNCHANGED, base.version());
        Order next = new Order(base.id(), base.version() + 1, base.totalCents(), draft.get().attrs());
        // 规则 6：唯一提交点；落数据库时是 update ... where id=? and version=?
        if (!orders.replace(orderId, base, next)) return new Result(Status.STALE, baseVersion);
        // 规则 7：提交后才通知，失败只记录
        try {
            notifier.accept(next);
        } catch (RuntimeException e) {
            System.getLogger("promo").log(System.Logger.Level.ERROR, "通知失败 " + orderId, e);
        }
        return new Result(Status.APPLIED, next.version());
    }
}

final class Checkout {
    public static void main(String[] args) {
        // 装配和调用方
        ConcurrentMap<String, Order> orders = new ConcurrentHashMap<>();
        orders.put("o1", new Order("o1", 1, 20_000, Map.of()));
        Rule big = Rule.named("满200", v -> v.totalCents() >= 20_000
                ? Outcome.pass(Map.of("fullCut", 2_000L)) : Outcome.fail());
        Rule coupon = Rule.named("用券", v -> v.attrs().containsKey("fullCut")
                ? Outcome.pass(Map.of("couponCut", 500L)) : Outcome.fail());
        PromotionService service = new PromotionService(orders, List.of(big.and(coupon)),
                Set.of("fullCut", "couponCut"),
                o -> (long) o.attrs().getOrDefault("fullCut", 0L)
                        + (long) o.attrs().getOrDefault("couponCut", 0L) <= o.totalCents() / 5,
                o -> System.out.println("订单已改 " + o.id()));
        Order shown = service.preview("o1").orElseThrow();   // 展示给用户，版本是基线版本
        Result r = service.commit("o1", shown.version());    // 用户点确认
        if (r.status() == Status.STALE) System.out.println("订单变了，请重新预览");
    }
}
```

### 边界情况

- 订单号不存在：返回 `NOT_FOUND`。订单号为 null、待写内容里有 null：直接抛异常，发生在提交点之前，订单没变。
- 条件抛异常：异常传给调用方，订单没变。
- 重复提交：第二次带的旧版本得到 `STALE`；带新版本重算结果相同，得到 `UNCHANGED`，不加版本、不通知。
- 条件不再成立：`computedKeys` 里的键每次先清掉再算，旧优惠会删掉。人工填的、别处写的属性不要登记进去。
- 条件读时间或外部数据：版本没变，提交结果也可能和预览不同。要求“所见即所得”的，骨架没有处理，业务里要比对两次结果。
- 并发：`replace` 比对旧值，两个提交只有一个成功。`STALE` 要不要自动重算由业务定；要用户确认的场景别自动重试。
- 超时后结果不明：内存版不涉及。落数据库后提交超时，要按订单号查版本和内容再决定，骨架没有处理。
- 提交后、通知前进程没了：通知会丢。一条都不许丢时，把待发通知和订单写进同一个数据库事务（发件箱），骨架没有处理。
- 数量和时间上限：不涉及，条件清单在启动时固定。条件里调慢接口要自己设超时。

### 和规格卡不一样的地方

- 框架没有单独的整体校验步骤，匹配成功就算通过。业务代码听规格卡：保留 `wholeCheck`。
- 框架没有版本比对，也没有「只预览」入口；嵌套路由提交时先清空原表再整表写入（`RouterFunctions.java:1335-1336`），不是原子的。业务代码听规格卡：带版本，一次整体替换。
- 规格卡是「复制一份草稿，往草稿上改」，框架是「条件返回待写内容，引擎来写」。条件要边判边组合时，这里照本页：没通过的分支不用清理，丢掉返回值就行。
