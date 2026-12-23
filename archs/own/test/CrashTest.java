import java.lang.reflect.*;
import java.sql.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import javax.sql.DataSource;
import org.h2.jdbcx.JdbcDataSource;

/**
 * 打款恢复的测试。同目录的 run.sh 从例子页里抽出骨架，和本文件一起编译运行。
 *
 * 强杀：子进程收一批两笔并打款，跑到第 k 个「数据库操作或银行调用的前后」就 halt（不执行任何收尾），
 * 再由正常进程接手，最后逐笔核对本地账和银行账。两个库都在父进程里，子进程死了它们还在。
 * 假银行会记违规：收到请求时本地没有提交 SENDING；同一个键换了收款人或金额；单实例下对已付的键又付一次。
 */
public class CrashTest {
    static final long T0 = 1_800_000_000_000L, MIN = 60_000, HOUR = 60 * MIN;
    static final List<Line> TWO = List.of(new Line("alice", 300), new Line("bob", 200));
    static int events = 0, killAt = 0, bad = 0;

    static void point(String what) {
        if (killAt > 0 && ++events == killAt) {
            System.out.println("KILL " + what);
            System.out.flush();
            Runtime.getRuntime().halt(9);
        }
    }

    static Object wrap(Object o, Class<?> itf) {
        return Proxy.newProxyInstance(CrashTest.class.getClassLoader(), new Class<?>[]{itf}, (p, m, a) -> {
            boolean hit = Set.of("executeUpdate", "executeQuery", "commit", "rollback").contains(m.getName());
            if (hit) point("before " + m.getName());
            Object r;
            try { r = m.invoke(o, a); } catch (InvocationTargetException e) { throw e.getCause(); }
            if (hit) point("after " + m.getName());
            if (r instanceof PreparedStatement) return wrap(r, PreparedStatement.class);
            if (r instanceof Connection) return wrap(r, Connection.class);
            return r;
        });
    }

    static DataSource ds(String url) { JdbcDataSource d = new JdbcDataSource(); d.setURL(url); return d; }

    /** 假银行：自己的库，按键去重。mode：PAID、REJECTED、MIX（按键固定地付或拒）、BADKEY（每次换键，对照组）。 */
    static class FakeBank implements Bank {
        final DataSource b, local; final String mode; final double flaky; final boolean strict;
        final Random rnd = new Random(7);
        FakeBank(DataSource b, DataSource local, String mode, double flaky, boolean strict) {
            this.b = b; this.local = local; this.mode = mode; this.flaky = flaky; this.strict = strict;
        }
        void maybeTimeout() throws Exception { synchronized (rnd) { if (rnd.nextDouble() < flaky) throw new java.net.SocketTimeoutException("超时"); } }
        String verdict(String k) { return switch (mode) { case "BADKEY" -> "PAID"; case "MIX" -> Math.floorMod(k.hashCode(), 4) == 0 ? "REJECTED" : "PAID"; default -> mode; }; }

        public Outcome pay(String k, String payee, long cents) throws Exception {
            maybeTimeout();
            point("before bank.pay");
            if (local != null && one(local, "SELECT COUNT(*) FROM transfer WHERE id='" + k + "' AND status='SENDING'") != 1) foul("调银行时本地还没有提交 SENDING " + k);
            String key = mode.equals("BADKEY") ? k + UUID.randomUUID() : k;
            try (Connection c = b.getConnection(); PreparedStatement p = c.prepareStatement("INSERT INTO paid VALUES(?,?,?,?)")) {
                p.setString(1, key); p.setString(2, payee); p.setLong(3, cents); p.setString(4, verdict(k));
                p.executeUpdate();
            } catch (SQLException e) {
                if (!e.getSQLState().startsWith("23")) throw e;
                if (strict) foul("没先查就重发 " + k);
                if (one(b, "SELECT COUNT(*) FROM paid WHERE k='" + k + "' AND payee='" + payee + "' AND cents=" + cents) != 1) foul("同一个键换了内容 " + k);
            }
            point("after bank.pay");
            maybeTimeout();
            return look(key);
        }
        public Outcome query(String k) throws Exception {
            maybeTimeout();
            point("before bank.query");
            Outcome o = look(k);
            point("after bank.query");
            return o;
        }
        Outcome look(String k) throws Exception {
            try (Connection c = b.getConnection(); PreparedStatement p = c.prepareStatement("SELECT outcome FROM paid WHERE k=?")) {
                p.setString(1, k);
                ResultSet r = p.executeQuery();
                return r.next() ? Outcome.valueOf(r.getString(1)) : Outcome.NOT_FOUND;
            }
        }
        void foul(String s) throws SQLException { try (Connection c = b.getConnection()) { c.createStatement().executeUpdate("INSERT INTO foul VALUES('" + s + "')"); } }
    }

    static long one(DataSource d, String q) throws SQLException { try (Connection c = d.getConnection(); ResultSet r = c.createStatement().executeQuery(q)) { r.next(); return r.getLong(1); } }
    static String str(DataSource d, String q) throws SQLException { try (Connection c = d.getConnection(); ResultSet r = c.createStatement().executeQuery(q)) { return r.next() ? r.getString(1) : null; } }
    static final List<Connection> keep = Collections.synchronizedList(new ArrayList<>());

    /** 建一对空库，账户里有 total。 */
    record World(DataSource local, DataSource bank, long total) {
        static World of(String n, long total) throws Exception {
            Connection a = DriverManager.getConnection("jdbc:h2:mem:" + n), b = DriverManager.getConnection("jdbc:h2:mem:" + n + "b");
            keep.add(a); keep.add(b);
            a.createStatement().execute(Payouts.SCHEMA);
            a.createStatement().execute("INSERT INTO account VALUES('corp'," + total + ",0)");
            b.createStatement().execute("CREATE TABLE paid(k VARCHAR(200) PRIMARY KEY, payee VARCHAR(64), cents BIGINT, outcome VARCHAR(10)); CREATE TABLE foul(s VARCHAR(200))");
            return new World(ds("jdbc:h2:mem:" + n), ds("jdbc:h2:mem:" + n + "b"), total);
        }
        String status(String id) throws SQLException { return str(local, "SELECT status FROM transfer WHERE id='" + id + "'"); }
        long frozen() throws SQLException { return one(local, "SELECT frozen FROM account"); }
        long available() throws SQLException { return one(local, "SELECT available FROM account"); }

        /** 逐笔核对：每一笔都有定论、银行最多付一次、收款人和金额没变、两边结论一致、总额守恒。对得上返回 null。 */
        String audit(String batch, List<Line> lines) throws SQLException {
            StringBuilder s = new StringBuilder();
            long out = 0;
            for (int i = 0; i < lines.size(); i++) {
                String id = batch + "-" + i, st = status(id);
                long n = one(bank, "SELECT COUNT(*) FROM paid WHERE k LIKE '" + id + "%' AND (k='" + id + "' OR LENGTH(k)>30) AND outcome='PAID'");
                long same = one(bank, "SELECT COUNT(*) FROM paid WHERE k LIKE '" + id + "%' AND (k='" + id + "' OR LENGTH(k)>30) AND outcome='PAID' AND payee='" + lines.get(i).payee() + "' AND cents=" + lines.get(i).cents());
                if (!("PAID".equals(st) && n == 1 && same == 1 || "FAILED".equals(st) && n == 0)) s.append(id + " 本地" + st + " 银行付了" + n + "次(内容相符" + same + ") ");
                if ("PAID".equals(st)) out += lines.get(i).cents();
            }
            if (frozen() != 0 || available() + out != total) s.append("可用" + available() + " 冻结" + frozen() + " 本地已付" + out + " ");
            String foul = str(bank, "SELECT s FROM foul");
            if (foul != null) s.append("违规：" + foul);
            return s.isEmpty() ? null : s.toString();
        }
    }

    static void child(String n, String port, String mode, long now) throws Exception {
        String u = "jdbc:h2:tcp://localhost:" + port + "/mem:";
        Payouts p = new Payouts((DataSource) wrap(ds(u + n), DataSource.class), new FakeBank(ds(u + n + "b"), ds(u + n), mode, 0, true), () -> now);
        p.submit("B1", "corp", TWO);
        p.runOnce();
        System.out.println("EVENTS " + events);
    }
    static int spawn(String n, String port, String mode, int kill, long now, StringBuilder log) throws Exception {
        Process p = new ProcessBuilder("java", "-XX:TieredStopAtLevel=1", "-XX:+UseSerialGC", "-cp", System.getProperty("java.class.path"),
                "CrashTest", "child", n, port, mode, "" + kill, "" + now).redirectErrorStream(true).start();
        log.append(new String(p.getInputStream().readAllBytes()));
        return p.waitFor();
    }
    static String trial(String n, String port, String mode, int k1, int k2, AtomicInteger killed) throws Exception {
        World w = World.of(n, 1000);
        StringBuilder log = new StringBuilder();
        long now = T0;
        for (int k : k2 > 0 ? new int[]{k1, k2} : new int[]{k1}) {
            int rc = spawn(n, port, mode, k, now, log);
            if (rc == 9) killed.incrementAndGet(); else if (rc != 0) return "子进程异常 " + log;
            now += 2 * MIN;
        }
        for (int i = 0; i < 3; i++, now += 2 * MIN) {
            long t = now;
            Payouts p = new Payouts(w.local, new FakeBank(w.bank, w.local, mode, 0, true), () -> t);
            p.submit("B1", "corp", TWO);
            p.runOnce();
        }
        String e = w.audit("B1", TWO);
        return e == null ? null : "第 " + k1 + (k2 > 0 ? "、" + k2 : "") + " 点：" + e;
    }
    static void check(boolean ok, String s) { System.out.println((ok ? "通过  " : "失败  ") + s); if (!ok) bad++; }

    static void kills(String mode, int n, int step2, String port, boolean expectOk, String title) throws Exception {
        ExecutorService ex = Executors.newFixedThreadPool(8);
        try {
            AtomicInteger killed = new AtomicInteger();
            List<Future<String>> fs = new ArrayList<>();
            for (int k2 = step2 > 0 ? 1 : 0; k2 <= (step2 > 0 ? n : 0); k2 += Math.max(step2, 1))
                for (int k = 1; k <= n; k++) { int a = k, c = k2; fs.add(ex.submit(() -> trial(mode + "x" + a + "y" + c, port, mode, a, c, killed))); }
            List<String> errs = new ArrayList<>();
            for (Future<String> f : fs) { String e = f.get(); if (e != null) errs.add(e); }
            check(errs.isEmpty() == expectOk, title + "：" + fs.size() + " 轮，强杀 " + killed + " 次，账不平 " + errs.size() + " 轮");
            errs.stream().limit(2).forEach(e -> System.out.println("      " + e));
        } finally { ex.shutdownNow(); }
    }

    static boolean fails(Callable<?> c) { try { c.call(); return false; } catch (IllegalStateException | IllegalArgumentException e) { return true; } catch (Exception e) { throw new RuntimeException(e); } }

    static void many() throws Exception {
        World w = World.of("many", 60_000);
        List<Line> lines = new ArrayList<>();
        for (int i = 0; i < 200; i++) lines.add(new Line("p" + i, 100 + i));
        AtomicLong now = new AtomicLong(T0);
        Now ck = () -> now.addAndGet(37);
        FakeBank fb = new FakeBank(w.bank, null, "MIX", 0.3, false);
        ExecutorService ex = Executors.newFixedThreadPool(8);
        try {
            List<Future<?>> fs = new ArrayList<>();
            for (int i = 0; i < 8; i++) fs.add(ex.submit(() -> {
                Payouts p = new Payouts(w.local, fb, ck);
                p.submit("M", "corp", lines);
                for (int j = 0; j < 80; j++) { p.runOnce(); now.addAndGet(20_000); }
                return null;
            }));
            for (Future<?> f : fs) f.get(60, TimeUnit.SECONDS);
        } finally { ex.shutdownNow(); }
        for (int i = 0; i < 60; i++) { now.addAndGet(17 * MIN); new Payouts(w.local, fb, ck).runOnce(); }
        String e = w.audit("M", lines);
        check(e == null, "8 个实例抢 200 笔，请求和回包各 30% 超时，逐笔核对" + (e == null ? "" : "：" + e));
    }

    /** 8 个实例同时看到同一笔到期的旧单，只许有一个去问银行。 */
    static void oneWinner() throws Exception {
        World w = World.of("win", 1000);
        AtomicInteger asked = new AtomicInteger();
        Bank slow = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception { throw new java.io.IOException("断网"); }
            public Outcome query(String k) throws Exception { asked.incrementAndGet(); Thread.sleep(300); return Outcome.PENDING; }
        };
        Payouts first = new Payouts(w.local, slow, () -> T0);
        first.submit("W", "corp", List.of(new Line("a", 1)));
        first.runOnce();
        CyclicBarrier seen = new CyclicBarrier(8);
        DataSource sync = (DataSource) Proxy.newProxyInstance(CrashTest.class.getClassLoader(), new Class<?>[]{DataSource.class}, new InvocationHandler() {
            final ThreadLocal<Integer> n = ThreadLocal.withInitial(() -> 0);
            public Object invoke(Object p, Method m, Object[] a) throws Throwable {
                n.set(n.get() + 1);
                if (n.get() == 2) seen.await(20, TimeUnit.SECONDS);      // 都读完清单了，再一起去抢
                return m.invoke(w.local, a);
            }
        });
        ExecutorService ex = Executors.newFixedThreadPool(8);
        try {
            List<Future<?>> fs = new ArrayList<>();
            for (int i = 0; i < 8; i++) fs.add(ex.submit(() -> new Payouts(sync, slow, () -> T0 + 2 * MIN).runOnce()));
            for (Future<?> f : fs) f.get(30, TimeUnit.SECONDS);
        } finally { ex.shutdownNow(); }
        check(asked.get() == 1, "8 个实例同时看到同一笔旧单：问了银行 " + asked + " 次");
    }

    /** 实例 A 调银行时卡住，租约过期，B 接手做完，A 才醒来。 */
    static void stalled() throws Exception {
        World w = World.of("stall", 1000);
        FakeBank real = new FakeBank(w.bank, null, "PAID", 0, false);
        Payouts b = new Payouts(w.local, real, () -> T0 + 2 * MIN);
        Bank slow = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception { b.runOnce(); return real.pay(k, p, c); }
            public Outcome query(String k) throws Exception { return real.query(k); }
        };
        Payouts a = new Payouts(w.local, slow, () -> T0);
        a.submit("S", "corp", List.of(new Line("a", 300)));
        a.runOnce();
        check(w.audit("S", List.of(new Line("a", 300))) == null, "A 卡住、B 接手做完、A 醒来又发：只付一次，只记一次");

        World v = World.of("guard", 1000);
        AtomicInteger calls = new AtomicInteger(), ticks = new AtomicInteger();
        Bank count = new Bank() {
            public Outcome pay(String k, String p, long c) { calls.incrementAndGet(); return Outcome.PAID; }
            public Outcome query(String k) { return Outcome.PENDING; }
        };
        new Payouts(v.local, count, () -> T0).submit("G", "corp", List.of(new Line("a", 300)));
        // 前两次读钟是「取清单」和「抢单」，第三次是发出去之前：这时已经过了 2 分钟
        new Payouts(v.local, count, () -> ticks.incrementAndGet() < 3 ? T0 : T0 + 2 * MIN).runOnce();
        check(calls.get() == 0 && v.status("G-0").equals("SENDING"), "发之前发现租约已过：不发，留给下一次");
    }

    static void expired() throws Exception {
        World w = World.of("old", 1000);
        AtomicInteger calls = new AtomicInteger();
        Outcome[] says = {Outcome.NOT_FOUND};
        Bank down = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception { calls.incrementAndGet(); throw new java.io.IOException("断网"); }
            public Outcome query(String k) { return says[0]; }
        };
        AtomicLong now = new AtomicLong(T0);
        Payouts p = new Payouts(w.local, down, now::get);
        p.submit("O", "corp", List.of(new Line("a", 300), new Line("b", 900), new Line("c", 100)));
        p.runOnce();
        check(w.status("O-1").equals("FAILED") && w.frozen() == 400, "余额不足的那笔直接失败，不影响别的");
        check(fails(() -> { p.resolve("O-0", false, "x"); return null; }), "还在自动处理的单子，不许人工定论");
        now.addAndGet(Payouts.KEY_VALID + HOUR);
        int before = calls.get();
        p.runOnce();
        now.addAndGet(2 * HOUR);
        p.runOnce();
        check(w.status("O-0").equals("STUCK") && w.frozen() == 400 && calls.get() == before, "幂等键过期：转人工，钱仍冻着，之后没再向银行发过付款");
        check(fails(() -> { p.resolve("O-0", false, " "); return null; }), "人工定论没填银行凭证：拒绝");
        p.resolve("O-0", false, "作废函 001");
        check(w.available() == 900 && w.frozen() == 100, "人工定为未付：退回可用");
        check(fails(() -> { p.resolve("O-0", true, "y"); return null; }) && w.available() == 900, "已经定过的再定一次：拒绝，余额不变");
        says[0] = Outcome.PAID;
        now.addAndGet(2 * HOUR);
        p.runOnce();
        check(w.status("O-2").equals("PAID") && w.available() == 900 && w.frozen() == 0, "转人工以后银行又查到已付：自动定成已付");
        check(fails(() -> { p.submit("O", "corp", List.of(new Line("a", 301))); return null; }), "同批次号换了内容：拒绝");
        check(fails(() -> { p.submit("Z", "corp", List.of(new Line("a", 1), new Line("b", 0))); return null; }) && w.status("Z-0") == null, "有一行金额为零：整批都不入库");
    }

    /** 付款途中单子被转人工并定成未付，随后银行说已付：必须报警，不能悄悄丢掉。 */
    static void conflict() throws Exception {
        World w = World.of("fight", 1000);
        AtomicLong now = new AtomicLong(T0);
        Bank none = new Bank() {
            public Outcome pay(String k, String p, long c) { return Outcome.PENDING; }
            public Outcome query(String k) { return Outcome.NOT_FOUND; }
        };
        Payouts other = new Payouts(w.local, none, now::get);
        Bank late = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception {
                now.addAndGet(Payouts.KEY_VALID + HOUR);
                other.runOnce();
                other.resolve(k, false, "误判");
                return Outcome.PAID;
            }
            public Outcome query(String k) { return Outcome.NOT_FOUND; }
        };
        List<String> logs = Collections.synchronizedList(new ArrayList<>());
        java.util.logging.Handler h = new java.util.logging.Handler() {
            public void publish(java.util.logging.LogRecord r) { if (r.getThrown() != null) logs.add("" + r.getThrown().getMessage()); }
            public void flush() {} public void close() {}
        };
        LOGGER.addHandler(h);
        Payouts a = new Payouts(w.local, late, now::get);
        a.submit("C", "corp", List.of(new Line("a", 300)));
        a.runOnce();
        LOGGER.removeHandler(h);
        check(logs.stream().anyMatch(s -> s.contains("结论打架")) && w.status("C-0").equals("FAILED") && w.available() == 1000, "定成未付以后银行又说已付：记错误日志，不改账");
    }

    static void starving() throws Exception {
        World w = World.of("hungry", 1_000_000);
        AtomicLong now = new AtomicLong(T0);
        boolean[] up = {false};
        FakeBank real = new FakeBank(w.bank, null, "PAID", 0, false);
        Bank b = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception { if (!up[0]) throw new java.io.IOException("断网"); return real.pay(k, p, c); }
            public Outcome query(String k) throws Exception { return real.query(k); }
        };
        Payouts p = new Payouts(w.local, b, now::get);
        List<Line> big = new ArrayList<>();
        for (int i = 0; i < 1000; i++) big.add(new Line("x", 1));
        p.submit("BIG", "corp", big);
        now.addAndGet(1);
        p.runOnce();                                   // 断网：这一轮发的都没有结论
        up[0] = true;
        now.addAndGet(2 * MIN);
        p.runOnce();
        check(one(w.local, "SELECT COUNT(*) FROM transfer WHERE status='PAID' AND tries>1") == 25 && one(w.local, "SELECT COUNT(*) FROM transfer WHERE status='READY'") > 900, "积压 900 多笔新单时，没做完的旧单照样先处理");
    }

    /** 银行实现抛 Error，定时器不能就此停掉。用真的定时器和数据库时间。 */
    static void timerSurvives() throws Exception {
        World w = World.of("timer", 1000);
        FakeBank real = new FakeBank(w.bank, w.local, "PAID", 0, false);
        AtomicInteger n = new AtomicInteger();
        Bank b = new Bank() {
            public Outcome pay(String k, String p, long c) throws Exception { if (n.incrementAndGet() == 1) throw new NoClassDefFoundError("缺类"); return real.pay(k, p, c); }
            public Outcome query(String k) throws Exception { return real.query(k); }
        };
        new Payouts(w.local, b, () -> PayoutApp.dbMillis(w.local)).submit("T", "corp", TWO);
        ScheduledExecutorService timer = PayoutApp.start(w.local, b);
        try { for (int i = 0; i < 80 && !"PAID".equals(w.status("T-1")); i++) Thread.sleep(100); } finally { timer.shutdownNow(); }
        check("PAID".equals(w.status("T-1")), "银行实现抛 Error：定时器还活着，下一轮把另一笔付了");
    }

    static final java.util.logging.Logger LOGGER = java.util.logging.Logger.getLogger("payout");

    public static void main(String[] a) throws Exception {
        LOGGER.setUseParentHandlers(false);
        if (a.length > 0) { killAt = Integer.parseInt(a[4]); child(a[1], a[2], a[3], Long.parseLong(a[5])); return; }
        try {
            expired(); conflict(); stalled(); oneWinner(); starving(); many(); timerSurvives();
            if (bad > 0) { System.out.println(bad + " 项失败，强杀部分没跑"); System.exit(1); }
            String port = "" + org.h2.tools.Server.createTcpServer("-tcpPort", "0", "-tcpDaemon").start().getPort();
            World.of("count", 1000);
            StringBuilder l = new StringBuilder();
            spawn("count", port, "PAID", 1_000_000, T0, l);
            int n = Integer.parseInt(l.toString().replaceAll("(?s).*EVENTS (\\d+).*", "$1"));   // 一次跑完有多少个可杀的点
            kills("PAID", n, 0, port, true, "银行付成功，" + n + " 个点各杀一次");
            kills("REJECTED", n, 0, port, true, "银行拒付，" + n + " 个点各杀一次");
            kills("PAID", n, 7, port, true, "恢复途中再杀一次");
            kills("BADKEY", n, 0, port, false, "对照组：每次换幂等键（必须查出账不平）");
        } catch (Throwable e) {
            check(false, "测试中断：" + e);
        }
        System.out.println(bad == 0 ? "全部通过" : bad + " 项失败");
        System.exit(bad == 0 ? 0 : 1);
    }
}
