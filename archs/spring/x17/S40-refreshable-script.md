# 隔一会儿看文件改没改，改了才重建（RefreshableScriptTargetSource）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 `Z08-15`，贴合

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

1. 取对象只走 `get()`。调用方不长期持有返回值。检查：没有把它存进字段的代码。
2. 先读版本，再读内容。检查：读内容途中改文件，下次仍会重建。
3. 版本用“不相等”比，不用“大于”。检查：回滚旧文件能生效。
4. **重建成功后才记新版本**。失败继续用旧对象，记错误日志，下个间隔重试。检查：放一个坏脚本，日志持续报错。
5. 间隔写成显式配置，并告诉业务“最多旧这么久”。
6. 重建慢就让别的线程先用旧对象（见同目录的 S40-message-reload）。

示意，已编译，未运行（Java）：

<!-- stub: record Rule(String text) {} static Rule compile(String s) { return new Rule(s); } -->
<!-- stub: interface Log { void error(String m, Throwable e); } static Log log; -->

```text
class RuleHolder {
    private final Path file;
    private final long delayMillis;
    private Rule rule;                       // 上一次成功的对象
    private long version = -1, lastCheck;
    RuleHolder(Path file, long delayMillis) { this.file = file; this.delayMillis = delayMillis; }

    synchronized Rule get() {                // 重建时别人会等；重建慢见规则 6
        long now = System.currentTimeMillis();
        if (rule == null || now - lastCheck > delayMillis) {
            lastCheck = now;
            try {
                long v = Files.getLastModifiedTime(file).toMillis();   // 先读版本
                if (rule == null || v != version) {
                    Rule fresh = compile(Files.readString(file));      // 再读内容
                    rule = fresh;
                    version = v;                                       // 成功才记
                }
            }
            catch (Exception ex) {
                if (rule == null) throw new IllegalStateException(ex);
                log.error("规则重载失败，继续用旧的", ex);
            }
        }
        return rule;
    }
}
```

和规格卡不一样的地方：

- 版本是文件修改时间，不是只增的计数。
- 不是每次使用都比，有最小间隔。
- 版本在重建成功之前就记下了，失败后不重试（推断）。
