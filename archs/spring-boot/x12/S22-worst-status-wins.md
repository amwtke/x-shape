# 各部件报状态，取最差的当总状态（StatusAggregator）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z16-05`](cases/Z16-05.md)，部分；[`Z18-17`](cases/Z18-17.md)，部分

## 什么时候照它写

**健康检查接口直接照 [S01](../x1/S01-health-check-template.md)，这里只看汇总规则。** 摘不摘流量也按那页：不看总状态，只看本机项（把这台摘掉，请求到别的机器上会好的那种）；共用依赖坏了总状态照实报，但不摘。

照本页写的是：几个子状态合成一个总状态，按次序表取最差的。
业务例子：订单由支付、发货、开票三个子状态汇总成订单总状态。
什么时候别用：任何一个拒绝就要当场拦下（用 [首个拒绝即停](../../spring/x12/S22-exclude-filter.md)）；任一赞成就行（用 [任一赞成](S22-any-yes-or-default.md)）。

## 框架固定的流程

组合节点递归问子节点，没有任何子结果的节点直接不返回：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HealthEndpointSupport.java:153-170 -->
```java
	private @Nullable D getAggregateDescriptor(ApiVersion apiVersion, HealthEndpointGroup group, String name,
			Contributor<H, D> contributor, boolean showComponents, boolean showDetails,
			@Nullable Set<String> groupNames) {
		String prefix = (StringUtils.hasText(name)) ? name + "/" : "";
		Map<String, D> descriptors = new LinkedHashMap<>();
		for (Contributor.Child<H, D> child : contributor) {
			String childName = child.name();
			D descriptor = getDescriptor(apiVersion, group, prefix + childName, child.contributor(), showComponents,
					showDetails, null);
			if (descriptor != null) {
				descriptors.put(childName, descriptor);
			}
		}
		if (descriptors.isEmpty()) {
			return null;
		}
		return aggregateDescriptors(apiVersion, descriptors, group.getStatusAggregator(), showComponents, groupNames);
	}
```

聚合器先把次序表里没有的状态滤掉，再取最靠前的；一个都不剩就是 `UNKNOWN`：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/SimpleStatusAggregator.java:61-72 -->
```java
	@Override
	public Status getAggregateStatus(Set<Status> statuses) {
		return statuses.stream().filter(this::contains).min(this.comparator).orElse(Status.UNKNOWN);
	}

	private boolean contains(Status status) {
		return this.order.contains(getUniformCode(status));
	}

	private int orderIndex(Status status) {
		return this.order.indexOf(getUniformCode(status));
	}
```

读法：

- 自定义状态 `FATAL` 没写进次序表，和 `UP` 放一起，结果是 `UP`。
- 比较状态名时忽略大小写和符号（`out-of-service` 等于 `OUT_OF_SERVICE`）。
- 默认次序是 `DOWN, OUT_OF_SERVICE, UP, UNKNOWN`（`Status.java:58`），`UNKNOWN` 比 `UP` 轻，混在一起时总状态是 `UP`。
- 转成 HTTP 码时默认只有 `DOWN`、`OUT_OF_SERVICE` 是 503，其余（含 `UNKNOWN`）是 200。

gRPC 那一套同形，转成服务状态时没列出的状态算 `SERVING`：

<!-- src: module/spring-boot-grpc-server/src/main/java/org/springframework/boot/grpc/server/health/SimpleServingStatusMapper.java:42-46 -->
```java
	@Override
	public ServingStatus getServingStatus(Status status) {
		String code = getUniformCode(status.getCode());
		return this.mappings.getOrDefault(code, ServingStatus.SERVING);
	}
```

## 实现者写什么

每个部件只报自己的一个状态，不看别人的。要加自定义状态，同时把它放进次序表。

## 写错了谁来拦

次序表不做校验，拼错的状态名、漏写的状态都没人报。HTTP 健康分组和 gRPC 服务在启动时查点名的部件是否存在（可关）。

## 照着写

### 规则

1. 次序表只在一处定义，从最差到最好；各子项声明的取值和缺省值都要在表内。检查：声明 `REFUNDED` 而表里没有，启动失败。
2. 运行时出现表外的值或 `null`，按最差算并记日志，不丢。检查：发货报 `Done`（大小写不对），总状态是 `FAILED`。
3. 应有的子项没有记录，按构造时给定的值算，这个值必填；子项清单不能空。检查：开票还没有记录，总状态不是 `DONE`。
4. 「还不知道」排得比「成功」差。检查：一个 `UNKNOWN` 两个 `DONE`，总状态是 `UNKNOWN`。
5. 总状态每次从子状态现算，不单独存、不手工改。检查：改一个子状态，下次读总状态跟着变。
6. 后续动作只认明确的好状态。检查：除 `DONE` 外都不关单。
7. 拿总状态去改数据时带上版本号，一步更新。检查：读完之后子状态变了，关单失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Rollup(String overall, Map<String, String> parts) {
    // 规则 6：只认明确的好状态
    boolean done() { return "DONE".equals(overall); }
}

final class StatusRollup {
    private final List<String> order;                  // 从最差到最好
    private final Set<String> expected;
    private final String whenMissing;

    StatusRollup(List<String> order, Map<String, Set<String>> declared, String whenMissing) {
        this.order = List.copyOf(order);
        this.expected = new TreeSet<>(declared.keySet());
        this.whenMissing = whenMissing;
        // 规则 1：启动时查次序表、声明的取值、缺省值
        if (this.order.isEmpty() || new HashSet<>(this.order).size() != this.order.size())
            throw new IllegalStateException("次序表为空或有重复：" + order);
        declared.values().forEach(values -> values.forEach(this::requireListed));
        // 规则 3：缺省值必填，子项清单不能空
        requireListed(whenMissing);
        if (expected.isEmpty()) throw new IllegalStateException("没有子项");
        System.getLogger("rollup").log(System.Logger.Level.INFO,
                "子项 " + expected + "；次序 " + order + "；缺记录算 " + whenMissing);
    }

    private void requireListed(String status) {
        if (status == null || !order.contains(status)) throw new IllegalStateException("次序表外的状态：" + status);
    }

    Rollup of(Map<String, String> reported) {
        Set<String> names = new TreeSet<>(expected);
        names.addAll(reported.keySet());               // 规则 2：多出来的子项也算，不丢
        Map<String, String> parts = new LinkedHashMap<>();
        for (String name : names) {
            String status = reported.containsKey(name) ? reported.get(name) : whenMissing;   // 规则 3
            // 规则 2：表外或 null 按最差算
            if (status == null || !order.contains(status)) {
                System.getLogger("rollup").log(System.Logger.Level.WARNING, name + " 是次序表外的状态：" + status);
                status = order.getFirst();
            }
            parts.put(name, status);
        }
        // 规则 4、5：现算，取次序最靠前的
        String overall = Collections.min(parts.values(), Comparator.comparingInt(order::indexOf));
        return new Rollup(overall, Collections.unmodifiableMap(parts));
    }
}

record OrderParts(long version, Map<String, String> statuses) {}

interface OrderStore {
    OrderParts load(String orderId);
    boolean closeIfVersion(String orderId, long version);   // UPDATE ... WHERE version = ?
}

final class OrderService {
    private final OrderStore store;
    private final StatusRollup rollup;

    OrderService(OrderStore store) {
        this.store = store;
        Set<String> common = Set.of("FAILED", "UNKNOWN", "PENDING", "DONE");
        // 装配。规则 4：UNKNOWN 排在 DONE 前面
        this.rollup = new StatusRollup(List.of("FAILED", "UNKNOWN", "PENDING", "DONE"),
                Map.of("payment", common, "shipping", common, "invoice", common), "PENDING");
    }

    Rollup status(String orderId) {
        return rollup.of(store.load(orderId).statuses());
    }

    boolean tryClose(String orderId) {
        OrderParts parts = store.load(orderId);
        // 规则 7：结论和版本来自同一次读取，更新是一步
        return rollup.of(parts.statuses()).done() && store.closeIfVersion(orderId, parts.version());
    }
}
```

### 边界情况

- 空输入或 null：`reported` 为空，全部按缺省值算；状态为 null 按最差算。状态名区分大小写（框架不区分）。
- 重复或重入：汇总是纯计算，重算结果一样；重复关单第二次版本对不上或仓储拒绝。
- 并发：对象建好后只读。读和关单之间子状态变了，靠版本号挡住。
- 失败或超时：读仓储抛错原样交给调用方，不给总状态。子状态长期 `UNKNOWN` 要有别的任务去核实，骨架没有处理。
- 回调抛错：不涉及，没有回调。
- 数量或时间上限、长时间运行：不涉及，子项固定、不存中间结果。

### 和规格卡不一样的地方

- 规格卡的裁决是放行或拒绝并拦主流程；这里是多级状态，拦不拦由读的人决定。多级合并照本页：订单总状态要分出失败、处理中和完成，两种裁决装不下。
- 框架丢掉表外状态、把 `UNKNOWN` 当轻，这两处不照框架。规格卡硬规则 2 要求封闭类型、不许返回字符串；本页用字符串加次序表，表外值或 `null` 按最差算、记日志（规则 2、4）。照本页：部件可以加自定义状态，表外的值也不会当成好状态。
