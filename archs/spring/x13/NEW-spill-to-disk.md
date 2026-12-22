# 内存放不下就转磁盘，再超才拒（PartGenerator）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 `Z22-25`，部分

现有变体都不合适：[S27](../../../shapes/S27-watermark-backpressure.md) 是满了让上游停；这里越第一条线是换个地方继续收。[S25](../../../shapes/S25-constraint-aggregation.md)、[S26](../../../shapes/S26-hierarchical-charge.md) 管额度来源和记账，也对不上。说它「部分」，是因为只能配两个数和目录，转存这一步换不了。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的等，或当场拒 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](NEW-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

内容大小事先不知道，又不能一超内存就拒。小的留内存，大的落盘，再大才拒。

业务例子：报销单上传附件。256 KB 以内在内存里处理，超过就写临时文件，超过 10 MB 拒收。

别用的时候：内容是短字段（金额、备注）。超了直接拒。框架对表单字段就是这么做的。

## 框架固定的流程

两条线的默认值：内存 256 KB，单个部分的磁盘 1 MB，部分数 50。

<!-- src: spring-web/src/main/java/org/springframework/http/codec/multipart/DefaultPartHttpMessageReader.java:52-58 -->
```java
private int maxInMemorySize = 256 * 1024;

private int maxHeadersSize = 10 * 1024;

private long maxDiskUsagePerPart = DataSize.ofMegabytes(1).toBytes();

private int maxParts = 50;
```

每来一块先记字节数。没过内存线就留着；第一次越线就转存。

<!-- src: spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:351-360 -->
```java
public void body(DataBuffer dataBuffer) {
	long prevCount = this.byteCount.get();
	long count = this.byteCount.addAndGet(dataBuffer.readableByteCount());
	if (PartGenerator.this.maxInMemorySize == -1 ||
			count <= PartGenerator.this.maxInMemorySize) {
		storeBuffer(dataBuffer);
	}
	else if (prevCount <= PartGenerator.this.maxInMemorySize) {
		switchToFile(dataBuffer, count);
	}
```

转存前先查磁盘线，过了才建临时文件，并把内存里已收的一起带过去。

<!-- src: spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:372-393 -->
```java
private void switchToFile(DataBuffer current, long byteCount) {
	if (PartGenerator.this.maxDiskUsagePerPart != -1 && byteCount > PartGenerator.this.maxDiskUsagePerPart) {
		DataBufferUtils.release(current);
		this.dispose();
		emitError(new DataBufferLimitException(
				"Part exceeded the disk usage limit of " + PartGenerator.this.maxDiskUsagePerPart +
						" bytes"));
		return;
	}

	List<DataBuffer> content = new ArrayList<>(this.content);
	content.add(current);
	this.releaseOnDispose = false;

	CreateFileState newState = new CreateFileState(this.headers, content, byteCount);
	if (changeState(this, newState)) {
		newState.createFile();
	}
	else {
		content.forEach(DataBufferUtils::release);
	}
}
```

之后每块先记数再写。超磁盘线就关通道、删文件、抛错：

<!-- src: spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:564-571 -->
```java
else {
	MultipartUtils.closeChannel(this.channel);
	MultipartUtils.deleteFile(this.file);
	DataBufferUtils.release(dataBuffer);
	emitError(new DataBufferLimitException(
			"Part exceeded the disk usage limit of " + PartGenerator.this.maxDiskUsagePerPart +
					" bytes"));
}
```

建文件和写盘期间状态的 `canRequest()` 返回 false，不向上游要下一块，写完才要。

## 实现者写什么

使用者只配数值和目录。拿到的 `Part` 不分内存版和文件版。用完调 `delete()`。

走 `exchange.getMultipartData()` 读的，框架在请求处理完时代删（请求中途被取消走不到这一步，推断）：

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/DefaultServerWebExchange.java:242-252 -->
```java
public Mono<Void> cleanupMultipart() {
	return Mono.defer(() -> {
		if (this.multipartRead) {
			return Mono.usingWhen(getMultipartData().onErrorComplete().map(this::collectParts),
					parts -> Mono.empty(),
					parts -> Flux.fromIterable(parts).flatMap(part -> part.delete().onErrorComplete())
			);
		}
		else {
			return Mono.empty();
		}
```

## 写错了谁来拦

超线抛 `DataBufferLimitException`，部分个数超了抛 `DecodingException`。忘了删临时文件没人查。

要当心的几处：

- **清理只管 `getMultipartData()` 这条路。** 直接用 `Flux<Part>` 读的，要自己删（推断自上面的 `multipartRead` 判断）。
- **内存线设 -1，全部进内存**，磁盘上限和目录设置都被忽略。
- 磁盘线是单个部分的，不是整个请求的。总量要乘上部分数。
- 默认磁盘线只有 1 MB，收大附件必须改。
- 表单字段用 `<` 比较，文件部分用 `<=`。正好等于内存线时，字段被拒，文件还在内存。

## 照着写

规则：

1. 三个上限都要显式配：单个内存、单个磁盘、个数。
2. 先查磁盘线，再建文件。
3. 出错、取消、超限的每条路都关通道并删文件。
4. 调用方只看统一接口，不判断内容在内存还是磁盘。
5. 交出去的文件由请求结束时的统一清理删，不靠业务记得。

示意，已编译，未运行（Java）（省略了并发）：

<!-- stub: static class TooLargeException extends RuntimeException {} -->

```text
// 个数上限在外层收附件处查；外层用 try-with-resources，请求结束即删
final class AttachmentBuffer implements AutoCloseable {
    private static final int MEM = 256 * 1024;
    private static final long DISK = 10L * 1024 * 1024;
    private final ByteArrayOutputStream memory = new ByteArrayOutputStream();
    private OutputStream out = memory;
    private Path file;
    private long size;

    void write(byte[] chunk) throws IOException {
        size += chunk.length;
        if (size > DISK) throw new TooLargeException();   // close 负责删
        if (file == null && size > MEM) {
            file = Files.createTempFile("att", ".tmp");
            out = Files.newOutputStream(file);
            memory.writeTo(out);
            memory.reset();
        }
        out.write(chunk);
    }
    InputStream open() throws IOException {   // 调用方只用它，不管内容在哪
        return file == null ? new ByteArrayInputStream(memory.toByteArray())
                : Files.newInputStream(file);
    }

    public void close() throws IOException {
        try { out.close(); }
        finally { if (file != null) Files.deleteIfExists(file); }
    }
}
```

和构形页不一样的地方：

- 多了中间档：越线不拒也不长停，换地方放。
- 两个阈值之外没有扩展点。
