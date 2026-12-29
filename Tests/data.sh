#!/bin/bash
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Archive.cpp -o "$out/Archive.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Cleanup.cpp -o "$out/Cleanup.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Plan.cpp -o "$out/Plan.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Register.cpp -o "$out/Register.o"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -c App/Refinement.cpp -o "$out/Refinement.o"
swiftc -O -whole-module-optimization -num-threads 3 -import-objc-header App/Bridge.h App/{Cloud,DrivePackage,DriveOutbox,ProjectFit,Draft,FrameData,ScanSurface,FrameChoice,Backup,BackupShelf,PhotoZip,Reference,FeedHealth,Cleanup,Orbit,CameraPath,Plan,PlanDXF,PracticeRoom,Registration,Survey,PhotoDepth,PhotoIndex,PhotoCutout,DepthPackage}.swift Tests/{NativeData,HistoryCheck,DriveCheck,FramingCheck,MarkerCheck,FeedCheck,CleanupCheck,OrbitCheck,PathCheck,PlanCheck,RegistrationCheck,FrameChoiceCheck,SurveyCheck,PhotoDepthCheck,CutoutCheck}.swift \
    "$out/Archive.o" "$out/Cleanup.o" "$out/Plan.o" "$out/Register.o" "$out/Refinement.o" "$runtime" -lz -o "$out/check"
"$out/check" "$out"
python3 - "$out" <<'PY'
from pathlib import Path
import zipfile, json,sys,csv
folder=Path(sys.argv[1])
with (folder/"survey.csv").open(newline="",encoding="utf-8") as file:
    rows=list(csv.DictReader(file))
    assert len(rows)==6 and float(rows[0]["Flaeche_m2"])==15
    assert float(rows[0]["Projektion_XY_m2"])==12 and float(rows[2]["Y_m"])==5
    assert float(rows[4]["Neigung_Grad"])==-90 and rows[4]["Name"].startswith("'=")
with zipfile.ZipFile(folder/"Drive.zip") as z:
    assert z.testzip() is None and z.namelist()==["Protokoll.json","Ansichten.jpg","Punktwolke.ply"]
    assert all(n.compress_type==zipfile.ZIP_STORED for n in z.infolist())
    assert z.read("Ansichten.jpg")==b"TEST PREVIEW"
    ply=z.read("Punktwolke.ply")
    assert b"element vertex 2\n" in ply and len(ply.split(b"end_header\n",1)[1])==30
    body=z.read("Protokoll.json")
    assert json.loads(body)["pointCount"]==3 and json.loads(body)["visiblePoints"]==2
    for private in [b"PRIVAT",b"49.432198",b"10.123789",b"cameraToScan",b"latitude"]:
        assert private not in body
    print("Drive ZIP in browser format, cropped cloud with two of three points, no private fields")
with zipfile.ZipFile(folder/"Merged.zip") as z:
    views=json.loads(z.read("transforms.json"))["frames"]
    assert len(views)==2 and z.read("images/000003.jpg")==b"two1"
    matrix=views[1]["transform_matrix"]
    expected=[2+.3*1.04,1.7+.1*1.04,.3+.2*1.04]
    assert all(abs(matrix[i][3]-expected[i])<1e-5 for i in range(3)),matrix
    print("Combined sensor scales and translated camera poses in Z-up ZIP checked")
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
python3 Scripts/scan_report.py "$out/Drive.zip" >/dev/null
python3 Scripts/scan_report.py "$out/Sensor.json" | grep '6 ohne Tiefenkarte'
python3 Tests/metric.py "$out"
