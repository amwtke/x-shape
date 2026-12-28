# 异步任务带上提交人身份，跑完恢复线程（DelegatingSecurityContextRunnable）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z03-04`](cases/Z03-04.md)，贴合；[`Z03-05`](cases/Z03-05.md)，贴合

## 什么时候照它写

任务丢给线程池后，里面还要按「是谁发起的」判权限、记审计。
例子：客服点「导出退款明细」，后台线程生成文件时只能导出该客服看得到的数据。
别什么时候用：身份能当参数直接传给任务时，传参更简单。进程重启后还要跑的任务，线程里的身份带不过去，要把发起人编号写进任务记录。

## 框架固定的流程

包装一个任务时记下当前身份（不给身份时取当前上下文对象的引用，不是副本）：

<!-- src: core/src/main/java/org/springframework/security/concurrent/DelegatingSecurityContextRunnable.java:82-89 -->
```java
	private DelegatingSecurityContextRunnable(Runnable delegate, SecurityContext securityContext,
			boolean explicitSecurityContextProvided) {
		Assert.notNull(delegate, "delegate cannot be null");
		Assert.notNull(securityContext, "securityContext cannot be null");
		this.delegate = delegate;
		this.delegateSecurityContext = securityContext;
		this.explicitSecurityContextProvided = explicitSecurityContextProvided;
	}
```

执行时装上，`finally` 里换回原来的：

<!-- src: core/src/main/java/org/springframework/security/concurrent/DelegatingSecurityContextRunnable.java:92-108 -->
```java
	public void run() {
		this.originalSecurityContext = this.securityContextHolderStrategy.getContext();
		try {
			this.securityContextHolderStrategy.setContext(this.delegateSecurityContext);
			this.delegate.run();
		}
		finally {
			SecurityContext emptyContext = this.securityContextHolderStrategy.createEmptyContext();
			if (emptyContext.equals(this.originalSecurityContext)) {
				this.securityContextHolderStrategy.clearContext();
			}
			else {
				this.securityContextHolderStrategy.setContext(this.originalSecurityContext);
			}
			this.originalSecurityContext = null;
		}
	}
```

线程池包装类在提交时给每个任务套上这一层：

<!-- src: core/src/main/java/org/springframework/security/concurrent/DelegatingSecurityContextExecutor.java:63-66 -->
```java
	@Override
	public final void execute(Runnable task) {
		this.delegate.execute(wrap(task));
	}
```

## 实现者写什么

只换线程池：把原线程池包一层，提交任务的代码不改。构造时给了固定身份的话，所有任务都用那个身份；不给就用提交那一刻的。

## 写错了谁来拦

参数为 `null` 构造时抛错。忘了用包装过的线程池，没有任何检查，任务里拿到空身份或线程上残留的身份。

## 照着写

### 规则

1. 提交时取身份的不可变快照。检查：提交后改当前身份，任务看到的不变。
2. 执行完在 `finally` 里恢复线程原值，原来没有就清除。检查：任务抛错后，同一线程取不到身份。
3. 原值存在局部变量里，不放进包装对象的字段。检查：同一个任务对象并发跑两次，互不影响。
4. 业务代码只拿得到包装过的线程池。检查：裸线程池只在装配处出现。
5. 提交时没有身份就拒绝；系统任务走单独的入口，显式给系统身份。检查：未登录提交，抛错。
6. 执行时重新查权限，不信提交时带来的角色。检查：提交后撤权，任务失败。
7. 日志只记用户编号，不记令牌。检查：身份对象里没有凭证字段。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.Executor;

// 规则 1、7：不可变，不含凭证
record Identity(String userId) {
    Identity { Objects.requireNonNull(userId); }
}

final class CurrentIdentity {
    private static final ThreadLocal<Identity> HOLDER = new ThreadLocal<>();

    static Optional<Identity> get() { return Optional.ofNullable(HOLDER.get()); }

    // 请求入口认证通过后，也用它包住整个处理过程，提交任务时才取得到身份
    static void runAs(Identity identity, Runnable task) {
        // 规则 3：原值放局部变量
        Identity previous = HOLDER.get();
        HOLDER.set(identity);
        try {
            task.run();
        } finally {
            // 规则 2：恢复或清除
            if (previous == null) HOLDER.remove();
            else HOLDER.set(previous);
        }
    }
}

final class IdentityExecutor implements Executor {
    private final Executor raw;

    IdentityExecutor(Executor raw) { this.raw = Objects.requireNonNull(raw); }

    @Override
    public void execute(Runnable task) {
        Objects.requireNonNull(task);
        // 规则 1、5：提交这一刻取快照，没有就拒绝
        Identity submitter = CurrentIdentity.get()
                .orElseThrow(() -> new IllegalStateException("没有登录身份，不能提交任务"));
        raw.execute(() -> CurrentIdentity.runAs(submitter, task));
    }

    // 规则 5：系统任务显式给身份
    void executeAsSystem(Runnable task) {
        Objects.requireNonNull(task);
        raw.execute(() -> CurrentIdentity.runAs(new Identity("system:scheduler"), task));
    }
}

interface Permissions {
    boolean canExportRefunds(String userId);
}

interface RefundExporter {
    void export(String userId, String month);
}

final class ExportService {
    private final Executor executor;
    private final Permissions permissions;
    private final RefundExporter exporter;

    ExportService(Executor executor, Permissions permissions, RefundExporter exporter) {
        this.executor = executor;
        this.permissions = permissions;
        this.exporter = exporter;
    }

    void requestExport(String month) {
        executor.execute(() -> {
            String userId = CurrentIdentity.get().orElseThrow().userId();
            // 规则 6：执行时再查
            if (!permissions.canExportRefunds(userId)) {
                System.out.println("导出被拒，用户 " + userId);
                return;
            }
            exporter.export(userId, month);
        });
    }
}

final class Wiring {
    static ExportService exports(Executor pool, Permissions permissions, RefundExporter exporter) {
        // 规则 4：业务类只拿到包装过的
        return new ExportService(new IdentityExecutor(pool), permissions, exporter);
    }
}
```

### 边界情况

- 空输入或 null：任务为 `null`、没有身份都在提交时抛错。
- 重复或重入：任务里再提交子任务，经同一个执行器会带上同一身份。
- 并发：每次执行各自保存原值。
- 失败或超时：任务抛错照常恢复线程；异常由线程池处理，结果通知骨架没有处理。
- 数量上限：队列长度和拒绝策略由原线程池定，骨架没有处理。
- 长时间运行：排队久了权限可能已变，靠执行时重查。
- 响应式或会换线程的异步回调：线程变量跟不过去，要另行传递，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡讲实现同一接口、逐个方法转发。这里只包一个提交方法；线程池有多个提交方法时每个都要包，**听规格卡**，用转发基类收口。
- 「跑完恢复线程」是规格卡没有的要求，**听本页**。
- 规格卡要求不往里传的层声明次数（R10）。没有身份时包装直接抛错、不提交，骨架没有这项声明。听规格卡：装配处写明它调 0 到 1 次。
