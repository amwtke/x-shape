# S57 按时刻表触发：源码走读

> 规格卡：[S57 按时刻表触发](../S57-schedule-trigger.md)｜源码：Linux 7.0｜实例：POSIX 周期定时器，进程给起点和周期，到点收信号，漏掉几拍随信号一起告诉它
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

没人请求，只因为时间到了就做，做完还有下一次。错过了怎么办、上一次没跑完怎么办、几台机器谁来跑、改了时间旧的那次算不算，都事先定好。

- **生活里**：小区每天早上七点收垃圾：下雪停了两天，雪停后只来一趟，不会连来三趟；上一车没装完，下一车不进场。
- **业务里**：每天凌晨跑日终对账；每月 1 号出账单；会员到期自动续费；每 5 分钟拉一次渠道状态。
- **属于**：[X11 异步与延后](../X11-async-and-deferred.md)，现在不做完，记下来，由固定的地方在固定的时机做。同一个构形下的其它变体：[S18 请求对象与完成回调](../S18-request-completion.md)、[S19 边界兑现](../S19-settle-at-boundary.md)、[S21 事件位与单消费者](../S21-event-bits-single-consumer.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
进程调 `timer_create` 和 `timer_settime`，说「从这个时刻起，每隔这么久叫我一次」。到点内核给它排一个信号。信号一直没取走时，后面的拍不会一次次排进来；等取走时，内核一步跳到下一拍，把漏掉的个数交给进程。中途改了时间，已经排着的旧信号会被丢掉。
要先说清楚范围。能对得上卡的是三件事：推进下一次、错过了记次数、改期后旧的那次不触发。下一次时刻落盘、认领、多机、宕机接手、日历时刻表，内核里都没有。定时器只在内存里，进程没了它也没了。

## 1. 框架这边：固定的流程

先是登记。起点如果是相对时间，先换成绝对时刻，记在定时器上，再挂进定时器队列。
<!-- src: kernel/time/posix-timers.c:819-824 -->
```c
if (!absolute)
	expires = ktime_add_safe(expires, hrtimer_cb_get_time(timer));
hrtimer_set_expires(timer, expires);

if (!sigev_none)
	hrtimer_start_expires(timer, HRTIMER_MODE_ABS);
```
到点时回调只做一件事：排信号。返回 `HRTIMER_NORESTART`，也就是这时不算下一拍、不重挂。周期定时器只记一个状态 `POSIX_TIMER_REQUEUE_PENDING`，意思是下一拍欠着，等信号被取走再排（`kernel/time/posix-timers.c:356`）。
<!-- src: kernel/time/posix-timers.c:367-374 -->
```c
static enum hrtimer_restart posix_timer_fn(struct hrtimer *timer)
{
	struct k_itimer *timr = container_of(timer, struct k_itimer, it.real.timer);

	guard(spinlock_irqsave)(&timr->it_lock);
	posix_timer_queue_signal(timr);
	return HRTIMER_NORESTART;
}
```
排信号时还有一道合并：这个定时器的信号已经在队里，就不排第二份。
<!-- src: kernel/signal.c:2061-2065 -->
```c
if (unlikely(!list_empty(&q->list))) {
	/* This holds a reference count already */
	result = TRACE_SIGNAL_ALREADY_PENDING;
	goto out;
}
```
取信号时先核一遍，再推进。序号对不上，说明排队以后定时器被改过或删过，这个信号丢掉。对得上才重挂，并把漏掉的个数写进 `si_overrun`。
<!-- src: kernel/time/posix-timers.c:308-320 -->
```c
if (timr->it_signal_seq != timr->it_sigqueue_seq || WARN_ON_ONCE(!posixtimer_valid(timr)))
	return false;

if (!timr->it_interval || WARN_ON_ONCE(timr->it_status != POSIX_TIMER_REQUEUE_PENDING))
	return true;

timr->kclock->timer_rearm(timr);
timr->it_status = POSIX_TIMER_ARMED;
timr->it_overrun_last = timr->it_overrun;
timr->it_overrun = -1LL;
++timr->it_signal_seq;
info->si_overrun = timer_overrun_to_int(timr);
return true;
```
重挂这一步，对 `hrtimer` 这几种时钟是下面这个函数（闹钟时钟另有 `alarm_forward_now`，`kernel/time/alarmtimer.c:530`）。
<!-- src: kernel/time/posix-timers.c:291-297 -->
```c
static void common_hrtimer_rearm(struct k_itimer *timr)
{
	struct hrtimer *timer = &timr->it.real.timer;

	timr->it_overrun += hrtimer_forward_now(timer, timr->it_interval);
	hrtimer_restart(timer);
}
```
跳拍在 `hrtimer_forward` 里。看它怎么用一次除法算出过了几个周期，而不用循环一拍一拍地追。
<!-- src: kernel/time/hrtimer.c:1059-1074 -->
```c
if (unlikely(delta >= interval)) {
	s64 incr = ktime_to_ns(interval);

	orun = ktime_divns(delta, incr);
	hrtimer_add_expires_ns(timer, incr * orun);
	if (hrtimer_get_expires(timer) > now)
		return orun;
	/*
	 * This (and the ktime_add() below) is the
	 * correction for exact:
	 */
	orun++;
}
hrtimer_add_expires(timer, interval);

return orun;
```
最后是改期。`timer_settime` 动手之前先把序号加一。
<!-- src: kernel/time/posix-timers.c:931-934 -->
```c
/* Prevent signal delivery and rearming. */
timr->it_signal_seq++;

int ret = timr->kclock->timer_set(timr, tmr_flags, new_spec64, old_spec64);
```

读法：
- 新时刻是从原来的到期时刻往后加整数个周期，取走得晚不会让节拍漂移。
- `it_overrun` 从 -1 起算，`hrtimer_forward` 返回的个数把本次也算在内，两个相加正好是「除了这一次，又漏了几次」。
- 到点和取走之间什么也不累加。次数是取走时一次算出来的；中途调 `timer_gettime` 也会提前推进并累加（`kernel/time/posix-timers.c:708-709`）。
- 排信号时先记下当时的序号（`kernel/signal.c:1997`），再看队里有没有。所以改期后新时刻到了、旧信号还没取走时，队里那一份按新序号算，只送一次。
- 删除定时器同样先把序号加一（`kernel/time/posix-timers.c:1033`）。
- 改期时回调正在跑，会返回 `TIMER_RETRY`，等它跑完再改（`kernel/time/posix-timers.c:891-892`）。

## 2. 业务这边：一个实现者写了什么
定时器的使用者是用户态程序。内核源码树里的自测程序就是一个现成的例子。它给一个起点和一个周期，都是 100 毫秒。
<!-- src: tools/testing/selftests/timers/posix_timers.c:578-583 -->
```c
its.it_value.tv_sec = 0;
its.it_value.tv_nsec = 100000000;
its.it_interval.tv_sec = 0;
its.it_interval.tv_nsec = 100000000;
if (timer_settime(timerid, 0, &its, NULL))
	fatal_error(name, "timer_settime()");
```
处理函数数自己被叫了几次，并把漏掉的个数累加起来。
<!-- src: tools/testing/selftests/timers/posix_timers.c:234-237 -->
```c
if (tsig) {
	tsig->signals++;
	tsig->overruns += si->si_overrun;
}
```
它先把信号挡住整整一秒再放开，然后断言：只收到 1 次，漏了 9 次。
<!-- src: tools/testing/selftests/timers/posix_timers.c:593-601 -->
```c
/* Unblock it, which should deliver a signal */
if (sigprocmask(SIG_UNBLOCK, &set, NULL))
	fatal_error(name, "sigprocmask(SIG_UNBLOCK)");

if (timer_delete(timerid))
	fatal_error(name, "timer_delete()");

ksft_test_result(tsig.signals == 1 && tsig.overruns == 9,
		 "check_overrun %s\n", name);
```

读法：
- 使用者填三样：起点、周期、收到以后做什么。名字、时刻表表达式、时区都没有。
- 错过的办法只有一种，合成一次并告诉次数。要不要按次数补做，全在处理函数里。
- 不读 `si_overrun` 也能跑，漏掉的就无声没了。

## 3. 检查：写错了谁来拦
读法：
- 运行时能拦的：对还挂在队里的定时器做推进会 `WARN_ON` 并且什么都不推（`kernel/time/hrtimer.c:1053-1054`）；时间值不合法返回 `-EINVAL`（`kernel/time/posix-timers.c:915-917`）；过期的旧信号按序号丢掉（`kernel/time/posix-timers.c:308`）。
- 同一个自测文件里的 `check_rearm` 验改期：信号挡着时把定时器改成 10 秒后的单次，放开后断言一个信号都收不到。
- 没有机器拦的：处理函数忽略漏掉的次数；处理函数做得比周期还久。内核只管通知有没有被取走，不知道业务做完没有。
- 没有登记查重。同一件事建两个定时器，就会收两份。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：登记 | `common_hrtimer_arm` 设到期时刻并挂上（`kernel/time/posix-timers.c:821-824`）；任务名查重、落盘内核里没有 |
| 固定流程第 2 步：认领 | 定时器按时间序排队；认领、持有者、租期内核里没有 |
| 固定流程第 3 步：到点再核 | 比序号和有效性（`kernel/time/posix-timers.c:308`）；「认领还归自己」内核里没有 |
| 固定流程第 4 步：算错过 | 只数个数（`kernel/time/posix-timers.c:295`）；错过阈值和可选办法内核里没有 |
| 固定流程第 5 步：推进和派发 | 一步跳到未来（`kernel/time/hrtimer.c:1062-1063`）；次序固定为通知取走后才推进；落盘和运行记录内核里没有 |
| 固定流程第 6 步：过重叠 | 只有合并留一个（不重挂，加上 `kernel/signal.c:2061`）；跳过、排队、顶掉内核里没有 |
| 固定流程第 7 步：执行 | 进程的处理函数；占住、续租、限时内核里没有 |
| 固定流程第 8 步：接手 | 内核里没有 |
| 四个必答项的显式声明（错过、重叠、推进次序、运行键） | 内核里没有：前三样写死在流程里，运行键没有这个东西 |
| R2 沿原节拍、一步跳过 | `kernel/time/hrtimer.c:1063-1064` |
| R3 错过次数交给业务 | `it_overrun_last`（`kernel/time/posix-timers.c:316`）和 `si_overrun`（`:319`）；读不读靠约定 |
| R6 不并发、待跑有上限 | 待取的通知最多一份（`kernel/signal.c:2061`）；运行本身并不并发，内核不管 |
| R8 改期后旧的不生效 | `kernel/time/posix-timers.c:932`、`:1033` 换序号，`:308` 丢掉 |
| R10 到 R12 落盘认领、租期接手、计划时刻做键 | 内核里没有 |
| R13 时区和墙钟被改 | 这个实例里没有时区；时钟被改的通知见卡上 timerfd 那一条 |

## 5. 再看一处
RTC 定时队列是另一个子系统（`drivers/rtc`）：一个硬件闹钟排很多到点项。闹钟响了，`rtc_timer_do_work` 在一个循环里把所有已到点的都处理掉。每次取最早的一项，先摘下，再回调。
<!-- src: drivers/rtc/interface.c:947-957 -->
```c
while ((next = timerqueue_getnext(&rtc->timerqueue))) {
	if (next->expires > now)
		break;

	/* expire timer */
	timer = container_of(next, struct rtc_timer, node);
	timerqueue_del(&rtc->timerqueue, &timer->node);
	trace_rtc_timer_dequeue(timer);
	timer->enabled = 0;
	if (timer->func)
		timer->func(timer->rtc);
```
带周期的项回调完只加一个周期，再放回队里。
<!-- src: drivers/rtc/interface.c:961-967 -->
```c
if (ktime_to_ns(timer->period)) {
	timer->node.expires = ktime_add(timer->node.expires,
					timer->period);
	timer->enabled = 1;
	timerqueue_add(&rtc->timerqueue, &timer->node);
	trace_rtc_timer_enqueue(timer);
}
```
新时刻如果还在过去，循环马上又取到它。落后几拍就回调几次，没有次数上限。同样是「错过了」，前面的定时器合成一次给个数，这里逐拍补。两种都有道理，所以卡把它定成任务要自己声明的一项；照这里写业务代码时，记得补上次数上限（R5）。
