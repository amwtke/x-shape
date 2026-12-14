# Zone 14：lib/ 惯用法与数据结构约定

> 范围：`include/linux/` 下 list/llist/rbtree/xarray/idr/rhashtable/kfifo/container_of/err/cleanup/refcount/kref/overflow/slab/build_bug/bitfield/iopoll/ratelimit/once/percpu_counter/ioport/uio/errseq/stddef/minmax/printk/dev_printk/string_choices；`lib/` 对应实现；`kernel/resource.c`；`Documentation/core-api/` 与 `Documentation/process/{coding-style,deprecated}.rst`；`.clang-format`；另读 `scripts/checkpatch.pl`、`scripts/coccinelle/api/` 作为强制手段证据。
>
> 实际读过的核心文件：cleanup.h、slab.h(960-1070)、gfp.h、container_of.h、err.h、refcount.h、lib/refcount.c、kref.h、iopoll.h、overflow.h、bitfield.h、minmax.h、xarray.h、idr.h、rhashtable-types.h、dynamic_debug.h、ratelimit*.h、once.h、uio.h、stddef.h、percpu_counter.h/.c、lib/errseq.c、kernel/resource.c、ioport.h、deprecated.rst(全文)、coding-style.rst(多数章节)、.clang-format、checkpatch.pl(片段)。
>
> 计数说明：`rg -g '*.[ch]' -o -N -e '<模式>' . | wc -l`，源码树根执行，含 tools/、arch/ 等，是出现次数而非调用点数，含定义与文档示例。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 14.1 | 侵入式容器 + container_of | 节点嵌进对象，迭代宏用成员名回算对象 | include/linux/container_of.h:19 | container_of( 22150；list_for_each_entry(_safe)( 14499；ForEachMacros 681 条 | 行级惯用法 |
| 14.2 | 错误通道 | 负 errno / ERR_PTR，由 __must_check 小函数族读写 | include/linux/err.h:39,76,102,125 | IS_ERR( 34584；PTR_ERR( 28237；ERR_PTR( 16251 | 行级惯用法 |
| 14.3 | goto 集中出口 | 每资源一标签，逆序落空 | Documentation/process/coding-style.rst:526-595 | goto out 41899；goto err_* 28294 | 行级惯用法 |
| 14.4 | 作用域清理 | __free/guard/CLASS/ACQUIRE 把配对释放绑到作用域 | include/linux/cleanup.h:210-459 | guard( 5546；scoped_guard( 1753；__free( 1352 | 架构形状 |
| 14.5 | 引用计数 | 饱和计数 + release 回调 + inc_not_zero | include/linux/refcount.h:115；lib/refcount.c:13-36；kref.h:43,62,131 | kref_put( 1201；refcount_t 740 | 架构形状 |
| 14.6 | 句柄表 | xarray 取代 idr，旧值与错误同编码 | include/linux/xarray.h:223；idr.rst:20 | xa_alloc* 145；ida_alloc* 412；idr_alloc* 265 | 架构形状 |
| 14.7 | 声明式哈希表 | rhashtable_params 用 offsetof 声明键与链 | include/linux/rhashtable-types.h:57-68 | struct rhashtable_params 216 处 | 架构形状 |
| 14.8 | 类型化分配 | kmalloc_obj 族，GFP 可省 | include/linux/slab.h:971-1060 | kzalloc_obj( 11437，对比 kzalloc(sizeof( 524 | 架构形状+行级惯用法 |
| 14.9 | 编译期断言与类型严格比较 | 约束写成编译期失败 | include/linux/build_bug.h:50,79；minmax.h:91-105 | BUILD_BUG_ON( 4016；static_assert( 1572 | 行级惯用法 |
| 14.10 | 声明掩码 | GENMASK + FIELD_GET/PREP | include/linux/bitfield.h:65-99,135,175 | FIELD_PREP( 14597；FIELD_GET( 9398 | 行级惯用法 |
| 14.11 | 轮询加超时 | 超时后再判一次条件 | include/linux/iopoll.h:34-62 | read_poll_timeout* 507；readl_poll_timeout* 836 | 行级惯用法 |
| 14.12 | errseq_t | 每订阅者各报一次 | lib/errseq.c:8-48 | errseq_* 29（仅 fs） | 架构形状（复现弱） |
| 14.13 | 调用点静态描述符 | _ddebug 每 pr_debug 一条记录 | include/linux/dynamic_debug.h:16-40,170-182 | _ddebug 42 | 架构形状（复现弱） |
| 14.14 | 只做一次与限速 | 宏持有状态 | include/linux/once.h:46；ratelimit_types.h:40-46 | pr_*_once( 646；DEFINE_RATELIMIT_STATE( 78 | 行级惯用法 |
| 14.15 | 弃用表即规则表 | rst 登记 + checkpatch + coccinelle | Documentation/process/deprecated.rst；scripts/checkpatch.pl:858-871 | 见特别问题 | 架构形状（种子之外） |

## 形状实例

### 14.1 侵入式容器 + container_of（行级惯用法）

- **本质**：list_head/hlist_node/rb_node/llist_node 嵌在业务对象里，迭代宏用成员名回算对象。
- **骨架**：container_of 在编译期断言指针类型（`include/linux/container_of.h:19-24`）；list.h 提供 add/del/迭代（`list.h:175,235,781,868`）；`rb_entry` 就是 container_of 别名（`rbtree.h:28`）。
- **槽位**：对象里放一个节点成员，迭代宏里写成员名。
  ```c
  /* include/linux/container_of.h:35-39 */
  #define container_of_const(ptr, type, member)				\
  	_Generic(ptr,							\
  		const typeof(*(ptr)) *: ((const type *)container_of(ptr, type, member)),\
  		default: ((type *)container_of(ptr, type, member))	\
  	)
  ```
- **不变式**：(1) 类型不匹配编译期报 "pointer type mismatch in container_of()"（`container_of.h:21-23`）；(2) 头注释写「Do not use container_of() in new code」（`:17`），推荐 container_of_const（`:33`）；(3) 遍历中删除用 _safe 变体（`list.h:868`）；(4) llist 并发契约：add 与 add/del_all 无需锁，del_first 与 del_first/del_all 需锁（`llist.h:20-33`），del_all 取出顺序为最新到最旧（`llist.h:35-39`）。
- **强制**：static_assert；.clang-format 的 ForEachMacros（681 条，`.clang-format:71-752`）；coccinelle `scripts/coccinelle/iterators/`（仅见文件名）。
- **实现者**：`mm/interval_tree.c:23`；`kernel/sched/ext.c:101`；`include/linux/llist.h:281`。
- **计数**：container_of( 22150；container_of_const( 250；list_for_each_entry(_safe)( 14499；hlist_for_each_entry(_safe)( 805；llist_add( 107；llist_del_all( 103。
- **7.0 现状**：container_of_const 为推荐，container_of 标记不用于新代码；是否有 checkpatch 规则落实此点：未找到。
- **业务类比**（猜想）：一个实体同时挂在多个索引/队列上，由框架统一遍历。
- **置信度**：高。

### 14.2 错误通道：负 errno 与 ERR_PTR（行级惯用法）

- **本质**：int 返回 0/-errno；指针返回把 errno 编进最高 4095 个地址，由 `__must_check` 函数族读写。
- **骨架**：`MAX_ERRNO 4095`（`include/linux/err.h:18`）；`ERR_PTR`（`:39`）；`IS_ERR`（`:76`）；`IS_ERR_OR_NULL`（`:90`）；`ERR_CAST`（`:102`）；`PTR_ERR_OR_ZERO`（`:125`）。
- **槽位**：调用点写 `if (IS_ERR(p)) return PTR_ERR(p);`。
- **不变式**：(1) 函数名是动作/命令则返回 0 或 -errno，名字是谓词则返回 succeeded 布尔（`coding-style.rst:1020-1022`）；(2) EXPORT 函数和公共函数必须遵守，静态函数推荐（`:1029-1031`）；(3) 返回计算结果的函数不受限，用 NULL 或 ERR_PTR 报错（`:1033-1037`）；(4) 混用两种表示是 bug 温床（`:1014`）；(5) 打印错误指针用 `%pe`（`printk-formats.rst:101-106`）；(6) `dev_err_probe(dev, err, fmt, ...)`（`dev_printk.h:278`）合并打印与返回。
- **强制**：`__must_check`、类型；checkpatch `USE_NEGATIVE_ERRNO`（`checkpatch.pl:5685`，规则体未读）；`scripts/coccinelle/api/err_cast.cocci`（仅见文件名）；动作/谓词命名只能评审。
- **实现者**：`include/linux/cleanup.h:376-386`（`__guard_err`）；`drivers/cxl/core/mbox.c:1435-1437`。
- **计数**：IS_ERR( 34584；PTR_ERR( 28237；ERR_PTR( 16251；ERR_CAST( 941；PTR_ERR_OR_ZERO( 936；dev_err_probe( 7987。
- **7.0 现状**：guard 复用 ERR_PTR 编码（`cleanup.h:361-365`）。
- **业务类比**：统一的 Result/错误码返回加命名 lint。
- **置信度**：高。

### 14.3 goto 集中出口（行级惯用法）

- **本质**：多出口且需清理时，goto 到按获取顺序倒排的标签链。
- **骨架**：纯文档规则，`Documentation/process/coding-style.rst:526-595`。
- **槽位**：标签名与每个标签下的一条释放。
  ```c
  /* coding-style.rst:587-593 */
  err_free_bar:
  	kfree(foo->bar);
  err_free_foo:
  	kfree(foo);
  	return ret;
  ```
- **不变式**：(1) 无清理就直接 return（`:533-534`）；(2) 标签名写动作，如 out_free_buffer，不要 err1/err2（`:536-540`）；(3) 「one err bug」要拆成多标签（`:574-593`）；(4) 应模拟错误测试每条出口（`:595`）。
- **强制**：基本只靠评审；checkpatch 仅见 `INDENTED_LABEL`（`checkpatch.pl:5590`），未找到针对 err1 命名的规则（可能漏看）。
- **计数**：goto out 41899；goto out_* 23146；goto err_* 28294；goto err 10743；goto fail* 9971；goto free_* 4802；goto errN 981。
- **7.0 现状**：被 14.4 逐步取代，但不得在同一函数混用。
- **业务类比**：跨步骤补偿的逆序执行（已有三形状的空白）。
- **置信度**：高；机器强制度低。

### 14.4 作用域清理：__free / guard / CLASS / ACQUIRE（架构形状）

- **本质**：用 cleanup 属性把配对释放绑定到变量作用域，释放顺序是定义的逆序。
- **解决的问题**：goto error 易泄漏，新增资源要改所有 unwind 路径（`include/linux/cleanup.h:12-17`）。
- **骨架**：DEFINE_FREE/`__free`（`cleanup.h:210-213`）；no_free_ptr/return_ptr（`:227-230`）；retain_and_null_ptr（`:250`）；DEFINE_CLASS/CLASS/CLASS_INIT（`:279-303`）；scoped_class（`:312`）；DEFINE_GUARD/guard（`:396,418`）；ACQUIRE/ACQUIRE_ERR（`:425-426`）；scoped_guard（`:446`）；scoped_cond_guard（`:458`）。
- **槽位**：一行配对声明，如 `include/linux/slab.h:517` 的 `DEFINE_FREE(kfree, void *, if (!IS_ERR_OR_NULL(_T)) kfree(_T))`；`include/linux/mutex.h:253` 的 `DEFINE_LOCK_GUARD_1(mutex, ...)`。
  ```c
  /* drivers/cxl/core/mbox.c:1435-1437 */
  ACQUIRE(mutex_intr, lock)(&mds->poison.mutex);
  if ((rc = ACQUIRE_ERR(mutex_intr, &lock)))
  	return rc;
  ```
- **不变式**：(1) DEFINE_FREE 表达式故意带 NULL 判断，使 return_ptr 后编译器能消除清理（`cleanup.h:183-207`）；(2) 转移所有权用 no_free_ptr（`__must_check`，`:223-228`）；(3) 定义与赋值放同一条语句，不要顶部 `= NULL`（`:143-146`）；(4) 同一函数内不要混用 goto 与 cleanup（`:148-152`）；(5) 条件锁用 ACQUIRE+ACQUIRE_ERR，guard 对条件锁不推荐（`:66-72,325-327`）；(6) scoped_cond_guard 仅限条件锁，内有 BUILD_BUG_ON（`:449-456`）。
- **强制**：编译器逆序保证；`__must_check`；BUILD_BUG_ON；规则 (3)(4) 无机器检查，树内有违例 `kernel/trace/ftrace.c:6723`（`char *tmp __free(kfree) = NULL;`）。
- **实现者**：`drivers/of/base.c:1520-1521`；`drivers/gpio/gpiolib.c:554`；`include/linux/idr.h:136`（idr_alloc 的 class）。
- **计数**：guard( 5546；scoped_guard( 1753；__free( 1352；CLASS( 465；no_free_ptr( 191；DEFINE_FREE( 113；ACQUIRE( 64；scoped_cond_guard( 56；DEFINE_GUARD( 43；return_ptr( 39；DEFINE_CLASS( 38；retain_and_null_ptr( 32。抽查 3 条为真使用；guard( 与 scoped_guard( 不重叠。
- **7.0 现状**：有 ACQUIRE()；scoped_cond_guard 用量仅为 scoped_guard 的约 3%。
- **业务类比**：资源获取即声明配对，对应对象生命周期与补偿的最小单元。
- **置信度**：高。

### 14.5 引用计数：refcount_t 与 kref（架构形状）

- **本质**：共享对象带饱和计数；归零回调是销毁唯一入口；并发查找后用 inc_not_zero 获取。
- **骨架**：`REFCOUNT_SATURATED (INT_MIN / 2)`（`include/linux/refcount.h:115`）；饱和与内存序说明（`refcount.h:7-80`）；溢出/下溢 WARN（`lib/refcount.c:13-36`）；kref_init/get/put/put_mutex/put_lock/get_unless_zero（`include/linux/kref.h:29,43,62,81,103,131`）。
- **槽位**：对象里嵌 struct kref，写 release 回调，内部 container_of 回对象并释放。
- **不变式**：(1) kref_put 的 release 不得为 NULL 或 kfree（`kref.h:54-55`）；(2) 增量 relaxed，减量带 release 与控制依赖（`refcount.h:60-80`）；(3) refcount_inc_not_zero 为 `__must_check`（`:333`）；(4) 锁不能替代引用计数（`coding-style.rst:777-780`）；(5) 多层计数子类归零时全局只减一次（`:782-789`）。
- **强制**：类型区分 refcount_t 与 atomic_t；运行时 WARN 并饱和；`scripts/coccinelle/api/atomic_as_refcounter.cocci`（仅读文件头）。
- **实现者**：`include/linux/kref.h`；`lib/refcount.c`；`Documentation/core-api/kref.rst`。
- **计数**：refcount_t 740；kref_put( 1201；kref_get( 746；refcount_inc_not_zero( 333。
- **7.0 现状**：refcount_t 定义在 `include/linux/refcount_types.h:15-17`；存在 acquire 变体（`refcount.h:275`）。
- **业务类比**：被多个异步任务引用的对象，最后释放者触发清理。
- **置信度**：高。

### 14.6 句柄表：xarray 取代 idr（架构形状）

- **本质**：unsigned long 索引到指针的容器，自带锁、标记与分配空闲索引；返回值把旧值与错误编在一起。
- **骨架**：`struct xarray` 含 xa_lock（`include/linux/xarray.h:286,301`）；XA_MARK_0..2（`:255-259`）；XA_FLAGS_ALLOC（`:281`）；DEFINE_XARRAY_ALLOC（`:344`）；xa_store（`:356`）；xa_alloc/xa_alloc_cyclic（`:852,951`）；xa_lock 系列（`:535-545`）。
- **槽位**：选 DEFINE_XARRAY_ALLOC，写 xa_alloc 调用，用 xa_err 解错。
  ```c
  /* include/linux/xarray.h:223-229 */
  static inline int xa_err(void *entry)
  {
  	/* xa_to_internal() would not do sign extension. */
  	if (xa_is_err(entry))
  		return (long)entry >> 2;
  	return 0;
  }
  ```
- **不变式**：(1) xa_store 返回旧值或编码错误，须 xa_err 判错（`:194-200`）；(2) 指针须 4 字节对齐，整数先 xa_mk_value，索引应稠密（`Documentation/core-api/xarray.rst` 开头）；(3) IDR 已弃用（`idr.rst:20`），checkpatch 把 DEFINE_IDR、idr_init、idr_init_base 列入弃用表（`checkpatch.pl:858-868`）；(4) 只要 ID 用 ida_alloc/ida_free（`idr.h:275,291`）。
- **强制**：checkpatch 弃用表；`__must_check`（`xarray.h:568-570`）。
- **实现者**：`fs/btrfs/inode.c:4027`；`include/linux/idr.h:136`。
- **计数**：xa_alloc*( 145；xa_store( 133；xa_err( 159；ida_alloc*( 412；idr_alloc*( 265。
- **业务类比**：外部可见 ID 到内存对象的注册表。
- **置信度**：高。

### 14.7 声明式哈希表：rhashtable_params（架构形状）

- **本质**：用一份参数声明键与链节点在对象中的偏移与长度，表由后台 worker 自动扩缩。
- **骨架**：`include/linux/rhashtable-types.h:57-68`（key_len、key_offset、head_offset、max_size、min_size、automatic_shrinking、hashfn、obj_hashfn、obj_cmpfn）；`struct rhashtable` 含 run_work（`:88`）；lookup/insert 为 `__always_inline`（`rhashtable.h:708,884`）。
- **槽位**：一份 static const params。
  ```c
  /* kernel/trace/fprobe.c:70-77 */
  static const struct rhashtable_params fprobe_rht_params = {
  	.head_offset		= offsetof(struct fprobe_hlist_node, hlist),
  	.key_offset		= offsetof(struct fprobe_hlist_node, addr),
  	.key_len		= sizeof_field(struct fprobe_hlist_node, addr),
  	.hashfn			= fprobe_node_hashfn,
  	.obj_hashfn		= fprobe_node_obj_hashfn,
  	.obj_cmpfn		= fprobe_node_cmp,
  	.automatic_shrinking	= true,
  ```
- **不变式**：params 为编译期常量以便内联偏移；默认哈希在 key_len 为 4 的倍数时用 jhash2，否则 jhash（`rhashtable-types.h:53`）。
- **强制**：类型；`__always_inline`；自测 `lib/test_rhashtable.c:95-102`。
- **实现者**：`kernel/trace/fprobe.c:70`；`kernel/sched/ext.c:101`；`kernel/events/hw_breakpoint.c:74`；`kernel/bpf/offload.c:42`。
- **计数**：struct rhashtable_params 216 处，含它的 .c 文件 95 个。
- **业务类比**：按 key 选择实现的注册表，键位置由声明给出。
- **置信度**：高。

### 14.8 类型化分配：kmalloc_obj 族（架构形状 + 行级惯用法）

- **本质**：分配宏接收类型或变量而非字节数，乘法/加法/计数上限检查在宏内。
- **骨架**：`__alloc_objs`（`include/linux/slab.h:971-975`，用 size_mul）；`__alloc_flex`（`:990-998`，用 struct_size_t 与 __set_flex_counter）；`struct_size`（`include/linux/overflow.h:434-437`）；`__set_flex_counter`（`:584-589`）。
- **槽位**：
  ```c
  /* include/linux/slab.h:1008-1009 */
  #define kmalloc_obj(VAR_OR_TYPE, ...) \
  	__alloc_objs(kmalloc, default_gfp(__VA_ARGS__), typeof(VAR_OR_TYPE), 1)
  /* include/linux/gfp.h:18 */
  #define default_gfp(...) __default_gfp(,##__VA_ARGS__,GFP_KERNEL)
  ```
- **不变式**：(1) GFP 可省，默认 GFP_KERNEL（`gfp.h:16-18`）；(2) kzalloc_*、kvmalloc_*、kvzalloc_* 是机械别名（`slab.h:1038-1060`）；(3) 柔性数组带 `__counted_by` 且 COUNT 超出计数器范围时返回 NULL（`slab.h:985-988`；`deprecated.rst:402-405`）；(4) 不强转、不自写失败消息（`coding-style.rst:954-956,973-975`）。
- **强制**：checkpatch ALLOC_WITH_SIZEOF/ALLOC_WITH_MULTIPLY（`checkpatch.pl:7282-7335`，带 --fix）；`scripts/coccinelle/api/kmalloc_objs.cocci`；FORTIFY/UBSAN。
- **实现者**：`fs/xfs/xfs_extent_busy.c`、`fs/xfs/xfs_healthmon.c`、`fs/xfs/xfs_zone_gc.c`（均为 `kzalloc_obj(*p)` 无 GFP 形式）。
- **计数**：见特别问题 2。
- **7.0 现状**：`coding-style.rst:948` 仍写 `kmalloc(sizeof(*p), ...)` 为 preferred，与 `deprecated.rst:376-405` 冲突，应以后者与 checkpatch 为准。
- **业务类比**：按类型构造且在唯一入口校验数量上限。
- **置信度**：高。

### 14.9 编译期断言与类型严格比较（行级惯用法）

- **本质**：不变式写成编译期失败。
- **骨架**：BUILD_BUG_ON_MSG（`include/linux/build_bug.h:40`）、BUILD_BUG_ON（`:50`）、static_assert（`:79`）；min/max 经 `__careful_cmp` 断言符号一致（`include/linux/minmax.h:91-105`）；min_t 显式类型（`:161`）；`ARRAY_SIZE` 附带 `__must_be_array`（`include/linux/array_size.h:11`）；`__counted_by`（`include/linux/compiler_types.h:376`）。
- **槽位**：`BUILD_BUG_ON(cond)`、`static_assert(cond, "msg")`；跨类型比较时显式写 min_t。
- **不变式**：(1) 用 ARRAY_SIZE 与 sizeof_field，不自写（`coding-style.rst:1075-1082`）；(2) min/max 做严格类型检查（`:1090-1092`）；(3) BUILD_BUG_ON 被鼓励（`:1268-1271`）；(4) 结尾数组用 C99 `[]`，`[0]`、`[1]` 已弃用（`deprecated.rst:237-374`）。
- **强制**：编译器；checkpatch MINMAX（`checkpatch.pl:7114`）、ARRAY_SIZE（`:4786`）、FLEXIBLE_ARRAY（`:7555`）。
- **计数**：BUILD_BUG_ON( 4016；static_assert( 1572；__counted_by( 442；ARRAY_SIZE( 55432；__must_be_array( 14。
- **业务类比**：构建期校验，对应 builder 的 build() 阶段报错。
- **置信度**：高。

### 14.10 声明掩码（行级惯用法）

- **本质**：GENMASK/BIT 声明字段，FIELD_GET/FIELD_PREP 统一存取。
- **骨架**：`__BF_FIELD_CHECK_MASK`（`include/linux/bitfield.h:65-76`：掩码须常量、非零、值不越界、掩码连续）；寄存器类型须够宽（`:78-81`）；FIELD_PREP（`:135`）；FIELD_GET（`:175`）；FIELD_PREP_CONST（`:155`）。
- **槽位**：`#define REG_FIELD GENMASK(7, 4)` 加 `FIELD_GET(REG_FIELD, val)`。
- **不变式**：违反上述条件均为编译期失败；checkpatch BIT_MACRO（`checkpatch.pl:7368`，规则体未读）。
- **实现者**：`drivers/net/ethernet/intel/ice/ice_fdir.c:614`。
- **计数**：GENMASK*( 36268；FIELD_PREP( 14597；FIELD_GET( 9398；BIT( 159338（偏大，仅作量级）。
- **业务类比**：数据字典驱动的字段解码。
- **置信度**：高；对纯业务系统价值中等。

### 14.11 轮询加超时（行级惯用法）

- **本质**：「重复执行直到条件成立或超时」只有一种正确写法。
- **骨架**：`poll_timeout_us`（`include/linux/iopoll.h:34-62`）；`poll_timeout_us_atomic`（`:85-121`）；`read_poll_timeout` 展开为 `poll_timeout_us((val) = op(args), ...)`（`:143-145`）。
- **不变式**：(1) 先计算是否已超时，再执行 op 与 cond，超时后仍评估一次 cond（`:44-56`，注释 `:46`）；(2) timeout_us 为 0 表示不超时（`:25`）；(3) 睡眠版用 might_sleep_if，不可在原子上下文（`:31-32,40`）；(4) 成败都保留最后一次读值（`:139-141`）；(5) 返回 0 或 -ETIMEDOUT。
- **计数**：read_poll_timeout*( 507；readl_poll_timeout*( 836。
- **7.0 现状**：read_poll_timeout 建立在通用 poll_timeout_us 之上，op 不再限于读。
- **业务类比**：等待外部状态变更，核心是超时边界正确。
- **置信度**：高。

### 14.12 errseq_t（架构形状，复现弱）

- **本质**：32 位值存错误码加计数器，每个观察者保存自己的「上次看到的值」，同一错误对每个订阅者只报一次。
- **骨架**：设计注释 `lib/errseq.c:8-33`；`ERRSEQ_SHIFT`、`ERRSEQ_SEEN`、`ERRNO_MASK`（`:37-43`）；API `include/linux/errseq.h:10-13`。
- **槽位**：错误源 `errseq_set(&e, -EIO)`；观察者持 `errseq_t since`，调用 `errseq_check_and_advance`。
- **不变式**：新值须清零，全零表示从未出错；低位存 errno，高位计数，一个 SEEN 位避免无人观察时空转计数；计数位少，高频记录有冲突风险。
- **计数**：errseq_*( 29，只在 fs 一族，不满足 3 个独立子系统。
- **业务类比**（猜想）：事件序号加每消费者游标。
- **置信度**：中。

### 14.13 调用点静态描述符：dynamic_debug（架构形状，复现弱）

- **本质**：每个 pr_debug 调用点编译出一条放在专用 section 的 `struct _ddebug`，运行期按记录开关。
- **骨架**：`include/linux/dynamic_debug.h:16-40`（modname、function、filename、format、lineno:18、class_id:6、flags）；`:170-182` 的 DEFINE_DYNAMIC_DEBUG_METADATA_CLS 把记录放入 `__dyndbg` section；类定义放 `__dyndbg_classes`（`:106`）；调用点宏 `:228,258`。
- **槽位**：贡献者只写 pr_debug/dev_dbg；类由子系统声明。
- **不变式**：类号有上限并有 BUILD_BUG_ON_MSG（`:182` 附近）；flags 由用户写 debugfs 控制文件改变（`:29-33`）。
- **计数**：_ddebug 42；pr_debug( 13001；dev_dbg( 27396。
- **业务类比**：每个埋点或审计点一条可枚举元数据，运行期开关。
- **置信度**：中。

### 14.14 只做一次与限速（行级惯用法）

- **本质**：「只做一次」「每窗口至多 N 次」由宏持有状态。
- **骨架**：DO_ONCE（`include/linux/once.h:46`）；pr_warn_once（`include/linux/printk.h:668`）；DEFINE_RATELIMIT_STATE 与 `__ratelimit`（`include/linux/ratelimit_types.h:40,46`）；状态结构（`:16-25`）；实现 `lib/ratelimit.c:27`；WARN_RATELIMIT 内用函数内 static 状态（`ratelimit.h:79-90`）。
- **不变式**：(1) 新代码不用 BUG 系列，用 WARN_ON_ONCE（`coding-style.rst:1228-1244`）；(2) WARN 只用于不应发生的情况，用户态可触发的用 pr_warn_once（`:1249-1254`）；(3) 不因 panic_on_warn 而回避 WARN（`:1256-1266`）。
- **强制**：checkpatch AVOID_BUG（`checkpatch.pl:4874`）；「该不该 WARN」只能评审。
- **计数**：pr_*_once( 646；DEFINE_RATELIMIT_STATE( 78；__ratelimit( 110；DO_ONCE*( 38；WARN_ON_ONCE( 7242；WARN_ON( 13680；BUG_ON( 6617。
- **业务类比**：告警去重与限流。
- **置信度**：高。

### 14.15 弃用表即规则表（架构形状，种子之外）

- **本质**：deprecated.rst 登记「旧写法到唯一新写法」，并镜像成 checkpatch 规则与 coccinelle 补丁。
- **骨架**：`Documentation/process/deprecated.rst`；checkpatch `%deprecated_apis`（`scripts/checkpatch.pl:858-871`，共 9 条）；DEPRECATED_API（`:7500`）；STRCPY/STRLCPY/STRNCPY（`:7060,7066,7072`）；ALLOC_*（`:7278-7350`）；FLEXIBLE_ARRAY（`:7555`）；CONSIDER_KSTRTO（`:7480`）。
- **槽位**：新增弃用等于在 rst 加一节、在 checkpatch 表加一行，可选写 .cocci。
- **不变式**：`__deprecated` 已不再产生构建警告，故要么删除、要么登记（`deprecated.rst:20-30`）。
- **计数**：checkpatch 中 ERROR(/WARN(/CHK( 规则点 207 处。
- **业务类比**：架构决策记录与自动 lint、迁移脚本同源，正是本项目 harness 想做的事。
- **置信度**：高。

### 其余惯用法（证据足，未写成完整条目）

- **iov_iter**：枚举 7 种后端 ITER_UBUF/IOVEC/BVEC/KVEC/FOLIOQ/XARRAY/DISCARD（`include/linux/uio.h:25-31`）；`struct iov_iter` 用 union 覆盖不同后端（`uio.h:43,58-73`）；复制函数统一走 `iterate_and_advance`（`lib/iov_iter.c:197,252,261,288,331`；定义 `include/linux/iov_iter.h:327`）。计数 205。
- **resource 树**：`__request_resource` 返回冲突项，NULL 即成功（`kernel/resource.c:189-215`）；`__request_region_locked` 对冲突分类：非 BUSY 则下潜，MUXED 则等待，否则 -EBUSY（`:1314-1360`）；request_region/request_mem_region 固定根节点（`include/linux/ioport.h:356-363`），release 配对（`:372-373`），devm 版本（`:391-401`）。计数：request_mem_region( 321，request_region( 303。
- **percpu_counter**：本地值超过 batch 才加锁并入全局（`lib/percpu_counter.c:93-113`）；`percpu_counter_read` 为近似值，精确值用 sum（`include/linux/percpu_counter.h:80-92`）。计数 145。
- **struct_group**：`include/linux/stddef.h:47,63,80`；使用 `include/linux/skbuff.h:969`、`include/net/ip_vs.h:613`；计数 90。
- **宏生成类型专用容器**：INTERVAL_TREE_DEFINE（`include/linux/interval_tree_generic.h:28`，用例 `mm/interval_tree.c:23`，计数 20）；RB_DECLARE_CALLBACKS（`include/linux/rbtree_augmented.h:100`，计数 14）。
- **字符串安全**：strcpy/strncpy/strlcpy 到 strscpy（`deprecated.rst:122-163`），宏用 `__must_be_array`（`include/linux/string.h:73-83`）；simple_strto* 到 kstrto*（`deprecated.rst:112-120`）；sysfs_emit（`include/linux/sysfs.h:495`）；string_choices.h 有 12 个 str_* 函数，如 `str_enabled_disabled`（`string_choices.h:32`），目的是统一拼法（`:8-16`），对应 `scripts/coccinelle/api/string_choices.cocci`。计数：strscpy( 4502；strcpy( 909；strncpy( 179；strlcpy( 43；simple_strto*( 708；kstrto*( 3219；sysfs_emit*( 5467；str_* 助手 1098（旧函数计数含定义与 tools/）。
- **打印规约**：pr_fmt 默认 `#define pr_fmt(fmt) fmt`（`include/linux/printk.h:401`）；优先 dev_* 其次 pr_*（`coding-style.rst:911-917`）；%p 已弃用（`deprecated.rst:165-187`）。计数：pr_fmt( 2653；dev_err( 64786；pr_err( 21187。我对 `%pe` 的搜索无效，无可靠计数。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 容器与 container_of_const | 部分证实 | container_of.h:17,33-39 | 7.0 已标 container_of 不用于新代码 |
| 2 错误通道与命名规则 | 证实 | err.h:39-125；coding-style.rst:1020-1037 | 命名规则只能评审 |
| 3 goto 集中出口 | 证实 | coding-style.rst:526-595 | 标签命名无机器检查（未找到） |
| 4 cleanup.h，含 ACQUIRE | 证实 | cleanup.h:210-459 | 7.0 有 ACQUIRE/ACQUIRE_ERR；规则无机器检查，有违例 |
| 5 引用计数 | 证实 | refcount.h:115；kref.h:43,62,131 | |
| 6 ID 分配 | 部分证实 | idr.rst:20；checkpatch.pl:858-868 | idr 已弃用，xarray 为推荐 |
| 7 xarray | 证实 | xarray.h:223,255-260,286 | |
| 8 rhashtable | 证实 | rhashtable-types.h:57-68 | |
| 9 kfifo 与 llist | 部分证实 | llist.h:20-39,281；kfifo.h:148 | kfifo 仅看到定义宏，未深读；llist 并发契约见 14.1 |
| 10 溢出安全 | 证实 | overflow.h:61,153,391,434 | |
| 11 kmalloc_obj 族 | 证实 | slab.h:1008-1060；gfp.h:18 | GFP 可省，默认 GFP_KERNEL |
| 12 编译期断言 | 部分证实 | build_bug.h:50,79；minmax.h:91-105 | min/max 只对符号性断言，较旧版更宽（据代码形态判断，未对比旧版） |
| 13 位域 | 证实 | bitfield.h:65-99,135,175 | |
| 14 字符串安全 | 证实 | deprecated.rst:112-163；string.h:73-83 | |
| 15 打印规约 | 部分证实 | printk.h:401；dev_printk.h:278 | `%pe` 在 printk-formats.rst:101，计数未得 |
| 16 轮询加超时 | 部分证实 | iopoll.h:34-62,143-145 | 7.0 改为建立在 poll_timeout_us 上 |
| 17 once 与限速 | 证实 | once.h:46；ratelimit_types.h:40-46 | |
| 18 percpu_counter | 证实 | percpu_counter.c:93-113 | |
| 19 resource 树 | 证实 | resource.c:189-215,1314-1360 | |
| 20 iov_iter | 证实 | uio.h:25-31,58-73 | |
| 21 struct_group | 证实 | stddef.h:47 | |
| 22 errseq_t | 证实 | errseq.c:8-48 | 仅 fs 使用 |
| 23 INTERVAL_TREE_DEFINE 等 | 证实 | interval_tree_generic.h:28；rbtree_augmented.h:100 | |
| 24 _ddebug | 证实 | dynamic_debug.h:16-40,170-182 | |

## 种子之外的发现

- **弃用表即规则表**（14.15）：文档、checkpatch、coccinelle 三处同源。
- **全树机械迁移**：kmalloc_obj 族新旧约 9 比 1，是 checkpatch --fix 与 coccinelle 的产物；coding-style.rst 尚未跟进，文档之间有冲突。
- **ForEachMacros 作为迭代器注册表**：681 条，迭代宏的缩进规则靠 .clang-format 白名单，新增迭代宏要登记。
- **idr_alloc 的 class 封装**（`include/linux/idr.h:136`）：句柄分配也接入了作用域清理。
- **cleanup 规则无机器检查**：定义赋值同行、不混用 goto 只在注释里，树内有违例。

## 本分区特别问题的回答

### 1. deprecated.rst 全表（旧写法 到 唯一替代）

| 行 | 弃用写法 | 替代 |
|---|---|---|
| :20 | `__deprecated` 属性 | 彻底删除，或登记进本表（该属性已不产生构建警告） |
| :32 | BUG()/BUG_ON() | WARN()/WARN_ON()，并尽量优雅处理；仅「预期不可达」才用 WARN，可达但不理想用 pr_warn |
| :54 | 分配参数里的开放算术 `kmalloc(count * size, ...)` | kmalloc_array/kcalloc；无二因子形式用 array_size/size_mul/size_add/size_sub；结构加尾数组用 struct_size |
| :112 | simple_strtol/strtoll/strtoul/strtoull | kstrtol/kstrtoll/kstrtoul/kstrtoull（要求 NUL 或换行结尾） |
| :122 | strcpy() | strscpy()（返回值语义不同） |
| :134 | strncpy()（NUL 结尾串） | strscpy()；需补零用 strscpy_pad()；非 NUL 结尾串用 strtomem()/strtomem_pad() 并标 `__nonstring` |
| :156 | strlcpy() | strscpy() |
| :165 | `%p` | `%pS`（符号）或不打印；确需真值用 `%px` 并论证 |
| :189 | 栈上可变长数组 VLA | 静态大小数组 |
| :200 | switch 隐式 fall-through | 每个 case 以 break/fallthrough/continue/goto/return 结束，故意落空写 `fallthrough;` |
| :237 | 零长度与单元素尾数组 | C99 柔性数组 `[]`；单独或在 union 中用 DECLARE_FLEX_ARRAY |
| :376 | `ptr = kmalloc(sizeof(*ptr), gfp)` 等开放赋值 | kmalloc_obj/kzalloc_obj/kmalloc_objs/kzalloc_objs/kmalloc_flex（见 14.8） |

另有 checkpatch `%deprecated_apis` 的 9 条（`checkpatch.pl:858-871`）：kmap、kunmap、kmap_atomic、kunmap_atomic 改为 kmap_local_page 或 kunmap_local；DEFINE_IDR、idr_init、idr_init_base 改为 xarray 对应物；rcu_read_lock_trace/unlock_trace 改为 tasks_trace 版本。

### 2. kmalloc_obj 家族

- 定义：`include/linux/slab.h:1008-1060`；GFP 可省，默认 GFP_KERNEL（`gfp.h:16-18`）。
- 全树计数：新写法约 17750，其中 kzalloc_obj( 11437、kzalloc_objs( 2487、kmalloc_obj( 2076、kmalloc_objs( 634、kzalloc_flex( 486、kvzalloc_obj(s)( 337、kvmalloc_obj(s)( 145、kmalloc_flex( 102、kvzalloc_flex( 33、kvmalloc_flex( 11。
- 旧写法残留约 1940：kzalloc(sizeof( 524、kmalloc(sizeof( 196、kcalloc( 871、kmalloc_array( 344、kzalloc(struct_size( 4、kmalloc(struct_size( 1。
- kzalloc_obj 在 .c 文件中的 GFP 用法：省略约 9668，显式 GFP_KERNEL 212，显式 ATOMIC/NOFS/NOIO/NOWAIT/NOFAIL/USER/DMA 961（正则近似，多行调用可能漏计）。

### 3. cleanup.h 使用量与规则

- 使用量见 14.4。ACQUIRE 存在（`cleanup.h:425`）。
- 规则：定义与赋值同一语句（`:143-146`）；同一函数不混用 goto 与 cleanup（`:148-152`）；DEFINE_FREE 带 NULL 判断（`:183-207`）；条件锁用 ACQUIRE_ERR（`:66-72`）。规则无机器检查，`kernel/trace/ftrace.c:6723` 是违例样本。

### 4. ForEachMacros

`.clang-format:71` 起至 `:752`，共 681 条（用 awk 统计列表项得出，其中名字含 for_each 的 660 条）。scoped_guard 与 guard 不在其中（grep 无命中）。

### 5. coding-style 规则分类（按本次读过的章节；未读章节不列）

**机器可检查**（括号内为证据，拿不准的标注）：
- 行长（checkpatch LONG_LINE，`checkpatch.pl:3876`；1 节以 80 列为偏好）。
- 行尾空白（`:3633`）；括号风格 OPEN_BRACE/BRACES（`:4383,6222`）；空格 SPACING（多处）；缩进用 tab（拿不准，仅凭 INDENTED_LABEL 等推断）。
- typedef（NEW_TYPEDEFS，`:4810`）。
- 多语句宏要 do-while、宏含控制流、宏参数重复求值（`:6043,6106,6082`）。
- BUG 使用（AVOID_BUG，`:4874`）；printk 缺级别（`:4892`）；优先 pr_*/dev_*（`:4908,4918`）。
- 用户可见字符串不拆行（SPLIT_STRING，`:6319`）。
- inline 位置（`:6781`）；EXPORT_SYMBOL 紧跟函数（`:4677`）。
- strcpy/strlcpy/strncpy、sizeof 与乘法分配、柔性数组、kstrto（`:7060-7072,7282-7335,7555,7480`）。
- 返回值用负 errno（USE_NEGATIVE_ERRNO，`:5685`，拿不准覆盖范围）。
- 编译器与链接层：`__must_check`、BUILD_BUG_ON、fallthrough 与 VLA 告警（选项名未核对）、clang-format 排版。

**只能靠评审**：
- 函数应短、只做一件事、局部变量不超过 5 到 10 个（6 节）。
- 命名要描述性、避免匈牙利命名（4 节）；master/slave 与 blacklist/whitelist 的替换（checkpatch 是否检测：未核对）。
- goto 标签要写动作而非 err1（7 节，未找到规则）。
- 数据结构要带引用计数、锁与计数不混淆（11 节）。
- 动作函数返回 errno、谓词返回 bool（16 节）。
- WARN 使用是否合理、可否由用户态触发（22 节）。
- 消息措辞与不加句号（13 节）；注释质量（8 节）。
- .c 文件中少用 #ifdef、优先 IS_ENABLED（21 节，拿不准是否有检查）。
- inline 不要滥用（15 节，checkpatch 只管位置）。
- 不重造内核宏（18 节，仅部分有 coccinelle 覆盖）。

## 本分区最值得产品化的 3 个形状

1. **14.4 作用域清理（配对声明 + 作用域绑定）**：每种资源一行配对声明，使用点只写获取；逆序释放由语言/编译器保证，是对象生命周期与补偿回滚的最小单元，补上已有三形状的空白。需自行补上「不混用 goto、定义赋值同行」的 lint，因为内核对此没有机器检查。
2. **14.15 弃用表即规则表**：每条决策对应一节文档、一条 lint、一份迁移脚本；kmalloc_obj 的 9 比 1 迁移证明这条链路能落地。可迁移性最强，且正是 harness 的形态。
3. **14.8 类型化分配（唯一入口校验）**：把数量与大小校验收进构造入口，业务代码只写类型。可映射为带数量上限的对象构造器，是「配额与背压」的最小形态。
备选：14.6 句柄表（外部 ID 到对象的注册表）与 14.7 声明式键，适合「按 key 选择实现的注册表」空白。

