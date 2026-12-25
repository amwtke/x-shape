# 消息自带写它用的格式版本（AvroSchemaRegistryClientMessageConverter）

[← 返回](README.md) · [规格卡](../../../shapes/S29-extensible-contract.md) · 实例 [`Z28-09`](cases/Z28-09.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

消息的生产方和消费方不会同时升级，消费方要知道「这条是按哪一版写的」才能正确读。业务例子：支付结果事件发给对账、通知、积分三个系统，各自升级节奏不同。
什么时候别用：两边只是挑这一次都支持的功能或格式，改用[两边求交定格式](../../spring/x4/S06-media-type-negotiation.md)。只是配置项改名，改用[改名过渡](../../spring-boot/x4/S29-renamed-config-keys.md)。

## 框架固定的流程

发送时向登记处拿主题和版本号，写进内容类型头。配置为不用登记处时整段跳过，消息不带版本。

<!-- src: spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-client/src/main/java/org/springframework/cloud/stream/schema/registry/avro/AvroSchemaRegistryClientMessageConverter.java:299-307 -->
```java
if (!this.ignoreSchemaRegistryServer) {
	SchemaReference schemaReference = parsedSchema.getRegistration().getSchemaReference();

	DirectFieldAccessor dfa = new DirectFieldAccessor(headers);
	@SuppressWarnings("unchecked")
	Map<String, Object> _headers = (Map<String, Object>) dfa.getPropertyValue("headers");
	_headers.put(MessageHeaders.CONTENT_TYPE, "application/" + this.prefix + "." + schemaReference.getSubject()
		+ ".v" + schemaReference.getVersion() + "+" + AVRO_FORMAT);
}
```

登记处分配版本号：同一主题下定义匹配到已有的就复用，否则最新版本号加一。这一步不比较新旧能否互读。

<!-- src: spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:92-106 -->
```java
Schema result;
List<Schema> registeredEntities =
	this.repository.findBySubjectAndFormatOrderByVersion(schema.getSubject(), schema.getFormat());
if (registeredEntities.isEmpty()) {
	schema.setVersion(1);
	result = this.repository.save(schema);
}
else {
	result = validator.match(registeredEntities, schema.getDefinition());
	if (result == null) {
		schema.setVersion(registeredEntities.get(registeredEntities.size() - 1).getVersion() + 1);
		result = this.repository.save(schema);
	}

}
```

接收时用正则从内容类型里解出引用，对不上得到 `null`。

<!-- src: spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-client/src/main/java/org/springframework/cloud/stream/schema/registry/avro/AvroSchemaRegistryClientMessageConverter.java:379-388 -->
```java
private SchemaReference extractSchemaReference(MimeType mimeType) {
	SchemaReference schemaReference = null;
	Matcher schemaMatcher = this.versionedSchema.matcher(mimeType.toString());
	if (schemaMatcher.find()) {
		String subject = schemaMatcher.group(1);
		Integer version = Integer.parseInt(schemaMatcher.group(2));
		schemaReference = new SchemaReference(subject, version, AVRO_FORMAT);
	}
	return schemaReference;
}
```

有引用就按引用取写入方定义并缓存；没有引用或取到空内容时，退用本地配置的读取方定义。

<!-- src: spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-client/src/main/java/org/springframework/cloud/stream/schema/registry/avro/AvroSchemaRegistryClientMessageConverter.java:312-329 -->
```java
protected Schema resolveWriterSchemaForDeserialization(MimeType mimeType) {
	SchemaReference schemaReference = extractSchemaReference(mimeType);
	if (schemaReference != null) {
		ParsedSchema parsedSchema = this.getCache(REFERENCE_CACHE_NAME).get(schemaReference, ParsedSchema.class);
		if (parsedSchema == null) {
			String schemaContent = this.schemaRegistryClient.fetch(schemaReference);
			if (schemaContent != null) {
				Schema schema = new Schema.Parser().parse(schemaContent);
				parsedSchema = new ParsedSchema(schema);
				this.getCache(REFERENCE_CACHE_NAME).putIfAbsent(schemaReference, parsedSchema);
			}
		}
		if (parsedSchema != null) {
			return parsedSchema.getSchema();
		}
	}
	return this.readerSchema;
}
```

拿到两份定义后，字段增减怎么对齐全由 Avro 库决定。

## 实现者写什么

配置格式定义文件、读取方定义、内容类型前缀；可换主题命名策略和登记处客户端。

登记处查不到指定版本时抛异常，不给相近版本：

<!-- src: spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:121-132 -->
```java
@RequestMapping(method = RequestMethod.GET, produces = "application/json", path = "/{subject}/{format}/v{version}")
public ResponseEntity<Schema> findOne(@PathVariable("subject") String subject,
		@PathVariable("format") String format,
		@PathVariable("version") Integer version) {
	Schema schema = this.repository.findOneBySubjectAndFormatAndVersion(subject, format, version);
	if (schema == null) {
		throw new SchemaNotFoundException(
				String.format("Could not find Schema by subject: %s, format: %s, version %s",
						subject, format, version));
	}
	return new ResponseEntity<>(schema, HttpStatus.OK);
}
```

## 写错了谁来拦

发送侧：本地没登记过、自身也不带格式定义的类，又没开按类生成，抛异常。接收侧：引用解不出不报错，配了读取方定义就直接按它读。改坏了格式（删了读方要而又没有缺省的字段、换了不能互转的类型）要到消费方解码时才炸。

## 照着写

### 规则

1. 每条消息带格式引用（主题和版本），由发送的公共代码写，业务不手拼。检查：业务代码里没有版本号字符串。
2. 引用缺失、写法不对、登记处没有这一版，都拒收进死信，不拿自己的定义硬读。检查：发 `pay.v99`，业务处理器没被调用。
3. 登记新版本时检查兼容：旧字段不能删、不能改类型，新字段要有缺省值或标为必须认得。检查：删一个字段再登记，失败。
4. 定义相同复用旧版本号，不同才加一；登记过的版本永不改。检查：同一定义登记两次得到同一版本。
5. 主题名的字符在登记时校验，保证发出去的引用接收端解得回来。检查：带 `/` 的主题名登记失败。
6. 读的人按自己的定义取值：缺的字段补缺省，多出来的忽略；多出来的是「必须认得」时拒收。检查：旧消费方收到带必须认得的新字段，进死信。
7. 发送方启动时就登记定义，登记失败则启动失败。检查：登记处拒绝时服务起不来。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.regex.*;

// fallback 只对后加字段有意义；critical 表示读的人不认识就必须拒收
record Field(String name, Class<?> type, Object fallback, boolean critical) {}
record Ref(String subject, int version) {}
record Envelope(String contentType, Map<String, Object> body) {}

final class Registry {                                   // 生产换成库表，主题加版本做唯一键
    private final Map<String, List<List<Field>>> versions = new HashMap<>();

    synchronized Ref register(String subject, List<Field> fields) {
        if (!subject.matches("[a-z][a-z0-9]*"))                              // 规则 5
            throw new IllegalArgumentException("主题名只能用小写字母和数字: " + subject);
        List<List<Field>> all = versions.computeIfAbsent(subject, k -> new ArrayList<>());
        int same = all.indexOf(fields);
        if (same >= 0) return new Ref(subject, same + 1);                    // 规则 4
        if (!all.isEmpty()) checkCompatible(all.getLast(), fields);
        all.add(List.copyOf(fields));
        return new Ref(subject, all.size());
    }

    private static void checkCompatible(List<Field> old, List<Field> next) {  // 规则 3
        for (Field o : old)
            if (next.stream().noneMatch(n -> n.name().equals(o.name()) && n.type() == o.type()))
                throw new IllegalArgumentException("删了字段或改了类型: " + o.name());
        for (Field n : next)
            if (old.stream().noneMatch(o -> o.name().equals(n.name())) && n.fallback() == null && !n.critical())
                throw new IllegalArgumentException("新字段没有缺省值: " + n.name());
    }

    synchronized Optional<List<Field>> find(Ref ref) {
        List<List<Field>> all = versions.getOrDefault(ref.subject(), List.of());
        if (ref.version() < 1 || ref.version() > all.size()) return Optional.empty();
        return Optional.of(all.get(ref.version() - 1));
    }
}

final class Rejected extends RuntimeException {
    Rejected(String reason) { super(reason); }
}

final class Codec {
    private static final Pattern TYPE = Pattern.compile("app/([a-z][a-z0-9]*)\\.v([1-9][0-9]{0,8})");
    private final Registry registry;
    private final List<Field> mine;                      // 本程序编译时认识的定义
    private final Ref ref;

    Codec(Registry registry, String subject, List<Field> mine) {
        this.registry = registry;
        this.mine = List.copyOf(mine);
        this.ref = registry.register(subject, mine);                         // 规则 7
    }

    Envelope write(Map<String, Object> values) {                             // 规则 1
        var body = new HashMap<String, Object>();
        for (Field f : mine) body.put(f.name(), typed(f, values.get(f.name())));
        return new Envelope("app/" + ref.subject() + ".v" + ref.version(), Map.copyOf(body));
    }

    Map<String, Object> read(Envelope e) {
        Matcher m = e.contentType() == null ? null : TYPE.matcher(e.contentType());
        if (m == null || !m.matches() || !m.group(1).equals(ref.subject()) || e.body() == null)
            throw new Rejected("引用不认识: " + e.contentType());            // 规则 2
        List<Field> writer = registry.find(new Ref(m.group(1), Integer.parseInt(m.group(2))))
                .orElseThrow(() -> new Rejected("没有这一版: " + e.contentType()));
        for (Field w : writer)                                               // 规则 6
            if (w.critical() && mine.stream().noneMatch(f -> f.name().equals(w.name())))
                throw new Rejected("必须认得的字段不认识: " + w.name());
        var out = new HashMap<String, Object>();
        for (Field f : mine) {
            boolean written = writer.stream().anyMatch(w -> w.name().equals(f.name()));
            out.put(f.name(), typed(f, written ? e.body().get(f.name()) : f.fallback()));
        }
        return out;
    }

    private static Object typed(Field f, Object v) {
        if (v == null) v = f.fallback();
        if (!f.type().isInstance(v)) throw new Rejected("字段缺失或类型不对: " + f.name());
        return v;
    }
}

final class PayProducer {                                // 装配与发送：定义登记不上就起不来（规则 7）
    private final Codec codec;
    private final java.util.function.Consumer<Envelope> broker;
    PayProducer(Registry registry, java.util.function.Consumer<Envelope> broker) {
        this.codec = new Codec(registry, "pay", List.of(
                new Field("orderId", String.class, null, false), new Field("cents", Long.class, null, false)));
        this.broker = broker;
    }
    void paid(String orderId, long cents) {              // 规则 1：业务只给字段值
        broker.accept(codec.write(Map.of("orderId", orderId, "cents", cents)));
    }
}

interface DeadLetters { void put(Envelope e, String reason); }

final class SettlementConsumer {
    private final Codec codec;
    private final DeadLetters dead;
    SettlementConsumer(Registry registry, List<Field> mine, DeadLetters dead) {    // mine 是本程序这一版的定义
        this.codec = new Codec(registry, "pay", mine);
        this.dead = dead;
    }

    void onMessage(Envelope e) {
        Map<String, Object> pay;
        try {
            pay = codec.read(e);
        } catch (Rejected r) {
            dead.put(e, r.getMessage());                 // 规则 2：留原文，升级后重放
            return;
        }
        System.out.println("对账 " + pay);                // 换成按订单号幂等入账
    }
}
```

### 边界情况

- 空输入或 null：内容类型缺失进死信；字段缺失且没有缺省按拒收处理。
- 重复或重入：消息会重投，入账按订单号幂等（骨架只留了位置）。
- 并发：登记和查询加锁；生产用唯一键防两个实例抢同一版本号。
- 失败或超时后结果不明：查登记处超时要抛出去让消息重投，不当作「没有这一版」进死信。
- 上限：版本号只接受九位以内的正整数。
- 长时间运行：已登记版本不变，可以一直缓存。
- 旧版本消息缺新的必须认得字段：读方补缺省会失败进死信，要先处理完旧消息再要求它。

### 和规格卡不一样的地方

- 框架按版本号取定义，规格卡倾向能力探测、不靠版本号。跨进程的消息没法当场问对方，这里照本页：版本号只用来取定义，不拿它写 `if (版本 > 3)`。
- 框架解不出引用时退用读取方定义。规格卡要求不认识的一律拒绝。业务代码听规格卡。
- 框架登记时不查兼容性。规格卡要求只增不改，业务代码听规格卡，在登记处拦。
