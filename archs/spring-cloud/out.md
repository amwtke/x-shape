# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `2026.0.1（13 个仓库，各自的提交号见 data/zones.json）`。

共 13 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **缺少 spring.config.import 的启动检查（ConfigDataMissingEnvironmentPostProcessor）** `Z01-12` | 装了某个配置中心的起步依赖却没写导入声明时，启动就失败并给出修法。 |  | `ConfigDataMissingEnvironmentPostProcessor.java:78`、`ConfigDataMissingEnvironmentPostProcessor.java:86`、`ConfigDataMissingEnvironmentPostProcessor.java:74` |
| **{cipher} 属性解密覆盖层（AbstractEnvironmentDecrypt、TextEncryptorBindHandler）** `Z03-03` | 配置里写密文，读取方拿到明文，原属性源不动。 |  | `AbstractEnvironmentDecrypt.java:71`、`AbstractEnvironmentDecrypt.java:155`、`DecryptEnvironmentPostProcessor.java:67` |
| **请求里的应用名、标签、路径先过统一校验再碰文件系统（PathUtils）** `Z07-09` | 防止请求参数拼成目录穿越、通配符或 URL，各个入口用同一组判定。 |  | `PathUtils.java:97`、`PathUtils.java:317`、`ResourceController.java:205` |
| **把 Supplier 的产出推到外部 HTTP 端点的导出管道（SupplierExporter、HttpSupplier、RequestBuilder）** `Z11-10` | 非 Web 应用里让 Supplier 主动往外发，不用自己写循环和 HTTP 调用；反过来也可把远端 HTTP 当成一个 Supplier。 | SupplierExporter.java:88-119 把各 Supplier 的 Flux 用 mergeWith 合并后整体 retryWhen，:158-165 逐元素解析目的地再 POST。使用者只给 Supplier 和地址、请求构造器，声明不了节点和连线；缓冲、背压全是 Reactor 算子。回答的问题是「把产出转发到一个 HTTP 端点」，不是把流程图变成代码。 | `SupplierExporter.java:88`、`SupplierExporter.java:158`、`SupplierExporter.java:113` |
| **Java/Kotlin 路由 DSL：分阶段的构造器（RouteLocatorBuilder 与各 Spec）** `Z12-12` | 用代码声明路由，阶段由返回类型引导：先给条件，再接与或非或过滤器，最后给 uri。 |  | `RouteLocatorBuilder.java:92`、`PredicateSpec.java:70`、`BooleanSpec.java:75` |
| **按权重在同组路由间分流（WeightCalculatorWebFilter）** `Z13-11` | 同一组路由按配置的比例分请求，用于灰度。 | 问的是按比例分流量：被选的是一条条路由数据，不是同一接口的多家实现，也没有限额、状态流转或回调否决；固定的是一段抽签算法。 | `WeightCalculatorWebFilter.java:263`、`WeightCalculatorWebFilter.java:111`、`WeightCalculatorWebFilter.java:178` |
| **按权重分流：WeightCalculatorFilter** `Z16-12` | 同组多条路由按权重分请求。 | WeightCalculatorFilter.java:126-180 把同组权重归一成区间，:188-240 每个请求抽一个随机数落区间：核心是一个加权抽签算法，区间表是它的内部状态。使用者写的行就是路由定义（已在 Z17-01 那张路由表里），没有另一张由通用引擎按行解释的表。 | `WeightCalculatorFilter.java:141`、`WeightCalculatorFilter.java:180`、`WeightCalculatorFilter.java:222` |
| **查哪些命名空间：三档取值的统一做法（getApplicationNamespace、SelectiveNamespaces）** `Z20-09` | 发现、目录监视、负载均衡、配置读取和重载都要先定命名空间：可以是全部、配置的名单、或本应用所在的一个；单个命名空间按“显式值→提供者→（fabric8 再问客户端）”取，都没有就报错。 |  | `KubernetesClientUtils.java:99`、`KubernetesClientUtils.java:114`、`Fabric8Utils.java:91` |
| **按函数签名接线与发送（FunctionToDestinationBinder / supplierInitializer）** `Z24-08` | 同一个函数 bean 可能是命令式、响应式、多路或生产者，框架按签名选接法，并统一处理进出消息头和按消息头改投目的地。 |  | `FunctionConfiguration.java:486`、`FunctionConfiguration.java:776`、`FunctionConfiguration.java:717` |
| **从绑定配置推导交换机、队列、死信队列和绑定（RabbitExchangeQueueProvisioner）** `Z27-01` | 把目的地名、消费组、分区号和扩展属性换算成 RabbitMQ 的交换机、队列、死信队列和绑定。 |  | `RabbitExchangeQueueProvisioner.java:196`、`RabbitExchangeQueueProvisioner.java:364`、`RabbitExchangeQueueProvisioner.java:479` |
| **总线目的地寻址与匹配（ServiceMatcher、Destination.Factory、PathServiceMatcher）** `Z28-03` | 广播出去的事件带一个目的地模式，每个实例自己判断是不是给自己的、是不是自己发的。 |  | `PathServiceMatcher.java:58`、`PathDestinationFactory.java:34`、`DefaultBusPathMatcher.java:50` |
| **服务端模式登记与版本号分配（ServerController.register）** `Z28-13` | 同一主题和格式下，相同内容重复登记拿回原版本，新内容得到下一个版本号。 |  | `ServerController.java:82`、`ServerController.java:100`、`ServerController.java:102` |
| **读不到秘密时失败即停或放过（failFast）** `Z30-12` | 同一个开关管住所有读取路径：开着就让启动失败，关着就记日志、少掉这一份属性继续。 |  | `VaultConfigTemplate.java:96`、`VaultPropertySource.java:82`、`VaultConfigDataLoader.java:322` |

## 完整位置

- `Z01-12` 缺少 spring.config.import 的启动检查（ConfigDataMissingEnvironmentPostProcessor）
  - `spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/commons/ConfigDataMissingEnvironmentPostProcessor.java:78` `shouldProcessEnvironment`
  - `spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/commons/ConfigDataMissingEnvironmentPostProcessor.java:86` `ImportException`
  - `spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/commons/ConfigDataMissingEnvironmentPostProcessor.java:74` `getPrefix`
  - `spring-cloud-consul/spring-cloud-consul-config/src/main/java/org/springframework/cloud/consul/config/ConsulConfigDataMissingEnvironmentPostProcessor.java:30` `ConfigDataMissingEnvironmentPostProcessor`

- `Z03-03` {cipher} 属性解密覆盖层（AbstractEnvironmentDecrypt、TextEncryptorBindHandler）
  - `spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/AbstractEnvironmentDecrypt.java:71` `propertySources`
  - `spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/AbstractEnvironmentDecrypt.java:155` `ENCRYPTED_PROPERTY_PREFIX`
  - `spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/DecryptEnvironmentPostProcessor.java:67` `addFirst`
  - `spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/TextEncryptorBindHandler.java:56` `ENCRYPTED_PROPERTY_PREFIX`

- `Z07-09` 请求里的应用名、标签、路径先过统一校验再碰文件系统（PathUtils）
  - `spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/support/PathUtils.java:97` `isInvalidEncodedLocation`
  - `spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/support/PathUtils.java:317` `checkResource`
  - `spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/resource/ResourceController.java:205` `isInvalidEncodedLocation`
  - `spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/encryption/EncryptionController.java:154` `isInvalidEncodedLocation`
  - `spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/resource/GenericResourceRepository.java:84` `checkResource`

- `Z11-10` 把 Supplier 的产出推到外部 HTTP 端点的导出管道（SupplierExporter、HttpSupplier、RequestBuilder）
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/SupplierExporter.java:88` `start`
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/SupplierExporter.java:158` `forward`
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/SupplierExporter.java:113` `retryWhen`
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/RequestBuilder.java:27` `RequestBuilder`
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/HttpSupplier.java:68` `repeat`
  - `spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/source/FunctionExporterAutoConfiguration.java:62` `sourceForwarder`

- `Z12-12` Java/Kotlin 路由 DSL：分阶段的构造器（RouteLocatorBuilder 与各 Spec）
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/builder/RouteLocatorBuilder.java:92` `build`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/builder/PredicateSpec.java:70` `BooleanSpec`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/builder/BooleanSpec.java:75` `filters`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/builder/UriSpec.java:41` `customize`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/builder/GatewayFilterSpec.java:145` `OrderedGatewayFilter`

- `Z13-11` 按权重在同组路由间分流（WeightCalculatorWebFilter）
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/WeightCalculatorWebFilter.java:263` `randomFunction`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/WeightCalculatorWebFilter.java:111` `setRandomFunction`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/WeightCalculatorWebFilter.java:178` `addWeightConfig`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/support/WeightConfig.java:26` `WeightConfig`

- `Z16-12` 按权重分流：WeightCalculatorFilter
  - `spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/WeightCalculatorFilter.java:141` `put`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/WeightCalculatorFilter.java:180` `put`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/WeightCalculatorFilter.java:222` `get`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/common/WeightConfig.java:45` `WeightConfig`
  - `spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/predicate/GatewayRequestPredicates.java:602` `WeightConfig`

- `Z20-09` 查哪些命名空间：三档取值的统一做法（getApplicationNamespace、SelectiveNamespaces）
  - `spring-cloud-kubernetes/spring-cloud-kubernetes-client-autoconfig/src/main/java/org/springframework/cloud/kubernetes/client/KubernetesClientUtils.java:99` `getApplicationNamespace`
  - `spring-cloud-kubernetes/spring-cloud-kubernetes-client-autoconfig/src/main/java/org/springframework/cloud/kubernetes/client/KubernetesClientUtils.java:114` `NamespaceResolutionFailedException`
  - `spring-cloud-kubernetes/spring-cloud-kubernetes-fabric8-autoconfig/src/main/java/org/springframework/cloud/kubernetes/fabric8/Fabric8Utils.java:91` `getNamespace`
  - `spring-cloud-kubernetes/spring-cloud-kubernetes-client-discovery/src/main/java/org/springframework/cloud/kubernetes/client/discovery/KubernetesClientInformerAutoConfiguration.java:82` `allNamespaces`
  - `spring-cloud-kubernetes/spring-cloud-kubernetes-client-loadbalancer/src/main/java/org/springframework/cloud/kubernetes/client/loadbalancer/KubernetesClientServicesListSupplier.java:69` `namespaces`

- `Z24-08` 按函数签名接线与发送（FunctionToDestinationBinder / supplierInitializer）
  - `spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:486` `bindFunctionToDestinations`
  - `spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:776` `isReactiveOrMultipleInputOutput`
  - `spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:717` `sendto`
  - `spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:184` `supplierInitializer`
  - `spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:416` `removeHeader`

- `Z27-01` 从绑定配置推导交换机、队列、死信队列和绑定（RabbitExchangeQueueProvisioner）
  - `spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/provisioning/RabbitExchangeQueueProvisioner.java:196` `provisionConsumerDestination`
  - `spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/provisioning/RabbitExchangeQueueProvisioner.java:364` `groupedName`
  - `spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/provisioning/RabbitExchangeQueueProvisioner.java:479` `autoBindDLQ`
  - `spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit-core/src/main/java/org/springframework/cloud/stream/binder/rabbit/provisioning/RabbitExchangeQueueProvisioner.java:405` `ProvisioningException`

- `Z28-03` 总线目的地寻址与匹配（ServiceMatcher、Destination.Factory、PathServiceMatcher）
  - `spring-cloud-stream/bus/spring-cloud-bus/src/main/java/org/springframework/cloud/bus/PathServiceMatcher.java:58` `isForSelf`
  - `spring-cloud-stream/bus/spring-cloud-bus/src/main/java/org/springframework/cloud/bus/event/PathDestinationFactory.java:34` `:**`
  - `spring-cloud-stream/bus/spring-cloud-bus/src/main/java/org/springframework/cloud/bus/DefaultBusPathMatcher.java:50` `matchMultiProfile`
  - `spring-cloud-stream/bus/spring-cloud-bus/src/main/java/org/springframework/cloud/bus/PathServiceMatcherAutoConfiguration.java:54` `ServiceMatcher`
  - `spring-cloud-stream/bus/spring-cloud-bus/src/main/java/org/springframework/cloud/bus/event/RemoteApplicationEvent.java:68` `destination`

- `Z28-13` 服务端模式登记与版本号分配（ServerController.register）
  - `spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:82` `lock`
  - `spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:100` `match`
  - `spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:102` `getVersion`
  - `spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/support/AvroSchemaValidator.java:65` `match`
  - `spring-cloud-stream/schema-registry/spring-cloud-stream-schema-registry-core/src/main/java/org/springframework/cloud/stream/schema/registry/controllers/ServerController.java:167` `isAllowSchemaDeletion`

- `Z30-12` 读不到秘密时失败即停或放过（failFast）
  - `spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigTemplate.java:96` `isFailFast`
  - `spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultPropertySource.java:82` `failFast`
  - `spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:322` `addErrorListener`
  - `spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/LeasingVaultPropertySourceLocator.java:120` `addErrorListener`
  - `spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/LeasingVaultPropertySourceLocator.java:132` `VaultException`
