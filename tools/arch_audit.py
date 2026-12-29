#!/usr/bin/env python3
"""arch_audit.py — 第二遍复核：分单元、给材料、查交回来的结果。

  python3 -I tools/arch_audit.py units spring            生成 data/audit/units.json
  python3 -I tools/arch_audit.py show spring V07          打印这个单元的材料
  python3 -I tools/arch_audit.py cand spring X07 '正则'    全框架搜正文，列出账本没归到这个构形的命中
  python3 -I tools/arch_audit.py impl spring              有两个以上实现、账本却没归到机制的接口和抽象类
  python3 -I tools/arch_audit.py who spring RetryTemplate  哪些条目提到这个名字，账本怎么记这个文件
  python3 -I tools/arch_audit.py list spring X07 [S12 NEW]  复核后留下的条目（写选型行、例子页时用）
  python3 -I tools/arch_audit.py check spring [V07]       查交回来的结果，不给单元就全查

单元三种：V 逐条回源码核对归类（查错配）；M 按构形在全框架找漏掉的（查遗漏）；
D 重读第一遍没读全文的文件（查遗漏）。只读源码，不执行。
"""
import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
from arch_view import strip  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHUNK = 24
SEEDS = {
    'X01': r'interface \w+(Resolver|Strategy|Selector|Provider|Policy|Converter|Handler)\b|supports\(|canHandle|getIfAvailable|ServiceLoader',
    'X02': r'SpringFactoriesLoader|ServiceLoader|ImportSelector|registerBeanDefinition|getPhase\(|@DependsOn|SmartInitializingSingleton|scan\(',
    'X03': r'static final (Map|Set|List)<[^=]*= (Map|Set|List)\.of|static \{|EnumMap|enum \w+ \{|switch \(',
    'X04': r'canRead|canWrite|canConvert|negotiat|isCompatibleWith|getSupported\w+\(|fallback|Version\b',
    'X05': r'finally \{|rollback|undo|cleanup|registerDestruction|releas|doFinally|afterCompletion|triggerAfter',
    'X06': r'validate\w*\(|prepare\w*\(|commit|snapshot|swap|CopyOnWrite|unmodifiable\w+\(|refresh\w*\(',
    'X07': r'[Rr]etr[yi]|[Bb]ack[Oo]ff|attempt|compareAndSet|[Rr]ecover|[Rr]econnect|fallback',
    'X08': r'enum \w*(State|Status|Phase)\b|compareAndSet\(\w*[Ss]tate|switch \((this\.)?\w*[Ss]tate|transition',
    'X09': r'Flux\.|\.buffer\(|\.window\(|concatMap|flatMap\(|Processor<|Subscriber<|chunk|batch',
    'X10': r'isRunning|isActive|isClosed|shutdown|awaitTermination|paus|drain|activeCount|inFlight|AtomicBoolean',
    'X11': r'Future|Callback|DeferredResult|afterCommit|TransactionSynchronization|pending|wakeup|flush\w*\(|schedule\w*\(',
    'X12': r'Listener|Interceptor|Filter\b|Advice|Decorator|Wrapper|Customizer|PostProcessor|publishEvent|preHandle',
    'X13': r'Semaphore|[Ll]imit|maxSize|[Cc]apacity|BlockingQueue|[Tt]hrottl|[Cc]oncurrency|overflow|[Bb]ackpressure|request\(',
    'X14': r'ThreadLocal|Assert\.state|isSynchronizationActive|@Transactional|MANDATORY|checkThread|Holder\b|ContextSnapshot',
    'X15': r'[Rr]ecover|resume|[Rr]estart|persist|checkpoint|[Rr]econcil|desired|[Jj]ournal|[Ss]tore\b',
    'X16': r'[Tt]imeout|[Dd]eadline|[Hh]eartbeat|expir|[Ii]dle|lastAccess|[Ww]atchdog|ping|[Ll]ease',
    'X17': r'[Cc]ache|computeIfAbsent|evict|invalidat|clear\w*\(|SoftReference|lastModified|[Ss]tale',
}
MGROUPS = [['X01'], ['X02'], ['X03'], ['X04'], ['X05'], ['X06', 'X15'], ['X07'], ['X08'], ['X09'], ['X10'],
           ['X11'], ['X12'], ['X13'], ['X14'], ['X16'], ['X17']]


def load(p):
    return json.load(open(p, encoding='utf-8'))


class Fw:
    def __init__(self, fw):
        self.dir = os.path.join(ROOT, 'archs', fw)
        self.data = os.path.join(self.dir, 'data')
        self.meta = load(self.data + '/zones.json')
        self.src = os.path.normpath(os.path.join(ROOT, self.meta['source']['dir']))
        base = self.data + '/audit/base.json'   # 第二遍复核开始前的结论；复核结果是对着它写的
        self.final = load(base if os.path.isfile(base) else self.data + '/final.json')
        self.items = {m['id']: m for m in self.final['items']}
        self.to = dict(self.final['merged'])
        self.orig = {m['id']: m for f in sorted(glob.glob(self.data + '/zones/*.json')) for m in load(f)}
        cat = load(ROOT + '/shapes/catalog.json')
        self.variants = {}
        for x in cat['shapes']:
            self.variants[x['id']] = [v['id'] for v in x['variants']]
        self._text = {}

    def resolve(self, i):
        seen = set()
        while i in self.to and i not in seen:
            seen.add(i)
            i = self.to[i]
        return self.items.get(i)

    def ledger(self):
        rows = []
        for f in sorted(glob.glob(self.data + '/zones/*.tsv')):
            for r in open(f, encoding='utf-8').read().splitlines():
                p, to, how = r.split('\t')
                rows.append((os.path.basename(f)[:-4], p, to, how))
        return rows

    def lines(self, p):
        if p not in self._text:
            f = os.path.join(self.src, p)
            self._text[p] = open(f, encoding='utf-8', errors='replace').read().split('\n') if os.path.isfile(f) else None
        return self._text[p]

    def units(self):
        return load(self.data + '/audit/units.json')


def cmd_units(fw):
    units, chunks = [], []
    order = sorted(fw.final['items'], key=lambda m: (m['shape'] == 'OUT', m['shape'], m['variant'], m['id']))
    for s in dict.fromkeys(m['shape'] for m in order):
        ids = [m['id'] for m in order if m['shape'] == s]
        parts = -(-len(ids) // CHUNK)
        size = -(-len(ids) // parts)
        chunks += [ids[k:k + size] for k in range(0, len(ids), size)]
    packed = []
    for c in chunks:
        if packed and len(packed[-1]) + len(c) <= CHUNK and fw.items[c[0]]['shape'] != 'OUT':
            packed[-1] = packed[-1] + c
        else:
            packed.append(c)
    for n, ids in enumerate(packed, 1):
        vs = sorted({'%s/%s' % (fw.items[i]['shape'], fw.items[i]['variant']) if fw.items[i]['variant'] else 'OUT' for i in ids})
        units.append({'id': 'V%02d' % n, 'kind': 'verify', 'shape': ' '.join(vs), 'variant': '', 'ids': ids})
    units.append({'id': 'V%02d' % (len(packed) + 1), 'kind': 'verify', 'shape': 'DROPPED', 'variant': '', 'ids': list(fw.final['dropped'])})
    for k, g in enumerate(MGROUPS, 1):
        empty = [v for s in g for v in fw.variants[s] if not any(m['shape'] == s and m['variant'] == v for m in fw.final['items'])]
        units.append({'id': 'M%02d' % k, 'kind': 'miss', 'shapes': g, 'empty': empty})
    cur, size, k = [], 0, 0
    for z, p, to, how in fw.ledger():
        if how == 'full':
            continue
        ln = len(fw.lines(p) or [])
        if ln < 60:
            continue
        if cur and (size + ln > 8000 or len(cur) >= 50):
            k += 1
            units.append({'id': 'D%02d' % k, 'kind': 'deep', 'files': cur})
            cur, size = [], 0
        cur.append(p)
        size += ln
    if cur:
        units.append({'id': 'D%02d' % (k + 1), 'kind': 'deep', 'files': cur})
    os.makedirs(fw.data + '/audit', exist_ok=True)
    json.dump(units, open(fw.data + '/audit/units.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=0)
    base = fw.data + '/audit/base.json'
    if not os.path.isfile(base):    # 留一份复核开始前的结论：之后 final.json 会被复核结果改掉，check 要对着这一份比
        json.dump(fw.final, open(base, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print('已存下复核前的结论：data/audit/base.json')
    for kind in ('verify', 'miss', 'deep'):
        us = [u for u in units if u['kind'] == kind]
        print(kind, len(us), ' '.join('%s(%d)' % (u['id'], len(u.get('ids') or u.get('files') or u.get('shapes') or [])) for u in us))


def brief(m):
    return '%s [%s/%s %s] %s' % (m['id'], m['shape'], m['variant'] or '-', m['fit'] or '-', m['name'])


def cmd_show(fw, uid):
    u = next(x for x in fw.units() if x['id'] == uid)
    if u['kind'] == 'verify' and u['shape'] == 'FOLLOWUP':
        print('# %s 补查：%d 条。每条的 question 是要你裁定的事；restore = 采纳 proposed（或你认为更对的归类），drop = 维持现状' % (uid, len(u['ids'])))
        for e in load(fw.data + '/audit/followup.json'):
            if e['id'] in u['ids']:
                print(json.dumps(e, ensure_ascii=False, indent=1))
    elif u['kind'] == 'verify':
        print('# %s 核对归类：%s %s，%d 条' % (uid, u['shape'], u['variant'], len(u['ids'])))
        for i in u['ids']:
            m = fw.items.get(i)
            if m is None:
                m = dict(fw.orig.get(i) or added_item(fw, i))
                m['dropped_why'] = drop_reason(fw, i)
            out = {k: m.get(k) for k in ('id', 'name', 'what', 'fixed', 'slot', 'check', 'shape', 'variant', 'fit', 'gap', 'also', 'anchors')}
            if m.get('dropped_why'):
                out['dropped_why'] = m['dropped_why']
            if m.get('merged'):
                out['merged'] = [{'id': j, 'name': fw.orig.get(j, {}).get('name', ''), 'anchors': fw.orig.get(j, {}).get('anchors', [])[:3]} for j in m['merged']]
            print(json.dumps(out, ensure_ascii=False, indent=1))
    elif u['kind'] == 'miss':
        print('# %s 找遗漏：%s' % (uid, '、'.join(u['shapes'])))
        print('这几个变体第一遍一条实例都没有，要专门找：%s' % ('、'.join(u['empty']) or '（无）'))
        for s in u['shapes']:
            print('\n## %s 已有条目（主归属）' % s)
            for m in fw.final['items']:
                if m['shape'] == s:
                    print('- %s  @%s' % (brief(m), os.path.basename(m['anchors'][0][0])))
            print('\n## %s 别处条目也提到它（also）' % s)
            for m in fw.final['items']:
                if m['shape'] != s and any(a.startswith(s) for a in m.get('also') or []):
                    print('- %s' % brief(m))
            print('\n## %s 起步搜索式（要自己再加、再收窄）\n%s' % (s, SEEDS[s]))
        print('\n## 第一遍判成对不上任何构形的（OUT）')
        for m in fw.final['items']:
            if m['shape'] == 'OUT':
                print('- %s %s  @%s' % (m['id'], m['name'], os.path.basename(m['anchors'][0][0])))
    else:
        led = {p: (to, how) for _, p, to, how in fw.ledger()}
        print('# %s 重读没读全文的文件：%d 个' % (uid, len(u['files'])))
        names = {}
        for p in u['files']:
            to, how = led[p]
            print('%s\t%s\t%s\t%d 行' % (p, to, how, len(fw.lines(p))))
            for i in to.split(','):
                m = fw.resolve(i) if not i.startswith(('none', 'ext')) else None
                if m:
                    names[i] = m
        print('\n## 这些文件账本上归到的条目')
        for i, m in sorted(names.items()):
            print('- %s → %s：%s｜流程：%s｜你填：%s' % (i, brief(m), m['what'], m['fixed'], m['slot']))


def added_item(fw, i):
    """复核时补充、后来又被裁定删掉的条目不在清点结果里，从复核结果里取回原文。"""
    r, _, n = i.partition('+')
    doc = load('%s/review/%s.json' % (fw.data, r))
    return dict(doc['added'][int(n) - 1], id=i, shape=doc['shape'])


def drop_reason(fw, i):
    for f in sorted(glob.glob(fw.data + '/review/R*.json')):
        for v in load(f)['verdicts']:
            if v['id'] == i and v['verdict'] == 'drop':
                return v['why']
    r = load(fw.data + '/rulings.json')
    return json.dumps(r.get('final', {}).get(i, ''), ensure_ascii=False)


def scope(fw):
    return [p for _, p, _, _ in fw.ledger()]


def cmd_cand(fw, shape, pat, show_all=False):
    rx = re.compile(pat)
    led = {p: to for _, p, to, _ in fw.ledger()}
    groups = {'IN': [], 'OTHER': [], 'ext': [], 'none': []}
    for p in scope(fw):
        code = strip('\n'.join(fw.lines(p))).split('\n')
        hits = [(n, l.strip()) for n, l in enumerate(code, 1) if rx.search(l) and not re.match(r'\s*(import|package)\b', l)]
        if not hits:
            continue
        to = led[p]
        ms = [fw.resolve(i) for i in to.split(',') if not i.startswith(('none', 'ext'))]
        ms = [m for m in ms if m]
        if any(m['shape'] == shape or any(a.startswith(shape) for a in m.get('also') or []) for m in ms):
            g, tag = 'IN', ''
        elif ms:
            g, tag = 'OTHER', ' '.join('%s=%s/%s' % (m['id'], m['shape'], m['variant'] or '-') for m in ms)
        else:
            g, tag = ('ext' if 'ext:' in to else 'none'), to
        groups[g].append((p, tag, hits))
    print('命中文件：已归到 %s 的 %d 个；归到别的构形 %d 个；只是别处机制的实现(ext) %d 个；没归到机制(none) %d 个' % (
        shape, len(groups['IN']), len(groups['OTHER']), len(groups['ext']), len(groups['none'])))
    shown = 0
    for g in (('IN',) if show_all else ()) + ('none', 'ext', 'OTHER'):
        for p, tag, hits in groups[g]:
            shown += 1
            if shown > 120:
                print('…… 还有更多，收窄搜索式再来')
                return
            print('\n[%s] %s  (%s)  %d 处' % (g, p, tag, len(hits)))
            for n, l in hits[:3]:
                print('   %d: %s' % (n, l[:150]))


def cmd_impl(fw):
    led = {p: to for _, p, to, _ in fw.ledger()}
    decl, uses = {}, {}
    for p in scope(fw):
        code = strip('\n'.join(fw.lines(p)))
        stem = os.path.basename(p).split('.')[0]
        m = re.search(r'^[^\n]*\b(interface|abstract\s+class)\s+%s\b' % re.escape(stem), code, re.M)
        if m and '@interface' not in m.group():
            decl[stem] = p
        for h in re.finditer(r'\b(?:class|interface|record|enum)\s+\w+[^{;]*?\b(?:implements|extends)\b([^{]*)\{', code):
            for name in re.findall(r'\b[A-Z]\w+', re.sub(r'<[^<>]*>', '', h.group(1))):
                uses.setdefault(name, set()).add(p)
    n = 0
    for stem, p in sorted(decl.items(), key=lambda kv: kv[1]):
        us = uses.get(stem, set()) - {p}
        to = led[p]
        if len(us) >= 2 and all(i.startswith(('none', 'ext')) for i in to.split(',')):
            n += 1
            print('%s\t%s\t%d 个实现\t如 %s' % (p, to, len(us), '、'.join(sorted(os.path.basename(x) for x in us)[:4])))
    print('共 %d 个' % n)


def cmd_who(fw, word):
    for z, p, to, how in fw.ledger():
        if word in os.path.basename(p):
            print('账本 %s\t%s\t%s' % (p, to, how))
    for m in fw.final['items']:
        if word in json.dumps(m, ensure_ascii=False):
            print('条目 %s｜%s' % (brief(m), m['what']))
    for i, j in fw.to.items():
        if word in json.dumps(fw.orig.get(i, {}), ensure_ascii=False):
            print('已并入 %s → %s' % (i, j))


def cmd_list(fw, shape, variants):
    now = load(fw.data + '/final.json')['items']
    ms = [m for m in now if m['shape'] == shape and (not variants or m['variant'] in variants)]
    print('# %s %s：%d 条（复核后的结论，卡片在 x%d/cases/编号.md）' % (shape, ' '.join(variants), len(ms), int(shape[1:])))
    for m in sorted(ms, key=lambda m: (m['variant'], m['fit'] != '贴合', m['id'])):
        print('- %s [%s %s] %s｜%s%s' % (m['id'], m['variant'], m['fit'], m['name'], m['what'], '｜差在：' + m['gap'] if m['gap'] else ''))
    print('\n# 第一遍复核提出的细分建议（供参考，可以改名、合并、拆开）')
    for f in sorted(glob.glob(fw.data + '/review/R*.json')):
        d = load(f)
        if d.get('shape') != shape:
            continue
        for r in d.get('refinements') or []:
            if not variants or r.get('variant') in variants:
                print('- [%s] %s：%s｜证据 %s' % (r.get('variant'), r['name'], r['rule'], ' '.join(r['ids'])))
    print('\n# 主归属在别处、也体现这个构形的')
    for m in now:
        for a in m.get('also') or []:
            if a.startswith(shape) and (not variants or a.split('/')[-1] in variants):
                print('- %s [%s → 也是 %s] %s' % (m['id'], '/'.join(filter(None, (m['shape'], m['variant']))), a, m['name']))


def anchor_ok(fw, a):
    if not (isinstance(a, list) and len(a) == 3):
        return False
    ls = fw.lines(a[0])
    return bool(ls) and isinstance(a[1], int) and 1 <= a[1] <= len(ls) and str(a[2]) in ls[a[1] - 1]


def cite_bad(fw, c):
    if not (isinstance(c, list) and len(c) == 3 and isinstance(c[1], int) and isinstance(c[2], int)):
        return '要写成 [路径, 起始行, 结束行]'
    ls = fw.lines(c[0])
    if not ls:
        return '文件不存在 %s' % c[0]
    if not 1 <= c[1] <= c[2] <= len(ls):
        return '行号超出文件 %s' % c
    if c[2] - c[1] + 1 > 40:
        return '超过 40 行 %s' % c
    body = strip('\n'.join(ls)).split('\n')[c[1] - 1:c[2]]
    if sum(1 for l in body if l.strip() and not re.match(r'\s*(import|package)\b', l)) < 2:
        return '这一段几乎全是注释或空行 %s' % c
    return ''


def shape_bad(fw, s, v, fit):
    if s == 'OUT':
        return '' if not v and not fit else 'OUT 的 variant 和 fit 要留空'
    if s not in fw.variants:
        return '没有这个构形 %s' % s
    if v != 'NEW' and v not in fw.variants[s]:
        return '%s 下没有变体 %s' % (s, v)
    return '' if fit in ('贴合', '部分') else 'fit 只能是 贴合 或 部分'


def entry_bad(fw, e, where):
    bad = []
    for k in ('name', 'what', 'fixed', 'slot', 'check', 'why'):
        if not str(e.get(k) or '').strip():
            bad.append('%s 缺 %s' % (where, k))
    sb = shape_bad(fw, e.get('shape'), e.get('variant'), e.get('fit'))
    if sb:
        bad.append('%s %s' % (where, sb))
    if e.get('shape') != 'OUT' and (e.get('fit') == '部分' or e.get('variant') == 'NEW') and not e.get('gap'):
        bad.append('%s 部分或 NEW 要写 gap' % where)
    an = e.get('anchors') or []
    if len(an) < 2:
        bad.append('%s 至少 2 个 anchors' % where)
    bad += ['%s 位置对不上 %s' % (where, a) for a in an if not anchor_ok(fw, a)]
    bad += cites_bad(fw, e, where)
    return bad


def cites_bad(fw, e, where):
    bad, c = [], e.get('cite') or {}
    if e.get('shape') == 'OUT':
        return bad
    for k in ('fixed', 'slot'):
        if not c.get(k):
            bad.append('%s 缺 cite.%s' % (where, k))
    for k in ('fixed', 'slot', 'check'):
        if c.get(k):
            b = cite_bad(fw, c[k])
            if b:
                bad.append('%s cite.%s %s' % (where, k, b))
    return bad


def check_unit(fw, u):
    f = fw.data + '/audit/%s.json' % u['id']
    if not os.path.isfile(f):
        return None
    try:
        doc = load(f)
    except ValueError as e:
        return ['不是合法 JSON：%s' % e]
    bad = []
    if u['kind'] == 'verify':
        got = {r.get('id'): r for r in doc.get('results', [])}
        bad += ['缺判定 %s' % i for i in u['ids'] if i not in got]
        bad += ['多出来的 %s' % i for i in got if i not in u['ids']]
        for i, r in got.items():
            if i not in u['ids']:
                continue
            o = fw.items.get(i)
            k = r.get('verdict')
            if u['shape'] in ('DROPPED', 'FOLLOWUP'):
                if k not in ('drop', 'restore'):
                    bad.append('%s verdict 只能是 drop 或 restore' % i)
                if len(str(r.get('why') or '')) < 15:
                    bad.append('%s why 太短' % i)
                if k == 'restore' and r.get('shape') != 'OUT' and (r.get('fit') == '部分' or r.get('variant') == 'NEW') and not (r.get('fix') or {}).get('gap'):
                    bad.append('%s 部分或 NEW 要在 fix.gap 写差在哪' % i)
                if k == 'restore':
                    bad += ['%s %s' % (i, shape_bad(fw, r.get('shape'), r.get('variant'), r.get('fit')))] if shape_bad(fw, r.get('shape'), r.get('variant'), r.get('fit')) else []
                    bad += cites_bad(fw, r, i)
                continue
            if k not in ('ok', 'fix', 'move', 'drop'):
                bad.append('%s verdict 只能是 ok/fix/move/drop' % i)
                continue
            if len(str(r.get('why') or '')) < 15:
                bad.append('%s why 太短，要写你在哪几行看到了什么' % i)
            if k == 'drop':
                continue
            sb = shape_bad(fw, r.get('shape'), r.get('variant'), r.get('fit'))
            if sb:
                bad.append('%s %s' % (i, sb))
                continue
            same = (r['shape'], r['variant'], r['fit']) == (o['shape'], o['variant'], o['fit'])
            if k == 'move' and same:
                bad.append('%s 写了 move 但归类没变' % i)
            if k in ('ok', 'fix') and not same:
                bad.append('%s 归类变了要写 move（原 %s/%s %s）' % (i, o['shape'], o['variant'], o['fit']))
            if k == 'ok' and r.get('fix'):
                bad.append('%s 写了 fix 内容，verdict 应是 fix' % i)
            if k == 'fix' and not (isinstance(r.get('fix'), dict) and r['fix'] and set(r['fix']) <= {'name', 'what', 'fixed', 'slot', 'check', 'gap'}):
                bad.append('%s fix 要给出改后的字段（name/what/fixed/slot/check/gap）' % i)
            if r['shape'] != 'OUT' and (r['fit'] == '部分' or r['variant'] == 'NEW') and not (o['gap'] if same else '') and not (r.get('fix') or {}).get('gap'):
                bad.append('%s 部分或 NEW 要在 fix.gap 写差在哪' % i)
            if r['shape'] == 'OUT' and o['shape'] != 'OUT' and not (r.get('fix') or {}).get('gap'):
                bad.append('%s 改成 OUT 要在 fix.gap 写为什么哪个都不是' % i)
            bad += cites_bad(fw, r, i)
            if o.get('merged') and 'merged_ok' not in r:
                bad.append('%s 有并进来的条目，要写 merged_ok' % i)
    elif u['kind'] == 'miss':
        ss = doc.get('searches') or []
        if len(ss) < 8:
            bad.append('搜索式不足 8 个')
        for s in ss:
            if not all(k in s for k in ('re', 'uncovered', 'looked', 'note')):
                bad.append('搜索记录缺字段 %s' % json.dumps(s, ensure_ascii=False)[:60])
        for v in u['empty']:
            if len(str((doc.get('empty') or {}).get(v) or '')) < 40:
                bad.append('空变体 %s 要写结论（搜了什么、最像的是哪处、为什么不算）' % v)
        for n, e in enumerate(doc.get('found') or [], 1):
            bad += entry_bad(fw, e, 'found[%d]' % n)
        for n, e in enumerate(doc.get('near') or [], 1):
            if not (anchor_ok(fw, e.get('at')) and e.get('why_not')):
                bad.append('near[%d] 要有对得上的 at 和 why_not' % n)
    else:
        got = {r.get('path'): r for r in doc.get('files', [])}
        bad += ['缺文件 %s' % p for p in u['files'] if p not in got]
        for p, r in got.items():
            if r.get('finding') not in ('none', 'second', 'wrong'):
                bad.append('%s finding 只能是 none/second/wrong' % p)
            elif r['finding'] != 'none' and len(str(r.get('note') or '')) < 15:
                bad.append('%s 要写 note' % p)
            elif r['finding'] == 'none' and len(str(r.get('note') or '')) < 6:
                bad.append('%s none 也要用一句话写正文里是什么' % p)
        for n, e in enumerate(doc.get('found') or [], 1):
            bad += entry_bad(fw, e, 'found[%d]' % n)
    return bad


def cmd_check(fw, only=None):
    total = done = 0
    for u in fw.units():
        if only and u['id'] != only:
            continue
        bad = check_unit(fw, u)
        if bad is None:
            if only:
                print('%s 还没交' % u['id'])
            continue
        done += 1
        total += len(bad)
        for b in bad[:40]:
            print('%s  %s' % (u['id'], b))
    print('已交 %d 个单元，%d 处问题' % (done, total))
    return total


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    fw = Fw(argv[1])
    if argv[0] == 'units':
        cmd_units(fw)
    elif argv[0] == 'show':
        cmd_show(fw, argv[2])
    elif argv[0] == 'cand':
        cmd_cand(fw, argv[2], argv[3], '--all' in argv)
    elif argv[0] == 'who':
        cmd_who(fw, argv[2])
    elif argv[0] == 'list':
        cmd_list(fw, argv[2], argv[3:])
    elif argv[0] == 'impl':
        cmd_impl(fw)
    elif argv[0] == 'check':
        raise SystemExit(1 if cmd_check(fw, argv[2] if len(argv) > 2 else None) else 0)
    else:
        raise SystemExit(__doc__)


if __name__ == '__main__':
    main(sys.argv[1:])
