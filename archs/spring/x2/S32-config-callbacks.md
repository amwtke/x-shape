# 同一个登记器递给各模块挨个填（WebMvcConfigurer）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z28-17`](cases/Z28-17.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

部件交来的不是「一个可执行的东西」，而是往公共配置里添几项：拦截器、规则、监听者。各模块写各的。
业务例子：审批系统里，财务、法务模块各自添自己的审批规则和通知监听，默认审批人全系统只能有一个。
别什么时候用：每个部件就是一个同类实现时，见 [按类型收集](S32-collect-by-type.md)，不用回调。

## 框架固定的流程

启动时把容器里所有配置者收成一个组合对象。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/DelegatingWebMvcConfiguration.java:40-45 -->
```java
@Autowired(required = false)
public void setConfigurers(List<WebMvcConfigurer> configurers) {
	if (!CollectionUtils.isEmpty(configurers)) {
		this.configurers.addWebMvcConfigurers(configurers);
	}
}
```

到了装配的固定点，同一个登记器挨个递过去。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/WebMvcConfigurerComposite.java:84-89 -->
```java
@Override
public void addInterceptors(InterceptorRegistry registry) {
	for (WebMvcConfigurer delegate : this.delegates) {
		delegate.addInterceptors(registry);
	}
}
```

「只能有一个」的项单独处理，两家都给就抛错。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/WebMvcConfigurerComposite.java:186-200 -->
```java
@Override
public @Nullable Validator getValidator() {
	Validator selected = null;
	for (WebMvcConfigurer configurer : this.delegates) {
		Validator validator = configurer.getValidator();
		if (validator != null) {
			if (selected != null) {
				throw new IllegalStateException("No unique Validator found: {" +
						selected + ", " + validator + "}");
			}
			selected = validator;
		}
	}
	return selected;
}
```

有些列表型的项（下面是异常解析器）有两个钩子：`configure*` 放进了东西就整个替换默认；`extend*` 拿到上一步的结果（默认的或你给的）再改，通常是追加。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/WebMvcConfigurationSupport.java:978-983 -->
```java
List<HandlerExceptionResolver> exceptionResolvers = new ArrayList<>();
configureHandlerExceptionResolvers(exceptionResolvers);
if (exceptionResolvers.isEmpty()) {
	addDefaultHandlerExceptionResolvers(exceptionResolvers, contentNegotiationManager);
}
extendHandlerExceptionResolvers(exceptionResolvers);
```

## 实现者写什么

实现 `WebMvcConfigurer`，声明成 bean，只覆盖要用的方法。其余是空默认实现。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/WebMvcConfigurer.java:97-98 -->
```java
default void addInterceptors(InterceptorRegistry registry) {
}
```

## 写错了谁来拦

两家都给校验器：启动失败，根因是上面的 `IllegalStateException`。写了 `@Override` 时，方法签名写错在编译时发现。

拦不住的几种：

- 可累加的项没有查重。跨域配置里同一路径登记两次，后者静默盖掉前者：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/config/annotation/CorsRegistry.java:47-53 -->
```java
protected Map<String, CorsConfiguration> getCorsConfigurations() {
	Map<String, CorsConfiguration> configs = CollectionUtils.newLinkedHashMap(this.registrations.size());
	for (CorsRegistration registration : this.registrations) {
		configs.put(registration.getPathPattern(), registration.getCorsConfiguration());
	}
	return configs;
}
```

- 在异常解析器这类列表型的 `configure*` 里只想加一个，结果把默认的整套顶掉了，没有提示。
- 配置者没声明成 bean，或应用没开 `@EnableWebMvc`（也没有 Boot 的自动配置代开）：整个不生效，不报错。
- 调用次序就是注入 `List` 时按 `@Order`/`Ordered` 排出来的次序（`DefaultListableBeanFactory.resolveMultipleBeanCollection`）。没标顺序的几家之间不要依赖先后。

## 照着写

### 规则

1. 回调接口的方法都给空默认实现，模块只覆盖自己要的。检查：新模块不用写空方法。
2. 同一个键重复登记就启动失败。检查：两个模块登记同名规则，启动抛错。
3. 只能有一个的项，两家给了启动失败，点名两家。检查：错误信息里有两个模块名。
4. 默认项写明是「替换」还是「追加」；用了默认打一条日志。检查：没人给审批人时日志可见。
5. 模块调用次序按显式顺序值再按模块名，不靠注入次序。检查：打乱输入列表，结果不变。
6. 登记器只在装配阶段可写，建完冻结。检查：事后调用登记方法抛错。
7. 收齐后核对必需项，缺了启动失败。检查：去掉财务模块，启动抛错。
8. 任一回调抛错，整体启动失败，错误里带模块名。检查：让一个回调抛错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

record Expense(String id, long cents, String applicant) {}

interface ApprovalRule { Optional<String> requiredRole(Expense e); }

interface ApprovalConfigurer {                        // 规则 1：全部有空默认
    String module();
    default int order() { return 0; }
    default void addRules(RuleRegistry rules) { }
    default void addListeners(ListenerRegistry listeners) { }
    default Optional<Function<Expense, String>> approver() { return Optional.empty(); }
}

final class RuleRegistry {
    private final Map<String, ApprovalRule> rules = new LinkedHashMap<>();
    private boolean frozen;
    void add(String key, ApprovalRule rule) {
        if (frozen) throw new IllegalStateException("装配已结束: " + key);   // 规则 6
        Objects.requireNonNull(rule, "rule");
        // 规则 2：同一个键不许覆盖
        if (rules.putIfAbsent(key, rule) != null) throw new IllegalStateException("规则重复: " + key);
    }
    Map<String, ApprovalRule> freeze() {
        frozen = true;
        return Collections.unmodifiableMap(new LinkedHashMap<>(rules));
    }
}

final class ListenerRegistry {
    private final List<Consumer<Expense>> listeners = new ArrayList<>();
    private boolean frozen;
    void add(Consumer<Expense> listener) {
        if (frozen) throw new IllegalStateException("装配已结束");            // 规则 6
        listeners.add(Objects.requireNonNull(listener, "listener"));
    }
    List<Consumer<Expense>> freeze() {
        frozen = true;
        return List.copyOf(listeners);
    }
}

record ApprovalConfig(Map<String, ApprovalRule> rules, List<Consumer<Expense>> listeners,
                      Function<Expense, String> approver) {

    static ApprovalConfig assemble(List<ApprovalConfigurer> found, Set<String> mustHaveRules) {
        List<ApprovalConfigurer> sorted = found.stream()   // 规则 5：次序确定
                .sorted(Comparator.comparingInt(ApprovalConfigurer::order)
                        .thenComparing(ApprovalConfigurer::module))
                .toList();
        RuleRegistry registry = new RuleRegistry();
        ListenerRegistry listeners = new ListenerRegistry();
        Function<Expense, String> approver = null;
        String owner = null;
        Set<String> modules = new HashSet<>();
        for (ApprovalConfigurer c : sorted) {
            if (!modules.add(c.module()))             // 规则 5：模块名重复就排不出确定次序
                throw new IllegalStateException("模块名重复: " + c.module());
            Optional<Function<Expense, String>> mine;
            try {
                c.addRules(registry);
                c.addListeners(listeners);
                mine = Objects.requireNonNull(c.approver(), "approver");
            } catch (RuntimeException | Error e) {    // 规则 8：带上模块名
                throw new IllegalStateException("模块装配失败: " + c.module(), e);
            }
            if (mine.isPresent()) {
                // 规则 3：独占项两家给了就失败
                if (approver != null)
                    throw new IllegalStateException("审批人来源不唯一: " + owner + " / " + c.module());
                approver = mine.get();
                owner = c.module();
            }
        }
        if (approver == null) {                       // 规则 4：这一项是「替换」默认
            System.out.println("用默认审批人: admin");
            approver = e -> "admin";
        }
        Map<String, ApprovalRule> rules = registry.freeze();
        Set<String> missing = new HashSet<>(mustHaveRules);
        missing.removeAll(rules.keySet());
        // 规则 7：缺必需项启动失败
        if (!missing.isEmpty()) throw new IllegalStateException("缺少规则: " + missing);
        return new ApprovalConfig(rules, listeners.freeze(), approver);
    }
}

final class FinanceModule implements ApprovalConfigurer {
    public String module() { return "finance"; }
    @Override public void addRules(RuleRegistry rules) {
        rules.add("finance.large",
                e -> e.cents() > 500_000 ? Optional.of("CFO") : Optional.empty());
    }
}
final class AuditModule implements ApprovalConfigurer {
    public String module() { return "audit"; }
    @Override public void addListeners(ListenerRegistry listeners) {
        listeners.add(e -> System.out.println("审计记录 " + e.id()));
    }
}

final class ExpenseService {                          // 调用方
    record Ticket(String approver, Set<String> roles) {}
    private final ApprovalConfig config;
    private final Map<String, Ticket> tickets = new java.util.concurrent.ConcurrentHashMap<>();
    ExpenseService(ApprovalConfig config) { this.config = config; }

    Ticket submit(Expense e) {
        Objects.requireNonNull(e, "expense");
        Set<String> roles = new TreeSet<>();
        config.rules().values().forEach(r -> r.requiredRole(e).ifPresent(roles::add));
        Ticket t = new Ticket(config.approver().apply(e), Collections.unmodifiableSet(roles));
        Ticket old = tickets.putIfAbsent(e.id(), t);  // 同一单只建一次
        if (old != null) return old;
        for (Consumer<Expense> listener : config.listeners()) {
            try { listener.accept(e); }               // 通知失败不影响提交
            catch (RuntimeException ex) { System.err.println("监听失败 " + e.id() + ": " + ex); }
        }
        return t;
    }
}

final class App {                                     // 装配；有 Spring 时直接注入 List<ApprovalConfigurer>
    static ExpenseService boot() {
        return new ExpenseService(ApprovalConfig.assemble(
                List.of(new FinanceModule(), new AuditModule()), Set.of("finance.large")));
    }
}
```

### 边界情况

- 空输入或 null：没有任何配置者时，必需规则清单非空就启动失败。null 单据、null 规则抛错。
- 重复：规则键重复启动失败。同一单重复提交返回第一次的结果，不再通知。监听者不查重。
- 重入与并发：装配单线程做一次；建完只读。监听者要自己线程安全。
- 失败或超时：规则抛错时提交失败，不建单。监听失败只记日志，会丢通知，不能丢的要先写出件表再发。监听卡住没有超时。
- 上限与长时间运行：单据表在内存里只增不减，业务里要落库。

### 和规格卡不一样的地方

- 规格卡要求「标记接口加级别注解」，部件是被执行的入口。这里部件是往配置里添内容的回调，用顺序值。**这里照本页**：要合并的是配置项，没有「级别」可言。启动步骤类的需求听规格卡。
- 规格卡要求启动时校验重名。框架只对独占项校验，跨域路径这类静默覆盖。**听规格卡**。
- 规格卡要求能按名字关掉部件。骨架没做，需要时在 `assemble` 里按模块名过滤。**听规格卡**。
