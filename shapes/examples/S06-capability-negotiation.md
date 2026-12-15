# S06 能力协商与回退：源码走读

> 规格卡：[S06 能力协商与回退](../S06-capability-negotiation.md)｜源码：Linux 7.0｜实例：网络设备特性（`__netdev_update_features`）与 veth
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

各方声明自己支持什么，框架求交集定出这次用哪些功能；对方不支持的，由框架用通用办法兜底，或者明确降级。

- **生活里**：两个人谈事前先对一下都会哪种语言，没有共同语言就请翻译。
- **业务里**：渠道不支持部分退款就转人工；老版本 App 不支持新玩法就展示旧页面；数据库不支持某种语法就改写 SQL。
- **属于**：[X04 对接](../X04-integration.md)，各家不一样，先抹平再处理。同一个构形下的其它变体：[S07 中立中间表示](../S07-neutral-ir.md)、[S29 可扩展接口契约](../S29-extensible-contract.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是网络设备特性协商。引擎是 `net/core/dev.c` 里的 `__netdev_update_features`，它每次重算设备的生效特性集合；实现者是虚拟网卡 `drivers/net/veth.c`，它声明能力并提供一个修正回调。读完能看到：「想要集合、实现者修正、引擎修正、应用」这条固定顺序，实现者只填的几行，以及注册时和调用时哪些写错会被拦下。

## 1. 框架这边：固定的流程
<!-- src: net/core/dev.c:11013-11032 -->
```c
features = netdev_get_wanted_features(dev);

if (dev->netdev_ops->ndo_fix_features)
	features = dev->netdev_ops->ndo_fix_features(dev, features);

/* driver might be less strict about feature dependencies */
features = netdev_fix_features(dev, features);

/* some features can't be enabled if they're off on an upper device */
netdev_for_each_upper_dev_rcu(dev, upper, iter)
	features = netdev_sync_upper_features(dev, upper, features);

if (dev->features == features)
	goto sync_lower;

netdev_dbg(dev, "Features changed: %pNF -> %pNF\n",
	&dev->features, &features);

if (dev->netdev_ops->ndo_set_features)
	err = dev->netdev_ops->ndo_set_features(dev, features);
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
<!-- src: net/core/dev.c:11106-11110 -->
```c
void netdev_update_features(struct net_device *dev)
{
	if (__netdev_update_features(dev))
		netdev_features_change(dev);
}
```
读法：
- `netdev_get_wanted_features(dev)` 取出使用者想要的集合，是整条链的起点；之后每一步只会收窄这个集合。
- `ndo_fix_features` 是实现者的修正扩展点，先判空再调，不提供就原样放行；`netdev_fix_features` 是引擎自己的依赖规则，在实现者之后再修正一次。
- `dev->features == features` 时直接跳过应用扩展点，所以 `ndo_set_features` 只在生效集合变化时被调用。
- `err < 0` 的分支不写 `dev->features`，只记日志并 `return -1`，注释说明宁可多发一次通知（对应 R9，应用失败不提交）。
- `netdev_update_features` 在返回值非 0 时调 `netdev_features_change`，这是变化通知（R5）。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/net/veth.c:1497-1512 -->
```c
static netdev_features_t veth_fix_features(struct net_device *dev,
					   netdev_features_t features)
{
	struct veth_priv *priv = netdev_priv(dev);
	struct net_device *peer;

	peer = rtnl_dereference(priv->peer);
	if (peer) {
		struct veth_priv *peer_priv = netdev_priv(peer);

		if (peer_priv->_xdp_prog)
			features &= ~NETIF_F_GSO_SOFTWARE;
	}

	return features;
}
```
<!-- src: drivers/net/veth.c:1712-1713 -->
```c
	.ndo_fix_features	= veth_fix_features,
	.ndo_set_features	= veth_set_features,
```
<!-- src: drivers/net/veth.c:1758-1759 -->
```c
dev->hw_features = VETH_FEATURES;
dev->hw_enc_features = VETH_FEATURES;
```
读法：
- `dev->hw_features = VETH_FEATURES` 是能力声明，写在设备初始化里，是数据而不是判断（卡的扩展点「能力声明」，R1）。
- `.ndo_fix_features = veth_fix_features` 是登记修正扩展点的一行；`veth_fix_features` 只读当前状态（对端有没有挂 `_xdp_prog`），命中就清掉 `NETIF_F_GSO_SOFTWARE`，其余原样返回。
- 这个函数不改 `priv` 里的任何字段，可被反复调用，符合 R7 的无状态要求，但 R7 只靠约定。
- `.ndo_set_features = veth_set_features` 是应用扩展点，引擎只在生效集合变化时才调它。

## 3. 检查：写错了谁来拦
<!-- src: net/core/dev.c:11010-11011 -->
```c
ASSERT_RTNL();
netdev_ops_assert_locked(dev);
```
<!-- src: net/ethtool/features.c:261-262 -->
```c
dev->wanted_features &= ~dev->hw_features;
dev->wanted_features |= ethnl_bitmap_to_features(req_wanted) & dev->hw_features;
```
<!-- src: net/ethtool/common.c:922-925 -->
```c
int ethtool_check_ops(const struct ethtool_ops *ops)
{
	if (WARN_ON(ops->set_coalesce && !ops->supported_coalesce_params))
		return -EINVAL;
```
<!-- src: net/ethtool/common.c:934-938 -->
```c
	/* NOTE: sufficiently insane drivers may swap ethtool_ops at runtime,
	 * the fact that ops are checked at registration time does not
	 * mean the ops attached to a netdev later on are sane.
	 */
	return 0;
```
读法：
- `ASSERT_RTNL()` 和 `netdev_ops_assert_locked(dev)` 挡的是没持锁就重算特性的调用，对应 R2 里的锁断言；「实现者不得直接改生效集合」这一条本身只靠约定。
- `net/ethtool/features.c:261-262` 里使用者的请求先与 `dev->hw_features` 相与：请求超出声明范围的位被静默掩掉，不报错（R4 末句）。
- `ethtool_check_ops` 用 `WARN_ON` 加 `-EINVAL` 在注册时拒绝「声明了 `set_coalesce` 却没有 `supported_coalesce_params`」的实现者，对应 R6 的注册期检查；调用点是 `net/core/dev.c:11343` 的 `ethtool_check_ops`。
- 末尾 `NOTE` 注释自己说明：注册之后才替换 `ethtool_ops` 的驱动，这里查不到。
- 能力位是否真的能做到（声明了就必须能做），这一条源码里没有自测，只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：想要集合 | `net/core/dev.c:11013` 的 `netdev_get_wanted_features` |
| 固定流程：实现者修正，再引擎修正 | `net/core/dev.c:11015-11019` 的 `ndo_fix_features`、`netdev_fix_features` |
| 固定流程：变化才应用 | `net/core/dev.c:11025` 的 `dev->features == features` |
| 固定流程：应用失败不提交 | `net/core/dev.c:11036-11043` 的 `err < 0` 分支 |
| 固定流程：变化通知 | `net/core/dev.c:11108-11109` 的 `netdev_features_change` |
| 扩展点：能力声明 | `drivers/net/veth.c:1758` 的 `hw_features` |
| 扩展点：修正扩展点、应用扩展点 | `drivers/net/veth.c:1712-1713` 的 `.ndo_fix_features`、`.ndo_set_features` |
| R2 持锁 | `net/core/dev.c:11010-11011` 的 `ASSERT_RTNL` |
| R4 超出声明范围的位被掩掉 | `net/ethtool/features.c:261-262` |
| R6 声明与实现一致 | `net/ethtool/common.c:924` 的 `WARN_ON` |
