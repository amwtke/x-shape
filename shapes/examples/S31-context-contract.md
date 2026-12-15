# S31 上下文契约：源码走读

> 规格卡：[S31 上下文契约](../S31-context-contract.md)｜源码：Linux 7.0｜实例：无线栈 `mac80211` 的 `sta_state` 回调
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个形状是什么

把「这段代码只能在什么场合调用」（必须在事务里、必须持有某把锁、不能在某类线程上）写成声明，由工具在编译期或运行期检查。

- **生活里**：「进工地必须戴安全帽」写在门口并由门禁检查，而不是靠师傅口头提醒。
- **业务里**：「此方法必须在事务中调用」「不能在事件循环线程里做阻塞操作」「调用前必须已设置租户上下文」。
- **属于**：[X14 上下文契约](../X14-context-contract.md)，把「什么场合能调我」写成声明，让工具检查。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 cfg80211 与 mac80211 这一条线：nl80211 的入口钩子替命令处理函数统一取锁和取对象；mac80211 的包装函数 `drv_sta_state` 在调用驱动回调前断言「可以睡眠」和「已持 wiphy 锁」；驱动 `mac80211_hwsim` 只填回调本身。契约在头文件注释里以文字声明，在包装层以运行期断言检查，在 `kcov` 里以字段注解让编译器检查。

## 1. 框架这边：固定的流程
<!-- src: net/wireless/nl80211.c:19172-19173 -->
```c
.pre_doit = nl80211_pre_doit,
.post_doit = nl80211_post_doit,
```
<!-- src: net/wireless/nl80211.c:18056-18068 -->
```c
if (WARN_ON(ops->internal_flags >= ARRAY_SIZE(nl80211_internal_flags)))
	return -EINVAL;

internal_flags = nl80211_internal_flags[ops->internal_flags];

rtnl_lock();
if (internal_flags & NL80211_FLAG_NEED_WIPHY) {
	rdev = cfg80211_get_dev_from_info(genl_info_net(info), info);
	if (IS_ERR(rdev)) {
		err = PTR_ERR(rdev);
		goto out_unlock;
	}
	info->user_ptr[0] = rdev;
```
<!-- src: net/mac80211/driver-ops.c:134-152 -->
```c
int drv_sta_state(struct ieee80211_local *local,
		  struct ieee80211_sub_if_data *sdata,
		  struct sta_info *sta,
		  enum ieee80211_sta_state old_state,
		  enum ieee80211_sta_state new_state)
{
	int ret = 0;

	might_sleep();
	lockdep_assert_wiphy(local->hw.wiphy);

	sdata = get_bss_sdata(sdata);
	if (!check_sdata_in_driver(sdata))
		return -EIO;

	trace_drv_sta_state(local, sdata, &sta->sta, old_state, new_state);
	if (local->ops->sta_state) {
		ret = local->ops->sta_state(&local->hw, &sdata->vif, &sta->sta,
					    old_state, new_state);
```
读法：
- `.pre_doit` 与 `.post_doit` 挂在 family 上，引擎在每个命令处理函数前后调用它们：这是固定流程第 1 步和第 4 步（上下文由引擎建立、统一收尾）。
- `nl80211_pre_doit` 里的 `rtnl_lock()` 与 `NL80211_FLAG_NEED_WIPHY` 分支：按命令登记的标志取锁、取 `rdev`，放进 `info->user_ptr[0]`；命令处理函数拿到的已是满足前置的对象（C3、C11）。
- `drv_sta_state` 里的 `might_sleep()` 与 `lockdep_assert_wiphy`：包装层在调用扩展点之前断言上下文，对应固定流程第 2 步（C2）。
- `check_sdata_in_driver(sdata)` 不成立就返回 `-EIO`：前置条件「对象已加入驱动」由包装层检查，驱动回调不用再检查。
- `local->ops->sta_state(...)` 是唯一调用驱动回调的位置，断言都在它前面。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/net/mac80211.h:4153-4161 -->
```c
 * @sta_state: Notifies low level driver about state transition of a
 *	station (which can be the AP, a client, IBSS/WDS/mesh peer etc.)
 *	This callback is mutually exclusive with @sta_add/@sta_remove.
 *	It must not fail for down transitions but may fail for transitions
 *	up the list of states. Also note that after the callback returns it
 *	isn't safe to use the pointer, not even RCU protected - no RCU grace
 *	period is guaranteed between returning here and freeing the station.
 *	See @sta_pre_rcu_remove if needed.
 *	The callback can sleep.
```
<!-- src: drivers/net/wireless/virtual/mac80211_hwsim.c:2735-2745 -->
```c
static int mac80211_hwsim_sta_state(struct ieee80211_hw *hw,
				    struct ieee80211_vif *vif,
				    struct ieee80211_sta *sta,
				    enum ieee80211_sta_state old_state,
				    enum ieee80211_sta_state new_state)
{
	if (new_state == IEEE80211_STA_NOTEXIST)
		return mac80211_hwsim_sta_remove(hw, vif, sta);

	if (old_state == IEEE80211_STA_NOTEXIST)
		return mac80211_hwsim_sta_add(hw, vif, sta);
```
<!-- src: drivers/net/wireless/virtual/mac80211_hwsim.c:4235-4235 -->
```c
.sta_state = mac80211_hwsim_sta_state,
```
读法：
- `include/net/mac80211.h:4153-4161` 的注释是契约声明本身：`The callback can sleep` 写明可否阻塞，`mutually exclusive with @sta_add/@sta_remove` 写明与其他回调的关系，`must not fail for down transitions` 写明失败的限制。这是层 1，只有文字，不被工具核对。
- `mac80211_hwsim_sta_state` 填的就是这个扩展点；函数体里没有取锁、没有 `might_sleep()`，因为这些由包装层 `drv_sta_state` 在前面完成。
- `new_state == IEEE80211_STA_NOTEXIST` 与 `old_state == IEEE80211_STA_NOTEXIST` 两个分支：驱动只按状态转换做自己的事，转换的方向由引擎给出。
- `drivers/net/wireless/virtual/mac80211_hwsim.c:4235` 的 `.sta_state` 是登记的那一行。

## 3. 检查：写错了谁来拦
<!-- src: include/net/cfg80211.h:6349-6349 -->
```c
#define lockdep_assert_wiphy(wiphy) lockdep_assert_held(&(wiphy)->mtx)
```
<!-- src: kernel/sched/core.c:8865-8866 -->
```c
pr_err("BUG: sleeping function called from invalid context at %s:%d\n",
       file, line);
```
<!-- src: kernel/kcov.c:58-64 -->
```c
enum kcov_mode		mode __guarded_by(&lock);
/* Size of arena (in long's). */
unsigned int		size __guarded_by(&lock);
/* Coverage buffer shared with user space. */
void			*area __guarded_by(&lock);
/* Task for which we collect coverage, or NULL. */
struct task_struct	*t __guarded_by(&lock);
```
读法：
- `lockdep_assert_wiphy` 展开为 `lockdep_assert_held(&(wiphy)->mtx)`：调用方没持 wiphy 锁，调试内核在运行期报错。只在跑到这条路径且开了 lockdep 时才发现（层 2）。
- `kernel/sched/core.c:8865` 的 `pr_err("BUG: sleeping function called from invalid context`：`might_sleep()` 在原子上下文里被调用时打印这条报告，挡住的是在不可阻塞的上下文里调用了可阻塞的操作（C4）；同样只在调试内核里有效。
- `kcov.c` 里每个字段后面的 `__guarded_by(&lock)`：编译器（Clang 22.1 以上）在访问这些字段而没持 `lock` 时给出警告（层 3，C8），不依赖运行时有没有跑到。
- 「所有调用都必须走 `drv_sta_state` 这样的包装」这一条没有机器检查，只靠约定；包装层断言是否齐全也没有检查。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：引擎建立上下文 | `net/wireless/nl80211.c:18061` 的 `rtnl_lock()`，`:19172` 的 `.pre_doit` |
| 固定流程 2：调用前断言 | `net/mac80211/driver-ops.c:142-143` 的 `might_sleep()` 与 `lockdep_assert_wiphy` |
| 固定流程 3：调用扩展点 | `net/mac80211/driver-ops.c:151` 的 `local->ops->sta_state` |
| 固定流程 4：引擎统一收尾 | `net/wireless/nl80211.c:19173` 的 `.post_doit` |
| 扩展点：可否阻塞 | `include/net/mac80211.h:4161` 的 `The callback can sleep` |
| 扩展点：前置条件 | `net/mac80211/driver-ops.c:146-147` 的 `check_sdata_in_driver` |
| C2 包装层断言 | `net/mac80211/driver-ops.c:142-143` |
| C3 上下文由引擎建立 | `net/wireless/nl80211.c:18056-18068` 里按 `nl80211_internal_flags` 查标志取对象 |
| C4 不得升级上下文 | `kernel/sched/core.c:8865` 的报错 |
| C8 字段注解 | `kernel/kcov.c:58-64` 的 `__guarded_by` |
