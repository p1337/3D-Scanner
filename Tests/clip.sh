#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
for f in Refinement Cleanup RoomAxes Archive; do
    c++ -std=c++17 -Wall -Wextra -Werror -O2 -c "App/$f.cpp" -o "$out/$f.o"
done
swiftc -O -whole-module-optimization -num-threads 3 -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,ScanSurface,FrameChoice,Cleanup,Clipping}.swift Tests/ClipCheck.swift \
   "$out"/*.o "$runtime" -lz -o "$out/check"
"$out/check"
