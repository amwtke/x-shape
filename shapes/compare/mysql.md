# MySQL 里的构形

> 17 个构形在 MySQL 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
> 构形和变体的含义见 [构形目录](../README.md)。

| 构形 | 变体 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|
| X01 | S01 | `struct handlerton`、`class handler` | SQL 层只通过这两个接口访问表，每个存储引擎各自实现其中的虚方法。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.h) |
| X01 | S02 | `ha_resolve_by_name()` | 按引擎名在已登记的存储引擎插件里查出实现，名字写 DEFAULT 时取默认引擎。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.cc) |
| X01 | S02 | `acl_user->plugin`、`my_plugin_lock_by_name()` | 账户记录里存着认证插件名，登录时按这个名字找到认证插件来验证；`authentication_policy` 限定建账户可选的插件。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/auth/sql_authentication.cc)、[文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html) |
| X01 | S03 | `default_storage_engine` | 多个存储引擎并存，由这个会话级系统变量指定新表默认用哪一个，运行中可以改。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sys_vars.cc) |
| X01 | S03 | `thread_handling`、`Connection_handler` | 抽象类定下连接处理接口，内置每连接一线程和单线程两种实现，由此变量选；线程池是企业版插件。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/conn_handler/connection_handler_manager.cc)、[文档](https://dev.mysql.com/doc/refman/8.4/en/thread-pool.html) |
| X02 | S32 | `mysql_declare_plugin` 与 `mysql_declare_plugin_end` | 每个插件在自己的源文件里声明一张描述符数组，以全零项结尾，服务器加载时读取。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/include/mysql/plugin.h) |
| X02 | S32 | `sys_var(&all_sys_vars, ...)` 构造函数 | 每个 Sys_var_* 静态对象构造时把自己接到全局变量链上，加变量不用改总清单。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sys_vars.h)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/set_var.cc) |
| X03 | S28 | `Sys_var_ulong`、`VALID_RANGE`、`DEFAULT` | 每个系统变量一处声明名字、作用域、取值范围、默认值，通用代码统一校验。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sys_vars.cc) |
| X03 | S24 | `sql_command_flags[]`、`CF_AUTO_COMMIT_TRANS` | 每种 SQL 命令的属性位集中在一张数组里，执行前按位判断要不要隐式提交等。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_parse.cc)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_parse.h) |
| X03 | S30 | `share/messages_to_clients.txt`、`comp_err` | 面向客户端的错误码和消息只在这个清单维护，comp_err 从它生成 mysqld_error.h 和各语言消息文件。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/utilities/comp_err.cc)、[源码](https://github.com/mysql/mysql-server/blob/8.4/share/messages_to_clients.txt) |
| X03 | S23 | `mysql.user`、`mysql.db`、`mysql.tables_priv` | 权限规则存在这几张授权表里，CREATE USER、GRANT、REVOKE 改的是这些表。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/grant-tables.html) |
| X03 | S50 | 选项文件、命令行、`mysqld-auto.cnf`，`performance_schema.variables_info` | 服务器变量按固定次序取值：内置缺省、各选项文件、命令行、持久化文件，运行时 `SET` 再盖；`variables_info` 的 `VARIABLE_SOURCE`、`VARIABLE_PATH` 能查出来自哪层。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/option-files.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/persisted-system-variables.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/performance-schema-variables-info-table.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/mysys/my_default.cc) |
| X03 | S50 | 库、表、列的字符集与排序规则 | 部分对应：列上写了就用列的，没写用表的，表没写用库的，库没写用服务器的。建对象时就定下来，查得到结果值，查不出是哪层给的。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/charset-column.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/charset-table.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/charset-database.html) |
| X03 | S52 | `CREATE SERVER`（`mysql.servers` 表）与 FEDERATED 表的 `CONNECTION='名字/表名'` | 一个远端服务器一行（主机、端口、库、账号），名字是主键、重名报错；建表或开表时按名取行，查不到报错，连接代码只有一份。部分对应：没见整行校验；`CONNECTION` 也可以直接写完整连接串，不经过这张表。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/create-server.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/federated-create-server.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_servers.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/storage/federated/ha_federated.cc) |
| X03 | S52 | 复制通道：`CHANGE REPLICATION SOURCE TO … FOR CHANNEL` | 一个来源一个通道、一套连接参数，通道名唯一，各通道走同一套收取和回放代码；改参数时查几列的搭配（自动定位不能和手填位点同给），对不存在的命名通道执行启停会报错。缺省的空名通道一直在。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/change-replication-source-to.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/replication-channels.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/rpl_replica.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/scripts/mysql_system_tables.sql) |
| X04 | S06 | `CLIENT_PROTOCOL_41`、`CLIENT_DEPRECATE_EOF` | 部分对应：握手时服务器发出自己的 capability flags，客户端回复自己要用的位，据此决定协议细节。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/include/mysql_com.h)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/auth/sql_authentication.cc) |
| X04 | S06 | `handler::cond_push()`、`table_flags()` | 引擎用 table_flags 声明能力，cond_push 返回引擎处理不了的剩余条件，由 SQL 层自己过滤。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.h) |
| X04 | S29 | `Format_description_event` | binlog 开头的这个事件记录写入方版本和各事件的头长度，读的一方据此解析不同版本写的日志。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/libs/mysql/binlog/event/control_events.h) |
| X05 | P01 | `Sql_cmd_dml::execute()`、`execute_inner()` | execute() 固定依次做 prepare、开表、查权限、锁表、execute_inner（先优化后执行），子类填 precheck、prepare_inner 等虚方法。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_select.cc)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_cmd_dml.h) |
| X05 | S08 | InnoDB undo log、`ROLLBACK TO SAVEPOINT` | undo 记录说明如何撤销对聚簇索引记录的最近一次修改；回滚到保存点只撤销保存点之后的修改。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-undo-logs.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/savepoint.html) |
| X05 | S08 | 原子 DDL，`mysql.innodb_ddl_log` | DDL 分准备、执行、提交、善后四步，准备时写的日志定义了前滚和回滚的办法，崩溃后据此收场。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/atomic-ddl.html) |
| X05 | S09 | `MEM_ROOT`、`THD::mem_root` | 部分对应：生命期相近的小块内存都从 arena 里分，命令处理完整块释放，没有逐项的归还动作。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/include/my_alloc.h)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_parse.cc) |
| X06 | S10 | `ha_commit_trans` 的两阶段提交 | 多个引擎都改了数据且都支持 prepare 时，先各自 prepare，再统一提交；否则各引擎独立提交。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.cc) |
| X06 | S10 | `XA PREPARE`、`XA COMMIT`、`XA ROLLBACK` | 事务先进入 PREPARED 状态，再由外部协调者决定提交还是回滚。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/xa-states.html) |
| X06 | S10 | `prepare_inplace_alter_table()` 等三个 handler 方法 | 在线 DDL 分准备、`inplace_alter_table()`、`commit_inplace_alter_table()` 三段，最后一段的 commit 参数为假时撤销。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.h) |
| X06 | S11 | `ALTER TABLE ... ALGORITHM=COPY` | 部分对应：手册只在主键重建处写明，数据先拷进临时表，建好后改名换掉原表。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-online-ddl-operations.html) |
| X07 | S13 | 错误 1213 `ER_LOCK_DEADLOCK` | 死锁时事务被回滚并返回此错误，手册要求应用随时准备把整个事务重发。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-deadlocks-handling.html)、[源码](https://github.com/mysql/mysql-server/blob/8.4/share/messages_to_clients.txt) |
| X07 | S44 | `replica_transaction_retries` | 复制应用线程遇到死锁等暂时性错误，回滚后隔一会儿重做同一个事务，间隔随次数加长、最长 5 秒；超过次数（默认 10）报错停下。部分对应：没有抖动和总时限。 | [源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/rpl_replica.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/rpl_rli_pdb.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sys_vars.cc) |
| X07 | S12 | `btr_cur_optimistic_insert()`、`btr_cur_pessimistic_insert()` | 部分对应：B 树插入先走轻的乐观路径，返回 DB_FAIL 才升级到重的悲观路径。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/row/row0ins.cc) |
| X07 | S12 | `innodb_force_recovery` | 取值 1 到 6，大值包含小值的功能，手册要求从 1 起逐级加大。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/forcing-innodb-recovery.html) |
| X07 | S44 | `SOURCE_CONNECT_RETRY`、`SOURCE_RETRY_COUNT` | 副本和源库断线后先立即重连一次，不成就每隔固定秒数（默认 60）再连，次数有上限（默认 10，0 为不限）。部分对应：间隔不递增、没有抖动。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/change-replication-source-to.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/rpl_replica.cc) |
| X07 | S44 | `group_replication_autorejoin_tries` | 成员被组踢出后自动尝试重新加入，默认 3 次，每次隔 5 分钟，等待可被打断；次数用完按 `group_replication_exit_state_action` 收场。部分对应：间隔固定。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/group-replication-responses-failure-rejoin.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/plugin/group_replication/src/autorejoin.cc) |
| X08 | P02 | XA 状态 `ACTIVE`、`IDLE`、`PREPARED`、`ER_XAER_RMFAIL` | 状态有固定的推进路线，在不允许的状态下发命令会返回 XAER_RMFAIL。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/xa-states.html)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/xa.cc) |
| X08 | S42 | `ALTER USER ... FINISH REGISTRATION SET CHALLENGE_RESPONSE`、`requires_registration` | 部分对应：`INITIATE REGISTRATION` 生成随机挑战记在账户的这个认证因子上；`FINISH REGISTRATION` 时在权限缓存写锁里先查该因子还在待注册状态，把应答和存下的挑战交给 WebAuthn 插件验，通过了才换成公钥凭据并清掉待注册标志，第二、第三因子再来一次报 `ER_PLUGIN_REGISTRATION_DONE`。差别是开源代码里没看到挑战的有效期，注册成功前重复发起拿到的还是同一个；验应答的服务器端插件只在企业版里，没有看到。 | [源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/auth/sql_mfa.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/auth/sql_user.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/share/messages_to_clients.txt)、[文档](https://dev.mysql.com/doc/refman/8.4/en/webauthn-pluggable-authentication.html) |
| X08 | S54 | GTID 自动跳过（`gtid_next`、`gtid_executed`） | 带着已经提交过的 GTID 的事务再来，服务器不执行，也不报错；认事务靠的就是这个号。部分对应：回的只是成功，不带第一次的结果；GTID 是复制和回放日志用的，不是给业务请求带的键。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-lifecycle.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/rpl_gtid_execution.cc) |
| X09 | P03 | `RowIterator`、`TableScanIterator`、`FilterIterator`、`HashJoinIterator` | 部分对应：8.0 起查询计划是一棵迭代器树，由根向下逐层拉取行。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/iterators/row_iterator.h)、[源码](https://github.com/mysql/mysql-server/blob/8.4/sql/iterators/hash_join_iterator.h) |
| X09 | P03 | `Binlog Dump` 线程、I/O 线程、relay log、`replica_parallel_workers` | 主库 dump 线程发送，副本 I/O 线程写入 relay log，协调线程再分给多个 worker 并行回放。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/replication-threads.html) |
| X10 | S16 | 元数据锁（MDL） | 在线 DDL 要等持有表锁的事务结束；它排队等的时候，后来的事务也被挡在它后面。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-online-ddl-performance.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/metadata-locking.html) |
| X10 | S15 | 组复制成员状态 `RECOVERING`、`ONLINE` | 部分对应：新成员先做分布式恢复，手册说只有 ONLINE 才算与组完全同步并参与其中。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/group-replication-server-states.html) |
| X10 | S15 | InnoDB purge | 部分对应：被删除的行要等没有读视图和回滚再需要它，才物理清除。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-purge-configuration.html) |
| X10 | S15 | `buf_fix_count` | 部分对应：缓冲池页的这个计数大于 0 表示有人在用，此时不在 LRU 链上，也不能变回空闲页。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/include/buf0buf.h) |
| X10 | S55 | `KILL QUERY`、`KILL CONNECTION`、`thd->killed` | 下命令的一方给那个线程置终止标志（连接空闲时的 `KILL QUERY` 不置），执行语句的线程在读行之类的检查点自己看，看到就中止并清理；`KILL` 不等它停完就返回。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/kill.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_class.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_union.cc) |
| X11 | S21 | binlog 组提交 `BINLOG_FLUSH_STAGE`、`SYNC_STAGE`、`COMMIT_STAGE` | 事务按阶段排队，由组提交 leader 带着整批依次推进 flush、sync、commit。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/binlog.cc) |
| X11 | S21 | InnoDB page cleaner 线程、`innodb_page_cleaners` | 部分对应：修改过的脏页留在缓冲池，由专门的 page cleaner 线程统一刷盘。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool-flushing.html) |
| X11 | S19 | InnoDB change buffer | 二级索引页不在缓冲池时只缓存改动，等该页被读进缓冲池再合并。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-change-buffer.html) |
| X11 | S57 | 事件调度器：`CREATE EVENT … ON SCHEDULE EVERY`、`event_scheduler` | 到点由调度线程起一个工作线程执行，不用谁请求，派发时就算好下一次；下一次总是取现在之后的时刻，停机漏掉的不逐次补。部分对应：上一次没跑完照样再起一个，要自己用 `GET_LOCK()` 之类挡住。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/create-event.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/events-configuration.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/event_data_objects.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/event_queue.cc) |
| X12 | S22 | `BEFORE INSERT` 触发器与 `SIGNAL` | BEFORE 触发器失败则这一行不执行，整条语句失败；SIGNAL 是主动报错的办法。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/trigger-syntax.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/signal.html) |
| X12 | S22 | `validate_password` 组件 | 部分对应：设置明文密码的语句先过强度策略检查，不合格返回错误并拒绝。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/validate-password.html) |
| X12 | S20 | `Trans_observer`（`before_commit`、`after_commit` 等） | 插件登记这组事务回调挂进提交流程，组复制插件用 `register_trans_observer()` 登记。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/replication.h)、[源码](https://github.com/mysql/mysql-server/blob/8.4/plugin/group_replication/src/plugin.cc) |
| X12 | S20 | `AFTER` 触发器 | 只有 BEFORE 触发器和行操作都成功之后才执行。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/trigger-syntax.html) |
| X12 | S43 | 触发器里的 `SET NEW.列名`（`BEFORE INSERT`） | 服务器先拿一条填好列缺省值的空行，写入语句给的值，再按建立次序（或 `FOLLOWS`、`PRECEDES` 指定的次序）跑这张表的 BEFORE 触发器，各个触发器改同一行，后跑的盖住先跑的；跑完检查非空和 CHECK 约束，通过才写入。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/trigger-syntax.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_insert.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_base.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/trigger_chain.cc) |
| X12 | S43 | 系统变量 `init_connect` | 客户端连上来时，会话变量先按全局值初始化；服务器在执行它的第一条命令之前先跑一遍管理员写的这串 SQL，可以改这个会话的设置，执行出错就断开连接。只有这一个槽位；有 `CONNECTION_ADMIN`、`SUPER` 权限、密码已过期或还没做完多因子认证注册的账户会跳过。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html#sysvar_init_connect)、[文档](https://dev.mysql.com/doc/refman/8.4/en/using-system-variables.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_connect.cc) |
| X12 | S43 | `handler::get_extra_columns_and_keys()` | 建表时服务器先按语句把数据字典里的表定义对象填好，存进字典之前调一次存储引擎的这个方法，引擎往同一个对象里补自己需要的隐藏列和索引（InnoDB 在没有可用的主键时补 `DB_ROW_ID`）；缺省实现什么都不做。 | [源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/handler.h)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/dd/dd_table.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/storage/innobase/handler/ha_innodb.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_table.cc) |
| X13 | S27 | `innodb_max_dirty_pages_pct_lwm`、`innodb_max_dirty_pages_pct` | 脏页比例到低水位就开始提前刷盘，到高水位（默认 90）则激进刷盘；低水位设 0 关闭提前刷。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool-flushing.html) |
| X13 | S27 | `innodb_max_purge_lag`、`innodb_max_purge_lag_delay` | 部分对应：purge 滞后超过阈值就给 INSERT、UPDATE、DELETE 加延时，延时有上限。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-purge-configuration.html) |
| X13 | S27 | `group_replication_flow_control_mode` 等三个变量 | 部分对应：认证队列或应用队列超过阈值（默认 25000）就触发流控，默认模式 QUOTA，只有一条线。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/plugin/group_replication/src/plugin.cc)、[文档](https://dev.mysql.com/doc/refman/8.4/en/group-replication-flow-control.html) |
| X13 | S27 | `innodb_lru_scan_depth`、`buf_LRU_get_free_block()` | 部分对应：page cleaner 每秒沿 LRU 尾部刷脏腾空闲页；不够用时用户线程自己淘汰或刷一页，仍不行就睡眠重试。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool-flushing.html)、[源码](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/buf/buf0lru.cc) |
| X13 | S27 | `innodb_adaptive_flushing_lwm` | 部分对应：redo 日志用量越过这个低水位就启用自适应刷脏，按 redo 生成速度调节刷盘，免得日志写满。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool-flushing.html) |
| X13 | S48 | `max_connections`、`MAX_USER_CONNECTIONS` | 新连接先占全局名额（多留一个给管理员），再查账户的同时连接数；满了当场拒、不排队，断开时归还。 | [源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/conn_handler/connection_handler_manager.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_connect.cc)、[文档](https://dev.mysql.com/doc/refman/8.4/en/user-resources.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/too-many-connections.html) |
| X13 | S26 | `connection_memory_limit`、`global_connection_memory_limit` | 部分对应：单连接一层、合计一层，超限分别报 ER_CONN_LIMIT、ER_GLOBAL_CONN_LIMIT 并拒绝查询；合计要先开 `global_connection_memory_tracking`。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html) |
| X13 | S25 | `tmp_table_size`、`max_heap_table_size` | 部分对应：仅内存引擎用 MEMORY 时取两者较小值；默认的 TempTable 引擎只看 tmp_table_size。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/internal-temporary-tables.html) |
| X13 | S47 | `MAX_QUERIES_PER_HOUR`、`MAX_UPDATES_PER_HOUR`、`MAX_CONNECTIONS_PER_HOUR` | 以账户为键记每小时的语句、更新、连接次数，在同一把锁里计数和判断，超了报 `ER_USER_LIMIT_REACHED`，不用归还。部分对应：固定一小时清零，不是逐渐补回，也不告诉还要等多久。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/user-resources.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_connect.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sql_class.cc) |
| X13 | S48 | `innodb_thread_concurrency` | 同时在 InnoDB 里执行的线程数到上限后，新来的睡一小会儿再试，占上了才进，出来时归还。部分对应：默认 0 是不限，等待没有时间和队长上限。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-performance-thread_concurrency.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/storage/innobase/srv/srv0conc.cc) |
| X13 | S49 | `cte_max_recursion_depth` | 递归公用表表达式每开始新一轮迭代就加一，超过上限（默认 1000）报 `ER_CTE_MAX_RECURSION_DEPTH`，整条语句终止，不返回截断结果。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/with.html#common-table-expressions-recursion-limits)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/iterators/basic_row_iterators.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sys_vars.cc) |
| X13 | S49 | `max_allowed_packet` | 一条语句或一行数据组成的通信包超过上限，接收方报 `ER_NET_PACKET_TOO_LARGE` 并关闭连接，不截断了接着做；服务器默认 64MB。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/packet-too-large.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html#sysvar_max_allowed_packet)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql-common/net_serv.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/sql/sys_vars.cc) |
| X13 | S51 | `mysql_real_connect_dns_srv()`（`--dns-srv-name`） | 客户端库取回 SRV 记录，在优先级数值最小的一组里按权重随机挑一台来连，连不上就从剩下的再挑。部分对应：权重由 DNS 管理员给，只决定每次建连接连到哪台。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/connecting-using-dns-srv.html)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/libmysql/dns_srv.cc)、[源码](https://github.com/mysql/mysql-server/blob/mysql-8.4.9/libmysql/dns_srv_data.h) |
| X14 | S31 | `mysql_mutex_assert_owner()`、`mysql_mutex_assert_not_owner()` | 断言调用时必须持有或不得持有这把锁，只在定义了 SAFE_MUTEX 的调试构建里生效。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/include/mysql/psi/mysql_mutex.h) |
| X14 | S31 | `CF_DISALLOW_IN_RO_TRANS`、`ER_CANT_EXECUTE_IN_READ_ONLY_TRANSACTION` | 命令的标志位声明它不能在只读事务里执行，分发时检查并报这个错。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/sql_parse.cc) |
| X14 | S31 | `ER_COMMIT_NOT_ALLOWED_IN_SF_OR_TRG` | 存储函数和触发器里不允许提交，运行时发现就报这个错。 | [源码](https://github.com/mysql/mysql-server/blob/8.4/sql/handler.cc) |
| X15 | S33 | redo log、崩溃恢复 | 改数据前先记 redo log；意外关机后，没落到数据文件的修改在初始化时、接受连接之前自动重放。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-redo-log.html) |
| X15 | S33 | `mysql.innodb_ddl_log` | DDL 先把「怎么前滚、怎么回滚」写进这张隐藏表，再动手，最后重放并删掉；执行中停机的，恢复时按数据字典事务是否已提交，前滚或回滚。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/atomic-ddl.html) |
| X15 | S35 | `SOURCE_AUTO_POSITION`、`gtid_executed` | 副本握手时报上自己已有的 GTID 集合，源端只发集合里没有的事务。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-auto-positioning.html) |
| X15 | S53 | `mysql.slave_relay_log_info`、`relay_log_recovery` | 副本把回放到的位置记在这张表里，和事务本身一起原子提交；打开 `relay_log_recovery`（缺省 `OFF`）时，意外停机重启后从记下的位置重新拉日志接着回放。部分对应：非原子的 DDL 和不支持原子 DDL 的引擎，位置可能落后，要人工补。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/replication-solutions-unexpected-replica-halt.html) |
| X16 | S36 | `max_execution_time` | 部分对应：只管只读的 `SELECT`，到点服务器中止这条语句；可以在会话里改，也可以用 `MAX_EXECUTION_TIME(N)` 提示按语句覆盖；没有回调。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html) |
| X16 | S36 | `innodb_lock_wait_timeout` | 部分对应：等行锁超过这么多秒（默认 50），回滚当前这条语句，整个事务默认不回滚，要回滚整个事务得另开 `innodb_rollback_on_timeout`。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html) |
| X16 | S37 | `SOURCE_HEARTBEAT_PERIOD`、`replica_net_timeout` | 源库没有数据可发时按这个周期给副本发心跳，默认是 `replica_net_timeout` 的一半；副本超过 `replica_net_timeout`（默认 60 秒）既没收到数据也没收到心跳，就认为连接断了，中止读取并重连。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/change-replication-source-to.html)、[文档](https://dev.mysql.com/doc/refman/8.4/en/replication-options-replica.html) |
| X17 | S40 | `Com_stmt_reprepare` | 预处理语句里缓存着解析好的结构；下次执行时服务器发现用到的表或视图元数据变了，自动重新解析再执行，表定义被挤出缓存或 `FLUSH TABLES` 也一样。`Com_stmt_reprepare` 统计重新准备的次数。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/statement-caching.html) |
| X17 | S40 | `information_schema_stats_expiry` | 部分对应：缓存的表统计信息过了这个秒数（默认 86400）才作废，是期限这一路。 | [文档](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html) |

## 三层结构和内存管理对到哪些构形

MySQL 常说的「连接层、Server 层、存储引擎层」是教科书和培训材料里常见的概括，官方手册没有这三个名字。手册给的是带可插拔存储引擎的分层架构图（[Overview of MySQL Storage Engine Architecture](https://dev.mysql.com/doc/refman/8.4/en/pluggable-storage-overview.html)），图里画的部件是连接器（connectors）、接口、可插拔的存储引擎，以及底下带文件和日志的文件系统；手册说应用和 DBA 通过「存储引擎之上的连接器 API 和服务层」访问数据库，存储引擎才是真正在底层数据上动手的部件。下面按这个常见说法，看每一层对到哪些构形。

| 层 | 这一层和别的层靠什么接 | 对到的构形 | 本页的例证 |
|---|---|---|---|
| 连接层 | 连接怎么处理、账户怎么验证，都是先定接口再按名字或配置选实现 | X01 的 S03、S02 | `thread_handling`、`Connection_handler`、`acl_user->plugin` |
| Server 层 | 一条语句的固定阶段由框架走完，子类只填各阶段的方法；命令的属性集中在一张表里 | X05 的 P01、X03 的 S24 | `Sql_cmd_dml::execute()`、`sql_command_flags[]` |
| 存储引擎层 | 一张接口表，Server 层只通过它调引擎；引擎按名字登记，可以切换，能力自己声明，提交时配合两阶段 | X01 的 S01、S02、S03，另有 X04 的 S06、X06 的 S10 | `struct handlerton`、`class handler`、`ha_resolve_by_name()`、`default_storage_engine`、`table_flags()`、`ha_commit_trans` |

分层本身不是一个单独的构形。层与层的分界就是一张接口表（X01 的 S01），上层只通过它调下层。这和 Linux 里「系统调用、VFS、具体文件系统」的分法是同一个结构，内核那一侧的出处见 [Linux 与业界](linux-and-industry.md) 里「一个完整的例子：MySQL」一节。

| MySQL 自己管内存的哪一块 | 做法 | 对到的构形 | 本页的例证 |
|---|---|---|---|
| 缓冲池的空闲页 | 后台 page cleaner 沿 LRU 尾部刷脏腾页，用户线程在不够时自己动手 | X13 的 S27（部分） | `innodb_lru_scan_depth`、`buf_LRU_get_free_block()` |
| 缓冲池的脏页 | 脏页比例或 redo 用量越过低水位就提前刷，到高水位更激进 | X13 的 S27 | `innodb_max_dirty_pages_pct_lwm`、`innodb_adaptive_flushing_lwm` |
| 脏页统一刷盘、二级索引改动缓存 | 改动先留在内存，由固定的线程或时机统一落盘、合并 | X11 的 S21、S19 | page cleaner 线程、change buffer |
| 正在被使用的缓冲池页 | 计数大于 0 就不能淘汰 | X10 的 S15（部分） | `buf_fix_count` |
| 一条语句里的小块内存 | 全从 arena 里分，处理完整块释放 | X05 的 S09（部分） | `MEM_ROOT`、`THD::mem_root` |
| 连接占用的内存 | 单连接一层上限、全部连接合计一层上限 | X13 的 S26（部分） | `connection_memory_limit`、`global_connection_memory_limit` |

有两处和 Linux 内核里的做法算法相同，但不单独立为构形（内核一侧的对照同样见上面那一节）。一是缓冲池 LRU 分成 young 和 old 两段，新读入的页先插在中间（手册称 [midpoint insertion](https://dev.mysql.com/doc/refman/8.4/en/innodb-buffer-pool.html)），`innodb_old_blocks_pct` 默认 37，`innodb_old_blocks_time` 默认 1000 毫秒（见 [参数表](https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html)）。二是压缩页用的伙伴分配器，源码文件头写的是「Binary buddy allocator for compressed pages」（[buf0buddy.cc](https://github.com/mysql/mysql-server/blob/8.4/storage/innobase/buf/buf0buddy.cc)）。这两项是具体算法，本目录的构形讲的是框架和业务代码怎么分工，所以不单独立为构形。

## 没有对上的

- X02 的 S14（依赖就绪后重试）和 S17（每租户实例）：MySQL 服务器是单实例，没有找到明显的对应物，本次未核对。
- X03 的 S05（例外表）、X04 的 S07（中立中间表示）、X11 的 S18、X01 的 S04：没有核对出明确的对应物，不硬填。（X05 的 P01 和 S09 后来补上了，见上表。）
- InnoDB 的 doublewrite buffer：它防的是页写到一半（torn page），先写双写区再写到位；这里没有「在副本上准备、校验通过后一次切换」的结构，和 X06 的 S11 对不上，不列行。
- X14 的互斥锁断言只在调试构建里起作用，发行版里是空语句。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S34 待办标记与重做、X17 的 S38 未命中填充、X17 的 S39 改时通知失效、X12 的 S41 同接口套层；不硬补。
- 2026-12-25 增补 X12 的 S43 时删掉一行候选：选项文件、命令行、`mysqld-auto.cnf` 的层层覆盖只是配置分层，没有按次序调用的回调，不算这个变体（它归后来增补的 S50 分层取值，已列在上表）。
- 2026-12-25 稍后增补的 8 个变体（S44 到 S51）里，没有核对到可靠对应物的有：X07 的 S45 熔断与回退、S46 死信转存；不硬补。S45 删掉一行候选：MySQL Router 会把连续连不上的目的地隔离、定时试探后放回，但 Router 是服务器之外单独的程序，不在本页范围。S46 只看了复制应用重试和组复制自动重加入，次数用完是停下或走退出动作，没看到把做不成的原件带原因另存、可重投的做法。另删一行 `max_join_size`（X13 的 S49）：它只拿优化器估计的行数在执行前挡一次，不边做边数，默认等于不限。
- 2026-12-27 增补 S52 对接方参数表时删掉一行候选：`mysql.user` 的账户行。账户是登录本服务器的用户，不是系统去接入的一家对接方；主机可以写通配，几行都匹配时取最具体的一行，不是按键取唯一的一行；这张表的权限规则已列在 S23 下。
- 2026-12-28 增补的 5 个变体（S53 到 S57）里，没有核对到可靠对应物的有：X16 的 S56 代次隔离；不硬补。组复制的视图号用来标记成员组的变化，这次没有核对到「写入带号、旧号被拒」的做法。`INSERT … ON DUPLICATE KEY UPDATE` 和唯一键只是条件写，S54 不收。`SOURCE_AUTO_POSITION` 一行仍挂 S35：副本报的是已有事务的集合，源端求差，不是一个位置。

## 核对记录

候选 44 行，保留 42 行（其中改写 25 行），删除 2 行，新增 1 行。2026-12-15 补充：新增 8 行（三层结构与内存管理）。这一批里出自源码的事实对照了从官方仓库 8.4 分支抓下来的原始文件；出自参考手册的事实，因为手册站点对直接抓取返回错误页，是通过网页抓取工具读到的页面内容核对的，没有拿到原始 HTML。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 8 行，由另一位核对者逐行打开出处核对后保留 8 行（其中改写 2 行），删除 0 行。

2026-12-25 增补 X08 的 S42 一次性凭据和 X12 的 S43 先缺省后定制：候选 5 行，由另一位核对者逐行打开出处核对后保留 4 行（其中改写 3 行），删除 1 行；收录时又改了 1 行的措辞，没有加事实。核对所看版本：源码为 mysql-8.4.9 标签的原始文件；参考手册仍是通过网页抓取工具读到的页面内容。WebAuthn 的服务器端插件在企业版里，验应答的代码没有看到。

2026-12-25 稍后增补 S44 到 S51 八个变体：候选 13 行（其中改挂 2 行、新增 11 行），由另一位核对者逐行打开出处核对后保留 11 行（其中改写 5 行），删除 2 行。核对所看版本：源码为 mysql-8.4.9 标签的原始文件；参考手册和 Router 手册为 8.4，是直接抓取到的页面 HTML。

2026-12-27 增补 S52 对接方参数表：候选 3 行（其中改挂 0 行、新增 3 行），由另一位核对者逐行打开出处核对后保留 2 行（其中改写 2 行），删除 1 行。核对所看版本：源码为 mysql-8.4.9 标签的原始文件；参考手册为 8.4，是直接抓取到的页面 HTML。

2026-12-28 增补 S53 到 S57 五个变体：候选 4 行（其中改挂 0 行、新增 4 行），由另一位核对者逐行打开出处核对后保留 4 行（其中改写 3 行），删除 0 行。核对所看版本：源码为 mysql-8.4.9 标签的原始文件，参考手册为 8.4。
