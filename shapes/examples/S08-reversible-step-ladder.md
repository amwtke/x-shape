# S08 可逆步骤梯：源码走读

> 规格卡：[S08 可逆步骤梯](../S08-reversible-step-ladder.md)｜源码：Linux 7.0｜实例：ALSA PCM 的四段式动作（`action_ops`）；第 5 节另看 CPU 热插拔的台阶表
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一串有固定顺序的步骤，每步配一个撤销。做到一半失败，框架从失败点按相反顺序把已做的撤掉；正常下线就是同一张表倒着走。

- **生活里**：搭脚手架：一层层搭上去，拆的时候从最上面一层层拆下来。
- **业务里**：下单：锁库存→扣余额→建订单，扣余额失败要把库存放回去；开户的多步开通与失败回退。
- **属于**：[X05 步骤链与撤销](../X05-steps-and-undo.md)，按固定顺序一步步做，失败按相反顺序退回。同一个构形下的其它变体：[P01 顺序步骤链](../examples/P01-myluncher.md)、[S09 作用域资源](../S09-scoped-resource.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 ALSA PCM 的 `struct action_ops`。引擎是 `sound/core/pcm_native.c` 里的 `snd_pcm_action_group` 和 `snd_pcm_action_single`，它们把一次操作拆成 pre、do、undo、post 四段，某个流的 do 失败时由引擎对已做过的流调用 undo。实现者是「启动」操作 `snd_pcm_action_start`，它填满四个扩展点。读完能看到：引擎里的回滚怎么写、实现者填了哪四个函数、哪些规则靠类型守着、哪些只靠约定。

## 1. 框架这边：固定的流程
<!-- src: sound/core/pcm_native.c:1230-1239 -->
```c
struct action_ops {
	int (*pre_action)(struct snd_pcm_substream *substream,
			  snd_pcm_state_t state);
	int (*do_action)(struct snd_pcm_substream *substream,
			 snd_pcm_state_t state);
	void (*undo_action)(struct snd_pcm_substream *substream,
			    snd_pcm_state_t state);
	void (*post_action)(struct snd_pcm_substream *substream,
			    snd_pcm_state_t state);
};
```
<!-- src: sound/core/pcm_native.c:1265-1267 -->
```c
		res = ops->pre_action(s, state);
		if (res < 0)
			goto _unlock;
```
<!-- src: sound/core/pcm_native.c:1269-1285 -->
```c
	snd_pcm_group_for_each_entry(s, substream) {
		res = ops->do_action(s, state);
		if (res < 0) {
			if (ops->undo_action) {
				snd_pcm_group_for_each_entry(s1, substream) {
					if (s1 == s) /* failed stream */
						break;
					ops->undo_action(s1, state);
				}
			}
			s = NULL; /* unlock all */
			goto _unlock;
		}
	}
	snd_pcm_group_for_each_entry(s, substream) {
		ops->post_action(s, state);
	}
```
<!-- src: sound/core/pcm_native.c:1312-1320 -->
```c
res = ops->pre_action(substream, state);
if (res < 0)
	return res;
res = ops->do_action(substream, state);
if (res == 0)
	ops->post_action(substream, state);
else if (ops->undo_action)
	ops->undo_action(substream, state);
return res;
```
读法：
- `snd_pcm_group_for_each_entry` 的第一轮对组里每个流先调 `pre_action`，失败就 `goto _unlock`，此时还没有做任何事，所以不需要撤销。
- 第二轮调 `do_action`；失败时引擎自己决定回滚，不由步骤决定（R5）：对排在失败者之前的流逐个调 `ops->undo_action(s1, state)`，遇到 `s1 == s` 就 `break`，失败者自己不撤销。
- 这个组版本按组内正序撤销，不是倒序；卡的设计旋钮里点名的就是这一点。
- `if (ops->undo_action)` 说明撤销扩展点可以为空，空表示这类操作不回滚；对应 R1 说的「留空含义不明」，引擎不报错。
- 全部 do 成功才进入第三轮，调 `post_action`。单流版本 `snd_pcm_action_single` 在 `do_action` 失败时对失败者自己调 `undo_action`，与组版本不一致。
- 四个扩展点的类型写在 `struct action_ops` 里：`undo_action` 和 `post_action` 返回 `void`，不能向引擎报告失败。

## 2. 业务这边：一个实现者写了什么
<!-- src: sound/core/pcm_native.c:1438-1450 -->
```c
static int snd_pcm_pre_start(struct snd_pcm_substream *substream,
			     snd_pcm_state_t state)
{
	struct snd_pcm_runtime *runtime = substream->runtime;
	if (runtime->state != SNDRV_PCM_STATE_PREPARED)
		return -EBADFD;
	if (substream->stream == SNDRV_PCM_STREAM_PLAYBACK &&
	    !snd_pcm_playback_data(substream))
		return -EPIPE;
	runtime->trigger_tstamp_latched = false;
	runtime->trigger_master = substream;
	return 0;
}
```
<!-- src: sound/core/pcm_native.c:1452-1464 -->
```c
static int snd_pcm_do_start(struct snd_pcm_substream *substream,
			    snd_pcm_state_t state)
{
	int err;

	if (substream->runtime->trigger_master != substream)
		return 0;
	err = substream->ops->trigger(substream, SNDRV_PCM_TRIGGER_START);
	/* XRUN happened during the start */
	if (err == -EPIPE)
		__snd_pcm_set_state(substream->runtime, SNDRV_PCM_STATE_XRUN);
	return err;
}
```
<!-- src: sound/core/pcm_native.c:1466-1473 -->
```c
static void snd_pcm_undo_start(struct snd_pcm_substream *substream,
			       snd_pcm_state_t state)
{
	if (substream->runtime->trigger_master == substream) {
		substream->ops->trigger(substream, SNDRV_PCM_TRIGGER_STOP);
		substream->runtime->stop_operating = true;
	}
}
```
<!-- src: sound/core/pcm_native.c:1490-1495 -->
```c
static const struct action_ops snd_pcm_action_start = {
	.pre_action = snd_pcm_pre_start,
	.do_action = snd_pcm_do_start,
	.undo_action = snd_pcm_undo_start,
	.post_action = snd_pcm_post_start
};
```
读法：
- `snd_pcm_pre_start` 先查状态是否为 `SNDRV_PCM_STATE_PREPARED`，不对就 `-EBADFD`；它写了两个运行时字段，但没有触发硬件（R6 说 pre 只能写成「不碰外部系统」，这里正是如此）。
- `snd_pcm_do_start` 里的 `trigger(substream, SNDRV_PCM_TRIGGER_START)` 才是对外部的副作用，失败返回错误码交给引擎。
- `snd_pcm_undo_start` 用 `SNDRV_PCM_TRIGGER_STOP` 反向触发，并且返回 `void`，它不知道自己是被回滚调用的。
- `snd_pcm_action_start` 是登记：一个 `const` 表，四个扩展点各指向一个函数，顺序由引擎决定，实现者不写控制流（R3）。

## 3. 检查：写错了谁来拦
<!-- src: sound/core/pcm_native.c:1554-1558 -->
```c
static const struct action_ops snd_pcm_action_stop = {
	.pre_action = snd_pcm_pre_stop,
	.do_action = snd_pcm_do_stop,
	.post_action = snd_pcm_post_stop
};
```
<!-- src: sound/soc/soc-dapm.c:1781-1782 -->
```c
BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq) != SND_SOC_DAPM_TYPE_COUNT);
BUILD_BUG_ON(ARRAY_SIZE(dapm_down_seq) != SND_SOC_DAPM_TYPE_COUNT);
```
<!-- src: sound/soc/soc-dapm.c:1789-1790 -->
```c
WARN_ONCE(sort[a->id] == 0, "offset a->id %d not initialized\n", a->id);
WARN_ONCE(sort[b->id] == 0, "offset b->id %d not initialized\n", b->id);
```
读法：
- 撤销扩展点返回 `void`（`sound/core/pcm_native.c:1235` 的 `undo_action`）：写成会失败的撤销，类型上就写不出来，这是 R2 的类型层强制。
- `snd_pcm_action_stop` 没有 `.undo_action` 字段，编译器不报错，引擎也不报错，只是这类操作不回滚；每步必须声明撤销或「无需撤销」（R1）这一条只靠约定。
- 顺序只来自表这一点（R3、R8）的编译期检查在另一个子系统里：ASoC 的 DAPM 用 `BUILD_BUG_ON` 要求顺序表与类型枚举等长，表比枚举短或长都编译不过。
- 第 1789 行的 `WARN_ONCE(sort[a->id] == 0, ...)` 是运行期兜底：表等长但某项漏填为 0 时告警。
- 引擎的撤销失败路径：撤销扩展点返回 `void`，所以 ALSA 里没有「撤销再失败」的处理，规则 R2 在这里靠类型成立，不靠运行期告警。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：向前走，逐步「做」 | `sound/core/pcm_native.c:1270` 的 `ops->do_action` |
| 固定流程：失败后引擎回滚已做的步骤 | `sound/core/pcm_native.c:1272-1277` 的 `ops->undo_action(s1, state)` |
| 固定流程：失败者自己不撤销（组版本） | `sound/core/pcm_native.c:1274` 的 `s1 == s` |
| 固定流程：全部成功后提交 | `sound/core/pcm_native.c:1284` 的 `ops->post_action` |
| 扩展点：做、撤销 | `sound/core/pcm_native.c:1490-1495` 的 `snd_pcm_action_start` |
| 扩展点：撤销可空 | `sound/core/pcm_native.c:1554` 的 `snd_pcm_action_stop`（无 `.undo_action`） |
| R2 撤销不得失败 | `sound/core/pcm_native.c:1235` 的 `void (*undo_action)` |
| R5 回滚由引擎决定 | `sound/core/pcm_native.c:1272` 的 `ops->undo_action` 判断在引擎里 |
| R6 pre 不碰外部系统 | `sound/core/pcm_native.c:1438` 的 `snd_pcm_pre_start` |
| R8 表覆盖所有类型 | `sound/soc/soc-dapm.c:1781` 的 `BUILD_BUG_ON` |

## 5. 再看一处：CPU 热插拔
CPU 热插拔是卡里的主实例：一张有序的步骤表，每步带 startup 和 teardown。
<!-- src: kernel/cpu.c:2059-2068 -->
```c
	[CPUHP_RANDOM_PREPARE] = {
		.name			= "random:prepare",
		.startup.single		= random_prepare_cpu,
		.teardown.single	= NULL,
	},
	[CPUHP_WORKQUEUE_PREP] = {
		.name			= "workqueue:prepare",
		.startup.single		= workqueue_prepare_cpu,
		.teardown.single	= NULL,
	},
```
<!-- src: kernel/cpu.c:1027-1037 -->
```c
ret = cpuhp_invoke_callback_range(true, cpu, st, target);
if (ret) {
	pr_debug("CPU UP failed (%d) CPU %u state %s (%d)\n",
		 ret, cpu, cpuhp_get_step(st->state)->name,
		 st->state);

	cpuhp_reset_state(cpu, st, prev_state);
	if (can_rollback_cpu(st))
		WARN_ON(cpuhp_invoke_callback_range(false, cpu, st,
						    prev_state));
}
```
<!-- src: drivers/misc/vcpu_stall_detector.c:194-197 -->
```c
ret = cpuhp_setup_state(CPUHP_AP_ONLINE_DYN,
			"virt/vcpu_stall_detector:online",
			start_stall_detector_cpu,
			stop_stall_detector_cpu);
```
读法：
- 台阶表里每一项以枚举值为下标，位置就是顺序，业务不写数字（R3）；`.teardown.single = NULL` 表示这一步没有撤销，引擎跳过它，含义不明的留空是 R1 说的情形。
- `cpuhp_invoke_callback_range(true, ...)` 向前走；失败后 `cpuhp_reset_state` 由引擎翻转方向，再用同一个函数的 `false` 参数向后走回 `prev_state`，步骤自己不知道回滚（R5）。回滚中再失败只有 `WARN_ON`，撤销没有第二层补救（R2）。
- `cpuhp_setup_state` 的调用把一级台阶登记到动态区 `CPUHP_AP_ONLINE_DYN`，后两个参数分别是 startup 和 teardown；顺序由引擎分配，调用方不指定。

和 ALSA 例子相同的是：做与撤销成对、失败后由引擎回滚而不是步骤自己回滚。不同的是：这里是一张多级的有序表，下线就是同一张表反着走。
