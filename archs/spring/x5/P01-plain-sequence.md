# 步骤固定就写一个方法，不搭框架（JavaMailSenderImpl）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z08-18`](cases/Z08-18.md)，部分（步骤写死在一个方法里，没有步骤清单） · [直接看「照着写」](#照着写)

## 什么时候照它写

步骤就那么几个，顺序不变，也没有别的模块要往里加步骤。这是默认写法，「先……再……最后」单凭这句话不构成搭框架的理由。
业务例子：提交报销单，固定「校验 → 落单 → 通知审批人 → 记操作日志」；单子落库了，通知发不出去也算提交成功。
需求里的「记日志」分三种：运行日志直接打，不单列一步；页面上展示用的操作记录，当附带步骤（本例）；审计要求必须查得到的，和落单写在同一个事务里。
需求没说通知、日志能不能丢时，默认用基本版，同时向需求方确认一件事：「进程刚落完单就崩了，这张单的通知和操作记录可以漏掉吗？」不可以就换可靠版。

改用别的写法的情形：

| 你的情况 | 改用 |
|---|---|
| 步骤会增减，由多个模块各自登记 | [步骤清单](P01-listed-steps.md) |
| 主干不变，少数几步按业务类型不同 | [子类覆盖](P01-fixed-steps-with-overrides.md) |
| 主干不变，处理逻辑由每次调用给 | [传回调](P01-fixed-steps-with-callback.md) |
| 后一步失败，前面做的必须退回去 | [可逆步骤](S08-lifecycle-rollback-on-failure.md) |
| 整段在数据库事务里，后面的动作要等提交成功才能做 | [提交后再做（S19）](../x11/S19-transactional-event-listener.md) |

## 框架固定的流程

批量发信就是一个方法写到底：连接、逐封发、关连接、报告失败。中间没有留给别人加步骤的位置。

能先做的先做完：回调版的 `send` 把整批邮件都造好才开始发（`JavaMailSender.java:139-148`），造到一半抛错，一封也没发出去。

连不上服务器，后面的都没法做：剩下的全记为失败，中止（认证失败例外，直接抛 `MailAuthenticationException`，不带失败清单）。

<!-- src: spring-context-support/src/main/java/org/springframework/mail/javamail/JavaMailSenderImpl.java:374-387 -->
```java
try {
	transport = connectTransport();
}
catch (AuthenticationFailedException ex) {
	throw new MailAuthenticationException(ex);
}
catch (Exception ex) {
	// Effectively, all remaining messages failed...
	for (int j = i; j < mimeMessages.length; j++) {
		Object original = (originalMessages != null ? originalMessages[j] : mimeMessages[j]);
		failedMessages.put(original, ex);
	}
	throw new MailSendException("Mail server connection failed", ex, failedMessages);
}
```

单封发送失败，只记下来，接着发下一封。已经发出去的照样算数。

<!-- src: spring-context-support/src/main/java/org/springframework/mail/javamail/JavaMailSenderImpl.java:390-409 -->
```java
	// Send message via current transport...
	MimeMessage mimeMessage = mimeMessages[i];
	try {
		if (mimeMessage.getSentDate() == null) {
			mimeMessage.setSentDate(new Date());
		}
		String messageId = mimeMessage.getMessageID();
		mimeMessage.saveChanges();
		if (messageId != null) {
			// Preserve explicitly specified message id...
			mimeMessage.setHeader(HEADER_MESSAGE_ID, messageId);
		}
		Address[] addresses = mimeMessage.getAllRecipients();
		transport.sendMessage(mimeMessage, (addresses != null ? addresses : new Address[0]));
	}
	catch (Exception ex) {
		Object original = (originalMessages != null ? originalMessages[i] : mimeMessage);
		failedMessages.put(original, ex);
	}
}
```

收尾在 `finally`，最后一次性报告哪些没成。

<!-- src: spring-context-support/src/main/java/org/springframework/mail/javamail/JavaMailSenderImpl.java:411-431 -->
```java
	finally {
		try {
			if (transport != null) {
				transport.close();
			}
		}
		catch (Exception ex) {
			if (!failedMessages.isEmpty()) {
				throw new MailSendException("Failed to close server connection after message failures", ex,
						failedMessages);
			}
			else {
				throw new MailSendException("Failed to close server connection after message sending", ex);
			}
		}
	}

	if (!failedMessages.isEmpty()) {
		throw new MailSendException(failedMessages);
	}
}
```

## 实现者写什么

没有扩展点要实现。调用方传邮件（或造邮件的回调），接住 `MailSendException`，用 `getFailedMessages()` 决定补发哪几封。

## 写错了谁来拦

框架只靠异常类型告诉调用方，没有别的检查。框架的坑：

- 邮件全发成功、只有关连接失败时，照样抛 `MailSendException`，失败清单是空的（`JavaMailSenderImpl.java:422-424`）。调用方见异常就整批重发，会重复发。**收尾失败盖掉了已经成功的结果，别学这一点。**
- 中途重连时认证失败，抛的是 `MailAuthenticationException`（377-378 行），已记下的失败清单跟着丢了，哪几封发出去了无从得知。
- 成功的邮件不单独列出，只能用「全部减失败的」推算。内容相同的两封 `SimpleMailMessage` 在失败清单里会并成一条（它按内容判相等），别按条数算。

## 照着写

### 规则

1. 步骤固定就在一个方法里顺序写，不建步骤接口、步骤清单、共享上下文。检查：读这一个方法就能看到全部步骤和顺序。
2. 能在写任何东西之前做的检查（参数、依赖判空）全放最前面。检查：第一次写操作之后没有参数校验。
3. 每一步先定一类：没做成，用户要的事就不算办成 → 中止；事情已经算办成 → 只记账、以后补做。会中止的写步骤有两个以上时，放进同一个事务；放不进（跨系统）就改用[可逆步骤](S08-lifecycle-rollback-on-failure.md)。检查：只记账的步骤全部排在最后一个会中止的步骤后面。
4. 只记账的步骤各自单独 `try/catch`，记下业务号、哪一步、原因。检查：让通知抛错，操作日志照样记。
5. 主结果成立后，附带步骤抛的异常不能让方法失败，记账本身抛异常也一样（`Error` 不接，照常往外抛）。检查：让记账抛错，调用方仍拿到「提交成功」。
6. 会补做的动作按业务键幂等。检查：同一张单补记两次操作日志，只有一条。
7. 返回值列出没办成的步骤，和全部成功区分得开。检查：结果类型里有待补清单。
8. 不要用一个事务把整个方法包起来：通知会在提交前发出，回滚后收不回。检查：事务只包住写库那几行，外部调用在事务外。

### 骨架

基本版：进程崩了允许漏掉通知、操作日志时用。记下的失败由人工或脚本按记录调同一个幂等接口补；要自动补就用可靠版。示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Claim(String requestId, String applicantId, long cents, String approverId) { }
interface Approvers { Optional<String> approverOf(String applicantId); }
interface Claims {
    /** 同一 requestId 已落过单返回空。靠唯一索引原子完成，方法内自己开、自己提交事务。 */
    Optional<Long> createIfAbsent(Claim claim);
}
// 规则 6：通知做不到完全幂等，实现里先查发送记录，仍可能收到两条
interface Notifier { void notifyApprover(long claimId, String approverId); }
// 规则 6：按「单号加动作」幂等
interface OperationLog { void recordSubmittedOnce(long claimId, String applicantId); }
enum FollowUp { NOTIFY_APPROVER, OPERATION_LOG }
/** 待补记录。人工或脚本照它调上面两个接口补做。 */
interface FailureLog { void record(long claimId, FollowUp task, RuntimeException cause); }

record SubmitResult(Long claimId, String rejected, List<FollowUp> pending) { }

final class ClaimSubmission {
    private static final System.Logger LOG = System.getLogger("claim");
    private final Approvers approvers;
    private final Claims claims;
    private final Notifier notifier;
    private final OperationLog operationLog;
    private final FailureLog failures;

    ClaimSubmission(Approvers approvers, Claims claims, Notifier notifier, OperationLog operationLog,
            FailureLog failures) {
        this.approvers = Objects.requireNonNull(approvers); this.claims = Objects.requireNonNull(claims);
        this.notifier = Objects.requireNonNull(notifier); this.operationLog = Objects.requireNonNull(operationLog);
        this.failures = Objects.requireNonNull(failures);
    }

    // 规则 1：全部步骤和顺序都在这一个方法里
    // 规则 8：这个方法不开事务，事务只在 createIfAbsent 里面
    SubmitResult submit(String requestId, String applicantId, long cents) {
        // 规则 2：写任何东西之前查完
        if (requestId == null || requestId.isBlank()) return rejected("缺请求号");
        if (applicantId == null || applicantId.isBlank()) return rejected("缺申请人");
        if (cents <= 0) return rejected("金额必须大于 0");
        Optional<String> approver = approvers.approverOf(applicantId);
        if (approver.isEmpty()) return rejected("找不到审批人");
        String approverId = approver.get();

        // 规则 3：会中止的步骤。抛错直接向外抛，后面都不做
        Optional<Long> created = claims.createIfAbsent(new Claim(requestId, applicantId, cents, approverId));
        if (created.isEmpty()) return rejected("这张单已经提交过");
        long claimId = created.get();

        // 规则 3：从这里起单子已经算数，只记账不中止
        List<FollowUp> pending = new ArrayList<>();
        followUp(claimId, FollowUp.NOTIFY_APPROVER, () -> notifier.notifyApprover(claimId, approverId), pending);
        followUp(claimId, FollowUp.OPERATION_LOG, () -> operationLog.recordSubmittedOnce(claimId, applicantId), pending);
        // 规则 7：没办成的放进结果
        return new SubmitResult(claimId, null, List.copyOf(pending));
    }

    private static SubmitResult rejected(String why) { return new SubmitResult(null, why, List.of()); }

    // 规则 4：每一步单独接住异常
    private void followUp(long claimId, FollowUp task, Runnable action, List<FollowUp> pending) {
        try {
            action.run();
        }
        catch (RuntimeException e) {
            pending.add(task);
            // 规则 5：记账失败也不能让提交失败
            try {
                failures.record(claimId, task, e);
            }
            catch (RuntimeException logFailure) {
                logFailure.addSuppressed(e);
                LOG.log(System.Logger.Level.ERROR, "待补记录写不进去 " + claimId + " " + task, logFailure);
            }
        }
    }
}
```

可靠版：通知、操作日志**一条都不许丢**时用。报销单和待办写在同一个事务里，提交后立刻试做，没做成的由定时任务补。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

enum Task { NOTIFY_APPROVER, OPERATION_LOG }
record Claim(String requestId, String applicantId, long cents, String approverId) { }
record Todo(long claimId, Task task, int attempts) { }

interface Tx {
    /** 总是开新事务，返回时已经提交；不能并进调用方的事务。 */
    <T> T inNewTransaction(Supplier<T> work);
}
interface ClaimTable { Optional<Long> insertIfAbsent(Claim claim); }   // requestId 上有唯一索引
interface TodoTable {
    void add(long claimId, Task task);
    void done(long claimId, Task task);
    /** 尝试次数加一。 */
    void failed(long claimId, Task task, String why);
    /** 只返回建了超过一分钟、未完成、次数小于 maxAttempts 的，最久没试的排前面。 */
    List<Todo> due(int limit, int maxAttempts);
}
// 规则 6：两个动作都按单号幂等；收件人、申请人由实现按单号查
interface Actions { void run(Task task, long claimId); }

final class ReliableClaimSubmission {
    private static final int MAX_ATTEMPTS = 10;
    private final Tx tx;
    private final ClaimTable claims;
    private final TodoTable todos;
    private final Actions actions;

    ReliableClaimSubmission(Tx tx, ClaimTable claims, TodoTable todos, Actions actions) {
        this.tx = Objects.requireNonNull(tx); this.claims = Objects.requireNonNull(claims);
        this.todos = Objects.requireNonNull(todos); this.actions = Objects.requireNonNull(actions);
    }

    /** claim 传进来之前已经校验过，审批人已查到。返回空表示已经提交过。 */
    Optional<Long> submit(Claim claim) {
        Objects.requireNonNull(claim);
        // 规则 8：事务里只写库，报销单和待办一起提交或一起回滚
        Optional<Long> claimId = tx.inNewTransaction(() -> {
            Optional<Long> id = claims.insertIfAbsent(claim);
            id.ifPresent(c -> {
                for (Task t : Task.values()) todos.add(c, t);
            });
            return id;
        });
        // 出了事务（已提交）才对外做事
        claimId.ifPresent(c -> { for (Task t : Task.values()) attempt(c, t); });
        return claimId;
    }

    /** 定时任务调这个。超过次数的留在表里等人处理。 */
    void retryPending() {
        // 次数在查询里过滤：查出来再过滤的话，做不成的旧待办会占满整批
        for (Todo todo : todos.due(100, MAX_ATTEMPTS)) attempt(todo.claimId(), todo.task());
    }

    // 规则 4、5：单独接住，什么都不往外抛
    private void attempt(long claimId, Task task) {
        try {
            actions.run(task, claimId);
            todos.done(claimId, task);
        }
        catch (RuntimeException e) {
            try {
                todos.failed(claimId, task, e.toString());
            }
            catch (RuntimeException ignored) {
                // 待办还在表里，定时任务会再捞到
                System.getLogger("claim").log(System.Logger.Level.ERROR, "记失败次数出错", ignored);
            }
        }
    }
}
```

### 边界情况

- 空输入或 null：基本版返回带原因的拒绝，什么都没写。可靠版假定调用方已校验，null 直接抛。
- 重复或重入：请求号（打开表单时生成）靠唯一索引挡住，第二次得到「已经提交过」。
- 并发：同上。多个实例同时跑 `retryPending` 会重复执行同一条，靠动作幂等兜住；做不到幂等就在 `due` 里加领取锁。
- 失败或超时后结果不明：落单超时，基本版用户重试会看到「已经提交过」，通知和操作日志没有记录可照着补；要补就用可靠版。通知超时可能其实发出了，补发会收到两条。
- 谁来补：基本版由人工或脚本按 `FailureLog` 的记录调同一个幂等接口；要自动补就用可靠版。
- 数量或时间上限：可靠版每批 100 条、最多 10 次。骨架没有处理退避间隔和单次调用超时，业务里要给通知和日志的调用设超时，否则提交请求会一直挂着。
- 长时间运行：待办表要清理已完成的行，超过次数的要告警。
- 返回值：可靠版只返回单号，哪些还没办成要查待办表。

### 和规格卡不一样的地方

- 规格卡（MyLuncher）把步骤做成带顺序号的对象，由引擎挨个调。[X05 构形页](../../../shapes/X05-steps-and-undo.md)写明了两种落法怎么选：步骤固定、都由自己写时照本页，一个方法就够；步骤会增减、别的模块要加、要按单跳过某几步、好几处会提前得出结论、要统一记录每步的结果，有一条就改用清单。
- 规格卡是任一步抛异常就中止。这里照本页：主结果成立后的附带动作只记账不中止。主结果成立前的步骤仍照规格卡。
- 没有跳过清单和提前结束标志，用普通的 `if`、`return`。业务代码照本页。
