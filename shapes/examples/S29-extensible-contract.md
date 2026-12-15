# S29 可扩展接口契约：源码走读

> 规格卡：[S29 可扩展接口契约](../S29-extensible-contract.md)｜源码：Linux 7.0｜实例：`openat2` 与 `clone3` 的结构体入口（`copy_struct_from_user`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

接口的数据结构只在末尾加字段，不改不删；新老两边通过长度或版本号知道对方认识到哪儿，多出来的部分要么是零，要么明确拒绝。

- **生活里**：新版证件多了一项信息，老的读卡器照样能读出姓名和号码。
- **业务里**：App 多版本并存时的接口兼容；对外开放 API 的版本演进；消息体加字段不影响老消费者。
- **属于**：[X04 对接](../X04-integration.md)，各家不一样，先抹平再处理。同一个构形下的其它变体：[S07 中立中间表示](../S07-neutral-ir.md)、[S06 能力协商与回退](../S06-capability-negotiation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是系统调用层：用户态传一个带大小的结构体，内核用同一个助手函数处理新旧版本不一致的情况。助手函数是引擎，`openat2` 和 `clone3` 各自的版本大小常量、标志掩码是扩展点，编译期断言和运行期的拒绝返回值是强制点。读完能看到「老调用方补零、新调用方验零、未知标志拒绝」这几个动作各落在哪几行。

## 1. 框架这边：固定的流程
<!-- src: include/linux/uaccess.h:394-417 -->
```c
static __always_inline __must_check int
copy_struct_from_user(void *dst, size_t ksize, const void __user *src,
		      size_t usize)
{
	size_t size = min(ksize, usize);
	size_t rest = max(ksize, usize) - size;

	/* Double check if ksize is larger than a known object size. */
	if (WARN_ON_ONCE(ksize > __builtin_object_size(dst, 1)))
		return -E2BIG;

	/* Deal with trailing bytes. */
	if (usize < ksize) {
		memset(dst + size, 0, rest);
	} else if (usize > ksize) {
		int ret = check_zeroed_user(src + size, rest);
		if (ret <= 0)
			return ret ?: -E2BIG;
	}
	/* Copy the interoperable parts of the struct. */
	if (copy_from_user(dst, src, size))
		return -EFAULT;
	return 0;
}
```
读法：
- `size_t size = min(ksize, usize)`：两边只共同拥有较短的那一段，只拷这一段（`include/linux/uaccess.h:413-414` 的 `copy_from_user`），对应固定流程第 2 步。
- `if (usize < ksize)` 分支里的 `memset(dst + size, 0, rest)`：老调用方传来的结构比内核已知的小，缺的新字段补零。R4 要求零值等于旧行为，这里只保证补零，不保证零的含义。
- `else if (usize > ksize)` 分支里的 `check_zeroed_user`：新调用方遇到老内核，多出的尾部必须全零。
- `return ret ?: -E2BIG`：尾部有非零字节就返回 `-E2BIG`，不静默丢弃；`ret < 0` 时原样返回错误。
- 这个函数没有检查下限和上限，也不碰标志位；那些由调用它的入口先做（见第 3 节）。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/uapi/linux/sched.h:107-109 -->
```c
#define CLONE_ARGS_SIZE_VER0 64 /* sizeof first published struct */
#define CLONE_ARGS_SIZE_VER1 80 /* sizeof second published struct */
#define CLONE_ARGS_SIZE_VER2 88 /* sizeof third published struct */
```
<!-- src: kernel/fork.c:2806-2812 -->
```c
BUILD_BUG_ON(offsetofend(struct clone_args, tls) !=
	     CLONE_ARGS_SIZE_VER0);
BUILD_BUG_ON(offsetofend(struct clone_args, set_tid_size) !=
	     CLONE_ARGS_SIZE_VER1);
BUILD_BUG_ON(offsetofend(struct clone_args, cgroup) !=
	     CLONE_ARGS_SIZE_VER2);
BUILD_BUG_ON(sizeof(struct clone_args) != CLONE_ARGS_SIZE_VER2);
```
<!-- src: include/linux/fcntl.h:15-22 -->
```c
/* List of all valid flags for the how->resolve argument: */
#define VALID_RESOLVE_FLAGS \
	(RESOLVE_NO_XDEV | RESOLVE_NO_MAGICLINKS | RESOLVE_NO_SYMLINKS | \
	 RESOLVE_BENEATH | RESOLVE_IN_ROOT | RESOLVE_CACHED)

/* List of all open_how "versions". */
#define OPEN_HOW_SIZE_VER0	24 /* sizeof first published struct */
#define OPEN_HOW_SIZE_LATEST	OPEN_HOW_SIZE_VER0
```
读法：
- `CLONE_ARGS_SIZE_VER0`、`VER1`、`VER2`：`clone3` 的三个版本大小常量，对应卡里的扩展点「版本大小常量」，每增加一版追加一个。
- `offsetofend(struct clone_args, tls)` 等三行：每个常量被钉在某个字段的结束位置上，也就是新版本只是在旧版本之后追加字段（R3）。
- 最后一行 `sizeof(struct clone_args) != CLONE_ARGS_SIZE_VER2`：当前大小必须等于最后一个版本常量。
- `VALID_RESOLVE_FLAGS` 是 `openat2` 的「有效标志掩码」扩展点，本版认识的位全部列在这里。
- `OPEN_HOW_SIZE_VER0` 与 `OPEN_HOW_SIZE_LATEST`：`openat2` 目前只有一版，所以两者相等；以后加版本时，`LATEST` 要改指向新常量。

## 3. 检查：写错了谁来拦
<!-- src: fs/open.c:1397-1407 -->
```c
BUILD_BUG_ON(sizeof(struct open_how) < OPEN_HOW_SIZE_VER0);
BUILD_BUG_ON(sizeof(struct open_how) != OPEN_HOW_SIZE_LATEST);

if (unlikely(usize < OPEN_HOW_SIZE_VER0))
	return -EINVAL;
if (unlikely(usize > PAGE_SIZE))
	return -E2BIG;

err = copy_struct_from_user(&tmp, sizeof(tmp), how, usize);
if (err)
	return err;
```
<!-- src: fs/open.c:1196-1204 -->
```c
/*
 * Older syscalls implicitly clear all of the invalid flags or argument
 * values before calling build_open_flags(), but openat2(2) checks all
 * of its arguments.
 */
if (flags & ~VALID_OPEN_FLAGS)
	return -EINVAL;
if (how->resolve & ~VALID_RESOLVE_FLAGS)
	return -EINVAL;
```
读法：
- 前两行 `BUILD_BUG_ON`：结构体被改小或改大而没有同步更新 `OPEN_HOW_SIZE_LATEST`，编译就失败。这挡住的是 R3 里「改了结构体却忘了登记版本」。
- `usize < OPEN_HOW_SIZE_VER0` 返回 `-EINVAL`，`usize > PAGE_SIZE` 返回 `-E2BIG`：固定流程第 1 步的粗检，由入口自己写，不在助手函数里。
- `copy_struct_from_user(&tmp, sizeof(tmp), how, usize)` 的返回值被原样传回：非零尾部得到 `-E2BIG`，对应固定流程第 2 步。
- `flags & ~VALID_OPEN_FLAGS` 与 `how->resolve & ~VALID_RESOLVE_FLAGS` 都返回 `-EINVAL`：未知标志拒绝（R1），是运行期检查。
- 注释自己写明 `Older syscalls implicitly clear all of the invalid flags`：老的 `open` 静默清掉非法标志，属于冻结在分界点之前的宽松行为（R7）。
- 「每个系统调用都检查了标志」这一条没有机器检查，只靠评审和文档（`Documentation/process/adding-syscalls.rst:68-77`）；这一条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：粗检大小 | `fs/open.c:1400-1403` 的 `OPEN_HOW_SIZE_VER0` 与 `PAGE_SIZE` 比较 |
| 固定流程 2：补零或验零拷贝 | `include/linux/uaccess.h:406-412` 的 `memset` 与 `check_zeroed_user` |
| 固定流程 3：未知标志拒绝 | `fs/open.c:1201-1204` 的 `build_open_flags` |
| 扩展点：版本大小常量 | `include/uapi/linux/sched.h:107-109` 的 `CLONE_ARGS_SIZE_VER0` 等 |
| 扩展点：当前大小 | `fs/open.c:1398` 的 `OPEN_HOW_SIZE_LATEST` |
| 扩展点：有效标志掩码 | `include/linux/fcntl.h:16-18` 的 `VALID_RESOLVE_FLAGS` |
| R1 未知标志拒绝 | `fs/open.c:1201-1204` |
| R3 只在尾部扩展，编译期钉死 | `kernel/fork.c:2806-2812` 的 `BUILD_BUG_ON` |
| R4 新字段零值等于旧行为 | 助手函数只补零（`include/linux/uaccess.h:407`），含义只靠约定 |
| R7 老行为冻结在分界点之前 | `fs/open.c:1196-1200` 的注释 |

## 5. 再看一处（可选）
<!-- src: kernel/fork.c:2814-2821 -->
```c
if (unlikely(usize > PAGE_SIZE))
	return -E2BIG;
if (unlikely(usize < CLONE_ARGS_SIZE_VER0))
	return -EINVAL;

err = copy_struct_from_user(&args, sizeof(args), uargs, usize);
if (err)
	return err;
```
`clone3` 的入口与 `openat2` 写法相同：先判 `PAGE_SIZE` 上限和 `CLONE_ARGS_SIZE_VER0` 下限，再调同一个助手函数。不同的是 `clone3` 已经有三个版本常量，`openat2` 只有一个。
