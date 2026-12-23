# 扫包收下带标记的类（ClassPathBeanDefinitionScanner）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z03-01`](cases/Z03-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

部件就是类本身。想做到「新加一个类、打上标记就生效」，不写任何总清单。
业务例子：订单服务启动时要做预热价格、订阅支付消息、开放接口几步，每步一个类，类上标阶段。
别什么时候用：实现分散在别人发的 jar 里时，见 [每个 jar 一份清单](S32-spring-factories.md)。对象已经在容器里时，见 [按类型收集](S32-collect-by-type.md)。

## 框架固定的流程

按包逐个处理扫到的类：定名字，查重名，通过才登记。

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ClassPathBeanDefinitionScanner.java:267-288 -->
```java
for (String basePackage : basePackages) {
	Set<BeanDefinition> candidates = findCandidateComponents(basePackage);
	for (BeanDefinition candidate : candidates) {
		ScopeMetadata scopeMetadata = this.scopeMetadataResolver.resolveScopeMetadata(candidate);
		candidate.setScope(scopeMetadata.getScopeName());
		String beanName = this.beanNameGenerator.generateBeanName(candidate, this.registry);
		if (candidate instanceof AbstractBeanDefinition abstractBeanDefinition) {
			postProcessBeanDefinition(abstractBeanDefinition, beanName);
		}
		if (candidate instanceof AnnotatedBeanDefinition annotatedBeanDefinition) {
			AnnotationConfigUtils.processCommonDefinitionAnnotations(annotatedBeanDefinition);
		}
		if (checkCandidate(beanName, candidate)) {
			BeanDefinitionHolder definitionHolder = new BeanDefinitionHolder(candidate, beanName);
			definitionHolder =
					AnnotationConfigUtils.applyScopedProxyMode(scopeMetadata, definitionHolder, this.registry);
			beanDefinitions.add(definitionHolder);
			registerBeanDefinition(definitionHolder, this.registry);
		}
	}
}
return beanDefinitions;
```

收不收先看过滤器：排除优先，再看包含，最后看 `@Conditional` 条件。

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ClassPathScanningCandidateComponentProvider.java:522-535 -->
```java
protected boolean isCandidateComponent(MetadataReader metadataReader) throws IOException {
	for (TypeFilter filter : this.excludeFilters) {
		if (filter.match(metadataReader, getMetadataReaderFactory())) {
			return false;
		}
	}
	for (TypeFilter filter : this.includeFilters) {
		if (filter.match(metadataReader, getMetadataReaderFactory())) {
			registerCandidateTypeForIncludeFilter(metadataReader.getClassMetadata().getClassName(), filter);
			return isConditionMatch(metadataReader);
		}
	}
	return false;
}
```

过了过滤器还要是独立的具体类（带 `@Lookup` 方法的抽象类例外）。

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ClassPathScanningCandidateComponentProvider.java:560-564 -->
```java
protected boolean isCandidateComponent(AnnotatedBeanDefinition beanDefinition) {
	AnnotationMetadata metadata = beanDefinition.getMetadata();
	return (metadata.isIndependent() && (metadata.isConcrete() ||
			(metadata.isAbstract() && metadata.hasAnnotatedMethods(Lookup.class.getName()))));
}
```

## 实现者写什么

在类上标 `@Component`（或带它的注解，如 `@Service`），并让扫描范围包住它（`@ComponentScan`）。

<!-- src: spring-context/src/main/java/org/springframework/stereotype/Component.java:55-59 -->
```java
@Target(ElementType.TYPE)
@Retention(RetentionPolicy.RUNTIME)
@Documented
@Indexed
public @interface Component {
```

## 写错了谁来拦

重名且不兼容，启动时抛 `ConflictingBeanDefinitionException`。

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ClassPathBeanDefinitionScanner.java:339-352 -->
```java
if (!(existingDef instanceof ScannedGenericBeanDefinition) &&
		(this.registry.isBeanDefinitionOverridable(beanName) || ObjectUtils.nullSafeEquals(
				beanDefinition.getBeanClassName(), existingDef.getBeanClassName()))) {
	return false;
}

// Scanned same file or equivalent class twice?
if (isCompatible(beanDefinition, existingDef)) {
	return false;
}

throw new ConflictingBeanDefinitionException("Annotation-specified bean name '" + beanName +
		"' for bean class [" + beanDefinition.getBeanClassName() + "] conflicts with existing, " +
		"non-compatible bean definition of same name and class [" + existingDef.getBeanClassName() + "]");
```

拦不住的几种：

- 漏标注解、类是抽象类或接口、是非静态内部类：静默不登记，只有 debug 或 trace 日志。
- 类在扫描包之外，或包名写错：什么都扫不到，不报错。
- `@Conditional` 不成立：静默跳过。
- 同名的位置上已经有手工登记的定义：扫到的这个被丢掉、返回 `false`（上面第一个 `if`）。前提是允许覆盖或两者是同一个类。
- 类路径上只要有一份非空的 `META-INF/spring.components`，扫哪个包都只认索引、不扫文件：从文件读出的索引算「全量」（见 `CandidateComponentsIndex` 构造器和 `findCandidateComponents`；前提是包含过滤器都支持索引，默认的 `@Component` 支持）。索引过期，或只有别的 jar 带了索引，你的类就漏掉。系统属性 `spring.index.ignore=true` 可以关掉。索引生成器自 6.1 起已弃用（`CandidateComponentsIndexer`），新项目别用。
- 扫到的顺序不是业务顺序。需要先后要另外声明。

## 照着写

### 规则

1. 一个部件一个类：实现标记接口并标级别注解，不写手工清单。检查：新增部件只新增一个文件。
2. 标了注解却不合格（没实现接口、抽象、非静态内部类、没有无参构造）就启动失败并点名。检查：给抽象类打标记，启动抛错。
3. 扫描结果必须包含必需部件清单，缺了启动失败。检查：把包名写错，启动抛错。
4. 简单类名重复就启动失败。检查：两个包里放同名类，启动抛错。
5. 按（级别，类全名）排序执行，同级之间不依赖先后。检查：多次启动顺序一致。
6. 构造方法不做事，工作放在 `run` 里。检查：构造方法是空的。（不在骨架里）
7. 记录每步的名字、结果、耗时；关键级别失败中止启动，其余继续。检查：让预热抛错，启动继续且报告里有它。
8. 支持按类全名屏蔽；名单里有不存在的名字要告警，必需部件不许屏蔽。检查：写错名字时有告警。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.*;
import java.lang.annotation.*;
import java.lang.reflect.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import java.util.jar.*;
import java.util.stream.*;

enum Level { INFRA, BUSINESS, PUBLIC }                // 按声明顺序执行，INFRA 失败即中止

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.TYPE)
@interface InitLevel { Level value(); }

interface StartupStep { void run() throws Exception; }
record Entry(Level level, String name, StartupStep step) {}
record Outcome(String name, boolean ok, long millis, String error) {}

final class StepCollector {
    static List<String> classNames(String pkg, ClassLoader loader) throws IOException, URISyntaxException {
        String dir = pkg.replace('.', '/');
        List<String> files = new ArrayList<>();
        for (URL url : Collections.list(loader.getResources(dir))) {
            if (url.getProtocol().equals("file")) {
                Path root = Path.of(url.toURI());
                try (Stream<Path> walk = Files.walk(root)) {
                    walk.forEach(p -> files.add(dir + "/" + root.relativize(p).toString().replace('\\', '/')));
                }
            } else if (url.openConnection() instanceof JarURLConnection jar) {
                try (JarFile file = new JarFile(new File(jar.getJarFileURL().toURI()))) {
                    file.stream().map(JarEntry::getName).filter(n -> n.startsWith(dir + "/")).forEach(files::add);
                }
            } else throw new IOException("扫不了这种位置: " + url);
        }
        return files.stream().filter(f -> f.endsWith(".class"))
                .map(f -> f.substring(0, f.length() - 6).replace('/', '.')).distinct().toList();
    }
    static List<Entry> collect(List<String> names, ClassLoader loader, Set<String> mustHave)
            throws ReflectiveOperationException {
        List<Entry> entries = new ArrayList<>();
        Set<String> simple = new HashSet<>(), full = new HashSet<>();
        for (String name : names) {
            Class<?> type = Class.forName(name, false, loader);
            InitLevel mark = type.getAnnotation(InitLevel.class);
            if (mark == null) continue;               // 规则 1：只认标记，没有手工清单
            // 规则 2：标了却不合格，启动失败
            if (!StartupStep.class.isAssignableFrom(type) || type.isInterface()
                    || Modifier.isAbstract(type.getModifiers())
                    || (type.isMemberClass() && !Modifier.isStatic(type.getModifiers())))
                throw new IllegalStateException("标了级别但不能用: " + name);
            // 规则 4：重名启动失败
            if (!simple.add(type.getSimpleName())) throw new IllegalStateException("类名重复: " + name);
            Constructor<?> ctor = type.getDeclaredConstructor();   // 规则 2：没有无参构造在此抛错
            ctor.setAccessible(true);
            entries.add(new Entry(mark.value(), name, (StartupStep) ctor.newInstance()));
            full.add(name);
        }
        Set<String> missing = new HashSet<>(mustHave);
        missing.removeAll(full);
        // 规则 3：缺必需部件启动失败
        if (!missing.isEmpty()) throw new IllegalStateException("缺少部件: " + missing);
        // 规则 5：顺序可复现
        entries.sort(Comparator.comparing(Entry::level).thenComparing(Entry::name));
        return List.copyOf(entries);
    }
}

final class Runner {
    static List<Outcome> runAll(List<Entry> entries, Set<String> disabled, Set<String> mustHave) {
        // 规则 8：名单写错要告警，必需部件不许屏蔽
        disabled.stream().filter(d -> entries.stream().noneMatch(e -> e.name().equals(d)))
                .forEach(d -> System.err.println("屏蔽名单里没有这个部件: " + d));
        if (disabled.stream().anyMatch(mustHave::contains))
            throw new IllegalStateException("必需部件不能屏蔽");
        List<Outcome> report = new ArrayList<>();
        for (Entry e : entries) {
            if (disabled.contains(e.name())) continue;
            long begin = System.nanoTime();
            Exception error = null;
            try { e.step().run(); } catch (Exception ex) {
                error = ex;
                if (ex instanceof InterruptedException) Thread.currentThread().interrupt();
            }
            Outcome o = new Outcome(e.name(), error == null,
                    (System.nanoTime() - begin) / 1_000_000, error == null ? null : error.toString());
            report.add(o);                            // 规则 7：逐个记录
            System.out.println(o);
            if (error != null && e.level() == Level.INFRA)
                throw new IllegalStateException("基础步骤失败: " + e.name(), error);
        }
        return report;
    }
}

@InitLevel(Level.INFRA) final class OpenOrderDb implements StartupStep { public void run() { } }
@InitLevel(Level.BUSINESS) final class WarmUpPrices implements StartupStep { public void run() { } }
@InitLevel(Level.PUBLIC) final class OpenOrderApi implements StartupStep { public void run() { } }

final class App {                                     // 装配和调用方
    static List<Outcome> boot(String pkg, Set<String> disabled) throws Exception {
        ClassLoader loader = Thread.currentThread().getContextClassLoader();
        Set<String> mustHave = Set.of(OpenOrderDb.class.getName(), OpenOrderApi.class.getName());
        List<Entry> entries = StepCollector.collect(StepCollector.classNames(pkg, loader), loader, mustHave);
        return Runner.runAll(entries, disabled, mustHave);   // 全部收齐、校验过才开始执行
    }
}
```

### 边界情况

- 空结果或 null：扫不到东西时必需清单对不上，启动失败。包名为 null 抛 `NullPointerException`。
- 重复：同名类启动失败。同一类在两个类路径位置出现，按全名去重后只收一次。
- 重入与并发：只在启动线程跑一次。`boot` 调两次会把每步再跑一遍，骨架没有挡。
- 失败或超时：`INFRA` 失败中止，已做的步骤不撤销（要撤销用 S08）。步骤卡住没有超时，业务里要在步骤内部设。
- 上限与长时间运行：只扫指定包。jar 里没有目录条目时 `getResources` 找不到这个包，里面的类会漏掉，只有必需清单里的能被发现。特殊打包方式（jar 套 jar）的位置协议不同，会抛错，要换成依赖注入框架自带的扫描。

### 和规格卡不一样的地方

- 框架对不合格的类静默跳过。**听规格卡**：标了级别却不合格就启动失败。
- 框架没有级别。**听规格卡**：用级别枚举，同级不依赖先后。
- 规格卡要求执行器在每个入口前后查残留（线程变量、事务）。骨架没做。**听规格卡**，步骤用到这些时要补。
