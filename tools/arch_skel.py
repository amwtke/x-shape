#!/usr/bin/env python3
"""arch_skel.py — 把例子页「照着写」一节里的业务骨架真编译一遍（需要 JDK 21 以上）。

  python3 -I tools/arch_skel.py spring              编译全部例子页
  python3 -I tools/arch_skel.py spring x1 x12/S20   只编译路径里含这些字样的页

骨架里没定义的业务类型（Order、log 这类），在代码块上方用一行隐藏注释补齐：
  <!-- stub: record Order(String id) {} static void log(String s) {} -->
只编译，不运行：能编译不等于并发下正确。临时文件写在系统临时目录，用完即删。
"""
import glob
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = ('java.util java.util.function java.util.concurrent java.util.concurrent.atomic java.util.concurrent.locks '
       'java.util.stream java.time java.io java.nio.file java.nio.charset java.lang.annotation java.lang.reflect '
       'java.math java.text').split()


def source(text):
    part = text[text.index('## 照着写'):]
    code = '\n'.join(re.findall(r'^```text\n(.*?)^```', part, re.S | re.M))
    if not code:
        return None
    stub = '\n'.join(re.findall(r'<!-- stub: (.*?) -->', part, re.S))
    own = re.findall(r'^import .*;$', code, re.M)
    code = re.sub(r'^import .*;$', '', code, flags=re.M)
    code = re.sub(r'^public (?=(?:abstract |final |sealed )*(?:class|interface|record|enum)\b)', '', code, flags=re.M)
    return '\n'.join(['import %s.*;' % p for p in PKG] + own + ['class W {', stub, code, '}', ''])


def main(argv):
    bad = n = 0
    base = os.path.join(ROOT, 'archs', argv[0])
    for f in sorted(glob.glob(base + '/x*/*-*.md')):
        rel = os.path.relpath(f, base)
        if argv[1:] and not any(a in rel for a in argv[1:]):
            continue
        n += 1
        src = source(open(f, encoding='utf-8').read())
        if src is None:
            bad += 1
            print('! %s: 没有骨架代码（围栏要标 text）' % rel)
            continue
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, 'W.java')
            open(p, 'w', encoding='utf-8').write(src)
            r = subprocess.run(['javac', '-proc:none', '-encoding', 'UTF-8', '-d', d, p],
                               capture_output=True, text=True, cwd=d)
        if r.returncode:
            bad += 1
            print('! %s\n%s' % (rel, re.sub(r'\S*W\.java', '  W.java', r.stderr.rstrip())))
    print('%d 页，%d 页编译不过' % (n, bad))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
