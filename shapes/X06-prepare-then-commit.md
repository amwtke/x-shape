# X06 先验后提交：先在一边准备好、全部检查通过，再一次性生效

<!-- gen:head:begin -->
> **回答的问题**：一次改动涉及多处或多方，怎样保证要么全部生效，要么像没发生过？
> **变体**：[S11 校验后原子提交](S11-validate-then-commit.md)、[S10 三段式协商](S10-three-phase-negotiation.md)
> **对应的设计模式**：生成器、原型（部分）
> **也叫**：两阶段提交（2PC）、TCC（Try-Confirm-Cancel，就是 S10）、工作单元（Unit of Work）、写时复制、蓝绿切换、dry run
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
把改动分成「准备」和「提交」两段。准备阶段可以失败、可以丢弃，不影响现有状态；所有检查都通过之后，提交阶段一次完成，而且不允许失败。

**生活里的例子**

- 写文章：草稿→审核→发布，没审过的草稿不会出现在读者面前。
- 几方签合同：各自先确认条款，再同时签字。
- 约饭：先问每个人行不行，都行才订位。

**业务里的例子**

- 批量配置变更：全部校验通过才生效。
- 转账：各方先冻结，再确认。
- 下单：预占库存和优惠券→支付→确认或释放。
- 价格表整体切换。

**业务文档里出现这些说法，就该想到它**：「要么全部成功要么全部失败」「预占」「冻结」「确认」「批量生效」「试算」「只校验不执行」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：DRM 原子提交、`prepare_creds` 与 `commit_creds`、cgroup 的 `can_attach`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [MySQL](compare/mysql.md) | `XA PREPARE`、`XA COMMIT`、`XA ROLLBACK` | 事务先进入 PREPARED 状态，再由外部协调者决定提交还是回滚。 | S10 |
| [Kafka](compare/kafka.md) | 事务状态 `PREPARE_COMMIT`、`COMPLETE_COMMIT` | 协调器先进入「准备提交」，再写各分区的提交标记，最后才算完成。 | S10 |
| [Python 生态](compare/python.md) | Django `transaction.atomic()` | 块里的修改，成功完成就提交，抛异常就回滚。 | S11 |
| [Redis](compare/redis.md) | `rdbSave()` 先写 `temp-<pid>.rdb` 再 `rename` | 新文件完整写好之后用 `rename` 一次换掉旧文件，不会留下半个文件。 | S11 |
| [Elasticsearch](compare/elasticsearch.md) | `POST _aliases` | 一次请求里的多个 add、remove 一起生效，还能同时删索引，用来原子切换别名。 | S11 |
| [Spark](compare/spark.md) | `FileCommitProtocol`：`setupTask`、`commitTask`、`abortTask`、`commitJob`、`abortJob` | 各任务先写临时位置并各自提交，作业级再统一提交，失败则整体放弃。 | S10 |

<details>
<summary>全部 23 处对照：Spring 2、Redis 3、Kafka 2、MySQL 4、Node.js 3、Python 4、Spark 3、Elasticsearch 2（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `@Transactional` | 部分对应：方法内的改动随事务一次提交；抛 `RuntimeException` 或 `Error` 整体回滚，受检异常默认不回滚。 | S11 |
| [Spring](compare/spring.md) | `JtaTransactionManager`、`XAResource` | 部分对应：Spring 把全局事务交给 JTA 协调者，由它对各 `XAResource` 先 `prepare()`，再 `commit()` 或 `rollback()`。 | S10 |
| [Redis](compare/redis.md) | `MULTI` 入队出错加 `EXECABORT` | 部分对应：入队阶段出错会标记事务，`EXEC` 回 `-EXECABORT` 并整体丢弃，一条也不执行。 | S11 |
| [Redis](compare/redis.md) | `rdbSave()` 先写 `temp-<pid>.rdb` 再 `rename` | 新文件完整写好之后用 `rename` 一次换掉旧文件，不会留下半个文件。 | S11 |
| [Redis](compare/redis.md) | `CONFIG SET` 一次带多个参数（7.0 起） | 先逐个设值，再逐个应用；任何一步失败就把所有参数恢复成旧值，回错误。 | S11 |
| [Kafka](compare/kafka.md) | 事务状态 `PREPARE_COMMIT`、`COMPLETE_COMMIT` | 协调器先进入「准备提交」，再写各分区的提交标记，最后才算完成。 | S10 |
| [Kafka](compare/kafka.md) | `validateOnly`：`CreateTopicsOptions`、`AlterConfigsOptions` | 部分对应：请求带上该选项就只做全部校验、不生效；对应的请求字段是 ValidateOnly。 | S11 |
| [MySQL](compare/mysql.md) | `ha_commit_trans` 的两阶段提交 | 多个引擎都改了数据且都支持 prepare 时，先各自 prepare，再统一提交；否则各引擎独立提交。 | S10 |
| [MySQL](compare/mysql.md) | `XA PREPARE`、`XA COMMIT`、`XA ROLLBACK` | 事务先进入 PREPARED 状态，再由外部协调者决定提交还是回滚。 | S10 |
| [MySQL](compare/mysql.md) | `prepare_inplace_alter_table()` 等三个 handler 方法 | 在线 DDL 分准备、`inplace_alter_table()`、`commit_inplace_alter_table()` 三段，最后一段的 commit 参数为假时撤销。 | S10 |
| [MySQL](compare/mysql.md) | `ALTER TABLE ... ALGORITHM=COPY` | 部分对应：手册只在主键重建处写明，数据先拷进临时表，建好后改名换掉原表。 | S11 |
| [Node.js 生态](compare/nodejs.md) | React 的 render 阶段与 commit 阶段 | 部分对应：render 只做纯计算，算出的差异要到 commit 阶段才去改 DOM。 | S11 |
| [Node.js 生态](compare/nodejs.md) | npm 的 `write-file-atomic` | 先写临时文件，写完再用 `rename` 换成目标文件。 | S11 |
| [Node.js 生态](compare/nodejs.md) | Sequelize `sequelize.transaction(async t => …)` | 回调正常返回就提交，抛出错误就整体回滚。 | S11 |
| [Python 生态](compare/python.md) | Django `ModelForm.save()` 与 DRF `Serializer.is_valid()` | 校验没过就不能落库：ModelForm 数据不合法时 `save()` 抛 `ValueError`，DRF 要先 `is_valid()` 再 `save()`。 | S11 |
| [Python 生态](compare/python.md) | Django `transaction.atomic()` | 块里的修改，成功完成就提交，抛异常就回滚。 | S11 |
| [Python 生态](compare/python.md) | SQLAlchemy `Session` | 部分对应：改动先记在会话里，查询前或提交前统一 flush，`commit()` 时一次提交。 | S11 |
| [Python 生态](compare/python.md) | 标准库 `os.replace()` | 新内容先写好临时文件，再用 `os.replace()` 一次换掉旧文件，成功时重命名是原子操作。 | S11 |
| [Spark](compare/spark.md) | `FileCommitProtocol`：`setupTask`、`commitTask`、`abortTask`、`commitJob`、`abortJob` | 各任务先写临时位置并各自提交，作业级再统一提交，失败则整体放弃。 | S10 |
| [Spark](compare/spark.md) | `DataWriter.commit()`、`BatchWrite.commit(messages)` | 每个分区的写入先各自提交并交回一条消息，driver 收齐后统一提交，也可统一 abort。 | S10 |
| [Spark](compare/spark.md) | Structured Streaming 的 `offsetLog` 与 `commitLog` | 每批先把要处理的 offset 写进 offsetLog，处理完再写 commitLog，重启时按两者之差接着做。 | S11 |
| [Elasticsearch](compare/elasticsearch.md) | 集群状态发布：publish 再 commit（`PublicationTransportHandler`） | master 先发新状态，节点只应答不应用，多数应答后才算 committed，再广播让各节点应用。 | S10 |
| [Elasticsearch](compare/elasticsearch.md) | `POST _aliases` | 一次请求里的多个 add、remove 一起生效，还能同时删索引，用来原子切换别名。 | S11 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 开始一次变更时，框架先复制出一份草稿（S10 则是为这次协商登记一个协商号）。业务代码只能改草稿，线上的状态在提交之前一个字节都不会动。
- 准备阶段的流程是固定的：先改，再整体校验，校验没过就丢弃草稿，不留痕迹。业务代码不能跳过校验，也不能自己决定「差不多可以了」。
- 「只预览不提交」由框架提供，预览和真正提交跑的是同一组校验规则。提交时框架还会再校验一遍，不采信之前的预览结果。
- 提交时框架先比对基线版本，版本已经变了就返回「过期」，不覆盖别人的改动；版本没变才一步切换。读的人要么看到全部旧值，要么看到全部新值。
- 通知、审计、缓存失效只在切换完成之后才触发，提交点之后框架不允许再失败。
- （S10）几个参与方的调用顺序由框架定死：先逐个预占，第一个拒绝的就停下，再对排在它前面已经答应的各方逐个取消；全部答应则逐个确认。

### 你写什么

- 一份状态类型，带一个复制自己的方法和一个版本号字段，例如价格簿 `PriceBook`，几十行。
- 每条业务校验规则写成一个只读的函数，一条规则一个，名字落在枚举上，例如毛利下限、活动冲突、价格区间。函数里只检查，不写库、不发消息。
- 一个可选的「生效之后」回调，写发通知、刷缓存的逻辑。
- 业务代码在草稿上改值，这是调用方的代码，不进定义。
- （S10）每个参与方各写三个函数：预占（可以拒绝）、确认（不得失败）、释放（必须能重复调用而结果不变）。各自放在库存、优惠券、额度各自的服务里，一方大约三个方法。
- （S10）预占做到一半就拒绝时，拒绝的这一方要自己清掉做了一半的预占，因为框架不会对它调释放。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 校验规则里偷偷写库或发消息 | 只能靠评审 | 内核里也只靠约定，规则文档要求校验阶段不产生外部可见的效果，没有机器检查 |
| 预览和提交各配了一套规则 | 启动时校验 | 预览和提交都走同一个函数，见 `drivers/gpu/drm/drm_atomic_uapi.c:1714` 的 `drm_atomic_check_only` 和 `drivers/gpu/drm/drm_atomic.c:1769` 的同名调用 |
| 提交时没带基线版本，或状态上没有版本号 | 运行时检查 | `net/netfilter/nfnetlink.c:411` 检查 `valid_genid`，没填就整批拒绝 |
| 校验完成之后又往这次变更里加东西 | 运行时检查 | `drivers/gpu/drm/drm_atomic.c:372` 用 `drm_WARN_ON` 检查 `state->checked` |
| 提交点之后还抛出业务错误 | 只能靠评审 | 内核里也只靠约定，`net/netfilter/nf_tables_api.c:10868` 只有一条注释 `Cannot fail after this point` |
| （S10）确认或释放函数带了返回值，想报错 | 编译器 | `kernel/cgroup/cgroup.c:2753` 的 `ss->attach` 签名是 `void`，写不出失败分支 |
| （S10）某个参与方只写了预占，没写释放 | 启动时校验 | 内核里也只靠约定，几个控制器恰好同时填了 `.can_attach` 和 `.cancel_attach` |

表里前三种「谁来拦」（编译器、启动时校验、运行时检查）的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**参与方是一个还是多个？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S11-validate-then-commit.svg" alt="S11 校验后原子提交" width="120"> | **S11 校验后原子提交** | 只有一方：改的是自己掌握的一份状态。 | 新状态先在一份副本上完整准备好，所有检查通过后一次性替换生效；任何一项不过就丢掉副本，原状态一点没动。 | [规格卡](S11-validate-then-commit.md) · [源码走读](examples/S11-validate-then-commit.md) |
| <img src="figures/S10-three-phase-negotiation.svg" alt="S10 三段式协商" width="120"> | **S10 三段式协商** | 有多方：每一方都可能说不行，必须全都同意才能做。 | 一件事牵涉多个参与方：先逐个问「行不行」，全都行才逐个「做」；有一个不行，就对已经答应的逐个「取消」。 | [规格卡](S10-three-phase-negotiation.md) · [源码走读](examples/S10-three-phase-negotiation.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个形在内核里到处都是。S11 一类有 7 个互不相干的子系统各有一份实现，其中图形显示（DRM）是最完整的一份；S10 一类有 3 个子系统有完整的预占、确认、取消三段，参与方都不多。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S11 | 显卡显示配置的原子更新 | `drivers/gpu/drm/drm_atomic.c:1769` 的 `drm_atomic_check_only` 在每次提交前整体校验，提交前再校验一遍 | 每个显示对象提供 `atomic_duplicate_state`、`atomic_check` 等回调 |
| S11 | 进程凭证（uid、权限）的修改 | `kernel/cred.c:415` 的 `rcu_assign_pointer` 把新凭证一步换上去，提交函数最后 `return 0` 永不失败 | 调用方先 `prepare_creds` 拿副本，改字段，再 `commit_creds` |
| S11 | 防火墙规则（nf_tables）的批量更新 | `net/netfilter/nf_tables_api.c:10827` 的 `nf_tables_validate` 先整体校验，`net/netfilter/nf_tables_api.c:10868` 的注释 `Cannot fail` 之后不再失败 | 各类消息的处理函数把改动记进这一批，由框架统一提交或放弃 |
| S11 | 块设备参数的修改 | `block/blk-settings.c:565` 的 `blk_validate_limits` 在提交里校验，失败就放锁返回 | 驱动在拿到的快照上改字段，不用自己校验 |
| S10 | 把进程迁到另一个资源组 | `kernel/cgroup/cgroup.c:2704` 先对每个控制器问 `can_attach`，`:2764` 遇到拒绝者（`kernel/cgroup/cgroup.c:2764` 的 `failed_ssid`）就停止取消 | 每个控制器（进程数、CPU、内存等）写 `can_attach`、`attach`、`cancel_attach` |
| S10 | 通知链的可回滚调用 | `kernel/notifier.c:122` 对已经通过的接收者用 `val_down` 重放一遍 | 接收者在同一个回调里按事件值区分是「做」还是「撤」 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 生成器 Builder | 部分 | 先一点点搭好，最后一步 build 才得到可用的对象。 |  |
| 原型 Prototype | 部分 | S11 常见的做法是复制一份现有状态，改副本，再换上去。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链与撤销：X06 在确认之前不真做，所以不需要撤销；X05 是做了再撤。预留做不到的地方（比如已经发出去的短信）只能用 X05。
- 和 X07 的乐观重试（S13）：X06 保证不出现半成品，S13 处理和别人撞车。两者常连用：校验→提交时发现版本变了→重试。
<!-- gen:confuse:end -->

## 最小示意

场景：批量改价。运营一次提交几百个商品的新价格，系统先在一份草稿上应用全部修改，逐项校验毛利下限、活动冲突、价格区间，全部通过后一次生效；任何一项不过就整批作废，线上价格不变。主要演示 S11。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum PriceRule { MARGIN_ABOVE_FLOOR, NO_PROMO_CONFLICT, PRICE_IN_RANGE }

ChangeSetDef<PriceBook> batchPrice = ChangeSetDef.<PriceBook>builder("batch-price")
    .copier(PriceBook::copy)                                    // 复制出草稿
    .rule(PriceRule.MARGIN_ABOVE_FLOOR, (book, report) -> checkMargin(book, report))
    .rule(PriceRule.NO_PROMO_CONFLICT,  (book, report) -> checkPromo(book, report))
    .rule(PriceRule.PRICE_IN_RANGE,     (book, report) -> checkRange(book, report))
    .onCommitted(ctx -> events.publish(new PricesChanged(ctx.diff())))  // 生效之后才调
    .build();   // 无 copier、无规则、规则名重复、状态没有版本号，这里抛 DefinitionException

ChangeSet<PriceBook> cs = engine.begin(batchPrice, priceStore); // 记下基线版本，拿到草稿
newPrices.forEach((sku, price) -> cs.draft().set(sku, price));  // 只改草稿
Preview p = cs.preview();      // 只校验，不提交，用同一组规则
CommitResult r = cs.commit();  // 再校验、比对版本、一步切换
// r.status()：COMMITTED / REJECTED(违规清单) / STALE(基线已变，需基于新版本重来)

// 改动牵涉库存、优惠券、额度等多方时，改用 S10：
// NegotiationDef.builder("place-order").participant(Party.INVENTORY, tryReserve, confirm, release)...
```

- **框架规定死的**：复制草稿、整体校验、提交时再校验一遍、比对基线版本、一步切换、切换之后才调 `onCommitted`。校验没过就整批丢弃，线上价格不变。预览和提交用的是同一组规则。S10 的做法是先各自预占，都成功才确认，否则对已经预占的各方逐个取消。
- **业务自由填的**：`PriceBook` 的复制方法、每条价格规则的判断逻辑、生效之后的通知内容，以及草稿上改哪些商品、改成多少。
- **build() 会拒绝的**：没有复制函数或一条规则都没有；同一个 `PriceRule` 登记了两次；价格簿类型上没有版本号字段；给预览和提交分别配了不同的规则。规则函数只拿到只读视图，这一条由参数类型保证，不用等到 `build()`。

对应上面「写错了谁来拦」里前三种的行：规则重复、没有版本号、预览与提交规则不一致，都在 `build()` 时抛出。
