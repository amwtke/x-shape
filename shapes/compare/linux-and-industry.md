# Linux 与业界：这些做法是从哪儿来的

> 常有人说「很多设计来自 Linux」。这一页逐条回答：哪些对应关系是真的，哪些确实直接出自 Linux，哪些其实有更早的出处，哪些是各自独立得出的。

## 先说结论

对应关系是真的。面向对象、状态机、责任链这三个例子，Linux 内核里都有，而且和 Java、Spring 里的同类做法结构相同。下文每个例子都带内核源码的路径和行号，可以自己去核对。

「来自」要分三种情况。第一种，业界软件直接调用内核提供的机制，比如 Redis 用 `epoll`，Kafka 用 `sendfile`，Docker 用 cgroup，这才是真正「出自 Linux」。第二种，Linux 和业界共用一个更早的祖先，比如 Unix 的设备开关表、SunOS 的 vnode、TCP 的状态图，这些都早于 Linux 1991 年的第一个版本。第三种，两边面对同一个问题，各自长成了同一个样子，查不到谁学了谁。

所以 Linux 是最好的「标本」：代码公开、规模大、历史长，同一个做法能在很多子系统里重复看到。但在多数情况下它不是做法的「源头」。同样重要的是，也有做法是 Linux 从外面学来的，下文有三个例子。

本页的外部事实都给了出处链接，查不到出处的候选已经删掉。构形的编号（X01 等）见 [shapes/README.md](../README.md)。

## 三个例子，内核里确实都有

### 1. 用 C 写的面向对象

C 语言没有 `class`，内核用三件小东西把面向对象的主要部分补了出来。

- 接口与多态：`struct file_operations`（`include/linux/fs.h:1926`）是一张函数指针表，其中有 `read_iter`（`include/linux/fs.h:1932`）。每种文件、每个驱动各填一张表，挂在 `struct file` 的 `f_op` 字段上（`include/linux/fs.h:1262`）。调用方只写 `file->f_op->read_iter(…)`（`fs/read_write.c:532`），不关心对面是谁。这是 X01 的 S01 接口表，Java 里的对应物是 `interface`。
- 继承：把父结构体嵌在子结构体的第一个或任意一个字段里，再用宏 `container_of`（`include/linux/container_of.h:19`）从父指针算回子对象的地址。Java 里是 `extends`，区别是这里由程序员手写偏移计算，没有编译器代劳。
- 公共基类与生命周期：`struct kobject`（`include/linux/kobject.h:64`）里嵌着一个引用计数 `kref`（`include/linux/kobject.h:71`）。`kref_get`（`include/linux/kref.h:43`）加一，`kref_put`（`include/linux/kref.h:62`）减一，减到零时调用登记好的 `release`。这对应 X10 的 S15 两段式生命周期。Java 靠垃圾回收，语言里没有直接对应物；需要手工管理生命周期的 Java 软件会自己写一套，例如 Elasticsearch 的 `AbstractRefCounted`（见 [elasticsearch.md](elasticsearch.md)）。

如实补一句：这种写法不是 Linux 首创。Unix 第六版的 `bdevsw` 和 `cdevsw` 就已经是函数指针表，见下文「同一个祖先」。面向对象的语言层面更是早在 1967 年的 Simula 67 就有了。

### 2. 状态机

CPU 核心的上线与下线由 CPU 热插拔框架管理。`enum cpuhp_state`（`include/linux/cpuhotplug.h:57`）列出所有状态，`cpuhp_hp_states`（`kernel/cpu.c:2046`）是一张状态表，每个状态配一个 `startup` 回调和一个 `teardown` 回调。上线时 `cpuhp_up_callbacks`（`kernel/cpu.c:1021`）一格一格往上走；下线时 `cpuhp_down_callbacks`（`kernel/cpu.c:1380`）一格一格往下走；中途失败就从失败的那一格原路退回。

这里要把话说准：它是一条只能上下走的直线，没有分支，也没有「事件」。按本目录的分法，它属于 X05 的 S08 可逆步骤梯，不属于 X08 状态机。带事件和分支的一般状态机，内核里的例子是 TCP 连接状态，入口是 `tcp_set_state`（`net/ipv4/tcp.c:2997`），以及 USB Type-C 端口管理的 `enum tcpm_state`（`drivers/usb/typec/tcpm/tcpm.c:196`）。这两处对应 X08，Java 里的对应物是 Spring Statemachine 之类的状态机框架。全库的普查见 [existing-shapes-in-kernel.md](../existing-shapes-in-kernel.md) 第 2 章。

### 3. 责任链

netfilter 在协议栈的固定几个点调用 `nf_hook_slow`（`net/netfilter/core.c:616`）。它按优先级顺序（`struct nf_hook_ops` 的 `priority` 字段，`include/linux/netfilter.h:110`）逐个调用登记的钩子，每个钩子返回一个裁决：`NF_ACCEPT`（`include/uapi/linux/netfilter.h:12`）表示放行并交给下一个，`NF_DROP` 表示丢弃并立刻结束，`NF_STOLEN` 和 `NF_QUEUE` 表示接管。这对应 X12 的 S22 钩子点与裁决栈。

Spring Security 的 [`FilterChainProxy`](https://docs.spring.io/spring-security/reference/servlet/architecture.html) 把一串 `Filter` 按固定顺序排好，官方文档写明某个 `Filter` 可以阻止下游的 `Filter` 和 `Servlet` 被调用。效果和 netfilter 一样，写法不同：netfilter 的钩子只交裁决，往不往下走由 `nf_hook_slow` 的循环决定（S22）；这里每个 `Filter` 自己调下一个（S41）。

再往下一层：nftables 的规则表由 `nft_do_chain`（`net/netfilter/nf_tables_core.c:250`）逐条求值，每条规则是一行「条件到动作」的数据，对应 X03 的 S23 规则表。Spring Security 里与它对应的是 `authorizeHttpRequests` 配出来的授权规则，同一份文档说它加入的是 `AuthorizationFilter`。

如实补一句：两边结构相同，但没有证据表明 Spring Security 是照着 netfilter 设计的。责任链作为一种模式，早在《设计模式》一书里就有（见下文）；Servlet 的 `Filter` 链也有自己的来历。

## 三种关系

### 一、直接建在内核机制上

这一类才是真正的「出自 Linux」：软件直接调用内核提供的系统调用、文件或配置项，换一个没有这个机制的内核就跑不一样了。

| 内核机制 | 谁在用 | 怎么用的 | 出处 |
|---|---|---|---|
| `epoll` | Redis、libuv（Node.js 的底层）、Netty、nginx | Redis 的 `ae_epoll.c` 直接调 `epoll_create`、`epoll_ctl`、`epoll_wait`；libuv 在 Linux 上用 epoll 轮询套接字；Netty 提供 `EpollEventLoopGroup` 作为 Linux 专用传输；nginx 把 `epoll` 列为 Linux 2.6 以上的连接处理方式 | [Redis ae_epoll.c](https://raw.githubusercontent.com/redis/redis/unstable/src/ae_epoll.c)；[libuv 设计文档](https://docs.libuv.org/en/v1.x/design.html)；[Netty 原生传输](https://netty.io/wiki/native-transports.html)；[nginx 事件文档](https://nginx.org/en/docs/events.html) |
| `sendfile` 与页缓存 | Kafka | 设计文档的 Efficiency 一节说，用零拷贝之后数据只复制进页缓存一次，之后每次消费都复用；启用 SSL 时不能用，因为 TLS 在用户态 | [Kafka 设计文档 Efficiency](https://kafka.apache.org/42/design/design/) |
| cgroup 与 namespace | Docker、Kubernetes | Docker 为每个容器创建一组 namespace 和 cgroup，前者做隔离，后者做资源记账与限制；Kubernetes 的 `cpu` 与 `memory` 上限由 kubelet 和容器运行时设置，在 Linux 节点上由内核用 cgroup 强制执行 | [Docker 安全文档](https://docs.docker.com/engine/security/)；[Kubernetes 容器资源管理](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/) |
| `O_DIRECT`、`fsync`、原生异步 I/O | MySQL InnoDB | `innodb_flush_method` 可选 `fsync`、`O_DSYNC`、`O_DIRECT` 等，Unix 上默认是支持时用 `O_DIRECT`；Linux 上默认开启原生异步 I/O，由 `innodb_use_native_aio` 控制 | [InnoDB 配置项](https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html)；[InnoDB 原生 AIO](https://dev.mysql.com/doc/refman/8.4/en/innodb-linux-native-aio.html) |
| `mmap` | Lucene、Elasticsearch | Lucene 的 `MMapDirectory` 用 mmap 读索引文件；Elasticsearch 默认的存储类型是 `hybridfs`，其中词典、norms、doc values 等文件走 mmap，其余走 NIO | [Lucene MMapDirectory](https://lucene.apache.org/core/9_10_0/core/org/apache/lucene/store/MMapDirectory.html)；[Elasticsearch 存储模块](https://www.elastic.co/guide/en/elasticsearch/reference/current/index-modules-store.html) |
| 文件描述符上限与 `vm.max_map_count` | Elasticsearch | 启动检查要求足够多的文件描述符；用 mmapfs 或 hybridfs 时还要求内核允许一个进程至少有 262144 个内存映射区域，要用 `sysctl` 调 `vm.max_map_count` | [Elasticsearch 启动检查](https://www.elastic.co/guide/en/elasticsearch/reference/current/bootstrap-checks.html) |
| `rlimit` | Python | 标准库 `resource` 模块用来测量和控制程序使用的系统资源，如 `RLIMIT_NOFILE` 是进程可打开文件描述符的上限，通过 `getrlimit` 与 `setrlimit` 读写 | [Python resource 模块](https://docs.python.org/3/library/resource.html) |

这一类的特点是可移植性差：换成 macOS 或 Windows，这些调用要换成别的机制，或者由库在背后替你换。libuv 和 Netty 存在的理由之一就是抹平这种差异，对应 X04 的对接。

### 二、同一个祖先，比 Linux 更早

Linux 的第一个版本发布于 1991 年。下面这些做法大多在那之前就有了，Linux 和业界软件是从同一个传统里各自取用的。《设计模式》一书晚三年出版，也列在这里，因为它整理的是面向对象社区当时已经在用的做法，和 Linux 没有关系。

| 做法 | 更早的出处 | 年份 | Linux 里的样子 | 业界的样子 | 出处 |
|---|---|---|---|---|---|
| 函数指针表做设备接口 | Unix 第六版的 `bdevsw` 与 `cdevsw`：块设备表有 `d_open`、`d_close`、`d_strategy`，字符设备表有 `d_open`、`d_close`、`d_read`、`d_write` | 1975（第六版 1975 年 5 月发布） | `struct file_operations`（`include/linux/fs.h:1926`），X01 的 S01 | Java 的 `interface` | [V6 conf.h](https://www.retro11.de/ouxr/u6ed/usr/sys/conf.h)；[Lions 注释站的 V6 conf.h](https://sites.google.com/site/lionscommentaryonunixreading/unix-v6ソースコード/conf-h)；[Version 6 Unix](https://en.wikipedia.org/wiki/Version_6_Unix) |
| 文件系统的接口层 | SunOS 的 vnode 与 VFS，Kleiman 的论文 `Vnodes: An Architecture for Multiple File System Types in Sun UNIX` | 论文 1986 年 6 月（USENIX Summer）；VFS 机制 1985 年随 SunOS 2.0 引入 | 每个 `struct file` 带一个 `f_op`（`include/linux/fs.h:1262`），每个 inode 带一个 `i_fop`（`include/linux/fs.h:851`） | 各类「存储后端」抽象 | [Virtual file system](https://en.wikipedia.org/wiki/Virtual_file_system) |
| 管道与过滤器 | Unix 管道，由 McIlroy 提议 | Ritchie 记述为 1972 年；第三版内核里有雏形，第四版才完整 | 内核提供 `pipe` 系统调用，shell 用它把命令连成流水线 | 数据流图，X09 的 P03 | [Ritchie, The Evolution of the Unix Time-sharing System](https://cseweb.ucsd.edu/~ricko/CSE80/Evolution_Unix_hist.html)；[TUHS 邮件列表](https://www.tuhs.org/pipermail/tuhs/2017-January/009318.html) |
| 类、对象、继承、虚过程 | Simula 67 | 1967 年 5 月发表类与子类的定义，1968 年标准化 | `container_of`（`include/linux/container_of.h:19`）与函数指针表合起来做继承和多态 | Java 的 `class` 与 `interface` | [Simula](https://en.wikipedia.org/wiki/Simula) |
| 设计模式（含责任链、观察者） | 《设计模式》，Gamma、Helm、Johnson、Vlissides | 1994 年 10 月出版，版权页 1995 | netfilter 的 `nf_hook_slow`（`net/netfilter/core.c:616`），X12 | Spring Security 的 `FilterChainProxy` | [Design Patterns](https://en.wikipedia.org/wiki/Design_Patterns) |
| 乐观并发控制 | Kung 与 Robinson，`On Optimistic Methods for Concurrency Control` | 1981 年，ACM TODS 第 6 卷第 2 期，213 至 226 页 | X07 的 S13 乐观重试环：先不加锁做，做完检查有没有被动过，动过就重做 | 数据库与应用里的版本号乐观锁 | [BibTeX 条目](https://research.cs.wisc.edu/trans-memory/biblio/bibhtml/kung_occ_tds_1981.html) |
| 协议状态机 | TCP 的连接状态，RFC 793 | 1981 年 9 月 | `tcp_set_state`（`net/ipv4/tcp.c:2997`），X08 | Spring Statemachine 等状态机框架 | [RFC 793](https://www.rfc-editor.org/rfc/rfc793) |

这张表里有两点要如实说明。第一，Linux 的 VFS 是不是从 vnode 演化来的，手头没有一手出处，所以表里只写两者属于同一类做法，不下结论。第二，《设计模式》一书出版于 1994 年，书里收录了责任链和观察者这两个模式。内核里 netfilter 的钩子链是否参照过它，没有证据可查。

### 三、各自独立长成一个样

下面这些成对的做法，没有证据表明谁学了谁。同一个问题摆在面前，答案自然收敛到同一个样子。这一节是作者的对照，不是考证，所以不附外部出处。

| 内核里 | 业界里 | 共同面对的问题 |
|---|---|---|
| 链接段里的 initcall：`__define_initcall`（`include/linux/init.h:277`）把初始化函数放进按级别命名的段，启动时按级别遍历 | Spring 的类路径扫描：扫描带注解的类，收成容器的清单 | 加一个部件不想去改总清单 |
| `task_work_run`（`kernel/task_work.c:200`）在返回用户态之前执行登记过的回调 | Spring 的事务提交后回调：事务提交之后才触发登记的动作 | 有些事要等到一个安全的点才能做 |
| LSM 的 `call_int_hook`（`security/security.c:463`）逐个询问各安全模块，有一个拒绝就拒绝 | Elasticsearch 的 `AllocationDeciders`：一组决策者逐个表态，任何一个说不就不分配 | 多方都有否决权 |
| DRM 的 `drm_atomic_helper_check`（`drivers/gpu/drm/drm_atomic_helper.c:1107`）先检查，`drm_atomic_helper_commit`（`drivers/gpu/drm/drm_atomic_helper.c:2245`）再提交 | React 的 render 与 commit 两个阶段 | 先算好、查好，再一次性生效 |
| `page_counter_try_charge`（`mm/page_counter.c:118`）沿层级从下往上记账，任何一层超限整笔拒绝 | Elasticsearch 的父子熔断器：子熔断器各管一类内存，父熔断器管总量 | 额度要分层，上层兜底 |
| 网卡发送队列的 `netif_tx_stop_queue`（`include/linux/netdevice.h:3686`）停队列，`netif_tx_wake_queue`（`include/linux/netdevice.h:3662`）再唤醒 | Node.js 流的 `highWaterMark` 与 `'drain'` 事件 | 下游处理不过来时，让上游等一等 |

这六对依次对应 X02 的 S32、X11 的 S19、X12 的 S22、X06 的 S11、X13 的 S26 与 S27。每个软件各自的对照在同目录的专页里：[Spring](spring.md)、[Spring Boot](spring-boot.md)、[Redis](redis.md)、[Kafka](kafka.md)、[MySQL](mysql.md)、[Node.js](nodejs.md)、[Python](python.md)、[Spark](spark.md)、[Elasticsearch](elasticsearch.md)。

## 一个完整的例子：MySQL

MySQL 值得单独拿出来看，因为上面的几种关系它同时占了：一边直接用内核给的机制，一边又在用户态把内核做过的事重新做了一遍。MySQL 一侧的事实出自官方手册和官方源码，逐行出处在 [MySQL 对照页](mysql.md)。

### 分层

MySQL 常说的三层是连接层、Server 层、存储引擎层（这是教科书里的概括，官方手册画的是带可插拔存储引擎的分层图）。它和内核里读一个文件要走的几层是同一个结构：上层只通过一张接口表调下层，下层可以换。

| | 上层 | 中间那张接口表 | 下层，可以换的各家 |
|---|---|---|---|
| Linux | 系统调用入口 `ksys_read`（`fs/read_write.c:706`）调 `vfs_read`（`fs/read_write.c:717`） | `struct file_operations`（`include/linux/fs.h:1926`）；`vfs_read` 通过 `file->f_op->read` 调下去（`fs/read_write.c:572`） | ext4、xfs、btrfs 等文件系统，各填一张表 |
| MySQL | Server 层：解析、优化、执行 | [`handlerton` 与 `handler`](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.h) | InnoDB、MyISAM、Memory 等存储引擎，各实现一遍 |

所以分层不是一个单独的构形：层与层的分界就是一张接口表，对到 X01 的 S01。一张函数指针表隔开上下两层的做法，在上文「同一个祖先」那张表里已经追到了 1975 年的 Unix 第六版。MySQL 的存储引擎接口有没有参照过 VFS，没有查到出处，这里不下结论。

### 自己管内存

InnoDB 在 Linux 上默认用 `O_DIRECT` 打开数据文件（MySQL 8.4 手册 [`innodb_flush_method`](https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html) 一项：系统支持就用 `O_DIRECT`，否则用 `fsync`）。带这个标志的读写在内核里走另一条分支，不经过页缓存（`mm/filemap.c:2964` 的 `IOCB_DIRECT`，所在函数是 `mm/filemap.c:2956` 的 `generic_file_read_iter`）。于是 InnoDB 要自己在用户态缓存数据页，这就是缓冲池。它绕开了内核的页缓存，接着把页缓存要解决的问题又解决了一遍，长出来的结构可以逐项对上：

| 要解决的问题 | Linux 内核 | InnoDB 缓冲池 | 对到的构形 |
|---|---|---|---|
| 内存不够时先淘汰谁 | 活跃、不活跃两类 LRU 链（`include/linux/mmzone.h:316` 的 `enum lru_list`）；不活跃链上的页再被访问才升到活跃链（`mm/swap.c:455` 的 `folio_mark_accessed`，上方 `mm/swap.c:449` 的注释 `inactive,referenced` 一行）。这是经典的两条链实现，内核另有多代 LRU，这里不展开 | LRU 链分 young、old 两段，新读入的页插在两段的交界处，默认 old 段占八分之三（[手册](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool.html)） | 具体算法，不单独立为构形 |
| 空闲页快没了怎么办 | 后台线程 `kswapd`（`mm/vmscan.c:7280`）负责回收，干到 `pgdat_balanced`（`mm/vmscan.c:6756`）为真才睡；后台来不及时，申请内存的进程自己做直接回收（`mm/page_alloc.c:4846` 的 `__alloc_pages_direct_reclaim`） | 后台的 page cleaner 线程每秒沿 LRU 尾部刷脏、腾出空闲页；不够用时，用户线程在 [`buf_LRU_get_free_block()`](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/buf/buf0lru.cc) 里自己淘汰或刷一页，再不行就睡一会儿重试 | X13 的 S27：后台先行，触底才让前台自己承担 |
| 脏页太多怎么办 | 两个阈值：脏页超过后台阈值就启动后台回写（`mm/page-writeback.c:1839` 的 `wb_start_background_writeback`；阈值来自 `mm/page-writeback.c:75` 的 `dirty_background_ratio`，默认 10）；脏页继续涨、逼近更高的 `vm_dirty_ratio`（`mm/page-writeback.c:92`，默认 20）时，写入者在 `balance_dirty_pages`（`mm/page-writeback.c:1802`）里被限速 | 两个阈值：脏页比例超过 `innodb_max_dirty_pages_pct_lwm` 就提前刷盘，接近 `innodb_max_dirty_pages_pct` 时加大力度（[手册](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool-flushing.html)） | X13 的 S27：两条线 |
| 正在用的页不能被回收 | 页的引用计数，使用前先 `folio_try_get`（`include/linux/page_ref.h:262`），计数已经归零的页拿不到 | 页的 [`buf_fix_count`](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/include/buf0buf.h) 大于 0 时不能淘汰 | X10 的 S15，只对上「有人在用就不能拆」这一半 |
| 大小不一的块怎么分 | 伙伴系统：`mm/page_alloc.c:957` 的注释 `The concept of a buddy system`，释放入口是 `mm/page_alloc.c:978` 的 `__free_one_page` | 压缩页的分配器，文件头写着「Binary buddy allocator for compressed pages」（[buf0buddy.cc](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/buf/buf0buddy.cc)） | 具体算法，不单独立为构形 |

这个例子说明两件事。第一，「出自 Linux」在这里有一部分是字面意义上的：`O_DIRECT` 和 `fsync` 是内核给的机制，属于上文第一种关系。第二，表里的相似属于第三种关系：只要自己管一块有限的内存，后面又是慢得多的磁盘，就绕不开淘汰顺序、后台清理的线、前台兜底、引用计数这几样东西。没有证据表明 InnoDB 的这些结构是照着 Linux 写的，本页也没有去考证两段 LRU 和伙伴算法各自最早的出处，所以这张表只做对照，不谈谁学谁。

对使用者有用的是第三栏和第四栏：自己做缓存、连接池、消息缓冲区时，会碰到同一组问题，X13 的 S27 和 X10 的 S15 就是现成的答案。

## 也有反过来的：Linux 从外面学的

- RCU：Sequent 的 DYNIX/ptx 上的 RCU 机制，1995 年有了第一次公开的发表（Slingwine 与 McKenney 的专利），1998 年有会议论文；2001 年出现第一次涉及 Linux 的报告；2002 年 10 月进入 Linux。见 [kernel.org 的 RCU 文献列表](https://kernel.org/doc/Documentation/RCU/RTFP.txt) 与 [LWN 的 What is RCU](https://lwn.net/Articles/323929/)。
- BPF：最初是 BSD 的 Berkeley Packet Filter，McCanne 与 Jacobson 在 1993 年 1 月的 USENIX Winter 大会上发表 `The BSD Packet Filter: A New Architecture for User-level Packet Capture`。见 [USENIX 的论文页](https://www.usenix.org/conference/usenix-winter-1993-conference/bsd-packet-filter-new-architecture-user-level-packet)。
- namespace：Docker 的安全文档说，namespace 是为了把 OpenVZ 的功能重新实现一遍，以便能合入主线内核；同一页说 cgroup 的代码始于 2006 年，在内核 2.6.24 首次合入。见 [Docker 安全文档](https://docs.docker.com/engine/security/)。

这三个例子说明，方向是双向的：Linux 吸收外面的东西，也被业界吸收。「某个做法最早出现在哪里」要逐个去查，不能从「Linux 里有」直接推出「来自 Linux」。

## 那为什么还要拿 Linux 当样本

Linux 虽然多数时候不是源头，仍然是研究架构做法的好样本，理由有四点。

- 同一个问题在不同子系统里被独立解决了很多次。同一个做法在多个子系统里各出现一次，才能判断它是反复出现的构形，而不是某个子系统的特例。每张规格卡的第 4 节列出了各子系统的实例。
- 贡献者多、互相不认识，靠口头约定行不通，所以很多规则被做成了机器检查：编译期断言、sparse、lockdep、modpost、checkpatch。这是本目录最想借的东西，详见 [enforcement.md](../enforcement.md)。
- 代码和历史全部公开，每个说法都能指到具体的文件和行号，别人可以复核。本页的内核引用就是这样核对的。
- 1991 年至今持续演化，留到现在的做法经过了长时间的考验，被淘汰的做法在邮件列表和提交记录里有迹可查。

## 对使用者意味着什么

- 借的是构形、规则和检查方式，不借 C 语言的写法。`container_of`、链接段、`goto` 清理这些是 C 的手段；在 Java 里对应的是 `interface`、注解、启动时校验。构形不变，手段换一套。
- 在业界软件里看到同样的构形，说明这个构形可以放心使用，不必靠「因为内核这么写」来论证。论证要落在它解决的问题上：同一个问题，别人也走到了同一个答案。
- 想知道某个做法「到底从哪来」，先分清它属于哪一种关系：直接调用内核机制的，去读内核文档和手册页；有更早祖先的，去找原始论文或 RFC；各自独立长成的，只需要看两边是不是面对了同一个问题。

