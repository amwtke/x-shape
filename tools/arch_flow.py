#!/usr/bin/env python3
"""arch_flow.py — 给每张实例卡片补全「固定流程」：分单元、给材料、查交回来的结果。

  python3 -I tools/arch_flow.py units spring          还没补的条目分成单元，写 data/flow/units.json
  python3 -I tools/arch_flow.py show spring W07       打印这个单元的材料
  python3 -I tools/arch_flow.py check spring [W07]    查交回来的结果，不给单元就全查，并报告还缺哪些条目

每个变体必须交代哪几个环节，写在 archs/rings.json。只读源码，不执行。
"""
import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
from arch_audit import Fw, ROOT, cite_bad, load  # noqa: E402

SIZE = 18
MAX_STEPS, MAX_LINES = 8, 170


def items(fw):
    return {m['id']: m for m in load(fw.data + '/final.json')['items'] if m['shape'] != 'OUT'}


def key(m):
    return '%s/%s' % (m['shape'], m['variant'])


def cmd_units(fw):
    have = {r['id'] for f in glob.glob(fw.data + '/flow/W*.json') for r in load(f)['results']}
    groups = {}
    for i, m in items(fw).items():
        if i not in have:
            groups.setdefault(key(m), []).append(i)
    out, cur = [], []
    for k in sorted(groups, key=lambda k: (int(k[1:3]), k)):
        ids = groups[k]
        n = max(1, round(len(ids) / SIZE))
        parts = [ids[len(ids) * a // n:len(ids) * (a + 1) // n] for a in range(n)]
        for p in parts:
            if cur and len(cur) + len(p) > SIZE + 3:
                out.append(cur)
                cur = []
            cur = cur + p
    if cur:
        out.append(cur)
    us = [{'id': 'W%02d' % (n + 1), 'ids': u} for n, u in enumerate(out)]
    json.dump(us, open(fw.data + '/flow/units.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    all_ = items(fw)
    for u in us:
        print(u['id'], len(u['ids']), '、'.join(dict.fromkeys(key(all_[i]) for i in u['ids'])))


def left_out(m, cites):
    """归类依据里点到、又没有落进任何一段引用的行号。只是提示，不一定都要贴。"""
    out, cur = [], None
    for a, b in re.findall(r'(?:([A-Z]\w+\.\w+))?:(\d+)', m.get('audit') or ''):
        cur = a or cur
        if cur and not any(c and c[0].endswith('/' + cur) and c[1] <= int(b) <= c[2] for c in cites):
            out.append('%s:%s' % (cur, b))
    return list(dict.fromkeys(out))


def cmd_show(fw, uid):
    u = [u for u in load(fw.data + '/flow/units.json') if u['id'] == uid][0]
    rings, all_ = load(ROOT + '/archs/rings.json'), items(fw)
    print('源码根目录 %s\n' % fw.src)
    last = None
    for i in u['ids']:
        m = all_[i]
        if key(m) != last:
            last = key(m)
            print('######## %s 必须交代的环节：%s\n' % (last, ' | '.join(rings[last])))
        print('=== %s %s（%s）' % (i, m['name'], m['fit']))
        for k, t in (('what', '解决什么'), ('fixed', '流程总述'), ('slot', '你填什么'), ('check', '谁来拦'), ('gap', '差在哪'), ('audit', '归类依据')):
            if m.get(k):
                print('%s：%s' % (t, m[k]))
        for k, c in (m.get('cite') or {}).items():
            if c:
                print('现有引用 %s：%s:%d-%d' % (k, *c))
        print('位置：' + '；'.join('%s:%d %s' % tuple(a) for a in m['anchors'] + m.get('merged_at', [])))
        lo = left_out(m, (m.get('cite') or {}).values())
        if lo:
            print('依据里点到、卡片上没贴出来的：' + '、'.join(lo))
        print()


def one(fw, m, r, rings):
    bad, i = [], r['id']
    need, st = rings[key(m)], r.get('steps') or []
    if not 1 <= len(st) <= MAX_STEPS:
        bad.append('%s 要 1 到 %d 步，现在 %d 步' % (i, MAX_STEPS, len(st)))
    spans, order = [], []
    for n, s in enumerate(st, 1):
        if s.get('ring') not in need:
            bad.append('%s 第 %d 步的环节「%s」不在名单里' % (i, n, s.get('ring')))
        if not order or order[-1] != s.get('ring'):
            order.append(s.get('ring'))
        say = str(s.get('say') or '')
        if not 8 <= len(say) <= 160:
            bad.append('%s 第 %d 步的 say 要 8 到 160 个字，现在 %d' % (i, n, len(say)))
        b = cite_bad(fw, s.get('cite'))
        if b:
            bad.append('%s 第 %d 步：%s' % (i, n, b))
            continue
        p, a, z = s['cite']
        if any(q == p and a <= y and x <= z for q, x, y in spans):
            bad.append('%s 第 %d 步的代码和前面某一步重叠' % (i, n))
        spans.append((p, a, z))
    if len(order) != len(set(order)):
        bad.append('%s 同一个环节的几步要挨在一起' % i)
    if sum(z - a + 1 for _, a, z in spans) > MAX_LINES:
        bad.append('%s 代码合计超过 %d 行，挑要紧的' % (i, MAX_LINES))
    miss = {x.get('ring'): x.get('why') for x in r.get('missing') or []}
    for g in need:
        if (g in order) == (g in miss):
            bad.append('%s 环节「%s」%s' % (i, g, '既有步骤又写了没有' if g in miss else '没有交代：要么给一步，要么写进 missing'))
    bad += ['%s missing 里的「%s」不在名单里' % (i, g) for g in miss if g not in need]
    bad += ['%s missing「%s」没写原因' % (i, g) for g, w in miss.items() if len(str(w or '')) < 6]
    for k in ('slot', 'check'):
        if r.get(k):
            b = cite_bad(fw, r[k])
            if b:
                bad.append('%s %s：%s' % (i, k, b))
    return bad


def cmd_check(fw, only=None):
    rings, all_ = load(ROOT + '/archs/rings.json'), items(fw)
    f = fw.data + '/flow/units.json'
    us = {u['id']: u['ids'] for u in load(f)} if os.path.isfile(f) else {}
    seen, total, done = {}, 0, 0
    for f in sorted(glob.glob(fw.data + '/flow/W*.json')):
        uid = os.path.basename(f)[:-5]
        if only and uid != only:
            continue
        try:
            rs = load(f)['results']
        except (ValueError, KeyError) as e:
            print('%s: 不是合法结果：%s' % (uid, e))
            total += 1
            continue
        done += 1
        bad = []
        for r in rs:
            if r['id'] in seen:
                bad.append('%s 重复（%s 里也有）' % (r['id'], seen[r['id']]))
            seen[r['id']] = uid
            bad += one(fw, all_[r['id']], r, rings) if r['id'] in all_ else ['%s 不在留下的条目里' % r['id']]
        if uid in us:
            got = {r['id'] for r in rs}
            bad += ['缺 %s' % i for i in us[uid] if i not in got] + ['多出 %s' % i for i in got if i not in us[uid]]
        for b in bad:
            print('%s: %s' % (uid, b))
        total += len(bad)
    if only and not done:
        print('%s 还没交' % only)
        total += 1
    print('查了 %d 个单元、%d 条，%d 处问题%s' % (done, len(seen), total, '' if only else '；还没补的 %d 条' % len(set(all_) - set(seen))))
    return total


def main(argv):
    if len(argv) < 2 or argv[0] not in ('units', 'show', 'check'):
        raise SystemExit(__doc__)
    fw = Fw(argv[1])
    if argv[0] == 'units':
        cmd_units(fw)
    elif argv[0] == 'show':
        cmd_show(fw, argv[2])
    else:
        raise SystemExit(1 if cmd_check(fw, argv[2] if len(argv) > 2 else None) else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
