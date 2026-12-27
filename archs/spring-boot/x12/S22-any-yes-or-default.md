# 任一方赞成就定，没人表态按缺省（EndpointExposureOutcomeContributor）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z15-12`](cases/Z15-12.md)，贴合；[`Z25-04`](cases/Z25-04.md)，贴合

## 什么时候照它写

几方各自有理由放行，有一方说行就行；谁都没说时按事先写明的结论办，事后要答得出是谁定的。
例子：退款能不能走快速通道，会员模块、小额模块、商户担保模块任一赞成就走，没人表态走人工。
什么时候别用：任一方能否决（用 [首个拒绝即停](../../spring/x12/S22-exclude-filter.md) 或 [有赞成有否决](../../spring-security/x12/S22-allow-deny-vote.md)）；要收齐全部理由（用 [全部问完](../../spring/x12/S22-collect-all.md)）。

## 框架固定的流程

管理端点要不要建：先过总开关（访问级别为 NONE 直接否，这一步能否决），再进表决。

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/endpoint/condition/OnAvailableEndpointCondition.java:110-117 -->
```java
		ConditionOutcome accessOutcome = getAccessOutcome(environment, endpointAnnotation, endpointId, message);
		if (!accessOutcome.isMatch()) {
			return accessOutcome;
		}
		ConditionOutcome exposureOutcome = getExposureOutcome(context, conditionAnnotation, endpointAnnotation,
				endpointId, message);
		return (exposureOutcome != null) ? exposureOutcome : ConditionOutcome.noMatch(message.because("not exposed"));
	}
```

表决是挨个问，第一个赞成就返回；`null` 和「不匹配」都等于没表态：

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/endpoint/condition/OnAvailableEndpointCondition.java:132-144 -->
```java
	private @Nullable ConditionOutcome getExposureOutcome(ConditionContext context,
			MergedAnnotation<ConditionalOnAvailableEndpoint> conditionAnnotation,
			MergedAnnotation<Endpoint> endpointAnnotation, EndpointId endpointId, Builder message) {
		Set<EndpointExposure> exposures = getExposures(conditionAnnotation);
		Set<EndpointExposureOutcomeContributor> outcomeContributors = getExposureOutcomeContributors(context);
		for (EndpointExposureOutcomeContributor outcomeContributor : outcomeContributors) {
			ConditionOutcome outcome = outcomeContributor.getExposureOutcome(endpointId, exposures, message);
			if (outcome != null && outcome.isMatch()) {
				return outcome;
			}
		}
		return null;
	}
```

建表模式缺省值是同一个形状：没显式配 `ddl-auto` 时才算；不是内嵌库直接 `none`，不问；内嵌库上问各迁移工具「这个库是不是你在管」，任一说是就不自动建表，没人说就 `create-drop`。注意内嵌库上的缺省值是会删表的那个。

<!-- src: module/spring-boot-hibernate/src/main/java/org/springframework/boot/hibernate/autoconfigure/HibernateDefaultDdlAutoProvider.java:30-48 -->
```java
	String getDefaultDdlAuto(DataSource dataSource) {
		if (!EmbeddedDatabaseConnection.isEmbedded(dataSource)) {
			return "none";
		}
		SchemaManagement schemaManagement = getSchemaManagement(dataSource);
		if (SchemaManagement.MANAGED.equals(schemaManagement)) {
			return "none";
		}
		return "create-drop";
	}

	@Override
	public SchemaManagement getSchemaManagement(DataSource dataSource) {
		return StreamSupport.stream(this.providers.spliterator(), false)
			.map((provider) -> provider.getSchemaManagement(dataSource))
			.filter(SchemaManagement.MANAGED::equals)
			.findFirst()
			.orElse(SchemaManagement.UNMANAGED);
	}
```

读法：

- 两处循环都没有 `try`。一个表态的抛错，后面的不问，异常往上走，这一步没有结论。
- 建表这处只有赞成方向是安全的。迁移工具没登记提供方，就等于没表态，内嵌库上照样建删表，不报错。
- 端点这处的结论带原因，原因里写的是哪条属性；建表这处只剩一个枚举，说不出是谁定的。

## 实现者写什么

实现表态接口。自带的实现：名单匹配上就赞成，否则返回 `null`，不投反对票。

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/endpoint/condition/OnAvailableEndpointCondition.java:195-202 -->
```java
		public @Nullable ConditionOutcome getExposureOutcome(EndpointId endpointId, Set<EndpointExposure> exposures,
				ConditionMessage.Builder message) {
			if (exposures.contains(this.exposure) && this.filter.match(endpointId)) {
				return ConditionOutcome
					.match(message.because("marked as exposed by a '" + this.property + "' property"));
			}
			return null;
		}
```

外部实现通过 `spring.factories` 登记，排在自带的后面：

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/endpoint/condition/OnAvailableEndpointCondition.java:156-161 -->
```java
			contributors = new LinkedHashSet<>();
			contributors.add(new StandardExposureOutcomeContributor(environment, EndpointExposure.WEB));
			if (environment.getProperty(JMX_ENABLED_KEY, Boolean.class, false)) {
				contributors.add(new StandardExposureOutcomeContributor(environment, EndpointExposure.JMX));
			}
			contributors.addAll(loadExposureOutcomeContributors(context.getClassLoader(), environment));
```

## 写错了谁来拦

编译器查签名。漏登记一个表态方没有任何提示，结果就是走缺省。这段代码不打印清单里实际有谁。抛错在启动时让装配失败。

## 照着写

### 规则

1. 表态只有两种：赞成（带理由）和没表态。要否决的不放进这张清单。检查：表态类型里没有「反对」。
2. 第一个赞成就定，按登记顺序问；顺序只在装配处写一次。检查：两个都赞成时，结论里总是排前面的那个。
3. 结论带「谁定的、为什么」，缺省定的就写「缺省」。检查：任何结论的 `decidedBy` 都非空。
4. 缺省值是必填参数，没有隐含默认。检查：构造钩子不给缺省值编不过或启动失败。
5. 抛错或返回 `null` 算没表态，记名字和异常，继续问；没人赞成且有人出过错时，用单独写明的「出错缺省」，它取风险小的那个结果。检查：唯一的表态者抛错，结论是出错缺省。
6. 启动时查重名、查点名必需的表态方在不在，并把清单和缺省打出来。检查：拿掉必需方，启动失败。
7. 表态方只读，不占资源、不写库；因为排在后面的可能根本不被问到。检查：接口只收不可变对象。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Refund(String orderId, long cents, String memberLevel) {}

// 规则 1：只有赞成和没表态
sealed interface Ballot {
    record Yes(String why) implements Ballot {}
    record Silent() implements Ballot {}
}

// 规则 7：只拿得到不可变的请求
interface FastLaneVoter {
    Ballot vote(Refund refund);
}

record Voter(String name, FastLaneVoter rule) {}

enum Lane { FAST, MANUAL }

// 规则 3：结论带是谁定的
record Decision(Lane lane, String decidedBy, String why) {}

interface Log {
    void info(String message);

    void warn(String message, Throwable cause);
}

final class AnyYes {
    private final List<Voter> voters;
    private final Lane whenSilent;
    private final Lane whenError;
    private final Log log;

    AnyYes(List<Voter> voters, Set<String> required, Lane whenSilent, Lane whenError, Log log) {
        // 规则 2：顺序就是传入的顺序，复制后不再变
        this.voters = List.copyOf(voters);
        // 规则 4：两个缺省都必填
        this.whenSilent = Objects.requireNonNull(whenSilent, "whenSilent");
        this.whenError = Objects.requireNonNull(whenError, "whenError");
        this.log = Objects.requireNonNull(log, "log");
        // 规则 6：查重名、查必需方、打印
        Set<String> names = new LinkedHashSet<>();
        for (Voter v : this.voters) {
            if (!names.add(v.name())) {
                throw new IllegalStateException("表态方重名：" + v.name());
            }
        }
        if (!names.containsAll(required)) {
            throw new IllegalStateException("缺必需的表态方：" + required + "，现有：" + names);
        }
        log.info("快速通道表态方：" + names + "；没人表态=" + whenSilent + "；有人出错=" + whenError);
    }

    Decision decide(Refund refund) {
        Objects.requireNonNull(refund, "refund");
        List<String> failed = new ArrayList<>();
        for (Voter v : voters) {
            try {
                Ballot ballot = Objects.requireNonNull(v.rule().vote(refund), "返回了 null");
                // 规则 2：第一个赞成就停
                if (ballot instanceof Ballot.Yes yes) {
                    return new Decision(Lane.FAST, v.name(), yes.why());
                }
            } catch (RuntimeException ex) {
                // 规则 5：出错算没表态，记下来继续问
                log.warn("表态方 " + v.name() + " 出错，订单 " + refund.orderId(), ex);
                failed.add(v.name());
            }
        }
        // 规则 5：有人出过错，用出错缺省
        return failed.isEmpty()
                ? new Decision(whenSilent, "缺省", "没有人表态")
                : new Decision(whenError, "缺省", "出错的表态方：" + failed);
    }
}

final class RefundService {
    private final AnyYes fastLane;
    private final Log log;

    RefundService(Log log) {
        this.log = log;
        FastLaneVoter vip = r -> "VIP".equals(r.memberLevel())
                ? new Ballot.Yes("VIP 会员") : new Ballot.Silent();
        FastLaneVoter small = r -> r.cents() <= 5_000
                ? new Ballot.Yes("金额不超过 50 元") : new Ballot.Silent();
        this.fastLane = new AnyYes(List.of(new Voter("vip", vip), new Voter("small", small)),
                Set.of("small"), Lane.MANUAL, Lane.MANUAL, log);
    }

    Lane route(Refund refund) {
        Decision d = fastLane.decide(refund);
        log.info("订单 " + refund.orderId() + " 走 " + d.lane() + "，由 " + d.decidedBy() + " 定：" + d.why());
        return d.lane();
    }
}
```

### 边界情况

- 空输入或 null：请求为 null 抛错；清单里有 null 元素时 `List.copyOf` 抛错。空清单合法，结论是「没人表态」缺省，启动日志看得见。
- 重复或重入：表态只读，重复问无害。
- 并发：清单构造后不变，方法里只用局部变量。表态方自己的状态要自己保证安全。
- 失败或超时：抛错见规则 5。`Error` 不接。表态方去调外部系统时，骨架没有处理超时，业务里要给它总期限，超时按抛错算。
- 数量上限：没有限制。
- 长时间运行：清单固定。要热更新就整个新建一个 `AnyYes`，建成功再换引用。

### 和规格卡不一样的地方

- 规格卡的合并例子是首个否决即止或取最严；这里是任一赞成。合并方向照本页，因为业务要的就是一方说行就行；空清单结论、记下是谁听规格卡。规格卡用顺序号定次序，这里用装配处写死的清单顺序代替，照本页：次序只影响记下是谁定的，不影响走哪条道。
- 规格卡硬规则 9 说模块抛错算拒绝，框架抛错直接让启动失败。规则 5 是记下后继续问：后面有人赞成照样放行，没人赞成才走出错缺省。这里照本页：没有否决权的清单里，一个模块坏了不该盖掉别人的赞成。启动期做一次性决定（比如要不要删表）时照框架，让它失败。
- 规格卡 R11、硬规则 10 要求全员没意见的结论和空栈缺省分开写。本页空清单和全都 `Silent` 共用 `whenSilent` 一个值。**听规格卡**：另加一个空栈缺省参数，两个都填 `MANUAL`，改其中一个不带动另一个。
