# 失败后挨个问谁能讲清原因（FailureAnalyzers）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z01-07`](cases/Z01-07.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

启动或批处理任务失败时，运维看到一屏堆栈不知道怎么办。要把认得的错翻成「出了什么事、怎么改」，各模块只认自己的错，认不得的照原样给出。
业务例子：夜间结算任务失败，账号过期、对账文件缺列，各给一句处理办法。
什么时候别用：要把错误转成接口返回码或决定重试，照 [出错后挨个问谁能翻译](../../spring/x1/S04-error-translation-chain.md)。

## 框架固定的流程

装载所有诊断器，构造失败的跳过（只记 trace 日志）。末尾固定垫一个，认代码里主动带着说明抛出的异常。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/diagnostics/FailureAnalyzers.java:56-62 -->
```java
	private static List<FailureAnalyzer> loadFailureAnalyzers(@Nullable ConfigurableApplicationContext context,
			SpringFactoriesLoader springFactoriesLoader) {
		List<FailureAnalyzer> analyzers = new ArrayList<>(springFactoriesLoader.load(FailureAnalyzer.class,
				getArgumentResolver(context), FailureHandler.logging(logger)));
		analyzers.add(FailureAnalyzedException::analyze);
		return Collections.unmodifiableList(analyzers);
	}
```

按顺序问，第一个给出结果的胜出。某个诊断器自己抛错，只记一条 trace，接着问下一个。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/diagnostics/FailureAnalyzers.java:79-92 -->
```java
	private @Nullable FailureAnalysis analyze(Throwable failure, List<FailureAnalyzer> analyzers) {
		for (FailureAnalyzer analyzer : analyzers) {
			try {
				FailureAnalysis analysis = analyzer.analyze(failure);
				if (analysis != null) {
					return analysis;
				}
			}
			catch (Throwable ex) {
				logger.trace(LogMessage.format("FailureAnalyzer %s failed", analyzer), ex);
			}
		}
		return null;
	}
```

常用基类沿 cause 链找自己认的异常类型。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/diagnostics/AbstractFailureAnalyzer.java:52-61 -->
```java
	@SuppressWarnings("unchecked")
	protected final <E extends Throwable> @Nullable E findCause(@Nullable Throwable failure, Class<E> type) {
		while (failure != null) {
			if (type.isInstance(failure)) {
				return (E) failure;
			}
			failure = failure.getCause();
		}
		return null;
	}
```

最外层：诊断过程抛什么都吞掉，照常打印原始异常。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:832-843 -->
```java
	private void reportFailure(Collection<SpringBootExceptionReporter> exceptionReporters, Throwable failure) {
		try {
			for (SpringBootExceptionReporter reporter : exceptionReporters) {
				if (reporter.reportException(failure)) {
					registerLoggedException(failure);
					return;
				}
			}
		}
		catch (Throwable ex) {
			// Continue with normal handling of the original failure
		}
```

## 实现者写什么

继承基类，声明认哪种异常，返回说明或 `null`，再到清单文件里登记一行。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/diagnostics/analyzer/ValidationExceptionFailureAnalyzer.java:30-43 -->
```java
	@Override
	protected @Nullable FailureAnalysis analyze(Throwable rootFailure, ValidationException cause) {
		String message = cause.getMessage();
		if (message == null) {
			message = "";
		}
		if (cause instanceof NoProviderFoundException || message.startsWith(JAVAX_MISSING_IMPLEMENTATION_MESSAGE)
				|| message.startsWith(JAKARTA_MISSING_IMPLEMENTATION_MESSAGE)) {
			return new FailureAnalysis(
					"The Bean Validation API is on the classpath but no implementation could be found",
					"Add an implementation, such as Hibernate Validator, to the classpath", cause);
		}
		return null;
	}
```

## 写错了谁来拦

- 诊断器里有 bug，只在 trace 级别留一行。表现是「这个错怎么没有说明了」。要给每个诊断器写测试。
- 忘了登记，不会有任何提示。
- 返回 `null` 表示不认。认了类型但内容对不上时必须返回 `null`，否则把后面更合适的挡住。
- 先到先得，两个诊断器认同一类异常时，只看排序。

## 照着写

### 规则

1. 诊断器按固定顺序问，第一个给出结果的胜出；不认返回空。检查：顺序写在一个列表里。
2. 按异常类型认领，沿 cause 链找，链里有环也能停。检查：有访问过的集合。
3. 一个诊断器构造或分析时抛错，记一条看得见的日志，继续问下一个。检查：日志级别是 WARNING。
4. 都不认就打出原始异常。检查：兜底分支带上异常对象。
5. 诊断和输出的任何抛错都不能顶掉原异常；任务入口最后仍抛原异常。检查：`report` 不向外抛。
6. 说明里凡是来自配置的值，按键名遮掉秘密；自己抛的异常消息里不放秘密值。检查：口令键的值在输出里是 `***`。
7. 每条说明必须同时有「出了什么事」和「怎么改」。检查：缺一项构造就失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;

record Diagnosis(String what, String action) {
    Diagnosis {
        // 规则 7
        if (what == null || what.isBlank() || action == null || action.isBlank()) {
            throw new IllegalArgumentException("说明必须同时写出了什么事和怎么改");
        }
    }
}

interface Explainer { Optional<Diagnosis> explain(Throwable failure); }

final class ByCause<T extends Throwable> implements Explainer {
    private final Class<T> type;
    private final Function<T, Optional<Diagnosis>> body;

    ByCause(Class<T> type, Function<T, Optional<Diagnosis>> body) { this.type = type; this.body = body; }

    public Optional<Diagnosis> explain(Throwable failure) {
        // 规则 2：沿 cause 链找，记住走过的
        Set<Throwable> seen = Collections.newSetFromMap(new IdentityHashMap<>());
        for (Throwable t = failure; t != null && seen.add(t); t = t.getCause()) {
            if (type.isInstance(t)) return body.apply(type.cast(t));
        }
        return Optional.empty();
    }
}

final class BadSetting extends RuntimeException {
    final String key;
    final String value;   // 不进异常消息
    BadSetting(String key, String value) { super("配置无效：" + key); this.key = key; this.value = value; }

    String shownValue() {
        // 规则 6：按键名遮
        String k = key.toLowerCase(Locale.ROOT);
        boolean secret = List.of("password", "secret", "token", "key", "url").stream().anyMatch(k::contains);
        return secret ? "***" : value;
    }
}

final class FailureReporter {
    private static final System.Logger LOG = System.getLogger("failure");
    private final List<Explainer> explainers = new ArrayList<>();
    private final Consumer<Diagnosis> output;

    FailureReporter(List<Supplier<Explainer>> factories, Consumer<Diagnosis> output) {
        this.output = output;
        for (Supplier<Explainer> f : factories) {
            try {
                explainers.add(Objects.requireNonNull(f.get()));
            } catch (Throwable e) {
                LOG.log(System.Logger.Level.WARNING, "诊断器建不出来，跳过", e);   // 规则 3
            }
        }
    }

    // 规则 5：本方法不向外抛
    void report(Throwable failure) {
        try {
            for (Explainer explainer : explainers) {   // 规则 1
                Optional<Diagnosis> found;
                try {
                    found = Objects.requireNonNull(explainer.explain(failure));
                } catch (Throwable e) {
                    LOG.log(System.Logger.Level.WARNING, "诊断器出错，问下一个", e);   // 规则 3
                    continue;
                }
                if (found.isPresent()) {
                    output.accept(found.get());   // 输出抛错走外层，不再问别的诊断器
                    LOG.log(System.Logger.Level.DEBUG, "原始异常", failure);
                    return;
                }
            }
        } catch (Throwable e) {
            LOG.log(System.Logger.Level.WARNING, "诊断过程出错", e);
        }
        LOG.log(System.Logger.Level.ERROR, "结算任务失败", failure);   // 规则 4
    }
}

interface SettlementStep { void run(String day); }

final class SettlementJob {
    private final SettlementStep step;
    private final FailureReporter reporter;

    SettlementJob(SettlementStep step, FailureReporter reporter) { this.step = step; this.reporter = reporter; }

    void run(String day) {
        try {
            step.run(Objects.requireNonNull(day, "day"));
        } catch (RuntimeException | Error e) {
            reporter.report(e);
            throw e;   // 规则 5：调用方拿到的还是原异常
        }
    }
}

final class App {
    // 装配：顺序就是这个列表
    static SettlementJob wire(SettlementStep step) {
        List<Supplier<Explainer>> factories = List.of(
                () -> new ByCause<>(BadSetting.class, e -> Optional.of(new Diagnosis(
                        "配置 " + e.key + " 的值无效：" + e.shownValue(), "改正后重跑当天结算"))),
                () -> new ByCause<>(java.nio.file.NoSuchFileException.class, e -> Optional.of(new Diagnosis(
                        "找不到文件 " + e.getFile(), "确认渠道账单已下载，再重跑"))));
        return new SettlementJob(step, new FailureReporter(factories,
                d -> System.err.println("问题：" + d.what() + System.lineSeparator() + "处理：" + d.action())));
    }
}
```

### 边界情况

- 空输入或 null：诊断器返回空表示不认；返回 `null` 按诊断器出错处理。
- 重复或重入：同一异常重复上报只是重复打印。
- 并发：清单建好后只读。
- 失败或超时后结果不明：这里只解释原因，不重试；任务能否重跑由结算步骤的幂等保证。
- 数量或时间上限：cause 链有环靠访问集合停下。诊断器里不要做慢调用，骨架没有给它设期限。
- 长时间运行：清单不热更新。
- 一个回调抛错：后面的照问；输出抛错则落到打原始异常。

### 和规格卡不一样的地方

- 规格卡把出错时停还是继续当作整条链统一选的一项。这里选继续：诊断器抛错算「没认领」。这里照本页：它只是在解释，不能让解释本身的错盖住真正的故障。
- 规格卡要求没人认领时统一处理并记一笔。这里照规格卡，打原始异常。
