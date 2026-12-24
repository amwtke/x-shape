# 上级角色自动带上下级权限（RoleHierarchyImpl）

[← 返回](README.md) · [构形页](../../../shapes/X03-table-driven.md) · 实例 [`Z02-06`](cases/Z02-06.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

「经理能做员工能做的一切」「总监又包含经理」，不想每个判断处都写「经理或员工」。
业务例子：报销系统里员工能提交，经理在此之外能审批，财务主管能打款。
还要「哪个地址要什么权限」：**两页一起用**。本页管角色有哪些权限，[权限表](S23-access-rule-table.md) 管地址要什么权限；地址表只写权限名，用本页展开后的集合判断，两张表一个版本一起发布（[接法](S23-access-rule-table.md#两张表一起用)）。
别什么时候用：要同时满足几项认证，用 [要求清单](NEW-required-checklist.md)。

## 框架固定的流程

一行是「高 > 低」。先切成「一步能到哪」。切分要求 `>` 两边有空白，`A>B` 整行切不开，静默无效：

<!-- src: core/src/main/java/org/springframework/security/access/hierarchicalroles/RoleHierarchyImpl.java:175-198 -->
```java
private static Map<String, Set<GrantedAuthority>> buildRolesReachableInOneStepMap(String hierarchy) {
	Map<String, Set<GrantedAuthority>> rolesReachableInOneStepMap = new HashMap<>();
	for (String line : hierarchy.split("\n")) {
		// Split on > and trim excessive whitespace
		String[] roles = line.trim().split("\\s+>\\s+");
		for (int i = 1; i < roles.length; i++) {
			String higherRole = roles[i - 1];
			GrantedAuthority lowerRole = new SimpleGrantedAuthority(roles[i]);
			Set<GrantedAuthority> rolesReachableInOneStepSet;
			if (!rolesReachableInOneStepMap.containsKey(higherRole)) {
				rolesReachableInOneStepSet = new HashSet<>();
				rolesReachableInOneStepMap.put(higherRole, rolesReachableInOneStepSet);
			}
			else {
				rolesReachableInOneStepSet = rolesReachableInOneStepMap.get(higherRole);
			}
			rolesReachableInOneStepSet.add(lowerRole);
			logger.debug(LogMessage.format(
					"buildRolesReachableInOneStepMap() - From role %s one can reach role %s in one step.",
					higherRole, lowerRole));
		}
	}
	return rolesReachableInOneStepMap;
}
```

建实例时把所有能到达的角色算出来，绕回自己就抛异常：

<!-- src: core/src/main/java/org/springframework/security/access/hierarchicalroles/RoleHierarchyImpl.java:206-231 -->
```java
private static Map<String, Set<GrantedAuthority>> buildRolesReachableInOneOrMoreStepsMap(
		Map<String, Set<GrantedAuthority>> hierarchy) {
	Map<String, Set<GrantedAuthority>> rolesReachableInOneOrMoreStepsMap = new HashMap<>();
	// iterate over all higher roles from rolesReachableInOneStepMap
	for (String roleName : hierarchy.keySet()) {
		Set<GrantedAuthority> rolesToVisitSet = new HashSet<>(hierarchy.get(roleName));
		Set<GrantedAuthority> visitedRolesSet = new HashSet<>();
		while (!rolesToVisitSet.isEmpty()) {
			// take a role from the rolesToVisit set
			GrantedAuthority lowerRole = rolesToVisitSet.iterator().next();
			rolesToVisitSet.remove(lowerRole);
			if (!visitedRolesSet.add(lowerRole) || !hierarchy.containsKey(lowerRole.getAuthority())) {
				continue; // Already visited role or role with missing hierarchy
			}
			else if (roleName.equals(lowerRole.getAuthority())) {
				throw new CycleInRoleHierarchyException();
			}
			rolesToVisitSet.addAll(hierarchy.get(lowerRole.getAuthority()));
		}
		rolesReachableInOneOrMoreStepsMap.put(roleName, visitedRolesSet);
		logger.debug(LogMessage.format(
				"buildRolesReachableInOneOrMoreStepsMap() - From role %s one can reach %s in one or more steps.",
				roleName, visitedRolesSet));
	}
	return rolesReachableInOneOrMoreStepsMap;
}
```

判权限前先展开身份里的权限，再看有没有要求的那个：

<!-- src: core/src/main/java/org/springframework/security/authorization/AuthoritiesAuthorizationManager.java:70-85 -->
```java
private boolean isAuthorized(Authentication authentication, Collection<String> authorities) {
	for (GrantedAuthority grantedAuthority : getGrantedAuthorities(authentication)) {
		String authority = grantedAuthority.getAuthority();
		if (authority == null) {
			continue;
		}
		if (authorities.contains(authority)) {
			return true;
		}
	}
	return false;
}

private Collection<? extends GrantedAuthority> getGrantedAuthorities(Authentication authentication) {
	return this.roleHierarchy.getReachableGrantedAuthorities(authentication.getAuthorities());
}
```

## 实现者写什么

用字符串或 builder 登记层级行，交给需要的裁决器。缺省是「不展开」，每个使用处各自持有一份层级，没传进去的地方就按原始权限判断。多因子要求清单和按用户名追加要求这两处**不展开层级**。

## 写错了谁来拦

- 启动时：成环；builder 写法里角色名为空。
- 静默：`>` 两边没空格；角色名拼错；用 builder 时又手写前缀，变成 `ROLE_ROLE_`。
- 表里没有的角色原样保留，什么也不多给，没有提示：

<!-- src: core/src/main/java/org/springframework/security/access/hierarchicalroles/RoleHierarchyImpl.java:154-164 -->
```java
	// Add roles reachable in one or more steps
	Set<GrantedAuthority> lowerRoles = this.rolesReachableInOneOrMoreStepsMap.get(authority.getAuthority());
	if (lowerRoles == null) {
		continue; // No hierarchy for the role
	}
	for (GrantedAuthority role : lowerRoles) {
		if (processedNames.add(role.getAuthority())) {
			reachableRoles.add(role);
		}
	}
}
```

## 照着写

### 规则

1. 层级只声明在一张表里：每个角色写「直接带哪些权限、包含哪些角色」，判断处不写「或者经理」。检查：业务代码里不出现角色名。
2. 整表装得上才用：引用没声明的角色、角色重复、权限名不在代码的清单里、包含自己或成环，都装不上；展开结果装表时算好、只读。检查：两个角色互相包含、权限名拼错，装表报错。
3. 改表只走「发布」：要有改表权限，带上打开编辑页时的版本号，版本对不上就拒绝、让运营重新加载；校验通过后一次换上，改完自己没了改表权限的不许发布。和地址表一起用时同一个版本。检查：两人基于同一版发布，只有一个成功。
4. 判断函数只收展开后的类型，原始角色名单传不进去。检查：拿角色名单直接调判断，编译不过。
5. 身份里不认识的角色什么都不给并记告警；没有身份就拒绝。检查：角色写错的账号得到拒绝和一条日志。
6. 身份的角色每次请求现取、表只取一次，撤掉角色后下个请求生效。检查：展开结果不缓存在会话里。
7. 继承来的权限不解除「不能审批自己的单」这类按数据的限制，另写一步。检查：经理审批自己的报销被拒。
8. 每个角色展开后有哪些权限能导出来给人核对。检查：有一个方法按角色名返回权限集合。

### 骨架

示意，已编译，内存里运行过（Java 21）：展开、经理带员工权限、和权限表合用、两人基于同一版发布只成一个、坏表被拒。审批那段和真实数据库没跑过。
下面的发布是单实例、内存版。多实例、存库、和地址表一起发布，照 [权限表](S23-access-rule-table.md) 的 `Gate`，不用本页的 `RoleAdmin`；审批这类业务判断也改用 `Gate.permissionsOf`，别再留第二份角色表。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;

record RoleData(String name, Set<String> own, Set<String> includes) {
    RoleData { own = Set.copyOf(own); includes = Set.copyOf(includes); }
}
interface RoleExpansion { Set<String> permissionsOf(Collection<String> roleNames); }

// 规则 4：只有角色表能造出它
final class Grants {
    private final Set<String> permissions;
    private Grants(Set<String> p) { permissions = Set.copyOf(p); }
    boolean has(String p) { return permissions.contains(p); }
    Set<String> all() { return permissions; }

    static final class RoleTable implements RoleExpansion {
        private final Map<String, Set<String>> expanded;

        RoleTable(List<RoleData> roles, Set<String> catalog) {
            Map<String, RoleData> byName = new LinkedHashMap<>();
            // 规则 2：重名、不认识的权限名
            for (RoleData r : roles) {
                if (byName.put(r.name(), r) != null) throw new IllegalStateException("角色重复: " + r.name());
                if (!catalog.containsAll(r.own())) throw new IllegalStateException("不认识的权限: " + r.name());
            }
            Map<String, Set<String>> done = new HashMap<>();
            // 规则 2：装表时全部展开
            for (String n : byName.keySet()) expand(n, byName, new LinkedHashSet<>(), done);
            expanded = Map.copyOf(done);
        }

        private static Set<String> expand(String name, Map<String, RoleData> byName,
                                          Set<String> path, Map<String, Set<String>> done) {
            if (done.containsKey(name)) return done.get(name);
            RoleData r = byName.get(name);
            // 规则 2：引用没声明的角色、成环
            if (r == null) throw new IllegalStateException("没声明的角色: " + name + "，引用链 " + path);
            if (!path.add(name)) throw new IllegalStateException("角色成环: " + path + " -> " + name);
            Set<String> out = new HashSet<>(r.own());
            // 规则 1：包含关系只从这张表读
            for (String lower : r.includes()) out.addAll(expand(lower, byName, path, done));
            path.remove(name);
            done.put(name, Set.copyOf(out));
            return done.get(name);
        }

        Grants of(Collection<String> roleNames) {
            Set<String> out = new HashSet<>();
            for (String n : roleNames) {
                Set<String> p = expanded.get(n);
                // 规则 5：不认识的角色什么都不给
                if (p == null) System.getLogger("role").log(System.Logger.Level.WARNING, "未知角色 {0}", n);
                else out.addAll(p);
            }
            return new Grants(out);
        }

        public Set<String> permissionsOf(Collection<String> roleNames) { return of(roleNames).all(); }

        // 规则 8：给评审和测试核对
        Set<String> expandedOf(String role) { return expanded.getOrDefault(role, Set.of()); }
    }
}

final class RoleAdmin {   // 当前版本和发布
    record Versioned(long version, Grants.RoleTable table) {}
    private final AtomicReference<Versioned> current;
    private final Set<String> catalog;
    RoleAdmin(List<RoleData> initial, Set<String> catalog) {
        this.catalog = catalog;
        current = new AtomicReference<>(new Versioned(1, new Grants.RoleTable(initial, catalog)));
    }
    Versioned current() { return current.get(); }

    // 规则 3：带版本号发布，不直接覆盖
    long publish(Set<String> editorRoles, long baseVersion, List<RoleData> roles) {
        Versioned now = current.get();
        if (!now.table().of(editorRoles).has("ROLE_EDIT")) throw new SecurityException("无权限");
        if (now.version() != baseVersion) throw new IllegalStateException("表已被别人改过，请重新加载");
        Versioned next = new Versioned(baseVersion + 1, new Grants.RoleTable(roles, catalog));
        if (!next.table().of(editorRoles).has("ROLE_EDIT")) throw new IllegalArgumentException("改完后你自己改不了表");
        if (!current.compareAndSet(now, next)) throw new IllegalStateException("表已被别人改过，请重新加载");
        return next.version();
    }
}

interface UserRoles { Set<String> rolesOf(String userId); }
record Expense(String id, String applicantId, String status, long version) {}
interface Expenses {
    Expense load(String id);
    boolean approveIfPending(String id, long version, String approverId);   // 带状态和版本条件的更新
}

final class ApproveExpense {   // 调用方
    private final RoleAdmin admin;
    private final UserRoles users;
    private final Expenses expenses;

    ApproveExpense(RoleAdmin admin, UserRoles users, Expenses expenses) {
        this.admin = admin; this.users = users; this.expenses = expenses;
    }

    void approve(String currentUserId, String expenseId) {
        // 规则 5：没有身份就拒绝
        if (currentUserId == null) throw new SecurityException("未登录");
        // 规则 6：角色现取
        Grants g = admin.current().table().of(users.rolesOf(currentUserId));
        if (!g.has("EXPENSE_APPROVE")) throw new SecurityException("无权限");
        Expense e = expenses.load(expenseId);
        // 规则 7：层级给不了审批自己的单
        if (e == null || e.applicantId().equals(currentUserId)) throw new SecurityException("无权限");
        if (!expenses.approveIfPending(e.id(), e.version(), currentUserId))
            throw new IllegalStateException("单据状态已变");
    }
}

final class ExpenseWiring {   // 装配
    static final Set<String> CATALOG = Set.of("EXPENSE_SUBMIT", "EXPENSE_APPROVE", "EXPENSE_PAY", "ROLE_EDIT");
    static RoleAdmin build() {
        return new RoleAdmin(List.of(
                new RoleData("employee", Set.of("EXPENSE_SUBMIT"), Set.of()),
                new RoleData("manager", Set.of("EXPENSE_APPROVE"), Set.of("employee")),
                new RoleData("finance-lead", Set.of("EXPENSE_PAY"), Set.of("manager")),
                new RoleData("admin", Set.of("ROLE_EDIT"), Set.of())), CATALOG);
    }
}
```

### 边界情况

- 空输入或 null：用户没有任何角色，权限为空，拒绝；单据不存在按无权限处理。
- 重复或重入：重复的角色名启动失败；重复审批被状态条件挡掉。
- 并发：角色表整表换，一次请求用同一份；两人同时发布只成一个；审批用带版本的更新。
- 多实例：本页的内存版只管一个进程，别的实例不会跟着换；照权限表页的做法。
- 失败或超时后结果不明：查角色抛异常时直接抛出，动作不执行。
- 数量或时间上限：角色几十个以内递归没有问题。
- 长时间运行：撤角色、改包含关系，已登录的人下个请求就按新的算；`UserRoles` 自己做缓存时要管失效，骨架没有处理。
- 谁能给别人授角色（只能授自己展开结果覆盖得住的）：骨架没有处理。

### 和规格卡不一样的地方

变体是 NEW，没有规格卡，对照构形页：
- 构形页的行彼此独立，这里一行引用别的行。**这里照本页**：装表时要查引用存在和无环，理由是少一项就会静默少给或展开不停。
- 框架里写错的行静默无效。**听构形页**：写错要在启动时报出来。
- 框架让各使用处自己选要不要展开。业务代码里只留展开后的类型一条路。
- 框架展开的起点是身份对象里带着的权限（通常登录时写进去、跟着会话走），撤掉某人的角色要等身份重建才生效。业务代码听本页：角色每次现取。
