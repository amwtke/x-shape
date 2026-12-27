<!-- 由 tools/build_skill.py 从 shapes/S04-claim-chain.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S04-claim-chain.md -->

# S04 认领链（Claim Chain）

> **一句话**：一串有顺序的候选者，引擎逐个问「这是不是你的」，第一个认领的胜出并负责到底；没人认领由引擎统一处理。
> **属于**：[X01 插件](X01-plugin.md)｜**填补的空白**：—（与 MyLuncher 的责任链不同，见第 6 节）｜**证据**：6 个独立子系统（块设备分区、可执行格式、ACPI 设备绑定、内核密钥解析、x86 启动探测、调度类），置信度 高
> **来源笔记**：z21 21.11；z07 7.7、概览表 7.11；z06 06.1、特别问题 4；z20 20.13；z08 08.13、种子假设核对第 18 行

## 1. 什么时候用

- 业务文档写「收到文件后自动识别是哪种格式，再交给对应的解析器」。
- 写「先试 A，A 不适用再试 B，B 也不行再试 C」，并且 A、B、C 各自能独立判断「这单是不是我管」。
- 写「有多个处理器，谁能处理谁接」，而且同一个输入最终只由一个处理器负责。
- 写「按优先级匹配，命中第一个就停」，但每个候选的判断条件是代码逻辑，不是一张字段对比表。
- 写「所有候选都不认识时，统一回复无法识别，并记一笔」。
- 候选者会随着新增业务一个一个加进来，旧候选不应该为此修改。

**不适用的情况，以及容易混淆的构形**

- 要在同一个目标下换更贵的手段（先重试，再换通道，再转人工）：用 **S12 升级阶梯**。S04 回答「谁来处理」，候选者只答是不是自己的；S12 回答「怎么解决」，每一级都真的动手去解决同一个问题。
- 每一步都要做、只是有先后：这是 MyLuncher 的顺序步骤，不是 S04。
- 输入里已经带着明确的类型字段，按字段值直接找实现：用 **S02 注册与匹配表**，不需要逐个试探。
- 所有模块都要看到这个事件、各自表态后合并：用 **S22 钩子点与裁决栈** 或 **S20 事件通知链**。S04 的认领者只有一个。
- 候选之间要按得分择优、而不是第一个就停：仍属 S04，取「择优」旋钮，见第 2 节。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 引擎持有候选序列，顺序在一处声明（表内位置、优先级数字或链接顺序）。
2. 引擎做进入前的统一准备：例如可执行格式链先做通用预检，分区链在每个候选前清空草稿区（`memset(state->parts, ...)`，`block/partitions/core.c:141`）。
3. 按顺序取下一个候选，调用它的一个判定函数，只传入「待判定对象」。
4. 判定函数只能给三种回答之一：**认领**、**不是我的**、**是我的但出错了**。
5. 引擎按回答分流：认领则停止遍历并返回；不是我的则取下一个；出错则按「出错语义」旋钮处理（立即停止，或记下后继续）。
6. 如果设了不可回头点，一旦越过，之后任何失败都不再交给下一个候选，直接走终局处理。
7. 遍历完没有人认领：由引擎统一给出结果（报「无法识别」、走缺省处理或直接断言不可能），并留下可观测记录。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 判定函数 | 看待判定对象，回答三选一；认领时同时完成工作或交出结果 | 是 | 无缺省；缺判定函数的候选，引擎跳过（`probe` 为空时跳过，`arch/x86/kernel/apic/probe_64.c:24`） | 引擎调用，入参是待判定对象和草稿区 |
| 候选在序列里的位置 | 表内下标、优先级或链接位置 | 是 | 无缺省；同位置冲突应在构建期拒绝 | 声明期，不在运行期 |
| 返回码约定 | 哪个值表示「不是我的」，必须专属 | 是（构形级） | 无 | 全链统一，只写一处 |
| 无人认领处理 | 都不认领时的结果和记录 | 是 | 可退化为返回「未识别」错误码 | 引擎在遍历结束后调用 |
| 不可回头点标记 | 候选通过它宣布「我已有不可撤销的副作用」 | 否 | 无标记则任何非「不是我的」回答都终止遍历 | 候选在判定函数内部调用引擎提供的接口 |

### 设计旋钮

1. **顺序的来源**：数组下标（`check_part[]`，`block/partitions/core.c:16`）；链表头插或尾插两种登记（`__register_binfmt` 的 `list_add` 与 `list_add_tail`，`fs/exec.c:91-99`；`misc_format` 用头插 `insert_binfmt`，`fs/binfmt_misc.c:1034`）；链接脚本里段的排列（调度类，`SCHED_DATA` 在 `include/asm-generic/vmlinux.lds.h:153-162`）；Makefile 里的目标文件顺序（x86 APIC，只靠注释约束）；探测时算出的优先级数（hypervisor）。
2. **判定语义**：首个认领即停（apic、分区、可执行格式）；一直试到回答不是「不是我的」为止（密钥解析器，`crypto/asymmetric_keys/asymmetric_type.c:411-421`，`-EBADMSG` 是「不是我的」）；全部探测后取优先级最大者，同分取先者（`detect_hypervisor_vendor` 的 `pri > max_pri`，`arch/x86/kernel/cpu/hypervisor.c:64-85`，严格 `>`）。
3. **出错语义**：认领者出错立即终止（可执行格式、ACPI、密钥解析）；或记下错误、继续问后面的候选，最终没人认领时才把记下的错误报出去（分区链，`err = res` 在 `block/partitions/core.c:143-150`，`res = err` 在 `:163-165`）。
4. **不可回头点**：有（可执行格式，`bprm->point_of_no_return`，`fs/exec.c:1668`）或没有（其余）。
5. **无人认领的缺省行为**：返回「不认识」（可执行格式，`return -ENOEXEC`，`fs/exec.c:1675`）；返回空结果（分区链，`ERR_PTR(res)` 在 `res` 为 0 时即 NULL，`block/partitions/core.c:174`）；断言不可能（调度类，`BUG()`，`kernel/sched/core.c:5963`，空闲类必定认领）；统计后限流（共享中断，见第 4 节变体）。
6. **候选是静态表还是可注册**：静态 `const` 数组（分区）；运行期注册（可执行格式、密钥解析器、ACPI 处理器）。可注册的要处理去重（解析器按名字，重复返回 `-EEXIST`，`crypto/asymmetric_keys/asymmetric_type.c:627-652`，已核对）。
7. **是否有「重新进入」**：某候选认领后可以把对象改写、交回引擎重新遍历（脚本解释器重写，深度上限 `fs/exec.c:1693` 的 `depth > 5`）。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 「不是我的」必须无副作用；有副作用的动作只能在认领之后做 | `fs/exec.c:1085-1090` 的注释把 `begin_new_exec` 定为不可回头点；分区链每个候选前由引擎清空草稿区，防止上一个候选的残留（`memset(state->parts, ...)`，`block/partitions/core.c:141`） | 分区链由引擎清理草稿区（机器强制）；可执行格式靠约定，没有静态检查「提交前无副作用」 |
| R2 | 返回码必须能区分「不是我的」「认领」「是我的但出错」，「不是我的」的值专属 | `fs/exec.c:1668` 只有 `-ENOEXEC` 才继续；`crypto/asymmetric_keys/asymmetric_type.c:416` 只有 `-EBADMSG` 才继续；ACPI `ret > 0` 接管、`0` 不是我、`<0` 出错（`handler->attach` 的返回值，`drivers/acpi/scan.c:2324-2330`） | 引擎里按返回码分流；码值本身仅约定。违例：`fs/binfmt_elf.c:746-820` 的属性解析在文件内容损坏时返回 `-ENOEXEC`，这是「是我的但坏了」被当成「不是我的」，会让遍历继续（`:994` 的 `parse_elf_properties` 调用，`:996-997` 的 `goto out_free_dentry` 把该返回值向外传播） |
| R3 | 候选只看到待判定对象，不引用其它候选，也不依赖前一个候选的副作用 | `z20 20.13` 不变式 3；分区、APIC、解析器的判定函数入参只有对象 | 仅约定 |
| R4 | 顺序只在一处声明；认领条件重叠的候选，在声明处用注释写明为什么排在前面 | `block/partitions/core.c:51、57`（`efi_partition`、`ldm_partition` 旁的 「this must come before msdos」）、`:31-35` 的注释（说明 `msdos` 之前要放哪些格式）；`arch/x86/include/asm/apic.h:348-351` 把顺序托付给 Makefile（`.apicdrivers` 段） | 数组或链接脚本本身即声明；调度类另有启动期断言（`BUG_ON(!sched_class_above(...))`，`kernel/sched/core.c:8605-8611`）。重叠候选的注释仅约定；APIC 的顺序无机器检查 |
| R5 | 没人认领的结果由引擎统一处理，且可观测 | `fs/exec.c:1675` 统一 `-ENOEXEC`；分区链无人认领且无读盘错误时静默返回 `ERR_PTR(0)`，只有读盘出错才在 `block/partitions/core.c:166-170` 打印 `unable to read partition table`（所以分区链不满足「可观测」，是本规则的反例）；调度类 `BUG()` 在 `kernel/sched/core.c:5963`；共享中断 `kernel/irq/spurious.c:334-379` 的 `IRQ_NONE` 分支计数无人应答 | 引擎里单点实现；调度类的断言是运行时机器强制；分区链的日志只覆盖出错，其余仅约定 |
| R6 | 认领后失败不再回头给下一个候选（设了不可回头点时）；越过后失败只能走终局 | `fs/exec.c:1668`（`point_of_no_return` 为真则直接返回）；`:1768-1769` 越过后失败强制终止进程 | 运行期位 `bprm->point_of_no_return`（`include/linux/binfmts.h:45`）；候选必须先验证、后提交（笔记所述，无静态检查） |
| R7 | 能「改写后重新遍历」的链必须有深度上限 | `fs/exec.c:1693` 超过 5 层返回 `-ELOOP`（注释写 4 层，代码是 `> 5`，二者不一致，不影响结论） | 引擎里的计数 |
| R8 | 候选序列在启动或构建期锁定；运行期注册要去重 | 解析器注册时按名字去重（`register_asymmetric_key_parser`，`crypto/asymmetric_keys/asymmetric_type.c:627-652`）；可执行格式注册无去重，只有头插/尾插两个入口（`__register_binfmt` 的 `insert` 参数，`fs/exec.c:91-99`） | 去重有；格式链仅约定 |
| R9 | 出错语义在链上统一选一种，不允许候选自己决定停不停 | 分区链「记下继续」（`err = res`，`block/partitions/core.c:143-150`）与可执行格式「立即停」是两种整链策略，都在引擎里 | 引擎里单点实现 |
| R10（迁移新增） | 认领结果必须带上「是哪个候选认领的」，写进日志或返回对象 | 内核里调度类、格式链没有集中记录（分区链认领成功时只打印分区表，`printk` 在 `block/partitions/core.c:154`），无对应物 | 迁移新增，build 期不可查，靠测试 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S04-claim-chain.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S04-claim-chain.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 块设备分区识别 | `block/partitions/core.c:118-173` 的 `check_partition` | `check_part[]` 里的解析函数，返回 `>0` 认领、`0` 不是我、`<0` 读盘出错（记下继续） | 数组 20 项（条件编译，`rg` 复核） | `block/partitions/core.c:16-89, 139-151` |
| 可执行格式 | `fs/exec.c:1645-1676` 的 `search_binary_handler` | `struct linux_binfmt` 的 `load_binary`，`-ENOEXEC` 表示不是我 | 注册者 5 个（elf、elf_fdpic、flat、misc、script，`rg` 复核） | `fs/exec.c:1659-1675`、`include/linux/binfmts.h:89-97` |
| ACPI 设备绑定 | `drivers/acpi/scan.c:2307-2334` 的 `acpi_scan_attach_handler` | 处理器的 `attach`，`>0` 接管、`0` 不是我、`<0` 出错 | 注册点 18 处（独立核对时在 `drivers/` 下 `rg 'acpi_scan_add_handler(_with_hotplug)?\('`，去掉 `scan.c` 里的定义与包装函数后的调用点数；原写 20） | `drivers/acpi/scan.c:2322-2332` |
| 内核密钥解析 | `crypto/asymmetric_keys/asymmetric_type.c:399-421` | 解析器的 `parse`，`-EBADMSG` 表示不是我的格式 | 注册者 2 个（笔记计数，未复核） | `:411-421` |
| x86 启动探测 | APIC：`arch/x86/kernel/apic/probe_64.c:17-29`；hypervisor：`arch/x86/kernel/cpu/hypervisor.c:64-85` | APIC 的 `probe` 返回真即认领；hypervisor 的 `detect` 返回优先级，取最大 | APIC 驱动 9 个，hypervisor 候选 8 项（`rg` 复核） | `arch/x86/kernel/apic/probe_64.c:22-27`；`arch/x86/kernel/cpu/hypervisor.c:74-77` |
| 调度类 | `kernel/sched/core.c:5909-5964` 的 `__pick_next_task` | 方法表里的 `pick_task`/`pick_next_task`，返回任务即认领，`NULL` 不是我，`RETRY_TASK` 要求引擎重来 | 6 个类（stop、dl、rt、fair、ext、idle） | 顺序在 `include/asm-generic/vmlinux.lds.h:153-162`（`SCHED_DATA`），断言 `kernel/sched/core.c:8605-8611`（`sched_class_above`） |

**变体与弱实例（不计入 3 个独立子系统的门槛）**

- **共享中断是「全员应答」变体，不是首个认领**。`kernel/irq/handle.c:185-240` 对共享线上的每个处理函数都调用一遍，没有 `break`，结果用 `retval |= res`（`:236`）合并，`kernel/irq/handle.c:185` 的 `__handle_irq_event_percpu` 里；全部返回 `IRQ_NONE` 才算无人应答，由 `note_interrupt` 计数（`kernel/irq/handle.c:251`，`kernel/irq/spurious.c:334-379`，连续无人应答累计到阈值后禁用该线）。它保留了 S04 的三条规则（返回码区分、无人应答统一处理且可观测、候选互不知晓），但「第一个胜出」不成立。落地时若业务是「每个候选都要处理，只是要统计有没有人接」，应选 S20 或 S22，不选 S04。
- **关机处理器链**（`kernel/reboot.c:395-410`）：按优先级排序的通知链，回调返回 `NOTIFY_DONE` 才继续，`NOTIFY_STOP` 终止，但终止码的文档用途是「出错」。重启类处理器靠低优先级的兜底（`kernel/reboot.c:196-205` 的注释「register with low priority」）。这更接近 S12，不当作 S04 的实例（笔记 7.11「没有 STOP 语义」与源码不符，已改）。
- **Hyper-V 通道版本协商**（`vmbus_versions` 表在 `drivers/hv/connection.c:53-62`，试探循环在 `:287-305`）：版本表从新到旧试，`conn_state == CONNECTED` 即停，表尽头 `-EDOM`，`-ETIMEDOUT` 直接放弃。是「首个成功」，但每次试探都真的向对方发了请求，所以更像 S12 的重试，不是无副作用的认领。

### 最小真实示例

可执行格式链的遍历体，`search_binary_handler` 里的 `fs/exec.c:1664-1671`（`fmt->load_binary`，略去空行）。第 1 行由构形决定：候选只收到待判定对象；第 3 行是「不是我的」与不可回头点的合并判定；第 4 行认领即返回。

```c
retval = fmt->load_binary(bprm);          /* 1664 判定函数，认领与否都在返回码里 */
read_lock(&binfmt_lock);                  /* 1666 */
put_binfmt(fmt);                          /* 1667 */
if (bprm->point_of_no_return || (retval != -ENOEXEC)) {   /* 1668 */
	read_unlock(&binfmt_lock);        /* 1669 */
	return retval;                    /* 1670 认领或出错，不再问下一个 */
}                                         /* 1671 */
```

对照：分区链用同一个骨架，但把出错记下继续（`check_part[i++](state)`，`block/partitions/core.c:140-150`）：

```c
while (!res && check_part[i]) {           /* 140 认领（res>0）即停 */
	memset(state->parts, 0, state->limit * sizeof(state->parts[0]));  /* 141 清草稿区 */
	res = check_part[i++](state);     /* 142 */
	if (res < 0) {                    /* 143 */
		err = res;                /* 149 记下读盘错误 */
		res = 0;                  /* 150 当作不是我，继续 */
```

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「依次尝试这几种识别方式」 | 一条链的定义，一行 `candidate(...)` 对应一个候选 |
| 「这种格式由 X 处理」 | 一个候选类，只写判定函数，认领时同时产出结果 |
| 「先试 A 再试 B」「A 要排在 B 前面，因为 B 会误认」 | 候选的声明顺序；有误认风险的在 `before(...)` 里写原因 |
| 「识别不了就报无法识别并记录」 | 链的 `onNoClaim` 扩展点，必填 |
| 「认出来但内容坏了」 | 候选返回「出错」，与「不是我的」是两个不同的枚举值 |
| 「一旦已经扣款或发出消息，就不能再换别的处理器」 | 候选调用 `ctx.commit()`，引擎之后不再询问其它候选 |
| 「命中了哪个识别器要能查」 | 认领结果里的 `claimedBy`，和一个计数指标 |

### 落地草图

示意，不是定稿 API。

```java
enum Kind { XLSX, CSV, PDF }                         // 业务名落在枚举上
enum Verdict { CLAIMED, NOT_MINE, FAILED }
interface Recognizer { Answer judge(UploadCtx ctx); } // 扩展点：只回答三选一，不改 ctx 之外的任何东西

static final ClaimChain<UploadCtx, Parsed> UPLOAD_CHAIN =
    ClaimChain.<UploadCtx, Parsed>builder("upload-format")
        .candidate(Kind.XLSX, new XlsxRecognizer())  // 顺序即声明顺序，只在这里写
        .candidate(Kind.PDF,  new PdfRecognizer())
        .candidate(Kind.CSV,  new CsvRecognizer())
        .before(Kind.XLSX, Kind.CSV, "CSV 识别器会把文本型 xlsx 误认")
        .onFailed(FailPolicy.STOP)                   // 或 RECORD_AND_CONTINUE，二选一必填
        .onNoClaim(ctx -> Parsed.unsupported(ctx.fileName()))
        .maxRewriteDepth(0)
        .build();                                     // 检查不通过在这里抛 ChainDefinitionException

Parsed parsed = UPLOAD_CHAIN.run(new UploadCtx(file));  // 引擎持有遍历和计数
```

### 定义构建期应检查的规则

- 候选名称唯一，序列非空，每个候选有判定函数（对应 R4、R8）。
- 声明了 `onNoClaim` 和出错语义（R5、R9）。
- 有「重叠」声明的候选对，排序与声明一致；声明引用的候选必须存在（R4）。
- 若配置了不可回头点，候选必须声明自己是否会提交（`mayCommit`），且 `mayCommit` 的候选在判定函数里必须先验证再提交，用测试覆盖（R1、R6）。
- 若允许改写后重新遍历，`maxRewriteDepth` 必须大于 0 且有上限（R7）。
- 引擎在运行期检查：判定函数返回 `NOT_MINE` 时，Context 不得被改动（快照比对，测试模式开启）（R1）。

### 典型场景

- **上传文件自动识别**：Excel、CSV、PDF 三个识别器，谁认出来谁解析；认出 Excel 但表头缺列，返回「出错」，不会被 CSV 再试一遍。
- **多渠道回调验签**：多个渠道的回调到同一入口，每个验签器只回答「是不是我的签名格式」；没人认领，统一返回 400 并计数，告警看「无人认领率」。
- **证件识别**：身份证、护照、驾照识别器按顺序试；证件有重叠特征的把更严格的排前面。

## 6. 与其它构形的关系

**与 S12 升级阶梯（互相指明区别）**

| 维度 | S04 认领链 | S12 升级阶梯 |
|---|---|---|
| 回答的问题 | 谁来处理 | 怎么解决 |
| 候选者之间的关系 | 平行的不同对象，各管一类输入 | 同一个目标的不同手段，代价递增 |
| 每一项的动作 | 只回答是不是自己的；「不是我的」无副作用 | 每一级都真的动手，会有副作用和代价 |
| 什么时候往下走 | 上一个说「不是我的」 | 上一级动手之后，目标仍没达成 |
| 认领后 | 认领者负责到底，整链停止 | 每级之后重新检查目标，没达成才进入下一级 |
| 终局 | 无人认领，由引擎统一处理 | 最后一级是明确的终局动作（下线、报错、转人工） |

判别办法：如果去掉「判定」只剩「动手」，那一项还能存在，就是 S12 的一级；如果每一项的本职是「识别这是不是我的」，就是 S04。Hyper-V 版本协商那样每次试探都真的发请求的，属 S12 一侧。

**与 MyLuncher（责任链）**：MyLuncher 是顺序步骤，每个步骤都是流程的一部分，默认全部执行（`survey/z00-existing-shapes.md:65-90`，主循环依次调用 `process(ctx)`）。它有 `ctx.isFinished()` 的提前结束，但那是某一步在做完自己的工作后主动置位，不是「回答是不是我的」。S04 的候选没有「本步应该做」这回事，只有「这单归不归我」，认领即整链结束。业务文档说「先校验格式，再校验金额，再校验风控」是 MyLuncher；说「哪个识别器认出来就交给谁」是 S04。经典教科书里的责任链（请求沿链传递，直到某个处理者接手）其实是 S04，不是 MyLuncher。

**与 S02 注册与匹配表的分界（2026-12-25 补）**：看「归不归我」这个判断写在谁那里。每个候选自己写一段代码回答，引擎只能按次序挨个问：用本卡，哪怕多数候选的那段代码只是比一下类型。钥匙是数据（名字、类型、编码、请求里的一段），登记时声明出来，引擎拿请求里的值去查表：用 S02。本卡的代价要心里有数：登记时查不出两个候选会抢同一种输入，启动时列不出「支持哪些」，结果跟次序有关。所以能把每个候选的判断都写成「请求的某个字段等于某个值」的，就该改成 S02；写不成的（要看内容、要试着解析、要结合好几个字段），才留在本卡，并且把次序声明出来（规则见第 3 节）。先按钥匙筛一遍、筛出来的几家再各自判断的，外层 S02，里层本卡。

**与 statemachine、pipeliner**：statemachine 的转移由事件和当前状态决定，不做逐个试探；pipeliner 按数据流图推进，所有节点都参与。**常一起用**：S02（先用类型字段按表选，选不中时再走认领链）、S06（认领者自报能力）、S07（各识别器的输出统一成中立中间表示）、S08/S09（越过不可回头点之后走补偿）。**容易混淆**：S02（见第 1 节）、S22（所有模块表态再合并，没有胜出者）、S20（事件通知所有订阅者）、S03（可切换策略，选择由配置而不是试探）。

## 7. 给 coding agent 的约束

- **选型判据**：业务文档里有一组候选，每个候选能独立判断「这个输入是不是我的」，并且最终只有一个负责；同时满足才选 S04。若每一项都要真的动手去解决同一目标，改选 S12。
- **硬规则**（每条可写成检查）：
  1. 只通过链的 builder 声明候选和顺序，业务代码里不得出现 `for (r : recognizers)` 之类自己遍历（grep 检查）。
  2. 判定函数返回三值枚举，不得用 `null`、布尔或异常表示「不是我的」（类型检查）。
  3. 「不是我的」路径上不得写外部副作用：不写库、不调外部接口、不发消息（评审清单，测试模式下用快照比对）。
  4. 有认领之后才做的动作，写在认领分支内，不写在判定之前。
  5. 必须声明无人认领处理和出错语义（`build()` 校验）。
  6. 有重叠的候选必须在 `before(...)` 里写原因；没有原因的重排视为违例。
  7. 认领结果必须带 `claimedBy`，无人认领必须累加指标。
- **验收办法**：对每个候选至少三条用例（认领、不是我的、认领但内容坏）；一条「所有候选都不认」的用例，断言走无人认领处理且指标加一；一条顺序用例，构造重叠输入，断言前面的候选先认领；对「不是我的」路径跑快照比对，断言 Context 未变；换序后用例必须失败，证明顺序被测试锁住。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不符，已按源码写**：（1）z07 7.7 把共享中断当作 S04 的首个认领来用；源码里所有处理函数都会被调用，结果按位或合并（`kernel/irq/handle.c:185-240`），不是首个胜出，已改为变体（`__handle_irq_event_percpu`，`retval |= res`）。（2）z07 7.11 说关机链「没有 STOP 语义」；`kernel/reboot.c:400-404` 的文档写了回调可返回 `NOTIFY_STOP` 终止链，用途是出错。（3）z21 21.11 说 ELF 头检查阶段的 9 处 `-ENOEXEC` 是「不是我」；实际 `fs/binfmt_elf.c:746-820` 是 GNU 属性解析的损坏检查，真正的头检查在 `:856-870`（`retval = -ENOEXEC`）。属性损坏返回 `-ENOEXEC` 是对 R2 的违例。（4）z08 08.13 的「第一个成功的生效」不完整：分区链在读盘出错时记下并继续（`err = res`，`block/partitions/core.c:143-150`）。
- **与任务要点的差异**：要点说 MyLuncher 是「所有步骤都执行」；它有 `ctx.isFinished()` 提前结束（笔记 z00 所述，我未回读 MyLuncher 源码，该仓库不在本次读取范围内）。
- **证据偏弱**：ACPI 注册点数已按独立核对改为实测 18 处（原 20），但各处理器是否都有 `attach` 未逐个看；密钥解析器 2 个沿用笔记，未复核实现者（`rg` 见 `register_asymmetric_key_parser(` 的调用文件有 `x509_public_key.c`、`pkcs8_parser.c`，与 2 个相符）；候选「无副作用」在可执行格式里没有机器检查，本卡的快照比对规则是迁移新增；`mayCommit` 声明在内核里没有对应物，也是迁移新增。
- **分区链「无人认领」并不可观测（独立核对改写）**：原 R5 写「分区链统一打日志」，引用的是裸 `core.c` 的 163-170 行，会被解析到 `kernel/sched` 下的同名文件，已改成完整路径。源码 `block/partitions/core.c:153-174` 里，无人认领且无读盘错误时（`res == 0`）不打任何日志，直接 `return ERR_PTR(res)`（即 NULL）；只有 `res` 非零（读盘出错）才在 `:166-170` 打印 `unable to read partition table`。已把 R5 改成「分区链是反例」，强制栏改为仅约定。
- **ACPI 注册点数**：原写 20（rg 复核），实测 `drivers/` 下 `acpi_scan_add_handler(` 与 `_with_hotplug(` 调用点 18 处，已改。
- **独立核对（2026-12-14）**：引用共 78 条；改写为完整路径 6 条（原被解析到 `kernel/sched/core.c` 的分区链 `core.c` 裸引用，以及 `asymmetric_type.c`、`handle.c`、`reboot.c` 等）；行号修正 1 条（分区链空结果的 `return ERR_PTR(res)` 在 `block/partitions/core.c:174`，补入 2.5）；说法按源码改写 2 条（R5 的分区链日志；R10 里分区链「只打印分区表」限定为认领成功时）；删除证据 0 条；补标识符约 35 条；计数抽查 5 个、修正 1 个（`check_part[]` 20 项、binfmt 注册者 5 个、APIC 驱动 9 个、hypervisor 候选 8 项属实；ACPI 20 改 18）。未能核实：密钥解析器 2 个以外是否另有注册者、ACPI 18 处是否都有 `attach`、`depth > 5`（`fs/exec.c:1693`）与注释 4 层的差异未再深究。
- **2026-12-25 补了和 S02 的分界**（第 6 节）：起因和口径同 S02 卡第 8 节的同名条目。这一条是归类口径，没有新增内核证据。
