#!/usr/bin/env python3
"""测一个已经装好的 skill 会不会被 Claude Code 自动选中。

用法：
    python3 -I -B tools/skill_trigger.py --queries skills/x-shape/evals/trigger-queries.json \
        --skill x-shape --model sonnet --runs 3 --workdir <一个空的临时目录> --out <结果.json>

做法：每条查询在一个空目录里起一次 `claude -p`（无界面模式），只看模型开头的动作：
调用了 Skill 工具并且点的是这个 skill，算「选中」；已经开始直接回答，或者先用了几个别的工具，
或者整轮结束都没点，算「没选中」。判出来就把进程停掉，不等它把活干完。

查询文件是一个 JSON 数组，每项 {"id", "query", "should_trigger"}。
被测的是本机当前装着的那一份 skill（~/.claude/skills/ 或项目里的 .claude/skills/），
所以先装好再测；本脚本不装、不改任何 skill。它要用到 `claude` 命令行并消耗账号额度。
"""
import argparse, json, os, select, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor, as_completed

MAX_OTHER_TOOLS = 3     # 先用了这么多个别的工具还没点 skill，就算没选中
MAX_TEXT = 800          # 已经直接写了这么多字的回答，就算没选中


def run_one(query, skill, model, workdir, timeout):
    cwd = tempfile.mkdtemp(prefix='q-', dir=workdir)
    cmd = ['claude', '-p', query, '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
           '--no-session-persistence', '--strict-mcp-config', '--permission-mode', 'default']
    if model:
        cmd += ['--model', model]
    env = {k: v for k, v in os.environ.items() if k != 'CLAUDECODE'}
    t0 = time.time()
    r = {'triggered': False, 'how': 'timeout', 'tools': [], 'listed': None, 'model': None}
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, cwd=cwd, env=env)
    buf, text_len, pending, acc = b'', 0, None, ''

    def tool_seen(name, inp):
        """看到一次完整的工具调用。返回 True 表示已经能下结论。"""
        s = json.dumps(inp, ensure_ascii=False) if not isinstance(inp, str) else inp
        if name == 'Skill':
            try:
                which = (json.loads(s) if isinstance(inp, str) else inp).get('skill', '')
            except Exception:
                which = s
            if which == skill or which.endswith(':' + skill):
                r.update(triggered=True, how='skill'); return True
            r['tools'].append('Skill:' + str(which)[:40])
        elif ('skills/%s/' % skill) in s:
            r.update(triggered=True, how='read'); return True
        else:
            r['tools'].append(name)
        if len(r['tools']) >= MAX_OTHER_TOOLS:
            r['how'] = 'other-tools'; return True
        return False

    try:
        done = False
        while not done and time.time() - t0 < timeout:
            if p.poll() is not None:
                buf += p.stdout.read() or b''
                done = True
            else:
                ready, _, _ = select.select([p.stdout], [], [], 1.0)
                if not ready:
                    continue
                chunk = os.read(p.stdout.fileno(), 65536)
                if not chunk:
                    done = True
                buf += chunk
            while b'\n' in buf:
                line, buf = buf.split(b'\n', 1)
                try:
                    e = json.loads(line.decode('utf-8', 'replace'))
                except Exception:
                    continue
                t = e.get('type')
                if t == 'system' and e.get('subtype') == 'init':
                    r['listed'] = skill in (e.get('skills') or [])
                    r['model'] = e.get('model')
                elif t == 'stream_event':
                    se = e.get('event', {}); st = se.get('type')
                    if st == 'content_block_start':
                        cb = se.get('content_block', {})
                        if cb.get('type') == 'tool_use':
                            pending, acc = cb.get('name', ''), ''
                    elif st == 'content_block_delta':
                        d = se.get('delta', {})
                        if d.get('type') == 'input_json_delta' and pending is not None:
                            acc += d.get('partial_json', '')
                        elif d.get('type') == 'text_delta':
                            text_len += len(d.get('text', ''))
                            if text_len > MAX_TEXT:
                                r['how'] = 'answered'; done = True; break
                    elif st == 'content_block_stop' and pending is not None:
                        name, pending = pending, None
                        if tool_seen(name, acc or '{}'):
                            done = True; break
                elif t == 'result':
                    r['how'] = 'finished'; done = True; break
        if p.poll() is not None and r['how'] == 'timeout':
            r['how'] = 'finished' if r['listed'] is not None else 'error'
    finally:
        if p.poll() is None:
            p.kill()
        p.wait()
    r['secs'] = round(time.time() - t0, 1)
    return r


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--queries', required=True)
    ap.add_argument('--skill', required=True)
    ap.add_argument('--model', default=None)
    ap.add_argument('--runs', type=int, default=3)
    ap.add_argument('--workers', type=int, default=6)
    ap.add_argument('--timeout', type=int, default=150)
    ap.add_argument('--workdir', default=None, help='放每次运行的空目录；不给就用系统临时目录')
    ap.add_argument('--out', default=None)
    ap.add_argument('--only', default=None, help='只跑这几条，逗号分隔的 id')
    a = ap.parse_args()
    qs = json.load(open(a.queries, encoding='utf-8'))
    if a.only:
        qs = [q for q in qs if q['id'] in a.only.split(',')]
    workdir = a.workdir or tempfile.mkdtemp(prefix='skill-trigger-')
    os.makedirs(workdir, exist_ok=True)
    jobs = [(q, i) for q in qs for i in range(a.runs)]
    res = {q['id']: [] for q in qs}
    with ThreadPoolExecutor(max_workers=a.workers) as ex:
        fut = {ex.submit(run_one, q['query'], a.skill, a.model, workdir, a.timeout): q for q, _ in jobs}
        for n, f in enumerate(as_completed(fut), 1):
            q = fut[f]; res[q['id']].append(f.result())
            print('[%d/%d] %s %s' % (n, len(jobs), q['id'], res[q['id']][-1]['how']), file=sys.stderr, flush=True)
    out = {'skill': a.skill, 'model': a.model, 'runs': a.runs, 'queries': []}
    ok = 0
    for q in qs:
        rs = res[q['id']]
        k = sum(1 for x in rs if x['triggered'])
        good = (k * 2 > len(rs)) == q['should_trigger']
        ok += good
        out['queries'].append({'id': q['id'], 'should_trigger': q['should_trigger'], 'triggered': k, 'runs': len(rs), 'pass': good, 'detail': rs})
    bad = [x for rs in res.values() for x in rs if x['how'] in ('timeout', 'error') or x['listed'] is False]
    pos = [x for x in out['queries'] if x['should_trigger']]; neg = [x for x in out['queries'] if not x['should_trigger']]
    out['summary'] = {'queries': len(qs), 'pass': ok,
                      'should_trigger_runs': sum(x['runs'] for x in pos), 'should_trigger_hit': sum(x['triggered'] for x in pos),
                      'should_not_runs': sum(x['runs'] for x in neg), 'should_not_hit': sum(x['triggered'] for x in neg),
                      'timeouts_or_errors': len(bad), 'model_seen': sorted({x['model'] for rs in res.values() for x in rs if x['model']})}
    if a.out:
        json.dump(out, open(a.out, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    for x in out['queries']:
        print('%s %-30s 该选中=%-5s 选中 %d/%d  %s' % ('ok ' if x['pass'] else 'BAD', x['id'], x['should_trigger'], x['triggered'], x['runs'],
                                                  ','.join(sorted({d['how'] for d in x['detail']}))))
    print(json.dumps(out['summary'], ensure_ascii=False))
    return 0


if __name__ == '__main__':
    sys.exit(main())
