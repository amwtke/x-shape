# S32 自注册：源码走读

> 规格卡：[S32 自注册](../S32-self-registration.md)｜源码：Linux 7.0｜实例：分级 initcall，实现者是 `kernel/power/poweroff.c`
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

部件在自己的文件里用一个标记声明「我存在、属于哪一级」；构建工具或启动扫描把所有声明收集成清单，框架按级别统一执行。加一个部件只加一个文件，不改任何总清单。

- **生活里**：运动会报名：各班自己填报名表交上来，组委会汇总成秩序册，按项目顺序点名。
- **业务里**：新增一个定时任务、消息消费者、校验器、接口：写一个类加一个注解就行，不用去改「总注册表」。
- **属于**：[X02 自注册与装配](../X02-self-registration.md)，就地声明，集中收集，按序拉起。同一个构形下的其它变体：[S14 依赖就绪与聚合装配](../S14-deferred-readiness.md)、[S17 每租户实例](../S17-per-tenant-instance.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
这个构形有两半：就地声明，和集中收集后统一执行。声明一半在 `include/linux/init.h`：宏把一个函数指针放进以级别命名的段。收集一半在链接脚本 `include/asm-generic/vmlinux.lds.h`：链接器把同级的段拼在一起，给每一级一个起点标号。执行一半在 `init/main.c`：`do_initcalls` 逐级遍历。实现者是一个 45 行的文件 `kernel/power/poweroff.c`，它的声明只有最后一行。读完能看到：声明只是数据；级别由链接脚本固化；框架每调用一个入口都检查它有没有把抢占计数和中断状态恢复；以及启动后仍引用 init 段的错误由构建期的 `modpost` 报告。`__init` 与 `*_initcall` 是两件事，第 1 节分开摘。

## 1. 框架这边：固定的流程
### 先分开两件事：`__init` 只管释放，`*_initcall` 才管登记
`__init` 把函数放进 `.init.text`，`__initdata` 把数据放进 `.init.data`，宏里没有任何登记动作。
<!-- src: include/linux/init.h:45-47 -->
```c
#define __init		__section(".init.text") __cold __latent_entropy	\
						__no_kstack_erase
#define __initdata	__section(".init.data")
```
登记靠 `____define_initcall`。支持 PREL32 重定位的架构放一个相对偏移，并用 `static_assert` 要求入口的类型就是 `initcall_t`；其余架构直接放一个函数指针。两条分支里，声明都只产生数据。
<!-- src: include/linux/init.h:255-261 -->
```c
#define ____define_initcall(fn, __stub, __name, __sec)		\
	__define_initcall_stub(__stub, fn)			\
	asm(".section	\"" __sec "\", \"a\"		\n"	\
	    __stringify(__name) ":			\n"	\
	    ".long	" __stringify(__stub) " - .	\n"	\
	    ".previous					\n");	\
	static_assert(__same_type(initcall_t, &fn));
```
<!-- src: include/linux/init.h:263-265 -->
```c
#define ____define_initcall(fn, __unused, __name, __sec)	\
	static initcall_t __name __used 			\
		__attribute__((__section__(__sec))) = fn;
```
读法：
- `include/linux/init.h:264` 的 `static initcall_t __name`：声明处是一个被初始化成 `fn` 的静态变量，没有可执行语句（S32-R2）。
- `include/linux/init.h:261` 的 `static_assert(__same_type(initcall_t, &fn))`：入口签名在编译期检查（S32-R5）。
- `__sec` 参数决定这条记录落进哪个段，级别就是这样被「写进」目标文件的。下一块展示 `__sec` 怎么由级别算出。

### 级别宏：段名由级别拼出
<!-- src: include/linux/init.h:274-277 -->
```c
#define ___define_initcall(fn, id, __sec)			\
	__unique_initcall(fn, id, __sec, __initcall_id(fn))

#define __define_initcall(fn, id) ___define_initcall(fn, id, .initcall##id)
```
读法：
- `.initcall##id` 把级别编号拼成段名，`subsys_initcall` 展开后的 `id` 是 4，所以落进 `.initcall4.init`（`include/linux/init.h:277` 的 `__define_initcall`；`:275` 的 `__initcall_id(fn)` 给符号名加上计数器与行号，所以同一个函数登记两次也不重名，S32-R9）。
- `module_init(x)` 在内建时只是 `__initcall(x)`（`include/linux/module.h:89`，`include/linux/init.h:311` 的 `__initcall(fn)` 即 `device_initcall(fn)`），落在第 6 级。

### 收集：链接脚本把同级的段拼起来
<!-- src: include/asm-generic/vmlinux.lds.h:945-962 -->
```c
#define INIT_CALLS_LEVEL(level)						\
		__initcall##level##_start = .;				\
		KEEP(*(.initcall##level##.init))			\
		KEEP(*(.initcall##level##s.init))			\

#define INIT_CALLS							\
		__initcall_start = .;					\
		KEEP(*(.initcallearly.init))				\
		INIT_CALLS_LEVEL(0)					\
		INIT_CALLS_LEVEL(1)					\
		INIT_CALLS_LEVEL(2)					\
		INIT_CALLS_LEVEL(3)					\
		INIT_CALLS_LEVEL(4)					\
		INIT_CALLS_LEVEL(5)					\
		INIT_CALLS_LEVEL(rootfs)				\
		INIT_CALLS_LEVEL(6)					\
		INIT_CALLS_LEVEL(7)					\
		__initcall_end = .;
```
读法：
- `include/asm-generic/vmlinux.lds.h:945-948` 的 `INIT_CALLS_LEVEL`：先给本级一个起点标号 `__initcall##level##_start`，再把 `.initcall<级>.init` 和 `.initcall<级>s.init`（`_sync` 变体）收进来。清单的起点由链接器给出，没有人手写长度（S32-R8）。
- `KEEP` 是为了不让死代码消除把整段丢掉；入口没有被任何代码引用，只靠这个段存在。
- `include/asm-generic/vmlinux.lds.h:950-962` 的 `INIT_CALLS`：各级按 0 到 7 的次序摆放，`rootfs` 夹在第 5 级与第 6 级之间。同一个段内部的先后是各目标文件的链接顺序，这里看不出来，也没有任何检查（S32-R3）。
- 每一级的终点就是下一级的起点，最后一级的终点是 `__initcall_end`。

### 执行：按级别遍历
<!-- src: init/main.c:1402-1412 -->
```c
static initcall_entry_t *initcall_levels[] __initdata = {
	__initcall0_start,
	__initcall1_start,
	__initcall2_start,
	__initcall3_start,
	__initcall4_start,
	__initcall5_start,
	__initcall6_start,
	__initcall7_start,
	__initcall_end,
};
```
<!-- src: init/main.c:1432-1445 -->
```c
static void __init do_initcall_level(int level, char *command_line)
{
	initcall_entry_t *fn;

	parse_args(initcall_level_names[level],
		   command_line, __start___param,
		   __stop___param - __start___param,
		   level, level,
		   NULL, ignore_unknown_bootoption);

	do_trace_initcall_level(initcall_level_names[level]);
	for (fn = initcall_levels[level]; fn < initcall_levels[level+1]; fn++)
		do_one_initcall(initcall_from_entry(fn));
}
```
<!-- src: init/main.c:1457-1461 -->
```c
for (level = 0; level < ARRAY_SIZE(initcall_levels) - 1; level++) {
	/* Parser modifies command_line, restore it each time */
	strcpy(command_line, saved_command_line);
	do_initcall_level(level, command_line);
}
```
读法：
- `init/main.c:1402` 的 `initcall_levels[]` 把八个起点标号和 `__initcall_end` 排成一个数组，相邻两项之间就是一级的范围。这张表自己是手写的：增加一级要同时改 `include/linux/init.h`、链接脚本和这里（S32-R8 的例外）。
- `init/main.c:1432` 的 `do_initcall_level`：先解析属于本级的内核参数（`__start___param` 是 `module_param` 的段，也是同一种收集方式），再在 `initcall_levels[level]` 与 `initcall_levels[level+1]` 之间逐项调用 `do_one_initcall`。
- `do_one_initcall(...)` 的返回值没有被接住：内建入口失败，框架什么也不做（S32-R5）。
- `init/main.c:1457` 起的循环由 `do_initcalls` 驱动，按 0 到 7 级依次调用 `do_initcall_level`。清单里没有任何部件的名字（S32-R1）。

## 2. 业务这边：一个实现者写了什么
实现者是 `kernel/power/poweroff.c`，一个让 Sys-Rq 的 `o` 键关机的小文件。它填的扩展点只有两个：入口函数，和级别。
<!-- src: kernel/power/poweroff.c:39-45 -->
```c
static int __init pm_sysrq_init(void)
{
	register_sysrq_key('o', &sysrq_poweroff_op);
	return 0;
}

subsys_initcall(pm_sysrq_init);
```
把这个文件编进内核，还需要构建文件里的一行：
<!-- src: kernel/power/Makefile:22 -->
```make
obj-$(CONFIG_MAGIC_SYSRQ)	+= poweroff.o
```
读法：
- `kernel/power/poweroff.c:39` 的 `__init`：入口函数放进 `.init.text`，启动完成后这块内存释放。这属于「启动后释放」，和登记无关（S32-R7）。
- `kernel/power/poweroff.c:45` 的 `subsys_initcall(pm_sysrq_init)`：这一行才是自注册。选第 4 级，意思是「在核心子系统就绪之后、设备驱动之前」。声明处没有逻辑，只给出函数名和级别（S32-R2）。
- `kernel/power/poweroff.c:41` 的 `register_sysrq_key`：入口函数自己完成登记动作，并返回 `0` 表示成功（S32-R5）。它只调用别的子系统的接口，没有调用任何别的部件的入口函数（S32-R4）。
- `kernel/power/Makefile:22` 的 `poweroff.o`：加一个部件要加的另一处，是决定它是否被编入的一行，不是初始化清单（S32-R1）。

### 编成模块时同一行换了含义
同一个文件里写的 `module_init(x)`，内建时落进 `.initcall6.init`（见第 1 节）；编成模块时，另一条分支把它变成一个别名：
<!-- src: include/linux/module.h:131-136 -->
```c
#define module_init(initfn)					\
	static inline initcall_t __maybe_unused __inittest(void)		\
	{ return initfn; }					\
	int init_module(void) __copy(initfn)			\
		__attribute__((alias(#initfn)));		\
	___ADDRESSABLE(init_module, __initdata);
```
读法：`include/linux/module.h:131` 的 `module_init(initfn)` 让 `init_module` 成为入口的别名，模块加载器在加载时调用它，级别不起作用。`__inittest` 返回 `initfn`，借此让编译器检查类型是 `initcall_t`（S32-R5）。

## 3. 检查：写错了谁来拦
### 运行期：每个入口返回后检查执行环境
<!-- src: init/main.c:1372-1395 -->
```c
int __init_or_module do_one_initcall(initcall_t fn)
{
	int count = preempt_count();
	char msgbuf[64];
	int ret;

	if (initcall_blacklisted(fn))
		return -EPERM;

	do_trace_initcall_start(fn);
	ret = fn();
	do_trace_initcall_finish(fn, ret);

	msgbuf[0] = 0;

	if (preempt_count() != count) {
		sprintf(msgbuf, "preemption imbalance ");
		preempt_count_set(count);
	}
	if (irqs_disabled()) {
		strlcat(msgbuf, "disabled interrupts ", sizeof(msgbuf));
		local_irq_enable();
	}
	WARN(msgbuf[0], "initcall %pS returned with %s\n", fn, msgbuf);
```
读法：
- `init/main.c:1374` 的 `preempt_count()` 在调用前先记下抢占计数；`:1388` 的 `preemption imbalance` 与 `:1391` 的 `irqs_disabled()` 在返回后比较，不一致就 `WARN`，并把计数和中断开关改回去，继续跑下一个入口（S32-R6）。挡住的写错是：入口函数加了锁、关了中断、却在某条路径上忘了还原。
- `init/main.c:1378` 的 `initcall_blacklisted(fn)`：命中黑名单的入口不执行，返回 `-EPERM`（S32-R10）。
- `do_trace_initcall_start` 与 `do_trace_initcall_finish` 夹住 `fn()`，打开 `initcall_debug` 后能看到每个入口的名字、返回值和耗时（S32-R10）。
- `ret = fn();` 之后，函数只把 `ret` 交给跟踪回调，最后原样返回。调用它的 `do_initcall_level` 不看这个值（第 1 节），所以入口返回错误码时，内建启动不会因此中止（S32-R5：只靠约定）。函数末尾 `init/main.c:1397` 的 `return ret` 把值原样交回。

### 构建期：启动后还被引用的 init 段
`modpost` 在链接后的目标文件里查：不属于 init 段的代码或数据，是否引用了 init 段里的符号。发现就按下面的格式报告。
<!-- src: scripts/mod/modpost.c:1047-1050 -->
```c
warn("%s: section mismatch in reference: %s%s0x%x (section: %s) -> %s (section: %s)\n",
     modname, fromsym, fromsym[0] ? "+" : "",
     (unsigned int)(faddr - (fromsym[0] ? from->st_value : 0)),
     fromsec, tosym[0] ? tosym : taddr_str, tosec);
```
<!-- src: scripts/mod/modpost.c:2382-2384 -->
```c
if (sec_mismatch_count && !sec_mismatch_warn_only)
	error("Section mismatches detected.\n"
	      "Set CONFIG_SECTION_MISMATCH_WARN_ONLY=y to allow them.\n");
```
读法：
- `scripts/mod/modpost.c:1047` 的 `section mismatch in reference`：每处引用报一条警告，指出从哪个段的哪个符号引用了哪个 init 段符号。挡住的写错是：启动后仍会运行的代码去调用标了 `__init` 的函数，那段内存启动后已经释放（S32-R7）。
- `scripts/mod/modpost.c:2382` 的 `sec_mismatch_warn_only`：只有这个变量为假，才把警告升级成构建错误。`scripts/Makefile.modpost:49` 的 `CONFIG_SECTION_MISMATCH_WARN_ONLY` 为空时才给 `modpost` 传 `-E`，而 `lib/Kconfig.debug:520-522` 的 `SECTION_MISMATCH_WARN_ONLY` 写着 `default y`，默认只是警告（S32-R7：默认不拦）。

### 运行期开关：按名字屏蔽、打开诊断
读法：
- `init/main.c:823` 的 `initcall_debug` 是一个启动参数，打开后才会打印每个入口的名字、返回值与耗时（S32-R10）。
- `init/main.c:1307` 的 `__setup("initcall_blacklist=", ...)` 本身就是第 5 节要看的另一个自注册实例：黑名单参数用「就地声明」登记自己的处理函数。黑名单按符号名匹配，没有 `CONFIG_KALLSYMS` 时处理函数只打印警告（`init/main.c:1298` 的 `initcall_blacklist requires CONFIG_KALLSYMS`）。
- 不在这里强制的规则：同一级内入口的先后（S32-R3）、入口之间不互相调用（S32-R4）、重复登记（S32-R9）。这三条没有任何检查，只靠约定，或者像 `drivers/scsi/Makefile:12` 的注释那样写在构建文件里提醒。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：声明宏生成一条记录 | `include/linux/init.h:264` 的 `static initcall_t __name` |
| 固定流程 2：级别是一组宏 | `include/linux/init.h:277` 的 `__define_initcall`；`include/linux/init.h:311` 的 `__initcall` |
| 固定流程 3：链接器收集 | `include/asm-generic/vmlinux.lds.h:945-948` 的 `INIT_CALLS_LEVEL`，`:950-962` 的 `INIT_CALLS` |
| 固定流程 4：框架遍历 | `init/main.c:1447` 的 `do_initcalls`，`:1432` 的 `do_initcall_level`，`:1372` 的 `do_one_initcall` |
| 扩展点：入口函数与级别 | `kernel/power/poweroff.c:39` 的 `pm_sysrq_init` 与 `:45` 的 `subsys_initcall` |
| R1 没有总清单 | `kernel/power/poweroff.c:45` 的 `subsys_initcall` 与 `kernel/power/Makefile:22` 的 `poweroff.o` |
| R3 同级顺序是链接顺序 | `include/asm-generic/vmlinux.lds.h:947` 的 `KEEP(*(.initcall##level##.init))`，无检查 |
| R5 签名统一，失败被忽略 | `include/linux/init.h:261` 的 `static_assert`；`init/main.c:1444` 的 `do_one_initcall` 返回值未接 |
| R6 环境恢复检查 | `init/main.c:1388` 的 `preemption imbalance` 与 `:1391` 的 `irqs_disabled` |
| R7 init 段释放与检查 | `include/linux/init.h:45` 的 `__init`；`scripts/mod/modpost.c:2382` 的 `Section mismatches detected` |

## 5. 再看一处：`__setup` 也是就地声明、集中收集，收集之后按名字查
<!-- src: include/linux/init.h:332-338 -->
```c
#define __setup_param(str, unique_id, fn, early)			\
	static const char __setup_str_##unique_id[] __initconst		\
		__aligned(1) = str; 					\
	static struct obs_kernel_param __setup_##unique_id		\
		__used __section(".init.setup")				\
		__aligned(__alignof__(struct obs_kernel_param))		\
		= { __setup_str_##unique_id, fn, early }
```
<!-- src: init/main.c:769-774 -->
```c
for (p = __setup_start; p < __setup_end; p++) {
	if (p->early && parameq(param, p->str)) {
		if (p->setup_func(val) != 0)
			pr_warn("Malformed early option '%s'\n", param);
	}
}
```
相同处：声明宏只产生一条数据记录，放进一个专用的段（`include/linux/init.h:336` 的 `.init.setup`），起止标号 `__setup_start`、`__setup_end` 由链接脚本给出（`include/asm-generic/vmlinux.lds.h:941-943` 的 `INIT_SETUP`）。不同处：记录里多了一个键 `str`，遍历时拿命令行里的参数名去比对（`init/main.c:770` 的 `parameq(param, p->str)`），只有名字相同的记录才被调用，所以它属于「按钥匙查」，initcall 属于「按序全部执行」；失败处理也不同，返回非零会打印 `Malformed early option`，而 initcall 的返回值被丢弃。
