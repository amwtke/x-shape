#!/usr/bin/env python3
"""arch_skel.py — 把例子页「照着写」一节里的业务骨架真编译一遍（需要 JDK 21 以上）。

  python3 -I tools/arch_skel.py spring              编译全部例子页
  python3 -I tools/arch_skel.py spring x1 x12/S20   只编译路径里含这些字样的页

骨架的写法（新）：「照着写」一节里，一行 <!-- skel --> 紧接一个 ```java 代码块。块里是一个
完整的 Java 文件：自己写 import，用到的类型都在块里声明，顶层类型不加 public。原样编译。
一页可以有几块骨架（比如基本版和可靠版），每块各自是一个完整文件，分开编译。
同一节里编号的规则（1. 2. 3. …）每条都要在骨架里用注释「规则 n」标出落在哪；确实不落在
代码里的规则，在规则那一行写上「（不在骨架里）」。

旧写法（```text 加隐藏的 <!-- stub: … -->）仍然能编译，但会提示改成新写法。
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


def rules(part):
    """规则编号里，没在骨架注释中出现、又没标「不在骨架里」的。"""
    code = '\n'.join(re.findall(r'^<!-- skel -->\n+```java\n(.*?)^```', part, re.S | re.M))
    miss = []
    for n, line in re.findall(r'^(\d+)\. (.*)$', part, re.M):
        if '不在骨架里' in line:
            continue
        if not re.search(r'规则[ 0-9、，,和]*(?<![0-9])%s(?![0-9])' % n, code):
            miss.append(n)
    return miss


def source(text):
    part = text[text.index('## 照着写'):]
    new = re.findall(r'^<!-- skel -->\n+```java\n(.*?)^```', part, re.S | re.M)
    if new:
        return new            # 每块是一个独立的文件，分开编译
    code = '\n'.join(re.findall(r'^```text\n(.*?)^```', part, re.S | re.M))
    if not code:
        return None
    stub = '\n'.join(re.findall(r'<!-- stub: (.*?) -->', part, re.S))
    own = re.findall(r'^import .*;$', code, re.M)
    code = re.sub(r'^import .*;$', '', code, flags=re.M)
    code = re.sub(r'^public (?=(?:abstract |final |sealed )*(?:class|interface|record|enum)\b)', '', code, flags=re.M)
    return ['\n'.join(['import %s.*;' % p for p in PKG] + own + ['class W {', stub, code, '}', ''])]


def main(argv):
    bad = n = old = 0
    base = os.path.join(ROOT, 'archs', argv[0])
    for f in sorted(glob.glob(base + '/x*/*-*.md')):
        rel = os.path.relpath(f, base)
        if argv[1:] and not any(a in rel for a in argv[1:]):
            continue
        n += 1
        text = open(f, encoding='utf-8').read()
        if '## 照着写' not in text:
            bad += 1
            print('! %s: 没有「照着写」一节' % rel)
            continue
        src = source(text)
        if src is None:
            bad += 1
            print('! %s: 没有骨架代码（<!-- skel --> 加 java 代码块）' % rel)
            continue
        if '<!-- skel -->' not in text:
            old += 1
        else:
            miss = rules(text[text.index('## 照着写'):])
            if miss:
                print('! %s: 规则 %s 在骨架里找不到对应的「规则 n」注释' % (rel, '、'.join(miss)))
        ok = '<!-- skel -->' not in text or not rules(text[text.index('## 照着写'):])
        for k, one in enumerate(src, 1):
            with tempfile.TemporaryDirectory() as d:
                p = os.path.join(d, 'Skel.java')
                open(p, 'w', encoding='utf-8').write(one)
                r = subprocess.run(['javac', '-proc:none', '-encoding', 'UTF-8', '-d', d, p],
                                   capture_output=True, text=True, cwd=d)
            if r.returncode:
                ok = False
                print('! %s 第 %d 块骨架\n%s' % (rel, k, re.sub(r'\S*Skel\.java', '  骨架', r.stderr.rstrip())))
        bad += not ok
    print('%d 页，%d 页有问题%s' % (n, bad, '，%d 页还是旧写法' % old if old else ''))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
