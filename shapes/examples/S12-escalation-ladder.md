# S12 升级阶梯：源码走读

> 规格卡：[S12 升级阶梯](../S12-escalation-ladder.md)｜源码：Linux 7.0｜实例：SCSI 错误恢复阶梯，实现者是 qlogicfas 主机驱动
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

处理故障的手段按「由轻到重、影响面由小到大」排成阶梯；框架从最轻的一级试起，不行再升一级，每级有次数和时限。

- **生活里**：看病：先吃药，不行打针，再不行手术。
- **业务里**：调用失败：重试→换备用通道→降级返回默认值→转人工；告警：通知值班→升级到主管→打电话。
- **属于**：[X07 重试与升级](../X07-retry-and-escalate.md)，失败或冲突之后，由框架决定再试几次、换什么手段。同一个构形下的其它变体：[S13 乐观重试环](../S13-optimistic-retry.md)、[S44 退避重试](../S44-backoff-retry.md)、[S45 熔断与回退](../S45-circuit-breaker.md)、[S46 死信转存](../S46-dead-letter.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
引擎是 `drivers/scsi/scsi_error.c` 里的 `scsi_eh_ready_devs`：一批命令超时之后，按固定顺序试取感知数据、启动单元、设备复位、目标复位、总线复位、主机复位，每一级之后检查命令对应的设备是否恢复，最后一级是把设备下线。实现者选 `drivers/scsi/qlogicfas.c` 这个小驱动，它只填了 abort 和主机复位两个回调，其余级别在引擎里按「未实现即失败」处理。读完能看到顺序写在哪、每级怎么被判成功或失败、终局在哪、写错了谁发现。

## 1. 框架这边：固定的流程
<!-- src: drivers/scsi/scsi_error.c:2235-2246 -->
```c
void scsi_eh_ready_devs(struct Scsi_Host *shost,
			struct list_head *work_q,
			struct list_head *done_q)
{
	if (!scsi_eh_stu(shost, work_q, done_q))
		if (!scsi_eh_bus_device_reset(shost, work_q, done_q))
			if (!scsi_eh_target_reset(shost, work_q, done_q))
				if (!scsi_eh_bus_reset(shost, work_q, done_q))
					if (!scsi_eh_host_reset(shost, work_q, done_q))
						scsi_eh_offline_sdevs(work_q,
								      done_q);
}
```
<!-- src: drivers/scsi/scsi_error.c:1835-1849 -->
```c
	rtn = scsi_try_host_reset(scmd);
	if (rtn == SUCCESS) {
		list_splice_init(work_q, &check_list);
	} else if (rtn == FAST_IO_FAIL) {
		list_for_each_entry_safe(scmd, next, work_q, eh_entry) {
				scsi_eh_finish_cmd(scmd, done_q);
		}
	} else {
		SCSI_LOG_ERROR_RECOVERY(3,
			shost_printk(KERN_INFO, shost,
				     "%s: HRST failed\n",
				     current->comm));
	}
}
return scsi_eh_test_devices(&check_list, work_q, done_q, 1);
```
<!-- src: drivers/scsi/scsi_error.c:1863-1873 -->
```c
list_for_each_entry_safe(scmd, next, work_q, eh_entry) {
	sdev_printk(KERN_INFO, scmd->device, "Device offlined - "
		    "not ready after error recovery\n");
	sdev = scmd->device;

	mutex_lock(&sdev->state_mutex);
	scsi_device_set_state(sdev, SDEV_OFFLINE);
	mutex_unlock(&sdev->state_mutex);

	scsi_eh_finish_cmd(scmd, done_q);
}
```
读法：
- `scsi_eh_ready_devs` 是整个阶梯的顺序，只写在这一处，每一级在前一级「没有全部恢复」（返回假）时才被调用（固定流程第 2、3 步，R1）。调用者只给 `work_q` 里的待恢复命令，不选级别。
- 以主机复位一级为例，它的最后一行 `return scsi_eh_test_devices(...)`，由 `drivers/scsi/scsi_error.c:1517` 的 `list_empty` 给出结果，返回「`work_q` 是否已空」：以目标检查为准，不以复位回调自报的 `SUCCESS` 为准（固定流程第 5 步，R4）。
- `rtn == SUCCESS` 只是把命令挪到 `check_list` 等检查；`FAST_IO_FAIL` 直接 `scsi_eh_finish_cmd`，不再往上走，是「放弃」（固定流程第 4 步，R3）；其余都是「未解决」，什么也不做，由上面的嵌套 `if` 升级。
- 最后一个分支 `scsi_eh_offline_sdevs(work_q, done_q)` 不再返回是否恢复，它把还留在 `work_q` 的命令对应的设备置为 `SDEV_OFFLINE`，是终局（固定流程第 7 步，R5）。
- 全局预算由 `eh_deadline` 持有：`scsi_eh_test_devices` 在 `try_stu` 为 0 时先看 `scsi_host_eh_past_deadline`，超过就把命令推回 `work_q` 并跳出（`drivers/scsi/scsi_error.c:1491-1493`，固定流程第 8 步，R6）。它只在命令之间看，在途的那条命令按自己的时限跑完；卡上要求正在跑的那一次也按总时限掐断，这一点内核没做到。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/scsi/qlogicfas.c:188-201 -->
```c
static struct scsi_host_template qlogicfas_driver_template = {
	.module			= THIS_MODULE,
	.name			= qlogicfas_name,
	.proc_name		= qlogicfas_name,
	.info			= qlogicfas408_info,
	.queuecommand		= qlogicfas408_queuecommand,
	.eh_abort_handler	= qlogicfas408_abort,
	.eh_host_reset_handler	= qlogicfas408_host_reset,
	.bios_param		= qlogicfas408_biosparam,
	.can_queue		= 1,
	.this_id		= -1,
	.sg_tablesize		= SG_ALL,
	.dma_boundary		= PAGE_SIZE - 1,
};
```
<!-- src: drivers/scsi/qlogicfas408.c:532-544 -->
```c
int qlogicfas408_host_reset(struct scsi_cmnd *cmd)
{
	struct qlogicfas408_priv *priv = get_priv_by_cmd(cmd);
	unsigned long flags;

	priv->qabort = 2;

	spin_lock_irqsave(cmd->device->host->host_lock, flags);
	ql_zap(priv);
	spin_unlock_irqrestore(cmd->device->host->host_lock, flags);

	return SUCCESS;
}
```
读法：
- 模板里只有 `.eh_abort_handler` 和 `.eh_host_reset_handler` 两个恢复回调，没有设备复位、目标复位、总线复位，这三级对它来说是「未实现」，由引擎按失败处理（第 3 节）。
- `qlogicfas408_host_reset` 是「各级动作」扩展点：入参是触发恢复的命令 `cmd`，做的事是 `ql_zap(priv)`，没有任何重试、也不检查目标是否达成。
- 它直接 `return SUCCESS`。这只是这一级自报的结果，引擎不采信：第 1 节里 `scsi_eh_test_devices` 还要去验证设备（R4）。
- 驱动没有填准入条件、重试预算、终局动作这几个扩展点，终局 `scsi_eh_offline_sdevs` 在引擎里，不是驱动提供的（固定流程第 7 步）。

## 3. 检查：写错了谁来拦
<!-- src: drivers/scsi/scsi_error.c:915-918 -->
```c
if (!hostt->eh_host_reset_handler)
	return FAILED;

rtn = hostt->eh_host_reset_handler(scmd);
```
<!-- src: include/scsi/scsi.h:96-106 -->
```c
enum scsi_disposition {
	NEEDS_RETRY		= 0x2001,
	SUCCESS			= 0x2002,
	FAILED			= 0x2003,
	QUEUED			= 0x2004,
	SOFT_ERROR		= 0x2005,
	ADD_TO_MLQUEUE		= 0x2006,
	TIMEOUT_ERROR		= 0x2007,
	SCSI_RETURN_NOT_HANDLED	= 0x2008,
	FAST_IO_FAIL		= 0x2009,
};
```
读法：
- `scsi_try_host_reset` 在 `drivers/scsi/scsi_error.c:915` 判 `!hostt->eh_host_reset_handler` 就 `return FAILED`，驱动没填的级别恒为失败，挡住的是「缺了回调整个恢复就卡住」的写法（卡里的缺省规则）。
- 回调的返回类型是枚举 `enum scsi_disposition`，每一级只能返回 `SUCCESS`、`FAILED`、`FAST_IO_FAIL` 这类固定值（R3）；`FAST_IO_FAIL` 在第 1 节被当作放弃。
- 目标检查在引擎里：回调自报 `SUCCESS` 不等于恢复，这一点由 `scsi_eh_test_devices` 的控制流保证（R4）。
- 级别顺序（R1）、升级只扩大影响面（R7）、终局只有一个（R5）这几条没有机器检查，顺序写死在 `scsi_eh_ready_devs` 的嵌套里，只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 2、3：先便宜后昂贵，未达成就升级 | `drivers/scsi/scsi_error.c:2239-2245` 的 `scsi_eh_stu` 起的嵌套 `if` |
| 固定流程 4：三类结果 | `drivers/scsi/scsi_error.c:1836-1838` 的 `SUCCESS`、`FAST_IO_FAIL`、其余 |
| 固定流程 5：每级后重检目标 | `drivers/scsi/scsi_error.c:1849` 的 `scsi_eh_test_devices` |
| 固定流程 7：终局 | `drivers/scsi/scsi_error.c:1857` 的 `scsi_eh_offline_sdevs` |
| 固定流程 8：全局预算 | `drivers/scsi/scsi_error.c:1491` 的 `scsi_host_eh_past_deadline` |
| 扩展点：各级动作 | `drivers/scsi/qlogicfas.c:194-195` 的 `.eh_abort_handler`、`.eh_host_reset_handler` |
| 扩展点缺省：未实现即失败 | `drivers/scsi/scsi_error.c:915-916` 的 `eh_host_reset_handler` 判空 |
| R1、R7 | 只靠约定，顺序写在 `scsi_eh_ready_devs` 函数体 `drivers/scsi/scsi_error.c:2239` 的 `scsi_eh_stu` 起 |
| R3 | `include/scsi/scsi.h:96` 的 `enum scsi_disposition` |
| R4 | `drivers/scsi/scsi_error.c:1517` 的 `list_empty(work_q)` |
| R5 | `drivers/scsi/scsi_error.c:1857` 的 `scsi_eh_offline_sdevs` |

## 5. 再看一处
路径查找是同一个骨架的另一种写法：没有扩展点，升级由错误码触发。
<!-- src: fs/namei.c:2839-2843 -->
```c
retval = path_lookupat(&nd, flags | LOOKUP_RCU, path);
if (unlikely(retval == -ECHILD))
	retval = path_lookupat(&nd, flags, path);
if (unlikely(retval == -ESTALE))
	retval = path_lookupat(&nd, flags | LOOKUP_REVAL, path);
```
相同的是每级都重做同一件事、代价递增，顺序只写在一处；不同的是这里的升级判据是特定错误码（`-ECHILD`、`-ESTALE`），不是「目标没达成」，也没有终局动作。
