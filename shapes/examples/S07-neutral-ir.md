# S07 中立中间表示：源码走读

> 规格卡：[S07 中立中间表示](../S07-neutral-ir.md)｜源码：Linux 7.0｜实例：VFS 的 iomap 与 ext2
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

外面各家的格式先各自翻译成同一种内部表示，核心逻辑只认这一种；新增一家只加一个翻译器。

- **生活里**：国际会议：各国代表的发言先译成工作语言，讨论只用工作语言进行。
- **业务里**：各渠道订单转成标准订单；各银行的对账文件转成统一流水；各供应商的商品数据转成标准商品模型。
- **属于**：[X04 对接](../X04-integration.md)，各家不一样，先抹平再处理。同一个构形下的其它变体：[S06 能力协商与回退](../S06-capability-negotiation.md)、[S29 可扩展接口契约](../S29-extensible-contract.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 iomap。`fs/iomap/iter.c` 的 `iomap_iter` 是引擎，它反复向文件系统要「这一段文件对应磁盘上的什么」，规范表示是 `struct iomap`（偏移、长度、类型、标志）。实现者是 ext2，它在 `ext2_iomap_begin` 里把自己的块映射翻译成 `struct iomap`。读完能看到：调用者的循环写法、实现者怎么填规范表示、引擎用 `WARN_ON_ONCE` 守着哪些不变量。

## 1. 框架这边：固定的流程
<!-- src: fs/iomap/buffered-io.c:600-602 -->
```c
while ((ret = iomap_iter(&iter, ops)) > 0)
	iter.status = iomap_read_folio_iter(&iter, ctx,
			&bytes_submitted);
```
<!-- src: fs/iomap/iter.c:61-71 -->
```c
int iomap_iter(struct iomap_iter *iter, const struct iomap_ops *ops)
{
	bool stale = iter->iomap.flags & IOMAP_F_STALE;
	ssize_t advanced;
	u64 olen;
	int ret;

	trace_iomap_iter(iter, ops, _RET_IP_);

	if (!iter->iomap.length)
		goto begin;
```
<!-- src: fs/iomap/iter.c:77-87 -->
```c
advanced = iter->pos - iter->iter_start_pos;
olen = iter->len + advanced;

if (ops->iomap_end) {
	ret = ops->iomap_end(iter->inode, iter->iter_start_pos,
			iomap_length_trim(iter, iter->iter_start_pos,
					  olen),
			advanced, iter->flags, &iter->iomap);
	if (ret < 0 && !advanced)
		return ret;
}
```
<!-- src: fs/iomap/iter.c:99-116 -->
```c
	if (iter->status < 0)
		ret = iter->status;
	else if (iter->len == 0 || (!advanced && !stale))
		ret = 0;
	else
		ret = 1;
	iomap_iter_reset_iomap(iter);
	if (ret <= 0)
		return ret;

begin:
	ret = ops->iomap_begin(iter->inode, iter->pos, iter->len, iter->flags,
			       &iter->iomap, &iter->srcmap);
	if (ret < 0)
		return ret;
	iomap_iter_done(iter);
	return 1;
}
```
读法：
- `iomap_read_folio` 这类调用者只写 `while ((ret = iomap_iter(&iter, ops)) > 0)`，循环体拿到的是已填好的 `iter->iomap`，位置推进和收尾都在引擎里（R10）。
- `goto begin` 是第一次进入的路径：`iter->iomap.length` 为 0 说明还没有映射，直接向实现者要。
- `ops->iomap_end` 先判空再调，是可选扩展点；它拿到的 `advanced` 是循环体实际做了多少。
- `ops->iomap_begin(...)` 是必填扩展点，产出写进 `&iter->iomap`；引擎之后只看这个结构，不看文件系统的私有类型（卡的固定流程第 4 步）。
- `ret` 为 1 表示继续下一段，0 或负数结束循环；`iter->len == 0` 时停，说明实现者只需回答「这一段是什么」，剩余部分由循环继续问。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/ext2/inode.c:806-808 -->
```c
static int ext2_iomap_begin(struct inode *inode, loff_t offset, loff_t length,
		unsigned flags, struct iomap *iomap, struct iomap *srcmap)
{
```
<!-- src: fs/ext2/inode.c:835-845 -->
```c
ret = ext2_get_blocks(inode, first_block, max_blocks,
		&bno, &new, &boundary, create);
if (ret < 0)
	return ret;

iomap->flags = 0;
iomap->offset = (u64)first_block << blkbits;
if (flags & IOMAP_DAX)
	iomap->dax_dev = sbi->s_daxdev;
else
	iomap->bdev = inode->i_sb->s_bdev;
```
<!-- src: fs/ext2/inode.c:847-868 -->
```c
if (ret == 0) {
	/*
	 * Switch to buffered-io for writing to holes in a non-extent
	 * based filesystem to avoid stale data exposure problem.
	 */
	if (!create && (flags & IOMAP_WRITE) && (flags & IOMAP_DIRECT))
		return -ENOTBLK;
	iomap->type = IOMAP_HOLE;
	iomap->addr = IOMAP_NULL_ADDR;
	iomap->length = 1 << blkbits;
} else {
	iomap->type = IOMAP_MAPPED;
	iomap->addr = (u64)bno << blkbits;
	if (flags & IOMAP_DAX)
		iomap->addr += sbi->s_dax_part_off;
	iomap->length = (u64)ret << blkbits;
	iomap->flags |= IOMAP_F_MERGED;
}

if (new)
	iomap->flags |= IOMAP_F_NEW;
return 0;
```
<!-- src: fs/ext2/inode.c:889-892 -->
```c
const struct iomap_ops ext2_iomap_ops = {
	.iomap_begin		= ext2_iomap_begin,
	.iomap_end		= ext2_iomap_end,
};
```
读法：
- `ext2_get_blocks` 是 ext2 自己的块映射查询，是来源私有部分；下面几行把它的结果翻译成 `iomap->offset`、`iomap->type`、`iomap->addr`、`iomap->length`。
- `ret == 0` 的分支把洞写成 `IOMAP_HOLE` 加 `IOMAP_NULL_ADDR`，长度只给一个块；有映射则写 `IOMAP_MAPPED`，长度是 ext2 一次连续映射到的块数。这就是「只返回一个能表达的单段映射」。
- 去向表达不了的情形用返回码拒绝：对直接 IO 写洞，`return -ENOTBLK`，调用者随后改走缓冲 IO。
- `ext2_iomap_ops` 的两行是登记：`.iomap_begin` 必填，`.iomap_end` 在这里也填了。

## 3. 检查：写错了谁来拦
<!-- src: fs/iomap/iter.c:23-30 -->
```c
int iomap_iter_advance(struct iomap_iter *iter, u64 count)
{
	if (WARN_ON_ONCE(count > iomap_length(iter)))
		return -EIO;
	iter->pos += count;
	iter->len -= count;
	return 0;
}
```
<!-- src: fs/iomap/iter.c:34-37 -->
```c
WARN_ON_ONCE(iter->iomap.offset > iter->pos);
WARN_ON_ONCE(iter->iomap.length == 0);
WARN_ON_ONCE(iter->iomap.offset + iter->iomap.length <= iter->pos);
WARN_ON_ONCE(iter->iomap.flags & IOMAP_F_STALE);
```
<!-- src: fs/iomap/iter.c:89-91 -->
```c
/* detect old return semantics where this would advance */
if (WARN_ON_ONCE(iter->status > 0))
	iter->status = -EIO;
```
读法：
- `iomap_iter_advance` 拒绝超出剩余长度的推进，`WARN_ON_ONCE` 之后返回 `-EIO`；位置只在这里变，对应 R10。
- `iomap_iter_done` 在每次 `iomap_begin` 返回后检查实现者交来的 `struct iomap`：起点在当前位置之后、长度为零、整段落在当前位置之前、带了 `IOMAP_F_STALE`，都会告警。这挡的是实现者把映射填错。
- 第 90 行把旧语义的正数 `iter->status` 当作 `-EIO`，挡的是循环体仍按旧约定返回已处理字节数。
- 「循环体不得自行推进位置」和「去向不读来源私有类型」这两点没有编译期检查，只靠约定和评审。
- 调用者是否真的用 `while` 循环调 `iomap_iter`，源码里没有检查，只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：规范表示 | `include/linux/iomap.h` 的 `struct iomap`，被 `fs/iomap/iter.c:110` 的 `iomap_begin` 调用填写 |
| 固定流程：core 持有的遍历 | `fs/iomap/iter.c:61` 的 `iomap_iter` |
| 固定流程：来源翻译 | `fs/ext2/inode.c:806` 的 `ext2_iomap_begin` |
| 固定流程：去向只读规范表示 | `fs/iomap/iter.c:110-111` 的 `&iter->iomap` |
| 固定流程：表达不了时拒绝 | `fs/ext2/inode.c:853` 的 `-ENOTBLK` |
| 扩展点：翻译函数登记 | `fs/ext2/inode.c:889-892` 的 `ext2_iomap_ops` |
| 扩展点：收尾回调（可空） | `fs/iomap/iter.c:80` 的 `ops->iomap_end` |
| R10 位置只经 `iomap_iter_advance` 推进 | `fs/iomap/iter.c:25-27` |
| R10 旧语义被识别 | `fs/iomap/iter.c:90` 的 `WARN_ON_ONCE` |
