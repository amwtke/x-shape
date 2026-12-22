# 各家异常翻成同一套异常（PersistenceExceptionTranslator）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 `Z16-16`，贴合

## 什么时候照它写

接了几家外部系统，各抛各的异常，业务只想按「能不能重试、是不是重复、是不是找不到」来处理。业务例子：支付对接多个渠道，每家的错误类型翻成「渠道暂时不可用」「重复下单」「余额不足」。
什么时候别用：只有一家且不打算换；或者业务就是要按那家的原始错误码分支处理。

## 框架固定的流程

每个翻译器只回答自己认得的异常，不认得返回 `null`。链按顺序问，第一个非空的算数。

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/ChainedPersistenceExceptionTranslator.java:47-56 -->
```java
@Override
public @Nullable DataAccessException translateExceptionIfPossible(RuntimeException ex) {
	for (PersistenceExceptionTranslator pet : this.delegates) {
		DataAccessException translatedDex = pet.translateExceptionIfPossible(ex);
		if (translatedDex != null) {
			return translatedDex;
		}
	}
	return null;
}
```

拦截器接住 `RuntimeException`，交给链翻译。没显式指定翻译器时，链是首次出错时收集容器里全部翻译器、按顺序排好的（`:158-163`）。

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/PersistenceExceptionTranslationInterceptor.java:126-147 -->
```java
catch (RuntimeException ex) {
	// Let it throw raw if the type of the exception is on the throws clause of the method.
	if (!this.alwaysTranslate && ReflectionUtils.declaresException(mi.getMethod(), ex.getClass())) {
		throw ex;
	}
	else {
		PersistenceExceptionTranslator translator = this.persistenceExceptionTranslator;
		if (translator == null) {
			Assert.state(this.beanFactory != null,
					"Cannot use PersistenceExceptionTranslator autodetection without ListableBeanFactory");
			try {
				translator = detectPersistenceExceptionTranslators(this.beanFactory);
			}
			catch (BeanCreationNotAllowedException ex2) {
				// Cannot create PersistenceExceptionTranslator bean on shutdown:
				// fall back to rethrowing original exception without translation
				throw ex;
			}
			this.persistenceExceptionTranslator = translator;
		}
		throw DataAccessUtils.translateIfNecessary(ex, translator);
	}
```

谁都不认得时，原异常原样抛出：

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/DataAccessUtils.java:342-343 -->
```java
DataAccessException dae = pet.translateExceptionIfPossible(rawException);
return (dae != null ? dae : rawException);
```

## 实现者写什么

实现一个方法。框架自带的 Hibernate 翻译器：先认自家类型，再剥一层包装，最后退到 JPA 标准异常。

<!-- src: spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/HibernateExceptionTranslator.java:89-100 -->
```java
@Override
public @Nullable DataAccessException translateExceptionIfPossible(RuntimeException ex) {
	if (ex instanceof HibernateException hibernateEx) {
		return convertHibernateAccessException(hibernateEx);
	}
	if (ex instanceof PersistenceException) {
		if (ex.getCause() instanceof HibernateException hibernateEx) {
			return convertHibernateAccessException(hibernateEx);
		}
	}
	return EntityManagerFactoryUtils.convertJpaAccessExceptionIfPossible(ex);
}
```

最后这个公共函数开头有两条很宽的规则：

<!-- src: spring-orm/src/main/java/org/springframework/orm/jpa/EntityManagerFactoryUtils.java:469-474 -->
```java
if (ex instanceof IllegalStateException) {
	return new InvalidDataAccessApiUsageException(ex.getMessage(), ex);
}
if (ex instanceof IllegalArgumentException) {
	return new InvalidDataAccessApiUsageException(ex.getMessage(), ex);
}
```

这和接口注释「用户代码的异常不要翻」不完全一致。链里有 JPA 或 Hibernate 翻译器时，仓储方法里业务自己抛的 `IllegalArgumentException`，也会变成 `InvalidDataAccessApiUsageException`（除非方法签名声明了它）。

## 写错了谁来拦

编译器只保证返回类型是 `DataAccessException` 的子类。其余没人拦：

- 归到瞬时（`TransientDataAccessException`）还是非瞬时，翻错了不会报错，但上层重试会做错决定。
- 漏认的异常原样漏到业务层。按统一类型写的 `catch` 抓不到它。
- 认得太宽的翻译器排在前面，会抢走后面翻译器的异常。
- 只处理 `RuntimeException`。受检异常和 `Error` 不经过这里。
- 方法的 `throws` 里声明了原异常类型或它的父类时，默认不翻译（上面拦截器的第一个 `if`）。这是静默跳过。
- 出错时容器正在关闭、建不了翻译器，也原样抛出。

## 照着写

1. 定义自己的异常基类，翻译方法的返回类型限定为它。检查：签名里没有 `RuntimeException` 当返回类型。
2. 不认得返回 `null`，不要包成「未知错误」，否则后面的翻译器没机会。检查：传一个别家异常，返回 `null`。
3. 只认本家的类型。检查：传 `IllegalArgumentException`、`NullPointerException`，返回 `null`。
4. 翻译结果必须把原异常带作 cause。检查：`getCause()` 就是传入的对象。
5. 每个结果要么继承「可重试」要么继承「不可重试」。链尾漏掉的异常记一条告警。

示意，已编译，未运行（Java）：

<!-- stub: static class AcmeException extends RuntimeException { String code() { return ""; } } -->

```text
abstract class PayException extends RuntimeException {
    PayException(String m, Throwable cause) { super(m, cause); }
}
class TransientPayException extends PayException {
    TransientPayException(Throwable c) { super("渠道暂时不可用", c); }
}
class PermanentPayException extends PayException {     // 不可重试
    PermanentPayException(String m, Throwable c) { super(m, c); }
}
class DuplicateOrderException extends PermanentPayException {
    DuplicateOrderException(Throwable c) { super("重复下单", c); }
}
interface Translator { PayException translate(RuntimeException ex); }  // 不认得返回 null
final class AcmeTranslator implements Translator {
    public PayException translate(RuntimeException ex) {
        if (!(ex instanceof AcmeException acme)) return null;
        if ("BUSY".equals(acme.code())) return new TransientPayException(ex);
        if ("DUP".equals(acme.code())) return new DuplicateOrderException(ex);
        return null;
    }
}
static RuntimeException translate(RuntimeException ex, List<Translator> chain) {
    for (Translator t : chain) {
        PayException p = t.translate(ex);
        if (p != null) return p;
    }
    System.getLogger("pay").log(System.Logger.Level.WARNING, "没人认得的异常", ex);
    return ex;
}
```

和规格卡不一样的地方：

- 翻译的是失败本身，不是请求数据。
- 认不出时不拒绝，原样放行。规格卡要求表达不了就带原因拒绝。
