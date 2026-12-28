# S15 两段式生命周期：源码走读

> 规格卡：[S15 两段式生命周期](../S15-two-phase-lifecycle.md)｜源码：Linux 7.0｜实例：文件描述符的「预留、发布」宏 `FD_PREPARE` 与 `FD_ADD`
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

对象先在暗处完全建好，最后一步才对外可见；下线时先摘掉入口，等所有正在用它的人用完，再真正释放。

- **生活里**：新店装修完才开门；闭店先挂「停止营业」，等店里的顾客走完再锁门。
- **业务里**：商品信息录全了才上架，下架后等在途订单结束再删除；服务就绪后才注册到注册中心。
- **属于**：[X10 发布与下线](../X10-publish-and-retire.md)，建好了才露面；下线先摘牌、等用完、再拆。同一个构形下的其它变体：[S16 关闸排空](../S16-gate-and-drain.md)、[S55 协作式停止](../S55-cooperative-stop.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 `include/linux/file.h` 里 7.0 新增的 `FD_PREPARE`、`fd_publish`、`FD_ADD`。引擎先预留文件描述符编号并造出 `struct file`，发布之前的任何失败都由析构函数收尾，发布（`fd_install`）是最后一步，之后所有权交出。实现者有两个：`fs/open.c` 的 `FD_ADD` 一行用法，和 `net/kcm/kcmsock.c` 里在预留与发布之间还有一步可失败操作的用法。

## 1. 框架这边：固定的流程
<!-- src: include/linux/file.h:195-204 -->
```c
#define __FD_PREPARE_INIT(_fd_flags, _file_owned)                 \
	({                                                        \
		struct fd_prepare fdf = {                         \
			.__fd = get_unused_fd_flags((_fd_flags)), \
		};                                                \
		if (likely(fdf.__fd >= 0))                        \
			fdf.__file = (_file_owned);               \
		fdf.err = ACQUIRE_ERR(fd_prepare, &fdf);          \
		fdf;                                              \
	})
```
<!-- src: include/linux/file.h:162-168 -->
```c
static inline void class_fd_prepare_destructor(const struct fd_prepare *fdf)
{
	if (unlikely(fdf->__fd >= 0))
		put_unused_fd(fdf->__fd);
	if (unlikely(!IS_ERR_OR_NULL(fdf->__file)))
		fput(fdf->__file);
}
```
<!-- src: include/linux/file.h:224-233 -->
```c
#define fd_publish(_fdf)                                       \
	({                                                     \
		struct fd_prepare *fdp = &(_fdf);              \
		VFS_WARN_ON_ONCE(fdp->err);                    \
		VFS_WARN_ON_ONCE(fdp->__fd < 0);               \
		VFS_WARN_ON_ONCE(IS_ERR_OR_NULL(fdp->__file)); \
		fd_install(fdp->__fd, fdp->__file);            \
		retain_and_null_ptr(fdp->__file);              \
		take_fd(fdp->__fd);                            \
	})
```
读法：
- `get_unused_fd_flags` 先预留编号，`fdf.__file = (_file_owned)` 再造对象；这是创建的第一段，此时外界还看不到这个描述符（骨架的「预留」步骤）。
- `class_fd_prepare_destructor` 是发布前失败的统一收尾：编号还有效就 `put_unused_fd`，文件还有效就 `fput`（R2：发布前失败直接放回，不让半成品留下）。
- `fd_publish` 里 `fd_install` 之后紧跟 `retain_and_null_ptr(fdp->__file)` 与 `take_fd(fdp->__fd)`，把文件指针清空、把编号标成已交出，于是析构函数此后什么也不做（R1：发布是最后一个动作，发布后没有可失败步骤）。
- `VFS_WARN_ON_ONCE(fdp->err)` 等三行在发布入口检查前一段确实成功了。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/open.c:1365-1366 -->
```c
CLASS(filename, name)(filename);
return FD_ADD(how->flags, do_file_open(dfd, name, &op));
```
<!-- src: net/kcm/kcmsock.c:1581-1589 -->
```c
FD_PREPARE(fdf, 0, kcm_clone(sock));
if (fdf.err)
	return fdf.err;

info.fd = fd_prepare_fd(fdf);
if (copy_to_user((void __user *)arg, &info, sizeof(info)))
	return -EFAULT;

fd_publish(fdf);
```
读法：
- `fs/open.c` 的实现者只写 `do_file_open(dfd, name, &op)` 这一个表达式，对应扩展点「造出 `struct file` 的那个表达式」；预留、失败放回、发布、交出所有权全在 `FD_ADD` 里。
- `kcm` 的实现者把表达式换成 `kcm_clone(sock)`，并用 `fdf.err` 判断预留与创建是否成功，失败就直接 `return fdf.err`，不需要自己释放任何东西。
- `copy_to_user` 是发布前仅有的可失败步骤，失败时 `return -EFAULT`，析构函数此时仍会 `put_unused_fd` 并 `fput`，所以这条路径也不会泄漏。
- `fd_publish(fdf)` 排在最后，之后只剩 `err = 0`，没有可失败的语句（R1）。

## 3. 检查：写错了谁来拦
<!-- src: fs/file.c:677-680 -->
```c
 * This consumes the "file" refcount, so callers should treat it
 * as if they had called fput(file).
 */
void fd_install(unsigned int fd, struct file *file)
```
<!-- src: fs/file.c:696-698 -->
```c
fdt = rcu_dereference_sched(files->fdt);
VFS_BUG_ON(rcu_access_pointer(fdt->fd[fd]) != NULL);
rcu_assign_pointer(fdt->fd[fd], file);
```
<!-- src: net/core/dev.c:11340-11340 -->
```c
BUG_ON(dev->reg_state != NETREG_UNINITIALIZED);
```
读法：
- `fd_install` 的注释说它消耗 `file` 的引用，函数返回类型是 `void`：发布没有返回值，调用者没法在发布之后再「处理失败」，这是用类型把 R1 固定下来。
- `VFS_BUG_ON(rcu_access_pointer(fdt->fd[fd]) != NULL)` 要求目标扩展点原本为空，防止同一个编号被发布两次（R6：每个对象只发布一次）。
- `fd_publish` 里的三个 `VFS_WARN_ON_ONCE`（见第 1 节）检查发布时前一段已经成功，挡住「预留失败却继续发布」。
- 网络设备的同构检查在 `net/core/dev.c:11340`：`register_netdevice` 要求 `dev->reg_state` 仍是 `NETREG_UNINITIALIZED`，否则 `BUG_ON`。
- 「发布前失败不能直接释放，要走析构」这一条在这套宏里由 `class_fd_prepare_destructor` 自动执行；宏之外手写的两段式代码是否遵守，只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：预留并创建 | `include/linux/file.h:195-204` 的 `__FD_PREPARE_INIT` |
| 固定流程：发布，并交出所有权 | `include/linux/file.h:224-233` 的 `fd_publish` |
| 固定流程：发布前失败的收尾 | `include/linux/file.h:162-168` 的 `class_fd_prepare_destructor` |
| 扩展点：造对象的表达式 | `fs/open.c:1366` 的 `do_file_open`；`net/kcm/kcmsock.c:1581` 的 `kcm_clone` |
| R1 发布最后，之后不可失败 | `fs/file.c:680` 的 `fd_install` 返回 `void` |
| R2 发布前失败直接放回 | `include/linux/file.h:164-167` 的 `put_unused_fd` 与 `fput` |
| R6 只发布一次 | `fs/file.c:697` 的 `VFS_BUG_ON`；`net/core/dev.c:11340` 的 `BUG_ON` |
| R2 发布前失败只能 put，不得直接释放 | `drivers/base/core.c:3567-3570` 的 `device_add` 注释：成功才 `device_del()`，失败只用 `put_device()` |
| R3 release 不得为空 | `drivers/base/core.c:2561-2569` 的 `device_release` 四选一分支，一个都没有就 `WARN` |
| R5 先撤销发布，再拆除 | `net/core/dev.c:12407` 置 `NETREG_UNREGISTERING`；`net/core/dev.c:12451` 才调 `ndo_uninit` |
| R4、R7、R8 | 这个例子没有覆盖；对应的查找引用计数、析构顺序、动态分配见规格卡里 `include/linux/refcount.h` 与 `include/rdma/uverbs_types.h` 的实例 |

## 5. 再看一处
<!-- src: drivers/misc/ntsync.c:722-730 -->
```c
static int ntsync_obj_get_fd(struct ntsync_obj *obj)
{
	FD_PREPARE(fdf, O_CLOEXEC,
		   anon_inode_getfile("ntsync", &ntsync_obj_fops, obj, O_RDWR));
	if (fdf.err)
		return fdf.err;
	obj->file = fd_prepare_file(fdf);
	return fd_publish(fdf);
}
```
这是 `drivers/misc/ntsync.c` 的 `ntsync_obj_get_fd`，同样用 `FD_PREPARE` 再 `fd_publish`。和 `kcm` 相同的是先判 `fdf.err`、最后才发布；不同的是中间没有别的可失败步骤，只用 `fd_prepare_file` 取出文件记到 `obj->file`。

## 6. 再看一处：设备对象的四个动作
<!-- src: drivers/base/core.c:3556-3570 -->
```c
* Do not call this routine or device_register() more than once for
* any device structure.  The driver model core is not designed to work
* with devices that get unregistered and then spring back to life.
* (Among other things, it's very hard to guarantee that all references
* to the previous incarnation of @dev have been dropped.)  Allocate
* and register a fresh new struct device instead.
*
* NOTE: _Never_ directly free @dev after calling this function, even
* if it returned an error! Always use put_device() to give up your
* reference instead.
*
* Rule of thumb is: if device_add() succeeds, you should call
* device_del() when you want to get rid of it. If device_add() has
* *not* succeeded, use *only* put_device() to drop the reference
* count.
```
<!-- src: drivers/base/core.c:2561-2569 -->
```c
if (dev->release)
	dev->release(dev);
else if (dev->type && dev->type->release)
	dev->type->release(dev);
else if (dev->class && dev->class->dev_release)
	dev->class->dev_release(dev);
else
	WARN(1, KERN_ERR "Device '%s' does not have a release() function, it is broken and must be fixed. See Documentation/core-api/kobject.rst.\n",
		dev_name(dev));
```
这是 `fd` 之外另一种「两段式生命周期」：`device_add` 之上的注释（R2）写明一旦调用过 `device_add`，不管成功与否都不能直接释放 `@dev`，只能 `put_device()`；只有 `device_add()` 成功之后才轮到 `device_del()` 走撤销发布的那条路，失败则只走引用计数。`device_release` 里四个分支挑一个真正的 release 回调去调用，一个都没挂时 `WARN`（R3：release 不得为空），和 `fd` 这边靠 `VFS_WARN_ON_ONCE` 不同，这里走的是设备自己的 `release` 回调，而不是统一的析构函数。

## 7. 再看一处：先撤销发布，再拆除
<!-- src: net/core/dev.c:12403-12409 -->
```c
list_for_each_entry(dev, head, unreg_list) {
	/* And unlink it from device chain. */
	unlist_netdevice(dev);
	netdev_lock(dev);
	WRITE_ONCE(dev->reg_state, NETREG_UNREGISTERING);
	netdev_unlock(dev);
}
```
<!-- src: net/core/dev.c:12449-12452 -->
```c
call_netdevice_notifiers(NETDEV_PRE_UNINIT, dev);

if (dev->netdev_ops->ndo_uninit)
	dev->netdev_ops->ndo_uninit(dev);
```
这是 R5 的网络设备实例：`unregister_netdevice_many_notify` 先把 `dev->reg_state` 置成 `NETREG_UNREGISTERING` 并从设备链上摘下（撤销发布），之后才调 `dev->netdev_ops->ndo_uninit(dev)` 拆除扩展点（R5：先撤销发布，再拆除，不能反过来）。两段之间夹着 `flush_all_backlogs`、`synchronize_net` 等排空动作，这里没有摘录。
