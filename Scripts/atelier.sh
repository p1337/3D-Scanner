#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
for f in Archive E57 Plan; do
 c++ -std=c++17 -O2 -c App/"$f".cpp -o "$out/$f.o"
done
# Compile the pure Swift writer without the unrelated SwiftUI folder picker.
printf 'import Foundation\n' > "$out/Export.swift"
sed -n '/^extension Project {/,/^}/p' App/Files.swift >> "$out/Export.swift"
swiftc -O -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,FrameChoice,Backup,PracticeRoom,Plan,PlanDXF,Survey}.swift Scripts/Atelier.swift "$out/Export.swift" "$out/"*.o "$runtime" -lz -o "$out/atelier"
"$out/atelier" "$1"
