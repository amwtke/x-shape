# 使用者自己给了，默认整组退让（OnBeanCondition）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z23-01`](cases/Z23-01.md)、[`Z06-11`](cases/Z06-11.md)、[`Z19-02`](cases/Z19-02.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

平台组件自带一套默认做法，引进来就能用；业务方自己提供了同类东西，默认那一套就整个撤掉，不和业务的混在一起。
业务例子：支付回调的验签和防重放，平台给缺省检查，某业务线要自己接管。
什么时候别用：只换一步、其余照旧，用 [默认插槽](../../spring/x1/S03-default-slot.md)。内置多项、按键换几项，用 [按键覆盖](../../spring/x1/S02-overridable-defaults.md)。

内置的默认要从几家里挑（装了哪家用哪家、配置可点名）：直接抄 [按次序挑一家](S03-ordered-candidates.md) 的骨架，再看本页「两页一起用时」。

## 框架固定的流程

「默认要不要装」是一个条件：容器里还没有同类东西才装。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/OnBeanCondition.java:191-199 -->
```java
	private ConditionOutcome evaluateConditionalOnMissingBean(Spec<ConditionalOnMissingBean> spec,
			ConditionMessage matchMessage) {
		MatchResult matchResult = getMatchingBeans(spec);
		if (matchResult.isAnyMatched()) {
			String reason = createOnMissingBeanNoMatchReason(matchResult);
			return ConditionOutcome.noMatch(spec.message().because(reason));
		}
		return ConditionOutcome.match(spec.message(matchMessage).didNotFind("any beans").atAll());
	}
```

安全过滤链的缺省组多加一个条件：相关的类在类路径上。

<!-- src: module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/web/servlet/DefaultServletWebSecurityCondition.java:27-35 -->
```java
	@ConditionalOnClass({ SecurityFilterChain.class, HttpSecurity.class })
	static class Classes {

	}

	@ConditionalOnMissingBean({ SecurityFilterChain.class })
	static class Beans {

	}
```

条件成立时装上整条缺省链。

<!-- src: module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/web/servlet/ServletWebSecurityAutoConfiguration.java:66-79 -->
```java
	@Configuration(proxyBeanMethods = false)
	@ConditionalOnDefaultServletWebSecurity
	static class SecurityFilterChainConfiguration {

		@Bean
		@Order(SecurityFilterProperties.BASIC_AUTH_ORDER)
		SecurityFilterChain defaultSecurityFilterChain(HttpSecurity http) {
			http.authorizeHttpRequests((requests) -> requests.anyRequest().authenticated());
			http.formLogin(withDefaults());
			http.httpBasic(withDefaults());
			return http.build();
		}

	}
```

这个条件只看得到当时已经登记的定义，所以默认的那一份必须排在使用者之后判断。框架用延迟导入保证用户配置在先，几套缺省之间用 before/after 排先后。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/ConditionalOnMissingBean.java:45-49 -->
```java
 * <p>
 * The condition can only match the bean definitions that have been processed by the
 * application context so far and, as such, it is strongly recommended to use this
 * condition on auto-configuration classes only. If a candidate bean may be created by
 * another auto-configuration, make sure that the one using this condition runs after.
```

内嵌服务器同理：每家都写「还没有工厂才装」，启动时再数一遍，必须正好一个。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/ServletWebServerApplicationContext.java:206-214 -->
```java
		if (beanNames.length == 0) {
			throw new MissingWebServerFactoryBeanException(getClass(), ServletWebServerFactory.class,
					WebApplicationType.SERVLET);
		}
		if (beanNames.length > 1) {
			throw new ApplicationContextException("Unable to start ServletWebServerApplicationContext due to multiple "
					+ "ServletWebServerFactory beans : " + StringUtils.arrayToCommaDelimitedString(beanNames));
		}
		return getBeanFactory().getBean(beanNames[0], ServletWebServerFactory.class);
```

## 实现者写什么

业务方只要声明一个同类型的东西，默认组就退让。想要某套缺省，就给出它认的配置（如签发方地址）。

## 写错了谁来拦

- 退让是静默的。默认日志里没有一行说某套缺省没装，要开 `--debug` 看条件报告。
- 使用者的过滤链只管一部分路径，缺省链照样整个消失，没有检查。其余路径可能没人管。
- 退让只撤带这个条件的那一块。只给过滤链时，缺省的内存账号是另一个条件（看有没有账号服务、认证提供者等，`UserDetailsServiceAutoConfiguration`），不会跟着撤。自己的「默认组」要撤哪几样，得列全。
- 把这种条件写在普通配置类上，判断时机可能早于别人登记，默认和自定义两套都装。只有文档约定。
- 两家服务器同时在类路径上，按自动配置类名排序，先处理的装上，另一家静默让位。上面的数量检查拦不到这种情况。
- 判断和登记是分开的两步，靠启动阶段单线程成立。自己写时不要照抄「先查再装」，要做成一步。

## 照着写

### 规则

1. 先收使用者的，最后才装默认；解析完成后再提供就报错。检查：解析后调用提供方法会抛错。
2. 使用者给了就整组退让，不挑着混用默认组里的件。检查：默认组整体由一个建造函数产出。
3. 同一个位置使用者给了两份，启动失败，不按先后悄悄取一个。检查：提供两次时报错。
4. 使用者的那份要管住正在用的全部范围，启动时查，缺了就失败。检查：漏一个渠道时启动报错。
5. 多组缺省按固定次序，第一个条件成立的装上，一个都不成立就启动失败。检查：次序写在一个列表里。
6. 每一组装没装、为什么，启动时打出来。检查：日志里能看到退让原因。
7. 一组里任何一件建不出来就启动失败，不装半组。检查：建造函数里没有吞异常。
8. 使用者写了实现却忘了登记清单，程序看不出来，会照常装默认。每次启动都打一行：用的是默认还是使用者的、是谁、在哪里找过；给配置项 `guard.require-own=true`，声明了却没收到就启动失败。清单只给使用者，默认件不登记。检查：打开它、去掉清单，启动失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Predicate;
import java.util.function.Supplier;

// ── 通用部分：提供、退让、按次序装缺省。渠道覆盖（channels）是本例特有的 ──
record Callback(String channel, String id, String body, String signature) {}

interface CallbackGuard {
    Set<String> channels();             // 声明自己管哪些渠道
    boolean accept(Callback callback);
}

record DefaultGroup(String name, Predicate<Map<String, String>> ready, Supplier<CallbackGuard> build) {}

final class GuardAssembly {
    private static final System.Logger LOG = System.getLogger("guard");
    private CallbackGuard provided;
    private boolean resolved;

    synchronized void provide(CallbackGuard guard) {
        Objects.requireNonNull(guard, "guard");
        // 规则 1：默认装完以后不许再来
        if (resolved) throw new IllegalStateException("装配已完成，不能再提供");
        // 规则 3：两份就失败（判断和写入在同一把锁里，是一步）
        if (provided != null) throw new IllegalStateException("回调检查提供了两份");
        provided = guard;
    }

    synchronized CallbackGuard resolve(Map<String, String> config, List<DefaultGroup> defaults,
            Set<String> channelsInUse) {
        if (resolved) throw new IllegalStateException("只能解析一次");
        resolved = true;
        CallbackGuard chosen = provided;
        String searched = "代码传入、META-INF/services/" + CallbackGuard.class.getName();
        // 规则 8：声明了必须用自己的，不落到默认；拼错的值不能当 false
        String require = config.getOrDefault("guard.require-own", "false").strip();
        if (!require.equals("true") && !require.equals("false")) {
            throw new IllegalStateException("guard.require-own 只能是 true 或 false");
        }
        if (chosen == null && require.equals("true")) {
            throw new IllegalStateException("要求用使用者自己的实现，但没收到。找过：" + searched);
        }
        if (chosen != null) {
            // 规则 2 和规则 6：整组退让，每一组都说一声
            defaults.forEach(g -> LOG.log(System.Logger.Level.INFO, "缺省组 " + g.name() + " 退让：业务已提供"));
        } else {
            // 规则 5：按列表次序，第一个条件成立的胜出
            for (DefaultGroup g : defaults) {
                if (chosen != null) {
                    LOG.log(System.Logger.Level.INFO, "缺省组 " + g.name() + " 不装：前面已装");
                } else if (g.ready().test(config)) {
                    // 规则 7：整组一次建成，抛错直接让启动失败
                    chosen = Objects.requireNonNull(g.build().get(), "缺省组建造返回空 " + g.name());
                    LOG.log(System.Logger.Level.INFO, "缺省组 " + g.name() + " 已装");
                } else {
                    LOG.log(System.Logger.Level.INFO, "缺省组 " + g.name() + " 不装：配置不齐");
                }
            }
            if (chosen == null) throw new IllegalStateException("没有任何回调检查可用");
        }
        // 规则 8：每次都打
        LOG.log(System.Logger.Level.INFO, "回调检查用" + (provided != null ? "使用者的 " : "默认的 ")
                + chosen.getClass().getName() + "；使用者实现找过：" + searched);
        // 规则 4（本例特有的覆盖检查）：覆盖范围必须包住正在用的渠道
        Set<String> missing = new TreeSet<>(channelsInUse);
        missing.removeAll(chosen.channels());
        if (!missing.isEmpty()) throw new IllegalStateException("这些渠道没有回调检查：" + missing);
        return chosen;
    }
}

// ── 以下是本例特有的 ──
interface PaymentOrders { boolean markPaidIfPending(String callbackId); }   // 带状态条件的更新

final class CallbackHandler {
    private final CallbackGuard guard;
    private final PaymentOrders orders;

    CallbackHandler(CallbackGuard guard, PaymentOrders orders) {
        this.guard = guard;
        this.orders = orders;
    }

    boolean handle(Callback callback) {
        // 规则 4：没声明管的渠道一律拒绝
        if (!guard.channels().contains(callback.channel()) || !guard.accept(callback)) return false;
        orders.markPaidIfPending(callback.id());   // 重复回调由条件更新挡住
        return true;
    }
}

final class App {
    // 装配：业务的先 provide，再 resolve；business 是代码里直接传的，没有传 null
    static CallbackHandler wire(Map<String, String> config, CallbackGuard business, PaymentOrders orders) {
        GuardAssembly assembly = new GuardAssembly();
        if (business != null) assembly.provide(business);
        // 放包进来的用 ServiceLoader 收（接口要 public）；加上直接传的超过一个，provide 报错
        ServiceLoader.load(CallbackGuard.class).forEach(assembly::provide);
        List<DefaultGroup> defaults = List.of(
                new DefaultGroup("公钥验签", c -> !c.getOrDefault("guard.public-key", "").isBlank(), () -> rejectAll()),
                new DefaultGroup("共享密钥验签", c -> !c.getOrDefault("guard.secret", "").isBlank(), () -> rejectAll()));
        return new CallbackHandler(assembly.resolve(config, defaults, Set.of("alipay", "wechat")), orders);
    }

    // 占位：真实项目在这里做验签和防重放；占位实现一律拒绝
    private static CallbackGuard rejectAll() {
        return new CallbackGuard() {
            public Set<String> channels() { return Set.of("alipay", "wechat"); }
            public boolean accept(Callback callback) { return false; }
        };
    }
}
```

### 边界情况

- 空输入或 null：提供 null 报错；没有业务实现且配置不齐，启动失败。
- 重复或重入：提供两次报错；解析两次报错；重复回调由订单的条件更新挡住。
- 并发：提供和解析在同一把锁里；解析后只读。
- 失败或超时后结果不明：检查抛错时向上抛，订单不动，让渠道重发。
- 数量或时间上限：不涉及：启动时做一次，没有等待。
- 长时间运行：不换。要换就重新发布。
- 默认件误登进清单：本页骨架不查，会被当成使用者的实现，日志写「使用者的」，`guard.require-own` 也放行；要拦住，照 [按次序挑一家](S03-ordered-candidates.md) 的 `BuiltIn` 标记。
- 使用者没登记：代码分不出「没写」和「忘了登记」，看规则 8 那行日志，或打开 `guard.require-own`。
- 一个回调抛错：缺省组建造抛错，启动失败，后面的组不再试。

### 两页一起用时

内置的要从几家里挑时，抄 [按次序挑一家](S03-ordered-candidates.md) 的整块骨架（它已经包含「使用者给了就退让」），代替本页的 `GuardAssembly` 和缺省组：

1）`FileStore` 换成 `CallbackGuard`（带 `channels()`）；每家内置适配器一个类，实现 `CallbackGuard, BuiltIn`，不登记清单。
2）使用者的实现仍由 `userImpls` 收，配置键换成自己的前缀；没有开发兜底就把 `devOnly` 全给 `false`。
3）本页的渠道覆盖检查接在 `choose` 返回之后，对 `chosen.store()` 做；`handle` 里「没声明管的渠道一律拒绝」照留。

覆盖检查要等对象建出来才能做，所以它和 `choose` 报的错分两次出来：先是装配的错，改完才看到缺哪个渠道。不要把 `choose` 包进 `DefaultGroup.build`：使用者给了时 `build` 不会跑，半装和错名就查不到。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9 和 10：使用者给的盖掉平台缺省，给两份启动失败；几组缺省按列表次序取第一个，一组都不成立启动失败；解析一次后不再换，日志记下用的是谁、为什么。业务提供后缺省整组不装，出错也不回退到它。照本页，只用于启动时定一次的场景；需求要在线切换时听规格卡。
- 规格卡 R13 要求每个实现接入前过同一套契约测试，本页没写。听规格卡：使用者的和缺省的回调检查，用同一组伪造、重放、正常的回调样本测。
- 规格卡的登记时校验查必填回调（R3），没提覆盖范围。本页规则 4 在启动时多查一项：选中的那份要管住所有在用的渠道，缺了就失败。照本页：默认组整组退让后，漏掉的渠道没有别的检查接手。
