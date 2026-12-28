# 隔一会儿看文件改没改，改了才重建（RefreshableScriptTargetSource）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 `Z08-15`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

手里拿着一个造起来很贵的对象，源头是个会被别人改的文件或记录。改的人不通知你。你在**用的时候**看一眼修改时间，而且限制多久看一次。

业务例子：风控规则脚本放在文件里，运营改完，几秒内新订单按新规则判。

别用的时候：改完必须立刻生效（这里正常情况下也要旧最多一个间隔）；或读源头版本本身就很贵。

## 框架固定的流程

每次取对象都过这里：

<!-- src: spring-aop/src/main/java/org/springframework/aop/target/dynamic/AbstractRefreshableTargetSource.java:64-70 -->
```java
	@Override
	public final synchronized @Nullable Object getTarget() {
		if ((refreshCheckDelayElapsed() && requiresRefresh()) || this.targetObject == null) {
			refresh();
		}
		return this.targetObject;
	}
```

间隔没到，根本不问版本。间隔小于 0 表示从不检查：

<!-- src: spring-aop/src/main/java/org/springframework/aop/target/dynamic/AbstractRefreshableTargetSource.java:100-109 -->
```java
		long currentTimeMillis = System.currentTimeMillis();

		if (this.lastRefreshCheck < 0 || currentTimeMillis - this.lastRefreshCheck > this.refreshCheckDelay) {
			// Going to perform a refresh check - update the timestamp.
			this.lastRefreshCheck = currentTimeMillis;
			logger.debug("Refresh check delay elapsed - checking whether refresh is required");
			return true;
		}

		return false;
```

整个 `getTarget` 是 `synchronized`。所以只有一个线程重建，别的线程等它。

## 实现者写什么

子类只回答“要不要重建”：

<!-- src: spring-context/src/main/java/org/springframework/scripting/support/RefreshableScriptTargetSource.java:58-61 -->
```java
	@Override
	protected boolean requiresRefresh() {
		return this.scriptFactory.requiresScriptedObjectRefresh(this.scriptSource);
	}
```

最后落到比修改时间。注意读脚本内容时，**先**记时间，**后**读内容：

<!-- src: spring-context/src/main/java/org/springframework/scripting/support/ResourceScriptSource.java:88-101 -->
```java
	public String getScriptAsString() throws IOException {
		synchronized (this.lastModifiedMonitor) {
			this.lastModified = retrieveLastModifiedTime();
		}
		Reader reader = this.resource.getReader();
		return FileCopyUtils.copyToString(reader);
	}

	@Override
	public boolean isModified() {
		synchronized (this.lastModifiedMonitor) {
			return (this.lastModified < 0 || retrieveLastModifiedTime() > this.lastModified);
		}
	}
```

先记后读，保证记下的时间不比内容新。

Groovy（BeanShell 版也一样）多看一个标志：类型检查时已经读过新脚本，对象还没换：

<!-- src: spring-context/src/main/java/org/springframework/scripting/groovy/GroovyScriptFactory.java:283-286 -->
```java
	public boolean requiresScriptedObjectRefresh(ScriptSource scriptSource) {
		synchronized (this.scriptClassMonitor) {
			return (scriptSource.isModified() || this.wasModifiedForTypeCheck);
		}
```

## 写错了谁来拦

脚本编译失败：

<!-- src: spring-context/src/main/java/org/springframework/scripting/groovy/GroovyScriptFactory.java:241-245 -->
```java
			catch (CompilationFailedException ex) {
				this.scriptClass = null;
				this.scriptResultClass = null;
				throw new ScriptCompilationException(scriptSource, ex);
			}
```

异常会抛给触发重建的那一次调用。**之后就静了**（按代码推断，未运行）：读内容时已经记下新时间，过了间隔 `isModified()` 是 `false`，于是继续用旧对象，也不重试，直到文件再被改。

别的坑：

- `isModified` 用 `>`。回滚成修改时间更早的旧文件，发现不了。
- 读不到修改时间时返回 0，当作没改。
- `requiresRefresh()` 默认返回 `true`。子类忘了覆盖，就每个间隔都重建。
- 重建慢时，所有调用方排队。
- 开了刷新时，`proxy-target-class` 用在非 groovy 脚本上，创建这个 bean 时报错。

## 照着写

### 规则

1. 取对象只走 `get()`，调用方不长期持有返回值。检查：没有代码把它存进字段。
2. 启动时先建成一次。检查：坏脚本启动直接失败。
3. 先读版本，再读内容。检查：读内容途中改文件，下次仍会重建。
4. 版本用“不相等”比。检查：回滚旧文件能生效。
5. 重建成功后才记新版本；失败沿用旧对象、记错误，下个间隔重试。检查：放一个坏脚本，日志持续报错。
6. 间隔写成显式配置，并告诉业务“最多旧这么久”。检查：间隔是构造参数。
7. 重建慢时不照本页的整段加锁，改用 [S40-message-reload](S40-message-reload.md) 的抢锁。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.file.*;
import java.time.Duration;
import java.util.function.*;

interface RiskRule { boolean reject(long amountCents); }

final class Reloading<T> {
    private final Path file;
    private final Function<String, T> compiler;     // 编译不过就抛
    private final long delayNanos;
    private T current;                              // 上一次成功的对象
    private long version;
    private long lastCheck;

    Reloading(Path file, Function<String, T> compiler, Duration delay) {   // 规则 6
        if (delay.isNegative()) throw new IllegalArgumentException("间隔不能为负");
        this.file = file;
        this.compiler = compiler;
        this.delayNanos = delay.toNanos();
        try {                                       // 规则 2
            rebuild(modified());
        } catch (Exception ex) {
            throw new IllegalStateException("规则首次加载失败：" + file, ex);
        }
        lastCheck = System.nanoTime();
    }

    synchronized T get() {
        long now = System.nanoTime();
        if (now - lastCheck >= delayNanos) {
            lastCheck = now;
            try {
                long v = modified();                // 规则 3：先读版本
                if (v != version) rebuild(v);       // 规则 4
            } catch (Exception ex) {                // 规则 5：版本没记，下个间隔再试
                System.getLogger("rule").log(System.Logger.Level.ERROR, "规则重载失败，沿用旧的", ex);
            }
        }
        return current;
    }

    private long modified() throws java.io.IOException {
        return Files.getLastModifiedTime(file).toMillis();
    }

    private void rebuild(long v) throws java.io.IOException {
        T fresh = compiler.apply(Files.readString(file));
        current = java.util.Objects.requireNonNull(fresh);
        version = v;                                // 规则 5：成功才记
    }
}

/** 装配和调用方。 */
final class OrderRisk {
    private final Reloading<RiskRule> rule;
    OrderRisk(Path file) {
        rule = new Reloading<>(file, text -> {
            long limit = Long.parseLong(text.strip());
            return amount -> amount > limit;
        }, Duration.ofSeconds(5));
    }
    boolean accept(long amountCents) {
        return !rule.get().reject(amountCents);     // 规则 1：每次现取
    }
}
```

### 边界情况

- 空输入或 null：空文件编译抛异常，沿用旧规则；编译结果为 null 同样处理。
- 重复或重入：编译函数里不要调 `get`。
- 并发：`get` 整段加锁，只有一个线程重建，别人等。
- 失败或超时：文件不见了、坏了都沿用旧规则并记错误。没有超时，编译要快。
- 数量或时间上限：最多旧一个间隔。连续失败没有最长限制，要配告警。
- 长时间运行：只留一个对象。
- 修改时间精度有限，同一刻改两次可能漏掉第二次。写文件用“写临时文件再改名”，避免读到半个。
- 多实例：各看各的文件。

### 和规格卡不一样的地方

- 版本是文件修改时间，不是只增的计数。单机文件听本页。
- 不是每次使用都比，有最小间隔。要求马上生效的听规格卡。
- 框架在重建成功前就记下版本，失败后不重试（推断）。听本页规则 5。
- 规格卡现在要求用旧值的有最长可用时长，没有期限的必须写明（R8，硬规则 6）。本页读不到修改时间时一直用旧对象。听规格卡：定义里写一个时长，或写明“不设上限”。
