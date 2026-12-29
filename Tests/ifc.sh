#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
for f in Paint Surface; do
 c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/"$f".cpp -o "$out/$f.o"
done
swiftc -O -import-objc-header App/Bridge.h App/{Cloud,PracticeRoom,IFC}.swift Tests/IFCCheck.swift "$out/"*.o "$runtime" -lz -o "$out/ifc"
"$out/ifc" "$@"
