# 只有一步可换，就传个单方法接口（RowMapper）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z15-04`](cases/Z15-04.md)，部分 · [直接看「照着写」](#照着写)

它缺可选操作和缺省行为，算不上一张接口表。只差一步做法时，这正是够用的写法。

## 什么时候照它写

流程固定，只有一步因调用场合不同而不同，这一步一个方法就说得清。
业务例子：订单导出，取数、逐行循环、数量上限、错误信息都一样，只有「一个订单变成哪一行」不同。
什么时候别用：可换的操作有两个以上、有的可以不实现，改用 [接口表加缺省方法](S01-sql-parameter-source.md)。按请求里的编码挑实现，改用 [注册表](S02-sub-protocol-handler.md)。

## 框架固定的流程

接口只有一个方法。注释里说实现不该调 `next()`，没有代码检查。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/RowMapper.java:40-55 -->
```java
@FunctionalInterface
public interface RowMapper<T extends @Nullable Object> {

	/**
	 * Implementations must implement this method to map each row of data in the
	 * {@code ResultSet}. This method should not call {@code next()} on the
	 * {@code ResultSet}; it is only supposed to map values of the current row.
	 * @param rs the {@code ResultSet} to map (pre-initialized for the current row)
	 * @param rowNum the number of the current row
	 * @return the result object for the current row (may be {@code null})
	 * @throws SQLException if an SQLException is encountered while getting
	 * column values (that is, there's no need to catch SQLException)
	 */
	T mapRow(ResultSet rs, int rowNum) throws SQLException;

}
```

逐行循环归框架。到了 `maxRows` 就停，**不报错也不告诉调用方后面还有没有**。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/RowMapperResultSetExtractor.java:94-102 -->
```java
	@Override
	public List<T> extractData(ResultSet rs) throws SQLException {
		List<T> results = (this.rowsExpected > 0 ? new ArrayList<>(this.rowsExpected) : new ArrayList<>());
		int rowNum = 0;
		while (rs.next() && (this.maxRows == -1 || rowNum < this.maxRows)) {
			results.add(this.rowMapper.mapRow(rs, rowNum++));
		}
		return results;
	}
```

结果集的打开和关闭也归框架，实现者不用管。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:721-736 -->
```java
		return execute(psc, (PreparedStatementCallback<T>) ps -> {
			ResultSet rs = null;
			try {
				if (pss != null) {
					pss.setValues(ps);
				}
				rs = ps.executeQuery();
				return rse.extractData(rs);
			}
			finally {
				JdbcUtils.closeResultSet(rs);
				if (pss instanceof ParameterDisposer parameterDisposer) {
					parameterDisposer.cleanupParameters();
				}
			}
		}, true);
```

## 实现者写什么

调用时把实现传进去。自带的单列版本先查列数，不对就抛错。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/SingleColumnRowMapper.java:105-115 -->
```java
	@Override
	@SuppressWarnings("unchecked")
	public @Nullable T mapRow(ResultSet rs, int rowNum) throws SQLException {
		// Validate column count.
		ResultSetMetaData rsmd = rs.getMetaData();
		int nrOfColumns = rsmd.getColumnCount();
		if (nrOfColumns != 1) {
			throw new IncorrectResultSetColumnCountException(1, nrOfColumns);
		}

		// Extract column value from JDBC ResultSet.
```

另一种装法是做成字段，带缺省值，需要时整个换掉（JMS 解析目的地名字就是这样）。

<!-- src: spring-jms/src/main/java/org/springframework/jms/support/destination/JmsDestinationAccessor.java:60-63 -->
```java
	public void setDestinationResolver(DestinationResolver destinationResolver) {
		Assert.notNull(destinationResolver, "DestinationResolver must not be null");
		this.destinationResolver = destinationResolver;
	}
```

缺省值在字段声明处给：同一文件第 47 行。

## 写错了谁来拦

- 签名不对：编译器拦。
- 实现里调了 `next()`：没人拦，被它跳过的行不会进结果，读过了末尾还可能取值报错（从上面循环推断）。
- 返回 null：照样进结果列表，没人拦。
- 超过 `maxRows`：静默截断。

## 照着写

### 规则

1. 接口只有一个抽象方法，标 `@FunctionalInterface`；要加第二个必填方法时改成接口表。检查：注解在，编译器替你查。
2. 循环、上限、错误包装全在引擎里，实现只拿到当前这一项。检查：接口参数里没有游标、没有整个列表。
3. 有缺省实现的，字段声明时就给缺省值，替换时拒绝 null。检查：不做任何配置也能跑。
4. 实现抛的异常由引擎包一层，带上是哪一项，原因保留。检查：让第二条出错，异常里有它的订单号。
5. 返回值能不能是 null 写清楚，不能就当场报错。检查：返回 null 的实现让导出失败。
6. 超过上限要让调用方知道，不静默截断。检查：多一条时结果里有「还有更多」。
7. 不为它建注册表：调用处直接传，或装配时注入。检查：没有按名字查实现的 Map。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Order(String id, long amountFen, String buyer) {}

// 规则 1：一个方法
@FunctionalInterface
interface LineFormat {
    // 规则 2：只给当前这一单；规则 5：不许返回 null
    String format(Order order);
}

interface OrderQuery {
    List<Order> find(String day, int limit);               // 按订单号排序，最多 limit 条
}

record Export(List<String> lines, boolean truncated) {}

final class OrderExporter {
    private static final int MAX = 10_000;
    private final OrderQuery query;
    // 规则 3：缺省实现在声明处给
    private LineFormat defaultFormat = o -> o.id() + "," + o.amountFen();

    OrderExporter(OrderQuery query) { this.query = Objects.requireNonNull(query); }

    void setDefaultFormat(LineFormat format) {
        this.defaultFormat = Objects.requireNonNull(format, "format");
    }

    Export export(String day) { return export(day, defaultFormat); }

    // 规则 7：这次想换格式，直接传进来
    Export export(String day, LineFormat format) {
        Objects.requireNonNull(format, "format");
        List<Order> orders = query.find(day, MAX + 1);      // 规则 6：多取一条用来判断还有没有
        boolean truncated = orders.size() > MAX;
        List<String> lines = new ArrayList<>();
        // 规则 2：循环归引擎
        for (Order o : orders.subList(0, Math.min(orders.size(), MAX))) {
            String line;
            try {
                line = format.format(o);
            } catch (RuntimeException e) {
                // 规则 4：带上订单号，原因保留
                throw new IllegalStateException("导出失败，订单 " + o.id(), e);
            }
            // 规则 5：null 当场报错
            if (line == null) throw new IllegalStateException("格式返回 null，订单 " + o.id());
            lines.add(line);
        }
        return new Export(List.copyOf(lines), truncated);   // 规则 6：告诉调用方
    }
}

interface FileStore { void write(String name, List<String> lines); }

final class FinanceReport {
    private final OrderExporter exporter;
    private final FileStore files;
    FinanceReport(OrderExporter exporter, FileStore files) { this.exporter = exporter; this.files = files; }

    void run(String day) {
        Export export = exporter.export(day, o -> o.id() + "\t" + o.buyer() + "\t" + o.amountFen());
        // 规则 6：不完整的对账文件不落盘
        if (export.truncated()) throw new IllegalStateException(day + " 订单超过上限，要分批导出");
        files.write("finance-" + day + ".tsv", export.lines());   // 全部成功才写文件
    }
}

final class Wiring {
    static FinanceReport financeReport(OrderQuery query, FileStore files) {
        return new FinanceReport(new OrderExporter(query), files);
    }
}
```

### 边界情况

- 空输入或 null：当天没订单得到空列表；格式为 null 立刻抛。
- 重复或重入：导出不改数据，可重跑；重跑覆盖同名文件。
- 并发：引擎除缺省格式外无状态；`setDefaultFormat` 只在装配时调。实现如果带字段，每次新建一个。
- 失败或结果不明：任一单格式化失败，整份不产出。写文件半途失败，骨架没有处理，业务里要先写临时名再改名。
- 数量或时间上限：上限一万条，超过明确标出。
- 长时间运行：结果全在内存；量大要改成分页写出。
- 格式里字段带分隔符：骨架没有转义，业务里要处理。

### 和规格卡不一样的地方

- 只有一个必填操作，没有可选项、缺省语义表和登记时校验。这里照本页：一个方法不值得建接口表。
- 规格卡要求调用都经包装层。这一点听规格卡：实现只在引擎里被调，异常和空值在那里统一处理。
