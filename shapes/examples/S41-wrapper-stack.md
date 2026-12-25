# S41 同接口套层：源码走读

> 规格卡：[S41 同接口套层](../S41-wrapper-stack.md)｜源码：Linux 7.0｜实例：网络设备的叠层：vlan 虚拟设备套在真实网卡上，登记、层数上限、状态通知由核心做，转发写在 vlan 自己手里
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一层实现包着同一个接口的下一层：大多数调用原样往下传，只拦自己关心的那几个。每层自己决定要不要往里传；层的先后顺序只在一个地方定。

- **生活里**：寄信加服务：信还是那封信，外面可以再套挂号、保价、加急，每套一层多一道处理。
- **业务里**：给调用第三方的客户端依次套上打点、重试、限速、鉴权，每一层的接口都和原来的客户端一样；Web 框架里一层套一层的中间件。
- **属于**：[X12 钩子](../X12-hooks.md)，主流程在固定的点上调用别人登记的回调：通知，或者拦截。同一个构形下的其它变体：[S20 事件通知链](../S20-notifier-chain.md)、[S22 钩子点与裁决栈](../S22-hook-verdict-stack.md)、[S43 先缺省后定制](../S43-defaults-then-customize.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是网络设备的叠层：一个 vlan 设备是一层，它下面是真实网卡（或者另一个 vlan）。内核核心的 `__netdev_upper_dev_link` 负责登记上下关系、拒绝叠成环、限制层数、通知别人；vlan 自己只写发送时要加的标签，其余操作靠一张手写的操作表。先说清楚一件事：内核里这种「同一个接口叠多层」的写法并不统一。网络设备走到卡里六步的五步，缺的是第 3 步：没拦的操作没有框架代为转发，每个上层自己手写。中断域有一族现成的转发函数，i2c 复用器由核心代做转发，块设备和 qdisc 又是另一种写法。所以这页讲的是其中最完整的一家，不是「标准做法」。

## 1. 框架这边：固定的流程
<!-- src: net/core/dev.c:8880-8890 -->
```c
ASSERT_RTNL();

if (dev == upper_dev)
	return -EBUSY;

/* To prevent loops, check if dev is not upper device to upper_dev. */
if (__netdev_has_upper_dev(upper_dev, dev))
	return -EBUSY;

if ((dev->lower_level + upper_dev->upper_level) > MAX_NEST_DEV)
	return -EMLINK;
```
<!-- src: net/core/dev.c:8901-8908 -->
```c
ret = call_netdevice_notifiers_info(NETDEV_PRECHANGEUPPER,
				    &changeupper_info.info);
ret = notifier_to_errno(ret);
if (ret)
	return ret;

ret = __netdev_adjacent_dev_link_neighbour(dev, upper_dev, upper_priv,
					   master);
```
<!-- src: net/core/dev.c:8912-8923 -->
```c
ret = call_netdevice_notifiers_info(NETDEV_CHANGEUPPER,
				    &changeupper_info.info);
ret = notifier_to_errno(ret);
if (ret)
	goto rollback;

__netdev_update_upper_level(dev, NULL);
__netdev_walk_all_lower_dev(dev, __netdev_update_upper_level, NULL);

__netdev_update_lower_level(upper_dev, priv);
__netdev_walk_all_upper_dev(upper_dev, __netdev_update_lower_level,
			    priv);
```
读法：
- 整个 `__netdev_upper_dev_link` 就是卡里固定流程第 1 步的「一个地方登记」：这里的 `dev` 是下层，`upper_dev` 是新套上来的一层，所有层都必须经过这个函数（R1）。
- 第一块：`ASSERT_RTNL` 要求调用者持着统一的锁；`-EBUSY` 拒绝自己叠自己和成环；`MAX_NEST_DEV` 是层数上限，超了返回 `-EMLINK`（固定流程第 4 步，R4）。
- 第二块：登记前先发 `NETDEV_PRECHANGEUPPER`，别的模块可以在这里否决；然后才建立邻接关系（固定流程第 1 步）。
- 第三块：登记后发 `NETDEV_CHANGEUPPER`，再重算上下两边的层数。`__netdev_update_upper_level` 和 `__netdev_update_lower_level` 沿整条链更新层数，所以上限判断用的是整条链的深度，不是相邻两层（固定流程第 4 步）。
- 这个函数里没有任何「转发」：第 3 步在网络设备里不归框架。

## 2. 业务这边：一个实现者写了什么
<!-- src: net/8021q/vlan.c:183-187 -->
```c
err = netdev_upper_dev_link(real_dev, dev, extack);
if (err)
	goto out_unregister_netdev;

vlan_stacked_transfer_operstate(real_dev, dev, vlan);
```
<!-- src: net/8021q/vlan_dev.c:121-126 -->
```c
skb->dev = vlan->real_dev;
len = skb->len;
if (unlikely(netpoll_tx_running(dev)))
	return vlan_netpoll_send_skb(vlan, skb);

ret = dev_queue_xmit(skb);
```
<!-- src: net/8021q/vlan_dev.c:1010-1022 -->
```c
static const struct net_device_ops vlan_netdev_ops = {
	.ndo_change_mtu		= vlan_dev_change_mtu,
	.ndo_init		= vlan_dev_init,
	.ndo_uninit		= vlan_dev_uninit,
	.ndo_open		= vlan_dev_open,
	.ndo_stop		= vlan_dev_stop,
	.ndo_start_xmit =  vlan_dev_hard_start_xmit,
	.ndo_validate_addr	= eth_validate_addr,
	.ndo_set_mac_address	= vlan_dev_set_mac_address,
	.ndo_set_rx_mode	= vlan_dev_set_rx_mode,
	.ndo_change_rx_flags	= vlan_dev_change_rx_flags,
	.ndo_eth_ioctl		= vlan_dev_ioctl,
	.ndo_neigh_setup	= vlan_dev_neigh_setup,
```
读法：
- 第一块是登记：`vlan.c` 里一行 `netdev_upper_dev_link(real_dev, dev, extack)`，把自己（`dev`）挂到真实网卡（`real_dev`）之上，失败就退出，只此一处（R1）。紧跟着 `vlan_stacked_transfer_operstate` 把下层的链路状态抄给自己，是第 2 步「下层的状态并到上层」在这里的手动调用。
- 第二块是「被拦的操作」扩展点：`vlan_dev_hard_start_xmit` 把包的出口设备改成 `real_dev`，再调 `dev_queue_xmit` 往下一层送，这就是「每层手里只有下一层，调用从外往里穿」。
- 第三块是 `vlan_netdev_ops`：整张操作表由 vlan 自己逐项填。表里每一项都有一个手写的函数，没拦的操作也要自己写一个转发函数，这就是 R3 在网络设备里没有做到的地方。按 `grep -c '^	\.ndo_' net/8021q/vlan_dev.c` 在这个文件里数到 27 行 `.ndo_` 赋值，这里只贴了前 13 行。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/netdevice.h:99 -->
```c
#define MAX_NEST_DEV 8
```
<!-- src: net/8021q/vlan.c:500-516 -->
```c
case NETDEV_UNREGISTER:
	/* twiddle thumbs on netns device moves */
	if (dev->reg_state != NETREG_UNREGISTERING)
		break;

	vlan_group_for_each_dev(grp, i, vlandev) {
		/* removal of last vid destroys vlan_info, abort
		 * afterwards */
		if (vlan_info->nr_vids == 1)
			last = true;

		unregister_vlan_dev(vlandev, &list);
		if (last)
			break;
	}
	unregister_netdevice_many(&list);
	break;
```
读法：
- 有机器检查的：`-EBUSY`、`-EMLINK` 和 `ASSERT_RTNL`（都在第 1 节第一块）：成环、超层数、没持锁，登记那一刻就被挡住（R1、R4）。上限 `MAX_NEST_DEV` 是 8，是网络设备自己拍的数。qdisc 的深度判断写的是 7，文件系统的上限是 2（`include/linux/fs.h:299` 的 `FILESYSTEM_MAX_STACK_DEPTH`），各家互不相通。
- 下层消失怎么通知上层：核心发 `NETDEV_UNREGISTER`，由 vlan 自己在通知处理里把挂在这块网卡上的所有 vlan 设备拆掉（第二块，固定流程第 5 步和第 6 步）。通知通道是核心给的，「收到后要拆」是 vlan 自己写的；别的上层驱动不写这一段，核心也不会替它写，这一条只靠约定。
- R3「没拦的操作默认转发、层不手抄」：没有检查。`vlan_netdev_ops` 少填一项、或者后来内核给 `net_device_ops` 加了新操作而 vlan 没跟上，不会报错，该项落到核心的缺省行为。内核里没有任何一家检查「该转发的是否都转发了」，这是卡里 R8 标「迁移新增」的原因。
- 拆除顺序、锁的分层：网络设备按层数给锁分类（`include/linux/netdevice.h:4906` 的 `spin_lock_nested`），是 lockdep 检查，本页没有摘录。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：一个地方登记 | `net/core/dev.c:8944` 的 `netdev_upper_dev_link`，实际逻辑在 `net/core/dev.c:8861` 的 `__netdev_upper_dev_link` |
| 固定流程第 2 步：下层状态并到上层 | `net/core/dev.c:11139` 的 `netif_stacked_transfer_operstate`；vlan 在 `net/8021q/vlan.c:187` 调 `vlan_stacked_transfer_operstate`。要上层自己记得调 |
| 固定流程第 3 步：默认转发 | 网络设备里没有；vlan 手写 `net/8021q/vlan_dev.c:1010` 的 `vlan_netdev_ops` |
| 固定流程第 4 步：限层数、防环 | `net/core/dev.c:8883` 与 `:8887` 的 `-EBUSY`、`net/core/dev.c:8890` 的 `-EMLINK`、`include/linux/netdevice.h:99` 的 `MAX_NEST_DEV` |
| 固定流程第 5 步：下层变了通知上层 | `net/core/dev.c:8901` 的 `NETDEV_PRECHANGEUPPER`；`net/8021q/vlan.c:500` 的 `NETDEV_UNREGISTER` |
| 固定流程第 6 步：拆除 | `net/8021q/vlan.c:511` 的 `unregister_vlan_dev`；`net/core/dev.c:9027` 的 `netdev_upper_dev_unlink` |
| 扩展点：被拦的操作 | `net/8021q/vlan_dev.c:100` 的 `vlan_dev_hard_start_xmit` |
| 扩展点：层的登记项 | `net/8021q/vlan.c:183` 的 `netdev_upper_dev_link` 调用 |
| R1 一个入口登记 | `net/core/dev.c:8880` 的 `ASSERT_RTNL` |
| R4 限层数防环 | 同第 4 步一行 |
| R8 每层覆盖全部方法 | 内核里没有，迁移新增 |

## 5. 再看一处
<!-- src: drivers/i2c/i2c-mux.c:39-56 -->
```c
static int __i2c_mux_master_xfer(struct i2c_adapter *adap,
				 struct i2c_msg msgs[], int num)
{
	struct i2c_mux_priv *priv = adap->algo_data;
	struct i2c_mux_core *muxc = priv->muxc;
	struct i2c_adapter *parent = muxc->parent;
	int ret;

	/* Switch to the right mux port and perform the transfer. */

	ret = muxc->select(muxc, priv->chan_id);
	if (ret >= 0)
		ret = __i2c_transfer(parent, msgs, num);
	if (muxc->deselect)
		muxc->deselect(muxc, priv->chan_id);

	return ret;
}
```
这是 i2c 复用器核心的 `__i2c_mux_master_xfer`。和 vlan 相反，这里的转发由核心代做：调用 `select` 切到对应通道，再用 `__i2c_transfer` 交给父适配器，最后调 `deselect`。使用复用器的驱动只写 `select` 与 `deselect` 两个回调（`include/linux/i2c-mux.h:27`），不用手抄转发。功能位同样由核心取父的：`drivers/i2c/i2c-mux.c:127` 的 `functionality`。这是卡里 R3 和 R2 做得比较完整的一家。代价是它只有这一个接口要转发，操作少；网络设备的操作表大得多，核心没有替它做。
