# 按名字命中后，再核对是不是原来那个（SpringConfigurationPropertySources）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`R23+1`](cases/R23+1.md)、[`Z03-04`](cases/Z03-04.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

你按名字缓存了一份由「来源对象」造出来的东西。外面会把同名来源整个换掉，不通知你，也没有版本号。命中后再看一眼：造它用的是不是现在这个对象。

业务例子：配置中心刷新时换掉整个「支付渠道配置」对象，你缓存着按它造的渠道客户端。

别用的时候：换的人能通知你，照 [推给使用方](S39-push-new-value.md)。源头有版本号或修改时间，照 [隔一阵看版本](../../spring/x17/S40-message-reload.md)。

「部分」是说：比的是对象身份，不是版本号。来源内部被原地改，这一招看不见。

## 框架固定的流程

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/SpringConfigurationPropertySources.java:53-66 -->
```java
	private ConfigurationPropertySource adapt(PropertySource<?> source) {
		ConfigurationPropertySource result = this.cache.get(source);
		// Most PropertySources test equality only using the source name, so we need to
		// check the actual source hasn't also changed.
		if (result != null && result.getUnderlyingSource() == source) {
			return result;
		}
		result = SpringConfigurationPropertySource.from(source);
		if (source instanceof PropertySourceInfo propertySourceInfo) {
			result = result.withPrefix(propertySourceInfo.getPrefix());
		}
		this.cache.put(source, result);
		return result;
	}
```

- 表的键是来源对象，但它的相等只看名字。所以同名的新对象会命中旧项，靠 `==` 挡住。
- 先查后放两步，并发时可能造两次。自己写时不要照抄。
- 表是 `ConcurrentReferenceHashMap`，这里选了软引用。软或弱的是**整个表项**，不是只有键。

整个来源集合也用同样办法：不是当前这个集合就重建外层：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/ConfigurationPropertySources.java:91-94 -->
```java
	private static boolean isUsingSources(@Nullable PropertySource<?> attached, MutablePropertySources sources) {
		return attached instanceof ConfigurationPropertySourcesPropertySource
				&& ((SpringConfigurationPropertySources) attached.getSource()).isUsingSources(sources);
	}
```

## 实现者写什么

没有可填的回调，来源只能实现 `PropertySourceInfo` 给前缀、声明自己不会变。对象没换、内容在改的来源，另有一层：缓存由键名翻译出的表，键名清单没变就不重做：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/SpringIterableConfigurationPropertySource.java:247-253 -->
```java
		private void tryUpdate(EnumerablePropertySource<?> propertySource) {
			Data data = this.data;
			String[] lastUpdated = (data != null) ? data.lastUpdated() : null;
			String[] propertyNames = propertySource.getPropertyNames();
			if (lastUpdated != null && Arrays.equals(lastUpdated, propertyNames)) {
				return;
			}
```

来源声明自己不会变，就永远不再比：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/SpringIterableConfigurationPropertySource.java:192-201 -->
```java
	boolean isImmutablePropertySource() {
		EnumerablePropertySource<?> source = getPropertySource();
		if (source instanceof PropertySourceInfo propertySourceInfo) {
			return propertySourceInfo.isImmutable();
		}
		if (StandardEnvironment.SYSTEM_ENVIRONMENT_PROPERTY_SOURCE_NAME.equals(source.getName())) {
			return source.getSource() == System.getenv();
		}
		return false;
	}
```

没开缓存期限时，每次用都算过期，每次都比一遍键名（绑定过程中只在头一次比）。

## 写错了谁来拦

没有人拦。漏写 `==` 那一句，同名新来源会一直用旧适配对象，不报错。声明了不会变、实际变了，也不检查。

## 照着写

### 规则

1. 按名字命中后，再用 `==` 比造它用的来源对象。检查：同名换一个对象，下次拿到新客户端。
2. 缓存项把「来源对象」和「造出的东西」放在一起，一次写入。检查：没有两张分开的表。
3. 比和造用同一个引用；进了「比对加重建」那一步要重新取来源，不拿锁外取到的旧引用去覆盖。检查：拿着旧来源的线程晚到，不会把新客户端换回旧的。
4. 比对和重建是一步（`compute`）。检查：并发第一次访问只造一次。
5. 来源没了就删缓存项，报错，不拿旧的充数。检查：删掉渠道后下单失败。
6. 新的造失败，旧的继续用并记告警；同一个坏对象不反复造。检查：换成坏配置，订单照走，告警一次。
7. 来源对象不可变。会原地改的来源，改比键名清单（第二块骨架）。检查：来源类没有写方法。
8. 要长期留住的东西用普通并发表，不用 `ConcurrentReferenceHashMap`：它整个表项是软引用或弱引用，不是只有键弱引用。检查：缓存类型是 `ConcurrentHashMap`。

### 骨架

示意，已编译，已运行主路径和一条失败路径（Java 21）。来源整个换掉时用这块。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Function;

record ChannelConfig(String endpoint, String merchantNo) {}          // 规则 7：不可变
interface ChannelConfigs { ChannelConfig current(String channel); }  // 别人维护，整个换掉时不通知

final class ChannelClient {
    final String endpoint, merchantNo;
    ChannelClient(ChannelConfig c) {
        if (!c.endpoint().startsWith("https://")) throw new IllegalArgumentException("渠道地址必须是 https");
        endpoint = c.endpoint();
        merchantNo = c.merchantNo();
    }
    String pay(String orderId) { return endpoint + "?m=" + merchantNo + "&o=" + orderId; }
}

final class SameSourceCache<S, V> {
    private record Entry<S, V>(S source, V value, S rejected) {}     // 规则 2
    private final Map<String, Entry<S, V>> entries = new ConcurrentHashMap<>();   // 规则 8
    private final Function<String, S> lookup;
    private final Function<S, V> build;

    SameSourceCache(Function<String, S> lookup, Function<S, V> build) {
        this.lookup = lookup;
        this.build = build;
    }

    V get(String name) {
        S seen = lookup.apply(name);
        Entry<S, V> hit = entries.get(name);
        if (seen != null && hit != null && (hit.source() == seen || hit.rejected() == seen)) return hit.value();   // 规则 1
        Entry<S, V> entry = entries.compute(name, (k, old) -> {      // 规则 4
            S source = lookup.apply(k);                              // 规则 3：锁里重新取，下面比和造都用它
            if (source == null) return null;                         // 规则 5：删缓存项
            if (old != null && (old.source() == source || old.rejected() == source)) return old;
            try {
                return new Entry<>(source, build.apply(source), null);
            } catch (RuntimeException ex) {
                if (old == null) throw ex;                           // 第一次就造不出来，什么都不记
                System.getLogger("channel").log(System.Logger.Level.WARNING,
                        "渠道 " + k + " 的新配置不可用，沿用旧客户端：" + ex.getClass().getSimpleName());
                return new Entry<>(old.source(), old.value(), source);   // 规则 6
            }
        });
        if (entry == null) throw new IllegalStateException("没有这个渠道：" + name);
        return entry.value();
    }
}

/** 装配和调用方。 */
final class PaymentService {
    private final SameSourceCache<ChannelConfig, ChannelClient> clients;
    PaymentService(ChannelConfigs configs) {
        clients = new SameSourceCache<>(configs::current, ChannelClient::new);
    }
    String pay(String channel, String orderId) { return clients.get(channel).pay(orderId); }
}
```

来源是同一个对象、内容被原地改时用下面这块。只缓存由键名推出来的东西，值每次现读。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

final class FeeRules {
    private record Index(String[] names, Map<String, String> byRegion) {}
    private final ConcurrentHashMap<String, String> source;          // 别人原地增删改
    private volatile Index index;

    FeeRules(ConcurrentHashMap<String, String> source) { this.source = source; }

    String fee(String region) {
        String[] names = source.keySet().toArray(String[]::new);     // 规则 7：先拿键名清单
        Arrays.sort(names);
        Index current = index;
        if (current == null || !Arrays.equals(current.names(), names)) {
            Map<String, String> byRegion = new HashMap<>();
            for (String n : names) byRegion.put(n.toLowerCase(Locale.ROOT).replace("fee.", ""), n);
            current = new Index(names, Map.copyOf(byRegion));        // 规则 2：清单和表一起换
            index = current;
        }
        String key = current.byRegion().get(region);
        String value = key == null ? null : source.get(key);         // 值不缓存
        if (value == null) throw new IllegalArgumentException("没有这个地区的费率：" + region);
        return value;
    }
}
```

### 边界情况

- 空输入或 null：渠道名为 null 在并发表处抛；来源返回 null 按渠道不存在处理。
- 重复或重入：造客户端时不要回头调 `get`，`compute` 里递归会出错。
- 并发：第一块同名只造一次，造得慢时同名的人都等，造的过程要自带超时。第二块并发时可能重建几次，各按自己看到的键名清单建。
- 来源每次取都返回新对象（现解析现构造）时，这招每次都重造，要换版本号或按内容比。查来源要快，它在 `compute` 里又调了一次。
- 失败或超时：第一次造失败抛给调用方，下次再造。换新失败沿用旧的；旧凭证已吊销、不许沿用的场景，改成直接抛。
- 数量或时间上限：条数最多是造成过的渠道名个数。换下来的旧客户端如果占连接要关闭，骨架没有处理。
- 长时间运行：删掉的渠道要到下次被访问才清出缓存，没人再访问就一直留着。
- 第二块每次都排序键名，键很多时改成隔一阵比一次。

### 和规格卡不一样的地方

- 规格卡用只增的版本号。这里比对象身份或键名清单。源头能给版本号就听规格卡；给不了、又是整个换对象的，听本页。
- 规格卡要求对不上不得先用着。换新失败时本页沿用旧的。渠道地址这类改配置听本页；价格、权限听规格卡。
- 框架先查后放。自己写时合成一步。
