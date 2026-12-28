# 用之前按配置把外部资源补齐（KafkaTopicProvisioner）

[← 返回](README.md) · [规格卡](../../../shapes/S35-desired-state-reconcile.md) · 实例 [`Z25-01`](cases/Z25-01.md)、[`Z27-02`](cases/Z27-02.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：只在建绑定时对一次账；只增和改，不删不缩。

## 什么时候照它写

代码要用的东西在别人的系统里（消息主题、队列、账户科目），启动时按配置保证它们存在且够用。
业务例子：支付服务启动时保证「支付结果」主题和它的死信主题分区数够、保留时间对。
什么时候别用：声明里删掉的必须跟着删，照规格卡做完整对账，或看[启动时补登记定时任务](../../spring/x15/S35-scheduler-registration.md)的骨架。要做的事只能「再做一次」（扣款、发短信），改用 [S33](../../../shapes/S33-intent-log-replay.md)。

## 框架固定的流程

先问现状有哪些主题。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-core/src/main/java/org/springframework/cloud/stream/binder/kafka/provisioning/KafkaTopicProvisioner.java:465-472 -->
```java
ListTopicsResult listTopicsResult = adminClient.listTopics();
KafkaFuture<Set<String>> namesFutures = listTopicsResult.names();

Set<String> names = namesFutures.get(this.operationTimeout, TimeUnit.SECONDS);
if (names.contains(topicName)) {
	//check if topic.properties are different from Topic Configuration in Kafka
	if (this.configurationProperties.isAutoAlterTopics()) {
		alterTopicConfigsIfNecessary(adminClient, topicName, topicProperties);
```

已经有的：分区不够时，开了开关就补，容忍偏少就告警，否则让启动失败。分区多了不动。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-core/src/main/java/org/springframework/cloud/stream/binder/kafka/provisioning/KafkaTopicProvisioner.java:489-515 -->
```java
if (partitionSize < effectivePartitionCount) {
	if (this.configurationProperties.isAutoAddPartitions()) {
		CreatePartitionsResult partitions = adminClient
				.createPartitions(Collections.singletonMap(topicName,
						NewPartitions.increaseTo(effectivePartitionCount)));
		partitions.all().get(this.operationTimeout, TimeUnit.SECONDS);
	}
	else if (tolerateLowerPartitionsOnBroker) {
		logger.warn("The number of expected partitions for topic "
				+ topicName + " was: "
				+ partitionCount + ", but " + partitionSize
				+ (partitionSize > 1 ? " have " : " has ")
				+ "been found instead. " + "There will be "
				+ (effectivePartitionCount - partitionSize)
				+ " idle consumers");
	}
	else {
		throw new ProvisioningException(
				"The number of expected partitions for topic " + topicName
						+ " was: " + partitionCount
						+ ", but " + partitionSize
						+ (partitionSize > 1 ? " have " : " has ")
						+ "been found instead. "
						+ "Consider either increasing the partition count of the topic or enabling "
						+ "`autoAddPartitions`");
	}
}
```

没有的就创建。撞上「已经存在」当成功。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-core/src/main/java/org/springframework/cloud/stream/binder/kafka/provisioning/KafkaTopicProvisioner.java:542-557 -->
```java
try {
	createTopicsResult.all().get(this.operationTimeout, TimeUnit.SECONDS);
}
catch (Exception ex) {
	if (ex instanceof ExecutionException) {
		if (ex.getCause() instanceof TopicExistsException) {
			if (logger.isWarnEnabled()) {
				logger.warn("Attempt to create topic: " + topicName
						+ ". Topic already exists.");
			}
		}
		else {
			logger.error("Failed to create topics", ex.getCause());
			throw ex.getCause();
		}
	}
```

主题参数只改开了 `autoAlterTopics` 且和现值不同的那几项。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-core/src/main/java/org/springframework/cloud/stream/binder/kafka/provisioning/KafkaTopicProvisioner.java:594-602 -->
```java
if (!updatedConfigEntries.isEmpty()) {
	if (logger.isDebugEnabled()) {
		logger.debug("Attempting to alter configs " + updatedConfigEntries + " for the topic:" + topicName);
	}
	Map<ConfigResource, Collection<AlterConfigOp>> alterConfigForTopics = new HashMap<>();
	alterConfigForTopics.put(topicConfigResource, updatedConfigEntries);
	AlterConfigsResult alterConfigsResult = adminClient.incrementalAlterConfigs(alterConfigForTopics);
	alterConfigsResult.all().get(this.operationTimeout, TimeUnit.SECONDS);
}
```

读不了或不想读现状时，另一种做法（RabbitMQ 绑定器）：把声明过的东西记在内存清单里，连不上只记日志，之后重连时由 Spring AMQP 按清单整份重新声明（那一步在仓库外）。

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/provisioning/RabbitExchangeQueueProvisioner.java:545-564 -->
```java
try {
	this.rabbitAdmin.declareQueue(queue);
}
catch (AmqpConnectException e) {
	if (this.logger.isDebugEnabled()) {
		this.logger.debug("Declaration of queue: " + queue.getName()
				+ " deferred - connection not available");
	}
}
catch (RuntimeException e) {
	if (this.notOurAdminException) {
		this.notOurAdminException = false;
		throw e;
	}
	if (this.logger.isDebugEnabled()) {
		this.logger.debug(
				"Declaration of queue: " + queue.getName() + " deferred", e);
	}
}
addToAutoDeclareContext(beanName, queue);
```

## 实现者写什么

只填配置：要不要自动建、要不要自动改、要不要自动加分区、副本数、主题参数。同步函数是框架写死的。

## 写错了谁来拦

建绑定时：主题名非法、分区不够又不许补，抛异常。但绑定服务默认会接住、每 30 秒重试一次，应用照样启动；`spring.cloud.stream.binding-retry-interval` 设成 0 或负数才让启动失败。其余要当心：

- 关了自动创建，供给这一步不建也不核对，死信主题同样不建。
- 只比分区数和你列出的参数。副本数不比；配置里删掉的参数，线上旧值留着。
- 只在绑定时跑一次，之后有人改了线上没人知道。
- 订阅的是主题名模式时不做任何供给。
- Rabbit 那条路连不上只记 debug 日志，启动照样成功。
- 解绑时按命名规则拼回名字删登记，名字不存在时什么也不做。

## 照着写

先看现状能不能读出来。能读，用第一块；只能「声明一次，重复声明无害」，用第二块。

### 规则

1. 期望清单是数据，启动时校验：名字合法、不重复、数量大于 0。检查：填错时启动失败。
2. 先读现状再动手，只做差的部分。检查：连跑两次，第二次零写入。
3. 只能增大的属性，现状偏小时按声明处理：补、告警放过、或启动失败，每项写明选哪种；不支持缩小就不尝试。检查：现状偏大时不写也不报错。
4. 改不了的属性（如副本数）也要比，不一致就告警或失败。检查：改期望的副本数后启动，看得到提示。
5. 创建或扩容撞上别的实例时，重读现状再比一次，不当成「已经好了」。检查：让别人抢先建一个分区偏少的，结果仍被补足。
6. 启动之后还要定时跑同一个同步函数，或者写明为什么不用。检查：手工改小线上值，一个周期内被发现。
7. 调外部系统都带超时，重试有上限，做不成就让启动失败，不带着缺口接流量。检查：停掉对方，启动在期限内失败。
8. 整份重放时只放重复执行无害的声明；下线的东西从清单里删掉；声明失败要留下看得见的记录。检查：解绑后重连，不会被建回来。

### 骨架

第一块：读现状、比差、只补差。示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Want(String name, int partitions, int replicas, boolean mayGrow) {
    Want {   // 规则 1
        if (name.isBlank() || partitions < 1 || replicas < 1) throw new IllegalStateException("声明有错: " + name);
    }
}
record Actual(int partitions, int replicas) {}
class Conflict extends RuntimeException {}   // 「已经存在」或「已经被别人改过」

interface Broker {   // 实现里每个调用都带超时
    Optional<Actual> describe(String name);                  // 规则 7
    void create(String name, int partitions, int replicas);
    void growTo(String name, int partitions);
}

final class TopicReconciler {
    private final Broker broker;
    private final List<Want> wants;
    TopicReconciler(Broker broker, List<Want> wants) {
        if (wants.stream().map(Want::name).distinct().count() != wants.size()) {
            throw new IllegalStateException("声明重名");       // 规则 1
        }
        this.broker = broker;
        this.wants = List.copyOf(wants);
    }

    synchronized void sync() {
        List<RuntimeException> failed = new ArrayList<>();
        for (Want w : wants) {            // 一项失败不挡后面几项
            try {
                ensure(w);
            } catch (RuntimeException e) {
                failed.add(e);
            }
        }
        if (!failed.isEmpty()) {          // 规则 7：查完再抛，原异常都带上
            IllegalStateException all = new IllegalStateException("主题没对齐: " + failed.size() + " 项");
            failed.forEach(all::addSuppressed);
            throw all;
        }
    }

    private void ensure(Want w) {
        for (int attempt = 1; attempt <= 3; attempt++) {     // 规则 7：有上限
            Optional<Actual> now = broker.describe(w.name()); // 规则 2、5：每一轮都重读
            try {
                if (now.isEmpty()) {
                    broker.create(w.name(), w.partitions(), w.replicas());
                    return;
                }
                Actual a = now.get();
                if (a.replicas() != w.replicas()) {           // 规则 4
                    System.getLogger("topics").log(System.Logger.Level.WARNING,
                            w.name() + " 副本数不一致: " + a.replicas() + " 期望 " + w.replicas());
                }
                if (a.partitions() >= w.partitions()) return; // 规则 2、3：没差、或偏大，不写
                if (!w.mayGrow()) throw new IllegalStateException(w.name() + " 分区不够且不许扩");   // 规则 3
                broker.growTo(w.name(), w.partitions());
                return;
            } catch (Conflict e) {
                // 规则 5：撞车就回到开头重读
            }
        }
        throw new IllegalStateException("对不齐: " + w.name());   // 规则 7
    }
}

/** 装配和调用方：接流量之前先同步，之后定时再跑。 */
final class PaymentBootstrap {
    static void start(Broker broker, ScheduledExecutorService timer, Runnable startConsuming) {
        TopicReconciler topics = new TopicReconciler(broker, List.of(
                new Want("payment-result", 12, 3, true),
                new Want("payment-result.dead", 12, 3, true)));
        topics.sync();                              // 规则 7：失败就抛，消费者不启动
        startConsuming.run();
        timer.scheduleWithFixedDelay(() -> {        // 规则 6
            try {
                topics.sync();
            } catch (RuntimeException e) {          // 不接住，定时器以后不再执行
                System.getLogger("topics").log(System.Logger.Level.ERROR, "主题对账失败", e);
            }
        }, 10, 10, TimeUnit.MINUTES);
    }
}
```

第二块：读不了现状，记清单、整份重放。什么时候用：对方的声明接口重复调用无害。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

interface Declarer { void declare(String queue); }   // 重复声明无害；实现里带超时

final class Topology {
    private final Declarer declarer;
    private final Set<String> wanted = new LinkedHashSet<>();
    Topology(Declarer declarer) { this.declarer = declarer; }

    synchronized void add(String queue) {
        if (queue.isBlank()) throw new IllegalStateException("队列名为空");   // 规则 1
        wanted.add(queue);                     // 规则 8：先登记，连不上也丢不了
        tryDeclare(queue);
    }
    synchronized void remove(String queue) { wanted.remove(queue); }          // 规则 8：下线就删
    /** 连接恢复时调，定时任务也调同一个（规则 6）。返回还没成功的。 */
    synchronized List<String> replay() {
        return wanted.stream().filter(q -> !tryDeclare(q)).toList();
    }
    private boolean tryDeclare(String queue) {
        try {
            declarer.declare(queue);
            return true;
        } catch (RuntimeException e) {         // 规则 8：看得见
            System.getLogger("topology").log(System.Logger.Level.WARNING, "声明失败，等重放 " + queue, e);
            return false;
        }
    }
}

/** 装配和调用方：启动时登记；replay() 有剩下的就不接流量（规则 7）。
 *  允许先启动、连上后补建的，改成不抛、相关消费先不开，等 replay() 返回空再开。 */
final class OrderBootstrap {
    static Topology start(Declarer declarer, ScheduledExecutorService timer) {
        Topology t = new Topology(declarer);
        t.add("order.paid");
        t.add("order.paid.dead");
        List<String> missing = t.replay();
        if (!missing.isEmpty()) throw new IllegalStateException("队列没建好: " + missing);
        timer.scheduleWithFixedDelay(t::replay, 10, 10, TimeUnit.MINUTES);   // 规则 6；连接恢复回调里也调它
        return t;
    }
}
```

### 边界情况

- 空清单：第一块什么都不做；清单从配置读时，读到空要当配置错误，业务里要判。
- 重复执行：没有差就零写入（第一块）；第二块每次整份重发。
- 并发：两块各自串行。多实例靠规则 5 重读；重试没有间隔，对方状态更新慢时要加等待。
- 失败或超时后结果不明：下一轮重读现状（第一块）或重放（第二块）。第一块里超时异常直接抛出，不在本轮重试。
- 数量上限：清单应是几十个量级，逐个串行。
- 长时间运行和重启：不存进度，重启后从配置重新推导。第二块里下线的东西只是不再重放，对方那边已建的不会删。

### 和规格卡不一样的地方

- 框架只在绑定时对一次。业务代码听规格卡：加周期兜底（规则 6）。
- 规格卡现在要求按连续没对齐的时长告警（R9）、带封顶的退避、单次时限（硬规则 7）。本页骨架都没做齐：没有告警时限，定时那一轮失败只记日志；撞车重试没有间隔；第一块只有单次调用的超时，没有整轮时限。业务代码听规格卡。
- 框架只增不删。这里照本页：主题和队列里有数据，自动删除风险大；下线走人工。
- 第二块不读现状，规格卡要求算差。仅当声明重复无害、且读现状做不到时照本页。
