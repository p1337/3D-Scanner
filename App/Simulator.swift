#if targetEnvironment(simulator) && DEBUG
import ARKit
import SwiftUI

/// Run only on an explicit simulator test launch. Nothing is synthesized on a phone.
enum Fixture {
    static let mode = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--rs-test-") }
        .map { String($0.dropFirst("--rs-test-".count)) }
    static func report(_ detail: String, error: Bool = false) {
        guard let mode else { return }
        let name = error ? "error.txt" : mode+".ready"
        try? (detail+"\n").write(to:Project.root.appendingPathComponent(name),atomically:true,encoding:.utf8)
    }

    /// An offset sphere in a rectangular niche. Sensor coordinates are landscape.
    static func sensor() throws -> DepthSnapshot {
        let w = 256, h = 192
        var raw: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_DepthFloat32,nil,&raw) == kCVReturnSuccess, let d = raw,
              CVPixelBufferLockBaseAddress(d,[]) == kCVReturnSuccess else { throw ScanError.empty }
        let step = CVPixelBufferGetBytesPerRow(d)
        let base = CVPixelBufferGetBaseAddress(d)!
        for y in 0..<h {
            for x in 0..<w {
                let u = (Float(x)+0.5-128)/206, v = (Float(y)+0.5-96)/206
                let wall = min(3.2,0.93/max(0.01,abs(v)),1.18/max(0.01,abs(u)))
                let a = u*u+v*v+1, b: Float = 1.48+0.07*u-0.09*v
                let c: Float = 1.48*1.48+0.07*0.07+0.09*0.09-0.4*0.4
                let discriminant = b*b-a*c
                var z = discriminant < 0 ? wall : (b-sqrt(discriminant))/a
                if u>0.28 && abs(v+0.068)<0.3 { z = min(z,1.44+0.1*v) }
                base.storeBytes(of:z,toByteOffset:y*step+4*x,as:Float.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(d,[])
        guard let snapshot = DepthSnapshot(depth:d,quality:nil,intrinsics:SIMD4<Float>(206/256,206/192,0.5,0.5)),
              snapshot.value.count > 40_000, snapshot.center != nil else { throw ScanError.empty }
        return snapshot
    }

    static func project() throws -> Project {
        if let old = try Project.list().first { return old }
        let cloud = Cloud(voxel:0.004)
        for y in 0...105 {
            let t = Float(y)/105
            let radius = 0.102 + 0.058*sin(2*Float.pi*t-0.22)+0.034*pow(t,9)
            for x in 0..<232 {
                let angle = Float(x)*2*Float.pi/232
                let p = V(radius*cos(angle),t*0.40-0.2,radius*sin(angle)-0.8)
                let l = 0.8+0.2*cos(angle-1.6)
                let hue: V = t > 0.60 && t < 0.93 ? V(44,188,183) : V(240,136,82)
                cloud.insert(p,color:SIMD3<UInt8>(hue*l))
            }
        }
        let project = Project(name:"Vase · Simulation",extent:cloud.extent,crop:cloud.extent,
                              count:cloud.points.count,radius:0.5,voxelSize:0.004)
        try project.save(cloud.points)
        return project
    }
}

struct SimulatorHarness: View {
    @StateObject private var storage = Storage()
    @State private var test: Project?
    @State private var points = [Point]()
    @State private var message = "Testdaten werden angelegt"
    var body: some View {
        Group {
            if Fixture.mode == "depth" { ScannerHome() }
            else if let test {
                switch Fixture.mode {
                case "print": PrintStudio(points:points,voxel:0.004)
                case "projects": Library()
                default: NavigationStack { Editor(project:test) }
                }
            } else { ProgressView(message) }
        }.environmentObject(storage).preferredColorScheme(.dark).tint(.mint)
        .task {
            guard Fixture.mode != "depth" else { return }
            do {
                let project = try Fixture.project()
                let p = try project.load()
                points = p
                test = project
                if Fixture.mode == "editor" {
                    let model = try ScanModel(p,voxel:project.voxelSize ?? 0.01)
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    for url in try [model.usdz(),project.e57(p)] {
                        try FileManager.default.copyItem(at:url,to:directory.appendingPathComponent(url.lastPathComponent))
                    }
                    Fixture.report("Editor, \(p.count) points, \(model.triangles) triangles, E57 + USDZ")
                } else if Fixture.mode == "projects" { Fixture.report("Library loaded") }
            } catch {
                message = error.localizedDescription
                Fixture.report(String(describing:error),error:true)
            }
        }
    }
}
#endif
