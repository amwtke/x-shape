# 发出去没回音的最多 N 个（ChunkMessageChannelItemWriter）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z14-01`](cases/Z14-01.md)，部分 · [直接看「照着写」](#照着写)

属于 S48 并发名额。特别之处：占名额的线程发完就走，名额要等对方的应答回来才归还。应答可能丢、重复、迟到。

## 什么时候照它写

往另一头发一批批的活，对方异步回执；发得比对方处理快时要停下等。
业务例子：批量代发分块提交给银行，没收到受理回执的最多 6 块。
什么时候别用：调用当场返回结果、同一线程 `finally` 里能归还的，用[限同时在场个数](../../spring/x13/S48-concurrency-throttle.md)。对方不回执只能去查的，看[轮询到总时限](../../spring-boot/x16/S36-poll-until-deadline.md)。

## 框架固定的流程

管理端每写一块之前先看在途数（已发减已收）。超了就取应答，取到为止：

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:106-125 -->
```java
@Override
public void write(Chunk<? extends T> items) throws Exception {

	// Block until expecting <= throttle limit
	while (localState.getExpecting() > throttleLimit) {
		getNextResult();
	}

	if (!items.isEmpty()) {

		ChunkRequest<T> request = localState.getRequest(items);
		if (logger.isDebugEnabled()) {
			logger.debug("Dispatching chunk: " + request);
		}
		messagingGateway.send(new GenericMessage<>(request));
		localState.incrementExpected();

	}

}
```

比较用的是「大于」，所以在途最多是上限加一。缺省上限 6。

在途数按条数算：每收到一条应答，已收加一（270-272 行），不按块号认。所以业务侧要保证一块只回一条应答；消息可能重投的，像规则 3 那样按编号认领。

取应答：按网关的接收超时等。超时什么也不做就返回，外层 `while` 再取一次。没设超时（负数）则一直阻塞。所以写阶段没有总时限，一条应答丢了、后面又发满时会一直等。

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:246-257 -->
```java
protected void getNextResult() throws AsynchronousFailureException {
	BlockingQueue<Message<ChunkResponse>> queue = this.replyRouter.queueFor(localState.getJobInstanceId());
	long receiveTimeout = messagingGateway.getReceiveTimeout();
	Message<ChunkResponse> message;
	try {
		message = receiveTimeout >= 0 ? queue.poll(receiveTimeout, TimeUnit.MILLISECONDS) : queue.take();
	}
	catch (InterruptedException e) {
		Thread.currentThread().interrupt();
		throw new IllegalStateException("Interrupted while waiting for a chunk response", e);
	}
	if (message != null) {
```

步骤跑完后另有一个有次数上限的收尾等待：最多取 40 次（缺省，收到一条和等超时一次都算），超了步骤记 `FAILED`：

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:224-237 -->
```java
while (localState.getExpecting() > 0 && count++ < maxCount) {
	try {
		getNextResult();
	}
	catch (Throwable t) {
		logger.error("Detected error in remote result. Trying to recover " + localState.getExpecting()
				+ " outstanding results before completing.", t);
		failure = t;
	}
}
if (failure != null) {
	throw wrapIfNecessary(failure);
}
return count < maxCount;
```

在途的两个计数随步骤状态一起保存。重启时 `open` 先等上次欠的应答，等不到就抛错：

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:185-192 -->
```java
public void open(ExecutionContext executionContext) throws ItemStreamException {
	if (executionContext.containsKey(EXPECTED)) {
		localState.open(executionContext.getInt(EXPECTED), executionContext.getInt(ACTUAL));
		if (!waitForResults()) {
			throw new ItemStreamException("Timed out waiting for back log on open");
		}
	}
}
```

它只记个数，不记是哪几块。应答通道按作业实例分队列。

## 实现者写什么

- 只给上限：`RemoteChunkingManagerBuilder.throttleLimit(n)`（要求大于 0；直接用 setter 不查）。
- 网关的接收超时要设成有限值；`maxWaitTimeouts` 决定收尾最多取几次，要大于「上限加一」再加上容许的超时次数。
- 工作端处理要能承受同一块收到两次。

## 写错了谁来拦

- 上限配 0 或负数：builder 启动时断言。
- 接收超时没设：没人拦，丢一条应答就卡住。
- 应答说失败：抛 `AsynchronousFailureException`。
- 收尾等不齐：步骤 `FAILED`，消息里只有欠几个。

## 照着写

### 规则

1. 有空位才发，在途永远不超过上限。检查：对方不回应时，发出的恰好是上限个。
2. 等应答有时限：一段时间没有认领到任何应答就抛错，列出欠的是哪几块。检查：丢一条应答，步骤按时失败。
3. 名额按编号认领归还，重复、迟到、不认识的应答不改计数。检查：每个应答发两遍，在途数仍正确。
4. 先记账再发。检查：发送抛错后，这块仍在账上。
5. 有一块失败就不再发新块，已发的收齐后整批失败。检查：第 3 块被拒，不会把剩下的全发完。
6. 重来时先按原编号重发欠着的块，接收方按编号去重。检查：重启后同一块银行只受理一次。
7. 账清空了才算完成。检查：欠一块时步骤状态不是成功。
8. 上限和时限启动时校验。检查：配 0 启动失败。

### 骨架

示意，已编译；正常、丢应答、重发、重复应答、拒收几条路径另写内存版 `main` 跑过（Java 21），没接消息中间件和数据库。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

record Block(String id, List<String> payouts) {}     // id 由批次号和序号拼成，重发时不变
record Reply(String id, boolean ok, String message) {}

interface BankLink {
    /** 发出就返回；发送本身要自带超时。银行按 block.id 去重。 */
    void send(Block block);
}

/** 没回音的块。内存版；上线时是一张表。 */
final class Outbox {
    private final Map<String, Block> pending = new LinkedHashMap<>();
    synchronized void put(Block b) { pending.put(b.id(), b); }
    synchronized boolean settle(String id) { return pending.remove(id) != null; }
    synchronized List<Block> pending() { return List.copyOf(pending.values()); }
    synchronized int size() { return pending.size(); }
}

record Window(int limit, Duration replyWait) {
    Window {   // 规则 8：启动时校验
        if (limit <= 0 || !replyWait.isPositive()) throw new IllegalArgumentException("在途上限和等待时限要大于 0");
    }
}

final class Stalled extends RuntimeException {
    Stalled(List<Block> left) { super("到时限没有应答: " + left.stream().map(Block::id).toList()); }
}

/** 一个批次用一个；dispatch 只在一个线程里跑。 */
final class InFlightSender {
    private final Window cfg;
    private final BankLink bank;
    private final Outbox outbox;
    private final BlockingQueue<Reply> replies = new LinkedBlockingQueue<>();
    private final List<Reply> rejected = new ArrayList<>();
    InFlightSender(Window cfg, BankLink bank, Outbox outbox) {
        this.cfg = cfg; this.bank = bank; this.outbox = outbox;
    }
    /** 消息监听线程调用：只入队，记账在发送线程做。 */
    void onReply(Reply reply) { replies.add(reply); }
    synchronized void dispatch(List<Block> blocks) throws InterruptedException {
        rejected.clear();                        // 拒收只算本次的，重来时不带着上次的
        // 规则 6：上次没回音的先按原编号重发（接收端去重），再发新的
        for (Block old : outbox.pending()) bank.send(old);
        awaitAtMost(cfg.limit() - 1);
        for (Block block : blocks) {
            awaitAtMost(cfg.limit() - 1);        // 规则 1：有空位才发，在途永远不超过 limit
            if (!rejected.isEmpty()) break;      // 规则 5：有失败就不再发新块
            outbox.put(block);                   // 规则 4：先记账再发；发送抛错时账还在
            bank.send(block);
        }
        awaitAtMost(0);                          // 规则 7：收齐了才算完
        if (!rejected.isEmpty()) throw new IllegalStateException("银行拒收: " + rejected);
    }
    private void awaitAtMost(int target) throws InterruptedException {
        while (!replies.isEmpty()) settle(replies.poll());
        long deadline = System.nanoTime() + cfg.replyWait().toNanos();
        while (outbox.size() > target) {
            long left = deadline - System.nanoTime();
            Reply reply = left > 0 ? replies.poll(left, TimeUnit.NANOSECONDS) : null;
            if (reply == null) throw new Stalled(outbox.pending());          // 规则 2：到点报错，不一直转
            if (settle(reply)) deadline = System.nanoTime() + cfg.replyWait().toNanos();
        }
    }
    // 规则 3：按编号认领；重复、迟到、不认识的应答不动名额
    private boolean settle(Reply reply) {
        if (!outbox.settle(reply.id())) return false;
        if (!reply.ok()) rejected.add(reply);
        return true;
    }
}

/** 调用方：批量代发的提交步骤。 */
final class SubmitStep {
    private final InFlightSender sender;
    SubmitStep(InFlightSender sender) { this.sender = sender; }
    static SubmitStep wire(BankLink bank, Outbox outbox) {   // 装配；监听器要接到同一个 sender 的 onReply
        return new SubmitStep(new InFlightSender(new Window(6, Duration.ofMinutes(2)), bank, outbox));
    }
    void submit(String batchId, List<List<String>> pages) throws InterruptedException {
        List<Block> blocks = new ArrayList<>();
        for (int i = 0; i < pages.size(); i++) blocks.add(new Block(batchId + "-" + i, pages.get(i)));
        sender.dispatch(blocks);
    }
}
```

### 边界情况

- 空清单：只处理上次欠的块，然后返回。null：没有处理，直接抛。
- 重复应答、迟到应答：认不到账就丢掉。同一编号重发后，先前那次的应答到了也算数。
- 重来时传入全部块：已受理过的块会再发一次，靠银行按编号去重；编号和内容必须稳定。不想重发就另记做到哪一块。
- 超时后结果不明：`Stalled` 不表示银行没收到，别换编号重发，别记失败退款。
- 时限：按「多久没有进展」算。应答一直慢慢来时总时长没有上限，需要的话在外面再加总期限（骨架没有处理）。
- 发送卡住：靠 `BankLink.send` 自带超时。
- 并发：`dispatch` 单线程；`onReply` 只入队。多个批次各建一个，应答要按批次路由到对应的那个（骨架没有处理）。
- 上限是这个批次自己的；多批、多机合起来的上限本页不管。
- 进程重启：内存版 `Outbox` 会丢，上线要落库。

### 和规格卡不一样的地方

- 卡要求闸按被保护的资源建、所有入口共用。本页的上限只管一个批次；对方限的是总在途数时听卡，把闸提到全局。
- 名额的归还者是应答，不是占用者的 `finally`。照本页：异步发送只能这样；代价是必须有时限和按编号认领。
- 框架只记欠几个；本页记欠哪几块。照本页，理由：能重发、能对账。
- 超时后本页让整批失败并报出欠的块，不单独收回名额继续发。照本页：那一块的结局不明，收回就可能超过对方答应的在途数。
