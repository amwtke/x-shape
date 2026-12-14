# Zone 02：VFS 与文件系统

> 范围：`fs/` 顶层 core（namei/open/read_write/file_table/file/inode/dcache/super/fs_context/fs_parser/libfs/seq_file/anon_inodes/eventpoll/pipe/splice/fs-writeback、`fs/notify/`）、`fs/iomap/`、`fs/jbd2/`、`fs/ext4/`、`fs/overlayfs/`、`fs/fuse/`、`include/linux/{fs,fs_context,fs_parser,iomap,seq_file,file,uio}.h`、`Documentation/filesystems/{vfs,locking,porting,mount_api}.rst` 与 `iomap/`。
> 实际读过的核心文件（以片段为主，均为本次会话 Read/Grep/sed 输出）：`include/linux/fs.h`（file_operations、inode_operations、address_space_operations、kiocb、file_system_type）、`include/linux/file.h`、`include/linux/dcache.h`、`include/linux/fs_context.h`、`include/linux/fs_parser.h`、`include/linux/seq_file.h`、`include/linux/iomap.h`、`include/linux/jbd2.h`、`include/linux/pipe_fs_i.h`、`include/linux/poll.h`、`include/linux/fsnotify_backend.h`；`fs/namei.c`、`fs/open.c`、`fs/read_write.c`、`fs/file.c`、`fs/anon_inodes.c`、`fs/dcache.c`、`fs/eventpoll.c`、`fs/fs_context.c`、`fs/fs_parser.c`、`fs/super.c`、`fs/seq_file.c`、`fs/iomap/iter.c`、`fs/jbd2/transaction.c`、`fs/ext4/{ext4.h,ext4_jbd2.h,ext4_jbd2.c,super.c,file.c,namei.c}`、`fs/overlayfs/{inode.c,copy_up.c,overlayfs.h}`、`fs/fuse/{dev.c,fuse_i.h,inode.c,dir.c}`、`fs/notify/fsnotify.c`；`Documentation/filesystems/{porting,locking}.rst` 的相关段落（mount_api.rst、vfs.rst、iomap/ 只做了 grep 级核对，没有通读）。
> 计数命令一律 `rg -c`/`rg -l`，作用范围见各条目；计数的是「文件数」或「出现次数」，已在各处注明。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 02.1 | 带默认语义的 ops 表（Ops Table with Slot Defaults） | core 持有调用点与默认语义，文件系统只填有类型的函数指针，NULL 槽位有四种确定处理方式 | `include/linux/fs.h:1926`、`fs/read_write.c:571-576`、`fs/dcache.c:1895-1932` | `struct file_operations` 出现在 166 个 `fs/**/*.c`；`inode_operations` 138；`super_operations` 71 | 高 |
| 02.2 | 声明式挂载参数表（fs_context + fs_parameter_spec） | 参数用一张 `{名字, 类型, 枚举值}` 表声明，core 负责解析与错误，文件系统只在 `parse_param` 里 switch 枚举 | `include/linux/fs_context.h:115`、`fs/ext4/super.c:1751`、`include/linux/fs_parser.h:116-141` | `struct fs_context_operations` 86 个 `.c`；`fs_parameter_spec` 66；旧 `.mount` 0 | 高 |
| 02.3 | 句柄两段式发布（Reserve-then-Publish fd） | 先预留 fd 编号、再造对象、最后 `fd_install`，7.0 把整套收成 RAII 的 `FD_PREPARE`/`FD_ADD` | `include/linux/file.h:142-253`、`fs/file.c:680-702` | `FD_PREPARE\|FD_ADD`：42 处/37 文件；裸 `fd_install(`：90 处/54 文件 | 高 |
| 02.4 | 匿名 inode：对象即 fd | 任何内核对象只要给一张 `file_operations` 和 `private_data`，就能变成可 read/poll/close 的 fd | `fs/anon_inodes.c:283,304`、`fs/eventfd.c:403-408` | `anon_inode_get*/create_get*`：103 处出现，56 个 `.c`（遍及 fs、kernel、drivers、io_uring） | 高 |
| 02.5 | 游标迭代的文本导出（seq_file） | start/next/stop/show 四个回调描述一条游标，core 管缓冲区溢出后的重放与 `lseek` | `include/linux/seq_file.h:31-36,206-218`、`fs/seq_file.c:107-136` | `struct seq_operations` 246 个 `.c`；`DEFINE_SHOW_ATTRIBUTE` 350 个 `.c`/725 处；`single_open` 158 个 `.c` | 高 |
| 02.6 | 映射应答 + 通用循环（iomap） | 文件系统只回答「这段区间映射到哪」，遍历、页缓存、DIO、回写都在通用层 | `include/linux/iomap.h:206-239`、`fs/iomap/iter.c:61-115` | `iomap_ops` 在 13 个目录实现（11 个文件系统加 `block/`、`fs/dax.c`）；`iomap_iter(` 循环 11 处在 `fs/iomap/` 外加 `fs/dax.c` | 高 |
| 02.7 | 日志事务句柄 + 积分预留（jbd2 handle） | 操作开始前声明最大写入块数（credits），句柄贯穿整个原子操作，嵌套只增引用 | `include/linux/jbd2.h:476-500`、`fs/jbd2/transaction.c:466-480`、`fs/ext4/ext4_jbd2.h:221-247` | jbd2 调用方 9 个 `.c`（ext4、ocfs2、jbd2 自身）；ext4 内 `ext4_journal_start\|stop` 170 处 | 中高 |
| 02.8 | 特性位三分法（COMPAT/RO_COMPAT/INCOMPAT） | 磁盘格式的演进用三类特性位，挂载时对「未知位」有三种不同处置 | `fs/ext4/ext4.h:2073-2128,2273-2290`、`fs/ext4/super.c:3611-3652` | ext4 位宏 43 个 `*_FUNCS(` 生成点；是否被第三个独立子系统复用：本分区未验证 | 中 |
| 02.9 | 乐观快路径 + 逐级回退（RCU-walk → ref-walk → REVAL） | 先无锁走 RCU，任何不确定就返回 `-ECHILD` 重来，最后一级强制重新校验 | `fs/namei.c:1026-1032,1849-1877,930-957,4864-4871` | `d_revalidate` 36 个 `.c`；`LOOKUP_RCU` 在 25 个 `fs/**/*.c`；`ECHILD` 68 个 `fs/**/*.c` | 高 |
| 02.10 | 等待队列订阅式就绪通知（poll_wait + 回调） | 被观察对象只调 `poll_wait` 登记并返回掩码，订阅者把回调塞进它的等待队列，唤醒即入就绪链表 | `include/linux/poll.h:42-52,78-83`、`fs/eventpoll.c:1251,1362-1384,1643` | `poll_wait(` 294 处/480 个 `.c`；`.poll =` 512 处/588 个 `.c` | 高 |
| 02.11 | 事件掩码 + group/mark 订阅（fsnotify） | core 在 VFS 单点发事件，后端用「group + mark(掩码)」订阅，后端只填 `fsnotify_ops` | `include/linux/fsnotify_backend.h:31-47,172-185`、`fs/notify/fsnotify.c:256-272,331,492`、`fs/read_write.c:536` | `fsnotify_ops` 实现 7 个（inotify、fanotify、dnotify、audit×3、nfsd）；`fsnotify_alloc_group` 4+ 个调用文件 | 高 |
| 02.12 | 缓冲区所有权 ops（pipe_buf_operations） | 把「谁拥有这块数据」做成 ops：confirm/release/try_steal/get，各槽位 NULL 语义不同 | `include/linux/pipe_fs_i.h:122-151,256-300`、`fs/pipe.c:223` | `struct pipe_buf_operations` 6 个 `.c`（pipe、splice、shmem、watch_queue、trace、smc） | 中 |
| 02.13 | 堆叠委托（overlayfs：想改先 copy-up） | 对每个写操作：先 `ovl_want_write`、`ovl_copy_up`，再在 upper 上用真实 VFS 调用，最后 `ovl_drop_write` | `fs/overlayfs/inode.c:21-85`、`fs/overlayfs/copy_up.c:1201`、`fs/overlayfs/overlayfs.h:460-468` | 仅 overlayfs 完整出现；`ovl_copy_up\b` 16 处。**复现性不足**（stackable 另有 ecryptfs、backing-file 等，未细读） | 中低 |
| 02.14 | 消息翻译型文件系统（FUSE） | 每个 VFS ops 调用被翻译为 `fuse_args{opcode,...}` 入队，由传输层（/dev/fuse、virtio-fs、io_uring）送出 | `fs/fuse/dev.c:663-693`、`fs/fuse/fuse_i.h:329,497-517`、`include/uapi/linux/fuse.h:614-668` | opcode 约 52 个；`fuse_simple_request\|background` 54 处；传输 vtable `fuse_iqueue_ops` 有 4 处文件（dev、inode、virtio_fs、dev_uring）。**复现性：同类还有 9p/nfs/ceph/smb 等「远端协议」文件系统，但本分区未读** | 中 |
| 02.15 | 接口变更日志与回调上下文契约（porting.rst + locking.rst） | 用分级日志告诉实现者「必须怎么改」，用表格声明每个回调的锁上下文 | `Documentation/filesystems/porting.rst:1295-1363`、`Documentation/filesystems/locking.rst:15-57,166-222,243-295` | 日志条目 113 条（`---` 分隔）；`mandatory` 98、`recommended` 12；锁表 10 张（见下） | 高（作为文档形状）；强制性低 |

## 形状实例

### 02.1 带默认语义的 ops 表（Ops Table with Slot Defaults）

- **本质**：VFS core 持有所有调用点，对每个槽位事先决定「NULL 时怎么办」；文件系统要么填函数，要么直接指向通用实现。
- **内核里解决的问题**：数百个文件系统要接入同一套系统调用，但不能每个都写一遍 `read`、`stat`、`permission` 的公共逻辑。
- **骨架**（core 持有什么）：
  - 五张主表：`struct file_operations` `include/linux/fs.h:1926`、`inode_operations` `include/linux/fs.h:2001`、`address_space_operations` `include/linux/fs.h:403`、`dentry_operations` `include/linux/dcache.h:151`、`super_operations`（`ext4_sops` 实例见 `fs/ext4/super.c:1651`）。
  - 每个槽位的调用点和 NULL 处理在 core 里集中：例如 `fs/read_write.c:571-576`、`fs/open.c:953-962`。
- **槽位**（贡献者填什么）：ext4 的普通文件表，通用实现与自写实现混用：
  ```c
  const struct file_operations ext4_file_operations = {      /* fs/ext4/file.c:958 */
  	.llseek		= ext4_llseek,
  	.read_iter	= ext4_file_read_iter,
  	.write_iter	= ext4_file_write_iter,
  	.mmap_prepare	= ext4_file_mmap_prepare,
  	.fsync		= ext4_sync_file,
  	.splice_write	= iter_file_splice_write,   /* 通用实现 */
  	.fop_flags	= FOP_MMAP_SYNC | FOP_BUFFER_RASYNC | FOP_DIO_PARALLEL_WRITE | FOP_DONTCACHE,
  	.setlease	= generic_setlease,         /* 7.0：必须显式写 */
  };
  ```
- **不变式 / 唯一写法规则**：
  1. 槽位 NULL 的处理一共四种，见「本分区特别问题的回答」第 1 问。
  2. `read` 与 `read_iter` 不得同时提供：`fs/read_write.c:526` 的 `unlikely(!file->f_op->read_iter || file->f_op->read)` 走 `warn_unsupported`。
  3. `mmap` 与 `mmap_prepare` 互斥：`include/linux/fs.h:2047-2053` `can_mmap_file()` 用 `WARN_ON_ONCE(has_mmap && has_mmap_prepare)`。
  4. 能力位由槽位是否为 NULL 在 open 时一次推导：`fs/open.c:954-962` 设置 `FMODE_CAN_READ/WRITE`、清除 `FMODE_LSEEK`、设置 `FMODE_CAN_ODIRECT`。
  5. dentry 表的槽位在设置时压成标志位，运行时只测 bit：`fs/dcache.c:1895-1932`（`d_op_flags`、`set_default_d_op`）。
  6. 7.0 要求用 `set_default_d_op()` 而不是直接写 `sb->s_d_op`：`Documentation/filesystems/porting.rst:1260`。
- **强制手段**：C 类型（函数指针原型）；`WARN_ON_ONCE`（上面 2、3）；`__randomize_layout`（`fs.h:1926` 结构体尾）要求不能按位置初始化；文档 `locking.rst`；评审。没有发现 coccinelle 脚本专门检查 ops 表（`scripts/coccinelle/api/` 下只有 `simple_open.cocci` 之类的零散规则）。
- **典型实现者**：`fs/ext4/file.c:958`、`fs/libfs.c:231`（`simple_dir_operations`）、`fs/overlayfs/file.c:635`。
- **复现计数**：
  - `rg -l 'struct file_operations' --glob 'fs/**/*.c'` = 166；`inode_operations` = 138；`super_operations` = 71；`address_space_operations` = 85。
  - 通用实现被直接引用：`rg -c '\.(read_iter|write_iter|splice_read|mmap|fsync|llseek)\s*=\s*(generic_|filemap_|simple_|noop_|iter_file_splice|dcache_dir|generic_file)' --glob 'fs/**/*.c'` 共 219 处/109 个文件。
  - 抽查：`fs/ext4/file.c:967` 的 `iter_file_splice_write` 命中是真实通用引用；`fs/libfs.c:231` 的 `simple_dir_operations` 在 46 个 `.c` 被引用（`rg -l 'simple_dir_operations|simple_dir_inode_operations|simple_lookup|simple_statfs|simple_getattr'`），抽查的 `fs/libfs.c:674` `.statfs = simple_statfs` 属实。
- **7.0 现状**：
  - `mmap` 正在被 `mmap_prepare` 取代：`porting.rst:1276` 标为 `highly recommended`；`rg -l '\.mmap_prepare\s*='` 47 个 `.c`，`\.mmap\s*=` 463 个 `.c`，迁移刚开始。
  - `setlease` 从「默认 generic」改为「NULL 即 `-EINVAL`」：`porting.rst:1339`，`rg -l '\.setlease\s*='` 50 个。
  - `file_operations` 新增 `fop_flags`（`fs.h:1926` 起 8 位能力位，如 `FOP_MMAP_SYNC`、`FOP_DONTCACHE`），用位而不是新槽位表达可选能力。
- **业务类比**（猜想）：对外服务的「能力接口」：`OrderHandler` 接口的每个方法都有框架定义的默认行为（回退到通用实现、返回「不支持」、必填），在启动期把「实现了哪些方法」折算成能力标志，而不是在每个调用点判空。这填的是 z00 里「槽位上的权限钩子」和「按 key 选择实现的注册表」两个空白之一（能力协商）。
- **与其它形状的关系**：是 02.2–02.14 的共同底座；02.15 的锁表就是这些槽位的契约。
- **置信度**：高。遗留：本次没有统计「每个槽位属于四种处理中的哪一种」的全表，只抽样了约 15 个槽位。

### 02.2 声明式挂载参数表（fs_context + fs_parameter_spec）

- **本质**：挂载参数不再由文件系统自己解析字符串，而是声明一张类型化的参数表，core 调 `fs_parse()` 解析出枚举结果，文件系统只处理结果。
- **内核里解决的问题**：旧 `mount(2)` 把一个 `char *data` 丢给每个文件系统自己切分，错误信息、类型校验、`-o remount` 语义各不相同。
- **骨架**：
  - `struct fs_context_operations`：`free`、`dup`、`parse_param`、`parse_monolithic`、`get_tree`、`reconfigure`，`include/linux/fs_context.h:115-122`。
  - 参数分发顺序：先 VFS 通用 sb 标志，再 LSM，再文件系统，最后 `source` 的默认处理，`fs/fs_context.c:118-150`。
  - `file_system_type` 只剩 `init_fs_context` 和 `parameters`，没有 `.mount`：`include/linux/fs.h:2271-2290`。
- **槽位**：参数表加三个回调。ext4 和 FUSE 的证据：
  ```c
  static const struct fs_context_operations ext4_context_ops = {   /* fs/ext4/super.c:125 */
  	.parse_param	= ext4_parse_param,
  	.get_tree	= ext4_get_tree,
  	.reconfigure	= ext4_reconfigure,
  	.free		= ext4_fc_free,
  };
  static const struct fs_parameter_spec fuse_fs_parameters[] = {   /* fs/fuse/inode.c:789 */
  	fsparam_string	("source",		OPT_SOURCE),
  	fsparam_u32	("fd",			OPT_FD),
  	fsparam_u32oct	("rootmode",		OPT_ROOTMODE),
  	fsparam_flag	("default_permissions",	OPT_DEFAULT_PERMISSIONS),
  	{}
  };
  ```
  参数类型由 `fsparam_flag/bool/u32/u32oct/s32/u64/enum/string/blob/bdev/path/fd/uid/gid/...` 宏决定，`include/linux/fs_parser.h:116-141`；解析函数 `__fs_parse` `fs/fs_parser.c:104`，找不到键返回 `-ENOPARAM`。
- **不变式 / 唯一写法规则**：
  1. `parse_param` 返回 `-ENOPARAM` 表示「不是我的参数」，由 core 继续走默认 `source` 处理并最终报 `Unknown parameter`：`fs/fs_context.c:131-141`。
  2. `parse_param`、`reconfigure`、`dup`、`parse_monolithic` 槽位可空：`fs_context.c:131`（parse_param 判空）、`fs_context.c:368`（dup）、`fs_context.c:516-518`（parse_monolithic 为空则 `generic_parse_monolithic`）、`fs/super.c:1079`（reconfigure 判空）。`get_tree` 没有判空，直接调用：`fs/super.c:1754`，所以是必填。
  3. 参数枚举名（`Opt_*`）在表和 `switch` 里一一对应；错误信息由 core 的 `invalf` 生成，不再 `printk`。
  4. 调用方在重新配置时靠 `fc->sb_flags_mask` 区分「用户改了什么」（`fs_context.h:105`）。
- **强制手段**：表类型 `struct fs_parameter_spec`；`fs_parse()` 的类型检查；`mount_api.rst` 的说明；没有看到启动期检查「表里的枚举在 switch 里都有处理」的工具——这一条是强制空白，可以补。
- **典型实现者**：`fs/ext4/super.c:1751`、`fs/fuse/inode.c:789`、`fs/overlayfs/params.c:161`（`ovl_parameter_spec`）、`fs/ramfs/inode.c:291`。
- **复现计数**：`rg -l 'struct fs_context_operations' --glob '*.c'` = 86；`fs_parameter_spec` = 66；`fs_parse\(` = 65；`init_fs_context\s*=` 共 117 处/102 个 `.c`；`rg -l '\.mount\s*=' --glob 'fs/**/*.c'` = 0（旧接口已清零）。抽查 3 个：ext4、fuse、ramfs 都确实有表加 ops。
- **7.0 现状**：旧 `.mount` 回调已不在 `struct file_system_type`；`vfs_parse_fs_string()` 去掉长度参数，改用 `vfs_parse_fs_qstr()`：`porting.rst:1307-1317`。
- **业务类比**（猜想）：租户/渠道配置的「参数规格表 + 一个 apply 函数」：配置项用枚举声明类型，引擎统一解析和报错，业务代码只写 `switch`。同时 `reconfigure` 对应「热更新校验」，和 `free` 一起构成配置生命周期。
- **与其它形状的关系**：和 02.7 的特性位一起构成「格式/配置的演进」；和 02.15 的变更日志配合。
- **置信度**：高。

### 02.3 句柄两段式发布（Reserve-then-Publish fd）

- **本质**：先预留一个未发布的 fd 号，再创建对象，最后一步才让对象对用户态可见；失败路径只需「放回编号」。
- **内核里解决的问题**：`fd_install` 之后用户态线程立即可见该 fd，任何失败都无法撤销；所以必须把所有可能失败的步骤放在它之前。
- **骨架**：
  - `get_unused_fd_flags()`、`put_unused_fd()`、`fd_install()` 声明在 `include/linux/file.h:91-93,119`。
  - `fd_install` 实现：`fs/file.c:680-702`，要求目标槽位当前为 NULL（`VFS_BUG_ON(rcu_access_pointer(fdt->fd[fd]) != NULL)`），并且「消耗」文件引用。
  - 不变式的注释：`fs/file.c:1295-1325` 明确写出「a successfully allocated fd has a NULL entry in the array until the matching fd_install()」，dup2 撞上这个窗口返回 `-EBUSY`。
  - 7.0 的 RAII 包装：`struct fd_prepare`、`FD_PREPARE`、`fd_publish`、`FD_ADD`：`include/linux/file.h:142-253`，析构函数 `class_fd_prepare_destructor` 在出错时自动 `put_unused_fd` 和 `fput`（`file.h:162-168`）。
  - 引用持有侧：`DEFINE_CLASS(fd, struct fd, fdput(_T), fdget(fd), int fd)` `file.h:83`；`CLASS(get_unused_fd, ...)` 和 `take_fd()` `file.h:95-117`。
- **槽位**：「怎么造 `struct file`」这一个表达式。一行版和分步版：
  ```c
  /* fs/open.c:1366 */
  return FD_ADD(how->flags, do_file_open(dfd, name, &op));

  /* fs/eventfd.c:403-408：中间有一步要在 publish 前做 */
  FD_PREPARE(fdf, flags, anon_inode_getfile_fmode("[eventfd]", &eventfd_fops, ctx, flags, FMODE_NOWAIT));
  if (fdf.err)
  	return fdf.err;
  ctx->id = ida_alloc(&eventfd_ida, GFP_KERNEL);
  retain_and_null_ptr(ctx);
  return fd_publish(fdf);
  ```
- **不变式 / 唯一写法规则**：
  1. `fd_install`（现为 `fd_publish`）必须是最后一步，之后不允许失败。证据：`file.c:1310` 注释、`file.h:224-233` 的 `VFS_WARN_ON_ONCE(fdp->err ...)`。
  2. 出错只放回编号，不撤销已发布内容：`file.h:162-168`。
  3. 在 `fd_install` 前拥有的文件引用在 `fd_install` 后转移给 fd 表（`file.c:673-678` 注释 "consumes the file refcount"）。
  4. `fdf.err` 是唯一错误来源：`file.h:188-193`。
  5. 临时借用 fd 用 `CLASS(fd, f)(fd)`，不再手写 `fdget`/`fdput`：见下面计数。
- **强制手段**：RAII 类（`DEFINE_CLASS`/`CLASS_INIT`）；`_Generic` 类型安全访问器（`file.h:155-159`）；`VFS_WARN_ON_ONCE`/`VFS_BUG_ON`；`FMODE_BACKING` 文件禁止 `fd_install`（`fs/file.c:685` 的 `WARN_ON_ONCE`）。
- **典型实现者**：`fs/eventfd.c:403`、`fs/anon_inodes.c:283`、`net/socket.c:2022`（`FD_ADD(flags, do_accept(...))`）。
- **复现计数**：
  - `rg -c 'FD_PREPARE|FD_ADD\(' --glob '*.c'` 求和 42/37 个文件，分布在 fs、net、kernel、drivers（dma-buf、vfio、gpio、tty、media、hv），抽查 `kernel/bpf/token.c`、`net/kcm/kcmsock.c`、`drivers/tty/pty.c` 都在文件列表中。
  - 仍是旧写法的：`fd_install\(` 90 处/54 个文件；`get_unused_fd_flags\(` 59 处/43 个文件（含新宏内部不算，宏定义在头文件里）。
  - `CLASS(fd(_pos|_raw)?,` 185 处/88 个文件；裸 `fdget` 11 处/6 个文件；`fdput(` 4 处/3 个文件（`rg -c`，限 `*.c`）。
- **7.0 现状**：`FD_PREPARE`/`FD_ADD`/`fd_publish` 是新增（种子假设问「7.0 是否有 FD_PREPARE」：有）。旧写法仍存在 90 处，迁移进行中。`fdget` 到 `CLASS(fd, ...)` 的迁移已基本完成。
- **业务类比**（猜想）：「先占位、后发布」：订单号/优惠券码先预留，所有可能失败的校验做完后最后一步才对外可见，且发布后不允许失败。z00 的三个形状都没有覆盖「不可回滚副作用后置」的机制化约束；这里是用 RAII 类把「最后一步」做成唯一出口，很值得借鉴。
- **与其它形状的关系**：02.4 是它的最大使用者；与 02.7 的「句柄 + 停止」对称（都是配对）。
- **置信度**：高。

### 02.4 匿名 inode：对象即 fd

- **本质**：不需要文件系统路径，只需提供「类名、file_operations、private_data」，即可得到一个全功能的文件描述符。
- **骨架**：`fs/anon_inodes.c` 持有单例 inode，`anon_inode_getfile`（`:200`）、`anon_inode_getfile_fmode`（`:226`）、`anon_inode_create_getfile`（`:267`）、`anon_inode_getfd`（`:304`）、`anon_inode_create_getfd`（`:337`），其中 `getfd` 现在就是 `FD_ADD(flags, __anon_inode_getfile(...))`（`:283`）。
- **槽位**：`const char *name`、`const struct file_operations *`、`void *priv`、`flags`。
  ```c
  /* fs/timerfd.c:434-435 */
  ret = FD_ADD(flags & TFD_SHARED_FCNTL_FLAGS,
               anon_inode_getfile_fmode("[timerfd]", &timerfd_fops, ctx, ...
  ```
- **不变式**：`name` 是对象类名，会出现在 `/proc/<pid>/fd` 里（`anon_inodes.c:290-300` 的注释 "describe the 'class' of the file"）；所有对象共享一个 inode（同一处注释）；需要独立 inode 用 `anon_inode_create_*`（如 userfaultfd `fs/userfaultfd.c:2155`）。
- **强制手段**：类型（ops 表）、`EXPORT_SYMBOL_GPL`（`anon_inodes.c:206,238,275,309` 都是 GPL）、评审。没有机器检查「使用者必须实现 `release` 以释放 priv」。
- **典型实现者**：`fs/eventfd.c:403`、`fs/timerfd.c:434`、`fs/signalfd.c:273`、`fs/eventpoll.c:2192`、`fs/notify/inotify/inotify_user.c:711`、`fs/notify/fanotify/fanotify_user.c:1753`、`fs/userfaultfd.c:2155`。**pidfd 不在此列**：`kernel/pid.c:667` 调 `pidfd_prepare`，内部走 `fs/pidfs.c:1087` 的 `pidfs_alloc_file`，是独立文件系统。
- **复现计数**：`rg -c 'anon_inode_getfd|anon_inode_getfile|anon_inode_create_getfile' --glob '*.c'` 求和 103，`rg -l` 56 个文件，涵盖 io_uring、kernel/bpf、kernel/events、drivers（vfio、gpu、media、iommufd）、sound、arch/powerpc/kvm。抽查 `drivers/misc/ntsync.c`、`kernel/seccomp.c`、`sound/core/timer.c`，均为真实使用。
- **7.0 现状**：`anon_inode_getfd` 内部已用 `FD_ADD`；seed 把 pidfd 算作使用者是错的（pidfs）。
- **业务类比**（猜想）：「任何领域对象可订阅」：给对象一个标准的 `read/poll/close` 契约，它们就可以放进同一个事件循环里。对应业务里的「统一事件源适配」。
- **与其它形状的关系**：依赖 02.3 发布 fd，被 02.10（epoll）消费其 `poll`。
- **置信度**：高。

### 02.5 游标迭代的文本导出（seq_file）

- **本质**：把「向用户态导出一张任意长表」拆成 `start/next/stop/show` 四个游标回调，core 管缓冲区、跨 `read` 调用的续传和溢出重试。
- **骨架**：`fs/seq_file.c`：`seq_open` `:58`；读循环 `:107-136`（`start` → `show` → `next` → `stop`）；缓冲区溢出时扩容并整段重放（`include/linux/seq_file.h` 中 `seq_has_overflowed` 注释："the buffer is reallocated and all the data will be printed again"）。
- **槽位**：`struct seq_operations`（`include/linux/seq_file.h:31-36`）四个回调；或更简单的 `single_open`（`seq_file.h:176`、实现 `fs/seq_file.c:573`）；或一个 `show` 函数加 `DEFINE_SHOW_ATTRIBUTE(name)`（`seq_file.h:206-218`，生成 `__name_open` 和 `__name_fops`）。
  ```c
  #define DEFINE_SHOW_ATTRIBUTE(__name)				\
  static int __name ## _open(struct inode *inode, struct file *file)	\
  { return single_open(file, __name ## _show, inode->i_private); }	\
  static const struct file_operations __name ## _fops = {		\
  	.owner = THIS_MODULE, .open = __name ## _open,		\
  	.read = seq_read, .llseek = seq_lseek, .release = single_release, }
  ```
- **不变式**：
  1. `show` 可能因溢出被重复调用，必须无副作用（只做输出）；`seq_has_overflowed()` 可提前退出。
  2. `start` 获取的锁/引用由 `stop` 释放，即使 `start` 返回 NULL 或错误也会调 `stop`（`seq_file.c:132,136`）。
  3. `next` 必须推进 `*pos`；`SEQ_SKIP` 表示跳过一项（`seq_file.h:38`）。
  4. 写这类文件只写 `show`，不要手写 `read`/`llseek`。
- **强制手段**：类型；`DEFINE_SHOW_ATTRIBUTE` 宏使 fops 唯一；`scripts/coccinelle/api/simple_open.cocci` 存在（同族）但未确认是否覆盖 seq_file；评审。
- **典型实现者**：任意 `/proc`、debugfs 文件；本分区内 `fs/namespace.c` 的 mountinfo 一类。
- **复现计数**：`rg -l 'struct seq_operations' --glob '*.c'` = 246；`DEFINE_SHOW_ATTRIBUTE` = 350 个 `.c`、725 处；`single_open` = 158 个 `.c`。抽查 3 个命中（`fs/seq_file.c` 本身、`fs/proc/...`、`drivers/...`）未逐一打开，**未抽查**，仅依赖 `rg` 命中。
- **7.0 现状**：`single_open` 内的分配改用 `kmalloc_obj`（`fs/seq_file.c:576`），属于全内核的 `kmalloc_obj` 迁移，不是 seq_file 自身变化。
- **业务类比**（猜想）：「大结果集分页导出」：业务只写「取第 n 项」和「格式化一项」，引擎管分页、重试、续传。对应报表导出、对账文件生成。
- **与其它形状的关系**：套在 02.1 的 `file_operations` 上；`DEFINE_SHOW_ATTRIBUTE` 是 02.1 的「宏填整表」变体。
- **置信度**：高。

### 02.6 映射应答 + 通用循环（iomap）

- **本质**：文件系统只回答「文件偏移区间 [pos, pos+len) 现在对应什么」，所有读写/回写/DIO/fiemap/seek 的循环、页缓存管理都在通用层。
- **骨架**：
  - `iomap_iter()` `fs/iomap/iter.c:61-115`：首次调 `iomap_begin`（`:110`），之后每一轮先调 `iomap_end`（`:80-87`），按 `iter->status`/`iter->len` 决定继续或结束。调用约定「必须在循环里调用，返回 ≤0 时不得再进循环体」（`iter.c:55-58` 注释）。
  - 调用侧统一写法 `while ((ret = iomap_iter(&iter, ops)) > 0) iter.status = <body>`：`fs/iomap/buffered-io.c:600-601`，其他在 `direct-io.c:795`、`fiemap.c:76,110`、`seek.c:45,91`、`swapfile.c:166` 等。
  - `struct iomap_iter` `include/linux/iomap.h:241-253`。
- **槽位**：`struct iomap_ops` 两个函数（`iomap.h:206-239`）；映射类型 `IOMAP_HOLE/DELALLOC/MAPPED/UNWRITTEN/INLINE`（`iomap.h:29-33`）和标志位（`IOMAP_F_NEW`、`IOMAP_F_DIRTY`、`IOMAP_F_SHARED`…）。
  ```c
  const struct iomap_ops ext4_iomap_ops = {       /* fs/ext4/inode.c:3837 */
  	.iomap_begin		= ext4_iomap_begin,    /* 没有 iomap_end */
  };
  const struct iomap_ops ext2_iomap_ops = {       /* fs/ext2/inode.c:889 */
  	.iomap_begin		= ext2_iomap_begin,
  	.iomap_end		= ext2_iomap_end,
  };
  ```
- **不变式**：
  1. `iomap_begin` 返回「已有映射，或为 pos 起最多 length 预留空间，只要能表达为单个映射」，实际长度写在 `iomap->length`（`iomap.h:207-211` 注释）。
  2. `iomap_end` 可空（`iter.c:80` 判空），用于提交/回收预留；`written` 可为 0。
  3. 循环体不得自行推进 `pos`，必须通过 `iomap_iter_advance`（声明 `iomap.h:255`）；`iter->status > 0` 触发 `WARN_ON_ONCE`（`iter.c:90`，「旧返回语义」）。
  4. COW 通过 `srcmap` 表达（`iomap_length_trim` 同时 min 两个映射，`iomap.h:263-273`）。
  5. 映射可失效：`validity_cookie`（`operations.rst:117-122` grep 命中，未通读）。
- **强制手段**：`WARN_ON_ONCE`（上述）；tracepoint `trace_iomap_iter`（`iter.c:68`）；类型；`Documentation/filesystems/iomap/{design,operations,porting}.rst`。
- **典型实现者**：ext2（`fs/ext2/inode.c:889`）、ext4（`:3837`）、XFS、btrfs（`direct-io.c`）、erofs、f2fs、gfs2、zonefs、FUSE、ntfs3、hpfs。
- **复现计数**：`rg -l 'struct iomap_ops' --glob '*.c'` 命中的目录：`fs/{btrfs,erofs,ext2,ext4,f2fs,fuse,gfs2,hpfs,iomap,ntfs3,xfs,zonefs}` 与 `block/fops.c`、`fs/dax.c`、`fs/remap_range.c`（另有 `arch/parisc/lib/iomap.c`、`tools/.../iomap.c` 是同名误匹配，已排除）。抽查 ext2、ext4、zonefs 都是真实实现。
- **7.0 现状**：`iomap_iter` 的 `status` 语义已经改成「0 或负错误码」，用 `iomap_iter_advance` 显式推进（`iter.c:90` 的 WARN）；`iomap_iter` 新增 `fbatch`、`iter_start_pos` 字段（`iomap.h:241-253`），说明接口仍在演进。
- **业务类比**（猜想）：「按区间的批处理引擎」：业务只回答「这一段在哪、是什么状态」，引擎持有分段循环、重试、提交/回收。对应结算分批、账单分段、库存分库区间。
- **与其它形状的关系**：是 02.1 `address_space_operations` 的替代件（把 `read_folio/writepages` 一类槽位变成「一个映射函数 + 通用库」）；`kiocb`/`iov_iter` 在 DIO 里同时承载同步和异步（见种子 18）。
- **置信度**：高。

### 02.7 日志事务句柄 + 积分预留（jbd2 handle）

- **本质**：改动磁盘元数据前先向日志「申请 N 个块的写入额度」，拿到句柄，所有元数据修改都通过句柄记账，操作结束时 `stop`；额度超限、日志中止由句柄状态统一传播。
- **骨架**：
  - `jbd2_journal_start/stop/extend/restart`：`include/linux/jbd2.h:1503-1525`。
  - `struct jbd2_journal_handle`：`h_total_credits`、`h_revoke_credits`、`h_ref`、`h_sync`、`h_aborted`、`h_type`、`h_line_no`：`jbd2.h:476-500`。
  - 嵌套：`jbd2__journal_start` 如果当前线程已有 handle，则只 `h_ref++` 返回同一个：`fs/jbd2/transaction.c:466-480`。
  - 无日志返回 `-EROFS`：`transaction.c:473-474`。
- **槽位**：ext4 在调用方：「事务类型 + 预估块数」：
  ```c
  /* fs/ext4/namei.c:3167-3172 */
  handle = ext4_journal_start(dir, EXT4_HT_DIR, EXT4_DATA_TRANS_BLOCKS(dir->i_sb));
  if (IS_ERR(handle)) { retval = PTR_ERR(handle); handle = NULL; goto end_rmdir; }
  ```
  宏族：`ext4_journal_start`、`_sb`、`_with_reserve`、`_with_revoke`、`ext4_journal_stop`、`ext4_journal_extend/restart`：`fs/ext4/ext4_jbd2.h:221-267`；事务类型枚举 `EXT4_HT_MISC … EXT4_HT_EXT_CONVERT`：`ext4_jbd2.h:111-123`；预估常量 `EXT4_DATA_TRANS_BLOCKS` 等：`ext4_jbd2.h:48,84`。
- **不变式**：
  1. 额度必须事先估计，用 `EXT4_*_TRANS_BLOCKS` 常量表达。
  2. 元数据缓冲区要先 `ext4_journal_get_write_access` 再改再 `ext4_handle_dirty_metadata`（`ext4_jbd2.h:167-178`，宏自动带 `__func__`/`__LINE__` 用于统计）。
  3. 不能在不同事务嵌套持有不同日志（`J_ASSERT(handle->h_transaction->t_journal == journal)`：`transaction.c:477`）。
  4. 撤销记录（revoke）有独立额度，有 `WARN_ON_ONCE` 检查（`transaction.c:717-718`）。
  5. 无日志模式下 handle 是小整数（`ext4_handle_valid()`：`ext4_jbd2.h:195-200`，`EXT4_NOJOURNAL_MAX_REF_COUNT`），调用方统一用 `ext4_handle_*` 封装，不判空。
  6. `IS_DIRSYNC(dir)` 时在 stop 前调 `ext4_handle_sync(handle)`（`namei.c:3175-3176`）。
- **强制手段**：`J_ASSERT`/`WARN_ON`（`transaction.c` 至少 39、100、166、477、548、586、595、703、717 处）；统计字段 `h_type/h_line_no` 可事后用 tracepoint 核查；评审。额度估计错误只有运行时才暴露。
- **典型实现者**：ext4（`fs/ext4/ext4_jbd2.h`、`namei.c`、`inode.c`）、ocfs2（`fs/ocfs2/journal.c`）。
- **复现计数**：`rg -c 'jbd2_journal_start|jbd2_journal_stop' --glob '*.c'` 求和 36/9 个文件；其中独立文件系统只有 ext4 和 ocfs2 两家（加 jbd2 本身）。ext4 内 `ext4_journal_start|stop` 170 处。**独立子系统数不足 3**——作为「事务句柄 + 额度」概念，XFS（`xfs_trans`）和 btrfs（`btrfs_trans_handle`）有同构设计，但按任务边界本分区没读；因此这里标「中高」。
- **7.0 现状**：额度之外加入了 revoke 额度（`h_revoke_credits`），并保留 `h_rsv_handle` 做预留句柄（`transaction.c:586-620`）。
- **业务类比**（猜想）：「带额度的事务」：对外部副作用设置预算（API 调用数、行锁数、记账分录数）在开始前申报，超出即 WARN 或失败。填 z00 的空白「配额与背压」「跨步骤补偿」：把「预估值」做成显式声明而不是运行时发现。
- **与其它形状的关系**：和 02.6（iomap_end 提交/回收预留）同属「预留 → 使用 → 回收」；和 02.3 的「先预留、后发布」同构。
- **置信度**：中高。

### 02.8 特性位三分法（COMPAT / RO_COMPAT / INCOMPAT）

- **本质**：磁盘格式的每个新特性登记在三个位图之一，决定「旧内核遇到它怎么办」：忽略、只读挂载、拒绝挂载。
- **骨架**：
  - 三组位定义：`EXT4_FEATURE_COMPAT_*` `fs/ext4/ext4.h:2073-2089`、`RO_COMPAT_*` `:2091-2110`、`INCOMPAT_*` `:2113-2128`。
  - 访问器宏族：`EXT4_FEATURE_COMPAT_FUNCS/RO_COMPAT_FUNCS/INCOMPAT_FUNCS(name, flagname)` `ext4.h:2132,2150,2168`，生成 `ext4_has_feature_<name>`、`ext4_set_feature_<name>`、`ext4_clear_feature_<name>`。一行声明例：`EXT4_FEATURE_INCOMPAT_FUNCS(extents, EXTENTS)` `ext4.h:2217`。
  - 「已知位集合」：`EXT4_FEATURE_{COMPAT,RO_COMPAT,INCOMPAT}_SUPP`：`ext4.h:2244-2272`；`EXTN_FEATURE_FUNCS(ver)` 生成 `ext4_has_unknown_ext<ver>_{compat,ro_compat,incompat}_features`：`ext4.h:2273-2290`。
  - 挂载判定：`ext4_feature_set_ok(sb, readonly)` `fs/ext4/super.c:3611-3652`。
- **槽位**：新增一个特性 = 一行位定义 + 一行 `*_FUNCS` + 把位并入 `_SUPP` 掩码。
- **不变式**：
  1. 未知 INCOMPAT 位：拒绝挂载（`super.c:3612-3619`）。
  2. 未知 RO_COMPAT 位：仅在 RW 挂载时拒绝；RO 挂载放行（`super.c:3633-3644`，在 `if (readonly) return 1;` 之后才检查）。
  3. 未知 COMPAT 位：不检查。证据是反向的：`rg -n 'ext4_has_unknown_ext4_compat' fs/ext4` 无命中（宏生成了该函数，但 ext4 内没有调用）。
  4. 特性之间的依赖在挂载时单独校验（例如 `bigalloc` 必须有 `extents`，`super.c:3646-3650`）。
- **强制手段**：宏生成的访问器避免位掩码手写；`_SUPP` 掩码；挂载时校验；没有编译期检查「新位是否并入 `_SUPP`」。
- **典型实现者**：ext4（本分区）；ext2/ext3 共享同样宏族（`EXTN_FEATURE_FUNCS(2)` `ext4.h:2290`）。
- **复现计数**：`rg -c 'EXT4_FEATURE_[A-Z_]*_FUNCS(' fs/ext4/ext4.h` = 43（每个特性一行）。**独立子系统计数不足**：XFS（`xfs_sb_has_*_feature`）、btrfs（`incompat/compat_ro` 三分）、f2fs 有同构设计，本分区未核查，不能凭记忆给数。
- **7.0 现状**：已有 `ORPHAN_FILE`、`ORPHAN_PRESENT`、`FAST_COMMIT`（`ext4.h:2087-2110`）等较新位。
- **业务类比**（猜想）：「对外接口/数据格式的版本演进」：给每个新字段登记一个「忽略即可 / 只读 / 必须拒绝」等级，旧版本处理未知字段时有唯一答案。对应 z00 空白「对外接口的版本演进」，并且可以放在启动/握手阶段统一判定。
- **与其它形状的关系**：与 02.2 的 `parameters` 表同属「在挂载点 gate」；与 02.15 的 `mandatory/recommended` 分级对偶（一个面向磁盘格式，一个面向 API）。
- **置信度**：中。写成形状规格前需要在 xfs/btrfs/f2fs 补三个独立证据。

### 02.9 乐观快路径 + 逐级回退（RCU-walk → ref-walk → REVAL）

- **本质**：路径解析先用无锁的 RCU 模式乐观前进，任何不能在 RCU 模式完成的事就返回 `-ECHILD`；调用者降级到引用计数模式重试，仍可能 `-ESTALE` 再强制 `LOOKUP_REVAL`。
- **骨架**：
  - 三级重试：`fs/namei.c:4864-4871`（`do_filp_open`）：
    ```c
    filp = path_openat(&nd, op, flags | LOOKUP_RCU);
    if (unlikely(filp == ERR_PTR(-ECHILD)))
    	filp = path_openat(&nd, op, flags);
    if (unlikely(filp == ERR_PTR(-ESTALE)))
    	filp = path_openat(&nd, op, flags | LOOKUP_REVAL);
    ```
  - 降级函数：`try_to_unlazy` `namei.c:930-957`、`try_to_unlazy_next` `:971`。
  - dcache 查找双路径：`lookup_fast` `namei.c:1849-1877`，RCU 分支 `__d_lookup_rcu`，失败 `-ECHILD`，非 RCU 分支 `__d_lookup`。
  - `d_revalidate` 调用门：`namei.c:1026-1032`，仅当 `DCACHE_OP_REVALIDATE` 位设置才调用，否则返回 1。
  - `dentry_operations` 标志化：`fs/dcache.c:1895-1932`。
  - 负项缓存：`DCACHE_MISS_TYPE` 是 negative dentry `include/linux/dcache.h:215`，`d_is_negative` `:464`。
- **槽位**：`d_revalidate(dir, name, dentry, flags)`：返回 >0 有效，0 无效，<0 错误；`flags & LOOKUP_RCU` 时不得阻塞，需要阻塞时返回 `-ECHILD`。locking.rst 表中 `d_revalidate` 的 rcu-walk 列为 `maybe`、`may block` 列为 `yes (ref-walk)`（`locking.rst:41-56`）。
- **不变式**：
  1. RCU 模式下回调不得睡眠，不得改写 dentry。
  2. 失败只能用 `-ECHILD` 表示「请降级」，其它负值是硬错误：`namei.c:1962-1970`（`if (err != -ECHILD) // hard error`）。
  3. 解除 RCU 的唯一入口是 `try_to_unlazy*`，之后不得再碰 RCU 保护的数据（`namei.c:920-928` 注释）。
  4. `d_revalidate` 返回 0 时 core 负责 `d_invalidate`（`namei.c:1881`）。
- **强制手段**：`VFS_BUG_ON(!(nd->flags & LOOKUP_RCU))`（`namei.c:934`）；`locking.rst` 的 rcu-walk 列；sparse 的 `__rcu`；lockdep（RCU 临界区睡眠）；没有专门静态检查保证回调在 RCU 模式下不阻塞。
- **典型实现者**：`fs/nfs/dir.c`、`fs/fuse/dir.c`、`fs/overlayfs/super.c`、`fs/kernfs/dir.c`、`fs/proc/base.c`（均出现 `LOOKUP_RCU`）。
- **复现计数**：`rg -l 'LOOKUP_RCU' --glob 'fs/**/*.c'` = 25 个文件；`rg -l 'd_revalidate' --glob '*.c'` = 36；`ECHILD` 出现在 68 个 `fs/**/*.c`。抽查 `fs/fuse/dir.c`、`fs/nfs/dir.c`、`fs/proc/fd.c` 确实在 d_revalidate 里处理 `LOOKUP_RCU`。
- **7.0 现状**：`d_revalidate` 签名为 `(struct inode *dir, const struct qstr *name, struct dentry *, unsigned int)`（`dcache.h:151-152`），比旧版多了 dir 和 name；`d_set_d_op` 不再导出（`porting.rst:1267-1273`），`d_op` 一般在挂载时统一设。
- **业务类比**（猜想）：「缓存/快路径先行、不确定即回退」：先无锁读本地缓存，任何不确定（版本号不一致、需要远程校验）返回特殊值让调用者用慢路径重来；最后一级强制刷新。填的是 z00 里没有的「回退/降级策略」。
- **与其它形状的关系**：槽位属于 02.1 的 dentry 表；锁语义在 02.15 的表中声明。
- **置信度**：高。

### 02.10 等待队列订阅式就绪通知（poll_wait + 回调）

- **本质**：被观察对象不知道谁在观察，只提供 `poll` 方法返回当前就绪掩码，并在 `poll_wait` 里把「订阅者的等待项」挂到自己的等待队列上；对象状态变化时 `wake_up`，订阅者的回调把自己放进就绪链表。
- **骨架**：
  - `poll_wait` 只调用 `p->_qproc`（`include/linux/poll.h:42-52`），`vfs_poll` 在 `f_op->poll` 为 NULL 时返回 `DEFAULT_POLLMASK`（`poll.h:78-83`）。
  - epoll 注册：`ep_ptable_queue_proc` `fs/eventpoll.c:1362`，里面 `init_waitqueue_func_entry(&pwq->wait, ep_poll_callback)`（`:1378`）、`add_wait_queue` 或 `add_wait_queue_exclusive`（`:1382-1384`）；`ep_insert` 里 `init_poll_funcptr(&epq.pt, ep_ptable_queue_proc)`（`:1643`）。
  - 就绪回调 `ep_poll_callback` `eventpoll.c:1251`：把 `epi` 放入 `ep->rdllist`（`:1296`），如果正在遍历则先放入 `ep->ovflist`（`:1288-1291`）。
- **槽位**：对象实现 `poll`（`file_operations.poll`），内容固定三步：
  ```c
  poll_wait(file, &obj->wq, wait);       /* 登记，不睡眠 */
  return <当前就绪掩码>;                 /* 立即返回 */
  /* 状态变化处：wake_up_interruptible_poll(&obj->wq, EPOLLIN) */
  ```
  （这是 `poll_wait` 的使用形态，片段不是某个文件的原文，仅描述 `poll.h:42-52` 的约定。）
- **不变式**：
  1. `poll` 不阻塞，只登记和查询。
  2. 状态变化的写者必须对同一个等待队列头 `wake_up`，否则订阅者永不被唤醒。
  3. 唤醒回调在持有等待队列锁的上下文里运行，不能睡眠（`eventpoll.c:629-653` 关于锁嵌套的注释）。
  4. 就绪链表遍历期间的新事件进 `ovflist`，避免丢事件（`eventpoll.c:740-749`、`:764-791`）。
  5. 内存屏障与 `wq_has_sleeper` 配对（`poll.h:46-50` 注释）。
- **强制手段**：类型；lockdep（`spin_lock_irqsave_nested`）；注释；没有机器检查「改变就绪状态的路径必须 wake_up」。
- **典型实现者**：`fs/eventfd.c`、`fs/pipe.c`、`fs/timerfd.c`、`fs/eventpoll.c`（自己也可被 poll，`eventpoll.c:988`）。
- **复现计数**：`rg -c 'poll_wait\(' --glob '*.c'` 求和 294/480 个文件；`\.poll\s*=` 512/588 个文件（计数含 drivers）；抽查 `fs/eventpoll.c:988`、`fs/pipe.c`、`fs/timerfd.c` 均为真实 `poll_wait`。
- **7.0 现状**：`EPOLLEXCLUSIVE` 等位仍在（`eventpoll.c:86-91`）；io_uring 的 poll 复用同一 `poll_wait` 契约（本分区未读）。
- **业务类比**（猜想）：「事件订阅 + 就绪队列」：业务对象只提供「当前状态」和「状态变化通知点」，订阅者自带回调。对应风控规则订阅账户状态、对账系统订阅交易。
- **与其它形状的关系**：消费 02.4 的 fd；与 02.11（fsnotify）是两种订阅模型（拉式就绪 vs. 推式事件）。
- **置信度**：高。

### 02.11 事件掩码 + group/mark 订阅（fsnotify）

- **本质**：core 在 VFS 单点发出「发生了什么（掩码）+ 在哪个对象上」，各后端（inotify、fanotify、dnotify、audit、nfsd）通过一个 group 对象和挂在 inode/sb/mount 上的 mark 来声明自己关心的掩码。
- **骨架**：
  - 事件位：`FS_ACCESS`…`FS_RENAME`，`include/linux/fsnotify_backend.h:31-77`。
  - 总入口 `fsnotify()` `fs/notify/fsnotify.c:492`；`send_to_group` `:331` 把事件按 mark 的掩码过滤后送给 group。
  - 单点发射：`vfs_read` 成功后 `fsnotify_access(file)`（`fs/read_write.c:536,578`），`vfs_write` 后 `fsnotify_modify(file)`（`:625,692`）；内联封装 `include/linux/fsnotify.h:423-434`。文件系统不需要自己发事件。
  - group 分配：`fsnotify_alloc_group` `fs/notify/group.c:145`；mark：`fsnotify_init_mark`/`fsnotify_add_mark` `fs/notify/mark.c:1080,949`。
- **槽位**：`struct fsnotify_ops`（`fsnotify_backend.h:172-185`）：`handle_event`、`handle_inode_event`、`free_group_priv`、`freeing_mark`、`free_event`、`free_mark`。
- **不变式**：
  1. 简单后端只实现 `handle_inode_event`；缺失时 core 发出 `WARN_ON_ONCE(!ops->handle_inode_event)` 并丢弃（`fsnotify.c:258-259`）。
  2. 事件到达前 core 先用 `mask & mark->mask & ALL_FSNOTIFY_EVENTS` 过滤（`fsnotify.c:268-270`），后端不会收到未订阅事件。
  3. 有两个以上 mark 时按 group 优先级从高到低（`enum fsnotify_group_prio` `fsnotify_backend.h:200` 处的注释）。
  4. `freeing_mark` 要求持有引用并在函数里释放（`fsnotify_backend.h:165-170` 注释）。
- **强制手段**：类型；`WARN_ON_ONCE`；`FS_*` 位集中定义；`FS_DISALLOW_NOTIFY_PERM`（`fs.h:2278`，`file_system_type` 标志）可由文件系统禁用 fanotify 权限事件。
- **典型实现者**：`fs/notify/inotify/inotify_fsnotify.c:203`、`fs/notify/fanotify/fanotify.c:1113`、`fs/notify/dnotify/dnotify.c:139`、`kernel/audit_watch.c:492`、`fs/nfsd/filecache.c:770`。
- **复现计数**：`rg -n 'struct fsnotify_ops' --glob '*.c'` 得 7 个实现（audit_fsnotify、dnotify、fanotify、inotify、audit_tree、nfsd、audit_watch），横跨 fs/、kernel/audit、nfsd 三个子系统；`fsnotify_(access|modify|open|create|unlink)\(` 60 处/20 个 `.c`（调用点集中）。
- **7.0 现状**：已有 `FS_PRE_ACCESS`（`fsnotify_backend.h:60`）与 `FS_MNT_ATTACH/DETACH`（`:62-64`）等新事件；`FS_DIR_MODIFY` 被保留为废弃位（`:58`）。
- **业务类比**（猜想）：「领域事件总线」：核心流程只在固定点发出事件，订阅者用掩码声明关心的类型，核心不依赖订阅者。对应订单状态变更通知、审计、风控旁路订阅。
- **与其它形状的关系**：与 02.10 互补；事件发射点由 02.1 的 `vfs_*` 通用入口持有，因此对 ops 表实现者透明。
- **置信度**：高。

### 02.12 缓冲区所有权 ops（pipe_buf_operations）

- **本质**：管道缓冲区里的页可能是匿名页、页缓存页或用户页；每一类用一张 ops 表声明「怎么确认内容、怎么释放、能否被偷走、怎么加引用」。
- **骨架**：`include/linux/pipe_fs_i.h:122-151` 定义四个回调，并说明嵌套关系「`->try_steal()` must be called on a confirmed buffer」（`:113-120`）。core 的包装在 `pipe_fs_i.h:256-300`：`pipe_buf_get`、`pipe_buf_release`、`pipe_buf_confirm`、`pipe_buf_try_steal`。
- **槽位**：四张表：`anon_pipe_buf_ops` `fs/pipe.c:223`、`page_cache_pipe_buf_ops` `fs/splice.c:155`、`user_page_pipe_buf_ops` `:172`、`default_pipe_buf_ops` `:401`、`nosteal_pipe_buf_ops` `:408`。
- **不变式**：各槽位 NULL 语义不同（这是 02.1 NULL 四分法的又一例）：
  1. `confirm` NULL ⇒ 返回 0，视为良好（`pipe_fs_i.h:284-286`）。
  2. `try_steal` NULL ⇒ 返回 false，视为不可偷（`pipe_fs_i.h:297-299`）。
  3. `release`、`get` 没有判空，是必填（`pipe_fs_i.h:259,273`）。
  4. `release` 先把 `buf->ops` 置 NULL 再调用，防止重入使用（`pipe_fs_i.h:270-273`）。
- **强制手段**：类型、包装函数、`__must_check`（`pipe_buf_get` 带 `__must_check`，`:256`）。
- **典型实现者**：`fs/pipe.c:223`、`fs/splice.c:155`、`mm/shmem.c`。
- **复现计数**：`rg -c 'pipe_buf_operations' --glob '*.c'` 求和 10/6 个文件（pipe、splice、shmem、watch_queue、trace、smc_rx）。独立子系统 5 个，但每个只有 1–2 张表，属「同一接口的多个实现」，不是「同一骨架的多个使用者」，因此只算中。
- **业务类比**（猜想）：「资源所有权转移」：附件/凭证在系统之间流转时，用 ops 声明是否可转移、确认、释放。
- **与其它形状的关系**：是 02.1 的 NULL 四分法的第二个示范；与 `kiocb` 一起属于「描述对象 + 完成回调」（`ki_complete` 为 NULL 即同步，`fs.h:398-400`）。
- **置信度**：中。

### 02.13 堆叠委托（overlayfs：写前 copy-up）

- **本质**：overlayfs 的每个会修改文件的 VFS 操作都遵循固定序列：校验 → `ovl_copy_up`（保证 upper 存在）→ `ovl_want_write` → 以 overlay 凭证在 upper 上调用真实 VFS 函数 → 同步属性 → `ovl_drop_write`。
- **骨架**（实现者持有）：`ovl_copy_up`/`ovl_copy_up_with_data`（`fs/overlayfs/copy_up.c:1275-1280`、`ovl_copy_up_flags` `:1201`）；凭证作用域 `with_ovl_creds(sb)`（`fs/overlayfs/overlayfs.h:465-468`，基于 `EXTEND_CLASS`/`scoped_class`）。
- **槽位**：每个 ops 函数。例：`ovl_setattr`：
  ```c
  /* fs/overlayfs/inode.c:21-85 摘要 */
  err = setattr_prepare(&nop_mnt_idmap, dentry, attr);
  err = full_copy_up ? ovl_copy_up_with_data(dentry) : ovl_copy_up(dentry);
  ...
  err = ovl_want_write(dentry);
  inode_lock(upperdentry->d_inode);
  with_ovl_creds(dentry->d_sb) err = ovl_do_notify_change(ofs, upperdentry, attr);
  inode_unlock(upperdentry->d_inode);
  ovl_drop_write(dentry);
  ```
- **不变式**：先 copy-up 再 want_write；`ATTR_SIZE` 需要 data copy-up（`inode.c:33-36`）；`ATTR_OPEN` 必须清除（`inode.c:66-72` 注释解释为避免 fuse 误优化）；`ovl_want_write`/`ovl_drop_write` 配对（`inode.c:75,505,649` 等调用点）。
- **强制手段**：作用域 RAII（`with_ovl_creds`）；`WARN_ON`（如 `copy_up.c:1210-1211` 的 `WARN_ON(disconnected && d_is_dir(dentry))`）；评审。配对没有机器检查。
- **典型实现者**：overlayfs 自身。
- **复现计数**：`ovl_copy_up\b` 16 处。除 overlayfs 外，`fs/backing-file.c` 与 ecryptfs 也属于「转发到下层文件」，但本次未细读，未量化。**复现性不足**。
- **7.0 现状**：凭证覆盖改成了 RAII 作用域 `with_ovl_creds`（`fs/overlayfs/inode.c:80,159,320` 等）。
- **业务类比**（猜想）：「分层配置/租户覆盖」：读穿透到基线层，首次写入时把基线对象复制到租户层再改，所有写路径共享同一个「先复制」前置步骤。
- **与其它形状的关系**：叠在 02.1 ops 表上；与 02.14 一样是「ops 调用被转发」，但转发目标是另一个文件系统而不是用户态。
- **置信度**：中低，不建议单独产品化，作为 02.1 的实例保留。

### 02.14 消息翻译型文件系统（FUSE）

- **本质**：FUSE 把每个 VFS ops 调用打包成一个带 opcode 的请求对象，放入连接的输入队列，用户态服务读出并回复；核心状态机（等待、中断、forget、超时）由 core 持有。
- **骨架**：
  - 请求描述 `struct fuse_args{nodeid, opcode, in_args[4], out_args[2], force/noreply/...}`：`fs/fuse/fuse_i.h:329-349`。
  - 单一入口 `__fuse_simple_request` `fs/fuse/dev.c:663-693`：分配请求 → `fuse_args_to_req` → `__fuse_request_send` → 返回 `req->out.h.error`；包装 `fuse_simple_request` `fuse_i.h:1261`。
  - 传输层 vtable：`struct fuse_iqueue_ops`（`send_forget`、`send_interrupt`、`send_req`、`release`）`fuse_i.h:497-517`；`/dev/fuse` 实现 `fuse_dev_fiq_ops` `dev.c:409-413`；另有 `virtio_fs.c`、`dev_uring.c` 作为替换传输。
  - 协议版本：`FUSE_KERNEL_VERSION 7`、`FUSE_KERNEL_MINOR_VERSION 45`：`include/uapi/linux/fuse.h:275-278`；opcode 枚举 `enum fuse_opcode` `fuse.h:614-668`（约 52 个 `FUSE_*`，另有 `CUSE_INIT`）。
- **槽位**：FUSE 自己的 ops 表（如 `fuse_dir_inode_operations` `fs/fuse/dir.c:2400`）每一项只是「填 `fuse_args` + `fuse_simple_request`」：`fs/fuse/dir.c:426,574,1207` 等。
- **不变式**：
  1. 每个 ops 对应唯一 opcode，参数用 `in_args/out_args` 描述，不手写序列化。
  2. `force`、`noreply`、`nocreds` 是请求属性位，不是调用方自行处理（`fuse_i.h:335-337`）。
  3. 协议兼容通过 `fuse_adjust_compat(fc, args)`（`dev.c:688`）在发送时统一调整，ops 函数不管协议次版本。
  4. 连接断开统一返回 `-ENOTCONN`（`dev.c:402-405`）。
- **强制手段**：类型（`fuse_args`）、`WARN_ON`（`dev.c:681` `WARN_ON(args->nocreds)`）、`BUG_ON`（`dev.c:696` `BUG_ON(args->out_numargs == 0)`）、协议头文件为 uapi 单一来源。
- **典型实现者**：`fs/fuse/dir.c`、`fs/fuse/file.c`、`fs/fuse/inode.c`；CUSE（`fs/fuse/cuse.c:517,624` 复用 `fuse_dev_fiq_ops` 和 `fuse_dev_operations`）。
- **复现计数**：`rg -c 'fuse_simple_request|fuse_simple_background' fs/fuse` 求和 54。**本分区内只有 FUSE（及复用它的 CUSE/virtiofs）**；其他远端协议文件系统（nfs、9p、ceph、smb）属于同类但未读，不能凭记忆给数。
- **7.0 现状**：传输层已有 3 种（/dev/fuse、virtio-fs、io_uring）通过 `fuse_iqueue_ops` 切换；协议次版本 45。
- **业务类比**（猜想）：「同一个领域接口，用请求/应答消息对接外部实现」：接口方法被统一翻译为带 opcode 的消息，传输可替换（HTTP、MQ、gRPC），超时/中断/重试由框架持有。对应防腐层/外部服务适配。
- **与其它形状的关系**：叠在 02.1 上；opcode 枚举 + 版本号类似 02.8（协议演进）。
- **置信度**：中。

### 02.15 接口变更日志与回调上下文契约（porting.rst + locking.rst）

- **本质**：两份文档把「接口怎么变」和「每个回调在什么锁下被调用」写成结构化文本，作为文件系统作者的唯一参照。
- **骨架（porting.rst）**：文件头 `Changes since 2.5.0:`（`Documentation/filesystems/porting.rst:3`），后面是用 `---` 分隔的条目，每条以一个粗体等级词开头。全文 113 条分隔线、等级词计数：`mandatory` 98、`recommended` 12、`strongly recommended` 1、`highly recommended`（`:1276`）、`informational` 3，另有条目没有等级词（如 `:1249` `collect_mounts() ... are gone`）。命令：`grep -n '^\*\*[a-z ]*\*\*' porting.rst | awk ... | sort | uniq -c`。
- **骨架（locking.rst）**：见下面「回调上下文契约表」。
- **槽位**：作者修改接口时，必须同时：改所有内核内实例；在 porting.rst 追加一条带等级；在 locking.rst 更新表（`locking.rst:3-9` 明文要求：「if you change anything in prototypes or locking protocols - update this file」）。
- **不变式**：
  1. 等级语义：`mandatory` 表示不改就编译失败或运行错误；`recommended` 表示旧接口仍可用但将被淘汰；`informational` 只通知。例：「**recommended** … At some point that will become mandatory.」`porting.rst:18-46`。
  2. 条目是只追加的日志（文件头注释要求别人能 `diff(1)` 出修改）。
  3. 条目必须写明新旧签名和迁移方法（例如 `readlink_copy()` 4th argument，`porting.rst:1359-1363`）。
- **强制手段**：纯文档；真正的强制来自编译器（接口改签名使旧实现编译失败）和 `WARN`。**没有发现机器检查 porting.rst 与代码是否一致**，且 `locking.rst` 已有漂移：`locking.rst:77` 仍写 `permission` 带 4 个参数且列了 `truncate`，而 `include/linux/fs.h:2001-2045` 的 `permission` 只有 3 个参数且没有 `truncate`；`locking.rst:474` 的 `iopoll(kiocb, bool spin)` 与 `fs.h:1926` 起的 `iopoll(kiocb, io_comp_batch *, unsigned flags)` 不一致；`locking.rst:481` 的 `flush(struct file *)` 与 `fs.h` 的 `flush(struct file *, fl_owner_t)` 不一致。
- **典型实现者**：全部文件系统；这是文档形状。
- **复现计数**：`grep -c '^\*\*mandatory' porting.rst` = 98；`recommended` = 12。其它子系统是否有同类「变更日志」本分区未查（`Documentation/driver-api` 的类似物属别的分区）。
- **7.0 现状**：最新 5 条见「本分区特别问题的回答」第 2 问。
- **业务类比**（猜想）：「内部 SDK/平台的升级公告 + 回调契约表」：每次接口变更追加一条带等级的条目，并且每个回调声明被调用时的事务/锁/线程上下文。对应 z00 空白「对外接口的版本演进」。
- **与其它形状的关系**：服务于 02.1 的全部 ops 表和 02.8。
- **置信度**：高（作为模式）；可强制性低——正好是产品化时要补的部分（把表变成可校验的声明）。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 五张 ops 表，NULL 槽位 core 有默认行为 | 证实（修正：NULL 处理有四种，不止「默认」） | `include/linux/fs.h:1926,2001,403`、`include/linux/dcache.h:151`、`fs/open.c:954-962`、`fs/attr.c:555-558` | 详见特别问题 1。`super_operations` 的定义在 `fs.h` 的更后位置，本次只看了实例 `fs/ext4/super.c:1651` |
| 2 库而非框架：generic_file_*、simple_* | 证实 | `fs/ext4/file.c:967`（`iter_file_splice_write`）、`fs/libfs.c:231,674`；219 处引用/109 个文件 | 但 ext4 的 `read_iter/write_iter` 是自写，通用实现主要用在 splice、dir ops、statfs 等 |
| 3 fs_context_operations + fs_parameter_spec + fs_parse | 证实（旧 API 已移除） | `fs_context.h:115`、`fs_parser.h:116-141`、`fs/fs_parser.c:104`、`fs/ext4/super.c:1751` | `.mount` 0 命中；`file_system_type` 无 `.mount`（`fs.h:2271-2290`） |
| 4 seq_file 游标协议 | 证实 | `seq_file.h:31-36,176,206`、`seq_file.c:107-136` | `DEFINE_SHOW_ATTRIBUTE` 350 个文件 |
| 5 iomap：只答映射，通用代码持有循环 | 证实 | `iomap.h:206,241`、`iter.c:61-115` | `iomap_end` 可空（ext4 不实现）；循环写法固定 |
| 6 jbd2 handle + credits；ext4_journal_start | 证实 | `jbd2.h:1503-1525,476`、`ext4_jbd2.h:221-247` | 额外发现 revoke credits、`h_rsv_handle`、嵌套 `h_ref++` |
| 7 特性位三分法 | 部分证实 | `ext4.h:2073-2128`、`ext4_feature_set_ok` `super.c:3611-3652` | 三分成立；未知位处置：INCOMPAT 拒绝、RO_COMPAT 仅 RW 拒绝、COMPAT 在 ext4 内无检查（`rg 'ext4_has_unknown_ext4_compat' fs/ext4` 0 命中）。复现性（≥3 子系统）本区未验证 |
| 8 fd 表两段式；`CLASS(fd, f)`；FD_PREPARE | 证实，且 7.0 有 FD_PREPARE | `file.h:83,142-253`、`file.c:680-702,1295-1325` | `FD_PREPARE/FD_ADD/fd_publish` 是 7.0 的新写法；旧 `fd_install` 仍 90 处 |
| 9 anon_inode_getfd 使用者含 pidfd | 部分证实 | `fs/anon_inodes.c:283,304`、eventfd/timerfd/signalfd/epoll/inotify/fanotify/uffd | pidfd 不通过 anon_inode：`kernel/pid.c:667` 调 `pidfd_prepare`，`fs/pidfs.c:1087` 是独立文件系统；`anon_inode_getfd` 内部已改用 `FD_ADD` |
| 10 epoll：poll_wait + 回调 + 就绪链表 | 证实 | `poll.h:42-52`、`eventpoll.c:1251,1362-1384,1296,1288` | 还有 `ovflist` 暂存链表，种子里没提 |
| 11 dcache：负项 + d_revalidate；RCU 快路径回退 | 证实 | `namei.c:1026-1032,1849-1877,4864-4871`、`dcache.h:215` | 实际是三级：RCU → ref-walk → LOOKUP_REVAL（`-ESTALE`） |
| 12 write_begin/write_end 成对，脏页延迟回写 | 证实（签名已变） | `fs.h:403-416`（`write_begin(const struct kiocb *, ...)`）、`mm/filemap.c:4324,4345` | 7.0 的 `write_begin` 第一个参数是 `const struct kiocb *`（旧为 `struct file *`）；`locking.rst:278-281` 的表说 write_begin 锁 folio、write_end 解锁；回写部分只看了 `mm/page-writeback.c:2574-2578` 的 NULL 处理，未细读 |
| 13 overlayfs lower/upper copy-up | 证实 | `copy_up.c:1201`、`inode.c:21-85` | 单一实现，复现性不足 |
| 14 FUSE 请求队列、opcode | 证实 | `dev.c:663-693`、`fuse_i.h:329,497`、`fuse.h:614` | 传输层可替换（virtio-fs、io_uring） |
| 15 inode_permission、may_open；mnt_want_write/drop_write 成对 | 部分证实 | `namei.c:612-656`、`namei.c:4216-4260`、`mount.h:71-74` | `inode_permission` 是 DAC → `sb_permission` → devcgroup → LSM 的固定顺序（`namei.c:623-656`）。`mnt_want_write` 本区计数 132 处/34 文件，`mnt_drop_write` 34 处/13 文件（`rg -c` 求和口径不同，**不是**简单配对计数），没有看到 `DEFINE_CLASS` 封装，配对仍靠手写与评审 |
| 16 fsnotify 掩码 + group/mark | 证实 | `fsnotify_backend.h:31-77,172`、`fsnotify.c:492` | 事件发射点在 `vfs_read/vfs_write` 等 core 函数里 |
| 17 pipe_buf_operations 四回调 | 证实 | `pipe_fs_i.h:122-151` | `confirm` NULL 视为良好，`try_steal` NULL 视为不可偷 |
| 18 kiocb + iov_iter；ki_complete 完成回调 | 证实 | `fs.h:381-396`、`is_sync_kiocb` `fs.h:398-400`、`fs/aio.c:1514`、`fs/direct-io.c:314` | 同步/异步靠 `ki_complete == NULL` 区分；`rg -c ki_complete` 59 处/27 个文件 |

## 种子之外的发现

1. **「ops 存在性 → 能力位」的一次性推导**（建议命名：Capability Derivation）。`fs/open.c:954-962` 在 open 时把 `f_op->read/read_iter`、`llseek`、`a_ops->direct_IO` 的存在性折算成 `FMODE_CAN_READ/WRITE/LSEEK/ODIRECT`；`fs/dcache.c:1895-1932` 把 `dentry_operations` 的存在性折算成 `DCACHE_OP_*`。之后热路径只测位。`file_operations.fop_flags`（`fs.h:1973` 起的 `FOP_*` 宏）是反向做法：由实现者显式声明能力。这个模式可迁移，业务里就是「在启动期把 handler 的实现情况折算成能力位」。
2. **默认拒绝的迁移**：`setlease` 以前 NULL 等于「用通用实现」，现在 NULL 等于 `-EINVAL`，要支持必须显式 `.setlease = generic_setlease`（`porting.rst:1339-1343`，调用点 `fs/locks.c:2030-2031`）。`mmap` → `mmap_prepare` 同时有「二选一」的 `WARN_ON_ONCE` 守卫（`fs.h:2047-2053`）。这是「接口演进期的双钩共存 + 互斥断言」模式。
3. **回调上下文契约表**（locking.rst）。见下面问题 3，这是一种可机读化的声明形态。
4. **传输层 vtable 嵌在 ops 之下**：FUSE 的 `fuse_iqueue_ops`（`fuse_i.h:497-517`）让同一套上层 ops 可跑在三种传输上。
5. **lockdep 类按文件系统类型隔离**：`struct file_system_type` 内含 `s_lock_key`、`s_umount_key`、`s_vfs_rename_key`、`i_lock_key`、`i_mutex_key`、`invalidate_lock_key` 等（`fs.h:2291-2293` 起），使锁依赖分析不会跨文件系统污染。属于强制手段而非形状。
6. **RAII 作用域类在 VFS 全面使用**：`CLASS(fd, ...)`、`CLASS(filename, ...)`（`fs.h:2539`）、`DEFINE_FREE(putname, ...)`（`fs.h:2526`）、`with_ovl_creds`。适合作为产品化的「配对资源」手段。

## 本分区特别问题的回答

### 1. VFS ops 表里 NULL 槽位的处理方式

实际有四种，加一种「由使用者表驱动」的特例：

| 类型 | 含义 | 调用点举例 |
|---|---|---|
| A 回退到通用实现 | NULL 时 core 自己调默认函数 | `fs/attr.c:555-558`：`->setattr` NULL ⇒ `simple_setattr`；`fs/stat.c:210-218`：`->getattr` NULL ⇒ `generic_fillattr`；`fs/inode.c:346`：`alloc_inode` 在 `ops->alloc_inode` 为 NULL 时走默认分配；`fs/namei.c:577-578`：`->permission` NULL ⇒ 走通用权限检查；`pipe_fs_i.h:284-286`：`confirm` NULL ⇒ 返回 0；`mm/migrate.c:1103-1111`：`migrate_folio` 有则调用，否则走后面的 fallback 分支 |
| B 返回错误码（不同槽位用不同 errno） | NULL 表示「不支持」 | `fs/namei.c:5459`：`unlink` NULL ⇒ `-EPERM`（`:5325` `rmdir` 同）；`fs/namei.c:4172-4173`：`create` NULL ⇒ `-EACCES`，并带注释 "shouldn't it be ENOSYS?"；`fs/statfs.c:59-60`：`statfs` NULL ⇒ `-ENOSYS`；`fs/ioctl.c:48`：`unlocked_ioctl` NULL ⇒ 错误；`fs/inode.c:2049-2050`：`bmap` NULL ⇒ `-EINVAL`；`fs/read_write.c:576`：`read` 和 `read_iter` 都 NULL ⇒ `-EINVAL` |
| C 必填（不判空，直接调用） | NULL 会 oops，所以由文件系统/注册路径保证非空 | `fs/super.c:1754`：`fc->ops->get_tree(fc)` 无判空；`include/linux/pipe_fs_i.h:259,273`：`get`、`release` 无判空；`fs/read_write.c:389-391`：`vfs_llseek` 直接调 `f_op->llseek`，但前面用 `FMODE_LSEEK` 位保护（见 D） |
| D 把「是否存在」折算成能力位 | 判空只做一次，热路径测位 | `fs/open.c:954-962`：`FMODE_CAN_READ/WRITE`，`llseek` 为 NULL 则清除 `FMODE_LSEEK`，`vfs_llseek` 在 `fs/read_write.c:389-391` 检查位返回 `-ESPIPE`；`fs/dcache.c:1895-1932`、`fs/namei.c:1026-1032`：`DCACHE_OP_REVALIDATE` |
| E 返回「无事发生」的默认值 | NULL ⇒ 常量 | `include/linux/poll.h:78-83`：`poll` NULL ⇒ `DEFAULT_POLLMASK`；`mm/page-writeback.c:2574-2578`：`writepages` NULL ⇒ `ret = 0`（注释 "special files"）；`fs/fs_context.c:516-518`：`parse_monolithic` NULL ⇒ `generic_parse_monolithic`；`fs/iomap/iter.c:80`：`iomap_end` NULL ⇒ 跳过；`fs/open.c:945-950`：`->open` NULL ⇒ 跳过 |
| 特例：必须显式写 | NULL 是拒绝，要用要显式指定 | `setlease`：NULL ⇒ `-EINVAL`（`porting.rst:1339-1343`，`fs/locks.c:2030`） |

结论：同一个「NULL」在不同槽位含义不同，且文档（`vfs.rst`）按槽位逐个说明（`vfs.rst:1199,1292,1304` 等处写 "may be NULL"、"Default is NULL"）。作为形状的启示：产品化时应当给每个槽位显式标注属于 A/B/C/D/E 中的哪一类，而不是靠读调用点。

### 2. porting.rst 的分级和最新 5 条

- 格式：文件头 `Changes since 2.5.0:`（`porting.rst:3`），条目以 `---` 分隔，每条首行是 `**mandatory**`、`**recommended**`、`**informational**`、`**highly recommended**`（`:1276`）、`**strongly recommended**` 之一，个别条目无等级。无日期、无版本号，靠追加顺序表示新旧。全文：`mandatory` 98、`recommended` 12、`strongly recommended` 1、`highly recommended` 1、`informational` 3；也存在格式不一致，如 `** mandatory**`（等级词前带空格，`:1215` 附近）。
- 语义（从文本里归纳）：`mandatory` ⇒ 不改会编译失败或行为错误，必须按文中写法修改；`recommended` ⇒ 旧接口仍可用，「At some point that will become mandatory」（`:46`）。
- 最新 5 条（文件末尾）：
  1. `readlink_copy()` 现在要求第 4 个参数传入链接长度，该长度必须等于 `strlen()`；若字符串在 inode 生命周期内可访问，改用 `inode_set_cached_link()`（`porting.rst:1359-1363`，mandatory）。
  2. `do_renameat2()`、`do_linkat()` 等 7 个「消耗」文件名引用的函数被删除，替换为不消耗的 `filename_renameat2()` 等，调用者负责释放文件名（`porting.rst:1348-1357`，mandatory）。
  3. `->setlease()` 必须显式设置；NULL 时内核对设置租约的请求返回 `-EINVAL`；想用内核通用实现就设 `generic_setlease()`（`porting.rst:1339-1345`，mandatory）。
  4. `kill_litter_super()` 已删除，改用 `DCACHE_PERSISTENT`（`porting.rst:1332-1334`，mandatory）。
  5. `vfs_mkdir()` 现在返回 dentry；若与传入 dentry 不同（含 `IS_ERR`），原 dentry 被 `dput`；出错时同时解锁父目录，返回值可直接传给 `end_creating()`（`porting.rst:1319-1327`，mandatory）。
  （紧邻的还有 `mmap` → `mmap_prepare` 的 `highly recommended`，`:1276-1293`，以及函数改名条目 `:1295-1304`、`vfs_parse_fs_string` 去掉长度参数 `:1307-1317`。）

### 3. locking.rst 的回调上下文契约表

- 格式：每个 ops 表一节，节标题是表名加 `=====` 下划线；先给 `prototypes::`（代码块列出原型），再给 `locking rules:`（RST 简单表格，列头是被持有的锁或上下文属性，行是回调名，单元格是 `yes/no/maybe/shared/exclusive/read/write` 及括号里的补充说明），表后跟若干自然语言段落说明例外。文件头要求任何改原型或锁协议的人必须同步更新此文件（`locking.rst:3-9`）。
- 示例 1：`dentry_operations`（`locking.rst:15-57`），列：`rename_lock`、`->d_lock`、`may block`、`rcu-walk`：
  ```
  ops		   rename_lock	->d_lock	may block	rcu-walk
  d_revalidate:	   no		no		yes (ref-walk)	maybe
  d_delete:	   no		yes		no		no
  d_compare:	   yes		no		no		maybe
  ```
- 示例 2：`inode_operations`（`locking.rst:59-135`）：单列 `i_rwsem(inode)`，值为 `shared`、`exclusive`、`no`，并在表后补充 `rename` 的多重锁（`:128-137`），例如 `lookup: shared`，`create: exclusive`，`atomic_open: shared (exclusive if O_CREAT is set in open flags)`。
- 示例 3：`super_operations`（`:166-222`）：列 `s_umount`，值 `write`、`read`、`maybe(read)`，另有备注列；如 `put_super: write`，`sync_fs: read`，`drop_inode: !!!inode->i_lock!!!`。
- 示例 4：`address_space_operations`（`:243-295`）：列 `folio locked`、`i_rwsem`、`invalidate_lock`：`read_folio: yes, unlocks … shared`，`write_begin: locks the folio … exclusive`，`write_end: yes, unlocks … exclusive`。
- 其他有表的节：`file_system_type`（`:225-241`）、`file_lock_operations`（`:366-387`）、`lock_manager_operations`（`:389-415`）、`block_device_operations`（`:431-458`）；`file_operations`（`:464`）只有原型和自然语言说明，没有表（如 `->iterate_shared()` 持 `i_rwsem` 共享 + `f_pos_lock` 独占，写在正文）。
- 实用问题：表是纯文本、人工维护，已出现漂移（见 02.15 的强制手段部分）。要产品化需要把表变成声明 + 运行时 `lockdep_assert_held` 或启动期检查。

## 本分区最值得产品化的 3 个形状及理由

1. **02.3 句柄两段式发布（Reserve-then-Publish）**。机制化地把「不可回滚副作用放最后」做成唯一出口：`FD_PREPARE` 的 RAII 类在出错时自动回收，`fd_publish` 是唯一发布点并带断言（`include/linux/file.h:142-253`）。填 z00 的「不可回滚副作用后置」和「对象生命周期」空白，规则非常刚性（单一写法），迁移到业务（订单号、凭证、对外通知）很直接。
2. **02.1 带默认语义的 ops 表 + 能力位推导**（含 NULL 五分类和 `fop_flags`）。把「实现了哪些方法」声明化，core 持有所有调用点；产品化时给每个槽位强制标注类别 A–E，启动期折算能力位。填「按 key 选择实现的注册表」和「槽位上的权限钩子」空白，且与 z00 的声明式 builder 风格吻合。
3. **02.15 回调上下文契约表 + 分级接口变更日志**（与 02.8 特性位三分法合并为「演进与契约」）。内核里它是人工维护的文档且已漂移，说明痛点真实；产品化可以把表做成机读声明并在测试/启动期校验，把 `mandatory/recommended` 分级变成对外接口版本演进的规则。填「对外接口的版本演进」空白。

备选：02.6 iomap（映射应答 + 通用循环）与 02.7 jbd2（积分预留）都很强，但前者偏存储，后者独立复现数不足三个，放在第二梯队。

## 没能完成或没把握的部分

- 02.8、02.7 的跨子系统复现（XFS、btrfs、f2fs）没读，计数未验证。
- 02.13、02.14 同类实现（ecryptfs、backing-file、nfs、9p、ceph、smb）没读。
- `Documentation/filesystems/{vfs,mount_api}.rst`、`iomap/*.rst` 只做了 grep 命中核对，未通读。
- `super_operations` 在 `fs.h` 中的定义行未取到；回写（`fs-writeback.c`）只看了 `write_inode`/`dirty_inode` 调用点；`write_begin/write_end` 只看了 `mm/filemap.c` 调用侧。
- 02.5 的复现计数没有抽查三条命中。
- `locking.rst` 漂移判断基于逐行对比，没有逐项核对全部回调。
