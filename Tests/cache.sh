#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
for f in Refinement Archive Surface SurfaceCache MeshEditing; do
    c++ -std=c++17 -Wall -Wextra -Werror -O2 -c "App/$f.cpp" -o "$out/$f.o"
done
cat > "$out/main.swift" <<'SWIFT'
import Foundation
try testModelCache(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
SWIFT
swiftc -D MESH_CHECK -O -whole-module-optimization -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,ScanSurface,FrameChoice,ModelCache,MeshProcess,PracticeRoom}.swift Tests/{CacheCheck,MeshCheck}.swift "$out/main.swift" \
    "$out"/*.o "$runtime" -lz -o "$out/check"
"$out/check" "$out"
