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

退出码：全部和预期一致为 0，否则为 1。
"""
import concurrent.futures, os, pathlib, queue, re, subprocess, sys, time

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
               f"--server-endpoint=localhost:{port}"]
    t = time.time()
    try:
        p = subprocess.run(cmd, cwd=HERE, capture_output=True, text=True, timeout=900)
        text = p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        return "timeout", time.time() - t, ""
    if "[violation]" in text:
        got = "violation"
    elif "[ok]" in text and "No violation" in text:
        got = "ok"
    else:
        got = "error"
    return got, time.time() - t, text


def main(argv):
    sim = "--sim" in argv
    prefixes = [a for a in argv if not a.startswith("--")]
    files = sorted(p for p in HERE.glob("*.qnt")
                   if not prefixes or any(p.name.startswith(x) for x in prefixes))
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
