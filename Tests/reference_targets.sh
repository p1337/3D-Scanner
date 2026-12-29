#!/bin/bash
# Confirm that the actual app decodes the handout archive and fits all three
# centres from the surface, even with the attached stand and an oblique tap.
set -euo pipefail
out="$(mktemp -d)"
trap 'rm -rf -- "$out"' EXIT
runtime=-lstdc++
if [ "$(uname -s)" = Darwin ]; then runtime=-lc++; fi
cat >"$out/Targets.swift" <<'SWIFT'
import Foundation
@main struct Targets {
    static func main() throws {
        let doc=try ProjectBackup.readArchive(URL(fileURLWithPath:CommandLine.arguments[1]))
        defer {try? FileManager.default.removeItem(at:doc.folder)}
        let points=try doc.load()
        precondition(points.count==20964 && doc.location==nil && doc.magneticHeadingDegrees==nil)
        let centers=[V(-0.4,-0.21,-1.2),V(0.4,-0.21,-1.2),V(-0.4,0.15,-1.68)]
        func distance(_ v:V)->Float {(v*v).sum().squareRoot()}
        for direction in [V(0,0,-1), V(0.3,-0.18,-1),V(-0.24,-0.28,-1)] {
            let ray=direction/distance(direction)
            var estimated=[V]()
            for center in centers {
                let spot=center-ray*0.05+V(0.004,0,0)
                guard let tap=points.min(by:{distance($0.p-spot)<distance($1.p-spot)}),
                      let match=SphereMarker.fit(points:points,surface:tap.p,ray:ray,radius:0.05,voxel:doc.voxelSize!) else {
                    preconditionFailure("Could not locate reference sphere")
                }
                precondition(distance(center-match.center)<0.0005 && match.inliers>5000)
                estimated.append(match.center)
            }
            guard let scale=ScaleFit(markers:estimated, meters:[0.8,0.6,1]) else {preconditionFailure()}
            print("Fitted distances in mm",scale.measured.map{$0*1000},"scale",scale.factor,"residual in mm",scale.largestResidual*1000)
            precondition(abs(scale.factor-1)<0.001 && scale.largestResidual<0.0005)
        }
    }
}
SWIFT
c++ -std=c++17 -O2 -c App/Archive.cpp -o "$out/Archive.o"
c++ -std=c++17 -O2 -c App/Refinement.cpp -o "$out/Refinement.o"
swiftc -O -whole-module-optimization -import-objc-header App/Bridge.h App/{Cloud,Draft,FrameData,ScanSurface,Backup,Reference}.swift "$out/Targets.swift" "$out/Archive.o" "$out/Refinement.o" "$runtime" -lz -o "$out/test"
mkdir -p "$out/home/Documents"
HOME="$out/home" "$out/test" "${1:-docs/demo/Kugeln.raumscan}"
