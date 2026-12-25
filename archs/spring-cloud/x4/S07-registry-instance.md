# 两套注册系统的记录翻成一种实例（DiscoveryClientUtils）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`Z19-05`](cases/Z19-05.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

节点、仓库、终端的清单来自两三个系统，记录结构各不相同，调用方只想要「地址、端口、要不要加密」。业务例子：支付核心从机房登记表和云平台目录取扣款节点。
什么时候别用：各家是推报文过来、还要回发指令，改用[给每家包一层适配器](../../spring/x4/S07-provider-adapter.md)。要给多个请求对象做同一套决定，改用[请求视图](S07-request-view.md)。

## 框架固定的流程

每个客户端库只做一小步：把自家服务对象抄成中立记录 `ServiceMetadata`。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-discovery/src/main/java/org/springframework/cloud/kubernetes/client/discovery/KubernetesClientDiscoveryClientUtils.java:88-93 -->
```java
static ServiceMetadata serviceMetadata(V1Service service) {
	V1ObjectMeta metadata = service.getMetadata();
	V1ServiceSpec serviceSpec = service.getSpec();
	return new ServiceMetadata(metadata.getName(), metadata.getNamespace(), serviceSpec.getType(),
			metadata.getLabels(), metadata.getAnnotations());
}
```

选端口是公共的：零个给 0；一个直接用；多个按主端口名、https、http 依次找，都没有就告警取第一个。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/discovery/DiscoveryClientUtils.java:101-138 -->
```java
if (existingPorts.isEmpty()) {
	LOG.debug(() -> "no ports found for service : " + serviceMetadata.name() + ", will return zero");
	return new ServicePortNameAndNumber(0, "http");
}

if (existingPorts.size() == 1) {
	Map.Entry<String, Integer> single = existingPorts.entrySet().iterator().next();
	LOG.debug(() -> "endpoint ports has a single entry, using port : " + single.getValue());
	return new ServicePortNameAndNumber(single.getValue(), single.getKey());
}

else {

	Optional<ServicePortNameAndNumber> portData;
	String primaryPortName = primaryPortName(properties, serviceMetadata.labels(), serviceMetadata.name());

	portData = fromMap(existingPorts, primaryPortName, "found primary-port-name (with value: '"
			+ primaryPortName + "') via properties or service labels to match port");
	if (portData.isPresent()) {
		return portData.get();
	}

	portData = fromMap(existingPorts, HTTPS, "found primary-port-name via 'https' to match port");
	if (portData.isPresent()) {
		return portData.get();
	}

	portData = fromMap(existingPorts, HTTP, "found primary-port-name via 'http' to match port");
	if (portData.isPresent()) {
		return portData.get();
	}

	logServiceSpecificWarning(serviceMetadata.name(), primaryPortName);
	logGenericWarning();
	Map.Entry<String, Integer> first = existingPorts.entrySet().iterator().next();
	return new ServicePortNameAndNumber(first.getValue(), first.getKey());

}
```

端口名与端口号放在一个映射里，所以「第一个」是哪个不保证。

造实例时，没给加密判断器就一律当作不加密。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/discovery/DiscoveryClientUtils.java:141-158 -->
```java
public static ServiceInstance serviceInstance(@Nullable ServicePortSecureResolver servicePortSecureResolver,
		ServiceMetadata serviceMetadata, Supplier<InstanceIdHostPodName> instanceIdAndHost,
		Function<String, PodLabelsAndAnnotations> podLabelsAndMetadata, ServicePortNameAndNumber portData,
		Map<String, String> serviceInstanceMetadata, KubernetesDiscoveryProperties properties) {

	InstanceIdHostPodName data = instanceIdAndHost.get();

	boolean secured;
	if (servicePortSecureResolver == null) {
		secured = false;
	}
	else {
		secured = servicePortSecureResolver.resolve(new ServicePortSecureResolver.Input(portData,
				serviceMetadata.name(), serviceMetadata.labels(), serviceMetadata.annotations()));
	}

	Map<String, Map<String, String>> podMetadata = podMetadata(data.podName(), serviceInstanceMetadata, properties,
			podLabelsAndMetadata);
```

有判断器时依次看标签、注解、已知安全端口、端口名，都不中还是不加密。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/discovery/ServicePortSecureResolver.java:59-82 -->
```java
Optional<String> securedLabelValue = Optional.ofNullable(input.serviceLabels().get(SECURED));
if (securedLabelValue.isPresent() && TRUTHY_STRINGS.contains(securedLabelValue.get())) {
	logEntry(serviceName, portData.portNumber(), "the service contains a true value for the 'secured' label");
	return true;
}

Optional<String> securedAnnotationValue = Optional.ofNullable(input.serviceAnnotations().get(SECURED));
if (securedAnnotationValue.isPresent() && TRUTHY_STRINGS.contains(securedAnnotationValue.get())) {
	logEntry(serviceName, portData.portNumber(),
			"the service contains a true value for the 'secured' annotation");
	return true;
}

if (portNumber != null && properties.knownSecurePorts().contains(portData.portNumber())) {
	logEntry(serviceName, portData.portNumber(), "port is known to be a https port");
	return true;
}

if ("https".equalsIgnoreCase(input.portData().portName())) {
	logEntry(serviceName, portData.portNumber(), "port-name is 'https'");
	return true;
}

return false;
```

## 实现者写什么

每个库提供原料：服务到中立记录的翻译、端口表、取实例标识和地址的 `Supplier`、按名取附加标签的 `Function`，然后自己依次调公共静态方法。

拼元数据时，公共层最后写入命名空间和类型，来源标签盖不掉它们。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/discovery/DiscoveryClientUtils.java:93-96 -->
```java
	result.put(NAMESPACE_METADATA_KEY, serviceMetadata.namespace());
	result.put(SERVICE_TYPE, serviceMetadata.type());
	return result;
}
```

## 写错了谁来拦

只有编译器查记录和函数签名。服务发现这一路没有登记的翻译器接口，漏调一步没人发现。负载均衡那一路的映射器只共用元数据拼装和加密判断，端口按另一套规则选、实例自己构造，所以同一个服务两路可能选出不同端口。

## 照着写

### 规则

1. 每个来源只实现一个翻译器，只交出原料；选端口、判加密、造实例只写在公共层。检查：翻译器里没有 `new Instance`。
2. 端口按固定次序选；多个端口里认不出就拒绝这条，不取「第一个」。检查：两个无名端口，得到拒绝原因。
3. 加密与否要有依据（标记、约定端口、端口名）；没有依据按要加密处理。检查：没有标记、端口名不是 https、端口也不是约定明文端口的节点，`secure` 为真。
4. 翻不了的单条记下来源和原因后跳过，清单里不出现 `null` 或半成品。检查：一条坏记录，其余照常返回。
5. 来源有记录但一条都翻不出来，当作故障抛出，不当作「没有节点」。检查：全坏时抛异常。
6. 来源的自定义标签不能覆盖公共层的保留键。检查：标签里写 `source`，结果仍是真实来源。
7. 两个来源给出同一标识时按固定优先级取一个。检查：同一 id 两处都有，结果取先登记的来源。
8. 启动时检查来源名不重复。检查：登记两个同名来源，构造失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

// 原料：翻译器只交这个
record RawNode(String id, String host, Map<String, Integer> ports, Map<String, String> labels) {}
record Instance(String id, String host, int port, boolean secure, Map<String, String> meta) {}

interface NodeSource {
    String name();
    List<RawNode> fetch();          // 只搬字段；查不到抛异常，不返回空表冒充
}

final class Rejected extends RuntimeException {
    Rejected(String reason) { super(reason); }
}

final class Instances {             // 规则 1：公共层，只写一遍
    private static final Set<Integer> PLAIN_PORTS = Set.of(80, 8080);

    static Instance build(String source, RawNode n) {
        if (n.id() == null || n.id().isBlank() || n.host() == null || n.host().isBlank())
            throw new Rejected("缺标识或地址");
        Map.Entry<String, Integer> port = pickPort(n.ports());
        var meta = new HashMap<String, String>();
        if (n.labels() != null) meta.putAll(n.labels());
        meta.put("source", source);                                  // 规则 6：最后写
        return new Instance(n.id(), n.host(), port.getValue(), secure(port, n.labels()), Map.copyOf(meta));
    }

    private static Map.Entry<String, Integer> pickPort(Map<String, Integer> ports) {
        if (ports == null || ports.isEmpty()) throw new Rejected("没有端口");
        if (ports.size() == 1) return ports.entrySet().iterator().next();
        for (String name : List.of("pay", "https", "http"))          // 规则 2
            if (ports.get(name) != null) return Map.entry(name, ports.get(name));
        throw new Rejected("认不出用哪个端口: " + ports.keySet());
    }

    private static boolean secure(Map.Entry<String, Integer> port, Map<String, String> labels) {
        String flag = labels == null ? null : labels.get("secured");
        if ("true".equalsIgnoreCase(flag)) return true;
        if ("false".equalsIgnoreCase(flag)) return false;
        if ("https".equalsIgnoreCase(port.getKey())) return true;
        return !PLAIN_PORTS.contains(port.getValue());               // 规则 3：没依据按加密
    }
}

// 装配：每个来源一个翻译器，只搬字段（规则 1）；缺的字段原样交下去，由公共层拒绝
record RoomRow(String asset, String ip, Integer payPort) {}
record CloudNode(String id, String address, Map<String, Integer> ports, Map<String, String> tags) {}

record RoomSource(Supplier<List<RoomRow>> table) implements NodeSource {
    public String name() { return "room"; }
    public List<RawNode> fetch() {
        return table.get().stream().map(r -> new RawNode(r.asset(), r.ip(),
                r.payPort() == null ? Map.of() : Map.of("pay", r.payPort()), Map.of())).toList();
    }
}

record CloudSource(Supplier<List<CloudNode>> directory) implements NodeSource {
    public String name() { return "cloud"; }
    public List<RawNode> fetch() {
        return directory.get().stream()
                .map(c -> new RawNode(c.id(), c.address(), c.ports(), c.tags())).toList();
    }
}

final class NodeDirectory {
    private static final System.Logger LOG = System.getLogger("nodes");
    private final List<NodeSource> sources;                          // 顺序即优先级

    NodeDirectory(List<NodeSource> sources) {
        var names = new HashSet<String>();
        for (NodeSource s : sources)
            if (!names.add(s.name())) throw new IllegalStateException("来源重名: " + s.name());  // 规则 8
        this.sources = List.copyOf(sources);
    }

    List<Instance> list() {
        var out = new LinkedHashMap<String, Instance>();
        for (NodeSource s : sources) {
            List<RawNode> raws = s.fetch();
            int good = 0;
            for (RawNode n : raws) {
                try {
                    Instance i = Instances.build(s.name(), n);
                    out.putIfAbsent(i.id(), i);                      // 规则 7
                    good++;
                } catch (RuntimeException e) {                       // 规则 4
                    LOG.log(System.Logger.Level.WARNING, s.name() + " 节点翻不了: " + n, e);
                }
            }
            if (!raws.isEmpty() && good == 0)                        // 规则 5：按来源判
                throw new IllegalStateException("节点全部翻不了: " + s.name());
        }
        return List.copyOf(out.values());
    }
}

final class ChargeService {
    private final NodeDirectory directory;
    ChargeService(Supplier<List<RoomRow>> room, Supplier<List<CloudNode>> cloud) {
        directory = new NodeDirectory(List.of(new RoomSource(room), new CloudSource(cloud)));
    }

    String urlFor(String orderId) {
        List<Instance> all = directory.list();                       // 发扣款前取清单
        if (all.isEmpty()) throw new IllegalStateException("没有扣款节点");
        Instance i = all.get(Math.floorMod(orderId.hashCode(), all.size()));
        return (i.secure() ? "https://" : "http://") + i.host() + ":" + i.port();
    }
}
```

### 边界情况

- 空输入或 null：缺标识、地址、端口的单条跳过并记日志；两个来源都空返回空表，调用方报「没有节点」；某个来源有记录却全部翻不了，整次抛异常。
- 重复或重入：同一标识只留一条。
- 并发：清单每次现造，不共享可变状态。
- 失败或超时后结果不明：`fetch` 抛异常会让整次取清单失败。要降级用上次的好清单，在 `NodeDirectory` 外面缓存并限定最长陈旧时间，骨架没有处理。
- 上限：骨架没有限制节点数。
- 长时间运行：每笔都现取太贵时加缓存，缓存只换整份，不原地改。

### 和规格卡不一样的地方

- 框架认不出端口时告警取第一个。规格卡要求带原因拒绝。业务代码听规格卡。
- 框架缺依据时当作不加密。扣款这类调用听本页规则 3：错当加密会连不上、能立刻发现；错当明文时，只要对方也收明文，就悄悄不加密地发出去了。
- 框架在服务发现这一路没有翻译器接口。业务代码听规格卡和本页：来源用接口登记，公共步骤由 core 调。
