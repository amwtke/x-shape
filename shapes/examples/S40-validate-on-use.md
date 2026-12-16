# S40 用时校验：源码走读

> 规格卡：[S40 用时校验](../S40-validate-on-use.md)｜源码：Linux 7.0｜实例：NFS 的目录项缓存，目录上一个只增的变更号，目录项上盖着填充时的号，路径查找用之前比一次
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

缓存项里存一个版本号（或期限）；源头每次变化只把自己的版本号加一，不去找任何缓存；用的人用之前比一下，对不上就丢掉重取。

- **生活里**：地图的离线包：打开时比一下版本号，服务器上的更新了就重新下。
- **业务里**：浏览器带着 ETag 问「变了没有」，没变就回 304；配置带版本号，客户端发现自己手上的号旧了就重新拉。
- **属于**：[X17 缓存与失效](../X17-cache-and-invalidation.md)，留一份下次直接用；源头变了，这一份按规矩作废。同一个构形下的其它变体：[S38 未命中填充](../S38-fill-on-miss.md)、[S39 改时通知失效](../S39-invalidate-on-change.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 NFS 客户端缓存目录项的做法。每个目录有一个只会加的变更号 `cache_change_attribute`；每个缓存的目录项（dentry）在填充时把当时的号盖在 `d_time` 上；以后路径查找用到这个目录项之前，先比一下两个号，对不上就丢掉重新向服务器查。目录变了，改的一方只把号加二，不去找下面的目录项。读完能看到 VFS 的统一入口、NFS 填的几个函数，以及哪几条是代码拦的、哪几条只靠约定。

## 1. 框架这边：固定的流程
<!-- src: fs/namei.c:1026-1032 -->
```c
static inline int d_revalidate(struct inode *dir, const struct qstr *name,
			       struct dentry *dentry, unsigned int flags)
{
	if (unlikely(dentry->d_flags & DCACHE_OP_REVALIDATE))
		return dentry->d_op->d_revalidate(dir, name, dentry, flags);
	else
		return 1;
```
<!-- src: fs/namei.c:1879-1884 -->
```c
if (unlikely(status <= 0)) {
	if (!status)
		d_invalidate(dentry);
	dput(dentry);
	return ERR_PTR(status);
}
```
读法：
- `d_revalidate`（`fs/namei.c:1026`）是用缓存之前的统一入口，对应固定流程第 3 步。文件系统没有登记校验函数就直接返回 1，等于「一直有效」（R3：路径查找只经过这一个入口）。
- 校验函数返回正数，目录项照常使用，这是固定流程第 4 步。
- 返回 0 时，`d_invalidate(dentry)` 把这一项从缓存里丢掉，然后 `dput` 放手，把 `status` 交给上层，上层据此重新查找，这是固定流程第 5 步。只丢当前这一项，不碰别的目录项（R4）。
- 返回负数（例如 `-ECHILD`，表示比较需要睡眠，请退回慢路径再来一遍）不丢目录项，直接把错误往上交（R7）。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/nfs/dir.c:1394-1397 -->
```c
void nfs_force_lookup_revalidate(struct inode *dir)
{
	NFS_I(dir)->cache_change_attribute += 2;
}
```
<!-- src: include/linux/nfs_fs.h:430-433 -->
```c
static inline unsigned long nfs_save_change_attribute(struct inode *dir)
{
	return NFS_I(dir)->cache_change_attribute;
}
```
<!-- src: fs/nfs/dir.c:1738-1739 -->
```c
dir_verifier = nfs_save_change_attribute(dir);
ret = NFS_PROTO(dir)->lookup(dir, dentry, name, fhandle, fattr);
```
<!-- src: fs/nfs/dir.c:1436-1447 -->
```c
static void nfs_set_verifier_locked(struct dentry *dentry, unsigned long verf)
{
	struct inode *inode = d_inode(dentry);
	struct inode *dir = d_inode_rcu(dentry->d_parent);

	if (!dir || !nfs_verify_change_attribute(dir, verf))
		return;
	if (NFS_PROTO(dir)->have_delegation(dir, FMODE_READ, 0) ||
	    (inode && NFS_PROTO(inode)->have_delegation(inode, FMODE_READ, 0)))
		nfs_set_verifier_delegated(&verf);
	dentry->d_time = verf;
}
```
<!-- src: fs/nfs/dir.c:1550-1570 -->
```c
static int nfs_check_verifier(struct inode *dir, struct dentry *dentry,
			      int rcu_walk)
{
	if (IS_ROOT(dentry))
		return 1;
	if (NFS_SERVER(dir)->flags & NFS_MOUNT_LOOKUP_CACHE_NONE)
		return 0;
	if (!nfs_dentry_verify_change(dir, dentry))
		return 0;

	/* Revalidate nfsi->cache_change_attribute before we declare a match */
	if (nfs_mapping_need_revalidate_inode(dir)) {
		if (rcu_walk)
			return 0;
		if (__nfs_revalidate_inode(NFS_SERVER(dir), dir) < 0)
			return 0;
	}
	if (!nfs_dentry_verify_change(dir, dentry))
		return 0;
	return 1;
}
```
<!-- src: fs/nfs/dir.c:1980-1982 -->
```c
const struct dentry_operations nfs_dentry_operations = {
	.d_revalidate	= nfs_lookup_revalidate,
	.d_weak_revalidate	= nfs_weak_revalidate,
```
读法：
- `nfs_force_lookup_revalidate` 是源头一侧，对应固定流程第 1 步：只有一行 `+= 2`，不遍历目录下的目录项（R1）。加二而不是加一，是因为最低位被留作别的标记，这是 NFS 自己的约定。
- `nfs_save_change_attribute` 是「版本来源」扩展点：读出目录当前的号。
- 填充时（`fs/nfs/dir.c:1738-1739`），`dir_verifier` 在 `lookup` 之前取，先取号、后读数据，对应固定流程第 2 步和 R2。这样查询期间目录变了，目录项上盖的是旧号，下一次比较就会对不上。
- `nfs_set_verifier_locked` 是盖章：把号写进 `d_time`。它先用 `nfs_verify_change_attribute` 看一眼这个号现在还是不是目录的当前号，不是就不盖（再补一道，避免把过时的号盖上去）。
- `nfs_check_verifier` 是比较，对应固定流程第 3 步：先比一次 `nfs_dentry_verify_change`；目录自己的属性也过期时，先刷新目录属性，再比第二次。`rcu_walk` 为真时不能睡眠，所以直接返回 0，交给上层退回慢路径（R7）。
- `nfs_dentry_operations` 把 `nfs_lookup_revalidate` 登记为 `d_revalidate`，这就是「校验回调」扩展点；它里面再调 `nfs_check_verifier`。

## 3. 检查：写错了谁来拦
<!-- src: fs/dcache.c:1904-1905 -->
```c
if (op->d_revalidate)
	flags |= DCACHE_OP_REVALIDATE;
```
读法：
- 有没有校验函数由登记的函数表决定：`d_op_flags` 看到 `op->d_revalidate` 非空，就给目录项打上 `DCACHE_OP_REVALIDATE`，`d_revalidate` 入口看这个标志决定调不调（R3 的前一半，由代码保证）。
- 返回值约定由 `fs/namei.c:1879` 的 `status <= 0` 分支承担：0 丢弃，负数上交，正数使用。写错返回值不会有告警，会直接丢掉或错用目录项（R4，靠返回值约定）。
- `nfs_set_verifier_locked` 里的 `nfs_verify_change_attribute` 是代码里的一道检查：盖章时目录号已经变了就不盖（R2 的后一半，由代码保证；先取号的次序本身是调用者写的，只靠约定）。
- R1「改源头只加号、不找缓存」没有类型或宏拦住，只靠约定；`nfs_force_lookup_revalidate` 的函数体一行，是写法上的保证，不是检查。
- R3 的后一半「用缓存必须走入口」也只靠约定：别的代码仍然可以直接读 `d_inode` 之类，没有机器拦。
- R5「号只增不减」靠 `+= 2` 的写法，没有另外的检查。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：源头只加号 | `fs/nfs/dir.c:1394` 的 `nfs_force_lookup_revalidate` |
| 固定流程第 2 步：填充时记号，先记后读 | `fs/nfs/dir.c:1738-1739` 的 `dir_verifier` 与 `lookup`；`:1436` 的 `nfs_set_verifier_locked` |
| 固定流程第 3 步：统一入口比较 | `fs/namei.c:1026` 的 `d_revalidate`；`fs/nfs/dir.c:1550` 的 `nfs_check_verifier` |
| 固定流程第 4 步：一致就用 | `fs/nfs/dir.c:1550` 的 `nfs_check_verifier` 比较都通过后的返回值 1（`fs/nfs/dir.c:1568` 的 `nfs_dentry_verify_change` 之后） |
| 固定流程第 5 步：不一致丢掉重取 | `fs/namei.c:1881` 的 `d_invalidate` |
| 扩展点：版本来源 | `include/linux/nfs_fs.h:430` 的 `nfs_save_change_attribute` |
| 扩展点：校验回调 | `fs/nfs/dir.c:1981` 的 `d_revalidate` 登记项 |
| R2 先记号后读数据 | `fs/nfs/dir.c:1738` 的 `dir_verifier` 在 `:1739` 的 `lookup` 之前；`:1441` 的 `nfs_verify_change_attribute` 守门 |
| R3 统一入口 | `fs/dcache.c:1904` 的 `d_op_flags` 与 `fs/namei.c:1029` 的 `DCACHE_OP_REVALIDATE` |
| R7 比较不能卡住调用方 | `fs/nfs/dir.c:1562` 的 `rcu_walk` 直接返回 0 |

## 5. 再看一处
<!-- src: include/net/dst.h:488-494 -->
```c
static inline struct dst_entry *dst_check(struct dst_entry *dst, u32 cookie)
{
	if (READ_ONCE(dst->obsolete))
		dst = INDIRECT_CALL_INET(dst->ops->check, ip6_dst_check,
					 ipv4_dst_check, dst, cookie);
	return dst;
}
```
<!-- src: net/ipv4/route.c:1221-1224 -->
```c
if (READ_ONCE(dst->obsolete) != DST_OBSOLETE_FORCE_CHK ||
    rt_is_expired(rt))
	return NULL;
return dst;
```
这是网络路由缓存，同样是用前比一次、对不上就丢。入口是 `dst_check`，每种路由缓存自己的比较函数在 `dst->ops->check`；IPv4 的 `ipv4_dst_check`（`net/ipv4/route.c:1208`）里，`rt_is_expired` 比的是路由缓存项上盖的 `rt_genid` 和网络命名空间里当前的号，对不上返回 `NULL`，调用方据此重新选路。源头一侧 `rt_cache_flush` 只加一（`net/ipv4/route.c:409`），和 NFS 一样不去找缓存项。

和 NFS 不同的地方有两处：号是整个网络命名空间一个，一次改动让全部路由缓存作废，范围比「一个目录」大得多；盖章也不是先取号后读数据，而是查完路由表才在 `rt_dst_alloc` 里盖上当时的 `rt_genid`（`net/ipv4/route.c:1655`），这一点见规格卡第 8 节。
