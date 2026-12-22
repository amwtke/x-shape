#!/usr/bin/env python3
"""arch_shallow.py — 找出按规则该读全文、账本却只记了 sig 或 doc 的文件。

  python3 -I tools/arch_shallow.py spring          每个分区一行汇总
  python3 -I tools/arch_shallow.py spring Z02      列出这个分区的文件和行数

该读全文的：接口、抽象类，以及名字带 Registry、Manager、Template、Factory、Support、
Resolver、Handler、Processor、Container、Configurer、Delegate、Interceptor 的类；去注释后
不足 25 行的不算，去向是 VALUE、EXC、MARK 的不算。
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
from arch_view import strip  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAME = re.compile(r'(Registry|Registrar|Manager|Template|Factory|Support|Resolver|Handler|Processor|Container|Configurer|Delegate|Interceptor)s?\.')


def main(argv):
    base = os.path.join(ROOT, 'archs', argv[0], 'data')
    meta = json.load(open(os.path.join(base, 'zones.json'), encoding='utf-8'))
    src = os.path.join(ROOT, meta['source']['dir'])
    for z in [x['id'] for x in meta['zones']]:
        f = os.path.join(base, 'zones', z + '.tsv')
        if (len(argv) > 1 and z != argv[1]) or not os.path.isfile(f):
            continue
        out, total = [], 0
        for r in open(f, encoding='utf-8').read().splitlines():
            p, to, how = r.split('\t')
            total += 1
            if how == 'full' or to in ('none:VALUE', 'none:EXC', 'none:MARK'):
                continue
            code = strip(open(os.path.join(src, p), encoding='utf-8', errors='replace').read())
            n = sum(1 for l in code.split('\n') if l.strip() and not re.match(r'\s*(import|package)\b', l))
            stem = os.path.basename(p).split('.')[0]
            head = re.search(r'^[^\n]*\b(class|interface)\s+%s\b' % re.escape(stem), code, re.M)
            if n >= 25 and (NAME.search(os.path.basename(p)) or head and re.search(r'\b(interface|abstract)\b', head.group())):
                out.append((n, p, to))
        if len(argv) > 1:
            for n, p, to in sorted(out, reverse=True):
                print('%5d  %s  %s' % (n, p, to))
        print('%s 该读全文没读的 %d 个，%d 行（共 %d 个文件）' % (z, len(out), sum(x[0] for x in out), total))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1:])
