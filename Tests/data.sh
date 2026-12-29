#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Archive.cpp -o "$out/Archive.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Cleanup.cpp -o "$out/Cleanup.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Plan.cpp -o "$out/Plan.o"
swiftc -O -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,Backup,PhotoZip,Reference,FeedHealth,Cleanup,Orbit,Plan,PlanDXF,PracticeRoom}.swift Tests/{NativeData,MarkerCheck,FeedCheck,CleanupCheck,OrbitCheck,PlanCheck}.swift \
    "$out/Archive.o" "$out/Cleanup.o" "$out/Plan.o" "$runtime" -lz -o "$out/check"
"$out/check" "$out"
python3 - "$out" <<'PY'
from pathlib import Path
import zipfile, json,sys
folder=Path(sys.argv[1])
with zipfile.ZipFile(folder/"Plain.zip") as z:
    assert z.testzip() is None and z.namelist()==["images/000001.jpg","images/000002.jpg"]
with zipfile.ZipFile(folder/"Images.zip") as z:
    assert z.testzip() is None and len(z.namelist())==12
    assert all(b"49.432198" not in z.read(n) and b"10.123789" not in z.read(n) for n in z.namelist())
    poses=json.loads(z.read("transforms.json"))["frames"]
    assert len(poses)==2 and poses[1]["transform_matrix"]==[[0,-1,0,1.5],[0,0,-1,0],[1,0,0,0],[0,0,0,1]]
    assert abs(poses[0]["fl_x"] - 1560)<.01 and abs(poses[0]["cy"]-752)<.01
    print("ZIP image selection, RGB-D payloads, Z-up training poses and GPS exclusion OK")
PY
