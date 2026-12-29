#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
for f in Refinement Archive Surface Fusion; do
    c++ -std=c++17 -Wall -Wextra -Werror -O2 -c "App/$f.cpp" -o "$out/$f.o"
done
swiftc -O -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,ScanSurface,FrameChoice,Backup,Reference,Fusion}.swift Tests/Replay.swift \
    "$out"/*.o "$runtime" -lz -o "$out/replay"
"$out/replay" "$1"
