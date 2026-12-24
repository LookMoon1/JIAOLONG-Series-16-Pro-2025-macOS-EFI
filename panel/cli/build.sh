#!/bin/bash
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
swiftc -O -module-cache-path "$HERE/.module-cache" mecctl.swift -o mecctl -framework IOKit
clang -O2 integration_test.c -o integration_test -framework IOKit -framework CoreFoundation
clang -O2 test_conn.c -o test_conn -framework IOKit -framework CoreFoundation
echo "构建完成: mecctl / integration_test / test_conn"