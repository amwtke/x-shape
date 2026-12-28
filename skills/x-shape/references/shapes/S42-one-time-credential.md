<!-- 由 tools/build_skill.py 从 shapes/S42-one-time-credential.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S42-one-time-credential.md -->

# S42 一次性凭据（One-Time Credential）

> **一句话**：发出去的凭据（验证码、重置链接、授权码，或者对方请求里带的编号）只认一次：回来时先验真、核对是发给谁办什么事的，再用一步「没用过才标成已用」把它认领下来，认领成功才办事；第二次来按事先定好的办法处置，过期的不认。
> **属于**：[X08 状态机](X08-state-machine.md)｜**填补的空白**：—（P02 管业务自己画的状态图；这里的图只有「没用过、用过」一条不能回头的路，要紧的是并发下只有一次能成、第二次来怎么处置）｜**证据**：内核 4 家（网络里的 IPsec、WireGuard、mac80211 算一家，sunrpc 的 RPCSEC_GSS，密钥环的请求授权，DRM 的认证号；同在网络里的 MACsec 只拒比窗口更旧的编号，窗口内重复的不查，只算半个）。「先验真再记」「判断和标记在同一把锁里」各家一致；但多数是「对方带来的编号，见过就拒」，「自己发出去、回来取走」只有密钥环和 DRM 两家，「第二次来连带作废已发出的东西」内核里没有。置信度 中；来历以 Spring Security 为主
> **来源笔记**：2026-12-25 对照 Spring Security 7.2.1 时归出（`archs/spring-security/x8/` 下的四页例子），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「验证码 5 分钟内有效，只能用一次」。
- 写「重置密码的链接点过一次就失效」「登录链接只能打开一次」。
- 写「授权码只能换一次令牌；同一个码来第二次，要把第一次换出去的令牌也作废」。
- 写「刷新令牌每用一次换一个新的，旧的再出现说明被盗，整串作废」。
- 写「第三方回调带签名、时间戳和随机串，同一个请求不能被重放」（对方从不原样重发的；没收到成功就自动重推的，见 [S54 幂等受理](S54-idempotent-receipt.md)）。
- 写「取件码、核销码、邀请码，用过即作废」。

**不适用的情况，以及容易混淆的构形**

- 同一个请求重发，第二次要回第一次的结果（重发只办一次、两次都算成功）：那是幂等受理，不归本卡，见 [S54 幂等受理](S54-idempotent-receipt.md)。内核里 NFSv4.1 的会话槽位是这种：同一个序号再来，`check_slot_seqid` 返回 `nfserr_replay_cache`（`fs/nfsd/nfs4state.c:3852`），服务端把缓存的应答再发一遍。本卡的第二次是拒绝。
- 用户连点、刷新重交：第二次报「页面已失效请刷新」就够，用本卡；第二次要看到第一次建的那张单，用 S54。
- 状态不止两个，走法由业务定（审批、订单）：用 **P02 状态机**。
- 凭据在有效期内可以反复用（会话、访问令牌、接口密钥）：不是一次性的。有效期和续期看 **S37 心跳与租约**，每次用之前再验一遍看 **S40 用时校验**。
- 限的是次数而不是一次（一个优惠码可以用 100 次）：那是额度，用 **S26 层级配额记账**。
- 两个工作线程抢同一个任务：手法相同（带旧值条件的一步更新），但没有「发给谁、谁带回来」这层关系，用 **S13 乐观重试环**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 发出：生成凭据，记下它发给谁、办什么事、什么时候过期。凭据是对方自带的编号时（防重放），这一步换成事先约定编号规则和接受窗口。
2. 回来时先验真：值对不对（查得到，或者签名、解密通过），是不是发给这个人办这件事的，过没过期。不过就拒绝，记录不动。声明了连带作废的有一处例外：真假和绑定都对、记录上已经用过的，过了期再来也走第 5 步，不能当普通过期挡掉。
3. 认领：一步完成「没用过 → 已用」。判断和标记之间不能让别的请求插进来，并发来的只有一个成功。
4. 认领成功才办事。办事只有这一个入口。
5. 第二次来：不办事，记一笔（计数或审计）。声明了连带作废的，把第一次发出的东西一起作废。
6. 过期与清理：过期的不认，判断放在使用那一刻；用过的记录留到这张凭据不可能再被接受为止（声明了连带作废的还要更久，见下面「几个数之间要算得拢」），之后才清。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 绑定项 | 凭据发给谁、办哪件事 | 是 | 无缺省；不许「谁拿来都行」 | 第 1 步写入，第 2 步核对 |
| 有效期或窗口 | 多久之后不再认；对方自带编号的，是窗口多大 | 是 | 无缺省 | 第 1、2、6 步 |
| 验真 | 怎么判断带来的东西是真的（验签、解密） | 对方自带编号的必填 | 自己发出的凭据由引擎查记录代做 | 第 2 步，认领之前；不能有副作用 |
| 办的事 | 认领成功后做什么 | 是 | 无缺省 | 第 4 步，一张凭据只会调一次 |
| 第二次来的处置 | 只拒绝，还是连带作废已发出的东西；选连带作废的，要给出发出的东西最长活多久（能续期、轮换的，给整串的总寿命） | 否 | 只拒绝并计数 | 第 5 步 |
| 办事失败的处置 | 凭据作废，还是还给对方再用一次 | 否 | 作废，不归还 | 第 4 步失败时 |
| 时间戳允许偏差、节点时钟差 | 对方的时间戳能偏多少；我方各节点（含清理方）的钟最多差多少 | 对方带时间戳的必填 | 无缺省 | 第 2、6 步 |
| 短码的错次和发送限额 | 一张码最多错几次；同一主体一天最多发几次；每天猜中概率最高容忍多少 | 凭据是短码的必填 | 无缺省 | 第 1、2 步 |

### 设计旋钮

- **记哪一边**：记下发出去的，用掉一个划一个（DRM 的 `magic_map`，`include/drm/drm_auth.h:64`；密钥环每次请求新建一把授权钥匙，`request_key_auth_new`，`security/keys/request_key.c:237`）；或者记下见过的，再见就拒（IPsec 的位图，`xfrm_replay_check_bmp`，`net/xfrm/xfrm_replay.c:213`；WireGuard 的 `counter_validate`，`drivers/net/wireguard/receive.c:295`）。自己发的凭据用前一种；对方自带编号的只能用后一种，而且要定窗口多大（可以是零：只认比上一个大的），窗口以外直接拒。
- **窗口多大**：RPCSEC_GSS 写死 `GSS_SEQ_WIN` 是 128（`net/sunrpc/auth_gss/svcauth_gss.c:357`）；WireGuard 的 `COUNTER_WINDOW_SIZE` 由位图总长算出（`drivers/net/wireguard/messages.h:37`）；IPsec 每条安全关联自己配 `replay_window`（`net/xfrm/xfrm_replay.c:231`）；mac80211 不留窗口：包序号比上一个小就算重放，相等的也算（除非带了 `RX_FLAG_ALLOW_SAME_PN`），计 `replays++`（`net/mac80211/wpa.c:558-564`）；硬件已经查过包序号的（`RX_FLAG_PN_VALIDATED`，`net/mac80211/wpa.c:551`）整段跳过。
- **第二次来怎么处置**：内核各家都只是拒绝并计数（见 R4）。连带作废第一次发出的东西是业务侧新增的选项，见 R9。
- **拒绝时告不告诉对方**：RPCSEC_GSS 对重复的请求直接丢弃，返回 `SVC_DROP`（`net/sunrpc/auth_gss/svcauth_gss.c:747`）；DRM 回 `-EINVAL`（`drivers/gpu/drm/drm_auth.c:128`）。业务侧对外只给一种说法，见 R10。
- **办事失败后凭据怎么办**：密钥环在整个构造过程结束时不管成败都收回授权，`complete_request_key`（`security/keys/request_key.c:59`）上面的注释写明无条件撤销；过程中某一次 `instantiate` 失败并不作废授权（成功了才 `key_invalidate`，`security/keys/key.c:446-467`），辅助程序退出前还能再试。缺省照「结束时一律收回」做；要归还的必须能确定什么都没发出去。
- **寿命上限**：除了窗口，凭据所属的整把密钥也有上限。WireGuard 的密钥超过 `REJECT_AFTER_TIME`（180 秒，`drivers/net/wireguard/messages.h:46`）或者序号走到 `REJECT_AFTER_MESSAGES` 就整把作废（`drivers/net/wireguard/receive.c:252-256`）。这个时间是在使用那一刻比的（`wg_birthdate_has_expired`，`drivers/net/wireguard/receive.c:253`）。

### 落地时要定的事
这张卡的内核证据都在内存里、在同一台机器上：一把锁就能保证「只有一个成功」，记录不落盘，进程也不会半路消失。业务系统落地时要逐项定下面几件事。每一条都有检查器穷举给出的反例，见 [formal/X08-state-machine.md](https://github.com/amwtke/x-shape/blob/master/formal/X08-state-machine.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 认领之后、办事之前进程死了：凭据已经用掉，事没办成。要定是让对方重新申请一张，还是把认领和办事放进同一个事务 | 落地时要定 |
| 多个实例各记各的，同一张凭据在两台机器上各成功一次：记录必须共用一份 | 落地时要定 |
| 记「见过的」那种记法，用过的记录被清掉之后同一个编号又能用。保留期不短于有效期还不够：过期前验过真、过期后才来认领的请求会钻过去，所以认领那一步要自己再判一次过期（对方带时间戳的还要算上节点时钟差，见下面）。记「发出的」那种没有这个问题，查不到记录就不认 | 落地时要定 |

**几个数之间要算得拢**。记录留多久、短码能猜几回、接受窗口开多大，都不能只看单个数。

- **连带作废的，记录要活得比发出去的东西久**：`清理时刻 ≥ max（凭据过期时刻，第一次发出的东西全部失效的时刻）`，办事还没收尾的记录不清。授权码有效 5 分钟、记录也留 5 分钟，换出的刷新令牌活 30 天：偷码的人先换走，原主人第二天拿同一个码来，记录已经清了，只能拒绝，偷到的令牌还能用 29 天。光留记录不够：第二天这个码早过期了，所以先看「用过没有」，再看过没过期（第 2 步）。轮换的令牌按整串算，所以整串要有总寿命。只拒绝的处置留到凭据过期就够。
- **对方带时间戳的**：记 δ 为允许偏差、ε 为节点时钟差。`|现在 − 时间戳| < δ` 才接受；记录保留到 `时间戳 + δ + ε` 这个时刻；存储只能配「存多久」的，`存活时长 ≥ 2δ + ε`；插入成功后再判一次过期。δ 是 5 分钟、记录从收到起只存 5 分钟：发送方的钟快 4 分 59 秒，请求收下 5 分 1 秒后原样重放，时间戳只差 2 秒，又过了。记录只留到 `时间戳 + δ`：某节点的钟慢 2 秒，清理过后 1 秒到的重放，它仍当作没过期。
- **短码**：`错次上限 × 每天发送上限 ÷ 10^位数 ≤ 可接受的每天猜中概率`（按一个主体算；前提是重发时旧码作废，同一时刻只有一张码能用）。6 位码错 5 次作废，单看没问题；发送不限次、每秒重发一次，一天能猜 432000 次，猜中概率约 35%。限成一天发 10 次，是 0.005%。发送次数单独记，核销、作废、重发都不清它。
- **编号窗口**：`窗口 > 一个请求在路上时最多被多少个后发的编号超过`。窗口 32、对方同时发 100 个、1 号最后到：这张没用过的编号被当成太旧拒掉。要把窗口告诉对方，落后太多的换新编号重签再发（RPCSEC_GSS 服务端回 `GSS_SEQ_WIN`，`net/sunrpc/auth_gss/svcauth_gss.c:1204`；客户端存进 `gc_win`，`net/sunrpc/auth_gss/auth_gss.c:204`，用 `gss_seq_is_newer` 查自己的序号落后没有，`net/sunrpc/auth_gss/auth_gss.c:2142`）。式子按「落后最大编号达到窗口数就拒」算；上面说的窗口为零（只认递增）另算，一个后发的都不许超过。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 判断「没用过」和标成「已用」在同一个临界区里一步做完，不许先查、后改分两步 | `drm_authmagic` 在 `master_mutex` 里先 `idr_find` 再 `idr_replace`（`drivers/gpu/drm/drm_auth.c:121-125`）；WireGuard 在 `counter->lock` 里（`drivers/net/wireguard/receive.c:300`）用 `test_and_set_bit`（`drivers/net/wireguard/receive.c:325`）；RPCSEC_GSS 在 `sd_lock` 里用 `__test_and_set_bit`（`net/sunrpc/auth_gss/svcauth_gss.c:675`）；密钥环在 `key_construction_mutex` 里判 `KEY_IS_UNINSTANTIATED`（`security/keys/key.c:441-444`）；IPsec 解密回来重新拿到 `x->lock`（`net/xfrm/xfrm_input.c:668`），在这段锁里先 `xfrm_replay_recheck`（`net/xfrm/xfrm_input.c:684`）再 `xfrm_replay_advance`（`net/xfrm/xfrm_input.c:689`） | 锁和原子位操作；WireGuard 有自测，同一个编号第二次必须失败（`drivers/net/wireguard/selftest/counter.c:35-36`） |
| R2 | 先验真，再标记：没通过验证的请求不能占掉编号 | IPsec 先调协议类型的 `input` 解密校验（`net/xfrm/xfrm_input.c:660`），通过了才 `xfrm_replay_advance`（`net/xfrm/xfrm_input.c:689`）；mac80211 验过完整性（`ieee80211_aes_ccm_decrypt`，`net/mac80211/wpa.c:573`）才把包序号记进 `rx_pn`（`net/mac80211/wpa.c:581`）；WireGuard 只对 `PACKET_STATE_CRYPTED` 的包（`drivers/net/wireguard/receive.c:458`）调 `counter_validate`；RPCSEC_GSS 先 `gss_verify_mic`（`net/sunrpc/auth_gss/svcauth_gss.c:734`）后 `gss_check_seq_num`（`net/sunrpc/auth_gss/svcauth_gss.c:746`） | 仅靠代码顺序 |
| R3 | 凭据发给谁、办哪件事，发出时定下，回来时核对；对不上就拒绝，记录不动 | 密钥环核对授权对应的目标钥匙，`rka->target_key->serial` 不等于请求的编号就返回 `-EPERM`（`security/keys/keyctl.c:1195-1202`）；DRM 的认证号只在调用者自己所属 master 的 `magic_map` 里查（`drivers/gpu/drm/drm_auth.c:122`）；防重放的窗口每条安全关联、每把密钥各一份（`x->replay_esn`，`net/xfrm/xfrm_replay.c:217`；`keypair->receiving_counter`，`drivers/net/wireguard/receive.c:461`） | 返回错误码 |
| R4 | 第二次来一律不办事，并留下记录 | IPsec 计 `x->stats.replay++`（`net/xfrm/xfrm_replay.c:251`）并写审计 `xfrm_audit_state_replay`（`net/xfrm/xfrm_replay.c:253`），调用处再计 `LINUX_MIB_XFRMINSTATESEQERROR`（`net/xfrm/xfrm_input.c:642`）；mac80211 计 `replays++` 后返回 `RX_DROP_U_REPLAY`（`net/mac80211/wpa.c:562-563`）；RPCSEC_GSS 打 `trace_rpcgss_svc_seqno_seen`（`net/sunrpc/auth_gss/svcauth_gss.c:690`）；DRM 返回 `-EINVAL`（`drivers/gpu/drm/drm_auth.c:128`） | 统计项和审计日志；DRM 只有返回码。防重放能整个关掉：IPsec 的 `replay_window` 配成 0 时直接放行（`net/xfrm/xfrm_replay.c:222-223`），那时这条没人管 |
| R5 | 过期的不认，判断放在使用那一刻；窗口以外的编号直接拒 | 按时间过期、在使用那一刻比的是 WireGuard（见上面「寿命上限」）。IPsec 分两种：用量上限（字节数、包数）在使用那一刻查，同一把锁里调 `xfrm_state_check_expire`（`net/xfrm/xfrm_input.c:646`），超了把状态标成 `XFRM_STATE_EXPIRED`（`net/xfrm/xfrm_state.c:2294`）；时间上限（`hard_add_expires_seconds`，`net/xfrm/xfrm_state.c:655`）由定时器到点把关联删掉（`__xfrm_state_delete`，`net/xfrm/xfrm_state.c:718`；删的时候状态改成 `XFRM_STATE_DEAD`，`net/xfrm/xfrm_state.c:817`），使用时只看状态是不是 `XFRM_STATE_VALID`（`net/xfrm/xfrm_input.c:627`）。窗口以外：IPsec 计 `x->stats.replay_window++`（`net/xfrm/xfrm_replay.c:232`）；RPCSEC_GSS 太旧的序号走 `toolow`（`net/sunrpc/auth_gss/svcauth_gss.c:672-673`）；MACsec 开了 `replay_protect` 时，比 `lowest_pn` 小的丢弃并计 `InPktsLate`（`drivers/net/macsec.c:749-753`） | 返回值和统计项。IPsec 的时间上限靠定时器，业务侧不要照这个做：第 2 节第 6 步要求使用那一刻自己比时间 |
| R6 | 用过的记录留到这张凭据不可能再被接受为止，选了连带作废的还要留到第一次发出的东西全部失效；这期间同一个值不能再发给别人 | DRM 核销时用 `idr_replace` 把位置换成空（`drivers/gpu/drm/drm_auth.c:125`），不删，号一直占着，到关闭文件才 `idr_remove`（`drivers/gpu/drm/drm_auth.c:345`）；位图窗口随最大序号前移，移出窗口的才清掉（`xfrm_replay_advance_bmp`，`net/xfrm/xfrm_replay.c:257`） | 仅约定。连带作废那半句是**迁移新增**，检查办法见第 7 节验收 |
| R7 | 办完或者办不成，凭据都要作废，不留「发出去没人收回」的 | 密钥环的 `complete_request_key`（`security/keys/request_key.c:59`）出错走 `key_negate_and_link`、成功走 `key_revoke`（`security/keys/request_key.c:66-69`）；钥匙建成时在同一把锁里 `key_invalidate` 授权（`security/keys/key.c:467`） | 调用处有 `WARN_ON`：返回错误时授权必须已经带上 `KEY_FLAG_INVALIDATED`（`security/keys/request_key.c:251-252`） |
| R8 | 存储里只放凭据的摘要（带服务端密钥的 HMAC），原值不落库、不进日志 | 内核里没有对应物：上面几家的记录都只在内存里 | **迁移新增**。业务侧检查办法：在表和日志里搜原值，搜不到 |
| R9 | 第二次来要连带作废的（授权码、刷新令牌），作废用的编号在办事之前定好；第二次在第一次还没办完时就到了的，记在同一条记录上，第一次办完时一步判断是记成功还是作废；作废失败要记下来重试 | 内核里没有对应物：各家对第二次都只是拒绝 | **迁移新增**。检查办法：顺序提交两次，第一次拿到的东西随后不能用；让第二次卡在第一次办事的中途到达，第一次发出的东西最后也是失效的；让作废接口抛错，补做任务会接着做 |
| R10 | 对外的拒绝只有一种说法，不区分「不存在、过期、用过」 | 内核里各种原因分开计数（R4、R5），但那是给管理员看的统计，不是给对方的应答；RPCSEC_GSS 对重复的请求直接丢弃 | **迁移新增**。检查办法：几种失败的响应逐字节相同 |
| R11 | 多个实例共用一份记录，认领用存储自己的原子操作（带旧值条件的更新看影响行数，或者唯一键插入） | 内核里没有对应物：都是单机、一把锁 | **迁移新增**。检查办法：同一张凭据同时打到两台机器，只成功一次 |
| R12 | 短码要限错误次数，也要限发送次数；发送次数和凭据分开记、多实例共用，两个上限和位数一起算（第 2 节） | 内核里没有对应物 | **迁移新增**。检查办法：反复错满再重发，发送次数超过上限就被挡；并发提交错码，比对次数不超过上限 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S42-one-time-credential.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S42-one-time-credential.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| IPsec（xfrm） | `xfrm_input`（`net/xfrm/xfrm_input.c:466`） | 协议类型的 `input`（`include/net/xfrm.h:457`），负责解密和验真，例如 ESP 的 `esp_input`（`net/ipv4/esp4.c:841`） | `grep -rE "struct xfrm_type [a-z0-9_]+ =" --include='*.c' net` 得 10 个实例，分在 9 个文件 | `xfrm_replay_check`（`net/xfrm/xfrm_replay.c:510`）、`xfrm_replay_advance`（`net/xfrm/xfrm_replay.c:156`） |
| WireGuard | `counter_validate`（`drivers/net/wireguard/receive.c:295`） | 没有，只有一种协议 | 一处 | 窗口状态 `struct noise_replay_counter`（`drivers/net/wireguard/noise.h:18`） |
| MACsec（只算半个） | `macsec_post_decrypt`（`drivers/net/macsec.c:735`） | 没有 | 一处 | 只拒比窗口下沿 `lowest_pn` 更旧的包号，而且要开了 `replay_protect`（`drivers/net/macsec.c:749-750`），缺省不开（`drivers/net/macsec.c:4081`）；窗口内重复的包号不查，照样计 `InPktsOK`（`drivers/net/macsec.c:798-799`）。窗口配成 0 时才等于见过就拒。通过校验的包才推进 `next_pn_halves`（`drivers/net/macsec.c:793-805`） |
| mac80211 | 各加密套件的收包函数，写法相同 | 没有公共入口，每种套件各写一遍 | `grep -c "replays++" net/mac80211/wpa.c` 得 4 处 | `net/mac80211/wpa.c:562` |
| sunrpc（RPCSEC_GSS） | `gss_check_seq_num`（`net/sunrpc/auth_gss/svcauth_gss.c:655`） | GSS 机制的验签，经 `gss_verify_mic` 调用 | 一处 | `net/sunrpc/auth_gss/svcauth_gss.c:734-747` |
| 密钥环的请求授权 | `request_key_auth_new` 发出（`security/keys/request_key.c:237`），`__key_instantiate_and_link` 核销（`security/keys/key.c:427`） | 钥匙类型的 `request_key`（`security/keys/request_key.c:244-245`）和 `instantiate`（`security/keys/key.c:446`） | 没数 | 核销前核对 `rka->target_key`（`security/keys/keyctl.c:1200-1202`） |
| DRM 的认证号 | `drm_getmagic`（`drivers/gpu/drm/drm_auth.c:94`）与 `drm_authmagic`（`drivers/gpu/drm/drm_auth.c:113`） | 没有，整个流程都在核心里 | 一处 | 两个 ioctl 在 `drivers/gpu/drm/drm_ioctl.c:635` 和 `drivers/gpu/drm/drm_ioctl.c:646` 登记 |

**怎么数独立子系统**：IPsec、WireGuard、mac80211（和只算半个的 MACsec）都属于网络，按本仓库「同一代码库只算一家」的口径合成一家；加上 sunrpc、密钥环、DRM，共 4 家。sunrpc 的代码也放在 `net/` 下，把它并进网络就是 3 家。两种数法都够 3 家。

**两种记法在内核里并不均衡**：7 处里有 5 处在收包路径上，认的是对方带来的编号，没有「发出」这一步；其中 MACsec 只拒比窗口更旧的，真正「见过就拒」的是 4 处。「自己发出去、回来取走」的只有密钥环和 DRM。业务里最常见的恰好是后一种（验证码、重置链接、授权码）。

**这张卡的来历以 Spring Security 为主**：对照 Spring Security 7.2.1 时归到这一类的有 8 条（3 条贴合、5 条部分：部分的那几条都是先查后删或取、比、换分开，不是一步认领），写成四页例子：[一次性登录令牌](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/x8/S42-one-time-token.md)、[认领、办事、再来就撤销](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/x8/S42-claim-and-replay-revoke.md)、[每用一次换一个新值](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/x8/S42-rotate-and-detect-theft.md)、[见过的编号登记簿](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/x8/S42-seen-once-registry.md)。R8 到 R11 都是从这四页来的。

### 最小真实示例

`drm_authmagic`（`drivers/gpu/drm/drm_auth.c:113`）：显示服务器拿客户端报上来的认证号来核销。整个「只认一次」就是这几行。

```c
int drm_authmagic(struct drm_device *dev, void *data,
		  struct drm_file *file_priv)
{
	struct drm_auth *auth = data;
	struct drm_file *file;

	drm_dbg_core(dev, "%u\n", auth->magic);

	guard(mutex)(&dev->master_mutex);
	file = idr_find(&file_priv->master->magic_map, auth->magic);
	if (file) {
		file->authenticated = 1;
		idr_replace(&file_priv->master->magic_map, NULL, auth->magic);
	}

	return file ? 0 : -EINVAL;
}
```

由构形决定的：查（`idr_find`）和划掉（`idr_replace` 成空）在同一把锁里；查不到和已经用过是同一个结果 `-EINVAL`；只在调用者自己的 master 名下查。这里办的事只有一行（`authenticated = 1`），所以和认领写在了一起。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「验证码、重置链接、授权码、核销码」 | 一种凭据一份定义：怎么生成、绑给谁、有效期、第二次来的处置 |
| 「只能用一次」 | 认领：一条带「未用」条件的更新，看影响行数是不是 1；或者内存里一次原子的读改写 |
| 「5 分钟内有效」 | 有效期，使用那一刻用注入的时钟判断；等于过期时刻也算过期 |
| 「发给谁就只能谁用」 | 绑定项：账号和用途从记录里取，不信请求参数 |
| 「再来第二次，把第一次换出去的令牌也作废」 | 第二次来的处置选「连带作废」；作废用的编号在办事前定好 |
| 「回调不能被重放」（对方从不原样重发的） | 对方自带编号：先验签，再用唯一键插入「对方 + 编号」，保留到时间戳加允许偏差、再加节点时钟差之后 |
| Spring Security 的一次性登录令牌、OAuth 授权码、记住我的轮换令牌、SAML 断言的防重放 | 业界里的同一种做法 |

### 落地草图

示意，不是定稿 API。

```java
OneTimeCredentials<ResetRequest> resets = OneTimeCredentials.<ResetRequest>builder("重置密码")
    .generate(() -> secureRandomBytes(32))               // 值怎么来
    .bind(r -> Binding.of(r.userId(), "reset-password"))  // 发给谁、办哪件事
    .ttl(Duration.ofMinutes(15))                          // 有效期，必填
    .store(jdbcStore)                                     // 只存 HMAC；认领是一条带条件的更新
    .onReplay(Replay.REJECT)                              // 或 REVOKE_ISSUED：连带作废，另要给发出物最长寿命
    .onActFailure(ActFailure.BURN)                        // 办事失败不归还
    .clock(clock)
    .build();                                             // 缺绑定、缺有效期、存储不支持原子认领，在此抛异常

String value = resets.issue(new ResetRequest(userId));    // 第 1 步
boolean ok = resets.redeem(value, Binding.of(userId, "reset-password"),
        cred -> accounts.changePassword(cred.subject(), newPassword));   // 第 2 到 5 步；false 表示不认
```

### 定义构建期应检查的规则

- 必须声明绑定项和有效期；缺一个就抛异常（R3、R5）。
- 存储必须提供原子认领的操作；只提供「先查再改」两个方法的存储不接受（R1、R11）。
- 记录的保留期不短于有效期，并且认领那一步的条件里带着「未过期」（R5、R6）。选了「连带作废」的，必须声明发出物最长寿命，清理时刻由框架按第 2 节的 `max` 算。
- 对方带时间戳的，必须给 δ 和 ε，保留到哪一刻由框架算；手填的存活时长小于 `2δ + ε` 就抛异常（R6）。
- 凭据是短码的要显式声明（框架从生成函数里看不出来）；声明了的，位数、错次上限、每天发送上限、可接受概率缺一个，或第 2 节那个不等式不成立，就抛异常（R12）。
- 第二次来的处置选了「连带作废」的，必须同时提供作废的办法和补做任务（R9）。
- 办的事只能经 `redeem` 的回调传入，没有「先验一下是否有效」的单独接口（R1、R7）。

### 典型场景

- 短信验证码：6 位短码猜得中，所以除了只认一次，还要限错误次数，先占掉一次机会再比对；同一个手机号重新发送时旧码作废。重发会给一批新的猜测机会，所以发送次数也要限（R12）。错误次数是另一份计数，凭据本身「没用过」的状态在验不过时仍然不动，和第 2 节第 2 步不矛盾。
- 授权码换令牌：先认领再签发；认领期间来的第二个请求记在同一条记录上，签发完成时一步判断是记成功还是撤销。
- 对方从不原样重发的第三方支付回调（渠道没收到成功就自动重推的，用 [S54 幂等受理](S54-idempotent-receipt.md)，回成功）：验签，时间戳在允许偏差内，再把「渠道 + 通知编号」用唯一键插入；插入失败就是重放。偏差边界和记录留多久见第 2 节「几个数之间要算得拢」。

## 6. 与其它构形的关系

- **P02 状态机（同一个构形下的另一个变体）**：P02 的图由业务声明，框架检查走法合不合法。S42 的图是固定的，业务不用画；框架管的是认领这一步的原子性、验真和第二次来的处置。一个对象既有业务状态又带一次性凭据时（待支付订单加支付回调，且对方从不原样重发），两者一起用：回调先过 S42，再触发 P02 的状态转移。对方没收到成功就自动重推的回调不过 S42：带旧状态条件就挡得住的（只把「待支付」改成「已支付」），P02 就够，挡下的重推照样回成功；回调里还要记账、发货这类没有旧状态可比的，用 [S54 幂等受理](S54-idempotent-receipt.md)。
- **S13 乐观重试环**：认领用的就是「带旧值条件的一步更新」。差别在失败之后：S13 重读再试，S42 直接拒绝，绝不重试。
- **S11 校验后原子提交**：S42 的第 2 步验真不能有副作用，第 3 步认领才改状态，和 S11 的「先全部检查、再一次生效」同一个思路，但 S42 只有一项状态。
- **S37 心跳与租约**：都有有效期。S37 的凭据在有效期内可以反复用、可以续；S42 用一次就没了，也不能续。
- **S40 用时校验**：S40 是每次用之前验一遍缓存里的东西还新不新，可以用很多次；S42 验完就划掉。
- **S22 钩子点与裁决栈**：验真这个扩展点可以挂多个检查者，那一段按 S22 写；认领不能交给检查者，只能由框架做。
- **S33 意图日志与重放**：认领和办事不在一个事务里时，「认领了但事没办成」要靠 S33 的办法补做，或者按上面「落地时要定的事」第一条处理。

## 7. 给 coding agent 的约束

**选型判据**：有一样东西发给了对方（或者对方的请求带着编号），它回来的时候只许生效一次；并发来两个，只有一个能成。只要第二次的正确结果是「拒绝」而不是「回上次的结果」，就用它。

**硬规则**

1. 认领是一步原子操作：一条带「未用」条件的更新看影响行数，唯一键插入，或者一次原子的读改写。禁止「先查是否有效，再标记已用」分两步写。
2. 先验真和核对绑定，再认领；验不过的请求不改任何记录。
3. 账号和用途从凭据的记录里取，不从请求参数里取。
4. 过期在使用那一刻用注入的时钟判断，不依赖清理任务；现在等于过期时刻也算过期。认领那一步的条件里也要带上「未过期」，不能只在验真时看一眼。
5. 办的事只在认领成功之后调用，只有一个入口；办事失败缺省不归还凭据。
6. 用过的记录保留期不短于凭据的有效期；声明了连带作废的，还要留到第一次发出的东西全部失效，办事没收尾的不清；对方带时间戳的，保留到时间戳加允许偏差、再加节点时钟差之后。
7. 存储里只放带密钥的摘要，原值不落库、不进日志、不进异常消息；比较用定长比较。
8. 第二次来不办事并记一笔；声明了连带作废的，作废用的编号在办事之前定好，第一次还没办完时到的第二次也要作数，用过的凭据过了期再来也算第二次，作废失败要重试。
9. 对外的拒绝只有一种说法；存储出故障才抛异常，按拒绝处理。
10. 多个实例共用一份记录。
11. 短码限错误次数，也限发送次数；发送次数单独记，核销、作废、重发都不清它。

**验收办法**

- 两个线程同时提交同一张凭据，断言只有一个成功，办的事只执行一次。
- 拿别人的凭据、别的用途的凭据来提交，断言被拒，并且原主人随后还能正常用。
- 把时钟拨到过期时刻，关掉清理任务，断言被拒。
- 用过之后再提交，断言被拒、计数加一；声明了连带作废的，断言第一次拿到的东西随后不能用。
- 让办的事抛异常，断言凭据已经作废（或者按声明归还了）。
- 在表和日志里搜凭据原值，断言搜不到。
- 让存储抛错，断言业务没有执行。
- 有效期 5 分钟、发出的令牌 30 天、声明连带作废：用过后把时钟拨到第二天，跑清理，再提交同一个码，断言那个令牌被作废。
- δ 取 5 分钟、ε 取 2 秒：收下一个时间戳超前 4 分 59 秒的请求，过 5 分 1 秒原样重放，断言被拒；另起一次：时钟拨到时间戳加 δ 再加 1 秒，跑清理，从慢 2 秒的节点重放，仍被拒。
- 短码错 5 次作废、每天发 10 次：每张都错满再重发，第 11 次发送被拒；同一张码并发提交 100 个错码，比对不超过 5 次。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **内核证据的真实状态（如实写）**：
  - 「判断和标记一步完成」「先验真再标记」这两条各家都有，写法也接近，是这张卡里证据最硬的部分。
  - 六步流程没有一家全有。收包路径上的五处没有第 1 步（编号是对方的）；DRM 没有有效期，认证号一直留到关闭文件；密钥环除了有效期以外最全（授权钥匙建立时不设有效期，`key_alloc`，`security/keys/request_key_auth.c:216`，靠构造结束时收回），而且它的「凭据」是内核发给自己拉起的辅助程序的，不是发给不可信的对方。
  - 「过期在使用那一刻判」证据偏弱：按时间这样做的只有 WireGuard；IPsec 的时间上限靠定时器改状态，使用时只看状态（见 R5）。MACsec 只拒比窗口更旧的，窗口内重复的不拦，不能当「见过就拒」的证据。
  - 「第二次来连带作废」「只存摘要」「对外一种说法」「多实例共用」四条内核里没有，全部标了迁移新增，依据是 Spring Security 的四页例子。
  - 结论：内核能证明的是认领这一步该怎么写，以及先验真后标记的顺序；整套「发出、绑定、核销、处置」的做法主要来自 Spring Security。置信度 中。
- **没有读的**：mac80211 只读了 CCMP 一处，另外三处 `replays++` 没有逐个读；IPsec 只读了位图模式（`xfrm_replay_check_bmp`），旧模式和扩展序号模式没读；NFSv4.0 的 `SETCLIENTID_CONFIRM`、TCP 的 SYN cookie、TLS 的会话票据都可能相关，没读。
- **规模数字**：第 4 节的两个计数是写卡当天在 Linux 7.0 上跑出来的，命令写在表里。密钥环有多少种钥匙类型实现了 `request_key`，没数。
- **和幂等的界线**：第 1 节把「第二次回上次的结果」划了出去。两者前半段相同（记下见过的编号），只是第二次的处置不同；将来如果幂等单独成卡，这条界线要两边对着改。
- **形式检查查出并已回写的两处（2026-12-25）**：一是保留期等于有效期时仍会用两次（过期前验过真、过期后认领，记录已被清理），所以认领那一步要再判过期，见第 2 节「落地时要定的事」第三条；二是只作废「已经发出的」会漏掉第一次还没办完的情况，见 R9。反例在 [formal/X08-state-machine.md](https://github.com/amwtke/x-shape/blob/master/formal/X08-state-machine.md)。
- 业务侧 `OneTimeCredentials` 是示意，未编译。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`。写完后做了一遍独立的第二遍核对（换一个模型逐条回源，包括不带行号的句子）：查出 12 处，其中 2 处是错（把 MACsec 当成「见过就拒」；把 IPsec 的 `xfrm_state_check_expire` 当成按时间过期的判断），其余是说得比源码强，已全部回源确认并改正。同一天独立复核 X08 构形页时连带看出本卡一处要说清：第 2 节说验不过「记录不动」，第 5 节说短码要「先占掉一次机会」，已在第 5 节补上两者指的不是同一份记录。见 `shapes/README.md` 的增补记录。
- **2026-12-28 补了参数之间的约束**：原来只要求保留期不短于有效期，选了连带作废时不够（码 5 分钟、刷新令牌 30 天，记录清掉后再来认不出，令牌还能用 29 天）；短码只限错次不限发送（6 位码每秒重发，一天约 35% 猜中）；对方带时间戳的，构建期规则放过了「从收到起存一个偏差那么久」，也没算节点时钟差；编号窗口和对方的乱序程度没有关系式。第 2 节加「几个数之间要算得拢」四条，扩展点表补两行，R6 就地改、新增 R12，硬规则 6 就地改、新增 11，第 5 节构建期规则和验收一起改。连带作废的保留期、时间戳的两个式子、短码限额都是迁移新增；内核证据只有窗口告知对方这一处（RPCSEC_GSS）。认领后进程死掉、第二次已记上时怎么超时作废，扫描只是顺带看到，这次没改。独立核对（另一位重算了式子和反例）：查出 6 处，其中 2 处是错（用过又过期的码再来，会在第 2 步按过期挡掉、走不到连带作废；验收要求「错满后立刻重发被挡」，可卡上没有重发间隔，一天 10 次的限额挡不住第 2 次发送），已改。
- **2026-12-28 查重回写**：第 1 节回调那条、第 5 节支付回调场景、第 6 节 P02 那条写明只管对方从不原样重发的回调，自动重推的指到 S54；第 1 节加了连点、刷新重交和 S54 怎么分。规则编号未动。
