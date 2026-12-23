#!/bin/sh
# 用法：sh archs/own/test/run.sh <h2 的 jar>    约 20 秒，需要 JDK 21
set -e
here=$(cd "$(dirname "$0")" && pwd)
jar=${1:?要给出 h2 的 jar 路径，如 ~/.m2/repository/com/h2database/h2/2.4.240/h2-2.4.240.jar}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
awk '/^<!-- skel -->/{s=1;next} s==1&&/^```java/{s=2;next} s==2&&/^```/{exit} s==2' "$here/../x15/S33-bank-payout.md" > "$out/Payouts.java"
javac -encoding UTF-8 -cp "$jar" -d "$out" "$out/Payouts.java" "$here/CrashTest.java"
java -cp "$jar:$out" CrashTest
