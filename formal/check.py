#!/usr/bin/env python3
"""把 formal/ 下每个 .qnt 文件里声明的检查都跑一遍，和声明的预期结果比对。

每个 .qnt 文件用注释声明自己的检查，一行一条：

    // @check <模块名> <不变式名> ok          这句话在这个模块里应该一直成立
    // @check <模块名> <不变式名> violation   这句话在这个模块里应该被推翻（用来证明规则不是空话）
    // @check <模块名> <不变式名> violation static
                                              末尾加 static：这句话只看业务填的表、不看运行状态（「启动时就能查」
                                              的那类规则）。它没有状态可穷举，一律用模拟器求值

用法：
    python3 -I formal/check.py                 # 全部文件，穷举（TLC）
    python3 -I formal/check.py X05             # 只查文件名以 X05 开头的
    python3 -I formal/check.py --sim X08       # 随机模拟，快，但「成立」只是没抽到反例
    QUINT=/path/to/quint python3 -I formal/check.py
    JOBS=1 PORT=9100 python3 -I formal/check.py   # 并行数（默认 4）和检查器服务的起始端口（默认 8822）
    TIMEOUT=600 python3 -I formal/check.py        # 单条检查的时限，秒（默认 180）。超时的会被杀掉并报「超时」
    python3 -I formal/check.py --audit         # 不跑检查器，只看声明：哪条规则没有配「被推翻」的实例

--audit 还查「落地选择是不是摆设」：声明了一个 const，却没有任何动作或规则用到它。

--audit 查的是「规则是不是空话」：写进 allRules 的每条规则，都应该至少有一行 @check 声明它在
某个坏实例里被推翻。一条规则如果在所有实例里都成立，就没有证据说明它真的在管事。

退出码：全部和预期一致为 0，否则为 1。
"""
import concurrent.futures, os, pathlib, queue, re, shutil, signal, subprocess, sys, tempfile, time

HERE = pathlib.Path(__file__).resolve().parent
QUINT = os.environ.get("QUINT", "quint")
CHECK = re.compile(r"^\s*//\s*@check\s+(\w+)\s+(\w+)\s+(ok|violation)(\s+static)?\s*$")


def declared(path):
    out = []
    for line in path.read_text(encoding="utf-8").splitlines():
        m = CHECK.match(line)
        if m:
            out.append((m.group(1), m.group(2), m.group(3), bool(m.group(4))))
    return out


PORTS = queue.Queue()
LIVE = set()   # 正在跑的检查各自的进程组


def kill_group(pgid):
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def on_signal(signum, _frame):
    for pgid in list(LIVE):
        kill_group(pgid)
    for d in pathlib.Path(tempfile.gettempdir()).glob("xshape-check-*"):
        shutil.rmtree(d, ignore_errors=True)
    sys.exit(130)


RULESET = re.compile(r"val\s+allRules\s*=\s*and\s*\{([^}]*)\}", re.S)


def inert_consts(text):
    """声明了却不起作用的 const：除了声明和「取值是否合法」的判断，哪儿都没用到。"""
    code = "\n".join(line.split("//")[0] for line in text.splitlines())
    parts = re.split(r"\nmodule (\w+) \{", "\n" + code)
    out = []
    for name, body in zip(parts[1::2], parts[2::2]):
        for c in re.findall(r"^\s*const (\w+)\s*:", body, re.M):
            uses = [l for l in body.splitlines()
                    if re.search(r"\b" + c + r"\b", l) and not re.match(r"\s*const ", l)
                    and not re.search(r"Set\([^)]*\)\.contains\(" + c + r"\)", l)]
            if not uses:
                out.append(f"{name}.{c}")
    return out


def audit(files):
    """每个文件里，写进 allRules 的规则和 wellFormed，有没有至少一行 violation 声明。"""
    bad = 0
    for p in files:
        text = p.read_text(encoding="utf-8")
        rules = set()
        for block in RULESET.findall(text):
            rules.update(x.strip() for x in block.replace("\n", " ").split(",") if x.strip())
        if re.search(r"\bval\s+wellFormed\b", text):
            rules.add("wellFormed")
        checks = declared(p)
        refuted = {i for (_m, i, e, _s) in checks if e == "violation"}
        upheld = {i for (_m, i, e, _s) in checks if e == "ok"}
        never_refuted = sorted(r for r in rules if r not in refuted)
        never_upheld = sorted(r for r in rules if r not in upheld and "allRules" not in upheld)
        inert = inert_consts(text)
        print(f"{p.name}: {len(rules)} 条规则，{len(checks)} 条检查")
        for c in inert:
            print(f"  ✗ {c}：声明了这个选择，但它不影响任何动作或规则")
        bad += len(inert)
        for r in never_refuted:
            print(f"  ✗ {r}：没有任何实例让它被推翻")
        for r in never_upheld:
            print(f"  ✗ {r}：没有任何实例让它成立")
        bad += len(never_refuted) + len(never_upheld)
    print(f"\n{bad} 处问题")
    return 1 if bad else 0


def run_one(path, module, inv, sim):
    # 穷举检查要起一个本地服务，每个并行的检查用自己的端口，免得互相撞
    port = PORTS.get()
    try:
        return run_with_port(path, module, inv, sim, port)
    finally:
        PORTS.put(port)


def run_with_port(path, module, inv, sim, port):
    if sim:
        cmd = [QUINT, "run", path.name, f"--main={module}", f"--invariant={inv}",
               "--max-samples=20000", "--max-steps=40", "--verbosity=1"]
    else:
        cmd = [QUINT, "verify", path.name, f"--main={module}", f"--invariant={inv}", "--backend=tlc",
               f"--server-endpoint=localhost:{port}",
               "--tlc-config=tlc.json"]   # 限制检查器只用 2 个线程；不加的话每条检查会占满所有 CPU 核
    t = time.time()
    # 单条检查超过时限就连同它起的 Java 进程一起杀掉。超时通常说明模型的规模写大了。
    limit = int(os.environ.get("TIMEOUT", "180"))
    # 穷举检查器把状态写在临时目录里，一条跑不完的检查能写出几十 G，被杀掉后不会自己清。
    # 所以每条检查用自己的临时目录，跑完就删。想换地方放（比如外接盘）就设环境变量 TMPDIR。
    tmp = tempfile.mkdtemp(prefix="xshape-check-")
    proc = subprocess.Popen(cmd, cwd=HERE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, start_new_session=True, env={**os.environ, "TMPDIR": tmp})
    # 看门狗：本脚本自己被杀掉时（比如外面的命令超时），上面起的 Java 进程不会跟着死，
    # 会变成一直占着 CPU 的孤儿。所以另起一个小进程，到点无条件把那一组进程杀掉。
    dog = subprocess.Popen(["sh", "-c", f"sleep {limit + 10}; kill -9 -{proc.pid} 2>/dev/null; rm -rf '{tmp}'"],
                           start_new_session=True, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    LIVE.add(proc.pid)
    try:
        text, _ = proc.communicate(timeout=limit)
    except subprocess.TimeoutExpired:
        kill_group(proc.pid)
        proc.wait()
        return "timeout", time.time() - t, ""
    finally:
        kill_group(proc.pid)      # 检查器起的后台服务也在这一组里，一并收掉
        LIVE.discard(proc.pid)
        kill_group(dog.pid)       # 连同它里面的 sleep 一起杀，不留下睡着的进程
        dog.wait()
        shutil.rmtree(tmp, ignore_errors=True)
    if "[violation]" in text:
        got = "violation"
    elif "[ok]" in text and "No violation" in text:
        got = "ok"
    else:
        got = "error"
    return got, time.time() - t, text


def main(argv):
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    sim = "--sim" in argv
    prefixes = [a for a in argv if not a.startswith("--")]
    files = sorted(p for p in HERE.glob("*.qnt")
                   if not prefixes or any(p.name.startswith(x) for x in prefixes))
    if "--audit" in argv:
        return audit(files)
    jobs = [(p, m, i, e, st) for p in files for (m, i, e, st) in declared(p)]
    if not jobs:
        print("没有找到任何 @check 声明")
        return 1
    bad = 0
    workers = int(os.environ.get("JOBS", "4"))
    base = int(os.environ.get("PORT", "8822"))
    for k in range(workers):
        PORTS.put(base + k)
    with concurrent.futures.ThreadPoolExecutor(workers) as ex:
        futs = [ex.submit(run_one, p, m, i, sim or st) for (p, m, i, e, st) in jobs]
        last = None
        for (p, m, i, e, st), f in zip(jobs, futs):
            got, secs, text = f.result()
            if p != last:
                print(f"\n{p.name}")
                last = p
            mark = "  " if got == e else "✗ "
            word = {"ok": "成立", "violation": "被推翻", "error": "出错", "timeout": "超时"}
            print(f"  {mark}{m:<34}{i:<30}预期 {word[e]:<4} 实际 {word[got]:<4}{secs:5.1f}s")
            if got != e:
                bad += 1
                if got == "error":
                    print("     " + "\n     ".join(text.strip().splitlines()[-6:]))
    mode = "随机模拟" if sim else "穷举"
    print(f"\n{len(jobs)} 条检查（{mode}），{len(jobs) - bad} 条和预期一致，{bad} 条不一致")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
