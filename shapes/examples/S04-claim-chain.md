# S04 认领链：源码走读

> 规格卡：[S04 认领链](../S04-claim-chain.md)｜源码：Linux 7.0｜实例：可执行格式链（`execve` 选加载器）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

事先不知道请求归谁，就按固定顺序挨个问「这是你的吗」；第一个认领的负责到底，都不认领就报统一的错误。

- **生活里**：前台收到一封没写部门的信，按部门顺序挨个问「是不是你们的」。
- **业务里**：上传的文件不知道是什么格式，让各解析器按顺序试；密码、短信、扫码几种登录凭证，逐个认证器尝试。
- **属于**：[X01 插件](../X01-plugin.md)，一个接口，多家实现，按规则选一家。同一个构形下的其它变体：[S01 接口表](../S01-ops-table.md)、[S02 注册与匹配表](../S02-registry-match-table.md)、[S03 可切换策略](../S03-switchable-policy.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是可执行格式链。引擎是 `fs/exec.c` 里的 `search_binary_handler`，候选是挂在链表 `formats` 上的 `struct linux_binfmt`；实现者是 `fs/binfmt_script.c`，它只认以 `#!` 开头的文件。读完能看到：引擎按顺序问每个候选，候选用返回码回答「不是我的」或「认领」，一旦越过不可回头点就不再问下一个，没人认领时由引擎统一返回 `-ENOEXEC`。

## 1. 框架这边：固定的流程
<!-- src: fs/exec.c:1658-1675 -->
```c
read_lock(&binfmt_lock);
list_for_each_entry(fmt, &formats, lh) {
	if (!try_module_get(fmt->module))
		continue;
	read_unlock(&binfmt_lock);

	retval = fmt->load_binary(bprm);

	read_lock(&binfmt_lock);
	put_binfmt(fmt);
	if (bprm->point_of_no_return || (retval != -ENOEXEC)) {
		read_unlock(&binfmt_lock);
		return retval;
	}
}
read_unlock(&binfmt_lock);

return -ENOEXEC;
```
<!-- src: fs/exec.c:1691-1696 -->
```c
for (depth = 0;; depth++) {
	struct file *exec;
	if (depth > 5)
		return -ELOOP;

	ret = search_binary_handler(bprm);
```
读法：
- `list_for_each_entry(fmt, &formats, lh)` 是候选序列，顺序就是链表的顺序，由注册函数决定（固定流程第 1 步）。
- `fmt->load_binary(bprm)` 是唯一的判定调用，入参只有待判定对象 `bprm`（固定流程第 3 步，R3）。
- `retval != -ENOEXEC` 就返回：只有 `-ENOEXEC` 表示「不是我的」，其他任何返回值，成功或出错，都结束遍历（R2）。
- `bprm->point_of_no_return` 为真时，即使返回的是 `-ENOEXEC` 也不再问下一个候选（R6）。
- 循环走完返回 `-ENOEXEC`，没人认领的结果由引擎在这一处给出（R5）。
- 第二段是外层 `exec_binprm` 的循环：候选可以改写后让引擎重新遍历，`depth > 5` 返回 `-ELOOP`，给重新遍历设了上限（R7）。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/linux/binfmts.h:89-92 -->
```c
struct linux_binfmt {
	struct list_head lh;
	struct module *module;
	int (*load_binary)(struct linux_binprm *);
```
<!-- src: fs/binfmt_script.c:40-42 -->
```c
/* Not ours to exec if we don't start with "#!". */
if ((bprm->buf[0] != '#') || (bprm->buf[1] != '!'))
	return -ENOEXEC;
```
<!-- src: fs/binfmt_script.c:125-137 -->
```c
retval = bprm_change_interp(i_name, bprm);
if (retval < 0)
	return retval;

/*
 * OK, now restart the process with the interpreter's dentry.
 */
file = open_exec(i_name);
if (IS_ERR(file))
	return PTR_ERR(file);

bprm->interpreter = file;
return 0;
```
<!-- src: fs/binfmt_script.c:140-149 -->
```c
static struct linux_binfmt script_format = {
	.module		= THIS_MODULE,
	.load_binary	= load_script,
};

static int __init init_script_binfmt(void)
{
	register_binfmt(&script_format);
	return 0;
}
```
读法：
- 第一段是候选的类型：`lh` 是引擎串链用的节点，`module` 用来加引用，`load_binary` 是唯一的判定回调（`coredump` 相关字段在摘录之后，这里没有贴）。
- `load_script` 开头先看前两个字节：不是 `#!` 就 `return -ENOEXEC`，在做任何别的事之前退出，这是「不是我的」必须无副作用（R1）。
- 第三段是认领之后：`bprm_change_interp` 改写解释器名，`open_exec(i_name)` 打开解释器，`bprm->interpreter = file` 之后返回 0。引擎在 `fs/exec.c:1699` 看到 `bprm->interpreter` 非空就继续外层循环，也就是第 1 节说的改写后重新遍历。
- 打开解释器失败时，`return PTR_ERR(file)` 返回的是错误码而不是 `-ENOEXEC`，所以引擎不会再问下一个候选，这是「是我的但出错」（R2）。
- `script_format` 只填了 `.module` 和 `.load_binary`，`init_script_binfmt` 用 `register_binfmt` 登记。候选看不到其他候选，也不知道自己排第几。

## 3. 检查：写错了谁来拦
<!-- src: fs/exec.c:1085-1090 -->
```c
/*
 * Calling this is the point of no return. None of the failures will be
 * seen by userspace since either the process is already taking a fatal
 * signal (via de_thread() or coredump), or will have SEGV raised
 * (after exec_mmap()) by search_binary_handler (see below).
 */
```
<!-- src: fs/exec.c:1112 -->
```c
bprm->point_of_no_return = true;
```
<!-- src: fs/exec.c:1768-1769 -->
```c
if (bprm->point_of_no_return && !fatal_signal_pending(current))
	force_fatal_sig(SIGSEGV);
```
<!-- src: fs/exec.c:91-97 -->
```c
void __register_binfmt(struct linux_binfmt * fmt, int insert)
{
	write_lock(&binfmt_lock);
	insert ? list_add(&fmt->lh, &formats) :
		 list_add_tail(&fmt->lh, &formats);
	write_unlock(&binfmt_lock);
}
```
读法：
- 第一段注释把 `begin_new_exec` 定为不可回头点，第二段是它在 `fs/exec.c:1112` 置位 `point_of_no_return`。第 1 节的 `bprm->point_of_no_return ||` 据此不再问下一个候选，挡住的是「认领后已有副作用再交给别人」。
- 第三段：越过不可回头点之后如果还是失败，没有已经收到致命信号，引擎就用 `force_fatal_sig(SIGSEGV)` 终结进程，失败只能走终局。
- 「候选必须先验证、后提交」没有机器检查：`begin_new_exec` 该在哪里调用，只靠每个加载器自己遵守，这一条只靠约定。
- 返回码的约定也只靠约定：`-ENOEXEC` 专属于「不是我的」，引擎在 `fs/exec.c:1668` 按它分流，但没有静态检查阻止某个加载器在「是我的但文件损坏」时也返回 `-ENOEXEC`。
- 第四段：`__register_binfmt` 用 `insert` 决定头插还是尾插，没有按名字去重的检查（R8），候选顺序取决于各自注册的先后和 `insert` 参数；顺序只在这一处决定，不在候选里。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：候选序列与顺序 | `fs/exec.c:94-95` 的 `list_add` 与 `list_add_tail`，`:1659` 的 `formats` 遍历 |
| 固定流程 3：只传待判定对象 | `fs/exec.c:1664` 的 `fmt->load_binary(bprm)` |
| 固定流程 4：三种回答 | `fs/binfmt_script.c:42` 的 `-ENOEXEC`（不是我），`:137` 的 `return 0`（认领），`:134` 的 `PTR_ERR(file)`（出错） |
| 固定流程 5：引擎按回答分流 | `fs/exec.c:1668` 的 `retval != -ENOEXEC` |
| 固定流程 6：不可回头点 | `fs/exec.c:1112` 置位，`:1668` 的 `point_of_no_return` 检查，`:1768` 越过后失败 |
| 固定流程 7：无人认领统一处理 | `fs/exec.c:1675` 的 `return -ENOEXEC` |
| 扩展点：判定回调 | `fs/binfmt_script.c:142` 的 `.load_binary = load_script` |
| R1 不是我的无副作用 | `fs/binfmt_script.c:41` 的 `#!` 检查在函数开头 |
| R7 重新遍历有上限 | `fs/exec.c:1693` 的 `depth > 5` |
| R8 注册去重 | `fs/exec.c:91` 的 `__register_binfmt`，没有去重，只靠约定 |

## 5. 再看一处
<!-- src: block/partitions/core.c:139-150 -->
```c
i = res = err = 0;
while (!res && check_part[i]) {
	memset(state->parts, 0, state->limit * sizeof(state->parts[0]));
	res = check_part[i++](state);
	if (res < 0) {
		/*
		 * We have hit an I/O error which we don't report now.
		 * But record it, and let the others do their job.
		 */
		err = res;
		res = 0;
	}
```
分区识别链（`check_partition`）和上面是同一个骨架：按数组 `check_part` 的顺序问每个候选，认领（`res > 0`）就停。不同点有两处：每个候选之前，引擎用 `memset` 清空草稿区 `state->parts`，由引擎保证「不是我的」没有残留；出错（`res < 0`）时记到 `err` 里继续问下一个，而可执行格式链遇到出错就立即返回。
