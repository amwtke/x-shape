#!/usr/bin/env python3
"""draw_figures.py — 把 shapes/figures/src/Snn.json 画成手绘风格的点线图（SVG）。

每个变体一张图，图里没有文字：墨色的点和线画在米色卡片上，底色按形所在的大类区分，
橙色只标一处，即这个变体要讲的那个点。哪个变体属于哪个形、分在哪一类，读 shapes/catalog.json。图怎么读，写在规格文件的 read 字段里，
由本脚本汇总进 shapes/figures/README.md。

用法（在仓库根目录）:
  python3 -I tools/draw_figures.py              画全部，并重写 shapes/figures/README.md、
                                                shapes/figures/index.html 和首页 README.md 里
                                                gallery 标记之间的缩略图表
  python3 -I tools/draw_figures.py S08 S27      只画这几张（不动 README）
  python3 -I tools/draw_figures.py --sheet OUT.html [S08 ...]
                                                另外生成一页并排预览，供人工检查
  python3 -I tools/draw_figures.py --embed      把图和读图说明插进各张规格卡的卡头之后
                                                （已插过的会被替换，不会重复）

规格文件 shapes/figures/src/Snn.json:
  {"id": "S07", "title": "中立中间表示",
   "read": "一两句话：图里每种元素代表什么。",
   "items": [ ... ]}

编号 Snn 是从内核提炼的变体，图的文件名跟规格卡同名，点进去是规格卡。编号 Pnn 是作者已有的
三个形状，规格里要多写 "slug"（文件名用）和 "link"（仓库地址）；点进去是
shapes/examples/ 下同名的源码走读页，没有走读页时才用 "link"。

坐标系：画布 400 x 300，原点在左上角。元素尽量落在 x 20..380、y 20..280 之内。
顶层可选 "zoom": 1.15 和 "shift": [dx, dy]：整张图绕画布中心放大、再平移，用来把
构图撑满并居中，不必逐个改坐标。

items 里的元素（"t" 是类型；color 可取 "ink"（默认）、"accent"、"card"）:
  node   {"t":"node","id":"a","at":[x,y],"r":15,"fill":"ink"}
         fill 取 "ink"、"accent" 是实心点；取 "none" 是空心环（可加 "sw" 线宽、
         "style":"dash"、"color"）。id 可省，给了就能被线引用。
  line   {"t":"line","pts":["a",[x,y],"b"],"w":10}
         pts 里可以写节点 id 或坐标。可选:
           "curve": true     用平滑曲线穿过各点（默认是折线，拐角自动倒圆）
           "style": "dash"   虚线
           "arrow": "end" | "start" | "both"
           "color", "taper": false（默认两端粗中间细）
           "trim": [起点处缩短, 终点处缩短]
         端点引用空心环时自动停在环的边上；带箭头的一端自动停在节点外面一点。
  frame  {"t":"frame","box":[x,y,w,h],"r":18,"w":6}    空心圆角框，可加 "style":"dash"
  bar    {"t":"bar","at":[x,y],"len":44,"angle":90,"w":9}   一小段粗线，表示闸门或界线
  cross  {"t":"cross","at":[x,y],"size":9,"w":6}          叉号
绘制顺序：frame、line、node、bar、cross；同类按文件里的先后。
"""
import glob
import hashlib
import html
import json
import math
import os
import random
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHAPES = os.path.join(ROOT, 'shapes')
FIG = os.path.join(SHAPES, 'figures')
SRC = os.path.join(FIG, 'src')

W, H = 800, 600
CARD = (84, 64, 632, 472)
SCALE = 1.45
OX, OY = W / 2 - 200 * SCALE, H / 2 - 150 * SCALE
COLORS = {'ink': '#141413', 'accent': '#D97757', 'card': '#FAF9F5'}
GROUP_COLORS = {'结构': '#D97757', '流程': '#E3B56A', '时序': '#BCD1CA', '横切': '#A9C3DB'}
ID_RE = r'[SP]\d\d'
GALLERY_BEGIN, GALLERY_END = '<!-- gallery:begin -->', '<!-- gallery:end -->'
LEGEND = ('实心点是已经存在的东西，空心环是等着被填的位置，虚线是被跳过或撤回的部分，'
          '短粗线是闸门或界线，外框是作用域，橙色是这个形状要讲的那一处。')
MARK_BEGIN, MARK_END = '<!-- figure:begin -->', '<!-- figure:end -->'


def load_groups():
    """读 shapes/catalog.json：每个形一组，返回 [{id, title, sub, page, color, ids}]。"""
    with open(os.path.join(SHAPES, 'catalog.json'), encoding='utf-8') as f:
        d = json.load(f)
    return [{'id': e['id'], 'title': '%s %s' % (e['id'], e['name']), 'sub': e['sub'],
             'page': '%s-%s.md' % (e['id'], e['slug']), 'color': GROUP_COLORS[e['group']],
             'ids': [v['id'] for v in e['variants']]} for e in d['shapes']]


GROUPS = load_groups()


def family_of(sid):
    for g in GROUPS:
        if sid in g['ids']:
            return g
    raise SystemExit('%s is not listed in shapes/catalog.json' % sid)


def family_ids(fam, specs):
    return [x for x in fam['ids'] if x in specs]


# ---------- geometry ----------

def sub(a, b): return (a[0] - b[0], a[1] - b[1])
def add(a, b): return (a[0] + b[0], a[1] + b[1])
def mul(a, k): return (a[0] * k, a[1] * k)
def dist(a, b): return math.hypot(a[0] - b[0], a[1] - b[1])


def unit(v):
    l = math.hypot(v[0], v[1])
    return (v[0] / l, v[1] / l) if l > 1e-9 else (0.0, 0.0)


def round_corners(pts, rad=10.0):
    if len(pts) < 3:
        return list(pts)
    out = [pts[0]]
    for i in range(1, len(pts) - 1):
        a, b, c = pts[i - 1], pts[i], pts[i + 1]
        d = min(rad, dist(a, b) / 2, dist(b, c) / 2)
        p1, p2 = add(b, mul(unit(sub(a, b)), d)), add(b, mul(unit(sub(c, b)), d))
        for k in range(9):
            t = k / 8
            u = 1 - t
            out.append((u * u * p1[0] + 2 * u * t * b[0] + t * t * p2[0],
                        u * u * p1[1] + 2 * u * t * b[1] + t * t * p2[1]))
    out.append(pts[-1])
    return out


def spline(pts, n=24, closed=False):
    """Catmull-Rom through pts."""
    m = len(pts)
    if m < 3 and not closed:
        return list(pts)
    out = []
    segs = m if closed else m - 1
    for i in range(segs):
        if closed:
            p0, p1, p2, p3 = pts[(i - 1) % m], pts[i], pts[(i + 1) % m], pts[(i + 2) % m]
        else:
            p0, p1, p2, p3 = pts[max(i - 1, 0)], pts[i], pts[i + 1], pts[min(i + 2, m - 1)]
        for k in range(n):
            t = k / n
            t2, t3 = t * t, t * t * t
            out.append(tuple(
                0.5 * (2 * p1[j] + (-p0[j] + p2[j]) * t
                       + (2 * p0[j] - 5 * p1[j] + 4 * p2[j] - p3[j]) * t2
                       + (-p0[j] + 3 * p1[j] - 3 * p2[j] + p3[j]) * t3)
                for j in (0, 1)))
    if not closed:
        out.append(pts[-1])
    return out


def resample(pts, step=2.5):
    cum = [0.0]
    for i in range(1, len(pts)):
        cum.append(cum[-1] + dist(pts[i - 1], pts[i]))
    total = cum[-1]
    if total < 1e-6:
        return [pts[0], pts[-1]], 0.0
    n = max(2, int(round(total / step)))
    out, j = [], 0
    for k in range(n + 1):
        s = total * k / n
        while j < len(cum) - 2 and cum[j + 1] < s:
            j += 1
        seg = cum[j + 1] - cum[j]
        t = (s - cum[j]) / seg if seg > 1e-9 else 0.0
        out.append((pts[j][0] + (pts[j + 1][0] - pts[j][0]) * t,
                    pts[j][1] + (pts[j + 1][1] - pts[j][1]) * t))
    return out, total


def tangents(q):
    n = len(q)
    return [unit(sub(q[min(i + 1, n - 1)], q[max(i - 1, 0)])) for i in range(n)]


def wobble(q, total, rng, amp):
    if total < 12 or amp <= 0:
        return q
    amp = min(amp, total / 45.0)
    l1, l2 = rng.uniform(110, 170), rng.uniform(45, 70)
    f1, f2 = rng.uniform(0, 6.283), rng.uniform(0, 6.283)
    tg = tangents(q)
    out = []
    for i, p in enumerate(q):
        s = total * i / (len(q) - 1)
        env = max(0.0, math.sin(math.pi * s / total)) ** 0.6
        off = amp * env * (math.sin(6.283 * s / l1 + f1) + 0.25 * math.sin(6.283 * s / l2 + f2)) / 1.25
        nx, ny = -tg[i][1], tg[i][0]
        out.append((p[0] + nx * off, p[1] + ny * off))
    return out


def ribbon(q, half):
    """Closed outline of a stroke along q with half-width half(i) and round caps."""
    tg = tangents(q)
    n = len(q)
    left, right = [], []
    for i in range(n):
        h = half(i / (n - 1) if n > 1 else 0.0)
        nx, ny = -tg[i][1], tg[i][0]
        left.append((q[i][0] + nx * h, q[i][1] + ny * h))
        right.append((q[i][0] - nx * h, q[i][1] - ny * h))
    pts = list(left)
    h, t = half(1.0), tg[-1]
    nrm = (-t[1], t[0])
    for k in range(1, 8):
        a = math.pi * k / 8
        pts.append((q[-1][0] + h * (math.cos(a) * nrm[0] + math.sin(a) * t[0]),
                    q[-1][1] + h * (math.cos(a) * nrm[1] + math.sin(a) * t[1])))
    pts.extend(reversed(right))
    h, t = half(0.0), tg[0]
    nrm = (-t[1], t[0])
    for k in range(1, 8):
        a = math.pi * k / 8
        pts.append((q[0][0] - h * (math.cos(a) * nrm[0] + math.sin(a) * t[0]),
                    q[0][1] - h * (math.cos(a) * nrm[1] + math.sin(a) * t[1])))
    return pts


def poly_d(pts):
    return 'M' + ' L'.join('%.1f,%.1f' % p for p in pts) + ' Z'


def smooth_closed_d(pts):
    m = len(pts)
    d = 'M%.1f,%.1f' % pts[0]
    for i in range(m):
        p0, p1, p2, p3 = pts[(i - 1) % m], pts[i], pts[(i + 1) % m], pts[(i + 2) % m]
        c1 = (p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6)
        c2 = (p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6)
        d += ' C%.1f,%.1f %.1f,%.1f %.1f,%.1f' % (c1 + c2 + p2)
    return d + ' Z'


def blob_pts(c, r, rng, rough=0.06):
    k = 10 if r > 9 else 8
    a0 = rng.uniform(0, 6.283)
    sx, rot = 1 + rng.uniform(-0.05, 0.05), rng.uniform(0, 3.1416)
    out = []
    for i in range(k):
        a = a0 + 6.283 * i / k
        rr = r * (1 + rng.uniform(-rough, rough))
        x, y = rr * math.cos(a), rr * math.sin(a)
        xr = (x * math.cos(rot) + y * math.sin(rot)) * sx
        yr = (-x * math.sin(rot) + y * math.cos(rot)) / sx
        out.append((c[0] + xr * math.cos(rot) - yr * math.sin(rot),
                    c[1] + xr * math.sin(rot) + yr * math.cos(rot)))
    return out


def rrect_pts(x, y, w, h, r, step=4.0):
    r = max(0.0, min(r, w / 2, h / 2))
    pts = []

    def arc(cx, cy, a0):
        for k in range(7):
            a = a0 + (math.pi / 2) * k / 6
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    arc(x + w - r, y + r, -math.pi / 2)
    arc(x + w - r, y + h - r, 0)
    arc(x + r, y + h - r, math.pi / 2)
    arc(x + r, y + r, math.pi)
    pts.append(pts[0])
    q, total = resample(pts, step)
    return q[:-1], total


def wobble_closed(q, total, rng, amp, lam=(60, 110)):
    k1 = max(2, int(round(total / rng.uniform(*lam))))
    k2 = k1 * 2 + 1
    f1, f2 = rng.uniform(0, 6.283), rng.uniform(0, 6.283)
    n = len(q)
    out = []
    for i, p in enumerate(q):
        t = unit(sub(q[(i + 1) % n], q[(i - 1) % n]))
        off = amp * (math.sin(6.283 * k1 * i / n + f1) + 0.5 * math.sin(6.283 * k2 * i / n + f2)) / 1.5
        out.append((p[0] - t[1] * off, p[1] + t[0] * off))
    return out


# ---------- drawing ----------

class Fig:
    def __init__(self, spec):
        self.spec = spec
        self.sid = spec['id']
        self.nodes = {}
        for it in spec['items']:
            if it['t'] == 'node' and 'id' in it:
                if it['id'] in self.nodes:
                    raise SystemExit('%s: duplicate node id %s' % (self.sid, it['id']))
                self.nodes[it['id']] = it
        self.count = 0

    def rng(self):
        self.count += 1
        seed = hashlib.sha1(('%s/%d' % (self.sid, self.count)).encode()).hexdigest()
        return random.Random(int(seed[:12], 16))

    def color(self, it, key='color', default='ink'):
        c = it.get(key, default)
        if c not in COLORS:
            raise SystemExit('%s: unknown color %r' % (self.sid, c))
        return COLORS[c]

    def capsule(self, a, b, w, rng=None, wob=0.0):
        q, total = resample([a, b], 2.5)
        if rng is not None and wob:
            q = wobble(q, total, rng, wob)
        return poly_d(ribbon(q, lambda t: w / 2))

    def line(self, it):
        rng = self.rng()
        w = float(it.get('w', 10))
        arrow = it.get('arrow', 'none')
        raw, refs = [], []
        for p in it['pts']:
            if isinstance(p, str):
                if p not in self.nodes:
                    raise SystemExit('%s: line refers to unknown node %r' % (self.sid, p))
                raw.append(tuple(self.nodes[p]['at']))
                refs.append(self.nodes[p])
            else:
                raw.append((float(p[0]), float(p[1])))
                refs.append(None)
        if len(raw) < 2:
            raise SystemExit('%s: line needs two points' % self.sid)
        trim = list(it.get('trim', [None, None]))
        for end, idx, nxt in ((0, 0, 1), (1, len(raw) - 1, len(raw) - 2)):
            has_arrow = arrow in ('both', 'start' if end == 0 else 'end')
            t = trim[end]
            if t is None:
                t = 0.0
                nd = refs[idx]
                if nd is not None:
                    ring = nd.get('fill', 'ink') == 'none'
                    if has_arrow:
                        t = nd.get('r', 15) + 5
                    elif ring:
                        t = nd.get('r', 15)
            if t:
                raw[idx] = add(raw[idx], mul(unit(sub(raw[nxt], raw[idx])), t))
        path = spline(raw) if it.get('curve') else round_corners(raw)
        q, total = resample(path, 2.5)
        q = wobble(q, total, rng, 1.6)
        fill = self.color(it)
        out = []
        if it.get('style') == 'dash':
            dash, gap, hw = 10.0, 10.0, w * 0.36
            step = total / (len(q) - 1) if len(q) > 1 else 1
            nd, ng = max(2, int(round(dash / step))), max(1, int(round(gap / step)))
            i = 0
            while i < len(q) - 1:
                seg = q[i:i + nd + 1]
                if len(seg) >= 2:
                    out.append(poly_d(ribbon(seg, lambda t: hw)))
                i += nd + ng
        else:
            depth = min(0.42, total / 220.0) if it.get('taper', True) else 0.0
            f = rng.uniform(0, 6.283)

            def half(t):
                return (w / 2) * (1 - depth + depth * abs(2 * t - 1) ** 1.3) * (1 + 0.05 * math.sin(9 * t + f))
            out.append(poly_d(ribbon(q, half)))
        for end in (0, 1):
            if arrow not in ('both', 'start' if end == 0 else 'end'):
                continue
            tip = q[0] if end == 0 else q[-1]
            back = q[min(4, len(q) - 1)] if end == 0 else q[max(len(q) - 5, 0)]
            d = unit(sub(back, tip))
            ln, aw = max(12.0, 2.1 * w), w * 0.72
            for sgn in (1, -1):
                a = math.radians(29) * sgn
                v = (d[0] * math.cos(a) - d[1] * math.sin(a), d[0] * math.sin(a) + d[1] * math.cos(a))
                out.append(self.capsule(tip, add(tip, mul(v, ln)), aw))
        return '<path d="%s" fill="%s"/>' % (' '.join(out), fill)

    def node(self, it):
        rng = self.rng()
        r = float(it.get('r', 15))
        fill = it.get('fill', 'ink')
        d = smooth_closed_d(blob_pts(tuple(it['at']), r, rng))
        if fill == 'none':
            sw = float(it.get('sw', 6 if r >= 10 else 4.5))
            dash = ' stroke-dasharray="%.1f %.1f" stroke-linecap="round"' % (sw * 1.6, sw * 1.9) \
                if it.get('style') == 'dash' else ''
            return '<path d="%s" fill="%s" stroke="%s" stroke-width="%.1f" stroke-linejoin="round"%s/>' % (
                d, COLORS['card'], self.color(it), sw, dash)
        if fill not in COLORS:
            raise SystemExit('%s: unknown fill %r' % (self.sid, fill))
        return '<path d="%s" fill="%s"/>' % (d, COLORS[fill])

    def frame(self, it):
        rng = self.rng()
        x, y, w, h = it['box']
        q, total = rrect_pts(x, y, w, h, float(it.get('r', 18)))
        q = wobble_closed(q, total, rng, 0.9, (130, 210))
        sw = float(it.get('w', 6))
        dash = ' stroke-dasharray="%.1f %.1f" stroke-linecap="round"' % (sw * 2.0, sw * 2.1) \
            if it.get('style') == 'dash' else ''
        return '<path d="%s" fill="none" stroke="%s" stroke-width="%.1f" stroke-linejoin="round"%s/>' % (
            poly_d(q), self.color(it), sw, dash)

    def bar(self, it):
        rng = self.rng()
        c = tuple(it['at'])
        a = math.radians(float(it.get('angle', 90)) + rng.uniform(-2, 2))
        hl = float(it.get('len', 44)) / 2
        v = (math.cos(a) * hl, math.sin(a) * hl)
        return '<path d="%s" fill="%s"/>' % (
            self.capsule(sub(c, v), add(c, v), float(it.get('w', 9)), rng, 0.8), self.color(it))

    def cross(self, it):
        rng = self.rng()
        c = tuple(it['at'])
        s, w = float(it.get('size', 9)), float(it.get('w', 6))
        rot = math.radians(45 + rng.uniform(-6, 6))
        ds = []
        for k in (0, 1):
            a = rot + k * math.pi / 2
            v = (math.cos(a) * s, math.sin(a) * s)
            ds.append(self.capsule(sub(c, v), add(c, v), w))
        return '<path d="%s" fill="%s"/>' % (' '.join(ds), self.color(it))

    def svg(self):
        fam = family_of(self.sid)
        rng = self.rng()
        x, y, w, h = CARD
        q, total = rrect_pts(x, y, w, h, 7, 6.0)
        card = poly_d(wobble_closed(q, total, rng, 1.8, (150, 260)))
        rot = rng.uniform(-0.7, 0.7)
        body = []
        for kind in ('frame', 'line', 'node', 'bar', 'cross'):
            for it in self.spec['items']:
                if it['t'] == kind:
                    body.append('    ' + getattr(self, kind)(it))
        known = {'frame', 'line', 'node', 'bar', 'cross'}
        for it in self.spec['items']:
            if it['t'] not in known:
                raise SystemExit('%s: unknown item type %r' % (self.sid, it['t']))
        title = html.escape(label(self.sid, self.spec))
        zoom = float(self.spec.get('zoom', 1.0))
        shift = self.spec.get('shift', [0, 0])
        return '\n'.join([
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" role="img" aria-label="%s">' % (W, H, title),
            '  <title>%s</title>' % title,
            '  <rect width="%d" height="%d" fill="%s"/>' % (W, H, fam['color']),
            '  <g transform="rotate(%.2f %d %d)">' % (rot, W // 2, H // 2),
            '  <path d="%s" fill="%s"/>' % (card, COLORS['card']),
            '  <g transform="translate(%.1f %.1f) scale(%.3f)">' % (OX, OY, SCALE),
            '  <g transform="translate(200 150) scale(%.3f) translate(%.1f %.1f)">' % (
                zoom, shift[0] - 200, shift[1] - 150),
        ] + body + ['  </g>', '  </g>', '  </g>', '</svg>', ''])


# ---------- files ----------

def card_files():
    out = {}
    for p in sorted(glob.glob(os.path.join(SHAPES, 'S[0-9][0-9]-*.md'))):
        out[os.path.basename(p)[:3]] = os.path.basename(p)
    return out


def load_specs(ids=None):
    specs = {}
    for p in sorted(glob.glob(os.path.join(SRC, '[SP][0-9][0-9].json'))):
        sid = os.path.basename(p)[:3]
        if ids and sid not in ids:
            continue
        with open(p, encoding='utf-8') as f:
            spec = json.load(f)
        if spec.get('id') != sid:
            raise SystemExit('%s: id field says %r' % (p, spec.get('id')))
        if sid[0] == 'P' and not (spec.get('slug') and spec.get('link')):
            raise SystemExit('%s: a P figure needs "slug" and "link"' % p)
        specs[sid] = spec
    missing = sorted(set(ids or []) - set(specs))
    if missing:
        raise SystemExit('no spec file for: ' + ', '.join(missing))
    return specs


def label(sid, spec):
    """图的名字：编号加标题。"""
    return '%s %s' % (sid, spec.get('title', ''))


def out_name(sid, cards, spec=None):
    if sid in cards:
        return cards[sid][:-3] + '.svg'
    if spec and spec.get('slug'):
        return '%s-%s.svg' % (sid, spec['slug'])
    return sid + '.svg'


def target(sid, spec, cards, base):
    """图点进去的详细页：S 图是规格卡；P 图是它的源码走读页，没有走读页时用规格里给的 link。"""
    if sid in cards:
        return base + cards[sid]
    if spec.get('slug'):
        page = 'examples/%s-%s.md' % (sid, spec['slug'])
        if os.path.isfile(os.path.join(SHAPES, page)):
            return base + page
    return spec.get('link', '')


def warn_bounds(spec):
    for it in spec['items']:
        pts = [it['at']] if 'at' in it else [p for p in it.get('pts', []) if not isinstance(p, str)]
        if it['t'] == 'frame':
            x, y, w, h = it['box']
            pts = [(x, y), (x + w, y + h)]
        for p in pts:
            if not (6 <= p[0] <= 394 and 6 <= p[1] <= 294):
                print('  warning %s: point %s is close to or beyond the card edge' % (spec['id'], list(p)))


def write_readme(specs, cards):
    L = ['# 形状图', '',
         '每个形状一张点线图，只画结构，不写字。图例：',
         '',
         '- 实心点：已经存在的东西（一个实现、一个步骤、一个对象）。',
         '- 空心环：由核心规定、等着被填的位置，或者还没发生、已经不在的状态。',
         '- 实线：引擎走的控制流或已经建立的绑定；虚线：可能发生、被跳过或被撤回的那部分。',
         '- 短粗线：闸门或界线；外框：作用域、租户或容器；叉号：被拒绝。',
         '- 橙色：这个形状要讲的那一处。',
         '',
         '图由 `tools/draw_figures.py` 从 `shapes/figures/src/` 下的规格文件生成，要改图就改规格文件再重跑脚本。',
         '图按形分组，每个形下面是它的各个变体。底色只区分大类（结构、流程、时序、横切），没有别的含义。', '']
    for fam in GROUPS:
        ids = family_ids(fam, specs)
        if not ids:
            continue
        L += ['## [%s](../%s)：%s' % (fam['title'], fam['page'], fam['sub']), '', '<table>']
        for i in range(0, len(ids), 2):
            L.append('<tr>')
            for sid in ids[i:i + 2]:
                sp = specs[sid]
                link = target(sid, sp, cards, '../')
                name = html.escape(label(sid, sp))
                head = '<a href="%s"><b>%s</b></a>' % (link, name) if link else '<b>%s</b>' % name
                L.append('<td width="50%%" valign="top"><img src="%s" alt="%s"><br>%s<br>%s</td>' % (
                    out_name(sid, cards, sp), name, head, html.escape(sp.get('read', ''))))
            if len(ids[i:i + 2]) == 1:
                L.append('<td width="50%"></td>')
            L.append('</tr>')
        L += ['</table>', '']
    with open(os.path.join(FIG, 'README.md'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(L))


def write_root_gallery(specs, cards):
    """重写仓库首页 README.md 里 gallery 标记之间的缩略图表；每张图链接到详细页。"""
    p = os.path.join(ROOT, 'README.md')
    with open(p, encoding='utf-8') as f:
        s = f.read()
    if GALLERY_BEGIN not in s or GALLERY_END not in s:
        print('  README.md has no gallery markers, left unchanged')
        return
    L = [GALLERY_BEGIN]
    for fam in GROUPS:
        ids = family_ids(fam, specs)
        if not ids:
            continue
        L += ['', '**[%s](shapes/%s)**：%s' % (fam['title'], fam['page'], fam['sub']), '', '<table>']
        for i in range(0, len(ids), 4):
            L.append('<tr>')
            row = ids[i:i + 4]
            for sid in row:
                sp = specs[sid]
                link = target(sid, sp, cards, 'shapes/')
                name = html.escape(label(sid, sp))
                L.append('<td width="25%%" align="center" valign="top"><a href="%s"><img src="shapes/figures/%s" '
                         'alt="%s" width="200"></a><br><a href="%s">%s</a></td>' % (
                             link, out_name(sid, cards, sp), name, link, name))
            L += ['<td width="25%"></td>'] * (4 - len(row))
            L.append('</tr>')
        L.append('</table>')
    L += ['', GALLERY_END]
    new = re.sub(re.escape(GALLERY_BEGIN) + r'.*?' + re.escape(GALLERY_END), lambda m: '\n'.join(L), s, flags=re.S)
    if new != s:
        with open(p, 'w', encoding='utf-8') as f:
            f.write(new)
    print('updated the gallery in README.md')


def write_index(specs, cards):
    """本地浏览用的总览页 shapes/figures/index.html。"""
    out = ['<!DOCTYPE html><html lang="zh"><meta charset="utf-8"><title>形状图总览</title><style>',
           'body{margin:0;padding:28px 36px 60px;background:#F5F3EC;color:#141413;'
           'font:15px/1.6 -apple-system,"PingFang SC",sans-serif}',
           'h1{font-size:24px;margin:0 0 4px}h2{font-size:17px;margin:34px 0 12px}'
           'p.lead{margin:0;color:#5c5b56;max-width:70ch}',
           'main{display:grid;grid-template-columns:repeat(auto-fill,minmax(320px,1fr));gap:22px}',
           'figure{margin:0}img{width:100%;display:block;border-radius:6px}a{color:inherit}',
           'figcaption b{display:block;margin:8px 0 2px}figcaption{color:#3d3d3a;font-size:14px}',
           '</style><h1>形状图总览</h1><p class="lead">%s</p>' % LEGEND]
    for fam in GROUPS:
        ids = family_ids(fam, specs)
        if not ids:
            continue
        out.append('<h2><a href="../%s">%s</a>：%s</h2><main>' % (
            fam['page'], html.escape(fam['title']), html.escape(fam['sub'])))
        for sid in ids:
            sp = specs[sid]
            link = target(sid, sp, cards, '../')
            out.append('<figure><a href="%s"><img src="%s" alt=""></a><figcaption><b>%s</b>%s</figcaption></figure>' % (
                link, out_name(sid, cards, sp), html.escape(label(sid, sp)), html.escape(sp.get('read', ''))))
        out.append('</main>')
    with open(os.path.join(FIG, 'index.html'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(out) + '\n')


def embed(specs, cards):
    n = 0
    for sid, spec in sorted(specs.items()):
        if sid not in cards:
            continue
        p = os.path.join(SHAPES, cards[sid])
        with open(p, encoding='utf-8') as f:
            s = f.read()
        block = '%s\n<img src="figures/%s" alt="%s" width="440">\n\n**读图**：%s\n%s\n' % (
            MARK_BEGIN, out_name(sid, cards, spec), html.escape(label(sid, spec)), spec.get('read', ''), MARK_END)
        if MARK_BEGIN in s:
            new = re.sub(re.escape(MARK_BEGIN) + r'.*?' + re.escape(MARK_END) + r'\n', lambda m: block, s, flags=re.S)
        else:
            m = re.search(r'^## 1\.', s, flags=re.M)
            if not m:
                print('  skipped %s: no "## 1." heading' % cards[sid])
                continue
            new = s[:m.start()] + block + '\n' + s[m.start():]
        if new != s:
            with open(p, 'w', encoding='utf-8') as f:
                f.write(new)
            n += 1
    print('embedded into %d cards' % n)


def write_sheet(path, specs, cards):
    cells = []
    for sid in sorted(specs):
        cells.append('<figure><img src="file://%s"><figcaption>%s</figcaption></figure>' % (
            os.path.join(FIG, out_name(sid, cards, specs[sid])), html.escape(label(sid, specs[sid]))))
    page = ('<!DOCTYPE html><meta charset="utf-8"><style>body{margin:12px;background:#fff;'
            'font:15px -apple-system,sans-serif}main{display:grid;grid-template-columns:repeat(4,1fr);gap:10px}'
            'figure{margin:0}img{width:100%;display:block}figcaption{padding:3px 2px 8px}</style><main>'
            + ''.join(cells) + '</main>')
    with open(path, 'w', encoding='utf-8') as f:
        f.write(page)


def main(argv):
    args = list(argv)
    sheet = None
    do_embed = '--embed' in args
    if do_embed:
        args.remove('--embed')
    if '--sheet' in args:
        i = args.index('--sheet')
        sheet = args[i + 1]
        del args[i:i + 2]
    ids = [a for a in args if re.fullmatch(ID_RE, a)]
    bad = [a for a in args if a not in ids]
    if bad:
        raise SystemExit('unknown argument: ' + ' '.join(bad) + '\n' + __doc__)
    cards = card_files()
    specs = load_specs(ids or None)
    for sid, spec in sorted(specs.items()):
        warn_bounds(spec)
        with open(os.path.join(FIG, out_name(sid, cards, spec)), 'w', encoding='utf-8') as f:
            f.write(Fig(spec).svg())
    print('drew %d figure(s)' % len(specs))
    if not ids:
        write_readme(specs, cards)
        write_index(specs, cards)
        print('wrote shapes/figures/README.md and index.html')
        write_root_gallery(specs, cards)
    if do_embed:
        embed(specs, cards)
    if sheet:
        write_sheet(sheet, specs, cards)


if __name__ == '__main__':
    main(sys.argv[1:])
