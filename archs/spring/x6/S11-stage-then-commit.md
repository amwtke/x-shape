# 整体匹配成功才写请求属性（RequestModifyingPredicate）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 `Z27-03`，部分

部分在哪：只管内存里的一张请求属性表；做成这件事的基类是框架内部类，使用者自己写的条件得不到保护。

## 什么时候照它写

一串条件要边判边记东西，任何一条不过，记下的都得作废。业务例子：匹配优惠规则时顺手记下「用哪张券、减多少」，组合条件整体成立才写到订单上。
什么时候别用：判断本身不产生数据时用普通布尔组合。改动已经落到外部系统时丢弃副本没用，要用撤销。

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

1. 判断函数不改任何东西，返回「结论 + 待写内容」。检查：参数是只读视图。
2. 提交只有一个入口，并且写在不能被覆盖的方法里。检查：全库只有一处写目标对象。
3. 组合时后面的条件通过返回值看前面的待写内容，不通过共享对象。
4. 提交动作只做内存赋值，不做会失败的事。
5. 不留「直接改」的后门。框架的漏洞就在普通条件也能拿到可写的请求。

示意，已编译，未运行（Java）：

```text
record Outcome(boolean ok, Map<String, Object> writes) {
    static Outcome fail() { return new Outcome(false, Map.of()); }
}
interface Rule {
    Outcome check(Map<String, Object> view);          // 只读，不许改
    default Rule and(Rule next) {
        return view -> {
            Outcome a = check(view);
            if (!a.ok()) return Outcome.fail();
            Map<String, Object> staged = new HashMap<>(view);
            staged.putAll(a.writes());
            Outcome b = next.check(Collections.unmodifiableMap(staged));
            if (!b.ok()) return Outcome.fail();
            Map<String, Object> all = new HashMap<>(a.writes());
            all.putAll(b.writes());
            return new Outcome(true, all);
        };
    }
}
// order 只能由一个线程持有；并发时由调用方加锁或比对版本
static boolean apply(Rule rule, Map<String, Object> order) {
    Outcome o = rule.check(Collections.unmodifiableMap(order));
    if (o.ok()) order.putAll(o.writes());             // 唯一提交点
    return o.ok();
}
```

和规格卡不一样的地方：

- 没有单独的整体校验步骤：匹配成功本身就是校验通过。
- 没有写锁、版本和旧状态回收。一个请求的属性表默认只有一条流程在改（推断）。
- 嵌套路由提交时是先清空原表再整表写入（`RouterFunctions.java:1335-1336`），两步之间不是原子的。
