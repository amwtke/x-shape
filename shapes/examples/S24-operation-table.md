# S24 操作定义表：源码走读

> 规格卡：[S24 操作定义表](../S24-operation-table.md)｜源码：Linux 7.0｜实例：DRM 的 ioctl 分发，实现者为 vgem 驱动
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

系统对外的每个操作在总表里占一行，写明处理函数、需要的权限、参数规格等。唯一的分发器按行做完检查再调用，处理函数里只剩业务。

- **生活里**：政务大厅的办事指南：每项业务一行，写明要带什么材料、去哪个窗口。
- **业务里**：接口清单：每个接口的路径、权限、是否幂等、限流级别集中声明，鉴权和校验不散落在各个接口里。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S28 声明式字段表](../S28-declarative-field-table.md)、[S23 规则表](../S23-rule-table.md)、[S05 例外表](../S05-quirk-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 DRM 的 ioctl 分发。引擎是 `drivers/gpu/drm/drm_ioctl.c` 里的 `drm_ioctl` 和 `drm_ioctl_kernel`：按命令号从表里取一行，检查设备状态和行里声明的权限，最后唯一一次调用处理函数。实现者是 `drivers/gpu/drm/vgem/vgem_drv.c`，一个只有两行表项的小驱动。读完能看到表行怎样声明函数和权限、分发器在调用前做了什么、表填错时谁发现。

## 1. 框架这边：固定的流程
<!-- src: drivers/gpu/drm/drm_ioctl.c:843-859 -->
```c
is_driver_ioctl = nr >= DRM_COMMAND_BASE && nr < DRM_COMMAND_END;

if (is_driver_ioctl) {
	/* driver ioctl */
	unsigned int index = nr - DRM_COMMAND_BASE;

	if (index >= dev->driver->num_ioctls)
		goto err_i1;
	index = array_index_nospec(index, dev->driver->num_ioctls);
	ioctl = &dev->driver->ioctls[index];
} else {
	/* core ioctl */
	if (nr >= DRM_CORE_IOCTL_COUNT)
		goto err_i1;
	nr = array_index_nospec(nr, DRM_CORE_IOCTL_COUNT);
	ioctl = &drm_ioctls[nr];
}
```
<!-- src: drivers/gpu/drm/drm_ioctl.c:874-881 -->
```c
/* Do not trust userspace, use our own definition */
func = ioctl->func;

if (unlikely(!func)) {
	drm_dbg_core(dev, "no function\n");
	retcode = -EINVAL;
	goto err_i1;
}
```
<!-- src: drivers/gpu/drm/drm_ioctl.c:898-901 -->
```c
if (ksize > in_size)
	memset(kdata + in_size, 0, ksize - in_size);

retcode = drm_ioctl_kernel(filp, func, kdata, ioctl->flags);
```
<!-- src: drivers/gpu/drm/drm_ioctl.c:797-804 -->
```c
if (drm_dev_is_unplugged(dev))
	return -ENODEV;

ret = drm_ioctl_permit(flags, file_priv);
if (unlikely(ret))
	return ret;

return func(dev, kdata, file_priv);
```
读法：
- 第一块是按操作码取行（固定流程第 1 步）：命令号落在驱动区段时用 `dev->driver->ioctls` 加 `num_ioctls`，否则用核心表 `drm_ioctls` 加 `DRM_CORE_IOCTL_COUNT`；越界直接 `goto err_i1`，下标用 `array_index_nospec` 夹住（D3）。
- 第二块里函数指针取自表（`ioctl->func`），注释写明「不信任用户态，用内核自己的定义」；行存在但 `func` 为空时返回 `-EINVAL`，不进入处理函数（D3、D4）。
- 第三块（`drm_ioctl` 里）`memset` 把缓冲区里用户没传的尾部清零，再把表里的 `ioctl->flags` 连同 `func` 交给 `drm_ioctl_kernel`；补零是分发器做的，不是处理函数（D5）。
- 第四块是 `drm_ioctl_kernel` 的函数体：先查设备是否已拔出（`drm_dev_is_unplugged`，固定流程第 2 步），再 `drm_ioctl_permit` 查权限（第 3 步），最后才 `return func(dev, kdata, file_priv)`，这是这条路径上调用处理函数的唯一一行（第 7 步，D4）。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/drm/drm_ioctl.h:151-157 -->
```c
#define DRM_IOCTL_DEF_DRV(ioctl, _func, _flags)				\
	[DRM_IOCTL_NR(DRM_IOCTL_##ioctl) - DRM_COMMAND_BASE] = {	\
		.cmd = DRM_IOCTL_##ioctl,				\
		.func = _func,						\
		.flags = _flags,					\
		.name = #ioctl						\
	}
```
<!-- src: drivers/gpu/drm/vgem/vgem_drv.c:86-89 -->
```c
static struct drm_ioctl_desc vgem_ioctls[] = {
	DRM_IOCTL_DEF_DRV(VGEM_FENCE_ATTACH, vgem_fence_attach_ioctl, DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(VGEM_FENCE_SIGNAL, vgem_fence_signal_ioctl, DRM_RENDER_ALLOW),
};
```
<!-- src: drivers/gpu/drm/vgem/vgem_drv.c:114-115 -->
```c
.ioctls				= vgem_ioctls,
.num_ioctls 			= ARRAY_SIZE(vgem_ioctls),
```
<!-- src: drivers/gpu/drm/vgem/vgem_fence.c:190-216 -->
```c
int vgem_fence_signal_ioctl(struct drm_device *dev,
			    void *data,
			    struct drm_file *file)
{
	struct vgem_file *vfile = file->driver_priv;
	struct drm_vgem_fence_signal *arg = data;
	struct dma_fence *fence;
	int ret = 0;

	if (arg->flags)
		return -EINVAL;

	mutex_lock(&vfile->fence_mutex);
	fence = idr_replace(&vfile->fence_idr, NULL, arg->fence);
	mutex_unlock(&vfile->fence_mutex);
	if (!fence)
		return -ENOENT;
	if (IS_ERR(fence))
		return PTR_ERR(fence);

	if (dma_fence_is_signaled(fence))
		ret = -ETIMEDOUT;

	dma_fence_signal(fence);
	dma_fence_put(fence);
	return ret;
}
```
<!-- src: drivers/gpu/drm/drm_ioctl.c:644-649 -->
```c
DRM_IOCTL_DEF(DRM_IOCTL_BLOCK, drm_noop, DRM_AUTH|DRM_MASTER|DRM_ROOT_ONLY),
DRM_IOCTL_DEF(DRM_IOCTL_UNBLOCK, drm_noop, DRM_AUTH|DRM_MASTER|DRM_ROOT_ONLY),
DRM_IOCTL_DEF(DRM_IOCTL_AUTH_MAGIC, drm_authmagic, DRM_MASTER),

DRM_IOCTL_DEF(DRM_IOCTL_SET_MASTER, drm_setmaster_ioctl, 0),
DRM_IOCTL_DEF(DRM_IOCTL_DROP_MASTER, drm_dropmaster_ioctl, 0),
```
读法：
- 第一块是填表用的宏 `DRM_IOCTL_DEF_DRV`：一行表项有四列，`.cmd`（操作码）、`.func`（处理函数）、`.flags`（权限）、`.name`（日志名）；下标写成 `[DRM_IOCTL_NR(...) - DRM_COMMAND_BASE]`，是指定下标初始化，表项的位置由操作码决定，与书写顺序无关。
- 第二块是 vgem 的整张表 `vgem_ioctls`，只有两行；每行三个参数，对应「操作码、处理函数、权限」。两行都只声明了 `DRM_RENDER_ALLOW`，没有 `DRM_AUTH`、`DRM_MASTER`。
- 第三块是把表交给引擎的两行：`.ioctls` 指向表，`.num_ioctls` 用 `ARRAY_SIZE` 算表长。第 1 节引擎里的 `index >= dev->driver->num_ioctls` 用的就是这个数。
- 第四块是处理函数 `vgem_fence_signal_ioctl` 的全部内容。签名是固定的 `(dev, data, file)`（D10）；`data` 已经是内核内存里的结构，函数体里没有 `copy_from_user`，没有权限判断，也没有检查设备是否已拔出，这些都在第 1 节的分发器里做完了（D1）。函数自己做的只有业务：查保留字段 `arg->flags`、从 `fence_idr` 取出并摘掉 fence、发信号、放引用。
- `if (arg->flags) return -EINVAL` 是处理函数在查保留字段为零。卡的 D5 要求这类检查由分发器按参数规格统一做；DRM 的表行没有「参数规格」这一列，所以这里落在处理函数里。这是 DRM 这张表比卡里的并集少的一列。
- 第五块是核心表 `drm_ioctls` 里相邻的几行，用的是同形的宏 `DRM_IOCTL_DEF`。权限列在这里各不相同：`DRM_IOCTL_AUTH_MAGIC` 声明 `DRM_MASTER`，`DRM_IOCTL_BLOCK` 同时声明三个标志，`DRM_IOCTL_SET_MASTER` 写 `0`。同一张表里，谁能调哪个操作只看这一列。

## 3. 检查：写错了谁来拦
<!-- src: drivers/gpu/drm/drm_ioctl.c:599-621 -->
```c
static int drm_ioctl_permit(u32 flags, struct drm_file *file_priv)
{
	/* ROOT_ONLY is only for CAP_SYS_ADMIN */
	if (unlikely((flags & DRM_ROOT_ONLY) && !capable(CAP_SYS_ADMIN)))
		return -EACCES;

	/* AUTH is only for authenticated or render client */
	if (unlikely((flags & DRM_AUTH) && !drm_is_render_client(file_priv) &&
		     !file_priv->authenticated))
		return -EACCES;

	/* MASTER is only for master or control clients */
	if (unlikely((flags & DRM_MASTER) &&
		     !drm_is_current_master(file_priv)))
		return -EACCES;

	/* Render clients must be explicitly allowed */
	if (unlikely(!(flags & DRM_RENDER_ALLOW) &&
		     drm_is_render_client(file_priv)))
		return -EACCES;

	return 0;
}
```
读法：
- `drm_ioctl_permit` 把表里 `flags` 声明的权限（`DRM_ROOT_ONLY`、`DRM_AUTH`、`DRM_MASTER`）在调用处理函数之前统一检查，不满足返回 `-EACCES`；处理函数拿不到没通过检查的调用（D1）。
- 最后一条检查说明缺省是拒绝：表项没写 `DRM_RENDER_ALLOW` 时，渲染节点的客户端一律被拒。
- 表项漏填 `func` 在运行期由第 1 节的 `if (unlikely(!func))` 发现，下标越界由 `goto err_i1` 发现；这里没有编译期断言表长，表填错只在被调用时暴露。
- 「处理函数里不许再自己检查权限」没有任何机制挡着，这一条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：按操作码取行 | `drivers/gpu/drm/drm_ioctl.c:843-859` 的 `array_index_nospec` 与 `ioctls` |
| 固定流程 2：系统状态 | `drivers/gpu/drm/drm_ioctl.c:797-798` 的 `drm_dev_is_unplugged` |
| 固定流程 3：权限 | `drivers/gpu/drm/drm_ioctl.c:599` 的 `drm_ioctl_permit` |
| 固定流程 5：补零 | `drivers/gpu/drm/drm_ioctl.c:898-899` 的 `memset` |
| 固定流程 7：唯一调用点 | `drivers/gpu/drm/drm_ioctl.c:804` 的 `func` |
| D3 未知操作码走统一错误 | `drivers/gpu/drm/drm_ioctl.c:877-881` 的 `-EINVAL` |
| D4 函数取自内核表 | `drivers/gpu/drm/drm_ioctl.c:874-875`，只靠约定 |
| D1 处理函数不重复检查权限 | 结构上由 `drm_ioctl_permit` 先行，禁止重复检查只靠约定 |
| 扩展点：操作码、处理函数、权限、名字 | `include/drm/drm_ioctl.h:151-157` 的 `DRM_IOCTL_DEF_DRV`；`drivers/gpu/drm/vgem/vgem_drv.c:87` 的 `vgem_fence_attach_ioctl` 一行 |
| D10 处理函数签名固定 | `drivers/gpu/drm/vgem/vgem_fence.c:190` 的 `vgem_fence_signal_ioctl` |
| D5 保留字段为零 | DRM 表行没有参数规格列，落在处理函数里：`drivers/gpu/drm/vgem/vgem_fence.c:199` 的 `arg->flags` |
| D2 表长断言与启动自检 | DRM 没有；见第 5 节 `io_uring/opdef.c:881-882` 的 `BUILD_BUG_ON` |
| D7 占位行 | 第 5 节 `io_uring/opdef.c:886` 的 `io_eopnotsupp_prep` |

## 5. 再看一处：表长断言与启动自检
第 3 节说 DRM 的表填错只在被调用时暴露。卡的 D2 要求「漏填或多填在编译或启动时暴露」，这一条在 io_uring 的操作表上能看到。
<!-- src: io_uring/opdef.c:877-890 -->
```c
void __init io_uring_optable_init(void)
{
	int i;

	BUILD_BUG_ON(ARRAY_SIZE(io_cold_defs) != IORING_OP_LAST);
	BUILD_BUG_ON(ARRAY_SIZE(io_issue_defs) != IORING_OP_LAST);

	for (i = 0; i < ARRAY_SIZE(io_issue_defs); i++) {
		BUG_ON(!io_issue_defs[i].prep);
		if (io_issue_defs[i].prep != io_eopnotsupp_prep)
			BUG_ON(!io_issue_defs[i].issue);
		WARN_ON_ONCE(!io_cold_defs[i].name);
	}
}
```
<!-- src: io_uring/io_uring.c:1735-1739 -->
```c
if (unlikely(opcode >= IORING_OP_LAST)) {
	req->opcode = 0;
	return io_init_fail_req(req, -EINVAL);
}
opcode = array_index_nospec(opcode, IORING_OP_LAST);
```
读法：
- `io_uring_optable_init` 开头两条 `BUILD_BUG_ON`：两张表 `io_cold_defs`、`io_issue_defs` 的长度必须等于枚举末尾 `IORING_OP_LAST`，多一行或少一行都编译不过（D2）。
- 后面的循环在启动时逐行检查：每行必须有 `prep`；`prep` 不是占位函数 `io_eopnotsupp_prep` 的行必须有 `issue`；违反就 `BUG_ON`。漏填扩展点在启动时暴露，不用等到有人调用这个操作。
- 占位行的写法也在这里看得出来：不支持的操作保留一行，`prep` 填 `io_eopnotsupp_prep`，下标保持连续（D7）。
- 第二块是 io_uring 的分发入口：`opcode >= IORING_OP_LAST` 统一返回 `-EINVAL`，再用 `array_index_nospec` 夹住下标，与第 1 节 DRM 的写法相同（D3）。
- 与 DRM 的差别：DRM 的驱动表长度由驱动自己用 `ARRAY_SIZE` 报给引擎，没有可对照的枚举末尾，所以没有这两条编译期断言。
