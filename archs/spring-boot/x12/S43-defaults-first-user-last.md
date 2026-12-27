# 平台默认能盖，各方撞了就报错（XxxBuilderCustomizer）

[← 返回](README.md) · [规格卡](../../../shapes/S43-defaults-then-customize.md) · 实例 [`Z28-10`](cases/Z28-10.md)，贴合 · [`Z22-05`](cases/Z22-05.md)，贴合 · [`Z19-07`](cases/Z19-07.md)，贴合 · [`Z28-02`](cases/Z28-02.md)，贴合 · [`Z20-07`](cases/Z20-07.md)，贴合 · [直接看「照着写」](#照着写)

属于 S43 先缺省后定制：框架先备好带缺省值的对象，再拿清单挨个调回调，各自改同一个对象。和旁边几个变体的区别：S20 的回调不能改结果，S22 要裁决和合并规则，S41 是一层包一层。

## 什么时候照它写

平台先给一套默认值，各业务模块往上改，发请求前还要补签名头。分两层：平台默认可以被盖；业务模块之间互不知情，同一项给了不同的值就是冲突，启动失败，要分胜负得由装配的人写明谁盖谁。例子：平台给每个支付渠道客户端配超时和鉴权头；银行业务线只想把超时改长，鉴权头和超时上限谁都不许动。配置文件读来的值也算一家定制，要它压过代码就逐项声明盖过。
什么时候别用：连平台默认也不许盖（用 [只加不覆盖](../../spring/x12/S43-mutate-in-place.md)）。下面四节讲的是 Boot 自己的做法（后跑的静默盖过先跑的），是背景和坑，别照抄；要写的代码在末节「照着写」，胜负不看先后。

## 框架固定的流程

建一个空构造器，按次序把每个定制叫一遍，再交出去。用户自己定义了构造器 bean 时，这个方法整个不装，定制一个也不跑（`@ConditionalOnMissingBean`）：

<!-- src: module/spring-boot-jackson/src/main/java/org/springframework/boot/jackson/autoconfigure/JacksonAutoConfiguration.java:111-119 -->
```java
	@Bean
	@Scope(ConfigurableBeanFactory.SCOPE_PROTOTYPE)
	@ConditionalOnMissingBean
	JsonMapper.Builder jsonMapperBuilder(ObjectProvider<JsonMapperBuilderCustomizer> customizers,
			JsonFactory jsonFactory) {
		JsonMapper.Builder builder = JsonMapper.builder(jsonFactory);
		customizers.orderedStream().forEach((customizer) -> customizer.customize(builder));
		return builder;
	}
```

平台自己的定制报次序 0（同一文件第 494 行），数小的先跑。没标次序的使用者定制排在最后，所以**在这条链上**同一项以使用者为准。反过来也成立：使用者把次序标成小于 0，就会被平台默认盖掉，没人提醒。两个次序相同的谁先谁后，取决于框架收集和排序的实现（推断：稳定排序，保持登记顺序；使用者的 bean 往往登记得更早，所以标 0 和平台打平时多半反被盖掉），不要依赖。

**「使用者总是说了算」在 Boot 里不成立。** Tomcat 先把使用者的连接器、协议处理器等定制 bean 放进工厂的清单：

<!-- src: module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/autoconfigure/servlet/TomcatServletWebServerAutoConfiguration.java:64-69 -->
```java
		TomcatServletWebServerFactory factory = new TomcatServletWebServerFactory();
		factory.getConnectorCustomizers().addAll(connectorCustomizers.orderedStream().toList());
		factory.getContextCustomizers().addAll(contextCustomizers.orderedStream().toList());
		factory.getProtocolHandlerCustomizers().addAll(protocolHandlerCustomizers.orderedStream().toList());
		factory.getServerCustomizers().addAll(serverCustomizers.orderedStream().toList());
		return factory;
```

属性生成的同类定制之后才往清单末尾追加，同一项由配置属性说了算。Netty 的 `NettyServerCustomizer` bean 也是这样。要在这两处盖过属性，得写 `WebServerFactoryCustomizer`：不标次序时它排在属性定制器（次序 0）之后，它往工厂里追加的东西也就排在更后面。

服务器工厂的定制走同一个思路，清单排一次序后缓存，并按泛型参数只调「接得了」的：

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/WebServerFactoryCustomizerBeanPostProcessor.java:59-74 -->
```java
	@SuppressWarnings("unchecked")
	private void postProcessBeforeInitialization(WebServerFactory webServerFactory) {
		LambdaSafe.callbacks(WebServerFactoryCustomizer.class, getCustomizers(), webServerFactory)
			.withLogger(WebServerFactoryCustomizerBeanPostProcessor.class)
			.invoke((customizer) -> customizer.customize(webServerFactory));
	}

	private Collection<WebServerFactoryCustomizer<?>> getCustomizers() {
		if (this.customizers == null) {
			// Look up does not include the parent context
			this.customizers = new ArrayList<>(getWebServerFactoryCustomizerBeans());
			this.customizers.sort(AnnotationAwareOrderComparator.INSTANCE);
			this.customizers = Collections.unmodifiableList(this.customizers);
		}
		return this.customizers;
	}
```

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/util/LambdaSafe.java:353-367 -->
```java
	private static final class GenericTypeFilter<C, A> implements Filter<C, A> {

		@Override
		public boolean match(Class<C> callbackType, C callbackInstance, A argument,
				@Nullable Object @Nullable [] additionalArguments) {
			ResolvableType type = ResolvableType.forClass(callbackType, callbackInstance.getClass());
			if (type.getGenerics().length != 1) {
				return true;
			}
			Class<?> generic = type.resolveGeneric();
			if (generic != null) {
				return generic.isInstance(argument);
			}
			return true;
		}
```

类型对不上就静默跳过。缓存管理器定制（`CacheManagerCustomizers`）用的是同一套挑法。定制写错了泛型，看起来就是「配置没生效」。经这个工具调用时还有一种跳过：定制抛 `ClassCastException`，消息为空或以当前对象的类名开头，会被当成泛型不符，只记 debug，对象带着改了一半的状态照常交付。

注意这个后处理器认的是任何 `WebServerFactory` bean：使用者自己定义了工厂，`WebServerFactoryCustomizer` 照样跑。和上面构造器那种「整个不装」不一样。

## 实现者写什么

一个定制接口，一个方法。多数返回 `void`，就地改。对象是不可变的（如 Netty 的 `HttpServer`），就让每个定制返回新值，框架接力：

<!-- src: module/spring-boot-reactor-netty/src/main/java/org/springframework/boot/reactor/netty/NettyReactiveWebServerFactory.java:207-212 -->
```java
	private HttpServer applyCustomizers(HttpServer server) {
		for (NettyServerCustomizer customizer : this.serverCustomizers) {
			server = customizer.apply(server);
		}
		return server;
	}
```

这里忘了在返回值上继续改、返回了一个新建的对象，前面的配置就全丢了，编译器查不出来。

## 写错了谁来拦

编译器查方法签名。以下都没人拦：

- 两个定制改同一项，后者胜，没有记录。谁是后者各处不同，有的地方是配置属性。
- 次序标错，使用者的值被默认盖掉。
- 泛型对不上，整个定制被跳过。
- 使用者自己给了整个对象，有的链不跑、有的照跑，都没有提示。

循环里没有 `try`：一个抛错，后面的不跑，对象建不出来（上面说的被当成泛型不符的那种除外）。

## 照着写

### 规则

1. 业务模块不用次序值分胜负：同一项给了不同的值，启动失败，写清渠道、键、是哪几家。给相同的值不算冲突；声明绕成环、环里的家没被环外任何一家盖过，也算冲突。检查：两家各设一个不同的超时，装配失败；登记顺序倒过来结果一样。
2. 要分胜负，由装配的人逐项声明「这一项 A 盖 B」。声明里名字写错、声明从没用上，启动失败。检查：加上声明后装配通过，取 A 的值。
3. 平台在同一张表里给每项带 `locked` 标记：没锁的能盖，锁了的谁写谁启动失败，声明也绕不过。检查：业务模块改鉴权头或超时上限，装配失败。
4. 请求头的键写成 `header:名字`，名字先归一（去首尾空白、转小写），再查是不是合法头名（字母、数字、少数符号），然后才查重、查锁、查冲突；值里有换行拒绝。检查：`Authorization ` 后面带空格改不了 `Authorization`。
5. 成品带着每一项最后是谁定的、盖过谁，没被盖过的和签名头也查得到；日志和查询结果不带值。检查：`whoSet` 对平台项、盖过的项、签名头都有回答。
6. 装配要么全成要么全败，错一次收齐：冲突、锁定项、拼错的键（请求头以外平台没列过的）、数值格式、超时超上限一起报，每条带渠道、键、是哪一家，不带值；定制抛错带名字和异常类型；渠道写错报错，跳过的打印出来。检查：同时犯几种错，一条异常里全有。
7. 使用者整个给了自己的设置时，业务定制一个都不跑，打印被跳过的名字；锁定项必须原样带着，请求头名照规则 4 归一后比。检查：少带鉴权头，启动失败；渠道名写错也失败。（不在骨架里）
8. 签名和启动时改一次的定制分开：签名器声明管哪些渠道、会加哪些头，装配时和平台项、定制、别的签名器撞头就失败；发送前按名字次序跑，给出的头必须正好是声明的，抛错、多给、少给、给空值都不发。检查：钱包请求里没有银行的签名头；签名器抛错或给出没声明的头，发送端一次也没被调。

### 骨架

示意，已编译；规则 1 到 6、8 的检查另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.net.URI;  import java.util.*;
import java.util.function.Consumer;  import java.util.stream.Collectors;
record Item(String value, boolean locked) { @Override public String toString() { return "***"; } }   // 平台的一项
record Beats(String key, String winner, String loser) {}                  // 装配的人声明谁盖谁
record Setting(String value, String by, List<String> over, boolean locked) {   // 签名头的 value 为 null
    @Override public String toString() { return "由 " + by + " 定，盖过 " + over + (locked ? "，锁定" : ""); } }
record Request(String method, URI uri, Map<String, String> headers, String body) {
    @Override public String toString() { return method + " " + uri.getPath() + " " + headers.keySet(); } }
interface Part { String name(); Set<String> channels(); }
interface Customizer extends Part { Map<String, String> settings(String channel); }
interface Signer extends Part { Set<String> headerNames(); Map<String, String> sign(Request request); }
interface Transport { void send(long timeoutMs, Request request); }
record Signing(String name, Signer signer, Set<String> keys) {}
final class Keys {
    // 规则 4：去首尾空白、转小写，再查是不是合法头名；不合法返回空串
    static String norm(String raw) {
        String k = raw.strip();
        if (!k.regionMatches(true, 0, "header:", 0, 7)) return k;
        String name = k.substring(7).strip().toLowerCase(Locale.ROOT);
        return name.matches("[!#$%&'*+.^_`|~0-9a-z-]+") ? "header:" + name : "";
    }
    // 规则 4、6：逐项查，坏的记下来，接着查下一项
    static Map<String, String> clean(String who, Map<String, String> raw, List<String> errors) {
        Map<String, String> out = new TreeMap<>();
        raw.forEach((k, v) -> {
            String key = norm(k);
            if (key.isEmpty()) errors.add(who + " 键不合法: " + k);
            else if (v == null || v.contains("\r") || v.contains("\n")) errors.add(who + " " + key + " 值为 null 或带换行");
            else if (out.put(key, v) != null) errors.add(who + " " + key + " 同一项写了两次");
        });
        return out;
    }
}
record Client(Map<String, Setting> settings, List<Signing> signers, Transport transport) {
    @Override public String toString() { return "Client" + settings; }   // 签名器里可能有密钥，不打
    // 规则 5：随时能查，签名头答得出是哪个签名器；"null" 是没设
    String whoSet(String key) { return String.valueOf(settings.get(Keys.norm(key))); }
    void send(String method, URI uri, String body) {
        Map<String, String> headers = new TreeMap<>();
        settings.forEach((k, s) -> { if (k.startsWith("header:") && s.value() != null) headers.put(k.substring(7), s.value()); });
        // 规则 8：固定次序；给出的头必须正好是声明过的；任何一步失败都走不到发送
        for (Signing s : signers) {
            List<String> errors = new ArrayList<>();
            Map<String, String> clean = Map.of();
            try {
                Map<String, String> added = new HashMap<>();
                Request request = new Request(method, uri, Collections.unmodifiableMap(headers), body);
                s.signer().sign(request).forEach((k, v) -> added.put("header:" + k, v));
                clean = Keys.clean(s.name(), added, errors);
            } catch (RuntimeException e) { errors.add(e.getClass().getSimpleName()); }   // 不串原异常，里面可能有密钥
            if (!errors.isEmpty() || !clean.keySet().equals(s.keys()) || clean.containsValue(""))
                throw new IllegalStateException("签名失败或头和声明的不一致，未发送: " + s.name());
            clean.forEach((k, v) -> headers.put(k.substring(7), v));
        }
        transport.send(Long.parseLong(settings.get("timeoutMs").value()), new Request(method, uri, Collections.unmodifiableMap(headers), body));
    }
}
final class Assembly {
    static Map<String, Client> assemble(Set<String> channels, Map<String, Item> platform, List<Customizer> users,
            List<Beats> beats, List<Signer> signers, Transport transport, Consumer<String> log) {
        List<String> errors = new ArrayList<>();   // 规则 6：全部收齐，最后一起报
        Map<String, Item> base = new TreeMap<>();
        platform.forEach((raw, item) -> Keys.clean("platform", Collections.singletonMap(raw, item.value()), errors)
                .forEach((k, v) -> { if (base.put(k, item) != null) errors.add("platform " + k + " 同一项写了两次"); }));
        Set<String> names = index(users, channels, errors).keySet();
        Map<String, Signer> ordered = index(signers, channels, errors);
        for (Beats b : beats)   // 规则 2：声明里的名字要认识
            if (b.winner().equals(b.loser()) || !names.contains(b.winner()) || !names.contains(b.loser())) errors.add("盖过声明有错: " + b);
        Set<Beats> used = new HashSet<>();  Map<String, Client> built = new TreeMap<>();
        for (String channel : new TreeSet<>(channels)) {
            Map<String, Setting> result = new TreeMap<>();
            base.forEach((k, i) -> result.put(k, new Setting(i.value(), "platform", List.of(), i.locked())));
            Map<String, Map<String, String>> wanted = new TreeMap<>();   // 键 -> 谁 -> 值
            for (Customizer c : users) {
                if (!c.channels().contains(channel)) { log.accept(channel + " 跳过 " + c.name()); continue; }
                try {
                    Keys.clean(channel + " " + c.name(), c.settings(channel), errors)
                            .forEach((k, v) -> wanted.computeIfAbsent(k, x -> new TreeMap<>()).put(c.name(), v));
                } catch (RuntimeException e) { errors.add(channel + " " + c.name() + " 抛错 " + e.getClass().getSimpleName()); }
            }
            wanted.forEach((k, byWho) -> resolve(channel, k, byWho, result, beats, used, errors));
            List<Signing> signing = new ArrayList<>();
            ordered.forEach((name, s) -> {   // 规则 8：只管声明的渠道；头在装配时占位，撞了现在就报
                if (!s.channels().contains(channel)) { log.accept(channel + " 跳过签名器 " + name); return; }
                Map<String, String> raw = new HashMap<>();
                s.headerNames().forEach(n -> raw.put("header:" + n, ""));
                Set<String> keys = Keys.clean(channel + " " + name, raw, errors).keySet();
                if (keys.isEmpty()) errors.add(channel + " " + name + " 没声明任何合法的头");
                for (String k : keys) {
                    Object owner = result.containsKey(k) ? result.get(k).by() : wanted.containsKey(k) ? wanted.get(k).keySet() : null;
                    if (owner != null) errors.add(channel + " " + k + " 签名器 " + name + " 和 " + owner + " 撞头");
                    else result.put(k, new Setting(null, name + "(签名)", List.of(), false));
                }
                signing.add(new Signing(name, s, Set.copyOf(keys)));
            });
            // 规则 6：数值格式和上限在定制链外查
            long timeout = positive(channel, "timeoutMs", result, errors);
            long max = positive(channel, "maxTimeoutMs", result, errors);
            if (max > 0 && timeout > max) errors.add(channel + " timeoutMs 超过 maxTimeoutMs: " + result.get("timeoutMs"));
            built.put(channel, new Client(Collections.unmodifiableMap(result), List.copyOf(signing), transport));
        }
        beats.stream().filter(b -> !used.contains(b)).forEach(b -> errors.add("盖过声明从没用上: " + b));   // 规则 2
        if (!errors.isEmpty()) throw new IllegalStateException("装配失败:\n" + String.join("\n", errors));
        built.forEach((c, client) -> client.settings().forEach((k, s) -> log.accept(c + " " + k + " " + s)));   // 规则 5
        return Map.copyOf(built);
    }
    private static <T extends Part> Map<String, T> index(List<T> parts, Set<String> channels, List<String> errors) {
        Map<String, T> out = new TreeMap<>();
        for (T p : parts) {
            if (out.put(p.name(), p) != null) errors.add("重名: " + p.name());
            if (p.channels().isEmpty() || !channels.containsAll(p.channels())) errors.add(p.name() + " 渠道为空或写错: " + p.channels());
        }
        return out;
    }
    private static void resolve(String channel, String key, Map<String, String> byWho, Map<String, Setting> result,
            List<Beats> beats, Set<Beats> used, List<String> errors) {
        Setting base = result.get(key);
        String where = channel + " " + key + " ";
        if (base == null && !key.startsWith("header:")) { errors.add(where + "不认识的项: " + byWho.keySet()); return; }
        // 规则 3：锁定项
        if (base != null && base.locked()) { errors.add(where + "平台锁定，不许改: " + byWho.keySet()); return; }
        Set<String> left = new TreeSet<>(byWho.keySet());   // 规则 2：按声明淘汰输家
        List<Beats> here = beats.stream().filter(b -> Keys.norm(b.key()).equals(key)
                && byWho.containsKey(b.winner()) && byWho.containsKey(b.loser())).toList();
        here.forEach(b -> { left.remove(b.loser()); used.add(b); });
        // 规则 1：输家要能从某个赢家顺着声明找到（否则是成环），剩下的值要唯一
        Set<String> settled = new HashSet<>(left);
        for (boolean grew = true; grew; ) {   // 有新增就再扫一遍
            grew = false; for (Beats b : here) if (settled.contains(b.winner())) grew |= settled.add(b.loser());
        }
        if (!settled.containsAll(byWho.keySet()) || left.stream().map(byWho::get).distinct().count() != 1) {
            errors.add(where + "冲突: " + byWho.keySet()); return;
        }
        List<String> over = byWho.keySet().stream().filter(who -> !left.contains(who)).collect(Collectors.toList());
        if (base != null) over.add("platform");
        result.put(key, new Setting(byWho.get(left.iterator().next()), String.join("+", left), List.copyOf(over), false));
    }
    private static long positive(String channel, String key, Map<String, Setting> result, List<String> errors) {
        Setting s = result.get(key);
        if (s != null && s.value().matches("[1-9][0-9]{0,8}")) return Long.parseLong(s.value());
        errors.add(channel + " " + key + " 缺失或不是正整数（最多 9 位）: " + s);
        return -1;
    }
}
record PaymentService(Client bank) {   // 调用方；platform 例：header:Authorization → new Item(token, true)
    static PaymentService wire(Map<String, Item> platform, List<Customizer> users, List<Beats> beats, List<Signer> signers, Transport transport) {
        return new PaymentService(Assembly.assemble(Set.of("bank"), platform, users, beats, signers, transport, System.out::println).get("bank"));
    }
    void pay(String order) { bank.send("POST", URI.create("https://pay.example/orders"), order); }
}
```

### 边界情况

- 空输入或 null：值、键不合法会报错，定制给的空串不拦（签名头的空串不发）；清单、键、签名器声明的头名传 null 直接抛错。缺超时或上限在装配时报。
- 重复、重入、并发：同一家用两种大小写写同一个头，报错。定制里反调 `assemble` 没有拦，不要写。装配单线程，成品只读；签名器和发送端要自己线程安全。
- 使用者自带整份设置：骨架没做。要自己给 `assemble` 加一个入参（渠道到设置，渠道名写错报错）和一条分支：这个渠道不跑定制、打印名字；自带的项走 `Keys.clean`，锁定项缺了或值不同就报错（不带值），结果记成「使用者」定；签名器和后面的检查照跑。只为被跳过的定制写的盖过声明会报「从没用上」，要一起删。
- 失败或超时：任一渠道失败就建不出来；定制里不要做远程调用。定制的原异常不串出来（里面可能有值），排查靠名字和异常类型；定制和签名器的 `name`、`channels` 以及 `headerNames` 抛错没有接，原异常直接抛出。发送超时由 `Transport` 落实，超时后结果不明，按订单号查单，不要直接重发。
- 长时间运行：热更新时整套新建、校验过再换引用，失败留旧的；骨架没有处理。数量上限不涉及。秘密值：请求头的值、正文、地址里的查询串都不进日志和异常。错误消息带键名和模块名，别把秘密写进名字里。

### 和规格卡不一样的地方

- 规格卡硬规则 4 让回调改草稿、不返回值，本页每家交一份设置、由装配方合并。照本页：收齐了谁给了什么，才好一起判冲突和锁定项（锁定项写了就算错，写原值也算）。
- 规格卡硬规则 7 可以靠次序值分胜负，本页业务模块不用次序值，由装配的人逐项声明谁盖谁。照本页：改登记先后不会换赢家。
- 规格卡硬规则 5 一家出错就整个不启用，本页接住异常、继续问其余各家，最后整体失败。照本页：错一次收齐，成品照样不交出。
- 规格卡硬规则 2 说启用后回调不再跑，本页的签名器每次发送都跑。照本页：签名要看当次请求；它只能加装配时声明过的头。
