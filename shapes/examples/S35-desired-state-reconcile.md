# S35 期望状态对账：源码走读

> 规格卡：[S35 期望状态对账](../S35-desired-state-reconcile.md)｜源码：Linux 7.0｜实例：网络设备的特性对账（`wanted_features` 存期望，`features` 是现状）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

不记过程，只保存「应该是什么样」。一个同步函数读出现状和期望比，差什么补什么；期望变了、现状变了、重启之后，都只是再跑一遍这个函数。

- **生活里**：空调设 26 度：它不记自己开过几次压缩机，只管量现在几度、差多少补多少；停电再来电也一样。
- **业务里**：以 ERP 的库存为准，定时把电商平台上的库存改成一致；配置中心改了配置，各节点拉到最新值对齐，不重放历史修改。
- **属于**：[X15 恢复与对账](../X15-recovery-and-reconcile.md)，做到一半进程没了，回来能接着做完或撤干净。同一个构形下的其它变体：[S33 意图日志与重放](../S33-intent-log-replay.md)、[S34 待办标记与重做](../S34-dirty-mark-redo.md)、[S53 进度位点续做](../S53-progress-cursor-resume.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是网络设备的「特性开关」（校验和卸载、分片卸载这类）。用户想要哪些特性，存在 `wanted_features` 里；设备现在实际开着哪些，是 `features`。内核里有一个函数 `__netdev_update_features`，不管是谁来触发（用户改设置、设备注册、驱动说「条件变了」），都只做一件事：算出现在该是什么，和现状比，有差才去调驱动的 `ndo_set_features`。读完能看到这个函数的四个部分、用户改期望时只动期望的那一段、一个真实驱动只写了什么，以及内核哪里在检查、哪里只靠约定。

## 1. 框架这边：固定的流程
<!-- src: net/core/dev.c:11013-11019 -->
```c
features = netdev_get_wanted_features(dev);

if (dev->netdev_ops->ndo_fix_features)
	features = dev->netdev_ops->ndo_fix_features(dev, features);

/* driver might be less strict about feature dependencies */
features = netdev_fix_features(dev, features);
```
<!-- src: net/core/dev.c:11025-11034 -->
```c
if (dev->features == features)
	goto sync_lower;

netdev_dbg(dev, "Features changed: %pNF -> %pNF\n",
	&dev->features, &features);

if (dev->netdev_ops->ndo_set_features)
	err = dev->netdev_ops->ndo_set_features(dev, features);
else
	err = 0;
```
<!-- src: net/core/dev.c:11036-11044 -->
```c
if (unlikely(err < 0)) {
	netdev_err(dev,
		"set_features() failed (%d); wanted %pNF, left %pNF\n",
		err, &features, &dev->features);
	/* return non-0 since some features might have changed and
	 * it's better to fire a spurious notification than miss it
	 */
	return -1;
}
```
读法：
- 第一块是「读期望」。`netdev_get_wanted_features`（`net/core/dev.c:11013`）从 `wanted_features` 取出用户想要的，再经驱动的 `ndo_fix_features` 和内核自己的 `netdev_fix_features` 修正成「现在实际允许的期望」（固定流程第 3 步的前半，扩展点「读期望」）。
- 第二块是「比较」。`dev->features == features`（`net/core/dev.c:11025`）相等就直接跳到 `sync_lower`，什么都不调，这是固定流程第 4 步：没有差就不做，重复调用无害（R3）。
- 有差才调驱动：`ndo_set_features`（`net/core/dev.c:11032`）是「设成这样」扩展点，传进去的是算好的目标值，不是「改了哪一项」。驱动没有提供这个函数时，`err` 取 0，也就是内核直接认账（固定流程第 3 步的后半）。
- 第三块是失败。`netdev_err`（`net/core/dev.c:11037`）的信息写着「wanted %pNF, left %pNF」，随后直接 `return -1`，函数在这里退出，下面更新 `dev->features` 的语句（`net/core/dev.c:11092`）没有执行：现状只在做成功之后才改，期望一个字没动（固定流程第 5 步，R4、R5）。
- 整个函数没有任何「做到第几项」的变量。每次进来都是从期望和现状重新算一遍（固定流程第 6 步，R7）。

## 2. 业务这边：一个实现者写了什么
先看「改期望」的一端：用户通过 ethtool 改特性时，内核只改期望，再触发同步。
<!-- src: net/ethtool/features.c:256-264 -->
```c
/* set req_wanted bits not in req_mask from old_wanted */
bitmap_and(req_wanted, req_wanted, req_mask, NETDEV_FEATURE_COUNT);
bitmap_andnot(new_wanted, old_wanted, req_mask, NETDEV_FEATURE_COUNT);
bitmap_or(req_wanted, new_wanted, req_wanted, NETDEV_FEATURE_COUNT);
if (!bitmap_equal(req_wanted, old_wanted, NETDEV_FEATURE_COUNT)) {
	dev->wanted_features &= ~dev->hw_features;
	dev->wanted_features |= ethnl_bitmap_to_features(req_wanted) & dev->hw_features;
	__netdev_update_features(dev);
}
```
再看「读期望」用到的小函数，它把用户想要的和「用户改不了的」合在一起：
<!-- src: include/linux/netdevice.h:5363-5367 -->
```c
static inline netdev_features_t netdev_get_wanted_features(
	struct net_device *dev)
{
	return (dev->features & ~dev->hw_features) | dev->wanted_features;
}
```
最后是一个真实驱动（8139cp 网卡）写的「设成这样」：
<!-- src: drivers/net/ethernet/realtek/8139cp.c:1461-1467 -->
```c
static int cp_set_features(struct net_device *dev, netdev_features_t features)
{
	struct cp_private *cp = netdev_priv(dev);
	unsigned long flags;

	if (!((dev->features ^ features) & NETIF_F_RXCSUM))
		return 0;
```
<!-- src: drivers/net/ethernet/realtek/8139cp.c:1476-1484 -->
```c
if (features & NETIF_F_HW_VLAN_CTAG_RX)
	cp->cpcmd |= RxVlanOn;
else
	cp->cpcmd &= ~RxVlanOn;

cpw16_f(CpCmd, cp->cpcmd);
spin_unlock_irqrestore(&cp->lock, flags);

return 0;
```
读法：
- `net/ethtool/features.c:261-262` 的 `dev->wanted_features` 两行只改期望，随后调 `__netdev_update_features`（`net/ethtool/features.c:263`）；调用方没有告诉它「改了哪一项」，也没有碰 `dev->features`（固定流程第 1、2 步，R1）。
- `netdev_get_wanted_features`（`include/linux/netdevice.h:5366` 的 `dev->hw_features`）把「用户改不了的那部分，沿用现状」和「用户想要的」合成一个目标，所以期望里不必为不可改的特性存任何东西。
- 驱动只写 `cp_set_features`：拿到目标值 `features`，按位写寄存器 `cpw16_f(CpCmd, cp->cpcmd)`，返回 0 或错误码（扩展点「设成这样」）。驱动不决定什么时候被调，也不保存「做到哪了」。
- 这个驱动自己也先比了一次：`(dev->features ^ features) & NETIF_F_RXCSUM` 没有变化就直接 `return 0`（`drivers/net/ethernet/realtek/8139cp.c:1466`）。这是驱动的防御，不是构形要求；规则是函数本身重复调用无害（R3）。
- 驱动通过 `.ndo_set_features = cp_set_features`（`drivers/net/ethernet/realtek/8139cp.c:1877`）挂进去，类似其它 `ndo_` 回调的登记方式。

## 3. 检查：写错了谁来拦
<!-- src: net/core/dev.c:11010-11011 -->
```c
ASSERT_RTNL();
netdev_ops_assert_locked(dev);
```
读法：
- R6（同一个对象的同步串行执行）有机器检查：`ASSERT_RTNL()` 在没持有 rtnl 锁时告警，`netdev_ops_assert_locked(dev)`（`net/core/dev.c:11010-11011`）检查设备自己的锁。也就是说，两个人同时对同一台设备做同步，会被锁挡住，或在调试时告警。
- R1（改期望只改期望）、R2（所有触发进同一个函数）、R3（无差不做事）：只靠约定。内核没有任何东西阻止别处直接写 `dev->features`；树里能看到的是大家按约定都走 `netdev_update_features`（`net/core/dev.c:11106` 的 `netdev_update_features`）。
- R4（失败不改现状）、R5（失败不改期望）：只靠约定，靠的就是第 1 节里那个提前 `return`。写错的人，比如在 `ndo_set_features` 失败之后仍然改了 `dev->features`，没有编译或运行期检查能发现。
- R7（不保存进度）：只靠约定。这个函数里就没有进度字段，所以不会写错；一旦有人想加，卡里的规则是改用 S33 或 S34。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：期望单独存，改期望只改期望 | `net/ethtool/features.c:261` 的 `dev->wanted_features`，随后 `:263` 的 `__netdev_update_features` |
| 固定流程第 2 步：所有触发进同一个函数 | `net/core/dev.c:11106` 的 `netdev_update_features`；注册设备时 `net/core/dev.c:11451` 的 `__netdev_update_features` |
| 固定流程第 3 步：读期望、算差、只做差 | `net/core/dev.c:11013` 的 `netdev_get_wanted_features`；`:11031` 的 `ndo_set_features` |
| 固定流程第 4 步：没有差就不做 | `net/core/dev.c:11025` 的 `dev->features == features` |
| 固定流程第 5 步：失败期望不丢，下次再比 | `net/core/dev.c:11037` 的 `netdev_err`，随后 `return -1` |
| 固定流程第 6 步：不存进度 | 整个 `__netdev_update_features`（`net/core/dev.c:11003`）里没有进度变量 |
| 扩展点：读期望 | `ndo_fix_features`（`net/core/dev.c:11015`）和 `netdev_fix_features`（`net/core/dev.c:11019`） |
| 扩展点：读现状 | `dev->features`（`net/core/dev.c:11025`），一份只在做成功后更新的镜像 |
| 扩展点：设成这样 | `drivers/net/ethernet/realtek/8139cp.c:1461` 的 `cp_set_features` |
| R4 现状只在成功后更新 | `net/core/dev.c:11092` 的 `dev->features = features`，在失败的 `return -1` 之后 |
| R6 同一对象串行 | `net/core/dev.c:11010` 的 `ASSERT_RTNL`，有检查 |
| R1、R2、R3、R5、R7 | 只靠约定 |

## 5. 再看一处
这一处选蓝牙的扫描模式。期望不是存下来的，而是每次由标志现算；现状是两个位，由控制器的应答去改。
<!-- src: net/bluetooth/hci_sync.c:3492-3503 -->
```c
if (hci_dev_test_flag(hdev, HCI_CONNECTABLE) ||
    disconnected_accept_list_entries(hdev))
	scan = SCAN_PAGE;
else
	scan = SCAN_DISABLED;

if (hci_dev_test_flag(hdev, HCI_DISCOVERABLE))
	scan |= SCAN_INQUIRY;

if (test_bit(HCI_PSCAN, &hdev->flags) == !!(scan & SCAN_PAGE) &&
    test_bit(HCI_ISCAN, &hdev->flags) == !!(scan & SCAN_INQUIRY))
	return 0;
```
<!-- src: net/bluetooth/hci_event.c:462-475 -->
```c
if (rp->status) {
	hdev->discov_timeout = 0;
	goto done;
}

if (param & SCAN_INQUIRY)
	set_bit(HCI_ISCAN, &hdev->flags);
else
	clear_bit(HCI_ISCAN, &hdev->flags);

if (param & SCAN_PAGE)
	set_bit(HCI_PSCAN, &hdev->flags);
else
	clear_bit(HCI_PSCAN, &hdev->flags);
```
第一块是 `hci_update_scan_sync` 的中段：先由 `HCI_CONNECTABLE`、`HCI_DISCOVERABLE` 这些标志算出 `scan`（期望），再和 `HCI_PSCAN`、`HCI_ISCAN` 两个位（现状）比，对得上就 `return 0`，一个命令都不发。第二块在 `net/bluetooth/hci_event.c:462` 的 `rp->status` 处：控制器应答出错就 `goto done`，两个位都不动；应答成功才用 `set_bit(HCI_PSCAN` 去改（`net/bluetooth/hci_event.c:473`）。

和网络设备相同的是：期望与现状各一份，无差不做事，失败不改现状，没有进度字段。不同的是期望的来源：网络设备把期望存在 `wanted_features` 里，蓝牙每次由别的标志算出来，没有单独存的一份。换句话说卡里第 1 步「期望单独保存」，在这里读作「期望单独可得」。两家都没有机器检查：蓝牙的 R4 同样只靠约定。
