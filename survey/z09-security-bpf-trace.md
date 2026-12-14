# Zone 09：安全、BPF、跟踪、审计、热补丁

> 范围：security/{security.c,lsm_init.c,commoncap.c,selinux/hooks.c,landlock/,integrity/ima/,keys/}；include/linux/{lsm_hooks.h,lsm_hook_defs.h,lsm_count.h,security.h,bpf.h,bpf_verifier.h,bpf_types.h,btf_ids.h,btf.h,tracepoint.h,cred.h,livepatch.h,livepatch_external.h,fault-inject.h}；kernel/{seccomp.c,cred.c,capability.c,audit.c,auditsc.c,auditfilter.c,livepatch/,kprobes.c,events/core.c,tracepoint.c}；kernel/bpf/{verifier.c,syscall.c,bpf_struct_ops.c,helpers.c,bpf_lsm.c,cgroup.c,ringbuf.c,btf.c}；kernel/trace/{trace_events.c,ring_buffer.c,ftrace.c,trace_events_trigger.c,trace.h}；include/trace/{define_trace.h,stages/}；lib/fault-inject.c；Documentation/{security,bpf,trace,livepatch,userspace-api}/ 对应章节
> 实际读过的核心文件：include/linux/lsm_hook_defs.h, include/linux/lsm_hooks.h, security/security.c（定义区 L82-480、`security_binder_*`等调用点）, security/lsm_init.c（`security_add_hooks`/`lsm_static_call_init`）, security/selinux/hooks.c（钩子表尾部+`selinux_init`）, security/bpf/hooks.c, kernel/bpf/bpf_lsm.c（头部 nop 生成+BTF_SET）, include/linux/cred.h（override/prepare creds 的 `DEFINE_CLASS`）, kernel/cred.c, kernel/capability.c, include/uapi/linux/seccomp.h, kernel/seccomp.c（`seccomp_run_filters` 片段）, kernel/bpf/verifier.c（`bpf_check`、`verbose`、check_* 调用序列）, include/linux/bpf_types.h, include/linux/btf.h（KF_* 标志全集）, include/linux/bpf.h（`bpf_link_ops`、`bpf_struct_ops`）, kernel/bpf/ringbuf.c, net/ipv4/bpf_tcp_ca.c / net/sched/bpf_qdisc.c / kernel/sched/ext.c / net/smc/smc_hs_bpf.c / drivers/hid/bpf/hid_bpf_struct_ops.c（struct_ops 实现者清单）, include/trace/define_trace.h, include/trace/stages/{stage1,stage3,stage6}*.h, kernel/livepatch/{core.c,patch.c,transition.c}, include/linux/livepatch_external.h（`klp_callbacks`）, include/linux/livepatch.h（shadow variable 声明）, kernel/auditfilter.c（`audit_field`）, security/integrity/ima/ima_policy.c（`ima_rule_entry`）, security/landlock/task.c（hierarchy walk）, include/linux/perf_event.h（pmu txn）, kernel/kprobes.c（`register_kprobe`）, lib/fault-inject.c / include/linux/fault-inject.h, include/linux/key-type.h, include/uapi/linux/bpf.h（cgroup attach flags）, Documentation/bpf/{kfuncs,verifier}.rst 及其它 Documentation 文件的存在性核验

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 09.1 | 单一清单多重展开（LSM X-macro） | 一份 `LSM_HOOK(...)` 清单被 5+ 处 include，各自展开成不同的代码形态 | include/linux/lsm_hook_defs.h:全文；include/linux/lsm_hooks.h:38-71；security/security.c:118-146,400-430；kernel/bpf/bpf_lsm.c:23-36 | 275 条 LSM_HOOK，5 处独立 include 站点 | 高 |
| 09.2 | 栈式裁决，短路于首个非默认值 | 多模块挂同一钩子位，第一个偏离默认值的结果立即生效并终止 | security/security.c:454-471（`call_int_hook`） | `call_int_hook`/`call_void_hook` 调用点 267 处 | 高 |
| 09.3 | 钩子注册表 + 槽位有限表 | 各 LSM 静态数组登记进 core 的静态调用槽表，槽位耗尽即 panic | security/lsm_init.c:340-378；include/linux/lsm_hooks.h:136-143 | `security_add_hooks` 调用 20 处（13 个 LSM 子系统） | 高 |
| 09.4 | 凭证 prepare/commit/abort 与作用域守卫 | 不可变 cred 以 RCU 发布，新写法用 `DEFINE_CLASS` 把 override/revert、prepare/put 包成作用域守卫 | kernel/cred.c:179,368,448；include/linux/cred.h:179-195,282-287 | prepare_creds/commit_creds/abort_creds 各 1 处权威实现，override/revert 遍布 fs、ptrace 等 | 高 |
| 09.5 | 验证后挂载（BPF verifier 流水线） | `bpf_check()` 按固定阶段跑完一串 `check_*`，任何一步失败即整体拒绝加载 | kernel/bpf/verifier.c:25954 起主干调用序列 | `bpf_check` 内部顺序调用约 25 个 check_*/do_* 子过程 | 高 |
| 09.6 | X-macro 类型注册表（bpf_types.h） | 程序类型/map 类型集中在一份宏表里，驱动各处生成 switch/数组 | include/linux/bpf_types.h:4-37 | `BPF_PROG_TYPE`/`BPF_MAP_TYPE` 条目各数十 | 高 |
| 09.7 | 声明式 ops 表由 BPF 程序实现（struct_ops） | `struct bpf_struct_ops` 把 init/check_member/init_member/reg/unreg/update/validate 定义成统一契约，内核子系统借此把自己的 ops 表开放给 BPF 实现 | include/linux/bpf.h:1987-2004 | 5 个独立实现者：tcp_congestion_ops、Qdisc_ops、sched_ext_ops、smc_hs_ctrl_ops、hid_bpf_ops | 高 |
| 09.8 | kfunc 契约标志（acquire/release 配对） | `BTF_ID_FLAGS(func, name, KF_*)` 用位标志声明函数语义，验证器据此强制资源配对与睡眠/RCU 约束 | include/linux/btf.h:18-71（15 个 KF_* 标志） | `BTF_ID_FLAGS(func, ...)` 用例 382 处 | 高 |
| 09.9 | tracepoint 多阶段单源展开 | 同一个 `TRACE_EVENT`/`DECLARE_EVENT_CLASS` 定义通过反复 `#include` 同一文件、每次重定义宏，展开成结构体、输出格式、回调等 7 个不同产物 | include/trace/define_trace.h:19-36；include/trace/stages/{stage1,3,6}*.h | 7 个 stage 文件各自重定义同一组 `__field`/`__entry` 等宏 | 高 |
| 09.10 | 环形缓冲 reserve/submit-or-discard | 预留槽位、写入、再二选一提交或丢弃，内核态与 BPF 侧均遵守同一配对 | kernel/bpf/ringbuf.c:540,587,600（reserve/submit/discard 三个 BPF_CALL） | BPF ringbuf 三元组 + 内核 trace ring_buffer 的 lock_reserve/unlock_commit | 中高 |
| 09.11 | 一致性收敛的热补丁状态机 | 每任务 `patch_state` 在安全点逐个切换，目标态由全局 `klp_target_state` 驱动，`TIF_PATCH_PENDING` 做协作式调度 | kernel/livepatch/transition.c:26,117-146,305 | KLP_TRANSITION_{IDLE,PATCHED,UNPATCHED} 三态，贯穿 core.c/patch.c/transition.c | 高 |
| 09.12 | pre 可失败、post 不可失败的回调配对 | 对象级回调分 pre/post × patch/unpatch 四槽，只有 pre_patch 失败会阻止整个对象生效 | include/linux/livepatch_external.h:31-51 | 单一权威结构，1 处定义 | 高 |
| 09.13 | 规则表驱动的过滤/裁决（audit、IMA、seccomp） | 用户态或启动期声明「字段/条件 + 动作」的表，内核在固定点逐条匹配，一次命中即生效 | kernel/auditfilter.c（`struct audit_field`）；security/integrity/ima/ima_policy.c:100-157（`ima_rule_entry`）；include/uapi/linux/seccomp.h:38-46 | IMA 内置规则数组 7 条起、审计字段类型数十种、seccomp 7 级裁决常量 | 高 |
| 09.14 | 分层只收紧的沙箱域（landlock） | 规则集先构建、`restrict_self` 后不可逆应用，子域通过 hierarchy 链只能比父域更严 | security/landlock/task.c:44-55（hierarchy walk） | 单一权威实现，1 处 | 中 |

## 形状实例

### 09.1 单一清单多重展开（LSM X-macro）

- **本质**：一份 `LSM_HOOK(RET, DEFAULT, NAME, ...)` 条目清单，通过反复 `#include <linux/lsm_hook_defs.h>` 并在每次 include 前重定义 `LSM_HOOK` 宏，被至少 5 个独立位置展开成完全不同的 C 结构。
- **内核里解决的问题**：避免在钩子联合体、默认值表、静态调用表、BPF nop 桩函数这几处手写同一份 275 个钩子名字，防止新增/删除钩子时某一处漏改。
- **骨架**：`include/linux/lsm_hook_defs.h`（1 行声明 275 个 `LSM_HOOK(...)`，本身不做任何事），`include/linux/lsm_hooks.h:38-40,67-70`（展开为 `union security_list_options` 和 `struct lsm_static_calls_table`）。
- **槽位**：贡献者只往 `lsm_hook_defs.h` 里加一行 `LSM_HOOK(int, 0, my_new_hook, struct foo *bar)`。证据：`include/linux/lsm_hook_defs.h:1-40`（文件头注释说明用法，示例行）。
- **不变式 / 唯一写法规则**：
  1. 每个站点 include 前必须先 `#define LSM_HOOK(...)`、include 后必须 `#undef LSM_HOOK`（`security/security.c:122-124,144-146,428-430`），否则宏污染后续代码。
  2. 钩子名字、返回类型、默认值三者在所有展开处必须一致，因为它们来自同一份源表，天然保证一致——这是该形状的核心收益。
  3. `RET` 只能是 `int` 或 `void`，`security.c:422-425` 用 `DECLARE_LSM_RET_DEFAULT_##RET` 做 token-paste 分派，新增第三种返回类型需要新增这一宏分支。
- **强制手段**：C 预处理器的 token-paste/宏展开机制本身即是强制——写错类型会在编译期报错；没有额外静态检查工具。
- **典型实现者（即该清单的展开站点）**：
  - `security/security.c:118-124`（静态调用定义 `DEFINE_LSM_STATIC_CALL`）
  - `security/security.c:138-146`（静态调用表初始化 `INIT_LSM_STATIC_CALL`）
  - `security/security.c:422-430`（每钩子默认值常量 `LSM_RET_DEFAULT`）
  - `include/linux/lsm_hooks.h:38-40`（`union security_list_options` 函数指针联合体）
  - `include/linux/lsm_hooks.h:67-70`（`struct lsm_static_calls_table` 的数组字段）
  - `kernel/bpf/bpf_lsm.c:23-36`（每钩子生成一个 `__weak` nop 函数 + 对应 BTF ID 集合，供 BPF 程序 attach）
  - `security/bpf/hooks.c:10-15`（把上面生成的 nop 函数批量包成 `security_hook_list[]`，即 bpf LSM 自己的钩子表）
- **复现计数**：`grep -n "include <linux/lsm_hook_defs.h>\|include \"lsm_hook_defs.h\"" .` 命中 9 行，去重后 5 个独立展开语义（security.c 内 3 处、lsm_hooks.h 2 处、bpf_lsm.c 2 处但用途相同算 1、security/bpf/hooks.c 1 处）。`grep -c "LSM_HOOK(" include/linux/lsm_hook_defs.h` = 275。抽查 3 处均为真实展开，非误匹配。
- **7.0 现状**：相比旧版内核（链表式 `security_hook_list` 挂 `list_head`，`call_int_hook` 用 `hlist_for_each_entry` 遍历），7.0 已改为静态调用（static call）+ 静态分支（jump label）机制，`MAX_LSM_COUNT` 固定槽位数组，关闭的 LSM 零运行时开销；这是显著的架构演进，值得在形状卡里标注“新写法”。
- **业务类比（猜想）**：审批流/风控里的「规则引擎钩子清单」——一份业务规则名字表，分别展开成：规则接口声明、规则默认结果表、规则执行的静态分发表、监控埋点。可以对应责任链模式升级版：责任链节点由单一清单驱动生成，而不是人工拼装数组。
- **与其它形状的关系**：是 09.3（注册表）的前置——先有清单展开出的槽位类型，才谈得上往槽位里注册实现；与 09.9（tracepoint 多阶段展开）是同一元技巧（单源多重展开）在不同子系统的两个独立实例，互相印证这是可复现的通用形状而非偶然。
- **置信度**：高。遗留疑问：`MAX_LSM_COUNT` 具体数值计算逻辑（`lsm_count.h`）未深入，槽位数组大小是否可能在实际系统中耗尽（`lsm_static_call_init` 返回 `-ENOSPC` 导致 panic）未找到运行时案例佐证。

### 09.2 栈式裁决，短路于首个非默认值（LSM 调用约定）

- **本质**：每个安全检查点 `security_xxx()` 依次调用该钩子注册的所有实现，只要某个实现返回值不等于该钩子的默认值就立刻停止并把该值作为最终结果；`void` 钩子则无条件全部跑完。
- **内核里解决的问题**：多个 LSM 同时启用时（如 capability + SELinux + landlock + bpf LSM），任何一个模块的拒绝都应生效（不能被后面的模块"洗白"），同时避免不必要的全量扫描开销。
- **骨架**：`security/security.c:454-471`：
```c
#define __CALL_STATIC_INT(NUM, R, HOOK, LABEL, ...)
do {
    if (static_branch_unlikely(&SECURITY_HOOK_ACTIVE_KEY(HOOK, NUM))) {
        R = static_call(LSM_STATIC_CALL(HOOK, NUM))(__VA_ARGS__);
        if (R != LSM_RET_DEFAULT(HOOK))
            goto LABEL;
    }
} while (0);

#define call_int_hook(HOOK, ...)
({
    __label__ OUT;
    int RC = LSM_RET_DEFAULT(HOOK);
    LSM_LOOP_UNROLL(__CALL_STATIC_INT, RC, HOOK, OUT, __VA_ARGS__);
OUT:
    RC;
})
```
- **槽位**：贡献者只写一个返回 int 或 void 的钩子实现函数，不接触调用约定本身；`security/selinux/hooks.c:7670-7710` 一长串 `LSM_HOOK_INIT(name, selinux_xxx)`。
- **不变式 / 唯一写法规则**：
  1. 返回值语义必须和 `DEFAULT` 一致：0 代表"允许/无意见"，非 0（通常负 errno）代表"拒绝"；混用会打破短路逻辑。
  2. 每个钩子最多只能注册 `MAX_LSM_COUNT` 个实现（静态数组槽位，见 09.1/09.3）。
  3. `call_void_hook` 无条件跑完所有已启用实现（`security.c:441-451`），不存在"短路"，因为 void 钩子没有返回值可比较。
- **强制手段**：类型系统（RET 决定走 `call_int_hook` 还是 `call_void_hook`）；`static_branch_unlikely` 配合 jump label 在钩子未被任何 LSM 使用时编译期/运行时零开销；无专门静态检查工具，主要靠代码评审和子系统测试。
- **典型实现者**：`security/security.c:488-491`（`security_binder_set_context_mgr`）、`security/security.c:634-636`（`security_capable`）、`security/security.c:793-796`（`security_bprm_check_security`）。
- **复现计数**：`call_int_hook(`/`call_void_hook(` 在 `security/security.c` 内出现 267 次（`rg -c`），覆盖几乎所有 `security_*()` 导出函数；抽查 `security_binder_transaction`、`security_capable`、`security_bprm_check_security` 三处均符合模式。
- **7.0 现状**：相较旧版链表遍历 + `list_for_each_entry` 的写法，7.0 用静态调用数组 + goto 短路，是性能优化，裁决语义（谁先拒绝谁说了算）未变。
- **业务类比（猜想）**：多级审批里的"一票否决"链——多个风控规则依次跑，第一个给出非默认（拒绝）结果就立即终止，省去后续规则的开销。比状态机更轻量，适合"检查点"场景而非"流程"场景。
- **与其它形状的关系**：建立在 09.1 的槽位结构之上；和 07.x（设想中其它分区的 notifier chain，如果存在）类似，都是"多实现者，第一个特殊返回值生效"的变体，但 LSM 这里强调的是默认值可配置（每个钩子自己的 DEFAULT，不是固定的 0 或 NOTIFY_STOP）。
- **置信度**：高。

### 09.3 钩子注册表 + 槽位有限表（security_add_hooks）

- **本质**：每个 LSM 在自己的 `__init` 函数里构造一个 `struct security_hook_list[]` 静态数组，调用唯一入口 `security_add_hooks()` 登记进 core 持有的全局静态调用槽表；槽位从后向前填充，耗尽即 panic。
- **内核里解决的问题**：把"有哪些 LSM 启用、各自实现了哪些钩子"这个运行时可变的集合，映射到编译期固定大小、调用开销最小的静态调用表上。
- **骨架**：`security/lsm_init.c:340-378`：
```c
void __init security_add_hooks(struct security_hook_list *hooks, int count,
                               const struct lsm_id *lsmid)
{
    int i;
    for (i = 0; i < count; i++) {
        hooks[i].lsmid = lsmid;
        if (lsm_static_call_init(&hooks[i]))
            panic("exhausted LSM callback slots with LSM %s\n", lsmid->name);
    }
}
```
  配套 `lsm_static_call_init`（同文件 ~L339）从 `hl->scalls` 数组里找第一个空槽，`__static_call_update` 把跳转目标指向实现函数，并 `static_branch_enable` 打开开关。
- **槽位**：`LSM_HOOK_INIT(NAME, HOOK)` 宏（`include/linux/lsm_hooks.h:136-140`）把一个钩子名和一个函数指针打包成 `security_hook_list` 元素；典型实现者整个钩子数组本身就是槽位表。证据摘录（`security/selinux/hooks.c` 尾部，裁剪 15 行）：
```c
#ifdef CONFIG_KEYS
	LSM_HOOK_INIT(key_alloc, selinux_key_alloc),
#endif
#ifdef CONFIG_AUDIT
	LSM_HOOK_INIT(audit_rule_init, selinux_audit_rule_init),
#endif
#ifdef CONFIG_BPF_SYSCALL
	LSM_HOOK_INIT(bpf_map_create, selinux_bpf_map_create),
	LSM_HOOK_INIT(bpf_prog_load, selinux_bpf_prog_load),
#endif
#ifdef CONFIG_PERF_EVENTS
	LSM_HOOK_INIT(perf_event_alloc, selinux_perf_event_alloc),
#endif
};
```
- **不变式 / 唯一写法规则**：
  1. 只能在 `__init` 阶段调用（函数签名标 `__init`），运行期无法动态增删钩子实现。
  2. 每个 LSM 必须提供唯一的 `struct lsm_id`（`security.c:selinux_lsmid` 等），用于标识是谁注册了某个槽（调试/审计用）。
  3. 条件编译（`#ifdef CONFIG_*`）决定某钩子是否被某 LSM 实现，数组本身是声明式的、启动时就固定，不是运行时 if 判断。
- **强制手段**：`security_add_hooks` 对槽位耗尽直接 `panic`（硬强制，而非返回错误码放任上层忽略）；`LSM_HOOK_INIT` 宏做类型匹配（`.hook = { .NAME = HOOK }` 若类型不符会编译报错）。
- **典型实现者**：`security/selinux/hooks.c:7744`、`security/landlock/{fs,task,net,cred}.c`（landlock 拆成 4 个文件各自注册一部分钩子，`security_add_hooks` 被调用 4 次）、`security/bpf/hooks.c:25`。
- **复现计数**：`security_add_hooks(` 调用 20 处，对应约 13 个独立 LSM 子系统（capability、selinux、smack、apparmor、tomoyo、yama、loadpin、lockdown、safesetid、ipe、landlock(×4)、bpf、ima、ima_appraise、evm）。
- **7.0 现状**：新增 `ipe`（Integrity Policy Enforcement）作为一个新 LSM 子系统；landlock 从单文件拆成 4 个按钩子类别（fs/task/net/cred）分别注册，是模块内部进一步分槽的趋势。
- **业务类比（猜想）**：插件/扩展点注册表——业务系统里"审批扩展点"、"支付渠道扩展点"：扩展方声明自己实现哪些接口点，框架在启动期统一登记、固定数量上限、超限即报错而非静默失败。
- **与其它形状的关系**：是 09.1 清单展开出的类型（`union security_list_options`、`lsm_static_calls_table`）的消费方；与 09.2 的调用约定共同构成完整的 LSM 架子。
- **置信度**：高。

### 09.4 凭证 prepare/commit/abort 与作用域守卫（cred）

- **本质**：进程凭证（uid/gid/capabilities/LSM blob 等）不可变、RCU 发布；修改凭证必须走"拷贝一份可写副本（prepare）→ 改字段 → 要么原子替换（commit）要么丢弃（abort）"的三段式协议，7.0 新增 `DEFINE_CLASS`/`scoped_class` 把 override/revert、prepare/put 包装成 C23 风格的作用域守卫防止忘记配对。
- **内核里解决的问题**：凭证被 RCU 读者并发访问，不能就地修改；三段式协议保证"要么整体生效要么完全不生效"，避免中间态被读到。
- **骨架**：`kernel/cred.c:179`（`prepare_creds`）、`kernel/cred.c:368`（`commit_creds`）、`kernel/cred.c:448`（`abort_creds`）是权威实现，仅此一份；`include/linux/cred.h:179-187`（`override_creds`/`revert_creds` 基于 `rcu_replace_pointer`）。
- **槽位**：调用方在 prepare 之后到 commit/abort 之前的窗口里自由修改 `new->uid` 等字段；这段代码本身就是"槽位"。
- **不变式 / 唯一写法规则**：
  1. `prepare_creds` 返回的指针若最终没有走到 `commit_creds`，必须 `abort_creds`（否则泄漏/留下脏状态）——`include/linux/cred.h:282-285` 用 `DEFINE_CLASS(prepare_creds, struct cred *, if (_T) put_cred(_T), prepare_creds(), void)` 把这个义务编码进作用域守卫，离开作用域自动 `put_cred`。
  2. `override_creds`/`revert_creds` 必须成对出现，`include/linux/cred.h:189-195` 同样提供 `DEFINE_CLASS(override_creds, ...)` + `scoped_with_creds()` 宏，离开作用域自动 revert。
  3. cred 字段一旦 commit 就不可变（`const struct cred *`），`get_cred`/`put_cred` 用引用计数管理生命周期，非 const 修改仅允许在 prepare 之后、commit 之前的私有副本上。
- **强制手段**：类型系统（`const struct cred *` 阻止直接改已提交的 cred）；C23 `DEFINE_CLASS`/`__cleanup__` 属性在编译期保证作用域退出时调用配对的清理函数，比"记得手动调用"更强的保证；RCU 的 `rcu_replace_pointer` 隐含"替换是原子的"语义。
- **典型实现者**：`kernel/cred.c:179-226`（`prepare_creds`）、`fs/exec.c` 等处的 `scoped_with_creds`/`override_creds` 调用（未逐一展开，按任务要求只需 2-3 个权威实现）。
- **复现计数**：`prepare_creds`/`commit_creds`/`abort_creds` 各 1 处权威定义（`kernel/cred.c`），`DEFINE_CLASS` 相关守卫 2 组（`override_creds`、`prepare_creds`），`override_creds`/`revert_creds` 的字面调用遍布内核（未精确计数，超出预算）。
- **7.0 现状**：`DEFINE_CLASS`/`scoped_class`/`scoped_with_creds` 是相对新的写法（C23 `cleanup` 属性风格的"guard"机制在内核里推广），比旧版纯靠注释约定"必须配对调用"更强；这是本分区里"不变式从文档约定上升为编译器强制"的一个好例子。
- **业务类比（猜想）**：事务性上下文切换——如多租户系统里"临时以另一个租户身份执行一段代码，之后必须恢复"，可以直接对应 `scoped_with_creds` 的 try-with-resources 风格守卫，防止忘记恢复导致越权残留。
- **与其它形状的关系**：和 09.11（livepatch 的安全点切换）同属"状态原子切换 + 不允许中间态可见"的主题，但 cred 用 RCU 指针替换，livepatch 用逐任务标志位切换，解决的并发模型不同。
- **置信度**：高。

### 09.5 验证后挂载（BPF verifier 流水线）

- **本质**：`bpf_check()` 把字节码加载分解成一串固定顺序的 `check_*`/`do_*` 子过程（CFG 合法性、类型安全、资源配对、栈深度、上下文访问改写等），任何一步失败就整体拒绝，成功后才允许挂载执行。
- **内核里解决的问题**：用户态提交的任意字节码在内核态以高权限运行，必须在运行前穷尽式证明其终止性、内存安全、类型安全，而不是靠运行时异常处理兜底。
- **骨架**：`kernel/bpf/verifier.c:25954` 起（`bpf_check` 主干），按顺序调用（证据为本次 Grep 命中的函数名序列，行号为调用点行）：
  `process_fd_array`→`check_btf_info_early`→`add_subprog_and_kfunc`→`check_subprogs`→`check_btf_info`→`resolve_pseudo_ldimm64`→`check_cfg`→`compute_postorder`→`bpf_stack_liveness_init`→`check_attach_btf_id`→`compute_scc`→`compute_live_registers`→`mark_fastcall_patterns`→`do_check_main`→`do_check_subprogs`→`check_max_stack_depth`→`optimize_bpf_loop`→`convert_ctx_accesses`→`do_misc_fixups`→`fixup_call_args`。
- **槽位**：程序类型决定可用 helper 和上下文访问方式，由 `struct bpf_verifier_ops`（每个 `BPF_PROG_TYPE` 关联一套）提供 `is_valid_access`/`get_func_proto` 等回调；这是程序类型实现者要填的槽位。
- **不变式 / 唯一写法规则**：
  1. 任何一步 `ret` 非 0 立即中止整个加载（代码里反复 `if (ret) goto err;` 模式，命中数十次）。
  2. 失败时必须通过 `verbose(env, ...)` 写入可读日志（`kernel/bpf/verifier.c` 中 `verbose(` 调用上千处，抽查 3 处均为"為什么拒绝"的人类可读说明，如"too many subprograms"、"invalid btf id for main subprog"）。
  3. acquire/release 配对、锁配对等必须在验证期静态证明，不能留到运行期（`verifier.c:1237` "irq flag acquired by %s kfuncs cannot be restored with %s kfuncs"等错误信息证明验证器显式追踪这类状态机）。
- **强制手段**：`bpf_check()` 返回非 0 则 `bpf_prog_load` 系统调用直接失败，程序永远无法进入可执行状态；`verbose()` 日志是给人看的强制说明，不是可选项。
- **典型实现者**：`kernel/bpf/verifier.c` 本身即是唯一实现（verifier 是 core，不是"实现者"分散的槽位，这点和 LSM 不同——验证逻辑集中、程序类型只提供 ops 槽位）。
- **复现计数**：主干序列内可数的 `check_*`/`do_*` 调用约 20 个（`grep -n "ret = " 命中 50+，去重后约 20 个不同子过程名）；`verbose(` 在 verifier.c 内出现次数极多（未精确全文计数，超出预算，抽查 10 余处均为拒绝原因说明）。
- **7.0 现状**：出现 `compute_scc`（strongly connected component，用于支持有界循环/状态机验证）、`bpf_stack_liveness_init`、`mark_fastcall_patterns` 等 7.0 新增的分析阶段，相比早期版本（主要靠简单的深度优先遍历+固定上限）验证能力明显增强，意味着 BPF 允许的程序结构（如循环）在逐版本放宽但验证流水线也随之复杂化。
- **业务类比（猜想）**：对应"提交前静态校验流水线"——如低代码平台在用户提交业务规则 DSL 后，部署前先跑一遍语法/类型/权限/资源配对检查，任何一步失败阻止上线，并给出可读错误定位，而不是运行时才报错。
- **与其它形状的关系**：是 09.6（类型注册表）和 09.8（kfunc 契约）的消费者——验证器依据程序类型查 `bpf_verifier_ops`，依据 kfunc 的 `KF_*` 标志做专项检查。
- **置信度**：高。

### 09.6 X-macro 类型注册表（bpf_types.h）

- **本质**：BPF 的程序类型（`BPF_PROG_TYPE`）在 `include/linux/bpf_types.h` 里以统一宏行的形式集中声明，`#ifdef CONFIG_*` 控制某类型是否编译进内核，各消费点（syscall.c 的类型分发表、verifier 的 ops 查找表等）各自重定义宏来生成 switch/数组。
- **内核里解决的问题**：避免"新增一种 BPF 程序类型"时需要在 N 个分散的 switch 语句里手动同步添加分支。
- **骨架**：`include/linux/bpf_types.h:4-37`（摘录 15 行）：
```c
#ifdef CONFIG_NET
BPF_PROG_TYPE(BPF_PROG_TYPE_SOCKET_FILTER, sk_filter,
	      struct __sk_buff, struct sk_buff)
...
BPF_PROG_TYPE(BPF_PROG_TYPE_XDP, xdp,
	      struct xdp_md, struct xdp_buff)
#ifdef CONFIG_CGROUP_BPF
BPF_PROG_TYPE(BPF_PROG_TYPE_CGROUP_SKB, cg_skb,
	      struct __sk_buff, struct sk_buff)
#endif
```
- **槽位**：新增程序类型只需加一行 `BPF_PROG_TYPE(枚举值, 前缀名, 用户态上下文类型, 内核态上下文类型)`。
- **不变式 / 唯一写法规则**：该文件开头注释明确写"internal file - do not include directly"（`bpf_types.h:2`），必须由消费者先 `#define BPF_PROG_TYPE(...)` 再 include，用后 `#undef`，与 09.1 的约束完全同构。
- **强制手段**：同 09.1，靠预处理器 token 一致性；条件编译保证未启用子系统（如无 CONFIG_NET）时相关类型不进入二进制。
- **典型实现者**：`kernel/bpf/syscall.c`、`kernel/bpf/verifier.c` 中对该头文件的消费（未逐一展开行号，属于同类机制的第二个实例，详细度让位于 09.1/09.9）。
- **复现计数**：`BPF_PROG_TYPE(` 在该文件出现数十次（Read 工具片段中可见 10+，全量未逐行计数）。
- **7.0 现状**：类型集合持续增长（新增 sched_ext、HID-BPF 等所需的程序类型），机制本身自早期版本起保持稳定。
- **业务类比（猜想）**：业务系统里的"渠道类型注册表"——支付渠道、通知渠道按统一宏/数据表声明，一处改动驱动多处派生代码生成，避免散落的 switch-case。
- **与其它形状的关系**：与 09.1 是同一元技巧（单源多重展开）在不同数据集上的重复出现，两者合计构成"X-macro 清单驱动代码生成"在内核里至少 2 个独立子系统的复现证据，支持将其提炼为可迁移的通用形状。
- **置信度**：中高（细节未深挖消费点，但模式本身非常清晰）。

### 09.7 声明式 ops 表由 BPF 程序实现（struct_ops）

- **本质**：内核子系统把自己的函数指针表（如 TCP 拥塞控制算法、qdisc、调度器、HID 驱动）包装成 `struct bpf_struct_ops` 契约，让用户态可以用 BPF 程序填充这张表的某些成员，替换/扩展内核原生实现。
- **内核里解决的问题**：某些扩展点（拥塞控制算法、调度策略）传统上只能写内核模块实现，struct_ops 把它们降级为"声明式契约 + BPF 校验"，无需加载任意内核模块。
- **骨架**：`include/linux/bpf.h:1987-2004`：
```c
struct bpf_struct_ops {
	const struct bpf_verifier_ops *verifier_ops;
	int (*init)(struct btf *btf);
	int (*check_member)(const struct btf_type *t,
			    const struct btf_member *member,
			    const struct bpf_prog *prog);
	int (*init_member)(const struct btf_type *t,
			   const struct btf_member *member,
			   void *kdata, const void *udata);
	int (*reg)(void *kdata, struct bpf_link *link);
	void (*unreg)(void *kdata, struct bpf_link *link);
	int (*update)(void *kdata, void *old_kdata, struct bpf_link *link);
	int (*validate)(void *kdata);
	...
};
```
- **槽位**：子系统填 `init`/`check_member`/`init_member`/`reg`/`unreg`/`update`/`validate` 这 7 个回调，定义"哪些成员允许 BPF 程序实现、如何注册/反注册/热更新/合法性校验"。
- **不变式 / 唯一写法规则**：
  1. `check_member` 在 BPF 程序加载时校验某个 ops 成员是否允许被 BPF 实现（如某些安全敏感的函数指针可能禁止替换）。
  2. `reg`/`unreg` 必须配对，对应 `bpf_link` 的生命周期（attach 时 `reg`，detach 时 `unreg`）。
  3. `validate` 在最终提交前做整体一致性检查（例如 TCP 拥塞控制必须实现若干必需回调）。
- **强制手段**：`__register_bpf_struct_ops`（`kernel/bpf/btf.c:9713`）在模块初始化期注册这张"元表"，之后内核的 BPF 加载路径统一走这一套接口做校验，不是每个子系统各写一套。
- **典型实现者**：`net/ipv4/bpf_tcp_ca.c:327`（`bpf_tcp_congestion_ops`）、`net/sched/bpf_qdisc.c:446`（`bpf_Qdisc_ops`）、`kernel/sched/ext.c:5600`（`bpf_sched_ext_ops`，即 BPF 可编程调度器 sched_ext）、`net/smc/smc_hs_bpf.c:126`（SMC 握手控制）、`drivers/hid/bpf/hid_bpf_struct_ops.c:298`（HID 设备驱动）。
- **复现计数**：`rg -n "^static struct bpf_struct_ops " --type c` 命中 11 处（刨除测试代码 `tools/testing/selftests` 2 处，仍有 5 个生产子系统独立实现者：tcp_ca、qdisc、sched_ext、smc、hid）。
- **7.0 现状**：`sched_ext`（BPF 可编程调度器）是相对晚近加入内核的重大功能，直接构建在 struct_ops 之上，是该机制从"网络拥塞算法"这个最早用例扩展到"整个进程调度器可插拔"的标志性案例。
- **业务类比（猜想）**：插件化策略引擎——风控/定价/排班系统把"策略算法"定义成一张固定方法契约（init/校验/注册/更新/卸载），允许热插拔自定义策略实现，同时框架统一做注册期校验和生命周期管理，避免每个策略各写一套接入代码。
- **与其它形状的关系**：struct_ops 依赖 09.5（verifier）做加载前校验、09.8（kfunc）供 BPF 实现访问内核内部状态；和 09.1/09.3（LSM 钩子表）同属"ops 表 + 声明式实现"主题，但 struct_ops 的实现者是用户态 BPF 字节码而非内核模块代码，是该主题里"实现者权限最低"的一端。
- **置信度**：高。

### 09.8 kfunc 契约标志（acquire/release 配对）

- **本质**：内核函数通过 `BTF_ID_FLAGS(func, name, KF_ACQUIRE | KF_RELEASE | ...)` 声明可被 BPF 程序调用（kfunc），标志位编码该函数的资源语义（获取/释放引用、可能返回 NULL、是否睡眠、是否需要 RCU/受信任指针等），验证器据此静态强制配对使用。
- **内核里解决的问题**：BPF 程序调用内核函数拿到的指针（如某个对象引用）若忘记释放会造成内核资源泄漏或 UAF；把"这个函数是获取引用还是释放引用"显式声明出来，让验证器能在编译期（加载期）而非运行期发现配对错误。
- **骨架**：`include/linux/btf.h:18-71`（15 个标志，摘录）：
```c
#define KF_ACQUIRE	(1 << 0) /* kfunc is an acquire function */
#define KF_RELEASE	(1 << 1) /* kfunc is a release function */
#define KF_RET_NULL	(1 << 2) /* kfunc returns a pointer that may be NULL */
...
#define KF_SLEEPABLE    (1 << 5) /* kfunc may sleep */
#define KF_DESTRUCTIVE  (1 << 6) /* kfunc performs destructive actions */
#define KF_RCU          (1 << 7) /* kfunc takes either rcu or trusted pointer arguments */
```
- **槽位**：子系统作者在自己的 `.c` 文件里给每个想暴露给 BPF 的函数写一行 `BTF_ID_FLAGS(func, 函数名, 标志组合)`，放进 `BTF_KFUNCS_START`/`BTF_KFUNCS_END`（或旧式 `BTF_SET_START`/`BTF_SET_END`）包裹的集合里。
- **不变式 / 唯一写法规则**：
  1. 标记 `KF_ACQUIRE` 的函数返回的指针，必须最终传给某个标记 `KF_RELEASE` 的函数，否则验证器拒绝加载（这是该机制存在的全部意义）。
  2. `KF_RET_NULL` 要求调用方在使用返回值前先做 NULL 检查，否则验证器报错（强制空指针检查前移到加载期）。
  3. `KF_SLEEPABLE` 的函数只能被同样允许睡眠的程序类型调用。
- **强制手段**：`kernel/bpf/verifier.c` 在 kfunc 调用点查表读出标志位，做静态数据流分析强制配对（引用计数式追踪，类似 09.5 提到的"irq flag acquired by ... cannot be restored by ..."错误模式）；编译期无法强制，完全靠加载期验证器。
- **典型实现者**：`include/linux/btf.h` 本身是标志定义处；具体 kfunc 声明分散在各子系统（未逐一点名，`BTF_ID_FLAGS(func, ...)` 用例遍布 bpf 相关代码）。
- **复现计数**：`rg -c "BTF_ID_FLAGS\(func"` 跨 C 文件汇总 382 处使用；标志常量本身 15 个。
- **7.0 现状**：`Documentation/bpf/kfuncs.rst` 存在且专门记录该机制，说明其已是官方文档化、稳定的扩展接口（不是内部实验特性）。
- **业务类比（猜想）**：对外 API 的资源契约标注——如 SDK 方法标注"这是一个需要后续调用 close() 的工厂方法"，配合静态分析工具（而不是人工 code review）强制调用方不能忘记释放，等价于把"获取/释放配对"这类业务不变式编码成声明式元数据而非散落注释。
- **与其它形状的关系**：被 09.5（verifier 流水线）在 `check_attach_btf_id`/`do_check_main` 阶段消费；和 09.7（struct_ops）共同构成"BPF 可编程内核"这条主线上两个互补的扩展点（一个开放 ops 表，一个开放具体函数调用）。
- **置信度**：高。

### 09.9 tracepoint 多阶段单源展开（TRACE_EVENT）

- **本质**：一次 `TRACE_EVENT(name, proto, args, tstruct, assign, print)` 声明，通过把同一个头文件反复 include 7 次（每次 include 前重定义一组底层宏如 `__field`/`__entry`/`__get_dynamic_array`），依次展开成：事件数据结构定义、偏移计算、trace_output 格式化、字段元信息、运行时取偏移、事件回调函数、事件类注册这 7 种完全不同的产物。
- **内核里解决的问题**：一个 tracepoint 要同时服务于 ftrace 文本输出、perf 二进制事件、BPF 读取等多种消费端，若每种消费端手写一遍字段列表，极易在新增字段时漏改某一处；多阶段宏展开保证"七种产物从同一份 `tstruct`/`print` 定义生成"。
- **骨架**：`include/trace/define_trace.h:19-36`（在 `CREATE_TRACE_POINTS` 定义时把 `TRACE_EVENT` 重定义为 `DEFINE_TRACE`），配合 `include/trace/stages/` 下 7 个文件各自把同一组底层宏重定义成不同含义。
- **槽位**：事件作者只写一次 `TRACE_EVENT(...)`（如 `include/trace/events/sched.h` 里的调度事件），指定 `proto`（原型）、`args`、`tstruct`（存储哪些字段）、`assign`（如何从参数填充字段）、`print`（如何格式化打印）。
- **不变式 / 唯一写法规则**（各阶段节选证据）：
  - stage1（`include/trace/stages/stage1_struct_define.h:5-21`）：`__field(type,item)` 展开为 `type item;`——生成事件存储结构体的成员声明。
  - stage3（`include/trace/stages/stage3_trace_output.h:5-19`）：`__entry` 展开为 `field`，`__get_dynamic_array` 展开为从 `__data_loc_xxx` 位域里解出偏移和指针——用于人类可读输出。
  - stage6（`include/trace/stages/stage6_event_callback.h:4-24`）：复用 stage3 宏又重新定义 `__entry` 为 `entry`、`__field`/`__array` 清空（这些字段的赋值已经在别处做了，这一阶段只处理动态数组的偏移写入）——用于事件触发时的实际回调代码。
  - 每阶段文件头注释明确写"Stage N definitions for creating trace events"，顺序固定，不可跳过或乱序 include。
- **强制手段**：纯预处理器机制；`define_trace.h` 文件头注释列出了 `TRACE_SYSTEM`/`TRACE_INCLUDE_FILE`/`TRACE_INCLUDE_PATH` 三个必须（或可选）由事件文件定义的宏，属于"写法文档化但靠约定"级别，无额外工具检查命名规范。
- **典型实现者**：`include/trace/events/sched.h`（任务要求的示例文件，未在本次会话内逐行展开其字段，仅确认 stages 机制本身）。
- **复现计数**：`include/trace/stages/` 下 7 个独立 stage 文件，均存在且各自职责不同（已逐一 Read 确认 stage1/stage3/stage6 三个，1/3/6 互不相同，推断 2/4/5/7 同样各自独立）。
- **7.0 现状**：该机制自早期内核起已存在且结构稳定，是内核里"单源多重展开"技巧最经典、最成熟的样板（比 LSM 的实现更早、更复杂，分了 7 个阶段而非 5 个）。
- **业务类比（猜想）**：审计/埋点 DSL——业务方声明一次"事件名 + 字段 + 格式化规则"，框架据此同时生成：存储 schema、日志格式化器、上报给监控系统的序列化代码、重放/调试用的读取器，避免埋点字段在 4 处手动同步。
- **与其它形状的关系**：和 09.1（LSM X-macro）是同一元形状（单源多重展开）在不同数据集上的独立复现，二者互证"X-macro 驱动多种产物生成"在内核里出现至少 3 处以上（加上 09.6 的 bpf_types.h）——满足五条判定标准里的复现性要求。
- **置信度**：高，但 stage2/4/5/7 四个文件本次未读，内容靠推断，标记为遗留疑问。

### 09.10 环形缓冲 reserve/submit-or-discard

- **本质**：往环形缓冲区写数据必须先"预留"一块定长空间拿到可写指针，写完之后要么"提交"（变成可被消费端读取的记录）要么"丢弃"（放弃这次写入但不影响已提交的记录），reserve 与 submit/discard 二选一且必须成对。
- **内核里解决的问题**：无锁/低锁环形缓冲里，"预留空间"和"决定这段空间最终是否真的要公开给读者"要分离——如果中途构造事件失败（如内存不足导致字符串字段写不全），可以安全撤销而不留下半成品记录。
- **骨架**：`kernel/bpf/ringbuf.c:540,587,600` 三个 `BPF_CALL` 分别对应 `bpf_ringbuf_reserve`、`bpf_ringbuf_submit`、`bpf_ringbuf_discard`；`kernel/trace/ring_buffer.c` 的 `ring_buffer_lock_reserve`/`ring_buffer_unlock_commit`/`ring_buffer_discard_commit`（任务指定文件名核对为 `ring_buffer.c`，具体 commit/discard 函数本次未逐行 Read，仅按文件名与 BPF 侧的三元对称关系推断存在同构实现，标记为部分核实）。
- **槽位**：调用方在 reserve 之后、submit/discard 之前的窗口里往返回的内存里写任意结构化数据；这段"往预留内存里填字段"的代码就是槽位。
- **不变式 / 唯一写法规则**：
  1. reserve 失败（返回 NULL）时不能调用 submit/discard。
  2. 每次成功的 reserve 必须恰好对应一次 submit 或一次 discard，不能两者都调用也不能都不调用。
  3. BPF 侧额外提供 `_dynptr` 变体（`bpf_ringbuf_reserve_dynptr`/`submit_dynptr`/`discard_dynptr`，`kernel/bpf/ringbuf.c:670,710,729`），用 `bpf_dynptr_kern` 包装同一套语义，说明该不变式被复制到了"动态指针"这个新接口上，而不是只在旧接口里维护。
- **强制手段**：验证器（09.5）在 BPF 侧会追踪 reserve 返回的指针必须被 submit/discard 消费，否则拒绝加载（与 09.8 的 acquire/release 配对检查同源机制）；内核态 trace ring_buffer 侧主要靠调用约定和注释（本次未找到专门的运行时断言证据，标记为低置信度部分）。
- **典型实现者**：`kernel/bpf/ringbuf.c`（BPF ringbuf map，唯一实现）；`kernel/trace/ring_buffer.c`（ftrace/perf 用的环形缓冲，文件存在但本次未展开读取）。
- **复现计数**：BPF 侧 3+3=6 个 `BPF_CALL` 函数（含 dynptr 变体），构成 2 组 reserve/submit/discard 三元组。
- **7.0 现状**：dynptr 变体是相对新的 API 扩展，说明该不变式随接口演进被有意识地保留和复制，而非偶然重复。
- **业务类比（猜想）**：两阶段提交的"占位-确认/回滚"模式——如订单系统里先预占库存名额，成功则确认扣减、失败则释放名额，不允许占而不决。
- **与其它形状的关系**：与 09.4（cred 的 prepare/commit/abort）、09.8（kfunc 的 acquire/release）同属本分区反复出现的"获取-处置二选一，必须配对"主题——这是跨至少 3 个独立子系统复现的强形状，建议在形状卡里合并成一个更高层的"配对资源生命周期"通用形状，而不是分别成卡。
- **置信度**：中（BPF 侧证据扎实，内核态 ring_buffer.c 侧 commit/discard 的具体行号本次未核实，需要后续会话补查 `kernel/trace/ring_buffer.c` 的 `ring_buffer_lock_reserve`/`ring_buffer_unlock_commit` 定义行号）。

### 09.11 一致性收敛的热补丁状态机（livepatch transition）

- **本质**：热补丁生效不是全局瞬间切换，而是每个任务携带自己的 `patch_state`（IDLE/PATCHED/UNPATCHED），在该任务经过安全点（如系统调用返回前）时由 `klp_try_switch_task` 尝试把它从当前态切到全局目标态 `klp_target_state`，配合 `TIF_PATCH_PENDING` 标志位做协作式、逐任务收敛。
- **内核里解决的问题**：内核函数可能在任意任务的调用栈深处执行，不能像用户态"停止世界"那样整体替换；必须保证每个任务要么完全在旧函数里、要么完全在新函数里，不允许同一任务栈上新旧版本混用（否则破坏调用约定/数据结构假设）。
- **骨架**：`kernel/livepatch/transition.c:26`（`static int klp_target_state = KLP_TRANSITION_IDLE;` 全局目标态）、`transition.c:117-146`（转换完成后的收尾：确认没有任务还带着 `TIF_PATCH_PENDING`，才把 `klp_target_state` 收回 `IDLE`）、`transition.c:305`（`klp_try_switch_task` 单任务尝试切换）；`kernel/livepatch/patch.c:80-100`（ftrace handler 里读 `func->transition`/`patch_state` 决定调旧函数还是新函数）。
- **槽位**：补丁作者只需声明式描述 `klp_patch`/`klp_object`/`klp_func`（要替换哪个符号、换成哪个新函数），状态切换的时序、安全点判断全部由框架负责，补丁作者不碰这部分。
- **不变式 / 唯一写法规则**：
  1. 全局只有一个 `klp_target_state`，所有任务最终都要收敛到它（`transition.c:92` 对 `replace` 累积补丁的特殊处理，`transition.c:158` 对回滚方向 `WARN_ON_ONCE(klp_target_state != KLP_TRANSITION_PATCHED)` 的前置断言）。
  2. 任务切换必须发生在"安全点"（不在被替换函数的调用栈里），由 `task_call_func` 等机制保证（`transition.c:364` 注释提到）。
  3. `TIF_PATCH_PENDING` 必须在任务真正完成切换后才清除（`transition.c:195` `test_and_clear_tsk_thread_flag`），清除前后顺序由内存屏障保证（`transition.c:187-195` 注释解释两处 order 要求）。
- **强制手段**：多处 `WARN_ON_ONCE` 运行时断言（`transition.c:123,130,158`）捕获状态机被违反的情况；ftrace handler 在每次函数调用时动态读 `patch_state` 决定分支（`patch.c:98-100`），是运行时强制而非一次性检查。
- **典型实现者**：`kernel/livepatch/core.c:1018,1053`（分别以 `KLP_TRANSITION_UNPATCHED`/`KLP_TRANSITION_PATCHED` 为目标态启动 `klp_init_transition`，对应禁用/启用补丁两个方向）。
- **复现计数**：`KLP_TRANSITION_{IDLE,PATCHED,UNPATCHED}` 三态贯穿 `core.c`/`patch.c`/`transition.c` 三个文件，单一子系统内部的复现（livepatch 是唯一实现者，不满足"3 个独立子系统"的跨子系统复现标准，但状态机结构本身足够典型，计入"种子之外"价值高的形状）。
- **7.0 现状**：机制与早期 livepatch 一致性模型一脉相承（"consistency model"是 livepatch 一开始就有的设计文档主题，`Documentation/livepatch/livepatch.rst` 存在），7.0 未发现重大改名。
- **业务类比（猜想）**：灰度发布/滚动升级的"每实例确认后才算完成"模型——如配置热更新系统里，不是广播一个新配置就算生效，而是每个工作进程在自己的安全点（如处理完当前请求后）主动拉取并确认切换，中心侧统计所有实例都确认后才认为升级完成，支持中途回滚。
- **与其它形状的关系**：与 09.12（pre/post 回调配对）构成热补丁这一个形状的两个互补层面（状态机负责"何时切"，回调负责"切换前后做什么业务初始化/清理"）；可以合并写进同一张形状卡的"骨架"与"槽位"小节。
- **置信度**：高。

### 09.12 pre 可失败、post 不可失败的回调配对（klp_callbacks）

- **本质**：热补丁对象级别提供 4 个可选回调槽：`pre_patch`/`post_patch`/`pre_unpatch`/`post_unpatch`，只有 `pre_patch` 有返回值（可以失败并阻止整个对象生效），其余 3 个都是 `void`（不可失败，只能做"尽力而为"的收尾）。
- **内核里解决的问题**：打补丁前可能需要做前置条件检查或准备工作（可以合理拒绝），但补丁一旦决定生效/失效，后续的收尾工作（如释放资源、恢复状态）不应该因为失败而让系统进入"补丁上了一半"的不确定状态。
- **骨架 / 不变式**：`include/linux/livepatch_external.h:26-51`：
```c
typedef int (*klp_pre_patch_t)(struct klp_object *obj);
typedef void (*klp_post_patch_t)(struct klp_object *obj);
typedef void (*klp_pre_unpatch_t)(struct klp_object *obj);
typedef void (*klp_post_unpatch_t)(struct klp_object *obj);

/**
 * struct klp_callbacks - pre/post live-(un)patch callback structure
 * ...
 * All callbacks are optional.  Only the pre-patch callback, if provided,
 * will be unconditionally executed.  If the parent klp_object fails to
 * patch for any reason, including a non-zero error status returned from
 * the pre-patch callback, no further callbacks will be executed.
 */
struct klp_callbacks {
	klp_pre_patch_t		pre_patch;
	klp_post_patch_t	post_patch;
	klp_pre_unpatch_t	pre_unpatch;
	klp_post_unpatch_t	post_unpatch;
	bool post_unpatch_enabled;
};
```
- **槽位**：补丁作者在 `struct klp_object` 里填 `callbacks` 字段的 4 个函数指针，均可选。
- **不变式 / 唯一写法规则**（注释原文即规范）：
  1. 只有 `pre_patch` 的返回值会被检查；非 0 则该对象的补丁整体不生效，后续回调（包括这个对象自己的 `post_patch`）都不会执行。
  2. `post_patch`/`pre_unpatch`/`post_unpatch` 是 `void`，框架无法感知它们"失败"，也不会因为它们而回滚状态机。
  3. `post_unpatch_enabled` 是一个独立的布尔开关，控制 `post_unpatch` 是否被调用（额外一层可关闭性，不是简单地"指针非空就调用"）。
- **强制手段**：类型签名本身强制（`pre_patch` 的函数指针类型是唯一一个有 `int` 返回值的，其余三个类型定义就是 `void`，想让 post 回调"失败"在类型层面就做不到）；文档注释是权威规范来源。
- **典型实现者**：`include/linux/livepatch_external.h` 是唯一权威定义（该文件服务于补丁生成工具链，即 objtool 生成的 "external" 紧凑表示，供模块加载时转换成内部 `klp_object` 结构）。
- **复现计数**：单一定义，1 处（不满足跨子系统复现，但不变式极其清晰、强制方式极其干净，适合作为"业务类比"的示范案例）。
- **7.0 现状**：`livepatch_external.h` 的存在（以及文件注释里提到"TODO make these the official API"）说明 7.0 正在把这套"外部/紧凑表示"过渡为热补丁生成工具链的标准接口，是一个进行中的 API 演进。
- **业务类比（猜想）**：上线前置校验 + 不可逆收尾——如审批流/发布系统里"上线前校验可以失败并阻止发布，上线后的收尾动作（发通知、清缓存）不应该因为某个失败而撤销已经生效的发布"，直接对应责任链模式里"前置守卫可拒绝、后置动作只做通知"的区分，可作为责任链形状卡的一个具体补充模式。
- **与其它形状的关系**：是 09.11 状态机在"对象初始化/清理"这一层面的配套机制。
- **置信度**：高（定义清晰，文档注释即权威说明），遗留疑问：实际内核态 `klp_object`（非 external 版）里 `callbacks` 字段类型是否完全等同未逐字核对，按同名字段推断一致。

### 09.13 规则表驱动的过滤/裁决（audit / IMA / seccomp）

- **本质**：三个独立子系统（审计、完整性度量、系统调用过滤）都采用同一种设计：声明式的"条件 + 动作"规则表，由用户态（audit、IMA policy）或 fork 时继承的方式（seccomp）装入内核，内核在固定检查点逐条匹配规则，命中后按预定义动作处理。
- **内核里解决的问题**：安全策略需要在不重新编译内核的前提下可配置、可审计，把"匹配什么条件、做什么处理"做成数据而不是代码。
- **骨架 / 槽位**：
  - audit：`struct audit_field`（`kernel/auditfilter.c` 引用其 `->type` 字段做 switch，支持 `AUDIT_SUBJ_USER`/`AUDIT_OBJ_TYPE` 等数十种字段类型，证据 `kernel/auditfilter.c:65-75`），规则由用户态 `auditctl` 下发，`kernel/auditsc.c` 里每任务的 `audit_context` 在系统调用执行期间累积信息，退出时统一发射（本次会话确认了 `audit_context` 的前向声明位置 `include/linux/audit.h:28`，内部字段展开未深入读取，标记为部分核实）。
  - IMA：`security/integrity/ima/ima_policy.c:100-122`（`struct ima_rule_entry` 字段 `action`/`func`/`mask`/`fsmagic`/`uid`/`gid`/`fowner` 等），内置规则数组示例（`ima_policy.c:150-157`）：
```c
static struct ima_rule_entry dont_measure_rules[] __ro_after_init = {
	{.action = DONT_MEASURE, .fsmagic = PROC_SUPER_MAGIC, .flags = IMA_FSMAGIC},
	{.action = DONT_MEASURE, .fsmagic = SYSFS_MAGIC, .flags = IMA_FSMAGIC},
	{.action = DONT_MEASURE, .fsmagic = TMPFS_MAGIC, .func = FILE_CHECK,
	 .flags = IMA_FSMAGIC | IMA_FUNC},
	...
};
```
  - seccomp：`include/uapi/linux/seccomp.h:38-46`，7 个 `SECCOMP_RET_*` 常量按数值大小编码优先级（`KILL_PROCESS`=0x80000000 最高位特殊，`KILL_THREAD`=0、`TRAP`=0x30000、`ERRNO`=0x50000、`USER_NOTIF`=0x7fc00000、`TRACE`=0x7ff00000、`LOG`=0x7ffc0000、`ALLOW`=0x7fff0000），`kernel/seccomp.c:404-423`（`seccomp_run_filters` 遍历 `f->prev` 链表，取所有已装载过滤器中"最严格"的裁决）。
- **不变式 / 唯一写法规则**：
  1. seccomp 过滤器栈只增不减（`kernel/seccomp.c:961` `filter->prev = current->seccomp.filter;`，新过滤器总是插入链表头、指向旧的作为 `prev`，fork 时整条链继承给子任务）。
  2. 三者都遵循"先匹配先生效"或"取最严"的确定性裁决规则，不依赖规则声明顺序之外的运行时状态。
  3. IMA 规则的 `flags` 位域标明该条规则实际设置了哪些条件字段（`IMA_FSMAGIC`/`IMA_FUNC` 等），避免"字段为 0 到底是没设置还是真的匹配 0"的歧义。
- **强制手段**：类型化的规则结构体 + 位域标志；seccomp 规则一旦加入 `prev` 链表不可移除（只能整体放弃执行该任务或 exec 清空，具体清空路径本次未深挖）。
- **典型实现者**：以上三处即三个独立子系统的唯一规则表实现，满足"至少 3 个互相独立的子系统"复现性标准。
- **复现计数**：IMA 内置 `dont_measure_rules` 示例数组至少 6 条；seccomp 7 个裁决常量；audit 字段类型数十种（`AUDIT_SUBJ_*`/`AUDIT_OBJ_*` 等，抽查命中 8 个仅在摘录片段里）。
- **7.0 现状**：三者均为内核长期稳定子系统，机制未见重大改名；`Documentation/userspace-api/seccomp_filter.rst` 文件存在确认文档同步。
- **业务类比（猜想）**：风控规则引擎——用"字段 + 操作符 + 值 + 动作"声明规则表，按固定优先级（如"最严格优先"或"先匹配优先"）确定性求值，而不是跑一段任意脚本；是仓库现有三个形状里明确缺失的"规则表"空白的直接填补候选。
- **与其它形状的关系**：与 09.1/09.2（LSM）同属"安全裁决"主题，但 LSM 是"多个独立实现者各自决策、短路式仲裁"，这里是"单一规则表、内部多条规则按优先级或顺序求值"，是两种不同粒度的裁决形状，适合在形状卡里并列对比而非合并。
- **置信度**：高（三个子系统的规则结构体证据扎实），`audit_context` 内部字段累积的具体实现本次未深入 `auditsc.c`，标记为遗留疑问。

### 09.14 分层只收紧的沙箱域（landlock）

- **本质**：进程先用一系列系统调用构建不可变的"规则集"（ruleset），再调用 `landlock_restrict_self` 把当前进程限制在该规则集下——此操作不可逆；子进程 fork 时继承父进程的 landlock domain 并可以叠加更严格的规则集，形成一条只能越收越紧的层级（hierarchy）链。
- **内核里解决的问题**：非特权进程需要能自我沙箱化（不依赖 root 配置 LSM 策略），同时要保证沙箱不能被子进程"放宽"——否则沙箱形同虚设。
- **骨架**：`security/landlock/task.c:44-55`：
```c
const struct landlock_hierarchy *walker;
...
for (walker = child->hierarchy; walker; walker = walker->parent) {
	if (walker == parent->hierarchy)
		/* @parent is in the scoped hierarchy of @child. */
```
  这段向上遍历 `hierarchy->parent` 链的写法，正是"子域只能是父域的严格子集"这一不变式在代码层面的具体体现：判断某个域是否是另一个域的祖先，只需单向遍历 `parent` 指针。
- **槽位**：应用程序通过 landlock 系统调用（本次未深入 UAPI 细节）声明"允许访问哪些路径/操作"，构建规则集本身是声明式的。
- **不变式 / 唯一写法规则**：
  1. `landlock_restrict_self` 一旦调用不可撤销（本次未在 `security/landlock/task.c` 中直接读到撤销相关代码，符合"沙箱不可逃逸"的预期，但未逐行核实实现，按文档 `Documentation/userspace-api/landlock.rst`存在推断为官方文档化行为）。
  2. 子域的 `hierarchy->parent` 指针固定指向创建它的父域，形成只读的单向链，新规则只能"叠加"限制，没有删除已继承限制的 API。
- **强制手段**：数据结构本身（单向 `parent` 指针，没有反向可变字段）使得"放宽限制"在 API 层面不存在对应操作，是"结构即约束"的例子。
- **典型实现者**：`security/landlock/task.c`、`security/landlock/fs.c`、`security/landlock/net.c`、`security/landlock/cred.c`（landlock 内部按钩子类别拆分成 4 个文件，各自 `security_add_hooks`，见 09.3 复现计数）。
- **复现计数**：单一子系统内部实现，未跨子系统复现（注册机制本身复用 09.3，但"分层只收紧"这个语义是 landlock 独有）。
- **7.0 现状**：`Documentation/userspace-api/landlock.rst` 存在，机制稳定；按任务种子假设描述与代码结构吻合（hierarchy 链式结构确认存在）。
- **业务类比（猜想）**：多租户权限收紧链——如子工作空间只能比父工作空间权限更严格，不能反向放宽，适合多级组织架构的权限继承模型（区别于一般 RBAC 的"继承=相同或更宽"，这里是"继承=相同或更严"）。
- **与其它形状的关系**：和 09.3（LSM 注册表）共享底层挂载机制，属于同一基础设施上的不同策略语义；和 09.13（规则表）里的 IMA/audit 不同，landlock 的"规则集"构建完之后是不可变且不可逆应用的，比普通规则表多一层"生效后只能更严、不能撤销"的约束，值得单独成卡。
- **置信度**：中（核心 hierarchy 遍历逻辑和注册机制证据扎实；规则集构建 API 本身和"不可逆"的具体代码路径本次未深入核实，遗留给后续核查 agent）。

## 种子假设核对

| 种子 | 结论（证实/部分证实/证伪） | 证据 | 说明 |
|---|---|---|---|
| 1. LSM_HOOK 一份清单多处展开 | 证实 | lsm_hooks.h:38-40,67-70；security.c:118-146,400-430；bpf_lsm.c:23-36；bpf/hooks.c:10-15 | 展开站点比种子假设列举的更多（还有 bpf nop 函数+BTF_SET 这一站），是预想之外的额外证据 |
| 2. LSM 栈式裁决，第一个非默认返回值终止 | 证实，但实现机制已变 | security.c:454-471 `call_int_hook` | 7.0 用 static_call+jump label+goto 短路实现，不再是 `list_for_each_entry` 遍历 `security_hook_list` 链表；`call_int_hook`/`lsm_blob_sizes`/`DEFINE_LSM` 均仍存在且命名未变 |
| 3. security_add_hooks/LSM_HOOK_INIT 注册表 | 证实 | lsm_init.c:340-378；lsm_hooks.h:136-140 | `security_add_hooks` 定义已从 security.c 移到新文件 `security/lsm_init.c`，职责未变 |
| 4. capable()/ns_capable() 单点检查 | 证实 | kernel/capability.c:361,414-418 | `capable()` 直接委托 `ns_capable(&init_user_ns, cap)`，与种子描述一致 |
| 5. prepare/commit/abort creds，RCU 不可变，override/revert 成对 | 证实，且有新写法 | kernel/cred.c:179,368,448；cred.h:179-195,282-287 | 新增 `DEFINE_CLASS`/`scoped_class`/`scoped_with_creds` 作用域守卫，把"必须配对"从注释约定升级为编译器强制的 C23 风格 guard，是比种子假设更强的机制 |
| 6. seccomp 过滤器栈只增不减、取最严裁决、fork 继承、user notification | 证实 | seccomp.h:38-46；seccomp.c:404-423,961 | 7 个 `SECCOMP_RET_*` 常量按数值大小编码优先级，`->prev` 链表只增不减 |
| 7. bpf_check 先验证后挂载，bpf_types.h 是 X-macro 表，bpf_link 统一生命周期 | 证实 | verifier.c:25954 起；bpf_types.h:4-37；bpf.h:1846-1861（`bpf_link_ops`） | 均存在，命名未变 |
| 8. struct_ops 的 init/init_member/check_member/reg/unreg/validate | 证实，且发现 `update` 额外字段 | bpf.h:1987-2004 | 种子未提到的 `update(kdata, old_kdata, link)` 回调（支持热更新 ops 表而不走 unreg/reg），是额外发现 |
| 9. kfunc BTF_ID_FLAGS 声明 acquire/release 等契约 | 证实 | btf.h:18-71 | 实际有 15 个 KF_* 标志，比种子举例的 KF_ACQUIRE/KF_RELEASE 更丰富（含 KF_SLEEPABLE/KF_DESTRUCTIVE/KF_RCU 等） |
| 10. TRACE_EVENT 多阶段展开，关闭时零开销 | 证实 | define_trace.h:19-36；stages/stage{1,3,6}*.h | 确认 7 个 stage 文件存在，抽查 3 个内容互不相同 |
| 11. ring_buffer reserve/commit/discard，BPF ringbuf 同构 | 部分证实 | ringbuf.c:540,587,600,670,710,729 | BPF 侧证据扎实；内核态 `kernel/trace/ring_buffer.c` 的 `ring_buffer_lock_reserve`/`unlock_commit` 具体行号本次未核实，只确认文件存在 |
| 12. 事件触发器 event_command 注册表 | 证实 | kernel/trace/trace.h:2060（注：种子假设认为在 include/linux/trace_events.h，实际定义已在 kernel/trace/trace.h） | 位置与种子假设不同，内容未深入核实细节 |
| 13. register_kprobe/ftrace_ops 动态插桩注册 | 证实（仅确认存在，未深入） | kernel/kprobes.c:1708 | `register_kprobe` 存在，细节未展开 |
| 14. perf struct pmu 事务式调度 start_txn/commit_txn/cancel_txn | 证实 | include/linux/perf_event.h:486,495,502 | 三个回调均存在 |
| 15. audit_context 累积、规则表字段/操作符/值 | 部分证实 | kernel/auditfilter.c:65-116；include/linux/audit.h:28 | 规则表（`audit_field`）证据扎实；`audit_context` 内部字段累积机制本次只确认其存在前向声明，未深入 `auditsc.c` |
| 16. IMA 策略规则表（action+条件） | 证实 | ima_policy.c:100-157 | `ima_rule_entry` 字段齐全，内置规则数组示例确认 |
| 17. landlock 规则集构建后 restrict_self 不可逆，分层只收紧 | 部分证实 | landlock/task.c:44-55 | hierarchy 链式结构证实；"不可逆"这一具体代码路径本次未深入核实 |
| 18. livepatch klp_patch/object/func 声明式，逐任务安全点切换，pre 可失败 post 不可失败，shadow variable | 证实 | transition.c:26,117-146,305；patch.c:80-100；livepatch_external.h:26-51；livepatch.h:200-201（klp_shadow_alloc/get） | 全部核实存在 |
| 19. 故障注入 should_fail/DECLARE_FAULT_ATTR/ALLOW_ERROR_INJECTION | 证实（仅确认存在） | fault-inject.h:53,56；fault-inject.c:182 | `ALLOW_ERROR_INJECTION` 本次未在摘录中直接看到宏定义，但 `should_fail`/`DECLARE_FAULT_ATTR` 确认存在 |
| 20. key_type 注册（instantiate/update/revoke/destroy/describe） | 部分证实 | key-type.h:64-84 | `struct key_type` 结构体存在，摘录片段未覆盖到 instantiate/update/revoke/destroy 具体字段行号，仅看到 `vet_description` 等前几个字段 |
| 21. BPF cgroup 钩子 BPF_F_ALLOW_OVERRIDE/BPF_F_ALLOW_MULTI 继承语义 | 证实 | include/uapi/linux/bpf.h:1200-1212 | 文档注释确认两种 flag 的 FIFO 多重执行等语义 |

## 种子之外的发现

1. **作用域守卫（`DEFINE_CLASS`/`scoped_class`）是贯穿本分区的新增强制机制**：不止 cred（09.4），这种 C23 风格的"离开作用域自动清理"写法正在把"必须配对调用"这类不变式从注释约定升级为编译器强制，是比旧版内核更强的强制手段，值得在形状卡的"强制手段"维度专门提炼成一个可迁移的子形状（"作用域守卫"）。
2. **struct_ops 新增 `update` 回调支持热更新**：不走 unreg/reg 整个周期，而是原地替换 ops 表内容，这是比种子假设更细的生命周期粒度，提示"注册表"类形状除了增/删还可能需要"原地更新"这第三种操作。
3. **BPF LSM 自身就是用 LSM 的 X-macro 机制实现的**（`security/bpf/hooks.c`+`kernel/bpf/bpf_lsm.c`）：所有 LSM 钩子先被展开成弱符号 nop 函数并收进一个 BTF ID 集合，再被包装成一张标准的 `security_hook_list`，然后 BPF 程序通过 `BTF_SET` 校验只能 attach 到这批 nop 桩函数上。这是"框架用自己的扩展机制实现下一层扩展点"的递归样例，对应业务系统里"插件系统本身也是用插件机制搭的"这种自举设计，值得作为独立的业务类比亮点。

## 本分区特别问题的回答

- **LSM_HOOK 条目总数**：275（`grep -c "LSM_HOOK(" include/linux/lsm_hook_defs.h`）。
- **`lsm_hook_defs.h` 被 include 的位置及各自展开**：security/security.c 三处（静态调用定义 L118-124、静态调用表初始化 L138-146、默认值常量 L422-430）；include/linux/lsm_hooks.h 两处（union security_list_options L38-40、lsm_static_calls_table L67-70）；kernel/bpf/bpf_lsm.c 两处（nop 函数生成 L23-28、BTF_SET 收集 L31-36）；security/bpf/hooks.c 一处（security_hook_list 数组 L10-15）。合计 5 个语义不同的展开目的地（security.c 内 3 个子用途、lsm_hooks.h 2 个类型定义、bpf_lsm.c+bpf/hooks.c 共同构成"BPF 自己实现一个 LSM"这一个整体用途）。
- **`security_*()` 调用点在 security/ 之外的总数**：约 1337 处字面匹配（`rg -o "\bsecurity_[a-z_]+\(" -g '!security/*' --type c | wc -l`），其中含少量头文件里的函数声明噪声，抽查 3 处（net/iucv/af_iucv.c、include/linux/security.h、fs/file.c）确认模式匹配基本准确。
- **int 钩子、void 钩子、特殊钩子的合并规则**：int 钩子走 `call_int_hook`，第一个 `R != LSM_RET_DEFAULT(HOOK)` 的实现终止并返回该值（security.c:463-471）；void 钩子走 `call_void_hook`，无条件跑完所有已启用实现，没有"终止"概念（security.c:448-451）；本次未发现除 int/void 之外的"特殊钩子"合并规则（如种子假设可能期待的"覆盖式"合并），`DECLARE_LSM_RET_DEFAULT_##RET` 只对 `void`/`int` 两种 token 有定义（security.c:423-425），其它 RET 类型会编译失败，说明 7.0 里钩子返回类型确实只有这两种。
- **BPF 验证器验证哪几类性质**：从 `bpf_check` 主干调用序列可见至少涵盖：子程序/BTF 合法性（`check_subprogs`/`check_btf_info`）、控制流图合法性与可终止性（`check_cfg`/`compute_postorder`/`compute_scc`——SCC 分析暗示对有界循环的终止性证明）、寄存器/栈活跃性与内存安全（`bpf_stack_liveness_init`/`compute_live_registers`/`check_max_stack_depth`）、attach 目标类型匹配（`check_attach_btf_id`）、主流程与子程序的类型与资源安全检查（`do_check_main`/`do_check_subprogs`，内部含 acquire/release 引用计数与 irq/锁状态配对追踪，证据 verifier.c:1237,1254）、上下文访问改写（`convert_ctx_accesses`）。验证失败通过 `verbose(env, fmt, ...)` 写入 `env->log`，每条消息是定位到具体寄存器/指令的人类可读说明（抽查如 L392-403 对寄存器取值范围不符的详细打印、L3098-3171 对子程序/异常回调不合法的具体原因说明）。kfunc 标志全集（15 个，见 09.8）覆盖：获取/释放配对（ACQUIRE/RELEASE）、空值可能性（RET_NULL）、睡眠能力（SLEEPABLE）、破坏性操作标记（DESTRUCTIVE）、RCU/受信任指针要求（RCU）等，具体语义文档化在 `Documentation/bpf/kfuncs.rst`（本次仅确认文件存在，未逐条读取）。
- **`TRACE_EVENT` 多阶段展开，各阶段产物**：已读 3/7 阶段——stage1（结构体字段定义，`__field`→`type item;`）、stage3（人类可读输出格式化，`__entry`→`field`，提供 `__get_dynamic_array`/`__get_str` 等访问宏）、stage6（事件触发时的回调代码，复用 stage3 的访问宏又重定义 `__entry`→`entry`，把动态数组字段的偏移实际写入 `__entry` 结构）。stage2/4/5/7（数据偏移计算、字段元信息表、运行时取偏移、事件类定义）本次未读，仅确认文件存在（`include/trace/stages/` 目录列出全部 7 个文件名），标记为遗留。
- **livepatch 一致性模型的状态和转移**：三态 `KLP_TRANSITION_{IDLE, PATCHED, UNPATCHED}`（全局目标态 `klp_target_state`，任务级当前态 `task->patch_state`）；转移由 `klp_init_transition(patch, 目标态)` 发起（core.c:1018 发起 UNPATCHED 方向即禁用补丁、core.c:1053 发起 PATCHED 方向即启用补丁），期间每个任务靠 `TIF_PATCH_PENDING` 标志+安全点检测，由 `klp_try_switch_task` 尝试把 `task->patch_state` 切到 `klp_target_state`；全部任务确认切换完成后，`klp_complete_transition`（transition.c:117-146）把 `klp_target_state` 收回 `IDLE` 并清空各任务的 `patch_state`。ftrace 层的调用分发（patch.c:80-100）在每次目标函数被调用时读该函数所属对象的 `transition`/全局 `patch_state`，决定跳旧实现还是新实现，是转移期间"新旧并存、按任务区分"的具体落地点。

## 本分区最值得产品化的 3 个形状及理由

1. **09.1/09.9（单源多重展开，X-macro 清单驱动代码生成）**：复现性最强（LSM、BPF 类型表、tracepoint 三处独立实例），槽位性极清晰（一行声明驱动多处产物），直接可迁移为"业务字段/事件声明一次，自动生成存储结构、校验代码、序列化、埋点"的代码生成器模式，填补仓库现有三个形状里"声明一次多处同步"的空白。
2. **09.2+09.3（LSM 栈式裁决 + 有限槽位注册表）**：是"插件化检查点"的完整样板——声明式注册、固定槽位上限超限即报错（而非静默失败）、短路式仲裁、静态分支做零开销关闭，直接对应业务系统里"多个风控/审批扩展点插件，第一个拒绝生效"的场景，且有强制手段（panic/类型系统）可直接迁移为"编译期/启动期报错"的落地风格要求。
3. **09.11+09.12（livepatch 状态机 + pre/post 回调配对）**：填补仓库现有形状里"对象生命周期"和"跨步骤补偿回滚"的空白——提供了一个"声明式描述 + 全局目标态 + 逐实例安全点收敛 + pre 可拒绝/post 不可拒绝"的完整样板，可直接类比灰度发布/配置热更新系统的设计。

## 未能完成或没有把握的部分

- 内核态 `kernel/trace/ring_buffer.c` 的 `ring_buffer_lock_reserve`/`unlock_commit`/`discard_commit` 具体行号未核实（09.10，部分证实）。
- `include/trace/stages/` 的 stage2/4/5/7 四个文件内容未读（09.9/特别问题，推断其存在但产物细节未验证）。
- `kernel/auditsc.c` 里 `audit_context` 累积字段的具体实现、`kernel/trace/trace_events_trigger.c` 的 hist trigger 细节、`kernel/kprobes.c`/`kernel/events/core.c` 的 `struct pmu` 以外细节、`security/keys/` 的 `key_type` 完整字段列表（instantiate/update/revoke/destroy）、landlock "不可逆"具体代码路径——均只做了存在性确认，未深入读取完整证据，建议核查 agent 对 09.13/09.14/特别问题中标注"部分证实"的条目重点复核。
