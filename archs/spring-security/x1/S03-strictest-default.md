# 没配就取最严的，挑不出就起不来（DefaultBearerTokenResolver 等）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z22-10`](cases/Z22-10.md)、[`Z10-05`](cases/Z10-05.md)、[`Z09-07`](cases/Z09-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

安全相关的做法启动时定一种：令牌从哪取、用哪种校验器、用户从哪查。没配也能跑，但缺省必须是最保守的。
业务例子：支付开放接口默认只认请求头里的令牌；要兼容老商户的网址带参，必须显式打开。
什么时候别用：只是换个跳转页、返回格式，照 [默认插槽](../../spring/x1/S03-default-slot.md)。

## 框架固定的流程

放宽项是两个布尔字段，缺省都是关。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/DefaultBearerTokenResolver.java:48-50 -->
```java
	private boolean allowFormEncodedBodyParameter = false;

	private boolean allowUriQueryParameter = false;
```

读网址参数要同时满足：开关打开、并且是 GET。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/DefaultBearerTokenResolver.java:106-112 -->
```java
	private @Nullable String resolveAccessTokenFromQueryString(HttpServletRequest request) {
		if (!this.allowUriQueryParameter || !HttpMethod.GET.name().equals(request.getMethod())) {
			return null;
		}

		return resolveToken(request.getParameterValues(ACCESS_TOKEN_PARAMETER_NAME));
	}
```

多处来源最多出现一个令牌，多了直接报错，不挑一个用。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/DefaultBearerTokenResolver.java:70-80 -->
```java
		String accessToken = null;
		for (String token : accessTokens) {
			if (accessToken == null) {
				accessToken = token;
			}
			else if (token != null) {
				BearerTokenError error = BearerTokenErrors
					.invalidRequest("Found multiple bearer tokens in the request");
				throw new OAuth2AuthenticationException(error);
			}
		}
```

互斥的做法在装配时检查。没给自定义解析器时，两种令牌格式一种不给、给两种，都启动失败；给了解析器，两种就都不许再配。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/oauth2/server/resource/OAuth2ResourceServerConfigurer.java:340-355 -->
```java
	private void validateConfiguration() {
		if (this.authenticationManagerResolver == null) {
			Assert.state(this.jwtConfigurer != null || this.opaqueTokenConfigurer != null,
					"Jwt and Opaque Token are the only supported formats for bearer tokens "
							+ "in Spring Security and neither was found. Make sure to configure JWT "
							+ "via http.oauth2ResourceServer().jwt() or Opaque Tokens via "
							+ "http.oauth2ResourceServer().opaqueToken().");
			Assert.state(this.jwtConfigurer == null || this.opaqueTokenConfigurer == null,
					"Spring Security only supports JWTs or Opaque Tokens, not both at the " + "same time.");
		}
		else {
			Assert.state(this.jwtConfigurer == null && this.opaqueTokenConfigurer == null,
					"If an authenticationManagerResolver() is configured, then it takes "
							+ "precedence over any jwt() or opaqueToken() configuration.");
		}
	}
```

部件按固定顺序找：显式给的、容器里类型唯一的那个、内置缺省。按类型查找在有多个候选、又没标首选（`@Primary`）时返回空。各部件查的级数不完全一样。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/RequestCacheConfigurer.java:133-140 -->
```java
	private <T> T getBeanOrNull(Class<T> type) {
		ApplicationContext context = getBuilder().getSharedObject(ApplicationContext.class);
		if (context == null) {
			return null;
		}

		return context.getBeanProvider(type).getIfUnique();
	}
```

## 实现者写什么

填一个实现，或打开一个开关。开关要调 setter，代码里看得见。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/DefaultBearerTokenResolver.java:147-149 -->
```java
	public void setAllowUriQueryParameter(boolean allowUriQueryParameter) {
		this.allowUriQueryParameter = allowUriQueryParameter;
	}
```

## 写错了谁来拦

互斥检查会让启动失败。下面这些没人拦：

- 按类型查到两个候选时，有些部件静默落到内置缺省，你配的两个都没生效，也没有提示。
- 各个部件各写一遍查找，级数和顺序不完全一样（见 [`Z09-07`](cases/Z09-07.md)）。
- 打开放宽项没有日志。

## 照着写

### 规则

1. 什么都不配时用最严的做法。检查：空配置下，网址带的令牌被拒。
2. 放宽只能显式打开，启动时记一行日志。检查：日志里能看到打开了什么。
3. 挑实现只在一处，顺序固定：显式指定、唯一候选、否则启动失败或落到「全部拒绝」。检查：没有第二处查找。
4. 候选多于一个又没指定，启动失败，不静默用缺省。检查：放两个候选，启动报错。
5. 互斥的几种配置不能同时给；一种没给又挑不出唯一候选，启动失败。检查：给两种、零种且无候选都启动失败。
6. 装配后不可变。检查：字段全是 final，没有 setter。
7. 运行时没有结论就拒绝：没带、带了两个、校验抛错，都是不通过。检查：三种情况返回同一个结果。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface TokenVerifier { Optional<String> merchantOf(String token); }

record ApiRequest(String authorizationHeader, String queryToken) {
    @Override public String toString() { return "ApiRequest[令牌不打印]"; }
}

// 规则 1：默认值就是最严的；规则 6：record 不可变
record ApiAuthConfig(boolean allowQueryToken, TokenVerifier signed, TokenVerifier lookup) {
    static ApiAuthConfig strict() { return new ApiAuthConfig(false, null, null); }
}

final class ApiAuth {
    private final boolean allowQueryToken;
    private final TokenVerifier verifier;

    private ApiAuth(boolean allowQueryToken, TokenVerifier verifier) {
        this.allowQueryToken = allowQueryToken;
        this.verifier = verifier;
    }

    // 规则 3：唯一挑实现的地方
    static ApiAuth assemble(ApiAuthConfig config, List<TokenVerifier> discovered) {
        TokenVerifier chosen;
        // 规则 5：签名校验和查库校验，显式时只能给一种
        if (config.signed() != null && config.lookup() != null) {
            throw new IllegalStateException("签名校验和查库校验不能同时配");
        }
        TokenVerifier explicit = config.signed() != null ? config.signed() : config.lookup();
        if (explicit != null) {
            chosen = explicit;
        } else if (discovered.size() == 1) {
            chosen = discovered.get(0);
        } else {
            // 规则 4、规则 5：零个和多个都不猜
            throw new IllegalStateException("需要恰好一个令牌校验器，发现 " + discovered.size() + " 个");
        }
        if (config.allowQueryToken()) {
            // 规则 2
            System.getLogger("auth").log(System.Logger.Level.WARNING, "已放宽：接受网址里的令牌");
        }
        return new ApiAuth(config.allowQueryToken(), chosen);
    }

    Optional<String> authenticate(ApiRequest request) {
        String header = request.authorizationHeader();
        String fromHeader = header != null && header.regionMatches(true, 0, "Bearer ", 0, 7)
                ? header.substring(7).strip() : null;
        String fromQuery = request.queryToken();
        // 规则 1：没打开时网址参数不算数
        if (fromQuery != null && !allowQueryToken) return Optional.empty();
        // 规则 7：没带、带了两个、空串、抛错，都不通过
        if (fromHeader != null && fromQuery != null) return Optional.empty();
        String token = fromHeader != null ? fromHeader : fromQuery;
        if (token == null || token.isBlank()) return Optional.empty();
        try {
            return verifier.merchantOf(token);
        } catch (RuntimeException e) {
            System.getLogger("auth").log(System.Logger.Level.WARNING, "令牌校验出错 " + e.getClass().getSimpleName());
            return Optional.empty();
        }
    }
}

record Payment(String merchantId, String orderNo, long cents) {}

interface PaymentStore { void create(Payment payment); }

final class PaymentApi {
    private final ApiAuth auth;
    private final PaymentStore payments;
    PaymentApi(ApiAuth auth, PaymentStore payments) { this.auth = auth; this.payments = payments; }

    int pay(ApiRequest request, String orderNo, long cents) {
        Optional<String> merchant = auth.authenticate(request);
        if (merchant.isEmpty()) return 401;              // 规则 7：先认证，后做事
        payments.create(new Payment(merchant.get(), orderNo, cents));
        return 201;
    }
}

final class App {
    // 装配：启动时调一次
    static PaymentApi wire(List<TokenVerifier> discovered, PaymentStore payments) {
        return new PaymentApi(ApiAuth.assemble(ApiAuthConfig.strict(), discovered), payments);
    }
}
```

### 边界情况

- 空输入或 null：没带令牌返回 401；配置对象为 null 启动就抛错。
- 重复或重入：认证只读，可重复。
- 并发：装配后只读；校验器自己要线程安全。
- 失败或超时后结果不明：校验出错按不通过。超时时间在校验器里设。
- 数量或时间上限：不涉及：候选是固定的几个。令牌过期骨架没有处理：校验器要用注入的时钟自己判。
- 长时间运行：改配置要重启。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9：挑选只写在 `assemble` 一处，显式给的优先于发现的；显式给两种、或没显式给而发现的不是恰好一个，都启动失败；装配后字段全是 final。运行时出错直接拒绝，不换另一个校验器。照本页：安全相关的做法启动时定一种；需求明确要在线切换时听规格卡。
- 规格卡硬规则 10 要求启动时记下选了谁、为什么。骨架只在打开放宽项时记日志，没记用的是哪个校验器。听规格卡：补一行，写明校验器的类名，是显式给的还是唯一发现的。
- 规格卡 R13 要求每个实现接入前过同一套契约测试，本页没写。听规格卡：每个校验器都用同一组有效、过期、伪造的令牌测一遍。
