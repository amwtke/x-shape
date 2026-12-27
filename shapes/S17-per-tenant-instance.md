# S17 每租户实例（Per-tenant Instance）

> **一句话**：每个模块登记「租户私有状态怎么建、怎么拆、占多大」；引擎为每个租户分配各模块的私有状态，新建时按登记顺序调 init、销毁时逆序调 exit，模块晚登记则由引擎对所有现存租户补调 init；模块只能通过租户句柄取自己的状态。
> **属于**：[X02 自注册与装配](X02-self-registration.md)｜**填补的空白**：生命周期｜**证据**：5 个独立子系统（网络命名空间、LSM、cgroup、命名空间总集、class 订阅），其中完整具备「登记、顺序建、逆序拆、补调」四件套的只有网络命名空间一处，置信度 中高
> **来源笔记**：z03 03.3；z18 18.1、18.3、18.5、18.6、18.11；z09 09.3；z01 01.12；z07「本分区特别问题的回答」（copy_process）

<!-- figure:begin -->
<img src="figures/S17-per-tenant-instance.svg" alt="S17 每租户实例" width="440">

**读图**：上面橙色的是只写一次的定义：这个模块在一个租户里要建什么、拆什么。下面每个框是一个租户，框里是照定义建出来的同一套东西，彼此隔离。右边虚线框是刚开出来的新租户，引擎正在按同一份定义给它建一套；状态不许放在框外面。
<!-- figure:end -->

## 1. 什么时候用
- 业务文档说「开通一个租户（店铺、组织、项目）时，各功能模块都要初始化自己的配置和数据」。
- 业务文档说「注销租户时各模块要清理自己的数据，而且要按和开通相反的顺序」。
- 业务文档说「后上线的新功能模块，要对已经存在的所有租户也生效（补开通）」。
- 业务文档说「每个租户的数据必须隔离，不能出现一个模块里存着所有租户的数据」。
- 业务文档说「开通到一半失败，已经开通好的模块要退回去」。
- 业务文档里模块清单会增长，且每个模块只关心自己的状态。

不适用：
- 各模块没有按租户分开的状态，只有全局配置：不需要此构形。
- 只是「开通有很多步，失败要回滚」，步骤不属于可增减的模块：用 S08 可逆步骤梯。
- 只想「某类对象出现或消失时通知订阅者」，没有引擎替模块分配状态：用 S20 事件通知链；但注意 S17 的「补调现存租户」与订阅的「回放已存在者」是同一思想的两种用法。
- 对象本身有上线、下线、发布的两段式要求：用 S15；S17 可嵌套在 S15 的创建阶段里。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎持有按登记顺序排列的模块登记表，登记和取消登记都在引擎的写锁下进行。
2. 登记时引擎校验声明（有大小必须有编号，反之亦然），分配该模块的编号，并保证租户句柄上的扩展点数组够长。
3. 新建租户：引擎按登记顺序，对每个模块先分配私有状态（按声明的大小，清零），挂到租户句柄的编号位置，再调模块的 init。
4. 任一模块 init 失败：引擎只清理该模块自己的分配，再对已经成功的模块按逆序执行拆除，整个租户创建失败。失败的那个模块的 exit 不会被调用。
5. 销毁租户：引擎先调所有模块的「预退出」，等在途读者走完一个宽限期，再按逆序调 exit，最后释放引擎分配的私有状态。
6. 模块在已有租户之后才登记：引擎对每个现存租户补调一遍分配加 init；任何一个租户失败，对已经成功的租户撤销，登记失败。
7. 模块取消登记：引擎对所有现存租户调 exit 并释放状态，回收编号。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 状态大小与编号 | 私有状态占多大，用什么编号取 | 有私有状态则必填 | 无大小则引擎不分配，模块自己管 | 登记时一次声明 |
| init | 建立本模块在该租户上的初始状态 | 否 | 缺省视为成功 | 新建租户或补调时，参数是租户句柄 |
| 预退出（pre_exit） | 先停掉对外入口，等在途读者走完 | 否 | 不做 | 销毁租户的第一阶段 |
| exit | 拆掉本模块在该租户上的状态 | 否 | 不做 | 逆序调用，参数是租户句柄（或一批租户） |

### 设计旋钮
- **状态由引擎分配还是模块自己分配**：网络命名空间由引擎按 `size` 分配并清零（`net/core/net_namespace.c:126-127`）；cgroup 控制器由模块自己在 `css_alloc` 里分配整个状态对象（`kernel/cgroup/cgroup.c:5802`）；LSM 只声明大小，引擎在对象上分配一块大 blob，各模块按偏移取自己那一段（`security/lsm_init.c:264-277`）。业务里选「引擎分配」，模块自己分配的话 exit 容易漏释放。
- **init 失败的回滚**：引擎逆序撤销已成功的模块（`out_undo` 调 `ops_undo_list`，`net/core/net_namespace.c:457-463`）；cgroup 在创建函数里用标签式回滚（`err_free_css`，`kernel/cgroup/cgroup.c:5833-5838`）；fork 里每个 `copy_semundo`、`copy_files` 等一个标签逆序回滚（`kernel/fork.c:2208-2232` 对应 `bad_fork_cleanup_security` 等在 `kernel/fork.c:2478-2535` 的 `bad_fork_cleanup_*`、`bad_fork_free` 标签）。
- **销毁能否批量**：`exit_batch` 让一批租户只等一个宽限期（`include/net/net_namespace.h:472-476` 注释）；cgroup 没有批量，逐个 css 走四阶段。
- **租户有无层级**：网络命名空间无层级；cgroup 与用户命名空间有父子，创建时沿链逐级记数、失败回退（`inc_ucount`，`kernel/ucount.c:214-236`）。
- **模块晚登记**：网络命名空间对现存租户补调 init 并带回滚（`__register_pernet_operations`，`net/core/net_namespace.c:1305-1331`）；LSM 只在启动期登记，没有晚登记；class 订阅会回放已存在的设备，但回放时忽略 `add_dev` 的返回值（`drivers/base/class.c:504-508`），失败不回滚。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 租户范围的数据不得放在模块全局变量里，只放引擎分配的私有状态；全局变量只允许存编号 | `ipgre_net_id` 只存编号，数据在 `struct ip_tunnel_net`（`net/ipv4/ip_gre.c:1085-1090`） | 仅约定；树里仍有违例的难度在于难以机器识别，本卡未排查 |
| R2 | 状态只经引擎给的访问器取，不自己保存指针 | `net_generic(net, id)`（`include/net/netns/generic.h:40`），头文件规则第 3、4 条（`:15-22`）禁止修改指针和长期持有 | 仅约定（注释规则） |
| R3 | 租户句柄显式传递，init、exit 的参数就是句柄 | `int (*init)(struct net *net)`、`void (*exit)(struct net *net)`（`include/net/net_namespace.h:483-485`）；LSM 访问器 `selinux_cred(cred)` 取 `cred->security + selinux_blob_sizes.lbs_cred`（`security/selinux/include/objsec.h:182-185`） | 类型：签名只给句柄 |
| R4 | 声明的编号与大小必须成对 | `register_pernet_operations` 里 `WARN_ON(!!ops->id ^ !!ops->size)` 并返回 `-EINVAL`（`net/core/net_namespace.c:1375-1381`）；`id`、`size` 为 `const` 成员（`include/net/net_namespace.h:489-490`） | 运行期检查加类型 |
| R5 | 创建时按登记顺序 init；失败时引擎逆序撤销已完成的模块，不由模块自己处理别的模块 | `setup_net` 顺序遍历并在失败时 `ops_undo_list`（`net/core/net_namespace.c:436-463`），`ops_undo_list` 用 `list_for_each_entry_continue_reverse`（`:219-256`）从失败项之前逆序走 | 引擎结构保证 |
| R6 | init 失败的模块自己只负责清理自己中途分配的东西；引擎不调它的 exit | `ops_init` 失败时置空扩展点并 `kfree` 分配的状态，不调 exit（`ops_init`，`net/core/net_namespace.c:120-152`）；`out_undo` 之后的注释写明只对「init 没有失败的」模块执行 exit（`net/core/net_namespace.c:458-459`） | 引擎结构保证；模块的 init 内部回滚仅约定 |
| R7 | exit 只处理 init 成功过的状态，但必须能处理 init 里已经创建了一半子对象的状态（init 成功不等于每个子项都就绪） | 笔记 18.3：cgroup 的 `offline_css` 对未上线的 css 直接返回（`kernel/cgroup/cgroup.c:5755-5763` 判断 `css_is_online`）；`css_create` 在 `online_css` 失败时跳过 offline，走 `err_list_del`/`err_free_css` 直接 free（`kernel/cgroup/cgroup.c:5833-5838`） | 引擎里的状态位判断；模块侧仅约定 |
| R8 | 销毁分阶段：先拦新入口，再等读者，再释放 | `ops_undo_list` 先 `pre_exit`，再 `synchronize_rcu`，再 `exit`，最后释放（`net/core/net_namespace.c:219-257`） | 引擎结构保证 |
| R9 | 模块晚登记时由引擎补调，失败整体撤销；模块自己不遍历现存租户 | `__register_pernet_operations` 对 `for_each_net` 调 `ops_init`，失败走 `out_undo`（`net/core/net_namespace.c:1305-1331`） | 引擎结构保证 |
| R10 | 登记和销毁并发安全由引擎的写锁保证，模块 init 之间可并行，共享资源模块自己加锁 | `pernet_ops_rwsem`（`net/core/net_namespace.c:59`）；`pernet_operations` 结构体上方注释，提到「register_pernet_subsys()」「register_pernet_device()」只在持写锁时调用（`include/net/net_namespace.h:461-471`） | lockdep，加注释 |
| R11 | 层级租户：创建时沿父链逐级计数，失败时已计数的部分原路退回 | `inc_ucount` 失败时从起点退到失败点（`kernel/ucount.c:214-236`） | 引擎结构保证 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S17-per-tenant-instance.md](examples/S17-per-tenant-instance.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络命名空间 | `net/core/net_namespace.c` | `struct pernet_operations`：`init`、`pre_exit`、`exit`、`exit_batch`、`exit_rtnl`、`id`、`size` | 183 个 .c 文件调用 `register_pernet_subsys/device`；定义约 200 处（独立核对：`rg -n "struct pernet_operations \w+ (__ro_after_init )?= \{" -g '*.c' .` 实测 200，原笔记 208，偏差 3.8%，在容许范围内） | `include/net/net_namespace.h:459-491`；`net/core/net_namespace.c:120、436、1305` |
| LSM | `security/lsm_init.c`、`security/security.c` | `struct lsm_blob_sizes`：每类对象（cred、file、inode、task 等）一个 `lbs_*` 大小；`lsm_blob_size_update` 汇总、`lsm_prepare` 回写偏移 | 启动期静态汇总，无晚登记，无 exit | `include/linux/lsm_hooks.h:104`；`lsm_blob_size_update`（`security/lsm_init.c:264-277`）；`lsm_prepare` 逐字段调用（`security/lsm_init.c:285-316`）；`blob_sizes`、`lsm_cred_alloc`（`security/security.c:82、208-210`） |
| cgroup | `kernel/cgroup/cgroup.c` | `struct cgroup_subsys`：`css_alloc`、`css_online`、`css_offline`、`css_released`、`css_free`、`css_killed` | `include/linux/cgroup_subsys.h` 里 `SUBSYS(` 16 行（部分受配置开关控制，笔记写 15） | `include/linux/cgroup-defs.h:773-779`；`kernel/cgroup/cgroup.c:5731、5755、5800-5838` |
| 命名空间总集 | `kernel/nsproxy.c`、`ipc/namespace.c` | `struct nsproxy` 持有 `uts_ns`、`ipc_ns` 等一组命名空间指针（`include/linux/nsproxy.h:32-42`）；`create_new_namespaces` 依次调 `copy_*` 系列；IPC 命名空间固定调 `msg_init_ns`、`sem_init_ns`、`shm_init_ns` | 固定清单，不可登记；`proc_ns_operations` 有 get、put、install、owner、get_parent 五个操作 | `include/linux/nsproxy.h:32-42`；`include/linux/proc_ns.h:17-25`；`msg_init_ns` 失败走 `fail_ipc`（`ipc/namespace.c:84-100`） |
| class 订阅 | `drivers/base/class.c` | `struct class_interface{add_dev, remove_dev}` | 独立核对：`rg -l "class_interface_register\(" .` 实测 12 个文件（笔记原写 14，偏差 16.7%，以实测为准） | `drivers/base/class.c:482-513`；`include/linux/device/class.h:215-221` |

### 最小真实示例
`net/ipv4/ip_gre.c:1085-1090`：一个模块的全部登记内容。
```c
static struct pernet_operations ipgre_net_ops = {
	.init = ipgre_init_net,        /* 新建租户时调，参数是租户句柄 */
	.exit_rtnl = ipgre_exit_rtnl,  /* 销毁租户时调，持全局锁下批量拆设备 */
	.id   = &ipgre_net_id,         /* 引擎回填编号，模块取状态用 */
	.size = sizeof(struct ip_tunnel_net), /* 引擎按此大小分配并清零 */
};
```
构形决定的是四项声明本身：编号加大小让引擎替模块分配，两个回调只收句柄。注：行内注释是本卡所加。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 租户（店铺、组织、项目） | 一个租户句柄对象（`TenantHandle`），所有模块回调都以它为参数 |
| 功能模块（计费、权限、通知、报表） | 一个模块定义：模块名常量加私有状态类型加 init、exit 两个函数 |
| 「开通时各模块要初始化的配置和数据」 | 模块的 init 函数，只写本模块的初始化 |
| 「注销时逆序清理」 | 引擎按登记逆序调各模块的 exit，业务不写顺序 |
| 「新模块上线后对老租户补开通」 | 引擎登记新模块时对所有现存租户补调 init |
| 「开通到一半失败要退回」 | 引擎对已成功的模块逆序调 exit；失败的模块 init 内部自己清理 |
| 模块的状态类型 | 登记时声明的类型键，取状态只用 `tenant.state(KEY)` |

### 落地草图
示意，不是定稿 API。
```java
public static final StateKey<BillingState> BILLING = StateKey.of("billing", BillingState.class);

ModuleDef billing = ModuleDef.builder("billing")
    .state(BILLING, ctx -> new BillingState(ctx.plan()))        // 引擎持有创建，状态放进租户句柄
    .init(ctx -> ctx.tenant().state(BILLING).openLedger(ctx))   // 只收句柄/Context
    .exit(ctx -> ctx.tenant().state(BILLING).closeLedger(ctx))  // 必须容忍 init 未完成
    .build();

TenantRegistry registry = TenantRegistry.builder()
    .register(billing)                  // 登记顺序即 init 顺序
    .register(permissions)
    .register(notifications)
    .build();                           // 检查：模块名唯一、状态键唯一、每个有 state 的模块声明了 exit

Tenant t = registry.open(TenantSpec.of("shop-42"));   // 顺序 init；失败时逆序 exit 已成功模块
registry.lateRegister(reporting);                    // 对现存租户补调 init，失败则撤销并拒绝登记
registry.close(t);                                   // 先停入口，再逆序 exit，再释放状态
```
### 定义构建期应检查的规则
- 模块名、状态键全局唯一；状态类型与键一致（R4）。
- 每个声明了状态的模块都有 exit（R5、R6，迁移新增）。
- 模块代码里不得有可变的租户范围静态字段（用静态检查或评审，对应 R1，迁移新增）。
- init、exit 的签名只含句柄和 Context（R3）。
- 登记完成后锁定登记表；运行期登记只能走 `lateRegister`（R9）。

### 典型场景
- **SaaS 开通租户**：计费、权限、通知、报表各登记一个模块；开通时按顺序建各自的配置和数据，注销时反向清理，保证报表先于计费退出。
- **新功能灰度上线**：新上「发票」模块，引擎对所有现存租户补开通，任一租户失败则整体撤销并报告，不留下一半租户有、一半没有的状态。
- **租户层级（集团与子公司）**：创建子租户时沿父链逐级占用额度，失败原路退回；与 S26 配合。

## 6. 与其它构形的关系
- **与 S15 两段式生命周期**：S15 管单个对象的「创建、发布、释放」只有一个出口；S17 管「一个对象上挂着很多模块的状态」。S17 的整个开通过程可作为 S15 的创建阶段，发布放在全部模块 init 成功之后。
- **与 S08 可逆步骤梯**：S08 的步骤清单由流程定义者写死；S17 的模块是登记进来的、可以晚加。S08 失败时撤销「当前位置之前」的步骤，S17 同理但撤销单位是模块。判别：步骤清单随功能模块增减，选 S17。
- **与 S09 作用域资源**：S09 把释放动作登记在获取点，作用域结束自动逆序执行；S17 的 exit 是模块级的、跨租户整个生命周期的。
- **与 S20 事件通知链**：订阅「某类对象的出现与消失」也会对已存在对象回放（z01 01.12），但订阅者自己管状态，回放时失败不回滚，所以不是 S17。
- **与 S26 层级配额记账**：租户有层级时创建用 S26 的逐级记账（ucount 即是）。
- **与三个已有仓库**：状态机与管道的 Context 对象可直接做租户句柄。S17 填补的是「谁来持有跨模块的生命周期」。
- **容易混淆**：模块里放一个 `Map<TenantId, State>` 全局表看似等价，但丢失了逆序销毁、补调、失败回滚，三者都得每个模块重写，这正是 S17 要禁止的写法。

## 7. 给 coding agent 的约束
**选型判据**：业务文档里出现「模块」加「租户（或类似的隔离单元）」加「开通与注销都要各模块参与」；有至少两个模块。

**硬规则**（每条可写成检查）：
1. 模块类里不得出现按租户存数据的静态可变字段、`Map<TenantId, ...>`（静态检查）。
2. 取模块状态只能经 `tenant.state(KEY)`，禁止把状态引用存入模块对象的字段（静态检查加评审）。
3. init 与 exit 的参数只有租户句柄或 Context，不得读取线程局部或全局的「当前租户」（禁用 ThreadLocal 的检查）。
4. 模块不得遍历「所有租户」做补调，补调由引擎做（搜索检查）。
5. 每个声明状态的模块必须声明 exit，且 exit 对「init 只做了一半」的状态幂等安全（测试：在 init 中途抛异常后调 exit）。
6. init 失败时，本模块自己清理本模块已创建的资源；引擎不会对它调 exit（测试）。
7. 开通顺序即登记顺序，业务代码不得依赖其它模块的内部状态；跨模块依赖用登记顺序表达。

**验收办法**：
- 注册 3 个模块，让第 2 个 init 抛错，断言第 1 个被调 exit 一次、第 2 个未被调 exit、第 3 个未被调 init、租户不存在。
- 在有 2 个现存租户时登记新模块，断言两个租户都被补调；让第二个租户失败，断言第一个被撤销、登记被拒绝。
- 注销租户，断言 exit 顺序与 init 顺序相反。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **对主 agent 要点的纠正**：
  1. 「init 失败时引擎逆序撤销已完成的模块；exit 必须能处理只初始化了一半的状态」：源码是前半句成立，后半句在网络命名空间里不成立。失败的模块不会被调 exit，引擎只释放它的状态并置空扩展点（`ops_init`，`net/core/net_namespace.c:120-152`；`out_undo`，`net/core/net_namespace.c:457-459`）；「exit 容忍半初始化」只在 cgroup 的 `offline_css` 状态位判断和 `css_create` 的 `err_free_css` 路径出现（`kernel/cgroup/cgroup.c:5755-5763、5833-5838`）。卡中 R6 与 R7 分开写，R7 的证据偏弱。
  2. 「模块在已有租户之后才登记，引擎替它补调 init」只有网络命名空间有完整实现；LSM 无晚登记；class 订阅会回放但忽略 `add_dev` 返回值，不回滚（`drivers/base/class.c:504-508`）；cgroup 控制器是编译期固定列表，不是登记；命名空间总集（nsproxy、IPC）是写死的清单（`ipc/namespace.c:84-100`）。所以「四件套」只有一个完整实例，复现性证据偏弱：卡头已如实写明。
  3. 「LSM blob 大小由 core 统一分配」属实，但是启动期静态汇总，并把偏移回写进各 LSM 自己的 `lbs_cred`、`lbs_file` 等字段（`lsm_prepare` 逐个调用 `lsm_blob_size_update`，`security/lsm_init.c:285-316`），核心仍是「模块声明大小，引擎分配」，没有 init、exit 回调。
  4. 「fork 逐个子系统复制」是固定清单，不是登记；逆序回滚用 `bad_fork_cleanup_security`、`bad_fork_free` 等标签（`kernel/fork.c:2478-2535`），顺序与 `copy_semundo`、`copy_files` 等的调用顺序（`kernel/fork.c:2208-2232`）一致，可作为「失败逆序回滚」的第二个实例，但不是 S17 的登记式引擎。
  5. cgroup 的状态由控制器自己分配（`css_alloc`），不是引擎分配；css 也不是在 cgroup 创建时对每个控制器都建，而是在控制器被启用时创建（`cgroup_apply_control_enable`，`kernel/cgroup/cgroup.c:3375`）。
  6. SUBSYS 条数本次数得 16 行（含受配置开关控制的），笔记写 15。
  7. IPC 命名空间销毁时 `sem_exit_ns`、`msg_exit_ns`、`shm_exit_ns`（`ipc/namespace.c:157-159`）与创建时 `msg`、`sem`、`shm` 的顺序不是严格逆序，说明「严格逆序」在内核里也并非处处成立，卡里的逆序规则是迁移时强化的约束，标为迁移新增。
- 笔记 18.6（`proc_ns_operations` 的五个操作）已核；18.11（SysV IPC ipcget 模板）本卡只作为「固定清单」的旁证，没有核对其行号；z07 笔记的 `copy_process` 论述只回源核对了 `copy_*` 与标签的行号。
- R1（全局变量不放租户数据）在内核里没有机器强制，且没有排查违例。
- 业务示意中的 `lateRegister`、`StateKey` 是迁移设计，内核里没有一一对应物。
- **网络命名空间「四件套」位置核对**：模块登记 `register_pernet_subsys`/`register_pernet_operations`（`net/core/net_namespace.c:1375-1381`）；按登记顺序建 `setup_net` 顺序遍历 `pernet_list`（`net/core/net_namespace.c:436-463`）；逆序拆 `ops_undo_list` 用 `list_for_each_entry_continue_reverse`（`net/core/net_namespace.c:219-256`）；对现存租户补调 init 是 `__register_pernet_operations` 里的 `for_each_net(net) { ops_init(...); }` 循环（`net/core/net_namespace.c:1305-1331`）。四件事都确认存在且在同一子系统内完整配套。其它实例里：cgroup 只有「顺序建、逆序拆」两件（控制器列表编译期固定，不是登记，也没有「对现存容器补建」，因为容器创建时统一遍历已启用控制器）；LSM 只有「登记大小」，没有顺序建/逆序拆/补调（无 exit）；class 订阅有「补调」（回放已存在设备）但无「登记大小、逆序拆」，且补调失败不回滚；命名空间总集（nsproxy/IPC）是写死顺序，不是登记。卡头「证据」一栏写「完整具备四件套的只有网络命名空间一处」与源码相符，未发现夸大。
- **独立核对（2026-12-14）**：引用共 58 条；改写为完整路径 0 条；行号修正 0 条；说法按源码改写 2 条（R7 证据从笼统的「cgroup 状态位」改写为具体的 `offline_css`/`css_create` 路径；`class_interface_register` 复现计数由笔记 14 改实测 12）；删除证据 0 条；补标识符 13 条；计数抽查 3 个（`register_pernet_subsys/device` 调用文件数、`class_interface_register` 文件数、`pernet_operations` 实例定义数）、修正 1 个（`class_interface_register` 12，原笔记 14，偏差 16.7%）。未能核实：R1 的违例排查、`copy_process` 之外的 fork 细节、`proc_ns_operations` 之外的 IPC 模板行号。
