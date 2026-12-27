<!-- 由 tools/build_skill.py 从 shapes/S14-deferred-readiness.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S14-deferred-readiness.md -->

# S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）

> **一句话**：单元发现依赖还没就绪，就返回专用的「稍后再试」结果并撤干净自己；引擎维护挂起名单，每当有新东西就绪就重新驱动名单。组合对象由主件声明需要哪些部件，部件到齐时引擎统一绑定，任何部件离开时统一解绑。
> **属于**：[X02 自注册与装配](X02-self-registration.md)｜**填补的空白**：生命周期｜**证据**：5 个独立子系统（驱动模型、媒体子设备装配、音频声卡绑定、USB gadget 组合、input 晚绑定），置信度 高（聚合装配，三处各自独立实现），中（延迟重试：「挂起名单加整单重试」只有驱动模型一处独立实现，见第 4 节的独立性说明）
> **来源笔记**：z01 01.7、01.8、01.9、01.12、01.E3；z11 11.12、种子之外的发现第 3 条；z12 12.10、12.12；z10 10.2、10.6

## 1. 什么时候用

- 业务文档写「发货要等支付、库存、风控三个结果都到了才能做」，三者到达顺序不定，由不同团队的模块各自产生。
- 写「服务 A 启动前要先等 B、C 就绪」「启动顺序按依赖决定，不要写死先后」。
- 流程图里有汇合节点：多条分支都完成才往下走，并且某条分支被撤回时，汇合后的结果要整体收回。
- 写「某个能力由几个独立模块组成，全部到位才对外开放，任何一个下线就整体关闭」。
- 写「下游可以没有：没有就跳过，有就接上」，并且下游之后才出现时也要能接上。
- 写「等不到就超时，超时后按失败处理并说明在等谁」。

**不适用的情况，以及容易混淆的构形**

- 同一个单元失败后立刻整体重做，凭据来自自己的冲突检测：用 **S13 乐观重试环**。区别在于谁触发下一次：S13 是单元自己发现冲突，引擎立刻把同一个单元重做一遍，单元不被挂起；S14 是单元撤干净后被挂到名单上，重新执行要等「别的对象就绪」这个外部事件，等待期间不占执行权。
- 多方先逐个表态，全体同意才做，有人拒绝要通知已同意者取消：用 **S10 三段式协商**。S14 的部件不是在表态，而是在「到场」。
- 只要求一串步骤依次做完、失败逆序撤销：用 **S08 可逆步骤梯**或 MyLuncher 的顺序步骤。
- 对象的发布与释放顺序（发布是创建的最后一步）：用 **S15 两段式生命周期**。S14 常和它一起用，聚合体的「就绪」标记放在绑定的最后一步。
- 等待是为了排空在途请求，而不是等依赖：用 **S16 关闸排空**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

**A. 单元级延迟**

1. 引擎调用单元的启动函数。单元获取依赖；拿不到就返回专用结果「稍后再试」，并在返回前撤销自己已做的一切。
2. 引擎看到该结果，把单元登记到挂起名单（`drivers/base/dd.c:133` 的 `driver_deferred_probe_add`，`:139` 的 `list_empty` 防止重复登记），不当作失败。
3. 任何一次成功就绪，引擎把整个挂起名单移到活动名单并唤醒工作线程重新驱动（`drivers/base/dd.c:176-200` 的 `driver_deferred_probe_trigger`，成功绑定后在 `drivers/base/dd.c:478-479` 先 `driver_deferred_probe_del` 再触发）。重新驱动不看「是谁就绪了」，一律整单重试。
4. 单元在重试中仍拿不到依赖，再次返回「稍后再试」，回到第 2 步；探测期间若又有触发发生，引擎补触发一次（`drivers/base/dd.c:889-902` 的 `driver_probe_device`，比较 `deferred_trigger_count`），避免丢信号。
5. 超时后，依赖检查函数不再返回「稍后再试」，改返回失败 `-ETIMEDOUT`（`drivers/base/dd.c:289-302`），同时引擎把仍在名单里的单元及其原因逐个打印（`drivers/base/dd.c:305-318` 的 `deferred_probe_timeout_work_func`，打印 `deferred_probe_reason`）。

**B. 聚合装配**

1. 主件注册时带一份「需要哪些部件」的匹配清单（`component_master_add_with_match`，`drivers/base/component.c:512`）。
2. 每个部件独立启动并向引擎登记（`component_add`）。主件登记时与部件登记时，引擎都重新判定是否到齐（`drivers/base/component.c:227-260` 的 `try_to_bring_up_aggregate_device`、`:262-274` 的 `try_to_bring_up_masters`）。
3. 没到齐就静默返回成功，什么也不绑；到齐才调主件的 `bind`，由它调 `component_bind_all` 按清单顺序逐个绑定部件，中途失败则对已绑的逆序解绑（`drivers/base/component.c:695-727`）。
4. 任一部件离开（`component_del`，`drivers/base/component.c:820`）时，引擎先对整体解绑（`take_down_aggregate_device`，`:278`），再摘掉该部件。重新到齐时回到第 3 步。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 单元启动函数 | 获取依赖、做事；依赖缺失返回「稍后再试」 | 是 | 无缺省 | 引擎首次驱动和每次重新驱动；返回「稍后再试」前不得留下副作用 |
| 依赖声明 | 获取时发现，或事先声明成图 | 是 | 无声明则只能靠获取时发现 | 启动函数内，或定义构建期 |
| 未就绪原因 | 记录在等谁 | 否 | 引擎只记「在等」，没有原因 | 返回「稍后再试」的同一行里记录 |
| 部件清单（主件） | 需要哪些部件，如何匹配 | 聚合时必填 | 清单为空则立刻到齐 | 主件登记时 |
| 部件的 bind / unbind | 部件被主件接纳或移出 | 聚合时必填 | 无缺省 | 到齐后、离开时；持引擎的锁 |
| 主件的 bind / unbind | 部件到齐后创建整体、离开时拆掉整体 | 聚合时必填 | 无缺省 | 同上 |
| 可选依赖 | 缺了也能工作的依赖 | 否 | 按「必需」处理 | 获取时由获取方式声明 |

### 设计旋钮

- **依赖怎样声明**：代码里获取时发现（驱动在启动函数里取时钟、电源，取不到就返回稍后再试）；事先声明成图（device link 的 supplier 到 consumer 边，`drivers/base/core.c:727`，固件描述可自动生成边，未就绪则 core 自己返回稍后再试，`drivers/base/core.c:1066`）；主件持匹配清单（component、v4l2-async）。越靠后越声明式，也越容易在定义期检查。
- **重新驱动的触发时机**：任何一次成功绑定后整单重试（`drivers/base/dd.c:479`）；部件到达时只评估相关主件（`drivers/base/component.c:227-260`，`component->adev != adev` 则跳过，`drivers/base/component.c:239`）；子设备到达时匹配后再尝试完成（`drivers/media/v4l2-core/v4l2-async.c:840-852`）。
- **超时**：`deferred_probe_timeout` 默认 10 秒（仅在 `CONFIG_MODULES` 下，`drivers/base/dd.c:260-264`），超时后转为失败。聚合装配没有自己的超时，只受主件所属单元的超时约束。
- **可选依赖**：获取方式带「可选」后缀，缺失得到空对象，后续接口都当作无操作（`include/linux/clk.h:626-631`，文档写缺失时返回 NULL 作为 `dummy clk`，函数是 `devm_clk_get_optional`；`clk_enable` 对空对象直接返回成功，`drivers/clk/clk.c:1394-1397`）。
- **部件离开时整体怎么办**：component 整体解绑，等重新到齐再装配（`drivers/base/component.c:820-840`）；v4l2-async 对该子设备单独解绑（`drivers/media/v4l2-core/v4l2-async.c:394`）；USB gadget 绑定失败整体回滚。
- **「已就绪」标记的位置**：放在最后一步。ASoC 声卡在注册声卡之后才置 `instantiated`（`sound/soc/soc-core.c:2305`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X02-self-registration.md](https://github.com/amwtke/x-shape/blob/master/formal/X02-self-registration.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 单元依赖的「到达进度」要不要落盘，决定重启后是否记得 | 落地时要定 |
| 单元停止要按和启动相反的顺序，且停止不能和启动交错 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 单元不轮询也不睡眠等依赖，缺依赖就返回专用「稍后再试」 | 驱动文档：依赖未就绪时返回 `-EPROBE_DEFER`，由 core 入名单稍后重试（`Documentation/driver-api/driver-model/driver.rst:171-176`）；core 自己在 supplier 未就绪时也这样返回（`drivers/base/core.c:1066`） | 仅约定；引擎侧只负责识别该返回值（`drivers/base/dd.c:648`、`:894`） |
| R2 | 返回「稍后再试」前自己不留副作用，越早返回越好；已创建子设备后不得返回 | 文档警告：已注册子设备后再返回会造成 probe 无限循环（`Documentation/driver-api/driver-model/driver.rst:175-185`）；部件绑定失败时，该部件的资源组整体释放（`drivers/base/component.c:633-675`） | 部件一侧由资源组强制；单元一侧「仅约定」，没有找到对「先建子设备再 defer」的机器检查（笔记结论，本次未找到检查脚本） |
| R3 | 未就绪的原因要记录且可查询 | `dev_err_probe` 对 defer 不打错误而记下原因（`drivers/base/core.c:5063`、注释 `:5025-5060` 一带），原因经 debugfs `devices_deferred` 查看（`drivers/base/dd.c:347`），超时时逐个告警（`drivers/base/dd.c:316-317` 的 `deferred_probe_pending_list`、`deferred_probe_reason`） | 统一入口函数；调用点是否使用「仅约定」，树里仍有大量直接返回（笔记 `dev_err_probe(` 7989 行，本次文件数 2309） |
| R4 | 部件到达的顺序不影响结果 | 聚合绑定顺序取清单顺序，不取到达顺序（`drivers/base/component.c:708`）；input 的新设备找已有 handler、新 handler 找已有设备（`drivers/input/input.c:2377-2378`、`:2466-2467`） | 引擎结构保证；不是检查 |
| R5 | 依赖必需还是可选，由获取方式声明，不由返回值猜 | 可选型缺失得到空对象，`clk_enable(NULL)` 返回 0（`drivers/clk/clk.c:1394-1397`）；必需型缺失则传播错误 | 命名约定；regulator 与 gpio 的获取函数带 `__must_check`（`include/linux/regulator/consumer.h:155`、`include/linux/gpio/consumer.h:65`），clk 的 `devm_clk_get` 没有（`include/linux/clk.h:575`）；例外：regulator 的必需型在缺失时可能给哑对象并告警（`drivers/regulator/core.c:2437-2440`），见第 8 节 |
| R6 | 超时后转为失败，不无限等 | `driver_deferred_probe_check_state` 超时返回 `-ETIMEDOUT`（`drivers/base/dd.c:296-299`）；超时工作触发最后一轮重试（`drivers/base/dd.c:305-313`） | 引擎内建；聚合装配本身没有超时 |
| R7 | 重新驱动整个名单，不尝试「只唤醒该唤醒的」 | `driver_deferred_probe_trigger` 把全部挂起项并入活动名单（`drivers/base/dd.c:176-200`） | 引擎内建 |
| R8 | 部件离开时先拆整体，再摘部件；绑定中途失败逆序解绑 | `component_del`（`drivers/base/component.c:820-840`）；`component_bind_all` 失败回滚（`drivers/base/component.c:712-722`，逆序 `component_unbind`） | 引擎内建；`WARN_ON(!mutex_is_locked)`（`drivers/base/component.c:702`） |
| R9 | 「已就绪」标记最后才置，在这之前外界看不到半成品 | `snd_soc_bind_card` 在 `snd_card_register` 之后才置 `instantiated`（`sound/soc/soc-core.c:2299-2305`） | 仅约定 |
| R10 | 被挂起的单元在自己被移除时必须从名单摘掉（迁移新增） | 内核在绑定成功路径与设备移除路径都调 `driver_deferred_probe_del`（定义 `drivers/base/dd.c:146`；绑定路径 `drivers/base/dd.c:478`；移除路径 `drivers/base/core.c:3881`，在设备删除函数内），业务系统里单元可被取消，名单必须随之清理 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S14-deferred-readiness.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S14-deferred-readiness.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 驱动模型（延迟探测） | `drivers/base/dd.c:82-380` | 驱动 `probe` 返回 `-EPROBE_DEFER` | `EPROBE_DEFER` 出现在 1043 个文件（本次 `rg -l` 复核）；`dev_err_probe(` 2309 个 .c 文件 | `drivers/base/core.c:1066` |
| 驱动模型（依赖图） | `drivers/base/core.c:727` `device_link_add` | 固件里的 phandle，很少直接调用 | 笔记：`device_link_add(` 93 文件，未复核 | `drivers/base/core.c:1050-1066` |
| component 聚合 | `drivers/base/component.c` | `component_ops` 与 `component_master_ops` 的 bind、unbind | `component_add(` 147 个 .c，`component_master_add_with_match(` 39 个（本次复核） | `drivers/base/component.c:227-260` |
| v4l2-async | `drivers/media/v4l2-core/v4l2-async.c:257-311`、`:600-647` | `v4l2_async_notifier_operations` 的 bound、complete、unbind | 注册入口 130 个 .c（本次复核，两个入口合计） | `drivers/media/v4l2-core/v4l2-async.c:840-852` |
| ASoC 声卡绑定 | `sound/soc/soc-core.c:2163-2305` | 声卡描述里的各组件 | 笔记未给计数 | `sound/soc/soc-core.c:2305` |
| USB gadget 组合 | `drivers/usb/gadget/composite.c:310-333`、`drivers/usb/gadget/functions.c:91` | `usb_function` 的 bind、set_alt、disable | `DECLARE_USB_FUNCTION_INIT` 19 个 .c（本次复核） | `drivers/usb/gadget/composite.c:319` |
| input 双向晚绑定 | `drivers/input/input.c:2377`、`:2466` | `input_handler` 的 connect、disconnect | 笔记：`input_register_handler` 14 个文件，未复核 | `drivers/input/input.c:985-998` |

独立性说明：「挂起名单加整单重试」只在驱动模型一处实现；「到齐才装配」在 component、v4l2-async、USB gadget 三处各自独立实现；「先到先后到都能接上」在 input 与 `class_interface`（`drivers/base/class.c:482-507`，对注册前已存在的设备补发 `add_dev`）出现。合起来满足复现门槛，但延迟重试那一半要在第 8 节说明。

### 最小真实示例

`drivers/base/component.c:234-237`，聚合装配的「到齐判定」，没到齐不是错误：

```c
	if (find_components(adev)) {
		dev_dbg(adev->parent, "master has incomplete components\n");
		return 0;
	}
```

`drivers/base/dd.c:296-301`，延迟的超时出口：

```c
	if (!driver_deferred_probe_timeout && initcalls_done) {
		dev_warn(dev, "deferred probe timeout, ignoring dependency\n");
		return -ETIMEDOUT;
	}

	return -EPROBE_DEFER;
```

由构形决定的：未到齐返回成功但什么也不做；超时前一律返回专用的「稍后再试」，超时后一律返回失败，并带一条告警。业务代码不自己判断「等了多久」。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「等支付、库存、风控都到」 | 一个聚合定义，主件是「发货」，三个部件各是一个枚举常量 |
| 每个上游结果的到达 | 部件向引擎登记一次，带业务单号；到达顺序无关 |
| 「某环节要等某前置完成」 | 单元启动函数返回 `NOT_READY(原因)`，原因是枚举加说明 |
| 「汇合节点」 | 聚合的 bind：全部部件在场时引擎调用一次 |
| 「某个结果被撤回」 | 部件离开，引擎调用整体的 unbind |
| 「可选的下游」 | 声明为 `optional`，缺失时得到一个无操作的空实现 |
| 「等多久算失败」 | 聚合或单元定义上的超时常量 |

### 落地草图

示意，不是定稿 API。

```java
enum Part { PAYMENT, STOCK, RISK }

AggregateDef<ShipCtx> ship = AggregateDef.<ShipCtx>builder("发货")
    .require(Part.PAYMENT).require(Part.STOCK).require(Part.RISK)     // 部件清单
    .optional(Part.GIFT_WRAP)                                         // 可选，缺失给空实现
    .onAssembled(ctx -> ctx.dispatch())                               // 到齐才调；就绪标记最后置
    .onPartLeft((ctx, part) -> ctx.cancelDispatch())                  // 任一部件撤回，整体收回
    .timeout(Duration.ofMinutes(30), ctx -> ctx.fail("等待超时: " + ctx.missing()))
    .build();                                                         // 清单为空、无 onPartLeft 则抛异常

engine.register(ship);
engine.arrive(orderId, Part.RISK, riskResult);                        // 到达顺序随意
// 单元级：return Ready.notYet(Reason.WAIT_STOCK);  引擎入名单，库存就绪时整单重新驱动
```

### 定义构建期应检查的规则

- 聚合必须声明至少一个必需部件，必须同时给出装配与部件离开的处理（R8）。
- 必须给出超时和超时后的去向，不允许无限等待（R6）。
- 每个部件必须是必需或可选之一，不允许由返回值推断（R5）。
- 单元启动函数的返回类型里必须包含「未就绪」，并且必须带原因枚举，不允许空原因（R3）。
- 装配处理里置「就绪」的动作必须是最后一步，由引擎持有这个置位，业务不能提前置（R9）。

### 典型场景

- 发货等支付、库存、风控三个结果：三个部件各自到达，到齐才发货；风控结果被撤回时，已发起的发货整体收回。
- 服务启动顺序：每个服务声明它需要哪些服务，缺了就返回「未就绪」，任何一个服务起来后整单重试；超时后报出还在等谁。
- 流程图汇合节点：并行分支都完成才继续；某分支重新进入处理中，则汇合后的结果作废，等再次到齐。

## 6. 与其它构形的关系

- **MyLuncher**：责任链是单线执行，不等待外部。S14 的单元可以是链上的一步，缺依赖时整条链被挂起，名单重新驱动时从头再来，所以链上这一步之前的步骤必须幂等。
- **statemachine**：状态机的「等待」状态加事件到达，是 S14 的一种手写形式。S14 把「谁在等谁」变成引擎持有的名单，状态机适合每个状态都有业务含义的审批流，S14 适合「只是还没准备好」。
- **pipeliner**：数据流图里多输入节点的「所有上游就绪才运行」就是聚合装配，该构形可以直接作为其汇合语义。
- **S13（乐观重试环）**：S14 是单元撤干净后挂起，等别的对象就绪由引擎重新驱动，期间不占执行权，重新驱动的触发来自外部；S13 是同一个单元被引擎立刻整体重做，触发来自自己的冲突检测。判别办法：如果「现在再做一遍」不会比刚才更好，必须等别的事发生，用 S14。内核里 netfilter 的 `-EAGAIN` 重放属于 S13，`-EPROBE_DEFER` 属于 S14，两者名字相近但不能互用。
- **S15 两段式生命周期**：S14 的整体就绪标记就是 S15 里的「发布是最后一步」。

## 7. 给 coding agent 的约束

**选型判据**：业务文档出现「X 要等 Y、Z 完成」，并且 Y、Z 由别的模块在不确定的时刻产生；或者「几个部分都到了才算整体可用，少一个就整体不可用」。

**硬规则**

1. 单元缺依赖时只能返回「未就绪」结果，禁止 `sleep`、轮询、自旋等待。检查：启动函数内出现睡眠或循环重查依赖则失败。
2. 返回「未就绪」之前不得已有外部可见动作（发消息、写库、创建子对象）。检查：测试里在返回「未就绪」之后断言外部无任何写入。
3. 「未就绪」必须带原因，且原因可查询。检查：原因为空时 build 或运行期报错。
4. 部件到达顺序不得影响最终结果。检查：对全部到达顺序做排列测试，结果一致。
5. 每个等待必须有超时，超时后为失败并报出缺哪些部件。
6. 就绪标记由引擎在装配的最后一步置位；业务不能直接置。
7. 部件离开时先拆整体，再摘部件；装配中途失败，已装配的部件逆序解绑。

**验收办法**

- 排列测试：三个部件六种到达顺序，每种只装配一次，结果相同。
- 撤回测试：装配后撤回任一部件，断言整体解绑一次，再次到齐重新装配。
- 无副作用与重复登记：未就绪的单元外部零写入；同一部件重复到达不产生第二次装配。
- 超时测试：只到两个部件，断言超时后失败、原因里列出缺失的部件，名单已清空。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与源码不符，已按源码写**：（1）线索说「引擎维护挂起名单，每当有新东西就绪就重新驱动」对 component 不成立：component 没有挂起名单，主件未到齐时 `try_to_bring_up_aggregate_device` 返回 0 静默等待，之后由 `component_add` 的 `try_to_bring_up_masters` 重新判定（`drivers/base/component.c:227-274`）。只有主件的 bind 返回 `-EPROBE_DEFER` 时（`drivers/base/component.c:252`、`:678`），才落到驱动模型的挂起名单。（2）线索「可选的获取返回空对象，所有接口都接受它」只对 clk、gpio、reset 成立；regulator 的必需型在缺失时给哑 regulator 并告警（`drivers/regulator/core.c:2437-2440`），可选型则返回错误，语义不同。（3）v4l2-async 如笔记所说，core 本身不返回 `-EPROBE_DEFER`（`v4l2-async.c` 内无该字符串，本次 `grep` 确认），等待靠 `waiting_list` 非空使 `complete` 不触发（`drivers/media/v4l2-core/v4l2-async.c:257-274` 的 `v4l2_async_nf_can_complete`）。
- **复现门槛说明**：挂起名单加整单重试只在驱动模型一处；聚合装配在 component、v4l2-async、USB gadget、ASoC 四处各自独立。卡把两件事合为一个构形，是因为业务侧它们同属「没到齐就不做」，但延迟重试那一半的内核独立实例偏弱，以单子系统的大规模复现（1043 个文件）支撑。
- 11.12 里 ASoC 一项只核对了「`instantiated` 最后置位」，未读完整个绑定函数；ASoC 与 USB gadget 在本卡里是聚合装配的旁证，不是挂起名单的实例。
- `sync_state`（01.E3）只核对了 `include/linux/device/driver.h:64-112` 的扩展点文档与 `dd.c` 的 `state_synced` 属性，未读 `core.c` 的触发逻辑，所以本卡没有为它写规则。它对应业务上的「所有下游都就绪后才收尾」，值得后续补。
- 业务侧 `AggregateDef` 为示意，未编译；12.10 的「绑定顺序不影响结果」只核对了双向遍历两处，无机器检查。
- device link 的环检测、fw_devlink 超时与 best-effort 行为只读了入口 `device_links_check_suppliers`（`drivers/base/core.c:1050-1066`），其余沿用笔记，未复核。

**独立核对（2026-12-14）**：引用共 82 条；改写为完整路径 35 条（其中第 8 节有两处裸引用原先被误解析到 regulator 的 core 文件，已改指驱动模型的 core 文件与 v4l2-async 文件）；行号修正 1 条（超时逐个告警 `dd.c` 314-316 改 316-317）；说法按源码改写 3 条（R10 的「移除路径」原引 `drivers/base/dd.c:146`、`:478` 其实一个是定义一个是绑定路径，移除路径在 `drivers/base/core.c:3881`；R5 的 `must_check` 只在 regulator、gpio 获取函数上成立，clk 的 `devm_clk_get` 没有，已写明；「`component != adev`」实为 `component->adev != adev`）；删除证据 0 条；补标识符约 14 条；计数抽查 6 个、修正 0 个（`EPROBE_DEFER` 1043 个文件；`dev_err_probe(` 2309 个 .c；`component_add(` 147；`component_master_add_with_match(` 39；`DECLARE_USB_FUNCTION_INIT` 19；v4l2-async 两个注册入口合计 130 个 .c，口径均为内核源码根下 `rg -l`）。未能核实：第 7 节硬规则编号缺 5（1、2、3、4、6、7、8），属结构问题未动；device link 环检测与 fw_devlink 超时、ASoC 与 USB gadget 的完整绑定顺序未读。
