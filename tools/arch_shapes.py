#!/usr/bin/env python3
"""arch_shapes.py — 由 shapes/catalog.json 生成 archs/SHAPES.md（清点和复核时用的构形速查）。

用法（在仓库根目录）:
  python3 -I tools/arch_shapes.py           重写 archs/SHAPES.md
  python3 -I tools/arch_shapes.py --check   只比较，不写；有差别时退出码为 1

改了 shapes/catalog.json（加变体、改「别混」）之后要重跑一次。
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAT = os.path.join(ROOT, 'shapes', 'catalog.json')
OUT = os.path.join(ROOT, 'archs', 'SHAPES.md')


def render(c):
    L = ['# 构形速查（归类用）', '',
         '由 `shapes/catalog.json` 生成。%d 个构形，%d 个变体。拿不准时读对应的规格卡 `shapes/Snn-*.md` 第 1、2 节，'
         'P 类读 `shapes/examples/Pnn-*.md`。' % (len(c['shapes']), len(c['variants'])), '']
    for e in c['shapes']:
        L += ['## %s %s：%s' % (e['id'], e['name'], e['sub']), '',
              '- 回答的问题：' + e['question'], '- 一句话：' + e['one'], '- 变体怎么选：' + e['knob']]
        for v in e['variants']:
            d = c['variants'][v['id']]
            L.append('  - **%s %s**：%s 何时用：%s' % (v['id'], d['name'], d['what'], v['pick']))
        L.append('- 别混：')
        L += ['  - ' + s for s in e['confuse']]
        L.append('')
    return '\n'.join(L) + '\n'


def main(argv):
    with open(CAT, encoding='utf-8') as f:
        new = render(json.load(f))
    old = open(OUT, encoding='utf-8').read() if os.path.exists(OUT) else ''
    if '--check' in argv:
        print('archs/SHAPES.md is %s' % ('up to date' if new == old else 'STALE'))
        return 0 if new == old else 1
    if new != old:
        with open(OUT, 'w', encoding='utf-8') as f:
            f.write(new)
    print('archs/SHAPES.md: %s' % ('rewritten' if new != old else 'unchanged'))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
