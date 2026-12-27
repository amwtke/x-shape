<!-- 由 tools/build_skill.py 从 shapes/S20-notifier-chain.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S20-notifier-chain.md -->

# S20 事件通知链（Notifier Chain）

> **一句话**：生产者拥有一条有类型的链，消费者带着优先级登记回调；生产者用（事件，载荷）调用整条链，消费者返回协议规定的几种结果之一。事件分两类：事前事件可以被否决，并有配对的回滚事件发给已经收到的人；事后事件是既成事实，不能拒绝。生产者不认识消费者。
> **属于**：[X12 钩子](X12-hooks.md)｜**填补的空白**：权限钩子中「事前否决」的一类（裁决如何合并由 S22 负责）｜**证据**：6 个以上独立子系统（通用通知链及其在网络设备、模块加载、cgroup、电源域、CPU 电源管理中的使用；mmu_notifier；fsnotify；设备模型的 uevent 与总线通知；等待队列/epoll；tracepoint），置信度 高（骨架与返回协议），中（「事前/事后」的划分在内核里不严格，见第 3、8 节）
> **来源笔记**：z07 7.3、7.4；z03 03.14、03.16；z01 01.11、01.12；z05 05.13；z02 02.10、02.11；z09 09.9

## 1. 什么时候用
- 业务文档写「订单支付成功后，积分、库存、消息、风控各自要做各自的事」，并且强调「支付模块不能依赖这些模块」「以后再加一个订阅方不改支付代码」。
- 业务文档写「某个动作发生之前，相关模块都有权说不行」（例如改价、关账、停用商户前，各业务线可以否决），**并且**要求「有人否决，之前已经同意并做了准备的模块要撤回」。两半都要有；只有前一半、检查者什么都没做过，用 S22。占下的东西由同一个引擎在事情做完后统一收尾的，也用 S22（带收尾回调的写法）；检查者本来就是事件的订阅方，准备和撤回都走事件，才用这里。
- 业务文档写「某事已经发生，通知大家，不需要大家同意」，这类事件只告知，谁也无权拒绝。
- 业务文档写「新模块上线时登记自己关心的事件，已经存在的对象也要补发一遍」。
- 业务文档要求「事件种类是有限的、有清单的」，每个事件要写明能不能被否决。
- **不适用**：同一个执行流把事情记下、稍后在自己的边界处理，用 S19（见下面的区别）；多步骤必须按严格顺序执行、失败逆序撤销，用 S08，不要靠回调的优先级排顺序；订阅方彼此的裁决要按规则合并（最严者胜、多数通过），用 S22；参与方是固定的一组、要先预占再确认，用 S10；同一个对象上的事件必须由唯一的消费者按序处理，用 S21。
- **与 S19 的区别（最易混淆）**：S20 是把事件**广播给事先登记的其他模块**，生产者不认识消费者，消费者自带回调；S19 是**同一个执行流**把事情记下，稍后在**自己的**边界（提交后、请求结束时）处理，没有登记与广播。判别问题：「处理者是不是一群事先登记、彼此不认识的模块？」是，S20；是同一条流自己稍后做，S19。两者常叠用：S19 的边界处理函数里调用一次 S20 的链，例如事务提交之后统一广播「订单已支付」。
- **与 S22 的区别**：**事前表决默认用 S22**，哪怕规则只是一票否决。判别问题：「表态时占下的东西，由谁来收？」什么都没占，S22；占了，由同一个引擎在做完后倒序收尾，还是 S22（带收尾回调）；检查者本来就是事件的订阅方，要靠事件通知它撤回，才用 S20 的事前事件配回滚事件。事后通知一律用 S20。
- **只有「发一个事件」这个动作，不算通知链（2026-12-25 补）**：通知链除了发，还要有三样：谁在听是登记在册的；几方的先后是定好的；一个回调出错或者说「不行」时，后面的还调不调、发的人知不知道，是事先规定的。只调一下「发布事件」，不管有没有人听，听的人抛了异常会怎样也没人规定，那只是一次绕了个弯的方法调用。对照 Spring 四个项目时，归到本卡的 66 条里有 38 条只算「部分」，差的大多是这三样里的一样或几样。照本卡写的时候把这三样补齐；补不齐，就别把要紧的事（扣库存、记账）挂在这种事件上。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **链是生产者拥有的有类型对象**：链头的类型决定回调运行的上下文（原子、可阻塞、raw、SRCU 四种，`struct atomic_notifier_head` 等四个结构，`include/linux/notifier.h:60-78`），登记函数和调用函数都绑定在链头类型上，混用无法编译。
2. **登记**：消费者交一个节点（回调、优先级、数据），引擎按优先级降序插入；同一节点重复登记被拒绝（`notifier_chain_register` 里 `WARN` 加 `-EEXIST`，`kernel/notifier.c:22-25`）；个别链提供「同优先级只许一个」的登记函数（`_unique_prio` 变体，对应 `unique_priority` 参数与 `-EBUSY`，`kernel/notifier.c:27-30`）。
3. **调用**：生产者以（事件，载荷）调用整条链。引擎依次调用回调，每个回调返回协议规定的值；返回值带 `NOTIFY_STOP_MASK` 停止位则立即 `break` 并把该值返回给生产者（`notifier_call_chain`，`kernel/notifier.c:65-97`）。
4. **协议返回值**：「不关心」「同意」「停止」「否决」四种（`include/linux/notifier.h:185-199`），错误码通过 `notifier_from_errno` 包进返回值，生产者用 `notifier_to_errno` 取回（`:205` 前后）。
5. **事前事件带回滚调用（robust）**：生产者用「事前事件，回滚事件」一起调用；某个回调返回停止位时，引擎对**已经成功的前缀**按同一顺序再调用一遍回滚事件，不含停止者本身（`notifier_call_chain_robust`，`kernel/notifier.c:114-125`，`nr-1`；`nr_calls` 在 `notifier_call` 调用之后才递增（`kernel/notifier.c:85-88`），所以 `nr` 含停止者、`nr-1` 把它去掉）。
6. **事后事件只告知**：生产者通常忽略返回值，例如网络设备「已启动」事件（`call_netdevice_notifiers(NETDEV_UP, dev)`，`net/core/dev.c:1730`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 回调 `notifier_call(nb, event, data)` | 按事件分支处理，返回协议值 | 是 | 无 | 生产者调用时，运行在链类型规定的上下文 |
| 优先级 | 同一事件内谁先被调用 | 否 | 0，同优先级按登记先后（后登记的排在同级之后，`kernel/notifier.c:27-28` 的 `n->priority > (*nl)->priority` 才 break） | 登记时 |
| 事件集合 | 生产者定义的枚举，每个事件写明能否否决、载荷类型 | 是（生产者填） | 无 | 生产者定义 |
| 回滚事件 | 与每个事前事件配对的回滚事件 | 事前事件必填 | 无 | 调用点：robust 调用的第二个参数 |

### 设计旋钮
- **链的上下文类型**：原子（中断中可调用）、可阻塞（进程上下文，可睡眠）、raw（调用者自行同步，`kernel/cpu_pm.c:14-20` 的注释写明因 PREEMPT_RT 下自旋锁会睡眠、idle 任务不能阻塞而选 raw）、SRCU（订阅者能频繁增删）。选错的后果是死锁或睡眠在原子上下文。
- **事件是否可否决**：由生产者在每个事件上约定。内核里可否决的集中在「事前」事件（`NETDEV_PRE_UP`、`NETDEV_PRECHANGEMTU`、`NETDEV_PRE_CHANGEADDR`、`NETDEV_PRECHANGEUPPER`，`include/linux/netdevice.h:3145-3189`），`NETDEV_UP` 明写不可否决（`:3146`）。
- **有无优先级**：通知链是任意整数优先级；fsnotify 只有三档（普通、许可、预内容），可否决的许可类排在普通类之前（`enum fsnotify_group_prio` 数值越大越先发，`include/linux/fsnotify_backend.h:197-205`；比较函数 `fsnotify_compare_groups`，`fs/notify/mark.c:625-640`）；uevent 没有优先级；CPU 热插拔改用显式状态阶梯（见规则 S20-R7）。
- **载荷是否只读**：内核无强制；约定事后事件只读，事前事件的消费者只做校验、不做有副作用的改动（见 S20-R4）。
- **登记粒度**：整条链（通知链，订阅者自己在 `switch` 里过滤）、按事件掩码过滤（fsnotify，引擎用 `mask & inode_mark->mask` 判断标记是否关心该事件，`fs/notify/fsnotify.c:268-270`）、按对象类别订阅并在登记时回放已存在对象（`class_interface_register`、`register_netdevice_notifier`，见规则 S20-R9）。
- **回滚事件怎么配对**：robust 调用（`MODULE_STATE_COMING`/`GOING`，`kernel/module/main.c:3293-3294`；`CGROUP_LIFETIME_ONLINE`/`OFFLINE`，`kernel/cgroup/cgroup.c:5920-5922`；`NETDEV_OFFLOAD_XSTATS_ENABLE`/`DISABLE`，`net/core/dev.c:9170-9171`）；成对的 start/end（mmu_notifier：start 失败时引擎遍历订阅者对实现了 `invalidate_range_end` 的补发 end，`mm/mmu_notifier.c:501-514`）；或没有回滚，事前事件的订阅者只允许校验（`NETDEV_PRE_UP`，`net/core/dev.c:1689-1692`，否决后直接返回，已同意者不会收到任何后续事件）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X12-hooks.md](https://github.com/amwtke/x-shape/blob/master/formal/X12-hooks.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 提交后发通知时，待发表记录要落盘才扛得住进程重启 | 落地时要定 |
| 订阅者不能假设排在自己前面的订阅者都执行成功 | 写扩展点的人要守 |
| 订阅者回调里再发的事件要排队，不能插队处理 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| S20-R1 | 事件集合是封闭枚举，每个事件写明能否否决、载荷类型 | `include/linux/netdevice.h:3145-3189`（`enum netdev_cmd`，注释如 `:3146` 的「不能否决 up/down」、`PRECHANGEMTU` 的「notify before」） | 仅约定。违例：`NETDEV_CHANGEMTU` 注释写「已发生」，但 `net/core/dev.c:9918-9927`（`__netif_set_mtu` 回退）检查它的返回值并回退 MTU 再通知；`NETDEV_REGISTER` 被否决会注销设备（`:11479-11487`），所以枚举注释并不可靠 |
| S20-R2 | 返回值只用协议规定的值；错误码经转换函数包装与取回，不自造返回值 | `include/linux/notifier.h:185-205`（`NOTIFY_DONE/OK/STOP/BAD`，`notifier_from_errno`，`notifier_to_errno`）；调用点 `net/core/dev.c:9909-9911`、`kernel/cpu_pm.c:37` | 仅约定。回调返回 `int`，类型不限制取值；`NOTIFY_BAD` 约等于 `-EPERM` 的对应 |
| S20-R3 | 消费者对不认识的事件返回「不关心」，不得返回「同意」或「停止」 | `net/ipv4/devinet.c:1580-1669`（`inetdev_event` 按 `switch` 分支，统一走 `out:` 返回 `NOTIFY_DONE`，`:1668`）；`NOTIFY_DONE` 在 647 个 `.c` 文件出现（本卡 `rg -l`） | 仅约定。引擎不过滤事件，每个消费者自己 `switch`；fsnotify 例外：引擎用掩码先过滤（`fs/notify/fsnotify.c:268-270`） |
| S20-R4 | 凡收到事前事件的消费者，必然收到对应的事后事件或回滚事件；做不到回滚的链，事前事件的消费者只许校验，不许有副作用 | robust 调用只对成功的前缀发回滚事件（`kernel/notifier.c:114-125`）；用例 `kernel/module/main.c:3293`、`kernel/cgroup/cgroup.c:5920`、`net/core/dev.c:9170`；反例：`NETDEV_PRE_UP` 用普通调用（`net/core/dev.c:1689-1692`），否决后已同意者没有后续事件 | robust 调用是结构保证（只对 blocking、raw 链提供，`include/linux/notifier.h:178-181`；原子和 SRCU 链没有）；mmu_notifier 另有运行时强制：能让 start 失败的订阅者不得实现 end，违例即 `WARN_ON`（`mm/mmu_notifier.c:495`）；`ret` 非零时引擎对实现了 `invalidate_range_end` 的订阅者补发 end（`mm/mmu_notifier.c:501-514`） |
| S20-R5 | 回滚事件发给「同一批」订阅者，所以事前与回滚两次调用之间链不能变 | `kernel/notifier.c:108-110` 注释：两次调用之间链不能变化，「rules out any RCU usage」 | 靠 API 缺失强制：只有持锁的 blocking 与 raw 变体提供 robust，没有 SRCU/原子版本 |
| S20-R6 | 事后事件是既成事实：不可拒绝，载荷只读，生产者忽略返回值 | `net/core/dev.c:1730`（`NETDEV_UP` 返回值被丢弃）；`lib/kobject_uevent.c:635` 以不等待用户态的方式发出（`UMH_NO_WAIT`）；tracepoint 的探针没有返回值，调用点由静态分支保护（`include/linux/tracepoint.h:296,311`） | 仅约定（见 R1 的违例）；tracepoint 与 uevent 靠签名、通道本身不可否决 |
| S20-R7 | 顺序真的重要时，不靠优先级排，改用显式有序阶梯（S08） | `include/linux/cpuhotplug.h:57` 起的 `enum cpuhp_state` CPU 热插拔用显式阶梯，旧的 `CPU_*` 通知常量仍在（`include/linux/cpu.h:110`，`rg -l CPU_UP_PREPARE` 只剩 2 个 `.c`）；「由通知链改成阶梯」的演变说法出自笔记 z07 7.3，源码与 `Documentation/core-api/cpu_hotplug.rst` 内未找到这样的表述，仅作旁证；`kernel/notifier.c:27-30` 的 `_unique_prio` 变体：同优先级冲突返回 `-EBUSY` | `_unique_prio` 运行时返回 `-EBUSY`（仅 atomic 与 blocking 链有）；其余仅约定 |
| S20-R8 | 链的类型按回调要运行的上下文选，不能为了方便选「更宽松」的 | `kernel/cpu_pm.c:14-20` 的选型注释；四种链头类型互不兼容（`include/linux/notifier.h:60-78`） | 类型系统：登记与调用函数绑定链头类型，类型不符无法编译 |
| S20-R9 | 订阅者登记时对已存在的对象回放，避免漏事件 | `net/core/dev.c:1962-1965`（`register_netdevice_notifier` 注释，写明 replayed）；`drivers/base/class.c:482`（`class_interface_register`） | 引擎做；回放细节只确认了注释，未逐行读 |
| S20-R10 | **迁移新增**：事件枚举里每个事件打类型标签（可否决 / 事实），可否决事件的定义必须带回滚事件；`build()` 时检查 | 内核里这个标签只在注释里 | 迁移新增，build() 检查 |
| S20-R11 | **迁移新增**：订阅者不得被生产者按名字引用；订阅在启动期集中登记，登记之后链不可变（对应内核「调用期间链不能变」，S20-R5） | 内核订阅者各自在初始化函数里登记，没有集中表 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S20-notifier-chain.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S20-notifier-chain.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 通用通知链 | `kernel/notifier.c`（四种链、robust 调用、`_unique_prio`）；`include/linux/notifier.h` | `struct notifier_block { notifier_call, next, priority }` | 四种链头类型各自独立；robust 只有 blocking 与 raw 两种（`include/linux/notifier.h:178-181`） | 已回源 |
| 网络设备 | `net/core/dev.c:2236-2250`（`call_netdevice_notifiers_info`，`raw_notifier_call_chain`，先 per-netns 链后全局链，持 RTNL，链是 raw）；`:2266`（robust 版本） | 订阅者的 `notifier_call` 加 `switch (event)` | `register_netdevice_notifier(_net\|_dev_net)?(` 出现在 161 个 `.c` 文件（本卡重新统计）；事件枚举约 40 个（`include/linux/netdevice.h:3145-3189`） | 已回源。注意：笔记称 netdevice 链是 blocking，源码是 raw，见第 8 节 |
| 模块与 cgroup | `kernel/module/main.c:3293`、`kernel/cgroup/cgroup.c:5920`（均为 `blocking_notifier_call_chain_robust`） | 订阅者对 `MODULE_STATE_*`、`CGROUP_LIFETIME_*` 的 `notifier_call` | 各一条链 | 已回源 |
| CPU 电源管理、电源域 | `kernel/cpu_pm.c:46`、`drivers/pmdomain/core.c:839,890`（均为 `raw_notifier_call_chain_robust`） | 同上 | 2 处 | 已回源 |
| mmu_notifier | `mm/mmu_notifier.c:521`（`__mmu_notifier_invalidate_range_start`）、`:559`（`__mmu_notifier_invalidate_range_end`）、`:698`（`mmu_notifier_register`）；链用 SRCU 读侧（`:311,374`） | `struct mmu_notifier_ops`（`invalidate_range_start/end` 等） | 登记点（`mmu_notifier_register/get`、`mmu_interval_notifier_insert`）出现在 24 个 `.c` 文件（本卡重新统计） | 已回源（start 失败的补发 end） |
| fsnotify | `fs/notify/fsnotify.c:492`（`fsnotify`）、`:331`（`send_to_group`）；发射点 `fs/read_write.c:536,578`（`fsnotify_access`） | `struct fsnotify_ops`（`handle_event`、`handle_inode_event` 等，`include/linux/fsnotify_backend.h:172-185`） | `struct fsnotify_ops` 出现在 10 个 `.c` 文件（本卡重新统计；笔记数为 7，口径不同） | 已回源；可否决的是许可类事件（`FS_OPEN_PERM`，`include/linux/fsnotify_backend.h:55`） |
| 设备模型 | `lib/kobject_uevent.c:476`（`kobject_uevent_env`，只通告事实，`enum kobject_action` 8 个动作，`include/linux/kobject.h:53-62`）；`drivers/base/class.c:482`、`drivers/base/bus.c:1045`（订阅某类对象并回放） | `class_interface{add_dev,remove_dev}`；总线的 `notifier_block` | `kobject_uevent(_env)?(` 出现在 167 个 `.c` 文件；`bus_register_notifier(` 50 个（本卡重新统计，笔记数为 51，口径略异） | 已回源 |
| 等待队列/epoll | `include/linux/poll.h:42-52`（`poll_wait`）；`fs/eventpoll.c:1251`（`ep_poll_callback`）、`:1378` | 对象实现 `poll`，订阅者自带唤醒回调 | 笔记计数未复核 | 部分回源 |
| tracepoint | `include/linux/tracepoint.h:296,311`（`static_branch_unlikely` 包住调用点）；探针支持优先级登记（`tracepoint_probe_register_prio`，`:39`） | 事件定义宏 + 探针函数 | 笔记称七阶段单源展开（z09 09.9），本卡未复核展开阶段 | 部分回源 |

### 最小真实示例
robust 调用的引擎实现（`kernel/notifier.c:114-125`）。顺向调用整条链；任何一个返回停止位，就对已成功的前缀（`nr-1`，不含失败者）按同样顺序发回滚事件，并把顺向的返回值交给生产者：
```c
static int notifier_call_chain_robust(struct notifier_block **nl,
				     unsigned long val_up, unsigned long val_down,
				     void *v)
{
	int ret, nr = 0;

	ret = notifier_call_chain(nl, val_up, v, -1, &nr);
	if (ret & NOTIFY_STOP_MASK)
		notifier_call_chain(nl, val_down, v, nr-1, NULL);

	return ret;
}
```
由构形决定的行：`val_up/val_down` 成对（R4）；`nr-1` 排除否决者；返回值是顺向调用的值，生产者再经 `notifier_to_errno` 取回错误码（调用点示例：`net/core/dev.c:9170-9174`）。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「订单支付成功」「商户被停用」这类事件清单 | 一个事件枚举，每个枚举值标明类型（可否决 / 事实）和载荷类型；一行一个事件 |
| 「改价之前各业务线先锁住自己的报价，有一家不同意就全部解锁」 | 一个可否决事件（`PRE_PRICE_CHANGE`），定义里必须带配对的回滚事件（`PRICE_CHANGE_ABORTED`）。只检查、不锁东西的，用 S22 |
| 「积分、库存、消息各自处理」 | 三个订阅者，每个订阅者一个类、一行登记声明；业务名落在订阅者名常量上 |
| 「谁先谁后」（仅当顺序无关紧要时的次序偏好） | 登记时的优先级数；顺序一旦影响正确性，改用 S08 |
| 「否决时给出原因」 | 否决结果带原因码（对应内核里经转换函数包装的错误码） |

### 落地草图
示意，不是定稿 API。事件链的定义不可变，订阅者在启动期登记，生产者只调用链，不认识订阅者。
```java
enum OrderEvent { PRE_PAY, PAY_ABORTED, PAID }

EventChain<OrderEvent, PayCtx> chain = EventChain.<OrderEvent, PayCtx>builder("order")
    .context(ChainContext.BLOCKING)                         // 回调可阻塞（链的上下文类型）
    .event(OrderEvent.PRE_PAY, Kind.VETOABLE)               // 事前：可否决
        .rollbackWith(OrderEvent.PAY_ABORTED)               // 必须配对
    .event(OrderEvent.PAID, Kind.FACT)                      // 事后：事实，不可否决
    .build();                  // 事前无回滚事件、事实事件带否决返回类型，都在此抛错

// 订阅者：各模块自己登记，支付模块不引用它们
// 优惠券模块在事前事件里真的锁了券，所以要配回滚；只看一眼金额就表态的检查用 S22
// 否决的那一方自己收不到 PAY_ABORTED：lock 失败或超时，它要保证没留下锁（锁带期限，或者按订单号自己解一次）
chain.subscribe(Subscriber.of("coupon")
        .on(OrderEvent.PRE_PAY,     (e, ctx) -> coupons.lock(ctx.couponId(), ctx.orderId())
                                                  ? Result.ok() : Result.veto("COUPON_TAKEN"))
        .on(OrderEvent.PAY_ABORTED, (e, ctx) -> { coupons.unlock(ctx.couponId(), ctx.orderId()); return Result.ok(); }));
chain.subscribe(Subscriber.of("points").priority(10).on(OrderEvent.PAID, (e, ctx) ->
        { points.grant(ctx.userId(), ctx.amount()); return Result.ok(); }));

// 生产者：事前用带回滚的调用；事后只告知
Result r = chain.fireRobust(OrderEvent.PRE_PAY, ctx);       // 否决：已同意者收到 PAY_ABORTED
if (r.vetoed()) throw new PayRejected(r.reason());
// 这里做支付本身。确定没付成，生产者要自己发 PAY_ABORTED，否则券一直锁着；结果不明就先不发，查清再说
chain.fire(OrderEvent.PAID, ctx);                           // 通常放在提交之后（S19）
```
### 定义构建期应检查的规则
- 每个事件都标了类型；可否决事件必须有回滚事件，事实事件不得有否决返回路径（S20-R1、R4、R10）。
- 订阅者引用的事件必须在枚举里；订阅者对未声明事件的处理函数在 `build()` 时抛错（S20-R3）。
- 同一事件内，需要强顺序的订阅者不得靠优先级区分：声明了「必须先于」关系就报错，提示改用 S08（S20-R7）。
- 链的上下文类型与订阅者声明的上下文类型相符（回调是否阻塞）（S20-R8）。
- 登记之后链不可变；运行期登记抛错（S20-R11）。
### 典型场景
- **支付成功通知**：支付模块在提交之后广播「已支付」，积分、库存、消息、风控各自订阅，互相不知道对方，支付代码不 import 它们。
- **停用商户前的否决**：「商户即将停用」是可否决事件，订单、结算、合同模块可以说「还有未结订单」；某模块否决时，之前已同意并做了准备的模块收到回滚事件。填补了「权限钩子」里事前否决的一类。
- **新模块补发**：新上线的报表模块登记订阅「商户已创建」时，引擎对已有商户回放一遍，避免漏数。

## 6. 与其它构形的关系
- **与 S19 的区别（反向复述）**：S20 把事件广播给事先登记的其他模块，生产者不认识消费者；S19 是同一个执行流把事情记下、稍后在自己的边界处理。叠用的典型方式：S19 的「提交后」边界处理函数里调用 S20 的 `fire`。不要把 S19 的记录写成「广播」（那会让记录者去认识处理者），也不要把 S20 的订阅者写成「提交后才处理的欠账」（那就用 S19，由同一个流兑现）。
- **与 MyLuncher / statemachine / pipeliner**：statemachine 的 Guard 是单一转移上的校验；S20 的事前否决是「对转移之外的任意模块开放的校验」，可以在状态机的转移前后各发一次事件。MyLuncher 的责任链是主流程内顺序步骤，作者定义好；S20 的订阅者是事先不知道有多少个。pipeliner 的 gate 与 S20 的事前事件在语义上接近，但 gate 属于图的一部分，订阅者不属于。
- **与 S22（钩子点与裁决栈）**：事前表决默认归 S22（引擎规定多方裁决怎么合并，检查者只检查、不留东西）；S20 的事前事件只管一种情形：检查者本来就是事件的订阅方，先同意的已经做了准备，有人否决后要靠事件通知撤回。事后通知归 S20。
- **与 S10（三段式协商）**：S10 的参与方是固定的一组，先逐个问能不能，全体同意才做，有人拒绝则通知已同意者取消；S20 的 robust 调用在形式上是同一个协议，区别在于参与者不是事先写死的，生产者不认识他们。参与方固定且要预占资源时用 S10。
- **与 S08（可逆步骤梯）**：顺序重要的流程用 S08；CPU 热插拔从通知链改成阶梯是这个教训（见 R7 对证据强度的说明）。
- **与 S21（事件位与单消费者）**：S20 的订阅者在生产者的线程里被同步调用；若一个对象上的事件必须由唯一消费者按序处理，用 S21。
- **与 S02（注册与匹配表）**：登记的是回调还是匹配表？回调 + 事件掩码属于 S20；按类型匹配后绑定实现属于 S02。
- **容易混淆的反例**：uevent 与 tracepoint 是「纯事后」通告，没有否决和回滚，是 S20 的退化形态（只有事实事件）；等待队列/epoll 的订阅方自带唤醒回调，是同一种「生产者不认识消费者」，但没有事件枚举与返回协议。

## 7. 给 coding agent 的约束
### 选型判据
满足任一条就选 S20：（1）一个事实发生后，有多个彼此独立的模块要各自反应，且生产者不应依赖它们；（2）一个动作发生之前，多个模块有权否决，**而且**它们本来就是事件的订阅方，同意者会当场做准备、否决后要靠事件通知撤回；（3）要求新增订阅者不改生产者代码。不选 S20 的情形：顺序重要（S08）、事前只检查不做准备（S22，一票否决也用它）、同一流自己稍后处理（S19）。
### 生成代码时的硬规则
1. 事件只能是事件枚举里的值，每个事件必须声明「可否决」或「事实」；不得用字符串或魔法数当事件名。
2. 订阅者对不认识的事件必须返回「不关心」；不得抛异常，不得返回「否决」。
3. 事实事件的处理函数返回类型里不得有否决分支；生产者不得依据其返回值改变自己的流程。
4. 可否决事件必须通过带回滚的调用发出，并为每个事前事件配对回滚事件；订阅者对事前事件只做校验，有副作用的准备工作要能在收到回滚事件时撤销。
5. 生产者不得 import 或引用任何订阅者；订阅者只依赖事件枚举和载荷类型。
6. 不得靠优先级表达「必须先于」的依赖；有这种依赖时改用 S08。
7. 事实事件广播要放在提交边界之后（衔接 S19）。
### 验收办法
- 测试 1：可否决事件，注册三个订阅者，让第二个否决，断言第三个没被调用，第一个收到回滚事件、第二个没有收到。
- 测试 2：事实事件，让某订阅者抛异常或返回否决，断言生产者不受影响（按定义要么拒绝该订阅者的返回类型，要么忽略并记录）。
- 测试 3：向订阅者发一个它没声明的事件，断言返回「不关心」，无副作用。
- 测试 4：新增一个订阅者，断言生产者代码与链定义均无需修改。
- 测试 5：对已存在的对象登记新订阅者，断言得到回放。
- 静态检查：生产者包不得依赖订阅者包（包依赖检查）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **与主 agent 归纳要点的出入（以源码为准）**：（1）「事前事件可否决并有配对回滚事件、事后事件不能拒绝」在源码里不是严格成立：`NETDEV_CHANGEMTU` 是「事后」事件，但其返回值被检查并导致 MTU 回退（`net/core/dev.c:9918-9927`）；`NETDEV_REGISTER` 与 `NETDEV_POST_INIT` 的返回值也被检查（`:11436-11438`，`:11479-11487`）。（2）「凡收到事前事件的，必然收到对应的事后或回滚事件」只在 robust 调用与 mmu_notifier 里成立；`NETDEV_PRE_UP`、`NETDEV_PRECHANGEMTU` 用普通调用，否决后没有回滚事件，事前订阅者因此只被允许做校验，已写成 S20-R4。（3）robust 回滚只发给「成功的前缀、不含否决者」，且只提供 blocking 与 raw 两种链，不是四种链都有。（4）笔记 7.4 把 netdevice 链记为 blocking，源码是 raw 链加 RTNL（`net/core/dev.c:1978,2053,2246`）。（5）笔记称 robust 使用者为 6 个文件，直接调用者确是 6 个（`cpu_pm.c`、`cgroup.c`、`module/main.c`、`power/main.c`、`dev.c`、`pmdomain/core.c`），另有 `hibernate.c`、`suspend.c`、`user.c` 经 `pm_notifier_call_chain_robust` 间接使用。
- **证据偏弱**：（a）CPU 热插拔「从通知链改成阶梯」的历史演变只来自笔记 z07 7.3，源码里只看到旧常量仍在、阶梯枚举存在，找不到明确表述；（b）通知链 vs 直接调用的取舍论述，笔记称未找到，本卡也没有补查到；（c）SRCU 链的适用场景（订阅者频繁增删）来自笔记，未回源；（d）tracepoint 的七阶段单源展开与等待队列/epoll 只做了入口级核对；（e）`register_netdevice_notifier` 的回放只确认了注释（`net/core/dev.c:1962-1965`），没有读 `call_netdevice_register_net_notifiers`；（f）业务层的「订阅者启动期集中登记、登记后链不可变」「构建期检查」是迁移新增，内核无对应物；（g）fsnotify 的 `fsnotify_ops` 实现数口径与笔记不同（10 对 7）。
**独立核对（2026-12-14）**：引用共 90 条；改写为完整路径 2 条；行号修正 0 条；说法按源码改写 1 条（robust 回滚边界补述 `nr_calls` 在回调之后递增，故 `nr-1` 不含停止者；mmu_notifier 补发 end 的描述按代码改为遍历实现了 `invalidate_range_end` 的订阅者）；删除证据 0 条；补标识符约 20 条；计数抽查 5 个（`NOTIFY_DONE` 647、`CPU_UP_PREPARE` 2、`register_netdevice_notifier` 161、`kobject_uevent` 167、`bus_register_notifier` 50；另核 `fsnotify_ops` 10、mmu 登记点 24，口径均为 `rg -l --glob '*.c'` 在源码根）、修正 0 个。未能核实：SRCU 链适用场景、tracepoint 展开阶段、`call_netdevice_register_net_notifiers` 回放细节、CPU 热插拔演变的说法；NOID 项（不含标识符的引用）已逐条读过源码行，未发现不支持说法者。
- **2026-12-25 补了一条「只发事件不算通知链」**（第 1 节）：依据是 `archs/` 里四个 Spring 项目的归类结果（66 条里 38 条「部分」），不是新的内核证据。三样东西在内核里的对应物见第 2 节固定流程的第 2 步（登记和优先级）、第 3、4 步（返回值和停止位）。
