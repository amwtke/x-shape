# 一轮任务内整批读一次，读完丢掉（SourcesBatchRead）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 [`Z20-02`](cases/Z20-02.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

一轮处理里很多条目要查同一个分组下的数据。逐条查太慢，整组一次读回来给大家用；这一轮结束就丢掉，下一轮重新读。

业务例子：夜里对账，几万笔订单分属几百个商户，每个商户的费率表整组读一次，本轮复用。

别用的时候：结果要跨请求长期复用，照 [读时加载、改时作废](../../spring/x17/S38-load-and-evict.md)。一组太大、只用其中几条，按编号批量查。

## 框架固定的流程

读类型是整批时，按命名空间取整组，之后从里面挑要的名字；否则按名字单独读：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-config/src/main/java/org/springframework/cloud/kubernetes/client/config/KubernetesClientConfigUtils.java:85-93 -->
```java
		if (readType.equals(ReadType.BATCH)) {
			LOG.debug(() -> "Will read all configmaps in namespace : " + namespace);
			strippedConfigMaps = strippedConfigMaps(client, namespace);
		}
		else {
			LOG.debug(() -> "Will read individual configmaps in namespace : " + namespace + " with names : "
					+ sourceNames);
			strippedConfigMaps = strippedConfigMaps(client, namespace, sourceNames);
		}
```

整组按命名空间填进一张表，没有才去取：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-config/src/main/java/org/springframework/cloud/kubernetes/client/config/KubernetesClientSourcesBatchRead.java:66-75 -->
```java
	static List<StrippedSourceContainer> strippedConfigMaps(CoreV1Api coreV1Api, String namespace) {
		return CONFIGMAPS_CACHE.computeIfAbsent(namespace, x -> {
			try {
				return stripConfigMaps(coreV1Api.listNamespacedConfigMap(namespace).execute().getItems());
			}
			catch (ApiException apiException) {
				throw new RuntimeException(apiException.getResponseBody(), apiException);
			}
		});
	}
```

这张表是静态字段，清空是一个单独的方法：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-config/src/main/java/org/springframework/cloud/kubernetes/client/config/KubernetesClientSourcesBatchRead.java:54-64 -->
```java
	private static final ConcurrentHashMap<String, List<StrippedSourceContainer>> SECRETS_CACHE = new ConcurrentHashMap<>();

	private static final ConcurrentHashMap<String, List<StrippedSourceContainer>> CONFIGMAPS_CACHE = new ConcurrentHashMap<>();

	public static void discardSecrets() {
		SECRETS_CACHE.clear();
	}

	public static void discardConfigMaps() {
		CONFIGMAPS_CACHE.clear();
	}
```

客户端的加载入口在正常读完以后显式清空：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-config/src/main/java/org/springframework/cloud/kubernetes/client/config/KubernetesClientConfigMapPropertySourceLocator.java:53-57 -->
```java
	public PropertySource<?> locate(Environment environment) {
		PropertySource<?> propertySource = super.locate(environment);
		discardConfigMaps();
		return propertySource;
	}
```

- `computeIfAbsent` 在取数期间占着表里的一段，取数慢时别的键可能被挡住。
- 作废靠调用方记得调。自己写时要保证任何退出路径都丢掉。
- 静态表是整个进程共用的。自己写时让缓存跟着一轮任务走。

## 实现者写什么

使用者只能选整批还是逐个读。自己写时要定：分组键是什么、一组怎么取、一轮从哪开始到哪结束。

## 写错了谁来拦

没有人拦。忘了清空，下一轮读到旧数据，不报错。

## 照着写

### 规则

1. 缓存对象跟着这一轮任务建和丢，不放静态字段或单例。检查：两轮并行，各读各的。
2. 任务无论成败，缓存都随之丢掉。检查：中途抛错后再跑一轮，重新读库。
3. 同一组同时只读一次，读不占整张表的锁。检查：同组并发 100 次只查一次；卡住一组，别组照常。
4. 读失败不记住，本轮后面的条目可以重读。检查：第一次抛错，第二次成功。
5. 整组读回来没有的编号就是“没有”，不再单独查。检查：查不存在的费率只打一次库。
6. 返回不可变副本。检查：改返回值抛异常。
7. 一组行数有上限，超了报错，不静默截断。检查：造超限数据，任务失败并指出分组。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Fee(String merchantId, String payType, int basisPoints) {}
record Order(String id, String merchantId, String payType, long amount) {}
interface FeeRepo { List<Fee> findByMerchant(String merchantId, int limit); }

/** 只活一轮。 */
final class FeeBatch {
    private static final int MAX_ROWS = 5_000;
    private final ConcurrentHashMap<String, CompletableFuture<Map<String, Fee>>> groups = new ConcurrentHashMap<>();
    private final FeeRepo repo;

    FeeBatch(FeeRepo repo) { this.repo = repo; }

    Optional<Fee> find(String merchantId, String payType) {
        return Optional.ofNullable(group(merchantId).get(payType));        // 规则 5：组里没有就是没有
    }

    private Map<String, Fee> group(String merchantId) {
        var mine = new CompletableFuture<Map<String, Fee>>();
        var running = groups.putIfAbsent(merchantId, mine);                // 规则 3：只放占位
        if (running == null) {
            try {
                mine.complete(load(merchantId));                           // 规则 3：读在锁外
            } catch (RuntimeException | Error ex) {
                groups.remove(merchantId, mine);                           // 规则 4
                mine.completeExceptionally(ex);
                throw ex;
            }
            running = mine;
        }
        try {
            return running.copy().orTimeout(30, TimeUnit.SECONDS).join();   // 规则 4：超时只算在自己头上，不改占位
        } catch (CompletionException ex) {
            throw new IllegalStateException("读费率失败：" + merchantId, ex.getCause());
        }
    }

    private Map<String, Fee> load(String merchantId) {
        List<Fee> rows = repo.findByMerchant(merchantId, MAX_ROWS + 1);
        if (rows.size() > MAX_ROWS) throw new IllegalStateException("费率超过上限：" + merchantId);   // 规则 7
        Map<String, Fee> byType = new HashMap<>();
        for (Fee f : rows) {
            if (byType.put(f.payType(), f) != null) throw new IllegalStateException("费率重复：" + merchantId + " " + f.payType());
        }
        return Map.copyOf(byType);                                         // 规则 6
    }
}

/** 装配和调用方。 */
final class Reconciliation {
    private final FeeRepo repo;
    Reconciliation(FeeRepo repo) { this.repo = repo; }

    Map<String, Long> run(List<Order> orders) {
        FeeBatch fees = new FeeBatch(repo);          // 规则 1、规则 2：局部变量，方法一结束就没了
        Map<String, Long> charges = new LinkedHashMap<>();
        for (Order o : orders) {
            Fee fee = fees.find(o.merchantId(), o.payType())
                    .orElseThrow(() -> new IllegalStateException("没有费率：" + o.id()));
            charges.put(o.id(), o.amount() * fee.basisPoints() / 10_000);
        }
        return charges;
    }
}
```

### 边界情况

- 空输入：订单为空，不读库，返回空表。商户号为 null 会在占位时抛错。
- 重复或重入：重复的订单号后写覆盖；读函数里不许再查同一组。
- 并发：同组共用一个占位，可以在多线程任务里传同一个 `FeeBatch`。
- 失败或超时：读失败撤掉占位。等别人读超过 30 秒只让自己这次失败，占位不动；取数函数本身要自带超时。同一商户同一支付方式有两行费率时报错。
- 数量或时间上限：每组 5000 行；组数随订单里的商户数增长。
- 长时间运行：一轮很长时，看到的是开始读那一刻的数据。要中途更新就分段，每段新建。

### 和规格卡不一样的地方

- 规格卡的缓存可长期存在、另有作废办法。这里用“生命周期就是一轮”代替作废。批处理听本页。
- 框架用静态表加显式清空。听本页：局部对象，不用记得清。
- 规格卡现在要求每个缓存给填充时限：到点撤占位、给发起者和等待者报错、晚到的结果丢弃（R9，硬规则 8）。本页骨架只给等待者设了 30 秒，占位到点不撤。听规格卡，填充时限要比等待超时长。
