# S34 待办标记与重做：源码走读

> 规格卡：[S34 待办标记与重做](../S34-dirty-mark-redo.md)｜源码：Linux 7.0｜实例：ext4 的孤儿 inode 链（登记、摘除、挂载时统一重做）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

不记每一步做了什么，只在动手前给对象留一个「可能没做完」的记号，做完擦掉；重启后把还留着记号的对象统一重做一遍，不管当时做到哪一步。

- **生活里**：借书卡：书借走时卡片留在盒子里，还回来才抽走；盘点时盒子里还剩哪几张，就去追哪几本。
- **业务里**：订单先置为「处理中」再去调支付，回来改成终态；补偿任务定时扫停在「处理中」太久的单子，统一去查一次结果。
- **属于**：[X15 恢复与对账](../X15-recovery-and-reconcile.md)，做到一半进程没了，回来能接着做完或撤干净。同一个构形下的其它变体：[S33 意图日志与重放](../S33-intent-log-replay.md)、[S35 期望状态对账](../S35-desired-state-reconcile.md)、[S53 进度位点续做](../S53-progress-cursor-resume.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 ext4 的孤儿 inode 链：删除或截断一个文件之前，先把它的 inode 登记到一张名单上；做完再从名单上摘掉；机器要是中途挂了，下次挂载时把名单上还剩的统一收拾一遍。读完能看到登记的地方、摘除的地方、挂载时的扫描循环和那个统一的重做函数，以及写错时谁来拦。

## 1. 框架这边：固定的流程
<!-- src: fs/ext4/namei.c:3188-3192 -->
```c
/* There's no need to set i_disksize: the fact that i_nlink is
 * zero will ensure that the right thing happens during any
 * recovery. */
inode->i_size = 0;
ext4_orphan_add(handle, inode);
```
<!-- src: fs/ext4/inode.c:296-303 -->
```c
 * Kill off the orphan record which ext4_truncate created.
 * AKPM: I think this can be inside the above `if'.
 * Note that ext4_orphan_del() has to be able to cope with the
 * deletion of a non-existent orphan - this is because we don't
 * know if ext4_truncate() actually created an orphan record.
 * (Well, we could do this if we need to, but heck - it works)
 */
ext4_orphan_del(handle, inode);
```
<!-- src: fs/ext4/super.c:5692-5694 -->
```c
EXT4_SB(sb)->s_mount_state |= EXT4_ORPHAN_FS;
ext4_orphan_cleanup(sb, es);
EXT4_SB(sb)->s_mount_state &= ~EXT4_ORPHAN_FS;
```
<!-- src: fs/ext4/orphan.c:465-472 -->
```c
inode = ext4_orphan_get(sb, le32_to_cpu(es->s_last_orphan));
if (IS_ERR(inode)) {
	es->s_last_orphan = 0;
	break;
}

list_add(&EXT4_I(inode)->i_orphan, &EXT4_SB(sb)->s_orphan);
ext4_process_orphan(inode, &nr_truncates, &nr_orphans);
```
读法：
- `ext4_orphan_add`（`fs/ext4/namei.c:3192`）在真正去掉文件之前登记，对应固定流程第 1 步。登记时 `i_size` 已清成 0、`i_nlink` 已清成 0，注释说「恢复时自然会做对」，也就是登记的只是「这个 inode 可能没处理完」，不是「接下来做哪几步」（R6、R8）。
- `ext4_orphan_del`（`fs/ext4/inode.c:303`）在事情做完时摘除，对应第 3 步。注释特别说明它要能应付「摘一个根本不在名单上的」，所以摘除可以多摘、晚摘。
- `ext4_orphan_cleanup`（`fs/ext4/super.c:5693`）在挂载过程里被调用，对应第 4 步：扫描发生在正常服务之前（R3）。
- `ext4_orphan_get` 取出名单上的下一个，`ext4_process_orphan` 处理它（`fs/ext4/orphan.c:465`、`:472`）：每个 inode 走同一个函数，没有按类型分派（R4，固定流程第 5 步）。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/ext4/orphan.c:328-337 -->
```c
if (inode->i_nlink) {
	if (test_opt(sb, DEBUG))
		ext4_msg(sb, KERN_DEBUG,
			"%s: truncating inode %lu to %lld bytes",
			__func__, inode->i_ino, inode->i_size);
	ext4_debug("truncating inode %lu to %lld bytes\n",
		   inode->i_ino, inode->i_size);
	inode_lock(inode);
	truncate_inode_pages(inode->i_mapping, inode->i_size);
	ret = ext4_truncate(inode);
```
<!-- src: fs/ext4/orphan.c:349-358 -->
```c
} else {
	if (test_opt(sb, DEBUG))
		ext4_msg(sb, KERN_DEBUG,
			"%s: deleting unreferenced inode %lu",
			__func__, inode->i_ino);
	ext4_debug("deleting unreferenced inode %lu\n",
		   inode->i_ino);
	(*nr_orphans)++;
}
iput(inode);  /* The delete magic happens here! */
```
读法：
- 这就是实现者写的「重做函数」扩展点：`ext4_process_orphan`（`fs/ext4/orphan.c:321`）。它不问当时做到了哪一步，只看 inode 现在的样子：`i_nlink` 还不为零，说明是截断没做完，调 `ext4_truncate`；为零，说明是删除没做完，交给最后的 `iput`。这是卡里 R6 的原样体现。
- 两个分支最后都落到同一句 `iput(inode)`（`fs/ext4/orphan.c:358`），注释说「删除的魔法在这里发生」：真正的清理动作在引擎已有的代码里，不是这个函数新写的。
- 截断失败时 `ext4_orphan_del(NULL, inode)` 手工把内存里的名单清掉（`fs/ext4/orphan.c:344`），这是第 6 步的一部分：做不下去时不留下半拉子的内存状态，磁盘上的标记留给下次挂载。
- 标记存放处、标记粒度（一个 inode）、什么时候清，都由登记与摘除的调用点决定，不在重做函数里；规格卡里的「标记粒度」「标记存放处」「清标记时机」三个扩展点在这里是调用点上的选择。

## 3. 检查：写错了谁来拦
<!-- src: fs/ext4/orphan.c:112-113 -->
```c
WARN_ON_ONCE(!(inode_state_read_once(inode) & (I_NEW | I_FREEING)) &&
	     !inode_is_locked(inode));
```
<!-- src: fs/ext4/orphan.c:123-124 -->
```c
ASSERT((S_ISREG(inode->i_mode) || S_ISDIR(inode->i_mode) ||
	  S_ISLNK(inode->i_mode)) || inode->i_nlink == 0);
```
<!-- src: fs/ext4/orphan.c:366-369 -->
```c
* In order to keep the orphan inode chain consistent during traversal (in
* case of crash during recovery), we link each inode into the superblock
* orphan list_head and handle it the same way as an inode deletion during
* normal operation (which journals the operations for us).
```
读法：
- `WARN_ON_ONCE` 拦登记时的锁用法：既不是新建也不是正在释放的 inode，调用者必须持有 `i_rwsem`（`fs/ext4/orphan.c:112`）。这是运行期告警，不阻止出错。
- `ASSERT` 拦登记对象的类型：只有常规文件、目录、符号链接，或者 `i_nlink` 为零的才应该登记（`fs/ext4/orphan.c:123`）。
- R1「登记在动手之前」、R2「清标记晚于做完」、R3「扫描在服务之前」没有机器检查，只靠约定：调用点在哪、次序怎样，编译器和告警都看不见。
- R5「重做可重复」只靠设计和注释：第三段注释说，为了让重做途中再崩也不乱，把每个 inode 重新链到超级块的名单上，按平时删除的方式处理（就是 `ext4_orphan_cleanup`，`fs/ext4/orphan.c:378`，前面那段注释）。重做是否真的可重复，只能靠崩溃注入测试查。
- R4「不按类型分派」没有检查，因为这里压根没有类型表。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：动手前登记 | `fs/ext4/namei.c:3192` 的 `ext4_orphan_add` |
| 固定流程第 2 步：做事 | `fs/ext4/inode.c:303` 的 `ext4_orphan_del` 之前的截断与释放 |
| 固定流程第 3 步：做完清标记 | `fs/ext4/inode.c:303` 的 `ext4_orphan_del` |
| 固定流程第 4 步：重启扫描 | `fs/ext4/super.c:5693` 的 `ext4_orphan_cleanup` |
| 固定流程第 5 步：同一种重做 | `fs/ext4/orphan.c:472` 的 `ext4_process_orphan` |
| 固定流程第 6 步：重做可重复 | `fs/ext4/orphan.c:378` 的 `ext4_orphan_cleanup` 前面那段注释 |
| 扩展点：重做函数 | `fs/ext4/orphan.c:321` 的 `ext4_process_orphan` |
| 扩展点：标记粒度、存放处 | 一个 inode；超级块上的链或孤儿文件，`fs/ext4/orphan.c:101` 的 `ext4_orphan_add` |
| R6 只看现状 | `fs/ext4/orphan.c:328` 的 `i_nlink` 分支 |
| R8 标记里只有键 | `fs/ext4/orphan.c:480` 的 `ext4_orphan_get`，从名单里只取 inode 号 |

## 5. 再看一处
<!-- src: drivers/md/md.c:9193-9205 -->
```c
static void md_bitmap_start(struct mddev *mddev,
			    struct md_io_clone *md_io_clone)
{
	md_bitmap_fn *fn = unlikely(md_io_clone->rw == STAT_DISCARD) ?
			   mddev->bitmap_ops->start_discard :
			   mddev->bitmap_ops->start_write;

	if (mddev->pers->bitmap_sector)
		mddev->pers->bitmap_sector(mddev, &md_io_clone->offset,
					   &md_io_clone->sectors);

	fn(mddev, md_io_clone->offset, md_io_clone->sectors);
}
```
这是 md 的写意图位图，粒度是一块区域而不是一个对象：每次写入下发前，`md_bitmap_start`（`drivers/md/md.c:9193`）调 `bitmap_ops->start_write` 把这块区域在位图里置位；写完后由 `md_bitmap_end`（`drivers/md/md.c:9207`）清位，且清位是延后的。阵列下次启动时只把还带着位的区域交给 `pers->sync_request`（`drivers/md/md.c:9699`）重新同步，干净区域被 `skip_sync_blocks` 跳过（`drivers/md/md.c:9694`）。和 ext4 相同的是：登记在动手之前、重做不分类型；不同的是：标记是区域，重做是重新同步而不是删除。
