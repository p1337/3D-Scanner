#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/E57.cpp -o "$out/E57.o"
swiftc -O -whole-module-optimization -import-objc-header App/Bridge.h \
 App/{Cloud,PracticeRoom,PracticeFloor,Deviation,E57Write}.swift Tests/DeviationCheck.swift "$out/E57.o" "$runtime" -lz -o "$out/check"
"$out/check" "$@"
