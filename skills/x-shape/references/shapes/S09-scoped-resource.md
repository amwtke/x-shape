<!-- 由 tools/build_skill.py 从 shapes/S09-scoped-resource.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S09-scoped-resource.md -->

# S09 作用域资源（Scope-bound Resource）

> **一句话**：获取资源的同时，把它的释放动作登记到一个作用域上；作用域结束时，无论正常还是失败，引擎按获取的逆序自动释放，业务代码不写释放和错误路径。
> **属于**：[X05 步骤链与撤销](X05-steps-and-undo.md)｜**填补的空白**：补偿回滚、生命周期｜**证据**：5 个以上独立子系统（设备驱动模型、DRM、锁与调度、内存分配、凭证、Rust 内核抽象），置信度 高
> **来源笔记**：z01 01.6、01.E1；z10 10.2、10.6；z11 11.8；z14 14.4、z14 特别问题 3；z06 06.6、z06 特别问题 3；z05 05.3；z09 09.4；z17 17.2、17.6、17.8；z19 devm 与 dev_err_probe 计数行

## 1. 什么时候用
- 业务文档说「一次操作里要预占额度、锁库存、拿分布式锁、写临时文件，任何一步失败，已经拿到的都要退掉」，而且拿多少个取决于运行时的数据。
- 业务文档说「这些资源跟着某个对象走：请求结束就退、租户注销才退、会话关闭才退」，也就是释放时机由某个范围决定，而不是由某一步决定。
- 业务文档说「不允许忘记释放」「不允许在错误分支里漏退」，需要把配对关系做成机器能查的东西，而不是靠评审。
- 业务文档里有「可选的依赖」：有就用，没有也能继续，调用方不想到处写判空分支。
- 业务文档要求「临时切换身份或上下文，做完必须恢复」，例如临时以另一租户身份执行一段逻辑。
- **不适用**：步骤清单固定、每一步的补偿动作各不相同，并且要求能整体「下线」把同一张表倒着走，用 S08；多方先协商再执行，用 S10；资源本身要等引用都走完才能回收（对象的最终释放只有一个出口），用 S15。
- **与 S08 的区别（最易混淆）**：S09 在获取资源的那一刻动态登记释放动作，绑在某个作用域上，登记几个取决于运行时实际申请了几个，作用域结束时逆序释放；S08 是静态声明的一张步骤表，每步写明「做」和「撤销」，引擎按表走。判别问题：「要退的东西是流程启动前就能逐项列出来的吗？」能，用 S08；申请几个、申请什么要看运行时数据，用 S09。固定流程用 S08，数量不定的资源用 S09。两者可嵌套：S08 某一步的「做」里循环申请 N 个资源，这 N 个的释放用 S09。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 作用域有一个起点和一个终点，由引擎规定：设备的一次绑定、一个所有者对象的整个寿命、一个代码块，或一次事务。业务代码不能自己决定释放发生在哪一刻。
2. 业务代码调用该资源的「获取入口」。入口在一次调用里完成三件事：获取资源、登记释放动作、返回资源。登记失败时，入口立即执行释放动作再返回错误，不留下未登记的资源（`include/linux/device/devres.h:169-181`，`__devm_add_action_or_reset`）。
3. 作用域内每个获取入口把释放动作登记到同一条链上，释放时的遍历顺序与登记顺序相反：devres 按登记顺序追加（`drivers/base/devres.c:136`，`list_add_tail`）、释放时反向遍历（`drivers/base/devres.c:503`，`list_for_each_entry_safe_reverse`），drmm 头插（`drivers/gpu/drm/drm_managed.c:118-128`，`add_dr` 里的 `list_add`，在 `:123`）、释放时正向遍历（`drivers/gpu/drm/drm_managed.c:65-81`，`list_for_each_entry_safe`，在 `:70`）。
4. 作用域结束时，不管是正常结束还是中途失败，引擎遍历链，对每个登记项调用一次释放动作（`drivers/base/devres.c:517-537`，`devres_release_all` 调 `release_nodes`；`drivers/gpu/drm/drm_managed.c:65-81`，`drm_managed_release`）。
5. 释放动作的签名没有返回值（`include/linux/device/devres.h:19`，`dr_release_t`；`include/drm/drm_managed.h:13`，`drmres_release_t`，都是 `typedef void (*...)`），引擎对释放失败没有任何处理分支。
6. 成功交出资源（所有权转移）时，业务代码显式告诉引擎「这个别释放了」，引擎把保护解除（`include/linux/cleanup.h:227-230`，`no_free_ptr`、`return_ptr`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 获取入口族 | 每种资源一组命名成套的获取函数，名字后缀就是语义（启用型、可选型、批量型） | 是，每种资源一个族 | 无 | 业务在作用域内调用；入口把获取与登记合为一步 |
| 释放动作 | 一个无返回值的函数，加一块它要用的数据 | 是（自定义资源时） | 无；标准资源的释放动作由入口内置 | 作用域结束时由引擎调用，每个登记项恰好一次 |
| 作用域对象 | 释放链挂在谁身上：设备、所有者对象、代码块、事务 | 是 | 无 | 创建作用域时由引擎或框架规定 |
| 所有权转移 | 成功路径上把资源交给别人并取消引擎的释放 | 否 | 不转移则作用域结束时释放 | 成功返回之前显式调用，且结果必须被接收 |
| 空对象 | 可选资源不存在时返回的占位值，所有后续调用对它静默成功 | 否 | 缺失时返回错误 | 获取时选可选型入口（`drivers/clk/clk.c:1394-1397`，`clk_enable` 里 `if (!clk) return 0;`） |

### 设计旋钮
- **作用域的种类**：设备绑定期（`devm_*`，作用域是一次绑定，解绑或绑定失败时释放）；所有者对象寿命（`drmm_*`，作用域是引用计数对象，最后一次放手时释放，`drivers/gpu/drm/drm_managed.c:21-38` 的 `DOC: managed resources` 文档写明「可能比底层物理设备活得更久」）；代码块（`cleanup.h` 的 `__free`、`guard`、`CLASS`，变量离开作用域即释放）；状态保存与恢复（`memalloc_nofs_save` 返回旧标志、`memalloc_nofs_restore` 还原，`include/linux/sched/mm.h:387` 的 `memalloc_nofs_save`，`:400` 的 `memalloc_nofs_restore`，中间的所有分配都受影响）；凭证切换（`DEFINE_CLASS(override_creds, ...)` 离开作用域自动恢复，`include/linux/cred.h:189-197`）。业务落地要先选作用域种类，再选获取入口。
- **所有权转移的写法**：C 里是 `no_free_ptr(p)` 加必须接收返回值（`__must_check`），Rust 里是把值移交出去（所有权规则）；`retain_and_null_ptr`（`include/linux/cleanup.h:250`）是只把指针置空而不取值的变体。业务落地用一个明确的 `release()`/`detach()` 方法，并规定转移后原变量不得再用。
- **释放顺序**：全部实例都是获取的逆序。差别只在「同一时刻登记的多个资源」：devres 有分组（`devres_open_group`），可以一组一起释放，其余实例没有分组。
- **可选资源**：用空对象让调用方不写分支（clk、gpio、reset 的可选型返回 NULL）；regulator 的可选型缺失时返回错误而不是 NULL，语义不同（z10 10.6 笔记，未回源逐项核对），所以落地时要统一规定「缺失」的表示。
- **释放动作能否失败**：内核所有实例的释放动作都不返回错误。需要释放可能失败的资源（例如远程退还额度），业务落地必须额外规定失败时记入补偿失败表，这一点内核没有对应物。

### 落地时要定的事
下面三项每次落地都要定下来。每种选择的后果由检查器穷举得出，见 [formal/X05-steps-and-undo.md](https://github.com/amwtke/x-shape/blob/master/formal/X05-steps-and-undo.md)。

| 要定的事 | 选项与后果 |
|---|---|
| 「拿到资源」和「登记怎么还」是不是同一个动作 | 分成两步有两个后果。一是漏还：拿到了还没登记，流程出错离开。二是顺序会乱：先拿 A 再拿 B，却先登记 B 再登记 A，离开时就先还 A 再还 B。**必须是同一个动作**（对应 R4、R7） |
| 归还动作会不会失败 | 内核里一律不会（R6）。业务里远程退额度、退券可能失败，要按下一项处理 |
| 一个归还失败以后，接着还其余的还是停下 | 停下：登记簿里剩下的全都漏还。**记下失败的那一样，接着还其余的**（对应 R11） |

进程中途没了的情况这里没有覆盖。登记簿在内存里，进程一没就全丢了；资源如果占在外面（分布式锁、预占的额度），要另外靠期限（X16）或恢复（X15）收回。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 每种资源只有一个获取入口族，名字成套，后缀表示语义（启用、可选、批量） | clk、regulator、gpio、reset 的 `devm_*` 家族（`drivers/clk/clk-devres.c:22` 的 `__devm_clk_get`，`:75-98` 的 `devm_clk_get_enabled` 等变体，z10 10.2 笔记）；`devm_clk_get_enabled(` 全树 397 处（重跑 `rg -o`），旧写法 `clk_prepare_enable(` 仍有 2681 处 | 仅约定与评审，旧写法没有被机器禁止 |
| R2 | 作用域要选对：寿命长于绑定期的对象，不能把资源挂在绑定作用域上 | `drmm_` 存在的理由就是 DRM 设备可能比物理设备活得久（`drivers/gpu/drm/drm_managed.c:21-27`，文档写 `drm_device` 「can outlive the underlying physical device」）；`devm_drm_dev_init` 只用 `devm_add_action_or_reset` 登记 `devm_drm_dev_init_release`，让父设备在解绑时对 `drm_dev_put` 放一次引用（`drivers/gpu/drm/drm_drv.c:798-814`），真正的释放等引用归零后由 `drm_dev_release` 调 `drm_managed_release`（`:901-914`） | 仅约定；选错作用域内核里没有检查，后果是解绑后用户态还握着对象却已被释放（笔记 z11 11.8 的论述） |
| R3 | 同一函数不混用手写清理和作用域清理，要么全转要么全不转 | `include/linux/cleanup.h:148-152` 注释 | 仅约定，没有机器检查 |
| R4 | 声明与赋值在同一条语句，不要在函数顶部写 `= NULL` 再赋值 | `include/linux/cleanup.h:119-146` 注释（给出锁与释放顺序反转的反例） | 仅约定。违例位置：`kernel/trace/ftrace.c:6723` 的 `char *tmp __free(kfree) = NULL;`，已核实存在；该函数内没有 `goto`，只违反本条。全树 `__free(...) = NULL;` 形式共 344 处 191 个文件（独立核对重跑 `rg -c '__free\([A-Za-z_0-9]+\)\s*=\s*NULL;'`，源码根下求和，其中是否都违反本条未逐一核对） |
| R5 | 成功路径上显式转移所有权，转移结果必须被接收 | `no_free_ptr` 带 `__must_check`（`include/linux/cleanup.h:221-228` 的 `__must_check_fn`、`:227` 的 `no_free_ptr`）；`return_ptr`（`:230`） | 编译期：`__must_check`；`DEFINE_FREE(kfree, ...)` 这类定义的释放表达式带空指针判断（注释说明这是有意的），转移后编译器可消除清理（`:183-207` 注释，z14 14.4 笔记） |
| R6 | 释放动作不得失败 | `dr_release_t`、`drmres_release_t` 返回 `void`（`include/linux/device/devres.h:19`、`include/drm/drm_managed.h:13`）；`DEFINE_CLASS` 的退出表达式没有返回值 | 类型层面强制 |
| R7 | 登记失败立即执行释放动作（`_or_reset` 才是唯一正确写法） | `__devm_add_action_or_reset`（`include/linux/device/devres.h:169-181`）；`__drmm_add_action`、`__drmm_add_action_or_reset` 带 `__must_check`（`include/drm/drm_managed.h:28,44`，`drmm_add_action_or_reset` 是 `:42` 起的宏）。`devm_add_action_or_reset(` 全树 972 处（重跑 `rg -o`） | `__must_check`（DRM 侧）；devm 侧不推荐裸 `devm_add_action` 只是评审惯例，未找到工具检查 |
| R8 | 可选资源用空对象，调用方不写判空；「不存在」与「出错」要区分，出错必须向上传播 | `clk_enable` 对 NULL 直接成功（`drivers/clk/clk.c:1394-1397`）；`include/linux/clk.h:626-631` 是 `devm_clk_get_optional` 的文档，把 NULL 称为哑时钟（`dummy clk`，`:630`） | `__must_check` 与评审，无专门规则 |
| R9 | 失败返回用统一入口，一行带上原因和日志 | `dev_err_probe(` 全树 7987 处（重跑 `rg -o`；笔记 z19 称归一化增长 21 倍，未复核） | 仅约定 |
| R10 | 已由作用域托管的资源，不得再手写释放（否则重复释放） | `scripts/coccinelle/free/devm_free.cocci`：查找对 `devm_` 分配的值调用标准释放函数，文件自述可信度为 Moderate，靠参数文本匹配，会有误报 | coccinelle 脚本（静态检查，已读文件头核实） |
| R11 | 业务落地新增：释放动作失败要记入补偿失败表，并且不能影响其余资源的释放 | 内核没有对应物 | **迁移新增** |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S09-scoped-resource.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S09-scoped-resource.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 设备驱动模型（devres） | `drivers/base/devres.c` | 各子系统的 `devm_*` 获取入口；自定义资源用 `devm_add_action_or_reset(dev, fn, data)` | `devm_` 开头的调用共 37145 处（重跑 `rg -o "devm_[a-z0-9_]+\("`，笔记 z19 的 36,569 口径不同）；`devm_kzalloc(` 7307 处 | `drivers/base/devres.c:496-508,517-537`；`include/linux/device/devres.h:169-181` |
| DRM 所有者对象 | `drivers/gpu/drm/drm_managed.c` | `drmm_kzalloc`、`drmm_add_action_or_reset`，作用域是 `drm_device` 的引用计数 | `drmm_kzalloc(` 110 处，对比 `devm_kzalloc(` 7307 处，仍是 DRM 局部做法 | `drivers/gpu/drm/drm_managed.c:21-38,65-81,118-163`；`drivers/gpu/drm/drm_drv.c:798-814,901-914` |
| 锁与调度、通用库（代码块作用域） | `include/linux/cleanup.h` | `DEFINE_FREE`、`DEFINE_CLASS`、`DEFINE_GUARD` 各一行配对声明，使用处写 `guard(...)`、`__free(...)` | `guard(` 5546、`scoped_guard(` 1755、`CLASS(` 465、`no_free_ptr(` 191（重跑 `rg -o`） | `include/linux/cleanup.h:210-230,279-303,396-446`；`include/linux/mutex.h:253`（`DEFINE_LOCK_GUARD_1(mutex, ...)`） |
| 内存分配（状态保存与恢复） | `include/linux/sched/mm.h` | `memalloc_nofs_save()` 返回旧标志，`memalloc_nofs_restore(flags)` 还原 | `memalloc_nofs_save(` 89 处（重跑 `rg -o`） | `include/linux/sched/mm.h:376-400` |
| 安全（凭证） | `include/linux/cred.h` | `DEFINE_CLASS(override_creds, ...)`、`DEFINE_CLASS(prepare_creds, ...)` | 2 个守卫 | `include/linux/cred.h:189-197,282-285` |
| Rust 内核抽象 | `rust/kernel/devres.rs`、`rust/pin-init/` | `Devres<T>`、驱动注册值 `Registration<T>`（drop 时注销） | `Devres<`/`Devres::new` 约 43 处 17 个文件（重跑 `rg -c`，口径含文档） | `rust/kernel/devres.rs:112`（`struct Devres`）、`:127`（`Devres::new`）、`:226`（`Devres::access`）；`rust/kernel/driver.rs:170-171`（`Registration`）、`:238`（`PinnedDrop for Registration`） |

### 最小真实示例
```c
// drivers/iio/adc/ad4134.c:439-446, 472（节选，中间行省略）
	rst = devm_reset_control_get_optional_exclusive_deasserted(dev, NULL);
	if (IS_ERR(rst))
		return dev_err_probe(dev, PTR_ERR(rst),
				     "failed to get and deassert reset\n");
	crc8_populate_msb(ad4134_spi_crc_table, AD4134_SPI_CRC_POLYNOM);
	st->regmap = devm_regmap_init(dev, NULL, st, &ad4134_regmap_config);
	if (IS_ERR(st->regmap))
		return dev_err_probe(dev, PTR_ERR(st->regmap),
				     "failed to initialize regmap");
	/* ... */
	return devm_iio_device_register(dev, indio_dev);
```
整个文件没有 `remove`（已用 `grep remove` 核实）。获取入口名字带 `devm_` 前缀和 `_deasserted`、`_optional` 后缀，每个失败点直接返回，没有任何标签、没有手写释放；最后一行把设备对外注册也登记成托管动作，所以对外发布永远是最后一步，释放时最先被撤。调用顺序（电源、时钟、复位、寄存器、对外注册）是样本归纳，在 `drivers/iio/adc/ad4134.c:346-472` 范围内可见（`:346` 是 `devm_regulator_bulk_get_enable`，`:472` 是 `devm_iio_device_register`）。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一种需要「用完要退」的资源（额度、库存、锁、临时文件） | 资源种类枚举里的一个常量，加一个获取入口，释放函数写在入口定义里，一种资源只有一个入口 |
| 「这些东西跟谁走」（一次请求、一个租户、一次事务） | 作用域对象的种类：请求作用域、租户作用域、事务作用域 |
| 「失败要全部退掉」 | 作用域结束时引擎按获取的逆序调用释放，业务代码不写 |
| 「成功后这个资源要留下来」（预占变成正式占用） | 显式的 `transfer(资源)` 调用，转移后引擎不再释放它 |
| 「这个依赖可有可无」 | 可选型入口，缺失时返回空对象，后续调用静默成功 |

### 落地草图
以下是示意，不是定稿 API。

```java
enum Res { QUOTA, STOCK, TEMP_FILE }

static final ScopeDef<OrderCtx> ORDER_SCOPE = ScopeDef.<OrderCtx>builder("order")
    .resource(Res.QUOTA,     (ctx, n) -> quota.reserve(ctx.tenant(), n),  quota::release)
    .resource(Res.STOCK,     (ctx, sku) -> stock.lock(sku, ctx.qty()),    stock::unlock)
    .resource(Res.TEMP_FILE, (ctx, name) -> files.create(name),           files::delete)
    .build();                          // 每个种类必须有释放函数；释放函数不得抛受检异常

Outcome<Order> o = ORDER_SCOPE.run(new OrderCtx(req), scope -> {
    Lease<?> q = scope.acquire(Res.QUOTA, req.amount());       // 获取同时登记释放
    for (String sku : req.skus()) scope.acquire(Res.STOCK, sku); // 数量由数据决定
    Order order = orders.create(req);
    return scope.transfer(q, order);   // 成功路径：显式交出，引擎不再释放 q；其余仍在作用域结束时释放
});                                    // 任一步抛异常：引擎逆序释放已获取的，返回失败结果
```

### 定义构建期应检查的规则
- 每个资源种类恰有一个获取入口，且带释放函数；重复定义同一种类就报错（R1，R6）。
- 释放函数的类型不允许受检异常、没有返回值（R6）；若业务确实有会失败的释放，必须在定义里声明「失败记入补偿失败表」（R11，迁移新增）。
- 作用域种类在定义里声明，资源种类声明自己允许挂在哪些作用域上：寿命比请求长的资源（如租户级配额）不能登记在请求作用域（R2，迁移新增为可检查项）。
- 同一个 `run` 的体内不允许出现手写的 `try/finally` 释放同一种资源（R3，只能靠静态检查或评审）。
- 转移之后再使用原句柄，运行期抛错（R5）。

### 典型场景
- **一次下单**：预占额度、锁多个库存行、生成临时对账文件；任何一步失败，已拿到的全部逆序退掉，成功时额度和库存转成正式占用。
- **租户级资源**：租户的专属队列、连接配额挂在租户作用域上，请求结束不释放，租户注销时才逆序释放。
- **临时切换身份**：以另一租户身份执行一段后台逻辑，离开代码块自动恢复原身份。

## 6. 与其它构形的关系
- **与 MyLuncher**：MyLuncher 的步骤失败只会记入 Context 并中止，没有补偿（`survey/z00-existing-shapes.md` 3.1 节）。S09 给它的 Context 加一条作用域链：步骤里每次获取就登记释放，整条责任链结束或中途失败时由引擎逆序释放。
- **与 statemachine**：状态机里一次迁移内的预占和释放可以用 S09，对象存活期间的持有（跨多次迁移）用「所有者对象」型作用域，对应 `drmm_` 的做法。
- **与 pipeliner**：单个数据批次处理中的临时资源（临时文件、连接）用 S09，管道本身的启停不用。
- **常一起用**：S08（外层固定流程、内层动态资源）；S15（发布放在最后一步）；S16（关闸排空时释放在途资源）；S26（额度记账的预占与退回）。
- **与 S08 的区别（最易混淆）**：S09 在获取资源的那一刻动态登记释放动作，绑在作用域上，作用域结束时逆序释放；S08 是静态声明的步骤表，每步写明「做」和「撤销」，引擎按表走。固定流程用 S08，数量不定的资源用 S09。S09 没有「按表倒着走来下线」的能力，也不能表达「步骤 3 失败但步骤 4 不需要撤销」这类按步骤区分的补偿；S08 不能表达「循环里申请 N 个」。
- **与 S10 的区别**：S10 先问各方能否参与，S09 直接获取，失败才释放。

## 7. 给 coding agent 的约束
**选型判据**：业务文档里出现「预占 / 锁定 / 申请 ……用完或失败要退」，并且数量由运行时数据决定，或释放时机取决于某个对象的寿命，选 S09。步骤清单固定且补偿各不相同，选 S08。

**生成代码时的硬规则**（每条都能写成检查）：
1. 每种资源只通过其唯一的获取入口获取；业务代码里不得出现手写的释放调用（检查：全仓搜索释放函数名，只允许出现在资源种类的定义处）。
2. 获取与登记在同一次调用里完成；不得先获取、后在别处登记（检查：构建期，入口签名只有一种）。
3. 不得在 `run` 体内混用手写 `try/finally` 释放和作用域释放（检查：静态规则）。
4. 声明与赋值在同一条语句，不得先声明为 `null` 再赋值（检查：静态规则；内核里这条没有机器检查，树内能找到违例）。
5. 成功路径上必须显式 `transfer`，不得依赖「正常返回就是成功」来跳过释放（检查：测试）。
6. 释放函数不得抛受检异常、不得返回错误；确需失败处理的写入补偿失败表（检查：类型）。
7. 资源登记的作用域必须不短于资源应有的寿命（检查：构建期的种类与作用域对照表）。

**验收办法**：对作用域内第 k 次获取之后注入失败，断言前 k 个资源按相反顺序各被释放一次；注入失败于登记本身，断言资源立刻被释放；注入失败于释放函数，断言其余释放仍然执行；成功路径断言被转移的资源没有被释放，其余被释放；对寿命长的资源，断言请求结束后仍在，租户注销后才被释放。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **选错作用域的检查**：内核里没有任何机器检查，`drmm_` 是靠人在设计时发现的（笔记 z11 11.8 的论述）。业务里的「种类与作用域对照表」是迁移新增，没有内核证据。
- **释放失败**：内核所有释放动作都不返回错误，业务落地的补偿失败表没有内核对应物。
- **分组**：devres 的分组（`devres_open_group` 等，笔记标注在 `drivers/base/devres.c:552`、`drivers/base/devres.c:613`、`drivers/base/devres.c:672`，独立核对确认依次是 `devres_open_group`、`devres_close_group`、`devres_release_group`）本卡没有回源核对，业务落地是否需要「嵌套作用域」未下结论。
- **规则的覆盖面**：规则 R3、R4 只在 `cleanup.h` 注释里，无机器检查；违例样本只核实了 `kernel/trace/ftrace.c:6723` 一处，344 处 `= NULL` 形式未逐一判定。
- **笔记计数未复核**：`dev_err_probe` 归一化增长 21 倍来自笔记 z19；`devm_clk_get_*`、`devm_regulator_*`、`devm_reset_*` 各变体计数为笔记数字，本卡只重跑了 `devm_clk_get_enabled(`。
- **Rust 部分**：17.2、17.8 条目只核对了行号存在（`rust/kernel/devres.rs:112` 的 `Devres`、`:127` 的 `new`、`:226` 的 `access`；`rust/kernel/driver.rs:170` 的 `pin_data`、`:238` 的 `PinnedDrop`），`Devres` 持有 `Arc<Revocable<T>>`（`rust/kernel/devres.rs:112` 起的字段），`Revocable` 的撤销语义、`pin_init!` 的撤销守卫（见 S08 卡）未再次通读；Rust 侧与 C 侧的释放顺序一致，靠的是语言规则（局部变量逆序析构），笔记标注为推断。
- **与笔记不一致之处**：(1) 笔记称 `devm_add_action_or_reset` 为 950 次（任务要点）或 972 行（z01 01.6），重跑 `rg -o` 得 972 次，以 972 为准；(2) 笔记 z01 称 devres「按注册逆序」释放，drmm 实现不同：头插加正向遍历，效果相同但机制不同；(3) 笔记 z09 09.4 把 `prepare_creds` 的守卫说成会 `abort_creds`，实际 `DEFINE_CLASS(prepare_creds, ...)` 的退出表达式是 `put_cred`（`include/linux/cred.h:282-285`），commit 之前离开作用域只是放掉副本，不是调用 `abort_creds`；(4) 笔记 z01 说 `drivers/iio/adc/ad4134.c:346-472` 是「完整的」托管 probe，实际 probe 在 `:410-473`，`:346-408` 是被它调用的两个辅助函数，并且 `ad4134_clock_select` 对 `xtal` 和 `clkin` 各重复获取了一次（`:388-390,395-397`，疑似笔误，与本构形无关）。
- **独立核对（2026-12-14）**：引用共 80 条；改写为完整路径 28 条；行号修正 0 条；说法按源码改写 2 条（`drivers/gpu/drm/drm_drv.c:798-814` 里的函数是 `devm_drm_dev_init` 与 `devm_drm_dev_init_release`，不是 `__devm_drm_dev_alloc`；`include/linux/clk.h:626-631` 的文档属于 `devm_clk_get_optional`，其中 `dummy clk` 指 NULL 时钟）；删除证据 0 条；补标识符 14 条；计数抽查 4 个、修正 0 个（`devm_clk_get_enabled(` 397、`no_free_ptr(` 191、`devm_` 开头调用 37473 对 37145、`__free(...) = NULL;` 344/191 均在 5% 内）。未能核实：regulator 可选型缺失返回错误一条（笔记）、`dev_err_probe` 归一化增长 21 倍（笔记）、Rust 侧逆序析构（推断）。
