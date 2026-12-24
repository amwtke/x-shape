# 两边版本取最新，功能逐个放行（ApiVersions）

[← 返回](README.md) · [规格卡](../../../shapes/S06-capability-negotiation.md) · 实例 [`Z11-19`](cases/Z11-19.md)，贴合 · [`Z11-20`](cases/Z11-20.md)，贴合

## 什么时候照它写

两边各有一串支持的版本，要挑双方都认的最新一个；挑完以后，有些功能对方版本还不够。
业务例子：支付网关接几家渠道，各家支持的接口版本不同；分账要 1.2 起，付款备注要 1.3 起。
什么时候别用：挑的是报文格式、要看对方偏好权重，见 [两边求交定格式](../../spring/x4/S06-media-type-negotiation.md)。只问对方有没有某个能力，见 [有能力走快路](../../spring/x4/S06-optional-capability-interface.md)。

## 框架固定的流程

打包工具里有两套协商。第一套是清单对清单：我方版本从高到低试，对方清单里有能配上的就用它；一个都配不上就抛错，错误里两边清单都写上。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/ApiVersions.java:40-53 -->
```java
ApiVersion findLatestSupported(String... others) {
	for (int versionsIndex = this.apiVersions.length - 1; versionsIndex >= 0; versionsIndex--) {
		ApiVersion apiVersion = this.apiVersions[versionsIndex];
		for (int otherIndex = others.length - 1; otherIndex >= 0; otherIndex--) {
			ApiVersion other = ApiVersion.parse(others[otherIndex]);
			if (apiVersion.supports(other)) {
				return apiVersion;
			}
		}
	}
	throw new IllegalStateException(
			"Detected platform API versions '" + StringUtils.arrayToCommaDelimitedString(others)
					+ "' are not included in supported versions '" + this + "'");
}
```

「配得上」不只是相等：0.x 版本必须一模一样；1.x 起同一大版本内，高的小版本认低的。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/ApiVersion.java:62-70 -->
```java
public boolean supports(ApiVersion other) {
	if (equals(other)) {
		return true;
	}
	if (this.major == 0 || this.major != other.major) {
		return false;
	}
	return this.minor >= other.minor;
}
```

对方清单从哪来：镜像元数据的新字段优先，没有才读旧的单值字段。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Lifecycle.java:139-146 -->
```java
private ApiVersion getPlatformVersion(BuilderMetadata.Lifecycle lifecycle) {
	if (lifecycle.getApis().getPlatform() != null) {
		String[] supportedVersions = lifecycle.getApis().getPlatform();
		return ApiVersions.SUPPORTED_PLATFORMS.findLatestSupported(supportedVersions);
	}
	String version = lifecycle.getApi().getPlatform();
	return ApiVersions.SUPPORTED_PLATFORMS.findLatestSupported(version);
}
```

第二套是按功能判。对方只报一个版本号，每个功能写着最低版本；不够就抛错，并说出要多少、现在多少。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/DockerApi.java:131-143 -->
```java
URI buildUrl(Feature feature, String path, Object @Nullable ... params) {
	ApiVersion version = getApiVersion();
	if (version.equals(UNKNOWN_API_VERSION) || (version.compareTo(PREFERRED_API_VERSION) >= 0
			&& version.compareTo(feature.minimumVersion()) >= 0)) {
		return buildVersionedUrl(PREFERRED_API_VERSION, path, params);
	}
	if (version.compareTo(feature.minimumVersion()) >= 0) {
		return buildVersionedUrl(version, path, params);
	}
	throw new IllegalStateException(
			"Docker API version must be at least %s to support this feature, but current API version is %s"
				.formatted(feature.minimumVersion(), version));
}
```

注意两处。导出和查看镜像另走一个方法：版本不够时**不带这个参数照样发**，调用方拿到的可能不是指定平台的结果，没有任何提示。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/DockerApi.java:116-121 -->
```java
URI buildPlatformJsonUrl(Feature feature, @Nullable ImagePlatform platform, String path) {
	if (platform != null && getApiVersion().supports(feature.minimumVersion())) {
		return buildUrl(feature, path, "platform", platform.toJson());
	}
	return buildUrl(path);
}
```

探测拿不到版本时返回「未知」并记住：请求抛错会记一条告警，回应里没带版本头则一声不响。之后带功能要求的调用按首选版本直接发，上面那两处则不带参数。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/DockerApi.java:535-553 -->
```java
ApiVersion getApiVersion() {
	try {
		URI uri = new URIBuilder("/_ping").build();
		try (Response response = http().head(uri)) {
			Header apiVersionHeader = response.getHeader(API_VERSION_HEADER_NAME);
			if (apiVersionHeader != null) {
				return ApiVersion.parse(apiVersionHeader.getValue());
			}
		}
		catch (Exception ex) {
			this.log.log("Warning: Failed to determine Docker API version: " + ex.getMessage());
			// fall through to return default value
		}
		return UNKNOWN_API_VERSION;
	}
	catch (URISyntaxException ex) {
		throw new IllegalStateException(ex);
	}
}
```

## 实现者写什么

我方版本清单是代码里的常量。对方清单由对方提供。新功能在枚举里加一行最低版本，并且调用处要走带功能参数的那个方法。

## 写错了谁来拦

没有交集、版本不够：运行到那一步时抛错。对方清单里的版本串写错：比到它时才解析、才抛错，在它之前已经配上就不会发现。调用处忘了带功能参数：没人拦，按基础功能处理。导出、查看镜像时版本不够：不报错。

## 照着写

### 规则

1. 求交取最新只写在一处；没有交集就抛错，消息里带渠道名和两边清单。检查：对方只给 `1.0`、我方从 `2.0` 起，错误里两串都看得到。
2. 版本按数字比，写法不对整次失败，不跳过那一项。检查：`1.10` 大于 `1.9`；清单里混入 `abc` 时协商失败。
3. 每个功能在一张表里写明最低版本和缺了怎么办：拒绝还是降级。检查：新增功能不写策略就编译不过。
4. 探测失败是错误，不是一个版本；不缓存，下次重问。检查：第一次探测抛错，第二次能正常协商。
5. 全部功能判完才发请求。检查：分账不支持时，对方收到零个请求。
6. 不许静默不带：降级要记日志，并把降掉的功能返回给调用方。检查：返回值里能看到 `REMARK`。
7. 重发沿用同一个订单号。检查：同一订单发两次，号一样。
8. 对方明确回「这个版本不认」时丢掉缓存的协商结果。检查：对方回退版本后，下一笔按新版本发。

### 骨架

示意，已编译并跑过一条成功、一条无交集路径（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Version(int major, int minor) implements Comparable<Version> {
    static Version parse(String text) {
        String[] p = text.strip().split("\\.");
        if (p.length != 2) throw new IllegalArgumentException("版本号写法不对: " + text);
        return new Version(Integer.parseInt(p[0]), Integer.parseInt(p[1]));
    }
    public int compareTo(Version o) { return major != o.major ? Integer.compare(major, o.major) : Integer.compare(minor, o.minor); }
    public String toString() { return major + "." + minor; }
}

enum MissingPolicy { REFUSE, DEGRADE }

// 规则 3：每个功能写明最低版本和缺了怎么办
enum Feature {
    REFUND(new Version(1, 0), MissingPolicy.REFUSE),
    SPLIT(new Version(1, 2), MissingPolicy.REFUSE),        // 少了分账，钱就分错
    REMARK(new Version(1, 3), MissingPolicy.DEGRADE);      // 少了备注，钱不受影响
    final Version since; final MissingPolicy policy;
    Feature(Version since, MissingPolicy policy) { this.since = since; this.policy = policy; }
}

record Session(String channel, Version version) {}
// 对方明确说「这个版本我不认，什么都没做」时才抛
final class VersionRejected extends RuntimeException {}
record PayRequest(String orderId, long cents, Optional<String> splitTo, Optional<String> remark) {}
record Outcome(String receipt, Set<Feature> dropped) {}

interface Gateway {
    List<String> supportedVersions();                       // 探测失败就抛异常，不返回猜的值
    String send(Version version, Map<String, Object> body);
}

final class Negotiator {
    private final NavigableSet<Version> ours;
    private final Map<String, Session> sessions = new java.util.concurrent.ConcurrentHashMap<>();
    Negotiator(Collection<Version> ours) {
        this.ours = new TreeSet<>(ours);
        if (this.ours.isEmpty()) throw new IllegalArgumentException("我方版本清单是空的");
    }
    Session session(String channel, Gateway gateway) {
        // 规则 4：只缓存成功的结果；探测抛错时什么都不记，下次重新问
        return sessions.computeIfAbsent(channel, c -> negotiate(c, gateway.supportedVersions()));
    }
    Session negotiate(String channel, List<String> theirs) {
        Set<Version> parsed = new TreeSet<>();
        for (String t : theirs) parsed.add(Version.parse(t));    // 规则 2：写法不对整次失败
        // 规则 1：求交取最新，只此一处
        for (Version v : ours.descendingSet())
            if (parsed.contains(v)) {
                System.out.println("渠道 " + channel + " 用版本 " + v + "；我方 " + ours + "，对方 " + parsed);
                return new Session(channel, v);
            }
        throw new IllegalStateException("渠道 " + channel + " 没有共同版本；我方 " + ours + "，对方 " + parsed);
    }
    void forget(String channel) { sessions.remove(channel); }   // 规则 8：对方升级公告到了也调它
}

final class PayService {                                     // 装配和调用方
    static PayService wire(Map<String, Gateway> gateways) {  // 启动时装一次，全进程共用
        return new PayService(new Negotiator(List.of(new Version(1, 0), new Version(1, 2), new Version(1, 3))), gateways);
    }
    private final Negotiator negotiator;
    private final Map<String, Gateway> gateways;
    PayService(Negotiator negotiator, Map<String, Gateway> gateways) {
        this.negotiator = negotiator;
        this.gateways = Map.copyOf(gateways);
    }
    Outcome pay(String channel, PayRequest request) {
        Gateway gateway = Objects.requireNonNull(gateways.get(channel), "没有这个渠道: " + channel);
        Session session = negotiator.session(channel, gateway);
        Map<String, Object> body = new LinkedHashMap<>();
        Set<Feature> dropped = EnumSet.noneOf(Feature.class);
        body.put("orderId", request.orderId());              // 规则 7：重发时订单号不变
        body.put("cents", request.cents());
        request.splitTo().ifPresent(v -> add(session, Feature.SPLIT, "splitTo", v, body, dropped));
        request.remark().ifPresent(v -> add(session, Feature.REMARK, "remark", v, body, dropped));
        // 规则 5：全部功能判完才发送，拒绝时没有任何外发
        String receipt;
        try {
            receipt = gateway.send(session.version(), Collections.unmodifiableMap(body));
        } catch (VersionRejected e) {
            negotiator.forget(channel);                      // 规则 8：下一次重新协商，本次照样失败
            throw e;
        }
        return new Outcome(receipt, Set.copyOf(dropped));    // 规则 6：降了什么告诉调用方
    }
    private static void add(Session s, Feature f, String key, Object value,
                            Map<String, Object> body, Set<Feature> dropped) {
        if (s.version().compareTo(f.since) >= 0) { body.put(key, value); return; }
        String why = f + " 要 " + f.since + " 起，渠道 " + s.channel() + " 只到 " + s.version();
        switch (f.policy) {
            case REFUSE -> throw new UnsupportedOperationException(why);
            case DEGRADE -> { dropped.add(f); System.err.println("降级: " + why); }   // 规则 6
        }
    }
}
```

### 边界情况

- 空输入：我方清单空，构造失败；对方清单空，按没有交集报错；渠道名没登记，报错。
- 重复协商与并发：`computeIfAbsent` 保证同一渠道只探测一次。探测在它的锁里做，`supportedVersions` 必须自带超时；渠道多、探测慢时改成缓存 future，骨架没有处理。
- 失败或超时后结果不明：`send` 超时原样抛出，不换版本重发；业务要按订单号去查。
- 数量上限：清单很短，不涉及。
- 长时间运行：对方升级后仍用旧版本，直到调 `forget`；定期重探骨架没有处理。
- 大版本砍掉了功能：骨架按「高版本都有」判断，业务里要给功能加上最高版本。

### 和规格卡不一样的地方

- 规格卡讲能力位求交，缺的由通用实现兜底。这里是版本号推出能力，没有通用实现，缺了只有拒绝或明说降级。**这里照本页**：分账、备注这类功能没有可替代的做法。
- 规格卡要求兜底在唯一出口。框架的导出、查看镜像和其他接口走两个方法，一个静默一个抛错。**听规格卡**：都过同一处判断。
