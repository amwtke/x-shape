# S30 单一事实源：源码走读

> 规格卡：[S30 单一事实源](../S30-single-source.md)｜源码：Linux 7.0｜实例：KVM x86 的 `kvm-x86-ops.h` 操作清单
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一份清单只写一次，枚举、名字、分发表、文档这些需要它的地方都从这一份生成；加一项只改一处。

- **生活里**：公司通讯录只维护一份，门禁、邮箱、考勤都从它同步。
- **业务里**：错误码清单同时生成枚举、提示文案和文档；接口定义（OpenAPI、protobuf）同时生成服务端骨架、客户端和文档。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S28 声明式字段表](../S28-declarative-field-table.md)、[S23 规则表](../S23-rule-table.md)、[S05 例外表](../S05-quirk-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 KVM x86 的回调清单：`arch/x86/include/asm/kvm-x86-ops.h` 只列条目，三个消费者各自定义「一项怎样展开」后引入它，分别生成声明、定义和运行期更新。AMD 的 `svm_x86_ops` 是填扩展点的实现者。读完能看到清单、三个展开点、一个实现者，以及缺展开宏和缺必填回调各由谁发现。

## 1. 框架这边：清单与三个展开点
<!-- src: arch/x86/include/asm/kvm-x86-ops.h:16-25 -->
```c
KVM_X86_OP(check_processor_compatibility)
KVM_X86_OP(enable_virtualization_cpu)
KVM_X86_OP(disable_virtualization_cpu)
KVM_X86_OP(hardware_unsetup)
KVM_X86_OP(has_emulated_msr)
KVM_X86_OP(vcpu_after_set_cpuid)
KVM_X86_OP(vm_init)
KVM_X86_OP_OPTIONAL(vm_destroy)
KVM_X86_OP_OPTIONAL(vm_pre_destroy)
KVM_X86_OP_OPTIONAL_RET0(vcpu_precreate)
```
<!-- src: arch/x86/include/asm/kvm_host.h:2015-2019 -->
```c
#define KVM_X86_OP(func) \
	DECLARE_STATIC_CALL(kvm_x86_##func, *(((struct kvm_x86_ops *)0)->func));
#define KVM_X86_OP_OPTIONAL KVM_X86_OP
#define KVM_X86_OP_OPTIONAL_RET0 KVM_X86_OP
#include <asm/kvm-x86-ops.h>
```
<!-- src: arch/x86/kvm/x86.c:145-150 -->
```c
#define KVM_X86_OP(func)					     \
	DEFINE_STATIC_CALL_NULL(kvm_x86_##func,			     \
				*(((struct kvm_x86_ops *)0)->func));
#define KVM_X86_OP_OPTIONAL KVM_X86_OP
#define KVM_X86_OP_OPTIONAL_RET0 KVM_X86_OP
#include <asm/kvm-x86-ops.h>
```
读法：
- 清单文件里每行只有一个宏调用和一个名字，没有逻辑（S30-R1）；`KVM_X86_OP`、`KVM_X86_OP_OPTIONAL`、`KVM_X86_OP_OPTIONAL_RET0` 三个宏名就是「必填与选填标记」那一列。
- `arch/x86/include/asm/kvm_host.h:2015-2019`：第一个展开点，把每一项展开成 `DECLARE_STATIC_CALL`，最后一行 `#include <asm/kvm-x86-ops.h>` 才引入清单。
- `arch/x86/kvm/x86.c:145-150`：第二个展开点，同一份清单这次展开成 `DEFINE_STATIC_CALL_NULL`；两个选填宏在这里都直接等于 `KVM_X86_OP`，说明声明和定义不区分必填选填。
- 两个展开点都是「先定义宏、再引入清单」（S30-R3）；新增一项只在清单里加一行，这两处不用改（S30-R7）。

<!-- src: arch/x86/kvm/x86.c:10001-10013 -->
```c
static inline void kvm_ops_update(struct kvm_x86_init_ops *ops)
{
	memcpy(&kvm_x86_ops, ops->runtime_ops, sizeof(kvm_x86_ops));

#define __KVM_X86_OP(func) \
	static_call_update(kvm_x86_##func, kvm_x86_ops.func);
#define KVM_X86_OP(func) \
	WARN_ON(!kvm_x86_ops.func); __KVM_X86_OP(func)
#define KVM_X86_OP_OPTIONAL __KVM_X86_OP
#define KVM_X86_OP_OPTIONAL_RET0(func) \
	static_call_update(kvm_x86_##func, (void *)kvm_x86_ops.func ? : \
					   (void *)__static_call_return0);
#include <asm/kvm-x86-ops.h>
```
- `kvm_ops_update` 是第三个展开点，这里三个宏各不相同：`KVM_X86_OP` 多了 `WARN_ON(!kvm_x86_ops.func)`，`KVM_X86_OP_OPTIONAL` 直接更新，`KVM_X86_OP_OPTIONAL_RET0` 在回调为空时换成 `__static_call_return0`。清单里的标记在这里才产生三种不同的行为。

## 2. 业务这边：一个实现者写了什么
<!-- src: arch/x86/kvm/svm/svm.c:5139-5146 -->
```c
.vcpu_precreate = svm_vcpu_precreate,
.vcpu_create = svm_vcpu_create,
.vcpu_free = svm_vcpu_free,
.vcpu_reset = svm_vcpu_reset,

.vm_size = sizeof(struct kvm_svm),
.vm_init = svm_vm_init,
.vm_destroy = svm_vm_destroy,
```
<!-- src: arch/x86/kvm/svm/svm.c:1254-1257 -->
```c
static int svm_vcpu_precreate(struct kvm *kvm)
{
	return avic_alloc_physical_id_table(kvm);
}
```
<!-- src: arch/x86/kvm/svm/svm.c:5083-5089 -->
```c
static void svm_vm_destroy(struct kvm *kvm)
{
	avic_vm_destroy(kvm);
	sev_vm_destroy(kvm);

	svm_srso_vm_destroy();
}
```
读法：
- `arch/x86/kvm/svm/svm.c:5128` 的 `svm_x86_ops` 是 AMD 实现填写的回调表；摘录里的 `.vcpu_precreate`、`.vm_init`、`.vm_destroy` 三个名字，与清单里 `KVM_X86_OP_OPTIONAL_RET0(vcpu_precreate)`、`KVM_X86_OP(vm_init)`、`KVM_X86_OP_OPTIONAL(vm_destroy)` 一一对应。
- 清单决定「有哪些回调、哪些必填」，实现者决定「每个回调做什么」；`svm_vcpu_precreate` 的函数体只有一行，返回 `avic_alloc_physical_id_table(kvm)` 的结果；`svm_vm_destroy` 依次调用三个清理函数。
- `.vm_size` 不在上面的清单摘录范围内，是 `struct kvm_x86_ops` 里的普通字段，不经过这套展开。
- `vcpu_precreate` 在清单里是 `_RET0` 变体：实现者不填时，`kvm_ops_update` 会换成返回 0 的函数，所以这里填与不填都合法。

## 3. 检查：写错了谁来拦
<!-- src: arch/x86/include/asm/kvm-x86-ops.h:2-4 -->
```c
#if !defined(KVM_X86_OP) || !defined(KVM_X86_OP_OPTIONAL)
BUILD_BUG_ON(1)
#endif
```
<!-- src: arch/x86/include/asm/kvm-x86-ops.h:152-154 -->
```c
#undef KVM_X86_OP
#undef KVM_X86_OP_OPTIONAL
#undef KVM_X86_OP_OPTIONAL_RET0
```
读法：
- 清单文件开头的 `BUILD_BUG_ON(1)`：谁在没定义 `KVM_X86_OP` 或 `KVM_X86_OP_OPTIONAL` 的位置引入清单，预处理后留下一条必然失败的断言，编译期就挡住。这是 S30-R1 里引用的那一处强制。
- 清单末尾的三条 `#undef`：展开点不用自己撤销宏，引擎替它做了，所以「定义后撤销」在这套清单里由清单文件负责。但 `kvm_ops_update` 里的 `__KVM_X86_OP` 不在这三条里，要靠它自己的 `#undef __KVM_X86_OP`（`arch/x86/kvm/x86.c:10014`）。
- 必填回调漏填：`KVM_X86_OP(func)` 在 `kvm_ops_update` 里展开成 `WARN_ON(!kvm_x86_ops.func)`（`arch/x86/kvm/x86.c:10008`），只在运行期告警，不阻止加载；这是这套机制里最弱的一档。
- 回调表里有字段而清单里没有登记，这一类错误没有检查，只靠约定（卡的 S30-R2 一行也这样记录）。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：清单只含条目 | `arch/x86/include/asm/kvm-x86-ops.h:16-25` 的 `KVM_X86_OP` 各行 |
| 固定流程 2：消费者先定义展开方式再引入 | `arch/x86/include/asm/kvm_host.h:2015-2019`、`arch/x86/kvm/x86.c:145-150`、`arch/x86/kvm/x86.c:10005-10013` |
| 固定流程 4：覆盖校验 | `arch/x86/include/asm/kvm-x86-ops.h:3` 的 `BUILD_BUG_ON`，`arch/x86/kvm/x86.c:10008` 的 `WARN_ON` |
| 扩展点：清单条目 | `arch/x86/include/asm/kvm-x86-ops.h:22` 的 `vm_init` 等 |
| 扩展点：展开点宏 | 三处 `#define KVM_X86_OP` |
| 扩展点：必填与选填标记 | `arch/x86/include/asm/kvm-x86-ops.h:23-25` 的 `KVM_X86_OP_OPTIONAL` 与 `KVM_X86_OP_OPTIONAL_RET0` |
| S30-R1 清单里不放逻辑 | `arch/x86/include/asm/kvm-x86-ops.h:16-25` |
| S30-R2 每个展开点处理每一项 | 同一份清单被三处引入，不写兜底分支；必填缺失只有 `WARN_ON` |
| S30-R3 先定义后撤销 | `arch/x86/include/asm/kvm-x86-ops.h:152-154` 的 `#undef`，`arch/x86/kvm/x86.c:10014` 的 `#undef __KVM_X86_OP` |
| S30-R7 新增一项加一行 | 实现者 `arch/x86/kvm/svm/svm.c:5145` 的 `.vm_init`，不改三个展开点 |

## 5. 再看一处（可选）
<!-- src: security/bpf/hooks.c:10-16 -->
```c
static struct security_hook_list bpf_lsm_hooks[] __ro_after_init = {
	#define LSM_HOOK(RET, DEFAULT, NAME, ...) \
	LSM_HOOK_INIT(NAME, bpf_lsm_##NAME),
	#include <linux/lsm_hook_defs.h>
	#undef LSM_HOOK
	LSM_HOOK_INIT(inode_free_security, bpf_inode_storage_free),
};
```
这是 LSM 清单 `include/linux/lsm_hook_defs.h` 的一个展开点，用法与 KVM 相同：先定义 `LSM_HOOK`，引入清单，再 `#undef`。不同的是这里展开出的是 `LSM_HOOK_INIT(NAME, bpf_lsm_##NAME)` 的数组项，而且数组末尾还手写了一项 `inode_free_security`，不属于清单展开的部分。
