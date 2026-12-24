# 共用一个昂贵资源，最后一个走的关（JarUrlClassLoader.Connection）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z10-14`](cases/Z10-14.md)，部分 · [`Z10-09`](cases/Z10-09.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

几方共用一个打开很贵的东西（文件、连接、客户端），没人用了才能关，有人在用就不能关。
业务例子：多个导出任务共用同一个商户的对账通道；商户停用时，正在导出的做完，通道才关。
别用：只有一个使用者，try-with-resources 就够；只是停机时等请求做完，看 [发布时老请求别断](S15-graceful-shutdown.md)。

## 框架固定的流程

有两种写法。

**第一种：表里缓存着，清缓存时先摘掉再关。** 「查表、没有就建、计数加一」在一次 `compute` 里完成。

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:224-229 -->
```java
private Connection connect(URL url) {
	return this.connections.compute(url, (key, existing) -> {
		Connection connection = (existing != null) ? existing : Connection.create(url);
		return connection.open();
	});
}
```

表自己占一份，用计数 0 表示。使用者每用一次加一，用完减一。

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:450-458 -->
```java
Connection open() {
	if (this.jarFile == null) {
		return this;
	}
	synchronized (this) {
		this.count++;
	}
	return this;
}
```

减到负数，说明表那一份也交出来了，这时才关。

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:460-476 -->
```java
@Override
public void close() {
	if (this.jarFile == null) {
		return;
	}
	synchronized (this) {
		this.count--;
		if (this.count < 0) {
			try {
				this.jarFile.close();
			}
			catch (IOException ex) {
				throw new UncheckedIOException(ex);
			}
		}
	}
}
```

下线时先从表里移除，再交出表那一份。移除之后的请求拿不到旧的，会新建。

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:283-285 -->
```java
private void clearJarFiles() {
	this.connections.keySet().forEach((url) -> Connection.closeIfNotNull(this.connections.remove(url)));
}
```

**第二种：不缓存，0 到 1 时打开，1 到 0 时关，再有人用重新开。**

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/zip/FileDataBlock.java:233-244 -->
```java
void open() throws IOException {
	synchronized (this.lock) {
		if (this.referenceCount == 0) {
			debug.log("Opening '%s'", this.path);
			this.fileChannel = FileChannel.open(this.path, StandardOpenOption.READ);
			this.buffer = ByteBuffer.allocateDirect(BUFFER_SIZE);
			tracker.openedFileChannel(this.path);
		}
		this.referenceCount++;
		debug.log("Reference count for '%s' incremented to %s", this.path, this.referenceCount);
	}
}
```

关的一侧相反：计数减一，减到 0 才关通道；计数已是 0 时直接返回（`FileDataBlock.java:246-265`）。

## 实现者写什么

没有给业务填的位置，使用者成对调用打开和关闭。第一种在框架里用 try-with-resources 配对；第二种由上层代码分开调用 `open` 和 `close`。

## 写错了谁来拦

几乎没有。

- 漏关：没人拦，资源一直开着。
- 第二种写法里计数为 0 时多关一次被忽略；计数大于 0 时同一个使用者关两次，会把别人那一份减掉，没有任何报错。
- 关文件失败在第一种里包成运行时异常抛给当时正好最后放手的那个使用者。
- 第一种写法里，摘掉之后再来的请求新建连接，不会被拒。要「停用后借不到」得自己记停用名单。

## 照着写

### 规则

1. 「查到并占一份」和「摘掉」对同一张表是原子的。检查：用 `compute`，没有先 `get` 再加数。
2. 借出的是一次性凭证，还两次只减一次。检查：连关两次，另一个使用者仍能用。
3. 表自己占一份，停用时先摘掉再交出这一份。检查：停用后旧资源不再借出。
4. 停用的键记下来，再借直接拒绝；要恢复就显式启用。检查：停用后借用抛异常，不是悄悄新建。
5. 计数归零才关，且只关一次。检查：有人在借时停用，资源不关。
6. 打开失败不记数、不入表；关闭失败要记下来，不抛给最后一个使用者。检查：打开抛错后表里没有这个键。
7. 整体关停带总期限，到期报出还有谁没还。检查：漏还时 `close` 在期限内返回清单。

### 骨架

示意，已编译并用自带 main 跑过（Java 21）。这是第一种写法（缓存加停用）。不需要缓存、用完就关时：去掉表自己那一份，计数归零时在同一次 `compute` 里移除并关闭。几个环节先后用同一份临时文件时，发起方要先占一份，等各环节都借到了再还，否则前一个环节一还就删了。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Function;

interface Channel extends AutoCloseable {
    void export(String batchId);
}

final class SharedChannels implements AutoCloseable {
    private static final class Slot {
        final String key;
        final Channel channel;
        int holders = 1; // 表自己占的一份
        Slot(String key, Channel channel) { this.key = key; this.channel = channel; }
    }
    interface Lease extends AutoCloseable {
        Channel channel();
        @Override void close();
    }
    private final Function<String, Channel> opener;
    private final ConcurrentHashMap<String, Slot> table = new ConcurrentHashMap<>();
    private final Set<String> disabled = ConcurrentHashMap.newKeySet();
    private final Set<Slot> alive = new HashSet<>(); // 用 this 保护：还没关掉的
    private final Set<String> opening = new HashSet<>(); // 用 this 保护：正在打开的
    private volatile boolean closed;
    SharedChannels(Function<String, Channel> opener) { this.opener = Objects.requireNonNull(opener, "opener"); }
    Lease borrow(String merchant) {
        Objects.requireNonNull(merchant, "merchant");
        Slot[] got = new Slot[1];
        // 规则 1：查、建、占一份在一次 compute 里
        table.compute(merchant, (key, existing) -> {
            // 规则 4：停用或已关停的不借
            if (closed || disabled.contains(key)) throw new IllegalStateException("通道已停用: " + key);
            Slot slot = existing;
            if (slot == null) {
                // 先记「正在打开」，关停才不会漏掉它
                synchronized (this) {
                    if (closed) throw new IllegalStateException("通道已停用: " + key);
                    opening.add(key);
                }
                try {
                    // 规则 6：打开抛错时什么都不记
                    slot = new Slot(key, Objects.requireNonNull(opener.apply(key), "channel"));
                    synchronized (this) { alive.add(slot); }
                } finally {
                    synchronized (this) { opening.remove(key); notifyAll(); }
                }
            }
            synchronized (this) { slot.holders++; }
            got[0] = slot;
            return slot;
        });
        Slot slot = got[0];
        // 和关停撞上时补摘一次，手里这张凭证还完才关
        if (closed) retire(merchant);
        boolean[] returned = {false};
        return new Lease() {
            public Channel channel() {
                synchronized (returned) {
                    if (returned[0]) throw new IllegalStateException("已经还了");
                }
                return slot.channel;
            }
            public void close() {
                // 规则 2：同一张凭证只减一次
                synchronized (returned) {
                    if (returned[0]) return;
                    returned[0] = true;
                }
                release(slot);
            }
        };
    }
    /** 停用：以后借不到；在用的做完后关。 */
    void disable(String merchant) {
        disabled.add(merchant);
        retire(merchant);
    }
    void enable(String merchant) { disabled.remove(merchant); }
    private void retire(String merchant) {
        Slot[] removed = new Slot[1];
        // 规则 3：先摘掉，再交出表那一份
        table.compute(merchant, (key, slot) -> {
            removed[0] = slot;
            return null;
        });
        if (removed[0] != null) release(removed[0]);
    }
    private void release(Slot slot) {
        synchronized (this) {
            // 规则 5：只有减到 0 的那一次往下走
            if (--slot.holders > 0) return;
        }
        // 规则 6：记下，不抛给使用者
        try { slot.channel.close(); }
        catch (Exception e) { System.err.println("关通道失败 " + slot.key + ": " + e); }
        synchronized (this) {
            alive.remove(slot);
            notifyAll();
        }
    }
    /** 返回到期还没关掉的键。 */
    List<String> closeAll(Duration limit) throws InterruptedException {
        // 规则 7：总期限，单调时钟；从进来就开始算
        long end = System.nanoTime() + limit.toNanos();
        boolean first;
        synchronized (this) { first = !closed; closed = true; }
        // 关通道放到别的线程，卡住也不拖过期限。用平台守护线程：Java 21 的虚拟线程卡在 synchronized 里会占住底层线程；每个键只起一个
        if (first) for (String key : table.keySet()) Thread.ofPlatform().daemon().start(() -> retire(key));
        synchronized (this) {
            while (!alive.isEmpty() || !opening.isEmpty()) {
                long left = end - System.nanoTime();
                if (left <= 0) break;
                TimeUnit.NANOSECONDS.timedWait(this, left);
            }
            Set<String> left = new TreeSet<>(opening);
            alive.forEach(s -> left.add(s.key));
            return List.copyOf(left);
        }
    }
    @Override public void close() {
        try {
            List<String> left = closeAll(Duration.ofSeconds(10));
            if (!left.isEmpty()) System.err.println("还有人没还: " + left);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}

final class ExportService {
    private final SharedChannels channels;
    ExportService(SharedChannels channels) { this.channels = channels; }
    void export(String merchant, String batchId) {
        try (SharedChannels.Lease lease = channels.borrow(merchant)) {
            lease.channel().export(batchId);
        }
    }
}

final class App {
    public static void main(String[] args) throws InterruptedException {
        SharedChannels channels = new SharedChannels(merchant -> new Channel() {
            public void export(String batchId) { System.out.println(merchant + " 导出 " + batchId); }
            public void close() { System.out.println("关 " + merchant); }
        });
        new ExportService(channels).export("m1", "B-1");
        SharedChannels.Lease held = channels.borrow("m1");
        channels.disable("m1");
        try { channels.borrow("m1"); }
        catch (IllegalStateException e) { System.out.println(e.getMessage()); }
        held.channel().export("B-2");
        held.close();
        held.close();
        channels.borrow("m2"); // 故意不还
        System.out.println("没关掉 " + channels.closeAll(Duration.ofMillis(100)));
    }
}
```

### 边界情况

- 空输入或 null：键、打开函数、打开结果为 null 抛异常。
- 重复或重入：凭证关两次只减一次；同一线程可借多张，各还各的。
- 并发：借和摘在同一个键的 `compute` 里，要么借到并记数，要么看到已停用。`disable` 与 `enable` 同时调用，结果看先后，业务里由一处管理停用。
- 失败：打开抛错直接给借的人，下一次再试；关闭抛错只记日志，该键仍视为已关。
- 上限：没有限制键的个数和每个资源的借用数；要限自己加。
- 长时间运行：打开函数在 `compute` 里执行，慢的话会挡住落在同一个桶的别的键，里面也不能再借本表。打开要几秒时，改成表里放一个「正在打开」的占位。`compute` 内部持有监视器锁，Java 21 上从虚拟线程调 `borrow`、打开又卡住时会占住底层线程：打开可能卡住就从平台线程调。
- 漏还：`closeAll` 报出键名（含还没打开完、`close` 还没返回的），资源不强关。`closeAll` 用平台守护线程去关，进程若立刻退出，卡住的 `close` 就做不完。要强关由业务决定。
- 线程被中断：`close` 还原中断标记并返回。

### 和规格卡不一样的地方

- 框架摘掉后再来的请求悄悄新建。业务代码停用场景听规格卡：进不来就报错（规则 4）。只是清缓存时照框架，让下一个人新建。
- 规格卡要求可能重启时记下谁还握着。骨架只在内存里记数，业务代码听规格卡。
