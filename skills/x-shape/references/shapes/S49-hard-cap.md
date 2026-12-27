<!-- 由 tools/build_skill.py 从 shapes/S49-hard-cap.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S49-hard-cap.md -->

# S49 硬上限（Hard Cap）

> **一句话**：单次操作能有多大、多深、走多少步，事先定死一个数：边做边数，一超就整次作废并说清超了哪一项，不截断了接着做。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：—（S25、S26、S27 管的是长期挂着的生效值、跨请求的记账和排队的快慢，管不到「这一次操作自己最多花多少」）｜**证据**：内核 4 家（文件系统一家，含执行程序、路径查找、epoll、扩展属性；BPF 校验器；网络一家，含发包递归和 nftables；System V IPC）。「超了返回错误、这次不算数」各家一致，「边做边数」有三家（IPC 只在开头查一次）；把超了哪一项告诉调用方的只有 BPF（发包递归只往内核日志里写），把上限值一起写出来的没见到；「启动时校验配置值」内核里基本没有对应物。置信度 中
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring/x13/S49-hard-cap.md`、`archs/spring-cloud/x13/S49-input-size-cap.md`、`archs/spring-boot/x13/NEW-distinct-values-cap.md`；最后一页限的是长期累计的个数，不属于本卡，只借了几点做法，见第 8 节），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「批量代付一次最多 1000 笔」「导入文件最多 5 万行」，超了整批退回。
- 写「请求体、附件清单、请求头超过多少直接拒」。
- 写「审批条件表达式最多算 1 万步」「规则嵌套最多 10 层」。
- 写「组织架构展开最多 8 层」「转发链最多跳几次」，防止配成一个圈。
- 写「防止恶意输入把服务拖死、把内存撑爆」。
- 一次操作花多少由外面传进来的内容决定，做之前不一定看得出有多大。

**不适用的情况，以及容易混淆的构形**

- 很多次请求加起来的用量（部门额度、租户配额），做完要归还：用 **S26 层级配额记账**。本卡每次操作从零数起，做完这个数就扔了。
- 限单位时间几次：用 **S47 按键限速**。限同时在做几个：用 **S48 并发名额**。
- 上限本身由几方共同决定（风控、产品、客户取最严）：生效值用 **S25 约束聚合** 算，算出来交给本卡执行。
- 只是某个字段最长多少、取值范围：写在字段表里，用 **S28 声明式字段表**。本卡管整次操作的总量、层数、步数。
- 限的是时间（3 秒没回就算超时）：用 **S36 请求期限**。步数上限和期限常一起上，一个防算得多，一个防等得久。
- 长期只增不减的表最多记多少项（按来访地址统计，多出来的并到「其他」）：它跨请求累计，不归本卡。
- 内容必须收下、只是内存放不下：转磁盘暂存，另设一条更高的线，不是本卡的一超就拒。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 声明：上限在一处声明，有名字、有缺省。可配的在启动时校验（大于 0，没有「0 表示不限」）。
2. 开工前先查能预先知道的大小（对方声明的长度、个数、嵌套层数），超了直接拒，这时什么都还没分配、没改。
3. 做的过程中在最底层的必经点计数（字节、元素、层数、步数）。每次操作一个新的计数器，子操作和递归共用它。
4. 一超就停：给专门的错误，说明超了哪一项、上限多少。
5. 整次作废：做了一半的部分撤掉，不留半截结果；有副作用的处理排在全部通过之后。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 被限的操作 | 一次解析、一次求值、一次展开 | 是 | 无缺省 | 第 3 步，拿到引擎给的计数器 |
| 上限值 | 全局一个，或按调用方给 | 是 | 用引擎声明的缺省值；不许没有上限 | 第 1 步读入，第 2、3 步比较 |
| 预查项 | 开工前能知道的大小怎么取 | 否 | 跳过第 2 步，全靠第 3 步 | 动手之前；只读 |
| 超限时怎么回 | 回给对方什么错误 | 否 | 抛专门的超限错误 | 第 4 步 |

### 设计旋钮

- **超了怎么办**：内核里三种都有。
  - **拒绝**：执行程序的参数太长回 `-E2BIG`（`valid_arg_len`，`fs/exec.c:471-472`）；符号链接跳太多回 `-ELOOP`（`MAXSYMLINKS`，`fs/namei.c:1978-1979`）；写扩展属性的值超过 `XATTR_SIZE_MAX` 回 `-E2BIG`（`fs/xattr.c:616-617`）。用在「少做一点结果就是错的」时。
  - **拆开分几次**：块设备层遇到超过队列限制的读写，切下合限制的一段，剩下的重新提交（`bio_split_to_limits` 上面的注释，`block/blk-merge.c:471-476`）。用在「分几段做和一次做结果一样」、而且由框架负责把几段都做完时。
  - **截断，或者把上限压低了照做**：读写一次最多 `MAX_RW_COUNT`，超的部分直接砍掉（`count =  MAX_RW_COUNT`，`fs/read_write.c:569`、`:683`），返回实际字节数，调用方本来就要处理「没写完」。夹到上限（不报错，也不主动告诉对方压到了多少）：设发送缓冲超过 `sysctl_wmem_max` 时取上限值不报错（`min_t`，`net/core/sock.c:1341`），注释说这种参数只是提示（`hints`，`net/core/sock.c:1336-1340`）；读扩展属性时给的缓冲比上限大，缓冲大小夹到 `XATTR_SIZE_MAX`（`fs/xattr.c:772-773`），这里压的只是缓冲区，值本身不会被悄悄截短。
  - 业务缺省选拒绝。代付一千笔只付前八百笔，对方多半不知道。要拆分或截断，接口必须回「实际处理了多少」。
- **量什么**：字节（`XATTR_SIZE_MAX`）、个数（信号量一次最多 `sc_semopm` 个操作，`ipc/sem.c:2000`）、深度（`NFT_JUMP_STACK_SIZE`，`include/net/netfilter/nf_tables.h:21`）、步数（`BPF_COMPLEXITY_LIMIT_INSNS`，`include/linux/bpf.h:2259`）。
- **上限是一个还是按调用方**：多数全局一个。执行程序的参数总量跟着调用方的栈限制算（`bprm->rlim_stack.rlim_cur / 4`，`fs/exec.c:411`；另有写死的最高和保底值，`fs/exec.c:410`、`:416`）；`msg_ctlmax`、`sc_semopm` 每个 IPC 命名空间一份（比较时 `msgsz` 对 `msg_ctlmax`，`ipc/msg.c:859`；`nsops` 对 `sc_semopm`，`ipc/sem.c:2000`）。
- **能不能运行中调**：编译期常量改不了（`EP_MAX_NESTS`，`fs/eventpoll.c:94`）；`msgmax` 是可写的系统参数（`ipc/ipc_sysctl.c:110-116`）。
- **有特权的能不能超**：`SO_SNDBUFFORCE` 要 `CAP_NET_ADMIN`（`net/core/sock.c:1354-1355`），走它可以不受 `sysctl_wmem_max` 限；BPF 程序的长度上限有 `CAP_BPF` 时是一百万条，没有时是 `BPF_MAXINSNS`（`kernel/bpf/syscall.c:2932`）。开这个口子就单独给一个入口或权限，不要在原入口里悄悄放过。
- **对方声明的长度信不信**：内核按声明的长度拷贝（先比 `ctx->size` 再 `vmemdup_user`，`fs/xattr.c:616-619`），声明多少就只读多少，所以查声明值就够。业务里的流式请求体可以多发，声明值只能用来提前拒。

### 落地时要定的事

| 要定的事 | 各选项的后果 |
|---|---|
| 计数器放内存还是落盘 | 放内存（缺省该如此）：随这次操作生灭，重做时从零数。跨多次任务的长操作（分批导入）要落盘续数，否则每批单独过关、总量没人管；落盘续数时计数和进度要一步存（同一条记录、同一个事务），分开存的话中途停掉后要么总数超过上限，要么重做时同一批数两遍、把合法的内容拒掉；一旦落盘，它更接近 S26 |
| 进程中途没了，回来怎么办 | 全部通过才提交的：没有半截结果，整次重来。边做边提交的：前半已经生效，超限要靠 S08 可逆步骤梯倒着撤，进程崩溃要靠 S33 意图日志或对账补撤，代价大得多。任务重试要定「超限」不重试，同样的输入只会再超一次 |
| 和数据库事务什么关系 | 整次放在一个事务里：超限抛错即回滚，最省事，但长事务占锁。先全部解析校验、再开事务写：事务短，要求内容装得进内存。分批提交：违背「整次作废」，必须先写暂存表，全部通过后一次切换 |
| 多个实例同时跑 | 计数各数各的，不用协调。要注意配置：各实例上限不一致时，同一请求换一台就结果不同；灰度调小上限期间尤其明显 |
| 调小上限时，存量数据已经超了 | 只管新操作：旧单据以后再编辑会突然保存不了。给旧数据放行：要能区分新旧。上线前先按新上限扫一遍存量 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 上限是一个有名字的量，一处声明，各处引用同一个名字；等于上限算过还是算超要定清楚 | `MAXSYMLINKS`（`include/linux/namei.h:14`）路径跳转和自动挂载共用（`fs/namei.c:1557`、`:1978`）；nftables 的 `NFT_JUMP_STACK_SIZE` 同时定验证时的层数（`net/netfilter/nf_tables_api.c:4098`）和运行时跳转栈的长度（`net/netfilter/nf_tables_core.c:258`） | nftables 有 `BUILD_BUG_ON(NFT_JUMP_STACK_SIZE > 255)`（`net/netfilter/nf_tables_api.c:4097`）；其余仅约定 |
| R2 | 能预先知道的大小先查，再分配内存、再动手 | 扩展属性先比大小再 `vmemdup_user`（`fs/xattr.c:616-619`）；信号量先比 `nsops`，超了就不再分配数组、不拷用户数据（`ipc/sem.c:2231-2232`、`:2237`、`:2242`）；执行程序先 `bprm_stack_limits` 再拷字符串（`fs/exec.c:1813-1822`） | 仅靠代码顺序 |
| R3 | 计数放在绕不过去的必经点 | 每跟一个链接都要过 `reserve_stack`（`fs/namei.c:2020`），计数在它开头（`fs/namei.c:1978`）；BPF 在主循环里每处理一条指令 `++env->insn_processed`（`kernel/bpf/verifier.c:21271`）；每拷一个参数字符串挪 `bprm->p` 后立刻查 `bprm_hit_stack_limit`（`fs/exec.c:477-478`） | 仅靠结构。nftables 的层数要表达式自己加，见第 8 节 |
| R4 | 一次操作一个计数器，子操作和递归共用 | 嵌套的路径查找接着外层的 `total_link_count` 数，退出时写回（`fs/namei.c:762`、`:784`）；BPF 主程序和子程序的校验记在同一个 `env`（`do_check_main`、`do_check_subprogs`，`kernel/bpf/verifier.c:26100-26101`）；nftables 递归传同一个 `ctx`，进出时 `level++`、`level--`（`net/netfilter/nft_immediate.c:262-266`） | 仅约定 |
| R5 | 超了返回专门的错误，和业务上的「不满足」分得开 | `-E2BIG`（`fs/exec.c:470`）、`-ELOOP`（`fs/namei.c:1979`）、`-EMLINK`（`net/netfilter/nf_tables_api.c:4099`）、`-ENETDOWN`（`net/core/dev.c:4880`） | 返回值。错误码常兼指别的原因：`-ELOOP` 也用于不许跟链接（`fs/namei.c:2039`）；消息超过 `msg_ctlmax` 回的是和其他参数错误一样的 `-EINVAL`（`ipc/msg.c:859-860`） |
| R6 | 超限就整次作废，不留半截结果 | 执行程序此时还没过 `point_of_no_return`（`fs/exec.c:1112`），旧程序原样继续；BPF 校验失败跳到 `free_used_maps`，程序装不进去（`kernel/bpf/syscall.c:3089-3091`）；nftables 提交时验证不过返回 `-EAGAIN`，整批撤销后重放以定位出错的那条（`net/netfilter/nfnetlink.c:569-579`） | 返回值；错误路径靠各家自己写对 |
| R7 | 对外有影响的动作排在检查全部通过之后 | epoll 在 `ep_loop_check`（`fs/eventpoll.c:2324`）通过后才往下插入；nftables 提交时先 `nf_tables_validate`（`net/netfilter/nf_tables_api.c:10827`）后下发硬件 `nft_flow_rule_offload_commit`（`net/netfilter/nf_tables_api.c:10832`） | 仅靠代码顺序 |
| R8 | 超限要留下能查的记录：超了哪一项、上限多少、超限次数 | BPF 往校验日志写处理了多少条（`BPF program is too large`，`kernel/bpf/verifier.c:21272-21274`）和栈有多深（`kernel/bpf/verifier.c:6801`）；发包递归超限打限速日志（`net_crit_ratelimited`，`net/core/dev.c:4878`）。这几处都没把上限值写出来，也没有专门数超限次数 | 仅约定；多数只回一个错误码，**业务侧按迁移新增补齐**，依据 `archs/spring-cloud/x13/S49-input-size-cap.md`（说清超了哪一项）、`archs/spring-boot/x13/NEW-distinct-values-cap.md`（超限计数、不写超限值） |
| R9 | 上限可配时启动校验大于 0，没有「0 表示不限」 | 内核里没有对应做法：可写的 `msgmax` 只限了取值范围（`SYSCTL_ZERO` 到 `SYSCTL_INT_MAX`，`ipc/ipc_sysctl.c:115-116`），0 的意思是带内容的消息一律不收 | **迁移新增**，依据 `archs/spring/x13/S49-hard-cap.md`、`archs/spring-cloud/x13/S49-input-size-cap.md`。检查：配 0 启动失败 |
| R10 | 对方声明的长度只用来提前拒，实际读到的照样数；不先整个读进内存再量 | 内核按声明长度拷贝，不存在多发 | **迁移新增**，依据 `archs/spring-cloud/x13/S49-input-size-cap.md`。检查：喂一个不结束的输入，在上限处停下 |
| R11 | 超限不能被调用方当成「条件不成立」「没匹配上」继续往下走 | 内核用负错误码区分，没有专门机制 | **迁移新增**，依据 `archs/spring/x13/S49-hard-cap.md`。检查：超限的单子停在原状态 |
| R12 | 每个集合各算各的上限之外，嵌套结构另设总个数和层数 | 相近的只见执行程序：单串长度之外另限总字节（`fs/exec.c:471-479`）；嵌套集合的总数没见对应做法 | **迁移新增**，依据 `archs/spring-cloud/x13/S49-input-size-cap.md`。检查：很多个小清单加起来超总数时被拒 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S49-hard-cap.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S49-hard-cap.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 文件系统：执行程序 | `do_execveat_common` 里先 `count`（`fs/exec.c:1803`）后 `copy_strings`（`fs/exec.c:1822`） | 调用方的栈限制决定总量上限 | 三道：个数、单串长度、总字节 | 预查 `bprm_stack_limits`（`fs/exec.c:1813`），边拷边查 `bprm_hit_stack_limit`（`fs/exec.c:478`） |
| 文件系统：路径查找、epoll、扩展属性 | `reserve_stack`（`fs/namei.c:1976`）、`ep_loop_check`（`fs/eventpoll.c:2137`）、`setxattr_copy`（`fs/xattr.c:604`） | 没有，流程都在核心里 | 上限都写死在代码里 | `-ELOOP`（`fs/eventpoll.c:2323`）、层数 `depth > EP_MAX_NESTS`（`fs/eventpoll.c:2087`） |
| BPF 校验器 | `do_check`（`kernel/bpf/verifier.c:21244`） | 用户交来的程序本身 | 步数、调用层数、栈字节、待走分支数 | `MAX_CALL_FRAMES`（`kernel/bpf/verifier.c:10647`）、`MAX_BPF_STACK`（`:6800`）、`BPF_COMPLEXITY_LIMIT_JMP_SEQ`（`:2151`） |
| 网络：nftables | `nft_chain_validate`（`net/netfilter/nf_tables_api.c:4091`） | 表达式的 `validate`（`include/net/netfilter/nf_tables.h:976`） | 跳转层数 | `nft_immediate_validate`、`nft_lookup_validate` 带着层数递归回来 |
| 网络：发包递归 | `__dev_queue_xmit` 里查 `dev_xmit_recursion`（`net/core/dev.c:4841`） | 虚拟设备的发送函数 | `rg -n 'dev_xmit_recursion\(\)' --glob '*.c' net drivers` 得 7 处调用 | `XMIT_RECURSION_LIMIT` 为 8（`include/linux/netdevice.h:3580`），超了丢包 |
| System V IPC | `semtimedop`、`msgsnd` 的入口 | 命名空间配置的上限值 | 个数、字节各一处 | `ipc/sem.c:2231`、`ipc/msg.c:859` |

**各家走到哪几步**（第 1 到 5 步）：执行程序 2、3、5 齐全，第 1 步只有声明（总量跟栈限制走，没有启动校验），第 4 步只回错误码。路径查找有 3、5，没有 2。epoll 的层数和成环检查放在插入之前（2、3、5）；另一道唤醒路径数的上限要插进去以后才数，超了再摘掉（`reverse_path_check`，`fs/eventpoll.c:1628-1630`）。扩展属性和 IPC 只有 2（开头一次查完，没有边做边数），IPC 的上限可配。BPF 有 2、3、5，第 4 步是唯一把原因带回给调用方的；上限是常量。nftables 有 3、5。发包递归只有 3 和丢掉当前这个包：之前各层已经做过的计数等不撤。**没有一家五步走全。**

**怎么数独立子系统**：同一代码库目录只算一家的口径下，执行程序、路径查找、epoll、扩展属性合成「文件系统」一家，nftables 和发包递归合成「网络」一家，加上 BPF、IPC，共 4 家。

### 最小真实示例

BPF 校验器用 `insn_processed` 数步数（`kernel/bpf/verifier.c:21271`），在主循环开头，每处理一条指令过一次：

```c
if (++env->insn_processed > BPF_COMPLEXITY_LIMIT_INSNS) {
	verbose(env,
		"BPF program is too large. Processed %d insn\n",
		env->insn_processed);
	return -E2BIG;
}
```

由构形决定的：计数器在每次装载新建的 `env` 里；比较和递增是同一句；超了记下数到多少、返回专门的错误，整个程序作废。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「一次最多 1000 笔」 | 一个有名字的上限，启动时读配置并校验 |
| 「超过直接拒」 | 专门的超限异常，带项目名、上限值 |
| 「嵌套最多几层」「最多算几步」 | 每次操作新建的计数器，递归时传同一个对象 |
| 「超了整批退回」 | 全部通过后才写库、才调外部 |
| 「大客户可以多传」 | 上限按调用方取值，仍然有限 |
| 「单号清单最长、总条数、总大小」 | 几项分别声明，一个计数器里几个字段 |

### 落地草图

示意，不是定稿 API；Java 只是举例。

```java
Bounded<PayBatch> payout = Bounded.<PayBatch>builder("批量代付")
    .limit(Limit.ITEMS, config.getInt("payout.max-items", 1000))
    .limit(Limit.BYTES, config.getInt("payout.max-bytes", 1 << 20))
    .precheck(req -> req.declaredLength(), Limit.BYTES)   // 只用来提前拒
    .parse((ctx, in) -> {                                 // 引擎给的输入流自己数字节
        PayBatch batch = new PayBatch();
        while (in.hasNext()) {
            ctx.count(Limit.ITEMS);                       // 超了在这里抛
            batch.add(in.next());
        }
        return batch;
    })
    .build();                                             // 上限不大于 0 在此抛异常

PayBatch batch = payout.run(request);    // 超限抛 LimitExceeded(项目, 上限)
payments.submit(batch);                  // 副作用排在整份解析通过之后
```

### 定义构建期应检查的规则

- 每个上限都大于 0；没有「不限」的写法（R1、R9）。
- 声明了计数项的操作，至少有一处计数；一项都没声明上限的定义不接受。
- 递归类操作只能经引擎递归，扩展点拿不到「新建计数器」的方法（R3、R4）。
- 超限异常不继承业务上「条件不满足」那一类异常（R11）。

### 典型场景

- 批量代付：笔数和字节两个上限，超一笔整批退回，回应里写明是笔数超了、上限 1000。
- 管理员自定义审批条件：表达式嵌套层数开工前查，求值步数边走边数，超了判这次求值失败，单子停在原状态。
- 组织架构按上级链查审批人：最多走 20 层，超了报配置错误，不拿走到的最后一个人顶替。

## 6. 与其它构形的关系

- **S26 层级配额记账**：S26 的数跨请求累计、按层级记、要归还；本卡的数只活一次操作。两者可以叠加：单笔有硬上限，累计有额度。
- **S25 约束聚合**：算出「上限是多少」；本卡负责数和拒。
- **S27 双水位背压**：超过线让上游慢下来，内容还收；本卡超过线这次就作废。
- **S28 声明式字段表**：单个字段的长度和范围写在表里；整次的总量、层数、步数归本卡。
- **S36 请求期限**：限时间。数步数能在期限之前就停住纯计算的死循环。
- **S47、S48**：限频率、限在场个数，都不看单次有多大。
- **S11 校验后原子提交**：本卡第 5 步「全部通过才生效」就用它的做法。

## 7. 给 coding agent 的约束

**选型判据**：一次操作花多少（条数、层数、步数、字节）由外部输入决定，而且需要「超过某个数就当这次没发生」。限的是多次加起来的量时不用它。

**硬规则**

1. 每个外部决定大小的维度都有一个有名字的上限，没有「0 表示不限」，启动时校验大于 0。
2. 能预先知道的大小先查；对方声明的长度只用来提前拒，实际读到的照样数。
3. 计数放在最底层的必经点，不只放在入口函数。
4. 计数器每次操作新建；子操作和递归传同一个对象。
5. 超限抛专门的异常，带项目名和上限值；调用方不许把它吞成默认值或「不匹配」。
6. 缺省拒绝。要截断或拆分，需求里写明了才做，并回给对方实际处理了多少。
7. 写库、发消息、调外部排在全部通过之后。
8. 超限有计数可查；日志和回应里不写超限的那段内容本身。
9. 任务重试遇到超限不重试。

**验收办法**

- 恰好等于上限能过，多一个被拒；回应里有项目名和上限。
- 喂一个永远不结束的输入，能在上限处停下，内存不持续涨。
- 不声明长度或少声明，超大内容仍被拒。
- 构造深嵌套和很多个小清单，断言层数和总数上限起作用。
- 最后一项超限时，库里没有新记录，外部接口没被调用。
- 连续跑两次接近上限的正常请求都能过（计数器没复用）。
- 配 0 或负数，启动失败。
- 超限一次，超限计数加一；日志和回应里查不到超限的那段内容。任务重试不再重跑它。

## 8. 遗留问题

- **固定流程没有一家走全**：见第 4 节。第 1 步的启动校验、第 4 步的「说清超了哪一项」主要靠业务侧例子页支撑；内核能证明的是先查、边数、超了整次不算数。
- **R4 在发包递归上形态不同**：那里的计数挂在 CPU（实时内核挂在任务）上（`softnet_data.xmit.recursion`，`include/linux/netdevice.h:3590`；`net_xmit.recursion`，`:3611`），数的是当前调用栈有几层，几个入口共用，不是「每次操作新建」。
- **R3 在 nftables 上靠约定**：层数由做跳转的表达式自己加，注释写明 `callers that do so must increment ctx->level`（`net/netfilter/nf_tables_api.c:4122`）；运行时另有一道 `WARN_ON_ONCE(stackptr >= NFT_JUMP_STACK_SIZE)` 兜底（`net/netfilter/nf_tables_core.c:317`）。
- **来源页里有一页不完全属于本卡**：`archs/spring-boot/x13/NEW-distinct-values-cap.md` 限的是长期累计的不同取值个数，超了归到「其他」，按本卡的分界不算硬上限；只借了它「启动校验、超限计数、不写超限值」几点。
- **没有读的**：`dev_xmit_recursion` 在 lwtunnel、BPF 重定向里的几处只看了入口；io_uring、overlayfs 层数、命名空间嵌套层数等可能相关，没读。
- 业务侧 `Bounded` 是示意，未编译。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 19 处，其中 6 处是错（信号量预查引了分配内存之后的那一行；超限补撤指错了卡；「截断」一栏把不告知对方的夹值也说成会告知；epoll 的检查说成全在插入之前；走读页两处：跳基础链不是和层数检查同一句、收包兜底拦不到 goto），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X13](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md) 为本卡加了 18 条检查，查出的 1 处已回写：落盘续数时计数和进度要一步存（第 2 节落地表第 1 行）。没有建模的：嵌套层数、字节数和内存占用、几项上限并存、存量数据超限。
