# 23 个设计模式与构形的对照

> 这一页回答一个问题：《设计模式》（GoF，1994 年）里的 23 个模式，和本目录的 17 个构形（X01 到 X17）有没有直接对应的。先看「结论」，再按模式所在的分类查表；表里每个内核例子都回到 Linux 7.0 源码核对过行号。

## 结论

23 个模式里，8 个有直接对应的构形：适配器、装饰器、责任链、命令、解释器、观察者、状态、策略。12 个只对应构形的一部分：抽象工厂、生成器、工厂方法、原型、桥接、组合、外观、代理、迭代器、中介者、访问者、模板方法（它是所有构形共同的底层做法）。3 个对应很弱：单例、享元、备忘录。反过来，17 个构形里 X07 重试与升级、X09 数据流图、X14 上下文契约、X16 期限与心跳在 23 个模式里完全找不到，X02、X05、X06、X10、X13、X15、X17 也只被个别模式沾到一小块。原因是模式讲一个进程里对象怎么摆放，这些构形讲的是时间、失败、并发和资源有限。

## 逐个对照

关系只用三个词：`直接` 是同一个东西，`部分` 是模式只是构形的一部分或构形是模式的一种用法，`弱` 是勉强能对上。装饰器、迭代器、访问者三行原先标的是「未立为构形」，2026-12-16 目录增补后分别对上了 X12 的 S41 和 S01 的遍历回调用法。

### 创建型（5 个）

| 模式 | 对应的构形 | 关系 | 内核里的例子 | 说明 |
|---|---|---|---|---|
| 抽象工厂 Abstract Factory | X01（S02） | 部分 | `net/socket.c:1605` 的 `pf->create`，由 `net/socket.c:1534` 的 `__sock_create` 按协议族在 `net/socket.c:229` 的 `net_families` 里查到后调用 | 每个协议族登记一个 `create`，框架按族号查表，造出这个族配套的套接字和操作表。差别：S02 的重点是按钥匙查表，不强调「一族配套产品」 |
| 生成器 Builder | X06（S11） | 部分 | `fs/fsopen.c:231` 的 `vfs_get_tree`，之前由 `include/linux/fs_context.h:90` 的 `struct fs_context` 收集 `fsconfig` 设进来的参数；`include/drm/drm_atomic.h:467` 的 `drm_atomic_state` | 参数一项项攒进一个对象，最后一步才真正建出来。差别：S11 多出「检查全过才生效、不过就丢弃」这半边，Builder 只管分步组装 |
| 工厂方法 Factory Method | X01（S01） | 部分 | `fs/inode.c:347` 的 `ops->alloc_inode`，所在函数是 `fs/inode.c:341` 的 `alloc_inode` | 框架的 `alloc_inode` 先问文件系统有没有自己的分配方法，没填才走默认分配。这正是 S01 接口表里「可以不实现，不实现时默认怎么办」 |
| 原型 Prototype | X06（S11） | 部分 | `kernel/cred.c:179` 的 `prepare_creds` 复制当前凭证，`kernel/cred.c:368` 的 `commit_creds` 把改好的副本换上去 | 复制一份、改副本、再替换，和 Prototype 的「克隆再改」是同一个动作。差别：S11 的重点在后面的原子替换，Prototype 只说克隆 |
| 单例 Singleton | X02（S17） | 弱 | `net/core/net_namespace.c:49` 的 `init_net`、`init/init_task.c:96` 的 `init_task`；反面是 `include/net/netns/generic.h:40` 的 `net_generic` | 内核确有全局唯一的初始实例，但 S17 的意义恰好相反：把「全局一份」改成「每个网络命名空间一份」，模块里不留全局变量 |

### 结构型（7 个）

| 模式 | 对应的构形 | 关系 | 内核里的例子 | 说明 |
|---|---|---|---|---|
| 适配器 Adapter | X04（S07） | 直接 | `fs/iomap/iter.c:110` 的 `ops->iomap_begin`，各文件系统把自己的块映射翻译成 `struct iomap`；`drivers/ata/libata-scsi.c:1850` 的 `ata_scsi_translate`，把 SCSI 命令翻译成 ATA 命令 | 外面各家格式不同，各写一个翻译器，核心只认同一种内部表示 |
| 桥接 Bridge | X01（S01 加 S02） | 部分 | `include/linux/fs.h:1926` 的 `struct file_operations`、`include/linux/netdevice.h:1426` 的 `struct net_device_ops` | 上层抽象（文件、网卡）和下层实现（各文件系统、各驱动）各自演化，中间只隔一张操作表。内核没有把它当作独立的做法，它是 S01 的副产品 |
| 组合 Composite | X13（S26） | 部分 | `include/linux/page_counter.h:43` 的 `parent`；`include/linux/kobject.h:67` 的 `parent`；`drivers/base/core.c:316` 的 `device_for_each_child` | 节点和整棵树按同一方式对待。差别：S26 只用这棵树做一件事，从自己一路记账到最上层，Composite 是通用的树结构 |
| 装饰器 Decorator | X12（S41） | 直接 | `include/linux/device-mapper.h:62` 的 `dm_map_fn`（字段 `map` 在 `:205`）；`drivers/md/dm-linear.c:89` 的 `linear_map` 是它的一个实现；`net/8021q/vlan_dev.c:126` 的 `dev_queue_xmit`，在 `vlan_dev.c` 里把包交给下层的 `real_dev` | 上层大多数操作原样转发给下层，只拦截需要的。如实说明：内核里能这样叠多层的有 6 家，但各家写法不统一，没有一家走完 S41 的全部六步，S41 的规矩主要是对照 Kubernetes 的做法归纳的，见规格卡第 8 节 |
| 外观 Facade | X11（S18 的同步外观） | 部分 | `drivers/usb/core/message.c:150` 的 `usb_control_msg`，内部在 `drivers/usb/core/message.c:110` 的 `usb_alloc_urb` 建请求，在 `drivers/usb/core/message.c:117` 的 `usb_start_wait_urb` 提交并等待 | 把「建请求、提交、等回调」包成一次同步调用。Facade 只说包一层，S18 的重点在被包住的那个请求对象和恰好一次的完成回调 |
| 享元 Flyweight | 无 | 弱 | `include/linux/cred.h:232` 的 `get_cred`，多个任务共享同一份 `struct cred`；`mm/util.c:99` 的 `kstrdup_const`，对只读段里的字符串直接返回原指针 | 只是共享不可变对象省内存，内核里没有 Flyweight 那样的享元工厂，也没有对应的构形 |
| 代理 Proxy | X10（S15）与 X17（S38） | 部分 | `fs/file.c:1208` 的 `fdget`，文件描述符是 `struct file` 的句柄；`fs/fuse/dev.c:663` 的 `__fuse_simple_request`，把 VFS 操作转给用户态进程 | 句柄这一类对应 X10 的「先尝试进入再使用」，只对上一半。把请求转给另一个进程的远程代理对应候选 C12，没有立为构形。挡在数据源前面、有就直接给的缓存代理对应 X17 的未命中填充（S38），例子是 `fs/dcache.c:2597` 的 `d_alloc_parallel`：目录项缓存里没有时放一个占位，同名的后来者等这一次查找的结果 |

### 行为型（11 个）

| 模式 | 对应的构形 | 关系 | 内核里的例子 | 说明 |
|---|---|---|---|---|
| 责任链 Chain of Responsibility | X01（S04）与 X12（S22） | 直接 | `fs/exec.c:1664` 的 `fmt->load_binary`，在 `fs/exec.c:1659` 的 `list_for_each_entry` 循环里挨个问各 `linux_binfmt`；`net/netfilter/core.c:623` 的 `nf_hook_entry_hookfn`，在 `net/netfilter/core.c:616` 的 `nf_hook_slow` 里逐个调用钩子 | 两种形态要分清。S04 是第一个认领的负责到底（返回值不是 `-ENOEXEC` 就停）；S22 是每个钩子都要过，只有 `NF_ACCEPT` 才走向下一个，任何一个否决就结束 |
| 命令 Command | X11（S18）与 X03（S24）；X15（S33）沾一部分 | 直接 | `drivers/usb/core/urb.c:367` 的 `usb_submit_urb` 提交 `struct urb`；`block/blk-core.c:916` 的 `submit_bio` 提交 `struct bio`；`include/linux/workqueue_types.h:16` 的 `struct work_struct` | 把一次请求包成对象，可以排队、延后、带着回调交给别人执行。S24 再加一层：每种操作在总表里占一行。X15 的意图日志（S33）用的是命令「可记录、可重做」的那一半：要做的事先写成一条记录，重启后按类型重放 |
| 解释器 Interpreter | X03（S23、S28） | 直接 | `net/netfilter/nf_tables_core.c:250` 的 `nft_do_chain`；`kernel/bpf/core.c:1775` 的 `___bpf_prog_run`；`fs/fs_parser.c:104` 的 `__fs_parse` | 规则、字节码、参数表都是数据，由一个通用引擎逐行解释。差别：内核里的「文法」是一张行表，不是 Interpreter 那种一个语法规则一个类 |
| 迭代器 Iterator | X01（S01 的遍历回调用法） | 部分 | `include/linux/seq_file.h:31` 的 `struct seq_operations`（`start`、`next`、`stop`、`show`）；`include/linux/list.h:781` 的 `list_for_each_entry`；`include/linux/uio.h:43` 的 `struct iov_iter` | 要分两种。使用者自己写循环的（`list_for_each_entry` 这类宏）是语言级的小工具，不算构形。循环写在框架里、使用者只交回调并用返回码表态的，是 S01 接口表的一种用法：`seq_operations` 的 `show` 返回 `include/linux/seq_file.h:38` 的 `SEQ_SKIP` 就是告诉框架「丢掉这一项，继续」 |
| 中介者 Mediator | X02（S14）与 X13（S25） | 部分 | `drivers/base/dd.c:887` 的 `driver_probe_device`，配合 `drivers/base/base.h:185` 的 `bus->match` 在总线上撮合设备和驱动；`kernel/power/qos.c:98` 的 `pm_qos_update_target` | 驱动核心居中，设备和驱动互相不认识。差别：S14 管的是谁先谁后、依赖没好就稍后重试，S25 管的是多方要求取最严，都只是 Mediator 的一个侧面 |
| 备忘录 Memento | X05（S09） | 弱 | `drivers/pci/pci.c:1739` 的 `pci_save_state` 与 `drivers/pci/pci.c:1828` 的 `pci_restore_state`；`include/linux/sched/mm.h:387` 的 `memalloc_nofs_save` | 都是先存一份、之后原样放回。差别：S09 存的是「归还动作」，按相反顺序执行；Memento 存的是对象的内部状态，目的是回到过去 |
| 观察者 Observer | X12（S20） | 直接 | `kernel/notifier.c:65` 的 `notifier_call_chain`；订阅入口是 `kernel/notifier.c:141` 的 `atomic_notifier_chain_register` | 宣布者不知道谁在听，想知道的自己登记，框架按登记次序逐个通知。Spring 的事件和 Spring Boot 的启动事件是同一个做法，见下文「业界软件里的例证」 |
| 状态 State | X08（P02） | 直接 | `net/ipv4/tcp.c:2997` 的 `tcp_set_state`；`drivers/usb/typec/tcpm/tcpm.c:196` 的 `enum tcpm_state`；`include/linux/cpuhotplug.h:57` 的 `enum cpuhp_state` | 对象在有限个状态间流转。如实说明：内核里多数状态机是一个枚举加 `switch` 或一张表，不是 GoF 那种每个状态一个类；P02 来自作者的 Java 仓库，不是内核（四种编码方式见 `shapes/existing-shapes-in-kernel.md` 第 2 章） |
| 策略 Strategy | X01（S01、S03） | 直接 | `include/net/tcp.h:1275` 的 `struct tcp_congestion_ops`，注册入口是 `net/ipv4/tcp_cong.c:93` 的 `tcp_register_congestion_control`；`block/elevator.h:97` 的 `struct elevator_type`；`include/linux/cpufreq.h:592` 的 `struct cpufreq_governor` | 同一个决策有多套算法，放在同一个接口后面。S03 比 Strategy 多出的规则见本页最后一节 |
| 模板方法 Template Method | 所有的构形；最像的是 X05（P01） | 部分 | `fs/read_write.c:554` 的 `vfs_read`：先做 `fs/read_write.c:547` 的 `rw_verify_area` 等统一检查，再调 `fs/read_write.c:572` 的 `file->f_op->read`（没填则走 `read_iter`），成功后 `fs/read_write.c:578` 的 `fsnotify_access` | 固定步骤在框架里，可变的一步留给实现者。每个构形都是这个做法的一种具体用法（S01 的接口表就是那些可变的步骤），X05 的顺序步骤链把它推到了极致：整条流程是框架的，每一步是业务的。因此没有给它单独立为构形。Spring 里叫得出名字的例子（容器的 `refresh()`、`JdbcTemplate`、事务管理器基类）见下文「业界软件里的例证」 |
| 访问者 Visitor | X01（S01 的遍历回调用法） | 部分 | `include/linux/pagewalk.h:70` 的 `struct mm_walk_ops`（`pmd_entry` 在 `include/linux/pagewalk.h:77`），由 `mm/pagewalk.c:598` 的 `walk_page_range` 驱动；`include/linux/fs.h:1857` 的 `actor` | 遍历由框架持有，每到一个节点调用使用者给的回调，回调用返回码告诉框架继续、跳过还是停。`mm` 之外也有，例如 `fs/dcache.c:1322` 的 `d_walk` 和 `net/ipv6/ip6_fib.c:2224` 的 `fib6_walk`。和 Visitor 的差别是不按节点的类型做两次分派。原候选 C14 已并入 S01 规格卡，作为一种用法 |

## 业界软件里的例证

上面三张表只举了内核里的例子。同一个模式在常用的业务软件里也有现成的例子，下表从各软件的对照页里挑出最典型的几处，每一行都对照官方文档或官方源码核对过，是同一批对照表里的行，这里按模式重新排了一遍。

其中两处是官方自己点了模式的名字。Spring 的 `AbstractApplicationContext` 的 Javadoc 写着「Uses the Template Method design pattern, requiring concrete subclasses to implement abstract methods」（[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java)）：容器刷新的十几步顺序写死在 `refresh()` 里，子类只填留出来的方法。`ApplicationListener` 的 Javadoc 写着「Based on the standard `java.util.EventListener` interface for the Observer design pattern」（[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/ApplicationListener.java)）：Spring 的事件机制，以及 Spring Boot 启动各阶段发出的事件，都建在它上面。

<!-- gen:industry:begin -->
| 模式 | 对应的构形 | 软件 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|---|
| 工厂方法 | [X01](../X01-plugin.md)（S02，部分） | [Elasticsearch](elasticsearch.md) | `RepositoryPlugin.getRepositories`、`RepositoriesModule` | 各插件登记仓库 type 对应的工厂，按 type 查表，同一 type 重复登记会被拒绝。 | [源码](https://github.com/elastic/elasticsearch/blob/main/server/src/main/java/org/elasticsearch/repositories/RepositoriesModule.java) |
| 适配器 | [X04](../X04-integration.md)（S07，直接） | [Spring](spring.md) | `DataAccessException`、`SQLErrorCodeSQLExceptionTranslator` | 各数据库各异的 SQL 错误码被翻译成同一套 `DataAccessException` 体系，业务只面对这一套。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-jdbc/src/main/java/org/springframework/jdbc/support/SQLErrorCodeSQLExceptionTranslator.java) |
| 适配器 | [X04](../X04-integration.md)（S07，直接） | [Kafka](kafka.md) | Connect 的 `Converter`、`Schema`、`SourceRecord` | 外部系统的数据先变成 Connect 的中立记录，Converter 再负责与字节互转。 | [源码](https://github.com/apache/kafka/blob/trunk/connect/api/src/main/java/org/apache/kafka/connect/storage/Converter.java) |
| 适配器 | [X04](../X04-integration.md)（S07，直接） | [Elasticsearch](elasticsearch.md) | `XContentType`（`JSON`、`SMILE`、`YAML`、`CBOR`） | 四种格式走同一套 XContent 解析和生成接口，上层不关心请求是哪种。 | [源码](https://github.com/elastic/elasticsearch/blob/main/libs/x-content/src/main/java/org/elasticsearch/xcontent/XContentType.java) |
| 桥接 | [X01](../X01-plugin.md)（S01，部分） | [MySQL](mysql.md) | `struct handlerton`、`class handler` | SQL 层只通过这两个接口访问表，每个存储引擎各自实现其中的虚方法。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.h) |
| 桥接 | [X01](../X01-plugin.md)（S01，部分） | [Redis](redis.md) | `ae_epoll.c`、`ae_kqueue.c`、`ae_evport.c`、`ae_select.c` | 四个文件各自实现同一组 `aeApi*` 函数，`ae.c` 按宏在编译期 `#include` 其中一个。 | [源码](https://github.com/redis/redis/blob/unstable/src/ae.c)、[源码](https://github.com/redis/redis/blob/unstable/src/ae_epoll.c) |
| 组合 | [X13](../X13-limits-and-backpressure.md)（S26，部分） | [Elasticsearch](elasticsearch.md) | `HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` | 子熔断器先查自己再查父级 `checkParentLimit`，父级超限就把子级刚记的退回并抛异常。 | [源码](https://github.com/elastic/elasticsearch/blob/main/server/src/main/java/org/elasticsearch/common/breaker/ChildMemoryCircuitBreaker.java) [文档](https://www.elastic.co/docs/reference/elasticsearch/configuration-reference/circuit-breaker-settings) |
| 装饰器 | [X12](../X12-hooks.md)（S41，直接） | [Spring](spring.md) | `DelegatingDataSource` | 这个类把所有调用原样转给目标 `DataSource`，子类只重写自己要拦的方法（例如 `getConnection()`）。 | [文档](https://docs.spring.io/spring-framework/docs/current/javadoc-api/org/springframework/jdbc/datasource/DelegatingDataSource.html) |
| 装饰器 | [X12](../X12-hooks.md)（S41，直接） | [Node.js](nodejs.md) | Koa 的 `await next()` | 每个中间件手里只有下一层，`next()` 之前的代码先跑、之后的代码在回来时跑，调不调 `next()` 由这一层自己定。 | [文档](https://github.com/koajs/koa/blob/master/docs/guide.md) |
| 装饰器 | [X12](../X12-hooks.md)（S41，直接） | [Python](python.md) | Django 中间件 | 每层拿到 `get_response`（里面的那一层），调它之前、之后都能做事，也可以不调就直接返回响应，里面的各层和视图都不会执行；官方文档把它比作洋葱。 | [文档](https://docs.djangoproject.com/en/5.2/topics/http/middleware/) |
| 外观 | [X11](../X11-async-and-deferred.md)（S18，部分） | [Elasticsearch](elasticsearch.md) | `PlainActionFuture`、`actionGet()` | 在异步监听器外面包一层，让调用方同步等结果。 | [源码](https://github.com/elastic/elasticsearch/blob/main/server/src/main/java/org/elasticsearch/action/support/PlainActionFuture.java) |
| 代理 | [X17](../X17-cache-and-invalidation.md)（S38，部分） | [Spring](spring.md) | `@Cacheable(sync = true)`、`Cache.get(key, valueLoader)` | 使用者只给键和加载函数；缓存里没有就由框架调加载函数；`@Cacheable(sync = true)` 让同一个键只有一个线程在算、其他线程等着。部分对应：`Cache.get` 的文档只写「尽量」保证加载函数只调一次，`sync` 是可选功能，要看所用缓存实现是否支持。 | [文档](https://docs.spring.io/spring-framework/reference/integration/cache/annotations.html)、[文档](https://docs.spring.io/spring-framework/docs/current/javadoc-api/org/springframework/cache/Cache.html) |
| 责任链 | [X01](../X01-plugin.md)（S04，直接） | [Spring](spring.md) | `ProviderManager`、`AuthenticationProvider.supports()` | 认证请求按顺序交给各 provider，支持该凭证类型的才试，第一个认证成功的定论。 | [源码](https://github.com/spring-projects/spring-security/blob/main/core/src/main/java/org/springframework/security/authentication/ProviderManager.java)、[源码](https://github.com/spring-projects/spring-security/blob/main/core/src/main/java/org/springframework/security/authentication/AuthenticationProvider.java) |
| 责任链 | [X01](../X01-plugin.md)（S04，直接） | [Python](python.md) | 标准库 `sys.meta_path` 与 `find_spec()` | import 按顺序问每个 finder，返回 spec 的负责加载，返回 None 就问下一个，问完仍无则抛 `ModuleNotFoundError`。 | [文档](https://docs.python.org/3/reference/import.html) |
| 责任链 | [X12](../X12-hooks.md)（S22，直接） | [Spring](spring.md) | `HandlerInterceptor.preHandle()` | `preHandle` 返回 false 就中止，后面的拦截器和处理器都不再执行。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-webmvc/src/main/java/org/springframework/web/servlet/HandlerExecutionChain.java)、[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-webmvc/src/main/java/org/springframework/web/servlet/HandlerInterceptor.java) |
| 责任链 | [X12](../X12-hooks.md)（S41，直接） | [Spring](spring.md) | `FilterChainProxy`、`SecurityFilterChain` | 按匹配的 `SecurityFilterChain` 里的过滤器列表依次执行，每个过滤器自己调下一个，不调就停在这里。 | [源码](https://github.com/spring-projects/spring-security/blob/main/web/src/main/java/org/springframework/security/web/FilterChainProxy.java)、[源码](https://github.com/spring-projects/spring-security/blob/main/web/src/main/java/org/springframework/security/web/SecurityFilterChain.java) |
| 责任链 | [X12](../X12-hooks.md)（S41，直接） | [Node.js](nodejs.md) | Express 中间件的 `next()` | 部分对应：每个中间件自己决定调不调 `next()`，但一般不在它返回后再做事；不结束响应也不调 `next()`，请求就卡在那里。 | [文档](https://expressjs.com/en/guide/using-middleware.html) |
| 命令 | [X03](../X03-table-driven.md)（S24，部分） | [Redis](redis.md) | 命令表：arity、flags、ACL 类别、`key_specs` | 每条命令的属性集中声明，`processCommand()` 统一检查之后才调用命令实现。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| 命令 | [X05](../X05-steps-and-undo.md)（S08，部分） | [Python](python.md) | Django 迁移的 `database_forwards()` 与 `database_backwards()` | 每个 operation 有做和撤销两个方法，回滚迁移时按相反顺序逐个调用撤销。 | [文档](https://docs.djangoproject.com/en/5.2/ref/migration-operations/) [源码](https://raw.githubusercontent.com/django/django/stable/5.2.x/django/db/migrations/migration.py) |
| 命令 | [X05](../X05-steps-and-undo.md)（S08，部分） | [Node.js](nodejs.md) | Knex 迁移文件的 `exports.up`、`exports.down` | 每个迁移一对做与撤销的函数，`migrate:rollback` 撤销最近一批。 | [文档](https://knexjs.org/guide/migrations.html) |
| 命令 | [X11](../X11-async-and-deferred.md)（S18，直接） | [Kafka](kafka.md) | `Producer.send(record, callback)` 返回 `Future<RecordMetadata>` | 记录是请求对象，完成时调回调，返回的 Future 供想同步等待的调用者使用。 | [源码](https://github.com/apache/kafka/blob/trunk/clients/src/main/java/org/apache/kafka/clients/producer/Producer.java) |
| 命令 | [X11](../X11-async-and-deferred.md)（S18，直接） | [Python](python.md) | Celery 的 `delay()` 与 `AsyncResult` | `delay()` 把任务消息发给 worker，调用方凭返回的 `AsyncResult` 去取结果。 | [文档](https://docs.celeryq.dev/en/stable/userguide/calling.html) [文档](https://docs.celeryq.dev/en/stable/userguide/tasks.html) |
| 命令 | [X15](../X15-recovery-and-reconcile.md)（S33，部分） | [Redis](redis.md) | `appendonly`、AOF | 开了 AOF，每条改数据的命令先追加进日志文件；重启时把日志重放一遍重建数据；日志太长时后台重写成最短的命令序列。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/) |
| 解释器 | [X03](../X03-table-driven.md)（S23，直接） | [Spring](spring.md) | `authorizeHttpRequests`、`RequestMatcherDelegatingAuthorizationManager` | 规则按声明顺序排成表，第一条匹配的交给对应的 `AuthorizationManager`，都不匹配就拒绝。 | [源码](https://github.com/spring-projects/spring-security/blob/main/web/src/main/java/org/springframework/security/web/access/intercept/RequestMatcherDelegatingAuthorizationManager.java)、[源码](https://github.com/spring-projects/spring-security/blob/main/config/src/main/java/org/springframework/security/config/annotation/web/configurers/AuthorizeHttpRequestsConfigurer.java) |
| 解释器 | [X03](../X03-table-driven.md)（S23，直接） | [Spark](spark.md) | `RuleExecutor.Batch(name, strategy, rules*)`、`FixedPoint`、`Once` | 优化规则分批列成表，引擎按每批的策略（只跑一次或反复到不动点）执行。 | [源码](https://github.com/apache/spark/blob/master/sql/catalyst/src/main/scala/org/apache/spark/sql/catalyst/rules/RuleExecutor.scala) |
| 解释器 | [X03](../X03-table-driven.md)（S23，直接） | [Redis](redis.md) | `ACL SETUSER alice on >pwd ~cache:* +@read` | 权限规则是数据，运行中可改，由 `ACLCheckAllPerm()` 统一求值。 | [文档](https://redis.io/docs/latest/commands/acl-setuser/)、[源码](https://github.com/redis/redis/blob/unstable/src/acl.c) |
| 观察者 | [X12](../X12-hooks.md)（S20，直接） | [Spring](spring.md) | `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` | 发布方只宣布事件，不知道谁在听；`ApplicationListener` 的 Javadoc 自称基于观察者模式，监听器可用 `@Order` 定次序。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/ApplicationListener.java)、[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/ApplicationEventPublisher.java)、[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/event/EventListener.java) |
| 观察者 | [X12](../X12-hooks.md)（S20，直接） | [Spring Boot](spring-boot.md) | `ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent` | 启动走到每个阶段都发事件，由 `EventPublishingRunListener` 把回调转成事件；谁关心谁监听。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc)、[源码](https://github.com/spring-projects/spring-boot/blob/main/core/spring-boot/src/main/java/org/springframework/boot/context/event/EventPublishingRunListener.java) |
| 观察者 | [X12](../X12-hooks.md)（S20，直接） | [Node.js](nodejs.md) | Node 核心 `EventEmitter`、`diagnostics_channel` | 发布方只管触发，订阅者各自登记，触发时按登记顺序同步调用。 | [文档](https://nodejs.org/api/events.html)、[文档](https://nodejs.org/api/diagnostics_channel.html) |
| 观察者 | [X12](../X12-hooks.md)（S20，直接） | [Python](python.md) | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | [文档](https://docs.djangoproject.com/en/5.2/topics/signals/) [文档](https://docs.djangoproject.com/en/5.2/ref/signals/) |
| 观察者 | [X17](../X17-cache-and-invalidation.md)（S39，部分） | [Redis](redis.md) | `CLIENT TRACKING` | 服务端记住每个连接读过哪些键；任何客户端写了被跟踪的键，服务端就给读过的客户端推一条失效消息，客户端只丢掉旧值，下次读再取。连接断了客户端把整个本地缓存清空。 | [文档](https://redis.io/docs/latest/develop/clients/client-side-caching/) |
| 状态 | [X08](../X08-state-machine.md)（P02，直接） | [Spring](spring.md) | Statemachine：`withExternal().source().target().event()` | 状态、事件、转移、条件、动作都声明成一张图交给框架执行。 | [源码](https://github.com/spring-projects/spring-statemachine/blob/main/spring-statemachine-core/src/main/java/org/springframework/statemachine/config/builders/StateMachineTransitionConfigurer.java)、[源码](https://github.com/spring-projects/spring-statemachine/blob/main/spring-statemachine-core/src/main/java/org/springframework/statemachine/config/configurers/TransitionConfigurer.java) |
| 状态 | [X08](../X08-state-machine.md)（P02，直接） | [Node.js](nodejs.md) | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | [文档](https://github.com/statelyai/xstate) |
| 状态 | [X08](../X08-state-machine.md)（P02，直接） | [Kafka](kafka.md) | `KafkaStreams.State` 的 `isValidTransition()` | 每个状态在枚举里写明能转到哪些状态，不合法的转移会被拒绝。 | [源码](https://github.com/apache/kafka/blob/trunk/streams/src/main/java/org/apache/kafka/streams/KafkaStreams.java) |
| 策略 | [X01](../X01-plugin.md)（S03，直接） | [Redis](redis.md) | `maxmemory-policy` | 淘汰策略都内置在 `evict.c`，同一时刻一种生效，可用 `CONFIG SET` 在运行中切换（unstable 共十种，含新增的 lrm）。 | [文档](https://redis.io/docs/latest/develop/reference/eviction/)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| 策略 | [X01](../X01-plugin.md)（S03，直接） | [Kafka](kafka.md) | `partition.assignment.strategy` 与 `ConsumerPartitionAssignor` | 范围、轮询、协作粘性等多种分配算法并存，由配置指定生效的那一种。 | [源码](https://github.com/apache/kafka/blob/trunk/clients/src/main/java/org/apache/kafka/clients/consumer/ConsumerConfig.java)、[源码](https://github.com/apache/kafka/blob/trunk/clients/src/main/java/org/apache/kafka/clients/consumer/ConsumerPartitionAssignor.java) |
| 模板方法 | [X01](../X01-plugin.md)（S01，部分） | [Spring](spring.md) | `AbstractPlatformTransactionManager` | 事务流程固定在基类，子类必填 `doBegin`、`doCommit` 等；`doSuspend` 选填，默认抛 `TransactionSuspensionNotSupportedException`。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java) |
| 模板方法 | [X01](../X01-plugin.md)（S01，部分） | [Spring Boot](spring-boot.md) | `AbstractHealthIndicator.doHealthCheck()` | 部分对应：基类定好 `health()` 流程并把异常记为 DOWN，子类只写一个必填的检查方法；4.0 起在 spring-boot-health 模块。 | [源码](https://github.com/spring-projects/spring-boot/blob/main/module/spring-boot-health/src/main/java/org/springframework/boot/health/contributor/AbstractHealthIndicator.java)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/health/AbstractHealthIndicator.java) |
| 模板方法 | [X01](../X01-plugin.md)（S01，部分） | [Node.js](nodejs.md) | Node 核心 `readable._read()`、`writable._write()`、`_final()`、`_destroy()` | 实现流只填这几个下划线方法，缓冲和背压由基类管。 | [文档](https://nodejs.org/api/stream.html) |
| 模板方法 | [X05](../X05-steps-and-undo.md)（P01，部分） | [Spring](spring.md) | `AbstractApplicationContext.refresh()` | 步骤顺序由框架写死，子类只覆盖 `onRefresh()` 等空方法；中途失败则销毁已建 bean 并取消刷新。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java) |
| 模板方法 | [X05](../X05-steps-and-undo.md)（P01，部分） | [Spring Boot](spring-boot.md) | `SpringApplication.run()` + `SpringApplicationRunListener` | 准备环境、建上下文、刷新、调 runners，顺序写死在 run 里，各阶段有 started、ready 等回调。 | [源码](https://github.com/spring-projects/spring-boot/blob/main/core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/SpringApplicationRunListener.java) |
| 模板方法 | [X05](../X05-steps-and-undo.md)（S09，部分） | [Spring](spring.md) | `JdbcTemplate`、`TransactionTemplate.execute()` | 部分对应：连接的归还、事务的提交或回滚都由模板包办，业务只写回调，成败都会收尾。 | [源码](https://github.com/spring-projects/spring-framework/blob/main/spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java)、[源码](https://github.com/spring-projects/spring-framework/blob/main/spring-tx/src/main/java/org/springframework/transaction/support/TransactionTemplate.java) |
| 模板方法 | [X05](../X05-steps-and-undo.md)（P01，部分） | [MySQL](mysql.md) | `Sql_cmd_dml::execute()`、`execute_inner()` | execute() 固定依次做 prepare、开表、查权限、锁表、execute_inner（先优化后执行），子类填 precheck、prepare_inner 等虚方法。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_select.cc)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_cmd_dml.h) |
<!-- gen:industry:end -->

这张表没有列到的模式，是各软件的对照页里还没有收到合适的行，不表示这些软件里没有用到。「对应的构形」一栏括号里是变体和关系，关系的四个词含义同上。

## 23 个模式里没有的构形

下面这些构形处理的是时间、失败、并发、资源有限这类问题，1994 年那本书不讨论。X07、X09、X14 在上面 23 行里一次都没出现；X02、X05、X06、X10、X13 只在个别行里被沾到一小块。

- X07 重试与升级：操作失败或撞车后，由框架决定再试几次、换更重的手段。别处叫重试与熔断（Release It! 里的 Retry、Circuit Breaker）。
- X09 数据流图：数据一批批流过节点连成的图，缓冲、并行、背压由框架管。别处叫管道与过滤器（Pipes and Filters，POSA 一书）。
- X14 上下文契约：把「什么场合能调我」写成声明，让工具检查。别处叫契约式设计（Design by Contract，Meyer）。
- X02 自注册与装配：部件就地声明、集中收集、按序拉起。别处叫依赖注入与插件，Mediator 和 Singleton 只沾到它的 S14 和 S17。
- X06 先验后提交：先在一边准备并检查，通过后一次生效。别处叫工作单元和两阶段提交，Builder 和 Prototype 只沾到它的准备那半边。
- X10 发布与下线：建好才露面，下线先摘牌、等用完、再拆。通用叫法是生命周期管理，Proxy 只沾到「先尝试进入」。
- X13 限额与流控：资源有限时的分账与背压。别处叫背压（Reactive Streams）和配额，Composite 的树只是 S26 记账用的结构。

## 模式和构形差在哪里

设计模式描述的是一个进程里几个对象怎么协作，关心的是结构。没有对应模式的那些构形，处理的是时间、失败、并发和资源有限，书里没有讨论。所以反过来看，23 个模式里有 7 个能直接对上构形，其余大多只对上一块。

一个模式只说结构长什么样；一个构形还多出两样东西：一组「只能这样写」的规则，和每条规则由谁检查（编译器、启动时的校验、运行期断言，还是只能靠评审）。以策略为例，Strategy 只说把算法放到接口后面。S03 可切换策略还规定了几件事：注册时必填回调要齐全，缺了就拒绝（`net/ipv4/tcp_cong.c:78` 的 `tcp_validate_congestion_control`）；名字重复在注册时被拒（`net/ipv4/tcp_cong.c:107` 的 `ret = -EEXIST`）；切换时旧策略先退出、新策略再初始化（`net/ipv4/tcp_cong.c:250` 的 `tcp_reinit_congestion_control`）；没有配置或策略取不到时退回不可卸载的默认值（`net/ipv4/tcp_cong.c:225` 的 `tcp_reno`）。这些规则出自 `shapes/S03-switchable-policy.md` 第 3 节，那里每条还写明了内核里由谁强制，多数只是注册函数的返回值，有的只靠约定。

所以两者不冲突。认识模式的人可以把模式名当作入口，在上面的表里找到对应的构形，再去读那张规格卡里多出来的规则和检查方式。

