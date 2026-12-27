# Kubernetes 机制清单

<!-- 本页由 tools/coverage_build.py 从 data/kubernetes.json 生成，不要手改。 -->

源码版本：`v1.37.4`（提交 `f1f5c455cad3`）。怎么读这张表、数字怎么来的，见 [覆盖分析](README.md)。

- **判定**：两位归类者标签相同就用它，不同就交给裁决者。「目录外」后面跟的是它落在哪个主题。
- **贴合**：这个构形的固定流程、留给实现者写的东西、规则，它都有才算贴合；只沾到问题或只有一半流程算勉强。两位都说贴合才记贴合。
- **第二轮判定、第二轮贴合**：2026-12-25 目录增补到 17 个构形以后，另外两位归类者按新目录重新归的结果，规则同上；前面三列是第一轮（14 个构形）的，没有动。两轮差在哪、能不能直接比，见 [覆盖分析](README.md#2026-12-25-按-17-个构形重新归类)。原始判定在 `data/r2/kubernetes.json` 里。
- **第三轮改挂**：2026-12-27 目录又加了 9 个变体（S44 到 S52）以后，没有整份重归，只查了哪些条目该改挂到这几个变体。这一列写的是改挂到哪个变体、贴合还是勉强；「—」表示没有改，仍是第二轮的判定。做法见 [覆盖分析](README.md#2026-12-27-按-9-个新变体补归)。原始判定在 `data/r3/kubernetes.json` 里。
- **源码位置**：只列第一个。每条机制的全部位置、两位归类者各自的判定和理由在 `data/kubernetes.json` 里。
- 机制的名字和描述是模型读源码后写的，抽查发现细节（数量、函数名、调用位置）常有出入，用之前请回到源码核对。

<a id="k1"></a>

## K1 API 对象机制与代码生成

清点到 51 条，计入 51 条，其中归进 14 个构形 39（76.5%），归进候选 3 条，目录外 9 条。

第二轮（17 个构形）：计入 47 条，其中归进构形 36（76.6%），归进候选 2 条，目录外 9 条。

第三轮（55 个变体）：筛查者点到 1 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K1-01 | SchemeBuilder 与 AddToScheme（每个组、每个版本一份 register.go） | X02 自注册与装配 · S32 | 贴合 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/scheme_builder.go:23` |
| K1-02 | install 包与 legacyscheme.Scheme（init() 里把整个组装进全局 Scheme） | X02 自注册与装配 · S32 | 贴合 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `pkg/api/legacyscheme/scheme.go:30` |
| K1-03 | 内部版本与外部版本两套类型（internal / versioned，中枢转换） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/doc.go:24` |
| K1-04 | 转换函数：生成的 Convert_ 加手写补充（conversion-gen、AddConversionFunc） | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/code-generator/cmd/conversion-gen/generators/conversion.go:43` |
| K1-05 | 默认值：SetDefaults_<类型> 与 defaulter-gen 生成的 SetObjectDefaults_ | X01 插件 · S02 | 勉强 | 裁决 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/defaulter-gen/generators/defaulter.go:117` |
| K1-06 | 字段选择器的标签转换（AddFieldLabelConversionFunc） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/scheme.go:340` |
| K1-07 | 手写校验函数：ValidateXxx(对象, fldPath, opts) field.ErrorList | X01 插件 · S01 | 勉强 | 裁决 | 候选 C02 读入即校验 | 勉强 | — | `pkg/apis/batch/validation/validation.go:154` |
| K1-08 | 声明式校验：+k8s:validation-gen 与 zz_generated.validations.go（Scheme.AddValidationFunc） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 贴合 | — | `staging/src/k8s.io/code-generator/cmd/validation-gen/targets.go:51` |
| K1-09 | 校验标记登记表：TagValidator 与 RegisterTagValidator | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `staging/src/k8s.io/code-generator/cmd/validation-gen/validators/validators.go:39` |
| K1-10 | api/validate 运行期校验函数的统一签名（validate.Xxx） | X01 插件 · S01 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/api/validate/doc.go:50` |
| K1-11 | validation-gen 的 lint 规则表（lintRule） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/validation-gen/lint.go:45` |
| K1-12 | 老数据放行与特性门控的字段处理：ValidationOptions 与 DropDisabled*Fields | 目录外 · 特性开关 | — | 一致 | X04 对接 · S29 | 勉强 | — | `pkg/api/pod/util.go:685` |
| K1-13 | 创建与更新时返回警告：GetWarningsForXxx | X12 钩子 · S22 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/api/pod/warnings.go:38` |
| K1-14 | 注释标记驱动的生成器（+k8s:xxx-gen，apidefinitions.Spec） | X02 自注册与装配 · S32 | 贴合 | 裁决 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/code-generator/pkg/apidefinitions/spec.go:23` |
| K1-15 | gengo 生成器骨架：main.go 里 gengo.Execute(NameSystems, DefaultNameSystem, GetTargets) | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/deepcopy-gen/main.go:100` |
| K1-16 | kube_codegen.sh：按标记 grep 出包再调用各生成器 | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/code-generator/kube_codegen.sh:107` |
| K1-17 | DeepCopy：+k8s:deepcopy-gen 与 DeepCopyObject | X02 自注册与装配 · S32 | 勉强 | 裁决 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/deepcopy-gen/main.go:42` |
| K1-18 | +genclient 一族：client-gen、lister-gen、informer-gen、applyconfiguration-gen | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/client-gen/generators/util/tags.go:28` |
| K1-19 | API 生命周期标记：+k8s:prerelease-lifecycle-gen 与 APILifecycleIntroduced | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/prerelease-lifecycle-gen/prerelease-lifecycle-generators/status.go:42` |
| K1-20 | Protobuf 生成：+k8s:protobuf-gen=package 与 protobuf:"..." 字段标签（go-to-protobuf） | X04 对接 · S29 | 勉强 | 裁决 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/go-to-protobuf/protobuf/cmd.go:89` |
| K1-21 | OpenAPI 模型名与 register-gen：+k8s:openapi-model-package、+groupName | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/api/batch/v1/doc.go:21` |
| K1-22 | 往返与兼容性测试：fuzzer.Funcs 与 roundtrip 包 | 候选 C04 注册即验收 | 勉强 | 裁决 | 候选 C04 注册即验收 | 勉强 | — | `pkg/apis/batch/fuzzer/fuzzer.go:31` |
| K1-23 | runtime.Object 契约与 Encoder / Decoder / Serializer / Codec 接口族 | X01 插件 · S01 | 贴合 | 裁决 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/interfaces.go:337` |
| K1-24 | CodecFactory 与可插拔序列化格式（SerializerInfo、WithSerializer） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/serializer/codec_factory.go:28` |
| K1-25 | watch.Interface、StreamWatcher（Decoder + Reporter）与 Broadcaster | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/watch/watch.go:30` |
| K1-26 | RESTMapper：Kind、资源名、版本互相映射（meta.RESTMapper） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/api/meta/interfaces.go:117` |
| K1-27 | Unstructured：不认识类型的对象走 map[string]interface{} | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/runtime/interfaces.go:365` |
| K1-28 | 应用层字段合并：managedfields.Manager 包装链（Server-Side Apply） | 候选 C11 堆叠委托 | 贴合 | 裁决 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/apimachinery/pkg/util/managedfields/internal/manager.go:35` |
| K1-29 | 合并与列表语义标记：patchStrategy、patchMergeKey、+listType、+listMapKey | X03 表驱动 · S28 | 勉强 | 一致 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/util/strategicpatch/meta.go:31` |
| K1-30 | 全局错误与崩溃处理表：utilruntime.HandleCrash、HandleError、ErrorHandlers | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/util/runtime/runtime.go:47` |
| K1-31 | 循环与退避：wait.Until / JitterUntil / Backoff | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `staging/src/k8s.io/apimachinery/pkg/util/wait/backoff.go:162` |
| K1-32 | 元数据公共类型随版本注入：metav1.AddToGroupVersion 与 ParameterCodec | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/apis/meta/v1/register.go:66` |
| K1-33 | API 对象的外形约定：TypeMeta + ObjectMeta + Spec + Status，列表用 ListMeta + Items | 目录外 · 公共外形与私有区 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/api/batch/v1/types.go:72` |
| K1-34 | StatusError 与 StatusReason：API 错误的构造函数加 IsXxx 判断 | 目录外 · 错误的表达与分类 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/api/errors/errors.go:47` |
| K1-35 | Selector 接口三份：labels、fields、sharding | X01 插件 · S01 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apimachinery/pkg/labels/selector.go:64` |
| K1-36 | field.Error 构造函数与 ErrorType：校验报错的统一写法 | 目录外 · 错误的表达与分类 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/util/validation/field/errors.go:177` |
| K1-37 | 手写与声明式校验并行期的标记：Origin、MarkCoveredByDeclarative、ShortCircuit | 目录外 · 新旧并存与多形态 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/util/validation/field/errors.go:163` |
| K1-38 | 名字与格式校验的两种返回形状：IsXxx 返回 []string，ValidateNameFunc，ValidateObjectMeta | X01 插件 · S01 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/util/validation/validation.go:167` |
| K1-39 | +k8s:customValidation 与 ValidateCustom_ 命名约定 | X01 插件 · S02 | 勉强 | 裁决 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/validation-gen/validators/customvalidation.go:34` |
| K1-40 | validators 的实现方式：GetValidations 返回 Validations（Function、Variable、Deferred、Flags） | X01 插件 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/validation-gen/validators/validators.go:307` |
| K1-41 | 生成器的 generator.Generator 实现：Filter、Namers、Imports、GenerateType 加文本模板 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/code-generator/cmd/client-gen/generators/generator_for_type.go:84` |
| K1-42 | Expansion 扩展点：生成空接口，手写 *_expansion.go 就不再生成 | 目录外 · 照抄的样板骨架 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/code-generator/cmd/client-gen/generators/generator_for_expansion.go:45` |
| K1-43 | 客户端一族的依赖次序：client-gen、lister-gen、informer-gen、applyconfiguration-gen | X03 表驱动 · S30 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/code-generator/cmd/lister-gen/generators/lister.go:129` |
| K1-44 | go-to-protobuf 的类型注释标记：+protobuf、+protobuf.nullable、+protobuf.options.*、+protobuf.as、+protobuf.embed | X03 表驱动 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `staging/src/k8s.io/code-generator/cmd/go-to-protobuf/protobuf/generator.go:146` |
| K1-45 | 值类型自带的序列化钩子：MarshalJSON、MarshalCBOR、ToUnstructured、OpenAPISchemaType | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/util/intstr/intstr.go:135` |
| K1-46 | metav1.Condition 与 meta 条件辅助函数 | 目录外 · 公共外形与私有区 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/apis/meta/v1/types.go:1642` |
| K1-47 | 元数据访问：metav1.Object 接口、meta.Accessor、OwnerReference 与 controller 引用 | 目录外 · 公共外形与私有区 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apimachinery/pkg/apis/meta/v1/meta.go:33` |
| K1-48 | LookupPatchMeta：策略合并补丁取元数据的三种来源 | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apimachinery/pkg/util/strategicpatch/meta.go:58` |
| K1-49 | 容器访问器：ContainerType 掩码、VisitContainers、VisitPod*Names（内部与 v1 各一份） | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/api/pod/util.go:40` |
| K1-50 | 没有自有内部类型或自有 install 的组：events、extensions、apidiscovery、abac | X02 自注册与装配 | 勉强 | 一致 | 不计入 | — | — | `pkg/apis/events/register.go:50` |
| K1-51 | 迁出后的兼容壳：Deprecated 注释加类型别名（httpstream、spdy、wsstream） | 目录外 · 新旧并存与多形态 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/apimachinery/pkg/util/httpstream/doc.go:19` |

<a id="k2"></a>

## K2 apiserver 请求处理

清点到 55 条，计入 55 条，其中归进 14 个构形 49（89.1%），归进候选 3 条，目录外 3 条。

第二轮（17 个构形）：计入 49 条，其中归进构形 49（100.0%），归进候选 0 条，目录外 0 条。

第三轮（55 个变体）：筛查者点到 6 条，改挂到新变体 5 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K2-01 | 请求处理链（DefaultBuildHandlerChain / http.Handler 套娃） | X12 钩子 | 贴合 | 一致 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/server/config.go:1036` |
| K2-02 | 过滤环节耗时跟踪对（filterlatency.TrackStarted / TrackCompleted） | X12 钩子 · 要新变体 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/filterlatency/filterlatency.go:59` |
| K2-03 | 准入插件注册表（admission.Plugins / Register / Factory） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugins.go:71` |
| K2-04 | 准入插件接口：Interface / MutationInterface / ValidationInterface | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/admission/interfaces.go:130` |
| K2-05 | 准入插件按需注入（PluginInitializer / WantsXxx） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/initializer/initializer.go:68` |
| K2-06 | 准入装饰器（admission.Decorator）与插件包装 | 候选 C11 堆叠委托 | 贴合 | 一致 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/admission/decorator.go:25` |
| K2-07 | webhook 准入的 Source / Dispatcher 分工（generic.Webhook） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugin/webhook/generic/interfaces.go:47` |
| K2-08 | 策略型准入泛型骨架（policy/generic.Plugin[H] + Source[H] + Dispatcher[H]） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugin/policy/generic/interfaces.go:38` |
| K2-09 | 认证器接口与联合/包装链（authenticator.Request / authenticator.Token） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/authentication/authenticator/interfaces.go:34` |
| K2-10 | 授权器接口与 union（authorizer.Authorizer / DecisionAllow-Deny-NoOpinion） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/authorization/authorizer/interfaces.go:103` |
| K2-11 | 审计后端（audit.Backend / audit.Sink 与 buffered、truncate 包装） | X12 钩子 · S20 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/audit/types.go:32` |
| K2-12 | 按 rest.Xxx 接口生成路由（APIInstaller.registerResourceHandlers） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/installer.go:288` |
| K2-13 | 静态 manifest 源与加载器（ReloadableSource / WantsManifestLoaders） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugin/policy/generic/plugin.go:47` |
| K2-14 | kubeconfig 驱动的 webhook 客户端 + 指数退避（util/webhook.GenericWebhook） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `staging/src/k8s.io/apiserver/pkg/util/webhook/webhook.go:76` |
| K2-15 | 启动后钩子与关停前钩子（PostStartHookFunc / AddPostStartHook / PreShutdownHook） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/hooks.go:43` |
| K2-16 | 健康检查注册（healthz.HealthChecker / healthz、livez、readyz） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/healthz/healthz.go:41` |
| K2-17 | 生命周期信号（lifecycleSignals）与优雅关停顺序 | X10 发布与下线 | 勉强 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/lifecycle_signals.go:112` |
| K2-18 | 选项到配置到服务器（Options.AddFlags/Validate/ApplyTo → Config.Complete → CompletedConfig.New） | 目录外 · 照抄的样板骨架 | — | 裁决 | X05 步骤链与撤销 · P01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/options/recommended.go:34` |
| K2-19 | 委托链（DelegationTarget / NewWithDelegate 链） | X01 插件 · S04 | 贴合 | 裁决 | X01 插件 · S04 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/genericapiserver.go:312` |
| K2-20 | 请求上下文传值（request.WithXxx / XxxFrom 与 AuditContext） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/endpoints/request/requestinfo.go:284` |
| K2-21 | REST 动词处理器骨架（handlers.CreateResource 等 + admission + FinishRequest） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/handlers/create.go:194` |
| K2-22 | PATCH 的补丁机制（patchMechanism：json / strategic merge / apply） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/handlers/patch.go:323` |
| K2-23 | 模拟身份的模式表（impersonationMode / allImpersonationModes） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/filters/impersonation/mode.go:48` |
| K2-24 | 动态证书内容提供者与监听者（Notifier / Listener / ControllerRunner） | X01 插件 · S01 | 贴合 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/dynamiccertificates/interfaces.go:24` |
| K2-25 | 可选路由的 Install 模式（routes.Xxx{}.Install(mux)） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/routes/profiling.go:30` |
| K2-26 | 指标包的 Register + sync.Once + legacyregistry.MustRegister | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/routes/metrics.go:52` |
| K2-27 | 优先级与公平性（APF：flowcontrol.Interface / QueueSetFactory / WorkEstimatorFunc） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S48 并发名额 · 贴合 | `staging/src/k8s.io/apiserver/pkg/util/flowcontrol/apf_filter.go:45` |
| K2-28 | API 组安装（APIGroupInfo → InstallAPIGroups → APIGroupVersion.InstallREST） | X03 表驱动 · S24 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/genericapiserver.go:72` |
| K2-29 | ResponseWriter 装饰器（UserProvidedDecorator + WrapForHTTP1Or2） | 候选 C11 堆叠委托 | 贴合 | 一致 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/responsewriter/wrapper.go:29` |
| K2-30 | 审计事件阶段与策略评估（audit stages / PolicyRuleEvaluator / AuditContext） | X12 钩子 · S20 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/audit/evaluator.go:40` |
| K2-31 | 长时间运行请求判定（LongRunningRequestCheck） | X03 表驱动 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/endpoints/request/requestinfo.go:35` |
| K2-32 | CEL 表达式访问器与编译器（ExpressionAccessor / Compiler） | X03 表驱动 · S28 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/authentication/cel/interface.go:29` |
| K2-33 | 出站流量选择器（EgressSelector.Lookup / NetworkContext） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/egressselector/egress_selector.go:408` |
| K2-34 | 特性开关与版本兼容注册表（utilfeature.DefaultFeatureGate / DefaultComponentGlobalsRegistry） | X03 表驱动 · S05 | 勉强 | 裁决 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/util/feature/feature_gate.go:28` |
| K2-35 | APF 配置消化：FlowSchema / PriorityLevelConfiguration 变成运行中的队列集（configController + cfgMeal） | X11 异步与延后 · S21 | 勉强 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/util/flowcontrol/apf_controller.go:557` |
| K2-36 | APF 并发份额与借用（nominalCL / lendable / borrowing / currentCL） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S51 按权重分配 · 勉强 | `staging/src/k8s.io/apiserver/pkg/util/flowcontrol/apf_controller.go:399` |
| K2-37 | queueset 请求的入队、派发、等待与拒绝（StartRequest / wait / 429 Retry-After） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S48 并发名额 · 贴合 | `staging/src/k8s.io/apiserver/pkg/util/flowcontrol/fairqueuing/queueset/queueset.go:308` |
| K2-38 | 优雅关停的排空与拒绝：RequestWaitGroup / WithWaitGroup / WithRetryAfter / WithWatchTerminationDuringShutdown | X10 发布与下线 · S16 | 贴合 | 一致 | X10 发布与下线 · S16 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/filters/waitgroup.go:48` |
| K2-39 | 异步执行加超时、panic 带回调用者（timeoutHandler / FinishRequest / APF 的 resultCh） | 目录外 · 错误的表达与分类 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/server/filters/timeout.go:84` |
| K2-40 | 最大并发限制的通道信号量（WithMaxInFlightLimit，APF 关闭时的替代） | X13 限额与流控 · S26 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S48 并发名额 · 贴合 | `staging/src/k8s.io/apiserver/pkg/server/filters/maxinflight.go:126` |
| K2-41 | 准入匹配条件：选择器、规则、matchPolicy、matchConditions（predicates 与 policy/matching） | X03 表驱动 · S23 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugin/policy/matching/matching.go:35` |
| K2-42 | webhook 调用的失败策略、超时与失败放行（FailurePolicy / TimeoutSeconds / ErrCallingWebhook） | X12 钩子 · S22 | 勉强 | 裁决 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/util/webhook/error.go:28` |
| K2-43 | 变更准入的重入（ReinvocationContext / webhookReinvokeContext / ReinvocationPolicy） | X07 重试与升级 · S13 | 勉强 | 一致 | X12 钩子 · 要新变体 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/interfaces.go:108` |
| K2-44 | 按目标版本转换请求对象（VersionedAttributes / NewVersionedAttributes / ConvertVersionedAttributes） | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/conversion.go:83` |
| K2-45 | webhook 配置管理器：informer 事件使缓存失效，lazy 重算合并配置 | X11 异步与延后 · S21 | 勉强 | 裁决 | X17 缓存与失效 · S39 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/admission/configuration/mutating_webhook_manager.go:56` |
| K2-46 | 策略型准入的分派委托（policyDispatcher + dispatcherDelegate） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/plugin/policy/generic/policy_dispatcher.go:78` |
| K2-47 | 内容协商的端点限制（negotiation.EndpointRestrictions） | X04 对接 · S06 | 贴合 | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/handlers/negotiation/negotiate.go:124` |
| K2-48 | 诊断页 Install（flagz / statusz：多版本结构化响应加纯文本） | X04 对接 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/server/flagz/flagz.go:66` |
| K2-49 | watch 响应的流式处理循环（WatchServer + TimeoutFactory + 帧写入器） | X01 插件 · S01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/endpoints/handlers/watch.go:362` |
| K2-50 | 加密配置热加载（DynamicEncryptionConfigContent 轮询哈希、校验健康、再换 DynamicTransformers） | X06 先验后提交 · S11 | 贴合 | 一致 | X06 先验后提交 · S11 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/options/encryptionconfig/controller/controller.go:42` |
| K2-51 | 存储就绪钩子（StorageReadinessHook / rest.StorageWithReadiness） | X02 自注册与装配 · S14 | 勉强 | 一致 | X02 自注册与装配 · S14 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/storage_readiness_hook.go:33` |
| K2-52 | 存储版本屏障（storageversion.Manager + WithStorageVersionPrecondition） | X10 发布与下线 · S15 | 勉强 | 裁决 | X10 发布与下线 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/filters/storageversion.go:44` |
| K2-53 | API 发现的两套渠道（discovery.GroupManager 与 aggregated.ResourceManager，加内容协商分流） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/endpoints/discovery/root.go:36` |
| K2-54 | 静态版与动态版成对构造（New 转调 NewDynamic，传入 XxxFunc / XxxProvider） | 目录外 · 照抄的样板骨架 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/authentication/request/x509/x509.go:136` |
| K2-55 | 出站 http.RoundTripper 包装链（rest.Config.Wrap 与自定义 RoundTripper） | 候选 C11 堆叠委托 | 贴合 | 裁决 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/util/x509metrics/server_cert_deprecations.go:101` |

<a id="k3"></a>

## K3 apiserver 存储与注册表

清点到 49 条，计入 45 条，其中归进 14 个构形 35（77.8%），归进候选 5 条，目录外 5 条。

第二轮（17 个构形）：计入 35 条，其中归进构形 30（85.7%），归进候选 2 条，目录外 3 条。

第三轮（55 个变体）：筛查者点到 4 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K3-01 | 通用 REST 存储骨架（registry.Store + CompleteWithOptions） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/registry/store.go:101` |
| K3-02 | 资源策略接口与固定处理环节（RESTCreateStrategy / RESTUpdateStrategy / RESTDeleteStrategy + BeforeCreate/BeforeUpdate/BeforeDelete） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/create.go:41` |
| K3-03 | Store 的事务式钩子（BeginCreate/BeginUpdate + FinishFunc，AfterCreate/AfterUpdate/AfterDelete，Decorator） | X12 钩子 · S22 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/registry/store.go:61` |
| K3-04 | rest.Storage 与可选能力接口（Getter / Lister / Creater / Updater / Watcher / Connecter ...） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/rest.go:58` |
| K3-05 | RESTOptionsGetter 与 StorageDecorator（按资源决定底层存储怎么搭） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/storage_decorator.go:30` |
| K3-06 | 统一存储接口 storage.Interface（etcd3 store / Cacher 前的 CacheDelegator / DryRunnableStorage 分层） | 候选 C11 堆叠委托 | 贴合 | 裁决 | X12 钩子 · S41 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/interfaces.go:176` |
| K3-07 | GuaranteedUpdate 与 UpdateFunc（读-改-写重试循环） | X07 重试与升级 · S13 | 贴合 | 一致 | X07 重试与升级 · S13 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/storage/interfaces.go:115` |
| K3-08 | CacheDelegator 的缓存或直连决策（ShouldDelegate*） | X04 对接 · S06 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/delegator/interface.go:38` |
| K3-09 | Cacher 监视缓存流水线（Reflector → watchCache → dispatchEvents → cacheWatcher） | X12 钩子 · S20 | 勉强 | 一致 | X17 缓存与失效 · 要新变体 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/cacher.go:264` |
| K3-10 | etcd3 watchChan 事件流水线（sync → startWatching → processEvents → transform） | 不计入 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/etcd3/watcher.go:103` |
| K3-11 | 静态加密变换器 value.Transformer（PrefixTransformer 按前缀选实现） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/value/transformer.go:59` |
| K3-12 | KMS 信封加密（envelope.Service v1 / kmsservice.Service v2 + envelopeTransformer） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/value/encrypt/envelope/envelope.go:42` |
| K3-13 | KMS 插件一侧：实现 service.Service，再由 GRPCService 对外提供 KeyManagementService | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/kms/pkg/service/interface.go:22` |
| K3-14 | 存储错误码与 API 错误翻译（StorageError / Interpret*Error） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/errors.go:34` |
| K3-15 | 按标签和字段筛选与触发索引（SelectionPredicate / AttrFunc / IndexerFuncs / Indexers） | X03 表驱动 · S28 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/selection_predicate.go:35` |
| K3-16 | 存储实现共用的一套测试用例（storage/testing 的 RunTestXxx） | 目录外 · 测试与守门手段 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/testing/store_tests.go:52` |
| K3-17 | 存储后端工厂（storagebackend.Config + factory.Create / CreateHealthCheck / CreateReadyCheck / CreateProber / CreateMonitor） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/storagebackend/factory/factory.go:33` |
| K3-18 | 不安全删除损坏对象流程（CorruptObjectDeleterProvider / corruptObjectDeleter，特性开关 AllowUnsafeMalformedObjectDeletion） | X07 重试与升级 · S12 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/rest.go:414` |
| K3-19 | 存储版本上报（storageversion.Manager / ResourceInfo） | X02 自注册与装配 · S32 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storageversion/manager.go:54` |
| K3-20 | 缓存附属后台组件（compactor / progress requester / consistency Checker / timeBudget / ready 状态机） | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/cacher.go:440` |
| K3-21 | 指标注册（包内 sync.Once + RegisterMetrics，由 init 触发） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/storage/value/metrics.go:102` |
| K3-22 | 资源版本抽象 storage.Versioner（APIObjectVersioner）与分页 continue 令牌 | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/interfaces.go:53` |
| K3-23 | CEL 环境集（environment.EnvSet + VersionedOptions，NewExpressions / StoredExpressions 两种环境） | X04 对接 · 要新变体 | 勉强 | 一致 | X04 对接 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/cel/environment/environment.go:71` |
| K3-24 | CEL 函数库（library.Library：LibraryName / Types / declarations，登记在 KnownLibraries） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/cel/library/libraries.go:24` |
| K3-25 | CEL 成本估算（library.CostEstimator 的 EstimateCallCost / CallCost） | X01 插件 · S01 | 勉强 | 裁决 | X13 限额与流控 · 要新变体 | 勉强 | S49 硬上限 · 勉强 | `staging/src/k8s.io/apiserver/pkg/cel/library/cost.go:61` |
| K3-26 | CEL 自定义类型包装（ref.Val 实现：CIDR / IP / URL / Quantity / Semver / Format） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/cel/cidr.go:36` |
| K3-27 | CEL 的 Schema 适配器与值转换（common.Schema / SchemaOrBool，TypedToVal / UnstructuredToVal / SchemalessTypedToVal） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/cel/common/adaptor.go:22` |
| K3-28 | 声明式校验可选接入（rest.DeclarativeValidationStrategy / DeclarativeValidation） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/validate.go:42` |
| K3-29 | 特性开关登记（kube_features.go 的常量 + defaultVersionedKubernetesFeatureGates） | X03 表驱动 | 勉强 | 一致 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/features/kube_features.go:78` |
| K3-30 | API 组的安装与代码生成标注（install.Install + register.go 的 SchemeBuilder + doc.go 的 +k8s: 标签） | X02 自注册与装配 · S32 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/apis/example/install/install.go:29` |
| K3-31 | 配额计算器（quota.Evaluator / Registry / Configuration） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/quota/v1/interfaces.go:45` |
| K3-32 | 请求级警告通道（warning.Recorder 放进 context，strategy.WarningsOnCreate/Update 经 AddWarning 汇入） | 目录外 · 进度、指标与旁路信息 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/apiserver/pkg/warning/context.go:32` |
| K3-33 | 对等 apiserver 端点租约（PeerEndpointLeaseReconciler + PeerEndpointLeaseController） | 候选 C05 看门狗与期限 | 勉强 | 裁决 | X16 期限与心跳 · S37 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/reconcilers/peer_endpoint_lease.go:61` |
| K3-34 | 配置文件类型的加载与校验（apis/apiserver：install → 严格解码 → 默认值 → 转内部类型 → Validate*Configuration） | X04 对接 · S07 | 贴合 | 一致 | 候选 C02 读入即校验 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/apis/apiserver/load/load.go:37` |
| K3-35 | etcd 压缩协调（compactRevKey 乐观竞争 + 按 endpoint 和 transport 共享 compactor） | X07 重试与升级 · S13 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/etcd3/compact.go:35` |
| K3-36 | stale 标志驱动的重写（Transformer 返回 stale，GuaranteedUpdate 不比较相等直接写回） | 目录外 · 新旧并存与多形态 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/value/transformer.go:49` |
| K3-37 | List/Get 的 resourceVersion 语义（ListOptions.ResourceVersion + ResourceVersionMatch，ValidateListOptions） | X04 对接 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/interfaces.go:371` |
| K3-38 | 缓存的一致性读等待（waitUntilFreshLocked + ConditionalProgressRequester） | 目录外 · 缓存与失效 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/watch_cache.go:318` |
| K3-39 | 慢 watcher 处置（dispatchTimeoutBudget + cacheWatcher.add 超时踢掉 + forget(graceful)） | 候选 C05 看门狗与期限 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/time_budget.go:45` |
| K3-40 | 书签事件与进度通知（etcd progressNotify → watchCache.UpdateResourceVersion → bookmarkWatchers 时间桶 → cacheWatcher） | X12 钩子 · S20 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/interfaces.go:333` |
| K3-41 | watchCacheInterval 的事件来源（cacheIntervalSource：history / snapshot / lazy snapshot） | X01 插件 · S01 | 贴合 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/watch_cache_interval.go:28` |
| K3-42 | 缓存存储的 Indexer / Snapshot / Snapshotter（store.Indexer 的 B 树实现与按 RV 的快照） | X01 插件 · S01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/store/store.go:61` |
| K3-43 | Cacher 的 ready 状态机与失败后重建（Pending / Ready / Stopped + wait.Until(startCaching)） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/ready.go:43` |
| K3-44 | cachingObject（runtime.CacheableObject：同一对象的各种序列化只算一次） | 不计入 | — | 裁决 | X17 缓存与失效 · S38 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/storage/cacher/caching_object.go:36` |
| K3-45 | 两阶段删除流程（Store.Delete → BeforeDelete → updateForGracefulDeletionAndFinalizers → Storage.Delete → finalizeDelete） | X10 发布与下线 · S15 | 贴合 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/registry/store.go:1203` |
| K3-46 | 级联删除选项落到对象上（PropagationPolicy / OrphanDependents → FinalizerOrphanDependents / FinalizerDeleteDependents） | 候选 C13 分层覆盖的参数来源 | 勉强 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/registry/store.go:955` |
| K3-47 | Store 共用的 REST 测试器（resttest.Tester / generic/testing.Tester） | 目录外 · 测试与守门手段 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/resttest/resttest.go:47` |
| K3-48 | 表格输出转换（rest.TableConvertor，Store.TableConvertor 必填） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/rest.go:164` |
| K3-49 | CEL 延迟求值字段表（lazy.MapValue + GetFieldFunc） | 候选 C06 惰性物化 | 贴合 | 一致 | 候选 C06 惰性物化 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/cel/lazy/lazy.go:30` |

<a id="k4"></a>

## K4 kube-apiserver 组装、各资源与扩展 API

清点到 36 条，计入 36 条，其中归进 14 个构形 29（80.6%），归进候选 3 条，目录外 4 条。

第二轮（17 个构形）：计入 34 条，其中归进构形 33（97.1%），归进候选 1 条，目录外 0 条。

第三轮（55 个变体）：筛查者点到 3 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K4-01 | 按 API 组提供存储的 RESTStorageProvider | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/controlplane/apiserver/apis.go:42` |
| K4-02 | 资源策略 Strategy（pkg/registry/*/strategy.go） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/create.go:41` |
| K4-03 | 资源存储装配 genericregistry.Store（storage/storage.go 里的 NewREST） | X03 表驱动 · S24 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/generic/registry/store.go:101` |
| K4-04 | 子资源存储（xxx/status、xxx/scale、pods/log 等） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `pkg/registry/apps/rest/storage_apps.go:62` |
| K4-05 | 按资源逐个装配的 apiserver 服务链 CreateServerChain（delegation） | X01 插件 · S04 | 贴合 | 裁决 | X12 钩子 · S41 | 勉强 | — | `cmd/kube-apiserver/app/server.go:185` |
| K4-06 | 准入插件注册 admission.Plugins.Register 与 AllOrderedPlugins | X02 自注册与装配 · S32 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `pkg/kubeapiserver/options/plugins.go:72` |
| K4-07 | 准入插件接口 MutationInterface / ValidationInterface（Handles / Admit / Validate） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/admission/interfaces.go:130` |
| K4-08 | 准入插件按需注入依赖 WantsXxx / SetXxx / ValidateInitialization | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/admission/initializer/interfaces.go:35` |
| K4-09 | 配额评估器 quota.Evaluator 与 Registry | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/quota/v1/interfaces.go:45` |
| K4-10 | 授权器按模式拼成链（authorizer.Authorizer、modes） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `pkg/kubeapiserver/authorizer/modes/modes.go:22` |
| K4-11 | 认证器拼成 union（authenticator.Token / Request） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `pkg/kubeapiserver/authenticator/config.go:107` |
| K4-12 | RESTStorageProvider 兼任 PostStartHookProvider（组启动后钩子） | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/server/hooks.go:57` |
| K4-13 | PostStartHook 启动后台控制器（AddPostStartHookOrDie） | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `pkg/controlplane/apiserver/server.go:145` |
| K4-14 | 配置三段式 Options → Complete → Config → Complete → New | X14 上下文契约 · S31 | 勉强 | 一致 | X14 上下文契约 · S31 | 勉强 | — | `pkg/controlplane/apiserver/options/options.go:106` |
| K4-15 | CRD 动态服务与 CRD 状态控制器（crdHandler、条件控制器） | 候选 C06 惰性物化 | 勉强 | 裁决 | X17 缓存与失效 · S38 | 勉强 | — | `staging/src/k8s.io/apiextensions-apiserver/pkg/apiserver/customresource_handler.go:91` |
| K4-16 | 聚合 APIService 代理（apiServiceHandler、proxyHandlers） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | S52 对接方参数表 · 勉强 | `staging/src/k8s.io/kube-aggregator/pkg/apiserver/apiserver.go:303` |
| K4-17 | Pod Security 检查注册 addCheck / Check / VersionedCheck | X02 自注册与装配 · S32 | 贴合 | 一致 | X02 自注册与装配 · S32 | 贴合 | — | `staging/src/k8s.io/pod-security-admission/policy/checks.go:27` |
| K4-18 | EndpointReconciler 三种实现（reconcilers） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/controlplane/reconcilers/reconcilers.go:27` |
| K4-19 | ServiceAccount 令牌的 TokenGenerator 与 Validator[PrivateClaims] | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/serviceaccount/jwt.go:233` |
| K4-20 | 存储版本覆盖表 ResourceEncodingOverrides（StorageFactoryConfig） | X03 表驱动 · S05 | 贴合 | 一致 | X03 表驱动 · S05 | 勉强 | — | `pkg/kubeapiserver/default_storage_factory_builder.go:97` |
| K4-21 | API 组的 install.Install(scheme) 与 AddToScheme | X02 自注册与装配 · S32 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/sample-apiserver/pkg/apis/wardle/install/install.go:28` |
| K4-22 | RBAC 引导策略表（bootstrappolicy 与 addControllerRole） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S23 | 勉强 | — | `plugin/pkg/auth/authorizer/rbac/bootstrappolicy/controller_policy.go:36` |
| K4-23 | 声明式校验 rest.DeclarativeValidation（DeclarativeValidationConfig） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/validate.go:64` |
| K4-24 | 特性门控字段清理 DropDisabledFields（PrepareFor* 中调用） | 目录外 · 特性开关 | — | 一致 | X04 对接 · S29 | 勉强 | — | `pkg/registry/core/pod/strategy.go:95` |
| K4-25 | 扩展 apiserver 自带准入插件与初始化器（sample-apiserver 的 BanFlunder / wardleinitializer） | X12 钩子 · S22 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/sample-apiserver/pkg/cmd/server/start.go:182` |
| K4-26 | 条件控制器模板（queue + syncFn + processNextWorkItem） | X11 异步与延后 · S21 | 贴合 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `staging/src/k8s.io/apiextensions-apiserver/pkg/controller/finalizer/crd_finalizer.go:67` |
| K4-27 | CRD 版本转换器 crConverterInterface（None / Webhook） | X01 插件 | 贴合 | 一致 | X01 插件 | 勉强 | — | `staging/src/k8s.io/apiextensions-apiserver/pkg/apiserver/conversion/converter.go:109` |
| K4-28 | 结构化 schema 处理流水线（Structural 与 pruning / defaulting / objectmeta / listtype / cel） | X03 表驱动 · S28 | 贴合 | 裁决 | X03 表驱动 · S28 | 贴合 | — | `staging/src/k8s.io/apiextensions-apiserver/pkg/apiserver/schema/structural.go:27` |
| K4-29 | 准入插件的配置文件（Register 工厂收 config io.Reader + apis/install/validation） | 候选 C02 读入即校验 | 贴合 | 裁决 | 候选 C02 读入即校验 | 勉强 | — | `plugin/pkg/admission/eventratelimit/admission.go:39` |
| K4-30 | RBAC policybased 存储包装器（防提权） | 候选 C11 堆叠委托 | 贴合 | 一致 | X12 钩子 · S41 | 贴合 | — | `pkg/registry/rbac/role/policybased/storage.go:44` |
| K4-31 | Node 授权器的关系图（Graph + graphPopulator 事件处理） | 目录外 · 缓存与失效 | — | 裁决 | 不计入 | — | — | `plugin/pkg/auth/authorizer/node/graph_populator.go:42` |
| K4-32 | 按节点身份与资源类型分派的节点限制（NodeAuthorizer.Authorize / NodeRestriction.Admit） | X01 插件 · S02 | 勉强 | 一致 | 不计入 | — | — | `plugin/pkg/auth/authorizer/node/node_authorizer.go:119` |
| K4-33 | Service 的 IP 与端口分配器（allocator.Interface、ipallocator、portallocator、Repair） | 目录外 · 对账与重启恢复 | — | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/registry/core/service/allocator/interfaces.go:21` |
| K4-34 | rest.Connecter 连接型子资源（proxy、exec、attach、portforward） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/apiserver/pkg/registry/rest/rest.go:334` |
| K4-35 | APF 引导配置的 EnsureStrategy（suggested / mandatory） | 目录外 · 对账与重启恢复 | — | 裁决 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/registry/flowcontrol/ensurer/strategy.go:48` |
| K4-36 | ServiceAccount 签发与公钥来源的两套实现（TokenGenerator / PublicKeysGetter，本地密钥与 externaljwt 外部签名） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/serviceaccount/jwt.go:52` |

<a id="k5"></a>

## K5 client-go 与组件公共库

清点到 66 条，计入 59 条，其中归进 14 个构形 46（78.0%），归进候选 6 条，目录外 7 条。

第二轮（17 个构形）：计入 55 条，其中归进构形 52（94.5%），归进候选 0 条，目录外 3 条。

第三轮（55 个变体）：筛查者点到 12 条，改挂到新变体 5 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K5-01 | 控制器描述符与登记表（ControllerDescriptor / NewControllerDescriptors） | X03 表驱动 · S24 | 贴合 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `cmd/kube-controller-manager/app/controller_descriptor.go:50` |
| K5-02 | 控制器规范名常量表（kube-controller-manager/names） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `cmd/kube-controller-manager/names/controller_names.go:26` |
| K5-03 | 每个控制器一份 Options（AddFlags / ApplyTo / Validate 三件套） | X01 插件 · S01 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `cmd/kube-controller-manager/app/options/options.go:68` |
| K5-04 | 控制器可选能力接口（Debuggable / HealthCheckable） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/controller-manager/controller/interfaces.go:36` |
| K5-05 | 领导者迁移（leadermigration：FilterFunc 按名字分锁） | X03 表驱动 · S05 | 勉强 | 一致 | X03 表驱动 · S05 | 勉强 | — | `staging/src/k8s.io/controller-manager/pkg/leadermigration/migrator.go:36` |
| K5-06 | 云控制器管理器的 InitFunc 构造器表（ControllerInitFuncConstructor） | X03 表驱动 · S24 | 勉强 | 裁决 | X02 自注册与装配 · S32 | 勉强 | — | `staging/src/k8s.io/cloud-provider/app/controllermanager.go:368` |
| K5-07 | REST 请求构造器与 Do/Into 流水线（rest.Request、RESTClient） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/client-go/rest/client.go:87` |
| K5-08 | 传输层 RoundTripper 包装链（transport.WrapperFunc / HTTPWrappersForConfig） | 候选 C11 堆叠委托 | 贴合 | 裁决 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/client-go/transport/transport.go:309` |
| K5-09 | 认证提供者插件登记（rest.RegisterAuthProviderPlugin） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `staging/src/k8s.io/client-go/rest/plugin.go:41` |
| K5-10 | 可替换的指标挂钩（client-go 定义接口，component-base 注入 Prometheus 实现） | X01 插件 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/client-go/tools/metrics/metrics.go:206` |
| K5-11 | client-go 特性开关表（features/known_features.go + KUBE_FEATURE_ 环境变量） | X03 表驱动 · S05 | 勉强 | 一致 | X03 表驱动 · S28 | 勉强 | — | `staging/src/k8s.io/client-go/features/known_features.go:111` |
| K5-12 | 生成的类型化客户端与 fake（client-gen / gentype） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 贴合 | — | `staging/src/k8s.io/client-go/gentype/type.go:68` |
| K5-13 | 假客户端的 Reactor 链（testing.Fake / ObjectTracker） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 勉强 | — | `staging/src/k8s.io/client-go/testing/fake.go:50` |
| K5-14 | Informer 数据流水线（Reflector → DeltaFIFO → Indexer → 事件处理器） | X09 数据流图 · P03 | 勉强 | 一致 | X17 缓存与失效 · 要新变体 | 勉强 | — | `staging/src/k8s.io/client-go/tools/cache/listwatch.go:109` |
| K5-15 | 生成的 informer、lister 与 SharedInformerFactory（informer-gen / lister-gen） | 不计入 | — | 裁决 | X03 表驱动 · S30 | 贴合 | — | `staging/src/k8s.io/client-go/informers/factory.go:244` |
| K5-16 | 服务端应用配置（applyconfigurations / ExtractXxx） | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/client-go/applyconfigurations/core/v1/pod.go:53` |
| K5-17 | 代码生成标记与生成脚本（+genclient、kube_codegen.sh、update/verify-codegen） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 贴合 | — | `staging/src/k8s.io/sample-controller/hack/update-codegen.sh:49` |
| K5-18 | 控制器标准写法：事件回调只入队，工作协程出队同步（workqueue + syncHandler） | X11 异步与延后 · S21 | 贴合 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `staging/src/k8s.io/sample-controller/controller.go:122` |
| K5-19 | 选主锁接口（resourcelock.Interface + LeaderCallbacks） | 目录外 · 期限、租约与心跳 | — | 一致 | X01 插件 · S01 | 勉强 | S48 并发名额 · 勉强 | `staging/src/k8s.io/client-go/tools/leaderelection/resourcelock/interface.go:81` |
| K5-20 | 组件配置的版本化布局（内部类型 + v1alpha1 + defaults/conversion/register + zz_generated） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/controller-manager/config/v1alpha1/doc.go:18` |
| K5-21 | 按控制器名取独立身份的客户端（ControllerClientBuilder / ControllerContext.NewClient） | 目录外 · 身份、凭据与权限 | — | 一致 | X01 插件 | 勉强 | — | `staging/src/k8s.io/controller-manager/pkg/clientbuilder/client_builder.go:29` |
| K5-22 | 云厂商接口的可选能力访问器（cloudprovider.Interface 返回 (X, bool)） | X01 插件 · S01 | 贴合 | 裁决 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/cloud-provider/cloud.go:43` |
| K5-23 | 云厂商工厂登记表（RegisterCloudProvider / InitCloudProvider） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `staging/src/k8s.io/cloud-provider/plugins.go:44` |
| K5-24 | 日志格式登记表（logsapi.RegisterLogFormat / LogFormatFactory） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `staging/src/k8s.io/component-base/logs/api/v1/registry.go:73` |
| K5-25 | 指标定义与稳定性等级（metrics.NewCounter 等 + StabilityLevel + KubeRegistry） | 候选 C06 惰性物化 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/component-base/metrics/counter.go:51` |
| K5-26 | 节点声明特性登记（nodedeclaredfeatures.AllFeatures / types.Feature） | X01 插件 · S01 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/component-helpers/nodedeclaredfeatures/types/types.go:39` |
| K5-27 | 远程命令流协议版本分派（streamProtocolHandler V1–V5 + FallbackExecutor） | X04 对接 · S06 | 贴合 | 一致 | X04 对接 · S06 | 贴合 | — | `staging/src/k8s.io/client-go/tools/remotecommand/remotecommand.go:57` |
| K5-28 | kubeconfig 加载—合并—覆盖链（ClientConfigLoadingRules → DirectClientConfig → DeferredLoadingClientConfig） | 候选 C13 分层覆盖的参数来源 | 贴合 | 一致 | 不计入 | — | S50 分层取值 · 勉强 | `staging/src/k8s.io/client-go/tools/clientcmd/loader.go:67` |
| K5-29 | 控制器管理器主干启动流程（Options → Config → Complete → Run） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `cmd/kube-controller-manager/app/controllermanager.go:109` |
| K5-30 | 事件广播与落库后端（EventBroadcaster + EventSink） | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/client-go/tools/record/event.go:130` |
| K5-31 | 发现客户端的缓存装饰（CachedDiscoveryInterface：内存 / 磁盘 + DeferredDiscoveryRESTMapper） | 候选 C11 堆叠委托 | 勉强 | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `staging/src/k8s.io/client-go/discovery/discovery_client.go:207` |
| K5-32 | 无类型客户端的平行三件套（dynamic / metadata：client + informer + lister） | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/client-go/dynamic/interface.go:29` |
| K5-33 | 证书管理器（certificate.Manager / Store：自动申请与轮换客户端证书） | 不计入 | — | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/client-go/util/certificate/certificate_manager.go:121` |
| K5-34 | 云控制器管理器的 Webhook 登记（WebhookConfig / RegisterWebhook） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/cloud-provider/app/builder.go:80` |
| K5-35 | 工作队列三层叠加（workqueue：Typed → Delaying → RateLimiting） | X11 异步与延后 | 勉强 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `staging/src/k8s.io/client-go/util/workqueue/queue.go:190` |
| K5-36 | 可组合的重试限速器（TypedRateLimiter：When / Forget / NumRequeues） | X01 插件 · S03 | 贴合 | 裁决 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `staging/src/k8s.io/client-go/util/workqueue/default_rate_limiters.go:30` |
| K5-37 | 冲突重试写法（retry.RetryOnConflict / OnError + 预设退避） | X07 重试与升级 · S13 | 贴合 | 一致 | X07 重试与升级 · S13 | 贴合 | — | `staging/src/k8s.io/client-go/util/retry/util.go:103` |
| K5-38 | 客户端限流与退避两道闸（flowcontrol.RateLimiter + BackoffManager/URLBackoff） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S47 按键限速 · 勉强 | `staging/src/k8s.io/client-go/util/flowcontrol/throttle.go:39` |
| K5-39 | 警告处理器（rest.WarningHandler：默认处理器 + 每请求覆盖） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 | 勉强 | — | `staging/src/k8s.io/client-go/rest/warnings.go:32` |
| K5-40 | Reflector 断线后的续看规则（resourceVersion、书签、过期后重新全量列出） | X07 重试与升级 · S12 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/client-go/tools/cache/reflector.go:71` |
| K5-41 | Store / Indexer / Queue / DeltaFIFO 的分层分工 | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/client-go/tools/cache/store.go:41` |
| K5-42 | 周期性重放（resync：Reflector.ShouldResync → Store.Resync → Sync 增量） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `staging/src/k8s.io/client-go/tools/cache/reflector.go:445` |
| K5-43 | 事件处理器的注册与注销（ResourceEventHandlerRegistration / processorListener） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 贴合 | — | `staging/src/k8s.io/client-go/tools/cache/shared_informer.go:268` |
| K5-44 | 选主租约的参数约束、续期与丢失后的处置（LeaderElector.Run / acquire / renew） | 候选 C05 看门狗与期限 | 勉强 | 一致 | X16 期限与心跳 · S37 | 贴合 | — | `staging/src/k8s.io/client-go/tools/leaderelection/leaderelection.go:76` |
| K5-45 | 事件关联器：去重、聚合与限速（EventCorrelator） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/client-go/tools/record/events_cache.go:405` |
| K5-46 | 三档 watch 容错（UntilWithoutRetry / Until+RetryWatcher / UntilWithSync） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `staging/src/k8s.io/client-go/tools/watch/until.go:56` |
| K5-47 | 端口转发的 Dialer 主备回退（portforward：SPDY / 隧道 / FallbackDialer） | X07 重试与升级 · S12 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/client-go/tools/portforward/fallback_dialer.go:31` |
| K5-48 | 凭据缓存与到期/401 刷新（exec 插件 Authenticator、cachingTokenSource 读 token 文件） | 目录外 · 身份、凭据与权限 | — | 裁决 | X17 缓存与失效 · S40 | 勉强 | — | `staging/src/k8s.io/client-go/plugin/pkg/client/auth/exec/exec.go:263` |
| K5-49 | 证书与 CA 轮换并重置连接（dynamicClientCert + connrotation + atomicTransportHolder） | X06 先验后提交 · S11 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/client-go/transport/cert_rotation.go:41` |
| K5-50 | TLS 传输缓存（tlsTransportCache：按配置键复用 http.Transport） | 目录外 · 缓存与失效 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/client-go/transport/cache.go:39` |
| K5-51 | RESTMapper 的延迟初始化与失效重试（DeferredDiscoveryRESTMapper）及装饰链 | 目录外 · 缓存与失效 | — | 裁决 | X17 缓存与失效 | 勉强 | — | `staging/src/k8s.io/client-go/restmapper/discovery.go:218` |
| K5-52 | 接口的 WithContext 孪生版本与 ToXxxWithContext 适配器 | X04 对接 · 要新变体 | 勉强 | 一致 | X04 对接 | 勉强 | — | `staging/src/k8s.io/client-go/discovery/discovery_client.go:118` |
| K5-53 | OpenAPI 客户端与缓存包装（openapi.Client / cached.Client / TypeConverter） | 候选 C11 堆叠委托 | 勉强 | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `staging/src/k8s.io/client-go/openapi/client.go:31` |
| K5-54 | 证书管理器的轮换时间点与失败退避（certificate.Manager.run / nextRotationDeadline） | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/client-go/util/certificate/certificate_manager.go:416` |
| K5-55 | 组件租约心跳控制器（component-helpers/apimachinery/lease.Controller） | 不计入 | — | 一致 | X16 期限与心跳 · S37 | 勉强 | — | `staging/src/k8s.io/component-helpers/apimachinery/lease/controller.go:49` |
| K5-56 | RBAC 角色与绑定的对账适配器（RuleOwner / RoleBinding 接口 + Reconcile*Options） | X04 对接 · S07 | 贴合 | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `staging/src/k8s.io/component-helpers/auth/rbac/reconciliation/reconcile_role.go:46` |
| K5-57 | 控制器共用的 Workload 构建器（workloadbuilder：WorkloadItem 树 → Builder.Validate / BuildWorkload / NewPodGroup） | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/component-helpers/scheduling/schedulingv1/workloadbuilder/builder.go:76` |
| K5-58 | 组件的有效版本与模拟版本登记表（ComponentGlobalsRegistry / EffectiveVersion） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/component-base/compatibility/registry.go:114` |
| K5-59 | 指标的废弃与隐藏生命周期（DeprecatedVersion / shouldHide / --show-hidden-metrics-for-version） | 目录外 · 特性开关 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/component-base/metrics/registry.go:47` |
| K5-60 | KCM 控制器构造函数的统一写法与启停顺序（newControllerLoop / InformersStarted / RunControllers） | X02 自注册与装配 · 要新变体 | 贴合 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `cmd/kube-controller-manager/app/controller_utils.go:54` |
| K5-61 | 云控制器的 startXxxController 写法（配置开关 → 能力检查 → 构造 → go Run → 返回 (nil, true, nil)） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/cloud-provider/app/core.go:42` |
| K5-62 | 编入二进制的卷插件探测表（probeControllerVolumePlugins + 按能力接口过滤） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `cmd/kube-controller-manager/app/plugins.go:89` |
| K5-63 | 命名健康检查的登记（MutableHealthzHandler + NamedPingChecker / NamedHealthChecker） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/controller-manager/pkg/healthz/handler.go:32` |
| K5-64 | CloudControllerManager 命令构造器（CommandBuilder：厂商定制入口） | 目录外 · 照抄的样板骨架 | — | 裁决 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/cloud-provider/app/builder.go:46` |
| K5-65 | main 里用空白导入启用可选能力（import _ 触发 init 登记） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `cmd/kube-controller-manager/controller-manager.go:28` |
| K5-66 | 自定义命令行值类型（component-base/cli/flag：实现 pflag.Value） | X01 插件 · S01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/component-base/cli/flag/map_string_bool.go:54` |

<a id="k6"></a>

## K6 控制器

清点到 53 条，计入 48 条，其中归进 14 个构形 35（72.9%），归进候选 5 条，目录外 8 条。

第二轮（17 个构形）：计入 46 条，其中归进构形 40（87.0%），归进候选 1 条，目录外 5 条。

第三轮（55 个变体）：筛查者点到 5 条，改挂到新变体 4 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K6-01 | 工作队列 + syncHandler 单键同步循环（workqueue / processNextWorkItem / syncHandler） | X11 异步与延后 | 勉强 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/controller/replicaset/replica_set.go:627` |
| K6-02 | 控制器 Run 生命周期：先等缓存同步、再起 worker、退出时关队列（Run(ctx, workers)） | X10 发布与下线 · S15 | 勉强 | 裁决 | X02 自注册与装配 · S14 | 勉强 | — | `pkg/controller/replicaset/replica_set.go:275` |
| K6-03 | informer 事件处理函数 + 墓碑还原（ResourceEventHandlerFuncs / DeletedFinalStateUnknown） | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 贴合 | — | `pkg/controller/replicaset/replica_set.go:349` |
| K6-04 | 期望值 expectations：发出创建/删除后先等 informer 观察到再继续（ControllerExpectations） | X11 异步与延后 · 要新变体 | 勉强 | 裁决 | X17 缓存与失效 · 要新变体 | 勉强 | — | `pkg/controller/controller_utils.go:155` |
| K6-05 | ControllerRef 认领：Claim / Adopt / Release（ControllerRefManager） | 目录外 · 归属、依赖与级联 | — | 一致 | 目录外 | — | — | `pkg/controller/controller_ref_manager.go:69` |
| K6-06 | 慢启动批量创建（slowStartBatch / SlowStartInitialBatchSize） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `pkg/controller/controller_utils.go:87` |
| K6-07 | 对 API 的写操作包成 Interface，分 Real 与 Fake 两份实现（PodControlInterface / StatefulPodControl / jobControlInterface / history.Interface） | X01 插件 · S01 | 勉强 | 一致 | 目录外 | — | — | `pkg/controller/controller_utils.go:470` |
| K6-08 | 版本历史：模板哈希 + collisionCount + revisionHistoryLimit 裁剪（ControllerRevision / pod-template-hash） | 目录外 · 其他 | — | 一致 | 目录外 | — | — | `pkg/controller/history/controller_history.go:199` |
| K6-09 | 按 spec 里的策略字段分派推进方式（UpdateStrategy / Strategy.Type / PodManagementPolicy） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/controller/deployment/deployment_controller.go:648` |
| K6-10 | 延时重入队：算出下一次需要看的时间，用 AddAfter 约自己（enqueueAfter / enqueueXxxAfter） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X11 异步与延后 | 勉强 | — | `pkg/controller/deployment/deployment_controller.go:420` |
| K6-11 | finalizer 保护型控制器：IsDeletionCandidate / NeedToAddFinalizer（protectionutil） | X10 发布与下线 | 勉强 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `pkg/controller/util/protectionutil/utils.go:26` |
| K6-12 | 每个控制器一份配置类型，汇入 KubeControllerManagerConfiguration（xxx/config + v1alpha1 + 转换/默认值） | X04 对接 · 要新变体 | 勉强 | 裁决 | X04 对接 · S07 | 勉强 | — | `pkg/controller/apis/config/types.go:56` |
| K6-13 | ConsistencyStore：记下自己写过的 resourceVersion，读缓存落后时先不同步（WroteAt / EnsureReady） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · S40 | 勉强 | — | `pkg/controller/util/consistency/consistency.go:28` |
| K6-14 | 按 Pod 加 finalizer 来做不丢不重的计数（Job 的 batch.JobTrackingFinalizer + uncountedTerminatedPods） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 一致 | X15 恢复与对账 · S33 | 勉强 | — | `pkg/controller/job/job_controller.go:1311` |
| K6-15 | 在共享 informer 上按需、幂等地加索引（AddPodControllerIndexer / AddPodNodeNameIndexer / AddIndexers） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/controller/controller_utils.go:1150` |
| K6-16 | status.conditions 的 Get / Set / Remove 三件套 | 不计入 | — | 一致 | 不计入 | — | — | `pkg/controller/replicaset/replica_set_utils.go:169` |
| K6-17 | 每个控制器自带 metrics 子包，用 sync.Once 的 Register 注册（xxx/metrics + legacyregistry） | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `pkg/controller/garbagecollector/metrics/metrics.go:38` |
| K6-18 | 周期扫描型循环：wait.UntilWithContext(ctx, 扫描函数, period) | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/controller/podgc/gc_controller.go:112` |
| K6-19 | 按发现结果动态增删监视器：Sync 周期做 discovery，对比后重建 monitors（GraphBuilder.syncMonitors / QuotaMonitor.SyncMonitors / namespace 删除器的 discoverResourcesFn） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/controller/garbagecollector/graph_builder.go:242` |
| K6-20 | 批处理延迟：短时间内的多次触发合并成一次同步（endpointUpdatesBatchPeriod / SyncJobBatchPeriod） | X11 异步与延后 · 要新变体 | 贴合 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `pkg/controller/endpointslice/endpointslice_controller.go:500` |
| K6-21 | 同步函数的返回值决定怎样重入队（ResourcesRemainingError / requeueAfter / workQueueItemAction / IgnorableError） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `pkg/controller/namespace/namespace_controller.go:142` |
| K6-22 | 按场景自配限速器的队列（workqueue.New...RateLimiter / FixedItemIntervalRateLimiter） | X01 插件 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `pkg/controller/podautoscaler/rate_limiters.go:26` |
| K6-23 | 按可用区限速的节点驱逐：ZoneState + RateLimitedTimedQueue + SwapLimiter | X13 限额与流控 · 要新变体 | 勉强 | 一致 | X13 限额与流控 · 要新变体 | 勉强 | S47 按键限速 · 勉强 | `pkg/controller/nodelifecycle/scheduler/rate_limited_queue.go:231` |
| K6-24 | 可取消的定时任务队列 TimedWorkerQueue，加按节点名哈希分片的 worker（tainteviction） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `pkg/controller/tainteviction/timed_workers.go:111` |
| K6-25 | 垃圾回收的依赖图：monitors → graphChanges → GraphBuilder → attemptToDelete / attemptToOrphan 两个队列 → worker | 不计入 | — | 裁决 | 目录外 | — | — | `pkg/controller/garbagecollector/garbagecollector.go:297` |
| K6-26 | 有限次重试后放弃：handleErr + maxRetries + NumRequeues | X07 重试与升级 · 要新变体 | 贴合 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 贴合 | `pkg/controller/deployment/deployment_controller.go:499` |
| K6-27 | EndpointSlice 共享库：Reconciler + EndpointSliceTracker + TriggerTimeTracker + TopologyCache + trafficdist（staging/src/k8s.io/endpointslice） | X01 插件 · S03 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `staging/src/k8s.io/endpointslice/reconciler.go:103` |
| K6-28 | CertificateController + 可插拔 handler（签名、批准控制器的共同骨架） | X07 重试与升级 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/controller/certificates/certificate_controller.go:56` |
| K6-29 | 资源配额：监视所有资源变化触发补充重算（ReplenishmentFunc / QuotaMonitor / quota.Registry） | X13 限额与流控 · 要新变体 | 勉强 | 裁决 | X13 限额与流控 · 要新变体 | 勉强 | — | `pkg/controller/resourcequota/resource_quota_controller.go:53` |
| K6-30 | attach/detach 控制器：DesiredStateOfWorld / ActualStateOfWorld + populator + reconciler + operationexecutor | X11 异步与延后 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/controller/volume/attachdetach/cache/desired_state_of_world.go:45` |
| K6-31 | 慢操作交给 GoRoutineMap 按名字去重并指数退避（scheduleOperation / runningOperations） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X11 异步与延后 · 要新变体 | 勉强 | — | `pkg/controller/volume/persistentvolume/pv_controller.go:1880` |
| K6-32 | 控制器充当 VolumeHost，用 VolumePluginMgr 加载卷插件（InitPlugins(plugins, prober, host)） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/controller/volume/attachdetach/attach_detach_controller.go:766` |
| K6-33 | Pod 找上层控制器的 finders 链（podControllerFinder / getScaleController） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `pkg/controller/disruption/disruption.go:132` |
| K6-34 | 薄封装复用：ReplicationController 用适配器把 RC 当 ReplicaSet 跑（NewBaseController + informerAdapter / clientsetAdapter） | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `pkg/controller/replicaset/replica_set.go:204` |
| K6-35 | StatefulSet 的固定身份：名字、序号、PVC 与 retention policy 每轮校验并修正（identityMatches / storageMatches / updateIdentity） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/controller/statefulset/stateful_set_utils.go:138` |
| K6-36 | 节点 CIDR 分配器：CIDRAllocator 接口 + 按类型选实现（nodeipam/ipam） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/controller/nodeipam/ipam/cidr_allocator.go:98` |
| K6-37 | 共享测试替身：pkg/controller/testutil（FakeNodeHandler / FakeRecorder / NewNode / NewPod） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/controller/testutil/test_utils.go:62` |
| K6-38 | 几个控制器靠同一个请求对象的 conditions 接力：StorageVersionMigration（Running / Succeeded / Failed 与 status.resourceVersion 检查点） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `pkg/controller/storageversionmigrator/migrationrunner.go:183` |
| K6-39 | CronJob 的调度：只补最近一次错过的时间点、按时间点算确定的 Job 名、并发策略三选一 | 不计入 | — | 一致 | 不计入 | — | — | `pkg/controller/cronjob/utils.go:100` |
| K6-40 | Deployment 的 syncDeployment 固定检查顺序（选择器、删除、暂停、回滚、扩缩容、策略分派） | X01 插件 · S04 | 勉强 | 一致 | 不计入 | — | — | `pkg/controller/deployment/deployment_controller.go:574` |
| K6-41 | 进度期限：用 Progressing 条件的三种取值判定卡住，并用 AddAfter 在到期点复查（progressDeadlineSeconds） | 候选 C05 看门狗与期限 | 贴合 | 一致 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/controller/deployment/progress.go:36` |
| K6-42 | PV 与 PVC 的双向指针与两步绑定（pv.Spec.ClaimRef / pvc.Spec.VolumeName） | X06 先验后提交 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/controller/volume/persistentvolume/pv_controller.go:98` |
| K6-43 | 控制器自己的 volumes / claims 缓存：按 resourceVersion 丢弃旧版本，写完立刻回填（storeObjectUpdate） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · 要新变体 | 勉强 | — | `pkg/controller/volume/persistentvolume/pv_controller_base.go:729` |
| K6-44 | 节点健康判定：用控制器自己观察到的时间戳加宽限期，而不是节点上报的时间（nodeHealthData / tryUpdateNodeHealth / gracePeriod） | 候选 C05 看门狗与期限 | 勉强 | 一致 | X16 期限与心跳 · S37 | 贴合 | — | `pkg/controller/nodelifecycle/node_lifecycle_controller.go:174` |
| K6-45 | 到期清理型控制器：判定到期，删除时带 UID 或 resourceVersion 前置条件（Preconditions） | 候选 C17 稳定句柄 | 勉强 | 裁决 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/controller/bootstrap/tokencleaner.go:197` |
| K6-46 | 判定「属主或节点已不存在」要过多道确认：本地图或缓存、隔离期、实时读取（absentOwnerCache / quarantineTime） | 目录外 · 缓存与失效 | — | 一致 | X17 缓存与失效 · 要新变体 | 勉强 | — | `pkg/controller/garbagecollector/garbagecollector.go:383` |
| K6-47 | 命名空间内容删除的固定顺序：先删 Pod，其余资源尽力而为，原因写进 status.conditions（deleteAllContent / namespaceConditionUpdater） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `pkg/controller/namespace/deletion/namespaced_resources_deleter.go:501` |
| K6-48 | 一个控制器里多条队列各管一类工作，各起各的 worker（recheckQueue / stalePodDisruptionQueue / volumeQueue / claimQueue / orphanQueue / missingUsageQueue） | X13 限额与流控 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `pkg/controller/disruption/disruption.go:109` |
| K6-49 | 每个命名空间保证某个对象存在：以命名空间名为 key 的补建循环（rootcacertpublisher / serviceaccounts） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/controller/certificates/rootcacertpublisher/publisher.go:189` |
| K6-50 | 由属主按模板派生子对象，带 ownerReference，并校验同名对象确实归属自己（ephemeral 卷的 PVC、resourceclaim 的 ResourceClaim） | 目录外 · 归属、依赖与级联 | — | 一致 | 目录外 | — | — | `pkg/controller/volume/ephemeral/controller.go:261` |
| K6-51 | 自己做不了就移交给外部控制器：写注解加发事件，然后等待（external provisioner / external resizer / CSI 迁移） | 候选 C12 把处理委托给进程外的实现 | 贴合 | 裁决 | 候选 C12 把处理委托给进程外的实现 | 勉强 | — | `pkg/controller/volume/expand/expand_controller.go:266` |
| K6-52 | 按 ReclaimPolicy 分派回收动作，未知值置 Failed 并发事件（reclaimVolume / recycleVolumeOperation / deleteVolumeOperation） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/controller/volume/persistentvolume/pv_controller.go:1181` |
| K6-53 | 一次性请求对象：status 一旦写入就当作终态，不再重算（ResourcePoolStatusRequest / CertificateSigningRequest） | X11 异步与延后 · S18 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `pkg/controller/resourcepoolstatusrequest/controller.go:227` |

<a id="k7"></a>

## K7 调度器与 DRA

清点到 54 条，计入 45 条，其中归进 14 个构形 38（84.4%），归进候选 4 条，目录外 3 条。

第二轮（17 个构形）：计入 42 条，其中归进构形 41（97.6%），归进候选 0 条，目录外 1 条。

第三轮（55 个变体）：筛查者点到 6 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K7-01 | 调度框架的扩展点接口（fwk.Plugin 与 PreFilterPlugin / FilterPlugin / ScorePlugin 等） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:438` |
| K7-02 | 插件注册表与工厂（runtime.Registry / PluginFactory / NewInTreeRegistry） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `pkg/scheduler/framework/runtime/registry.go:71` |
| K7-03 | 默认插件集与 MultiPoint 展开（getDefaultPlugins / expandMultiPointPlugins） | X03 表驱动 · S30 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `pkg/scheduler/apis/config/v1/default_plugins.go:32` |
| K7-04 | 插件参数 XxxArgs（类型、注册、默认值、校验四处同步） | X03 表驱动 · S28 | 勉强 | 一致 | X04 对接 · S07 | 勉强 | — | `pkg/scheduler/apis/config/types_pluginargs.go:30` |
| K7-05 | EnqueueExtensions 与 QueueingHint（EventsToRegister） | X12 钩子 · S20 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:484` |
| K7-06 | CycleState 与 StateData（插件之间在一个调度周期内传数据） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/cycle_state.go:31` |
| K7-07 | Skip 状态联动（PreFilter/PreScore/PreBindPreFlight/Bind 返回 Skip） | 候选 C14 框架持循环的遍历加回调裁决码 | 贴合 | 裁决 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:529` |
| K7-08 | 插件特性开关结构 plfeature.Features | 目录外 · 特性开关 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/framework/plugins/feature/feature.go:27` |
| K7-09 | SignPlugin 与 OpportunisticBatching（pod 签名复用调度结果） | X01 插件 · S01 | 勉强 | 裁决 | X17 缓存与失效 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:774` |
| K7-10 | 调度队列 PriorityQueue（activeQ / backoffQ / unschedulableEntities） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/backend/queue/scheduling_queue.go:98` |
| K7-11 | 调度周期与绑定周期（ScheduleOne / schedulingCycle / bindingCycle） | X05 步骤链与撤销 · S08 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `pkg/scheduler/schedule_one.go:67` |
| K7-12 | 调度器缓存 Cache 与快照 Snapshot（Assume / Forget / UpdateSnapshot） | X06 先验后提交 · S10 | 勉强 | 裁决 | X06 先验后提交 · S10 | 勉强 | — | `pkg/scheduler/backend/cache/interface.go:58` |
| K7-13 | informer 事件处理器与按需注册（addAllEventHandlers / gvkMap） | X02 自注册与装配 · S32 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `pkg/scheduler/eventhandlers.go:639` |
| K7-14 | APIDispatcher 与 APICall（异步 API 调用的合并与覆盖） | X11 异步与延后 · S18 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/api_dispatcher.go:58` |
| K7-15 | 调度器扩展 Extender（HTTP webhook） | X12 钩子 · S22 | 勉强 | 裁决 | X12 钩子 · S22 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/extender.go:27` |
| K7-16 | 抢占：preemption.Interface、Evaluator、Executor | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/scheduler/framework/preemption/preemption.go:45` |
| K7-17 | 调度 profile（KubeSchedulerProfile → profile.Map） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `pkg/scheduler/profile/profile.go:46` |
| K7-18 | 调度器组件配置 API（KubeSchedulerConfiguration：内部类型 / v1 外部类型 / 转换 / 默认值 / 校验） | X04 对接 | 勉强 | 一致 | X04 对接 · S07 | 贴合 | — | `pkg/scheduler/apis/config/types.go:100` |
| K7-19 | PodGroup 调度周期与放置插件（scheduleOnePodGroup / PlacementGenerate / PlacementScore / PlacementFeasible / PodGroupPostFilter） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | X05 步骤链与撤销 · P01 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:801` |
| K7-20 | Handle：插件拿框架服务的唯一入口（fwk.Handle 与 frameworkOptions） | 目录外 · 其他 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:844` |
| K7-21 | 可替换的共享管理器（SharedDRAManager / CSIManager / PodGroupManager / MutableSnapshotSharedLister） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/kube-scheduler/framework/listers.go:198` |
| K7-22 | Permit 等待池与 PreBind 在途表（waitingPodsMap / podsInPreBindMap） | X11 异步与延后 · S18 | 勉强 | 一致 | 不计入 | — | — | `pkg/scheduler/framework/runtime/waiting_pods_map.go:30` |
| K7-23 | nominated pod 的两遍过滤（RunFilterPluginsWithNominatedPods） | X06 先验后提交 · S11 | 勉强 | 一致 | 不计入 | — | — | `pkg/scheduler/framework/runtime/framework.go:1275` |
| K7-24 | Parallelizer 并行 Until（过滤与打分的分块并行） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/framework/parallelize/parallelism.go:68` |
| K7-25 | 插件指标：instrumented 包装与 MetricAsyncRecorder | 候选 C11 堆叠委托 | 勉强 | 一致 | X12 钩子 · S41 | 勉强 | — | `pkg/scheduler/framework/runtime/framework.go:529` |
| K7-26 | kube-scheduler 命令装配（Options → Config → CompletedConfig → Setup → Run） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `cmd/kube-scheduler/app/server.go:94` |
| K7-27 | 结构化分配器的三个变体（structured/internal 下 stable / incubating / experimental） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S04 | 勉强 | — | `staging/src/k8s.io/dynamic-resource-allocation/structured/allocator.go:189` |
| K7-28 | DRA kubelet 插件助手（kubeletplugin.DRAPlugin 接口 + Option 函数 + Start） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/dynamic-resource-allocation/kubeletplugin/draplugin.go:107` |
| K7-29 | ResourceSlice 控制器（resourceslice.Controller：按 pool 同步期望状态到 ResourceSlice 对象） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `staging/src/k8s.io/dynamic-resource-allocation/resourceslice/resourceslicecontroller.go:226` |
| K7-30 | DRA api 包：UniqueString 内部类型与各 resource API 版本的转换（conversion-gen） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/dynamic-resource-allocation/api/uniquestring.go:28` |
| K7-31 | DRA 设备元数据 API（api/metadata：内部类型 + v1alpha1/v1beta1 + install + 解码） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/dynamic-resource-allocation/api/metadata/install/install.go:31` |
| K7-32 | CEL 表达式编译缓存（cel.Cache.GetOrCompile） | 不计入 | — | 一致 | X17 缓存与失效 · S38 | 勉强 | — | `staging/src/k8s.io/dynamic-resource-allocation/cel/cache.go:52` |
| K7-33 | ResourceClaim 的 assume 与在途分配追踪（AssumeCache + inFlightAllocations） | X06 先验后提交 | 勉强 | 一致 | X06 先验后提交 · S10 | 勉强 | — | `pkg/scheduler/util/assumecache/assume_cache.go:119` |
| K7-34 | ScoreExtensions 与分数归一化（NormalizeScore / DefaultNormalizeScore） | X04 对接 · 要新变体 | 勉强 | 裁决 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/kube-scheduler/framework/interface.go:643` |
| K7-35 | NodeResources 打分策略表（nodeResourceStrategyTypeMap） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/scheduler/framework/plugins/noderesources/fit.go:65` |
| K7-36 | 函数式选项 With*（scheduler.Option / runtime.Option / queue.Option） | 目录外 · 照抄的样板骨架 | — | 一致 | X12 钩子 · S43 | 勉强 | — | `pkg/scheduler/scheduler.go:153` |
| K7-37 | 退避队列的退避时长与 ordering window（calculateBackoffDuration / backoffQOrderingWindowDuration） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/backend/queue/backoff_queue.go:249` |
| K7-38 | 三个队列之间的搬运规则（queueingStrategy：queueSkip / queueAfterBackoff / queueImmediately）与不可调度池超时强制重试 | X07 重试与升级 · 要新变体 | 勉强 | 裁决 | X07 重试与升级 · 要新变体 | 勉强 | — | `pkg/scheduler/backend/queue/scheduling_queue.go:518` |
| K7-39 | in-flight 事件记录（inFlightPods / inFlightEvents） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/backend/queue/active_queue.go:102` |
| K7-40 | Nominator（nominatedPods / nominatedPodToNode） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/scheduler/backend/queue/nominator.go:35` |
| K7-41 | PodGroup 在队列里的一致视图（workloadForest / podGroupMemberPods / pendingPodGroupPods） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/scheduler/backend/queue/workload_forest.go:37` |
| K7-42 | 调度失败的统一处置（FailureHandler / handleSchedulingFailure） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | — | `pkg/scheduler/schedule_one.go:1152` |
| K7-43 | assume 之后的撤销（unreserveAndForget：Unreserve 倒序 + ForgetPod，无过期机制） | X05 步骤链与撤销 · S08 | 贴合 | 一致 | X05 步骤链与撤销 · S08 | 勉强 | — | `pkg/scheduler/schedule_one.go:366` |
| K7-44 | Permit 等待与超时（waitingPod 的 per-plugin 定时器 / maxTimeout） | 候选 C05 看门狗与期限 | 贴合 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `pkg/scheduler/framework/runtime/framework.go:53` |
| K7-45 | 抢占的异步执行（Executor.prepareCandidateAsync / preempting / lastVictimsPendingPreemption） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X11 异步与延后 · 要新变体 | 勉强 | — | `pkg/scheduler/framework/preemption/executor.go:199` |
| K7-46 | SchedulerVolumeBinder：卷的假设、绑定与等待 PV 控制器（Find / Assume / Revert / Bind） | X06 先验后提交 · S10 | 勉强 | 裁决 | X06 先验后提交 · S10 | 勉强 | — | `pkg/scheduler/framework/plugins/volumebinding/binder.go:153` |
| K7-47 | passiveAssumeCache（volumebinding 的 PV/PVC 假设缓存，与 util/assumecache 并存的另一种 assume） | X06 先验后提交 | 勉强 | 一致 | X06 先验后提交 · S10 | 勉强 | — | `pkg/scheduler/framework/plugins/volumebinding/passive_assume_cache.go:49` |
| K7-48 | NodeInfo 的增量维护与 generation（nextGeneration / 按 generation 的增量快照） | 候选 C08 影子代际快照 | 勉强 | 一致 | X17 缓存与失效 · S40 | 勉强 | — | `pkg/scheduler/framework/types.go:532` |
| K7-49 | 缓存调试器 CacheDebugger（CacheComparer / CacheDumper，信号触发） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/scheduler/backend/cache/debugger/debugger.go:31` |
| K7-50 | Extender 的 HTTP 调用约定（动词、JSON、超时、nodeCacheCapable、ignorable） | X01 插件 · S01 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `pkg/scheduler/extender.go:399` |
| K7-51 | 调度器的选主、健康检查与启停顺序（server.Run / DelayCacheUntilActive / sched.Run） | 不计入 | — | 裁决 | 不计入 | — | — | `cmd/kube-scheduler/app/server.go:183` |
| K7-52 | DynamicResources 插件的 claim 生命周期（Reserve 假定 → PreBind 回写 → Unreserve 撤销 → 设备绑定条件与超时） | X05 步骤链与撤销 · S08 | 勉强 | 一致 | X05 步骤链与撤销 · S08 | 勉强 | — | `pkg/scheduler/framework/plugins/dynamicresources/dynamicresources.go:1473` |
| K7-53 | DRA 版本回退客户端（client.Client：按 NotFound 轮换 resource.k8s.io API 版本，并做类型转换） | X04 对接 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/dynamic-resource-allocation/client/client.go:60` |
| K7-54 | kubelet 插件助手的注册、串行化与滚动升级（registrationServer / flock 串行 / RollingUpdate） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/dynamic-resource-allocation/kubeletplugin/draplugin.go:468` |

<a id="k8"></a>

## K8 kubelet 主循环与容器生命周期

清点到 56 条，计入 54 条，其中归进 14 个构形 47（87.0%），归进候选 1 条，目录外 6 条。

第二轮（17 个构形）：计入 42 条，其中归进构形 37（88.1%），归进候选 1 条，目录外 4 条。

第三轮（55 个变体）：筛查者点到 5 条，改挂到新变体 2 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K8-01 | kubelet 主循环：syncLoop 按事件种类分派给 SyncHandler（syncLoop / syncLoopIteration） | X11 异步与延后 · S21 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/kubelet.go:284` |
| K8-02 | 每个 pod 一个 worker 的三段状态机（podWorkers / podSyncer：SyncPod、SyncTerminatingPod、SyncTerminatedPod） | X08 状态机 · P02 | 贴合 | 一致 | X08 状态机 · P02 | 勉强 | — | `pkg/kubelet/pod_workers.go:158` |
| K8-03 | 多个 pod 配置源合并成一条更新流（PodConfig / mux / merger / SourcesReady） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 勉强 | — | `pkg/kubelet/config/mux.go:27` |
| K8-04 | pod 生命周期钩子：准入、同步循环、同步三类 handler 列表（lifecycle：PodAdmitHandler / PodSyncLoopHandler / PodSyncHandler） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `pkg/kubelet/lifecycle/interfaces.go:57` |
| K8-05 | PLEG 定期重列容器并产生生命周期事件、写 pod 状态缓存（PodLifecycleEventGenerator / GenericPLEG / kubecontainer.Cache） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X17 缓存与失效 · 要新变体 | 勉强 | — | `pkg/kubelet/pleg/pleg.go:66` |
| K8-06 | kubecontainer.Runtime：kubelet 对容器运行时的统一接口（Runtime / ImageService / StreamingRuntime） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/kubelet/container/runtime.go:74` |
| K8-07 | CRI：kubelet 与运行时之间的 gRPC 接口，客户端实现和装饰层（cri-api RuntimeService/ImageManagerService、cri-client、instrumentedRuntimeService） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/cri-api/pkg/apis/services.go:118` |
| K8-08 | kuberuntime.SyncPod：先算动作再按九步执行（computePodActions / podActions / SyncPod 的 Step 1-9） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/kubelet/kuberuntime/kuberuntime_manager.go:1279` |
| K8-09 | startContainer 的四步与生命周期钩子（startContainer / HandlerRunner：PostStart、PreStop） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `pkg/kubelet/kuberuntime/kuberuntime_container.go:200` |
| K8-10 | SyncResult / SyncAction：每个运行时动作的结果记账（SyncResult / PodSyncResult） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/container/sync_result.go:111` |
| K8-11 | 把 pod 与容器信息写进运行时标签和注解，再从中读回（kuberuntime/labels.go） | 目录外 · 对账与重启恢复 | — | 一致 | 不计入 | — | — | `pkg/kubelet/kuberuntime/labels.go:97` |
| K8-12 | 探针：每个容器每种探针一个 worker，结果进 results.Manager 再推回主循环（prober.Manager / worker / results.Manager） | X11 异步与延后 · S21 | 勉强 | 一致 | X16 期限与心跳 | 勉强 | — | `pkg/kubelet/prober/prober_manager.go:75` |
| K8-13 | 探针执行器：exec / http / tcp / grpc 各自一个 Prober（pkg/probe） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/probe/exec/exec.go:41` |
| K8-14 | 状态管理器：带版本号的 pod 状态缓存，只推最新版到 apiserver（status.Manager / versionedPodStatus） | X11 异步与延后 · S21 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/kubelet/status/status_manager.go:149` |
| K8-15 | 驱逐：信号—阈值—排序函数—回收函数的四张表（eviction.Manager / signalToRankFunc / signalToNodeReclaimFuncs / signalToResource） | X03 表驱动 · S24 | 勉强 | 裁决 | X03 表驱动 · 要新变体 | 勉强 | — | `pkg/kubelet/eviction/types.go:61` |
| K8-16 | 节点状态：一串 Setter 依次改写 v1.Node（nodestatus.Setter / defaultNodeStatusFuncs） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `pkg/kubelet/nodestatus/setters.go:58` |
| K8-17 | 静态 pod 与 mirror pod：pod.Manager 维护对应关系，MirrorClient 在 apiserver 里建镜像（pod.Manager / MirrorClient） | 不计入 | — | 裁决 | 不计入 | — | — | `pkg/kubelet/pod/pod_manager.go:45` |
| K8-18 | 镜像拉取：EnsureImageExists 按 pullPolicy 决定，串行/并行拉取器与拉取凭据记录（images.ImageManager / imagePuller / ImagePullManager） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/images/types.go:49` |
| K8-19 | 垃圾回收：容器 GC 与镜像 GC 各一个周期循环，同一套 GC 对象也给驱逐用（container.GC / ImageGCManager / StartGarbageCollection） | X13 限额与流控 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/kubelet.go:1719` |
| K8-20 | Secret / ConfigMap 管理器：按变更检测策略选三种实现（util/manager.Manager：Simple / Caching / Watching） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/util/manager/manager.go:28` |
| K8-21 | kubelet HTTP 服务：路径注册 + 认证授权过滤器 + 路径到子资源的映射（server.Server / InstallAuthRequiredHandlers / GetRequestAttributes） | X03 表驱动 · S24 | 勉强 | 裁决 | X12 钩子 · S41 | 勉强 | — | `pkg/kubelet/server/server.go:320` |
| K8-22 | exec / attach / port-forward：kubelet 向运行时取流服务器 URL 再用 upgrade-aware 代理转发，流协议用 httpstream 握手（StreamingRuntime / cri-streaming Server / httpstream.Handshake） | X04 对接 · S06 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/kubelet/container/runtime.go:167` |
| K8-23 | 指标：全局指标定义集中在 metrics.Register，复杂指标用 StableCollector 在抓取时采集（kubelet/metrics + collectors） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/kubelet/metrics/metrics.go:1448` |
| K8-24 | 统计数据：cadvisor 与 CRI 两种 containerStatsProvider 择一，汇总成 Summary（stats.Provider / SummaryProvider） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/stats/provider.go:101` |
| K8-25 | 配置装载：默认值 → 命令行 → 配置文件 → drop-in 目录 → 命令行再覆盖一次（NewKubeletCommand / mergeKubeletConfigurations / kubeletConfigFlagPrecedence） | 候选 C13 分层覆盖的参数来源 | 贴合 | 一致 | 目录外 | — | S50 分层取值 · 勉强 | `cmd/kubelet/app/server.go:142` |
| K8-26 | 每个版本一个 API 包：register.go 用 SchemeBuilder 注册类型（kubelet/config 与 credentialprovider） | X02 自注册与装配 · S32 | 勉强 | 裁决 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/kubelet/config/v1beta1/register.go:32` |
| K8-27 | kubelet 的 gRPC 插件与对外服务接口：每个接口一份 .proto 加生成代码（staging kubelet/pkg/apis 下的 pluginregistration / deviceplugin / dra / dra-health / podresources / pods） | X04 对接 · S29 | 勉强 | 一致 | X04 对接 · S29 | 勉强 | — | `staging/src/k8s.io/kubelet/pkg/apis/pluginregistration/v1/api.proto:4` |
| K8-28 | 按操作系统分文件：同名函数在 _linux / _windows / _others / _unsupported 文件里各一份（Go 构建约束文件） | X01 插件 · 要新变体 | 勉强 | 一致 | X01 插件 · 要新变体 | 勉强 | — | `pkg/kubelet/nodeshutdown/nodeshutdown_manager_linux.go:82` |
| K8-29 | 定时清理：HandlePodCleanups 对比期望与实际，收拾孤儿（housekeeping / HandlePodCleanups） | X11 异步与延后 · 要新变体 | 勉强 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/kubelet/kubelet_pods.go:1236` |
| K8-30 | 准入失败的补救钩子：AdmissionFailureHandler（关键 pod 抢占） | X01 插件 · S01 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `pkg/kubelet/lifecycle/predicate.go:98` |
| K8-31 | 运行时健康：runtimeState 汇总各路错误，决定同步是否跳过与节点是否 Ready（runtimeState / addHealthCheck / updateRuntimeUp / oneTimeInitializer） | X12 钩子 · S22 | 勉强 | 裁决 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/kubelet/runtime.go:52` |
| K8-32 | Kubelet.Run 的启动顺序与后台组件（Bootstrap / Run / Start(ctx)） | X02 自注册与装配 · S14 | 勉强 | 一致 | X02 自注册与装配 · S14 | 勉强 | — | `pkg/kubelet/kubelet.go:297` |
| K8-33 | 依赖注入：Dependencies 结构体与函数式 Option（kubelet.Dependencies / Option） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | 目录外 | — | — | `pkg/kubelet/kubelet.go:294` |
| K8-34 | 容器重启与镜像拉取的退避：flowcontrol.Backoff 按键记录（crashLoopBackOff / imageBackOff） | X07 重试与升级 · 要新变体 | 贴合 | 一致 | X07 重试与升级 · 要新变体 | 勉强 | S44 退避重试 · 勉强 | `pkg/kubelet/kubelet.go:353` |
| K8-35 | 特性开关控制新行为：utilfeature.DefaultFeatureGate.Enabled(features.X) | 目录外 · 特性开关 | — | 一致 | 目录外 | — | — | `pkg/kubelet/kubelet.go:356` |
| K8-36 | pod worker 的更新合并与重试排程（podSyncStatus.pendingUpdate / activeUpdate / completeWork） | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `pkg/kubelet/pod_workers.go:336` |
| K8-37 | 终止请求：KillPodOptions、宽限期只减不增、killPodNow 的完成通知与超时（KillPodOptions / calculateEffectiveGracePeriod / killPodNow） | X11 异步与延后 · S18 | 勉强 | 一致 | X11 异步与延后 · S18 | 勉强 | — | `pkg/kubelet/pod_workers.go:55` |
| K8-38 | 同名静态 pod 按到达顺序逐个启动（startedStaticPodsByFullname / waitingToStartStaticPodsByFullname / restartRequested） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/kubelet/pod_workers.go:1046` |
| K8-39 | 生成 API 层 pod 状态：运行时状态、状态管理器、apiserver 三方合并（generateAPIPodStatus / convertStatusToAPIStatus / getPhase） | 目录外 · 归属、依赖与级联 | — | 一致 | 不计入 | — | — | `pkg/kubelet/kubelet_pods.go:1922` |
| K8-40 | kubelet 重启后从运行时与配置源重新对账（无检查点恢复：HandlePodCleanups + UpdatePod 的 RunningPod / 终止态补跑） | X11 异步与延后 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/kubelet/kubelet_pods.go:1307` |
| K8-41 | 把 v1 pod/容器翻译成 CRI 配置：通用部分 + 按平台和按主题拆开的 apply 函数（generatePodSandboxConfig / generateContainerConfig / determineEffectiveSecurityContext） | X04 对接 · S07 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/kuberuntime/kuberuntime_sandbox.go:42` |
| K8-42 | 原地调整资源（resize）的执行顺序与失败处置（computePodResizeAction / doPodResizeAction / validatePodResizeAction / updatePodContainerResources） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/kuberuntime/kuberuntime_manager.go:725` |
| K8-43 | 停容器的宽限期预算：pod 宽限期 → 覆盖值 → 扣 preStop → 扣终止顺序等待 → 至少 2 秒（killContainer / setTerminationGracePeriod / terminationOrdering） | X13 限额与流控 · 要新变体 | 勉强 | 裁决 | 不计入 | — | — | `pkg/kubelet/kuberuntime/kuberuntime_container.go:784` |
| K8-44 | 驱逐 synchronize 的固定流水线：观测 → 阈值（含宽限期、最小回收量、转换期）→ 回收节点资源 → 排序 → 一次只杀一个（managerImpl.synchronize） | X13 限额与流控 · S27 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/eviction/eviction_manager.go:256` |
| K8-45 | 内存阈值的内核通知：CgroupNotifier / ThresholdNotifier / NotifierFactory | X01 插件 · S01 | 勉强 | 裁决 | 候选 C18 压力度量加阈值触发器 | 勉强 | — | `pkg/kubelet/eviction/types.go:146` |
| K8-46 | 节点关机：向 systemd 申请延迟关机，再按 pod 优先级分批停（nodeshutdown.Manager / dbusInhibiter / podManager.killPods / groupByPriority） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | X10 发布与下线 · S16 | 勉强 | — | `pkg/kubelet/nodeshutdown/nodeshutdown_manager.go:41` |
| K8-47 | 节点心跳：状态补丁 + Lease 续约两路并行，状态只在变化或超期时才写（syncNodeStatus / tryUpdateNodeStatus / nodeLeaseController / fastNodeStatusUpdate） | 目录外 · 期限、租约与心跳 | — | 裁决 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/kubelet/kubelet_node_status.go:459` |
| K8-48 | 访问 apiserver 的客户端证书引导与轮换，及心跳失败时清理陈旧连接（buildKubeletClientConfig / buildClientCertificateManager / onHeartbeatFailure） | 目录外 · 身份、凭据与权限 | — | 一致 | 不计入 | — | — | `cmd/kubelet/app/server.go:1016` |
| K8-49 | kubelet API 的认证与授权装配：BuildAuthn（x509 / 匿名 / webhook 令牌）+ BuildAuthz（AlwaysAllow / Webhook）（cmd/kubelet/app/auth.go） | X01 插件 · S03 | 勉强 | 一致 | X01 插件 | 勉强 | — | `cmd/kubelet/app/auth.go:43` |
| K8-50 | PLEG 的 relist 调度：优先级循环、单 pod 按需 relist、健康阈值，及 Evented PLEG 重试耗尽后退回纯轮询（GenericPLEG.workerLoopIteration / RequestRelist / EventedPLEG） | X11 异步与延后 · S21 | 勉强 | 一致 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/kubelet/pleg/generic.go:192` |
| K8-51 | 探针 worker 的门控规则：初始延迟、成功/失败阈值、startup 接力 liveness/readiness、onHold 等新容器（prober.worker.doProbe） | X08 状态机 · P02 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/prober/worker.go:215` |
| K8-52 | CRI 客户端的调用约定：每个 RPC 自带超时、连接参数固定、连上先验证、流式列表遇 Unimplemented 就退回一元调用（remoteRuntimeService / remoteImageService） | X04 对接 · S06 | 勉强 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `staging/src/k8s.io/cri-client/pkg/remote_runtime.go:96` |
| K8-53 | 容器日志读取：按首行自动识别 CRI / Docker JSON 两种格式，支持 tail、since、limit、follow（cri-client/pkg/logs.ReadLogs） | X01 插件 · S04 | 贴合 | 一致 | X04 对接 · S07 | 勉强 | — | `staging/src/k8s.io/cri-client/pkg/logs/logs.go:118` |
| K8-54 | 对象存储层：util/manager.Store 的两种实现（TTL 缓存 objectStore / watch 缓存 objectCache），按引用计数与空闲回收 | X10 发布与下线 · S15 | 勉强 | 一致 | X17 缓存与失效 | 勉强 | — | `pkg/kubelet/util/manager/manager.go:49` |
| K8-55 | predicateAdmitHandler 的检查顺序：先做抢占救不了的，再做资源，最后交给失败补救钩子（lifecycle.predicateAdmitHandler.Admit） | X12 钩子 · S22 | 勉强 | 一致 | 不计入 | — | — | `pkg/kubelet/lifecycle/predicate.go:119` |
| K8-56 | pod 状态写回 apiserver 的所有权规则：mergePodStatus（kubelet 管的 / 共享的 / 别人管的 condition 与字段） | 目录外 · 归属、依赖与级联 | — | 一致 | 目录外 | — | — | `pkg/kubelet/status/status_manager.go:1452` |

<a id="k9"></a>

## K9 kubelet 资源管理、插件与卷

清点到 36 条，计入 36 条，其中归进 14 个构形 28（77.8%），归进候选 4 条，目录外 4 条。

第二轮（17 个构形）：计入 36 条，其中归进构形 35（97.2%），归进候选 1 条，目录外 0 条。

第三轮（55 个变体）：筛查者点到 3 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K9-01 | 拓扑提示提供者（topologymanager.HintProvider） | X06 先验后提交 · S10 | 勉强 | 裁决 | X12 钩子 · S22 | 勉强 | — | `pkg/kubelet/cm/topologymanager/topology_manager.go:106` |
| K9-02 | 拓扑管理策略（topologymanager.Policy） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/cm/topologymanager/policy.go:25` |
| K9-03 | 拓扑管理范围（topologymanager.Scope） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/cm/topologymanager/scope.go:42` |
| K9-04 | 资源管理器的分配策略（cpumanager.Policy / memorymanager.Policy） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 · S03 | 勉强 | — | `pkg/kubelet/cm/cpumanager/policy.go:29` |
| K9-05 | 策略选项与特性门级别（cpumanager policy options） | X03 表驱动 · S28 | 勉强 | 一致 | X03 表驱动 · S28 | 勉强 | — | `pkg/kubelet/cm/cpumanager/policy_options.go:41` |
| K9-06 | 检查点（checkpointmanager.Checkpoint） | 候选 C02 读入即校验 | 勉强 | 一致 | X15 恢复与对账 · 要新变体 | 勉强 | — | `pkg/kubelet/checkpointmanager/checkpoint_manager.go:29` |
| K9-07 | 内部容器生命周期钩子（InternalContainerLifecycle） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 | 勉强 | — | `pkg/kubelet/cm/internal_container_lifecycle.go:28` |
| K9-08 | 插件注册处理器（pluginmanager 的 PluginHandler） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `pkg/kubelet/pluginmanager/cache/types.go:52` |
| K9-09 | 期望状态/实际状态 + reconciler 循环（DesiredStateOfWorld / ActualStateOfWorld / Reconciler） | X11 异步与延后 · 要新变体 | 贴合 | 一致 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/kubelet/pluginmanager/cache/desired_state_of_world.go:38` |
| K9-10 | 卷操作的生成与去重（OperationGenerator / GeneratedOperations / NestedPendingOperations） | X07 重试与升级 · 要新变体 | 勉强 | 裁决 | X11 异步与延后 · S18 | 勉强 | — | `pkg/volume/util/operationexecutor/operation_executor.go:63` |
| K9-11 | 卷插件（volume.VolumePlugin 与 ProbeVolumePlugins） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `pkg/volume/plugins.go:128` |
| K9-12 | 卷插件的可选能力接口（AttachableVolumePlugin 等） | X04 对接 · S06 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `pkg/volume/plugins.go:228` |
| K9-13 | 动态卷插件探测（DynamicPluginProber） | X02 自注册与装配 · 要新变体 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `pkg/volume/plugins.go:119` |
| K9-14 | 卷用量度量提供者（volume.MetricsProvider） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/volume/volume.go:66` |
| K9-15 | 树内到 CSI 的迁移翻译器（csi-translation-lib 的 InTreePlugin） | X04 对接 · S07 | 贴合 | 裁决 | X04 对接 · S07 | 贴合 | — | `staging/src/k8s.io/csi-translation-lib/plugins/in_tree_volume.go:32` |
| K9-16 | 挂载接口与分平台实现（mount-utils 的 mount.Interface） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/mount-utils/mount.go:39` |
| K9-17 | 镜像凭据来源（credentialprovider 的 DockerConfigProvider / DockerKeyring / 外部插件） | X01 插件 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `pkg/credentialprovider/provider.go:30` |
| K9-18 | PodResources 数据提供者（podresources.*Provider） | 候选 C03 按角色切分的接口面 | 勉强 | 裁决 | 候选 C03 按角色切分的接口面 | 勉强 | — | `pkg/kubelet/apis/podresources/types.go:27` |
| K9-19 | 容器管理器的分平台实现与 cgroup 管理（ContainerManager / CgroupManager） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/kubelet/cm/container_manager.go:66` |
| K9-20 | 准入处理器（lifecycle.PodAdmitHandler 的实现） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `pkg/kubelet/allocation/handlers.go:56` |
| K9-21 | 资源更新通知通道（resourceupdates.Update / Updates()） | X12 钩子 · S20 | 勉强 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `pkg/kubelet/cm/container_manager.go:156` |
| K9-22 | kubelet 配置 API 的版本化（apis/config 内部类型 + v1/v1beta1 + 生成的转换与默认值 + validation） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `pkg/kubelet/apis/config/register.go:38` |
| K9-23 | 内存态加检查点态的 State（stateMemory + stateCheckpoint） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 | 勉强 | — | `pkg/kubelet/cm/cpumanager/state/state.go:172` |
| K9-24 | 重启后的状态对账（Start 里的 policy.Start 校验 + removeStaleState） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/kubelet/cm/cpumanager/cpu_manager.go:387` |
| K9-25 | 设备插件端点与设备清单（ClientHandler 回调 + ListAndWatch） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `pkg/kubelet/cm/devicemanager/plugin/v1beta1/api.go:33` |
| K9-26 | 设备分配的三段调用（GetPreferredAllocation → Allocate → PreStartContainer） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `pkg/kubelet/cm/devicemanager/manager.go:861` |
| K9-27 | DRA 资源准备与释放（PrepareResources / UnprepareResources 与 claimInfoCache） | 候选 C01 意图日志与可重放的延迟操作 | 勉强 | 一致 | X15 恢复与对账 · S34 | 勉强 | — | `pkg/kubelet/cm/dra/manager.go:250` |
| K9-28 | DRA 驱动连接监控与延迟清理 ResourceSlice（DRAPluginManager） | 候选 C05 看门狗与期限 | 勉强 | 裁决 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/kubelet/cm/dra/plugin/dra_plugin_manager.go:94` |
| K9-29 | cgroup 层级的分层建立与回收（节点可分配 → QoS → Pod） | X01 插件 · S01 | 勉强 | 一致 | X13 限额与流控 · S26 | 勉强 | — | `pkg/kubelet/cm/types.go:64` |
| K9-30 | 卷操作的错误分类（OperationFinished / UncertainProgress / TransientOperationFailure / Infeasible） | 目录外 · 错误的表达与分类 | — | 一致 | X07 重试与升级 · 要新变体 | 勉强 | — | `pkg/volume/util/types/types.go:164` |
| K9-31 | 重启后的卷状态重建（reconstructVolumes 与 ConstructVolumeSpec） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/kubelet/volumemanager/reconciler/reconstruct.go:50` |
| K9-32 | CSI 驱动注册与节点信息安装（RegistrationHandler → csiDrivers → NodeGetInfo → nodeinfomanager） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `pkg/volume/csi/csi_plugin.go:118` |
| K9-33 | CSI 卷的挂载阶段与出错清理（MountDevice / SetUpAt / vol_data.json） | X05 步骤链与撤销 · S08 | 勉强 | 一致 | X05 步骤链与撤销 · S08 | 勉强 | — | `pkg/volume/csi/csi_mounter.go:103` |
| K9-34 | 卷工具的分平台接口（subpath、hostutil、volumepathhandler、fsquota） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/volume/plugins.go:316` |
| K9-35 | Pod 证书投影的状态机（IssuingManager 的 credState） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `pkg/kubelet/podcertificate/podcertificatemanager.go:157` |
| K9-36 | 资源分配管理器的准入与原地调整（allocation.Manager） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 勉强 | — | `pkg/kubelet/allocation/allocation_manager.go:651` |

<a id="k10"></a>

## K10 kube-proxy 与 kubeadm

清点到 57 条，计入 50 条，其中归进 14 个构形 42（84.0%），归进候选 3 条，目录外 5 条。

第二轮（17 个构形）：计入 40 条，其中归进构形 39（97.5%），归进候选 0 条，目录外 1 条。

第三轮（55 个变体）：筛查者点到 2 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K10-01 | proxy.Provider：每种代理模式一个 Proxier | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `pkg/proxy/types.go:28` |
| K10-02 | config 包的 XxxConfig / XxxHandler 事件分发 | X12 钩子 · S20 | 贴合 | 一致 | X12 钩子 · S20 | 贴合 | — | `pkg/proxy/config/config.go:40` |
| K10-03 | ServiceChangeTracker / EndpointsChangeTracker + Map.Update | X11 异步与延后 · S21 | 贴合 | 一致 | X11 异步与延后 · S21 | 勉强 | — | `pkg/proxy/servicechangetracker.go:76` |
| K10-04 | BoundedFrequencyRunner（sync-runner 限频同步） | X11 异步与延后 · S21 | 勉强 | 一致 | X11 异步与延后 · S21 | 贴合 | — | `pkg/proxy/runner/bounded_frequency_runner.go:62` |
| K10-05 | ProxyServer 启动流程与按平台拆分（platformSetup / platformCheckSupported / createProxier / platformCleanup） | X01 插件 | 勉强 | 一致 | X01 插件 | 勉强 | — | `cmd/kube-proxy/app/server.go:249` |
| K10-06 | BaseServicePortInfo / BaseEndpointInfo 内嵌 + newServiceInfo / newEndpointInfo 工厂 | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/proxy/serviceport.go:77` |
| K10-07 | CategorizeEndpoints（拓扑感知的端点分类） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/proxy/topology.go:48` |
| K10-08 | NewDualStackProxier + metaproxier（按 IP 族分发） | 候选 C11 堆叠委托 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `pkg/proxy/metaproxier/meta_proxier.go:36` |
| K10-09 | CleanupLeftovers（各模式清理残留规则） | X10 发布与下线 · 要新变体 | 勉强 | 裁决 | X01 插件 · S01 | 勉强 | — | `cmd/kube-proxy/app/server_linux.go:313` |
| K10-10 | ProxyHealthServer：QueuedUpdate / Updated 与 ServiceHealthServer | 候选 C05 看门狗与期限 | 勉强 | 一致 | X16 期限与心跳 · S37 | 勉强 | — | `pkg/proxy/healthcheck/proxy_health.go:68` |
| K10-11 | LocalTrafficDetector（判断本地 Pod 流量） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 | 勉强 | — | `pkg/proxy/util/localdetector.go:24` |
| K10-12 | conntrack.CleanStaleEntries（同步后清理过期连接跟踪） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/proxy/conntrack/cleanup.go:45` |
| K10-13 | KubeProxyConfiguration：内部类型 / v1alpha1 / 转换 / 默认值 / 校验 | X04 对接 · S07 | 勉强 | 一致 | X04 对接 · S07 | 贴合 | — | `pkg/proxy/apis/config/types.go:158` |
| K10-14 | kube-proxy 的 Options：AddFlags / Complete / Validate / Run | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `cmd/kube-proxy/app/options.go:52` |
| K10-15 | workflow.Phase 与 Runner（kubeadm 的阶段） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | X05 步骤链与撤销 · P01 | 贴合 | — | `cmd/kubeadm/app/cmd/phases/workflow/phase.go:26` |
| K10-16 | 工作流数据接口（InitData / JoinData / resetData / upgrade Data） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | X05 步骤链与撤销 · P01 | 勉强 | — | `cmd/kubeadm/app/cmd/phases/init/data.go:31` |
| K10-17 | preflight.Checker（预检项） | X12 钩子 · S22 | 勉强 | 一致 | X12 钩子 · S22 | 勉强 | — | `cmd/kubeadm/app/preflight/checks.go:71` |
| K10-18 | componentconfigs 的 handler 表（known）与 ComponentConfig 接口 | X01 插件 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `cmd/kubeadm/app/componentconfigs/configset.go:38` |
| K10-19 | kubeadm API：内部类型 / v1beta4 / 转换 / 默认值 / 校验 / 配置加载（util/config） | X04 对接 · S07 | 贴合 | 一致 | X04 对接 · S07 | 贴合 | — | `cmd/kubeadm/app/apis/kubeadm/scheme/scheme.go:43` |
| K10-20 | KubeadmCert 证书清单（certlist.go） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `cmd/kubeadm/app/phases/certs/certlist.go:45` |
| K10-21 | 静态 Pod 清单生成（staticpod.ComponentPod / PatchStaticPod / WriteStaticPodToDisk） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `cmd/kubeadm/app/phases/controlplane/manifests.go:51` |
| K10-22 | patches.PatchManager（--patches 目录补丁） | X03 表驱动 · S05 | 贴合 | 裁决 | X12 钩子 · S43 | 勉强 | — | `cmd/kubeadm/app/util/patches/patches.go:57` |
| K10-23 | 控制面静态 Pod 升级：备份清单、逐个替换、等待、失败回滚（StaticPodPathManager） | X05 步骤链与撤销 · S08 | 贴合 | 一致 | X05 步骤链与撤销 · S08 | 勉强 | — | `cmd/kubeadm/app/phases/upgrade/staticpods.go:49` |
| K10-24 | dry-run：apiclient.DryRun 假客户端 + isDryRun 标志 + 临时目录 | 候选 C11 堆叠委托 | 勉强 | 裁决 | X12 钩子 · S41 | 勉强 | — | `cmd/kubeadm/app/util/apiclient/dryrun.go:69` |
| K10-25 | apiclient.CreateOrUpdate / CreateOrMutate / CreateOrRetain（幂等创建对象） | 目录外 · 对账与重启恢复 | — | 裁决 | 不计入 | — | — | `cmd/kubeadm/app/util/apiclient/idempotency.go:57` |
| K10-26 | kubeadm features.FeatureList（特性开关） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 勉强 | — | `cmd/kubeadm/app/features/features.go:42` |
| K10-27 | 结构化输出：output.Printer 与 apis/output 的 v1alpha3 类型 | X04 对接 · S07 | 勉强 | 一致 | X01 插件 · S04 | 勉强 | — | `cmd/kubeadm/app/util/output/output.go:141` |
| K10-28 | discovery：按 JoinConfiguration 选择发现方式（file / https / token） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 | 勉强 | — | `cmd/kubeadm/app/discovery/discovery.go:91` |
| K10-29 | 宿主环境接口：InitSystem / ContainerRuntime（Impl）及按平台拆分 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `cmd/kubeadm/app/util/initsystem/initsystem.go:20` |
| K10-30 | kubeadm 命令树：cobra 子命令 + cmd/options 共享参数 + 每命令 Options 结构 | X03 表驱动 · S30 | 勉强 | 一致 | 不计入 | — | — | `cmd/kubeadm/app/cmd/cmd.go:86` |
| K10-31 | kubeConfigSpec 清单（kubeadm 生成各 kubeconfig 文件） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `cmd/kubeadm/app/phases/kubeconfig/kubeconfig.go:68` |
| K10-32 | 内核/系统访问接口 + fake 实现（utilipvs.Interface、utilipset.Interface、HostNetworkService、HcnService、knftables.Interface、utiliptables.Interface） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/proxy/ipvs/util/ipvs.go:29` |
| K10-33 | NodePortAddresses（NodePort 绑定地址过滤） | 不计入 | — | 一致 | 不计入 | — | — | `pkg/proxy/util/nodeport_addresses.go:45` |
| K10-34 | images 包：镜像名统一由 cfg 推出（GetKubernetesImage / GetControlPlaneImages） | 不计入 | — | 裁决 | 不计入 | — | — | `cmd/kubeadm/app/images/images.go:37` |
| K10-35 | syncProxyRules 的共同骨架（锁、initialized 把关、两个 defer、失败后置 needFullSync） | X07 重试与升级 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/proxy/iptables/proxier.go:625` |
| K10-36 | 全量与局部同步（needFullSync / doFullSync / FullSyncPeriod / largeClusterMode） | 目录外 · 对账与重启恢复 | — | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/proxy/iptables/proxier.go:638` |
| K10-37 | 一次性提交整批规则（iptables-restore 文本 / knftables.Transaction） | X06 先验后提交 · S11 | 贴合 | 一致 | X06 先验后提交 · S11 | 勉强 | — | `pkg/proxy/iptables/proxier.go:1384` |
| K10-38 | 不再使用的链/服务的清理（staleChains、活跃集合差集、cleanLegacyService、mapStaleLoadbalancers） | 目录外 · 对账与重启恢复 | — | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/proxy/iptables/proxier.go:1251` |
| K10-39 | 顶层跳转链表（iptablesJumpChains / nftablesJumpChains） | X03 表驱动 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `pkg/proxy/iptables/proxier.go:356` |
| K10-40 | iptables Monitor 回调：被外部清空后强制全量（kubeProxyCanaryChain + forceSyncProxyRules） | X11 异步与延后 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/proxy/iptables/proxier.go:307` |
| K10-41 | ipvs 的 ipsetInfo 表与 IPSet.activeEntries 对账 | X03 表驱动 · 要新变体 | 勉强 | 裁决 | X15 恢复与对账 · S35 | 贴合 | — | `pkg/proxy/ipvs/proxier.go:458` |
| K10-42 | GracefulTerminationManager（ipvs 后端先降权重再删） | X10 发布与下线 · S15 | 贴合 | 一致 | X10 发布与下线 · S15 | 勉强 | — | `pkg/proxy/ipvs/graceful_termination.go:147` |
| K10-43 | winkernel：先查 HNS 现状再对账（queriedEndpoints / queriedLoadBalancers）与按功能降级 | X04 对接 · S06 | 勉强 | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `pkg/proxy/winkernel/proxier.go:1239` |
| K10-44 | NodeManager：节点 IP / PodCIDR 变化就退出进程 | X12 钩子 · S20 | 勉强 | 一致 | 不计入 | — | — | `pkg/proxy/node.go:187` |
| K10-45 | 后端可用性检测（CanUseIPVSProxier / CanUseWinKernelProxier / getNFTablesInterface / platformCheckSupported） | X04 对接 · S06 | 勉强 | 一致 | X04 对接 · S06 | 勉强 | — | `pkg/proxy/ipvs/supported.go:35` |
| K10-46 | kube-proxy 指标约定（成功后记 NetworkProgrammingLatency、同步耗时分全量/局部、失败计数、按模式注册） | 目录外 · 进度、指标与旁路信息 | — | 裁决 | 目录外 | — | — | `pkg/proxy/metrics/metrics.go:396` |
| K10-47 | Timeouts 集中配置 + 轮询等待（GetActiveTimeouts、PollUntilContextTimeout、apiclient.Waiter） | X07 重试与升级 · 要新变体 | 勉强 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `cmd/kubeadm/app/apis/kubeadm/types.go:750` |
| K10-48 | addon 部署（EnsureDNSAddon / EnsureProxyAddon：内置清单模板、补丁、创建或只打印） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | 不计入 | — | — | `cmd/kubeadm/app/phases/addons/dns/dns.go:90` |
| K10-49 | 集群内配置存放：ConfigMap 加配套 Role/RoleBinding | 目录外 · 身份、凭据与权限 | — | 一致 | 不计入 | — | — | `cmd/kubeadm/app/phases/uploadconfig/uploadconfig.go:42` |
| K10-50 | FetchInitConfigurationFromCluster（从集群里的 kubeadm-config 恢复配置） | 不计入 | — | 一致 | 不计入 | — | — | `cmd/kubeadm/app/util/config/cluster.go:58` |
| K10-51 | 证书续期 Manager（CertificateRenewHandler + certificateReadWriter） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `cmd/kubeadm/app/phases/certs/renewal/manager.go:52` |
| K10-52 | 升级版本决策：VersionGetter + GetAvailableUpgrades（plan）+ EnforceVersionPolicies（apply） | X01 插件 · S01 | 勉强 | 一致 | 不计入 | — | — | `cmd/kubeadm/app/phases/upgrade/versiongetter.go:39` |
| K10-53 | 版本偏差常量（getSkewedKubernetesVersion → MinimumControlPlaneVersion / MinimumKubeletVersion） | X03 表驱动 · S30 | 勉强 | 一致 | 不计入 | — | — | `cmd/kubeadm/app/constants/constants.go:486` |
| K10-54 | etcd 成员管理（util/etcd Client / ClusterInterrogator，学习者加入、提升、移除） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | 不计入 | — | — | `cmd/kubeadm/app/util/etcd/etcd.go:55` |
| K10-55 | join 的两段式 TLS 引导（discovery.For → kubelet-start → kubelet-wait-bootstrap） | X05 步骤链与撤销 · P01 | 贴合 | 一致 | 不计入 | — | — | `cmd/kubeadm/app/cmd/join.go:554` |
| K10-56 | kubelet 配置下发（config.yaml、kubeadm-flags.env、kubelet-config ConfigMap） | 不计入 | — | 一致 | 不计入 | — | — | `cmd/kubeadm/app/phases/kubelet/config.go:46` |
| K10-57 | util/errors：带调用栈的错误包装与 HandleError 统一退出 | 不计入 | — | 一致 | 不计入 | — | — | `cmd/kubeadm/app/util/errors/errors.go:56` |

<a id="k11"></a>

## K11 kubectl 与 CLI 公共库

清点到 48 条，计入 39 条，其中归进 14 个构形 30（76.9%），归进候选 1 条，目录外 8 条。

第二轮（17 个构形）：计入 39 条，其中归进构形 29（74.4%），归进候选 0 条，目录外 10 条。

第三轮（55 个变体）：筛查者点到 1 条，改挂到新变体 1 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K11-01 | 命令树与命令分组（NewKubectlCommand / templates.CommandGroups） | X03 表驱动 · S30 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/cmd.go:165` |
| K11-02 | 子命令的 Options 四步（NewCmdXxx → Complete → Validate → Run） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | X05 步骤链与撤销 · P01 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/delete/delete.go:146` |
| K11-03 | cmdutil.Factory：命令拿客户端的唯一入口 | X01 插件 · S01 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/factory.go:41` |
| K11-04 | RESTClientGetter：四个 To 方法的客户端配置接口 | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/cli-runtime/pkg/genericclioptions/config_flags.go:68` |
| K11-05 | XxxFlags 家族：AddFlags / ToOptions / ToPrinter | 目录外 · 照抄的样板骨架 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/delete/delete_flags.go:54` |
| K11-06 | PrintFlags.ToPrinter 按输出格式逐家询问（NoCompatiblePrinterError） | X01 插件 · S04 | 贴合 | 一致 | X01 插件 · S04 | 贴合 | — | `staging/src/k8s.io/cli-runtime/pkg/genericclioptions/print_flags.go:94` |
| K11-07 | ResourcePrinter 接口与各打印器 | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/cli-runtime/pkg/printers/interface.go:35` |
| K11-08 | resource.Builder → Result → Visitor 链 | X04 对接 · S07 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/cli-runtime/pkg/resource/builder.go:1183` |
| K11-09 | polymorphichelpers 的可替换函数变量（XxxFn = 默认实现） | X01 插件 · S03 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/polymorphichelpers/interface.go:34` |
| K11-10 | 按对象类型分支的 xxxForObject（type switch 覆盖各工作负载） | X01 插件 · S02 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/polymorphichelpers/attachablepodforobject.go:33` |
| K11-11 | KindVisitor 按资源种类分派（apps.GroupKindElement.Accept） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/apps/kind_visitor.go:27` |
| K11-12 | describerMap：Kind 到 ResourceDescriber 的注册表 | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `staging/src/k8s.io/kubectl/pkg/describe/interface.go:43` |
| K11-13 | TableHandler 注册（printers.PrintHandler + AddHandlers） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 贴合 | — | `pkg/printers/tablegenerator.go:41` |
| K11-14 | get 向服务端要表格（Accept: as=Table 与 --server-print） | 不计入 | — | 一致 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/get/get.go:79` |
| K11-15 | drain 的 PodFilter 链（makeFilters / AdditionalFilters） | X12 钩子 · S22 | 贴合 | 一致 | X12 钩子 · S22 | 贴合 | — | `staging/src/k8s.io/kubectl/pkg/drain/filters.go:103` |
| K11-16 | wait 的 ConditionFunc（--for 条件） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/wait/wait.go:334` |
| K11-17 | set 包的 PatchFn / CalculatePatches（改字段、算补丁、再 Patch） | 候选 C14 框架持循环的遍历加回调裁决码 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/set/helper.go:93` |
| K11-18 | last-applied 注解与三方合并（apply 的 Patcher） | 目录外 · 归属、依赖与级联 | — | 裁决 | X15 恢复与对账 · S35 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/util/apply.go:71` |
| K11-19 | ApplySet 与 prune（--prune 的两套做法） | 不计入 | — | 一致 | X15 恢复与对账 · S35 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/apply/applyset.go:96` |
| K11-20 | 命令帮助文本：templates.LongDesc / Examples 加 i18n.T | 目录外 · 进度、指标与旁路信息 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/util/templates/normalizers.go:30` |
| K11-21 | 命令的 shell 补全（ValidArgsFunction 与 completion 包） | 目录外 · 照抄的样板骨架 | — | 一致 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/util/completion/completion.go:51` |
| K11-22 | kubectl 插件：PluginHandler 与 kubectl-<名字> 可执行文件 | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/plugin.go:32` |
| K11-23 | FeatureGate：环境变量开关 | 目录外 · 特性开关 | — | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/helpers.go:426` |
| K11-24 | kuberc 用户偏好（Preferences.Apply：别名与默认值） | X03 表驱动 · 要新变体 | 勉强 | 裁决 | X03 表驱动 · 要新变体 | 勉强 | S50 分层取值 · 勉强 | `staging/src/k8s.io/kubectl/pkg/kuberc/kuberc.go:59` |
| K11-25 | 共用 flag 注册函数（cmdutil.AddXxxFlags） | X03 表驱动 · S30 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/helpers.go:494` |
| K11-26 | DryRunStrategy（None / Client / Server） | X06 先验后提交 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/helpers.go:684` |
| K11-27 | CheckErr：命令的统一出错退出 | 不计入 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/helpers.go:120` |
| K11-28 | 父命令只挂子命令（NewCmdRollout / NewCmdCreate / NewCmdSet / NewCmdConfig） | X02 自注册与装配 | 勉强 | 一致 | X02 自注册与装配 · 要新变体 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/rollout/rollout.go:67` |
| K11-29 | 请求头 CommandHeaderRoundTripper（KEP 859） | 不计入 | — | 一致 | X12 钩子 · S41 | 贴合 | — | `staging/src/k8s.io/cli-runtime/pkg/genericclioptions/command_headers.go:47` |
| K11-30 | EditOptions 的三种 EditMode（edit / edit-last-applied / create --edit） | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/editor/editoptions.go:94` |
| K11-31 | explain 的 proto.SchemaVisitor 访问器（OpenAPI v2） | 目录外 · 一族固定种类的多点分派 | — | 裁决 | X01 插件 · S01 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/explain/model_printer.go:44` |
| K11-32 | explain v2 的模板生成器（Generator.AddTemplate / Render） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/explain/v2/generator.go:27` |
| K11-33 | 命令规范检查（sanity 的 CmdCheck / GlobalCheck） | X12 钩子 · S22 | 勉强 | 一致 | 目录外 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/util/sanity/cmd_sanity.go:32` |
| K11-34 | kubectl 的 Scheme 注册（scheme.Scheme 与 config 组） | X01 插件 · S02 | 勉强 | 裁决 | X01 插件 · S02 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/scheme/install.go:64` |
| K11-35 | component-base 的 cli.Run / RunNoErrOutput（命令入口外壳） | 目录外 · 照抄的样板骨架 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/component-base/cli/run.go:43` |
| K11-36 | cliflag 的自定义 flag 值类型（实现 pflag.Value） | X01 插件 · S01 | 勉强 | 一致 | X01 插件 · S01 | 贴合 | — | `staging/src/k8s.io/component-base/cli/flag/map_string_string.go:64` |
| K11-37 | 把全局 flag 显式注册进组件 FlagSet（globalflag / verflag） | 不计入 | — | 裁决 | 目录外 | — | — | `staging/src/k8s.io/component-base/cli/globalflag/globalflags.go:34` |
| K11-38 | 等待超时约定：--timeout、轮询与「一周」上限 | 目录外 · 期限、租约与心跳 | — | 裁决 | X16 期限与心跳 · S36 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/wait/wait.go:184` |
| K11-39 | delete --wait：复用 wait 包的 WaitOptions 与 IsDeleted | 不计入 | — | 一致 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/delete/delete.go:460` |
| K11-40 | 流式连接先试 WebSocket、失败回退 SPDY（Fallback Executor / Dialer） | X07 重试与升级 · S12 | 勉强 | 一致 | X07 重试与升级 · S12 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/attach/attach.go:190` |
| K11-41 | debug 的 ProfileApplier（--profile） | X01 插件 · S03 | 贴合 | 一致 | X01 插件 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/debug/profiles.go:63` |
| K11-42 | apply 补丁的回退链、冲突重试与 --force 删建（Patcher） | 不计入 | — | 一致 | X07 重试与升级 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/cmd/apply/patcher.go:118` |
| K11-43 | create 子命令的统一 Run 尾巴（构造对象 → 干跑分支 → Create → PrintObj） | X05 步骤链与撤销 · P01 | 勉强 | 一致 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/create/create_configmap.go:202` |
| K11-44 | certificates approve/deny 共用 CertificateOptions 与 modify 回调 | X07 重试与升级 · S13 | 贴合 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/cmd/certificates/certificates.go:62` |
| K11-45 | describe 的 Describer 共同写法（Get → tabbedString → PrefixWriter → DescribeEvents） | X05 步骤链与撤销 · P01 | 勉强 | 裁决 | 不计入 | — | — | `staging/src/k8s.io/kubectl/pkg/describe/describe.go:4334` |
| K11-46 | validation.Schema 的组合与 query 参数 Verifier 回退链 | X04 对接 · S06 | 勉强 | 裁决 | X04 对接 · S06 | 勉强 | — | `staging/src/k8s.io/kubectl/pkg/validation/schema.go:32` |
| K11-47 | resource.Helper：对单个资源做 CRUD 的链式配置 | 不计入 | — | 裁决 | 不计入 | — | — | `staging/src/k8s.io/cli-runtime/pkg/resource/helper.go:64` |
| K11-48 | apiserver registry 挂 printerstorage.TableConvertor（用 pkg/printers 生成表格） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 · S01 | 勉强 | — | `pkg/printers/storage/storage.go:29` |

<a id="k12"></a>

## K12 特性开关、构建期检查与仓库约定

清点到 52 条，计入 41 条，其中归进 14 个构形 30（73.2%），归进候选 1 条，目录外 10 条。

第二轮（17 个构形）：计入 40 条，其中归进构形 32（80.0%），归进候选 1 条，目录外 7 条。

第三轮（55 个变体）：筛查者点到 4 条，改挂到新变体 0 条。

| 编号 | 机制 | 判定 | 贴合 | 怎么定的 | 第二轮判定 | 第二轮贴合 | 第三轮改挂 | 源码位置 |
|---|---|---|---|---|---|---|---|---|
| K12-01 | 特性开关的版本化声明表（defaultVersionedKubernetesFeatureGates） | X03 表驱动 · S28 | 贴合 | 一致 | X03 表驱动 · S28 | 贴合 | — | `pkg/features/kube_features.go:1345` |
| K12-02 | 特性成熟度阶段与转换规则（PreAlpha/Alpha/Beta/GA/Deprecated） | X08 状态机 · P02 | 勉强 | 一致 | X08 状态机 · P02 | 勉强 | — | `staging/src/k8s.io/component-base/featuregate/feature_gate.go:130` |
| K12-03 | 特性依赖表（defaultKubernetesFeatureGateDependencies） | X03 表驱动 · S28 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `pkg/features/kube_features.go:2536` |
| K12-04 | 特性开关的 init() 自注册与 client-go 适配（clientAdapter） | X02 自注册与装配 · S32 | 贴合 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `pkg/features/kube_features.go:3012` |
| K12-05 | 特性开关的读取、设置与全局实例（FeatureGate / MutableFeatureGate） | 候选 C13 分层覆盖的参数来源 | 勉强 | 裁决 | 候选 C03 按角色切分的接口面 | 勉强 | — | `staging/src/k8s.io/component-base/featuregate/feature_gate.go:144` |
| K12-06 | 测试里临时改开关（featuregatetesting.SetFeatureGateDuringTest） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 贴合 | — | `staging/src/k8s.io/component-base/featuregate/testing/feature_gate.go:52` |
| K12-07 | 特性清单金样本（versioned_feature_list.yaml 与 compatibility_lifecycle） | 目录外 · 测试与守门手段 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `test/compatibility_lifecycle/cmd/feature_gates.go:215` |
| K12-08 | 目录级导入限制（.import-restrictions 与 import-boss） | X03 表驱动 · S23 | 贴合 | 裁决 | 目录外 | — | — | `cmd/import-boss/main.go:39` |
| K12-09 | staging 仓库导入白名单（staging/publishing/import-restrictions.yaml 与 importverifier） | X03 表驱动 · S23 | 勉强 | 裁决 | 目录外 | — | — | `cmd/importverifier/importverifier.go:44` |
| K12-10 | 首选导入别名表（hack/.import-aliases 与 preferredimports） | X03 表驱动 | 勉强 | 一致 | 目录外 | — | — | `cmd/preferredimports/preferredimports.go:41` |
| K12-11 | 禁用依赖与固定版本清单（hack/unwanted-dependencies.json 与 dependencyverifier） | X03 表驱动 · S23 | 勉强 | 裁决 | 目录外 | — | — | `cmd/dependencyverifier/dependencyverifier.go:41` |
| K12-12 | vendor 依赖环检查（verify-no-vendor-cycles.sh 与 dependencycheck） | 不计入 | — | 一致 | 不计入 | — | — | `cmd/dependencycheck/dependencycheck.go:35` |
| K12-13 | verify-*.sh / update-*.sh 成对脚本与 make verify / make update | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `hack/make-rules/verify.sh:38` |
| K12-14 | 生成物新鲜度校验（kube::verify::generated） | 目录外 · 测试与守门手段 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `hack/lib/verify-generated.sh:28` |
| K12-15 | golangci-lint 配置模板生成（golangci.yaml.in 与 cmd/gotemplate） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `hack/update-golangci-lint-config.sh:34` |
| K12-16 | 已知例外清单（violation_exceptions.list、.spelling_failures、.descriptions_failures、kube-api-linter exceptions.yaml、excluded-flags.txt） | 目录外 · 测试与守门手段 | — | 一致 | X03 表驱动 · S05 | 勉强 | — | `api/api-rules/README.md:9` |
| K12-17 | 仓库约定检查工具（cmd/ 下的 verify 辅助：fieldnamedocscheck、clicheck、genfeaturegates、prune-junit-xml 等） | X02 自注册与装配 · S32 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `cmd/fieldnamedocscheck/field_name_docs_check.go:40` |
| K12-18 | staging 仓库的发布规则（rules.yaml、publishing-bot、staging meta 文件、go.work 生成） | X03 表驱动 · S30 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `staging/publishing/rules.yaml:20` |
| K12-19 | 多模块仓库的内部模块（hack/tools、*/go.work 与 update-internal-modules） | 不计入 | — | 一致 | 不计入 | — | — | `hack/update-internal-modules.sh:26` |
| K12-20 | 稳定指标金样本（hack/tools/instrumentation 与 stable-metrics-list.yaml） | 目录外 · 测试与守门手段 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `hack/verify-generated-stable-metrics.sh:28` |
| K12-21 | e2e 用例的包装与标签（SIGDescribe、WithFeature、WithFeatureGate、framework.It） | X14 上下文契约 · S31 | 勉强 | 裁决 | X02 自注册与装配 · S32 | 勉强 | — | `test/e2e/framework/ginkgowrapper.go:131` |
| K12-22 | e2e 框架对象的生命周期与可选子包（Framework、NewDefaultFramework、framework/ 子包） | X05 步骤链与撤销 · S09 | 勉强 | 裁决 | X05 步骤链与撤销 · S09 | 勉强 | — | `test/e2e/framework/framework.go:281` |
| K12-23 | 一致性测试金样本（ConformanceIt、注释元数据、conformance.yaml） | 目录外 · 测试与守门手段 | — | 一致 | X03 表驱动 · S30 | 勉强 | — | `test/e2e/framework/ginkgowrapper.go:146` |
| K12-24 | 集成测试的公共骨架（integration/framework：EtcdMain、StartTestServer、GoleakCheck） | X05 步骤链与撤销 · S09 | 勉强 | 裁决 | X05 步骤链与撤销 · S09 | 勉强 | — | `test/integration/framework/etcd.go:255` |
| K12-25 | 测试上下文抽象（test/utils/ktesting 的 TContext） | 不计入 | — | 裁决 | 不计入 | — | — | `test/utils/ktesting/tcontext.go:134` |
| K12-26 | 声明式校验测试布局与覆盖例外（test/declarative_validation） | 目录外 · 测试与守门手段 | — | 一致 | 目录外 | — | — | `test/declarative_validation/core/pod/declarative_validation_test.go:37` |
| K12-27 | 多平台类型检查（test/typecheck） | 不计入 | — | 一致 | 不计入 | — | — | `test/typecheck/main.go:190` |
| K12-28 | OpenAPI 与 discovery 入库快照（api/openapi-spec、api/discovery） | 目录外 · 测试与守门手段 | — | 裁决 | X03 表驱动 · S30 | 勉强 | — | `hack/update-openapi-spec.sh:26` |
| K12-29 | 目录评审归属（OWNERS 与 OWNERS_ALIASES） | X03 表驱动 · S23 | 勉强 | 裁决 | 不计入 | — | — | `OWNERS:3` |
| K12-30 | e2e 统一超时表与 gomega 默认值（TimeoutContext） | X03 表驱动 | 勉强 | 一致 | X16 期限与心跳 · S36 | 勉强 | — | `test/e2e/framework/timeouts.go:21` |
| K12-31 | e2e 断言与失败信息包装（ExpectNoError、framework.Gomega()、MakeMatcher、GomegaObject） | 不计入 | — | 裁决 | 不计入 | — | — | `test/e2e/framework/expect.go:43` |
| K12-32 | e2e 清理顺序与失败诊断（DeferCleanup、CleanupCtx、DumpAllNamespaceInfo） | X05 步骤链与撤销 · S09 | 贴合 | 一致 | X05 步骤链与撤销 · S09 | 勉强 | — | `test/e2e/framework/framework.go:80` |
| K12-33 | e2e 跳过条件（framework/skipper） | 不计入 | — | 裁决 | X14 上下文契约 · S31 | 勉强 | — | `test/e2e/framework/skipper/skipper.go:44` |
| K12-34 | e2e 云提供者登记（framework.RegisterProvider 与 ProviderInterface） | X01 插件 · S02 | 贴合 | 一致 | X01 插件 · S02 | 勉强 | — | `test/e2e/framework/provider.go:39` |
| K12-35 | 升级测试接口与 Chaosmonkey（upgrades.Test） | X01 插件 · S01 | 勉强 | 一致 | X12 钩子 · S20 | 勉强 | — | `test/e2e/upgrades/upgrade.go:48` |
| K12-36 | e2e 测试镜像清单（test/utils/image 的 ImageID 与 initImageConfigs） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `test/utils/image/manifest.go:147` |
| K12-37 | 测试镜像源码目录约定（test/images/<名字>：VERSION、BASEIMAGE、Makefile、Dockerfile） | X03 表驱动 | 勉强 | 一致 | 目录外 | — | — | `test/images/image-util.sh:84` |
| K12-38 | 节点 e2e 套件（test/e2e_node：E2EServices、SynchronizedBeforeSuite、remote runner） | 不计入 | — | 裁决 | 不计入 | — | — | `test/e2e_node/e2e_node_suite_test.go:127` |
| K12-39 | 各 e2e 套件入口的共同写法（TestMain 注册 flag、AfterReadingAllFlags、套件自己的 Describe） | 目录外 · 测试与守门手段 | — | 一致 | 不计入 | — | — | `test/e2e/e2e_test.go:77` |
| K12-40 | 起真实组件二进制的升降级套件（test/e2e_dra 与 test/utils/localupcluster） | 不计入 | — | 一致 | 不计入 | — | — | `test/e2e_dra/README.md:8` |
| K12-41 | kubemark 脚本的云提供者钩子（test/kubemark/<provider>/util.sh） | X01 插件 · S01 | 贴合 | 一致 | X01 插件 · S01 | 勉强 | — | `test/kubemark/start-kubemark.sh:28` |
| K12-42 | hack/lib 函数库的统一加载（init.sh 与 kube:: 命名空间函数） | 不计入 | — | 裁决 | 不计入 | — | — | `hack/lib/init.sh:55` |
| K12-43 | 二进制目标与平台清单（hack/lib/golang.sh 的 KUBE_*_TARGETS） | X03 表驱动 · S30 | 贴合 | 一致 | X03 表驱动 · S30 | 勉强 | — | `hack/lib/golang.sh:23` |
| K12-44 | 版本信息注入（kube::version::ldflags 与 print-workspace-status） | 不计入 | — | 裁决 | 不计入 | — | — | `hack/lib/version.sh:151` |
| K12-45 | 根 Makefile 目标的帮助块约定（XXX_HELP_INFO 与 PRINT_HELP） | X03 表驱动 · S24 | 勉强 | 一致 | X02 自注册与装配 · S32 | 勉强 | — | `build/root/Makefile:67` |
| K12-46 | 外部依赖版本一致性清单（build/dependencies.yaml 与 zeitgeist） | X03 表驱动 | 勉强 | 一致 | X03 表驱动 · S30 | 勉强 | — | `build/dependencies.yaml:2` |
| K12-47 | vendor 与许可证同步（update-vendor.sh、pin-dependency.sh、LICENSES/） | 目录外 · 测试与守门手段 | — | 裁决 | X03 表驱动 · S30 | 勉强 | — | `hack/update-vendor.sh:145` |
| K12-48 | golangci-lint 自定义插件（hack/tools/golangci-lint：logcheck、kube-api-linter、sorted） | X01 插件 · S02 | 勉强 | 一致 | X01 插件 | 勉强 | — | `hack/tools/golangci-lint/go.mod:5` |
| K12-49 | 结构化与上下文日志迁移清单（hack/logcheck.conf） | X03 表驱动 · S05 | 勉强 | 一致 | X03 表驱动 | 勉强 | — | `hack/logcheck.conf:14` |
| K12-50 | kubectl 命令行 shell 测试（test/cmd 的 run_*_tests 与 kube::test 断言） | 目录外 · 测试与守门手段 | — | 裁决 | 不计入 | — | — | `test/cmd/legacy-script.sh:137` |
| K12-51 | 文档与注释生成小工具（gendocs、genkubedocs、genman、genyaml、genswaggertypedocs） | 不计入 | — | 裁决 | X03 表驱动 · S30 | 勉强 | — | `cmd/genkubedocs/gen_kube_docs.go:37` |
| K12-52 | 模糊测试目标（test/fuzz：Fuzz* 函数同时服务 go-fuzz 与 go test） | X01 插件 · S01 | 勉强 | 裁决 | 目录外 | — | — | `test/fuzz/json/json.go:47` |
