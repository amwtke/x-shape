# S33 意图日志与重放：源码走读

> 规格卡：[S33 意图日志与重放](../S33-intent-log-replay.md)｜源码：Linux 7.0｜实例：XFS 的延迟操作与日志恢复（意图项、完成项、`xfs_defer_op_type` 的回调表）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

动手之前先把「要做什么」写到持久的地方，做完再记一条「做完了」；重启后先读日志，把有意图、没完成的按类型交给对应的重放函数做完或撤掉。

- **生活里**：装修施工单：每项开工前登记、完工后打勾；换了工人，照着单子把没打勾的接着干。
- **业务里**：下单要扣库存、建订单、发券：每步动手前记一条，服务重启后把没记「完成」的接着做完；发件箱表里没发出去的消息重发。
- **属于**：[X15 恢复与对账](../X15-recovery-and-reconcile.md)，做到一半进程没了，回来能接着做完或撤干净。同一个构形下的其它变体：[S34 待办标记与重做](../S34-dirty-mark-redo.md)、[S35 期望状态对账](../S35-desired-state-reconcile.md)、[S53 进度位点续做](../S53-progress-cursor-resume.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 XFS 文件系统里「先记意图、做完记完成、重启后补做没完成的」这一套。引擎在 `fs/xfs/libxfs/xfs_defer.c` 里为每批待办先写意图项，做的时候同一个事务里写完成项；重启时 `fs/xfs/xfs_log_recover.c` 把日志里没有完成项配对的意图找出来，交给各种操作自己写的 `recover_work`。读完能看到：引擎代码、一种操作（块映射更新）填了哪些回调、写错了谁来拦。

## 1. 框架这边：固定的流程
先看实现者要填的回调表。后面每一步都是引擎在某个时刻调用其中一个：
<!-- src: fs/xfs/libxfs/xfs_defer.h:49-66 -->
```c
struct xfs_defer_op_type {
	const char		*name;
	unsigned int		max_items;
	struct xfs_log_item *(*create_intent)(struct xfs_trans *tp,
			struct list_head *items, unsigned int count, bool sort);
	void (*abort_intent)(struct xfs_log_item *intent);
	struct xfs_log_item *(*create_done)(struct xfs_trans *tp,
			struct xfs_log_item *intent, unsigned int count);
	int (*finish_item)(struct xfs_trans *tp, struct xfs_log_item *done,
			struct list_head *item, struct xfs_btree_cur **state);
	void (*finish_cleanup)(struct xfs_trans *tp,
			struct xfs_btree_cur *state, int error);
	void (*cancel_item)(struct list_head *item);
	int (*recover_work)(struct xfs_defer_pending *dfp,
			    struct list_head *capture_list);
	struct xfs_log_item *(*relog_intent)(struct xfs_trans *tp,
			struct xfs_log_item *intent,
			struct xfs_log_item *done_item);
```
读法：
- `create_intent`、`create_done`、`finish_item`、`recover_work`、`cancel_item`、`abort_intent`、`relog_intent` 是实现者要填的扩展点（对应卡里第 2 节的「建意图记录」「建完成记录」「执行一步」「重放」「取消或撤销」「长期未完成的续写」）。
- 回调表在 `struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49`），引擎只拿着这个表的指针，不知道具体是哪种操作。

固定流程第 1 步，动手前先写意图：
<!-- src: fs/xfs/libxfs/xfs_defer.c:286-297 -->
```c
lip = dfp->dfp_ops->create_intent(tp, &dfp->dfp_work, dfp->dfp_count,
		sort);
if (!lip)
	return 0;
if (IS_ERR(lip))
	return PTR_ERR(lip);

tp->t_flags |= XFS_TRANS_DIRTY;
xfs_trans_add_item(tp, lip);
set_bit(XFS_LI_DIRTY, &lip->li_flags);
dfp->dfp_intent = lip;
return 1;
```
读法：
- `dfp_ops->create_intent` 是实现者填的建意图记录；`xfs_defer_create_intent`（`fs/xfs/libxfs/xfs_defer.c:276`）负责调用并把结果挂进事务（`xfs_trans_add_item`），这一步由引擎固定（R1）。

固定流程第 2、3 步，做一步并在同一事务里生成完成项：
<!-- src: fs/xfs/libxfs/xfs_defer.c:590-595 -->
```c
xfs_defer_create_done(tp, dfp);
list_for_each_safe(li, n, &dfp->dfp_work) {
	list_del(li);
	dfp->dfp_count--;
	trace_xfs_defer_finish_item(tp->t_mountp, dfp, li);
	error = ops->finish_item(tp, dfp->dfp_done, li, &state);
```
读法：
- `xfs_defer_create_done` 先于 `finish_item` 调用，生成的完成项与本次改动在同一个事务里提交（R2，固定流程第 3 步）。
- `finish_item` 是「执行一步」扩展点；返回 `-EAGAIN` 时引擎换一个新事务并重新写意图（`fs/xfs/libxfs/xfs_defer.c:609` 的 `xfs_defer_create_intent`），所以一件事可以跨多个事务（固定流程第 2 步）。

固定流程第 4 步，重启时在对外服务之前，把剩下的意图逐个交给各类型的重放函数：
<!-- src: fs/xfs/xfs_log_recover.c:2611-2625 -->
```c
	/*
	 * NOTE: If your intent processing routine can create more
	 * deferred ops, you /must/ attach them to the capture list in
	 * the recover routine or else those subsequent intents will be
	 * replayed in the wrong order!
	 *
	 * The recovery function can free the log item, so we must not
	 * access dfp->dfp_intent after it returns.  It must dispose of
	 * @dfp if it returns 0.
	 */
	error = xfs_defer_finish_recovery(log->l_mp, dfp,
			&capture_list);
	if (error)
		break;
}
```
读法：
- `xfs_defer_finish_recovery` 是引擎循环里唯一的入口，循环遍历的是 `log->r_dfops`，即日志里读出来但没配上完成项的意图（固定流程第 5 步）。
- 注释写明：重放函数若又产生新的延迟操作，必须挂到 `capture_list`，否则顺序会错（R6，只有注释）。

`xfs_defer_finish_recovery`（`fs/xfs/libxfs/xfs_defer.c:916`）里一句 `ops->recover_work(dfp, capture_list)`（`fs/xfs/libxfs/xfs_defer.c:925`）就是按类型分派：`ops` 是这条意图自带的回调表指针，引擎不用自己写 switch。

## 2. 业务这边：一个实现者写了什么
块映射更新这种操作（`fs/xfs/xfs_bmap_item.c`）把回调表填成这样：
<!-- src: fs/xfs/xfs_bmap_item.c:593-603 -->
```c
const struct xfs_defer_op_type xfs_bmap_update_defer_type = {
	.name		= "bmap",
	.max_items	= XFS_BUI_MAX_FAST_EXTENTS,
	.create_intent	= xfs_bmap_update_create_intent,
	.abort_intent	= xfs_bmap_update_abort_intent,
	.create_done	= xfs_bmap_update_create_done,
	.finish_item	= xfs_bmap_update_finish_item,
	.cancel_item	= xfs_bmap_update_cancel_item,
	.recover_work	= xfs_bmap_recover_work,
	.relog_intent	= xfs_bmap_relog_intent,
};
```
读法：
- 每种操作一个这样的表，每行一个回调：建意图 `xfs_bmap_update_create_intent`、建完成 `xfs_bmap_update_create_done`、执行一步 `xfs_bmap_update_finish_item`、取消 `xfs_bmap_update_cancel_item`、重放 `xfs_bmap_recover_work`、续写 `xfs_bmap_relog_intent`。
- `rg -n "\.recover_work\s*=" fs/xfs` 共 10 处，分布在 bmap、refcount、extfree、exchmaps、attr、rmap 6 个文件，各自实现自己的重放。

恢复时「日志项类型」怎么找到处理表：
<!-- src: fs/xfs/xfs_log_recover.c:1829-1840 -->
```c
static const struct xlog_recover_item_ops *
xlog_find_item_ops(
	struct xlog_recover_item		*item)
{
	unsigned int				i;

	for (i = 0; i < ARRAY_SIZE(xlog_recover_item_ops); i++)
		if (ITEM_TYPE(item) == xlog_recover_item_ops[i]->item_type)
			return xlog_recover_item_ops[i];

	return NULL;
}
```
读法：
- `ITEM_TYPE(item) == xlog_recover_item_ops[i]->item_type` 按类型码线性查表；查不到返回 `NULL`。
- 这张表 `xlog_recover_item_ops`（`fs/xfs/xfs_log_recover.c:1803`）是手写数组，新增一种日志项类型，要自己记得往里加。

完成项怎么和意图配对（同一个循环按编号找）：
<!-- src: fs/xfs/xfs_log_recover.c:1728-1739 -->
```c
list_for_each_entry_safe(dfp, n, &log->r_dfops, dfp_list) {
	struct xfs_log_item	*lip = dfp->dfp_intent;

	if (lip->li_type != intent_type)
		continue;
	if (!lip->li_ops->iop_match(lip, intent_id))
		continue;

	ASSERT(xlog_item_is_intent(lip));

	xfs_defer_cancel_recovery(log->l_mp, dfp);
}
```
读法：
- `lip->li_ops->iop_match(lip, intent_id)` 用编号匹配：读到一个完成项，就找出对应意图，`xfs_defer_cancel_recovery` 把它从待重放名单里去掉（固定流程第 3、6 步配对与回收）。

## 3. 检查：写错了谁来拦
重放前先验证记录，坏记录拒绝：
<!-- src: fs/xfs/xfs_bmap_item.c:508-512 -->
```c
if (!xfs_bui_validate(mp, buip)) {
	XFS_CORRUPTION_ERROR(__func__, XFS_ERRLEVEL_LOW, mp,
			&buip->bui_format, sizeof(buip->bui_format));
	return -EFSCORRUPTED;
}
```
读法：
- `xfs_bui_validate` 不通过就 `XFS_CORRUPTION_ERROR` 并返回 `-EFSCORRUPTED`，不硬做（R7）；这是返回值加错误宏，运行时一直有效。

引擎循环里的断言：
- `ASSERT(xlog_item_is_intent(dfp->dfp_intent))`（`fs/xfs/xfs_log_recover.c:2602`）保证列表里全是意图项；同一个函数里的 `ASSERT(XFS_LSN_CMP(...))`（`fs/xfs/xfs_log_recover.c:2609`）保证不会读到比日志末尾还新的意图。`ASSERT` 只在调试构建里生效。
- `xfs_defer_add` 入口的 `ASSERT(tp->t_flags & XFS_TRANS_PERM_LOG_RES)`（`fs/xfs/libxfs/xfs_defer.c:847`）要求事务带永久日志预留，同样只在调试构建里生效（R1）。

规则里只靠约定的部分：
- 「重放必须可以重复执行」（R5）：`struct xfs_defer_op_type` 附近没有读到这样的要求，也没有检查。上面 `xfs_defer_finish_recovery` 的注释只说 `dfp` 的处置，没说幂等。
- 「新产生的延迟操作要挂捕获列表」（R6）：只有上面那段 `NOTE` 注释，没有检查。
- 「类型表要登记全」（R4）：数组 `xlog_recover_item_ops`（`fs/xfs/xfs_log_recover.c:1803`）手写，漏登记没有编译期检查。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：先写意图 | `fs/xfs/libxfs/xfs_defer.c:286` 的 `create_intent` 调用（`xfs_defer_create_intent`，`:276`） |
| 固定流程第 2 步：执行一步 | `fs/xfs/libxfs/xfs_defer.c:595` 的 `finish_item` |
| 固定流程第 3 步：完成记录，同事务 | `fs/xfs/libxfs/xfs_defer.c:590` 的 `xfs_defer_create_done` |
| 固定流程第 4 步：重启先扫日志 | `fs/xfs/xfs_log_recover.c:2601` 的 `list_for_each_entry_safe` 遍历 `r_dfops` |
| 固定流程第 5 步：按类型重放 | `fs/xfs/libxfs/xfs_defer.c:925` 的 `recover_work`；`fs/xfs/xfs_log_recover.c:1830` 的 `xlog_find_item_ops` |
| 固定流程第 6 步：回收 | `fs/xfs/xfs_log_recover.c:1738` 的 `xfs_defer_cancel_recovery`；续写 `fs/xfs/libxfs/xfs_defer.c:508` 的 `xfs_defer_relog_intent` |
| 扩展点：每种操作一行 | `fs/xfs/xfs_bmap_item.c:593` 的 `xfs_bmap_update_defer_type` |
| R6 新操作挂捕获列表 | `fs/xfs/xfs_log_recover.c:2612` 的 `NOTE`，只靠注释 |
| R7 先验证再重放 | `fs/xfs/xfs_bmap_item.c:509` 的 `XFS_CORRUPTION_ERROR` |

## 5. 再看一处
ext4 的快速提交走同一条路，但分派方式不同：
<!-- src: fs/ext4/fast_commit.c:2246-2252 -->
```c
switch (tl.fc_tag) {
case EXT4_FC_TAG_LINK:
	ret = ext4_fc_replay_link(sb, &tl, val);
	break;
case EXT4_FC_TAG_UNLINK:
	ret = ext4_fc_replay_unlink(sb, &tl, val);
	break;
```
这是 `fs/ext4/fast_commit.c` 的 `ext4_fc_replay`，重放时按标签 switch，每个标签一个函数，如 `ext4_fc_replay_link`（`fs/ext4/fast_commit.c:2248`）。和 XFS 相同的是：重启时由日志加载流程调用（回调在 `fs/ext4/fast_commit.c:2296` 注册给 `j_fc_replay_callback`），一个 tail 标签标志整批已完成（`EXT4_FC_TAG_TAIL`，`fs/ext4/fast_commit.c:86`）。不同的是：没有回调表，分派是写死的 switch，`default` 分支返回 `-ECANCELED`（`fs/ext4/fast_commit.c:2279`）；另外它把「重放可重复」写成了原则：日志里记的是操作的结果，不是过程（`fs/ext4/fast_commit.c:108` 的 `idempotent`）。XFS 没有这样的说明。
