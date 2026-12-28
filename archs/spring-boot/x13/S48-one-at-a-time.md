# 很重的操作同一时刻只许一个（HeapDumpWebEndpoint）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z15-19`](cases/Z15-19.md)，部分

## 什么时候照它写

一个操作很吃内存或磁盘，还会产出大临时文件，同时只许一个。业务例子：财务导出全量对账包，后来的人等几秒，还没轮到就回「正在导出，稍后再试」。

别用的时候：允许同时 N 个、没有临时文件，看[限同时在场个数](../../spring/x13/S48-concurrency-throttle.md)。要跑几分钟、超过网关超时的，看同一页的第二块骨架。

## 框架固定的流程

限时抢锁，抢到才生成，`finally` 放锁；没抢到或被打断回 429，被打断时还原中断标记。

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/management/HeapDumpWebEndpoint.java:69-90 -->
```java
public WebEndpointResponse<Resource> heapDump(@Nullable Boolean live) {
	try {
		if (this.lock.tryLock(this.timeout, TimeUnit.MILLISECONDS)) {
			try {
				return new WebEndpointResponse<>(dumpHeap(live));
			}
			finally {
				this.lock.unlock();
			}
		}
	}
	catch (InterruptedException ex) {
		Thread.currentThread().interrupt();
	}
	catch (IOException ex) {
		return new WebEndpointResponse<>(WebEndpointResponse.STATUS_INTERNAL_SERVER_ERROR);
	}
	catch (HeapDumperUnavailableException ex) {
		return new WebEndpointResponse<>(WebEndpointResponse.STATUS_SERVICE_UNAVAILABLE);
	}
	return new WebEndpointResponse<>(WebEndpointResponse.STATUS_TOO_MANY_REQUESTS);
}
```

**锁只包住生成，不包传输。** 自己写时要想清楚：这样放锁，上一个还在下载时下一个已经能生成，盘上会同时有几份。

文件包成一个特殊资源，响应流关掉时删：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/management/HeapDumpWebEndpoint.java:284-301 -->
```java
private void closeThenDeleteFile(Closeable closeable) throws IOException {
	try {
		closeable.close();
	}
	finally {
		deleteFile();
	}
}

private void deleteFile() {
	try {
		Files.delete(getFile().toPath());
	}
	catch (IOException ex) {
		TemporaryFileSystemResource.this.logger
			.warn("Failed to delete temporary heap dump file '" + getFile() + "'", ex);
	}
}
```

它还声明自己不是文件，逼上层走流，不走零拷贝，否则删不掉：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/management/HeapDumpWebEndpoint.java:303-307 -->
```java
@Override
public boolean isFile() {
	// Prevent zero-copy so we can delete the file on close
	return false;
}
```

## 实现者写什么

缺省等 10 秒；子类可以改等待时间。

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/management/HeapDumpWebEndpoint.java:60-66 -->
```java
public HeapDumpWebEndpoint() {
	this(TimeUnit.SECONDS.toMillis(10));
}

protected HeapDumpWebEndpoint(long timeout) {
	this.timeout = timeout;
}
```

## 写错了谁来拦

- 删文件失败记告警。
- 删除由「流被关闭」触发。自己写时，交出文件之前的每条失败路径要自己删，交出之后要保证一定有人关。

## 照着写

### 规则

1. 全进程这种操作只建一把闸，所有入口共用。检查：闸只在装配处创建。
2. 抢占限时；抢不到抛专门的「正忙」异常，带上建议多久后再来。检查：第二个请求在期限内返回「正忙」。
3. 等待中被打断要还原中断标记并退出。检查：打断等待线程，它的中断标记仍在。
4. 抢占写在 `try` 外，归还写在 `finally` 里，抛什么都还。检查：让生成抛 `Error`，下一次能进。
5. 生成失败时半截文件当场删。检查：制造失败后临时目录是空的。
6. 成功的文件由关闭动作删，调用方用 `try-with-resources` 包住传输；传输失败也删。检查：发送中途抛错后文件不在。
7. 盘上最多几份要算清：要「同时只有一份」就让闸一直占到文件删掉为止。检查：下载没完时第二个请求回「正忙」。

### 骨架

示意，已编译；主路径和一条失败路径跑过（Java 21）。闸一直占到文件删掉（规则 7）。

<!-- skel -->
```java
import java.io.*;
import java.nio.file.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

class BusyException extends RuntimeException {
    final Duration retryAfter;
    BusyException(Duration retryAfter) { super("正在导出，请稍后再试"); this.retryAfter = retryAfter; }
}

/** 导出成果：关掉它就删文件并放闸。 */
final class ExportFile implements AutoCloseable {
    private final Path path;
    private final Semaphore gate;
    private final AtomicBoolean closed = new AtomicBoolean();
    ExportFile(Path path, Semaphore gate) { this.path = path; this.gate = gate; }
    Path path() { return path; }
    @Override public void close() {
        if (!closed.compareAndSet(false, true)) return;   // 重复关闭只还一次
        try {
            SingleExport.delete(path);                    // 规则 6
        } finally {
            gate.release();                               // 规则 7：删完才放
        }
    }
}

interface LedgerWriter { void writeAll(OutputStream out) throws IOException; }

final class SingleExport {
    private final Semaphore gate = new Semaphore(1);      // 规则 1
    private final Duration wait;
    private final Path dir;
    private final LedgerWriter writer;
    SingleExport(Duration wait, Path dir, LedgerWriter writer) {
        if (wait.isNegative() || wait.compareTo(Duration.ofMinutes(1)) > 0) {
            throw new IllegalArgumentException("等待时间要在 0 到 1 分钟之间");
        }
        if (!Files.isDirectory(dir)) throw new IllegalArgumentException("临时目录不存在: " + dir);
        this.wait = wait; this.dir = dir; this.writer = Objects.requireNonNull(writer);
    }
    ExportFile export() throws IOException {
        acquire();                                        // 规则 4：在 try 外
        boolean handedOver = false;
        Path file = null;
        try {
            file = Files.createTempFile(dir, "ledger-", ".csv");
            try (OutputStream out = Files.newOutputStream(file)) {
                writer.writeAll(out);
            }
            ExportFile result = new ExportFile(file, gate);
            handedOver = true;
            return result;
        } finally {
            if (!handedOver) {                            // 规则 4、5：任何失败
                try {
                    if (file != null) delete(file);
                } finally {
                    gate.release();
                }
            }
        }
    }
    private void acquire() {
        try {
            if (!gate.tryAcquire(wait.toNanos(), TimeUnit.NANOSECONDS)) {
                throw new BusyException(Duration.ofSeconds(30));   // 规则 2
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();           // 规则 3
            throw new BusyException(Duration.ofSeconds(30));
        }
    }
    static void delete(Path path) {
        try {
            Files.deleteIfExists(path);
        } catch (IOException e) {                         // 删不掉要让人知道，不盖掉原异常
            System.getLogger("export").log(System.Logger.Level.WARNING, "临时文件没删掉 " + path, e);
        }
    }
}

/** 装配：全进程只建这一次，下载接口和定时任务拿同一个。 */
final class Assembly {
    static LedgerController ledger(Path dir, LedgerWriter writer) {
        return new LedgerController(new SingleExport(Duration.ofSeconds(10), dir, writer));   // 规则 1
    }
}

/** 调用方。 */
final class LedgerController {
    private final SingleExport export;
    LedgerController(SingleExport export) { this.export = export; }
    void download(OutputStream response) throws IOException {
        try (ExportFile file = export.export()) {         // 规则 6
            Files.copy(file.path(), response);
        }
    }
}
```

### 边界情况

- 空输入：写出器为 null 启动时抛。
- 重复或重入：信号量不可重入，持闸线程再导一次会等到超时回「正忙」。重复关闭只算一次。
- 并发：一个名额。多实例部署时每个进程各一个。
- 失败：生成失败删半截文件并放闸；传输失败由 `try-with-resources` 删。
- 拿到 `ExportFile` 却没关：闸永远不放，之后全部回「正忙」，文件也留着。只能靠 `try-with-resources`，骨架没有超时回收。
- 临时文件删不掉：打告警，闸照放，盘上会多留一份。
- 时间上限：等待有限；生成和传输没有。客户端下载极慢会一直占着闸，要给响应设写超时。
- 长时间运行和重启：进程被杀，临时文件留在盘上，启动时按 `ledger-` 前缀清一遍（骨架没有处理）。
- 空间：生成前没查剩余空间，业务里要查。

### 和规格卡不一样的地方

- 本页规则 7 让闸一直占到文件删掉，归还交给返回对象的 `close`。规格卡第 5 节只给 `run(job, work)`，不单独给归还（活交给别处时，由 `work` 返回完成信号）；Spring Boot 的锁只管生成。照本页，理由：怕磁盘同时堆几份。传输慢又不怕占盘的，可以照 Spring Boot 提前放闸。
- 规格卡 R9 要求等待时间和排队人数都有上限。本页只限了等多久，没限同时有几个在等。听规格卡。一次要做几分钟的，等几秒基本等不到（规格卡第 2 节），把等待时间配成 0，当场回「正忙」。
- 规格卡第 2 节固定流程第 6 步和硬规则 7 要求占得太久能被发现、要标记和告警。本页没有占用时限。听规格卡。
