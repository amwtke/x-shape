# S38 未命中填充：源码走读

> 规格卡：[S38 未命中填充](../S38-fill-on-miss.md)｜源码：Linux 7.0｜实例：目录项缓存的并发查找（`__lookup_slow` 与 `d_alloc_parallel`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

使用者只管按键来要；缓存里没有时，由框架调实现者给的填充函数去取，同一个键同时只填一次，其他人等这一次的结果；确实没有的，也可以记一条「没有」。

- **生活里**：办公室订奶茶：一个人去问今天有什么口味，其他人等他回来说，不用每人都跑一趟。
- **业务里**：热点商品的缓存过期，上万个请求同时来：只放一个去查库，其余等结果；查不到的商品也记一条，免得每次都打到库里。
- **属于**：[X17 缓存与失效](../X17-cache-and-invalidation.md)，留一份下次直接用；源头变了，这一份按规矩作废。同一个构形下的其它变体：[S39 改时通知失效](../S39-invalidate-on-change.md)、[S40 用时校验](../S40-validate-on-use.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么

选的是目录项缓存里按名字查找一个子项的慢路径：`__lookup_slow` 是唯一入口，没命中时靠 `d_alloc_parallel` 建一个占位项并挂进「正在查找」哈希表，别的并发请求查到这个占位项就睡下等，真正去调用文件系统 `i_op->lookup` 的只有第一个到的那个。读完能看到占位怎么建、等待者怎么等、填充成功和查不到各自怎么收尾。

## 1. 框架这边：固定的流程

<!-- src: fs/namei.c:1889-1903 -->
```c
static struct dentry *__lookup_slow(const struct qstr *name,
				    struct dentry *dir,
				    unsigned int flags)
{
	struct dentry *dentry, *old;
	struct inode *inode = dir->d_inode;
	DECLARE_WAIT_QUEUE_HEAD_ONSTACK(wq);

	/* Don't go there if it's already dead */
	if (unlikely(IS_DEADDIR(inode)))
		return ERR_PTR(-ENOENT);
again:
	dentry = d_alloc_parallel(dir, name, &wq);
	if (IS_ERR(dentry))
		return dentry;
```
读法：
- `__lookup_slow` 是单一入口（固定流程第 1 步，对应 R1）；它不自己判断命中还是没命中，全部交给 `d_alloc_parallel`。
- `d_alloc_parallel(dir, name, &wq)` 一次调用做了「查找」加「没命中就建占位」两件事，返回值要么是已经存在的项，要么是新建的占位项。

<!-- src: fs/dcache.c:2611-2617 -->
```c
	new->d_flags |= DCACHE_PAR_LOOKUP;
	spin_lock(&parent->d_lock);
	new->d_parent = dget_dlock(parent);
	hlist_add_head(&new->d_sib, &parent->d_children);
	if (parent->d_flags & DCACHE_DISCONNECTED)
		new->d_flags |= DCACHE_DISCONNECTED;
	spin_unlock(&parent->d_lock);
```
读法：
- `DCACHE_PAR_LOOKUP` 这一位就是「正在填」的占位标记（固定流程第 3 步，对应 R2）；标记先打上，之后才轮到把它挂进父目录的子项链表。

<!-- src: fs/dcache.c:2701-2705 -->
```c
	rcu_read_unlock();
	new->d_wait = wq;
	hlist_bl_add_head(&new->d_u.d_in_lookup_hash, b);
	hlist_bl_unlock(b);
	return new;
```
读法：
- 确认没有别人抢先建过同样的占位项之后，`new->d_wait = wq` 记下等待队列，`hlist_bl_add_head` 把占位项挂进「正在查找」哈希表（固定流程第 3 步收尾），这之后别的并发请求按同一个名字查找时会在这张表里撞见它（对应 R3）。

<!-- src: fs/dcache.c:2675-2681 -->
```c
		rcu_read_unlock();
		/*
		 * somebody is likely to be still doing lookup for it;
		 * wait for them to finish
		 */
		spin_lock(&dentry->d_lock);
		d_wait_lookup(dentry);
```
读法：
- 这是另一个并发请求在「正在查找」哈希表里撞见了同一个占位项之后的处理：不新建自己的占位项，调 `d_wait_lookup(dentry)` 睡下去等已有的那个（固定流程第 5 步）。

<!-- src: fs/namei.c:1915-1923 -->
```c
	} else {
		old = inode->i_op->lookup(inode, dentry, flags);
		d_lookup_done(dentry);
		if (unlikely(old)) {
			dput(dentry);
			dentry = old;
		}
	}
	return dentry;
```
读法：
- `inode->i_op->lookup(inode, dentry, flags)` 就是框架调的填充函数，只有拿到新占位项（`d_in_lookup(dentry)` 为真）的这一支才会走到这里，对应固定流程第 4 步，扩展点是「填充函数」。
- `d_lookup_done(dentry)` 紧跟在填充函数之后，不管填充成功还是失败都会执行，这是固定流程第 6 步「发布」的入口（下面第 3 节会看它具体做了什么）。

## 2. 业务这边：一个实现者写了什么

<!-- src: fs/libfs.c:70-84 -->
```c
struct dentry *simple_lookup(struct inode *dir, struct dentry *dentry, unsigned int flags)
{
	if (dentry->d_name.len > NAME_MAX)
		return ERR_PTR(-ENAMETOOLONG);
	if (!dentry->d_op && !(dentry->d_flags & DCACHE_DONTCACHE)) {
		spin_lock(&dentry->d_lock);
		dentry->d_flags |= DCACHE_DONTCACHE;
		spin_unlock(&dentry->d_lock);
	}
	if (IS_ENABLED(CONFIG_UNICODE) && IS_CASEFOLDED(dir))
		return NULL;

	d_add(dentry, NULL);
	return NULL;
}
```
读法：
- 这是最简单的一种填充函数实现：`simple_lookup` 被很多简单文件系统当 `i_op->lookup` 用。它只做自己关心的事（名字长度、大小写折叠标记），不关心占位、等待、发布——这些都由第 1 节看到的框架代码管。
- 没找到对应的 inode 时，它调 `d_add(dentry, NULL)` 把这个 dentry 变成负目录项，这就是固定流程第 6 步里「填失败……记一条负结果」的具体写法（对应规格卡 R5）。
- 真找到了对应 inode 的实现（例如 ext4）调的是 `d_splice_alias(inode, dentry)` 而不是 `d_add`，把 dentry 和已有的 inode 接上；两种情形殊途同归，都在 `i_op->lookup` 返回之后紧跟 `d_lookup_done`。

## 3. 检查：写错了谁来拦

<!-- src: fs/dcache.c:1971-1974 -->
```c
static void __d_instantiate(struct dentry *dentry, struct inode *inode)
{
	unsigned add_flags = d_flags_for_inode(inode);
	WARN_ON(d_in_lookup(dentry));
```
读法：
- `__d_instantiate` 是把 inode 接上 dentry 的函数，`d_splice_alias` 最终会走到这里。`WARN_ON(d_in_lookup(dentry))` 挡住的是「实例化一个 dentry 时它还带着占位标记」——按固定流程，占位标记应该在调用填充函数之后就被 `d_lookup_done` 清掉（对应规格卡 R4），这里只在运行期用 `WARN_ON` 兜底，不是编译期检查。

<!-- src: fs/dcache.c:2718-2727 -->
```c
static wait_queue_head_t *__d_lookup_unhash(struct dentry *dentry)
{
	wait_queue_head_t *d_wait;
	struct hlist_bl_head *b;

	lockdep_assert_held(&dentry->d_lock);

	b = in_lookup_hash(dentry->d_parent, dentry->d_name.hash);
	hlist_bl_lock(b);
	dentry->d_flags &= ~DCACHE_PAR_LOOKUP;
```
读法：
- 这是 `d_lookup_done` 唤醒等待者之前要做的事：`lockdep_assert_held(&dentry->d_lock)` 要求调用者已经持有这个 dentry 的锁，lockdep 在运行期检查这一条，漏加锁会被它报出来。
- `dentry->d_flags &= ~DCACHE_PAR_LOOKUP` 正式清掉占位标记，这一行之后别的请求才会从「正在查找」哈希表里找不到它，是固定流程第 6 步「发布」真正发生的地方。

## 4. 对照规格卡

| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：单一入口 | `fs/namei.c:1889` 的 `__lookup_slow` |
| 固定流程第 3 步：建占位、标「正在填」 | `fs/dcache.c:2611` 的 `DCACHE_PAR_LOOKUP`；挂表见 `fs/dcache.c:2703` 的 `hlist_bl_add_head` |
| 扩展点：填充函数 | `fs/namei.c:1916` 的 `inode->i_op->lookup`；实现见 `fs/libfs.c:70` 的 `simple_lookup` |
| 固定流程第 5 步：同键的后来者等 | `fs/dcache.c:2661` 起按名字查「正在查找」哈希表命中后，在 `fs/dcache.c:2681` 调 `d_wait_lookup(dentry)` |
| 固定流程第 6 步（成功）：发布 | `fs/namei.c:1917` 的 `d_lookup_done`，清占位见 `fs/dcache.c:2727` 的 `DCACHE_PAR_LOOKUP` |
| 固定流程第 6 步（失败）：负结果 | `fs/libfs.c:82` 的 `d_add(dentry, NULL)` |
| R4：占位必须被清掉才能实例化 | `fs/dcache.c:1974` 的 `WARN_ON(d_in_lookup(dentry))` |

## 5. 再看一处

<!-- src: net/sunrpc/cache.c:347-356 -->
```c
int cache_check(struct cache_detail *detail,
		struct cache_head *h, struct cache_req *rqstp)
{
	int rv;

	rv = cache_check_rcu(detail, h, rqstp);
	if (rv)
		cache_put(h, detail);
	return rv;
}
```
这是 SUNRPC 通用缓存框架的 `cache_check`，和目录项缓存一样有「单一入口、按键查、没命中建占位、同键只填一次」这一套，但填充不是在这次调用里直接跑完：没命中时 `cache_upcall` 只是把请求发给用户态守护进程，占位项的 `CACHE_PENDING` 位挡住重复发起，`cache_check_rcu` 可能直接返回让调用方稍后重试，而不是像目录项缓存那样原地等到填完。占位和等待的写法不同，但「同一个键同时只有一次真正的填充」这条不变。
